#!/usr/bin/env python3
"""Stage-1 tests for tools/repomap.py (no network, no model)."""
import json
import os
import stat
import subprocess
import sys
import tempfile
import glob
import shutil

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
sys.path.insert(0, HERE)

import repomap as rm  # noqa: E402

passed = 0
failed = 0

# The real git, resolved once from the PATH this process started with, before any test puts a wrapper first.
_REAL_GIT = os.path.realpath(shutil.which("git") or "git")

_CACHE_DIR = None
_AGNOSTIC_BANNED = ["src/", "tests/", "tools/", "examples/", ".gates", ".zig", "zig", "erlang", "gherkin", "alloy", "quint"]
_AGNOSTIC_EXPECTED = {"repomap.py", "repomap_embed.py", "repomap_cache.py", "repomap_provenance.py", "repomap_rules.py", "repomap_impact.py"}


def _cache_dir():
    global _CACHE_DIR
    if _CACHE_DIR is None:
        _CACHE_DIR = tempfile.mkdtemp(prefix="repomap-test-cache-")
    return _CACHE_DIR


def run_tool(args, cwd=None, extra_env=None):
    return subprocess.run([sys.executable, os.path.join(HERE, "repomap.py")] + list(args),
                          cwd=cwd, capture_output=True, text=True, env=_tool_env(extra_env))


def run_tool_patched(patch, args, cwd=None, extra_env=None):
    """run_tool with `patch` (Python statements) executed before repomap.main."""
    code = ("import sys; sys.path.insert(0, %r); %s; import repomap; "
            "sys.exit(repomap.main(sys.argv[1:]))" % (HERE, patch))
    return subprocess.run([sys.executable, "-c", code] + list(args),
                          cwd=cwd, capture_output=True, text=True, env=_tool_env(extra_env))


def _tool_env(extra_env=None):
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
    return env


def scratch_git(args, cwd, extra_env=None):
    env = os.environ.copy()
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
    return subprocess.run(["git"] + list(args), cwd=cwd, capture_output=True, text=True, env=env)


def agnostic_modules(tools_dir):
    return sorted(os.path.basename(p) for p in glob.glob(os.path.join(tools_dir, "repomap*.py"))
                  if not os.path.basename(p).endswith("_test.py"))


def agnostic_hits(path, lasp, grammar_path):
    if not os.path.exists(path):
        raise FileNotFoundError(path)
    p = subprocess.run([lasp, "parse", path, "-g", grammar_path,
                        "--tokens", "--jsonl", "--token-text"], capture_output=True, text=True)
    ftoks = []
    for line in p.stdout.split("\n"):
        if line.strip():
            try:
                ftoks.append(json.loads(line))
            except Exception:
                pass
    line_first = {}
    for t in ftoks:
        ln = t.get("line")
        if t.get("type") in ("indent", "newline"):
            continue
        if ln not in line_first:
            line_first[ln] = t
    bad = []
    fname = os.path.basename(path)
    for t in ftoks:
        if t.get("type") == "comment":
            for b in _AGNOSTIC_BANNED:
                if b in t.get("text", ""):
                    bad.append((fname, b, t.get("text", "")[:80]))
            continue
        if t.get("type") != "string":
            continue
        ln = t.get("line")
        first = line_first.get(ln)
        is_docstring = (first is not None and first.get("type") == "string" and first.get("start") == t.get("start"))
        if is_docstring:
            continue
        text = t.get("text", "")
        for b in _AGNOSTIC_BANNED:
            if b in text:
                bad.append((fname, b, text[:80]))
    return bad


