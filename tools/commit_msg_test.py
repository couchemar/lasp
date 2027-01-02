#!/usr/bin/env python3
"""Tests for tools/commit_msg.py and tools/commit_msg_facts.py (no model, no lasp): a stub generator replaces MLX
and a stub parser replaces lasp."""
import contextlib
import io
import os
import subprocess
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import commit_msg as cm  # noqa: E402
import commit_msg_facts as fm  # noqa: E402
pass_count = 0
fail_count = 0
def T(name, ok, detail=""):
    global pass_count, fail_count
    if ok:
        pass_count += 1
    else:
        fail_count += 1
        print("FAIL: %s %s" % (name, detail))
NAMES0 = {k: [] for k in fm.NAME_KEYS}
def F(path, status="M", added=1, removed=1, kind=None, names=None, spans=()):
    """A per-file fact record."""
    n = dict(NAMES0)
    n.update(names or {})
    is_test = path.endswith("_test.zig") or path.startswith("tests/")
    return {"status": status, "path": path, "old_path": None, "added": added, "removed": removed,
            "kind": kind or fm.file_kind(path, "test" if is_test else "prod"), "names": n, "spans": list(spans)}
def refactor_files():
    return [
        F("src/alloy_replay_test.zig", added=5, removed=62, names={"removed": ["partsEqual", "nodesEqual"], "modified": ["replay"]}),
        F("src/grammar/loader_test.zig", added=6, removed=50, names={"removed": ["partsListEqualTp"]}),
        F("src/grammar/token_parts_test.zig", added=7, removed=65, names={"removed": ["partsEqualTp"]}),
    ]
def refactor_facts(entries=()):
    return fm.build_facts(refactor_files(), list(entries))
ARGS = cm.make_parser().parse_args([])
HISTORY_PLAIN = ["Remove dead helper", "Add widget"]
HISTORY_PREFIXED = ["fix: address review findings", "feat: add widget", "Remove dead helper"]
HISTORY_SCOPED = ["fix(test): a", "feat(tools): b", "refactor(grammar): c"]
def make_ctx(history=HISTORY_PREFIXED, facts=None, diff="", impact="", examples=(("Changed files:\n  M src/x.zig", "tidy x"),)):
    facts = dict(facts or refactor_facts())
    facts["related"] = impact
    return cm.assemble(facts, diff, list(examples), history, ARGS)
CTX_DIFF = ("diff --git a/src/alloy_replay_test.zig b/src/alloy_replay_test.zig\n--- a/src/alloy_replay_test.zig\n"
            "+++ b/src/alloy_replay_test.zig\n@@ -1,3 +1,3 @@ fn replay\n-fn partsEqual() void {}\n+const t = types.deepEql;\n")
CTX = make_ctx(diff=CTX_DIFF,
               impact="Code that uses the changed names:\n  src/x.zig  d1 1.000  refs partsEqual")
def run_main(argv, outputs, ctx=CTX):
    """Run main with a stub generator returning outputs in turn; return (code, stdout, stderr, requests)."""
    reqs = []
    it = iter(outputs)
    def gen(req, args):
        reqs.append(req)
        return next(it)
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        try:
            code = cm.main(argv, generate=gen, gather_fn=lambda a, c: ctx)
        except SystemExit as e:
            code = e.code
    return code, out.getvalue(), err.getvalue(), reqs
def test_name_status_and_numstat():
    ns = fm.parse_name_status("M\ta/b.zig\nA\tc.md\nD\td.py\nR100\told.py\tnew.py\n\n")
    T("name-status", ns == [("M", "a/b.zig", None), ("A", "c.md", None), ("D", "d.py", None), ("R", "new.py", "old.py")], str(ns))
    c = fm.parse_numstat("5\t62\tsrc/a.zig\n-\t-\timg.png\n1\t2\tsrc/{x => y}/b.zig\n")
    T("numstat", c["src/a.zig"] == (5, 62) and c["img.png"] == (0, 0) and c["src/y/b.zig"] == (1, 2), str(c))
CHANGELOG_OLD = "# Changelog\n## [Unreleased]\n### Added\n- old one\n\n## [0.1.0]\n### Added\n- released\n"
CHANGELOG_NEW = ("# Changelog\n## [Unreleased]\n### Added\n- old one\n- new `a.zig` feature\n  continues here\n"
                 "### Fixed\n- fixed b\n\n## [0.1.0]\n### Added\n- released\n- released too\n")
def test_changelog():
    T("entries", fm.unreleased_entries(CHANGELOG_OLD) == [("Added", "old one")])
    added = fm.added_entries(CHANGELOG_OLD, CHANGELOG_NEW)
    T("added entries with sections, joined, released ignored",
      added == [("Added", "new `a.zig` feature continues here"), ("Fixed", "fixed b")], str(added))
    T("no old file", len(fm.added_entries("", CHANGELOG_NEW)) == 3)
