# LASP Testing Guide
Tests verify structural correctness: the parser's output must faithfully represent the patterns present in the input. Commands (`zig build test`, `zig build features`) are in `AGENTS.md`; the `.feature` vocabulary is in `AGENT_USAGE.md`.

## Where tests live
- Tests for a module go in a sibling `<module>_test.zig`; shared builders go in `<module>_test_helpers.zig`. A `_test_helpers` module is never imported by the production module it serves.
- Some modules still hold inline `test` blocks (see `backlog.md`). Keep new tests in siblings.
- `main.zig` is the single test module root (see `build.zig`). Its unnamed test blocks (`refAllDecls` plus explicit `_ = @import(...)` lines, including `main_test.zig` and each `*_test.zig`) discover tests. A new `*_test.zig` must be registered there; `src/test_registration_test.zig` enforces it in `zig build test` and fails naming the missing import.
- CLI integration tests (spawning `lasp`, `Sandbox` temp dirs) live in `src/main_test.zig`. Shared fixtures (`Sandbox`, `runLasp*`, `makeParseDirFixture`, ...) live in `src/test_support.zig`.
- Running one test or Scenario: `zig build test -Dtest-filter=<text>` (repeatable; the test name contains the text, in any imported test file) and `zig build features -Dfeature=<text> -Dscenario=<text>`. The features step passes the two values to the runner as `LASP_FEATURE` and `LASP_SCENARIO`; `runFeatureDir` in `src/main_test.zig` skips the other files and Scenarios, and a filter that selects no Scenario is a load error. `zig build test` never reads those variables. A filtered run is for iteration; the unfiltered `zig build test` is the gate.
- Black-box CLI behavior belongs in `tests/features/*.feature`, one file per command. Scenarios never write tracked files: the input files a scenario needs can be inline files (`Given a file "<name>" with:` plus a docstring), which the runner writes into a per-scenario scratch directory and removes afterwards, and `[ROOT]` names repository files by absolute path. Tests that observe files after the run, close a pipe early (EPIPE), pass an argument with a space, or loop over many generated grammars stay in Zig.
- Fixture migration is lazy: a change that touches a scenario may move its single-use fixture inline. Do not bulk-migrate, and keep a fixture that something else still names.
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
2. **Linearity**: parse time scales linearly with token count. Work counters (`ScanStats`) are the gate, not timing: `step_visits <= (L + 2) * N` with `L` the longest pattern sequence, linear growth per doubling, and an adversarial input that really rewinds (`rewinds > 0`).
3. **Completeness**: every grammar pattern whose match starts at a token that no earlier emitted full event covers (and no span capture of a failed attempt consumed) produces an event, also when it starts inside a failed attempt or behind a rejected shorter terminal. `tests/alloy/engine_cursor.als` states the rule and its pinned instances replay against the engine.
4. **No false positives**: events are emitted only when the full pattern sequence matches.
5. **Position accuracy**: event start/end reference source byte offsets.
6. **Confidence bounds**: all confidence scores are in [0.0, 1.0].
7. **Graceful degradation**: incomplete or malformed input never crashes; it yields partial results or empty output.
8. **Relaxed match monotonicity**: a relaxed keyword match has lower confidence than a full match.
9. **Optional element monotonicity**: all elements present gives confidence at least that of any with some absent.
10. **Competing pattern correctness**: highest confidence wins, with tiebreakers.
11. **Floor and partial rule**: the derived floor never exceeds the cap, never drops an admissible prefix at exact quality, and an explicit `min_confidence` wins; modeled in `tests/quint/floor.qnt` and replayed by `src/parser/floor_replay_test.zig`.
12. **Round-trip preservation**: format then parse yields an equivalent `Grammar` for all valid inputs. The printer is test support (`src/grammar/grammar_print_test_helpers.zig`), not production code.
13. **Constraint rejection**: the unified constraint system rejects matches when depth-0 (capture value), depth-1 (preceding token) or depth-2..N (lookback) constraints match.

