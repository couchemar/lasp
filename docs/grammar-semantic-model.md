# Grammar semantic model

## Overview

The grammar DSL redesign has four phases. Phase A (this document) states the semantic model, with no new syntax. Phase B specifies the notation: the syntax of each concept and how it normalizes to the model. Phase C changes the implementation to match the specification. Phase D verifies the result by differential and property tests over the shipped grammars.

This document says what each grammar concept means, which concepts are one concept in two costumes, which genuinely differ, and which rules (numbered invariants) the model must keep. It then lists where `HEAD` breaks those rules and which choices remain open for Phase B.

The model has four layers. They are semantic distinctions, not four TOML sections.

| Layer | Question it answers | Concepts |
|---|---|---|
| Lexical | Where do tokens and opaque spans begin and end? | token kind, class, lexical span, trivia and visibility |
| Structural | Which tokens match each other, and how do they nest? | structural pair, pairing, pair instance |
| Pattern | Which token sequences are recognizable constructs? | pattern, sequence element, capture, constraint |
| Derived | What can be computed from the layers below? | count, extent, nesting, block scope, leading comment, embedded span |

Discovery of regions (`lasp regions`) is a consumer of derived values, not a fifth layer.

How to read it: section 1 (what exists), section 2 (the model), section 3 (invariants), section 4 (where `HEAD` disagrees), section 5 (namespaces), section 6 (mapping onto TOML and unification options), section 7 (decisions), section 8 (constraints), section 9 (representative grammars and the corpus), section 10 (pending work), section 11 (the Phase B list). Evidence runs are in Appendix A.

## Method and evidence

- Facts are read at `HEAD` `bbaf2e0` (`lasp 0.12.0`; written at `93ef476`; re-verified at `bbaf2e0`, after the C7, C8 and C21 fixes landed). The working tree is clean. File:line citations come from `git archive HEAD`, and every run uses one binary built from that archive (`nix develop --command zig build` there; no two-binary comparison). Scratch grammars lived outside the repository.
- Four claims about the code were rechecked at `bbaf2e0`, and corrected, sharpened or confirmed:
  1. The two block trackers do **not** differ in closer rule when there is a single pair: a stray `}` is ignored by both (run A2). They differ in sampling point, in same-text pairs, in what a pair can be, and in implementation (inconsistency C1).
  2. The omission of `nest` in `samePattern` had an observable effect: two grammars that differ only in `nest` gave different `args` values but counted as one equivalence class in `lasp regions`. `bbaf2e0` fixed it (`CountSpec.sameSpec`/`ExtentSpec.sameSpec` over `types.deepEql`), so they are now two classes (run A9).
  3. `merge` in the schema is read by no loader code (a search finds no reader outside `grammar_schema.zig`).
  4. No shipped grammar uses `[brackets]` or `nest`; only `blood.toml` and `rattle.toml` use `[[patterns.count]]`; only `zig.toml`, `blood.toml`, `rattle.toml` and `antt.toml` use balanced extents, and only `zig.toml` and `erlang.toml` use `[blocks]` (section 9).
- Terminology: the code and docs call a matched open/close span a "region" (`Region` in `src/parser/scan_index.zig:48`) and `lasp regions` also reports "regions". This document calls the first a **pair instance** and keeps **region** for discovery output (C20).

## Resolved Decisions

| Decision | Date | Source |
|---|---|---|
| Representative grammars are Python, Erlang, Zig and an embedded-language example. The shipped grammars under `examples/grammars` are the regression corpus. | 2026-12-22 | user |
| Defaults are typed data on Schema_Table rows; a present `[comments]` section replaces whole; precedence is CLI over table or pattern over grammar over Preset. | 2026-12-18 | already implemented (`src/grammar/grammar_schema.zig`, `docs/architecture-engine.md`) |
| Bracket pairs are Preset data with `extends`, `remove` and override by name; `nest` defaults to `"none"`; the count/extent start rule takes the pair the sequence already opened. | 2026-12-18 | already implemented (`src/grammar/brackets.zig`, `docs/grammar-dsl.md`) |
| No backward compatibility: legacy forms are removed, not kept beside the new ones. | standing | `AGENTS.md` |
| The user accepted every recommendation in section 7. Pair instances are described in nested-word terms (a closer without an open of its pair is a pending return, an unclosed instance is a pending call) while LASP's per-pair matching law stays stated explicitly, because it is not the standard single matching relation. Same-text delimiters remain a variant with their own law. A backlog item for a boundary guard that stops pattern attempts at the enclosing pair's closer is recommended but not decided. | 2026-12-22 | user |

## 1. Inventory: what each concept means today

"Authoring meaning" is what the docs promise. "What the code does" is what `HEAD` does.

| Concept (TOML) | Authoring meaning | What the code does | Evidence |
|---|---|---|---|
| `[language] name` | Language association | Opaque string, byte-equal; groups grammars into one candidate in `regions`. A grammar's identity is its file basename. | `loader.zig:134-142` |
| `[language] extensions` | Which files the grammar applies to | Suffix filter in directory modes only. Inert for single-file `parse` and `query`. | `docs/grammar-dsl.md` "Language Section" |
| `[language] role` | Prose detector | Only `"prose"`. Such a grammar never competes as a language. | `loader.zig:158-166`, `regions_cmd.zig:219` |
| `[keywords] <category>` | Words that are keywords | Overlay: an identifier-class token whose text is listed becomes a `keyword` token. The category name is never read. A listed word no identifier kind can match forms an implicit keyword kind. | `docs/grammar-dsl.md` "Classes" |
| `[tokens]` | Token vocabulary | Ordered kinds built from parts and fragments; longest match, ties by vocabulary order; replaces the Preset unless `extends`. | `token_vocab.zig:110,264`, `tokenizer.zig:179` |
| `[comments]` | Comment syntax | Line prefixes, one block open/close pair, named kinds. Recognized before the vocabulary. A present section replaces the Preset's whole. | `tokenizer.zig:64`, `loader.zig:324-369` |
| Strings | (no section) | A `[tokens]` kind with `until`; its class is `string`. Hidden from patterns unless a pattern names the kind. | `engine_containers.zig:160-202` |
| `[brackets]` | Named bracket pairs | A registry read only by `nest`. Nothing else reads `Grammar.brackets`. | `loader.zig:103`, `pattern_parser.zig:126,464`, `brackets.zig:139` |
| `[blocks]` | Block delimiters | One `open`/`close` text pair. The engine pushes on every token whose text equals `open` and pops on `close`; `block_start` is the top at buffering time. | `engine_containers.zig:86-157`, `engine.zig:503-515`, `engine_candidates.zig:651-664` |
| `[blocks] indentation` | Indentation blocks | Accepted as an unknown key; no consumer. | `grammar_schema.zig:215-221`, run A1 |
| `[weights]` | Confidence weights and floor | `keyword`, `identifier`, `symbol`, `relaxed_keyword` weight evidence. `min_confidence` is an optional explicit floor (0..1); absent means the derived per-pattern floor (`min(cap, c_min * prior)`, cap 0.3). | `scoring.zig`, `loader.zig`, `grammar_set.zig` |
| `[[patterns]]` `type`, `sequence`, `position`, `prior` | A recognizable construct | Elements become automaton transitions; `position = "start"` checks column 0 of the attempt origin; `prior` multiplies confidence. | `loader.zig:191-205`, `pattern_parser.zig:284-344`, `compiler.zig:36-52` |
| Sequence elements | A token matcher | Capture, class wildcard, kind name, comment kind name, `Text:KIND`, one-character punctuation and keyword literal, resolved in a fixed code order that consults the vocabulary (section 5). | `pattern_parser.zig:215-282` |
| `[[patterns.capture]]` | Join a captured path | Modifies a `$name:KIND` already in the sequence (`separator`, `suffix`). | `pattern_parser.zig:411-439` |
| `[[patterns.constraints]]` | Reject a match | `depth` is a lookback window of previous token texts (0 = captured value). It is not a nesting depth. | `engine_candidates.zig:422`, `grammar_schema.zig:148` |
| `[[patterns.count]]` | Argument count | Items in the first own pair instance at or after the match (or the one the match just opened), separated by `separator`; own pair as raw text; optional `nest`. | `pattern_parser.zig:441-476`, `engine_candidates.zig:497-562` |
| `[[patterns.extent]]` balanced | End of a body | End offset of the same kind of pair instance; own pair as raw text; optional `nest`. | `pattern_parser.zig:123-132,137-177` |
| `[[patterns.extent]]` terminator | End at a token | Next token with that text (or the captured text), optionally at a column. No pairing. | `scan_index.zig:270` |
| `[[patterns.embed]]` | Mark an embedded language | Label plus `from`; needs an extent; feeds `lasp regions` hints only and never changes parse output. | `pattern_parser.zig:182-204`, `regions_cmd.zig:323-341` |
| `[[patterns.leading_comment]]` | Attach doc comments | A run of same-kind comments ending on the line above the match becomes a string field. | `comment_run_index.zig`, `engine_candidates.zig:568` |
| Preset `c_family` | Default token profile | One embedded file carrying `[comments]`, `[brackets]`, `[tokens]`, read by three separate loaders. | `token_vocab.zig:345,348`, `loader.zig:278-301`, `brackets.zig:42` |

