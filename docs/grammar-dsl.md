# Grammar DSL Reference

Grammar files define the structural patterns LASP detects. They load at runtime: a new language needs only a new TOML grammar, not a recompile. All grammars are TOML.

`AGENT_USAGE.md` ("Writing a Grammar") is the tracked authoring reference and covers the basics with examples: `[language]`, same-type unions, `position`, `[[patterns.constraints]]`, optional elements, `[weights]`, `[comments]`, `[tokens]`, the sequence-element table, `[[patterns.capture]]`, `[[patterns.extent]]` and `prior`. This file keeps the details it lacks.

## Language Section
`name` is the optional **language association**: an opaque, non-empty string compared byte-for-byte (several grammars of one language share it; absence means an independent candidate; `""` is `EmptyLanguageName`). The grammar's identity is its file basename, emitted as `grammar`. `extensions` selects which files a grammar applies to in directory-driven modes (`parse-dir --grammar-dir` and the default `.lasp/grammars` search): the basename must end with the extension (`".erl"` matches `foo.erl` and `sub/bar.erl`; the dot-less form is the broader suffix). Absent or empty means the grammar matches no files in these modes. Each entry must be a non-empty string; anything else is `InvalidExtensionsList`.

## Keywords and Patterns
```toml
[keywords]
function = ["fn"]
struct = ["struct"]
```
Keywords are injected into the tokenizer's keyword table at runtime.

Each `[[patterns]]` entry has `type` (the emitted event kind) and `sequence` (ordered token matchers: quoted strings are keywords or punctuation, `"identifier"` is any identifier token). The parenthesized capture form `$field:KIND(sep=...)` is removed (`ParenthesizedCaptureParam`); use `[[patterns.capture]]` tables.

Reserved names: a capture or count/extent `field` named like a key the serializer writes itself (`reserved_event_keys` in `src/grammar/types.zig`) is `ReservedCaptureName`/`ReservedFieldName`; the list is in `AGENT_USAGE.md` ("Reserved field names").

## Partial matches
Partial matching is on by default, with no grammar key. Rules and JSON fields (`partial`, `matched`, `total`) are in `AGENT_USAGE.md` ("Partial structural events"). Extra details:
- `query` resolves `partial` to `"true"` on a partial event (`*[partial="true"]`, `*[partial!="true"]`), and `--alternatives` marks a partial loser with `"partial": true` after `confidence`.
- Full candidates outrank partial candidates; confidence, match length and grammar order break ties within each class.
- Patterns that start with a capture never produce partials; start with a literal word if the truncated prefix should be reported.

## Capture modifier tables (`[[patterns.capture]]`)
`field` must name a capture declared in `sequence` (`UnknownCaptureField`); one table per field (`DuplicateCaptureField`); at least one of `separator`/`suffix`, each 1-8 bytes (`InvalidCaptureTable`). The capture joins separator-separated tokens and strips trailing `suffix` characters.

## Count tables (`[[patterns.count]]`)
Counts top-level `separator` tokens between a balanced `open`/`close` pair that follows the matched region:
```toml
[[patterns.count]]
field = "args"
open = "("
close = ")"
separator = ","
```
- The emitted `field` is an integer: a bare JSON number, usable in numeric conditions (`[args>1]`).
- Validation: `field`/`open`/`close`/`separator` are required, non-empty, 1-8 bytes (`InvalidCountTable`); at most 16 tables per pattern (`TooManyCountTables`); the field must not collide with a capture or earlier count field (`DuplicateCountField`).
- Semantics: forward-only depth-balanced scan from the first `open` at or after the match; counts depth-1 `separator` tokens only; an empty region gives 0; an unclosed region counts to EOF; a closed region gives separators + 1.

## Extent tables (`[[patterns.extent]]`)
Syntax and modes are in `AGENT_USAGE.md`. Details: balanced mode shares the count scan (`balancedScan`); the extent is one more integer field appended after the count fields (order `[counts..., extent]`); at most one table per pattern; nine dedicated `GrammarError` variants cover load-time validation. `terminator_capture` names a capture of the pattern and is exclusive with `terminator`; the engine indexes each distinct captured delimiter once per parse. `[[patterns.embed]]` (`label`, `from`) requires an extent and feeds region hints; it never changes parse output. Scans are forward-only, never rewind and never touch the main token index, so nested matches inside the body still emit. Not supported: until-next mode, parent/child containment, multi-clause grouping (see `backlog.md`).

