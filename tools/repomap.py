#!/usr/bin/env python3
"""Repository map from LASP output."""
import concurrent.futures
import contextlib
import fnmatch
import hashlib
import io
import math
import os
import re
import subprocess
import sys
import tempfile
import textwrap
import time
import types
from bisect import bisect_left

import lasp_toolkit as tk
import repomap_cache as cache
import repomap_impact as impact
import repomap_provenance as provmod
import repomap_rules as rr

CHUNK_FORMAT = 1
# Fused search ranks by graph only the lexical top max(--top, this); 20 is the
# default --top, so the default fused list reorders the default lexical list.
FUSED_GRAPH_POOL = 20

_WORD_RE = re.compile(r"[A-Z]+(?=[A-Z][a-z])|[A-Z]?[a-z]+|[A-Z]+|\d+")
_CAMEL = re.compile(r"[a-z][A-Z]")
_SNAKE = re.compile(r"_")


def eprint(msg):
    print(msg, file=sys.stderr)


def die(msg, code=2):
    eprint(msg)
    sys.exit(code)


glob_match = rr.glob_match


class Config:
    def __init__(self):
        self.lasp = None
        self.grammars = None  # None means use default
        self.exclude = []
        self.max_file_bytes = 1048576
        self.definition_field = ["name"]
        self.reference_field = "callee"
        self.label_depth = 2
        self.labels_file = None
        self.model_dir = None
        self.cache_dir = None
        self.cache_max_bytes = cache.DEFAULT_MAX_BYTES
        self.tests = type("Tests", (), {"files": [], "regions_grammar": None})()
        self.path = None


_KNOWN_KEYS = {
    "lasp", "grammars", "exclude", "max_file_bytes", "definition_field",
    "reference_field", "label_depth", "labels_file", "model_dir", "tests", "edges",
    "cache_dir", "cache_max_bytes",
}
_KNOWN_TEST_KEYS = {"files", "regions_grammar"}
_KNOWN_EDGE_KEYS = {"grammar", "field", "resolve"}


def _err_cfg(msg):
    die("error: repomap config: %s" % msg)


def _expect_type(key, val, typ, ctx=""):
    if not isinstance(val, typ):
        name = ctx + key
        _err_cfg("%s: expected %s" % (name, typ.__name__ if hasattr(typ, '__name__') else str(typ)))
    return val


def _check_str_array(key, val, ctx=""):
    name = ctx + key
    if not isinstance(val, list) or not all(isinstance(x, str) for x in val):
        _err_cfg("%s: expected array of strings" % name)
    return val


def load_config(path):
    import tomllib
    try:
        with open(path, "rb") as f:
            data = tomllib.load(f)
    except FileNotFoundError:
        die("error: config not found: %s" % path)
    except tomllib.TOMLDecodeError as e:
        die("error: repomap config: %s: %s" % (path, e))
    if not isinstance(data, dict):
        _err_cfg("%s: expected table" % path)
    for k in data:
        if k not in _KNOWN_KEYS:
            _err_cfg("unknown key: %s" % k)
    cfg = Config()
    cfg.path = path
    base = os.path.dirname(os.path.abspath(path))

    if "lasp" in data:
        if not isinstance(data["lasp"], str):
            _err_cfg("lasp: expected string")
        cfg.lasp = data["lasp"]
    if "grammars" in data:
        gs = _check_str_array("grammars", data["grammars"])
        if len(gs) > 64:
            _err_cfg("grammars: too many entries")
        for g in gs:
            p = g if os.path.isabs(g) else os.path.join(base, g)
            if not os.path.exists(p):
                _err_cfg("grammars: not found: %s" % g)
        cfg.grammars = list(gs)
    if "exclude" in data:
        ex = _check_str_array("exclude", data["exclude"])
        if len(ex) > 256:
            _err_cfg("exclude: too many entries")
        cfg.exclude = list(ex)
    if "max_file_bytes" in data:
        v = data["max_file_bytes"]
        if not isinstance(v, int) or isinstance(v, bool) or v < 1 or v > 1073741824:
            _err_cfg("max_file_bytes: expected integer 1-1073741824")
        cfg.max_file_bytes = v
    if "definition_field" in data:
        v = data["definition_field"]
        if isinstance(v, str):
            v = [v]
        if not isinstance(v, list) or not v or len(v) > 8 or not all(isinstance(x, str) and 1 <= len(x.encode("utf-8")) <= 32 for x in v):
            _err_cfg("definition_field: expected string or array of 1-8 strings (1-32 bytes)")
        cfg.definition_field = list(v)
    if "reference_field" in data:
        v = data["reference_field"]
        if not isinstance(v, str) or not (1 <= len(v.encode("utf-8")) <= 32):
            _err_cfg("reference_field: expected string (1-32 bytes)")
        cfg.reference_field = v
    if "label_depth" in data:
        v = data["label_depth"]
        if not isinstance(v, int) or isinstance(v, bool) or v < 1 or v > 8:
            _err_cfg("label_depth: expected integer 1-8")
        cfg.label_depth = v
    if "labels_file" in data:
        v = data["labels_file"]
        if not isinstance(v, str):
            _err_cfg("labels_file: expected string")
        p = v if os.path.isabs(v) else os.path.join(base, v)
        if not os.path.exists(p):
            _err_cfg("labels_file: not found: %s" % v)
        cfg.labels_file = v
    if "model_dir" in data:
        v = data["model_dir"]
        if not isinstance(v, str):
            _err_cfg("model_dir: expected string")
        cfg.model_dir = v
    if "cache_dir" in data:
        v = data["cache_dir"]
        if not isinstance(v, str) or not v:
            _err_cfg("cache_dir: expected string")
        cfg.cache_dir = v
    if "cache_max_bytes" in data:
        v = data["cache_max_bytes"]
        if not isinstance(v, int) or isinstance(v, bool) or v < 1048576 or v > 1099511627776:
            _err_cfg("cache_max_bytes: expected integer 1048576-1099511627776")
        cfg.cache_max_bytes = v
    if "tests" in data:
        t = data["tests"]
        if not isinstance(t, dict):
            _err_cfg("tests: expected table")
        for k in t:
            if k not in _KNOWN_TEST_KEYS:
                _err_cfg("unknown key: tests.%s" % k)
        tf = t.get("files", [])
        _check_str_array("files", tf, "tests.")
        rg = t.get("regions_grammar")
        if rg is not None:
            if not isinstance(rg, str):
                _err_cfg("tests.regions_grammar: expected string")
            p = rg if os.path.isabs(rg) else os.path.join(base, rg)
            if not os.path.exists(p):
                _err_cfg("tests.regions_grammar: not found: %s" % rg)
        cfg.tests = type("Tests", (), {"files": list(tf), "regions_grammar": rg})()
    if "edges" in data:
        edges = data["edges"]
        if not isinstance(edges, list):
            _err_cfg("edges: expected array")
        parsed = []
        for i, row in enumerate(edges):
            if not isinstance(row, dict):
                _err_cfg("edges[%d]: expected table" % i)
            for k in row:
                if k not in _KNOWN_EDGE_KEYS:
                    _err_cfg("edges[%d]: unknown key: %s" % (i, k))
            if "grammar" not in row or not isinstance(row["grammar"], str):
                _err_cfg("edges[%d]: grammar: expected string" % i)
            if "field" not in row or not isinstance(row["field"], str) or not (1 <= len(row["field"].encode("utf-8")) <= 32):
                _err_cfg("edges[%d]: field: expected string (1-32 bytes)" % i)
            resolve = row.get("resolve", "file_dir")
            if resolve not in ("file_dir", "root"):
                _err_cfg("edges[%d]: resolve: expected file_dir or root" % i)
            gp = row["grammar"] if os.path.isabs(row["grammar"]) else os.path.join(base, row["grammar"])
            if not os.path.exists(gp):
                _err_cfg("edges[%d]: grammar: not found: %s" % (i, row["grammar"]))
            parsed.append({"grammar": row["grammar"], "field": row["field"], "resolve": resolve})
        cfg.edges = parsed
    else:
        cfg.edges = []
    return cfg

def resolve_lasp(positional, env, cfg, root):
    """Resolve LASP binary to an absolute executable path."""
    cand = positional or (env or {}).get("LASP") or getattr(cfg, "lasp", None) or "lasp"
    # resolve relative paths
    if os.path.isabs(cand):
        path = cand
    else:
        # config path relative to root; positional/env relative to cwd; PATH lookup for bare name
        if cand == getattr(cfg, "lasp", None) and positional is None and not (env or {}).get("LASP"):
            path = os.path.join(root, cand)
        elif os.sep in cand or (os.altsep and os.altsep in cand) or cand.startswith("."):
            path = os.path.abspath(cand)
        else:
            # search PATH
            found = None
            for d in (os.environ.get("PATH") or "").split(os.pathsep):
                p = os.path.join(d, cand)
                if os.path.isfile(p) and os.access(p, os.X_OK):
                    found = p
                    break
            if found is None:
                die("error: LASP binary not found or not executable: %s" % cand)
            path = found
    path = os.path.abspath(path)
    if not os.path.isfile(path) or not os.access(path, os.X_OK):
        die("error: LASP binary not found or not executable: %s" % cand)
    return path


def _git_toplevel(cwd=None):
    try:
        p = subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=cwd,
                           capture_output=True, text=True)
    except OSError:
        die("error: git not found")
    if p.returncode != 0:
        die("error: not a git repository: %s" % (cwd or os.getcwd()))
    return p.stdout.strip()


def list_files(root, cfg, include_tests):
    """Return (files, drops): the tracked, readable, in-scope files and the drop counts."""
    try:
        p = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True)
    except OSError:
        die("error: git not found")
    if p.returncode != 0:
        die("error: not a git repository: %s" % root)
    raw = p.stdout.decode("utf-8", "replace").split("\0")
    paths = [x for x in raw if x]
    drops = {"excluded": 0, "oversized": 0, "binary": 0, "missing": 0, "tests": 0}
    out = []
    for rel in paths:
        if rr.drop_reason(rel, 0, cfg, include_tests) == "excluded":
            drops["excluded"] += 1
            continue
        full = os.path.join(root, rel)
        if not os.path.isfile(full) or os.path.islink(full):
            drops["missing"] += 1
            continue
        try:
            size = os.path.getsize(full)
        except OSError as e:
            die("error: cannot read %s: %s" % (rel, e))
        reason = rr.drop_reason(rel, size, cfg, include_tests)
        if reason == "oversized":
            drops["oversized"] += 1
            continue
        try:
            with open(full, "rb") as f:
                head = f.read(8192)
        except OSError as e:
            die("error: cannot read %s: %s" % (rel, e))
        reason = rr.drop_reason(rel, size, cfg, include_tests, is_binary=(b"\x00" in head))
        if reason == "binary":
            drops["binary"] += 1
            continue
        if reason == "tests":
            drops["tests"] += 1
            continue
        out.append(rel)
    out.sort()
    return out, drops

class GrammarInfo:
    def __init__(self, path, extensions, owner, extent_fields=None, leading_comment_fields=None, comment_kinds=None):
        self.path = path
        self.extensions = list(extensions)
        self.owner = owner
        self.extent_fields = extent_fields or {}  # type -> [field]
        self.leading_comment_fields = leading_comment_fields or {}  # type -> [field]
        self.comment_kinds = set(comment_kinds or [])


def _read_grammar_info(path, owner, root):
    import tomllib
    try:
        with open(path, "rb") as f:
            data = tomllib.load(f)
    except Exception as e:
        eprint("note: skipping %s: not a grammar (%s)" % (path, e))
        return None
    if not isinstance(data.get("patterns"), list):
        eprint("note: skipping %s: not a grammar" % path)
        return None
    lang = data.get("language") or {}
    extensions = lang.get("extensions") or []
    if not isinstance(extensions, list):
        extensions = []
    extensions = [e for e in extensions if isinstance(e, str)]
    # extract extent fields and leading comment fields per type
    extent_fields = {}
    lc_fields = {}
    for pat in data.get("patterns") or []:
        if not isinstance(pat, dict):
            continue
        ptype = pat.get("type")
        if not isinstance(ptype, str):
            continue
        for ext in pat.get("extent") or []:
            if isinstance(ext, dict) and isinstance(ext.get("field"), str):
                extent_fields.setdefault(ptype, [])
                if ext["field"] not in extent_fields[ptype]:
                    extent_fields[ptype].append(ext["field"])
        for lc in pat.get("leading_comment") or []:
            if isinstance(lc, dict) and isinstance(lc.get("field"), str):
                lc_fields.setdefault(ptype, [])
                if lc["field"] not in lc_fields[ptype]:
                    lc_fields[ptype].append(lc["field"])
    comment_kinds = set()
    comments = data.get("comments") or {}
    kinds = comments.get("kinds") or {}
    if isinstance(kinds, dict):
        for k in kinds.keys():
            if isinstance(k, str):
                comment_kinds.add(k)
    return GrammarInfo(path, extensions, owner, extent_fields, lc_fields, comment_kinds)


