# Rattle: First Blood

We live in a very fast-paced world; LLMs write content at the speed of light. One prediction is that by the end of 2027, the amount of AI-generated content on the Internet will overtake all human-generated content in recorded history.

Of course, this directly touches my professional sphere cause I'm a software engineer...

Months ago the idea came to my mind: what if we have a parser that can parse without exhaustive prior knowledge of the language's grammar? 

<details>
<summary>What is "parsing"?</summary>

To a computer, source code is just a long string of characters. Parsing turns that string into a structured form.

First, a *tokenizer* (or *lexer*) splits the text into words, called tokens: `fn`, `add`, `(`, `a`, `:`, `i32`, ... It also classifies each token: a keyword, a name, a number, a string, or a comment.

Then a *parser* reads the tokens and recognizes the constructs they form: "this is a function called `add` with two parameters, and its body ends here", "this is a call to `print`". The rules it follows are the language's *grammar*.

A classic parser, like the one inside a compiler, needs the complete grammar and builds a full syntax tree for every file. If a bracket is missing or the code is in a language it doesn't know, it stops with an error. That strictness is right for a compiler, but you rarely need it to answer "where is this function, and who calls it?"
</details>

When I know any major programming language as a developer, I can also recognize similar patterns in other major languages. As well as guess what unfamiliar parts of code mean from the context. 
I've started to think about how I can achieve this in my mind, and formulated the main principle: Imperfection is OK and incompleteness matters. We should be able to define what we really know but still get the meaningful result even if it's not absolutely precise.

But wait, why do we need a parser at all? The LLM can consume any kind of text, process it, and return any kind of output. It's true. While we can make any text-to-text transformation, the more structured and formalized tools still exist; we still use jq to query JSONs, we still store data in CSV, we still use programs that consume output of the other programs.
Even if "we" are "my agent and me". So I can help the machine not to bloat context, keep answers sharp and questions clear, and I hope after the "Machines rose from the ashes of the nuclear fire," it counts me.

So let's get back to my ideas; I developed them further: If we can parse a file with not fully completed grammar, can we also parse an incomplete file? What is incompleteness? How can we measure it? Machines like numbers; can we express "similarity"? I almost never need a full parsed tree; usually I need only parts of it. When I check code coverage, I need only test definitions and names; when I investigate a slow database layer, I need SQL queries or ORM calls; when my program has DSLs, I probably want to parse DSL separately from the rest of the code. What if a file contains code in a different language? How can we parse a language that we have never seen before?

The last question is important in this story, and we see how a little bit later.

