const automaton_mod = @import("automaton.zig");
const minish = @import("minish");
const std = @import("std");
const testing = std.testing;

const gen = minish.gen;

const ByteSpec = struct {
    pub const Quality = enum { full, relaxed };

    pub const Matcher = struct {
        byte: u8,
        accept_any: bool = false,
    };

    pub const Token = struct {
        byte: u8,
    };

    pub fn match(m: Matcher, tok: Token) ?Quality {
        if (m.accept_any) return .relaxed;
        if (m.byte == tok.byte) return .full;
        return null;
    }

    pub fn matchersEqual(a: Matcher, b: Matcher) bool {
        return a.accept_any == b.accept_any and a.byte == b.byte;
    }
};

const A = automaton_mod.Automaton(ByteSpec);

fn mk(matcher: ByteSpec.Matcher, is_optional: bool) A.Element {
    return .{ .matcher = matcher, .is_optional = is_optional };
}

fn lit(byte: u8) ByteSpec.Matcher {
    return .{ .byte = byte };
}

fn any() ByteSpec.Matcher {
    return .{ .byte = 0, .accept_any = true };
}

test "compile: single pattern produces states, terminal, and passing patterns" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]A.PatternInput{.{
        .elements = &.{
            mk(lit('a'), false),
            mk(lit('b'), false),
            mk(lit('c'), false),
        },
    }};

    const am = try A.compile(patterns, alloc);
    try testing.expectEqual(@as(usize, 4), am.states.len);
    try testing.expect(!am.isTerminal(0));
    try testing.expect(!am.isTerminal(1));
    try testing.expect(!am.isTerminal(2));
    try testing.expect(am.isTerminal(3));
    try testing.expectEqualSlices(usize, &.{0}, am.terminalsAt(3));
    try testing.expectEqualSlices(usize, &.{0}, am.passingPatternsAt(1));
    try testing.expectEqualSlices(usize, &.{0}, am.passingPatternsAt(2));
    try testing.expectEqualSlices(usize, &.{0}, am.passingPatternsAt(3));
}

test "compile: shared prefix reuses states and keeps passing patterns in compile order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // p0: a b
    // p1: a c
    const patterns = &[_]A.PatternInput{
        .{ .elements = &.{ mk(lit('a'), false), mk(lit('b'), false) } },
        .{ .elements = &.{ mk(lit('a'), false), mk(lit('c'), false) } },
    };

    const am = try A.compile(patterns, alloc);
    // root + a + b + c = 4 states
    try testing.expectEqual(@as(usize, 4), am.states.len);
    try testing.expectEqual(@as(usize, 1), am.states[0].transitions.len);
    try testing.expectEqualSlices(usize, &.{ 0, 1 }, am.passingPatternsAt(1));

    const b_hit = am.step(1, .{ .byte = 'b' }).?;
    const c_hit = am.step(1, .{ .byte = 'c' }).?;
    try testing.expect(am.isTerminal(b_hit.next_state));
    try testing.expect(am.isTerminal(c_hit.next_state));
    try testing.expectEqualSlices(usize, &.{0}, am.terminalsAt(b_hit.next_state));
    try testing.expectEqualSlices(usize, &.{1}, am.terminalsAt(c_hit.next_state));
}

test "compile: shared terminal keeps multiple pattern indices" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Two identical patterns: same terminal state gets both pattern indices.
    const patterns = &[_]A.PatternInput{
        .{ .elements = &.{mk(lit('x'), false)} },
        .{ .elements = &.{mk(lit('x'), false)} },
    };

    const am = try A.compile(patterns, alloc);
    try testing.expectEqual(@as(usize, 2), am.states.len);
    try testing.expectEqualSlices(usize, &.{ 0, 1 }, am.terminalsAt(1));
    try testing.expectEqualSlices(usize, &.{ 0, 1 }, am.passingPatternsAt(1));
}

test "step: returns first matching transition in declaration order with quality" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Two edges from root: first is relaxed any, second is exact 'a'.
    // Declaration order means the first matching edge wins.
    const patterns = &[_]A.PatternInput{
        .{ .elements = &.{mk(any(), false)} },
        .{ .elements = &.{mk(lit('a'), false)} },
    };

    const am = try A.compile(patterns, alloc);
    const hit = am.step(0, .{ .byte = 'a' }).?;
    try testing.expectEqual(ByteSpec.Quality.relaxed, hit.quality);
    try testing.expectEqual(@as(usize, 0), hit.seq_index);
    try testing.expect(am.isTerminal(hit.next_state));
    try testing.expectEqualSlices(usize, &.{0}, am.terminalsAt(hit.next_state));
}

