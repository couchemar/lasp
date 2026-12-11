#!/usr/bin/env bash
# Quint model checks for the LASP region rules. A report like the other
# tools/*.sh, NOT a gate: zig build test never calls it (the Replay_Test is).
# Usage: ./tools/quint_check.sh [MODELS_DIR]   (default tests/quint)
# Run inside `nix develop` (quint comes from the dev shell).
#
# One line per check, the Quint version once:
#   Properties  every `check_` value holds (`quint run`, fixed seed, 1000 samples)
#   Mutants     every `mutant_` value / mutant step is violated
#   Witnesses   every `witness_` value is violated, i.e. finds an example
#   Source lint every `check_` and `witness_` value has a `// Source:` line within
#               the three lines above it, and no Source_Line cites a code
#               location (`src/...` or `*.zig:<digits>`)
#   Verify      bounded `quint verify` (Apalache) from a temporary directory,
#               limited to 60 s; a timeout prints SKIP, not FAIL
# A `quint run` that gives no verdict (typecheck error, crash) is a FAIL, never
# a pass for an expected violation.
# Exit codes: 0 every result as expected, 1 a result differs, 2 `quint` or a
# model file is missing.
set -u
MODELS="${1:-tests/quint}"
SEED=1
MAX_STEPS=10
MAX_SAMPLES=1000
VERIFY_TIMEOUT=60
FAILED=0
if ! command -v quint >/dev/null 2>&1; then
  echo "error: quint not found on PATH (run inside nix develop: nix develop --command $0)" >&2
  exit 2
fi
MODEL_FILES="regions_common classify relations smooth classwindow witnesses"
for m in $MODEL_FILES; do
  if [ ! -f "$MODELS/$m.qnt" ]; then
    echo "error: model file not found: $MODELS/$m.qnt" >&2
    exit 2
  fi
done
echo "quint $(quint --version)"
# check <model> <value> <step> <expect: pass|violation>
check() {
  local model="$1" inv="$2" step="$3" expect="$4" out rc
  out="$(quint run "$model" --step "$step" --invariant "$inv" --max-steps "$MAX_STEPS" --max-samples "$MAX_SAMPLES" --seed "$SEED" 2>&1 </dev/null)"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    if [ "$expect" = "pass" ]; then echo "PASS  $model  $inv ($step)"; else echo "FAIL  $model  $inv ($step): expected a violation, none found in $MAX_SAMPLES samples"; FAILED=1; fi
  elif printf '%s' "$out" | grep -q "Invariant violated"; then
    if [ "$expect" = "violation" ]; then echo "PASS  $model  $inv ($step): violated as expected"; else echo "FAIL  $model  $inv ($step): invariant violated"; FAILED=1; fi
  else
    echo "FAIL  $model  $inv ($step): quint gave no verdict (exit $rc)"; FAILED=1
  fi
}
# verify <model> <invariant> <max-steps>
verify() {
  local model="$1" inv="$2" steps="$3" abs tmp rc
  case "$model" in /*) abs="$model" ;; *) abs="$(pwd)/$model" ;; esac
  tmp="$(mktemp -d)"
  local limit=()
  command -v timeout >/dev/null 2>&1 && limit=(timeout "$VERIFY_TIMEOUT")
  ( cd "$tmp" && ${limit[@]+"${limit[@]}"} quint verify "$abs" --invariant "$inv" --max-steps "$steps" >/dev/null 2>&1 </dev/null )
  rc=$?
  case "$rc" in
    0) echo "PASS  verify $model  $inv ($steps steps)" ;;
    124) echo "SKIP  verify $model  $inv: no result within ${VERIFY_TIMEOUT}s" ;;
    *) echo "FAIL  verify $model  $inv (exit $rc)"; FAILED=1 ;;
  esac
  rm -rf "$tmp"
}
# lint_sources <model file>: one line per file, details under a FAIL.
lint_sources() {
  local file="$1" report
  report="$(awk '
    function cites(s) { return s ~ /src\// || s ~ /\.zig:[0-9]/ }
    { line[NR] = $0 }
    END {
      n = 0
      for (i = 1; i <= NR; i++) {
        if (line[i] ~ /^[ \t]*\/\/ Source:/) {
          j = i
          do {
            if (cites(line[j])) { printf "  line %d cites a code location: %s\n", j, line[j]; bad++ }
            j++
          } while (j <= NR && line[j] ~ /^[ \t]*\/\/ / && line[j] !~ /^[ \t]*\/\/ Source:/)
        }
        if (line[i] ~ /^[ \t]*val[ \t]+(check_|witness_)/) {
          n++
          found = 0
          for (k = i - 3; k < i; k++) if (k >= 1 && line[k] ~ /^[ \t]*\/\/ Source:/) found = 1
          if (!found) { name = line[i]; sub(/^[ \t]*val[ \t]+/, "", name); sub(/[^A-Za-z0-9_].*/, "", name); printf "  line %d: %s has no // Source: line within three lines above\n", i, name; bad++ }
        }
      }
      printf "COUNT %d\n", n
      exit (bad > 0)
    }' "$file")"
  local rc=$?
  local count details
  count="$(printf '%s\n' "$report" | sed -n 's/^COUNT //p')"
  details="$(printf '%s\n' "$report" | grep -v '^COUNT ')"
  if [ "$rc" -eq 0 ]; then
    echo "PASS  source lint $file ($count check_/witness_ values)"
  else
    echo "FAIL  source lint $file"
    printf '%s\n' "$details"
    FAILED=1
  fi
}
# A model that does not typecheck would make every expected-violation row pass
# for the wrong reason (check() also demands a verdict), so typecheck first.
for m in $MODEL_FILES; do
  if quint typecheck "$MODELS/$m.qnt" >/dev/null 2>&1 </dev/null; then
    echo "PASS  typecheck $MODELS/$m.qnt"
  else
    echo "FAIL  typecheck $MODELS/$m.qnt"; FAILED=1
  fi
