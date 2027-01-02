#!/usr/bin/env python3
import io
import os
import subprocess
import sys
import shutil
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

# The real git, resolved once from the PATH this process started with, before any test puts a wrapper first.
_REAL_GIT = os.path.realpath(shutil.which("git") or "git")
# Wrapper preamble: refuse to re-enter, and drop the wrapper's own directory from PATH before running the real git
# (a shim such as nix's xcrun git looks `git` up through PATH again).
_WRAPPER_PRELUDE = (
    "import os,sys,subprocess\n"
    "if os.environ.get('REPOMAP_TEST_GIT_WRAPPER'):\n"
    " sys.stderr.write('git wrapper re-entered\\n'); raise SystemExit(97)\n"
    "_here=os.path.dirname(os.path.abspath(__file__))\n"
    "os.environ['REPOMAP_TEST_GIT_WRAPPER']='1'\n"
    "os.environ['PATH']=os.pathsep.join(d for d in os.environ.get('PATH','').split(os.pathsep) if os.path.abspath(d or '.')!=_here)\n"
)

pass_count = 0
fail_count = 0


def T(name, ok, detail=""):
    global pass_count, fail_count
    if ok:
        pass_count += 1
        print("PASS  " + name)
    else:
        fail_count += 1
        msg = "FAIL  " + name
        if detail:
            msg += ": " + detail
        print(msg)


def _clean_env(tmp):
    env = os.environ.copy()
    env["REPOMAP_CACHE_DIR"] = os.path.join(tmp, "cache")
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["GIT_AUTHOR_NAME"] = "t"
    env["GIT_AUTHOR_EMAIL"] = "t@t.com"
    env["GIT_COMMITTER_NAME"] = "t"
    env["GIT_COMMITTER_EMAIL"] = "t@t.com"
    return env


def run_tool(args, cwd, tmp):
    return subprocess.run(
        [sys.executable, os.path.join(HERE, "repomap.py")] + args,
        cwd=cwd, capture_output=True, text=True, env=_clean_env(tmp),
    )


def run_git(args, cwd, env=None):
    e = env or _clean_env(tempfile.mkdtemp())
    return subprocess.run(["git"] + args, cwd=cwd, capture_output=True, text=True, env=e)


def mk_scan(path, source="", tokens=None, events=None, test_regions=None, edge_events=None, gset=None):
    scan = types.SimpleNamespace()
    scan.path = path
    scan.source = source
    scan.tokens = tokens or []
    scan.events = events or []
    scan.test_regions = test_regions or []
    scan.edge_events = edge_events or []
    scan.gset = gset or []
    scan.grammar_names = []
    scan.has_grammar = False
    scan.error = None
    return scan


import types


def test_imports_and_shapes():
    try:
        import repomap_impact as imp
    except Exception as e:
        T("repomap_impact importable", False, repr(e))
        return None

    # import only stdlib, lasp_toolkit, repomap_rules
    src = open(os.path.join(HERE, "repomap_impact.py")).read()
    bad = []
    for line in src.splitlines():
        line = line.strip()
        if line.startswith("import ") or line.startswith("from "):
            mod = line.split()[1].split(".")[0]
            if mod not in ("lasp_toolkit", "repomap_rules") and not mod.startswith("_"):
                # stdlib modules are fine; reject repomap / repomap_embed / repomap_cache / repomap_provenance
                if mod in ("repomap", "repomap_embed", "repomap_cache", "repomap_provenance"):
                    bad.append(line)
    T("repomap_impact imports only stdlib+lasp_toolkit+repomap_rules", bad == [], repr(bad))

    # required names
    for name in ["ImpactError", "git", "diff_args", "parse_hunk_header", "resolve_changes",
                 "read_hunks", "write_base_blobs", "touched_names", "build_surface", "walk",
                 "describe", "find_guards", "render", "confirm_commands"]:
        T("has %s" % name, hasattr(imp, name), "missing")

    # data shapes
    import inspect
    try:
        from repomap_impact import Hunk, Change, Changed_Set, Touched_Name, Removed_Def, Surface, Report
        h = Hunk(1, 2, 3, 4)
        T("Hunk fields", (h.old_start, h.old_count, h.new_start, h.new_count) == (1, 2, 3, 4), repr(h))
        c = Change("a.py", "M", "prod", None, False, (), ())
        T("Change fields", (c.path, c.status, c.kind, c.whole, c.new_ranges, c.old_ranges) == ("a.py", "M", "prod", False, (), ()), repr(c))
        cs = Changed_Set([], [], "HEAD", "diff vs HEAD")
        T("Changed_Set fields", cs.base_rev == "HEAD" and cs.untracked == [], repr(cs))
        tn = Touched_Name("a.py", "f", "mapped", "def", 1, None)
        T("Touched_Name fields", tn.name == "f" and tn.basis == "mapped", repr(tn))
        rd = Removed_Def("a.py", "f")
        T("Removed_Def fields", (rd.path, rd.name) == ("a.py", "f"), repr(rd))
        sf = Surface(frozenset(), frozenset(), frozenset(), [], {}, frozenset(), frozenset(), {}, [])
        T("Surface fields", hasattr(sf, "pairs") and hasattr(sf, "file_level_paths") and hasattr(sf, "per_change"), repr(sf))
        rp = Report([], [], [], [], {"used": 0})
        T("Report fields", hasattr(rp, "changed_rows") and hasattr(rp, "stats"), repr(rp))
    except Exception as e:
        T("data shapes", False, repr(e))
    return imp


def test_parse_hunk_header(imp):
    if imp is None:
        for n in ["plain", "old_count_omitted", "new_count_omitted", "both_omitted", "zero_count", "malformed"]:
            T("parse_hunk_header %s" % n, False, "no module")
        return
    fn = imp.parse_hunk_header
    # four forms of the same reference
    T("parse_hunk_header plain", fn("@@ -1,2 +3,4 @@") == (1,2,3,4), repr(fn("@@ -1,2 +3,4 @@")))
    T("parse_hunk_header old_count_omitted", fn("@@ -1 +2,3 @@") == (1,1,2,3), repr(fn("@@ -1 +2,3 @@")))
    T("parse_hunk_header new_count_omitted", fn("@@ -1,2 +3 @@") == (1,2,3,1), repr(fn("@@ -1,2 +3 @@")))
    T("parse_hunk_header both_omitted", fn("@@ -1 +2 @@") == (1,1,2,1), repr(fn("@@ -1 +2 @@")))
    T("parse_hunk_header zero_count", fn("@@ -0,0 +1,2 @@") == (0,0,1,2), repr(fn("@@ -0,0 +1,2 @@")))
    # malformed
    try:
        fn("not a hunk")
        T("parse_hunk_header malformed", False, "expected error")
    except Exception:
        T("parse_hunk_header malformed", True)


def test_render_and_budget(imp):
    if imp is None:
        for n in ["budget0", "used_le_budget", "caps_10_3_3", "byte_identical", "six_header_lines", "row_forms"]:
            T("render %s" % n, False, "no module")
        return
    # build a hand Report
    changed_rows = ["  a.py  M  names f"]
    dep_rows = ["  b.py  d1 1.000  refs f"]
    guard_rows = ["  t.py  f x1"]
    confirm_rows = ["  .bin/lasp query '*[callee=\"f\"]' b.py -g g.toml"]
    stats = {
        "changed_files": 1, "mapped": 1, "names_walked": 1, "names_not_walked": 0,
        "dependents": 1, "guards": 1, "source": "diff vs HEAD; hunks; depth 1; tests 1 files, 0 regions",
        "untracked": 0, "excluded": 0, "not_in_set": 0,
    }
    r = imp.Report(changed_rows, dep_rows, guard_rows, confirm_rows, stats)
    out1 = imp.render(r, 1024)
    out2 = imp.render(r, 1024)
    T("render byte-identical twice", out1 == out2, "len1=%d len2=%d" % (len(out1), len(out2)))

    lines = out1 if isinstance(out1, list) else out1.splitlines()
    header = lines[:6]
    T("render six header lines", len(header) == 6 and header[0].startswith("# impact:") and
      any("callers inside the changed files" in l for l in header), repr(lines[:8]))
    text1 = "\n".join(lines)
    T("render has sections", "changed" in lines and "dependents" in lines and "guards" in lines and "confirm" in lines)
    T("render row forms", "  a.py  M  names f" in lines and any("d1 1.000" in l for l in lines) and not any("(test region)" in l for l in lines))
    # guard with region
    r2 = imp.Report(["  a.py  M  names f"], [], ["  t_test.py:10 (test region)  f x1"], [], stats)
    out2g = imp.render(r2, 1024)
    out2gl = out2g if isinstance(out2g, list) else out2g.splitlines()
    T("render guard region row", any("(test region)" in l for l in out2gl) and any("t_test.py:10" in l for l in out2gl), repr(out2gl))
    # unmapped row
    r3 = imp.Report(["  x.py  not mapped: untracked"], [], [], [], stats)
    out3g = imp.render(r3, 1024)
    out3gl = out3g if isinstance(out3g, list) else out3g.splitlines()
    T("render unmapped row", any("not mapped: untracked" in l for l in out3gl), repr(out3gl))
    # names only source
    stats2 = dict(stats)
    stats2["source"] = "names given; depth 1; tests 0 files, 0 regions"
    r4 = imp.Report([], [], [], [], stats2)
    out4 = imp.render(r4, 1024)
    out4l = out4 if isinstance(out4, list) else out4.splitlines()
    T("render names only source label", any("names only" in l or "names given" in l for l in out4l if l.startswith("# source:")), repr([l for l in out4l if l.startswith("# source:")]))
    # no definition touched / test region only row forms
    r5 = imp.Report(["  a.py  M  no definition touched", "  b.py  M  test region only", "  c_test.py  M  [test]"], [], [], [], stats)
    out5 = imp.render(r5, 1024)
    out5l = out5 if isinstance(out5, list) else out5.splitlines()
    text5 = "\n".join(out5l)
    T("render special changed rows", "no definition touched" in text5 and "test region only" in text5 and "[test]" in text5, repr(out5l))

    # budget 0 prints no row
    out0 = imp.render(r, 0)
    out0l = out0 if isinstance(out0, list) else out0.splitlines()
    # header still there, but no data rows
    data_rows = [l for l in out0l if l.startswith("  ")]
    T("render budget 0 no rows", data_rows == [], repr(data_rows))

    # used <= budget over 0..2000
    ok = True
    for b in range(0, 2001):
        o = imp.render(r, b)
        ol = o if isinstance(o, list) else o.splitlines()
        # extract used
        used = None
        for l in ol:
            if l.startswith("# budget:"):
                # # budget: <used>/<budget> tokens
                try:
                    used = int(l.split()[2].split("/")[0])
                except Exception:
                    pass
        if used is None or used > b:
            ok = False
            T("render used <= budget", False, "budget=%d used=%r" % (b, used))
            break
    if ok:
        T("render used <= budget 0..2000", True)

    # 10/3/3 token rows, cumulative cap behavior
    # build a report whose changed rows are exactly 10,3,3 tokens worth
    # token estimate is ceil(bytes/4). We'll craft rows by size.
    def row_of_bytes(n):
        # "  x" + padding so utf8 length is n
        base = "  x "
        if n <= len(base):
            return "  x"
        return base + ("a" * (n - len(base)))
    r10 = row_of_bytes(39)  # 10 tokens (ceil((39+1)/4)=10)
    r3a = row_of_bytes(11)  # 3 tokens (ceil((11+1)/4)=3)
    r3b = row_of_bytes(11)  # 3 tokens
    rsmall = imp.Report([r10, r3a, r3b], [], [], [], {**stats, "dependents": 0, "guards": 0})
    # cap for changed is floor(budget*0.2). We want cap=9 and cap=10.
    # floor(b*0.2)=9 => b in 45..49
    out9 = imp.render(rsmall, 45)
    # floor(b*0.2)=10 => b in 50..54
    out10 = imp.render(rsmall, 50)
    out9l = out9 if isinstance(out9, list) else out9.splitlines()
    out10l = out10 if isinstance(out10, list) else out10.splitlines()
    rows9 = [l for l in out9l if l.startswith("  x")]
    rows10 = [l for l in out10l if l.startswith("  x")]
    # at cap 9: row10 (10 tokens) doesn't fit, row3a fits (3), row3b fits (6) => rows2,3
    # at cap 10: row10 fits (10) => row1 only
    T("render caps 10/3/3 at cap9 gives rows 2,3", len(rows9) == 2 and r10 not in out9l and r3a in out9l and r3b in out9l,
      repr({"rows9": rows9, "cap9": 9}))
    T("render caps 10/3/3 at cap10 gives row 1", len(rows10) == 1 and r10 in out10l and r3a not in out10l,
      repr({"rows10": rows10, "cap10": 10}))


