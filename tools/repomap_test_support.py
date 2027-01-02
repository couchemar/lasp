#!/usr/bin/env python3
"""Shared helpers for the repomap Python test files."""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

_CACHE_DIR = None


def _cache_dir():
    global _CACHE_DIR
    if _CACHE_DIR is None:
        _CACHE_DIR = tempfile.mkdtemp(prefix="repomap-test-cache-")
    return _CACHE_DIR


def _apply_extra(env, extra_env):
    if extra_env:
        for k, v in extra_env.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v


def _clean_git_env(extra_env=None, cache_dir=None):
    env = os.environ.copy()
    if cache_dir is not None:
        env["REPOMAP_CACHE_DIR"] = cache_dir
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    env["GIT_AUTHOR_NAME"] = "T"
    env["GIT_AUTHOR_EMAIL"] = "t@t.com"
    env["GIT_COMMITTER_NAME"] = "T"
    env["GIT_COMMITTER_EMAIL"] = "t@t.com"
    _apply_extra(env, extra_env)
    return env


def tool_env(extra_env=None):
    return _clean_git_env(extra_env, cache_dir=_cache_dir())


def run_tool(args, cwd=None, extra_env=None):
    return subprocess.run([sys.executable, os.path.join(HERE, "repomap.py")] + list(args),
                          cwd=cwd, capture_output=True, text=True, env=tool_env(extra_env))


def scratch_git(args, cwd, extra_env=None):
    return subprocess.run(["git"] + list(args), cwd=cwd, capture_output=True, text=True,
                          env=_clean_git_env(extra_env))
