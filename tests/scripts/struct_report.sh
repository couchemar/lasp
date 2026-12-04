#!/usr/bin/env bash
# LASP struct report: uses LASP on its own src/ to list struct definitions,
# their fields, and factoring candidates (data clumps / same-type clusters).
# Usage: tests/scripts/struct_report.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`.
#
# Section 1 "Largest structs (fields)": structs by declared field count.
# Section 2 "Repeated field groups": groups of >=2 field names that share a
#   type and co-occur in at least two structs (a shared struct candidate).
# Section 3 "Same-type clusters": structs with >=3 fields of one type.
#
# Name-based: field names are attributed to the innermost enclosing `struct`
# by region; nested/anonymous structs and same-name fields are conflated.
set -u

LASP="${1:-.bin/lasp}"
GRAMMAR="tests/fixtures/grammars/zig_structs.toml"
SCAN_GLOB="src/**/*.zig"
TOP=15

if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }

export GRAMMAR SCAN_GLOB TOP
exec python3 - "$LASP" <<'PY'
import glob, json, os, signal, subprocess, sys
from collections import defaultdict

signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))

lasp = sys.argv[1]
grammar = os.environ["GRAMMAR"]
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

srcs = {}
for f in files:
    with open(f, "r", encoding="utf-8", errors="replace") as fh:
        srcs[f] = fh.read()

structs = []  # (name, file, start, body_end)
fields = []   # (name, file, start, colon_end, comma_end)
for f in files:
    for e in run(["parse", f, "-g", grammar, "--jsonl"]):
        t = e.get("type")
        if t == "struct" and e.get("name"):
            end = e.get("body_end") or e.get("end") or 0
            structs.append((e["name"], f, e["start"], max(e.get("end") or 0, end)))
        elif t == "field" and e.get("name"):
            fields.append((e["name"], f, e["start"], e.get("end") or 0, e.get("body_end")))

by_file = defaultdict(list)
for s in structs:
    by_file[s[1]].append(s)

# Attribute each field to the innermost struct containing its start.
struct_fields = defaultdict(list)  # (file, struct_name) -> [(field, type)]
for name, f, start, colon_end, comma_end in fields:
    best = None
    for s in by_file.get(f, []):
        if s[2] <= start < s[3]:
            if best is None or s[2] > best[2]:
                best = s
    if best is None:
        continue
    src = srcs[f]
    # Only depth 0 outside parentheses is a declared field; method locals,
    # nested blocks and method parameters are excluded. Naive brace/paren
    # count: delimiters inside strings/comments are not parsed.
    open_idx = src.find("{", best[2], start)
    if open_idx < 0:
        continue
    depth = 0
    paren = 0
    i = open_idx + 1
    while i < start:
        c = src[i]
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
        elif c == '(':
            paren += 1
        elif c == ')':
            paren -= 1
        i += 1
    if depth != 0 or paren != 0:
        continue
    stop = comma_end if comma_end is not None else best[3]
    type_text = src[colon_end:stop].strip().rstrip(",").strip()
    # Method `self` parameters and pointer receivers are not declared fields.
    if name == "self" or type_text.startswith("*"):
        continue
    struct_fields[(f, best[0])].append((name, type_text))

print("LASP struct report (binary: %s)" % lasp)
print("note: name-based; fields attributed to the innermost enclosing struct by region; only depth-0 fields outside parentheses are counted (method locals, nested blocks and method parameters excluded; delimiters in strings/comments are not parsed)")
print("== Largest structs (fields) ==")
ranked = sorted(struct_fields.items(), key=lambda kv: -len(kv[1]))
for (f, name), fs in ranked[:top]:
    print("  %3d %s %s" % (len(fs), name, f))
if not ranked:
    print("  (none)")

print("== Repeated field groups ==")
by_type = defaultdict(list)
for key, fs in struct_fields.items():
    names = defaultdict(set)
    for fname, ftype in fs:
        names[ftype].add(fname)
    for ftype, nset in names.items():
        if len(nset) >= 2:
            by_type[ftype].append((key, frozenset(nset)))
found = False
for ftype, entries in sorted(by_type.items()):
    counts = defaultdict(int)
    for _key, nset in entries:
        counts[nset] += 1
    for nset, n in sorted(counts.items(), key=lambda kv: -kv[1]):
        if n >= 2:
            found = True
            print("  %dx {%s} : %s" % (n, ", ".join(sorted(nset)), ftype))
if not found:
    print("  (none)")

print("== Same-type clusters ==")
found = False
for (f, name), fs in ranked:
    counts = defaultdict(int)
    for _fname, ftype in fs:
        counts[ftype] += 1
    for ftype, n in sorted(counts.items(), key=lambda kv: -kv[1]):
        if n >= 3:
            found = True
            print("  %3d %s %s : %s" % (n, name, f, ftype))
if not found:
    print("  (none)")
PY