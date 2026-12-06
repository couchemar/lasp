# Universal Lightweight Parser for AI Agents

## Project name
LASP - Language-Agnostic Structural Parser

## Overview
This project proposes a **Universal Lightweight Code Parser** designed for **AI agents**, tooling servers (such as MCP), and code intelligence systems.

Traditional parsers (compilers, AST generators) are:
* language-specific
* require full grammar definitions
* often fail on incomplete or partial code

However, AI agents frequently operate on:
* **partial code snippets**
* **incomplete files**
* **unknown languages**
* **generated fragments**

The goal of this project is to build a **lightweight, language-agnostic structural parser** that can extract useful code structure with minimal configuration and without full grammar definitions.

The parser acts as a **structural understanding layer for code**, enabling powerful analysis workflows without requiring traditional language parsers. It focuses on **structural patterns rather than full syntax correctness**.

---

## Core Idea: Structural Patterns
Instead of implementing a full compiler grammar, the parser relies on **universal structural patterns shared across most programming languages**.

Example pattern:
```
keyword identifier "(" args ")" block
```

This pattern matches functions in many languages:
- **Python:** `def add(a, b):`
- **Rust:** `fn add(a, b) {`
- **JavaScript:** `function add(a, b) {`
- **Go:** `func add(a, b int) {`

---

## Key Features
1. **Language-Agnostic**: No dedicated parser per language is required. It uses universal syntax patterns, configurable keyword lists, and structural delimiter tracking.
2. **Partial Code Support**: A matched proper prefix can emit a normal structural event marked `"partial": true`, with `matched` and `total` sequence-element counts. A partial needs at least two matched required elements and at least one matched literal word (a keyword, relaxed keyword or exact-text element such as `Config:IDENTIFIER`; captures, kind wildcards and punctuation do not count), so a lone identifier or `name =` never produces one. For example, `fn add` yields a function event with `name: "add"` before its opening `(` is written, and `pub fn add` yields a `pub_function` partial 3/4 with `examples/grammars/zig.toml`. On LASP's own `src/**/*.zig` with that grammar, valid source produces no partial events. Constraints and the 0.3 confidence floor still apply; full candidates take precedence. A pattern whose unmatched elements are all optional (`?`) is not partial: the region-end candidate is a full event, so `fn add` against `["fn", "$name:IDENTIFIER", "(?"]` is a full event at 0.78. A `[[patterns.count]]` or `[[patterns.extent]]` field on a partial is computed from the end of the matched prefix: an extent reports the end of the next balanced region, or end-of-file when none follows. Select or exclude partials with `query '*[partial="true"]'` or `'*[partial!="true"]'`.
3. **Agent-Defined Parsing Specs**: Agents can dynamically define parsing rules for unknown languages or DSLs.
4. **Block Boundaries**: Every event records `block_start`, the byte offset of the enclosing `{}` (or indentation) block, so consumers can reconstruct nesting without a tree. Layered/nested parsing is a Phase 2 item, not implemented.
5. **Linear Performance**: Tokenization, index building, and pattern matching run in `O(N)` complexity where `N` is the number of tokens.
6. **NDJSON output**: `--jsonl` emits one JSON value per line (no document wrapper) for `parse`, `parse-dir`, and `query` — each record is the same object as the wrapped-JSON element (`file`, `grammar` and, when declared, `language` lead in dir mode), records end in exactly one `\n`, zero records ⇒ zero bytes, and the trailing document newline is suppressed. Mutually exclusive with `--names-only`; rejected on `version`/`help`; flag off ⇒ byte-identical wrapped JSON.
7. **Field and template output**: `--field <name>` prints one chosen field per event (any name a selector accepts), and `--format '<template>'` prints one line per event from literals and `{placeholder}`s, with reserved `{file}`/`{grammar}`/`{language}` resolved from the output entry. A missing field is skipped by `--field` and prints empty inside `--format`; both flags are mutually exclusive with `--names-only` and `--jsonl`.

---

## 🏗 High-Level Architecture (Zig Implementation)

The parser is implemented as a **CLI tool written in Zig**, designed to process millions of lines parsed in seconds with a very low memory footprint via a streaming pipeline architecture.

```text
Source File
    │
    ▼
Tokenizer
    │
    ▼
Grammar Loader
    │
    ▼
Automaton Builder
    │
    ▼
Parser Engine
    │
    ▼
Event Stream
    │
    ▼
JSON / NDJSON Output
```

### Module dependency graph

The graph below is generated from LASP's own `@import("*.zig")` edges over production modules (`./tools/dep_graph.sh`, the same grammar as the import-cycle report).

