#!/usr/bin/env bash
# LASP arity report: uses LASP on its own src/ to list production functions
# with wide parameter lists, as a refactoring signal.
# Usage: ./tools/arity_report.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Widest parameter lists": production functions with at least
#   MIN_PARAMS parameters, descending.
# Section 2 "Totals": count and mean parameter count.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
#
# The count is name-based: a `[[patterns.count]]` table counts the items inside
# the first `(...)` after the match (the parameter list), and a trailing comma
# is dropped using the extent's closing `)`. A parameter list containing a
# nested call is not distinguished from a plain list.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
ZIG_GRAMMAR="tests/fixtures/grammars/zig_arity.toml"
TEST_BLOCK_GRAMMAR="tests/fixtures/grammars/zig_test_blocks.toml"
SCAN_GLOB="src/**/*.zig"
# Shared test-file list (TEST_FILE_SUFFIXES / TEST_FILE_NAMES).
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
DEFINITION_TYPES="function pub_function"
MIN_PARAMS=4
TOP=20
# ---------------------------------------------------------------------------

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export ZIG_GRAMMAR TEST_BLOCK_GRAMMAR SCAN_GLOB DEFINITION_TYPES MIN_PARAMS TOP
exec python3 - "$LASP" <<'PY'
import glob, json, os, signal, subprocess, sys
from bisect import bisect_right

signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))

lasp = sys.argv[1]
zig_grammar = os.environ["ZIG_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
def_types = set(os.environ["DEFINITION_TYPES"].split())
test_suffixes = tuple(os.environ["TEST_FILE_SUFFIXES"].split())
test_names = set(os.environ["TEST_FILE_NAMES"].split())
def is_test_file(f):
    base = os.path.basename(f)
    return base.endswith(test_suffixes) or base in test_names
min_params = int(os.environ["MIN_PARAMS"])
top = int(os.environ["TOP"])

SKIP_KINDS = ("newline", "indent", "comment")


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
    with open(f, "rb") as fh:
        data = fh.read()
    regions = sorted((e["start"], e["body_end"]) for e in run(["parse", f, "-g", test_grammar, "--jsonl"]) if "body_end" in e)
    starts = [r[0] for r in regions]
    ends = [r[1] for r in regions]

    file_is_test = is_test_file(f)
    def in_test(pos):
        if file_is_test:
            return True
        i = bisect_right(starts, pos) - 1
        return i >= 0 and ends[i] > pos

    tokens = run(["parse", f, "--jsonl"])
    by_end = {}
    for ti, t in enumerate(tokens):
        by_end.setdefault(t["end"], ti)

    for e in run(["parse", f, "-g", zig_grammar, "--jsonl"]):
        if e.get("type") not in def_types or "name" not in e or "commas" not in e:
            continue
        if in_test(e["start"]):
            continue
        params = e["commas"]
        # `commas` is the item count (separators + 1); a trailing comma adds a
        # phantom item, so drop it when the token before `)` is a comma.
        ti = by_end.get(e.get("body_end"))
        if ti is not None:
            k = ti - 1
            while k >= 0 and tokens[k].get("type") in SKIP_KINDS:
                k -= 1
            if k >= 0 and data[tokens[k]["start"]:tokens[k]["end"]] == b",":
                params -= 1
        rows.append((params, e["name"], f, e["line"]))

wide = sorted((r for r in rows if r[0] >= min_params), key=lambda r: (-r[0], r[2], r[3]))
print("LASP arity report (binary: %s)" % lasp)
print("note: name-based; parameter count from the first `(...)`; a trailing comma is not counted")
print("== Widest parameter lists (>= %d parameters) ==" % min_params)
for params, name, f, line in wide[:top]:
    print("%3d %s %s:%d" % (params, name, f, line))
if not wide:
    print("  (none)")
total = len(rows)
mean = sum(r[0] for r in rows) / total if total else 0.0
print("== Totals ==")
print("functions: %d  with >= %d parameters: %d  mean: %.1f" % (total, min_params, len(wide), mean))
sys.exit(0)
PY