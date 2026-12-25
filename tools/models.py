#!/usr/bin/env python3
"""Model ownership: discover markers, list/audit/run model jobs."""

import datetime
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

# Ref forms (design D1).
_ALLOY_REF = re.compile(r'^tests/alloy/([A-Za-z0-9_]+)\.als(?:#([A-Za-z_][A-Za-z0-9_]*))?$')
_QUINT_REF = re.compile(r'^tests/quint/([A-Za-z0-9_]+)\.qnt(?:#([A-Za-z_][A-Za-z0-9_]*))?$')
_MARKER = re.compile(r'^@(?P<kind>alloy|quint)_model (?P<ref>\S+)$')
_MARKER_WORD = re.compile(r'^@(?:alloy|quint)_model\b')


def _strip_doc_prefix(text):
    s = text.lstrip()
    if s.startswith('//!') or s.startswith('///'):
        return s[3:].strip()
    return text.strip()


def parse_marker(line):
    """Parse one marker line. Returns dict marker, dict error, or None."""
    if line is None:
        return None
    raw = line.rstrip('\n').rstrip('\r')
    # Accept either a bare marker line or a doc-comment line.
    s = raw.strip()
    if s.startswith('//!') or s.startswith('///'):
        s = _strip_doc_prefix(raw)
    else:
        s = raw.strip()
    if not _MARKER_WORD.match(s):
        return None
    m = _MARKER.match(s)
    if not m:
        kind = 'alloy' if s.startswith('@alloy_model') else 'quint'
        return {"error": "malformed marker", "kind": kind, "ref": s}
    kind = m.group('kind')
    ref = m.group('ref')
    if kind == 'alloy':
        rm = _ALLOY_REF.match(ref)
    else:
        rm = _QUINT_REF.match(ref)
    if not rm:
        return {"error": "broken ref", "kind": kind, "ref": ref}
    return {
        "kind": kind,
        "ref": ref,
        "model": rm.group(1),
        "property": rm.group(2),
    }


def _marker_record(parsed, *, file, line, owner, detached=False):
    rec = dict(parsed)
    rec["file"] = file
    rec["line"] = line
    rec["owner"] = owner
    if detached:
        rec["detached"] = True
    return rec


def markers_of(module_docs, events, file=None, detached_docs=None):
    """Extract markers from module docs and declaration events (D3)."""
    out = []
    for doc in module_docs or []:
        line = doc.get("line")
        text = doc.get("text", "")
        # module doc may be a raw '//!' line or just content
        for raw_line in str(text).split('\n'):
            parsed = parse_marker(raw_line)
            if parsed is None:
                continue
            out.append(_marker_record(parsed, file=file, line=line, owner="file"))
    for ev in events or []:
        etype = ev.get("type")
        if etype not in ("function", "pub_function"):
            continue
        name = ev.get("name")
        doc = ev.get("doc")
        if not doc:
            continue
        # doc field lines are already stripped of '/// ' prefix by lasp.
        # The marker may appear on any line of the doc run.
        doc_lines = str(doc).split('\n')
        # The doc run ends on the line above the declaration; compute line per line.
        # ev["line"] is the declaration line; first doc line is line - len(doc_lines).
        decl_line = ev.get("line")
        start_line = decl_line - len(doc_lines) if isinstance(decl_line, int) else None
        for i, raw_line in enumerate(doc_lines):
            parsed = parse_marker(raw_line)
            if parsed is None:
                continue
            line_no = (start_line + i) if start_line is not None else decl_line
            out.append(_marker_record(parsed, file=file, line=line_no, owner=name))
    for doc in detached_docs or []:
        line = doc.get("line")
        text = doc.get("text", "")
        parsed = parse_marker(text)
        if parsed is None:
            continue
        out.append(_marker_record(parsed, file=file, line=line, owner=None, detached=True))
    return out