### 1.1 Overlap versus genuine difference

| Compared | What is the same | What genuinely differs | Verdict |
|---|---|---|---|
| Block comment span and string `until` span | Opener, closer, opaque interior, unclosed runs to EOF | Comments carry kind ids and are trivia; strings are vocabulary kinds | Overlap: one concept (lexical span), two declaration sites |
| Lexical span and structural pair | Both have an opener and a closer text | A span's closer is found by escape and longest-match rules and never nests; its interior is opaque. A pair nests, recovers from stray closers, and its interior is structured. | **Genuine difference.** Do not merge: a span and a pair look alike but are different operations. |
| `[brackets]` pair, `[blocks]` pair, count and extent own pair | A pair of texts that match each other | Registered by name versus text only; two trackers | Overlap: one concept (structural pair) with four definitions |
| Count and balanced extent | Same pair instance, same start rule, same trivia rule | The measure: item count (needs a separator) versus end offset | Same pairing, different measure |
| Block scope and balanced extent | Same pairing | Different question: block scope asks which open instance encloses the end of the match (an unfinished instance counts); extent asks which instance starts at or after the match | Same pairing, different query |
| Terminator extent and balanced extent | Both give an end offset | Terminator has no pair, no nesting and no recovery | **Genuine difference** |
| Embed and extent | Embed reads the extent's interior | Embed adds a label and has no parse effect | Embed is derived from extent, not a peer |

## 2. The model

### 2.1 Layer dependencies

```text
bytes ──lexical──► tokens ──structural (pairing)──► pair instances
                     │                                   │
                     └──pattern (automaton)──► matches ──┴──derived──► event fields ──► consumers (query, enclosing, regions)
```

A layer reads only layers to its left. Grammar identity (`name`, `extensions`, `role`, file basename) and the Preset sit beside the layers.

### 2.2 Concept definitions

**Token kind and class (lexical).** A kind is a named recognizer in the grammar's vocabulary (built from parts and fragments) or one of the built-in structural kinds (`newline`, `indent`, `comment`, and the `keyword` overlay). A class is one of seven closed names (`identifier`, `keyword`, `symbol`, `string`, `number`, `operator`, `delimiter`) that patterns and scoring key on. Tokenization is a pure function of the source and the lexical definitions: the longest match wins, ties go to vocabulary order, and every token is stamped with its position once. Relations: patterns refer to kinds by name; pairs match token text.

**Lexical span (lexical).** A token whose end is found by its own rule: closer text, optional escape byte, unclosed runs to end of input. Strings (`until`) and comments (line prefix, block pair) are spans. A span never nests and its interior is opaque to every later layer: no pair opens or closes inside it and no pattern element sees its text. A span's closer is not a structural pair even when the characters look alike. Relations: spans produce tokens that the structural layer treats as ordinary content.

**Trivia and visibility (lexical).** Trivia are tokens that carry no content: newline, indent, comment. Visibility says which tokens patterns see: trivia are skipped, and strings and named comment kinds are visible only when a pattern names them. Today both facts are written in code, not in the grammar (C16).

**Structural pair (structural).** A named pair of token texts, `open` and `close`, with one authoritative definition. Pairs form a registry. The texts must be texts of tokens under the grammar's lexical definitions, because pairing compares token text. A pair belongs to the structural layer even when only a derived value uses it.

**Pairing and pair instance (structural).** Pairing is the one algorithm that, given the token stream, a set of pairs and an owner pair, finds pair instances: an open token, its matching close token or none (unclosed), and the content between them. The law, from `docs/grammar-dsl.md` and `scan_index.zig:197-268`: a closer with no open of its pair on the stack is ignored; a closer closes the nearest open of its pair and leaves opens above it unclosed; an unclosed instance runs to the end of input and is reported as unclosed; trivia is not content. In nested-word terms, a closer with no open of its pair is a pending return and an unclosed instance is a pending call; this explicit per-pair law is the authority, because it is not the standard single matching relation. A **nest set** is the set of other registered pairs that are structural inside an instance of the owner; the owner is never in its own nest set. Relations: count, extent and block scope are questions asked of the result.

**Block (derived, defined over structural).** A block is the question "which open instance of the designated pair encloses the end of this match?", answered as the instance's open offset (`block_start`). The answer includes an instance still open and an open token that is the match's own last token (run A3). The block definition (which pair) is configuration; the value is derived. A block is a scope, not a different kind of pair.

**Pattern (pattern).** An ordered sequence of elements that emits an event of one `type`. Patterns with the same `type` are alternatives of that type. A pattern also carries `position` (a column constraint on where its attempt started) and `prior`. Patterns contain no structural machinery: they do not define pairs and do not match pairs.

**Sequence element (pattern).** One matcher of one token: a literal text, a kind reference, a wildcard over a class, an exact-text-over-kind constraint, or a capture; any of them may be optional. Each element has exactly one category, decided by its form. A literal is its text; it is never a name lookup.

**Capture (pattern).** An element that records the matched token (or, with a capture table, a separator-joined path with trailing characters stripped) into a named event field. Capture names are unique per pattern and share one field namespace with derived fields.

**Constraint (pattern).** A rule that rejects a match by the captured value or by one of the preceding tokens. Position is the same kind of rule applied to the column of the attempt origin. A constraint decides whether a match is emitted; it is part of the pattern, not of the structural layer.

