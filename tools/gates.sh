#!/usr/bin/env bash
# Gate runner: runs the catalog in tools/gates.catalog and writes a record
# (JSON + Markdown + per-check logs) under .gates/ (or --out). Results are
# cited by record path + Tree_Id (docs/testing.md "Verification budget").
# Usage: tools/gates.sh [--reports] [--models[=<list|all>]] [--full]
#                       [--only <id>[,<id>...]] [--out <dir>] [--fail-fast]
#                       [--catalog <file>] [--bin <path>]
#        tools/gates.sh --list
#        tools/gates.sh --verify <record.json>
#        tools/gates.sh --caps
# Run from the repository root inside `nix develop`. The runner never uses
# .bin/lasp, never bakes it, and never runs git add/commit/restore/stash/
# reset/rm; it writes only its record directory.
# Exit codes: 0 verdict pass, 1 verdict fail, 2 usage error or verdict
# error, 130 interrupted.
set -u

usage() {
  echo "usage: $0 [--reports] [--models[=<list|all>]] [--full] [--only <id>[,<id>...]] [--out <dir>] [--fail-fast] [--catalog <file>] [--bin <path>]"
  echo "       $0 --list | $0 --verify <record.json> | $0 --caps"
}

fatal() {
  echo "error: $1" >&2
  exit 2
}

[ -f build.zig ] || fatal "run from the repository root (build.zig not found)"
for tool in zig git python3; do
  command -v "$tool" >/dev/null 2>&1 || fatal "$tool not found on PATH (run inside nix develop: nix develop --command tools/gates.sh)"
done

. "$(dirname "$0")/caps.inc"

CATALOG="tools/gates.catalog"
BIN="zig-out/bin/lasp"
OUT=".gates"
ONLY=""
REPORTS=0
MODELS_MODE=""          # "", "hash", "all", or a comma list
FAIL_FAST=0
LIST_ONLY=0
CAPS_ONLY=0
VERIFY_FILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --list) LIST_ONLY=1 ;;
    --caps) CAPS_ONLY=1 ;;
    --verify)
      [ $# -ge 2 ] || { usage >&2; fatal "--verify needs a record file"; }
      VERIFY_FILE="$2"; shift ;;
    --verify=*)
      VERIFY_FILE="${1#--verify=}"; [ -n "$VERIFY_FILE" ] || { usage >&2; fatal "--verify needs a record file"; } ;;
    --reports) REPORTS=1 ;;
    --full) REPORTS=1; MODELS_MODE="all" ;;
    --models) MODELS_MODE="hash" ;;
    --models=*) MODELS_MODE="${1#--models=}"; [ -n "$MODELS_MODE" ] || { usage >&2; fatal "--models needs a list or all"; } ;;
    --only)
      [ $# -ge 2 ] || { usage >&2; fatal "--only needs a check id list"; }
      ONLY="$2"; shift ;;
    --only=*) ONLY="${1#--only=}"; [ -n "$ONLY" ] || { usage >&2; fatal "--only needs a check id list"; } ;;
    --out)
      [ $# -ge 2 ] || { usage >&2; fatal "--out needs a directory"; }
      OUT="$2"; shift ;;
    --out=*) OUT="${1#--out=}"; [ -n "$OUT" ] || { usage >&2; fatal "--out needs a directory"; } ;;
    --fail-fast) FAIL_FAST=1 ;;
    --catalog)
      [ $# -ge 2 ] || { usage >&2; fatal "--catalog needs a file"; }
      CATALOG="$2"; shift ;;
    --catalog=*) CATALOG="${1#--catalog=}"; [ -n "$CATALOG" ] || { usage >&2; fatal "--catalog needs a file"; } ;;
    --bin)
      [ $# -ge 2 ] || { usage >&2; fatal "--bin needs a path"; }
      BIN="$2"; shift ;;
    --bin=*) BIN="${1#--bin=}"; [ -n "$BIN" ] || { usage >&2; fatal "--bin needs a path"; } ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; fatal "unknown argument: $1" ;;
  esac
  shift
