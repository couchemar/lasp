#!/usr/bin/env python3
"""Facts of a change for tools/commit_msg.py: pure functions, no model, no git, no lasp run.
The structure of the change (files, status, names added, removed and modified, test names, spans of the names in
the files) comes from `repomap impact` (repomap_impact.Detail), passed in as data; nothing here extracts names.
The commit type and scope come from rules here; the model only writes the text after the prefix.
Git and impact calls live in commit_msg.py, so the tests stub them.
Not part of LASP. Unit tests: tools/commit_msg_test.py.
"""
import bisect
import re
from collections import OrderedDict

import repomap_impact as imp

TYPES = ("feat", "fix", "refactor", "docs", "test", "chore", "perf")
CONVENTIONAL_RE = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)\s]*)\))?!?:\s+(?P<text>.*)$")
PREFIX_WINDOW = 5
DOC_EXTS = (".md", ".rst", ".txt", ".adoc")
GENERIC_ROOTS = ("src", "lib", "pkg", "app", "source", "internal", "cmd")
CHANGELOG = "CHANGELOG.md"
SECTION_TYPES = OrderedDict([("added", "feat"), ("fixed", "fix"), ("security", "fix"),
                             ("changed", "refactor"), ("removed", "refactor"), ("deprecated", "refactor")])
NAME_KEYS = ("added", "removed", "modified", "tests_added", "tests_removed", "tests_modified")
MAX_LISTED = 8
MAX_FILES = 12
MAX_HUNK_NAMES = 5
REMOVAL_BYTES = 400
PATH_RE = re.compile(r"[\w.\-]+(?:/[\w.\-]+)+|\b[\w\-]+\.(?:zig|py|sh|md|toml|json|feature|txt|yml|yaml|c|h|rs|go|js|ts)\b")
IDENT_RES = (
    re.compile(r"`([^`\n]+)`"),
    re.compile(r"\b[A-Za-z0-9]+(?:_[A-Za-z0-9]+)+\b"),
    re.compile(r"\b[a-z][a-z0-9]*[A-Z][A-Za-z0-9]*\b"),
    re.compile(r"\b[A-Za-z_]\w{2,}(?:\.[A-Za-z_]\w{2,})+\b"),
)
CONNECTORS = frozenset(("and", "or", "&", "the", "a", "an"))
RELATIONS = frozenset(("with", "to", "from", "in", "into", "for", "of", "by", "on", "at", "as", "via", "using",
                       "instead", "over", "than"))


def clip(text, max_bytes):
    """Cut text to max_bytes at a line boundary; mark the cut."""
    raw = text.encode("utf-8")
    if len(raw) <= max_bytes:
        return text
    cut = raw[:max_bytes].decode("utf-8", "ignore")
    nl = cut.rfind("\n")
    if nl > 0:
        cut = cut[:nl]
    return cut + "\n[truncated]"


def subject_of(message):
    lines = message.strip().splitlines()
    return lines[0].strip() if lines else ""


def split_subject(subject):
    """(type, scope, text) of a conventional subject with a known type, else (None, None, subject)."""
    m = CONVENTIONAL_RE.match(subject)
    if m and m.group("type") in TYPES:
        return m.group("type"), m.group("scope") or None, m.group("text")
    return None, None, subject


def history_style(messages, window=PREFIX_WINDOW):
    """(prefixed, scoped) from recent commit messages, newest first.
    Prefixed: one of the newest `window` subjects has a known 'type: ' prefix. Scoped: at least half of the
    prefixed subjects in all given messages carry a scope."""
    subjects = [subject_of(m) for m in messages]
    parts = [split_subject(s) for s in subjects]
    prefixed = any(p[0] for p in parts[:window])
    conv = [p for p in parts if p[0]]
    scoped = bool(conv) and 2 * sum(1 for p in conv if p[1]) >= len(conv)
    return prefixed, scoped


def file_kind(path, impact_kind):
    """docs, test or code. `impact_kind` is the kind impact gave the file (prod, test, unmapped, or None)."""
    if path.lower().endswith(DOC_EXTS) or path.startswith("docs/"):
        return "docs"
    return "test" if impact_kind == "test" else "code"


