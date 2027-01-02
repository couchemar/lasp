#!/usr/bin/env bash
# LASP union-read check: lists direct toml.Value union reads (`base.field` with
# field in string/array/integer/float/bool/table) outside test blocks.
# Usage: ./tools/union_reads.sh [LASP_BINARY] [FILE...]
#   defaults: .bin/lasp  src/grammar/loader.zig src/grammar/pattern_parser.zig
# Run from the repository root. Not part of `zig build test`.
# Output: one `file:line base.field` per hit.
# Exit codes: 0 no hits, 1 any hit, 2 usage/tool failure.
# Limits: see the header of tools/grammars/zig_union_reads.toml.
set -u
LASP="${1:-.bin/lasp}"
[ $# -gt 0 ] && shift
[ $# -eq 0 ] && set -- src/grammar/loader.zig src/grammar/pattern_parser.zig
# --- All Zig-specific knowledge lives here ---------------------------------
UNION_GRAMMAR="tools/grammars/zig_union_reads.toml"
TEST_BLOCK_GRAMMAR="tools/grammars/zig_test_blocks.toml"
UNION_FIELDS="string array integer float bool table"
# ---------------------------------------------------------------------------
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }
export UNION_GRAMMAR TEST_BLOCK_GRAMMAR UNION_FIELDS
exec python3 - "$LASP" "$@" <<'PY'
import os, sys
sys.path.insert(0, "tools")
import lasp_toolkit as tk

lasp = sys.argv[1]
files = sys.argv[2:]
fields = set(os.environ["UNION_FIELDS"].split())
hits = []
for f in files:
    regions = tk.load_test_regions(lasp, f, os.environ["TEST_BLOCK_GRAMMAR"])
    in_test = tk.make_in_test(regions, False)
    for e in tk.run(lasp, ["parse", f, "-g", os.environ["UNION_GRAMMAR"], "--jsonl"]):
        if e.get("type") == "union_read" and e.get("field") in fields and not in_test(e["start"]):
            hits.append((f, e["line"], e.get("base", "*"), e["field"]))
for f, l, b, fld in hits:
    print("%s:%d %s.%s" % (f, l, b, fld))
sys.exit(1 if hits else 0)
PY