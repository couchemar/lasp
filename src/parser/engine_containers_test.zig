const std = @import("std");
const testing = std.testing;
const containers = @import("engine_containers.zig");
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const BlockStack = containers.BlockStack;
const LookbackBuffer = containers.LookbackBuffer;
const Token = helpers.Token;
const TokenKind = helpers.TokenKind;
const compiler = helpers.compiler;
const computeMaxConstraintDepth = helpers.computeMaxConstraintDepth;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;

// --- LookbackBuffer Unit Tests ---

test "LookbackBuffer: push/contains with fewer than 4 entries" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("hello");
    lb.push("world");
    try testing.expect(lb.contains("hello"));
    try testing.expect(lb.contains("world"));
    try testing.expect(!lb.contains("missing"));
}

test "LookbackBuffer: circular overwrite after 4+ pushes" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");
    lb.push("b");
    lb.push("c");
    lb.push("d");
    // Buffer full: [a, b, c, d]
    try testing.expect(lb.contains("a"));
    lb.push("e");
    // "a" should be overwritten: [e, b, c, d]
    try testing.expect(!lb.contains("a"));
    try testing.expect(lb.contains("e"));
    try testing.expect(lb.contains("b"));
}

test "LookbackBuffer: init enforces minimum capacity of 4" {
    const lb = try LookbackBuffer.init(testing.allocator, 1);
    defer testing.allocator.free(lb.entries);
    try testing.expectEqual(@as(usize, 4), lb.capacity);

    const lb2 = try LookbackBuffer.init(testing.allocator, 0);
    defer testing.allocator.free(lb2.entries);
    try testing.expectEqual(@as(usize, 4), lb2.capacity);
}

test "LookbackBuffer: init with capacity > 4" {
    var lb = try LookbackBuffer.init(testing.allocator, 8);
    defer testing.allocator.free(lb.entries);
    try testing.expectEqual(@as(usize, 8), lb.capacity);

    // Push 8 entries — all should be retained
    lb.push("a");
    lb.push("b");
    lb.push("c");
    lb.push("d");
    lb.push("e");
    lb.push("f");
    lb.push("g");
    lb.push("h");
    try testing.expect(lb.contains("a"));
    try testing.expect(lb.contains("h"));

    // Push one more — "a" should be overwritten
    lb.push("i");
    try testing.expect(!lb.contains("a"));
    try testing.expect(lb.contains("b"));
    try testing.expect(lb.contains("i"));
}

test "LookbackBuffer: containsAny checks last window entries" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");
    lb.push("b");
    lb.push("c");
    lb.push("d");

    // Window of 2 should check last 2 entries: "c", "d"
    const values = &[_][]const u8{"a"};
    try testing.expect(!lb.containsAny(values, 2));

    const values2 = &[_][]const u8{"d"};
    try testing.expect(lb.containsAny(values2, 2));

    const values3 = &[_][]const u8{"c"};
    try testing.expect(lb.containsAny(values3, 2));

    // Window of 4 should check all entries
    try testing.expect(lb.containsAny(values, 4));
}

test "LookbackBuffer: containsAny with multiple values" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("x");
    lb.push("y");
    lb.push("z");

    const values = &[_][]const u8{ "a", "b", "y" };
    try testing.expect(lb.containsAny(values, 3));

    const values2 = &[_][]const u8{ "a", "b", "c" };
    try testing.expect(!lb.containsAny(values2, 3));
}

test "LookbackBuffer: containsAny with window larger than count" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");
    lb.push("b");

    // Window of 10 but only 2 entries — should check both
    const values = &[_][]const u8{"a"};
    try testing.expect(lb.containsAny(values, 10));
}

test "LookbackBuffer: containsAny with window of 0 matches nothing" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");

    const values = &[_][]const u8{"a"};
    try testing.expect(!lb.containsAny(values, 0));
}

// --- BlockStack Unit Tests ---

test "BlockStack: push/pop/top basic operations" {
    var bs = BlockStack{};
    try bs.push(testing.allocator, 10);
    try bs.push(testing.allocator, 20);
    try testing.expectEqual(@as(?usize, 20), bs.top());
    bs.pop();
    try testing.expectEqual(@as(?usize, 10), bs.top());
    bs.pop();
    try testing.expectEqual(@as(?usize, null), bs.top());
    bs.deinit(testing.allocator);
}

