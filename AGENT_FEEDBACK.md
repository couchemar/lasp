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