def inventory_alloy(events_by_file):
    """Build Alloy inventory from LASP command events (D3). Returns (models, errors)."""
    items = []
    errors = []
    if isinstance(events_by_file, dict):
        iterable = sorted(events_by_file.items())
    else:
        iterable = list(events_by_file)
    for path, events in iterable:
        name = path.rsplit('/', 1)[-1]
        if name.endswith('.als'):
            name = name[:-4]
        props = []
        unnamed = []
        has_runnable = False
        for ev in events or []:
            if ev.get("partial"):
                errors.append({"error": "partial command", "file": path, "line": ev.get("line")})
                continue
            etype = ev.get("type")
            if etype in ("check", "run") and ev.get("col", 0) != 0:
                # labeled or indented command: reported, never read silently
                unnamed.append({"file": path, "line": ev.get("line")})
                has_runnable = True
            elif etype in ("check", "run"):
                prop = ev.get("name")
                if prop:
                    props.append(prop)
                    has_runnable = True
            elif etype in ("unnamed_check", "unnamed_run"):
                unnamed.append({"file": path, "line": ev.get("line")})
                has_runnable = True
            # open/other events ignored
        items.append({
            "kind": "alloy",
            "file": path if str(path).startswith("tests/alloy/") else "tests/alloy/" + path.rsplit('/', 1)[-1],
            "model": name,
            "properties": props,
            "runnable": has_runnable,
            "unnamed": unnamed,
        })
    return items, errors


_QMOD = re.compile(r'^[A-Za-z0-9_]+\.qnt$')


def inventory_quint(events):
    """Build Quint inventory from LASP row events (D3). Returns (models, errors)."""
    by_module = {}
    order = []
    errors = []
    script = os.environ.get("QUINT_CHECK", "tools/quint_check.sh")
    for ev in events or []:
        if ev.get("partial"):
            errors.append({"error": "malformed row", "file": script, "line": ev.get("line")})
            continue
        etype = ev.get("type")
        if etype not in ("row_pass", "row_violation", "row_verify"):
            continue
        module = ev.get("module")
        invariant = ev.get("invariant")
        line = ev.get("line")
        if not module or not _QMOD.match(module) or not invariant:
            errors.append({"error": "malformed row", "file": script, "line": line})
            continue
        if module not in by_module:
            by_module[module] = {"kind": "quint", "file": "tests/quint/" + module,
                                 "model": module.replace('.qnt', ''),
                                 "properties": [], "rows": []}
            order.append(module)
        entry = by_module[module]
        if invariant not in entry["properties"]:
            entry["properties"].append(invariant)
        if etype == "row_pass":
            row = {"kind": "check", "module": module, "invariant": invariant,
                   "step": ev.get("step"), "expect": "pass"}
        elif etype == "row_violation":
            row = {"kind": "check", "module": module, "invariant": invariant,
                   "step": ev.get("step"), "expect": "violation"}
        else:
            row = {"kind": "verify", "module": module, "invariant": invariant,
                   "maxSteps": ev.get("steps")}
        entry["rows"].append(row)
    return [by_module[m] for m in order], errors


def _inventory_index(inventory):
    if isinstance(inventory, dict):
        return inventory
    idx = {}
    for m in inventory:
        idx[m["model"]] = m
    return idx


def select(markers, inventory, target, only=None):
    """Expand markers to Jobs (D5)."""
    idx = _inventory_index(inventory)
    jobs = []
    errors = []
    seen = set()
    # Group markers by model to handle subsumption.
    by_model = {}
    for m in markers or []:
        if m.get("error") or m.get("detached"):
            continue
        model = m.get("model")
        by_model.setdefault(model, []).append(m)
    for model, mlist in by_model.items():
        inv = idx.get(model)
        if inv is None:
            for m in mlist:
                errors.append({"error": "unknown model", "model": model, "ref": m.get("ref"), "file": m.get("file"), "line": m.get("line")})
            continue
        kind = inv.get("kind") or mlist[0].get("kind")
        if only and kind != only:
            continue
        props = list(inv.get("properties") or [])
        wants_all = any(m.get("property") is None for m in mlist)
        if wants_all:
            wanted = list(props)
        else:
            wanted = []
            for m in mlist:
                p = m.get("property")
                if p is None:
                    continue
                if p not in props:
                    errors.append({"error": "unknown property", "property": p, "model": model, "file": m.get("file"), "line": m.get("line")})
                elif p not in wanted:
                    wanted.append(p)
        for p in wanted:
            key = (kind, model, p)
            if key in seen:
                continue
            seen.add(key)
            jobs.append({
                "kind": kind,
                "model": model,
                "file": inv.get("file"),
                "property": p,
            })
    # errors first? keep them visible
    return errors + jobs


