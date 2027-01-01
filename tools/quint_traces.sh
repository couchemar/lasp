#!/usr/bin/env bash
# Regenerates, checks and explores the Quint Golden_Traces. A report like the
# other tools/*.sh, NOT a gate: zig build test (the Replay_Test) is the gate.
# Usage: ./tools/quint_traces.sh [--check] [MODELS_DIR]   (default tests/quint)
#        ./tools/quint_traces.sh --explore <model> <seed> <n> [MODELS_DIR]
#   (no flag)  overwrite the traces under <MODELS_DIR>/traces/ with the table
#              below (seed, trace count T, step count M per model)
#   --check    Drift_Check: regenerate into a temp dir with the recorded seeds
#              and compare with the tracked traces, ignoring the #meta object;
#              prints OK, DRIFT (changed, with a short diff), MISSING or EXTRA
#              per file; exit 1 on any difference
#   --explore  Exploration_Run: generate <n> traces of <model> with <seed> (and
#              the model's M from the table) into a temp dir, copy the tracked
#              traces of the other models next to them (the Replay_Test needs
#              every model), and run `zig build test -Dquint_traces=<dir>` over
#              it. The tracked traces are never written. A failing replay is a
#              Finding: the temp dir is kept and printed, exit 1; see
#              tests/quint/README.md "Finding protocol". A passing run removes it.
# Run inside `nix develop`. Exit codes: 0 ok, 1 drift or Finding, 2 usage/tool
# failure (quint missing: the message names `nix develop`).
set -u
# shellcheck source=tools/caps.inc
. "$(dirname "$0")/caps.inc"
USAGE="usage: $0 [--check] [MODELS_DIR] | $0 --explore <model> <seed> <n> [MODELS_DIR]"
# Random-input models: one directory traces/<model>/ of T traces of M steps.
# This table is the single place for seeds and sizes.
#   model     seed  T   M
MODEL_TABLE="
classify    1     12  10
relations   1     10  10
smooth      1     8   7
classwindow 1     12  10
floor       1     5   5
"
CHECK=0
EXPLORE=0
MODELS="tests/quint"
POS=()
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    --explore) EXPLORE=1 ;;
    -*) echo "error: unknown option: $arg" >&2; echo "$USAGE" >&2; exit 2 ;;
    *) POS+=("$arg") ;;
  esac
done
if [ "$CHECK" -eq 1 ] && [ "$EXPLORE" -eq 1 ]; then
  echo "error: --check and --explore are exclusive" >&2; echo "$USAGE" >&2; exit 2
fi
X_MODEL="" X_SEED="" X_N=""
if [ "$EXPLORE" -eq 1 ]; then
  if [ "${#POS[@]}" -lt 3 ] || [ "${#POS[@]}" -gt 4 ]; then
    echo "$USAGE" >&2; exit 2
  fi
  X_MODEL="${POS[0]}" X_SEED="${POS[1]}" X_N="${POS[2]}"
  [ "${#POS[@]}" -eq 4 ] && MODELS="${POS[3]}"
  case "$X_SEED" in ''|*[!0-9]*) echo "error: seed must be a non-negative integer: $X_SEED" >&2; exit 2 ;; esac
  case "$X_N" in ''|*[!0-9]*|0) echo "error: n must be a positive integer: $X_N" >&2; exit 2 ;; esac
  if ! grep -Eq "^${X_MODEL}[[:space:]]" <<< "$MODEL_TABLE"; then
    echo "error: unknown model: $X_MODEL (see the table at the top of $0)" >&2; exit 2
  fi
else
  if [ "${#POS[@]}" -gt 1 ]; then echo "$USAGE" >&2; exit 2; fi
  [ "${#POS[@]}" -eq 1 ] && MODELS="${POS[0]}"
fi
if ! command -v quint >/dev/null 2>&1; then
  echo "error: quint not found on PATH (run inside nix develop: nix develop --command $0)" >&2
  exit 2
