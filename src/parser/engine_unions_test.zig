const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const LPAREN_ITEM = helpers.LPAREN_ITEM;
const SEP_ITEM = helpers.SEP_ITEM;
const StructuralEvent = helpers.StructuralEvent;
const TestTokenItem = helpers.TestTokenItem;
const Token = helpers.Token;
const buildStream = helpers.buildStream;
const compiler = helpers.compiler;
const distinctStrings = helpers.distinctStrings;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;
const setKwCaptureOptParenSeq = helpers.setKwCaptureOptParenSeq;
const setKwCaptureParenSeq = helpers.setKwCaptureParenSeq;
const setKwCaptureSeq = helpers.setKwCaptureSeq;
const setSingleCaptureSeq = helpers.setSingleCaptureSeq;
const tokenItem = helpers.tokenItem;

// Feature: identical-sequence-pattern-shadowing, Property 1: Bug Condition - Identical-Sequence Patterns Shadowing
// **Validates: Requirements 1.1, 1.2, 1.3, 1.4, 2.1, 2.2, 2.3, 2.4, 2.5**
test "property: identical-sequence patterns coexist and route correctly" {
    const tuple_gen = comptime gen.tuple3(
        []const u8,
        []const u8,
        u16,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.intRange(u16, 1, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8, u16 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const fn_name = vals[0];
            const call_name = vals[1];
            const indent_val: usize = @intCast(vals[2]);

            // Two colliding patterns sharing identical sequence: IDENTIFIER "("
            // Pattern 0: function with position = "start"
            // Pattern 1: call without position
            const patterns = &[_]grammar_model.Pattern{
                .{
                    .type_name = "function",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 0 }},
                    .position = .start,
                },
                .{
                    .type_name = "call",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                    },
                    .captures = &.{.{ .field_name = "callee", .position = 0 }},
                },
            };

            const automaton = try compiler.compile(patterns, alloc);

            // Construct source: "fn_name(\n" + indent spaces + "call_name("
            const indent_spaces = try alloc.alloc(u8, indent_val);
            @memset(indent_spaces, ' ');
            const source = try std.fmt.allocPrint(alloc, "{s}(\n{s}{s}(", .{ fn_name, indent_spaces, call_name });

            const line1_len = fn_name.len + 2; // "fn_name(\n"
            const call_start = line1_len + indent_val;
            const tokens = &[_]Token{
                .{ .kind = .identifier, .start = 0, .end = fn_name.len, .line = 1, .col = 0 },
                .{ .kind = .delimiter, .start = fn_name.len, .end = fn_name.len + 1, .line = 1, .col = fn_name.len },
                .{ .kind = .newline, .start = fn_name.len + 1, .end = line1_len, .line = 1, .col = fn_name.len + 1 },
                .{ .kind = .identifier, .start = call_start, .end = call_start + call_name.len, .line = 2, .col = indent_val },
                .{ .kind = .delimiter, .start = call_start + call_name.len, .end = call_start + call_name.len + 1, .line = 2, .col = indent_val + call_name.len },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            // Expected behavior (Property 1):
            // Both patterns coexist and route correctly:
            // 1. Column-0 foo( routes to "function"
            // 2. Indented bar( routes to "call"
            var fn_count: usize = 0;
            var call_count: usize = 0;
            for (result) |ev| {
                if (std.mem.eql(u8, ev.type_name, "function")) {
                    fn_count += 1;
                    try testing.expect(ev.captures.len > 0);
                    try testing.expectEqualStrings("name", ev.captures[0].field_name);
                    try testing.expectEqualStrings(fn_name, ev.captures[0].value);
                } else if (std.mem.eql(u8, ev.type_name, "call")) {
                    call_count += 1;
                    try testing.expect(ev.captures.len > 0);
                    try testing.expectEqualStrings("callee", ev.captures[0].field_name);
                    try testing.expectEqualStrings(call_name, ev.captures[0].value);
                }
            }

            try testing.expectEqual(@as(usize, 1), fn_count);
            try testing.expectEqual(@as(usize, 1), call_count);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: identical-sequence-pattern-shadowing, Property 2: Preservation - Non-colliding grammars event stream is preserved
// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5**
test "preservation: non-colliding grammars event stream is preserved" {
    const ident_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, ident_gen, struct {
        fn prop(name: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Two non-colliding patterns with distinct terminal sequences:
            // "fn" <name> "(" => function
            // "struct" <name> "{" => struct_def
            const patterns = &[_]grammar_model.Pattern{
                .{
                    .type_name = "function",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                },
                .{
                    .type_name = "struct_def",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "struct" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                },
            };

            const automaton = try compiler.compile(patterns, alloc);

            const source = try std.fmt.allocPrint(alloc, "fn {s}(\nstruct {s}{{", .{ name, name });
            const fn_len = 3 + name.len + 1; // "fn name("
            const tokens = &[_]Token{
                .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
                .{ .kind = .identifier, .start = 3, .end = 3 + name.len, .line = 1, .col = 3 },
                .{ .kind = .delimiter, .start = 3 + name.len, .end = fn_len, .line = 1, .col = 3 + name.len },
                .{ .kind = .newline, .start = fn_len, .end = fn_len + 1, .line = 1, .col = fn_len },
                .{ .kind = .keyword, .start = fn_len + 1, .end = fn_len + 7, .line = 2, .col = 0 },
                .{ .kind = .identifier, .start = fn_len + 8, .end = fn_len + 8 + name.len, .line = 2, .col = 7 },
                .{ .kind = .delimiter, .start = fn_len + 8 + name.len, .end = fn_len + 9 + name.len, .line = 2, .col = 7 + name.len },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings("function", result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("name", result[0].captures[0].field_name);
            try testing.expectEqualStrings(name, result[0].captures[0].value);
            try testing.expectEqual(@as(usize, 1), result[0].line);
            try testing.expectEqual(@as(usize, 0), result[0].col);
            try testing.expect(result[0].confidence >= 0.99);

            try testing.expectEqualStrings("struct_def", result[1].type_name);
            try testing.expectEqual(@as(usize, 1), result[1].captures.len);
            try testing.expectEqualStrings("name", result[1].captures[0].field_name);
            try testing.expectEqualStrings(name, result[1].captures[0].value);
            try testing.expectEqual(@as(usize, 2), result[1].line);
            try testing.expectEqual(@as(usize, 0), result[1].col);
            try testing.expect(result[1].confidence >= 0.99);
        }
    }.prop, .{ .num_runs = 100 });
}

test "preservation: single function pattern grammar event stream" {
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
        .position = .start,
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn compute(";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 10, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 10, .end = 11, .line = 1, .col = 10 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("name", result[0].captures[0].field_name);
    try testing.expectEqualStrings("compute", result[0].captures[0].value);
    try testing.expectEqual(@as(usize, 1), result[0].line);
    try testing.expectEqual(@as(usize, 0), result[0].col);
    try testing.expect(result[0].confidence >= 0.99);
}

test "parse: function vs call colliding grammar emits function for col 0 and call for indented" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "function",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "name", .position = 0 }},
            .position = .start,
        },
        .{
            .type_name = "call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "callee", .position = 0 }},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);

    const source =
        \\foo()
        \\  bar()
        \\baz()
        \\    qux()
    ;
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .newline, .start = 5, .end = 6, .line = 1, .col = 5 },

        .{ .kind = .identifier, .start = 8, .end = 11, .line = 2, .col = 2 },
        .{ .kind = .delimiter, .start = 11, .end = 12, .line = 2, .col = 5 },
        .{ .kind = .delimiter, .start = 12, .end = 13, .line = 2, .col = 6 },
        .{ .kind = .newline, .start = 13, .end = 14, .line = 2, .col = 7 },

        .{ .kind = .identifier, .start = 14, .end = 17, .line = 3, .col = 0 },
        .{ .kind = .delimiter, .start = 17, .end = 18, .line = 3, .col = 3 },
        .{ .kind = .delimiter, .start = 18, .end = 19, .line = 3, .col = 4 },
        .{ .kind = .newline, .start = 19, .end = 20, .line = 3, .col = 5 },

        .{ .kind = .identifier, .start = 24, .end = 27, .line = 4, .col = 4 },
        .{ .kind = .delimiter, .start = 27, .end = 28, .line = 4, .col = 7 },
        .{ .kind = .delimiter, .start = 28, .end = 29, .line = 4, .col = 8 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 4), result.len);

    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqualStrings("foo", result[0].captures[0].value);
    try testing.expectEqual(@as(usize, 0), result[0].col);

    try testing.expectEqualStrings("call", result[1].type_name);
    try testing.expectEqualStrings("bar", result[1].captures[0].value);
    try testing.expectEqual(@as(usize, 2), result[1].col);

    try testing.expectEqualStrings("function", result[2].type_name);
    try testing.expectEqualStrings("baz", result[2].captures[0].value);
    try testing.expectEqual(@as(usize, 0), result[2].col);

    try testing.expectEqualStrings("call", result[3].type_name);
    try testing.expectEqualStrings("qux", result[3].captures[0].value);
    try testing.expectEqual(@as(usize, 4), result[3].col);
}

