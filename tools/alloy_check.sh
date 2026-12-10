#!/usr/bin/env bash
# Alloy 6 model checks for LASP structural, schema, and cursor models. A report
# like tools/quint_check.sh, NOT a gate: zig build test never calls it.
# Usage: ./tools/alloy_check.sh [MODELS_DIR]   (default tests/alloy)
# Run inside `nix develop` (alloy6 comes from the dev shell).
#
# Per model (.als):
#   Source lint   every `assert` and every `run`-invoked `pred` (or inline `run`)
#                 has a `// Source:` line within 3 lines above it, and no
#                 // Source: block cites a code location (`src/` or `*.zig:<digits>`).
#   Assertions    normal `check <Name>` commands must be UNSAT (0 solutions).
#   Mutants       `check Mutant*` / `check mutant_*` must be SAT (>= 1 solution).
#   Witnesses     `run <Name>` commands must be SAT (>= 1 solution).
#
# Exit codes: 0 every check as expected, 1 a verdict or lint failed, 2 alloy6/files missing.
set -u
MODELS="${1:-tests/alloy}"
FAILED=0

if ! command -v alloy6 >/dev/null 2>&1; then
  echo "error: alloy6 not found on PATH (run inside nix develop: nix develop --command $0)" >&2
  exit 2
fi

if [ ! -d "$MODELS" ]; then
  echo "error: model directory not found: $MODELS" >&2
  exit 2
fi

shopt -s nullglob
ALS_FILES=("$MODELS"/*.als)
shopt -u nullglob
if [ "${#ALS_FILES[@]}" -eq 0 ]; then
  echo "error: no .als files found in $MODELS" >&2
  exit 2
fi

echo "alloy6 $(alloy6 version 2>/dev/null | head -n1)"

lint_sources() {
  local file="$1" report
  report="$(awk '
    function cites(s) { return s ~ /src\// || s ~ /\.zig:[0-9]/ }
    { line[NR] = $0 }
    END {
      n = 0
      # Collect pred names invoked by `run <name>`
      for (i = 1; i <= NR; i++) {
        if (line[i] ~ /^[ \t]*run[ \t]+[A-Za-z_][A-Za-z0-9_]*/) {
          pname = line[i]
          sub(/^[ \t]*run[ \t]+/, "", pname)
          sub(/[^A-Za-z0-9_].*/, "", pname)
          run_preds[pname] = i
        }
      }
      # Check // Source: blocks for code citations
      for (i = 1; i <= NR; i++) {
        if (line[i] ~ /^[ \t]*\/\/ Source:/) {
          j = i
          do {
            if (cites(line[j])) { printf "  line %d cites a code location: %s\n", j, line[j]; bad++ }
            j++
          } while (j <= NR && line[j] ~ /^[ \t]*\/\/ / && line[j] !~ /^[ \t]*\/\/ Source:/)
        }
      }
      # Check every assert and every run-invoked pred (or inline run {})
      for (i = 1; i <= NR; i++) {
        is_target = 0
        kind = ""
        name = ""
        if (line[i] ~ /^[ \t]*assert[ \t]+[A-Za-z_][A-Za-z0-9_]*/) {
          is_target = 1; kind = "assert"
          name = line[i]; sub(/^[ \t]*assert[ \t]+/, "", name); sub(/[^A-Za-z0-9_].*/, "", name)
        } else if (line[i] ~ /^[ \t]*pred[ \t]+[A-Za-z_][A-Za-z0-9_]*/) {
          pname = line[i]; sub(/^[ \t]*pred[ \t]+/, "", pname); sub(/[^A-Za-z0-9_].*/, "", pname)
          if (pname in run_preds || pname ~ /^witness/) {
            is_target = 1; kind = "pred"; name = pname
          }
        } else if (line[i] ~ /^[ \t]*run[ \t]*\{/) {
          is_target = 1; kind = "run"; name = "inline"
        }
        if (is_target) {
          n++
          found = 0
          for (k = i - 3; k < i; k++) if (k >= 1 && line[k] ~ /^[ \t]*\/\/ Source:/) found = 1
          if (!found) {
            printf "  line %d: %s %s has no // Source: line within three lines above\n", i, kind, name
            bad++
          }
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
    echo "PASS  source lint $file ($count assert/witness items)"
  else
    echo "FAIL  source lint $file"
    printf '%s\n' "$details"
    FAILED=1
  fi
}

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

for f in "${ALS_FILES[@]}"; do
  lint_sources "$f"
done

for f in "${ALS_FILES[@]}"; do
  # architecture.als is checked with live facts via alloy_arch_check.sh unless it has self-contained commands
  stem="$(basename "$f" .als)"
  out_dir="$TMP_ROOT/$stem"
  if ! grep -Eq '^[ \t]*(check|run)[ \t]+' "$f"; then
    echo "SKIP  $f (library/policy module with no standalone commands)"
    continue
  fi
  exec_out="$(alloy6 exec -f -o "$out_dir" -c '*' -t json "$f" 2>&1 </dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$out_dir/receipt.json" ]; then
    echo "FAIL  exec $f (exit $rc)"
    printf '%s\n' "$exec_out" | head -n 20
    FAILED=1
    continue
  fi

  if ! python3 - "$f" "$out_dir/receipt.json" <<'PY'
import json, sys

model, receipt_path = sys.argv[1], sys.argv[2]
with open(receipt_path) as fh:
    data = json.load(fh)

cmds = data.get("commands", {})
if not cmds:
    print(f"FAIL  {model}: no commands executed in receipt.json")
    sys.exit(1)

bad = False
for name, info in cmds.items():
    ctype = info.get("type", "")
    has_sol = len(info.get("solution", [])) > 0
    is_mutant = name.startswith("Mutant") or name.startswith("mutant_")
    if ctype == "check" and is_mutant:
        if has_sol:
            print(f"PASS  {model}  check {name}: violated as expected (SAT)")
        else:
            print(f"FAIL  {model}  check {name}: expected counterexample (SAT), got UNSAT")
            bad = True
    elif ctype == "check":
        if not has_sol:
            print(f"PASS  {model}  check {name} (UNSAT)")
        else:
            print(f"FAIL  {model}  check {name}: counterexample found (SAT)")
            bad = True
    elif ctype == "run":
        if has_sol:
            print(f"PASS  {model}  run {name} (SAT)")
        else:
            print(f"FAIL  {model}  run {name}: expected witness (SAT), got UNSAT")
            bad = True
    else:
        print(f"FAIL  {model}  {name}: unknown command type {ctype!r}")
        bad = True

sys.exit(1 if bad else 0)
PY
  then
    FAILED=1
  fi
done

exit "$FAILED"