def test_type_rules():
    doc = [F("README.md"), F("docs/tools.md")]
    T("docs only", fm.derive_type(doc, [])[0] == "docs")
    T("docs only wins over a CHANGELOG entry file set", fm.derive_type(doc + [F("CHANGELOG.md")], [("Added", "x")])[0] == "docs")
    code = [F("src/a.zig", added=10, removed=2)]
    T("Added feat", fm.derive_type(code, [("Added", "x")])[0] == "feat")
    T("Fixed fix", fm.derive_type(code, [("Fixed", "x")])[0] == "fix")
    T("Security fix", fm.derive_type(code, [("Security", "x")])[0] == "fix")
    T("Changed refactor", fm.derive_type(code, [("Changed", "x")])[0] == "refactor")
    T("Removed refactor", fm.derive_type(code, [("Removed", "x")])[0] == "refactor")
    T("Added beats Fixed", fm.derive_type(code, [("Fixed", "x"), ("Added", "y")])[0] == "feat")
    T("rule names the section", "Fixed" in fm.derive_type(code, [("Fixed", "x")])[1])
    T("entry beats test-only", fm.derive_type(refactor_files(), [("Fixed", "x")])[0] == "fix")
    T("test-only removal is refactor", fm.derive_type(refactor_files(), [])[0] == "refactor")
    new_tests = [F("src/a_test.zig", added=30, removed=0, names={"tests_added": ['"one"', '"two"'], "added": ["helper"]})]
    T("new tests only is test", fm.derive_type(new_tests, [])[0] == "test")
    T("test-only net removal without names is refactor",
      fm.derive_type([F("src/a_test.zig", added=2, removed=20)], [])[0] == "refactor")
    T("tests edited in place is test", fm.derive_type([F("src/a_test.zig", added=5, removed=5)], [])[0] == "test")
    T("tests and docs without entry", fm.derive_type([F("src/a_test.zig", added=9, removed=1), F("docs/t.md")], [])[0] == "test")
    T("new code file, no entry: feat", fm.derive_type([F("src/n.zig", status="A", added=9, removed=0)], [])[0] == "feat")
    T("added definitions, none removed: feat", fm.derive_type([F("src/n.zig", names={"added": ["f"]})], [])[0] == "feat")
    T("code edit without entry: refactor", fm.derive_type([F("src/n.zig", names={"modified": ["f"]})], [])[0] == "refactor")
    T("removal in code: refactor", fm.derive_type([F("src/n.zig", names={"removed": ["f"], "added": ["g"]})], [])[0] == "refactor")
    T("no files", fm.derive_type([], [])[0] == "refactor")
def test_scope_rule():
    T("tests only scope", fm.derive_scope(refactor_files()) == "test")
    T("one directory below src", fm.derive_scope([F("src/grammar/a.zig"), F("src/grammar/b.zig"), F("src/grammar/a_test.zig")]) == "grammar")
    T("tools dir", fm.derive_scope([F("tools/a.py"), F("tools/b.sh")]) == "tools")
    T("two directories: none", fm.derive_scope([F("src/grammar/a.zig"), F("src/cli/b.zig")]) is None)
    T("file directly in src: none", fm.derive_scope([F("src/main.zig")]) is None)
    T("root file: none", fm.derive_scope([F("build.zig")]) is None)
    T("docs only: none", fm.derive_scope([F("README.md")]) is None)
    T("code beats tests", fm.derive_scope([F("src/cli/a.zig"), F("src/cli/a_test.zig")]) == "cli")
    for files in (refactor_files(), [F("src/a/b/c.zig")], [F("tools/x.py")]):
        s = fm.derive_scope(files)
        T("scope is a word, not a path", s is None or "/" not in s and "." not in s, str(s))
def test_history_style():
    T("plain history", fm.history_style(HISTORY_PLAIN) == (False, False))
    T("prefixed in window", fm.history_style(HISTORY_PREFIXED) == (True, False))
    T("scoped history", fm.history_style(HISTORY_SCOPED) == (True, True))
    mixed = ["fix: a", "feat(tools): b", "fix: c", "test: d", "Plain"]
    T("one scoped of four prefixed: scope off", fm.history_style(mixed) == (True, False))
    old_prefix = ["Plain"] * 5 + ["feat: old"]
    T("prefix only beyond the window: plain", fm.history_style(old_prefix)[0] is False)
    T("unknown type word is not a prefix", fm.history_style(["tools: test_times report"])[0] is False)
    T("empty history", fm.history_style([]) == (False, False))
def test_impact_names():
    import repomap_impact as imp
    d = imp.Detail("a.zig", "M", "prod", imp.NameDelta(("n1",), ("r1",), ("m1",)), imp.NameDelta(("t1",), (), ("t2",)), ())
    n = fm.impact_names(d)
    T("impact names map", n == {"added": ["n1"], "removed": ["r1"], "modified": ["m1"], "tests_added": ["t1"],
                                "tests_removed": [], "tests_modified": ["t2"]}, str(n))
    T("no detail, no names", fm.impact_names(None) == NAMES0)
    res = imp.ImpactResult([], [], imp.Surface(frozenset(), frozenset(), frozenset(), [], {"n1": frozenset(["a.zig"])},
                                               frozenset(), frozenset(), {}, []),
                           [imp.Dependent("b.zig", 1, 1.0, (("n1", 1.0),), (), False, 0.0)],
                           [imp.Guard("a_test.zig", None, (("n1", 2),), False)], [], {}, [], "", {}, "callee")
    rel = fm.related_block(res)
    T("related dependents", "Code that uses the changed names:\n  b.zig  d1 1.000  refs n1" in rel, rel)
    T("related guards", "Tests that mention the changed names or files:\n  a_test.zig  n1 x2" in rel, rel)
    T("related none", fm.related_block(imp.ImpactResult([], [], res.surface, [], [], [], {}, [], "", {}, "callee")) == "")
HUNK = "@@ -10,3 +10,4 @@ ctx\n context\n-old line\n+new line\n+second\n context2"
def test_hunk_names():
    import repomap_impact as imp
    T("changed lines", fm.changed_lines(HUNK) == ([11, 12], [11]), str(fm.changed_lines(HUNK)))
    T("bad header", fm.changed_lines("@@ nope\n+x") == ([], []))
    spans = [imp.Span("f", "new", 1, 11), imp.Span("g", "new", 12, 40), imp.Span("gone", "old", 11, 20), imp.Span("far", "new", 50, 60)]
    T("hunk names by side", fm.hunk_names(HUNK, spans) == ["f", "g", "gone"], str(fm.hunk_names(HUNK, spans)))
    ctx_only = "@@ -1,2 +1,2 @@\n ctx\n+x"
    T("context lines do not count", fm.hunk_names(ctx_only, [imp.Span("a", "new", 1, 1)]) == [])
    T("no spans", fm.hunk_names(HUNK, []) == [])
    T("rank none", fm._hunk_rank([]) == 0 and fm._hunk_rank(["a"], False) == 2 and fm._hunk_rank(list("abcdefgh"), False) == 6)
    T("rank: a hunk that adds lines beats one that only removes", fm._hunk_rank(["a"], True) > fm._hunk_rank(list("abcdefgh"), False))
    T("annotate", fm._annotate(HUNK, ["f", "g"]).split("\n")[0] == "@@ -10,3 +10,4 @@ ctx  [edits: f, g]")
    T("annotate by verb", fm._annotate(HUNK, ["f", "g", "h"], {"f": "removes", "h": "removes"}).split("\n")[0]
      == "@@ -10,3 +10,4 @@ ctx  [removes: f, h; edits: g]")
    T("name verbs", fm.name_verbs({"removed": ["a"], "tests_added": ["b"], "modified": ["c"]}) == {"a": "removes", "b": "adds", "c": "edits"})
    T("annotate none", fm._annotate(HUNK, []) == HUNK)