<img src="deps.svg" alt="Module dependency graph of LASP's production source" width="100%">

Regenerate after changing imports (graphviz is in the dev shell):

```bash
nix develop --command bash -c './tools/dep_graph.sh zig-out/bin/lasp -o deps.dot && dot -Tsvg deps.dot -o deps.svg'
```

The function-level call graph seeds with the most-connected functions (`--top`, default 50; `main` is always included) and adds their direct callers/callees so edges are not lost. Calls are attributed to the innermost enclosing function; same-name functions in different files are conflated.

<img src="deps-functions.svg" alt="Function call graph of LASP's production source" width="100%">

```bash
nix develop --command bash -c './tools/dep_graph.sh zig-out/bin/lasp --functions -o deps-functions.dot && dot -Tsvg deps-functions.dot -o deps-functions.svg'
```

### 1. Tokenizer
The tokenizer reads characters and produces structural tokens using slice indices instead of string allocations. Token types include: `identifier`, `keyword`, `symbol`, `string`, `number`, `operator`, `newline`, `indent`, `comment`, `delimiter`.

Example token structure (Zig):
```zig
const TokenKind = enum {
    identifier, keyword, symbol, string, number,
    operator, newline, indent, comment, delimiter,
};

const Token = struct {
    kind: TokenKind,
    start: usize,
    end: usize,
    line: usize,
    col: usize,
    /// Index into the grammar's KindVocabulary (0 for structural tokens).
    kind_id: usize = 0,
};

/// One element of a pattern sequence.
const ComposableMatcher = struct {
    kind: KindRef,                // .any | .one: TokenKind | .punctuation | .id: usize
    text: TextConstraint = .any,  // .any | .exact: []const u8
    capture: ?Capture = null,
};
```

### 2. Structural Index
Before parsing, a structural index is built in a single pass recording token positions, delimiter pairs, and block regions.

Example Index for `function foo() { bar() }`:
```text
tokens:
  0 function
  1 foo
  2 (
  3 )
  4 {
  5 bar
  6 (
  7 )
  8 }
blocks:
  4 → 8
```

The Parser maintains a block stack for determining logic boundaries:
```zig
const BlockStack = struct {
    offsets: std.ArrayList(usize) = .empty,
    // push/pop/top over open delimiter byte offsets.
};
```

### 3. Performance Characteristics
The design inherently favors speed and memory efficiency. Large repositories can be analyzed linearly:

| Operation      | Complexity   |
|----------------|--------------|
| tokenization   | O(N)         |
| index building | O(N)         |
| parsing        | O(N)         |

### 4. Pattern Compilation & Automaton Builder
During startup, instead of matching patterns repeatedly, the parser performs a one-time compilation:
1. Loads the external grammar DSL file.
2. Formats pattern declarations into a Pattern AST.
3. Compiles patterns into a **deterministic automaton (Finite State Machine / Prefix Trie)**.

**Compilation Pipeline:**
```text
Grammar DSL
      │
      ▼
Pattern AST
      │
      ▼
Automaton Builder
      │
      ▼
Compiled State Machine
```
The compiled state machine is reused for evaluating all repository files symmetrically.

**Algorithm Detail:**
```text
for each pattern
    start at root (State 0)
    for each token in sequence
        create transition if missing
    mark final state with matching event
```

**Compiled Automaton Example** for pattern `"fn" IDENTIFIER "(":
```text
START (State 0)
  │ "fn"
  ▼
STATE 1
  │ IDENTIFIER -> capture(name)
  ▼
STATE 2
  │ "(" -> capture(args)
  ▼
MATCH → emit(Function)
```

**Zig Automaton Structures:**
```zig
const Transition = struct {
    matcher: ComposableMatcher,
    next_state: usize,
    seq_index: usize,
    capture: ?Capture = null,
    is_optional: bool = false,
};

const State = struct {
    transitions: []const Transition,
    /// Non-empty only on a terminal state; identical-sequence patterns keep
    /// every event here, in grammar order.
    events: []const EventInfo = &.{},
    /// Pattern indices whose paths pass through this state.
    patterns: []const usize = &.{},
};

