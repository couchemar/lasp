#!/usr/bin/env bash
# Export and drift-check the pinned Alloy solutions that `zig build test` replays
# (src/alloy_replay_test.zig). Run by tools/gates.sh (the default tier checks the
# changed models, --full all of them); zig build test never calls it and never
# needs Alloy or Java.
# Usage: ./tools/alloy_instances.sh [--check [--changed]] [--model <name>] [--jobs N] [INSTANCES_DIR]
#        (default instances dir tests/alloy/instances). With --model, only that
#        model's pinned commands run (the cap total still covers the whole dir).
#        --jobs N runs up to N alloy6 processes at once (default 4, a positive integer;
#        1 is serial). Each command is one alloy6 process with its own log, and the
#        results are printed in the order of the PINNED list whatever N is.
# Run inside `nix develop` (alloy6 comes from the dev shell).
#
#   (no flag)  Re-run every pinned command and write <INSTANCES_DIR>/<model>/<command>.json.
#              Files that are not pinned are reported, never deleted.
#   --check    Re-run the same commands into a temp dir and compare with the checked-in
#              files after dropping the volatile fields (duration, localtime, utctime,
#              timezone, timestamp, builddate). Reports MISSING, DRIFT and EXTRA files.
#   --check --changed
#              What the default tier of tools/gates.sh runs (the `alloy_instances` row; the
#              full --check is the `alloy_instances_full` row under --full). Per model with a pinned command,
#              `python3 tools/models.py fingerprint` digests the model, its local opens,
#              its pinned command names and instance files and the alloy6/java version
#              lines; a digest equal to the one recorded under .gates/models/ (override
#              with MODELS_FINGERPRINT_DIR) after a passing check prints
#              `SKIP  <model>: unchanged` and starts no alloy6 for it. Other models are
#              checked as above and, when all their commands pass, their fingerprint is
#              recorded. The EXTRA scan and the cap always cover the whole directory.
#              The `open` lines are read with lasp (`.bin/lasp`, or the binary named
#              by LASP_BIN); without it --changed fails with exit 2. A fresh checkout has no
#              fingerprints, so its first run checks every model. The digest does not cover
#              this script's export code or an Alloy or JVM option; the full --check does.
#
# Export format: alloy6 6.2.0's `-t json` writer drops atoms from `values` (for
# example `Event$0` of witnessUnclosedMasksClosed, present in the XML export of the
# same solution), so the script exports `-t xml`, which is complete, and converts it
# to JSON: {"command", "instances": [{"skolems": {name: {"arity", "data"}},
# "values": {atom: {field: [[atom, ...], ...]}}}]}. A field's tuples drop their first
# column (the owning atom), as in Alloy's own JSON; every atom of a non-builtin sig
# is listed, with an empty list for an empty field.
#
# Both modes enforce the size cap: all files under INSTANCES_DIR together must stay at
# or below the Alloy instances cap in tools/caps.inc.
#
# Pinned commands (model:command). The replay table in src/alloy_replay_test.zig must
# name exactly these files; a pinned command with no replay case, or the reverse, is
# found by `zig build test`.
#
# Exit codes: 0 all as expected, 1 drift, missing/extra file or size cap exceeded,
# 2 alloy6, python3 or the model files are missing.
set -u