def parse_name_status(text):
    """[(status letter, path, old path or None)] from `git diff --name-status`."""
    out = []
    for ln in text.splitlines():
        cols = ln.split("\t")
        if len(cols) < 2 or not cols[0]:
            continue
        if cols[0][0] in "RC" and len(cols) >= 3:
            out.append((cols[0][0], cols[2], cols[1]))
        else:
            out.append((cols[0][0], cols[1], None))
    return out


def parse_numstat(text):
    """{path: (added, removed)} from `git diff --numstat` (binary files count 0)."""
    out = {}
    for ln in text.splitlines():
        cols = ln.split("\t")
        if len(cols) < 3:
            continue
        a = int(cols[0]) if cols[0].isdigit() else 0
        r = int(cols[1]) if cols[1].isdigit() else 0
        path = cols[2]
        if " => " in path:
            path = re.sub(r"\{[^{}]* => ([^{}]*)\}", r"\1", path).replace("//", "/")
            if " => " in path:
                path = path.split(" => ")[-1]
        out[path] = (a, r)
    return out


def unreleased_entries(text):
    """[(section, entry)] of the [Unreleased] block of a Keep-a-Changelog file; continuation lines are joined."""
    entries = []
    inside = False
    section = ""
    cur = None
    for line in text.splitlines():
        if line.startswith("## "):
            inside = line[3:].strip().lower().startswith("[unreleased]")
            section, cur = "", None
        elif not inside:
            continue
        elif line.startswith("### "):
            section, cur = line[4:].strip(), None
        elif line.startswith("- "):
            cur = [section, line[2:].strip()]
            entries.append(cur)
        elif cur is not None and line.startswith(" ") and line.strip():
            cur[1] += " " + line.strip()
        elif not line.strip():
            cur = None
    return [(s, t) for s, t in entries]


def added_entries(old_text, new_text):
    """Entries of [Unreleased] in new_text whose text is not in old_text."""
    old = set(t for _, t in unreleased_entries(old_text))
    return [(s, t) for s, t in unreleased_entries(new_text) if t not in old]


def impact_names(detail):
    """The names dict of a file from its impact Detail (None: no detail, no names). Test names come from test
    files and the test regions of code files."""
    out = {k: [] for k in NAME_KEYS}
    if detail is None:
        return out
    for prefix, delta in (("", detail.names), ("tests_", detail.tests)):
        for key in ("added", "removed", "modified"):
            out[prefix + key] = list(getattr(delta, key))
    return out


def type_from_entries(entries):
    secs = set(s.lower() for s, _ in entries)
    for sec, typ in SECTION_TYPES.items():
        if sec in secs:
            return typ, "CHANGELOG [Unreleased] section %s" % sec.capitalize()
    return None


def _def_counts(files):
    added = sum(len(f["names"]["added"]) + len(f["names"]["tests_added"]) for f in files)
    removed = sum(len(f["names"]["removed"]) + len(f["names"]["tests_removed"]) for f in files)
    return added, removed


def derive_type(files, entries):
    """(type, rule) for a change. Rules, in order:
    1. every changed file is documentation -> docs
    2. the diff adds a CHANGELOG [Unreleased] entry -> Added feat, Fixed/Security fix, any other section refactor
    3. only tests (and docs) changed -> refactor when definitions are removed or more lines are removed than added,
       else test
    4. otherwise (no entry: by this repo's convention nothing user-visible changed) -> feat when files are added or
       definitions are added without any removed, else refactor."""
    if files and all(f["kind"] == "docs" for f in files):
        return "docs", "only documentation files changed"
    from_entries = type_from_entries(entries)
    if from_entries:
        return from_entries
    added_defs, removed_defs = _def_counts(files)
    a = sum(f["added"] for f in files)
    r = sum(f["removed"] for f in files)
    if files and all(f["kind"] in ("test", "docs") for f in files):
        if removed_defs > 0 or r > a:
            return "refactor", "only tests changed and definitions or lines were removed"
        return "test", "only tests changed and nothing was removed"
    if removed_defs == 0 and (added_defs > 0 or any(f["status"] == "A" for f in files)):
        return "feat", "no CHANGELOG entry; files or definitions added, none removed"
    return "refactor", "no CHANGELOG entry; existing code changed"


