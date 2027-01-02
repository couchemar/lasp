# LASP Architecture Guide (core)

Detail lives in two files that load when you edit matching paths: `architecture-engine.md` (`src/parser/**`, `src/grammar/**`) and `architecture-cli.md` (`src/cli/**`, `src/main*.zig`, `src/output/**`, `src/query/**`, `build.zig`). The grammar system's semantic model is in [grammar-semantic-model.md](grammar-semantic-model.md). User-facing behavior is in `AGENT_USAGE.md` (full reference) and `README.md` (short overview); both are updated in the same change that makes them wrong.

## Pipeline Overview
A one-way streaming pipeline, each stage consuming the previous one's output:

```
Source bytes → Tokenizer → Automaton Engine → Events → JSON Output
```

- Tokenizer: language-agnostic; keywords, comments and optionally the whole token vocabulary (`[tokens]`) come from the grammar.
- Grammar loader and compiler: TOML grammar to a deterministic prefix-trie automaton. No backtracking in the automaton; on a failed attempt the engine resumes from the root at a token after the attempt's start.
- Engine: follows transitions, buffers candidate events, picks one winner per region, emits events as a stream (not a tree). There is no separate index stage. Inside the engine side (`engine.zig` loop/state, `engine_candidates.zig` candidate building, `engine_containers.zig` containers/visibility), `Scan_Index` (`BalancedIndex`, `TerminatorIndex`, `CommentRunIndex`) is built lazily, once per distinct count, extent or leading-comment spec, and `BlockStack` tracks the grammar's `[blocks]` delimiters per token.
- `--resemble` adds advisory candidates between candidate production and winner selection. It never changes the tokenizer, automaton or match loop.

## Module map
```
src/
 ├─ main.zig, main_test.zig   # CLI dispatch; integration tests and the .feature runner
 ├─ automaton.zig            # std-only generic prefix-trie automaton (Core_Automaton)
 ├─ utf8.zig                 # one UTF-8 primitive: sequence/maximal-subpart, range lowering, the ASCII check (std-only)
 ├─ markdown.zig             # one Markdown table escape: escapeCell (`|`), escapeText (`|` and `<`) (std-only named module)
 ├─ feature.zig, feature_test.zig  # test-only .feature model and decoding
 ├─ test_support.zig          # shared test fixtures (Sandbox, runLasp*, ...)
 ├─ automaton_reference_test_helpers.zig  # test-only frozen reference automaton (compile/step/skipOptionals)
 ├─ cli/        args, command_table, help_render, usage_docs, agents_cmd, diagnostics, source, grammar_set, pipeline, output, enclosing, calibrate
 ├─ evidence/   shape, specificity, calibration, weights_table (imports no src/cli/)
 ├─ grammar/    loader (orchestration, flat sections, presets), grammar_model (Grammar/Pattern model),
 │              pattern_parser (pattern-table parsers), types (shared dependency-free types),
 │              toml_access, compiler, token_parts,
 │              token_vocab, brackets (bracket pair resolve/nest), collection (the one merge rule),
 │              presets (the Preset registry), load_ctx (LoadCtx),
 │              grammar_schema (Schema_Table rows; named module),
 │              scoring (confidence/floor arithmetic: weights, admissibility, derived floor),
 │              lint (grammar lints over a loaded Grammar: undeclaredKeywords),
 │              grammar_print_test_helpers (test-side printer), presets/ (the embedded c_family Preset)
 ├─ parser/     tokenizer, recognizer (kind matcher), engine, engine_containers, engine_candidates, events, resemblance, scan_index, comment_run_index
 ├─ query/      types, filter, parser, evaluator
 ├─ regions/    types, evidence, window, outcome, output (pure discovery model)
 └─ output/     json
examples/grammars/   shipped example grammars (erlang, zig, ...)
templates/           the consumer guide (AGENTS.lasp-consumer.md), embedded by `lasp agents`
tests/features/      *.feature scenarios (one file per command) + gherkin.toml
tests/fixtures/      sample sources, test grammars, cwd cases
tests/quint/         Quint models of the region rules (regions_common, classify, relations,
                     smooth, classwindow, witnesses; *.qnt) + README.md
tests/quint/traces/  checked-in ITF JSON, one directory per model (traces/<model>/),
                     replayed by src/regions/quint_replay_test.zig
tests/alloy/         Alloy models of structural rules (intervals, engine_cursor, grammar_schema,
                     cli_flags, architecture, token_vocab, automaton, balanced, pairing; *.als) + README.md
tests/alloy/instances/ checked-in Alloy JSON solutions (instances/<model>/), replayed by
                     src/alloy_replay_test.zig (decoder: src/alloy_decode_test_helpers.zig)
tools/       gate runner (gates.sh, gates.catalog), caps.inc (the one cap source), lasp_toolkit.py (shared report helpers),
                     grammars/ (tool grammars used by reports and model tools),
                     dogfooding reports (dead_code, reachable, dead_patterns, hot_paths, function_sizes, arity_report,
                     import_cycles, dep_graph, callers, union_reads, scale_check, complexity_report, repomap.sh/repomap.py/repomap_embed.py/repomap_provenance.py/repomap_cache.py/repomap_rules.py/repomap_impact.py, ...),
                     models.sh/models.py (model ownership: markers, list, audit, run) and
                     gen_usage_docs.zig (the generator behind `zig build docs` / `docs-check`);
                     per-tool reference: `tools.md`
```
- Tests for a module live in sibling `<module>_test.zig` files; shared builders in `<module>_test_helpers.zig`. A `_test_helpers` module is never imported by the production module it serves. No production module holds a named `test "..."` block; `src/main.zig`'s unnamed `test {}` blocks only register the `_test.zig` files. Registration in `src/main.zig`'s test block is enforced by `src/test_registration_test.zig`.

