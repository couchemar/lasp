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
import os
import sys
from collections import defaultdict, deque
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lasp_toolkit as tk

ZIG_GRAMMAR = "examples/grammars/zig.toml"
TEST_BLOCK_GRAMMAR = "tools/grammars/zig_test_blocks.toml"
TOPLEVEL_GRAMMAR = "tools/grammars/zig_toplevel.toml"
SCAN_GLOB = "src/**/*.zig"
DEF_TYPES = {"function", "pub_function"}
ROOTS = {"main"}



def main():
    lasp = sys.argv[1] if len(sys.argv) > 1 else ".bin/lasp"
    if not (os.path.isfile(lasp) and os.access(lasp, os.X_OK)):
        print("error: LASP binary not found or not executable: %s" % lasp, file=sys.stderr)
        return 2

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
        file_is_test = tk.is_test_file(f)
        if file_is_test:
            regions = []
        else:
            regions = tk.load_test_regions(lasp, f, TEST_BLOCK_GRAMMAR)
        in_test = tk.make_in_test(regions, file_is_test)

        file_defs = []
        if not file_is_test:
            for e in tk.run(lasp, ["parse", f, "-g", ZIG_GRAMMAR, "--jsonl"]):
                if e.get("type") in DEF_TYPES and "name" in e and not in_test(e["start"]):
                    file_defs.append((e["start"], e["name"]))
                    defs[e["name"]].append((f, e["line"]))
            for e in tk.run(lasp, ["parse", f, "-g", TOPLEVEL_GRAMMAR, "--jsonl"]):
                if not in_test(e["start"]):
                    file_defs.append((e["start"], None))
        file_defs.sort()
        # Nearest preceding start wins: a function start gives an edge
        # source, a top-level declaration start (name None) a root region.
        # Grammar extent ends are not used: a return-type struct brace
        # can end an extent early.
        attribute = tk.make_attributor(file_defs)

        def on_prod(name, start):
            caller = attribute(start)
            if caller is None:
                # File-level code (initializers, comptime blocks): root.
                file_roots.add(name)
            elif caller != name:
                edges[caller].add(name)

        prod, test = tk.identifier_mentions(lasp, f, src, in_test, on_prod)
        for name, n in prod.items():
            mentions_prod[name] += n
        for name, n in test.items():
            mentions_test[name] += n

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
