Feature: regions discovery
  Scenario: a bash file with a Python heredoc explains the heredoc as Python and the rest as bash
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":7,\"outcome\":\"explained\",\"language\":\"bash\""
    And stdout contains "\"line\":8,\"end_line\":15,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"line\":16,\"end_line\":22,\"outcome\":\"explained\",\"language\":\"bash\""
    And stderr is empty
  Scenario: a bash file with a Python function pins the bash part and the Python part
    When I run "regions tests/fixtures/regions/sources/mixed.sh --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":9,\"outcome\":\"explained\",\"language\":\"bash\""
    And stdout contains "\"line\":10,\"end_line\":19,\"outcome\":\"explained\",\"language\":\"python\""
    And stderr is empty
  Scenario: lines whose only evidence is comments are unknown, not a zero-score tie
    When I run "regions tests/fixtures/regions/sources/comments_only.sh --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"outcome\":\"unknown\""
    And stdout does not contain "\"outcome\":\"ambiguous\""
    And stderr is empty
  Scenario: candidates hidden by a swallowed string are listed as unobservable
    When I run "regions tests/fixtures/regions/sources/apostrophe.txt --grammar-dir tests/fixtures/regions/grammars --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"unobservable\":[\"bash\",\"javascript\",\"python\",\"typescript\"]"
    And stdout contains "\"observable\":false"
    And stdout does not contain "\"observable\":true"
    And stdout does not contain "\"outcome\":\"explained\""
    And stderr is empty
  Scenario: a duplicate and an alias grammar leave the scores unchanged
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars_alias --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":7,\"outcome\":\"explained\",\"language\":\"bash\""
    And stdout contains "\"language\":\"bash\",\"coverage\":0.78,\"score\":1.81,\"classes\":4,\"grammars\":[{\"grammar\":\"bash.toml\",\"coverage\":0.78},{\"grammar\":\"bash_alias.toml\",\"coverage\":0.78}]"
    And stdout contains "\"language\":\"python\",\"coverage\":0.71,\"score\":1.43,\"classes\":3,\"grammars\":[{\"grammar\":\"python.toml\",\"coverage\":0.71},{\"grammar\":\"python_dup.toml\",\"coverage\":0.71}]"
    And stdout contains "\"line\":16,\"end_line\":22,\"outcome\":\"explained\",\"language\":\"bash\",\"candidates\":[{\"language\":\"bash\",\"coverage\":0.95,\"score\":2.20,\"classes\":4"
    And stderr is empty
  Scenario: the same file without the duplicate grammars gives the same scores
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"language\":\"bash\",\"coverage\":0.78,\"score\":1.81,\"classes\":4,\"grammars\":[{\"grammar\":\"bash.toml\",\"coverage\":0.78}]"
    And stdout contains "\"language\":\"python\",\"coverage\":0.71,\"score\":1.43,\"classes\":3,\"grammars\":[{\"grammar\":\"python.toml\",\"coverage\":0.71},{\"grammar\":\"python_split.toml\""
    And stdout contains "\"line\":16,\"end_line\":22,\"outcome\":\"explained\",\"language\":\"bash\",\"candidates\":[{\"language\":\"bash\",\"coverage\":0.95,\"score\":2.20,\"classes\":4"
    And stderr is empty
  Scenario: --weights echoes a calibrated table
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars --jsonl --weights tests/fixtures/regions/weights/calibrated.toml"
    Then the exit code is 0
    And stdout contains "\"weights\":\"tests/fixtures/regions/weights/calibrated.toml\",\"stale_grammars\":[]"
    And stderr is empty
  Scenario: --weights lists a grammar whose hash no longer matches as stale
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars --jsonl --weights tests/fixtures/regions/weights/stale.toml"
    Then the exit code is 0
    And stdout contains "\"weights\":\"tests/fixtures/regions/weights/stale.toml\",\"stale_grammars\":[\"python.toml\"]"
    And stderr is empty

  Scenario: a JS/TS-neutral file is answered ambiguous
    When I run "regions tests/fixtures/regions/sources/neutral.txt --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"outcome\":\"ambiguous\""
    And stdout contains "\"javascript\""
    And stdout contains "\"typescript\""
    And stderr is empty

  Scenario: a file no grammar matches is unknown
    When I run "regions tests/fixtures/regions/sources/unknown.txt --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"outcome\":\"unknown\""
    And stderr is empty

  Scenario: prose is recognized by a prose-role grammar
    When I run "regions tests/fixtures/regions/sources/prose.md --grammar-dir tests/fixtures/regions/grammars_prose --jsonl"
    Then the exit code is 0
    And stdout contains "\"outcome\":\"prose\""
    And stderr is empty

  Scenario: --jsonl starts with a params record
    When I run "regions tests/fixtures/regions/sources/unknown.txt --grammar-dir tests/fixtures/regions/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "{\"kind\":\"params\",\"file\":\"tests/fixtures/regions/sources/unknown.txt\""

  Scenario: --param overrides a threshold and is echoed
    When I run "regions tests/fixtures/regions/sources/unknown.txt --grammar-dir tests/fixtures/regions/grammars --jsonl --param window=5"
    Then the exit code is 0
    And stdout contains "\"window\":5"

  Scenario: an unknown --param is a usage error
    When I run "regions tests/fixtures/regions/sources/unknown.txt --param nope=1"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid --param 'nope=1': unknown parameter\n"

  Scenario: an out-of-range --param is a usage error
    When I run "regions tests/fixtures/regions/sources/unknown.txt --param min_cov=2"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid --param 'min_cov=2': must be between 0 and 1\n"

  Scenario: an invalid weights file names the weights file
    When I run "regions tests/fixtures/regions/sources/unknown.txt --grammar-dir tests/fixtures/regions/grammars --weights tests/fixtures/regions/weights/invalid.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in weights file: tests/fixtures/regions/weights/invalid.toml\n"
  Scenario: a missing weights file is an error
    When I run "regions tests/fixtures/regions/sources/unknown.txt --grammar-dir tests/fixtures/regions/grammars --weights tests/fixtures/regions/weights/missing.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: weights file not found: tests/fixtures/regions/weights/missing.toml\n"
  Scenario: --evidence adds per-line records
    When I run "regions tests/fixtures/regions/sources/unknown.txt --grammar-dir tests/fixtures/regions/grammars --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"kind\":\"evidence\""

  Scenario: --evidence without --jsonl is a usage error
    When I run "regions tests/fixtures/regions/sources/unknown.txt --evidence"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --evidence requires --jsonl\n"

  Scenario: a rejected parse-only flag is unrecognized
    When I run "regions tests/fixtures/regions/sources/unknown.txt --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"

  Scenario: no grammars is an error
    When I run "regions tests/fixtures/regions/sources/unknown.txt"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: regions command requires grammars (--grammar-dir or .lasp/grammars)\n"

  Scenario: regions --help prints regions help
    When I run "regions --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp regions - discover which grammars explain which parts of a file

      Usage:
        lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]

      Arguments:
        <file|->   Source file path, or '-' to read from standard input

      Flags:
            --grammar-dir <d>  Grammar directory (default: .lasp/grammars); every grammar runs
            --weights <path>   Specificity weights table (default: .lasp/weights.toml when present)
            --param <name=v>   Override a threshold; repeatable (window, min_cov, margin, ...)
            --jsonl            Emit NDJSON: one params record, then region records
            --evidence         With --jsonl, add one evidence record per non-blank line
        -V, --version          Print the version and exit
      """
    And stderr is empty
