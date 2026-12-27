# AGENTS.md

Guidance for AI coding agents working in this repository.

## What this project is

LASP is a language-agnostic structural parser CLI ("jq for code structure"). It detects functions, calls, structs, enums, and blocks via universal token patterns compiled into a deterministic automaton, emitting JSON events or filtered query results. Grammars are TOML files — no recompile needed for new languages.

**Dogfood rule: use LASP while developing LASP.** The fastest way to understand, verify, and improve this codebase is through its own CLI.

Project documentation lives in `docs/`: [architecture.md](docs/architecture.md) (pipeline, module map, invariants; [engine](docs/architecture-engine.md) and [CLI](docs/architecture-cli.md) detail), [grammar-dsl.md](docs/grammar-dsl.md), [testing.md](docs/testing.md), [zig-conventions.md](docs/zig-conventions.md), [project-overview.md](docs/project-overview.md), [decisions/](docs/decisions/README.md) (lightweight ADRs) and the open work in [backlog.md](docs/backlog.md).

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
$L query '*[name="parseArgs"]' src/cli/args.zig -g examples/grammars/zig.toml --names-only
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
| Dead code | `./tools/dead_code.sh $L` | exit 0 (Section 1 empty) |
| Import cycles | `./tools/import_cycles.sh $L` | exit 0 |
| TOML reads (when `src/grammar/` changed) | `bash ./tools/union_reads.sh $L src/grammar/loader.zig` | exit 0 |

Reports: read them after a non-trivial change and act on what the change made worse (a new duplicate body, a function that grew past its peers, a new wide function or parameter list). They always exit 0 on a report, so they are review aids, not gates:

| Report | Command | Look for |
|---|---|---|
| Hot paths and duplicates | `./tools/hot_paths.sh $L` | new entries under `Duplicate bodies`; new `Widest functions` |
| Reachability | `./tools/reachable.sh $L` | unreachable names, above all ones mentioned only by unreachable code |
| Dead grammar patterns | `./tools/dead_patterns.sh $L` | zero-fire patterns in shipped grammars (check the corpus really lacks the construct) |
| Near-duplicates | `./tools/near_dups.sh $L` | similar-looking pairs in the files the change touched (mergeable helper families) |
| Function sizes | `./tools/function_sizes.sh $L` | functions the change pushed into the top of either list |
| Arity | `./tools/arity_report.sh $L` | new functions with many parameters (default threshold 4) |
| Complexity | `./tools/complexity_report.sh $L` | functions whose decision count grew (report, not gate) |
| Structs | `./tools/struct_report.sh $L` | new repeated field groups (a shared struct candidate) |
| Callers | `./tools/callers.sh --exclude-tests <symbol> src --grammar-dir <dir>` | blast radius before changing a function's contract |
| Region benchmark | `./tools/regions_bench.sh $L` | after a change to `lasp regions` or its fixture grammars: correct / honest-ambiguous / wrong / unknown shares, boundary error, purity |
| Repomap | `./tools/repomap.sh [LASP_BINARY] [map\|search\|labels\|embed\|cache]` | ranked repo map/search/labels; runs on any git repo; guide in "Repository map" below, full usage in `--help` (`.repomap.toml`: `lasp grammars exclude max_file_bytes definition_field reference_field label_depth labels_file model_dir cache_dir cache_max_bytes tests edges`) |

