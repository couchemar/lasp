# LASP Feedback Collection Guide

## Purpose

When using LASP on a project, collect structured feedback so the LASP developers can improve it. This doc describes what to look for and how to record it.

## What to Record

### False positives

A pattern matched something it shouldn't have.

Record: the source file and line, the grammar used, the event JSON that was wrong, what the correct behavior should be.

### False negatives

A structural construct exists in the source but LASP didn't detect it.

Record: the source file and line, the grammar used, what construct was missed, the raw token stream around that location (run without `--grammar`).

### Unexpected token kinds

The tokenizer classified a character sequence as the wrong kind.

Record: the source text, the token kind LASP assigned, the expected token kind.

### Missing features

Something you needed but LASP doesn't support yet.

Record: what you were trying to do, what grammar construct or CLI flag would have helped.

## How to Record

Save feedback to memory so LASP developers can review it later:

```
mcp_memory_create_entities([{
  name: "LASP Feedback: <short description>",
  entityType: "feedback",
  observations: [
    "Type: false-positive|false-negative|wrong-token|missing-feature",
    "File: <path>",
    "Grammar: <grammar path or none>",
    "Details: <what happened vs what should happen>",
    "Date: <current date>"
  ]
}])
```

## Reviewing Accumulated Feedback

Search memory periodically:

```
mcp_memory_search_nodes({ query: "LASP Feedback" })
```

Group related items and report them to the LASP project maintainer.

## Recorded feedback (repomap dogfooding)

### Repeated `--grammar-dir` silently keeps the last
- Type: missing-feature / CLI behavior
- Command: `lasp parse-dir src --grammar-dir examples/grammars --grammar-dir tools/grammars --jsonl`
- Details: the second `--grammar-dir` silently replaces the first (last wins). Expected: a usage error (flag with no effect) or an explicit union of directories.

### Symlinked grammar files skipped with no hint
- Type: missing-feature
- Command: `mkdir -p /tmp/g && ln -s $(pwd)/examples/grammars/zig.toml /tmp/g/zig.toml && lasp parse-dir src -g /tmp/g --jsonl`
- Details: symlinked grammar files are skipped; `parse-dir` then prints neither output nor a hint explaining why nothing matched. Expected: follow symlinks (or emit a hint naming the skipped symlink).

### `parse-dir` has no ignore mechanism and no file-list/--tokens mode
- Type: missing-feature
- Command: `lasp parse-dir <repo-root> --grammar-dir examples/grammars --jsonl`
- Details: walks untracked build directories, has no ignore mechanism (no `.laspignore`; `.gitignore` is not honored), no file-list input, and no `--tokens` mode for directory walks. Expected: honor `.gitignore` (or an ignore file) in directory walks, accept a file list / repeatable grammar dirs, and support `--tokens` for directory mode.

### DSL declares no role for a capture or pattern
- Type: missing-feature
- Command: `lasp parse examples/grammars/zig.toml -g examples/grammars/zig.toml --jsonl` (no role metadata available)
- Details: a capture/pattern cannot declare a semantic role (definition name vs reference/callee vs title); tools must rely on configurable capture-name conventions. Expected: an optional declared role in the DSL (e.g. definition/reference/title) so tools can select definitions without name conventions.

### Gherkin scenario events carry no title capture
- Type: missing-feature
- Command: `lasp parse tests/features/parse-dir.feature -g tests/features/gherkin.toml --jsonl --node scenario`
- Details: `scenario`/`feature` events carry no title/name capture (step events do capture argv/text/path/body/code). Expected: a title/name capture on scenario and feature events so they can be indexed as named definitions.

