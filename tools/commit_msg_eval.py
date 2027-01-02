#!/usr/bin/env python3
"""Golden-set replay for tools/commit_msg.py (opt-in, not a gate): for each commit of tools/commit_msg_golden.txt the
commit's own diff is applied to its parent in a scratch clone, the old tool (from --old-rev) and the new tool (this
checkout's tools/) write a message, and both are scored: type correct, path scope, invented name.
Writes a markdown table and the counts to --out (default stdout). Needs the model: run inside `nix develop`.
Full usage: --help. Unit tests: tools/commit_msg_test.py (the scoring helpers)."""
import argparse
import concurrent.futures
import os
import queue
import re
import subprocess
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import commit_msg_facts as facts_mod  # noqa: E402
KNOWN_TYPES = ("feat", "fix", "refactor", "docs", "test", "chore", "perf")
DUMP_RE = re.compile(r"commit_msg: type=(\w+) \(([^)]*)\)")
NAMES_RE = re.compile(r"^commit_msg: names=(.*)$", re.M)
KNOWABLE_SECTIONS = tuple("CHANGELOG [Unreleased] section " + s for s in ("Added", "Fixed", "Security"))
def parse_golden(text):
    """[(sha, expected type or '?')] from lines '<sha> <type|?>' ('#' starts a comment)."""
    out = []
    for line in text.splitlines():
        line = line.split("#", 1)[0].split()
        if line:
            out.append((line[0], line[1] if len(line) > 1 else "?"))
    return out
def prefix_type(message):
    """The known type prefix of a message's first line, or None."""
    return facts_mod.split_subject(message.splitlines()[0] if message else "")[0] if message else None
def scope_is_path(message):
    """True when the first line carries a '(scope)' that is a path (contains '/' or '.')."""
    m = re.match(r"^\w+\(([^)]*)\)", message)
    return bool(m and re.search(r"[/.]", m.group(1)))
def knowable(rule, expected):
    """Whether the rules can know the expected type from the diff: docs-only (docs), a CHANGELOG Added, Fixed or
    Security entry, or tests-only when the expected type is test or refactor. A CHANGELOG Changed entry, a tests-only
    change the author called fix, and a change without an entry can be any type, so the rules only guess."""
    rule = rule or ""
    return (rule.startswith("only documentation") or rule.startswith(KNOWABLE_SECTIONS)
            or (rule.startswith("only tests") and expected in ("test", "refactor")))
def type_verdict(got, expected, rule):
    """'yes', 'no' or 'not-knowable' (the rules cannot know the type, or the golden set has no expected one)."""
    if expected == "?" or not knowable(rule, expected):
        return "not-knowable"
    return "yes" if got == expected else "no"
def invented(message, allowed):
    """Names and paths of the message that occur nowhere in the commit's diff and paths."""
    return facts_mod.unknown_identifiers(message, allowed)
def run(cmd, cwd, inp=None, env=None, timeout=900):
    stdin = None if inp is not None else subprocess.DEVNULL  # a closed stdin would break the child interpreter
    return subprocess.run(cmd, cwd=cwd, input=inp, stdin=stdin, capture_output=True, text=True, timeout=timeout, env=env)
def git(repo, *a, inp=None):
    p = run(["git", "-C", repo] + list(a), None, inp)
    if p.returncode:
        raise SystemExit("commit_msg_eval: git %s failed: %s" % (" ".join(a), p.stderr.strip()))
    return p.stdout
def export_tools(repo, rev, dest):
    os.makedirs(dest, exist_ok=True)
    tar = subprocess.run("git -C %s archive %s tools | tar -x -C %s" % (repo, rev, dest), shell=True)
    if tar.returncode:
        raise SystemExit("commit_msg_eval: cannot export tools of %s" % rev)
    return os.path.join(dest, "tools")
def prepare(scratch, base, patch, lasp):
    """Scratch clone at base with patch staged (the change a commit would have been made from)."""
    run(["git", "reset", "-q", "--hard"], scratch)
    run(["git", "clean", "-fdq"], scratch)
    p = run(["git", "checkout", "-q", "--detach", base], scratch)
    if p.returncode:
        raise SystemExit("commit_msg_eval: checkout %s: %s" % (base, p.stderr.strip()))
    p = run(["git", "apply", "--index", "--binary", "-"], scratch, inp=patch)
    if p.returncode:
        raise SystemExit("commit_msg_eval: patch does not apply on %s: %s" % (base, p.stderr.strip()))
    os.makedirs(os.path.join(scratch, ".bin"), exist_ok=True)
    run(["cp", lasp, os.path.join(scratch, ".bin", "lasp")], scratch)
