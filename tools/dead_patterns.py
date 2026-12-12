#!/usr/bin/env python3
"""Dead-grammar-patterns report for the shipped grammars.

For every grammar in examples/grammars, count how often each [[patterns]]
entry fires (the "pattern" provenance index of primary events, partials
included) over a corpus: src/**/*.zig plus the fixture sources under
tests/fixtures/. A grammar with declared [language] extensions runs
only on files whose name ends with one of them; a grammar without extensions
runs on the whole corpus. Patterns with a zero count are reported as dead on
this corpus (a pattern for a construct the corpus lacks reads the same, so
read the corpus size per grammar before deleting).

Exit 0 on a successful report, 2 on usage/tool failure.
"""
import glob
import json
import os
import subprocess
import sys
import tomllib

GRAMMAR_DIR = "examples/grammars"
CORPUS_GLOBS = ["src/**/*.zig", "tests/fixtures/**"]
SKIP_SUFFIXES = (".toml", ".truth", ".feature")


def run(lasp, args):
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


def corpus_files():
    files = []
    for pat in CORPUS_GLOBS:
        for f in sorted(glob.glob(pat, recursive=True)):
            if os.path.isfile(f) and not f.endswith(SKIP_SUFFIXES):
                files.append(f)
    return sorted(set(files))


def main():
    lasp = sys.argv[1] if len(sys.argv) > 1 else ".bin/lasp"
    if not (os.path.isfile(lasp) and os.access(lasp, os.X_OK)):
        print("error: LASP binary not found or not executable: %s" % lasp, file=sys.stderr)
        return 2
    grammars = sorted(glob.glob(os.path.join(GRAMMAR_DIR, "*.toml")))
    if not grammars:
        print("error: no grammars match %s" % GRAMMAR_DIR, file=sys.stderr)
        return 2
    corpus = corpus_files()
    if not corpus:
        print("error: empty corpus", file=sys.stderr)
        return 2
    print("LASP dead-patterns report (binary: %s)" % lasp)
    print("note: per-pattern primary-event counts (provenance index) over %d corpus files; zero means dead on this corpus, not necessarily dead" % len(corpus))
    total_dead = 0
    for gpath in grammars:
        with open(gpath, "rb") as fh:
            doc = tomllib.load(fh)
        patterns = doc.get("patterns", [])
        exts = doc.get("language", {}).get("extensions", [])
        if exts:
            files = [f for f in corpus if any(os.path.basename(f).endswith(x) for x in exts)]
        else:
            files = corpus
        counts = [0] * len(patterns)
        for f in files:
            for e in run(lasp, ["parse", f, "-g", gpath, "--provenance", "--jsonl"]):
                idx = e.get("pattern")
                if idx is not None and len(counts) > idx >= 0:
                    counts[idx] += 1
        dead = [(i, p.get("type", "?")) for i, p in enumerate(patterns) if counts[i] == 0]
        total_dead += len(dead)
        print("== %s: %d/%d patterns fired on %d files ==" % (os.path.basename(gpath), len(patterns) - len(dead), len(patterns), len(files)))
        for i, t in dead:
            print("  pattern %d (%s) never fires" % (i, t))
    print("summary: %d dead pattern(s) across %d grammars" % (total_dead, len(grammars)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
