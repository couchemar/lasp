# Quint models of the region rules

Quint models of three decision rules of `lasp regions`: the winner rule
(`outcome.classify`), smoothing (`outcome.smoothSegmented`) and the sliding
class count (`window.ClassWindow.advance`), and of the engine's confidence
floor / partial rule (`floor.qnt`). Each model draws random inputs, writes them
into an ITF trace, and `zig build test` replays the checked-in traces against
the real code. The models also carry laws (`check_` values), Mutants and
Witnesses. Run everything inside `nix develop`.

| File | Content |
|---|---|
| `regions_common.qnt` | shared import: types, exact arithmetic, well-formedness helpers; no law and no check row of its own |
| `classify.qnt` | winner rule, its Mutants, input generator |
| `relations.qnt` | winner-rule laws over two runs |
| `smooth.qnt` | smoothing laws |
| `classwindow.qnt` | sliding class count |
| `floor.qnt` | confidence floor, partial rule, selection; floor Mutants and Witnesses |
| `witnesses.qnt` | `witness_` questions |
| `traces/<model>/` | checked-in traces replayed by the Zig tests |

Commands (reports, not gates; `zig build test` is the gate and never needs Quint):

```bash
./tools/quint_check.sh                      # properties, Mutants, Witnesses, bounded verify
./tools/quint_traces.sh --check             # do the checked-in traces still match the models?
./tools/quint_witness.sh <model> <witness>  # one example for one Witness
./tools/quint_check.sh --only classify.qnt#check_classHintFactor  # the rows of one invariant
./tools/models.sh run src/regions/window.zig::advance --only quint  # the models a declaration names
```

The row list lives in `tools/quint_check.sh` (`ROWS`): one row per line at
column 0; `#` lines are comments. `tools/models.py` reads it with
`tools/grammars/quint_rows.toml`.

## Asking a "why" question: Witnesses

A Witness answers "can this happen, and what does it look like?" with a
concrete example.

1. Write the condition you want to see, for example "a candidate covers at least
   5/8 of the line and the line is still unknown".
2. Negate it as a value named `witness_<name>`. The value must be false exactly in
   the states that answer the question. Put the question and a `// Source:` line
   above it (see `witnesses.qnt`).
3. Run it:
   ```bash
   quint run tests/quint/witnesses.qnt --step step --invariant witness_<name> \
     --max-samples 10000 --max-steps 10 --seed 1
   ```
   or `./tools/quint_witness.sh tests/quint/witnesses.qnt witness_<name> [seed]`,
   which prints the last state as text. A violation means an example was found.
4. Read the last state of the trace: it is the example. With `quint run` add
   `--out-itf <file>` to keep the trace. Write it to a temporary directory, never
   to `tests/quint/traces/` (that directory is replayed by the tests and is under
   the size cap below).

Reading the result:

- "No violation" / "no example in N samples" is not a proof that no example
  exists. It means random search found none. Try another `--seed`, more
  `--max-samples`, or widen the generator.
- `quint verify tests/quint/<model>.qnt --invariant witness_<name> --max-steps <n>`
  searches exhaustively up to the step bound and small domains. It finds an
  example if one exists in the bound, but it is slow on these models (the
  `classwindow` verify row of `tools/quint_check.sh` currently prints `SKIP` at
  60 s). Run it from a temporary directory: `quint verify` writes `_apalache-out`.
- For a smaller example, lower the generator bounds (the constants in
  `regions_common.qnt`, such as `maxCands` and `denomValues`, and `maxContent` in
  `classify.qnt`) and rerun.
  Neither a smaller bound nor `verify` yields a global minimum; "smallest" in a
  Witness means one unit edit, not the smallest input.
- A Witness is an example, not a Property. It is never named `check_` and a
  Witness that finds nothing is a failed check in `tools/quint_check.sh`: fix the
  question or widen the generator, and say which in the notes. Do not turn a
  Witness into a property.

`tools/quint_witness.sh` exit codes: 0 an example was printed, or none was found
(the message says it does not prove none exists); 2 usage or tool failure (a name
that does not start with `witness_` or is not in the model, missing `quint` or
`python3`, a `quint` failure without a verdict).

## Property-source rule

Every `check_` value and every Witness has a `// Source:` line that names a
requirement clause, a docs/backlog.md entry or a recorded user decision, never a source
line of the code (`src/...` or `*.zig:NN`). A Property is derived from the
intent. A Reference_Function (the model's own rule) may follow the code's
structure, because the Zig replay compares it with the code. A Property copied
from the code would pass for the same reason the code is wrong.

## Finding protocol

A violated Property, or a model that disagrees with the code in the replay, is a
Finding. Stop. Record the input, both outputs and the clause in the notes, and
ask which is wrong, the code or the expectation. Do not edit expected data,
weaken a Property or drop a case to make a run pass. A Finding that is a code bug
gets a failing unit test first.

## Trace size cap

The checked-in traces under `traces/` stay within the cap in `tools/caps.inc`
(`QUINT_TRACES_CAP`), so diffs stay small and the replay stays fast. Current
usage is printed by `./tools/quint_traces.sh --check` (last line) and by
`./tools/gates.sh --only caps`; this README states no usage number. Witness
traces never go there. Regenerate traces with `tools/quint_traces.sh`; the
seeds and sizes are the table at its top.
