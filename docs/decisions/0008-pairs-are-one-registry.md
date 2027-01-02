---
id: ADR-0008
status: accepted
date: 2026-12-30
decided_by: user
enforced_by: [tests/alloy/pairing.als, tests/alloy/balanced.als, src/parser/unclosed_test.zig]
---
# Pairs are one registry; a block is a scope question over a pair
## Context
One concept, a pair of delimiters that may nest and may stay unclosed, is read
in three places: count tables (items between separators), extents (end offset)
and block scope (the innermost open instance at a token). Two trackers do the
work today: the engine's block stack (one open text, one close text) and the
index pairing in `src/parser/scan_index.zig` (the `[brackets]` set). They agree
on a stray closer for one pair and differ for same-text pairs and for a closer
shared by several openers such as Erlang `end`. See "Pair-health follow-ups
after the single pairing" in `docs/backlog.md`.
## Decision
1. **One registry, one pairing.** Pairs live in one registry of named pairs and
   are referenced by name; inline delimiter text is sugar for an anonymous
   registered pair. One pairing algorithm, a pure function of the token stream,
   is built once per (owner pair, nest set) and read in O(1).
2. **Count, extent and block scope are questions, not kinds of pair.** Each asks
   a different question of the same pair instances. A block is a scope question
   over a pair.
3. **A pair may have several opener texts and one closer.** Same-text
   delimiters are an anchor variant with their own law. Every pair text is
   checked to be one token at load.
4. **A pair is never opened by a pattern element.** Patterns sit above the
   structural layer, and the pair's identity (owner pair plus nest set) is what
   the lazily built index and the linear scan bound rely on. The slot stays
   reserved and rejected.
5. **An ambiguous opener is a property of the pair.** It is handled by a
   boolean `soft` on the pair, not by a count table or a pattern. Whether
   `soft` is per pair or per opener text is open (`docs/backlog.md`,
   "Pair-health follow-ups after the single pairing").
## Rejected alternatives
- A pair opened by a pattern element: inverts the layering and breaks pairing
  identity and the cache key.
- A guard "an opener only after an identifier": the token before a comparison
  `<` is an identifier too (`x < 3` and `Vec<u8>`).
- An adjacency guard: telling `Vec<u8>` from `x < 3` by spacing puts formatting
  knowledge into the engine; language knowledge is grammar input.
- A `skip_inside` key on the count table: duplicates `nest`.
- Declaring `<`/`>` as a block scope: `[blocks]` has no nest sets and count and
  extent do not read it.
- A numeric probability that an opener is a pair, or a confidence penalty for
  pair health: no corpus supports a number, and a penalty makes the match set
  depend on pairing, against the rule that a derived value never changes the
  match set, confidence or selection (`docs/grammar-semantic-model.md`, I24).
- A second marker for unclosed counts next to the extent marker: two markers for
  one fact.
## Consequences
- The registry migration is not done yet. `[brackets]` and `[blocks]` still
  exist as two trackers; the backlog items "Two bracket trackers" and
  "Pair-health follow-ups after the single pairing" stay open until it lands.
- `tests/alloy/pairing.als` is edited first when the single pairing is built;
  `tests/alloy/balanced.als` is retired after the replay moves.
- Pair health is reported as facts (`unclosed` today; `recovered`, `unopened`
  and `gap` planned), never as confidence.
