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
