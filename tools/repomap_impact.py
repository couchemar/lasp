"""Impact analysis over name-based graph edges."""
from __future__ import annotations

import bisect
import math
import os
import shlex
import subprocess
from collections import namedtuple

import lasp_toolkit as tk
import repomap_rules as rr

COMMON_NAME_FILES = rr.COMMON_NAME_FILES
MANY_CHANGES = 20

Hunk = namedtuple("Hunk", "old_start old_count new_start new_count")
Change = namedtuple("Change", "path status kind reason whole new_ranges old_ranges")
ChangeSet = namedtuple("ChangeSet", "changes untracked base_rev base_label")
Changed_Set = ChangeSet
Touch = namedtuple("Touch", "names removed file_level region_only not_walked")
Touched_Name = namedtuple("Touched_Name", "path name basis kind line end_line")
Removed_Def = namedtuple("Removed_Def", "path name")
Surface = namedtuple("Surface", "pairs file_level_paths deleted_paths pseudo_items files_defining walked not_walked per_change notes")
Dependent = namedtuple("Dependent", "path distance score refs mentions path_only path_weight", defaults=(0.0,))
WalkResult = namedtuple("WalkResult", "dependents names_walked")
Guard = namedtuple("Guard", "path line names path_hit")

class Report:
    def __init__(self, changed_rows=None, dependents_rows=None, guards_rows=None, confirm_rows=None, stats=None,
                 source_label="", whole_mode=False, depth=1, tests_files=0, regions=0, counts=None,
                 changes=None, surface=None, dependents=None, guards=None, lasp_display="", grammar_display=None,
                 ref_field="", failed=0, tests_configured=False):
        # support test-style: Report(changed_rows, dep_rows, guard_rows, confirm_rows, stats)
        self.changed_rows = changed_rows or []
        self.dependents_rows = dependents_rows or []
        self.guards_rows = guards_rows or []
        self.confirm_rows = confirm_rows or []
        self.stats = stats or {}
        self.source_label = source_label
        self.whole_mode = whole_mode
        self.depth = depth
        self.tests_files = tests_files
        self.regions = regions
        self.counts = counts
        self.changes = changes or []
        self.surface = surface
        self.dependents = dependents or []
        self.guards = guards or []
        self.lasp_display = lasp_display
        self.grammar_display = grammar_display or {}
        self.ref_field = ref_field
        self.failed = failed
        self.tests_configured = tests_configured


class ImpactError(Exception):
    pass


def _die_msg(msg):
    raise ImpactError(msg)


def git(root, args, env=None):
    e = (os.environ.copy() if env is None else env.copy())
    e["GIT_OPTIONAL_LOCKS"] = "0"
    e["GIT_LITERAL_PATHSPECS"] = "1"
    try:
        p = subprocess.run(["git"] + list(args), cwd=root, capture_output=True, env=e)
    except OSError as err:
        if getattr(err, "filename", "") == "git" or err.errno == 2:
            _die_msg("error: git not found")
        raise
    return p


def _git_bytes(root, args, env=None):
    p = git(root, args, env=env)
    if p.returncode != 0:
        first = (p.stderr or b"").decode("utf-8", "replace").strip().split("\n")[0]
        sub = args[0] if args else "git"
        _die_msg("error: git %s failed: %s" % (sub, first))
    return p.stdout


def _git_text(root, args, env=None):
    return _git_bytes(root, args, env=env).decode("utf-8", "replace")


def diff_args(extra=None):
    args = ["diff", "--no-renames", "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative"]
    if extra:
        args.extend(extra)
    return args


def parse_hunk_header(line):
    if not line.startswith("@@ "):
        raise ImpactError("error: malformed hunk header")
    import re
    m = re.match(r"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", line)
    if not m:
        raise ImpactError("error: malformed hunk header")
    old_start = int(m.group(1))
    old_count = int(m.group(2)) if m.group(2) is not None else 1
    new_start = int(m.group(3))
    new_count = int(m.group(4)) if m.group(4) is not None else 1
    return (old_start, old_count, new_start, new_count)


def _range_from(start, count):
    if count == 0:
        return None
    return (start, start + count - 1)


def _git_version_check(env=None):
    p = git(".", ["--version"], env=env)
    if p.returncode != 0:
        return
    out = (p.stdout or b"").decode("utf-8", "replace").strip()
    # parse "git version X.Y..."
    import re
    m = re.search(r"(\d+)\.(\d+)", out)
    if not m:
        return
    major = int(m.group(1)); minor = int(m.group(2))
    if (major, minor) < (2, 28):
        _die_msg("error: git 2.28 or later is required (found %d.%d)" % (major, minor))


def _empty_tree(root, env=None):
    return _git_text(root, ["hash-object", "-t", "tree", "/dev/null"], env=env).strip()


def _has_head(root, env=None):
    p = git(root, ["rev-parse", "--verify", "-q", "HEAD^{commit}"], env=env)
    return p.returncode == 0


def _base_rev(root, base, env=None):
    if base is None:
        if _has_head(root, env=env):
            return "HEAD"
        return _empty_tree(root, env=env)
    if base == "":
        _die_msg("error: --base expects a revision")
    if base.startswith("-"):
        _die_msg("error: unknown option: %s" % base)
    # verify
    p = git(root, ["rev-parse", "--verify", "-q", base + "^{commit}"], env=env)
    if p.returncode != 0:
        _die_msg("error: --base: not a commit: %s" % base)
    return base


def _norm_path(path, cwd, root):
    # like seeds: relative to cwd, then to top-level-relative os.path.normpath
    if os.path.isabs(path):
        abs_p = path
    else:
        abs_p = os.path.join(cwd, path)
    rel = os.path.relpath(abs_p, root)
    return os.path.normpath(rel)


