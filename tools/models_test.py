#!/usr/bin/env python3
"""Fixture tests for tools/models.py (no solver, no build required)."""
import os
import subprocess
import sys
import tempfile

import models

# Fixture JSON from the marker spike (task 0.2 / design D3).
SPIKE_MODULE_DOCS = [
    {"line": 1, "text": '//! @alloy_model tests/alloy/balanced.als'},
]
SPIKE_EVENTS = [
    {
        "type": "function",
        "start": 116, "end": 132, "line": 5, "confidence": 1.00,
        "col": 0, "name": "buildPairSet",
        "doc": '@alloy_model tests/alloy/balanced.als\nBuilds the pair set.',
        "body_end": 141,
    },
    {
        "type": "pub_function",
        "start": 234, "end": 250, "line": 9, "confidence": 1.00,
        "col": 0, "name": "classify",
        "doc": '@quint_model tests/quint/classify.qnt\n@quint_model tests/quint/relations.qnt',
        "body_end": 259,
    },
    {
        "type": "const",
        "start": 261, "end": 271, "line": 11, "confidence": 1.00,
        "col": 0, "name": "fake",
        "decl_end": 319,
    },
]


def ok(name, cond, msg=""):
    if cond:
        return True
    print("FAIL  %s%s" % (name, (": " + msg) if msg else ""))
    return False


