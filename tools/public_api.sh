#!/usr/bin/env bash
# LASP public-API listing: public function names per module with their `///`
# docstring and, with --depth N, the project-internal call tree below each
# public function (depth 1 = direct callees). The builder is
# tools/public_api.py; see its header for the rules and limits.
# Usage: ./tools/public_api.sh [LASP_BINARY] [--depth N]   (default .bin/lasp, depth 0)
# Env: SCAN_GLOB overrides the scanned files (default src/**/*.zig).
# Run from the repository root. Not part of `zig build test`, not a gate.
# Exit codes: 0 on a successful report, 2 usage/tool failure.
set -u
LASP=".bin/lasp"
DEPTH=0
have_bin=0
usage() {
  echo "Usage: $0 [LASP_BINARY] [--depth N]   (N >= 0; default binary .bin/lasp)"
}
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --depth)
      if [ $# -lt 2 ]; then echo "error: --depth needs a value" >&2; exit 2; fi
      DEPTH="$2"; shift 2 ;;
    -*) echo "error: unknown option: $1" >&2; exit 2 ;;
    *)
      if [ "$have_bin" -eq 1 ]; then echo "error: unexpected argument: $1" >&2; exit 2; fi
      LASP="$1"; have_bin=1; shift ;;
  esac
done
case "$DEPTH" in
  ''|*[!0-9]*) echo "error: --depth must be a non-negative integer: $DEPTH" >&2; exit 2 ;;
esac
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
exec python3 "$(dirname "${BASH_SOURCE[0]}")/public_api.py" "$LASP" "$DEPTH"
