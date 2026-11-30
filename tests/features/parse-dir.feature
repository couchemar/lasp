Feature: parse-dir results
  Scenario: JSON array over the sample directory
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "a.erl", "grammar": "erlang.toml", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "b.py", "grammar": "python.toml", "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 } ] }, { "file": "sub/c.erl", "grammar": "erlang.toml", "events": [ { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 } ] } ]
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
      { "file": "Z.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  Scenario: a file matched by two grammars lists its entries consecutively in grammar order
    When I run "parse-dir tests/fixtures/dir_order --grammar-dir tests/fixtures/grammars_multi_dir --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "Z.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "Z.erl", "grammar": "erlang2.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang2.toml", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang2.toml", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang2.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang2.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  Scenario: --node keeps the sorted order
    When I run "parse-dir tests/fixtures/dir_order --grammar-dir tests/fixtures/grammars_dir --node function --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "Z.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a-b/x.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "a/x.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      { "file": "b.erl", "grammar": "erlang.toml", "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
