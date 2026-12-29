# LASP Improvement Roadmap

This is the forward-looking backlog: only open/unspecced work lives here. Completed
work is recorded in `CHANGELOG.md`; implemented grammar/DSL capabilities and their
authoring semantics are documented in `grammar-dsl.md` and `AGENT_USAGE.md`; `README.md` holds only the short overview and must be kept accurate by every change (`AGENTS.md` Conventions).
The polyglot series (through polyglot-example-grammars) is implemented; its open follow-ups are listed below.

**Guiding principle:** LASP is language-agnostic — the binary hardcodes no language,
separator, sigil, or type name. Anything language-specific lives in grammar files and
docs, never in the engine. Every implementation cycle ends by baking the stable binary
(`zig build && cp zig-out/bin/lasp .bin/lasp`).

## Token vocabulary follow-ups (unspecced)

Closed by the token-vocabulary work (see `CHANGELOG.md`): the sigil-prefix and numeric-base recognizers and reusable `[tokens]` presets are all expressible as grammar text now - kinds are part trees (`text`, `one_of`, runs, `optional`, `choice`, `until`, `fragment`), matching is longest-match across kinds, and the `c_family` Preset ships as data with `extends`/`remove`. Remaining follow-ons:

- **Sigil `prefix` capture key** - a `prefix` key on `[[patterns.capture]]`, symmetric to `suffix`, to capture `?MODULE`/`?MACRO` call sites that grammars currently exclude (dogfooding report 2026-10-23).
- **Negated-set or any-byte part** - a part matching any byte except a set (for example `$` followed by a non-ASCII byte); char sets are positive-only today.
- **Parameterized fragments** - fragments taking arguments, if a grammar needs them; references are bare names today.
- **Removing a fragment** - `remove` names kinds only; dropping or shadowing an inherited fragment needs a name-based mechanism.
- **Static lookahead check** - reject at load time a kind whose failing attempt can scan unboundedly (`UnboundedLookahead`); until then the documented worst case is quadratic for a run-then-literal kind shape (the shipped grammars are held linear by a counter test).
- **Preset-from-file and a CLI to print a Preset** - presets beyond the embedded `c_family`, and a command that prints one (the printed text is also in `grammar-dsl.md`).

## Open Issues (not yet specced)

- **Mutant audit leftovers.** These laws have no evident Mutant (no dedicated falsifying check by name or obvious pairing): cli_flags `ForbidsAndConflictsAreReachable`, `RejectedFlagsAreParseOnlyAnnotations`, `HelpNamesEveryAcceptedFlag`, `HelpNamesNoRejectedOrForbiddenFlag`; intervals `RegionEndCheckImpliedByBoundaries`; architecture `PolicyForbidsEvidenceToCli` (only the generic `MutantLayerViolation` stands near it). Deferred: writing Mutants is model-first work with its own Alloy runs.
- **Default gate tier runs about twice its time budget.** The stated budget is 4 minutes (`DEFAULT_TIER_BUDGET_SECONDS` in `tools/caps.inc`, rule in `docs/testing.md` "Verification budget"). A recent `./tools/gates.sh --reports` record lists the default tier at about 450 s, with the test step about 150 s and `alloy_instances` about 260 s across all models. Earlier runs on the same tree took longer: the test step about 380 s and `alloy_instances` about 670 s, the second over the 10-minute single-gate limit. The record reports this under "Over budget" as a finding, never a failure, so it has gone unaddressed. Why it matters: a slow default tier discourages running the gates before every change. Open choices:
  - give `alloy_instances` a per-model form in the default tier (re-check only the models whose `.als` or instances changed, with the full re-check as a report). `tools/alloy_instances.sh --check --changed` is the opt-in form of this choice (a per-model fingerprint under `.gates/models/`, `docs/testing.md` "Model ownership"); it is not the default, and `tools/gates.sh` still runs the full `--check`;
  - move the Alloy instance re-check to the report tier, since the replay in `zig build test` already reads every pinned instance;
  - profile the test step for the slowest property and feature tests (Debug-mode property tests dominate) and lower their case counts or move them behind a flag;
  - raise the budget by a reviewed number, the last resort per `docs/testing.md`.


These surfaced in dogfooding evaluations and remain unaddressed. Problem statements are
self-contained; no spec exists for any of them yet.

### Exit code for a query/parse with no matches
**Type**: CLI behavior question (raised while documenting exit codes).
**Problem**: A `query` or `parse` with no matches exits 0, like any empty success. `grep` exits 1, so scripts cannot use the exit code to detect "no matches" and must test the output. `AGENT_USAGE.md` (Exit Codes) now documents the current behavior.
**Options**: (a) keep 0 and document (current); (b) exit 1 on no matches like `grep`; (c) an opt-in flag such as `--exit-status`/`-e` like `jq`, default unchanged.
**Notes**: Any change is a CLI behavior change, so it needs a failing-first Scenario per the scenario workflow rule. Option (b) would change existing scenarios (every scenario with an empty result and exit code 0); option (c) leaves them untouched.
**Follow-up**: the EPIPE exit-0 row stays a Zig test, because the step vocabulary cannot close a pipe; every other Error Cases row is now pinned in `tests/features/cli-errors.feature`. The vocabulary-limits item lists the EPIPE row.

