const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const ScanStats = helpers.ScanStats;
const TestTokenItem = helpers.TestTokenItem;
const Token = helpers.Token;
const buildStream = helpers.buildStream;
const capturePattern = helpers.capturePattern;
const compiler = helpers.compiler;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;
const scanEnv = helpers.scanEnv;
const scan_index = helpers.scan_index;
const spanScan = helpers.spanScan;
const tokenItem = helpers.tokenItem;

// Feature: multi-token-captures, Unit: engine edge cases
// **Validates: Requirements 2.2, 2.3, 2.4, 2.6, 4.4, 9.1, 9.2, 9.3**
test "parse: parameterized capture spans dotted path and trailing sigil" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]grammar_model.SequenceElement = undefined;
    const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = ".", .suffix_set = "!?" };
    var caps: [1]grammar_model.Capture = undefined;
    const patterns = &[_]grammar_model.Pattern{capturePattern(&seq, &caps, cap)};
    const automaton = try compiler.compile(patterns, alloc);

    {
        const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "C") };
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("A.B.C", result[0].captures[0].value);
        try testing.expectEqual(stream.tokens[4].end, result[0].end);
    }
    {
        const items = [_]TestTokenItem{ tokenItem(.identifier, "foo"), tokenItem(.operator, "!") };
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("foo!", result[0].captures[0].value);
    }
}

test "parse: parameterized capture stops at non-continuation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]grammar_model.SequenceElement = undefined;
    const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = "." };
    var caps: [1]grammar_model.Capture = undefined;
    const patterns = &[_]grammar_model.Pattern{capturePattern(&seq, &caps, cap)};
    const automaton = try compiler.compile(patterns, alloc);

    // Dangling trailing separator at EOF: no identifier follows, span ends at "A".
    {
        const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." } };
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("A", result[0].captures[0].value);
    }
    // Separator matches but is not immediately followed by an identifier (space gap).
    {
        const src = "A. B";
        // Insert a gap byte between "." and "B": rebuild manually.
        const tokens = [_]Token{
            .{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0 },
            .{ .kind = .symbol, .start = 1, .end = 2, .line = 1, .col = 1 },
            .{ .kind = .identifier, .start = 3, .end = 4, .line = 1, .col = 3 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens[0..], .source = src, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        // The gap prevents spanning: "A" is captured alone; the later "B" is its own match.
        try testing.expectEqual(@as(usize, 2), result.len);
        try testing.expectEqualStrings("A", result[0].captures[0].value);
        try testing.expectEqualStrings("B", result[1].captures[0].value);
    }
}

test "parse: later element matches the first token after the span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0, .separator = "." } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "decl",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 0, .separator = "." }},
    }};
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B"), tokenItem(.keyword, "fn") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqualStrings("A.B", result[0].captures[0].value);
}

test "parse: depth-0 constraint evaluates against the full span value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]grammar_model.SequenceElement = undefined;
    const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = "." };
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "span",
        .sequence = &seq,
        .captures = &.{cap},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{"A.B"},
        }},
    }};
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = cap } };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len); // full-span value "A.B" rejected
}