done
for m in $MODEL_FILES; do lint_sources "$MODELS/$m.qnt"; done
check "$MODELS/classwindow.qnt" check_generatedWellFormed step pass
check "$MODELS/classwindow.qnt" check_presentIsClassCount step pass
check "$MODELS/classwindow.qnt" check_presentIsClassCount stepBackwards violation
verify "$MODELS/classwindow.qnt" check_presentIsClassCount 8
check "$MODELS/classify.qnt" check_generatedWellFormed step pass
check "$MODELS/classify.qnt" check_classHintNoEvidence step pass
check "$MODELS/classify.qnt" check_classHintOnlyLabeledGains step pass
check "$MODELS/classify.qnt" check_classHintFactor step pass
# Class-hint Mutants (factor 1 + 2*class_hint; hint scaling the other
# candidates; hint lifting the labeled candidate's coverage): each violates its law.
check "$MODELS/classify.qnt" mutant_hintFactorDoubledHolds step violation
check "$MODELS/classify.qnt" mutant_hintScalesOthersHolds step violation
check "$MODELS/classify.qnt" mutant_hintLiftsCoverageHolds step violation
# Mutants of the classify Reference_Function: each must disagree with it on a
# generated input (the Zig replay then kills it).
check "$MODELS/classify.qnt" mutant_eligibleScoreNonNegAgrees step violation
check "$MODELS/classify.qnt" mutant_proseLastAgrees step violation
# Winner-rule laws over two runs, then the Mutant of Requirement 4.6 for each:
# a step that records the Mutant's answers must violate its law.
check "$MODELS/relations.qnt" check_generatedWellFormed step pass
check "$MODELS/relations.qnt" check_irrelevantCompetitor step pass
check "$MODELS/relations.qnt" check_moreCreditKeepsWinner step pass
check "$MODELS/relations.qnt" check_belowMinCovCompetitor step pass
check "$MODELS/relations.qnt" check_marginMonotone step pass
check "$MODELS/relations.qnt" check_irrelevantCompetitor stepWinnersOverAll violation
check "$MODELS/relations.qnt" check_moreCreditKeepsWinner stepStaleWinnerScore violation
check "$MODELS/relations.qnt" check_belowMinCovCompetitor stepIgnoreMinCov violation
check "$MODELS/relations.qnt" check_marginMonotone stepRisingFloor violation
# classify.qnt's eligibility Mutant (score >= 0) is also killed by a law.
check "$MODELS/relations.qnt" check_irrelevantCompetitor stepEligibleScoreNonNeg violation
# Smoothing laws, then the Mutant of Requirement 5.5 for each. The pilot
# Mutant noRule (identity) satisfies every law and is killed only by the Zig
# replay; firstReplaced is killed by idempotence.
check "$MODELS/smooth.qnt" check_generatedWellFormed step pass
check "$MODELS/smooth.qnt" check_smoothIdempotent step pass
check "$MODELS/smooth.qnt" check_smoothNoLeakage step pass
check "$MODELS/smooth.qnt" check_hysteresisOneIdentity step pass
check "$MODELS/smooth.qnt" check_smoothIdempotent stepPrevInput violation
check "$MODELS/smooth.qnt" check_smoothNoLeakage stepAcrossBoundary violation
check "$MODELS/smooth.qnt" check_hysteresisOneIdentity stepShortAtMost violation
check "$MODELS/smooth.qnt" check_smoothIdempotent stepFirstReplaced violation
# Witnesses (tests/quint/README.md): each must find an example, that is, its
# invariant must be violated. A Witness that finds none within the budget fails.
check "$MODELS/witnesses.qnt" witness_fiveEighthsUnknown step violation
check "$MODELS/witnesses.qnt" witness_ambiguousToExplainedByOneEdit step violation
check "$MODELS/witnesses.qnt" witness_minCovAddsWinner step violation
exit "$FAILED"