### Confidence: actionability study (do before any scoring change)
**Type**: investigation (user notes and an external review, 2026-11-27).
**Problem**: Coding agents almost never use `confidence`. On LASP's own sources with
`examples/grammars/zig.toml`, every emitted event scores 1.00 (engine.zig, loader.zig, main.zig
checked 2026-11-27), so on a well-written grammar the score carries no information. Scores below
1.0 come only from relaxed keywords, absent optional elements, or `prior`. The score is the share
of the grammar's evidence weights a match satisfied; it is not a calibrated probability, and the
docs do not say so plainly.
**Sketch**: Look at real agent traces where LASP returned results below 1.0. Did the agent see,
mention, or filter on the score? Did it read the source anyway? Were low scores less accurate?
Run the same task with confidence shown and hidden, and compare tool calls and final correctness.
Corpus measured 2026-11-27: 12,825 events on the example grammars, 2 below 1.0 (both
`module_attr` 0.64 in erlang.toml, a fixed relaxed-keyword effect, identical on every match;
that pattern is gone, so `erlang.toml` now emits 1.00 on `sample.erl`).
Every sub-1.0 value seen is a grammar-quality signal, not a fact about the source, so traces
should use grammars with optionals or undeclared keywords (agent-authored ones), and the counts
should be repeated on consumer projects' `.lasp/grammars`. Only then decide whether
confidence stays central to the output contract or becomes a secondary diagnostic ("cheap
structural discovery with explicit evidence"). Gates the next two items and any scoring work in
"Learned Resemblance / Experience".

### Confidence: signal roadmap (user recommendations, 2026-11-27; triaged)
Proposed: turn the score into a multi-signal plausibility score. Triage of each signal:
- **Score breakdown output** (opt-in, e.g. `--explain` or inside `--alternatives`: `evidence`,
  `prior`, `relaxed`/`absent_optional` counts, `extent_closed`, runner-up margin). Does not change
  `confidence`; byte-identical when off; tells an agent "fix the grammar" vs "inspect the code".
  Do first: it is also the instrument the actionability study needs. Overlaps `lasp explain`.
- **Extent closed vs ran to EOF.** Shipped: an unclosed extent reports `"unclosed": true` (JSON, queryable, `--field`). Folding it into
  the score still waits for the study.
- **Ambiguity margin** (winner minus best competitor). O(1), competitors are already buffered.
  Expose in `--alternatives`/breakdown; a penalty on the winner waits for the study.
- **Token-gap noise**: little value as specified. A match consumes consecutive non-skip tokens
  (absent optionals consume nothing), so `end_index - start_index + 1 - matched` is 0 by
  construction except skip tokens and span captures. Needs a real definition of noise first
  (for example tokens skipped inside a balanced region) or drop it.
- **Boundary/column plausibility**: only as a grammar input (a soft weight next to `position`),
  never an engine default; "line start is more plausible" is a language assumption.
- **Corpus/file frequency**: rejected for the core path. It makes one file's events depend on
  other files, breaking "parse-dir events byte-identical to single-file parse" and the default
  determinism contract. Belongs to the opt-in experience store (Learned Resemblance 3b).
- **Success criterion**: not "scores spread across [0.3, 1.0)". A clean match on correct code
  should stay 1.00. The test is predictive value: on a labeled set (true and false matches,
  truncated fragments, agent-authored grammars), lower scores must mean more errors. Spread
  without that is noise.
- **Grammar diagnostics, separate from event scores** (user notes, 2026-11-28). Whether a pattern
  literal is declared in `[keywords]` is a fact about the grammar, known at load time; today it
  lowers every matching event by the same fixed amount (`pub_function` 0.43 on a Zig grammar without keywords). Report it once
  at load (a warning on stderr, or a `lasp check <grammar>` command), together with the
  undeclared-keyword lint and a missing `[comments]` hint, instead of per-event fields. Whether
  relaxed matches should then keep their lower score is a scoring change and waits for the study.
  **Follow-up from feature-contract** (found while writing `tests/features/gherkin.toml`; none of
  these is implemented, the Gherkin grammar does not rely on them): **H2**, an opt-in strict mode for a
  custom `[tokens]` vocabulary that reports bytes no recognizer claims instead of skipping them
  (`:` vanished until a `punct` kind declared it; the `-` of `-1` is skipped). The
  **undeclared-keyword lint** above, planned together with `lasp check <grammar>`. Open items of
  the contract itself: `Scenario Outline`/`Examples:`, tags and `Background:` are rejected, not
  supported.
- **Feature-contract vocabulary limits** (found while migrating tests in feature-contract; the
  vocabulary is closed, so each needs a spec change to the Gherkin grammar, the runner and
  `AGENT_USAGE.md`). A double quote in argv, an empty argv, exact stderr, `does not contain`, a
  working directory and a version-aware stdout are done. Inline
  files with a per-scenario scratch directory and the `[ROOT]` path marker are done; they supersede the planned `[REPO]` placeholder. `parse-dir: walks
  tree, parses matching files, skips unmatched (P1)` could now become a scenario with inline
  files; it stays Zig until a change touches it (lazy migration). What remains, each with the
  Zig tests in `src/main_test.zig` it would let migrate:
  - A closed stdout pipe (EPIPE): the four `broken pipe: ...` tests.
  - A space inside one argument (argv is split on spaces and tabs with no quoting).
  - The 38 `crash:` rows and the 13-grammar loop (`charset I3: example and valid fixture
    grammars still load`) stay Zig by decision: generated or looped input does not read as
    scenarios.
- **Absent optional elements are allowed by definition.** The grammar says `?`, yet an absent
  optional lowers the score (0.78 for `fn add` with `(?`). Decide in the study whether `?` means
  "valid either way" (no penalty) or "partial code" (penalty); the breakdown should show it either
  way.
- **Field name.** `confidence` suggests a probability. Renaming to e.g. `evidence_score` is cheap
  (pre-release) but breaks every `[confidence>N]` query and consumer script; decide with the study
  result, not before. The docs already state the real meaning.
- **Grammar-configurable drop threshold** (e.g. `[weights] min_confidence`, default 0.3). The 0.3
  cutoff is hardcoded in `bufferCandidate`; making it a grammar input fits the language-agnostic
  rule. Small; changes output only for grammars that set it. Do the undeclared-keyword lint first,
  since that is the usual reason a match falls under 0.3 silently.
- **Polyglot discovery (direction, 2026-12-05; supersedes the bullet below)**: LASP's role shifts from
  "parse a file with a chosen grammar" to "discover which grammars explain which parts of a file".
  Three separate stages, the engine unchanged: (1) grammar execution, every grammar independently,
  events keep grammar identity; (2) region discovery from changes in the distribution of structural
  evidence over sliding windows (smoothing, hysteresis, uncertain transition zones), not from
  picking a winner; (3) interpretation: contextual labels (fence info, `<script type>`, heredoc
  command) are optional priors that can resolve ambiguity, never override absent evidence; outcomes
  are explained / ambiguous (min coverage + margin) / unknown (raw label kept as metadata;
  resemblance is orientation, not structure). Signals: coverage as the union of covered
  non-whitespace bytes (byte ranges, since each grammar tokenizes independently), then structural
  diversity and consistency as later independent signals. Grammar identity is mandatory; an
  optional language association (today `[language] name` doubles as grammar identity, to be
  split) lets complementary grammars aggregate by union into a language hypothesis; unassociated
  grammars stay independent candidates. Prototype first with deliberately ambiguous fixtures
  (JS/TS, C/Java, HTML + JS/JSON/custom `<script>`, Markdown fences, `tools/*.sh` bash + Python
  heredocs) before fixing any JSON schema.
  Principle (after prototype 1): the unit of execution is a grammar, the unit of classification
  is a language, the unit of discovery is a region; never conflate them. Region and classification
  are independent outputs. Absence of events is not evidence of absence: a grammar whose
  tokenization swallowed part of a region is unobservable there, not losing. Context splits into
  boundary hints and classification hints, evaluated separately; a hint never explains a region
  without evidence. Prototype 1 findings (raw coverage fails; anchored coverage + diversity
  reaches 51% per line; grammar-count bias; cross-grammar string swallowing; prose) are in
  `architecture-engine.md` "Region discovery: design record"; prototype 2 settled the evidence model: union-of-bytes
  coverage, diversity over pattern-equivalence classes, measured specificity with shape-category
  fallback, unobservable as a state, separate boundary/class hints, prose outside the competition.
  **Specced as a series (implementation order):** language-association, grammar-set-selection,
  unclosed-extents, pattern-provenance, grammar-token-output, pattern-specificity,
  region-discovery, region-hints, polyglot-example-grammars. pattern-specificity is implemented
  (`lasp calibrate`, `src/evidence/`) and region-discovery is implemented (`lasp regions`,
  `src/regions/`); their open items are: specificity between related languages (JS/TS, C/Java)
  without penalizing shared vocabulary, Python's regression under specificity (generic
  `call`/`assignment` patterns get low weight), and the region model's prose-beside-code,
  bash-command-line and class-free boundary detector limits. region-hints is implemented
  (`[[patterns.embed]]`, `terminator_capture`, boundary and class hints); polyglot-example-grammars
  is implemented (the example grammar set under `examples/grammars/`, the benchmark on it),
  baked. Still open after the series: the items
  just named plus threshold calibration, and these follow-ups:
  - **HTML `type` labels and markup coverage (deferred, spec D8).** The shipped `html.toml` keeps
    `type="..."` values as one quoted string token, so script/style embeds carry no label, and
    `page.html` is 27.5% correct (47.5% unknown). An attempt with literal-punctuation patterns and
    a quote-free `attr` kind made the label unquoted and removed the unknowns, but `page.html`
    correct stayed 27.5%, wrong rose 0 to 20% and purity fell 96.2 to 91.8%, so it was reverted.
    Root cause: the HTML patterns' Effective_Weights are below `tau_d`, so diversity `k = 0` and
    `score = coverage × 0`. Needs a scoring change (or keeping the host grammar out of embedded
    interiors) before the unquoted label can ship.
  - **Heredoc lines classify as `prose` with the shipped grammars.** `lasp regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir examples/grammars` gives prose for lines 8-15 (the Python heredoc) and 16-22, although the region-aggregated python candidate reaches coverage 1.0 / score 2.32 and the shipped bash heredoc embed labels the span `python3` (the raw command word, so the `class_hint` equality with language `python` never fires). Per-line Python evidence is thin (short lines, few pattern hits), so the prose role wins per line. With the fixture grammars (`tests/fixtures/regions/grammars`, no prose grammar) the same file is bash/python/bash. README half closed (README item closed): the README example now names the fixture grammars and says the shipped set gives mostly `prose` (the example output was re-run and matches). Root cause: prose wins per line inside the heredoc with `examples/grammars`. The shipped-grammar behavior stays open as a grammar/scoring item. Fix candidates: label normalization (`python3` to `python`), keeping the prose role out of labeled embeds, or stronger shipped python/bash per-line evidence; measure on the region bench, not by the README example.
  - **Sequences cannot stop at a line end (DSL gap).** Newline tokens are invisible to pattern
    matching, so `$cmd:word word` matches across lines and a bash "command word plus argument"
    pattern swallows the next line's first word. Bash command lines therefore need punctuation
    arguments (`$`, `-x`, `--`), and the prose detector needs six words in a row. A grammar-level
    way to anchor a sequence to one line (a `newline` element or a same-line flag) would lift both.
Order: the breakdown
output, then the study with breakdown data, then any change to the `confidence` value.

### Confidence: score semantics and noise input (deferred)
**Problem**: `confidence` is additive evidence normalized by the pattern's maximum score, then
multiplied by `prior` and clamped; thresholds such as 0.8 are heuristics, not calibrated across
grammars. `computeConfidence` accepts a noise input the engine never supplies. Scoring is local to
the pattern's tokens: no block or parent context, no neighboring tokens, no repository frequency.
**Sketch**: First fix the docs (cheap, independent of the study). `README.md`,
`AGENT_USAGE.md` and `templates/AGENTS.lasp-consumer.md` call the score "how certain the parser
is", "statistically likely", and advise LLM escalation below 0.8; none says it is a weighted
evidence ratio (matched weights / pattern max, × `prior`) or uncalibrated. Their band tables are
also wrong: one relaxed keyword gives 0.43-0.64 in practice (measured before the 2026-12 `erlang.toml` rewrite: `module_attr` 0.64;
0.43-0.56 on zig.toml without keywords), not the documented 0.7-0.9. Wiring the noise input, context-aware scoring, or
calibration waits for the actionability study above; do not change the score before it reports.

### Partial events: selection and noise follow-ups (unspecced)
**Type**: follow-ups to partial-parsing-events (decision D1).
**Problem**: The noise rule is fixed in the engine: at least two matched required elements and one matched literal word. A grammar cannot change it.
**Sketch**: (a) a grammar key to switch partials off or to set the minimum matched count; (b) pattern-level control (a per-pattern `partial = false`, or a per-pattern minimum); (c) a score or ranking use of `matched/total` in place of the plain confidence. Each changes behavior for existing grammars only when set. Do (a)/(b) before (c), and fold (c) into the confidence actionability study.
**Reported by a dogfooding user (2026-12-17)**: partials are hard to tell from full events and hard to exclude. Reproducer:
```toml
[language]
name = "erlang"
extensions = [".erl"]
[keywords]
attr = ["compile"]
[[patterns]]
type = "export_all"
sequence = ["-", "compile", "(", "export_all"]
position = "start"
```
Input (three lines): `-compile(export_all).`, `-compile([export_all, nowarn_export_all]).`, `-compile(inline).`
- `parse --format '{line} {type}'` and `--names-only` print `export_all` for all three lines. Lines 2 and 3 are partials (`"partial": true`, `matched` 3 of `total` 4, confidence 0.64); line 1 is the full match (0.71). Expected by the user: line 2 and 3 not reported as `export_all`, or visibly marked.
- `parse` and `parse-dir` have no switch to exclude partials. `query 'export_all[partial!="true"]'` works only on `query`, and `query 'export_all[partial!=true]'` fails with `error: invalid numeric value` (exit 1), because a bare `true` is parsed as a number and `partial` is a string field that exists only on partials.
- Line output (`--format`, `--names-only`) carries no marker unless the author writes `{partial}` into the format.
**Why it matters**: a loose pattern with a literal word and two required elements (here `-`, `compile`, `(`) reports the wrong construct on ordinary code, and a script reading `--names-only` cannot tell. Severity: medium (noise, not a lost construct).
**Open choices** (not decided): where the switch lives (grammar key, per-pattern key, CLI flag such as `--no-partial`, or several, with one precedence order); whether default-on stays (`AGENT_USAGE.md` documents it); whether line output gets a visible marker by default or only on request; whether the query parser accepts bare `true`/`false` for `partial` or `partial` becomes a boolean field; whether `matched`/`total` are comparable with a minimum from the grammar (the noise rule in "Engine rewind: residuals" asks for the same control).

### Engine rewind: residuals (unspecced)
The overlapping-starts and shared-prefix `position` rejection defects are fixed (rewind after a failed attempt, rejected terminals with transitions continue; `docs/architecture-engine.md` "Engine"). Left open:
- **`block_start` is the block at buffering time, not the block enclosing the origin.** A match that contains a `{` or `}`, or an optional-skip trigger token that is one, reports the block after that delimiter. `AGENT_USAGE.md` documents "enclosing block open delimiter". Switching to the origin's block changes output and needs its own measurement on the shipped grammars.
- **Partials of rewound attempts are reported only outside the previous partial.** A rewound attempt whose origin lies inside the last reported partial buffers no partial of its own, so on repetitive input the later, possibly better prefix is not reported. A grammar-level partial switch (see "Partial events") would let authors choose.
- **Spans are first-element only in the model.** `tests/alloy/engine_cursor.als` models a span capture only as an attempt's first element and assumes spans hold no block delimiters; a span later in a sequence is covered by the Zig tests alone.
- **The replay has no span captures.** Pinned `engine_cursor` instances exclude `spanEnd`; replaying spans needs identifier tokens and a capture table in the rebuilt grammar.

### `enclosing` and unclosed events (D6)
**Problem**: an unclosed event's `enclosing` chain can name regions that never closed, so a consumer
walking outward may loop or attribute to a region that ran to EOF.
**Sketch**: stop the chain at the first unclosed extent (or mark the link), decided with the study.

