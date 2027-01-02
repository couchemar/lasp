const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const TestTokenItem = helpers.TestTokenItem;
const Token = helpers.Token;
const buildStream = helpers.buildStream;
const compiler = helpers.compiler;
const parse = helpers.parse;
const parseGrammar = helpers.parseGrammar;
const presetTokens = helpers.presetTokens;
const tokenItem = helpers.tokenItem;
const tv = helpers.tv;

test "parse: single pattern match emits event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add(";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 7), result[0].end);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("name", result[0].captures[0].field_name);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
    try testing.expect(result[0].confidence > 0.3);
}

test "parse: identifier_literal matching pattern emits event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "test_literal",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "Config(";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 6, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("test_literal", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 7), result[0].end);
    try testing.expect(result[0].confidence > 0.3);
}

test "parse: no matching pattern emits nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "let x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: skip tokens between structural tokens" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    // "fn\n  add" — newline and indent between fn and add
    const source = "fn\n  add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .newline, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .indent, .start = 3, .end = 5, .line = 2, .col = 0 },
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 2, .col = 2 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("function", result[0].type_name);
}

// --- configurable-token-kinds engine tests ---

test "parse: custom-kind matcher matches by kind id and captures text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "call",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .id = 0 }, .capture = .{ .field_name = "callee", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            .{ .matcher = .{ .kind = .{ .id = 0 }, .capture = .{ .field_name = "arg", .position = 2 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = ")" } } },
        },
        .captures = &.{
            .{ .field_name = "callee", .position = 0 },
            .{ .field_name = "arg", .position = 2 },
        },
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "foo(bar)";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0, .kind_id = 0 },
        .{ .kind = .symbol, .start = 3, .end = 4, .line = 1, .col = 3, .kind_id = 1 },
        .{ .kind = .identifier, .start = 4, .end = 7, .line = 1, .col = 4, .kind_id = 0 },
        .{ .kind = .symbol, .start = 7, .end = 8, .line = 1, .col = 7, .kind_id = 1 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("call", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 8), result[0].end);
    try testing.expectEqual(@as(usize, 2), result[0].captures.len);
    try testing.expectEqualStrings("callee", result[0].captures[0].field_name);
    try testing.expectEqualStrings("foo", result[0].captures[0].value);
    try testing.expectEqualStrings("arg", result[0].captures[1].field_name);
    try testing.expectEqualStrings("bar", result[0].captures[1].value);
}

test "parse: end-to-end [tokens] grammar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["ident", "(", "$a:ident", ")"]
        \\
        \\[tokens]
        \\ident =  { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\punct = { choice = [{ text = "(" }, { text = ")" }] }
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = try tv.tokenize("foo(bar)", &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = "foo(bar)", .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("call", result[0].type_name);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("bar", result[0].captures[0].value);
}

test "parse: custom-kind matcher rejects other vocabulary kinds" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "word",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .id = 0 } } },
            .{ .matcher = .{ .kind = .{ .id = 1 } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "ab12";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0, .kind_id = 0 },
        .{ .kind = .number, .start = 2, .end = 4, .line = 1, .col = 2, .kind_id = 1 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("word", result[0].type_name);
}

test "parse: custom-kind matcher rejects same-kind-but-wrong-id" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "only_first",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .id = 0 } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "x";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 1 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: multiple pattern matches" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "foo( bar(";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 1, .col = 5 },
        .{ .kind = .delimiter, .start = 8, .end = 9, .line = 1, .col = 8 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("call", result[0].type_name);
    try testing.expectEqualStrings("call", result[1].type_name);
}

// --- Extended Parse Unit Tests ---

test "parse: position = start at col 0 emits event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
        .position = .start,
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(usize, 0), result[0].col);
}

test "parse: position = start at col > 0 discards event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
        .position = .start,
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "  fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 2, .end = 4, .line = 1, .col = 2 },
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 1, .col = 5 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: block delimiters set block_start on events" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    // "{ foo(" — open brace at byte 0, then call inside block
    const source = "{ foo(";
    const tokens = &[_]Token{
        .{ .kind = .delimiter, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 2, .end = 5, .line = 1, .col = 2 },
        .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, 0), result[0].block_start);
}