test "step: no match returns null" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]A.PatternInput{.{ .elements = &.{mk(lit('a'), false)} }};
    const am = try A.compile(patterns, alloc);
    try testing.expect(am.step(0, .{ .byte = 'z' }) == null);
}

test "stepSkipOptional: matched after skipping optional edge" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // a, optional b, c  => input a,c should match by skipping b.
    const patterns = &[_]A.PatternInput{.{
        .elements = &.{
            mk(lit('a'), false),
            mk(lit('b'), true),
            mk(lit('c'), false),
        },
    }};

    const am = try A.compile(patterns, alloc);
    const a_hit = am.step(0, .{ .byte = 'a' }).?;
    const skip = am.stepSkipOptional(a_hit.next_state, .{ .byte = 'c' });
    switch (skip) {
        .matched => |hit| {
            try testing.expectEqual(@as(usize, 2), hit.seq_index);
            try testing.expect(am.isTerminal(hit.next_state));
        },
        .terminal_unconsumed, .no_match => return error.TestUnexpectedResult,
    }
}

test "stepSkipOptional: terminal_unconsumed when skipped optional reaches terminal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // a, optional b  => after matching a, skipping b reaches terminal.
    const patterns = &[_]A.PatternInput{.{
        .elements = &.{
            mk(lit('a'), false),
            mk(lit('b'), true),
        },
    }};

    const am = try A.compile(patterns, alloc);
    const a_hit = am.step(0, .{ .byte = 'a' }).?;
    const skip = am.stepSkipOptional(a_hit.next_state, .{ .byte = 'z' });
    switch (skip) {
        .terminal_unconsumed => |u| {
            try testing.expect(am.isTerminal(u.state));
            try testing.expectEqualSlices(usize, &.{0}, am.terminalsAt(u.state));
        },
        .matched, .no_match => return error.TestUnexpectedResult,
    }
}

test "stepSkipOptional: no_match when no optional edge or no terminal/match" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]A.PatternInput{.{
        .elements = &.{
            mk(lit('a'), false),
            mk(lit('b'), false),
        },
    }};

    const am = try A.compile(patterns, alloc);
    const a_hit = am.step(0, .{ .byte = 'a' }).?;
    const skip = am.stepSkipOptional(a_hit.next_state, .{ .byte = 'z' });
    try testing.expect(skip == .no_match);
}

test "stepSkipOptional: root returns no_match" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]A.PatternInput{.{ .elements = &.{mk(lit('a'), true)} }};
    const am = try A.compile(patterns, alloc);
    try testing.expect(am.stepSkipOptional(0, .{ .byte = 'a' }) == .no_match);
}

test "stepSkipOptional: optional-required divergence follows first optional edge" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // p0: a, optional b, c
    // p1: a, optional d, e
    // From state after 'a', first optional is b (p0); greedy skip tries b then c.
    // Token 'e' would match p1's path only if d were tried, but OD3=A means no_match.
    const patterns = &[_]A.PatternInput{
        .{ .elements = &.{ mk(lit('a'), false), mk(lit('b'), true), mk(lit('c'), false) } },
        .{ .elements = &.{ mk(lit('a'), false), mk(lit('d'), true), mk(lit('e'), false) } },
    };

    const am = try A.compile(patterns, alloc);
    const a_hit = am.step(0, .{ .byte = 'a' }).?;
    const skip = am.stepSkipOptional(a_hit.next_state, .{ .byte = 'e' });
    try testing.expect(skip == .no_match);
}

test "property: compile then step completes non-optional sequence" {
    const len_gen = gen.intRange(u8, 1, 6);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(n: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const elems = try alloc.alloc(A.Element, n);
            const bytes = try alloc.alloc(u8, n);
            for (0..n) |i| {
                const b: u8 = @intCast('a' + @as(u8, @intCast(i % 6)));
                bytes[i] = b;
                elems[i] = mk(lit(b), false);
            }
            const patterns = &[_]A.PatternInput{.{ .elements = elems }};
            const am = try A.compile(patterns, alloc);

            var state: usize = 0;
            for (bytes, 0..) |b, i| {
                const hit = am.step(state, .{ .byte = b }) orelse return error.TestUnexpectedResult;
                try testing.expectEqual(@as(usize, i), hit.seq_index);
                try testing.expectEqual(ByteSpec.Quality.full, hit.quality);
                state = hit.next_state;
            }
            try testing.expect(am.isTerminal(state));
            try testing.expectEqualSlices(usize, &.{0}, am.terminalsAt(state));
        }
    }.prop, .{ .num_runs = 100 });
}