### Side findings (2026-11-27 investigation)
- A pattern made only of keyword literals with no `[keywords]` section emits nothing: each
  relaxed match scores 0.1, so `["a","b","c"]` on `a b c` is 0.3/1.5 = 0.2, under the 0.3 floor.
  Silent; a grammar-lint warning ("literal not declared as a keyword") would surface it.

### Multi-clause function detection
**Problem**: Functions with multiple clauses (e.g. Erlang clauses separated by `;`)
appear as separate events rather than one logical function.
**Sketch**: Detect clause-boundary separators and group same-name events; emit a
`"clauses": N` field. Must stay author-configurable, not hardcoded to any language.
**Reconfirmed** (dogfooding report 2026-10-23): each clause is a separate event; merging adjacent
same-name events (or grouping by name+arity) was the specific ask.
**Reconfirmed again** (dogfooding reports 2026-10-27, Erlang and Python): Erlang multi-clause
functions and `--names-only` listings both needed `sort -u`/dedupe; the ask is a flag or pattern
option to merge consecutive same-type+same-name events into one, keeping the first `line` and
last extent.

### `indent` extent mode + body-text predicate
**Type**: missing-feature (dogfooding report 2026-10-27, Python).
**Problem**: `[[patterns.extent]]` supports only `balanced` (open/close) and `terminator` modes.
An indentation-delimited body (Python `def`) ends at the first non-blank line whose column is
<= the construct's column — neither mode can express it. Slicing `start`→next-event-`start` is
wrong for nested functions and leaks trailing module-level code.
**Sketch**: Add an `indent` extent mode (end = first line at column <= the match's column). This
is the third extent mode deliberately deferred from the region-extent spec; it fits as a new
`ExtentMode` union arm + a `computeExtent` branch (the loader/serializer/query seams are already
extent-aware). Separately, the report also wants a body-text predicate in queries
(`function[body~="deadline"]`) — that depends on extent giving a body span AND on substring
selectors (see Ergonomics), so track it with those. The grammar key `[blocks] indentation` was
removed as inert; indentation-based structure returns with this extent rule, not as a `[blocks]` key.

### Extent end-line (not just byte offset)
**Type**: missing-feature (dogfooding report 2026-10-27, Erlang — terminator extent validated
working, including correctly skipping `.` inside `1.5` and `"a.b"`).
**Problem**: `[[patterns.extent]]` emits a byte offset, but editors and file readers work in
lines, so "read lines N..M" needs a second lookup to convert the offset.
**Sketch**: Optionally also emit the extent's end line (e.g. a companion `<field>_line`, or a
grammar toggle). Small follow-on to region-extent; the end token is already known at emit time,
so its line is in hand. Pairs naturally with numeric-`line` query conditions (see Ergonomics).

### UTF-8 code-point ranges in char-set specs
**Type**: missing-feature (follow-up to charset-escape-and-nonascii-ranges; originally
dogfooding report 2026-11-18, a `.qmd` grammar).
**Problem**: Char-set specs are byte-based. `\-` and `\\` escapes now exist and a range with a
non-ASCII endpoint (`Ѐ-ӿ`) is rejected at load time, but a grammar still cannot say "any
Cyrillic letter": non-ASCII bytes are accepted only as single byte-level literals, which
over-accepts (each UTF-8 byte of a listed character is a member on its own).
**Reconfirmed** (grammar bootstrapping for a proof language with Greek letters and arrows): listing the characters in `one_of` accepts any mix of their bytes, so a token can end inside a character and then carry invalid UTF-8 into JSON (see "Invalid UTF-8 can reach JSON string fields"), and with no grammar `--tokens` drops non-ASCII bytes without a token (see "Non-ASCII input: bytes dropped silently, columns in bytes").
**Sketch**: Decode UTF-8 in the spec so ranges are code-point ranges. This needs the tokenizer's
256-entry `CharClass` bitset to learn multi-byte matching (for example a sorted code-point range
list consulted when a lead byte >= 0x80 is seen), so it is larger than the escape fix.
`SpecItems` (loader.zig) is the plug-in point: `SetItem` would gain code-point literals and
ranges while `atom()` stays the only reader of `\`.

### Containment constraint: "not inside another construct's extent"
**Type**: missing-feature (dogfooding report 2026-11-18).
**Problem**: A `heading` pattern (`$level:hashes $name:ident`, `position = "start"`) also matches
R comments at column 0 inside code chunks. The chunk's extent (`chunk_end`) is known, but no
constraint can drop events that start inside another pattern's extent. Workaround: post-filter
with jq against the chunk's `[start, chunk_end]`.
**Sketch**: A constraint such as `type = "not_within"` naming another pattern type or its extent
field. The engine can keep a small stack of the extents it has already computed (each event's
extent is known when it is buffered, before later matches are evaluated), so the check is O(1)
per candidate and stays forward-only. Related to Phase 2 parent/child hierarchy and the
"context-aware matching" idea under Future / Advanced; a query-level `within` selector is the
alternative. Warrants its own spec because it adds cross-pattern state to the engine.
**Reconfirmed** (dogfooding report 2026-11-26): excluding union reads inside Zig `test` blocks needed a python filter on the test block's `body_end`.

### Language-specific / custom pattern types
**Problem**: Some constructs have distinct structure that generic
keyword+identifier+delimiter patterns don't capture cleanly.
**Sketch**: Let a grammar define a custom pattern type with special matching rules
(e.g. a declaration-attribute form). Note: operator-token matching already lets authors
anchor leading-sigil constructs like `-module` directly, which covers part of the original
motivation — reassess scope before speccing.

### Language preset / first-class Erlang authoring guide
**Problem**: No built-in awareness of a language's token categories (atoms vs variables,
module attributes, binary syntax `<<>>`, quoted atoms). Authors rebuild this each time.
**Sketch**: Either a reusable grammar/preset shipped as an example, or a focused
"authoring a grammar for language X" guide. Prefer docs + example grammars over baking
language knowledge into the binary. Partially soft-addressed by `[comments]`, operator
matching, the example Erlang grammar, and the token-vocabulary Preset/`extends`
mechanism (the reusable-profile half); a per-language authoring guide remains open.

## Follow-ups from the dead-code report (unspecced)

- **Zig example grammar lacks `[tokens]`**: `examples/grammars/zig.toml` declares no `[tokens]` section, so Zig multiline string lines (`\\...`) tokenize as identifiers and operators. LASP-based analysis (such as the dead-code report) then sees false mentions, for example words inside help text, that hide dead code. Not fixed by that spec.
- **Move round-trip test support out of production modules** (optional): `query/filter.format` exists for round-trip tests, and the dead-code report lists it as a test-only function. The grammar half is done: the grammar printer lives in `src/grammar/grammar_print_test_helpers.zig`.

## Follow-ups from the grammar load cleanup (unspecced)

- **Unknown grammar keys (R7)**: misspelled keys (`postition`, `priorr`, a `[bogus_section]`) load silently and have no effect; `tests/features/parse.feature` pins that today. The seven `[[patterns]]` tables are now in the Schema_Table and the enter seam is called for every pattern table node (unknown keys still accepted). Remaining work: add one `GrammarError` variant and one message row, flip `grammar_schema.unknown_keys` to `.reject`, and define the `[tokens]` key model (separate). The corpus test in `src/grammar/grammar_keys_test.zig` already shows every shipped and fixture grammar uses only known keys in the covered tables.
- **Grammar error messages without a path**: 48 `GrammarError` variants print a fixed message with no key path. Two empty-path rules coexist (12 detail rows fall back to the fixed message, 6 print the template anyway), `KindClassConflict` prints the path twice, and display paths come in two styles (`[language] name` versus `patterns[].type`). Unify them with one Scenario per case first.
- **`grammar_schema.als` has no key list**: the Alloy model checks cross-field rules (reserved names, extent modes, embed rules) and now also models/replays Schema_Table row defaults, merge rules and required/absent validity (pinned instances replayed in `zig build test`), but it has no key-set tie to the actual row list, so nothing proves the schema rows cover the loader's reads. Options: a model-held key set replayed against the table (new instances, decoder and law), or a key list generated into the model (needs an exception to the `// Source:` rule).

## Follow-ups from the schema defaults (unspecced)

- **`range` row field**: numeric row ranges (e.g. `prior` in `(0, 2]`) are still hand-checked in the loader; a `Range` field on `KeyRow` would make them schema data.
- **`inherits` link for pattern-over-grammar keys**: the loader-side duplicate-field / capture-name checks are now one place (`FieldClaims`/`claimField`/`findCapture` in `src/grammar/loader.zig`), but the check is still loader code; a schema `inherits`/reference link could model it.
- **Delimiter length-cap difference**: `[blocks]`/`[comments]` delimiter limits are still hand-checked in `loader.zig`/`brackets.zig` (survivors of the 1-8 byte `checkBounded` rule). Unify them on the same one-place rule or document the intentional difference.
- **Repeated capture names**: `tests/alloy/grammar_schema.als` `DupCaptureNames` requires distinct capture names, but the loader does not reject a repeated capture name (`$a:IDENTIFIER $a:IDENTIFIER` loads). Either add the loader check or relax/rename the model rule; keep model and loader in agreement.
- **Schema rows for `[tokens]` internals**: the kind and part grammar of `[tokens]` stays hand-written (deferred; `extends`, `remove` and `fragments` are rows); its kinds/parts need their own row treatment.
- **`unknown_keys` flip**: the enter seam is in place; flipping to `.reject` still needs the error variant/message row and a decision for `[tokens]` keys (R7).

## Follow-ups from the `lasp agents` subcommand (unspecced)

- **Guard for the consumer guide's prose.** The generated blocks keep the guide's tables current; the hand-written prose has no guard. Eight statements had gone stale before `lasp agents` shipped: `--node`/`--names-only`/`--field`/`--format` described as silently ignored or with an error message that exists nowhere in `src/`, `parse-dir` described as always `[]` without `--grammar-dir`, `parse <file>` described as printing tokens although a matching default grammar emits events, a path (`examples/grammars/`) and a document (`AGENT_USAGE.md`) a consumer project does not have, an incomplete help-topic list, and a "this file is a template" note. Options: (G1) a test that runs every fenced `lasp ...` line of the guide through `parseArgs` (needs a small shell-word splitter and rules for `|`, `>` and placeholders; catches removed or renamed flags and commands, not message text or behavior); (G2) a test that every `error: ...` string quoted in the guide occurs in a scenario or in `src/` (catches message drift; false positives on example output). Neither is built.
- **Error-message list and event-field list as generated blocks.** Neither is table-backed: `formatCliError` is a `switch`, grammar messages are `diagnostics.zig` rows in a module that imports `types.zig` (not std-only), and event fields come from `json.zig` code. Each needs its table first.
- **Fold the Preset marker of `docs/grammar-dsl.md` into the `preset` block kind** of `usage_docs`, so one marker parser serves every generated document.
- **Embed the shipped example grammars** so a consumer can print one (the guide can only say they exist in the LASP repository).
- **Name the offending token in `error: unrecognized flag`** for every command.