def _classify_path(rel, status, fileset, cfg, root, base_rev, env=None):
    if rel in fileset:
        kind = "test" if rr.is_test_file(rel, cfg) else "prod"
        return kind, None
    if status == "D":
        # excluded by glob?
        if any(rr.glob_match(pat, rel) for pat in (getattr(cfg, "exclude", None) or [])):
            return "unmapped", "excluded"
        # exists at base?
        p = git(root, ["cat-file", "-e", "%s:%s" % (base_rev, rel)], env=env)
        if p.returncode != 0:
            return "unmapped", "not in file set"
        # blob size
        try:
            size = int(_git_text(root, ["cat-file", "-s", "%s:%s" % (base_rev, rel)], env=env).strip())
        except Exception:
            size = 0
        # read head bytes
        head = _git_bytes(root, ["cat-file", "blob", "%s:%s" % (base_rev, rel)], env=env)[:8192]
        reason = rr.drop_reason(rel, size, cfg, True, is_binary=(b"\x00" in head), missing=False)
        # drop_reason returns "tests" for test files when include_tests False; but for deleted base blob we pass include_tests=True
        if reason == "tests":
            reason = None
        if reason in ("excluded", "oversized", "binary"):
            return "unmapped", "excluded" if reason == "excluded" else "not in file set"
        kind = "test" if rr.is_test_file(rel, cfg) else "prod"
        return kind, None
    # exists but not in file set (status M/A etc)
    full = os.path.join(root, rel)
    if not os.path.exists(full) or os.path.islink(full) or os.path.isdir(full):
        return "unmapped", "not in file set"
    try:
        size = os.path.getsize(full)
    except OSError:
        return "unmapped", "not in file set"
    try:
        with open(full, "rb") as f:
            head = f.read(8192)
    except OSError:
        return "unmapped", "not in file set"
    reason = rr.drop_reason(rel, size, cfg, True, is_binary=(b"\x00" in head), missing=False)
    if reason == "tests":
        reason = None
    if reason == "excluded":
        return "unmapped", "excluded"
    if reason in ("oversized", "binary"):
        return "unmapped", "not in file set"
    return "unmapped", "not in file set"


def read_hunks(root, base_rev, path, env=None):
    p = git(root, diff_args(["-U0", base_rev, "--", path]), env=env)
    if p.returncode != 0:
        first = (p.stderr or b"").decode("utf-8", "replace").strip().split("\n")[0]
        return ([], []), True, first
    out = (p.stdout or b"").decode("utf-8", "replace")
    new_ranges = []
    old_ranges = []
    saw_hunk = False
    for line in out.splitlines():
        if not line.startswith("@@ "):
            continue
        saw_hunk = True
        try:
            old_start, old_count, new_start, new_count = parse_hunk_header(line)
        except Exception:
            continue
        nr = _range_from(new_start, new_count)
        orr = _range_from(old_start, old_count)
        if nr is not None:
            new_ranges.append(nr)
        if orr is not None:
            old_ranges.append(orr)
    # binary/mode change only => no hunks
    if not saw_hunk:
        return ([], []), True, None
    return (new_ranges, old_ranges), False, None


def resolve_changes(root, cfg, base, paths, idents, file_set, cwd, env=None):
    _git_version_check(env=env)
    # validate base
    if base is not None and base == "":
        _die_msg("error: --base expects a revision")
    if base is not None and isinstance(base, str) and base.startswith("-"):
        _die_msg("error: unknown option: %s" % base)
    if base is not None and paths:
        _die_msg("error: --base cannot be combined with paths")

    if paths or (idents and base is None):
        # no diff is read: explicit paths are wholly changed, --ident alone changes nothing
        base_rev = "HEAD" if _has_head(root, env=env) else _empty_tree(root, env=env)
        changes = []
        for pth in paths or []:
            rel = _norm_path(pth, cwd, root)
            if rel not in file_set:
                _die_msg("error: not in file set: %s" % pth)
            if any(c.path == rel for c in changes):
                continue
            kind = "test" if rr.is_test_file(rel, cfg) else "prod"
            changes.append(Change(rel, "M", kind, None, True, (), ()))
        if paths:
            label = "files and names given" if idents else "files given"
        else:
            label = "names given"
        return ChangeSet(changes, [], base_rev, label)

    # diff mode
    diff_flags = ["--no-renames", "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative"]
    if base is not None:
        base_rev = _base_rev(root, base, env=env)
        base_label = "diff vs %s" % base
        if idents:
            base_label = "diff vs %s and names given" % base
    elif _has_head(root, env=env):
        base_rev = "HEAD"
        base_label = "diff vs HEAD"
    else:
        base_rev = _empty_tree(root, env=env)
        base_label = "diff vs the empty tree (no commit)"
    name_status = _git_bytes(root, ["diff", "--name-status", "-z"] + diff_flags + [base_rev], env=env)

    # parse name-status -z
    parts = name_status.decode("utf-8", "replace").split("\0")
    # entries: status, path, status, path...
    items = [p for p in parts if p != ""]
    changes = []
    i = 0
    while i < len(items):
        st = items[i]; i += 1
        if i >= len(items):
            break
        pth = items[i]; i += 1
        # normalize status (M, A, D, T, etc)
        st0 = st[:1]
        kind, reason = _classify_path(pth, st0, file_set, cfg, root, base_rev, env=env)
        if kind == "unmapped":
            changes.append(Change(pth, st0, "unmapped", reason, False, (), ()))
            continue
        # only modified files are read hunk by hunk (a test file's hunks name the test names it changed);
        # every other change is whole-file
        whole = True
        new_ranges = ()
        old_ranges = ()
        if st0 in ("M", "T"):
            (nr, orr), is_whole, err = read_hunks(root, base_rev, pth, env=env)
            if not err:
                whole = is_whole
                new_ranges = tuple(nr)
                old_ranges = tuple(orr)
        changes.append(Change(pth, st0, kind, reason, whole, tuple(new_ranges), tuple(old_ranges)))

    # untracked files are listed for every diff mode and never scanned
    out = _git_bytes(root, ["ls-files", "--others", "--exclude-standard", "-z"], env=env)
    untracked = [p for p in out.decode("utf-8", "replace").split("\0") if p]

    return ChangeSet(changes, untracked, base_rev, base_label)


