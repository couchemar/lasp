#!/usr/bin/env bash
# LASP dependency-graph report: uses LASP on its own src/ to build the module
# import graph (or, with --functions, the function call graph) and emit
# Graphviz DOT. Rendering is a separate step (`make deps` / `dot -Tsvg`).
# Usage: ./tools/dep_graph.sh [options] [LASP_BINARY]   (default .bin/lasp)
#   -o, --output FILE   write DOT to FILE (default: stdout)
#   --functions         emit the function call graph instead of the module graph
#   --top N             function graph only: seed with the N most-connected
#                       functions (default 50; `main` is always kept), then add
#                       their direct callers/callees so edges are not lost
#   --include-tests     include *_test.zig, *_test_helpers.zig and test_support.zig
#   --no-cluster        do not group nodes by directory
#   -h, --help          show this help
# Run from the repository root. Not part of `zig build test`.
#
# Both graphs are name-based: module edges are `@import("*.zig")` paths that
# resolve to a scanned file; function edges attribute each `call` to the
# nearest preceding `function`/`pub_function` definition start and connect caller name to
# callee name. Non-relative imports and same-name functions are conflated.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
IMPORT_GRAMMAR="tests/fixtures/grammars/zig_imports.toml"
ZIG_GRAMMAR="examples/grammars/zig.toml"
SCAN_GLOB="src/**/*.zig"
# ---------------------------------------------------------------------------

LASP=".bin/lasp"
OUTPUT=""
INCLUDE_TESTS=0
CLUSTER=1
FUNCTIONS=0
TOP=50

while [ $# -gt 0 ]; do
  case "$1" in
    -o|--output) OUTPUT="${2:?--output needs a value}"; shift 2 ;;
    --functions) FUNCTIONS=1; shift ;;
    --top) TOP="${2:?--top needs a value}"; shift 2 ;;
    --include-tests) INCLUDE_TESTS=1; shift ;;
    --no-cluster) CLUSTER=0; shift ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) echo "error: unknown option: $1" >&2; exit 2 ;;
    *) LASP="$1"; shift ;;
  esac
done

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export IMPORT_GRAMMAR ZIG_GRAMMAR SCAN_GLOB INCLUDE_TESTS CLUSTER FUNCTIONS TOP
exec python3 - "$LASP" "$OUTPUT" <<'PY'
import glob, json, os, signal, subprocess, sys

signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))

