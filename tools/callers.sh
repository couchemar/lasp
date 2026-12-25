#!/bin/sh
# callers.sh — transitive callers of a symbol, from one LASP cross-file query.
#
# Usage: ./tools/callers.sh [--exclude-tests] <symbol> <path> [lasp flags]
#        LASP=<binary> ./tools/callers.sh [--exclude-tests] <symbol> <path> ...
#
# Builds a name-based call graph from the events of one `lasp query '*'`
# run: each `call` is attributed to the nearest preceding `function`/
# `pub_function` definition start in the same file (grammar extents can end
# early, e.g. at a return-type `struct {...}` brace), then the
# reverse graph is walked from <symbol>. Prints one `file:line name` per
# transitive caller definition site, then a summary of distinct names and sites.
#
# --exclude-tests drops events inside a `test` block, using
# tools/grammars/zig_test_blocks.toml (Zig). Without it, test-local
# closures (all named `prop`) are conflated into one caller name.
#
# Name-based: same-name functions in different files are conflated, and
# method-style calls (`obj.m()`) count under the method name. A single-file
# target needs `-g`; a directory target uses `--grammar-dir` (or the default
# `.lasp/grammars`). Exit 2 on usage or tool failure.
set -e

exclude=0
if [ "${1:-}" = "--exclude-tests" ]; then
    exclude=1
    shift
fi

if [ "$#" -lt 2 ]; then
    echo "usage: $0 [--exclude-tests] <symbol> <path> [lasp flags]" >&2
    exit 2
fi

symbol=$1
target=$2
shift 2

BIN=${LASP:-zig-out/bin/lasp}
if [ ! -x "$BIN" ]; then
    echo "callers.sh: binary not found: $BIN" >&2
    exit 2
fi

events=$("$BIN" query '*' "$target" "$@" --jsonl) || exit 2

tests_json='[]'
if [ "$exclude" -eq 1 ]; then
    if [ -d "$target" ]; then
        tmp=$(mktemp -d)
        cp tools/grammars/zig_test_blocks.toml "$tmp/"
        tests_json=$("$BIN" query '*' "$target" --grammar-dir "$tmp" --jsonl 2>/dev/null) || tests_json=''
        rm -rf "$tmp"
    else
        tests_json=$("$BIN" query '*' "$target" -g tools/grammars/zig_test_blocks.toml --jsonl 2>/dev/null) || tests_json=''
    fi
fi

export SYMBOL="$symbol" TARGET="$target" EXCLUDE="$exclude" TEST_EVENTS="$tests_json"
# The script comes in on fd 3 so that stdin stays the event pipe.
printf '%s\n' "$events" | python3 /dev/fd/3 3<<'PY'
import json, os, sys
sys.path.insert(0, "tools")
import lasp_toolkit as tk

symbol = os.environ["SYMBOL"]
target = os.environ["TARGET"]
exclude = os.environ["EXCLUDE"] == "1"
test_events_raw = os.environ.get("TEST_EVENTS", "")

# Build per-file test regions (keep grammar cp path untouched in shell).
test_regions = {}
if exclude and test_events_raw.strip():
    for line in test_events_raw.splitlines():
        if not line.strip():
            continue
        e = json.loads(line)
        if e.get("type") not in ("test_block", "test_block_anon"):
            continue
        f = e.get("file", target)
        end = e.get("body_end", e.get("end"))
        if end is None:
            continue
        test_regions.setdefault(f, []).append((e["start"], end))
in_test_by_file = {f: tk.make_in_test(sorted(regions), False) for f, regions in test_regions.items()}

def event_in_test(e):
    if not exclude:
        return False
    pred = in_test_by_file.get(e.get("file", target))
    return pred is not None and pred(e["start"])

events = []
for line in sys.stdin:
    if line.strip():
        events.append(json.loads(line))

ev = [e for e in events if not event_in_test(e)]

fns = []
for e in ev:
    if e.get("type") in ("function", "pub_function"):
        name = e.get("name", "")
        if name:
            fns.append({"name": name, "file": e.get("file", target), "line": e["line"], "start": e["start"]})

calls = []
for e in ev:
    if e.get("type") == "call":
        callee = e.get("callee", "")
        if callee:
            calls.append({"callee": callee, "file": e.get("file", target), "start": e["start"], "line": e["line"]})

# index fns by file
by_file = {}
for fn in fns:
    by_file.setdefault(fn["file"], []).append(fn)
attribute_by_file = {
    f: tk.make_attributor(sorted(((fn["start"], fn["name"]) for fn in file_fns), key=lambda d: d[0]))
    for f, file_fns in by_file.items()
}

edges = []
for call in calls:
    attribute = attribute_by_file.get(call["file"])
    caller = attribute(call["start"]) if attribute else None
    if caller is not None:
        edges.append({"from": caller, "to": call["callee"], "file": call["file"], "line": call["line"]})

def rec(graph, s, seen):
    if s in seen:
        return []
    cs = [e["from"] for e in graph if e["to"] == s]
    out = list(cs)
    seen2 = seen + [s]
    for x in cs:
        out.extend(rec(graph, x, seen2))
    return out

names = sorted(set(rec(edges, symbol, [])))
sites = [fn for fn in fns if fn["name"] in set(names)]
site_lines = sorted(set("%s:%d %s" % (s["file"], s["line"], s["name"]) for s in sites))
for line in site_lines:
    print(line)
print("callers of %s: %d name(s), %d site(s)" % (symbol, len(names), len(sites)))
PY