test "property: step is deterministic and only depends on outgoing transitions" {
    const len_gen = gen.intRange(u8, 1, 5);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(n: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const elems = try alloc.alloc(A.Element, n);
            for (0..n) |i| {
                const b: u8 = @intCast('a' + @as(u8, @intCast(i % 5)));
                elems[i] = mk(lit(b), false);
            }
            const patterns = &[_]A.PatternInput{.{ .elements = elems }};
            const am = try A.compile(patterns, alloc);

            const tok = ByteSpec.Token{ .byte = 'a' };
            const r1 = am.step(0, tok);
            const r2 = am.step(0, tok);
            try testing.expectEqual(r1 == null, r2 == null);
            if (r1) |a| {
                const b = r2.?;
                try testing.expectEqual(a.next_state, b.next_state);
                try testing.expectEqual(a.seq_index, b.seq_index);
                try testing.expectEqual(a.quality, b.quality);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "property: passingPatternsAt contains every pattern whose path visits state" {
    const split_gen = gen.intRange(u8, 0, 4);

    try minish.check(testing.allocator, split_gen, struct {
        fn prop(split: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Two patterns share a prefix of length `split`, then diverge.
            const prefix_len: usize = split;
            const total0 = prefix_len + 1;
            const total1 = prefix_len + 1;
            const elems0 = try alloc.alloc(A.Element, total0);
            const elems1 = try alloc.alloc(A.Element, total1);
            for (0..prefix_len) |i| {
                const b: u8 = @intCast('a' + @as(u8, @intCast(i % 4)));
                elems0[i] = mk(lit(b), false);
                elems1[i] = mk(lit(b), false);
            }
            elems0[prefix_len] = mk(lit('y'), false);
            elems1[prefix_len] = mk(lit('z'), false);

            const patterns = &[_]A.PatternInput{
                .{ .elements = elems0 },
                .{ .elements = elems1 },
            };
            const am = try A.compile(patterns, alloc);

            // Walk shared prefix: both pattern indices must be present.
            var state: usize = 0;
            for (0..prefix_len) |i| {
                const b: u8 = @intCast('a' + @as(u8, @intCast(i % 4)));
                const hit = am.step(state, .{ .byte = b }) orelse return error.TestUnexpectedResult;
                state = hit.next_state;
                try testing.expectEqualSlices(usize, &.{ 0, 1 }, am.passingPatternsAt(state));
            }

            const hit0 = am.step(state, .{ .byte = 'y' }).?;
            const hit1 = am.step(state, .{ .byte = 'z' }).?;
            try testing.expectEqualSlices(usize, &.{0}, am.passingPatternsAt(hit0.next_state));
            try testing.expectEqualSlices(usize, &.{1}, am.passingPatternsAt(hit1.next_state));
        }
    }.prop, .{ .num_runs = 100 });
}

test "hasTransitions: root, inner, terminal-with-edges, dead-end, optional-only edges" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern 0: a b     (root -> inner -> terminal dead-end)
    // Pattern 1: a b c   (makes "after b" a terminal-with-edges)
    const patterns = &[_]A.PatternInput{
        .{ .elements = &.{ mk(lit('a'), false), mk(lit('b'), false) } },
        .{ .elements = &.{ mk(lit('a'), false), mk(lit('b'), false), mk(lit('c'), false) } },
    };
    const am = try A.compile(patterns, alloc);

    // Root has transitions.
    try testing.expect(am.hasTransitions(0));

    // After 'a' (inner) has transitions.
    const s1 = am.step(0, .{ .byte = 'a' }).?;
    try testing.expect(!am.isTerminal(s1.next_state));
    try testing.expect(am.hasTransitions(s1.next_state));

    // After 'a','b' is terminal (pattern 0) but also has an edge to 'c' (pattern 1).
    const s2 = am.step(s1.next_state, .{ .byte = 'b' }).?;
    try testing.expect(am.isTerminal(s2.next_state));
    try testing.expect(am.hasTransitions(s2.next_state));

    // After 'a','b','c' is a dead-end terminal.
    const s3 = am.step(s2.next_state, .{ .byte = 'c' }).?;
    try testing.expect(am.isTerminal(s3.next_state));
    try testing.expect(!am.hasTransitions(s3.next_state));

    // Optional-only edge case: pattern starts with optional element.
    const opt_patterns = &[_]A.PatternInput{
        .{ .elements = &.{ mk(lit('x'), true), mk(lit('y'), false) } },
    };
    const am2 = try A.compile(opt_patterns, alloc);
    // Root has at least the optional transition.
    try testing.expect(am2.hasTransitions(0));
    // A state reached after consuming optional 'x' still has transition to 'y'.
    const ox = am2.step(0, .{ .byte = 'x' }).?;
    try testing.expect(am2.hasTransitions(ox.next_state));
    const oy = am2.step(ox.next_state, .{ .byte = 'y' }).?;
    try testing.expect(am2.isTerminal(oy.next_state));
    try testing.expect(!am2.hasTransitions(oy.next_state));
}
