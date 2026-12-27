#!/usr/bin/env python3
"""Tests for tools/repomap_provenance.py."""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
sys.path.insert(0, HERE)

import repomap_provenance as prov  # noqa: E402

passed = 0
failed = 0
_CACHE_DIR = None


def _cache_dir():
    global _CACHE_DIR
    if _CACHE_DIR is None:
        _CACHE_DIR = tempfile.mkdtemp(prefix="repomap-prov-test-")
    return _CACHE_DIR


def run_tool(args, cwd=None, extra_env=None):
    env = os.environ.copy()
    env["REPOMAP_CACHE_DIR"] = _cache_dir()
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["GIT_AUTHOR_NAME"] = "T"
    env["GIT_AUTHOR_EMAIL"] = "t@t.com"
    env["GIT_COMMITTER_NAME"] = "T"
    env["GIT_COMMITTER_EMAIL"] = "t@t.com"
    if extra_env:
        for k, v in extra_env.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
    return subprocess.run([sys.executable, os.path.join(HERE, "repomap.py")] + list(args),
                          cwd=cwd, capture_output=True, text=True, env=env)


def scratch_git(args, cwd, extra_env=None):
    env = os.environ.copy()
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["GIT_AUTHOR_NAME"] = "T"
    env["GIT_AUTHOR_EMAIL"] = "t@t.com"
    env["GIT_COMMITTER_NAME"] = "T"
    env["GIT_COMMITTER_EMAIL"] = "t@t.com"
    if extra_env:
        for k, v in extra_env.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
    return subprocess.run(["git"] + list(args), cwd=cwd, capture_output=True, text=True, env=env)