## Test data
- `tests/fixtures/`: sample sources (`sample.zig`, `sample.erl`, `test_cli.zig`, ...), sample inputs per feature (`*_sample.txt`), directory cases (`dir_*`, `cwd/<case>/.lasp/grammars`, `grammars_*`).
- `tests/fixtures/grammars/`: test grammars, including intentionally invalid ones (`malformed.toml`, `invalid_position.toml`, `bad_prior.toml`).
- `examples/grammars/`: shipped `zig.toml`, `erlang.toml`.
- Include intentionally broken or partial code for robustness tests, and grammars crafted for edge cases.
- A small source or grammar used by one scenario can live in the scenario as an inline file instead of under `tests/fixtures/` (`AGENT_USAGE.md`, "Inline files, scratch directory and `[ROOT]`").

## Verification budget

One command runs the gate table and writes the record (JSON + Markdown +
per-check logs under `.gates/`): `tools/gates.sh` (catalog:
`tools/gates.catalog`; `--list` is exact). Cite a result as the record path
plus its Tree_Id, never retyped; a result for another Tree_Id is stale
(`tools/gates.sh --verify <record.json>`). Numbers below are stated budgets,
not measurements; measured times live in the records (`tools/gates.sh
--only <id>` re-reads one check).

| Layer | What it gates | Cost |
|---|---|---|
| `.feature` scenarios + unit/property tests (`zig build test`) | CLI behavior and contracts | the default tier's bulk; see the record |
| Quint models + replay | region decision logic | cheap checks are gates; see `tools/gates.sh --models` |
| Alloy models + replay | structural invariants | per-model forms below |
| Report scripts (`tools/*.sh` reports) | nothing (advisory) | `--reports` tier |

**One form per law.** A law gets one executable form: a model plus replay
when it has interacting thresholds, precedence rules, or relates two runs;
a minish property when a brute-force reference implementation is the oracle;
both only when the property cites the model law by name. A law that only
restates a minish property or a definition is dropped, not modeled. Each
law has a Mutant; a Witness is an example, not a law.

**Caps.** Stored artifacts are capped in exactly one file, `tools/caps.inc`
(Quint traces and Alloy instances). Warn at `CAP_WARN_PERCENT`, fail above
100%. At warn: do not add a model or raise a trace count; first regenerate
with fewer traces, raise the cap by a reviewed number in `tools/caps.inc`,
or retire a trace set whose law has a minish property. A cap is never raised
in the same change that crosses it without a line in the notes saying why.
Read current usage with `tools/gates.sh --only caps` (this section states no
usage numbers).

