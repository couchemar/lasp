#!/usr/bin/env python3
"""Commit message writer: the type and scope come from rules, a local MLX model writes the text after them.
Inputs: facts derived from the diff (files, A/M/D, line counts, changed names, imports, CHANGELOG entries), a
bounded diff excerpt, the repomap impact report for code changes, and few-shot examples from the repository's history.
stdout is the message only; diagnostics go to stderr. Exit 0 on success, 2 on a usage error or a tool failure.
Rules, facts and validation: tools/commit_msg_facts.py. Not part of LASP. Not part of `zig build test`.
Full usage: --help. Unit tests: tools/commit_msg_test.py.
"""
import argparse
import json
import os
import re
import subprocess
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import commit_msg_facts as facts_mod  # noqa: E402
DEFAULT_MODEL = "mlx-community/Qwen2.5-1.5B-Instruct-4bit"
POOL_COMMITS = 200
POOL_MAX_FILES = facts_mod.MAX_FILES
MAX_SOURCE_BYTES = 1048576
HELP_EPILOG = """\
What M is: the longest allowed subject line (first line), in characters (default 72), prefix included. With --body
the message may add a blank line and at most 3 body lines of at most 72 characters; without it only the subject is printed.
Change: the staged changes (git diff --cached). If nothing is staged, the working tree against HEAD, with a note
on stderr. Untracked files are not in the diff.
Type (rules, never the model), first match wins:
  1. every changed file is documentation                    -> docs
  2. the diff adds a CHANGELOG [Unreleased] entry           -> Added feat, Fixed or Security fix, other sections refactor
  3. only tests (and docs) changed                          -> refactor when definitions or more lines were removed, else test
  4. otherwise, no CHANGELOG entry                          -> feat when files or definitions were added and none removed, else refactor
Prefix and scope: the message gets 'type: ' only when one of the newest 5 commit subjects has such a prefix, and
'(scope)' only when at least half of the prefixed subjects among the last --commits N have one. The scope is one word,
never a path: 'test' for a tests-only change, else the directory component (below src, lib, ...) shared by all changed
code files, else none. The model writes only the text after the prefix.
Facts: changed files with A/M/D and line counts, whether all are tests or docs, definitions and tests added, removed
and modified per file (lasp on the old and new file, with the grammars of .repomap.toml), imports added and removed, the
CHANGELOG lines the diff adds, then a diff excerpt (--diff-bytes) that prefers hunks around changed names and puts
import-only hunks last. The repomap impact report is added for changes that touch non-test code.
Examples: --shots K (default 3) older commits of this repository as few-shot pairs, the K nearest to this change by the
repomap static embedding (changed paths plus CHANGELOG text) when numpy, tokenizers and the model of
`repomap.sh embed --fetch-model` are available, else the K most recent.
Check: the text must be non-empty, the subject within M characters, carry no type prefix of its own, and name no path
or identifier that is absent from the facts, the diff excerpt and the impact report. A rejected text is retried once
with the reason. If the retry is only too long, it is cut at the last word boundary; any other second rejection
prints a rules-only draft (CHANGELOG entry, else the changed names) with a note on stderr.
Model: --model is a Hugging Face id or a local directory, run with mlx-lm in a child process of --python. Run the
tool inside `nix develop` on aarch64-darwin (Apple Silicon): the dev shell's python3 has mlx (with Metal) and
mlx-lm and is the default --python.
The model files come from the Hugging Face cache (HF_HOME; downloaded on first use). This tool installs and stores
neither. Without mlx-lm it exits 2 with one stderr line.
Environment: COMMIT_MSG_PYTHON (--python), COMMIT_MSG_MODEL (--model), LASP (lasp binary for repomap), HF_HOME,
REPOMAP_MODEL_DIR (static embedding).
Exit codes:
  0  message printed
  2  usage error, not a git repository, no changes, repomap failure, model failure or timeout
Examples:
  git add -p && tools/commit_msg.sh | git commit -F -
  tools/commit_msg.sh --commits 12 --temperature 0 --max-len 60
  tools/commit_msg.sh --dump-prompt
  nix develop --command tools/commit_msg.sh --model mlx-community/Qwen2.5-3B-Instruct-4bit
"""
SYSTEM = (
    "You write the text of a git commit subject. You get facts about the current change, derived by tools from the "
    "diff (they are correct), a diff excerpt, and earlier examples from the same repository.\n"
    "Rules:\n"
    "- {prefix}\n"
    "- Text: one line, at most {m} characters, imperative English (Add, Fix, Remove, Replace, Use), no trailing period.\n"
    "- Say what the facts say happened: names under 'removed' were removed, names under 'added' were added. An import "
    "that is added is not a new module, it is a dependency of the changed code. Names under 'Now called more often' "
    "are what the changed code uses now, often instead of the removed names.\n"
    "- Use only names and paths that appear in the input. Never invent names. Do not put a path or scope in front.\n"
    "- {body}\n"
    "- Output the text and nothing else: no quotes, no code fences, no explanation."
)
PREFIX_ON = "The tool adds the prefix '{prefix}' in front of your text. Do not write a type or a scope."
PREFIX_OFF = "Do not write a type prefix such as 'feat:' or a scope."
BODY_ON = "After the subject you may add a blank line and at most 3 short body lines (at most 72 characters each)."
BODY_OFF = "Output the subject line only, no body."
BODY_LINES = 3
BODY_WIDTH = 72
DEFAULT_TEST_GLOBS = ("*_test.*", "test_*", "*.test.*", "*_spec.*", "tests/*", "test/*")
clip = facts_mod.clip


