#!/usr/bin/env bash
# Runs one Quint Witness and prints its example as readable text.
# Usage: ./tools/quint_witness.sh <model.qnt> <witness_name> [seed]
#   e.g. ./tools/quint_witness.sh tests/quint/witnesses.qnt witness_minCovAddsWinner 1
# A Witness is a `val witness_<name>` that is false exactly in the states that
# answer a question; `quint run --invariant` then violates it and the last state
# of the trace is the example (tests/quint/README.md). The trace goes to a
# temporary directory, never to tests/quint/traces/.
# Run inside `nix develop` (quint and python3 come from the dev shell).
# Exit codes: 0 an example was printed, or none was found within the budget
# (a message says so; this does not prove none exists), 2 usage or tool failure
# (bad arguments, name not `witness_...` or absent from the model, quint or
# python3 missing, quint failed without a verdict).
set -u
MAX_SAMPLES=10000
MAX_STEPS=10
USAGE="usage: $0 <model.qnt> <witness_name> [seed]"
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "$USAGE" >&2
  exit 2
fi
MODEL="$1"
WITNESS="$2"
SEED="${3:-1}"
case "$WITNESS" in
  witness_?*) ;;
  *) echo "error: witness name must start with witness_: $WITNESS" >&2; echo "$USAGE" >&2; exit 2 ;;
esac
case "$SEED" in
  ''|*[!0-9]*) echo "error: seed must be a non-negative integer: $SEED" >&2; echo "$USAGE" >&2; exit 2 ;;
esac
if [ ! -f "$MODEL" ]; then
  echo "error: model not found: $MODEL" >&2
  exit 2
fi
if ! grep -Eq "^[[:space:]]*val[[:space:]]+${WITNESS}([[:space:]]|=|:|$)" "$MODEL"; then
  echo "error: no val $WITNESS in $MODEL" >&2
  echo "$USAGE" >&2
  exit 2
fi
for tool in quint python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: $tool not found on PATH (run inside nix develop)" >&2
    exit 2
  fi
done
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ITF="$TMP/witness.itf.json"
LOG="$TMP/quint.log"
quint run "$MODEL" --step step --invariant "$WITNESS" --max-samples "$MAX_SAMPLES" --max-steps "$MAX_STEPS" --seed "$SEED" --out-itf "$ITF" >"$LOG" 2>&1
STATUS=$?
if [ "$STATUS" -eq 0 ]; then
  echo "no example in $MAX_SAMPLES samples; this does not prove none exists"
  exit 0
fi
if [ ! -s "$ITF" ]; then
  echo "error: quint run failed without a verdict (exit $STATUS):" >&2
  cat "$LOG" >&2
  exit 2
fi
python3 - "$ITF" "$WITNESS" "$SEED" <<'PY'
import json
import sys

path, witness, seed = sys.argv[1], sys.argv[2], sys.argv[3]


def show(v, ind):
    pad = "  " * ind
    if isinstance(v, dict):
        if "#bigint" in v:
            return v["#bigint"]
        if "#set" in v:
            return "Set(" + ", ".join(show(x, 0) for x in v["#set"]) + ")"
        if "#map" in v:
            return "Map(" + ", ".join(show(k, 0) + " -> " + show(x, 0) for k, x in v["#map"]) + ")"
        if "#tup" in v:
            return "(" + ", ".join(show(x, 0) for x in v["#tup"]) + ")"
        if "tag" in v and "value" in v:
            inner = show(v["value"], ind)
            return v["tag"] if inner == "()" else v["tag"] + "(" + inner + ")"
        if all(not isinstance(x, (dict, list)) or show(x, 0).count("\n") == 0 for x in v.values()) and len(v) <= 4:
            return "{" + ", ".join(k + ": " + show(x, 0) for k, x in sorted(v.items())) + "}"
        return "{\n" + "".join(pad + "  " + k + ": " + show(x, ind + 1) + "\n" for k, x in sorted(v.items())) + pad + "}"
    if isinstance(v, list):
        if all(not isinstance(x, (dict, list)) for x in v):
            return "[" + ", ".join(show(x, 0) for x in v) + "]"
        return "[\n" + "".join(pad + "  " + show(x, ind + 1) + "\n" for x in v) + pad + "]"
    if isinstance(v, bool):
        return "true" if v else "false"
    return json.dumps(v)


with open(path) as f:
    trace = json.load(f)
states = trace["states"]
last = states[-1]
print("example for %s (seed %s), last state (state %d):" % (witness, seed, len(states) - 1))
for key in sorted(k for k in last if not k.startswith("#") and not k.startswith("mbt::")):
    print("%s: %s" % (key, show(last[key], 0)))
PY
STATUS=$?
if [ "$STATUS" -ne 0 ]; then
  echo "error: could not read the trace written by quint" >&2
  exit 2
fi
exit 0
