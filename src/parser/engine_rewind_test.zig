const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const CountRun = helpers.CountRun;
const TestTokenItem = helpers.TestTokenItem;
const Token = helpers.Token;
const buildStream = helpers.buildStream;
const compiler = helpers.compiler;
const countParse = helpers.countParse;
const count_grammar_plain = helpers.count_grammar_plain;
const count_n = helpers.count_n;
const lookbackGrammar = helpers.lookbackGrammar;
const parse = helpers.parse;
const parseWithToml = helpers.parseWithToml;
const repeatLines = helpers.repeatLines;
const tokenItem = helpers.tokenItem;

// --- Engine overlapping-starts (spec: engine-overlapping-starts) ---

test "parse: rewind after mismatch finds a match starting inside the aborted span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "bx", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqualStrings("bx", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 2), result[1].start);
    try testing.expectEqual(@as(usize, 5), result[1].end);
}

test "parse: rewind after dead-end rejection finds a match at the failing token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // ab = [a, b] with position=start (rejected when origin is not at col 0, dead end).
    // bd = [b, d]
    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "ab",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            },
            .captures = &.{},
            .position = .start,
        },
        .{ .type_name = "bd", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "d" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // x a b d  (a is at col 2 so ab is rejected by position=start)
    const source = "x a b d";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("bd", result[0].type_name);
    try testing.expectEqual(@as(usize, 4), result[0].start);
    try testing.expectEqual(@as(usize, 7), result[0].end);
}

test "parse: rewind at end of input finds a match starting inside the open attempt" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "b1", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqualStrings("b1", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 2), result[1].start);
}

test "parse: position-rejected terminal continues to a longer match (prefix-continue)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "short",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            },
            .captures = &.{},
            .position = .start,
        },
        .{ .type_name = "long", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // x a b (a at col 2, not start)
    const source = "x a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("long", result[0].type_name);
    try testing.expectEqual(@as(usize, 2), result[0].start);
}

test "parse: constraint-rejected terminal continues to a longer match (prefix-continue)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "short",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            },
            .captures = &.{},
            .constraints = &.{.{
                .type = .not,
                .depth = 1,
                .field = null,
                .values = &.{"bad"},
            }},
        },
        .{ .type_name = "long", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // bad a b
    const source = "bad a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("long", result[0].type_name);
    try testing.expectEqual(@as(usize, 4), result[0].start);
}

test "parse: block_start is correct after rewind over a block delimiter in the aborted span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // aobq = [a, "{", b, q] - aborts at d (expects q), so { is inside the aborted span.
    // bd   = [b, d]          - starts inside the aborted span and must be found after rewind.
    // cd   = [c, d]          - comes after } and must have no block_start.
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "aobq", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .delimiter }, .text = .{ .exact = "{" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "q" } } },
        }, .captures = &.{} },
        .{ .type_name = "bd", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "d" } } },
        }, .captures = &.{} },
        .{ .type_name = "cd", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "d" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // a { b d } c d
    const source = "a { b d } c d";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
        .{ .kind = .delimiter, .start = 8, .end = 9, .line = 1, .col = 8 },
        .{ .kind = .keyword, .start = 10, .end = 11, .line = 1, .col = 10 },
        .{ .kind = .keyword, .start = 12, .end = 13, .line = 1, .col = 12 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // The aborted attempt keeps its partial (`a { b` matched 3 of 4, buffered at
    // the failing `d`, inside the block). The rewind to `{` re-tracks it once,
    // so `bd` sits in the block opened at offset 2 and `cd` after `}` in none.
    // A stack that kept the first `{` push would push it twice and leave `cd` inside a block.
    try testing.expectEqual(@as(usize, 3), result.len);
    try testing.expectEqualStrings("aobq", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(?usize, 2), result[0].block_start);
    try testing.expectEqualStrings("bd", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 4), result[1].start);
    try testing.expectEqual(@as(?usize, 2), result[1].block_start);
    try testing.expectEqualStrings("cd", result[2].type_name);
    try testing.expectEqual(@as(?usize, null), result[2].block_start);
}