def audit(tree, alloy_inv, quint_inv, classes=None):
    """Compute audit report (D9)."""
    classes = dict(MODEL_CLASSES if classes is None else classes)
    all_models = list(alloy_inv) + list(quint_inv)
    markers = []
    broken = []
    detached = []
    for rec in tree:
        markers.extend(rec.get("markers", []))
        broken.extend(rec.get("broken", []))
        detached.extend(rec.get("detached", []))
    markers_by_file = {}
    for m in markers:
        ref = m.get("ref")
        if not ref:
            continue
        markers_by_file.setdefault(ref, []).append(m)
    model_lines = []
    unaccounted = []
    unowned = []
    unnamed = []
    known_files = set()
    for mod in all_models:
        mfile = mod.get("file")
        known_files.add(mfile)
        cls = classes.get(mfile)
        has_marker = mfile in markers_by_file
        if cls is None:
            cls = "marked" if has_marker else "unmarked"
        model_lines.append({"file": mfile, "class": cls, "runnable": mod.get("runnable", True), "properties": mod.get("properties", [])})
        for u in mod.get("unnamed", []) or []:
            unnamed.append({"file": u.get("file", mfile), "line": u.get("line")})
        owned_props = set()
        for mm in markers_by_file.get(mfile, []):
            p = mm.get("property")
            if p is None:
                owned_props = set(mod.get("properties", []))
                break
            owned_props.add(p)
        for p in mod.get("properties", []):
            if p not in owned_props:
                unowned.append({"file": mfile, "property": p})
    seen_files = {m.get("file") for m in all_models}
    for path in sorted(glob.glob("tests/alloy/*.als")):
        if path not in seen_files:
            unaccounted.append({"file": path})
    for path in sorted(glob.glob("tests/quint/*.qnt")):
        if path not in seen_files:
            if path not in classes:
                unaccounted.append({"file": path})
            else:
                model_lines.append({"file": path, "class": classes[path], "runnable": False, "properties": []})
                known_files.add(path)
    seen_ml = set()
    dedup_ml = []
    for ml in model_lines:
        if ml["file"] in seen_ml:
            continue
        seen_ml.add(ml["file"])
        dedup_ml.append(ml)
    model_lines = dedup_ml
    overlap = [
        ("RegionsNestOrDisjoint", "InstancesNestOrDisjoint"),
        ("StartRuleOwnOpenAtTail", "StartRuleOwnerOpenAtTail"),
        ("RecoveryClosesNearestOpen", "RecoveryClosesNearestOfItsPair"),
        ("StrayCloserPairsNothing", "PendingReturnIgnored"),
        ("UnclosedAboveRecoveryStayUnclosed", "PendingCallRunsToEnd"),
        ("MutantSinglePopNoRecovery", "MutantSinglePop"),
        ("MutantStrayCloserPops", "MutantStrayPops"),
        ("MutantStartAfterTail", "MutantStartAfterTail"),
    ]
    ok = (len(unaccounted) == 0 and len(broken) == 0 and len(detached) == 0 and len(unnamed) == 0)
    return {
        "models": model_lines,
        "unaccounted": unaccounted,
        "broken": broken,
        "detached": detached,
        "unnamed": unnamed,
        "unowned": unowned,
        "overlap": overlap,
        "ok": ok,
    }


def fingerprint(parts):
    """SHA-256 hex over (name, bytes) parts, each length-prefixed (design D8)."""
    h = hashlib.sha256()
    for name, data in parts:
        if isinstance(name, str):
            name = name.encode("utf-8")
        if isinstance(data, str):
            data = data.encode("utf-8")
        h.update(len(name).to_bytes(8, "big"))
        h.update(name)
        h.update(len(data).to_bytes(8, "big"))
        h.update(data)
    return h.hexdigest()


_HEX64 = re.compile(r'^[0-9a-f]{64}$')


def fingerprint_is_trusted(path, expected_hex):
    """True only when the recorded file is readable, well formed, exit 0 and equal."""
    try:
        with open(path) as fh:
            lines = fh.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return False
    if len(lines) != 3 or not _HEX64.match(lines[0]) or lines[2] != "0":
        return False
    return lines[0] == expected_hex


