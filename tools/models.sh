#!/usr/bin/env bash
# LASP model ownership: list/audit/run the Alloy/Quint checks named by doc markers.
# Usage:
#   ./tools/models.sh [--lasp BINARY] list --all|<target>
#   ./tools/models.sh [--lasp BINARY] audit
#   ./tools/models.sh [--lasp BINARY] run [--all] [--only alloy|quint] [--dry-run] <target>
# Target: <path> | <path>::<name> | <path>:<line>::<name>
# Env: SCAN_GLOB overrides scanned files (default src/**/*.zig).
# Run from the repository root. Not part of `zig build test`, not a gate.
# Exit codes: 0 ok/nothing selected, 1 a job failed, 2 usage/tool error.
set -u
LASP=".bin/lasp"
usage() {
  cat >&2 <<'EOF'
Usage:
  tools/models.sh [--lasp BINARY] list --all|<target>
  tools/models.sh [--lasp BINARY] audit
  tools/models.sh [--lasp BINARY] run [--all] [--only alloy|quint] [--dry-run] <target>
  tools/models.sh fingerprint <model> --commands <c1,c2,...> [--instances DIR] [--record <exit-code>]
EOF
}
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --lasp)
      if [ $# -lt 2 ]; then echo "error: --lasp needs a value" >&2; exit 2; fi
      LASP="$2"; shift 2 ;;
    --lasp=*) LASP="${1#--lasp=}"; shift ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
if [ ${#ARGS[@]} -eq 0 ]; then usage; exit 2; fi
. "$(dirname "${BASH_SOURCE[0]}")/test_files.inc"
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
export LASP_BIN="$LASP"
export TEST_FILE_SUFFIXES TEST_FILE_NAMES
export SCAN_GLOB="${SCAN_GLOB:-src/**/*.zig}"
export ZIG_GRAMMAR="examples/grammars/zig.toml"
export TEST_BLOCK_GRAMMAR="tests/fixtures/grammars/zig_test_blocks.toml"
export ALLOY_GRAMMAR="${ALLOY_GRAMMAR:-tests/fixtures/grammars/alloy_commands.toml}"
export QUINT_ROWS_GRAMMAR="${QUINT_ROWS_GRAMMAR:-tests/fixtures/grammars/quint_rows.toml}"
export QUINT_CHECK="${QUINT_CHECK:-tools/quint_check.sh}"
exec python3 "$(dirname "${BASH_SOURCE[0]}")/models.py" "${ARGS[@]}"