DIFF = """diff --git a/src/a.zig b/src/a.zig
index 1..2 100644
--- a/src/a.zig
+++ b/src/a.zig
@@ -1,3 +1,4 @@
+const t = @import("types.zig");
 const x = 1;
@@ -50,3 +51,3 @@ fn other
-fn helperOne() void {}
+fn helperTwo() void {}
@@ -90,3 +90,3 @@ fn unrelated
-z = 1
+z = 2
diff --git a/src/b.zig b/src/b.zig
index 3..4 100644
--- a/src/b.zig
+++ b/src/b.zig
@@ -5,2 +5,2 @@
-fn helperOne() void {}
+fn helperTwo() void {}
"""
def test_diff_excerpt():
    import repomap_impact as imp
    spans = {"src/a.zig": [imp.Span("other", "old", 40, 60), imp.Span("helperTwo", "new", 51, 60)],
             "src/b.zig": [imp.Span("helperOne", "old", 1, 20)]}
    big = fm.diff_excerpt(DIFF, spans, 100000)
    T("excerpt has no diff headers", "diff --git" not in big and "index 1" not in big and "+++" not in big, big)
    T("excerpt file markers", "== src/a.zig" in big and "== src/b.zig" in big)
    T("excerpt keeps all hunks when it fits", big.count("@@") == 8 and "more hunks" not in big, big)
    T("names attached to the hunk header", "[edits: other, helperTwo]" in big and "[edits: helperOne]" in big, big)
    withv = fm.diff_excerpt(DIFF, spans, 100000, {"src/b.zig": {"helperOne": "removes"}})
    T("verbs on the hunk header", "[removes: helperOne]" in withv, withv)
    small = fm.diff_excerpt(DIFF, spans, 230)
    T("excerpt within budget", len(small.encode()) <= 230 + 40, str(len(small)))
    T("name hunks before the import hunk", "helperOne" in small and "[edits: other, helperTwo]" in small and "@import" not in small, small)
    T("every file present when it fits", "== src/b.zig" in small, small)
    T("omitted hunks counted", "more hunks omitted" in small, small)
    T("empty diff", fm.diff_excerpt("", {}, 100) == "")
    T("zero budget", fm.diff_excerpt(DIFF, spans, 0) == "")
    T("no spans: every hunk equal, file order", fm.diff_excerpt(DIFF, {}, 100000).count("@@") == 8)
    huge = "diff --git a/p.txt b/p.txt\n--- a/p.txt\n+++ b/p.txt\n@@ -1 +1,20000 @@\n" + "+%s\n" * 20000 % tuple(range(20000))
    one = fm.diff_excerpt(huge, {}, 6000)
    T("one huge hunk is clipped to the budget", len(one.encode()) <= 6000 + 40 and "[truncated]" in one, str(len(one)))
def test_render_facts():
    text = fm.render_facts(refactor_facts())
    T("facts type", "Change kind: refactor" in text, text)
    T("facts all tests", "all are tests" in text, text)
    T("facts carry no import list and no references when impact has none", "Imports" not in text and "References" not in text, text)
    rf = [F("src/a_test.zig", names={"tests_removed": ["partsEqual"]}), F("src/b_test.zig")]
    rf[0]["refs"] = [("deepEql", 3), ("partsEqual", -2)]
    rf[1]["refs"] = [("deepEql", 1), ("nodesEqual", -1)]
    T("ref totals", fm.ref_totals(rf) == ([("deepEql", 4)], [("partsEqual", -2), ("nodesEqual", -1)]), str(fm.ref_totals(rf)))
    T("draft replace with the gained reference", fm.rules_draft(fm.build_facts(rf, []), 72) == "Replace partsEqual with deepEql",
      fm.rules_draft(fm.build_facts(rf, []), 72))
    rt = fm.render_facts(fm.build_facts(rf, []))
    T("facts references", "References on the changed lines: now more deepEql (+4); now fewer partsEqual (-2), nodesEqual (-1)" in rt, rt)
    T("facts counts", "+18 -177 lines" in text, text)
    T("facts files with status", "  M src/grammar/loader_test.zig (+6 -50)" in text, text)
    T("facts removed names", "removed: partsEqual, nodesEqual" in text, text)
    tm = fm.render_facts(fm.build_facts([F("src/a_test.zig", names={"tests_added": ["one"], "tests_modified": ["two"]})], []))
    T("facts test code added and modified", "test code added: one" in tm and "test code modified: two" in tm, tm)
    T("facts no entries", "CHANGELOG entries added: none" in text, text)
    with_entry = fm.render_facts(refactor_facts([("Changed", "compare with deepEql")]))
    T("facts entries", "[Changed] compare with deepEql" in with_entry, with_entry)
    many = dict(refactor_facts())
    many["files"] = [F("src/f%d.zig" % i) for i in range(20)]
    T("facts file cap", "... 8 more files" in fm.render_facts(many))
