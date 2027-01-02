# AGENTS.md

Guidance for AI coding agents working in this repository.

## What this project is

LASP is a language-agnostic structural parser CLI ("jq for code structure"). It detects functions, calls, structs, enums, and blocks via universal token patterns compiled into a deterministic automaton, emitting JSON events or filtered query results. Grammars are TOML files — no recompile needed for new languages.

**Dogfood rule: use LASP while developing LASP.** The fastest way to understand, verify, and improve this codebase is through its own CLI.

Project documentation lives in `docs/`: [architecture.md](docs/architecture.md) (pipeline, module map, invariants; [engine](docs/architecture-engine.md) and [CLI](docs/architecture-cli.md) detail), [grammar-dsl.md](docs/grammar-dsl.md), [testing.md](docs/testing.md), [zig-conventions.md](docs/zig-conventions.md), [project-overview.md](docs/project-overview.md), [tools.md](docs/tools.md) (per-tool reference for the report and check scripts), [decisions/](docs/decisions/README.md) (lightweight ADRs) and the open work in [backlog.md](docs/backlog.md).

## Build & Test

```bash
nix develop          # dev shell (Zig 0.16.0)
zig build            # binary at zig-out/bin/lasp
zig build test       # ALL tests — bare `zig test src/*.zig` does NOT work
zig build features   # only the .feature scenarios, one PASS line per Scenario
nix build            # ReleaseSafe build at ./result/bin/lasp
zig build lint -Dlint=true   # zlinter over src/ (no_unused + clean rules); findings fail the step
lasp --version       # semver, sourced from build.zig.zon
```

`zig build lint -Dlint=true` runs zlinter over `src/`: `no_unused` (error) plus the currently finding-free rules `require_fmt`, `require_braces`, `no_panic`, `no_todo`, `no_comment_out_code`, `no_empty_block`, `no_orelse_unreachable`, `no_literal_only_bool_expression`, `no_hidden_allocations`, `switch_case_ordering`, `import_ordering`, `require_labeled_continue`, `no_global_vars`, `no_swallow_error` — so they guard against regressions without churn. The `-Dlint=true` flag is required (plain `zig build lint` fails and names the right command) because Zig 0.16 build scripts cannot see the requested step name, so the flag guards the lazy zlinter dependency. The first run needs `git` and network (zlinter's transitive `zls` dependency is pinned via `git+https`); ordinary `zig build`, `zig build test`, and `nix build` never fetch it. `import_ordering` supports `-- --fix` (may need several passes).

**Run one thing** (the full suite takes minutes; filter while iterating):

```bash
zig build test -Dtest-filter="ASCII fast path"           # unit tests whose name contains the text (repeatable)
zig build features -Dfeature=parse-dir                   # one .feature file (its path contains the text)
zig build features -Dscenario="names-only without"       # Scenarios whose title contains the text
zig build features -Dfeature=query -Dscenario="no match" # both
```

A feature filter that selects no Scenario fails (`features: 0 passed, 0 failed, 1 load errors` and a `FILTER` line). A unit-test filter that matches nothing does not fail (Zig still runs the two unnamed root tests and exits 0), so read the printed test count in `--summary all`. `zig build test` ignores `-Dfeature` and `-Dscenario`. The unfiltered commands above stay the gate: a filtered run is for iteration only and is never a result to cite. Tests that spawn `lasp` need a fresh `zig build` first; `zig build test` installs it. Other single-purpose runs: `tools/gates.sh --only test,fmt` (one gate), `./tools/alloy_instances.sh --check --model balanced` (one Alloy model's pinned instances), `./tools/alloy_check.sh tests/alloy/balanced.als` (one model's commands; `--command <pattern>` narrows it), `./tools/models.sh run <file>::<name> --only quint|alloy` (the models a declaration's marker names).

`.bin/lasp` is a prebuilt snapshot; after changing parser/grammar/query code, exercise the freshly built `zig-out/bin/lasp`, not the stale copy.

## Use LASP during development

Inspect code (Zig, Python, shell) with LASP, not with `cut`, `sed`, `awk`, `head`/`tail` line slicing or `grep`; the shipped `examples/grammars/python.toml` and `bash.toml` cover the tools, and `./tools/repomap.sh` finds where something lives. Use it to find a definition, its line or span, its call sites, or a file's structure, and to check a `file:line` citation. Plain text search is still the tool for prose, TOML and non-code files. When LASP cannot answer a code question (a missing node type, a wrong span, a quirk), record the command and what you expected as dogfooding feedback ([AGENT_FEEDBACK.md](AGENT_FEEDBACK.md)) rather than switching tools silently.

Verified patterns (grammar: `examples/grammars/zig.toml`, `L` = that binary):

**Before editing a file — map its structure instead of reading it whole:**
```bash
$L parse src/parser/engine.zig -g examples/grammars/zig.toml --node function --names-only
```

**Find a definition (wildcard matches any node type):**
```bash
$L query '*[name="parseArgsAlloc"]' src/cli/args.zig -g examples/grammars/zig.toml --names-only
```

**Find all call sites of a function:**
```bash
$L query 'call[callee="formatCliError"]' src/main.zig -g examples/grammars/zig.toml --names-only
```

**Find call sites across a tree (directory mode applies `[language] extensions`; the shipped `zig.toml` declares `.zig`):**
```bash
$L query 'call[callee="hasAnyFlag"]' src --grammar-dir examples/grammars --jsonl
```
A grammar without extensions never matches in directory mode; when no file matches, stdout is `[]` and stderr carries one `hint:` line.

**Refactor safety net — diff structure before/after:**
```bash
$L parse src/foo.zig -g examples/grammars/zig.toml --node function --names-only > /tmp/before.txt
# ... edit ...
diff /tmp/before.txt <($L parse src/foo.zig -g examples/grammars/zig.toml --node function --names-only)
```

Node-type note: private fns emit as `function`, `pub fn` as `pub_function` — prefer `*` selectors when you don't care about the type. Confidence filtering (`[confidence>0.8]`) helps separate real matches from relaxed guesses.

**Learn a dependency's API:** run `lasp parse` on its source (for example in the Zig package cache) instead of reading it whole:
```bash
$L parse <path-to-dependency>/src/root.zig -g examples/grammars/zig.toml --node pub_function --names-only
```

### Code-quality checks (run before finishing a change)

Gates: each must pass before a change is done (`L=zig-out/bin/lasp`, freshly built).

| Check | Command | Pass |
|---|---|---|
| Tests and scenarios | `zig build test --summary all` | `Build Summary` all steps succeeded; `features: N passed, 0 failed, 0 load errors` |
| Format | `zig fmt --check src build.zig` | exit 0 |
| Lint | `zig build lint -Dlint=true` | `No issues!` |
| Docs freshness | `zig build docs-check` | exit 0 |
| Dead code | `./tools/dead_code.sh $L` | exit 0 (Sections 1 and 2 empty) |
| Import cycles | `./tools/import_cycles.sh $L` | exit 0 |
| TOML reads (when `src/grammar/` changed) | `bash ./tools/union_reads.sh $L src/grammar/loader.zig src/grammar/pattern_parser.zig` | exit 0 |

Reports: read them after a non-trivial change and act on what the change made worse (a new duplicate body, a function that grew past its peers, a new wide function or parameter list). They always exit 0 on a report, so they are review aids, not gates. What each one measures, how to read its output and its limits: [docs/tools.md](docs/tools.md); full flags: the tool's `--help`.

| Report | Command | Look for |
|---|---|---|
| Hot paths and duplicates | `./tools/hot_paths.sh $L` | new entries under `Duplicate bodies`; new `Widest functions` |
| Reachability | `./tools/reachable.sh $L` | unreachable names, above all ones mentioned only by unreachable code |
| Dead grammar patterns | `./tools/dead_patterns.sh $L` | zero-fire patterns in shipped grammars (check the corpus really lacks the construct) |
| Near-duplicates | `./tools/near_dups.sh $L` | similar-looking pairs in the files the change touched (mergeable helper families) |
| Function sizes | `./tools/function_sizes.sh $L` | functions the change pushed into the top of either list |
| Arity | `./tools/arity_report.sh $L` | new functions with many parameters (default threshold 4) |
| Complexity | `./tools/complexity_report.sh $L` | functions whose decision count grew (report, not gate) |
| Test times | `./tools/test_times.sh` | the slowest tests and the per-module and per-feature-file totals; a new entry in the top list is a regression (for example a property that spawns `lasp` in every iteration) |
| Structs | `./tools/struct_report.sh $L` | new repeated field groups (a shared struct candidate) |
| Callers | `./tools/callers.sh --exclude-tests <symbol> src --grammar-dir <dir>` | blast radius before changing a function's contract |
| Region benchmark | `./tools/regions_bench.sh $L` | after a change to `lasp regions` or its fixture grammars: correct / honest-ambiguous / wrong / unknown shares, boundary error, purity |
| Repomap | `./tools/repomap.sh [LASP_BINARY] [map\|search\|labels\|embed\|cache\|impact]` | ranked repo map/search/labels/impact; runs on any git repo; guide in [docs/tools.md](docs/tools.md#repository-map), full usage in `--help` |
| Commit message | `nix develop --command ./tools/commit_msg.sh [-n N] [-t T] [-m M] [--model <id>] \| git commit -F -` | optional, before committing: rules pick the type and scope, a local MLX model writes the text from facts about the change, a diff excerpt and history examples; setup and checks in [docs/tools.md](docs/tools.md#commit-message-writer); not a gate, review the draft |
| Impact | `./tools/repomap.sh $L impact` (PR view: `--base "$(git merge-base main HEAD)"`) | after editing, before finishing: open the `dependents` rows that `refs` a changed name and run their `confirm` lines; run the listed `guards` tests; treat `mentions`-only, `path`-only and `*` rows as leads, not callers; a hunk in a method is attributed to its owner, so add `--ident <method>` for the method's callers; for exhaustive callers use `./tools/callers.sh` |

Situational (full text of each: [docs/tools.md](docs/tools.md#situational-checks)):
- Gate runner: `./tools/gates.sh` runs the gate table plus caps and writes a record under `.gates/`; `--reports`, `--models`, `--full` and `--only <ids>` widen or narrow it, `--verify <record.json>` says `CURRENT` or `STALE`. The default tier's `alloy_instances` row runs `./tools/alloy_instances.sh --check --changed` (only the models whose fingerprint changed; a fresh checkout checks all of them once); the full `--check` is the `alloy_instances_full` row under `--full`. The budget rule is "Verification budget" in [docs/testing.md](docs/testing.md).
- Engine changes that touch per-candidate bookkeeping: `./tools/scale_check.sh .bin/lasp $L` (human timing check).
- Region rules or their Quint models: the replay of the checked-in traces in `zig build test` is the gate; `./tools/quint_check.sh`, `./tools/quint_traces.sh --check` and `./tools/models.sh run <file>::<name> --only quint` are reports, run inside `nix develop`. See [tests/quint/README.md](tests/quint/README.md).
- Token-vocabulary changes: the counter gate and quadratic bound run inside `zig build test`; no separate command.
- Alloy models (`tests/alloy/`): the replay of the checked-in solutions in `zig build test` is the gate; `./tools/alloy_check.sh`, `./tools/alloy_arch_check.sh`, `./tools/alloy_instances.sh --check` and `./tools/models.sh run <target> --only alloy` are reports, run inside `nix develop`. See [tests/alloy/README.md](tests/alloy/README.md).
- Changes to imports or to which functions call which: `nix develop --command make all` regenerates the checked-in graphs.

The report scripts are name-based; test-code exclusion and its limits are in [docs/tools.md](docs/tools.md#report-conventions).

**After changing tokenizer, engine, loader, compiler, or query modules:** don't stop at `zig build test`. Smoke-test observable behavior end-to-end:

```bash
echo 'fn add(a: i32, b: i32) i32 { return a + b; }' | $L parse - -g examples/grammars/zig.toml --node function --names-only   # expect: add
$L parse tests/fixtures/sample.erl -g examples/grammars/erlang.toml | head    # JSON events stream
```

**When adding grammar-DSL features** (captures, constraints, weights): extend `examples/grammars/*.toml` if applicable (reference: [docs/grammar-dsl.md](docs/grammar-dsl.md)), then prove the feature with a real `parse`/`query` invocation, not just unit tests.

**Output contract:** the `.feature` scenarios plus the unit and property tests define the output format. A behavior change is shown by a new or updated scenario, never by diffing the output of two binaries. If you notice quirks, unexpected output or missing token kinds, note them and propose an improvement; [AGENT_FEEDBACK.md](AGENT_FEEDBACK.md) describes how to record dogfooding feedback.

## Zig 0.16 API patterns

- Main: `pub fn main(init: std.process.Init) !void` receives `init.io` for I/O
- File I/O: `std.Io.Dir.cwd().openFile(io, path, .{})`, `file.reader(io, &buffer)`
- Stdout: `std.Io.File.stdout().writerStreaming(io, &buffer)` (through `output.stdoutWriter`); the positional `writer` starts at offset 0 and overwrites a redirected file
- Arena: `std.heap.ArenaAllocator.init(std.heap.page_allocator)` (no wrapper needed)
- Args: `std.process.Args.Iterator.initAllocator(init.minimal.args, allocator)`
- Child processes: `std.process.run(allocator, io, .{ .argv = ... })` or `std.process.spawn(io, .{ ... })`
- Tests: `std.testing.io` provides an `Io` instance

## Scenarios for CLI behavior

CLI behavior is pinned by `.feature` scenarios in `tests/features/`, one file per command, and `zig build test` runs them. When you fix a bug or change CLI behavior, add or update a Scenario in the file for that command; write a bug-fix Scenario first and see it fail. Scenarios use a closed step vocabulary and observe only argv, stdin, exit code, stdout and stderr. The vocabulary, quoting rules, working-directory step and load errors are in [AGENT_USAGE.md](AGENT_USAGE.md#executable-contract-feature-scenarios). `zig build test` installs a fresh `zig-out/bin/lasp` first, because the scenarios run that binary.

## Model complex logic first

When a feature or change involves complex decision logic, write or update a model (Quint in `tests/quint/`, Alloy in `tests/alloy/`) before the Zig tests and code. Complex means several interacting thresholds or precedence rules, state that evolves over steps, or properties that relate two runs. The model holds laws with sources from intent, mutants, witnesses where they explain behavior, and replayed traces. The replay test is then the gate for the code.

- Quint models logic over steps and properties of two runs. Alloy (`tests/alloy/`) models structural and relational invariants: data shapes, intervals, schemas, layering. Alloy models follow the same rules: sources from intent, genuine Mutants, and the Zig replay as the gate.
- Simple features are not modeled: CLI flags, output formatting, plumbing, grammar TOML.
- A change to an already modeled rule (the winner rule, smoothing, `ClassWindow`) always updates the model first.
- A spec states in its design whether the change is modeled and why. Its tasks put the model step before the Zig tests.
- How to write and run models: [tests/quint/README.md](tests/quint/README.md) and [tests/alloy/README.md](tests/alloy/README.md).

## Prefer general solutions over ad hoc fixes

When fixing a bug or adding a feature, ask first whether the problem points at a missing abstraction. If it does, build the abstraction; do not add one more special case.

- **Look for the shared cause.** Before patching a symptom, find every place that repeats the same logic (for example, two tokenizers that each kept their own line counter, or three operators that each re-derived where a field value comes from). A fix that must be copied to each site is a sign the logic belongs in one place.
- **Make correctness structural.** Prefer designs where the wrong result cannot be produced: one position tracker that stamps every token, one field-resolution function that every operator uses, one serializer primitive that every output framing calls. New cases then work without extra code.
- **Refactor first when it gives a better basis.** A behavior-preserving refactor guarded by existing tests, followed by the change on top of it, is preferred over a patch that adds a branch. Order the work that way: refactor, prove it changes nothing, then add behavior.
- **Generalize along the axis the problem lives on, no further.** Choose the abstraction the actual duplication calls for. Do not add speculative generality. When unsure how far to go, list the options with their risk and let the user choose.
- **Keep the engine language-agnostic.** Language-, delimiter- and field-specific behavior is a grammar input, never a code branch.
- A change to the built-in token profile is a change to `src/grammar/presets/c_family.toml` — the Preset is data, printed in `docs/grammar-dsl.md` and compared by test; a token rule the `[tokens]` DSL cannot express is a DSL gap to record in `docs/backlog.md`, not new Zig recognizer code.
- **An ad hoc fix is acceptable only when stated as such.** If the user asks for a quick patch, or the general design would be disproportionate, say so, keep the patch minimal, and record the follow-up in the backlog.
- **Specs reflect this.** Requirements state the structural goal (for example "computed in exactly one place"), designs compare the general option against the patch, and tasks schedule the refactor and its regression guard before the new behavior.

## No backward compatibility

LASP is pre-release. Do not keep compatibility with earlier formats or APIs: remove legacy code when a new implementation supersedes it, do not add format sniffing to support old formats alongside new ones, and update or remove the old tests. A breaking change to grammar TOML, CLI flags or output format updates the docs (`README.md`, `AGENT_USAGE.md`) in the same change.

## Conventions

- When a fix or feature lands, add an entry under `[Unreleased]` in `CHANGELOG.md` (Keep a Changelog format), referencing the issue number when there is one.
- The last step of every implementation cycle is baking the stable binary (`zig build && cp zig-out/bin/lasp .bin/lasp`), and it runs only after the user confirms the suite (`nix develop --command zig build test --summary all`; deleting `.zig-cache` first is not needed).

- Full CLI reference and the executable contract's step vocabulary: [AGENT_USAGE.md](AGENT_USAGE.md). Overview, quick start, a minimal grammar, example output, confidence and partial code, architecture in brief, directory layout: [README.md](README.md). History: [CHANGELOG.md](CHANGELOG.md).
- Keep `README.md` accurate in the same change that makes it wrong. A change to commands, flags, output fields or format, grammar keys, confidence or partial-event rules, the directory layout, or the graph-regeneration steps updates the README section it touches. Every command and output shown in the README must run and match the current binary; check the README examples before finishing such a change. The README stays short: detailed rules belong in AGENT_USAGE.md, internals in the code and `docs/`, plans in [docs/backlog.md](docs/backlog.md).
- Project docs: tracked files may reference `docs/`, but never `.kiro/`, `.agents/` or `feedbacks/` (private, separately versioned or untracked). Keep `docs/` accurate in the same change that makes it wrong, and cite `docs/<name>.md` (not a private path) in `// Source:` lines of the models.
- Decisions: record durable architectural, semantic, or "why we rejected X" choices as short ADRs under [docs/decisions/](docs/decisions/README.md) (`decided_by` + `enforced_by`, see [ADR-0001](docs/decisions/0001-adopt-adrs.md)); do not create ADRs for routine flags, formatting, or plumbing. Model `// Source:` lines may cite `docs/decisions/NNNN-short-slug.md`.
- Keep the module import graph acyclic: `./tools/import_cycles.sh zig-out/bin/lasp` must exit 0. A test-only helper module (`*_test_helpers.zig`) must NEVER be imported by the production module it serves — move that module's tests into a sibling `*_test.zig` (registered from `main.zig`'s test block) instead, so the dependency stays one-way.
- Version releases: bump `version` in `build.zig.zon` + add a `CHANGELOG.md` section ([Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format, [semver](https://semver.org/spec/v2.0.0.html)).
- Dependencies are pinned to immutable commit archives in `build.zig.zon`; when updating one, find the commit whose tree hashes to the target package hash (`git archive <sha> | tar -x -C dir && zig fetch dir`) and re-verify with a clean `ZIG_GLOBAL_CACHE_DIR`.
