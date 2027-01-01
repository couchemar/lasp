# LASP Usage Guide for Coding Agents

## What LASP Does

LASP is a language-agnostic structural parser. Given source code and a TOML grammar file, it detects structural constructs (functions, calls, structs, imports) and outputs them as JSON. No full AST — just the structural skeleton.

## Binary

The LASP binary is located at `.bin/lasp`. It is a standalone CLI tool with no runtime dependencies.

## Text model

Text is UTF-8: source, grammar strings, selectors, templates and every output framing. A char set is a set of code points, resemblance counts code points, and input no kind claims advances one code point. Offsets and `col` are byte addresses into the source, not text positions. JSON output is always valid UTF-8 (ill-formed bytes become `\ufffd`; `start`/`end` still address the original bytes).

ASCII is an explicit downgrade, used only for these vocabularies: grammar DSL syntax characters, selector operators and template braces, the `c_family` Preset's `ident_first`, `ident_rest` and `digits` sets, inline whitespace (space and tab) and the LF line end, the ASCII case fold of `type` (`--node` and `[type=...]`), numerals, and flag and command names. The enum-valued grammar keys (`role`, `position`, `nest`, the `embed` source, `extends` and class names) must be ASCII; any other value is a `NotAscii` load error naming the first non-ASCII byte. Caps (prefixes, delimiters, names) count bytes. The decision is recorded in `docs/decisions/0006-text-is-utf8.md`.

## Commands

### Raw token output (no grammar)

```bash
.bin/lasp parse <file>
.bin/lasp parse <file> --tokens
```

Returns every token with type, byte offsets, line number, and column, wrapped as
`{ "tokens": [...] }` (the same stream with or without the flag; `--jsonl` prints one
token object per line):

```json
{ "tokens": [
  { "type": "keyword", "start": 0, "end": 2, "line": 1, "col": 0 },
  { "type": "identifier", "start": 3, "end": 6, "line": 1, "col": 3 }
] }
```

Use this to explore a file's token structure before writing a grammar.

### Token output under a grammar (`--tokens`)

`parse --tokens` prints the grammar's own token stream instead of its events — the exact
stream the engine consumes, so a grammar's `[tokens]`, `[keywords]` and `[comments]` are
visible:

```bash
.bin/lasp parse src/app.py -g .lasp/grammars/python.toml --tokens
.bin/lasp parse src/app.py -g .lasp/grammars/python.toml --tokens --jsonl
.bin/lasp parse src/app.py --grammar-dir .lasp/grammars --tokens
```

- **Type names**: a token is written with its vocabulary kind name (`ident`, `punct`,
  or an inherited Preset kind such as `identifier`/`number`); `comment`, `newline`
  and `indent` keep built-in names. A comment of a named kind (`[comments.kinds]`) is
  written with that kind's name (`doc`, `module_doc`). A keyword overlay token stays
  `keyword`.
- **Framings**: one grammar gives the bare `{ "tokens": [...] }` document; several
  grammars (Default_Search or `--grammar-dir`) give one record per grammar in filename
  order, `{ "file", "grammar", "language"?, "tokens": [...] }` (`language` only when the
  grammar declares one). `--jsonl` writes one token object per line, with `file`,
  `grammar` and `language` leading for several grammars.
- **Filter**: `--node <kind>` keeps the tokens whose type equals `<kind>`,
  ASCII case-insensitively, as it filters events. With `--tokens` it filters with or without a
  grammar (without one, on the default-profile names such as `comment` or `identifier`);
  plain `parse` without `--tokens` and without a grammar still ignores `--node`.
- **Text**: `--token-text` (with `--tokens`) adds `"text"` to each token record, after
  `"col"`: the token's source bytes `source[start..end]` (the whole token, including a
  multi-line comment's line breaks). The value is escaped with the same JSON string escape
  as other strings: `"` and `\` are escaped, control bytes below 0x20 are escaped (`\b`,
  `\t`, `\n`, `\f`, `\r`, others as `\u00xx`), and DEL and well-formed UTF-8 bytes of 0x80
  and above pass through unchanged. Each maximal ill-formed UTF-8 subsequence is replaced by
  the JSON escape `\ufffd`, so the JSON output is always valid UTF-8.
- **Conflicts**: `--tokens` with `--names-only`, `--field`, `--format`, `--alternatives`,
  `--resemble` or `--provenance` is a usage error naming both flags; on `parse-dir` it is
  `error: --tokens is only supported on parse`; `query` and `enclosing` reject it as an
  unrecognized flag. `--token-text` requires `--tokens` (a usage error when `--tokens` is absent).

### Stdin pipe support

Use `"-"` as the file path to read source from stdin instead of a file:

```bash
echo 'fn add(a: i32, b: i32) i32 { return a + b; }' | .bin/lasp parse -
echo 'fn add(a: i32, b: i32) i32 { return a + b; }' | .bin/lasp parse - -g examples/grammars/zig.toml
cat src/main.zig | .bin/lasp parse - -g examples/grammars/zig.toml
```

When `"-"` is the target path, LASP reads all bytes from stdin until EOF and processes them identically to file input. Empty stdin produces an empty events array.

### Structural parsing (with grammar)

```bash
.bin/lasp parse <file> --grammar <grammar.toml>
# or short form:
.bin/lasp parse <file> -g <grammar.toml>
```

Arguments and flags of `parse` (generated from the command table; `zig build docs` rewrites this table):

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

When `-g` is omitted, grammars load from `.lasp/grammars` in the current
directory (the default grammar source): every grammar whose
`[language] extensions` suffix-match the target basename runs — one match
behaves exactly like explicit `-g`; several matches emit one
`{ "file", "grammar", "language", "events" }` entry per matching grammar
(sorted by grammar filename); zero matches fall back to raw-token output.
`--names-only` with several matches is an error. Stdin (`-`) never uses the
default.

Two identities: the **grammar identity** is the grammar file's basename (the
`grammar` field); the **language association** is the optional `[language] name`,
an opaque string compared byte-for-byte, with no interpretation of its content.
Several grammars may share one association (`name = "python"` in both
`python-functions.toml` and `python-imports.toml`); a grammar without one is an
independent candidate. The `language` field appears directly after `grammar` in
multi-grammar records and their `--jsonl` lines, only when the grammar declares
a name, and `{language}` is the matching line-output placeholder (`language`
is a reserved field name, so no capture uses it). An empty or ASCII-whitespace-only `name` is a grammar load
error. `--field language` and `{language}` also work with a single `-g`
grammar, although single-grammar JSON carries no `language` field; for a
grammar without a name, `{language}` renders empty and `--field language`
prints no line.

An explicit `--grammar-dir <dir>` on a single file (`parse`, `query`, `enclosing`) is the
**Explicit_Set**: every grammar in the directory runs on that file with **no `extensions`
gate**, because the user chose the set. One grammar prints the single-grammar shape; several
print Multi_Records in sorted grammar filename order, each with `language` when declared.
`-` reads standard input. The Default_Search keeps its gate, and `parse-dir` and directory
`query` keep per-file matching. `-g` together with `--grammar-dir` is a usage error on the
three single-file commands; `parse-dir` still accepts both. A missing directory reports
`error: grammar directory not found: <dir>`, an empty one `error: no grammars found in <dir>`,
and a missing target file is reported first.

Returns structural events with captures, confidence scores, and position info:

```json
{ "events": [
  { "type": "function", "start": 0, "end": 15, "line": 1, "confidence": 1.00, "col": 0, "name": "add" }
] }
```

### Partial structural events

Partial matching is default-on. When a region ends at a non-continuable token or EOF after a proper pattern prefix, LASP can emit a normal event with `"partial": true`, `matched`, and `total`. `matched` counts matched sequence elements (not tokens in a multi-token capture), and `total` is the pattern's sequence length. A partial needs at least two matched required elements and at least one matched literal word: a declared keyword, a relaxed keyword (an undeclared literal that matched an identifier), or an exact-text element such as `Config:IDENTIFIER`. Captures, kind wildcards and punctuation never count as a literal word, so a lone identifier (`foo`) or `name =` emits nothing. Position and other constraints and the confidence floor still apply. A partial is emitted when the partial rule admits it and its confidence reaches the pattern's floor. No partial candidate is emitted when the region already has a full candidate. `matched` and `total` saturate at 65535.

A pattern whose unmatched elements are all optional (`?`) is not partial: if every required element matched, the region-end candidate is a full event with no `partial` keys. With `["fn", "$name:IDENTIFIER", "(?"]`, `fn add` at EOF and `fn add +` both give a full function below the maximum (the absent optional element).

Integer fields (`[[patterns.count]]`, `[[patterns.extent]]`) on a partial are computed from the end of the matched prefix, as for a full event. An extent therefore reports the end of the next balanced region, or end-of-file when none follows.

For a grammar declaring `fn` as a keyword, with default weights and prior and `sequence = ["fn", "$name:IDENTIFIER", "("]`, the input `fn add` yields:

```json
{ "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "partial": true, "matched": 2, "total": 3, "name": "add" }
```

A longer prefix with `examples/grammars/zig.toml`: `pub fn add` yields `{ "type": "pub_function", "start": 0, "end": 10, "line": 1, "confidence": 0.86, "col": 0, "partial": true, "matched": 3, "total": 4, "name": "add" }`. On valid source (LASP's own `src/**/*.zig` with that grammar) no partial events appear; they show up on truncated code.

Full events have none of these three keys and retain their existing object bytes. The same partial fields appear in wrapped JSON, `--jsonl`, and directory results. Full candidates outrank partial candidates, then confidence, match length, and grammar order decide within each class. When skipping optional elements to a terminal leaves the triggering token unconsumed, LASP retries it from the root so a following construct is not lost.

### NDJSON output (`--jsonl`)

Opt-in, one-JSON-value-per-line framing — no document wrapper. Each record is
the same object as the corresponding Wrapped_Form element, with exactly one
`\n` terminator, so records are independently greppable and streamable:

```bash
.bin/lasp parse file.zig -g examples/grammars/zig.toml --jsonl
.bin/lasp parse-dir <dir> --grammar-dir <gdir> --jsonl
.bin/lasp query 'function' file.zig -g examples/grammars/zig.toml --jsonl
```

- Single-file `parse`: one line per structural event; the raw-token fallback
  emits one line per token; zero events/tokens ⇒ zero bytes.
- `parse-dir` and multi-grammar defaults: every event of every
  `{ "file", "grammar", "language", "events" }` entry (`language` only when the
  grammar declares one) flattens into its own line whose FIRST fields are
  `file`, `grammar` and, when present, `language` (remaining fields byte-identical to
  the wrapped event); entries with no events emit nothing.
- The trailing document newline that Wrapped_Form adds is suppressed in
  `--jsonl` mode (each record already ends in `\n`).
- Mutually exclusive with `--names-only` (usage error). Rejected on
  `version`/`help` — `--jsonl --version` and `--jsonl --help` included.
  Flag off ⇒ output byte-for-byte identical to today's wrapped JSON.



Parses every file in a directory tree whose extension is declared by a grammar
in `--grammar-dir`, emitting one JSON array of per-file results:

```bash
   bin/lasp parse-dir <dir> --grammar-dir <grammar-dir> [--jsonl]
```

Arguments and flags of `parse-dir` (generated from the command table; `zig build docs` rewrites this table):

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

Behavior:
- Recursively walks `<dir>`; every regular file is checked against every loaded
  grammar's `[language] extensions` list (`std`em.endsWith` suffix match on the
  basename — `.erl` matches `foo.erl`; the dot-less form like `erl` is the
  broader documented suffix).
- A file is parsed once **per matching grammar** (multi-grammar-per-extension
  yields one entry per grammar), and unmatched files are skipped silently.
- A grammar without `[language] extensions` never matches in directory mode.
  When the set has at least one grammar and the directory has at least one
  file but no file matches any grammar, stdout and the exit code are the same
  as for any empty result (`[]` or no lines, exit 0) and stderr gets one line:
  `hint: no file under <dir> matches the extensions of any grammar`, with
  `; grammars without [language] extensions never match in directory mode`
  appended when some grammar of the set declares none. The hint is not printed
  when any file matches (even if another grammar has no extensions) or when
  the directory has no files. The same rule covers directory `query`
  (`enclosing` and `regions` take one file); `calibrate` keeps its own `no labeled corpus files`
  error. `--jsonl` does not change it.
- Entries are sorted by the relative `file` path in byte order (the order of
  `LC_ALL=C sort`), then by grammar filename for a file matched by several
  grammars. Wrapped JSON, `--jsonl` and `--node` keep that order. Byte order
  compares `-` before `/`, so `a-b/x.erl` comes before `a/x.erl`. If a file
  cannot be read, the error names the first unreadable file in this order.
- Output is a JSON array; each entry is `{ "file", "grammar", "language", "events" }`
  (`language` only when the grammar declares one) where `events` is byte-identical to what single-file
  `.bin/lasp parse <file> -g <grammar>` emits for that file.
- `--node <type>` filters each entry's `events` (empty array when nothing
  matches). `--names-only` is rejected on `parse-dir` (`error: --names-only is not supported on parse-dir`, exit 1, empty stdout).
