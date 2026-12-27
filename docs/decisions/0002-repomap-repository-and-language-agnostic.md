---
id: ADR-0002
status: accepted
date: 2026-12-27
decided_by: user
enforced_by:
  - tools/repomap_test.py (agnostic-code check; scratch-repository integration tests)
---

# Repomap is repository- and language-agnostic

## Context

`tools/repomap.sh` builds a ranked map, search and labels over every git-tracked
file of a repository from LASP events and tokens. The first draft scanned only
`src/**/*.zig` and leaned on Zig-specific tool grammars and test-file lists.

## Decision

1. The tool's code holds no knowledge of a particular repository or language:
   no repository paths, no extension-to-language table, no language names, no
   event-type names, no label vocabulary.
2. Language knowledge comes only from LASP grammars. A file's grammars are
   selected by LASP's own rule (`[language] extensions`); definitions and
   references come from capture-name conventions (`name`, `callee` by default,
   configurable), not from event types. A new language needs a grammar, never a
   change to the tool.
3. Everything specific to one repository (grammar directories, exclusions,
   test-file rules, extra edge grammars, an optional label file) lives in an
   optional `.repomap.toml` at the git top level. Every key has a default, and
   the tool runs with no config at all. This repository's own setup is one such
   file.
4. The file set is `git ls-files`, so untracked build output never enters it.

## Rejected alternatives

- **Hardcode this repository's layout or Zig conventions in the tool:** fastest
  to write, but the tool would not run elsewhere and every new language would
  be a code change.
- **Use `lasp parse-dir` for the walk:** it walks untracked files, takes one
  `--grammar-dir` (a repeat silently keeps the last) and has no `--tokens`; the
  tool selects grammars per file instead (product gaps recorded in
  `AGENT_FEEDBACK.md` and `docs/backlog.md`).
- **A fixed list of definition event types:** language knowledge in code; the
  capture convention works across the shipped grammars.

## Consequences

- The scratch-repository test (another language, only a grammar in
  `.lasp/grammars`, no config) must keep producing definitions, edges and a rank.
- A grammar without a `name` capture yields only file-level items; better
  coverage is a grammar change, not a tool change.
- A capture role declared in the grammar DSL would make rule 2 exact; it is a
  backlog item, not built.