class Failure(Exception):
    """A tool failure: printed as one stderr line, exit 2."""


def eprint(msg):
    print(msg, file=sys.stderr)


def tokens_to_bytes(tokens):
    return tokens * 4


def text_budget(ctx, max_len):
    return max(10, max_len - len(ctx["prefix"]))


def build_messages(ctx, max_len, body):
    """The chat messages for one request. ctx keys: facts_text, diff, impact (strings), examples (list of
    (input, output) pairs), prefix (string, may be empty)."""
    prefix = ctx["prefix"]
    system = SYSTEM.format(m=text_budget(ctx, max_len), body=BODY_ON if body else BODY_OFF,
                           prefix=PREFIX_ON.format(prefix=prefix) if prefix else PREFIX_OFF)
    messages = [{"role": "system", "content": system}]
    for inp, out in ctx["examples"]:
        messages.append({"role": "user", "content": inp + "\n\nWrite the commit subject text."})
        messages.append({"role": "assistant", "content": out})
    parts = ["Facts about the change:\n" + ctx["facts_text"].rstrip()]
    for title, key in (("Diff excerpt", "diff"), ("Impact report", "impact")):
        if ctx[key].strip():
            parts.append("%s:\n%s" % (title, ctx[key].rstrip()))
    draft = facts_mod.rules_draft(ctx["facts"], text_budget(ctx, max_len))
    if draft:
        parts.append("Draft from the facts (improve the wording, keep the names):\n" + draft)
    parts.append("Write the commit subject text for the change.")
    messages.append({"role": "user", "content": "\n\n".join(parts)})
    return messages


def context_text(ctx):
    """Everything the model may name: the facts, the diff excerpt and the impact report."""
    return "\n".join([ctx["facts_text"], ctx["diff"], ctx["impact"]])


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


def compose(ctx, text):
    """The final message: the rule prefix, then the text (its case fitted to the prefix style)."""
    lines = text.split("\n")
    lines[0] = ctx["prefix"] + facts_mod.fit_case(lines[0], bool(ctx["prefix"]))
    return "\n".join(lines)