def write_base_blobs(root, base_rev, changes, tmpdir, kinds=("prod",)):
    out = []
    n = 0
    for ch in changes:
        if getattr(ch, "kind", None) not in kinds:
            continue
        status = getattr(ch, "status", None)
        whole = getattr(ch, "whole", False)
        take = status in ("M", "D") or whole
        if not take:
            continue
        path = ch.path
        # check exists at base
        p = git(root, ["cat-file", "-e", "%s:%s" % (base_rev, path)])
        if p.returncode != 0:
            continue
        blob = _git_bytes(root, ["cat-file", "blob", "%s:%s" % (base_rev, path)])
        base_name = os.path.basename(path)
        # keep same basename so grammar matching works; use per-file subdir for uniqueness
        d = os.path.join(tmpdir, str(n))
        os.makedirs(d, exist_ok=True)
        abs_tmp = os.path.join(d, base_name)
        n += 1
        try:
            with open(abs_tmp, "wb") as f:
                f.write(blob)
        except OSError as err:
            _die_msg("error: cannot write a temporary file: %s" % err)
        out.append((path, abs_tmp))
    return out


def _names_of_items(items):
    return {it.name for it in items if getattr(it, "kind", None) != "file" and getattr(it, "name", None)}


def _attr_starts(scan, items):
    its = [it for it in items if getattr(it, "kind", None) != "file"]
    return rr.attribution_starts(scan, its)


def _cut_range_outside_regions(start, end, spans):
    # spans: [(rs, re, rline), ...] line ranges of regions
    # return list of (s,e) subranges outside all regions
    if start > end:
        return []
    # normalize spans
    regs = [(s, e) for (s, e, _l) in spans if e >= start and s <= end]
    regs.sort()
    out = []
    cur = start
    for rs, re in regs:
        if re < cur:
            continue
        if rs > cur:
            out.append((cur, min(end, rs - 1)))
        cur = max(cur, re + 1)
        if cur > end:
            break
    if cur <= end:
        out.append((cur, end))
    return out


def _range_inside_any_region(start, end, spans):
    # is there any line in range inside a region?
    for rs, re, _l in spans:
        if not (end < rs or start > re):
            return True
    return False


def _range_fully_in_regions(start, end, spans):
    # every line in [start,end] lies in some region
    remaining = _cut_range_outside_regions(start, end, spans)
    return remaining == []


def _touched_for_ranges(ranges, scan, items, use_regions=True):
    # returns (names_set, file_level_bool, any_inside_region, all_in_regions)
    spans = rr.region_line_spans(scan) if (scan is not None and use_regions) else []
    starts = _attr_starts(scan, items)
    attr_pairs = [(s, getattr(it, "name", None)) for (s, it) in starts]
    attr = tk.make_attributor(attr_pairs)
    # just need starts list for bisect
    start_lines = [s for (s, _it) in starts]
    names = set()
    file_level = False
    saw_any = False
    any_inside = False
    all_in_regions = True
    for s, e in ranges:
        if s is None or e is None:
            continue
        if s > e:
            continue
        saw_any = True
        if _range_inside_any_region(s, e, spans):
            any_inside = True
        outside = _cut_range_outside_regions(s, e, spans)
        if outside:
            all_in_regions = False
        else:
            # fully in regions
            continue
        for os_, oe in outside:
            # name attributed at s
            n = attr(os_)
            if n is None:
                file_level = True
            else:
                names.add(n)
            # every Definition whose attribution start lies in (os_, oe]
            lo = bisect.bisect_right(start_lines, os_)
            hi = bisect.bisect_right(start_lines, oe)
            for k in range(lo, hi):
                it = starts[k][1]
                nm = getattr(it, "name", None)
                if nm:
                    names.add(nm)
    if not saw_any:
        all_in_regions = False
    return names, file_level, any_inside, all_in_regions and saw_any


def touched_names(change, items_now, items_base, scan_now, scan_base):
    # per-change touch
    path = change.path
    kind = getattr(change, "kind", "prod")
    status = getattr(change, "status", "M")
    whole = getattr(change, "whole", False)
    if kind != "prod":
        return Touch(tuple(), tuple(), False, False, tuple())
    now_items = [it for it in items_now if it.path == path]
    base_items = [it for it in items_base if it.path == path]
    if whole or status in ("A", "D"):
        names = _names_of_items(now_items) | _names_of_items(base_items)
        now_names = _names_of_items(now_items)
        removed = tuple(sorted(n for n in names if n not in now_names))
        return Touch(tuple(sorted(names)), removed, True, False, tuple())
    new_ranges = list(getattr(change, "new_ranges", ()) or ())
    old_ranges = list(getattr(change, "old_ranges", ()) or ())
    nms_new, fl_new, _in_new, all_new = _touched_for_ranges(new_ranges, scan_now, now_items)
    nms_old, fl_old, _in_old, all_old = _touched_for_ranges(old_ranges, scan_base, base_items)
    names = nms_new | nms_old
    file_level = fl_new or fl_old
    region_only = False
    had = bool(new_ranges or old_ranges)
    if had and not names and not file_level:
        sides_all = True
        if new_ranges and not all_new:
            sides_all = False
        if old_ranges and not all_old:
            sides_all = False
        if not new_ranges and not old_ranges:
            sides_all = False
        if sides_all:
            region_only = True
    now_names = _names_of_items(now_items)
    removed = tuple(sorted(n for n in names if n not in now_names))
    return Touch(tuple(sorted(names)), removed, bool(file_level), bool(region_only), tuple())


