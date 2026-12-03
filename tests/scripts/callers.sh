#!/bin/sh
# callers.sh — transitive callers of a symbol, from one LASP cross-file query.
#
# Usage: tests/scripts/callers.sh [--exclude-tests] <symbol> <path> [lasp flags]
#        LASP=<binary> tests/scripts/callers.sh [--exclude-tests] <symbol> <path> ...
#
# Builds a name-based call graph from the events of one `lasp query '*'`
# run: each `call` is attributed to the innermost `function`/`pub_function`
# whose region (`start..@max(end, body_end)`) contains the call start, then the
# reverse graph is walked from <symbol>. Prints one `file:line name` per
# transitive caller definition site, then a summary of distinct names and sites.
#
# --exclude-tests drops events inside a `test` block, using
# tests/fixtures/grammars/zig_test_blocks.toml (Zig). Without it, test-local
# closures (all named `prop`) are conflated into one caller name.
#
# Name-based: same-name functions in different files are conflated, and
# method-style calls (`obj.m()`) count under the method name. A single-file
# target needs `-g`; a directory target uses `--grammar-dir` (or the default
# `.lasp/grammars`). Exit 2 on usage or tool failure.
set -e

exclude=0
if [ "${1:-}" = "--exclude-tests" ]; then
    exclude=1
    shift
fi

if [ "$#" -lt 2 ]; then
    echo "usage: $0 [--exclude-tests] <symbol> <path> [lasp flags]" >&2
    exit 2
fi

symbol=$1
target=$2
shift 2

BIN=${LASP:-zig-out/bin/lasp}
if [ ! -x "$BIN" ]; then
    echo "callers.sh: binary not found: $BIN" >&2
    exit 2
fi

events=$("$BIN" query '*' "$target" "$@" --jsonl) || exit 2

tests='[]'
if [ "$exclude" -eq 1 ]; then
    if [ -d "$target" ]; then
        tmp=$(mktemp -d)
        cp tests/fixtures/grammars/zig_test_blocks.toml "$tmp/"
        tests=$("$BIN" query '*' "$target" --grammar-dir "$tmp" --jsonl 2>/dev/null \
            | jq -s -c --arg target "$target" '[ .[] | select(.type == "test_block" or .type == "test_block_anon")
                         | { file: (.file // $target), start, end: (.body_end // .end) } ]') || tests='[]'
        rm -rf "$tmp"
    else
        tests=$("$BIN" query '*' "$target" -g tests/fixtures/grammars/zig_test_blocks.toml --jsonl 2>/dev/null \
            | jq -s -c --arg target "$target" '[ .[] | select(.type == "test_block" or .type == "test_block_anon")
                         | { file: (.file // $target), start, end: (.body_end // .end) } ]') || tests='[]'
    fi
fi

printf '%s\n' "$events" | jq -s -r --arg sym "$symbol" --arg target "$target" --argjson tests "$tests" '
    def in_test($e):
        [ $tests[] | select(.file == ($e.file // $target) and .start <= $e.start and $e.start < .end) ]
        | length > 0;
    [ .[] | . as $e | select(in_test($e) | not) ] as $ev
    | def fns:
        [ $ev[] | select(.type == "function" or .type == "pub_function")
          | { name: (.name // ""), file: (.file // $target), line, start, end,
              region: (if .body_end != null then ([.end, .body_end] | max) else .end end) }
          | select(.name != "") ];
    def calls:
        [ $ev[] | select(.type == "call")
          | { callee: (.callee // ""), file: (.file // $target), start, line }
          | select(.callee != "") ];
    fns as $f
    | [ calls[] as $call
        | ( [ $f[] | select(.file == $call.file and .start <= $call.start and $call.start < .region) ]
            | sort_by(.region - .start) | .[0].name ) as $caller
        | select($caller != null)
        | { from: $caller, to: $call.callee, file: $call.file, line: $call.line } ] as $edges
    | ( def rec($g; $s; $seen):
          if ($seen | index($s)) then []
          else
              ( [ $g[] | select(.to == $s) | .from ] ) as $cs
              | ( $cs + [ $cs[] as $x | rec($g; $x; $seen + [$s])[] ] )
          end;
        rec($edges; $sym; []) | unique ) as $names
    | ( [ $f[] | select(.name as $n | $names | index($n)) ] ) as $sites
    | ( $sites | map("\(.file):\(.line) \(.name)") | unique | .[] ),
      "callers of \($sym): \($names | length) name(s), \($sites | length) site(s)"
'