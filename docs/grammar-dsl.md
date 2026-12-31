# Grammar DSL Reference

Grammar files define the structural patterns LASP detects. They load at runtime: a new language needs only a new TOML grammar, not a recompile. All grammars are TOML.

`AGENT_USAGE.md` ("Writing a Grammar") is the tracked authoring reference and covers the basics with examples: `[language]`, same-type unions, `position`, `[[patterns.constraints]]`, optional elements, `[weights]`, `[comments]`, `[tokens]`, the sequence-element table, `[[patterns.capture]]`, `[[patterns.extent]]` and `prior`. This file keeps the details it lacks.

## Language Section
`name` is the optional **language association**: an opaque, non-empty string compared byte-for-byte, equal to code-point equality on valid UTF-8; emptiness is tested after trimming ASCII whitespace (several grammars of one language share it; absence means an independent candidate; `""` is `EmptyLanguageName`). The grammar's identity is its file basename, emitted as `grammar`. `extensions` selects which files a grammar applies to in directory-driven modes (`parse-dir --grammar-dir` and the default `.lasp/grammars` search): the basename must end with the extension (`".erl"` matches `foo.erl` and `sub/bar.erl`; the dot-less form is the broader suffix). Absent or empty means the grammar matches no files in these modes. Each entry must be a non-empty string; anything else is `InvalidExtensionsList`.

## Keywords and Patterns
```toml
[keywords]
function = ["fn"]
struct = ["struct"]
```
Keywords are injected into the tokenizer's keyword table at runtime.

Each `[[patterns]]` entry has `type` (the emitted event kind) and `sequence` (ordered token matchers: quoted strings are keywords or punctuation, `"identifier"` is any identifier token). The parenthesized capture form `$field:KIND(sep=...)` is removed (`ParenthesizedCaptureParam`); use `[[patterns.capture]]` tables.

Reserved names: a capture or count/extent/leading-comment `field` named like a key the serializer writes itself (`reserved_event_keys` in `src/grammar/types.zig`) is `ReservedCaptureName`/`ReservedFieldName`; the list is in `AGENT_USAGE.md` ("Reserved field names").

## Partial matches
Partial matching is on by default, with no grammar key. Rules and JSON fields (`partial`, `matched`, `total`) are in `AGENT_USAGE.md` ("Partial structural events"). Extra details:
- `query` resolves `partial` to `"true"` on a partial event (`*[partial="true"]`, `*[partial!="true"]`), and `--alternatives` marks a partial loser with `"partial": true` after `confidence`.
- Full candidates outrank partial candidates; confidence, match length and grammar order break ties within each class.
- Patterns that start with a capture never produce partials; start with a literal word if the truncated prefix should be reported.

## Capture modifier tables (`[[patterns.capture]]`)
`field` must name a capture declared in `sequence` (`UnknownCaptureField`); one table per field (`DuplicateCaptureField`); at least one of `separator`/`suffix`, each 1-8 bytes (`InvalidCaptureTable`). The capture joins separator-separated tokens and strips trailing `suffix` characters.

## Count tables (`[[patterns.count]]`)
Counts items inside a balanced `open`/`close` region that follows the matched region:
```toml
[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
```
- The emitted `field` is an integer item count (a bare JSON number, usable in numeric conditions like `[args>1]`).
- Start: if the match's last token is an `open`, count that pair; otherwise count the first `open` at or after the match.
- Items/separators: a top-level `separator` separates items; an empty or trivia-only region gives `0`; a closed region gives `separators + 1` when it has content. `newline`, `indent` and `comment` tokens are trivia (not content).
- Nested pairs: by default only the table's own `open`/`close` are structural. `nest = "all"` or `nest = ["name", ...]` (names from `[brackets]`) makes listed pairs structural inside the region. A nested open/close is not an item but counts as content. `nest` is `"none"` (default), `"all"`, or an array of distinct `[brackets]` pair names, and a listed name must not share text with the table's own `open`/`close`.
- Recovery: a stray closer is ignored; a closer that matches an open pair below the top closes that pair and leaves pairs above it unclosed. An unclosed region counts to EOF and sets the event's `unclosed` (also when the count's own instance was popped by a closer of another pair, or no `open` follows the match).
- Generics recipe: declare `angle = { open = "<", close = ">" }` in `[brackets]` (with `extends = "c_family"`) and set `nest = "all"` on the count; `simd<u64, 4>` is then one item and `Map<K, V<X, Y>>` too (the Preset tokenizes `>>` as two `>`). `nest = ["angle"]` is the narrower form; it leaves the commas of `[1, 2]` counted. A stray `>` (`->`, `>=`) is ignored. Residuals: a comparison `<` that never closes hides the separators after it until the owner closes (`fn h(a: u8 = x < 3, b: u8, c: u8)` gives 1), and a comparison `<` earlier in the file can pair with a `>` inside a later count, which pops the count's open and truncates it (the event is `unclosed`). `blood.toml` and `rattle.toml` use the recipe.
- Validation: `field`/`open`/`close`/`separator` are required, non-empty, 1-8 bytes (`InvalidCountTable`); at most 16 tables per pattern (`TooManyCountTables`); the field must not collide with a capture or earlier count field (`DuplicateCountField`).