def build_surface(changes, items_now, items_base, scans_now, scans_base, idents):
    # group items by path
    now_by = {}
    for it in items_now:
        now_by.setdefault(it.path, []).append(it)
    base_by = {}
    for it in items_base:
        base_by.setdefault(it.path, []).append(it)

    per_change = {}
    file_level_paths = set()
    deleted_paths = set()
    pseudo_items = []

    for ch in changes:
        path = ch.path
        kind = getattr(ch, "kind", "prod")
        status = getattr(ch, "status", "M")
        whole = getattr(ch, "whole", False)
        scan_now = scans_now.get(path) if isinstance(scans_now, dict) else None
        scan_base = scans_base.get(path) if isinstance(scans_base, dict) else None
        if kind != "prod":
            # test or unmapped: no pair, no file_level path contribution
            per_change[path] = Touch(tuple(), tuple(), False, False, tuple())
            continue

        names = set()
        removed = set()
        file_level = False
        region_only = False
        not_walked = []

        if whole or status in ("A", "D"):
            names = _names_of_items(now_by.get(path, [])) | _names_of_items(base_by.get(path, []))
            file_level = True
        else:
            # hunk mode
            new_ranges = list(getattr(ch, "new_ranges", ()) or ())
            old_ranges = list(getattr(ch, "old_ranges", ()) or ())
            nms_new, fl_new, _in_new, all_new = _touched_for_ranges(new_ranges, scan_now, now_by.get(path, []))
            nms_old, fl_old, _in_old, all_old = _touched_for_ranges(old_ranges, scan_base, base_by.get(path, []))
            names = nms_new | nms_old
            file_level = fl_new or fl_old
            # region only when had changed lines and all lay in regions
            had = bool(new_ranges or old_ranges)
            if had and (all_new if new_ranges else True) and (all_old if old_ranges else True) and not names and not file_level:
                # need to ensure there were actually ranges and all in regions
                # but also consider case where one side had no ranges
                sides_all = True
                if new_ranges and not all_new:
                    sides_all = False
                if old_ranges and not all_old:
                    sides_all = False
                if not new_ranges and not old_ranges:
                    sides_all = False
                if sides_all and had:
                    region_only = True
            # but don't mark region_only if names found outside
            if names or file_level:
                region_only = False

        # removed names
        now_names = _names_of_items(now_by.get(path, []))
        removed = set(n for n in names if n not in now_names)
        # pseudo-items for removed names (from base)
        if removed:
            base_items = [it for it in base_by.get(path, []) if getattr(it, "kind", None) != "file" and it.name in removed]
            for it in base_items:
                pseudo_items.append(rr.Item(path, it.name, getattr(it, "kind", "unknown"), getattr(it, "line", 1), 0, 0))
            # if no base item found but name touched at base, still create pseudo
            found = {it.name for it in base_items}
            for n in sorted(removed - found):
                pseudo_items.append(rr.Item(path, n, "unknown", 1, 0, 0))

        if status == "D":
            deleted_paths.add(path)

        per_change[path] = Touch(tuple(sorted(names)), tuple(sorted(removed)), bool(file_level), bool(region_only), tuple())

        if file_level:
            file_level_paths.add(path)

    # files_defining from prod items_now + pseudo (prod only)
    items_all = list(items_now) + list(pseudo_items)
    files_defining = {}
    for it in items_all:
        if getattr(it, "kind", None) == "file":
            continue
        # only production defining files count
        files_defining.setdefault(it.name, set()).add(it.path)
    files_defining = {n: frozenset(ps) for n, ps in files_defining.items()}

    # walked/not_walked for touched names and ident names
    touched_names = set()
    for ch in changes:
        if getattr(ch, "kind", None) != "prod":
            continue
        t = per_change.get(ch.path)
        if t:
            touched_names.update(t.names)
            touched_names.update(t.removed)

    ident_names = list(idents or [])
    # walked/not_walked and the pairs
    walked = set()
    not_walked = set()
    notes = []
    for n in sorted(touched_names):
        definers = files_defining.get(n, frozenset())
        k = len(definers)
        if k == 0:
            continue
        if k > COMMON_NAME_FILES:
            not_walked.add(n)
        else:
            walked.add(n)
    for n in ident_names:
        definers = files_defining.get(n, frozenset())
        k = len(definers)
        if k == 0:
            notes.append("note: no definition named %s in production files" % n)
            continue
        if k > COMMON_NAME_FILES:
            not_walked.add(n)
            notes.append("note: %s is defined in %d production files (more than %d): not walked" % (n, k, COMMON_NAME_FILES))
            continue
        walked.add(n)

    pairs = set()
    for ch in changes:
        if getattr(ch, "kind", None) != "prod":
            continue
        t = per_change.get(ch.path)
        if not t:
            continue
        for n in sorted(set(t.names) | set(t.removed)):
            if n in walked and n not in not_walked:
                pairs.add((ch.path, n))
    pseudo_keys = {(it.path, it.name) for it in pseudo_items}
    for n in ident_names:
        if n in walked and n not in not_walked:
            for f in sorted(files_defining.get(n, frozenset())):
                if (f, n) in pseudo_keys:
                    continue
                pairs.add((f, n))

    # update per_change not_walked
    new_per = {}
    for p, t in per_change.items():
        nw = tuple(sorted([n for n in (set(t.names) | set(t.removed)) if n in not_walked]))
        new_per[p] = Touch(t.names, t.removed, t.file_level, t.region_only, nw)
    per_change = new_per

    return Surface(frozenset(pairs), frozenset(file_level_paths), frozenset(deleted_paths), pseudo_items,
                   files_defining, frozenset(walked), frozenset(not_walked), per_change, notes)



