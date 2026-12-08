#!/usr/bin/env bash
# LASP region-discovery benchmark: runs `lasp regions` on the tracked benchmark
# fixtures and compares the per-line Outcome with per-line truth labels.
# Usage: ./tools/regions_bench.sh [LASP_BINARY]   (default .bin/lasp)
# Run from the repository root. Not part of `zig build test`; a report, not a gate.
#
# Inputs: every file in $BENCH_DIR/sources except `*.truth`, its truth file
# `<file>.truth` (one `start_line-end_line label` per line, 1-based, inclusive;
# a label is a language name, `unknown`, `prose`, or `a|b` for honest
# ambiguity; lines no range covers are not scored), and the grammars in
# $GRAMMAR_DIR (default examples/grammars; POLYGLOT_GRAMMARS overrides it for
# experiments). Each source runs once with
# `lasp regions <file> --grammar-dir <grammars> --jsonl --evidence`; the
# per-line Outcome is the `evidence` record of that line (non-blank lines).
#
# Per-line shares over all scored lines:
#   correct          explained by the truth language (or by one of `a|b`);
#                    `prose` or `unknown` truth answered with that same outcome
#   honest-ambiguous ambiguous, and the set holds the truth language (every
#                    language of an `a|b` truth)
#   wrong            any other answer, including an answer on an `unknown` line
#   unknown          truth is a language or `prose`, outcome `unknown`
# Boundary error: for every truth boundary (a line whose label differs from
# the previous scored line), the distance in lines to the nearest Region
# start; the mean over all boundaries.
# Purity: per Region, the share of its scored lines carrying the Region's
# majority truth label, weighted by scored lines.
# Exit codes: 0 on a report, 2 on a usage or tool failure (missing binary, no
# python3, a failing `lasp regions` run, a malformed truth file).
set -u
LASP="${1:-.bin/lasp}"
BENCH_DIR="tests/fixtures/regions/bench"
GRAMMAR_DIR="${POLYGLOT_GRAMMARS:-examples/grammars}"
if [ ! -f "$LASP" ] || [ ! -x "$LASP" ]; then
  echo "error: LASP binary not found or not executable: $LASP" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }
if [ ! -d "$BENCH_DIR/sources" ] || [ ! -d "$GRAMMAR_DIR" ]; then
  echo "error: benchmark fixtures not found under $BENCH_DIR or grammars under $GRAMMAR_DIR (run from the repository root)" >&2
  exit 2
fi
export BENCH_DIR GRAMMAR_DIR
exec python3 - "$LASP" <<'PY'
import json, os, signal, subprocess, sys
signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))
lasp = sys.argv[1]
bench = os.environ["BENCH_DIR"]
sources_dir = os.path.join(bench, "sources")
grammars_dir = os.environ["GRAMMAR_DIR"]

def fail(msg):
    print("error: " + msg, file=sys.stderr)
    sys.exit(2)

def read_truth(path):
    truth = {}
    with open(path) as fh:
        for n, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line:
                continue
            try:
                span, label = line.split(None, 1)
                lo, hi = (int(x) for x in span.split("-"))
            except ValueError:
                fail("%s:%d: expected 'start-end label'" % (path, n))
            for i in range(lo, hi + 1):
                truth[i] = label.strip()
    return truth

def run(src):
    cmd = [lasp, "regions", src, "--grammar-dir", grammars_dir, "--jsonl", "--evidence"]
    try:
        p = subprocess.run(cmd, capture_output=True)
    except OSError as e:
        fail("failed to run: %s (%s)" % (" ".join(cmd), e))
    if p.returncode != 0:
        fail("command failed (exit %d): %s\n%s" % (p.returncode, " ".join(cmd), p.stderr.decode("utf-8", "replace")))
    regions, outcomes = [], {}
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        rec = json.loads(line)
        if rec["kind"] == "region":
            regions.append((rec["line"], rec["end_line"]))
        elif rec["kind"] == "evidence":
            outcomes[rec["line"]] = rec
    return regions, outcomes

def judge(label, rec):
    out = rec["outcome"]
    langs = set(label.split("|"))
    if out == "explained":
        return "correct" if rec["language"] in langs else "wrong"
    if out == "ambiguous":
        return "honest-ambiguous" if langs <= set(rec["languages"]) and label not in ("prose", "unknown") else "wrong"
    if out == label:
        return "correct"
    if out == "unknown" and label != "unknown":
        return "unknown"
    return "wrong"

names = sorted(f for f in os.listdir(sources_dir) if not f.endswith(".truth"))
if not names:
    fail("no benchmark sources in %s" % sources_dir)
kinds = ["correct", "honest-ambiguous", "wrong", "unknown"]
totals = dict.fromkeys(kinds, 0)
boundary_dists, pure, scored_in_regions = [], 0, 0
rows = []
for name in names:
    src = os.path.join(sources_dir, name)
    truth_path = src + ".truth"
    if not os.path.exists(truth_path):
        fail("missing truth file: %s" % truth_path)
    truth = read_truth(truth_path)
    regions, outcomes = run(src)
    counts = dict.fromkeys(kinds, 0)
    scored = sorted(l for l in outcomes if l in truth)
    for l in scored:
        counts[judge(truth[l], outcomes[l])] += 1
    for k in kinds:
        totals[k] += counts[k]
    starts = [lo for lo, _ in regions]
    prev = None
    for l in scored:
        if prev is not None and truth[l] != prev:
            boundary_dists.append(min(abs(l - s) for s in starts) if starts else l)
        prev = truth[l]
    for lo, hi in regions:
        labels = [truth[l] for l in scored if lo <= l <= hi]
        if labels:
            pure += max(labels.count(x) for x in set(labels))
            scored_in_regions += len(labels)
    n = len(scored)
    rows.append((name, n, counts))

def share(x, n):
    return "%5.1f%%" % (100.0 * x / n) if n else "    -"

print("Per fixture (scored lines: correct / honest-ambiguous / wrong / unknown)")
for name, n, c in rows:
    print("  %-16s %4d  %s" % (name, n, "  ".join(share(c[k], n) for k in kinds)))
total = sum(totals.values())
print("")
print("Totals over %d scored lines in %d fixtures" % (total, len(rows)))
for k in kinds:
    print("  %-17s %s" % (k, share(totals[k], total)))
answered = totals["correct"] + totals["wrong"]
print("  %-17s %s" % ("answered precision", share(totals["correct"], answered)))
mean_boundary = sum(boundary_dists) / len(boundary_dists) if boundary_dists else 0.0
print("  %-17s %.2f lines over %d truth boundaries" % ("boundary error", mean_boundary, len(boundary_dists)))
print("  %-17s %s" % ("purity", share(pure, scored_in_regions)))
PY