done

case "$BIN" in
  .bin/lasp|*/.bin/lasp) fatal "--bin must not be the baked copy: $BIN" ;;
esac
if [ -z "$VERIFY_FILE" ] && [ "$CAPS_ONLY" -eq 0 ] && [ "$LIST_ONLY" -eq 0 ]; then
  [ -x "$BIN" ] || fatal "--bin is not an executable file: $BIN"
fi

# verify + caps modes need no catalog.
if [ -n "$VERIFY_FILE" ]; then
  exec python3 - "$VERIFY_FILE" <<'PYEOF'
import hashlib, json, subprocess, sys

def tree_id():
    diff = subprocess.run(["git", "diff", "HEAD", "--binary"], capture_output=True).stdout
    h = hashlib.sha256(diff)
    files = subprocess.run(["git", "ls-files", "-o", "--exclude-standard", "-z"],
                           capture_output=True).stdout.split(b"\0")
    for f in sorted(x for x in files if x):
        path = f.decode()
        with open(path, "rb") as fh:
            h.update(path.encode())
            h.update(hashlib.sha256(fh.read()).digest())
    head = subprocess.run(["git", "rev-parse", "--short=7", "HEAD"],
                          capture_output=True, text=True).stdout.strip()
    return f"{head}:{h.hexdigest()[:12]}"

try:
    with open(sys.argv[1]) as fh:
        rec = json.load(fh)
except (OSError, ValueError) as e:
    print(f"error: cannot read record {sys.argv[1]}: {e}", file=sys.stderr)
    sys.exit(2)
if rec.get("schema") != 1:
    print(f"error: unknown record schema: {rec.get('schema')!r}", file=sys.stderr)
    sys.exit(2)
git = rec.get("git", {})
current = tree_id()
if git.get("tree_changed_during_run") or current != git.get("tree_id_end", git.get("tree_id")):
    print(f"STALE: tree changed since {rec.get('finished_utc', '?')}")
    sys.exit(1)
print("CURRENT")
sys.exit(0)
PYEOF
fi

if [ "$CAPS_ONLY" -eq 1 ]; then
  rc=0
  cap_line quint_traces tests/quint/traces "$QUINT_TRACES_CAP" || rc=$?
  [ "$rc" -eq 2 ] && exit 2
  [ "$rc" -ne 0 ] && exit 1
  cap_line alloy_instances tests/alloy/instances "$ALLOY_INSTANCES_CAP" || rc=$?
  [ "$rc" -eq 2 ] && exit 2
  [ "$rc" -ne 0 ] && exit 1
  exit 0
fi

[ -r "$CATALOG" ] || fatal "catalog not readable: $CATALOG"

# Catalog validation (one python pass): 5 tab columns per data row,
# tier/kind enums, requires patterns compile.
python3 - "$CATALOG" <<'PYEOF' || exit 2
import re, sys
path = sys.argv[1]
bad = []
for nr, line in enumerate(open(path), 1):
    line = line.rstrip("\n")
    if not line or line.startswith("#") or line == "id\ttier\tkind\trequires\tcommand":
        continue
    cols = line.split("\t")
    if len(cols) not in (5, 6):
        bad.append(f"{path}:{nr}: expected 5 or 6 tab-separated columns, found {len(cols)}")
        continue
    cid, tier, kind, requires, _cmd = cols[:5]
    if len(cols) == 6 and not cols[5].isdigit():
        bad.append(f"{path}:{nr}: bad limit_seconds {cols[5]!r}")
    if tier not in ("default", "reports", "models"):
        bad.append(f"{path}:{nr}: unknown tier {tier!r}")
    if kind not in ("gate", "report"):
        bad.append(f"{path}:{nr}: unknown kind {kind!r}")
    if requires != "-":
        for pat in requires.split(" ;; "):
            try:
                re.compile(pat)
            except re.error as e:
                bad.append(f"{path}:{nr}: bad requires pattern {pat!r}: {e}")