def check(text, limit, allowed, prefixed=False):
    """Problems with the model's text (no prefix), as a list of strings (empty list: accepted)."""
    if not text.strip():
        return ["the message is empty"]
    problems = []
    lines = text.split("\n")
    if facts_mod.split_subject(lines[0])[0]:
        problems.append("the text starts with a type prefix; the tool adds the type and scope")
    if len(lines[0]) > limit:
        problems.append("the text has %d characters, the limit is %d" % (len(lines[0]), limit))
    for ln in lines[1:]:
        if len(ln) > BODY_WIDTH:
            problems.append("a body line has more than %d characters" % BODY_WIDTH)
            break
    invented = facts_mod.unknown_identifiers(text, allowed)
    if invented:
        problems.append("it names paths or identifiers that are not in the facts: " + ", ".join(invented))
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
    """Ask for the text; on a rejected one, ask once more with the reason. A second rejection gives the rules-only
    draft. Returns the final message (prefix and text)."""
    messages = build_messages(ctx, args.max_len, args.body)
    allowed = context_text(ctx)
    limit = text_budget(ctx, args.max_len)
    max_tokens = 200 if args.body else 80
    last = []
    for attempt in range(2):
        req = {"model": args.model, "messages": messages, "temperature": args.temperature,
               "max_tokens": max_tokens, "seed": args.seed + attempt}
        raw = generate(req, args)
        text = extract(raw, args.body)
        last = check(text, limit, allowed)
        if not last:
            return compose(ctx, text)
        eprint("commit_msg: attempt %d rejected (%s): %r" % (attempt + 1, "; ".join(last), text.split("\n")[0]))
        if attempt == 1 and text.strip():
            cut = shorten(text, limit)
            if cut and not check(cut, limit, allowed):
                eprint("commit_msg: subject cut to %d characters at a word boundary" % len(cut.split("\n")[0]))
                return compose(ctx, cut)
        messages = messages + [
            {"role": "assistant", "content": raw.strip() or "(empty)"},
            {"role": "user", "content": "Rejected: %s. Write the text again, at most %d characters, without type or "
                                        "scope, naming only things in the facts." % ("; ".join(last), limit)},
        ]
    eprint("commit_msg: the model produced no acceptable text after one retry (%s); using the rules-only draft"
           % "; ".join(last))
    return compose(ctx, facts_mod.rules_draft(ctx["facts"], limit) or "Update files")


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


def run_cmd(cmd, cwd, what, input_text=None):
    try:
        p = subprocess.run(cmd, cwd=cwd, input=input_text, stdin=None if input_text is not None else subprocess.DEVNULL,
                           capture_output=True, text=True, errors="replace")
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


class Repo:
    """What the facts need from the repository: test-file rule, per-file lasp parser, static embedding.
    Every part degrades to 'unknown' with one stderr note instead of failing."""

    def __init__(self, root, args):
        self.root = root
        self.cfg = None
        self.gset = []
        self.lasp = None
        self.rm = None
        try:
            import repomap as rm
            cfg_path = os.path.join(root, ".repomap.toml")
            self.cfg = rm.load_config(cfg_path) if os.path.isfile(cfg_path) else rm.Config()
            self.gset = rm.load_grammar_set(root, self.cfg)
            self.lasp = rm.resolve_lasp(args.lasp, os.environ, self.cfg, root)
            self.rm = rm
        except (Exception, SystemExit) as e:
            eprint("commit_msg: note: no changed names (repomap setup failed: %s)" % (e if str(e) else type(e).__name__))

    def is_test(self, path):
        globs = list(getattr(getattr(self.cfg, "tests", None), "files", None) or []) or list(DEFAULT_TEST_GLOBS)
        import fnmatch
        return any(fnmatch.fnmatchcase(os.path.basename(path) if "/" not in g else path, g) for g in globs)

    def parser_for(self, path):
        """parse(src) -> events, or None for a path no grammar covers; the function itself is None then."""
        if self.rm is None:
            return None
        matched = self.rm.grammars_for(path, self.gset)
        if not matched:
            return None

        def parse(src):
            merged, seen = [], set()
            for g in matched:
                p = run_cmd([self.lasp, "parse", "-", "-g", g.path, "--jsonl"], self.root, "lasp", src)
                if p.returncode != 0:
                    return None
                for ln in p.stdout.splitlines():
                    try:
                        ev = json.loads(ln)
                    except ValueError:
                        continue
                    key = (ev.get("start"), ev.get("type"), ev.get("name"))
                    if key not in seen:
                        seen.add(key)
                        merged.append(ev)
            return merged
        return parse

    def embedder(self):
        """texts -> list of unit vectors, or None when the static embedding is unavailable."""
        if self.rm is None:
            return None
        try:
            import repomap_embed as emb
            d = self.rm._resolve_model_dir(self.cfg, self.root)
            if not os.path.isfile(os.path.join(d, "model.safetensors")):
                return None
            model = emb.StaticModel(d)
            return lambda texts: model.encode(texts).tolist()
        except Exception:
            return None