test "parse: no blocks section means block_start is null" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "foo(";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, null), result[0].block_start);
}

test "parse: unmatched close delimiter does not crash" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "} foo(";
    const tokens = &[_]Token{
        .{ .kind = .delimiter, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 2, .end = 5, .line = 1, .col = 2 },
        .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
    };

    // Should not crash even with unmatched close delimiter
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, null), result[0].block_start);
}

// --- End-to-end integration tests: Erlang grammar ---

test "e2e: Erlang grammar still detects real function definitions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Load the actual Erlang grammar
    const file = try std.Io.Dir.cwd().openFile(testing.io, "examples/grammars/erlang.toml", .{});
    defer file.close(testing.io);
    var fbuf: [4096]u8 = undefined;
    var file_reader = file.reader(testing.io, &fbuf);
    const grammar_source = try file_reader.interface.allocRemaining(alloc, .unlimited);
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);

    // Erlang source: a real function definition at column 0
    const source = "handle_call(Request, From, State) ->\n    {reply, ok, State}.";
    const tokens = try presetTokens(alloc, source, grammar.keyword_table, grammar.comments);
    const events = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);

    // "handle_call" SHOULD be detected as a function definition
    var found_function = false;
    for (events) |ev| {
        if (std.mem.eql(u8, ev.type_name, "function")) {
            for (ev.captures) |cap| {
                if (std.mem.eql(u8, cap.field_name, "name") and std.mem.eql(u8, cap.value, "handle_call")) {
                    found_function = true;
                }
            }
        }
    }
    try testing.expect(found_function);
}

// --- Composable Matcher Model (spec: composable-matcher-model) ---

// Feature: composable-matcher-model, Unit: typed captures and string wildcard
// **Validates: Requirements 3.5, 4.2, 4.3**
test "parse: typed captures record number and string text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        var seq: [1]grammar_model.SequenceElement = undefined;
        seq[0] = .{ .matcher = .{ .kind = .{ .one = .number }, .capture = .{ .field_name = "n", .position = 0 } } };
        const patterns = &[_]grammar_model.Pattern{.{
            .type_name = "num",
            .sequence = &seq,
            .captures = &.{.{ .field_name = "n", .position = 0 }},
        }};
        const automaton = try compiler.compile(patterns, alloc);
        const items = [_]TestTokenItem{tokenItem(.number, "42")};
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("42", result[0].captures[0].value);
    }
    {
        var seq: [1]grammar_model.SequenceElement = undefined;
        seq[0] = .{ .matcher = .{ .kind = .{ .one = .string }, .capture = .{ .field_name = "s", .position = 0 } } };
        const patterns = &[_]grammar_model.Pattern{.{
            .type_name = "msg",
            .sequence = &seq,
            .captures = &.{.{ .field_name = "s", .position = 0 }},
        }};
        const automaton = try compiler.compile(patterns, alloc);
        const items = [_]TestTokenItem{.{ .kind = .string, .text = "\"hi\"" }};
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("\"hi\"", result[0].captures[0].value);
    }
    {
        // string wildcard matches a string token; a number token does not.
        var seq: [1]grammar_model.SequenceElement = undefined;
        seq[0] = .{ .matcher = .{ .kind = .{ .one = .string } } };
        const patterns = &[_]grammar_model.Pattern{.{
            .type_name = "any_str",
            .sequence = &seq,
            .captures = &.{},
        }};
        const automaton = try compiler.compile(patterns, alloc);
        const items = [_]TestTokenItem{.{ .kind = .string, .text = "\"x\"" }};
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        const items2 = [_]TestTokenItem{tokenItem(.number, "7")};
        const stream2 = try buildStream(alloc, &items2);
        const result2 = try parse(.{ .automaton = automaton, .tokens = stream2.tokens, .source = stream2.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result2.len);
    }
}