## Extent tables (`[[patterns.extent]]`)
Syntax and modes are in `AGENT_USAGE.md`. Details: balanced mode uses the same balanced region as count tables (same start rule, trivia rule, nesting/`nest`, and recovery) and emits the region end as one more integer field appended after the count fields (order `[counts..., extent]`); `nest` is valid only for balanced mode (`ExtentNestWithoutBalanced`). At most one extent table per pattern; load-time validation reports dedicated `GrammarError` variants. `terminator_capture` names a capture of the pattern and is exclusive with `terminator`; the engine indexes each distinct captured delimiter once per parse. `[[patterns.embed]]` (`label`, `from`) requires an extent and feeds region hints; it never changes parse output. Scans are forward-only, never rewind and never touch the main token index, so nested matches inside the body still emit. Not supported: until-next mode, parent/child containment, multi-clause grouping (see `backlog.md`).

## Bracket pairs and regions
`[brackets]` declares named bracket pairs (used by balanced count/extent regions). It may extend the `c_family` preset and add/replace/remove pairs (the built-in `c_family` preset defines `paren`/`square`/`brace`, shown in "The `c_family` Preset"):
```toml
[brackets.paren]
open = "("
close = ")"

[brackets.square]
open = "["
close = "]"

[brackets.brace]
open = "{"
close = "}"
```

- Forms: `[brackets] extends = "c_family"` (start from preset), `[brackets] remove = ["name", ...]` (drop named preset pairs), `[brackets.<name>] open/close` (add or override by name). Omitting `[brackets]` gives the Preset's three pairs; a present section without `extends` has only the pairs it declares. With `extends`, a pair with a Preset pair's name overrides it in place and new pairs come first.
- Names and texts: a pair name is 1-32 bytes; `open`/`close` are non-empty 1-8 byte strings and must differ, no text may appear in two pairs, and there are at most 16 pairs (`InvalidBracketPair`). A remove name must exist (`UnknownRemovedName`); a pair cannot be both declared and listed in `remove` in the same section (`DeclaredAndRemoved`); an unknown preset is `UnknownPreset`.
- Owner rule: a balanced region is owned by its own `open`/`close` pair. A nested pair listed in `nest` is structural inside the region but does not produce a region by itself.
- Recovery: a stray closer (no matching open on the stack) is ignored; a closer that matches a pair below the top closes that pair and leaves pairs above it unclosed.
- Same-text pairs: when `open == close`, each occurrence is an anchor (a token can act as open or close by position); nesting is not used for a same-text pair.
- Erlang binary recipe (example): a pair only structures a region when its texts are tokens, so declare the open and close texts as token kinds (`binary_open`, `binary_close`; `extends = "c_family"` keeps the Preset kinds, without it the grammar would have no `(` or `)` tokens), declare the pair in `[brackets]` (again with `extends = "c_family"` to keep `paren`/`square`/`brace`), and nest it in a count. On `d(<<A, B>>, X)` the count `args` is 2: the comma inside the binary is not a separator of the call.
```toml
[tokens]
extends = "c_family"
binary_open = "<<"
binary_close = ">>"

[brackets]
extends = "c_family"
binary = { open = "<<", close = ">>" }

[[patterns]]
type = "call"
sequence = ["$name:IDENTIFIER"]
position = "start"

[[patterns.capture]]
field = "name"
separator = "."
suffix = "!?"

[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
nest = "all"
```

## Blocks Section
```toml
[blocks]
open = "{"
close = "}"
```
Empty-string delimiters are treated as absent.