def test_confirm_commands(imp):
    if imp is None:
        for n in ["basic", "quote_space", "quote_quote", "no_ref", "outside_top", "budget_cut_not_counted"]:
            T("confirm %s" % n, False, "no module")
        return
    # basic
    cmds = imp.confirm_commands([
        {"path": "b.py", "name": "foo", "reference_field": "callee", "grammar": "g.toml", "lasp": ".bin/lasp"}
    ], top="/repo")
    T("confirm basic", len(cmds) == 1 and "foo" in cmds[0] and "callee" in cmds[0], repr(cmds))

    # quoting path with space
    cmds = imp.confirm_commands([
        {"path": "b b.py", "name": "foo", "reference_field": "callee", "grammar": "g.toml", "lasp": ".bin/lasp"}
    ], top="/repo")
    T("confirm quote_space", len(cmds) == 1 and ("'b b.py'" in cmds[0] or '"b b.py"' in cmds[0]), repr(cmds))

    # name with quote
    cmds = imp.confirm_commands([
        {"path": "b.py", "name": 'a"b', "reference_field": "callee", "grammar": "g.toml", "lasp": ".bin/lasp"}
    ], top="/repo")
    T("confirm quote_quote: a name with a double quote gets no command", cmds == [], repr(cmds))

    # no ref gives none
    cmds = imp.confirm_commands([], top="/repo")
    T("confirm no_ref", cmds == [], repr(cmds))

    # grammar path outside top level printed as given
    cmds = imp.confirm_commands([
        {"path": "b.py", "name": "foo", "reference_field": "callee", "grammar": "/abs/g.toml", "lasp": ".bin/lasp"}
    ], top="/repo")
    T("confirm outside_top", len(cmds) == 1 and "/abs/g.toml" in cmds[0], repr(cmds))

    # dependent cut by budget is not counted (caller should pass only shown deps)
    cmds = imp.confirm_commands([
        {"path": "b.py", "name": "foo", "reference_field": "callee", "grammar": "g.toml", "lasp": ".bin/lasp"},
        {"path": "c.py", "name": "bar", "reference_field": "callee", "grammar": "g.toml", "lasp": ".bin/lasp"},
    ], top="/repo")
    T("confirm budget_cut_not_counted (caller filters)", len(cmds) == 2, repr(cmds))


def test_walk(imp):
    if imp is None:
        for n in ["depth1", "depth2", "depth3", "visited_once", "common_name_excluded", "split_definers", "path_edge_only", "deleted_path_node", "changed_not_dependent", "testfile_not_dependent"]:
            T("walk %s" % n, False, "no module")
        return
    import repomap as rm
    # graph: b defines foo, c calls foo, d calls c's thing etc.
    g = rm.Graph(["a.py", "b.py", "c.py", "d.py"])
    g.add("b.py", "a.py", 2.0, name="foo")  # b references foo defined in a
    g.add("c.py", "b.py", 1.0, name="bar")
    g.add("d.py", "c.py", 1.0, name="baz")
    # also a path edge
    g.add("c.py", "a.py", 1.0)  # unnamed
    prod = {"a.py", "b.py", "c.py", "d.py"}
    files_defining = {"foo": {"a.py"}, "bar": {"b.py"}, "baz": {"c.py"}}
    walked_names = {"foo", "bar", "baz"}
    # depth 1 from a.py via foo
    res = imp.walk(g, ["a.py"], [("a.py", "foo")], [], files_defining, walked_names, prod, 1)
    paths = [r["path"] if isinstance(r, dict) else r.path for r in res]
    T("walk depth1", paths == ["b.py"], repr(paths))

    # depth 2
    res2 = imp.walk(g, ["a.py"], [("a.py", "foo")], [], files_defining, walked_names, prod, 2)
    paths2 = [r["path"] if isinstance(r, dict) else r.path for r in res2]
    T("walk depth2", "b.py" in paths2 and "c.py" in paths2, repr(paths2))
    # b at distance 1, c at distance 2
    dists = { (r["path"] if isinstance(r, dict) else r.path): (r["distance"] if isinstance(r, dict) else r.distance) for r in res2 }
    T("walk depth3/distances", dists.get("b.py") == 1 and dists.get("c.py") == 2, repr(dists))

    # visited once (smallest distance)
    g2 = rm.Graph(["a.py", "b.py", "c.py"])
    g2.add("c.py", "a.py", 1.0, name="foo")
    g2.add("c.py", "b.py", 1.0, name="bar")
    g2.add("b.py", "a.py", 1.0, name="foo")
    files_defining2 = {"foo": {"a.py"}, "bar": {"b.py"}}
    res3 = imp.walk(g2, ["a.py"], [("a.py", "foo")], [], files_defining2, {"foo","bar"}, {"a.py","b.py","c.py"}, 3)
    dists3 = { (r["path"] if isinstance(r, dict) else r.path): (r["distance"] if isinstance(r, dict) else r.distance) for r in res3 }
    T("walk visited_once", dists3.get("c.py") == 1, repr(dists3))

    # common name excluded (not in walked/frontier pairs) - caller passes no pair
    res4 = imp.walk(g, ["a.py"], [], [], files_defining, set(), prod, 1)
    T("walk common_name_excluded", res4 == [], repr(res4))

    # split among definers
    g3 = rm.Graph(["a.py", "a2.py", "b.py"])
    g3.add("b.py", "a.py", 2.0, name="foo")
    g3.add("b.py", "a2.py", 2.0, name="foo")
    files_defining3 = {"foo": {"a.py", "a2.py"}}
    res5 = imp.walk(g3, ["a.py", "a2.py"], [("a.py","foo"), ("a2.py","foo")], [], files_defining3, {"foo"}, {"a.py","a2.py","b.py"}, 1)
    # score for b.py should be 2.0/2 + 2.0/2 = 2.0
    scores5 = { (r["path"] if isinstance(r, dict) else r.path): (r["score"] if isinstance(r, dict) else r.score) for r in res5 }
    T("walk split_definers", abs(scores5.get("b.py", 0) - 2.0) < 1e-6, repr(scores5))

    # path edge only dependent
    g4 = rm.Graph(["a.py", "b.py"])
    g4.add("b.py", "a.py", 1.0)  # unnamed
    res6 = imp.walk(g4, ["a.py"], [], ["a.py"], {"x":{"a.py"}}, {"x"}, {"a.py","b.py"}, 1)
    paths6 = [r["path"] if isinstance(r, dict) else r.path for r in res6]
    T("walk path_edge_only", paths6 == ["b.py"], repr(paths6))

    # deleted path node (extra node in graph)
    g5 = rm.Graph(["b.py", "gone.py"])
    g5.add("b.py", "gone.py", 1.0)
    res7 = imp.walk(g5, ["gone.py"], [], ["gone.py"], {}, set(), {"b.py"}, 1)
    paths7 = [r["path"] if isinstance(r, dict) else r.path for r in res7]
    T("walk deleted_path_node", paths7 == ["b.py"], repr(paths7))

    # changed file not a dependent
    g6 = rm.Graph(["a.py", "b.py"])
    g6.add("b.py", "a.py", 1.0, name="foo")
    g6.add("a.py", "b.py", 1.0, name="bar")
    res8 = imp.walk(g6, ["a.py", "b.py"], [("a.py","foo")], [], {"foo":{"a.py"},"bar":{"b.py"}}, {"foo","bar"}, {"a.py","b.py"}, 2)
    paths8 = [r["path"] if isinstance(r, dict) else r.path for r in res8]
    T("walk changed_not_dependent", paths8 == [], repr(paths8))

    # test file not dependent (not in prod set / not in graph)
    g7 = rm.Graph(["a.py", "b.py"])  # t.py not in graph
    g7.add("b.py", "a.py", 1.0, name="foo")
    res9 = imp.walk(g7, ["a.py"], [("a.py","foo")], [], {"foo":{"a.py"}}, {"foo"}, {"a.py","b.py"}, 1)
    paths9 = [r["path"] if isinstance(r, dict) else r.path for r in res9]
    T("walk testfile_not_dependent", "t.py" not in paths9 and paths9 == ["b.py"], repr(paths9))


def test_find_guards(imp):
    if imp is None:
        for n in ["test_file", "region_line", "two_element_region", "changed_test", "no_tests", "path_hit", "order"]:
            T("guards %s" % n, False, "no module")
        return
    import repomap_rules as rr
    # test file mentions a name
    scan_test = mk_scan("t_test.py", tokens=[{"type":"identifier","text":"foo","start":0,"end":3,"line":1}], events=[])
    scan_prod = mk_scan("a.py", tokens=[], events=[])
    guards = imp.find_guards([scan_test, scan_prod], {"foo"}, set(), "callee", type("C", (), {"tests": type("T", (), {"files":["*_test.py"]})(), "edges": []})())
    # should find guard in t_test.py
    gpaths = [g["path"] if isinstance(g, dict) else g.path for g in guards]
    T("guards test_file", "t_test.py" in gpaths, repr(guards))

    # region with line from tokens (third element)
    scan_r = mk_scan("p.py", tokens=[{"type":"identifier","text":"foo","start":5,"end":8,"line":2}], test_regions=[(0,20,1)])
    guards2 = imp.find_guards([scan_r], {"foo"}, set(), "callee", type("C", (), {"tests": type("T", (), {"files":["*_test.py"]})(), "edges": []})())
    T("guards region_line", len(guards2) == 1 and ((guards2[0]["line"] if isinstance(guards2[0], dict) else guards2[0].line) == 1), repr(guards2))

    # two-element region fallback (line from tokens)
    scan_r2 = mk_scan("p.py", tokens=[{"type":"identifier","text":"foo","start":5,"end":8,"line":2}], test_regions=[(0,20)])
    guards3 = imp.find_guards([scan_r2], {"foo"}, set(), "callee", type("C", (), {"tests": type("T", (), {"files":["*_test.py"]})(), "edges": []})())
    T("guards two_element_region", len(guards3) == 1, repr(guards3))

    # changed test (a test file is a guard like any other)
    guards4 = imp.find_guards([scan_test], {"foo"}, set(), "callee", type("C", (), {"tests": type("T", (), {"files":["*_test.py"]})(), "edges": []})())
    T("guards changed_test", len(guards4) >= 1, repr(guards4))

    # no [tests] means no test-file classification - but find_guards is given scans; if no test patterns, scan not treated as test file guard by file kind? 
    # task says "no [tests]" case gives (none) in guards section overall; find_guards may still find if passed
    guards5 = imp.find_guards([], {"foo"}, set(), "callee", type("C", (), {"tests": type("T", (), {"files":[]})(), "edges": []})())
    T("guards no_tests empty", guards5 == [], repr(guards5))

    # path hit
    scan_p = mk_scan("t_test.py", tokens=[{"type":"string","text":"\"gone.py\"","start":0,"end":8,"line":1}], events=[])
    guards6 = imp.find_guards([scan_p], set(), {"gone.py"}, "callee", type("C", (), {"tests": type("T", (), {"files":["*_test.py"]})(), "edges": []})())
    T("guards path_hit", len(guards6) == 1, repr(guards6))

    # order: more hits first, then path, then line
    scan_t1 = mk_scan("a_test.py", tokens=[{"type":"identifier","text":"foo","start":0,"end":3,"line":1}], events=[])
    scan_t2 = mk_scan("b_test.py", tokens=[{"type":"identifier","text":"foo","start":0,"end":3,"line":1},{"type":"identifier","text":"bar","start":4,"end":7,"line":1}], events=[])
    guards7 = imp.find_guards([scan_t1, scan_t2], {"foo","bar"}, set(), "callee", type("C", (), {"tests": type("T", (), {"files":["*_test.py"]})(), "edges": []})())
    gpaths7 = [g["path"] if isinstance(g, dict) else g.path for g in guards7]
    T("guards order", len(gpaths7) >= 2 and gpaths7[0] == "b_test.py", repr(gpaths7))