Situational:
- Gates run through the runner: `./tools/gates.sh` (default tier = the gate table plus caps; `--reports` adds the report tier, `--models[=<list|all>]` the model tier, `--full` both; `--only <ids>` selects exactly). It writes a record (JSON + Markdown + logs) under `.gates/`; cite a result as the record path plus its Tree_Id, never retyped - `./tools/gates.sh --verify <record.json>` says `CURRENT` or `STALE`. The budget rule (caps, tiers, gate-vs-report, per-model forms) is "Verification budget" in [docs/testing.md](docs/testing.md).
- Engine changes that touch per-candidate bookkeeping: `./tools/scale_check.sh .bin/lasp $L` (human timing check; the `ScanStats` counter tests are the gate).
- Changes to the region rules or their Quint models: the replay of the checked-in traces in `zig build test` is the gate. Three reports, run inside `nix develop`, are not gates (`zig build test` stays free of Quint, Java and Node): `./tools/quint_check.sh` runs the models, Mutants, Witnesses and bounded Apalache checks; `./tools/quint_traces.sh --check` reports drift between the checked-in traces and the models and prints the traces cap line last (caps in `tools/caps.inc`); `./tools/quint_traces.sh --explore <model> <seed> <n>` replays fresh random traces against the real code. After changing a function with a `@quint_model` marker, `./tools/models.sh run <file>::<name> --only quint` runs the invariants that marker names (`docs/testing.md`, "Model ownership"). See [tests/quint/README.md](tests/quint/README.md).
- Token-vocabulary changes: the linear counter gate (`bytes_examined <= 16 * len`) and the adversarial quadratic bound live in `src/grammar/token_vocab_test.zig` and run inside `zig build test`; the Alloy laws `tests/alloy/token_vocab.als` replay there too. No separate command.
- Changes to the Alloy models (`tests/alloy/`): the replay of the checked-in solutions in `zig build test` is the gate. Three reports, run inside `nix develop`, are not gates (`zig build test` stays free of Alloy and Java): `./tools/alloy_check.sh` runs every model's assertions, Mutants and Witnesses and lints the `// Source:` lines; per-model forms `./tools/alloy_check.sh <model>.als` and `./tools/alloy_check.sh --command '<pattern>' <model>.als`, and `./tools/alloy_instances.sh --check --model <name>`, run one model or command group; `./tools/alloy_arch_check.sh` checks the live `@import` edges against `architecture.md`'s layering model (`architecture.als`); `./tools/alloy_instances.sh --check` reports drift between the checked-in solutions and the models and enforces the 512 KiB cap. After changing a file or function with an `@alloy_model` marker, `./tools/models.sh run <target> --only alloy` runs the commands that marker names, and `./tools/models.sh audit` lists which models are marked (`docs/testing.md`, "Model ownership"). See [tests/alloy/README.md](tests/alloy/README.md).
- Changes to imports or to which functions call which: regenerate the checked-in graphs with `nix develop --command make all` (`make deps` for `deps.dot`/`deps.svg`, `make deps-functions` for `deps-functions.dot`/`deps-functions.svg`; `LASP=`, `ENGINE=` override the binary and the Graphviz layout engine).

The report scripts are name-based. Every LASP report tool that excludes test code uses the shared list in `tools/test_files.inc` (`*_test.zig`, `*_test_helpers.zig`, `test_support.zig`, `feature.zig`) and the test-block grammar (`tools/grammars/zig_test_blocks.toml`). Reports that do not exclude test code may surface test helpers as production code; read such entries as test code.

**Dead-code report (LASP on its own `src/**/*.zig`):**
```bash
./tools/dead_code.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Section 1 `Unreferenced functions` lists production functions nothing mentions; exit 1 means section 1 is non-empty (outside the script's `ALLOWLIST`, initially `main`). Section 2 `Test-only functions` lists production functions mentioned only in tests (test blocks or test files; informational). Exit 2 is a usage or tool failure (missing or failing binary). It uses `tools/grammars/zig_test_blocks.toml` to find test blocks. The report is name-based, so it cannot see same-name collisions, write-only locals, test-only fields, transitively dead types, discarded parameters, or duplicate shapes.

**Reachability report (LASP on its own `src/**/*.zig`):**
```bash
./tools/reachable.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists production functions unreachable from `main` and from any mention in tests, over a name-based reference graph (an identifier token inside a function body is an edge; test files via `tools/test_files.inc` and test blocks via the test-block grammar supply the test roots). It catches chains only a dead function mentions, which the dead-code report cannot see. Attribution uses the nearest preceding start among function definitions and top-level declarations (column-0 `const`/`var`, `comptime {`; `tools/grammars/zig_toplevel.toml`), not grammar extents: after a function start a reference is an edge from that function, after a top-level declaration it is a file-level root. Exit 0 on a report, 2 on a usage or tool failure.

**Dead-patterns report (shipped grammars on `src/**` + `tests/fixtures/**`):**
```bash
./tools/dead_patterns.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Per grammar in `examples/grammars`, counts primary events per `[[patterns]]` entry (the `--provenance` pattern index, partials included) over the corpus and lists zero-fire patterns. A grammar with declared `[language] extensions` runs only on matching files; one without runs on the whole corpus. Zero means dead on this corpus, not necessarily dead — check the corpus really lacks the construct before deleting (a literal the tokenizer never emits shows up here too). Exit 0 on a report, 2 on a usage or tool failure.

**Hot-path report (LASP on its own `src/**/*.zig`):**
```bash
./tools/hot_paths.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Section 1 `Hot functions` ranks callees by production call sites, section 2 `Widest functions` ranks production functions by distinct callees, section 3 `Duplicate bodies` groups production functions whose normalized token sequences are identical (identifiers, keywords, strings and numbers collapsed) as factoring candidates. It uses `tools/grammars/zig_extent.toml` for function extents, the test-block grammar, and the shared test-file list (`tools/test_files.inc`) to exclude tests. Name-based, so same-name collisions and method-style calls count per name; clone detection finds token-shape clones, not near-misses. Exit 0 on a report, 2 on a usage or tool failure.

