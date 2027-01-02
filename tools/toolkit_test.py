#!/usr/bin/env python3
"""Tests for tools/lasp_toolkit.py. No alloy6/quint/build needed."""
import json
import os
import stat
import subprocess
import sys
import tempfile

# Allow running as: python3 tools/toolkit_test.py
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import lasp_toolkit as tk  # noqa: E402

passed = 0
failed = 0


def T(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print("FAIL  %s%s" % (name, (": " + detail) if detail else ""))


def main():
    # --- is_test_file (real test_files.inc values via env) ---
    os.environ["TEST_FILE_SUFFIXES"] = "_test.zig _test_helpers.zig"
    os.environ["TEST_FILE_NAMES"] = "test_support.zig feature.zig"
    T("is_test_file: _test.zig", tk.is_test_file("src/parser/engine_test.zig") is True)
    T("is_test_file: _test_helpers.zig", tk.is_test_file("src/parser/engine_test_helpers.zig") is True)
    T("is_test_file: test_support.zig", tk.is_test_file("src/cli/test_support.zig") is True)
    T("is_test_file: feature.zig", tk.is_test_file("src/feature.zig") is True)
    T("is_test_file: production zig", tk.is_test_file("src/parser/engine.zig") is False)
    T("is_test_file: non-zig name", tk.is_test_file("src/parser/README.md") is False)

    # --- make_in_test / load_test_regions shape ---
    # regions are (start, body_end) sorted by start.
    regions = [(10, 50), (100, 200)]
    in_test = tk.make_in_test(regions, False)
    T("in_test: before first", in_test(0) is False)
    T("in_test: at start", in_test(10) is True)
    T("in_test: inside", in_test(25) is True)
    T("in_test: at end (exclusive)", in_test(50) is False)
    T("in_test: between regions", in_test(75) is False)
    T("in_test: inside second", in_test(150) is True)
    T("in_test: after all", in_test(250) is False)
    in_test_file = tk.make_in_test([], True)
    T("in_test: whole file is test", in_test_file(999) is True)

    # --- make_enclosing_region / load_test_regions shape ---
    named_regions = [(10, 50, "first"), (100, 200, "second")]
    enclosing = tk.make_enclosing_region(named_regions)
    T("enclosing_region: before first", enclosing(0) is None)
    T("enclosing_region: at start", enclosing(10) == named_regions[0], repr(enclosing(10)))
    T("enclosing_region: inside", enclosing(25) == named_regions[0], repr(enclosing(25)))
    T("enclosing_region: at end (exclusive)", enclosing(50) is None)
    T("enclosing_region: between regions", enclosing(75) is None)
    T("enclosing_region: inside second", enclosing(150) == named_regions[1], repr(enclosing(150)))
    T("enclosing_region: after all", enclosing(250) is None)
    T("enclosing_region: empty", tk.make_enclosing_region([])(10) is None)
    enclosing2 = tk.make_enclosing_region(regions)
    T("enclosing_region: two-tuples", enclosing2(25) == (10, 50), repr(enclosing2(25)))
    T("enclosing_region: two-tuples gap", enclosing2(75) is None)
    nested = [(0, 100, "outer"), (10, 20, "inner"), (30, 60, "sibling")]
    en_nested = tk.make_enclosing_region(nested)
    T("enclosing_region: nested before inner", en_nested(5) == nested[0], repr(en_nested(5)))
    T("enclosing_region: nested innermost", en_nested(15) == nested[1], repr(en_nested(15)))
    T("enclosing_region: nested after inner returns outer", en_nested(25) == nested[0], repr(en_nested(25)))
    T("enclosing_region: nested sibling", en_nested(35) == nested[2], repr(en_nested(35)))
    T("enclosing_region: nested outer after sibling", en_nested(70) == nested[0], repr(en_nested(70)))
    T("enclosing_region: nested at outer end", en_nested(100) is None)

    # --- make_containing_regions ---
    containing = tk.make_containing_regions(nested)
    T("containing: nested span has outer and inner",
      containing(12, 15) == [nested[0], nested[1]], repr(containing(12, 15)))
    T("containing: exact extent bounds",
      containing(10, 20) == [nested[0], nested[1]], repr(containing(10, 20)))
    T("containing: sibling span has outer and sibling",
      containing(32, 35) == [nested[0], nested[2]], repr(containing(32, 35)))
    T("containing: outer-only span", containing(5, 6) == [nested[0]], repr(containing(5, 6)))
    T("containing: span after inner but inside outer", containing(20, 21) == [nested[0]], repr(containing(20, 21)))
    T("containing: gap between regions", containing(120, 130) == [], repr(containing(120, 130)))
    T("containing: span starting outside", containing(95, 105) == [], repr(containing(95, 105)))
    T("containing: span ending past region", containing(15, 25) == [nested[0]], repr(containing(15, 25)))
    T("containing: empty regions", tk.make_containing_regions([])(0, 1) == [])

    # --- token_shape ---
    src = b'fn foo(x: i32) { return "hi"; }'
    # fabricate tokens covering: fn foo ( x : i32 ) { return "hi" ; }
    tokens = [
        {"type": "keyword", "start": 0, "end": 2},      # fn -> I
        {"type": "identifier", "start": 3, "end": 6},   # foo -> I
        {"type": "punct", "start": 6, "end": 7},        # (
        {"type": "identifier", "start": 7, "end": 8},   # x -> I
        {"type": "punct", "start": 8, "end": 9},        # :
        {"type": "identifier", "start": 10, "end": 13}, # i32 -> I
        {"type": "punct", "start": 13, "end": 14},      # )
        {"type": "punct", "start": 15, "end": 16},      # {
        {"type": "keyword", "start": 17, "end": 23},    # return -> I
        {"type": "string", "start": 24, "end": 28},     # "hi" -> S
        {"type": "punct", "start": 28, "end": 29},      # ;
        {"type": "punct", "start": 30, "end": 31},      # }
    ]
    # the `text` field of `parse --tokens --token-text`
    for t in tokens:
        t["text"] = src[t["start"]:t["end"]].decode("utf-8")
    shape = tk.token_shape(tokens, 0, 31)
    T("token_shape: basic", shape == ["I", "I", "(", "I", ":", "I", ")", "{", "I", "S", ";", "}"], repr(shape))
    # range selects subset
    shape2 = tk.token_shape(tokens, 17, 31)
    T("token_shape: range", shape2 == ["I", "S", ";", "}"], repr(shape2))
    # number collapses
    toks2 = [
        {"type": "identifier", "start": 0, "end": 1, "text": "x"},
        {"type": "punct", "start": 2, "end": 3, "text": "="},
        {"type": "number", "start": 4, "end": 6, "text": "42"},
    ]
    shape3 = tk.token_shape(toks2, 0, 6)
    T("token_shape: number", shape3 == ["I", "=", "N"], repr(shape3))

    # --- attribute_nearest_start ---
    defs = [(0, "alpha"), (50, "beta"), (100, None), (150, "gamma")]
    T("attr: before all", tk.attribute_nearest_start(defs, 0) == "alpha")
    T("attr: inside alpha region", tk.attribute_nearest_start(defs, 10) == "alpha")
    T("attr: at beta", tk.attribute_nearest_start(defs, 50) == "beta")
    T("attr: top-level decl (None)", tk.attribute_nearest_start(defs, 120) is None)
    T("attr: gamma", tk.attribute_nearest_start(defs, 999) == "gamma")
    T("attr: empty defs", tk.attribute_nearest_start([], 10) is None)

    # --- import_edges with stub lasp ---
    with tempfile.TemporaryDirectory() as td:
        # Create fake source files
        a = os.path.join(td, "a.zig")
        b = os.path.join(td, "b.zig")
        c = os.path.join(td, "c.zig")
        for p in (a, b, c):
            open(p, "w").close()
        # stub lasp that returns an import of b.zig when parsing a.zig,
        # and nothing for others
        stub = os.path.join(td, "lasp_stub.py")
        with open(stub, "w") as f:
            f.write(
                "#!/usr/bin/env python3\n"
                "import sys, json, os\n"
                "args = sys.argv[1:]\n"
                "# args: parse <file> -g <grammar> --jsonl\n"
                "path = args[1] if len(args) > 1 else ''\n"
                "base = os.path.basename(path)\n"
                "if base == 'a.zig':\n"
                "    print(json.dumps({'type':'import','path':'\"b.zig\"'}))\n"
                "sys.exit(0)\n"
            )
        os.chmod(stub, os.stat(stub).st_mode | stat.S_IEXEC)
        edges = tk.import_edges(stub, [a, b, c], "grammar.toml")
        T("import_edges: a->b", edges.get(a) == {b}, repr(edges.get(a)))
        T("import_edges: b empty", edges.get(b, set()) == set(), repr(edges.get(b)))
        T("import_edges: c empty", edges.get(c, set()) == set(), repr(edges.get(c)))
        # known set excludes unknown targets
        stub2 = os.path.join(td, "lasp_stub2.py")
        with open(stub2, "w") as f:
            f.write(
                "#!/usr/bin/env python3\n"
                "import sys, json\n"
                "print(json.dumps({'type':'import','path':'\"missing.zig\"'}))\n"
                "sys.exit(0)\n"
            )
        os.chmod(stub2, os.stat(stub2).st_mode | stat.S_IEXEC)
        edges2 = tk.import_edges(stub2, [a], "grammar.toml")
        T("import_edges: unknown target ignored", edges2.get(a, set()) == set(), repr(edges2.get(a)))

    # --- run() with stub binary ---
    with tempfile.TemporaryDirectory() as td:
        stub = os.path.join(td, "lasp_stub.py")
        with open(stub, "w") as f:
            f.write(
                "#!/usr/bin/env python3\n"
                "import sys, json\n"
                "print(json.dumps({'type':'function','name':'foo','start':0,'end':3}))\n"
                "print('')\n"
                "print(json.dumps({'type':'function','name':'bar','start':4,'end':7}))\n"
                "sys.exit(0)\n"
            )
        os.chmod(stub, os.stat(stub).st_mode | stat.S_IEXEC)
        out = tk.run(stub, ["parse", "x.zig"])
        T("run: parses jsonl lines", [o["name"] for o in out] == ["foo", "bar"], repr(out))

        # --- run_capture() with stub binary (success and failing command) ---
        rc, cap_out, cap_err = tk.run_capture(stub, ["parse", "x.zig"])
        T("run_capture: success rc", rc == 0, repr(rc))
        T("run_capture: success records", [o["name"] for o in cap_out] == ["foo", "bar"], repr(cap_out))
        T("run_capture: success stderr empty", cap_err == "", repr(cap_err))
        # U+2028 inside a token's text (written raw, as lasp passes bytes
        # of 0x80 and above through) must not split the line
        stub3 = os.path.join(td, "lasp_stub_u2028.py")
        with open(stub3, "w", encoding="utf-8") as f:
            f.write(
                "#!/usr/bin/env python3\n"
                "import sys\n"
                "sys.stdout.buffer.write('{\"type\":\"comment\",\"start\":0,\"end\":8,\"text\":\"// a\\u2028b\"}\\n'.encode('utf-8'))\n"
                "sys.stdout.buffer.write(b'{\"type\":\"newline\",\"start\":8,\"end\":9,\"text\":\"\\\\n\"}\\n')\n"
                "sys.exit(0)\n"
            )
        os.chmod(stub3, os.stat(stub3).st_mode | stat.S_IEXEC)
        out3 = tk.run(stub3, ["parse", "x.zig", "--tokens", "--jsonl", "--token-text"])
        T("run: U+2028 in token text stays one record",
          [o.get("text") for o in out3] == ["// a\u2028b", "\n"], repr(out3))

        # cwd is passed to the command
        stub_cwd = os.path.join(td, "lasp_stub_cwd.py")
        with open(stub_cwd, "w") as f:
            f.write(
                "#!/usr/bin/env python3\n"
                "import os, json\n"
                "print(json.dumps({'cwd': os.path.realpath(os.getcwd())}))\n"
            )
        os.chmod(stub_cwd, os.stat(stub_cwd).st_mode | stat.S_IEXEC)
        sub_dir = os.path.join(td, "elsewhere")
        os.makedirs(sub_dir)
        _rc, cwd_out, _err = tk.run_capture(stub_cwd, [], cwd=sub_dir)
        T("run_capture: cwd is honored", cwd_out == [{"cwd": os.path.realpath(sub_dir)}], repr(cwd_out))
        _rc, cwd_default, _err = tk.run_capture(stub_cwd, [])
        T("run_capture: default cwd is the current directory", cwd_default == [{"cwd": os.path.realpath(os.getcwd())}], repr(cwd_default))

        # failing stub
        bad = os.path.join(td, "bad_stub.py")
        with open(bad, "w") as f:
            f.write("#!/usr/bin/env python3\nimport sys\nsys.stderr.write('boom\\n')\nsys.exit(7)\n")
        os.chmod(bad, os.stat(bad).st_mode | stat.S_IEXEC)
        bad_rc, bad_out, bad_err = tk.run_capture(bad, ["x"])
        T("run_capture: failure rc", bad_rc == 7, repr(bad_rc))
        T("run_capture: failure records empty", bad_out == [], repr(bad_out))
        T("run_capture: failure stderr", "boom" in bad_err, repr(bad_err))
        # --- run_raw(): stdout bytes unchanged, rc and stderr ---
        raw_stub = os.path.join(td, "raw_stub.py")
        with open(raw_stub, "w") as f:
            f.write(
                "#!/usr/bin/env python3\n"
                "import sys\n"
                "sys.stdout.buffer.write(b'\\xff\\x00not json\\r\\n\\n')\n"
                "sys.stderr.write('warn\\n')\n"
            )
        os.chmod(raw_stub, os.stat(raw_stub).st_mode | stat.S_IEXEC)
        raw_rc, raw_out, raw_err = tk.run_raw(raw_stub, ["x"])
        T("run_raw: rc", raw_rc == 0, repr(raw_rc))
        T("run_raw: stdout bytes unchanged", raw_out == b"\xff\x00not json\r\n\n", repr(raw_out))
        T("run_raw: stderr text", raw_err == "warn\n", repr(raw_err))
        raw_rc, raw_out, raw_err = tk.run_raw(bad, ["x"])
        T("run_raw: failure rc", raw_rc == 7, repr(raw_rc))
        T("run_raw: failure stdout empty", raw_out == b"", repr(raw_out))
        T("run_raw: failure stderr", "boom" in raw_err, repr(raw_err))
        raw_rc, raw_out, raw_err = tk.run_raw(os.path.join(td, "no_such_binary"), [])
        T("run_raw: start error rc is None", raw_rc is None, repr(raw_rc))
        T("run_raw: start error stdout empty", raw_out == b"", repr(raw_out))
        T("run_raw: start error stderr holds the OS error", raw_err != "", repr(raw_err))
        # --- parse_jsonl() ---
        T("parse_jsonl: empty input", tk.parse_jsonl(b"") == [], "")
        T("parse_jsonl: blank lines skipped",
          tk.parse_jsonl(b'{"a":1}\n\n  \n{"a":2}\n') == [{"a": 1}, {"a": 2}], "")
        u2028 = '{"text":"a\u2028b"}\n'.encode("utf-8")
        T("parse_jsonl: U+2028 inside a string stays one record",
          tk.parse_jsonl(u2028) == [{"text": "a\u2028b"}], repr(tk.parse_jsonl(u2028)))
        try:
            tk.parse_jsonl(b'{"a":1}\nnot json\n')
            bad_line = None
        except json.JSONDecodeError as e:
            bad_line = e
        T("parse_jsonl: a bad line raises JSONDecodeError", bad_line is not None, repr(bad_line))

        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import lasp_toolkit as tk; tk.run(%r,['x'])" % (HERE, bad)],
            capture_output=True, text=True)
        T("run: exits 2 on failure", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))
        T("run: error mentions command", "error: command failed" in rc.stderr, repr(rc.stderr))

    # --- scan_files ---
    with tempfile.TemporaryDirectory() as td:
        for name in ("b.zig", "a.zig"):
            open(os.path.join(td, name), "w").close()
        got = tk.scan_files(os.path.join(td, "*.zig"))
        T("scan_files: sorted", got == [os.path.join(td, "a.zig"), os.path.join(td, "b.zig")], repr(got))
        rc = subprocess.run([sys.executable, "-c",
            "import sys,os; sys.path.insert(0,%r); import lasp_toolkit as tk; tk.scan_files(%r)" % (HERE, os.path.join(td, "*.nope"))],
            capture_output=True, text=True)
        T("scan_files: empty exits 2", rc.returncode == 2, "rc=%s stderr=%r" % (rc.returncode, rc.stderr))

    # --- real binary check: .bin/lasp emits events fixtures assume ---
    repo = os.path.abspath(os.path.join(HERE, ".."))
    lasp = os.path.join(repo, ".bin", "lasp")
    if os.path.isfile(lasp) and os.access(lasp, os.X_OK):
        scratch = "/tmp/report-toolkit/scratch.zig"
        os.makedirs(os.path.dirname(scratch), exist_ok=True)
        with open(scratch, "w") as f:
            f.write("fn hello() void {}\n")
        # tokens (no grammar), the form the reports read: token records with text
        toks = tk.run(lasp, ["parse", scratch, "--tokens", "--jsonl", "--token-text"])
        T("real binary: token stream non-empty", len(toks) > 0, repr(toks[:3]))
        T("real binary: token records have type/start/end/text",
          all("type" in t and "start" in t and "end" in t and "text" in t for t in toks),
          repr(toks[:2]))
        idents = [t["text"] for t in toks if t.get("type") == "identifier"]
        T("real binary: identifier text", idents == ["fn", "hello", "void"], repr(idents))
        # extent grammar gives function event with body_end
        ext_grammar = os.path.join(repo, "tools", "grammars", "zig_extent.toml")
        if os.path.isfile(ext_grammar):
            evs = tk.run(lasp, ["parse", scratch, "-g", ext_grammar, "--jsonl"])
            fn2 = [e for e in evs if e.get("type") == "function" and e.get("name") == "hello"]
            T("real binary: extent has body_end", len(fn2) == 1 and "body_end" in fn2[0], repr(fn2))
        else:
            T("real binary: extent grammar present", False, "missing " + ext_grammar)
    else:
        T("real binary: .bin/lasp present", False, lasp)

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