def derive_scope(files):
    """One short word or None: 'test' when only tests changed, else the one top directory component (below a
    generic root such as src) shared by all changed code files. Never a path."""
    code = [f for f in files if f["kind"] == "code"]
    if not code:
        return "test" if files and all(f["kind"] == "test" for f in files) else None
    firsts = set()
    for f in code:
        comps = f["path"].split("/")[:-1]
        if comps and comps[0] in GENERIC_ROOTS:
            comps = comps[1:]
        firsts.add(comps[0] if comps else None)
    if len(firsts) != 1:
        return None
    word = next(iter(firsts))
    return word if word and re.fullmatch(r"[A-Za-z0-9_-]+", word) else None


def build_facts(files, entries, related=""):
    """files: [{status, path, old_path, added, removed, kind, names, spans}] (names from `impact_names`); entries:
    CHANGELOG entries the diff adds; related: the text of impact's dependents and guards."""
    typ, rule = derive_type(files, entries)
    return {"files": files, "entries": entries, "related": related,
            "type": typ, "rule": rule, "scope": derive_scope(files),
            "added": sum(f["added"] for f in files), "removed": sum(f["removed"] for f in files)}


def all_names(facts):
    """Every changed definition and test name of the change."""
    out = []
    for f in facts["files"]:
        for k in NAME_KEYS:
            for n in f["names"][k]:
                if n not in out:
                    out.append(n)
    return out


def known_names(facts):
    """What a subject may name without saying anything: the changed names and the stems of the changed files."""
    stems = [f["path"].rsplit("/", 1)[-1].rsplit(".", 1)[0] for f in facts["files"]]
    return all_names(facts) + stems


def related_block(result, limit=5):
    """Impact's dependents (code that uses the changed names) and guards (tests that mention them) as rows, at
    most `limit` of each; empty when there are none. `result` is a repomap_impact.ImpactResult."""
    lines = []
    if result.dependents:
        lines.append("Code that uses the changed names:")
        lines += [imp.dependent_row(d, result.surface.files_defining) for d in result.dependents[:limit]]
    if result.guards:
        lines.append("Tests that mention the changed names or files:")
        lines += [imp.guard_row(g) for g in result.guards[:limit]]
    return "\n".join(lines)


def ref_totals(files, top=5):
    """(gained, lost): the references impact counted on the changed lines, summed over the files, at most `top`
    each, most first (gained counts positive, lost counts negative)."""
    total = {}
    for f in files:
        for n, d in f.get("refs", ()):
            total[n] = total.get(n, 0) + d
    gained = sorted(((n, d) for n, d in total.items() if d > 0), key=lambda x: (-x[1], x[0]))[:top]
    lost = sorted(((n, d) for n, d in total.items() if d < 0), key=lambda x: (x[1], x[0]))[:top]
    return gained, lost


def _listed(items):
    if not items:
        return "none"
    shown = ", ".join(items[:MAX_LISTED])
    return shown + (" (+%d more)" % (len(items) - MAX_LISTED) if len(items) > MAX_LISTED else "")


def files_block(files):
    """One line per changed file: status, path, line counts."""
    lines = ["  %s %s (+%d -%d)" % (f["status"], f["path"], f["added"], f["removed"]) for f in files[:MAX_FILES]]
    if len(files) > MAX_FILES:
        lines.append("  ... %d more files" % (len(files) - MAX_FILES))
    return "\n".join(lines)


def render_facts(facts):
    """The facts the model gets, as text."""
    files = facts["files"]
    kinds = set(f["kind"] for f in files)
    scope = {"test": "all are tests", "docs": "all are documentation"}.get(next(iter(kinds)) if len(kinds) == 1 else "", "")
    if not scope and kinds and kinds <= set(("test", "docs")):
        scope = "all are tests or documentation"
    lines = ["Change kind: %s (%s)" % (facts["type"], facts["rule"]),
             "Changed files (%d%s), +%d -%d lines:" % (len(files), ", " + scope if scope else "",
                                                       facts["added"], facts["removed"]),
             files_block(files)]
    for f in files[:MAX_FILES]:
        n = f["names"]
        if any(n[k] for k in n):
            lines.append("%s:" % f["path"])
            for label, key in (("removed", "removed"), ("added", "added"), ("modified", "modified"),
                               ("test code removed", "tests_removed"), ("test code added", "tests_added"),
                               ("test code modified", "tests_modified")):
                if n[key]:
                    lines.append("  %s: %s" % (label, _listed(n[key])))
    gained, lost = ref_totals(files)
    if gained or lost:
        lines.append("References on the changed lines: now more %s; now fewer %s"
                     % (_listed(["%s (+%d)" % nd for nd in gained]), _listed(["%s (%d)" % nd for nd in lost])))
    if facts["entries"]:
        lines.append("CHANGELOG entries added:")
        lines += ["  [%s] %s" % (s or "?", clip(t, 400)) for s, t in facts["entries"][:4]]
    else:
        lines.append("CHANGELOG entries added: none")
    return "\n".join(lines)


