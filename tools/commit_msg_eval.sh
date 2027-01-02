#!/usr/bin/env bash
# Opt-in golden-set replay of commit_msg.sh over past commits (scratch clone under /tmp). Not a gate.
# Usage: nix develop --command ./tools/commit_msg_eval.sh [--out FILE] [--model ID] [--old-rev REV] ... (--help)
set -eu
exec python3 "$(dirname "${BASH_SOURCE[0]}")/commit_msg_eval.py" "$@"
