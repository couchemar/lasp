Feature: Grammar load errors
  Scenario: a non-ASCII range endpoint in a char set is accepted as a code-point range
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/charset_nonascii_range.toml"
    Then the exit code is 0
    And stderr is empty
  Scenario: a Cyrillic char-set range is accepted as a code-point range
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/charset_old_workaround.toml"
    Then the exit code is 0
    And stderr is empty
  Scenario: a char-set range whose endpoints run high-to-low by code point is InvalidCharSet
    Given a file "g.toml" with:
      """
      [language]
      name = "bad"

      [tokens]
      extends = "c_family"

      [tokens.fragments]
      ident_first = { one_of = "é-a" }
      ident_rest  = { zero_or_more = "a-z" }

      [[patterns]]
      type = "symbol"
      sequence = ["$name:IDENTIFIER"]
      """
    Given a file "s.txt" with:
      """
      x
      """
    When I run "parse s.txt -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] invalid char set: ranges must run low-to-high by code point, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed): g.toml\n"

  Scenario: parse -g rejects a pattern type that is not a string
    When I run "parse tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_type.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammars_err/crash_type.toml\n"
  Scenario: query -g rejects a pattern type that is not a string
    When I run "query function tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_type.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammars_err/crash_type.toml\n"
  Scenario: parse-dir --grammar-dir rejects a pattern type that is not a string
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammar_dirs_bad/crash_type"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammar_dirs_bad/crash_type/bad.toml\n"
  Scenario: the default grammar directory rejects a pattern type that is not a string
    Given the working directory "tests/fixtures/cwd/crash_type"
    When I run "parse a.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: .lasp/grammars/bad.toml\n"
  Scenario: parse -g rejects a constraint depth of 300
    When I run "parse tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_depth.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammars_err/crash_depth.toml\n"
  Scenario: query -g rejects a constraint depth of 300
    When I run "query function tests/fixtures/dir_sample/a.erl -g tests/fixtures/grammars_err/crash_depth.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammars_err/crash_depth.toml\n"
  Scenario: parse-dir --grammar-dir rejects a constraint depth of 300
    When I run "parse-dir tests/fixtures/dir_sample --grammar-dir tests/fixtures/grammar_dirs_bad/crash_depth"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammar_dirs_bad/crash_depth/bad.toml\n"
  Scenario: the default grammar directory rejects a constraint depth of 300
    Given the working directory "tests/fixtures/cwd/crash_depth"
    When I run "parse a.erl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): .lasp/grammars/bad.toml\n"
  Scenario: stdin parse with a non-string pattern type reports the exact message
    When I run "parse - -g tests/fixtures/grammars_err/crash_type.toml" with stdin:
      """
      fn add(a) {}
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for 'patterns[].type': expected a string: tests/fixtures/grammars_err/crash_type.toml\n"
  Scenario: stdin parse with a constraint depth of 300 reports the exact message
    When I run "parse - -g tests/fixtures/grammars_err/crash_depth.toml" with stdin:
      """
      fn add(a) {}
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid constraint depth (expected an integer from 0 to 255): tests/fixtures/grammars_err/crash_depth.toml\n"

  Scenario: an empty [language] name is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/empty_language_name.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for '[language] name': expected a non-empty string: tests/fixtures/grammars_err/empty_language_name.toml\n"

  Scenario: a whitespace-only [language] name is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/whitespace_language_name.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for '[language] name': expected a non-empty string: tests/fixtures/grammars_err/whitespace_language_name.toml\n"
  Scenario: a capture named like an event field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_capture.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid capture name 'unclosed': reserved for an event field: tests/fixtures/grammars_err/reserved_capture.toml\n"
  Scenario: a count field named like an event field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_count.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid field name 'start': reserved for an event field: tests/fixtures/grammars_err/reserved_count.toml\n"
  Scenario: an extent field named like an event field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid field name 'end': reserved for an event field: tests/fixtures/grammars_err/reserved_extent.toml\n"

  Scenario: a capture named like the pattern field is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/reserved_capture_pattern.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid capture name 'pattern': reserved for an event field: tests/fixtures/grammars_err/reserved_capture_pattern.toml\n"
  Scenario: an embed table on a pattern without an extent is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_no_extent.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid [[patterns.embed]]: the pattern has no [[patterns.extent]]: tests/fixtures/grammars_err/embed_no_extent.toml\n"
  Scenario: an embed label that names no capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_label_not_capture.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid [[patterns.embed]] label: it must name a capture of the pattern: tests/fixtures/grammars_err/embed_label_not_capture.toml\n"
  Scenario: an embed from value other than next_line or end is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_bad_from.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid value for '[[patterns.embed]] from': expected \"next_line\" or \"end\": tests/fixtures/grammars_err/embed_bad_from.toml\n"
  Scenario: two embed tables on one pattern are a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/embed_duplicate.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: at most one [[patterns.embed]] table is allowed per pattern: tests/fixtures/grammars_err/embed_duplicate.toml\n"
  Scenario: terminator together with terminator_capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_both.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] cannot combine terminator_capture with terminator or open/close: tests/fixtures/grammars_err/terminator_both.toml\n"
  Scenario: terminator_capture together with open/close is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_capture_balanced.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] cannot combine terminator_capture with terminator or open/close: tests/fixtures/grammars_err/terminator_capture_balanced.toml\n"
  Scenario: terminator together with open/close is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_with_balanced.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] cannot combine terminator with open/close: tests/fixtures/grammars_err/terminator_with_balanced.toml\n"
  Scenario: a char_class_run kind is a load error naming the replacement parts
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/removed_char_class_run.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: char_class_run was removed; use one_of, zero_or_more or one_or_more (see AGENT_USAGE.md \"Tokens section\"): tests/fixtures/grammars_err/removed_char_class_run.toml\n"
  Scenario: a number_run kind is a load error naming the replacement parts
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/removed_number_run.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: number_run was removed; use match with optional parts: tests/fixtures/grammars_err/removed_number_run.toml\n"
  Scenario: a delimited_span kind is a load error naming the replacement parts
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/removed_delimited_span.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: delimited_span was removed; use text and until: tests/fixtures/grammars_err/removed_delimited_span.toml\n"
  Scenario: a literal_set kind is a load error naming the replacement parts
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/removed_literal_set.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: literal_set was removed; use choice, or one_of for single bytes: tests/fixtures/grammars_err/removed_literal_set.toml\n"
  Scenario: an unknown preset name lists the shipped presets
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/ext_unknown_preset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] extends: unknown preset \"bogus\" (available: c_family): tests/fixtures/grammars_err/ext_unknown_preset.toml\n"
  Scenario: removing an unknown kind names it
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/ext_unknown_remove.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] remove: no kind \"bogus\" to remove: tests/fixtures/grammars_err/ext_unknown_remove.toml\n"
  Scenario: removing a fragment name is not a kind removal
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/ext_remove_fragment.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] remove: no kind \"digits\" to remove: tests/fixtures/grammars_err/ext_remove_fragment.toml\n"
  Scenario: a kind named like a class with another class is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/class_conflict.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] kind \"number\" is named like a class, so its class must be \"number\": tests/fixtures/grammars_err/class_conflict.toml\n"
  Scenario: an unknown class name lists the classes
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/class_unknown.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] unknown class at word.class (identifier, keyword, symbol, string, number, operator, delimiter): tests/fixtures/grammars_err/class_unknown.toml\n"
  Scenario: a non-part kind value names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_invalid_token_section.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] expected a part (string or one-key table) or a table with match = [...] at k: tests/fixtures/grammars_err/diag_invalid_token_section.toml\n"
  Scenario: an unknown part key names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_unknown_part.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] unknown part key at k.bogus: tests/fixtures/grammars_err/diag_unknown_part.toml\n"
  Scenario: a part with two keys names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_ambiguous.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] a part has exactly one key at k: tests/fixtures/grammars_err/diag_ambiguous.toml\n"
  Scenario: an empty match list names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_empty_match_list.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] the list is empty at k.match: tests/fixtures/grammars_err/diag_empty_match_list.toml\n"
  Scenario: an empty text names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_empty_text.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] text must not be empty at k.text: tests/fixtures/grammars_err/diag_empty_text.toml\n"
  Scenario: an empty char set says the set is empty
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_empty_charset.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] empty character set at k.one_of: tests/fixtures/grammars_err/diag_empty_charset.toml\n"
  Scenario: an empty until close names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_empty_until.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] until needs a non-empty close at k.until: tests/fixtures/grammars_err/diag_empty_until.toml\n"
  Scenario: a multi-byte until escape names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_bad_until_escape.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] until escape must be exactly one character at k.until.escape: tests/fixtures/grammars_err/diag_bad_until_escape.toml\n"
  Scenario: a nullable kind match names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_nullable.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] the match can accept nothing (a token must be at least one byte) at k: tests/fixtures/grammars_err/diag_nullable.toml\n"
  Scenario: an oversized kind match names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_too_large.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] match too large (max 255 instructions) at k.match[254]: tests/fixtures/grammars_err/diag_too_large.toml\n"
  Scenario: a too-deep fragment chain names its TOML path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_too_deep.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] too deeply nested (max 32) at fragments.f33: tests/fixtures/grammars_err/diag_too_deep.toml\n"
  Scenario: a capture naming an undeclared kind is an invalid kind name
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_bad_capture_kind.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid kind name, expected IDENTIFIER, NUMBER, or STRING: tests/fixtures/grammars_err/diag_bad_capture_kind.toml\n"
  Scenario: a fragment cycle names the chain
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_fragment_cycle.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] fragment cycle: a -> b -> a: tests/fixtures/grammars_err/diag_fragment_cycle.toml\n"
  Scenario: a cycle created by an extends override names the chain
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_fragment_cycle_extends.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] fragment cycle: digits -> digits: tests/fixtures/grammars_err/diag_fragment_cycle_extends.toml\n"
  Scenario: an unknown fragment reference names its path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_unknown_fragment.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] unknown fragment \"nope\" at k: tests/fixtures/grammars_err/diag_unknown_fragment.toml\n"
  Scenario: an unknown fragment reference inside nested parts names the full path
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_unknown_fragment_nested.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] unknown fragment \"nope\" at k.match[1].optional[1]: tests/fixtures/grammars_err/diag_unknown_fragment_nested.toml\n"
  Scenario: a fragment named like a kind conflicts
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_fragment_conflict_kind.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] fragment name conflict at fragments.k, the name is also a kind: tests/fixtures/grammars_err/diag_fragment_conflict_kind.toml\n"
  Scenario: a fragment named like a class conflicts
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_fragment_conflict_class.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] fragment name conflict at fragments.string, the name is also a class: tests/fixtures/grammars_err/diag_fragment_conflict_class.toml\n"
  Scenario: a fragment reference with a parameter key is an unknown part key
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_fragment_param.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] unknown part key at fragments.a.match: tests/fixtures/grammars_err/diag_fragment_param.toml\n"
  Scenario: a pattern naming a fragment is an invalid kind name
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/diag_fragment_as_kind.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid kind name, expected IDENTIFIER, NUMBER, or STRING: tests/fixtures/grammars_err/diag_fragment_as_kind.toml\n"
  Scenario: a terminator_capture that names no capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/terminator_capture_not_capture.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid '[[patterns.extent]] terminator_capture': it must name a capture of the pattern: tests/fixtures/grammars_err/terminator_capture_not_capture.toml\n"
  Scenario: a leading comment table without a kind is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/doc_table_invalid.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.leading_comment]] must declare non-empty kind (1-32 bytes) and field (1-64 bytes) strings; join is an optional 1-8 byte string: tests/fixtures/grammars_err/doc_table_invalid.toml\n"
  Scenario: more than four leading comment tables is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/doc_table_too_many.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: too many [[patterns.leading_comment]] tables (max 4): tests/fixtures/grammars_err/doc_table_too_many.toml\n"
  Scenario: a leading comment field named like a capture is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/doc_table_duplicate.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.leading_comment]] field duplicates a capture, count, extent or earlier leading comment field: tests/fixtures/grammars_err/doc_table_duplicate.toml\n"
  Scenario: a leading comment field named like an event key is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/doc_table_reserved.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid field name 'type': reserved for an event field: tests/fixtures/grammars_err/doc_table_reserved.toml\n"
  Scenario: a leading comment kind that is not in comments.kinds is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/doc_prefix_not_declared.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.leading_comment]] kind is not declared in [comments.kinds]: tests/fixtures/grammars_err/doc_prefix_not_declared.toml\n"
  Scenario: a kind prefix that is also a line prefix is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/doc_prefix_conflict.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] a prefix is listed twice, in `line` and a kind or in two kinds, or equals the block opener: tests/fixtures/grammars_err/doc_prefix_conflict.toml\n"
  Scenario: a comment kind whose value is not an array is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comment_kinds_invalid.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments.kinds] must be a table of kind name (1-32 bytes) to an array of prefix strings: tests/fixtures/grammars_err/comment_kinds_invalid.toml\n"
  Scenario: more than eight comment kinds is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comment_kinds_too_many.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments.kinds] too many kinds (max 8): tests/fixtures/grammars_err/comment_kinds_too_many.toml\n"
  Scenario: a comment kind named like a Class is a load error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars_err/comment_kind_reserved.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] kind name \"string\" is reserved (extends, remove, fragments): tests/fixtures/grammars_err/comment_kind_reserved.toml\n"

  Scenario: a bracket pair with equal open and close is a load error
    Given a file "bad_brackets.g.toml" with:
      """
      [brackets.bad]
      open = "("
      close = "("

      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]
      """
    When I run "parse - -g bad_brackets.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "[brackets] a pair needs different open and close strings of 1-8 bytes"

  Scenario: a bracket pair both declared and listed in remove is a load error
    Given a file "bad_redeclare_remove.g.toml" with:
      """
      [brackets]
      extends = "c_family"
      remove = ["paren"]

      [brackets.paren]
      open = "<"
      close = ">"

      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]
      """
    When I run "parse - -g bad_redeclare_remove.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "[brackets] \"paren\" is declared and listed in remove"

  Scenario: an unknown brackets preset is a load error
    Given a file "bad_preset.g.toml" with:
      """
      [brackets]
      extends = "bogus"

      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]
      """
    When I run "parse - -g bad_preset.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "[brackets] extends: unknown preset"

  Scenario: removing an unknown bracket pair is a load error
    Given a file "bad_remove.g.toml" with:
      """
      [brackets]
      extends = "c_family"
      remove = ["nope"]

      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]
      """
    When I run "parse - -g bad_remove.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "[brackets] remove: no pair \"nope\" to remove"
  Scenario: removing a bracket pair without extends names the removed entry
    Given a file "bad_remove_noext.g.toml" with:
      """
      [brackets]
      remove = ["paren"]
      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]
      """
    When I run "parse - -g bad_remove_noext.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "[brackets] remove: \"paren\" needs extends: without extends the section has no base"

  Scenario: a bad nest value is a load error
    Given a file "bad_nest.g.toml" with:
      """
      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "bogus"
      """
    When I run "parse - -g bad_nest.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "nest must be \"none\", \"all\" or an array of distinct [brackets] pair names"

  Scenario: nest on a terminator extent is a load error
    Given a file "bad_nest_term.g.toml" with:
      """
      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]

      [[patterns.extent]]
      field = "body"
      terminator = "end"
      nest = "all"
      """
    When I run "parse - -g bad_nest_term.g.toml" with stdin:
      """
      x
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "[[patterns.extent]] nest requires balanced mode (open/close)"

  Scenario: an explicit nest = "none" on a terminator extent is accepted
    Given a file "nest_none_term.g.toml" with:
      """
      [[patterns]]
      type = "x"
      sequence = ["IDENTIFIER"]

      [[patterns.extent]]
      field = "body"
      terminator = "end"
      nest = "none"
      """
    When I run "parse - -g nest_none_term.g.toml --jsonl" with stdin:
      """
      x end
      """
    Then the exit code is 0
    And stderr is empty
  Scenario: a blocks indentation key of the wrong type is ignored
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]
      [blocks]
      open = "{"
      close = "}"
      indentation = 1
      """
    When I run "parse - -g grammar.toml --jsonl" with stdin:
      """
      fn a(x) { fn b(y) }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 0.56, "col": 0, "name": "a" }
      { "type": "function", "start": 10, "end": 15, "line": 1, "confidence": 0.56, "col": 10, "block_start": 8, "name": "b" }
      """
    And stderr is empty
  Scenario: a negative weights block value is ignored
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]
      [blocks]
      open = "{"
      close = "}"
      [weights]
      block = -1.0
      """
    When I run "parse - -g grammar.toml --jsonl" with stdin:
      """
      fn a(x) { fn b(y) }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 0.56, "col": 0, "name": "a" }
      { "type": "function", "start": 10, "end": 15, "line": 1, "confidence": 0.56, "col": 10, "block_start": 8, "name": "b" }
      """
    And stderr is empty
  Scenario: a non-numeric weights block value is ignored
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]
      [blocks]
      open = "{"
      close = "}"
      [weights]
      block = "x"
      """
    When I run "parse - -g grammar.toml --jsonl" with stdin:
      """
      fn a(x) { fn b(y) }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 0.56, "col": 0, "name": "a" }
      { "type": "function", "start": 10, "end": 15, "line": 1, "confidence": 0.56, "col": 10, "block_start": 8, "name": "b" }
      """
    And stderr is empty
  # named-collection-merge: remove/add errors of the named collections, pinned.
  Scenario: removing a pair without extends names the first entry
    Given a file "g.toml" with:
      """
      [brackets]
      remove = ["square"]
      [[patterns]]
      type = "p"
      sequence = ["x"]
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [brackets] remove: \"square\" needs extends: without extends the section has no base: g.toml\n"

  Scenario: extending an unnamed preset is an error that names the preset
    Given a file "g.toml" with:
      """
      [brackets]
      extends = "other"
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [brackets] extends: unknown preset \"other\" (available: c_family): g.toml\n"

  Scenario: a pair both declared and removed is an error
    Given a file "g.toml" with:
      """
      [brackets]
      extends = "c_family"
      remove = ["square"]
      [brackets.square]
      open = "["
      close = "]"
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [brackets] \"square\" is declared and listed in remove: g.toml\n"

  Scenario: a kind both declared and removed is an error
    Given a file "g.toml" with:
      """
      [tokens]
      extends = "c_family"
      remove = ["number"]
      number = { one_or_more = "0-9" }
      [[patterns]]
      type = "p"
      sequence = ["$x:IDENTIFIER"]
      """
    When I run "parse - -g g.toml" with stdin:
      """
      42
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] \"number\" is declared and listed in remove: g.toml\n"

  Scenario: removing a kind without extends names the first entry
    Given a file "g.toml" with:
      """
      [tokens]
      remove = ["number"]
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] remove: \"number\" needs extends: without extends the section has no base: g.toml\n"

  Scenario: a remove without extends is reported before a malformed kind
    Given a file "g.toml" with:
      """
      [tokens]
      remove = ["x"]
      bad = { nope = "x" }
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] remove: \"x\" needs extends: without extends the section has no base: g.toml\n"

  Scenario: a remove without extends is reported before a malformed pair
    Given a file "g.toml" with:
      """
      [brackets]
      remove = ["x"]
      bad = { open = "(", close = "(" }
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [brackets] remove: \"x\" needs extends: without extends the section has no base: g.toml\n"

  Scenario: duplicate count field wins over an empty open delimiter
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["identifier", "$x:IDENTIFIER"]

      [[patterns.count]]
      field = "x"
      open = ""
      close = ")"
      separator = ","
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.count]] field duplicates a capture or earlier count field: g.toml\n"

  Scenario: extent delimiter wins over a duplicate extent field
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["identifier", "$x:IDENTIFIER"]

      [[patterns.extent]]
      field = "x"
      open = ""
      close = ")"
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] open/close/terminator must be 1-8 bytes: g.toml\n"

  Scenario: a 9-byte extent terminator is rejected
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["identifier"]

      [[patterns.extent]]
      field = "e"
      terminator = "123456789"
      """
    When I run "parse [ROOT]/tests/fixtures/sample.zig -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] open/close/terminator must be 1-8 bytes: g.toml\n"

  Scenario: a grammar file with an ill-formed UTF-8 byte is invalid TOML
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/utf8/bad_spec.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in grammar file: tests/fixtures/utf8/bad_spec.toml\n"

  Scenario: a comment prefix limit counts bytes and says so
    Given a file "long.toml" with:
      """
      [comments]
      line = ["😀😀😀"]
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER", "("]
      """
    When I run "parse long.toml -g long.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [comments] line prefix too long (max 8 bytes): long.toml\n"

  Scenario: a non-ASCII tokens extends value is NotAscii
    Given a file "g.toml" with:
      """
      [tokens]
      extends = "ｃ_family"
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER", "("]
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [tokens] extends: \"ｃ_family\" must be ASCII (byte 0 is not): g.toml\n"

  Scenario: a non-ASCII brackets extends value is NotAscii
    Given a file "g.toml" with:
      """
      [brackets]
      extends = "c_ｆamily"
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER", "("]
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [brackets] extends: \"c_ｆamily\" must be ASCII (byte 2 is not): g.toml\n"

  Scenario: a non-ASCII class name is NotAscii
    Given a file "g.toml" with:
      """
      [tokens]
      w = { one_of = "a", class = "ｏperator" }
      [[patterns]]
      type = "t"
      sequence = ["w"]
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: w.class: \"ｏperator\" must be ASCII (byte 0 is not): g.toml\n"

  Scenario: a non-ASCII language role is NotAscii
    Given a file "g.toml" with:
      """
      [language]
      role = "ｐrose"
      [[patterns]]
      type = "t"
      sequence = ["fn"]
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [language] role: \"ｐrose\" must be ASCII (byte 0 is not): g.toml\n"

  Scenario: a non-ASCII position is NotAscii
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "t"
      sequence = ["fn"]
      position = "ｓtart"
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: patterns[].position: \"ｓtart\" must be ASCII (byte 0 is not): g.toml\n"

  Scenario: a non-ASCII count nest value is NotAscii
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "t"
      sequence = ["fn"]
      [[patterns.count]]
      field = "n"
      open = "("
      close = ")"
      separator = ","
      nest = "ａll"
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.count]] nest: \"ａll\" must be ASCII (byte 0 is not): g.toml\n"

  Scenario: a non-ASCII extent nest value is NotAscii
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "t"
      sequence = ["fn"]
      [[patterns.extent]]
      field = "e"
      open = "("
      close = ")"
      nest = "ａll"
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: [[patterns.extent]] nest: \"ａll\" must be ASCII (byte 0 is not): g.toml\n"

  Scenario: a non-ASCII embed source is NotAscii
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "t"
      sequence = ["fn"]
      [[patterns.extent]]
      field = "e"
      open = "("
      close = ")"
      [[patterns.embed]]
      from = "ｅnd"
      """
    When I run "parse g.toml -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: patterns[].embed.from: \"ｅnd\" must be ASCII (byte 0 is not): g.toml\n"