`[blocks]` and `[brackets]` describe the same concept, a structural pair, through two trackers today: `[blocks]` feeds the engine's online block stack (`block_start`), `[brackets]` feeds the per-parse pairing that count and extent tables read. How they differ:

| Aspect | `[blocks]` | `[brackets]` pairs (count, extent) |
|---|---|---|
| A stray closer on an empty stack | ignored | ignored |
| A closer with other pairs open | pops the top whatever it is; the pair has no identity | pops down to the nearest open of its own pair, leaving opens above it unclosed |
| Other pairs | invisible, no `nest` | the table's `nest` set is structural inside the region |
| Same-text pair (`open == close`) | loads; pushes and pops on one token, so no `block_start` | a pair is a load error; a count or extent with the same text works as an anchor |
| Several opener texts for one closer (Erlang `end`) | one `open` text; an inner `end` pops the outer scope | one `open` per pair |
| Reported | `block_start`: the innermost open delimiter at the match's last token, including the match's own opener | the count or extent field, and `unclosed` |
| Section absent | no block scope, although the Preset registers `brace` | the Preset's `paren`, `square`, `brace` |
| `extends` | accepted and ignored | `extends`, `remove`, override by name |
| Limits | open and close are unbounded strings; no `open == close` check | pair texts 1 to 8 bytes, name 1 to 32 bytes, at most 16 pairs |
| Unclosed instance | stays open to the end, nothing is marked | runs to the end and the event is marked `unclosed` |

Whether `[blocks]` should become a `[brackets]` pair read through the same pairing is open (`backlog.md`).

## Comments Section
Syntax is in `AGENT_USAGE.md`. Rules not repeated there:
- Longest match wins when prefixes overlap (`-` vs `--`).
- Empty strings are treated as absent (as in `[blocks]`); `block_open` without `block_close` is `UnpairedBlockDelimiter`.
- Comment recognition runs before string tokenization, so a `'` inside a `%` comment does not open a spurious string.
- Omitting the section gives the `[comments]` of the Preset (printed below in "The `c_family` Preset"). A present section replaces it whole: a key it does not state is absent, not inherited.

### Comment kinds (`[comments.kinds]`)
- A named kind is a `comment` token whose `kind_id` is `1 + index` of the kind in table order (0 is the plain kind). `tryMatchComment` is the one place a kind is decided: longest prefix across `line` (id 0), each kind's prefixes and `block_open` (id 0). Equal-length matching prefixes are the same text, which the loader rejects across lists (`CommentPrefixConflict`), so no tie rule remains between lists.
- Limits: 8 kinds (`TooManyCommentKinds`); each list follows the `line` rules (`TooManyLinePrefixes`, `CommentPrefixTooLong`, `InvalidCommentLineType` for a non-string entry); a non-table `kinds`, a non-array value or a name outside 1-32 bytes is `InvalidCommentKinds`; a name equal to `extends`, `remove`, `fragments` or a Class name is `ReservedKindName`, one equal to a `[tokens]` kind is `DuplicateKindName` (the existing kind-name rules; their messages still say `[tokens]`).
- Visibility: the engine skips named-kind comments unless a pattern names the kind (`kind_name` bare element, `$x:kind_name` capture, `text:kind_name`), the opt-in rule `string` tokens already follow. Patterns are parsed before `[comments]` (error precedence), so the loader reads the kind names with a side-effect-free pre-pass; a malformed `kinds` table is reported by the full `[comments]` parse, in its original place. A kind element weighs 0 in the confidence score.
- Regions credit named-kind bytes as comment bytes (`tok.kind == .comment`).

### Leading comment tables (`[[patterns.leading_comment]]`)
Syntax and output are in `AGENT_USAGE.md`. Details:
- Validation, in pattern phase E (after captures, counts, extent and embed): `InvalidLeadingComment` (missing or wrong-typed `kind`/`field`, lengths, empty or long `join`, a non-table element), `TooManyLeadingComments` (more than 4), `DuplicateLeadingCommentField` (a capture, count, extent or earlier table field), `ReservedFieldName`. After `[comments]` is parsed, `kind` resolves to its id and prefix list; an undeclared kind is `UnknownCommentKind`.
- Lookup: `src/parser/comment_run_index.zig` builds, in one pass per distinct (kind id, join), the runs of Standalone comments of the kind on consecutive lines and, per token, the latest run that started before it. A candidate's lookup is O(1): the run attaches when its last line is the line above the match's first token. A run's text is joined once and shared by every event that reads it. `ScanStats` counts builds, lookups and `comment_run_bytes`; under `comptime count` each lookup is compared with the backward-scan reference `referenceCommentRun`.
- Attachment happens in `bufferCandidate` after the integer fields are built, so the field never changes constraints, confidence, extents or selection; a pattern without tables takes no new code path.
- Edge cases: a run at EOF or one that ends on the match line attaches to nothing; two tables with the same kind and different joins get separate indexes; a match that starts on a comment line of the run has no run above it.

