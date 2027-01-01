Feature: parse output framing
  Scenario: wrapped JSON with a grammar
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "const", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "std", "decl_end": 27 }, { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }, { "type": "pub_function", "start": 29, "end": 40, "line": 3, "confidence": 1.00, "col": 0, "name": "add", "body_end": 81 } ] }
      """
    And stderr is empty

  Scenario: jsonl prints one event per line
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "const", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "std", "decl_end": 27 }
      { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }
      { "type": "pub_function", "start": 29, "end": 40, "line": 3, "confidence": 1.00, "col": 0, "name": "add", "body_end": 81 }
      """
    And stderr is empty

  Scenario: names-only prints the first capture per event
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      std
      import
      add
      """

  Scenario: node filter keeps one event type
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node pub_function"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "pub_function", "start": 29, "end": 40, "line": 3, "confidence": 1.00, "col": 0, "name": "add", "body_end": 81 } ] }
      """

  Scenario: node filter with no match prints nothing in jsonl
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node function --jsonl"
    Then the exit code is 0
    And stdout is empty

  Scenario: incomplete function header emits a partial event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      fn add
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "partial": true, "matched": 2, "total": 3, "unclosed": true, "name": "add", "body_end": 7 } ] }
      """
    And stderr is empty

  Scenario: completed function header emits a full event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      fn add()
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "unclosed": true, "name": "add", "body_end": 9 } ] }
      """
    And stderr is empty

  Scenario: stdin payload with jsonl
    When I run "parse - -g examples/grammars/zig.toml --jsonl" with stdin:
      """
      fn add() void {}
      fn sub() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "name": "add", "body_end": 16 }
      { "type": "function", "start": 17, "end": 24, "line": 2, "confidence": 1.00, "col": 0, "name": "sub", "body_end": 33 }
      """

  Scenario: stdin payload with node and names-only
    When I run "parse - -g examples/grammars/zig.toml --node function --names-only" with stdin:
      """
      fn add() void {}
      fn sub() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      add
      sub
      """
  Scenario: raw tokens without a grammar
    When I run "parse tests/fixtures/sample.zig"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 5, "line": 1, "col": 0 }, { "type": "identifier", "start": 6, "end": 9, "line": 1, "col": 6 }, { "type": "operator", "start": 10, "end": 11, "line": 1, "col": 10 }, { "type": "symbol", "start": 12, "end": 13, "line": 1, "col": 12 }, { "type": "identifier", "start": 13, "end": 19, "line": 1, "col": 13 }, { "type": "delimiter", "start": 19, "end": 20, "line": 1, "col": 19 }, { "type": "string", "start": 20, "end": 25, "line": 1, "col": 20 }, { "type": "delimiter", "start": 25, "end": 26, "line": 1, "col": 25 }, { "type": "symbol", "start": 26, "end": 27, "line": 1, "col": 26 }, { "type": "newline", "start": 27, "end": 28, "line": 1, "col": 27 }, { "type": "newline", "start": 28, "end": 29, "line": 2, "col": 0 }, { "type": "identifier", "start": 29, "end": 32, "line": 3, "col": 0 }, { "type": "identifier", "start": 33, "end": 35, "line": 3, "col": 4 }, { "type": "identifier", "start": 36, "end": 39, "line": 3, "col": 7 }, { "type": "delimiter", "start": 39, "end": 40, "line": 3, "col": 10 }, { "type": "identifier", "start": 40, "end": 41, "line": 3, "col": 11 }, { "type": "symbol", "start": 41, "end": 42, "line": 3, "col": 12 }, { "type": "identifier", "start": 43, "end": 46, "line": 3, "col": 14 }, { "type": "symbol", "start": 46, "end": 47, "line": 3, "col": 17 }, { "type": "identifier", "start": 48, "end": 49, "line": 3, "col": 19 }, { "type": "symbol", "start": 49, "end": 50, "line": 3, "col": 20 }, { "type": "identifier", "start": 51, "end": 54, "line": 3, "col": 22 }, { "type": "delimiter", "start": 54, "end": 55, "line": 3, "col": 25 }, { "type": "identifier", "start": 56, "end": 59, "line": 3, "col": 27 }, { "type": "delimiter", "start": 60, "end": 61, "line": 3, "col": 31 }, { "type": "newline", "start": 61, "end": 62, "line": 3, "col": 32 }, { "type": "indent", "start": 62, "end": 66, "line": 4, "col": 0 }, { "type": "identifier", "start": 66, "end": 72, "line": 4, "col": 4 }, { "type": "identifier", "start": 73, "end": 74, "line": 4, "col": 11 }, { "type": "operator", "start": 75, "end": 76, "line": 4, "col": 13 }, { "type": "identifier", "start": 77, "end": 78, "line": 4, "col": 15 }, { "type": "symbol", "start": 78, "end": 79, "line": 4, "col": 16 }, { "type": "newline", "start": 79, "end": 80, "line": 4, "col": 17 }, { "type": "delimiter", "start": 80, "end": 81, "line": 5, "col": 0 }, { "type": "newline", "start": 81, "end": 82, "line": 5, "col": 1 } ] }
      """
    And stderr is empty
  Scenario: wrapped JSON with the fixture grammar
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }, { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty
  Scenario: unknown grammar keys are accepted
    When I run "parse - -g tests/fixtures/grammars/unknown_keys.toml --names-only" with stdin:
      """
      fn alpha() void {}
      fn beta() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      alpha
      beta
      """
    And stderr is empty
  Scenario: unknown pattern key does not filter an indented function
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/unknown_keys.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty
  Scenario: erlang grammar with column-0 position filtering
    When I run "parse tests/fixtures/sample.erl -g examples/grammars/erlang.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "module", "start": 0, "end": 14, "line": 1, "confidence": 1.00, "col": 0, "name": "sample" }, { "type": "export", "start": 17, "end": 25, "line": 2, "confidence": 1.00, "col": 0 }, { "type": "spec", "start": 36, "end": 46, "line": 4, "confidence": 1.00, "col": 0, "name": "add" }, { "type": "function", "start": 82, "end": 86, "line": 5, "confidence": 1.00, "col": 0, "name": "add" }, { "type": "function", "start": 107, "end": 113, "line": 8, "confidence": 1.00, "col": 0, "name": "hello" }, { "type": "call", "start": 122, "end": 132, "line": 9, "confidence": 1.00, "col": 4, "callee": "io", "name": "format" } ] }
      """
    And stderr is empty
  Scenario: names-only with an extent field prints names not offsets
    When I run "parse - -g tests/fixtures/grammars/extent_brace.toml --names-only" with stdin:
      """
      fn alpha() { x }
      fn beta() { y }
      """
    Then the exit code is 0
    And stdout is:
      """
      alpha
      beta
      """
    And stderr is empty
  Scenario: names-only with an extent field and no string capture prints the offsets
    When I run "parse - -g tests/fixtures/grammars/extent_terminator.toml --names-only" with stdin:
      """
      foo()
      body.
      bar()
      x.
      """
    Then the exit code is 0
    And stdout is:
      """
      21
      21
      """
    And stderr is empty
  Scenario: names-only with a node that matches nothing is empty
    When I run "parse tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml --node nosuchtype --names-only"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: names-only listing ends in one newline
    When I run "parse tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      empty
      one
      """
    And stderr is empty
  Scenario: count field is a bare integer in wrapped JSON
    When I run "parse tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "fn", "start": 0, "end": 6, "line": 1, "confidence": 1.00, "col": 0, "n": "add", "args": 3 }, { "type": "fn", "start": 19, "end": 27, "line": 2, "confidence": 1.00, "col": 0, "n": "empty", "args": 0 }, { "type": "fn", "start": 33, "end": 39, "line": 3, "confidence": 1.00, "col": 0, "n": "one", "args": 1 } ] }
      """
    And stderr is empty
  Scenario: jsonl with names-only is rejected
    When I run "parse tests/fixtures/counts_sample.txt -g tests/fixtures/grammars/counts.toml --jsonl --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "mutually exclusive"
  Scenario: stdin payload with the fixture grammar
    When I run "parse - --grammar tests/fixtures/grammars/zig.toml" with stdin:
      """
      const std = @import("std");

      pub fn add(a: i32, b: i32) i32 {
          return a + b;
      }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }, { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty
  Scenario: empty stdin prints an empty events object
    When I run "parse - -g tests/fixtures/grammars/zig.toml" with stdin:
      """
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: node filter with the fixture grammar
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --node function"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 33, "end": 40, "line": 3, "confidence": 1.00, "col": 4, "name": "add" } ] }
      """
    And stderr is empty
  Scenario: node filter with no match prints an empty events object
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --node nonexistent"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: node filter without a grammar is a usage error
    When I run "parse tests/fixtures/sample.zig --node function"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars\n"
  Scenario: short node filter without a grammar names the long flag
    When I run "parse tests/fixtures/sample.zig -n function"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars\n"
  Scenario: node filter on stdin without a grammar is a usage error
    When I run "parse - --node function" with stdin:
      """
      fn add() void {}
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --node has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or --tokens\n"
  Scenario: names-only on stdin without a grammar does not offer the default directory
    When I run "parse - --names-only" with stdin:
      """
      fn add() void {}
      """
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only has no effect on parse without a grammar; pass -g/--grammar or --grammar-dir\n"
  Scenario: alternatives without a grammar is a usage error
    When I run "parse tests/fixtures/sample.zig --alternatives"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"
  Scenario: resemble without a grammar is a usage error
    When I run "parse tests/fixtures/sample.zig --resemble"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --resemble has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"
  Scenario: provenance without a grammar is a usage error
    When I run "parse tests/fixtures/sample.zig --provenance"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --provenance has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"
  Scenario: alternatives with names-only is a usage error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --alternatives --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is only valid with JSON output\n"
  Scenario: alternatives with field is a usage error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --alternatives --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --alternatives is only valid with JSON output\n"
  Scenario: resemble with format is a usage error
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --resemble --format {name}"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --resemble is only valid with JSON output\n"
  Scenario: a missing source is reported before a flag that needs a grammar
    When I run "parse missing.zig --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: file not found: missing.zig\nerror: failed to read file: missing.zig\n"
  Scenario: names-only with the fixture grammar
    When I run "parse tests/fixtures/sample.zig -g tests/fixtures/grammars/zig.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      import
      add
      """
    And stderr is empty
  Scenario: stdin with node and names-only over two functions
    When I run "parse - --grammar tests/fixtures/grammars/zig.toml --node function --names-only" with stdin:
      """
      const std = @import("std");

      pub fn add(a: i32, b: i32) i32 {
          return a + b;
      }

      pub fn sub(x: i32, y: i32) i32 {
          return x - y;
      }
      """
    Then the exit code is 0
    And stdout is:
      """
      add
      sub
      """
    And stderr is empty
  Scenario: parse names-only has no trailing blank line
    When I run "parse - -g examples/grammars/zig.toml --node function --names-only" with stdin:
      """
      fn a() void {}
      fn b() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      a
      b
      """
    And stderr is empty
  Scenario: query names-only has no trailing blank line
    When I run "query function - -g examples/grammars/zig.toml --names-only" with stdin:
      """
      fn a() void {}
      fn b() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      a
      b
      """
    And stderr is empty
  Scenario: names-only with a node that matches nothing is zero bytes
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node nosuchtype --names-only"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  Scenario: erlang comment line does not break the function head
    When I run "parse - --grammar examples/grammars/erlang.toml --node function --names-only" with stdin:
      """
      % hello
      foo() -> ok.
      """
    Then the exit code is 0
    And stdout is:
      """
      foo
      """
    And stderr is empty
  Scenario: apostrophe in an erlang comment does not swallow function heads
    When I run "parse tests/fixtures/comments.erl -g examples/grammars/erlang.toml --node function --names-only"
    Then the exit code is 0
    And stdout is:
      """
      ann
      greet
      add
      triple
      noop
      oneliner
      """
    And stderr is empty
  Scenario: a lone capture or capture plus punctuation prefix is not a partial event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      let x = foo;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: a top-level const declaration emits a const event
    When I run "parse - -g examples/grammars/zig.toml --node const" with stdin:
      """
      /// doc
      const limit = 8;
      pub const shared = 3;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "const", "start": 8, "end": 19, "line": 2, "confidence": 1.00, "col": 0, "name": "limit", "doc": "doc", "decl_end": 24 }, { "type": "const", "start": 25, "end": 41, "line": 3, "confidence": 1.00, "col": 0, "name": "shared", "decl_end": 46 } ] }
      """
    And stderr is empty
  Scenario: a top-level var declaration emits a var event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      var counter = 0;
      pub var limit: u8 = 1;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "var", "start": 0, "end": 11, "line": 1, "confidence": 1.00, "col": 0, "name": "counter", "decl_end": 16 }, { "type": "var", "start": 17, "end": 30, "line": 2, "confidence": 1.00, "col": 0, "name": "limit", "decl_end": 39 } ] }
      """
    And stderr is empty
  Scenario: a const decl_end skips a semicolon inside a string and spans lines
    When I run "parse - -g examples/grammars/zig.toml --node const" with stdin:
      """
      const msg = "a;b";
      const v =
          foo(
            1);
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "const", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "msg", "decl_end": 18 }, { "type": "const", "start": 19, "end": 26, "line": 2, "confidence": 1.00, "col": 0, "name": "v", "decl_end": 47 } ] }
      """
    And stderr is empty
  Scenario: a const struct declaration is a struct event and no const event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      const T = struct { x: u8 };
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "struct", "start": 0, "end": 16, "line": 1, "confidence": 1.00, "col": 0, "name": "T", "body_end": 26 } ] }
      """
    And stderr is empty
  Scenario: a const enum declaration is an enum event and no const event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      const E = enum { a };
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "enum", "start": 0, "end": 14, "line": 1, "confidence": 1.00, "col": 0, "name": "E", "body_end": 20 } ] }
      """
    And stderr is empty
  Scenario: a const type inside a parameter type is not a struct event
    When I run "parse - -g examples/grammars/zig.toml --node struct" with stdin:
      """
      fn f(a: []const u8) void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [] }
      """
    And stderr is empty
  Scenario: a local const inside a function emits no declaration event
    When I run "parse - -g examples/grammars/zig.toml" with stdin:
      """
      fn g() void {
          const loc = 1;
      }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 1.00, "col": 0, "name": "g", "body_end": 34 } ] }
      """
    And stderr is empty
  Scenario: an absent optional tail at end of input is a full event
    When I run "parse - -g tests/fixtures/grammars/optional_tail.toml" with stdin:
      """
      fn add
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "name": "add" } ] }
      """
    And stderr is empty
  Scenario: the optional-skip path retries the triggering token from the root
    When I run "parse - -g tests/fixtures/grammars/optional_skip.toml" with stdin:
      """
      a x y
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "ab", "start": 0, "end": 1, "line": 1, "confidence": 0.50, "col": 0 }, { "type": "xy", "start": 2, "end": 5, "line": 1, "confidence": 1.00, "col": 2 } ] }
      """
    And stderr is empty
  Scenario: a partial loser in alternatives carries the partial marker
    When I run "parse - -g tests/fixtures/grammars/partial_alt.toml --alternatives" with stdin:
      """
      fn add
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "opt", "start": 0, "end": 6, "line": 1, "confidence": 0.78, "col": 0, "n": "add", "alternatives": [ { "type": "req", "confidence": 0.64, "partial": true, "n": "add" } ] } ] }
      """
    And stderr is empty
  Scenario: names-only of pub_function with the example grammar
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node pub_function --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      """
    And stderr is empty
  Scenario: query jsonl prints one event per line
    When I run "query * tests/fixtures/sample.zig -g examples/grammars/zig.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "const", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "name": "std", "decl_end": 27 }
      { "type": "call", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13, "callee": "import" }
      { "type": "pub_function", "start": 29, "end": 40, "line": 3, "confidence": 1.00, "col": 0, "name": "add", "body_end": 81 }
      """
    And stderr is empty
  Scenario: raw tokens jsonl print one token per line
    When I run "parse tests/fixtures/sample.zig --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 5, "line": 1, "col": 0 }
      { "type": "identifier", "start": 6, "end": 9, "line": 1, "col": 6 }
      { "type": "operator", "start": 10, "end": 11, "line": 1, "col": 10 }
      { "type": "symbol", "start": 12, "end": 13, "line": 1, "col": 12 }
      { "type": "identifier", "start": 13, "end": 19, "line": 1, "col": 13 }
      { "type": "delimiter", "start": 19, "end": 20, "line": 1, "col": 19 }
      { "type": "string", "start": 20, "end": 25, "line": 1, "col": 20 }
      { "type": "delimiter", "start": 25, "end": 26, "line": 1, "col": 25 }
      { "type": "symbol", "start": 26, "end": 27, "line": 1, "col": 26 }
      { "type": "newline", "start": 27, "end": 28, "line": 1, "col": 27 }
      { "type": "newline", "start": 28, "end": 29, "line": 2, "col": 0 }
      { "type": "identifier", "start": 29, "end": 32, "line": 3, "col": 0 }
      { "type": "identifier", "start": 33, "end": 35, "line": 3, "col": 4 }
      { "type": "identifier", "start": 36, "end": 39, "line": 3, "col": 7 }
      { "type": "delimiter", "start": 39, "end": 40, "line": 3, "col": 10 }
      { "type": "identifier", "start": 40, "end": 41, "line": 3, "col": 11 }
      { "type": "symbol", "start": 41, "end": 42, "line": 3, "col": 12 }
      { "type": "identifier", "start": 43, "end": 46, "line": 3, "col": 14 }
      { "type": "symbol", "start": 46, "end": 47, "line": 3, "col": 17 }
      { "type": "identifier", "start": 48, "end": 49, "line": 3, "col": 19 }
      { "type": "symbol", "start": 49, "end": 50, "line": 3, "col": 20 }
      { "type": "identifier", "start": 51, "end": 54, "line": 3, "col": 22 }
      { "type": "delimiter", "start": 54, "end": 55, "line": 3, "col": 25 }
      { "type": "identifier", "start": 56, "end": 59, "line": 3, "col": 27 }
      { "type": "delimiter", "start": 60, "end": 61, "line": 3, "col": 31 }
      { "type": "newline", "start": 61, "end": 62, "line": 3, "col": 32 }
      { "type": "indent", "start": 62, "end": 66, "line": 4, "col": 0 }
      { "type": "identifier", "start": 66, "end": 72, "line": 4, "col": 4 }
      { "type": "identifier", "start": 73, "end": 74, "line": 4, "col": 11 }
      { "type": "operator", "start": 75, "end": 76, "line": 4, "col": 13 }
      { "type": "identifier", "start": 77, "end": 78, "line": 4, "col": 15 }
      { "type": "symbol", "start": 78, "end": 79, "line": 4, "col": 16 }
      { "type": "newline", "start": 79, "end": 80, "line": 4, "col": 17 }
      { "type": "delimiter", "start": 80, "end": 81, "line": 5, "col": 0 }
      { "type": "newline", "start": 81, "end": 82, "line": 5, "col": 1 }
      """
    And stderr is empty
  Scenario: query names-only prints the first capture per event
    When I run "query * tests/fixtures/sample.zig -g examples/grammars/zig.toml --names-only"
    Then the exit code is 0
    And stdout is:
      """
      std
      import
      add
      """
    And stderr is empty

  Scenario: field prints one named capture per event
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name"
    Then the exit code is 0
    And stdout is "std\nadd\n"
    And stderr is empty

  Scenario: field prints an integer field per event
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field line"
    Then the exit code is 0
    And stdout is "1\n1\n3\n"

  Scenario: field prints confidence with two decimals
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field confidence"
    Then the exit code is 0
    And stdout is "1.00\n1.00\n1.00\n"

  Scenario: field absent on every event prints nothing
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field nope"
    Then the exit code is 0
    And stdout is empty

  Scenario: format substitutes placeholders and keeps literal text
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --format {line}:{name}"
    Then the exit code is 0
    And stdout is:
      """
      1:std
      1:
      3:add
      """

  Scenario: format prints literal braces for doubled braces
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --format {{x}}"
    Then the exit code is 0
    And stdout is:
      """
      {x}
      {x}
      {x}
      """

  Scenario: format resolves file to - for stdin
    When I run "parse - -g examples/grammars/zig.toml --format {file}:{line}" with stdin:
      """
      fn add() void {}
      """
    Then the exit code is 0
    And stdout is "-:1\n"

  Scenario: node filter applies before field output
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --node pub_function --field name"
    Then the exit code is 0
    And stdout is "add\n"

  Scenario: unescaped brace in a template is a usage error
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --format {"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid --format template: unescaped '{' at byte 0\n"

  Scenario: empty placeholder is a usage error
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --format {}"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid --format template: empty placeholder at byte 0\n"

  Scenario: field with no argument is a usage error
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field requires a value\n"

  Scenario: field and format are mutually exclusive
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name --format {line}"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field and --format are mutually exclusive\n"

  Scenario: field and names-only are mutually exclusive
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format and --names-only are mutually exclusive\n"

  Scenario: field and jsonl are mutually exclusive
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field name --jsonl"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field/--format and --jsonl are mutually exclusive\n"
  # Review follow-ups (failing first). Finding 1: matched and total resolve.
  Scenario: format prints matched and total of a partial event
    When I run "parse tests/fixtures/partial_field.txt -g tests/fixtures/grammars/partial_field.toml --format {matched}/{total}:{partial}"
    Then the exit code is 0
    And stdout is "3/4:true\n"
    And stderr is empty
  Scenario: field prints matched of a partial event
    When I run "parse tests/fixtures/partial_field.txt -g tests/fixtures/grammars/partial_field.toml --field matched"
    Then the exit code is 0
    And stdout is "3\n"
    And stderr is empty
  Scenario: field matched prints nothing for a full event
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --field matched"
    Then the exit code is 0
    And stdout is empty
    And stderr is empty
  # Finding 4: a multi-line capture stays on one line.
  Scenario: field escapes a newline inside a capture value
    When I run "parse tests/fixtures/multiline_span.txt -g tests/fixtures/grammars/multiline_capture.toml --field text"
    Then the exit code is 0
    And stdout is "'one\\ntwo\\nthree'\n'x\\ny'\n"
    And stderr is empty
  Scenario: format escapes a newline inside a capture value but not in the template
    When I run "parse tests/fixtures/multiline_span.txt -g tests/fixtures/grammars/multiline_capture.toml --format [{text}]\t{line}"
    Then the exit code is 0
    And stdout is "['one\\ntwo\\nthree']\t1\n['x\\ny']\t4\n"
    And stderr is empty
  # Finding 5: no resolved grammar is a usage error for --field and --format.
  Scenario: field without a grammar is a usage error
    When I run "parse tests/fixtures/sample.zig --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"
  Scenario: format without a grammar is a usage error
    When I run "parse tests/fixtures/sample.zig --format {name}"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --format has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"
  Scenario: field without a grammar is reported before node without a grammar
    When I run "parse tests/fixtures/sample.zig --node function --field name"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --field has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"
  Scenario: names-only without a grammar exits 1 with one error line and no tokens
    When I run "parse tests/fixtures/sample.zig --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, or add grammars to .lasp/grammars\n"

  Scenario: grammar-dir runs every grammar regardless of extensions
    When I run "parse tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_multi_dir"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "tests/fixtures/sample.zig", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13 }, { "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 } ] }, { "file": "tests/fixtures/sample.zig", "grammar": "erlang2.toml", "language": "erlang", "events": [ { "type": "function", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13 }, { "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 } ] } ]
      """
    And stderr is empty

  Scenario: one grammar in the directory prints the single-grammar shape
    When I run "parse tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_one_dir"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 13, "end": 20, "line": 1, "confidence": 1.00, "col": 13 }, { "type": "function", "start": 36, "end": 40, "line": 3, "confidence": 1.00, "col": 7 } ] }
      """

  Scenario: grammar-dir reads stdin
    When I run "parse - --grammar-dir tests/fixtures/grammars_one_dir" with stdin:
      """
      fn add() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 3, "end": 7, "line": 1, "confidence": 1.00, "col": 3 } ] }
      """

  Scenario: a missing grammar directory is an error
    When I run "parse tests/fixtures/sample.zig --grammar-dir nope/"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: grammar directory not found: nope/\n"

  Scenario: an empty grammar directory is an error
    When I run "parse tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_empty_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: no grammars found in tests/fixtures/grammars_empty_dir\n"

  Scenario: -g with --grammar-dir is a usage error
    When I run "parse tests/fixtures/sample.zig -g examples/grammars/zig.toml --grammar-dir tests/fixtures/grammars_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: -g/--grammar and --grammar-dir are mutually exclusive\n"

  Scenario: a malformed grammar in the set is reported and nothing is printed
    When I run "parse tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_bad_set_dir"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: invalid TOML syntax in grammar file: tests/fixtures/grammars_bad_set_dir/b_bad.toml\n"

  Scenario: a missing target file is reported before the grammar directory
    When I run "parse nope.txt --grammar-dir nope/"
    Then the exit code is 1
    And stdout is empty
    And stderr contains "error: file not found: nope.txt"

  Scenario: format over an explicit set prints grammar and language
    When I run "parse tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_multi_dir --format {grammar}:{language}"
    Then the exit code is 0
    And stdout is:
      """
      erlang.toml:erlang
      erlang.toml:erlang
      erlang2.toml:erlang
      erlang2.toml:erlang
      """

  Scenario: names-only with several explicit grammars is rejected
    When I run "parse tests/fixtures/sample.zig --grammar-dir tests/fixtures/grammars_multi_dir --node function --names-only"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: --names-only requires a single grammar (pass -g/--grammar)\n"

  Scenario: provenance writes the pattern index in wrapped JSON
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --provenance"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "pattern": 1, "col": 0, "name": "alpha" }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "pattern": 0, "col": 0, "name": "beta" }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "pattern": 2, "col": 0, "callee": "gamma" } ] }
      """

  Scenario: provenance writes the pattern index in jsonl
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --provenance --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "pattern": 1, "col": 0, "name": "alpha" }
      { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "pattern": 0, "col": 0, "name": "beta" }
      { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "pattern": 2, "col": 0, "callee": "gamma" }
      """

  Scenario: provenance writes the pattern index with several grammars
    When I run "parse tests/fixtures/union_sample.txt --grammar-dir tests/fixtures/grammars_dir --provenance"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "events": [ { "type": "function", "start": 3, "end": 10, "line": 1, "confidence": 1.00, "pattern": 0, "col": 3 } ] }, { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "events": [] } ]
      """

  Scenario: provenance writes the pattern index on a grammar alternative
    When I run "parse tests/fixtures/union_sample.txt -g tests/fixtures/grammars/union.toml --provenance --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "decl", "start": 0, "end": 10, "line": 1, "confidence": 1.00, "pattern": 1, "col": 0, "name": "alpha", "alternatives": [ { "type": "decl", "confidence": 1.00, "pattern": 0, "name": "alpha" } ] }, { "type": "decl", "start": 11, "end": 18, "line": 2, "confidence": 1.00, "pattern": 0, "col": 0, "name": "beta", "alternatives": [] }, { "type": "call", "start": 21, "end": 30, "line": 3, "confidence": 1.00, "pattern": 2, "col": 0, "callee": "gamma", "alternatives": [] } ] }
      """

  Scenario: provenance omits the pattern index on a resemblance alternative
    When I run "parse tests/fixtures/resemblance_sample.txt -g tests/fixtures/grammars/resemblance.toml --provenance --resemble"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "literal", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "pattern": 0, "col": 0, "alternatives": [ { "type": "number", "confidence": 0.83, "source": "resemblance", "resembled_kind": "number", "membership": 0.83 } ] }, { "type": "literal", "start": 5, "end": 9, "line": 1, "confidence": 1.00, "pattern": 0, "col": 5, "alternatives": [ { "type": "number", "confidence": 0.83, "source": "resemblance", "resembled_kind": "number", "membership": 0.83 } ] }, { "type": "num", "start": 10, "end": 12, "line": 1, "confidence": 1.00, "pattern": 1, "col": 10, "alternatives": [ { "type": "number", "confidence": 1.00, "source": "resemblance", "resembled_kind": "number", "membership": 1.00 } ] } ] }
      """

  Scenario: provenance writes the pattern index of a partial event
    When I run "parse tests/fixtures/partial_field.txt -g tests/fixtures/grammars/partial_field.toml --provenance"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "function", "start": 0, "end": 7, "line": 1, "confidence": 0.64, "pattern": 0, "col": 0, "partial": true, "matched": 3, "total": 4, "name": "add" } ] }
      """

  Scenario: tokens under a grammar with comments
    When I run "parse tests/fixtures/tok_comment_sample.txt -g tests/fixtures/grammars/tok_comments.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }, { "type": "newline", "start": 8, "end": 9, "line": 1, "col": 8 } ] }
      """

  Scenario: a block close longer than the rest of the source leaves the comment unclosed
    When I run "parse tests/fixtures/tok_comment_unclosed.txt -g tests/fixtures/grammars/tok_comment_long_close.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "comment", "start": 0, "end": 3, "line": 1, "col": 0 } ] }
      """
  Scenario: tokens of a grammar with declared token kinds
    When I run "parse tests/fixtures/tok_sample.txt -g tests/fixtures/grammars/tok_vocab.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }, { "type": "newline", "start": 8, "end": 9, "line": 1, "col": 8 }, { "type": "keyword", "start": 9, "end": 12, "line": 2, "col": 0 }, { "type": "ident", "start": 13, "end": 18, "line": 2, "col": 4 }, { "type": "newline", "start": 18, "end": 19, "line": 2, "col": 9 } ] }
      """

  Scenario: tokens filter by type name
    When I run "parse tests/fixtures/tok_sample.txt -g tests/fixtures/grammars/tok_vocab.toml --tokens --node keyword"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "keyword", "start": 9, "end": 12, "line": 2, "col": 0 } ] }
      """
  Scenario: a bare string wildcard matches a class string span kind
    When I run "parse - -g tests/fixtures/grammars/span_string.toml" with stdin:
      """
      "x"
      """
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "quoted", "start": 0, "end": 3, "line": 1, "confidence": 1.00, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: an attribute listed once in [keywords] is one keyword token
    When I run "parse - -g tests/fixtures/grammars/kw_implicit.toml --tokens" with stdin:
      """
      -module x
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "keyword", "start": 0, "end": 7, "line": 1, "col": 0 }, { "type": "identifier", "start": 8, "end": 9, "line": 1, "col": 8 }, { "type": "newline", "start": 9, "end": 10, "line": 1, "col": 9 } ] }
      """
    And stderr is empty
  Scenario: an unlisted attribute splits into operator and identifier
    When I run "parse - -g tests/fixtures/grammars/kw_implicit.toml --tokens" with stdin:
      """
      -foo x
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "operator", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "identifier", "start": 1, "end": 4, "line": 1, "col": 1 }, { "type": "identifier", "start": 5, "end": 6, "line": 1, "col": 5 }, { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 } ] }
      """
    And stderr is empty
  Scenario: the attribute name without dash stays an identifier
    When I run "parse - -g tests/fixtures/grammars/kw_implicit.toml --tokens" with stdin:
      """
      module
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 6, "line": 1, "col": 0 }, { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 } ] }
      """
    And stderr is empty
  Scenario: longest match across kinds: :foo is one word in Forth
    When I run "parse - -g examples/grammars/forth_tokens.toml --tokens" with stdin:
      """
      :foo
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "word", "start": 0, "end": 4, "line": 1, "col": 0 }, { "type": "newline", "start": 4, "end": 5, "line": 1, "col": 4 } ] }
      """
    And stderr is empty
  Scenario: longest match across kinds: ;; is one word in Forth
    When I run "parse - -g examples/grammars/forth_tokens.toml --tokens" with stdin:
      """
      ;;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "word", "start": 0, "end": 2, "line": 1, "col": 0 }, { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2 } ] }
      """
    And stderr is empty
  Scenario: tied lengths keep the earlier kind in Forth
    When I run "parse - -g examples/grammars/forth_tokens.toml --tokens" with stdin:
      """
      : foo ;
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "defn_start", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "word", "start": 2, "end": 5, "line": 1, "col": 2 }, { "type": "defn_end", "start": 6, "end": 7, "line": 1, "col": 6 }, { "type": "newline", "start": 7, "end": 8, "line": 1, "col": 7 } ] }
      """
    And stderr is empty
  Scenario: longest match across kinds: </script beats < in HTML
    When I run "parse - -g examples/grammars/html.toml --tokens" with stdin:
      """
      </script>
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"close_script\", \"start\": 0, \"end\": 8"
    And stderr is empty
  Scenario: longest match across kinds: <<- beats << in Bash
    When I run "parse - -g examples/grammars/bash.toml --tokens" with stdin:
      """
      <<-
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"here_mark\", \"start\": 0, \"end\": 3"
    And stderr is empty
  Scenario: longest match across kinds: triple quote beats double quote in Gherkin
    When I run "parse tests/fixtures/triple_quote_sample.txt -g tests/features/gherkin.toml --tokens"
    Then the exit code is 0
    And stdout contains "\"type\": \"docstring\", \"start\": 0, \"end\": 7"
    And stderr is empty
  Scenario: hex number is one token under the hard-cases grammar
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      0x1F
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"hex_number\", \"start\": 0, \"end\": 4"
    And stderr is empty
  Scenario: based number is one token under the hard-cases grammar
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      16#ff
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"based_number\", \"start\": 0, \"end\": 5"
    And stderr is empty
  Scenario: char literal is one token under the hard-cases grammar
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      $c
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"char_literal\", \"start\": 0, \"end\": 2"
    And stderr is empty
  Scenario: escaped char literal is one token under the hard-cases grammar
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      $\n
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"char_literal\", \"start\": 0, \"end\": 3"
    And stderr is empty
  Scenario: attribute is one token under the hard-cases grammar
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      @foo
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"attribute\", \"start\": 0, \"end\": 4"
    And stderr is empty
  Scenario: multi-character operators are one token under the hard-cases grammar
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      -> <<-
      """
    Then the exit code is 0
    And stdout contains "\"type\": \"operator\", \"start\": 0, \"end\": 2"
    And stdout contains "\"type\": \"operator\", \"start\": 3, \"end\": 6"
    And stderr is empty
  Scenario: digit separator override reaches the inherited number
    When I run "parse - -g tests/fixtures/grammars/hard_cases.toml --tokens" with stdin:
      """
      1_000.5
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 7, "line": 1, "col": 0 }, { "type": "newline", "start": 7, "end": 8, "line": 1, "col": 7 } ] }
      """
    And stderr is empty
  Scenario: an unclosed string with trailing escape runs to EOF
    When I run "parse tests/fixtures/unclosed_string_sample.txt -g tests/fixtures/grammars/hard_cases.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "string", "start": 0, "end": 3, "line": 1, "col": 0 } ] }
      """
    And stderr is empty
  Scenario: a multi-line docstring is one token
    When I run "parse tests/fixtures/triple_quote_multiline_sample.txt -g tests/features/gherkin.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "docstring", "start": 0, "end": 9, "line": 1, "col": 0 }, { "type": "newline", "start": 9, "end": 10, "line": 3, "col": 3 } ] }
      """
    And stderr is empty
  Scenario: a float is one number token under the Erlang grammar
    When I run "parse - -g examples/grammars/erlang.toml --tokens" with stdin:
      """
      1.5
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 3, "line": 1, "col": 0 }, { "type": "newline", "start": 3, "end": 4, "line": 1, "col": 3 } ] }
      """
    And stderr is empty

  Scenario: a form-ending dot stays a separate token after a number under the Erlang grammar
    When I run "parse - -g examples/grammars/erlang.toml --tokens" with stdin:
      """
      X = 1.
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "operator", "start": 2, "end": 3, "line": 1, "col": 2 }, { "type": "number", "start": 4, "end": 5, "line": 1, "col": 4 }, { "type": "symbol", "start": 5, "end": 6, "line": 1, "col": 5 }, { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 } ] }
      """
    And stderr is empty

  Scenario: a float with an exponent is one number token under the Erlang grammar
    When I run "parse - -g examples/grammars/erlang.toml --tokens" with stdin:
      """
      1.5e-2
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 6, "line": 1, "col": 0 }, { "type": "newline", "start": 6, "end": 7, "line": 1, "col": 6 } ] }
      """
    And stderr is empty

  Scenario: an uppercase exponent marker in the exponent set is one number token
    When I run "parse - -g examples/grammars/erlang.toml --tokens" with stdin:
      """
      1.0E3
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 5, "line": 1, "col": 0 }, { "type": "newline", "start": 5, "end": 6, "line": 1, "col": 5 } ] }
      """
    And stderr is empty
  Scenario: an exponent marker without digits stays a separate token
    When I run "parse - -g examples/grammars/erlang.toml --tokens" with stdin:
      """
      1e
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "number", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "identifier", "start": 1, "end": 2, "line": 1, "col": 1 }, { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2 } ] }
      """
    And stderr is empty

  Scenario: tokens of the bash grammar cover every kind
    When I run "parse - -g examples/grammars/bash.toml --tokens" with stdin:
      """
      x="a \"b" [ (y) - <<-E <<E 'q' $v k=v
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "word", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "eq", "start": 1, "end": 2, "line": 1, "col": 1 }, { "type": "dq", "start": 2, "end": 9, "line": 1, "col": 2 }, { "type": "lbracket", "start": 10, "end": 11, "line": 1, "col": 10 }, { "type": "lparen", "start": 12, "end": 13, "line": 1, "col": 12 }, { "type": "word", "start": 13, "end": 14, "line": 1, "col": 13 }, { "type": "rparen", "start": 14, "end": 15, "line": 1, "col": 14 }, { "type": "dash", "start": 16, "end": 17, "line": 1, "col": 16 }, { "type": "here_mark", "start": 18, "end": 21, "line": 1, "col": 18 }, { "type": "word", "start": 21, "end": 22, "line": 1, "col": 21 }, { "type": "here_mark", "start": 23, "end": 25, "line": 1, "col": 23 }, { "type": "word", "start": 25, "end": 26, "line": 1, "col": 25 }, { "type": "quote", "start": 27, "end": 28, "line": 1, "col": 27 }, { "type": "word", "start": 28, "end": 29, "line": 1, "col": 28 }, { "type": "quote", "start": 29, "end": 30, "line": 1, "col": 29 }, { "type": "dollar", "start": 31, "end": 32, "line": 1, "col": 31 }, { "type": "word", "start": 32, "end": 33, "line": 1, "col": 32 }, { "type": "word", "start": 34, "end": 35, "line": 1, "col": 34 }, { "type": "eq", "start": 35, "end": 36, "line": 1, "col": 35 }, { "type": "word", "start": 36, "end": 37, "line": 1, "col": 36 }, { "type": "newline", "start": 37, "end": 38, "line": 1, "col": 37 } ] }
      """
    And stderr is empty

  Scenario: tokens of the erlang grammar cover every kind
    When I run "parse - -g examples/grammars/erlang.toml --tokens" with stdin:
      """
      -module(s). "str" 'at' X=1.5e-2+f(2).
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "keyword", "start": 0, "end": 7, "line": 1, "col": 0 }, { "type": "delimiter", "start": 7, "end": 8, "line": 1, "col": 7 }, { "type": "identifier", "start": 8, "end": 9, "line": 1, "col": 8 }, { "type": "delimiter", "start": 9, "end": 10, "line": 1, "col": 9 }, { "type": "symbol", "start": 10, "end": 11, "line": 1, "col": 10 }, { "type": "string", "start": 12, "end": 17, "line": 1, "col": 12 }, { "type": "quoted_atom", "start": 18, "end": 22, "line": 1, "col": 18 }, { "type": "identifier", "start": 23, "end": 24, "line": 1, "col": 23 }, { "type": "operator", "start": 24, "end": 25, "line": 1, "col": 24 }, { "type": "number", "start": 25, "end": 31, "line": 1, "col": 25 }, { "type": "operator", "start": 31, "end": 32, "line": 1, "col": 31 }, { "type": "identifier", "start": 32, "end": 33, "line": 1, "col": 32 }, { "type": "delimiter", "start": 33, "end": 34, "line": 1, "col": 33 }, { "type": "number", "start": 34, "end": 35, "line": 1, "col": 34 }, { "type": "delimiter", "start": 35, "end": 36, "line": 1, "col": 35 }, { "type": "symbol", "start": 36, "end": 37, "line": 1, "col": 36 }, { "type": "newline", "start": 37, "end": 38, "line": 1, "col": 37 } ] }
      """
    And stderr is empty

  Scenario: tokens of the erlang_tokens grammar cover every kind
    When I run "parse - -g examples/grammars/erlang_tokens.toml --tokens" with stdin:
      """
      Foo atom 'q' 42 + (x).
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "variable", "start": 0, "end": 3, "line": 1, "col": 0 }, { "type": "atom", "start": 4, "end": 8, "line": 1, "col": 4 }, { "type": "quoted_atom", "start": 9, "end": 12, "line": 1, "col": 9 }, { "type": "integer", "start": 13, "end": 15, "line": 1, "col": 13 }, { "type": "op", "start": 16, "end": 17, "line": 1, "col": 16 }, { "type": "symbol", "start": 18, "end": 19, "line": 1, "col": 18 }, { "type": "atom", "start": 19, "end": 20, "line": 1, "col": 19 }, { "type": "symbol", "start": 20, "end": 21, "line": 1, "col": 20 }, { "type": "symbol", "start": 21, "end": 22, "line": 1, "col": 21 }, { "type": "newline", "start": 22, "end": 23, "line": 1, "col": 22 } ] }
      """
    And stderr is empty

  Scenario: tokens of the forth_tokens grammar pin definition edges
    When I run "parse - -g examples/grammars/forth_tokens.toml --tokens" with stdin:
      """
      : sq dup * ; ;; :foo
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "defn_start", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "word", "start": 2, "end": 4, "line": 1, "col": 2 }, { "type": "word", "start": 5, "end": 8, "line": 1, "col": 5 }, { "type": "word", "start": 9, "end": 10, "line": 1, "col": 9 }, { "type": "defn_end", "start": 11, "end": 12, "line": 1, "col": 11 }, { "type": "word", "start": 13, "end": 15, "line": 1, "col": 13 }, { "type": "word", "start": 16, "end": 20, "line": 1, "col": 16 }, { "type": "newline", "start": 20, "end": 21, "line": 1, "col": 20 } ] }
      """
    And stderr is empty

  Scenario: tokens of the html grammar cover every kind
    When I run "parse - -g examples/grammars/html.toml --tokens" with stdin:
      """
      </script> <a href="x"> </style> a/b !
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "close_script", "start": 0, "end": 8, "line": 1, "col": 0 }, { "type": "gt", "start": 8, "end": 9, "line": 1, "col": 8 }, { "type": "lt", "start": 10, "end": 11, "line": 1, "col": 10 }, { "type": "ident", "start": 11, "end": 12, "line": 1, "col": 11 }, { "type": "ident", "start": 13, "end": 17, "line": 1, "col": 13 }, { "type": "eq", "start": 17, "end": 18, "line": 1, "col": 17 }, { "type": "str", "start": 18, "end": 21, "line": 1, "col": 18 }, { "type": "gt", "start": 21, "end": 22, "line": 1, "col": 21 }, { "type": "close_style", "start": 23, "end": 30, "line": 1, "col": 23 }, { "type": "gt", "start": 30, "end": 31, "line": 1, "col": 30 }, { "type": "ident", "start": 32, "end": 33, "line": 1, "col": 32 }, { "type": "slash", "start": 33, "end": 34, "line": 1, "col": 33 }, { "type": "ident", "start": 34, "end": 35, "line": 1, "col": 34 }, { "type": "bang", "start": 36, "end": 37, "line": 1, "col": 36 }, { "type": "newline", "start": 37, "end": 38, "line": 1, "col": 37 } ] }
      """
    And stderr is empty

  Scenario: tokens of the markdown grammar cover every kind
    When I run "parse - -g examples/grammars/markdown.toml --tokens" with stdin:
      """
      ```zig # Title - item
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "fence_mark", "start": 0, "end": 3, "line": 1, "col": 0 }, { "type": "lang", "start": 3, "end": 6, "line": 1, "col": 3 }, { "type": "hash", "start": 7, "end": 8, "line": 1, "col": 7 }, { "type": "word", "start": 9, "end": 14, "line": 1, "col": 9 }, { "type": "dash", "start": 15, "end": 16, "line": 1, "col": 15 }, { "type": "lang", "start": 17, "end": 21, "line": 1, "col": 17 }, { "type": "newline", "start": 21, "end": 22, "line": 1, "col": 21 } ] }
      """
    And stderr is empty

  Scenario: tokens of the markdown_tasks grammar cover every kind
    When I run "parse - -g examples/grammars/markdown_tasks.toml --tokens" with stdin:
      """
      - [x] done
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "mark", "start": 0, "end": 1, "line": 1, "col": 0 }, { "type": "mark", "start": 2, "end": 3, "line": 1, "col": 2 }, { "type": "word", "start": 3, "end": 4, "line": 1, "col": 3 }, { "type": "mark", "start": 4, "end": 5, "line": 1, "col": 4 }, { "type": "word", "start": 6, "end": 10, "line": 1, "col": 6 }, { "type": "newline", "start": 10, "end": 11, "line": 1, "col": 10 } ] }
      """
    And stderr is empty

  Scenario: tokens of the prose grammar cover every kind
    When I run "parse - -g examples/grammars/prose.toml --tokens" with stdin:
      """
      "hi" `code 42 word.
      """
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "dq", "start": 0, "end": 4, "line": 1, "col": 0 }, { "type": "fence", "start": 5, "end": 10, "line": 1, "col": 5 }, { "type": "num", "start": 11, "end": 13, "line": 1, "col": 11 }, { "type": "word", "start": 14, "end": 18, "line": 1, "col": 14 }, { "type": "punct", "start": 18, "end": 19, "line": 1, "col": 18 }, { "type": "newline", "start": 19, "end": 20, "line": 1, "col": 19 } ] }
      """
    And stderr is empty

  Scenario: tokens of the gherkin grammar cover every kind
    When I run "parse tests/fixtures/tok_gherkin_sample.txt -g tests/features/gherkin.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "docstring", "start": 0, "end": 9, "line": 1, "col": 0 }, { "type": "dq", "start": 10, "end": 13, "line": 1, "col": 10 }, { "type": "keyword", "start": 14, "end": 19, "line": 1, "col": 14 }, { "type": "ident", "start": 20, "end": 21, "line": 1, "col": 20 }, { "type": "num", "start": 22, "end": 24, "line": 1, "col": 22 }, { "type": "punct", "start": 24, "end": 25, "line": 1, "col": 24 }, { "type": "newline", "start": 25, "end": 26, "line": 1, "col": 25 } ] }
      """
    And stderr is empty

  Scenario: tokens of the built-in profile cover every rule
    When I run "parse tests/fixtures/tok_builtin_sample.txt --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }, { "type": "identifier", "start": 3, "end": 6, "line": 1, "col": 3 }, { "type": "delimiter", "start": 6, "end": 7, "line": 1, "col": 6 }, { "type": "delimiter", "start": 7, "end": 8, "line": 1, "col": 7 }, { "type": "delimiter", "start": 9, "end": 10, "line": 1, "col": 9 }, { "type": "identifier", "start": 11, "end": 17, "line": 1, "col": 11 }, { "type": "string", "start": 18, "end": 24, "line": 1, "col": 18 }, { "type": "symbol", "start": 24, "end": 25, "line": 1, "col": 24 }, { "type": "delimiter", "start": 26, "end": 27, "line": 1, "col": 26 }, { "type": "operator", "start": 28, "end": 29, "line": 1, "col": 28 }, { "type": "symbol", "start": 30, "end": 31, "line": 1, "col": 30 }, { "type": "newline", "start": 31, "end": 32, "line": 1, "col": 31 }, { "type": "number", "start": 32, "end": 34, "line": 2, "col": 0 }, { "type": "number", "start": 35, "end": 38, "line": 2, "col": 3 }, { "type": "identifier", "start": 38, "end": 40, "line": 2, "col": 6 }, { "type": "number", "start": 41, "end": 42, "line": 2, "col": 9 }, { "type": "identifier", "start": 42, "end": 45, "line": 2, "col": 10 }, { "type": "newline", "start": 45, "end": 46, "line": 2, "col": 13 }, { "type": "newline", "start": 52, "end": 53, "line": 3, "col": 6 }, { "type": "comment", "start": 53, "end": 62, "line": 4, "col": 0 }, { "type": "newline", "start": 62, "end": 63, "line": 4, "col": 9 }, { "type": "string", "start": 63, "end": 73, "line": 5, "col": 0 } ] }
      """
    And stderr is empty

  Scenario: an apostrophe opens a string under a grammar without hash comments
    When I run "parse tests/fixtures/tok_hash_sample.txt -g tests/fixtures/grammars/tok_nohash.toml --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 2, "end": 5, "line": 1, "col": 2 }, { "type": "identifier", "start": 6, "end": 12, "line": 1, "col": 6 }, { "type": "string", "start": 12, "end": 33, "line": 1, "col": 12 } ] }
      """

  Scenario: tokens with an explicit grammar set
    When I run "parse tests/fixtures/union_sample.txt --grammar-dir tests/fixtures/grammars_dir --tokens --jsonl --node identifier"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 3, "end": 8, "line": 1, "col": 3 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 11, "end": 13, "line": 2, "col": 0 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 14, "end": 18, "line": 2, "col": 3 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 21, "end": 24, "line": 3, "col": 0 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 25, "end": 30, "line": 3, "col": 4 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "type": "identifier", "start": 3, "end": 8, "line": 1, "col": 3 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "type": "identifier", "start": 11, "end": 13, "line": 2, "col": 0 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "type": "identifier", "start": 14, "end": 18, "line": 2, "col": 3 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "type": "identifier", "start": 21, "end": 24, "line": 3, "col": 0 }
      { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "type": "identifier", "start": 25, "end": 30, "line": 3, "col": 4 }
      """

  Scenario: tokens with several default grammars
    Given the working directory "tests/fixtures/cwd/default_multi"
    When I run "parse a.erl --tokens --jsonl --node identifier"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "a.erl", "grammar": "erlang.toml", "language": "erlang", "type": "identifier", "start": 0, "end": 3, "line": 1, "col": 0 }
      { "file": "a.erl", "grammar": "erlang2.toml", "language": "erlang", "type": "identifier", "start": 0, "end": 3, "line": 1, "col": 0 }
      """

  Scenario: tokens in jsonl
    When I run "parse tests/fixtures/tok_sample.txt -g tests/fixtures/grammars/tok_vocab.toml --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 }
      { "type": "newline", "start": 8, "end": 9, "line": 1, "col": 8 }
      { "type": "keyword", "start": 9, "end": 12, "line": 2, "col": 0 }
      { "type": "ident", "start": 13, "end": 18, "line": 2, "col": 4 }
      { "type": "newline", "start": 18, "end": 19, "line": 2, "col": 9 }
      """

  Scenario: tokens without a grammar
    When I run "parse tests/fixtures/tok_raw_sample.txt --tokens"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }, { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2 } ] }
      """

  Scenario: tokens without a grammar in jsonl
    When I run "parse tests/fixtures/tok_raw_sample.txt --tokens --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }
      { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2 }
      """
  Scenario: tokens with an explicit grammar set wrapped
    When I run "parse tests/fixtures/union_sample.txt --grammar-dir tests/fixtures/grammars_dir --tokens --node newline"
    Then the exit code is 0
    And stdout is:
      """
      [ { "file": "tests/fixtures/union_sample.txt", "grammar": "erlang.toml", "language": "erlang", "tokens": [ { "type": "newline", "start": 10, "end": 11, "line": 1, "col": 10 }, { "type": "newline", "start": 20, "end": 21, "line": 2, "col": 9 }, { "type": "newline", "start": 30, "end": 31, "line": 3, "col": 9 } ] }, { "file": "tests/fixtures/union_sample.txt", "grammar": "python.toml", "language": "python", "tokens": [ { "type": "newline", "start": 10, "end": 11, "line": 1, "col": 10 }, { "type": "newline", "start": 20, "end": 21, "line": 2, "col": 9 }, { "type": "newline", "start": 30, "end": 31, "line": 3, "col": 9 } ] } ]
      """
  Scenario: tokens without a grammar filter by type name
    When I run "parse tests/fixtures/tok_sample.txt --tokens --node COMMENT"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0 } ] }
      """

  # Engine overlapping-starts (F1): a match that starts inside an aborted span is found.
  Scenario: overlapping start after mismatch emits the inner match (F1)
    When I run "parse - -g tests/fixtures/grammars/overlap_abc_bx.toml --jsonl" with stdin:
      """
      a b x
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "abc", "start": 0, "end": 3, "line": 1, "confidence": 0.67, "col": 0, "partial": true, "matched": 2, "total": 3 }
      { "type": "bx", "start": 2, "end": 5, "line": 1, "confidence": 1.00, "col": 2 }
      """
    And stderr is empty

  # Engine overlapping-starts (F2): a longer match starting inside a failed attempt wins.
  Scenario: overlapping longer match is found after a shorter prefix fails (F2)
    When I run "parse - -g tests/fixtures/grammars/overlap_long_short.toml --jsonl" with stdin:
      """
      a a a b c
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "long", "start": 0, "end": 3, "line": 1, "confidence": 0.50, "col": 0, "partial": true, "matched": 2, "total": 4 }
      { "type": "long", "start": 2, "end": 9, "line": 1, "confidence": 1.00, "col": 2 }
      """
    And stderr is empty

  # Engine overlapping-starts (F3): a position-rejected short pattern does not hide a longer one.
  Scenario: position-rejected terminal keeps a longer shared-prefix match alive (F3)
    Given a file "grammar.toml" with:
      """
      [keywords]
      structure = ["a", "b", "x"]
      [[patterns]]
      type = "short"
      sequence = ["a"]
      position = "start"
      [[patterns]]
      type = "long"
      sequence = ["a", "b"]
      """
    When I run "parse - -g grammar.toml --jsonl" with stdin:
      """
      x a b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "long", "start": 2, "end": 5, "line": 1, "confidence": 1.00, "col": 2 }
      """
    And stderr is empty

  # Engine overlapping-starts (F4): a not-constraint-rejected short pattern does not hide a longer one.
  Scenario: constraint-rejected terminal keeps a longer shared-prefix match alive (F4)
    Given a file "grammar.toml" with:
      """
      [keywords]
      structure = ["a", "b", "bad"]
      [[patterns]]
      type = "short"
      sequence = ["a"]
      [[patterns.constraints]]
      type = "not"
      depth = 1
      values = ["bad"]
      [[patterns]]
      type = "long"
      sequence = ["a", "b"]
      """
    When I run "parse - -g grammar.toml --jsonl" with stdin:
      """
      bad a b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "long", "start": 4, "end": 7, "line": 1, "confidence": 1.00, "col": 4 }
      """
    And stderr is empty

  # Engine overlapping-starts (F5): end of input rewinds to find an inner match.
  Scenario: end of input rewinds to emit an inner match (F5)
    When I run "parse - -g tests/fixtures/grammars/overlap_abc_b1.toml --jsonl" with stdin:
      """
      a b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "abc", "start": 0, "end": 3, "line": 1, "confidence": 0.67, "col": 0, "partial": true, "matched": 2, "total": 3 }
      { "type": "b1", "start": 2, "end": 3, "line": 1, "confidence": 1.00, "col": 2 }
      """
    And stderr is empty

  # Engine overlapping-starts (F6): repeated end-of-input rewinds find every inner match.
  Scenario: repeated overlapping starts after end of input emit every inner match (F6)
    When I run "parse - -g tests/fixtures/grammars/overlap_abc_b1.toml --jsonl" with stdin:
      """
      a b a b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "abc", "start": 0, "end": 3, "line": 1, "confidence": 0.67, "col": 0, "partial": true, "matched": 2, "total": 3 }
      { "type": "b1", "start": 2, "end": 3, "line": 1, "confidence": 1.00, "col": 2 }
      { "type": "abc", "start": 4, "end": 7, "line": 1, "confidence": 0.67, "col": 4, "partial": true, "matched": 2, "total": 3 }
      { "type": "b1", "start": 6, "end": 7, "line": 1, "confidence": 1.00, "col": 6 }
      """
    And stderr is empty

  # Engine overlapping-starts regression: no overlap keeps existing output.
  Scenario: no-overlap input emits the same match
    When I run "parse - -g tests/fixtures/grammars/overlap_long_short.toml --jsonl" with stdin:
      """
      a b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "short", "start": 0, "end": 3, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty

  # Engine overlapping-starts regression: a one-token abort keeps existing output.
  Scenario: one-token abort emits nothing as before
    When I run "parse - -g tests/fixtures/grammars/overlap_abc_bx.toml --jsonl" with stdin:
      """
      a x
      """
    Then the exit code is 0
    And stdout is empty
    And stderr is empty

  # Engine overlapping-starts regression: same-type union still defers to the longer match.
  Scenario: same-type union keeps the longer match
    When I run "parse - -g tests/fixtures/grammars/same_type_union_ab.toml --jsonl" with stdin:
      """
      a b
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "ab", "start": 0, "end": 3, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  # Inline files: a source and a grammar written in the scenario, passed by bare name.
  Scenario: inline source and grammar are passed by bare name
    Given a file "grammar.toml" with:
      """
      [language]
      name = "erlang"
      [[patterns]]
      type = "function"
      sequence = ["identifier", "("]
      """
    And a file "a.erl" with:
      """
      foo() -> 1.
      """
    When I run "parse a.erl -g grammar.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  Scenario: inline file in a subdirectory
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["identifier", "("]
      """
    And a file "src/deep/a.erl" with:
      """
      foo() -> 1.
      """
    When I run "parse src/deep/a.erl -g grammar.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0 }
      """
    And stderr is empty
  Scenario: path-check steps see inline files
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["$name:identifier", "("]
      """
    Then a file "grammar.toml"
    And the grammar "grammar.toml"
    When I run "parse - -g grammar.toml --names-only" with stdin:
      """
      foo()
      """
    Then the exit code is 0
    And stdout is:
      """
      foo
      """
    And stderr is empty
  Scenario: [ROOT] names a shipped grammar from a scenario with inline files
    Given a file "a.zig" with:
      """
      fn add(a: i32, b: i32) i32 { return a + b; }
      """
    When I run "parse a.zig -g [ROOT]/examples/grammars/zig.toml --node function --names-only"
    Then the exit code is 0
    And stdout is:
      """
      add
      """
    And stderr is empty
  Scenario: [ROOT] works in a scenario without inline files
    When I run "parse - -g [ROOT]/examples/grammars/zig.toml --node function --names-only" with stdin:
      """
      fn add(a: i32, b: i32) i32 { return a + b; }
      """
    Then the exit code is 0
    And stdout is:
      """
      add
      """
    And stderr is empty
  Scenario: a grammar with block delimiters marks the nested event with block_start
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]
      [blocks]
      open = "{"
      close = "}"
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
  Scenario: a capture named block_end is an ordinary capture
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$block_end:IDENTIFIER", "("]
      """
    When I run "parse - -g grammar.toml --jsonl" with stdin:
      """
      fn a(x)
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 5, "line": 1, "confidence": 0.56, "col": 0, "block_end": "a" }
      """
    And stderr is empty
  Scenario: a stated blocks indentation key has no effect on the output
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]
      [blocks]
      open = "{"
      close = "}"
      indentation = true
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
  Scenario: a stated weights block key has no effect on the output
    Given a file "grammar.toml" with:
      """
      [[patterns]]
      type = "function"
      sequence = ["fn", "$name:IDENTIFIER", "("]
      [blocks]
      open = "{"
      close = "}"
      [weights]
      block = 0.9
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

  # grammar-model-core: existing-syntax runs pinned before the structural-equality refactor.
  Scenario: existing-syntax Zig run is pinned (grammar-model-core)
    When I run "parse - -g examples/grammars/zig.toml --jsonl" with stdin:
      """
      /// doc
      pub fn f(a: u8) void {
          if (a) { g(a); }
      }
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "pub_function", "start": 8, "end": 17, "line": 2, "confidence": 1.00, "col": 0, "name": "f", "doc": "doc", "body_end": 53 }
      { "type": "call", "start": 44, "end": 46, "line": 3, "confidence": 1.00, "col": 13, "block_start": 42, "callee": "g" }
      """
    And stderr is empty

  Scenario: existing-syntax Erlang run is pinned (grammar-model-core)
    Given a file "erl_current.toml" with:
      """
      [language]
      name = "erlang"
      extensions = [".erl", ".hrl"]

      [keywords]
      control = ["case", "of", "end", "if", "when", "try", "catch", "after", "receive", "begin", "fun"]

      [comments]
      line = ["%"]

      [tokens]
      extends = "c_family"
      binary_open = "<<"
      binary_close = ">>"
      quoted_atom = { fragment = "sq_span" }
      string = { fragment = "dq_span" }

      [brackets]
      extends = "c_family"
      binary = { open = "<<", close = ">>" }

      [[patterns]]
      type = "function"
      sequence = ["$name:IDENTIFIER", "("]
      position = "start"
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      [[patterns.extent]]
      field = "clause_end"
      terminator = "."

      [[patterns]]
      type = "call"
      sequence = ["$callee:IDENTIFIER", ":", "$name:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"

      [blocks]
      open = "begin"
      close = "end"

      [[patterns]]
      type = "local_call"
      sequence = ["$callee:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      """
    And a file "sample.erl" with:
      """
      f(X) ->
          begin g(X), case X of 1 -> h(2) end, k(3) end,
          d(<<A, B>>, X),
          lists:map(F, [1, 2]).
      """
    When I run "parse sample.erl -g erl_current.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "function", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "name": "f", "args": 1, "clause_end": 104 }
      { "type": "local_call", "start": 18, "end": 20, "line": 2, "confidence": 1.00, "col": 10, "block_start": 12, "callee": "g", "args": 1 }
      { "type": "local_call", "start": 39, "end": 41, "line": 2, "confidence": 1.00, "col": 31, "block_start": 12, "callee": "h", "args": 1 }
      { "type": "local_call", "start": 49, "end": 51, "line": 2, "confidence": 1.00, "col": 41, "callee": "k", "args": 1 }
      { "type": "local_call", "start": 63, "end": 65, "line": 3, "confidence": 1.00, "col": 4, "callee": "d", "args": 2 }
      { "type": "call", "start": 83, "end": 93, "line": 4, "confidence": 1.00, "col": 4, "callee": "lists", "name": "map", "args": 2 }
      """
    And stderr is empty

  Scenario: existing-syntax Python run is pinned (grammar-model-core)
    Given a file "py_current.toml" with:
      """
      [language]
      name = "python"
      extensions = [".py"]

      [comments]
      line = ["#"]

      [keywords]
      definition = ["def", "class"]
      module = ["import", "from", "as"]
      builtin = ["print", "len"]

      [[patterns]]
      type = "function"
      sequence = ["def", "$name:IDENTIFIER", "("]
      [[patterns.count]]
      field = "args"
      open = "("
      close = ")"
      separator = ","
      nest = "all"
      [[patterns.extent]]
      field = "line_end"
      terminator = "\n"

      [[patterns]]
      type = "class"
      sequence = ["class", "$name:IDENTIFIER"]
      [[patterns.extent]]
      field = "line_end"
      terminator = "\n"

      [[patterns]]
      type = "import"
      sequence = ["import", "$module:IDENTIFIER"]
      [[patterns.extent]]
      field = "line_end"
      terminator = "\n"

      [[patterns]]
      type = "builtin_call"
      sequence = ["print", "("]
      [[patterns.extent]]
      field = "line_end"
      terminator = "\n"
      [[patterns.constraints]]
      type = "not"
      depth = 1
      values = ["."]

      [[patterns]]
      type = "builtin_call"
      sequence = ["len", "("]
      [[patterns.extent]]
      field = "line_end"
      terminator = "\n"
      [[patterns.constraints]]
      type = "not"
      depth = 1
      values = ["."]
      """
    And a file "sample.py" with:
      """
      import os

      class Box:
          def size(self, items, key=(1, 2)):
              # count the items
              n = len(items)

              print(n)
              return n

      def main():
          b = Box()
          print(b.size([1, 2], 3))
      """
    When I run "parse sample.py -g py_current.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "import", "start": 0, "end": 9, "line": 1, "confidence": 1.00, "col": 0, "module": "os", "line_end": 10 }
      { "type": "class", "start": 11, "end": 20, "line": 3, "confidence": 1.00, "col": 0, "name": "Box", "line_end": 22 }
      { "type": "function", "start": 26, "end": 35, "line": 4, "confidence": 1.00, "col": 4, "name": "size", "args": 3, "line_end": 61 }
      { "type": "builtin_call", "start": 99, "end": 103, "line": 6, "confidence": 1.00, "col": 12, "line_end": 110 }
      { "type": "builtin_call", "start": 119, "end": 125, "line": 8, "confidence": 1.00, "col": 8, "line_end": 128 }
      { "type": "function", "start": 146, "end": 155, "line": 11, "confidence": 1.00, "col": 0, "name": "main", "args": 0, "line_end": 158 }
      { "type": "builtin_call", "start": 176, "end": 182, "line": 13, "confidence": 1.00, "col": 4, "line_end": 201 }
      """
    And stderr is empty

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
    When I run "parse embed.md -g [ROOT]/examples/grammars/markdown.toml --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "heading", "start": 0, "end": 7, "line": 1, "confidence": 1.00, "col": 0, "title": "Notes", "line_end": 8 }
      { "type": "fence", "start": 27, "end": 36, "line": 5, "confidence": 1.00, "col": 0, "lang": "python", "fence_end": 95 }
      """
    And stderr is empty

  Scenario: --token-text adds text to tokens on stdin (jsonl)
    When I run "parse - --tokens --jsonl --token-text" with stdin:
      """
      hi
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "hi" }
      { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2, "text": "\n" }
      """
    And stderr is empty

  Scenario: --token-text adds the whole text of a multi-line comment token
    When I run "parse - --tokens --jsonl --node comment --token-text" with stdin:
      """
      x /* a
       b */ y
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 2, "end": 12, "line": 1, "col": 2, "text": "/* a\n b */" }
      """
    And stderr is empty

  Scenario: --token-text escapes quote and backslash in a string token
    Given a file "s.zig" with:
      """
      x = "a\"b\\c"
      """
    When I run "parse s.zig --tokens --jsonl --node string --token-text"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "string", "start": 4, "end": 13, "line": 1, "col": 4, "text": "\"a\\\"b\\\\c\"" }
      """
    And stderr is empty

  Scenario: --token-text works on a file (wrapped framing)
    Given a file "s.zig" with:
      """
      hi
      """
    When I run "parse s.zig --tokens --token-text"
    Then the exit code is 0
    And stdout is:
      """
      { "tokens": [ { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "hi" }, { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2, "text": "\n" } ] }
      """
    And stderr is empty

  Scenario: --token-text with --node filter keeps text only on kept tokens
    When I run "parse - --tokens --jsonl --node identifier --token-text" with stdin:
      """
      hi
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "hi" }
      """
    And stderr is empty

  Scenario: --token-text with an inline grammar
    Given a file "g.toml" with:
      """
      [[patterns]]
      type = "id"
      sequence = ["$name:identifier"]
      """
    Given a file "s.zig" with:
      """
      hi
      """
    When I run "parse s.zig -g g.toml --tokens --jsonl --token-text"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "hi" }
      { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2, "text": "\n" }
      """
    And stderr is empty

  Scenario: --token-text works with several grammars through --grammar-dir (jsonl)
    Given a file "s.zig" with:
      """
      hi
      """
    Given a file "g1.toml" with:
      """
      [language]
      name = "one"
      extensions = [".zig"]

      [[patterns]]
      type = "id"
      sequence = ["$name:identifier"]
      """
    Given a file "g2.toml" with:
      """
      [language]
      name = "two"
      extensions = [".zig"]

      [[patterns]]
      type = "id"
      sequence = ["$name:identifier"]
      """
    When I run "parse s.zig --grammar-dir . --tokens --jsonl --token-text"
    Then the exit code is 0
    And stdout is:
      """
      { "file": "s.zig", "grammar": "g1.toml", "language": "one", "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "hi" }
      { "file": "s.zig", "grammar": "g1.toml", "language": "one", "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2, "text": "\n" }
      { "file": "s.zig", "grammar": "g2.toml", "language": "two", "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0, "text": "hi" }
      { "file": "s.zig", "grammar": "g2.toml", "language": "two", "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2, "text": "\n" }
      """
    And stderr is empty

  Scenario: token text is absent without --token-text
    When I run "parse - --tokens --jsonl" with stdin:
      """
      hi
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 2, "line": 1, "col": 0 }
      { "type": "newline", "start": 2, "end": 3, "line": 1, "col": 2 }
      """
    And stderr is empty

  Scenario: a code-point class does not match a different character sharing a byte prefix
    Given a file "g.toml" with:
      """
      [language]
      name = "r11"

      [tokens]
      extends = "c_family"

      [tokens.fragments]
      ident_first = { one_of = "a-zA-Z_ℤ" }
      ident_rest  = { zero_or_more = "a-zA-Z0-9_ℤ" }

      [[patterns]]
      type = "symbol"
      sequence = ["$name:IDENTIFIER"]
      """
    Given a file "s.txt" with:
      """
      data ℕ
      """
    When I run "parse s.txt -g g.toml --tokens --token-text --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 4, "line": 1, "col": 0, "text": "data" }
      { "type": "newline", "start": 8, "end": 9, "line": 1, "col": 8, "text": "\n" }
      """
    And stderr is empty

  Scenario: non-ASCII characters count as their UTF-8 byte length in col
    When I run "parse - --tokens --token-text --jsonl" with stdin:
      """
      idb = λ x. x
      A → B
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "identifier", "start": 0, "end": 3, "line": 1, "col": 0, "text": "idb" }
      { "type": "operator", "start": 4, "end": 5, "line": 1, "col": 4, "text": "=" }
      { "type": "identifier", "start": 9, "end": 10, "line": 1, "col": 9, "text": "x" }
      { "type": "symbol", "start": 10, "end": 11, "line": 1, "col": 10, "text": "." }
      { "type": "identifier", "start": 12, "end": 13, "line": 1, "col": 12, "text": "x" }
      { "type": "newline", "start": 13, "end": 14, "line": 1, "col": 13, "text": "\n" }
      { "type": "identifier", "start": 14, "end": 15, "line": 2, "col": 0, "text": "A" }
      { "type": "identifier", "start": 20, "end": 21, "line": 2, "col": 6, "text": "B" }
      { "type": "newline", "start": 21, "end": 22, "line": 2, "col": 7, "text": "\n" }
      """
    And stderr is empty

  Scenario: --token-text passes a real U+FFFD source character through unchanged
    When I run "parse - --tokens --jsonl --node string --token-text" with stdin:
      """
      "�"
      """
    Then the exit code is 0
    And stdout is:
      """
      { "type": "string", "start": 0, "end": 5, "line": 1, "col": 0, "text": "\"�\"" }
      """
    And stderr is empty


  Scenario: --token-text escapes ill-formed UTF-8 bytes in a fixture comment token (permanent pin)
    When I run "parse tests/fixtures/utf8/ill_formed.txt --tokens --token-text --jsonl"
    Then the exit code is 0
    And stdout is:
      """
      { "type": "comment", "start": 0, "end": 8, "line": 1, "col": 0, "text": "# \ufffd \ufffd\ufffd\ufffd" }
      """
    And stderr is empty

  Scenario: resemblance scores the same letters the same in ASCII and in Greek
    Given a file "res.toml" with:
      """
      [tokens]
      extends = "c_family"
      pair = { match = [ { one_of = "a-zα-ω" }, { one_of = "a-zα-ω" } ] }
      wa = [ { one_of = "a-c" }, { zero_or_more = "a-c" } ]
      wg = [ { one_of = "α-γ" }, { zero_or_more = "α-γ" } ]
      [[patterns]]
      type = "p"
      sequence = ["$n:pair"]
      """
    And a file "r1.src" with:
      """
      ad
      """
    And a file "r2.src" with:
      """
      αδ
      """
    When I run "parse r1.src -g res.toml --resemble --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "p", "start": 0, "end": 2, "line": 1, "confidence": 1.00, "col": 0, "n": "ad", "alternatives": [ { "type": "wa", "confidence": 0.50, "source": "resemblance", "resembled_kind": "wa", "membership": 0.50 } ] } ] }
      """
    And stderr is empty
    When I run "parse r2.src -g res.toml --resemble --alternatives"
    Then the exit code is 0
    And stdout is:
      """
      { "events": [ { "type": "p", "start": 0, "end": 4, "line": 1, "confidence": 1.00, "col": 0, "n": "αδ", "alternatives": [ { "type": "wg", "confidence": 0.50, "source": "resemblance", "resembled_kind": "wg", "membership": 0.50 } ] } ] }
      """
    And stderr is empty

  Scenario: long pattern emits a partial when the partial rule admits it
    Given a file "g7.toml" with:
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
    When I run "parse in.txt -g g7.toml --format {type},{partial},{matched},{total}"
    Then the exit code is 0
    And stdout is:
      """
      seven,true,2,7
      """
    And stderr is empty
