#!/usr/bin/env python3
"""Commit message writer: asks a local MLX model for the message of the current change.

Inputs: the repomap impact report, the current diff, the last N commit messages, the repo map and the repo labels.
stdout is the message only; diagnostics go to stderr. Exit 0 on success, 2 on a usage error or a tool failure.
Not part of LASP. Not part of `zig build test`. Full usage: --help. Unit tests: tools/commit_msg_test.py.
"""
import argparse
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MODEL = "mlx-community/Qwen2.5-1.5B-Instruct-4bit"
HELP_EPILOG = """\
What M is: the longest allowed subject line (first line), in characters (default 72). With --body the message
may add a blank line and at most 3 body lines of at most 72 characters; without it only the subject is printed.
Change: the staged changes (git diff --cached). If nothing is staged, the working tree against HEAD, with a note
on stderr. The repomap impact report always covers the working tree against HEAD. Untracked files are not in the diff.
Prompt: system rules, then recent commit messages (--commits N), repo labels, repo map, impact report and the diff,
each cut to its budget (--labels-budget, --map-budget, --impact-budget in tokens of about 4 bytes, --diff-bytes).
Check: the message must be non-empty, its subject within M characters, and name no path that is absent from the
input. A rejected message is retried once with the reason. If the retry is only too long, its subject is cut at the
last word boundary within M (note on stderr); any other second rejection exits 2 and prints nothing on stdout.
Model: --model is a Hugging Face id or a local directory, run with mlx-lm in a child process of --python. Run the
tool inside `nix develop` on aarch64-darwin (Apple Silicon): the dev shell's python3 has mlx (with Metal) and
mlx-lm and is the default --python.
The model files come from the Hugging Face cache (HF_HOME; downloaded on first use). This tool installs and stores
neither. Without mlx-lm it exits 2 with one stderr line.
Environment: COMMIT_MSG_PYTHON (--python), COMMIT_MSG_MODEL (--model), LASP (lasp binary for repomap), HF_HOME.
Exit codes:
  0  message printed
  2  usage error, not a git repository, no changes, repomap failure, model failure or timeout, rejected message
Examples:
  git add -p && tools/commit_msg.sh | git commit -F -
  tools/commit_msg.sh --commits 12 --temperature 0 --max-len 60
  nix develop --command tools/commit_msg.sh --model mlx-community/Qwen2.5-3B-Instruct-4bit
"""

SYSTEM = (
    "You write git commit messages for a repository. You get recent commit messages, the repository labels and "
    "map, an impact report and the diff of the current change. Write the commit message for that change.\n"
    "Rules:\n"
    "- Subject: one line, at most {m} characters, imperative English (Add, Fix, Update, Split), no trailing period.\n"
    "- Follow the style of the recent commit messages: use a 'type: ' prefix only if they do.\n"
    "- Describe what the diff changes. Use only names and paths that appear in the input. Never invent names.\n"
    "- {body}\n"
    "- Output the message and nothing else: no quotes, no code fences, no explanation."
)
BODY_ON = "After the subject you may add a blank line and at most 3 short body lines (at most 72 characters each)."
BODY_OFF = "Output the subject line only, no body."
BODY_LINES = 3
BODY_WIDTH = 72

PATH_RE = re.compile(r"[\w.\-]+(?:/[\w.\-]+)+|\b[\w\-]+\.(?:zig|py|sh|md|toml|json|feature|txt|yml|yaml|c|h|rs|go|js|ts)\b")


class Failure(Exception):
    """A tool failure: printed as one stderr line, exit 2."""


def eprint(msg):
    print(msg, file=sys.stderr)


def clip(text, max_bytes):
    """Cut text to max_bytes at a line boundary; mark the cut."""
    raw = text.encode("utf-8")
    if len(raw) <= max_bytes:
        return text
    cut = raw[:max_bytes].decode("utf-8", "ignore")
    nl = cut.rfind("\n")
    if nl > 0:
        cut = cut[:nl]
    return cut + "\n[truncated]"


def tokens_to_bytes(tokens):
    return tokens * 4


