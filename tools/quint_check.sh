#!/usr/bin/env bash
# Quint model checks for the LASP region rules. A report like the other
# tools/*.sh, NOT a gate: zig build test never calls it.
# Usage: ./tools/quint_check.sh [MODELS_DIR]   (default tests/quint)
# Run inside `nix develop` (quint comes from the dev shell).
#
# Each model runs `quint run` with a fixed seed for every invariant; the
# stateful classwindow model also gets a bounded `quint verify` (Apalache)
# from a temporary directory. Mutants are
# listed as expected violations: the script passes only when they DO violate.
# Exit codes: 0 all checks as expected, 1 a result differs, 2 usage/tool failure.
set -u

MODELS="${1:-tests/quint}"
SEED=1
MAX_STEPS=10
FAILED=0

if ! command -v quint >/dev/null 2>&1; then
  echo "error: quint not found on PATH (run inside nix develop)" >&2
  exit 2
fi
if [ ! -d "$MODELS" ]; then
  echo "error: models directory not found: $MODELS" >&2
  exit 2
fi

echo "quint $(quint --version)"

# check <model> <invariant> <step> <expect: pass|violation>
check() {
  local model="$1" inv="$2" step="$3" expect="$4"
  if quint run "$model" --step "$step" --invariant "$inv" --max-steps "$MAX_STEPS" --seed "$SEED" >/dev/null 2>&1; then
    if [ "$expect" = "pass" ]; then echo "PASS  $model  $inv ($step)"; else echo "FAIL  $model  $inv ($step): expected a violation"; FAILED=1; fi
  else
    if [ "$expect" = "violation" ]; then echo "PASS  $model  $inv ($step): violated as expected"; else echo "FAIL  $model  $inv ($step): invariant violated"; FAILED=1; fi
  fi
}

# verify <model> <invariant> <max-steps>
verify() {
  local model="$1" inv="$2" steps="$3"
  local abs tmp
  abs="$(pwd)/$model"
  tmp="$(mktemp -d)"
  if ( cd "$tmp" && quint verify "$abs" --invariant "$inv" --max-steps "$steps" >/dev/null 2>&1 ); then
    echo "PASS  verify $model  $inv"
  else
    echo "FAIL  verify $model  $inv"
    FAILED=1
  fi
  rm -rf "$tmp"
}

check "$MODELS/classwindow.qnt" presentMatches step pass
check "$MODELS/classwindow.qnt" presentMatches stepBackwards violation
verify "$MODELS/classwindow.qnt" presentMatches 8

for inv in eligibleIsObservable eligibleHasMinCov eligibleHasPositiveScore positiveScoreNeedsCreditAndClass emptyWinnersIffNoEligible proseComesFirst unobservableLabelIsUnknown; do
  check "$MODELS/classify.qnt" "$inv" step pass
done
check "$MODELS/classify.qnt" mutantViolatesPositiveScore step violation
check "$MODELS/classify.qnt" mutantProseLastViolates step violation

check "$MODELS/smooth.qnt" realOk step pass
check "$MODELS/smooth.qnt" mutantViolates step violation

exit "$FAILED"
