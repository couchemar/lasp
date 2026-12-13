# LASP Testing Guide
Tests verify structural correctness: the parser's output must faithfully represent the patterns present in the input. Commands (`zig build test`, `zig build features`) are in `AGENTS.md`; the `.feature` vocabulary is in `AGENT_USAGE.md`.

## Where tests live
- Tests for a module go in a sibling `<module>_test.zig`; shared builders go in `<module>_test_helpers.zig`. A `_test_helpers` module is never imported by the production module it serves.
- Some modules still hold inline `test` blocks (see `backlog.md`). Keep new tests in siblings.
- `main.zig` is the single test module root (see `build.zig`). Its unnamed test blocks (`refAllDecls` plus explicit `_ = @import(...)` lines, including `main_test.zig` and each `*_test.zig`) discover tests. A new `*_test.zig` must be registered there, or `zig build test` silently skips it.
- CLI integration tests (spawning `lasp`, `Sandbox` temp dirs) live in `src/main_test.zig`. Shared fixtures (`Sandbox`, `runLasp*`, `makeParseDirFixture`, ...) live in `src/test_support.zig`.
- Black-box CLI behavior belongs in `tests/features/*.feature`, one file per command. Scenarios never write files. Tests that write files, close a pipe early (EPIPE), pass an argument with a space, need an absolute path, or loop over many generated grammars stay in Zig.
- Zig 0.16: `std.testing.io` provides an `Io` instance. API patterns are in `zig-conventions.md`.
- Test edge cases: empty input, single token, unclosed delimiters, incomplete patterns, malformed grammars.

## Property-Based Testing with Minish
`minish` drives property tests, written in the module's `*_test.zig`. Tag each with `Feature: <feature-name>, Property N: <description>`.
```zig
const minish = @import("minish");
const gen = minish.gen;

gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha })
gen.boolean()
gen.intRange(u8, 0, 10)
gen.tuple2(bool, []const u8, gen.boolean(), gen.string(...))
gen.tuple3(bool, []const u8, []const u8, gen.boolean(), gen.string(...), gen.string(...))

test "property: my property" {
    const str_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, str_gen, struct {
        fn prop(value: []const u8) !void {
            // assertions here
        }
    }.prop, .{ .num_runs = 100 });
}
```

## Correctness properties
1. **Determinism**: same input + same grammar gives identical output.
2. **Linearity**: parse time scales linearly with token count.
3. **Completeness**: every grammar pattern that appears in the input at an automaton reset boundary (State 0) produces an event.
4. **No false positives**: events are emitted only when the full pattern sequence matches.
5. **Position accuracy**: event start/end reference source byte offsets.
6. **Confidence bounds**: all confidence scores are in [0.0, 1.0].
7. **Graceful degradation**: incomplete or malformed input never crashes; it yields partial results or empty output.
8. **Relaxed match monotonicity**: a relaxed keyword match has lower confidence than a full match.
9. **Optional element monotonicity**: all elements present gives confidence at least that of any with some absent.
10. **Competing pattern correctness**: highest confidence wins, with tiebreakers.
11. **Noise penalty bounded**: capped at `max_noise_penalty`, monotonically decreasing with noise count.
12. **Round-trip preservation**: format then parse yields an equivalent `Grammar` for all valid inputs.
13. **Constraint rejection**: the unified constraint system rejects matches when depth-0 (capture value), depth-1 (preceding token) or depth-2..N (lookback) constraints match.

## Test data
- `tests/fixtures/`: sample sources (`sample.zig`, `sample.erl`, `test_cli.zig`, ...), sample inputs per feature (`*_sample.txt`), directory cases (`dir_*`, `cwd/<case>/.lasp/grammars`, `grammars_*`).
- `tests/fixtures/grammars/`: test grammars, including intentionally invalid ones (`malformed.toml`, `invalid_position.toml`, `bad_prior.toml`).
- `examples/grammars/`: shipped `zig.toml`, `erlang.toml`.
- Include intentionally broken or partial code for robustness tests, and grammars crafted for edge cases.