test "parse: --node function on colliding grammar filters to only function heads" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "function",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "name", .position = 0 }},
            .position = .start,
        },
        .{
            .type_name = "call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "callee", .position = 0 }},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);

    const source =
        \\ann()
        \\  call_site()
        \\compute()
    ;
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .newline, .start = 5, .end = 6, .line = 1, .col = 5 },

        .{ .kind = .identifier, .start = 8, .end = 17, .line = 2, .col = 2 },
        .{ .kind = .delimiter, .start = 17, .end = 18, .line = 2, .col = 11 },
        .{ .kind = .delimiter, .start = 18, .end = 19, .line = 2, .col = 12 },
        .{ .kind = .newline, .start = 19, .end = 20, .line = 2, .col = 13 },

        .{ .kind = .identifier, .start = 20, .end = 27, .line = 3, .col = 0 },
        .{ .kind = .delimiter, .start = 27, .end = 28, .line = 3, .col = 7 },
        .{ .kind = .delimiter, .start = 28, .end = 29, .line = 3, .col = 8 },
    };

    const all_events = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 3), all_events.len);

    // Filter by node type "function"
    var fn_events: std.ArrayList(StructuralEvent) = .empty;
    for (all_events) |ev| {
        if (std.mem.eql(u8, ev.type_name, "function")) {
            try fn_events.append(alloc, ev);
        }
    }

    try testing.expectEqual(@as(usize, 2), fn_events.items.len);
    try testing.expectEqualStrings("ann", fn_events.items[0].captures[0].value);
    try testing.expectEqualStrings("compute", fn_events.items[1].captures[0].value);
}