## Blocks Section
```toml
[blocks]
open = "{"
close = "}"
```
or `indentation = true` for indentation-based languages. Empty-string delimiters are treated as absent.

## Comments Section
Syntax is in `AGENT_USAGE.md`. Rules not repeated there:
- Longest match wins when prefixes overlap (`-` vs `--`).
- Empty strings are treated as absent (as in `[blocks]`); `block_open` without `block_close` is `UnpairedBlockDelimiter`.
- Comment recognition runs before string tokenization, so a `'` inside a `%` comment does not open a spurious string.
- Omitting the section gives the C-style default (`line = ["//", "#"]`, block `/* */`).

## Tokens Section (`[tokens]`)
`AGENT_USAGE.md` shows the three recognizers. Full rules:

| Recognizer | TOML shape | Matches |
|------------|-------------|---------|
| `char_class_run` | `{ char_class_run = { start = "...", continue = "..." } }` | A greedy run: one `start` char, then any number of `continue` chars (defaults to `start`). Char-set specs support literals and inclusive ASCII ranges: `a-zA-Z0-9_` |
| `number_run` | `{ number_run = { start = "0-9", continue = "0-9", fraction = ".", exponent = "eE" } }` | Like `char_class_run`, then an optional one-byte `fraction` and a second run of `continue` chars. The fraction byte is taken only when a `continue` char follows it, so `1.5` is one token and a form-ending `1.` is `1` + `.`. One fraction at most. `fraction` must be exactly one byte (`InvalidNumberFraction`). An optional `exponent` is a char-set spec (see Char-set specs): any byte in the set is the marker, followed by an optional sign and a run of `continue` chars. The exponent sign is `+` or `-` (fixed, not configurable). The marker is taken only when a `continue` char follows it (after the optional sign), so `1.5e-2` and `1.0E3` are one token and `1e` is `1` + `e`. An empty or malformed `exponent` spec is `InvalidCharSet` |
| `delimited_span` | `{ delimited_span = { open = "'", close = "'", escape = "\\" } }` | A span from `open` to `close`; optional single-char `escape` skips the next byte; an unclosed span extends to EOF |
| `literal_set` | `{ literal_set = ["->", "=>"] }` | Longest matching literal; each member non-empty |

Declaration order is matching priority: at each position the first kind whose recognizer matches wins. A kind is referenced by name: bare (`ident`), exact text (`foo:ident`) or typed capture (`$field:ident`). Matching compares the token's vocabulary id, so custom kinds are distinct from the built-in ones.