def _first_line(cmd, stream):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True)
    except OSError:
        return "%s: not found" % cmd[0]
    text = p.stdout if stream == "stdout" else p.stderr
    lines = text.splitlines()
    return lines[0] if lines else ""


def fingerprint_parts(model, commands, instances_dir, models_dir="tests/alloy"):
    """The covered inputs of one Alloy model, in the order of design D8."""
    lasp = os.environ.get("LASP_BIN", ".bin/lasp")
    grammar = os.environ.get("ALLOY_GRAMMAR", "tests/fixtures/grammars/alloy_commands.toml")
    path = os.path.join(models_dir, model + ".als")
    with open(path, "rb") as fh:
        parts = [("model", fh.read())]
    seen = set()
    todo = [path]
    opens = []
    while todo:
        cur = todo.pop()
        for ev in _run_json([lasp, "parse", cur, "-g", grammar, "--jsonl"]):
            if ev.get("type") != "open":
                continue
            target_name = ev.get("target")
            if not target_name:
                continue
            target = os.path.join(os.path.dirname(cur), target_name + ".als")
            key = os.path.normpath(target) if os.path.isfile(target) else "text:" + target_name
            if key in seen:
                continue
            seen.add(key)
            opens.append(key)
            if not key.startswith("text:"):
                todo.append(key)
    for key in sorted(opens):
        if key.startswith("text:"):
            parts.append(("open", key[5:].encode()))
        else:
            with open(key, "rb") as fh:
                parts.append(("open:" + key, fh.read()))
    parts.append(("commands", "\n".join(commands).encode()))
    for cmd in commands:
        inst = os.path.join(instances_dir, model, cmd + ".json")
        try:
            with open(inst, "rb") as fh:
                parts.append(("instance:" + cmd, fh.read()))
        except OSError:
            parts.append(("instance:" + cmd, b"MISSING"))
    solver = _first_line(["alloy6", "version"], "stdout") + "\n" + _first_line(["java", "-version"], "stderr")
    parts.append(("solver", solver.encode()))
    return parts


def _fingerprint_dir():
    return os.environ.get("MODELS_FINGERPRINT_DIR", os.path.join(".gates", "models"))


def _cmd_fingerprint(args):
    """fingerprint <model> --commands <c1,c2,...> [--instances DIR] [--record <exit>]

    Prints the digest, then `hit` or `miss` against the recorded file; with
    --record writes the file (only for exit code 0) and prints the digest."""
    model = None
    commands = None
    instances = "tests/alloy/instances"
    record = None
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("--commands", "--instances", "--record"):
            if i + 1 >= len(args):
                print("error: %s needs a value" % a, file=sys.stderr)
                return 2
            v = args[i + 1]
            if a == "--commands":
                commands = [c for c in v.split(",") if c]
            elif a == "--instances":
                instances = v
            else:
                if not v.isdigit():
                    print("error: --record needs an exit code", file=sys.stderr)
                    return 2
                record = int(v)
            i += 2
            continue
        if a.startswith("-") or model is not None:
            print("error: unknown option: %s" % a, file=sys.stderr)
            return 2
        model = a
        i += 1
    if model is None or not commands:
        print("error: fingerprint needs <model> and --commands", file=sys.stderr)
        return 2
    lasp = os.environ.get("LASP_BIN", ".bin/lasp")
    if not os.path.isfile(lasp) or not os.access(lasp, os.X_OK):
        print("error: LASP binary not found: %s" % lasp, file=sys.stderr)
        return 2
    try:
        digest = fingerprint(fingerprint_parts(model, commands, instances))
    except OSError as e:
        print("error: cannot fingerprint %s: %s" % (model, e), file=sys.stderr)
        return 2
    path = os.path.join(_fingerprint_dir(), model + ".fingerprint")
    if record is not None:
        if record == 0:
            os.makedirs(_fingerprint_dir(), exist_ok=True)
            stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            with open(path, "w") as fh:
                fh.write("%s\n%s\n%d\n" % (digest, stamp, record))
        print(digest)
        return 0
    if os.path.exists(path) and not fingerprint_is_trusted(path, digest):
        try:
            with open(path) as fh:
                first = fh.read().splitlines()
            unreadable = len(first) != 3 or not _HEX64.match(first[0])
        except (OSError, UnicodeDecodeError):
            unreadable = True
        print("%s %s" % (digest, "unreadable" if unreadable else "miss"))
        return 0
    print("%s %s" % (digest, "hit" if os.path.exists(path) else "miss"))
    return 0


