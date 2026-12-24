#!/usr/bin/env python3
"""Fixture tests for tools/models.py (no solver, no build required)."""
import os
import subprocess
import sys
import tempfile

import models

# Fixture JSON from the marker spike (task 0.2 / design D3).
SPIKE_MODULE_DOCS = [
    {"line": 1, "text": '//! @alloy_model("tests/alloy/balanced.als")'},
]
SPIKE_EVENTS = [
    {
        "type": "function",
        "start": 116, "end": 132, "line": 5, "confidence": 1.00,
        "col": 0, "name": "buildPairSet",
        "doc": '@alloy_model("tests/alloy/balanced.als")\nBuilds the pair set.',
        "body_end": 141,
    },
    {
        "type": "pub_function",
        "start": 234, "end": 250, "line": 9, "confidence": 1.00,
        "col": 0, "name": "classify",
        "doc": '@quint_model("tests/quint/classify.qnt")\n@quint_model("tests/quint/relations.qnt")',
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
    m = models.parse_marker('@alloy_model("tests/alloy/balanced.als")')
    T("parse_marker alloy whole model",
      m and not m.get("error") and m.get("kind") == "alloy"
      and m.get("model") == "balanced" and m.get("property") is None
      and m.get("ref") == "tests/alloy/balanced.als",
      repr(m))

    m = models.parse_marker('@alloy_model("tests/alloy/balanced.als#RegionsNestOrDisjoint")')
    T("parse_marker alloy property",
      m and not m.get("error") and m.get("model") == "balanced"
      and m.get("property") == "RegionsNestOrDisjoint",
      repr(m))

    m = models.parse_marker('@quint_model("tests/quint/classify.qnt")')
    T("parse_marker quint whole model",
      m and not m.get("error") and m.get("kind") == "quint"
      and m.get("model") == "classify" and m.get("property") is None,
      repr(m))

    m = models.parse_marker('@alloy_model("src/regions/outcome.zig")')
    T("parse_marker broken ref",
      m and m.get("error"),
      repr(m))

    m = models.parse_marker('see @alloy_model("tests/alloy/balanced.als") for details')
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
        {"type": "function", "start": 1, "end": 2, "line": 2, "col": 0, "name": "dup", "doc": '@alloy_model("tests/alloy/balanced.als")'},
        {"type": "function", "start": 10, "end": 20, "line": 6, "col": 0, "name": "dup", "doc": '@alloy_model("tests/alloy/intervals.als")'},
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
        f.write('//! @alloy_model("tests/alloy/balanced.als")\n'
                "\n"
                '/// @alloy_model("tests/alloy/balanced.als")\n'
                "/// Builds the pair set.\n"
                "fn buildPairSet() void {}\n"
                "\n"
                '/// @quint_model("tests/quint/classify.qnt")\n'
                '/// @quint_model("tests/quint/relations.qnt")\n'
                "pub fn classify() void {}\n"
                "\n"
                'const fake = "@alloy_model(\\"tests/alloy/balanced.als\\")";\n')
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
    inv = models.inventory_alloy({"tests/alloy/balanced.als": "check RegionsNest\ncheck MutantX\n"}) + \
        models.inventory_quint("check classify.qnt check_a step pass\ncheck classify.qnt mutant_a step violation\n"
                               "check relations.qnt check_b step pass\n")
    mk = models.parse_marker
    ms = []
    for ref in ('@alloy_model("tests/alloy/balanced.als")', '@alloy_model("tests/alloy/balanced.als#MutantX")',
                '@quint_model("tests/quint/classify.qnt#check_a")', '@quint_model("tests/quint/classify.qnt#check_a")'):
        rec = dict(mk(ref))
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

    # quint_check.sh --list covers every check/verify row of the script (req 6.4).
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    script = os.path.join(repo, "tools", "quint_check.sh")
    lp = subprocess.run(["bash", script, "--list"], capture_output=True, text=True, cwd=repo)
    with open(script) as fh:
        calls = [l for l in fh.read().splitlines()
                 if l.startswith("check ") or l.startswith("verify ")]
    qinv = models.inventory_quint(lp.stdout)
    nrows = sum(len(m["rows"]) for m in qinv)
    T("quint_check --list exits 0 and row count equals the script's rows",
      lp.returncode == 0 and nrows == len(calls) == len(lp.stdout.splitlines()) and nrows > 0,
      repr((lp.returncode, nrows, len(calls))))
    T("quint_check --list models are the five with rows",
      sorted(m["model"] for m in qinv) == ["classify", "classwindow", "relations", "smooth", "witnesses"],
      repr([m["model"] for m in qinv]))

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
