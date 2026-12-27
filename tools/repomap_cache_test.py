#!/usr/bin/env python3
"""Tests for tools/repomap_cache.py."""
import glob
import io
import json
import os
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
sys.path.insert(0, HERE)

import repomap_cache as rc  # noqa: E402

passed = 0
failed = 0

_CACHE_DIR = None


def _cache_dir():
    global _CACHE_DIR
    if _CACHE_DIR is None:
        _CACHE_DIR = tempfile.mkdtemp(prefix="repomap-cache-test-")
    return _CACHE_DIR


def run_tool(args, cwd=None, extra_env=None):
    env = os.environ.copy()
    env["REPOMAP_CACHE_DIR"] = _cache_dir()
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["GIT_AUTHOR_NAME"] = "T"
    env["GIT_AUTHOR_EMAIL"] = "t@t.com"
    env["GIT_COMMITTER_NAME"] = "T"
    env["GIT_COMMITTER_EMAIL"] = "t@t.com"
    if extra_env:
        for k, v in extra_env.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
    return subprocess.run([sys.executable, os.path.join(HERE, "repomap.py")] + list(args),
                          cwd=cwd, capture_output=True, text=True, env=env)


def T(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print("FAIL  %s%s" % (name, (": " + detail) if detail else ""))


def main():
    # build_argv for the five Call_Spec values
    events = rc.Call_Spec(options=("--jsonl",), grammar="g.toml", isolated=False)
    regions = rc.Call_Spec(options=("--jsonl",), grammar="rg.toml", isolated=False)
    edges = rc.Call_Spec(options=("--jsonl",), grammar="e.toml", isolated=False)
    tokens_g = rc.Call_Spec(options=("--tokens", "--jsonl", "--token-text"), grammar="g.toml", isolated=False)
    tokens_no = rc.Call_Spec(options=("--tokens", "--jsonl", "--token-text"), grammar=None, isolated=True)

    T("build_argv: events/regions/edges shape",
      rc.build_argv(events, "f.py") == ["parse", "f.py", "-g", "g.toml", "--jsonl"],
      repr(rc.build_argv(events, "f.py")))
    T("build_argv: regions uses its grammar",
      rc.build_argv(regions, "f.py") == ["parse", "f.py", "-g", "rg.toml", "--jsonl"],
      repr(rc.build_argv(regions, "f.py")))
    T("build_argv: edges uses its grammar",
      rc.build_argv(edges, "f.py") == ["parse", "f.py", "-g", "e.toml", "--jsonl"],
      repr(rc.build_argv(edges, "f.py")))
    T("build_argv: tokens with grammar (-g before options)",
      rc.build_argv(tokens_g, "f.py") == ["parse", "f.py", "-g", "g.toml", "--tokens", "--jsonl", "--token-text"],
      repr(rc.build_argv(tokens_g, "f.py")))
    T("build_argv: tokens no grammar (isolated)",
      rc.build_argv(tokens_no, "f.py") == ["parse", "f.py", "--tokens", "--jsonl", "--token-text"],
      repr(rc.build_argv(tokens_no, "f.py")))

    # --- cache_key tests ---
    has_cache_key = hasattr(rc, "cache_key")
    T("cache: cache_key exists", has_cache_key)
    if has_cache_key:
        ident = type("Id", (), {"version": "lasp 0.13.0", "binary_sha256": "b" * 64, "binary_stat": (1,2,3)})()
        spec = rc.Call_Spec(options=("--jsonl",), grammar="g.toml", isolated=False)
        fsha = "f" * 64
        gsha = "g" * 64
        k0 = rc.cache_key(ident, spec, fsha, gsha)
        T("cache: cache_key is hex str", isinstance(k0, str) and len(k0) == 64 and all(c in "0123456789abcdef" for c in k0), repr(k0)[:80])
        # changes with each of 7 inputs and with nothing else
        ident2 = type("Id", (), {"version": "lasp 0.14.0", "binary_sha256": "b" * 64, "binary_stat": (1,2,3)})()
        T("cache: key changes with version", rc.cache_key(ident2, spec, fsha, gsha) != k0)
        ident3 = type("Id", (), {"version": "lasp 0.13.0", "binary_sha256": "c" * 64, "binary_stat": (1,2,3)})()
        T("cache: key changes with binary_sha256", rc.cache_key(ident3, spec, fsha, gsha) != k0)
        T("cache: key changes with file sha", rc.cache_key(ident, spec, "e" * 64, gsha) != k0)
        T("cache: key changes with grammar sha", rc.cache_key(ident, spec, fsha, "h" * 64) != k0)
        spec2 = rc.Call_Spec(options=("--tokens","--jsonl","--token-text"), grammar="g.toml", isolated=False)
        T("cache: key changes with options", rc.cache_key(ident, spec2, fsha, gsha) != k0)
        spec3 = rc.Call_Spec(options=("--jsonl",), grammar="g.toml", isolated=True)
        T("cache: key changes with isolated", rc.cache_key(ident, spec3, fsha, gsha) != k0)
        # format is module constant - changing it changes key
        has_fmt = hasattr(rc, "FORMAT")
        T("cache: FORMAT exists", has_fmt)
        if has_fmt:
            old_fmt = rc.FORMAT
            try:
                rc.FORMAT = old_fmt + 999
                kfmt = rc.cache_key(ident, spec, fsha, gsha)
            finally:
                rc.FORMAT = old_fmt
            T("cache: key changes with FORMAT", kfmt != k0)
        else:
            T("cache: key changes with FORMAT", False, "no FORMAT")
        # nothing else: same inputs => same key
        T("cache: key stable for same inputs", rc.cache_key(ident, spec, fsha, gsha) == k0)
        # grammar None => '-'
        spec_none = rc.Call_Spec(options=("--tokens","--jsonl","--token-text"), grammar=None, isolated=True)
        k_none = rc.cache_key(ident, spec_none, fsha, None)
        k_none2 = rc.cache_key(ident, spec_none, fsha, None)
        T("cache: key stable for no-grammar", k_none == k_none2 and isinstance(k_none, str))

    # --- Cache get/put round trip / empty payload ---
    has_cache = hasattr(rc, "Cache")
    T("cache: Cache class exists", has_cache)
    has_null = hasattr(rc, "NullCache")
    T("cache: NullCache exists", has_null)
    if has_cache:
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 256 * 1024 * 1024)
            key = "a" * 64
            payload = b'{"name":"x"}\n'
            T("cache: get miss returns None", cache.get(key) is None)
            cache.put(key, payload)
            T("cache: get hit returns payload", cache.get(key) == payload)
            # empty payload
            key2 = "b" * 64
            cache.put(key2, b"")
            T("cache: empty payload round trip", cache.get(key2) == b"")

            # corrupt variants
            def _entry_path(root, key):
                # try to find it
                for dp, dns, fns in os.walk(root):
                    for fn in fns:
                        if fn == key[2:] or fn == key:
                            return os.path.join(dp, fn)
                return None

            # truncated
            key3 = "c" * 64
            cache.put(key3, b"hello world")
            p3 = _entry_path(td, key3)
            if p3:
                with open(p3, "rb") as f: data = f.read()
                with open(p3, "wb") as f: f.write(data[:10])
                T("cache: truncated entry => miss", cache.get(key3) is None)
            else:
                T("cache: truncated entry => miss", False, "entry not found")

            # flipped byte in payload
            key4 = "d" * 64
            cache.put(key4, b"hello world")
            p4 = _entry_path(td, key4)
            if p4:
                with open(p4, "r+b") as f:
                    f.seek(-1, 2)
                    b = f.read(1)
                    f.seek(-1, 2)
                    f.write(bytes([b[0] ^ 0xFF]))
                T("cache: flipped byte => miss", cache.get(key4) is None)
            else:
                T("cache: flipped byte => miss", False, "entry not found")

            # wrong digest (flip byte in digest prefix)
            key5 = "e" * 64
            cache.put(key5, b"hello world")
            p5 = _entry_path(td, key5)
            if p5:
                with open(p5, "r+b") as f:
                    b = f.read(1)
                    f.seek(0)
                    f.write(bytes([b[0] ^ 0xFF]))
                T("cache: wrong digest => miss", cache.get(key5) is None)
            else:
                T("cache: wrong digest => miss", False, "entry not found")

            # empty file
            key6 = "f0" + "0" * 62
            cache.put(key6, b"hello world")
            p6 = _entry_path(td, key6)
            if p6:
                with open(p6, "wb") as f: f.write(b"")
                T("cache: empty file => miss", cache.get(key6) is None)
            else:
                T("cache: empty file => miss", False, "entry not found")

            # directory in place of entry
            key7 = "f1" + "0" * 62
            # make a path where entry would go
            shard = os.path.join(td, "entries-v1", key7[:2])
            os.makedirs(shard, exist_ok=True)
            ep = os.path.join(shard, key7[2:])
            if os.path.exists(ep):
                os.remove(ep)
            os.makedirs(ep, exist_ok=True)
            T("cache: directory in place of entry => miss", cache.get(key7) is None)
    else:
        for name in ["cache: get miss returns None","cache: get hit returns payload","cache: empty payload round trip","cache: truncated entry => miss","cache: flipped byte => miss","cache: wrong digest => miss","cache: empty file => miss","cache: directory in place of entry => miss"]:
            T(name, False, "Cache missing")

    # --- concurrency: 16 threads, two processes, reader never sees partial ---
    if has_cache:
        import threading
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 256 * 1024 * 1024)
            key = "1" * 64
            payload = b"concurrent-payload"
            errs = []
            def worker():
                try:
                    cache.put(key, payload)
                    v = cache.get(key)
                    if v != payload:
                        errs.append(("bad read", v))
                except Exception as e:
                    errs.append(("exc", e))
            threads = [threading.Thread(target=worker) for _ in range(16)]
            for t in threads: t.start()
            for t in threads: t.join()
            T("cache: 16 threads same key no errors", len(errs) == 0, repr(errs[:3]))
            T("cache: 16 threads final value correct", cache.get(key) == payload)

        # two processes
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            key = "2" * 64
            payload = b"process-payload"
            # use subprocesses running a small python snippet
            py = sys.executable
            script = os.path.join(td, "worker.py")
            with open(script, "w") as f:
                f.write("import sys,os\nsys.path.insert(0,%r)\nimport repomap_cache as rc\nc=rc.Cache(sys.argv[1],256*1024*1024)\nc.put(sys.argv[2], b'process-payload')\nv=c.get(sys.argv[2])\nassert v==b'process-payload'\n" % (HERE))
            procs = [subprocess.Popen([py, script, td, key], stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
            rcs = [p.wait(timeout=30) for p in procs]
            T("cache: two processes put same key exit 0", rcs == [0,0], repr(rcs))
            cache = rc.Cache(td, 256 * 1024 * 1024)
            T("cache: two processes final value correct", cache.get(key) == payload)

        # reader never sees partial entry
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 256 * 1024 * 1024)
            key = "3" * 64
            payload = b"X" * 10000
            stop = {"s": False}
            bad = []
            def writer():
                for i in range(200):
                    cache.put(key, payload + str(i).encode())
                stop["s"] = True
            def reader():
                while not stop["s"]:
                    v = cache.get(key)
                    if v is None:
                        continue
                    if not (v.startswith(b"X" * 10000)):
                        bad.append(v[:20])
            wt = threading.Thread(target=writer)
            rt = threading.Thread(target=reader)
            wt.start(); rt.start(); wt.join(); rt.join()
            T("cache: reader never sees partial entry", len(bad) == 0, repr(bad[:3]))
    else:
        T("cache: 16 threads same key no errors", False, "Cache missing")
        T("cache: 16 threads final value correct", False, "Cache missing")
        T("cache: two processes put same key exit 0", False, "Cache missing")
        T("cache: two processes final value correct", False, "Cache missing")
        T("cache: reader never sees partial entry", False, "Cache missing")

    # --- eviction to 80%, .tmp age, other-format removal, hit refresh ---
    if has_cache:
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            # small max_bytes to force eviction
            cache = rc.Cache(td, 200)
            # put several entries
            keys = []
            for i in range(10):
                k = ("%02x" % i) + "0" * 62
                keys.append(k)
                cache.put(k, b"payload-%d" % i)
            cache.finish()
            # total should be <= 0.8 * max_bytes
            total = 0
            for dp, dns, fns in os.walk(os.path.join(td, "entries-v1")) if os.path.isdir(os.path.join(td, "entries-v1")) else []:
                for fn in fns:
                    try:
                        total += os.path.getsize(os.path.join(dp, fn))
                    except OSError:
                        pass
            T("cache: eviction to <= 80% max_bytes", total <= 0.8 * 200 + 64, "total=%s" % total)  # +64 slack for small entry overhead

        # a hit refreshes mtime so eviction keeps hit entry and deletes older unhit one
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 10**9)  # big enough, no eviction during puts
            k_old_hit = "a1" + "0" * 62
            k_old_unhit = "a2" + "0" * 62
            cache.put(k_old_hit, b"A" * 50)
            cache.put(k_old_unhit, b"B" * 50)
            # make both old
            for root, dns, fns in os.walk(td):
                for fn in fns:
                    p = os.path.join(root, fn)
                    os.utime(p, (1, 1))
            # hit one
            T("cache: precondition hit", cache.get(k_old_hit) == b"A" * 50)
            # now set small max so one must be evicted
            cache2 = rc.Cache(td, 80)  # two 44-byte entries exceed it, one fits the 80% target
            cache2._puts = 1  # force finish to run eviction
            cache2.finish()
            # hit entry should survive, unhit should be gone
            v_hit = rc.Cache(td, 10**9).get(k_old_hit)
            v_unhit = rc.Cache(td, 10**9).get(k_old_unhit)
            T("cache: hit entry survives eviction", v_hit == b"A" * 50, repr(v_hit))
            T("cache: unhit entry evicted", v_unhit is None, repr(v_unhit))

        # .tmp-* age cleanup
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 256 * 1024 * 1024)
            shard = os.path.join(td, "entries-v1", "aa")
            os.makedirs(shard, exist_ok=True)
            tmp = os.path.join(shard, ".tmp-old-1-2-3")
            with open(tmp, "wb") as f: f.write(b"junk")
            # make it old
            old_time = time.time() - 7200
            os.utime(tmp, (old_time, old_time))
            cache._puts = 1
            cache.finish()
            T("cache: old .tmp-* removed", not os.path.exists(tmp))

        # other-format removal
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 256 * 1024 * 1024)
            other = os.path.join(td, "entries-v0", "aa")
            os.makedirs(other, exist_ok=True)
            junk = os.path.join(other, "junk")
            with open(junk, "wb") as f: f.write(b"x")
            cache._puts = 1
            cache.finish()
            T("cache: other-format entries-v0 removed", not os.path.exists(os.path.join(td, "entries-v0")))
    else:
        T("cache: eviction to <= 80% max_bytes", False, "Cache missing")
        T("cache: hit entry survives eviction", False, "Cache missing")
        T("cache: unhit entry evicted", False, "Cache missing")
        T("cache: old .tmp-* removed", False, "Cache missing")
        T("cache: other-format entries-v0 removed", False, "Cache missing")

    # --- clear leaves foreign paths/symlinks alone ---
    if has_cache and hasattr(rc, "clear"):
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cache = rc.Cache(td, 256 * 1024 * 1024)
            cache.put("c1" + "0" * 62, b"hello")
            # foreign file and dir
            foreign = os.path.join(td, "foreign.txt")
            with open(foreign, "w") as f: f.write("keep")
            foreign_dir = os.path.join(td, "foreign_dir")
            os.makedirs(foreign_dir)
            with open(os.path.join(foreign_dir, "x"), "w") as f: f.write("keep")
            # symlink inside entries dir
            shard = os.path.join(td, "entries-v1", "aa")
            os.makedirs(shard, exist_ok=True)
            real = os.path.join(td, "real_target")
            with open(real, "w") as f: f.write("real")
            link = os.path.join(shard, "link")
            try:
                os.symlink(real, link)
                has_link = True
            except OSError:
                has_link = False
            rc.clear(td)
            T("cache: clear leaves foreign file", os.path.exists(foreign))
            T("cache: clear leaves foreign dir", os.path.exists(os.path.join(foreign_dir, "x")))
            if has_link:
                T("cache: clear does not follow/remove symlink target", os.path.exists(real), "real target gone")
            else:
                T("cache: clear does not follow/remove symlink target", True, "symlink not supported")
            # entries gone
            ev1 = os.path.join(td, "entries-v1")
            T("cache: clear removes entries-v1", not os.path.exists(ev1))
    elif has_cache:
        T("cache: clear leaves foreign file", False, "clear missing")
        T("cache: clear leaves foreign dir", False, "clear missing")
        T("cache: clear does not follow/remove symlink target", False, "clear missing")
        T("cache: clear removes entries-v1", False, "clear missing")

    # --- open_cache precedence / unwritable dir note / NullCache for incomplete identity ---
    has_open = hasattr(rc, "open_cache")
    T("cache: open_cache exists", has_open)
    if has_open:
        # precedence: env > config > XDG > home
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            env_dir = os.path.join(td, "envdir")
            cfg_dir = os.path.join(td, "cfgdir")
            xdg = os.path.join(td, "xdg")
            home = os.path.join(td, "home")
            for d in [xdg, home]:
                os.makedirs(d, exist_ok=True)
            cfg = type("C", (), {"cache_dir": cfg_dir, "cache_max_bytes": 256*1024*1024})()
            ident = type("Id", (), {"version": "lasp 0.13.0", "binary_sha256": "b" * 64, "binary_stat": (1,2,3), "incomplete": False})()
            env = {"REPOMAP_CACHE_DIR": env_dir, "XDG_CACHE_HOME": xdg, "HOME": home}
            cache = rc.open_cache(cfg, td, env, enabled=True, identity=ident)
            # trigger a write to see where it lands
            if hasattr(cache, "put"):
                cache.put("d1" + "0" * 62, b"x")
            T("cache: open_cache env precedence", os.path.isdir(env_dir) and not os.path.exists(cfg_dir), "env=%s cfg=%s" % (os.path.exists(env_dir), os.path.exists(cfg_dir)))

        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cfg_dir = os.path.join(td, "cfgdir")
            xdg = os.path.join(td, "xdg")
            home = os.path.join(td, "home")
            cfg = type("C", (), {"cache_dir": cfg_dir, "cache_max_bytes": 256*1024*1024})()
            ident = type("Id", (), {"version": "lasp 0.13.0", "binary_sha256": "b" * 64, "binary_stat": (1,2,3), "incomplete": False})()
            env = {"XDG_CACHE_HOME": xdg, "HOME": home}
            cache = rc.open_cache(cfg, td, env, enabled=True, identity=ident)
            if hasattr(cache, "put"):
                cache.put("d2" + "0" * 62, b"x")
            T("cache: open_cache config precedence over XDG", os.path.isdir(cfg_dir), "cfg=%s" % os.path.exists(cfg_dir))

        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            xdg = os.path.join(td, "xdg")
            home = os.path.join(td, "home")
            cfg = type("C", (), {"cache_dir": None, "cache_max_bytes": 256*1024*1024})()
            ident = type("Id", (), {"version": "lasp 0.13.0", "binary_sha256": "b" * 64, "binary_stat": (1,2,3), "incomplete": False})()
            env = {"XDG_CACHE_HOME": xdg, "HOME": home}
            cache = rc.open_cache(cfg, td, env, enabled=True, identity=ident)
            if hasattr(cache, "put"):
                cache.put("d3" + "0" * 62, b"x")
            T("cache: open_cache XDG fallback", os.path.isdir(os.path.join(xdg, "repomap", "lasp")), repr(os.listdir(xdg) if os.path.exists(xdg) else []))

        # unwritable dir note
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            bad = os.path.join(td, "ro")
            os.makedirs(bad)
            os.chmod(bad, 0o555)
            cfg = type("C", (), {"cache_dir": bad, "cache_max_bytes": 256*1024*1024})()
            ident = type("Id", (), {"version": "lasp 0.13.0", "binary_sha256": "b" * 64, "binary_stat": (1,2,3), "incomplete": False})()
            # capture stderr
            old_stderr = sys.stderr
            try:
                sys.stderr = io.StringIO()
                cache = rc.open_cache(cfg, td, {}, enabled=True, identity=ident)
                note = sys.stderr.getvalue()
            finally:
                sys.stderr = old_stderr
            os.chmod(bad, 0o755)
            is_null = has_null and isinstance(cache, rc.NullCache)
            T("cache: unwritable dir => NullCache/note", is_null or "cache disabled" in note.lower() or "note:" in note.lower(), "null=%s note=%r" % (is_null, note[:200]))

        # incomplete identity => NullCache
        with tempfile.TemporaryDirectory(prefix="rc-") as td:
            cfg = type("C", (), {"cache_dir": os.path.join(td, "cache"), "cache_max_bytes": 256*1024*1024})()
            ident = type("Id", (), {"version": "unknown", "binary_sha256": "b" * 64, "binary_stat": None, "incomplete": True})()
            old_stderr = sys.stderr
            try:
                sys.stderr = io.StringIO()
                cache = rc.open_cache(cfg, td, {}, enabled=True, identity=ident)
                note = sys.stderr.getvalue()
            finally:
                sys.stderr = old_stderr
            is_null = has_null and isinstance(cache, rc.NullCache)
            T("cache: incomplete identity => NullCache", is_null, "type=%s" % type(cache))
            # zero store calls / no dir created
            T("cache: incomplete identity creates no cache dir", not os.path.exists(os.path.join(td, "cache")), repr(os.listdir(td)))
    else:
        for name in ["cache: open_cache env precedence","cache: open_cache config precedence over XDG","cache: open_cache XDG fallback","cache: unwritable dir => NullCache/note","cache: incomplete identity => NullCache","cache: incomplete identity creates no cache dir"]:
            T(name, False, "open_cache missing")

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0



if __name__ == "__main__":
    raise SystemExit(main())
