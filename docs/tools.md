# Tools reference

Per-tool detail for the report and check scripts in `tools/`. [AGENTS.md](../AGENTS.md) lists the gates and reports in one line each; this file holds what each tool measures, how to read its output and its limits. Each tool's own `--help` (or script header) is the place for the full flag list.

## Contents

- [Situational checks](#situational-checks)
- [Report conventions](#report-conventions)
- [Dead-code report](#dead-code-report)
- [Reachability report](#reachability-report)
- [Dead-patterns report](#dead-patterns-report)
- [Hot-path report](#hot-path-report)
- [Near-duplicate report](#near-duplicate-report)
- [Region-benchmark report](#region-benchmark-report)
- [Repository map](#repository-map)
- [Commit-message writer](#commit-message-writer)
- [Function-size report](#function-size-report)
- [Arity report](#arity-report)
- [Complexity report](#complexity-report)
- [Test-time report](#test-time-report)
- [Import-cycle report](#import-cycle-report)
- [Struct report](#struct-report)
- [Dependency-graph report](#dependency-graph-report)
- [Callers report](#callers-report)
- [Public-API listing](#public-api-listing)
- [Union-read report](#union-read-report)
- [Scaling check](#scaling-check)

## Situational checks

- Gates run through the runner: `./tools/gates.sh` (default tier = the gate table in [AGENTS.md](../AGENTS.md) plus caps; `--reports` adds the report tier, `--models[=<list|all>]` the model tier, `--full` both; `--only <ids>` selects exactly). The default tier's `alloy_instances` row runs `./tools/alloy_instances.sh --check --changed`; the full `--check` is the `alloy_instances_full` row of the models tier (`--full`, or `--models`, which also selects it). It writes a record (JSON + Markdown + logs) under `.gates/`; cite a result as the record path plus its Tree_Id, never retyped - `./tools/gates.sh --verify <record.json>` says `CURRENT` or `STALE`. The budget rule (caps, tiers, gate-vs-report, per-model forms) is "Verification budget" in [testing.md](testing.md). `tools/gates.sh` needs bash 4 or newer (the macOS system bash is 3.2 and fails at `declare -A`); run them inside `nix develop`. Python test files need a real stdin: start them with `</dev/null` when launched with `nohup` or from another tool.
- Engine changes that touch per-candidate bookkeeping: `./tools/scale_check.sh .bin/lasp $L` (human timing check; the `ScanStats` counter tests are the gate).
- Changes to the region rules or their Quint models: the replay of the checked-in traces in `zig build test` is the gate. Three reports, run inside `nix develop`, are not gates (`zig build test` stays free of Quint, Java and Node): `./tools/quint_check.sh` runs the models, Mutants, Witnesses and bounded Apalache checks; `./tools/quint_traces.sh --check` reports drift between the checked-in traces and the models and prints the traces cap line last (caps in `tools/caps.inc`); `./tools/quint_traces.sh --explore <model> <seed> <n>` replays fresh random traces against the real code. After changing a function with a `@quint_model` marker, `./tools/models.sh run <file>::<name> --only quint` runs the invariants that marker names (`docs/testing.md`, "Model ownership"). See [tests/quint/README.md](../tests/quint/README.md).
- Token-vocabulary changes: the linear counter gate (`bytes_examined <= 16 * len`) and the adversarial quadratic bound live in `src/grammar/token_vocab_test.zig` and run inside `zig build test`; the Alloy laws `tests/alloy/token_vocab.als` replay there too. No separate command.
- Changes to the Alloy models (`tests/alloy/`): the replay of the checked-in solutions in `zig build test` is the gate. Three reports, run inside `nix develop`, are not gates (`zig build test` stays free of Alloy and Java): `./tools/alloy_check.sh` runs every model's assertions, Mutants and Witnesses and lints the `// Source:` lines; per-model forms `./tools/alloy_check.sh <model>.als` and `./tools/alloy_check.sh --command '<pattern>' <model>.als`, and `./tools/alloy_instances.sh --check --model <name>`, run one model or command group; `./tools/alloy_arch_check.sh` checks the live `@import` edges against `architecture.md`'s layering model (`architecture.als`); `./tools/alloy_instances.sh --check` reports drift between the checked-in solutions and the models and enforces the 512 KiB cap. It runs one `alloy6` process per pinned command, up to `--jobs N` at once (default 4), and prints in the order of its pinned list whatever N is; `alloy6 exec` accepts only one `-c` per process. `--check --changed` (what the default gate tier runs) re-checks only the models whose fingerprint differs from the one recorded under `.gates/models/`; the fingerprint covers the model, its local `open` targets, its pinned command names, its instance files and the `alloy6`/`java` version lines, and not the export code in the script or an Alloy or JVM option, so the full `--check` stays the check for those. A fresh checkout or worktree has no fingerprints and checks every model on its first run. After changing a file or function with an `@alloy_model` marker, `./tools/models.sh run <target> --only alloy` runs the commands that marker names, and `./tools/models.sh audit` lists which models are marked (`docs/testing.md`, "Model ownership"). See [tests/alloy/README.md](../tests/alloy/README.md).
- Changes to imports or to which functions call which: regenerate the checked-in graphs with `nix develop --command make all` (`make deps` for `deps.dot`/`deps.svg`, `make deps-functions` for `deps-functions.dot`/`deps-functions.svg`; `LASP=`, `ENGINE=` override the binary and the Graphviz layout engine).

## Report conventions

The report scripts are name-based. Every LASP report tool that excludes test code uses the shared list in `tools/test_files.inc` (`*_test.zig`, `*_test_helpers.zig`, `test_support.zig`, `feature.zig`) and the test-block grammar (`tools/grammars/zig_test_blocks.toml`). Reports that do not exclude test code may surface test helpers as production code; read such entries as test code. Attribution lives in one place, `tools/lasp_toolkit.py`: `make_attributor` (nearest preceding definition or top-level start), `make_enclosing_region` (innermost extent containing a point; also behind `make_in_test`) and `make_containing_regions` (every extent containing a span). Report scripts import these instead of keeping local `bisect` scans.

**Hits that are by design.** The reports are name-based and flag these on every run; none is a defect. `Automaton` is a comptime generic type, not a long function. The wrappers between `automaton.zig` and `compiler.zig` delegate on purpose (the automaton is self-contained). `matchersEqual` exists once per matcher type. Small lookups (`findTable`, `findCapture`, `matchesAny`) repeat over different element types in different module roots; a generic plus a named module costs more than the copies. `errorLineFormat` and `hintLineFormat` are tiny comptime helpers and the `error:` rule is pinned. `tryMatchComment`, the recognizer `match`, `resolveVocabulary` and `parseSequenceElementK` are core rules with a documented order and a model or counter gate; splitting them risks the linear-time invariant and error precedence. Data tables and their validators (`command_specs`, `formatCliError`) are long by nature. A function named `run`, `prop` closures in tests, and a short private name such as `replace` collect unrelated callees because the reports match names. Zero-fire rows in `dead_patterns` mean "dead on this corpus": grammars for languages the corpus lacks (for example `.antt`, `.blood`, `.rattle`) show many.
## Dead-code report

**Dead-code report (LASP on its own `src/**/*.zig`):**
```bash
./tools/dead_code.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Section 1 `Unreferenced functions` lists production functions nothing mentions. Section 2 `Test-only functions` lists production functions mentioned only in tests (test blocks or test files). `tools/*.zig` generators (such as `tools/gen_usage_docs.zig`) count as production mentions but contribute no definitions. Exit 1 means section 1 lists a name outside the script's `ALLOWLIST` (initially `main`) or section 2 lists a name outside `TEST_ONLY_ALLOWLIST` (initially empty; same format, one reason per entry). A test-only function belongs in test code, or its test should use another function, so the allowlist needs a strong reason per entry. Exit 2 is a usage or tool failure (missing or failing binary). It uses `tools/grammars/zig_test_blocks.toml` to find test blocks. The report is name-based, so it cannot see same-name collisions, write-only locals, test-only fields, transitively dead types, discarded parameters, or duplicate shapes.

## Reachability report

**Reachability report (LASP on its own `src/**/*.zig`):**
```bash
./tools/reachable.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists production functions unreachable from `main` and from any mention in tests, over a name-based reference graph (an identifier token inside a function body is an edge; test files via `tools/test_files.inc` and test blocks via the test-block grammar supply the test roots). It catches chains only a dead function mentions, which the dead-code report cannot see. Attribution uses the nearest preceding start among function definitions and top-level declarations (column-0 `const`/`var`, `comptime {`; `tools/grammars/zig_toplevel.toml`), not grammar extents: after a function start a reference is an edge from that function, after a top-level declaration it is a file-level root. Exit 0 on a report, 2 on a usage or tool failure.

## Dead-patterns report

**Dead-patterns report (shipped grammars on `src/**` + `tests/fixtures/**`):**
```bash
./tools/dead_patterns.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Per grammar in `examples/grammars`, counts primary events per `[[patterns]]` entry (the `--provenance` pattern index, partials included) over the corpus and lists zero-fire patterns. A grammar with declared `[language] extensions` runs only on matching files; one without runs on the whole corpus. Zero means dead on this corpus, not necessarily dead — check the corpus really lacks the construct before deleting (a literal the tokenizer never emits shows up here too). Exit 0 on a report, 2 on a usage or tool failure.

## Hot-path report

**Hot-path report (LASP on its own `src/**/*.zig`):**
```bash
./tools/hot_paths.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Section 1 `Hot functions` ranks callees by production call sites, section 2 `Widest functions` ranks production functions by distinct callees, section 3 `Duplicate bodies` groups production functions whose normalized token sequences are identical (identifiers, keywords, strings and numbers collapsed) as factoring candidates. It uses `tools/grammars/zig_extent.toml` for function extents, the test-block grammar, and the shared test-file list (`tools/test_files.inc`) to exclude tests. Each call is attributed to every function extent that contains it (nested extents included). Name-based, so same-name collisions and method-style calls count per name; clone detection finds token-shape clones, not near-misses. Exit 0 on a report, 2 on a usage or tool failure.

## Near-duplicate report

**Near-duplicate report (LASP on its own `src/**/*.zig`):**
```bash
./tools/near_dups.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists pairs of functions whose normalized token shapes are similar, not identical (difflib ratio over identifiers/keywords collapsed to `I`, strings to `S`, numbers to `N`, punctuation kept). Production code only by default (test files and test blocks skipped); `--include-tests` scans everything. `NEAR_DUP_THRESHOLD` (0.8), `NEAR_DUP_MIN_TOKENS` (8), `NEAR_DUP_TOP` (40) and `SCAN_GLOB` override the defaults. Complements the exact `Duplicate bodies` section of `hot_paths.sh`: it finds near-misses, but small functions can score high for shallow reasons, so read the pairs. A pair inside a test block is annotated with the test's name, which makes unrelated same-shape closures (local `prop` functions) easy to dismiss. Exit 0 on a report, 2 on a usage or tool failure.

## Region-benchmark report

**Region-benchmark report (`lasp regions` on `tests/fixtures/regions/bench/`):**
```bash
./tools/regions_bench.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Runs `lasp regions <file> --grammar-dir examples/grammars --jsonl --evidence` (the shipped grammars; set `POLYGLOT_GRAMMARS=<dir>` to try another grammar directory) on every benchmark source and compares each non-blank line's Outcome with its `<file>.truth` label (`start-end label` per line; a language, `unknown`, `prose`, or `a|b` for honest ambiguity). Prints per-fixture and total shares of correct, honest-ambiguous, wrong and unknown lines, answered precision, the mean boundary error (lines from each truth boundary to the nearest Region start) and Region purity. The definitions are in the script header. It measures the evidence model; it is not a gate. Exit 0 on a report, 2 on a usage or tool failure.

## Repository map

**Repository map (`tools/repomap.sh`, any git repository):**

Reach for it before reading unfamiliar code, or when you do not know which file holds what you need. It tells you where to look; `lasp query`/`parse` then answer exact questions about the files it names, and `callers.sh` gives the blast radius of one function. It is a report, not a gate. `./tools/repomap.sh --help` and `./tools/repomap.sh <map|search|labels|embed|cache|impact> --help` print every option with its default and range, the output format, the exit codes and examples; the help works outside a repository.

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
| What does my change affect (run it after editing, before finishing)? | `./tools/repomap.sh $L impact`, `./tools/repomap.sh $L impact src/query/evaluator.zig --budget 800` | changed names, dependent files with `d<n>` and score, test guards, and confirm commands; read refs/mentions and run the confirm `lasp query` lines |

Reading the output:
- Every report states what it was built from in one provenance line: `# built from: commit f1beb3b dirty 10; binary lasp 0.13.0 dfc73cab; config .repomap.toml 827edb42; grammars 20 986cd1e2` (an `embed` report and a `search --embed` that consulted the model add `; model <id> <8 hex>`, or `; model unavailable`). Fields: `commit <short sha> clean|dirty <n>` (`n` counts changed tracked paths, a rename counts 2; `commit none` in a repository without a commit); `binary <first line of lasp --version> <8 hex of the binary's sha256>`; `config <path> <8 hex>` or `config none`; `grammars <count> <8 hex>` over every grammar file the run can pass to `lasp`. The line holds no time, host or cache statistic, so it is the same for a cached and an uncached run. A map is stale when its commit differs from `git rev-parse --short HEAD`, when `dirty` is not 0 and you need the committed state, or when the binary or config hash differs from the ones you use now. It sees tracked files only (untracked files are not in the map), it hashes the binary file itself (a wrapper script is hashed, not the program it starts), and it does not hash `labels_file`.
- `map` starts with five `#` lines (the provenance line is the fifth): file count (and how many had a grammar), definitions and file items (a file without definitions is one item); files dropped per reason (`excluded`, `oversized`, `binary`, `missing`, `tests <n>`); `budget: used/limit tokens` and the PageRank iteration count; the caveat that same-named definitions are conflated. The body is a path line per file, best first, then its chosen definitions in line order.
- `search`, `labels`, `impact` and the `embed` report print the provenance line first, so `search ... | head -1` returns that comment and the first result is the second line; `tail -n +2` or `grep -v '^# '` skips it. `search` prints one line per result after it: `path:line name (kind) score`. `kind` is the LASP event type (`function`, `pub_function`, `const`, ...) or `file`. The score is BM25 for `--rank lexical`, reciprocal-rank fusion for the default `fused` and for `--embed`, cosine similarity for `--rank embed`; compare scores only within one result list. A name equal to the whole query ranks first in every mode. Nothing found prints the provenance line, then `(no matches)`, with exit 0.
- Labels: `dir:<first two directory segments>`, `cluster:<three words>` from the reference graph (cluster names change as the code changes, so read them from `labels` instead of hard-coding them), and the rows of an optional `labels_file`.
- `impact` prints six `#` header lines (counts, `source`, `not mapped`, names walked/not walked, `budget used/limit`, relevance caveat), then `changed` / `dependents` / `guards` / `confirm` sections. A dependent row shows `d<n>` (hop distance) and a score; `refs` are identifier references to a name the changed file defines, `mentions` are name mentions not classified as ref-field hits, and a row that has names and also a path edge ends with `path <weight>` (the summed weight of its path and configured edges; `path` alone means a path-only row). Path-mention edges from a file with no Definition (prose, data, scripts without functions) weigh a tenth, like identifier edges from such a file, so a quoted path in a README no longer outweighs call edges; configured `[[edges]]` are not damped. A changed line is attributed to the outermost Definition, the one at column 0 (a method belongs to its struct or class, a closure to its function); the name-defining file sets, the score divisors and the common-name rule still count nested Definitions. To reach the callers of a nested name, run `impact --ident <method>`. `*` marks a name with 2-5 defining files; such a name is walked, and a name defined in more than 5 files is not walked. `[test]` marks a changed test file; `(test region)` marks a guard inside a test region. A `changed` row of a test file, and of a code file whose test region changed, also lists the test names the hunks touched (`names`, `removed`; `test names`, `test removed` for a region): the definitions of a test file and the named blocks of the test-regions grammar (run on the changed test files too), for example a Zig `test "name"`, read from the old and the new file. Those names are reported under `changed` only; they add no dependents and no guards. Other tools import the same facts instead of parsing the text: `repomap.impact_result(argv, cwd, lasp)` returns a `repomap_impact.ImpactResult` (`changes`, `details` with one `Detail` per mapped file holding the `NameDelta` of added, removed and modified production names and test names, the line spans of those names on the new and the old side, and `refs`: the names the changed lines reference more or less often than before, counted on the events of the reference field; `dependents`, `guards`, `stats`). `not mapped`/`file-level`/`removed` explain why a change is broad or name-less. Confirm with the printed `lasp query` commands; exhaustive coverage needs `lasp query` or `./tools/callers.sh --exclude-tests <symbol> src --grammar-dir examples/grammars`.
- Impact is relevance, not coverage: name-based edges, same-named definitions conflated, only the file set is read, no callers inside the changed files, depth 2 reaches nearly every file for hub files, a changed decorator or attribute line is attributed to the Definition before it, a block comment that spans lines above a Definition is not a leading comment, `git` 2.28 or later, a changed line in a test region touches no production name (its test names are listed, see above), a name defined only in tests cannot be walked. Input combinations: default diff vs `HEAD` (untracked named, not scanned), `--base <rev>`, explicit paths, `--ident <name>` (names only), `--base <rev> --ident <name>`, and `--base` with paths is rejected (`./<path>` for a path starting with `-`).

Knobs:
- `--budget N` (default 1024) caps the map body in estimated tokens (`ceil(bytes/4)`); raise it to 2000-4000 for a first overview, keep 400-800 with `--seed`/`--ident`. `--budget 0` prints only the header.
- `search --top N` (default 20). `--rank lexical` is the better choice when the query contains words of the name; the default `fused` reorders the lexical top `max(--top, 20)` by the map rank, so it never adds an item that does not match the query well. The pool exists because graph rank alone favours definitions whose name is common in the tree (`std`, `path`), since references are matched by name only, and it out-voted a lexically perfect but rarely referenced target. The pool size is not at a cliff (mean reciprocal rank on a 16-query set stayed within 0.44 to 0.46 for pools of 10 to 30), so 20 was chosen by rationale, not tuned. With `--embed` the three-way fusion keeps the graph rank over all candidates, because pooling lowered its score. `--embed` adds a static embedding and helps with descriptions.
- `impact`: `--base <rev>` (diff vs revision; cannot be used with paths), `--ident <name>` (repeatable, name/path seed; the way to walk a method or closure that a hunk only reaches through its owner), `--depth <n>` (1-3, default 1), `--whole-file` (treat each changed file as whole), `--budget N` (default 1024), and explicit paths. For a pull-request view use `--base "$(git merge-base main HEAD)"`.
- Embedding needs a one-time `./tools/repomap.sh $L embed --fetch-model` (about 64 MB, checksums verified, Python standard library only). Encoding needs the Python packages numpy, tokenizers and safetensors, which the `nix develop` shell provides; `map`, `search` without embedding and `labels` need only python3, git and `lasp`. This repository's `.repomap.toml` keeps the model in `.gates/repomap/models`; `./tools/repomap.sh $L embed` reports the model and the encode time. Without the model or those packages, `--embed` prints one stderr line (`embedding unavailable (...), using fused search`) and prints the default `fused` result.
- Cache: the output of every `lasp` call is cached, keyed by the file bytes, the grammar file, the call arguments and the `lasp` binary, so an unchanged file costs no `lasp` call and a changed file only its own calls. The output is byte-identical with or without the cache. `--no-cache` reads and writes nothing for one run (use it to rule the cache out). `./tools/repomap.sh $L cache stats` prints `cache`, `format`, `entries`, `bytes`, `limit` and `other formats`; `cache clear` deletes the entries and prints `cleared <n> entries, <bytes> bytes from <dir>`; `cache` takes no `--no-cache` and needs a git work tree like every subcommand. The directory is `$REPOMAP_CACHE_DIR`, else `cache_dir` (relative to the top level; this repository's `.repomap.toml` sets `.gates/repomap/cache`), else `$XDG_CACHE_HOME/repomap/lasp` (default `~/.cache/repomap/lasp`). That default is shared by every repository on the machine, so `cache clear` and the eviction in one repository also drop the entries of the others; they are recomputed on the next run. `cache_max_bytes` (1048576-1099511627776, default 268435456) bounds the size; a run that stored entries evicts the least recently used ones down to 80 % of it. A damaged entry is recomputed (one stderr note), an unwritable directory gives one `note: cache disabled:` line and the run continues, and a binary whose `--version` prints nothing or that cannot be read turns the cache off.
- `--include-tests` keeps test files and test blocks (dropped by default; the header then reads `tests included`). `--keep-going` skips a file whose `lasp` run fails, warns on stderr and adds `failed <n>` to the header instead of exiting 2. `--jobs N` (1-64, default `min(8, CPUs)`) sets the parallel `lasp` runs. For `impact`, untracked files are named but not scanned and the agent runs no `git add`; `--include-tests`/`--seed` are rejected.

Configuration: `.repomap.toml` at the top level (or `--config <path>`), all keys optional: `lasp grammars exclude max_file_bytes definition_field reference_field label_depth labels_file model_dir cache_dir cache_max_bytes tests edges`. This repository's file sets `lasp`, the grammar list, excludes for generated files, `model_dir`, `cache_dir`, a `[tests]` table (`files` globs and the test-block `regions_grammar`) and one `[[edges]]` row for `@import` paths. A minimal file for another repository:
```toml
grammars = [".lasp/grammars"]
exclude = ["*.lock", "vendor/*"]
[tests]
files = ["*_test.*", "test/*"]
```
Without a config the tool uses `.lasp/grammars` when it exists and reports files without a grammar as file items. Exit 0 on success (including `(no matches)`), 2 on a usage error, a bad config, outside a git repository, a missing binary, a failed `lasp` run without `--keep-going`, or an unusable model.

## Commit-message writer
**Commit-message writer (`tools/commit_msg.sh`, any git repository, inside `nix develop` on aarch64-darwin):**
```bash
git add -p && nix develop --command ./tools/commit_msg.sh | git commit -F -
nix develop --command ./tools/commit_msg.sh --commits 12 --temperature 0 --max-len 60 --body
```
Writes the message of the current change. Rules decide the type and the scope; a local model writes only the text after the prefix (`tools/commit_msg_facts.py` holds the rules, facts and checks). The change is the staged diff; with nothing staged it is the working tree against HEAD, with a note on stderr. Untracked files are not in the diff. M (`--max-len`, default 72) is the longest subject line in characters, prefix included; the body is off unless `--body` (then at most 3 lines). T (`--temperature`, default 0.2) and the seed make a run repeatable at 0. `--dump-prompt` prints the derived type, scope and prefix, the size of each input and the exact prompt to stderr before the model runs. stdout is the message only; every note and error is one stderr line.

**Type** (first matching rule wins; the model never picks it):
1. Every changed file is documentation (`.md`, `.rst`, `.txt`, `.adoc`, `docs/`): `docs`.
2. The diff adds an entry to CHANGELOG `[Unreleased]`: section `Added` gives `feat`, `Fixed` or `Security` gives `fix`, any other section gives `refactor` (`Added` wins over `Fixed` when both occur).
3. Only tests (and docs) changed: `refactor` when definitions or tests were removed or more lines were removed than added, else `test`. Test files are the `[tests] files` globs of `.repomap.toml`.
4. Anything else without a CHANGELOG entry (in this repository that means nothing user-visible changed): `feat` when files or definitions were added and none removed, else `refactor`.

**Prefix and scope** follow the history, not a fixed convention. The subject gets `type: ` only when one of the newest 5 commit subjects has a prefix with a known type (`feat fix refactor docs test chore perf`), and `(scope)` only when at least half of the prefixed subjects among the last N (`--commits`, default 8) carry one. The scope is one word, never a path: `test` for a tests-only change, else the directory below `src`, `lib`, `pkg`, `app`, `source`, `internal` or `cmd` that all changed code files share, else none. With `--commits 0` or a plain history there is no prefix.

**Facts the model gets.** The structure of the change comes only from `repomap impact` (`repomap.impact_result`); the writer extracts no names itself. From impact: the changed files with A/M/D, whether all are tests or docs, and per file the definitions and the tests (test files and test regions) added, removed and modified, plus the code that uses the changed names (dependents) and the tests that mention them (guards). From git: line counts. From the CHANGELOG: the `[Unreleased]` lines the diff adds, which state the intent. Then a diff excerpt of `--diff-bytes`: no diff headers, every file gets an equal share, hunks that change a name impact reported come first and carry those names on their `@@` line, grouped by what impact says happened to each (`[removes: a; edits: b]`, also `adds`), hunks that add lines before hunks that only remove lines (a pure removal is cut to 400 bytes, since the facts already name what it removed), more names first, an edit before a pure addition; hunks in no changed name (imports, file headers, prose) come last, and each file prints its hunks in that order. Impact reads the working tree against `HEAD`; when the index differs from the working tree (`git add -p`) the tool says so on stderr, and the names come from the working tree. The repo map and labels are not part of the prompt. A draft from the CHANGELOG entry is in the prompt when there is one; without an entry the model gets no name-list draft.

**What the model is asked for**: the purpose and effect of the change in one clause, not a list of identifiers or files, with at most one or two identifiers when they are the point.

**Few-shot examples**: `--shots K` (default 3) older commits of the repository as input/output pairs (changed files with status, and the subject without its prefix). They are the K nearest to the change by the repomap static embedding of the changed paths plus the added CHANGELOG text, when numpy, tokenizers and the model of `repomap.sh embed --fetch-model` are available (`REPOMAP_MODEL_DIR`); otherwise the K most recent commits, with a note on stderr.

**Check**: the text must be non-empty, within M minus the prefix, carry no type prefix of its own (a copy of the tool's own prefix is dropped instead), name no path or identifier (backticked, `snake_case`, `camelCase`, `a.b`, `file.ext`) that is absent from the facts, the diff excerpt and the related code and tests, not be only a list of at least two names or files (after the verb, `and`, `or` and articles every word is a changed name, a file stem or identifier-like: `add JOBS, run_one`, `update subject, p, diff`; a relation word such as `with`, `to` or `from` makes it a statement, so `replace partsEqual with deepEql` passes), and not equal, ignoring case, punctuation and type prefix, a few-shot example or one of the recent subjects. A rejected text is retried once with the reason. If the retry is only too long, it is cut at the last word boundary; any other second rejection prints the deterministic draft with a note on stderr (exit 0). The model runs through mlx-lm in a child process of `--python` (default `$COMMIT_MSG_PYTHON`, else the interpreter running the tool). Run the tool from `nix develop`; the model part needs Apple Silicon. On aarch64-darwin only, the dev shell's `python3` has `mlx-lm` from nixpkgs and `mlx` from the official PyPI wheels (`mlx` plus `mlx-metal`, pinned by hash in `flake.nix`), because nixpkgs builds `mlx` without Metal and a CPU run takes minutes. Other platforms' shells still evaluate, without mlx. The model runs with `--model` (default `$COMMIT_MSG_MODEL`, else `mlx-community/Qwen2.5-1.5B-Instruct-4bit`), and a `--timeout` (default 180 s, applied to each model run, so a retry can double it). Model files come from the Hugging Face cache (`HF_HOME`); the tool installs neither mlx-lm nor a model. Only `tools/commit_msg_mlx.py` imports mlx, so the rest runs, and its tests (`python3 tools/commit_msg_test.py`, stub generator, no model) pass, without it. English only. It is a developer aid, not a gate, and not part of LASP. Exit 0 with the message printed, 2 on a usage error, no changes, a repomap failure, a missing mlx-lm, or a model failure or timeout.
**Golden-set replay (`tools/commit_msg_eval.sh`, opt-in, not a gate, inside `nix develop`):** replays the writer on past commits listed in `tools/commit_msg_golden.txt` (`<sha> <expected type|?>`, the type read from the real subject). For each commit its own diff is staged on its parent in a scratch clone under `/tmp/commit_msg_eval` (the repository is never checked out), then the old tool (`tools/` of `--old-rev`, default the merge-base of HEAD and `main`) and the current checkout's tool each write a message at temperature 0.
```bash
nix develop --command ./tools/commit_msg_eval.sh --out /tmp/eval.md
nix develop --command ./tools/commit_msg_eval.sh --patch c5cc050 refactor /tmp/staged.patch --model mlx-community/Qwen2.5-3B-Instruct-4bit
```
The report has one row per commit (real subject, old output, new output) and five verdicts per side. `type`: `yes` or `no` against the expected type, or `not-knowable` when the rules cannot know it from the diff (the derived rule is not docs-only, a CHANGELOG entry or tests-only; old tool outputs count `no` when they carry no type prefix). `path scope`: the first line has a `(scope)` that contains `/` or `.`. `invented`: a path or identifier of the message that occurs nowhere in the commit's diff or changed paths. `names list`: the subject is only a list of names or files (the writer's own check, with the change's changed names). `copied`: the subject equals one of the 200 subjects before the commit. Counts follow the table; the last two are lower-is-better. `--patch BASE TYPE FILE` adds a change that is not committed (a staged diff saved with `git diff --cached`). A run takes about a minute per commit and model. Unit tests of the scoring helpers are in `tools/commit_msg_test.py`.

**Measured behavior and model choice.** The default is `Qwen2.5-1.5B-Instruct` (4-bit, Apache-2.0, about 0.9 GB, about 4 s for a fresh process and one message). A 3B model of the same family wrote better subjects in a trial on recent commits (about 1.75 GB, 5.5 to 7 s per fresh process) but carries a research-only licence; check it before sharing. A 7B model scored below the 3B one at 1.6 times the latency and twice the memory, and models of 0.5B or below were at or below the rules-only draft. Temperature 0 already passes the check for the 3B model; a higher temperature only adds invented names. The few-shot source matters more than temperature: nearest-by-embedding examples beat the most recent ones for every model of 1.5B and up, and examples need only the changed paths and the CHANGELOG text, so no `impact` run is needed per example. A larger model does not repair a wrong input: on a test-only refactor the 3B model described an added import as a new module until impact reported the test names. Rules, not the model, choose the type; when the history carries prefixes the model's own type choice matched the rule less often and ran past the length limit in about a quarter of outputs. The model runs in a child process of the dev shell's interpreter, not a server, and the run has a timeout because rare multi-minute stalls were seen. Known limits: `docs/backlog.md`, "Commit-message writer follow-ups".

## Function-size report

**Function-size report (LASP on its own `src/**/*.zig`):**
```bash
./tools/function_sizes.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Section 1 `Largest functions (bytes)` ranks production functions by byte length (`body_end - start`), section 2 `Largest functions (lines)` ranks them by body line span, section 3 prints count, mean and median in both units. Uses `tools/grammars/zig_extent.toml`, the test-block grammar, and the shared test-file list (`tools/test_files.inc`). Name-based; a body-less declaration has no size. Exit 0 on a report, 2 on a usage or tool failure.

## Arity report

**Arity report (LASP on its own `src/**/*.zig`):**
```bash
./tools/arity_report.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists production functions with at least `MIN_PARAMS` (default 4) parameters, descending, plus totals. Uses `tools/grammars/zig_arity.toml` (a `[[patterns.count]]` table plus an extent for the closing `)`), the test-block grammar, and the shared test-file list (`tools/test_files.inc`). The count table yields the parameter-list item count; the report drops a trailing comma. Name-based. Exit 0 on a report, 2 on a usage or tool failure.

## Complexity report

**Complexity report (LASP on its own `src/**/*.zig`):**
```bash
./tools/complexity_report.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Ranks production functions by cyclomatic-style complexity: `1 + decisions`, where decisions are `if`, `while`, `for`, `catch`, `orelse`, `and`, `or`, and `switch` (a `switch` counts once, not per prong). Two parses per file: function extents from `tools/grammars/zig_extent.toml`, branch points from `tools/grammars/zig_branches.toml`; a branch is attributed to the innermost enclosing function extent. Test blocks and test files are excluded (`tools/test_files.inc` + test-block grammar). Branch points outside any function extent are reported as a summary note. Name-based; same-name functions are reported per extent but not told apart by name. Rows read `<complexity> file:line name`. Report, not a gate. Exit 0 on a report, 2 on a usage or tool failure.

## Test-time report

**Test-time report (the unit-test and feature-test binaries):**
```bash
./tools/test_times.sh [--top N] [--no-build] [--bin <binary>] [--skip-features]
```
Runs `zig build test-bin` (installs `zig-out/test-bin/lasp-tests` and `lasp-feature-tests`, runs no test; `--no-build` reuses them), then runs the unit-test binary without `--listen` so the default runner prints `N/M <name>...` before each test. It stamps the arrival of each such text; a test's time is the gap to the next one. Three sections follow a header with the date, the load average and the commit: `Slowest tests` (top N, default 20), `Per module` (the part of the test name before `.test.`) and `Per feature file` (each `.feature` file run alone through `LASP_FEATURE`, with its Scenario count; the sum is checked against one unfiltered run and a mismatch prints a `warning:`). Each table is sorted by seconds, ties by name. Limits: wall time, so machine load counts (read the load line); a gap includes runner overhead and output flushing; a property test is one row, not one per iteration; a feature row is a separate process, so it includes process start; the run takes about as long as `zig build test`. A new entry in the top list (for example a property that spawns `lasp` in every iteration) is a regression. Report, not a gate. Exit 0 on a report (a failing test binary is printed with its exit status), 2 on a usage error, a missing tool or binary, or a failed build.

## Import-cycle report

**Import-cycle report (LASP on its own `src/**/*.zig`):**
```bash
./tools/import_cycles.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Builds the module graph from `@import("*.zig")` and lists strongly-connected components (cycles), then the most-imported modules. Uses `tools/grammars/zig_imports.toml`. Non-relative imports (`std`, `build_options`) and paths outside the scan glob are ignored. Exit 0 no cycles, 1 at least one cycle, 2 on a usage or tool failure.

## Struct report

**Struct report (LASP on its own `src/**/*.zig`):**
```bash
./tools/struct_report.sh zig-out/bin/lasp   # default binary: .bin/lasp
```
Lists structs by declared field count, repeated field groups (same-typed field names co-occurring in at least two structs), and same-type clusters (at least three fields of one type). Uses `tools/grammars/zig_structs.toml`. Name-based: fields are attributed to the innermost enclosing `struct` by region, so method `self` parameters and nested structs are conflated. Exit 0 on a report, 2 on a usage or tool failure.

## Dependency-graph report

**Dependency-graph report (LASP on its own `src/**/*.zig`):**
```bash
./tools/dep_graph.sh zig-out/bin/lasp                 # module DOT to stdout
./tools/dep_graph.sh zig-out/bin/lasp -o deps.dot     # checked-in artifact
./tools/dep_graph.sh zig-out/bin/lasp --functions -o deps-functions.dot
```
Builds the module graph from `@import("*.zig")` (same grammar as the import-cycle report), or with `--functions` the function call graph (`call` events attributed to the nearest preceding `function`/`pub_function` definition start; `--top N`, default 50, seeds the most-connected functions, always keeps `main`, then adds their direct callers/callees so edges are not lost). Emits Graphviz DOT only; `-o` writes to a file, `--include-tests` adds `*_test.zig`/`*_test_helpers.zig`/`test_support.zig`, `--no-cluster` drops the per-directory clusters. Production nodes only by default. The repo keeps `deps.dot`/`deps.svg` and `deps-functions.dot`/`deps-functions.svg` (embedded in `README.md`); regenerate them with the `Makefile`: `nix develop --command make all` (or `make deps` / `make deps-functions`; `make LASP=<binary> ENGINE=fdp …` overrides the binary and the Graphviz layout engine, `make clean-deps` removes them). Graphviz is in the dev shell. Exit 0 on success, 2 on a usage or tool failure.

## Callers report

**Callers report (transitive callers of a symbol, any tree):**
```bash
./tools/callers.sh [--exclude-tests] <symbol> <path> [lasp flags]   # default binary: zig-out/bin/lasp
# single file: -g <grammar.toml>;  directory: --grammar-dir <dir>
```
Runs one `lasp query '*' <path> … --jsonl`, attributes each `call` to the nearest preceding `function`/`pub_function` definition start in the same file, then walks the reverse call graph. Prints `file:line name` per transitive caller definition site, then distinct names and sites. `--exclude-tests` drops events inside a `test` block using `tools/grammars/zig_test_blocks.toml` (Zig), which removes the test-local `prop` closures. Name-based: same-name functions in different files are conflated and method-style calls count under the method name. Exit 0 on a report (including none), 2 on a usage or tool failure.

## Public-API listing

**Public-API listing (LASP on its own `src/**/*.zig`):**
```bash
./tools/public_api.sh zig-out/bin/lasp [--depth N]   # default binary: .bin/lasp, default depth 0
```
Prints, per module in sorted path order, each public function (source order) with its `(line N)` and its docstring (`(no docstring)` when absent); a leading `//!` run is printed as the module header. Docstrings come from LASP's token stream (`parse --tokens --jsonl`): the run of consecutive `comment` tokens starting with `///` that ends on the line above the function, so a `///` inside a string literal is never a docstring. `--depth N` (integer >= 0) also prints the call tree below each public function: depth 1 is the direct callees, depth 2 their callees, and so on. Only functions defined in the scanned tree are shown (std and builtins are skipped), each with `file:line`; a callee already on the current branch is marked `(recursive)` and not expanded. Public means a `pub_function` event plus `pub inline/noinline/export/extern fn`, which the grammar reports as `function` and the tool recognizes by the `pub` prefix on the line; `pub fn` inside a struct counts, and names are plain, not container-qualified. Calls use the attribution rule of `reachable.sh` (nearest preceding function or top-level declaration start); test files (`tools/test_files.inc`) and `test` blocks are skipped. `SCAN_GLOB` overrides the scanned files. Name-based: same-name functions in different files are conflated (the site shows the first one plus `+N`), method-style calls count under the method name, and a body-less `extern fn` owns the calls up to the next definition. The regression check is `bash tests/fixtures/public_api/check.sh`. It is an exploration tool, not a gate or report in `tools/gates.catalog`. Exit 0 on a report, 2 on a usage or tool failure (bad `--depth`, unknown flag, missing binary).

## Union-read report

**Union-read report (LASP on the grammar loader modules):**
```bash
bash ./tools/union_reads.sh zig-out/bin/lasp src/grammar/loader.zig src/grammar/pattern_parser.zig
```
Lists direct TOML union reads outside test blocks, using `tools/grammars/zig_union_reads.toml` and the test-block grammar. Exit 0 means none (every typed read goes through `src/grammar/toml_access.zig`), exit 1 means some were found, exit 2 is a usage or tool failure.

## Scaling check

**Scaling check (LASP on generated Zig files):**
```bash
./tools/scale_check.sh .bin/lasp zig-out/bin/lasp
```
Times `parse --jsonl` on generated Zig files of 20k, 40k and 80k lines for an old and a new binary and prints the time ratio per doubling (near 2 is linear, near 4 is quadratic). It compares timing only, never output. Run it after engine changes that touch per-candidate bookkeeping. Timing is noisy, so it is a human check, not a gate; the `ScanStats` counter tests in `src/parser/engine_*_test.zig` are the gate.
