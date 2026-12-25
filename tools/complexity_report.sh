#!/usr/bin/env bash
# LASP complexity report: cyclomatic-style complexity per production function.
# Usage: ./tools/complexity_report.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Complexity = 1 + number of branch events (if, while, for, catch, orelse, and,
# or, switch) whose start lies in the function's [start, body_end) extent.
# Innermost extent wins. Test blocks and test files are excluded.
# Switch counts once (the keyword), not per prong.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
set -u

LASP="${1:-.bin/lasp}"
ZIG_EXTENT_GRAMMAR="tools/grammars/zig_extent.toml"
BRANCH_GRAMMAR="tools/grammars/zig_branches.toml"
TEST_BLOCK_GRAMMAR="tools/grammars/zig_test_blocks.toml"
SCAN_GLOB="${SCAN_GLOB:-src/**/*.zig}"
# Shared test-file list (TEST_FILE_SUFFIXES / TEST_FILE_NAMES).
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
TOP=20

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export ZIG_EXTENT_GRAMMAR BRANCH_GRAMMAR TEST_BLOCK_GRAMMAR SCAN_GLOB TOP
exec python3 - "$LASP" <<'PY'
import os, sys
from bisect import bisect_right
sys.path.insert(0, "tools")
import lasp_toolkit as tk

tk.sigpipe_guard()

lasp = sys.argv[1]
extent_grammar = os.environ["ZIG_EXTENT_GRAMMAR"]
branch_grammar = os.environ["BRANCH_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
top = int(os.environ["TOP"])

files = tk.scan_files(scan_glob)

rows = []
outside = 0
for f in files:
    regions = tk.load_test_regions(lasp, f, test_grammar)
    in_test = tk.make_in_test(regions, tk.is_test_file(f))

    funcs = [fn for fn in tk.load_functions(lasp, f, extent_grammar)
             if not in_test(fn[0])]
    if not funcs and tk.is_test_file(f):
        continue
    funcs.sort()
    starts = [fn[0] for fn in funcs]

    counts = [0] * len(funcs)
    for e in tk.run(lasp, ["parse", f, "-g", branch_grammar, "--jsonl"]):
        if e.get("type") != "branch":
            continue
        pos = e.get("start")
        if pos is None or in_test(pos):
            continue
        # innermost extent wins: largest start that still contains pos
        i = bisect_right(starts, pos) - 1
        found = None
        while i >= 0:
            s, end, name, line = funcs[i]
            if s <= pos < end:
                found = i
                break
            i -= 1
        if found is None:
            outside += 1
        else:
            counts[found] += 1

    for idx, (s, end, name, line) in enumerate(funcs):
        rows.append((1 + counts[idx], name, f, line))

rows.sort(key=lambda r: (-r[0], r[2], r[3], r[1]))
n = len(rows)
vals = [r[0] for r in rows]
mean = sum(vals) / n if n else 0.0
if vals:
    sv = sorted(vals)
    median = sv[n // 2] if n % 2 else (sv[n // 2 - 1] + sv[n // 2]) / 2
    mx = sv[-1]
else:
    median = 0
    mx = 0

print("LASP complexity report (binary: %s)" % lasp)
print("note: complexity = 1 + decisions (if, while, for, catch, orelse, and, or; switch counts 1);")
print("      name-based; same-name functions are reported per extent but not told apart by name; switch prongs are not counted")
print("== Most complex functions ==")
for cx, name, f, line in rows[:top]:
    print("  %d %s:%d %s" % (cx, f, line, name))
if not rows:
    print("  (none)")
print("summary: %d function(s), mean %.1f, median %g, max %d" % (n, mean, median, mx))
if outside:
    print("note: %d branch point(s) outside any function extent" % outside)
sys.exit(0)
PY
