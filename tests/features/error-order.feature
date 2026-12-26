Feature: Error order
  Scenario: query with a bad grammar and a missing source reports the source first
    When I run "query function missing.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.zig\nerror: failed to read file: missing.zig\n"
  Scenario: query with a missing grammar and a bad selector reports the grammar before the selector
    When I run "query function[ tests/fixtures/sample.zig -g tests/fixtures/grammars/definitely_missing.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/grammars/definitely_missing.toml\nerror: failed to read grammar file: tests/fixtures/grammars/definitely_missing.toml\n"
  Scenario: query with a bad grammar and a bad selector reports the grammar before the selector
    When I run "query function[ tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: query with a malformed default grammar and a missing source reports the grammar first
    Given the working directory "tests/fixtures/cwd/default_bad"
    When I run "query function missing.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): .lasp/grammars/bad.toml\n"
  Scenario: query with no matching default grammar, a missing source and a bad selector requires -g first
    Given the working directory "tests/fixtures/cwd/default_nomatch"
    When I run "query function[ missing.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: query command requires --grammar/-g flag\n"
  Scenario: query with one default match, a missing source and a bad selector reports the source first
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "query function[ missing.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.erl\nerror: failed to read file: missing.erl\n"
  Scenario: query with several default matches, a bad selector and names-only reports the selector first
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "query function[ a.erl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: missing field name in attribute condition\n"
  Scenario: query with several default matches and names-only reads the source first
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "query function missing.erl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.erl\nerror: failed to read file: missing.erl\n"
  Scenario: query with several default matches and names-only is fatal after the source read
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "query function a.erl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only requires a single grammar (pass -g/--grammar)\n"
  Scenario: parse with a bad grammar and a missing source reports the source first
    When I run "parse missing.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.zig\nerror: failed to read file: missing.zig\n"
  Scenario: parse with a malformed default grammar and a missing source reports the grammar first
    Given the working directory "tests/fixtures/cwd/default_bad"
    When I run "parse missing.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): .lasp/grammars/bad.toml\n"
  Scenario: parse with several default matches and a missing source reports the source before the names-only fatal
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse missing.erl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.erl\nerror: failed to read file: missing.erl\n"
  Scenario: parse-dir with a missing target and a malformed default grammar reports the grammar first
    Given the working directory "tests/fixtures/cwd/default_bad"
    When I run "parse-dir nope"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): .lasp/grammars/bad.toml\n"
  Scenario: parse-dir with a missing target and a missing grammar directory reports the grammar directory first
    When I run "parse-dir nope --grammar-dir nope2"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: grammar directory not found: nope2\n"
  Scenario: parse-dir with a missing target and a valid grammar directory reports the directory
    When I run "parse-dir nope --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: directory not found: nope\n"

  Scenario: a missing target file is reported before a missing grammar directory
    When I run "parse missing.zig --grammar-dir missing_dir/"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.zig\nerror: failed to read file: missing.zig\n"

  Scenario: token-text without tokens is reported before a missing source
    When I run "parse missing.zig --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --token-text requires --tokens\n"
