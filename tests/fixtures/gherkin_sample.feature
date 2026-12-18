# header comment
Feature: Parse output framing
  # indented comment
  Scenario: Every form after Given
    Given a file "tests/fixtures/sample.zig"  # trailing comment
    Given the grammar "examples/grammars/zig.toml"
    Given I run "parse a"
    Given I run "parse -" with stdin:
      """
      fn add() void {}  # not a comment "quoted"
      Then stdout is "x"
      """
    Given the exit code is 0
    Given stdout is:
      """
      a "b" # c
      """
    Given stdout is "x"
    Given stdout contains "x"
    Given stdout is empty
    Given stderr contains "x"
    Given stderr is empty
    Given I run with no arguments
    Given stderr is:
      """
      error: usage
      """
    Given stderr is "error: x\n"
    Given stdout does not contain "boom"
    Given stderr does not contain "boom"
  Scenario: When forms
    When a file "p"
    When the grammar "g"
    When I run "parse a"
    When I run "parse -" with stdin:
      """
      x
      """
    When the exit code is 12
    When stdout is:
      """
      y
      """
    When stdout is "x"
    When stdout contains "x"
    When stdout is empty
    When stderr contains "x"
    When stderr is empty
    When I run with no arguments
    When stderr is:
      """
      y
      """
    When stderr is "x"
    When stdout does not contain "x"
    When stderr does not contain "x"
  Scenario: Then and And forms
    Then a file "p"
    Then the grammar "g"
    Then I run "parse a"
    Then I run "parse -" with stdin:
      """
      x
      """
    Then the exit code is 255
    Then stdout is:
      """
      y
      """
    Then stdout is "x"
    Then stdout contains "x"
    Then stdout is empty
    Then stderr contains "x"
    Then stderr is empty
    Then I run with no arguments
    Then stderr is:
      """
      y
      """
    Then stderr is "x"
    Then stdout does not contain "x"
    Then stderr does not contain "x"
    And a file "p"
    And the grammar "g"
    And I run "parse a"
    And I run "parse -" with stdin:
      """
      x
      """
    And the exit code is 1
    And stdout is:
      """
      y
      """
    And stdout is "x"
    And stdout contains "x"
    And stdout is empty
    And stderr contains "x"
    And stderr is empty
    And I run with no arguments
    And stderr is:
      """
      y
      """
    And stderr is "x"
    And stdout does not contain "x"
    And stderr does not contain "x"
  Scenario: Escapes and the version marker
    When I run "query function[name=\"add\"] a\tb\\c\[d"
    Then stdout is "lasp [VERSION]\n"
    And stdout contains "\[VERSION] and [1, 2] and [name] and {version}"
    And stderr is "[VERSION]"
  Scenario: Working directory after Given
    Given the working directory "tests/fixtures/cwd/default_single"
    When I run "parse a.erl"
    Then stdout is empty
  Scenario: Working directory after When
    When the working directory "tests/fixtures/cwd/default_single"
    Then stdout is empty
  Scenario: Working directory after Then
    Then the working directory "tests/fixtures/cwd/default_single"
    And stdout is empty
  Scenario: Inline files
    Given a file "a.toml" with:
      """
      [keywords]
      """
    When a file "b/c.toml" with:
      """
      x
      """
    Then a file "d.toml" with:
      """
      """
    And a file "e.toml" with:
      """
      y
      """
    When I run "parse e.toml -g [ROOT]/examples/grammars/zig.toml"
