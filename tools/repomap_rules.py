"""Shared pure helpers for repomap modules."""
from bisect import bisect_left
import fnmatch
import os

import lasp_toolkit as tk

COMMON_NAME_FILES = 5


def glob_match(pattern, path):
    """Glob rule: no '/' matches basename, else whole path; * crosses /."""
    if "/" not in pattern:
        return fnmatch.fnmatchcase(os.path.basename(path), pattern)
    return fnmatch.fnmatchcase(path, pattern)


class Item:
    def __init__(self, path, name, kind, line, start, end, score=0.0, source_line="", col=0):
        self.col = col
        self.path = path
        self.name = name
        self.kind = kind
        self.line = line
        self.start = start
        self.end = end
        self.score = score
        self.source_line = source_line


def is_test_file(path, cfg):
    pats = list(getattr(getattr(cfg, "tests", None), "files", None) or [])
    return any(glob_match(pat, path) for pat in pats)


def drop_reason(rel, size, cfg, include_tests, is_binary=False, missing=False):
    """Classify why a path is dropped, or None if kept."""
    if any(glob_match(pat, rel) for pat in (getattr(cfg, "exclude", None) or [])):
        return "excluded"
    if missing:
        return "missing"
    if size > getattr(cfg, "max_file_bytes", 0):
        return "oversized"
    if is_binary:
        return "binary"
    if is_test_file(rel, cfg) and not include_tests:
        return "tests"
    return None


def region_line_spans(scan):
    """Return [(start_line, end_line, region_start_line), ...] for a scan."""
    regions = list(getattr(scan, "test_regions", None) or [])
    tokens = list(getattr(scan, "tokens", None) or [])
    if not tokens or not regions:
        return []
    starts = [t.get("start", 0) for t in tokens]
    out = []
    for reg in regions:
        if not isinstance(reg, (tuple, list)) or len(reg) < 2:
            continue
        rs = reg[0]
        re_ = reg[1]
        if len(reg) >= 3 and reg[2] is not None:
            rline = reg[2]
        else:
            i = bisect_left(starts, rs)
            if i >= len(tokens):
                i = len(tokens) - 1
            rline = tokens[i].get("line")
        # start line = token at/after rs
        i = bisect_left(starts, rs)
        if i >= len(tokens):
            continue
        start_line = tokens[i].get("line")
        # end line = last token with start < re_
        j = bisect_left(starts, re_) - 1
        if j < 0:
            j = 0
        end_line = tokens[j].get("line")
        if start_line is None or end_line is None or rline is None:
            continue
        out.append((start_line, end_line, rline))
    return out


def leading_run_start(by_line, line):
    """First line of contiguous comment run ending on line-1."""
    ln = line - 1
    if ln not in by_line:
        return line
    while (ln - 1) in by_line:
        ln -= 1
    return ln

def comment_kinds_for_gset(gset):
    kinds = {"comment"}
    for g in (gset or []):
        kinds.update(getattr(g, "comment_kinds", None) or [])
    return kinds


def attribution_starts(scan, items):
    """Return [(attr_start_line, item), ...] sorted by attribution start.
    Only column-0 Items start an attribution: a hunk inside an indented
    Definition belongs to the outermost column-0 owner."""
    comment_kinds = comment_kinds_for_gset(getattr(scan, "gset", None) or [])
    by_line = {}
    for t in (getattr(scan, "tokens", None) or []):
        if t.get("type") in comment_kinds:
            ln = t.get("line")
            if ln is not None:
                by_line.setdefault(ln, []).append(t.get("text", ""))
    out = []
    for it in items:
        line = getattr(it, "line", None)
        if line is None or getattr(it, "col", 0) != 0:
            continue
        out.append((leading_run_start(by_line, line), it))
    out.sort(key=lambda x: (x[0], getattr(x[1], "start", 0), getattr(x[1], "name", "")))
    return out



def region_keep(scan, mode):
    """Return predicate(pos)->bool for a region filter mode."""
    regions = list(getattr(scan, "test_regions", None) or [])
    in_test = tk.make_in_test(regions, False)
    if mode == "all":
        return lambda pos: True
    if mode == "inside":
        return lambda pos: in_test(pos)
    # outside (default)
    return lambda pos: not in_test(pos)


def file_mentions(scan, ref_field, keep, event_keep=None):
    """Collect identifier mention counts for a scan.

    keep(pos) filters token positions. event_keep(pos) filters reference-field
    events when provided.
    """
    mentions = {}
    for t in (getattr(scan, "tokens", None) or []):
        pos = t.get("start", 0)
        if not keep(pos):
            continue
        txt = t.get("text")
        if txt is None:
            continue
        mentions[txt] = mentions.get(txt, 0) + 1

    by_start = sorted(getattr(scan, "tokens", None) or [], key=lambda t: t.get("start", 0))
    tok_starts = [t.get("start", 0) for t in by_start]
    for ev in (getattr(scan, "events", None) or []):
        if ev.get("partial") is True:
            continue
        val = ev.get(ref_field)
        if not isinstance(val, str):
            continue
        ev_start = ev.get("start", 0)
        ev_end = ev.get("end", ev_start)
        if event_keep is not None and not event_keep(ev_start):
            continue
        found_inside = False
        j = bisect_left(tok_starts, ev_start)
        while j < len(by_start) and tok_starts[j] < ev_end:
            t = by_start[j]
            if t.get("end", tok_starts[j]) <= ev_end and t.get("text") == val:
                found_inside = True
                break
            j += 1
        if not found_inside:
            mentions[val] = mentions.get(val, 0) + 1
    return mentions


def path_mentions(scan, node_set, keep):
    """Return target paths mentioned by string-like tokens."""
    out = []
    a = getattr(scan, "path", "")
    for t in (getattr(scan, "tokens", None) or []):
        pos = t.get("start", 0)
        if not keep(pos):
            continue
        txt = t.get("text")
        if not txt:
            continue
        stripped = txt.strip("\"'`")
        candidates = [stripped]
        plain = stripped.removeprefix("./")
        if plain != stripped:
            candidates.append(plain)
        seen = set()
        for cand in candidates:
            if not cand or cand in seen:
                continue
            seen.add(cand)
            if cand in node_set and cand != a:
                out.append(cand)
            rel = os.path.normpath(os.path.join(os.path.dirname(a), cand))
            if rel in node_set and rel != a:
                out.append(rel)
    return out


def configured_targets(scan, row, node_set, keep):
    """Return target paths from configured edge-grammar events."""
    del keep  # configured edges are not filtered by position
    grammar = row.get("grammar") if isinstance(row, dict) else getattr(row, "grammar", None)
    field = row.get("field") if isinstance(row, dict) else getattr(row, "field", None)
    resolve = row.get("resolve", "file_dir") if isinstance(row, dict) else getattr(row, "resolve", "file_dir")
    a = getattr(scan, "path", "")
    out = []
    for gname, evs in (getattr(scan, "edge_events", None) or []):
        if gname != grammar and os.path.basename(gname) != os.path.basename(str(grammar)):
            continue
        for ev in evs:
            val = ev.get(field)
            if not isinstance(val, str):
                continue
            val = val.strip("\"'`")
            if resolve == "root":
                target = os.path.normpath(val)
            else:
                target = os.path.normpath(os.path.join(os.path.dirname(a), val))
            if target in node_set and target != a:
                out.append(target)
    return out