// Feature: same-type-pattern-union, Property 1: Union membership emits the shared type
// **Validates: Requirements 1.1, 1.2**
test "property: union membership emits the shared type" {
    const P1Input = struct {
        shared_type: []const u8,
        kw_a: []const u8,
        kw_b: []const u8,
        kw_c: []const u8,
    };
    const p1_gen = gen.structure(P1Input, .{
        .shared_type = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_c = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p1_gen, struct {
        fn prop(inp: P1Input) !void {
            const shared_type = inp.shared_type;
            const kw_a = inp.kw_a;
            const kw_b = inp.kw_b;
            const kw_c = inp.kw_c;
            if (!distinctStrings(kw_a, kw_b) or
                !distinctStrings(kw_a, kw_c) or
                !distinctStrings(kw_b, kw_c)) return;

            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [2]grammar_model.SequenceElement = undefined;
            var seq_c: [2]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, kw_a, "a");
            setKwCaptureSeq(&seq_b, kw_b, "b");
            setKwCaptureSeq(&seq_c, kw_c, "c");

            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = shared_type, .sequence = &seq_a, .captures = &.{.{ .field_name = "a", .position = 1 }} },
                .{ .type_name = shared_type, .sequence = &seq_b, .captures = &.{.{ .field_name = "b", .position = 1 }} },
                .{ .type_name = shared_type, .sequence = &seq_c, .captures = &.{.{ .field_name = "c", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, kw_a));
            try items.append(alloc, tokenItem(.identifier, "va"));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, kw_b));
            try items.append(alloc, tokenItem(.identifier, "vb"));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, kw_c));
            try items.append(alloc, tokenItem(.identifier, "vc"));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 3), result.len);

            const Expected = struct { field: []const u8, value: []const u8 };
            const expected = [_]Expected{
                .{ .field = "a", .value = "va" },
                .{ .field = "b", .value = "vb" },
                .{ .field = "c", .value = "vc" },
            };
            for (result, expected) |ev, exp| {
                try testing.expectEqualStrings(shared_type, ev.type_name);
                try testing.expectEqual(@as(usize, 1), ev.captures.len);
                try testing.expectEqualStrings(exp.field, ev.captures[0].field_name);
                try testing.expectEqualStrings(exp.value, ev.captures[0].value);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 2: Disjoint same-type alternatives each emit,
// carrying the matched alternative's captures
// **Validates: Requirements 2.1, 2.2**
test "property: disjoint same-type alternatives emit, carrying the matched alternative's captures" {
    const P2Input = struct {
        shared_type: []const u8,
        kw_a: []const u8,
        kw_b: []const u8,
        cap_a: []const u8,
        cap_b: []const u8,
    };
    const p2_gen = gen.structure(P2Input, .{
        .shared_type = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p2_gen, struct {
        fn prop(inp: P2Input) !void {
            if (!distinctStrings(inp.kw_a, inp.kw_b)) return;

            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [2]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw_a, "a");
            setKwCaptureSeq(&seq_b, inp.kw_b, "b");

            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = inp.shared_type, .sequence = &seq_a, .captures = &.{.{ .field_name = "a", .position = 1 }} },
                .{ .type_name = inp.shared_type, .sequence = &seq_b, .captures = &.{.{ .field_name = "b", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw_a));
            try items.append(alloc, tokenItem(.identifier, inp.cap_a));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, inp.kw_b));
            try items.append(alloc, tokenItem(.identifier, inp.cap_b));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);

            try testing.expectEqualStrings(inp.shared_type, result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("a", result[0].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_a, result[0].captures[0].value);

            try testing.expectEqualStrings(inp.shared_type, result[1].type_name);
            try testing.expectEqual(@as(usize, 1), result[1].captures.len);
            try testing.expectEqualStrings("b", result[1].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_b, result[1].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 3: Prefix longest-wins
// **Validates: Requirements 3.4, 4.1, 4.2, 4.3**
test "property: prefix longest-wins" {
    const P3Input = struct {
        kw: []const u8,
        value: []const u8,
        same_type: bool,
    };
    const p3_gen = gen.structure(P3Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .same_type = gen.boolean(),
    });

    try minish.check(testing.allocator, p3_gen, struct {
        fn prop(inp: P3Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const type_short = if (inp.same_type) "union" else "short";
            const type_long = if (inp.same_type) "union" else "long";

            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [3]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            setKwCaptureParenSeq(&seq_b, inp.kw, "name");

            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = type_short, .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = type_long, .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            try items.append(alloc, LPAREN_ITEM);
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Longer form B matches: exactly one primary spanning B (through "("), never a
            // separate shorter primary ending at A's span.
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings(type_long, result[0].type_name);
            try testing.expectEqual(@as(usize, 0), result[0].start);
            try testing.expectEqual(stream.tokens[2].end, result[0].end);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("name", result[0].captures[0].field_name);
            try testing.expectEqualStrings(inp.value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 4: Prefix short-only emits the shorter
// **Validates: Requirements 4.4**
test "property: prefix short-only emits the shorter" {
    const P4Input = struct {
        kw: []const u8,
        value: []const u8,
        same_type: bool,
    };
    const p4_gen = gen.structure(P4Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .same_type = gen.boolean(),
    });

    try minish.check(testing.allocator, p4_gen, struct {
        fn prop(inp: P4Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const type_short = if (inp.same_type) "union" else "short";
            const type_long = if (inp.same_type) "union" else "long";

            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [3]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            setKwCaptureParenSeq(&seq_b, inp.kw, "name");

            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = type_short, .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = type_long, .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            try items.append(alloc, SEP_ITEM);
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Only the shorter form matches: exactly one primary covering A's span.
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings(type_short, result[0].type_name);
            try testing.expectEqual(@as(usize, 0), result[0].start);
            try testing.expectEqual(stream.tokens[1].end, result[0].end);
            try testing.expectEqualStrings(inp.value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 5: Non-overlapping matches are independent
// **Validates: Requirements 5.1, 5.2**
test "property: non-overlapping matches are independent" {
    const P5Input = struct {
        count: u8,
        kw: []const u8,
    };
    const p5_gen = gen.structure(P5Input, .{
        .count = gen.intRange(u8, 1, 5),
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p5_gen, struct {
        fn prop(inp: P5Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [2]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq, inp.kw, "name");
            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "unit",
                .sequence = &seq,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            for (0..inp.count) |_| {
                try items.append(alloc, tokenItem(.keyword, inp.kw));
                try items.append(alloc, tokenItem(.identifier, "x"));
                try items.append(alloc, SEP_ITEM);
            }
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, inp.count), result.len);
            for (result, 0..) |ev, i| {
                try testing.expectEqual(stream.tokens[3 * i].start, ev.start);
                try testing.expectEqualStrings("unit", ev.type_name);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 6: Optional-tail and union forms yield equivalent primaries
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: optional-tail and union forms yield equivalent primaries" {
    const P6Input = struct {
        kw: []const u8,
        value: []const u8,
    };
    const p6_gen = gen.structure(P6Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p6_gen, struct {
        fn prop(inp: P6Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Optional-tail grammar: [kw, capture, "("?]
            var seq_opt: [3]grammar_model.SequenceElement = undefined;
            setKwCaptureOptParenSeq(&seq_opt, inp.kw, "name");
            const opt_patterns = &[_]grammar_model.Pattern{.{
                .type_name = "decl",
                .sequence = &seq_opt,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const opt_automaton = try compiler.compile(opt_patterns, alloc);

            // Union grammar: [kw, capture] and [kw, capture, "("] sharing one type
            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [3]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            setKwCaptureParenSeq(&seq_b, inp.kw, "name");
            const union_patterns = &[_]grammar_model.Pattern{
                .{ .type_name = "decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const union_automaton = try compiler.compile(union_patterns, alloc);

            // Short shape: [kw, value, SEP]; long shape: [kw, value, "("]
            const shapes = [_]struct { items: [3]TestTokenItem, label: []const u8 }{
                .{ .items = .{ tokenItem(.keyword, inp.kw), tokenItem(.identifier, inp.value), SEP_ITEM }, .label = "short" },
                .{ .items = .{ tokenItem(.keyword, inp.kw), tokenItem(.identifier, inp.value), LPAREN_ITEM }, .label = "long" },
            };

            for (shapes) |shape| {
                const stream = try buildStream(alloc, shape.items[0..]);
                const union_result = try parse(.{ .automaton = union_automaton, .tokens = stream.tokens, .source = stream.source, .patterns = union_patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
                const opt_result = try parse(.{ .automaton = opt_automaton, .tokens = stream.tokens, .source = stream.source, .patterns = opt_patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

                try testing.expectEqual(@as(usize, 1), union_result.len);
                try testing.expectEqual(@as(usize, 1), opt_result.len);
                try testing.expectEqualStrings("decl", union_result[0].type_name);
                try testing.expectEqualStrings("decl", opt_result[0].type_name);
                try testing.expectEqual(union_result[0].start, opt_result[0].start);
                try testing.expectEqual(union_result[0].end, opt_result[0].end);
                try testing.expectEqual(union_result[0].captures.len, opt_result[0].captures.len);
                try testing.expectEqualStrings(union_result[0].captures[0].field_name, opt_result[0].captures[0].field_name);
                try testing.expectEqualStrings(union_result[0].captures[0].value, opt_result[0].captures[0].value);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 7: Different-type overlap collapses to one tiebreak-selected primary
// **Validates: Requirements 3.1, 3.2, 3.3, 3.5, 4.5**
test "property: different-type overlap collapses to one tiebreak-selected primary" {
    const P7Input = struct {
        kw: []const u8,
        value: []const u8,
        same_type: bool,
        relax: u8, // 0 = none, 1 = relax the shared first keyword, 2 = relax B's trailing keyword
    };
    const p7_gen = gen.structure(P7Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .same_type = gen.boolean(),
        .relax = gen.intRange(u8, 0, 2),
    });

    try minish.check(testing.allocator, p7_gen, struct {
        fn prop(inp: P7Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const type_short = if (inp.same_type) "overlap" else "short";
            const type_long = if (inp.same_type) "overlap" else "long";

            // A = [kw, capture]; B = [kw, capture, keyword_literal "?"] (A is a strict prefix).
            // B's trailing keyword can be relaxed by tokenizing it as an identifier.
            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [3]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            seq_b[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = inp.kw } } };
            seq_b[1] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } };
            seq_b[2] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "?" } } };

            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = type_short, .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = type_long, .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            if (inp.relax == 1) {
                try items.append(alloc, tokenItem(.identifier, inp.kw));
            } else {
                try items.append(alloc, tokenItem(.keyword, inp.kw));
            }
            try items.append(alloc, tokenItem(.identifier, inp.value));
            if (inp.relax == 2) {
                try items.append(alloc, tokenItem(.identifier, "?"));
            } else {
                try items.append(alloc, tokenItem(.keyword, "?"));
            }
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);

            // Expected winner by Tiebreak_Order (confidence → length → grammar order):
            // - no relaxation: both full, equal confidence → longest (B)
            // - shared first keyword relaxed: A below 1.0 → B (higher confidence)
            // - B's trailing keyword relaxed: B below 1.0 → A (higher confidence, despite shorter)
            const expected_type = switch (inp.relax) {
                2 => type_short,
                else => type_long,
            };
            try testing.expectEqualStrings(expected_type, result[0].type_name);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 8: Backward compatibility for non-overlapping,
// non-prefix grammars (Requirement 9.1, 9.2, 1.4). The single-pass O(N) step count is not
// observable through the public parse() API; the loop structurally visits each token once
// (no backtracking) as reviewed in the implementation.
test "property: backward compatibility for non-overlapping, non-prefix grammars" {
    const P8Input = struct {
        kw_a: []const u8,
        kw_b: []const u8,
        cap_a: []const u8,
        cap_b: []const u8,
    };
    const p8_gen = gen.structure(P8Input, .{
        .kw_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p8_gen, struct {
        fn prop(inp: P8Input) !void {
            if (!distinctStrings(inp.kw_a, inp.kw_b)) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Distinct types per pattern: identical to pre-feature behavior.
            var seq_a: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [2]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw_a, "name");
            setKwCaptureSeq(&seq_b, inp.kw_b, "other");
            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = "type_a", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = "type_b", .sequence = &seq_b, .captures = &.{.{ .field_name = "other", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw_a));
            try items.append(alloc, tokenItem(.identifier, inp.cap_a));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, inp.kw_b));
            try items.append(alloc, tokenItem(.identifier, inp.cap_b));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings("type_a", result[0].type_name);
            try testing.expectEqualStrings("name", result[0].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_a, result[0].captures[0].value);
            try testing.expectEqual(stream.tokens[0].start, result[0].start);
            try testing.expectEqual(stream.tokens[1].end, result[0].end);
            try testing.expectEqualStrings("type_b", result[1].type_name);
            try testing.expectEqualStrings("other", result[1].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_b, result[1].captures[0].value);
            try testing.expectEqual(stream.tokens[3].start, result[1].start);
            try testing.expectEqual(stream.tokens[4].end, result[1].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Requirement 1.4: a one-pattern type behaves identically to the pre-feature engine.
test "property: single-pattern grammar emits identically to pre-feature" {
    const P8BInput = struct {
        kw: []const u8,
        value: []const u8,
    };
    const p8b_gen = gen.structure(P8BInput, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });
    try minish.check(testing.allocator, p8b_gen, struct {
        fn prop(inp: P8BInput) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [2]grammar_model.SequenceElement = undefined;
            setKwCaptureSeq(&seq, inp.kw, "name");
            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "single",
                .sequence = &seq,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);
            for (result) |ev| {
                try testing.expectEqualStrings("single", ev.type_name);
                try testing.expectEqualStrings("name", ev.captures[0].field_name);
                try testing.expectEqualStrings(inp.value, ev.captures[0].value);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 9: Identical-sequence union coexists via the shadowing fix
// **Validates: Requirements 8.1, 8.2, 8.3**
test "property: identical-sequence union coexists via the shadowing fix" {
    const v_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, v_gen, struct {
        fn prop(value: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [1]grammar_model.SequenceElement = undefined;
            var seq_b: [1]grammar_model.SequenceElement = undefined;
            setSingleCaptureSeq(&seq_a, "a");
            setSingleCaptureSeq(&seq_b, "b");

            const patterns = &[_]grammar_model.Pattern{
                .{ .type_name = "same", .sequence = &seq_a, .captures = &.{.{ .field_name = "a", .position = 0 }} },
                .{ .type_name = "same", .sequence = &seq_b, .captures = &.{.{ .field_name = "b", .position = 0 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);
            const term = automaton.core.states[1];
            try testing.expectEqual(@as(usize, 2), term.terminals.len);
            try testing.expectEqual(@as(usize, 0), term.terminals[0]);
            try testing.expectEqual(@as(usize, 1), term.terminals[1]);
            try testing.expectEqualStrings("same", patterns[term.terminals[0]].type_name);
            try testing.expectEqualStrings("same", patterns[term.terminals[1]].type_name);

            const items = [_]TestTokenItem{tokenItem(.identifier, value)};
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // One event of the shared type; tiebreak picks grammar order (index 0 → field "a").
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings("same", result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("a", result[0].captures[0].field_name);
            try testing.expectEqualStrings(value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Same-Type Pattern Union: unit tests (concrete examples and edge cases) ---

test "parse: prefix pair emits the long form once on long input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]grammar_model.SequenceElement = undefined;
    var seq_b: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "add"), LPAREN_ITEM };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(stream.tokens[2].end, result[0].end);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "parse: prefix pair emits the short form on short input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]grammar_model.SequenceElement = undefined;
    var seq_b: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "add"), SEP_ITEM };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(stream.tokens[1].end, result[0].end);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "parse: same-type union with disjoint first tokens emits the shared type for each form" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]grammar_model.SequenceElement = undefined;
    var seq_b: [2]grammar_model.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "def", "name");
    setKwCaptureSeq(&seq_b, "class", "name");
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "thing", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "thing", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "def"), tokenItem(.identifier, "x"), SEP_ITEM, tokenItem(.keyword, "class"), tokenItem(.identifier, "y") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("thing", result[0].type_name);
    try testing.expectEqualStrings("x", result[0].captures[0].value);
    try testing.expectEqualStrings("thing", result[1].type_name);
    try testing.expectEqualStrings("y", result[1].captures[0].value);
}

test "parse: constraint-rejected terminal candidate does not produce a premature shorter primary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // A = [kw, capture] with a depth-0 constraint rejecting the captured value "bad".
    // B = [kw, capture, "("] — the longer same-start alternative.
    var seq_a: [2]grammar_model.SequenceElement = undefined;
    var seq_b: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "decl",
            .sequence = &seq_a,
            .captures = &.{.{ .field_name = "name", .position = 1 }},
            .constraints = &.{.{
                .type = .not,
                .depth = 0,
                .field = "name",
                .values = &.{"bad"},
            }},
        },
        .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    // Input "fn bad (" — A's constraint rejects the captured "bad" at A's terminal, but the
    // state still has an outgoing transition to B's "("; the attempt continues and B emits.
    // The rejected shorter A never becomes the primary.
    const items = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "bad"), LPAREN_ITEM };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqualStrings("bad", result[0].captures[0].value);

    // Input "fn good (" — B matches fully and wins as the longer alternative.
    const items2 = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "good"), LPAREN_ITEM };
    const stream2 = try buildStream(alloc, &items2);
    const result2 = try parse(.{ .automaton = automaton, .tokens = stream2.tokens, .source = stream2.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result2.len);
    try testing.expectEqualStrings("decl", result2[0].type_name);
    try testing.expectEqualStrings("good", result2[0].captures[0].value);
}

test "parse: arbitrary non-language type strings are treated opaquely" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]grammar_model.SequenceElement = undefined;
    var seq_b: [2]grammar_model.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "alpha", "name");
    setKwCaptureSeq(&seq_b, "beta", "name");
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "xyzzy", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "42type", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "alpha"), tokenItem(.identifier, "a"), SEP_ITEM, tokenItem(.keyword, "beta"), tokenItem(.identifier, "b") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("xyzzy", result[0].type_name);
    try testing.expectEqualStrings("42type", result[1].type_name);
}
