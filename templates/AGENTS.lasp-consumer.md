# AGENTS.md

Guidance for AI coding agents working in this repository. This project uses **LASP**, a language-agnostic structural code parser, via a globally installed `lasp` binary.

> Print this file with `lasp agents > AGENTS.md`: the text always matches the installed `lasp`. If `AGENTS.md` already has project text, print to a temporary file (`lasp agents > /tmp/lasp-agents.md`) and merge. It assumes `lasp` is on your `$PATH` and that project-specific grammars and feedback live under `.lasp/` in the project root.

## What LASP is

LASP is "jq for code structure." Given a source file and a TOML grammar, it detects structural constructs (functions, calls, classes, imports, blocks) and emits them as JSON events or filtered query results. It does **not** build a full AST — just the structural skeleton. Grammars are plain TOML, so you can describe any language or DSL without recompiling anything.

Use it to map a file's structure before editing, locate definitions and call sites, count constructs, and build refactor safety nets — faster and more precise than reading whole files or using naive `grep`.

## Prerequisites

- `lasp` installed globally and on `$PATH`. Verify:
  ```bash
  lasp --version
  ```
- If the command is not found, install LASP and re-run the check before relying on it.
- For command discovery and syntax help, use `lasp --help` or `lasp help`.
- `lasp agents` prints this guide.

## Project layout for LASP

Store everything LASP-related under a `.lasp/` directory at the **project root**:

```
<project-root>/
 ├─ .lasp/
 │   ├─ grammars/     # TOML grammar files, one per language (e.g. python.toml, erlang.toml)
 │   └─ feedbacks/    # dated evaluation reports when LASP mis-parses something
 └─ ...
```

- **Grammars**: `.lasp/grammars/<language>.toml`. Author or refine these as you encounter new languages or DSLs in the project. The LASP source repository ships example grammars under `examples/grammars/`; that path exists only in a LASP checkout, not in this project or in the `lasp` binary, so write the grammars you need from the "Writing a grammar" section below. Set `[language] name` to the language (for example `name = "python"`), not the grammar's name: it is an opaque string shared by every grammar of that language, and multi-grammar records expose it as `language` / `{language}`. `--grammar-dir <dir>` on a single file runs every grammar in that directory with no `extensions` gate. Because this directory is the default grammar source, `-g`/`--grammar-dir` may be omitted: `lasp parse <file>` runs every grammar whose `[language] extensions` suffix-match the file (several matches → one `{file, grammar, language, events}` entry each; none → raw tokens), and `lasp parse-dir <dir>` behaves as if `--grammar-dir .lasp/grammars` were passed.
- **Feedback**: `.lasp/feedbacks/<YYYY-MM-DD>.md`. Record false positives, false negatives, wrong token kinds, or missing features so the grammar (or LASP itself) can be improved.

Create the directories if they do not exist:

```bash
mkdir -p .lasp/grammars .lasp/feedbacks
```

## Dogfood rule: use LASP before reading files

**Prefer LASP over reading a whole file or grepping when you need structure.**

**Map a file's structure before editing it:**
```bash
lasp parse src/app.py -g .lasp/grammars/python.toml --node function --names-only
```

**Find a definition (wildcard matches any node type):**
```bash
lasp query '*[name="handle_request"]' src/app.py -g .lasp/grammars/python.toml --names-only
```

**Find all call sites of a function:**
```bash
lasp query 'call[callee="validate"]' src/app.py -g .lasp/grammars/python.toml --names-only
```

**Refactor safety net — diff structure before/after a change:**
```bash
lasp parse src/app.py -g .lasp/grammars/python.toml --node function --names-only > /tmp/before.txt
# ... make edits ...
diff /tmp/before.txt <(lasp parse src/app.py -g .lasp/grammars/python.toml --node function --names-only)
```

**Count constructs:**
```bash
lasp parse src/app.py -g .lasp/grammars/python.toml --node function --jsonl | wc -l
# (--jsonl counts events exactly, one JSON value per line; --names-only counts renderable captures)
```

**Pipe source from stdin** (no file on disk):
```bash
cat src/app.py | lasp parse - -g .lasp/grammars/python.toml --node function --names-only
```