NameDelta = namedtuple("NameDelta", "added removed modified")
Span = namedtuple("Span", "name side start end")
Detail = namedtuple("Detail", "path status kind names tests spans refs", defaults=((),))
ImpactResult = namedtuple("ImpactResult", "changes untracked surface dependents guards details stats notes "
                                          "lasp_display grammar_display ref_field")
EMPTY_DELTA = NameDelta((), (), ())
FILE_END = 10 ** 9
def _clip_to_regions(start, end, spans):
    """The parts of the line range [start, end] that lie inside a test region."""
    parts = []
    for rs, re_, _l in spans:
        s, e = max(start, rs), min(end, re_)
        if s <= e:
            parts.append((s, e))
    return parts
def _scope_touch(ranges, scan, items, within):
    """Names the line ranges touch among `items`. `within`: "outside" (production definitions, the rule of the walk),
    "inside" (the definitions of the test regions, a range attributed only to an item of its own region) or "all"
    (a test file)."""
    if within == "outside":
        return _touched_for_ranges(ranges, scan, items)[0]
    if within == "all":
        return _touched_for_ranges(ranges, scan, items, use_regions=False)[0]
    names = set()
    for rs, re_, _l in (rr.region_line_spans(scan) if scan is not None else []):
        own = [it for it in items if rs <= (getattr(it, "line", 0) or 0) <= re_]
        parts = [p for (s, e) in ranges for p in _clip_to_regions(s, e, [(rs, re_, _l)])]
        if own and parts:
            names |= _touched_for_ranges(parts, scan, own, use_regions=False)[0]
    return names
def _delta(touched, now_names, base_names):
    """Touched names split by where they exist: only now (added), only at the base (removed), both (modified)."""
    return NameDelta(tuple(sorted(n for n in touched if n in now_names and n not in base_names)),
                     tuple(sorted(n for n in touched if n in base_names and n not in now_names)),
                     tuple(sorted(n for n in touched if n in now_names and n in base_names)))
def _name_spans(names, scan, items, side, within):
    """Line spans (first attributed line .. last) of the items called `names`, so a hunk can be matched to a name."""
    starts = _attr_starts(scan, items)
    regions = rr.region_line_spans(scan) if scan is not None else []
    out = []
    for k, (s, it) in enumerate(starts):
        if it.name not in names:
            continue
        e = starts[k + 1][0] - 1 if k + 1 < len(starts) else FILE_END
        if within == "outside":
            later = [rs for rs, _re, _l in regions if rs > s]
            e = min([e] + [rs - 1 for rs in later])
        elif within == "inside":
            own = [re_ for rs, re_, _l in regions if rs <= s <= re_]
            e = min([e] + own)
        out.append(Span(it.name, side, s, e))
    return out
def _names_in(items):
    return _names_of_items(items)
def _group(items):
    by = {}
    for it in items:
        by.setdefault(it.path, []).append(it)
    return by
def _detail_scope(change, within, items_now, items_base, scan_now, scan_base, touched_prod=None):
    """(NameDelta, spans) of one change for one scope. Production names come from the walk's own touch
    (`touched_prod`), test names from the ranges."""
    items_now, items_base = items_now or [], items_base or []
    now_names, base_names = _names_in(items_now), _names_in(items_base)
    if touched_prod is not None:
        touched = set(touched_prod)
    elif getattr(change, "whole", False) or change.status in ("A", "D"):
        touched = now_names | base_names
    else:
        touched = (_scope_touch(list(change.new_ranges or ()), scan_now, items_now, within)
                   | _scope_touch(list(change.old_ranges or ()), scan_base, items_base, within))
    spans = (_name_spans(touched, scan_now, items_now, "new", within)
             + _name_spans(touched, scan_base, items_base, "old", within))
    return _delta(touched, now_names, base_names), spans
def _refs_on(scan, ranges, ref_field):
    """{referenced name: count} of the non-partial reference events (`ref_field`) on the lines of `ranges`."""
    out = {}
    if scan is None or not ref_field:
        return out
    for ev in (getattr(scan, "events", None) or []):
        val = ev.get(ref_field)
        line = ev.get("line")
        if ev.get("partial") is True or not isinstance(val, str) or not isinstance(line, int):
            continue
        if any(s <= line <= e for s, e in ranges):
            out[val] = out.get(val, 0) + 1
    return out
def ref_delta(change, scan_now, scan_base, ref_field):
    """The references a modified file's hunks gained and lost: (name, +k) where the new lines reference a name k
    times more than the old lines, then (name, -k) for names referenced less, most first. Empty for a whole-file
    change (an added or deleted file references everything it has)."""
    if getattr(change, "whole", False) or change.status in ("A", "D"):
        return ()
    new = _refs_on(scan_now, list(change.new_ranges or ()), ref_field)
    old = _refs_on(scan_base, list(change.old_ranges or ()), ref_field)
    delta = [(n, new.get(n, 0) - old.get(n, 0)) for n in set(new) | set(old)]
    gained = sorted(((n, d) for n, d in delta if d > 0), key=lambda x: (-x[1], x[0]))
    lost = sorted(((n, d) for n, d in delta if d < 0), key=lambda x: (x[1], x[0]))
    return tuple(gained + lost)