## Spec guidance: model complex logic first
Rule in `AGENTS.md` "Model complex logic first". When writing a spec:
- The design states whether the change is modeled and why. Complex decision logic (interacting thresholds or precedence rules, state over steps, properties relating two runs) is modeled; CLI flags, output formatting, plumbing and grammar TOML are not.
- A change to a modeled rule (the winner rule, smoothing, `ClassWindow`) always updates the model first.
- The tasks put the model step (laws with sources from intent, mutants, witnesses, regenerated traces) before the Zig tests and code. The replay test is the gate for the code.
- Test-only Zig for the replay lives in `src/regions/quint_replay_test.zig`, `itf_test_helpers.zig` and `quint_decode_test_helpers.zig`; production modules never import them.

## Design intent
- Structural parsing, not ASTs: functions, calls, structs, blocks via universal token patterns.
- The binary hardcodes no language, separator, sigil or type name; that knowledge is grammar input. Agents can author grammars at runtime for unknown languages.
- CLI-first, composable, query rather than parse-only; see `project-overview.md`.

## Key Invariants
1. Parsing is linear in token count for a fixed grammar: matching visits each token at most `L + 2` times (`L` the longest pattern sequence; a failed attempt rewinds at most to the token after its start, and attempt origins strictly increase), and per-candidate bookkeeping is O(1): line, scan start and `--resemble` region come from recorded `MatchOrigin`/`MatchTail` facts, not token rescans, and count/extent regions come from a per-parse `Scan_Index` built in one pass per distinct spec. No backtracking in the automaton, no recursion in the engine loop.
2. Grammar files are the single source of language knowledge; the binary is language-agnostic.
3. Tokens reference source bytes by index; no string copying in the hot path.
4. Events are position-based; consumers read source ranges lazily.
5. Default output is deterministic and byte-identical when an opt-in flag (`--alternatives`, `--resemble`, `--jsonl`) is off.
6. The module import graph is acyclic (`tools/import_cycles.sh`); shared types go in dependency-free modules such as `src/grammar/types.zig` and `src/query/types.zig`.
7. Cap values: `tools/caps.inc` (the one place; scripts and the runner source it, `src/caps_test.zig` reads it).