PINNED=(
  "intervals:witnessUnclosedMasksClosed"
  "intervals:MutantInnerThanLongerWinsBreaksContainment"
  "intervals:MutantInnerThanNoTiebreakLeavesTies"
  "intervals:MutantInnerThanNonStrictBreaksOrder"
  "intervals:witnessNestedSpansSelectInner"
  "intervals:MutantInnermostLongerWinsPicksOuter"
  "intervals:MutantInnermostNoTiebreakHasNoWinner"
  "intervals:MutantProseGrammarEligibleForCandidate"
  "intervals:MutantCandidatesIgnoreLanguage"
  "intervals:MutantAssignClassesSplitsAcrossGrammars"
  "token_vocab:witnessLongestOnly"
  "token_vocab:witnessOverrideKeepsPosition"
  "token_vocab:witnessRemovalExposesLater"
  "token_vocab:witnessImplicitKeywordFirst"
  "token_vocab:witnessFragmentOverrideThroughFragment"
  "token_vocab:witnessMergeOnlyCycle"
  "automaton:witnessSkipOptionalTerminalUnconsumed"
  "automaton:witnessGreedyFirstOptionalShadowing"
  "engine_cursor:witnessPositionRejectionKeepsLonger"
  "engine_cursor:witnessRewindFindsInnerMatch"
  "engine_cursor:MutantNoEofRewindDropsTailMatch"
  "engine_cursor:MutantCurrentPrefixRejectDropsLonger"
  "grammar_schema:MutantNoDefaultFitsKind"
  "grammar_schema:MutantNoPresetListing"
  "grammar_schema:MutantNoRequiredHasNoDefault"
  "grammar_schema:MutantNoExtendOnNamedList"
  "grammar_schema:MutantNoReplaceRowsHaveAbsent"
  "grammar_schema:witnessCommentsReplace"
  "grammar_schema:witnessIntegerRowWithDefault"
  "grammar_schema:witnessNamedListExtendFromPreset"
  "grammar_schema:witnessBooleanRowWithDefault"
  "grammar_schema:MutantArrayFitsAnyValue"
  "grammar_schema:witnessArrayRowStringDefault"
  "balanced:witnessNestedSquareHidesSeparator"
  "balanced:witnessStrayCloser"
  "balanced:witnessRecovery"
  "balanced:witnessTriviaOnly"
  "balanced:witnessTailOnOwnOpen"
  "balanced:witnessOwnPairNestedInOwn"
  "balanced:MutantSinglePopNoRecovery"
  "balanced:MutantStrayCloserPops"
  "balanced:MutantStartAfterTail"
  "balanced:MutantTriviaIsContent"
  "balanced:MutantNestedPairsFlat"
  "balanced:MutantNestedOpenNotContent"
  "pairing:witnessNestedHidesSeparator"
  "pairing:witnessAnchorOverlap"
  "pairing:witnessScopeOwnLast"
  "pairing:witnessSharedCloser"
  "pairing:witnessScopeSharedCloser"
  "pairing:MutantOpenerTextIsPair"
  "pairing:MutantScopeOuterPops"
  "pairing:MutantFifoPairs"
)
MODELS="tests/alloy"
# shellcheck source=tools/caps.inc
. "$(dirname "$0")/caps.inc"
CAP="$ALLOY_INSTANCES_CAP"
CHECK=0
INSTANCES="tests/alloy/instances"
FAILED=0
CHANGED=0
FAILED_MODELS=" "
JOBS=4

MODEL_FILTER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --changed) CHANGED=1 ;;
    --model)
      [ $# -ge 2 ] || { echo "error: --model needs a model name" >&2; exit 2; }
      MODEL_FILTER="$2"; shift ;;
    --model=*) MODEL_FILTER="${1#--model=}"; [ -n "$MODEL_FILTER" ] || { echo "error: --model needs a model name" >&2; exit 2; } ;;
    --jobs)
      [ $# -ge 2 ] || { echo "error: --jobs needs a positive integer" >&2; exit 2; }
      JOBS="$2"; shift ;;
    --jobs=*) JOBS="${1#--jobs=}" ;;
    -*) echo "error: unknown flag: $1" >&2; exit 2 ;;
    *) INSTANCES="$1" ;;
  esac
  shift
done
case "$JOBS" in
  ''|*[!0-9]*|0|0[0-9]*) echo "error: --jobs needs a positive integer" >&2; exit 2 ;;
esac
if [ -n "$MODEL_FILTER" ]; then
  FILTERED=()
  for entry in "${PINNED[@]}"; do
    [ "${entry%%:*}" = "$MODEL_FILTER" ] && FILTERED+=("$entry")
  done
  if [ "${#FILTERED[@]}" -eq 0 ]; then
    echo "error: unknown model: $MODEL_FILTER" >&2
    exit 2
  fi
  PINNED=("${FILTERED[@]}")
fi
if [ "$CHANGED" -eq 1 ] && [ "$CHECK" -eq 0 ]; then
  echo "error: --changed needs --check" >&2
  exit 2
fi
ALL_PINNED=("${PINNED[@]}")

for tool in alloy6 python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: $tool not found on PATH (run inside nix develop: nix develop --command $0)" >&2
    exit 2
  fi
done

MODEL_NAMES=()
for entry in "${PINNED[@]}"; do
  model="${entry%%:*}"
  case " ${MODEL_NAMES[*]:-} " in *" $model "*) ;; *) MODEL_NAMES+=("$model") ;; esac
  if [ ! -f "$MODELS/$model.als" ]; then
    echo "error: model not found: $MODELS/$model.als" >&2
    exit 2
  fi