def test_resolve_changes_basic(imp):
    if imp is None:
        for n in ["modified_staged","deleted","rename","untracked","no_commit","bad_base","empty_base","base_dash","base_with_paths","path_space","binary_whole","deleted_excluded","deleted_blob_binary","color_diff_external","literal_pathspecs_a1","git_version_old","git_version_unparsable","input_combos_labels"]:
            T("resolve_changes %s" % n, False, "no module")
        return
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r")
        os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            r = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and r.returncode != 0:
                raise RuntimeError(r.stderr + r.stdout)
            return r
        g("init")
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 1\n")
        with open(os.path.join(repo, "b.py"), "w") as f: f.write("def g():\n    return 2\n")
        with open(os.path.join(repo, "c.py"), "w") as f: f.write("def h():\n    return 3\n")
        g("add", ".")
        g("commit", "-m", "init")

        cfg = type("C", (), {"exclude":["excluded/*"],"max_file_bytes":100000,"tests":type("T",(),{"files":["*_test.py"]})()})()
        fset = {"a.py","b.py","c.py"}

        # modified and staged
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 99\n")
        g("add", "a.py")
        with open(os.path.join(repo, "b.py"), "w") as f: f.write("def g():\n    return 22\n")
        try:
            cs = imp.resolve_changes(repo, cfg, "HEAD", None, None, fset, repo)
            paths = {c.path for c in cs.changes}
            T("resolve_changes modified_staged", "a.py" in paths and "b.py" in paths, repr(paths))
        except Exception as e:
            T("resolve_changes modified_staged", False, repr(e))

        # deleted file
        g("rm", "c.py")
        try:
            csd = imp.resolve_changes(repo, cfg, "HEAD", None, None, fset, repo)
            kinds = {c.path: c.status for c in csd.changes}
            T("resolve_changes deleted", kinds.get("c.py") == "D", repr(kinds))
        except Exception as e:
            T("resolve_changes deleted", False, repr(e))

        # rename gives D and A under --no-renames
        # reset
        g("reset", "--hard")
        os.makedirs(os.path.join(repo, "sub"), exist_ok=True)
        with open(os.path.join(repo, "old.py"), "w") as f: f.write("def z():\n    return 1\n")
        g("add", "old.py")
        g("commit", "-m", "add old")
        g("mv", "old.py", "new.py")
        try:
            csr = imp.resolve_changes(repo, cfg, "HEAD", None, None, {"old.py","new.py","a.py","b.py"}, repo)
            st = {c.path: c.status for c in csr.changes}
            T("resolve_changes rename", st.get("old.py") == "D" and st.get("new.py") == "A", repr(st))
        except Exception as e:
            T("resolve_changes rename", False, repr(e))

        # untracked
        g("reset", "--hard")
        with open(os.path.join(repo, "u.py"), "w") as f: f.write("x=1\n")
        try:
            cs2 = imp.resolve_changes(repo, cfg, None, None, None, fset, repo)
            T("resolve_changes untracked", "u.py" in cs2.untracked, repr(cs2.untracked))
        except Exception as e:
            T("resolve_changes untracked", False, repr(e))

        # bad base
        try:
            imp.resolve_changes(repo, cfg, "nosuchrev", None, None, fset, repo)
            T("resolve_changes bad_base", False, "expected error")
        except Exception as e:
            T("resolve_changes bad_base", True, repr(e))
        # empty base
        try:
            imp.resolve_changes(repo, cfg, "", None, None, fset, repo)
            T("resolve_changes empty_base", False, "expected error")
        except Exception as e:
            T("resolve_changes empty_base", True, repr(e))
        # base starts with -
        try:
            imp.resolve_changes(repo, cfg, "-x", None, None, fset, repo)
            T("resolve_changes base_dash", False, "expected error")
        except Exception as e:
            T("resolve_changes base_dash", True, repr(e))
        # base with paths
        try:
            imp.resolve_changes(repo, cfg, "HEAD", ["a.py"], None, fset, repo)
            T("resolve_changes base_with_paths", False, "expected error")
        except Exception as e:
            T("resolve_changes base_with_paths", True, repr(e))

        # path with space
        with open(os.path.join(repo, "a b.py"), "w") as f: f.write("def sp():\n    return 1\n")
        g("add", "a b.py")
        g("commit", "-m", "space")
        with open(os.path.join(repo, "a b.py"), "w") as f: f.write("def sp():\n    return 2\n")
        try:
            css = imp.resolve_changes(repo, cfg, "HEAD", None, None, {"a b.py","a.py","b.py"}, repo)
            T("resolve_changes path_space", any(c.path=="a b.py" for c in css.changes), repr([c.path for c in css.changes]))
        except Exception as e:
            T("resolve_changes path_space", False, repr(e))

        # binary file whole=True
        with open(os.path.join(repo, "bin.dat"), "wb") as f: f.write(b"\x00\x01\x02")
        g("add", "bin.dat")
        g("commit", "-m", "bin")
        with open(os.path.join(repo, "bin.dat"), "wb") as f: f.write(b"\x00\x01\x03")
        try:
            csb = imp.resolve_changes(repo, cfg, "HEAD", None, None, {"bin.dat"}, repo)
            chb = [c for c in csb.changes if c.path=="bin.dat"]
            T("resolve_changes binary_whole", len(chb)==1 and (chb[0].whole is True or chb[0].kind == "unmapped"), repr(chb))
        except Exception as e:
            T("resolve_changes binary_whole", False, repr(e))

        # deleted path matching exclude glob
        g("reset","--hard")
        os.makedirs(os.path.join(repo, "excluded"), exist_ok=True)
        with open(os.path.join(repo,"excluded/x.py"),"w") as f: f.write("x=1\n")
        g("add","."); g("commit","-m","ex")
        g("rm","excluded/x.py")
        try:
            cse = imp.resolve_changes(repo, cfg, "HEAD", None, None, set(), repo)
            unm = [(c.path,c.kind,c.reason) for c in cse.changes]
            T("resolve_changes deleted_excluded", any(p=="excluded/x.py" and k=="unmapped" for p,k,r in unm), repr(unm))
        except Exception as e:
            T("resolve_changes deleted_excluded", False, repr(e))

        # deleted path whose blob is binary
        g("reset","--hard")
        with open(os.path.join(repo, "bblob.bin"), "wb") as f: f.write(b"\x00\x01")
        g("add","."); g("commit","-m","bb")
        g("rm","bblob.bin")
        try:
            csbb = imp.resolve_changes(repo, cfg, "HEAD", None, None, set(), repo)
            unm = [(c.path,c.kind) for c in csbb.changes]
            T("resolve_changes deleted_blob_binary", any(p=="bblob.bin" and k=="unmapped" for p,k in unm), repr(unm))
        except Exception as e:
            T("resolve_changes deleted_blob_binary", False, repr(e))

        # color.diff=always and failing diff.external give same result as without
        g("reset","--hard")
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 77\n")
        try:
            cs_clean = imp.resolve_changes(repo, cfg, "HEAD", None, None, fset, repo)
            g("config","color.diff","always")
            g("config","diff.external","/no/such/diff-tool")
            cs_badcfg = imp.resolve_changes(repo, cfg, "HEAD", None, None, fset, repo)
            a_clean = [(c.path,c.status,c.kind,c.whole,tuple(c.new_ranges),tuple(c.old_ranges)) for c in cs_clean.changes]
            a_bad = [(c.path,c.status,c.kind,c.whole,tuple(c.new_ranges),tuple(c.old_ranges)) for c in cs_badcfg.changes]
            T("resolve_changes color_diff_external", a_clean == a_bad and len(a_clean) > 0, repr((a_clean,a_bad)))
        except Exception as e:
            T("resolve_changes color_diff_external", False, repr(e))

        # a[1].py next to a1.py (hunks of first only) + literal pathspecs wrapper
        g("reset","--hard")
        g("config","--unset","color.diff")
        g("config","--unset","diff.external")
        with open(os.path.join(repo, "a1.py"), "w") as f: f.write("def a1():\n    return 1\n")
        with open(os.path.join(repo, "a[1].py"), "w") as f: f.write("def a2():\n    return 1\n")
        g("add","."); g("commit","-m","brackets")
        with open(os.path.join(repo, "a1.py"), "w") as f: f.write("def a1():\n    return 2\n")
        with open(os.path.join(repo, "a[1].py"), "w") as f: f.write("def a2():\n    return 2\n")
        try:
            # request only a[1].py
            csl = imp.resolve_changes(repo, cfg, None, ["a[1].py"], None, {"a1.py","a[1].py"}, repo)
            paths = [c.path for c in csl.changes]
            T("resolve_changes literal_pathspecs_a1", paths == ["a[1].py"], repr(paths))
        except Exception as e:
            T("resolve_changes literal_pathspecs_a1", False, repr(e))

        # git wrapper logs GIT_OPTIONAL_LOCKS and GIT_LITERAL_PATHSPECS
        with tempfile.TemporaryDirectory() as td2:
            log = os.path.join(td2, "gitlog.txt")
            wrapper = os.path.join(td2, "git")
            realgit = _REAL_GIT
            with open(wrapper, "w") as f:
                f.write("#!/usr/bin/env python3\n" + _WRAPPER_PRELUDE)
                f.write("open(%r,'a').write(str(os.environ.get('GIT_OPTIONAL_LOCKS'))+'|'+str(os.environ.get('GIT_LITERAL_PATHSPECS'))+'|'+' '.join(sys.argv[1:])+'\\n')\n" % log)
                f.write("r=subprocess.run([%r]+sys.argv[1:])\n" % realgit)
                f.write("raise SystemExit(r.returncode)\n")
            os.chmod(wrapper, 0o755)
            env2 = _clean_env(td2)
            env2["PATH"] = td2 + os.pathsep + env2.get("PATH","")
            try:
                # call imp.git directly (module-level wrapper)
                imp.git(repo, ["status"], env=env2)
                lines = open(log).read().strip().splitlines()
                ok = len(lines) >= 1 and all(l.startswith("0|1|") for l in lines)
                T("resolve_changes git_wrapper_env", ok, repr(lines[:3]))
            except Exception as e:
                T("resolve_changes git_wrapper_env", False, repr(e))

    # git version too old / unparsable
    with tempfile.TemporaryDirectory() as td:
        def make_git_wrapper(version_line):
            wrapper = os.path.join(td, "git_" + str(abs(hash(version_line))))
            os.makedirs(wrapper, exist_ok=True)
            script = os.path.join(wrapper, "git")
            realgit = _REAL_GIT
            with open(script, "w") as f:
                f.write("#!/usr/bin/env python3\n" + _WRAPPER_PRELUDE)
                f.write("if sys.argv[1:] == ['--version']:\n print(%r)\n raise SystemExit(0)\n" % version_line)
                f.write("r=subprocess.run([%r]+sys.argv[1:])\nraise SystemExit(r.returncode)\n" % realgit)
            os.chmod(script, 0o755)
            return wrapper
        # old version
        w = make_git_wrapper("git version 2.27.0")
        env2 = _clean_env(td); env2["PATH"] = w + os.pathsep + env2.get("PATH","")
        try:
            if hasattr(imp, "_git_version_check"):
                imp._git_version_check(env=env2)
            else:
                imp.git(td, ["--version"], env=env2)
            T("resolve_changes git_version_old", False, "expected version error")
        except Exception as e:
            msg = str(e)
            T("resolve_changes git_version_old", "2.28" in msg or "version" in msg.lower(), repr(msg))
        # unparsable
        w2 = make_git_wrapper("git version banana")
        env3 = _clean_env(td); env3["PATH"] = w2 + os.pathsep + env3.get("PATH","")
        try:
            if hasattr(imp, "_git_version_check"):
                imp._git_version_check(env=env3)
            else:
                imp.git(td, ["--version"], env=env3)
            T("resolve_changes git_version_unparsable", True)
        except Exception as e:
            # unparsable should not cause the 2.28 message per task? task says "unparsable version line giving none"
            T("resolve_changes git_version_unparsable", "2.28" not in str(e), repr(e))

    # input combinations and # source labels of requirement 1.12
    # names given => source label contains "names only"/"names given"; no diff read
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r")
        os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            r = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and r.returncode != 0:
                raise RuntimeError(r.stderr + r.stdout)
            return r
        g("init")
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 1\n")
        g("add", "."); g("commit", "-m", "init")
        cfg = type("C", (), {"exclude":[],"max_file_bytes":100000,"tests":type("T",(),{"files":[]})()})()
        try:
            csn = imp.resolve_changes(repo, cfg, None, None, ["some_name"], {"a.py"}, repo)
            label = getattr(csn, "base_label", "") or ""
            T("resolve_changes input_combos_labels", ("names" in str(label).lower()) and len(csn.changes) == 0, repr((label, len(csn.changes), csn.untracked)))
        except Exception as e:
            T("resolve_changes input_combos_labels", False, repr(e))
