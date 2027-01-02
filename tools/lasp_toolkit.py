"""Shared toolkit for LASP-driven report tools.

Heredoc tools (run from repo root) import this with:
    sys.path.insert(0, "tools")
    import lasp_toolkit as tk
"""
import glob
import json
import os
import signal
import subprocess
import sys
from bisect import bisect_right
from collections import defaultdict


def sigpipe_guard():
    """A closed downstream pipe (`| head`) is a clean exit, not a traceback."""
    signal.signal(signal.SIGPIPE, lambda *_: os._exit(0))


def run_raw(lasp, args, cwd=None):
    """Invoke lasp with args (in cwd when given), return (returncode, stdout_bytes, stderr).

    returncode is None when the command could not be started (stderr holds
    the OS error). stdout is bytes (empty on failure or start error)."""
    cmd = [lasp] + list(args)
    try:
        p = subprocess.run(cmd, capture_output=True, cwd=cwd)
    except OSError as e:
        return (None, b"", str(e))
    stderr = p.stderr.decode("utf-8", "replace")
    if p.returncode != 0:
        return (p.returncode, b"", stderr)
    return (p.returncode, p.stdout, stderr)


def parse_jsonl(stdout):
    """Parse JSONL bytes into records (same rules as run_capture)."""
    records = []
    # split("\n"), not splitlines(): splitlines also cuts at U+0085, U+2028
    # and U+2029, which a token's `text` or an event's `doc` may hold.
    lines = stdout.decode("utf-8", "replace").split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    for line in lines:
        if line.strip():
            records.append(json.loads(line))
    return records


def run_capture(lasp, args, cwd=None):
    """Invoke lasp with args (in cwd when given), return (returncode, records, stderr).

    returncode is None when the command could not be started (stderr holds
    the OS error). Records are parsed from JSONL stdout only on success."""
    rc, stdout, stderr = run_raw(lasp, args, cwd)
    if rc is None or rc != 0:
        return (rc, [], stderr)
    return (rc, parse_jsonl(stdout), stderr)


def run(lasp, args):
    """Invoke lasp with args, parse JSONL stdout, exit 2 on failure."""
    cmd = [lasp] + list(args)
    rc, records, err = run_capture(lasp, args)
    if rc is None:
        print("error: failed to run: %s (%s)" % (" ".join(cmd), err), file=sys.stderr)
        sys.exit(2)
    if rc != 0:
        print("error: command failed (exit %d): %s" % (rc, " ".join(cmd)), file=sys.stderr)
        sys.exit(2)
    return records


def scan_files(glob_pattern):
    """Sorted files matching glob_pattern; exit 2 when empty."""
    files = sorted(glob.glob(glob_pattern, recursive=True))
    if not files:
        print("error: no files match %s" % glob_pattern, file=sys.stderr)
        sys.exit(2)
    return files


def is_test_file(path, suffixes=None, names=None):
    """Classify by suffix and name lists; by default TEST_FILE_SUFFIXES /
    TEST_FILE_NAMES from the environment."""
    if suffixes is None:
        suffixes = os.environ["TEST_FILE_SUFFIXES"].split()
    if names is None:
        names = os.environ["TEST_FILE_NAMES"].split()
    test_suffixes = tuple(suffixes)
    test_names = set(names)
    base = os.path.basename(path)
    return base.endswith(test_suffixes) or base in test_names


def load_test_regions(lasp, path, test_grammar):
    """Return sorted (start, body_end) regions for test blocks in path."""
    regions = []
    for e in run(lasp, ["parse", path, "-g", test_grammar, "--jsonl"]):
        if "body_end" in e:
            regions.append((e["start"], e["body_end"]))
    regions.sort()
    return regions


def _prefix_max_ends(regions):
    """Prefix maxima of the region ends, for fast containment queries."""
    out = []
    mx = None
    for r in regions:
        end = r[1]
        if mx is None or end > mx:
            mx = end
        out.append(mx)
    return out


def make_enclosing_region(regions):
    """Return enclosing(pos) for sorted regions [(start, end, ...)]: the
    innermost region containing pos (start <= pos < end, latest start wins),
    or None when pos is outside every region."""
    starts = [r[0] for r in regions]
    max_ends = _prefix_max_ends(regions)

    def enclosing(pos):
        i = bisect_right(starts, pos) - 1
        if i < 0 or max_ends[i] <= pos:
            return None
        while regions[i][1] <= pos:
            i -= 1
        return regions[i]

    return enclosing


