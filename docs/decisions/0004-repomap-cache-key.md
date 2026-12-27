---
id: ADR-0004
status: accepted
date: 2026-12-27
decided_by: user
enforced_by:
  - tools/repomap_cache_test.py (cache key per component, entry format)
  - tools/repomap_test.py (cold, warm, --no-cache and --jobs 1 give byte-identical output; per-call counts after one edit)
---
# Repomap caches LASP output under a content hash of the bytes it reads
## Context
One `tools/repomap.sh` run makes about 430 `lasp parse` calls and most of its
time goes there. Caching the output of each call lets an unchanged file cost no
call. The cache must never change a report: a hit has to equal a fresh call.
## Decision
The cache key of one call is the sha256 over:
1. the sha256 of the file bytes as the tool read them from the working tree
   (the same buffer it decodes for the scan);
2. the sha256 of the grammar file named by `-g`, or a fixed marker when the
   call has none;
3. the call arguments and whether the call runs in an empty directory;
4. the binary identity: the first line of `lasp --version` and the sha256 of
   the binary file;
5. the cache format version.
The file path is not part of the key, so identical files share an entry. An
entry is stored only when the file, the grammar file and the binary still match
what the key was built from after the call. An empty `--version` line or an
unreadable binary turns the cache off.
## Rejected alternatives
- **Git blob ids (`git ls-files -s`, `git hash-object`) as the file part:** not
  always the bytes LASP reads, because filters and line-ending conversion change
  them; a modified file needs a second code path (hash the working tree anyway);
  and nothing is saved, since the tool reads every file's bytes for the scan.
- **`(mtime, size)` of the file:** wrong after `touch` (a miss for unchanged
  bytes) and after an edit that keeps the size and the timestamp (a stale hit).
## Consequences
- A new option on a call is part of the key without a second edit: the argv and
  the key come from one call description.
- A binary replaced by one with the same size and timestamp during a run is not
  detected; the binary check at store time is best effort.
- A build id in `lasp --version` would make the binary identity cheaper and
  exact; it is a backlog item and needs a change under `src/`.
