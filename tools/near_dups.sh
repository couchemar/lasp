#!/usr/bin/env bash
# LASP near-duplicate report: uses LASP on its own src/ to surface functions
# whose normalized token sequences are *similar* (not just identical), i.e.
# refactoring candidates that the exact-clone section of hot_paths.sh misses.
# Usage: ./tools/near_dups.sh [LASP_BINARY] [--include-tests]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Env overrides:
#   NEAR_DUP_THRESHOLD   similarity cutoff, 0..1 (default 0.8)
#   NEAR_DUP_MIN_TOKENS  ignore functions shorter than this (default 8)
#   NEAR_DUP_TOP         max pairs printed (default 40)
#   SCAN_GLOB            file glob (default src/**/*.zig)
#
# By default only production code is scanned: test files (*_test.zig,
# *_test_helpers.zig, test_support.zig) and test "..." blocks are skipped.
# --include-tests scans everything.
#
# Similarity is difflib's SequenceMatcher ratio over a normalized token shape:
# identifiers and keywords collapse to I, strings to S, numbers to N, and
# punctuation is kept verbatim. That finds structural near-misses but not
# semantic ones, and small functions can score high for shallow reasons
# (two one-line wrappers around std.mem look alike), so read the pairs.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP=".bin/lasp"
INCLUDE_TESTS=0
ZIG_GRAMMAR="tests/fixtures/grammars/zig_extent.toml"
TEST_BLOCK_GRAMMAR="tests/fixtures/grammars/zig_test_blocks.toml"
SCAN_GLOB="${SCAN_GLOB:-src/**/*.zig}"
DEFINITION_TYPES="function pub_function"
THRESHOLD="${NEAR_DUP_THRESHOLD:-0.8}"
MIN_TOKENS="${NEAR_DUP_MIN_TOKENS:-8}"
TOP="${NEAR_DUP_TOP:-40}"
# ---------------------------------------------------------------------------

for arg in "$@"; do
  case "$arg" in
    --include-tests) INCLUDE_TESTS=1 ;;
    -*) echo "error: unknown option: $arg" >&2; exit 2 ;;
    *) LASP="$arg" ;;
  esac
done

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export LASP ZIG_GRAMMAR TEST_BLOCK_GRAMMAR SCAN_GLOB DEFINITION_TYPES \
       THRESHOLD MIN_TOKENS TOP INCLUDE_TESTS
exec python3 - <<'PY'
import difflib, glob, json, os, signal, subprocess, sys
from bisect import bisect_right

# A closed downstream pipe (`| head`) is a clean exit, not a traceback.
signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))
lasp = os.environ["LASP"]
zig_grammar = os.environ["ZIG_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
def_types = set(os.environ["DEFINITION_TYPES"].split())
threshold = float(os.environ["THRESHOLD"])
min_tokens = int(os.environ["MIN_TOKENS"])
top = int(os.environ["TOP"])
include_tests = os.environ["INCLUDE_TESTS"] == "1"

TEST_FILE_SUFFIXES = ("_test.zig", "_test_helpers.zig")
TEST_FILE_NAMES = ("test_support.zig",)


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
    return [json.loads(line) for line in p.stdout.decode("utf-8", "replace").splitlines() if line.strip()]


def is_test_file(path):
    base = os.path.basename(path)
    return base in TEST_FILE_NAMES or base.endswith(TEST_FILE_SUFFIXES)


def test_name(event):
    """The test-block grammar's `name` capture, without its surrounding quotes."""
    raw = event.get("name")
    if not raw:
        return None
    if len(raw) >= 2 and raw[0] == '"' and raw[-1] == '"':
        return raw[1:-1]
    return raw


def annotation(name):
    return "" if name is None else '  [test: "%s"]' % name


files = sorted(glob.glob(scan_glob, recursive=True))
if not files:
    print("error: no files match %s" % scan_glob, file=sys.stderr)
    sys.exit(2)

funcs = []  # (file, line, name, shape)
for f in files:
    if not include_tests and is_test_file(f):
        continue
    with open(f, "rb") as fh:
        src = fh.read()

    regions = []
    for e in run(["parse", f, "-g", test_grammar, "--jsonl"]):
        if "body_end" in e:
            regions.append((e["start"], e["body_end"], test_name(e)))
    regions.sort()
    starts = [r[0] for r in regions]
    ends = [r[1] for r in regions]

    def enclosing_test(pos):
        i = bisect_right(starts, pos) - 1
        return regions[i][2] if i >= 0 and pos < ends[i] else None

    extents = []
    for e in run(["parse", f, "-g", zig_grammar, "--jsonl"]):
        if e.get("type") not in def_types or "name" not in e or "body_end" not in e:
            continue
        enclosing = enclosing_test(e["start"])
        if not include_tests and enclosing is not None:
            continue
        extents.append((e["start"], e["body_end"], e["name"], e["line"], enclosing))
    if not extents:
        continue

    tokens = [t for t in run(["parse", f, "--jsonl"]) if t.get("type") not in ("newline", "indent", "comment")]
    tok_starts = [t["start"] for t in tokens]
    for fstart, fend, name, line, enclosing in extents:
        i = bisect_right(tok_starts, fstart) - 1
        if i < 0 or tok_starts[i] < fstart:
            i += 1
        shape = []
        while i < len(tokens) and tokens[i]["start"] < fend:
            t = tokens[i]
            kind = t.get("type")
            if kind in ("identifier", "keyword"):
                shape.append("I")
            elif kind == "string":
                shape.append("S")
            elif kind == "number":
                shape.append("N")
            else:
                shape.append(src[t["start"]:t["end"]].decode("utf-8", "replace"))
            i += 1
        if len(shape) >= min_tokens:
            funcs.append((f, line, name, shape, enclosing))

pairs = []
for a in range(len(funcs)):
    fa, la, na, sa, ta = funcs[a]
    for b in range(a + 1, len(funcs)):
        fb, lb, nb, sb, tb = funcs[b]
        # Cheap upper bounds first: length bound, then multiset overlap.
        if 2.0 * min(len(sa), len(sb)) / (len(sa) + len(sb)) < threshold:
            continue
        sm = difflib.SequenceMatcher(None, sa, sb, autojunk=False)
        if sm.real_quick_ratio() < threshold or sm.quick_ratio() < threshold:
            continue
        ratio = sm.ratio()
        if ratio >= threshold:
            pairs.append((ratio, (fa, la, na, ta), (fb, lb, nb, tb)))
pairs.sort(key=lambda p: (-p[0], p[1], p[2]))

scope = "all code" if include_tests else "production"
print("LASP near-duplicate report (binary: %s)" % lasp)
print("scope: %s; threshold: %.2f; min tokens: %d; functions: %d"
      % (scope, threshold, min_tokens, len(funcs)))
print("note: token-shape based (identifiers/keywords -> I, strings -> S, numbers -> N, punctuation kept)")
print("      a pair inside a test block is annotated with that test's name")
print("== Near-duplicate functions ==")
for ratio, (fa, la, na, ta), (fb, lb, nb, tb) in pairs[:top]:
    print("%.2f  %s %s:%d%s" % (ratio, na, fa, la, annotation(ta)))
    print("      %s %s:%d%s" % (nb, fb, lb, annotation(tb)))
if not pairs:
    print("(none)")
elif len(pairs) > top:
    print("... %d more pairs (raise NEAR_DUP_TOP to see them)" % (len(pairs) - top))
sys.exit(0)
PY