test "parse: a deep not constraint after a rewind sees the forward lookback window" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `v w a b`: p1 matches `v w a` and fails at `b` (partial p1), the rewind
    // resumes at `w`, and p2 matches `a b` at token 2. When p2 buffers, the
    // forward loop's window is `v w a b`, newest last: depth 4 holds `v`
    // (rejected), depth 3 does not (accepted). A rewind that left the first
    // pushes of `w a b` in the window would push `v` out of depth 4.
    const deep = try parseWithToml(alloc, try lookbackGrammar(alloc, 4), "v w a b", false);
    try testing.expectEqual(@as(usize, 1), deep.len);
    try testing.expectEqualStrings("p1", deep[0].type_name);
    try testing.expect(deep[0].partial);

    const shallow = try parseWithToml(alloc, try lookbackGrammar(alloc, 3), "v w a b", false);
    try testing.expectEqual(@as(usize, 2), shallow.len);
    try testing.expectEqualStrings("p1", shallow[0].type_name);
    try testing.expectEqualStrings("p2", shallow[1].type_name);
    try testing.expectEqual(@as(usize, 4), shallow[1].start);
    try testing.expectEqual(@as(usize, 7), shallow[1].end);
}

test "parse: after a span capture the restored previous token is the one the forward loop saw" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `name` captures `A.B` as one span but is rejected (position = start, the
    // span starts at column 2) at a dead end, so the attempt ends and resumes
    // after the span. The forward loop never iterated `.` or `B`, so the token
    // before `q` is `A`: `q_not_a` is rejected, `q_not_b` is buffered.
    const grammar =
        \\[keywords]
        \\structure = ["k", "q"]
        \\
        \\[[patterns]]
        \\type = "name"
        \\sequence = ["$n:IDENTIFIER"]
        \\position = "start"
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\
        \\[[patterns]]
        \\type = "q_not_a"
        \\sequence = ["q"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["A"]
        \\
        \\[[patterns]]
        \\type = "q_not_b"
        \\sequence = ["q"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["B"]
    ;
    const result = try parseWithToml(alloc, grammar, "k A.B q", false);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("q_not_b", result[0].type_name);
}

test "parse: alternatives after rewind report the winner from the rewound attempt" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // abc = [a,b,c] fails at x, rewind finds bx = [b,x].
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "bx", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
        }, .captures = &.{} },
        .{ .type_name = "bx2", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = true }, alloc);
    // One region per attempt: the aborted attempt's region holds only its
    // partial `abc` (no alternatives); the rewound attempt's region holds `bx`
    // and `bx2` (same sequence, grammar order wins), so `bx2` is `bx`'s only
    // alternative and nothing from the aborted attempt joins it.
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(usize, 0), result[0].alternatives.len);
    try testing.expectEqualStrings("bx", result[1].type_name);
    try testing.expectEqual(@as(usize, 2), result[1].start);
    try testing.expectEqual(@as(usize, 1), result[1].alternatives.len);
    try testing.expectEqualStrings("bx2", result[1].alternatives[0].type_name);
}

test "parse: no premature flush - rejected terminal with outgoing transition does not emit a partial" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // short = [a] position=start (rejected at non-start but has outgoing transition to b).
    // long  = [a, b]
    // Input: x a c  (a at col 2, long fails at c) -> no event at all.
    const patterns = &[_]grammar_model.Pattern{
        .{
            .type_name = "short",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            },
            .captures = &.{},
            .position = .start,
        },
        .{ .type_name = "long", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "x a c";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: no premature flush - a buffered shorter terminal defers to the longer match and survives its failure" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar =
        \\[keywords]
        \\structure = ["a", "b", "c", "x"]
        \\
        \\[[patterns]]
        \\type = "short"
        \\sequence = ["a"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "b", "c"]
        \\
        \\[[patterns]]
        \\type = "bx"
        \\sequence = ["b", "x"]
    ;
    // `short` is buffered at `a` and must neither flush nor reset: `long` wins alone.
    const whole = try parseWithToml(alloc, grammar, "a b c", false);
    try testing.expectEqual(@as(usize, 1), whole.len);
    try testing.expectEqualStrings("long", whole[0].type_name);
    try testing.expectEqual(@as(usize, 5), whole[0].end);
    // `long` fails at `x`: the buffered `short` is the winner (no partial
    // beside a full candidate) and the attempt resumes after it, at `b`.
    const failed = try parseWithToml(alloc, grammar, "a b x", false);
    try testing.expectEqual(@as(usize, 2), failed.len);
    try testing.expectEqualStrings("short", failed[0].type_name);
    try testing.expect(!failed[0].partial);
    try testing.expectEqualStrings("bx", failed[1].type_name);
    try testing.expectEqual(@as(usize, 2), failed[1].start);
}