### Char-set specs
`start`, `continue` and a `number_run` `exponent` share one spec syntax (one parser, `SpecItems`):
- Ranges (`a-z`) are inclusive, ASCII-only, low-to-high.
- `-` is literal as the first or last byte or when escaped as `\-`; elsewhere it is the range operator.
- `\\` is a literal backslash. Any other `\` use (a trailing lone `\`, or `\x`) is a grammar error.
- Escaped bytes are valid range endpoints (`\--z` is `-..z`, `\\-a` is `\..a`).
- Specs are byte-based. Non-ASCII bytes are accepted only as single literals (matched byte by byte); a range with a non-ASCII endpoint (`Ѐ-ӿ`, `a-é`) is rejected. UTF-8 code-point ranges are tracked in `backlog.md`.
- `x-?` is an ordinary range (`x..?`); write `x\-?` for the three literals.
- In TOML basic strings, double the backslash: `continue = "a-zA-Z0-9_\\-"` gives `a-zA-Z0-9_\-`.
- Every violation is `InvalidCharSet`.

### Rules and notes
- Validation errors: duplicate kind name (TOML itself rejects duplicate keys), empty kind name, zero or multiple recognizers, empty char-class start set, invalid char set, empty span open/close, empty literal set or member.
- `[keywords]` stays a keyword overlay: identifier-run kinds whose text is in the keyword table emit keyword-kind tokens, and relaxed-keyword matching still applies.
- Built-in kind names (`identifier`, `keyword`, `number`, `string`, `operator`, `symbol`, `delimiter`) keep their default semantics. Unknown names with a `char_class_run`/`delimited_span` recognizer behave like identifiers; `literal_set` kinds behave like symbols, so punctuation literals keep working.
- Every `number_run` kind is a `number` token whatever its name, so `"number"` and `$n:NUMBER` match it. Other custom kinds behave like identifiers or symbols as above.
- Not implemented: sigil-prefix and numeric-base recognizers (additive `Recognizer` arms or options; see `backlog.md`).
- A grammar with `[tokens]` fully defines its token language; without it the built-in C-family profile applies.

## Resemblance (`--resemble`)
Behavior and output are in `AGENT_USAGE.md`. Scoring: membership = 0.5 × first-char start-set membership + 0.5 × fraction of remaining bytes in the continue set; the floor is 0.5; ties go to the earlier-declared kind. Only `char_class_run` kinds contribute an axis; `number_run` is excluded on purpose (its shape is not a plain start/continue run, so the membership score would misrepresent it).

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
| `"symbol"`           | Exact punctuation character: operator, symbol or delimiter |
| `"$name:IDENTIFIER"` | Identifier captured into field `name`      |
| `"$n:NUMBER"`        | Number token captured into field `n`       |
| `"$s:STRING"`        | String token captured into field `s` (source text, quotes included) |
| `"string"`           | Any string token (kind wildcard)           |
| `"number"`           | Any numeric token (kind wildcard; supports `number?`; captures nothing; scores with the symbol weight) |
| `"Name:KIND"`        | Exact-text constraint over the named kind (in practice used with identifiers; typed forms validate the kind name) |
| `"$name:IDENTIFIER"` + `[[patterns.capture]]` | Captures a separator-joined path (`A.B.C`); the separator is author-supplied and matched by source-byte adjacency, so `::` works whether the tokenizer splits it or not |
| `block`              | `{}` or indentation block                  |
| `line`               | Tokens until newline                       |

## Authoring rules (present tense)
- Operator tokens match single characters only: the tokenizer emits one `operator` token per operator character, so a multi-character literal like `"->"` compiles but never matches. A quoted punctuation element matches `operator`, `symbol` and `delimiter` tokens by exact text, so sigil constructs anchor directly: `["&", "$callee:IDENTIFIER"]`, `["@", ...]`, `["?", ...]`.
- In a `[tokens]` grammar, a pattern that captures a keyword-shaped token (`$name:word`) must come after the single-keyword patterns it would shadow.
- Patterns with identical sequences coexist. The shared trie terminal keeps every colliding pattern's event in grammar order and each competes as a candidate. Route matches with `position` and `[[patterns.constraints]]`, for example `position = "start"` on `function` so column-0 `foo(` is a definition and indented `bar(` a `call`, or lower one with `prior`.
- Captures are single-token unless a `[[patterns.capture]]` table is declared for the field (dotted paths such as `BeamApp.Processor.Manifest`, sigil suffixes such as `resolve_type!`).
- Declare `[comments]` for the language. Without it, C-style `//`, `#`, `/* */` apply.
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
- Declare the `docstring` span (`"""`...`"""`) before the plain quoted string kind, because the first recognizer that matches wins.
- `:` needs its own kind (`punct = { literal_set = [":"] }`). With a custom `[tokens]` vocabulary, a byte no recognizer claims is skipped silently.
- Custom kind names must not be built-in names. A `[tokens]` kind called `string` is shadowed by the built-in, so `$path:string` never matches; the grammar calls its quoted kind `dq`.
- Declare every pattern literal (including `Feature`, `Given`, `And`) in `[keywords]`. An undeclared literal becomes a relaxed match with a lower score, and a shorter form can then beat a longer one. A test asserts every step scores 1.00.
- One pattern per step keyword, all sharing one `type`, so any keyword can lead any step form.
- Comments: `[comments] line = ["#"]`.
Load-time checks for the built-in kind name, the silently skipped byte and the undeclared keyword are not implemented; they are tracked in `backlog.md` (grammar diagnostics).

## Authoring Best Practices
1. Keep patterns short: `"fn" IDENTIFIER "("` is ideal. Do not match full argument lists.
2. Start patterns with distinct keywords (`fn`, `class`, `import`) to avoid ambiguity.
3. Avoid `IDENTIFIER IDENTIFIER` sequences: they match too many unstructured contexts.
4. Focus on structural nodes: functions, classes, imports, calls, blocks. Skip expressions.
5. One grammar file per language, named `{language}.toml` in a `grammars/` directory.
6. Use `[[patterns.constraints]]` with the right `depth` to filter false positives: 0 for capture values, 1 for the preceding token, 2+ for a lookback window.
7. Use `?` for genuinely optional elements; proper prefixes can also emit partial events without making required elements optional.
