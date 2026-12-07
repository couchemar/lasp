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

```bash
nix develop          # dev shell with Zig 0.16
zig build            # binary at zig-out/bin/lasp
zig build test       # unit, property, and .feature scenario tests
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
$L query '*[name="parseArgs"]' src/cli/args.zig -g $G --names-only
$L query 'call[callee="formatCliErrorDetail"]' src/main.zig -g $G --names-only

# Which construct covers line 622?
$L enclosing src/cli/args.zig 622 -g $G

# One field per event, or a template line per event
$L query 'pub_function' src/cli/args.zig -g $G --field name
$L query 'pub_function' src/cli/args.zig -g $G --format '{file}:{line} {name}'

# One JSON object per line (works with parse, parse-dir, query, enclosing)
$L parse tests/fixtures/sample.zig -g $G --jsonl

# Token stream under the grammar's tokenizer
$L parse tests/fixtures/sample.zig -g $G --tokens --jsonl

# Walk a directory; each grammar applies to the files its `extensions` match
$L parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --jsonl

# Run every grammar in a directory on one file
$L parse tests/fixtures/sample.erl --grammar-dir tests/fixtures/grammars_dir
```

Without `-g` or `--grammar-dir`, LASP loads the grammars in `.lasp/grammars` of the current directory. Source can come from stdin with `-` in place of the file. `lasp help` lists every command and flag.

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

`$name:IDENTIFIER` captures the identifier into the event field `name`. `[keywords]` declares the words that start a construct. The `extent` table adds an integer field, `body_end`, holding the byte offset of the matching `}`. [AGENT_USAGE.md](AGENT_USAGE.md#writing-a-grammar) documents the rest of the grammar format: `[tokens]`, `[comments]`, count and extent tables, `prior`, same-type unions, constraints, and reserved field names.

## Example output

For the input `fn add(a, b) { return sum(a, b); }`, `lasp parse input.txt -g mini.toml` prints:

```json
{ "events": [ { "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "name": "add", "body_end": 34 }, { "type": "call", "start": 22, "end": 26, "line": 1, "confidence": 1.00, "col": 22, "block_start": 13, "callee": "sum" } ] }
```

Each event has `type`, `start`, `end` (byte offsets), `line`, `confidence`, and `col`, followed by the captured fields. `block_start` appears only for events inside a block. The `call` above sits inside the `{` at byte 13.

## Architecture in brief

```text
source → tokenizer → automaton engine → events → JSON / NDJSON / line output
                          ▲
            grammar (TOML) compiled to a prefix-trie automaton
```

The tokenizer is language-agnostic and takes its keywords, comments, and optional token vocabulary from the grammar. The engine follows automaton transitions, tracks `{}` blocks, and picks one winning event per region. Everything language-specific lives in the grammar.

Module dependency graph (production modules):

<img src="deps.svg" alt="Module dependency graph of LASP's production source" width="100%">

Function call graph (the most connected functions and their direct callers and callees):

<img src="deps-functions.svg" alt="Function call graph of LASP's production source" width="100%">

Regenerate both graphs after changing imports or calls: `nix develop --command make all`. Use `make deps` or `make deps-functions` for one of them. The code-quality tools that LASP runs on its own source are described in [AGENTS.md](AGENTS.md).

## Project layout

```text
src/cli/               argument parsing, commands, output selection
src/grammar/           TOML loader and automaton compiler
src/parser/            tokenizer, engine, events
src/query/             selector parser and evaluator
src/output/            JSON serialization
examples/grammars/     shipped example grammars
tests/features/        .feature scenarios that pin CLI behavior
tests/fixtures/        sample sources and test grammars
tools/                 reports that run LASP on its own code
```

## More

- [AGENT_USAGE.md](AGENT_USAGE.md): full CLI and grammar reference
- [AGENTS.md](AGENTS.md): contributing and required checks
- [CHANGELOG.md](CHANGELOG.md): release history
- [templates/AGENTS.lasp-consumer.md](templates/AGENTS.lasp-consumer.md): template for projects that use LASP