for b in bad:
    print(f"error: {b}", file=sys.stderr)
sys.exit(1 if bad else 0)
PYEOF

# --- catalog ---------------------------------------------------------
IDS=(); TIERS=(); KINDS=(); REQS=(); CMDS=(); LIMITS=()
while IFS=$'\t' read -r cid tier kind req cmd limit; do
  case "$cid" in
    ''|\#*) continue ;;
    id) [ "$tier" = "tier" ] && continue ;;
  esac
  IDS+=("$cid"); TIERS+=("$tier"); KINDS+=("$kind"); REQS+=("$req"); CMDS+=("$cmd"); LIMITS+=("${limit:-0}")
done < "$CATALOG"

index_of() {
  local i
  for i in "${!IDS[@]}"; do
    [ "${IDS[$i]}" = "$1" ] && { echo "$i"; return 0; }
  done
  return 1
}

if [ "$LIST_ONLY" -eq 1 ]; then
  printf '%-22s %-9s %-7s %s\n' "id" "tier" "kind" "command"
  for i in "${!IDS[@]}"; do
    printf '%-22s %-9s %-7s %s\n' "${IDS[$i]}" "${TIERS[$i]}" "${KINDS[$i]}" "${CMDS[$i]}"
  done
  exit 0
fi

export GATES_OUT="$OUT"

# --- selection -------------------------------------------------------
declare -A SELECTED=()
select_row() { SELECTED["$1"]=1; }

if [ -n "$ONLY" ]; then
  OLD_IFS="$IFS"; IFS=','
  for id in $ONLY; do
    IFS="$OLD_IFS"
    [ -n "$id" ] || continue
    if ! index_of "$id" >/dev/null; then
      fatal "unknown check id: $id"
    fi
    select_row "$id"
    IFS=','
  done
  IFS="$OLD_IFS"
else
  for i in "${!IDS[@]}"; do
    case "${TIERS[$i]}" in
      default) select_row "${IDS[$i]}" ;;
      reports) [ "$REPORTS" -eq 1 ] && select_row "${IDS[$i]}" ;;
      models) [ -n "$MODELS_MODE" ] && select_row "${IDS[$i]}" ;;
    esac
  done
fi

# Model selection inside the models tier.
if [ -n "$MODELS_MODE" ] && [ -z "$ONLY" ]; then
  MODEL_IDS=()
  for i in "${!IDS[@]}"; do
    case "${IDS[$i]}" in alloy:*) MODEL_IDS+=("${IDS[$i]}") ;; esac
  done
  if [ "$MODELS_MODE" = "all" ]; then
    : # every alloy row stays selected
  elif [ "$MODELS_MODE" = "hash" ]; then
    # D-hash: select a model when its .als hash differs from the newest
    # passing record that ran it (or no passing record exists).
    SELECTED_MODELS="$(python3 - "${MODEL_IDS[@]}" <<'PYEOF'
import glob, hashlib, json, os, sys
out = os.environ.get("GATES_OUT", ".gates")
records = []
if os.path.isdir(out):
    for p in sorted(glob.glob(os.path.join(out, "*.json")), reverse=True):
        try:
            with open(p) as fh:
                records.append(json.load(fh))
        except (OSError, ValueError):
            continue
selected = []
for cid in sys.argv[1:]:
    model = cid.split(":", 1)[1]
    path = f"tests/alloy/{model}.als"
    try:
        cur = hashlib.sha256(open(path, "rb").read()).hexdigest()
    except OSError:
        selected.append(cid)
        continue
    last_pass = None
    for rec in records:
        for chk in rec.get("checks", []):
            if chk.get("id") == cid and chk.get("status") == "pass":
                last_pass = chk.get("model_sha256")
                break
        if last_pass is not None:
            break
    if last_pass != cur:
        selected.append(cid)
