#!/usr/bin/env python3
"""Static embedding for repomap (stage 4). Only module importing numpy/tokenizers/safetensors."""
import hashlib
import json
import os
import urllib.request

MODEL_ID = "minishlab/blink-code-16M"
MODEL_REV = "7cdb353564dc53be1fb7e039f4bb9ad793cec015"
FILES = {
    "model.safetensors": (64000088, "0ed06d11fb406a1292d0d06841742dc67292879edc25154217e29e546c901248"),
    "tokenizer.json": (1565224, "e045b2a8f3fefb32d2a3e3a0b50ef7c9bfa019387513d80cbb17bc4368d964d1"),
    "config.json": (89, "38526cfc629dd36c9eec41977ff6dcbf54f6f6da65bae8921c0acdaa4f7af6de"),
}
_DEFAULT_DIR_SUFFIX = "blink-code-16M-7cdb3535"


def model_dir(cfg=None, env=None):
    if env is None:
        env = os.environ
    override = env.get("REPOMAP_MODEL_DIR")
    if override:
        return override
    cfg_model = getattr(cfg, "model_dir", None) if cfg is not None else None
    if cfg_model:
        # config model_dir is a parent directory
        base = cfg_model
        # the caller resolves a relative config path against the top-level directory
        return os.path.join(base, _DEFAULT_DIR_SUFFIX)
    xdg = env.get("XDG_CACHE_HOME")
    if not xdg:
        xdg = os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(xdg, "repomap", "models", _DEFAULT_DIR_SUFFIX)


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _die(msg):
    raise SystemExit("error: " + msg)


class ModelAbsent(Exception):
    def __init__(self, model_dir_path):
        self.model_dir_path = model_dir_path
        super().__init__("model not found in %s: run repomap.sh embed --fetch-model" % model_dir_path)


class ModelCorrupt(Exception):
    def __init__(self, name):
        self.name = name
        super().__init__("model file corrupt: %s (run embed --fetch-model)" % name)


def _verified_path(dest):
    return os.path.join(dest, ".verified")


def _read_verified(dest):
    p = _verified_path(dest)
    try:
        with open(p, "r") as f:
            return f.read().strip()
    except OSError:
        return None


def _write_verified(dest):
    with open(_verified_path(dest), "w") as f:
        f.write(MODEL_REV + "\n")


def load(dest):
    """Load model from dest. Raises ModelAbsent or SystemExit on corrupt."""
    # check files exist
    for name in FILES:
        if not os.path.exists(os.path.join(dest, name)):
            raise ModelAbsent(dest)
    verified = _read_verified(dest)
    if verified == MODEL_REV:
        # check sizes only
        for name, (size, _sha) in FILES.items():
            p = os.path.join(dest, name)
            try:
                actual = os.path.getsize(p)
            except OSError:
                raise ModelAbsent(dest)
            if actual != size:
                _die("model file corrupt: %s (run embed --fetch-model)" % name)
    else:
        # hash all three files, then write verified
        for name, (_size, expected_sha) in FILES.items():
            p = os.path.join(dest, name)
            actual = _sha256(p)
            if actual != expected_sha:
                _die("model file corrupt: %s (run embed --fetch-model)" % name)
        os.makedirs(dest, exist_ok=True)
        _write_verified(dest)
    return StaticModel(dest)


def _read_max_length(tokenizer_path):
    try:
        with open(tokenizer_path, "r") as f:
            data = json.load(f)
        trunc = data.get("truncation") or {}
        ml = trunc.get("max_length")
        if isinstance(ml, int) and ml > 0:
            return ml
    except Exception:
        pass
    return 8192


class StaticModel:
    def __init__(self, dest):
        import numpy as np
        from tokenizers import Tokenizer
        from safetensors import safe_open

        self.dest = dest
        self.tokenizer = Tokenizer.from_file(os.path.join(dest, "tokenizer.json"))
        self.max_length = _read_max_length(os.path.join(dest, "tokenizer.json"))
        with safe_open(os.path.join(dest, "model.safetensors"), framework="np") as f:
            self.embeddings = f.get_tensor("embeddings").astype(np.float32)
        self.dim = int(self.embeddings.shape[1]) if len(self.embeddings.shape) == 2 else 0

    def encode(self, texts):
        import numpy as np
        if not texts:
            return np.zeros((0, self.dim), dtype=np.float32)
        encs = self.tokenizer.encode_batch(list(texts), add_special_tokens=False)
        out = np.zeros((len(texts), self.dim), dtype=np.float32)
        for i, enc in enumerate(encs):
            ids = list(enc.ids)[:self.max_length]
            if not ids:
                continue
            vec = self.embeddings[ids].mean(axis=0).astype(np.float32)
            norm = np.linalg.norm(vec)
            if norm > 0:
                vec = vec / norm
            out[i] = vec
        return out


def fetch_model(dest, progress=None):
    """Download the model files. Raises SystemExit on failure.

    Every file is downloaded and verified into a .part file first; the files
    are renamed into place only after all of them passed. On any failure the
    .part files are removed and files from an earlier download stay as they were."""
    os.makedirs(dest, exist_ok=True)
    parts = {}

    def drop_parts():
        for part in parts.values():
            try:
                os.remove(part)
            except OSError:
                pass

    for name, (_size, expected_sha) in FILES.items():
        url = "https://huggingface.co/%s/resolve/%s/%s" % (MODEL_ID, MODEL_REV, name)
        part = os.path.join(dest, name + ".part")
        parts[name] = part
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "repomap"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                if resp.status != 200:
                    raise RuntimeError("HTTP %s" % resp.status)
                with open(part, "wb") as f:
                    while True:
                        chunk = resp.read(1024 * 1024)
                        if not chunk:
                            break
                        f.write(chunk)
        except Exception as e:
            drop_parts()
            _die("download failed: %s: %s" % (url, e))
        if _sha256(part) != expected_sha:
            drop_parts()
            _die("sha256 mismatch for %s" % name)
    renamed = []
    try:
        for name, part in parts.items():
            os.replace(part, os.path.join(dest, name))
            renamed.append(os.path.join(dest, name))
        _write_verified(dest)
    except OSError as e:
        drop_parts()
        for path in renamed:
            try:
                os.remove(path)
            except OSError:
                pass
        _die("cannot install model files: %s" % e)
    return dest
