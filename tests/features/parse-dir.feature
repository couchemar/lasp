Feature: parse-dir results
  Scenario: JSON array over the sample directory
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty

  Scenario: no file matches any grammar extension
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/dir_txt_only"
    Then the exit code is 0
    And stdout is:
      """
      []
      """
  Scenario: entries are sorted by relative path in byte order
    When I run "parse-dir tests/fixtures/dir_order --grammar-dir tests/fixtures/grammars_dir --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "Z.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  Scenario: a file matched by two grammars lists its entries consecutively in grammar order
    When I run "parse-dir tests/fixtures/dir_order --grammar-dir tests/fixtures/grammars_multi_dir --jsonl"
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
  Scenario: a tree with only text files yields an empty array
    When I run "parse-dir tests/fixtures/dir_txt_only --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout is:
      """
      []
      """
    And stderr is empty
  Scenario: two grammars for one extension give two entries per file
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_multi_dir"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "a.erl", "grammar": "erlang2.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang2.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
      """
    And stderr is empty
  Scenario: --node with no matching type keeps every entry with empty events
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --node class"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [] } ]
      """
    And stderr is empty
  Scenario: --jsonl over the sample directory is one line per event
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.py", "grammar": "python.toml", "language": "python", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  Scenario: a missing target directory is an error
    When I run "parse-dir test_parsedir_nope --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: directory not found: test_parsedir_nope\n"
  Scenario: a missing grammar directory is an error
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir test_parsedir_nope_grammars"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: grammar directory not found: test_parsedir_nope_grammars\n"
  Scenario: a malformed grammar in the grammar directory names its path
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammar_dirs_bad/broken_toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in grammar file: tests/fixtures/grammar_dirs_bad/broken_toml/broken.toml\n"
  Scenario: --node keeps the sorted order
    When I run "parse-dir tests/fixtures/dir_order --grammar-dir tests/fixtures/grammars_dir --node function --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "Z.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang.toml", "language": "erlang", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty

  Scenario: format over a directory prints file and line
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --format {file}:{line}"
    Then the exit code is 0
    And stdout is:
      """
      a.erl:1
      b.py:1
      sub/c.erl:1
      """

  Scenario: format resolves the grammar of each entry
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --format {grammar}"
    Then the exit code is 0
    And stdout is:
      """
      erlang.toml
      python.toml
      erlang.toml
      """
  # Req 18.1: the grammar requirement holds for directory targets too.
  Scenario: field without any grammar is an error
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "parse-dir . --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format requires a grammar\n"
  Scenario: format without any grammar is an error
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "parse-dir . --format {name}"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format requires a grammar\n"
  Scenario: directory query field without any grammar is an error
    Given the working directory "tests/fixtures/cwd/default_none"
    When I run "query * . --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format requires a grammar\n"
  Scenario: provenance writes the pattern index of every directory entry
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir --provenance"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "language": "python", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0 } ] } ]
      """
    And stderr is empty