def build_messages(ctx, max_len, body):
    """The chat messages for one request. ctx keys: history (list), labels, map, impact, diff (strings)."""
    parts = []
    if ctx["history"]:
        parts.append("Recent commit messages (newest first):\n" + "\n---\n".join(ctx["history"]))
    for title, key in (("Repository labels", "labels"), ("Repository map", "map"),
                       ("Impact report for the change", "impact"), ("Diff of the change", "diff")):
        if ctx[key].strip():
            parts.append("%s:\n%s" % (title, ctx[key].rstrip()))
    parts.append("Write the commit message for the change.")
    system = SYSTEM.format(m=max_len, body=BODY_ON if body else BODY_OFF)
    return [{"role": "system", "content": system}, {"role": "user", "content": "\n\n".join(parts)}]


def context_text(ctx):
    return "\n".join([ctx["labels"], ctx["map"], ctx["impact"], ctx["diff"]] + list(ctx["history"]))


def extract(raw, body):
    """Normalize the model output: no fences or quotes; the subject, plus a short body when body is on."""
    lines = [ln.rstrip() for ln in raw.strip().splitlines() if not ln.strip().startswith("```")]
    while lines and not lines[0].strip():
        lines.pop(0)
    if not lines:
        return ""
    subject = lines[0].strip()
    while len(subject) >= 2 and subject[0] == subject[-1] and subject[0] in "`\"'":
        subject = subject[1:-1].strip()
    if not body:
        return subject
    rest = [ln for ln in lines[1:]]
    while rest and not rest[0].strip():
        rest.pop(0)
    rest = [ln for ln in rest if ln.strip()][:BODY_LINES]
    if not rest:
        return subject
    return subject + "\n\n" + "\n".join(rest)


def check(msg, max_len, allowed):
    """Problems with a message, as a list of strings (empty list: accepted)."""
    if not msg.strip():
        return ["the message is empty"]
    problems = []
    lines = msg.split("\n")
    if len(lines[0]) > max_len:
        problems.append("the subject has %d characters, the limit is %d" % (len(lines[0]), max_len))
    for ln in lines[1:]:
        if len(ln) > BODY_WIDTH:
            problems.append("a body line has more than %d characters" % BODY_WIDTH)
            break
    invented = []
    for m in PATH_RE.finditer(msg):
        p = m.group(0).rstrip(".")
        if "." not in p.rsplit("/", 1)[-1]:
            continue  # input/output, and/or: prose, not a file name
        if p not in allowed and p not in invented:
            invented.append(p)
    if invented:
        problems.append("it names paths that are not in the input: " + ", ".join(invented))
    return problems


TRAILING_WORDS = {"and", "or", "with", "for", "to", "in", "of", "on", "by", "the", "a", "an"}


def shorten(msg, max_len):
    """Cut an over-long subject at the last word boundary within max_len, dropping a dangling connective and
    trailing punctuation. The body is kept. Returns "" when no word fits."""
    lines = msg.split("\n")
    subject = lines[0]
    if len(subject) <= max_len:
        return msg
    words = subject[:max_len + 1].split(" ")[:-1]
    while words and (words[-1].lower().strip(",;:") in TRAILING_WORDS or not words[-1].strip(",;:-")):
        words.pop()
    cut = " ".join(words).rstrip(",;:- ")
    if not cut:
        return ""
    return "\n".join([cut] + lines[1:])


def generate_with_retry(generate, ctx, args):
    """Ask for a message; on a rejected one, ask once more with the reason. Returns the accepted message."""
    messages = build_messages(ctx, args.max_len, args.body)
    allowed = context_text(ctx)
    max_tokens = 200 if args.body else 80
    seed = args.seed
    last = []
    for attempt in range(2):
        req = {"model": args.model, "messages": messages, "temperature": args.temperature,
               "max_tokens": max_tokens, "seed": seed + attempt}
        raw = generate(req, args)
        msg = extract(raw, args.body)
        last = check(msg, args.max_len, allowed)
        if not last:
            return msg
        eprint("commit_msg: attempt %d rejected (%s): %r" % (attempt + 1, "; ".join(last), msg.split("\n")[0]))
        if attempt == 1 and msg.strip():
            cut = shorten(msg, args.max_len)
            if cut and not check(cut, args.max_len, allowed):
                eprint("commit_msg: subject cut to %d characters at a word boundary" % len(cut.split("\n")[0]))
                return cut
        messages = messages + [
            {"role": "assistant", "content": raw.strip() or "(empty)"},
            {"role": "user", "content": "Rejected: %s. Write the commit message again, subject at most %d characters."
                                        % ("; ".join(last), args.max_len)},
        ]
    raise Failure("the model produced no acceptable message after one retry (%s)" % "; ".join(last))


