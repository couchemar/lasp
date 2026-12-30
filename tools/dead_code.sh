#!/usr/bin/env bash
# LASP dead-code report: uses LASP on its own src/ to list functions nothing
# references.
# Usage: ./tools/dead_code.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Unreferenced functions": no mention outside the definition and no
#   mention in tests. Exit 1 when non-empty.
# Section 2 "Test-only functions": mentioned only in tests (test blocks or
#   test files; see tools/test_files.inc). Test files contribute no
#   production definitions and no production mentions. tools/*.zig
#   generators count as production mention sources, never as definition
#   sources. Exit 1 when it lists a name outside TEST_ONLY_ALLOWLIST.
# Exit codes: 0 sections 1 and 2 empty, 1 either non-empty,
#             2 usage/tool failure (binary missing/not executable, lasp failed).
#
# The analysis is name-based. Limits: it cannot see same-name collisions,
# write-only locals, test-only fields, transitively dead types, discarded
# parameters, or duplicate shapes.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
ZIG_GRAMMAR="examples/grammars/zig.toml"
TEST_BLOCK_GRAMMAR="tools/grammars/zig_test_blocks.toml"
SCAN_GLOB="src/**/*.zig"
# Mention-only sources: count as production mentions, define nothing.
MENTION_GLOB="tools/*.zig"
# Shared test-file list (TEST_FILE_SUFFIXES / TEST_FILE_NAMES).
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
DEFINITION_TYPES="function pub_function"
# Names exempt from failing section 1. One reason per entry.
#   main: program entry point, referenced by the Zig runtime, not by name.
ALLOWLIST="main"
# Names exempt from failing section 2 (production functions used only by tests).
# Same format, one reason per entry. Starts empty: a test-only function moves
# to test code or the test uses another function.
TEST_ONLY_ALLOWLIST=""
# ---------------------------------------------------------------------------

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export ZIG_GRAMMAR TEST_BLOCK_GRAMMAR SCAN_GLOB MENTION_GLOB DEFINITION_TYPES ALLOWLIST TEST_ONLY_ALLOWLIST
exec python3 - "$LASP" <<'PY'
import os, sys
from collections import defaultdict
sys.path.insert(0, "tools")
import lasp_toolkit as tk

lasp = sys.argv[1]
zig_grammar = os.environ["ZIG_GRAMMAR"]
test_grammar = os.environ["TEST_BLOCK_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
def_types = set(os.environ["DEFINITION_TYPES"].split())
allowlist = set(os.environ["ALLOWLIST"].split())
test_only_allowlist = set(os.environ["TEST_ONLY_ALLOWLIST"].split())
mention_glob = os.environ["MENTION_GLOB"]

files = tk.scan_files(scan_glob)

prod_defs = defaultdict(list)
mentions_prod = defaultdict(int)
mentions_test = defaultdict(int)

for f in files + tk.scan_files(mention_glob):
    mention_only = f not in files
    regions = tk.load_test_regions(lasp, f, test_grammar)
    in_test = tk.make_in_test(regions, tk.is_test_file(f))
    for e in tk.run(lasp, ["parse", f, "-g", zig_grammar, "--jsonl"]):
        if not mention_only and e.get("type") in def_types and "name" in e and not in_test(e["start"]):
            prod_defs[e["name"]].append((f, e["line"]))
    prod, test = tk.identifier_mentions(lasp, f, in_test)
    for name, n in prod.items():
        mentions_prod[name] += n
    for name, n in test.items():
        mentions_test[name] += n

sec1, sec2 = [], []
for name, defs in prod_defs.items():
    prod_refs = mentions_prod[name] - len(defs)
    test_refs = mentions_test[name]
    if prod_refs > 0:
        continue
    if test_refs == 0:
        if name not in allowlist:
            sec1.extend((name, f, l) for f, l in defs)
    else:
        sec2.extend((name, f, l) for f, l in defs)

print("LASP dead-code report (binary: %s)" % lasp)
print("note: name-based; cannot see same-name collisions, write-only locals, test-only fields, transitively dead types, discarded parameters, or duplicate shapes")
print("== Unreferenced functions ==")
for n, f, l in sorted(sec1):
    print("%s %s:%d" % (n, f, l))
print("== Test-only functions ==")
for n, f, l in sorted(sec2):
    print("%s %s:%d" % (n, f, l))
sys.exit(1 if sec1 or any(n not in test_only_allowlist for n, _, _ in sec2) else 0)
PY