## Cross-cutting one-place rules
Each fact is computed or written in exactly one place; new cases reuse it.
- Line/column: one `PositionTracker`, stamped by `Scanner.emit`, the only `Token` constructor; `col` is a byte column.
- Grammar-defined kind names: `vocabKindRef` in `src/grammar/pattern_parser.zig`. Char-set specs: `SpecItems`.
- TOML reads: only through `src/grammar/toml_access.zig`.
- Grammar keys (flat sections and the seven `[[patterns]]` tables): one Schema_Table (`src/grammar/grammar_schema.zig`); the loader's `Key` values, defaults and the key tables of `AGENT_USAGE.md` come from its rows. The kind and part grammar of `[tokens]` stays hand-written.
- Grammar delimiter bounds (1-8 bytes) and bounded string reads: `readDelimiter` / `readOptDelimiter` / `checkBounded` in `src/grammar/pattern_parser.zig`.
- Pattern field-name claims (captures, counts, extent, leading comments): `FieldClaims` / `claimField` / `findCapture` in `src/grammar/pattern_parser.zig`.
- Bracket pair resolution and `nest` validation: `src/grammar/brackets.zig`.
- Grammar spec and index-key equality: `types.deepEql` / `deepEqlIn` (model and equivalence views; `eql_derived` and `eql_equivalence_ignore` declarations).
- Grammar error messages: one table of rows in `src/cli/diagnostics.zig`, one renderer, checked at compile time against `GrammarError`.
- Match facts: `originAt` / `tailAfter`; `StructuralEvent` is built in one place.
- Confidence floor, admissibility, element weight and max score: `src/grammar/scoring.zig` (one place); the engine's floor gate is `meetsFloor` (`confidence >= floorOf(explicit, pattern)`) in `bufferCandidate`, and admissibility is one rule, `admits`, shared by the engine and the floor derivation; derived floors are applied once post-load (`grammar_set.loadGrammarFile`).
- Comment kind: `tryMatchComment` (longest prefix); kind name to id: the grammar's one `CommentConfig.kinds` list; opt-in visibility: `visibleKinds`; comment run adjacency and text: `comment_run_index.zig`.
- JSON strings: `writeJsonString`. Event and token objects: `writeEventObject` / `writeTokenObject` for every framing. UTF-8 sequences (decode/maximal ill-formed subpart): `src/utf8.zig` (`next`/`decode`). Char-set model: one `CodePointSet` and one `lower` to byte sequences (`token_parts.zig`). The ASCII check: `utf8.requireAscii`, one `NotAscii` error. Names: `utf8.nameLen`, shared by the loader, `--format` and the query parser. Text model: [ADR-0006](decisions/0006-text-is-utf8.md).
- Output framing and trailing newline: `output.write`.
- Query fields: `resolveField`; numeric comparison: `numericCompare`.
- The `error: ` prefix: `errorLineFormat`.
- CLI parsing: the `command_specs` table.
- Help and flag lists: `command_specs` rows, rendered once (`help_render`); the flag tables of `AGENT_USAGE.md` are generated from the same rows.
- Named collection merge: `mergeCollection` in `src/grammar/collection.zig`; the Preset reader is `loader.loadPreset` (registry in `presets.zig`).
- Attempt end: `endAttempt` computes the resume index and restores the side state of a failed or finished attempt.
- Token record output: `TokenStream` (`src/output/json.zig`) carries tokens, resolved names and the optional text source for every framing.
- Flag preconditions: `ForbidSpec` / `RequireSpec` rows in `command_specs`, checked after the scan (precedence in `architecture-cli.md`).
- Report tools: `tools/lasp_toolkit.py` holds the one place for call, extent and test-region attribution (`make_attributor`, `make_enclosing_region`, `make_containing_regions`, `make_in_test`); the repomap test files share `tools/repomap_test_support.py`.
- Executable CLI contract: `.feature` scenarios in `tests/features/` pin argv, stdin, exit code, stdout and stderr; vocabulary in `AGENT_USAGE.md`.