## Follow-ups from the `parse-dir --names-only` rejection (unspecced)

- **`parse-dir --names-only` with a real format**: the combination is now rejected (`NamesOnlyOnParseDir`). A per-file names listing needs a defined output format (for example `file:name` lines); not specced.

## Follow-ups from the public-API tool (unspecced)
- **One shared call-attribution helper (partly done)**: `tools/lasp_toolkit.py` has `make_attributor` ("a call belongs to the nearest preceding function or top-level declaration start in the same file") and `make_in_test` (the test-block filter). `public_api.py`, `reachable.py` and `callers.sh` use both. `dep_graph.sh --functions`, `complexity_report.sh`, `near_dups.sh` and `hot_paths.sh` still keep their own attribution code.
- **Container-qualified names** (`Box.get`) in the public-API listing need a cheap enclosing-container fact from the Zig grammar; today names are plain.

## Follow-ups from doc comments (unspecced)
Closed by this change: "Comments are invisible to patterns" (named comment kinds in `[comments.kinds]`, visible to a pattern that names them, and `[[patterns.leading_comment]]` attaching a run as a field; `tools/public_api.py` reads the field).
- **Comments as `[tokens]` kinds (B2).** Comments would become ordinary vocabulary kinds and `[comments]` sugar over them, which also covers block doc comments and per-grammar comment kinds. Prerequisites: a newline-preserving line-comment form in the `[tokens]` DSL (`until` consumes its close today, so a line comment cannot end before its `\n`; a part that keeps its close or a negated char set), and a Preset that carries comments (the `c_family` Preset has none, and a declared `[tokens]` replaces the whole vocabulary by default). It also needs a Class `comment` and a model-first update of `tests/alloy/token_vocab.als` and its pinned instances. Named kinds already ride on `kind == .comment` plus a kind id, which B2 would produce too.
- **Block doc comments** (`/** */` in C, Java, JavaScript, TypeScript): a second block opener in `[comments]`, a leading-`*` stripping rule and a run end line computed from the token's bytes.
- **Module-level runs on the file** (`//!` attached to the file, not to a construct) and **gaps** between a run and its construct (attribute and decorator lines; a `max_gap` key).
- **Trailing and after-placement comments**, Python `"""` docstrings (a string, not a comment), and attaching Erlang `-doc` attributes.
- **Existence condition in `query`** (`[doc]`): a missing field already makes `[doc~="x"]` false and `[doc!="x"]` true; there is no form that tests presence alone.

## Follow-ups from the 2026-12-17 and 2026-12-18 dogfooding reports (unspecced)
Found against `lasp 0.11.0-dev+7ea8f99` and rechecked there. Partial-event noise from the same reports is in "Partial events: selection and noise follow-ups". Count and extent items share one scan (`src/parser/scan_index.zig`, `docs/architecture-engine.md`); nothing here is specced, and none of the open choices is decided.

### Balanced-region follow-ups
- Default `nest = "all"` for count tables (after the model passes): defaulting `nest` to all declared pairs would make nested literals safe by default; keep default `"none"` until the model/evidence confirms the broader default is wanted, then flip.
- Erlang binary pair in `erlang.toml`: declare `<<`/`>>` as a bracket pair (and tokens as needed) so Erlang binary literals can be nested/counted with the balanced-region model.
- Two bracket trackers: the engine's block stack (`BlockStack` in `src/parser/engine.zig`, one `[blocks]` open text and one close text; a close text pops the top, and a stray closer on an empty stack is ignored) and the index pairing in `src/parser/scan_index.zig` (the `[brackets]` pair set, `buildPairSet`, a closer with no open of its pair is ignored, a closer pops down to the nearest open of its pair; same-text pairs go through `buildSameText`) agree on a stray closer for a single pair. They diverge for same-text pairs (the block stack pushes and pops on the same token, so no `block_start`) and for a closer shared by several opener texts such as Erlang `end`: the block stack only counts its one `open` text, so the `end` of an inner `case` pops the outer `begin` scope. Decide whether `[blocks]` should become a `[brackets]` pair read through the same pairing, so one tracker answers both block scope and balanced regions, or whether the two stay apart and the docs say so.

### `[keywords]` removes the word from `$x:IDENTIFIER` and `identifier` elements
**Type**: missing feature plus docs gap (silent false negative).
**Problem**: a literal matches an identifier token with reduced confidence (`relaxed_keyword` weight), but an `IDENTIFIER` element never matches a `keyword` token. Declaring a word in `[keywords]` for one pattern therefore removes it from every identifier position. Reproducer:
```toml
[language]
name = "erlang"
extensions = [".erl"]
[keywords]
attr = ["record"]
[[patterns]]
type = "record_def"
sequence = ["-", "record", "("]
position = "start"
[[patterns]]
type = "remote_call"
sequence = ["$module:IDENTIFIER", ":", "$name:IDENTIFIER", "("]
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"
```
Input: `-record(st, {a}).` / `record(X) -> X.` / `f(X) -> frame:record(X), frame:other(X).`
`parse --format '{line}:{col} {type} {module} {name}'` prints `1:0 record_def`, `3:0 function f` and `3:25 remote_call frame other`. Missing: the function `record` on line 2 and the remote call `frame:record`. `parse --tokens` shows all three `record` occurrences as `keyword` tokens. The advice to declare every pattern literal as a keyword (`docs/grammar-dsl.md`) triggers the loss.
**Why it matters**: the construct disappears without a diagnostic, and the shipped grammars rely on the same exclusion on purpose: `examples/grammars/zig.toml` declares `if`/`while` as keywords so `if (x)` is not a `call`. A blanket "identifier accepts keyword" would turn those into calls. Severity: high.
**Open choices**: (a) a symmetric relaxation (identifier element accepts a keyword token at a reduced weight), and whether it is on by default, opt-in per grammar, per pattern or per element; (b) a per-element kind that accepts either token class; (c) a way to mark a word as a keyword for one pattern only; (d) docs only. Any option that adds a second matching transition at one automaton state interacts with the declaration-order step priority (`tests/alloy/automaton.als`) and with confidence, so it needs a model first. The mirror direction appears under "Side findings".

### `c_family` reads `2.` as one number
**Type**: grammar issue in the built-in token profile.
**Problem**: the Preset `number` kind is digits followed by an optional `.` and optional digits, so `2.` is one token. A statement terminator `.` directly after a digit disappears. Reproducer:
```toml
[language]
name = "erlang"
extensions = [".erl"]
[[patterns]]
type = "function"
sequence = ["$name:IDENTIFIER", "("]
position = "start"
[[patterns.extent]]
field = "fun_end"
terminator = "."
```
Input: `a() -> 2.` / `b() -> ok.` / `c() -> 1.5.` / `d() -> ok.`
`parse --format '{name} start={start} fun_end={fun_end}'` gives `a` `fun_end=20` (the end of `b`); expected 9. `parse --tokens` shows `2.` as one `number` token (start 7, end 9) and no `.` symbol. The same kind reads the Zig range `0..n` as `0.` plus `.` plus `n`. The shipped `erlang.toml` already declares its own `number` kind; the shipped grammars without `[tokens]` (`c`, `css`, `java`, `javascript`, `json`, `python`, `typescript`, `zig`) take the Preset whole.
**Why it matters**: any grammar using `terminator = "."` or a range operator on the Preset mis-sizes extents without an error. Severity: high for Erlang-style terminators.
**Open choices**: (a) change the Preset so `.` needs digits after it (a Preset-file change, regenerated into the printed block of `docs/grammar-dsl.md`; `2.` and `2.f` C-style literals then tokenize as `2` plus `.`); (b) leave the Preset and document the trap in the extent terminator section and the Erlang recipe; (c) keep one Preset and add a second shipped profile. Any change to the Preset changes tokenization of every grammar without `[tokens]`; the linear-scan counter test must still pass.

### `--tokens` has no directory form and two rejection messages
**Type**: missing feature (documented rejection) plus ergonomics.
**Problem**: a token stream exists only for a single file.
```
lasp parse-dir src --grammar-dir grammars --tokens --jsonl   # error: --tokens is only supported on parse   (exit 1)
lasp parse src --grammar-dir grammars --tokens --jsonl       # error: failed to read file: src            (exit 1)
lasp query function src --grammar-dir grammars --tokens      # error: unrecognized flag                    (exit 1)
```
- **Directory tokens.** A caller who wants tokens for a tree runs one process per file and joins the output itself. Directory event output already frames each record with `file`, `grammar` and `language`, and a single-file `--tokens` run with several grammars already prints token records in that framing.
- **Two messages.** `parse-dir --tokens` says `--tokens is only supported on parse`; `query` and `enclosing` say `unrecognized flag` (both documented in `AGENT_USAGE.md`).
**Why it matters**: tokens are the input of any external grammar-authoring or analysis script. Severity: medium for directory tokens, low for the message mismatch.
**Open choices**: directory `--tokens` alone, or also events and tokens in one run (a new output mode); one record per grammar when several grammars match a file; whether `query` and `enclosing` adopt the `parse-dir` message (changes documented wording and scenarios) or stay as documented.