## Tokens Section (`[tokens]`)
A grammar's token language is a **Vocabulary**: an ordered list of **kinds** plus a table of named **fragments**. Without `[tokens]`, the shipped `c_family` Preset applies whole. With `[tokens]`, the grammar **replaces** the Preset (starts from nothing) unless it says `extends = "c_family"` - the only shipped Preset name (`UnknownPreset` lists the available names). A change to the built-in profile is a change to the Preset file; a rule the DSL cannot express is a DSL gap, not new Zig code.

### Kinds and parts
A kind's value is a part, a sequence of parts, or a one-key table; `class = "..."` may sit beside `match` (or a single part) to declare the kind's class explicitly.

| Form | Meaning |
|---|---|
| `name = "literal"` | one `text` part |
| `name = { one_of = "a-z" }` | a single part in a one-key table |
| `name = { match = [part, ...] }` | a sequence of parts |
| `name = [part, ...]` | a sequence of parts (`match` shorthand) |

Parts compose freely:

| Part | Matches |
|---|---|
| `"literal"` or `{ text = "literal" }` | that exact byte string |
| `{ one_of = "a-zA-Z_" }` | one code point from a char-set spec |
| `{ zero_or_more = "a-z0-9_" }` | a run (possibly empty) of char-set code points |
| `{ one_or_more = "0-9" }` | a run (one or more) of char-set code points |
| `{ optional = [part, ...] }` | the inner parts, or nothing |
| `{ choice = [[part, ...], [part, ...]] }` | any one alternative (a bare part in the list is a one-part alternative) |
| `{ until = { close = """, escape = "\\" } }` | text up to and including `close`, skipping one code point after `escape` (`escape` optional); an unclosed span runs to end of input |
| `{ fragment = "name" }` | the named fragment's parts, resolved after merging (below) |

A plain string inside a part list is a `text` part. A part table has exactly one key (`AmbiguousPart`); unknown keys are `UnknownPartKey`; empty lists and empty `text`/`one_of` values are load errors. `until` needs a non-empty `close` and a one-code-point `escape`.

**Matching is longest-match across kinds.** At each position every kind whose first byte dispatches there runs; the longest match wins and ties go to the earlier kind in vocabulary order. Vocabulary order is: the implicit keyword kind (below) when present, then newly declared kinds in written order, then inherited Preset kinds in Preset order with overrides substituted in place and removals dropped. Input no kind claims advances one code point (or one maximal ill-formed subsequence) and yields no token. Declaration order between kinds with disjoint first bytes therefore does not matter.

### Classes
Every kind has a **class**: `identifier`, `keyword`, `symbol`, `string`, `number`, `operator` or `delimiter`. Derivation, when `class` is not written: a kind named like a class takes that class; otherwise a kind whose language is a finite set of literals (`text`, a choice of literals) is a `symbol`; everything else is an `identifier`. Classes drive pattern matching: bare `"string"` elements and `$x:STRING` captures match string-class tokens (span kinds included), `"number"` matches number-class tokens, and quoted punctuation literals match `operator`/`symbol`/`delimiter` tokens by text. Patterns otherwise reference kinds by name (`ident`, `word:ident`, `$name:ident`); matching compares vocabulary ids, so custom kinds stay distinct from built-ins.

`[keywords]` is an overlay, not a kind declaration: a token of identifier class whose text is listed emits as a `keyword` token. A listed word that no identifier-class kind can match (an attribute like `-module`) forms the implicit keyword kind, placed first; the longest match then keeps it one token while the bare name elsewhere stays an identifier.

### Extends, overrides, remove
One rule covers every named collection (`[tokens]` kinds and fragments, `[brackets]` pairs). With `extends = "c_family"`, declared items are added in written order, an item with a Preset name **overrides** it in place, and `remove = ["name", ...]` drops inherited names. Without `extends` the section replaces the Preset and `remove` is an error. `extends`, `remove` and `fragments` are reserved and cannot be kind names (`ReservedKindName`).