done

echo "alloy6 $(alloy6 version 2>/dev/null | head -n1)"

# The pinned command names of one model, comma-separated.
pinned_commands() {
  local entry list=""
  for entry in "${ALL_PINNED[@]}"; do
    [ "${entry%%:*}" = "$1" ] && list="$list${list:+,}${entry#*:}"
  done
  printf '%s' "$list"
}
# fingerprint <model> [--record 0]: the one digest, in tools/models.py.
fingerprint() {
  local model="$1"; shift
  python3 "$(dirname "$0")/models.py" fingerprint "$model" --commands "$(pinned_commands "$model")" --instances "$INSTANCES" "$@"
}
if [ "$CHANGED" -eq 1 ]; then
  KEPT=()
  CHECKED_MODELS=()
  for model in "${MODEL_NAMES[@]}"; do
    if ! answer="$(fingerprint "$model")"; then
      echo "error: fingerprint failed for $model" >&2
      exit 2
    fi
    case "${answer#* }" in
      hit) echo "SKIP  $model: unchanged"; continue ;;
      unreadable) echo "fingerprint unreadable, exporting $model" ;;
    esac
    CHECKED_MODELS+=("$model")
    for entry in "${PINNED[@]}"; do
      [ "${entry%%:*}" = "$model" ] && KEPT+=("$entry")
    done
  done
  PINNED=(${KEPT[@]+"${KEPT[@]}"})
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# Run one pinned command per alloy6 process (a whole-model run also proves the
# UNSAT laws, which is alloy_check.sh's job and costs minutes; alloy6 exec accepts
# only one -c per process, and a wildcard would also select unpinned commands).
# Up to $JOBS processes run at once. A worker prints nothing: it leaves the solution
# in $TMP_ROOT/<model>/<command>.d/<command>-solution-0.xml, the log in
# $TMP_ROOT/<model>-<command>.log and the exit status in $TMP_ROOT/<model>/<command>.rc,
# so the loop below reports in PINNED order whatever the job count is.
run_one() {
  local entry="$1" model command
  model="${entry%%:*}"
  command="${entry#*:}"
  mkdir -p "$TMP_ROOT/$model/$command.d"
  alloy6 exec -f -o "$TMP_ROOT/$model/$command.d" -c "$command" -t xml "$MODELS/$model.als" >"$TMP_ROOT/$model-$command.log" 2>&1 </dev/null
  echo "$?" >"$TMP_ROOT/$model/$command.rc"
}
export -f run_one
export TMP_ROOT MODELS
if [ "${#PINNED[@]}" -gt 0 ]; then
  printf '%s\n' "${PINNED[@]}" | xargs -P "$JOBS" -I{} bash -c 'run_one "$1"' _ {}
fi

# Converts one Alloy XML solution (arg 1) to the JSON layout above (arg 2).
to_json() {
  python3 - "$1" "$2" <<'PY'
import json, sys
import xml.etree.ElementTree as ET
inst = ET.parse(sys.argv[1]).getroot().find("instance")
sigs, parent = {}, {}
for sig in inst.findall("sig"):
    if sig.get("builtin") == "yes":
        continue
    sigs[sig.get("ID")] = [a.get("label") for a in sig.findall("atom")]
    parent[sig.get("ID")] = sig.get("parentID")
fields = {}
for f in inst.findall("field"):
    rows = [[a.get("label") for a in t.findall("atom")] for t in f.findall("tuple")]
    fields.setdefault(f.get("parentID"), []).append((f.get("label"), rows))
values = {}
for sid, atoms in sigs.items():
    chain, cur = [], sid
    while cur in sigs:
        chain.append(cur)
        cur = parent[cur]
    for atom in atoms:
        entry = values.setdefault(atom, {})
        for s in chain:
            for name, rows in fields.get(s, []):
                entry[name] = [r[1:] for r in rows if r[0] == atom]
skolems = {}
for sk in inst.findall("skolem"):
    data = [[a.get("label") for a in t.findall("atom")] for t in sk.findall("tuple")]
    skolems[sk.get("label")] = {"arity": len(data[0]) if data else 0, "data": data}
doc = {"command": inst.get("command"), "instances": [{"skolems": skolems, "values": values}]}
with open(sys.argv[2], "w") as fh:
    json.dump(doc, fh, sort_keys=True, indent=1)
    fh.write("\n")
PY
}

