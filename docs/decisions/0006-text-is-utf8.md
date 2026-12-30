---
id: ADR-0006
status: accepted
date: 2026-12-30
decided_by: user
enforced_by:
  - src/utf8_test.zig (all scalar values, ill-formed prefixes, maximal subparts, requireAscii)
  - src/output/json_escape_test.zig (escape cases, UTF-8 validity, round-trip property)
  - src/grammar/token_parts_test.zig (lowered program accepts encode(cp) iff the set contains cp)
  - src/grammar/program_equality_test.zig (ASCII-only grammars and the Preset keep their programs)
  - src/cli/diagnostics_test.zig (the NotAscii row)
  - tests/features/parse.feature, grammar-features.feature, grammar-errors.feature
---
# Text is UTF-8; ASCII is an explicit downgrade

## Context
LASP read bytes and defined "a character" nowhere. The JSON writer copied cut multibyte
characters (invalid UTF-8 in JSON), char sets could not hold a non-ASCII member, and ASCII or
byte-shaped second rules sat beside the UTF-8 one: byte-based resemblance, a second lead-byte
formula, a one-byte skip of unclaimed input, a printer split at 0x80, punctuation literals
limited to one ASCII byte. ASCII is a subset of UTF-8; a rule over code points covers it.

## Decision
1. **UTF-8 is the default text model everywhere**: source text, grammar strings, query and
   template text, every output framing. A code point is decoded in one place, `src/utf8.zig`.
   ASCII is the 1-byte case, never a separate path.
2. **ASCII applies only as an explicit downgrade**: a place that needs it is listed in the
   docs as an ASCII vocabulary: DSL syntax characters, selector operators, template braces, the
   Preset's identifier and digit sets, inline whitespace (space, tab) and the LF line end, the
   ASCII case fold of `type`, numerals, flag and command names. The enum-valued grammar keys
   (`role`, `position`, `nest`, the `embed` source, `extends`, class names) are checked in one
   place, `utf8.requireAscii`, with one error (`NotAscii`) and one `diagnostics.zig` row saying
   the value must be ASCII and naming the first non-ASCII byte offset. No site has its own
   `< 0x80` test or message.
3. **Byte offsets are addresses, not text.** `start`, `end`, `region_end` and integer fields
   stay byte positions, and `col` is a byte column: an address like `start` and `end`, not text.
   Consumers that need a code-point column convert.
4. **A char set is a set of code points**: one sorted range list, lowered once to byte
   sequences (1-byte sequences coalesced, so ASCII sets compile to the same program). First
   bytes, resemblance and the printer read the code-point set. Unclaimed input advances one
   code point.
5. **Names are UTF-8.** Kind, fragment, capture, field, pattern-type, bracket and comment-kind
   names are the text up to their syntax character; one name rule is shared by the grammar
   loader, `--format` and the query parser.
6. **JSON output is always valid UTF-8.** `writeJsonEscaped` (behind `writeJsonString` and
   `formatResolvedValue`) copies well-formed sequences and writes `\ufffd` for each maximal
   ill-formed subsequence; a real U+FFFD passes through. JSON control-byte escapes are JSON's
   rule, not a downgrade. `--names-only` and `--format` literals stay raw text lines. Original
   bytes stay reachable through `start`/`end`.

## Rejected alternatives
- ASCII by default with UTF-8 opt-in: the common case needs a request and a second code path.
- Per-site ad hoc ASCII checks: the downgrade is invisible, messages drift, sites cannot be found.
- A UTF-8-aware recognizer: variable-length set instructions, larger blast radius.
- Two set representations (ASCII class plus ranges): a second semantics for ASCII.
- JSON: raw U+FFFD bytes (indistinguishable from a source U+FFFD), `\u00XX` per bad byte
  (reads as another character), failing the run (one bad byte must not stop `parse-dir`).

## Consequences
- Every JSON framing is valid UTF-8; ill-formed bytes lose their value in JSON, not their offsets.
- Grammars may use any script in sets, ranges and names; ASCII-only sets compile unchanged.
- Resemblance scores of non-ASCII classes change.
- ASCII requirements are visible in code (one call) and docs (one list).
- Delimiter limits count bytes; a non-ASCII delimiter fits fewer characters.
- Preset identifiers stay ASCII: a non-ASCII letter is unclaimed until a grammar fragment declares it.
- Normalization, Unicode case folding and general categories stay out of scope. Limits (delimiter,
  prefix and name caps) are counted in bytes and every message says bytes.
