#!/usr/bin/env python3
"""Facts of a change for tools/commit_msg.py: pure functions, no model, no git, no lasp run.
The commit type and scope come from rules here; the model only writes the text after the prefix.
Git and lasp calls live in commit_msg.py and are passed in as data or as functions, so the tests stub them.
Not part of LASP. Unit tests: tools/commit_msg_test.py.
"""
import re
from collections import OrderedDict

TYPES = ("feat", "fix", "refactor", "docs", "test", "chore", "perf")
CONVENTIONAL_RE = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)\s]*)\))?!?:\s+(?P<text>.*)$")
PREFIX_WINDOW = 5
DOC_EXTS = (".md", ".rst", ".txt", ".adoc")
GENERIC_ROOTS = ("src", "lib", "pkg", "app", "source", "internal", "cmd")
CHANGELOG = "CHANGELOG.md"
SECTION_TYPES = OrderedDict([("added", "feat"), ("fixed", "fix"), ("security", "fix"),
                             ("changed", "refactor"), ("removed", "refactor"), ("deprecated", "refactor")])
IMPORT_RES = (
    re.compile(r"@import\(\s*\"([^\"]+)\"\s*\)"),
    re.compile(r"^\s*from\s+([\w.]+)\s+import\b"),
    re.compile(r"^\s*import\s+([\w.]+)"),
    re.compile(r"^\s*#\s*include\s*[<\"]([^>\"]+)[>\"]"),
    re.compile(r"^\s*use\s+([\w:]+)"),
    re.compile(r"\brequire\(\s*['\"]([^'\"]+)['\"]\s*\)"),
)
CALL_RE = re.compile(r"\b([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)\(")
CALL_STOPWORDS = frozenset(("if", "for", "while", "switch", "return", "fn", "def", "test", "catch", "and", "or",
                            "not", "in", "is", "print", "len", "range", "str", "int"))
TEST_DECL_RE = re.compile(r"^\s*test\s+(\"[^\"]+\")")
NON_DEFINITION_TYPES = ("call", "import")
MAX_LISTED = 8
MAX_FILES = 12
PATH_RE = re.compile(r"[\w.\-]+(?:/[\w.\-]+)+|\b[\w\-]+\.(?:zig|py|sh|md|toml|json|feature|txt|yml|yaml|c|h|rs|go|js|ts)\b")
IDENT_RES = (
    re.compile(r"`([^`\n]+)`"),
    re.compile(r"\b[A-Za-z0-9]+(?:_[A-Za-z0-9]+)+\b"),
    re.compile(r"\b[a-z][a-z0-9]*[A-Z][A-Za-z0-9]*\b"),
    re.compile(r"\b[A-Za-z_]\w{2,}(?:\.[A-Za-z_]\w{2,})+\b"),
)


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


def file_kind(path, is_test):
    if path.lower().endswith(DOC_EXTS) or path.startswith("docs/"):
        return "docs"
    return "test" if is_test(path) else "code"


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


def import_names(line):
    for rx in IMPORT_RES:
        m = rx.search(line)
        if m:
            return m.group(1)
    return None


def diff_imports(diff):
    """(added, removed) import targets seen on + and - lines of a unified diff, in first-seen order. A target
    on both sides (an import moved between files) is in neither list."""
    added, removed = [], []
    for ln in diff.splitlines():
        if ln.startswith(("+++", "---")) or ln[:1] not in ("+", "-"):
            continue
        name = import_names(ln[1:])
        if name:
            bucket = added if ln[0] == "+" else removed
            if name not in bucket:
                bucket.append(name)
    both = set(added) & set(removed)
    return [n for n in added if n not in both], [n for n in removed if n not in both]


def call_delta(diff, top=5):
    """Callee names (`name(` or `a.b(`) that occur more often on added lines than on removed lines of a unified
    diff, most added first: what the change started to use."""
    delta = {}
    for ln in diff.splitlines():
        if ln.startswith(("+++", "---")) or ln[:1] not in ("+", "-"):
            continue
        sign = 1 if ln[0] == "+" else -1
        for m in CALL_RE.finditer(ln[1:]):
            name = m.group(1)
            if name not in CALL_STOPWORDS:
                delta[name] = delta.get(name, 0) + sign
    ranked = sorted(((-d, n) for n, d in delta.items() if d > 0))
    return [n for _, n in ranked[:top]]


def definitions(src, events):
    """{name: text} of the definitions lasp found in src. The text runs from the definition's start to the
    start of the next definition, so a changed body changes the text. Import declarations are not definitions."""
    data = src.encode("utf-8", "replace")
    found = sorted(((e["start"], e["name"]) for e in events
                    if isinstance(e.get("name"), str) and e.get("type") not in NON_DEFINITION_TYPES
                    and isinstance(e.get("start"), int)), key=lambda p: p[0])
    out = OrderedDict()
    for i, (start, name) in enumerate(found):
        end = found[i + 1][0] if i + 1 < len(found) else len(data)
        text = data[start:end].decode("utf-8", "replace")
        if import_names(text.split("\n", 1)[0]):
            continue
        out[name] = out.get(name, "") + text
    return out


def test_names(src):
    return [m.group(1) for m in (TEST_DECL_RE.match(ln) for ln in src.splitlines()) if m]


def _norm(text):
    return " ".join(text.split())


