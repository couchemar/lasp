Feature: Grammar load errors
  Scenario: a non-ASCII range endpoint in a char set fails with an actionable message
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/charset_nonascii_range.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/charset_nonascii_range.toml\n"
  Scenario: the old non-ASCII range workaround fails to load with the same message
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/charset_old_workaround.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/charset_old_workaround.toml\n"
  Scenario: parse -g rejects a pattern type that is not a string
    When I run "parse tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_type.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammars_err/crash_type.toml\n"
  Scenario: query -g rejects a pattern type that is not a string
    When I run "query function tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_type.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammars_err/crash_type.toml\n"
  Scenario: parse-dir --grammar-dir rejects a pattern type that is not a string
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammar_dirs_bad/crash_type"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammar_dirs_bad/crash_type/bad.toml\n"
  Scenario: the default grammar directory rejects a pattern type that is not a string
    Given the working directory "tests/fixtures/cwd/crash_type"
    When I run "parse a.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: .lasp/grammars/bad.toml\n"
  Scenario: parse -g rejects a constraint depth of 300
    When I run "parse tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_depth.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammars_err/crash_depth.toml\n"
  Scenario: query -g rejects a constraint depth of 300
    When I run "query function tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_depth.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammars_err/crash_depth.toml\n"
  Scenario: parse-dir --grammar-dir rejects a constraint depth of 300
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammar_dirs_bad/crash_depth"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammar_dirs_bad/crash_depth/bad.toml\n"
  Scenario: the default grammar directory rejects a constraint depth of 300
    Given the working directory "tests/fixtures/cwd/crash_depth"
    When I run "parse a.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): .lasp/grammars/bad.toml\n"
  Scenario: stdin parse with a non-string pattern type reports the exact message
    When I run "parse - -g tests/fixtures/grammars_err/crash_type.toml" with stdin:
      """
      fn add(a) {}
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammars_err/crash_type.toml\n"
  Scenario: stdin parse with a constraint depth of 300 reports the exact message
    When I run "parse - -g tests/fixtures/grammars_err/crash_depth.toml" with stdin:
      """
      fn add(a) {}
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammars_err/crash_depth.toml\n"

  Scenario: an empty [language] name is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/empty_language_name.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for '[language] name': expected a non-empty string: tests/fixtures/grammars_err/empty_language_name.toml\n"

  Scenario: a whitespace-only [language] name is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/whitespace_language_name.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for '[language] name': expected a non-empty string: tests/fixtures/grammars_err/whitespace_language_name.toml\n"
  Scenario: a capture named like an event field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_capture.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid capture name 'unclosed': reserved for an event field: tests/fixtures/grammars_err/reserved_capture.toml\n"
  Scenario: a count field named like an event field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_count.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid field name 'start': reserved for an event field: tests/fixtures/grammars_err/reserved_count.toml\n"
  Scenario: an extent field named like an event field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid field name 'end': reserved for an event field: tests/fixtures/grammars_err/reserved_extent.toml\n"

  Scenario: a capture named like the pattern field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_capture_pattern.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid capture name 'pattern': reserved for an event field: tests/fixtures/grammars_err/reserved_capture_pattern.toml\n"
  Scenario: an embed table on a pattern without an extent is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_no_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid [[patterns.embed]]: the pattern has no [[patterns.extent]]: tests/fixtures/grammars_err/embed_no_extent.toml\n"
  Scenario: an embed label that names no capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_label_not_capture.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid [[patterns.embed]] label: it must name a capture of the pattern: tests/fixtures/grammars_err/embed_label_not_capture.toml\n"
  Scenario: an embed from value other than next_line or end is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_bad_from.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for '[[patterns.embed]] from': expected \"next_line\" or \"end\": tests/fixtures/grammars_err/embed_bad_from.toml\n"
  Scenario: two embed tables on one pattern are a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_duplicate.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: at most one [[patterns.embed]] table is allowed per pattern: tests/fixtures/grammars_err/embed_duplicate.toml\n"
  Scenario: terminator together with terminator_capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_both.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] cannot combine terminator_capture with terminator or open/close: tests/fixtures/grammars_err/terminator_both.toml\n"
  Scenario: terminator_capture together with open/close is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_capture_balanced.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] cannot combine terminator_capture with terminator or open/close: tests/fixtures/grammars_err/terminator_capture_balanced.toml\n"
  Scenario: terminator together with open/close is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_with_balanced.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] cannot combine terminator with open/close: tests/fixtures/grammars_err/terminator_with_balanced.toml\n"
  Scenario: a number_run fraction longer than one byte is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/number_run_bad_fraction.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid number_run fraction: expected exactly one byte: tests/fixtures/grammars_err/number_run_bad_fraction.toml\n"
  Scenario: a number_run exponent set that is empty is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/number_run_empty_exponent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must have ASCII endpoints and run low-to-high, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/number_run_empty_exponent.toml\n"
  Scenario: a terminator_capture that names no capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_capture_not_capture.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid '[[patterns.extent]] terminator_capture': it must name a capture of the pattern: tests/fixtures/grammars_err/terminator_capture_not_capture.toml\n"