def test_build_surface_basic(imp):
    if imp is None:
        for n in ["touch_inside_fn", "touch_before_first_def_file_level", "pure_deletion", "pure_addition", "span_two_functions", "old_side_uses_base_items", "hunk_inside_test_region", "hunk_spans_region_end", "old_side_base_region", "doc_comment_touches_g", "blank_separated_comment_file_level", "decorator_limit", "file_pseudo_not_in_attributor", "ident_test_only_note", "ident_common_name_note", "modified_no_grammar_file_level", "no_def_touched"]:
            T("surface %s" % n, False, "no module")
        return
    import repomap_rules as rr

    # build simple scan with two functions
    def mk_item(path, name, line, start=0, end=10):
        return rr.Item(path, name, "function", line, start, end)

    # touch inside a function
    scan = mk_scan("a.py", tokens=[], events=[], test_regions=[])
    items_now = [mk_item("a.py","f",5,40,90), mk_item("a.py","g",20,200,290)]
    items_base = list(items_now)
    Change = imp.Change
    changes = [Change("a.py","M","prod",None,False,((6,6),),((6,6),))]
    s = imp.build_surface(changes, items_now, items_base, {"a.py": scan}, {"a.py": scan}, [])
    # f should be touched (line 6 is inside f's range, attr start 5)
    touched = s.per_change["a.py"].names if hasattr(s.per_change["a.py"], "names") else s.per_change["a.py"]["names"]
    T("surface touch_inside_fn", "f" in touched and "g" not in touched, repr(s.per_change["a.py"]))

    # before first Definition => file-level
    changes2 = [Change("a.py","M","prod",None,False,((1,1),),((1,1),))]
    s2 = imp.build_surface(changes2, items_now, items_base, {"a.py": scan}, {"a.py": scan}, [])
    pc2 = s2.per_change["a.py"]
    fl = pc2.file_level if hasattr(pc2, "file_level") else pc2["file_level"]
    T("surface touch_before_first_def_file_level", fl is True, repr(pc2))

    # pure deletion (empty new range, old range has lines)
    changes3 = [Change("a.py","M","prod",None,False,(),((6,6),))]
    s3 = imp.build_surface(changes3, items_now, items_base, {"a.py": scan}, {"a.py": scan}, [])
    touched3 = s3.per_change["a.py"].names if hasattr(s3.per_change["a.py"], "names") else s3.per_change["a.py"]["names"]
    T("surface pure_deletion", "f" in touched3, repr(s3.per_change["a.py"]))

    # pure addition
    changes4 = [Change("a.py","M","prod",None,False,((6,6),),())]
    s4 = imp.build_surface(changes4, items_now, items_base, {"a.py": scan}, {"a.py": scan}, [])
    touched4 = s4.per_change["a.py"].names if hasattr(s4.per_change["a.py"], "names") else s4.per_change["a.py"]["names"]
    T("surface pure_addition", "f" in touched4, repr(s4.per_change["a.py"]))

    # range spanning two functions
    changes5 = [Change("a.py","M","prod",None,False,((6,25),),((6,25),))]
    s5 = imp.build_surface(changes5, items_now, items_base, {"a.py": scan}, {"a.py": scan}, [])
    touched5 = s5.per_change["a.py"].names if hasattr(s5.per_change["a.py"], "names") else s5.per_change["a.py"]["names"]
    T("surface span_two_functions", "f" in touched5 and "g" in touched5, repr(s5.per_change["a.py"]))

    # old side attributed with base Items (function exists only in base)
    items_now2 = [mk_item("a.py","g",20,200,290)]
    items_base2 = [mk_item("a.py","f",5,40,90), mk_item("a.py","g",20,200,290)]
    changes6 = [Change("a.py","M","prod",None,False,(),((6,6),))]
    s6 = imp.build_surface(changes6, items_now2, items_base2, {"a.py": scan}, {"a.py": scan}, [])
    touched6 = s6.per_change["a.py"].names if hasattr(s6.per_change["a.py"], "names") else s6.per_change["a.py"]["names"]
    T("surface old_side_uses_base_items", "f" in touched6, repr(s6.per_change["a.py"]))

    # hunk wholly inside a test region touches nothing, is not file-level and gives test region only
    scan_tr = mk_scan("a.py", tokens=[
        {"type":"identifier","text":"x","start":0,"end":1,"line":1},
        {"type":"identifier","text":"y","start":10,"end":11,"line":5},
        {"type":"identifier","text":"z","start":20,"end":21,"line":6},
        {"type":"identifier","text":"w","start":30,"end":31,"line":10},
    ], events=[], test_regions=[(0,500,1)])
    changes7 = [Change("a.py","M","prod",None,False,((6,6),),((6,6),))]
    s7 = imp.build_surface(changes7, items_now, items_base, {"a.py": scan_tr}, {"a.py": scan_tr}, [])
    pc7 = s7.per_change["a.py"]
    touched7 = pc7.names if hasattr(pc7, "names") else pc7["names"]
    fl7 = pc7.file_level if hasattr(pc7, "file_level") else pc7["file_level"]
    ro7 = pc7.region_only if hasattr(pc7, "region_only") else pc7.get("region_only")
    T("surface hunk_inside_test_region", len(touched7) == 0 and fl7 is False and ro7 is True, repr(pc7))

    # hunk across end of region and next production function
    scan_tr2 = mk_scan("a.py", tokens=[
        {"type":"identifier","text":"x","start":0,"end":1,"line":1},
        {"type":"identifier","text":"y","start":50,"end":51,"line":4},
        {"type":"identifier","text":"z","start":100,"end":101,"line":6},
    ], events=[], test_regions=[(0,40,1)])  # region covers line 1-?; need to craft
    # easier: use region line spans logic via test_regions tuples and tokens
    scan_tr2 = mk_scan("a.py", tokens=[
        {"type":"identifier","text":"x","start":0,"end":1,"line":1},
        {"type":"identifier","text":"y","start":10,"end":11,"line":2},
        {"type":"identifier","text":"z","start":50,"end":51,"line":5},
        {"type":"identifier","text":"w","start":70,"end":71,"line":7},
    ], events=[], test_regions=[(0,20,1)])  # region lines 1-2
    changes8 = [Change("a.py","M","prod",None,False,((2,6),),((2,6),))]
    s8 = imp.build_surface(changes8, items_now, items_base, {"a.py": scan_tr2}, {"a.py": scan_tr2}, [])
    touched8 = s8.per_change["a.py"].names if hasattr(s8.per_change["a.py"], "names") else s8.per_change["a.py"]["names"]
    T("surface hunk_spans_region_end", "f" in touched8, repr(s8.per_change["a.py"]))

    # old side range inside base blob region
    scan_base_r = mk_scan("a.py", tokens=[
        {"type":"identifier","text":"x","start":0,"end":1,"line":1},
        {"type":"identifier","text":"y","start":10,"end":11,"line":2},
        {"type":"identifier","text":"z","start":50,"end":51,"line":5},
    ], events=[], test_regions=[(0,60,1)])
    changes9 = [Change("a.py","M","prod",None,False,(),((2,2),))]
    s9 = imp.build_surface(changes9, items_now, items_base, {"a.py": scan}, {"a.py": scan_base_r}, [])
    touched9 = s9.per_change["a.py"].names if hasattr(s9.per_change["a.py"], "names") else s9.per_change["a.py"]["names"]
    ro9 = s9.per_change["a.py"].region_only if hasattr(s9.per_change["a.py"], "region_only") else s9.per_change["a.py"].get("region_only")
    T("surface old_side_base_region", len(touched9) == 0 and ro9 is True, repr(s9.per_change["a.py"]))

    # doc comment directly above g touches g not previous def
    scan_doc = mk_scan("a.py", tokens=[
        {"type":"comment","text":"# doc f","start":0,"end":5,"line":4},
        {"type":"comment","text":"# doc g","start":100,"end":105,"line":19},
    ], events=[], test_regions=[])
    items_doc = [mk_item("a.py","f",5,10,90), mk_item("a.py","g",20,120,200)]
    changes10 = [Change("a.py","M","prod",None,False,((19,19),),((19,19),))]
    s10 = imp.build_surface(changes10, items_doc, items_doc, {"a.py": scan_doc}, {"a.py": scan_doc}, [])
    touched10 = s10.per_change["a.py"].names if hasattr(s10.per_change["a.py"], "names") else s10.per_change["a.py"]["names"]
    T("surface doc_comment_touches_g", "g" in touched10 and "f" not in touched10, repr(s10.per_change["a.py"]))

    # comment separated by blank line before first Definition is file-level
    scan_gap = mk_scan("a.py", tokens=[
        {"type":"comment","text":"# orphan","start":0,"end":7,"line":1},
        # blank line 2
    ], events=[], test_regions=[])
    changes11 = [Change("a.py","M","prod",None,False,((1,1),),((1,1),))]
    s11 = imp.build_surface(changes11, items_now, items_base, {"a.py": scan_gap}, {"a.py": scan_gap}, [])
    fl11 = s11.per_change["a.py"].file_level if hasattr(s11.per_change["a.py"], "file_level") else s11.per_change["a.py"]["file_level"]
    T("surface blank_separated_comment_file_level", fl11 is True, repr(s11.per_change["a.py"]))

    # decorator line attributed to previous Definition (documented limit)
    scan_dec = mk_scan("a.py", tokens=[], events=[], test_regions=[])
    items_dec = [mk_item("a.py","f",5,10,90), mk_item("a.py","g",20,120,200)]
    changes12 = [Change("a.py","M","prod",None,False,((19,19),),((19,19),))]  # line 19 is decorator line above g but before g's attr start
    # depends on attr start; g attr start is 20, so line 19 is inside (s,e] for range starting at 19 => touches g? but also f is at 5
    # a range that starts on blank lines before a new Definition also touches the preceding Definition (an over-approximation); a changed decorator or attribute line directly above a Definition is attributed to the previous Definition (omission)
    # So line 19 (a decorator directly above g at 20) would be attributed to f (previous def) - the limit.
    s12 = imp.build_surface(changes12, items_dec, items_dec, {"a.py": scan_dec}, {"a.py": scan_dec}, [])
    touched12 = s12.per_change["a.py"].names if hasattr(s12.per_change["a.py"], "names") else s12.per_change["a.py"]["names"]
    T("surface decorator_limit", "f" in touched12, repr(s12.per_change["a.py"]))

    # file pseudo item never in attributor input - whole file change still works
    items_file = [rr.Item("a.py","(file)","file",1,0,0)]
    changes13 = [Change("a.py","M","prod",None,True,(),())]
    s13 = imp.build_surface(changes13, items_file, items_file, {"a.py": scan}, {"a.py": scan}, [])
    T("surface file_pseudo_not_in_attributor", s13 is not None, repr(s13))

    # ident test-only name note
    s14 = imp.build_surface([], [], [], {}, {}, ["helper"])
    not_walked14 = s14.not_walked
    T("surface ident_test_only_note", "helper" in not_walked14 or any("helper" in n.lower() for n in s14.notes), repr((s14.not_walked, s14.notes)))

    # ident common name note (>5 prod files)
    many = [mk_item("p%d.py" % i, "common", 1, 0, 10) for i in range(6)]
    s15 = imp.build_surface([], many, [], {}, {}, ["common"])
    T("surface ident_common_name_note", "common" in s15.not_walked and len(s15.pairs) == 0, repr((s15.not_walked, s15.pairs, s15.notes)))

    # modified file with no grammar touches no name and is file-level
    changes16 = [Change("a.txt","M","prod",None,True,(),())]
    s16 = imp.build_surface(changes16, [], [], {}, {}, [])
    pc16 = s16.per_change["a.txt"]
    fl16 = pc16.file_level if hasattr(pc16, "file_level") else pc16["file_level"]
    names16 = pc16.names if hasattr(pc16, "names") else pc16["names"]
    T("surface modified_no_grammar_file_level", fl16 is True and len(names16) == 0, repr(pc16))

    # name defined in one production file and two test files is walked, undivided, unmarked
    # caller passes only production items
    items_mixed = [mk_item("p.py","foo",1,0,10)]
    scanp = mk_scan("p.py", tokens=[], events=[], test_regions=[])
    s_mixed = imp.build_surface([], items_mixed, [], {"p.py":scanp}, {}, ["foo"])
    T("surface test_defs_not_counted walked", "foo" in s_mixed.walked, repr((s_mixed.walked, s_mixed.not_walked)))
    T("surface test_defs_not_counted divisor", len(s_mixed.files_defining.get("foo", set())) == 1, repr(s_mixed.files_defining))
    # unmarked = not starred (render concern) / divisor 1 means unmarked

    # name defined in six production files plus a test helper is not walked
    many2 = [mk_item("p%d.py" % i, "common2", 1, 0, 10) for i in range(6)]
    s_many2 = imp.build_surface([], many2, [], {}, {}, ["common2"])
    T("surface 6prod_plus_test_not_walked", "common2" in s_many2.not_walked and "common2" not in s_many2.walked, repr((s_many2.walked,s_many2.not_walked)))

    # a touched name defined in six production files is not walked; in five it is
    many3 = [mk_item("p%d.py" % i, "common3", 1, 0, 10) for i in range(6)]
    s_many3 = imp.build_surface([Change("p0.py", "M", "prod", None, True, (), ())], many3, many3, {}, {}, [])
    T("surface touched name in six production files is not walked",
      "common3" in s_many3.not_walked and "common3" not in s_many3.walked and not s_many3.pairs and
      s_many3.per_change["p0.py"].not_walked == ("common3",), repr((s_many3.walked, s_many3.not_walked, s_many3.pairs)))
    many5 = [mk_item("p%d.py" % i, "common5", 1, 0, 10) for i in range(5)]
    s_many5 = imp.build_surface([Change("p0.py", "M", "prod", None, True, (), ())], many5, many5, {}, {}, [])
    T("surface touched name in five production files is walked",
      "common5" in s_many5.walked and not s_many5.not_walked and ("p0.py", "common5") in s_many5.pairs,
      repr((s_many5.walked, s_many5.not_walked, s_many5.pairs)))

    # no definition touched (not file-level)
    changes17 = [Change("a.py","M","prod",None,False,(),())]
    s17 = imp.build_surface(changes17, items_now, items_base, {"a.py": scan}, {"a.py": scan}, [])
    pc17 = s17.per_change["a.py"]
    fl17 = pc17.file_level if hasattr(pc17, "file_level") else pc17["file_level"]
    names17 = pc17.names if hasattr(pc17, "names") else pc17["names"]
    ro17 = pc17.region_only if hasattr(pc17, "region_only") else pc17.get("region_only", False)
    T("surface no_def_touched", fl17 is False and len(names17) == 0 and not ro17, repr(pc17))