def write_message(tool_dir, scratch, args, dump, env):
    cmd = [sys.executable, os.path.join(tool_dir, "commit_msg.py"), "--model", args.model, "--temperature", "0",
           "--timeout", str(args.tool_timeout)]
    if dump:
        cmd.append("--dump-prompt")
    p = run(cmd, scratch, env=env, timeout=args.timeout)
    msg = p.stdout.strip()
    m = DUMP_RE.search(p.stderr) if dump else None
    nm = NAMES_RE.search(p.stderr) if dump else None
    names = [n for n in nm.group(1).split("\t") if n] if nm else []
    return (msg if p.returncode == 0 else "(exit %d) %s" % (p.returncode, p.stderr.strip()[-200:])), m, names
def score(message, expected, rule, got_type, allowed, names=(), pool=()):
    """Verdicts for one message; 'n/a' for the rest when the run failed (message starts with '(exit'). `names` are
    the change's changed names and file stems, `pool` the recent subjects the message must not repeat."""
    failed = message.startswith("(exit")
    text = facts_mod.split_subject(message.splitlines()[0] if message else "")[2]
    return {"type": type_verdict(got_type, expected, rule),
            "path_scope": "n/a" if failed else "yes" if scope_is_path(message) else "no",
            "invented": "n/a" if failed else "yes" if invented(message, allowed) else "no",
            "names_list": "n/a" if failed else "yes" if facts_mod.names_only(text, names) else "no",
            "copied": "n/a" if failed else "yes" if facts_mod.copied_subject(text, pool) else "no"}
def counts(rows, side):
    """Counts over the rows for one side ('old' or 'new')."""
    known = [r for r in rows if r[side]["type"] != "not-knowable"]
    return {"type_correct": sum(1 for r in known if r[side]["type"] == "yes"), "type_knowable": len(known),
            "no_path_scope": sum(1 for r in rows if r[side]["path_scope"] == "no"),
            "no_invented": sum(1 for r in rows if r[side]["invented"] == "no"),
            "names_list": sum(1 for r in rows if r[side]["names_list"] == "yes"),
            "copied": sum(1 for r in rows if r[side]["copied"] == "yes"),
            "total": sum(1 for r in rows if r[side]["invented"] != "n/a"), "failed": sum(1 for r in rows if r[side]["invented"] == "n/a")}
def cell(text):
    return "`%s`" % text.replace("|", "\\|").replace("\n", " / ") if text else ""
def render(rows, model, old_rev, new_rev):
    out = ["# commit_msg golden-set replay", "",
           "Model `%s`, temperature 0. Old tool: `%s`, new tool: `%s`." % (model, old_rev, new_rev), "",
           "| commit | real subject | expected | derived (new) | old output | new output | type old/new | path scope old/new | invented old/new | names list old/new | copied old/new |",
           "|---|---|---|---|---|---|---|---|---|---|---|"]
    for r in rows:
        o, n = r["old"], r["new"]
        out.append("| %s | %s | %s | %s | %s | %s | %s / %s | %s / %s | %s / %s | %s / %s | %s / %s |" % (
            r["id"], cell(r["subject"]), r["expected"], cell(r["derived"]), cell(r["old_out"]), cell(r["new_out"]),
            o["type"], n["type"], o["path_scope"], n["path_scope"], o["invented"], n["invented"],
            o["names_list"], n["names_list"], o["copied"], n["copied"]))
    out += ["", "| count | old | new |", "|---|---|---|"]
    co, cn = counts(rows, "old"), counts(rows, "new")
    out.append("| type correct (of knowable) | %d/%d | %d/%d |" % (co["type_correct"], co["type_knowable"], cn["type_correct"], cn["type_knowable"]))
    out.append("| no path scope | %d/%d | %d/%d |" % (co["no_path_scope"], co["total"], cn["no_path_scope"], cn["total"]))
    out.append("| no invented name | %d/%d | %d/%d |" % (co["no_invented"], co["total"], cn["no_invented"], cn["total"]))
    out.append("| list-of-names subjects (lower is better) | %d/%d | %d/%d |" % (co["names_list"], co["total"], cn["names_list"], cn["total"]))
    out.append("| copied from an earlier subject (lower is better) | %d/%d | %d/%d |" % (co["copied"], co["total"], cn["copied"], cn["total"]))
    out.append("| failed runs (not scored) | %d | %d |" % (co["failed"], cn["failed"]))
    return "\n".join(out) + "\n"