def main():
    passed = 0
    failed = 0

    def T(name, cond, msg=""):
        nonlocal passed, failed
        if ok(name, cond, msg):
            passed += 1
        else:
            failed += 1

    # --- parse_marker ---
    m = models.parse_marker('@alloy_model tests/alloy/balanced.als')
    T("parse_marker alloy whole model",
      m and not m.get("error") and m.get("kind") == "alloy"
      and m.get("model") == "balanced" and m.get("property") is None
      and m.get("ref") == "tests/alloy/balanced.als",
      repr(m))

    m = models.parse_marker('@alloy_model tests/alloy/balanced.als#RegionsNestOrDisjoint')
    T("parse_marker alloy property",
      m and not m.get("error") and m.get("model") == "balanced"
      and m.get("property") == "RegionsNestOrDisjoint",
      repr(m))

    m = models.parse_marker('@quint_model tests/quint/classify.qnt')
    T("parse_marker quint whole model",
      m and not m.get("error") and m.get("kind") == "quint"
      and m.get("model") == "classify" and m.get("property") is None,
      repr(m))

    m = models.parse_marker('@alloy_model src/regions/outcome.zig')
    T("parse_marker broken ref",
      m and m.get("error") == "broken ref",
      repr(m))

    m = models.parse_marker('@alloy_model("tests/alloy/balanced.als")')
    T("parse_marker quoted form is malformed marker",
      m and m.get("error") == "malformed marker",
      repr(m))

    m = models.parse_marker('@alloy_model tests/alloy/balanced.als trailing')
    T("parse_marker trailing text is malformed marker",
      m and m.get("error") == "malformed marker",
      repr(m))

    m = models.parse_marker('@alloy_model  tests/alloy/balanced.als')
    T("parse_marker two spaces is malformed marker",
      m and m.get("error") == "malformed marker",
      repr(m))

    m = models.parse_marker('@alloy_model	tests/alloy/balanced.als')
    T("parse_marker tab is malformed marker",
      m and m.get("error") == "malformed marker",
      repr(m))

    m = models.parse_marker('see @alloy_model tests/alloy/balanced.als for details')
    T("parse_marker mid-sentence not a marker",
      m is None,
      repr(m))

    # --- markers_of (fixture JSON from spike) ---
    markers = models.markers_of(SPIKE_MODULE_DOCS, SPIKE_EVENTS, file="markers.zig")

    module_markers = [x for x in markers if x.get("owner") == "file"]
    T("markers_of module doc marker",
      len(module_markers) == 1 and module_markers[0].get("model") == "balanced"
      and module_markers[0].get("line") == 1,
      repr(module_markers))

    fn_markers = [x for x in markers if x.get("owner") == "buildPairSet"]
    T("markers_of private function marker",
      len(fn_markers) == 1 and fn_markers[0].get("kind") == "alloy"
      and fn_markers[0].get("model") == "balanced",
      repr(fn_markers))

    pub_markers = [x for x in markers if x.get("owner") == "classify"]
    T("markers_of public function markers (two)",
      len(pub_markers) == 2
      and {x.get("model") for x in pub_markers} == {"classify", "relations"}
      and all(x.get("kind") == "quint" for x in pub_markers),
      repr(pub_markers))

    fake_markers = [x for x in markers if x.get("owner") == "fake"]
    T("markers_of string lookalike ignored",
      fake_markers == [],
      repr(fake_markers))

    # detached ///: a marker-like line reported as detached (not attached to a decl)
    detached = models.markers_of([], [], file="d.zig",
                                 detached_docs=[{"line": 7, "text": '/// @alloy_model("tests/alloy/balanced.als")'}])
    T("markers_of detached /// reported",
      len(detached) == 1 and detached[0].get("detached") is True
      and detached[0].get("line") == 7,
      repr(detached))

    # --- selection / subsumption / dedup ---
    # minimal inventory shapes for selection
    alloy_inv = {
        "balanced": {"kind": "alloy", "file": "tests/alloy/balanced.als",
                     "properties": ["RegionsNestOrDisjoint", "StartRuleOwnOpenAtTail"]},
        "intervals": {"kind": "alloy", "file": "tests/alloy/intervals.als",
                      "properties": ["enclosingLaw"]},
    }
    quint_inv = {
        "classify": {"kind": "quint", "file": "tests/quint/classify.qnt",
                     "properties": ["t01_unknown", "t02_ambiguous"]},
    }
    inventory = {**alloy_inv, **quint_inv}

    # whole-model subsumes property
    sel_markers = [
        {"kind": "alloy", "model": "balanced", "property": None, "owner": "f", "file": "a.zig", "line": 1},
        {"kind": "alloy", "model": "balanced", "property": "RegionsNestOrDisjoint", "owner": "g", "file": "a.zig", "line": 2},
    ]
    jobs = models.select(sel_markers, inventory, target="a.zig", only=None)
    balanced_jobs = [j for j in jobs if j.get("model") == "balanced"]
    T("select whole-model subsumes property marker",
      len(balanced_jobs) == 2
      and {j.get("property") for j in balanced_jobs} == {"RegionsNestOrDisjoint", "StartRuleOwnOpenAtTail"},
      repr(balanced_jobs))

    # two declarations selecting one Job -> runs once
    sel_markers2 = [
        {"kind": "alloy", "model": "intervals", "property": "enclosingLaw", "owner": "f", "file": "a.zig", "line": 1},
        {"kind": "alloy", "model": "intervals", "property": "enclosingLaw", "owner": "g", "file": "a.zig", "line": 2},
    ]
    jobs2 = models.select(sel_markers2, inventory, target="a.zig", only=None)
    T("select same Job selected twice runs once",
      len(jobs2) == 1 and jobs2[0].get("property") == "enclosingLaw",
      repr(jobs2))

    # unknown property
    sel_bad = [
        {"kind": "alloy", "model": "balanced", "property": "NoSuchLaw", "owner": "f", "file": "a.zig", "line": 1},
    ]
    jobs_bad = models.select(sel_bad, inventory, target="a.zig", only=None)
    T("select unknown property reported",
      any(j.get("error") for j in jobs_bad) or jobs_bad == [{"error": "unknown property", "property": "NoSuchLaw", "model": "balanced"}],
      repr(jobs_bad))

    # duplicated name (selection/listing concern surfaced as duplicate owner warning/data)
    dup_events = [
        {"type": "function", "start": 1, "end": 2, "line": 2, "col": 0, "name": "dup", "doc": '@alloy_model tests/alloy/balanced.als'},
        {"type": "function", "start": 10, "end": 20, "line": 6, "col": 0, "name": "dup", "doc": '@alloy_model tests/alloy/intervals.als'},
    ]
    dup_markers = models.markers_of([], dup_events, file="dup.zig")
    owners = [(x.get("owner"), x.get("line")) for x in dup_markers]
    T("markers_of duplicated name keeps both sites",
      len(dup_markers) == 2 and ("dup", 1) in owners and ("dup", 5) in owners,
      repr(dup_markers))

    # --- LASP-backed shape check (req 2.1, 2.3, 11.2 / task 2.2) ---
    repo = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
    lasp = os.path.join(repo, ".bin", "lasp")
    spike = "/tmp/model-ownership/markers.zig"
    os.makedirs(os.path.dirname(spike), exist_ok=True)
    with open(spike, "w") as f:
        f.write('//! @alloy_model tests/alloy/balanced.als\n'
                "\n"
                '/// @alloy_model tests/alloy/balanced.als\n'
                "/// Builds the pair set.\n"
                "fn buildPairSet() void {}\n"
                "\n"
                '/// @quint_model tests/quint/classify.qnt\n'
                '/// @quint_model tests/quint/relations.qnt\n'
                "pub fn classify() void {}\n"
                "\n"
                'const fake = "@alloy_model tests/alloy/balanced.als";\n')
    p = subprocess.run([lasp, "parse", spike, "-g", "examples/grammars/zig.toml", "--jsonl"],
                       cwd=repo, capture_output=True, text=True)
    T("lasp spike parse exits 0", p.returncode == 0, p.stderr.strip())
    got_events = [__import__("json").loads(line) for line in p.stdout.splitlines() if line.strip()]
    # Compare key fields the fixture relies on.
    want_keys = ["type", "line", "name", "doc"]
    got_norm = [{k: e.get(k) for k in want_keys} for e in got_events]
    want_norm = [{k: e.get(k) for k in want_keys} for e in SPIKE_EVENTS]
    T("lasp spike events carry docs fixture assumes", got_norm == want_norm,
      repr(got_norm))

    p2 = subprocess.run([lasp, "parse", spike, "-g", "examples/grammars/zig.toml",
                         "--tokens", "--jsonl", "--node", "module_doc"],
                        cwd=repo, capture_output=True, text=True)
    T("lasp spike module_doc exits 0", p2.returncode == 0, p2.stderr.strip())
    got_docs = [__import__("json").loads(line) for line in p2.stdout.splitlines() if line.strip()]
    T("lasp spike module_doc token shape", len(got_docs) == 1 and got_docs[0].get("type") == "module_doc"
      and got_docs[0].get("line") == SPIKE_MODULE_DOCS[0]["line"],
      repr(got_docs))
    # Reconstruct module doc text from source bytes (how real code will read it).
    with open(spike, "rb") as sf:
        src = sf.read()
    if got_docs:
        t = got_docs[0]
        text = src[t["start"]:t["end"]].decode("utf-8").rstrip("\r")
        T("lasp spike module_doc text matches fixture", text == SPIKE_MODULE_DOCS[0]["text"],
          repr(text))
    else:
        T("lasp spike module_doc text matches fixture", False, "no module_doc token")

    # --- fingerprint (own group, req 11.3 / task 1.2) ---
    base = [
        ("model", b"sig A { some x }"),
        ("open", b""),
        ("commands", b"check RegionsNestOrDisjoint\nrun witness"),
        ("instance:RegionsNestOrDisjoint", b"{\"ok\":true}"),
        ("instance:witness", b"{\"ok\":true}"),
        ("solver", b"alloy6 6.2.0\nopenjdk 21"),
    ]
    fp = models.fingerprint
    same = fp(list(base))
    T("fingerprint equal bytes => same digest",
      same == fp(list(base)) and isinstance(same, str) and len(same) == 64,
      repr(same))

    flipped = list(base)
    flipped[0] = ("model", b"sig A { some y }")  # one byte/value changed
    T("fingerprint one flipped byte => miss",
      fp(flipped) != same,
      repr((same, fp(flipped))))

    inst_changed = list(base)
    inst_changed[3] = ("instance:RegionsNestOrDisjoint", b"{\"ok\":false}")
    T("fingerprint changed instance => miss",
      fp(inst_changed) != same,
      repr((same, fp(inst_changed))))

    cmds_changed = list(base)
    cmds_changed[2] = ("commands", b"check RegionsNestOrDisjoint")
    T("fingerprint changed pinned-command list => miss",
      fp(cmds_changed) != same,
      repr((same, fp(cmds_changed))))

    solver_changed = list(base)
    solver_changed[5] = ("solver", b"alloy6 6.3.0\nopenjdk 21")
    T("fingerprint changed solver line => miss",
      fp(solver_changed) != same,
      repr((same, fp(solver_changed))))

    # missing instance: cannot be a hit; reported rather than hashed.
    missing = [p for p in base if not p[0].startswith("instance:")]
    # A model with pinned commands but missing instance bytes must not produce a trusted hit.
    miss = models.fingerprint(missing)
    T("fingerprint missing instance is not a hit for full set",
      miss != same,
      repr((same, miss)))

    # unreadable recorded fingerprint file exports (does not trust garbage).
    bad_path = os.path.join(tempfile.gettempdir(), "model-ownership-no-such-fp.txt")
    try:
        os.remove(bad_path)
    except FileNotFoundError:
        pass
    T("fingerprint unreadable recorded file exports",
      models.fingerprint_is_trusted(bad_path, same) is False,
      repr(models.fingerprint_is_trusted(bad_path, same)))
    garbage = os.path.join(tempfile.gettempdir(), "model-ownership-garbage-fp.txt")
    with open(garbage, "w") as f:
        f.write("not-a-fingerprint\n")
    T("fingerprint garbage recorded file exports",
      models.fingerprint_is_trusted(garbage, same) is False,
      repr(models.fingerprint_is_trusted(garbage, same)))

    # run_jobs with a stub runner: commands, dedup and subsumption (req 5.3, 11.1).
    _ares = models.inventory_alloy({"tests/alloy/balanced.als": [
        {"type": "check", "line": 1, "name": "RegionsNest"},
        {"type": "check", "line": 2, "name": "MutantX"},
    ]})
    a_inv, _ae = _ares if isinstance(_ares, tuple) and len(_ares) == 2 else (_ares, [])
    try:
        _qresx = models.inventory_quint([
            {"type": "row_pass", "line": 1, "module": "classify.qnt", "invariant": "check_a", "step": "step"},
            {"type": "row_violation", "line": 2, "module": "classify.qnt", "invariant": "mutant_a", "step": "step"},
            {"type": "row_pass", "line": 3, "module": "relations.qnt", "invariant": "check_b", "step": "step"},
        ])
        q_inv, _qe = _qresx if isinstance(_qresx, tuple) and len(_qresx) == 2 else (_qresx, [])
    except Exception:
        q_inv, _qe = [], []
    inv = (a_inv if isinstance(a_inv, list) else []) + (q_inv if isinstance(q_inv, list) else [])
    mk = models.parse_marker
    ms = []
    for ref in ('@alloy_model tests/alloy/balanced.als', '@alloy_model tests/alloy/balanced.als#MutantX',
                '@quint_model tests/quint/classify.qnt#check_a', '@quint_model tests/quint/classify.qnt#check_a'):
        pm = mk(ref)
        if pm is None or pm.get("error"):
            continue
        rec = dict(pm)
        rec.update(file="x.zig", line=1, owner="f")
        ms.append(rec)
    jobs = models.select(ms, inv, "x.zig::f")
    seen = []
    res = models.run_jobs(jobs, runner=lambda c: seen.append(c) or 0, out=lambda s: None)
    T("run_jobs stub: subsumed and duplicate refs give one command each",
      seen == [["tools/alloy_check.sh", "--command", "RegionsNest", "tests/alloy/balanced.als"],
               ["tools/alloy_check.sh", "--command", "MutantX", "tests/alloy/balanced.als"],
               ["tools/quint_check.sh", "--only", "classify.qnt#check_a"]]
      and [rc for _c, rc in res] == [0, 0, 0],
      repr(seen))
    dry = []
    models.run_jobs(jobs, runner=lambda c: dry.append(c), dry_run=True, out=lambda s: None)
    T("run_jobs dry run starts nothing", dry == [], repr(dry))

    # --- LASP-backed Alloy grammar (task 1.3) ---
    repo = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
    lasp = os.environ.get("LASP_BIN", os.path.join(repo, ".bin", "lasp"))
    alloy_grammar = os.path.join(repo, "tests", "fixtures", "grammars", "alloy_commands.toml")
    quint_rows_grammar = os.path.join(repo, "tests", "fixtures", "grammars", "quint_rows.toml")
    tmp = "/tmp/models-on-lasp"
    os.makedirs(tmp, exist_ok=True)

    # in-test regex oracle (old reader, independent)
    import re, glob, json as _json
    cmd_re = re.compile(r"^[ \t]*(check|run)[ \t]+([A-Za-z_][A-Za-z0-9_']*)")

    # prime probe (spike 2): command between primed lines must be found
    prime_probe = os.path.join(tmp, "prime.als")
    with open(prime_probe, "w") as f:
        f.write("sig S { var x: lone S }\n"
                "fact { always x' = x }\n"
                "check Between for 3\n"
                "fact { always x' = x }\n")
    p = subprocess.run([lasp, "parse", prime_probe, "-g", alloy_grammar, "--jsonl"],
                       cwd=repo, capture_output=True, text=True)
    got = [_json.loads(l) for l in p.stdout.splitlines() if l.strip()]
    got_cmds = [(e.get("type"), e.get("name")) for e in got if e.get("type") in ("check", "run")]
    T("alloy grammar prime probe finds command between primed lines",
      p.returncode == 0 and got_cmds == [("check", "Between")],
      "rc=%s cmds=%s err=%s" % (p.returncode, got_cmds, p.stderr.strip()[:200]))

    # probe (spike 4): comments hide, inline run unnamed, indented not read
    probe = os.path.join(tmp, "probe.als")
    with open(probe, "w") as f:
        f.write("// check Hidden\n"
                "-- run AlsoHidden\n"
                "/* check BlockHidden */\n"
                "check Law for 3\n"
                "run witnessW for 3\n"
                "sig S { x: lone S }\n"
                "fact { some S }\n"
                "run { some S } for 3\n"
                "  check Indented for 3\n"
                "lab: check Labeled for 3\n"
                "check MutantX for 3\n")
    p = subprocess.run([lasp, "parse", probe, "-g", alloy_grammar, "--jsonl"],
                       cwd=repo, capture_output=True, text=True)
    got = [_json.loads(l) for l in p.stdout.splitlines() if l.strip()]
    names = [(e.get("type"), e.get("name")) for e in got if e.get("type") in ("check", "run")]
    unnamed = [e for e in got if e.get("type") in ("unnamed_check", "unnamed_run")]
    T("alloy grammar probe: comments hidden, commands found in order",
      p.returncode == 0 and names == [("check", "Law"), ("run", "witnessW"), ("check", "Indented"),
                                      ("check", "Labeled"), ("check", "MutantX")],
      "rc=%s names=%s err=%s" % (p.returncode, names, p.stderr.strip()[:200]))
    T("alloy grammar probe: inline run is unnamed_run",
      len(unnamed) == 1 and unnamed[0].get("type") == "unnamed_run" and unnamed[0].get("line") == 8,
      repr(unnamed))
    probe_inv, probe_errs = models.inventory_alloy({"tests/alloy/probe.als": got})
    probe_m = probe_inv[0]
    T("alloy probe inventory: indented, labeled and inline commands are reported, not read",
      probe_m["properties"] == ["Law", "witnessW", "MutantX"]
      and sorted(u["line"] for u in probe_m["unnamed"]) == [8, 9, 10] and probe_errs == [],
      repr((probe_m["properties"], probe_m["unnamed"])))

    # run --all stops with exit 2 on an unnamed or misplaced command (subprocess over a temp tree)
    tree = os.path.join(tmp, "tree")
    os.makedirs(os.path.join(tree, "tests", "alloy"), exist_ok=True)
    env = dict(os.environ, LASP_BIN=lasp, ALLOY_GRAMMAR=alloy_grammar,
               QUINT_ROWS_GRAMMAR=quint_rows_grammar,
               QUINT_CHECK=os.path.join(repo, "tools", "quint_check.sh"))
    models_py = os.path.join(repo, "tools", "models.py")
    for label, body, want_line in (
            ("unnamed", "sig S {}\nrun { some S } for 3\n", "zz.als:2"),
            ("labeled", "sig S {}\nlab: check Foo for 3\n", "zz.als:2"),
            ("indented", "sig S {}\n  check Foo for 3\n", "zz.als:2")):
        with open(os.path.join(tree, "tests", "alloy", "zz.als"), "w") as f:
            f.write(body)
        pr = subprocess.run([sys.executable, models_py, "run", "--all", "--dry-run"],
                            cwd=tree, env=env, capture_output=True, text=True)
        T("run --all exits 2 naming a %s command" % label,
          pr.returncode == 2 and want_line in pr.stderr and "full run" not in pr.stdout,
          "rc=%s out=%r err=%r" % (pr.returncode, pr.stdout[:80], pr.stderr[:200]))
        pa = subprocess.run([sys.executable, models_py, "audit"],
                            cwd=tree, env=env, capture_output=True, text=True)
        T("audit fails and lists a %s command" % label,
          pa.returncode == 1 and ("tests/alloy/zz.als:2" in pa.stdout),
          "rc=%s out=%r" % (pa.returncode, pa.stdout[-200:]))

    # every real .als: names per file in order against regex oracle
    all_ok = True
    details = []
    total_opens = 0
    open_re = re.compile(r"^open[ \t]+([A-Za-z_][A-Za-z0-9_/]*)")
    for als in sorted(glob.glob(os.path.join(repo, "tests", "alloy", "*.als"))):
        with open(als) as f:
            want = [m.group(2) for line in f for m in [cmd_re.match(line)] if m]
        p = subprocess.run([lasp, "parse", als, "-g", alloy_grammar, "--jsonl"],
                           cwd=repo, capture_output=True, text=True)
        evs = [_json.loads(l) for l in p.stdout.splitlines() if l.strip()]
        got_names = [e.get("name") for e in evs if e.get("type") in ("check", "run")]
        partials = [e for e in evs if e.get("partial")]
        misplaced = [e for e in evs if e.get("type") != "open" and e.get("col", 0) != 0]
        unnamed_evs = [e for e in evs if e.get("type") in ("unnamed_check", "unnamed_run")]
        got_opens = [e.get("target") for e in evs if e.get("type") == "open"]
        with open(als) as f:
            want_opens = [m.group(1) for line in f for m in [open_re.match(line)] if m]
        total_opens += len(want_opens)
        if (p.returncode != 0 or got_names != want or partials or misplaced or unnamed_evs
                or got_opens != want_opens):
            all_ok = False
            details.append((os.path.basename(als), p.returncode, got_names == want, len(partials),
                            len(misplaced) + len(unnamed_evs), got_opens == want_opens, p.stderr.strip()[:120]))
    T("alloy grammar matches regex oracle on every real .als (names and open targets in order, no partials, none misplaced or unnamed)",
      all_ok,
      repr(details[:5]))
    T("oracle sees the real open targets (engine_cursor has two)",
      total_opens >= 2, repr(total_opens))

    # --- LASP-backed Quint rows grammar (task 1.3) ---
    # ROWS oracle: text between ROWS=' and closing ', skip empty/#, split like read -r
    script_path = os.path.join(repo, "tools", "quint_check.sh")
    with open(script_path) as f:
        script_text = f.read()
    mrows = re.search(r"ROWS='(.*?)'\n", script_text, re.S)
    rows_block = mrows.group(1) if mrows else "" 
    oracle_rows = []
    for line in rows_block.splitlines():
        if line == "" or line.startswith("#"):
            continue
        if line[:1].isspace():
            raise AssertionError("ROWS oracle: indented row line: %r" % line)
        parts = line.split(None, 4)
        if len(parts) == 5:
            oracle_rows.append({"kind": parts[0], "module": parts[1], "invariant": parts[2], "a": parts[3], "b": parts[4]})
        elif len(parts) == 4:
            oracle_rows.append({"kind": parts[0], "module": parts[1], "invariant": parts[2], "a": parts[3], "b": None})
        else:
            oracle_rows.append({"kind": "bad", "raw": line})

    p = subprocess.run([lasp, "parse", script_path, "-g", quint_rows_grammar, "--jsonl"],
                       cwd=repo, capture_output=True, text=True)
    row_evs = [_json.loads(l) for l in p.stdout.splitlines() if l.strip()]
    got_rows = []
    for e in row_evs:
        if e.get("type") == "row_pass":
            got_rows.append({"kind": "check", "module": e.get("module"), "invariant": e.get("invariant"), "a": e.get("step"), "b": "pass"})
        elif e.get("type") == "row_violation":
            got_rows.append({"kind": "check", "module": e.get("module"), "invariant": e.get("invariant"), "a": e.get("step"), "b": "violation"})
        elif e.get("type") == "row_verify":
            got_rows.append({"kind": "verify", "module": e.get("module"), "invariant": e.get("invariant"), "a": e.get("steps"), "b": None})
    row_partials = [e for e in row_evs if e.get("partial")]
    T("quint rows grammar matches ROWS oracle on real script (order, no partials)",
      p.returncode == 0 and got_rows == oracle_rows and not row_partials,
      "rc=%s got=%d want=%d partials=%d err=%s" % (p.returncode, len(got_rows), len(oracle_rows), len(row_partials), p.stderr.strip()[:200]))

    # probe (spike 3)
    probe_rows = os.path.join(tmp, "probe_rows.sh")
    with open(probe_rows, "w") as f:
        f.write("ROWS='\n"
                "check a.qnt check_ok step pass\n"
                "check a.qnt check_short step\n"
                "check a.qnt check_bad step pas\n"
                "# check a.qnt commented step pass\n"
                "  check a.qnt indented step pass\n"
                "verify a.qnt check_ok 8\n"
                "verify a.qnt check_nobound\n"
                "check b.qnt check_last step violation\n"
                "'\n"
                "check() {\n"
                "  echo nope\n"
                "}\n")
    p = subprocess.run([lasp, "parse", probe_rows, "-g", quint_rows_grammar, "--jsonl"],
                       cwd=repo, capture_output=True, text=True)
    pevs = [_json.loads(l) for l in p.stdout.splitlines() if l.strip()]
    p_pass = [(e.get("type"), e.get("module")) for e in pevs if e.get("type") in ("row_pass","row_violation","row_verify") and not e.get("partial")]
    p_partial = [(e.get("type"), e.get("line")) for e in pevs if e.get("partial")]
    T("quint rows probe: good rows found, bad/comment/indented/shell not full rows",
      p.returncode == 0 and p_pass == [("row_pass","a.qnt"),("row_verify","a.qnt"),("row_violation","b.qnt")],
      "rc=%s pass=%s partials=%s err=%s" % (p.returncode, p_pass, p_partial, p.stderr.strip()[:200]))
    T("quint rows probe: short/misspelled/missing-bound are partial",
      len(p_partial) == 3,
      repr(p_partial))

    # --- inventory_alloy from events (D3, task 1.2) ---
    alloy_events = {
        "tests/alloy/balanced.als": [
            {"type": "check", "line": 10, "name": "FirstLaw"},
            {"type": "run", "line": 20, "name": "witnessFirst"},
            {"type": "check", "line": 30, "name": "SecondLaw"},
        ],
        "tests/alloy/engine_cursor.als": [
            {"type": "open", "line": 1, "target": "util/ordering"},
            {"type": "check", "line": 5, "name": "SomeLaw"},
        ],
    }
    _res = models.inventory_alloy(alloy_events)
    if isinstance(_res, tuple) and len(_res) == 2:
        inv, errs = _res
    else:
        inv, errs = _res, None
    T("inventory_alloy returns (models, errors)",
      isinstance(inv, list) and isinstance(errs, list), repr((type(inv), type(errs))))
    by_model = {m.get("model"): m for m in inv} if isinstance(inv, list) else {}
    T("inventory_alloy keeps names in order",
      by_model.get("balanced", {}).get("properties") == ["FirstLaw", "witnessFirst", "SecondLaw"],
      repr(by_model.get("balanced")))
    T("inventory_alloy ignores open events in properties",
      by_model.get("engine_cursor", {}).get("properties") == ["SomeLaw"],
      repr(by_model.get("engine_cursor")))
    T("inventory_alloy no errors for clean events",
      errs == [], repr(errs))

    unnamed_events = {
        "tests/alloy/weird.als": [
            {"type": "run", "line": 7, "name": "namedOne"},
            {"type": "unnamed_run", "line": 12},
        ],
    }
    _res2 = models.inventory_alloy(unnamed_events)
    if isinstance(_res2, tuple) and len(_res2) == 2:
        inv2, errs2 = _res2
    else:
        inv2, errs2 = _res2, None
    by2 = {m.get("model"): m for m in inv2} if isinstance(inv2, list) else {}
    T("inventory_alloy unnamed_run reported",
      any(u.get("file") == "tests/alloy/weird.als" and u.get("line") == 12
          for u in (by2.get("weird", {}).get("unnamed") or [])),
      repr(by2.get("weird")))
    T("inventory_alloy unnamed makes model runnable",
      by2.get("weird", {}).get("runnable") is True
      and "namedOne" in by2.get("weird", {}).get("properties", []),
      repr(by2.get("weird")))

    partial_events = {
        "tests/alloy/bad.als": [
            {"type": "check", "line": 3, "name": "Good"},
            {"type": "check", "line": 9, "partial": True},
        ],
    }
    _res3 = models.inventory_alloy(partial_events)
    if isinstance(_res3, tuple) and len(_res3) == 2:
        inv3, errs3 = _res3
    else:
        inv3, errs3 = _res3, None
    T("inventory_alloy partial event is error",
      any("partial" in str(e.get("error", "")).lower() and e.get("line") == 9
          for e in (errs3 if isinstance(errs3, list) else [])),
      repr(errs3))

    # --- inventory_quint from events (D3, task 1.2) ---
    quint_events = [
        {"type": "row_pass", "line": 50, "module": "classify.qnt", "invariant": "check_ok", "step": "step"},
        {"type": "row_violation", "line": 51, "module": "classify.qnt", "invariant": "check_ok", "step": "stepMut"},
        {"type": "row_verify", "line": 52, "module": "classify.qnt", "invariant": "check_ok", "steps": "2000"},
    ]
    try:
        _qres = models.inventory_quint(quint_events)
        if isinstance(_qres, tuple) and len(_qres) == 2:
            qinv, qerrs = _qres
        else:
            qinv, qerrs = _qres, None
    except Exception:
        qinv, qerrs = [], None
    T("inventory_quint returns (models, errors)",
      isinstance(qinv, list) and isinstance(qerrs, list), repr((type(qinv), type(qerrs))))
    qby = {m.get("model"): m for m in qinv} if isinstance(qinv, list) else {}
    qrows = qby.get("classify", {}).get("rows", [])
    kinds = [r.get("kind") for r in qrows]
    T("inventory_quint three row types",
      kinds == ["check", "check", "verify"], repr(kinds))
    T("inventory_quint pass/violation/verify mapped",
      len(qrows) == 3
      and qrows[0].get("expect") == "pass" and qrows[0].get("step") == "step"
      and qrows[1].get("expect") == "violation" and qrows[1].get("step") == "stepMut"
      and str(qrows[2].get("maxSteps")) == "2000",
      repr(qrows))
    T("inventory_quint no errors for clean rows",
      qerrs == [], repr(qerrs))

    partial_rows = [
        {"type": "row_pass", "line": 3, "module": "a.qnt", "invariant": "check_short", "step": "step", "partial": True},
    ]
    try:
        _qres2 = models.inventory_quint(partial_rows)
        if isinstance(_qres2, tuple) and len(_qres2) == 2:
            qi2, qe2 = _qres2
        else:
            qi2, qe2 = _qres2, None
    except Exception:
        qi2, qe2 = [], None
    T("inventory_quint partial row is error",
      any(("partial" in str(e.get("error", "")).lower() or "malformed" in str(e.get("error", "")).lower())
          and e.get("line") == 3
          for e in (qe2 if isinstance(qe2, list) else [])),
      repr(qe2))

    bad_module_rows = [
        {"type": "row_pass", "line": 4, "module": "../bad.qnt", "invariant": "check_ok", "step": "step"},
    ]
    try:
        _qres3 = models.inventory_quint(bad_module_rows)
        if isinstance(_qres3, tuple) and len(_qres3) == 2:
            qi3, qe3 = _qres3
        else:
            qi3, qe3 = _qres3, None
    except Exception:
        qi3, qe3 = [], None
    T("inventory_quint bad module is error",
      any(e.get("line") == 4 for e in (qe3 if isinstance(qe3, list) else [])),
      repr(qe3))

    # --- audit unnamed block (task 1.2) ---
    inv_named = [{"kind": "alloy", "file": "tests/alloy/weird.als", "model": "weird",
                  "properties": ["namedOne"], "runnable": True, "unnamed": [{"file": "tests/alloy/weird.als", "line": 12}]}]
    report = models.audit([], inv_named, [], classes={})
    T("audit has unnamed block",
      "unnamed" in report and isinstance(report["unnamed"], list),
      repr(report.keys() if isinstance(report, dict) else report))
    T("audit unnamed entry reported",
      any(u.get("file") == "tests/alloy/weird.als" and u.get("line") == 12 for u in report.get("unnamed", [])),
      repr(report.get("unnamed")))
    T("audit ok false when unnamed present",
      report.get("ok") is False,
      repr(report.get("ok")))

    # N1: `//!` and doc-field paths accept the same leading spacing
    for text in ("//! @alloy_model tests/alloy/balanced.als", "//!  @alloy_model tests/alloy/balanced.als",
                 "///   @alloy_model tests/alloy/balanced.als", " @alloy_model tests/alloy/balanced.als"):
        pm = models.parse_marker(text)
        T("parse_marker accepts extra leading spacing: %r" % text,
          pm is not None and not pm.get("error") and pm.get("model") == "balanced", repr(pm))
    mm = models.markers_of([{"line": 1, "text": "//!  @alloy_model tests/alloy/balanced.als"}], [], file="x.zig")
    T("module doc with two spaces is a marker", len(mm) == 1 and mm[0]["owner"] == "file", repr(mm))

    # N3: quint inventory errors name the path the loader used
    prev = os.environ.get("QUINT_CHECK")
    os.environ["QUINT_CHECK"] = "/tmp/other_quint_check.sh"
    try:
        _qi, qe_env = models.inventory_quint([{"type": "row_pass", "line": 4, "module": "../bad.qnt",
                                               "invariant": "x", "step": "s"},
                                              {"type": "row_pass", "line": 5, "partial": True}])
    finally:
        if prev is None:
            del os.environ["QUINT_CHECK"]
        else:
            os.environ["QUINT_CHECK"] = prev
    T("inventory_quint errors name the QUINT_CHECK path",
      len(qe_env) == 2 and all(e["file"] == "/tmp/other_quint_check.sh" for e in qe_env), repr(qe_env))

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