- `-g`/`--grammar` is rejected on `parse-dir` (`error: -g/--grammar is not supported on parse-dir; use --grammar-dir`, exit 1, empty stdout): the grammars come from `--grammar-dir` or the default directory. The rejection applies with or without `--grammar-dir`.
- A flag with no effect is a usage error, never silently ignored. With no grammar at all (empty default directory), `--node`, `--alternatives`, `--resemble` and `--provenance` give `error: <flag> has no effect on parse-dir without a grammar; pass --grammar-dir or add grammars to .lasp/grammars`. `--alternatives`/`--resemble` with `--field`/`--format` give `error: <flag> is only valid with JSON output`.
- `--alternatives` and `--resemble` apply per file exactly as on `parse` (see Alternatives output): every event in every entry carries its `alternatives` array when requested.
- No `--grammar-dir` ⇒ the default `.lasp/grammars` is used when present (same
  loader, order, and behavior); with no default dir either, every file matches
  nothing ⇒ `[]` with exit zero.
- Grammars are loaded in sorted filename order; a malformed grammar aborts with
  the usual grammar error message, naming the offending grammar path.

```json
[ { "file": "a.erl", "grammar": "erlang.toml", "events": [ { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0 } ] },
  { "file": "sub/c.erl", "grammar": "erlang.toml", "events": [ { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
```

Target paths may be relative, absolute, or carry a trailing slash.

### Node type filtering (`--node` / `-n`)

Emit only structural events matching a specific type name:

```bash
.bin/lasp parse file.zig -g examples/grammars/zig.toml --node function
.bin/lasp parse file.zig -g examples/grammars/zig.toml -n call
```

The comparison is ASCII case-insensitive. When the filter matches zero events, the output is a valid JSON object with an empty events array. When no grammar is specified, `--node` has no effect and is a usage error (`error: --node has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars`, exit 1; on stdin, which never reads the default directory, the fix is `-g/--grammar, --grammar-dir, or --tokens`); with `--tokens` it filters the token stream. A matching default grammar from `.lasp/grammars` counts as a grammar.

### Alternatives output (`--alternatives`)

Opt-in, parse-only boolean flag: every winning event gains an `alternatives` JSON array listing the losing competitors from the same overlapping region, each with only `type`, `confidence`, and its captures (no position fields). A loser that is a partial candidate also carries `"partial": true` right after `confidence`; full losers are unchanged. The winner keeps all its fields. When the flag is absent, output is byte-for-byte identical and no `alternatives` key appears. The flag is rejected on `query`, rejected with `--names-only`, `--field` and `--format` (`error: --alternatives is only valid with JSON output`) and rejected without a grammar (`error: --alternatives has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars`).

```bash
.bin/lasp parse file.zig -g examples/grammars/zig.toml --alternatives
```

```json
{ "type": "function", "start": 0, "end": 10, "confidence": 0.90, "name": "foo",
  "alternatives": [ { "type": "call", "confidence": 0.60, "callee": "foo" } ] }
```



### Resemblance output (`--resemble`)

Opt-in, parse-only boolean flag: scores each token's partial membership against the grammar's own declared run-shaped kinds - a start-set part followed by a continue run, written directly or through fragment references (relaxed recognition) - and surfaces the best above-floor match as an advisory alternative on the affected event. Inherited Preset kinds take no part, even when a fragment they use was overridden. A token that no kind fully recognizes (e.g. `0x01` under a `number` kind whose set is `0-9`) appears as a low-confidence `number` candidate — the grammar is the feature basis, the binary supplies only the scoring.

`--resemble` implies `--alternatives` collection for the affected regions; resemblance candidates appear in the event's `alternatives` array with `"source": "resemblance"`, `"resembled_kind"` (the resembled kind name), and `"membership"` (the score, which equals the confidence). Grammar-matched candidates win their region unchanged; resemblance can never become the winner or create a primary event the grammar did not license. Rejected on `query`; with `--names-only`, `--field` or `--format` it is `error: --resemble is only valid with JSON output`; without a grammar it is `error: --resemble has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars`. No declared run-shaped kinds ⇒ no resemblance.

```bash
.bin/lasp parse file.txt -g grammars/num.toml --resemble
```

```json
{ "type": "literal", "start": 0, "end": 4, "confidence": 1.00,
  "alternatives": [ { "type": "number", "confidence": 0.83,
                      "source": "resemblance", "resembled_kind": "number",
                      "membership": 0.83 } ] }
```

Without the flag, output is byte-for-byte identical and no `source`/`resemblance` keys appear. See `tests/fixtures/grammars/resemblance.toml` (and `examples/grammars/erlang_tokens.toml`/`forth_tokens.toml` for `[tokens]` grammars).

Emit just the first capture value per event, one per line — plain text, no JSON:

```bash
.bin/lasp parse file.zig -g examples/grammars/zig.toml --names-only
```

Output:

```
add
subtract
multiply
```

Events with no captures are skipped. `--names-only` prints the raw capture bytes, not escaped, as text lines (not JSON), so a capture that spans lines prints over several lines; use `--field` for escaped one-line values. `--format` template literal text is likewise raw text, not JSON. When no grammar is specified, `--names-only` is a usage error (`error: --names-only has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars`, exit 1, empty stdout); `--provenance` gives the same shape.

### Field and template output (`--field`, `--format`)

`--field <name>` prints one named field per event, one per line; `--format '<template>'` prints one line per event built from a template:

```bash
.bin/lasp parse file.zig -g examples/grammars/zig.toml --field callee
.bin/lasp query 'call' file.zig -g examples/grammars/zig.toml --format '{type}:{callee}'
.bin/lasp parse-dir <dir> --grammar-dir <gdir> --format '{file}:{line}'
```

Both accept exactly the field names a selector accepts: string captures, integer fields from `[[patterns.count]]` and `[[patterns.extent]]`, `confidence`, `partial`, `matched` and `total` (partial events only), `pattern`, `line`, `col`, `start`, `end` and `type`.

Template grammar: `{name}` is a placeholder, `{{` prints a literal `{` and `}}` a literal `}`. Any other `{` or `}`, and an empty `{}`, is a usage error that names the byte offset (exit 1, empty stdout). Newlines and tabs in the template print unmodified.

Missing fields: `--field` prints no line for an event without the field (still exit 0), while a placeholder inside `--format` substitutes the empty string and the line is still printed. A name no event has is absent, not an error, so a typo yields empty output with exit 0.