test "parse: a confidence-floor rejected terminal continues to a longer match (prefix-continue)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `short` is rejected by the confidence floor (its prior-demoted score is below
    // the pattern floor), so it buffers nothing; its terminal has an edge to `long`,
    // which must still match.
    const grammar =
        \\[keywords]
        \\structure = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "short"
        \\sequence = ["a"]
        \\prior = 0.2
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "b"]
    ;
    const result = try parseWithToml(alloc, grammar, "a b", false);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("long", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 3), result[0].end);
}

test "parse: optional-skip terminal_unconsumed followed by a rewind finds the inner match" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // At `y` the attempt `a b c` skips the optional `d` and stops at `long`'s
    // terminal without consuming `y` (terminal_unconsumed). `long` is rejected
    // (position = start, origin at column 2), so the winner is `short` (ends at
    // token 1) and the rewind resumes at `b`, where `bc` matches.
    const grammar =
        \\[keywords]
        \\structure = ["a", "b", "c", "d", "x", "y"]
        \\
        \\[[patterns]]
        \\type = "short"
        \\sequence = ["a"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "b", "c", "d?"]
        \\position = "start"
        \\
        \\[[patterns]]
        \\type = "bc"
        \\sequence = ["b", "c"]
    ;
    const result = try parseWithToml(alloc, grammar, "x a b c y", false);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("short", result[0].type_name);
    try testing.expectEqual(@as(usize, 2), result[0].start);
    try testing.expectEqualStrings("bc", result[1].type_name);
    try testing.expectEqual(@as(usize, 4), result[1].start);
    try testing.expectEqual(@as(usize, 7), result[1].end);
}

test "parse: partial candidates from rewound attempts do not overlap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // abc = [a,b,c], b1 = [b]
    // Input: a b a b -> two partial abc (0-3,4-7) and two b1 (2-3,6-7), partials do not overlap.
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "b1", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 4), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqualStrings("b1", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqualStrings("abc", result[2].type_name);
    try testing.expect(result[2].partial);
    try testing.expectEqualStrings("b1", result[3].type_name);
    try testing.expect(!result[3].partial);
    // No two partials overlap.
    var last_partial_end: ?usize = null;
    for (result) |ev| {
        if (!ev.partial) continue;
        if (last_partial_end) |end_prev| {
            try testing.expect(ev.start >= end_prev);
        }
        last_partial_end = ev.end;
    }
}

test "parse: a rewound attempt that starts inside the previous partial reports no partial of its own" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `a a a a x` against `p = [a a a b]`: the attempt at token 0 fails at
    // token 3 with the partial `a a a` (tokens 0-2). The rewound attempts at
    // tokens 1 and 2 also fail with two or more literal matches, but their
    // origins lie inside that partial, so they report nothing; the attempt at
    // token 3 matches one element (below the partial rule). One event in all.
    const grammar =
        \\[keywords]
        \\structure = ["a", "b", "x"]
        \\
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["a", "a", "a", "b"]
    ;
    const result = try parseWithToml(alloc, grammar, "a a a a x", false);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("p", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 5), result[0].end);
}

