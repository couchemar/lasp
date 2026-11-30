Feature: parse-dir results
  Scenario: JSON array over the sample directory
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 0
    And stdout contains "\"file\": \"a.erl\", \"grammar\": \"erlang.toml\""
    And stdout contains "\"file\": \"sub/c.erl\", \"grammar\": \"erlang.toml\""
    And stdout contains "\"file\": \"b.py\", \"grammar\": \"python.toml\""
    And stderr is empty

  Scenario: no file matches any grammar extension
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/dir_txt_only"
    Then the exit code is 0
    And stdout is:
      """
      []
      """
