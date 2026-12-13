#!/usr/bin/env python3
"""Transitive-reachability report for LASP's own src/ (see reachable.sh).

Graph (name-based, like the other reports): an edge A to B when an identifier
token naming a defined function B occurs inside A's body (references count,
not only calls, so value uses are edges too). Roots are main and every
defined name mentioned in tests (test blocks in production files and whole
test files; the test-file list comes from tools/test_files.inc through the
environment). Each identifier belongs to the nearest preceding start among
function definitions and top-level declarations (column-0 const/var and
comptime blocks, from the top-level grammar): after a function start it is an
edge from that function, wherever the function's grammar extent ended; after
a top-level declaration it is a file-level reference and a root. A
breadth-first walk from the roots marks the reachable set; every other
production definition is reported.

Limits: same-name collisions are conflated (one graph node per name) and
method-style references count under the method name.
"""
import glob
import json
import os
import subprocess
import sys
from bisect import bisect_right
from collections import defaultdict, deque

ZIG_GRAMMAR = "examples/grammars/zig.toml"
TEST_BLOCK_GRAMMAR = "tests/fixtures/grammars/zig_test_blocks.toml"
TOPLEVEL_GRAMMAR = "tests/fixtures/grammars/zig_toplevel.toml"
SCAN_GLOB = "src/**/*.zig"
DEF_TYPES = {"function", "pub_function"}
ROOTS = {"main"}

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
    out = []
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        if line.strip():
            out.append(json.loads(line))
    return out


def main():
    lasp = sys.argv[1] if len(sys.argv) > 1 else ".bin/lasp"
    if not (os.path.isfile(lasp) and os.access(lasp, os.X_OK)):
        print("error: LASP binary not found or not executable: %s" % lasp, file=sys.stderr)
        return 2
    test_suffixes = tuple(os.environ["TEST_FILE_SUFFIXES"].split())
    test_names = set(os.environ["TEST_FILE_NAMES"].split())

    def is_test_file(f):
        base = os.path.basename(f)
        return base.endswith(test_suffixes) or base in test_names

    files = sorted(glob.glob(SCAN_GLOB, recursive=True))
    if not files:
        print("error: no files match %s" % SCAN_GLOB, file=sys.stderr)
        return 2

    defs = defaultdict(list)
    edges = defaultdict(set)
    mentions_prod = defaultdict(int)
    mentions_test = defaultdict(int)
    file_roots = set()
    for f in files:
        with open(f, "rb") as fh:
            src = fh.read()
        file_is_test = is_test_file(f)
        if file_is_test:
            regions = []
        else:
            regions = sorted((e["start"], e["body_end"]) for e in run(lasp, ["parse", f, "-g", TEST_BLOCK_GRAMMAR, "--jsonl"]) if "body_end" in e)
        starts = [r[0] for r in regions]
        ends = [r[1] for r in regions]

        def in_test(pos):
            if file_is_test:
                return True
            i = bisect_right(starts, pos) - 1
            return i >= 0 and ends[i] > pos

        file_defs = []
        if not file_is_test:
            for e in run(lasp, ["parse", f, "-g", ZIG_GRAMMAR, "--jsonl"]):
                if e.get("type") in DEF_TYPES and "name" in e and not in_test(e["start"]):
                    file_defs.append((e["start"], e["name"]))
                    defs[e["name"]].append((f, e["line"]))
            for e in run(lasp, ["parse", f, "-g", TOPLEVEL_GRAMMAR, "--jsonl"]):
                if not in_test(e["start"]):
                    file_defs.append((e["start"], None))
        file_defs.sort()
        def_starts = [d[0] for d in file_defs]

        def enclosing_def(pos):
            # Nearest preceding start wins: a function start gives an edge
            # source, a top-level declaration start (name None) a root region.
            # Grammar extent ends are not used: a return-type struct brace
            # can end an extent early.
            i = bisect_right(def_starts, pos) - 1
            return file_defs[i] if i >= 0 else None

        for t in run(lasp, ["parse", f, "--jsonl"]):
            if t.get("type") != "identifier":
                continue
            name = src[t["start"]:t["end"]].decode("utf-8", "replace")
            if in_test(t["start"]):
                mentions_test[name] += 1
            else:
                mentions_prod[name] += 1
                caller = enclosing_def(t["start"])
                if caller is None or caller[1] is None:
                    # File-level code (initializers, comptime blocks): root.
                    file_roots.add(name)
                elif caller[1] != name:
                    edges[caller[1]].add(name)

    reachable = set()
    queue = deque()
    for r in sorted((ROOTS | set(mentions_test) | file_roots) & set(defs)):
        if r not in reachable:
            reachable.add(r)
            queue.append(r)
    while queue:
        cur = queue.popleft()
        for nxt in edges.get(cur, ()):
            if nxt in defs and nxt not in reachable:
                reachable.add(nxt)
                queue.append(nxt)

    unreachable = sorted(set(defs) - reachable)
    never = 0
    sites = 0
    print("LASP reachability report (binary: %s)" % lasp)
    print("note: name-based; same-name collisions conflated; method-style references count under the method name; roots are main, names mentioned in tests, and names referenced from file-level code")
    print("== Unreachable from main and tests ==")
    for name in unreachable:
        prod_refs = mentions_prod[name] - len(defs[name])
        if prod_refs == 0 and mentions_test[name] == 0:
            never += 1
        for (f, line) in sorted(defs[name]):
            sites += 1
            print("%s %s:%d" % (name, f, line))
    print("summary: %d unreachable name(s) at %d site(s); %d never mentioned, %d mentioned only by unreachable code" % (len(unreachable), sites, never, len(unreachable) - never))
    return 0


if __name__ == "__main__":
    sys.exit(main())