def file_facts(root, repo, rev_args, staged, status, path, old_path, counts):
    """The per-file facts: status, path, line counts, kind and changed names."""
    a, r = counts.get(path, (0, 0))
    entry = {"status": status, "path": path, "old_path": old_path, "added": a, "removed": r,
             "kind": facts_mod.file_kind(path, repo.is_test),
             "names": {"added": [], "removed": [], "modified": [], "tests_added": [], "tests_removed": []}}
    parse = repo.parser_for(path)
    if parse is None:
        return entry
    old = ""
    if status != "A":
        rc, out = git_text(root, ["show", "HEAD:" + (old_path or path)])
        old = out if rc == 0 else ""
    new = ""
    if status != "D":
        if staged:
            rc, out = git_text(root, ["show", ":" + path])
            new = out if rc == 0 else ""
        else:
            try:
                with open(os.path.join(root, path), encoding="utf-8", errors="replace") as f:
                    new = f.read()
            except OSError:
                new = ""
    if max(len(old), len(new)) > MAX_SOURCE_BYTES:
        return entry
    entry["names"] = facts_mod.name_changes(old, new, parse)
    return entry


def changelog_entries(root, staged):
    old_rc, old = git_text(root, ["show", "HEAD:" + facts_mod.CHANGELOG])
    if staged:
        new_rc, new = git_text(root, ["show", ":" + facts_mod.CHANGELOG])
    else:
        new_rc, new = 1, ""
        try:
            with open(os.path.join(root, facts_mod.CHANGELOG), encoding="utf-8", errors="replace") as f:
                new_rc, new = 0, f.read()
        except OSError:
            pass
    return facts_mod.added_entries(old if old_rc == 0 else "", new if new_rc == 0 else "")


def history_pool(root):
    """[(subject, [(status, path)])] of the last POOL_COMMITS commits that have 1 to POOL_MAX_FILES files."""
    rc, log = git_text(root, ["log", "-n", str(POOL_COMMITS), "--no-merges", "--name-status", "--format=%x01%s"])
    if rc != 0:
        return []
    pool = []
    for chunk in log.split("\x01")[1:]:
        subject, _, rest = chunk.partition("\n")
        files = [(s, p) for s, p, _ in facts_mod.parse_name_status(rest)]
        if subject.strip() and 0 < len(files) <= POOL_MAX_FILES:
            pool.append((subject.strip(), files))
    return pool


def pick_examples(pool, target_files, entries, shots, prefixed, embed):
    """[(input, output)] for the few-shot: nearest older commits by static embedding, else the most recent. The most
    similar example comes last. The output is the text after the prefix when the style is prefixed."""
    if shots <= 0 or not pool:
        return []
    idx = None
    if embed is not None:
        try:
            vecs = embed([facts_mod.embed_text(f) for _, f in pool] + [facts_mod.embed_text(target_files, entries)])
            idx = facts_mod.nearest(vecs[-1], vecs[:-1], shots)
        except Exception as e:
            eprint("commit_msg: note: embedding failed (%s); using the most recent commits" % e)
    if idx is None:
        idx = list(range(min(shots, len(pool))))[::-1]
    out = []
    for i in idx:
        subject, files = pool[i]
        text = facts_mod.split_subject(subject)[2] if prefixed else subject
        out.append((facts_mod.example_input(files), text))
    return out


def assemble(facts, diff_text, impact, examples, history, args):
    """The prompt context from facts and raw inputs (pure)."""
    prefixed, scoped = facts_mod.history_style(history)
    prefix = ""
    if prefixed:
        scope = facts["scope"] if scoped else None
        prefix = "%s(%s): " % (facts["type"], scope) if scope else "%s: " % facts["type"]
    return {"facts": facts, "facts_text": facts_mod.render_facts(facts),
            "diff": facts_mod.diff_excerpt(diff_text, facts_mod.all_names(facts), args.diff_bytes),
            "impact": impact, "examples": examples, "prefix": prefix, "history": history}


