#!/usr/bin/env python3
"""Tests for tools/commit_msg.py (no model, no repomap run): a stub generator replaces MLX."""
import contextlib
import io
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import commit_msg as cm  # noqa: E402

pass_count = 0
fail_count = 0


def T(name, ok, detail=""):
    global pass_count, fail_count
    if ok:
        pass_count += 1
    else:
        fail_count += 1
        print("FAIL: %s %s" % (name, detail))


CTX = {
    "history": ["feat: add widget", "Remove dead helper"],
    "labels": "dir:src 3 items",
    "map": "src/widget.zig: fn make",
    "impact": "# impact: 1 changed files\nM src/widget.zig",
    "diff": "diff --git a/src/widget.zig b/src/widget.zig\n+fn make() void {}\n",
}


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


def test_prompt():
    msgs = cm.build_messages(CTX, 60, False)
    T("prompt roles", [m["role"] for m in msgs] == ["system", "user"])
    user = msgs[1]["content"]
    for needle in ("feat: add widget", "dir:src 3 items", "src/widget.zig: fn make", "# impact: 1 changed files", "+fn make()"):
        T("prompt has " + needle, needle in user)
    T("prompt orders diff last", user.index("Diff of the change") > user.index("Impact report"))
    T("system carries M", "at most 60 characters" in msgs[0]["content"])
    T("system subject only", "subject line only" in msgs[0]["content"])
    T("system body on", "at most 3 short body lines" in cm.build_messages(CTX, 60, True)[0]["content"])
    empty = dict(CTX, history=[], labels="")
    u = cm.build_messages(empty, 72, False)[1]["content"]
    T("empty sections are omitted", "Recent commit messages" not in u and "Repository labels" not in u)


def test_clip():
    T("clip short", cm.clip("abc\n", 10) == "abc\n")
    c = cm.clip("line1\nline2\nline3\n", 12)
    T("clip at line", c == "line1\nline2\n[truncated]" or c == "line1\n[truncated]", repr(c))
    T("clip marks", cm.clip("x" * 50, 10).endswith("[truncated]"))
    T("tokens to bytes", cm.tokens_to_bytes(10) == 40)


def test_extract():
    T("extract plain", cm.extract("Add widget\n", False) == "Add widget")
    T("extract fence", cm.extract("```\nAdd widget\n```", False) == "Add widget")
    T("extract quotes", cm.extract('"Add widget"', False) == "Add widget")
    T("extract drops body", cm.extract("Add widget\n\nmore text", False) == "Add widget")
    T("extract body", cm.extract("Add widget\n\n- a\n- b", True) == "Add widget\n\n- a\n- b")
    T("extract body cap", cm.extract("S\n\n1\n2\n3\n4\n5", True).count("\n") == 4)
    T("extract empty", cm.extract("  \n", False) == "")


def test_check():
    allowed = cm.context_text(CTX)
    T("check ok", cm.check("Add widget maker", 72, allowed) == [])
    T("check empty", cm.check("", 72, allowed) == ["the message is empty"])
    T("check too long", any("limit is 10" in p for p in cm.check("x" * 11, 10, allowed)))
    T("check at limit", cm.check("x" * 10, 10, allowed) == [])
    T("check known path", cm.check("Update src/widget.zig", 72, allowed) == [])
    T("check known file", cm.check("Update widget.zig", 72, allowed) == [])
    bad = cm.check("Update src/ghost.zig", 72, allowed)
    T("check invented path", len(bad) == 1 and "src/ghost.zig" in bad[0], str(bad))
    T("check slash prose", cm.check("Update input/output and/or handling", 72, allowed) == [])
    T("check keeps trailing apostrophe", cm.extract("Fix the users'", False) == "Fix the users'")
    T("check strips wrapping quotes", cm.extract("`Fix it`", False) == "Fix it")
    T("check sentence dot", cm.check("Fix src/widget.zig.", 72, allowed) == [])
    T("check long body line", any("body line" in p for p in cm.check("S\n\n" + "y" * 73, 72, allowed)))


def test_main_ok():
    code, out, err, reqs = run_main([], ["Add widget maker\n"])
    T("ok exit", code == 0, err)
    T("ok stdout only message", out == "Add widget maker\n", repr(out))
    T("ok one request", len(reqs) == 1)
    T("ok defaults", reqs[0]["model"] == cm.DEFAULT_MODEL and reqs[0]["temperature"] == 0.2)