**Near-duplicate report (LASP on its own `src/**/*.zig`):**
```bash
./tools/near_dups.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists pairs of functions whose normalized token shapes are similar, not identical (difflib ratio over identifiers/keywords collapsed to `I`, strings to `S`, numbers to `N`, punctuation kept). Production code only by default (test files and test blocks skipped); `--include-tests` scans everything. `NEAR_DUP_THRESHOLD` (0.8), `NEAR_DUP_MIN_TOKENS` (8), `NEAR_DUP_TOP` (40) and `SCAN_GLOB` override the defaults. Complements the exact `Duplicate bodies` section of `hot_paths.sh`: it finds near-misses, but small functions can score high for shallow reasons, so read the pairs. A pair inside a test block is annotated with the test's name, which makes unrelated same-shape closures (local `prop` functions) easy to dismiss. Exit 0 on a report, 2 on a usage or tool failure.

**Region-benchmark report (`lasp regions` on `tests/fixtures/regions/bench/`):**
```bash
./tools/regions_bench.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Runs `lasp regions <file> --grammar-dir examples/grammars --jsonl --evidence` (the shipped grammars; set `POLYGLOT_GRAMMARS=<dir>` to try another grammar directory) on every benchmark source and compares each non-blank line's Outcome with its `<file>.truth` label (`start-end label` per line; a language, `unknown`, `prose`, or `a|b` for honest ambiguity). Prints per-fixture and total shares of correct, honest-ambiguous, wrong and unknown lines, answered precision, the mean boundary error (lines from each truth boundary to the nearest Region start) and Region purity. The definitions are in the script header. It measures the evidence model; it is not a gate. Exit 0 on a report, 2 on a usage or tool failure.

**Repository map (`tools/repomap.sh`, any git repository):**

Reach for it before reading unfamiliar code, or when you do not know which file holds what you need. It tells you where to look; `lasp query`/`parse` then answer exact questions about the files it names, and `callers.sh` gives the blast radius of one function. It is a report, not a gate. `./tools/repomap.sh --help` and `./tools/repomap.sh <map|search|labels|embed|cache> --help` print every option with its default and range, the output format, the exit codes and examples; the help works outside a repository.

Pick the command by the question (`L=.bin/lasp`, run from the top level):

| Question | Command | Read in the output |
|---|---|---|
| What is here, what matters most? | `./tools/repomap.sh $L map --budget 2000` | files best first, each with `line: source line` of its most referenced definitions |
| What is related to the file I am editing? | `./tools/repomap.sh $L map --seed src/query/evaluator.zig --budget 800` | the seed file first, then its neighbours in the reference graph |
| What surrounds a name or an area? | `./tools/repomap.sh $L map --ident query --budget 800` | files with `query` as a path segment and their neighbours; references to `query` weigh x10 |
| Where is X defined (I know a name or its words)? | `./tools/repomap.sh $L search "compare a numeric field value" --rank lexical --top 5` | `path:line name (kind) score`; here `src/query/evaluator.zig:145 numericCompare (function)` first |
| Where is the code that does X (a description)? | `./tools/repomap.sh $L search "innermost event covering a line" --embed --top 5` | here `src/cli/enclosing.zig:69 innermost` second, behind one miss; check the top few |
| Which areas exist? | `./tools/repomap.sh $L labels` | `label<TAB>count` rows (`dir:src/cli`, `cluster:...`), then the members of each label |
| Stay inside one area | `./tools/repomap.sh $L search evaluate --label dir:src/query --top 5`, `./tools/repomap.sh $L map --label dir:src/query --budget 600` | results only from that label; `map` ranks toward its files |
| Exact structure of a file it found | `$L query '*[name="resolveField"]' src/query/evaluator.zig -g examples/grammars/zig.toml --names-only` | `resolveField` |
| Who calls this function (blast radius)? | `./tools/callers.sh --exclude-tests numericCompare src --grammar-dir examples/grammars` | transitive callers as `file:line name`, then the totals |

