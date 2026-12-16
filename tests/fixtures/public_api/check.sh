#!/usr/bin/env bash
# Regression check for tools/public_api.sh: runs it on sample.zig at --depth 3
# and diffs against expected_depth3.txt. Run from the repository root:
#   bash tests/fixtures/public_api/check.sh [LASP_BINARY]   (default zig-out/bin/lasp)
# Exit 0 when identical, 1 on a diff, 2 on a tool failure. Not a gate.
set -u
LASP="${1:-zig-out/bin/lasp}"
dir="tests/fixtures/public_api"
out=$(SCAN_GLOB="$dir/sample.zig" ./tools/public_api.sh "$LASP" --depth 3) || exit 2
diff <(printf '%s\n' "$out") "$dir/expected_depth3.txt"
