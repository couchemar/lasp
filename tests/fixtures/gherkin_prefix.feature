Feature: Prefix disambiguation
  Scenario: Longer form wins only when complete
    When I run "a" with stdin
    Then stdout is: """d"""
    Then stdout is:
      """
      doc
      """
    Then stdout is "x"
    Given I run "b" with stdin:
      """
      in
      """
    And I run "c"
