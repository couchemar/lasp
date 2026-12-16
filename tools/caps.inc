# The one place for verification artifact caps (docs/testing.md
# "Verification budget"). Sourced by tools/alloy_instances.sh,
# tools/quint_traces.sh and tools/gates.sh; read by src/caps_test.zig.
QUINT_TRACES_CAP=1048576
ALLOY_INSTANCES_CAP=524288
CAP_WARN_PERCENT=80
# Stated time budget of the default tier (seconds, the sum of its checks'
# wall times). tools/gates.sh lists an overrun under "Over budget" in the
# record; it is a finding, never a failure.
DEFAULT_TIER_BUDGET_SECONDS=240

# cap_line <name> <dir> <cap>
# Prints: cap <name> bytes=<n> cap=<c> percent=<p.p> status=ok|warn|fail
# Exit 0 for ok/warn, 1 for fail, 2 when the directory is missing.
cap_line() {
    local name="$1" dir="$2" cap="$3"
    if [ ! -d "$dir" ]; then
        echo "error: cap directory not found: $dir"
        return 2
    fi
    local bytes percent status
    bytes="$(find "$dir" -type f -exec cat {} + 2>/dev/null | wc -c | tr -d ' ')"
    percent="$(awk -v b="$bytes" -v c="$cap" 'BEGIN { printf "%.1f", (c > 0) ? b * 100 / c : 0 }')"
    status="$(awk -v b="$bytes" -v c="$cap" -v w="$CAP_WARN_PERCENT" 'BEGIN { pct = (c > 0) ? b * 100 / c : 0; if (b > c) print "fail"; else if (pct >= w) print "warn"; else print "ok" }')"
    echo "cap $name bytes=$bytes cap=$cap percent=$percent status=$status"
    [ "$status" != "fail" ]
}
