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
  Scenario: doc comment bytes are credited as comment bytes
    When I run "regions tests/fixtures/regions/sources/doc_comments_only.sh --grammar-dir tests/fixtures/regions/grammars_doc --jsonl"
    Then the exit code is 0
    And stdout contains "\"candidates\":[{\"language\":\"hashdoc\",\"coverage\":1.00,"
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
  Scenario: a fence label naming a language is reported on the fenced region
    When I run "regions tests/fixtures/regions/hints/sources/fence_python.md --grammar-dir tests/fixtures/regions/hints/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":2,\"outcome\":\"unknown\""
    And stdout contains "\"line\":3,\"end_line\":10,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"unobservable\":[],\"label\":\"python\",\"label_source\":\"markdown.toml:fence\"}"
    And stdout contains "\"line\":11,\"end_line\":13,\"outcome\":\"unknown\""
    And stderr is empty
  Scenario: a fence label naming no language is kept as a raw label
    When I run "regions tests/fixtures/regions/hints/sources/fence_unknown.md --grammar-dir tests/fixtures/regions/hints/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":10,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"label\":\"mystery\",\"label_source\":\"markdown.toml:fence\""
    And stderr is empty
  Scenario: quoted and unquoted heredocs with a captured terminator are hinted spans
    When I run "regions tests/fixtures/regions/hints/sources/heredocs.sh --grammar-dir tests/fixtures/regions/hints/grammars_sh --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":10,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"line\":14,\"end_line\":21,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"label\":\"python\",\"label_source\":\"bash.toml:heredoc_q\""
    And stdout contains "\"label\":\"python\",\"label_source\":\"bash.toml:heredoc\""
    And stderr is empty
  Scenario: a script type no grammar explains keeps its label and is unknown
    When I run "regions tests/fixtures/regions/hints/sources/page_custom.html --grammar-dir tests/fixtures/regions/hints/grammars_html --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":6,\"outcome\":\"unknown\""
    And stdout contains "\"label\":\"text/x-custom\",\"label_source\":\"html.toml:script\""
    And stdout does not contain "\"label\":\"\\\"text/x-custom\\\"\""
    And stderr is empty
  Scenario: a wrong label does not explain lines without evidence
    When I run "regions tests/fixtures/regions/hints/sources/fence_wrong.md --grammar-dir tests/fixtures/regions/hints/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":6,\"outcome\":\"unknown\",\"candidates\":[],\"unobservable\":[],\"label\":\"python\""
    And stdout does not contain "\"outcome\":\"explained\""
    And stderr is empty
  Scenario: a typescript fence label resolves a JS/TS-neutral body
    When I run "regions tests/fixtures/regions/hints/sources/fence_typescript.md --grammar-dir tests/fixtures/regions/hints/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":4,\"outcome\":\"explained\",\"language\":\"typescript\""
    And stdout contains "\"label\":\"typescript\",\"label_source\":\"markdown.toml:fence\""
    And stdout does not contain "\"outcome\":\"ambiguous\""
    And stderr is empty
  Scenario: class_hint=0 leaves the typescript-labeled neutral fence ambiguous
    When I run "regions tests/fixtures/regions/hints/sources/fence_typescript.md --grammar-dir tests/fixtures/regions/hints/grammars --jsonl --param class_hint=0"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":4,\"outcome\":\"ambiguous\",\"languages\":[\"javascript\",\"typescript\"]"
    And stdout contains "\"label\":\"typescript\""
    And stderr is empty
  Scenario: boundary_hints=0 and class_hint=0 give the output of grammars without embed tables
    When I run "regions tests/fixtures/regions/hints/sources/fence_python.md --grammar-dir tests/fixtures/regions/hints/grammars --jsonl --param boundary_hints=0 --param class_hint=0"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":13,\"outcome\":\"explained\",\"language\":\"python\",\"candidates\":[{\"language\":\"python\",\"coverage\":0.53,\"score\":1.06,\"classes\":3,\"grammars\":[{\"grammar\":\"python.toml\",\"coverage\":0.53}]}],\"unobservable\":[]}\n"
    And stdout does not contain "\"label\""
    And stderr is empty
  Scenario: the same file with grammars that declare no embed tables
    When I run "regions tests/fixtures/regions/hints/sources/fence_python.md --grammar-dir tests/fixtures/regions/hints/grammars_noembed --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":13,\"outcome\":\"explained\",\"language\":\"python\",\"candidates\":[{\"language\":\"python\",\"coverage\":0.53,\"score\":1.06,\"classes\":3,\"grammars\":[{\"grammar\":\"python.toml\",\"coverage\":0.53}]}],\"unobservable\":[]}\n"
    And stdout does not contain "\"label\""
    And stderr is empty
  Scenario: a labeled language that is unobservable in the span gives unknown
    When I run "regions tests/fixtures/regions/hints/sources/fence_hidden.md --grammar-dir tests/fixtures/regions/hints/grammars_hidden --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":9,\"outcome\":\"unknown\""
    And stdout contains "\"unobservable\":[\"python\"],\"label\":\"python\""
    And stdout does not contain "\"outcome\":\"explained\",\"language\":\"lenient\""
    And stderr is empty
  Scenario: a STRING-captured label keeps its quotes and names no language
    When I run "regions tests/fixtures/regions/hints/sources/quoted.html --grammar-dir tests/fixtures/regions/hints/grammars_quoted --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":3,\"end_line\":4,\"outcome\":\"ambiguous\",\"languages\":[\"javascript\",\"typescript\"]"
    And stdout contains "\"label\":\"\\\"typescript\\\"\",\"label_source\":\"html_string.toml:script\""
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

  Scenario: a region candidate with no class at or above tau_d carries the zero-score reason
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir tests/fixtures/regions/grammars"
    Then the exit code is 0
    And stdout contains "{\"language\":\"javascript\",\"coverage\":0.17,\"score\":0.00,\"classes\":0,\"zero_score_reason\":\"no_class_at_or_above_tau_d\",\"grammars\":"
    And stdout contains "{\"language\":\"bash\",\"coverage\":0.78,\"score\":1.81,\"classes\":4,\"grammars\":"
    And stderr is empty
  Scenario: no zero-score reason when every candidate has a class
    When I run "regions tests/fixtures/regions/sources/neutral.txt --grammar-dir tests/fixtures/regions/grammars"
    Then the exit code is 0
    And stdout does not contain "zero_score_reason"
    And stderr is empty
  Scenario: patterns that differ only in a count table's nest are different equivalence classes
    Given a file "nestcls/plain.toml" with:
      """
      [language]
      name = "x"
      extensions = [".x"]
      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "nestcls/nested.toml" with:
      """
      [language]
      name = "x"
      extensions = [".x"]
      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "nestcls/src.x" with:
      """
      f(a, b)
      """
    When I run "regions nestcls/src.x --grammar-dir nestcls --jsonl --evidence --param tau_d=0"
    Then the exit code is 0
    And stdout contains "\"classes\":2"
    And stderr is empty
  Scenario: patterns that differ only in an extent table's nest are different equivalence classes
    Given a file "nestext/plain.toml" with:
      """
      [language]
      name = "x"
      extensions = [".x"]
      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", "("]
      [[patterns.extent]]
      field = "end_of"
      open = "("
      close = ")"
      """
    And a file "nestext/nested.toml" with:
      """
      [language]
      name = "x"
      extensions = [".x"]
      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", "("]
      [[patterns.extent]]
      field = "end_of"
      open = "("
      close = ")"
      nest = "all"
      """
    And a file "nestext/src.x" with:
      """
      f(a, b)
      """
    When I run "regions nestext/src.x --grammar-dir nestext --jsonl --evidence --param tau_d=0"
    Then the exit code is 0
    And stdout contains "\"classes\":2"
    And stderr is empty
  Scenario: evidence explains a zero score at full coverage
    When I run "regions tests/fixtures/regions/sources/heredoc.sh --grammar-dir examples/grammars --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"zero_score_reason\":\"no_class_at_or_above_tau_d\""
    And stdout contains "\"classes\":0"
    And stderr is empty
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
        <file|->  Source file path, or '-' to read from standard input

      Flags:
            --grammar-dir <dir>   Grammar directory (default: .lasp/grammars); every grammar runs
            --weights <file>      Specificity weights table (default: .lasp/weights.toml when present)
            --param <name=value>  Override a threshold; repeatable (window, min_cov, margin, ...)
            --jsonl               Emit NDJSON: one params record, then region records
            --evidence            With --jsonl, add one evidence record per non-blank line

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit
      """
    And stderr is empty

  Scenario: the shipped grammars explain a bash script's Python heredoc
    When I run "regions tests/fixtures/polyglot/mixed/tool.sh --grammar-dir examples/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":45,\"end_line\":151,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"label\":\"python3\",\"label_source\":\"bash.toml:heredoc\""
    And stderr is empty

  Scenario: a Markdown file with a bash fence and prose explains the fence as bash
    When I run "regions tests/fixtures/polyglot/mixed/doc.md --grammar-dir examples/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":5,\"outcome\":\"prose\""
    And stdout contains "\"line\":6,\"end_line\":7,\"outcome\":\"explained\",\"language\":\"bash\""
    And stdout contains "\"label\":\"bash\",\"label_source\":\"markdown.toml:fence\""
    And stdout contains "\"line\":8,\"end_line\":11,\"outcome\":\"prose\""
    And stderr is empty

  Scenario: an HTML page with style and script blocks explains CSS, JavaScript and JSON
    When I run "regions tests/fixtures/polyglot/mixed/page.html --grammar-dir examples/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":5,\"end_line\":5,\"outcome\":\"explained\",\"language\":\"css\""
    And stdout contains "\"line\":10,\"end_line\":12,\"outcome\":\"ambiguous\",\"languages\":[\"javascript\",\"typescript\"]"
    And stdout contains "\"line\":15,\"end_line\":15,\"outcome\":\"ambiguous\",\"languages\":[\"json\",\"typescript\"]"
    And stdout contains "\"line\":18,\"end_line\":18,\"outcome\":\"unknown\""
    And stderr is empty
  # grammar-model-core: the Markdown embed run pinned before the structural-equality refactor.
  Scenario: existing-syntax Markdown run is pinned (grammar-model-core)
    Given a file "embed.md" with:
      """
      # Notes

      Some prose here.

      ```python
      import os

      def size(items, key):
          return len(items)
      ```

      More prose.
      """
    When I run "regions embed.md --grammar-dir [ROOT]/examples/grammars --jsonl"
    Then the exit code is 0
    And stdout contains "\"line\":1,\"end_line\":5,\"outcome\":\"unknown\""
    And stdout contains "\"line\":6,\"end_line\":9,\"outcome\":\"explained\",\"language\":\"python\""
    And stdout contains "\"label\":\"python\",\"label_source\":\"markdown.toml:fence\""
    And stdout contains "\"line\":10,\"end_line\":13,\"outcome\":\"unknown\""
    And stderr is empty
  # Pattern equivalence for classes, pinned before the structural-equality refactor.
  Scenario: patterns differing only in an optional flag are two classes (grammar-model-core)
    Given a file "g1.toml" with:
      """
      [language]
      name = "x"
      [keywords]
      kw = ["fn"]
      [[patterns]]
      type = "p"
      sequence = ["fn", "$n:IDENTIFIER"]
      """
    And a file "g2.toml" with:
      """
      [language]
      name = "x"
      [keywords]
      kw = ["fn"]
      [[patterns]]
      type = "p"
      sequence = ["fn", "$n:IDENTIFIER?"]
      """
    And a file "s.txt" with:
      """
      fn add
      """
    When I run "regions s.txt --grammar-dir . --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"classes\":2"
    And stderr is empty

  Scenario: patterns differing only in one literal's text are two classes (grammar-model-core)
    Given a file "g1.toml" with:
      """
      [language]
      name = "x"
      [keywords]
      kw = ["fn"]
      [[patterns]]
      type = "p"
      sequence = ["fn", "add"]
      """
    And a file "g2.toml" with:
      """
      [language]
      name = "x"
      [keywords]
      kw = ["fn"]
      [[patterns]]
      type = "p"
      sequence = ["fn", "sub"]
      """
    And a file "s.txt" with:
      """
      fn add
      fn sub
      """
    When I run "regions s.txt --grammar-dir . --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"classes\":2"
    And stderr is empty

  Scenario: identical patterns with different type and capture names are one class (grammar-model-core)
    Given a file "g1.toml" with:
      """
      [language]
      name = "x"
      [keywords]
      kw = ["fn"]
      [[patterns]]
      type = "a"
      sequence = ["fn", "$x:IDENTIFIER"]
      """
    And a file "g2.toml" with:
      """
      [language]
      name = "x"
      [keywords]
      kw = ["fn"]
      [[patterns]]
      type = "b"
      sequence = ["fn", "$y:IDENTIFIER"]
      """
    And a file "s.txt" with:
      """
      fn add
      """
    When I run "regions s.txt --grammar-dir . --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"classes\":1"
    And stderr is empty
  Scenario: region evidence weighs bytes, so a Cyrillic line weighs its UTF-8 length
    Given a file "g/bash.toml" with:
      """
      [language]
      name = "bash"
      extensions = [".sh"]
      [keywords]
      command = ["echo"]
      [[patterns]]
      type = "command"
      sequence = ["echo", "$arg:IDENTIFIER"]
      """
    And a file "a.sh" with:
      """
      echo hi
      @@@@@@
      """
    And a file "b.sh" with:
      """
      echo hi
      привет
      """
    When I run "regions a.sh --grammar-dir g --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"outcome\":\"explained\",\"language\":\"bash\",\"candidates\":[{\"language\":\"bash\",\"coverage\":0.50,"
    And stderr is empty
    When I run "regions b.sh --grammar-dir g --jsonl --evidence"
    Then the exit code is 0
    And stdout contains "\"outcome\":\"explained\",\"language\":\"bash\",\"candidates\":[{\"language\":\"bash\",\"coverage\":0.33,"
    And stderr is empty