def change_details(changes, surface, prod_now, prod_base, tests_now, tests_base, scans_now, scans_base, ref_field=None):
    """One Detail per mapped change: the production names (the walk's touch) and the test names (test files, and the
    test regions of production files) added, removed and modified, the line spans of those names on the new and
    the old side, and the references the hunks gained and lost (`ref_delta`). `prod_*` are production items outside
    test regions, `tests_*` the test items of every changed file (`within="all"` for a test file, `"inside"` for
    the regions of a production file)."""
    pn, pb, tn, tb = _group(prod_now), _group(prod_base), _group(tests_now), _group(tests_base)
    details = []
    for ch in changes:
        kind = getattr(ch, "kind", None)
        if kind not in ("prod", "test"):
            continue
        path = ch.path
        sn, sb = scans_now.get(path), scans_base.get(path)
        names, spans = EMPTY_DELTA, []
        if kind == "prod":
            t = surface.per_change.get(path)
            touched = (set(t.names) | set(t.removed)) if t else set()
            names, spans = _detail_scope(ch, "outside", pn.get(path), pb.get(path), sn, sb, touched)
        within = "all" if kind == "test" else "inside"
        tests, tspans = _detail_scope(ch, within, tn.get(path), tb.get(path), sn, sb)
        details.append(Detail(path, ch.status, kind, names, tests, tuple(spans + tspans), ref_delta(ch, sn, sb, ref_field)))
    return details
def touched_of(delta):
    """Every name of a NameDelta, sorted."""
    return sorted(set(delta.added) | set(delta.removed) | set(delta.modified))
def tests_suffix(delta, label=""):
    """`[label ]names a, b (+k)  removed c` for the test names of a change; empty when it touched none."""
    names = touched_of(delta)
    if not names:
        return ""
    parts = ["%snames %s" % (label, _capped(names))]
    if delta.removed:
        parts.append("%sremoved %s" % (label, _capped(list(delta.removed))))
    return "  ".join(parts)
def walk(graph, changed_paths_or_surface, frontier_pairs=None, frontier_files=None, files_defining=None, walked_names=None, prod_set=None, depth=1, scans_now=None, ref_field=None):
    # support both simplified test signature and design signature
    # design: walk(graph, surface, depth, scans_now, ref_field) -> WalkResult
    if isinstance(changed_paths_or_surface, Surface):
        surface = changed_paths_or_surface
        dep = frontier_pairs if isinstance(frontier_pairs, int) else 1
        scans_now = frontier_files if isinstance(frontier_files, dict) else {}
        ref_field = files_defining if isinstance(files_defining, str) else "callee"
        changed = set(surface.per_change.keys()) | set(surface.file_level_paths) | set(surface.deleted_paths) | {p for (p, _n) in surface.pairs}
        visited = set(changed)
        fpairs = list(surface.pairs)
        ffiles = list(surface.file_level_paths)
        files_def = {k: set(v) for k, v in surface.files_defining.items()}
        walked_n = set(surface.walked)
        prod = None
        depth = dep
    else:
        visited = set(changed_paths_or_surface)
        fpairs = list(frontier_pairs or [])
        ffiles = list(frontier_files or [])
        files_def = {k: set(v) for k, v in (files_defining or {}).items()}
        walked_n = set(walked_names or [])
        prod = prod_set
        scans_now = scans_now or {}
        ref_field = ref_field or "callee"

    dependents = []
    used_names = {n for (_b, n) in fpairs}

    for hop in range(1, depth + 1):
        score = {}
        names_for = {}
        for b, n in sorted(fpairs):
            for a, w in sorted(graph.name_in_edges(b, n)):
                if a in visited:
                    continue
                if prod is not None and a not in prod:
                    continue
                definers = files_def.get(n, set())
                div = len(definers) if definers else 1
                score[a] = score.get(a, 0.0) + (w / div)
                names_for.setdefault(a, []).append((n, w / div, "id"))
        for b in sorted(ffiles):
            for a, w in sorted(graph.unnamed_in_edges(b)):
                if a in visited:
                    continue
                if prod is not None and a not in prod:
                    continue
                score[a] = score.get(a, 0.0) + w
                names_for.setdefault(a, []).append((None, w, "path"))

        new = sorted((a for a in score if score[a] > 0), key=lambda a: (-score[a], a))
        for a in new:
            refs, mentions = [], []
            nlist = names_for.get(a, [])
            has_id = any(kind == "id" for (_n, _w, kind) in nlist)
            has_path = any(kind == "path" for (_n, _w, kind) in nlist)
            path_only = has_path and not has_id
            path_weight = sum(ww for (_n, ww, kind) in nlist if kind == "path")
            by_name = {}
            for nm, ww, kind in nlist:
                if kind != "id" or nm is None:
                    continue
                by_name[nm] = by_name.get(nm, 0.0) + ww
            scan_a = scans_now.get(a) if isinstance(scans_now, dict) else None
            ref_names = set()
            if scan_a is not None and ref_field:
                for ev in (getattr(scan_a, "events", None) or []):
                    if ev.get("partial") is True:
                        continue
                    val = ev.get(ref_field)
                    if isinstance(val, str) and val in by_name:
                        ref_names.add(val)
            for nm, ww in by_name.items():
                if nm in ref_names:
                    refs.append((nm, ww))
                else:
                    mentions.append((nm, ww))
            refs.sort(key=lambda x: (-x[1], x[0]))
            mentions.sort(key=lambda x: (-x[1], x[0]))
            dependents.append(Dependent(a, hop, score[a], tuple(refs), tuple(mentions), path_only, path_weight))

        visited.update(new)
        ffiles = list(new)
        new_pairs = []
        for f in new:
            for n in sorted(walked_n):
                definers = files_def.get(n, set())
                if f in definers and n not in used_names:
                    new_pairs.append((f, n))
        used_names |= {n for (_f, n) in new_pairs}
        fpairs = new_pairs

    if isinstance(changed_paths_or_surface, Surface):
        return WalkResult(dependents, len(walked_n))
    return dependents


