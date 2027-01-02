# Architecture Decision Records

Short, tracked records of durable architectural, semantic, and trade-off
decisions for LASP. See [0001-adopt-adrs.md](0001-adopt-adrs.md) for the rules.

- Number files `NNNN-short-slug.md` and keep them concise (~25–60 lines).
- Do not edit accepted decisions in place for behavior changes; supersede with a
  new ADR (`status: superseded by ADR-NNNN`).
- Keep `decided_by` honest (`user`, `agent-proposed, user-accepted`, or `agent`)
  and list executable guards under `enforced_by`.
- Never reference private/untracked spec paths here; cite `docs/` paths,
  `tests/`, `src/`, or `AGENTS.md`.
- Model `// Source:` lines may cite `docs/decisions/NNNN-short-slug.md`.

## Index

| ID | Title | Status | Decided by | Enforced by |
|---|---|---|---|---|
| [ADR-0001](0001-adopt-adrs.md) | Adopt lightweight Architecture Decision Records (ADRs) | accepted | user | none |
| [ADR-0002](0002-repomap-repository-and-language-agnostic.md) | Repomap is repository- and language-agnostic | accepted | user | `tools/repomap_test.py` |
| [ADR-0003](0003-repomap-no-source-annotations.md) | Repomap labels need no annotation of source files | accepted | user | `tools/repomap_test.py` |
| [ADR-0004](0004-repomap-cache-key.md) | Repomap caches LASP output under a content hash of the bytes it reads | accepted | user | `tools/repomap_cache_test.py`, `tools/repomap_test.py` |
| [ADR-0005](0005-repomap-impact-relevance.md) | Repomap impact reports relevance over name-based edges | accepted | user | `tools/repomap_impact_test.py` |
| [ADR-0006](0006-text-is-utf8.md) | Text is UTF-8; ASCII is an explicit downgrade | accepted | user | `src/utf8_test.zig`, `src/output/json_escape_test.zig`, `src/grammar/token_parts_test.zig`, `src/grammar/program_equality_test.zig`, `tests/features/parse.feature` |
| [ADR-0007](0007-weights-and-floor-derive-from-grammar.md) | Confidence weights and the floor derive from the grammar; calibration is offline | accepted | user | `tests/quint/floor.qnt`, `src/parser/floor_replay_test.zig`, `src/grammar/scoring_test.zig`, `tests/features/grammar-features.feature`, `tests/features/parse.feature` |
| [ADR-0008](0008-pairs-are-one-registry.md) | Pairs are one registry; a block is a scope question over a pair | accepted | user | `tests/alloy/pairing.als`, `tests/alloy/balanced.als`, `src/parser/unclosed_test.zig` |