def test_validator():
    allowed = "partsEqual types.deepEql src/a_test.zig `Part` parse_events"
    T("known identifiers ok", fm.unknown_identifiers("Replace partsEqual with types.deepEql", allowed) == [])
    T("known path", fm.unknown_identifiers("Update src/a_test.zig", allowed) == [])
    T("unknown camelCase", fm.unknown_identifiers("Remove ghostHelper", allowed) == ["ghostHelper"])
    T("unknown snake", fm.unknown_identifiers("Fix make_widget", allowed) == ["make_widget"])
    T("unknown file", fm.unknown_identifiers("Update ghost.zig", allowed) == ["ghost.zig"])
    T("unknown backticked", fm.unknown_identifiers("Use `Node` equality", allowed) == ["Node"])
    T("unknown dotted", fm.unknown_identifiers("Call types.ghost", allowed) == ["types.ghost"])
    T("plain words are free", fm.unknown_identifiers("Compare parts with the shared helper", allowed) == [])
    T("e.g. is prose", fm.unknown_identifiers("Tidy helpers, e.g. equality", allowed) == [])
    T("case-insensitive", fm.unknown_identifiers("Remove PARTSEQUAL", allowed) == [])
def test_text_helpers():
    T("fit_case prefixed lowercases", fm.fit_case("Replace helpers", True) == "replace helpers")
    T("fit_case keeps identifiers", fm.fit_case("Node equality", True) == "Node equality" or fm.fit_case("Node equality", True) == "node equality")
    T("fit_case keeps camelCase", fm.fit_case("deepEql use", True) == "deepEql use" and fm.fit_case("DeepEql use", True) == "DeepEql use")
    T("fit_case plain capitalizes", fm.fit_case("replace helpers", False) == "Replace helpers")
    T("first_clause strips path", fm.first_clause("`src/x.zig`: fix the thing. More text.", 72) == "fix the thing")
    T("first_clause cut", len(fm.first_clause("word " * 40, 30)) <= 30)
    T("split_subject", fm.split_subject("fix(parser): a b") == ("fix", "parser", "a b"))
    T("split_subject plain", fm.split_subject("Add x") == (None, None, "Add x"))
    T("split_subject unknown type", fm.split_subject("tools: x")[0] is None)
def test_rules_draft():
    T("draft from entry", fm.rules_draft(refactor_facts([("Changed", "`src/x.zig`: compare with deepEql. More.")]), 72) == "compare with deepEql")
    d = fm.rules_draft(refactor_facts(), 72)
    T("draft remove", d == "Remove partsEqual and 3 more definitions", d)
    T("draft is not a name list", not fm.names_only(d, fm.known_names(refactor_facts())), d)
    T("draft limit", len(fm.rules_draft(refactor_facts(), 20)) <= 20)
    added = fm.build_facts([F("src/a.zig", names={"added": ["f", "g"]})], [])
    T("draft add", fm.rules_draft(added, 72) == "Add f and 1 more definition")
    two = fm.build_facts([F("src/a.zig"), F("src/b.zig")], [])
    T("draft files", fm.rules_draft(two, 72) == "Update 2 files")
    mod = fm.build_facts([F("src/a.zig", names={"modified": ["f"]})], [])
    T("draft update", fm.rules_draft(mod, 72) == "Update f")
    none = fm.build_facts([F("src/a.zig")], [])
    T("draft stems", fm.rules_draft(none, 72) == "Update a")
def test_examples():
    T("example input", fm.example_input([("M", "src/a.zig"), ("A", "b.md")]) == "Changed files:\n  M src/a.zig\n  A b.md")
    T("embed text", fm.embed_text([("M", "src/a_b.zig")], [("Added", "text")]) == "src a b zig text")
    T("nearest order", fm.nearest([1, 0], [[0, 1], [1, 0], [0.7, 0.7]], 2) == [2, 1])
    T("nearest k over pool", fm.nearest([1, 0], [[1, 0]], 3) == [0])
    pool = [("feat: add one", [("A", "x.zig")]), ("fix(p): two", [("M", "y.zig")]), ("Plain three", [("M", "z.zig")])]
    r = cm.pick_examples(pool, [("M", "y.zig")], [], 2, True, None)
    T("recent fallback: newest last, prefix stripped", [o for _, o in r] == ["two", "add one"], str(r))
    r = cm.pick_examples(pool, [("M", "y.zig")], [], 2, False, None)
    T("plain keeps the subject", [o for _, o in r] == ["fix(p): two", "feat: add one"], str(r))
    vecs = {"x zig": [1, 0], "y zig": [0, 1], "z zig": [0.6, 0.8]}
    def embed(texts):
        return [vecs[t] for t in texts]
    r = cm.pick_examples(pool, [("M", "y.zig")], [], 2, False, embed)
    T("knn: nearest last", [o for _, o in r] == ["Plain three", "fix(p): two"], str(r))
    def broken(texts):
        raise ValueError("boom")
    r = cm.pick_examples(pool, [("M", "y.zig")], [], 2, False, broken)
    T("knn failure falls back", len(r) == 2)
    T("no shots", cm.pick_examples(pool, [], [], 0, False, None) == [])
    T("empty pool", cm.pick_examples([], [], [], 3, False, None) == [])
