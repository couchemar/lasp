Feature: CLI usage errors
  Scenario: jsonl and names-only are mutually exclusive
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: --jsonl and --names-only are mutually exclusive"

  Scenario: jsonl is rejected on version
    When I run "--jsonl --version"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: --jsonl is only supported on parse, parse-dir, and query commands"
  Scenario: parse of a missing file fails
    When I run "parse nonexistent.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: file not found: nonexistent.zig"
  Scenario: parse with a missing grammar file fails
    When I run "parse tests/fixtures/sample.zig --grammar nonexistent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: file not found: nonexistent.toml"
  Scenario: parse with a malformed grammar fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/malformed.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: invalid TOML syntax in grammar file: tests/fixtures/grammars/malformed.toml"
  Scenario: parse with an invalid position value fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/invalid_position.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: invalid position value, expected 'start'"
  Scenario: query without a selector fails
    When I run "query"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: query command requires a selector string"
  Scenario: query without a grammar fails
    When I run "query function tests/fixtures/sample.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: query command requires --grammar/-g flag"
  Scenario: parse with an out-of-range prior fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/bad_prior.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "prior must be greater than 0.0 and at most 2.0"
  Scenario: query with an out-of-range prior fails
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars/bad_prior.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "prior must be greater than 0.0 and at most 2.0"
  Scenario: parse with a nan prior fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/bad_prior_nan.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "prior must be greater than 0.0 and at most 2.0"
  Scenario: parse with a nan weight fails
    When I run "parse tests/fixtures/sample.zig --grammar tests/fixtures/grammars/bad_weights_nan.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid weight value, weights must be finite and non-negative, and min_confidence must be between 0 and 1: tests/fixtures/grammars/bad_weights_nan.toml\n"
  Scenario: grammar charset error is one exact line on parse
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must run low-to-high by code point, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: grammar charset error is one exact line on stdin parse
    When I run "parse - -g tests/fixtures/grammars_err/bad_charset.toml" with stdin:
      """
      a
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must run low-to-high by code point, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: grammar charset error is one exact line on query
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must run low-to-high by code point, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): tests/fixtures/grammars_err/bad_charset.toml\n"
  Scenario: comments grammar error has one prefix
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_comments.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] line must be an array of strings: tests/fixtures/grammars_err/bad_comments.toml\n"
  Scenario: malformed TOML grammar has one prefix
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/bad_toml.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in grammar file: tests/fixtures/grammars_err/bad_toml.toml\n"
  Scenario: unrecognized flag has one prefix
    When I run "parse tests/fixtures/sample.zig --bogus"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"
  Scenario: jsonl with names-only has exactly one error line
    When I run "parse tests/fixtures/sample.zig --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl and --names-only are mutually exclusive\n"
  Scenario: jsonl with version has exactly one error line
    When I run "--jsonl --version"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl is only supported on parse, parse-dir, and query commands\n"
  Scenario: malformed query selector has one prefix
    When I run "query function[ tests/fixtures/sample.zig -g tests/fixtures/grammars_err/good.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: missing field name in attribute condition\n"
  Scenario: query without a grammar has exactly one error line
    When I run "query function tests/fixtures/sample.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: query command requires --grammar/-g flag\n"
  Scenario: alternatives on query has one prefix
    When I run "query function tests/fixtures/sample.zig -g tests/fixtures/grammars_err/good.toml --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is supported on the parse command only\n"
  Scenario: missing source file yields two lines with one prefix each
    When I run "parse tests/fixtures/definitely_missing_source.zig"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/definitely_missing_source.zig\nerror: failed to read file: tests/fixtures/definitely_missing_source.zig\n"
  Scenario: missing grammar file yields two lines with one prefix each
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/definitely_missing.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/grammars/definitely_missing.toml\nerror: failed to read grammar file: tests/fixtures/grammars/definitely_missing.toml\n"
  Scenario: missing source file with a valid grammar keeps the two-line structure
    When I run "parse tests/fixtures/definitely_missing_source.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: tests/fixtures/definitely_missing_source.zig\nerror: failed to read file: tests/fixtures/definitely_missing_source.zig\n"
  Scenario: parse-dir rejects names-only with one error line
    When I run "parse-dir tests/fixtures --grammar-dir examples/grammars --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only is not supported on parse-dir\n"
  Scenario: parse-dir with jsonl and names-only reports the mutual-exclusion error
    When I run "parse-dir tests/fixtures --grammar-dir examples/grammars --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl and --names-only are mutually exclusive\n"

  Scenario: a negative weight value is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/neg_weight.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid weight value, weights must be finite and non-negative, and min_confidence must be between 0 and 1: tests/fixtures/grammars_err/neg_weight.toml\n"
  Scenario: a comments section with only block_open is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comments_one_block.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] block_open and block_close must both be present or both absent: tests/fixtures/grammars_err/comments_one_block.toml\n"
  Scenario: a comments line prefix longer than eight bytes is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comments_long_prefix.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] line prefix too long (max 8 bytes): tests/fixtures/grammars_err/comments_long_prefix.toml\n"
  Scenario: more than sixteen comments line prefixes is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comments_many_prefixes.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] too many line prefixes (max 16): tests/fixtures/grammars_err/comments_many_prefixes.toml\n"
  Scenario: a comments block delimiter longer than eight bytes is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comments_long_block.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] block delimiter too long (max 8 bytes): tests/fixtures/grammars_err/comments_long_block.toml\n"
  Scenario: a deprecated exclude field is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/deprecated_exclude.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: deprecated field (exclude/not_preceded_by), use [[patterns.constraints]] instead: tests/fixtures/grammars_err/deprecated_exclude.toml\n"
  Scenario: language extensions that is not an array is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/extensions_not_array.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [language] extensions must be an array of non-empty strings: tests/fixtures/grammars_err/extensions_not_array.toml\n"
  Scenario: node without a value is one error line
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/good.toml --node"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node requires a value\n"
  Scenario: an unknown command is one error line
    When I run "frobnicate"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized command\n"
  Scenario: a leading flag before the command names the flag
    When I run "-g x parse"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: expected a command before -g\n"
  Scenario: a leading flag with help names the flag
    When I run "-g x --help"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: expected a command before -g\n"
  Scenario: jsonl with help is one error line
    When I run "--jsonl --help"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --jsonl is only supported on parse, parse-dir, and query commands\n"

  Scenario: field on version is rejected
    When I run "version --field x"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format is only supported on parse, parse-dir, query, and enclosing commands\n"

  Scenario: format on help is rejected
    When I run "help --format x"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format is only supported on parse, parse-dir, query, and enclosing commands\n"
  # Review follow-ups (failing first). Finding 7a: the missing-value error names the flag.
  Scenario: grammar without a value names the flag
    When I run "parse tests/fixtures/sample.zig -g"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --grammar requires a value\n"
  Scenario: short node flag without a value names the long flag
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml -n"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node requires a value\n"
  Scenario: format without a value names the flag
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --format"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --format requires a value\n"
  Scenario: grammar-dir without a value names the flag
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --grammar-dir requires a value\n"
  # Finding 7b: a following flag spelling is a missing value.
  Scenario: field followed by a short flag is a missing value
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field -n"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field requires a value\n"
  Scenario: node followed by a long flag is a missing value
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node --jsonl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node requires a value\n"
  Scenario: grammar followed by a flag is a missing value
    When I run "parse tests/fixtures/sample.zig -g --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --grammar requires a value\n"
  Scenario: a template starting with a dash is still a value
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node pub_function --format -{name}"
    Then the exit code is 0
    And stdout is "-add\n"
    And stderr is empty

  Scenario: provenance with names-only is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --provenance --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --provenance is only valid with JSON output\n"
  Scenario: provenance with a field is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --provenance --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --provenance is only valid with JSON output\n"
  Scenario: provenance with a format is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --provenance --format {name}"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --provenance is only valid with JSON output\n"

  Scenario: tokens with provenance is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --provenance"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --provenance are mutually exclusive\n"
  Scenario: tokens with names-only is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --names-only are mutually exclusive\n"
  Scenario: tokens with field is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --field are mutually exclusive\n"
  Scenario: tokens with format is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --format x"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --format are mutually exclusive\n"
  Scenario: tokens with alternatives is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --alternatives are mutually exclusive\n"
  Scenario: tokens with resemble is rejected
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --resemble"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --resemble are mutually exclusive\n"
  Scenario: grammar file flag on parse-dir is reported before a missing directory
    When I run "parse-dir nonexistent_dir -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: -g/--grammar is not supported on parse-dir; use --grammar-dir\n"
  Scenario: help wins over the grammar file flag on parse-dir
    When I run "parse-dir tests/fixtures/dir_sample -g tests/fixtures/grammars/zig.toml --help"
    Then the exit code is 0
    And stdout contains "lasp parse-dir - parse all files in a directory"
    And stderr is empty
  Scenario: a flag conflict is reported before the grammar requirement
    When I run "parse tests/fixtures/sample.zig --alternatives --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is only valid with JSON output\n"
  Scenario: tokens on parse-dir is rejected
    When I run "parse-dir tests/fixtures/dir_sample --tokens"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens is only supported on parse\n"
  Scenario: tokens on query is an unrecognized flag
    When I run "query * tests/fixtures/sample.zig --tokens"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"

  Scenario: token-text without tokens is a usage error
    When I run "parse tests/fixtures/sample.zig --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --token-text requires --tokens\n"

  Scenario: token-text without tokens is a usage error even with a grammar
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --token-text requires --tokens\n"

  Scenario: token-text conflict with names-only still reports the tokens conflict
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --tokens --token-text --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens and --names-only are mutually exclusive\n"

  Scenario: token-text on parse-dir is rejected
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir examples/grammars --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --token-text is only supported on parse\n"

  Scenario: token-text on parse-dir reports the forbid before requires
    When I run "parse-dir tests/fixtures/dir_sample --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --token-text is only supported on parse\n"

  Scenario: token-text with tokens on parse-dir reports the tokens forbid
    When I run "parse-dir tests/fixtures/dir_sample --tokens --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --tokens is only supported on parse\n"

  Scenario: token-text on query is an unrecognized flag
    When I run "query * tests/fixtures/sample.zig -g examples/grammars/zig.toml --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"

  Scenario: token-text on enclosing is an unrecognized flag
    When I run "enclosing tests/fixtures/sample.zig 1 -g examples/grammars/zig.toml --token-text"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized flag\n"
