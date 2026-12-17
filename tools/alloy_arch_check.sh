#!/usr/bin/env bash
# Alloy layering check of the live import graph. A report like tools/alloy_check.sh,
# NOT a gate: zig build test never calls it.
# Usage: ./tools/alloy_arch_check.sh [LASP_BINARY] [SRC_DIR]
#        (defaults: zig-out/bin/lasp, src). Run from the repository root inside `nix develop`.
#
# Extracts every relative `@import("*.zig")` edge of SRC_DIR/**/*.zig with LASP and
# tests/fixtures/grammars/zig_imports.toml (same approach as tools/import_cycles.sh), writes
# them as constant facts into a temporary live_arch.als that opens tests/alloy/architecture.als,
# runs alloy6 once, and prints one PASS/FAIL line per layering invariant. A FAIL line names
# each offending edge as `importer -> imported`.
#
# Layers, by path relative to SRC_DIR (docs/architecture.md names them by directory):
#   evidence/, regions/, output/, cli/, grammar/ (grammar/types.zig, grammar/loader.zig),
#   query/types.zig, test modules (*_test.zig, *_test_helpers.zig, test_support.zig,
#   feature.zig) and the test root main.zig (the one allowed importer of test modules).
#
# Exit codes: 0 every invariant holds, 1 at least one invariant is violated,
#             2 usage or tool failure (missing binary, alloy6, python3, files; alloy error).
set -u
# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-zig-out/bin/lasp}"
SRC_DIR="${2:-src}"
IMPORT_GRAMMAR="tests/fixtures/grammars/zig_imports.toml"
POLICY="tests/alloy/architecture.als"
# ---------------------------------------------------------------------------
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP (run zig build)" >&2
  exit 2
fi
if ! command -v alloy6 >/dev/null 2>&1; then
  echo "error: alloy6 not found on PATH (run inside nix develop: nix develop --command $0)" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }
for f in "$IMPORT_GRAMMAR" "$POLICY"; do
  [ -f "$f" ] || { echo "error: file not found: $f" >&2; exit 2; }
done
[ -d "$SRC_DIR" ] || { echo "error: source directory not found: $SRC_DIR" >&2; exit 2; }
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT
cp "$POLICY" "$TMP_ROOT/architecture.als"
echo "alloy6 $(alloy6 version 2>/dev/null | head -n1)"
echo "$("$LASP" --version 2>/dev/null | head -n1) ($LASP)"
export IMPORT_GRAMMAR SRC_DIR TMP_ROOT
exec python3 - "$LASP" <<'PY'
import glob, json, os, re, subprocess, sys
lasp = sys.argv[1]
grammar = os.environ["IMPORT_GRAMMAR"]
src = os.path.normpath(os.environ["SRC_DIR"])
tmp = os.environ["TMP_ROOT"]
def fail(msg):
    print("error: " + msg, file=sys.stderr)
    sys.exit(2)
files = sorted(os.path.normpath(f) for f in glob.glob(os.path.join(src, "**", "*.zig"), recursive=True))
if not files:
    fail("no files match %s/**/*.zig" % src)
known = set(files)
edges = set()
for f in files:
    cmd = [lasp, "parse", f, "-g", grammar, "--jsonl"]
    try:
        p = subprocess.run(cmd, capture_output=True)
    except OSError as e:
        fail("failed to run: %s (%s)" % (" ".join(cmd), e))
    if p.returncode != 0:
        fail("command failed (exit %d): %s" % (p.returncode, " ".join(cmd)))
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        if not line.strip():
            continue
        path = json.loads(line).get("path", "").strip('"')
        if not path.endswith(".zig"):
            continue
        target = os.path.normpath(os.path.join(os.path.dirname(f), path))
        if target in known:
            edges.add((f, target))
def rel(f):
    return os.path.relpath(f, src).replace(os.sep, "/")
def is_test(r):
    base = r.rsplit("/", 1)[-1]
    return base.endswith("_test.zig") or base.endswith("_test_helpers.zig") or r in ("test_support.zig", "feature.zig")
