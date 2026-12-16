Feature: agents prints the AGENTS.md guide
  Scenario: agents prints the guide to stdout
    When I run "agents"
    Then the exit code is 0
    And stdout contains "# AGENTS.md\n\nGuidance for AI coding agents"
    And stderr is empty
  Scenario: agents ignores standard input
    When I run "agents" with stdin:
      """
      ignored
      """
    Then the exit code is 0
    And stdout contains "# AGENTS.md\n\nGuidance for AI coding agents"
    And stderr is empty
  Scenario: agents --help prints agents help
    When I run "agents --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp agents - print the AGENTS.md guide for projects that use lasp

      Usage:
        lasp agents

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit

      Prints to standard output; redirect it to write the file: lasp agents > AGENTS.md.
      """
    And stderr is empty
  Scenario: agents rejects an extra argument
    When I run "agents extra-arg"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"
  Scenario: agents rejects an output flag
    When I run "agents --jsonl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"
  Scenario: agents rejects a grammar flag
    When I run "agents -g tests/fixtures/sample.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"
  Scenario: agents accepts the version flag
    When I run "agents -V"
    Then the exit code is 0
    And stdout contains "lasp "
    And stdout does not contain "AGENTS.md"
