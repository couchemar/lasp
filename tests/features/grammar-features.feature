Feature: grammar features end to end
  Scenario: count tables emit integer fields
    When I run "parse tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "fn", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "n": "add", "args": 3 }, { "type": "fn", "start": 19, "end": 27, "line": 2, "confidence": 1.00, "col": 0, "n": "empty", "args": 0 }, { "type": "fn", "start": 33, "end": 39, "line": 3, "confidence": 1.00, "col": 0, "n": "one", "args": 1 } ] }
      """
    And stderr is empty
  Scenario: numeric query on a count field
    When I run "query fn[args>1] tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "fn", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "n": "add", "args": 3 } ] }
      """
    And stderr is empty
  Scenario: names-only on a count field query prints names not counts
    When I run "query fn[args>0] tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      one
      """
    And stderr is empty
  Scenario: brace extent emits a bare integer body field
    When I run "parse tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0, "n": "foo", "body": 37 }, { "type": "function", "start": 38, "end": 51, "line": 4, "confidence": 1.00, "col": 0, "n": "bar", "body": 55 } ] }
      """
    And stderr is empty
  Scenario: terminator extent at column 0
    When I run "parse tests/fixtures/extent_terminator_sample.txt -g tests/fixtures/grammars/extent_terminator.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "clause", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "region": 22 }, { "type": "clause", "start": 23, "end": 28, "line": 5, "confidence": 1.00, "col": 0, "region": 36 } ] }
      """
    And stderr is empty
  Scenario: numeric query on an extent field
    When I run "query function[body>50] tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 38, "end": 51, "line": 4, "confidence": 1.00, "col": 0, "n": "bar", "body": 55 } ] }
      """
    And stderr is empty
  Scenario: same-type pattern union emits one primary per construct
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha" }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "col": 0, "name": "beta" }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "col": 0, "callee": "gamma" } ] }
      """
    And stderr is empty
  Scenario: number primitive emits events with full confidence
    When I run "parse tests/fixtures/number_sample.txt -g tests/fixtures/grammars/number.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "num", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0 }, { "type": "decl", "start": 3, "end": 6, "line": 2, "confidence": 1.00, "col": 0, "name": "x" } ] }
      """
    And stderr is empty
  Scenario: alternatives flag attaches alternatives to each event
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha", "alternatives": [ { "type": "decl", "confidence": 1.00, "name": "alpha" } ] }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "col": 0, "name": "beta", "alternatives": [] }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "col": 0, "callee": "gamma", "alternatives": [] } ] }
      """
    And stderr is empty
  Scenario: without the alternatives flag no alternatives key appears
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha" }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "col": 0, "name": "beta" }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "col": 0, "callee": "gamma" } ] }
      """
  Scenario: query rejects the alternatives flag
    When I run "query decl tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "--alternatives is supported on the parse command only"
  Scenario: alternatives flag leaves names-only output unchanged
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --names-only --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      alpha
      beta
      gamma
      """
    And stderr is empty
  Scenario: names-only without the alternatives flag
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      alpha
      beta
      gamma
      """
    And stderr is empty
  Scenario: typed captures and the string wildcard emit values
    When I run "parse tests/fixtures/typed_sample.txt -g tests/fixtures/grammars/typed.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "msg", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "s": "\"hello\"" }, { "type": "num", "start": 8, "end": 10, "line": 2, "confidence": 1.00, "col": 0, "n": "42" }, { "type": "msg", "start": 11, "end": 16, "line": 3, "confidence": 1.00, "col": 0, "s": "\"key\"" } ] }
      """
    And stderr is empty
  Scenario: erlang tokens grammar detects a call
    When I run "parse tests/fixtures/sample.erl -g examples/grammars/erlang_tokens.toml --node call"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 1, "end": 15, "line": 1, "confidence": 1.00, "col": 1 } ] }
      """
    And stderr is empty
  Scenario: erlang tokens grammar reads a quoted atom as one quoted event
    When I run "parse - -g examples/grammars/erlang_tokens.toml" with stdin:
      """
      'hello'
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "quoted", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: forth tokens grammar detects a definition
    When I run "parse - -g examples/grammars/forth_tokens.toml" with stdin:
      """
      : double ;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "definition", "start": 0, "end": 8, "line": 1, "confidence": 1.00, "col": 0, "name": "double" } ] }
      """
    And stderr is empty
  Scenario: resemble surfaces number resemblance alternatives
    When I run "parse tests/fixtures/resemblance_sample.txt -g tests/fixtures/grammars/resemblance.toml --resemble"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "literal", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0, "alternatives": [ { "type": "number", "confidence": 0.83, "source": "resemblance", "resembled_kind": "number", "membership": 0.83 } ] }, { "type": "literal", "start": 5, "end": 9, "line": 1, "confidence": 1.00, "col": 5, "alternatives": [ { "type": "number", "confidence": 0.83, "source": "resemblance", "resembled_kind": "number", "membership": 0.83 } ] }, { "type": "num", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "col": 10, "alternatives": [ { "type": "number", "confidence": 1.00, "source": "resemblance", "resembled_kind": "number", "membership": 1.00 } ] } ] }
      """
    And stderr is empty
  Scenario: without resemble the resemblance fixture has no alternatives or source
    When I run "parse tests/fixtures/resemblance_sample.txt -g tests/fixtures/grammars/resemblance.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "literal", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }, { "type": "literal", "start": 5, "end": 9, "line": 1, "confidence": 1.00, "col": 5 }, { "type": "num", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "col": 10 } ] }
      """
    And stderr is empty
