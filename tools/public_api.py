#!/usr/bin/env python3
"""Public-API listing with docstrings and an optional call tree (see public_api.sh).
Interpretation of --depth N (N >= 0, default 0): call-tree depth. For every
public function the report prints its docstring; with N >= 1 it also prints
the functions it calls (depth 1 = direct callees), then the functions those
call, down to N levels. Only functions defined in the scanned tree are shown
(std and builtins are skipped), each with its definition site file:line. A
callee already on the current branch is marked (recursive) and not expanded.
Public function: a `pub_function` event of the Zig grammar, plus a `function`
event whose line prefix is `pub` followed by modifiers (inline, noinline,
export, extern), because the grammar's `pub fn` pattern misses those forms.
This includes `pub fn` inside struct/enum/union bodies. The name printed is
the plain function name, not container-qualified (the grammar gives no cheap
and correct container name).
Docstring: taken from LASP's token stream (`parse --tokens --jsonl`), not
from text scanning. It is the maximal run of consecutive `comment` tokens that
start their line and begin with `///` (not `////`), ending on the line right
above the function line; `///` and one following space are removed. A `///`
inside a string literal is no comment token, so it is never a docstring. A
leading run of `//!` comment tokens from line 1 is the module header.
(Grammar patterns cannot match comments: the engine drops them, see
docs/backlog.md.)
Call attribution (shared rule of reachable.py): a call belongs to the nearest
preceding start among function definitions and top-level declarations
(tests/fixtures/grammars/zig_toplevel.toml); a call after a top-level
declaration start is file-level code and belongs to no function. Test files
(tools/test_files.inc, via the environment) and `test` blocks are skipped.
Limits: name-based. Same-name functions in different files are conflated (one
graph node per name; the callee line shows the first site and a `+N` count),
method-style calls count under the method name, and a body-less extern
declaration owns the calls up to the next definition start.
"""
import glob
import json
import os
import re
import subprocess
import sys
from bisect import bisect_right
from collections import defaultdict

ZIG_GRAMMAR = "examples/grammars/zig.toml"
TEST_BLOCK_GRAMMAR = "tests/fixtures/grammars/zig_test_blocks.toml"
TOPLEVEL_GRAMMAR = "tests/fixtures/grammars/zig_toplevel.toml"
DEF_TYPES = {"function", "pub_function"}
PUB_PREFIX = re.compile(rb'^\s*pub\s+((inline|noinline|export|extern(\s+"[^"]*")?)\s+)*$')


def run(lasp, args):
    cmd = [lasp] + args
    try:
        p = subprocess.run(cmd, capture_output=True)
    except OSError as e:
        print("error: failed to run: %s (%s)" % (" ".join(cmd), e), file=sys.stderr)
        sys.exit(2)
    if p.returncode != 0:
        print("error: command failed (exit %d): %s" % (p.returncode, " ".join(cmd)), file=sys.stderr)
        sys.exit(2)
    return [json.loads(line) for line in p.stdout.decode("utf-8", "replace").splitlines() if line.strip()]


def comment_lines(lasp, f, src):
    """Line number -> comment text, for `comment` tokens that start their line.
    The tokenizer decides what a comment is, so `///` inside a string literal
    never appears here."""
    out = {}
    for t in run(lasp, ["parse", f, "-g", ZIG_GRAMMAR, "--tokens", "--jsonl"]):
        if t.get("type") != "comment":
            continue
        ls = src.rfind(b"\n", 0, t["start"]) + 1
        if src[ls:t["start"]].strip() == b"":
            out[t["line"]] = src[t["start"]:t["end"]].decode("utf-8", "replace")
    return out


def strip_prefix(text, prefix):
    body = text[len(prefix):]
    return body[1:] if body.startswith(" ") else body


def is_doc(text):
    return text.startswith("///") and not text.startswith("////")


def docstring(comments, line_no):
    """Consecutive `///` comment tokens ending on the line above line_no."""
    out = []
    i = line_no - 1
    while i in comments and is_doc(comments[i]):
        out.append(strip_prefix(comments[i], "///"))
        i -= 1
    out.reverse()
    return out


