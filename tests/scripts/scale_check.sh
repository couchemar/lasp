#!/usr/bin/env bash
# Coarse scaling check: times `parse --jsonl | wc -l` on generated Zig files of
# 20k, 40k and 80k lines for two lasp binaries and prints the time ratios.
# Usage: tests/scripts/scale_check.sh <old-binary> <new-binary>
# Run from the repository root. Human-facing only: timing is noisy and is not a
# test gate (the ScanStats counter tests are). Linear parsing gives a ratio
# near 2 per doubling; quadratic gives near 4.
set -u
if [ $# -lt 2 ]; then
  echo "usage: $0 <old-binary> <new-binary>" >&2
  exit 2
fi
OLD=$1
NEW=$2
GRAMMAR=examples/grammars/zig.toml
tmp=/tmp/lasp_scale_check
mkdir -p "$tmp"

now() { python3 -c 'import time; print(time.time())'; }

time_one() { # binary file -> seconds
  local s e
  s=$(now)
  "$1" parse "$2" -g "$GRAMMAR" --jsonl | wc -l >/dev/null
  e=$(now)
  python3 -c "print(round($e - $s, 3))"
}

prev_old=""
prev_new=""
printf '%8s %10s %10s %10s %10s\n' lines old_s new_s old_x new_x
for n in 20000 40000 80000; do
  f="$tmp/scale_$n.zig"
  if [ ! -f "$f" ]; then
    awk -v n="$n" 'BEGIN { for (i = 0; i < n; i++) printf "fn f_%d(a: i32, b: i32) i32 { return a + b; }\n", i }' >"$f"
  fi
  to=$(time_one "$OLD" "$f")
  tn=$(time_one "$NEW" "$f")
  ro="-"
  rn="-"
  if [ -n "$prev_old" ]; then
    ro=$(python3 -c "print(round($to / $prev_old, 2) if $prev_old > 0 else '-')")
    rn=$(python3 -c "print(round($tn / $prev_new, 2) if $prev_new > 0 else '-')")
  fi
  printf '%8s %10s %10s %10s %10s\n' "$n" "$to" "$tn" "$ro" "$rn"
  prev_old=$to
  prev_new=$tn
done