fi
TRACES="$MODELS/traces"
# gen_model <model> <seed> <T> <M> <out-dir>
gen_model() {
  mkdir -p "$5/$1"
  quint run "$MODELS/$1.qnt" --step step --max-steps "$4" --n-traces "$3" --max-samples "$3" \
    --seed "$2" --mbt --out-itf "$5/$1/$1_{seq}.itf.json" >/dev/null 2>&1 </dev/null
}
normalize() {
  python3 - "$1" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
d.pop("#meta", None)
print(json.dumps(d, indent=2, sort_keys=True))
PY
}
generate() {
  local out="$1" model seed t m
  while read -r model seed t m; do
    [ -n "$model" ] || continue
    gen_model "$model" "$seed" "$t" "$m" "$out" || { echo "error: could not regenerate $model" >&2; return 2; }
  done <<< "$MODEL_TABLE"
}
# compare <relative path>
compare() {
  if diff -q <(normalize "$TRACES/$1") <(normalize "$OUT/$1") >/dev/null; then
    echo "OK    $1"
  else
    echo "DRIFT $1"
    diff <(normalize "$TRACES/$1") <(normalize "$OUT/$1") | head -20
    STATUS=1
  fi
}
if [ "$EXPLORE" -eq 1 ]; then
  m="$(awk -v model="$X_MODEL" '$1 == model { print $4 }' <<< "$MODEL_TABLE")"
  DIR="$(mktemp -d)"
  if ! gen_model "$X_MODEL" "$X_SEED" "$X_N" "$m" "$DIR"; then
    echo "error: could not generate traces for $X_MODEL (seed $X_SEED, n $X_N)" >&2
    rm -rf "$DIR"
    exit 2
  fi
  while read -r model _; do
    [ -n "$model" ] && [ "$model" != "$X_MODEL" ] || continue
    mkdir -p "$DIR/$model"
    cp "$TRACES/$model"/*.itf.json "$DIR/$model/" || { echo "error: no tracked traces for $model" >&2; rm -rf "$DIR"; exit 2; }
  done <<< "$MODEL_TABLE"
  echo "exploring $X_MODEL seed $X_SEED: $(ls "$DIR/$X_MODEL" | wc -l | tr -d ' ') traces of up to $m steps in $DIR"
  if zig build test --summary all -Dquint_traces="$DIR"; then
    echo "PASS  exploration $X_MODEL seed $X_SEED n $X_N: the real code agrees with the model"
    rm -rf "$DIR"
    exit 0
  fi
  echo "FINDING exploration $X_MODEL seed $X_SEED n $X_N: the replay failed; traces kept in $DIR" >&2
  echo "Stop: record the smallest input and both outputs, then ask which side is wrong (tests/quint/README.md)." >&2
  exit 1
fi
if [ "$CHECK" -eq 1 ]; then
  OUT="$(mktemp -d)"
  trap 'rm -rf "$OUT"' EXIT
  generate "$OUT" || exit 2
  STATUS=0
  while read -r model seed t m; do
    [ -n "$model" ] || continue
    tracked="$( (cd "$TRACES/$model" 2>/dev/null && ls -- *.itf.json 2>/dev/null) | sort)"
    fresh="$( (cd "$OUT/$model" && ls -- *.itf.json) | sort)"
    for f in $(comm -23 <(echo "$tracked") <(echo "$fresh")); do echo "EXTRA $model/$f"; STATUS=1; done
    for f in $(comm -13 <(echo "$tracked") <(echo "$fresh")); do echo "MISSING $model/$f"; STATUS=1; done
    for f in $(comm -12 <(echo "$tracked") <(echo "$fresh")); do compare "$model/$f"; done
  done <<< "$MODEL_TABLE"
  cap_line quint_traces "$TRACES" "$QUINT_TRACES_CAP" || STATUS=1
  exit "$STATUS"
fi
mkdir -p "$TRACES"
while read -r model seed t m; do
  [ -n "$model" ] || continue
  rm -f "$TRACES/$model"/*.itf.json
done <<< "$MODEL_TABLE"
generate "$TRACES" || exit 2
echo "regenerated $TRACES"
cap_line quint_traces "$TRACES" "$QUINT_TRACES_CAP"
