#!/usr/bin/env bash
# LASP function-size report: uses LASP on its own src/ to rank production
# functions by byte length, as a first pass for refactoring candidates.
# Usage: tests/scripts/function_sizes.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Largest functions": production functions by `body_end - start`.
# Section 2 "Totals": count, mean and median size.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
#
# The analysis is name-based. Limits: a function's extent is its balanced
# `{...}` body, so a body-less declaration has no size; same-name collisions
# are counted per name; test blocks are excluded via the test-block grammar.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
ZIG_GRAMMAR="tests/fixtures/grammars/zig_extent.toml"
TEST_BLOCK_GRAMMAR="tests/fixtures/grammars/zig_test_blocks.toml"
SCAN_GLOB="src/**/*.zig"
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
import glob, json, os, signal, subprocess, sys
from bisect import bisect_right

signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))

lasp = sys.argv[1]
zig_grammar = os.environ["ZIG_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
def_types = set(os.environ["DEFINITION_TYPES"].split())
top = int(os.environ["TOP"])


def run(args):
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


files = sorted(glob.glob(scan_glob, recursive=True))
if not files:
    print("error: no files match %s" % scan_glob, file=sys.stderr)
    sys.exit(2)

rows = []
for f in files:
    regions = sorted((e["start"], e["body_end"]) for e in run(["parse", f, "-g", test_grammar, "--jsonl"]) if "body_end" in e)
    starts = [r[0] for r in regions]
    ends = [r[1] for r in regions]

    def in_test(pos):
        i = bisect_right(starts, pos) - 1
        return i >= 0 and pos < ends[i]

    for e in run(["parse", f, "-g", zig_grammar, "--jsonl"]):
        if e.get("type") not in def_types or "name" not in e or "body_end" not in e:
            continue
        if in_test(e["start"]):
            continue
        rows.append((e["body_end"] - e["start"], e["name"], f, e["line"]))

rows.sort(key=lambda r: (-r[0], r[2], r[3]))
print("LASP function-size report (binary: %s)" % lasp)
print("note: name-based; size is the balanced `{...}` body extent; test blocks excluded")
print("== Largest functions (bytes) ==")
for size, name, f, line in rows[:top]:
    print("%7d %s %s:%d" % (size, name, f, line))
sizes = sorted(r[0] for r in rows)
n = len(sizes)
mean = sum(sizes) / n if n else 0.0
median = sizes[n // 2] if n % 2 else (sizes[n // 2 - 1] + sizes[n // 2]) / 2 if n else 0
print("== Totals ==")
print("functions: %d  mean: %.0f bytes  median: %.0f bytes" % (n, mean, median))
sys.exit(0)
PY