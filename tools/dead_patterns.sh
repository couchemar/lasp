#!/usr/bin/env bash
# LASP dead-grammar-patterns report: per shipped grammar, the [[patterns]]
# entries that never fire on the corpus. The counter is
# tools/dead_patterns.py; see its header.
# Usage: ./tools/dead_patterns.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
set -u
LASP="${1:-.bin/lasp}"
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
exec python3 "$(dirname "${BASH_SOURCE[0]}")/dead_patterns.py" "$LASP"