layers = {
    "AutomatonCore": lambda r: r == "automaton.zig",
    "Evidence": lambda r: r.startswith("evidence/"),
    "Regions": lambda r: r.startswith("regions/"),
    "Output": lambda r: r.startswith("output/"),
    "Cli": lambda r: r.startswith("cli/"),
    "GrammarAny": lambda r: r.startswith("grammar/"),
    "GrammarTypes": lambda r: r == "grammar/types.zig",
    "GrammarLoader": lambda r: r == "grammar/loader.zig",
    "QueryTypes": lambda r: r == "query/types.zig",
    "TestModule": is_test,
    "MainRoot": lambda r: r == "main.zig",
}
atom = {}
for f in files:
    a = "M_" + re.sub(r"[^A-Za-z0-9]", "_", rel(f))
    if a in atom.values():
        fail("atom name collision for %s" % f)
    atom[f] = a
back = {a: f for f, a in atom.items()}
rules = ["EvidenceNoCli", "RegionsNoGrammar", "RegionsNoCli", "OutputNoLoader",
         "ProductionNoTest", "TypesDependencyFree", "Acyclic", "AutomatonDependencyFree"]
def union(xs):
    return " + ".join(xs) if xs else "none"
out = ["module live_arch", "open architecture", ""]
out.append("one sig %s extends Module {}" % ", ".join(atom[f] for f in files))
out.append("fact LiveLayers {")
for name, test in layers.items():
    out.append("  %s = %s" % (name, union([atom[f] for f in files if test(rel(f))])))
out.append("}")
edge_terms = ["%s -> %s" % (atom[a], atom[b]) for a, b in sorted(edges)]
out.append("fun liveImports: Module -> Module { %s }" % (" + ".join(edge_terms) if edge_terms else "none -> none"))
out.append("one sig Report {")
out.append(",\n".join("  v_%s: Module -> Module" % r for r in rules))
out.append("}")
out.append("fact LiveReport {")
for r in rules:
    out.append("  Report.v_%s = bad%s[liveImports]" % (r, r))
out.append("}")
out.append("run LiveArchitecture {} for %d Module" % len(files))
live = os.path.join(tmp, "live_arch.als")
with open(live, "w") as fh:
    fh.write("\n".join(out) + "\n")
out_dir = os.path.join(tmp, "out")
cmd = ["alloy6", "exec", "-f", "-q", "-o", out_dir, "-c", "LiveArchitecture", "-t", "json", live]
p = subprocess.run(cmd, capture_output=True, stdin=subprocess.DEVNULL)
receipt = os.path.join(out_dir, "receipt.json")
if p.returncode != 0 or not os.path.isfile(receipt):
    sys.stderr.write(p.stdout.decode("utf-8", "replace")[-2000:] + p.stderr.decode("utf-8", "replace")[-2000:])
    fail("alloy6 exec failed (exit %d)" % p.returncode)
with open(receipt) as fh:
    data = json.load(fh)
sols = data.get("commands", {}).get("LiveArchitecture", {}).get("solution", [])
if not sols:
    fail("live facts are inconsistent with architecture.als (LiveArchitecture UNSAT)")
def find_field(node, name):
    # The receipt nests instances; locate the Report field by its label.
    if isinstance(node, dict):
        for k, v in node.items():
            if k == name or k.endswith("/" + name) or k.endswith("." + name):
                return v
            r = find_field(v, name)
            if r is not None:
                return r
    elif isinstance(node, list):
        for v in node:
            r = find_field(v, name)
            if r is not None:
                return r
    return None
def strip(a):
    a = str(a)
    a = a.split("/")[-1]
    return re.sub(r"\$\d+$", "", a)
print("modules: %d, import edges: %d (%s/**/*.zig)" % (len(files), len(edges), src))
bad_any = False
for r in rules:
    field = find_field(sols[0], "v_" + r)
    if field is None:
        fail("Report field v_%s missing from the Alloy solution" % r)
    tuples = field.get("data", field) if isinstance(field, dict) else field
    pairs = []
    for t in tuples or []:
        names = [strip(x) for x in t]
        # The field is Report -> Module -> Module; keep the two module columns.
        mods = [n for n in names if n in back]
        if len(mods) != 2:
            fail("unexpected tuple in v_%s: %r" % (r, t))
        pairs.append((back[mods[0]], back[mods[1]]))
    if pairs:
        bad_any = True
        print("FAIL  %s (%d edge%s)" % (r, len(pairs), "" if len(pairs) == 1 else "s"))
        for a, b in sorted(pairs):
            print("        %s -> %s" % (a, b))
    else:
        print("PASS  %s" % r)
sys.exit(1 if bad_any else 0)
PY
