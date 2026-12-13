# LASP: design philosophy and capabilities

## Design Philosophy
- **CLI-first**: zero integration friction. Any agent or script can run `lasp parse file`. No server, no protocol.
- **Composable**: pipe-friendly output that works with `jq`, shell scripts and agent tool chains.
- **Query, not just parse**: the goal is structural queries over code, not only emitting events.
- **Better access > more parsing**: do not add parsing features for their own sake; add better ways to use what is already parsed.
- **Implicit over explicit**: LASP must work with incomplete grammars, unknown languages and mixed-language files. Prefer mechanisms that infer structure (partial events, relaxed keywords, resemblance, coverage) over ones that require the author to declare it; explicit declarations are optional hints, never prerequisites.
## Docs stay current
- `README.md` (short, user-facing: overview, quick start, minimal grammar, example output, confidence, partial code, architecture in brief, layout) and `AGENT_USAGE.md` (full reference) are updated in the same change that makes them wrong. Every README command and output must run and match the current binary. Each spec's documentation task names the README sections it touches, or states that none are affected (rule in `AGENTS.md` Conventions).

## Capabilities (details in README.md, AGENT_USAGE.md, CHANGELOG.md)
- Commands: `parse`, `parse-dir`, `query`, `enclosing`; stdin via `-`; `--node`, `--names-only`, `--field`, `--format`, `--jsonl`
- Grammar-driven patterns: position, constraints, typed and multi-token captures, optional elements, same-type unions
- `[tokens]` grammar-defined token vocabulary and `[comments]` configuration
- Integer fields: `[[patterns.count]]` and `[[patterns.extent]]`, numeric-queryable
- Structural query selectors with comparison and substring operators and position fields
- Confidence scoring: relaxed keywords, per-pattern `prior`, `--alternatives`, partial events, advisory `--resemble`
- Default grammars from `.lasp/grammars`; `parse-dir` and directory `query`
- `lasp enclosing`: innermost event covering a line
- Executable `.feature` scenarios pinning CLI behavior