const Automaton = struct {
    states: []const State, // State 0 is the root.
};
```

**Pseudo-code Builder:**
```zig
fn addPattern(auto: *Automaton, pattern: Pattern) void {
    var state = 0;
    for (pattern.sequence) |token| {
        state = findOrCreateTransition(state, token);
    }
    // Terminals accumulate events, so identical sequences coexist.
    auto.states[state].events = append(auto.states[state].events, pattern.event);
}
```

### 5. Parser Engine (Streaming Execution)
The Parser processes streaming tokens sequentially against the compiled root automaton. It guarantees **linear parsing time `O(n)`** without any backtracking.

**Core Execution Loop (simplified):**
```text
for each token:
    advance the current pattern path, skipping optional elements when possible
    buffer full candidates at terminal states
    if the region ends:
        if no full candidate exists, buffer eligible partial candidates
        emit the best candidate and retry the triggering token from the root

at end of stream:
    if the open region has no full candidate, buffer eligible partial candidates
    emit the best candidate
```
Full candidates outrank partial candidates; within each class the order is confidence → match length → grammar order. A token that causes a skip to a terminal without being consumed is retried from the root, so it can start the next construct. Matching remains forward-only without backtracking.

### 6. Memory Strategy
To stay highly performing, the parser uses Zig's Arena Allocator (`std.heap.ArenaAllocator`) for fast allocation and cheap deallocation without the memory footprint of classical ASTs. `parse-dir` is sequential today; parallel repository parsing is a future optimization and does not change output.

---

## 📜 Grammar DSL Specification

The system uses a TOML DSL for defining **structural elements** over robust language parsing logic.

### Grammar File Layout
Grammars are TOML files: a `[language]` table, a `[keywords]` table, and `[[patterns]]` entries.

The `[language]` table may declare `extensions` — an array of file-extension
strings used by `lasp parse-dir <dir> --grammar-dir <gdir>` to pick which files
each grammar applies to (`extensions = [".erl"]` matches `foo.erl`; absent or
empty means the grammar matches no files in dir mode).
`--grammar-dir` on a single file (`parse`, `query`, `enclosing`) is an explicit
grammar set: every grammar in the directory runs on that file with no `extensions`
gate, so one file can be checked against several languages at once.



**Example (TOML Literal Mapping - Python):**
```toml
[language]
name = "python"

[keywords]
function = ["def"]
class = ["class"]
import = ["import", "from"]

[[patterns]]
type = "function"
sequence = ["def", "identifier", "("]

[[patterns]]
type = "call"
sequence = ["identifier", "("]
```

The table's `name` is the **language association** (for example `name = "python"`),
not the grammar's name: an opaque string, compared byte-for-byte, that several
grammars of one language share so their records group together. The grammar's own
identity is its file basename. A grammar may omit `name`; an empty string is an
error.

**Example (TOML Literal Mapping - Rust):**
```toml
[language]
name = "rust"

[keywords]
function = ["fn"]
struct = ["struct"]
import = ["use"]

[[patterns]]
type = "function"
sequence = ["fn", "identifier", "("]

