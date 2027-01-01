# LASP: Language-Agnostic Structural Parser

LASP is a command-line tool that finds the structure of source code (functions, calls, structs, enums, blocks) in any language, including partial files and languages it has never seen. Think of it as `jq` for code structure.

Compiler parsers are language-specific, need a full grammar, and often fail on incomplete code. AI agents and scripts mostly work with snippets, generated fragments, and unfamiliar languages. LASP matches **structural patterns** instead of full syntax, so a small TOML file is enough to teach it a language. No recompile is needed.

## Core idea

A grammar lists token patterns. A pattern like

```
keyword identifier "(" ... "{" ... "}"
```

describes a function in many languages: `def add(a, b):` in Python, `fn add(a, b) {` in Rust, `function add(a, b) {` in JavaScript, `func add(a, b int) {` in Go. LASP compiles the patterns into a deterministic automaton, scans the tokens once in linear time, and emits one event per match with byte offsets, line, column, confidence, and captured names.

## Build and install

With Nix (from this repo, or straight from GitHub):

```bash
nix run github:couchemar/lasp -- --version   # run without installing
nix profile install github:couchemar/lasp    # install into your profile
nix build                                    # ReleaseSafe build at ./result/bin/lasp
```

Or download a prebuilt binary from the [latest GitHub release](https://github.com/couchemar/lasp/releases/latest):

```bash
# asset per platform: x86_64-linux, aarch64-linux, aarch64-darwin, x86_64-darwin
curl -LO https://github.com/couchemar/lasp/releases/latest/download/lasp-x86_64-linux.tar.gz
tar xzf lasp-x86_64-linux.tar.gz
./lasp --version
# optionally verify against the release SHA256SUMS before trusting it, then:
install -m755 lasp /usr/local/bin/lasp
```

From source (needs Zig 0.16.0):

```bash
nix develop          # dev shell with Zig 0.16
zig build            # binary at zig-out/bin/lasp
zig build test       # unit, property, and .feature scenario tests
zig build test -Dtest-filter="ASCII fast path"                  # only unit tests whose name contains the text
zig build features -Dfeature=query -Dscenario="no match"        # only matching .feature files and Scenarios
nix build            # ReleaseSafe build at ./result/bin/lasp
```

AI agents and contributors: see [AGENTS.md](AGENTS.md).

## Quick start

The commands below run from the repository root with the freshly built binary.

```bash
L=zig-out/bin/lasp
G=examples/grammars/zig.toml

# Structural events as JSON
$L parse tests/fixtures/sample.zig -g $G

# Only public functions, names only
$L parse src/cli/args.zig -g $G --node pub_function --names-only

# Structural query: a definition by name, or all calls to a function
$L query '*[name="parseArgsAlloc"]' src/cli/args.zig -g $G --names-only
$L query 'call[callee="formatCliErrorDetail"]' src/main.zig -g $G --names-only

# Which construct covers line 200?
$L enclosing src/cli/args.zig 200 -g $G

# One field per event, or a template line per event
$L query 'pub_function' src/cli/args.zig -g $G --field name
$L query 'pub_function' src/cli/args.zig -g $G --format '{file}:{line} {name}'

# The `///` doc comment above each public function (a leading comment field)
$L query 'pub_function' src/cli/args.zig -g $G --format '{name}: {doc}'

# One JSON object per line (works with parse, parse-dir, query, enclosing)
$L parse tests/fixtures/sample.zig -g $G --jsonl

# Token stream under the grammar's tokenizer
$L parse tests/fixtures/sample.zig -g $G --tokens --token-text --jsonl

# Lint a grammar for undeclared keyword literals (exit 1 on findings)
$L check $G

# Walk a directory; each grammar applies to the files its `extensions` match
$L parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --jsonl

# Run every grammar in a directory on one file
$L parse tests/fixtures/sample.erl --grammar-dir tests/fixtures/grammars_dir
# Measure how specific each pattern is to its language, from a labeled corpus
$L calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars

# Print the AGENTS.md guide for a project that uses lasp (to a file, or to stdout)
$L agents > /tmp/lasp-agents.md
```

Without `-g` or `--grammar-dir`, LASP loads the grammars in `.lasp/grammars` of the current directory. Source can come from stdin with `-` in place of the file. `lasp help` lists every command, and `lasp <command> --help` lists that command's arguments and flags.

## A minimal grammar

```toml
[language]
name = "mini"

[keywords]
function = ["fn"]

[[patterns]]
type = "function"
sequence = ["fn", "$name:IDENTIFIER", "("]

[[patterns.extent]]
field = "body_end"
open = "{"
close = "}"

[[patterns]]
type = "call"
sequence = ["$callee:IDENTIFIER", "("]

[blocks]
open = "{"
close = "}"
```

`$name:IDENTIFIER` captures the identifier into the event field `name`. `[keywords]` declares the words that start a construct. The `extent` table adds an integer field, `body_end`, holding the byte offset of the matching `}`. [AGENT_USAGE.md](AGENT_USAGE.md#writing-a-grammar) documents the rest of the grammar format: `[tokens]` (kinds built from parts and fragments, `extends` the `c_family` Preset, longest match across kinds), `[comments]` (with named comment kinds such as `///` doc comments), `[brackets]` (named bracket pairs, `extends` the `c_family` Preset) with `nest` on count and extent tables, count, extent and leading comment tables, `prior`, same-type unions, constraints, and reserved field names.