def test_prompt():
    msgs = cm.build_messages(CTX, 60, False)
    T("prompt roles", [m["role"] for m in msgs] == ["system", "user", "assistant", "user"], str([m["role"] for m in msgs]))
    T("few-shot pair", msgs[1]["content"].startswith("Changed files:\n  M src/x.zig") and msgs[2]["content"] == "tidy x")
    user = msgs[-1]["content"]
    for needle in ("Change kind: refactor", "removed: partsEqual", "Diff excerpt (hunks of changed names first):",
                   "-fn partsEqual", "Related code and tests:", "Code that uses the changed names:",
                   "its purpose and effect, not a list of names"):
        T("prompt has " + needle, needle in user)
    T("prompt orders diff after facts", user.index("Diff excerpt") > user.index("Change kind"))
    T("draft from the facts without a CHANGELOG entry, never a name list",
      "Draft from the facts (reword it into what the change does; keep at most one or two identifiers):\nRemove partsEqual and 3 more definitions" in user, user)
    with_entry = cm.build_messages(make_ctx(facts=refactor_facts([("Changed", "compare with deepEql")])), 72, False)[-1]["content"]
    docs = cm.build_messages(make_ctx(facts=fm.build_facts([F("docs/a.md"), F("docs/b.md")], [])), 72, False)[-1]["content"]
    T("no draft without names or an entry", "Draft from" not in docs, docs)
    T("draft from the CHANGELOG entry", "Draft from the CHANGELOG entry (reword it to fit the limit):\ncompare with deepEql" in with_entry, with_entry)
    T("no map or labels in the prompt", "Repository map" not in user and "Repository labels" not in user)
    T("no history dump in the prompt", "Recent commit messages" not in user)
    system = msgs[0]["content"]
    T("system carries text limit", "at most %d characters" % (60 - len("refactor: ")) in system, system)
    T("system names the prefix", "'refactor: '" in system)
    T("system subject only", "subject line only" in system)
    T("system asks for purpose, not names", "purpose and the effect" in system and "Do not list identifiers" in system
      and "at most one or two identifiers" in system, system)
    T("system body on", "at most 3 short body lines" in cm.build_messages(CTX, 60, True)[0]["content"])
    plain = make_ctx(history=HISTORY_PLAIN, examples=())
    pm = cm.build_messages(plain, 72, False)
    T("plain system forbids prefix", "Do not write a type prefix" in pm[0]["content"] and len(pm) == 2)
    empty = make_ctx(examples=())
    T("empty sections are omitted", "Related code" not in cm.build_messages(make_ctx(examples=(), impact=""), 72, False)[-1]["content"])
def test_assemble_prefix():
    T("prefixed, unscoped", make_ctx(history=HISTORY_PREFIXED)["prefix"] == "refactor: ")
    T("prefixed, scoped", make_ctx(history=HISTORY_SCOPED)["prefix"] == "refactor(test): ")
    T("plain history: no prefix", make_ctx(history=HISTORY_PLAIN)["prefix"] == "")
    T("no history: no prefix", make_ctx(history=[])["prefix"] == "")
    code = fm.build_facts([F("src/grammar/a.zig", names={"added": ["f"]})], [("Added", "x")])
    T("feat scope from directory", make_ctx(history=HISTORY_SCOPED, facts=code)["prefix"] == "feat(grammar): ")
    T("scope is never a path", "/" not in make_ctx(history=HISTORY_SCOPED, facts=code)["prefix"])
def test_check():
    allowed = cm.context_text(CTX)
    T("check ok", cm.check("replace duplicated helpers with types.deepEql", 72, allowed) == [])
    names = fm.known_names(refactor_facts())
    T("names only: two names", any("list of names" in p for p in cm.check("add partsEqual, nodesEqual", 72, allowed, names)))
    T("names only: a relation is not a list", cm.check("replace partsEqual with types.deepEql", 72, allowed, names) == [])
    T("names only: joined by and", any("list of names" in p for p in cm.check("update partsEqual and nodesEqual", 72, allowed, names)))
    T("names only: one name is fine", cm.check("remove partsEqual", 72, allowed, names) == [])
    T("copied subject rejected", any("repeats" in p for p in cm.check("Tidy X", 72, allowed, names, ["tidy x"])))
    T("copied subject ignores the prefix", any("repeats" in p for p in cm.check("tidy x.", 72, allowed, names, ["fix: Tidy x"])))
    T("a different subject passes", cm.check("Tidy Y", 72, allowed, names, ["tidy x"]) == [])
    T("check empty", cm.check("", 72, allowed) == ["the message is empty"])
    T("check too long", any("limit is 10" in p for p in cm.check("x" * 11, 10, allowed)))
    T("check at limit", cm.check("x" * 10, 10, allowed) == [])
    T("check known path", cm.check("Update src/alloy_replay_test.zig", 72, allowed) == [])
    bad = cm.check("Update src/ghost.zig", 72, allowed)
    T("check invented path", len(bad) == 1 and "src/ghost.zig" in bad[0], str(bad))
    bad = cm.check("Remove ghostHelper", 72, allowed)
    T("check invented identifier", len(bad) == 1 and "ghostHelper" in bad[0], str(bad))
    T("check own prefix rejected", any("type prefix" in p for p in cm.check("feat: add x", 72, allowed)))
    T("check unknown type word is text", cm.check("tools: tidy", 72, allowed) == [])
    T("check slash prose", cm.check("Update input/output and/or handling", 72, allowed) == [])
    T("check sentence dot", cm.check("Fix src/alloy_replay_test.zig.", 72, allowed) == [])
    T("check long body line", any("body line" in p for p in cm.check("S\n\n" + "y" * 73, 72, allowed)))
    T("paths only in the map are not allowed", "src/widget.zig" not in allowed)
def test_clip_extract_compose():
    T("clip short", cm.clip("abc\n", 10) == "abc\n")
    c = cm.clip("line1\nline2\nline3\n", 12)
    T("clip at line", c == "line1\nline2\n[truncated]" or c == "line1\n[truncated]", repr(c))
    T("clip marks", cm.clip("x" * 50, 10).endswith("[truncated]"))
    T("extract plain", cm.extract("Add widget\n", False) == "Add widget")
    T("extract fence", cm.extract("```\nAdd widget\n```", False) == "Add widget")
    T("extract quotes", cm.extract('"Add widget"', False) == "Add widget")
    T("extract drops body", cm.extract("Add widget\n\nmore text", False) == "Add widget")
    T("extract body", cm.extract("Add widget\n\n- a\n- b", True) == "Add widget\n\n- a\n- b")
    T("extract body cap", cm.extract("S\n\n1\n2\n3\n4\n5", True).count("\n") == 4)
    T("extract empty", cm.extract("  \n", False) == "")
    T("extract keeps trailing apostrophe", cm.extract("Fix the users'", False) == "Fix the users'")
    T("compose prefix and case", cm.compose(CTX, "Replace helpers") == "refactor: replace helpers")
    T("compose keeps body", cm.compose(CTX, "Replace helpers\n\n- b") == "refactor: replace helpers\n\n- b")
    plain = make_ctx(history=HISTORY_PLAIN)
    T("compose plain", cm.compose(plain, "replace helpers") == "Replace helpers")