**Count (derived).** The number of separator-delimited items in the first owner-pair instance at or after the match (or the instance the match's last token just opened). A pair with only trivia holds zero items. Nested pairs from the nest set count as content and hide their separators. A count over an unclosed instance counts to end of input and marks the event `unclosed`.

**Extent (derived).** Where a construct ends. Balanced mode: the close of the same pair instance a count would read. Terminator mode: the next token with a given text (or the text a capture took), optionally at a column; no pairing is involved. An extent over an unclosed instance reaches end of input and marks the event `unclosed`.

**Nesting (structural parameter, derived consumer).** A property of the pairing question: which other pairs count as structure inside the owner's instance. It belongs to the pairing's identity, not to the count or extent that asks.

**Leading comment (derived).** The run of same-kind comments on consecutive lines ending on the line above the match, attached as a string field. It is computed from lexical comment kinds and positions, and never changes selection.

**Embedded span (derived).** The full lines inside an extent's interior, with a label taken from a capture. It adds hints for region discovery (boundaries, labels, class hints). It does not tokenize the interior differently and does not change parse output.

**Region (consumer).** In `lasp regions`, a contiguous span of lines with an outcome (`explained`, `ambiguous`, `unknown`, `prose`) computed from the events of all grammars and the embed hints. It reads events and a few grammar facts (association, role, pattern equivalence) and defines no grammar concept.

### 2.3 What authors configure and what stays internal

| Concept | Author configures | Internal |
|---|---|---|
| Token kinds, fragments, classes, keywords | the vocabulary and which Preset it extends | longest-match engine, dispatch tables, kind ids |
| Lexical spans | opener, closer, escape, comment prefixes and kinds | unclosed-to-EOF rule, comment-before-token order |
| Trivia and visibility | nothing today; per-kind data is the decision, its notation is Phase B | the trivia set, skip rule |
| Structural pairs | name, open, close, extends/remove | pairing algorithm, stack, indexes, cache keys |
| Nesting | the nest set of a derived value | recovery law |
| Block scope | which pair is the scope | stack marks, rewind |
| Patterns, elements, captures, constraints, position, prior | all of it | automaton, attempts, rewind, partial rules, scoring formula |
| Count, extent, embed, leading comment | the tables | indexes, start rule, unclosed handling |
| Weights | the five weights | confidence formula |
| Regions | nothing in a grammar except association, role and embed labels | thresholds are CLI parameters |
| Schema rows, `LoadCtx`, error rows | nothing | all of it |

### 2.4 Worked examples (run on the `HEAD` binary)

**Lexical.** The shipped `erlang.toml` extends the Preset, so `<<"a">>` is not one token. `x = <<"a">>.` gives identifier, operator `=`, operator `<`, operator `<`, string, operator `>`, operator `>`, symbol `.` (run A8). A grammar that wants `<<` as one token declares a kind for it. The shipped `python.toml` has no kind for triple quotes: `x = """a\nb"""` is three string tokens (`""`, `"a\nb"`, `""`). A kind `tq = { match = ["\"\"\"", { until = { close = "\"\"\"" } }], class = "string" }` makes it one span (run A10).

**Structural.** With `binary_open = "<<"` and `binary_close = ">>"` declared as token kinds and a `[brackets]` pair `binary`, the count of `d(<<A, B>>, X)` with `nest = "all"` is 2. With the pair declared and no token kinds, the pair never matches and the count is 3, with no diagnostic (run A8, C4).

**Pattern.** `sequence = ["word", "lp"]` with a vocabulary kind `word` matches any word followed by `(`. Rename the kind to `wrd` and the same line loads, and `word` silently becomes a keyword literal that matches the identifier `word` at confidence 0.43 (run A5, C11).

**Derived.** On `/// doc\npub fn f(a: u8) void {\n    if (a) { g(a); }\n}` the shipped `zig.toml` emits `pub_function` with `doc` = `doc` and `body_end` = 53 (the end of the function's own `}`), and a `call` to `g` with `block_start` = 42 (the inner `{`). Removing the count and extent tables from a grammar leaves every event's `type`, `start`, `end` and confidence unchanged (run A11).

## 3. Invariants

"Test" names how the invariant can be falsified. "Status" is the state at `HEAD`; a number is an inconsistency in section 4. A model (Quint or Alloy) is named only where the invariant is complex enough to need one later.

| # | Layer | Invariant | Test | Status |
|---|---|---|---|---|
| I1 | all | Each concept belongs to exactly one layer, and a layer references only layers below it (lexical, structural, pattern, derived). | schema rows tagged with a layer plus a load-time check; `tools/alloy_arch_check.sh` for imports | Partly: count and extent hold their own pair text (C2) |
| I2 | all | Each concept is resolved in exactly one place: pair matching, kind-name resolution, spec equality, trivia, preset reading, named-list merge, punctuation set. Every consumer calls that place. | duplicate-body and near-duplicate reports; a search for a second definition | Violated (C1, C11, C17, C18) |
| I3 | all | The loader produces one typed model. Shorthand and explicit forms normalize to equal models, and later stages read only the model. | property test: `normalize(shorthand) == normalize(explicit)` (Phase D) | n/a (no explicit form yet) |
| I4 | all | Declared semantics equal implemented semantics: a schema row's default, merge rule and doc describe what the loader does. | a replay test over rows against behavior | Violated (C9, C14) |
| I5 | all | No inert configuration: every accepted key changes observable behavior or is rejected at load. | one scenario per row that flips output, or a load error | Violated (C14) |
| I6 | all | An unknown key, an unresolved name or a duplicate definition is a load error that names the path. | grammar-errors scenarios | Partly: unknown keys are accepted (C15) |
| I7 | lexical | Tokenization is a pure function of source and lexical definitions. Patterns, pairs, blocks and derived tables never change tokens. | tokens identical for two grammars differing only above the lexical layer | Holds (`token_vocab.tokenize` takes no pattern input) |
| I8 | lexical | A lexical span's end comes from its own rule; spans do not nest; their interior is opaque to every later layer. | token-stream scenarios for strings and comments | Holds for strings and comments; heredoc interiors are not spans (section 9.4) |
| I9 | lexical | Tokens are ordered, never overlap, and carry position stamped in one place. | existing property tests | Holds |
| I10 | lexical | Matching is deterministic: longest match, ties by vocabulary order. | existing tests | Holds |
| I11 | lexical | Trivia and visibility are properties of a kind decided by one predicate. | a scenario with a grammar kind marked trivia (after per-kind trivia data) | Partly: fixed in code (C16) |
| I12 | structural | A pair has one authoritative definition (name, open, close) in one registry. Every other use refers to it by name. | load-time check that a count, extent or block names a registered pair | Violated (C2, C3, C5) |
| I13 | structural | One pairing algorithm maps (tokens, pair set, owner, nest set) to pair instances. Count, extent and block scope read its result. | code search for a second pairing; models `tests/alloy/balanced.als` and `tests/alloy/pairing.als` | Violated (C1) |
| I14 | structural | The pairing law: a stray closer is ignored; a closer closes the nearest open of its pair and leaves opens above it unclosed; an unclosed instance reaches EOF and is reported; trivia is not content. | model `tests/alloy/pairing.als` plus replay | Holds for the index; block tracker follows a different structure (C1) |
| I15 | structural | The open and close text of a pair are each exactly one token under the grammar's lexical definitions; otherwise load fails. | load-time tokenization of the two texts | Violated (C4) |
| I16 | structural | A nest set contains only registered pairs, never the owner, and no text is shared between pairs of one pairing. | existing `InvalidNestKey` scenarios | Holds for `nest`; the owner itself is unregistered text (C2) |
| I17 | structural | A pair's `open` differs from its `close`; same-text delimiters are a stated variant with its own law, applied by every user of pairs. | scenario per user of pairs; model `tests/alloy/pairing.als` | Violated (C5) |
| I18 | pattern | A literal string in a sequence always means literal token text. Its meaning does not depend on which names the vocabulary holds. | the same sequence loaded under two vocabularies gives the same element | Violated (C11, C12) |
| I19 | pattern | Each element has exactly one category determined by its form alone. | table-driven test of the closed form list | Violated (C11) |
| I20 | pattern | Kind names resolve through one resolver in one order. | search for a second resolver | Violated (C11) |
| I21 | pattern | Element-to-token compatibility is one relation (kind, text, class to full, relaxed or none), applied uniformly, with its tie rule stated. A model (`tests/alloy/automaton.als`) if the tie rule changes. | one relation table | Violated (C13) |
| I22 | pattern | Field names are unique per pattern across captures, count, extent, leading-comment fields and the reserved event keys. | existing duplicate and reserved-name scenarios | Holds |
| I23 | pattern | A pattern holds no structural machinery: no pair text of its own, no pairing, no index. | schema review | Violated (C2) |
| I24 | derived | A derived value is a function of the tokens, the lexical definitions, a pairing result and the match. It adds fields and never changes the match set, confidence or selection. This holds for the pair-health facts (`unclosed` today; `recovered`, `unopened` and `gap` planned): there is no confidence penalty and no numeric pair probability, because matching does not depend on pairing (`tests/alloy/engine_cursor.als` models matching without pairs) and a file-wide balance score is wrong for mixed-language files. One `unclosed` field marks every derived region, counts and extents alike. | differential test with and without the tables | Holds (run A11) |
| I25 | derived | Count and extent over the same pair and nest set read one pairing result. The separator belongs to the count, not to the identity of the pairing. | `ScanStats` counter: one build for a count and an extent on `( )`; model `tests/alloy/pairing.als` | Violated (C6) |
| I26 | derived | One start rule for count and extent: if the match's last token is the owner's open, that instance; else the first owner open at or after the match end. | existing scenarios | Holds |
| I27 | derived | Block scope is the innermost open instance of the designated pair enclosing the end of the match, including the match's own last token. Every pair the grammar can declare as scope gives a scope. | scenarios on a single pair, a same-text pair and a multi-opener pair; model `tests/alloy/pairing.als` | Violated for same-text pairs and for closers shared by several openers (C1, C19) |
| I28 | derived | Over an unclosed instance a derived value reaches EOF and the event is marked `unclosed`. | existing unclosed scenarios | Holds (run A4) |
| I29 | derived | An embedded span never changes parse output. | scenario | Holds |
| I30 | consumer | Consumers (`query`, `enclosing`, `regions`, `calibrate`) never define their own equality, nesting or name resolution; they use the model's. | search for spec comparisons outside the model | Holds after `bbaf2e0` (C7 fixed) |
| I31 | identity | Grammar identity (file basename), language association and extensions are three separate facts. A language may have any number of grammars and a grammar may have none. | `regions` scenarios with shared and absent associations | Holds |
| I32 | identity | Language-specific knowledge is grammar data. The binary hardcodes no language, separator, sigil or character set. | search for literal punctuation sets in Zig | Violated (C17) |
| I33 | names | Each identifier lives in one namespace. A reference's namespace follows from its position or form, and two namespaces that share one slot reject collisions at load. | collision scenarios per slot | Partly (kinds and comment kinds reject; bare-element order does not, C11) |
| I34 | names | Each named collection follows one merge rule family, and the loader implements what the row declares. | row replay test | Violated (C8, C9) |
| I35 | names | A preset is read by one reader and found by name in one table. | search for a second Preset parse | Violated (C18) |

## 4. Current behavior and inconsistencies

Severity: **high** gives a wrong result or a silent trap; **medium** duplicates a definition or accepts a setting with no effect; **low** costs readers time.

| # | Inconsistency | Evidence | Invariant | Severity |
|---|---|---|---|---|
| C1 | Two pair trackers. The engine's `BlockStack` tracks one `[blocks]` text pair incrementally with rewind marks; `scan_index.zig` pairs the `[brackets]` set per spec. They agree on a stray closer for one pair (run A2) and differ elsewhere: a same-text `[blocks]` pair (`open = close = "\|"`) pushes and pops on one token, so no event ever has `block_start` (run A6), while the count index treats the same text as anchors (run A7); block scope is sampled at the end of the match including its own open (run A3), while count and extent start at or after the match. A third algorithm, `buildSameText`, serves count and extent. | `engine_containers.zig:86-157`; `engine.zig:503-515`; `scan_index.zig:142,197`; backlog "Two bracket trackers" | I2, I13, I14, I27 | high |
| C2 | A pair is defined four ways: registry entry (`[brackets]`), `[blocks]` text, count `open`/`close` text, extent `open`/`close` text. `nest` refers to registry names; the owner pair is raw text that need not be registered. | `brackets.zig:150-184`; `pattern_parser.zig:123-126,355-368,441-476` | I1, I12, I16, I23 | medium |
| C3 | `[brackets]` has one consumer, `nest`. A declared pair that no table nests does nothing. | `Grammar.brackets` is read only by `resolveNest` (`loader.zig:103`, `pattern_parser.zig:126,464`, `brackets.zig:139`) | I5, I12 | medium |
| C4 | A pair whose texts are not tokens loads silently and never matches. `d(<<A, B>>, X)` counts 3 with the pair but no token kinds, 2 with both. The same trap exists for count and extent `open`/`close`. | run A8; `docs/grammar-dsl.md` "Erlang binary recipe" | I15 | high |
| C5 | `[brackets]` rejects `open == close` (`brackets.zig:37`); count and extent accept it (`buildSameText`, run A7); `[blocks]` accepts it and reports no scope (run A6). | as cited | I12, I17 | medium |
| C6 | Count and extent over the same pair never share an index: the cache key includes `separator`, which is `null` for a balanced extent. | `scan_index.zig:8-25`, `engine_candidates.zig:510-548` | I25 | medium (cost, not correctness) |
| C7 | Fixed at `bbaf2e0`. `samePattern` compared count `open`/`close`/`separator` and balanced-extent `open`/`close` and omitted `nest`, so two grammars that differ only in `nest` (`args` 3 versus 2 on `fn x(a, [b, c])`) were one equivalence class in `lasp regions`. They now compare through `CountSpec.sameSpec`/`ExtentSpec.sameSpec` (`types.deepEql`, every field) and are two classes (`classes` 2). | `regions_cmd.zig:157-174`; run A9 | I2, I30 | high (fixed) |
| C8 | Four merge behaviors for sections that look alike: `[tokens]` extend (add, override by name, `remove`; without `extends` replace); `[brackets]` extend with a separate implementation, separate error variants and the preset name compared as a literal; `[comments]` replace whole; `[weights]` and `[blocks]` per key. `[brackets] remove = ["square"]` without `extends` fails with `no pair "square" to remove` (`bbaf2e0` fixed the empty name); the `[tokens]` form always named the kind. | `token_vocab.zig:264-290`; `brackets.zig:70-125`; run A5 | I34 | medium |
| C9 | Schema `merge` is declarative: no code reads it. The `brackets` row says `.extend` while its reader replaces unless `extends` is stated. | `grammar_schema.zig:81-85`; no reader of `.merge` outside the schema | I4, I34 | medium |
| C10 | Schema rows bypassed. `brackets.zig` writes `open`, `close`, `extends`, `remove` and `brackets` as literals and imports no `grammar_schema`; rows `brackets` and `brackets.pair` exist and feed only docs and tests. `[tokens]` is hand-written by documented design; `[brackets]` is not listed as an exception. | `brackets.zig:19-37,54-89`; `grammar_schema.zig:102-115` | I2, I4 | medium |
| C11 | Sequence-element resolution depends on the vocabulary. The order is: capture, bare `identifier`/`number`/`string`, vocabulary kind names, comment kind names, `Text:KIND`, single punctuation character, keyword literal. A name is a kind if one exists and a keyword literal if not, so renaming a kind changes the meaning of unchanged patterns (run A5). The bare form scans the vocabulary inline; the `$x:KIND` and `Text:KIND` forms use `vocabKindRef`, which also accepts upper-case `IDENTIFIER`/`NUMBER`/`STRING`. | `pattern_parser.zig:55-82,215-282` | I18, I19, I20, I33 | high |
| C12 | Literal pitfalls: `"->"` loads and never matches (a multi-character literal is a keyword literal and no token has that text); `"$"` cannot be a literal; `"block"` and `"line"` are keyword literals (a pattern `["fn", "block"]` matches `fn block` at confidence 0.60). | `pattern_parser.zig:276-282`; run A4 | I18 | medium |
| C13 | Keyword-versus-identifier relaxation is one-way: a keyword literal accepts an identifier token at reduced weight; an `IDENTIFIER` element never accepts a keyword token. Declaring `record` in `[keywords]` for one pattern removes it from every identifier slot (run A12). | `compiler.zig:36-52` | I21 | high |
| C14 | Inert configuration: `[blocks] indentation` (no schema row; accepted as an unknown key, `grammar_schema.zig:215-221`; no consumer, with it set no event has `block_start`, run A1); `[weights] block` (no schema row; accepted as an unknown key, `grammar_schema.zig:207-213`; absent from `candidateConfidence`, `engine_candidates.zig:706-719`); `block_end` (field `events.zig:55`, serialized `json.zig:204`, reserved name `types.zig:183`; nothing assigns it). | as cited | I4, I5 | medium |
| C15 | Unknown keys are accepted, so `nests = "all"` loads and does nothing (run A5). The rejection seam `LoadCtx.enter` exists and refuses to compile with `.reject`. | `grammar_schema.zig:201` | I6 | medium |
| C16 | Trivia and visibility are code: `isTrivia` is newline, indent, comment; `shouldSkip` hides strings and named comment kinds unless a pattern names them, and caps comment kinds at 8 ids in the mask. `[blocks]` matches text on every token without consulting either. | `tokenizer.zig:34`, `engine_containers.zig:160-202` | I11 | low |
| C17 | The Zig loader keeps the Preset's delimiter, symbol and operator character sets a second time to decide what a one-character literal is. | `pattern_parser.zig:39-51`; `presets/c_family.toml` | I32, I2 | medium |
| C18 | The Preset is parsed by three readers (tokens, comments, brackets). `brackets.zig` imports `token_vocab` only for `preset_text` and compares the preset name `"c_family"` as a literal; tokens use `loadPreset` and `UnknownPreset`. | `token_vocab.zig:345-352`, `loader.zig:278-301`, `brackets.zig:42,79` | I35, I2 | low |
| C19 | A block pair has one opener text, and a closer text may not appear in two pairs. Erlang closes `begin`, `case`, `if`, `fun`, `try` and `receive` with `end`. With `[blocks] begin/end` as in the shipped `erlang.toml`, the `end` of an inner `case` pops the `begin` scope: in `begin f(1), case X of 1 -> g(2) end, h(3) end`, `h(3)` has no `block_start` (run A2, on a grammar with the same `[blocks]` and `case`, `of`, `end`, `begin` as keywords). | `erlang.toml`; `brackets.zig` `validatePairs` | I27 | medium |
| C20 | Terminology: "region" names a balanced span in `scan_index.zig:48` and in the docs, and a discovery outcome in `lasp regions`. | `scan_index.zig:48` | I1 | low |
| C21 | Fixed at `bbaf2e0`. Stale docs at `93ef476`: `docs/architecture.md` and `docs/architecture-engine.md` described a "Structural Index" stage; `docs/zig-conventions.md` repeated "Structural index building is single-pass O(N)"; `docs/grammar-dsl.md` listed `block` and `line` as sequence primitives; `grammar_schema.zig` documented constraint `depth` as "Balanced depth"; `README.md` said the engine "tracks `{}` blocks" and never mentioned `[brackets]` or `nest`. Each was corrected in `bbaf2e0`. | `bbaf2e0` doc and schema edits | I4 | medium (fixed) |
| C22 | A directory-level import cycle: `parser/scan_index.zig` imports `grammar/types.zig` for `BracketPair`, while `grammar/` imports `parser/tokenizer.zig` and `recognizer.zig`. The file graph stays acyclic. | `scan_index.zig:4` | I1 | low |
| C23 | Syntax-level, left to Phase B: singular and plural table names (`count`, `capture`, `extent`, `constraints`), `extent` and `embed` as table arrays limited to one element, and `nest` as a string-or-array value. | `grammar_schema.zig` rows; `TooManyExtentTables` | I3 | low |

The C7, C8 (empty name) and C21 fixes landed in `bbaf2e0`, the HEAD this document cites.

## 5. Namespaces

How a name is resolved is part of the model (I33). "Slot" means a place in the grammar where the name is written.

| Namespace | Declared by | Referenced by | Resolution today | Collisions and rules |
|---|---|---|---|---|
| Token kinds | `[tokens] <name>`, Preset kinds; built-in `identifier`, `number`, `string` (lower case, bare element) and `IDENTIFIER`, `NUMBER`, `STRING` (capture and `Text:KIND`) | sequence elements | Fixed order in `parseSequenceElementK` (section 4, C11); `vocabKindRef` for `$x:KIND` and `Text:KIND` | A kind named like a class takes that class. `extends`, `remove`, `fragments` and class names are reserved (`ReservedKindName`). A bare name with no kind falls through to a keyword literal. |
| Comment kinds | `[comments.kinds] <name>` | the same slot as token kinds (bare element, `$x:KIND`, `Text:KIND`), and `[[patterns.leading_comment]] kind` | `vocabKindRef` consults the vocabulary first, then comment kinds | A comment kind equal to a token kind is `DuplicateKindName`, with a message that still says `[tokens]` (run A5). |
| Classes | closed list of seven | `class =`, derived classes | fixed | Reserved as kind names. |
| Fragments | `[tokens.fragments]` | `{ fragment = ... }` inside kinds and fragments | late-bound after merge | Must not equal a kind, a class or a reserved name (`FragmentNameConflict`). Patterns cannot name fragments. |
| Capture names | `$name:KIND` in a pattern | capture tables (`field`), `terminator_capture`, `embed.label`, constraint `field`, query selectors | per pattern | Shared field namespace with count, extent and leading-comment fields and 20 reserved event keys (`types.zig:170-190`); duplicates are errors. |
| Pair names | `[brackets] <name>` (Preset: `paren`, `square`, `brace`) | `nest` only | by name; no other reader | The keys `extends` and `remove` are skipped as pair names without an error (`brackets.zig:90`). Texts must be distinct across pairs. |
| Pair texts | count and extent `open`/`close`, `[blocks] open`/`close` | n/a (raw text) | compared with token text | A raw text and a registered pair may share text; `resolveNest` rejects only a nested pair that shares a text with the owner. |
| Pattern types | `type` | `--node`, query selectors, `enclosing`, `regions` classes | none; free strings | Same `type` means alternatives of one type; nothing validates a name. |
| Keyword categories | `[keywords] <category>` | nothing | none | The name is never read; only the word list matters. |
| Presets | the embedded file `c_family` | `[tokens] extends`, `[brackets] extends`; absent sections mean "Preset" | `loadPreset` for tokens; a literal comparison for brackets; no `extends` for comments | Only one name exists. Errors differ (`UnknownPreset`, `UnknownBracketsPreset`). |
| Language associations | `[language] name` | candidate grouping in `regions`; embed labels (byte-equal) | opaque string equality | Independent of grammar identity (file basename) and of extensions. This is the one deliberate cross-namespace reference: an embed label (a capture value) is compared with an association. |
| Extensions | `[language] extensions` | directory modes | suffix match on basename | The dot-less form is the broader suffix. |
| Grammar identity | file basename | the `grammar` output field, `--provenance` | n/a | Not settable in the file. |

Cross-namespace collisions that are errors: kind versus comment kind, kind versus class or reserved word, fragment versus kind or class, capture or derived field versus reserved event key or another field. Collisions with no rule: a pair name versus anything, a keyword literal versus a kind name (the kind wins silently, C11), a pattern type versus anything.

## 6. The layers on the current TOML, and options for the shared concept

### 6.1 Mapping, with no new syntax

| Current section or key | Layer | Notes |
|---|---|---|
| `[language]` | identity | |
| `[tokens]`, `[tokens.fragments]` | lexical | kinds and spans (`until`) |
| `[keywords]` | lexical | an overlay on identifier-class kinds |
| `[comments]`, `[comments.kinds]` | lexical | spans plus visibility rules |
| Preset `c_family` | lexical, structural and comment defaults | one file, three layers |
| `[brackets]` | structural | pair registry |
| `[blocks]` | structural definition, derived value | one text pair plus a scope question |
| `[[patterns]]`, `sequence`, `position`, `prior`, `constraints`, `capture` | pattern | |
| `count`, `extent`, `embed`, `leading_comment` | derived | count and extent also hold an own pair that belongs to the structural layer |
| `[weights]` | pattern (scoring) | `block` inert |

A simple grammar states no structural section and does not feel the layers: the Preset supplies the pairs.

### 6.2 What the pair-using concepts share and where they differ

| | Count | Balanced extent | Block scope | Nest membership | Comment span (for contrast) |
|---|---|---|---|---|---|
| Own pair | text, in the table | text, in the table | one text pair | registry name | `block_open`/`block_close` |
| Separator | required | none | none | none | none |
| Nest set | `nest` | `nest` | none (the pair nests with itself by stack) | n/a | none: no nesting |
| Start | last token opens it, else first open at or after the match | same | innermost open at the end of the match | n/a | n/a |
| Tracker | `Scan_Index` (pair-set stack, or `buildSameText`) | same | engine `BlockStack` | `Scan_Index` | tokenizer |
| Stray closer | ignored | ignored | ignored (one pair) | ignored | n/a |
| Same-text allowed | yes (anchors) | yes | accepted, reports nothing | rejected | n/a |
| Unclosed | to EOF and `unclosed` | to EOF and `unclosed` | stays open | to EOF | to EOF |
| Output | integer | integer | `block_start` | none | token |

### 6.3 Candidate unifications (semantic level)

All three keep lexical spans separate from pairs (I8). They differ in how far the shared concept goes.

**A. Shared registry only.** Every pair user (count, extent, block, nest) refers to a registry pair by name. Each keeps its tracker and index. Gain: I12 and I16 hold, with the least code change. Cost: I13 stays violated (two trackers, two closer-rule implementations), C6 remains unless the cache key is fixed separately, and block scope keeps its limits (C1, C19).

**B. One pairing, several questions.** Registry plus one pairing algorithm. A pair instance is the shared object; its identity is (owner pair, nest set). Three questions are asked of it: items between separators (separator is a parameter of the question, not of the identity), end offset, and "innermost open instance enclosing this token". Count, extent and block stay separate authoring concepts because their questions and parameters differ. Gain: I2, I12, I13, I14, I25 and I27 hold; the block tracker and its rewind marks become a lookup in an index that is already built once per spec (at the cost of per-token memory, where `BlockStack` uses attempt-length memory; invariant 1 of `docs/architecture.md` must be re-proved). Cost: the largest engine change; same-text pairs and multi-opener pairs need explicit definitions.

**C. One authored unit with measures.** B, plus one authoring declaration "a measure over a structural unit": the unit is a pair instance or a terminator span, and count, extent and block scope are measures of it. Gain: no duplicated field sets (`CountSpec`, `ExtentMode.balanced`), one equality, one place for `nest`. Cost: terminator extents have no pair, so the unit splits in two kinds; several output fields would come from one declaration, which changes the output contract; most of the benefit over B is a notation question that Phase B can answer with A or B fixed.

**Recommendation: B**, then reconsider C once Phase B has a notation. B satisfies the invariants that failed in the inconsistency table and keeps authoring concepts where the semantics differ, under the rule "do not consolidate operations that merely look similar".

## 7. Decisions

Every question below was answered on 2026-12-22. The choice is recorded as prose; the options that were weighed are gone.

- Pair users share one pairing: a registry of pairs plus one pairing algorithm, with count, extent and block scope asking different questions of the same pair instances (section 6.3, option B). Option C is reconsidered once Phase B has a notation.
- A pair is referenced by name everywhere; inline text is sugar normalized to a registered pair.
- A pair may have a set of opener texts and one closer (Erlang `end`, shell `if`/`fi`).
- Same-text delimiters are a pair variant with its own stated law (anchors alternate by position).
- Pair texts are text plus a load-time check that each text is one token.
- Lexical spans keep two declaration sites for now (`[tokens] until` and `[comments]`); revisit with the trivia question.
- Trivia and visibility become per-kind data with defaults equal to today's behavior.
- `weights.block` and `block_end` are removed; `indentation` is removed now and reintroduced with the answer to indentation-sensitive structure.
- Indentation-sensitive structure starts with an extent rule ("ends at the first line at a column no deeper than the match"); synthesized indent/dedent tokens are revisited when blocks need them.
- Shorthand is a closed finite table of forms, each normalized to one explicit form; meaning is never inferred from the vocabulary's contents.
- One merge-rule family for named collections (`extends`, `remove`, override by name; replace when `extends` is absent) and per-key for records; `[comments]` stays replace-whole; the loader reads the schema `merge`.
- Unknown keys are rejected when the key list is frozen, as part of the Phase C schema work.
- Presets have one registry of named presets with per-layer content and one reader; how many shipped profiles exist is decided with the Preset `number` question.
- Embedded languages stay hints only; opaque interiors are studied separately.
- Dialects are opaque association equality only.
- Patterns never name pairs; an element that matches a whole balanced instance is not added now, but the slot stays in the model.
- A balanced span is called a "pair instance", never "region".

## 8. Constraints on the model

These are constraints Phase B and C must respect, not features.

- **Multiple grammars per language.** Supported and used: `markdown.toml` and `markdown_tasks.toml` share the association `markdown` and both run on `.md` (I31). The model must never assume one grammar per language or one language per grammar.
- **Complementary grammars.** Supported by `regions`: grammars of one association form one candidate, and their evidence is a union, never a sum; two patterns that describe the same construct are one equivalence class. That relies on a single equality (I30); the `nest` omission (C7, fixed at `bbaf2e0`) was a break.
- **Dialects and subsets.** Not modeled beyond association equality. The model forbids nothing: a dialect is a second grammar with the same association. A relation between grammars would be new, and it can be added without touching the four layers.
- **Embedded regions.** Supported as hints (embed label, hinted spans, class hint). Each grammar runs on the whole file with its own tokenizer; the model has no host and guest and no context-dependent tokenization. Constraint: nothing in the model may make a guest depend on a host, because `regions` runs without knowing either.
- **Partially known languages.** Supported: a grammar need not describe the whole language. The model keeps partial events, relaxed matching, `unknown` outcomes and `--resemble` as implicit, evidence-level behavior; they are not grammar-author syntax (see section 8.1).

### 8.1 Implicit over explicit versus literal means literal

`docs/project-overview.md` says LASP must work with incomplete grammars and prefers mechanisms that infer structure, with explicit declarations as hints. The model's rule is that a literal string always means literal text and that meaning must not depend on whether a kind name exists. These conflict only if "implicit" covers two different things:

- **Implicit inference at parse time** (partial events, relaxed keyword matching, resemblance, coverage, Preset defaults). It concerns evidence about the source. It stays implicit.
- **Implicit interpretation of grammar text** (a string that is a kind if a kind of that name exists, a keyword otherwise). It concerns what the author wrote. It becomes explicit.

Proposal: shorthand is a closed table of forms, each defined as sugar for one explicit form, and both normalize to the same typed model (I3). Compactness stays: a plain word is a literal, `$name:KIND` is a capture, and absent sections get Preset defaults. What goes is the lookup that changes a word's meaning. The explicit form exists for cases the shorthand cannot express. Phase B chooses notation.

## 9. Representative grammars and the corpus

For each grammar: needs, whether the current DSL expresses it, and what is awkward. "Run" means the shipped grammar on a small input with the `HEAD` binary.

### 9.1 Python (`examples/grammars/python.toml`)

| Needs | Expressible today? | Awkward |
|---|---|---|
| Lexical: `#` comments, quoted strings | Yes (Preset) | Triple-quoted strings are three string tokens (`""`, `"..."`, `""`); a `tq` kind with `until` fixes it, but the shipped grammar does not have it (run A10). No f-string or prefix handling. |
| Lexical: indent tokens | Partly: an `indent` token with the whitespace run exists; there is no dedent | `[blocks] indentation = true` is accepted and does nothing (C14). Python structure cannot be asked for. |
| Structural: `()[]{}` pairs | Yes (Preset) | The shipped grammar uses none. |
| Pattern: `def`, `class`, `import`, `for`, builtin calls | Yes | 16 near-identical `builtin_call` patterns and 32 identical `terminator = "\n"` extent tables: a derived rule repeated per pattern, with no way to say it once. Every keyword must be in `[keywords]` or the match scores low. |
| Derived: end of a `def` | No | A body ends by indentation. The shipped extent is the first line (`line_end`). Needs an indentation-based extent rule. |
| Derived: argument count | Yes (`count` + `nest = "all"`) | Not used in the shipped grammar. |

Model needs: lexical spans with multi-byte delimiters, an indentation-based extent rule, and a way to state a derived rule once.

### 9.2 Erlang (`erlang.toml`, `erlang_tokens.toml`)

| Needs | Expressible today? | Awkward |
|---|---|---|
| Lexical: atoms, variables, quoted atoms, `%` comments | Yes (`erlang_tokens.toml` declares `variable`, `atom`, `quoted_atom`; `erlang.toml` extends the Preset) | Two shipped grammars give two token languages for one language. |
| Lexical: `-module`, `-spec` attributes as one token | Yes, through the `[keywords]` implicit keyword kind | The trick is undocumented in the model: a keyword overlay forms a new kind. |
| Lexical: `<<`, `>>`, `2.` | `<<`/`>>`: needs two kinds and a pair; `2.` is read as one number under the Preset (a Preset edit) | `x = <<"a">>.` is eight tokens in `erlang.toml` (run A8). |
| Structural: `begin/end`, `case/end`, `fun/end` | Partly | One opener per `[blocks]` pair (C19): `h(3)` loses its scope after an inner `end` (run A2). |
| Pattern: clauses `f(X) -> ...` at column 0, remote calls `m:f(`, attributes | Yes | A function with several clauses is several events (backlog "Multi-clause function detection"). `-record` declared as a keyword removes `record` from identifier slots (C13, run A12). |
| Derived: end of a form at `.` | Yes (`terminator = "."`) | The shipped grammar does not use it; the count of `(`...`)` with binaries needs the binary recipe (C4). |

Model needs: a pair with several openers, pair texts checked against the vocabulary, and a stated keyword-versus-identifier relation (I21).

### 9.3 Zig (`zig.toml`)

| Needs | Expressible today? | Awkward |
|---|---|---|
| Lexical: `//`, `///`, `//!` kinds | Yes (`[comments.kinds]`) | |
| Lexical: multi-character punctuation (`=>`, `..`, `->`) | Yes as kinds | A pattern cannot write `"=>"` (C12); it needs a kind and a bare name. |
| Structural: nested `{}` blocks | Yes | `[blocks]` and the `body_end` extent own two copies of `{`/`}` (C2). |
| Pattern: `fn`, `pub fn`, `Name = struct`, calls | Yes | `pub fn` needs its own pattern; `call` also matches in declarations. |
| Derived: body end, doc comment | Yes (extent, `leading_comment`) | One extent table and one leading-comment table per pattern, repeated four times. |
| Derived: argument count with nested `[N]T` and `fn(...)` types | Needs `count` with `nest` | Not used; `nest` default is `none`. |

Run: `pub_function` gets `doc` and `body_end`, a call inside an inner block gets `block_start` of that inner `{` (section 2.4).

### 9.4 Embedded languages (Markdown fences, HTML script/style, bash heredocs)

How it works today:
- `lasp regions` runs every grammar of the set on the whole file, regardless of extensions. Each grammar tokenizes alone. Evidence per line decides an outcome; grammars with the same association are one candidate; a `role = "prose"` grammar removes its lines from every candidate.
- A host grammar marks an interior with `[[patterns.embed]]` on a pattern that has an extent. The extent's interior lines become a hinted span: they split regions, carry a label, and multiply the score of a candidate whose association equals the label byte for byte.
- Runs: for a Markdown file with a ```` ```python ```` fence, hints give a `python` region on exactly the fence lines (6-10 of 14); with `boundary_hints=0 class_hint=0` the `python` region starts at line 3 and swallows prose (run A13). On `tests/fixtures/regions/sources/heredoc.sh` the output is `bash`, `python`, `bash` regions (run A13).

| Needs | Expressible today? | Awkward |
|---|---|---|
| Lexical boundary of the embedded part | Only as a hint: pattern, capture, `terminator_capture` and `embed` | The host still tokenizes the interior with its own vocabulary (`bash.toml` header: `for x in` inside a Python heredoc is also a bash loop). I8 does not hold for these interiors. |
| Contextual label | Yes (capture) | The bash label is the command word (`python3`), which does not equal the association `python`, so there is no class hint. Labels are raw strings by design. |
| Closing delimiter taken from the text | Yes (`terminator_capture`) | At most 8 bytes per delimiter. |
| Several grammars for one file | Yes | In the Markdown run the host's own lines (1-5 and 11-14) come out `unknown`, so a host that only marks structure does not explain its prose lines. |

### 9.5 The shipped corpus

Which concepts each shipped grammar uses (counts of tables; `E-bal` balanced extents, `E-term` terminator extents). No shipped grammar uses `[brackets]` or `nest`; `blood` and `rattle` use `count` (7 and 5 tables); any redesign must keep these grammars' events unchanged unless a change is declared (Phase D).

| Grammar | `[tokens]` | `[comments]` kinds | `[blocks]` | E-bal | E-term | embed | leading comment | constraints | role |
|---|---|---|---|---|---|---|---|---|---|
| `antt` | extends | no | no | 2 | 0 | 0 | 0 | 0 | no |
| `bash` | yes | no | no | 0 | 34 | 16 | 0 | 0 | no |
| `blood` | extends | yes | no | 14 | 0 | 0 | 15 | 0 | no |
| `c` | no | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `css` | no | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `erlang` | extends | no | yes | 0 | 0 | 0 | 0 | 2 | no |
| `erlang_tokens` | yes | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `forth_tokens` | yes | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `html` | yes | no | no | 0 | 4 | 2 | 0 | 0 | no |
| `java` | no | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `javascript` | no | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `json` | no | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `markdown` | yes | no | no | 0 | 7 | 1 | 0 | 0 | no |
| `markdown_tasks` | yes | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `prose` | yes | no | no | 0 | 1 | 0 | 0 | 0 | prose |
| `python` | no | no | no | 0 | 32 | 0 | 0 | 16 | no |
| `rattle` | extends | yes | no | 12 | 0 | 0 | 9 | 0 | no |
| `typescript` | no | no | no | 0 | 0 | 0 | 0 | 0 | no |
| `zig` | no | yes | yes | 4 | 0 | 0 | 4 | 0 | no |

(`[tokens]` "no" means the Preset applies whole; `erlang` extends it.) The corpus is dominated by terminator extents and keyword-literal patterns. It exercises lexical definitions heavily and structural pairs lightly.

## 10. Where pending work lands

| Item | Layer | What the model says | What Phase B places |
|---|---|---|---|
| Partial control | pattern (match outcome policy) | A partial is a proper-prefix match, an outcome of the pattern layer under an evidence policy (at least two required elements, one literal word). It is not lexical, structural or derived. The CLI layer stays visibility only. | The grammar and pattern keys that set the policy, and their precedence |
| Token records (and the text field, and the `--tokens` flag on directory modes) | lexical output | Tokens are the lexical layer's product; a record's `type` is the kind name from one resolver (`tokenTypeName`). Nothing in token records changes meaning. | Nothing in the grammar DSL; it is output plumbing |
| Preset `number` | lexical data | The Preset is data. A change to `2.` is a Preset edit; each token-less grammar changes with it. | Whether the Preset stays one profile or becomes several named ones (section 7) |
| Keyword versus identifier | pattern (compatibility relation) | I21: one relation with a stated tie rule. `[keywords]` is a lexical overlay, and it must not silently remove a word from identifier slots. | The notation for an element that accepts either, and the default |
| Balanced regions (already implemented in the engine) | structural, derived | The index in `src/parser/scan_index.zig` is the first definition of the pairing law (I14), nest sets (I16), the start rule (I26) and the trivia rule, and `tests/alloy/balanced.als` models it. | Where block scope joins that model |
| Schema defaults (already implemented in the engine) | names, identity | Rows of `src/grammar/grammar_schema.zig` carry typed defaults and merge rules (`docs/architecture-engine.md`). I4 and I34 are what is left: merge declared but unread, and rows bypassed for `[brackets]` (C9, C10). | The merge families and the key list that unknown-key rejection waits for |

## 11. What Phase B must decide
Answered in section 12; the list is kept as the checklist the answers cover.

1. The notation for each explicit form and the shorthand table that normalizes to it.
2. How a pair is written and referenced, including inline text, same-text delimiters and several openers.
3. Whether count, extent and block remain three authored concepts over one pairing, or become one declaration.
4. How trivia and visibility are expressed, if at all.
5. The explicit form of a lexical span and its relation to `[comments]`.
6. The collection and merge shapes for kinds, fragments, pairs, comment kinds and presets, and the single `extends` form.
7. The expression of an element that accepts a keyword or an identifier, and of partial control, with their precedence.
8. How indentation-based structure is stated.
9. The diagnostics for the load-time pair-text check, unknown keys and shorthand ambiguity.
10. The rewrite of Python, Erlang, Zig and the embedded grammars in compact and explicit forms, with the corpus table in section 9.5 as the regression list.

## 12. Decided notation (planned; the binary does not accept it yet)
The notation chosen for the questions of section 11. It lands one implementation step at a time (order: `docs/backlog.md`, "Follow-ups from the grammar syntax redesign"). `docs/grammar-dsl.md` describes only what the binary accepts, so each bullet moves there when its step ships.
- **Sigils.** `$name:kind` captures and `@kind` (or `@kind=text`) kind references; `$$` and `@@` at the start of a string escape a literal that begins with a sigil. One byte decides the class of an element and every literal stays expressible.
- **Pairs.** The section is `[pairs]`. A pair item is an explicit table or one of three shorthands (`[open, close]`, `[[openers], close]`, a bare string for an anchor). Count, extent and block reference a pair with a `pair` key; inline `open`/`close` text is interned to the registered pair when the texts match exactly. A block scope is `[blocks] pair = "name"`. Reasons: [ADR-0008](decisions/0008-pairs-are-one-registry.md).
- **Class names.** A class name (`identifier`, `number`, `string`, `keyword`, `symbol`, `operator`, `delimiter`) always means the class wildcard; today's split by which names resolve to a same-named kind is removed.
- **One literal compatibility relation.** A literal matches a token of the same text: at full quality for keyword, operator, symbol and delimiter tokens, relaxed for identifier tokens, never for string, number, comment or trivia tokens. This deletes the separate character sets for punctuation literals.
- **Optional marker.** A trailing `?` on strings longer than one byte; a one-byte `?` literal stays a literal; a literal ending in `?` uses the explicit form.
- **Tables.** Capture modifiers (`separator`, `suffix`) live in the element table and `[[patterns.capture]]` goes away. `extent` and `embed` are plain tables; table arrays use singular names; constraints become `reject` with `before`, or `field` and `in` (the old `depth` was a lookback, not nesting).
- **Templates.** A derived rule used by many patterns is stated once as a named template and applied with `use`: explicit and opt-in, with no hidden defaults (a shared default block would need an opt-out syntax).
- **One-token check.** It covers pair texts, count `separator` and extent `terminator` (a text that is not one token never matches), for declared and referenced pairs. Preset pairs are checked only when referenced. `nest = "all"` is a snapshot of the usable registered pairs at load, except the owner, so the model equals the explicit array.
- **Indentation.** `dedent = true` on an extent ends it at the end of the last content token before the first line at a column no deeper than the match; trailing blank and comment lines are excluded, which is stable under reformatting. Synthesized indent and dedent tokens are not added.
- **Small rulings.** `[keywords]` category names stay free labels. Removed old forms give the generic unknown-key error, not per-key "removed" messages. A grammar whose bare word was matched as a kind by accident is converted by intent, with the behavior change declared. Literal alternation inside one element is not added (pure sugar, can be added later).
- **Names.** Names are UTF-8 ([ADR-0006](decisions/0006-text-is-utf8.md)): text up to the syntax characters, 1 to 32 bytes for kinds, pairs, templates and comment kinds and 64 for fields; `newline`, `indent` and `comment` are reserved kind names.
- **Embedded and related languages.** Embedded languages are hints only (a label from a capture; the host never parses the interior). Related grammars are association equality only.

## Appendix A. Evidence runs

All runs use the binary built from `git archive HEAD` (`lasp 0.12.0`). Grammar fragments are given in outline; `L parse - -g <file> --jsonl` unless stated. Scratch files are not in the repository.

| Run | Grammar and input | Observed |
|---|---|---|
| A1 | `[blocks] indentation = true`, pattern `fn $n (`; `fn a(x)\n  fn b(y)` | two events, no `block_start` |
| A2 | `[blocks] open="{" close="}"`: `} fn a( ) { fn b(y) { } fn c(z)`; and Erlang-style `[blocks] begin/end`: `begin f(1), case X of 1 -> g(2) end, h(3) end, k(4)` | stray `}` ignored; `b` and `c` get `block_start` 10 (the open of `a`'s scope; `c` after `b`'s `}` is back at 10). In the Erlang input `f` and `g` get `block_start` 0, `h` and `k` get none |
| A3 | `[blocks] {}`, pattern `["fn","$n:IDENTIFIER","{"]`: `fn a { fn b { } }` | `block_start` 5 and 12: the match's own `{` |
| A4 | pattern `["fn","->"]`, `["fn","block"]`, `["fn","{","}"]`; `fn -> x`, `fn block`, `fn {}`; and a count/extent grammar on `fn a(x, y) { z` | `->` never matches; `block` matches at 0.60 (with `block` in `[keywords]`); `{ }` matches; unclosed input gives `"unclosed": true`, `args` 2, `body_end` 15 |
| A5 | kinds `word`/`wrd`; `[brackets] remove=["square"]` and `[tokens] remove=["number"]` without `extends`; a comment kind `doc` plus a token kind `doc`; key `nests = "all"` | `word` kind: both words match at 1.00; `wrd`: only the literal `word(` at 0.43. `no pair "square" to remove` (`no pair "" to remove` at `93ef476`); `no kind "number" to remove`; `[tokens] duplicate kind name`; `nests` loads, exit 0 |
| A6 | `[blocks] open="\|" close="\|"`: `\| fn a(x) \| fn b(y) \|` | no event has `block_start` |
| A7 | count `open="\|" close="\|"` on `a \|x, y, z\|` | `n` = 3 |
| A8 | `d(<<A, B>>, X)`, count `nest="all"`, with and without token kinds for `<<`/`>>`; `x = <<"a">>.` tokens under `erlang.toml` | `args` 2 with kinds, 3 without; eight tokens, `<` and `>` as operators |
| A9 | two grammars differing only in `nest = "all"`, one language, on `fn x(a, [b, c])`; `regions --jsonl --evidence` | `args` 3 and 2; both together give `classes` 2 at `bbaf2e0` (1 at `93ef476`, C7); two identical copies give 1 |
| A10 | `python.toml` and a `tq` kind on `x = """a\nb"""` with `--tokens` | three string tokens; one `tq` token |
| A11 | count and extent tables present or absent on `fn a(x, y) { z }` and `fn b(q) { w }`; `zig.toml` on a three-line source | same `type`, `start`, `end`, confidence; `args` and `body_end` only with the tables; Zig as in section 2.4 |
| A12 | `[keywords] attr=["record"]`; patterns `["-","record","("]` and `["$name:IDENTIFIER","("]`; `-record(r, {a}).`, `record(X) -> X.` | only `record_def`; the function `record(X)` is not reported |
| A13 | `regions` on a Markdown file with a ```` ```python ```` fence over `examples/grammars`, with and without hints; `heredoc.sh` over `tests/fixtures/regions/grammars` | lines 6-10 `python`, lines 1-5 and 11-14 `unknown`; without hints one `python` region from line 3 to 14; `heredoc.sh` gives bash, python, bash. The Markdown input is not in the repository; a 14-line reconstruction with a fence gives `python` on the fence lines with hints and a `python` region that swallows prose without them |