test "BlockStack: pop on empty stack is no-op" {
    var bs = BlockStack{};
    bs.pop(); // should not crash
    try testing.expectEqual(@as(?usize, null), bs.top());
}

test "BlockStack: restoreBefore returns the top before a token and settle keeps only live nodes" {
    const a = testing.allocator;
    var bs = BlockStack{};
    defer bs.deinit(a);
    // Tokens: 0 `{`(offset 0), 1 `{`(offset 2), 2 `}`, 3 `{`(offset 6).
    try bs.push(a, 0);
    try bs.markAt(a, 0);
    try bs.push(a, 2);
    try bs.markAt(a, 1);
    bs.pop();
    try bs.markAt(a, 2);
    try bs.push(a, 6);
    try bs.markAt(a, 3);
    try testing.expectEqual(@as(?usize, 6), bs.top());
    // Rewind to token 2: the stack as it was after token 1.
    bs.restoreBefore(2);
    try testing.expectEqual(@as(?usize, 2), bs.top());
    try testing.expectEqual(@as(usize, 2), bs.nodes.items.len);
    try testing.expectEqual(@as(usize, 2), bs.marks.items.len);
    // Replaying token 2 (`}`) and settling drops the marks and the popped node.
    bs.pop();
    bs.settle();
    try testing.expectEqual(@as(?usize, 0), bs.top());
    try testing.expectEqual(@as(usize, 1), bs.nodes.items.len);
    try testing.expectEqual(@as(usize, 0), bs.marks.items.len);
}

