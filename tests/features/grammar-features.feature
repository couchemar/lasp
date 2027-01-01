Feature: grammar features end to end
  Scenario: numeric query on a count field
    When I run "query fn[args>1] tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "fn", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "n": "add", "args": 3 } ] }
      """
    And stderr is empty
  Scenario: names-only on a count field query prints names not counts
    When I run "query fn[args>0] tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      one
      """
    And stderr is empty
  Scenario: brace extent emits a bare integer body field
    When I run "parse tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0, "n": "foo", "body": 37 }, { "type": "function", "start": 38, "end": 51, "line": 4, "confidence": 1.00, "col": 0, "n": "bar", "body": 55 } ] }
      """
    And stderr is empty
  Scenario: terminator extent at column 0
    When I run "parse tests/fixtures/extent_terminator_sample.txt -g tests/fixtures/grammars/extent_terminator.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "clause", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "region": 22 }, { "type": "clause", "start": 23, "end": 28, "line": 5, "confidence": 1.00, "col": 0, "unclosed": true, "region": 36 } ] }
      """
    And stderr is empty
  Scenario: numeric query on an extent field
    When I run "query function[body>50] tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 38, "end": 51, "line": 4, "confidence": 1.00, "col": 0, "n": "bar", "body": 55 } ] }
      """
    And stderr is empty
  Scenario: same-type pattern union emits one primary per construct
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha" }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "col": 0, "name": "beta" }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "col": 0, "callee": "gamma" } ] }
      """
    And stderr is empty
  Scenario: number primitive emits events with full confidence
    When I run "parse tests/fixtures/number_sample.txt -g tests/fixtures/grammars/number.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "num", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0 }, { "type": "decl", "start": 3, "end": 6, "line": 2, "confidence": 1.00, "col": 0, "name": "x" } ] }
      """
    And stderr is empty
  Scenario: alternatives flag attaches alternatives to each event
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha", "alternatives": [ { "type": "decl", "confidence": 1.00, "name": "alpha" } ] }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "col": 0, "name": "beta", "alternatives": [] }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "col": 0, "callee": "gamma", "alternatives": [] } ] }
      """
    And stderr is empty
  Scenario: without the alternatives flag no alternatives key appears
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "name": "alpha" }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "col": 0, "name": "beta" }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "col": 0, "callee": "gamma" } ] }
      """
  Scenario: query rejects the alternatives flag
    When I run "query decl tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "--alternatives is supported on the parse command only"
  Scenario: alternatives flag with names-only is a usage error
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --names-only --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is only valid with JSON output\n"
  Scenario: names-only without the alternatives flag
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      alpha
      beta
      gamma
      """
    And stderr is empty
  Scenario: typed captures and the string wildcard emit values
    When I run "parse tests/fixtures/typed_sample.txt -g tests/fixtures/grammars/typed.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "msg", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "s": "\"hello\"" }, { "type": "num", "start": 8, "end": 10, "line": 2, "confidence": 1.00, "col": 0, "n": "42" }, { "type": "msg", "start": 11, "end": 16, "line": 3, "confidence": 1.00, "col": 0, "s": "\"key\"" } ] }
      """
    And stderr is empty
  Scenario: erlang grammar keeps attribute names as ordinary identifiers elsewhere
    When I run "parse tests/fixtures/erlang_keyword_names.erl -g examples/grammars/erlang.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "module", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "m" }, { "type": "function", "start": 12, "end": 17, "line": 2, "confidence": 1.00, "col": 0, "name": "type" }, { "type": "function", "start": 26, "end": 31, "line": 3, "confidence": 1.00, "col": 0, "name": "spec" }, { "type": "function", "start": 40, "end": 42, "line": 4, "confidence": 1.00, "col": 0, "name": "f" }, { "type": "call", "start": 47, "end": 61, "line": 4, "confidence": 1.00, "col": 7, "callee": "erlang", "name": "module" } ] }
      """
    And stderr is empty
  Scenario: erlang tokens grammar detects a call
    When I run "parse tests/fixtures/sample.erl -g examples/grammars/erlang_tokens.toml --node call"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 1, "end": 15, "line": 1, "confidence": 1.00, "col": 1 } ] }
      """
    And stderr is empty
  Scenario: erlang tokens grammar reads a quoted atom as one quoted event
    When I run "parse - -g examples/grammars/erlang_tokens.toml" with stdin:
      """
      'hello'
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "quoted", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: forth tokens grammar detects a definition
    When I run "parse - -g examples/grammars/forth_tokens.toml" with stdin:
      """
      : double ;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "definition", "start": 0, "end": 8, "line": 1, "confidence": 1.00, "col": 0, "name": "double" } ] }
      """
    And stderr is empty
  Scenario: the shipped erlang grammar resembles its declared identifier kind
    When I run "parse tests/fixtures/sample.erl -g examples/grammars/erlang.toml --resemble"
    Then the exit code is 0
    And stdout contains "\"source\": \"resemblance\", \"resembled_kind\": \"identifier\""
    And stderr is empty
  Scenario: resemble surfaces number resemblance alternatives
    When I run "parse tests/fixtures/resemblance_sample.txt -g tests/fixtures/grammars/resemblance.toml --resemble"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "literal", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0, "alternatives": [ { "type": "number", "confidence": 0.83, "source": "resemblance", "resembled_kind": "number", "membership": 0.83 } ] }, { "type": "literal", "start": 5, "end": 9, "line": 1, "confidence": 1.00, "col": 5, "alternatives": [ { "type": "number", "confidence": 0.83, "source": "resemblance", "resembled_kind": "number", "membership": 0.83 } ] }, { "type": "num", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "col": 10, "alternatives": [ { "type": "number", "confidence": 1.00, "source": "resemblance", "resembled_kind": "number", "membership": 1.00 } ] } ] }
      """
    And stderr is empty
  Scenario: without resemble the resemblance fixture has no alternatives or source
    When I run "parse tests/fixtures/resemblance_sample.txt -g tests/fixtures/grammars/resemblance.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "literal", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }, { "type": "literal", "start": 5, "end": 9, "line": 1, "confidence": 1.00, "col": 5 }, { "type": "num", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "col": 10 } ] }
      """
    And stderr is empty
  Scenario: a grammar without an extent table emits no body field
    When I run "parse tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace_noextent.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0, "n": "foo" }, { "type": "function", "start": 38, "end": 51, "line": 4, "confidence": 1.00, "col": 0, "n": "bar" } ] }
      """
    And stderr is empty
  Scenario: differing extent delimiters give a body equal to the source length
    When I run "parse tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace_bracket.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "n": "foo", "body": 56 }, { "type": "function", "start": 38, "end": 51, "line": 4, "confidence": 1.00, "col": 0, "unclosed": true, "n": "bar", "body": 56 } ] }
      """
    And stderr is empty
  Scenario: names-only on a multi-line string capture is plain unescaped text
    When I run "parse - -g tests/fixtures/grammars/explore_str.toml --names-only" with stdin:
      """
      "a
      b	c"
      """
    Then the exit code is 0
    And stdout is:
      """
      "a
      b	c"
      """
    And stderr is empty
  Scenario: colliding patterns emit every function head
    When I run "parse tests/fixtures/colliding.erl -g tests/fixtures/grammars/colliding_function_call.toml --node function --names-only"
    Then the exit code is 0
    And stdout is:
      """
      ann
      af_atom
      af_int
      af_var
      af_call
      af_list
      """
    And stderr is empty
  Scenario: colliding patterns emit every call site
    When I run "parse tests/fixtures/colliding.erl -g tests/fixtures/grammars/colliding_function_call.toml --node call --names-only"
    Then the exit code is 0
    And stdout is:
      """
      helper
      format
      done
      """
    And stderr is empty
  Scenario: query by function name over colliding patterns
    When I run "query function[name=\"ann\"] tests/fixtures/colliding.erl -g tests/fixtures/grammars/colliding_function_call.toml --names-only"
    Then the exit code is 0
    And stdout is "ann\n"
    And stderr is empty
  Scenario: query by callee over colliding patterns
    When I run "query call[callee=\"helper\"] tests/fixtures/colliding.erl -g tests/fixtures/grammars/colliding_function_call.toml --names-only"
    Then the exit code is 0
    And stdout is "helper\n"
    And stderr is empty
  Scenario: a trailing backslash with a grammar does not abort
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      "abc\"""
    Then the exit code is 0
    And stdout is "{ \"events\": [] }\n"
    And stderr is empty
  Scenario: an escaped dash in a continue set captures the label
    When I run "parse - -g tests/fixtures/grammars/charset_escape.toml" with stdin:
      """
      ```{r setup}
      """
    Then the exit code is 0
    And stdout is "{ \"events\": [ { \"type\": \"chunk\", \"start\": 0, \"end\": 12, \"line\": 1, \"confidence\": 1.00, \"col\": 0, \"label\": \"setup\" } ] }\n"
    And stderr is empty
  Scenario: an escaped dash before a non-ASCII literal does not swallow the closing brace
    When I run "parse - -g tests/fixtures/grammars/charset_escape_nonascii.toml" with stdin:
      """
      ```{r setup}
      """
    Then the exit code is 0
    And stdout is "{ \"events\": [ { \"type\": \"chunk\", \"start\": 0, \"end\": 12, \"line\": 1, \"confidence\": 1.00, \"col\": 0, \"label\": \"setup\" } ] }\n"
    And stderr is empty
  Scenario: a multi-line string capture under jsonl is one parseable line
    When I run "parse - -g tests/fixtures/grammars/explore_str.toml --jsonl" with stdin:
      """
      "a
      b	c"
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "lit", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "s": "\"a\nb\tc\"" }
      """
    And stderr is empty
  Scenario: a multi-line string capture in wrapped parse output
    When I run "parse - -g tests/fixtures/grammars/explore_str.toml" with stdin:
      """
      "a
      b	c"
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "lit", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "s": "\"a\nb\tc\"" } ] }
      """
    And stderr is empty
  Scenario: a multi-line string capture in query output
    When I run "query lit - -g tests/fixtures/grammars/explore_str.toml" with stdin:
      """
      "a
      b	c"
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "lit", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "s": "\"a\nb\tc\"" } ] }
      """
    And stderr is empty
  Scenario: a grammar type name containing a quote gives parseable jsonl
    When I run "parse - -g tests/fixtures/grammars/explore_quote_type.toml --jsonl" with stdin:
      """
      fn foo
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "a\"b", "start": 0, "end": 6, "line": 1, "confidence": 0.43, "col": 0, "name": "foo" }
      """
    And stderr is empty

  Scenario: erlang tokens grammar skips a percent comment with an apostrophe
    When I run "parse - -g examples/grammars/erlang_tokens.toml" with stdin:
      """
      % it's a comment
      foo(bar)
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 17, "end": 25, "line": 2, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty

  Scenario: an unclosed balanced extent is reported
    When I run "parse tests/fixtures/extent_unclosed_sample.txt -g tests/fixtures/grammars/extent_brace.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "n": "foo", "body": 36 }
      """

  Scenario: an extent with no open after the match is unclosed
    When I run "parse tests/fixtures/extent_no_open_sample.txt -g tests/fixtures/grammars/extent_brace.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 13, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "n": "foo", "body": 16 }
      """

  Scenario: an unclosed terminator extent is reported
    When I run "parse tests/fixtures/extent_unclosed_term_sample.txt -g tests/fixtures/grammars/extent_terminator.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "clause", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "region": 21 }
      """

  Scenario: a closed extent has no unclosed key
    When I run "parse tests/fixtures/extent_brace_sample.txt -g tests/fixtures/grammars/extent_brace.toml --jsonl"
    Then the exit code is 0
    And stdout does not contain "unclosed"

  Scenario: field prints unclosed
    When I run "parse tests/fixtures/extent_unclosed_sample.txt -g tests/fixtures/grammars/extent_brace.toml --field unclosed"
    Then the exit code is 0
    And stdout is "true\n"
  Scenario: alternatives never carry unclosed
    When I run "parse tests/fixtures/extent_alt_sample.txt -g tests/fixtures/grammars/extent_alt.toml --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "name": "alpha", "body": 17, "alternatives": [ { "type": "decl", "confidence": 1.00, "name": "alpha" } ] } ] }
      """
    And stderr is empty

  Scenario: count nest "all" with an angle pair skips generic commas
    Given a file "generic_all.g.toml" with:
      """
      [language]
      name = "n"

      [keywords]
      function = ["fn"]

      [brackets]
      extends = "c_family"
      angle = { open = "<", close = ">" }

      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "generic.txt" with:
      """
      fn g(a: simd<u64, 4>, b: u8) {}
      fn k(a: u8, b: Map<K, V<X, Y>>, c: u8) {}
      fn cb(cb: fn(x) -> T, b: u8) {}
      fn ge(a: u8 = a >= b, c: u8) {}
      fn m(a: u8 = [1, 2], b: u8) {}
      """
    When I run "parse generic.txt -g generic_all.g.toml --format {line}:{name}:{args}"
    Then the exit code is 0
    And stdout is:
      """
      1:g:2
      2:k:3
      3:cb:2
      4:ge:2
      5:m:2
      """
    And stderr is empty

  Scenario: count nest list with an angle pair does not skip a square literal
    Given a file "generic_list.g.toml" with:
      """
      [language]
      name = "n"

      [keywords]
      function = ["fn"]

      [brackets]
      extends = "c_family"
      angle = { open = "<", close = ">" }

      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = ["angle"]
      """
    And a file "generic.txt" with:
      """
      fn g(a: simd<u64, 4>, b: u8) {}
      fn k(a: u8, b: Map<K, V<X, Y>>, c: u8) {}
      fn m(a: u8 = [1, 2], b: u8) {}
      """
    When I run "parse generic.txt -g generic_list.g.toml --format {line}:{name}:{args}"
    Then the exit code is 0
    And stdout is:
      """
      1:g:2
      2:k:3
      3:m:3
      """
    And stderr is empty

  Scenario: count without an angle pair counts generic commas (characterization)
    Given a file "generic_none.g.toml" with:
      """
      [language]
      name = "n"

      [keywords]
      function = ["fn"]

      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "generic.txt" with:
      """
      fn g(a: simd<u64, 4>, b: u8) {}
      fn k(a: u8, b: Map<K, V<X, Y>>, c: u8) {}
      """
    When I run "parse generic.txt -g generic_none.g.toml --format {line}:{name}:{args}"
    Then the exit code is 0
    And stdout is:
      """
      1:g:3
      2:k:5
      """
    And stderr is empty

  Scenario: residual: a comparison less-than hides the separators after it
    Given a file "generic_residual.g.toml" with:
      """
      [language]
      name = "n"

      [keywords]
      function = ["fn"]

      [brackets]
      extends = "c_family"
      angle = { open = "<", close = ">" }

      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "generic_residual.txt" with:
      """
      fn h(a: u8 = x < 3, b: u8, c: u8) {}
      """
    When I run "parse generic_residual.txt -g generic_residual.g.toml --format {line}:{name}:{args}"
    Then the exit code is 0
    And stdout is "1:h:1\n"
    And stderr is empty

  Scenario: residual: a later greater-than closes an earlier less-than and truncates a count
    Given a file "generic_f12.g.toml" with:
      """
      [language]
      name = "f12"

      [brackets]
      extends = "c_family"
      angle = { open = "<", close = ">" }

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
    And a file "generic_f12.txt" with:
      """
      fn q() {
              if tables.len < SEQ_TABLES_LEN { fail Error.Corrupt }
              let cap_lim: u64 = max_u64(if alloc_cap > limit { alloc_cap } else { limit }, frame.wrap_end)
      }
      """
    When I run "parse generic_f12.txt -g generic_f12.g.toml --node call --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 3, "end": 5, "line": 1, "confidence": 1.00, "col": 3, "callee": "q", "args": 0 }
      { "type": "call", "start": 98, "end": 106, "line": 3, "confidence": 1.00, "col": 27, "unclosed": true, "callee": "max_u64", "args": 1 }
      """
    And stderr is empty

  Scenario: the shipped blood grammar counts generic parameters
    When I run "parse tests/fixtures/unknown_langs/generics.blood -g examples/grammars/blood.toml --node function --format {line}:{name}:{args}"
    Then the exit code is 0
    And stdout is:
      """
      1:g:2
      2:k:3
      3:m:2
      4:cb:2
      5:ge:2
      6:h:1
      """
    And stderr is empty

  Scenario: the shipped rattle grammar counts generic parameters
    When I run "parse tests/fixtures/unknown_langs/generics.rt -g examples/grammars/rattle.toml --node function --format {line}:{name}:{args}"
    Then the exit code is 0
    And stdout is:
      """
      1:g:2
      2:k:3
      3:m:2
      4:cb:2
      5:ge:2
      6:h:1
      """
    And stderr is empty

  Scenario: a count over an instance that never closed is unclosed
    Given a file "count_unclosed.g.toml" with:
      """
      [language]
      name = "o1"

      [keywords]
      function = ["fn"]
      struct = ["box"]
      other = ["bare"]

      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","

      [[patterns.extent]]
      field = "body_end"
      open = "{"
      close = "}"

      [[patterns]]
      type = "box"
      sequence = ["box", "{"]

      [[patterns.count]]
      field = "n"
      open = "{"
      close = "}"
      separator = ";"

      [[patterns]]
      type = "bare"
      sequence = ["bare", "$name:IDENTIFIER"]

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "count_open.txt" with:
      """
      box { a ; b ; c
      """
    And a file "count_closed.txt" with:
      """
      box { a ; b }
      """
    And a file "count_extent.txt" with:
      """
      fn f ( a , b { }
      """
    And a file "count_no_open.txt" with:
      """
      bare x ;
      """
    When I run "parse count_open.txt -g count_unclosed.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "box", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "n": 3 }
      """
    When I run "parse count_closed.txt -g count_unclosed.g.toml --jsonl"
    Then the exit code is 0
    And stdout does not contain "unclosed"
    When I run "parse count_extent.txt -g count_unclosed.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "name": "f", "args": 2, "body_end": 16 }
      """
    When I run "parse count_no_open.txt -g count_unclosed.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "bare", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "name": "x", "args": 0 }
      """
    When I run "query *[unclosed=\"true\"] count_open.txt -g count_unclosed.g.toml --format {type}"
    Then the exit code is 0
    And stdout is "box\n"

  Scenario: markdown grammar finds a heading and a lowercase bullet
    When I run "parse tests/fixtures/polyglot/markdown.md -g examples/grammars/markdown.toml --format {line}:{type}:{title}{item}"
    Then the exit code is 0
    And stdout is:
      """
      1:heading:Title
      3:bullet:item
      """
    And stderr is empty

  Scenario: prose grammar keeps contractions inside words
    When I run "parse tests/fixtures/polyglot/prose.txt -g examples/grammars/prose.toml --format {line}:{type}:{w1}:{w2}:{w5}"
    Then the exit code is 0
    And stdout is:
      """
      1:sentence:The:quick:jumps
      2:sentence:We:don't:it's
      """
    And stderr is empty

  Scenario: bash grammar finds functions, command lines and heredocs labeled by their command word
    When I run "parse tests/fixtures/polyglot/bash.sh -g examples/grammars/bash.toml --format {line}:{type}:{name}{cmd}:{tag}"
    Then the exit code is 0
    And stdout is:
      """
      1:function:greet:
      1:echo::
      2:assignment:x:
      3:then::
      4:echo::
      5:fi::
      6:heredoc:cat:EOF
      9:exec::
      9:heredoc:python3:PY
      10:function:print:
      12:command:tar:
      13:heredoc:cat:END
      """
    And stderr is empty

  Scenario: python grammar finds a function, an import and a class
    When I run "parse tests/fixtures/polyglot/python.py -g examples/grammars/python.toml --format {line}:{type}:{name}{module}"
    Then the exit code is 0
    And stdout is:
      """
      1:function:add
      2:return:
      3:import:os
      5:class:Thing
      """
    And stderr is empty

  Scenario: html grammar finds tags and attributes
    When I run "parse tests/fixtures/polyglot/html.html -g examples/grammars/html.toml --format {line}:{type}:{tag}{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:doctype:
      2:open_tag:html
      3:open_tag:body
      4:open_tag:div
      4:attribute:class
      4:close_tag:div
      5:close_tag:body
      6:close_tag:html
      """
    And stderr is empty

  Scenario: css grammar finds a class selector
    When I run "parse tests/fixtures/polyglot/css.css -g examples/grammars/css.toml --format {line}:{type}:{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:class_selector:card
      2:color:
      """
    And stderr is empty

  Scenario: javascript grammar finds a function and a const
    When I run "parse tests/fixtures/polyglot/javascript.js -g examples/grammars/javascript.toml --format {line}:{type}:{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:function:foo
      2:return:
      4:const:x
      """
    And stderr is empty

  Scenario: typescript grammar finds an interface and a function
    When I run "parse tests/fixtures/polyglot/typescript.ts -g examples/grammars/typescript.toml --format {line}:{type}:{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:interface:X
      2:function:f
      3:return:
      """
    And stderr is empty

  Scenario: c grammar finds an include, a function and a struct
    When I run "parse tests/fixtures/polyglot/c.c -g examples/grammars/c.toml --format {line}:{type}:{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:include:
      2:int_function:add
      2:int_function:a
      2:int_function:b
      2:return:
      3:struct:Point
      3:int_function:x
      """
    And stderr is empty

  Scenario: java grammar finds a package, a class and a method
    When I run "parse tests/fixtures/polyglot/java.java -g examples/grammars/java.toml --format {line}:{type}:{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:package:p
      2:import:java
      3:class:Main
      4:int_method:add
      4:int_method:a
      4:int_method:b
      4:return:
      """
    And stderr is empty

  Scenario: json grammar finds an object and a key
    When I run "parse tests/fixtures/polyglot/json.json -g examples/grammars/json.toml --format {line}:{type}"
    Then the exit code is 0
    And stdout is:
      """
      1:object
      3:key
      """
    And stderr is empty

  Scenario: json grammar keeps the quotes of a key capture
    When I run "parse tests/fixtures/polyglot/json.json -g examples/grammars/json.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      "a"
      "b"
      """
    And stderr is empty
  Scenario: extends adds a new kind before the Preset kinds
    When I run "parse - -g tests/fixtures/grammars/ext_new_kind.toml --tokens" with stdin:
      """
      zz abc
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "extra", "start": 0, "end": 2, "line": 1, "col": 0 }, { "type": "identifier", "start": 3, "end": 6, "line": 1, "col": 3 }, { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 } ] }
      """
    And stderr is empty
  Scenario: extends overrides a Preset kind by name in place
    When I run "parse - -g tests/fixtures/grammars/ext_override_number.toml --tokens" with stdin:
      """
      1.5
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "symbol", "start": 1, "end": 2, "line": 1, "col": 1 }, { "type": "number", "start": 2, "end": 3, "line": 1, "col": 2 }, { "type": "newline", "start": 3, "end": 4, "line": 1, "col": 3 } ] }
      """
    And stderr is empty
  Scenario: extends removes a Preset kind
    When I run "parse - -g tests/fixtures/grammars/ext_remove_symbol.toml --tokens" with stdin:
      """
      a;b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "identifier", "start": 2, "end": 3, "line": 1, "col": 2 }, { "type": "newline", "start": 3, "end": 4, "line": 1, "col": 3 } ] }
      """
    And stderr is empty
  Scenario: without extends the declared vocabulary replaces the Preset
    When I run "parse - -g tests/fixtures/grammars/ext_replace.toml --tokens" with stdin:
      """
      foo 42
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "word", "start": 0, "end": 3, "line": 1, "col": 0 }, { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 } ] }
      """
    And stderr is empty
  Scenario: a fragment override reaches inherited Preset kinds
    When I run "parse - -g tests/fixtures/grammars/ext_frag_override.toml --tokens" with stdin:
      """
      1_000
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 5, "line": 1, "col": 0 }, { "type": "newline", "start": 5, "end": 6, "line": 1, "col": 5 } ] }
      """
    And stderr is empty

  Scenario: a kind written with fragment references tokenizes through the chain
    When I run "parse - -g tests/fixtures/grammars/frag_ref.toml --tokens" with stdin:
    """
    ab1 _cd
    """
    Then the exit code is 0
    And stdout is "{ \"tokens\": [ { \"type\": \"w\", \"start\": 0, \"end\": 3, \"line\": 1, \"col\": 0 }, { \"type\": \"w\", \"start\": 5, \"end\": 7, \"line\": 1, \"col\": 5 }, { \"type\": \"newline\", \"start\": 7, \"end\": 8, \"line\": 1, \"col\": 7 } ] }\n"
    And stderr is empty
  Scenario: an extends grammar overriding a preset fragment reaches inherited kinds
    When I run "parse - -g tests/fixtures/grammars/frag_extends.toml --tokens" with stdin:
    """
    ab1 _cd
    """
    Then the exit code is 0
    And stdout is "{ \"tokens\": [ { \"type\": \"identifier\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0 }, { \"type\": \"number\", \"start\": 2, \"end\": 3, \"line\": 1, \"col\": 2 }, { \"type\": \"identifier\", \"start\": 4, \"end\": 6, \"line\": 1, \"col\": 4 }, { \"type\": \"newline\", \"start\": 7, \"end\": 8, \"line\": 1, \"col\": 7 } ] }\n"
    And stderr is empty
  Scenario: an unused fragment loads
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/frag_unused.toml --jsonl"
    Then the exit code is 0
    And stdout contains "\"type\": \"t\""
    And stderr is empty
  Scenario: the zig grammar keeps // and //// as the plain comment kind
    When I run "parse tests/fixtures/doc_comments_zig.zig -g examples/grammars/zig.toml --tokens --jsonl --node comment"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }
      { "type": "comment", "start": 25, "end": 34, "line": 4, "col": 0 }
      """
    And stderr is empty
  Scenario: a grammar without comment kinds gives every comment prefix the comment kind
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_comment_element.toml --tokens --jsonl --node comment"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }
      { "type": "comment", "start": 9, "end": 16, "line": 2, "col": 0 }
      { "type": "comment", "start": 17, "end": 24, "line": 3, "col": 0 }
      { "type": "comment", "start": 25, "end": 34, "line": 4, "col": 0 }
      """
    And stderr is empty
  Scenario: a pattern element named comment loads and matches nothing
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_comment_element.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: comment kinds tokenize under their grammar-chosen names
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_line_tokens.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout contains "{ \"type\": \"doc\", \"start\": 9, \"end\": 16, \"line\": 2, \"col\": 0 }"
    And stdout contains "{ \"type\": \"module_doc\", \"start\": 17, \"end\": 24, \"line\": 3, \"col\": 0 }"
    And stderr is empty
  Scenario: a named comment kind is selected by name with --node
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_line_tokens.toml --tokens --jsonl --node doc"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "doc", "start": 9, "end": 16, "line": 2, "col": 0 }
      """
    And stderr is empty
  Scenario: a comments section without kinds prints only the comment kind
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_line_in_line.toml --tokens --jsonl --node module_doc"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: a longer plain prefix beats a shorter kind prefix
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_line_tokens.toml --tokens --jsonl --node comment"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }
      { "type": "comment", "start": 25, "end": 34, "line": 4, "col": 0 }
      """
    And stderr is empty
  Scenario: comment kinds without a pattern that names them leave events unchanged
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_line_tokens.toml --names-only"
    Then the exit code is 0
    And stdout is "f\n"
    And stderr is empty
  Scenario: a comment kind element matches the comment line above a function
    When I run "parse tests/fixtures/doc_fn_sample.zig -g tests/fixtures/grammars/doc_fn_element.toml --format {type}:{name}:{line}"
    Then the exit code is 0
    And stdout is:
      """
      doc_fn:a:1
      doc_fn:b:5
      """
    And stderr is empty
  Scenario: a comment kind element consumes the function so pub_function is absent
    When I run "query pub_function tests/fixtures/doc_fn_sample.zig -g tests/fixtures/grammars/doc_fn_element.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: a capture of a comment kind keeps the prefix
    When I run "parse tests/fixtures/doc_fn_sample.zig -g tests/fixtures/grammars/doc_fn_capture.toml --format {text}|{name}"
    Then the exit code is 0
    And stdout is:
      """
      /// one|a
      /// second|b
      """
    And stderr is empty
  Scenario: a leading comment table attaches the comment run above a match as a field
    When I run "parse tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --jsonl --node pub_function"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "pub_function", "start": 94, "end": 105, "line": 6, "confidence": 1.00, "col": 0, "name": "add", "doc": "Adds two numbers.\nUses the allocator \"a\"." }
      { "type": "pub_function", "start": 178, "end": 191, "line": 12, "confidence": 1.00, "col": 0, "name": "blank" }
      { "type": "pub_function", "start": 242, "end": 255, "line": 16, "confidence": 1.00, "col": 0, "name": "plain" }
      { "type": "pub_function", "start": 309, "end": 321, "line": 20, "confidence": 1.00, "col": 0, "name": "four" }
      { "type": "pub_function", "start": 365, "end": 379, "line": 23, "confidence": 1.00, "col": 0, "name": "module" }
      { "type": "pub_function", "start": 416, "end": 432, "line": 26, "confidence": 1.00, "col": 0, "name": "trailing" }
      { "type": "pub_function", "start": 600, "end": 620, "line": 38, "confidence": 1.00, "col": 0, "name": "undocumented" }
      { "type": "pub_function", "start": 658, "end": 664, "line": 41, "confidence": 0.71, "col": 0, "partial": true, "matched": 2, "total": 4, "doc": "A partial declaration." }
      """
    And stderr is empty
  Scenario: --field prints the attached text and skips events without it
    When I run "parse tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --field doc"
    Then the exit code is 0
    And stdout is:
      """
      Adds two numbers.\nUses the allocator \"a\".
      Documented helper, joined with a space.
      A_documented_struct.
      A partial declaration.
      """
    And stderr is empty
  Scenario: --format renders an attached field
    When I run "parse tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --node struct --format {name}|{doc}"
    Then the exit code is 0
    And stdout is "Point|A_documented_struct.\n"
    And stderr is empty
  Scenario: query filters on an attached field
    When I run "query pub_function[doc~=\"allocator\"] tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --names-only"
    Then the exit code is 0
    And stdout is "add\n"
    And stderr is empty
  Scenario: query compares an attached field for equality
    When I run "query struct[doc=\"A_documented_struct.\"] tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --names-only"
    Then the exit code is 0
    And stdout is "Point\n"
    And stderr is empty
  Scenario: an event without the attached field matches a not-equal condition
    When I run "query pub_function[doc!=\"x\"] tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      blank
      plain
      four
      module
      trailing
      undocumented
      A partial declaration.
      """
    And stderr is empty
  Scenario: a second table of another kind attaches its own field
    When I run "parse tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --field todo"
    Then the exit code is 0
    And stdout is ": tidy up\n"
    And stderr is empty
  Scenario: alternatives carry the attached field of their own pattern
    When I run "parse tests/fixtures/doc_leading.zig -g tests/fixtures/grammars/doc_zig_like.toml --alternatives --node function --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 491, "end": 501, "line": 30, "confidence": 1.00, "col": 0, "name": "helper", "doc": "Documented helper, joined with a space.", "alternatives": [ { "type": "function_alias", "confidence": 0.90, "name": "helper", "doc": "Documented helper, joined with a space." } ] }
      { "type": "function", "start": 529, "end": 538, "line": 33, "confidence": 1.00, "col": 0, "name": "later", "todo": ": tidy up", "alternatives": [ { "type": "function_alias", "confidence": 0.90, "name": "later" } ] }
      """
    And stderr is empty
  Scenario: --names-only on a pattern without captures prints the attached text
    When I run "parse tests/fixtures/doc_fn_sample.zig -g tests/fixtures/grammars/doc_no_capture.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      one
      first
      second
      """
    And stderr is empty
  Scenario: the shipped zig grammar attaches doc to public functions
    When I run "query pub_function[doc~=\"allocator\"] tests/fixtures/doc_leading.zig -g examples/grammars/zig.toml --field doc"
    Then the exit code is 0
    And stdout is:
      """
      Adds two numbers.\nUses the allocator \"a\".
      """
    And stderr is empty
  Scenario: the shipped zig grammar tokenizes module comments as module_doc
    When I run "parse tests/fixtures/doc_comments_zig.zig -g examples/grammars/zig.toml --tokens --jsonl --node module_doc"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "module_doc", "start": 17, "end": 24, "line": 3, "col": 0 }
      """
    And stderr is empty
  Scenario: kind and field names are the grammar's own in a second language
    When I run "parse tests/fixtures/doc_rust_like.rs -g tests/fixtures/grammars/doc_rust_like.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 16, "end": 25, "line": 2, "confidence": 1.00, "col": 0, "name": "first", "inner": "Crate docs." }
      { "type": "function", "start": 49, "end": 60, "line": 5, "confidence": 1.00, "col": 4, "name": "add_one", "doc": "Adds one." }
      """
    And stderr is empty
  Scenario: a prefix listed twice in line gives the comment kind for both
    When I run "parse tests/fixtures/doc_comments_zig.zig -g tests/fixtures/grammars/doc_line_in_line.toml --tokens --jsonl --node comment"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }
      { "type": "comment", "start": 9, "end": 16, "line": 2, "col": 0 }
      { "type": "comment", "start": 17, "end": 24, "line": 3, "col": 0 }
      { "type": "comment", "start": 25, "end": 34, "line": 4, "col": 0 }
      """
    And stderr is empty

  Scenario: default comment syntax applies when a grammar has no comments section
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "call"
      sequence = ["$name:identifier", "("]
      """
    And a file "src.txt" with:
      """
      // foo()
      # bar()
      /* baz() */
      qux()
      """
    When I run "parse src.txt -g g.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      qux
      """
    And stderr is empty

  Scenario: raw token output with no grammar recognizes default comment syntax
    Given a file "src.txt" with:
      """
      // hi
      # there
      /* block */
      foo()
      """
    When I run "parse src.txt --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 5, "line": 1, "col": 0 }
      { "type": "newline", "start": 5, "end": 6, "line": 1, "col": 5 }
      { "type": "comment", "start": 6, "end": 13, "line": 2, "col": 0 }
      { "type": "newline", "start": 13, "end": 14, "line": 2, "col": 7 }
      { "type": "comment", "start": 14, "end": 25, "line": 3, "col": 0 }
      { "type": "newline", "start": 25, "end": 26, "line": 3, "col": 11 }
      { "type": "identifier", "start": 26, "end": 29, "line": 4, "col": 0 }
      { "type": "delimiter", "start": 29, "end": 30, "line": 4, "col": 3 }
      { "type": "delimiter", "start": 30, "end": 31, "line": 4, "col": 4 }
      { "type": "newline", "start": 31, "end": 32, "line": 4, "col": 5 }
      """
    And stderr is empty

  Scenario: present comments section with only block pair keeps hash as code and hides block comments
    Given a file "g.toml" with:
      """
      [comments]
      block_open = "/*"
      block_close = "*/"

      [[patterns]]
      type = "call"
      sequence = ["$name:identifier", "("]
      """
    And a file "src.txt" with:
      """
      # foo()
      /* bar() */
      baz()
      """
    When I run "parse src.txt -g g.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      foo
      baz
      """
    And stderr is empty

  Scenario: count scan starts at the pair the sequence opened
    Given a file "f1_count.g.toml" with:
      """
      [[patterns]]
      type = "call"
      sequence = ["$n:IDENTIFIER", "("]

      [[patterns.capture]]
      field = "n"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "f1_count.txt" with:
      """
      a()
      b(x)
      c(x, y)
      """
    When I run "parse f1_count.txt -g f1_count.g.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "n": "a", "args": 0 }, { "type": "call", "start": 4, "end": 6, "line": 2, "confidence": 1.00, "col": 0, "n": "b", "args": 1 }, { "type": "call", "start": 9, "end": 11, "line": 3, "confidence": 1.00, "col": 0, "n": "c", "args": 2 } ] }
      """
    And stderr is empty

  Scenario: extent scan starts at the pair the sequence opened
    Given a file "f1_extent.g.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn:IDENTIFIER", "$name:IDENTIFIER", "{"]

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.extent]]
      field = "body_end"
      open = "{"
      close = "}"
      """
    And a file "f1_extent.txt" with:
      """
      fn a { x }
      fn b { y }
      """
    When I run "parse f1_extent.txt -g f1_extent.g.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "name": "a", "body_end": 10 }, { "type": "function", "start": 11, "end": 17, "line": 2, "confidence": 1.00, "col": 0, "name": "b", "body_end": 21 } ] }
      """
    And stderr is empty

  Scenario: test_block_anon extent uses the block's own closing brace
    Given a file "f1_test.txt" with:
      """
      test {
          x();
      }
      test {
          y();
      }
      """
    When I run "parse f1_test.txt -g [ROOT]/tools/grammars/zig_test_blocks.toml --node test_block_anon --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "test_block_anon", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "body_end": 17 }
      { "type": "test_block_anon", "start": 18, "end": 24, "line": 4, "confidence": 1.00, "col": 0, "body_end": 35 }
      """
    And stderr is empty

  Scenario: count nest "all" skips separators inside nested pairs
    Given a file "nest.g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "nest.txt" with:
      """
      a(X, Y)
      b({A, B})
      c([A, B], {C, D})
      e("a, b", X)
      """
    When I run "parse nest.txt -g nest.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "a", "args": 2 }
      { "type": "fn", "start": 8, "end": 9, "line": 2, "confidence": 1.00, "col": 0, "name": "b", "args": 1 }
      { "type": "fn", "start": 18, "end": 19, "line": 3, "confidence": 1.00, "col": 0, "name": "c", "args": 2 }
      { "type": "fn", "start": 36, "end": 37, "line": 4, "confidence": 1.00, "col": 0, "name": "e", "args": 2 }
      """
    And stderr is empty

  Scenario: count nest absent keeps current no-nesting behavior (characterization)
    Given a file "nest_absent.g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "nest_absent.txt" with:
      """
      a(X, Y)
      b({A, B})
      c([A, B], {C, D})
      e("a, b", X)
      """
    When I run "parse nest_absent.txt -g nest_absent.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "a", "args": 2 }
      { "type": "fn", "start": 8, "end": 9, "line": 2, "confidence": 1.00, "col": 0, "name": "b", "args": 2 }
      { "type": "fn", "start": 18, "end": 19, "line": 3, "confidence": 1.00, "col": 0, "name": "c", "args": 4 }
      { "type": "fn", "start": 36, "end": 37, "line": 4, "confidence": 1.00, "col": 0, "name": "e", "args": 2 }
      """
    And stderr is empty

  Scenario: count nest list names one pair
    Given a file "nest_list.g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = ["brace"]
      """
    And a file "nest_list.txt" with:
      """
      c([A, B], {C, D})
      """
    When I run "parse nest_list.txt -g nest_list.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "c", "args": 3 }
      """
    And stderr is empty

  Scenario: brackets extends and remove drop a nested pair
    Given a file "nest_remove.g.toml" with:
      """
      [brackets]
      extends = "c_family"
      remove = ["square"]

      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "nest_remove.txt" with:
      """
      c([A, B], {C, D})
      """
    When I run "parse nest_remove.txt -g nest_remove.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "c", "args": 3 }
      """
    And stderr is empty

  Scenario: a bracket pair override by name replaces its texts
    Given a file "nest_override.g.toml" with:
      """
      [brackets]
      extends = "c_family"
      brace = { open = "begin", close = "end" }

      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "nest_override.txt" with:
      """
      f(begin A, B end, C)
      """
    When I run "parse nest_override.txt -g nest_override.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "f", "args": 2 }
      """
    And stderr is empty

  Scenario: erlang binary pair recipe nests inside a count
    Given a file "nest_bin.g.toml" with:
      """
      [tokens]
      extends = "c_family"
      binary_open = "<<"
      binary_close = ">>"

      [brackets]
      extends = "c_family"
      binary = { open = "<<", close = ">>" }

      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "nest_bin.txt" with:
      """
      d(<<C, D>>)
      d(<<A, B>>, X)
      """
    When I run "parse nest_bin.txt -g nest_bin.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "d", "args": 1 }
      { "type": "call", "start": 12, "end": 13, "line": 2, "confidence": 1.00, "col": 0, "name": "d", "args": 2 }
      """
    And stderr is empty

  Scenario: a nested own pair is content of the enclosing region
    Given a file "nest_own.g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "nest_own.txt" with:
      """
      a((x))
      b((x), y)
      c(())
      d(x, (y, z))
      """
    When I run "parse nest_own.txt -g nest_own.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "a", "args": 1 }
      { "type": "fn", "start": 7, "end": 8, "line": 2, "confidence": 1.00, "col": 0, "name": "b", "args": 2 }
      { "type": "fn", "start": 17, "end": 18, "line": 3, "confidence": 1.00, "col": 0, "name": "c", "args": 1 }
      { "type": "fn", "start": 23, "end": 24, "line": 4, "confidence": 1.00, "col": 0, "name": "d", "args": 2 }
      """
    And stderr is empty

  Scenario: trivia tokens are not content in a counted region
    Given a file "trivia.g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      """
    And a file "trivia.txt" with:
      """
      h()
      i( // c, d
      )
      j(x /* a, b */)
      k( /* none */ )
      l(
      )
      m(x, // second
        y)
      """
    When I run "parse trivia.txt -g trivia.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "h", "args": 0 }
      { "type": "fn", "start": 4, "end": 5, "line": 2, "confidence": 1.00, "col": 0, "name": "i", "args": 0 }
      { "type": "fn", "start": 17, "end": 18, "line": 4, "confidence": 1.00, "col": 0, "name": "j", "args": 1 }
      { "type": "fn", "start": 33, "end": 34, "line": 5, "confidence": 1.00, "col": 0, "name": "k", "args": 0 }
      { "type": "fn", "start": 49, "end": 50, "line": 6, "confidence": 1.00, "col": 0, "name": "l", "args": 0 }
      { "type": "fn", "start": 54, "end": 55, "line": 8, "confidence": 1.00, "col": 0, "name": "m", "args": 2 }
      """
    And stderr is empty

  Scenario: mismatched closers follow recovery rules
    Given a file "mismatch.g.toml" with:
      """
      [[patterns]]
      type = "fn"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.capture]]
      field = "name"
      separator = "."
      suffix = "!?"

      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "mismatch.txt" with:
      """
      a( ] , x )
      b( [ , x )
      c( { ( ] , x } )
      """
    When I run "parse mismatch.txt -g mismatch.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "a", "args": 2 }
      { "type": "fn", "start": 11, "end": 12, "line": 2, "confidence": 1.00, "col": 0, "name": "b", "args": 1 }
      { "type": "fn", "start": 22, "end": 23, "line": 3, "confidence": 1.00, "col": 0, "name": "c", "args": 1 }
      """
    And stderr is empty

  Scenario: nest on a balanced extent is accepted and the region ends at the own close
    Given a file "nest_extent.g.toml" with:
      """
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER"]
      position = "start"

      [[patterns.extent]]
      field = "end_of"
      open = "("
      close = ")"
      nest = ["square"]
      """
    And a file "nest_extent.txt" with:
      """
      f(a, [b, c], d)
      """
    When I run "parse nest_extent.txt -g nest_extent.g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 1, "line": 1, "confidence": 1.00, "col": 0, "name": "f", "end_of": 15 }
      """
    And stderr is empty

  Scenario: a nest name that is not a declared pair on a balanced extent is a load error
    Given a file "nest_extent_bad.g.toml" with:
      """
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER"]

      [[patterns.extent]]
      field = "end_of"
      open = "("
      close = ")"
      nest = ["nope"]
      """
    When I run "parse - -g nest_extent_bad.g.toml" with stdin:
      """
      f(a)
      """
    Then the exit code is 1
    And stdout is empty
    And stderr contains "nest must be \"none\", \"all\" or an array of distinct [brackets] pair names"


  # named-collection-merge: the four behaviors of each named collection, pinned.
  Scenario: a grammar without [brackets] nests the Preset pairs
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "call"
      sequence = ["$d:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "in.txt" with:
      """
      f([a, b])
      """
    When I run "parse in.txt -g g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "d": "f", "args": 1 }
      """
    And stderr is empty

  Scenario: a [brackets] section without extends replaces the Preset pairs
    Given a file "g.toml" with:
      """
      [brackets.angle]
      open = "<"
      close = ">"
      [[patterns]]
      type = "call"
      sequence = ["$d:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "in.txt" with:
      """
      f([a, b])
      f(<c, d>)
      """
    When I run "parse in.txt -g g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "d": "f", "args": 2 }
      { "type": "call", "start": 10, "end": 12, "line": 2, "confidence": 1.00, "col": 0, "d": "f", "args": 1 }
      """
    And stderr is empty

  Scenario: [brackets] extends adds a pair
    Given a file "g.toml" with:
      """
      [brackets]
      extends = "c_family"
      [brackets.angle]
      open = "<"
      close = ">"
      [[patterns]]
      type = "call"
      sequence = ["$d:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "in.txt" with:
      """
      f([a, b], <c, d>)
      """
    When I run "parse in.txt -g g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "d": "f", "args": 2 }
      """
    And stderr is empty

  Scenario: [brackets] extends overrides a Preset pair by name
    Given a file "g.toml" with:
      """
      [brackets]
      extends = "c_family"
      [brackets.square]
      open = "<"
      close = ">"
      [[patterns]]
      type = "call"
      sequence = ["$d:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "in.txt" with:
      """
      f([a, b], <c, d>)
      """
    When I run "parse in.txt -g g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "d": "f", "args": 3 }
      """
    And stderr is empty

  Scenario: a grammar without [comments] uses the Preset comments
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "p"
      sequence = ["$x:IDENTIFIER"]
      """
    And a file "in.txt" with:
      """
      // x
      """
    When I run "parse in.txt -g g.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 4, "line": 1, "col": 0 }
      { "type": "newline", "start": 4, "end": 5, "line": 1, "col": 4 }
      """
    And stderr is empty

  Scenario: a [comments] section without extends replaces the Preset comments
    Given a file "g.toml" with:
      """
      [comments]
      line = ["#"]
      [[patterns]]
      type = "p"
      sequence = ["$x:IDENTIFIER"]
      """
    And a file "in.txt" with:
      """
      // x
      # y
      """
    When I run "parse in.txt -g g.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "operator", "start": 0, "end": 1, "line": 1, "col": 0 }
      { "type": "operator", "start": 1, "end": 2, "line": 1, "col": 1 }
      { "type": "identifier", "start": 3, "end": 4, "line": 1, "col": 3 }
      { "type": "newline", "start": 4, "end": 5, "line": 1, "col": 4 }
      { "type": "comment", "start": 5, "end": 8, "line": 2, "col": 0 }
      { "type": "newline", "start": 8, "end": 9, "line": 2, "col": 3 }
      """
    And stderr is empty

  Scenario: [tokens] extends places a new kind first and keeps the Preset kinds
    Given a file "g.toml" with:
      """
      [tokens]
      extends = "c_family"
      dollar = "$"
      [[patterns]]
      type = "p"
      sequence = ["$x:IDENTIFIER"]
      """
    And a file "in.txt" with:
      """
      $x "s"
      """
    When I run "parse in.txt -g g.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "dollar", "start": 0, "end": 1, "line": 1, "col": 0 }
      { "type": "identifier", "start": 1, "end": 2, "line": 1, "col": 1 }
      { "type": "string", "start": 3, "end": 6, "line": 1, "col": 3 }
      { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 }
      """
    And stderr is empty

  Scenario: [tokens] extends places new kinds in written order
    Given a file "g.toml" with:
      """
      [tokens]
      extends = "c_family"
      zz = "x"
      aa = "x"
      [[patterns]]
      type = "p"
      sequence = ["$x:IDENTIFIER"]
      """
    And a file "in.txt" with:
      """
      x
      """
    When I run "parse in.txt -g g.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "zz", "start": 0, "end": 1, "line": 1, "col": 0 }
      { "type": "newline", "start": 1, "end": 2, "line": 1, "col": 1 }
      """
    And stderr is empty

  Scenario: a grammar without [tokens] uses the Preset vocabulary
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "p"
      sequence = ["$x:IDENTIFIER"]
      """
    And a file "in.txt" with:
      """
      "s" 1 ( //c
      """
    When I run "parse in.txt -g g.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "string", "start": 0, "end": 3, "line": 1, "col": 0 }
      { "type": "number", "start": 4, "end": 5, "line": 1, "col": 4 }
      { "type": "delimiter", "start": 6, "end": 7, "line": 1, "col": 6 }
      { "type": "comment", "start": 8, "end": 11, "line": 1, "col": 8 }
      { "type": "newline", "start": 11, "end": 12, "line": 1, "col": 11 }
      """
    And stderr is empty

  # named-collection-merge: run B9 and the custom vocabularies, pinned.
  Scenario: a bracket pair whose texts are not tokens never matches, without a diagnostic
    Given a file "g.toml" with:
      """
      [brackets]
      binary = { open = "<<", close = ">>" }
      [[patterns]]
      type = "call"
      sequence = ["$d:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "in.txt" with:
      """
      d(<<A, B>>, X)
      """
    When I run "parse in.txt -g g.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "d": "d", "args": 3 }
      """
    And stderr is empty

  Scenario: erlang_tokens keeps its own vocabulary
    When I run "parse - -g [ROOT]/examples/grammars/erlang_tokens.toml --tokens --jsonl" with stdin:
      """
      f(X) -> {ok, X}.
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "atom", "start": 0, "end": 1, "line": 1, "col": 0 }
      { "type": "symbol", "start": 1, "end": 2, "line": 1, "col": 1 }
      { "type": "variable", "start": 2, "end": 3, "line": 1, "col": 2 }
      { "type": "symbol", "start": 3, "end": 4, "line": 1, "col": 3 }
      { "type": "op", "start": 5, "end": 6, "line": 1, "col": 5 }
      { "type": "op", "start": 6, "end": 7, "line": 1, "col": 6 }
      { "type": "atom", "start": 9, "end": 11, "line": 1, "col": 9 }
      { "type": "symbol", "start": 11, "end": 12, "line": 1, "col": 11 }
      { "type": "variable", "start": 13, "end": 14, "line": 1, "col": 13 }
      { "type": "symbol", "start": 15, "end": 16, "line": 1, "col": 15 }
      { "type": "newline", "start": 16, "end": 17, "line": 1, "col": 16 }
      """
    And stderr is empty

  Scenario: forth_tokens keeps its own vocabulary
    When I run "parse - -g [ROOT]/examples/grammars/forth_tokens.toml --tokens --jsonl" with stdin:
      """
      : foo 1 2 ;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "defn_start", "start": 0, "end": 1, "line": 1, "col": 0 }
      { "type": "word", "start": 2, "end": 5, "line": 1, "col": 2 }
      { "type": "word", "start": 6, "end": 7, "line": 1, "col": 6 }
      { "type": "word", "start": 8, "end": 9, "line": 1, "col": 8 }
      { "type": "defn_end", "start": 10, "end": 11, "line": 1, "col": 10 }
      { "type": "newline", "start": 11, "end": 12, "line": 1, "col": 11 }
      """
    And stderr is empty

  # pairing-law-model: today's pairing/scope behavior, pinned before the model.
  Scenario: a same-text pair counts three items and reports no block_start
    Given a file "anchor.toml" with:
      """
      [blocks]
      open = "|"
      close = "|"
      [[patterns]]
      type = "f"
      sequence = ["let", "$name:IDENTIFIER"]
      [[patterns.count]]
      field = "n"
      open = "|"
      close = "|"
      separator = ","
      """
    When I run "parse - -g anchor.toml --jsonl" with stdin:
      """
      let f = |x, y, z|
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "f", "start": 0, "end": 5, "line": 1, "confidence": 0.43, "col": 0, "name": "f", "n": 3 }
      """
    And stderr is empty

  Scenario: a same-text pair's second instance starts at the next occurrence
    Given a file "anchor.toml" with:
      """
      [blocks]
      open = "|"
      close = "|"
      [[patterns]]
      type = "f"
      sequence = ["let", "$name:IDENTIFIER"]
      [[patterns.count]]
      field = "n"
      open = "|"
      close = "|"
      separator = ","
      """
    When I run "parse - -g anchor.toml --jsonl" with stdin:
      """
      let f = |x, y| z |
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "f", "start": 0, "end": 5, "line": 1, "confidence": 0.43, "col": 0, "name": "f", "n": 2 }
      """
    And stderr is empty

  Scenario: a same-text pair counts from the first anchor at or after the match
    Given a file "anchor.toml" with:
      """
      [blocks]
      open = "|"
      close = "|"
      [[patterns]]
      type = "f"
      sequence = ["let", "$name:IDENTIFIER"]
      [[patterns.count]]
      field = "n"
      open = "|"
      close = "|"
      separator = ","
      """
    When I run "parse - -g anchor.toml --jsonl" with stdin:
      """
      |a| let f = |x, y, w|
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "f", "start": 4, "end": 9, "line": 1, "confidence": 0.43, "col": 4, "name": "f", "n": 3 }
      """
    And stderr is empty

  Scenario: block scope is the innermost open instance
    Given a file "scope.toml" with:
      """
      [blocks]
      open = "{"
      close = "}"
      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", "("]
      """
    When I run "parse - -g scope.toml --jsonl" with stdin:
      """
      a( { b( { c( } d( } e(
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "callee": "a" }
      { "type": "call", "start": 5, "end": 7, "line": 1, "confidence": 1.00, "col": 5, "block_start": 3, "callee": "b" }
      { "type": "call", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "col": 10, "block_start": 8, "callee": "c" }
      { "type": "call", "start": 15, "end": 17, "line": 1, "confidence": 1.00, "col": 15, "block_start": 3, "callee": "d" }
      { "type": "call", "start": 20, "end": 22, "line": 1, "confidence": 1.00, "col": 20, "callee": "e" }
      """
    And stderr is empty

  Scenario: a stray closer is ignored
    Given a file "scope.toml" with:
      """
      [blocks]
      open = "{"
      close = "}"
      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", "("]
      """
    When I run "parse - -g scope.toml --jsonl" with stdin:
      """
      a( } b( { c(
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "call", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "callee": "a" }
      { "type": "call", "start": 5, "end": 7, "line": 1, "confidence": 1.00, "col": 5, "callee": "b" }
      { "type": "call", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "col": 10, "block_start": 8, "callee": "c" }
      """
    And stderr is empty

  Scenario: the match's own last token counts for block scope
    Given a file "own.toml" with:
      """
      [blocks]
      open = "{"
      close = "}"
      [[patterns]]
      type = "fn"
      sequence = ["fn", "$name:IDENTIFIER", "{"]
      """
    When I run "parse - -g own.toml --jsonl" with stdin:
      """
      fn f {
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "fn", "start": 0, "end": 6, "line": 1, "confidence": 0.56, "col": 0, "block_start": 5, "name": "f" }
      """
    And stderr is empty

  Scenario: token text includes a module_doc token
    When I run "parse tests/fixtures/doc_comments_zig.zig -g examples/grammars/zig.toml --tokens --jsonl --node module_doc --token-text"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "module_doc", "start": 17, "end": 24, "line": 3, "col": 0, "text": "//! mod" }
      """
    And stderr is empty

  Scenario: a code-point range in a char-set spec tokenizes matching characters
    Given a file "g.toml" with:
      """
      [language]
      name = "greek"

      [tokens]
      extends = "c_family"

      [tokens.fragments]
      ident_first = { one_of = "a-zA-Z_α-ω" }
      ident_rest  = { zero_or_more = "a-zA-Z0-9_α-ω" }

      [[patterns]]
      type = "symbol"
      sequence = ["$name:IDENTIFIER"]
      """
    Given a file "s.txt" with:
      """
      λ x
      """
    When I run "parse s.txt -g g.toml --tokens --token-text --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "λ" }
      { "type": "identifier", "start": 3, "end": 4, "line": 1, "col": 3, "text": "x" }
      { "type": "newline", "start": 4, "end": 5, "line": 1, "col": 4, "text": "\n" }
      """
    And stderr is empty

  Scenario: a char-set range can cross ASCII and non-ASCII code points
    Given a file "g.toml" with:
      """
      [language]
      name = "latin"

      [tokens]
      extends = "c_family"

      [tokens.fragments]
      ident_first = { one_of = "a-é" }
      ident_rest  = { zero_or_more = "a-é" }

      [[patterns]]
      type = "symbol"
      sequence = ["$name:IDENTIFIER"]
      """
    Given a file "s.txt" with:
      """
      café
      """
    When I run "parse s.txt -g g.toml --tokens --token-text --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 5, "line": 1, "col": 0, "text": "café" }
      { "type": "newline", "start": 5, "end": 6, "line": 1, "col": 5, "text": "\n" }
      """
    And stderr is empty

  Scenario: an until escape may be one non-ASCII character
    Given a file "esc.toml" with:
      """
      [tokens]
      extends = "c_family"
      q = ["«", { until = { close = "»", escape = "¤" } }]
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER", "("]
      """
    And a file "e.src" with:
      """
      x «a¤»b» f(
      """
    When I run "parse e.src -g esc.toml --tokens --token-text --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 1, "line": 1, "col": 0, "text": "x" }
      { "type": "q", "start": 2, "end": 12, "line": 1, "col": 2, "text": "«a¤»b»" }
      { "type": "identifier", "start": 13, "end": 14, "line": 1, "col": 13, "text": "f" }
      { "type": "delimiter", "start": 14, "end": 15, "line": 1, "col": 14, "text": "(" }
      { "type": "newline", "start": 15, "end": 16, "line": 1, "col": 15, "text": "\n" }
      """
    And stderr is empty

  Scenario: quoted punctuation literals match finite-literal kinds of any length or script
    Given a file "punct.toml" with:
      """
      [tokens]
      extends = "c_family"
      arrow = "→"
      darrow = "->"
      [[patterns]]
      type = "arrow"
      sequence = ["$a:IDENTIFIER", "->", "$b:IDENTIFIER"]
      [[patterns]]
      type = "uarrow"
      sequence = ["$a:IDENTIFIER", "→", "$b:IDENTIFIER"]
      [[patterns]]
      type = "plus"
      sequence = ["$a:IDENTIFIER", "+", "$b:IDENTIFIER"]
      """
    And a file "p.src" with:
      """
      a -> b
      c → d
      e + f
      """
    When I run "parse p.src -g punct.toml --format {type}_{line}"
    Then the exit code is 0
    And stdout is:
      """
      arrow_1
      uarrow_2
      plus_3
      """
    And stderr is empty

  Scenario: quoted punctuation literals match a redeclared operator run kind
    Given a file "p5b.toml" with:
      """
      [tokens]
      extends = "c_family"
      operator = { one_or_more = '+\-*/=<>!&|^%~→' }
      [[patterns]]
      type = "darrow"
      sequence = ["$a:IDENTIFIER", "->", "$b:IDENTIFIER"]
      [[patterns]]
      type = "uarrow"
      sequence = ["$a:IDENTIFIER", "→", "$b:IDENTIFIER"]
      [[patterns]]
      type = "plus"
      sequence = ["$a:IDENTIFIER", "+", "$b:IDENTIFIER"]
      """
    And a file "p.src" with:
      """
      a -> b
      c → d
      e + f
      """
    When I run "parse p.src -g p5b.toml --format {type}_{line}"
    Then the exit code is 0
    And stdout is:
      """
      darrow_1
      uarrow_2
      plus_3
      """
    And stderr is empty

  Scenario: a quoted non-ASCII punctuation literal matches a one_of operator kind
    Given a file "p5c.toml" with:
      """
      [tokens]
      extends = "c_family"
      operator = { one_of = '+\-*/=<>!&|^%~→' }
      [[patterns]]
      type = "uarrow"
      sequence = ["$a:IDENTIFIER", "→", "$b:IDENTIFIER"]
      [[patterns]]
      type = "plus"
      sequence = ["$a:IDENTIFIER", "+", "$b:IDENTIFIER"]
      """
    And a file "p.src" with:
      """
      a -> b
      c → d
      e + f
      """
    When I run "parse p.src -g p5c.toml --format {type}_{line}"
    Then the exit code is 0
    And stdout is:
      """
      uarrow_2
      plus_3
      """
    And stderr is empty

  Scenario: under the Preset a quoted -> is two tokens and is not a punctuation literal
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "arrow"
      sequence = ["$a:IDENTIFIER", "->", "$b:IDENTIFIER"]
      [[patterns]]
      type = "minus"
      sequence = ["$a:IDENTIFIER", "-", ">"]
      """
    When I run "parse - -g g.toml --format {type}" with stdin:
      """
      a -> b
      """
    Then the exit code is 0
    And stdout is:
      """
      minus
      """
    And stderr is empty

  Scenario: a capture suffix member is a whole code point
    Given a file "suffix.toml" with:
      """
      [tokens]
      extends = "c_family"
      [[patterns]]
      type = "call"
      sequence = ["$name:IDENTIFIER", "("]
      [[patterns.capture]]
      field = "name"
      suffix = "→"
      """
    When I run "parse - -g suffix.toml --field name" with stdin:
      """
      foo→(
      """
    Then the exit code is 0
    And stdout is:
      """
      foo→
      """
    And stderr is empty

  Scenario: Greek identifiers from grammar fragments, antt style
    Given a file "g.toml" with:
      """
      [language]
      name = "antt"
      [tokens]
      extends = "c_family"
      [tokens.fragments]
      ident_first = { one_of = "a-zA-Z_α-ωΑ-Ω" }
      ident_rest = { zero_or_more = "a-zA-Z0-9_α-ωΑ-Ω'" }
      [[patterns]]
      type = "def"
      sequence = ["$name:IDENTIFIER", "="]
      """
    When I run "parse - -g g.toml --names-only" with stdin:
      """
      λx' = Γ
      Δ = αβ
      """
    Then the exit code is 0
    And stdout is:
      """
      λx'
      Δ
      """
    And stderr is empty

  Scenario: explicit min_confidence above a partial confidence drops the partial
    Given a file "g.toml" with:
      """
      [language]
      name = "g6"
      [keywords]
      k = ["aa","bb","cc","dd","ee","ff"]
      [weights]
      min_confidence = 0.9
      [[patterns]]
      type = "six"
      sequence = ["aa","bb","cc","dd","ee","ff"]
      """
    And a file "in.txt" with:
      """
      aa bb
      """
    When I run "parse in.txt -g g.toml --format {type},{partial},{matched},{total}"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty

  Scenario: explicit min_confidence 0 disables the floor
    Given a file "g.toml" with:
      """
      [language]
      name = "g7"
      [keywords]
      k = ["aa","bb","cc","dd","ee","ff","gg"]
      [weights]
      keyword = 0.5
      identifier = 0.2
      symbol = 0.2
      relaxed_keyword = 0.1
      min_confidence = 0
      [[patterns]]
      type = "seven"
      sequence = ["aa","bb","cc","dd","ee","ff","gg"]
      """
    And a file "in.txt" with:
      """
      aa bb
      """
    When I run "parse in.txt -g g.toml --format {type},{partial},{matched},{total}"
    Then the exit code is 0
    And stdout is:
      """
      seven,true,2,7
      """
    And stderr is empty

  Scenario: derived floor keeps an admissible long-pattern partial
    Given a file "g.toml" with:
      """
      [language]
      name = "g7"
      [keywords]
      k = ["aa","bb","cc","dd","ee","ff","gg"]
      [weights]
      keyword = 0.5
      identifier = 0.2
      symbol = 0.2
      relaxed_keyword = 0.1
      [[patterns]]
      type = "seven"
      sequence = ["aa","bb","cc","dd","ee","ff","gg"]
      """
    And a file "in.txt" with:
      """
      aa bb
      """
    When I run "parse in.txt -g g.toml --format {type},{partial},{matched},{total}"
    Then the exit code is 0
    And stdout is:
      """
      seven,true,2,7
      """
    And stderr is empty

  Scenario: min_confidence outside range is rejected
    Given a file "g.toml" with:
      """
      [language]
      name = "t"
      [keywords]
      k = ["a"]
      [weights]
      min_confidence = 1.5
      [[patterns]]
      type = "x"
      sequence = ["a"]
      """
    And a file "in.txt" with:
      """
      a
      """
    When I run "parse in.txt -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "weights must be finite and non-negative, and min_confidence must be between 0 and 1"

  Scenario: non-number min_confidence is rejected
    Given a file "g.toml" with:
      """
      [language]
      name = "t"
      [keywords]
      k = ["a"]
      [weights]
      min_confidence = "high"
      [[patterns]]
      type = "x"
      sequence = ["a"]
      """
    And a file "in.txt" with:
      """
      a
      """
    When I run "parse in.txt -g g.toml"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "invalid weight value, weights must be finite and non-negative"

  Scenario: derived floor includes prior and keeps cheapest admissible prefix
    Given a file "g.toml" with:
      """
      [language]
      name = "t"
      [keywords]
      k = ["aa","bb","cc","dd","ee"]
      [weights]
      keyword = 1.0
      identifier = 1.0
      symbol = 0.5
      relaxed_keyword = 0.5
      [[patterns]]
      type = "five"
      prior = 0.4
      sequence = ["aa","bb","cc","dd","ee"]
      """
    And a file "in.txt" with:
      """
      aa bb
      """
    When I run "parse in.txt -g g.toml --format {type},{partial},{matched},{total}"
    Then the exit code is 0
    And stdout is:
      """
      five,true,2,5
      """
    And stderr is empty

  Scenario: pattern whose derived floor reaches the cap keeps existing behavior
    Given a file "g6.toml" with:
      """
      [language]
      name = "g6"
      [keywords]
      k = ["aa","bb","cc","dd","ee","ff"]
      [weights]
      keyword = 0.5
      identifier = 0.2
      symbol = 0.2
      relaxed_keyword = 0.1
      [[patterns]]
      type = "six"
      sequence = ["aa","bb","cc","dd","ee","ff"]
      """
    And a file "in.txt" with:
      """
      aa bb
      """
    When I run "parse in.txt -g g6.toml --format {type},{partial},{matched},{total}"
    Then the exit code is 0
    And stdout is:
      """
      six,true,2,6
      """
    And stderr is empty
