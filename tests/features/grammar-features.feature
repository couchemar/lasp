Feature: grammar features end to end
  Scenario: count tables emit integer fields
    When I run "parse tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "fn", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "n": "add", "args": 3 }, { "type": "fn", "start": 19, "end": 27, "line": 2, "confidence": 1.00, "col": 0, "n": "empty", "args": 0 }, { "type": "fn", "start": 33, "end": 39, "line": 3, "confidence": 1.00, "col": 0, "n": "one", "args": 1 } ] }
      """
    And stderr is empty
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