Of course, I'm not the first, and there are other solutions:
- [Island grammars](https://cms.simula.no/sites/default/files/publications/Simula.SE.509.pdf) (Leon Moonen, 2001): describe only the "islands" you care about and skip the "water" around them. The old academic answer to "parse what you know, ignore the rest".
- [Universal Ctags](https://github.com/universal-ctags/ctags): *tags*, an index of where each name is defined, for dozens of languages; each language has its own hand-written or regex-based parser.
- [tree-sitter](https://tree-sitter.github.io/tree-sitter/): fast, error-tolerant, full syntax trees, but every language needs a complete grammar compiled into a parser.
- [Comby](https://comby.dev/): structural search and replace for ~every language with lightweight templates; it knows brackets, strings and comments, not definitions.
- [Semgrep](https://docs.semgrep.dev/writing-rules/generic-pattern-matching) generic mode: pattern matching for languages it has no parser for.
- [Aider's repository map](https://aider.chat/docs/repomap.html): tags from tree-sitter, ranked with PageRank (the algorithm that ranks web pages by the links pointing to them, here applied to references between files), so an LLM sees the most important definitions first.


With this idea and these questions in mind, I've started to develop the tool that I called [LASP](https://github.com/couchemar/lasp) -- Language-Agnostic Structural Parser.

LASP is a tool that reads sources, reads simple grammar definitions, and returns a JSON of the parsed events.

An *event* is one construct LASP recognized: "a function called `add` starts here", "a call to `print` is here". LASP does not build a full syntax tree; it reports a flat stream of such events, each with its position in the file.

The main theme of LASP usage is that when an Agent is working on the codebase, it can write utility grammars to simplify routines.

A grammar is a TOML file (a simple configuration format). It is a list of *patterns*. A pattern is a sequence of tokens: a plain string such as `"fn"` matches that exact text, and `$name:IDENTIFIER` matches any identifier (a name) and *captures* it into a field called `name` of the event. These are two real patterns from LASP's own Zig grammar (`examples/grammars/zig.toml`):

```toml
[[patterns]]
type = "function"
sequence = ["fn", "$name:IDENTIFIER", "("]

[[patterns.extent]]   # where the body ends
field = "body_end"
open = "{"
close = "}"

[[patterns]]
type = "call"
sequence = ["$callee:IDENTIFIER", "("]
```

The first pattern says: `fn`, then a name, then `(` is a function. Its *extent* table says where the function's body is: from the first `{` after the match to the matching `}`, and the position of that `}` goes into a field `body_end`. The second pattern says: a name followed by `(` is a call, and the name is the `callee`.

That is enough to get events (`-g` names the grammar file, `-` reads the source from standard input, `--jsonl` prints one JSON object per line):

```bash
$ echo 'fn add(a: i32, b: i32) i32 { return a + b; }' | lasp parse - -g examples/grammars/zig.toml --jsonl
{ "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "name": "add", "body_end": 44 }
```

Every event has a type, a position (`start` and `end` are byte offsets of the matched tokens, `line` and `col` where they begin), a `confidence` between 0 and 1 that says how sure LASP is about the match, and the captured fields.

On top of that, there is a small query language, like jq but for code structure. A selector such as `call[callee="print"]` means "events of type `call` whose `callee` field is `print`"; `*` means any type. `--format` prints chosen fields instead of JSON, and `--names-only` prints only the names. The real Zig grammar distinguishes `function` from `pub_function` (Zig's public `pub fn`). On LASP's own sources:

```bash
# map a file without reading it
$ lasp parse src/cli/args.zig -g examples/grammars/zig.toml --node pub_function --names-only
path
helpText
formatCliError
...
parseArgs
parseArgsAlloc

# find a definition
$ lasp query '*[name="parseArgs"]' src/cli/args.zig -g examples/grammars/zig.toml --format '{line} {type} {name}'
366 pub_function parseArgs

# find call sites
$ lasp query 'call[callee="formatCliError"]' src/cli/args.zig -g examples/grammars/zig.toml --format '{line} {callee}'
140 formatCliError
142 formatCliError
...

# which function contains line 380?
$ lasp enclosing src/cli/args.zig 380 -g examples/grammars/zig.toml --format '{line} {type} {name}'
374 pub_function parseArgsAlloc
```

When the grammar does not know something, LASP does not fail. If only the beginning of a pattern matched (say `fn` and a name, but no `(`), it emits the event anyway and marks it `"partial": true`. If a match needed a guess (for example, a word the grammar expects to be a keyword appears where it is not declared as one), it lowers the `confidence`. Keep these two words in mind, *partial* and *confidence*; they are how the agent will learn the new languages later.

From the very beginning, I decided to use LASP actively in LASP's development, and I gradually created some tools using LASP for verification of the sources. For example:

circular dependencies, large arity, long body or big cyclomatic complexity, duplicate and near-duplicate functions, change impact (what are the collateral changes if I change this line), homebrewed repository map, and much more.

Each of them is a short script in `tools/` that runs LASP on LASP. A few words on what they measure: *arity* is the number of parameters of a function; *cyclomatic complexity* counts the decision points in a function (`if`, `while`, `for`, `and`, `or`, ...), so a higher number means more paths through the code; *near-duplicates* are functions with almost the same token shape; the *blast radius* of a function is everything that calls it, directly or through other functions. The *repository map* ranks files and definitions by how much the rest of the code refers to them, so an agent sees the central parts first, and it can search definitions by name or by a description in plain words.

Real runs on the current tree (output trimmed):

```bash
$ ./tools/import_cycles.sh "$(which lasp)"
== Import cycles ==
  (none)
== Most-imported modules ==
   43 src/grammar/loader.zig
   34 src/grammar/types.zig
   ...

$ ./tools/arity_report.sh "$(which lasp)"
== Widest parameter lists (>= 4 parameters) ==
  8 text src/parser/comment_run_index.zig:71
  6 scanFlags src/cli/args.zig:323
  ...

$ ./tools/complexity_report.sh "$(which lasp)"
== Most complex functions ==
  27 src/cli/args.zig:374 parseArgsAlloc
  24 src/parser/tokenizer.zig:64 tryMatchComment
  ...

$ ./tools/near_dups.sh "$(which lasp)"
== Near-duplicate functions ==
1.00  errorLineFormat src/cli/diagnostics.zig:12
      hintLineFormat src/cli/diagnostics.zig:23
  ...

# blast radius: who calls numericCompare, transitively?
$ ./tools/callers.sh --exclude-tests numericCompare src --grammar-dir examples/grammars
main.zig:279 selectQuery
main.zig:307 selectDirQuery
query/evaluator.zig:105 matchesCondition
query/evaluator.zig:18 evaluate
query/evaluator.zig:36 matchesFilter
query/evaluator_test_helpers.zig:133 runOne
callers of numericCompare: 6 name(s), 6 site(s)

# repository map: find code by description, not by name
$ ./tools/repomap.sh lasp search "innermost event covering a line" --top 3
src/regions/hints.zig:99 innermostSpans (pub_function) 0.0320
src/cli/enclosing.zig:69 innermost (pub_function) 0.0315
src/cli/enclosing.zig:79 containing (pub_function) 0.0303
```

The cycle check runs as a *gate*, a check that must pass before a change is accepted; the others are reports I read after a change. The repository map works on any git repository, and it knows nothing about Zig: everything language-specific comes from the grammars.

Tests are not the only safety net. Parts of LASP with complex decision logic are also verified formally. [Alloy](https://alloytools.org/) models describe structural rules: how bracket pairs nest, how grammar keys and CLI flags must relate, and which modules may import which. [Quint](https://quint-lang.org/) models describe logic that evolves step by step, such as how LASP decides which language each line of a file is written in (the `lasp regions` command, which appears again in the experiment). A *model* is a small, precise description of the rules, and a *model checker* explores every case up to a size limit, looking for a counterexample: a case where a rule is broken. The example cases the checkers produce (*solutions* for Alloy, *traces* for Quint) are checked into the repository and replayed against the real Zig code on every `zig build test`. This prevents the model and the code from quietly drifting apart. And yes, LASP finds the models too: a doc-comment marker such as `@alloy_model tests/alloy/cli_flags.als` ties a Zig file to its model, and a small tool reads those markers with LASP.

All of these tasks I can solve with the help of LASP itself. It helps me ensure that I'm moving in the right direction and have a strong basis.

Do you remember my last question?

"How can we parse language that we have never seen before?"

Until recently, I've never tried it out; it was only a hypothetical possibility.

But right now, as I start this article, we live in a fast-paced world in which, within the span of a week, two new hyped languages have been released:

1. [Rattle](https://github.com/anthropics/rattle) by Antropic, the creators of Claude
1. [Blood](https://github.com/anomalyco/blood) by Anomaly, the creators of OpenCode.

So I decided to conduct the experiment.

I opened my AI coding agent of choice and asked him:

> Now I have an interesting task for you. Recently two new languages have been released: rattle and blood. I think you don't know anything about them. There are the sources: ...
> Can we use LASP to find out something interesting about these languages?

The agent is [Kiro](https://kiro.dev/); the settings are Auto, so I don't know which models were used during the experiment, but this is completely not my point of interest.

# Behold! That is the machine harking!

The next is what the agent found in the code, with my comments in cursive.

The rules of the experiment: both repositories are read-only, all the work happens in a scratch directory, and the agent may read the READMEs only after it has formed its own picture from LASP output. Every fact below is either measured by a LASP command or marked as the agent's inference.

The sizes: Blood is 6,436 `.blood` files (4.5 M lines). Rattle is 7,643 `.rt` files (1.4 M lines) plus 41,355 `.antt` files (9.7 M lines). What `.antt` is, nobody knew yet.

## Step 1. Zero knowledge: no grammar at all

Without a grammar, LASP still has a built-in tokenizer. Its rules, the *built-in token profile*, describe a typical C-family language: identifiers, numbers, strings in `"..."` or `'...'`, comments starting with `//` or `#`, and symbols. `--tokens` prints the tokens instead of events, and `--token-text` adds each token's text:

```bash
$ lasp parse blood/std/uuid_tests.blood --tokens --token-text --jsonl | head -4
{ "type": "comment", ..., "line": 1, "text": "/// Regression tests for `std.Uuid.v7` pre-epoch timestamp handling ..." }
{ "type": "identifier", ..., "line": 2, "col": 0, "text": "namespace" }
{ "type": "identifier", ..., "line": 2, "col": 10, "text": "std" }
{ "type": "symbol", ..., "text": ";" }
```

The agent sampled a few dozen files per language and wrote a 20-line script that counts token texts and the first tokens of each line:

**Blood** (40 files)
- most frequent identifiers: `let`, `u64`, `mut`, `std`, `assert`
- most frequent line starts: `priv fn`, `test "..."`, `pub fn`, `priv const`, `namespace std`
- comments: `///` and `//`

**Rattle `.rt`** (50 files)
- most frequent identifiers: `self`, `let`, `fn`, `new`, `mut`, `old`, `use`, **`ensures`**
- most frequent line starts: `use crate`, **`ghost`**, `pub fn`, `pub struct`, `impl`
- comments: `///` and `//`

**`.antt`** (30 files)
- most frequent identifiers: `x`, `n`, `a`, `_`, `pub`, `use`, `from`, `mathlib`
- most frequent line starts: `from mathlib`, `use mathlib`, `pub mod`
- comments: almost none (spoiler: they start with `--`)

Even the wrong answers were useful. The built-in token profile treats `#` as a comment, so Blood's raw strings `#"..."#` (strings in which quotes and backslashes need no escaping) and Rattle's `#[attributes]` (annotations on declarations, as in Rust) showed up as "comments", and that is how the agent found them. In Rattle, 206 "strings" looked like `'s, T> {\n slice: &'`. These are Rust *lifetimes*, annotations such as `'a` or `'s` that start with a single quote and have no closing quote, so the tokenizer read everything up to the next `'` as one quoted string. That one becomes important in step 2.

Then the agent asked LASP which known language each one resembles. `lasp regions` classifies every line of a file with all *shipped grammars*, the example grammars that come with LASP. A line no grammar explains is `(unknown)`, a line several grammars explain equally well is `(ambiguous)`, and plain text is `(prose)`:

```
## blood                       ## rattle                     ## antt
(unknown)  51.7%               (unknown)  42.9%              (unknown)  84.1%
zig        27.8%               zig        42.1%              python      9.0%
(ambiguous) 8.3%               python      7.1%              (prose)     6.1%
python      6.2%               (prose)     2.5%
```

The agent's reading: Blood and Rattle are brace-and-`fn` languages (Zig is the closest shipped grammar; there is no Rust grammar in LASP). `.antt` resembles nothing; its 9 % "python" is lines like `from X use Y`, which look like `from X import Y`. An honest "I don't know" is also a result.

*At the moment of the experiment, the LASP repo holds grammars for C, Erlang, Java, Markdown, Python, Zig, Bash, CSS, JavaScript, TypeScript, HTML, JSON*

## Step 2. Bootstrapping the grammars

The agent wrote the first grammar for each language: 18 lines with three patterns, written here in short form: `fn $name (` (a function), `struct $name` (a structure) and `$callee (` (a call). Then it iterated: parse a sample, look at the partial and low-confidence events, change the grammar, parse again. LASP itself pointed at what was wrong.

**Blood**, six versions:

- **v1**: 18 lines: functions, structs, calls. *What pointed at the problem:* 58 partial events, e.g. `pub fn Blake2b.new() -> Blake2b {` matched only 2 of 3 tokens: names can be qualified.
- **v2**: qualified names (`Blake2b.new`), `pub`/`priv`, struct/enum/trait/layer/service/impl/namespace/test, argument count, body extent, doc comments. *What pointed at the problem:* 351 events with confidence 0.43, all of them `test "..."`: the pattern used `test` as a keyword, but `test` was not declared in the grammar's keyword list, so LASP matched it as a plain name with low confidence.
- **v3**: `test`, `const` keywords; generics `fn name<T>(`. *Result:* 0 partials, 0 low-confidence events on the sample.
- **v4**: token rules for raw strings `#"..."#`, raw identifiers `r#quote` (a keyword used as a name), character literals, numbers with type suffixes (`1_000i64`). *What pointed at the problem:* partial events in the whole repository showed `pub fn r#quote(`.
- **v5**: `layer $name : $service`, `fails { $error }`, `provide { $layer }`, `@attributes`. *Result:* new questions to ask.
- **v6**: qualified declaration names (`pub struct std.os.UnixPeer`), `needs { ... }`. *What pointed at the problem:* the repository map (step 3) was full of `namespace std;`.

The confidence signal looks like this:

```
{ "type": "test", ..., "line": 22, "confidence": 0.43, "col": 0, "name": "\"Uuid.v7 clamps pre-1970 ...\"", "body_end": 1184 }
```

**Rattle**, four versions. v1 gave 57 partials, all like `fn wrap<T>(&self, value: T) -> Box<T> {`: generic functions, where `<T>` comes between the name and `(`. v2 added generics, `use` paths, `impl`, `macro_rules!`, and the two strange words from step 1, `requires {` and `ensures {`. A check showed that only 128 of 394 line-leading `ensures` matched; v3 found the reason: contracts can be named, `ensures left { result.0 ≡ ... }`, and then 393 of 394 matched.

The best moment was v4. The full-repository run still had partial events in odd places: `requires` matched inside `self.own_clause("requires", None)`, a function inside the string `"...can't hold an `asm fn`'s machine code"`. Keywords were firing inside strings. The cause was the lifetimes from step 1: a `'a` opened a "string" that ran to the next `'`. From that point on, every real string was read inside out: the text between strings was taken as string content, and the content of real strings as code, until the end of the file. The fix was one line of TOML. The grammar extends LASP's built-in token profile, which defines a string as a choice of two reusable pieces, called *fragments*: `dq_span` reads from a `"` until the closing `"`, skipping `\"` (the `escape`), and `sq_span` does the same for `'`:

```toml
string  = { choice = [ { fragment = "dq_span" }, { fragment = "sq_span" } ] }
dq_span = [ "\"", { until = { close = "\"", escape = "\\" } } ]   # "double-quoted"
sq_span = [ "'",  { until = { close = "'",  escape = "\\" } } ]   # 'single-quoted'
```

The Rattle grammar overrides `string` so that only the double-quoted piece counts, and a lone `'` is no longer a string:

```toml
string = { fragment = "dq_span" }
```

Result: functions found went from 62,115 to 79,066 (+27 %), calls from 354k to 498k.

**`.antt`** needed `--` comments and Unicode. The built-in token profile silently drops non-ASCII bytes, so `idb = λ x. x` came out as `idb = x . x`. A token rule for operators (`→ ↦ × ≡ λ ∀ Σ Π`) and Greek letters in identifiers fixed it.

The final grammars are 275 (Blood), 193 (Rattle) and 174 (`.antt`) lines, and they now ship with LASP as examples in `examples/grammars/`. Most of those lines are repetition (the same extent, argument-count and doc-comment tables copied for `pub`, `priv` and plain functions); the real content is about 40 lines per language.

*At first glance, Blood and Rattle are Rust-like for me.*

## Step 3. What the code says

With the grammars in place, every LASP feature works on languages the agent had never seen before.

The agent parsed every file of both repositories and counted the events with a short script. The `types` lines below are those counts: how many events of each type the grammar found.

### Blood: services all the way down

```
types {'call': 2379411, 'priv_function': 93734, 'attribute': 49344, 'test': 41571, 'fails': 32828,
       'pub_function': 30966, 'provide': 23466, 'const': 20129, 'struct': 13254, 'enum': 7388, ...}
```

- **Services and layers are Blood's signature feature.** A *service* declares what some capability offers (the file system, the clock, standard input and output), and a *layer* is one implementation of a service, so the real file system and an in-memory one are two layers of the same service. The whole repository has 702 `service` declarations and 849 `layer X: Service` implementations. `std.sys.Fs` (the file system) alone has 134 implementations, `std.sys.Stdio` 59, `std.sys.Env` 51, `std.sys.Clock` 42. Functions declare the services they use with `needs { ... }` (18,896 times), and code swaps implementations with `provide { ... }` (23,466 times). The most provided layers are `std.os.Libc`, `std.sys.MemFs`, `std.sys.SystemFs` and `std.sim.SimDisk`: tests usually run against an in-memory or simulated file system. The README later confirmed it in words; LASP measured how much it is really used.
- **Checked errors everywhere:** 32,828 `fails { E }` clauses. A function declares in its signature which errors `E` it can fail with. The top error types are `Error`, `std.sys.IoError`, `blood.Unsupported`, `std.os.Errno`.
- **Testing culture:** 41,571 `test "..."` blocks, 99.7 % of them in separate `*_tests.blood` files.
- **Docs:** 55 % of `pub fn` and 30 % of `priv fn` have doc comments.
- **Attributes** (annotations on declarations, written `@name`): `@inline` 17k, `@derive` 13.7k, `@overflow` 8.6k, `@budget` 2.8k.
- **A SQLite written in Blood.** Counting calls per directory shows where the code is. The busiest directory is the compiler driver (`compiler/drive`, 167k calls); the second is `pkg/bsqlite` (132k calls), which, judging by its name, is a SQLite database engine written in Blood itself. Then come the UI library and the LLVM backend of the compiler. Nobody told the agent there was a database in the repository; the counts did.

Queries work as in any other language. The first one finds the functions that can fail with an `std.sys.IoError`; the second one asks which constructs contain line 25 (`--all` lists every enclosing event, not only the innermost). Source paths are relative to the languages' checkout, grammar paths to the LASP repository:

```bash
$ lasp query 'fails[error="std.sys.IoError"]' blood/std/uuid_tests.blood -g examples/grammars/blood.toml --format '{line} {error}'
9 std.sys.IoError
18 std.sys.IoError

$ lasp enclosing blood/std/uuid_tests.blood 25 -g examples/grammars/blood.toml --all --format '{line} {type} {name}'
22 test \"Uuid.v7 clamps pre-1970 negative timestamps to Unix epoch 0 instead of year 10889\"
25 call
```

### Rattle: Rust with proofs

```
types {'call': 497553, 'function': 60060, 'use': 51491, 'ensures': 43866, 'requires': 26287,
       'pub_function': 19006, 'struct': 6970, 'ghost': 6413, 'impl': 6277, ...}
```

- **44 % of all 79,066 Rattle functions carry formal contracts**, 70,153 clauses in total. A *contract* states what a function `requires` from its caller (a precondition) and what it `ensures` about its result (a postcondition), so that a verifier can prove the function correct. The record holders, `writer.rt finish` and `instances.rt instantiate`, have 17 clauses each. Contracts are often named: `exists`, `has`, `value`, `keeps`, `known`, `ready`. There are 6,413 `ghost` declarations (`ghost Value = ...`, `ghost decode = ...`). In verification languages, *ghost* code exists only for the proofs and does not run in the compiled program; the agent's reading is that Rattle uses the word the same way.
- **The control experiment:** the same grammar on 103 Rust files from the same repository finds 1,850 functions and **zero** contracts. Structurally, contracts are what separates Rattle from Rust.
- Doc comments: 25 % of functions, 33 % of `pub fn`.
- **Rattle is mostly its own compiler.** Of the 79,066 functions, 57,129 are in `compiler`, 11,862 in `library` (the standard library), 5,962 in `tests` and 2,257 in `third_party`. So the compiler is written in Rattle, and that is where nearly three quarters of the Rattle code is. The imports agree: the most common first word of a `use` path is `crate` (14,906 times, the current package), far ahead of `std` (2,382).

### `.antt`: a whole proof assistant inside

The 41k `.antt` files are not test snapshots. They are AnTT, a proof assistant: a language in which you write mathematical definitions and proofs that a computer checks. According to its README it is based on cubical type theory. The syntax looks like Agda, another proof assistant: a declaration `name : Type` followed by a definition `name = λ x. ...`, data types `data X : Type 0 where`, imports `from mathlib.Algebra... use a, b`. Most of the files are a port of mathlib, the large library of formalized mathematics of the Lean proof assistant; the rest are specifications of the Rattle compiler. The AnTT grammar found 1.29 M events: 674k imports, 135k signatures (`name : Type` declarations), 77k `abbrev` (short definitions), 12k `data`. Most declarations live in the compiler specs (112k), not in mathlib (35k), whose files are mostly import indexes: lists of what the library has on a topic. The model of the x86 processor alone has 14.5k declarations.

The AnTT grammar is not finished, and LASP says so. Of its 1.29 M events, 15,310 are partial. 10,249 of them stop at the same place: a signature that matched `pub` and a name but then found something the grammar does not expect, a parameter list such as `pub f (x : A) : B`. The partial events already name the next pattern to add. This is the principle from the beginning, "imperfection is OK", with a number attached: the grammar is useful now, and it tells you exactly what to do next.

### Polyglot repositories

The same CLI parsed Blood's 111 C files (UI hosts for Linux, Windows and Android) with LASP's shipped C grammar, and Rattle's 2,057 Rust bootstrap files with the new Rattle grammar, with zero partial events.

### The repository map

The repository map from the first part ran on both, with nothing but the new grammars:

```
std/sim/fs.blood
  2830: fn sync(fd: std.os.Fd, how: std.os.SyncMode) fails { std.sys.IoError } {
std/sys/fs.blood
  195: fn sync(fd: std.os.Fd, how: std.os.SyncMode) fails { std.sys.IoError };
std/test/memfs.blood
  142: fn read_into(path: str, mut into: std.bytes.Bytes) fails { std.sys.IoError } { ... }
```

The top of Blood's standard library map is the file-system service and its three implementations: declared in `sys/fs`, simulated in `sim/fs`, in-memory in `test/memfs`.

Search by description uses a small *embedding model*: it turns a piece of text into a list of numbers so that texts with similar meaning get similar numbers. The model is static (a fixed table of word vectors, 64 MB) and runs locally, without any service:

- `"parse a json document"` → `std/json/doc.blood:412 Doc.parse`
- `"sleep for a duration"` → `std/sim/env.blood sleep`, `std/test/layers.blood sleep`, `std/rt/det.blood DetSchedCore.sleep_until`: the simulated, test and deterministic-scheduler versions of the Clock service
- In Rattle: `"allocate a vector buffer"` → `vec/buffer.rt allocate_in`; `"sort a slice in place"` → `slice/sort.rt Sort`, `heap_sort`

The map also attaches *labels*. The *reference graph* connects a file to every file whose definitions it mentions; files that refer to each other a lot form a cluster, and the cluster is named after the words that occur most in its definition names. These cluster labels read like a table of contents of Blood's standard library: `cluster:ed-fe-25519`, `cluster:cc-gcm-aes`, `cluster:fse-huff-zstd`, `cluster:inflate-zlib-deflate`, `cluster:det-sched-trace`, `cluster:json-pull-writer`. Ed25519, AES-GCM, zstd, zlib, a deterministic scheduler, a JSON parser, all written in Blood.

On Rattle, the same labels did not work. One cluster, `cluster:crate-from-fmt`, swallowed 18,995 of the items, so it says nothing about any of them. The agent's guess at the reason is the names: Rattle's library, like Rust's, reuses the same short names everywhere (`new`, `from`, `fmt`, `len`), and the map connects files by names alone, so almost every file looks connected to almost every other. Clusters need distinct names to separate; Blood has them, Rattle does not.

## Step 4. The two languages side by side

This comparison is the agent's inference from the numbers above.

**Syntax family**
- Blood: C/Rust braces, `fn`, `let mut`, `?`, `@attr`, qualified names in declarations (`fn Blake2b.new`).
- Rattle: almost unchanged Rust surface (`impl`, `use crate::`, `#[...]`, `macro_rules!`, lifetimes).

**Distinctive constructs**
- Blood: `service`, `layer X: S`, `provide`, `needs` (side effects such as file access go through services that the caller provides), `fails { E }`, `test "..."`.
- Rattle: `requires`, `ensures [label]`, `ghost`; contract bodies in another language (AnTT) with Unicode mathematics.

**Visibility**
- Blood: explicit `priv` and `pub` on everything.
- Rattle: Rust-style, private by default.

**Where the effort goes**
- Blood: tests: 41.5k tests, swappable services, simulated disk and clock.
- Rattle: proofs: 44 % of functions have contracts, 9.7 M lines of AnTT.

**Paradigm hint**
- Blood: an imperative systems language with checked effects and errors.
- Rattle: an imperative systems language plus a proof layer in a dependently typed language (types can depend on values, which is what lets a type express a theorem).

## Numbers and limits

Speed is not the problem: 4.5 M lines of Blood in about 2.7 minutes and 1.4 M lines of Rattle in 35 seconds, on one core, writing JSON for every call event (593 MB of JSON lines for Blood).

Memory is. `lasp parse-dir` keeps the whole output in memory until the end: 5.6 GB on Blood, and on the 41k `.antt` files it was killed at 5.3 GB without writing a byte (a loop of single-file `lasp parse` calls worked). The repository map needed a scope of about 1,000 files on Rattle.

The experiment also found real bugs and gaps, each now in LASP's backlog with a small reproduction:

- a pattern that starts with an exact word (`symbol $name`) can be silently hidden by an earlier pattern that starts with a capture (`$name :`);
- a function's extent stops at the first `{...}`, so `fn f() requires {...} { body }` and `fn f() fails { E } { body }` report the contract clause as the body;
- commas inside `<...>` generics are counted as arguments;
- the default tokenizer drops non-ASCII bytes, and LASP can write invalid UTF-8 into JSON strings;
- grammars repeat the same tables for `pub`, `priv` and plain variants;
- a list such as `provide { A, B }` captures only the first item.

LASP is pre-release, and this is exactly what pre-release is for.

*Memory consumption is as expected because, at this stage of development, I don't look into it. The others look like bugs I missed.*

# Results

As a result of the experiment, we find that with the help of LASP, the agent can handle a completely unknown codebase in a new language and extract facts about the codebase without a full read of the code.
Now I see what improvements LASP needs, and that the main basis is strong enough to handle this kind of task.
What about Rattle and Blood? The languages may have potential, but for now I'll stick with more mature solutions.