`{file}`, `{grammar}` and `{language}` are reserved: they resolve from the output entry (the relative path, the grammar file name, and the grammar's `[language] name`; `-` for stdin); no capture can use these names (see Reserved field names). `{language}` renders empty for a grammar without a name, and `--field language` then prints no line. Both work with a single `-g` grammar even though single-grammar JSON has no `language` field. They are how `parse-dir`, a directory `query` and multi-grammar runs carry file context; without them those lines have none.

`confidence` prints with two decimals, exactly as `--jsonl` prints it. String values are escaped with the JSON string escape table (`\n`, `\t`, `\r`, `\\`, `\"`, other control bytes as `\u00xx`) without surrounding quotes, so one event is always one line; template literal text is never escaped. `--field` and `--format` require a grammar, for a file, stdin or a directory target (`parse-dir`, directory `query`): with no grammar at all LASP prints `error: <flag> has no effect on <command> without a grammar; pass <fix>` naming `--field` or `--format` and exits 1 (`<fix>` is `-g/--grammar, --grammar-dir, or add grammars to .lasp/grammars` on `parse`, `-g/--grammar or --grammar-dir` on `parse` from stdin, `--grammar-dir or add grammars to .lasp/grammars` on `parse-dir` and directory `query`). A matching default grammar from `.lasp/grammars` counts as a grammar. A value flag with no value reports the flag (`error: --node requires a value`, `error: --field requires a value`), and a following flag spelling counts as a missing value. `--field` and `--format` are mutually exclusive, and each is mutually exclusive with `--names-only` and `--jsonl`; `--names-only` keeps its rejections on `parse-dir` and directory targets.

### Composable pipelines

All three features compose together. Combine stdin, node filtering, and names-only output for powerful one-liners:

```bash
# Pipe source, filter to functions, get just names
echo 'fn add() void {} fn sub() void {}' | .bin/lasp parse - -g examples/grammars/zig.toml --node function --names-only

# List all function names in a file
.bin/lasp parse src/main.zig -g examples/grammars/zig.toml --node function --names-only

# Pipe source and filter to calls, JSON output
cat src/main.zig | .bin/lasp parse - -g examples/grammars/zig.toml --node call# Count functions in a file
# Count functions in a file — --jsonl emits one JSON event per line for exact counts
.bin/lasp parse src/main.zig -g examples/grammars/zig.toml --node function --jsonl | wc -l
.bin/lasp parse src/main.zig -g examples/grammars/zig.toml --node function --names-only | wc -l

# Find a specific function
.bin/lasp parse src/main.zig -g examples/grammars/zig.toml --node function --names-only | grep parseArgs

# Diff function lists between files
diff <(.bin/lasp parse a.zig -g examples/grammars/zig.toml --node function --names-only) \
     <(.bin/lasp parse b.zig -g examples/grammars/zig.toml --node function --names-only)
```

### Version

```bash
.bin/lasp --version   # same as: .bin/lasp -V  or: .bin/lasp version
```

Output for a released build:

```
lasp 0.5.0
```

Output for a development build (the working tree, or any build whose version or tree does not match the latest release):

```
lasp 0.5.0-dev+a2ff0ae
```

The version is embedded at build time. A build is **released** (plain `X.Y.Z`) only when the current commit carries a **git release tag matching the version** (`v0.5.0` or `0.5.0` for `0.5.0`) AND `build.zig.zon`'s version equals the latest dated `CHANGELOG.md` release AND the source tree is clean (git). Any other build reports `X.Y.Z-dev+<short-commit>` — including a clean commit past a release that carries no tag (the previously misreported mid-cycle case). When no git facts are available (no `.git`, no flake revision — e.g. a tarball build) it falls back to the plain version. The rule lives in `build.zig`; the Nix flake supplies commit/dirty hermetically from the flake revision (no `git` in the sandbox). The flake's default outputs (`packages.default`, `packages.lasp`) pass `-Dgit_tagged=false`, so an ordinary `nix build` reports dev. A released Nix build is produced by building the dedicated `packages.released` output (`nix build .#released`) from the tagged, clean release commit — it passes `-Dgit_tagged=true`, making it the Nix equivalent of the local tagged `zig build`. The clean-tree and changelog-match conditions still apply, so a dirty or version-mismatched `nix build .#released` still reports dev. To release: tag the release commit (`git tag vX.Y.Z`), bump `version` in `build.zig.zon`, and add a `CHANGELOG.md` entry (Keep a Changelog format). `--version`/`-V` is also accepted among other flags and exits before reading any file.

### Help

LASP provides built-in help for discoverability:

```bash
.bin/lasp help          # General usage help
.bin/lasp --help        # Same as help
.bin/lasp -h            # Same as help
.bin/lasp parse --help  # Help for parse subcommand
.bin/lasp query --help  # Help for query subcommand
.bin/lasp agents --help # Help for agents subcommand
```

Help is rendered from the command table (`command_specs` in `src/cli/command_table.zig`), so `lasp <command> --help` lists exactly the arguments and flags that command accepts, one description per flag, in the sections `Usage:`, `Arguments:`, `Flags:` and `Global flags:` (`-V`, `--version` and `-h`, `--help`, which every command accepts), followed by the command's notes. A flag that has no effect without a grammar ends with `(needs a grammar)`. The general help lists the usage lines, the global flags and a pointer to `lasp <command> --help`.

The argument and flag tables of the `parse`, `parse-dir`, `query`, `enclosing`, `calibrate`, `regions` and `check` sections below are generated from the same table. The text between `<!-- generated:flags <command> -->` and `<!-- /generated:flags -->` is rewritten by `zig build docs`; `zig build docs-check` and a test in `zig build test` fail, naming the block and `zig build docs`, when a block differs from the table. Change the table, never the generated text. Usage lines, error messages and conflict rules stay hand-written. The key tables of the grammar sections `[language]`, `[keywords]`, `[blocks]`, `[weights]` and `[comments]` and the pattern tables (`patterns`, `patterns.capture`, `patterns.count`, `patterns.extent`, `patterns.embed`, `patterns.leading_comment`, `patterns.constraints`) under "Writing a Grammar" are generated the same way from the grammar key table (`src/grammar/grammar_schema.zig`, the table the loader reads its keys through), between `<!-- generated:keys <section> -->` and `<!-- /generated:keys -->`; limits and rules stay in the prose around them. The consumer guide `templates/AGENTS.lasp-consumer.md` (printed by `lasp agents`) holds blocks of the same kinds, plus `<!-- generated:preset c_family -->` (the built-in token profile); `zig build docs` and `zig build docs-check` handle both documents.

Help takes precedence over other flags: `.bin/lasp --help --version` shows help, not version. The one exception is the first token: it must be a command, `--help`/`-h` or `--version`/`-V`. An unknown word with a help flag (`.bin/lasp explain --help`) is `error: unrecognized command`, and a leading flag that is not one of those (`.bin/lasp -g x --help`, `.bin/lasp -g x parse`) is `error: expected a command before -g`, naming the flag. Both exit 1. When no arguments are given (`.bin/lasp`), general help is printed to stderr and the exit code is 1 (see Exit Codes below).

## Structural Query (`lasp query`)

Query events using CSS-selector-inspired syntax. Requires a grammar (`-g`), or a
default in `.lasp/grammars` whose `[language] extensions` suffix-match the file
(one match behaves exactly like explicit `-g`; several matches emit one
`{ "file", "grammar", "language", "events" }` entry per matching grammar
(`language` only when declared); zero matches or an
absent default dir keep the `requires --grammar/-g` error).

### Syntax

```
lasp query '<selector>' <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
```

Arguments and flags of `query` (generated from the command table; `zig build docs` rewrites this table):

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

### Selector syntax

| Selector | Meaning |
|----------|---------|
| `function` | Events with type "function" (ASCII case-insensitive) |
| `*` | All events (wildcard) |
| `function[name="foo"]` | Functions where captured `name` equals "foo" |
| `function[name!="print"]` | Functions where `name` is NOT "print" (or field absent) |
| `call[confidence>0.7]` | Calls with confidence above 0.7 |
| `*[confidence>0.9]` | All events with high confidence |
| `call[confidence>=0.8]` | Calls with confidence at or above 0.8 |
| `function[line>=10][line<=20]` | Functions whose start line is between 10 and 20 (inclusive) |
| `function[line<50]` | Functions that start above line 50 |
| `*[partial="true"]` | Only partial events |
| `*[partial!="true"]` | Only full events (partial events excluded) |
| `function[name="foo"][confidence>0.8]` | Multiple conditions (AND) |

### Examples

```bash
# Find all functions
.bin/lasp query 'function' file.zig -g examples/grammars/zig.toml

# Find a specific function by name
.bin/lasp query 'function[name="add"]' file.zig -g examples/grammars/zig.toml

# Find high-confidence events
.bin/lasp query '*[confidence>0.8]' file.zig -g examples/grammars/zig.toml

# Find constructs in a line range (position fields)
.bin/lasp query 'function[line>=10][line<=20]' file.zig -g examples/grammars/zig.toml

# Exclude known built-in calls
.bin/lasp query 'call[name!="print"]' file.dart -g grammars/dart.toml

# Substring operators: contains / prefix / suffix (quoted values only)
.bin/lasp query 'function[name~="deadline"]' file.zig -g examples/grammars/zig.toml
.bin/lasp query 'function[name^="test_"]' file.zig -g examples/grammars/zig.toml
.bin/lasp query 'call[callee$="export_quotes"]' file.zig -g examples/grammars/zig.toml

# Names-only output for scripting
.bin/lasp query 'function' file.zig -g examples/grammars/zig.toml --names-only

# Pipe source via stdin
echo 'fn add() void {}' | .bin/lasp query 'function' - -g examples/grammars/zig.toml

# Combined: stdin + query + names-only
cat src/main.zig | .bin/lasp query 'function[name!="main"]' - -g examples/grammars/zig.toml --names-only
```

### Attribute conditions

- `[field="value"]` — equality: include events where capture `field` equals `value`
- `[field!="value"]` — negation: include events where `field` is absent or differs from `value`
- `[confidence>N]` / `[confidence>=N]` / `[confidence<N]` / `[confidence<=N]` — confidence thresholds: `>` and `<` are strict, `>=` and `<=` include the boundary (0.0–1.0)
- `[partial="true"]` / `[partial!="true"]` — `partial` resolves to the string `"true"` on a partial event; a full event has no such field (unless a grammar capture is named `partial`), so `!=` includes it
- `[field>N]` / `[field>=N]` / `[field<N]` / `[field<=N]` / `[field=N]` / `[field!=N]` — numeric conditions on integer count fields (`[[patterns.count]]`) and on the position fields below: unquoted numeric values compare against the event's numeric fields; `!=` includes events lacking the field, `=`/`>`/`>=`/`<`/`<=` exclude them (a `"..."`-quoted value always compares against string captures). An unquoted number with `=` or `!=` never equals a string capture, so `[n=2]` excludes and `[n!=2]` includes an event whose capture `n` is `"2"`; only `>`, `>=`, `<` and `<=` read a capture as a number
- `[line]` / `[col]` / `[start]` / `[end]` — position fields, usable with every numeric operator: `line` is the 1-based line of the match start, `col` the 0-based byte column of the match start, `start` and `end` the byte offsets of the match start and of its end, exactly as the JSON output reports them. These names are reserved, so no grammar capture or integer field can shadow them. A quoted value with `=` excludes the event, with `!=` includes it, and `~=`, `^=`, `$=` exclude it. An unknown field name excludes the event and is not an error.
- `[type]` — the event type name, compared ASCII case-insensitively with `=`, `!=`, `~=`, `^=`, `$=` (the same rule the type selector uses); `type` is a reserved field name, so no capture can shadow it
- `[pattern]` / `[pattern=N]` — the 0-based index of the grammar's `[[patterns]]` entry that produced the event, in file order (the same number `--provenance` writes as `"pattern"`); usable with every numeric operator, reserved so no capture can shadow it
- `[matched]` / `[total]` — on a partial event, the matched and total sequence-element counts (the same numbers the JSON `matched`/`total` fields show); absent on a full event, so `[matched=3]` selects partials only
- `[field~="text"]` — contains: include events whose capture `field` contains `text` as a substring (empty `text` includes every present-string field)
- `[field^="text"]` — prefix: include events whose capture `field` starts with `text`
- `[field$="text"]` — suffix: include events whose capture `field` ends with `text` — the fix for dotted captures: `[callee$="export_quotes"]` matches a `callee` of `client.export_quotes`
- Substring operators accept a **quoted string value only**; an unquoted value is a parse error (`ExpectedQuotedValue`). Against an absent field or a non-string field (e.g. an integer count), they exclude.
- Multiple conditions are AND-combined: all must pass

### Differences from `--node`

`--node` is a simple type filter on `lasp parse`. `lasp query` is more expressive:
- Attribute conditions (`[name="foo"]`, `[confidence>0.7]`)
- Negation (`[name!="print"]`)
- Wildcard type (`*`)
- Grammar is always required (no raw token mode)

### Directory mode

`lasp query` also takes a directory. `lasp query <selector> <dir> --grammar-dir <dir>` walks the tree, loads grammars exactly as `parse-dir` (from `--grammar-dir` or `.lasp/grammars` when omitted), evaluates the selector per file, and writes one `{ "file", "grammar", "events" }` record per matching `(file, grammar)` pair — the same array `parse-dir` writes. A pair with no matching event is omitted, so an empty result is `[]` with exit 0. `--jsonl` writes the same flattened one-record-per-event stream as `parse-dir`.

```bash
lasp query 'function[name="parseArgs"]' src --grammar-dir examples/grammars
```

Only grammars whose `[language] extensions` match a file run on it; when no file matches any grammar, stdout stays `[]` and stderr gets the one-line `hint:` described under `parse-dir`. `-g`/`--grammar` and `--names-only` are rejected for a directory target; a missing path keeps the single-file error. Single-file `query` is unchanged: `-n`/`--node` there filters the events before the selector runs. For a directory target with no grammar at all, `--node` and `--provenance` give `error: <flag> has no effect on query without a grammar; pass --grammar-dir or add grammars to .lasp/grammars`.

## `lasp enclosing`

`lasp enclosing <file> <line>` prints the innermost structural event whose region covers a 1-based line. It answers "grep found a line — which construct is it in?".

```bash
lasp enclosing tests/fixtures/enclosing/nested.zig 3 -g tools/grammars/zig_extent.toml --node function
```

Arguments and flags of `enclosing` (generated from the command table; `zig build docs` rewrites this table):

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

`<line>` is a positive decimal integer. Without `-g` and `--grammar-dir`, a matching default grammar from `.lasp/grammars` is used. `--node` is applied before ranking. `--names-only`, `--jsonl`, `--field` and `--format` frame the output as for `parse`.

An event's region is `[start, region_end)`. `region_end` is `@max(end, extent)` when the event's own pattern declares a `[[patterns.extent]]` table, and `end` otherwise. A grammar without an extent table therefore gives a region that covers only the matched header:

```toml
[[patterns]]
type = "function"
sequence = ["fn", "$name:IDENTIFIER", "("]

[[patterns.extent]]
field = "body_end"
open = "{"
close = "}"
```

A line's span runs from its first byte to just past its terminating `\n` (or to end of file). An event contains the line when its region and the span share at least one byte, so a closing brace or the last bytes of a region still count.

The default result is the containing event with the smallest region length (`region_end - start`); ties go to the later `start`, then to the earlier event in the event stream. Without `--node`, a short event on the line (for example a `call`) can be the innermost, so use `--node function` to get the enclosing function. `--all` prints every containing event, outermost first; its last entry is the default result.

Output is the same event bytes `parse` writes, in wrapped JSON, `--jsonl`, or `--names-only`. No containing event is an empty result with exit code 0. A missing file or grammar reports what `parse` reports; an invalid `<line>` reports `error: invalid line '<line>', expected a positive integer`; a line past the end reports `error: line <line> is past the end of the file (<count> lines)`. All exit 1.

## `lasp calibrate`

`lasp calibrate <corpus-dir> --grammar-dir <dir>` measures how specific each grammar pattern is to its own language, from your own corpus, and prints the result as a TOML weights table. A permissive pattern such as `$callee (` fires on unrelated code, so it is weak evidence that a region is that language. A pattern that fires only in its own language is strong evidence. The table is plain, editable data owned by the user. LASP ships none, and anything that reads the table works without it (see "Fallback" below).

```bash
lasp calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars
lasp calibrate corpus --grammar-dir grammars -o weights.toml
```

Arguments and flags of `calibrate` (generated from the command table; `zig build docs` rewrites this table):

<!-- generated:flags calibrate -->
| Argument / flag | Meaning |
|---|---|
| `<corpus-dir>` | Directory of source files to label and measure |
| `--grammar-dir <dir>` | Grammar directory (required); a grammar needs [language] name to be measured |
| `-o, --output <path>` | Write the weights table to a file instead of stdout |
<!-- /generated:flags -->

The corpus directory is walked as `parse-dir` walks it (sorted byte order), the grammar set loads in sorted filename order, and with `-o` stdout stays empty.

Errors, all exit 1: `error: calibrate command requires --grammar-dir`, `error: directory not found: <dir>`, `error: no labeled corpus files (check grammar extensions and [language] name)`, and a grammar that fails to load reports that grammar's error.

### Labeling

A corpus file's language is the `[language] name` shared by every grammar of the set whose `extensions` match the file's basename. There is no mapping table. A file matched by grammars of two or more different names is skipped as `ambiguous`. A file matched by no grammar, or only by grammars without a `name`, is skipped as `unlabeled`. Grammars without a `name` are listed under `skipped_grammars` with reason `no_language` and get no entries. Every line of a labeled file belongs to that file's language.

### Measurement

Every grammar that has a `name` runs on every labeled file, whatever its extensions. A corpus line is a line with at least one byte that is not ASCII whitespace; only LF ends a line, and blank lines are not counted. For the pattern at index `p` of a grammar of language `L`:

- `n_fire_own`: distinct corpus lines of language `L` on which an event of `p` starts.
- `n_fire_other`: the same count over lines of every other language.
- `lines_other`: the number of corpus lines of languages other than `L` (`N_other`).
- `weight = log((N_other + 1) / (n_fire_other + 1)) / log(N_other + 1)`, in `[0, 1]`: 1 when the pattern never fires on other languages, 0 when it fires on every other line.

A line counts once per pattern however many events start on it. Events are attributed to patterns by the pattern index they carry. A pattern with `n_fire_own + n_fire_other = 0` is unseen and has no `weight`. When the corpus has no line of another language (`N_other = 0`), the grammar's patterns have no `weight` and the grammar is listed under `no_other_language` in `[meta]`.

### Weights table

```toml
[meta]
format = 1
grammar_dir = "tests/fixtures/calibrate/grammars"
labeled_files = 4
skipped = [ { file = "data.dat", reason = "unlabeled" }, { file = "notes.txt", reason = "unlabeled" } ]
skipped_grammars = [ { grammar = "generic.toml", reason = "no_language" } ]
no_other_language = []
[meta.lines]
erlang = 7
python = 5
[[pattern]]
grammar = "python.toml"
grammar_hash = "18637c9faef4bbb7"
pattern = 1
type = "call"
category = "generic"
n_fire_own = 3
n_fire_other = 4
lines_other = 7
weight = 0.2260
```

There is one `[[pattern]]` per (grammar, pattern index) of every grammar with a `name`, ordered by grammar filename and then pattern index. `weight` has exactly four decimals. `grammar_hash` is a hash of the grammar file bytes, written as 16 lowercase hex digits. The same input prints byte-identical output.

A reader rejects a `format` other than 1, a `weight` outside `[0, 1]`, and a malformed entry, with an error naming the key.

### Staleness

When a loaded grammar's file hash differs from an entry's `grammar_hash`, the grammar was edited after calibration and pattern indices may have shifted. A consumer ignores that grammar's entries and reports the grammar as stale. Calibrate again to refresh them.

### Fallback

The effective weight of a pattern is its measured weight when the table has one and the grammar is not stale. Otherwise it comes from the pattern's shape category, which is derived from the compiled pattern alone, checked in this order:

| Category | Rule | Fallback weight |
|---|---|---|
| `word` | an element is a literal word (exact text over a non-punctuation kind) | 1 |
| `opseq` | two adjacent literal punctuation elements | 1 |
| `struct` | a string, number or delimited-span element next to a literal punctuation element | 1 |
| `sigil` | literal punctuation followed by an identifier capture | 1 |
| `generic` | anything else | 0 |

### Open limits

- Specificity between related languages (JavaScript and TypeScript, C and Java) is not separated: vocabulary they share lowers the weight of patterns distinctive to either.
- Generic `call` and `assignment` patterns get low weight, which can make a language whose grammar has mostly such patterns look weak.

## `lasp agents`

`lasp agents` prints the AGENTS.md guide for projects that use LASP to standard output and exits 0. It reads no file and no stdin and writes nothing but stdout; redirect it to write the file: `lasp agents > AGENTS.md` (if `AGENTS.md` already holds project text, print to a temporary file and merge, because the shell truncates the target first). The printed text is `templates/AGENTS.lasp-consumer.md`, embedded at build time, byte for byte, including the `<!-- generated:... -->` marker lines, which are invisible when the Markdown is rendered. The generated blocks inside it are rewritten by `zig build docs` (see "Help").

The command takes no arguments and no flags besides `-V`/`--version` and `-h`/`--help`. Anything else, such as `lasp agents extra-arg`, `lasp agents --jsonl` or `lasp agents -g x`, is `error: unrecognized flag` with exit 1 and empty stdout. A reader that closes the pipe early (`lasp agents | head -1`) is a clean exit 0.

## `lasp regions`

`lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]` discovers which grammars explain which parts of one file. It has no host grammar and no mapping table: every grammar of the set runs on the whole source, regardless of `extensions`, and the command reports contiguous regions with an outcome each.

```bash
lasp regions tests/fixtures/regions/sources/neutral.txt --grammar-dir tests/fixtures/regions/grammars
lasp regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars --jsonl --evidence
cat tests/fixtures/regions/sources/unknown.txt | lasp regions - --grammar-dir tests/fixtures/regions/grammars --param window=7
```

Arguments and flags of `regions` (generated from the command table; `zig build docs` rewrites this table):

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

### Shipped grammars

`examples/grammars/` ships a polyglot set: `markdown` (it shares the `markdown` association with `markdown_tasks`), `prose` (a prose detector with `role = "prose"` and no extensions), `bash`, `python`, `html`, `css`, `javascript`, `typescript`, `c`, `java` and `json`, next to `zig`, `erlang`, `erlang_tokens` and `forth_tokens`, and `blood` (`.blood`), `rattle` (`.rt`) and `antt` (`.antt`), grammars for three young languages bootstrapped from LASP's own token statistics and confidence feedback. Pass `--grammar-dir examples/grammars` to use them in place, or copy the ones you want into `.lasp/grammars/` to make them the default for every command. Each file declares `extensions` (except `prose`) and lists its known limits in a header comment. The host grammars mark embedded parts: a Markdown fence is labeled by its info string (```` ```bash ```` gives `bash`), a bash heredoc by the raw command word before `<<` (`python3` in `exec python3 - <<'PY'`; the label names no language unless it equals one), and HTML `<script>`/`<style>` interiors are embeds without a label, because the `type` value stays one quoted token. The prose detector counts six words in a row; apostrophes stay inside words.

### The three stages

1. **Grammar execution.** Every grammar runs independently with its own tokenizer. Each event keeps its grammar identity, pattern index, region bytes and `unclosed` state. An unclosed event contributes only `start..end`, never its EOF-reaching region end.
2. **Evidence.** Each content byte covered by a grammar's events is credited with the highest effective weight among the covering events; comment bytes get `comment_weight` when nothing credits more. A candidate's credit is the maximum over its grammars (a union, never a sum). Diversity is `log2(1 + k)`, where `k` counts the candidate's equivalence classes with at least one event starting in the span whose weight is at least `tau_d` (a class counts once however many of its events start there). Two patterns are equivalent when their sequences are equal element by element ignoring capture names and their count/extent specs are equal (the pattern `type`, capture names, `position`, constraints, `prior`, embed and leading-comment tables are not compared), so installing a duplicate grammar cannot raise a score. Bytes inside a grammar's long string-like tokens are opaque: a grammar whose opaque bytes exceed `1 - vis_share` of a window is unobservable there (not a loser), and opaque bytes common to every grammar of a candidate leave both its numerator and its denominator.
3. **Regions.** Per line and candidate, `coverage` is credited bytes over the denominator in the line's window and `score = coverage × diversity`. Window sums use prefix sums and class presence a sliding count, so the cost after grammar execution is linear in bytes and lines per candidate. A candidate is eligible when it is observable, its coverage is at least `min_cov` and its score is above 0. Outcomes are `explained` (one eligible candidate at or above `best × (1 - margin)`), `ambiguous` (two or more), `unknown` (none) or `prose`. A line whose only credit is comments or events below `tau_d` has score 0, so it is `unknown`, never a zero-score tie. Blank lines take the outcome of the previous non-blank line (the first non-blank line at the start of the file). A run shorter than `hysteresis` lines takes the outcome of the previous kept run (the first run is exempt), then maximal equal runs become regions.

### Candidates and prose

A candidate is a language association shared by one or more grammars, or a grammar without one (it stands alone). Grammars that share `[language] name` are one candidate. A grammar with `[language] role = "prose"` detects prose instead: it never competes as a language, and lines it covers are excluded from every candidate's numerator and denominator. `prose` is the only accepted role.

### Hints from embedding

A grammar that declares a `[[patterns.embed]]` table contributes hints. The Interior's full lines become a Hinted_Span: its edges clip windows and split regions, so no hysteresis run crosses them. A Region gets `label` and `label_source` (`<grammar>:<type>`) when it lies fully inside the innermost labeled span of its first line, whether or not the label names a language. Labels are raw strings: `<script type="text/x-custom">` stays a label, with no invented language. `--param boundary_hints=0` turns off boundaries and labels.

**Spans are full lines.** Only lines that lie entirely inside the Interior belong to a span. A closer on the same line as embedded code (`print(1) </script>`) costs that line.

**Class hints.** A label that equals a candidate's `[language] name` byte for byte (no case folding, no trimming) multiplies that candidate's score by `1 + class_hint` on the lines of the span, where the innermost span wins. The factor can lift the labeled candidate over rivals that tie or trail it, but the candidate must still reach `min_cov` on its unscaled coverage: a label with no evidence behind it does not explain a line. If every grammar of the labeled candidate is unobservable in the window, the line is `unknown`. A label that names no language still shadows outer spans. Reported `score` fields stay unscaled. `--param class_hint=0` turns class hints off; it is independent of `boundary_hints`.

**Quoted captures.** A `$x:STRING` capture keeps its quotes, so `"python"` never equals `python`. To get an unquoted label, declare a `[tokens]` vocabulary where the quote is its own literal token and the label is an identifier-like run:
```toml
[tokens]
open = "<"
close = ">"
eq = "="
quote = "\""
word = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_/.-" }] }
[[patterns]]
type = "script"
sequence = ["open", "script:word", "type:word", "eq", "quote", "$kind:word", "quote", "close"]
[[patterns.extent]]
field = "script_end"
terminator = "</script"
[[patterns.embed]]
label = "kind"
```
Extent delimiters are at most 8 bytes, so the closer is `</script` without the `>`.

### Outcomes and parameters

| Param | Default | Meaning |
|---|---|---|
| `window` | 9 | Lines in the sliding window (`window / 2` each side) |
| `min_cov` | 0.20 | Minimum coverage for a candidate to be eligible |
| `margin` | 0.15 | Relative margin: eligible candidates at or above `best × (1 - margin)` |
| `hysteresis` | 3 | Shortest run kept as its own region |
| `tau_d` | 0.50 | Minimum pattern weight counted in diversity |
| `vis_lines` | 3 | A string token spanning this many lines is opaque |
| `vis_share` | 0.50 | Opaque share above `1 - vis_share` makes a grammar unobservable |
| `prose_share` | 0.60 | Covered share for a line to be prose |
| `prose_win` | 0.50 | Prose share of a window that makes its line prose |
| `comment_weight` | 1.00 | Credit for comment bytes |
| `class_hint` | 0.50 | Class hint factor (0 to 10): a labeled candidate's score is multiplied by `1 + class_hint`; 0 turns class hints off |
| `boundary_hints` | 1 | 1 uses hinted spans as boundaries and labels; 0 turns both off |

`--param name=value` overrides one threshold and may be repeated (last wins). `window`, `hysteresis` and `vis_lines` must be at least 1; `boundary_hints` is 0 or 1; `class_hint` ranges over 0 to 10; the others range over 0 to 1. An unknown name or a bad value is a usage error. Every effective value is echoed in the output.

### Weights

Effective weights come from `--weights <file>`, else `.lasp/weights.toml` when it exists, else the corpus-free shape-category fallback (see `lasp calibrate`). The output echoes the source (`shape` for the fallback) and lists stale grammars whose file hash no longer matches the table. A missing table is `error: weights file not found: <path>`; a table that is not TOML is `error: invalid TOML syntax in weights file: <path>`; any other table error names the file (`error: invalid weights file <path>: <detail>`). All exit 1.

### Output

Wrapped JSON by default:

```json
{ "file": "s", "params": { "window": 9, "min_cov": 0.20, ... }, "weights": "shape", "stale_grammars": [],
  "regions": [ { "start": 0, "end": 19, "line": 1, "end_line": 3, "outcome": "ambiguous",
                 "languages": ["javascript", "typescript"],
                 "candidates": [ { "language": "javascript", "coverage": 0.75, "score": 0.75, "classes": 1,
                                   "grammars": [ { "grammar": "js.toml", "coverage": 0.75 } ] } ],
                 "unobservable": [] } ] }
```

`explained` regions carry `language` (or `language: null` and `grammar` for an unassociated grammar) instead of `languages`. With `--jsonl`, one `params` record comes first, then one `region` record per region, all with a `kind` and the `file`. `--evidence` (only with `--jsonl`) adds one `evidence` record per non-blank line with its outcome and each candidate's coverage, score, classes and observability. A region's `candidates` lists those with coverage above 0 over the region's own lines, best score first (ties: coverage, then grammar-directory order). In both, a candidate with coverage above 0 and no pattern class at or above `tau_d` (`classes` 0) also carries `"zero_score_reason":"no_class_at_or_above_tau_d"`: its diversity factor is 0, so its score is 0 whatever its coverage. A region's `unobservable` lists the candidates unobservable on more than half of its lines, for example when a stray `'` makes every tokenizer swallow the following lines into one string.

`tools/regions_bench.sh` runs the command on tracked benchmark fixtures with per-line truth labels (`tests/fixtures/regions/bench/`) and prints correct, honest-ambiguous, wrong and unknown shares, boundary error and purity. It is a measurement, not a gate.

### Open limits

- Prose beside code is not always separated, and comment-heavy code can be mistaken for prose.
- Related languages (JS/TS, C/Java) that share vocabulary often come out `ambiguous`; that is honest, not an error.
- Bash command lines are weakly covered by identifier-shaped patterns.
- Thresholds are uncalibrated prototype values; tune them per grammar set with `--param`.

## `lasp check`

`lasp check <grammar>` lints one grammar file for undeclared keyword literals: sequence elements that compile to an exact-text keyword matcher (`"func"`, `"func?"`, `"func:KEYWORD"`) whose word is not listed in any `[keywords]` group. The engine would match such an element through its relaxed fallback — an identifier of equal text at the lower relaxed weight — so the lint names the word instead of leaving only a lower `confidence` or a silent miss (a pattern of undeclared literals can fall below the confidence floor and emit nothing).

```bash
lasp check .lasp/grammars/python.toml
```

Arguments and flags of `check` (generated from the command table; `zig build docs` rewrites this table):

<!-- generated:flags check -->
| Argument / flag | Meaning |
|---|---|
| `<grammar>` | Grammar TOML file to lint |
<!-- /generated:flags -->

It loads the grammar through the same loader as the other commands, runs the pure lint over the loaded `Grammar` (no source file, no corpus), and writes one line per finding to stdout. It exits 0 with empty stdout when the grammar has no findings and exits 1 when any finding exists. A missing grammar file or an invalid grammar prints the usual `error: ...` line on stderr and exits 1; the lint does not run on a grammar that fails to load.

Each finding names one distinct undeclared word, once, in order of first use (pattern order, then element order), carrying the first pattern's 0-based index and type and the number of uses across all patterns:

```
WARNING pattern 0 (function): "func" is not declared in [keywords] (1 use); declare it, or write "func:IDENTIFIER" if it is a plain identifier
```

Findings are the product of the command: one `WARNING ...` line per finding, to stdout, with no `error:` or `hint:` prefix; stderr stays empty unless the grammar fails to load.

What is reported and what is not:
- every keyword literal element (optional elements and the `word:KEYWORD` form included) whose text is not a declared word, compared byte for byte (no case folding);
- only when the word tokenizes under the grammar's own vocabulary as exactly one `identifier` token spanning the whole text: a literal that is not one identifier token (for example `"->"` under the bare `c_family` Preset, where it is two operator tokens, or `"a-b"`) is not reported and is left to the literal-not-a-token lint;
- never a capture (`$name:IDENTIFIER`), a class or vocabulary-kind wildcard (`"identifier"`, `"number"`, `"string"`), a punctuation literal, an exact-text identifier or vocabulary-kind element (`word:IDENTIFIER`, `word:kind`), or a word already declared in `[keywords]`.

Remedies go both ways: declare the word in `[keywords]`, or write `word:IDENTIFIER` when it is a plain identifier by design. Declaring has a cost: a declared word tokenizes as a keyword and no longer matches identifier positions (`$x:IDENTIFIER`). Declare only words intended as keywords, and use `word:IDENTIFIER` for words that must match as ordinary identifiers too.

`lasp check` is the first lint of the planned family; the literal-not-a-token lint and the shadowed-pattern lint (see `docs/backlog.md`) reuse this host and the same diagnostics table and are not built here. The command changes no parsed event, `confidence`, match set or grammar load result.

## Writing a Grammar

Grammars are TOML files. You can write one for any language without recompiling LASP.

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
### Language metadata (`[language]`)

`name` is the optional language association (a non-empty string naming the
language, not the grammar). `extensions` is an array of file-extension
strings that selects which files the grammar applies to under `parse-dir`:

```toml
[language]
name = "erlang"
extensions = [".erl", ".escript"]
```

Absent `[language]`, absent `extensions`, and `extensions = []` all mean the
grammar matches no files in dir mode (the hint under `parse-dir` says so when
nothing matches). The shipped `zig`, `erlang`, `erlang_tokens`,
`forth_tokens`, `blood`, `rattle` and `antt` grammars declare their extensions; `prose` declares none by
design. Each entry must be a non-empty string;
anything else is a grammar error. Extensions are inert outside `parse-dir`
(single-file `parse` and `query` ignore them entirely).

The keys of `[language]` (generated from the grammar key table):

<!-- generated:keys language -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `name` | string | - | Language association: a non-empty string naming the language, not the grammar. |
| `extensions` | array of strings | - | File-name suffixes the grammar applies to in directory mode; absent or empty matches no files. |
| `role` | string | - | `"prose"` marks a prose detector that never competes as a language. |
<!-- /generated:keys -->

### Keywords (`[keywords]`)

Each key of `[keywords]` is a category name you choose; its list of words tokenizes as keywords (generated from the grammar key table):

<!-- generated:keys keywords -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `<category>` | array of strings | - | Any category name: a list of words that tokenize as keywords. |
<!-- /generated:keys -->

### Blocks (`[blocks]`)

`[blocks]` declares block delimiters (generated from the grammar key table):

<!-- generated:keys blocks -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `open` | string | - | Block opening delimiter; empty means absent. |
| `close` | string | - | Block closing delimiter; empty means absent. |
<!-- /generated:keys -->

The keys of `[[patterns]]` (generated from the grammar key table):

<!-- generated:keys patterns -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `type` | string | required | Pattern type name. |
| `sequence` | array of strings | required | The token sequence the pattern matches. |
| `capture` | array of tables | - | Capture modifier tables: separator or suffix handling per captured field. |
| `count` | array of tables | - | Count tables: integer fields counting separators between a balanced open/close pair. |
| `extent` | array of tables | - | Extent table: an integer field holding where the matched construct's region ends; at most one. |
| `embed` | array of tables | - | Embed table: marks the extent interior as another language; needs an extent; at most one. |
| `leading_comment` | array of tables | - | Leading comment tables: attach the comment run above a match as a string field. |
| `position` | string | - | Position constraint; `start` means column 0. |
| `prior` | number | `1.0` | Pattern precedence in (0, 2]. |
| `exclude` | removed | - | Removed; use `[[patterns.constraints]]`. |
| `not_preceded_by` | removed | - | Removed; use `[[patterns.constraints]]`. |
| `constraints` | array of tables | - | Constraint tables: reject a match by a captured value or by preceding tokens. |
<!-- /generated:keys -->

### Same-type pattern union

Multiple `[[patterns]]` entries that share the same `type` name are **alternatives of one type**: an occurrence matching any of them emits a single event of that shared type. This lets you describe one logical construct in several shapes:

```toml
[[patterns]]
type = "reference"
sequence = ["&", "$callee:IDENTIFIER"]          # bare capture ref  &foo

[[patterns]]
type = "reference"
sequence = ["&", "$callee:IDENTIFIER", "/", "number"]  # arity-qualified  &foo/1
```

Semantics:
- **Non-overlapping alternatives** each emit their own event (both forms above are detected).
- **Overlapping alternatives** collapse to one primary event per construct: full candidates before partial candidates, then highest confidence → longest match → grammar order. If one alternative's sequence is a prefix of another's and the source matches the longer form, the longer form wins — the shorter is never emitted separately from the same start.
- An optional-tail pattern (`["&", "$callee:IDENTIFIER", "/?", "number?"]`) can express the same full forms as a union, but partial-event status depends on the matched sequence and where the region ends.
- Failing alternatives are never exposed without `--alternatives` (a separate feature); by default only the winner is emitted.
- Works for any `type` name — the engine hardcodes none, and no new flags or grammar keys are needed.

### Failed attempts and shared prefixes

Patterns may share tokens anywhere; no ordering trick is needed:
- **A failed match does not hide a match that starts inside it.** When a match attempt fails (a token does not fit, a dead-end terminal is rejected, or the input ends), LASP resumes at the token after the attempt's first element, or after the attempt's emitted full match when it had one. With `abc = ["a", "b", "c"]` and `bx = ["b", "x"]`, input `a b x` gives the partial `abc` and a full `bx` at offset 2. Tokens a span capture (`[[patterns.capture]]` `separator`/`suffix`) consumed as the first element never start a match.
- **A rejected shorter pattern does not hide a longer one.** When a pattern ends at a token but is rejected (`position`, a constraint, the confidence floor) and a longer pattern continues from the same prefix, matching goes on: with `short = ["a"]` (`position = "start"`) and `long = ["a", "b"]`, input `x a b` gives `long` at offset 2.
- **Full events never overlap.** Tokens inside an emitted full event never start another event, and events come out in order of start offset. A partial event consumes no input, and a rewound attempt reports a partial only when it starts after the previous partial.

### Position constraints

Restrict a pattern to match only at column 0 (line start):

```toml
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"
```

The column checked is the start of the attempt that reached the pattern's last element. A `position`-rejected pattern whose sequence is a prefix of another pattern's lets the longer pattern match (see "Failed attempts and shared prefixes").

### Pattern constraints


The keys of `[[patterns.constraints]]` (generated from the grammar key table):

<!-- generated:keys patterns.constraints -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `type` | string | required | Constraint type; `not` matches when a captured value is not in the list. |
| `depth` | integer | required | Lookback depth: 0 is the captured field, 1 the preceding token, 2 or more a window of that many preceding tokens. |
| `field` | string | - | Captured field to test (used when depth is 0). |
| `values` | array of strings | required | Values the constraint tests against. |
<!-- /generated:keys -->

Constraints filter matches after the structural pattern matches. They use a unified `[[patterns.constraints]]` system with a `depth` parameter that determines what gets checked.

#### Capture value filtering (depth=0)

Reject matches where a captured field value is in a blacklist. Requires a `field` key specifying which capture to check:

```toml
[[patterns]]
type = "method"
sequence = ["$name:IDENTIFIER", "("]

[[patterns.constraints]]
type = "not"
depth = 0
field = "name"
values = ["print", "RegExp", "Future", "Timer"]
```

#### Preceding token check (depth=1)

Reject matches where the immediately preceding non-skip token matches:

```toml
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"

[[patterns.constraints]]
type = "not"
depth = 1
values = ["fun", "="]
```

#### Lookback window check (depth=2..N)

Reject matches where any of the last N non-skip tokens matches. The window size is configurable via the `depth` value:

```toml
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"

[[patterns.constraints]]
type = "not"
depth = 4
values = ["-spec", "-type"]
```

Multiple constraints can be combined on one pattern. They are evaluated in order after the position check, with short-circuit on first rejection.

```toml
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"

[[patterns.constraints]]
type = "not"
depth = 4
values = ["-spec", "-type"]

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

### Optional elements

Mark sequence elements as optional with `?` — a present element adds to the score; an absent one does not prevent a full match, but the event scores below the maximum:

```toml
[[patterns]]
type = "function"
sequence = ["fn", "$name:IDENTIFIER", "(?"]
```

With a declared `fn` keyword, a present `(` matches fully and scores the maximum. When it is absent and a following token triggers the optional skip to the terminal, the full event is emitted with a score below the maximum (the absent optional element), and that token is retried from the root. Minimum evidence for this skip-terminal path requires a matched required element; matching only optional elements is not enough. At EOF with every required element matched, the event is also full with that lower score (`fn add` and `fn add +` give the same full event). A prefix that leaves a required element unmatched can instead produce a partial event.

### Configurable weights

Override evidence weights per language:

```toml
[weights]
keyword = 0.6
identifier = 0.2
symbol = 0.15
relaxed_keyword = 0.1
```

Omitted keys use defaults. Negative values are rejected.

The keys of `[weights]` (generated from the grammar key table):

<!-- generated:keys weights -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `keyword` | number | `0.5` | Weight of a matched keyword. |
| `identifier` | number | `0.2` | Weight of a matched identifier. |
| `symbol` | number | `0.2` | Weight of a matched symbol, operator or custom kind. |
| `relaxed_keyword` | number | `0.1` | Weight of an identifier accepted for a keyword. |
| `min_confidence` | number | derived | Minimum confidence to emit a candidate (0..1); absent means the derived floor (cap 0.3). |
<!-- /generated:keys -->

### Comment syntax

Declare the language's comment prefixes so the tokenizer recognizes comments at runtime. Omit the section for the Preset comment syntax. A present `[comments]` section replaces the defaults (it does not merge per key):

```toml
[comments]
line = ["%"]              # Erlang: % line comments
```

```toml
[comments]
line = ["--"]             # Lua / SQL
block_open = "{-"         # Haskell block comments
block_close = "-}"
```

- `line`: up to 16 prefixes, each 1–8 bytes; a line comment runs to end-of-line.
- `block_open`/`block_close`: 1–8 bytes, must be supplied together (one alone is an error); unclosed block comments extend to EOF.

**Named comment kinds** (`[comments.kinds]`) map a kind name you choose to its line prefixes:

```toml
[comments]
line = ["//", "////"]     # plain comments
[comments.kinds]
doc = ["///"]             # Zig/Rust doc comments
module_doc = ["//!"]
todo = ["// TODO"]
```

- The longest matching prefix across `line`, every kind and `block_open` decides a comment's kind. Above, `////` is plain (longer than `///`), `// TODO` is `todo` (longer than `//`).
- At most 8 kinds; each list follows the `line` rules (16 entries, 1–8 bytes, empty entries skipped). A prefix may appear in one list only and must differ from `block_open` (`[comments] a prefix is listed twice, ...`). A kind name is 1–32 bytes and must not be `extends`, `remove`, `fragments`, a Class name or a `[tokens]` kind name.
- `--tokens` prints a named-kind comment with its kind name. The engine still skips it while matching, unless a pattern names the kind: a bare `doc` element or a `$text:doc` capture (the comment's text, prefix included). Naming a kind makes its tokens visible to every pattern, so a doc line inside a pattern's span can then break the match (the same rule as `string`). A bare word equal to a kind name means the kind, not a keyword.
- To attach a multi-line comment run to the construct below it, use a leading comment table instead (next sections).

The keys of `[comments]` (generated from the grammar key table):

<!-- generated:keys comments -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `line` | array of strings | the `c_family` Preset block | Line comment prefixes; empty entries are skipped. |
| `kinds` | table | - | Named comment kinds: kind name to prefix list; the longest matching prefix across `line` and all kinds decides the kind. |
| `block_open` | string | the `c_family` Preset block | Block comment opener; needs `block_close`. |
| `block_close` | string | the `c_family` Preset block | Block comment closer; needs `block_open`. |
<!-- /generated:keys -->


### Tokens section (`[tokens]`)

Without `[tokens]`, LASP tokenizes with the shipped `c_family` Preset (the built-in C-family profile as data; printed in `docs/grammar-dsl.md`). A grammar may replace that vocabulary with its own kinds, or extend the Preset:

```toml
[tokens]
extends = "c_family"   # optional; omit to replace the Preset wholesale
word = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
number = { match = [{ fragment = "digits" }, { optional = [".", { one_or_more = "0-9" }] }] }
quoted_atom = { match = ["'", { until = { close = "'", escape = "\\" } }] }
arrow = { choice = ["->", "=>"] }
```

Each kind is a part, a sequence (`{ match = [...] }` or a bare list), or a one-key table, with an optional `class = "..."` beside it. Parts: `text` (or a bare string), `one_of`, `zero_or_more`, `one_or_more` (char-set specs: code-point literals and inclusive code-point ranges such as `a-zA-Z0-9_` and `α-ω`; `-` literal at the ends or as `\-`, `\\` a literal backslash, any other `\` use an error), `optional`, `choice`, `until` (`{ close = "...", escape = "\\" }`, escape optional and exactly one code point, which skips the code point after it; unclosed runs to EOF), and `fragment = "name"` resolved against `[tokens.fragments]` after merging. Full rules, limits (255 kinds/fragments/instructions, 64 char sets, depth 32) and class derivation are in `docs/grammar-dsl.md`.

- **Matching is longest-match across kinds**; ties go to the earlier kind in vocabulary order (implicit keyword kind first, then new kinds in written order, then inherited Preset kinds in Preset order). Input no kind claims advances one code point (or one maximal ill-formed subsequence) and yields no token.
- **Classes**: explicit `class`, else a kind named like a class (`string`, `number`, ...) takes it, else a finite-literal kind is a `symbol`, else `identifier`. Bare `"string"` elements and `$x:STRING` captures match string-class tokens (span kinds included).
- **`extends`**: one rule for `[tokens]` and `[brackets]`. With a Preset name, declared kinds are added in written order, a kind naming a Preset kind overrides it in place, and `remove = ["name", ...]` drops inherited kinds; without `extends` the section replaces the Preset and `remove` is an error. `extends`, `remove`, `fragments` are reserved and cannot be kind names. Three errors: `RemoveWithoutExtends` (`[tokens] remove: "<name>" needs extends: without extends the section has no base`), `UnknownRemovedName` (`[tokens] remove: no kind "<name>" to remove`), `DeclaredAndRemoved` (`[tokens] "<name>" is declared and listed in remove`).
- **Fragments** (`[tokens.fragments]`): reusable parts, late-bound after the `extends` merge, so overriding a Preset fragment reaches the inherited kinds that use it. A fragment name must not collide with a kind, class or reserved name; cycles are load errors naming the chain (`a -> b -> a`); patterns cannot name fragments.
- Patterns reference kinds by name: bare `ident`, exact-text `foo:ident`, or typed capture `$field:ident`.
- The `[keywords]` section stays a keyword overlay over identifier-class kinds; a listed word no identifier-class kind can match (e.g. `-module`) forms the implicit keyword kind and tokenizes as one `keyword`.
- Invalid declarations are grammar errors naming the TOML path of the offending part: unknown or ambiguous part keys, empty lists/texts/char sets, bad `until` close/escape, nullable matches, oversized or too-deep matches, unknown presets/kinds/fragments, fragment cycles and name conflicts, duplicate kinds. `InvalidCharSet` keeps its message: `[tokens] invalid char set: ranges must run low-to-high by code point, use \- for a literal '-' and \\ for a literal '\' (other escapes are not allowed)`.
- See `examples/grammars/erlang.toml` (extends), `examples/grammars/erlang_tokens.toml` and `examples/grammars/forth_tokens.toml` (replace).

### Sequence elements

| Element | Matches |
|---------|---------|

| `"fn"` | Exact keyword text (also matches identifiers with reduced confidence) |
| `"("` | A quoted literal that the grammar's own vocabulary tokenizes as exactly one operator, symbol or delimiter token, matched by exact text, any length (so `"->"` and `"→"`), any script |
| `"identifier"` | Any identifier token |
| `"$name:IDENTIFIER"` | Identifier, captured into `name` field |
| `"$name:IDENTIFIER(sep=...)"` | **Removed** — parenthesized capture parameters are rejected (`ParenthesizedCaptureParam`); use `[[patterns.capture]]` tables |
| `"$name:IDENTIFIER(suffix=...)"` | **Removed** — see `[[patterns.capture]]` |
| Same `type` on multiple `[[patterns]]` | Alternatives of one type; full before partial, then confidence → match length → grammar order |


### Capture modifier tables (`[[patterns.capture]]`)


The keys of `[[patterns.capture]]` (generated from the grammar key table):

<!-- generated:keys patterns.capture -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `field` | string | required | Capture field name to attach modifiers to. |
| `separator` | string | - | Separator byte/string for separated captures. |
| `suffix` | string | - | Suffix byte/string for suffix captures. |
<!-- /generated:keys -->

```toml
[[patterns]]
type = "fn"
sequence = ["identifier", "$n:IDENTIFIER"]

[[patterns.capture]]
field = "n"
separator = "."
suffix = "!?"
```

Attaches separator/suffix span behavior to a bare capture (the removed `$field:KIND(sep=...)` form). `field` must name a capture; one table per field; at least one of `separator`/`suffix` (1–8 bytes).
### Reserved field names
A capture name (`$name:KIND`), an integer field name (`[[patterns.count]]` or `[[patterns.extent]]` `field`) or a leading comment field (`[[patterns.leading_comment]]` `field`) must not equal a key LASP writes into an event object itself: `type`, `start`, `end`, `line`, `col`, `confidence`, `partial`, `matched`, `total`, `unclosed`, `pattern`, `block_start`, `alternatives`, `source`, `resembled_kind`, `membership`, `file`, `grammar`, `language`. Such a name would produce a duplicate JSON key, so the grammar fails to load with `error: invalid capture name '<name>': reserved for an event field: <grammar path>` (captures) or `error: invalid field name '<name>': reserved for an event field: <grammar path>` (count, extent and leading comment fields).

### Bracket pairs (`[brackets]`)

The keys of `[brackets]` (generated from the grammar key table):

<!-- generated:keys brackets -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `extends` | string | - | Preset to extend; only `c_family`. |
| `remove` | array of strings | - | Names of base pairs to drop. |
| `<name>` | table | - | A named pair: a table with `open` and `close`. |
<!-- /generated:keys -->

The keys of `[brackets.<name>]` (generated from the grammar key table):

<!-- generated:keys brackets.pair -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `open` | string | required | Opening text, 1 to 8 bytes. |
| `close` | string | required | Closing text, 1 to 8 bytes, differs from `open`. |
<!-- /generated:keys -->

Example (extend the preset and add a pair):
```toml
[brackets]
extends = "c_family"

[brackets.angle]
open = "<"
close = ">"
```

A pair cannot be both declared and listed in `remove` in the same section: that is a load error (`DeclaredAndRemoved`). The tables above are generated from the grammar key schema (`zig build docs` / `zig build docs-check`).

### Count tables (`[[patterns.count]]`)


The keys of `[[patterns.count]]` (generated from the grammar key table):

<!-- generated:keys patterns.count -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `field` | string | required | Count field name. |
| `open` | string | required | Opening delimiter to count. |
| `close` | string | required | Closing delimiter to count. |
| `separator` | string | required | Separator delimiter to count. |
| `nest` | array | `"none"` | Pairs that nest inside the counted pair: "none", "all" or an array of `[brackets]` pair names. |
<!-- /generated:keys -->

```toml
[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
```

Semantics (items): the field is an integer item count. Start: if the match's last token is an `open`, that pair is counted; otherwise the first `open` at or after the match is counted. `newline`, `indent`, and `comment` tokens are trivia (not content). By default only the table's own `open`/`close` are structural; `nest = "all"` or `nest = ["name", ...]` (names from `[brackets]`) makes listed pairs structural inside the region (a nested open/close counts as content, not as an item). A stray closer is ignored; a closer that matches an open pair below the top closes that pair and leaves pairs above it unclosed. An unclosed region counts to EOF and marks the event `unclosed` (see "Unclosed regions" below).

Generic argument lists (`simd<u64, 4>`, `Map<K, V<X, Y>>`): declare the angle brackets as a pair and set `nest = "all"` on the count, so the commas inside `<...>` are not item boundaries. The Preset tokenizes `>>` as two `>` tokens, so nested generics close. `nest = "all"` also hides commas inside `[...]`, `{...}` and nested calls; `nest = ["angle"]` hides only the generic ones. The shipped `blood.toml` and `rattle.toml` use this recipe.

```toml
[brackets]
extends = "c_family"
angle = { open = "<", close = ">" }

[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
nest = "all"
```

A stray `>` (as in `->` or `>=`) has no open `<` and is ignored. Two residuals remain, because a comparison `<` is also an opener: in `fn h(a: u8 = x < 3, b: u8, c: u8)` the `<` never closes, so the commas after it stay hidden until the owner's `)` and `args` is 1; and a comparison `<` earlier in the file can pair with a later `>` inside a count (`max_u64(if a > b { a } else { b }, c)` after `if n < LEN {`), which pops the count's `(` and truncates the count (that event is marked `unclosed`).


### Region extent (`[[patterns.extent]]`)


The keys of `[[patterns.extent]]` (generated from the grammar key table):

<!-- generated:keys patterns.extent -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `field` | string | required | Extent field name (byte range end). |
| `terminator` | string | - | Terminator-mode fixed delimiter. |
| `terminator_capture` | string | - | Terminator-mode delimiter taken from a capture. |
| `at_column` | integer | - | Terminator column constraint (0-based). |
| `open` | string | - | Balanced-mode opening delimiter. |
| `close` | string | - | Balanced-mode closing delimiter. |
| `nest` | array | `"none"` | Balanced mode only: as in `patterns.count`. |
<!-- /generated:keys -->

The keys of `[[patterns.embed]]` (generated from the grammar key table):

<!-- generated:keys patterns.embed -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `label` | string | - | Capture field whose value names the target grammar. |
| `from` | string | `"next_line"` | Where the embedded Interior starts; `next_line` or `end`. |
<!-- /generated:keys -->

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
- **Balanced mode** (`open` + `close`): depth-balanced forward scan to the matching close delimiter; extent = that close token's end. Start: if the match's last token is an `open`, that pair is used; otherwise the first `open` at or after the match. Unclosed, or no `open` at/after the match, ⇒ EOF. `nest` works as in count tables (`"none"` default, `"all"`, or `[brackets]` pair names; balanced mode only). `open == close` ⇒ each occurrence is an anchor (same-text rule); nesting is not used for a same-text pair.
- **Terminator mode** (`terminator`, optional `at_column`): extent = end of the first token byte-equal to `terminator`, restricted to 0-based `at_column` when supplied; none found ⇒ EOF.
- **Captured terminator** (`terminator_capture = "<capture>"`, optional `at_column`): like terminator mode, but the delimiter text is the event's captured value (a heredoc `<<'PY' … PY`). Exclusive with `terminator`; the name must be a capture of the pattern. An absent capture, or one that never occurs, makes the extent unclosed (it reaches EOF).
- **Embed tables** (`[[patterns.embed]]`): `label = "<capture>"` and/or `from = "next_line" | "end"`, on a pattern with an extent. The embedded Interior runs from the match end (`end`) or the next line's start (`next_line`) to the start of the extent's closing delimiter; an unclosed extent has no Interior. `label` must name a capture. An embed table never changes `parse`/`query` output.
- Output: bare JSON integer (never quoted), queryable with numeric conditions (`[body>100]`), `--names-only` prints the first string capture and falls back to this integer only when the event has no string capture.
- **Unclosed regions**: an event whose count or extent region ran to EOF (no close, no `open` after the match, a closer of another pair popped the instance, or no terminator) also carries `"unclosed": true`, printed after the partial keys and before captures. Closed events have no `unclosed` key at all, so the output stays byte-identical for them. The field is queryable (`[unclosed="true"]`), printable (`--field unclosed`, `--format '{unclosed}'`), and never set on `--alternatives` entries. The integer fields of an unclosed event keep their values: a count is the items seen so far, and an extent stays the source length (EOF), so `unclosed` is the only signal that the region did not close. A count that did not close marks the event even when its extent closed; `region_end` still comes from the extent.
- Validation: mode conflict (`terminator` with `open`/`close`: `cannot combine terminator with open/close`; `terminator_capture` with either: `cannot combine terminator_capture with terminator or open/close`) / missing mode / half-balanced / `field` empty or >64 bytes / delimiter empty or >8 bytes / `at_column` without terminator or outside 0–65535 / field collision with captures·counts / >1 table per pattern — each a load-time grammar error.
- No extent table ⇒ byte-identical output.

### Leading comment tables (`[[patterns.leading_comment]]`)


The keys of `[[patterns.leading_comment]]` (generated from the grammar key table):

<!-- generated:keys patterns.leading_comment -->
| Key | Type | Default | Meaning |
|---|---|---|---|
| `kind` | string | required | Comment kind name to attach. |
| `field` | string | required | Output field name for the joined comment text. |
| `join` | string | `"\n"` | Joiner between comment lines. |
<!-- /generated:keys -->

Attaches the run of comments of one named kind that ends on the line directly above a match, as a string field you name:
```toml
[comments]
line = ["//", "////"]
[comments.kinds]
doc = ["///"]

[[patterns]]
type = "pub_function"
sequence = ["pub", "fn", "$name:IDENTIFIER", "("]

[[patterns.leading_comment]]
kind = "doc"        # a key of [comments.kinds]
field = "doc"       # the event field
# join = "\n"       # optional, 1–8 bytes
```
```bash
lasp parse f.zig -g zig.toml --field doc                     # the joined text, one escaped line per event
lasp query 'pub_function[doc~="allocator"]' f.zig -g zig.toml
```
- **Run**: comments of `kind` that each start their line (only whitespace before them) on consecutive lines, the last one on the line above the match's first token. A blank line, a plain comment, a comment of another kind or code ends the run; a trailing comment (`x; /// t`) never joins one. Only line comments form runs.
- **Text**: per line, the kind's longest matching prefix and one following space are removed, and a trailing `\r`; the rest stays verbatim. Lines are joined with `join`. A lone `///` is an empty line.
- **Output**: a string field after the pattern's captures, in table order; absent when there is no run. It is a capture for every consumer: JSON events, `--field`, `--format`, `query` conditions (an event without the field fails `[doc~="x"]` and passes `[doc!="x"]`), partial events and `--alternatives` entries. `--names-only` prints it when the pattern has no capture of its own. The text never influences matching, constraints, confidence or the winner.
- **Validation** (load errors): `kind` and `field` required strings (`kind` 1–32 bytes, `field` 1–64 bytes), `join` 1–8 bytes, at most 4 tables per pattern; a `field` equal to a capture, count, extent or earlier leading comment field, or a reserved name, is rejected; a `kind` not in `[comments.kinds]` is `[[patterns.leading_comment]] kind is not declared in [comments.kinds]`.
- No table ⇒ byte-identical output. The shipped `examples/grammars/zig.toml` attaches `doc` (`///`) to `function`, `pub_function`, `struct`, `enum`, `const` and `var`. Its `const` and `var` events (bare and `pub`, one type each) cover column-0 declarations only: container-level constants, `extern`/`export`/`threadlocal` declarations and the second name of a destructuring get no event. Their `decl_end` is the first `;` token after the name, so a block value that contains a `;` (`const v = blk: { const q = 1; break :blk q; };`) ends at the inner one. `const X = struct`/`enum` stays a `struct`/`enum` event (with `body_end`) that starts at `const` or `pub`.

### Pattern provenance (`--provenance`, `pattern`)

Every event carries the 0-based index of the `[[patterns]]` entry that produced it, in the
grammar file's pattern order. It is a query and line field with no flag (`[pattern=1]`,
`[pattern>0]`, `--field pattern`, `--format '{pattern}'`), and a JSON key only under
`--provenance` (`"pattern": N`, written after `confidence`):

```bash
lasp parse src.js -g js.toml --provenance       # "pattern": 2 on each event
lasp query '*[pattern=1]' src.js -g js.toml     # events produced by the second pattern
```

- `pattern` is a reserved field name: a capture or integer field with that name fails to load.
- A grammar alternative in `--alternatives` carries its own `pattern`; a resemblance
  alternative (from `--resemble`) carries none.
- `--provenance` requires JSON output: combined with `--names-only`, `--field` or
  `--format` it is a usage error.
- One grammar emits one winner per region, so splitting a grammar's patterns over several
  grammars can surface events the merged grammar suppressed. Consumers that aggregate
  grammars must keep per-grammar evidence: the pair (`grammar`, `pattern`) names a pattern.

### Prior (per-pattern confidence multiplier)

An optional `prior` key on a `[[patterns]]` entry multiplies that pattern's evidence confidence: `final = clamp(evidence × prior, 0, 1)`, applied before the confidence floor and before competing-candidate selection. Valid range `(0.0, 2.0]`; `1.0` is an exact no-op. Below 1.0 demotes an interpretation (mild demotion keeps it visible at a lower score; strong demotion can drop it below the confidence floor); above 1.0 boosts toward — never past — the maximum.

```toml
[[patterns]]
type = "call"
sequence = ["$callee:IDENTIFIER", "("]
prior = 0.5
```

Use it to disambiguate identical-sequence interpretations (e.g. a column-0 `function` at `prior = 0.9` vs `call` at `0.5`) without hard blacklists. Out-of-range or non-numeric values are grammar errors.

## Workflow: Analyze an Unfamiliar Codebase

1. Run `.bin/lasp parse <file>` without a grammar to see raw tokens
2. Identify keyword/symbol patterns that mark structural constructs
3. Write a `.toml` grammar with those patterns
4. Run `.bin/lasp parse <file> -g <grammar.toml>` and check the output
5. Iterate: adjust patterns, add captures, tune position/constraint rules

## Output Fields

### Token events (no grammar)

| Field | Type | Description |
|-------|------|-------------|
| `type` | string | Token kind: identifier, keyword, symbol, string, number, operator, newline, indent, comment, delimiter |
| `start` | int | Byte offset of token start |
| `end` | int | Byte offset of token end |
| `line` | int | 1-based line number |
| `col` | int | 0-based byte column from line start |

### Structural events (with grammar)

| Field | Type | Description |
|-------|------|-------------|
| `type` | string | Pattern type name (e.g. "function", "call") |
| `start` | int | Byte offset of match start |
| `end` | int | Byte offset of match end |
| `line` | int | 1-based line number |
| `col` | int | 0-based byte column of the first matched token |
| `confidence` | float | Match confidence 0.0–1.0 |
| `partial` | bool? | `true` only on a proper-prefix event; omitted on full events |
| `matched`, `total` | int? | Matched sequence-element count and pattern sequence length, only on partial events |
| `block_start` | int? | Byte offset of enclosing block open delimiter (only when inside a block) |
| `name`, `callee`, etc. | string? | Captured fields from `$field:IDENTIFIER` patterns |

## Confidence Scoring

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

## Executable Contract (`.feature` scenarios)

CLI behavior is pinned by Gherkin-style scenarios in `tests/features/*.feature`. They run under `zig build test`, parsed in-process by LASP itself with `tests/features/gherkin.toml`, and each `When` step spawns `zig-out/bin/lasp`, from the repository root unless the scenario names a working directory (see "Working directory"). A failed scenario, a load error, or an unknown step fails the test step. Adding a `.feature` file needs no change to `build.zig`.

This section is the authoritative list of the vocabulary. The vocabulary is closed: a line that matches none of the eighteen forms below is a load error. `zig build test` installs a fresh `zig-out/bin/lasp` before the scenarios run.

### Files and layout

- One file per command or surface (`parse.feature`, `query.feature`, `parse-dir.feature`, `calibrate.feature`, `cli-errors.feature`, `help-version.feature`, `line-col.feature`, `grammar-features.feature`, `grammar-errors.feature`, `error-order.feature`, `default-grammar.feature`), never one per bug.
- A file has one `Feature: <name>` line, then one or more `Scenario: <name>` blocks. Names are the rest of the line, trimmed, and may contain any words.
- Indentation does not matter. A line starting with `#` is a comment, and so is a `#` after a step, but not a `#` inside a quoted string or a docstring.
- `Scenario Outline`, `Examples:`, `Background:` and tags are not supported (load error).

### Step forms

Any step keyword (`Given`, `When`, `Then`, `And`) can lead any form. The keyword only affects reporting: `And` takes the keyword of the step before it, so a scenario cannot start with `And`. The examples use the keyword that reads most naturally.

| Form | Example |
|------|---------|
| file exists | `Given a file "tests/fixtures/sample.zig"` |
| inline file | `Given a file "grammar.toml" with:` followed by a docstring |
| grammar exists | `Given the grammar "examples/grammars/zig.toml"` |
| run | `When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml"` |
| run with stdin | `When I run "parse - -g examples/grammars/zig.toml" with stdin:` followed by a docstring |
| exit code | `Then the exit code is 0` |
| stdout, exact (docstring) | `Then stdout is:` followed by a docstring |
| stdout, exact (inline) | `Then stdout is "add\n"` |
| stdout contains | `Then stdout contains "add"` |
| stdout empty | `Then stdout is empty` |
| stderr contains | `Then stderr contains "error: "` |
| stderr empty | `Then stderr is empty` |
| stderr, exact (docstring) | `Then stderr is:` followed by a docstring |
| stderr, exact (inline) | `Then stderr is "error: unrecognized flag\n"` |
| stdout does not contain | `Then stdout does not contain "error:"` |
| stderr does not contain | `Then stderr does not contain "error:"` |
| run with no arguments | `When I run with no arguments` |
| working directory | `Given the working directory "tests/fixtures/cwd/default_single"` |

Semantics:

- The `a file` (without `with:`) and `the grammar` steps only check that the path exists. Steps run in written order, and the first failing step ends the scenario.
- `I run` spawns the binary with empty stdin. `I run with no arguments` spawns it with an empty argument list and empty stdin, and records its result like `I run`. `I run ""` stays a load error (`empty_argv`). The exit code is asserted only when the scenario has an exit-code step. Stdout and stderr are compared as raw bytes: `is` means byte-equal, `contains` means a substring, `does not contain` means the text does not occur (the empty text is a load error, `empty_text`). `stderr is` and `stderr is:` compare the whole stream, like their stdout counterparts.
- Scenarios observe argv, stdin, exit code, stdout and stderr only. The runner creates scratch files for inline files and removes them after the scenario; the binary under test sees them as ordinary files. The repository's tracked files are never created, changed or deleted. Without a working-directory step or an inline file the working directory is the repository root.

### Quoting and escapes

- `<argv>` is split on spaces and tabs with no quoting, then each argument is decoded with the escape table below. An argument cannot hold a space, and the argv cannot be empty (use `I run with no arguments`). A path in a `file` or `grammar` step cannot contain a space (load error `space_in_path`). A selector such as `function[name=\"add\"]` is written with `\"`.
- Escape table, for argv and for inline text (`stdout is`, `stdout contains`, `stdout does not contain`, and the same for `stderr`): `\n` newline, `\t` tab, `\"` double quote, `\\` backslash, `\[` a literal `[`. Any other backslash sequence is a load error (`bad_escape`). A brace has no special meaning and `\{` is a `bad_escape`.
- A docstring opens with a line whose first non-space text is `"""` and closes at the next `"""`. Its content is the lines between the fences. The opening fence's indentation is removed from each line, lines are joined with `\n`, and a final `\n` is added when the closing fence is on its own line. There is no escape processing inside a docstring. An empty docstring (the fences with nothing between them) is zero bytes.
- The exit code is a decimal integer from 0 through 255. A larger number, or a sign such as `-1`, is a load error (`bad_exit_code`).

### Placeholder

`[VERSION]` in inline expected text stands for the version string of the test build (the same value `build.zig` embeds, so `Then stdout is "lasp [VERSION]\n"` holds for released and dev builds alike). It is a redaction marker, not a wildcard: it is replaced by one fixed string before the byte comparison.

- It applies to inline expected text only. Argv, paths and docstrings are taken verbatim, apart from the `[ROOT]` path marker (below).
- Any other uppercase `[NAME]`, `[ROOT]` included, is a load error (`unknown_placeholder`). A bracket group that is not marker-shaped (`[1, 2]`, `[]`, `["a"]`, `[name]`, `[Version]`) stays literal.
- To write the literal text `[VERSION]`, escape the bracket: `\[VERSION]`.

### Working directory

`Given the working directory "<path>"` runs the scenario's `When` steps with that directory as the working directory of the binary. This is how default-grammar search (`.lasp/grammars` in the current directory) is covered by scenarios.

- It must be the first step of its scenario and appear once (`workdir_not_first`).
- `<path>` must be `tests/fixtures/<one or more segments>`: relative, no `.` or `..` segment, no empty segment or trailing `/`, no backslash, no space (`workdir_outside_fixtures`, or `space_in_path` for a space). `tests/fixtures` alone is rejected.
- Before a file runs, the directory must exist and its real path (symlinks resolved) must lie inside the real path of `tests/fixtures`. Otherwise the file reports `workdir_missing` and its scenarios do not run.
- `a file` and `the grammar` paths, and the paths in `I run` arguments, resolve against the working directory. In a scenario with one, write them relative to it.
- The directories are tracked fixtures and are read-only. The runner changes the working directory of the child process only.
- A scenario with a working directory cannot declare inline files (`inline_file_with_workdir`). Inline files can create `.lasp/grammars/...` themselves.
### Inline files, scratch directory and `[ROOT]`
`Given a file "<name>" with:` followed by a docstring declares an inline file. Its content is the decoded docstring (the docstring rules above, no escapes); the runner writes exactly those bytes.
- A scenario that declares inline files runs in a fresh scratch directory: the runner creates it at the first inline file, writes each file at its step (parent directories included, so `.lasp/grammars/x.toml` works), runs every `I run` step with it as the working directory, and removes it after the scenario, whether the scenario passes or fails. It lives in the build cache, outside the tracked tree, and holds only the declared files: no `tests` or `examples` link.
- `<name>` is a relative path inside the scratch directory: not empty, no leading `/`, no empty, `.` or `..` segment, no backslash, no NUL byte, no `[ROOT]` (`inline_file_bad_name`), no space (`space_in_path`). Use bare relative names; the binary prints them as given, so output does not depend on where the scratch directory is.
- Inline file steps come before the scenario's first `I run` step (`inline_file_after_run`). Two inline files of one scenario cannot share a name, and one name cannot be a directory of another (`a` and `a/b`): `inline_file_duplicate`.
- `a file` and `the grammar` steps resolve relative paths against the scratch directory, so they can check an inline file.
- A docstring cannot hold a line of `"""`; content that needs one stays a tracked fixture.
- Creating the scratch directory or writing a file can fail at run time; the scenario then reports `FAIL` with the cause.

`[ROOT]` is a path marker for the repository root (the absolute path of the directory `zig build test` runs in). It names repository files from any scenario, with or without inline files: `-g [ROOT]/examples/grammars/zig.toml`.
- It is recognized only as the first bytes of an `I run` argument or of an `a file` / `the grammar` path, followed by the end of the text or `/`. The rest has no empty, `.` or `..` segment and no backslash. An unescaped `[ROOT]` anywhere else in argv or in such a path, and a rest that breaks these rules, is `root_escape`. The check is lexical and does not resolve symlinks.
- `\[ROOT]` in argv is the literal text `[ROOT]`. `[VERSION]` stays literal in argv.
- `[ROOT]` is never expanded in expected output, docstrings or stdin. In expected text it is `unknown_placeholder`. A scenario whose output would echo a `[ROOT]` path asserts the path-free part with `contains`, or puts the file inline under a bare name.

### Fixture layout

- `tests/fixtures/cwd/<case>/`: one working directory per case, each with its own `.lasp/grammars` (or none) and sample sources.
- `tests/fixtures/grammars_err/`: single invalid grammar files for `-g`.
- `tests/fixtures/grammar_dirs_bad/<case>/`: grammar directories holding one invalid grammar, for `--grammar-dir`.

### Load errors

A load error names the file, the line and the offending text, and the file's scenarios do not run. The kinds:

| Kind | Cause |
|------|-------|
| `unknown_step` | the line matches no step form, or has trailing text after a valid step (the message lists the vocabulary) |
| `unknown_structural` | a structural keyword other than `Feature:` and `Scenario:`, such as `Scenario Outline:` |
| `cross_line` | a step split over two lines |
| `unclosed_docstring` | a `"""` with no closing `"""` |
| `unclosed_quote` | an unclosed `"` in a step or in a `Feature:`/`Scenario:` name |
| `bad_escape` | an escape other than `\n`, `\t`, `\"`, `\\`, `\[` |
| `empty_argv` | `I run ""` (use `I run with no arguments`) |
| `space_in_path` | a space in a `file`, `grammar` or working-directory path |
| `bad_exit_code` | an exit code that is not a number from 0 to 255 |
| `empty_name` | `Feature:` or `Scenario:` with no name |
| `and_first` | a scenario whose first step is `And` |
| `no_scenarios` | a file with no `Scenario:` |
| `missing_feature` | a file with no `Feature:` line |
| `extra_feature` | a second `Feature:` line |
| `step_outside_scenario` | a step before the first `Scenario:` |
| `unknown_placeholder` | an uppercase `[NAME]` other than `[VERSION]` in inline expected text |
| `empty_text` | `stdout does not contain ""` or `stderr does not contain ""` (an empty text is in every stream) |
| `workdir_not_first` | a working-directory step that is not the first step of its scenario, or a second one |
| `workdir_outside_fixtures` | a working-directory path that is not `tests/fixtures/<segments>` |
| `workdir_missing` | a working directory that does not exist, is not a directory, or resolves outside `tests/fixtures` |
| `inline_file_duplicate` | a second inline file with the same name in one scenario, or a name that is a directory of another (`a` and `a/b`) |
| `inline_file_bad_name` | an inline file name that is empty, absolute, has an empty, `.` or `..` segment, a backslash, a NUL byte or `[ROOT]` |
| `inline_file_no_docstring` | `a file "<name>" with:` not followed by a docstring |
| `inline_file_after_run` | an inline file step after the scenario's first `I run` step |
| `inline_file_with_workdir` | an inline file in a scenario with a working directory |
| `root_escape` | `[ROOT]` that is not at the start of an argument or path, or is followed by something other than `/` and closed segments |

### Report

The report goes to stderr. One line per problem, then a summary:

```
FAIL tests/features/query.feature: Scenario "names-only result": line 13: Then (And stdout is:): stdout differs: expected 4 bytes, actual 4 bytes; first diff at offset 2 (expected line 1 col 3, actual line 1 col 3)
LOAD ERROR tests/features/x.feature:4: unknown_step: Then stdout iss "x"
features: <passed> passed, <failed> failed, <load errors> load errors
```

A `FAIL` line names the file, the scenario, the step line, the step's effective keyword and text, and the cause; an exact-stdout mismatch gives both lengths and the first differing byte. A `contains` failure gives the expected text and the actual length. The numbers in the summary line depend on how many scenarios exist.

### Writing and running

- Every bug fix or CLI behavior change adds or updates a scenario in the file for that command. A bug-fix scenario is written first and must fail before the fix.
- Take expected output from the freshly built `zig-out/bin/lasp`, and check it by hand against the fixture.
- Behavior the vocabulary cannot observe stays a Zig test: a closed stdout pipe (EPIPE), a file the binary writes or the contents of a file after the run, and an argument that contains a space. Input files are inline files; an absolute repository path is `[ROOT]`.
- Migration is lazy: when a change touches a scenario that names a single-use fixture, it may move that fixture inline. Do not bulk-migrate scenarios, and keep a fixture that something else still names.
- Run: `zig build test`. The scenarios spawn `zig-out/bin/lasp`, and the test step installs a fresh copy first.
- Run only the scenarios: `zig build features`. It installs a fresh `zig-out/bin/lasp`, runs only the scenario runner, and prints one stderr line per passing Scenario before the summary line. `zig build test` prints the summary line and any `FAIL` or `LOAD ERROR` lines, but no `PASS` lines. The step exits non-zero on a failed Scenario or a load error.

```
PASS tests/features/query.feature: Scenario "names-only result"
FAIL tests/features/query.feature: Scenario "names-only result": line 13: ...
LOAD ERROR tests/features/x.feature:4: unknown_step: Then stdout iss "x"
features: <passed> passed, <failed> failed, <load errors> load errors
```

## Exit Codes

LASP uses two exit codes.

| Code | Meaning |
|------|---------|
| 0 | Success: output written, including a `parse`, `query` or `enclosing` with no matches (empty result), a `lasp check` with no findings, `help`/`--help`/`-h`, `version`/`--version`/`-V`, and a downstream reader closing the pipe early (EPIPE) |
| 1 | Any error: no arguments, unknown command or flag (including any extra argument or flag on `lasp agents`), missing file, grammar or directory, malformed grammar, bad selector, conflicting flags, other stdout write failures. For an error the message is one `error: ...` line on stderr (no arguments prints the help text). A `lasp check` with findings also exits 1, but its `WARNING ...` lines go to stdout and stderr stays empty |

A `parse`, `query` or `enclosing` with no matches exits 0, unlike `grep`. Scripts should test the output (for example `| wc -l`), not the exit code.

## Error Cases

| Condition | Behavior |
|-----------|----------|
| File not found | stderr message, exit 1 |
| Grammar not found | stderr message, exit 1 |
| `lasp check` grammar has undeclared keyword literals | one `WARNING ...` line per distinct word on stdout, empty stderr, exit 1 |
| Invalid TOML | stderr message, exit 1 |
| Missing `[[patterns]]` | stderr message, exit 1 |
| Grammar value of the wrong TOML type, or an integer outside its range (for example `[[patterns]] type = 1`, `sequence = [1]`, `keywords.function = "fn"`, `[blocks] open = 1`). Keys whose error already names them keep it: `position` (`invalid position value, expected 'start'`) and constraint `type`/`field`/`values`/`depth` (`invalid constraint ...`) | `error: invalid value for '<key path>': expected <a string\|an array of strings\|an integer from <lo> to <hi>\|a number\|a boolean\|a table\|an array of tables>: <grammar path>` on stderr, empty stdout, exit 1; never a panic |
| Scalar given for a grammar section (`blocks = 1`, `language = 1`, `comments = 1`, `weights = 1`, ...) or a non-table element in a table array (`patterns = [1]`) | same `invalid value for '<key path>'` error, exit 1 |
| Invalid `position` value | stderr message, exit 1 |
| Constraint `depth` outside 0 to 255 | `invalid constraint depth (expected an integer from 0 to 255)` on stderr, exit 1 |
| Negative weight value | stderr message, exit 1 |
| `[comments] line` not an array of strings | stderr message, exit 1 |
| `[comments]` block delimiter with wrong type | stderr message, exit 1 |
| `[comments]` only one of `block_open`/`block_close` | stderr message, exit 1 |
| `[comments]` prefix or delimiter longer than 8 bytes | stderr message, exit 1 |
| `[comments]` more than 16 line prefixes | stderr message, exit 1 |
| Deprecated `exclude`/`not_preceded_by` field | stderr message, exit 1 |
| `--node` without value | stderr message, exit 1 |
| `query` without selector | stderr message, exit 1 |
| `query` or `enclosing` without a resolvable grammar | `error: <command> command requires --grammar/-g flag` on stderr, exit 1 |
| Malformed query selector | stderr message, exit 1 |
| No args | Usage message on stderr, exit 1 (the help text is the same as `--help`, which exits 0) |
| Downstream reader closes the pipe early (e.g. `\| head`, `\| less` quit) | Broken pipe (EPIPE) is a clean exit: nothing on stderr, exit 0, like `grep`/`jq`. Other stdout write failures (disk full, I/O error) are errors and exit 1 |
| `--names-only` on `parse-dir` | `error: --names-only is not supported on parse-dir` on stderr, exit 1, empty stdout |
| `-g`/`--grammar` on `parse-dir` | `error: -g/--grammar is not supported on parse-dir; use --grammar-dir` on stderr, empty stdout, exit 1 |
| A grammar-only flag when no grammar applies, not even a matching default grammar from `.lasp/grammars` (`parse`: `--field`, `--format`, `--node` without `--tokens`, `--names-only`, `--alternatives`, `--resemble`, `--provenance`; `parse-dir` and directory `query`: `--field`, `--format`, `--node`, `--provenance`, and on `parse-dir` `--alternatives`, `--resemble`) | `error: <flag> has no effect on <command> without a grammar; pass <fix>` on stderr, empty stdout, exit 1; on stdin `<fix>` omits `.lasp/grammars`, which stdin never reads |
| `--alternatives` or `--resemble` with `--names-only`, `--field` or `--format` on `parse` (`--field`/`--format` on `parse-dir`) | `error: <flag> is only valid with JSON output` on stderr, empty stdout, exit 1 |
| `parse-dir` target is missing or not a directory | `directory not found` on stderr, exit 1 |
| `--grammar-dir` is missing or not a directory | `grammar directory not found` on stderr, exit 1 |
| `--grammar-dir` is missing or not a directory, target is a single file | `error: grammar directory not found: <dir>` on stderr, empty stdout, exit 1 |
| `--grammar-dir` holds no `.toml` grammar | `error: no grammars found in <dir>` on stderr, empty stdout, exit 1 |
| `-g`/`--grammar` together with `--grammar-dir` on `parse`, `query` or `enclosing` | `error: -g/--grammar and --grammar-dir are mutually exclusive` on stderr, empty stdout, exit 1 |
| Malformed grammar inside `--grammar-dir` | grammar error message naming the offending `.toml` path, exit 1 |
| `[language] extensions` not an array of non-empty strings | stderr message, exit 1 |
| Capture, count or extent field named like an event key (see Reserved field names) | `error: invalid capture name '<name>': reserved for an event field: <grammar path>` (capture) or `error: invalid field name '<name>': reserved for an event field: <grammar path>` (count, extent) on stderr, empty stdout, exit 1 |
| `--jsonl` combined with `--names-only` | `error: --jsonl and --names-only are mutually exclusive` on stderr, exit 1 (order-independent) |
| `--jsonl` with `version`/`help` output | `error: --jsonl is only supported on parse, parse-dir, and query commands` on stderr, exit 1 (incl. `--jsonl --version` / `--jsonl --help`) |
| Substring operator (`~=`, `^=`, `$=`) with an unquoted value | stderr message, exit 1 |
| `enclosing` `<line>` missing | `error: enclosing command requires a line number` on stderr, exit 1 |
| `enclosing` `<line>` is `0`, negative, non-integer or overflows `u64` | `error: invalid line '<line>', expected a positive integer` on stderr, exit 1 |
| `enclosing` `<line>` past the end of the file | `error: line <line> is past the end of the file (<count> lines)` on stderr, exit 1 (empty source reports 0 lines) |