def load_grammar_set(root, cfg):
    """Build the grammar set from the configured entries."""
    entries = cfg.grammars
    if entries is None:
        default = os.path.join(root, ".lasp", "grammars")
        if os.path.isdir(default):
            entries = [".lasp/grammars"]
        else:
            entries = []
    gset = []
    for entry in entries:
        epath = entry if os.path.isabs(entry) else os.path.join(root, entry)
        owner = entry
        if os.path.isdir(epath):
            try:
                names = sorted(os.listdir(epath))
            except OSError:
                names = []
            for name in names:
                if not name.endswith(".toml"):
                    continue
                p = os.path.join(epath, name)
                if os.path.islink(p):
                    eprint("note: skipping %s: symlink" % p)
                    continue
                if not os.path.isfile(p):
                    continue
                gi = _read_grammar_info(p, owner, root)
                if gi is not None:
                    gset.append(gi)
        else:
            gi = _read_grammar_info(epath, owner, root)
            if gi is not None:
                gset.append(gi)
    return gset


def grammars_for(path, gset):
    """Grammars for a file by extension ownership and suffix match."""
    base = os.path.basename(path)
    # An extension is owned by the first grammars entry that declares it; of the
    # owners of the matching extensions, the one listed first wins.
    owner_for_ext = {}
    owner_order = []
    for g in gset:
        if g.owner not in owner_order:
            owner_order.append(g.owner)
        for ext in g.extensions:
            owner_for_ext.setdefault(ext, g.owner)
    matching = [own for ext, own in owner_for_ext.items() if base.endswith(ext)]
    if not matching:
        return []
    matched_owner = min(matching, key=owner_order.index)
    return [g for g in gset if g.owner == matched_owner and any(base.endswith(ext) for ext in g.extensions)]

Item = rr.Item


def _extent_field_names_for_type(gset, ptype):
    # union of extent fields for this type across all grammars
    out = []
    for g in gset:
        ef = getattr(g, "extent_fields", None) or {}
        for f in ef.get(ptype, []):
            if f not in out:
                out.append(f)
    return out


def _leading_comment_fields_for_type(gset, ptype):
    out = []
    for g in gset:
        lf = getattr(g, "leading_comment_fields", None) or {}
        for f in lf.get(ptype, []):
            if f not in out:
                out.append(f)
    return out


def _comment_kinds_for_gset(gset):
    return rr.comment_kinds_for_gset(gset)


def _region_name(ev, def_fields):
    """A test-region event's name from the definition field, without the quotes of a string literal."""
    for f in def_fields:
        v = ev.get(f)
        if isinstance(v, str) and v:
            return v[1:-1] if len(v) > 2 and v[0] == v[-1] and v[0] in "\"'" else v
    return None


def collect_items(scans, gset, cfg, within="outside"):
    """Collect Definitions and File_Items. `within` picks the definitions by test region: "outside" (the map and
    impact default), "inside" (the regions' own definitions and the named events of the regions grammar) or "all"
    (a test file: every definition, plus the named region events)."""
    def_fields = cfg.definition_field if isinstance(cfg.definition_field, list) else [cfg.definition_field]
    ref_field = cfg.reference_field
    items = []
    for scan in scans:
        file_items = []
        seen = set()
        in_test = tk.make_in_test(list(getattr(scan, "test_regions", None) or []), False)
        for ev in (getattr(scan, "events", None) or []):
            if ev.get("partial") is True:
                continue
            # definition field present?
            name = None
            for f in def_fields:
                if f in ev and ev[f] is not None:
                    name = ev[f]
                    break
            if name is None:
                continue
            # an event carrying the reference field is a reference, not a definition
            if ref_field in ev:
                continue
            start = ev.get("start", 0)
            if within != "all" and in_test(start) != (within == "inside"):
                continue
            # scope rule
            ptype = ev.get("type")
            ext_names = _extent_field_names_for_type(gset, ptype)
            has_extent = any(fn in ev and ev[fn] is not None for fn in ext_names)
            col0 = ev.get("col") == 0
            if not (has_extent or col0):
                continue
            key = (start, ev.get("type"), name)
            if key in seen:
                continue
            seen.add(key)
            line = ev.get("line", 1)
            end = ev.get("end", start)
            # source line
            src = getattr(scan, "source", "") or ""
            source_line = ""
            if isinstance(src, str) and start <= len(src.encode("utf-8")):
                # extract line from source
                try:
                    # start is byte offset
                    line_start = src.encode("utf-8").rfind(b"\n", 0, start) + 1
                    line_end = src.encode("utf-8").find(b"\n", start)
                    if line_end == -1:
                        line_end = len(src.encode("utf-8"))
                    source_line = src.encode("utf-8")[line_start:line_end].decode("utf-8", "replace")
                    source_line = " ".join(source_line.split())[:160]
                except Exception:
                    source_line = ""
            file_items.append(Item(scan.path, name, ptype or "unknown", line, start, end, 0.0, source_line, ev.get("col") or 0))
        if within != "outside":
            for ev in (getattr(scan, "test_events", None) or []):
                name = _region_name(ev, def_fields)
                if name is not None:
                    file_items.append(Item(scan.path, name, ev.get("type") or "test", ev.get("line", 1),
                                           ev.get("start", 0), ev.get("end", 0), 0.0, "", ev.get("col") or 0))

        if not file_items:
            items.append(Item(scan.path, "(file)", "file", 1, 0, 0, 0.0, ""))
        else:
            items.extend(file_items)
    # stable order
    items.sort(key=lambda it: (it.path, it.line, it.start, it.name, it.kind))
    return items

def build_items(scans, gset, cfg, within="outside"):
    """Collect items across scans and dedupe by (path, start, kind, name)."""
    items = []
    for scan in scans:
        matched = grammars_for(scan.path, gset)
        items.extend(collect_items([scan], matched, cfg, within))
    seen = set()
    deduped = []
    for it in items:
        key = (it.path, it.start, it.kind, it.name)
        if key in seen:
            continue
        seen.add(key)
        deduped.append(it)
    return deduped


def _event_doc_text(ev, scan, gset):
    # leading comment field from event if present
    ptype = ev.get("type") if isinstance(ev, dict) else None
    if ptype:
        for f in _leading_comment_fields_for_type(gset, ptype):
            v = ev.get(f)
            if isinstance(v, str) and v:
                return v[:400]
    # fallback: contiguous run of comment tokens ending on line above event line
    tokens = getattr(scan, "tokens", None) or []
    ev_line = ev.get("line")
    if ev_line is None:
        return ""
    comment_kinds = _comment_kinds_for_gset(gset)
    # collect comments by line
    by_line = {}
    for t in tokens:
        if t.get("type") in comment_kinds:
            ln = t.get("line")
            if ln is not None:
                by_line.setdefault(ln, []).append(t.get("text", ""))
    start = rr.leading_run_start(by_line, ev_line)
    if start == ev_line:
        return ""
    lines = [" ".join(by_line[ln]) for ln in range(start, ev_line) if ln in by_line]
    if not lines:
        return ""
    return "\n".join(lines)[:400]


def chunk_text(item, scan, source, def_fields=("name",)):
    """Chunk text for an Item. def_fields are the configured definition fields."""
    path = getattr(item, "path", "")
    name = getattr(item, "name", "")
    kind = getattr(item, "kind", "")
    if kind == "file":
        parts = [path]
        for t in (getattr(scan, "tokens", None) or []):
            txt = t.get("text")
            if txt:
                parts.append(txt)
        return " ".join(parts)
    # the event that produced this Item: same start, type and definition field value
    ev = {}
    for e in (getattr(scan, "events", None) or []):
        if (e.get("start") == getattr(item, "start", None) and (e.get("type") or "unknown") == kind
                and any(e.get(f) == name for f in def_fields)):
            ev = e
            break
    doc = _event_doc_text(ev, scan, getattr(scan, "gset", None) or [])
    start = getattr(item, "start", 0) or 0
    src_bytes = source.encode("utf-8") if isinstance(source, str) else (source or b"")
    prefix = src_bytes[start:start + 400].decode("utf-8", "replace")
    parts = [path, name, kind]
    if doc:
        parts.append(doc)
    if prefix:
        parts.append(prefix)
    return " ".join(parts)

class Graph:
    def __init__(self, nodes):
        self.nodes = sorted(nodes)
        self._w = {}  # (src,dst)->weight
        self._out = {}
        self._in = {}  # dst -> {src: weight}, insertion-ordered
        self._name_w = {}  # (dst, name) -> {src: identifier-edge weight}
        self._unnamed_w = {}  # dst -> {src: weight} (edges with no name)

    def add(self, src, dst, w, name=None):
        """Add weight w to src->dst. An identifier edge passes the mentioned
        name, so the weight is also kept per (dst, name)."""
        if src == dst or w == 0:
            return
        self._w[(src, dst)] = self._w.get((src, dst), 0.0) + w
        self._out[src] = self._out.get(src, 0.0) + w
        into = self._in.setdefault(dst, {})
        into[src] = into.get(src, 0.0) + w
        if name is not None:
            by_name = self._name_w.setdefault((dst, name), {})
            by_name[src] = by_name.get(src, 0.0) + w
        else:
            unnamed = self._unnamed_w.setdefault(dst, {})
            unnamed[src] = unnamed.get(src, 0.0) + w

    def weight(self, src, dst):
        return self._w.get((src, dst), 0.0)

    def out_weight(self, src):
        return self._out.get(src, 0.0)

    def in_edges(self, dst):
        """(src, weight) pairs into dst, aggregated by src."""
        return list(self._in.get(dst, {}).items())

    def name_in_edges(self, dst, name):
        """(src, weight) pairs of the identifier edges into dst that mention name."""
        return list(self._name_w.get((dst, name), {}).items())

    def unnamed_in_edges(self, dst):
        """(src, weight) pairs of edges into dst with no identifier name."""
        return list(self._unnamed_w.get(dst, {}).items())

    @property
    def edges(self):
        return [{"src": s, "dst": d, "weight": w} for (s, d), w in self._w.items()]


def build_graph(scans, items, cfg, idents=None, extra_nodes=None):
    """Build the file graph."""
    nodes = [s.path for s in scans]
    for n in (extra_nodes or []):
        if n not in nodes:
            nodes.append(n)
    node_set = set(nodes)
    g = Graph(nodes)
    # defs by name -> files
    defs_by_name = {}
    defs_in_file = set()
    file_has_def = set()
    for it in items:
        if getattr(it, "kind", None) == "file":
            continue
        name = it.name
        defs_by_name.setdefault(name, set()).add(it.path)
        defs_in_file.add((it.path, name))
        file_has_def.add(it.path)
    def_count = {name: len(paths) for name, paths in defs_by_name.items()}

    # mentions per file
    for scan in scans:
        A = scan.path
        keep = rr.region_keep(scan, "outside")
        ref_field = getattr(cfg, "reference_field", "callee")
        mentions = rr.file_mentions(scan, ref_field, keep, event_keep=keep)

        A_has_def = A in file_has_def
        # identifier edges
        for name, c in mentions.items():
            definers = defs_by_name.get(name)
            if not definers:
                continue
            mul = 1.0
            if def_count.get(name, 0) > rr.COMMON_NAME_FILES:
                mul *= 0.1
            if len(name) >= 8 and ("_" in name or _CAMEL.search(name)):
                mul *= 10.0
            if idents and name in idents:
                mul *= 10.0
            w = mul * math.sqrt(c)
            if not A_has_def:
                w *= 0.1
            for B in definers:
                if B == A:
                    continue
                g.add(A, B, w, name)

        # path-mention edges: damped like identifier edges when A has no Definition
        path_w = 1.0 if A_has_def else 0.1
        for target in rr.path_mentions(scan, node_set, keep):
            g.add(A, target, path_w)

    # configured edges
    for row in (getattr(cfg, "edges", None) or []):
        for scan in scans:
            A = scan.path
            for target in rr.configured_targets(scan, row, node_set, lambda pos: True):
                g.add(A, target, 1.0)
    return g

