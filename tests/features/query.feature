Feature: query results
  Scenario: JSON result for a type selector
    When I run "query pub_function tests/fixtures/sample.zig -g examples/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "pub_function", "start": 29, "end": 40, "line": 3, "confidence": 1.00, "col": 0, "name": "add", "body_end": 81 } ] }
      """

  # --node on a single file keeps its effect: it filters the events before the selector runs.
  Scenario: node filter on a single file narrows the events before the selector
    When I run "query call tests/fixtures/sample.zig -g examples/grammars/zig.toml --node pub_function --names-only"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: node filter on a single file keeps matching events
    When I run "query call tests/fixtures/sample.zig -g examples/grammars/zig.toml --node call --names-only"
    Then the exit code is 0
    And stdout is "import\n"
    And stderr is empty
  Scenario: names-only result
    When I run "query pub_function tests/fixtures/sample.zig -g examples/grammars/zig.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      """

  Scenario: selector with no match prints an empty events array
    When I run "query function tests/fixtures/sample.zig -g examples/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """

  Scenario: invalid selector fails with a message
    When I run "query pub_function[ tests/fixtures/sample.zig -g examples/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: missing field name in attribute condition"

  Scenario: type selector with the fixture grammar
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: wildcard with a confidence threshold keeps every event
    When I run "query *[confidence>0.5] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }, { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: names-only with the fixture grammar prints plain text
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      """
    And stderr is empty

  Scenario: stdin payload with the fixture grammar
    When I run "query function - -g tests/fixtures/grammars/zig.toml" with stdin:
      """
      fn add(a: i32, b: i32) i32 {
          return a + b;
      }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: unknown type prints an empty events object ending in one newline
    When I run "query nosuchtype tests/fixtures/sample.zig -g examples/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: equality selector returns the matching event
    When I run "query function[name=\"add\"] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty
  Scenario: equality selector with a nonexistent name prints an empty events array
    When I run "query function[name=\"nonexistent\"] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: partial field excludes partial events
    When I run "query *[partial!=\"true\"] - -g examples/grammars/zig.toml" with stdin:
      """
      fn add
      fn sub()
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 7, "end": 14, "line": 2, "confidence": 1.00, "col": 0, "unclosed": true, "name": "sub", "body_end": 16 } ] }
      """
    And stderr is empty
  Scenario: partial field selects partial events
    When I run "query *[partial=\"true\"] - -g examples/grammars/zig.toml" with stdin:
      """
      fn add
      fn sub()
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "partial": true, "matched": 2, "total": 3, "unclosed": true, "name": "add", "body_end": 16 } ] }
      """
    And stderr is empty
  Scenario: stdin query over the committed Erlang grammar is one line ending in one newline
    Given the grammar "tests/fixtures/grammars_dir/erlang.toml"
    When I run "query function - -g tests/fixtures/grammars_dir/erlang.toml" with stdin:
      """
      foo() -> 1.
      """
    Then the exit code is 0
    And stdout is "{ \"events\": [ { \"type\": \"function\", \"start\": 0, \"end\": 4, \"line\": 1, \"confidence\": 1.00, \"col\": 0 } ] }\n"
    And stderr is empty

  Scenario: a line less-than condition selects the function above the threshold
    When I run "query function[line<50] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: a closed line range selects the function inside it
    When I run "query function[line>=1][line<=10] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: a line greater-than condition is not silently empty
    When I run "query function[line>2] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: a column greater-than condition selects the indented function
    When I run "query function[col>0] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: a start greater-equal condition selects the function
    When I run "query function[start>=0] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: an end less-equal condition selects the function
    When I run "query function[end<=100] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: an empty line range selects nothing and still exits 0
    When I run "query function[line>=100][line<=0] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty

  Scenario: a quoted value against a position field excludes with equality
    When I run "query function[line=\"3\"] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty

  Scenario: a quoted value against a position field is included by inequality
    When I run "query function[line!=\"3\"] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: confidence greater-equal includes the exact boundary
    When I run "query *[confidence>=1] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }, { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty

  Scenario: confidence less-than excludes the exact boundary
    When I run "query *[confidence<1] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty

  Scenario: a non-numeric value after an ordering operator is an error
    When I run "query function[line<abc] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid numeric value\n"

  Scenario: an invalid operator lists every operator that exists
    When I run "query function[line~3] tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid operator, expected '=', '!=', '>', '>=', '<', '<=', '~=', '^=', or '$='\n"
  Scenario: numeric equality never matches a string capture
    When I run "query val[n=2] - -g tests/fixtures/grammars/number_capture.toml" with stdin:
      """
      val 2 val 3 val 2.0
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: numeric inequality includes every string capture
    When I run "query val[n!=2] - -g tests/fixtures/grammars/number_capture.toml" with stdin:
      """
      val 2 val 3 val 2.0
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "val", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "n": "2" }, { "type": "val", "start": 6, "end": 11, "line": 1, "confidence": 1.00, "col": 6, "n": "3" }, { "type": "val", "start": 12, "end": 19, "line": 1, "confidence": 1.00, "col": 12, "n": "2.0" } ] }
      """
    And stderr is empty

  Scenario: a directory query filters every matching file
    When I run "query function tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty

  Scenario: a directory query with --jsonl writes one record per event
    When I run "query function tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.py", "grammar": "python.toml", "language": "python", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty

  Scenario: a directory query with no match is an empty array
    When I run "query function[line>99] tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout is:
      """
      []
      """
    And stderr is empty

  Scenario: a directory query applies --node before evaluation
    When I run "query function tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --node function"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty

  Scenario: a file matched by two grammars lists both entries
    When I run "query function tests/fixtures/dir_order --grammar-dir tests/fixtures/grammars_multi_dir --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "Z.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "Z.erl", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty

  Scenario: a directory query with no matching file prints the empty array and a hint
    When I run "query function tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_noext_dir"
    Then the exit code is 0
    And stdout is:
      """
      []
      """
    And stderr is "hint: no file under tests/fixtures/dir_sample matches the extensions of any grammar; grammars without [language] extensions never match in directory mode\n"
  Scenario: a directory query that matches files but finds nothing has no hint
    When I run "query nosuchtype tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout is:
      """
      []
      """
    And stderr is empty
  Scenario: --names-only is rejected for a directory target
    When I run "query function tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only is not supported when the target is a directory\n"

  Scenario: -g is rejected for a directory target
    When I run "query function tests/fixtures/dir_sample -g examples/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --grammar/-g is not supported when the target is a directory; use --grammar-dir\n"

  Scenario: a missing directory keeps the single-file error
    When I run "query function tests/fixtures/nope_dir -g examples/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/nope_dir\nerror: failed to read file: tests/fixtures/nope_dir\n"

  Scenario: a directory query uses a default grammar from .lasp/grammars
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "query function ."
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty

  Scenario: query field prints a capture value
    When I run "query call tests/fixtures/sample.zig -g examples/grammars/zig.toml --field callee"
    Then the exit code is 0
    And stdout is "import\n"

  Scenario: query format prints type and capture
    When I run "query call tests/fixtures/sample.zig -g examples/grammars/zig.toml --format {type}:{callee}"
    Then the exit code is 0
    And stdout is "call:import\n"

  Scenario: query field with no matching event prints nothing
    When I run "query function tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is empty

  Scenario: type is a selector field
    When I run "query *[type=\"call\"] tests/fixtures/sample.zig -g examples/grammars/zig.toml --field callee"
    Then the exit code is 0
    And stdout is "import\n"

  Scenario: directory query format prints file and line
    When I run "query * tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --format {file}:{line}"
    Then the exit code is 0
    And stdout is:
      """
      a.erl:1
      b.py:1
      sub/c.erl:1
      """
  # Review follow-ups (failing first). Finding 1: matched and total are selector fields.
  Scenario: matched selects a partial event
    When I run "query *[matched=3] tests/fixtures/partial_field.txt -g tests/fixtures/grammars/partial_field.toml --field name"
    Then the exit code is 0
    And stdout is "add\n"
    And stderr is empty
  Scenario: total compares numerically on a partial event
    When I run "query *[total>3] tests/fixtures/partial_field.txt -g tests/fixtures/grammars/partial_field.toml --field name"
    Then the exit code is 0
    And stdout is "add\n"
    And stderr is empty
  Scenario: matched excludes a full event
    When I run "query *[matched=3] tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  # Finding 2: the type field compares case-insensitively, like the type selector.
  Scenario: type equality ignores case
    When I run "query pub_function[type=\"Pub_Function\"] tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is "add\n"
    And stderr is empty
  Scenario: type inequality ignores case
    When I run "query pub_function[type!=\"PUB_FUNCTION\"] tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: type substring ignores case
    When I run "query *[type~=\"PUB_\"] tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is "add\n"
    And stderr is empty
  # `type` is a reserved field name, so no capture can shadow the event type.
  Scenario: a grammar with a capture named type does not load
    When I run "query *[type=\"Foo\"] - -g tests/fixtures/grammars/type_capture.toml --field type" with stdin:
      """
      fn Foo
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid capture name 'type': reserved for an event field: tests/fixtures/grammars/type_capture.toml\n"

  Scenario: -g with --grammar-dir is a usage error
    When I run "query function tests/fixtures/sample.zig -g examples/grammars/zig.toml --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: -g/--grammar and --grammar-dir are mutually exclusive\n"

  Scenario: a file target with --grammar-dir runs the explicit set
    When I run "query function tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_multi_dir --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "tests/fixtures/sample.zig", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13 }
      { "file": "tests/fixtures/sample.zig", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 }
      { "file": "tests/fixtures/sample.zig", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13 }
      { "file": "tests/fixtures/sample.zig", "grammar": "erlang2.toml", "language": "erlang", "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 }
      """
    And stderr is empty

  Scenario: unclosed selects an unclosed event
    When I run "query *[unclosed=\"true\"] tests/fixtures/extent_unclosed_sample.txt -g tests/fixtures/grammars/extent_brace.toml --field type"
    Then the exit code is 0
    And stdout is "function\n"

  Scenario: pattern selects the event of one pattern
    When I run "query *[pattern=1] tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --field name"
    Then the exit code is 0
    And stdout is "alpha\n"

  Scenario: pattern prints the pattern index
    When I run "query * tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --field pattern"
    Then the exit code is 0
    And stdout is "1\n0\n2\n"

  Scenario: pattern greater-than selects the later patterns
    When I run "query *[pattern>0] tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --field name"
    Then the exit code is 0
    And stdout is "alpha\n"

  Scenario: pattern is available in a format template
    When I run "query * tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --format {type}:{pattern}"
    Then the exit code is 0
    And stdout is "decl:1\ndecl:0\ncall:2\n"

  Scenario: provenance writes the pattern index in single-file query JSON
    When I run "query * tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --provenance"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "pattern": 1, "col": 0, "name": "alpha" }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "pattern": 0, "col": 0, "name": "beta" }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "pattern": 2, "col": 0, "callee": "gamma" } ] }
      """

  Scenario: provenance writes the pattern index in single-file query jsonl
    When I run "query * tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --provenance --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "pattern": 1, "col": 0, "name": "alpha" }
      { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "pattern": 0, "col": 0, "name": "beta" }
      { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "pattern": 2, "col": 0, "callee": "gamma" }
      """

  Scenario: provenance writes the pattern index in single-file query with several grammars
    When I run "query * tests/fixtures/union_sample.txt --grammar-dir tests/fixtures/grammars_dir --provenance"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 3, "end": 10, "line": 1, "confidence": 1.00, "pattern": 0, "col": 3 } ] }, { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "events": [] } ]
      """

  Scenario: provenance writes the pattern index in directory query JSON
    When I run "query * tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --provenance"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0 } ] } ]
      """

  # Engine overlapping-starts (F1): query sees the inner match found after rewind.
  Scenario: query finds bx inside a failed overlapping attempt (F1)
    When I run "query bx - -g tests/fixtures/grammars/overlap_abc_bx.toml" with stdin:
      """
      a b x
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "bx", "start": 2, "end": 5, "line": 1, "confidence": 1.00, "col": 2 } ] }
      """
    And stderr is empty
  Scenario: query selects an event by a capture named block_end
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$block_end:IDENTIFIER", "("]
      """
    When I run "query function[block_end=\"a\"] - -g grammar.toml --jsonl" with stdin:
      """
      fn a(x)
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 0.56, "col": 0, "block_end": "a" }
      """
    And stderr is empty

  Scenario: a selector field name is UTF-8 text ending at its operator
    Given a file "names.toml" with:
      """
      [[patterns]]
      type = "функция"
      sequence = ["fn", "$имя:IDENTIFIER", "("]
      [keywords]
      function = ["fn"]
      """
    When I run "query функция[имя=\"foo\"] - -g names.toml --format {type}:{имя}" with stdin:
      """
      fn foo(
      fn bar(
      """
    Then the exit code is 0
    And stdout is:
      """
      функция:foo
      """
    And stderr is empty

  Scenario: a UTF-8 selector field name ends at the substring and negation operators
    Given a file "names.toml" with:
      """
      [[patterns]]
      type = "f"
      sequence = ["fn", "$имя:IDENTIFIER", "("]
      [keywords]
      function = ["fn"]
      """
    When I run "query f[имя~=\"o\"][имя^=\"f\"][имя$=\"o\"][имя!=\"bar\"] - -g names.toml --format {имя}" with stdin:
      """
      fn foo(
      fn bar(
      """
    Then the exit code is 0
    And stdout is:
      """
      foo
      """
    And stderr is empty

  Scenario: a UTF-8 selector field name ends at the numeric operators
    Given a file "names.toml" with:
      """
      [[patterns]]
      type = "f"
      sequence = ["fn", "$имя:NUMBER", "("]
      [keywords]
      function = ["fn"]
      """
    When I run "query f[имя>1][имя>=2][имя<9][имя<=8] - -g names.toml --format {имя}" with stdin:
      """
      fn 1(
      fn 5(
      """
    Then the exit code is 0
    And stdout is:
      """
      5
      """
    And stderr is empty

  Scenario: a UTF-8 selector field name ends at the closing bracket
    Given a file "names.toml" with:
      """
      [[patterns]]
      type = "f"
      sequence = ["fn", "$имя:IDENTIFIER", "("]
      """
    When I run "query f[имя] - -g names.toml" with stdin:
      """
      fn foo(
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: missing or invalid operator in attribute condition\n"

  Scenario: a selector field name may hold any text before its operator and an unknown one selects nothing
    Given a file "names.toml" with:
      """
      [[patterns]]
      type = "f"
      sequence = ["fn", "$имя:IDENTIFIER", "("]
      """
    When I run "query f[a-b=\"x\"] - -g names.toml" with stdin:
      """
      fn foo(
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
