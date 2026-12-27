"""Provenance collection for repomap reports (stdlib only)."""
import hashlib
import os
import subprocess
import sys


def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def grammar_digests(paths):
    out = {}
    for p in paths:
        if p in out:
            continue
        out[p] = file_sha256(p)
    return out


def _grammar_digest_value(digests, root):
    items = []
    for path, sha in digests.items():
        try:
            rel = os.path.relpath(path, root)
        except Exception:
            rel = path
        if rel.startswith(".."):
            disp = path
        else:
            disp = rel
        items.append((disp, sha))
    items.sort()
    h = hashlib.sha256()
    for disp, sha in items:
        h.update((disp + "\0" + sha + "\n").encode("utf-8"))
    return h.hexdigest()[:8]


def lasp_identity(lasp):
    cmd = [lasp, "--version"]
    try:
        p = subprocess.run(cmd, capture_output=True)
    except OSError as e:
        raise SystemExit("error: command failed (exit 2): %s" % " ".join(cmd))
    if p.returncode != 0:
        msg = p.stderr.decode("utf-8", "replace").strip()
        if msg:
            print(msg, file=sys.stderr)
        print("error: command failed (exit %d): %s" % (p.returncode, " ".join(cmd)), file=sys.stderr)
        raise SystemExit(2)
    out = p.stdout.decode("utf-8", "replace")
    line = ""
    for l in out.split("\n"):
        if l.strip():
            line = l.strip()
            break
    version = line if line else "unknown"
    # hash binary file
    binary_hash8 = "unknown"
    binary_sha256 = None
    binary_stat = None
    try:
        binary_sha256 = file_sha256(lasp)
        binary_hash8 = binary_sha256[:8]
        st = os.stat(lasp)
        binary_stat = (st.st_size, st.st_mtime_ns, st.st_ino)
    except OSError:
        binary_hash8 = "unknown"
        binary_sha256 = None
        binary_stat = None
    incomplete = (version == "unknown" or binary_hash8 == "unknown")
    # replace ; in version for render safety
    version = version.replace(";", ",")
    return {
        "version": version,
        "binary_hash8": binary_hash8,
        "binary_sha256": binary_sha256,
        "binary_stat": binary_stat,
        "incomplete": incomplete,
    }


def dirty_count(status_bytes):
    if not status_bytes:
        return 0
    parts = status_bytes.split(b"\0")
    if parts and parts[-1] == b"":
        parts = parts[:-1]
    i = 0
    n = 0
    while i < len(parts):
        tok = parts[i]
        if not tok:
            i += 1
            continue
        xy = tok[:2]
        # decode safely
        try:
            xy_s = xy.decode("utf-8", "replace")
        except Exception:
            xy_s = "??"
        x = xy_s[0] if len(xy_s) > 0 else " "
        y = xy_s[1] if len(xy_s) > 1 else " "
        if x in ("R", "C") or y in ("R", "C"):
            # next token is origin path
            n += 2
            i += 2
        else:
            n += 1
            i += 1
    return n


def git_state(root):
    # commit
    try:
        p = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=root, capture_output=True)
    except OSError:
        p = None
    if p is None or p.returncode != 0:
        commit = "none"
    else:
        commit = p.stdout.decode("utf-8", "replace").strip() or "none"
    # dirty
    env = os.environ.copy()
    env["GIT_OPTIONAL_LOCKS"] = "0"
    try:
        p2 = subprocess.run(["git", "status", "--porcelain=v1", "-z", "--untracked-files=no"],
                            cwd=root, capture_output=True, env=env)
    except OSError:
        p2 = None
    if p2 is None or p2.returncode != 0:
        dirty = "unknown"
    else:
        n = dirty_count(p2.stdout)
        dirty = "clean" if n == 0 else ("dirty %d" % n)
    return {"commit": commit, "dirty": dirty}


def collect(identity, config_path, root):
    prov = {}
    prov.update(identity)
    # config
    if config_path is None or not os.path.exists(config_path):
        prov["config_path"] = "none"
        prov["config_hash8"] = "none"
    else:
        try:
            rel = os.path.relpath(config_path, root)
        except Exception:
            rel = config_path
        if rel.startswith("..") or os.path.isabs(rel):
            # outside root => absolute
            disp = os.path.abspath(config_path)
        else:
            disp = rel
        prov["config_path"] = disp
        try:
            prov["config_hash8"] = file_sha256(config_path)[:8]
        except OSError:
            prov["config_hash8"] = "unknown"
    return prov


def render(prov, model_field=None):
    parts = []
    parts.append("commit %s %s" % (prov.get("commit", "none"), prov.get("dirty", "unknown")))
    bv = str(prov.get("binary_version", "unknown")).replace(";", ",")
    parts.append("binary %s %s" % (bv, prov.get("binary_hash8", "unknown")))
    parts.append("config %s %s" % (prov.get("config_path", "none"), prov.get("config_hash8", "none")))
    parts.append("grammars %s %s" % (prov.get("grammar_count", 0), prov.get("grammar_hash8", "00000000")))
    line = "# built from: " + "; ".join(parts)
    if model_field is not None:
        line += "; model " + str(model_field)
    return line