print(" ".join(selected))
PYEOF
)"
    for i in "${!IDS[@]}"; do
      case "${IDS[$i]}" in
        alloy:*)
          case " $SELECTED_MODELS " in
            *" ${IDS[$i]} "*) ;;
            *) unset 'SELECTED[${IDS[$i]}]' ;;
          esac ;;
      esac
    done
  else
    # explicit comma list of model names
    for i in "${!IDS[@]}"; do
      case "${IDS[$i]}" in
        alloy:*)
          m="${IDS[$i]#alloy:}"
          case ",$MODELS_MODE," in
            *",$m,"*) ;;
            *) unset 'SELECTED[${IDS[$i]}]' ;;
          esac ;;
      esac
    done
    OLD_IFS="$IFS"; IFS=','
    for m in $MODELS_MODE; do
      IFS="$OLD_IFS"
      [ -f "tests/alloy/$m.als" ] || fatal "unknown model: $m"
      IFS=','
    done
    IFS="$OLD_IFS"
  fi
fi

# --- out dir ---------------------------------------------------------
export GATES_OUT="$OUT"
case "$OUT" in
  /*) OUT_ABS="$OUT" ;;
  *) OUT_ABS="$(pwd)/$OUT" ;;
esac
REPO_ROOT="$(pwd)"
case "$OUT_ABS" in
  "$REPO_ROOT"/*)
    { git check-ignore -q "$OUT" || git check-ignore -q "$OUT/"; } || fatal "--out inside the work tree must be git-ignored: $OUT"
    ;;
esac
mkdir -p "$OUT" 2>/dev/null || fatal "cannot create --out directory: $OUT"
[ -w "$OUT" ] || fatal "--out is not writable: $OUT"

# --- tree id ---------------------------------------------------------
compute_tree_id() {
  python3 - <<'PYEOF'
import hashlib, subprocess
diff = subprocess.run(["git", "diff", "HEAD", "--binary"], capture_output=True).stdout
h = hashlib.sha256(diff)
files = subprocess.run(["git", "ls-files", "-o", "--exclude-standard", "-z"],
                       capture_output=True).stdout.split(b"\0")
for f in sorted(x for x in files if x):
    path = f.decode()
    try:
        with open(path, "rb") as fh:
            data = fh.read()
    except OSError:
        continue
    h.update(path.encode())
    h.update(hashlib.sha256(data).digest())
head = subprocess.run(["git", "rev-parse", "--short=7", "HEAD"],
                      capture_output=True, text=True).stdout.strip() or "unknown"
print(f"{head}:{h.hexdigest()[:12]}")
PYEOF
}
HEAD_FULL="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
TREE_ID_START="$(compute_tree_id)"
START_EPOCH="$(date +%s)"
STARTED_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HEAD7="$(printf '%s' "$HEAD_FULL" | cut -c1-7)"
DIRTY=false
git diff --quiet HEAD 2>/dev/null && [ -z "$(git ls-files -o --exclude-standard)" ] || DIRTY=true

# Record stem (collision suffixes get -2, -3, ...).
STEM="$(date -u +%Y-%m-%dT%H-%M-%SZ)-$HEAD7"
[ "$DIRTY" = "true" ] && STEM="$STEM-dirty"
n=1
BASE_STEM="$STEM"
while [ -e "$OUT/$STEM.json" ] || [ -e "$OUT/$STEM.md" ]; do
  n=$((n + 1))
  STEM="$BASE_STEM-$n"
done
LOGDIR="$OUT/$STEM.logs"
mkdir -p "$LOGDIR" || fatal "cannot create log directory: $LOGDIR"
RESULTS="$(mktemp)"

STATUS_FILE="$(mktemp)"
git status --short > "$STATUS_FILE" 2>/dev/null || true
trap 'rm -f "$RESULTS" "$STATUS_FILE"' EXIT

# --- execution -------------------------------------------------------
INTERRUPTED=0
CHILD_PID=""
on_signal() {
  INTERRUPTED=1
  [ -n "$CHILD_PID" ] && kill "$CHILD_PID" 2>/dev/null
}
trap on_signal INT TERM

match_patterns() {
  # $1 = log file, $2 = requires column; prints matched lines joined by \037,
  # exits 1 printing the first missing pattern to stdout after a \001 marker.
  python3 - "$1" "$2" <<'PYEOF'
import re, sys
log = open(sys.argv[1], errors="replace").read().splitlines()
req = sys.argv[2]
if req == "-":
    sys.exit(0)
matched = []
for pat in req.split(" ;; "):
    rx = re.compile(pat)
    hit = next((ln for ln in log if rx.search(ln)), None)
    if hit is None:
        print("\x01" + pat)
        sys.exit(1)
    matched.append(hit)
print("\037".join(matched))
PYEOF
}

record_result() {
  # id kind status exit seconds reason command
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7" >> "$RESULTS"
}

STOP=0
for i in "${!IDS[@]}"; do
  id="${IDS[$i]}"; kind="${KINDS[$i]}"; req="${REQS[$i]}"; cmd="${CMDS[$i]}"
  # {lasp} and {alloy_model} substitution (plain string replace).
  cmd="${cmd//\{lasp\}/$BIN}"
  case "$id" in
    alloy:*)
      model="${id#alloy:}"
      cmd="${cmd//\{alloy_model\}/tests/alloy/$model.als}"
      ;;
  esac
  if [ -z "${SELECTED[$id]:-}" ]; then
    record_result "$id" "$kind" skipped "" "" "not selected" "$cmd"
    continue
  fi
  if [ "$STOP" -ne 0 ]; then
    record_result "$id" "$kind" skipped "" "" "$STOP_REASON" "$cmd"
    continue
  fi
  # Tool-missing pre-check on the command's first word.
  first_word="${cmd%% *}"
  tool_missing=""
  case "$first_word" in
    */*) [ -x "$first_word" ] || tool_missing="$first_word" ;;
    *) command -v "$first_word" >/dev/null 2>&1 || tool_missing="$first_word" ;;
  esac
  if [ -n "$tool_missing" ]; then
    record_result "$id" "$kind" skipped "" "" "tool missing: $tool_missing" "$cmd"
    echo "SKIP  $id  tool missing: $tool_missing"
    continue
  fi
  log="$LOGDIR/$id.log"
  t0="$(date +%s)"
  bash -c "$cmd" >"$log" 2>&1 &
  CHILD_PID=$!
  wait "$CHILD_PID"
  rc=$?
  CHILD_PID=""
  t1="$(date +%s)"
  secs=$((t1 - t0))
  if [ "$INTERRUPTED" -ne 0 ]; then
    record_result "$id" "$kind" error "$rc" "$secs" "interrupted" "$cmd"
    echo "ERROR  $id interrupted"
    STOP=1; STOP_REASON="interrupted"
    continue
  fi
  status=""; reason=""
  keys=""
  if [ "$rc" -eq 0 ]; then
    if [ "$req" != "-" ]; then
      if keys="$(match_patterns "$log" "$req")"; then
        status=pass
      else
        status=fail
        reason="key line missing: $(printf '%s' "$keys" | tr -d '\001')"
      fi
    else
      status=pass
    fi
  elif [ "$rc" -eq 1 ]; then
    status=fail
  else
    status=error
  fi
  # Key line for the console: first matched line, else PASS/FAIL/SKIP
  # counts when the output uses those prefixes, else the exit code.
  key_disp=""
  if [ "$status" = "pass" ] && [ "$req" != "-" ]; then
    key_disp="$(printf '%s' "$keys" | cut -d "$(printf '\037')" -f1)"
  else
    p=$(grep -c '^PASS' "$log" 2>/dev/null || true)
    f=$(grep -c '^FAIL' "$log" 2>/dev/null || true)
    s=$(grep -c '^SKIP' "$log" 2>/dev/null || true)
    p=${p:-0}; f=${f:-0}; s=${s:-0}
    if [ "$p" -gt 0 ] || [ "$f" -gt 0 ] || [ "$s" -gt 0 ]; then
      key_disp="PASS=$p FAIL=$f SKIP=$s"
    else
      key_disp="exit $rc"
    fi
  fi
  case "$status" in
    pass) echo "PASS  $id  ${secs}s  $key_disp" ;;
    fail) echo "FAIL  $id  ${secs}s  $key_disp" ;;
    error) echo "ERROR  $id  ${secs}s  $key_disp" ;;
  esac
  record_result "$id" "$kind" "$status" "$rc" "$secs" "$reason" "$cmd"
  if [ "$FAIL_FAST" -eq 1 ] && [ "$status" != "pass" ]; then
    STOP=1; STOP_REASON="fail-fast"
  fi