Three errors: `RemoveWithoutExtends` (`<section> remove: "<name>" needs extends: without extends the section has no base`), `UnknownRemovedName` (`<section> remove: no <noun> "<name>" to remove`), `DeclaredAndRemoved` (`<section> "<name>" is declared and listed in remove`).

### Fragments
`[tokens.fragments]` names reusable part lists (`name = part` or `name = [part, ...]`). References are late-bound: after `extends` merges the tables, a grammar fragment overrides a same-named Preset fragment and inherited kinds re-resolve against the merged table - overriding a fragment reaches every kind that uses it. Fragment names live apart from kinds but must not collide with a kind name, a class name, or a reserved name (`FragmentNameConflict`). Cycles are load errors naming the chain (`FragmentCycle: a -> b -> a`); unknown references are `UnknownFragment`; an unused fragment loads fine; patterns cannot name fragments (`$x:run` is `InvalidKindName`).

### Char-set specs
The argument of `one_of`, `zero_or_more` and `one_or_more` is a char-set spec (one parser):
- Ranges (`a-z`, `α-ω`) are inclusive, by code point, low-to-high; an endpoint is any scalar value.
- `-` is literal as the first or last member or when escaped as `\-`; elsewhere it is the range operator.
- `\\` is a literal backslash. Any other `\` use (a trailing lone `\`, or `\x`) is a grammar error.
- Escaped members are valid range endpoints (`\--z` is `-..z`, `\\-a` is `\..a`).
- A member is one code point decoded from the spec's UTF-8; a token never ends inside a character.
- In TOML basic strings, double the backslash: `one_of = "a-z\\-"` gives the set `a-z\-`.

### Limits
All load errors, checked while lowering: 255 kinds and 255 fragments per vocabulary; 255 instructions and 64 distinct char sets per kind match; nesting depth 32 (`optional`, `choice` and each fragment level count one). A match that can accept nothing is rejected (`NullableTokenExpression`): a token is at least one byte. Errors name the TOML path of the offending part (e.g. `empty character set at k.one_of`).

### The `c_family` Preset
<!-- preset:c_family:start -->
```toml
# The c_family Preset: the built-in C-family token profile as data.
# Kinds are disjoint on the first byte, so declaration order and
# longest match tokenize identically.
[comments]
line = ["//", "#"]
block_open = "/*"
block_close = "*/"

[brackets.paren]
open = "("
close = ")"

[brackets.square]
open = "["
close = "]"

[brackets.brace]
open = "{"
close = "}"

[tokens]
string     = { choice = [ { fragment = "dq_span" }, { fragment = "sq_span" } ] }
number     = { match = [
  { fragment = "digits" },
  { optional = [ ".", { optional = { fragment = "digits" } } ] },
] }
identifier = { fragment = "ident" }
operator   = { one_of = '+\-*/=<>!&|^%~' }
delimiter  = { one_of = "(){}[]" }
symbol     = { one_of = ",;:.@?" }