def name_changes(old_src, new_src, parse):
    """{'added','removed','modified','tests_added','tests_removed'} lists of names between two versions of one file.
    parse(src) -> lasp events, or None when no grammar covers the file (then no names are reported)."""
    out = {"added": [], "removed": [], "modified": [], "tests_added": [], "tests_removed": []}
    old_events = parse(old_src) if old_src else []
    new_events = parse(new_src) if new_src else []
    if old_events is None or new_events is None:
        return out
    old = definitions(old_src or "", old_events)
    new = definitions(new_src or "", new_events)
    out["added"] = [n for n in new if n not in old]
    out["removed"] = [n for n in old if n not in new]
    out["modified"] = [n for n in new if n in old and _norm(new[n]) != _norm(old[n])]
    old_t, new_t = test_names(old_src or ""), test_names(new_src or "")
    out["tests_added"] = [t for t in new_t if t not in old_t]
    out["tests_removed"] = [t for t in old_t if t not in new_t]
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


def build_facts(files, imports, entries, calls=()):
    """files: [{status, path, old_path, added, removed, kind, names}]; imports: (added, removed); entries: CHANGELOG
    entries the diff adds; calls: callee names the change started to use (`call_delta`)."""
    typ, rule = derive_type(files, entries)
    return {"files": files, "imports": {"added": imports[0], "removed": imports[1]}, "entries": entries,
            "calls": list(calls),
            "type": typ, "rule": rule, "scope": derive_scope(files),
            "added": sum(f["added"] for f in files), "removed": sum(f["removed"] for f in files)}


def all_names(facts):
    """Every changed definition and test name of the change."""
    out = []
    for f in facts["files"]:
        for k in ("added", "removed", "modified", "tests_added", "tests_removed"):
            for n in f["names"][k]:
                if n not in out:
                    out.append(n)
    return out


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
                               ("tests removed", "tests_removed"), ("tests added", "tests_added")):
                if n[key]:
                    lines.append("  %s: %s" % (label, _listed(n[key])))
    lines.append("Imports added: %s" % _listed(facts["imports"]["added"]))
    lines.append("Imports removed: %s" % _listed(facts["imports"]["removed"]))
    lines.append("Now called more often (added lines minus removed lines): %s" % _listed(facts["calls"]))
    if facts["entries"]:
        lines.append("CHANGELOG entries added:")
        lines += ["  [%s] %s" % (s or "?", clip(t, 400)) for s, t in facts["entries"][:4]]
    else:
        lines.append("CHANGELOG entries added: none")
    return "\n".join(lines)


def _hunks(diff):
    """[(path, header lines, [hunk text])] from a unified diff."""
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


def _hunk_rank(text, names):
    """0 for a hunk whose changed lines are all imports; else 1 plus the changed names it mentions (at most 5)."""
    changed = [ln[1:] for ln in text.splitlines()[1:] if ln[:1] in ("+", "-")]
    if changed and all(import_names(c) or not c.strip() for c in changed):
        return 0
    return 1 + min(5, sum(1 for n in names if n.strip('"') in text))


def diff_excerpt(diff, names, budget):
    """A diff excerpt within budget bytes. No diff headers; a '== path' line per file. Every file gets an equal
    share first, hunks that mention changed names come before other hunks and import-only hunks come last."""
    files = _hunks(diff)
    if not files or budget <= 0:
        return ""
    share = max(budget // len(files), 300)
    # A hunk larger than one file's share is clipped, so no single hunk can exceed the budget.
    files = [(p, [clip(h, min(share, budget)) for h in hs]) for p, hs in files]
    ranked = []
    for fi, (_, hunks) in enumerate(files):
        for hi, h in enumerate(hunks):
            ranked.append((-_hunk_rank(h, names), fi, hi))
    ranked.sort()
    chosen = set()
    used = 0
    per_file = {}
    for _, fi, hi in ranked:
        size = len(files[fi][1][hi].encode("utf-8")) + 1
        if per_file.get(fi, 0) + size > share and per_file.get(fi, 0) > 0:
            continue
        if used + size > budget and used > 0:
            continue
        chosen.add((fi, hi))
        per_file[fi] = per_file.get(fi, 0) + size
        used += size
    for _, fi, hi in ranked:
        if (fi, hi) in chosen:
            continue
        size = len(files[fi][1][hi].encode("utf-8")) + 1
        if used + size <= budget:
            chosen.add((fi, hi))
            used += size
    out = []
    for fi, (path, hunks) in enumerate(files):
        picked = [h for hi, h in enumerate(hunks) if (fi, hi) in chosen]
        if not picked:
            continue
        out.append("== " + path)
        out += picked
    text = "\n".join(out)
    if not text and ranked:
        _, fi, hi = ranked[0]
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
    """A subject text from the facts alone (no model): the first CHANGELOG entry, else the changed names."""
    if facts["entries"]:
        return first_clause(facts["entries"][0][1], limit)
    names = all_names(facts)

    def gather(key):
        out = []
        for f in facts["files"]:
            out += [n for n in f["names"][key] if n not in out]
        return out
    added, removed, modified = gather("added"), gather("removed"), gather("modified")
    uses = (facts["calls"] + facts["imports"]["added"])[:1]

    def fit(template, items, tail=()):
        """The template with as many of the items (at most 3) as fit the limit, at least one."""
        for k in (3, 2, 1):
            text = template % (", ".join(i.strip('"') for i in items[:k]), *tail)
            if len(text) <= limit:
                return text
        return text
    if removed and not added:
        text = fit("Replace %s with %s", removed, uses) if uses else fit("Remove %s", removed)
    elif added and not removed:
        text = fit("Add %s", added)
    elif modified or names:
        text = fit("Update %s", modified or names)
    else:
        stems = [f["path"].rsplit("/", 1)[-1].rsplit(".", 1)[0] for f in facts["files"]]
        text = fit("Update %s", stems or ["files"])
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
