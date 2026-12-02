Feature: query results
  Scenario: JSON result for a type selector
    When I run "query pub_function tests/fixtures/sample.zig -g examples/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "pub_function", "start": 29, "end": 40, "line": 3, "confidence": 1.00, "col": 0, "name": "add" } ] }
      """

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
      { "events": [ { "type": "function", "start": 7, "end": 14, "line": 2, "confidence": 1.00, "col": 0, "name": "sub" } ] }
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
      { "events": [ { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "partial": true, "matched": 2, "total": 3, "name": "add" } ] }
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