def test_write_base_blobs_and_describe(imp):
    if imp is None:
        for n in ["write_base_blobs_pairs", "describe_refs_mentions", "removed_name_pseudo_def"]:
            T("%s" % n, False, "no module")
        return
    import repomap_rules as rr

    # write_base_blobs
    with tempfile.TemporaryDirectory() as td:
        repo = os.path.join(td, "r")
        os.makedirs(repo)
        env = _clean_env(td)
        def g(*args, check=True):
            r = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, env=env)
            if check and r.returncode != 0:
                raise RuntimeError(r.stderr + r.stdout)
            return r
        g("init")
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 1\n")
        g("add", ".")
        g("commit", "-m", "init")
        # modify
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 2\n")
        Change = imp.Change
        changes = [Change("a.py","M","prod",None,False,((2,2),),((2,2),))]
        tmp = os.path.join(td, "tmp")
        os.makedirs(tmp)
        pairs = imp.write_base_blobs(repo, "HEAD", changes, tmp)
        T("write_base_blobs_pairs", len(pairs) == 1 and pairs[0][0] == "a.py" and os.path.basename(pairs[0][1]) == "a.py", repr(pairs))
        # content is base blob
        if pairs:
            got = open(pairs[0][1]).read()
            T("write_base_blobs content is base", "return 1" in got, repr(got[:60]))
        # deleted file also gets blob
        with open(os.path.join(repo, "a.py"), "w") as f: f.write("def f():\n    return 1\n")
        g("add","."); g("commit","-m","readd", check=False)
        g("rm","a.py")
        changes_d = [Change("a.py","D","prod",None,False,(),((1,2),))]
        tmp2 = os.path.join(td, "tmp2"); os.makedirs(tmp2)
        pairs_d = imp.write_base_blobs(repo, "HEAD", changes_d, tmp2)
        T("write_base_blobs deleted", len(pairs_d) == 1 and pairs_d[0][0] == "a.py", repr(pairs_d))

    # describe
    scan = mk_scan("b.py", events=[{"type":"call","callee":"foo","start":0,"end":3}], tokens=[])
    refs, mentions = imp.describe("b.py", scan, [("foo", 1.0)], "callee")
    T("describe_refs_mentions", ("foo", 1.0) in refs or ("foo", 1.0) in mentions, repr((refs, mentions)))

    # removed-name pseudo-Definition handled by build_surface (pseudo items in surface)
    scan_a = mk_scan("a.py", tokens=[], events=[], test_regions=[])
    items_now = []
    items_base = [rr.Item("a.py","oldf","function",1,0,10)]
    Change = imp.Change
    changes = [Change("a.py","M","prod",None,True,(),())]
    s = imp.build_surface(changes, items_now, items_base, {"a.py": scan_a}, {"a.py": scan_a}, [])
    T("removed_name_pseudo_def", len(s.pseudo_items) >= 1 and any(it.name == "oldf" for it in s.pseudo_items), repr(s.pseudo_items))


def test_attribution_starts():
    # attribution_starts lives in repomap_rules (shared helper)
    try:
        import repomap_rules as rr
    except Exception as e:
        T("attribution_starts import", False, repr(e))
        return
    # two grammars with different comment kinds
    g_hash = type("G", (), {"comment_kinds": ["hash_comment"]})()
    scan = mk_scan("a.py", tokens=[
        {"type": "hash_comment", "text": "# doc", "line": 1, "start": 0, "end": 4},
        {"type": "identifier", "text": "f", "line": 2, "start": 10, "end": 11},
    ], gset=[g_hash])
    it = rr.Item("a.py", "f", "function", 2, 10, 11)
    starts = rr.attribution_starts(scan, [it])
    T("attribution_starts uses scan gset kinds", len(starts)==1 and starts[0][0]==1, repr(starts))
    scan2 = mk_scan("a.py", tokens=[
        {"type": "line_comment", "text": "// doc", "line": 1, "start": 0, "end": 5},
        {"type": "identifier", "text": "f", "line": 2, "start": 10, "end": 11},
    ], gset=[g_hash])
    starts2 = rr.attribution_starts(scan2, [it])
    T("attribution_starts ignores other-grammar comment kind", len(starts2)==1 and starts2[0][0]==2, repr(starts2))
    # block comment spanning two lines directly above a Definition is not a leading run (pinned)
    scan3 = mk_scan("a.py", tokens=[
        {"type": "comment", "text": "/* line1\nline2 */", "line": 1, "start": 0, "end": 18},
        {"type": "identifier", "text": "f", "line": 3, "start": 30, "end": 31},
    ], gset=[type("G", (), {"comment_kinds": []})()])
    starts3 = rr.attribution_starts(scan3, [rr.Item("a.py","f","function",3,30,31)])
    T("attribution_starts block comment not a leading run", len(starts3)==1 and starts3[0][0]==3, repr(starts3))

LASP_BIN = os.path.abspath(os.path.join(HERE, "..", ".bin", "lasp"))
PY_GRAMMAR = os.path.abspath(os.path.join(HERE, "..", "examples", "grammars", "python.toml"))