done

# --- record ----------------------------------------------------------
FINISHED_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
END_EPOCH="$(date +%s)"
WALL=$((END_EPOCH - START_EPOCH))
TREE_ID_END="$(compute_tree_id)"
TIERS_RUN="default"
[ "$REPORTS" -eq 1 ] && TIERS_RUN="$TIERS_RUN,reports"
[ -n "$MODELS_MODE" ] && TIERS_RUN="$TIERS_RUN,models"
[ -n "$ONLY" ] && TIERS_RUN="only:$ONLY"
export GATES_HEAD="$HEAD_FULL" GATES_BRANCH="$BRANCH" GATES_DIRTY="$DIRTY"
export GATES_TREE_ID_START="$TREE_ID_START" GATES_TREE_ID_END="$TREE_ID_END"
export GATES_STARTED="$STARTED_UTC" GATES_FINISHED="$FINISHED_UTC" GATES_WALL="$WALL"
export GATES_TIERS="$TIERS_RUN" GATES_BIN="$BIN" GATES_INTERRUPTED="$INTERRUPTED"
export GATES_QUINT_CAP="$QUINT_TRACES_CAP" GATES_ALLOY_CAP="$ALLOY_INSTANCES_CAP" GATES_WARN="$CAP_WARN_PERCENT" GATES_DEFAULT_BUDGET="$DEFAULT_TIER_BUDGET_SECONDS"
export GATES_STATUS_FILE="$STATUS_FILE"

