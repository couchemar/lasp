Feature: Default grammar search
  Scenario: parse with one default grammar emits its events
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "parse a.erl"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: parse with the same grammar passed explicitly emits the same bytes
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "parse a.erl -g .lasp/grammars/erlang.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: parse with several default grammars emits one entry per grammar in filename order
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse a.erl"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "a.erl", "grammar": "erlang2.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty
  Scenario: parse with the first of several grammars passed explicitly emits that grammar's events
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse a.erl -g .lasp/grammars/erlang.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: parse with the second of several grammars passed explicitly emits that grammar's events
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse a.erl -g .lasp/grammars/erlang2.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: parse of a file no default grammar matches falls back to raw tokens
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse notes.txt"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 10, "line": 1, "col": 0 }, { "type": "newline", "start": 10, "end": 11, "line": 1, "col": 10 } ] }
      """
    And stderr is empty
  Scenario: names-only with several default grammars is fatal
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse a.erl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only requires a single grammar (pass -g/--grammar)\n"
  Scenario: query with one default grammar emits its events
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "query function a.erl"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: query with the same grammar passed explicitly emits the same bytes
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "query function a.erl -g .lasp/grammars/erlang.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: query with several default grammars emits one filtered entry per grammar
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "query function a.erl"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "a.erl", "grammar": "erlang2.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty
  Scenario: parse-dir with the default grammar directory
    Given the working directory "tests/fixtures/cwd/default_dir"
    When I run "parse-dir ."
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty
  Scenario: parse-dir with the grammar directory passed explicitly emits the same bytes
    Given the working directory "tests/fixtures/cwd/default_dir"
    When I run "parse-dir . --grammar-dir .lasp/grammars"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty
  Scenario: parse-dir without a default grammar directory prints an empty array
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "parse-dir ."
    Then the exit code is 0
    And stdout is:
      """
      []
      """
    And stderr is empty
  Scenario: query without a default grammar directory requires -g
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "query function a.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: query command requires --grammar/-g flag\n"
  Scenario: parse without a default grammar directory falls back to raw tokens
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "parse a.erl"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 3, "line": 1, "col": 0 }, { "type": "delimiter", "start": 3, "end": 4, "line": 1, "col": 3 }, { "type": "delimiter", "start": 4, "end": 5, "line": 1, "col": 4 }, { "type": "operator", "start": 6, "end": 7, "line": 1, "col": 6 }, { "type": "operator", "start": 7, "end": 8, "line": 1, "col": 7 }, { "type": "number", "start": 9, "end": 11, "line": 1, "col": 9 }, { "type": "newline", "start": 11, "end": 12, "line": 1, "col": 11 } ] }
      """
    And stderr is empty
  Scenario: parse of stdin without a default grammar directory emits raw tokens
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "parse -" with stdin:
      """
      fn f() {}
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }, { "type": "identifier", "start": 3, "end": 4, "line": 1, "col": 3 }, { "type": "delimiter", "start": 4, "end": 5, "line": 1, "col": 4 }, { "type": "delimiter", "start": 5, "end": 6, "line": 1, "col": 5 }, { "type": "delimiter", "start": 7, "end": 8, "line": 1, "col": 7 }, { "type": "delimiter", "start": 8, "end": 9, "line": 1, "col": 8 }, { "type": "newline", "start": 9, "end": 10, "line": 1, "col": 9 } ] }
      """
    And stderr is empty
  Scenario: names-only prints names for parse with a default grammar
    Given the working directory "tests/fixtures/cwd/default_counts"
    When I run "parse names_only_default.cnt --names-only"
    Then the exit code is 0
    And stdout is "add\none\n"
    And stderr is empty
  # A default grammar from .lasp/grammars counts as a grammar: grammar-only flags take effect.
  Scenario: field prints values for parse with a default grammar
    Given the working directory "tests/fixtures/cwd/default_counts"
    When I run "parse names_only_default.cnt --field n"
    Then the exit code is 0
    And stdout is "add\none\n"
    And stderr is empty
  Scenario: format prints lines for parse with a default grammar
    Given the working directory "tests/fixtures/cwd/default_counts"
    When I run "parse names_only_default.cnt --format {n}:{args}"
    Then the exit code is 0
    And stdout is "add:3\none:1\n"
    And stderr is empty
  Scenario: node filter with names-only works for parse with a default grammar
    Given the working directory "tests/fixtures/cwd/default_counts"
    When I run "parse names_only_default.cnt --node fn --names-only"
    Then the exit code is 0
    And stdout is "add\none\n"
    And stderr is empty
  Scenario: node filter with field works for parse with a default grammar
    Given the working directory "tests/fixtures/cwd/default_counts"
    When I run "parse names_only_default.cnt -n fn --field n"
    Then the exit code is 0
    And stdout is "add\none\n"
    And stderr is empty
  Scenario: names-only prints names for query with a default grammar
    Given the working directory "tests/fixtures/cwd/default_counts"
    When I run "query fn[args>0] names_only_default.cnt --names-only"
    Then the exit code is 0
    And stdout is "add\none\n"
    And stderr is empty
  Scenario: parse with a malformed default grammar reports one error line
    Given the working directory "tests/fixtures/cwd/default_bad"
    When I run "parse a.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): .lasp/grammars/bad.toml\n"
  Scenario: parse-dir with a malformed default grammar reports one error line
    Given the working directory "tests/fixtures/cwd/default_bad"
    When I run "parse-dir ."
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): .lasp/grammars/bad.toml\n"
  Scenario: parse of stdin ignores a malformed default grammar and emits raw tokens
    Given the working directory "tests/fixtures/cwd/default_bad"
    When I run "parse -" with stdin:
      """
      a
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "newline", "start": 1, "end": 2, "line": 1, "col": 1 } ] }
      """
    And stderr is empty

  Scenario: a grammar without a language association omits the field
    Given the working directory "tests/fixtures/cwd/default_noname"
    When I run "parse a.erl"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "named.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "a.erl", "grammar": "plain.toml", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty

  Scenario: field language prints a line only for the grammar that declares one
    Given the working directory "tests/fixtures/cwd/default_noname"
    When I run "parse a.erl --field language"
    Then the exit code is 0
    And stdout is:
      """
      erlang
      """
    And stderr is empty
  Scenario: format renders an empty language for a grammar without an association
    Given the working directory "tests/fixtures/cwd/default_noname"
    When I run "parse a.erl --format [{grammar}|{language}]"
    Then the exit code is 0
    And stdout is:
      """
      [named.toml|erlang]
      [plain.toml|]
      """
    And stderr is empty
  Scenario: an inline .lasp/grammars file is the default grammar of the scratch directory
    Given a file ".lasp/grammars/erlang.toml" with:
      """
      [language]
      name = "erlang"
      extensions = [".erl"]
      [[patterns]]
      type = "function"
      sequence = ["identifier", "("]
      """
    And a file "a.erl" with:
      """
      foo() -> 1.
      """
    When I run "parse a.erl"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: format prints the grammar and language of each entry
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse a.erl --format {grammar}:{language}"
    Then the exit code is 0
    And stdout is:
      """
      erlang.toml:erlang
      erlang2.toml:erlang
      """
    And stderr is empty