def describe(path, scan, names_weights, ref_field):
    by_name = {}
    for nm, ww in names_weights:
        by_name[nm] = by_name.get(nm, 0.0) + ww
    ref_names = set()
    if scan is not None and ref_field:
        for ev in (getattr(scan, "events", None) or []):
            if ev.get("partial") is True:
                continue
            val = ev.get(ref_field)
            if isinstance(val, str) and val in by_name:
                ref_names.add(val)
    refs = []
    mentions = []
    for nm, ww in by_name.items():
        if nm in ref_names:
            refs.append((nm, ww))
        else:
            mentions.append((nm, ww))
    refs.sort(key=lambda x: (-x[1], x[0]))
    mentions.sort(key=lambda x: (-x[1], x[0]))
    return refs, mentions


def _is_test_scan(scan, cfg):
    return rr.is_test_file(getattr(scan, "path", ""), cfg)


def find_guards(test_scans_or_all, prod_scans_or_names, surface_or_paths, ref_field=None, node_set=None, edge_rows=None):
    # design: find_guards(test_scans, prod_scans, surface, ref_field, node_set, edge_rows)
    # test: find_guards(scans, names, paths, ref_field, cfg)
    if isinstance(surface_or_paths, Surface):
        surface = surface_or_paths
        names = set(surface.walked)
        paths = set(surface.file_level_paths) | set(surface.deleted_paths)
        test_scans = list(test_scans_or_all)
        prod_scans = list(prod_scans_or_names)
        all_scans = test_scans + prod_scans
        cfg = None
        edge_rows = edge_rows or []
    else:
        # test signature
        all_scans = list(test_scans_or_all)
        names = set(prod_scans_or_names or [])
        paths = set(surface_or_paths or [])
        # 5th arg is cfg
        cfg = node_set
        node_set = set(paths) | set()
        edge_rows = []
        # split by cfg
        test_scans = [s for s in all_scans if cfg is not None and rr.is_test_file(getattr(s, "path", ""), cfg)]
        prod_scans = [s for s in all_scans if not (cfg is not None and rr.is_test_file(getattr(s, "path", ""), cfg))]

    out = []
    # node set for path mentions
    if not isinstance(node_set, set):
        node_set = set(node_set or [])
    if not node_set:
        # infer
        node_set = {getattr(s, "path", "") for s in all_scans} | set(paths)

    for scan in test_scans:
        parts = [(None, rr.region_keep(scan, "all"))]
        for line_no, keep in parts:
            m = rr.file_mentions(scan, ref_field, keep, event_keep=keep)
            hits = {n: m.get(n, 0) for n in names if m.get(n, 0)}
            targets = set(rr.path_mentions(scan, node_set, keep))
            for row in (edge_rows or []):
                targets.update(rr.configured_targets(scan, row, node_set, keep))
            path_hit = any(p in targets for p in paths)
            if hits or path_hit:
                out.append(Guard(getattr(scan, "path", ""), line_no, tuple(sorted(hits.items())), bool(path_hit)))

    for scan in prod_scans:
        spans = rr.region_line_spans(scan)
        if not spans:
            continue
        for (start, end, rline) in spans:
            # keep positions inside region [start,end) in terms of bytes? No - regions are (start,end) byte offsets in test_regions
            # But scan.test_regions contains byte ranges; region_line_spans gives line spans.
            # one part per region (start, end, line); keep(pos) = start <= pos < end
            # and "The region line is start_line of region_line_spans(scan)..." 
            # So use byte-region keep, line from region_line_spans.
            pass
        # use byte regions
        for reg in (getattr(scan, "test_regions", None) or []):
            if not isinstance(reg, (tuple, list)) or len(reg) < 2:
                continue
            rs, re_ = reg[0], reg[1]
            keep = lambda pos, rs=rs, re_=re_: (rs <= pos < re_)
            # determine line
            if len(reg) >= 3 and reg[2] is not None:
                line_no = reg[2]
            else:
                line_no = None
                toks = sorted((getattr(scan, "tokens", None) or []), key=lambda t: t.get("start", 0))
                for t in toks:
                    if t.get("start", 0) >= rs:
                        line_no = t.get("line")
                        break
                if line_no is None and toks:
                    line_no = toks[-1].get("line")
            m = rr.file_mentions(scan, ref_field, keep, event_keep=keep)
            hits = {n: m.get(n, 0) for n in names if m.get(n, 0)}
            targets = set(rr.path_mentions(scan, node_set, keep))
            for row in (edge_rows or []):
                targets.update(rr.configured_targets(scan, row, node_set, keep))
            path_hit = any(p in targets for p in paths)
            if hits or path_hit:
                out.append(Guard(getattr(scan, "path", ""), line_no, tuple(sorted(hits.items())), bool(path_hit)))

    out.sort(key=lambda g: (-(len(g.names) + (1 if g.path_hit else 0)), g.path, g.line or 0))
    return out


def _confirm_line(lasp, ref_field, name, path, grammar):
    """One ready-to-run `lasp query` line: every word, the selector included, is quoted for a POSIX shell."""
    selector = '*[%s="%s"]' % (ref_field, name.replace("\\", "\\\\").replace('"', '\\"'))
    return " ".join([shlex.quote(str(lasp)), "query", shlex.quote(selector), shlex.quote(str(path)),
                     "-g", shlex.quote(str(grammar))])