python3 - "$RESULTS" "$CATALOG" "$OUT" "$STEM" "$LOGDIR" <<'PYEOF'
import glob, hashlib, json, os, re, subprocess, sys

results_path, catalog_path, out, stem, logdir = sys.argv[1:6]
env = os.environ

catalog = []
for line in open(catalog_path):
    line = line.rstrip("\n")
    if not line or line.startswith("#"):
        continue
    cols = line.split("\t")
    cid, tier, kind, req = cols[0], cols[1], cols[2], cols[3]
    limit = int(cols[5]) if len(cols) > 5 and cols[5].isdigit() else 0
    catalog.append((cid, tier, kind, req, limit))

rows = {}
for line in open(results_path):
    parts = line.rstrip("\n").split("\t")
    if len(parts) < 7:
        parts += [""] * (7 - len(parts))
    rows[parts[0]] = parts

def version_of(cmd):
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=10).stdout
        return out.strip().splitlines()[0] if out.strip() else None
    except Exception:
        return None

def cap_data(name, directory, cap):
    total = 0
    for p in glob.glob(os.path.join(directory, "**"), recursive=True):
        if os.path.isfile(p):
            total += os.path.getsize(p)
    percent = round(total * 100 / cap, 1) if cap else 0.0
    warn = int(env["GATES_WARN"])
    status = "fail" if total > cap else ("warn" if percent >= warn else "ok")
    return {"name": name, "bytes": total, "cap": cap, "percent": percent, "status": status}