def _hunks(diff):
    """[(path, [hunk text])] from a unified diff; a hunk's first line is its '@@' header."""
    files = []
    cur = None
    hunk = None
    for ln in diff.splitlines():
        if ln.startswith("diff --git "):
            m = re.match(r"diff --git a/(.*) b/(.*)$", ln)
            cur = [m.group(2) if m else ln, []]
            files.append(cur)
            hunk = None
        elif cur is None:
            continue
        elif ln.startswith("@@"):
            hunk = [ln]
            cur[1].append(hunk)
        elif hunk is not None:
            hunk.append(ln)
    return [(p, ["\n".join(h) for h in hs]) for p, hs in files]


def changed_lines(hunk):
    """(new line numbers, old line numbers) of the added and removed lines of one hunk, sorted."""
    try:
        old_at, _oc, new_at, _nc = imp.parse_hunk_header(hunk.split("\n", 1)[0])
    except imp.ImpactError:
        return [], []
    new, old = [], []
    for ln in hunk.split("\n")[1:]:
        if ln.startswith("+"):
            new.append(new_at)
            new_at += 1
        elif ln.startswith("-"):
            old.append(old_at)
            old_at += 1
        elif ln.startswith(" ") or ln == "":
            new_at += 1
            old_at += 1
    return new, old


def hunk_names(hunk, spans):
    """Names, in first-seen order, whose impact span contains a changed line of the hunk (added lines against
    spans of the new file, removed lines against spans of the old file)."""
    new, old = changed_lines(hunk)
    out = []
    for sp in spans:
        lines = new if sp.side == "new" else old
        i = bisect.bisect_left(lines, sp.start)
        if i < len(lines) and lines[i] <= sp.end and sp.name not in out:
            out.append(sp.name)
    return out


def _hunk_rank(names, adds=True):
    """0 for a hunk in no changed name (imports, file headers, prose); else a hunk that adds lines ranks above one that
    only removes lines (what the change writes says more than what it deletes, whose names the facts list), and more
    names (at most 5) rank higher within each group."""
    if not names:
        return 0
    return 1 + min(MAX_HUNK_NAMES, len(names)) + (MAX_HUNK_NAMES + 1 if adds else 0)


def _annotate(hunk, names, verbs=None):
    """The hunk with the names it touches appended to its header, grouped by what impact says happened to each name
    (`verbs`: {name: "adds" | "removes" | "edits"}, default "edits"), so the model knows what each hunk is about."""
    if not names:
        return hunk
    verbs = verbs or {}
    groups = OrderedDict()
    for n in names:
        groups.setdefault(verbs.get(n, "edits"), []).append(n)
    parts = []
    for verb, ns in groups.items():
        shown = ", ".join(ns[:MAX_HUNK_NAMES]) + (" (+%d)" % (len(ns) - MAX_HUNK_NAMES) if len(ns) > MAX_HUNK_NAMES else "")
        parts.append("%s: %s" % (verb, shown))
    head, _, rest = hunk.partition("\n")
    return "%s  [%s]%s" % (head, "; ".join(parts), "\n" + rest if rest else "")


def name_verbs(names):
    """{name: "adds" | "removes" | "edits"} from a file's names dict (`impact_names`)."""
    out = {}
    for verb, keys in (("adds", ("added", "tests_added")), ("removes", ("removed", "tests_removed")),
                       ("edits", ("modified", "tests_modified"))):
        for k in keys:
            for n in names.get(k, ()):
                out.setdefault(n, verb)
    return out