def pagerank(graph, seeds=None):
    """PageRank power method."""
    nodes = list(graph.nodes)
    n = len(nodes)
    if n == 0:
        return {}, 0
    node_set = set(nodes)
    if seeds:
        seed_set = set(s for s in seeds if s in node_set)
    else:
        seed_set = set()
    if seed_set:
        p = {node: (1.0 / len(seed_set) if node in seed_set else 0.0) for node in nodes}
    else:
        p = {node: 1.0 / n for node in nodes}
    rank = dict(p)
    damping = 0.85
    for it in range(1, 101):
        new = {}
        # dangling mass
        dangling = sum(rank[node] for node in nodes if graph.out_weight(node) == 0)
        for node in nodes:
            incoming = 0.0
            for src, w in graph.in_edges(node):
                out = graph.out_weight(src)
                if out > 0:
                    incoming += rank[src] * w / out
            new[node] = (1.0 - damping) * p[node] + damping * (incoming + dangling * p[node])
        # normalize? not strictly needed but keeps stability
        s = sum(new.values())
        if s > 0:
            for node in nodes:
                new[node] /= s
        diff = sum(abs(new[node] - rank[node]) for node in nodes)
        rank = new
        if diff < 1e-9:
            return rank, it
    return rank, 100

def item_scores(graph, rank, items):
    """Set and return the score of every Item (list aligned with items).

    A File_Item scores the rank of its file. A Definition named n in file B
    scores the sum over in-edges A->B of rank(A) * w_n(A->B) / out(A), where
    w_n is the identifier-edge weight for n, divided by the number of
    Definitions named n in B."""
    same_name = {}
    for it in items:
        if it.kind != "file":
            same_name[(it.path, it.name)] = same_name.get((it.path, it.name), 0) + 1
    out = []
    for it in items:
        if it.kind == "file":
            score = rank.get(it.path, 0.0)
        else:
            score = 0.0
            for src, w in graph.name_in_edges(it.path, it.name):
                total = graph.out_weight(src)
                if total > 0:
                    score += rank.get(src, 0.0) * w / total
            score /= same_name[(it.path, it.name)]
        it.score = score
        out.append(score)
    return out


