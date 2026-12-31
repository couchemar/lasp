# Alloy 6 models of LASP structure and cursor rules

Alloy 6 models for the relational, interval-topology, schema, and
temporal-cursor rules of LASP (complementing the numeric/window Quint oracle in
`tests/quint/`). Checked-in JSON solutions under `instances/` are replayed by
Zig tests during `zig build test` without invoking Alloy or Java. Run all
Alloy tools inside `nix develop`.

| File | Content |
|---|---|
| `engine_cursor.als` | the engine's attempt loop over a prefix trie: rewind after a mismatch, a rejected dead-end terminal or end of input; a rejected terminal with transitions continuing (`position = "start"` rejection); a span capture as the first element; the block stack across rewinds. Laws: completeness, termination, disjoint emitted matches, strictly increasing origins, longest accepted match wins, span tokens never start, `block_start` soundness, and the static expected relation equal to the finished trace (the replay reads that relation; spans are excluded from pinned instances because the replay builds no span captures) |
| `intervals.als` | `enclosing` ordering, unclosed extents, `not_within` stack feasibility, `regions/hints` & `buildCandidates` |
| `grammar_schema.als` | `reserved_event_keys`, `[tokens]` shadowing, `embed`/`extent` schema rules, and Schema_Table row defaults/merge/required validity + merge semantics (including array-row default fit) |
| `balanced.als` | balanced-region scan over a token stream: pair-set stack pass with recovery, owner/content attribution, start rule, trivia/items, and one-pair depth-counter preservation |
| `pairing.als` | the pairing law in nested-word terms: pairs with several openers, anchor instances, the stack step with recovery and pending calls/returns, block scope, and the pairing identity (owner plus nest set, not the separator) |
| `cli_flags.als` | `command_specs` flags, `ForbidSpec` vs `FlagKind.reject` vs `RequireSpec`, the help visibility rule, and no ignored flags |
| `architecture.als` | module layering policy (checked against live `@import` facts via `tools/alloy_arch_check.sh`) |
| `token_vocab.als` | token vocabulary resolution (Preset extend/replace, overrides, removals), fragment merge and late binding, implicit keyword kind, and the `first`/`longest` winner rule |
| `automaton.als` | the generic prefix-trie automaton (`src/automaton.zig`): trie shape, passing patterns, first-creator capture ownership, `step` priority, and the greedy `stepSkipOptional` chain |
| `instances/<model>/` | checked-in JSON solutions pinned by `tools/alloy_instances.sh` (`intervals`, `token_vocab`, `automaton`, `engine_cursor`, `grammar_schema`, `balanced`, `pairing`), replayed against the real code by `zig build test` (`src/alloy_replay_test.zig`) |

Commands (reports, not gates; `zig build test` is the gate and never needs Alloy or Java):

```bash
./tools/alloy_check.sh               # check all models, Mutants, Witnesses, and // Source: lint
./tools/alloy_check.sh <model>.als   # one model only; add --command '<pattern>' for one command group
./tools/alloy_arch_check.sh          # check live src/**/*.zig @import edges against architecture.als
./tools/alloy_instances.sh --check   # verify checked-in instances match models and stay <= cap (tools/caps.inc)
./tools/alloy_instances.sh --check --model <name>  # pinned commands of one model only
./tools/alloy_check.sh --command '<Law>' tests/alloy/pairing.als  # one pairing law (a whole-model run of pairing.als takes tens of minutes)
```
`pairing.als` has no whole-model catalog row: its laws run at the design bound (`for 7 but 4 Pair, 5 Text, 8 Pos, 5 Int, 8 seq`), two of them at a lower bound named in the model, and each is a per-command report run on demand. Its Mutants and Witnesses are quick, and its pinned commands use the smallest bounds that keep the instance shape.

`./tools/models.sh run <path>::<name>` runs the commands of the models a Zig declaration names with an `@alloy_model` marker; `./tools/models.sh audit` lists which models are marked (`docs/testing.md`, "Model ownership").
Alloy command inventory (named check/run commands, unnamed commands, and `open` targets) is read from the `.als` files with `tools/grammars/alloy_commands.toml`; an unnamed Alloy command (`check { ... }` / `run { ... }`) and a labeled or indented command (`name: check X`, `  check X`) are reported by `audit` (and fail it) and stop `run --all`; write each command at column 0 with its name.

### `balanced.als` and `pairing.als`

Both models cover balanced pairing. The corresponding names:

