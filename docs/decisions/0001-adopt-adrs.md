---
id: ADR-0001
status: accepted
date: 2026-12-27
decided_by: user
enforced_by: []
---

# Adopt lightweight Architecture Decision Records (ADRs)

## Context

LASP already captures much of what ADRs and Agent Decision Records (AgDRs) aim
to protect through executable artifacts: Alloy models (`tests/alloy/`), Quint
models (`tests/quint/`), `@alloy_model`/`@quint_model` ownership markers
(`tools/models.sh`), `.feature` scenarios (`tests/features/`), and gate records
(`.gates/`).

What was missing was a single, tracked, citeable home for the *why* behind
durable decisions and rejected alternatives. Design rationale was scattered
across growing prose sections in `docs/architecture-engine.md`,
`docs/grammar-dsl.md`, and `docs/grammar-semantic-model.md`, while many settled
choices lived in private specs that tracked files and model `// Source:` lines
are forbidden from referencing.

Full AgDR workflows (automatic per-session record generation, JSON sidecars,
exact model-version build strings, per-second timestamps) add noise and schema
maintenance disproportionate to this repository.

## Decision

Record durable architectural, semantic, and "why we rejected X" decisions as
short Markdown files under `docs/decisions/NNNN-short-slug.md`, indexed in
`docs/decisions/README.md`.

1. **Minimal frontmatter:** `id`, `status` (`proposed`, `accepted`, or
   `superseded by ADR-NNNN`), `date`, `decided_by` (`user`,
   `agent-proposed, user-accepted`, or `agent`), and `enforced_by` (paths to
   models, tests, scenarios, or scripts that guard the decision, if any).
2. **One AgDR idea kept (`decided_by`):** distinguishes settled user decisions
   (do not reopen without asking) from agent heuristics (safe to revisit).
3. **Same trigger bar as "Model complex logic first":** write an ADR only for
   lasting architectural, semantic, or trade-off decisions — not for routine
   flags, formatting, plumbing, or single-file refactors.
4. **Immutable history:** when a decision changes, add a new ADR and mark the
   old one `superseded by ADR-NNNN`.
5. **Citeable from models:** model `// Source:` lines may cite
   `docs/decisions/NNNN-short-slug.md` (or `ADR-NNNN`), keeping tracked files
   free of private spec paths.
6. **Lazy adoption:** do not bulk-backfill historical decisions; migrate older
   design records only when adding or revisiting related work.
7. **No new CI gate yet:** rely on existing `// Source:` linting and review
   until link or numbering drift proves a dedicated check is needed.

## Rejected alternatives

- **Full AgDR standard (per-session records, JSON sidecars, model-version
  stamps):** creates high-churn documentation and extra format maintenance; git
  history already records commit timing and authorship.
- **Keep rationale only inside `docs/architecture*.md`, `docs/grammar-dsl.md`,
  and private specs:** mixes reference docs with historical rationale, leaves
  model `// Source:` lines without short stable IDs, and keeps key decisions
  out of tracked history.
- **Bulk-backfill every past decision immediately:** high churn for low signal;
  lazy extraction keeps each ADR tied to real work.

## Consequences

- Future agents can check `docs/decisions/README.md` before reopening settled
  choices or mistaking intentional trade-offs for bugs.
- Reference docs (`AGENT_USAGE.md`, `docs/architecture*.md`,
  `docs/grammar-dsl.md`) describe *what* is true today; ADRs explain *why* and
  *what was rejected*.
- Future ADRs may list relevant tests, scenarios, or models under `enforced_by`
  as pointers from the rationale (*why*) to whatever checks it. ADR-0001 itself
  has no automated enforcement.
