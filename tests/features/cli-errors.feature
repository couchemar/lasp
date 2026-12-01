Feature: CLI usage errors
  Scenario: jsonl and names-only are mutually exclusive
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: --jsonl and --names-only are mutually exclusive"

  Scenario: jsonl is rejected on version
    When I run "--jsonl --version"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: --jsonl is only supported on parse, parse-dir, and query commands"
  Scenario: parse of a missing file fails
    When I run "parse nonexistent.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: file not found: nonexistent.zig"
  Scenario: parse with a missing grammar file fails
    When I run "parse tests/fixtures/sample.zig --grammar nonexistent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: file not found: nonexistent.toml"
  Scenario: parse with a malformed grammar fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/malformed.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: invalid TOML syntax in grammar file: tests/fixtures/grammars/malformed.toml"
  Scenario: parse with an invalid position value fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/invalid_position.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: invalid position value, expected 'start'"
  Scenario: query without a selector fails
    When I run "query"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: query command requires a selector string"
  Scenario: query without a grammar fails
    When I run "query function tests/fixtures/sample.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: query command requires --grammar/-g flag"
  Scenario: parse with an out-of-range prior fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/bad_prior.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "prior must be greater than 0.0 and at most 2.0"
  Scenario: query with an out-of-range prior fails
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars/bad_prior.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "prior must be greater than 0.0 and at most 2.0"
  Scenario: grammar charset error is one exact line on parse
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: grammar charset error is one exact line on stdin parse
    When I run "parse - -g tests/fixtures/grammars_err/bad_charset.toml" with stdin:
      """
      a
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: grammar charset error is one exact line on query
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: comments grammar error has one prefix
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_comments.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] line must be an array of strings: tests/fixtures/grammars_err/bad_comments.toml\n"
  Scenario: malformed TOML grammar has one prefix
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_toml.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in grammar file: tests/fixtures/grammars_err/bad_toml.toml\n"
  Scenario: unrecognized flag has one prefix
    When I run "parse tests/fixtures/sample.zig --bogus"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"
  Scenario: jsonl with names-only has exactly one error line
    When I run "parse tests/fixtures/sample.zig --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl and --names-only are mutually exclusive\n"
  Scenario: jsonl with version has exactly one error line
    When I run "--jsonl --version"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl is only supported on parse, parse-dir, and query commands\n"
  Scenario: malformed query selector has one prefix
    When I run "query function[ tests/fixtures/sample.zig -g tests/fixtures/grammars_err/good.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: missing field name in attribute condition\n"
  Scenario: query without a grammar has exactly one error line
    When I run "query function tests/fixtures/sample.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: query command requires --grammar/-g flag\n"
  Scenario: alternatives on query has one prefix
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars_err/good.toml --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is supported on the parse command only\n"
  Scenario: missing source file yields two lines with one prefix each
    When I run "parse tests/fixtures/definitely_missing_source.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/definitely_missing_source.zig\nerror: failed to read file: tests/fixtures/definitely_missing_source.zig\n"
  Scenario: missing grammar file yields two lines with one prefix each
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/definitely_missing.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/grammars/definitely_missing.toml\nerror: failed to read grammar file: tests/fixtures/grammars/definitely_missing.toml\n"
  Scenario: missing source file with a valid grammar keeps the two-line structure
    When I run "parse tests/fixtures/definitely_missing_source.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/definitely_missing_source.zig\nerror: failed to read file: tests/fixtures/definitely_missing_source.zig\n"
  Scenario: parse-dir rejects names-only with one error line
    When I run "parse-dir tests/fixtures --grammar-dir examples/grammars --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only is not supported on parse-dir\n"
  Scenario: parse-dir with jsonl and names-only reports the mutual-exclusion error
    When I run "parse-dir tests/fixtures --grammar-dir examples/grammars --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl and --names-only are mutually exclusive\n"
