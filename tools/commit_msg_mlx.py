#!/usr/bin/env python3
"""MLX backend of commit_msg.py: the only module that imports mlx.

Run by the interpreter that has mlx-lm (commit_msg.py --python). Reads one JSON request on stdin:
{"model": str, "messages": [{"role", "content"}...], "temperature": float, "max_tokens": int, "seed": int}
Writes the generated text on stdout and exits 0. On failure writes one line `error: ...` on stderr and exits 3.
"""
import json
import sys


def fail(msg):
    sys.stderr.write("error: %s\n" % msg.replace("\n", " "))
    sys.exit(3)


def main():
    try:
        req = json.load(sys.stdin)
    except ValueError as e:
        fail("bad request: %s" % e)
    try:
        import mlx.core as mx
        from mlx_lm import generate, load
        from mlx_lm.sample_utils import make_sampler
    except ImportError as e:
        fail("mlx-lm is not importable with %s (%s); run inside `nix develop` on aarch64-darwin or pass --python" % (sys.executable, e))
    try:
        model, tok = load(req["model"])
        text = tok.apply_chat_template(req["messages"], add_generation_prompt=True, tokenize=False)
        mx.random.seed(int(req.get("seed", 0)))
        sampler = make_sampler(temp=float(req["temperature"]))
        out = generate(model, tok, prompt=tok.encode(text, add_special_tokens=False),
                       max_tokens=int(req["max_tokens"]), sampler=sampler)
    except Exception as e:  # model missing, offline, out of memory: one line for the caller
        fail("%s: %s" % (type(e).__name__, str(e).strip()[:300]))
    sys.stdout.write(out)


if __name__ == "__main__":
    main()