def make_containing_regions(regions):
    """Return containing(start, end) for sorted regions [(start, end, ...)]:
    the regions whose extent contains the span (r_start <= start < r_end and
    end <= r_end), outermost first."""
    starts = [r[0] for r in regions]
    max_ends = _prefix_max_ends(regions)

    def containing(start, end):
        out = []
        i = bisect_right(starts, start) - 1
        while i >= 0 and max_ends[i] >= end:
            r = regions[i]
            if start < r[1] and end <= r[1]:
                out.append(r)
            i -= 1
        out.reverse()
        return out

    return containing


def make_in_test(regions, file_is_test):
    """Return a predicate: is a source position inside a test block/file?"""
    enclosing = make_enclosing_region(regions)

    def in_test(pos):
        if file_is_test:
            return True
        return enclosing(pos) is not None

    return in_test


def functions_from_events(events, def_types=None):
    """Return sorted [(start, body_end, name, line)] for the function extents in events."""
    if def_types is None:
        def_types = {"function", "pub_function"}
    out = []
    for e in events:
        if e.get("type") in def_types and "name" in e and "body_end" in e:
            out.append((e["start"], e["body_end"], e["name"], e["line"]))
    out.sort()
    return out


def load_functions(lasp, path, extent_grammar, def_types=None):
    """Return [(start, body_end, name, line)] for function extents."""
    return functions_from_events(run(lasp, ["parse", path, "-g", extent_grammar, "--jsonl"]), def_types)


def identifier_mentions(lasp, path, in_test, on_prod=None):
    """Return (prod_mentions, test_mentions) as defaultdict(int) by name.
    on_prod(name, start), when given, is called for each production mention."""
    mentions_prod = defaultdict(int)
    mentions_test = defaultdict(int)
    for t in run(lasp, ["parse", path, "--tokens", "--jsonl", "--token-text"]):
        if t.get("type") != "identifier":
            continue
        name = t["text"]
        if in_test(t["start"]):
            mentions_test[name] += 1
        else:
            mentions_prod[name] += 1
            if on_prod is not None:
                on_prod(name, t["start"])
    return mentions_prod, mentions_test


def token_shape(tokens, start, end):
    """Normalized token shape in [start, end): I/S/N or punctuation text.
    tokens come from `parse --tokens --jsonl --token-text` (sorted by start)."""
    shape = []
    # tokens are sorted by start; find the first token starting at or after start.
    lo = 0
    hi = len(tokens)
    while lo < hi:
        mid = (lo + hi) // 2
        if tokens[mid]["start"] < start:
            lo = mid + 1
        else:
            hi = mid
    i = lo
    while i < len(tokens) and tokens[i]["start"] < end:
        t = tokens[i]
        kind = t.get("type")
        if kind in ("identifier", "keyword"):
            shape.append("I")
        elif kind == "string":
            shape.append("S")
        elif kind == "number":
            shape.append("N")
        else:
            shape.append(t["text"])
        i += 1
    return shape


def import_edges(lasp, files, import_grammar):
    """Return dict path -> set of resolved known .zig import targets."""
    known = set(files)
    edges = defaultdict(set)
    for f in files:
        for e in run(lasp, ["parse", f, "-g", import_grammar, "--jsonl"]):
            path = e.get("path", "").strip('"')
            if not path.endswith(".zig"):
                continue
            target = os.path.normpath(os.path.join(os.path.dirname(f), path))
            if target in known:
                edges[f].add(target)
        edges.setdefault(f, set())
    return edges


def make_attributor(defs):
    """Return attribute(pos) for defs sorted [(start, name_or_None)]: the name
    at the nearest preceding start (bisect_right, so the last of equal starts
    wins), None before the first start or after a nameless (top-level) start."""
    starts = [d[0] for d in defs]

    def attribute(pos):
        i = bisect_right(starts, pos) - 1
        if i < 0:
            return None
        return defs[i][1]

    return attribute


def attribute_nearest_start(defs, pos):
    """Nearest preceding start wins; defs are sorted [(start, name_or_None)]."""
    return make_attributor(defs)(pos)