**Time.** The default run's stated budget is 4 minutes, set in one place
(`DEFAULT_TIER_BUDGET_SECONDS` in `tools/caps.inc`) and compared with the sum
of the default checks' wall times; a single gate over 10 minutes must have a
per-model or per-command form (the catalog's `limit_seconds` column). Either
overrun is listed under "Over budget" in the record, a finding and never a
failure by itself. A partial run (`--only`, or a skipped default check) does
not compare the default tier.

**Gate or report.** A check is a gate when it needs no tool outside `zig`,
`git` and `python3`, or when it is cheap and guards a stored artifact the
suite replays (traces, instances). It is a report when it needs Quint, Alloy
or Java and is slow, or when it measures rather than decides. `zig build
test` never needs Quint, Alloy, Java or Node.

**Per-model runs.** After editing `tests/alloy/<m>.als`:
`tools/alloy_check.sh tests/alloy/<m>.als` and, when `<m>` has pinned
commands, `tools/alloy_instances.sh --check --model <m>`. After editing a
Quint model: `tools/quint_check.sh` and `tools/quint_traces.sh --check`.
The 14 UNSAT law proofs of `token_vocab.als` are a report, run in the
background when that model changes; its Mutants and Witnesses take seconds
(`tools/alloy_check.sh --command 'Mutant*' tests/alloy/token_vocab.als`).

## Model ownership

A Zig declaration names the model that states its law with a marker: one
doc-comment line holding nothing else.

```text
@alloy_model tests/alloy/<name>.als
@alloy_model tests/alloy/<name>.als#<command>
@quint_model tests/quint/<name>.qnt
@quint_model tests/quint/<name>.qnt#<invariant>
```

A `//!` marker belongs to the file, a `///` marker to the function LASP
attaches the doc to. Without `#` the marker names every command (Alloy) or
every row (Quint) of the model; with `#` one Alloy command, or every Quint row
of that invariant (a law and the Mutant that must violate it run together).
A doc line that starts with `@alloy_model` or `@quint_model` but is not that
exact form (one space before the ref, nothing after) is a broken
`malformed marker`; a marker word mid-sentence is not a marker.
`tools/models.sh` reads markers only from LASP's `doc` fields and `module_doc`
tokens, so a string holding the same text is not a marker.

A marker is a relationship, not a proof: it says which model to run after
changing the declaration. The replay test in `zig build test` stays the gate.

- `tools/models.sh list --all|<target>` prints the markers of a file
  (`<path>`) or of one declaration (`<path>::<name>`, `<path>:<line>::<name>`);
  a declaration target shows the file's markers separately and does not
  inherit them.
- `tools/models.sh audit` prints every model with its class (`marked`,
  `unmarked`, `global` for `architecture.als`, `shared` for
  `regions_common.qnt`, `prospective` for `pairing.als`), then unaccounted
  model files, broken markers, detached doc runs, unnamed Alloy commands,
  unowned properties and the `balanced.als`/`pairing.als` name table. It fails
  on unaccounted, broken, detached or unnamed entries; unmarked models and
  unowned properties are printed and do not fail it.
- `tools/models.sh run [--only alloy|quint] [--dry-run] <target>` runs the
  selected properties, one `tools/alloy_check.sh --command <name>` per Alloy
  command and one `tools/quint_check.sh --only <module>#<invariant>` per Quint
  invariant, and prints `partial run`. `run --all` runs the whole inventory,
  markers or not, and prints `full run`. Duplicate selections run once, and a
  whole-model marker covers the `#` markers of that model. An unnamed Alloy
  command (`check { ... }` / `run { ... }`) and a labeled or indented one
  (`name: check X`, `  check X`) stop `run --all` (exit 2, naming
  `file:line`) and fail `audit`; write every command at column 0 with its name.
- `list` and `audit` start no solver; `run` needs `nix develop`. Alloy commands
  are read with `tools/grammars/alloy_commands.toml` and Quint rows
  with `tools/grammars/quint_rows.toml` (from `tools/quint_check.sh`,
  one row per line at column 0).

`tools/alloy_instances.sh --check --changed` is the form of the instance
check that the default gate tier runs. Per model with pinned commands it digests the model, its local
`open` targets, its pinned command names, its instance files and the `alloy6`
and `java` version lines (`tools/models.py fingerprint`), and skips the model
(`SKIP  <model>: unchanged`, no `alloy6` started) when the digest equals the
one recorded under `.gates/models/` after its last passing check. It does not
skip on any input outside that list (an Alloy option, a JVM setting); the
extra-file scan and the size cap always cover the whole directory. The `open`
lines are read with lasp (`.bin/lasp`, or the binary named by `LASP_BIN`; the
gate row sets `LASP_BIN` to the freshly built binary), so `--changed` fails
with exit 2 when that binary is missing. The fingerprints live under
`.gates/models/` (ignored by git), so a fresh checkout or worktree checks every
model on its first run and records them. Two inputs are outside the digest: the
export code in `tools/alloy_instances.sh` and any Alloy or JVM option. The full
`--check`, which covers them, is the `alloy_instances_full` row of the models
tier (`tools/gates.sh --full` or `--models`). The script runs the pinned
commands in parallel (`--jobs N`, default 4) and prints in the order of its
pinned list, so the output does not depend on the job count.

A law that fails is a finding, not a reason to weaken the law. Example: the floor model showed that walking required positions only leaves a pattern whose only literal word is optional with no admissible prefix, so the cap floor would drop an admissible partial at low prior. The law stayed and the derivation was corrected to consider reachable prefixes that include optional literals. A grammar whose weights are all zero gets floor 0, since every confidence is 0 and any other value would drop an admissible prefix.