## Example output

For the input `fn add(a, b) { return sum(a, b); }`, `lasp parse input.txt -g mini.toml` prints:

```json
{ "events": [ { "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "name": "add", "body_end": 34 }, { "type": "call", "start": 22, "end": 26, "line": 1, "confidence": 1.00, "col": 22, "block_start": 13, "callee": "sum" } ] }
```

Each event has `type`, `start`, `end` (byte offsets), `line`, `confidence`, and `col`, followed by the captured fields. `block_start` appears only for events inside a block. The `call` above sits inside the `{` at byte 13.

## Confidence

Every event carries a `confidence` clamped to [0, 1]. It is a weighted evidence ratio: the weights of the pattern elements that matched, divided by the pattern's maximum score, multiplied by the pattern's optional `prior`. It is **not** a calibrated probability, and the same number from two grammars does not mean the same thing.

A full match of a pattern whose literals are declared in `[keywords]`, with no absent optional element and no `prior` below 1.0, scores the maximum. A lower score always has a concrete cause:

- a **partial** event: `partial: true`, `matched`, `total` (see below); read the source: the code is cut off or the pattern is too loose;
- a **relaxed keyword**: a pattern literal not declared in `[keywords]` matched an identifier with that text, at a lower weight; `lasp check` names the word — declare it in `[keywords]`, or write `word:IDENTIFIER` if it is a plain identifier;
- an **absent optional** element (`(?`): decide whether `?` should be required;
- a **`prior` below 1.0**: intended demotion; check the pattern;
- **below the confidence floor**: no event is emitted; run `lasp check`, since a pattern of undeclared literals can drop every match.

A candidate below the confidence floor is dropped. The floor is derived per pattern from its cheapest admissible prefix and its `prior` (capped at 0.3); set `[weights] min_confidence` (0..1) to override it for the whole grammar.

`[confidence>N]` filters by score, not correctness: partial and relaxed events can pass it. To know why an event scores below the maximum, read `partial`, `matched`/`total`, and run `lasp check <grammar>`.

`lasp check <grammar>` reports undeclared keyword literals in a grammar.

## Partial code

LASP reports constructs that are cut off. A partial is emitted when the partial rule admits it and its confidence reaches the pattern's floor. When the input ends, or a token cannot continue the pattern, after a proper prefix of a pattern, LASP emits a normal event marked `"partial": true` with `matched` and `total` (sequence elements matched and in the pattern). With the grammar above, the unfinished input `fn add` gives:

```json
{ "events": [ { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "partial": true, "matched": 2, "total": 3, "unclosed": true, "name": "add", "body_end": 6 } ] }
```

A partial needs at least two matched elements, one of them a literal word (a keyword or an exact-text element), so a lone identifier never becomes one. A full match in the same place always wins over a partial. A partial consumes no input: after a cut-off attempt LASP resumes at the token after the attempt's first element, so a construct that starts inside it is still found. A construct whose block never closes is a full event with `"unclosed": true`, and its extent field reaches the end of the file. Select or exclude these with `query '*[partial="true"]'` and `query '*[unclosed="true"]'`; [AGENT_USAGE.md](AGENT_USAGE.md) has the full rules.

## Region discovery

`lasp regions` runs every grammar over one file and reports which language explains each part of it, or that the part is `ambiguous`, `unknown` or `prose`. It has no host grammar and no mapping table: in `tests/fixtures/regions/sources/heredoc.sh` (run below with the fixture grammars in `tests/fixtures/regions/grammars`), a Bash script with a Python heredoc, both grammars contribute evidence line by line, and the result is three regions: lines 1-7 `bash`, 8-15 `python`, 16-22 `bash`. With the shipped `examples/grammars` set the same file currently comes out mostly `prose` — the Python lines carry too little per-line evidence — so the example uses the fixture grammars.

```bash
$L regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars
```