// Feature: multi-token-captures, Property 3: greedy separator span captures the exact source span
// **Validates: Requirements 2.1, 2.2, 3.2, 4.1, 4.2**
test "property: greedy separator span captures the exact source span" {
    const P3Input = struct {
        segments: u8,
        sep_idx: u8,
    };
    const seps3 = [_][]const u8{ ".", ":", "::" };
    const p3_gen = gen.structure(P3Input, .{
        .segments = gen.intRange(u8, 2, 4),
        .sep_idx = gen.intRange(u8, 0, seps3.len - 1),
    });

    try minish.check(testing.allocator, p3_gen, struct {
        fn prop(inp: P3Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [1]grammar_model.SequenceElement = undefined;
            const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = seps3[inp.sep_idx] };
            var caps: [1]grammar_model.Capture = undefined;
            const patterns = &[_]grammar_model.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            var expected: std.ArrayList(u8) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) {
                    try items.append(alloc, TestTokenItem{ .kind = .symbol, .text = seps3[inp.sep_idx] });
                    try expected.appendSlice(alloc, seps3[inp.sep_idx]);
                }
                const name = try std.fmt.allocPrint(alloc, "s{d}", .{k});
                try items.append(alloc, tokenItem(.identifier, name));
                try expected.appendSlice(alloc, name);
            }
            const stream = try buildStream(alloc, items.items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualSlices(u8, expected.items, result[0].captures[0].value);
            try testing.expectEqual(stream.tokens[stream.tokens.len - 1].end, result[0].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 4: multi-character separator is tokenizer-split-agnostic
// **Validates: Requirements 3.1, 3.3, 3.4**
test "property: multi-character separator is tokenizer-split-agnostic" {
    const P4Input = struct {
        segments: u8,
    };
    const p4_gen = gen.structure(P4Input, .{
        .segments = gen.intRange(u8, 2, 4),
    });

    try minish.check(testing.allocator, p4_gen, struct {
        fn prop(inp: P4Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [1]grammar_model.SequenceElement = undefined;
            const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = "::" };
            var caps: [1]grammar_model.Capture = undefined;
            const patterns = &[_]grammar_model.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            // "::" splits into two operator tokens.
            var items: std.ArrayList(TestTokenItem) = .empty;
            var expected: std.ArrayList(u8) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) {
                    try items.append(alloc, tokenItem(.operator, ":"));
                    try items.append(alloc, tokenItem(.operator, ":"));
                    try expected.appendSlice(alloc, "::");
                }
                const name = try std.fmt.allocPrint(alloc, "m{d}", .{k});
                try items.append(alloc, tokenItem(.identifier, name));
                try expected.appendSlice(alloc, name);
            }
            const stream = try buildStream(alloc, items.items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualSlices(u8, expected.items, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 6: suffix absorption takes exactly one adjacent set member
// **Validates: Requirements 2.3, 2.4, 4.3**
test "property: suffix absorption takes exactly one adjacent set member" {
    const P6Input = struct {
        mode: u8, // 0 no suffix, 1 in set, 2 not in set, 3 double suffix
    };
    const p6_gen = gen.structure(P6Input, .{
        .mode = gen.intRange(u8, 0, 3),
    });

    try minish.check(testing.allocator, p6_gen, struct {
        fn prop(inp: P6Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [1]grammar_model.SequenceElement = undefined;
            const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .suffix_set = "!?" };
            var caps: [1]grammar_model.Capture = undefined;
            const patterns = &[_]grammar_model.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            const src_items: [3]TestTokenItem = switch (inp.mode) {
                0 => .{ tokenItem(.identifier, "foo"), .{ .kind = .symbol, .text = "" }, .{ .kind = .symbol, .text = "" } },
                1 => .{ tokenItem(.identifier, "foo"), tokenItem(.operator, "!"), .{ .kind = .symbol, .text = "" } },
                2 => .{ tokenItem(.identifier, "foo"), .{ .kind = .symbol, .text = "." }, .{ .kind = .symbol, .text = "" } },
                else => .{ tokenItem(.identifier, "foo"), tokenItem(.operator, "!"), tokenItem(.operator, "!") },
            };
            const expected_value: []const u8 = switch (inp.mode) {
                0 => "foo",
                1 => "foo!",
                2 => "foo",
                else => "foo!",
            };
            const count: usize = switch (inp.mode) {
                0 => 1,
                1 => 2,
                2 => 2,
                else => 3,
            };
            const items = src_items[0..count];
            const stream = try buildStream(alloc, items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings(expected_value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 7: confidence is contributed once regardless of span length
// **Validates: Requirements 5.1, 5.2, 5.3**
test "property: confidence is contributed once regardless of span length" {
    const P7Input = struct {
        segments: u8,
    };
    const p7_gen = gen.structure(P7Input, .{
        .segments = gen.intRange(u8, 2, 4),
    });

    try minish.check(testing.allocator, p7_gen, struct {
        fn prop(inp: P7Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_span: [1]grammar_model.SequenceElement = undefined;
            var seq_bare: [1]grammar_model.SequenceElement = undefined;
            const cap_span = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = "." };
            const cap_bare = grammar_model.Capture{ .field_name = "name", .position = 0 };
            var caps_span: [1]grammar_model.Capture = undefined;
            var caps_bare: [1]grammar_model.Capture = undefined;
            const patterns_span = &[_]grammar_model.Pattern{capturePattern(&seq_span, &caps_span, cap_span)};
            const patterns_bare = &[_]grammar_model.Pattern{capturePattern(&seq_bare, &caps_bare, cap_bare)};
            const auto_span = try compiler.compile(patterns_span, alloc);
            const auto_bare = try compiler.compile(patterns_bare, alloc);

            var items_span: std.ArrayList(TestTokenItem) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) try items_span.append(alloc, TestTokenItem{ .kind = .symbol, .text = "." });
                try items_span.append(alloc, tokenItem(.identifier, "x"));
            }
            const stream_span = try buildStream(alloc, items_span.items);
            const res_span = try parse(.{ .automaton = auto_span, .tokens = stream_span.tokens, .source = stream_span.source, .patterns = patterns_span, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            const items_bare = [_]TestTokenItem{tokenItem(.identifier, "x")};
            const stream_bare = try buildStream(alloc, &items_bare);
            const res_bare = try parse(.{ .automaton = auto_bare, .tokens = stream_bare.tokens, .source = stream_bare.source, .patterns = patterns_bare, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(@as(usize, 1), res_span.len);
            try testing.expectEqual(@as(usize, 1), res_bare.len);
            try testing.expectApproxEqRel(res_bare[0].confidence, res_span[0].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 8: single-token backward compatibility is byte-identical
// **Validates: Requirements 4.4, 8.1, 8.2, 8.3**
test "property: single-token backward compatibility is byte-identical" {
    const P8Input = struct {
        value: []const u8,
    };
    const p8_gen = gen.structure(P8Input, .{
        .value = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p8_gen, struct {
        fn prop(inp: P8Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            var seq: [1]grammar_model.SequenceElement = undefined;
            const cap = grammar_model.Capture{ .field_name = "name", .position = 0 };
            var caps: [1]grammar_model.Capture = undefined;
            const patterns = &[_]grammar_model.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            // A bare capture captures exactly one token even when separator-like bytes follow.
            const items = [_]TestTokenItem{ tokenItem(.identifier, inp.value), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B") };
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Two identifier matches: first is the bare capture of inp.value; second is "B".
            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings(inp.value, result[0].captures[0].value);
            try testing.expectEqual(stream.tokens[0].end, result[0].end);
            try testing.expectEqualStrings("B", result[1].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 10: span scan advances the token index monotonically
// **Validates: Requirements 6.1, 6.2, 6.3**

test "property: span scan advances the token index monotonically" {
    const P10Input = struct {
        segments: u8,
        sep_idx: u8,
    };
    const seps10 = [_][]const u8{ ".", "::" };
    const p10_gen = gen.structure(P10Input, .{
        .segments = gen.intRange(u8, 2, 4),
        .sep_idx = gen.intRange(u8, 0, seps10.len - 1),
    });

    try minish.check(testing.allocator, p10_gen, struct {
        fn prop(inp: P10Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var items: std.ArrayList(TestTokenItem) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) {
                    if (seps10[inp.sep_idx].len == 1) {
                        try items.append(alloc, TestTokenItem{ .kind = .symbol, .text = seps10[inp.sep_idx] });
                    } else {
                        try items.append(alloc, tokenItem(.operator, ":"));
                        try items.append(alloc, tokenItem(.operator, ":"));
                    }
                }
                try items.append(alloc, tokenItem(.identifier, "x"));
            }
            const stream = try buildStream(alloc, items.items);
            var stats: ScanStats = .{};
            var scan_cache: scan_index.ScanCache = .{};
            const scan = spanScan(try scanEnv(stream.tokens, stream.source, &stats, alloc, &scan_cache), 0, seps10[inp.sep_idx], null);
            try testing.expect(scan.next_index >= 1);
            if (scan.next_index < stream.tokens.len) {
                try testing.expect(stream.tokens[scan.next_index].start >= scan.span_end);
            }
            try testing.expectEqual(stream.source.len, scan.span_end);
        }
    }.prop, .{ .num_runs = 100 });
}
