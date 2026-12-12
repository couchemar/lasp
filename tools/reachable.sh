#!/usr/bin/env bash
# LASP transitive-reachability report: production functions unreachable from
# any root (main, or a mention in tests), even when a dead function mentions
# them. The graph builder is tools/reachable.py; see its header.
# Usage: ./tools/reachable.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
set -u
LASP="${1:-.bin/lasp}"
# Shared test-file list (TEST_FILE_SUFFIXES / TEST_FILE_NAMES), read by the
# python graph builder from the environment.
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
exec python3 "$(dirname "${BASH_SOURCE[0]}")/reachable.py" "$LASP"