lasp, output = sys.argv[1], sys.argv[2]
import_grammar = os.environ["IMPORT_GRAMMAR"]
zig_grammar = os.environ["ZIG_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
include_tests = os.environ["INCLUDE_TESTS"] == "1"
cluster = os.environ["CLUSTER"] == "1"
functions = os.environ["FUNCTIONS"] == "1"
top = int(os.environ["TOP"])


def run(args):
    cmd = [lasp] + args
    try:
        p = subprocess.run(cmd, capture_output=True)
    except OSError as e:
        print("error: failed to run: %s (%s)" % (" ".join(cmd), e), file=sys.stderr)
        sys.exit(2)
    if p.returncode != 0:
        print("error: command failed (exit %d): %s" % (p.returncode, " ".join(cmd)), file=sys.stderr)
        sys.exit(2)
    out = []
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        if line.strip():
            out.append(json.loads(line))
    return out


files = sorted(glob.glob(scan_glob, recursive=True))
if not files:
    print("error: no files match %s" % scan_glob, file=sys.stderr)
    sys.exit(2)

if not include_tests:
    files = [f for f in files if not f.endswith("_test.zig") and not f.endswith("_test_helpers.zig") and os.path.basename(f) != "test_support.zig"]
known = set(files)


def node_id(path):
    rel = os.path.relpath(path, "src")
    return rel[:-4] if rel.endswith(".zig") else rel


def group(path):
    rel = os.path.relpath(path, "src")
    parts = rel.split(os.sep)
    return parts[0] if len(parts) > 1 else "root"


lines = []
lines.append('digraph lasp_deps {')
lines.append('  rankdir="LR";')
lines.append('  graph [fontname="Helvetica", compound=true, nodesep=0.25, ranksep=0.6];')
lines.append('  node [shape="box", style="rounded,filled", fillcolor="#f5f5f5", fontname="Helvetica", fontsize=10];')
lines.append('  edge [fontname="Helvetica", fontsize=8, color="#666666"];')

if not functions:
    edges = {}
    for f in files:
        targets = set()
        for e in run(["parse", f, "-g", import_grammar, "--jsonl"]):
            path = e.get("path", "").strip('"')
            if not path.endswith(".zig"):
                continue
            target = os.path.normpath(os.path.join(os.path.dirname(f), path))
            if target in known:
                targets.add(target)
        edges[f] = targets

    if cluster:
        groups = {}
        for f in files:
            groups.setdefault(group(f), []).append(f)
        for g in sorted(groups):
            lines.append('  subgraph "cluster_%s" {' % g)
            lines.append('    label="%s";' % g)
            lines.append('    style="rounded";')
            lines.append('    color="#cccccc";')
            for f in sorted(groups[g]):
                lines.append('    "%s" [label="%s"];' % (node_id(f), node_id(f)))
            lines.append('  }')
    else:
        for f in files:
            lines.append('  "%s" [label="%s"];' % (node_id(f), node_id(f)))

    for f in files:
        for t in sorted(edges[f]):
            lines.append('  "%s" -> "%s";' % (node_id(f), node_id(t)))
else:
    funcs = []
    calls = []
    for f in files:
        for e in run(["query", "*", f, "-g", zig_grammar, "--jsonl"]):
            t = e.get("type")
            if t in ("function", "pub_function") and e.get("name"):
                funcs.append((e["name"], f, e["start"]))
            elif t == "call" and e.get("callee"):
                calls.append((e["callee"], f, e["start"]))

    by_file = {}
    for fn in funcs:
        by_file.setdefault(fn[1], []).append(fn)

    defined = {fn[0] for fn in funcs}
    edge_counts = {}
    for callee, f, start in calls:
        if callee not in defined:
            continue
        # Nearest preceding definition start wins: definitions are sequential
        # in a file, and a grammar extent can end early (a return-type
        # struct brace), so body_end is not a safe region end.
        best = None
        for fn in by_file.get(f, []):
            if not (fn[2] > start):
                if best is None or fn[2] > best[2]:
                    best = fn
        if best is not None:
            edge_counts[(best[0], callee)] = edge_counts.get((best[0], callee), 0) + 1

    neighbors = {}
    for (a, b) in edge_counts:
        neighbors.setdefault(a, set()).add(b)
        neighbors.setdefault(b, set()).add(a)
    ranked = sorted(neighbors, key=lambda n: (-len(neighbors[n]), n))
    keep = set(ranked[:top])
    keep.add("main")
    # One-hop closure: keep every direct caller/callee of a kept function so an
    # edge survives even when the neighbour is outside the top-N seeds.
    for name in list(keep):
        keep.update(neighbors.get(name, ()))

    def_file = {}
    for name, f, _s in funcs:
        def_file.setdefault(name, group(f))

    if cluster:
        groups = {}
        for name in sorted(keep):
            groups.setdefault(def_file.get(name, "root"), []).append(name)
        for g in sorted(groups):
            lines.append('  subgraph "cluster_%s" {' % g)
            lines.append('    label="%s";' % g)
            lines.append('    style="rounded";')
            lines.append('    color="#cccccc";')
            for name in sorted(groups[g]):
                lines.append('    "%s" [label="%s"];' % (name, name))
            lines.append('  }')
    else:
        for name in sorted(keep):
            lines.append('  "%s" [label="%s"];' % (name, name))

    for (a, b) in sorted(edge_counts):
        if a in keep and b in keep:
            lines.append('  "%s" -> "%s";' % (a, b))

lines.append('}')
dot = "\n".join(lines) + "\n"

if output:
    with open(output, "w", encoding="utf-8") as fh:
        fh.write(dot)
else:
    sys.stdout.write(dot)
PY