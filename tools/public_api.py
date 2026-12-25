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
Docstring: the `doc` field of the event, attached by the Zig grammar's
`[[patterns.leading_comment]]` tables (the run of `///` lines directly above
the definition, prefix and one space removed, lines joined with a newline). A
`///` inside a string literal is no comment token, so it is never a
docstring. The module header is the run of `module_doc` tokens (`//!`) from
line 1, read from `parse --tokens --jsonl --node module_doc`.
Call attribution (shared rule of reachable.py): a call belongs to the nearest
preceding start among function definitions and top-level declarations
(tools/grammars/zig_toplevel.toml); a call after a top-level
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
import sys
from collections import defaultdict
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lasp_toolkit as tk

ZIG_GRAMMAR = "examples/grammars/zig.toml"
TEST_BLOCK_GRAMMAR = "tools/grammars/zig_test_blocks.toml"
TOPLEVEL_GRAMMAR = "tools/grammars/zig_toplevel.toml"
DEF_TYPES = {"function", "pub_function"}
PUB_PREFIX = re.compile(rb'^\s*pub\s+((inline|noinline|export|extern(\s+"[^"]*")?)\s+)*$')




def strip_prefix(text, prefix):
    body = text[len(prefix):]
    return body[1:] if body.startswith(" ") else body


def module_header(lasp, f, src):
    """The run of `module_doc` tokens (`//!`) on consecutive lines from line 1."""
    lines = {}
    for t in tk.run(lasp, ["parse", f, "-g", ZIG_GRAMMAR, "--tokens", "--jsonl", "--node", "module_doc"]):
        lines[t["line"]] = src[t["start"]:t["end"]].decode("utf-8", "replace").rstrip("\r")
    out = []
    i = 1
    while i in lines:
        out.append(strip_prefix(lines[i], "//!"))
        i += 1
    return out


def main():
    lasp = sys.argv[1]
    depth = int(sys.argv[2])
    scan_glob = os.environ.get("SCAN_GLOB", "src/**/*.zig")
    files = sorted(f for f in glob.glob(scan_glob, recursive=True)
                   if not tk.is_test_file(f))
    if not files:
        print("error: no files match %s" % scan_glob, file=sys.stderr)
        return 2
    defs = defaultdict(list)    # name -> [(file, line)]
    edges = defaultdict(list)   # caller name -> callee names, first-occurrence order
    publics = []                # (file, header lines, [(line, name, doc lines)])
    for f in files:
        with open(f, "rb") as fh:
            src = fh.read()
        regions = tk.load_test_regions(lasp, f, TEST_BLOCK_GRAMMAR)
        in_test = tk.make_in_test(regions, False)

        file_defs = []
        file_pubs = []
        events = tk.run(lasp, ["parse", f, "-g", ZIG_GRAMMAR, "--jsonl"])
        for e in events:
            if e.get("type") in DEF_TYPES and "name" in e and not in_test(e["start"]):
                file_defs.append((e["start"], e["name"]))
                defs[e["name"]].append((f, e["line"]))
                is_pub = e["type"] == "pub_function"
                if not is_pub:
                    ls = src.rfind(b"\n", 0, e["start"]) + 1
                    is_pub = PUB_PREFIX.match(src[ls:e["start"]]) is not None
                if is_pub:
                    doc = e.get("doc")
                    file_pubs.append((e["line"], e["name"], doc.split("\n") if doc is not None else []))
        for e in tk.run(lasp, ["parse", f, "-g", TOPLEVEL_GRAMMAR, "--jsonl"]):
            if not in_test(e["start"]):
                file_defs.append((e["start"], None))
        file_defs.sort(key=lambda d: (d[0], d[1] or ""))
        attribute = tk.make_attributor(file_defs)
        for e in events:
            if e.get("type") != "call" or in_test(e["start"]):
                continue
            caller = attribute(e["start"])
            if caller is None:
                continue
            if e["callee"] not in edges[caller]:
                edges[caller].append(e["callee"])
        if file_pubs:
            publics.append((f, module_header(lasp, f, src), file_pubs))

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