checks = []
for cid, tier, kind, req, limit in catalog:
    row = rows.get(cid)
    if row is None:
        continue
    _id, _kind, status, exit_code, seconds, reason, command = row[:7]
    log_rel = f"{stem}.logs/{cid}.log"
    log_path = os.path.join(out, log_rel)
    key = []
    counts = None
    if status != "skipped" and os.path.isfile(log_path):
        lines = open(log_path, errors="replace").read().splitlines()
        if req != "-":
            for pat in req.split(" ;; "):
                rx = re.compile(pat)
                hit = next((ln for ln in lines if rx.search(ln)), None)
                if hit is not None:
                    key.append(hit)
        else:
            p = sum(1 for ln in lines if ln.startswith("PASS"))
            f = sum(1 for ln in lines if ln.startswith("FAIL"))
            s = sum(1 for ln in lines if ln.startswith("SKIP"))
            if p or f or s:
                counts = f"PASS={p} FAIL={f} SKIP={s}"
    chk = {
        "id": cid,
        "limit_seconds": limit,
        "kind": kind,
        "status": status,
        "command": command,
        "exit_code": int(exit_code) if exit_code != "" else None,
        "seconds": int(seconds) if seconds != "" else None,
        "key": key,
        "counts": counts,
        "reason": reason if reason else None,
        "log": log_rel if status != "skipped" else None,
    }
    if cid.startswith("alloy:"):
        model = cid.split(":", 1)[1]
        try:
            chk["model_sha256"] = hashlib.sha256(open(f"tests/alloy/{model}.als", "rb").read()).hexdigest()
        except OSError:
            chk["model_sha256"] = None
    checks.append(chk)

# Default-tier time budget: the sum of the default checks' seconds, compared
# only when every default check ran (a partial run proves nothing).
default_ids = [cid for cid, tier, _k, _r, _l in catalog if tier == "default"]
default_ran = [c for c in checks if c["id"] in default_ids and c["status"] != "skipped" and c["seconds"] is not None]
default_budget = int(env.get("GATES_DEFAULT_BUDGET", "0") or 0)
tier_budget = {
    "default_tier_seconds": sum(c["seconds"] for c in default_ran) if len(default_ran) == len(default_ids) else None,
    "default_tier_budget_seconds": default_budget,
}
interrupted = env.get("GATES_INTERRUPTED") == "1"
has_error = any(c["status"] == "error" or (c["status"] == "skipped" and (c["reason"] or "").startswith("tool missing")) for c in checks)
has_gate_fail = any(c["kind"] == "gate" and c["status"] == "fail" for c in checks)
if interrupted:
    verdict, verdict_exit = "interrupted", 130
elif has_error:
    verdict, verdict_exit = "error", 2
elif has_gate_fail:
    verdict, verdict_exit = "fail", 1
else:
    verdict, verdict_exit = "pass", 0

needs_quint = any(c["id"] in ("quint_traces", "quint_check") and c["status"] != "skipped" for c in checks)
needs_alloy = any(c["id"].startswith("alloy") and c["status"] != "skipped" for c in checks)
try:
    status_lines = open(env["GATES_STATUS_FILE"]).read().splitlines()
except OSError:
    status_lines = []

