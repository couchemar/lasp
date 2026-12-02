#!/usr/bin/env bash
# LASP import-cycle report: uses LASP on its own src/ to build the module
# import graph and list strongly-connected components (cycles).
# Usage: tests/scripts/import_cycles.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Import cycles": every cycle of two or more modules.
# Section 2 "Most-imported modules": in-degree ranking.
# Exit codes: 0 no cycles, 1 at least one cycle, 2 usage/tool failure.
#
# The graph is name-based: only `@import("*.zig")` paths that resolve to a
# scanned file are edges. Non-relative imports (e.g. "std", "build_options")
# and paths outside the scan glob are ignored. A two-module cycle is reported
# as one component; the report does not rank the severity of a cycle.
set -u

# --- All Zig-specific knowledge lives here ---------------------------------
LASP="${1:-.bin/lasp}"
IMPORT_GRAMMAR="tests/fixtures/grammars/zig_imports.toml"
SCAN_GLOB="src/**/*.zig"
TOP=10
# ---------------------------------------------------------------------------

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export IMPORT_GRAMMAR SCAN_GLOB TOP
exec python3 - "$LASP" <<'PY'
import glob, json, os, signal, subprocess, sys
from collections import defaultdict

signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))

lasp = sys.argv[1]
import_grammar = os.environ["IMPORT_GRAMMAR"]
scan_glob = os.environ["SCAN_GLOB"]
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
known = set(files)

edges = defaultdict(set)
for f in files:
    for e in run(["parse", f, "-g", import_grammar, "--jsonl"]):
        path = e.get("path", "").strip('"')
        if not path.endswith(".zig"):
            continue
        target = os.path.normpath(os.path.join(os.path.dirname(f), path))
        if target in known:
            edges[f].add(target)

index, low, on_stack, stack, counter, components = {}, {}, set(), [], [0], []
for v in files:
    if v in index:
        continue
    work = [(v, iter(edges[v]))]
    index[v] = low[v] = counter[0]
    counter[0] += 1
    stack.append(v)
    on_stack.add(v)
    while work:
        node, it = work[-1]
        advanced = False
        for w in it:
            if w not in index:
                index[w] = low[w] = counter[0]
                counter[0] += 1
                stack.append(w)
                on_stack.add(w)
                work.append((w, iter(edges[w])))
                advanced = True
                break
            elif w in on_stack:
                low[node] = min(low[node], index[w])
        if advanced:
            continue
        work.pop()
        if work:
            parent = work[-1][0]
            low[parent] = min(low[parent], low[node])
        if low[node] == index[node]:
            comp = []
            while True:
                w = stack.pop()
                on_stack.discard(w)
                comp.append(w)
                if w == node:
                    break
            components.append(comp)

cyclic = [sorted(c) for c in components if len(c) > 1]
indegree = defaultdict(int)
for v in edges:
    for w in edges[v]:
        indegree[w] += 1

print("LASP import-cycle report (binary: %s)" % lasp)
print("note: name-based; only relative `@import(\"*.zig\")` edges inside the scan glob")
print("== Import cycles ==")
for comp in sorted(cyclic):
    print("  " + " <-> ".join(comp))
if not cyclic:
    print("  (none)")
print("== Most-imported modules ==")
for w, n in sorted(indegree.items(), key=lambda kv: (-kv[1], kv[0]))[:top]:
    print("  %3d %s" % (n, w))
sys.exit(1 if cyclic else 0)
PY