# Prints a JSON document without its volatile fields, keys sorted, one canonical form.
normalize() {
  python3 - "$1" <<'PY'
import json, sys
VOLATILE = ("duration", "localtime", "utctime", "timezone", "timestamp", "builddate")
with open(sys.argv[1]) as fh:
    data = json.load(fh)
def strip(node):
    if isinstance(node, dict):
        return {k: strip(v) for k, v in node.items() if k not in VOLATILE}
    if isinstance(node, list):
        return [strip(v) for v in node]
    return node
print(json.dumps(strip(data), sort_keys=True, indent=1))
PY
}

for entry in ${PINNED[@]+"${PINNED[@]}"}; do
  model="${entry%%:*}"
  command="${entry#*:}"
  xml="$TMP_ROOT/$model/$command.d/$command-solution-0.xml"
  fresh="$TMP_ROOT/$model/$command.json"
  target="$INSTANCES/$model/$command.json"
  rc_file="$TMP_ROOT/$model/$command.rc"
  if [ ! -f "$rc_file" ]; then
    echo "FAIL  exec $MODELS/$model.als -c $command: no exit status"
    FAILED=1; FAILED_MODELS="$FAILED_MODELS$model "
    continue
  fi
  if [ "$(cat "$rc_file")" != "0" ]; then
    echo "FAIL  exec $MODELS/$model.als -c $command"
    head -n 20 "$TMP_ROOT/$model-$command.log"
    FAILED=1; FAILED_MODELS="$FAILED_MODELS$model "
    continue
  fi
  if [ ! -f "$xml" ]; then
    echo "FAIL  $model $command: alloy6 wrote no solution (command missing or UNSAT)"
    FAILED=1; FAILED_MODELS="$FAILED_MODELS$model "
    continue
  fi
  if ! to_json "$xml" "$fresh"; then
    echo "FAIL  $model $command: cannot convert $xml"
    FAILED=1; FAILED_MODELS="$FAILED_MODELS$model "
    continue
  fi
  if [ "$CHECK" -eq 0 ]; then
    mkdir -p "$INSTANCES/$model"
    cp "$fresh" "$target"
    echo "WROTE $target"
  elif [ ! -f "$target" ]; then
    echo "MISSING  $target"
    FAILED=1; FAILED_MODELS="$FAILED_MODELS$model "
  elif diff <(normalize "$fresh") <(normalize "$target") >"$TMP_ROOT/diff.txt" 2>&1; then
    echo "PASS  $target"
  else
    echo "DRIFT  $target differs from a fresh export"
    head -n 10 "$TMP_ROOT/diff.txt"
    FAILED=1; FAILED_MODELS="$FAILED_MODELS$model "
  fi
done
# --changed: record the fingerprint of every checked model whose commands all passed.
if [ "$CHANGED" -eq 1 ]; then
  for model in ${CHECKED_MODELS[@]+"${CHECKED_MODELS[@]}"}; do
    case "$FAILED_MODELS" in *" $model "*) continue ;; esac
    if ! fingerprint "$model" --record 0 >/dev/null; then
      echo "error: cannot record the fingerprint of $model" >&2
      exit 2
    fi
  done
fi

# Files in INSTANCES that no pinned command names.
if [ -d "$INSTANCES" ]; then
  while IFS= read -r found; do
    rel="${found#"$INSTANCES"/}"
    if [ -n "$MODEL_FILTER" ] && [ "${rel%%/*}" != "$MODEL_FILTER" ]; then
      continue
    fi
    pinned=0
    for entry in "${ALL_PINNED[@]}"; do
      if [ "$rel" = "${entry%%:*}/${entry#*:}.json" ]; then pinned=1; fi
    done
    if [ "$pinned" -eq 0 ]; then
      echo "EXTRA  $found is not a pinned instance"
      FAILED=1
    fi
  done < <(find "$INSTANCES" -type f | sort)
  total="$(find "$INSTANCES" -type f -exec wc -c {} + | awk 'END { print $1 + 0 }')"
else
  total=0
fi
if [ "$total" -gt "$CAP" ]; then
  echo "FAIL  instances total $total bytes, cap is $CAP bytes (512 KiB)"
  FAILED=1
else
  echo "PASS  instances total $total bytes (cap $CAP bytes)"
fi

exit "$FAILED"
