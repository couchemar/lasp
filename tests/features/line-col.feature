Feature: line and column after multi-line spans
  Scenario: default tokenizer reports line 4 for an identifier after a multi-line string
    When I run "parse - --jsonl" with stdin:
      """
      "a
      b
      c"
      x
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "string", "start": 0, "end": 7, "line": 1, "col": 0 }
      { "type": "newline", "start": 7, "end": 8, "line": 3, "col": 2 }
      { "type": "identifier", "start": 8, "end": 9, "line": 4, "col": 0 }
      { "type": "newline", "start": 9, "end": 10, "line": 4, "col": 1 }
      """
    And stderr is empty
  Scenario: words after a multi-line span have true line and column
    When I run "parse tests/fixtures/multiline_span.txt -g tests/fixtures/grammars/multiline_span.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "word", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha" }, { "type": "word", "start": 22, "end": 26, "line": 3, "confidence": 1.00, "col": 7, "name": "beta" }, { "type": "word", "start": 29, "end": 34, "line": 4, "confidence": 1.00, "col": 2, "name": "gamma" }, { "type": "word", "start": 41, "end": 46, "line": 5, "confidence": 1.00, "col": 3, "name": "delta" }, { "type": "word", "start": 47, "end": 54, "line": 6, "confidence": 1.00, "col": 0, "name": "epsilon" } ] }
      """
    And stderr is empty
  Scenario: words after a multi-line span have true line and column in jsonl
    When I run "parse tests/fixtures/multiline_span.txt -g tests/fixtures/grammars/multiline_span.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "word", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha" }
      { "type": "word", "start": 22, "end": 26, "line": 3, "confidence": 1.00, "col": 7, "name": "beta" }
      { "type": "word", "start": 29, "end": 34, "line": 4, "confidence": 1.00, "col": 2, "name": "gamma" }
      { "type": "word", "start": 41, "end": 46, "line": 5, "confidence": 1.00, "col": 3, "name": "delta" }
      { "type": "word", "start": 47, "end": 54, "line": 6, "confidence": 1.00, "col": 0, "name": "epsilon" }
      """
    And stderr is empty
  Scenario: markdown tasks report true lines with stray quotes in prose
    When I run "parse tests/fixtures/markdown_stray_quotes.md -g examples/grammars/markdown_tasks.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "task_open", "start": 58, "end": 63, "line": 6, "confidence": 1.00, "col": 0 }, { "type": "task_open", "start": 72, "end": 77, "line": 7, "confidence": 1.00, "col": 2 }, { "type": "task_done", "start": 91, "end": 96, "line": 8, "confidence": 1.00, "col": 0 }, { "type": "task_open", "start": 122, "end": 127, "line": 10, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: position start and at_column extent see true columns after a multi-line span
    When I run "parse tests/fixtures/multiline_span_position.txt -g tests/fixtures/grammars/multiline_span_position.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 6, "end": 9, "line": 3, "confidence": 1.00, "col": 0, "name": "bar", "region": 17 }, { "type": "decl", "start": 18, "end": 21, "line": 5, "confidence": 1.00, "col": 0, "unclosed": true, "name": "qux", "region": 22 } ] }
      """
    And stderr is empty
