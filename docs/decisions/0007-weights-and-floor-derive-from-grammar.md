---
id: ADR-0007
status: accepted
date: 2026-12-30
decided_by: user
enforced_by: [tests/quint/floor.qnt, src/parser/floor_replay_test.zig, src/grammar/scoring_test.zig, tests/features/grammar-features.feature, tests/features/parse.feature]
---
# Confidence weights and the floor derive from the grammar; calibration is offline

## Context
`confidence` is the matched evidence of a pattern divided by its maximum, times
`prior`. The class weights and the 0.3 floor that drops weak candidates are
constants in the binary. They ignore the grammar at hand and disagree with the
partial rule: a long pattern can be admissible as a partial yet score below the
floor, so nothing is emitted. An exact-text identifier counts as a literal word
for the partial rule but scores at the identifier weight. The user decided that
weights and the floor are not hardcoded by default.

## Decision
1. **Derive from the grammar.** Default weights and the default floor are
   functions of the loaded grammar, computed once at load. An explicit
   `[weights]` key in the grammar wins over its derived value.
2. **The floor follows the partial rule.** The default floor of a pattern never
   exceeds the confidence of the shortest prefix that pattern's partial rule
   admits, and keeps the existing 0.3 as an upper cap. A grammar key
   `[weights] min_confidence` overrides it.
3. **Weights follow the closed classes of the grammar.** A literal word weighs
   by the number of distinct literals of its class in the grammar; a wildcard
   weighs one bit; an exact-text identifier is a literal word, decided by the
   one predicate the partial rule uses.
4. **Calibration is offline.** Measuring weights against a corpus is a separate
   command whose output is a reviewable `[weights]` snippet for the grammar.
   The parser never reads a corpus.
5. **No parse-time inference.** A score is a function of the matched pattern,
   the grammar and `prior`, never of other tokens in the same input.

## Rejected alternatives
- **Parse-time inference from the input file.** A score would depend on the
  rest of the file: a truncated window would score differently from the same
  text in a file, `parse-dir` events would differ from single-file parses, and
  output would stop being byte-identical with flags off.
- **Element rarity (IDF) weights.** A new pattern would change the score of
  unrelated patterns, and duplicated patterns would distort the counts.
- **A floor equal to the shortest admissible prefix with no cap.** A relaxed
  full match would fall below it and be dropped.
- **A side file read by the engine as the first calibration path.** The
  snippet needs no engine change; a side file is considered only when
  per-pattern weights are needed.

## Consequences
- A clean full match stays at confidence 1.00 under every weight scheme. Only
  partial events, relaxed keywords, absent optionals and `prior` move.
- Specs and tests state rules, not numbers that follow from derived weights or
  the floor; a test that needs a number states its own `[weights]`.
- `confidence` keeps its name until the actionability study is done.
- `--resemble` constants stay documented constants; they score token
  membership, not pattern evidence.
- The floor/partial/selection laws are pinned by the Quint model and replayed
  traces; the derived floor and `min_confidence` override are enforced by
  `scoring.zig`, the loader/grammar_set post-load step, the engine gate, and
  `.feature` scenarios.