# --- D4 class table ---
MODEL_CLASSES = {
    "tests/alloy/architecture.als": "global",
    "tests/quint/regions_common.qnt": "shared",
    "tests/alloy/pairing.als": "prospective",
}


def _run_json(cmd):
    import subprocess
    try:
        p = subprocess.run(cmd, capture_output=True)
    except OSError as e:
        print("error: failed to run: %s (%s)" % (" ".join(cmd), e), file=sys.stderr)
        raise SystemExit(2)
    if p.returncode != 0:
        err = p.stderr.decode("utf-8", "replace").strip()
        print("error: lasp failed (exit %d): %s%s" % (p.returncode, " ".join(cmd),
              (" :: " + err) if err else ""), file=sys.stderr)
        raise SystemExit(2)
    out = []
    for i, line in enumerate(p.stdout.decode("utf-8", "replace").splitlines(), 1):
        if not line.strip():
            continue
        try:
            out.append(json.loads(line))
        except Exception as e:
            print("error: no parseable JSON from %s (line %d): %s" % (" ".join(cmd), i, e), file=sys.stderr)
            raise SystemExit(2)
    return out


def _is_test_file(path, suffixes, names):
    base = os.path.basename(path)
    return base.endswith(tuple(suffixes)) or base in set(names)


def _load_test_block_ranges(lasp, grammar, path):
    # test blocks; if grammar missing, return empty (but D3 expects it exists)
    import subprocess
    try:
        p = subprocess.run([lasp, "parse", path, "-g", grammar, "--jsonl"], capture_output=True)
    except OSError as e:
        print("error: failed to run lasp for test blocks on %s: %s" % (path, e), file=sys.stderr)
        raise SystemExit(2)
    if p.returncode != 0:
        err = p.stderr.decode("utf-8", "replace").strip()
        print("error: lasp failed on %s: %s" % (path, err), file=sys.stderr)
        raise SystemExit(2)
    ranges = []
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        if not line.strip():
            continue
        try:
            ev = json.loads(line)
        except Exception as e:
            print("error: no parseable JSON for test blocks on %s: %s" % (path, e), file=sys.stderr)
            raise SystemExit(2)
        if "start" in ev and "body_end" in ev:
            ranges.append((ev["start"], ev["body_end"]))
    return ranges


def _in_ranges(pos, ranges):
    # ranges sorted by start
    lo, hi = 0, len(ranges)
    while lo < hi:
        mid = (lo + hi) // 2
        if ranges[mid][0] <= pos:
            lo = mid + 1
        else:
            hi = mid
    i = lo - 1
    return i >= 0 and ranges[i][1] > pos


def read_tree(lasp, files, *, zig_grammar=None, test_block_grammar=None):
    """Read markers from scanned Zig files via LASP (D3)."""
    zig_grammar = zig_grammar or os.environ.get("ZIG_GRAMMAR", "examples/grammars/zig.toml")
    test_block_grammar = test_block_grammar or os.environ.get("TEST_BLOCK_GRAMMAR", "tests/fixtures/grammars/zig_test_blocks.toml")
    suffixes = os.environ.get("TEST_FILE_SUFFIXES", "").split()
    names = os.environ.get("TEST_FILE_NAMES", "").split()
    out = []
    for path in files:
        if _is_test_file(path, suffixes, names):
            continue
        with open(path, "rb") as fh:
            src = fh.read()
        ranges = _load_test_block_ranges(lasp, test_block_grammar, path)
        mod_tokens = _run_json([lasp, "parse", path, "-g", zig_grammar, "--tokens", "--jsonl", "--node", "module_doc"])
        events = _run_json([lasp, "parse", path, "-g", zig_grammar, "--jsonl"])
        # build module doc lines
        mod_lines = []
        for t in mod_tokens:
            if _in_ranges(t.get("start", -1), ranges):
                continue
            s = t.get("start")
            e = t.get("end")
            if not isinstance(s, int) or not isinstance(e, int):
                print("error: malformed module_doc token in %s" % path, file=sys.stderr)
                raise SystemExit(2)
            text = src[s:e].decode("utf-8", "replace").rstrip("\r")
            mod_lines.append({"line": t.get("line"), "text": text})
        # filter events in test blocks
        filtered = [ev for ev in events if not _in_ranges(ev.get("start", -1), ranges)]
        markers = markers_of(mod_lines, filtered, file=path, detached_docs=[])
        # collect declarations
        decls = []
        for ev in filtered:
            if ev.get("type") in ("function", "pub_function"):
                decls.append({"name": ev.get("name"), "line": ev.get("line"), "kind": ev.get("type")})
        # broken refs and detached
        broken = [m for m in markers if m.get("error")]
        detached = [m for m in markers if m.get("detached")]
        good = [m for m in markers if not m.get("error") and not m.get("detached")]
        out.append({"file": path, "markers": good, "broken": broken, "detached": detached, "decls": decls})
    return out


