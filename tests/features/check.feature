# confidence-docs-and-keyword-lint (task 1.4): undeclared-keyword lint hosted by `lasp check`.
# C2 only: no scoring/output change. No scenario pins a Confidence: line.

Feature: check reports undeclared keyword literals

  Scenario: undeclared keyword prints one finding on stdout and exits 1
    Given a file "u.toml" with:
      """
      [language]
      name = "u"

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]

      [[patterns]]
      type = "abc"
      sequence = ["aa", "bb", "cc"]
      """
    When I run "check u.toml"
    Then the exit code is 1
    And stdout is:
      """
      WARNING pattern 0 (function): "func" is not declared in [keywords] (1 use); declare it, or write "func:IDENTIFIER" if it is a plain identifier
      WARNING pattern 1 (abc): "aa" is not declared in [keywords] (1 use); declare it, or write "aa:IDENTIFIER" if it is a plain identifier
      WARNING pattern 1 (abc): "bb" is not declared in [keywords] (1 use); declare it, or write "bb:IDENTIFIER" if it is a plain identifier
      WARNING pattern 1 (abc): "cc" is not declared in [keywords] (1 use); declare it, or write "cc:IDENTIFIER" if it is a plain identifier
      """
    And stderr is empty

  Scenario: declared keyword prints nothing and exits 0
    Given a file "d.toml" with:
      """
      [language]
      name = "u"

      [keywords]
      function = ["func"]

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]
      """
    When I run "check d.toml"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty

  Scenario: word IDENTIFIER form prints nothing
    Given a file "ident.toml" with:
      """
      [language]
      name = "u"

      [[patterns]]
      type = "function"
      sequence = ["func:IDENTIFIER", "$name:IDENTIFIER", "("]
      """
    When I run "check ident.toml"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty

  Scenario: a literal that is not one identifier token under the vocabulary is not reported
    Given a file "arrow.toml" with:
      """
      [language]
      name = "arrow"

      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER", "(", "->", ")"]
      """
    When I run "check arrow.toml"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty

  Scenario: same undeclared word in two patterns is reported once with count and first pattern
    Given a file "reused.toml" with:
      """
      [language]
      name = "reused"

      [[patterns]]
      type = "first"
      sequence = ["repeat", "$a:IDENTIFIER"]

      [[patterns]]
      type = "second"
      sequence = ["repeat", "$b:IDENTIFIER"]
      """
    When I run "check reused.toml"
    Then the exit code is 1
    And stdout is:
      """
      WARNING pattern 0 (first): "repeat" is not declared in [keywords] (2 uses); declare it, or write "repeat:IDENTIFIER" if it is a plain identifier
      """
    And stderr is empty

  Scenario: F2 grammar reports the undeclared literals that produce no event
    Given a file "f2.toml" with:
      """
      [language]
      name = "u"

      [[patterns]]
      type = "abc"
      sequence = ["aa", "bb", "cc"]
      """
    When I run "check f2.toml"
    Then the exit code is 1
    And stdout is:
      """
      WARNING pattern 0 (abc): "aa" is not declared in [keywords] (1 use); declare it, or write "aa:IDENTIFIER" if it is a plain identifier
      WARNING pattern 0 (abc): "bb" is not declared in [keywords] (1 use); declare it, or write "bb:IDENTIFIER" if it is a plain identifier
      WARNING pattern 0 (abc): "cc" is not declared in [keywords] (1 use); declare it, or write "cc:IDENTIFIER" if it is a plain identifier
      """
    And stderr is empty

  Scenario: invalid grammar reports its error
    Given a file "bad.toml" with:
      """
      [language
      name = "broken"
      """
    When I run "check bad.toml"
    Then the exit code is 1
    And stderr contains "error:"

  Scenario: parse on U is unchanged
    Given a file "u.toml" with:
      """
      [language]
      name = "u"

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]

      [[patterns]]
      type = "abc"
      sequence = ["aa", "bb", "cc"]
      """
    And a file "in.txt" with:
      """
      func add(x)
      aa bb cc
      """
    When I run "parse in.txt -g u.toml --format {line}:{type}"
    Then the exit code is 0
    And stdout is:
      """
      1:function
      """
    And stderr is empty

  # Task 1.5: pin relaxed-keyword behavior without pinning a default-weight number.
  Scenario: parse on U and D prints the same event lines without confidence
    Given a file "u2.toml" with:
      """
      [language]
      name = "u"

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]

      [[patterns]]
      type = "abc"
      sequence = ["aa", "bb", "cc"]
      """
    And a file "d2.toml" with:
      """
      [language]
      name = "u"

      [keywords]
      function = ["func"]

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]
      """
    And a file "in2.txt" with:
      """
      func add(x)
      aa bb cc
      """
    When I run "parse in2.txt -g u2.toml --format {line}:{type}"
    Then the exit code is 0
    And stdout is:
      """
      1:function
      """
    And stderr is empty

  Scenario: parse on D prints the same event line without confidence
    Given a file "d3.toml" with:
      """
      [language]
      name = "u"

      [keywords]
      function = ["func"]

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]
      """
    And a file "in3.txt" with:
      """
      func add(x)
      aa bb cc
      """
    When I run "parse in3.txt -g d3.toml --format {line}:{type}"
    Then the exit code is 0
    And stdout is:
      """
      1:function
      """
    And stderr is empty

  Scenario: query confidence below 1 selects U event but not D event
    Given a file "u4.toml" with:
      """
      [language]
      name = "u"

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]

      [[patterns]]
      type = "abc"
      sequence = ["aa", "bb", "cc"]
      """
    And a file "d4.toml" with:
      """
      [language]
      name = "u"

      [keywords]
      function = ["func"]

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]
      """
    And a file "in4.txt" with:
      """
      func add(x)
      aa bb cc
      """
    When I run "query *[confidence<1] in4.txt -g u4.toml --format {line}:{type}"
    Then the exit code is 0
    And stdout is:
      """
      1:function
      """
    And stderr is empty

  Scenario: query confidence below 1 selects no D event
    Given a file "d5.toml" with:
      """
      [language]
      name = "u"

      [keywords]
      function = ["func"]

      [[patterns]]
      type = "function"
      sequence = ["func", "$name:IDENTIFIER", "("]
      """
    And a file "in5.txt" with:
      """
      func add(x)
      aa bb cc
      """
    When I run "query *[confidence<1] in5.txt -g d5.toml --format {line}:{type}"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: a literal longer than 512 bytes is reported in full
    Given a file "long.toml" with:
      """
      [language]
      name = "long"
      [[patterns]]
      type = "abc"
      sequence = ["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "$x:IDENTIFIER"]
      """
    When I run "check long.toml"
    Then the exit code is 1
    And stdout contains "WARNING pattern 0 (abc): \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\" is not declared in \[keywords] (1 use); declare it, or write \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:IDENTIFIER\" if it is a plain identifier"
    And stderr is empty