[tokens.fragments]
digits      = { one_or_more = "0-9" }
ident_first = { one_of = "a-zA-Z_" }
ident_rest  = { zero_or_more = "a-zA-Z0-9_" }
ident       = [ { fragment = "ident_first" }, { fragment = "ident_rest" } ]
dq_span     = [ "\"", { until = { close = "\"", escape = "\\" } } ]
sq_span     = [ "'",  { until = { close = "'",  escape = "\\" } } ]
```
<!-- preset:c_family:end -->

The Preset is found by name in one registry (`src/grammar/presets.zig`): `extends` accepts exactly the names it holds, and `c_family` is the only one today.

`ident_first`, `ident_rest` and `digits` are an explicit ASCII downgrade (there is no general-category data): a non-ASCII letter is unclaimed under the Preset, and a Unicode identifier needs a grammar fragment (`ident_first = { one_of = "a-zA-Z_α-ω" }`).

### Why the token vocabulary is data (design record)
The vocabulary is a tree of parts in TOML so that a new token shape (`0x`, `16#`, `1_000`, `$x`) is a grammar edit, not a Zig change. Alternatives that were considered and rejected:
- **Four fixed tables plus `base`, `separator`, `sigil` and `prefix` fields.** Each new shape would add another field, and each interaction (a sign with a base, a separator with an exponent) another special case.
- **An expression string in a kind.** It is a second language inside TOML.
- **A regex engine.** Zig `std` has none, and a hand-written backtracking engine has pathological inputs. The backlog defers a regex selector for the same reason.
- **Keywords as an overlay only, or an overlay on any kind.** Instead, a `[keywords]` word that no identifier-class kind can match completely becomes a literal alternative of an implicit `keyword` kind, so a word such as `-module` is written once and needs no kind of its own.
- **A load-time bounded-lookahead check, or memoized failures.** Matching is set simulation with a documented quadratic worst case for a kind that scans a run and then requires a further byte. The shipped grammars are held to a linear counter test, and an adversarial test pins the worst case. The backlog keeps the load-time check (`UnboundedLookahead`) for the day a real grammar needs it.
## Resemblance (`--resemble`)
Behavior and output are in `AGENT_USAGE.md`. Scoring runs over the resolved parts of **declared** kinds with a run shape - a start-set part followed by a `zero_or_more`/`one_or_more` continue-set part - whether the shape was written directly or reached through fragment references: membership = 0.5 x first-code-point start-set membership + 0.5 x fraction of remaining code points in the continue set; the floor is 0.5; ties go to the earlier kind in vocabulary order. Inherited Preset kinds take no part, even when a fragment they use was overridden, so a grammar without `[tokens]` (or one that only extends) resembles nothing through inherited kinds.

## Identifier Captures and Exact Matching
- `$name:IDENTIFIER` captures one identifier into field `name`.
- `Name:IDENTIFIER` (no `$`) matches an identifier with exactly that text, without capturing; unlike keyword literals it matches `.identifier` tokens, so it suits names that are not keywords:
```toml
sequence = ["Config:IDENTIFIER", ".", "$method:IDENTIFIER", "("]
```
- `"identifier"` matches any identifier.

## Token Primitives
| Primitive            | Matches                                    |
|----------------------|--------------------------------------------|
| `identifier`         | Any identifier token                       |
| `"keyword"`          | Exact keyword string (token kind: keyword) |
| `"symbol"`           | A quoted literal that the grammar's own vocabulary tokenizes as exactly one operator, symbol or delimiter token, matched by exact text, any length (so `"->"` and `"→"`), any script |
| `"$name:IDENTIFIER"` | Identifier captured into field `name`      |
| `"$n:NUMBER"`        | Number token captured into field `n`       |
| `"$s:STRING"`        | String token captured into field `s` (source text, quotes included) |
| `"string"`           | Any string token (kind wildcard)           |
| `"number"`           | Any numeric token (kind wildcard; supports `number?`; captures nothing; scores with the symbol weight) |
| `"Name:KIND"`        | Exact-text constraint over the named kind (in practice used with identifiers; typed forms validate the kind name) |
| `"$name:IDENTIFIER"` + `[[patterns.capture]]` | Captures a separator-joined path (`A.B.C`); the separator is author-supplied and matched by source-byte adjacency, so `::` works whether the tokenizer splits it or not |

`block` and `line` are not sequence elements: written in a `sequence`, they are plain keyword literals like any other word (declare them in `[keywords]`). Block structure comes from `[[patterns.extent]]` and `[[patterns.count]]` tables.

## Authoring rules (present tense)
- Operators are kinds like any other: a multi-character operator needs a kind that matches it (`operator = { choice = ["->", ...] }` or a `match` sequence); a `one_of` kind matches one code point per token. A quoted punctuation element, multi-character or non-ASCII included, matches when the vocabulary tokenizes it as one `operator`, `symbol` or `delimiter` token, by exact text, so sigil constructs anchor directly: `["&", "$callee:IDENTIFIER"]`, `["@", ...]`, `["?", ...]`.
- Kinds compete by match length, ties by vocabulary order: a kind written only with fragment references scores and matches exactly like its inlined spelling, and an extended grammar's new kinds precede inherited ones in ties. A pattern that captures a keyword-shaped token (`$name:word`) must come after the single-keyword patterns it would shadow.
- Patterns with identical sequences coexist. The shared trie terminal keeps every colliding pattern's event in grammar order and each competes as a candidate. Route matches with `position` and `[[patterns.constraints]]`, for example `position = "start"` on `function` so column-0 `foo(` is a definition and indented `bar(` a `call`, or lower one with `prior`.
- Captures are single-token unless a `[[patterns.capture]]` table is declared for the field (dotted paths such as `BeamApp.Processor.Manifest`, sigil suffixes such as `resolve_type!`).
- Declare `[comments]` for the language. Without it, the Preset's `[comments]` applies (see "The `c_family` Preset").
- An arity-qualified reference such as `["&", "$callee:IDENTIFIER", "/?", "number?"]` combines operator matching, `number` and optional elements; a same-type union of two shapes gives the same type, captures and region.