def job_command(job):
    """argv of one Job (design D6); never built from a shell string."""
    if job["kind"] == "alloy":
        return ["tools/alloy_check.sh", "--command", job["property"], job["file"]]
    return ["tools/quint_check.sh", "--only", "%s.qnt#%s" % (job["model"], job["property"])]


def _default_runner(cmd):
    return subprocess.run(cmd, shell=False).returncode


def _say(text):
    print(text, flush=True)


def run_jobs(jobs, runner=None, dry_run=False, out=_say):
    """Run each Job through its existing checker; return [(argv, exit code)].

    A dry run prints the commands and starts nothing (exit code None)."""
    runner = runner or _default_runner
    results = []
    for job in jobs:
        cmd = job_command(job)
        if dry_run:
            out(" ".join(cmd))
            results.append((cmd, None))
            continue
        out("run: " + " ".join(cmd))
        results.append((cmd, runner(cmd)))
    return results


def _scan_files():
    scan_glob = os.environ.get("SCAN_GLOB", "src/**/*.zig")
    files = sorted(glob.glob(scan_glob, recursive=True))
    suffixes = os.environ.get("TEST_FILE_SUFFIXES", "").split()
    names = os.environ.get("TEST_FILE_NAMES", "").split()
    return [f for f in files if not _is_test_file(f, suffixes, names)]


def _lasp_bin():
    return os.environ.get("LASP_BIN", ".bin/lasp")


def _load_alloy_inventory(lasp=None):
    lasp = lasp or _lasp_bin()
    grammar = os.environ.get("ALLOY_GRAMMAR", "tests/fixtures/grammars/alloy_commands.toml")
    events_by_file = {}
    for path in sorted(glob.glob("tests/alloy/*.als")):
        events_by_file[path] = _run_json([lasp, "parse", path, "-g", grammar, "--jsonl"])
    inv, errors = inventory_alloy(events_by_file)
    for e in errors:
        print("error: malformed command %s:%s" % (e.get("file"), e.get("line")), file=sys.stderr)
    if errors:
        raise SystemExit(2)
    return inv


def _load_quint_inventory(lasp=None):
    lasp = lasp or _lasp_bin()
    grammar = os.environ.get("QUINT_ROWS_GRAMMAR", "tests/fixtures/grammars/quint_rows.toml")
    script = os.environ.get("QUINT_CHECK", "tools/quint_check.sh")
    events = _run_json([lasp, "parse", script, "-g", grammar, "--jsonl"])
    row_events = [e for e in events if e.get("type") in ("row_pass", "row_violation", "row_verify") or e.get("partial")]
    if not row_events:
        print("error: no Quint rows in %s" % script, file=sys.stderr)
        raise SystemExit(2)
    inv, errors = inventory_quint(events)
    for e in errors:
        print("error: malformed row %s:%s" % (e.get("file", script), e.get("line")), file=sys.stderr)
    if errors:
        raise SystemExit(2)
    return inv