def test_main_ok():
    code, out, err, reqs = run_main([], ["Replace duplicated helpers with types.deepEql\n"])
    T("ok exit", code == 0, err)
    T("ok stdout is prefix and text", out == "refactor: replace duplicated helpers with types.deepEql\n", repr(out))
    _, _, err2, reqs2 = run_main([], ["Remove partsEqual, nodesEqual\n", "Replace duplicated helpers with types.deepEql\n"])
    T("a list of names is retried", len(reqs2) == 2 and "list of names" in err2 and "list of names" in reqs2[1]["messages"][-1]["content"], err2)
    _, out3, err3, reqs3 = run_main([], ["Tidy x\n", "Tidy y\n"])
    T("a copied example is retried", len(reqs3) == 2 and "repeats an earlier commit message" in err3 and out3 == "refactor: tidy y\n", err3 + out3)
    T("ok one request", len(reqs) == 1)
    T("ok defaults", reqs[0]["model"] == cm.DEFAULT_MODEL and reqs[0]["temperature"] == 0.2)
    code, out, err, _ = run_main([], ["feat: replace partsEqual\n", "Replace partsEqual\n"])
    T("model prefix rejected, retried", "type prefix" in err and out == "refactor: replace partsEqual\n", err)
    code, out, err, reqs = run_main([], ["Refactor: replace partsEqual\n"])
    T("the tool's own prefix is dropped, not rejected", len(reqs) == 1 and out == "refactor: replace partsEqual\n", err + out)
def test_main_params():
    code, out, err, reqs = run_main(["--model", "m/x", "-t", "0", "--seed", "5", "-m", "40", "--body"],
                                    ["Replace partsEqual\n\n- body line"])
    T("params exit", code == 0, err)
    r = reqs[0]
    T("params model", r["model"] == "m/x")
    T("params temperature", r["temperature"] == 0.0)
    T("params seed", r["seed"] == 5)
    T("params M in prompt", "at most 30 characters" in r["messages"][0]["content"])
    T("params body output", out == "refactor: replace partsEqual\n\n- body line\n", repr(out))
    T("params body tokens", r["max_tokens"] > 80)
    code, _, _, _ = run_main(["--shots", "0"], ["Replace partsEqual"])
    T("shots flag parses", code == 0)
def test_dump_prompt():
    code, out, err, reqs = run_main(["--dump-prompt"], ["Replace partsEqual\n"])
    T("dump exit", code == 0, err)
    T("dump stdout only message", out == "refactor: replace partsEqual\n", repr(out))
    T("dump prompt on stderr", "----- user -----" in err and "-fn partsEqual" in err, err)
    T("dump decision on stderr", "type=refactor" in err and "scope=test" in err and "prefix='refactor: '" in err, err)
    T("dump names on stderr", "commit_msg: names=partsEqual\tnodesEqual\treplay" in err, err)
    T("dump sizes on stderr", "facts_text=" in err and "examples=1" in err and "history=3 messages" in err, err)
    code, out, err, reqs = run_main([], ["Replace partsEqual\n"])
    T("no dump by default", "----- user -----" not in err)
def test_retry():
    code, out, err, reqs = run_main(["-m", "30"], ["x" * 30, "Remove partsEqual"])
    T("retry exit", code == 0, err)
    T("retry output is the second", out == "refactor: remove partsEqual\n", repr(out))
    T("retry two requests", len(reqs) == 2)
    last = reqs[1]["messages"][-1]["content"]
    T("retry carries reason", "Rejected" in last and "limit is 20" in last, last)
    T("retry new seed", reqs[1]["seed"] == reqs[0]["seed"] + 1)
    T("retry stderr note", "attempt 1 rejected" in err)
    code, out, err, reqs = run_main([], ["Remove ghostHelper", "Remove partsEqual"])
    T("invented name retried", len(reqs) == 2 and "ghostHelper" in reqs[1]["messages"][-1]["content"] and out == "refactor: remove partsEqual\n", out + err)
def test_shorten():
    T("shorten fits", cm.shorten("Add widget", 72) == "Add widget")
    T("shorten word", cm.shorten("Add widget maker and helper", 18) == "Add widget maker")
    T("shorten connective", cm.shorten("Add widget and maker", 15) == "Add widget")
    T("shorten comma", cm.shorten("Add widget, maker", 12) == "Add widget")
    T("shorten exact boundary", cm.shorten("Add widget maker", 10) == "Add widget")
    T("shorten keeps body", cm.shorten("Add widget maker\n\n- b", 10) == "Add widget\n\n- b")
    T("shorten no word", cm.shorten("Supercalifragilistic", 5) == "")
def test_cut_after_retry():
    long = "Replace partsEqual with the helper that builds it"
    code, out, err, reqs = run_main(["-m", "40"], [long, long])
    T("cut exit 0", code == 0, err)
    T("cut output", out == "refactor: replace partsEqual with the\n" or out.startswith("refactor: replace partsEqual"), repr(out))
    T("cut note", "cut to" in err, err)
def test_draft_after_retry():
    code, out, err, reqs = run_main([], ["Update src/ghost.zig", "Update src/ghost.zig again"])
    T("draft exit 0", code == 0, err)
    T("draft is rules-only with the prefix", out.startswith("refactor: remove partsEqual"), repr(out))
    T("draft two requests", len(reqs) == 2)
    T("draft note", "rules-only draft" in err, err)
    code, out, err, reqs = run_main([], ["", ""])
    T("empty output twice gives the draft", code == 0 and out.startswith("refactor: "), repr(out))
    with_entry = make_ctx(facts=refactor_facts([("Changed", "compare with deepEql")]))
    code, out, err, _ = run_main([], ["feat: x", "feat: y"], ctx=with_entry)
    T("draft prefers the CHANGELOG entry", out == "refactor: compare with deepEql\n", repr(out))
