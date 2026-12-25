#!/usr/bin/env bash
# LASP function-size report: uses LASP on its own src/ to rank production
# functions by byte length and line count, as a first pass for refactoring
# candidates.
# Usage: ./tools/function_sizes.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Largest functions (bytes)": production functions by `body_end - start`.
# Section 2 "Largest functions (lines)": the same functions by body line span.
# Section 3 "Totals": count, mean and median size in both units.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
#
# The analysis is name-based. Limits: a function's extent is its balanced
# `{...}` body, so a body-less declaration has no size; same-name collisions
# are counted per name; test blocks are excluded via the test-block grammar and test files via the shared list in tools/test_files.inc.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
ZIG_GRAMMAR="tools/grammars/zig_extent.toml"
TEST_BLOCK_GRAMMAR="tools/grammars/zig_test_blocks.toml"
SCAN_GLOB="src/**/*.zig"
# Shared test-file list (TEST_FILE_SUFFIXES / TEST_FILE_NAMES).
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
DEFINITION_TYPES="function pub_function"
TOP=20
# ---------------------------------------------------------------------------

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export ZIG_GRAMMAR TEST_BLOCK_GRAMMAR SCAN_GLOB DEFINITION_TYPES TOP
exec python3 - "$LASP" <<'PY'
import os, sys
sys.path.insert(0, "tools")
import lasp_toolkit as tk

tk.sigpipe_guard()

lasp = sys.argv[1]
zig_grammar = os.environ["ZIG_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
def_types = set(os.environ["DEFINITION_TYPES"].split())
top = int(os.environ["TOP"])

files = tk.scan_files(scan_glob)

rows = []
for f in files:
    with open(f, "rb") as fh:
        data = fh.read()
    regions = tk.load_test_regions(lasp, f, test_grammar)
    in_test = tk.make_in_test(regions, tk.is_test_file(f))

    for start_b, end_b, name, line in tk.load_functions(lasp, f, zig_grammar, def_types):
        if in_test(start_b):
            continue
        rows.append((end_b - start_b, data.count(b"\n", start_b, end_b) + 1, name, f, line))

rows.sort(key=lambda r: (-r[0], r[3], r[4]))
print("LASP function-size report (binary: %s)" % lasp)
print("note: name-based; size is the balanced `{...}` body extent; lines span the body; test blocks and test files excluded")
print("== Largest functions (bytes) ==")
for size, lines, name, f, line in rows[:top]:
    print("%7d %5d %s %s:%d" % (size, lines, name, f, line))
print("== Largest functions (lines) ==")
for size, lines, name, f, line in sorted(rows, key=lambda r: (-r[1], r[3], r[4]))[:top]:
    print("%5d %7d %s %s:%d" % (lines, size, name, f, line))
sizes = sorted(r[0] for r in rows)
line_counts = sorted(r[1] for r in rows)
n = len(sizes)
mean = sum(sizes) / n if n else 0.0
median = sizes[n // 2] if n % 2 else (sizes[n // 2 - 1] + sizes[n // 2]) / 2 if n else 0
lmean = sum(line_counts) / n if n else 0.0
lmedian = line_counts[n // 2] if n % 2 else (line_counts[n // 2 - 1] + line_counts[n // 2]) / 2 if n else 0
print("== Totals ==")
print("functions: %d  mean: %.0f bytes / %.1f lines  median: %.0f bytes / %.1f lines" % (n, mean, lmean, median, lmedian))
sys.exit(0)
PY