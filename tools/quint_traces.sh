#!/usr/bin/env bash
# Regenerates the Quint Golden_Traces with their recorded seeds.
# Usage: ./tools/quint_traces.sh [--check] [MODELS_DIR]   (default tests/quint)
#   (no flag)  overwrite <MODELS_DIR>/traces/*.itf.json
#   --check    regenerate into a temp dir and compare with the tracked traces,
#              ignoring the #meta object; exit 1 with a diff on drift
# Run inside `nix develop`. Exit codes: 0 ok, 1 drift, 2 usage/tool failure.
set -u

CHECK=0
MODELS="tests/quint"
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    -*) echo "error: unknown option: $arg" >&2; exit 2 ;;
    *) MODELS="$arg" ;;
  esac
done
if ! command -v quint >/dev/null 2>&1; then
  echo "error: quint not found on PATH (run inside nix develop)" >&2
  exit 2
fi
TRACES="$MODELS/traces"

# gen <name> <seed> <max-steps> <model>
gen() {
  quint run "$4" --step step --max-steps "$3" --max-samples 1 --n-traces 1 \
    --seed "$2" --mbt --out-itf "$OUT/$1.itf.json" >/dev/null 2>&1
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

if [ "$CHECK" -eq 1 ]; then
  OUT="$(mktemp -d)"
  trap 'rm -rf "$OUT"' EXIT
  gen classify 7 3 "$MODELS/classify.qnt" || { echo "error: could not regenerate classify" >&2; exit 2; }
  gen classwindow 5 5 "$MODELS/classwindow.qnt" || { echo "error: could not regenerate classwindow" >&2; exit 2; }
  gen smooth 1 2 "$MODELS/smooth.qnt" || { echo "error: could not regenerate smooth" >&2; exit 2; }
  STATUS=0
  for name in classify classwindow smooth; do
    if diff -q <(normalize "$TRACES/$name.itf.json") <(normalize "$OUT/$name.itf.json") >/dev/null; then
      echo "OK    $name.itf.json"
    else
      echo "DRIFT $name.itf.json"
      diff <(normalize "$TRACES/$name.itf.json") <(normalize "$OUT/$name.itf.json") | head -20
      STATUS=1
    fi
  done
  exit "$STATUS"
fi

OUT="$TRACES"
mkdir -p "$OUT"
gen classify 7 3 "$MODELS/classify.qnt" || exit 2
gen classwindow 5 5 "$MODELS/classwindow.qnt" || exit 2
gen smooth 1 2 "$MODELS/smooth.qnt" || exit 2
echo "regenerated $TRACES"
