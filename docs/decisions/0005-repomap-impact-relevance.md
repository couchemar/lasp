---
id: ADR-0005
status: accepted
date: 2026-12-28
decided_by: user
enforced_by:
  - tools/repomap_impact_test.py (removed names, default input, relevance statement)
---
# Repomap impact reports relevance over name-based edges

## Context
`tools/repomap.sh impact` needs to answer "what may this change affect?" after a code edit.
The repository map's name-based graph is cheap and language-agnostic, but same-named
definitions are conflated and a graph walk cannot prove coverage. A deleted definition can also
disappear from the working tree while callers still refer to its name.

## Decision
`impact` reports relevance, not coverage, over name-based graph edges (same-name conflation is
stated in its output). It takes `git diff` against `HEAD` by default; untracked files are named
but not scanned. It scans the base version of modified and deleted files to catch removed names.
It prints `lasp query` commands that confirm a hit; exhaustive coverage is `lasp query` and
`tools/callers.sh`.

This extends ADR-0002 (language-agnostic, no `.repomap.toml` keys added) and ADR-0004 (base
blobs read via `git cat-file blob` share content-addressed cache entries with identical
working-tree bytes; a file whose working bytes differ from its blob only by checkout filters
does not hit). ADR-0002 defines the file set as `git ls-files`; `impact` also lists untracked
paths with `git ls-files --others --exclude-standard` to name them in output, and they never
enter the file set and are never scanned.

## Rejected alternatives
- **Present names only:** misses callers of a deleted function whose name is no longer in the
  working tree.
- **Scan untracked files by default:** adds a second file-set rule and blurs tracked vs
  untracked scope.
- **Claim coverage:** name matching conflates same-named definitions and cannot prove all
  callers were found.

## Consequences
- The report is a lead generator: dependents and guards require confirmation.
- Default input is safe for pre-commit use (no scan of untracked content).
- Removed-name detection depends on reading base blobs, so git history access is required.
- Common names can create noisy dependents; the report marks over-common names as not walked.