def module_header(comments):
    """Leading `//!` comment tokens from line 1."""
    out = []
    i = 1
    while i in comments and comments[i].startswith("//!"):
        out.append(strip_prefix(comments[i], "//!"))
        i += 1
    return out


def main():
    lasp = sys.argv[1]
    depth = int(sys.argv[2])
    scan_glob = os.environ.get("SCAN_GLOB", "src/**/*.zig")
    test_suffixes = tuple(os.environ["TEST_FILE_SUFFIXES"].split())
    test_names = set(os.environ["TEST_FILE_NAMES"].split())
    files = sorted(f for f in glob.glob(scan_glob, recursive=True)
                   if not (os.path.basename(f).endswith(test_suffixes) or os.path.basename(f) in test_names))
    if not files:
        print("error: no files match %s" % scan_glob, file=sys.stderr)
        return 2
    defs = defaultdict(list)    # name -> [(file, line)]
    edges = defaultdict(list)   # caller name -> callee names, first-occurrence order
    publics = []                # (file, header lines, [(line, name, doc lines)])
    for f in files:
        with open(f, "rb") as fh:
            src = fh.read()
        comments = comment_lines(lasp, f, src)
        regions = sorted((e["start"], e["body_end"]) for e in run(lasp, ["parse", f, "-g", TEST_BLOCK_GRAMMAR, "--jsonl"]) if "body_end" in e)
        rstarts = [r[0] for r in regions]

        def in_test(pos):
            i = bisect_right(rstarts, pos) - 1
            return i >= 0 and regions[i][1] > pos

        file_defs = []
        file_pubs = []
        events = run(lasp, ["parse", f, "-g", ZIG_GRAMMAR, "--jsonl"])
        for e in events:
            if e.get("type") in DEF_TYPES and "name" in e and not in_test(e["start"]):
                file_defs.append((e["start"], e["name"]))
                defs[e["name"]].append((f, e["line"]))
                is_pub = e["type"] == "pub_function"
                if not is_pub:
                    ls = src.rfind(b"\n", 0, e["start"]) + 1
                    is_pub = PUB_PREFIX.match(src[ls:e["start"]]) is not None
                if is_pub:
                    file_pubs.append((e["line"], e["name"], docstring(comments, e["line"])))
        for e in run(lasp, ["parse", f, "-g", TOPLEVEL_GRAMMAR, "--jsonl"]):
            if not in_test(e["start"]):
                file_defs.append((e["start"], None))
        file_defs.sort(key=lambda d: (d[0], d[1] or ""))
        dstarts = [d[0] for d in file_defs]
        for e in events:
            if e.get("type") != "call" or in_test(e["start"]):
                continue
            i = bisect_right(dstarts, e["start"]) - 1
            if i < 0 or file_defs[i][1] is None:
                continue
            caller = file_defs[i][1]
            if e["callee"] not in edges[caller]:
                edges[caller].append(e["callee"])
        if file_pubs:
            publics.append((f, module_header(comments), file_pubs))

    def site(name):
        sites = sorted(defs[name])
        s = "%s:%d" % sites[0]
        return s + (" +%d" % (len(sites) - 1) if len(sites) > 1 else "")

    def tree(name, level, branch, indent, out):
        for callee in edges.get(name, ()):
            if callee not in defs:
                continue
            if callee in branch:
                out.append("%s-> %s  %s (recursive)" % (indent, callee, site(callee)))
                continue
            out.append("%s-> %s  %s" % (indent, callee, site(callee)))
            if level < depth:
                tree(callee, level + 1, branch | {callee}, indent + "  ", out)

    out = []
    for f, header, pubs in publics:
        out.append(f)
        for h in header:
            out.append(("  //! " + h).rstrip())
        for line, name, doc in pubs:
            out.append("  %s  (line %d)" % (name, line))
            if doc:
                for d in doc:
                    out.append(("    " + d).rstrip())
            else:
                out.append("    (no docstring)")
            if depth > 0:
                tree(name, 1, {name}, "    ", out)
    sys.stdout.write("\n".join(out) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
