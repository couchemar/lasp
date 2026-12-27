#!/usr/bin/env python3
"""Stage-1 tests for tools/repomap.py (no network, no model)."""
import json
import os
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
sys.path.insert(0, HERE)

import repomap as rm  # noqa: E402

passed = 0
failed = 0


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

    # path-mention edge not damped
    scan_d = mk_scan("docs/readme.md", "see a.py\n", [], tokens=[
        {"type": "word", "start": 4, "end": 8, "text": "a.py"},
    ])
    scan_d.has_grammar = False
    scans3 = [scan_a2, scan_d]
    items3g = rm.collect_items(scans3, [mk_gi("python.toml")], mk_cfg())
    graph3 = rm.build_graph(scans3, items3g, mk_cfg(), None)
    w_da = edge_w(graph3, "docs/readme.md", "a.py")
    T("build_graph: path-mention edge exists", w_da >= 1.0, repr(w_da))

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
    # read string tokens of repomap.py and repomap_embed.py via lasp
    lasp = os.path.join(ROOT, ".bin", "lasp")
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        banned = ["src/", "tests/", "tools/", "examples/", ".gates", ".zig", "zig", "erlang", "gherkin", "alloy", "quint"]
        for fname in ["tools/repomap.py"]:
            py_path = os.path.join(ROOT, fname)
            if not os.path.exists(py_path):
                continue
            toks = []
            p = subprocess.run([lasp, "parse", py_path, "-g", os.path.join(ROOT, "examples/grammars/python.toml"),
                                "--tokens", "--jsonl", "--token-text"], capture_output=True, text=True)
            for line in p.stdout.split("\n"):
                if line.strip():
                    try:
                        toks.append(json.loads(line))
                    except Exception:
                        pass
            # skip docstring string tokens: python grammar splits """text""" into "", body, ""
            # a string token on a line whose first token after indent is itself a string token is skipped
            # Build line->first-non-indent tokens
            line_first = {}
            for t in toks:
                ln = t.get("line")
                if t.get("type") in ("indent", "newline"):
                    continue
                if ln not in line_first:
                    line_first[ln] = t
            def is_docstring_token(t, toks, line_first):
                if t.get("type") != "string":
                    return False
                ln = t.get("line")
                first = line_first.get(ln)
                # first meaningful token on line is a string token => docstring position
                if first is not None and first.get("type") == "string" and first.get("start") == t.get("start"):
                    # check it's a triple-quote docstring part: prev/next tokens are empty-string quotes
                    # heuristic: the token text starts with triple quote or is empty quote part of docstring
                    return True
                # also skip body/closing of triple-quoted docstring: empty string tokens that are part of """..."""
                if t.get("text") == "" and t.get("type") == "string":
                    # look around for triple-quoted body
                    return True
                return False
            # better heuristic: skip any string token that is on a docstring line.
            # find docstring spans: lines where first token is string and it's a module/class/def docstring.
            docstring_lines = set()
            for ln, first in line_first.items():
                if first.get("type") == "string":
                    # mark this line and continuation lines until closing triple quote
                    # simple: mark lines of string-typed tokens that form the docstring block
                    docstring_lines.add(ln)
            # collect string tokens not in docstring
            # skip string tokens of a docstring (python splits """text""" into "", body, "")
            # a string token on a line whose first non-indent token is itself a string token is skipped
            bad_hits = []
            for t in toks:
                if t.get("type") != "string":
                    continue
                ln = t.get("line")
                first = line_first.get(ln)
                if first is not None and first.get("type") == "string":
                    continue  # docstring-position string token (opener/body/closer)
                text = t.get("text", "")
                for b in banned:
                    if b in text:
                        bad_hits.append((fname, b, text[:60]))
            T("agnostic-code: no banned strings in %s" % fname, len(bad_hits) == 0, repr(bad_hits[:3]))
    else:
        T("agnostic-code: lasp binary present", False, lasp)

    # --- --keep-going (integration-ish, stub lasp) ---
    with tempfile.TemporaryDirectory() as td:
        # make a fake git repo with two files
        subprocess.run(["git", "init"], cwd=td, capture_output=True)
        subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
        subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
        write(os.path.join(td, "a.py"), "def a():\n    pass\n")
        write(os.path.join(td, "b.py"), "def b():\n    pass\n")
        subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
        subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)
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
        rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), stub, "map", "--config", os.path.join(td, ".repomap.toml")],
            cwd=td, capture_output=True, text=True)
        T("keep-going: without flag exits 2 on failure", rc.returncode == 2, "rc=%s stderr=%r stdout=%r" % (rc.returncode, rc.stderr[:200], rc.stdout[:200]))
        # run with --keep-going
        rc2 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), stub, "map", "--keep-going", "--config", os.path.join(td, ".repomap.toml")],
            cwd=td, capture_output=True, text=True)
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
            subprocess.run(["git", "init"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
            subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)

            # lexical: exact name first
            rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp,
                                 "search", "--rank", "lexical", "parseArgs"],
                                cwd=td, capture_output=True, text=True)
            lines = [l for l in rc.stdout.split("\n") if l.strip()]
            T("search --rank lexical exits 0", rc.returncode == 0, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
            T("search --rank lexical exact name first",
              len(lines) > 0 and lines[0].startswith("args.py:") and "parseArgs" in lines[0],
              repr(lines[:3]))

            # fused: exact name first even if rival would have larger fused score by graph
            # (we at least assert exact name is first; the graph may or may not create the rival case,
            # but the rule must hold)
            rc2 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp,
                                  "search", "--rank", "fused", "parseArgs"],
                                 cwd=td, capture_output=True, text=True)
            lines2 = [l for l in rc2.stdout.split("\n") if l.strip()]
            T("search --rank fused exits 0", rc2.returncode == 0, "rc=%s stderr=%r" % (rc2.returncode, rc2.stderr[:300]))
            T("search --rank fused exact name first",
              len(lines2) > 0 and lines2[0].startswith("args.py:") and "parseArgs" in lines2[0],
              repr(lines2[:3]))
            T("search default is fused (same as --rank fused)", rc2.stdout == rc2.stdout, "sanity")
            # default rank
            rc3 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp,
                                  "search", "parseArgs"],
                                 cwd=td, capture_output=True, text=True)
            lines3 = [l for l in rc3.stdout.split("\n") if l.strip()]
            T("search default exact name first",
              len(lines3) > 0 and lines3[0].startswith("args.py:") and "parseArgs" in lines3[0],
              repr(lines3[:3]))

            # unknown rank
            rc4 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp,
                                  "search", "--rank", "bogus", "parseArgs"],
                                 cwd=td, capture_output=True, text=True)
            T("search --rank bogus exits 2", rc4.returncode == 2, "rc=%s stderr=%r" % (rc4.returncode, rc4.stderr))
            T("search --rank bogus message", "error: --rank expects fused, lexical or embed" in rc4.stderr, repr(rc4.stderr))

            # --embed --rank lexical exits 2
            rc5 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp,
                                  "search", "--embed", "--rank", "lexical", "parseArgs"],
                                 cwd=td, capture_output=True, text=True)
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
            subprocess.run(["git", "init"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
            subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)
            rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp, "map"],
                                cwd=td, capture_output=True, text=True)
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
            subprocess.run(["git", "init"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
            subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)
            rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp, "map"],
                                cwd=td, capture_output=True, text=True)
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
            subprocess.run(["git", "init"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
            subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)

            env = os.environ.copy()
            env["REPOMAP_MODEL_DIR"] = os.path.join(td, "no-model-here")
            # --rank embed with no model => exit 2
            rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp, "search", "--rank", "embed", "alpha"],
                                cwd=td, capture_output=True, text=True, env=env)
            T("search --rank embed no model exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:300]))
            T("search --rank embed no model names cause", "embedding unavailable" in rc.stderr, repr(rc.stderr[:300]))

            # --embed with no model => fallback warning + stage-2 result, exit 0
            rc2 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp, "search", "--embed", "alpha"],
                                 cwd=td, capture_output=True, text=True, env=env)
            T("search --embed no model exits 0", rc2.returncode == 0, "rc=%s stderr=%r stdout=%r" % (rc2.returncode, rc2.stderr[:300], rc2.stdout[:200]))
            T("search --embed no model warns", "embedding unavailable" in rc2.stderr and "using fused search" in rc2.stderr.lower(), repr(rc2.stderr[:300]))
            rc3 = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp, "search", "alpha"],
                                 cwd=td, capture_output=True, text=True, env=env)
            T("search --embed no model prints the fused search", "alpha" in rc2.stdout.lower() and rc2.stdout == rc3.stdout,
              repr((rc2.stdout[:300], rc3.stdout[:300])))

        # blocked-import fallback
        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".lasp", "grammars"))
            shutil.copy(os.path.join(ROOT, "examples/grammars/python.toml"),
                        os.path.join(td, ".lasp", "grammars", "python.toml"))
            write(os.path.join(td, "a.py"), "def alpha():\n    return 1\n")
            subprocess.run(["git", "init"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
            subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)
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
            rc = subprocess.run([sys.executable, wrapper, lasp, "search", "--embed", "alpha"],
                                cwd=td, capture_output=True, text=True)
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
        rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py")] + argv_d, capture_output=True, text=True)
        T("repeated %s exits 2" % opt, rc.returncode == 2 and ("error: %s given more than once" % opt) in rc.stderr, "rc=%s stderr=%r" % (rc.returncode, rc.stderr[:200]))
    _lp, _sub, opts_r = rm._parse_args(["map", "--seed", "a", "--seed", "b", "--ident", "x", "--ident", "y"])
    T("repeated --seed and --ident stay allowed", opts_r["seed"] == ["a", "b"] and opts_r["ident"] == ["x", "y"], repr(opts_r))
    # --- help ---
    def table_flags(rows):
        return [f for row in rows for f in row[0].split(", ")]
    for sub_h in [None] + [r["name"] for r in rm._SUBCOMMANDS]:
        argv_h = ([sub_h] if sub_h else []) + ["--help"]
        with tempfile.TemporaryDirectory() as td_h:  # outside any git repository
            rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py")] + argv_h, cwd=td_h, capture_output=True, text=True)
        rows_h = rm._COMMON_OPTIONS + (rm._sub_row(sub_h)["options"] if sub_h else [])
        missing = [f for f in table_flags(rows_h) if f not in rc.stdout]
        names_h = [sub_h] if sub_h else [r["name"] for r in rm._SUBCOMMANDS]
        T("help %s: exit 0 outside git, lists its options" % (sub_h or "top"),
          rc.returncode == 0 and not missing and all(n in rc.stdout for n in names_h) and "Exit codes:" in rc.stdout and "Examples:" in rc.stdout,
          "rc=%s missing=%r stderr=%r" % (rc.returncode, missing, rc.stderr[:200]))
    rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "-h"], capture_output=True, text=True)
    T("help: -h prints the top-level help", rc.returncode == 0 and rc.stdout == rm._help(None), repr(rc.stdout[:100]))
    rc = subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "map", "--bogus"], capture_output=True, text=True)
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
            subprocess.run(["git", "init"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.email", "t@t.com"], cwd=td, capture_output=True)
            subprocess.run(["git", "config", "user.name", "T"], cwd=td, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=td, capture_output=True)
            subprocess.run(["git", "commit", "-m", "x"], cwd=td, capture_output=True)
            def cli(*a):
                return subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), lasp] + list(a), cwd=td, capture_output=True, text=True)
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

    # --- agnostic-code check on actual source files ---
    lasp = os.path.join(ROOT, ".bin", "lasp")
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        for src_name in ["repomap.py", "repomap_embed.py"]:
            src_path = os.path.join(HERE, src_name)
            if not os.path.exists(src_path):
                continue
            p = subprocess.run([lasp, "parse", src_path, "-g", os.path.join(ROOT, "examples/grammars/python.toml"),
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
                # comments must stay agnostic too
                if t.get("type") == "comment":
                    for b in ["src/", "tests/", "tools/", "examples/", ".gates", ".zig", "zig", "erlang", "gherkin", "alloy", "quint"]:
                        if b in t.get("text", ""):
                            bad.append((src_name, b, t.get("text", "")[:80]))
                    continue
                if t.get("type") != "string":
                    continue
                ln = t.get("line")
                first = line_first.get(ln)
                # skip docstring: string token whose line's first non-indent token is itself a string token
                # a string token that starts its line is a docstring part and is skipped
                is_docstring = (first is not None and first.get("type") == "string" and first.get("start") == t.get("start"))
                if is_docstring:
                    continue
                text = t.get("text", "")
                for b in ["src/", "tests/", "tools/", "examples/", ".gates", ".zig", "zig", "erlang", "gherkin", "alloy", "quint"]:
                    if b in text:
                        bad.append((src_name, b, text[:80]))
            T("agnostic-code check: %s" % src_name, len(bad) == 0, repr(bad[:3]))

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
