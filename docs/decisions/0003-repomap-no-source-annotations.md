---
id: ADR-0003
status: accepted
date: 2026-12-27
decided_by: user
enforced_by:
  - tools/repomap_test.py (cluster_labels and labels_file tests)
---

# Repomap labels need no annotation of source files

## Context

`repomap labels`, `search --label` and `map --label` group definitions by area
or topic. The first design took labels from a grammar `[labels]` vocabulary
matched against pattern types, and later considered doc-comment tags such as
`/// @label parser`.

## Decision

Labels never require marking sources, now or later. Every item gets labels
automatically:

1. a directory label `dir:<path>`, truncated to `label_depth` segments;
2. a cluster label `cluster:<terms>`, from deterministic label propagation over
   the reference graph, named by the cluster's top definition-name terms;
3. optionally, the rows of a side file named by `labels_file` in
   `.repomap.toml` (path and name globs). The file is optional configuration,
   never required.

## Rejected alternatives

- **Doc-comment tags (`@label ...`) in sources:** every source file would have
  to be marked, and an unmarked repository would get no labels. The tool must
  work on a repository nobody prepared for it.
- **A `[labels]` grammar key:** a pattern type (`function`, `struct`) is not a
  topic, so a vocabulary of types labels nothing useful; it would also be a
  grammar-DSL change for a report tool, and labels are project knowledge, not
  language knowledge.
- **Per-file top TF-IDF terms as labels:** no rows needed, but one label set per
  file does not group files.

## Consequences

- Cluster names change as the code changes; consumers read them from `labels`
  instead of hard-coding them (the `docs/tools.md` guide says so).
- Embedding clusters (stage 4 vectors) are a possible later label source; see
  `docs/backlog.md`.
