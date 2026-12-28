# Rattle: First Blood

We live in a very fast-paced world; LLMs write content at the speed of light. One prediction is that by the end of 2027, the amount of AI-generated content on the Internet will overtake all human-generated content in recorded history.

Of course, this directly touches my professional sphere cause I'm a software engineer...

Months ago the idea came to my mind: what if we have a parser that can parse without exhaustive prior knowledge of the language's grammar? 
When I know any major programming language as a developer, I can also recognize similar patterns in other major languages. As well as guess what unfamiliar parts of code mean from the context. 
I've started to think about how I can achieve this in my mind, and formulated the main principle: Imperfection is OK and incompleteness matters. We should be able to define what we really know but still get the meaningful result even if it's not absolutely precise.

But wait, why do we need a parser at all? The LLM can consume any kind of text, process it, and return any kind of output. It's true. While we can make any text-to-text transformation, the more structured and formalized tools still exist; we still use jq to query JSONs, we still store data in CSV, we still use programs that consume output of the other programs.
Even if "we" are "my agent and me". So I can help the machine not to bloat context, keep answers sharp and questions clear, and I hope after the "Machines rose from the ashes of the nuclear fire," it counts me.

So let's get back to my ideas; I developed them further: If we can parse a file with not fully completed grammar, can we also parse an incomplete file? What is incompleteness? How can we measure it? Machines like numbers; can we express "similarity"? I almost never need a full parsed tree; usually I need only parts of it. When I check code coverage, I need only test definitions and names; when I investigate a slow database layer, I need SQL queries or ORM calls; when my program has DSLs, I probably want to parse DSL separately from the rest of the code. What if a file contains code in a different language? How can we parse a language that we have never seen before?

The last question is important in this story, and we see how a little bit later.

Of course, I'm not the first, and there are other solutions:
- [Island grammars](https://cms.simula.no/sites/default/files/publications/Simula.SE.509.pdf) (Leon Moonen, 2001): describe only the "islands" you care about and skip the "water" around them. The old academic answer to "parse what you know, ignore the rest".
- [Universal Ctags](https://github.com/universal-ctags/ctags): definition tags for dozens of languages, each one a hand-written or regex-based parser.
- [tree-sitter](https://tree-sitter.github.io/tree-sitter/): fast, error-tolerant, full syntax trees, but every language needs a complete grammar compiled into a parser.
- [Comby](https://comby.dev/): structural search and replace for ~every language with lightweight templates; it knows brackets, strings and comments, not definitions.
- [Semgrep](https://docs.semgrep.dev/writing-rules/generic-pattern-matching) generic mode: pattern matching for languages it has no parser for.
- [Aider's repository map](https://aider.chat/docs/repomap.html): tree-sitter tags plus PageRank, so an LLM sees the most important definitions first.


With this idea and these questions in mind, I've started to develop the tool that I called [LASP](https://github.com/couchemar/lasp) -- Language-Agnostic Structural Parser.

LASP is a tool that reads sources, reads simple grammar definitions, and returns a JSON of the parsed events.

The main theme of LASP usage is that when an Agent is working on the codebase, it can write utility grammars to simplify routines.

A grammar is a TOML file. A pattern is a sequence of tokens; `$name:IDENTIFIER` captures a token into a field. These are two real patterns from LASP's own Zig grammar (`examples/grammars/zig.toml`):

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

That is enough to get events:

```bash
$ echo 'fn add(a: i32, b: i32) i32 { return a + b; }' | lasp parse - -g examples/grammars/zig.toml --jsonl
{ "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "name": "add", "body_end": 44 }
```

Every event has a type, a position, a `confidence` and the captured fields. On top of that, there is a small query language, like jq but for code structure. On LASP's own sources:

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

When the grammar does not know something, LASP does not fail: it emits `"partial": true` events and lowers the `confidence`. Keep these two words in mind; they are how the agent will learn the new languages later.

From the very beginning, I decided to use LASP actively in LASP's development, and I gradually created some tools using LASP for verification of the sources. For example:

circular dependencies, large arity, long body or big cyclomatic complexity, duplicate and near-duplicate functions, change impact (what are the collateral changes if I change this line), homebrewed repository map, and much more.

Each of them is a short script in `tools/` that runs LASP on LASP. Real runs on the current tree (output trimmed):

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

The cycle check runs as a gate on every change; the others are reports I read after a change. The repository map works on any git repository, and it knows nothing about Zig: everything language-specific comes from the grammars.

All of these tasks I can solve with the help of LASP itself. It helps me ensure that I'm moving in the right direction and have a strong basis.

Do you remember my last question?

"How can we parse language that we have never seen before?"

Until recently, I've never tried it out; it was only a hypothetical possibility.

But right now, as I start this article, we live in a fast-paced world in which, within the span of a week, two new hyped languages have been released:

1. [Rattle](https://github.com/anthropics/rattle) by Antropics, the createors of Claude
1. [Blood](https://github.com/anomalyco/blood) by Anomaly, the creators of OpenCode.

So I decided to conduct the experiment.

I opened my AI coding agent of choice and asked him:

> Now I have an interesting task for you. Recently two new languages have been released: rattle and blood. I think you don't know anything about them. There are the sources: ...
> Can we use LASP to find out something interesting about these languages?

The agent is [Kiro](https://kiro.dev/); the settings are Auto, so I don't know which models were used during the experiment, but this is completely not my point of interest.