def test_repro_scenario():
    """The reported change: three test files, helpers replaced by types.deepEql, 177 lines removed, 18 added."""
    facts = refactor_facts()
    T("repro type", facts["type"] == "refactor", facts["rule"])
    T("repro scope", facts["scope"] == "test")
    T("repro totals", (facts["added"], facts["removed"]) == (18, 177))
    for history, prefix in ((HISTORY_PREFIXED, "refactor: "), (HISTORY_SCOPED, "refactor(test): "), (HISTORY_PLAIN, "")):
        ctx = make_ctx(history=history, facts=facts, diff=CTX_DIFF)
        code, out, err, _ = run_main([], ["Use types.deepEql for Part and Node"], ctx=ctx)
        T("repro message %r" % prefix, code == 0 and out == prefix + ("use" if prefix else "Use") + " types.deepEql for Part and Node\n", repr(out))
        code, out, err, _ = run_main([], ["Add grammar types module", "Add grammar types module"], ctx=ctx)
        T("repro never says feat", "feat" not in out, out)
def test_usage_errors():
    for argv in (["-m", "5"], ["-t", "9"], ["-n", "-1"], ["--nope"], ["-t", "abc"], ["--shots", "11"], ["--map-budget", "5"]):
        code, out, err, _ = run_main(argv, [])
        T("usage %s exit 2" % argv, code == 2 and out == "" and "commit_msg: error:" in err, str((code, err)))
def test_failure_paths():
    def boom(a, c):
        raise cm.Failure("no changes")
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = cm.main([], generate=lambda r, a: "x", gather_fn=boom)
    T("gather failure exit 2", code == 2 and out.getvalue() == "" and err.getvalue() == "commit_msg: error: no changes\n", err.getvalue())
    def gen_fail(req, args):
        raise cm.Failure("model run timed out")
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = cm.main([], generate=gen_fail, gather_fn=lambda a, c: CTX)
    T("generator failure exit 2", code == 2 and "timed out" in err.getvalue())
def test_help():
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        try:
            cm.make_parser().parse_args(["--help"])
        except SystemExit:
            pass
    h = out.getvalue()
    for needle in ("Type (rules, never the model)", "CHANGELOG [Unreleased]", "never a path", "--shots", "rules-only draft", "static embedding"):
        T("help mentions " + needle, needle in h)
def test_run_mlx_without_mlx():
    args = cm.make_parser().parse_args(["--python", sys.executable])
    try:
        import mlx  # noqa: F401
        T("run_mlx without mlx (skipped: mlx importable)", True)
        return
    except ImportError:
        pass
    try:
        cm.run_mlx({"model": "m", "messages": [], "temperature": 0, "max_tokens": 1, "seed": 0}, args)
        T("run_mlx without mlx fails", False)
    except cm.Failure as e:
        T("run_mlx without mlx: one line", "\n" not in str(e) and "mlx-lm is not importable" in str(e), str(e))
    bad = cm.make_parser().parse_args(["--python", "/nonexistent/python"])
    try:
        cm.run_mlx({}, bad)
        T("run_mlx bad python fails", False)
    except cm.Failure as e:
        T("run_mlx bad python", "cannot run --python" in str(e))
def test_timeout():
    args = cm.make_parser().parse_args(["--timeout", "7"])
    real = cm.subprocess.run
    def hang(cmd, **kw):
        T("timeout passed to subprocess", kw.get("timeout") == 7)
        raise subprocess.TimeoutExpired(cmd, kw["timeout"])
    cm.subprocess.run = hang
    try:
        cm.run_mlx({}, args)
        T("timeout fails", False)
    except cm.Failure as e:
        T("timeout message", "timed out after 7 s" in str(e) and "\n" not in str(e), str(e))
    finally:
        cm.subprocess.run = real
def test_eval_scoring():
    import commit_msg_eval as ev
    T("eval golden", ev.parse_golden("# c\nabc1234 feat # x\n\ndef5678\n") == [("abc1234", "feat"), ("def5678", "?")])
    T("eval prefix type", ev.prefix_type("fix(src): a") == "fix" and ev.prefix_type("add a") is None)
    T("eval path scope", ev.scope_is_path("feat(src/grammar): a") and ev.scope_is_path("fix(a.b): x")
      and not ev.scope_is_path("feat(grammar): a") and not ev.scope_is_path("add (src/x) a"))
    T("eval knowable", ev.type_verdict("docs", "docs", "only documentation files changed") == "yes"
      and ev.type_verdict("feat", "docs", "CHANGELOG [Unreleased] section Added") == "no"
      and ev.type_verdict("feat", "feat", "no CHANGELOG entry; existing code changed") == "not-knowable"
      and ev.type_verdict("test", "?", "only tests changed and nothing was removed") == "not-knowable"
      and ev.type_verdict("refactor", "feat", "CHANGELOG [Unreleased] section Changed") == "not-knowable"
      and ev.type_verdict("test", "fix", "only tests changed and nothing was removed") == "not-knowable"
      and ev.type_verdict("test", "test", "only tests changed and nothing was removed") == "yes")
    failed = ev.score("(exit 2) boom", "feat", "CHANGELOG [Unreleased] section Added", "feat", "")
    T("eval failed run", failed["path_scope"] == "n/a" and failed["invented"] == "n/a"
      and failed["names_list"] == "n/a" and failed["copied"] == "n/a")
    lst = ev.score("feat(x): add JOBS, run_one", "feat", "", "feat", "JOBS run_one", ["JOBS", "run_one"], ["add a thing"])
    T("eval names list", lst["names_list"] == "yes" and lst["copied"] == "no", str(lst))
    cp = ev.score("fix: Add a thing.", "fix", "", "fix", "", [], ["feat: add a thing"])
    T("eval copied", cp["copied"] == "yes" and cp["names_list"] == "no", str(cp))
    T("eval invented", ev.invented("Use deepEql in loader_test.zig", "deepEql src/grammar/loader_test.zig") == []
      and ev.invented("Add grammar types.zig", "src/grammar/loader_test.zig") == ["types.zig"])
    rows = [{"old": {"type": "no", "path_scope": "yes", "invented": "no", "names_list": "yes", "copied": "no"},
             "new": {"type": "yes", "path_scope": "no", "invented": "no", "names_list": "no", "copied": "yes"}},
            {"old": {"type": "not-knowable", "path_scope": "no", "invented": "yes", "names_list": "no", "copied": "no"},
             "new": {"type": "not-knowable", "path_scope": "no", "invented": "no", "names_list": "no", "copied": "no"}}]
    T("eval counts", ev.counts(rows, "old") == {"type_correct": 0, "type_knowable": 1, "no_path_scope": 1, "no_invented": 1,
                                                "names_list": 1, "copied": 0, "total": 2, "failed": 0}
      and ev.counts(rows, "new")["no_invented"] == 2 and ev.counts(rows, "new")["copied"] == 1)