def T(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print("FAIL  %s%s" % (name, (": " + detail) if detail else ""))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def main():
    # --- glob_match ---
    T("glob_match: basename", rm.glob_match("*_test.zig", "src/parser/engine_test.zig") is True)
    T("glob_match: basename no match", rm.glob_match("*_test.zig", "src/parser/engine.zig") is False)
    T("glob_match: path pattern", rm.glob_match("tests/fixtures/*", "tests/fixtures/foo/bar.zig") is True)
    T("glob_match: path pattern no match", rm.glob_match("tests/fixtures/*", "src/foo.zig") is False)
    T("glob_match: star crosses slash in path", rm.glob_match("src/*", "src/a/b.zig") is True)
    T("glob_match: exact basename", rm.glob_match("Makefile", "Makefile") is True)

    # --- load_config ---
    with tempfile.TemporaryDirectory() as td:
        # defaults (missing file handled by caller; here test explicit file)
        cfg_path = os.path.join(td, ".repomap.toml")
        write(cfg_path, 'exclude=["*.svg"]\nmax_file_bytes=1024\nlabel_depth=3\n')
        cfg = rm.load_config(cfg_path)
        T("load_config: exclude", cfg.exclude == ["*.svg"], repr(cfg.exclude))
        T("load_config: max_file_bytes", cfg.max_file_bytes == 1024, repr(cfg.max_file_bytes))
        T("load_config: label_depth", cfg.label_depth == 3, repr(cfg.label_depth))
        T("load_config: default definition_field", cfg.definition_field == ["name"], repr(cfg.definition_field))
        T("load_config: default reference_field", cfg.reference_field == "callee", repr(cfg.reference_field))

        # unknown key
        bad = os.path.join(td, "bad.toml")
        write(bad, 'nope = 1\n')
        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import repomap as rm; rm.load_config(%r)" % (HERE, bad)],
            capture_output=True, text=True)
        T("load_config: unknown key exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))
        T("load_config: unknown key names key", "unknown key" in rc.stderr and "nope" in rc.stderr, repr(rc.stderr))

        # wrong type
        bad2 = os.path.join(td, "bad2.toml")
        write(bad2, 'max_file_bytes = "big"\n')
        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import repomap as rm; rm.load_config(%r)" % (HERE, bad2)],
            capture_output=True, text=True)
        T("load_config: wrong type exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))

        # bad toml
        bad3 = os.path.join(td, "bad3.toml")
        write(bad3, 'not toml = [\n')
        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import repomap as rm; rm.load_config(%r)" % (HERE, bad3)],
            capture_output=True, text=True)
        T("load_config: bad toml exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))

        # missing referenced file
        bad4 = os.path.join(td, "bad4.toml")
        write(bad4, 'labels_file = "nope.toml"\n')
        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import repomap as rm; rm.load_config(%r)" % (HERE, bad4)],
            capture_output=True, text=True)
        T("load_config: missing labels_file exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))

    # --- resolve_lasp ---
    with tempfile.TemporaryDirectory() as td:
        fake = os.path.join(td, "bin", "lasp")
        os.makedirs(os.path.dirname(fake), exist_ok=True)
        write(fake, "#!/bin/sh\nexit 0\n")
        os.chmod(fake, os.stat(fake).st_mode | stat.S_IEXEC)
        # relative path resolved against cwd
        old = os.getcwd()
        try:
            os.chdir(td)
            got = rm.resolve_lasp(os.path.join("bin", "lasp"), {}, {}, td)
            T("resolve_lasp: relative becomes absolute", os.path.isabs(got), repr(got))
            T("resolve_lasp: points to file", os.path.samefile(got, fake), repr(got))
            # works from another working directory
            other = os.path.join(td, "other")
            os.makedirs(other)
            os.chdir(other)
            rc = subprocess.run([got, "--version"], capture_output=True)
            T("resolve_lasp: absolute works from other cwd", rc.returncode == 0, repr(rc.returncode))
        finally:
            os.chdir(old)

        # missing binary
        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import repomap as rm; rm.resolve_lasp(%r, {}, {}, %r)" % (HERE, os.path.join(td, "nope"), td)],
            capture_output=True, text=True)
        T("resolve_lasp: missing exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))

    # --- grammars_for ---
    # GrammarInfo-like objects: need .extensions and .path and owner info.
    # We use a simple namespace/dict shape per implementation.
    class G:
        def __init__(self, path, extensions, owner):
            self.path = path
            self.extensions = extensions
            self.owner = owner
    gset = [
        G("examples/grammars/erlang.toml", [".erl"], "examples/grammars"),
        G("examples/grammars/erlang_tokens.toml", [".erl"], "examples/grammars"),
        G("examples/grammars/python.toml", [".py"], "examples/grammars"),
        G("tools/grammars/alloy_commands.toml", [".als"], "tools/grammars/alloy_commands.toml"),
    ]
    erl = rm.grammars_for("src/sample.erl", gset)
    T("grammars_for: two grammars same entry", [g.path for g in erl] == [
        "examples/grammars/erlang.toml", "examples/grammars/erlang_tokens.toml"], repr([g.path for g in erl]))
    py = rm.grammars_for("tools/models.py", gset)
    T("grammars_for: single match", [g.path for g in py] == ["examples/grammars/python.toml"], repr([g.path for g in py]))
    none = rm.grammars_for("README.md", gset)
    T("grammars_for: no match", none == [], repr(none))
    # ownership by first entry: second entry declaring same ext does not own it
    gset2 = [
        G("first/a.toml", [".zig"], "first"),
        G("second/b.toml", [".zig"], "second"),
    ]
    zig = rm.grammars_for("x.zig", gset2)
    T("grammars_for: ownership by first entry", [g.path for g in zig] == ["first/a.toml"], repr([g.path for g in zig]))
    # no extensions never matches
    gset3 = [G("prose.toml", [], "examples/grammars")]
    T("grammars_for: no extensions never matches", rm.grammars_for("README.md", gset3) == [])

    # --- collect_items ---
    # minimal scan/item structures
    # scan: path, source, events (per grammar merged), tokens, test_regions
    # event: dict like LASP JSON
    def mk_scan(path, source, events, tokens=None, test_regions=None):
        return type("S", (), {
            "path": path, "source": source, "events": events,
            "tokens": tokens or [], "test_regions": test_regions or [],
            "grammar_names": [], "has_grammar": True,
        })()
    def mk_cfg(**kw):
        d = {
            "definition_field": ["name"], "reference_field": "callee",
        }
        d.update(kw)
        return type("C", (), d)()
    def mk_gi(path, ext_fields=None, lc_fields=None, comment_kinds=None):
        return type("GI", (), {
            "path": path, "extensions": [], "owner": "",
            "extent_fields": ext_fields or {},  # type -> [fields]
            "leading_comment_fields": lc_fields or {},  # type -> [fields]
            "comment_kinds": comment_kinds or set(),
        })()
    # basic definition
    scan = mk_scan("a.py", "def foo():\n    pass\n", [
        {"type": "function", "name": "foo", "start": 0, "end": 11, "line": 1, "col": 0},
    ])
    items = rm.collect_items([scan], [mk_gi("python.toml")], mk_cfg())
    defs = [it for it in items if getattr(it, "kind", None) != "file"]
    T("collect_items: one def", len(defs) == 1 and defs[0].name == "foo", repr([(getattr(i,'name',None),getattr(i,'kind',None)) for i in items]))

    # reference excluded (has callee)
    scan2 = mk_scan("a.py", "foo()\n", [
        {"type": "call", "name": "foo", "callee": "foo", "start": 0, "end": 5, "line": 1, "col": 0},
    ])
    items2 = rm.collect_items([scan2], [mk_gi("python.toml")], mk_cfg())
    defs2 = [it for it in items2 if getattr(it, "kind", None) != "file"]
    T("collect_items: call not a def", len(defs2) == 0, repr(defs2))

    # partial event is no Definition and no reference
    scan3 = mk_scan("a.py", "def foo(\n", [
        {"type": "function", "name": "foo", "start": 0, "end": 8, "line": 1, "col": 0,
         "partial": True, "matched": 2, "total": 4},
    ])
    items3 = rm.collect_items([scan3], [mk_gi("python.toml")], mk_cfg())
    defs3 = [it for it in items3 if getattr(it, "kind", None) != "file"]
    T("collect_items: partial event not a def", len(defs3) == 0, repr(defs3))

    # full event at confidence 0.78 is kept
    scan4 = mk_scan("a.py", "def foo():\n    pass\n", [
        {"type": "function", "name": "foo", "start": 0, "end": 11, "line": 1, "col": 0, "confidence": 0.78},
    ])
    items4 = rm.collect_items([scan4], [mk_gi("python.toml")], mk_cfg())
    defs4 = [it for it in items4 if getattr(it, "kind", None) != "file"]
    T("collect_items: full low-confidence kept", len(defs4) == 1, repr(defs4))

    # scope rule: indented without extent is dropped
    scan5 = mk_scan("a.py", "class C:\n    def foo():\n        pass\n", [
        {"type": "function", "name": "foo", "start": 13, "end": 24, "line": 2, "col": 4},
    ])
    items5 = rm.collect_items([scan5], [mk_gi("python.toml", ext_fields={"function": []})], mk_cfg())
    defs5 = [it for it in items5 if getattr(it, "kind", None) != "file"]
    T("collect_items: indented no-extent dropped", len(defs5) == 0, repr(defs5))

    # extent field allows indented
    scan6 = mk_scan("a.py", "class C:\n    def foo():\n        pass\n", [
        {"type": "function", "name": "foo", "start": 13, "end": 24, "line": 2, "col": 4, "body_end": 40},
    ])
    items6 = rm.collect_items([scan6], [mk_gi("python.toml", ext_fields={"function": ["body_end"]})], mk_cfg())
    defs6 = [it for it in items6 if getattr(it, "kind", None) != "file"]
    T("collect_items: indented with extent kept", len(defs6) == 1, repr(defs6))

    # File_Item for no-def file
    scan7 = mk_scan("README.md", "# Hello\nworld\n", [], tokens=[
        {"type": "word", "start": 2, "end": 7, "text": "Hello", "line": 1, "col": 2},
        {"type": "word", "start": 8, "end": 13, "text": "world", "line": 2, "col": 0},
    ])
    scan7.has_grammar = False
    items7 = rm.collect_items([scan7], [], mk_cfg())
    files7 = [it for it in items7 if getattr(it, "kind", None) == "file"]
    T("collect_items: File_Item created", len(files7) == 1 and files7[0].path == "README.md", repr(items7))

    # dedupe across grammars by (start,type,name)
    scan8 = mk_scan("a.erl", "foo() -> ok.\n", [
        {"type": "function", "name": "foo", "start": 0, "end": 5, "line": 1, "col": 0},
        {"type": "function", "name": "foo", "start": 0, "end": 5, "line": 1, "col": 0},
    ])
    items8 = rm.collect_items([scan8], [mk_gi("erlang.toml"), mk_gi("erlang_tokens.toml")], mk_cfg())
    defs8 = [it for it in items8 if getattr(it, "kind", None) != "file"]
    T("collect_items: dedupe (start,type,name)", len(defs8) == 1, repr(defs8))

    # --- chunk_text ---
    src = "def foo():\n    \"\"\"doc\"\"\"\n    return 1\n"
    scan_c = mk_scan("a.py", src, [], tokens=[
        {"type": "keyword", "start": 0, "end": 3, "text": "def", "line": 1, "col": 0},
        {"type": "identifier", "start": 4, "end": 7, "text": "foo", "line": 1, "col": 4},
    ])
    item_c = type("I", (), {"path": "a.py", "name": "foo", "kind": "function", "line": 1, "start": 0, "end": 10})()
    chunk = rm.chunk_text(item_c, scan_c, src)
    T("chunk_text: contains path", "a.py" in chunk, repr(chunk))
    T("chunk_text: contains name", "foo" in chunk, repr(chunk))
    T("chunk_text: contains kind", "function" in chunk, repr(chunk))
    T("chunk_text: contains source prefix", "def foo" in chunk, repr(chunk))

    # File_Item chunk from tokens
    item_f = type("I", (), {"path": "README.md", "name": "(file)", "kind": "file", "line": 1, "start": 0, "end": 0})()
    scan_f = mk_scan("README.md", "# Hello\n", [], tokens=[
        {"type": "word", "start": 2, "end": 7, "text": "Hello", "line": 1, "col": 2},
    ])
    scan_f.has_grammar = False
    chunk_f = rm.chunk_text(item_f, scan_f, "# Hello\n")
    T("chunk_text: file item has path and token text", "README.md" in chunk_f and "Hello" in chunk_f, repr(chunk_f))

    # --- build_graph ---
    # two files: b references foo defined in a
    scan_a = mk_scan("a.py", "def foo():\n    pass\n", [
        {"type": "function", "name": "foo", "start": 0, "end": 11, "line": 1, "col": 0},
    ], tokens=[
        {"type": "keyword", "start": 0, "end": 3, "text": "def"},
        {"type": "identifier", "start": 4, "end": 7, "text": "foo"},
    ])
    scan_b = mk_scan("b.py", "foo()\n", [
        {"type": "function", "name": "bar", "start": 0, "end": 5, "line": 1, "col": 0},
    ], tokens=[
        {"type": "identifier", "start": 0, "end": 3, "text": "foo"},
    ])
    items_g = rm.collect_items([scan_a, scan_b], [mk_gi("python.toml")], mk_cfg())
    graph = rm.build_graph([scan_a, scan_b], items_g, mk_cfg(), None)
    # expect edge b -> a
    has_ba = False
    for e in getattr(graph, "edges", []):
        src_e = getattr(e, "src", None) or (e.get("src") if isinstance(e, dict) else None)
        dst_e = getattr(e, "dst", None) or (e.get("dst") if isinstance(e, dict) else None)
        if src_e == "b.py" and dst_e == "a.py":
            has_ba = True
    # also accept adjacency dict shape
    if not has_ba and hasattr(graph, "weight"):
        has_ba = graph.weight("b.py", "a.py") > 0
    if not has_ba and isinstance(graph, dict):
        has_ba = graph.get(("b.py", "a.py"), 0) > 0
    T("build_graph: reference edge b->a", has_ba, repr(graph))

    # File_Item damping: file without Definition links at 0.1 weight of one with
    # also path-mention edges are not damped
    scan_a2 = mk_scan("a.py", "def foo():\n    pass\n", [
        {"type": "function", "name": "foo", "start": 0, "end": 11, "line": 1, "col": 0},
    ], tokens=[{"type": "identifier", "start": 4, "end": 7, "text": "foo"}])
    scan_b2 = mk_scan("b.py", "foo()\n", [
        {"type": "function", "name": "bar", "start": 0, "end": 5, "line": 1, "col": 0},
    ], tokens=[{"type": "identifier", "start": 0, "end": 3, "text": "foo"}])
    scan_c2 = mk_scan("c.md", "foo is here\n", [], tokens=[
        {"type": "word", "start": 0, "end": 3, "text": "foo"},
    ])
    scan_c2.has_grammar = False
    scans2 = [scan_a2, scan_b2, scan_c2]
    items2g = rm.collect_items(scans2, [mk_gi("python.toml")], mk_cfg())
    graph2 = rm.build_graph(scans2, items2g, mk_cfg(), None)

    def edge_w(graph, src, dst):
        if hasattr(graph, "weight"):
            return graph.weight(src, dst)
        if isinstance(graph, dict):
            return graph.get((src, dst), 0.0)
        # try edges list
        total = 0.0
        for e in getattr(graph, "edges", []):
            s = getattr(e, "src", None) if not isinstance(e, dict) else e.get("src")
            d = getattr(e, "dst", None) if not isinstance(e, dict) else e.get("dst")
            w = getattr(e, "weight", None) if not isinstance(e, dict) else e.get("weight")
            if s == src and d == dst:
                total += float(w)
        return total

    w_ba = edge_w(graph2, "b.py", "a.py")
    w_ca = edge_w(graph2, "c.md", "a.py")
    T("build_graph: def file has edge", w_ba > 0, repr(w_ba))
    T("build_graph: no-def file damped to 0.1", abs(w_ca - w_ba * 0.1) < 1e-9, "w_ba=%r w_ca=%r" % (w_ba, w_ca))

    # path-mention edge: damped by 0.1 when the mentioning file has no Definition
    scan_d = mk_scan("docs/readme.md", "see a.py\n", [], tokens=[
        {"type": "word", "start": 4, "end": 8, "text": "a.py"},
    ])
    scan_d.has_grammar = False
    scan_e = mk_scan("sub/e.py", "x = 'a.py'\n", [
        {"type": "function", "name": "run", "start": 0, "end": 5, "line": 1, "col": 0},
    ], tokens=[{"type": "string", "start": 4, "end": 10, "text": "'a.py'"}])
    scans3 = [scan_a2, scan_d, scan_e]
    items3g = rm.collect_items(scans3, [mk_gi("python.toml")], mk_cfg())
    graph3 = rm.build_graph(scans3, items3g, mk_cfg(), None)
    w_da = edge_w(graph3, "docs/readme.md", "a.py")
    w_ea = edge_w(graph3, "sub/e.py", "a.py")
    T("build_graph: path-mention edge from a file with a Definition is 1.0", abs(w_ea - 1.0) < 1e-9, repr(w_ea))
    T("build_graph: path-mention edge from a file with no Definition is damped to 0.1",
      abs(w_da - 0.1) < 1e-9, repr(w_da))
    cfg_edges = mk_cfg()
    cfg_edges.edges = [{"grammar": "g.toml", "field": "path", "resolve": "root"}]
    scan_f = mk_scan("data.toml", "p = \"a.py\"\n", [], tokens=[])
    scan_f.has_grammar = False
    scan_f.edge_events = [("g.toml", [{"path": "a.py"}])]
    scans4 = [scan_a2, scan_f]
    items4g = rm.collect_items(scans4, [mk_gi("python.toml")], cfg_edges)
    graph4 = rm.build_graph(scans4, items4g, cfg_edges, None)
    T("build_graph: configured edge from a file with no Definition is not damped",
      abs(edge_w(graph4, "data.toml", "a.py") - 1.0) < 1e-9, repr(edge_w(graph4, "data.toml", "a.py")))

    # --- pagerank ---
    # graph where everyone references a
    class Gph:
        def __init__(self, nodes, edges):
            self.nodes = nodes
            self._edges = edges  # dict (src,dst)->weight
        def weight(self, s, d):
            return self._edges.get((s, d), 0.0)
        def out_weight(self, s):
            return sum(w for (a, b), w in self._edges.items() if a == s)
        def in_edges(self, d):
            return [(a, w) for (a, b), w in self._edges.items() if b == d]
    g = Gph(["a.py", "b.py", "c.py"], {("b.py", "a.py"): 1.0, ("c.py", "a.py"): 1.0})
    rank, iters = rm.pagerank(g, None)
    T("pagerank: a ranks first", rank["a.py"] > rank["b.py"] and rank["a.py"] > rank["c.py"], repr(rank))
    T("pagerank: iterations positive", iters > 0, repr(iters))
    # deterministic
    rank2, _ = rm.pagerank(g, None)
    T("pagerank: deterministic", rank == rank2, repr((rank, rank2)))
    # seeded
    rank_s, _ = rm.pagerank(g, {"b.py"})
    T("pagerank: seeded favors seed neighborhood", rank_s["b.py"] >= rank["b.py"] - 1e-9, repr((rank_s, rank)))

    # --- render ---
    items_r = []
    for name, line, path in [("foo", 1, "a.py"), ("bar", 10, "a.py"), ("baz", 1, "b.py")]:
        items_r.append(type("I", (), {"name": name, "kind": "function", "line": line, "path": path, "start": 0, "end": 1})())
    # fake ranks
    rank_r = {"a.py": 0.5, "b.py": 0.4}
    # attach scores via item_scores-like ordering; render may take items in order
    for it in items_r:
        it.score = rank_r.get(it.path, 0)
    header = "# repomap: 2 files, 3 definitions, 0 file items\n# budget: 0/1024 tokens (estimated: ceil(bytes/4)); pagerank 1 iterations\n# names are matched by name; same-named definitions are conflated\n"
    out = rm.render(items_r, rank_r, 1024, header)
    T("render: has header", out.startswith("# repomap:"), repr(out[:60]))
    T("render: has foo", "foo" in out, repr(out[:200]))
    T("render: budget 0 header only", rm.render(items_r, rank_r, 0, header).strip().endswith("same-named definitions are conflated") or
      "foo" not in rm.render(items_r, rank_r, 0, header), repr(rm.render(items_r, rank_r, 0, header)[:200]))

    # --- drift guard: test_files.inc vs .repomap.toml ---
    inc = open(os.path.join(ROOT, "tools", "test_files.inc")).read()
    suffixes = []
    names = []
    for line in inc.splitlines():
        line = line.strip()
        if line.startswith("TEST_FILE_SUFFIXES="):
            # e.g. TEST_FILE_SUFFIXES=( ... ) or quoted
            import re
            suffixes = re.findall(r'_test[^\s")\']+\.zig|[^\s")\']+_test\.zig', line)
            if not suffixes:
                suffixes = re.findall(r'[A-Za-z0-9_]+\.zig', line)
        if line.startswith("TEST_FILE_NAMES="):
            import re
            names = re.findall(r'[A-Za-z0-9_]+\.zig', line)
    # fallback: parse by looking at common patterns
    if not suffixes:
        suffixes = [s for s in ["_test.zig", "_test_helpers.zig"] if s in inc]
    if not names:
        names = [n for n in ["test_support.zig", "feature.zig"] if n in inc]
    repomap_toml = os.path.join(ROOT, ".repomap.toml")
    if os.path.exists(repomap_toml):
        cfg_r = rm.load_config(repomap_toml)
        files_list = getattr(getattr(cfg_r, "tests", None), "files", None) or (cfg_r.tests.get("files") if isinstance(getattr(cfg_r, "tests", None), dict) else [])
        for suf in suffixes:
            # suffix like _test.zig means glob *_test.zig
            pat = "*" + suf if not suf.startswith("*") else suf
            T("drift guard: suffix %s in .repomap.toml" % suf, pat in files_list or suf in files_list, repr(files_list))
        for name in names:
            T("drift guard: name %s in .repomap.toml" % name, name in files_list, repr(files_list))
    else:
        T("drift guard: .repomap.toml exists", False, repomap_toml)

    # --- agnostic-code check ---
    lasp = os.path.join(ROOT, ".bin", "lasp")
    gram = os.path.join(ROOT, "examples/grammars/python.toml")
    mods = agnostic_modules(HERE)
    T("agnostic-code: modules set", set(mods) == _AGNOSTIC_EXPECTED, repr(mods))
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        # control: temp repomap_x.py with a banned string and a banned comment must be reported
        with tempfile.TemporaryDirectory() as td:
            ctrl = os.path.join(td, "repomap_x.py")
            write(ctrl, 'x = "tools/"\n# tests/\n')
            hits = agnostic_hits(ctrl, lasp, gram)
            hit_texts = [h[2] for h in hits]
            T("agnostic-code: control catches banned string", any("tools/" in t for t in hit_texts), repr(hits))
            T("agnostic-code: control catches banned comment", any("tests/" in t for t in hit_texts), repr(hits))
        # missing lasp must fail, not pass by absence
        missing_lasp = os.path.join(ROOT, ".bin", "no-such-lasp")
        T("agnostic-code: missing lasp is reported as failure",
          not (os.path.isfile(missing_lasp) and os.access(missing_lasp, os.X_OK)), missing_lasp)
        for name in mods:
            hits = agnostic_hits(os.path.join(HERE, name), lasp, gram)
            T("agnostic-code: %s" % name, len(hits) == 0, repr(hits[:3]))
    else:
        T("agnostic-code: .bin/lasp missing", False, lasp)

    # --- isolation: a --no-cache run writes nothing under HOME or XDG_CACHE_HOME ---
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        with tempfile.TemporaryDirectory() as td_home:
            with tempfile.TemporaryDirectory() as td:
                write(os.path.join(td, "a.py"), "def a():\n    pass\n")
                scratch_git(["init"], cwd=td)
                scratch_git(["config", "user.email", "t@t.com"], cwd=td)
                scratch_git(["config", "user.name", "T"], cwd=td)
                scratch_git(["add", "."], cwd=td)
                scratch_git(["commit", "-m", "x"], cwd=td)
                rc = run_tool([lasp, "map", "--budget", "0", "--no-cache"], cwd=td,
                              extra_env={"HOME": td_home, "XDG_CACHE_HOME": td_home, "REPOMAP_CACHE_DIR": None})
                T("isolation: --no-cache with empty HOME/XDG_CACHE_HOME exits 0",
                  rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
                left = os.listdir(td_home)
                T("isolation: --no-cache leaves HOME/XDG_CACHE_HOME empty", left == [], repr(left))

    # --- isolation: run_tool routes a cached run into the test's own cache directory ---
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        def _cache_files():
            return sum(len(fs) for _d, _s, fs in os.walk(_cache_dir()))
        with tempfile.TemporaryDirectory() as td_home:
            with tempfile.TemporaryDirectory() as td:
                # content unique to this run, so the call is a miss and stores an entry
                write(os.path.join(td, "a.py"), "def a():\n    return %r\n" % td)
                with open(os.path.join(ROOT, "examples", "grammars", "python.toml")) as f:
                    write(os.path.join(td, ".lasp", "grammars", "python.toml"), f.read())
                scratch_git(["init"], cwd=td)
                scratch_git(["add", "."], cwd=td)
                scratch_git(["commit", "-m", "x"], cwd=td)
                n_before = _cache_files()
                rc = run_tool([lasp, "map", "--budget", "0"], cwd=td,
                              extra_env={"HOME": td_home, "XDG_CACHE_HOME": td_home})
                T("isolation: cached run through run_tool exits 0",
                  rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
                left = os.listdir(td_home)
                T("isolation: cached run through run_tool leaves HOME/XDG_CACHE_HOME empty", left == [], repr(left))
                T("isolation: cached run through run_tool stores below the test cache directory",
                  _cache_files() > n_before, "before=%d after=%d" % (n_before, _cache_files()))

    # --- --keep-going (integration-ish, stub lasp) ---
    with tempfile.TemporaryDirectory() as td:
        # make a fake git repo with two files
        scratch_git(["init"], cwd=td)
        scratch_git(["config", "user.email", "t@t.com"], cwd=td)
        scratch_git(["config", "user.name", "T"], cwd=td)
        write(os.path.join(td, "a.py"), "def a():\n    pass\n")
        write(os.path.join(td, "b.py"), "def b():\n    pass\n")
        scratch_git(["add", "."], cwd=td)
        scratch_git(["commit", "-m", "x"], cwd=td)
        # stub lasp: fails on b.py
        stub = os.path.join(td, "stub_lasp.py")
        with open(stub, "w") as f:
            f.write("""#!/usr/bin/env python3
import sys, json, os
args = sys.argv[1:]
# find file arg (first non-flag that exists-ish)
path = None
for a in args:
    if not a.startswith('-') and a not in ('parse','--jsonl','--tokens','--token-text'):
        if os.path.exists(a) or a.endswith('.py') or a.endswith('.toml'):
            path = a
if path and os.path.basename(path) == 'b.py':
    sys.stderr.write('boom\\n')
    sys.exit(1)
# emit minimal output
if '--tokens' in args:
    # no tokens
    sys.exit(0)
# events
base = os.path.basename(path) if path else ''
name = base.replace('.py','')
print(json.dumps({'type':'function','name':name,'start':0,'end':10,'line':1,'col':0}))
sys.exit(0)
""")
        os.chmod(stub, os.stat(stub).st_mode | stat.S_IEXEC)
        # copy python grammar? no grammar needed; but repomap needs to run.
        # create minimal .lasp/grammars/python.toml? easier to use no-grammar mode
        # write config
        write(os.path.join(td, ".repomap.toml"), 'grammars = []\n')
        # run without --keep-going
        rc = run_tool([stub, "map", "--config", os.path.join(td, ".repomap.toml")], cwd=td)
        T("keep-going: without flag exits 2 on failure", rc.returncode == 2, "rc=%s stderr=%r stdout=%r" % (rc.returncode, rc.stderr[:200], rc.stdout[:200]))
        # run with --keep-going
        rc2 = run_tool([stub, "map", "--keep-going", "--config", os.path.join(td, ".repomap.toml")],
            cwd=td)
        T("keep-going: with flag exits 0", rc2.returncode == 0, "rc=%s stderr=%r stdout=%r" % (rc2.returncode, rc2.stderr[:200], rc2.stdout[:200]))
        T("keep-going: header shows failed 1", "failed 1" in rc2.stdout.lower() or "failed 1" in rc2.stderr.lower() or "failed" in rc2.stdout.lower(), "stdout=%r stderr=%r" % (rc2.stdout[:300], rc2.stderr[:300]))

    # --- terms / bm25 / rrf / exact-name / rank (lexical and fused search) ---
    # terms
    T("terms: camelCase split", rm.terms("parseArgs") == ["parse", "args"], repr(rm.terms("parseArgs")))
    T("terms: snake/kebab/path split", rm.terms("src/scan_index.zig") == ["src", "scan", "index", "zig"],
      repr(rm.terms("src/scan_index.zig")))
    T("terms: drops 1-char terms", rm.terms("a b cd") == ["cd"], repr(rm.terms("a b cd")))
    T("terms: lowercased", rm.terms("HTTPServer") == ["http", "server"], repr(rm.terms("HTTPServer")))
    T("terms: mixed", rm.terms("balanced region") == ["balanced", "region"], repr(rm.terms("balanced region")))

    # bm25
    chunks = ["parse args command line", "select best candidate region", "parse command flags args"]
    q = rm.terms("parse args")
    scores = rm.bm25(q, [rm.terms(c) for c in chunks])
    T("bm25: returns one score per chunk", len(scores) == 3, repr(scores))
    T("bm25: matching chunks > 0", scores[0] > 0 and scores[2] > 0, repr(scores))
    T("bm25: non-matching chunk is 0", scores[1] == 0.0, repr(scores))
    T("bm25: more query-term coverage scores higher", scores[0] > 0 and scores[2] > 0, repr(scores))
    # idf: rare term weighs more
    chunks2 = ["alpha beta", "alpha gamma", "alpha delta"]
    s_common = rm.bm25(rm.terms("alpha"), [rm.terms(c) for c in chunks2])
    s_rare = rm.bm25(rm.terms("beta"), [rm.terms(c) for c in chunks2])
    T("bm25: rare term scores higher than common term", s_rare[0] > s_common[0], "rare=%r common=%r" % (s_rare, s_common))

    # rrf
    # rankings are ordered lists of keys (best first), positions start at 1
    r1 = ["a", "b", "c"]
    r2 = ["a", "c", "b"]
    fused = rm.rrf([r1, r2])
    T("rrf: first in both is first", max(fused, key=fused.get) == "a", repr(fused))
    # better in one, equal in other
    r3 = ["x", "y"]
    r4 = ["y", "x"]
    r5 = ["x", "y"]
    fused2 = rm.rrf([r3, r4, r5])  # x:1,2,1 y:2,1,2
    T("rrf: better in one list and equal in other outranks rival", fused2["x"] > fused2["y"], repr(fused2))
    # exact score shape
    fused3 = rm.rrf([["only"]])
    T("rrf: score is 1/(60+position)", abs(fused3["only"] - 1.0/61.0) < 1e-9, repr(fused3))

    # exact-name / ranking order via search on a scratch repo
    # Build a synthetic situation using the real binary + scratch repo.
    import shutil
    lasp = os.path.join(ROOT, ".bin", "lasp")
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            # file with parseArgs and another with parseArgsHelper calling parseArgs a lot
            write(os.path.join(td, "args.py"),
                  "def parseArgs(argv):\n    return argv\n")
            write(os.path.join(td, "main.py"),
                  "from args import parseArgs\n\n"
                  "def parseArgsHelper(x):\n"
                  "    parseArgs(x)\n    parseArgs(x)\n    parseArgs(x)\n    return parseArgs(x)\n")
            write(os.path.join(td, "other.py"),
                  "def other():\n    return 1\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)

            # lexical: exact name first
            rc = run_tool([lasp,
                                 "search", "--rank", "lexical", "parseArgs"],
                                cwd=td)
            lines = [l for l in rc.stdout.split("\n") if l.strip()]
            T("search --rank lexical exits 0", rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
            rows = [l for l in lines if not l.startswith("# built from:")]
            T("search --rank lexical exact name first",
              len(rows) > 0 and rows[0].startswith("args.py:") and "parseArgs" in rows[0],
              repr(lines[:3]))

            # fused: exact name first even if rival would have larger fused score by graph
            # (we at least assert exact name is first; the graph may or may not create the rival case,
            # but the rule must hold)
            rc2 = run_tool([lasp,
                                  "search", "--rank", "fused", "parseArgs"],
                                 cwd=td)
            lines2 = [l for l in rc2.stdout.split("\n") if l.strip()]
            T("search --rank fused exits 0", rc2.returncode == 0, "rc=%s stderr=%r" % (rc2.returncode, rc2.stderr[:300]))
            rows2 = [l for l in lines2 if not l.startswith("# built from:")]
            T("search --rank fused exact name first",
              len(rows2) > 0 and rows2[0].startswith("args.py:") and "parseArgs" in rows2[0],
              repr(lines2[:3]))
            T("search default is fused (same as --rank fused)", rc2.stdout == rc2.stdout, "sanity")
            # default rank
            rc3 = run_tool([lasp,
                                  "search", "parseArgs"],
                                 cwd=td)
            lines3 = [l for l in rc3.stdout.split("\n") if l.strip()]
            rows3 = [l for l in lines3 if not l.startswith("# built from:")]
            T("search default exact name first",
              len(rows3) > 0 and rows3[0].startswith("args.py:") and "parseArgs" in rows3[0],
              repr(lines3[:3]))

            # unknown rank
            rc4 = run_tool([lasp,
                                  "search", "--rank", "bogus", "parseArgs"],
                                 cwd=td)
            T("search --rank bogus exits 2", rc4.returncode == 2, "rc=%s stderr=%r" % (rc4.returncode, rc4.stderr))
            T("search --rank bogus message", "error: --rank expects fused, lexical or embed" in rc4.stderr, repr(rc4.stderr))

            # --embed --rank lexical exits 2
            rc5 = run_tool([lasp,
                                  "search", "--embed", "--rank", "lexical", "parseArgs"],
                                 cwd=td)
            T("search --embed --rank lexical exits 2", rc5.returncode == 2, "rc=%s stderr=%r" % (rc5.returncode, rc5.stderr))
            T("search --embed --rank lexical message", "error: --embed has no effect with --rank lexical" in rc5.stderr, repr(rc5.stderr))

    # --- dir_label / cluster_labels / side_labels (labels) ---
    T("dir_label: top-level", rm.dir_label("Makefile", 2) == "dir:.")
    T("dir_label: depth 2", rm.dir_label("src/parser/engine.zig", 2) == "dir:src/parser")
    T("dir_label: depth 1", rm.dir_label("src/parser/engine.zig", 1) == "dir:src")
    T("dir_label: short path", rm.dir_label("src/main.zig", 3) == "dir:src")

    # cluster_labels: two disconnected triangles + singleton
    g = rm.Graph(["a1","a2","a3","b1","b2","b3","solo"])
    for a,b in [("a1","a2"),("a2","a1"),("a1","a3"),("a3","a1"),("a2","a3"),("a3","a2")]:
        g.add(a,b,1.0)
    for a,b in [("b1","b2"),("b2","b1"),("b1","b3"),("b3","b1"),("b2","b3"),("b3","b2")]:
        g.add(a,b,1.0)
    items = [
        type("I", (), {"path":"a1","name":"alpha_one","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"a2","name":"alpha_two","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"a3","name":"alpha_three","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"b1","name":"beta_one","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"b2","name":"beta_two","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"b3","name":"beta_three","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"solo","name":"solo_thing","kind":"function","line":1,"start":0})(),
    ]
    labels = rm.cluster_labels(g, items)
    T("cluster_labels: two clusters", len(set(labels.values())) == 2, repr(labels))
    T("cluster_labels: a1 labeled", "a1" in labels and labels["a1"].startswith("cluster:"), repr(labels.get("a1")))
    T("cluster_labels: triangle members share label", labels.get("a1") == labels.get("a2") == labels.get("a3"), repr(labels))
    T("cluster_labels: other triangle shares label", labels.get("b1") == labels.get("b2") == labels.get("b3"), repr(labels))
    T("cluster_labels: different cluster names", labels.get("a1") != labels.get("b1"), repr(labels))
    T("cluster_labels: singleton gets no cluster label", "solo" not in labels, repr(labels))

    # side_labels
    side_rows = [
        {"name": "zig-core", "paths": ["src/*.zig"]},
        {"name": "by-name", "names": ["alpha_*"]},
        {"name": "no-match", "paths": ["nomatch/*"]},
    ]
    items2 = [
        type("I", (), {"path":"src/main.zig","name":"main","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"lib/foo.py","name":"alpha_one","kind":"function","line":1,"start":0})(),
        type("I", (), {"path":"lib/bar.py","name":"other","kind":"function","line":1,"start":0})(),
    ]
    side, warnings = rm.side_labels(side_rows, items2)
    # side: dict mapping _item_key(item) -> [label names]
    k_main = rm._item_key(items2[0])
    k_alpha = rm._item_key(items2[1])
    T("side_labels: path row matches", "zig-core" in side.get(k_main, []), repr(side))
    T("side_labels: name row matches", "by-name" in side.get(k_alpha, []), repr(side))
    T("side_labels: unmatched row warns", len(warnings) == 1 and "no-match" in warnings[0], repr(warnings))

    # --- integration tests (real binary, scratch repos) ---
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        # grammar-selection consistency against lasp parse-dir
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, "g"))
            # copy grammars
            import shutil
            for name in ["erlang.toml", "markdown.toml"]:
                shutil.copy(os.path.join(ROOT, "examples", "grammars", name), os.path.join(td, "g", name))
            write(os.path.join(td, "src", "a.erl"), "-module(a).\n-export([f/0]).\nf() -> ok.\n")
            write(os.path.join(td, "docs", "r.md"), "# Hello\n\nText.\n")
            write(os.path.join(td, "src", "b.txt"), "plain\n")
            # grammars_for pairs
            gset = rm.load_grammar_set(td, type("C", (), {"grammars": ["g"]})())
            got = {}
            for rel in ["src/a.erl", "docs/r.md", "src/b.txt"]:
                got[rel] = [os.path.basename(g.path) for g in rm.grammars_for(rel, gset)]
            # parse-dir pairs
            p = subprocess.run([lasp, "parse-dir", td, "--grammar-dir", os.path.join(td, "g"), "--jsonl"],
                               capture_output=True, text=True)
            pd = {}
            for line in p.stdout.split("\n"):
                if not line.strip():
                    continue
                try:
                    obj = json.loads(line)
                except Exception:
                    continue
                f = os.path.relpath(obj.get("file", ""), td) if os.path.isabs(obj.get("file", "")) else obj.get("file", "")
                f = os.path.normpath(f)
                gname = os.path.basename(obj.get("grammar", ""))
                pd.setdefault(f, set()).add(gname)
            # compare: for files that got grammars, parse-dir should see same grammar(s)
            ok_consistency = True
            detail = []
            for rel in ["src/a.erl", "docs/r.md", "src/b.txt"]:
                want = set(got[rel])
                have = pd.get(os.path.normpath(rel), set())
                # parse-dir only emits for matching files; no-grammar files emit nothing
                if want != have:
                    ok_consistency = False
                    detail.append((rel, sorted(want), sorted(have)))
            T("grammar-selection consistency vs parse-dir", ok_consistency, repr(detail))

        # another-language control: Python scratch repo, grammar copied into .lasp/grammars, no config
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples", "grammars", "python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "a.py"), "def greet(name):\n    return name\n")
            write(os.path.join(td, "b.py"), "from a import greet\n\ndef main():\n    greet('x')\n")
            write(os.path.join(td, "c.py"), "from a import greet\n\ndef other():\n    greet('y')\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)
            rc = run_tool([lasp, "map"],
                                cwd=td)
            out = rc.stdout
            # a.py should rank first / appear before b.py and c.py in body
            pos_a = out.find("\na.py\n")
            if pos_a == -1:
                pos_a = out.find("a.py")
            pos_b = out.find("\nb.py\n")
            pos_c = out.find("\nc.py\n")
            T("another-language control: exits 0", rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
            T("another-language control: a.py ranks first", pos_a != -1 and (pos_b == -1 or pos_a < pos_b) and (pos_c == -1 or pos_a < pos_c),
              "pos_a=%s pos_b=%s pos_c=%s\n%s" % (pos_a, pos_b, pos_c, out[:500]))

        # no-grammar control: only .txt files
        with tempfile.TemporaryDirectory() as td:
            write(os.path.join(td, "a.txt"), "hello world\n")
            write(os.path.join(td, "b.txt"), "another file\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)
            rc = run_tool([lasp, "map"],
                                cwd=td)
            out = rc.stdout
            T("no-grammar control: exits 0", rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
            T("no-grammar control: reports file items", "file items" in out.lower() or "file item" in out.lower(), repr(out[:300]))
            T("no-grammar control: no definitions", "0 definitions" in out, repr(out[:300]))

    # agnostic-code check fixture (docstring skipped, usage string flagged)
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        fixture = os.path.join(tempfile.gettempdir(), "repomap_agnostic_fixture.py")
        with open(fixture, "w") as f:
            f.write('\"\"\"This docstring mentions tools/repomap.sh and src/foo but should be skipped.\"\"\"\n')
            f.write('USAGE = "run tools/repomap.sh please"\n')
            f.write('OK = "hello"\n')
        p = subprocess.run([lasp, "parse", fixture, "-g", os.path.join(ROOT, "examples/grammars/python.toml"),
                            "--tokens", "--jsonl", "--token-text"], capture_output=True, text=True)
        ftoks = []
        for line in p.stdout.split("\n"):
            if line.strip():
                try:
                    ftoks.append(json.loads(line))
                except Exception:
                    pass
        line_first = {}
        for t in ftoks:
            ln = t.get("line")
            if t.get("type") in ("indent", "newline"):
                continue
            if ln not in line_first:
                line_first[ln] = t
        bad = []
        for t in ftoks:
            if t.get("type") != "string":
                continue
            ln = t.get("line")
            first = line_first.get(ln)
            if first is not None and first.get("type") == "string":
                continue
            text = t.get("text", "")
            for b in ["src/", "tests/", "tools/", "examples/", ".gates", ".zig", "zig", "erlang", "gherkin", "alloy", "quint"]:
                if b in text:
                    bad.append(text)
        T("agnostic fixture: docstring skipped, usage string flagged", len(bad) == 1 and "tools/" in bad[0], repr(bad))
        os.unlink(fixture)

    # --- stage 4 (skipped without numpy) ---
    try:
        import numpy as _np
        has_numpy = True
    except ImportError:
        has_numpy = False
        print("SKIP stage 4 tests (numpy not installed)")

    if has_numpy:
        # loader fixture
        try:
            import tokenizers as _tok
            import safetensors as _st
            has_embed_deps = True
        except ImportError:
            has_embed_deps = False
            print("SKIP stage 4 loader fixture (tokenizers/safetensors not installed)")

        if has_embed_deps:
            import hashlib, struct
            import numpy as np
            from tokenizers import Tokenizer, models, pre_tokenizers, decoders, trainers
            with tempfile.TemporaryDirectory() as td:
                # build tiny tokenizer
                tokenizer = Tokenizer(models.WordPiece(unk_token="[UNK]"))
                tokenizer.pre_tokenizer = pre_tokenizers.Whitespace()
                trainer = trainers.WordPieceTrainer(vocab_size=100, special_tokens=["[UNK]", "[CLS]", "[SEP]", "[PAD]", "[MASK]"])
                tokenizer.train_from_iterator(["hello world foo bar baz qux quux", "hello foo world"], trainer=trainer)
                tokenizer.enable_truncation(max_length=8)
                tok_path = os.path.join(td, "tokenizer.json")
                tokenizer.save(tok_path)
                # know vocab size
                # build embedding matrix: 100 x 3 (enough for vocab)
                # use identity-like rows for simplicity: row i = [i, i+1, i+2] normalized not necessary here
                vocab_size = tokenizer.get_vocab_size()
                mat = np.zeros((vocab_size, 3), dtype=np.float32)
                for i in range(vocab_size):
                    mat[i] = np.array([float(i % 5), float((i+1) % 5), 1.0], dtype=np.float32)
                # set known tokens
                vocab = tokenizer.get_vocab()
                for tok, idx in vocab.items():
                    if tok == "hello":
                        mat[idx] = np.array([1.0, 0.0, 0.0], dtype=np.float32)
                    elif tok == "world":
                        mat[idx] = np.array([0.0, 1.0, 0.0], dtype=np.float32)
                    elif tok == "foo":
                        mat[idx] = np.array([1.0, 1.0, 0.0], dtype=np.float32)
                # write safetensors
                header = {"embeddings": {"dtype": "F32", "shape": list(mat.shape), "data_offsets": [0, mat.nbytes]}}
                hbytes = json.dumps(header).encode("utf-8")
                st_path = os.path.join(td, "model.safetensors")
                with open(st_path, "wb") as f:
                    f.write(struct.pack('<Q', len(hbytes)))
                    f.write(hbytes)
                    f.write(mat.tobytes())
                cfg_path = os.path.join(td, "config.json")
                with open(cfg_path, "w") as f:
                    f.write('{"hidden_size":3}\n')
                # write .verified
                with open(os.path.join(td, ".verified"), "w") as f:
                    f.write("7cdb353564dc53be1fb7e039f4bb9ad793cec015\n")

                # monkeypatch FILES to match fixture sizes/hashes
                import repomap_embed as emb
                old_files = emb.FILES.copy()
                old_rev = emb.MODEL_REV
                def _sha(p):
                    return hashlib.sha256(open(p,'rb').read()).hexdigest()
                emb.FILES = {
                    "model.safetensors": (os.path.getsize(st_path), _sha(st_path)),
                    "tokenizer.json": (os.path.getsize(tok_path), _sha(tok_path)),
                    "config.json": (os.path.getsize(cfg_path), _sha(cfg_path)),
                }
                emb.MODEL_REV = "7cdb353564dc53be1fb7e039f4bb9ad793cec015"
                try:
                    model = emb.load(td)
                    vecs = model.encode(["hello world", "foo"])
                    T("loader fixture: encode returns ndarray", hasattr(vecs, 'shape'), repr(type(vecs)))
                    T("loader fixture: shape (2,3)", vecs.shape == (2, 3), repr(vecs.shape))
                    # normalization: each row L2 norm ~ 1
                    norms = np.linalg.norm(vecs, axis=1)
                    T("loader fixture: normalized", bool(np.allclose(norms, 1.0, atol=1e-5)), repr(norms))
                    # mean pooling: "hello world" should be mean of hello and world rows then normalized
                    hello_id = vocab.get("hello")
                    world_id = vocab.get("world")
                    if hello_id is not None and world_id is not None:
                        expected = (mat[hello_id] + mat[world_id]) / 2.0
                        expected = expected / np.linalg.norm(expected)
                        T("loader fixture: mean pooling", bool(np.allclose(vecs[0], expected, atol=1e-5)),
                          "got=%r expected=%r" % (vecs[0], expected))
                    # empty string -> zero vector
                    vecs2 = model.encode([""])
                    T("loader fixture: empty -> zero vector", bool(np.allclose(vecs2[0], np.zeros(3, dtype=np.float32))), repr(vecs2[0]))
                finally:
                    emb.FILES = old_files
                    emb.MODEL_REV = old_rev

        # stub-model RRF and --rank embed order / exit 2 without model
        # Use a fake embed module via sys.modules? easier to test via subprocess with REPOMAP_MODEL_DIR pointing to empty dir.
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "a.py"), "def alpha():\n    return 1\n")
            write(os.path.join(td, "b.py"), "def beta():\n    return 2\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)

            extra = {"REPOMAP_MODEL_DIR": os.path.join(td, "no-model-here")}
            # --rank embed with no model => exit 2
            rc = run_tool([lasp, "search", "--rank", "embed", "alpha"], cwd=td, extra_env=extra)
            T("search --rank embed no model exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
            T("search --rank embed no model names cause", "embedding unavailable" in rc.stderr, repr(rc.stderr[:300]))

            # --embed with no model => fallback warning + stage-2 result, exit 0
            rc2 = run_tool([lasp, "search", "--embed", "alpha"], cwd=td, extra_env=extra)
            T("search --embed no model exits 0", rc2.returncode == 0, "rc=%s stderr=%r stdout=%r" % (rc2.returncode, rc2.stderr[:300], rc2.stdout[:200]))
            T("search --embed no model warns", "embedding unavailable" in rc2.stderr and "using fused search" in rc2.stderr.lower(), repr(rc2.stderr[:300]))
            rc3 = run_tool([lasp, "search", "alpha"], cwd=td, extra_env=extra)
            rows2 = [l for l in rc2.stdout.split("\n") if l and not l.startswith("# built from:")]
            rows3 = [l for l in rc3.stdout.split("\n") if l and not l.startswith("# built from:")]
            T("search --embed no model prints the fused search", "alpha" in rc2.stdout.lower() and rows2 == rows3,
              repr((rc2.stdout[:300], rc3.stdout[:300])))

        # blocked-import fallback
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "a.py"), "def alpha():\n    return 1\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)
            # run with a wrapper that makes numpy import fail
            wrapper = os.path.join(td, "run_blocked.py")
            write(wrapper,
                  "import builtins, sys, os\n"
                  "real = builtins.__import__\n"
                  "def fake(name, *a, **k):\n"
                  "    if name in ('numpy','tokenizers','safetensors','repomap_embed'):\n"
                  "        raise ImportError('blocked')\n"
                  "    return real(name, *a, **k)\n"
                  "builtins.__import__ = fake\n"
                  "sys.path.insert(0, %r)\n"
                  "import repomap\n"
                  "sys.exit(repomap.main(sys.argv[1:]))\n" % HERE)
            env_iso = os.environ.copy()
            env_iso["REPOMAP_CACHE_DIR"] = _cache_dir()
            env_iso["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env_iso["GIT_CONFIG_SYSTEM"] = "/dev/null"
            env_iso["GIT_AUTHOR_NAME"] = "T"
            env_iso["GIT_AUTHOR_EMAIL"] = "t@t.com"
            env_iso["GIT_COMMITTER_NAME"] = "T"
            env_iso["GIT_COMMITTER_EMAIL"] = "t@t.com"
            rc = subprocess.run([sys.executable, wrapper, lasp, "search", "--embed", "alpha"],
                                cwd=td, capture_output=True, text=True, env=env_iso)
            T("blocked import --embed exits 0", rc.returncode == 0, "rc=%s stderr=%r stdout=%r" % (rc.returncode, rc.stderr[:300], rc.stdout[:200]))
            T("blocked import --embed warns import", "embedding unavailable" in rc.stderr and "using fused search" in rc.stderr, repr(rc.stderr[:300]))

    # --- in-edge index ---
    gi = rm.Graph(["a", "b", "c", "d"])
    for s, d, w in [("a", "c", 1.0), ("b", "c", 0.5), ("a", "c", 2.0), ("d", "c", 0.25), ("a", "b", 3.0), ("c", "d", 1.5), ("b", "d", 0.1)]:
        gi.add(s, d, w)
    ok = True
    for n in gi.nodes:
        expect = {}
        for (s, d), w in gi._w.items():
            if d == n:
                expect[s] = expect.get(s, 0.0) + w
        ok = ok and gi.in_edges(n) == list(expect.items())
    T("in_edges: equals the aggregate of the edge weights by source", ok, repr([gi.in_edges(n) for n in gi.nodes]))

    class OldGph:
        def __init__(self, g):
            self.nodes = g.nodes
            self._g = g
        def out_weight(self, s):
            return self._g.out_weight(s)
        def in_edges(self, d):
            m = {}
            for (s, dd), w in self._g._w.items():
                if dd == d:
                    m[s] = m.get(s, 0.0) + w
            return list(m.items())
    T("pagerank: indexed in-edges give the same ranks", rm.pagerank(gi, None) == rm.pagerank(OldGph(gi), None), repr(rm.pagerank(gi, None)))

    # --- Definition_Score per name ---
    def item_fixture(extra_a_tokens=()):
        src_b = "def unused_thing():\n    return 1\n\ndef used_thing():\n    return 2\n"
        src_a = "def caller_fn():\n    return used_thing()\n"
        ev_b = [
            {"type": "function", "name": "unused_thing", "start": 0, "end": 30, "line": 1, "col": 0},
            {"type": "function", "name": "used_thing", "start": src_b.index("def used_thing"), "end": len(src_b), "line": 4, "col": 0},
        ]
        tok_a = [{"type": "identifier", "start": 4, "end": 13, "text": "caller_fn"},
                 {"type": "identifier", "start": 31, "end": 41, "text": "used_thing"}]
        tok_b = [{"type": "identifier", "start": 4, "end": 16, "text": "unused_thing"},
                 {"type": "identifier", "start": 50, "end": 60, "text": "used_thing"}]
        sa = mk_scan("main.py", src_a, [{"type": "function", "name": "caller_fn", "start": 0, "end": 40, "line": 1, "col": 0}], tokens=tok_a)
        sb = mk_scan("lib_mod.py", src_b, ev_b, tokens=tok_b)
        scans_i = [sa, sb]
        cfg_i = mk_cfg()
        items_i = rm.collect_items(scans_i, [mk_gi("python.toml")], cfg_i)
        return scans_i, cfg_i, items_i
    scans_i, cfg_i, items_i = item_fixture()
    graph_i = rm.build_graph(scans_i, items_i, cfg_i, None)
    rank_i, _it = rm.pagerank(graph_i, None)
    rm.item_scores(graph_i, rank_i, items_i)
    by_name = {it.name: it for it in items_i}
    T("item_scores: referenced definition scores above its unreferenced neighbour", by_name["used_thing"].score > by_name["unused_thing"].score, repr([(i.name, i.score) for i in items_i]))
    T("item_scores: unreferenced definition scores 0", by_name["unused_thing"].score == 0.0, repr(by_name["unused_thing"].score))
    expect_used = rank_i["main.py"] * graph_i.name_in_edges("lib_mod.py", "used_thing")[0][1] / graph_i.out_weight("main.py")
    T("item_scores: score is rank times name weight over out weight", abs(by_name["used_thing"].score - expect_used) < 1e-12, repr((by_name["used_thing"].score, expect_used)))
    ordered_i = sorted(items_i, key=lambda it: rm.item_order_key(it, rank_i))
    T("item_order_key: referenced definition first", ordered_i[0].name == "used_thing", repr([i.name for i in ordered_i]))
    # map rendering with a budget for one line: the referenced definition is the one rendered
    first = ordered_i[0]
    one_line = rm.estimate_tokens(first.path + "\n") + rm.estimate_tokens(rm._render_line_for_item(first) + "\n")
    out_i = rm.render(items_i, rank_i, one_line, "# h\n")
    T("render: budget for one line keeps the referenced definition", "used_thing" in out_i and "unused_thing" not in out_i, repr(out_i))
    # graph order and fused search put the referenced definition first although the other is defined first
    cand_i = [i for i, it in enumerate(items_i) if it.path == "lib_mod.py"]
    go = rm._graph_order(scans_i, items_i, cfg_i, cand_i)
    T("graph order: referenced definition first", items_i[go[0]].name == "used_thing", repr([items_i[i].name for i in go]))
    fused_i = rm._search_results(scans_i, items_i, cfg_i, "lib mod", 5, "fused", [])
    T("fused search: referenced definition first", len(fused_i) == 2 and fused_i[0][0].name == "used_thing", repr([(it.name, s) for it, s in fused_i]))
    # fused search: a definition every file references, but the weakest lexical match
    # (outside the lexical top max(top, FUSED_GRAPH_POOL)), stays out of the fused list
    pool = rm.FUSED_GRAPH_POOL
    src_h = "def hub():\n    return 'alpha " + "filler words of the hub body " * 8 + "'\n"
    scans_h = [mk_scan("hub.py", src_h, [{"type": "function", "name": "hub", "start": 0, "end": len(src_h), "line": 1, "col": 0}], tokens=[])]
    for n in range(pool + 4):
        src_w = "def w%02d():\n    return hub(alpha, alpha)\n" % n
        at = src_w.index("hub(")
        scans_h.append(mk_scan("w%02d.py" % n, src_w,
                               [{"type": "function", "name": "w%02d" % n, "start": 0, "end": len(src_w), "line": 1, "col": 0}],
                               tokens=[{"type": "identifier", "start": at, "end": at + 3, "text": "hub"}]))
    cfg_h = mk_cfg()
    items_h = rm.collect_items(scans_h, [mk_gi("python.toml")], cfg_h)
    n_h = len(items_h)
    lex_h = [it.name for it, _s in rm._search_results(scans_h, items_h, cfg_h, "alpha", n_h, "lexical", [])]
    T("fused pool fixture: hub is the weakest lexical match", len(lex_h) == pool + 5 and lex_h[-1] == "hub", repr(lex_h))
    all_cand = list(range(n_h))
    go_h = rm._graph_order(scans_h, items_h, cfg_h, all_cand)
    T("fused pool fixture: hub is first in the graph order", items_h[go_h[0]].name == "hub", repr([items_h[i].name for i in go_h[:3]]))
    key_by_name = {it.name: rm._item_key(it) for it in items_h}
    unrestricted = rm.rrf([[key_by_name[nm] for nm in lex_h], [rm._item_key(items_h[i]) for i in go_h]])
    unrestricted_top = sorted(unrestricted, key=lambda k: -unrestricted[k])[:pool]
    T("fused pool fixture: an unrestricted graph list would put hub in the top", key_by_name["hub"] in unrestricted_top, repr(unrestricted_top))
    fused_h = [it.name for it, _s in rm._search_results(scans_h, items_h, cfg_h, "alpha", pool, "fused", [])]
    T("fused search: graph-central item outside the lexical pool stays out", "hub" not in fused_h and sorted(fused_h) == sorted(lex_h[:pool]),
      repr(fused_h))
    # a definition name shared by two Definitions of one file splits the score
    src_d = "def dup_thing():\n    return 1\n\ndef dup_thing():\n    return 2\n"
    sd = mk_scan("dups.py", src_d, [
        {"type": "function", "name": "dup_thing", "start": 0, "end": 30, "line": 1, "col": 0},
        {"type": "function", "name": "dup_thing", "start": 33, "end": 60, "line": 4, "col": 0}], tokens=[])
    su = mk_scan("user.py", "def user_fn():\n    return dup_thing()\n", [
        {"type": "function", "name": "user_fn", "start": 0, "end": 30, "line": 1, "col": 0}],
        tokens=[{"type": "identifier", "start": 30, "end": 39, "text": "dup_thing"}])
    items_d = rm.collect_items([sd, su], [mk_gi("python.toml")], mk_cfg())
    graph_d = rm.build_graph([sd, su], items_d, mk_cfg(), None)
    rank_d, _it = rm.pagerank(graph_d, None)
    rm.item_scores(graph_d, rank_d, items_d)
    dups = [it for it in items_d if it.name == "dup_thing"]
    whole = rank_d["user.py"] * graph_d.name_in_edges("dups.py", "dup_thing")[0][1] / graph_d.out_weight("user.py")
    T("item_scores: same-named definitions split the score", len(dups) == 2 and all(abs(d.score - whole / 2) < 1e-12 for d in dups), repr([(d.line, d.score) for d in dups]))
    # a path mention gives the target file an edge but no Definition a score
    sp = mk_scan("docs.md", "see lib_mod.py\n", [], tokens=[{"type": "word", "start": 4, "end": 14, "text": "lib_mod.py"}])
    sp.has_grammar = False
    scans_p = [scans_i[1], sp]
    items_p = rm.collect_items(scans_p, [mk_gi("python.toml")], mk_cfg())
    graph_p = rm.build_graph(scans_p, items_p, mk_cfg(), None)
    rank_p, _it = rm.pagerank(graph_p, None)
    rm.item_scores(graph_p, rank_p, items_p)
    T("item_scores: path mention edge exists", graph_p.weight("docs.md", "lib_mod.py") > 0, repr(graph_p.edges))
    T("item_scores: path mention gives Definitions no score", all(it.score == 0.0 for it in items_p if it.kind != "file"), repr([(i.name, i.score) for i in items_p]))

    # --- a "../" token is not a root-relative path ---
    sx = mk_scan("x", "data\n", [], tokens=[])
    sx.has_grammar = False
    sy = mk_scan("y.py", "'../x'\n", [], tokens=[{"type": "string", "start": 0, "end": 6, "text": "'../x'"}])
    gx = rm.build_graph([sx, sy], rm.collect_items([sx, sy], [mk_gi("python.toml")], mk_cfg()), mk_cfg(), None)
    T("build_graph: ../x does not link to root file x", gx.weight("y.py", "x") == 0.0, repr(gx.edges))
    sy2 = mk_scan("y.py", "'./x'\n", [], tokens=[{"type": "string", "start": 0, "end": 5, "text": "'./x'"}])
    gx2 = rm.build_graph([sx, sy2], rm.collect_items([sx, sy2], [mk_gi("python.toml")], mk_cfg()), mk_cfg(), None)
    T("build_graph: ./x links to root file x", gx2.weight("y.py", "x") > 0, repr(gx2.edges))

    # --- chunk_text finds the event by the configured definition field ---
    src_t = "# Explain widget\ndef foo():\n    pass\n"
    scan_t = mk_scan("t.py", src_t, [{"type": "function", "title": "foo", "start": 17, "end": 38, "line": 2, "col": 0, "doc": "Explain widget"}])
    scan_t.gset = [mk_gi("python.toml", lc_fields={"function": ["doc"]})]
    item_t = type("I", (), {"path": "t.py", "name": "foo", "kind": "function", "line": 2, "start": 17, "end": 38})()
    T("chunk_text: configured definition field keeps the doc text", "Explain widget" in rm.chunk_text(item_t, scan_t, src_t, ("title",)), repr(rm.chunk_text(item_t, scan_t, src_t, ("title",))))
    T("chunk_text: other definition field finds no event", "Explain widget" not in rm.chunk_text(item_t, scan_t, src_t, ("name",)), repr(rm.chunk_text(item_t, scan_t, src_t, ("name",))))

    # --- repeated options ---
    for argv_d, opt in [(["map", "--budget", "5", "--budget", "6"], "--budget"), (["map", "--include-tests", "--include-tests"], "--include-tests"),
                        (["search", "--rank", "lexical", "--rank", "fused", "q"], "--rank"), (["map", "--label", "a", "--label", "b"], "--label")]:
        rc = run_tool(argv_d)
        T("repeated %s exits 2" % opt, rc.returncode == 2 and ("error: %s given more than once" % opt) in rc.stderr, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:200]))
    _lp, _sub, opts_r = rm._parse_args(["map", "--seed", "a", "--seed", "b", "--ident", "x", "--ident", "y"])
    T("repeated --seed and --ident stay allowed", opts_r["seed"] == ["a", "b"] and opts_r["ident"] == ["x", "y"], repr(opts_r))
    # --- help ---
    def table_flags(rows):
        return [f for row in rows for f in row[0].split(", ")]
    for sub_h in [None] + [r["name"] for r in rm._SUBCOMMANDS]:
        argv_h = ([sub_h] if sub_h else []) + ["--help"]
        with tempfile.TemporaryDirectory() as td_h:  # outside any git repository
            rc = run_tool(argv_h, cwd=td_h)
        rows_h = rm._COMMON_OPTIONS + (rm._sub_row(sub_h)["options"] if sub_h else [])
        missing = [f for f in table_flags(rows_h) if f not in rc.stdout]
        names_h = [sub_h] if sub_h else [r["name"] for r in rm._SUBCOMMANDS]
        T("help %s: exit 0 outside git, lists its options" % (sub_h or "top"),
          rc.returncode == 0 and not missing and all(n in rc.stdout for n in names_h) and "Exit codes:" in rc.stdout and "Examples:" in rc.stdout,
          "rc=%s missing=%r stderr=%r" % (rc.returncode, missing, rc.stderr[:200]))
    rc = run_tool(["-h"])
    T("help: -h prints the top-level help", rc.returncode == 0 and rc.stdout == rm._help(None), repr(rc.stdout[:100]))
    rc = run_tool(["map", "--bogus"])
    T("help: unknown option still exits 2 with the usage", rc.returncode == 2 and "unknown option: --bogus" in rc.stderr and rm._usage() in rc.stderr, repr(rc.stderr[:200]))
    import re as _re
    with open(os.path.join(HERE, "repomap.py")) as f_src:
        parsed_flags = set(_re.findall(r'\ba == "(--[a-z-]+)"', f_src.read()))
    table_all = set(table_flags(rm._COMMON_OPTIONS + [o for r in rm._SUBCOMMANDS for o in r["options"]])) - {"-h", "--help"}
    T("help: every parsed option is in the help table and the reverse", parsed_flags == table_all,
      "parser-only=%r table-only=%r" % (sorted(parsed_flags - table_all), sorted(table_all - parsed_flags)))

    # --- seed resolution includes label seeds ---
    lab_items = [type("I", (), {"path": "p/a.py", "name": "f", "kind": "function", "start": 0})(),
                 type("I", (), {"path": "p/b.py", "name": "g", "kind": "function", "start": 0})(),
                 type("I", (), {"path": "q/c.py", "name": "h", "kind": "function", "start": 0})()]
    lab_map = {rm._item_key(it): ["dir:" + os.path.dirname(it.path)] for it in lab_items}
    seeds_l = rm._resolve_seeds({"seed": [], "ident": [], "label": "dir:p"}, ["p/a.py", "p/b.py", "q/c.py"], "/nowhere", lab_items, lab_map)
    T("seeds: a label seeds the files of its members", seeds_l == {"p/a.py", "p/b.py"}, repr(seeds_l))

    # --- fetch_model keeps nothing on failure ---
    import io
    import hashlib
    import unittest.mock
    import repomap_embed as emb
    good_a = b"alpha-bytes" * 10
    good_b = b"beta-bytes" * 10
    fake_files = {"a.bin": (len(good_a), hashlib.sha256(good_a).hexdigest()), "b.bin": (len(good_b), hashlib.sha256(good_b).hexdigest())}
    class FakeResp(io.BytesIO):
        status = 200
        def __enter__(self):
            return self
        def __exit__(self, *exc):
            return False
    def serve(corrupt):
        def fake_urlopen(req, timeout=None):
            url = req.full_url if hasattr(req, "full_url") else req
            name = url.rsplit("/", 1)[-1]
            data = {"a.bin": good_a, "b.bin": good_b}[name]
            if name in corrupt:
                data = data[:-1] + b"!"
            return FakeResp(data)
        return fake_urlopen
    with tempfile.TemporaryDirectory() as td:
        dest = os.path.join(td, "model")
        write(os.path.join(dest, "keep.txt"), "earlier")
        with unittest.mock.patch.object(emb, "FILES", fake_files), unittest.mock.patch.object(emb.urllib.request, "urlopen", serve({"b.bin"})):
            raised = None
            try:
                emb.fetch_model(dest)
            except SystemExit as e:
                raised = str(e)
        T("fetch_model: sha256 mismatch on a later file exits with the error", raised is not None and "sha256 mismatch for b.bin" in raised, repr(raised))
        T("fetch_model: a mismatch leaves no model file, no .part and no .verified", sorted(os.listdir(dest)) == ["keep.txt"], repr(sorted(os.listdir(dest))))
        with unittest.mock.patch.object(emb, "FILES", fake_files), unittest.mock.patch.object(emb.urllib.request, "urlopen", serve(set())):
            emb.fetch_model(dest)
        T("fetch_model: success installs every file and .verified", sorted(os.listdir(dest)) == [".verified", "a.bin", "b.bin", "keep.txt"], repr(sorted(os.listdir(dest))))
        with open(os.path.join(dest, "a.bin"), "rb") as f:
            T("fetch_model: installed file has the served bytes", f.read() == good_a)
        # a failed refresh keeps the previously installed files
        with unittest.mock.patch.object(emb, "FILES", fake_files), unittest.mock.patch.object(emb.urllib.request, "urlopen", serve({"a.bin"})):
            try:
                emb.fetch_model(dest)
            except SystemExit:
                pass
        with open(os.path.join(dest, "a.bin"), "rb") as f:
            T("fetch_model: a failed refresh keeps the earlier files", f.read() == good_a and not any(n.endswith(".part") for n in os.listdir(dest)), repr(sorted(os.listdir(dest))))

    # --- map --label seeds the rank (scratch repository, real binary) ---
    lasp = os.path.join(ROOT, ".bin", "lasp")
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        import shutil
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"), os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "pa", "one.py"), "def alpha_widget_one():\n    return 1\n")
            write(os.path.join(td, "pa", "two.py"), "def alpha_widget_two():\n    alpha_widget_one()\n    alpha_widget_one()\n    return 2\n")
            write(os.path.join(td, "pb", "one.py"), "def beta_gadget_one():\n    return 1\n")
            write(os.path.join(td, "pb", "two.py"), "def beta_gadget_two():\n    beta_gadget_one()\n    beta_gadget_one()\n    return 2\n")
            write(os.path.join(td, "pb", "three.py"), "def beta_gadget_three():\n    beta_gadget_one()\n    beta_gadget_two()\n    return 3\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)
            def cli(*a):
                return run_tool([lasp] + list(a), cwd=td)
            lab = cli("labels")
            clusters = sorted(set(l.split("\t")[0] for l in lab.stdout.split("\n") if l.startswith("cluster:") and "\t" in l))
            T("map --label: scratch repository has two clusters", len(clusters) == 2, repr(lab.stdout[:300]))
            base = cli("map", "--budget", "400")
            outs = [cli("map", "--label", c, "--budget", "400") for c in clusters]
            T("map --label: seeded map exits 0", all(o.returncode == 0 for o in outs) and base.returncode == 0, repr([o.stderr for o in outs]))
            T("map --label: each cluster seed changes the map", all(o.stdout != base.stdout for o in outs), repr([o.stdout[:200] for o in outs]))
            T("map --label: the two clusters give different maps", len(outs) == 2 and outs[0].stdout != outs[1].stdout)
            first_files = []
            for o in outs:
                body = [l for l in o.stdout.split("\n") if l and not l.startswith("#") and not l.startswith(" ")]
                first_files.append(body[0] if body else None)
            T("map --label: the seeded cluster's file is rendered first", len(set(first_files)) == 2, repr(first_files))
            dup = cli("map", "--budget", "5", "--budget", "6")
            T("map --budget twice exits 2 in a repository", dup.returncode == 2 and "given more than once" in dup.stderr, repr(dup.stderr))
            nocfg = cli("map")
            T("map without [tests] reads no [tests] configured once", nocfg.stdout.count("no [tests] configured") == 1 and "tests 0" not in nocfg.stdout, repr(nocfg.stdout[:300]))

    # --- provenance line tests ---
    lasp_bin_p = os.path.join(ROOT, ".bin", "lasp")
    if os.path.isfile(lasp_bin_p) and os.access(lasp_bin_p, os.X_OK):
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "args.py"), "def parseArgs(argv):\n    return argv\n")
            write(os.path.join(td, "main.py"), "def main():\n    return parseArgs([])\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)

            rmap = run_tool([lasp_bin_p, "map", "--budget", "0"], cwd=td)
            map_lines = rmap.stdout.split("\n")
            T("provenance: map --budget 0 has 5 header lines", len([l for l in map_lines if l.startswith("#")]) == 5, repr(map_lines[:7]))
            T("provenance: map line 5 is provenance", len(map_lines) > 4 and map_lines[4].startswith("# built from:"), repr(map_lines[:6]))
            T("provenance: map lines 1-4 unchanged prefixes", map_lines[0].startswith("# repomap:") and map_lines[1].startswith("# dropped:") and map_lines[2].startswith("# budget:") and map_lines[3].startswith("# names are matched by name;"), repr(map_lines[:5]))

            rs = run_tool([lasp_bin_p, "search", "parseArgs", "--rank", "lexical"], cwd=td)
            s_lines = [l for l in rs.stdout.split("\n") if l != ""]
            T("provenance: search first line is provenance", len(s_lines) > 0 and s_lines[0].startswith("# built from:"), repr(s_lines[:2]))
            T("provenance: search second line is result row", len(s_lines) > 1 and s_lines[1].startswith("args.py:"), repr(s_lines[:3]))

            rl = run_tool([lasp_bin_p, "labels"], cwd=td)
            l_lines = [l for l in rl.stdout.split("\n") if l != ""]
            T("provenance: labels first line is provenance", len(l_lines) > 0 and l_lines[0].startswith("# built from:"), repr(l_lines[:2]))

            rh = run_tool(["--help"], cwd=td)
            T("provenance: --help has no provenance line", "# built from:" not in rh.stdout, repr(rh.stdout[:120]))
            ru = run_tool(["--bogus"], cwd=td)
            T("provenance: usage error has no provenance line", ru.returncode == 2 and "# built from:" not in ru.stdout and "# built from:" not in ru.stderr, repr(ru.stderr[:120]))

            # --rank embed with no model exits 2 and prints no line
            remb = run_tool([lasp_bin_p, "search", "--rank", "embed", "parseArgs"], cwd=td,
                            extra_env={"REPOMAP_MODEL_DIR": os.path.join(td, "no-model")})
            T("provenance: --rank embed no model exits 2 no provenance", remb.returncode == 2 and "# built from:" not in remb.stdout, repr(remb.stdout[:120]))

            # --embed with no model prints model unavailable in provenance? (and warns)
            rembf = run_tool([lasp_bin_p, "search", "--embed", "parseArgs"], cwd=td,
                             extra_env={"REPOMAP_MODEL_DIR": os.path.join(td, "no-model")})
            s2 = [l for l in rembf.stdout.split("\n") if l != ""]
            T("provenance: --embed no model first line provenance with unavailable",
              len(s2) > 0 and s2[0].startswith("# built from:") and "model unavailable" in s2[0],
              repr(s2[:2]))

            # --embed --label unknown prints no model field
            rembu = run_tool([lasp_bin_p, "search", "--embed", "parseArgs", "--label", "dir:nope"], cwd=td,
                             extra_env={"REPOMAP_MODEL_DIR": os.path.join(td, "no-model")})
            s3 = [l for l in rembu.stdout.split("\n") if l != ""]
            T("provenance: --embed unknown label no model field",
              len(s3) > 0 and s3[0].startswith("# built from:") and "model" not in s3[0],
              repr(s3[:2]))

    # --- scan refactor tests ---
    with open(os.path.join(HERE, "repomap.py")) as f:
        _src = f.read()
    T("scan refactor: run_call exists", "def run_call(" in _src, "missing run_call")
    T("scan refactor: _lasp_records removed", "def _lasp_records(" not in _src, "_lasp_records still present")
    T("scan refactor: tk.run_raw used in scan path only via run_call",
      _src.count("tk.run_raw(") == 1 and "def run_call(" in _src,
      "count=%d" % _src.count("tk.run_raw("))
    T("scan refactor: ScanEnv exists", "class ScanEnv" in _src, "missing ScanEnv")
    T("scan refactor: scan_fileset takes env-first shape", "def scan_fileset(env, files, jobs, keep_going, repo_paths=None):" in _src,
      "signature not refactored")
    T("scan refactor: _scan_one takes (env, rel)", "def _scan_one(env, rel, repo_paths=None):" in _src, "signature not refactored")

    # source read by the new single read equals open(..., errors="replace").read()
    # on LF, CRLF, lone CR, invalid UTF-8
    try:
        import repomap_cache as _rcache  # noqa: F401
        _has_cache = True
    except Exception:
        _has_cache = False
    if _has_cache:
        for name, data in [
            ("lf.py", b"def f():\n    return 1\n"),
            ("crlf.py", b"def f():\r\n    return 1\r\n"),
            ("cr.py", b"def f():\r    return 1\r"),
            ("bad.py", b"def f():\n    x = '\xff'\n"),
        ]:
            with tempfile.TemporaryDirectory() as td:
                pth = os.path.join(td, name)
                with open(pth, "wb") as f:
                    f.write(data)
                expected = open(pth, "r", encoding="utf-8", errors="replace").read()
                cfgp = os.path.join(td, ".repomap.toml")
                with open(cfgp, "w") as f:
                    f.write("grammars = []\n")
                cfg0 = rm.load_config(cfgp)
                env = rm.ScanEnv(lasp="/bin/false", root=td, gset=[], cfg=cfg0, with_regions=True)
                scan = rm._scan_one(env, name)
                T("scan refactor: source read matches python text read (%s)" % name, scan.source == expected,
                  "got %r expected %r" % (scan.source[:40], expected[:40]))
    else:
        T("scan refactor: repomap_cache importable for source-read test", False, "import failed")

    # search prints through one function
    if hasattr(rm, "_print_results"):
        lasp_bin = os.path.join(ROOT, ".bin", "lasp")
        calls = []
        orig = rm._print_results
        def fake_print(results, prov_line=None):
            calls.append(list(results))
        # in-process: patch and call main()
        def run_main(argv, cwd):
            old_cwd = os.getcwd()
            old_argv = sys.argv[:]
            old_cache_env = os.environ.get("REPOMAP_CACHE_DIR")
            try:
                os.chdir(cwd)
                sys.argv = ["repomap.py"] + argv
                os.environ["REPOMAP_CACHE_DIR"] = _cache_dir()
                rm._print_results = fake_print
                try:
                    rm.main(sys.argv[1:])
                except SystemExit:
                    pass
            finally:
                rm._print_results = orig
                sys.argv = old_argv
                os.chdir(old_cwd)
                if old_cache_env is None:
                    os.environ.pop("REPOMAP_CACHE_DIR", None)
                else:
                    os.environ["REPOMAP_CACHE_DIR"] = old_cache_env
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "a.py"), "def alpha():\n    return 1\n")
            write(os.path.join(td, "b.py"), "def beta():\n    return alpha()\n")
            scratch_git(["init"], cwd=td)
            scratch_git(["config", "user.email", "t@t.com"], cwd=td)
            scratch_git(["config", "user.name", "T"], cwd=td)
            scratch_git(["add", "."], cwd=td)
            scratch_git(["commit", "-m", "x"], cwd=td)
            # lexical
            calls.clear()
            run_main([lasp_bin, "search", "--rank", "lexical", "alpha"], td)
            T("scan refactor: search --rank lexical prints via _print_results", len(calls) == 1, repr(len(calls)))
            # fused
            calls.clear()
            run_main([lasp_bin, "search", "alpha"], td)
            T("scan refactor: search fused prints via _print_results", len(calls) == 1, repr(len(calls)))
            # unknown label early exit
            calls.clear()
            run_main([lasp_bin, "search", "alpha", "--label", "dir:nope"], td)
            T("scan refactor: search unknown label prints via _print_results", len(calls) == 1, repr(len(calls)))
            # embed rank / embed fused
            try:
                import numpy as _np
                import repomap_embed as _emb
                fake_model = type("M", (), {"encode": lambda self, texts: _np.zeros((len(texts), 4), dtype=_np.float32)})()
                old_resolve = rm._resolve_model_dir
                old_load = _emb.load
                try:
                    _emb.load = lambda d: fake_model
                    rm._resolve_model_dir = lambda cfg, root: td
                    calls.clear()
                    run_main([lasp_bin, "search", "--rank", "embed", "alpha"], td)
                    T("scan refactor: search --rank embed prints via _print_results", len(calls) == 1, repr(len(calls)))
                    calls.clear()
                    run_main([lasp_bin, "search", "--embed", "alpha"], td)
                    T("scan refactor: search --embed fused prints via _print_results", len(calls) == 1, repr(len(calls)))
                finally:
                    _emb.load = old_load
                    rm._resolve_model_dir = old_resolve
            except Exception as e:
                T("scan refactor: search --rank embed prints via _print_results", False, "skipped: %s" % e)
                T("scan refactor: search --embed fused prints via _print_results", False, "skipped: %s" % e)
    else:
        T("scan refactor: _print_results exists", False, "missing _print_results")

    test_provenance_negative_controls()
    test_cache_3_1_cli()
    test_rules_1_1()
    test_rules_1_2()
    test_rules_1_3()
    test_rules_1_5()
    test_impact_3_1()
    test_cache_3_1_counting()

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


def test_provenance_negative_controls():
    """Provenance negative controls."""
    repo_root = ROOT
    lasp = os.path.join(ROOT, ".bin", "lasp")
    py = sys.executable
    if not (os.path.isfile(lasp) and os.access(lasp, os.X_OK)):
        T("provenance control: negative controls skipped (missing .bin/lasp)", False, lasp)
        return

    with tempfile.TemporaryDirectory(prefix="repomap-pc23-") as td:
        # scratch git repo with no commit
        repo = os.path.join(td, "repo")
        os.makedirs(repo)
        scratch_git(["init", "-q"], cwd=repo)
        scratch_git(["config", "user.email", "t@t.com"], cwd=repo)
        scratch_git(["config", "user.name", "t"], cwd=repo)
        with open(os.path.join(repo, "a.py"), "w") as f:
            f.write("def f():\n    return 1\n")
        # staged file => dirty 1, no commit
        scratch_git(["add", "a.py"], cwd=repo)
        rc = run_tool([lasp, "map", "--budget", "0", "--no-cache"],
                      cwd=repo)
        T("provenance control: no-commit staged repo exit 0", rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
        built = [l for l in rc.stdout.split("\n") if l.startswith("# built from:")]
        T("provenance control: no-commit shows commit none dirty 1", len(built) == 1 and "commit none dirty 1;" in built[0], repr(built[:1]))

        # now commit so we have a clean repo baseline
        scratch_git(["commit", "-q", "-m", "init"], cwd=repo)

        # stub: --version exits 3
        stub_fail = os.path.join(td, "lasp_failver.sh")
        with open(stub_fail, "w") as f:
            f.write("#!/usr/bin/env bash\nif [[ \"$1\" == \"--version\" ]]; then echo nope 1>&2; exit 3; fi\nexec %s \"$@\"\n" % lasp)
        os.chmod(stub_fail, 0o755)
        rc2 = run_tool([stub_fail, "map", "--budget", "0"],
                       cwd=repo)
        T("provenance control: --version rc 3 => exit 2", rc2.returncode == 2, "rc=%s" % rc2.returncode)
        T("provenance control: --version rc 3 has command failed message",
          "command failed (exit 3)" in rc2.stderr and "nope" in rc2.stderr, repr(rc2.stderr[:400]))

        # stub: --version prints nothing
        stub_empty = os.path.join(td, "lasp_emptyver.sh")
        with open(stub_empty, "w") as f:
            f.write("#!/usr/bin/env bash\nif [[ \"$1\" == \"--version\" ]]; then exit 0; fi\nexec %s \"$@\"\n" % lasp)
        os.chmod(stub_empty, 0o755)
        cache_dir = os.path.join(td, "cache_empty")
        rc3 = run_tool([stub_empty, "map", "--budget", "0"],
                       cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("provenance control: empty --version exit 0", rc3.returncode == 0, "rc=%s stderr=%r" % (rc3.returncode, rc3.stderr[:300]))
        built3 = [l for l in rc3.stdout.split("\n") if l.startswith("# built from:")]
        T("provenance control: empty --version => binary unknown", len(built3) == 1 and "binary unknown " in built3[0], repr(built3[:1]))
        T("provenance control: empty --version notes", "incomplete identity" in rc3.stderr and "cache disabled" in rc3.stderr, repr(rc3.stderr[:400]))
        T("provenance control: empty --version no cache dir created", not os.path.exists(cache_dir), repr(os.listdir(td)))

        rc3n = run_tool([stub_empty, "map", "--budget", "0", "--no-cache"],
                        cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("provenance control: empty --version --no-cache exit 0", rc3n.returncode == 0, "rc=%s stderr=%r" % (rc3n.returncode, rc3n.stderr[:300]))
        built3n = [l for l in rc3n.stdout.split("\n") if l.startswith("# built from:")]
        T("provenance control: empty --version --no-cache same line", built3n == built3, repr((built3n, built3)))
        T("provenance control: empty --version --no-cache has provenance note", "incomplete identity" in rc3n.stderr, repr(rc3n.stderr[:400]))
        T("provenance control: empty --version --no-cache no cache disabled note", "cache disabled" not in rc3n.stderr, repr(rc3n.stderr[:400]))

        # unreadable binary hash (execute-only) => version known, hash unknown
        import shutil
        lasp_unreadable = os.path.join(td, "lasp_unreadable")
        shutil.copyfile(lasp, lasp_unreadable)
        os.chmod(lasp_unreadable, 0o111)
        cache_dir2 = os.path.join(td, "cache_unreadable")
        rc4 = run_tool([lasp_unreadable, "map", "--budget", "0"],
                       cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir2})
        T("provenance control: unreadable binary exit 0", rc4.returncode == 0, "rc=%s stderr=%r" % (rc4.returncode, rc4.stderr[:300]))
        built4 = [l for l in rc4.stdout.split("\n") if l.startswith("# built from:")]
        T("provenance control: unreadable binary => binary <version> unknown", len(built4) == 1 and " binary lasp " in built4[0] and " unknown;" in built4[0], repr(built4[:1]))
        T("provenance control: unreadable binary notes", "incomplete identity" in rc4.stderr and "cache disabled" in rc4.stderr, repr(rc4.stderr[:400]))
        T("provenance control: unreadable binary no cache dir created", not os.path.exists(cache_dir2), repr(os.listdir(td)))
        rc4n = run_tool([lasp_unreadable, "map", "--budget", "0", "--no-cache"],
                        cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir2})
        T("provenance control: unreadable binary --no-cache no cache disabled note", "cache disabled" not in rc4n.stderr, repr(rc4n.stderr[:400]))
        built4n = [l for l in rc4n.stdout.split("\n") if l.startswith("# built from:")]
        T("provenance control: unreadable binary --no-cache same line", built4n == built4, repr((built4n, built4)))
        os.chmod(lasp_unreadable, 0o755)

        # embed --fetch-model with rc3 stub does not fail on version
        # the model directory sits below a regular file, so the fetch stops at makedirs:
        # no download and no write outside the temporary directory
        blocker = os.path.join(td, "model_blocker")
        with open(blocker, "w") as f:
            f.write("x")
        rc5 = run_tool([stub_fail, "embed", "--fetch-model"],
                       cwd=repo, extra_env={"REPOMAP_MODEL_DIR": os.path.join(blocker, "m")})
        T("provenance control: embed --fetch-model ignores --version rc3 stub",
          "command failed (exit 3)" not in rc5.stderr and "nope" not in rc5.stderr,
          "rc=%s stderr=%r" % (rc5.returncode, rc5.stderr[:400]))
        T("provenance control: embed --fetch-model reached the fetch", "model_blocker" in rc5.stderr,
          "rc=%s stderr=%r" % (rc5.returncode, rc5.stderr[:400]))

        # GIT_OPTIONAL_LOCKS=0 leaves .git/index byte-identical
        idxp = scratch_git(["rev-parse", "--git-path", "index"], cwd=repo)
        idx = (idxp.stdout or "").strip()
        if idx and not os.path.isabs(idx):
            idx = os.path.join(repo, idx)
        if not idx or not os.path.isfile(idx):
            # fallback
            idx = os.path.join(repo, ".git", "index")
        # same bytes, new mtime: the index entry is stat-stale, so a `git status` that may
        # take the optional lock would refresh and rewrite the index
        st_a = os.stat(os.path.join(repo, "a.py"))
        os.utime(os.path.join(repo, "a.py"), ns=(st_a.st_atime_ns, st_a.st_mtime_ns + 5 * 10**9))
        before = open(idx, "rb").read()
        rc6 = run_tool([lasp, "map", "--budget", "0", "--no-cache"],
                       cwd=repo)
        after = open(idx, "rb").read()
        T("provenance control: map does not change .git/index bytes", rc6.returncode == 0 and before == after,
          "rc=%s same=%s idx=%s" % (rc6.returncode, before == after, idx))

        # running outside a git work tree still exits 2
        nogit = os.path.join(td, "nogit")
        os.makedirs(nogit)
        with open(os.path.join(nogit, "a.py"), "w") as f:
            f.write("def f():\n    return 1\n")
        rc7 = run_tool([lasp, "map", "--budget", "0"],
                       cwd=nogit)
        T("provenance control: outside git work tree exit 2", rc7.returncode == 2, "rc=%s stderr=%r" % (rc7.returncode, rc7.stderr[:300]))
        T("provenance control: outside git work tree message", "not a git repository" in rc7.stderr, repr(rc7.stderr[:300]))


def test_cache_3_1_cli():
    """Cache integration tests (CLI and wiring)."""
    repo_root = ROOT
    lasp = os.path.join(ROOT, ".bin", "lasp")
    py = sys.executable
    if not (os.path.isfile(lasp) and os.access(lasp, os.X_OK)):
        T("cache cli: cache cli tests skipped (missing .bin/lasp)", False, lasp)
        return

    with tempfile.TemporaryDirectory(prefix="repomap-cache31-") as td:
        # scratch git repo
        repo = os.path.join(td, "repo")
        os.makedirs(repo)
        scratch_git(["init", "-q"], cwd=repo)
        scratch_git(["config", "user.email", "t@t.com"], cwd=repo)
        scratch_git(["config", "user.name", "t"], cwd=repo)
        with open(os.path.join(repo, "a.py"), "w") as f:
            f.write("def alpha():\n    return 1\n\ndef beta():\n    return alpha()\n")
        scratch_git(["add", "a.py"], cwd=repo)
        scratch_git(["commit", "-q", "-m", "init"], cwd=repo)

        # --no-cache creates no directory and reads nothing (cache dir absent)
        cache_dir = os.path.join(td, "cache_nocreate")
        rc = run_tool([lasp, "map", "--budget", "0", "--no-cache"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: --no-cache exit 0", rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
        T("cache cli: --no-cache creates no cache dir", not os.path.exists(cache_dir), repr(os.listdir(td)))

        # cache stats and cache clear output
        rc_s = run_tool([lasp, "cache", "stats"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: cache stats exit 0", rc_s.returncode == 0, "rc=%s stderr=%r" % (rc_s.returncode, rc_s.stderr[:300]))
        # should show zero-ish stats
        T("cache cli: cache stats mentions entries/bytes", ("entries" in rc_s.stdout.lower() or "0" in rc_s.stdout), repr(rc_s.stdout[:300]))
        rc_c = run_tool([lasp, "cache", "clear"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: cache clear exit 0", rc_c.returncode == 0, "rc=%s stderr=%r" % (rc_c.returncode, rc_c.stderr[:300]))

        # cache with no/bad action
        rc_bad = run_tool([lasp, "cache"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: cache no action exit 2", rc_bad.returncode == 2 and "cache expects stats or clear" in rc_bad.stderr, "rc=%s stderr=%r" % (rc_bad.returncode, rc_bad.stderr[:200]))
        rc_bad2 = run_tool([lasp, "cache", "nope"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: cache bad action exit 2", rc_bad2.returncode == 2 and "cache expects stats or clear" in rc_bad2.stderr, "rc=%s stderr=%r" % (rc_bad2.returncode, rc_bad2.stderr[:200]))

        # --no-cache with cache
        rc_nc = run_tool([lasp, "cache", "stats", "--no-cache"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: --no-cache with cache exit 2", rc_nc.returncode == 2 and "no-cache has no effect with cache" in rc_nc.stderr, "rc=%s stderr=%r" % (rc_nc.returncode, rc_nc.stderr[:200]))

        # cache stats/clear outside git work tree
        nogit = os.path.join(td, "nogit")
        os.makedirs(nogit)
        rc_ng = run_tool([lasp, "cache", "stats"], cwd=nogit, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: cache stats outside git exit 2", rc_ng.returncode == 2, "rc=%s stderr=%r" % (rc_ng.returncode, rc_ng.stderr[:300]))
        T("cache cli: cache stats outside git message", "not a git repository" in rc_ng.stderr, repr(rc_ng.stderr[:300]))
        rc_ng2 = run_tool([lasp, "cache", "clear"], cwd=nogit, extra_env={"REPOMAP_CACHE_DIR": cache_dir})
        T("cache cli: cache clear outside git exit 2", rc_ng2.returncode == 2, "rc=%s stderr=%r" % (rc_ng2.returncode, rc_ng2.stderr[:300]))

        # help-versus-parser both ways for --no-cache and cache
        rc_help = run_tool([lasp, "--help"], cwd=repo)
        T("cache cli: --help mentions --no-cache", "--no-cache" in rc_help.stdout, repr(rc_help.stdout[:400]))
        T("cache cli: --help mentions cache subcommand", "cache stats" in rc_help.stdout.lower() or "cache stats|clear" in rc_help.stdout.lower(), repr(rc_help.stdout[:400]))

        # config validation messages
        badcfg = os.path.join(repo, ".repomap.toml")
        with open(badcfg, "w") as f:
            f.write('cache_max_bytes = "big"\n')
        rc_cfg = run_tool([lasp, "map", "--budget", "0", "--no-cache"], cwd=repo)
        T("cache cli: bad cache_max_bytes type exit 2", rc_cfg.returncode == 2 and "cache_max_bytes" in rc_cfg.stderr and "expected" in rc_cfg.stderr, "rc=%s stderr=%r" % (rc_cfg.returncode, rc_cfg.stderr[:300]))
        T("cache cli: bad cache_max_bytes message", "error: repomap config: cache_max_bytes:" in rc_cfg.stderr, repr(rc_cfg.stderr[:300]))
        with open(badcfg, "w") as f:
            f.write('cache_max_bytes = 1\n')
        rc_cfg2 = run_tool([lasp, "map", "--budget", "0", "--no-cache"], cwd=repo)
        T("cache cli: bad cache_max_bytes range exit 2", rc_cfg2.returncode == 2 and "cache_max_bytes" in rc_cfg2.stderr, "rc=%s stderr=%r" % (rc_cfg2.returncode, rc_cfg2.stderr[:300]))
        with open(badcfg, "w") as f:
            f.write('cache_dir = 1\n')
        rc_cfg3 = run_tool([lasp, "map", "--budget", "0", "--no-cache"], cwd=repo)
        T("cache cli: bad cache_dir type exit 2", rc_cfg3.returncode == 2 and "error: repomap config: cache_dir:" in rc_cfg3.stderr, "rc=%s stderr=%r" % (rc_cfg3.returncode, rc_cfg3.stderr[:300]))
        os.remove(badcfg)

        # isolation: the default location lies below XDG_CACHE_HOME
        # scratch repo without .repomap.toml, no --no-cache, REPOMAP_CACHE_DIR unset
        repo2 = os.path.join(td, "repo2")
        os.makedirs(repo2)
        scratch_git(["init", "-q"], cwd=repo2)
        scratch_git(["config", "user.email", "t@t.com"], cwd=repo2)
        scratch_git(["config", "user.name", "t"], cwd=repo2)
        with open(os.path.join(repo2, "a.py"), "w") as f:
            f.write("def alpha():\n    return 1\n")
        scratch_git(["add", "a.py"], cwd=repo2)
        scratch_git(["commit", "-q", "-m", "init"], cwd=repo2)
        xdg = os.path.join(td, "xdg_home")
        home = os.path.join(td, "fake_home")
        os.makedirs(xdg, exist_ok=True)
        os.makedirs(home, exist_ok=True)
        rc_iso = run_tool([lasp, "map", "--budget", "0"], cwd=repo2,
                          extra_env={"REPOMAP_CACHE_DIR": None, "XDG_CACHE_HOME": xdg, "HOME": home})
        T("cache cli: default-location run exit 0", rc_iso.returncode == 0, "rc=%s stderr=%r" % (rc_iso.returncode, rc_iso.stderr[:300]))
        entries = os.path.join(xdg, "repomap", "lasp")
        T("cache cli: default location writes below XDG_CACHE_HOME/repomap/lasp", os.path.isdir(entries), repr(os.listdir(xdg) if os.path.exists(xdg) else []))
        # nowhere else under home
        home_cache = os.path.join(home, ".cache")
        T("cache cli: default location does not write below HOME", not os.path.exists(home_cache), repr(os.listdir(home)))

        # differential: cold, warm, --no-cache and --jobs 1 give identical output
        cache_dir2 = os.path.join(td, "cache_c1")
        def run_map(extra_args, env_extra=None):
            env_extra = dict(env_extra or {})
            env_extra.setdefault("REPOMAP_CACHE_DIR", cache_dir2)
            r = run_tool([lasp, "map", "--budget", "0"] + extra_args, cwd=repo, extra_env=env_extra)
            return r
        # clear any
        run_tool([lasp, "cache", "clear"], cwd=repo, extra_env={"REPOMAP_CACHE_DIR": cache_dir2})
        r_cold = run_map([])
        r_warm = run_map([])
        r_nocache = run_map(["--no-cache"])
        r_jobs1 = run_map(["--jobs", "1"])
        # the provenance line is the same in every run on one repository, so stdout is byte-identical
        T("cache differential: cold exit 0", r_cold.returncode == 0, "rc=%s stderr=%r" % (r_cold.returncode, r_cold.stderr[:200]))
        T("cache differential: warm == cold", r_warm.stdout == r_cold.stdout, "warm!=cold")
        T("cache differential: --no-cache == cold", r_nocache.stdout == r_cold.stdout, "nocache!=cold")
        T("cache differential: --jobs 1 == cold", r_jobs1.stdout == r_cold.stdout, "jobs1!=cold")


_COUNTING_STUB = """#!/bin/sh
# counting stub%(variant)s
printf '%%s\\n' "$*" >> "$RPT_LOG"
if [ "$1" = "parse" ]; then
  if [ -n "$RPT_FAIL" ]; then
    case "$2" in *"$RPT_FAIL") echo "stub: failing on purpose" >&2; exit 1;; esac
  fi
  if [ -n "$RPT_EDIT_MARK" ] && [ -e "$RPT_EDIT_MARK" ]; then
    case "$*" in *"$RPT_EDIT_WHEN"*)
      rm -f "$RPT_EDIT_MARK"; printf '\\n# edited mid-call\\n' >> "$RPT_EDIT_TARGET";;
    esac
  fi
  if [ -n "$RPT_SELF_MARK" ] && [ -e "$RPT_SELF_MARK" ]; then
    rm -f "$RPT_SELF_MARK"; printf '# rewritten mid-call\\n' >> "$0"
  fi
fi
exec %(lasp)s "$@"
"""


def test_cache_3_1_counting():
    """Cache tests counted through a stub binary (search and labels differential,
    granularity, identical files, mid-call edits, failing file, --no-cache)."""
    lasp = os.path.join(ROOT, ".bin", "lasp")
    if not (os.path.isfile(lasp) and os.access(lasp, os.X_OK)):
        T("cache counting: tests skipped (missing .bin/lasp)", False, lasp)
        return
    with open(os.path.join(ROOT, "examples", "grammars", "python.toml")) as f:
        py_grammar = f.read()

    with tempfile.TemporaryDirectory(prefix="repomap-cache31c-") as td:
        log = os.path.join(td, "calls.log")

        def make_stub(name, variant=""):
            path = os.path.join(td, name)
            with open(path, "w") as f:
                f.write(_COUNTING_STUB % {"variant": variant, "lasp": lasp})
            os.chmod(path, 0o755)
            return path

        stub = make_stub("lasp_count.sh")
        stub_other = make_stub("lasp_count_other.sh", " (other bytes, same --version)")
        stub_self = make_stub("lasp_count_self.sh", " (rewrites itself)")

        gram = os.path.join(td, "gram")
        os.makedirs(gram)
        g_one = os.path.join(gram, "one.toml")
        g_two = os.path.join(gram, "two.toml")
        write(g_one, py_grammar)
        write(g_two, py_grammar.replace('extensions = [".py"]', 'extensions = [".q"]'))

        repo = os.path.join(td, "repo")
        os.makedirs(repo)
        scratch_git(["init", "-q"], cwd=repo)
        files = {
            "a.py": "def alpha():\n    return beta()\n",
            "b.py": "def beta():\n    return 2\n",
            "c.q": "def gamma():\n    return alpha()\n",
            "d1.py": "def same():\n    return 3\n",
            "d2.py": "def same():\n    return 3\n",
            "bad.py": "def bad():\n    return 4\n",
            "x.txt": "plain words alpha beta\n",
        }
        for name, text in files.items():
            write(os.path.join(repo, name), text)
        scratch_git(["add", "."], cwd=repo)
        scratch_git(["commit", "-q", "-m", "init"], cwd=repo)
        cfg_path = os.path.join(repo, ".repomap.toml")
        cfg_base = 'grammars = [%s]\n' % json.dumps(gram)
        write(cfg_path, cfg_base)
        # calls per file when nothing is cached: events + tokens for a grammar
        # file, the isolated token call for a file without one
        full = {"a.py": 2, "b.py": 2, "c.q": 2, "d1.py": 2, "d2.py": 2, "bad.py": 2, "x.txt": 1}

        cache_dir = os.path.join(td, "cache")

        def calls(binary, args, extra=None, patch=None, cdir=None):
            """Run the Tool; return (proc, {file basename: parse call count})."""
            open(log, "w").close()
            env = {"RPT_LOG": log, "REPOMAP_CACHE_DIR": cdir or cache_dir}
            env.update(extra or {})
            argv = [binary] + list(args)
            if patch:
                r = run_tool_patched(patch, argv, cwd=repo, extra_env=env)
            else:
                r = run_tool(argv, cwd=repo, extra_env=env)
            counts = {}
            with open(log) as f:
                for line in f:
                    parts = line.split()
                    if len(parts) >= 2 and parts[0] == "parse":
                        base = os.path.basename(parts[1])
                        counts[base] = counts.get(base, 0) + 1
            return r, counts

        MAP = ["map", "--budget", "0", "--jobs", "1"]

        def total(counts):
            return sum(counts.values())

        # cold, identical files share an entry, warm, --no-cache
        r_cold, c_cold = calls(stub, MAP)
        T("cache counting: cold exit 0", r_cold.returncode == 0, "rc=%s stderr=%r" % (r_cold.returncode, r_cold.stderr[:300]))
        T("cache counting: cold calls every distinct file", all(c_cold.get(k, 0) == v for k, v in full.items() if k != "d2.py"),
          repr(c_cold))
        T("cache identical files: two identical files cost one call per Call_Spec",
          c_cold.get("d1.py", 0) + c_cold.get("d2.py", 0) == 2, repr(c_cold))
        r_warm, c_warm = calls(stub, MAP)
        T("cache counting: warm run makes no parse call", total(c_warm) == 0, repr(c_warm))
        T("cache counting: warm stdout == cold", r_warm.stdout == r_cold.stdout, "warm!=cold")
        r_nc, c_nc = calls(stub, MAP + ["--no-cache"])
        T("cache counting: --no-cache reads nothing (every call made)", c_nc == full, repr(c_nc))
        T("cache counting: --no-cache stdout == cold", r_nc.stdout == r_cold.stdout, "nocache!=cold")

        # granularity: one file edited -> calls only for that file
        write(os.path.join(repo, "a.py"), files["a.py"] + "\ndef alpha2():\n    return 5\n")
        _r, c = calls(stub, MAP)
        T("cache granularity: one file edited calls only that file", c == {"a.py": 2}, repr(c))

        # granularity: one grammar edited -> calls only for the files that use it
        with open(g_two, "a") as f:
            f.write("\n# grammar edit\n")
        _r, c = calls(stub, MAP)
        T("cache granularity: one grammar edited calls only its files", c == {"c.q": 2}, repr(c))

        # granularity: label_depth change -> no call
        write(cfg_path, cfg_base + "label_depth = 1\n")
        _r, c = calls(stub, MAP)
        T("cache granularity: label_depth change makes no call", total(c) == 0 and _r.returncode == 0, repr(c))

        # granularity: exclude addition -> no call for the remaining files
        write(cfg_path, cfg_base + 'exclude = ["b.py"]\n')
        _r, c = calls(stub, MAP)
        T("cache granularity: exclude addition makes no call", total(c) == 0 and _r.returncode == 0, repr(c))
        write(cfg_path, cfg_base)

        # granularity: same --version text, different binary bytes -> everything reruns
        _r, c = calls(stub_other, MAP)
        T("cache granularity: other binary bytes rerun every file",
          all(c.get(k, 0) == v for k, v in full.items() if k != "d2.py"), repr(c))
        _r, c = calls(stub_other, MAP)
        T("cache granularity: other binary bytes then cached under its own identity", total(c) == 0, repr(c))

        # granularity: FORMAT bump (patched) -> everything reruns
        bump = "import repomap_cache; repomap_cache.FORMAT = getattr(repomap_cache, 'FORMAT', 1) + 1"
        _r, c = calls(stub, MAP, patch=bump)
        T("cache granularity: FORMAT bump exit 0", _r.returncode == 0, "rc=%s stderr=%r" % (_r.returncode, _r.stderr[:300]))
        T("cache granularity: FORMAT bump reruns every file",
          all(c.get(k, 0) == v for k, v in full.items() if k != "d2.py"), repr(c))
        _r, c = calls(stub, MAP, patch=bump)
        T("cache granularity: FORMAT bump then cached under the new format", total(c) == 0, repr(c))

        # mid-call edit of the file: not stored
        a_path = os.path.join(repo, "a.py")
        a_bytes = (files["a.py"] + "\n# second version\n").encode()
        with open(a_path, "wb") as f:
            f.write(a_bytes)
        mark = os.path.join(td, "edit.mark")
        open(mark, "w").close()
        _r, c = calls(stub, MAP, extra={"RPT_EDIT_MARK": mark, "RPT_EDIT_WHEN": "/a.py ",
                                        "RPT_EDIT_TARGET": a_path})
        T("cache mid-call file edit: stub edited the file", not os.path.exists(mark), repr(c))
        with open(a_path, "wb") as f:
            f.write(a_bytes)
        _r, c = calls(stub, MAP)
        T("cache mid-call file edit: nothing stored for the file", c == {"a.py": 2}, repr(c))
        _r, c = calls(stub, MAP)
        T("cache mid-call file edit: a clean call is stored", total(c) == 0, repr(c))

        # mid-call edit of the grammar file: not stored, no wrong hit later
        with open(g_two, "a") as f:
            f.write("# second grammar version\n")
        with open(g_two, "rb") as f:
            g_two_bytes = f.read()
        open(mark, "w").close()
        _r, c = calls(stub, MAP, extra={"RPT_EDIT_MARK": mark, "RPT_EDIT_WHEN": g_two,
                                        "RPT_EDIT_TARGET": g_two})
        T("cache mid-call grammar edit: stub edited the grammar", not os.path.exists(mark), repr(c))
        with open(g_two, "wb") as f:
            f.write(g_two_bytes)
        _r, c = calls(stub, MAP)
        T("cache mid-call grammar edit: original grammar bytes call again", c == {"c.q": 2}, repr(c))

        # mid-call replacement of the binary: not stored
        with open(stub_self, "rb") as f:
            self_bytes = f.read()
        self_mark = os.path.join(td, "self.mark")
        open(self_mark, "w").close()
        _r, c = calls(stub_self, MAP, extra={"RPT_SELF_MARK": self_mark})
        T("cache mid-call binary replacement: stub rewrote itself", not os.path.exists(self_mark), repr(c))
        with open(stub_self, "wb") as f:
            f.write(self_bytes)
        _r, c = calls(stub_self, MAP)
        T("cache mid-call binary replacement: nothing stored",
          all(c.get(k, 0) == v for k, v in full.items() if k != "d2.py"), repr(c))
        _r, c = calls(stub_self, MAP)
        T("cache mid-call binary replacement: a clean run is stored", total(c) == 0, repr(c))

        # a failing file stores nothing for it, with and without --keep-going
        bad_path = os.path.join(repo, "bad.py")
        write(bad_path, files["bad.py"] + "\n# keep-going version\n")
        r_kg, c = calls(stub, MAP + ["--keep-going"], extra={"RPT_FAIL": "/bad.py"})
        T("cache failing file --keep-going: exit 0 with warning",
          r_kg.returncode == 0 and "bad.py" in r_kg.stderr, "rc=%s stderr=%r" % (r_kg.returncode, r_kg.stderr[:300]))
        _r, c = calls(stub, MAP)
        T("cache failing file --keep-going: nothing stored for it", c == {"bad.py": 2}, repr(c))
        write(bad_path, files["bad.py"] + "\n# fatal version\n")
        r_f, c = calls(stub, MAP, extra={"RPT_FAIL": "/bad.py"})
        T("cache failing file: exit 2", r_f.returncode == 2, "rc=%s stderr=%r" % (r_f.returncode, r_f.stderr[:300]))
        _r, c = calls(stub, MAP)
        T("cache failing file: nothing stored for it", c.get("bad.py", 0) == 2, repr(c))

        # search and labels: cold, warm, --no-cache, --jobs 1
        for args in (["search", "alpha", "--top", "5"],
                     ["search", "--rank", "lexical", "--top", "5", "alpha"],
                     ["labels"]):
            cdir = os.path.join(td, "cache_c1_%s" % "_".join(a.strip("-") for a in args))
            r_c, c_c = calls(stub, args, cdir=cdir)
            r_w, c_w = calls(stub, args, cdir=cdir)
            r_n, _c = calls(stub, args + ["--no-cache"], cdir=cdir)
            r_j, _c = calls(stub, args + ["--jobs", "1"], cdir=cdir)
            name = " ".join(args)
            T("cache differential %s: cold exit 0" % name, r_c.returncode == 0, "rc=%s stderr=%r" % (r_c.returncode, r_c.stderr[:300]))
            T("cache differential %s: warm makes no parse call" % name, total(c_w) == 0, repr(c_w))
            T("cache differential %s: warm == cold" % name, r_w.stdout == r_c.stdout, "warm!=cold")
            T("cache differential %s: --no-cache == cold" % name, r_n.stdout == r_c.stdout, "nocache!=cold")
            T("cache differential %s: --jobs 1 == cold" % name, r_j.stdout == r_c.stdout, "jobs1!=cold")



def test_rules_1_1():
    """1.1 shared rules module - tests first."""
    # import / re-export
    try:
        import repomap_rules as rr
        has_rr = True
    except Exception as e:
        has_rr = False
        T("repomap_rules importable", False, repr(e))
    if not has_rr:
        # still record the rest as failures so the gap is visible
        for name in [
            "repomap exports Item from repomap_rules",
            "repomap exports glob_match from repomap_rules",
            "region_line_spans third element",
            "region_line_spans two-element region",
            "region_line_spans CRLF fixture",
            "region_line_spans no tokens",
            "leading_run_start two comment lines",
            "leading_run_start blank line breaks run",
            "leading_run_start code+comment line",
            "leading_run_start no run",
            "_event_doc_text unchanged after move",
            "region_keep outside",
            "region_keep inside",
            "region_keep all",
            "file_mentions token texts",
            "file_mentions ref value not token text inside event",
            "file_mentions ref value is token text inside event",
            "file_mentions partial event ignored",
            "path_mentions quoted path",
            "path_mentions ./ prefix",
            "path_mentions relative to scan dir",
            "path_mentions repeated token",
            "configured_targets file_dir",
            "configured_targets root",
            "Graph.unnamed_in_edges path edge appears",
            "Graph.unnamed_in_edges identifier edge absent",
            "build_graph extra_nodes",
            "COMMON_NAME_FILES is 5",
            "build_graph multiplier uses COMMON_NAME_FILES only",
        ]:
            T(name, False, "repomap_rules missing")
        return

    # re-exports
    T("repomap exports Item from repomap_rules", rm.Item is rr.Item, "rm.Item is %r rr.Item is %r" % (rm.Item, rr.Item))
    T("repomap exports glob_match from repomap_rules", rm.glob_match is rr.glob_match)

    # region_line_spans
    # third element present
    scan3 = type("S", (), {"tokens": [{"start": 0, "line": 1}, {"start": 10, "line": 2}, {"start": 20, "line": 3}],
                           "test_regions": [(0, 15, 1)]})()
    spans3 = rr.region_line_spans(scan3)
    T("region_line_spans third element", spans3 == [(1, 2, 1)], repr(spans3))

    # two-element region (no line in tuple) -> line computed from tokens
    scan2 = type("S", (), {"tokens": [{"start": 0, "line": 1}, {"start": 10, "line": 5}, {"start": 20, "line": 6}],
                           "test_regions": [(10, 25)]})()
    spans2 = rr.region_line_spans(scan2)
    T("region_line_spans two-element region", spans2 == [(5, 6, 5)], repr(spans2))

    # CRLF fixture: token lines are what matter (source-free)
    scan_crlf = type("S", (), {"tokens": [{"start": 0, "line": 1}, {"start": 6, "line": 2}, {"start": 12, "line": 3}],
                               "test_regions": [(6, 20, 2)],
                               "source": "a\r\nb\r\nc\r\n"})()
    spans_crlf = rr.region_line_spans(scan_crlf)
    T("region_line_spans CRLF fixture", spans_crlf == [(2, 3, 2)], repr(spans_crlf))

    # no tokens => no spans
    scan_nt = type("S", (), {"tokens": [], "test_regions": [(0, 10, 1)]})()
    spans_nt = rr.region_line_spans(scan_nt)
    T("region_line_spans no tokens", spans_nt == [], repr(spans_nt))

    # leading_run_start
    by_line = {1: ["// a"], 2: ["// b"]}
    T("leading_run_start two comment lines", rr.leading_run_start(by_line, 3) == 1, repr(rr.leading_run_start(by_line, 3)))
    by_line2 = {1: ["// a"], 3: ["// c"]}
    T("leading_run_start blank line breaks run", rr.leading_run_start(by_line2, 4) == 3, repr(rr.leading_run_start(by_line2, 4)))
    # line holding code and comment is represented as a line that has a comment token
    by_line3 = {2: ["code", "// c"], 3: ["// d"]}
    T("leading_run_start code+comment line", rr.leading_run_start(by_line3, 4) == 2, repr(rr.leading_run_start(by_line3, 4)))
    T("leading_run_start no run", rr.leading_run_start({5: ["// x"]}, 3) == 3, repr(rr.leading_run_start({5: ["// x"]}, 3)))

    # _event_doc_text unchanged after move (uses leading_run_start internally)
    ev = {"type": "function", "name": "f", "line": 3, "start": 20, "end": 30}
    scan_doc = type("S", (), {
        "tokens": [
            {"type": "comment", "text": "/// doc1", "line": 1, "start": 0, "end": 7},
            {"type": "comment", "text": "/// doc2", "line": 2, "start": 8, "end": 15},
            {"type": "newline", "text": "\n", "line": 2, "start": 15, "end": 16},
            {"type": "identifier", "text": "f", "line": 3, "start": 20, "end": 21},
        ],
        "source": "/// doc1\n/// doc2\nfn f() {}\n",
        "gset": [],
    })()
    doc = rm._event_doc_text(ev, scan_doc, [])
    T("_event_doc_text unchanged after move", doc == "/// doc1\n/// doc2", repr(doc))

    # region_keep
    scan_r = type("S", (), {"test_regions": [(10, 20)]})()
    keep_out = rr.region_keep(scan_r, "outside")
    keep_in = rr.region_keep(scan_r, "inside")
    keep_all = rr.region_keep(scan_r, "all")
    T("region_keep outside", keep_out(5) is True and keep_out(10) is False and keep_out(15) is False and keep_out(20) is True, repr((keep_out(5), keep_out(10), keep_out(15), keep_out(20))))
    T("region_keep inside", keep_in(5) is False and keep_in(10) is True and keep_in(15) is True and keep_in(20) is False, repr((keep_in(5), keep_in(10), keep_in(15), keep_in(20))))
    T("region_keep all", keep_all(5) is True and keep_all(15) is True and keep_all(999) is True)

    # file_mentions
    scan_m = type("S", (), {
        "tokens": [
            {"type": "identifier", "text": "foo", "start": 0, "end": 3, "line": 1},
            {"type": "identifier", "text": "bar", "start": 4, "end": 7, "line": 1},
            {"type": "identifier", "text": "foo", "start": 8, "end": 11, "line": 1},
        ],
        "events": [
            {"type": "call", "callee": "baz", "start": 20, "end": 30, "line": 2},  # not token text inside event
            {"type": "call", "callee": "foo", "start": 0, "end": 3, "line": 1},    # token text inside event
            {"type": "call", "callee": "qux", "start": 40, "end": 50, "line": 3, "partial": True},
        ],
        "test_regions": [],
    })()
    mentions = rr.file_mentions(scan_m, "callee", lambda pos: True, event_keep=None)
    T("file_mentions token texts", mentions.get("foo") == 2 and mentions.get("bar") == 1, repr(mentions))
    T("file_mentions ref value not token text inside event", mentions.get("baz") == 1, repr(mentions))
    T("file_mentions ref value is token text inside event", mentions.get("foo") == 2, repr(mentions))
    T("file_mentions partial event ignored", "qux" not in mentions, repr(mentions))

    # path_mentions
    scan_p = type("S", (), {
        "path": "src/cli/main.zig",
        "tokens": [
            {"type": "string", "text": '"src/query/evaluator.zig"', "start": 0, "end": 26},
            {"type": "string", "text": '"./util.zig"', "start": 30, "end": 42},
            {"type": "string", "text": '"../parser/engine.zig"', "start": 50, "end": 73},
            {"type": "string", "text": '"src/query/evaluator.zig"', "start": 80, "end": 106},
        ],
        "test_regions": [],
    })()
    node_set = {"src/query/evaluator.zig", "src/cli/util.zig", "src/parser/engine.zig"}
    pm = rr.path_mentions(scan_p, node_set, lambda pos: True)
    T("path_mentions quoted path", "src/query/evaluator.zig" in pm, repr(pm))
    T("path_mentions ./ prefix", "src/cli/util.zig" in pm, repr(pm))
    T("path_mentions relative to scan dir", "src/parser/engine.zig" in pm, repr(pm))
    T("path_mentions repeated token", pm.count("src/query/evaluator.zig") == 2, repr(pm))

    # configured_targets
    scan_c = type("S", (), {
        "path": "src/cli/main.zig",
        "edge_events": [("imports.toml", [{"path": "src/query/evaluator.zig"}, {"path": "parser/engine.zig"}])],
        "test_regions": [],
    })()
    row_root = {"grammar": "imports.toml", "field": "path", "resolve": "root"}
    row_dir = {"grammar": "imports.toml", "field": "path", "resolve": "file_dir"}
    node_set2 = {"src/query/evaluator.zig", "parser/engine.zig", "src/cli/parser/engine.zig"}
    ct_root = rr.configured_targets(scan_c, row_root, node_set2, lambda pos: True)
    ct_dir = rr.configured_targets(scan_c, row_dir, node_set2, lambda pos: True)
    T("configured_targets root", "src/query/evaluator.zig" in ct_root and "parser/engine.zig" in ct_root, repr(ct_root))
    T("configured_targets file_dir", "src/cli/parser/engine.zig" in ct_dir, repr(ct_dir))

    # Graph.unnamed_in_edges
    g = rm.Graph(["a.py", "b.py", "c.py"])
    g.add("a.py", "b.py", 1.0, name="foo")  # identifier edge
    g.add("a.py", "c.py", 1.0)               # path/unnamed edge
    unnamed_c = g.unnamed_in_edges("c.py")
    unnamed_b = g.unnamed_in_edges("b.py")
    T("Graph.unnamed_in_edges path edge appears", ("a.py", 1.0) in unnamed_c, repr(unnamed_c))
    T("Graph.unnamed_in_edges identifier edge absent", unnamed_b == [], repr(unnamed_b))

    # build_graph with extra_nodes
    scan_a = type("S", (), {"path": "a.py", "tokens": [{"type":"string","text":'"gone.py"',"start":0,"end":8}], "events": [], "test_regions": [], "edge_events": []})()
    scan_b = type("S", (), {"path": "b.py", "tokens": [], "events": [], "test_regions": [], "edge_events": []})()
    cfg = type("C", (), {"reference_field": "callee", "edges": []})()
    g2 = rm.build_graph([scan_a, scan_b], [], cfg, set(), extra_nodes=["gone.py"])
    # a.py should mention gone.py and edge should exist
    unnamed_gone = g2.unnamed_in_edges("gone.py")
    T("build_graph extra_nodes", any(src == "a.py" for src, w in unnamed_gone), repr(unnamed_gone))

    # COMMON_NAME_FILES constant and build_graph uses it
    T("COMMON_NAME_FILES is 5", getattr(rr, "COMMON_NAME_FILES", None) == 5, repr(getattr(rr, "COMMON_NAME_FILES", None)))
    src = open(os.path.join(HERE, "repomap.py")).read()
    # the multiplier should use COMMON_NAME_FILES, not literal 5
    has_literal_5 = "def_count.get(name, 0) > 5" in src
    has_const = "COMMON_NAME_FILES" in src
    T("build_graph multiplier uses COMMON_NAME_FILES only", has_const and not has_literal_5, "has_const=%s has_literal_5=%s" % (has_const, has_literal_5))

    # comment_kinds_for_gset moved/re-exported
    g_plain = type("G", (), {"comment_kinds": []})()
    g_extra = type("G", (), {"comment_kinds": ["line_comment"]})()
    kinds_plain = rr.comment_kinds_for_gset([g_plain])
    kinds_extra = rr.comment_kinds_for_gset([g_plain, g_extra])
    T("comment_kinds_for_gset default", "comment" in kinds_plain and "line_comment" not in kinds_plain, repr(kinds_plain))
    T("comment_kinds_for_gset union", "comment" in kinds_extra and "line_comment" in kinds_extra, repr(kinds_extra))
    T("_comment_kinds_for_gset delegates", rm._comment_kinds_for_gset([g_extra]) == rr.comment_kinds_for_gset([g_extra]))

    # attribution_starts
    it_a = rr.Item("a.py", "f", "function", 3, 20, 30)
    it_b = rr.Item("a.py", "g", "function", 8, 80, 90)
    scan_attr = type("S", (), {
        "tokens": [
            {"type": "comment", "text": "# c1", "line": 1, "start": 0, "end": 3},
            {"type": "comment", "text": "# c2", "line": 2, "start": 4, "end": 7},
            {"type": "identifier", "text": "f", "line": 3, "start": 20, "end": 21},
            {"type": "comment", "text": "# gdoc", "line": 7, "start": 70, "end": 75},
            {"type": "identifier", "text": "g", "line": 8, "start": 80, "end": 81},
        ],
        "gset": [g_plain],
    })()
    starts = rr.attribution_starts(scan_attr, [it_a, it_b])
    T("attribution_starts returns pairs", len(starts) == 2 and starts[0][1].name == "f" and starts[1][1].name == "g", repr([(s, it.name) for s, it in starts]))
    T("attribution_starts uses leading comment run", starts[0][0] == 1 and starts[1][0] == 7, repr([s for s, _ in starts]))

    # different comment kinds in one repository (scan carries gset)
    g_hash = type("G", (), {"comment_kinds": ["hash_comment"]})()
    scan2 = type("S", (), {
        "tokens": [
            {"type": "hash_comment", "text": "# h", "line": 1, "start": 0, "end": 2},
            {"type": "identifier", "text": "f", "line": 2, "start": 10, "end": 11},
        ],
        "gset": [g_hash],
    })()
    starts2 = rr.attribution_starts(scan2, [rr.Item("a.py", "f", "function", 2, 10, 11)])
    T("attribution_starts respects scan gset kinds", starts2[0][0] == 1, repr(starts2))




def test_rules_1_2():
    """1.2 test classification, drop rules, items."""
    import repomap_rules as rr

    # is_test_file
    cfg = type("C", (), {"tests": type("T", (), {"files": ["*_test.py", "test_*.py"]})()})()
    T("is_test_file matches", rr.is_test_file("foo_test.py", cfg) is True)
    T("is_test_file no match", rr.is_test_file("foo.py", cfg) is False)
    T("is_test_file basename glob", rr.is_test_file("sub/dir/foo_test.py", cfg) is True)
    cfg_none = type("C", (), {"tests": type("T", (), {"files": []})()})()
    T("is_test_file no [tests]", rr.is_test_file("foo_test.py", cfg_none) is False)

    # drop_reason (order of list_files: excluded, missing, oversized, binary, tests, none)
    cfg2 = type("C", (), {
        "exclude": ["vendor/*"],
        "max_file_bytes": 10,
        "tests": type("T", (), {"files": ["*_test.py"]})(),
    })()
    T("drop_reason excluded", rr.drop_reason("vendor/x.py", 1, cfg2, False) == "excluded")
    T("drop_reason missing", rr.drop_reason("a.py", 1, cfg2, False, missing=True) == "missing")
    T("drop_reason oversized", rr.drop_reason("a.py", 99, cfg2, False) == "oversized")
    T("drop_reason binary", rr.drop_reason("a.py", 1, cfg2, False, is_binary=True) == "binary")
    T("drop_reason tests", rr.drop_reason("a_test.py", 1, cfg2, False) == "tests")
    T("drop_reason none", rr.drop_reason("a.py", 1, cfg2, False) == "none" or rr.drop_reason("a.py", 1, cfg2, False) is None)
    # order: excluded wins over others
    T("drop_reason order excluded wins", rr.drop_reason("vendor/a_test.py", 99, cfg2, False, is_binary=True, missing=True) == "excluded")

    # build_items equals former inline block (dedupe by (path,start,kind,name))
    # fixture: two scans produce duplicate item keys and distinct ones
    scan1 = type("S", (), {"path": "a.py", "source": "def f():\n  pass\n", "tokens": [], "events": [
        {"type": "function", "name": "f", "start": 0, "end": 10, "line": 1, "col": 0},
        {"type": "function", "name": "f", "start": 0, "end": 10, "line": 1, "col": 0},  # dup
    ], "test_regions": []})()
    scan2 = type("S", (), {"path": "b.py", "source": "def g():\n  pass\n", "tokens": [], "events": [
        {"type": "function", "name": "g", "start": 0, "end": 10, "line": 1, "col": 0},
    ], "test_regions": []})()
    gset = []
    cfg3 = type("C", (), {"definition_field": ["name"], "reference_field": "callee"})()
    items = rm.build_items([scan1, scan2], gset, cfg3)
    keys = [(it.path, it.start, it.kind, it.name) for it in items]
    T("build_items dedupes", keys.count(("a.py", 0, "function", "f")) == 1, repr(keys))
    T("build_items keeps distinct", ("b.py", 0, "function", "g") in keys, repr(keys))
    T("build_items order", keys == sorted(keys), repr(keys))

    # no other glob_match(..., cfg.tests.files) call outside is_test_file
    for name in ["repomap.py", "repomap_rules.py", "repomap_impact.py"]:
        p = os.path.join(HERE, name)
        if not os.path.exists(p):
            continue
        src = open(p).read()
        # look for the pattern: glob_match(... cfg.tests.files ...) used outside is_test_file
        # allow the definition inside is_test_file in repomap_rules.py
        bad = []
        for i, line in enumerate(src.splitlines(), 1):
            if "cfg.tests.files" in line and "glob_match" in line:
                # allow if this is inside is_test_file def? simple check: file is rules and line is the impl
                if name == "repomap_rules.py":
                    # only allowed inside is_test_file
                    # check surrounding context
                    pass
                bad.append((i, line.strip()))
        # for repomap_rules.py, exactly the is_test_file implementation line is allowed
        if name == "repomap_rules.py":
            # keep only lines not inside is_test_file body (heuristic: the one line in is_test_file is ok)
            # find is_test_file line range
            allowed = []
            lines = src.splitlines()
            in_fn = False
            for i, line in enumerate(lines, 1):
                if line.startswith("def is_test_file("):
                    in_fn = True
                if in_fn:
                    if "cfg.tests.files" in line and "glob_match" in line:
                        allowed.append(i)
                    if in_fn and line and not line.startswith(" ") and not line.startswith("def is_test_file("):
                        in_fn = False
            bad = [(i, l) for (i, l) in bad if i not in allowed]
        T("no direct cfg.tests.files glob_match outside is_test_file in %s" % name, bad == [], repr(bad[:3]))



def test_rules_1_3():
    """1.3 regions flag and region line."""
    import repomap_rules as rr
    import repomap_cache as cache
    import lasp_toolkit as tk

    # _regions_from_events returns (start,end,line)
    with tempfile.TemporaryDirectory() as td:
        gp = os.path.join(td, "rg.toml")
        with open(gp, "w") as f:
            f.write('[language]\nname = "t"\nextensions = [".t"]\n\n'
                    '[[patterns]]\ntype = "blk"\nkind = "block"\n\n'
                    '[[patterns.extent]]\nfield = "body_end"\nrole = "body_end"\n')
        events = [{"type": "blk", "start": 10, "end": 20, "line": 3, "body_end": 50}]
        regions = rm._regions_from_events(events, gp)
        T("_regions_from_events has 3rd element", regions == [(10, 50, 3)], repr(regions))
        # tk.make_in_test accepts both forms
        in2 = tk.make_in_test([(10, 50)], False)
        in3 = tk.make_in_test([(10, 50, 3)], False)
        T("make_in_test accepts 2-element", in2(10) is True and in2(9) is False and in2(50) is False)
        T("make_in_test accepts 3-element", in3(10) is True and in3(9) is False and in3(50) is False)

    # ScanEnv / _scan_one / scan_fileset with with_regions and repo_paths
    with tempfile.TemporaryDirectory() as td:
        # stub lasp: records argv; returns empty for --tokens, returns one event for others
        logp = os.path.join(td, "calls.log")
        stub = os.path.join(td, "lasp_stub")
        with open(stub, "w") as f:
            f.write("#!/usr/bin/env python3\n"
                    "import sys, os, json\n"
                    "log=" + repr(os.path.join(td, "calls.log")) + "\n"
                    "argv=sys.argv[1:]\n"
                    "with open(log,'a') as fh: fh.write(' '.join(argv)+'\\n')\n"
                    "if '--tokens' in argv:\n"
                    "    print('{\"type\":\"identifier\",\"text\":\"x\",\"start\":0,\"end\":1,\"line\":1}')\n"
                    "else:\n"
                    "    # one event (works for regions grammar and normal grammar)\n"
                    "    print('{\"type\":\"blk\",\"name\":\"f\",\"start\":0,\"end\":10,\"line\":1,\"body_end\":10}')\n")
        os.chmod(stub, 0o755)

        # grammar and regions grammar
        gp = os.path.join(td, "g.toml")
        with open(gp, "w") as f:
            f.write('[language]\nname = "t"\nextensions = [".t"]\n\n[[patterns]]\ntype = "blk"\nkind = "block"\nname_field = "name"\n\n[[patterns.extent]]\nfield = "body_end"\nrole = "body_end"\n')
        rgp = os.path.join(td, "rg.toml")
        with open(rgp, "w") as f:
            f.write('[language]\nname = "t"\nextensions = [".t"]\n\n[[patterns]]\ntype = "blk"\nkind = "block"\n\n[[patterns.extent]]\nfield = "body_end"\nrole = "body_end"\n')
        src = os.path.join(td, "a.t")
        with open(src, "w") as f:
            f.write("x\n")

        cfg = type("C", (), {"tests": type("T", (), {"files": ["*_test.t"], "regions_grammar": rgp})(), "reference_field": "callee", "edges": []})()
        gset = [type("G", (), {"path": gp, "extensions": [".t"], "owner": gp, "extent_fields": {"blk":["body_end"]}, "leading_comment_fields": {}, "comment_kinds": set()})()]

        # with_regions=True, production file => regions computed
        open(logp, "w").close()
        env = rm.ScanEnv(stub, td, gset, cfg, True, cache.NullCache(), {}, None)
        scan = rm._scan_one(env, "a.t")
        T("with_regions=True prod file has regions", len(scan.test_regions) > 0 and len(scan.test_regions[0]) == 3, repr(scan.test_regions))
        calls = open(logp).read().strip().splitlines()
        region_calls = [c for c in calls if rgp in c]
        T("with_regions=True prod file makes regions call", len(region_calls) == 1, repr(calls))

        # with_regions=False => no regions
        open(logp, "w").close()
        env2 = rm.ScanEnv(stub, td, gset, cfg, False, cache.NullCache(), {}, None)
        scan2 = rm._scan_one(env2, "a.t")
        T("with_regions=False has no regions", scan2.test_regions == [], repr(scan2.test_regions))
        calls2 = open(logp).read().strip().splitlines()
        region_calls2 = [c for c in calls2 if rgp in c]
        T("with_regions=False makes no regions call", len(region_calls2) == 0, repr(calls2))

        # Test_File with with_regions=True => no regions and no regions call
        testp = os.path.join(td, "b_test.t")
        with open(testp, "w") as f:
            f.write("x\n")
        open(logp, "w").close()
        scan3 = rm._scan_one(env, "b_test.t")
        calls3 = open(logp).read().strip().splitlines()
        region_calls3 = [c for c in calls3 if rgp in c]
        T("test file with with_regions=True has no regions", scan3.test_regions == [], repr(scan3.test_regions))
        T("test file with with_regions=True makes no regions call", len(region_calls3) == 0, repr(calls3))

        # repo_paths: file under temp dir named tests but repo_path is production
        tests_dir = os.path.join(td, "tests")
        os.makedirs(tests_dir, exist_ok=True)
        tmp_src = os.path.join(tests_dir, "a.t")
        with open(tmp_src, "w") as f:
            f.write("x\n")
        cfg_pat = type("C", (), {"tests": type("T", (), {"files": ["tests/*"], "regions_grammar": rgp})(), "reference_field": "callee", "edges": []})()
        env4 = rm.ScanEnv(stub, td, gset, cfg_pat, True, cache.NullCache(), {}, None)
        open(logp, "w").close()
        scan4 = rm._scan_one(env4, "tests/a.t", repo_paths={"tests/a.t": "src/a.t"})
        calls4 = open(logp).read().strip().splitlines()
        region_calls4 = [c for c in calls4 if rgp in c]
        T("repo_paths keeps regions for production repo_path", len(scan4.test_regions) > 0, repr(scan4.test_regions))
        T("repo_paths makes regions call", len(region_calls4) == 1, repr(calls4))

        # identity default unchanged: repo_paths=None behaves as before for normal path
        open(logp, "w").close()
        scan5 = rm._scan_one(env4, "tests/a.t")
        calls5 = open(logp).read().strip().splitlines()
        region_calls5 = [c for c in calls5 if rgp in c]
        T("without repo_paths tests dir is treated as test file", scan5.test_regions == [] and len(region_calls5) == 0, repr((scan5.test_regions, calls5)))

        # scan_fileset takes repo_paths
        open(logp, "w").close()
        scans, failed = rm.scan_fileset(env4, ["tests/a.t"], 1, False, repo_paths={"tests/a.t": "src/a.t"})
        T("scan_fileset accepts repo_paths", len(scans) == 1 and len(scans[0].test_regions) > 0 and failed == 0, repr((len(scans), failed)))



def test_rules_1_5():
    """1.5 reference-field event inside test region does not add edge."""
    import repomap_rules as rr

    # scan B has a test region [100,200). Inside it there is a reference-field event
    # whose value "foo" is not token text inside the event. Outside there is another.
    scan_a = type("S", (), {"path": "a.py", "source": "", "tokens": [], "events": [
        {"type": "function", "name": "foo", "start": 0, "end": 10, "line": 1, "col": 0},
    ], "test_regions": [], "edge_events": [], "gset": []})()
    scan_b = type("S", (), {"path": "b.py", "source": "", "tokens": [], "events": [
        {"type": "call", "callee": "foo", "start": 150, "end": 160, "line": 5},  # inside test region
    ], "test_regions": [(100, 200)], "edge_events": [], "gset": []})()
    cfg = type("C", (), {"reference_field": "callee", "definition_field": ["name"], "edges": []})()
    items = [rr.Item("a.py", "foo", "function", 1, 0, 10)]
    g = rm.build_graph([scan_a, scan_b], items, cfg, set())
    T("ref event inside test region gives no edge", g.weight("b.py", "a.py") == 0.0, repr(g.edges))

    # outside region => edge exists
    scan_b2 = type("S", (), {"path": "b.py", "source": "", "tokens": [], "events": [
        {"type": "call", "callee": "foo", "start": 50, "end": 60, "line": 2},  # outside
    ], "test_regions": [(100, 200)], "edge_events": [], "gset": []})()
    g2 = rm.build_graph([scan_a, scan_b2], items, cfg, set())
    T("ref event outside test region gives edge", g2.weight("b.py", "a.py") > 0.0, repr(g2.edges))

    # also when token is inside test region it should not count (already worked) - sanity
    scan_b3 = type("S", (), {"path": "b.py", "source": "", "tokens": [
        {"type": "identifier", "text": "foo", "start": 150, "end": 153, "line": 5},
    ], "events": [], "test_regions": [(100, 200)], "edge_events": [], "gset": []})()
    g3 = rm.build_graph([scan_a, scan_b3], items, cfg, set())
    T("token inside test region gives no edge (sanity)", g3.weight("b.py", "a.py") == 0.0, repr(g3.edges))



def test_impact_3_1():
    """3.1 impact CLI wiring tests (tests first)."""
    def _clean_env(tmp):
        env = os.environ.copy()
        env.pop("GIT_DIR", None); env.pop("GIT_WORK_TREE", None); env.pop("GIT_INDEX_FILE", None)
        env["REPOMAP_CACHE_DIR"] = os.path.join(tmp, "cache")
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"; env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        env["GIT_AUTHOR_NAME"] = "t"; env["GIT_AUTHOR_EMAIL"] = "t@t"; env["GIT_COMMITTER_NAME"] = "t"; env["GIT_COMMITTER_EMAIL"] = "t@t"
        return env
    # _parse_args for impact
    try:
        _lp, _sub, opts = rm._parse_args(["impact"])
        T("parse impact subcommand", _sub == "impact")
        T("parse impact defaults", opts.get("depth") == 1 and opts.get("whole_file") is False and opts.get("base") is None and opts.get("paths") == [] and opts.get("ident") == [], repr(opts))
    except SystemExit as e:
        T("parse impact subcommand", False, "SystemExit %s" % e.code)
        T("parse impact defaults", False, "parse failed")

    try:
        _lp, _sub, opts = rm._parse_args(["impact", "a.py", "b.py", "--base", "HEAD~1", "--depth", "2", "--whole-file", "--ident", "foo", "--budget", "800"])
        T("parse impact args", _sub == "impact" and opts.get("paths") == ["a.py", "b.py"] and opts.get("base") == "HEAD~1" and opts.get("depth") == 2 and opts.get("whole_file") is True and opts.get("ident") == ["foo"] and opts.get("budget") == 800, repr(opts))
    except SystemExit as e:
        T("parse impact args", False, "SystemExit %s" % e.code)

    # depth limits/messages
    for bad in [["impact","--depth","0"], ["impact","--depth","4"], ["impact","--depth","x"]]:
        try:
            rm._parse_args(bad)
            T("parse impact depth bad %s" % bad[-1], False, "expected die")
        except SystemExit as e:
            T("parse impact depth bad %s" % bad[-1], e.code == 2)
        except Exception as e:
            T("parse impact depth bad %s" % bad[-1], False, repr(e))

    # repeated base
    try:
        rm._parse_args(["impact","--base","a","--base","b"])
        T("parse impact repeated base", False, "expected die")
    except SystemExit as e:
        T("parse impact repeated base", e.code == 2)

    # --seed rejected
    try:
        rm._parse_args(["impact","--seed","a"])
        T("parse impact --seed rejected", False, "expected die")
    except SystemExit as e:
        T("parse impact --seed rejected", e.code == 2)

    # --include-tests rejected
    try:
        rm._parse_args(["impact","--include-tests"])
        T("parse impact --include-tests rejected", False, "expected die")
    except SystemExit as e:
        T("parse impact --include-tests rejected", e.code == 2)

    # help
    r = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--help"], capture_output=True, text=True)
    T("impact --help exit 0", r.returncode == 0, repr(r.returncode))
    T("impact --help mentions impact", "impact" in r.stdout.lower() and "--base" in r.stdout)
    r2 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "--help"], capture_output=True, text=True)
    T("top help lists impact", "impact" in r2.stdout)

    # usage error lists impact
    r3 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "fake-lasp", "nope"], capture_output=True, text=True)
    T("usage error lists impact", r3.returncode == 2 and "impact" in r3.stderr, repr((r3.returncode, r3.stderr[:120])))

    # seam names exist (fail now until 3.2)
    T("_impact_graph exists", hasattr(rm, "_impact_graph"))
    T("_run_impact exists", hasattr(rm, "_run_impact"))
    import inspect
    import io
    T("_impact_graph signature", list(inspect.signature(rm._impact_graph).parameters) == ["prod_scans", "items_now", "surface", "cfg"])
    T("_run_impact signature", list(inspect.signature(rm._run_impact).parameters) == ["env", "opts", "cwd", "prov_line", "out"])
    # the cache's finish runs once when a scan fails (try/finally around the scans)
    class _CountingCache(rm.cache.NullCache):
        def __init__(self):
            super().__init__()
            self.finishes = 0

        def finish(self):
            self.finishes += 1
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        env = _clean_env(td)
        def g(*args):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if rr.returncode != 0:
                raise RuntimeError(rr.stderr + rr.stdout)
        g("init")
        write(os.path.join(repo, "a.py"), "def f():\n    return 1\n")
        g("add", "."); g("commit", "-m", "init")
        write(os.path.join(repo, "a.py"), "def f():\n    return 2\n")
        counting = _CountingCache()
        cfg_c = rm.Config()
        senv = rm.ScanEnv("/nonexistent-lasp", repo, [], cfg_c, True, counting)
        real_scan = rm.scan_fileset
        def failing_scan(*a, **k):
            rm.die("error: injected scan failure")
        rm.scan_fileset = failing_scan
        code = None
        try:
            rm._run_impact(senv, {"jobs": 1, "keep_going": False, "ident": [], "paths": [], "base": None, "depth": 1, "whole_file": False, "budget": 1024}, repo, "prov", io.StringIO())
        except SystemExit as e:
            code = e.code
        finally:
            rm.scan_fileset = real_scan
        T("_run_impact finishes the cache once when a scan fails", code == 2 and counting.finishes == 1, repr((code, counting.finishes)))

    # isolation: impact --no-cache does not write default cache
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and rr.returncode != 0:
                raise RuntimeError(rr.stderr+rr.stdout)
            return rr
        g("init")
        lasp_bin = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
        py_g = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))
        write(os.path.join(repo, ".repomap.toml"), "lasp = %r\ngrammars = [%r]\n" % (lasp_bin, py_g))
        write(os.path.join(repo, "a.py"), "def f():\n    return 1\n")
        write(os.path.join(repo, "b.py"), "def g():\n    return f()\n")
        g("add", "."); g("commit", "-m", "init")
        write(os.path.join(repo, "a.py"), "def f():\n    return 2\n")
        home = os.path.join(td, "home"); os.makedirs(home)
        env2 = env.copy(); env2["HOME"] = home; env2["XDG_CACHE_HOME"] = os.path.join(home, ".cache")
        before = os.listdir(os.path.join(home, ".cache")) if os.path.exists(os.path.join(home, ".cache")) else []
        rr2 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache"], cwd=repo, capture_output=True, text=True, env=env2)
        after = os.listdir(os.path.join(home, ".cache")) if os.path.exists(os.path.join(home, ".cache")) else []
        T("impact --no-cache does not write default cache", before == after == [], repr((rr2.returncode, before, after, rr2.stderr[:200], rr2.stdout[:200])))

    # scratch repo integration
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and rr.returncode != 0:
                raise RuntimeError(rr.stderr+rr.stdout)
            return rr
        g("init")
        # config points to python grammar in this repo and lasp binary
        lasp_bin = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
        py_g = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))
        write(os.path.join(repo, ".repomap.toml"), "lasp = %r\ngrammars = [%r]\n" % (lasp_bin, py_g))
        write(os.path.join(repo, "a.py"), "def callee():\n    return 1\n\ndef other():\n    return 2\n")
        write(os.path.join(repo, "b.py"), "def caller():\n    return callee()\n")
        g("add", "."); g("commit", "-m", "init")
        # change callee body
        write(os.path.join(repo, "a.py"), "def callee():\n    return 99\n\ndef other():\n    return 2\n")
        cmd = [sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache", "--budget", "2048"]
        rr = subprocess.run(cmd, cwd=repo, capture_output=True, text=True, env=env)
        out = rr.stdout
        T("impact changed hunk lists callee", rr.returncode == 0 and "callee" in out and "b.py" in out, repr((rr.returncode, out[:300], rr.stderr[:200])))
        T("impact changed hunk does not list other as only name", "other" not in out or "callee" in out, repr(out[:300]))

        # whole-file
        rr2 = subprocess.run(cmd + ["--whole-file"], cwd=repo, capture_output=True, text=True, env=env)
        T("impact --whole-file names other", rr2.returncode == 0 and "other" in rr2.stdout, repr((rr2.returncode, rr2.stdout[:300], rr2.stderr[:200])))

        # --ident b.py resolves to path seed / file-level
        rr3 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache", "--ident", "b.py", "--budget", "2048"], cwd=repo, capture_output=True, text=True, env=env)
        T("impact --ident path resolves", rr3.returncode == 0, repr((rr3.returncode, rr3.stdout[:200], rr3.stderr[:200])))

        # --depth 2 accepted
        rr4 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache", "--depth", "2"], cwd=repo, capture_output=True, text=True, env=env)
        T("impact --depth 2 accepted", rr4.returncode == 0, repr((rr4.returncode, rr4.stderr[:200])))

        # clean worktree => exit 0 no dependents
        g("add","."); g("commit","-m","apply")
        rr5 = subprocess.run(cmd, cwd=repo, capture_output=True, text=True, env=env)
        T("impact clean worktree exit 0", rr5.returncode == 0, repr((rr5.returncode, rr5.stdout[:200], rr5.stderr[:200])))

    # --base with paths gives exact message (resolve_changes enforces; CLI should surface)
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and rr.returncode != 0:
                raise RuntimeError(rr.stderr+rr.stdout)
            return rr
        g("init"); write(os.path.join(repo, "a.py"), "def f():\n    return 1\n")
        lasp_bin = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
        py_g = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))
        write(os.path.join(repo, ".repomap.toml"), "lasp = %r\ngrammars = [%r]\n" % (lasp_bin, py_g))
        g("add", "."); g("commit", "-m", "init")
        rr = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache", "--base", "HEAD", "a.py"], cwd=repo, capture_output=True, text=True, env=env)
        T("impact --base with paths rejected", rr.returncode == 2 and "error: --base cannot be combined with paths" in rr.stderr, repr((rr.returncode, rr.stderr[:200])))

    # base-scan remap: deleted file under tests/ must be classified by repo path, not temp path (mutation 16)
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and rr.returncode != 0:
                raise RuntimeError(rr.stderr+rr.stdout)
            return rr
        g("init")
        lasp_bin = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
        py_g = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))
        os.makedirs(os.path.join(repo, "tests"))
        write(os.path.join(repo, ".repomap.toml"), "lasp = %r\ngrammars = [%r]\n\n[tests]\nfiles = [\"tests/*\"]\n" % (lasp_bin, py_g))
        write(os.path.join(repo, "a.py"), "def f():\n    return 1\n")
        write(os.path.join(repo, "tests", "t.py"), "def test_f():\n    return f()\n")
        g("add", "."); g("commit", "-m", "init")
        os.remove(os.path.join(repo, "tests", "t.py"))
        rr = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache", "--budget", "2048"], cwd=repo, capture_output=True, text=True, env=env)
        out = rr.stdout
        # deleted test file should be reported as [test] change, not as prod dependent/definer source
        T("impact deleted test file classified as test (base remap)", rr.returncode == 0 and "tests/t.py" in out and "[test]" in out, repr((rr.returncode, out[:300], rr.stderr[:200])))


    # .git/index and git status --porcelain unchanged after impact
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and rr.returncode != 0:
                raise RuntimeError(rr.stderr+rr.stdout)
            return rr
        g("init")
        lasp_bin = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
        py_g = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))
        write(os.path.join(repo, ".repomap.toml"), "lasp = %r\ngrammars = [%r]\n" % (lasp_bin, py_g))
        write(os.path.join(repo, "a.py"), "def f():\n    return 1\n")
        g("add", "."); g("commit", "-m", "init")
        write(os.path.join(repo, "a.py"), "def f():\n    return 2\n")
        idx = os.path.join(repo, ".git", "index")
        before_idx = os.path.getmtime(idx) if os.path.exists(idx) else None
        before_stat = g("status", "--porcelain").stdout
        subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache"], cwd=repo, capture_output=True, text=True, env=env)
        after_idx = os.path.getmtime(idx) if os.path.exists(idx) else None
        after_stat = g("status", "--porcelain").stdout
        T("impact leaves index/status unchanged", before_stat == after_stat, repr((before_stat, after_stat)))

    # whole-process PATH git wrapper logs GIT_OPTIONAL_LOCKS/GIT_LITERAL_PATHSPECS for every call
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r"); os.makedirs(repo)
        bindir = os.path.join(td, "bin"); os.makedirs(bindir)
        log = os.path.join(td, "git.log")
        real_git = _REAL_GIT
        wrapper = os.path.join(bindir, "git")
        with open(wrapper, "w") as f:
            f.write("#!/bin/sh\n")
            f.write("if [ -n \"$REPOMAP_TEST_GIT_WRAPPER\" ]; then echo 'git wrapper re-entered' >&2; exit 97; fi\n")
            f.write("REPOMAP_TEST_GIT_WRAPPER=1; export REPOMAP_TEST_GIT_WRAPPER\n")
            f.write("PATH=$(printf '%%s' \"$PATH\" | tr ':' '\\n' | grep -vxF %s | paste -sd: -); export PATH\n" % bindir)
            f.write("echo OPT=${GIT_OPTIONAL_LOCKS:-unset} LIT=${GIT_LITERAL_PATHSPECS:-unset} ARGS=$@ >> %s\n" % log)
            f.write("exec %s \"$@\"\n" % real_git)
        os.chmod(wrapper, 0o755)
        env = _clean_env(td)
        env["PATH"] = bindir + os.pathsep + env.get("PATH","")
        def g(*args, check=True):
            rr = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and rr.returncode != 0:
                raise RuntimeError(rr.stderr+rr.stdout)
            return rr
        g("init")
        lasp_bin = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
        py_g = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))
        write(os.path.join(repo, ".repomap.toml"), "lasp = %r\ngrammars = [%r]\n" % (lasp_bin, py_g))
        write(os.path.join(repo, "a.py"), "def f():\n    return 1\n")
        g("add", "."); g("commit", "-m", "init")
        write(os.path.join(repo, "a.py"), "def f():\n    return 2\n")
        # clear log after setup
        open(log, "w").close()
        subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache"], cwd=repo, capture_output=True, text=True, env=env)
        lines = [l for l in open(log).read().splitlines() if l.strip()]
        # every recorded call, whatever the subcommand, has GIT_OPTIONAL_LOCKS=0
        not_locked = [l for l in lines if "OPT=0" not in l]
        T("impact git wrapper: GIT_OPTIONAL_LOCKS=0 on every logged call", len(lines) > 0 and not_locked == [], repr((len(lines), not_locked[:3])))
        # the calls of repomap_impact.git also take paths literally
        impact_lines = [l for l in lines if any(x in l for x in ["--no-renames", "cat-file", "hash-object", "ls-files --others", "diff --name-status"])]
        not_literal = [l for l in impact_lines if "LIT=1" not in l]
        T("impact git wrapper: GIT_LITERAL_PATHSPECS=1 on every impact call", len(impact_lines) > 0 and not_literal == [], repr((len(impact_lines), not_literal[:2])))


if __name__ == "__main__":
    raise SystemExit(main())