record = {
    "schema": 1,
    "started_utc": env["GATES_STARTED"],
    "finished_utc": env["GATES_FINISHED"],
    "wall_seconds": int(env["GATES_WALL"]),
    "budget": tier_budget,
    "tiers": env["GATES_TIERS"].split(","),
    "tool": "tools/gates.sh",
    "git": {
        "head": env["GATES_HEAD"],
        "branch": env["GATES_BRANCH"],
        "dirty": env["GATES_DIRTY"] == "true",
        "status": status_lines,
        "tree_id": env["GATES_TREE_ID_START"],
        "tree_id_end": env["GATES_TREE_ID_END"],
        "tree_changed_during_run": env["GATES_TREE_ID_START"] != env["GATES_TREE_ID_END"],
    },
    "env": {
        "zig": version_of(["zig", "version"]),
        "lasp": version_of([env["GATES_BIN"], "--version"]),
        "quint": version_of(["quint", "--version"]) if needs_quint else None,
        "alloy6": version_of(["alloy6", "version"]) if needs_alloy else None,
        "os": subprocess.run(["uname", "-srm"], capture_output=True, text=True).stdout.strip(),
        "nix_shell": "IN_NIX_SHELL" in os.environ,
    },
    "verdict": verdict,
    "checks": checks,
    "caps": [
        cap_data("quint_traces", "tests/quint/traces", int(env["GATES_QUINT_CAP"])),
        cap_data("alloy_instances", "tests/alloy/instances", int(env["GATES_ALLOY_CAP"])),
    ],
}

tmp_json = os.path.join(out, f".{stem}.json.tmp")
final_json = os.path.join(out, f"{stem}.json")
with open(tmp_json, "w") as fh:
    json.dump(record, fh, indent=1, sort_keys=False)
    fh.write("\n")
os.rename(tmp_json, final_json)

# Markdown rendered from the same data object (one place that builds it).
def esc(s):
    return str(s).replace("|", "\\|")

lines = [
    f"# Gate record {stem}",
    "",
    f"- verdict: {record['verdict']}",
    f"- tree_id: {record['git']['tree_id']}",
    f"- tree_changed_during_run: {str(record['git']['tree_changed_during_run']).lower()}",
    f"- dirty: {str(record['git']['dirty']).lower()}",
    f"- started: {record['started_utc']} finished: {record['finished_utc']} wall_seconds: {record['wall_seconds']}",
    f"- tiers: {', '.join(record['tiers'])}",
    f"- head: {record['git']['head']} branch: {record['git']['branch']}",
    f"- zig: {record['env']['zig']} lasp: {record['env']['lasp']}",
    "",
    "## Checks",
    "",
    "| id | kind | status | exit | seconds | key |",
    "|---|---|---|---|---|---|",
]
for c in checks:
    if c["key"]:
        key_disp = "; ".join(c["key"])
    elif c["counts"]:
        key_disp = c["counts"]
    elif c["status"] == "skipped":
        key_disp = c["reason"] or ""
    else:
        key_disp = f"exit {c['exit_code']}"
    lines.append(f"| {c['id']} | {c['kind']} | {c['status']} | {c['exit_code'] if c['exit_code'] is not None else ''} | {c['seconds'] if c['seconds'] is not None else ''} | {esc(key_disp)} |")
lines += ["", "## Caps", "", "| name | bytes | cap | percent | status |", "|---|---|---|---|---|"]
for cap in record["caps"]:
    lines.append(f"| {cap['name']} | {cap['bytes']} | {cap['cap']} | {cap['percent']} | {cap['status']} |")
over = [c for c in checks if c.get("limit_seconds", 0) and c["seconds"] is not None and c["seconds"] > c["limit_seconds"]]
lines += ["", "## Over budget", ""]
over_lines = [f"- {c['id']}: {c['seconds']}s" for c in over]
tb = record.get("budget", {})
if tb.get("default_tier_seconds") is not None and tb.get("default_tier_budget_seconds") and tb["default_tier_seconds"] > tb["default_tier_budget_seconds"]:
    over_lines.append(f"- default tier: {tb['default_tier_seconds']}s (budget {tb['default_tier_budget_seconds']}s)")
lines += over_lines or ["- none"]
with open(os.path.join(out, f"{stem}.md"), "w") as fh:
    fh.write("\n".join(lines) + "\n")
sys.exit(verdict_exit)
PYEOF
builder_rc=$?
if [ ! -f "$OUT/$STEM.md" ]; then
  echo "error: cannot write record to $OUT (builder exit $builder_rc); logs are in $LOGDIR" >&2
  exit 2
fi
echo "$OUT/$STEM.md"
exit "$builder_rc"
