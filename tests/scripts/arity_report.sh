#!/usr/bin/env bash
# LASP arity report: uses LASP on its own src/ to list production functions
# with wide parameter lists, as a refactoring signal.
# Usage: tests/scripts/arity_report.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Widest parameter lists": production functions with at least
#   MIN_COMMAS commas in their parameter list, descending.
# Section 2 "Totals": count and mean comma count.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
#
# The count is name-based and comes from a `[[patterns.count]]` table that
# counts separator commas inside the first `(...)` after the match: a
# function with N parameters has N-1 commas, and a zero-parameter function
# has 0. A function whose parameter list spans a nested call is not
# distinguished from a plain list.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
ZIG_GRAMMAR="tests/fixtures/grammars/zig_arity.toml"
TEST_BLOCK_GRAMMAR="tests/fixtures/grammars/zig_test_blocks.toml"
SCAN_GLOB="src/**/*.zig"
DEFINITION_TYPES="function pub_function"
MIN_COMMAS=4
TOP=20
# ---------------------------------------------------------------------------

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export ZIG_GRAMMAR TEST_BLOCK_GRAMMAR SCAN_GLOB DEFINITION_TYPES MIN_COMMAS TOP
exec python3 - "$LASP" <<'PY'
import glob, json, os, signal, subprocess, sys
from bisect import bisect_right

signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))

lasp = sys.argv[1]
zig_grammar = os.environ["ZIG_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
def_types = set(os.environ["DEFINITION_TYPES"].split())
min_commas = int(os.environ["MIN_COMMAS"])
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
        if e.get("type") not in def_types or "name" not in e or "commas" not in e:
            continue
        if in_test(e["start"]):
            continue
        rows.append((e["commas"], e["name"], f, e["line"]))

wide = sorted((r for r in rows if r[0] >= min_commas), key=lambda r: (-r[0], r[2], r[3]))
print("LASP arity report (binary: %s)" % lasp)
print("note: name-based; commas inside the first `(...)`; %d commas = %d parameters" % (min_commas, min_commas + 1))
print("== Widest parameter lists (>= %d commas) ==" % min_commas)
for commas, name, f, line in wide[:top]:
    print("%3d %s %s:%d" % (commas, name, f, line))
if not wide:
    print("  (none)")
total = len(rows)
mean = sum(r[0] for r in rows) / total if total else 0.0
print("== Totals ==")
print("functions: %d  with >= %d commas: %d  mean commas: %.1f" % (total, min_commas, len(wide), mean))
sys.exit(0)
PY