Reading the output:
- Every report states what it was built from in one provenance line: `# built from: commit f1beb3b dirty 10; binary lasp 0.13.0 dfc73cab; config .repomap.toml 827edb42; grammars 20 986cd1e2` (an `embed` report and a `search --embed` that consulted the model add `; model <id> <8 hex>`, or `; model unavailable`). Fields: `commit <short sha> clean|dirty <n>` (`n` counts changed tracked paths, a rename counts 2; `commit none` in a repository without a commit); `binary <first line of lasp --version> <8 hex of the binary's sha256>`; `config <path> <8 hex>` or `config none`; `grammars <count> <8 hex>` over every grammar file the run can pass to `lasp`. The line holds no time, host or cache statistic, so it is the same for a cached and an uncached run. A map is stale when its commit differs from `git rev-parse --short HEAD`, when `dirty` is not 0 and you need the committed state, or when the binary or config hash differs from the ones you use now. It sees tracked files only (untracked files are not in the map), it hashes the binary file itself (a wrapper script is hashed, not the program it starts), and it does not hash `labels_file`.
- `map` starts with five `#` lines (the provenance line is the fifth): file count (and how many had a grammar), definitions and file items (a file without definitions is one item); files dropped per reason (`excluded`, `oversized`, `binary`, `missing`, `tests <n>`); `budget: used/limit tokens` and the PageRank iteration count; the caveat that same-named definitions are conflated. The body is a path line per file, best first, then its chosen definitions in line order.
- `search`, `labels` and the `embed` report print the provenance line first, so `search ... | head -1` returns that comment and the first result is the second line; `tail -n +2` or `grep -v '^# '` skips it. `search` prints one line per result after it: `path:line name (kind) score`. `kind` is the LASP event type (`function`, `pub_function`, `const`, ...) or `file`. The score is BM25 for `--rank lexical`, reciprocal-rank fusion for the default `fused` and for `--embed`, cosine similarity for `--rank embed`; compare scores only within one result list. A name equal to the whole query ranks first in every mode. Nothing found prints the provenance line, then `(no matches)`, with exit 0.
- Labels: `dir:<first two directory segments>`, `cluster:<three words>` from the reference graph (cluster names change as the code changes, so read them from `labels` instead of hard-coding them), and the rows of an optional `labels_file`.