def _scratch_repo(td, files, extra_config="", lasp=None):
    """A committed scratch repository with the Python grammar; `files` maps path -> text."""
    repo = os.path.join(td, "r")
    os.makedirs(repo)
    env = _clean_env(td)

    def g(*args):
        return subprocess.run(["git"] + list(args), cwd=repo, capture_output=True, text=True, env=env)

    g("init")
    with open(os.path.join(repo, ".repomap.toml"), "w") as f:
        f.write("lasp = %r\ngrammars = [%r]\n%s" % (lasp or LASP_BIN, PY_GRAMMAR, extra_config))
    for rel, text in files.items():
        full = os.path.join(repo, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as f:
            f.write(text)
    g("add", ".")
    g("commit", "-m", "init")
    return repo, g


def _write(repo, rel, text):
    with open(os.path.join(repo, rel), "w") as f:
        f.write(text)


def _section_rows(lines, name):
    """The rows under the heading `name`, up to the next heading."""
    headings = ("changed", "dependents", "guards", "confirm")
    i = lines.index(name)
    rows = []
    for line in lines[i + 1:]:
        if line in headings:
            break
        rows.append(line)
    return rows


def test_review_render(imp):
    stats = {"changed_files": 1, "mapped": 1, "names_walked": 1, "names_not_walked": 0, "dependents": 0, "guards": 0,
             "source": "diff vs HEAD", "mode": "hunks", "depth": 1, "tests_configured": True, "tests_files": 3,
             "regions": 2, "untracked": 0, "excluded": 0, "not_in_set": 0, "failed": 0}
    empty = imp.Report([], [], [], [], stats)
    lines = imp.render(empty, 1024)
    T("header source line carries depth and the tests figures",
      lines[1] == "# source: diff vs HEAD; hunks; depth 1; tests 3 files, 2 regions", repr(lines[1]))
    T("every empty section prints '  (none)'",
      all(_section_rows(lines, n) == ["  (none)"] for n in ("changed", "dependents", "guards", "confirm")), repr(lines[6:]))
    T("'(none)' also at budget 0", [l for l in imp.render(empty, 0)[6:]] ==
      ["changed", "  (none)", "dependents", "  (none)", "guards", "  (none)", "confirm", "  (none)"], repr(imp.render(empty, 0)[6:]))
    st = dict(stats, tests_configured=False, source="names given", mode="names only", depth=2)
    T("names given label, names only mode, no [tests] configured",
      imp.render(imp.Report([], [], [], [], st), 1024)[1] == "# source: names given; names only; depth 2; no [tests] configured",
      repr(imp.render(imp.Report([], [], [], [], st), 1024)[1]))
    st = dict(stats, source="files given", mode="whole files")
    T("files given label, whole files mode",
      imp.render(imp.Report([], [], [], [], st), 1024)[1] == "# source: files given; whole files; depth 1; tests 3 files, 2 regions")
    st = dict(stats, failed=3)
    T("failed count in the not mapped header line with --keep-going",
      imp.render(imp.Report([], [], [], [], st), 1024)[2] ==
      "# not mapped: untracked 0, excluded 0, not in file set 0, failed 3 with --keep-going",
      repr(imp.render(imp.Report([], [], [], [], st), 1024)[2]))
    T("no failed field when nothing failed", "failed" not in imp.render(empty, 1024)[2], repr(imp.render(empty, 1024)[2]))

    # the confirm rows are built from the number of dependent rows that were printed
    seen = []

    def confirm(n):
        seen.append(n)
        return ["  confirm row"]

    rows = ["  d%d.py  d1 1.000  refs f" % i for i in range(30)]
    out = imp.render(imp.Report(["  a.py  M  names f"], rows, [], confirm, stats), 120)
    shown = len(_section_rows(out, "dependents"))
    T("confirm rows see the shown dependent count", seen == [shown] and 0 < shown < 30, repr((seen, shown)))


def test_review_rows(imp):
    D = imp.Dependent
    fd = {"shared": frozenset({"a.py", "b.py"}), "one": frozenset({"a.py"})}
    names = [("n%d" % i, 1.0 - i / 100.0) for i in range(6)]
    T("dependent row caps refs at 4 names with (+k)",
      imp.dependent_row(D("x.py", 1, 2.5, tuple(names), (), False), fd) == "  x.py  d1 2.500  refs n0, n1, n2, n3 (+2)",
      imp.dependent_row(D("x.py", 1, 2.5, tuple(names), (), False), fd))
    T("dependent row marks shared names with * and lists refs then mentions",
      imp.dependent_row(D("x.py", 2, 0.5, (("shared", 1.0),), (("one", 0.5),), False), fd) ==
      "  x.py  d2 0.500  refs shared*; mentions one")
    T("dependent row caps mentions at 4 names with (+k)",
      imp.dependent_row(D("x.py", 1, 1.0, (), tuple(names[:5]), False), fd) == "  x.py  d1 1.000  mentions n0, n1, n2, n3 (+1)")
    T("path-only dependent says path",
      imp.dependent_row(D("x.py", 1, 0.25, (), (), True), fd) == "  x.py  d1 0.250  path")
    G = imp.Guard
    T("guard row caps names at 4 with (+k), most frequent first",
      imp.guard_row(G("t.py", None, tuple(("n%d" % i, i + 1) for i in range(6)), False)) ==
      "  t.py  n5 x6, n4 x5, n3 x4, n2 x3 (+2)", imp.guard_row(G("t.py", None, tuple(("n%d" % i, i + 1) for i in range(6)), False)))
    T("guard row for a test region and a path match",
      imp.guard_row(G("m.py", 12, (("f", 2),), True)) == "  m.py:12 (test region)  f x2 path")
    T("guard row matched by path only", imp.guard_row(G("t.py", None, (), True)) == "  t.py  path")


def test_review_walk_order(imp):
    import repomap as rm
    g = rm.Graph(["a.py", "aa_low.py", "mid.py", "zz_high.py"])
    g.add("aa_low.py", "a.py", 1.0, name="foo")
    g.add("mid.py", "a.py", 2.0, name="foo")
    g.add("zz_high.py", "a.py", 5.0, name="foo")
    ch = [imp.Change("a.py", "M", "prod", None, True, (), ())]
    items = [rr_item("a.py", "foo")]
    surface = imp.build_surface(ch, items, items, {}, {}, [])
    res = imp.walk(g, surface, 1, {}, "callee")
    order = [d.path for d in res.dependents]
    T("dependents of one hop are ordered by score, then path", order == ["zz_high.py", "mid.py", "aa_low.py"], repr(order))
    g.add("aa_low.py", "a.py", 4.0, name="foo")
    g.add("mid.py", "a.py", 3.0, name="foo")
    res2 = imp.walk(g, imp.build_surface(ch, items, items, {}, {}, []), 1, {}, "callee")
    T("equal scores fall back to path order",
      [d.path for d in res2.dependents] == ["aa_low.py", "mid.py", "zz_high.py"] and
      res2.dependents[0].score == res2.dependents[1].score, repr([(d.path, d.score) for d in res2.dependents]))
    # a budget that fits one row keeps the highest scored dependent
    rows = [imp.dependent_row(d, {}) for d in res.dependents]
    out = imp.render(imp.Report([], rows, [], [], {}), 20)
    T("a small budget keeps the highest scored dependent", any("zz_high.py" in l for l in out) and not any("aa_low.py" in l for l in out), repr(out[-6:]))


def rr_item(path, name):
    import repomap_rules as rr
    return rr.Item(path, name, "function", 1, 0, 1)


def test_noise_reduction(imp):
    import repomap as rm
    import repomap_rules as rr
    D = imp.Dependent
    fd = {"add": frozenset({"a.py", "b.py"})}
    # mixed row: names and a path edge show the path share; a names-only row does not
    T("mixed row shows the path share",
      imp.dependent_row(D("x.py", 1, 15.0, (), (("add", 1.0),), False, 14.0), fd) == "  x.py  d1 15.000  mentions add*; path 14.0",
      imp.dependent_row(D("x.py", 1, 15.0, (), (("add", 1.0),), False, 14.0), fd))
    T("mixed row with refs and mentions puts the path share last",
      imp.dependent_row(D("x.py", 1, 3.0, (("add", 1.0),), (("sub", 1.0),), False, 1.0), fd) == "  x.py  d1 3.000  refs add*; mentions sub; path 1.0")
    T("names-only row has no path share",
      imp.dependent_row(D("x.py", 1, 1.0, (), (("sub", 1.0),), False), fd) == "  x.py  d1 1.000  mentions sub")
    T("path-only row stays `path`", imp.dependent_row(D("x.py", 1, 0.25, (), (), True, 0.25), fd) == "  x.py  d1 0.250  path")
    g = rm.Graph(["a.py", "m.py", "p.py", "n.py"])
    g.add("m.py", "a.py", 1.0, name="add")
    g.add("m.py", "a.py", 0.5)
    g.add("p.py", "a.py", 0.25)
    g.add("n.py", "a.py", 2.0, name="add")
    ch = [imp.Change("a.py", "M", "prod", None, True, (), ())]
    items = [rr_item("a.py", "add")]
    res = imp.walk(g, imp.build_surface(ch, items, items, {}, {}, []), 1, {}, "callee")
    by = {d.path: d for d in res.dependents}
    T("walk records the path share of a mixed dependent",
      abs(by["m.py"].path_weight - 0.5) < 1e-9 and not by["m.py"].path_only, repr(by["m.py"]))
    T("walk records the path weight of a path-only dependent",
      abs(by["p.py"].path_weight - 0.25) < 1e-9 and by["p.py"].path_only, repr(by["p.py"]))
    T("walk gives a names-only dependent no path share", by["n.py"].path_weight == 0.0, repr(by["n.py"]))
    # column-0 attribution: a hunk inside a method touches the owner, not the method
    scan = mk_scan("a.py")
    def mk(name, line, col, start, end):
        return rr.Item("a.py", name, "function", line, start, end, col=col)
    owner = mk("Owner", 1, 0, 0, 200)
    method = mk("method", 5, 4, 60, 120)
    other = mk("other", 20, 0, 300, 400)
    items_now = [owner, method, other]
    Change = imp.Change
    def names_for(ch_list, now, base=None, idents=()):
        s = imp.build_surface(ch_list, now, base if base is not None else now, {"a.py": scan}, {"a.py": scan}, list(idents))
        return s, set(s.per_change["a.py"].names)
    s1, n1 = names_for([Change("a.py", "M", "prod", None, False, ((6, 6),), ((6, 6),))], items_now)
    T("hunk inside an indented method touches the column-0 owner only", n1 == {"Owner"}, repr(n1))
    s2, n2 = names_for([Change("a.py", "M", "prod", None, False, ((3, 7),), ())], items_now)
    T("a range over a method start does not touch the method", n2 == {"Owner"}, repr(n2))
    s3, n3 = names_for([Change("a.py", "M", "prod", None, False, (), ((6, 6),))], [owner, other], items_now)
    T("old side uses the column-0 owner of the base items", n3 == {"Owner"}, repr(n3))
    T("files_defining still counts the indented method", s1.files_defining.get("method") == frozenset({"a.py"}), repr(s1.files_defining))
    T("the method is not walked by the hunk", "method" not in s1.walked and ("a.py", "method") not in s1.pairs, repr((s1.walked, s1.pairs)))
    s4, _ = names_for([Change("a.py", "M", "prod", None, False, ((6, 6),), ((6, 6),))], items_now, idents=["method"])
    T("--ident <method> walks the nested name", ("a.py", "method") in s4.pairs and ("a.py", "Owner") in s4.pairs, repr(s4.pairs))
    # nested def inside a def (closure): the outer def owns the hunk
    outer = mk("outer", 1, 0, 0, 100)
    inner = mk("inner", 3, 4, 20, 60)
    s5, n5 = names_for([Change("a.py", "M", "prod", None, False, ((4, 4),), ((4, 4),))], [outer, inner])
    T("hunk in a nested def touches the outer def", n5 == {"outer"}, repr(n5))
    # the common-name rule counts indented definitions too
    many = [rr.Item("f%d.py" % i, "run", "function", 3, 0, 1, col=4) for i in range(rr.COMMON_NAME_FILES + 1)]
    s6, _ = names_for([Change("a.py", "M", "prod", None, False, (), ())], items_now + many, idents=["run"])
    T("the common-name rule counts indented definitions", "run" in s6.not_walked, repr((s6.walked, s6.not_walked)))
    # whole-file mode still names every Definition
    s7, n7 = names_for([Change("a.py", "M", "prod", None, True, (), ())], items_now)
    T("whole-file mode names indented definitions too", {"Owner", "method", "other"} <= n7, repr(n7))
    # attribution_starts drops indented Items
    T("attribution_starts keeps column-0 items only",
      [it.name for _s, it in rr.attribution_starts(scan, items_now)] == ["Owner", "other"])


def test_review_resolve(imp):
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n", "b.py": "def h():\n    return 2\n"})
        env = _clean_env(td)
        import repomap as rm
        cfg = rm.Config()
        fs = ["a.py", "b.py"]

        def err(fn):
            try:
                fn()
            except imp.ImpactError as e:
                return str(e)
            return None

        T("unusable --base message", err(lambda: imp.resolve_changes(repo, cfg, "nosuch", [], [], fs, repo, env=env)) ==
          "error: --base: not a commit: nosuch")
        T("--base with paths message", err(lambda: imp.resolve_changes(repo, cfg, "HEAD", ["a.py"], [], fs, repo, env=env)) ==
          "error: --base cannot be combined with paths")
        T("path outside the file set message", err(lambda: imp.resolve_changes(repo, cfg, None, ["zzz.py"], [], fs, repo, env=env)) ==
          "error: not in file set: zzz.py")
        cs = imp.resolve_changes(repo, cfg, None, ["a.py"], [], fs, repo, env=env)
        T("paths give the label 'files given'", cs.base_label == "files given", cs.base_label)
        cs = imp.resolve_changes(repo, cfg, None, ["a.py"], ["f"], fs, repo, env=env)
        T("paths with --ident give 'files and names given'", cs.base_label == "files and names given", cs.base_label)
        cs = imp.resolve_changes(repo, cfg, None, [], ["f"], fs, repo, env=env)
        T("--ident alone gives 'names given'", cs.base_label == "names given" and cs.changes == [], repr(cs))
        cs = imp.resolve_changes(repo, cfg, "HEAD", [], ["f"], fs, repo, env=env)
        T("--base with --ident gives 'diff vs HEAD and names given'", cs.base_label == "diff vs HEAD and names given", cs.base_label)

        _write(repo, "a.py", "def f():\n    return 2\n")
        _write(repo, "new1.py", "x = 1\n")
        _write(repo, "new2.py", "y = 2\n")
        cs = imp.resolve_changes(repo, cfg, None, [], [], fs, repo, env=env)
        T("default input lists untracked files", cs.untracked == ["new1.py", "new2.py"], repr(cs.untracked))
        cs = imp.resolve_changes(repo, cfg, "HEAD", [], [], fs, repo, env=env)
        T("--base lists untracked files", cs.untracked == ["new1.py", "new2.py"] and cs.base_label == "diff vs HEAD", repr(cs))
        cs = imp.resolve_changes(repo, cfg, "HEAD", [], ["f"], fs, repo, env=env)
        T("--base with --ident lists untracked files", cs.untracked == ["new1.py", "new2.py"], repr(cs.untracked))


def _run(repo, td, args):
    return subprocess.run([sys.executable, os.path.join(HERE, "repomap.py"), "impact", "--no-cache"] + args, cwd=repo,
                          capture_output=True, text=True, env=_clean_env(td))


def test_review_cli():
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, {
            "a.py": "def f():\n    return 1\n",
            "b.py": "from a import f\n\ndef caller():\n    return f()\n",
            "aa_notes.md": "f is documented here\n",
        })
        # clean tree: every section is empty
        r = _run(repo, td, [])
        lines = r.stdout.splitlines()
        T("clean tree exit 0 with (none) in all four sections", r.returncode == 0 and
          all(_section_rows(lines, n) == ["  (none)"] for n in ("changed", "dependents", "guards", "confirm")), repr((r.returncode, r.stdout[-300:])))
        hdr = [l for l in lines if l.startswith("# source:")]
        T("source line of the default input", hdr == ["# source: diff vs HEAD; hunks; depth 1; no [tests] configured"], repr(hdr))

        r = _run(repo, td, ["--ident", "f", "--depth", "2"])
        hdr = [l for l in r.stdout.splitlines() if l.startswith("# source:")]
        T("source line of --ident alone", hdr == ["# source: names given; names only; depth 2; no [tests] configured"], repr(hdr))
        r = _run(repo, td, ["a.py"])
        hdr = [l for l in r.stdout.splitlines() if l.startswith("# source:")]
        T("source line of explicit paths", hdr == ["# source: files given; whole files; depth 1; no [tests] configured"], repr(hdr))

        # the caller outranks the alphabetically earlier document
        _write(repo, "a.py", "def f():\n    return 2\n")
        r = _run(repo, td, ["--budget", "2048"])
        lines = r.stdout.splitlines()
        deps = _section_rows(lines, "dependents")
        T("the code caller is listed before an alphabetically earlier document", len(deps) >= 2 and deps[0].startswith("  b.py  d1 ") and
          deps[1].startswith("  aa_notes.md  d1 "), repr(deps))
        T("dependent rows have the documented forms",
          deps[0].endswith("refs f") and deps[1].endswith("mentions f") and "(path only)" not in r.stdout, repr(deps))
        conf = _section_rows(lines, "confirm")
        T("a confirm row is printed", len(conf) == 1 and conf[0].startswith("  "), repr(conf))
        if len(conf) == 1:
            q = subprocess.run(["sh", "-c", conf[0].strip()], cwd=repo, capture_output=True, text=True)
            T("the printed confirm line runs through a shell and finds the reference",
              q.returncode == 0 and '"callee": "f"' in q.stdout, repr((q.returncode, q.stdout[:200], q.stderr[:200])))

        # untracked files are listed with --base too
        _write(repo, "u1.py", "z = 1\n")
        _write(repo, "u2.py", "w = 1\n")
        r = _run(repo, td, ["--base", "HEAD"])
        lines = r.stdout.splitlines()
        T("--base header counts untracked files", "# not mapped: untracked 2, excluded 0, not in file set 0" in lines, repr([l for l in lines if l.startswith("# not mapped")]))
        T("--base lists untracked rows", "  u1.py  not mapped: untracked" in lines and "  u2.py  not mapped: untracked" in lines, repr(lines))

        # exact messages, exit 2
        cases = [
            (["--depth", "9"], "error: --depth expects an integer 1-3"),
            (["--depth", "x"], "error: --depth expects an integer 1-3"),
            (["--base", "nosuch"], "error: --base: not a commit: nosuch"),
            (["--base", "HEAD", "a.py"], "error: --base cannot be combined with paths"),
            (["nosuch.py"], "error: not in file set: nosuch.py"),
            (["--seed", "a.py"], "error: --seed has no effect with impact; pass the files as arguments"),
            (["--include-tests"], "error: --include-tests has no effect with impact (tests are always scanned as guards)"),
        ]
        for args, msg in cases:
            r = _run(repo, td, args)
            T("%s -> exit 2 '%s'" % (" ".join(args), msg), r.returncode == 2 and r.stderr.splitlines()[:1] == [msg], repr((r.returncode, r.stderr[:200])))

    # configured tests give the tests figures; a guard row and a (+k) free guard
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n", "t_test.py": "from a import f\n\ndef test_f():\n    return f()\n"},
                                extra_config='\n[tests]\nfiles = ["*_test.py"]\n')
        _write(repo, "a.py", "def f():\n    return 2\n")
        r = _run(repo, td, [])
        lines = r.stdout.splitlines()
        hdr = [l for l in lines if l.startswith("# source:")]
        T("source line with a configured [tests]", hdr == ["# source: diff vs HEAD; hunks; depth 1; tests 1 files, 0 regions"], repr(hdr))
        T("the test file is a guard", _section_rows(lines, "guards") == ["  t_test.py  f x2"], repr(_section_rows(lines, "guards")))
        T("empty dependents section prints (none)", _section_rows(lines, "dependents") == ["  (none)"], repr(_section_rows(lines, "dependents")))

    # a stub lasp that fails every scan; --keep-going skips them and counts them in the header
    with tempfile.TemporaryDirectory() as td:
        stub = os.path.join(td, "stublasp")
        with open(stub, "w") as f:
            f.write("#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'lasp 0.0.0'; exit 0; fi\necho boom >&2\nexit 1\n")
        os.chmod(stub, 0o755)
        repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n", "b.py": "def h():\n    return 2\n"}, lasp=stub)
        _write(repo, "a.py", "def f():\n    return 2\n")
        r = _run(repo, td, ["--keep-going"])
        warned = [l for l in r.stderr.splitlines() if l.startswith("warning: skipped")]
        hdr = [l for l in r.stdout.splitlines() if l.startswith("# not mapped:")]
        T("stub lasp with --keep-going: the header counts the failed files",
          r.returncode == 0 and len(warned) >= 1 and hdr == ["# not mapped: untracked 0, excluded 0, not in file set 0, failed %d with --keep-going" % len(warned)],
          repr((r.returncode, len(warned), hdr)))

    # many changed files: the stderr note
    with tempfile.TemporaryDirectory() as td:
        files = {"m%02d.py" % i: "def f%02d():\n    return 1\n" % i for i in range(21)}
        repo, g = _scratch_repo(td, files)
        for i in range(21):
            _write(repo, "m%02d.py" % i, "def f%02d():\n    return 2\n" % i)
        r = _run(repo, td, [])
        T("many changed files note", "note: impact: 21 changed files: 21 diff calls and 21 base scans" in r.stderr.splitlines(), repr(r.stderr[-300:]))