```json
{"file":"tests/fixtures/regions/sources/heredoc.sh","params":{"window":9,"min_cov":0.20,"margin":0.15,"hysteresis":3,"tau_d":0.50,"vis_lines":3,"vis_share":0.50,"prose_share":0.60,"prose_win":0.50,"comment_weight":1.00,"class_hint":0.50,"boundary_hints":1},"weights":"shape","stale_grammars":[],"regions":[{"start":0,"end":78,"line":1,"end_line":7,"outcome":"explained","language":"bash","candidates":[{"language":"bash","coverage":0.78,"score":1.81,"classes":4,"grammars":[{"grammar":"bash.toml","coverage":0.78}]},{"language":"javascript","coverage":0.17,"score":0.00,"classes":0,"zero_score_reason":"no_class_at_or_above_tau_d","grammars":[{"grammar":"js.toml","coverage":0.17}]},{"language":"python","coverage":0.17,"score":0.00,"classes":0,"zero_score_reason":"no_class_at_or_above_tau_d","grammars":[{"grammar":"python.toml","coverage":0.17},{"grammar":"python_split.toml","coverage":0.17}]},{"language":"typescript","coverage":0.17,"score":0.00,"classes":0,"zero_score_reason":"no_class_at_or_above_tau_d","grammars":[{"grammar":"ts.toml","coverage":0.17}]}],"unobservable":[]},{"start":78,"end":200,"line":8,"end_line":15,"outcome":"explained","language":"python","candidates":[{"language":"python","coverage":0.71,"score":1.43,"classes":3,"grammars":[{"grammar":"python.toml","coverage":0.71},{"grammar":"python_split.toml","coverage":0.00}]}],"unobservable":[]},{"start":200,"end":248,"line":16,"end_line":22,"outcome":"explained","language":"bash","candidates":[{"language":"bash","coverage":0.95,"score":2.20,"classes":4,"grammars":[{"grammar":"bash.toml","coverage":0.95}]}],"unobservable":[]}]}
```

The heredoc lines come out `explained` as `python`; a snippet two languages explain equally comes out `ambiguous` rather than picking a winner. Grammars can declare `[[patterns.embed]]` to mark an embedded part: the span's edges become region boundaries, its raw label is reported on the regions inside it, and a label equal to a language name boosts that language's score (`class_hint`). Thresholds are parameters (`--param name=value`) and `--weights` loads a specificity table; [AGENT_USAGE.md](AGENT_USAGE.md) documents the model, the outcomes and the known limits.

`examples/grammars/` ships a polyglot set: `markdown`, `prose`, `bash`, `python`, `html`, `css`, `javascript`, `typescript`, `c`, `java` and `json`, alongside `zig`, `erlang`, `erlang_tokens`, `forth_tokens` and `markdown_tasks`, plus `blood`, `rattle` and `antt` (grammars for three young languages, bootstrapped from LASP's own token statistics; their headers name their limits). Copy the ones you need into `.lasp/grammars/` to make them the default for `parse`, `parse-dir` and `regions`.

## Architecture in brief

```text
source → tokenizer → automaton engine → events → JSON / NDJSON / line output
                          ▲
            grammar (TOML) compiled to a prefix-trie automaton
```

The tokenizer is language-agnostic and takes its keywords, comments, and optional token vocabulary from the grammar. The engine follows automaton transitions, tracks the open and close delimiters the grammar declares in `[blocks]` (reported as `block_start`), resolves count and extent regions through per-spec indexes, and picks one winning event per region. Everything language-specific lives in the grammar.

Module dependency graph (production modules):

<img src="deps.svg" alt="Module dependency graph of LASP's production source" width="100%">

Function call graph (the most connected functions and their direct callers and callees):

<img src="deps-functions.svg" alt="Function call graph of LASP's production source" width="100%">

Regenerate both graphs after changing imports or calls: `nix develop --command make all`. Use `make deps` or `make deps-functions` for one of them. The code-quality tools that LASP runs on its own source are described in [docs/tools.md](docs/tools.md).

## Project layout

```text
src/cli/               argument parsing, commands, output selection
templates/             the consumer guide that `lasp agents` prints
src/evidence/          pattern shape categories, weights table writer and loader
src/grammar/           TOML loader and automaton compiler
src/parser/            tokenizer, engine, events
src/query/             selector parser and evaluator
src/regions/           region-discovery model: evidence, windows, outcomes, output
src/output/            JSON serialization
examples/grammars/     shipped example grammars
tests/features/        .feature scenarios that pin CLI behavior
tests/fixtures/        sample sources and test grammars
tests/quint/           Quint models of the region rules (*.qnt)
tests/quint/traces/    checked-in ITF traces, one directory per model (traces/<model>/)
tests/alloy/           Alloy models of structural rules (*.als)
tests/alloy/instances/ checked-in Alloy solutions, one directory per model (instances/<model>/)
tools/                 gate runner (gates.sh), caps.inc, reports that run LASP on its own code; tool grammars in tools/grammars/
docs/                  architecture, grammar DSL, testing and Zig conventions, backlog
```

## More

- [AGENT_USAGE.md](AGENT_USAGE.md): full CLI and grammar reference
- [AGENTS.md](AGENTS.md): contributing and required checks
- [docs/](docs/architecture.md): architecture, grammar DSL, testing, conventions and the backlog
- [CHANGELOG.md](CHANGELOG.md): release history
- [templates/AGENTS.lasp-consumer.md](templates/AGENTS.lasp-consumer.md): the guide for projects that use LASP; `lasp agents` prints it