def item_order_key(it, rank):
    """Sort key for Items: score, then file rank, then path, line, start, name."""
    return (-it.score, -rank.get(it.path, 0.0), it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", ""))


def estimate_tokens(text):
    return math.ceil(len(text.encode("utf-8")) / 4)


def terms(text):
    """Split text into BM25 terms."""
    if text is None:
        return []
    out = []
    for m in _WORD_RE.finditer(text):
        t = m.group(0).lower()
        if len(t) <= 1:
            continue
        out.append(t)
    return out


def bm25(query_terms, chunk_terms_list, k1=1.2, b=0.75):
    """BM25 scores per chunk (one per chunk)."""
    N = len(chunk_terms_list)
    if N == 0:
        return []
    # document frequencies
    df = {}
    for ch in chunk_terms_list:
        seen = set(ch)
        for t in seen:
            df[t] = df.get(t, 0) + 1
    avgdl = sum(len(ch) for ch in chunk_terms_list) / N if N else 0.0
    scores = []
    qset = list(query_terms)
    for ch in chunk_terms_list:
        if not ch:
            scores.append(0.0)
            continue
        tf = {}
        for t in ch:
            tf[t] = tf.get(t, 0) + 1
        dl = len(ch)
        score = 0.0
        for t in qset:
            n = df.get(t, 0)
            if n == 0:
                continue
            idf = math.log(1.0 + (N - n + 0.5) / (n + 0.5))
            f = tf.get(t, 0)
            if f == 0:
                continue
            denom = f + k1 * (1.0 - b + b * (dl / avgdl if avgdl else 0.0))
            score += idf * (f * (k1 + 1.0) / denom)
        scores.append(score)
    return scores


def rrf(rankings, k=60):
    """Reciprocal Rank Fusion. rankings: lists of keys, best first."""
    scores = {}
    for ranking in rankings:
        for pos, key in enumerate(ranking, start=1):
            scores[key] = scores.get(key, 0.0) + 1.0 / (k + pos)
    return scores


def _render_line_for_item(it):
    if getattr(it, "kind", None) == "file":
        return it.path
    src_line = getattr(it, "source_line", "") or ""
    if not src_line:
        src_line = it.name
    return "  %d: %s" % (getattr(it, "line", 1), src_line)


def render(items, rank, budget, header):
    """Budgeted render. The header is not counted against the budget."""
    if budget <= 0:
        return header
    ordered = sorted(items, key=lambda it: item_order_key(it, rank))
    # greedy budget
    chosen = []
    shown_files = set()
    used = 0
    for it in ordered:
        cost = 0
        if it.path not in shown_files:
            cost += estimate_tokens(it.path + "\n")
        line = _render_line_for_item(it)
        cost += estimate_tokens(line + "\n")
        if used + cost <= budget:
            chosen.append(it)
            shown_files.add(it.path)
            used += cost
        # else skip and continue
    # group by file in file-rank order
    file_order = {}
    for it in chosen:
        if it.path not in file_order:
            fr = rank.get(it.path, 0.0) if isinstance(rank, dict) else 0.0
            file_order[it.path] = fr
    files_sorted = sorted(file_order.keys(), key=lambda p: (-file_order[p], p))
    by_file = {}
    for it in chosen:
        by_file.setdefault(it.path, []).append(it)
    for p in by_file:
        by_file[p].sort(key=lambda it: (getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", "")))
    out = header
    for p in files_sorted:
        out += p + "\n"
        for it in by_file[p]:
            if getattr(it, "kind", None) == "file":
                continue
            out += _render_line_for_item(it) + "\n"
    # update budget line? header already contains it; caller is responsible
    return out

class ScanEnv:
    def __init__(self, lasp, root, gset, cfg, with_regions, cache=None, digests=None, identity=None):
        self.lasp = lasp
        self.root = root
        self.gset = gset
        self.cfg = cfg
        self.with_regions = with_regions
        self.cache = cache if cache is not None else _null_cache()
        self.digests = digests if digests is not None else {}
        self.identity = identity


def _null_cache():
    return cache.NullCache()


def run_call(env, spec, file, file_sha=None):
    """Run one LASP call, through the cache when the call is eligible.
    Returns (records_or_None, error_or_None, rc, cmd)."""
    argv = cache.build_argv(spec, file)
    cmd = [env.lasp] + argv
    key = cache.call_key(env.identity, env.digests, spec, file_sha)
    payload = env.cache.get(key) if key else None
    if payload is not None:
        try:
            return (tk.parse_jsonl(payload), None, 0, cmd)
        except ValueError:
            pass
    # the isolated call runs in an empty directory, created only on a miss
    workdir = tempfile.TemporaryDirectory() if spec.isolated else contextlib.nullcontext(None)
    with workdir as cwd:
        rc, stdout, err = tk.run_raw(env.lasp, argv, cwd)
    if rc is None:
        return (None, "error: failed to run: %s (%s)" % (" ".join(cmd), err), None, cmd)
    if rc != 0:
        msg = err.strip().split("\n")[0] if err.strip() else "error: command failed (exit %d): %s" % (rc, " ".join(cmd))
        return (None, msg, rc, cmd)
    records = tk.parse_jsonl(stdout)
    if key and cache.inputs_unchanged(env, file, spec, file_sha):
        env.cache.put(key, stdout)
    return (records, None, 0, cmd)


class Scan:
    def __init__(self, path, source=""):
        self.path = path
        self.source = source
        self.events = []
        self.tokens = []
        self.test_regions = []
        self.test_events = []  # the regions grammar's events (a named test block is a name of the change)
        self.edge_events = []  # (grammar_path, events)
        self.grammar_names = []
        self.has_grammar = False
        self.gset = []
        self.error = None


def _test_block_events(env, rel, full, fsha):
    """The events of the `[tests] regions_grammar` for one file: (events or None when no regions grammar covers the
    file, grammar path, None) or (None, grammar path, (error, rc, cmd)) when the lasp run fails."""
    rg = getattr(env.cfg.tests, "regions_grammar", None)
    if not rg:
        return None, None, None
    rg_path = rg if os.path.isabs(rg) else os.path.join(env.root, rg)
    # run only when the regions grammar's extensions match the file
    try:
        import tomllib
        with open(rg_path, "rb") as f:
            rg_data = tomllib.load(f)
        rg_exts = ((rg_data.get("language") or {}).get("extensions") or [])
    except Exception:
        rg_exts = []
    if not any(os.path.basename(rel).endswith(ext) for ext in rg_exts):
        return None, rg_path, None
    recs, err, rc, cmd = run_call(env, cache.Call_Spec(options=("--jsonl",), grammar=rg_path, isolated=False), full, fsha)
    if err is not None:
        return None, rg_path, (err, rc, cmd)
    return recs, rg_path, None


def _add_test_block_events(env, scans):
    """Give changed test files the named blocks of the regions grammar (`test_events`), as a production file's
    regions get them in `_scan_one`, so a test file's named tests are names of the change. Their test_regions stay
    empty: a test file has no production definitions to exclude."""
    for scan in scans:
        full = os.path.join(env.root, scan.path)
        try:
            with open(full, "rb") as f:
                fsha = hashlib.sha256(f.read()).hexdigest()
        except OSError:
            continue
        recs, _rg, failure = _test_block_events(env, scan.path, full, fsha)
        if recs is not None and failure is None:
            scan.test_events = list(recs)


def _scan_one(env, rel, repo_paths=None):
    scan = Scan(rel)
    full = os.path.join(env.root, rel)
    try:
        with open(full, "rb") as f:
            raw = f.read()
    except OSError as e:
        scan.error = "error: cannot read %s: %s" % (rel, e)
        return scan
    scan.source = io.TextIOWrapper(io.BytesIO(raw), encoding="utf-8", errors="replace").read()
    fsha = hashlib.sha256(raw).hexdigest()
    repo_path = (repo_paths or {}).get(rel, rel)
    matched = grammars_for(rel, env.gset)
    scan.gset = matched
    scan.has_grammar = bool(matched)
    # collect events per grammar
    seen = set()
    merged = []
    for g in matched:
        recs, err, rc, cmd = run_call(env, cache.Call_Spec(options=("--jsonl",), grammar=g.path, isolated=False), full, fsha)
        if err is not None:
            scan.error = err
            scan._rc = rc
            scan._cmd = cmd
            return scan
        for ev in recs:
            key = (ev.get("start"), ev.get("type"), ev.get("name"))
            if key in seen:
                continue
            seen.add(key)
            merged.append(ev)
        scan.grammar_names.append(g.path)
    scan.events = merged

    # tokens
    if matched:
        spec = cache.Call_Spec(options=("--tokens", "--jsonl", "--token-text"), grammar=matched[0].path, isolated=False)
    else:
        spec = cache.Call_Spec(options=("--tokens", "--jsonl", "--token-text"), grammar=None, isolated=True)
    recs, err, rc, cmd = run_call(env, spec, os.path.abspath(full), fsha)
    if err is not None:
        scan.error = err
        scan._rc = rc
        scan._cmd = cmd
        return scan
    scan.tokens = recs

    # test regions
    if env.with_regions and not rr.is_test_file(repo_path, env.cfg):
        recs, rg_path, failure = _test_block_events(env, rel, full, fsha)
        if failure is not None:
            scan.error, scan._rc, scan._cmd = failure
            return scan
        if recs is not None:
            # regions span [start, largest extent field value of the event)
            scan.test_regions = _regions_from_events(recs, rg_path)
            scan.test_events = list(recs)

    # configured edge events
    for row in (getattr(env.cfg, "edges", None) or []):
        grammar = row["grammar"] if isinstance(row, dict) else row.grammar
        gpath = grammar if os.path.isabs(grammar) else os.path.join(env.root, grammar)
        try:
            import tomllib
            with open(gpath, "rb") as f:
                eg_data = tomllib.load(f)
            eg_exts = ((eg_data.get("language") or {}).get("extensions") or [])
        except Exception:
            eg_exts = []
        base = os.path.basename(rel)
        if not any(base.endswith(ext) for ext in eg_exts):
            continue
        recs, err, rc, cmd = run_call(env, cache.Call_Spec(options=("--jsonl",), grammar=gpath, isolated=False), full, fsha)
        if err is not None:
            scan.error = err
            scan._rc = rc
            scan._cmd = cmd
            return scan
        scan.edge_events.append((grammar, recs))

    return scan


def _regions_from_events(events, grammar_path):
    # read extent field names from grammar
    import tomllib
    try:
        with open(grammar_path, "rb") as f:
            data = tomllib.load(f)
    except Exception:
        data = {}
    ext_by_type = {}
    for pat in data.get("patterns") or []:
        if not isinstance(pat, dict):
            continue
        ptype = pat.get("type")
        if not isinstance(ptype, str):
            continue
        for ext in pat.get("extent") or []:
            if isinstance(ext, dict) and isinstance(ext.get("field"), str):
                ext_by_type.setdefault(ptype, []).append(ext["field"])
    regions = []
    for ev in events:
        ptype = ev.get("type")
        end_val = None
        for f in ext_by_type.get(ptype, []):
            v = ev.get(f)
            if isinstance(v, int):
                if end_val is None or v > end_val:
                    end_val = v
        if end_val is not None and "start" in ev:
            regions.append((ev["start"], end_val, ev.get("line")))
    regions.sort()
    return regions


def scan_fileset(env, files, jobs, keep_going, repo_paths=None):
    results = [None] * len(files)

    def work(i, rel):
        return i, _scan_one(env, rel, repo_paths)

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs)) as ex:
        futs = [ex.submit(work, i, rel) for i, rel in enumerate(files)]
        for fut in concurrent.futures.as_completed(futs):
            i, scan = fut.result()
            results[i] = scan
    # report in file-set order
    failed = 0
    for rel, scan in zip(files, results):
        if scan is None or scan.error:
            failed += 1
            if keep_going:
                msg = scan.error if scan else "error: scan failed: %s" % rel
                eprint("warning: skipped %s: %s" % (rel, msg))
    if not keep_going:
        # fatal: the first failing file in file-set order
        for scan in results:
            if scan is not None and scan.error:
                rc = getattr(scan, "_rc", None)
                cmd = getattr(scan, "_cmd", None)
                if cmd and rc is not None:
                    eprint("error: command failed (exit %d): %s" % (rc, " ".join(cmd)))
                eprint(scan.error)
                sys.exit(2)
    good = [scan for scan in results if scan is not None and not scan.error]
    return good, failed

# Help tables. `--help`, `<subcommand> --help` and the usage printed with a
# usage error are all rendered from these rows, so they cannot drift apart.
# Option rows: (flag, value, default and range, description).
_COMMON_OPTIONS = [
    ("--config", "<path>", "default: <top level>/.repomap.toml",
     "read this config file instead"),
    ("--include-tests", "", "default: off",
     "keep the files matching [tests] files and the regions of [tests] regions_grammar"),
    ("--jobs", "<n>", "1-64, default: min(8, CPUs)", "parallel lasp processes"),
    ("--keep-going", "", "default: off, the first failing lasp run exits 2",
     "skip a file whose lasp run fails, warn on stderr and count it in the map header"),
    ("--no-cache", "", "default: off",
     "disable the LASP-output cache for this run"),
    ("-h, --help", "", "", "print this help and exit 0 (works outside a git repository)"),
]
_SUBCOMMANDS = [
    {
        "name": "map", "args": "[options]",
        "purpose": "ranked, budgeted map of files and definitions (the default)",
        "when": "orient in a repository or one area of it before reading files",
        "about": [
            "Prints the highest-ranked files and definitions, grouped by file, until the"
            " token budget is spent. Rank is PageRank over a file graph whose edges are"
            " name references (a file mentions a name another file defines), path"
            " mentions and the configured [[edges]]. A definition scores by the"
            " references to its own name; a file without definitions is one item.",
        ],
        "output": [
            "# repomap: <files> files (<n> with a grammar), <n> definitions, <n> file items",
            "# dropped: excluded <n>, oversized <n>, binary <n>, missing <n>, tests <n>"
            " (or `tests included`, `no [tests] configured`; `, failed <n>` with --keep-going)",
            "# budget: <used>/<budget> tokens (estimated: ceil(bytes/4)); pagerank <n> iterations",
            "# names are matched by name; same-named definitions are conflated",
            "# built from: commit <sha> clean|dirty <n>; binary <version> <hash>;"
            " config <path> <hash>|none; grammars <n> <hash>   what the map was built from",
            "<path>                      one line per file, best file first",
            "  <line>: <source line>     its definitions in line order",
        ],
        "options": [
            ("--budget", "<n>", "0-1000000, default: 1024",
             "token budget for the body, estimated as ceil(bytes/4); 0 prints only the header"),
            ("--seed", "<path>", "repeatable",
             "personalize the rank toward this file; relative to the current directory,"
             " must be in the file set (else exit 2)"),
            ("--ident", "<name>", "repeatable, 1-128 bytes",
             "personalize toward files with <name> as a path segment and weight"
             " references to <name> x10"),
            ("--label", "<label>", "",
             "personalize toward the files of a label (see labels); an unknown label"
             " prints a note and is ignored"),
        ],
        "examples": [
            "repomap.sh lasp map --budget 2000",
            "repomap.sh lasp map --seed <path> --budget 800",
            "repomap.sh lasp map --ident <name> --label <label>",
        ],
    },
    {
        "name": "search", "args": "<query> [options]",
        "purpose": "rank definitions and file items against a query",
        "when": "find code by name or by a description in words",
        "about": [
            "An item's text is its path, name, kind, leading doc comment and first 400"
            " bytes. A definition whose name equals the whole query always ranks first."
            " Ranks: lexical = BM25 over the item text; fused = RRF of the lexical order"
            " and the map's order of the lexical top max(--top, 20), so the map only"
            " reorders lexical hits; embed = cosine similarity of static embeddings only."
            " --embed adds the embedding order to fused as a third RRF input. Without the"
            " model, --embed prints one stderr line and runs the fused search, while"
            " --rank embed exits 2. --embed with --rank lexical or embed exits 2.",
        ],
        "output": [
            "# built from: ...                       first line, as in map; adds `model <id> <hash>` or"
            " `model unavailable` when --embed consulted the model",
            "<path>:<line> <name> (<kind>) <score>   kind: the LASP event type, or `file`",
            "(no matches)                            nothing matched (exit 0)",
        ],
        "options": [
            ("--top", "<n>", "1-1000, default: 20", "number of results"),
            ("--rank", "<name>", "lexical|fused|embed, default: fused", "ranking (see above)"),
            ("--embed", "", "default: off", "add the embedding order to the fused rank"),
            ("--label", "<label>", "",
             "only items that carry this label; an unknown label prints (no matches)"),
        ],
        "examples": [
            "repomap.sh lasp search <name> --rank lexical --top 5",
            "repomap.sh lasp search \"<words>\" --top 10",
            "repomap.sh lasp search \"<words>\" --embed --label <label>",
        ],
    },
    {
        "name": "labels", "args": "[options]",
        "purpose": "list labels with item counts and members",
        "when": "learn which areas exist, to pass one to map or search --label",
        "about": [
            "Label kinds: dir:<path> = the first label_depth directory segments;"
            " cluster:<words> = label propagation over the file graph, named by its"
            " three most distinctive name and path words (names change as the code"
            " changes); <name> = a row of labels_file.",
        ],
        "output": [
            "# built from: ...          first line, as in map",
            "<label>\\t<count>          every label, sorted",
            "<path>:<line> <name>      the members of each label, label by label",
            "(no cluster or side label)\\t<count>",
        ],
        "options": [],
        "examples": [
            "repomap.sh lasp labels",
            "repomap.sh lasp labels --include-tests",
        ],
    },
    {
        "name": "embed", "args": "[--fetch-model] [options]",
        "purpose": "report the static embedding model, or download it once",
        "when": "once, before the first search --embed or --rank embed",
        "about": [
            "map, search and labels need only python3 (3.11+), git and lasp. Embedding"
            " also needs the Python packages numpy, tokenizers and safetensors (the nix"
            " dev shell has them). Model directory: $REPOMAP_MODEL_DIR as given; else"
            " model_dir (relative to the top level) or $XDG_CACHE_HOME/repomap/models"
            " (default ~/.cache/repomap/models), each with a fixed revision subdirectory.",
        ],
        "output": [
            "# built from: ...                                      first line, as in map, with the model field",
            "model, revision, items, dimension, load_s, encode_s   one `key: value` line each",
            "fetched model to <dir>                                 with --fetch-model",
        ],
        "options": [
            ("--fetch-model", "", "default: off",
             "download and verify the model (about 64 MB); a failed download leaves no"
             " partial file and keeps an earlier verified model"),
        ],
        "examples": [
            "repomap.sh lasp embed --fetch-model",
            "repomap.sh lasp embed",
        ],
    },
    {
        "name": "cache", "args": "stats|clear [options]",
        "purpose": "show or delete the cache of LASP output",
        "when": "check the cache size, or start from an empty cache",
        "about": [
            "The cache holds the output of every lasp call, keyed by the file bytes, the"
            " grammar file, the call arguments and the lasp binary. Directory:"
            " $REPOMAP_CACHE_DIR, else cache_dir (relative to the top level), else"
            " $XDG_CACHE_HOME/repomap/lasp (default ~/.cache/repomap/lasp). clear deletes"
            " only the entries directories of the cache and nothing else.",
        ],
        "output": [
            "stats: cache, format, entries, bytes, limit, other formats   one `key: value` line each",
            "clear: cleared <n> entries, <bytes> bytes from <dir>",
        ],
        "options": [],
        "examples": [
            "repomap.sh lasp cache stats",
            "repomap.sh lasp cache clear",
        ],
    },
    {
        "name": "impact", "args": "[options] [<path> ...]",
        "purpose": "show which production files may be affected by a change",
        "when": "after editing, before finishing, to see likely dependents and test guards",
        "about": [
            "Builds the name-based graph over production files, takes changed names from"
            " git diff hunks (or whole files), and walks reverse edges to name dependent"
            " files and test guards. Relevance, not coverage: names are matched by name"
            " and same-named definitions are conflated (a name with 2-5 defining files is"
            " marked * and is walked; a name defined in more than 5 files is not"
            " walked). A changed line is attributed to the outermost (column 0)"
            " definition; pass --ident <name> to walk a nested method or closure. A"
            " dependent row with names and a path edge ends with `path <weight>`."
            " Depth default is 1; depth 2"
            " reaches nearly every file for hub files. Untracked files are named as not"
            " mapped and are not scanned. Requires git 2.28 or later."
            " --include-tests has no effect with impact (it exits 2).",
        ],
        "output": [
            "# impact: <changed> changed files (<mapped> mapped), <n> names walked, <n> dependent files (<n> shown), <n> guards (<n> shown)",
            "# source: ...              hunk or whole-file source and names",
            "# not mapped: untracked <n>, excluded <n>, not in file set <n>",
            "# names: <n> walked, <n> not walked (defined in more than 5 files)",
            "# budget: <used>/<budget> tokens (estimated: ceil(bytes/4))",
            "changed / dependents / guards / confirm sections",
        ],
        "options": [
            ("--base", "<rev>", "", "diff against this revision (cannot be used with paths)"),
            ("--depth", "<n>", "1-3, default: 1", "reverse-edge walk depth"),
            ("--whole-file", "", "default: off", "treat each changed file as whole-file touched"),
            ("--ident", "<name>", "repeatable, 1-128 bytes", "also walk this name/path seed"),
            ("--budget", "<n>", "0-1000000, default: 1024", "token budget for the body"),
        ],
        "examples": [
            "repomap.sh lasp impact",
            "repomap.sh lasp impact --base <rev> --depth 2",
            "repomap.sh lasp impact <path> --budget 800",
        ],
    },
]
_QUESTIONS = [
    ("what is in this repository, what matters most", "map --budget <n>"),
    ("what is related to the file I am editing", "map --seed <path>"),
    ("what surrounds a name", "map --ident <name>"),
    ("where is <name> defined", "search <name> --rank lexical"),
    ("where is the code that does <words>", "search \"<words>\" --embed"),
    ("which areas exist; stay inside one", "labels, then map or search --label <label>"),
    ("what does my change affect", "impact"),
]
_CONFIG_KEYS = [
    ("lasp", "the lasp binary, relative to the top level"),
    ("grammars", "grammar files or directories (default: .lasp/grammars if present)"),
    ("exclude", "path globs to drop (default: none)"),
    ("max_file_bytes", "larger files are dropped (default: 1048576)"),
    ("definition_field", "event field(s) naming a definition (default: \"name\")"),
    ("reference_field", "event field naming a reference (default: \"callee\")"),
    ("label_depth", "directory segments in a dir: label, 1-8 (default: 2)"),
    ("labels_file", "TOML file of [[label]] rows: name, paths and/or names globs"),
    ("model_dir", "embedding model directory (default: user cache)"),
    ("cache_dir", "LASP-output cache directory, relative to the top level (default: user cache)"),
    ("cache_max_bytes", "cache size bound, 1048576-1099511627776 (default: 268435456)"),
    ("tests", "[tests] files = path globs, regions_grammar = grammar of test regions"),
    ("edges", "[[edges]] grammar, field, resolve = file_dir|root: extra file edges"),
]
_EXIT_CODES = [
    ("0", "success, including a search that prints (no matches)"),
    ("2", "usage error, bad config, not a git repository, lasp binary missing, a"
          " failing lasp run (without --keep-going), or an unusable model"),
]
_PROG = "repomap.sh"
def _sub_row(name):
    for row in _SUBCOMMANDS:
        if row["name"] == name:
            return row
    return None
def _wrap(text, indent):
    return textwrap.fill(text, width=79, initial_indent=indent, subsequent_indent=indent)
def _option_lines(rows):
    out = []
    for flag, value, default, desc in rows:
        head = "  %s %s" % (flag, value) if value else "  %s" % flag
        text = desc + (" (%s)" % default if default else "")
        out.append(head)
        out.append(_wrap(text, "      "))
    return out
def _exit_lines():
    return [textwrap.fill(text, width=79, initial_indent="  %s  " % code, subsequent_indent="     ")
            for code, text in _EXIT_CODES]
def _help(sub=None):
    """Full help: the top level when sub is None, else one subcommand."""
    lines = []
    if sub is None:
        lines.append("Usage: %s [LASP_BINARY] [%s] [options]"
                     % (_PROG, "|".join(r["name"] for r in _SUBCOMMANDS)))
        lines.append("       %s [<subcommand>] --help" % _PROG)
        lines.append(_wrap(
            "Ranked, budgeted map and search of a git repository from LASP output. Run it"
            " inside a git work tree. The file set is the tracked files (git ls-files)"
            " minus exclude globs, symlinks, missing, oversized and binary files, and"
            " test files unless --include-tests.", ""))
        lines.append(_wrap(
            "LASP_BINARY: the first positional argument, else $LASP, else lasp in"
            " .repomap.toml, else lasp on PATH.", ""))
        lines.append("Subcommands:")
        for r in _SUBCOMMANDS:
            lines.append("  %-7s %s" % (r["name"], r["purpose"]))
            lines.append(_wrap("when: " + r["when"], "          "))
        lines.append("Which command for which question:")
        for question, command in _QUESTIONS:
            lines.append("  %-48s %s" % (question, command))
        lines.append("Options for every subcommand:")
        lines.extend(_option_lines(_COMMON_OPTIONS))
        lines.append("Configuration (.repomap.toml at the top level, or --config; all keys optional):")
        for key, text in _CONFIG_KEYS:
            lines.append("  %-17s %s" % (key, text))
        lines.append("Environment: LASP (binary), REPOMAP_MODEL_DIR, REPOMAP_CACHE_DIR, XDG_CACHE_HOME"
                     " (model and cache directories).")
        lines.append("Exit codes:")
        lines.extend(_exit_lines())
        lines.append("Examples:")
        for r in _SUBCOMMANDS:
            lines.append("  " + r["examples"][0])
        lines.append("  %s search --help" % _PROG)
        return "\n".join(lines) + "\n"
    r = _sub_row(sub)
    lines.append("Usage: %s [LASP_BINARY] %s %s" % (_PROG, r["name"], r["args"]))
    lines.append(_wrap(r["purpose"][0].upper() + r["purpose"][1:] + ". When: " + r["when"] + ".", ""))
    for para in r["about"]:
        lines.append(_wrap(para, ""))
    lines.append("Output:")
    lines.extend("  " + o for o in r["output"])
    lines.append("Options:")
    lines.extend(_option_lines(r["options"] + _COMMON_OPTIONS))
    lines.append("Exit codes:")
    lines.extend(_exit_lines())
    lines.append("Examples:")
    lines.extend("  " + e for e in r["examples"])
    return "\n".join(lines) + "\n"
def _usage():
    """Short usage printed with a usage error."""
    lines = ["Usage: %s [LASP_BINARY] [%s] [options]"
             % (_PROG, "|".join(r["name"] for r in _SUBCOMMANDS))]
    for r in _SUBCOMMANDS:
        flags = " ".join(o[0] for o in r["options"])
        lines.append("  %s %s%s" % (r["name"], r["args"], ("  " + flags) if flags else ""))
    lines.append("  common: " + " ".join(o[0] for o in _COMMON_OPTIONS))
    lines.append("Run %s [<subcommand>] --help for defaults, output, exit codes and examples." % _PROG)
    return "\n".join(lines) + "\n"


# every option except --seed and --ident may be given once
_SINGLE_OPTIONS = {
    "--config", "--jobs", "--budget", "--label", "--top", "--rank",
    "--include-tests", "--keep-going", "--embed", "--fetch-model", "--no-cache",
    "--base", "--depth", "--whole-file",
}


def _parse_args(argv):
    args = list(argv)
    # first arg may be binary, subcommand, or option
    subcommands = {"map", "search", "labels", "embed", "cache", "impact"}
    lasp_pos = None
    sub = "map"
    i = 0
    if i < len(args) and not args[i].startswith("-") and args[i] not in subcommands:
        # could be binary
        lasp_pos = args[i]
        i += 1
    if i < len(args) and args[i] in subcommands:
        sub = args[i]
        i += 1
    if "-h" in args[i:] or "--help" in args[i:]:
        sys.stdout.write(_help(sub if i > 0 and args[i - 1] == sub else None))
        sys.exit(0)
    opts = {
        "config": None, "include_tests": False, "jobs": None, "keep_going": False, "no_cache": False,
        "budget": 1024, "seed": [], "ident": [], "label": None,
        "top": 20, "rank": "fused", "embed": False, "fetch_model": False,
        "query": None,
        "base": None, "depth": 1, "whole_file": False, "paths": [],
    }
    rest = []
    seen_options = set()
    while i < len(args):
        a = args[i]
        if a in _SINGLE_OPTIONS:
            if a in seen_options:
                die("error: %s given more than once" % a)
            seen_options.add(a)
        if a == "--config":
            i += 1
            if i >= len(args): die("error: --config expects a value\n" + _usage())
            opts["config"] = args[i]
        elif a == "--include-tests":
            opts["include_tests"] = True
        elif a == "--jobs":
            i += 1
            if i >= len(args): die("error: --jobs expects an integer 1-64")
            try:
                n = int(args[i])
            except ValueError:
                die("error: --jobs expects an integer 1-64")
            if n < 1 or n > 64:
                die("error: --jobs expects an integer 1-64")
            opts["jobs"] = n
        elif a == "--keep-going":
            opts["keep_going"] = True
        elif a == "--no-cache":
            opts["no_cache"] = True
        elif a == "--budget":
            i += 1
            if i >= len(args): die("error: --budget expects an integer 0-1000000")
            try:
                n = int(args[i])
            except ValueError:
                die("error: --budget expects an integer 0-1000000")
            if n < 0 or n > 1000000:
                die("error: --budget expects an integer 0-1000000")
            opts["budget"] = n
        elif a == "--seed":
            i += 1
            if i >= len(args): die("error: --seed expects a value")
            opts["seed"].append(args[i])
        elif a == "--ident":
            i += 1
            if i >= len(args): die("error: --ident expects a value")
            v = args[i]
            if len(v.encode("utf-8")) < 1 or len(v.encode("utf-8")) > 128:
                die("error: --ident expects a value (1-128 bytes)")
            opts["ident"].append(v)
        elif a == "--label":
            i += 1
            if i >= len(args): die("error: --label expects a value")
            opts["label"] = args[i]
        elif a == "--top":
            i += 1
            if i >= len(args): die("error: --top expects an integer 1-1000")
            try:
                n = int(args[i])
            except ValueError:
                die("error: --top expects an integer 1-1000")
            if n < 1 or n > 1000:
                die("error: --top expects an integer 1-1000")
            opts["top"] = n
        elif a == "--rank":
            i += 1
            if i >= len(args): die("error: --rank expects a value")
            opts["rank"] = args[i]
        elif a == "--embed":
            opts["embed"] = True
        elif a == "--fetch-model":
            opts["fetch_model"] = True
        elif a == "--base":
            i += 1
            if i >= len(args): die("error: --base expects a revision")
            opts["base"] = args[i]
        elif a == "--depth":
            i += 1
            if i >= len(args): die("error: --depth expects an integer 1-3")
            try:
                n = int(args[i])
            except ValueError:
                die("error: --depth expects an integer 1-3")
            if n < 1 or n > 3:
                die("error: --depth expects an integer 1-3")
            opts["depth"] = n
        elif a == "--whole-file":
            opts["whole_file"] = True
        elif a.startswith("-"):
            die("error: unknown option: %s\n%s" % (a, _usage()))
        else:
            rest.append(a)
        i += 1
    if sub == "search":
        if len(rest) != 1:
            die("error: search expects exactly one query\n%s" % _usage())
        opts["query"] = rest[0]
    elif sub == "cache":
        if opts["no_cache"]:
            die("error: --no-cache has no effect with cache")
        if len(rest) != 1 or rest[0] not in ("stats", "clear"):
            die("error: cache expects stats or clear\n%s" % _usage())
        opts["cache_action"] = rest[0]
    elif sub == "impact":
        opts["paths"] = rest
        if opts["include_tests"]:
            die("error: --include-tests has no effect with impact (tests are always scanned as guards)")
        if opts["seed"]:
            die("error: --seed has no effect with impact; pass the files as arguments")
    elif rest:
        # could be extra positional
        die("error: unexpected argument: %s\n%s" % (rest[0], _usage()))
    # rank validation (stage 4 extends to embed)
    allowed_ranks = {"fused", "lexical", "embed"}
    if opts["rank"] not in allowed_ranks:
        die("error: --rank expects fused, lexical or embed")
    if opts.get("embed") and opts["rank"] == "lexical":
        die("error: --embed has no effect with --rank lexical")
    if opts.get("embed") and opts["rank"] == "embed":
        die("error: --embed has no effect with --rank embed")
    return lasp_pos, sub, opts


def load_side_labels(path):
    import tomllib
    try:
        with open(path, "rb") as f:
            data = tomllib.load(f)
    except FileNotFoundError:
        die("error: config not found: %s" % path)
    except tomllib.TOMLDecodeError as e:
        die("error: labels file: %s: %s" % (path, e))
    rows = data.get("label")
    if rows is None:
        return []
    if not isinstance(rows, list):
        die("error: labels file: label must be an array")
    out = []
    for i, row in enumerate(rows):
        if not isinstance(row, dict):
            die("error: labels file: row %d: expected table" % i)
        name = row.get("name")
        if not isinstance(name, str) or len(name.encode("utf-8")) < 1 or len(name.encode("utf-8")) > 64:
            die("error: labels file: row %d: bad name" % i)
        paths = row.get("paths")
        names = row.get("names")
        if paths is not None and (not isinstance(paths, list) or not all(isinstance(x, str) for x in paths)):
            die("error: labels file: row %d: paths must be array of strings" % i)
        if names is not None and (not isinstance(names, list) or not all(isinstance(x, str) for x in names)):
            die("error: labels file: row %d: names must be array of strings" % i)
        if paths is None and names is None:
            die("error: labels file: row %d: needs paths or names" % i)
        # normalize to what side_labels expects
        out.append({"name": name, "paths": paths, "names": names})
    return out


def dir_label(path, depth=2):
    d = os.path.dirname(path)
    if not d or d == ".":
        return "dir:."
    parts = d.replace("\\", "/").split("/")
    parts = [p for p in parts if p and p != "."]
    if not parts:
        return "dir:."
    return "dir:" + "/".join(parts[:max(1, int(depth))])


def _dir_last_segment(dir_lbl):
    # dir:. -> root, dir:a/b -> b
    if dir_lbl == "dir:.":
        return "root"
    val = dir_lbl[len("dir:"):] if dir_lbl.startswith("dir:") else dir_lbl
    parts = [p for p in val.split("/") if p]
    return parts[-1] if parts else "root"


def cluster_labels(graph, items, label_depth=2):
    """Label propagation clustering; returns dict path->cluster label."""
    nodes = list(graph.nodes)
    n = len(nodes)
    if n == 0:
        return {}
    # undirected pair weight w(a->b) + w(b->a) and degrees
    deg = {node: 0.0 for node in nodes}
    pair_w = {}
    for i, a in enumerate(nodes):
        for j, b in enumerate(nodes):
            if i >= j:
                continue
            wsum = graph.weight(a, b) + graph.weight(b, a)
            if wsum != 0:
                pair_w[(a, b)] = wsum
    for (a, b), wsum in pair_w.items():
        deg[a] = deg.get(a, 0.0) + wsum
        deg[b] = deg.get(b, 0.0) + wsum

    # initial labels = index in sorted order
    idx = {node: i for i, node in enumerate(nodes)}
    lab = {node: idx[node] for node in nodes}

    for _round in range(30):
        changed = False
        for node in nodes:
            # neighbor weights by label
            scores = {}
            for other in nodes:
                if other == node:
                    continue
                a, b = (node, other) if node <= other else (other, node)
                wsum = pair_w.get((a, b), 0.0)
                if wsum == 0:
                    continue
                da = deg.get(node, 0.0)
                db = deg.get(other, 0.0)
                if da <= 0 or db <= 0:
                    continue
                u = wsum / math.sqrt(da * db)
                l = lab[other]
                scores[l] = scores.get(l, 0.0) + u
            if not scores:
                continue
            # largest summed weight, ties to smallest label
            best = max(scores.keys(), key=lambda l: (scores[l], -l))
            if best != lab[node]:
                lab[node] = best
                changed = True
        if not changed:
            break

    # groups
    groups = {}
    for node in nodes:
        groups.setdefault(lab[node], []).append(node)
    # only clusters with >=2
    clusters = [sorted(members) for members in groups.values() if len(members) >= 2]
    if not clusters:
        return {}
    # order for naming: larger first, then smallest member path
    clusters.sort(key=lambda c: (-len(c), c[0]))
    N = len(clusters)

    # build bags
    defs_by_file = {}
    has_def = set()
    for it in items:
        if getattr(it, "kind", None) == "file":
            continue
        defs_by_file.setdefault(it.path, []).append(it)
        has_def.add(it.path)

    cluster_bags = []
    for members in clusters:
        bag = []
        for p in members:
            # def names
            for it in defs_by_file.get(p, []):
                bag.extend(terms(getattr(it, "name", "") or ""))
            # path terms always
            bag.extend(terms(p))
        cluster_bags.append(bag)

    # df over clusters
    df = {}
    for bag in cluster_bags:
        for t in set(bag):
            df[t] = df.get(t, 0) + 1

    used_names = set()
    result = {}
    for ci, members in enumerate(clusters):
        bag = cluster_bags[ci]
        tf = {}
        for t in bag:
            tf[t] = tf.get(t, 0) + 1
        cand = list(tf.keys())
        if N >= 4:
            cand = [t for t in cand if df.get(t, 0) <= 0.25 * N]
        scored = []
        for t in cand:
            score = tf[t] * math.log(1.0 + (N / df.get(t, 1)))
            scored.append((t, score))
        scored.sort(key=lambda x: (-x[1], x[0]))
        top = [t for t, _ in scored[:3]]
        if not top:
            # fallback: dir-<last segment of cluster's most common directory label>
            dir_counts = {}
            for p in members:
                dl = dir_label(p, label_depth)
                dir_counts[dl] = dir_counts.get(dl, 0) + 1
            # most common, ties by smallest label
            best_dir = min(dir_counts.keys(), key=lambda d: (-dir_counts[d], d))
            base = "dir-" + _dir_last_segment(best_dir)
        else:
            base = "-".join(top)
        name = base
        if name in used_names:
            suf = 2
            while "%s-%d" % (name, suf) in used_names:
                suf += 1
            name = "%s-%d" % (name, suf)
        used_names.add(name)
        label = "cluster:" + name
        for p in members:
            result[p] = label
    return result


def side_labels(rows, items):
    """Apply side-file label rows. Returns (dict[item_key]->[labels], warnings)."""
    warnings = []
    out = {}
    if not rows:
        return out, warnings
    for idx, row in enumerate(rows):
        if not isinstance(row, dict):
            raise ValueError("label row %d: expected table" % idx)
        name = row.get("name")
        if not isinstance(name, str) or len(name.encode("utf-8")) < 1 or len(name.encode("utf-8")) > 64:
            raise ValueError("label row %d: bad name" % idx)
        paths = row.get("paths")
        names = row.get("names")
        if paths is not None:
            if not isinstance(paths, list) or not all(isinstance(x, str) for x in paths):
                raise ValueError("label row %d: paths must be array of strings" % idx)
        if names is not None:
            if not isinstance(names, list) or not all(isinstance(x, str) for x in names):
                raise ValueError("label row %d: names must be array of strings" % idx)
        if paths is None and names is None:
            raise ValueError("label row %d: needs paths or names" % idx)
        matched_any = False
        for it in items:
            p = getattr(it, "path", "")
            nm = getattr(it, "name", "")
            ok = True
            if paths is not None:
                ok = ok and any(glob_match(pat, p) for pat in paths)
            if names is not None:
                ok = ok and any(glob_match(pat, nm) for pat in names)
            if ok:
                matched_any = True
                k = _item_key(it)
                out.setdefault(k, [])
                if name not in out[k]:
                    out[k].append(name)
        if not matched_any:
            warnings.append("warning: label %s: row %d matches nothing" % (name, idx))
    return out, warnings


def _load_side_rows(cfg, root):
    if not cfg.labels_file:
        return []
    p = cfg.labels_file
    if not os.path.isabs(p):
        p = os.path.join(root, p)
    return load_side_labels(p)


def _compute_all_labels(items, graph, cfg, side_rows):
    dir_depth = getattr(cfg, "label_depth", 2) or 2
    clusters = cluster_labels(graph, items, dir_depth)
    side, warnings = side_labels(side_rows, items)
    for w in warnings:
        eprint(w)
    item_labels = {}
    for it in items:
        k = _item_key(it)
        labs = [dir_label(it.path, dir_depth)]
        cl = clusters.get(it.path)
        if cl:
            labs.append(cl)
        for sl in side.get(k, []):
            if sl not in labs:
                labs.append(sl)
        item_labels[k] = labs
    return item_labels, clusters


def _label_members(items, item_labels):
    out = {}
    for it in items:
        for lab in item_labels.get(_item_key(it), []):
            out.setdefault(lab, []).append(it)
    return out


def _item_key(it):
    return (it.path, getattr(it, "start", 0), getattr(it, "kind", ""), getattr(it, "name", ""))


def _graph_order(scans, items, cfg, cand_idx):
    """Indexes in cand_idx ordered as the map orders Items (unseeded rank)."""
    graph = build_graph(scans, items, cfg, set())
    file_rank, _iters = pagerank(graph, None)
    item_scores(graph, file_rank, items)
    return sorted(cand_idx, key=lambda i: item_order_key(items[i], file_rank))


def _search_results(scans, items, cfg, query, top, mode, gset, allowed_keys=None):
    """Lexical or fused search."""
    # chunks for all items (IDF over all items)
    chunks = [terms(text) for text in _embed_texts(items, scans, cfg)]
    qterms = terms(query)
    scores = bm25(qterms, chunks)
    # exact name match: name equals the whole query
    exact = [(it.name == query) for it in items]

    # candidates: BM25 > 0 or exact name match
    cand_idx = [i for i, it in enumerate(items) if scores[i] > 0 or exact[i]]
    if allowed_keys is not None:
        cand_idx = [i for i in cand_idx if _item_key(items[i]) in allowed_keys]
    if not cand_idx:
        return []

    # lexical ranking over candidates
    def lex_key(i):
        it = items[i]
        return (0 if exact[i] else 1, -scores[i], it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", ""))
    lex_order = sorted(cand_idx, key=lex_key)

    if mode == "lexical":
        out = []
        for i in lex_order[:top]:
            it = items[i]
            out.append((it, scores[i]))
        return out

    # fused: the map's Item order over the lexical top max(top, FUSED_GRAPH_POOL),
    # fused with the lexical order by RRF; the graph signal only reorders lexical hits
    graph_order = _graph_order(scans, items, cfg, lex_order[:max(top, FUSED_GRAPH_POOL)])

    # RRF fuse (positions starting at 1)
    lex_keys = [_item_key(items[i]) for i in lex_order]
    graph_keys = [_item_key(items[i]) for i in graph_order]
    fused_scores = rrf([lex_keys, graph_keys])
    # map back
    key_to_idx = {}
    for i in cand_idx:
        key_to_idx[_item_key(items[i])] = i

    def fused_key(i):
        it = items[i]
        fs = fused_scores.get(_item_key(it), 0.0)
        return (0 if exact[i] else 1, -fs, it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", ""))
    fused_order = sorted(cand_idx, key=fused_key)
    out = []
    for i in fused_order[:top]:
        it = items[i]
        out.append((it, fused_scores.get(_item_key(it), 0.0)))
    return out


def _embed_texts(items, scans, cfg):
    """Chunk text of every Item, in order."""
    scan_by_path = {s.path: s for s in scans}
    texts = []
    for it in items:
        scan = scan_by_path.get(it.path)
        src = scan.source if scan else ""
        texts.append(chunk_text(it, scan, src, cfg.definition_field))
    return texts


def _search_results_embed_only(scans, items, cfg, query, top, gset, model, allowed_keys=None):
    texts = _embed_texts(items, scans, cfg)
    vecs = model.encode(texts)
    qvec = model.encode([query])[0]
    scores = vecs @ qvec
    idxs = list(range(len(items)))
    if allowed_keys is not None:
        idxs = [i for i in idxs if _item_key(items[i]) in allowed_keys]
    # embedding ranking by (-cosine, path, line)
    idxs.sort(key=lambda i: (-round(float(scores[i]), 6), items[i].path, getattr(items[i], "line", 0), getattr(items[i], "start", 0), getattr(items[i], "name", "")))
    out = []
    for i in idxs[:top]:
        out.append((items[i], float(scores[i])))
    return out


def _search_results_embed_fused(scans, items, cfg, query, top, gset, model, allowed_keys=None):
    # lexical over all items (IDF computed on all items)
    texts = _embed_texts(items, scans, cfg)
    chunks = [terms(text) for text in texts]
    qterms = terms(query)
    lex_scores = bm25(qterms, chunks)
    exact = [(it.name == query) for it in items]

    # embedding over all items
    vecs = model.encode(texts)
    qvec = model.encode([query])[0]
    emb_scores = vecs @ qvec

    # candidates: lexical matches plus top --top by cosine
    lex_cand = set(i for i, it in enumerate(items) if lex_scores[i] > 0 or exact[i])
    cos_order = sorted(range(len(items)), key=lambda i: (-round(float(emb_scores[i]), 6), items[i].path, getattr(items[i], "line", 0), getattr(items[i], "start", 0), getattr(items[i], "name", "")))
    top_cos = set(cos_order[:top])
    cand_idx = list(lex_cand | top_cos)
    if allowed_keys is not None:
        cand_idx = [i for i in cand_idx if _item_key(items[i]) in allowed_keys]
    else:
        cand_idx = list(cand_idx)
    if not cand_idx:
        return []

    # lexical ranking over candidates
    def lex_key(i):
        it = items[i]
        return (0 if exact[i] else 1, -lex_scores[i], it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", ""))
    lex_order = sorted(cand_idx, key=lex_key)

    # embedding ranking over candidates
    def emb_key(i):
        it = items[i]
        return (-round(float(emb_scores[i]), 6), it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", ""))
    emb_order = sorted(cand_idx, key=emb_key)

    # graph ranking over candidates
    graph_order = _graph_order(scans, items, cfg, cand_idx)

    lex_keys = [_item_key(items[i]) for i in lex_order]
    emb_keys = [_item_key(items[i]) for i in emb_order]
    graph_keys = [_item_key(items[i]) for i in graph_order]
    fused_scores = rrf([lex_keys, graph_keys, emb_keys])

    def fused_key(i):
        it = items[i]
        fs = fused_scores.get(_item_key(it), 0.0)
        return (0 if exact[i] else 1, -fs, it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", ""))
    fused_order = sorted(cand_idx, key=fused_key)
    out = []
    for i in fused_order[:top]:
        it = items[i]
        out.append((it, fused_scores.get(_item_key(it), 0.0)))
    return out


def _print_results(results, prov_line=None):
    """Print search results (one result per line) or (no matches)."""
    if prov_line:
        print(prov_line)
    if not results:
        print("(no matches)")
        return
    for it, score in results:
        kind = getattr(it, "kind", "")
        line = getattr(it, "line", 0) or 0
        name = getattr(it, "name", "")
        print("%s:%d %s (%s) %.4f" % (it.path, line, name, kind, score))


def _resolve_seeds(opts, files, root, items, item_labels):
    """Seed files for a personalized rank: --seed paths (relative to the current
    directory, must be in the file set), files whose path has an --ident segment,
    and the files of a --label."""
    file_set = set(files)
    seeds = set()
    for s in opts["seed"]:
        rel_seed = os.path.normpath(os.path.relpath(os.path.abspath(s), root))
        if rel_seed in file_set:
            seeds.add(rel_seed)
        elif os.path.normpath(s) in file_set:
            seeds.add(os.path.normpath(s))
        else:
            die("error: seed not in file set: %s" % s)
    for ident in opts["ident"]:
        low = ident.lower()
        for f in files:
            if low in re.split(r'[\/._\-]+', f.lower()):
                seeds.add(f)
    if opts.get("label"):
        members = _label_members(items, item_labels) if item_labels is not None else {}
        if opts["label"] not in members:
            eprint("note: unknown label: %s" % opts["label"])
        else:
            for it in members[opts["label"]]:
                seeds.add(it.path)
    return seeds


def _resolve_model_dir(cfg, root):
    """Model directory: REPOMAP_MODEL_DIR, else the config's model_dir (relative to
    the top level), else the user cache directory."""
    override = os.environ.get("REPOMAP_MODEL_DIR")
    if override:
        return override
    if getattr(cfg, "model_dir", None):
        base = cfg.model_dir if os.path.isabs(cfg.model_dir) else os.path.join(root, cfg.model_dir)
    else:
        base = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "repomap", "models")
    return os.path.join(base, "blink-code-16M-7cdb3535")


def _impact_graph(prod_scans, items_now, surface, cfg):
    """The graph `impact` walks: the map's graph (no idents) plus the pseudo-items and
    deleted paths of the surface. Seam for tests."""
    return build_graph(prod_scans, list(items_now) + list(surface.pseudo_items), cfg, set(),
                       extra_nodes=list(surface.deleted_paths))


def _test_items_of(by_path, changes, gset, cfg):
    """The test items of the changed files: every definition of a test file, and the definitions and named blocks
    inside the test regions of a production file."""
    test_scans = [by_path[c.path] for c in changes if c.kind == "test" and c.path in by_path]
    prod_scans = [by_path[c.path] for c in changes if c.kind == "prod" and c.path in by_path]
    return build_items(test_scans, gset, cfg, "all") + build_items(prod_scans, gset, cfg, "inside")


def compute_impact(env, opts, cwd):
    """Run `impact` and return the structured `repomap_impact.ImpactResult` (nothing is printed). `env` is a
    ScanEnv; `opts` the option dict of `_parse_args`. This is the function other tools import (commit_msg)."""
    import repomap_impact as imp
    root, cfg, lasp = env.root, env.cfg, env.lasp
    jobs = opts["jobs"] or min(8, os.cpu_count() or 1)
    files, drops = list_files(root, cfg, True)
    file_set = sorted(set(files))
    try:
        cs = imp.resolve_changes(root, cfg, opts.get("base"), opts.get("paths"), opts.get("ident") or [], file_set, cwd)
    except imp.ImpactError as e:
        die(str(e))
    base_scans = {}
    base_items = []
    repo_paths = {}
    changed_prod = [c for c in cs.changes if getattr(c, "kind", None) == "prod"]
    changed_mapped = [c for c in cs.changes if getattr(c, "kind", None) in ("prod", "test")]
    need_base = [c for c in changed_mapped if c.status in ("M", "D", "A") or c.whole or opts.get("whole_file")]
    if opts.get("whole_file"):
        need_base = list(changed_prod)
    tests_base = []
    try:
        scans_all, failed = scan_fileset(env, file_set, jobs, opts["keep_going"], repo_paths=None)
        scans_prod = [s for s in scans_all if not rr.is_test_file(s.path, cfg)]
        test_scans = [s for s in scans_all if rr.is_test_file(s.path, cfg)]
        scans_now = {s.path: s for s in scans_prod}
        items_prod = build_items(scans_prod, env.gset, cfg)
        if need_base:
            tmpdir = tempfile.mkdtemp(prefix="repomap-impact-")
            try:
                pairs = imp.write_base_blobs(root, cs.base_rev, need_base, tmpdir, ("prod", "test"))
                for orig, blob in pairs:
                    repo_paths[blob] = orig
                blob_paths = [blob for (_orig, blob) in pairs]
                if blob_paths:
                    base_scan_list, base_failed = scan_fileset(env, blob_paths, jobs, opts["keep_going"], repo_paths=repo_paths)
                    failed += base_failed
                    _add_test_block_events(env, [s for s in base_scan_list if rr.is_test_file(repo_paths.get(s.path, s.path), cfg)])
                    remapped = []
                    for s in base_scan_list:
                        s.path = repo_paths.get(s.path, s.path)
                        remapped.append(s)
                    base_scans = {s.path: s for s in remapped}
                    base_items = build_items([s for s in remapped if not rr.is_test_file(s.path, cfg)], env.gset, cfg)
                    tests_base = _test_items_of(base_scans, changed_mapped, env.gset, cfg)
            finally:
                import shutil
                shutil.rmtree(tmpdir, ignore_errors=True)
    finally:
        env.cache.finish()
    changes = list(cs.changes)
    if opts.get("whole_file"):
        new_changes = []
        for c in changes:
            if getattr(c, "kind", None) == "prod":
                new_changes.append(imp.Change(c.path, c.status, c.kind, c.reason, True, (), ()))
            else:
                new_changes.append(c)
        changes = new_changes

    surface = imp.build_surface(changes, items_prod, base_items, scans_now, base_scans, opts.get("ident") or [])
    graph = _impact_graph(scans_prod, items_prod, surface, cfg)
    ref_field = cfg.reference_field
    walk_res = imp.walk(graph, surface, opts.get("depth", 1), scans_now, ref_field)
    dependents = walk_res.dependents if hasattr(walk_res, "dependents") else walk_res
    node_set = set(graph.nodes)
    guards = imp.find_guards(test_scans, scans_prod, surface, ref_field, node_set, (getattr(cfg, "edges", None) or []))
    mapped = sum(1 for c in changes if getattr(c, "kind", None) != "unmapped")
    if cs.base_label == "names given":
        mode = "names only"
    elif opts.get("whole_file") or opts.get("paths"):
        mode = "whole files"
    else:
        mode = "hunks"
    stats = {
        "changed_files": len(changes),
        "mapped": mapped,
        "names_walked": len(surface.walked),
        "names_not_walked": len(surface.not_walked),
        "dependents": len(dependents),
        "guards": len(guards),
        "source": cs.base_label,
        "mode": mode,
        "depth": opts.get("depth", 1),
        "tests_configured": bool(cfg.tests.files or cfg.tests.regions_grammar),
        "tests_files": len(test_scans),
        "regions": sum(len(getattr(s, "test_regions", None) or []) for s in scans_prod),
        "failed": failed if opts["keep_going"] else 0,
        "untracked": len(cs.untracked),
        "excluded": sum(1 for c in changes if getattr(c, "reason", None) == "excluded"),
        "not_in_set": sum(1 for c in changes if getattr(c, "reason", None) == "not in file set"),
        "scan_failed": failed,
        "base_scans": len(base_scans),
        "diff_calls": sum(1 for c in cs.changes if c.kind == "prod" and c.status in ("M", "T")),
    }
    scans_by_path = {s.path: s for s in scans_all}
    _add_test_block_events(env, [scans_by_path[c.path] for c in changes if c.kind == "test" and c.path in scans_by_path])
    tests_now = _test_items_of(scans_by_path, [c for c in changes if c.kind in ("prod", "test")], env.gset, cfg)
    details = imp.change_details(changes, surface, items_prod, base_items, tests_now, tests_base, scans_by_path, base_scans,
                                 ref_field)

    def inside_root(path):
        abs_p = path if os.path.isabs(path) else os.path.join(root, path)
        try:
            return os.path.commonpath([abs_p, root]) == root
        except ValueError:
            return False

    def display(path):
        return os.path.relpath(path, root) if os.path.isabs(path) and inside_root(path) else path
    grammar_display = {}
    for d in dependents:
        scan_d = scans_now.get(d.path)
        if scan_d and getattr(scan_d, "gset", None):
            gpath = getattr(scan_d.gset[0], "path", "")
            if gpath:
                grammar_display[d.path] = display(gpath)
    return imp.ImpactResult(changes, list(cs.untracked or []), surface, dependents, guards, details, stats,
                            list(surface.notes), display(lasp), grammar_display, ref_field)


def _run_impact(env, opts, cwd, prov_line, out):
    """Run `impact` and print its report. `env` is the ScanEnv `main` built; stdout lines go to `out`."""
    res = compute_impact(env, opts, cwd)
    changes, surface, dependents, guards, stats = res.changes, res.surface, res.dependents, res.guards, res.stats
    cs_untracked, ref_field, lasp_display, grammar_display = res.untracked, res.ref_field, res.lasp_display, res.grammar_display
    mapped = stats["mapped"]
    details = {d.path: d for d in res.details}
    changed_rows = []
    for c in changes:
        kind = getattr(c, "kind", None)
        if kind == "unmapped":
            changed_rows.append("  %s  not mapped: %s" % (c.path, c.reason or "not in file set"))
            continue
        det = details.get(c.path)
        tsuf = impact.tests_suffix(det.tests, "test ") if det else ""
        if kind == "test":
            changed_rows.append("  %s  %s  [test]%s" % (c.path, c.status, "  " + impact.tests_suffix(det.tests) if tsuf else ""))
            continue
        t = surface.per_change.get(c.path)
        if t is None:
            changed_rows.append("  %s  %s" % (c.path, c.status))
            continue
        parts = []
        if t.names:
            parts.append("names " + ", ".join(t.names))
        if t.removed:
            parts.append("removed " + ", ".join(t.removed))
        if t.file_level:
            parts.append("file-level")
        if t.not_walked:
            parts.append("not walked " + ", ".join(t.not_walked))
        suffix = "  ".join(parts) if parts else "no definition touched"
        if t.region_only:
            suffix = "test region only"
        changed_rows.append("  %s  %s  %s%s" % (c.path, c.status, suffix, "  " + tsuf if tsuf else ""))
    for u in cs_untracked:
        changed_rows.append("  %s  not mapped: untracked" % u)

    dep_rows = [impact.dependent_row(d, surface.files_defining) for d in dependents]
    guard_rows = [impact.guard_row(g) for g in guards]

    def confirm_rows(shown_dependents):
        # only the dependents that were printed count
        return ["  " + c for c in impact.confirm_commands(dependents[:shown_dependents], ref_field, lasp_display, grammar_display)]

    report = impact.Report(changed_rows, dep_rows, guard_rows, confirm_rows, stats)
    lines = impact.render(report, opts.get("budget", 1024))
    if prov_line:
        print(prov_line)
    for line in lines:
        print(line)

    for n in res.notes:
        eprint(n)
    if mapped > impact.MANY_CHANGES:
        eprint("note: impact: %d changed files: %d diff calls and %d base scans" % (mapped, stats["diff_calls"], stats["base_scans"]))
    if stats["scan_failed"] and not opts.get("keep_going"):
        return 2
    return 0


def _run_cache(action, cfg, root, env):
    directory = cache.cache_directory(cfg, root, env)
    if action == "stats":
        st = cache.stats(directory)
        print("cache: %s" % directory)
        print("format: %d" % cache.FORMAT)
        print("entries: %d" % st["entries"])
        print("bytes: %d" % st["bytes"])
        print("limit: %d" % cfg.cache_max_bytes)
        print("other formats: %d" % st["other_formats"])
        return 0
    removed, freed, left = cache.clear(directory)
    print("cleared %d entries, %d bytes from %s" % (removed, freed, directory))
    if left:
        eprint("error: cache clear: could not remove %d paths" % left)
        return 2
    return 0


def _load_root_config(opts):
    """(top level, Config, config path) of the repository the process runs in."""
    root = _git_toplevel(os.getcwd())
    cfg_path = opts["config"]
    if cfg_path:
        if not os.path.isabs(cfg_path):
            cfg_path = os.path.abspath(cfg_path)
        if not os.path.exists(cfg_path):
            die("error: config not found: %s" % opts["config"])
    else:
        cfg_path = os.path.join(root, ".repomap.toml")
    if os.path.exists(cfg_path):
        cfg = load_config(cfg_path)
    else:
        cfg = Config()
    return root, cfg, cfg_path


def _open_scan_env(sub, opts, lasp_pos, root, cfg, cfg_path):
    """The scan environment of a run: lasp, grammar set, provenance and cache. Returns a namespace with `scan_env`,
    `gset`, `files`, `drops`, `jobs`, `include_tests`, `prov_line`, `prov_base` and `cache_obj`."""
    env = os.environ
    lasp = resolve_lasp(lasp_pos, env, cfg, root)

    include_tests = opts["include_tests"]
    if include_tests and not (cfg.tests.files or cfg.tests.regions_grammar):
        eprint("note: no [tests] configured")

    jobs = opts["jobs"] or min(8, os.cpu_count() or 1)

    files, drops = list_files(root, cfg, include_tests)
    gset = load_grammar_set(root, cfg)

    identity_run = not (sub == "cache" or (sub == "embed" and opts.get("fetch_model")))
    prov_line = None
    prov_base = None
    if identity_run:
        ident = provmod.lasp_identity(lasp)
        gs = provmod.git_state(root)
        gpaths = []
        for g in gset:
            gp = getattr(g, "path", None)
            if gp:
                gpaths.append(gp)
        rg = getattr(cfg.tests, "regions_grammar", None)
        if rg:
            gpaths.append(rg if os.path.isabs(rg) else os.path.join(root, rg))
        for row in (getattr(cfg, "edges", None) or []):
            grammar = row["grammar"] if isinstance(row, dict) else row.grammar
            gpaths.append(grammar if os.path.isabs(grammar) else os.path.join(root, grammar))
        digests = {}
        for pth in gpaths:
            if pth in digests:
                continue
            if os.path.exists(pth):
                try:
                    digests[pth] = provmod.file_sha256(pth)
                except OSError:
                    eprint("note: provenance: unreadable grammar: %s" % pth)
            else:
                eprint("note: provenance: unreadable grammar: %s" % pth)
        ghash = provmod._grammar_digest_value(digests, root) if digests else "00000000"
        prov_base = {}
        prov_base.update(ident)
        prov_base["binary_version"] = ident.get("version", "unknown")
        prov_base.update(gs)
        prov_base = provmod.collect(prov_base, cfg_path if os.path.exists(cfg_path) else None, root)
        prov_base["grammar_count"] = len(digests)
        prov_base["grammar_hash8"] = ghash
        if ident.get("incomplete"):
            eprint("note: provenance: incomplete identity")
        prov_line = provmod.render(prov_base, None)
        ident_obj = types.SimpleNamespace(**ident)
        cache_obj = cache.open_cache(cfg, root, env, not opts.get("no_cache"), ident_obj)
    else:
        ident_obj = None
        digests = {}
        cache_obj = cache.NullCache()

    scan_env = ScanEnv(lasp, root, gset, cfg, not include_tests, cache_obj, digests, ident_obj)
    return types.SimpleNamespace(scan_env=scan_env, gset=gset, files=files, drops=drops, jobs=jobs, include_tests=include_tests,
                                 prov_line=prov_line, prov_base=prov_base, cache_obj=cache_obj)


def impact_result(argv=(), cwd=None, lasp=None):
    """The structured result of `impact` for the repository at `cwd` (default: the current directory): a
    `repomap_impact.ImpactResult`. `argv` takes the options of `repomap.sh impact` (for example `--base REV`,
    `--no-cache`), `lasp` the binary (default: $LASP, the config, PATH). Nothing is printed except the notes and
    warnings `impact` writes to stderr. The caller reads changes, details (names per file and kind), guards and
    dependents instead of parsing the text report."""
    lasp_pos, sub, opts = _parse_args(([lasp] if lasp else []) + ["impact"] + list(argv))
    os.environ["GIT_OPTIONAL_LOCKS"] = "0"
    here = os.getcwd()
    try:
        if cwd:
            os.chdir(cwd)
        root, cfg, cfg_path = _load_root_config(opts)
        ctx = _open_scan_env(sub, opts, lasp_pos, root, cfg, cfg_path)
        return compute_impact(ctx.scan_env, opts, os.getcwd())
    finally:
        os.chdir(here)


def main(argv):
    tk.sigpipe_guard()
    lasp_pos, sub, opts = _parse_args(argv)
    if sub == "impact":
        # every git child of an impact run (this module's, repomap_rules' and repomap_impact's) inherits it
        os.environ["GIT_OPTIONAL_LOCKS"] = "0"
    root, cfg, cfg_path = _load_root_config(opts)

    if sub == "cache":
        return _run_cache(opts["cache_action"], cfg, root, os.environ)
    ctx = _open_scan_env(sub, opts, lasp_pos, root, cfg, cfg_path)
    scan_env, gset, files, drops, jobs, include_tests = ctx.scan_env, ctx.gset, ctx.files, ctx.drops, ctx.jobs, ctx.include_tests
    prov_line, prov_base, cache_obj = ctx.prov_line, ctx.prov_base, ctx.cache_obj
    if sub == "impact":
        return _run_impact(scan_env, opts, os.getcwd(), prov_line, sys.stdout)
    scans, failed = scan_fileset(scan_env, files, jobs, opts["keep_going"])
    cache_obj.finish()

    # compute items
    items = build_items(scans, gset, cfg)

    side_rows = _load_side_rows(cfg, root)
    need_labels = (sub == "labels") or bool(opts.get("label"))
    item_labels = None
    clusters = {}
    if need_labels:
        graph_for_labels = build_graph(scans, items, cfg, set(opts.get("ident") or []))
        item_labels, clusters = _compute_all_labels(items, graph_for_labels, cfg, side_rows)

    if sub == "labels":
        if prov_line:
            print(prov_line)
        members = _label_members(items, item_labels)
        # all labels present (dir + cluster + side)
        label_names = sorted(members.keys())
        for lab in label_names:
            its = members.get(lab, [])
            print("%s\t%d" % (lab, len(its)))
        # per-label item lines
        for lab in label_names:
            its = list(members.get(lab, []))
            its.sort(key=lambda it: (it.path, getattr(it, "line", 0), getattr(it, "start", 0), getattr(it, "name", "")))
            for it in its:
                print("%s:%d %s" % (it.path, getattr(it, "line", 0) or 0, getattr(it, "name", "")))
        # items that carry only their directory label
        only_dir = 0
        for it in items:
            labs = item_labels.get(_item_key(it), [])
            has_other = any((not l.startswith("dir:")) for l in labs)
            if not has_other:
                only_dir += 1
        print("(no cluster or side label)\t%d" % only_dir)
        return 0

    if sub == "search":
        allowed_keys = None
        if opts.get("label"):
            # unknown label => (no matches)
            members = _label_members(items, item_labels)
            if opts["label"] not in members:
                _print_results([], prov_line)
                return 0
            allowed_keys = set(_item_key(it) for it in members[opts["label"]])

        use_embed = bool(opts.get("embed"))
        want_rank_embed = (opts.get("rank") == "embed")
        model = None
        model_dir = None
        embed_err = None
        model_field = None
        if use_embed or want_rank_embed:
            model_dir = _resolve_model_dir(cfg, root)
            try:
                import repomap_embed as _embed
                model = _embed.load(model_dir)
                model_field = "%s %s" % (_embed.MODEL_ID, _embed.MODEL_REV[:8])
            except SystemExit as e:
                msg = str(e)
                if msg.startswith("error: "):
                    msg = msg[len("error: "):]
                if want_rank_embed:
                    eprint("error: embedding unavailable (%s)" % msg)
                    return 2
                eprint("error: %s" % msg)
                return 2
            except ImportError as e:
                mod = getattr(e, "name", None) or "repomap_embed"
                embed_err = "cannot import %s" % mod
                model_field = "unavailable"
            except Exception as e:
                if e.__class__.__name__ == "ModelAbsent":
                    embed_err = "model not found in %s: run repomap.sh embed --fetch-model" % model_dir
                else:
                    embed_err = str(e)
                model_field = "unavailable"

        search_prov = provmod.render(prov_base, model_field) if prov_base is not None else prov_line
        if want_rank_embed:
            if model is None:
                eprint("error: embedding unavailable (%s)" % (embed_err or "model unavailable"))
                return 2
            results = _search_results_embed_only(scans, items, cfg, opts["query"], opts["top"], gset, model, allowed_keys=allowed_keys)
            _print_results(results, search_prov)
            return 0

        if use_embed and model is None:
            eprint("embedding unavailable (%s), using fused search" % (embed_err or "model unavailable"))
            # fall through to stage-2

        if use_embed and model is not None:
            results = _search_results_embed_fused(scans, items, cfg, opts["query"], opts["top"], gset, model, allowed_keys=allowed_keys)
            _print_results(results, search_prov)
            return 0

        results = _search_results(scans, items, cfg, opts["query"], opts["top"], opts["rank"], gset, allowed_keys=allowed_keys)
        _print_results(results, search_prov)
        return 0

    if sub == "map":
        graph = build_graph(scans, items, cfg, set(opts["ident"]))
        seeds = _resolve_seeds(opts, files, root, items, item_labels)
        rank, iterations = pagerank(graph, seeds if seeds else None)
        item_scores(graph, rank, items)
        # header
        defs_n = sum(1 for it in items if it.kind != "file")
        file_items_n = sum(1 for it in items if it.kind == "file")
        with_grammar = sum(1 for s in scans if s.has_grammar)
        if include_tests:
            tests_field = "tests included"
        elif cfg.tests.files or cfg.tests.regions_grammar:
            tests_field = "tests %d" % drops["tests"]
        else:
            tests_field = "no [tests] configured"
        header = "# repomap: %d files (%d with a grammar), %d definitions, %d file items\n" % (len(scans), with_grammar, defs_n, file_items_n)
        header += "# dropped: excluded %d, oversized %d, binary %d, missing %d, %s" % (drops["excluded"], drops["oversized"], drops["binary"], drops["missing"], tests_field)
        if opts["keep_going"] and failed:
            header += ", failed %d" % failed
        header += "\n"
        header += "# budget: %d/%d tokens (estimated: ceil(bytes/4)); pagerank %d iterations\n" % (0, opts["budget"], iterations)
        header += "# names are matched by name; same-named definitions are conflated\n"
        if prov_line:
            header += prov_line + "\n"
        body = render(items, rank, opts["budget"], header)
        # the header's used-budget figure is the estimate of the rendered body
        header_lines = header.count("\n")
        body_only = "\n".join(body.split("\n")[header_lines:])
        used = estimate_tokens(body_only)
        body = body.replace("# budget: 0/%d tokens" % opts["budget"], "# budget: %d/%d tokens" % (used, opts["budget"]), 1)
        sys.stdout.write(body)
        return 0

    if sub == "embed":
        model_dir = _resolve_model_dir(cfg, root)
        if opts.get("fetch_model"):
            try:
                import repomap_embed as _embed
            except Exception as e:
                mod = getattr(e, "name", None) or "repomap_embed"
                eprint("error: cannot import %s" % mod)
                return 2
            _embed.fetch_model(model_dir)
            print("fetched model to %s" % model_dir)
            return 0
        # report
        try:
            import repomap_embed as _embed
        except Exception as e:
            mod = getattr(e, "name", None) or "repomap_embed"
            eprint("error: cannot import %s" % mod)
            return 2
        try:
            t0 = time.time()
            model = _embed.load(model_dir)
            load_s = time.time() - t0
        except SystemExit as e:
            eprint(str(e))
            return 2
        except Exception as e:
            if e.__class__.__name__ == "ModelAbsent":
                eprint("error: embedding unavailable (model not found in %s: run repomap.sh embed --fetch-model)" % model_dir)
                return 2
            eprint("error: %s" % e)
            return 2
        texts = _embed_texts(items, scans, cfg)
        t0 = time.time()
        vecs = model.encode(texts)
        encode_s = time.time() - t0
        dim = int(vecs.shape[1]) if len(vecs.shape) == 2 else 0
        if prov_base is not None:
            print(provmod.render(prov_base, "%s %s" % (_embed.MODEL_ID, _embed.MODEL_REV[:8])))
        print("model: %s" % _embed.MODEL_ID)
        print("revision: %s" % _embed.MODEL_REV)
        print("items: %d" % len(items))
        print("dimension: %d" % dim)
        print("load_s: %.3f" % load_s)
        print("encode_s: %.3f" % encode_s)
        return 0

    if sub in ("search", "labels", "embed"):
        eprint("error: %s not implemented yet" % sub)
        return 2

    eprint("error: unknown subcommand: %s" % sub)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