def gather(args, cwd):
    """Collect the inputs and derive the facts. Failure: Failure."""
    rc, top = git_text(cwd, ["rev-parse", "--show-toplevel"])
    if rc != 0:
        raise Failure("not a git repository")
    root = top.strip()
    rev = ["--cached"]
    staged = True
    _, diff = git_text(root, ["diff", "--cached", "--no-color", "--no-ext-diff"])
    if not diff.strip():
        rc, diff = git_text(root, ["diff", "HEAD", "--no-color", "--no-ext-diff"])
        if rc != 0:
            raise Failure("git diff HEAD failed (does the repository have a commit?)")
        if not diff.strip():
            raise Failure("no changes: nothing is staged and the working tree matches HEAD")
        eprint("commit_msg: nothing staged; using the working tree against HEAD")
        rev, staged = ["HEAD"], False
    _, ns = git_text(root, ["diff"] + rev + ["--name-status", "--no-ext-diff"])
    _, numstat = git_text(root, ["diff"] + rev + ["--numstat", "--no-ext-diff"])
    counts = facts_mod.parse_numstat(numstat)
    repo = Repo(root, args)
    files = [file_facts(root, repo, rev, staged, s, p, o, counts) for s, p, o in facts_mod.parse_name_status(ns)]
    entries = changelog_entries(root, staged) if any(f["path"] == facts_mod.CHANGELOG for f in files) else []
    facts = facts_mod.build_facts(files, facts_mod.diff_imports(diff), entries, facts_mod.call_delta(diff))
    history = []
    if args.commits > 0:
        rc, log = git_text(root, ["log", "-n", str(args.commits), "--format=%B%x00"])
        if rc == 0:
            history = [clip(m.strip(), 400) for m in log.split("\x00") if m.strip()]
    prefixed, _ = facts_mod.history_style(history)
    pool = history_pool(root) if args.shots > 0 else []
    embed = repo.embedder() if pool else None
    if pool and embed is None:
        eprint("commit_msg: note: no static embedding; few-shot examples are the most recent commits")
    examples = pick_examples(pool, [(f["status"], f["path"]) for f in files], entries, args.shots, prefixed, embed)
    impact = ""
    if any(f["kind"] == "code" for f in files):
        impact = clip(repomap(root, args, "impact", ["--budget", str(args.impact_budget)]), tokens_to_bytes(args.impact_budget))
    return assemble(facts, diff, impact, examples, history, args)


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
               description="Write the commit message for the current change: rules decide type and scope, a local "
                           "MLX model writes the text. stdout is the message only, so "
                           "`commit_msg.sh | git commit -F -` works.",
               epilog=HELP_EPILOG)
    p.add_argument("-n", "--commits", type=bounded(0, 200, int), default=8, metavar="N",
                   help="recent commit messages that decide prefix and scope style (0-200, default 8; 0: no prefix)")
    p.add_argument("-t", "--temperature", type=bounded(0.0, 2.0, float), default=0.2, metavar="T",
                   help="sampling temperature (0-2, default 0.2; 0 is deterministic)")
    p.add_argument("-m", "--max-len", type=bounded(20, 200, int), default=72, metavar="M",
                   help="longest subject line in characters, prefix included (20-200, default 72)")
    p.add_argument("--shots", type=bounded(0, 10, int), default=3, metavar="K",
                   help="few-shot examples from the repository history (0-10, default 3; 0: none)")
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
                   help="token budget of the impact report, used for code changes (default 600)")
    p.add_argument("--diff-bytes", type=bounded(0, 10 ** 7, int), default=6000, metavar="BYTES",
                   help="bytes of the diff excerpt given to the model (default 6000)")
    p.add_argument("--dump-prompt", action="store_true",
                   help="print the derived type, prefix, input sizes and the exact prompt to stderr before the model runs")
    return p


def dump_prompt(ctx, args):
    """To stderr: the derived type and prefix, the size of each input and the exact chat messages of the first request."""
    f = ctx["facts"]
    sizes = ["%s=%d bytes" % (k, len(ctx[k].encode("utf-8"))) for k in ("facts_text", "impact", "diff")]
    eprint("commit_msg: type=%s (%s), scope=%s, prefix=%r" % (f["type"], f["rule"], f["scope"], ctx["prefix"]))
    eprint("commit_msg: inputs: history=%d messages, examples=%d, %s"
           % (len(ctx["history"]), len(ctx["examples"]), ", ".join(sizes)))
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