def _print_audit(report):
    print("models")
    for m in report["models"]:
        print("  %s\t%s" % (m["class"], m["file"]))
    print("unaccounted")
    for m in report["unaccounted"]:
        print("  %s" % m["file"])
    print("broken")
    for m in report["broken"]:
        reason = m.get("error", "broken")
        print("  %s:%s\t%s\t%s" % (m.get("file"), m.get("line"), m.get("ref"), reason))
    print("detached")
    for m in report["detached"]:
        print("  %s:%s" % (m.get("file"), m.get("line")))
    print("unnamed")
    for m in report.get("unnamed", []):
        print("  %s:%s" % (m.get("file"), m.get("line")))
    print("unowned")
    for m in report["unowned"]:
        print("  %s\t%s" % (m["file"], m["property"]))
    print("overlap")
    for a, b in report["overlap"]:
        print("  %s\t%s" % (a, b))


def _filter_markers_for_target(tree, target):
    path = target
    name = None
    line = None
    if "::" in target:
        left, name = target.rsplit("::", 1)
        if ":" in left:
            pth, line_s = left.rsplit(":", 1)
            if line_s.isdigit():
                path, line = pth, int(line_s)
            else:
                path = left
        else:
            path = left
    rec = None
    for r in tree:
        if r["file"] == path:
            rec = r
            break
    if rec is None:
        return None, None, ("error: not a scanned file: %s" % path)
    file_markers = [m for m in rec["markers"] if m.get("owner") == "file"]
    if name is None:
        return rec["markers"], [], None
    decls = [d for d in rec["decls"] if d.get("name") == name]
    if line is not None:
        decls = [d for d in decls if d.get("line") == line]
    if not decls:
        return None, None, ("error: no declaration %s in %s" % (name, path))
    if len(decls) > 1:
        msg = ["error: %s defined more than once in %s" % (name, path)]
        for d in decls:
            msg.append("  %s:%s %s" % (path, d.get("line"), name))
        return None, None, "\n".join(msg)
    decl_markers = [m for m in rec["markers"] if m.get("owner") == name]
    return decl_markers, file_markers, None


def _cmd_list(args, lasp):
    if not args:
        print("error: list needs --all or <target>", file=sys.stderr)
        return 2
    if args[0] == "--all":
        files = _scan_files()
        tree = read_tree(lasp, files)
        for rec in tree:
            file_markers = [m for m in rec["markers"] if m.get("owner") == "file"]
            decl_markers = [m for m in rec["markers"] if m.get("owner") != "file"]
            if not file_markers and not decl_markers:
                continue
            print("%s" % rec["file"])
            for m in file_markers:
                prop = m.get("property") or "*"
                print("  file\t%s\t%s\tline %s" % (m.get("ref"), prop, m.get("line")))
            by_owner = {}
            order = []
            for m in decl_markers:
                o = m.get("owner")
                if o not in by_owner:
                    by_owner[o] = []
                    order.append(o)
                by_owner[o].append(m)
            for o in order:
                for m in by_owner[o]:
                    prop = m.get("property") or "*"
                    print("  %s\t%s\t%s\tline %s" % (o, m.get("ref"), prop, m.get("line")))
        return 0
    target = args[0]
    path = target
    if "::" in target:
        left, _name = target.rsplit("::", 1)
        path = left.rsplit(":", 1)[0] if ":" in left and left.rsplit(":", 1)[1].isdigit() else left
    files = _scan_files()
    if path not in files:
        print("error: not a scanned file: %s" % path, file=sys.stderr)
        return 2
    tree = read_tree(lasp, [path])
    markers, ctx, err = _filter_markers_for_target(tree, target)
    if err:
        print(err, file=sys.stderr)
        return 2
    if not markers and not ctx:
        print("%s: (no markers)" % path)
        return 0
    if "::" not in target:
        if not markers:
            print("%s: (no markers)" % path)
            return 0
        print("%s" % path)
        for m in markers:
            prop = m.get("property") or "*"
            owner = m.get("owner") or "file"
            label = "file" if owner == "file" else owner
            print("  %s\t%s\t%s\tline %s" % (label, m.get("ref"), prop, m.get("line")))
        return 0
    print("%s" % path)
    for m in markers:
        prop = m.get("property") or "*"
        print("  %s\t%s\t%s\tline %s" % (m.get("owner"), m.get("ref"), prop, m.get("line")))
    for m in ctx:
        prop = m.get("property") or "*"
        print("  file\t%s\t%s\tline %s" % (m.get("ref"), prop, m.get("line")))
    return 0