def confirm_commands(printed_dependents, ref_field=None, lasp_display=None, grammar_display=None, top=None):
    # design: confirm_commands(printed_dependents, ref_field, lasp_display, grammar_display)
    # test: confirm_commands([{path,name,reference_field,grammar,lasp}], top=...)
    out = []
    # detect test style: list of dicts with keys
    if printed_dependents and isinstance(printed_dependents[0], dict) and "name" in printed_dependents[0] and "grammar" in printed_dependents[0]:
        for d in printed_dependents:
            lasp = d.get("lasp", "lasp")
            rf = d.get("reference_field", ref_field)
            name = d.get("name")
            path = d.get("path")
            grammar = d.get("grammar")
            if not name or '"' in name or "\n" in name:
                continue
            out.append(_confirm_line(lasp, rf, name, path, grammar))
        return out

    # design style: dependents list, ref_field, lasp_display, grammar_display
    grammar_display = grammar_display or {}
    lasp = lasp_display or "lasp"
    count = 0
    for d in printed_dependents:
        refs = getattr(d, "refs", None) or []
        if not refs:
            continue
        name = refs[0][0]
        if not name or '"' in name or "\n" in name:
            continue
        path = getattr(d, "path", "")
        grammar = grammar_display.get(path, "")
        if not grammar:
            continue
        cmd = _confirm_line(lasp, ref_field, name, path, grammar)
        out.append(cmd)
        count += 1
        if count >= 3:
            break
    return out


MAX_ROW_NAMES = 4


def _capped(items):
    """Join up to MAX_ROW_NAMES rendered items; `(+k)` counts the rest."""
    shown = ", ".join(items[:MAX_ROW_NAMES])
    rest = len(items) - MAX_ROW_NAMES
    return shown + (" (+%d)" % rest if rest > 0 else "")


def dependent_row(dep, files_defining):
    """`  <path>  d<distance> <score>  refs a*, b (+k); mentions c; path w`, or `path` for a path-only dependent.
    A name defined in more than one production file carries `*`."""
    def mark(name):
        return name + ("*" if len(files_defining.get(name, ())) > 1 else "")

    parts = []
    if dep.refs:
        parts.append("refs " + _capped([mark(n) for n, _w in dep.refs]))
    if dep.mentions:
        parts.append("mentions " + _capped([mark(n) for n, _w in dep.mentions]))
    if parts and dep.path_weight > 0:
        parts.append("path %.1f" % dep.path_weight)
    detail = "; ".join(parts) if parts else "path"
    return "  %s  d%d %.3f  %s" % (dep.path, dep.distance, dep.score, detail)


def guard_row(guard):
    """`  <path>[:<line> (test region)]  a x2, b x1 (+k)[ path]`."""
    where = guard.path if guard.line is None else "%s:%s (test region)" % (guard.path, guard.line)
    ranked = sorted(guard.names, key=lambda nc: (-nc[1], nc[0]))
    bits = _capped(["%s x%d" % (n, c) for n, c in ranked]) if ranked else ""
    if guard.path_hit:
        bits = (bits + " path").strip()
    return "  %s  %s" % (where, bits)


def _source_line(stats):
    tests = ("tests %d files, %d regions" % (stats.get("tests_files", 0), stats.get("regions", 0))
             if stats.get("tests_configured") else "no [tests] configured")
    return "# source: %s; %s; depth %d; %s" % (stats.get("source", ""), stats.get("mode", "hunks"),
                                               stats.get("depth", 1), tests)


def render(report, budget):
    """The header and the four sections, rows limited by the budget.
    `report.confirm_rows` is a list, or a function of the number of dependent rows shown."""
    stats = report.stats
    sections = [
        ("changed", report.changed_rows, 0.2),
        ("dependents", report.dependents_rows, 0.6),
        ("guards", report.guards_rows, 0.9),
        ("confirm", report.confirm_rows, 1.0),
    ]
    shown = {}
    bytes_so_far = 0
    for name, rows, cumulative in sections:
        if callable(rows):
            rows = rows(len(shown["dependents"][1]))
        cap = math.floor(budget * cumulative)
        kept = []
        for row in rows:
            candidate = bytes_so_far + len(row.encode("utf-8")) + 1
            if (candidate + 3) // 4 <= cap:
                kept.append(row)
                bytes_so_far = candidate
        shown[name] = (rows, kept)
    used = (bytes_so_far + 3) // 4
    skipped = ", failed %d with --keep-going" % stats["failed"] if stats.get("failed") else ""
    header = [
        "# impact: %d changed files (%d mapped), %d names walked, %d dependent files (%d shown), %d guards (%d shown)" % (
            stats.get("changed_files", 0), stats.get("mapped", 0), stats.get("names_walked", 0),
            stats.get("dependents", 0), len(shown["dependents"][1]), stats.get("guards", 0), len(shown["guards"][1])),
        _source_line(stats),
        "# not mapped: untracked %d, excluded %d, not in file set %d%s" % (
            stats.get("untracked", 0), stats.get("excluded", 0), stats.get("not_in_set", 0), skipped),
        "# names: %d walked, %d not walked (defined in more than 5 files)" % (
            stats.get("names_walked", 0), stats.get("names_not_walked", 0)),
        "# budget: %d/%d tokens (estimated: ceil(bytes/4))" % (used, budget),
        "# relevance, not coverage: references are matched by name and same-named definitions are conflated (* marks a name with 2-5 defining files; it is walked); only files in the file set are read; callers inside the changed files are not listed. Confirm with lasp query; exhaustive callers need a call-graph report.",
    ]
    out = list(header)
    for name, _rows, _cum in sections:
        rows, kept = shown[name]
        out.append(name)
        out.extend(kept if rows else ["  (none)"])
    return out