def make_parser():
    p = argparse.ArgumentParser(prog="commit_msg_eval", description=__doc__.split("\n")[0],
                                formatter_class=argparse.RawDescriptionHelpFormatter,
                                epilog="Golden file lines: '<sha> <expected type|?>'. The scratch clone lives under /tmp; "
                                       "the repository is never checked out. Run inside `nix develop`.")
    here = os.path.dirname(HERE)
    p.add_argument("--golden", default=os.path.join(HERE, "commit_msg_golden.txt"), help="golden file")
    p.add_argument("--old-rev", default=None, help="revision whose tools/ is the old tool (default: merge-base of HEAD and main)")
    p.add_argument("--model", default=os.environ.get("COMMIT_MSG_MODEL", "mlx-community/Qwen2.5-1.5B-Instruct-4bit"))
    p.add_argument("--patch", nargs=3, action="append", default=[], metavar=("BASE", "TYPE", "FILE"),
                   help="extra entry: the diff in FILE (a staged change) on revision BASE, expected TYPE")
    p.add_argument("--lasp", default=None, help="lasp binary copied to .bin/lasp of the scratch clone (default: .bin/lasp of the main checkout)")
    p.add_argument("--scratch", default="/tmp/commit_msg_eval", help="scratch directory (default %(default)s)")
    p.add_argument("--jobs", type=int, default=1, help="commits replayed in parallel, one scratch clone each (default 1)")
    p.add_argument("--tool-timeout", type=int, default=600, help="the tool's own --timeout per model run (default %(default)s)")
    p.add_argument("--timeout", type=int, default=1800, help="limit for one tool run in seconds (default %(default)s)")
    p.add_argument("--out", default=None, help="write the report here (default stdout)")
    p.add_argument("--repo", default=here, help=argparse.SUPPRESS)
    return p
def main(argv):
    args = make_parser().parse_args(argv)
    repo = args.repo
    common = git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
    lasp = args.lasp or os.path.join(os.path.dirname(common), ".bin", "lasp")
    if not os.path.exists(lasp):
        raise SystemExit("commit_msg_eval: no lasp binary at %s (--lasp)" % lasp)
    old_rev = args.old_rev or git(repo, "merge-base", "HEAD", "main").strip()
    os.makedirs(args.scratch, exist_ok=True)
    clone = os.path.join(args.scratch, "clone")
    if not os.path.isdir(clone):
        subprocess.run(["git", "clone", "-q", "--no-hardlinks", repo, clone], check=True)
    else:
        subprocess.run(["git", "-C", clone, "fetch", "-q", repo, "+refs/heads/*:refs/remotes/origin/*"], check=True)
    old_tools = export_tools(repo, old_rev, os.path.join(args.scratch, "old"))
    entries = []
    with open(args.golden) as f:
        for sha, typ in parse_golden(f.read()):
            full = git(repo, "rev-parse", sha).strip()
            entries.append({"id": full[:7], "base": full + "^", "expected": typ,
                            "subject": git(repo, "log", "-1", "--format=%s", full).strip(),
                            "patch": git(repo, "diff", "--binary", full + "^", full)})
    for base, typ, path in args.patch:
        with open(path) as f:
            entries.append({"id": "staged", "base": git(repo, "rev-parse", base).strip(), "expected": typ,
                            "subject": "(not committed) " + os.path.basename(path), "patch": f.read()})
    clones = queue.Queue()
    clones.put(clone)
    for i in range(1, args.jobs):
        extra = os.path.join(args.scratch, "clone%d" % i)
        if not os.path.isdir(extra):
            subprocess.run(["git", "clone", "-q", "--no-hardlinks", repo, extra], check=True)
        clones.put(extra)
    def replay(e):
        work = clones.get()
        try:
            env = dict(os.environ, LASP=os.path.join(work, ".bin", "lasp"))
            prepare(work, e["base"], e["patch"], lasp)
            allowed = e["patch"] + "\n" + git(work, "diff", "--cached", "--name-only")
            pool = git(work, "log", "-n", "200", "--format=%s").splitlines()
            new_out, m, names = write_message(HERE, work, args, True, env)
            got, rule = (m.group(1), m.group(2)) if m else (None, "")
            old_out, _, _ = write_message(old_tools, work, args, False, env)
            sys.stderr.write("commit_msg_eval: %s done\n" % e["id"])
            return {"id": e["id"], "subject": e["subject"], "expected": e["expected"], "old_out": old_out, "new_out": new_out,
                    "derived": "%s: %s" % (got, rule) if m else "",
                    "old": score(old_out, e["expected"], rule, prefix_type(old_out), allowed, names, pool),
                    "new": score(new_out, e["expected"], rule, got, allowed, names, pool)}
        finally:
            clones.put(work)
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        rows = list(pool.map(replay, entries))
    report = render(rows, args.model, old_rev[:7], git(repo, "rev-parse", "--short", "HEAD").strip())
    if args.out:
        with open(args.out, "w") as f:
            f.write(report)
    else:
        sys.stdout.write(report)
    return 0
if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