## Follow-ups from the grammar syntax redesign (unspecced)
Candidates raised while specifying the new grammar syntax from the semantic model in `docs/grammar-semantic-model.md`. None is scheduled and none is part of the syntax work; each needs its own spec.
### Boundary guard: stop pattern attempts at the enclosing pair's closer
**Type**: engine feature (literature check item).
**Problem**: pattern matching walks tokens one by one and never consults pair structure; pairs are read only for count, extent and block scope values. An attempt that starts inside a pair instance can therefore run past the closer of that instance and join tokens that the grammar's own pairs say belong to different constructs.
**Why it matters**: events can span a boundary the author declared, and the author has no way to stop the attempt except writing the closer into every pattern. Severity: low to medium; it shows on nested or truncated code.
**Open choices**: whether the guard is opt-in (per pattern or per grammar) or default; which pair bounds the attempt (the block scope pair, the innermost instance of any registered pair, or a named one); whether reaching the closer fails the attempt or leaves a partial event (see "Partial events: selection and noise follow-ups"); how it keeps the linear scan bound of `docs/architecture.md` (one pairing pass per distinct pair identity); and a model first, because it changes which attempts exist (`tests/alloy/balanced.als` is the starting point).
### Opaque embedded interiors
**Type**: missing feature (embedded languages).
**Problem**: an `[[patterns.embed]]` table marks an interior only as a hint for `lasp regions`. The host grammar still tokenizes and matches inside it, so `for x in` inside a Python heredoc is also a bash loop to the host, and host events can appear inside guest text.
**Why it matters**: host events inside guest text add noise to `parse` and `query` output and to region evidence, and nothing lets a grammar say "this span belongs to another language".
**Open choices**: skip host matching inside an interior (events, tokens, or both) or keep today's behavior; hand the interior to the grammar named by the label (nested parse) or only hide it from the host; where the switch lives (the embed table, the pattern, the grammar); what `parse` output looks like for a nested parse; interaction with the rule that an embed table never changes `parse` output (`AGENT_USAGE.md`, "Embed tables").
### Pair-aware indentation extent
**Type**: refinement of "`indent` extent mode + body-text predicate".
**Problem**: an indentation extent that ends at the first content line at a column no deeper than the match is purely textual. A continuation line inside an open bracket at a shallow column (a call argument list continued at column 0) ends the body early.
**Why it matters**: the extent of a `def` or `class` with a hanging continuation is too short without an error. Severity: low; it needs unusual formatting.
**Open choices**: ignore lines that start inside an open pair instance (which pairs count: the registered ones, a named set, or none by default); whether the rule reads the same pairing as count, extent and block scope or a cheaper bracket depth; how it behaves on unclosed pairs (the extent then reaches the end of input and is marked unclosed, or falls back to the textual rule).
### Lint for a literal that is not a token under the vocabulary
**Type**: grammar lint (silent false negative); plan together with `lasp check <grammar>` and the undeclared-keyword lint.
**Problem**: a sequence literal that no token of the grammar's vocabulary can have as its whole text loads without a diagnostic and never matches. Today a multi-character literal such as `"->"` never matches a token, even when a kind produces that text, and a word that equals no token text matches nothing.
**Why it matters**: the pattern silently produces no events; the author sees only an empty result. Severity: medium.
**Open choices**: load-time warning on stderr or a `lasp check` finding only; how to decide that a literal can be a token (tokenize it alone under the grammar's vocabulary, keywords and comments and require one token with that text, as a pair text check would); how to treat words that match only through the relaxed keyword weight; whether a custom vocabulary with a kind for the whole text counts as producing it.
### A literal-set element
**Type**: missing feature (grammar ergonomics).
**Problem**: an element that accepts one of several literal words has to be written as one pattern per word. `examples/grammars/python.toml` carries 16 near-identical `builtin_call` patterns that differ only in the word, with the same extent and rejection tables repeated in each.
**Why it matters**: repetition makes grammars long and easy to get out of step; the compactness of the shipped grammars depends on removing it.
**Open choices**: the element form (a list of words in the sequence); whether it expands to one pattern per word at load or compiles to one automaton state with several transitions (the second interacts with the declaration-order step priority in `tests/alloy/automaton.als` and needs a model first); confidence for each word (full or relaxed); whether captures and the event `type` are shared by every word.
### Region discovery: pattern-equivalence details
**Type**: open questions (region discovery), from the grammar semantic model (`docs/grammar-semantic-model.md`).
- **Compare `position` and constraints in pattern equivalence?** Two patterns that differ only in `position` or in a constraint table are one equivalence class today (the equivalence view ignores them, by the pattern-equivalence rule of `lasp regions`, `AGENT_USAGE.md`, Evidence). Splitting them would change class counts in `lasp regions`; the model can express either.
- **Compare resolved kind names instead of vocabulary indices?** The equivalence compares `KindRef.id`/`comment_kind` indices, so two grammars with different vocabularies can give the same index to different kinds and merge classes wrongly (or split them). Comparing names needs the grammar's vocabulary inside the equality; the pairs/elements syntax work replaces kind references.

## Follow-ups from dogfooding LASP on its own sources (unspecced)
### A terminator extent that respects balanced brackets
**Type**: DSL gap (extent modes); found on the shipped `examples/grammars/zig.toml` `const`/`var` events.
**Problem**: `terminator = ";"` ends the extent at the first `;` token and ignores nesting. For `const v = blk: {` / `const q = 1;` / `break :blk q;` / `};` the `decl_end` of `v` is the `;` of `const q = 1;`, not the one after `}`. An unterminated declaration followed by another one runs to the next `;` as well.
**Why it matters**: a consumer that trusts `decl_end` as the span of a declaration gets a wrong span for any block, struct or function-literal value, and no diagnostic says so.
**Open choices**: a terminator mode that skips `;` inside balanced pairs (the `[brackets]` pairs, as balanced count/extent regions already do), against an `at_column`-style constraint (the declaration ends before the next column-0 token); whether the mode is a new key of `[[patterns.extent]]` or a flag on `terminator`; how it interacts with `terminator_capture`. It changes the extent index in `src/parser/scan_index.zig`, so it needs a model or laws first (`docs/architecture-engine.md`).
### Drift between `zig.toml` and `zig_toplevel.toml` declaration starts
**Type**: consistency risk (shipped grammar and tool fixture).
**Problem**: `examples/grammars/zig.toml` (the `const`/`var` events) and `tools/grammars/zig_toplevel.toml` (read by `tools/reachable.sh`) both recognize column-0 `const`/`var` starts, written differently: `pub` is a keyword literal in `zig.toml` and `pub:IDENTIFIER` in the fixture. Changing the keyword list of one can make them disagree and no test notices.
**Why it matters**: `reachable.sh` roots would silently differ from what `lasp parse` reports as declarations.
**Open choices**: leave as is; add a test that parses a shared corpus with both grammars and compares the set of declaration start offsets; derive the tool's starts from the shipped events (needs a `comptime` event in `zig.toml`, which the fixture emits as `toplevel_comptime`).
### Field reads are invisible, so the absence of a reader cannot be shown
**Type**: missing feature (query coverage).
**Problem**: a field access such as `row.merge` is not a `call`, and no shipped pattern emits an event for it. `lasp query 'call[callee="merge"]' src --grammar-dir examples/grammars` therefore cannot prove that nothing reads a field. `parse --tokens --token-text` can expose token text, so a consumer can try a token-text search for the name, but there is still no field-access event. Checking a claim like "no production code reads the schema `merge` column" still falls back to text search or an ad hoc token-text filter.
**Why it matters**: "who reads this field" is the blast-radius question before changing a struct, and the dead-code and reachability reports share the same blind spot for fields. Severity: medium.
**Open choices**: a field-access event in `zig.toml` (`$base:identifier`, `.`, `$field:identifier` not followed by `(`) versus a token-text query; how to tell a field read from a method call or an enum literal (`.name`) with token patterns alone; try the shipped opt-in token `text` field (`--token-text`) on real cases to see whether it is enough, or whether a grammar pattern is still needed.
### No file-level event to attach a `//!` comment run to
**Type**: DSL gap (dogfooding).
**Problem**: `[[patterns.leading_comment]]` attaches a comment run to the event of the pattern that matches below it. A run of `//!` lines at the top of a Zig file belongs to the file, and no pattern matches "the file". So no grammar can report a file's module doc as a field of an event. `tools/models.sh` finds the `@alloy_model` and `@quint_model` markers on `//!` lines through `parse --tokens --token-text --node module_doc` and reads the `text` field of each token. `tools/public_api.sh` does the same for module headers. Neither slices the source any more, but there is still no file-level event to attach a comment run to.
**Why it matters**: file-level facts written as comments (ownership markers, module summaries, license headers) need a token-level reader in each tool (collect the `module_doc` tokens and join them by line) instead of one event field. Severity: low.
**Open choices**:
- a built-in file event (one per input, start 0, end = source length) that `leading_comment` and patterns can attach to, against keeping events strictly pattern-made;
- a pattern anchor for "start of input" (a `position` value), so a grammar can declare the file event itself;
- keep the token `text` field reading these tools now use (no attachment, only text) and close this item if no other reader needs a file-level event.

Specced; not implemented.
### A leading comment run is one kind, so two kinds above one declaration cannot both attach
**Type**: DSL gap (dogfooding).
**Problem**: a `[[patterns.leading_comment]]` table takes one `kind`, and the run must end on the line directly above the match. If a grammar gives special doc lines their own comment kind (for example `/// @alloy_model ...` markers among ordinary `///` doc lines), the two kinds split the run. Then only the kind directly above the declaration attaches, and the other run is lost: either the marker field or the `doc` field disappears. `tools/models.sh` therefore reads the whole `doc` field and picks the marker lines out in Python.
**Why it matters**: tagged lines inside doc comments (`@param`, `@deprecated`, ownership markers) are common, and each one forces a reader outside LASP today. Severity: low.
**Open choices**:
- `kind` takes a list, and the run is any mix of the listed kinds, with each table keeping only its own kind's lines;
- a run filter by prefix instead of a separate kind;
- whether the marker text should be captured without its trailing part (today a prefix is stripped, a suffix is not), or the marker syntax should end at the line end.

Specced; not implemented.

## Findings from bootstrapping grammars for unknown languages (unspecced)
Found with `lasp 0.13.0` by writing grammars for three languages that no shipped grammar covers (two Rust-like systems languages, one with `requires`/`ensures` contract clauses before the body and one with `service`/`layer`/`fails`, plus an Agda-like proof language with Unicode operators), on repositories of 4.5 M and 9.7 M lines. Each reproduction below was re-run on a small inline input with the prebuilt `.bin/lasp`; the observed output is quoted. Nothing here is specced, and none of the open choices is decided. Order of priority: parse-dir streaming, trie shadowing, extents past clauses, invalid UTF-8 in JSON; the rest are ergonomics or docs.
### `parse-dir` holds all output in memory until the end
**Type**: scale limit (priority 1: blocks whole-repo use on large trees).
**Problem**: `parse-dir --jsonl` writes nothing until every file is parsed, and memory grows with the whole result. The output file stays at 0 bytes for the whole run. Measured on real trees: 4.5 M lines (6,233 files with events, 2.7 M events) took 160 s and 5.6 GB max RSS; 41k files (9.7 M lines) were killed at 5.3 GB after 4 minutes with 0 bytes written. Throughput itself is fine (about 30-40k lines per second on one core).
**Reproduction** (generated tree, self-contained):
```bash
mkdir -p /tmp/pd/tree /tmp/pd/gd && cp examples/grammars/zig.toml /tmp/pd/gd/
python3 -c '
body = "".join("pub fn f%d(a: u32, b: u32) u32 {\n    return g(a, b) + h(a);\n}\n" % i for i in range(700))
for n in range(1500): open("/tmp/pd/tree/m%d.zig" % n, "w").write(body)'
/usr/bin/time -l lasp parse-dir /tmp/pd/tree --grammar-dir /tmp/pd/gd --jsonl > /tmp/pd/out.jsonl &
sleep 5; ls -l /tmp/pd/out.jsonl     # observed: 0 bytes
```
Observed at the end: 3.15 M lines in 1,500 files, 87 s, 610 MB of JSONL, 4.05 GB max RSS (0 bytes in the output file 5 s into the run).
**Expected**: `--jsonl` (and `--format`/`--field` line output) stream one file's events at a time, so memory is bounded by the largest file. The wrapped JSON framing needs the whole array only for its brackets and can stream elements as well.
**Workaround**: a shell loop with one `lasp parse` per file (process start dominates: 41k files took 30 minutes).
**Open choices**: how the per-file result is released (arena reset per file), whether the `parse-dir` pretty framing keeps its current byte-identical output while streaming, and whether directory `query` shares the change. Related: "File-list or repeatable `--grammar-dir` input for directory parsing" and "Honor `.gitignore` in directory walk" under Repomap follow-ups.
### Exact-text patterns are shadowed by an earlier capture-first pattern
**Type**: engine behavior, silent wrong result (priority 2).
**Problem**: patterns that share a first element compile into one prefix trie, and a first element that is a capture (`$name:IDENTIFIER`) takes the transition before a later pattern whose first element is an identifier literal (`symbol:IDENTIFIER`). The second pattern never fires, and nothing is printed to say so. Moving it first makes both work, so the grammar's meaning depends on pattern order in a way the authoring docs mention only for keywords.
**Reproduction**:
```bash
cat > /tmp/l3a.toml <<'E'
[language]
name = "l3"
[[patterns]]
type = "sig"
sequence = ["$name:IDENTIFIER", ":"]
[[patterns]]
type = "sym"
sequence = ["symbol:IDENTIFIER", "$name:IDENTIFIER"]
E
sed '/^\[\[patterns\]\]/,$d' /tmp/l3a.toml > /tmp/l3b.toml     # same grammar, patterns swapped below
cat >> /tmp/l3b.toml <<'E'
[[patterns]]
type = "sym"
sequence = ["symbol:IDENTIFIER", "$name:IDENTIFIER"]
[[patterns]]
type = "sig"
sequence = ["$name:IDENTIFIER", ":"]
E
printf 'symbol un\n' > /tmp/l3.txt
lasp parse /tmp/l3.txt -g /tmp/l3a.toml --jsonl    # observed: no output
lasp parse /tmp/l3.txt -g /tmp/l3b.toml --jsonl    # observed: { "type": "sym", ..., "confidence": 1.00, "name": "un" }
```
**Expected**: both patterns coexist whatever their order (the exact-text branch is tried before the capture branch, or both are followed), or a load-time warning names the shadowed pattern. Pairs with the lint items "Lint for a literal that is not a token under the vocabulary" and "`[keywords]` removes the word from `$x:IDENTIFIER` and `identifier` elements", which are the same kind of silent false negative.
**Open choices**: reorder the trie so literals win, keep declaration order and warn, or follow both branches (this adds a second transition at one state and interacts with the declaration-order step priority in `tests/alloy/automaton.als`, so the automaton model changes first).
### `[[patterns.count]]` counts commas inside `<...>` generics
**Type**: DSL gap.
**Problem**: a count table with `separator = ","` counts every top-level comma between its pair. Generic argument lists such as `simd<u64, 4>` hold commas, and `<`/`>` cannot be declared as a bracket pair because they are also comparison operators.
**Reproduction**:
```bash
cat > /tmp/l4.toml <<'E'
[language]
name = "l4"
[keywords]
function = ["fn"]
[[patterns]]
type = "function"
sequence = ["fn", "$name:IDENTIFIER", "("]
[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
E
printf 'fn g(a: simd<u64, 4>, b: u8) {}\n' > /tmp/l4.txt
lasp parse /tmp/l4.txt -g /tmp/l4.toml --jsonl    # observed: "args": 3 (two parameters)
```
A real case: `priv fn b2b_round(mut r0: simd<u64, 4>, ...)` with 8 parameters reported `args=17`, so `query '*[args>=6]'` selects wrong functions.
**Expected**: a way to say "an angle pair only directly after an identifier" or a skip list for the count.
**Open choices**: a pair kind that is only active after an identifier token (the pairing pass in `src/parser/scan_index.zig` stays one pass); a count option `skip_inside` naming pairs that hide separators; or a token-level rule. Related: "Balanced-region follow-ups" (`nest`).
### An extent cannot skip clauses between the signature and the body
**Type**: DSL gap (priority 3).
**Problem**: `[[patterns.extent]]` with `open`/`close` takes the first balanced region after the match. When a signature carries clause blocks before the body (`fn f(x) fails { E } { body }`, `fn at(..) requires { .. } ensures { .. } { body }`), `body_end` is the end of the first clause. Then `enclosing` on a body line finds no function, and function sizes are too small for every function with a clause (33k `fails` functions in one repository, 34k contract functions in the other).
**Reproduction**:
```bash
cat > /tmp/l5.toml <<'E'
[language]
name = "l5"
[keywords]
function = ["fn"]
[[patterns]]
type = "function"
sequence = ["fn", "$name:IDENTIFIER", "("]
[[patterns.extent]]
field = "body_end"
open = "{"
close = "}"
E
printf 'fn f(x) fails { E } {\n  body()\n}\n' > /tmp/l5.txt
lasp parse /tmp/l5.txt -g /tmp/l5.toml --jsonl                                  # observed: "body_end": 19, the end of `{ E }`; the body ends at 33
lasp enclosing /tmp/l5.txt 2 -g /tmp/l5.toml --format '{line} {type} {name}'    # observed: no output, exit 0
```
**Expected**: an extent option that reaches the last balanced pair before the next top-level item, or `skip` naming clause keywords (`skip = ["requires", "ensures", "fails"]`) whose blocks the extent steps over.
**Workaround**: none in the DSL. A consumer can take the last `{` before the next event's `start`.
**Open choices**: a `skip` list of literals versus "last pair before the next event at column 0" (the second is language-neutral but needs a column notion); whether the skipped blocks are balanced or terminator-based. It changes the extent index in `src/parser/scan_index.zig`, so it needs a model or laws first (`docs/architecture-engine.md`). Related: "A terminator extent that respects balanced brackets", "`indent` extent mode + body-text predicate".
### Grammar boilerplate: no optional prefix, no shared tables
**Type**: DSL ergonomics.
**Problem**: variants of one construct (`pub`/`priv`/no prefix, followed by `(` or `<`) each need their own `[[patterns]]` entry and repeat the same capture, count, extent and leading-comment tables. One generated grammar is 275 lines for about 40 lines of content.
**Reproduction**: write `fn`, `pub fn`, `priv fn` with `(` and `<` variants: six entries, each with the same four sub-tables (compare the `function`/`pub_function` entries of `examples/grammars/zig.toml`). An optional first element is not a way out:
```bash
printf '[language]\nname="o"\n[keywords]\nfunction=["fn","pub"]\n[[patterns]]\ntype="function"\nsequence=["pub?","fn","$name:IDENTIFIER","("]\n' > /tmp/o.toml
printf 'pub fn a() {}\nfn b() {}\n' > /tmp/o.txt
lasp parse /tmp/o.txt -g /tmp/o.toml --jsonl    # observed: only `a` (line 1); `fn b()` gives no event and no diagnostic
```
**Expected**: an optional element at the start of a sequence (`"pub?"`) matches with and without the word, or the loader rejects it; and a shared table block (`inherit = "fn_tables"`) so variants do not repeat tables.
**Open choices**: optional elements (`?` suffix) work after the first element (`AGENT_USAGE.md`), so find out whether the leading case is an engine limit (the root of the trie has no skip edge) or a loader gap; sharing could be at load (expansion) or in the automaton. Related: "A literal-set element".
### A word named like a token class cannot be used as a literal
**Type**: DSL gap.
**Problem**: a sequence literal that spells a token class name (`symbol`, `identifier`, `string`, `number`) means "any token of that class", even when the word is declared in `[keywords]`. `"symbol:KEYWORD"` is rejected at load.
**Reproduction**:
```bash
cat > /tmp/l7a.toml <<'E'
[language]
name = "l7"
[keywords]
decl = ["symbol"]
[[patterns]]
type = "sym"
sequence = ["symbol", "$name:IDENTIFIER"]
E
sed 's/"symbol", /"symbol:KEYWORD", /' /tmp/l7a.toml > /tmp/l7b.toml
printf 'symbol un\nx : Type\n' > /tmp/l7.txt
lasp parse /tmp/l7.txt -g /tmp/l7a.toml --jsonl   # observed: one event, line 2, name "Type" (matched `: Type`); `symbol un` gives none
lasp parse /tmp/l7.txt -g /tmp/l7b.toml --jsonl   # observed: error: invalid kind name, expected IDENTIFIER, NUMBER, or STRING: /tmp/l7b.toml (exit 1)
```
**Workaround**: drop the word from `[keywords]` and write `"symbol:IDENTIFIER"`.
**Expected**: a quoted-literal escape, or a `:KEYWORD` form, or a load-time warning when a literal spells a class name.
**Open choices**: which form; whether the warning belongs to `lasp check` (see the literal lint above).
### Non-ASCII input: bytes dropped silently, columns in bytes
**Type**: tokenizer behavior; extends "UTF-8 code-point ranges in char-set specs".
**Problem**: with no grammar, non-ASCII bytes produce no token, so `--tokens` hides every `λ`, `→`, `≡` in Unicode-heavy languages. `col` counts bytes. The byte-wise char-set workaround (listing each character in `one_of`) works, but accepts any combination of the listed bytes (see the invalid UTF-8 item below).
**Reproduction**:
```bash
printf 'idb = \xce\xbb x. x\nA \xe2\x86\x92 B\n' > /tmp/l8.txt
lasp parse /tmp/l8.txt --tokens --token-text --jsonl
# observed: tokens idb, =, x (col 9), ., x; the `λ` is absent. Line 2: A (col 0), B (col 6); B is the 5th character but sits at col 6 because `→` is 3 bytes.
```
**Expected**: an `unknown` token kind for bytes no kind claims (so `--tokens` shows the gap), code-point ranges in char-sets (the existing item), and a documented statement that `col` is a byte column.
**Open choices**: an `unknown` kind changes the default token stream for every grammar, so it is opt-in (`--tokens --unknown`) or limited to `--tokens`. Merged with the existing UTF-8 ranges item, which now carries a reconfirmation.
### List captures: only the first item is captured
**Type**: DSL gap.
**Problem**: a capture reads one token. A comma-separated list (`provide { A, B, C }`, `from X use a, b, c`) yields only the first item, and a count table needs a balanced pair to count items in.
**Reproduction**:
```bash
printf '[language]\nname = "l9"\n[[patterns]]\ntype = "provide"\nsequence = ["provide", "{", "$layer:IDENTIFIER"]\n' > /tmp/l9.toml
printf 'provide { A, B, C }\n' > /tmp/l9.txt
lasp parse /tmp/l9.txt -g /tmp/l9.toml --jsonl    # observed: "layer": "A" only
```
**Expected**: a count of items in a region delimited by a terminator, or a repeated capture that joins items (`$layer:IDENTIFIER` with a `separator`, as dotted names already do).
**Open choices**: a `[[patterns.capture]]` `repeat` key versus a terminator-delimited count; how a list renders in JSON (joined string versus array; the output contract has strings only today).
### `c_family` reads `#` as a comment and `'` as a string for Rust-like languages
**Type**: preset gap (docs or a new preset).
**Problem**: the zero-grammar view of any Rust-like language mislabels attributes `#[derive(..)]` as comments and lifetimes (`'a`) as strings that run to the next `'`, which flips string parity for the rest of the file. In one grammar this hid 27 % of the functions until `string = { fragment = "dq_span" }` was added.
**Reproduction**:
```bash
printf '#[derive(Debug)]\nfn f<'"'"'a>(x: &'"'"'a str, y: &'"'"'a str) {}\n' > /tmp/l11.txt
lasp parse /tmp/l11.txt --tokens --token-text --jsonl
# observed: comment "#[derive(Debug)]" and string "'a>(x: &'" and string "'a str) {}\n"
```
**Expected**: a shipped `rust_family`-style preset (or a note in the zero-grammar output and in `docs/grammar-dsl.md` that `c_family` is C-shaped).
**Open choices**: preset versus docs only. Per `AGENTS.md`, a preset is data under `src/grammar/presets/`; the binary stays language-agnostic. The same tokens in a grammar: a `string` kind of `dq_span` only and a `lifetime = ["'", ident]` kind.
### `--resemble` and `--alternatives` annotate only events that exist
**Type**: observation (no defect reproduced; priority low).
**Problem**: on a construct that no pattern matches, `--resemble` has no event to annotate, so it does not help find unknown constructs. Without a grammar `--resemble` is rejected with `error: --resemble has no effect on parse without a grammar`. Found when asking "what is this unknown line" at the start of a grammar.
**Reproduction**: `printf 'priv fn f(a) {}\n' > /tmp/l12.txt` with a grammar that has only a `fn` pattern: `lasp parse /tmp/l12.txt -g <grammar> --resemble --jsonl` prints only the `fn` event.
**Expected**: none decided. The unknown-construct workflow that worked was partial events plus token statistics (`--tokens` column-0 leaders).
**Open choices**: a "coverage" view listing token runs no pattern claimed (see the `lasp regions` evidence), or leave as is and document the workflow in the authoring guide.
### Invalid UTF-8 can reach JSON string fields
**Type**: correctness bug (priority 4; one reader error breaks a whole output file).
**Problem**: `writeJsonString` copies bytes as they are, so a token or capture that ends inside a multi-byte character yields invalid UTF-8 in the JSON. With a byte-wise char-set that lists only some bytes of a character, the token stops mid-character. Python's `json` cannot read the line; 6,008 lines of one real output file were invalid.
**Reproduction**:
```bash
printf '[language]\nname = "l13"\n[tokens]\nextends = "c_family"\n[tokens.fragments]\nident_first = { one_of = "a-zA-Z_\xe2\x84\xa4" }\nident_rest = { zero_or_more = "a-zA-Z0-9_\xe2\x84\xa4" }\n[[patterns]]\ntype = "d"\nsequence = ["data", "$n:IDENTIFIER"]\n' > /tmp/l13.toml
printf 'data \xe2\x84\x95\n' > /tmp/l13.txt      # U+2115; the grammar lists U+2124, which shares its first two bytes
lasp parse /tmp/l13.txt -g /tmp/l13.toml --tokens --token-text --jsonl > /tmp/l13.jsonl
python3 -c 'import json; [json.loads(l.decode()) for l in open("/tmp/l13.jsonl","rb")]'
# observed: the second token has "text": "\xe2\x84" (two bytes of a three-byte character); UnicodeDecodeError
```
**Expected**: `writeJsonString` (the one JSON string primitive, `docs/architecture.md`) escapes or replaces invalid UTF-8 (U+FFFD or `\u00XX`), so every framing is valid JSON whatever the input. Code-point ranges (the existing UTF-8 item) would also stop tokens from splitting a character.
**Open choices**: replacement character versus `\u00XX` escapes for the bad bytes (the second keeps the bytes recoverable); whether `--names-only` and `--format` lines (raw text, not JSON) change too. A change to the output contract needs a scenario in the `.feature` file for the command.
### Partials as a worklist for the next grammar iteration
**Type**: workflow note (no defect).
**Problem**: after a grammar is clean on a sample, the full run still shows thousands of partial events that name the next missing shape: 10,249 `signature 2/3` partials were `pub name` followed by binders (`pub f (x : A) : B`), and 2,148 `abbrev 3/4` had the same cause. The loop works (confidence and partials point at every bug found), but nothing groups partials by shape.
**Reproduction**: `lasp parse-dir <tree> --grammar-dir <dir> --jsonl | jq -c 'select(.partial) | [.type, .matched, .total]' | sort | uniq -c | sort -rn`.
**Expected**: none required. A grouped partial summary (type, matched/total, the first unmatched element) would shorten the loop; see "Partial events: selection and noise follow-ups".
**Open choices**: a `--summary` mode or a documented `jq` recipe in the authoring guide (cheaper).

## Follow-ups from the architecture review (unspecced)
Each item is a behavior-preserving change; none needs a model.
- **Tokenizer cost.** Parsing is 1.6x to 2.2x slower than before the token-vocabulary redesign (measured in ReleaseSafe on generated Zig files of up to 80k lines with `tools/scale_check.sh`; still linear). The split of the extra time between the automaton, the output and the safety-fill `memset` is not established. The multi-kind path in `src/grammar/token_vocab.zig` keeps `[255]` stack arrays (`rec.Candidate` and `usize`, around lines 405-406). Plan: add a per-stage counter or timer first, then a first-byte dispatch for the multi-kind path, and drop the stack arrays only if the counters point there. Gates: the `bytes_examined <= 16 * len` counter gate in `src/grammar/token_vocab_test.zig`, `src/parser/tokenizer_equivalence_test.zig`, the `token_vocab` Alloy replay, and `tools/scale_check.sh` as a timing report.
- **Fragment cycle and reference checks.** `validateFragments` in `src/grammar/token_parts.zig` runs three independent checks (name clash, unknown reference, cycle) in one function with two nested helpers, and `Resolver.expand` builds the cycle chain (`a -> b -> a`) a second time. Plan: one function that builds the chain, and `checkNameClashes`, `checkReferences` and `checkCycles` as top-level functions. The `FragmentCycle` and `UnknownFragment` message text stays byte-identical. Do not merge the cycle search with `expand`, which runs at another stage.
- **`runEvents` and `runDir` phases.** In `src/main.zig`, `runEvents` holds raw-token output, `--tokens` per grammar and events per grammar in one function, and the `json.DirResult` fields `file`, `grammar` and `language` are filled by hand at three places. `selectParse` discards three parameters only to fit the `select` function-pointer type. Plan: one function per phase, one `DirResult` constructor, the `select` signature untouched. The order of `rejectNamesOnlyMulti` and `rejectFlagsWithoutGrammar` must not change.
- **Duplicate string-array loop.** `optStringArray` and `optStringOrStrings` in `src/grammar/toml_access.zig` repeat the same loop; one helper serves both.
- **Runner-up: `comment_run_index.text` has 8 parameters** (`src/parser/comment_run_index.zig`). Grouping `tokens`, `source`, `key` and `prefixes` in a struct touches the leading-comment work above, so it waits for that.
## Follow-ups from the Quint oracle (unspecced; each needs its own spec)
Rule: model complex logic first (`AGENTS.md`); each item starts with the Quint model.
- **Model-first design of the deferred D8 HTML scoring change (first candidate).** The HTML patterns' Effective_Weights fall below `tau_d`, so diversity `k = 0` and `score = coverage × 0` (see "HTML `type` labels" above). Write the scoring change (for example counting sub-`tau_d` classes with a reduced weight, or keeping the host grammar out of embedded interiors) as a Quint Reference_Function with Properties, plus a Witness showing which lines change from `unknown` to `explained`; implement in Zig only after the model passes and the replay accepts the code.
- **Region layer and hints-off equality.** Per-line evidence, windows, per-line Outcomes, blank-line filling, segmented smoothing and Region building as Reference_Functions; properties: partition, adjacent regions differ or meet at a boundary, no window across a boundary, the label rule, label independence, and "boundary hints off and class hint off equals discovery with no hints". Open question: how the model reaches the real code (build `evidence.Aggregated`, pass `Hints` from the trace, or extract `discoverFromAggregated` first).
- **`windowBounds` replay.** Moves computed by a model `windowRange(line, window, n, boundaries)` over random `n`, `window` and boundaries, so the real caller's moves and `window.windowBounds` are replayed.
- **Non-exact numerics.** The exclusion filter with a tolerance and the scaled `1000 * log2(1 + k)` table for `k` 0..8 with non-dyadic parameters such as the default `0.15`, as a second trace family beside the exact one.
- **More single-input laws.** `check_smoothFloor` (after smoothing, in each segment every run except the first is at least `hysteresis` long) and `check_noExplainWithoutEvidence` (an `Explained` or winner candidate is observable with credit above 0).
- **Abstract grammar in the model.** Per grammar, the token kinds covered per line with the weight and class rules, so a Witness can answer "which grammar change makes this line unknown". Needs a model of weights and classes and a way to export a real grammar into the model.
- **An agent writes a Zig function from the model.** For pure functions (`classify`, `smoothSegmented`), accepted by replay on the generated traces plus the Properties. Checking is bounded, so passing is evidence, not proof.



## Ergonomics Backlog (unspecced)

Access-pattern and output ergonomics — the parsing engine is solid, these make it nicer to use.

- **`lasp explain`** — per-element confidence breakdown for one pattern/file: which
  elements matched, which were relaxed/optional/absent, and the final score. A grammar-author
  and agent debugging aid.
- **`--compact` output** — strip whitespace from JSON for scripting.
- **`--range START:END`** — parse only a byte range; enables nested parsing, editor
  integration, and region-focused agent workflows.
- **`--lang NAME`** — built-in grammar selection by language name, so common languages
  don't need an explicit `-g` path. Depends on shipping reusable example grammars.
  **Partially addressed by default grammar search** (`.lasp/grammars`; see
  CHANGELOG) — project-local grammars now need no `-g`; still no built-in shipping
  grammars.
- **Parent-child query selectors** (`function > call`) — deferred from the structural-query
  work; needs structural hierarchy (see Phase 2).
- **Grammar authoring note: remote-call `callee`** — (dogfooding report 2026-11-13) the shipped
  `erlang.toml` remote-call pattern captures `callee` (module) and `name` (function) separately,
  so `call[callee="mod:fun"]` never matches; query `call[callee="mod"][name="fun"]`, or add a
  `[[patterns.capture]]` with `separator = ":"` to join them. Document in the Erlang authoring
  guide.
- **Regex selector operator** — the literal substring operators `~=`, `^=`, `$=` exist; a full
  regex match operator remains open and was deliberately
  deferred: Zig's std has no regex engine, so it needs a vendored/hand-rolled matcher or a
  limited glob subset — weigh against LASP's cheap, dependency-free, deterministic ethos before
  speccing. (dogfooding report 2026-10-27)
- **`lasp enclosing` follow-ups**: declare `[[patterns.extent]]` in `examples/grammars/erlang.toml`
  (`zig.toml` already has them), which changes every scenario and doc that checks their output; and rename
  `AlternativesOnQuery`/`ResembleOnQuery` to command-neutral names, since `enclosing` reuses them.
  (dogfooding report 2026-10-27)

## Phase 2: Structural Navigation

1. Parent/child relationships and structural hierarchy (parent references, paths like
   `Module > Function(foo) > Call(bar)`).
2. Region-based parsing (`--range`, above).
3. Nested parsing support.

## Phase 3: Intelligence

1. Grammar suggestions and framework presets.
2. Repository indexing.
3. Confidence analytics.

## Learned Resemblance / Experience (roadmap idea, not yet specced)

The probabilistic capstone: let LASP lean on accumulated experience, like a programmer who
learns Pascal by grammar, then picks up C faster because it *resembles* Pascal. First parse
by grammar alone; later, parse by grammar + prior experience. Example: a grammar's `NUMBER`
recognizer doesn't match `0x01`, but its character-feature profile lands near the `number`
cluster, so it surfaces as a low-confidence `number` candidate.

Composes with the existing probabilistic track as one more multiplicative confidence
factor: `final = clamp(evidence × prior × resemblance, 0, 1)`, alongside relaxed-matching
and `--alternatives`.

Applies to **any construct** — both tokens (is `0x01` number-like?) and whole constructs
(does this block look function-like?).

Non-negotiable guardrails (keep LASP's identity intact):
1. **Opt-in; default stays deterministic.** Core `parse -g grammar` with no experience store
   is byte-identical to today. Experience participates only under an explicit flag / store
   path. The determinism contract becomes "same input + same grammar + same store →
   identical output."
2. **Experience is inspectable, portable, user-owned data** (readable feature profiles /
   counts), NOT opaque baked-in weights. The binary still ships empty-headed; all knowledge
   lives in grammars + the user's store. Nothing is shipped with LASP.
3. **Advisory, never authoritative.** Resemblance may only nudge confidence or surface an
   `--alternatives` candidate — never emit structure the grammar did not license. Grammar
   stays the source of truth; "no false positives" is preserved.
4. **Cheap, deterministic lookup** — feature-vector / n-gram-profile nearest-category,
   O(1)-ish per construct. No neural runtime, no dependency, O(N) preserved.

Sequenced as two specs, AFTER configurable-token-kinds (so "resembles kind X" is
well-defined against grammar-declared kinds):
- **3a — resemblance scoring (stateless):** implemented as `--resemble`. Open refinements: relaxed
  modes for literal kinds (edit-distance) and span kinds (opened-not-closed),
  construct-level resemblance via partial pattern match, and optionally suppressing
  self-resemblance (not surfacing a resemblance candidate when it equals the kind the
  grammar already matched).
- **3b — experience store (stateful, opt-in):** NOT YET SPECCED. Persist category profiles
  across parses; feed them as the reference set under an explicit store flag; define the
  store format (inspectable, portable, user-owned data keyed by kind name), the update
  rule, cross-grammar transfer on shared-name axes, and the amended determinism contract
  ("same input + grammar + store → identical output"). The "learn as we use it"
  transfer-learning layer (the Pascal→C analogy). Build only after 3a proves the mechanism
  and we judge the store earns its complexity.

Full learned embeddings baked into the core binary are explicitly out of scope — they would
embed language knowledge in the binary and threaten determinism. If ever wanted, that belongs
in an agent/sidecar layer that consumes LASP's `--alternatives` output, not in the parser.

## Future / Advanced (no near-term plan)

- Pattern composition and inheritance.
- Context-aware pattern matching (e.g. "only in a function body").
- Cross-file reference resolution.
- Build a benchmark for false-positive reduction.
- **Grammar DSL extensions** (moved from the grammar-dsl reference):
  - Repeating tokens: `IDENTIFIER+` (for dotted paths like `module.submodule.function`; a
    `[[patterns.capture]]` `separator` covers the captured-path case today).
  - Named block references in patterns.
  - Multiple captures in one pattern (`$object:IDENTIFIER "." $method:IDENTIFIER "("`) already
    work (see the remote-call pattern in `examples/grammars/erlang.toml`); no work left.

## Repomap follow-ups (unspecced)

- **Document-frequency common-name rule for `impact`.** Idea: do not walk a name into files with no Definition when more than k of them mention it. On this repository (183 production files, 96 with Definitions, 87 without), the English-word names that made `impact --base dd90e70` noisy are mentioned by 3 to 18 no-Definition files (`add` 18, `git` 12, `work` 12, `mark` 8, `describe` 7, `walk` 6, `render` 3), while real API names are mentioned by 0 (`is_test_file`, `build_graph`, `build_surface`). The definer count does not separate them (`work`, `mark` and `display` have one definer, like `build_graph`; lowering `COMMON_NAME_FILES` from 5 to 1 would drop `is_test_file` too), and total document frequency does not either (`work` 14, `is_test_file` 14). Not adopted: those mentions are already weighted by a tenth (about 0.35 for the largest README row), and column-0 attribution plus path damping removed the observed noise. Revisit if a repository shows long lists of word-named rows again.
- **Fixtures as `impact` guards.** A Test_File matches a guard by any token, so prose and data fixtures (`notes.md`, `counts_sample.txt`) can appear. Options: a structural rule (a Test_File with no Definitions is a guard only through a path mention; measured 33 to 26 guards on `impact --base dd90e70`, code fixtures with Definitions stay), or a Repo_Config key such as `[tests] data = ["tests/fixtures/*"]` for files that stay out of the map like Test_Files but are guards only through a path mention (exact and repository-owned, but a schema change: `docs/tools.md`, the drift test against `tools/test_files.inc`, `.repomap.toml`). Not adopted: with column-0 attribution only one fixture guard remained in that run (`deploy.sh`). Revisit if fixture guards stay noisy on other diffs.
- **Embedding clusters as labels.** Label propagation on the file graph produces a catch-all cluster on the real tree; k-means (or similar) over item embedding vectors could yield more topical clusters. Needs a stable embedding pipeline and a naming rule for vector clusters.
- **Repomap memory on a large tree.** `tools/repomap.py` on a 15k-file Rust-like repository (excluding one vendored directory) reached 15-20 GB RSS after 7 minutes and was killed; a 1,154-file scope used 1.4 GB, a 451-file scope 2.4 GB. A suspected cause is name-based edges between files that share common names (`new`, `len`, `push`), which grow quadratically; not confirmed with a profile. Not reproduced on a small input (a scale problem; no inline repro). Expected: memory roughly linear in files and events, or a `--max-files` guard with a clear error. Check first: cap or drop edges for names defined in more than N files, and measure the edge count. A second operational point: when the shell call that started it timed out, several copies kept running at once, so a lock file next to the cache would help. Distinct from the parse-dir streaming item above (that one is `lasp`, this one is the Python side). `repomap impact` on this repository used about 900 MB RSS (measured here, not on the 15k-file tree); no cap is applied and per-scan maps dominate.
- **Import-like events rank as definitions.** `definition_field` defaults to `["name"]`, so any event carrying `name` is a definition: a `use` event named `buffer` ranked first in a search, and a `namespace std;` event made a map of about 100 identical lines. Fixable per grammar by giving such events another field (`module`, `path`), but the failure is silent. Reproduction: a grammar with `type = "use"`, `sequence = ["use", "$name:IDENTIFIER"]`, then `tools/repomap.sh search buffer` on a tree that has `use buffer;` and `fn buffer()`. Expected: the tools doc warns "only definitions should use the definition field", or the grammar says so with the declared capture role (next item), so no naming convention is needed. Not re-run for this entry (needs the embedding model of the gates).
- **Capture role in the grammar DSL.** Definitions/references are selected by capture-name convention (`name` vs `callee` etc.). A declared capture/pattern role (`definition`, `reference`, `title`) in the DSL would let tools select definitions without naming conventions.
- **File-list or repeatable `--grammar-dir` input for directory parsing.** `parse-dir` accepts one `--grammar-dir` and walks the filesystem (no ignore mechanism, no file list). A repeatable `--grammar-dir` and/or a file-list input would let callers pass an explicit grammar set and file set without per-file orchestration. The same gap affects `lasp query` (impact can emit only per-file confirm commands because there is no file-list input).
- **Distribute repomap to consumers.** `tools/` is not part of the package (`nix build` installs only the `zig build` output) or of the consumer guide that `lasp agents` prints, so `tools/repomap.sh` reaches only users of this repository. Decide between a packaged script, a `lasp repomap` subcommand, or leaving it a repository tool; the consumer guide gains a repomap section only once it ships.
- **Honor `.gitignore` in directory walk.** `parse-dir` and directory `query` walk the filesystem and have no ignore mechanism. Honoring `.gitignore` (or an explicit ignore file) would avoid scanning untracked build/output directories.

- **A build id in `lasp --version`.** The repomap provenance line and cache key identify the binary by the first `--version` line plus the sha256 of the binary file, because `lasp --version` carries no build id (a `-dev+<sha>` suffix exists only for local builds). A build id or a grammar-content hash in the version output would let a tool identify a binary without hashing the file. Needs a `src/` change.
- **A second-level cache for repomap.** The LASP-output cache removes every `lasp` call on an unchanged tree, but a warm `map` still takes about half of a cold one (measured 52 % of the cold wall time): the cached records are decoded from JSON again and the file graph and rank are rebuilt each run. A cache of the scan result (items and edges per file) keyed like the output cache would remove the decode; it needs a stable serialization of the scan result.
- **Later repomap ideas.** Co-change edges from `git log` (files edited together) as an extra graph edge kind, an MCP server that wraps the tool, and scanning untracked files (impact names them but does not scan them). Neither is planned; agents run the CLI today.
## Delayed (intentionally)

- **Parallel repo parsing** — premature before the query layer matures.
- **MCP integration** — CLI-first is sufficient; agents spawn processes.

## Open question from dogfooding

- **Macro-invocation false positives** (`?MACRO(...)`): sample rechecked with the attribute-token grammar — `f(X) -> ?MACRO(X), g(X).` with `erlang.toml` emits only `function f`, no event for `?MACRO(...)` (`?` is a symbol token and `MACRO(` is not at line start). One sample only; pin with a scenario before closing.

## Build / packaging

- **Zig 0.17 migration (unspecced).** 0.17.1 is current; migrating would unlock `minish` v0.5.0. Known breaking changes: removed `**`, `@typeInfo` field arrays, `errdefer` capture, lowercase build modes, `DebugAllocator` renamed to `SafeAllocator`. Until then `flake.nix` stays pinned to `pkgs.zig_0_16`.
