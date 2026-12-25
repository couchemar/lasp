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
import hashlib, os, sys
from bisect import bisect_left
from collections import defaultdict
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

call_counts = defaultdict(int)          # callee name -> production call sites
distinct_callees = defaultdict(set)     # function name -> callee names
func_sites = defaultdict(list)          # function name -> [(file, line)]
dup_groups = defaultdict(list)          # shape hash -> [(file, line, name)]

for f in files:
    with open(f, "rb") as fh:
        src = fh.read()
    regions = tk.load_test_regions(lasp, f, test_grammar)
    in_test = tk.make_in_test(regions, tk.is_test_file(f))

    events = [e for e in tk.run(lasp, ["parse", f, "-g", zig_grammar, "--jsonl"])
              if not in_test(e["start"])]
    funcs = tk.functions_from_events(events, def_types)
    calls = sorted((e["start"], e["end"], e["callee"]) for e in events
                   if e.get("type") == "call" and "callee" in e)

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
    tokens = [t for t in tk.run(lasp, ["parse", f, "--jsonl"]) if t.get("type") not in ("newline", "indent", "comment")]
    for fstart, fend, name, line in funcs:
        shape = tk.token_shape(tokens, src, fstart, fend)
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