def diff_excerpt(diff, spans, budget, verbs=None):
    """A diff excerpt within budget bytes. `spans` is {path: [impact Span]}, `verbs` {path: name_verbs(...)}.
    No diff headers; a '== path' line per
    file. Every file gets an equal share first; hunks that change a name impact reported come before the others
    and carry those names on their header, hunks that add lines before hunks that only remove lines (those are cut
    to REMOVAL_BYTES), more names first, an edit before a pure addition; hunks in no changed name (imports, file
    headers) come last. Within a file the chosen hunks are printed in that order."""
    files = _hunks(diff)
    if not files or budget <= 0:
        return ""
    share = max(budget // len(files), 300)
    ranked = []
    shaped = []
    for fi, (path, hunks) in enumerate(files):
        row = []
        for hi, h in enumerate(hunks):
            names = hunk_names(h, spans.get(path, ()))
            adds = bool(changed_lines(h)[0])
            # A hunk larger than one file's share is clipped, so no single hunk can exceed the budget; a hunk that
            # only removes lines is clipped shorter, since the facts already name what it removed.
            cap = min(share, budget) if adds else min(share, budget, REMOVAL_BYTES)
            row.append(clip(_annotate(h, names, (verbs or {}).get(path)), cap))
            new, old = changed_lines(h)
            # ties: a hunk that both removes and adds lines (an edit) before a pure addition, then file order
            ranked.append((-_hunk_rank(names, adds), -(1 if new and old else 0), fi, hi))
        shaped.append((path, row))
    files = shaped
    ranked = [(fi, hi) for *_, fi, hi in sorted(ranked)]
    chosen = set()
    used = 0
    per_file = {}
    for fi, hi in ranked:
        size = len(files[fi][1][hi].encode("utf-8")) + 1
        if per_file.get(fi, 0) + size > share and per_file.get(fi, 0) > 0:
            continue
        if used + size > budget and used > 0:
            continue
        chosen.add((fi, hi))
        per_file[fi] = per_file.get(fi, 0) + size
        used += size
    for fi, hi in ranked:
        if (fi, hi) in chosen:
            continue
        size = len(files[fi][1][hi].encode("utf-8")) + 1
        if used + size <= budget:
            chosen.add((fi, hi))
            used += size
    out = []
    order = {key: k for k, key in enumerate(ranked)}
    for fi, (path, hunks) in enumerate(files):
        # within a file the hunks come in rank order, so the model reads what the change writes first
        picked = [hunks[hi] for hi in sorted(range(len(hunks)), key=lambda hi: order[(fi, hi)]) if (fi, hi) in chosen]
        if not picked:
            continue
        out.append("== " + path)
        out += picked
    text = "\n".join(out)
    if not text and ranked:
        fi, hi = ranked[0]
        return clip("== %s\n%s" % (files[fi][0], files[fi][1][hi]), budget)
    dropped = sum(len(h) for _, h in files) - len(chosen)
    return text + ("\n[%d more hunks omitted]" % dropped if dropped else "")


def unknown_identifiers(text, allowed):
    """Paths and identifier-like tokens of text that do not occur (case-insensitively) in allowed."""
    low = allowed.lower()
    seen = []
    for m in PATH_RE.finditer(text):
        p = m.group(0).rstrip(".")
        if "." in p.rsplit("/", 1)[-1]:
            seen.append(p)
    for rx in IDENT_RES:
        for m in rx.finditer(text):
            seen.append(m.group(1) if rx.groups else m.group(0))
    bad = []
    for tok in seen:
        if tok.lower() not in low and tok not in bad:
            bad.append(tok)
    return bad


def _bare(word):
    return word.strip("`'\".,;:()[]")


def identifier_like(word):
    """A token that names code or a file: single letter, `_`, `.`, `/` or a digit inside, camelCase, ALLCAPS."""
    w = _bare(word)
    if not w:
        return True
    return bool(len(w) == 1 or re.search(r"[_./\\\d]", w) or re.search(r"[a-z][A-Z]", w) or (w.isupper() and w.isalpha()))


def names_only(text, names):
    """True when the first line of text says nothing but at least two names: after the leading verb, `and`, `or`
    and articles every word is an identifier-like token or one of `names` (the changed names and file stems).
    `add JOBS, run_one` and `update subject, p, diff` are name lists; `remove partsEqual` (one name), `remove unused
    helpers` and `replace partsEqual with deepEql` (a relation: `with`, `to`, `from`, ...) are not."""
    words = [w for w in re.split(r"[\s,;]+", text.split("\n", 1)[0].strip()) if w]
    known = set(_bare(n).lower() for n in names)

    def is_name(w):
        return identifier_like(w) or _bare(w).lower() in known
    body = words[1:] if words and not is_name(words[0]) else words
    if any(_bare(w).lower() in RELATIONS for w in body):
        return False
    body = [w for w in body if _bare(w).lower() not in CONNECTORS]
    return len(body) >= 2 and all(is_name(w) for w in body)


def _norm_subject(text):
    return re.sub(r"[\W_]+", " ", split_subject(subject_of(text))[2].lower()).strip()


def copied_subject(text, pool):
    """True when the text equals, ignoring case, punctuation and type prefix, a message of `pool` (the few-shot
    outputs and the recent subjects)."""
    norm = _norm_subject(text)
    return bool(norm) and any(norm == _norm_subject(p) for p in pool)


def fit_case(text, prefixed):
    """Lowercase the first word after a prefix unless it looks like an identifier; capitalize it without one."""
    if not text:
        return text
    first = text.split(" ", 1)[0]
    if prefixed:
        if first[:1].isupper() and not any(c.isupper() for c in first[1:]) and "_" not in first:
            return first[0].lower() + text[1:]
        return text
    return text[0].upper() + text[1:] if text[0].islower() and first.isalpha() else text


def first_clause(text, limit):
    """The first sentence of text, without a leading `path`: or path:, cut at a clause boundary within limit."""
    text = re.sub(r"^`[^`]*`:\s*", "", text.strip())
    text = re.sub(r"^[\w./\-]+/[\w./\-]+:\s*", "", text)
    text = re.split(r"(?<=[.;])\s", text, maxsplit=1)[0].rstrip(".;")
    if len(text) <= limit:
        return text
    cut = text[:limit + 1]
    for sep in (", ", " (", ": ", " - ", " "):
        i = cut.rfind(sep)
        if i > limit // 3:
            return cut[:i].rstrip(",:-( ")
    return text[:limit]


def rules_draft(facts, limit):
    """A subject text from the facts alone (no model): the first CHANGELOG entry, else the first changed name and how
    many more changed (`Remove partsEqual and 3 more definitions`), with the reference the changed lines gained most
    when definitions were removed (`Replace partsEqual and 3 more definitions with deepEql`)."""
    if facts["entries"]:
        return first_clause(facts["entries"][0][1], limit)
    names = all_names(facts)

    def gather(key):
        """The names of one kind over all files, production and test code."""
        out = []
        for f in facts["files"]:
            out += [n for n in f["names"][key] + f["names"]["tests_" + key] if n not in out]
        return out
    added, removed, modified = gather("added"), gather("removed"), gather("modified")

    def fit(template, items):
        """The template with the first item and a count of the rest, so the draft is never a list of names."""
        rest = len(items) - 1
        more = " and %d more definition%s" % (rest, "" if rest == 1 else "s") if rest > 0 else ""
        return template % (items[0].strip('"') + more)
    gained = ref_totals(facts["files"], 1)[0]
    if removed and gained:
        text = fit("Replace %s", removed) + " with " + gained[0][0]
    elif removed and not added:
        text = fit("Remove %s", removed)
    elif added and not removed:
        text = fit("Add %s", added)
    elif modified or names:
        text = fit("Update %s", modified or names)
    else:
        stems = [f["path"].rsplit("/", 1)[-1].rsplit(".", 1)[0] for f in facts["files"]]
        text = "Update %s" % (stems[0] if len(stems) == 1 else "%d files" % len(stems)) if stems else "Update files"
    return first_clause(text, limit)


def example_input(files):
    """The prompt input of a few-shot example: status and path of each changed file."""
    lines = ["  %s %s" % (s, p) for s, p in files[:MAX_FILES]]
    return "Changed files:\n" + "\n".join(lines)


def embed_text(files, entries=()):
    """Text for the static embedding: changed paths (separators to spaces) plus added CHANGELOG text."""
    paths = " ".join(re.sub(r"[/_.\-]", " ", p) for _, p in files)
    return (paths + " " + " ".join(t for _, t in entries)).strip()


def nearest(target, pool, k):
    """Indices of the k pool vectors most similar to target (dot product of unit vectors), least similar first."""
    scored = []
    for i, v in enumerate(pool):
        scored.append((sum(a * b for a, b in zip(target, v)), i))
    scored.sort(key=lambda p: (-p[0], p[1]))
    return [i for _, i in scored[:k]][::-1]
