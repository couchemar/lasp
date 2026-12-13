Feature: enclosing lookup
  Scenario: a body line with --node function returns the enclosing function
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --node function"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "outer", "body_end": 84 } ] }
      """
    And stderr is empty

  Scenario: a nested call line returns the inner call without --node
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" } ] }
      """
    And stderr is empty

  Scenario: the closing brace line returns the function
    When I run "enclosing tests/fixtures/enclosing/nested.zig 6 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "outer", "body_end": 84 } ] }
      """
    And stderr is empty

  Scenario: the line just after a region ends has no containing event
    When I run "enclosing tests/fixtures/enclosing/nested.zig 7 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty

  Scenario: --all lists the containing events outermost first
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --all"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "outer", "body_end": 84 }, { "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" } ] }
      """
    And stderr is empty

  Scenario: --names-only prints the captured name
    When I run "enclosing tests/fixtures/enclosing/nested.zig 1 -g tests/fixtures/grammars/zig_extent.toml --names-only"
    Then the exit code is 0
    And stdout is "outer\n"
    And stderr is empty

  Scenario: --jsonl prints one event per line
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --jsonl"
    Then the exit code is 0
    And stdout is "{ \"type\": \"call\", \"start\": 53, \"end\": 59, \"line\": 3, \"confidence\": 1.00, \"col\": 15, \"callee\": \"inner\" }\n"
    And stderr is empty

  Scenario: --jsonl with an empty result prints zero bytes
    When I run "enclosing tests/fixtures/enclosing/nested.zig 7 -g tests/fixtures/grammars/zig_extent.toml --jsonl"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty

  Scenario: stdin source with -g
    When I run "enclosing - 2 -g tests/fixtures/grammars/zig_extent.toml" with stdin:
      """
      fn a() {
        b();
      }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 11, "end": 13, "line": 2, "confidence": 1.00, "col": 2, "callee": "b" } ] }
      """
    And stderr is empty

  Scenario: a grammar without an extent table covers only the header
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g examples/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "block_start": 36, "callee": "inner" } ] }
      """
    And stderr is empty

  Scenario: a default grammar from .lasp/grammars resolves without -g
    Given the working directory "tests/fixtures/cwd/enclosing_default"
    When I run "enclosing ../../enclosing/nested.zig 3"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" } ] }
      """
    And stderr is empty

  Scenario: line zero is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig 0 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid line '0', expected a positive integer\n"

  Scenario: a non-integer line is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig abc -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid line 'abc', expected a positive integer\n"

  Scenario: a negative line is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig -1 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid line '-1', expected a positive integer\n"

  Scenario: a line past the end of the file is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig 9 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: line 9 is past the end of the file (8 lines)\n"

  Scenario: empty stdin has no lines
    When I run "enclosing - 1 -g tests/fixtures/grammars/zig_extent.toml" with stdin:
      """
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: line 1 is past the end of the file (0 lines)\n"

  Scenario: a missing source file reports the parse error
    When I run "enclosing tests/fixtures/nope.zig 1 -g tests/fixtures/grammars/zig_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/nope.zig\nerror: failed to read file: tests/fixtures/nope.zig\n"

  Scenario: a missing grammar reports the parse error
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/nope.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/grammars/nope.toml\nerror: failed to read grammar file: tests/fixtures/grammars/nope.toml\n"

  Scenario: no resolvable grammar is an error
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: enclosing command requires --grammar/-g flag\n"

  Scenario: a missing line argument is an error
    When I run "enclosing tests/fixtures/enclosing/nested.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: enclosing command requires a line number\n"

  Scenario: --alternatives is rejected as on query
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is supported on the parse command only\n"

  Scenario: --resemble is rejected as on query
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --resemble"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --resemble is supported on the parse command only\n"

  Scenario: --jsonl with --names-only is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl and --names-only are mutually exclusive\n"

  Scenario: --node without a value is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --node"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node requires a value\n"

  Scenario: an unknown flag is rejected
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -g tests/fixtures/grammars/zig_extent.toml --bogus"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"

  Scenario: enclosing help lists the usage and the empty-result rule
    When I run "enclosing --help"
    Then the exit code is 0
    And stdout contains "lasp enclosing <file|-> <line>"
    And stdout contains "No containing event is an empty result with exit code 0."
    And stderr is empty

  Scenario: enclosing help lists --names-only in the flags
    When I run "enclosing --help"
    Then the exit code is 0
    And stdout contains "      --names-only         Print the first capture of each event, one per line\n"
    And stderr is empty
  Scenario: enclosing --help prints the rendered help
    When I run "enclosing --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp enclosing - find the innermost structural event covering a line

      Usage:
        lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]

      Arguments:
        <file|->  Source file path, or '-' to read from standard input
        <line>    1-based line number

      Flags:
        -g, --grammar <path>     Grammar TOML file; --grammar-dir or a matching default grammar can replace it
            --grammar-dir <dir>  Grammar directory: every grammar runs on a file; on a directory, only those matching by extension
        -n, --node <type>        Consider only events of this type (case-insensitive)
            --all                Print every containing event, outermost first
            --names-only         Print the first capture of each event, one per line
            --jsonl              Emit NDJSON (one JSON value per line)
            --field <name>       Print one field value per event (e.g. --field callee)
            --format <template>  Print one line per event from a template (e.g. {line} {name})
            --provenance         Emit the pattern index as "pattern": N in JSON

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit

      No containing event is an empty result with exit code 0.
      """
    And stderr is empty
  Scenario: enclosing --help omits the rejected annotation flags
    When I run "enclosing --help"
    Then the exit code is 0
    And stdout does not contain "--alternatives"
    And stdout does not contain "--resemble"
    And stderr is empty

  Scenario: -h prints the enclosing help
    When I run "enclosing -h"
    Then the exit code is 0
    And stdout contains "lasp enclosing <file|-> <line>"
    And stderr is empty

  Scenario: help with --jsonl is rejected as on parse
    When I run "enclosing tests/fixtures/enclosing/nested.zig 3 -h --jsonl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl is only supported on parse, parse-dir, and query commands\n"

  Scenario: several default grammars give one entry per grammar
    Given the working directory "tests/fixtures/cwd/enclosing_multi"
    When I run "enclosing ../../enclosing/nested.zig 3"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "../../enclosing/nested.zig", "grammar": "a.toml", "language": "zig", "events": [ { "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" } ] }, { "file": "../../enclosing/nested.zig", "grammar": "b.toml", "language": "zig", "events": [ { "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" } ] } ]
      """
    And stderr is empty

  Scenario: several default grammars flatten under --jsonl
    Given the working directory "tests/fixtures/cwd/enclosing_multi"
    When I run "enclosing ../../enclosing/nested.zig 3 --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "../../enclosing/nested.zig", "grammar": "a.toml", "language": "zig", "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" }
      { "file": "../../enclosing/nested.zig", "grammar": "b.toml", "language": "zig", "type": "call", "start": 53, "end": 59, "line": 3, "confidence": 1.00, "col": 15, "callee": "inner" }
      """
    And stderr is empty

  Scenario: several default grammars reject --names-only
    Given the working directory "tests/fixtures/cwd/enclosing_multi"
    When I run "enclosing ../../enclosing/nested.zig 3 --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only requires a single grammar (pass -g/--grammar)\n"

  Scenario: enclosing field prints the innermost capture
    When I run "enclosing tests/fixtures/sample.zig 5 -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is "add\n"

  Scenario: enclosing format with --all prints outermost first
    When I run "enclosing tests/fixtures/sample.zig 3 -g examples/grammars/zig.toml --all --format {line}:{name}"
    Then the exit code is 0
    And stdout is "3:add\n"

  Scenario: enclosing with no containing event prints nothing
    When I run "enclosing tests/fixtures/sample.zig 2 -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is empty

  Scenario: enclosing with --grammar-dir ranks per grammar
    When I run "enclosing tests/fixtures/sample.zig 3 --grammar-dir tests/fixtures/grammars_one_dir"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 } ] }
      """
    And stderr is empty

  Scenario: enclosing with --grammar-dir over several grammars gives one entry per grammar
    When I run "enclosing tests/fixtures/sample.zig 3 --grammar-dir tests/fixtures/grammars_multi_dir"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "tests/fixtures/sample.zig", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 } ] }, { "file": "tests/fixtures/sample.zig", "grammar": "erlang2.toml", "language": "erlang", "events": [ { "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 } ] } ]
      """
    And stderr is empty

  Scenario: -g with --grammar-dir is a usage error
    When I run "enclosing tests/fixtures/sample.zig 3 -g examples/grammars/zig.toml --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: -g/--grammar and --grammar-dir are mutually exclusive\n"
  Scenario: provenance writes the pattern index of the enclosing event
    When I run "enclosing tests/fixtures/union_sample.txt 1 -g tests/fixtures/grammars/union.toml --provenance"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "pattern": 1, "col": 0, "name": "alpha" } ] }
      """
    And stderr is empty