Read the raw source only when you need the actual code text (to edit it, or to read a body LASP intentionally doesn't descend into).

## Commands

### Raw tokens — explore an unknown file
```bash
lasp parse <file> --tokens
```
Emits every token with kind and byte offsets. Plain `lasp parse <file>` does the same only when no default grammar in `.lasp/grammars` matches the file; with a matching default grammar it emits structural events, so pass `--tokens` to get tokens. Use this to discover the token patterns that mark structural constructs before writing a grammar.

### Structural parse (with grammar)
```bash
lasp parse <file> -g .lasp/grammars/<lang>.toml
lasp parse <file> --grammar .lasp/grammars/<lang>.toml   # long form
```

### Filters and output modes
```bash
lasp parse <file> -g .lasp/grammars/<lang>.toml --node function   # only events of one type (ASCII case-insensitive)
lasp parse <file> -g .lasp/grammars/<lang>.toml --names-only      # first capture value per event, one per line
lasp parse <file> -g .lasp/grammars/<lang>.toml --alternatives    # each event gains an "alternatives" array of losing competitors (parse only)
lasp parse <file> -g .lasp/grammars/<lang>.toml --resemble      # advisory grammar-projected resemblance candidates in alternatives (parse only)
lasp parse <file> -g .lasp/grammars/<lang>.toml --jsonl         # NDJSON: one JSON value per line (parse/parse-dir/query)
lasp parse <file> -g .lasp/grammars/<lang>.toml --tokens       # the grammar's own token stream (declared kind names), as { "tokens": [...] }
lasp parse <file> -g .lasp/grammars/<lang>.toml --tokens --token-text  # also add each token's source bytes as "text"
lasp parse <file> -g .lasp/grammars/<lang>.toml --provenance   # add "pattern": N (the producing pattern's index) to each JSON event
```
Without a grammar, `parse` prints the default-profile tokens wrapped as `{ "tokens": [...] }` (one token object per line with `--jsonl`); `--tokens` prints the same stream explicitly and is rejected on `parse-dir`, `query` and `enclosing`. With `--tokens`, `--token-text` adds each token's source bytes as `"text"` (after `col`; non-UTF-8 bytes pass through the JSON escape).
`--node` and `--names-only` compose. Without a grammar (none given and no matching default grammar) they exit 1 with `error: --node has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars` (`--names-only` and `--provenance` give the same shape of error); `--node` with `--tokens` filters the token stream. `--field <name>` prints one named field per event (captures, count/extent integer fields, `confidence`, `partial`, `matched`/`total` on partial events, `line`/`col`/`start`/`end`, `type`); `--format '<template>'` prints one line per event, where `{name}` is a placeholder, `{{`/`}}` are literal braces, and `{file}`/`{grammar}` are reserved placeholders resolved from the output entry (they shadow same-named captures). A field an event lacks is skipped by `--field` (no line, exit 0) and prints empty inside `--format`; an unknown name is absent, not an error. String values are JSON-escaped without quotes (`\n`, `\t`, `\"`, ...), so one event is one line; `--names-only` prints raw capture bytes. Like `--names-only`, `--field` and `--format` need a grammar: without one they exit 1 with `error: --field has no effect on parse without a grammar; pass -g/--grammar or --grammar-dir` (`--format` likewise), and `query` without a grammar exits 1 with `error: query command requires --grammar/-g flag`. `--field` and `--format` are mutually exclusive with each other and with `--names-only`/`--jsonl`. `--alternatives` is parse-only (rejected on `query`), off by default, and ignored by `--names-only`; when set, each event carries an `alternatives` array listing the same-region candidates that lost the tiebreak, each with only `type`, `confidence`, and captures. `--resemble` is also parse-only: it scores each token's partial membership against the grammar's own declared run-shaped `[tokens]` kinds and appends the best above-floor match as an advisory alternative (`"source": "resemblance"` + `resembled_kind`/`membership`). It implies alternatives collection, never changes the winner, and emits nothing when the flag is off. `--jsonl` emits one JSON value per line (no wrapper; `file`/`grammar` lead in dir mode), is mutually exclusive with `--names-only`/`--field`/`--format`, and is rejected on `version`/`help`.

Arguments and flags of `lasp parse` (generated from the command table):

<!-- generated:flags parse -->
| Argument / flag | Meaning |
|---|---|
| `<file\|->` | Source file path, or '-' to read from standard input |
| `-g, --grammar <path>` | Grammar TOML file; without a grammar, raw tokens are printed |
| `--grammar-dir <dir>` | Grammar directory: every grammar runs on a file; on a directory, only those matching by extension |
| `-n, --node <type>` | Emit only events of this type (ASCII case-insensitive) (needs a grammar) |
| `--names-only` | Print the first capture of each event, one per line (needs a grammar) |
| `--jsonl` | Emit NDJSON (one JSON value per line) |
| `--field <name>` | Print one field value per event (e.g. --field callee) (needs a grammar) |
| `--format <template>` | Print one line per event from a template (e.g. {line} {name}) (needs a grammar) |
| `--alternatives` | Emit candidate alternatives for every event (needs a grammar) |
| `--resemble` | Annotate alternatives with grammar-projected token resemblance (needs a grammar) |
| `--provenance` | Emit the pattern index as "pattern": N in JSON (needs a grammar) |
| `--tokens` | Print the grammar's token stream instead of events |
| `--token-text` | With --tokens, add each token's source bytes as "text" |
<!-- /generated:flags -->

### Region discovery
```bash
lasp regions <file> --grammar-dir .lasp/grammars
lasp regions <file> --grammar-dir .lasp/grammars --jsonl --evidence
lasp regions <file> --grammar-dir .lasp/grammars --param window=7 --weights .lasp/weights.toml
```
`regions` runs every grammar over one file (no `extensions` gate) and reports contiguous regions as `explained`, `ambiguous`, `unknown` or `prose`, with per-candidate coverage, score and per-grammar coverage. A grammar with `[language] role = "prose"` detects prose instead of competing. `--param name=value` (repeatable) overrides thresholds, `--weights` selects a specificity table, and `--evidence` (only with `--jsonl`) adds a per-line record. `-g`, `--node`, `--names-only`, `--field`, `--format`, `--alternatives`, `--resemble` and `--provenance` are rejected. `lasp regions --help` lists its flags.

Arguments and flags of `lasp regions` (generated from the command table):

<!-- generated:flags regions -->
| Argument / flag | Meaning |
|---|---|
| `<file\|->` | Source file path, or '-' to read from standard input |
| `--grammar-dir <dir>` | Grammar directory (default: .lasp/grammars); every grammar runs |
| `--weights <file>` | Specificity weights table (default: .lasp/weights.toml when present) |
| `--param <name=value>` | Override a threshold; repeatable (window, min_cov, margin, ...) |
| `--jsonl` | Emit NDJSON: one params record, then region records |
| `--evidence` | With --jsonl, add one evidence record per non-blank line |
<!-- /generated:flags -->

### Grammar lint (`lasp check`)
```bash
lasp check .lasp/grammars/<lang>.toml
```
`lasp check` lints one grammar file for undeclared keyword literals: exact-text keyword elements (`"func"`, `"func?"`, `"func:KEYWORD"`) whose word is not declared in any `[keywords]` group. The engine would match them through the relaxed fallback (an identifier of equal text, at the lower relaxed weight), which is why an undeclared keyword lowers the score or, in a pattern made only of undeclared literals, falls below the confidence floor and emits nothing. One `WARNING ...` line per distinct undeclared word goes to stdout in first-use order, carrying the first pattern index and type and the use count; exit 0 with empty stdout when clean, exit 1 with findings (a missing or invalid grammar reports `error:` on stderr and exits 1). It reports only a word that tokenizes under the grammar's own vocabulary as exactly one `identifier` token spanning the whole text; captures, wildcards, punctuation, `word:IDENTIFIER` elements and declared words are not reported. Remedies go both ways: declare the word in `[keywords]`, or write `word:IDENTIFIER` when it is a plain identifier by design. Declaring has a cost: a declared word tokenizes as a keyword and no longer matches identifier positions (`$x:IDENTIFIER`). `lasp check` is the first lint of the planned family; the literal-not-a-token lint and the shadowed-pattern lint reuse this host and diagnostics table and are not built yet.

### Structural query (CSS-selector-inspired)
```bash
lasp query 'function' <file> -g .lasp/grammars/<lang>.toml
lasp query 'function[name="foo"]' <file> -g .lasp/grammars/<lang>.toml
lasp query 'call[callee!="print"]' <file> -g .lasp/grammars/<lang>.toml
lasp query '*[confidence>0.8]' <file> -g .lasp/grammars/<lang>.toml
```
`query` takes a file, `-` (stdin), or a directory; a single file needs `-g` (or a matching default grammar), and supports `--names-only` and stdin.

Arguments and flags of `lasp query` (generated from the command table):

<!-- generated:flags query -->
| Argument / flag | Meaning |
|---|---|
| `<selector>` | e.g. 'function', 'function[name="foo"]', '*[confidence>0.8]' |
| `<file\|->` | Source file path, or '-' to read from standard input |
| `-g, --grammar <path>` | Grammar TOML file; --grammar-dir or a matching default grammar can replace it |
| `--grammar-dir <dir>` | Grammar directory: every grammar runs on a file; on a directory, only those matching by extension |
| `-n, --node <type>` | Emit only events of this type (ASCII case-insensitive) (needs a grammar) |
| `--names-only` | Print the first capture of each event, one per line |
| `--jsonl` | Emit NDJSON (one JSON value per line) |
| `--field <name>` | Print one field value per event (e.g. --field callee) (needs a grammar) |
| `--format <template>` | Print one line per event from a template (e.g. {line} {name}) (needs a grammar) |
| `--provenance` | Emit the pattern index as "pattern": N in JSON (needs a grammar) |
<!-- /generated:flags -->

| Selector | Meaning |
|----------|---------|
| `function` | Events of type "function" (ASCII case-insensitive) |
| `*` | All events (wildcard) |
| `function[name="foo"]` | type is function and captured `name` equals `foo` |
| `call[callee!="print"]` | `callee` is absent or not equal to `print` |
| `*[confidence>0.7]` | confidence strictly above 0.7 |
| `function[args>1]` | numeric condition on an integer count field (`[[patterns.count]]`) — unquoted number compares against the field; `=`/`!=` also work |
| `call[confidence>=0.8]` | confidence at or above 0.8 (`>`, `<`, `<=` also work) |
| `function[line>=10][line<=20]` | position fields `line`/`col`/`start`/`end` (1-based line, 0-based byte column, byte offsets); a grammar integer field or capture of the same name shadows them |
| `*[type="call"]` | `type` is a selector field, compared ASCII case-insensitively (`=`, `!=`, `~=`, `^=`, `$=`); a capture named `type` shadows it and compares case-sensitively |
| `*[matched=3]` | `matched`/`total` are the partial-event sequence counts; absent on a full event, so this selects partials only |

**Directory mode:** `lasp query <selector> <dir> --grammar-dir .lasp/grammars` walks the tree, evaluates the selector per matching file, and writes the same `{ "file", "grammar", "language", "events" }` records (`language` only when declared) as `parse-dir` — only pairs with at least one match, so an empty result is `[]` with exit 0. `--jsonl` writes the flattened one-record-per-event stream. `-g`/`--grammar` and `--names-only` are rejected for a directory target; a missing path keeps the single-file error. Single-file `query` is unchanged.

### Enclosing

`lasp enclosing <file> <line>` prints the innermost event whose region covers a line (region = `start..@max(end, extent)`); add `--node function` so a nested `call` on the line does not win, and `--all` for the whole chain outermost first.

Arguments and flags of `lasp enclosing` (generated from the command table):

<!-- generated:flags enclosing -->
| Argument / flag | Meaning |
|---|---|
| `<file\|->` | Source file path, or '-' to read from standard input |
| `<line>` | 1-based line number |
| `-g, --grammar <path>` | Grammar TOML file; --grammar-dir or a matching default grammar can replace it |
| `--grammar-dir <dir>` | Grammar directory: every grammar runs on a file; on a directory, only those matching by extension |
| `-n, --node <type>` | Consider only events of this type (ASCII case-insensitive) |
| `--all` | Print every containing event, outermost first |
| `--names-only` | Print the first capture of each event, one per line |
| `--jsonl` | Emit NDJSON (one JSON value per line) |
| `--field <name>` | Print one field value per event (e.g. --field callee) |
| `--format <template>` | Print one line per event from a template (e.g. {line} {name}) |
| `--provenance` | Emit the pattern index as "pattern": N in JSON |
<!-- /generated:flags -->

### Stdin
Use `-` as the file path to read source from stdin:
```bash
echo 'def add(a, b): return a + b' | lasp parse - -g .lasp/grammars/python.toml
```

### Parse directory (batch processing)
```bash
lasp parse-dir <directory> --grammar-dir .lasp/grammars/
```
Parses all files in a directory using grammars from the specified directory. Useful for batch analysis of an entire codebase. `--names-only` is not supported here: `parse-dir --names-only` exits 1 with `error: --names-only is not supported on parse-dir`. Use `--jsonl` and filter the records instead.

Arguments and flags of `lasp parse-dir` (generated from the command table):

<!-- generated:flags parse-dir -->
| Argument / flag | Meaning |
|---|---|
| `<dir>` | Directory to parse |
| `--grammar-dir <dir>` | Grammar directory: every grammar runs on a file; on a directory, only those matching by extension |
| `-n, --node <type>` | Emit only events of this type (ASCII case-insensitive) (needs a grammar) |
| `--jsonl` | Emit NDJSON (one JSON value per line) |
| `--field <name>` | Print one field value per event (e.g. --field callee) (needs a grammar) |
| `--format <template>` | Print one line per event from a template (e.g. {line} {name}) (needs a grammar) |
| `--alternatives` | Emit candidate alternatives for every event (needs a grammar) |
| `--resemble` | Annotate alternatives with grammar-projected token resemblance (needs a grammar) |
| `--provenance` | Emit the pattern index as "pattern": N in JSON (needs a grammar) |
<!-- /generated:flags -->

A grammar's `[language] extensions` list decides which files it matches
(suffix match on the basename): `extensions = [".erl"]` matches `foo.erl`,
`sub/bar.erl`, not `foo.py`. Matching is recursive over subdirectories. Each
matching `(file, grammar)` pair emits one `{ "file", "grammar", "events" }`
object (with `language` after `grammar` when the grammar declares one) in a single JSON array; files matched by several grammars appear once
per grammar, unmatched files are skipped silently, and `--node <type>` filters
each entry's events. Without `--grammar-dir` the grammars in `.lasp/grammars`
are used; when there are none the output is `[]` with exit zero (and a `hint:`
line on stderr) — dir mode never reads its target as a single file.

### Help
```bash
lasp help          # General usage help
lasp --help        # Same as help
lasp -h            # Same as help
lasp parse --help  # Help for parse subcommand
lasp query --help  # Help for query subcommand
lasp parse-dir --help  # Help for parse-dir subcommand
lasp enclosing --help  # Help for enclosing subcommand
lasp regions --help    # Help for regions subcommand
lasp calibrate --help  # Help for calibrate subcommand
lasp check --help      # Help for check subcommand
lasp agents --help     # Help for agents subcommand
```

Help takes precedence over other flags: `lasp --help --version` shows help, not version. When no arguments are given (`lasp`), general help is printed to stderr and the exit code is 1 (exit codes: 0 success including no matches, 1 any error, and findings reported by `lasp check`).

### Version
```bash
lasp --version   # also: lasp -V  or  lasp version
```

## Writing a grammar

Grammars are TOML files in `.lasp/grammars/`. No recompilation is needed — edit and re-run.

Add `extensions` to `[language]` so `parse-dir` matches your files:

```toml
[language]
name = "python"
extensions = [".py"]
```

Then list patterns later:

```toml
[language]
name = "python"

[keywords]
function = ["def", "async"]
class = ["class"]
import = ["import", "from"]

[[patterns]]
type = "function"
sequence = ["def", "$name:IDENTIFIER", "("]

[[patterns]]
type = "class"
sequence = ["class", "$name:IDENTIFIER"]

[[patterns]]
type = "call"
sequence = ["$callee:IDENTIFIER", "("]

[blocks]
open = "{"
close = "}"
```

Keys of `[language]` (generated from the grammar key table):

<!-- generated:keys language -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `name` | string | - | Language association: a non-empty string naming the language, not the grammar. |
| `extensions` | array of strings | - | File-name suffixes the grammar applies to in directory mode; absent or empty matches no files. |
| `role` | string | - | `"prose"` marks a prose detector that never competes as a language. |
<!-- /generated:keys -->

Keys of `[keywords]`:

<!-- generated:keys keywords -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `<category>` | array of strings | - | Any category name: a list of words that tokenize as keywords. |
<!-- /generated:keys -->

Keys of `[blocks]`:

<!-- generated:keys blocks -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `open` | string | - | Block opening delimiter; empty means absent. |
| `close` | string | - | Block closing delimiter; empty means absent. |
<!-- /generated:keys -->

### Sequence elements

| Element | Matches |
|---------|---------|
| `"fn"` | Exact keyword text (also matches identifiers with reduced confidence) |
| `"("` | A quoted literal that the grammar's own vocabulary tokenizes as exactly one operator, symbol or delimiter token, matched by exact text, any length (so `"->"` and `"→"`), any script |
| `"-"` | Anchor sigil constructs on their leading operator — e.g. `["-", "module", "("]` for Erlang `-module(...)`, `["@", ...]` for Elixir attributes, `["&", ...]` for capture refs |
| `"identifier"` | Any identifier token |
| `"$name:IDENTIFIER"` | Identifier, captured into the `name` field (single token) |
| `"$name:IDENTIFIER(sep=...)"` | **Removed** — parenthesized capture parameters are rejected; use `[[patterns.capture]]` tables |
| `"$name:IDENTIFIER(suffix=...)"` | **Removed** — see `[[patterns.capture]]` |
| `"number"` | Any numeric token (kind wildcard; supports `number?`; captures nothing) |
| `"Config:IDENTIFIER"` | Identifier with exact text `Config` (no capture) |
| `"fn?"` / `"(?"` | Optional element — a present element adds to the score; an absent one does not prevent a full match, but the event scores below the maximum |


### Grammar-defined token kinds (`[tokens]`)
Without `[tokens]`, LASP tokenizes with the shipped `c_family` Preset (the built-in C-family profile as data). A grammar may replace that vocabulary with its own kinds, or extend the Preset:
```toml
[tokens]
extends = "c_family"   # optional; omit to replace the Preset wholesale
word = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
number = { match = [{ fragment = "digits" }, { optional = [".", { one_or_more = "0-9" }] }] }
quoted_atom = { match = ["'", { until = { close = "'", escape = "\\" } }] }
arrow = { choice = ["->", "=>"] }

[tokens.fragments]
digits = { one_or_more = "0-9" }
```
The `c_family` Preset, the vocabulary used when a grammar has no `[tokens]` (generated from the built-in file):

<!-- generated:preset c_family -->
```toml
# The c_family Preset: the built-in C-family token profile as data.
# Kinds are disjoint on the first byte, so declaration order and
# longest match tokenize identically.
[comments]
line = ["//", "#"]
block_open = "/*"
block_close = "*/"

[brackets.paren]
open = "("
close = ")"

[brackets.square]
open = "["
close = "]"

[brackets.brace]
open = "{"
close = "}"

[tokens]
string     = { choice = [ { fragment = "dq_span" }, { fragment = "sq_span" } ] }
number     = { match = [
  { fragment = "digits" },
  { optional = [ ".", { optional = { fragment = "digits" } } ] },
] }
identifier = { fragment = "ident" }
operator   = { one_of = '+\-*/=<>!&|^%~' }
delimiter  = { one_of = "(){}[]" }
symbol     = { one_of = ",;:.@?" }

[tokens.fragments]
digits      = { one_or_more = "0-9" }
ident_first = { one_of = "a-zA-Z_" }
ident_rest  = { zero_or_more = "a-zA-Z0-9_" }
ident       = [ { fragment = "ident_first" }, { fragment = "ident_rest" } ]
dq_span     = [ "\"", { until = { close = "\"", escape = "\\" } } ]
sq_span     = [ "'",  { until = { close = "'",  escape = "\\" } } ]
```
<!-- /generated:preset -->

- Each kind is a part, a sequence (`{ match = [...] }` or a bare list), or a one-key table, with an optional `class = "..."` beside it. Parts: `text` (or a bare string), `one_of`, `zero_or_more`, `one_or_more` (char-set specs: code-point literals and inclusive code-point ranges such as `a-zA-Z0-9_` and `α-ω`), `optional`, `choice`, `until` (`close`, optional one-code-point `escape`; an unclosed run extends to EOF) and `fragment = "name"`.
- Char-set specs: a `-` at the start or end of a spec, or written `\-`, is a literal; `\\` is a literal backslash; any other `\` use is an error. A member is one code point; ranges are by code point (`a-é`, `α-ω`). In TOML, double the backslash: `one_of = "a-zA-Z0-9_\\-"`.
- Matching is longest-match across kinds; ties go to the earlier kind in vocabulary order (new kinds in written order, then inherited Preset kinds). Input no kind claims advances one code point (or one maximal ill-formed subsequence) and yields no token.
- Classes: explicit `class`, else a kind named like a class (`string`, `number`, ...) takes it, else a finite-literal kind is a `symbol`, else `identifier`. Bare `"string"` elements and `$x:STRING` captures match string-class tokens.
- `extends`: declared kinds are added; a kind named like a Preset kind overrides it in place; `remove = ["name", ...]` drops inherited kinds. `extends`, `remove` and `fragments` cannot be kind names.
- Fragments (`[tokens.fragments]`) are reusable parts, late-bound after the `extends` merge. A fragment name must not collide with a kind, class or reserved name; cycles are load errors. Patterns cannot name fragments.
- Patterns reference kinds by name: bare `ident`, exact-text `foo:ident`, or typed capture `$field:ident`.
- Invalid declarations (unknown or ambiguous part keys, empty lists/texts/char sets, malformed char-set escapes, nullable matches, unknown presets/kinds/fragments, fragment cycles, duplicate kinds) are grammar errors naming the TOML path of the offending part.

### Capture modifier tables (`[[patterns.capture]]`)
Attaches separator/suffix span behavior to a field already declared bare in `sequence` (the removed `$field:KIND(sep=...)` form):
```toml
[[patterns]]
type = "fn"
sequence = ["identifier", "$n:IDENTIFIER"]

[[patterns.capture]]
field = "n"
separator = "."
suffix = "!?"
```
- `field` must name a capture from `sequence`; one table per field; at least one of `separator`/`suffix` (1–8 bytes each).

### Count tables (`[[patterns.count]]`)
Counts items inside a balanced `open`…`close` region and emits `field` as an **integer**:
```toml
[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
```
- Start rule: if the match's last token is an `open`, count that pair; otherwise the first `open` at or after the match.
- Emitted as a bare JSON number (never a quoted string), queryable with numeric conditions (`[args>1]`), and printed by `--names-only` only when the event has no string capture. `newline`/`indent`/`comment` tokens are not content.
- `nest` controls nested structural pairs (`"none"` default, `"all"`, or `[brackets]` pair names).
- Validation: each of `field`/`open`/`close`/`separator` required non-empty (1–8 bytes), ≤16 tables per pattern, no collisions with captures or earlier count fields.

### Region extent (`[[patterns.extent]]`)
Tells LASP where a matched construct's body ends, emitted as an author-named integer field:
```toml
[[patterns]]
type = "function"
sequence = ["identifier", "$n:IDENTIFIER", "("]

[[patterns.extent]]
field = "body"
open = "{"
close = "}"
```
- **Balanced mode** (`open`/`close`): depth-balanced scan to the matching close; extent = that close token's end. Start rule: if the match's last token is an `open`, that pair is used; otherwise the first `open` at or after the match. `nest` works as in count tables (balanced mode only). Unclosed/missing open ⇒ EOF; `open == close` uses the same-text anchor rule (no nesting).
- **Terminator mode** (`terminator` + optional `at_column`): extent = end of the first qualifying terminator token (column-filtered when `at_column` given; none ⇒ EOF).
- Extent values are bare JSON integers, numerically queryable (`[body>N]`), and `--names-only` prints the first string capture (the leading integer field only when there is none). Use them to slice a file by construct range (e.g. read exactly one function).
- Load-time validation: exactly one mode; `field` 1–64 bytes; delimiters 1–8 bytes; `at_column` 0–65535 and terminator-only; no field collisions with captures/counts; at most one table per pattern.

### Position constraint
Restrict a pattern to column 0 (line start):
```toml
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"
```
A pattern rejected by `position`, a constraint or the confidence floor does not hide a longer pattern that shares its prefix, and a failed match does not hide a match that starts inside it. Full events never overlap.

### Pattern constraints (filter false positives)
Use `[[patterns.constraints]]` with a `depth` that selects what to check:

| depth | Checks | Use for |
|-------|--------|---------|
| 0 | the captured field value | excluding known built-ins (`print`, `len`) |
| 1 | the immediately preceding token | excluding `fun(`, `= foo(` |
| 2..N | the last N tokens (lookback window) | excluding `-spec foo(`, `-type bar(` |

```toml
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"

[[patterns.constraints]]
type = "not"
depth = 1
values = ["fun", "="]

[[patterns.constraints]]
type = "not"
depth = 0
field = "name"
values = ["print", "len"]
```
Constraints are evaluated in order and short-circuit on the first rejection. `field` is required when `depth = 0` and forbidden otherwise.

### Comment prefixes
If the language's comments are not C-style (`//`, `#`, `/* */`), declare them so comment lines don't become token noise:
```toml
[comments]
line = ["%"]            # e.g. Erlang; use ["--"] for Lua/SQL/Haskell
block_open = "{-"
block_close = "-}"
```
Name kinds of comment with `[comments.kinds]` (kind name to prefixes; the longest matching prefix across `line` and all kinds decides the kind), and attach the run of one kind directly above a match as a field with `[[patterns.leading_comment]]`:
```toml
[comments]
line = ["//", "////"]
[comments.kinds]
doc = ["///"]
module_doc = ["//!"]

[[patterns]]
type = "pub_function"
sequence = ["pub", "fn", "$name:IDENTIFIER", "("]

[[patterns.leading_comment]]
kind = "doc"
field = "doc"           # optional join = "\n" (default)
```
- `--tokens` prints a named-kind comment with its kind name; patterns skip it unless one names the kind (`doc` or `$text:doc`).
- The field holds the run's lines, prefix and one space removed, joined with `join`. A blank line, a plain comment, another kind or code ends the run; trailing comments never join. Absent when there is no run; usable in `--field`, `--format` and `query` (`pub_function[doc~="allocator"]`).
- Load errors: at most 8 kinds, a prefix in one list only, kind names not reserved/Class/`[tokens]` names; per pattern at most 4 tables, `kind` must be a key of `[comments.kinds]`, `field` unique and not reserved.

Keys of `[comments]` (generated from the grammar key table):

<!-- generated:keys comments -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `line` | array of strings | the `c_family` Preset block | Line comment prefixes; empty entries are skipped. |
| `kinds` | table | - | Named comment kinds: kind name to prefix list; the longest matching prefix across `line` and all kinds decides the kind. |
| `block_open` | string | the `c_family` Preset block | Block comment opener; needs `block_close`. |
| `block_close` | string | the `c_family` Preset block | Block comment closer; needs `block_open`. |
<!-- /generated:keys -->

### Configurable confidence weights (optional)
```toml
[weights]
keyword = 0.6
identifier = 0.2
symbol = 0.15
relaxed_keyword = 0.1
```
Keys of `[weights]` (generated from the grammar key table):

<!-- generated:keys weights -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `keyword` | number | `0.5` | Weight of a matched keyword. |
| `identifier` | number | `0.2` | Weight of a matched identifier. |
| `symbol` | number | `0.2` | Weight of a matched symbol, operator or custom kind. |
| `relaxed_keyword` | number | `0.1` | Weight of an identifier accepted for a keyword. |
| `min_confidence` | number | derived | Minimum confidence to emit a candidate (0..1); absent means the derived floor (cap 0.3). |
<!-- /generated:keys -->

### Per-pattern prior (optional)
A `prior` key on a pattern multiplies its confidence: `final = clamp(evidence × prior, 0, 1)`. Range `(0.0, 2.0]`, default `1.0` (no-op). Use it to soft-demote a likely-false interpretation (below `1.0`) or boost a weak-but-likely one (above `1.0`) without hard blacklists — a strong-enough demotion drops the match below the confidence floor.
```toml
[[patterns]]
type = "call"
sequence = ["$callee:IDENTIFIER", "("]
prior = 0.8
```

### Grammar authoring tips
1. Keep patterns short — `"fn" IDENTIFIER "("` is ideal; don't try to match full argument lists.
2. Start patterns with a distinct keyword (`fn`, `class`, `import`) to avoid ambiguity.
3. Avoid `IDENTIFIER IDENTIFIER` sequences — they match too many unstructured contexts.
4. Focus on structural nodes: functions, classes, imports, calls, blocks. Skip expressions.
5. Use constraints and `position` to cut false positives instead of making patterns longer.

## Workflow: analyze an unfamiliar file

1. `lasp parse <file>` (no grammar) to see the raw token stream.
2. Identify the keyword/symbol patterns that mark the constructs you care about.
3. Write `.lasp/grammars/<lang>.toml` with those patterns.
4. `lasp parse <file> -g .lasp/grammars/<lang>.toml` and check the output.
5. Iterate: add captures, `position`, and constraints to remove false positives.
6. If LASP misbehaves in a way the grammar can't fix, record it under `.lasp/feedbacks/` (see below).

## Output fields

**Token events (no grammar):** `type` (identifier, keyword, symbol, string, number, operator, newline, indent, comment, delimiter), `start`, `end` (byte offsets), `line` (1-based), `col` (0-based byte column).

**Structural events (with grammar):** `type`, `start`, `end`, `line`, `col`, `confidence` (0.0–1.0), optional `block_start`, captured fields such as `name` / `callee`, and integer count fields (bare JSON numbers) from `[[patterns.count]]` tables.

### Confidence

`confidence` is a weighted evidence ratio: the weights of the matched pattern elements divided by the pattern's maximum score, multiplied by the pattern's `prior`, clamped to [0, 1]. It is not a calibrated probability, and the same value from two grammars does not mean the same thing.

A full match of a pattern whose literals are declared in `[keywords]`, with no absent optional element and no `prior` below 1.0, scores the maximum. A lower score has a concrete cause:

| Cause | What the output shows | What to do |
|-------|-----------------------|------------|
| Partial event | `partial: true`, `matched`, `total` | Read the source: the code is cut off or the pattern is too loose |
| Relaxed keyword | below the maximum, no `partial`; `lasp check` names the word | Declare the word in `[keywords]`, or write `word:IDENTIFIER` |
| Absent optional element | below the maximum, no `partial` | Decide whether `?` should be required |
| `prior` below 1.0 | below the maximum, no `partial` | Intended demotion; check the pattern |
| Below the confidence floor | no event | Run `lasp check`; a pattern of undeclared literals can drop every match |

A candidate below the confidence floor is dropped. The floor is derived per pattern from its cheapest admissible prefix and its `prior` (capped at 0.3); set `[weights] min_confidence` (0..1) to override it for the whole grammar.

`[confidence>N]` filters by score, not completeness: partial and relaxed events can pass it, and a score above a threshold does not measure whether a match is correct. To know why an event scores below the maximum, read `partial`, `matched`/`total`, and run `lasp check <grammar>`.

`lasp check <grammar>` reports undeclared keyword literals in a grammar.

## Recording feedback

When LASP mis-parses something the grammar cannot reasonably fix, append to a dated report in `.lasp/feedbacks/<YYYY-MM-DD>.md`. Capture:

- **Type**: false-positive | false-negative | wrong-token | missing-feature
- **File** and line, and the **grammar** used (path under `.lasp/grammars/`)
- **What happened vs. what should happen** — include the offending event JSON or the raw token stream around the location (`lasp parse <file>` with no grammar)
- A minimal repro if you can isolate one

Example entry:
```markdown
## Function heads missed after a comment with an apostrophe

**Type:** false-negative
**Date:** 2026-08-30
**File:** src/mod.erl:40
**Grammar:** .lasp/grammars/erlang.toml
**Details:** `lasp parse src/mod.erl -g .lasp/grammars/erlang.toml --node function`
returned 2 of 22 heads. Header comment contains an apostrophe; without a
configured `%` line-comment prefix the apostrophe opened a spurious string that
swallowed later code. Fix: add `[comments]` with `line = ["%"]` to the grammar.
```

## Where LASP helps vs. where it doesn't

- **Use LASP for:** structural overviews, locating definitions and call sites, counting constructs, cross-file reference maps, and refactor diffs. Its call-site counts are more precise than naive `grep` because it understands token structure.
- **Use grep + read for:** exact-text search with surrounding context, and reading bodies to edit them. LASP is a structural-overview tool, not an editor — the two are complementary.