[[patterns]]
type = "struct"
sequence = ["struct", "identifier"]
```

### Grammar-Defined Token Kinds (`[tokens]`)
Without `[tokens]`, LASP tokenizes with a built-in C-family profile (identifiers, numbers, strings, single-character operators/symbols/delimiters). A grammar may replace that vocabulary with its own ordered kinds — each key declares exactly one recognizer:

```toml
[tokens]
ident = { char_class_run = { start = "a-zA-Z_", continue = "a-zA-Z0-9_" } }
number = { char_class_run = { start = "0-9", continue = "0-9." } }
quoted_atom = { delimited_span = { open = "'", close = "'" } }
arrow = { literal_set = ["->", "=>"] }
```

- `char_class_run` — greedy run of one `start` char then `continue` chars (defaults to `start`); char-set specs support literals and inclusive ASCII ranges (`a-zA-Z0-9_`). A `-` at the start or end of a spec, or written `\-`, is a literal; `\\` is a literal backslash; any other `\` use is an error. Specs are byte-based: non-ASCII bytes are accepted only as single literals, and a range with a non-ASCII endpoint (`Ѐ-ӿ`, `a-é`) is rejected (UTF-8 code-point ranges are a known limitation). `x-?` is an ordinary range; write `x\-?` for three literals. In TOML, double the backslash: `continue = "a-zA-Z0-9_\\-"`.
- `delimited_span` — `open`…`close` with optional single-char `escape`; unclosed spans extend to EOF.
- `literal_set` — longest matching literal (non-empty members).
- Declaration order is matching priority; the first recognizer that matches at a position wins. Custom kind names are allowed; patterns reference kinds by name (`ident`, `foo:ident`, `$field:ident`).
- A grammar without `[tokens]` is byte-for-byte identical to pre-feature output; the engine hardcodes a default profile, not a law.
- Invalid declarations (empty char sets, inverted or non-ASCII char-set ranges, malformed char-set escapes (`InvalidCharSet`), empty spans/literal sets, zero or multiple recognizers, empty names) are grammar errors. The CLI message for `InvalidCharSet` is `[tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \- for a literal '-' and \\ for a literal '\' (other escapes are not allowed)`.

See `examples/grammars/erlang_tokens.toml` and `examples/grammars/forth_tokens.toml`.

### Available Token Primitives
- **Keywords**: `"fn"`, `"class"`, `"import"`.
- **Identifiers**: `IDENTIFIER`.
- **Numbers**: `number` — matches any numeric token; supports `number?`; captures nothing; scores with the symbol weight.
- **Strings**: `"string"` — any string token; `$s:STRING` captures one.
- **Exact Identifiers**: `"Config:IDENTIFIER"` — matches an identifier token with exact text (no capture).
- **Punctuation**: `"("`, `"{"`, `"-"`, `"@"` — matches an operator, symbol, or delimiter token by exact text (single character only).

### Identifier Captures
Captures allow patterns to extract values from tokens. Represented by `$name:IDENTIFIER`.
Pattern: `"fn" $name:IDENTIFIER "("` 
Outputs `Capture` struct:
```zig
const Capture = struct { name: []const u8, position: usize };
```
Parameterized captures `$name:IDENTIFIER(sep="...", suffix="...")` were **removed** (rejected with `ParenthesizedCaptureParam`); the same span behavior is now expressed with plain `[[patterns.capture]]` tables, and `[[patterns.count]]` tables add **integer** result fields (JSON bare numbers, numeric query conditions like `[args>1]`, `--names-only` falls back to them only when an event has no string capture). Typed captures `$field:NUMBER` / `$field:STRING` capture any token of the named kind, `string` is a kind wildcard, and `Name:KIND` constrains exact text over any kind.

### Exact Identifier Matching
To match an identifier with specific text without capturing, use `Name:IDENTIFIER`:
```toml
sequence = ["Config:IDENTIFIER", ".", "$method:IDENTIFIER", "("]
```
This matches only when the identifier text is exactly `"Config"`. Unlike keyword literals, this matches `.identifier` tokens — useful for names that aren't language keywords.

### Region extent (`[[patterns.extent]]`)
Declares where a matched construct's region ends; the engine emits that byte offset as an author-named integer field:
```toml
[[patterns]]
type = "function"
sequence = ["identifier", "$n:IDENTIFIER", "("]

[[patterns.extent]]
field = "body"
open = "{"
close = "}"
```
- **Balanced mode** (`open` + `close`): depth-balanced forward scan to the matching close delimiter; extent = that close token's end. Unclosed or missing open ⇒ EOF (source length). `open == close` recognizes no nesting (first occurrence opens, next closes).
- **Terminator mode** (`terminator`, optional `at_column`): extent = end of the first token byte-equal to `terminator` (at `at_column`, a 0-based column, when supplied); none found ⇒ EOF.
- Validated at load time (extent can't combine modes; `field` 1–64 bytes; delimiters 1–8 bytes; `at_column` integer 0–65535 and terminator-only; field must not collide with captures/count fields; at most one table per pattern).
- The extent renders as a bare JSON number and answers numeric queries (`[body>100]`); `block_end` is intentionally left `null` — the extent field is the single "where does this construct end" answer. No extent table ⇒ byte-identical output.

### Prior (per-pattern confidence multiplier)
An optional `prior` key on a `[[patterns]]` entry scales that pattern's evidence confidence: `final = clamp(evidence × prior, 0, 1)`, applied before the 0.3 filter and before competing-candidate selection. Range `(0.0, 2.0]`, default `1.0` (exact no-op). Below 1.0 demotes an interpretation (mild demotion keeps it visible at reduced confidence; strong demotion can drop it below the 0.3 filter); above 1.0 boosts toward — never past — 1.0. Use it to disambiguate identical-sequence interpretations (e.g. a column-0 `function` at `prior = 0.9` vs `call` at `0.5`) without hard blacklists.

```toml
[[patterns]]
type = "call"
sequence = ["$callee:IDENTIFIER", "("]
prior = 0.5
```
### Same-Type Pattern Union
Multiple `[[patterns]]` entries sharing the same `type` name act as **alternatives of one type**: an occurrence matching any alternative emits a single event of that shared type. Overlapping alternatives collapse to one primary event (full before partial, then highest confidence → longest match → grammar order); if one alternative's sequence is a prefix of another's and the source matches the longer form, the longer form wins. Works for any type name.

### Block Definitions
Blocks describe structural scopes either by tokens (`{ }`) or by indentation:
```
block indentation: true
```

### Best Practices for Grammar Authors
To ensure deterministic execution and prevent runaway states:
1. **Structure over Syntax:** Identify key operational nodes. Avoid parsing exhaustive mathematical expressions.
2. **Keep patterns short:** `"fn" IDENTIFIER "("\n` works perfectly while evaluating the entirety of arguments inside the pattern can fail gracefully.
3. **Prefer Structural Triggers:** Begin matches with distinct keywords (`fn`, `class`, `import`).
4. **Avoid Ambiguity:** Try to map `IDENTIFIER IDENTIFIER` rarely, as sequential typeless names appear in countless unstructured contexts.

---

## 🎯 Confidence Scoring
Each structural match carries a `confidence` between 0.0 and 1.0. It is a weighted evidence ratio: the weights of the pattern elements that matched, divided by the pattern's maximum score, multiplied by the pattern's `prior`, and clamped to [0, 1]. Matches below 0.3 are dropped. It is not a calibrated probability, and the same value on two different grammars does not mean the same thing.

For a full match with declared keywords, no absent `?` elements, and no prior adjustment, confidence is 1.00. A lower score can come from a partial prefix, a relaxed keyword (a pattern literal not declared in `[keywords]`), an absent `?` optional element, or a `prior` below 1.0. It reflects matched evidence, not a calibrated probability.

### How Confidence Works (Implemented)

**Relaxed keyword matching**: When a keyword in a pattern (e.g., `"fn"`) encounters an identifier token with matching text (because `fn` isn't in the `[keywords]` section), it matches with reduced weight (0.1 instead of 0.5). This produces confidence < 1.0.

**Optional elements**: Sequence elements suffixed with `?` boost confidence when present but don't prevent matching when absent. Pattern `["fn", "$name:IDENTIFIER", "(?"]` matches `fn add` (followed by a token that is not `(`) with confidence 0.78 and `fn add(` with confidence 1.0, when `fn` is declared in `[keywords]`.

**Competing patterns**: The engine buffers candidates for overlapping token ranges. Full candidates win over partial candidates; within either class, the order is highest confidence → longest match → grammar order.

**Configurable weights**: Grammar authors can override default evidence weights via a `[weights]` section.

### Evidence Weights (Defaults)

| Feature          | Weight |
|------------------|--------|
| keyword          | +0.5   |
| identifier       | +0.2   |
| symbol           | +0.2   |
| block            | +0.3   |
| relaxed_keyword  | +0.1   |

### Typical Scores
| Confidence | Typical cause |
|------------|---------------|
| 1.0 | Every pattern element matched with its expected token kind, no `prior` below 1.0 |
| about 0.8 | One absent `?` optional element: 0.78 for `fn add` against `["fn", "$name:IDENTIFIER", "(?"]`, a full event (no `partial` keys) at EOF or before another token |
| about 0.4 – 0.7 | One relaxed keyword. The value depends on pattern length: 0.56 for a three-element `fn name (` pattern, 0.69 for a five-element one, 0.64 for `module_attr` in `erlang.toml`, 0.43 for `pub_function` in a Zig grammar without keywords |
| lower | A partial prefix (0.78 for `fn add` against `["fn", "$name:IDENTIFIER", "("]`), more relaxed keywords or absent optionals, or a `prior` below 1.0 (`prior = 0.5` halves the score) |
| < 0.3 | Dropped, never emitted |

These values are measured on small grammars. The same cause gives different values on patterns of different length, so there are no fixed bands.

### Using Confidence
A score below 1.0 may indicate an incomplete match or a grammar choice:
1. Partial event: inspect `matched` and `total` for the matched prefix.
2. Relaxed keyword: declare the keyword in `[keywords]`.
3. Absent optional: check whether the `?` element should be required.
4. `prior`: check whether a `prior` below 1.0 is lowering the score on purpose.

`[confidence>N]` (and `>=`, `<`, `<=`) filters by score, not by completeness; partial or relaxed matches can pass a threshold. Do not read the number as the chance that a match is correct.

### Future Scoring Enhancements (Planned)
- **Noise penalty** (not wired): `computeConfidence` accepts a capped noise input, but the engine does not supply it, so no match is penalized for skipped tokens today
- **Score breakdown output** (planned): an opt-in view of the evidence, `prior`, and relaxed and absent-optional counts behind a score, without changing `confidence`
- **Context scoring** (planned): extent closed versus ran to EOF, and the margin over the runner-up candidate
- Any change to the `confidence` value itself waits for an actionability study of how agents use the score. Frequency-based scoring across files is rejected for the core path, because it would make one file's output depend on other files

### Alternatives output (`--alternatives`)
Parse-only flag: attaches an `alternatives` array to each event listing the losing competing candidates of the same region (`type`, `confidence`, captures). Off ⇒ byte-identical output; rejected on `query`; ignored by `--names-only`. With `--resemble`, advisory resemblance candidates appear in the same array with `"source": "resemblance"`.

### Resemblance output (`--resemble`)
Opt-in parse-only flag: scores each token's partial membership against the grammar's own `char_class_run` kinds (relaxed recognition) and surfaces the best above-floor match as an advisory alternative. `0x01` under a `number` kind whose set is `0-9` surfaces as a low-confidence `number` candidate — the grammar is the feature basis, the binary supplies only the scoring. Implies alternatives collection; resemblance candidates carry `"source": "resemblance"`, `"resembled_kind"`, and `"membership"` (score == confidence). Never changes the winner or emits structure the grammar did not license. Rejected on `query`; ignored by `--names-only`; no char-class kinds ⇒ no resemblance; flag off ⇒ byte-identical output.

---

## 📉 Output Format & Example Workflow

The parser functions as a CLI that generates JSON Event Streams, enabling simple lazy parsers or embeddings to extract specific elements fast.

**Commands:**
```bash
lasp parse file.rs --grammar examples/grammars/zig.toml
lasp parse-dir ./repo --grammar-dir examples/grammars/

# Stdin pipe support
echo 'fn add() {}' | lasp parse - --grammar examples/grammars/zig.toml

# Node type filtering
lasp parse file.rs --grammar examples/grammars/zig.toml --node function
lasp parse file.rs --grammar examples/grammars/zig.toml -n call

# Names-only output (plain text, one per line)
lasp parse file.rs --grammar examples/grammars/zig.toml --names-only

# One chosen field, or a template line (file:line name)
lasp parse file.rs -g examples/grammars/zig.toml --field callee
lasp parse file.rs -g examples/grammars/zig.toml --format '{line}:{name}'
lasp parse-dir ./repo --grammar-dir examples/grammars/ --format '{file}:{line}'

# Structural query (CSS-selector-inspired)
lasp query 'function' file.rs -g examples/grammars/zig.toml
lasp query 'function[name="foo"]' file.rs -g examples/grammars/zig.toml
lasp query '*[confidence>0.8]' file.rs -g examples/grammars/zig.toml
lasp query 'function[line>=10][line<=20]' file.rs -g examples/grammars/zig.toml  # position range
lasp query 'function[name="parseArgs"]' src --grammar-dir examples/grammars  # repo-wide

lasp query 'call[name!="print"]' file.rs -g examples/grammars/zig.toml --names-only
lasp query 'function[name~="deadline"]' file.rs -g examples/grammars/zig.toml  # contains
lasp query 'function[name^="test_"]' file.rs -g examples/grammars/zig.toml   # prefix
lasp query 'call[callee$="export_quotes"]' file.rs -g examples/grammars/zig.toml --names-only  # suffix (dotted captures)

# Which construct covers a line? (region = header..extent end)
lasp enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --node function

# NDJSON output (one JSON value per line, --jsonl)
lasp parse file.rs -g examples/grammars/zig.toml --jsonl
lasp parse-dir ./repo --grammar-dir examples/grammars/ --jsonl
lasp query 'function' file.rs -g examples/grammars/zig.toml --jsonl

# Count events exactly (one JSON value per line) and filter with jq
lasp parse file.rs -g examples/grammars/zig.toml --jsonl | wc -l
lasp parse file.rs -g examples/grammars/zig.toml --jsonl | jq -c 'select(.type == "function")'

# Composable pipeline
echo 'fn add() {}' | lasp parse - -g examples/grammars/zig.toml --node function --names-only

# Version: released builds print plain semver (requires a matching git tag + clean tree); dev builds print X.Y.Z-dev+<short-commit>
lasp --version
lasp -V
lasp version

# Help and discoverability
lasp help
lasp --help
lasp -h
lasp parse --help
lasp query --help
```
### Directory walk (`parse-dir`)
Recursively walks the target directory and parses every file whose extension is
declared by a grammar in `--grammar-dir` (suffix match on the basename, e.g.
`extensions = [".erl"]` matches `foo.erl`). Each matching `(file, grammar)`
pair becomes one JSON object `{ "file", "grammar", "language", "events" }`
(`language` only when the grammar declares one) whose `events`
array is byte-identical to single-file `parse`; unmatched files are skipped
silently, a file matched by several grammars yields several entries, and
`--node` filters each entry's events. Entries are sorted by the relative file
path in byte order (as `LC_ALL=C sort` does; `a-b/x.erl` comes before
`a/x.erl`), then by grammar filename, in wrapped JSON and `--jsonl` alike. `--names-only` is rejected on `parse-dir`. Without `--grammar-dir` the command
prints `[]` with exit zero. Targets may be relative, absolute, or end in a
slash.

### Help Command and Flags
LASP provides built-in help for discoverability:
- **`lasp help`** - Shows general usage help
- **`lasp --help`** or **`lasp -h`** - Same as `lasp help`
- **`lasp parse --help`** - Shows help for the parse subcommand
- **`lasp query --help`** - Shows help for the query subcommand
- **`lasp parse-dir --help`** - Shows help for the parse-dir subcommand

Help takes precedence over other flags: `lasp --help --version` shows help, not version. When no arguments are given (`lasp`), general help is printed to stderr and the exit code is 1 (see the Exit Codes section of `AGENT_USAGE.md`).

**Output JSON Events:**
```json
{
  "events": [
    {
      "type": "function",
      "name": "login",
      "start": 120,
      "end": 240,
      "line": 5,
      "confidence": 1.00,
      "col": 0,
      "block_start": null
    },
    {
      "type": "call",
      "callee": "validate",
      "start": 180,
      "end": 195,
      "line": 7,
      "confidence": 1.00,
      "col": 4,
      "block_start": 120
    }
  ]
}
```
`end` is the end of the matched sequence (just past the last matched token). Add a `[[patterns.extent]]` table to emit the construct's body end as an integer field; add `[[patterns.count]]` tables for integer counts such as `args`.

### Partial events
Partial matching is on by default. If a region ends at a non-continuable token or EOF with a proper prefix and no full candidate, LASP can emit a partial event. The prefix needs at least two matched required elements and at least one matched literal word (a declared or relaxed keyword, or an exact-text element; captures, kind wildcards and punctuation do not count). A pattern whose only unmatched elements are optional is emitted as a full event instead. Normal position and grammar constraints and the 0.3 confidence floor also apply. For `sequence = ["fn", "$name:IDENTIFIER", "("]` with `fn` declared as a keyword and default weights and prior, the input `fn add` produces an event such as:

```json
{ "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "partial": true, "matched": 2, "total": 3, "name": "add" }
```

`matched` counts matched sequence elements, not tokens in a multi-token capture; `total` is the pattern's sequence length. These fields appear in wrapped JSON, `--jsonl`, and directory results only for partial events. Both counts saturate at 65535. Full event objects retain their existing fields and bytes. With `--alternatives`, a losing candidate that is partial carries `"partial": true` after its `confidence`. An optional-tail match can instead be full when the remaining optionals are skipped; if skipping to a terminal leaves the triggering token unconsumed, that token is retried from the root.

### 🤖 AI Agent Workflow & MCP Integration

The exact problem this tool solves is empowering AI agents to understand sprawling, messy, or entirely custom codebases. Rather than sending massive raw text files to the LLM (which breaks context windows) or relying on fixed AST tools (which fail on custom DSLs), the agent can organically author its own parser.

**The Autonomous Agent Loop:**
1. **Discovery:** The AI Agent encounters an unknown language, framework, or massive file.
2. **Grammar Generation:** The Agent dynamically writes a lightweight `.toml` syntax grammar defining exactly what key structural boundaries it needs to see (e.g. a `SELECT` + identifier pattern).
3. **Execution:** The Agent runs the LASP CLI against the codebase using the newly drafted grammar. (An MCP server is planned, not implemented — the CLI is the interface today.)
```json
{
  "spec": "my_sql_extraction_rule",
  "code": "partial snippet"
}
```
4. **Structured Evaluation:** LASP extremely quickly returns the localized JSON outputs, feeding the structured data immediately back to the Agent.
5. **Insights:** The Agent evaluates the exact lines, confidence scores, and block boundaries without reading the raw code text, looping back to refine its queries or vectorizing the results for Long Term Memory organically.

---

## 📂 Project Structure
```text
src/
 ├─ main.zig              # Entry point, CLI dispatch
 ├─ main_test.zig         # Integration tests + the `.feature` runner
 ├─ feature.zig           # Test-only: `.feature` model and step decoding
 ├─ test_support.zig      # Shared test fixtures
 ├─ cli/
 │   ├─ args.zig           # CLI argument parsing
 │   ├─ diagnostics.zig    # error: line reporter and message tables
 │   ├─ source.zig         # Source readers
 │   ├─ grammar_set.zig    # Default grammar search (.lasp/grammars)
 │   ├─ pipeline.zig       # One grammar pipeline
 │   └─ output.zig         # One output step (framing, names-only)
 ├─ grammar/
 │   ├─ loader.zig         # TOML grammar loading
 │   ├─ toml_access.zig    # Typed TOML accessors
 │   └─ compiler.zig       # Pattern → Automaton compilation
 ├─ parser/
 │   ├─ tokenizer.zig      # Character → Token stream
 │   ├─ engine.zig         # Streaming parse loop, competing patterns
 │   ├─ events.zig         # Event types, confidence scoring
 │   └─ resemblance.zig    # Grammar-projected resemblance scorer
 ├─ query/
 │   ├─ filter.zig         # QueryFilter data model
 │   ├─ parser.zig         # Selector string → QueryFilter
 │   └─ evaluator.zig      # Events × QueryFilter → filtered events
 └─ output/
     └─ json.zig           # JSON / NDJSON serialization
examples/
 └─ grammars/              # erlang.toml, erlang_tokens.toml, forth_tokens.toml, markdown_tasks.toml, zig.toml
tests/
 ├─ features/              # Executable CLI contract: *.feature scenarios + gherkin.toml
 └─ fixtures/              # Sample sources and test grammars
```

---

## 🔨 Building & Testing

The project uses a Nix flake for a reproducible toolchain (Zig 0.16.0):

```bash
nix develop          # dev shell with Zig on PATH
zig build            # build the CLI into zig-out/bin/lasp
zig build test       # unit + property + integration tests
zig build features   # only the .feature scenarios, one PASS line per Scenario
nix build            # ReleaseSafe build via the flake (./result/bin/lasp)
nix run . -- --version
zig build lint -Dlint=true   # zlinter over src/ (findings fail the step)
```

`zig build lint -Dlint=true` runs zlinter over `src/`: `no_unused` plus the currently finding-free rules `require_fmt`, `require_braces`, `no_panic`, `no_todo`, `no_comment_out_code`, `no_empty_block`, `no_orelse_unreachable`, `no_literal_only_bool_expression`, `no_hidden_allocations`, `switch_case_ordering`, `import_ordering`, `require_labeled_continue`, `no_global_vars`, `no_swallow_error`. The flag is required: plain `zig build lint` fails with a message naming the right command. zlinter is a lazy, lint-only dependency, so ordinary builds never fetch it; the first lint run needs `git` and network access (zlinter's transitive `zls` dependency is pinned via `git+https`).

A dead-code report built on LASP itself: `./tools/dead_code.sh [LASP_BINARY]` (see `AGENTS.md`). `./tools/union_reads.sh` lists direct TOML union reads in the grammar loader. `./tools/scale_check.sh <old> <new>` times parsing on 20k, 40k, and 80k-line generated files and prints the ratio per doubling (a human check, not a test gate). `./tools/hot_paths.sh` ranks hot functions and flags duplicate bodies as factoring candidates. `./tools/function_sizes.sh` ranks functions by byte length, `./tools/arity_report.sh` lists wide parameter lists, and `./tools/import_cycles.sh` reports import cycles (exit 1 when any exist).

Note: tests must run through `zig build test`. Plain `zig test src/*.zig` fails because module imports (`minish`, `toml`, `build_options`) are wired by `build.zig`, not discoverable standalone.

## 🚀 Development Roadmap & Future Extensions

### Roadmap
- **Phase 1**: CLI, file reader, tokenizer, JSON output operations.
- **Phase 2**: Grammar loader, Trie automaton builder, token-guided pattern matching.
- **Phase 3**: Multi-language support, identifier capture, block boundary logic.
- **Phase 4**: Parallel repository parsing, integration with MCP, chunk embedding generation.

### Future Extensions
- **Repository Pattern Discovery**: Detecting structural similarities algorithmically to extract DSLs organically.
- **Structural Embeddings**: Encoding graph structures into LLM vector dimensions.
- **Cross-language Structural Indexing**: Querying architecture beyond single language ecosystems (Call graph, dependency graphs, doc comment extraction).
- **Self-learning Syntax Rules**: Having LLMs observe missing patterns to infer updated weights in probabilistic rules.
- **Vector Search Integration**.