// Feature: phase3-multi-language-patterns, Property 5: Lookback buffer stores last N non-skip tokens
test "property: lookback buffer stores last N non-skip tokens" {
    const count_gen = gen.intRange(u8, 0, 10);

    try minish.check(testing.allocator, count_gen, struct {
        fn prop(num_tokens: u8) !void {
            const capacity: usize = 4;
            var lb = try LookbackBuffer.init(testing.allocator, capacity);
            defer testing.allocator.free(lb.entries);

            // Push num_tokens entries
            var expected: std.ArrayList([]const u8) = .empty;
            defer expected.deinit(testing.allocator);

            const names = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" };
            for (0..num_tokens) |i| {
                lb.push(names[i]);
                try expected.append(testing.allocator, names[i]);
            }

            // The buffer should contain the last min(count, capacity) entries
            const window_start = if (num_tokens > capacity) num_tokens - capacity else 0;
            for (window_start..num_tokens) |i| {
                try testing.expect(lb.contains(names[i]));
            }

            // Entries before the window should not be present (if overwritten)
            if (num_tokens > capacity) {
                for (0..window_start) |i| {
                    try testing.expect(!lb.contains(names[i]));
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 6: Block stack annotates events correctly
test "property: block stack annotates events correctly" {
    // Generate whether to wrap the match in a block or not
    const wrap_gen = gen.boolean();

    try minish.check(testing.allocator, wrap_gen, struct {
        fn prop(in_block: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "call",
                .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);

            if (in_block) {
                // "{ foo(" — open brace at byte 0
                const source = "{ foo(";
                const tokens = &[_]Token{
                    .{ .kind = .delimiter, .start = 0, .end = 1, .line = 1, .col = 0 },
                    .{ .kind = .identifier, .start = 2, .end = 5, .line = 1, .col = 2 },
                    .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
                };
                const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
                try testing.expectEqual(@as(usize, 1), result.len);
                try testing.expectEqual(@as(?usize, 0), result[0].block_start);
            } else {
                // "foo(" — no block
                const source = "foo(";
                const tokens = &[_]Token{
                    .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
                    .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
                };
                const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
                try testing.expectEqual(@as(usize, 1), result.len);
                try testing.expectEqual(@as(?usize, null), result[0].block_start);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 6: Dynamic LookbackBuffer capacity
// **Validates: Requirements 5.3, 5.4, 5.5**
test "property: dynamic LookbackBuffer capacity" {
    // Generate three random depth values (0-20) representing constraint depths
    // on 1-3 patterns. We test that computeMaxConstraintDepth returns the max,
    // and LookbackBuffer.init allocates capacity = @max(max_depth, 4).
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 20),
        gen.intRange(u8, 0, 20),
        gen.intRange(u8, 0, 20),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            const depth1: u8 = vals[0];
            const depth2: u8 = vals[1];
            const depth3: u8 = vals[2];

            const max_depth = @max(depth1, @max(depth2, depth3));
            const expected_capacity = @max(@as(usize, max_depth), 4);

            // Dummy values slice for constraints
            const dummy_values = &[_][]const u8{"x"};

            // Build three patterns, each with one constraint at the respective depth.
            // depth=0 constraints require a field, depth>0 constraints must not have a field.
            const constraint1 = grammar_model.Constraint{
                .type = .not,
                .depth = depth1,
                .field = if (depth1 == 0) "name" else null,
                .values = dummy_values,
            };
            const constraint2 = grammar_model.Constraint{
                .type = .not,
                .depth = depth2,
                .field = if (depth2 == 0) "name" else null,
                .values = dummy_values,
            };
            const constraint3 = grammar_model.Constraint{
                .type = .not,
                .depth = depth3,
                .field = if (depth3 == 0) "name" else null,
                .values = dummy_values,
            };

            const constraints1 = &[_]grammar_model.Constraint{constraint1};
            const constraints2 = &[_]grammar_model.Constraint{constraint2};
            const constraints3 = &[_]grammar_model.Constraint{constraint3};

            const dummy_seq = &[_]grammar_model.SequenceElement{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            };

            const patterns = &[_]grammar_model.Pattern{
                .{
                    .type_name = "p1",
                    .sequence = dummy_seq,
                    .captures = &.{},
                    .constraints = constraints1,
                },
                .{
                    .type_name = "p2",
                    .sequence = dummy_seq,
                    .captures = &.{},
                    .constraints = constraints2,
                },
                .{
                    .type_name = "p3",
                    .sequence = dummy_seq,
                    .captures = &.{},
                    .constraints = constraints3,
                },
            };

            // Req 5.3: computeMaxConstraintDepth returns the maximum depth across all constraints
            const computed_max = computeMaxConstraintDepth(patterns);
            try testing.expectEqual(@as(usize, max_depth), computed_max);

            // Req 5.4, 5.5: LookbackBuffer capacity = @max(max_depth, 4)
            const lookback = try LookbackBuffer.init(testing.allocator, computed_max);
            defer testing.allocator.free(lookback.entries);
            try testing.expectEqual(expected_capacity, lookback.capacity);

            // Verify minimum capacity of 4 when all depths are small
            if (max_depth < 4) {
                try testing.expectEqual(@as(usize, 4), lookback.capacity);
            } else {
                try testing.expectEqual(@as(usize, max_depth), lookback.capacity);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "shouldSkip and isTrivia over all kinds and comment kind ids" {
    const kinds = [_]TokenKind{ .identifier, .keyword, .symbol, .string, .number, .operator, .delimiter, .newline, .indent, .comment };
    for (kinds) |k| {
        const v_none = containers.Visible{ .strings = false, .comment_kinds = 0 };
        const v_str = containers.Visible{ .strings = true, .comment_kinds = 0 };
        const skipped_none = containers.shouldSkip(.{ .kind = k, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 0 }, v_none);
        const skipped_str = containers.shouldSkip(.{ .kind = k, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 0 }, v_str);
        switch (k) {
            .newline, .indent => {
                try testing.expect(skipped_none);
                try testing.expect(skipped_str);
            },
            .string => {
                try testing.expect(skipped_none);
                try testing.expect(!skipped_str);
            },
            .comment => {
                try testing.expect(skipped_none);
            },
            else => {
                try testing.expect(!skipped_none);
                try testing.expect(!skipped_str);
            },
        }
    }
    for (0..10) |kid| {
        const token = Token{ .kind = .comment, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = @intCast(kid) };
        const v_all = containers.Visible{ .strings = false, .comment_kinds = 0xff };
        const v_none = containers.Visible{ .strings = false, .comment_kinds = 0 };
        const skipped_all = containers.shouldSkip(token, v_all);
        const skipped_none = containers.shouldSkip(token, v_none);
        if (kid == 0 or kid > 8) {
            try testing.expect(skipped_all);
            try testing.expect(skipped_none);
        } else {
            try testing.expect(!skipped_all);
            try testing.expect(skipped_none);
        }
    }
}