| `balanced.als` | `pairing.als` |
|---|---|
| `RegionsNestOrDisjoint` | `InstancesNestOrDisjoint` |
| `StartRuleOwnOpenAtTail` | `StartRuleOwnerOpenAtTail` |
| `RecoveryClosesNearestOpen` | `RecoveryClosesNearestOfItsPair` |
| `StrayCloserPairsNothing` | `PendingReturnIgnored` |
| `UnclosedAboveRecoveryStayUnclosed` | `PendingCallRunsToEnd` |
| `MutantSinglePopNoRecovery` | `MutantSinglePop` |
| `MutantStrayCloserPops` | `MutantStrayPops` |
| `MutantStartAfterTail` | `MutantStartAfterTail` |

`OwnPairOnlyEqualsDepthCounter` has no partner: it states that today's one-pair depth counter is preserved, which `pairing.als` does not restate. Both models and their replays stay. Retiring `balanced.als` is a decision for the single-pairing work, which changes the engine to match `pairing.als`.

## Model rules: assertions, Mutants, and Witnesses

1. **Assertions (`check`)** state intended invariants or temporal laws and must evaluate to `UNSAT` (no counterexample within the declared scope).
2. **Mutants (`check Mutant*`)** deliberately break one rule or model a known bug; they must evaluate to `SAT` (counterexample found), proving the corresponding assertion is falsifiable.
3. **Witnesses (`run witness*`)** ask "can this happen, and what does a minimal example look like?" and must evaluate to `SAT`.
4. **Bounded-scope caveat:** Alloy checks are exhaustive only up to the command's `for ...` atom and `steps` bounds. `UNSAT` inside a bound is strong structural confidence, not an unbounded proof; state bounds explicitly on every `check`/`run`. A command may declare its own scope when its counterexample is small (a Mutant needs only enough atoms to exist, while the laws need the room), and the scope is stated on that command with a comment saying why.

## Property-source rule

Every `assert` and every `run`-invoked `pred` has a `// Source:` comment within the three lines above it naming a requirement clause, a `docs/` section, a `docs/backlog.md` entry, or a recorded user decision — never a source line (`src/...` or `*.zig:<digits>`). `tools/alloy_check.sh` rejects missing or code-citing `// Source:` lines.

## Finding protocol

If an Alloy assertion fails (`SAT`) on the real design, a Mutant unexpectedly passes (`UNSAT`), or a Zig replay test disagrees with a checked-in `Alloy_Solution`: stop. Record the input, both outputs, and the cited clause in the spec notes, and ask the user whether the code, the expectation, or the model is wrong. Never weaken an assertion or edit checked-in JSON by hand to silence a failure.

## Instance size cap

Checked-in JSON solutions under `instances/` stay within 512 KiB (524,288 bytes) in total so diffs stay small and `zig build test` stays fast. Regenerate them with `./tools/alloy_instances.sh`, which exports each pinned command with `alloy6 exec -t xml` and converts it to JSON with `python3` (both come from `nix develop`). Pinned commands are the `intervals.als` witnesses/Mutants, the six `token_vocab` Witnesses, the two `automaton` Witnesses (`witnessSkipOptionalTerminalUnconsumed`, `witnessGreedyFirstOptionalShadowing`), the `engine_cursor` Witnesses and Mutant counterexamples the replay runs against the real engine (`witnessPositionRejectionKeepsLonger`, `witnessRewindFindsInnerMatch`, `MutantNoEofRewindDropsTailMatch`, `MutantCurrentPrefixRejectDropsLonger`; a Mutant counterexample is a trace in which the broken engine drops a match, and the replay asserts the real engine finds it), the `grammar_schema` validity Mutants and Witnesses (`MutantNoDefaultFitsKind`, `MutantNoPresetListing`, `MutantNoRequiredHasNoDefault`, `MutantNoExtendOnNamedList`, `MutantNoReplaceRowsHaveAbsent`, `witnessCommentsReplace`, `witnessIntegerRowWithDefault`, `witnessNamedListExtendFromPreset`, `witnessBooleanRowWithDefault`, `MutantArrayFitsAnyValue`, `witnessArrayRowStringDefault`), and the `balanced` Witnesses and Mutants (`witnessNestedSquareHidesSeparator`, `witnessStrayCloser`, `witnessRecovery`, `witnessTriviaOnly`, `witnessTailOnOwnOpen`, `witnessOwnPairNestedInOwn`, `MutantSinglePopNoRecovery`, `MutantStrayCloserPops`, `MutantStartAfterTail`, `MutantTriviaIsContent`), and the `pairing` Witnesses and Mutant counterexamples (`witnessNestedHidesSeparator`, `witnessAnchorOverlap`, `witnessScopeOwnLast`, `witnessSharedCloser`, `witnessScopeSharedCloser`, `MutantOpenerTextIsPair`, `MutantScopeOuterPops`, `MutantFifoPairs`; a `pairing` Mutant counterexample of a kind that holds today is replayed against the real index, which must not show the mutated outcome) (see the PINNED list in the script); the other models are checked by `./tools/alloy_check.sh` alone.