test "parse: rewind after a span-capture first element resumes after the span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // p1 = [ $name:IDENTIFIER separated by ".", "q" ] - span consumes A.B then fails at x.
    // b1 = [b]
    var seq: [2]grammar_model.SequenceElement = undefined;
    const cap = grammar_model.Capture{ .field_name = "name", .position = 0, .separator = "." };
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = cap } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "q" } } };
    var caps: [1]grammar_model.Capture = .{cap};
    const patterns = &[_]grammar_model.Pattern{
        .{ .type_name = "p1", .sequence = &seq, .captures = &caps },
        .{ .type_name = "b1", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // A.B x b  => span consumes A,.,B then sees x (not q), rewind should skip past span and find b
    const items = [_]TestTokenItem{
        tokenItem(.identifier, "A"),
        .{ .kind = .symbol, .text = "." },
        tokenItem(.identifier, "B"),
        tokenItem(.keyword, "x"),
        tokenItem(.keyword, "b"),
    };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // b must be found; no event should start inside the consumed span (at '.' or 'B').
    var found_b = false;
    for (result) |ev| {
        if (std.mem.eql(u8, ev.type_name, "b1")) found_b = true;
        try testing.expect(ev.start != stream.tokens[1].start);
        try testing.expect(ev.start != stream.tokens[2].start);
    }
    try testing.expect(found_b);
}

test "parse: tokens a span capture consumed never start a match after the rewind" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `path` captures `A.B` as one span (its first element) and then fails at
    // `x` (expects `q`). The resume index is the first token after the span,
    // so `dot` (a `.` pattern) must not fire on the `.` inside it. Resuming
    // at the token after the origin would emit `dot` at offset 1.
    const grammar =
        \\[keywords]
        \\structure = ["q", "x"]
        \\
        \\[[patterns]]
        \\type = "path"
        \\sequence = ["$n:IDENTIFIER", "q"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\
        \\[[patterns]]
        \\type = "dot"
        \\sequence = ["."]
    ;
    const result = try parseWithToml(alloc, grammar, "A.B x", false);
    try testing.expectEqual(@as(usize, 0), result.len);
    // Control: the same `.` outside a span is a match.
    const control = try parseWithToml(alloc, grammar, "x . x", false);
    try testing.expectEqual(@as(usize, 1), control.len);
    try testing.expectEqualStrings("dot", control[0].type_name);
}

test "work counter: no-overlap input has zero rewinds and one step visit per visible token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const r = try countParse(alloc, count_grammar_plain, "fn f_0() void {}", false);
    try testing.expectEqual(@as(usize, 0), r.stats.rewinds);
    try testing.expectEqual(r.tokens, r.stats.step_visits);
}

test "work counter: step visits stay linear and bounded per token for a fixed grammar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var runs: [3]CountRun = undefined;
    for (&runs, 0..) |*r, k| {
        const src = try repeatLines(alloc, "fn f_{d}() void {{}}\n", @as(usize, count_n) << @intCast(k));
        r.* = try countParse(alloc, count_grammar_plain, src, false);
    }
    // L = 2 for count_grammar_plain (identifier, $n:IDENTIFIER)
    const L: usize = 2;
    for (runs) |r| try testing.expect(r.stats.step_visits <= (L + 2) * r.tokens);
    try testing.expect(@as(f64, @floatFromInt(runs[1].stats.step_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[0].stats.step_visits)));
    try testing.expect(@as(f64, @floatFromInt(runs[2].stats.step_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[1].stats.step_visits)));
}

test "work counter: adversarial overlapping input is linear in pattern length (rewind exercised)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // Grammar: long = [a, a, a, a, b] (L=5). Input: N tokens all "a".
    const grammar_l5 =
        \\[keywords]
        \\structure = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "a", "a", "a", "b"]
    ;
    // Grammar: long = [a, a, a, a, a, a, a, a, b] (L=9).
    const grammar_l9 =
        \\[keywords]
        \\structure = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "a", "a", "a", "a", "a", "a", "a", "b"]
    ;
    const N: usize = 40;
    // Build "a a a ... a" (N tokens)
    var src_buf: std.ArrayList(u8) = .empty;
    for (0..N) |i| {
        if (i > 0) try src_buf.append(alloc, ' ');
        try src_buf.append(alloc, 'a');
    }
    const src = src_buf.items;
    const r5 = try countParse(alloc, grammar_l5, src, false);
    const r9 = try countParse(alloc, grammar_l9, src, false);
    const L5: usize = 5;
    const L9: usize = 9;
    // Lower bound: rewinds revisit tokens, so the adversarial case is really exercised.
    try testing.expect(r5.stats.rewinds > 0 and r9.stats.rewinds > 0);
    try testing.expect(r5.stats.step_visits >= (L5 - 1) * r5.tokens / 2);
    try testing.expect(r9.stats.step_visits >= (L9 - 1) * r9.tokens / 2);
    // Upper bound: linear in N and in L, never N*N.
    try testing.expect(r5.stats.step_visits <= (L5 + 2) * r5.tokens);
    try testing.expect(r9.stats.step_visits <= (L9 + 2) * r9.tokens);
    // Growth is linear in L for fixed N (ratio bounded, not quadratic).
    const ratio = @as(f64, @floatFromInt(r9.stats.step_visits)) / @as(f64, @floatFromInt(@max(r5.stats.step_visits, 1)));
    try testing.expect(ratio <= 3.0);
}
