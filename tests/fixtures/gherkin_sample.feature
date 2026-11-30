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