## Constraints: field reference
- `type`: currently only `"not"` (reject on match).
- `depth`: 0 = captured value, 1 = preceding token, 2..N = lookback window of the last N tokens. The lookback buffer is sized from the maximum depth across constraints.
- `field`: capture name; required when depth is 0, forbidden otherwise.
- `values`: non-empty list of strings.
- Constraints run in order after the `position` check and stop at the first rejection. The old `exclude` and `not_preceded_by` keys return `DeprecatedField`.

## Same-Type Union: engine notes
Union semantics are an engine property; the engine hardcodes no `type` names. `--alternatives` lists the losing competitors of a region on the winner (parse only; rejected on `query`, ignored by `--names-only`; output is unchanged when off). A union of a shorter and a longer alternative is correct because of one invariant in `src/parser/engine.zig`: while the automaton advances a match from a fixed `pattern_start` (state never returns to 0), buffering a terminal candidate does not flush the region or reset the state. The region flushes only at a true reset, a new independent match start, a post-buffer constraint rejection, or end of stream.

## Example: a line-oriented DSL (`tests/features/gherkin.toml`)
The grammar that parses the repository's `.feature` files. Points worth copying:
- `:` needs its own kind (`punct = { choice = [{ one_of = ":" }] }`). With a custom `[tokens]` vocabulary, input no kind claims advances one code point (or one maximal ill-formed subsequence) and yields no token.
- A `[tokens]` kind named like a Class (`string`, `number`, ...) takes that Class; name quoted kinds distinctly (the gherkin grammar calls its quoted kind `dq`).
- Declare every pattern literal (including `Feature`, `Given`, `And`) in `[keywords]`; `lasp check <grammar>` reports any literal that is not declared. An undeclared literal becomes a relaxed match with a lower score, and a shorter form can then beat a longer one. A test asserts every step scores the maximum.
- One pattern per step keyword, all sharing one `type`, so any keyword can lead any step form.
- Comments: `[comments] line = ["#"]`.
Load-time checks for the built-in kind name, the silently skipped input and the undeclared keyword are not implemented; they are tracked in `backlog.md` (grammar diagnostics).

## Complexity

Tokenization is one left-to-right pass. A match attempt allocates
nothing (fixed arrays sized by the instruction cap) and costs
O(bytes examined x live states), with live states bounded by the
255-instruction cap. Positions dispatch by first byte, so most
positions run at most one or two kind programs.

The shipped grammars and the Preset are linear: a counter test pins
`bytes_examined <= 16 * input length` for the Preset and every
shipped grammar (through its resolved vocabulary) on their fixtures.

The worst case is quadratic for a grammar-defined shape: a kind
whose match can scan far and then fail, e.g.
`{ match = [ { one_or_more = "a-z" }, "!" ] }` on a long lowercase
run with no `!`, when another kind then consumes the run one byte
at a time - each start position rescans the run (an adversarial
test pins `bytes_examined` between N^2/2 and N^2 + 2N for a run of
length N). The shipped grammars have no such kind. A static
lookahead check that would reject such kinds at load time is a
backlog item (not implemented).

## Authoring Best Practices
1. Keep patterns short: `"fn" IDENTIFIER "("` is ideal. Do not match full argument lists.
2. Start patterns with distinct keywords (`fn`, `class`, `import`) to avoid ambiguity.
3. Avoid `IDENTIFIER IDENTIFIER` sequences: they match too many unstructured contexts.
4. Focus on structural nodes: functions, classes, imports, calls, blocks. Skip expressions.
5. One grammar file per language, named `{language}.toml` in a `grammars/` directory.
6. Use `[[patterns.constraints]]` with the right `depth` to filter false positives: 0 for capture values, 1 for the preceding token, 2+ for a lookback window.
7. Use `?` for genuinely optional elements; proper prefixes can also emit partial events without making required elements optional.
