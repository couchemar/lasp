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
