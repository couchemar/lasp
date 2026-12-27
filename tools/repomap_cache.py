"""Call spec, cache key and content-addressed store of LASP output for repomap (stdlib only)."""
import hashlib
import itertools
import json
import os
import re
import sys
import threading
import time
import zlib
from collections import namedtuple

import repomap_provenance as provmod

FORMAT = 1
DEFAULT_MAX_BYTES = 268435456
_TMP_PREFIX = ".tmp-"
_TMP_MAX_AGE_S = 3600
_EVICT_TARGET = 0.8
_FORMAT_DIR = re.compile(r"^entries-v[0-9]+$")

Call_Spec = namedtuple("Call_Spec", "options grammar isolated")


def build_argv(spec, file):
    """Build lasp argv for a call spec (file is the source path)."""
    argv = ["parse", file]
    if spec.grammar:
        argv += ["-g", spec.grammar]
    argv += list(spec.options)
    return argv


def cache_key(identity, spec, file_sha, grammar_sha):
    """sha256 over the seven inputs of a call, joined as one key text."""
    lines = [
        "format=%s" % FORMAT,
        "version=%s" % identity.version,
        "binary=%s" % identity.binary_sha256,
        "file=%s" % file_sha,
        "grammar=%s" % (grammar_sha or "-"),
        "options=%s" % json.dumps(list(spec.options)),
        "isolated=%d" % (1 if spec.isolated else 0),
    ]
    return hashlib.sha256("\n".join(lines).encode("utf-8")).hexdigest()


def call_key(identity, digests, spec, file_sha):
    """The key of a call, or None when the call is not cache-eligible."""
    if identity is None or file_sha is None or getattr(identity, "incomplete", False):
        return None
    grammar_sha = None
    if spec.grammar:
        grammar_sha = (digests or {}).get(spec.grammar)
        if grammar_sha is None:
            return None
    return cache_key(identity, spec, file_sha, grammar_sha)


def inputs_unchanged(env, file, spec, file_sha):
    """True when every input named by the key still holds after a call."""
    try:
        if provmod.file_sha256(file) != file_sha:
            return False
        if spec.grammar:
            if provmod.file_sha256(spec.grammar) != (env.digests or {}).get(spec.grammar):
                return False
        st = os.stat(env.lasp)
        if (st.st_size, st.st_mtime_ns, st.st_ino) != tuple(env.identity.binary_stat or ()):
            return False
    except OSError:
        return False
    return True


def _eprint(msg):
    print(msg, file=sys.stderr)


def entries_dir(directory):
    return os.path.join(directory, "entries-v%d" % FORMAT)


def _entry_path(directory, key):
    return os.path.join(entries_dir(directory), key[:2], key[2:])


def scan_entries(directory):
    """Walk the store. Yields (kind, path, size, mtime_ns). Kinds: 'entry' and 'tmp'
    (regular files of the current format), 'other' (a directory of another format),
    'link' (a symbolic link below an entries directory), 'junk' (anything else)."""
    try:
        tops = list(os.scandir(directory))
    except OSError:
        return
    for top in tops:
        if not _FORMAT_DIR.match(top.name):
            continue
        if top.is_symlink() or not top.is_dir(follow_symlinks=False):
            continue
        if top.name != "entries-v%d" % FORMAT:
            yield ("other", top.path, 0, 0)
            continue
        try:
            shards = list(os.scandir(top.path))
        except OSError:
            continue
        for shard in shards:
            if shard.is_symlink() or not shard.is_dir(follow_symlinks=False):
                yield ("link" if shard.is_symlink() else "junk", shard.path, 0, 0)
                continue
            try:
                files = list(os.scandir(shard.path))
            except OSError:
                continue
            for f in files:
                if f.is_symlink():
                    yield ("link", f.path, 0, 0)
                    continue
                if not f.is_file(follow_symlinks=False):
                    yield ("junk", f.path, 0, 0)
                    continue
                try:
                    st = f.stat(follow_symlinks=False)
                except OSError:
                    continue
                kind = "tmp" if f.name.startswith(_TMP_PREFIX) else "entry"
                yield (kind, f.path, st.st_size, st.st_mtime_ns)


def _remove_tree(path):
    """Delete a directory tree without following links. Returns the number of paths left."""
    left = 0
    try:
        children = list(os.scandir(path))
    except OSError:
        return 1
    for c in children:
        if c.is_dir(follow_symlinks=False):
            left += _remove_tree(c.path)
        else:
            try:
                os.unlink(c.path)
            except FileNotFoundError:
                pass
            except OSError:
                left += 1
    try:
        os.rmdir(path)
    except FileNotFoundError:
        pass
    except OSError:
        left += 1
    return left


def _unlink(path):
    try:
        os.unlink(path)
        return True
    except FileNotFoundError:
        return True
    except OSError:
        return False


def stats(directory):
    """Numbers shown by `cache stats` and used by eviction."""
    entries = 0
    size = 0
    other = 0
    for kind, _path, sz, _mt in scan_entries(directory):
        if kind == "entry":
            entries += 1
            size += sz
        elif kind == "other":
            other += 1
    return {"entries": entries, "bytes": size, "other_formats": other}


