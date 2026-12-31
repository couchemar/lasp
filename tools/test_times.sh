#!/usr/bin/env bash
# Test-time report: where `zig build test` spends its time. Times each unit test
# from the progress lines of the test binary and each .feature file from a filtered
# run of the feature runner, then prints the slowest tests and the totals per module
# and per feature file.
# Usage: ./tools/test_times.sh [--top N] [--no-build] [--bin <unit-test-binary>] [--skip-features]
#        --top N           rows in the slowest-tests table (default 20, a positive integer)
#        --no-build        reuse the binaries under zig-out/test-bin; without it the script
#                          runs `zig build test-bin` first (installs both binaries, runs no test)
#        --bin <path>      the unit-test binary (default zig-out/test-bin/lasp-tests)
#        --skip-features   skip the per-feature-file section
#        --help            this text
# Run from the repository root. Not part of `zig build test`. A report, not a gate.
#
# Method. The unit-test binary runs without `--listen`, so the default test runner
# prints `N/M <name>...` before each test and `OK` after it. The script stamps the
# moment each `N/M <name>...` text arrives; a test's time is the gap to the next such
# stamp (the last test: to the end of the process). Lines that are not progress lines
# (test output, leak reports) are not timed and are counted in a footer. A test whose
# status is not OK keeps its status in the table. The module of a test is the text
# before `.test.` in its name, else the first dot-separated segment. Each feature file
# runs in its own process of the feature binary with LASP_FEATURE=/<file>, and an
# unfiltered run is timed once as the `all` row; the per-file Scenario counts are
# checked against it.
#
# Limits. Times are wall times and include machine load (the header prints the load
# average). A gap includes runner overhead and output flushing. A property test is one
# row, not one per iteration. A feature row is a separate process, so it includes
# process start and test setup. A run takes about as long as `zig build test`.
#
# Exit codes: 0 report printed (also when a test binary fails: its status is printed),
# 2 usage error, missing tool or binary, or a failed build, 130 interrupted.
set -u
TOP=20
BUILD=1
UNIT_BIN="zig-out/test-bin/lasp-tests"
FEATURE_BIN="zig-out/test-bin/lasp-feature-tests"
FEATURES=1
usage() { sed -n '2,/^# Exit codes/{ /^# Exit codes/d; s/^# \{0,1\}//; p; }' "$0"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --top)
      [ $# -ge 2 ] || { echo "error: --top needs a positive integer" >&2; exit 2; }
      TOP="$2"; shift ;;
    --top=*) TOP="${1#--top=}" ;;
    --no-build) BUILD=0 ;;
    --bin)
      [ $# -ge 2 ] || { echo "error: --bin needs a path" >&2; exit 2; }
      UNIT_BIN="$2"; shift ;;
    --bin=*) UNIT_BIN="${1#--bin=}" ;;
    --skip-features) FEATURES=0 ;;
    *) echo "error: unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
case "$TOP" in
  ''|*[!0-9]*) echo "error: --top needs a positive integer" >&2; exit 2 ;;