def _impact_run(repo, td, args, extra=None, use_cache=True):
    """A subprocess run of `impact` through the isolation wrapper; `use_cache` False adds --no-cache."""
    env = _clean_env(td)
    env.update(extra or {})
    cmd = [sys.executable, os.path.join(HERE, "repomap.py"), "impact"] + ([] if use_cache else ["--no-cache"]) + args
    return subprocess.run(cmd, cwd=repo, capture_output=True, text=True, env=env)


def _inproc_world(repo):
    """Config, grammar set, production scans and items of a scratch repository, built in process."""
    import repomap as rm
    import repomap_rules as rr
    cfg = rm.load_config(os.path.join(repo, ".repomap.toml"))
    gset = rm.load_grammar_set(repo, cfg)
    files, _drops = rm.list_files(repo, cfg, True)
    env = rm.ScanEnv(LASP_BIN, repo, gset, cfg, True)
    scans, failed = rm.scan_fileset(env, [f for f in files if not rr.is_test_file(f, cfg)], 1, False)
    return cfg, gset, scans, rm.build_items(scans, gset, cfg), failed


def _edge_set(graph):
    return {(e["src"], e["dst"], e["weight"]) for e in graph.edges}


def test_review_graph_p1(imp):
    """the graph `impact` walks is the map's graph, plus only the pseudo-Item edges of removed names."""
    import repomap as rm
    import repomap_rules as rr
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, {
            "a.py": "def f():\n    return 1\n",
            "c.py": "from a import f\n\ndef h():\n    return f()\n",
            "b.py": "def caller():\n    return gone()\n",
        })
        cfg, gset, scans, items, failed = _inproc_world(repo)
        T("the fixture scans without failures", failed == 0 and {"a.py", "b.py", "c.py"} <= {s.path for s in scans}, repr((failed, [s.path for s in scans])))
        plain = _edge_set(rm.build_graph(scans, items, cfg, set()))
        scans_now = {s.path: s for s in scans}
        empty = imp.build_surface([], items, [], scans_now, {}, [])
        T("an empty surface gives the map's graph",
          _edge_set(rm._impact_graph(scans, items, empty, cfg)) == plain and plain, repr(plain))
        with_ident = imp.build_surface([], items, [], scans_now, {}, ["f"])
        T("a surface with --ident gives the map's graph (no ident weighting)",
          _edge_set(rm._impact_graph(scans, items, with_ident, cfg)) == plain)
        base_items = list(items) + [rr.Item("a.py", "gone", "function", 1, 0, 1)]
        removed = imp.build_surface([imp.Change("a.py", "M", "prod", None, True, (), ())], items, base_items, scans_now, {}, [])
        T("the removed name is a pseudo-Item of the surface",
          [(p.path, p.name) for p in removed.pseudo_items] == [("a.py", "gone")], repr(removed.pseudo_items))
        gr = rm._impact_graph(scans, items, removed, cfg)
        added = _edge_set(gr) - plain
        T("with a removed name the only additions are the pseudo-Item edges",
          plain <= _edge_set(gr) and {(s, d) for s, d, _w in added} == {("b.py", "a.py")} and
          [s for s, _w in gr.name_in_edges("a.py", "gone")] == ["b.py"], repr((added, gr.name_in_edges("a.py", "gone"))))
        deleted = imp.build_surface([imp.Change("a.py", "D", "prod", None, True, (), ())], items, base_items, scans_now, {}, [])
        T("a deleted path stays a node of the graph", "a.py" in rm._impact_graph([s for s in scans if s.path != "a.py"], [i for i in items if i.path != "a.py"], deleted, cfg).nodes)


def test_review_finish():
    """The cache's finish runs exactly once: on success, and when the first or the second scan raises."""
    import contextlib
    import repomap as rm

    class CountingCache(rm.cache.NullCache):
        def __init__(self):
            super().__init__()
            self.finishes = 0

        def finish(self):
            self.finishes += 1

    opts = {"jobs": 1, "keep_going": False, "ident": [], "paths": [], "base": None, "depth": 1, "whole_file": False, "budget": 1024}
    saved = {k: os.environ.get(k) for k in ("GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM")}
    os.environ["GIT_CONFIG_GLOBAL"] = "/dev/null"
    os.environ["GIT_CONFIG_SYSTEM"] = "/dev/null"
    real_scan = rm.scan_fileset
    try:
        with tempfile.TemporaryDirectory() as td:
            repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n", "b.py": "from a import f\n\ndef h():\n    return f()\n"})
            _write(repo, "a.py", "def f():\n    return 2\n")
            cfg, gset, _scans, _items, _failed = _inproc_world(repo)

            def run(fail_on):
                counting = CountingCache()
                senv = rm.ScanEnv(LASP_BIN, repo, gset, cfg, True, counting)
                calls = []

                def scan(*a, **k):
                    calls.append(1)
                    if len(calls) == fail_on:
                        rm.die("error: injected scan failure")
                    return real_scan(*a, **k)

                rm.scan_fileset = scan
                out = io.StringIO()
                code = None
                try:
                    with contextlib.redirect_stdout(out):
                        code = rm._run_impact(senv, dict(opts), repo, "prov-line", out)
                except SystemExit as e:
                    code = e.code
                finally:
                    rm.scan_fileset = real_scan
                return code, counting.finishes, len(calls), out.getvalue()

            code, fin, calls, out = run(0)
            T("finish runs once on success after two scans", code == 0 and fin == 1 and calls == 2, repr((code, fin, calls)))
            T("the Provenance_Line is printed first", out.splitlines()[:1] == ["prov-line"], repr(out[:80]))
            code, fin, calls, _ = run(1)
            T("finish runs once when the first scan raises", code == 2 and fin == 1 and calls == 1, repr((code, fin, calls)))
            code, fin, calls, _ = run(2)
            T("finish runs once when the base scan raises", code == 2 and fin == 1 and calls == 2, repr((code, fin, calls)))
    finally:
        rm.scan_fileset = real_scan
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v


def test_review_determinism():
    """byte-identical output across jobs, hash seeds, repeats, and cold, warm and uncached runs; index untouched."""
    with tempfile.TemporaryDirectory() as td:
        files = {"m%d.py" % i: "def f%d():\n    return 1\n" % i for i in range(5)}
        files["use.py"] = "from m0 import f0\n\ndef u():\n    return f0() + f1() + f2() + f3() + f4()\n"
        files["use2.py"] = "def u2():\n    return f0() + f3()\n"
        repo, g = _scratch_repo(td, files)
        for i in (0, 1, 3):
            _write(repo, "m%d.py" % i, "def f%d():\n    return 2\n" % i)
        index = os.path.join(repo, ".git", "index")
        status_before = g("status", "--porcelain").stdout  # refreshes the index's stat data once, before the bytes are read
        with open(index, "rb") as f:
            index_before = f.read()
        args = ["--depth", "2", "--budget", "2048"]
        base = _impact_run(repo, td, args, use_cache=False)
        T("the reference run succeeds with dependents", base.returncode == 0 and "use.py" in base.stdout, repr((base.returncode, base.stderr[:200])))
        variants = {
            "twice": _impact_run(repo, td, args, use_cache=False),
            "--jobs 1": _impact_run(repo, td, args + ["--jobs", "1"], use_cache=False),
            "--jobs 8": _impact_run(repo, td, args + ["--jobs", "8"], use_cache=False),
            "PYTHONHASHSEED=0": _impact_run(repo, td, args, {"PYTHONHASHSEED": "0"}, use_cache=False),
            "PYTHONHASHSEED=1": _impact_run(repo, td, args, {"PYTHONHASHSEED": "1"}, use_cache=False),
            "cold cache": _impact_run(repo, td, args),
            "warm cache": _impact_run(repo, td, args),
        }
        for name, r in variants.items():
            T("%s is byte-identical to the reference run" % name, r.returncode == 0 and r.stdout == base.stdout,
              repr((r.returncode, r.stderr[:120])))
        with open(index, "rb") as f:
            index_after = f.read()
        T(".git/index bytes and git status are unchanged by impact runs",
          index_before == index_after and status_before == g("status", "--porcelain").stdout and status_before != "")