def run_mlx(req, args):
    """Run commit_msg_mlx.py with args.python; return its stdout. Failure: Failure with one line."""
    cmd = [args.python, os.path.join(HERE, "commit_msg_mlx.py")]
    try:
        p = subprocess.run(cmd, input=json.dumps(req), capture_output=True, text=True, timeout=args.timeout)
    except subprocess.TimeoutExpired:
        raise Failure("model run timed out after %d s (--timeout)" % args.timeout)
    except OSError as e:
        raise Failure("cannot run --python %s: %s" % (args.python, e))
    if p.returncode != 0:
        lines = [ln for ln in p.stderr.strip().splitlines() if ln.strip()]
        detail = lines[-1] if lines else "exit %d without output" % p.returncode
        raise Failure("model run failed: " + re.sub(r"^error:\s*", "", detail))
    return p.stdout


def run_cmd(cmd, cwd, what):
    try:
        p = subprocess.run(cmd, cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    except OSError as e:
        raise Failure("%s: %s" % (what, e))
    return p


def git_text(root, git_args):
    p = run_cmd(["git"] + git_args, root, "git")
    return p.returncode, p.stdout


def repomap(root, args, sub, sub_args):
    cmd = [os.path.join(HERE, "repomap.sh")]
    if args.lasp:
        cmd.append(args.lasp)
    cmd += [sub] + sub_args
    p = run_cmd(cmd, root, "repomap " + sub)
    if p.returncode != 0:
        lines = [ln for ln in p.stderr.strip().splitlines() if ln.strip()]
        raise Failure("repomap %s failed: %s" % (sub, lines[-1] if lines else "exit %d" % p.returncode))
    return p.stdout


def gather(args, cwd):
    """Collect the five inputs. Failure: Failure."""
    rc, top = git_text(cwd, ["rev-parse", "--show-toplevel"])
    if rc != 0:
        raise Failure("not a git repository")
    root = top.strip()
    _, diff = git_text(root, ["diff", "--cached", "--no-color", "--no-ext-diff"])
    if not diff.strip():
        rc, diff = git_text(root, ["diff", "HEAD", "--no-color", "--no-ext-diff"])
        if rc != 0:
            raise Failure("git diff HEAD failed (does the repository have a commit?)")
        if not diff.strip():
            raise Failure("no changes: nothing is staged and the working tree matches HEAD")
        eprint("commit_msg: nothing staged; using the working tree against HEAD")
    history = []
    if args.commits > 0:
        rc, log = git_text(root, ["log", "-n", str(args.commits), "--format=%B%x00"])
        if rc == 0:
            history = [clip(m.strip(), 400) for m in log.split("\x00") if m.strip()]
    impact = repomap(root, args, "impact", ["--budget", str(args.impact_budget)])
    rmap = repomap(root, args, "map", ["--budget", str(args.map_budget)])
    labels = clip(repomap(root, args, "labels", []), tokens_to_bytes(args.labels_budget))
    return {"history": history, "labels": labels, "map": rmap, "impact": impact,
            "diff": clip(diff, args.diff_bytes)}


def bounded(lo, hi, conv):
    def f(s):
        try:
            v = conv(s)
        except ValueError:
            raise argparse.ArgumentTypeError("not a number: %r" % s)
        if not lo <= v <= hi:
            raise argparse.ArgumentTypeError("%s is outside %s-%s" % (s, lo, hi))
        return v
    return f


class Parser(argparse.ArgumentParser):
    def error(self, message):
        eprint("commit_msg: error: " + message)
        sys.exit(2)


def make_parser():
    p = Parser(prog="commit_msg.sh", formatter_class=argparse.RawDescriptionHelpFormatter,
               description="Write the commit message for the current change with a local MLX model. "
                           "stdout is the message only, so `commit_msg.sh | git commit -F -` works.",
               epilog=HELP_EPILOG)
    p.add_argument("-n", "--commits", type=bounded(0, 200, int), default=8, metavar="N",
                   help="previous commit messages given as style examples (0-200, default 8)")
    p.add_argument("-t", "--temperature", type=bounded(0.0, 2.0, float), default=0.2, metavar="T",
                   help="sampling temperature (0-2, default 0.2; 0 is deterministic)")
    p.add_argument("-m", "--max-len", type=bounded(20, 200, int), default=72, metavar="M",
                   help="longest subject line in characters (20-200, default 72)")
    p.add_argument("--body", action="store_true",
                   help="allow a short body: a blank line and at most 3 lines (default: off, subject only)")
    p.add_argument("--model", default=os.environ.get("COMMIT_MSG_MODEL", DEFAULT_MODEL),
                   help="model id or directory for mlx-lm (default: $COMMIT_MSG_MODEL or " + DEFAULT_MODEL + ")")
    p.add_argument("--python", default=os.environ.get("COMMIT_MSG_PYTHON", sys.executable or "python3"),
                   help="interpreter that has mlx-lm (default: $COMMIT_MSG_PYTHON, else the interpreter running "
                        "this tool, which is the dev shell's python3 inside `nix develop`)")
    p.add_argument("--timeout", type=bounded(1, 3600, int), default=180, metavar="SECONDS",
                   help="limit for each model run, load included; a retry starts a new run (1-3600, default 180)")
    p.add_argument("--seed", type=bounded(0, 2 ** 31, int), default=0, help="sampling seed (default 0)")
    p.add_argument("--lasp", default=None, metavar="BINARY",
                   help="lasp binary for repomap (default: $LASP, .repomap.toml, or lasp on PATH)")
    p.add_argument("--impact-budget", type=bounded(0, 100000, int), default=600, metavar="TOKENS",
                   help="token budget of the impact report (default 600)")
    p.add_argument("--map-budget", type=bounded(0, 100000, int), default=600, metavar="TOKENS",
                   help="token budget of the repo map (default 600)")
    p.add_argument("--labels-budget", type=bounded(0, 100000, int), default=300, metavar="TOKENS",
                   help="token budget of the repo labels, about 4 bytes each (default 300)")
    p.add_argument("--diff-bytes", type=bounded(0, 10 ** 7, int), default=6000, metavar="BYTES",
                   help="bytes of the diff given to the model (default 6000)")
    p.add_argument("--dump-prompt", action="store_true",
                   help="print the size of each input and the exact prompt to stderr before the model runs")
    return p


def dump_prompt(ctx, args):
    """To stderr: the size of each input and the exact chat messages of the first request."""
    sizes = ["%s=%d bytes" % (k, len(ctx[k].encode("utf-8"))) for k in ("labels", "map", "impact", "diff")]
    eprint("commit_msg: inputs: history=%d messages, %s" % (len(ctx["history"]), ", ".join(sizes)))
    for m in build_messages(ctx, args.max_len, args.body):
        eprint("----- %s -----\n%s" % (m["role"], m["content"]))
    eprint("----- end of prompt -----")
def main(argv, generate=None, gather_fn=None, cwd=None):
    """generate(req, args) -> text and gather_fn(args, cwd) -> ctx are replaceable for tests."""
    args = make_parser().parse_args(argv)
    try:
        ctx = (gather_fn or gather)(args, cwd or os.getcwd())
        if args.dump_prompt:
            dump_prompt(ctx, args)
        msg = generate_with_retry(generate or run_mlx, ctx, args)
    except Failure as e:
        eprint("commit_msg: error: %s" % e)
        return 2
    sys.stdout.write(msg + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