def test_main_params():
    code, out, err, reqs = run_main(["--model", "m/x", "-t", "0", "--seed", "5", "-m", "30", "--body"],
                                    ["Add widget\n\n- body line"])
    T("params exit", code == 0, err)
    r = reqs[0]
    T("params model", r["model"] == "m/x")
    T("params temperature", r["temperature"] == 0.0)
    T("params seed", r["seed"] == 5)
    T("params M in prompt", "at most 30 characters" in r["messages"][0]["content"])
    T("params body output", out == "Add widget\n\n- body line\n", repr(out))
    T("params body tokens", r["max_tokens"] > 80)


def test_dump_prompt():
    code, out, err, reqs = run_main(["--dump-prompt"], ["Add widget maker\n"])
    T("dump exit", code == 0, err)
    T("dump stdout only message", out == "Add widget maker\n", repr(out))
    T("dump prompt on stderr", "----- user -----" in err and "+fn make() void {}" in err, err)
    T("dump sizes on stderr", "diff=" in err and "history=2 messages" in err, err)
    code, out, err, reqs = run_main([], ["Add widget maker\n"])
    T("no dump by default", "----- user -----" not in err)
def test_retry():
    code, out, err, reqs = run_main(["-m", "20"], ["x" * 30, "Add widget"])
    T("retry exit", code == 0, err)
    T("retry output is the second", out == "Add widget\n")
    T("retry two requests", len(reqs) == 2)
    T("retry carries reason", "Rejected" in reqs[1]["messages"][-1]["content"] and "limit is 20" in reqs[1]["messages"][-1]["content"])
    T("retry new seed", reqs[1]["seed"] == reqs[0]["seed"] + 1)
    T("retry stderr note", "attempt 1 rejected" in err)


def test_shorten():
    T("shorten fits", cm.shorten("Add widget", 72) == "Add widget")
    T("shorten word", cm.shorten("Add widget maker and helper", 18) == "Add widget maker", cm.shorten("Add widget maker and helper", 18))
    T("shorten connective", cm.shorten("Add widget and maker", 15) == "Add widget")
    T("shorten comma", cm.shorten("Add widget, maker", 12) == "Add widget")
    T("shorten exact boundary", cm.shorten("Add widget maker", 10) == "Add widget")
    T("shorten keeps body", cm.shorten("Add widget maker\n\n- b", 10) == "Add widget\n\n- b")
    T("shorten no word", cm.shorten("Supercalifragilistic", 5) == "")


def test_cut_after_retry():
    long = "Add widget maker and the helper that builds it"
    code, out, err, reqs = run_main(["-m", "25"], [long, long])
    T("cut exit 0", code == 0, err)
    T("cut output", out == "Add widget maker\n", repr(out))
    T("cut note", "cut to 16 characters" in err, err)
    code, out, err, _ = run_main(["-m", "25"], [long, "Update src/ghost.zig and the rest of it all"])
    T("no cut with invented path", code == 2 and out == "", err)


def test_fail_after_retry():
    code, out, err, reqs = run_main([], ["Update src/ghost.zig", ""])
    T("fail exit 2", code == 2)
    T("fail stdout empty", out == "")
    T("fail stderr", "no acceptable message" in err)
    T("fail two requests", len(reqs) == 2)


def test_usage_errors():
    for argv in (["-m", "5"], ["-t", "9"], ["-n", "-1"], ["--nope"], ["-t", "abc"]):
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


def test_gather_git():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        def git(*a):
            subprocess.run(["git", "-C", d] + list(a), check=True, capture_output=True)
        args = cm.make_parser().parse_args([])
        try:
            cm.gather(args, d)
            T("gather outside repo", False)
        except cm.Failure as e:
            T("gather outside repo", "not a git repository" in str(e))
        git("init", "-q")
        git("config", "user.email", "t@example.com")
        git("config", "user.name", "t")
        with open(os.path.join(d, "a.txt"), "w") as f:
            f.write("one\n")
        git("add", "a.txt")
        git("commit", "-q", "-m", "first")
        try:
            cm.gather(args, d)
            T("gather no changes", False)
        except cm.Failure as e:
            T("gather no changes", "no changes" in str(e))


def main():
    test_prompt()
    test_clip()
    test_extract()
    test_check()
    test_main_ok()
    test_main_params()
    test_dump_prompt()
    test_retry()
    test_shorten()
    test_cut_after_retry()
    test_fail_after_retry()
    test_usage_errors()
    test_failure_paths()
    test_run_mlx_without_mlx()
    test_timeout()
    test_gather_git()
    print("%d passed, %d failed" % (pass_count, fail_count))
    return 1 if fail_count else 0


if __name__ == "__main__":
    raise SystemExit(main())