Knobs:
- `--budget N` (default 1024) caps the map body in estimated tokens (`ceil(bytes/4)`); raise it to 2000-4000 for a first overview, keep 400-800 with `--seed`/`--ident`. `--budget 0` prints only the header.
- `search --top N` (default 20). `--rank lexical` is the better choice when the query contains words of the name; the default `fused` reorders the lexical top `max(--top, 20)` by the map rank, so it never adds an item that does not match the query well. `--embed` adds a static embedding and helps with descriptions.
- Embedding needs a one-time `./tools/repomap.sh $L embed --fetch-model` (about 64 MB, checksums verified, Python standard library only). Encoding needs the Python packages numpy, tokenizers and safetensors, which the `nix develop` shell provides; `map`, `search` without embedding and `labels` need only python3, git and `lasp`. This repository's `.repomap.toml` keeps the model in `.gates/repomap/models`; `./tools/repomap.sh $L embed` reports the model and the encode time. Without the model or those packages, `--embed` prints one stderr line (`embedding unavailable (...), using fused search`) and prints the default `fused` result.
- Cache: the output of every `lasp` call is cached, keyed by the file bytes, the grammar file, the call arguments and the `lasp` binary, so an unchanged file costs no `lasp` call and a changed file only its own calls. The output is byte-identical with or without the cache. `--no-cache` reads and writes nothing for one run (use it to rule the cache out). `./tools/repomap.sh $L cache stats` prints `cache`, `format`, `entries`, `bytes`, `limit` and `other formats`; `cache clear` deletes the entries and prints `cleared <n> entries, <bytes> bytes from <dir>`; `cache` takes no `--no-cache` and needs a git work tree like every subcommand. The directory is `$REPOMAP_CACHE_DIR`, else `cache_dir` (relative to the top level; this repository's `.repomap.toml` sets `.gates/repomap/cache`), else `$XDG_CACHE_HOME/repomap/lasp` (default `~/.cache/repomap/lasp`). That default is shared by every repository on the machine, so `cache clear` and the eviction in one repository also drop the entries of the others; they are recomputed on the next run. `cache_max_bytes` (1048576-1099511627776, default 268435456) bounds the size; a run that stored entries evicts the least recently used ones down to 80 % of it. A damaged entry is recomputed (one stderr note), an unwritable directory gives one `note: cache disabled:` line and the run continues, and a binary whose `--version` prints nothing or that cannot be read turns the cache off.
- `--include-tests` keeps test files and test blocks (dropped by default; the header then reads `tests included`). `--keep-going` skips a file whose `lasp` run fails, warns on stderr and adds `failed <n>` to the header instead of exiting 2. `--jobs N` (1-64, default `min(8, CPUs)`) sets the parallel `lasp` runs.

Configuration: `.repomap.toml` at the top level (or `--config <path>`), all keys optional: `lasp grammars exclude max_file_bytes definition_field reference_field label_depth labels_file model_dir cache_dir cache_max_bytes tests edges`. This repository's file sets `lasp`, the grammar list, excludes for generated files, `model_dir`, `cache_dir`, a `[tests]` table (`files` globs and the test-block `regions_grammar`) and one `[[edges]]` row for `@import` paths. A minimal file for another repository:
```toml
grammars = [".lasp/grammars"]
exclude = ["*.lock", "vendor/*"]
[tests]
files = ["*_test.*", "test/*"]
```
Without a config the tool uses `.lasp/grammars` when it exists and reports files without a grammar as file items. Exit 0 on success (including `(no matches)`), 2 on a usage error, a bad config, outside a git repository, a missing binary, a failed `lasp` run without `--keep-going`, or an unusable model.

**Function-size report (LASP on its own `src/**/*.zig`):**
```bash
./tools/function_sizes.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Section 1 `Largest functions (bytes)` ranks production functions by byte length (`body_end - start`), section 2 `Largest functions (lines)` ranks them by body line span, section 3 prints count, mean and median in both units. Uses `tools/grammars/zig_extent.toml`, the test-block grammar, and the shared test-file list (`tools/test_files.inc`). Name-based; a body-less declaration has no size. Exit 0 on a report, 2 on a usage or tool failure.

**Arity report (LASP on its own `src/**/*.zig`):**
```bash
./tools/arity_report.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists production functions with at least `MIN_PARAMS` (default 4) parameters, descending, plus totals. Uses `tools/grammars/zig_arity.toml` (a `[[patterns.count]]` table plus an extent for the closing `)`), the test-block grammar, and the shared test-file list (`tools/test_files.inc`). The count table yields the parameter-list item count; the report drops a trailing comma. Name-based. Exit 0 on a report, 2 on a usage or tool failure.

**Complexity report (LASP on its own `src/**/*.zig`):**
```bash
./tools/complexity_report.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Ranks production functions by cyclomatic-style complexity: `1 + decisions`, where decisions are `if`, `while`, `for`, `catch`, `orelse`, `and`, `or`, and `switch` (a `switch` counts once, not per prong). Two parses per file: function extents from `tools/grammars/zig_extent.toml`, branch points from `tools/grammars/zig_branches.toml`; a branch is attributed to the innermost enclosing function extent. Test blocks and test files are excluded (`tools/test_files.inc` + test-block grammar). Branch points outside any function extent are reported as a summary note. Name-based; same-name functions are reported per extent but not told apart by name. Rows read `<complexity> file:line name`. Report, not a gate. Exit 0 on a report, 2 on a usage or tool failure.

**Import-cycle report (LASP on its own `src/**/*.zig`):**
```bash
./tools/import_cycles.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Builds the module graph from `@import("*.zig")` and lists strongly-connected components (cycles), then the most-imported modules. Uses `tools/grammars/zig_imports.toml`. Non-relative imports (`std`, `build_options`) and paths outside the scan glob are ignored. Exit 0 no cycles, 1 at least one cycle, 2 on a usage or tool failure.

**Struct report (LASP on its own `src/**/*.zig`):**
```bash
./tools/struct_report.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists structs by declared field count, repeated field groups (same-typed field names co-occurring in at least two structs), and same-type clusters (at least three fields of one type). Uses `tools/grammars/zig_structs.toml`. Name-based: fields are attributed to the innermost enclosing `struct` by region, so method `self` parameters and nested structs are conflated. Exit 0 on a report, 2 on a usage or tool failure.

**Dependency-graph report (LASP on its own `src/**/*.zig`):**
```bash
./tools/dep_graph.sh zig-out/bin/lasp                 # module DOT to stdout
./tools/dep_graph.sh zig-out/bin/lasp -o deps.dot     # checked-in artifact
./tools/dep_graph.sh zig-out/bin/lasp --functions -o deps-functions.dot
```
Builds the module graph from `@import("*.zig")` (same grammar as the import-cycle report), or with `--functions` the function call graph (`call` events attributed to the nearest preceding `function`/`pub_function` definition start; `--top N`, default 50, seeds the most-connected functions, always keeps `main`, then adds their direct callers/callees so edges are not lost). Emits Graphviz DOT only; `-o` writes to a file, `--include-tests` adds `*_test.zig`/`*_test_helpers.zig`/`test_support.zig`, `--no-cluster` drops the per-directory clusters. Production nodes only by default. The repo keeps `deps.dot`/`deps.svg` and `deps-functions.dot`/`deps-functions.svg` (embedded in `README.md`); regenerate them with the `Makefile`: `nix develop --command make all` (or `make deps` / `make deps-functions`; `make LASP=<binary> ENGINE=fdp …` overrides the binary and the Graphviz layout engine, `make clean-deps` removes them). Graphviz is in the dev shell. Exit 0 on success, 2 on a usage or tool failure.

**Callers report (transitive callers of a symbol, any tree):**
```bash
./tools/callers.sh [--exclude-tests] <symbol> <path> [lasp flags]   # default binary: zig-out/bin/lasp
# single file: -g <grammar.toml>;  directory: --grammar-dir <dir>
```
Runs one `lasp query '*' <path> … --jsonl`, attributes each `call` to the nearest preceding `function`/`pub_function` definition start in the same file, then walks the reverse call graph. Prints `file:line name` per transitive caller definition site, then distinct names and sites. `--exclude-tests` drops events inside a `test` block using `tools/grammars/zig_test_blocks.toml` (Zig), which removes the test-local `prop` closures. Name-based: same-name functions in different files are conflated and method-style calls count under the method name. Exit 0 on a report (including none), 2 on a usage or tool failure.

**Public-API listing (LASP on its own `src/**/*.zig`):**
```bash
./tools/public_api.sh zig-out/bin/lasp [--depth N]   # default binary: .bin/lasp, default depth 0
```
Prints, per module in sorted path order, each public function (source order) with its `(line N)` and its docstring (`(no docstring)` when absent); a leading `//!` run is printed as the module header. Docstrings come from LASP's token stream (`parse --tokens --jsonl`): the run of consecutive `comment` tokens starting with `///` that ends on the line above the function, so a `///` inside a string literal is never a docstring. `--depth N` (integer >= 0) also prints the call tree below each public function: depth 1 is the direct callees, depth 2 their callees, and so on. Only functions defined in the scanned tree are shown (std and builtins are skipped), each with `file:line`; a callee already on the current branch is marked `(recursive)` and not expanded. Public means a `pub_function` event plus `pub inline/noinline/export/extern fn`, which the grammar reports as `function` and the tool recognizes by the `pub` prefix on the line; `pub fn` inside a struct counts, and names are plain, not container-qualified. Calls use the attribution rule of `reachable.sh` (nearest preceding function or top-level declaration start); test files (`tools/test_files.inc`) and `test` blocks are skipped. `SCAN_GLOB` overrides the scanned files. Name-based: same-name functions in different files are conflated (the site shows the first one plus `+N`), method-style calls count under the method name, and a body-less `extern fn` owns the calls up to the next definition. The regression check is `bash tests/fixtures/public_api/check.sh`. It is an exploration tool, not a gate or report in `tools/gates.catalog`. Exit 0 on a report, 2 on a usage or tool failure (bad `--depth`, unknown flag, missing binary).

**Union-read report (LASP on `src/grammar/loader.zig`):**
```bash
bash ./tools/union_reads.sh zig-out/bin/lasp src/grammar/loader.zig
```
Lists direct TOML union reads outside test blocks, using `tools/grammars/zig_union_reads.toml` and the test-block grammar. Exit 0 means none (every typed read goes through `src/grammar/toml_access.zig`), exit 1 means some were found, exit 2 is a usage or tool failure.

**Scaling check (LASP on generated Zig files):**
```bash
./tools/scale_check.sh .bin/lasp zig-out/bin/lasp
```
Times `parse --jsonl` on generated Zig files of 20k, 40k and 80k lines for an old and a new binary and prints the time ratio per doubling (near 2 is linear, near 4 is quadratic). It compares timing only, never output. Run it after engine changes that touch per-candidate bookkeeping. Timing is noisy, so it is a human check, not a gate; the `ScanStats` counter tests in `src/parser/engine.zig` are the gate.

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
