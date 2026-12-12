Feature: calibrate weights table
  Scenario: two-language corpus prints the exact weights table
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars"
    Then the exit code is 0
    And stdout is:
      """
      [meta]
      format = 1
      grammar_dir = "tests/fixtures/calibrate/grammars"
      labeled_files = 4
      skipped = [ { file = "data.dat", reason = "unlabeled" }, { file = "notes.txt", reason = "unlabeled" } ]
      skipped_grammars = [ { grammar = "generic.toml", reason = "no_language" } ]
      no_other_language = []
      [meta.lines]
      erlang = 7
      python = 5
      [[pattern]]
      grammar = "erlang.toml"
      grammar_hash = "af4df0349d82fd39"
      pattern = 0
      type = "call"
      category = "generic"
      n_fire_own = 3
      n_fire_other = 2
      lines_other = 5
      weight = 0.3869
      [[pattern]]
      grammar = "erlang.toml"
      grammar_hash = "af4df0349d82fd39"
      pattern = 1
      type = "export"
      category = "word"
      n_fire_own = 1
      n_fire_other = 1
      lines_other = 5
      weight = 0.6131
      [[pattern]]
      grammar = "erlang.toml"
      grammar_hash = "af4df0349d82fd39"
      pattern = 2
      type = "empty_parens"
      category = "opseq"
      n_fire_own = 1
      n_fire_other = 0
      lines_other = 5
      weight = 1.0000
      [[pattern]]
      grammar = "erlang.toml"
      grammar_hash = "af4df0349d82fd39"
      pattern = 3
      type = "attribute"
      category = "sigil"
      n_fire_own = 1
      n_fire_other = 1
      lines_other = 5
      weight = 0.6131
      [[pattern]]
      grammar = "erlang.toml"
      grammar_hash = "af4df0349d82fd39"
      pattern = 4
      type = "string_list"
      category = "struct"
      n_fire_own = 1
      n_fire_other = 0
      lines_other = 5
      weight = 1.0000
      [[pattern]]
      grammar = "erlang.toml"
      grammar_hash = "af4df0349d82fd39"
      pattern = 5
      type = "ghost"
      category = "word"
      n_fire_own = 0
      n_fire_other = 0
      lines_other = 5
      [[pattern]]
      grammar = "python.toml"
      grammar_hash = "18637c9faef4bbb7"
      pattern = 0
      type = "def"
      category = "word"
      n_fire_own = 1
      n_fire_other = 0
      lines_other = 7
      weight = 1.0000
      [[pattern]]
      grammar = "python.toml"
      grammar_hash = "18637c9faef4bbb7"
      pattern = 1
      type = "call"
      category = "generic"
      n_fire_own = 3
      n_fire_other = 4
      lines_other = 7
      weight = 0.2260
      """
    And stderr is empty
  Scenario: -o writes the table to a file and leaves stdout empty
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars -o /dev/null"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: a file matched by grammars of two languages is skipped as ambiguous
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars_ambiguous"
    Then the exit code is 0
    And stdout contains "skipped = [ { file = \"a.erl\", reason = \"ambiguous\" }, { file = \"data.dat\", reason = \"unlabeled\" }, { file = \"notes.txt\", reason = \"unlabeled\" }, { file = \"sub/b.erl\", reason = \"ambiguous\" } ]\n"
    And stdout contains "labeled_files = 2\n"
    And stderr is empty
  Scenario: a grammar without a language association is listed as skipped
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars"
    Then the exit code is 0
    And stdout contains "skipped_grammars = [ { grammar = \"generic.toml\", reason = \"no_language\" } ]\n"
    And stdout does not contain "grammar = \"generic.toml\"\n"
    And stderr is empty
  Scenario: a prose-role grammar is skipped
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars_prose"
    Then the exit code is 0
    And stdout contains "skipped_grammars = [ { grammar = \"prose.toml\", reason = \"prose_role\" } ]\n"
    And stderr is empty
  Scenario: a corpus with one language gives no measured weight
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/calibrate/grammars_py_only"
    Then the exit code is 0
    And stdout is:
      """
      [meta]
      format = 1
      grammar_dir = "tests/fixtures/calibrate/grammars_py_only"
      labeled_files = 2
      skipped = [ { file = "a.erl", reason = "unlabeled" }, { file = "data.dat", reason = "unlabeled" }, { file = "notes.txt", reason = "unlabeled" }, { file = "sub/b.erl", reason = "unlabeled" } ]
      skipped_grammars = []
      no_other_language = [ "python.toml" ]
      [meta.lines]
      python = 5
      [[pattern]]
      grammar = "python.toml"
      grammar_hash = "feb4aceaa094dc36"
      pattern = 0
      type = "call"
      category = "generic"
      n_fire_own = 3
      n_fire_other = 0
      lines_other = 0
      """
    And stderr is empty
  Scenario: a missing corpus directory is an error
    When I run "calibrate tests/fixtures/calibrate/nope --grammar-dir tests/fixtures/calibrate/grammars"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: directory not found: tests/fixtures/calibrate/nope\n"
  Scenario: --grammar-dir is required
    When I run "calibrate tests/fixtures/calibrate/corpus"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: calibrate command requires --grammar-dir\n"
  Scenario: a corpus with no labeled file is an error
    When I run "calibrate tests/fixtures/dir_txt_only --grammar-dir tests/fixtures/calibrate/grammars"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: no labeled corpus files (check grammar extensions and [language] name)\n"
  Scenario: a grammar that fails to load names its path
    When I run "calibrate tests/fixtures/calibrate/corpus --grammar-dir tests/fixtures/grammar_dirs_bad/broken_toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in grammar file: tests/fixtures/grammar_dirs_bad/broken_toml/broken.toml\n"
  Scenario: calibrate --help prints calibrate help
    When I run "calibrate --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp calibrate - measure per-pattern specificity from a labeled corpus

      Usage:
        lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]

      Arguments:
        <corpus-dir>  Directory of source files to label and measure

      Flags:
            --grammar-dir <dir>  Grammar directory (required); a grammar needs [language] name to be measured
        -o, --output <path>      Write the weights table to a file instead of stdout

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit
      """
    And stderr is empty