def _cmd_audit(args, lasp):
    files = _scan_files()
    tree = read_tree(lasp, files)
    alloy_inv = _load_alloy_inventory(lasp)
    quint_inv = _load_quint_inventory(lasp)
    report = audit(tree, alloy_inv, quint_inv)
    _print_audit(report)
    return 0 if report["ok"] else 1


def _cmd_run(args, lasp):
    only = None
    dry_run = False
    run_all = False
    target = None
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--all":
            run_all = True
        elif a == "--dry-run":
            dry_run = True
        elif a == "--only":
            if i + 1 >= len(args) or args[i + 1] not in ("alloy", "quint"):
                print("error: --only needs alloy or quint", file=sys.stderr)
                return 2
            only = args[i + 1]
            i += 1
        elif a.startswith("-"):
            print("error: unknown option: %s" % a, file=sys.stderr)
            return 2
        elif target is None:
            target = a
        else:
            print("error: unexpected argument: %s" % a, file=sys.stderr)
            return 2
        i += 1
    if run_all == (target is not None):
        print("error: run needs --all or one <target>", file=sys.stderr)
        return 2
    alloy_inv = _load_alloy_inventory(lasp)
    quint_inv = _load_quint_inventory(lasp)
    inventory = [m for m in alloy_inv if m.get("runnable")] + quint_inv
    if run_all:
        unnamed = []
        for m in alloy_inv:
            for u in m.get("unnamed", []) or []:
                unnamed.append(u)
        if unnamed:
            for u in unnamed:
                print("error: unnamed or misplaced command %s:%s" % (u.get("file"), u.get("line")), file=sys.stderr)
            return 2
        jobs = [{"kind": m["kind"], "model": m["model"], "file": m["file"], "property": p}
                for m in inventory if only in (None, m["kind"]) for p in m["properties"]]
        header = "full run: %d alloy jobs, %d quint jobs" % (
            sum(1 for j in jobs if j["kind"] == "alloy"), sum(1 for j in jobs if j["kind"] == "quint"))
    else:
        path = target
        name = None
        if "::" in target:
            left, name = target.rsplit("::", 1)
            path = left.rsplit(":", 1)[0] if ":" in left and left.rsplit(":", 1)[1].isdigit() else left
        if path not in _scan_files():
            print("error: not a scanned file: %s" % path, file=sys.stderr)
            return 2
        tree = read_tree(lasp, [path])
        markers, ctx, err = _filter_markers_for_target(tree, target)
        if err:
            print(err, file=sys.stderr)
            return 2
        for b in tree[0]["broken"]:
            if name is None or b.get("owner") in (name, "file"):
                print("error: broken marker %s:%s: %s" % (b.get("file"), b.get("line"), b.get("error")), file=sys.stderr)
                return 2
        picked = select(markers, inventory, target, only)
        bad = [e for e in picked if "error" in e]
        for e in bad:
            if e["error"] == "unknown property":
                print("error: no command %s in %s" % (e["property"], e["model"]), file=sys.stderr)
            else:
                print("error: %s %s (%s:%s)" % (e["error"], e["model"], e.get("file"), e.get("line")), file=sys.stderr)
        if bad:
            return 2
        jobs = picked
        header = "partial run: %d jobs from %s" % (len(jobs), target)
    if not jobs:
        print("nothing selected")
        return 0
    _say(header)
    if not dry_run:
        for kind, tool in (("alloy", "alloy6"), ("quint", "quint")):
            if any(j["kind"] == kind for j in jobs) and shutil.which(tool) is None:
                print("error: %s not found" % tool, file=sys.stderr)
                return 2
    results = run_jobs(jobs, dry_run=dry_run)
    return 1 if any(rc for _cmd, rc in results if rc is not None) else 0


def main(argv):
    lasp = os.environ.get("LASP_BIN", ".bin/lasp")
    args = list(argv)
    if not args:
        print("error: missing subcommand", file=sys.stderr)
        return 2
    cmd = args.pop(0)
    if cmd == "list":
        return _cmd_list(args, lasp)
    if cmd == "audit":
        return _cmd_audit(args, lasp)
    if cmd == "run":
        return _cmd_run(args, lasp)
    if cmd == "fingerprint":
        return _cmd_fingerprint(args)
    print("error: unknown subcommand: %s" % cmd, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
