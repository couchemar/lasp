Feature: Prefix disambiguation v2
  Scenario: Longer form wins only when complete
    When I run with no arguments
    Then stderr is empty
    Then stderr is "x"
    Then stderr is:
      """
      doc
      """
    Then stderr does not contain "x"
    Then stderr contains "x"
    Then stdout does not contain "x"
    Then stdout is empty
    When I run "a"
    Given I run "b" with stdin:
      """
      in
      """
    And the working directory "tests/fixtures/cwd/default_single"
    When I run with no