def test_gather_git():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        def git(*a):
            subprocess.run(["git", "-C", d] + list(a), check=True, capture_output=True)
        def write(name, text):
            os.makedirs(os.path.dirname(os.path.join(d, name)), exist_ok=True)
            with open(os.path.join(d, name), "w") as f:
                f.write(text)
        args = cm.make_parser().parse_args(["--shots", "2"])
        try:
            cm.gather(args, d)
            T("gather outside repo", False)
        except cm.Failure as e:
            T("gather outside repo", "not a git repository" in str(e))
        git("init", "-q")
        git("config", "user.email", "t@example.com")
        git("config", "user.name", "t")
        write("src/a_test.py", "def helper_one():\n    pass\n" * 1 + "def keep():\n    pass\n" + "\n".join("x%d = 1" % i for i in range(30)) + "\n")
        write("CHANGELOG.md", "## [Unreleased]\n### Added\n- first\n")
        git("add", ".")
        git("commit", "-q", "-m", "fix: first")
        write("src/b.py", "def b():\n    pass\n")
        git("add", ".")
        git("commit", "-q", "-m", "feat(src): second")
        try:
            cm.gather(args, d)
            T("gather no changes", False)
        except cm.Failure as e:
            T("gather no changes", "no changes" in str(e))
        import repomap_impact as imp
        real_impact = cm.impact_of
        def stub_impact(root, a):
            """What `repomap impact` reports for the change in the test repository."""
            surface = imp.Surface(frozenset(), frozenset(), frozenset(), [], {}, frozenset(), frozenset(), {}, [])
            rc, ns = cm.git_text(root, ["diff", "--cached", "--name-only"])
            paths = ns.split() or ["src/a_test.py"]
            changes = [imp.Change(p, "M", "test" if p.endswith("_test.py") else "prod", None, False, (), ()) for p in paths]
            details = [imp.Detail(p, "M", "test", imp.EMPTY_DELTA, imp.NameDelta((), ("helper_one",), ()),
                                  (imp.Span("helper_one", "old", 1, 2),)) for p in paths if p.endswith("_test.py")]
            return imp.ImpactResult(changes, [], surface, [], [], details, {}, [], "", {}, "callee")
        cm.impact_of = stub_impact
        try:
            write("src/a_test.py", "def keep():\n    pass\n" + "\n".join("x%d = 1" % i for i in range(30)) + "\n")
            git("add", "src/a_test.py")
            ctx = cm.gather(args, d)
            f = ctx["facts"]
            T("gather type", f["type"] == "refactor" and f["scope"] == "test", str((f["type"], f["scope"], f["rule"])))
            T("gather file facts", [(x["status"], x["path"], x["added"], x["removed"], x["kind"]) for x in f["files"]] == [("M", "src/a_test.py", 0, 2, "test")], str(f["files"]))
            T("gather names come from impact", f["files"][0]["names"]["tests_removed"] == ["helper_one"], str(f["files"][0]["names"]))
            T("gather spans come from impact", ctx["diff"].count("[removes: helper_one]") == 1, ctx["diff"])
            T("gather prefix from history", ctx["prefix"] == "refactor(test): ", ctx["prefix"])
            T("gather examples", len(ctx["examples"]) == 2 and ctx["examples"][-1][1] == "second", str(ctx["examples"]))
            T("gather no impact for tests only", ctx["impact"] == "")
            T("gather excerpt names the removal", "helper_one" in ctx["diff"], ctx["diff"])
            git("commit", "-q", "-m", "test: third")
            write("CHANGELOG.md", "## [Unreleased]\n### Added\n- first\n- brand new thing\n")
            write("src/c.md", "docs\n")
            git("add", "CHANGELOG.md")
            ctx = cm.gather(args, d)
            T("gather CHANGELOG docs only", ctx["facts"]["type"] == "docs" and ctx["facts"]["entries"] == [("Added", "brand new thing")], str(ctx["facts"]["type"]))
            git("commit", "-q", "-m", "docs: fourth")
            write("src/a_test.py", "def keep():\n    pass\n")
            ctx = cm.gather(args, d)
            T("gather working tree fallback note", ctx["facts"]["files"][0]["path"] == "src/a_test.py")
        finally:
            cm.impact_of = real_impact
def main():
    test_name_status_and_numstat()
    test_changelog()
    test_type_rules()
    test_scope_rule()
    test_history_style()
    test_impact_names()
    test_hunk_names()
    test_diff_excerpt()
    test_render_facts()
    test_validator()
    test_text_helpers()
    test_rules_draft()
    test_examples()
    test_prompt()
    test_assemble_prefix()
    test_check()
    test_clip_extract_compose()
    test_main_ok()
    test_main_params()
    test_dump_prompt()
    test_retry()
    test_shorten()
    test_cut_after_retry()
    test_draft_after_retry()
    test_repro_scenario()
    test_usage_errors()
    test_failure_paths()
    test_help()
    test_run_mlx_without_mlx()
    test_timeout()
    test_eval_scoring()
    test_gather_git()
    print("%d passed, %d failed" % (pass_count, fail_count))
    return 1 if fail_count else 0
if __name__ == "__main__":
    raise SystemExit(main())