### No Quint grammar (and Alloy covers only commands)
- Type: missing-feature
- Command: `lasp parse tests/quint/regions.qnt -g examples/grammars/zig.toml --jsonl` (no Quint grammar)
- Details: no grammar parses `.qnt` sources; `tools/grammars/alloy_commands.toml` covers only `run`/`check` commands, not general Alloy definitions. Expected: a Quint grammar (and richer Alloy coverage) so `.qnt`/`.als` definitions are indexable like other languages.
### `lasp --version` carries no build id or grammar-content hash
- Type: missing-feature
- Command: `.bin/lasp --version` and `zig-out/bin/lasp --version` (the prebuilt copy prints `lasp 0.13.0`, a local build `lasp 0.13.0-dev+<sha>`; only the local build text changes with the commit)
- Details: a tool that caches `lasp` output (`tools/repomap.sh`) cannot tell binaries apart from the version text alone, so it hashes the binary file. Expected: a build id (commit or content hash) in the `--version` output, and a way to print a digest of the grammar content a run would use.
## Recorded feedback (bootstrapping grammars for unknown languages, lasp 0.13.0)
Each entry has a longer write-up with a self-contained reproduction in `docs/backlog.md`, section "Findings from bootstrapping grammars for unknown languages".
### `parse-dir` holds all output in memory until the end
- Type: missing-feature (scale)
- Command: `lasp parse-dir <tree of 1,500 generated .zig files, 3 M lines> --grammar-dir <dir with zig.toml> --jsonl > out.jsonl`
- Details: the output file stays 0 bytes during the run and max RSS reaches 4 GB (610 MB of JSONL, 87 s). On real trees 5.6 GB and, for 41k files, a kill at 5.3 GB with nothing written. Expected: stream one file at a time with memory bounded per file.
### Exact-text pattern shadowed by an earlier capture-first pattern
- Type: false-negative
- Command: patterns in order `["$name:IDENTIFIER", ":"]` then `["symbol:IDENTIFIER", "$name:IDENTIFIER"]`; `printf 'symbol un\n' | lasp parse - -g g.toml --jsonl`
- Details: no event and no diagnostic; with the two patterns swapped the `sym` event appears. Expected: both coexist, or a load-time warning.
### `[[patterns.count]]` counts commas inside generics
- Type: false-positive
- Command: `printf 'fn g(a: simd<u64, 4>, b: u8) {}\n' | lasp parse - -g g.toml --jsonl` (count with `separator = ","` over `(`/`)`)
- Details: `"args": 3` for two parameters. `<`/`>` cannot be a bracket pair because they are also comparison operators. Expected: an angle pair active only after an identifier, or a skip list for counts.
### Extent stops at the first clause block
- Type: false-negative (wrong span)
- Command: `printf 'fn f(x) fails { E } {\n  body()\n}\n' | lasp parse - -g g.toml --jsonl` (extent `open = "{"`, `close = "}"`), then `lasp enclosing <file> 2 -g g.toml`
- Details: `body_end` is the end of `{ E }`; `enclosing` on the body line prints nothing. Expected: an extent that steps over clause blocks.
### Grammar boilerplate and a silent optional first element
- Type: missing-feature
- Command: `printf 'pub fn a() {}\nfn b() {}\n' | lasp parse - -g g.toml --jsonl` with `sequence = ["pub?", "fn", "$name:IDENTIFIER", "("]`
- Details: only `a` is found; `fn b()` gives no event and no diagnostic. Without it, each `pub`/`priv`/none variant repeats the same four sub-tables. Expected: a leading optional element that works (or a load error) and a shared table block.
### A literal named like a token class matches the whole class
- Type: wrong-token (pattern semantics)
- Command: `["symbol", "$name:IDENTIFIER"]` with `symbol` in `[keywords]`; `printf 'symbol un\nx : Type\n' | lasp parse - -g g.toml --jsonl`
- Details: the event matches `: Type` (any symbol token) and not `symbol un`; `"symbol:KEYWORD"` fails with `invalid kind name, expected IDENTIFIER, NUMBER, or STRING`. Expected: a quoted-literal escape or a `:KEYWORD` form.
### Non-ASCII bytes vanish from `--tokens`, columns are in bytes
- Type: wrong-token
- Command: `printf 'idb = \xce\xbb x. x\nA \xe2\x86\x92 B\n' | lasp parse - --tokens --token-text --jsonl`
- Details: `λ` and `→` produce no token; `B` is at col 6, the fifth character. Expected: an `unknown` kind for unclaimed bytes (opt-in) and code-point ranges in char-sets.
### List captures keep only the first item
- Type: missing-feature
- Command: `printf 'provide { A, B, C }\n' | lasp parse - -g g.toml --jsonl` (`["provide", "{", "$layer:IDENTIFIER"]`)
- Details: only `"layer": "A"`. Expected: a repeated capture, or a count of items in a terminator-delimited region.
### Repomap ranks import-like events as definitions
- Type: false-positive (tool)
- Command: `./tools/repomap.sh search buffer` on a tree whose grammar emits `use` events with `name`
- Details: `use buffer` ranks first; `namespace std;` events filled a map. Expected: a docs warning about `definition_field`, or a declared capture role.
### Repomap memory on a large tree
- Type: missing-feature (scale, tool)
- Command: `./tools/repomap.sh map` on a repository of about 15k files
- Details: 15-20 GB RSS after 7 minutes; 1.4-2.4 GB for 450-1,150 files. Several copies ran at once after a timed-out shell call. Expected: roughly linear memory, a file cap, a lock file.
### `c_family` mislabels Rust-like `#[attr]` and lifetimes
- Type: wrong-token
- Command: `printf '#[derive(Debug)]\nfn f<'"'"'a>(x: &'"'"'a str) {}\n' | lasp parse - --tokens --token-text --jsonl`
- Details: `#[derive(Debug)]` is a `comment`, `'a>(x: &'` is a `string`, and string parity flips for the rest of the file (27 % of functions hidden in one grammar). Expected: a `rust_family` preset or a note in the docs.
### Invalid UTF-8 inside JSON strings
- Type: wrong-token (output correctness)
- Command: grammar with `one_of` listing U+2124 only and one `data $n:IDENTIFIER` pattern, `printf 'data \xe2\x84\x95\n' | lasp parse - -g g.toml --tokens --token-text --jsonl`
- Details: one token has `"text"` of the two bytes `E2 84` (a three-byte character cut), so Python `json` raises `UnicodeDecodeError`. Expected: `writeJsonString` escapes or replaces invalid UTF-8.
### `--resemble` does not help find unknown constructs
- Type: observation
- Command: `lasp parse f.txt -g g.toml --resemble --jsonl` on a line no pattern matches
- Details: nothing to annotate, and without a grammar the flag is an error. What worked instead: partial events and column-0 token statistics. Expected: none decided; a coverage view of unclaimed token runs is the idea.
### Partials name the next grammar shape but are not grouped
- Type: missing-feature (ergonomics)
- Command: `lasp parse-dir <tree> --grammar-dir <dir> --jsonl | jq -c 'select(.partial) | [.type, .matched, .total]' | sort | uniq -c | sort -rn`
- Details: 10,249 `signature 2/3` partials were one missing shape (`pub name` then binders). Works today through `jq`; a grouped summary would shorten the loop.

## Recorded feedback (repomap impact dogfooding, 2026-12-28)
- **Token query.** `impact` can attribute a hunk line to a definition but cannot show which token/kind triggered the match without re-running `lasp parse --tokens`. A token-level query/filter would make confirmation cheaper.
- **Definition prefix start such as a decorator line.** A definition's attribution start is `line - leading_comment_run`; decorator/attribute lines above a Python definition are not treated as a leading prefix, so a changed decorator line may be attributed to the preceding definition or as file-level depending on layout. A definition prefix/span that includes decorators would make hunk attribution precise.
- **Multi-line block comments as leading runs.** `_event_doc_text` and `attribution_starts` key on comment token start line only; a comment token's end line is not available to the Tool, so a multi-line block comment directly above a definition is not recognized as a leading run (pinned as file-level in impact).