def T(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print("FAIL  %s%s" % (name, (": " + detail) if detail else ""))


def _git(args, cwd):
    r = scratch_git(args, cwd)
    assert r.returncode == 0, (args, r.stderr)
    return r


def main():
    # --- dirty_count (pure function) ---
    T("dirty_count: empty", prov.dirty_count(b"") == 0)
    T("dirty_count: trailing empty field only", prov.dirty_count(b"\0") == 0)
    # one modified file
    T("dirty_count: modified", prov.dirty_count(b" M a.txt\0") == 1)
    # one staged new file
    T("dirty_count: staged add", prov.dirty_count(b"A  a.txt\0") == 1)
    # one deletion
    T("dirty_count: deletion", prov.dirty_count(b" D a.txt\0") == 1)
    # MM (staged edit plus unstaged edit of one path) counts 1
    T("dirty_count: MM", prov.dirty_count(b"MM c.txt\0") == 1)
    # staged rename R => 2 (path + origin)
    T("dirty_count: R rename", prov.dirty_count(b"R  b3.txt\0b2.txt\0") == 2)
    # RM => 2
    T("dirty_count: RM", prov.dirty_count(b"RM b3.txt\0b2.txt\0") == 2)
    # merge conflict UU => 1
    T("dirty_count: UU", prov.dirty_count(b"UU u.txt\0") == 1)
    # rename plus unrelated modified file => 3
    T("dirty_count: rename + modified", prov.dirty_count(b"R  b3.txt\0b2.txt\0 M c.txt\0") == 3)
    # copy entry C => 2 (hand-built NUL stream)
    T("dirty_count: C copy (stream)", prov.dirty_count(b"C  dst.txt\0src.txt\0") == 2)
    # AA, DD
    T("dirty_count: AA", prov.dirty_count(b"AA a.txt\0") == 1)
    T("dirty_count: DD", prov.dirty_count(b"DD a.txt\0") == 1)

    # --- render ---
    p = {
        "commit": "abc1234",
        "dirty": "clean",
        "binary_version": "lasp 0.13.0",
        "binary_hash8": "dfc73cab",
        "config_path": ".repomap.toml",
        "config_hash8": "a9c90f6e",
        "grammar_count": 20,
        "grammar_hash8": "986cd1e2",
    }
    line = prov.render(p, None)
    T("render: starts with # built from:", line.startswith("# built from: "))
    T("render: has commit", "commit abc1234 clean" in line)
    T("render: has binary", "binary lasp 0.13.0 dfc73cab" in line)
    T("render: has config", "config .repomap.toml a9c90f6e" in line)
    T("render: has grammars", "grammars 20 986cd1e2" in line)
    T("render: no model when None", "; model " not in line)
    line2 = prov.render(p, "minishlab/blink-code-16M 7cdb3535")
    T("render: model field present", line2.endswith("; model minishlab/blink-code-16M 7cdb3535"))
    line3 = prov.render(p, "unavailable")
    T("render: model unavailable", line3.endswith("; model unavailable"))
    # ; replacement in binary version line
    p2 = dict(p)
    p2["binary_version"] = "lasp 0.13.0;weird"
    line4 = prov.render(p2, None)
    T("render: semicolon replaced in version", "lasp 0.13.0,weird" in line4 and ";weird" not in line4.split("; binary ")[1].split("; config")[0])

    # --- git_state on scratch repos ---
    with tempfile.TemporaryDirectory() as td:
        scratch_git(["init"], td)
        scratch_git(["config", "user.email", "t@t.com"], td)
        scratch_git(["config", "user.name", "T"], td)
        # no commit
        st = prov.git_state(td)
        T("git_state: no commit => commit none", st["commit"] == "none", repr(st))
        # staged file but no commit => dirty count 1
        with open(os.path.join(td, "a.txt"), "w") as f: f.write("a\n")
        _git(["add", "a.txt"], td)
        st = prov.git_state(td)
        T("git_state: staged new file no commit => dirty 1", st["dirty"] == "dirty 1", repr(st))
        _git(["commit", "-m", "x"], td)
        st = prov.git_state(td)
        T("git_state: clean after commit", st["dirty"] == "clean", repr(st))
        T("git_state: commit is short sha", isinstance(st["commit"], str) and len(st["commit"]) >= 7 and st["commit"] != "none", repr(st))
        # modify tracked file
        with open(os.path.join(td, "a.txt"), "w") as f: f.write("b\n")
        st = prov.git_state(td)
        T("git_state: modified file => dirty 1", st["dirty"] == "dirty 1", repr(st))
        _git(["add", "a.txt"], td)
        _git(["commit", "-m", "m2"], td)
        # deletion
        os.remove(os.path.join(td, "a.txt"))
        st = prov.git_state(td)
        T("git_state: deletion => dirty 1", st["dirty"] == "dirty 1", repr(st))
        _git(["checkout", "--", "a.txt"], td)
        # MM
        with open(os.path.join(td, "a.txt"), "w") as f: f.write("c\n")
        _git(["add", "a.txt"], td)
        with open(os.path.join(td, "a.txt"), "w") as f: f.write("d\n")
        st = prov.git_state(td)
        T("git_state: MM => dirty 1", st["dirty"] == "dirty 1", repr(st))
        _git(["commit", "-am", "m3"], td)
        # rename
        _git(["mv", "a.txt", "b.txt"], td)
        st = prov.git_state(td)
        T("git_state: staged rename => dirty 2", st["dirty"] == "dirty 2", repr(st))
        # RM (rename + unstaged edit)
        with open(os.path.join(td, "b.txt"), "w") as f: f.write("e\n")
        st = prov.git_state(td)
        T("git_state: RM => dirty 2", st["dirty"] == "dirty 2", repr(st))
        _git(["add", "b.txt"], td)
        _git(["commit", "-m", "m4"], td)
        # rename plus unrelated modified file => 3
        with open(os.path.join(td, "b.txt"), "w") as f: f.write("b2\n")
        _git(["add", "b.txt"], td)
        with open(os.path.join(td, "b.txt"), "w") as f: f.write("b3\n")  # make RM? no, easier make clean rename + modified
    # clean separate repo for rename+modified = 3
    with tempfile.TemporaryDirectory() as td:
        scratch_git(["init"], td)
        scratch_git(["config", "user.email", "t@t.com"], td)
        scratch_git(["config", "user.name", "T"], td)
        for n in ("b2.txt", "c.txt"):
            with open(os.path.join(td, n), "w") as f: f.write("x\n")
        _git(["add", "."], td)
        _git(["commit", "-m", "x"], td)
        _git(["mv", "b2.txt", "b3.txt"], td)
        with open(os.path.join(td, "b3.txt"), "a") as f: f.write("y\n")
        _git(["add", "b3.txt"], td)
        with open(os.path.join(td, "c.txt"), "a") as f: f.write("y\n")
        # RM (2) + modified c.txt (1) = 3
        st = prov.git_state(td)
        T("git_state: RM + modified => dirty 3", st["dirty"] == "dirty 3", repr(st))
        # untracked-only clean (status uses --untracked-files=no)
    with tempfile.TemporaryDirectory() as td:
        scratch_git(["init"], td)
        scratch_git(["config", "user.email", "t@t.com"], td)
        scratch_git(["config", "user.name", "T"], td)
        with open(os.path.join(td, "a.txt"), "w") as f: f.write("a\n")
        _git(["add", "a.txt"], td)
        _git(["commit", "-m", "x"], td)
        with open(os.path.join(td, "untracked.txt"), "w") as f: f.write("u\n")
        st = prov.git_state(td)
        T("git_state: untracked-only => clean", st["dirty"] == "clean", repr(st))

    # copy entry C via stream (and real git if it reports one)
    T("dirty_count: C copy hand-built", prov.dirty_count(b"C  dst.txt\0src.txt\0") == 2)
    # try real copy status
    with tempfile.TemporaryDirectory() as td:
        scratch_git(["init"], td)
        scratch_git(["config", "user.email", "t@t.com"], td)
        scratch_git(["config", "user.name", "T"], td)
        with open(os.path.join(td, "a.txt"), "w") as f: f.write("same\n")
        _git(["add", "a.txt"], td)
        _git(["commit", "-m", "x"], td)
        # copy detection requires -C -C with status; our git_state uses default porcelain -z
        # so we just verify the parser handles a C stream; real copy may not show without -C flag.
        st = prov.git_state(td)
        T("git_state: clean baseline for copy repo", st["dirty"] == "clean", repr(st))

    # --- index bytes check (collect uses stat, no read) ---
    # We'll test collect/lasp_identity behavior via stubs/real files
    with tempfile.TemporaryDirectory() as td:
        p = os.path.join(td, "f.bin")
        with open(p, "wb") as f: f.write(b"hello world")
        h = prov.file_sha256(p)
        import hashlib
        T("file_sha256: matches hashlib", h == hashlib.sha256(b"hello world").hexdigest(), h)
        # multi-chunk (write > 1MiB)
        p2 = os.path.join(td, "big.bin")
        data = (b"abcdefghij" * 120000)  # 1.2MB
        with open(p2, "wb") as f: f.write(data)
        h2 = prov.file_sha256(p2)
        T("file_sha256: multi-chunk", h2 == hashlib.sha256(data).hexdigest(), "len=%d" % len(data))

    # --- grammar_digests ---
    with tempfile.TemporaryDirectory() as td:
        a = os.path.join(td, "a.toml")
        b = os.path.join(td, "b.toml")
        with open(a, "w") as f: f.write("[x]\n")
        with open(b, "w") as f: f.write("[y]\n")
        dig = prov.grammar_digests([a, b, a])  # unique
        T("grammar_digests: has both", a in dig and b in dig and len(dig) == 2, repr(dig.keys()))
        T("grammar_digests: deterministic", dig[a] == prov.file_sha256(a))

    # --- lasp_identity stubs ---
    # stub binary that prints version
    with tempfile.TemporaryDirectory() as td:
        stub = os.path.join(td, "lasp_stub")
        with open(stub, "w") as f:
            f.write("#!/bin/sh\nprintf 'lasp 0.13.0\\n'\n")
        os.chmod(stub, 0o755)
        ident = prov.lasp_identity(stub)
        T("lasp_identity: version", ident["version"] == "lasp 0.13.0", repr(ident))
        T("lasp_identity: has hash", isinstance(ident["binary_hash8"], str) and len(ident["binary_hash8"]) == 8, repr(ident))
        T("lasp_identity: has stat", ident.get("binary_stat") is not None, repr(ident))
        # empty version
        stub2 = os.path.join(td, "lasp_empty")
        with open(stub2, "w") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(stub2, 0o755)
        ident2 = prov.lasp_identity(stub2)
        T("lasp_identity: empty version => unknown", ident2["version"] == "unknown", repr(ident2))
        T("lasp_identity: empty version incomplete", ident2.get("incomplete") is True, repr(ident2))
        # nonzero rc
        stub3 = os.path.join(td, "lasp_fail")
        with open(stub3, "w") as f:
            f.write("#!/bin/sh\necho nope 1>&2\nexit 3\n")
        os.chmod(stub3, 0o755)
        try:
            prov.lasp_identity(stub3)
            T("lasp_identity: rc!=0 fatal", False, "no exception")
        except SystemExit as e:
            T("lasp_identity: rc!=0 fatal exit 2", e.code == 2)

    # --- collect config path rule ---
    with tempfile.TemporaryDirectory() as td:
        # inside top level
        cfgp = os.path.join(td, ".repomap.toml")
        with open(cfgp, "w") as f: f.write("grammars = []\n")
        fake_prov = {"commit": "abc", "dirty": "clean", "binary_version": "lasp 0.13.0",
                     "binary_hash8": "deadbeef", "grammar_count": 0, "grammar_hash8": "00000000"}
        c = prov.collect(fake_prov, cfgp, td)
        T("collect: config path relative inside root", c["config_path"] == ".repomap.toml", repr(c))
        T("collect: config hash present", len(c["config_hash8"]) == 8, repr(c))
        # outside root
        with tempfile.TemporaryDirectory() as td2:
            cfgp2 = os.path.join(td2, "other.toml")
            with open(cfgp2, "w") as f: f.write("grammars = []\n")
            c2 = prov.collect(fake_prov, cfgp2, td)
            T("collect: config path absolute outside root", os.path.isabs(c2["config_path"]), repr(c2))
        # no config
        c3 = prov.collect(fake_prov, None, td)
        T("collect: no config => none", c3["config_path"] == "none" and c3["config_hash8"] == "none", repr(c3))

    print("%d passed, %d failed" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