esac
[ "$TOP" -ge 1 ] || { echo "error: --top needs a positive integer" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found on PATH" >&2; exit 2; }
if [ "$BUILD" -eq 1 ]; then
  command -v zig >/dev/null 2>&1 || { echo "error: zig not found on PATH" >&2; exit 2; }
  if ! zig build test-bin >/tmp/test_times_build.$$ 2>&1; then
    cat /tmp/test_times_build.$$ >&2
    rm -f /tmp/test_times_build.$$
    echo "error: zig build test-bin failed" >&2
    exit 2
  fi
  rm -f /tmp/test_times_build.$$
fi
if [ ! -x "$UNIT_BIN" ]; then
  echo "error: unit-test binary not found or not executable: $UNIT_BIN (run without --no-build)" >&2
  exit 2
fi
if [ "$FEATURES" -eq 1 ] && [ ! -x "$FEATURE_BIN" ]; then
  echo "error: feature-test binary not found or not executable: $FEATURE_BIN (run without --no-build)" >&2
  exit 2
fi
export TOP UNIT_BIN FEATURE_BIN FEATURES
exec python3 - <<'PY'
import glob, os, re, subprocess, sys, time

TOP = int(os.environ["TOP"])
UNIT_BIN = os.environ["UNIT_BIN"]
FEATURE_BIN = os.environ["FEATURE_BIN"]
WITH_FEATURES = os.environ["FEATURES"] == "1"

START = re.compile(r"^(\d+)/(\d+) (.+?)\.\.\.(.*)$")
STATUS = re.compile(r"^(OK|SKIP|FAIL.*)$")
FEATURES_LINE = re.compile(r"^features: (\d+) passed, (\d+) failed, (\d+) load errors$", re.M)


def module_of(name):
    if ".test." in name:
        return name.split(".test.", 1)[0]
    return name.split(".", 1)[0]


def parse_progress(line):
    """Returns (index, total, name, rest) for a progress line, else None."""
    m = START.match(line)
    if not m:
        return None
    return int(m.group(1)), int(m.group(2)), m.group(3), m.group(4)


def run_unit_tests():
    """Runs the unit-test binary and returns (rows, skipped_lines, exit_code, seconds)."""
    t0 = time.monotonic()
    proc = subprocess.Popen([UNIT_BIN], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    fd = proc.stderr.fileno()
    stamps = []  # (index, name, stamp)
    status = {}
    seen = set()
    skipped = 0
    current = None
    pending = b""
    try:
        while True:
            chunk = os.read(fd, 65536)
            now = time.monotonic()
            if not chunk:
                break
            pending += chunk
            lines = pending.split(b"\n")
            pending = lines.pop()
            # The text of a progress line has no newline until the test ends, so a
            # trailing partial line that already shows `N/M name...` starts a test.
            for part, complete in [(l, True) for l in lines] + [(pending, False)]:
                text = part.decode("utf-8", "replace")
                hit = parse_progress(text)
                if hit:
                    idx, _total, name, text = hit
                    if idx not in seen:
                        seen.add(idx)
                        stamps.append((idx, name, now))
                        status[idx] = "OK"
                    current = idx
                if not complete:
                    continue
                word = text.strip()
                if STATUS.match(word) and current is not None:
                    status[current] = word
                elif word:
                    skipped += 1
    except KeyboardInterrupt:
        proc.terminate()
        proc.wait()
        raise
    end = time.monotonic()
    code = proc.wait()
    rows = []
    for i, (idx, name, stamp) in enumerate(stamps):
        nxt = stamps[i + 1][2] if i + 1 < len(stamps) else end
        rows.append((nxt - stamp, module_of(name), name, status.get(idx, "OK")))
    return rows, skipped, code, end - t0


def run_feature(filter_text):
    env = dict(os.environ)
    if filter_text is None:
        env.pop("LASP_FEATURE", None)
    else:
        env["LASP_FEATURE"] = filter_text
    t0 = time.monotonic()
    proc = subprocess.run([FEATURE_BIN], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
    elapsed = time.monotonic() - t0
    text = proc.stderr.decode("utf-8", "replace")
    m = FEATURES_LINE.search(text)
    counts = tuple(int(x) for x in m.groups()) if m else None
    return elapsed, counts, proc.returncode


def table(title, header, rows):
    print(f"== {title} ==")
    print(header)
    for row in rows:
        print(row)
    print()


def main():
    load = os.popen("uptime").read().strip()
    rev = os.popen("git rev-parse --short HEAD 2>/dev/null").read().strip() or "unknown"
    print(f"test-time report {time.strftime('%Y-%m-%dT%H:%M:%S%z')} rev {rev}")
    print(f"load: {load}")
    print()

    rows, skipped, code, total = run_unit_tests()
    rows.sort(key=lambda r: (-r[0], r[2]))
    table(
        f"Slowest tests (top {TOP})",
        "seconds  module  test",
        [f"{s:8.3f}  {mod}  {name}" + ("" if st == "OK" else f"  [{st}]") for s, mod, name, st in rows[:TOP]],
    )
    per_module = {}
    for s, mod, _name, _st in rows:
        sec, cnt = per_module.get(mod, (0.0, 0))
        per_module[mod] = (sec + s, cnt + 1)
    table(
        "Per module (seconds, tests)",
        "seconds  tests  module",
        [f"{sec:8.3f}  {cnt:5d}  {mod}" for mod, (sec, cnt) in sorted(per_module.items(), key=lambda kv: (-kv[1][0], kv[0]))],
    )
    print(f"unit tests: {len(rows)} timed, {skipped} other lines skipped, exit status {code}, {total:.1f} s wall")
    print()

    if WITH_FEATURES:
        files = sorted(glob.glob("tests/features/**/*.feature", recursive=True))
        feature_rows = []
        for path in files:
            rel = path[len("tests/features/"):]
            elapsed, counts, rc = run_feature("/" + rel)
            feature_rows.append((elapsed, rel, counts, rc))
        feature_rows.sort(key=lambda r: (-r[0], r[1]))
        lines = []
        for elapsed, rel, counts, rc in feature_rows:
            n = "?" if counts is None else str(counts[0] + counts[1])
            note = "" if rc == 0 else f"  [exit {rc}]"
            lines.append(f"{elapsed:8.3f}  {n:>9}  {rel}{note}")
        table("Per feature file (seconds, scenarios)", "seconds  scenarios  file", lines)
        elapsed, counts, rc = run_feature(None)
        all_n = "?" if counts is None else str(counts[0] + counts[1])
        print(f"all feature files in one run: {elapsed:.3f} s, {all_n} scenarios, exit status {rc}")
        summed = sum((c[0] + c[1]) for _e, _r, c, _rc in feature_rows if c is not None)
        if counts is not None and summed != counts[0] + counts[1]:
            names = ", ".join(r for _e, r, c, _rc in feature_rows if c is None or c[0] + c[1] == 0)
            print(f"warning: per-file scenario counts sum to {summed}, the unfiltered run has {counts[0] + counts[1]}"
                  + (f" (check: {names})" if names else ""))


try:
    main()
except KeyboardInterrupt:
    sys.exit(130)
PY