def test_review_isolation_and_failures():
    """The test wrapper keeps every tool run away from the default cache; a failing LASP is fatal without --keep-going."""
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n"})
        _write(repo, "a.py", "def f():\n    return 2\n")
        home = os.path.join(td, "home")
        xdg = os.path.join(td, "xdg")
        os.makedirs(home)
        os.makedirs(xdg)
        r = _impact_run(repo, td, [], {"HOME": home, "XDG_CACHE_HOME": xdg})
        cache_dir = os.path.join(td, "cache")
        T("a cached run through the wrapper leaves HOME and XDG_CACHE_HOME empty and fills the temporary cache",
          r.returncode == 0 and os.listdir(home) == [] and os.listdir(xdg) == [] and os.path.isdir(cache_dir) and os.listdir(cache_dir) != [],
          repr((r.returncode, os.listdir(home), os.listdir(xdg), r.stderr[:200])))

    with tempfile.TemporaryDirectory() as td:
        stub = os.path.join(td, "stublasp")
        with open(stub, "w") as f:
            f.write("#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'lasp 0.0.0'; exit 0; fi\necho boom >&2\nexit 1\n")
        os.chmod(stub, 0o755)
        repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n"}, lasp=stub)
        _write(repo, "a.py", "def f():\n    return 2\n")
        r = _impact_run(repo, td, [], use_cache=False)
        T("a failing scan without --keep-going exits 2 and prints no report",
          r.returncode == 2 and r.stderr.startswith("error: ") and "# impact:" not in r.stdout, repr((r.returncode, r.stderr[:160], r.stdout[:80])))


def test_review_base_scan_under_tests_dir():
    """The base scan classifies a file by its repository path: a temporary directory named `tests` does not make it a test file."""
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, {"a.py": "def f():\n    return 1\n\ntests_begin {\n    def h():\n        return 2\n    x = 3\n}\n"})
        _write(repo, "rg.toml", '[language]\nname = "t"\nextensions = [".py"]\n[[patterns]]\ntype = "test_block"\n'
                                'sequence = ["tests_begin", "{"]\nposition = "start"\n[[patterns.extent]]\nfield = "body_end"\n'
                                'open = "{"\nclose = "}"\n')
        with open(os.path.join(repo, ".repomap.toml"), "a") as f:
            f.write('\n[tests]\nfiles = ["*/tests/*"]\nregions_grammar = "rg.toml"\n')
        g("add", ".")
        g("commit", "-m", "regions")
        # delete the last line of the region: the old line lies inside the base region, the new side is empty
        _write(repo, "a.py", "def f():\n    return 1\n\ntests_begin {\n    def h():\n        return 2\n}\n")
        tmp = os.path.join(td, "tests")
        os.makedirs(tmp)
        r = _impact_run(repo, td, [], {"TMPDIR": tmp}, use_cache=False)
        lines = r.stdout.splitlines()
        T("a base scan under a temporary directory named tests keeps the base regions",
          r.returncode == 0 and "  a.py  M  test region only" in lines, repr((r.returncode, _section_rows(lines, "changed"), r.stderr[:200])))
        r = _impact_run(repo, td, [], use_cache=False)
        T("the same change without the temporary tests directory gives the same report",
          r.returncode == 0 and "  a.py  M  test region only" in r.stdout.splitlines(), repr((r.returncode, r.stdout[-300:])))


def test_review_test_definitions_do_not_count():
    """Definitions in test files are not production Definitions: they do not divide weight, mark `*` or make a name walkable."""
    cfg_tests = '\n[tests]\nfiles = ["*_test.py"]\n'
    prod = {"a.py": "def f():\n    return 1\n", "b.py": "from a import f\n\ndef caller():\n    return f()\n"}
    with tempfile.TemporaryDirectory() as td:
        repo, g = _scratch_repo(td, prod, extra_config=cfg_tests)
        _write(repo, "a.py", "def f():\n    return 2\n")
        plain = _section_rows(_impact_run(repo, td, ["--budget", "2048"], use_cache=False).stdout.splitlines(), "dependents")
    with tempfile.TemporaryDirectory() as td:
        files = dict(prod)
        files["t1_test.py"] = "def f():\n    return 3\n\ndef helper():\n    return 4\n"
        files["t2_test.py"] = "def f():\n    return 5\n"
        repo, g = _scratch_repo(td, files, extra_config=cfg_tests)
        _write(repo, "a.py", "def f():\n    return 2\n")
        r = _impact_run(repo, td, ["--budget", "2048"], use_cache=False)
        deps = _section_rows(r.stdout.splitlines(), "dependents")
        T("a name also defined in two test files is walked, undivided and unmarked",
          r.returncode == 0 and deps == plain and len(deps) == 1 and "*" not in deps[0], repr((deps, plain)))
        r = _impact_run(repo, td, ["--ident", "helper"], use_cache=False)
        T("--ident of a name defined only in a test helper gives the note and no dependents",
          r.returncode == 0 and "note: no definition named helper in production files" in r.stderr.splitlines(), repr((r.returncode, r.stderr[:200])))


def test_change_details(imp):
    """Names added, removed and modified per change, in production code, test files and test regions."""
    if imp is None:
        T("change_details", False, "no module")
        return
    import repomap_rules as rr

    def item(path, name, line):
        return rr.Item(path, name, "function", line, line * 10, line * 10 + 5)
    tokens = [{"type": "identifier", "text": "x", "start": n * 10, "end": n * 10 + 1, "line": n} for n in range(1, 71)]
    scan = mk_scan("a.py", tokens=tokens, test_regions=[(400, 600, 40)])
    plain = mk_scan("a_test.py", tokens=tokens)
    prod_now = [item("a.py", "f", 1), item("a.py", "g", 20), item("a_test.py", "unused", 1)]
    prod_base = [item("a.py", "f", 1), item("a.py", "g", 20), item("a.py", "h", 30)]
    tests_now = [item("a.py", "t1", 41), item("a.py", "t2", 50), item("a_test.py", "helper", 1), item("a_test.py", "extra", 20),
                 item("b_test.py", "fresh", 1)]
    tests_base = [item("a.py", "t0", 41), item("a.py", "t2", 50), item("a_test.py", "helper", 1), item("a_test.py", "oldhelper", 20)]
    Change = imp.Change
    changes = [
        Change("a.py", "M", "prod", None, False, ((2, 2), (41, 41), (51, 51)), ((2, 2), (31, 31), (41, 41))),
        Change("a_test.py", "M", "test", None, False, ((2, 2), (20, 20)), ((2, 2), (20, 20))),
        Change("b_test.py", "A", "test", None, True, (), ()),
        Change("c.py", "D", "prod", None, True, (), ()),
        Change("d.md", "M", "unmapped", "not in file set", False, (), ()),
    ]
    prod_base = prod_base + [item("c.py", "gone", 1)]
    scans_now = {"a.py": scan, "a_test.py": plain}
    scans_base = {"a.py": scan, "a_test.py": plain}
    surface = imp.build_surface(changes, prod_now, prod_base, scans_now, scans_base, [])
    details = imp.change_details(changes, surface, prod_now, prod_base, tests_now, tests_base, scans_now, scans_base)
    by = {d.path: d for d in details}
    T("details skip unmapped", sorted(by) == ["a.py", "a_test.py", "b_test.py", "c.py"], repr(sorted(by)))
    a = by["a.py"]
    T("details prod names", a.names == imp.NameDelta((), ("h",), ("f",)), repr(a.names))
    T("details test-region names", a.tests == imp.NameDelta(("t1",), ("t0",), ("t2",)), repr(a.tests))
    spans = {(s.name, s.side): (s.start, s.end) for s in a.spans}
    T("details prod span ends at the next definition", spans[("f", "new")] == (1, 19) and spans[("f", "old")] == (1, 19), repr(spans))
    T("details last prod span ends before the test region", spans[("h", "old")] == (30, 39), repr(spans))
    T("details removed test name has an old span", ("t0", "old") in spans and ("g", "new") not in spans, repr(spans))
    T("details region span stays in the region", spans[("t1", "new")] == (41, 49) and spans[("t2", "new")] == (50, 59), repr(spans))
    t = by["a_test.py"]
    T("details test file names", t.names == imp.EMPTY_DELTA and t.tests == imp.NameDelta(("extra",), ("oldhelper",), ("helper",)), repr(t))
    T("details added test file", by["b_test.py"].tests == imp.NameDelta(("fresh",), (), ()), repr(by["b_test.py"]))
    T("details deleted prod file", by["c.py"].names == imp.NameDelta((), ("gone",), ()), repr(by["c.py"]))
    T("details test kind has no prod names", by["a_test.py"].names == imp.EMPTY_DELTA)
    T("details empty when no hunks match", imp.change_details([Change("e.py", "M", "test", None, False, (), ())], surface, [], [], [], [], {}, {})[0].tests == imp.EMPTY_DELTA)
    calls_now = mk_scan("a.py", events=[{"callee": "deepEql", "line": 2}, {"callee": "deepEql", "line": 3},
                                        {"callee": "keep", "line": 2}, {"callee": "far", "line": 30},
                                        {"callee": "deepEql", "line": 2, "partial": True}])
    calls_old = mk_scan("a.py", events=[{"callee": "partsEqual", "line": 2}, {"callee": "keep", "line": 2}])
    rch = Change("a.py", "M", "prod", None, False, ((2, 3),), ((2, 2),))
    T("ref_delta gained then lost, unchanged and out-of-hunk refs skipped",
      imp.ref_delta(rch, calls_now, calls_old, "callee") == (("deepEql", 2), ("partsEqual", -1)), repr(imp.ref_delta(rch, calls_now, calls_old, "callee")))
    T("ref_delta whole file is empty", imp.ref_delta(Change("a.py", "A", "prod", None, True, (), ()), calls_now, None, "callee") == ())
    T("ref_delta without a reference field", imp.ref_delta(rch, calls_now, calls_old, None) == ())
    T("details carry refs", imp.change_details([rch], surface, [], [], [], [], {"a.py": calls_now}, {"a.py": calls_old}, "callee")[0].refs
      == (("deepEql", 2), ("partsEqual", -1)))
    T("clip to regions", imp._clip_to_regions(35, 45, [(40, 59, 40)]) == [(40, 45)] and imp._clip_to_regions(1, 10, [(40, 59, 40)]) == [])
    T("tests_suffix", imp.tests_suffix(a.tests) == "names t0, t1, t2  removed t0" and imp.tests_suffix(imp.EMPTY_DELTA) == ""
      and imp.tests_suffix(a.tests, "test ").startswith("test names t0"), imp.tests_suffix(a.tests))
def test_test_items():
    """collect_items `within`: production definitions outside regions, region definitions and named blocks inside."""
    import repomap as rm
    cfg = rm.Config()
    events = [{"type": "function", "start": 0, "end": 5, "line": 1, "col": 0, "name": "prod"},
              {"type": "function", "start": 60, "end": 65, "line": 6, "col": 0, "name": "inner"}]
    blocks = [{"type": "test_block", "start": 50, "end": 58, "line": 5, "col": 0, "name": "\"a test\""},
              {"type": "test_block_anon", "start": 80, "end": 84, "line": 8, "col": 0}]
    scan = mk_scan("a.zig", events=events, test_regions=[(50, 90, 5)])
    scan.test_events = blocks
    names = lambda within: [it.name for it in rm.collect_items([scan], [], cfg, within)]
    T("items outside regions", names("outside") == ["prod"], repr(names("outside")))
    T("items inside regions, quotes dropped, anonymous block skipped", sorted(names("inside")) == ["a test", "inner"], repr(names("inside")))
    T("items of a test file: all", sorted(names("all")) == ["a test", "inner", "prod"], repr(names("all")))
    T("region name from an identifier", rm._region_name({"name": "plain"}, ["name"]) == "plain" and rm._region_name({}, ["name"]) is None)
def main():
    imp = test_imports_and_shapes()
    test_change_details(imp)
    test_test_items()
    test_parse_hunk_header(imp)
    test_render_and_budget(imp)
    test_confirm_commands(imp)
    test_walk(imp)
    test_find_guards(imp)
    test_resolve_changes_basic(imp)
    test_build_surface_basic(imp)
    test_write_base_blobs_and_describe(imp)
    test_attribution_starts()
    test_review_render(imp)
    test_review_rows(imp)
    test_review_walk_order(imp)
    test_noise_reduction(imp)
    test_review_resolve(imp)
    test_review_cli()
    test_review_graph_p1(imp)
    test_review_finish()
    test_review_determinism()
    test_review_isolation_and_failures()
    test_review_base_scan_under_tests_dir()
    test_review_test_definitions_do_not_count()
    print("%d passed, %d failed" % (pass_count, fail_count))
    return 1 if fail_count else 0


if __name__ == "__main__":
    raise SystemExit(main())
