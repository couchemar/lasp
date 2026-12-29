#!/usr/bin/env bash
# LASP repository map: ranked, budgeted map of a git repository from LASP output.
# Usage: ./tools/repomap.sh [LASP_BINARY] [map|search|labels|embed|cache|impact] [options]
# Run from a git work tree. Not part of `zig build test`. Full usage: --help.
set -eu
exec python3 "$(dirname "${BASH_SOURCE[0]}")/repomap.py" "$@"
