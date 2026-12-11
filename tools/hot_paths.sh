#!/usr/bin/env bash
# LASP hot-path report: uses LASP on its own src/ to rank functions by how
# often they are called, how many distinct callees they contain, and to surface
# duplicate function bodies that are factoring candidates.
# Usage: ./tools/hot_paths.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Hot functions": production call sites per callee name, desc.
# Section 2 "Widest functions": production functions by distinct callee count.
# Section 3 "Duplicate bodies": groups of two or more production functions whose
#   normalized token sequences are identical (identifiers, keywords, strings and
#   numbers collapsed to a category), i.e. factoring candidates.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
#
# The analysis is name-based. Limits: same-name collisions and method-style
# calls are counted per name; a function called only from tests is not hot;
# duplicate detection is token-shape based, so it finds clones but not
# near-misses, and it ignores comments and whitespace.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
ZIG_GRAMMAR="tests/fixtures/grammars/zig_extent.toml"
TEST_BLOCK_GRAMMAR="tests/fixtures/grammars/zig_test_blocks.toml"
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
import glob, hashlib, json, os, signal, subprocess, sys
from bisect import bisect_left, bisect_right
from collections import defaultdict


# A closed downstream pipe (`| head`) is a clean exit, not a traceback.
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

call_counts = defaultdict(int)          # callee name -> production call sites
distinct_callees = defaultdict(set)     # function name -> callee names
func_sites = defaultdict(list)          # function name -> [(file, line)]
dup_groups = defaultdict(list)          # shape hash -> [(file, line, name)]

for f in files:
    with open(f, "rb") as fh:
        src = fh.read()
    regions = sorted((e["start"], e["body_end"]) for e in run(["parse", f, "-g", test_grammar, "--jsonl"]) if "body_end" in e)
    starts = [r[0] for r in regions]
    ends = [r[1] for r in regions]

    file_is_test = is_test_file(f)
    def in_test(pos):
        if file_is_test:
            return True
        i = bisect_right(starts, pos) - 1
        return i >= 0 and ends[i] > pos

    funcs = []
    calls = []
    for e in run(["parse", f, "-g", zig_grammar, "--jsonl"]):
        if in_test(e["start"]):
            continue
        if e.get("type") in def_types and "name" in e and "body_end" in e:
            funcs.append((e["start"], e["body_end"], e["name"], e["line"]))
        elif e.get("type") == "call" and "callee" in e:
            calls.append((e["start"], e["end"], e["callee"]))
    funcs.sort()
    calls.sort()

    for _, _, callee in calls:
        call_counts[callee] += 1

    # Attribute each call to the function whose extent contains it. Functions
    # are disjoint, so each call is visited once.
    call_starts = [c[0] for c in calls]
    for fstart, fend, name, line in funcs:
        func_sites[name].append((f, line))
        i = bisect_left(call_starts, fstart)
        seen = set()
        while i < len(calls) and calls[i][0] < fend:
            cstart, cend, callee = calls[i]
            if cend <= fend:
                seen.add(callee)
            i += 1
        distinct_callees[name].update(seen)

    # Duplicate bodies: normalized token sequence inside each function extent.
    tokens = [t for t in run(["parse", f, "--jsonl"]) if t.get("type") not in ("newline", "indent", "comment")]
    tok_starts = [t["start"] for t in tokens]
    for fstart, fend, name, line in funcs:
        i = bisect_left(tok_starts, fstart)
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
        if len(shape) < 8:
            continue
        key = hashlib.sha1("\x00".join(shape).encode("utf-8", "replace")).hexdigest()
        dup_groups[key].append((f, line, name))

print("LASP hot-path report (binary: %s)" % lasp)
print("note: name-based; same-name collisions and method-style calls count per name; clone detection is token-shape based")
print("== Hot functions (production call sites) ==")
for name, n in sorted(call_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:top]:
    print("%d %s" % (n, name))
print("== Widest functions (distinct callees) ==")
for name, seen in sorted(distinct_callees.items(), key=lambda kv: (-len(kv[1]), kv[0]))[:top]:
    f, l = func_sites[name][0]
    print("%d %s %s:%d" % (len(seen), name, f, l))
print("== Duplicate bodies (factoring candidates) ==")
shown = 0
for key, members in sorted(dup_groups.items(), key=lambda kv: (-len(kv[1]), kv[1][0][0])):
    if len(members) < 2:
        continue
    print("%d %s" % (len(members), ", ".join("%s:%d %s" % (f, l, n) for f, l, n in sorted(members))))
    shown += 1
    if shown >= top:
        break
if shown == 0:
    print("(none)")
sys.exit(0)
PY