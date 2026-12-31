#!/usr/bin/env bash
# Commit message for the current change from a local MLX model (impact report, diff, history, repo map, labels).
# Usage: ./tools/commit_msg.sh [options] | git commit -F -
# stdout is the message only. Not part of LASP, not part of `zig build test`. Full usage: --help.
set -eu
exec python3 "$(dirname "${BASH_SOURCE[0]}")/commit_msg.py" "$@"