def clear(directory):
    """Delete every entries-v<digits> directory below `directory` and nothing else.
    Returns (entries removed, bytes removed, paths left)."""
    removed = 0
    freed = 0
    left = 0
    try:
        tops = [t for t in os.scandir(directory) if _FORMAT_DIR.match(t.name)]
    except OSError:
        return (0, 0, 0)
    found = [(k, p, s) for k, p, s, _mt in scan_entries(directory) if k in ("entry", "tmp")]
    for top in tops:
        if top.is_symlink() or not top.is_dir(follow_symlinks=False):
            left += 1
            continue
        for kind, path, sz in found:
            if not path.startswith(top.path + os.sep):
                continue
            if _unlink(path):
                if kind == "entry":
                    removed += 1
                    freed += sz
            else:
                left += 1
        left += _remove_tree(top.path)
    return (removed, freed, left)


class NullCache:
    """No cache: every get is a miss, put and finish do nothing."""

    def get(self, key):
        return None

    def put(self, key, payload):
        return None

    def finish(self):
        return None


class Cache:
    def __init__(self, directory, max_bytes, writes=True):
        self.directory = directory
        self.max_bytes = max_bytes
        self._writes = writes
        self._lock = threading.Lock()
        self._counter = itertools.count()
        self._hits = 0
        self._misses = 0
        self._puts = 0
        self._unreadable = 0
        self._write_failed = 0

    def get(self, key):
        path = _entry_path(self.directory, key)
        try:
            with open(path, "rb") as f:
                raw = f.read()
        except FileNotFoundError:
            return self._count("_misses")
        except OSError:
            self._count("_unreadable")
            return self._count("_misses")
        payload = None
        if len(raw) > 32:
            try:
                data = zlib.decompress(raw[32:])
            except zlib.error:
                data = None
            if data is not None and hashlib.sha256(data).digest() == raw[:32]:
                payload = data
        if payload is None:
            self._count("_unreadable")
            return self._count("_misses")
        try:
            os.utime(path)
        except OSError:
            pass
        self._count("_hits")
        return payload

    def _count(self, name):
        with self._lock:
            setattr(self, name, getattr(self, name) + 1)
        return None

    def _disable_writes(self, reason):
        with self._lock:
            first = self._writes
            self._writes = False
            self._write_failed += 1
        if first:
            _eprint("note: cache disabled: %s" % reason)

    def put(self, key, payload):
        with self._lock:
            if not self._writes:
                return
            n = next(self._counter)
        path = _entry_path(self.directory, key)
        shard = os.path.dirname(path)
        tmp = os.path.join(shard, "%s%d-%d-%d" % (_TMP_PREFIX, os.getpid(), threading.get_ident(), n))
        blob = hashlib.sha256(payload).digest() + zlib.compress(payload, 1)
        try:
            os.makedirs(shard, exist_ok=True)
            with open(tmp, "wb") as f:
                f.write(blob)
            os.replace(tmp, path)
        except OSError as e:
            _unlink(tmp)
            self._disable_writes(e.strerror or str(e))
            return
        self._count("_puts")

    def finish(self):
        """After the workers joined: one eviction pass when something was stored, one
        stderr summary for unreadable entries."""
        if self._puts > 0:
            self._evict()
        if self._unreadable:
            _eprint("note: cache: %d unreadable entries recomputed" % self._unreadable)

    def _evict(self):
        now = time.time()
        live = []
        total = 0
        for kind, path, sz, mt in scan_entries(self.directory):
            if kind == "tmp":
                if now - mt / 1e9 > _TMP_MAX_AGE_S:
                    _unlink(path)
            elif kind == "entry":
                live.append((mt, path, sz))
                total += sz
            elif kind == "other":
                _remove_tree(path)
        if total <= self.max_bytes:
            return
        live.sort()
        target = _EVICT_TARGET * self.max_bytes
        for _mt, path, sz in live:
            if total <= target:
                break
            if _unlink(path):
                total -= sz


def cache_directory(cfg, root, env):
    """REPOMAP_CACHE_DIR, else the config's cache_dir, else the user cache location."""
    given = env.get("REPOMAP_CACHE_DIR")
    if given:
        return os.path.abspath(given)
    cdir = getattr(cfg, "cache_dir", None)
    if cdir:
        return cdir if os.path.isabs(cdir) else os.path.join(root, cdir)
    xdg = env.get("XDG_CACHE_HOME")
    if xdg:
        return os.path.join(xdg, "repomap", "lasp")
    home = env.get("HOME") or os.path.expanduser("~")
    return os.path.join(home, ".cache", "repomap", "lasp")


def open_cache(cfg, root, env, enabled, identity):
    """The one place that decides whether a run uses a cache."""
    if not enabled:
        return NullCache()
    if identity is None:
        return NullCache()
    if getattr(identity, "incomplete", False):
        _eprint("note: cache disabled: build identity incomplete")
        return NullCache()
    directory = cache_directory(cfg, root, env)
    max_bytes = getattr(cfg, "cache_max_bytes", None) or DEFAULT_MAX_BYTES
    cache = Cache(directory, max_bytes)
    probe = directory
    while probe and not os.path.exists(probe):
        parent = os.path.dirname(probe)
        if parent == probe:
            break
        probe = parent
    if not os.access(probe, os.W_OK | os.X_OK):
        cache._disable_writes("not writable: %s" % directory)
    return cache
