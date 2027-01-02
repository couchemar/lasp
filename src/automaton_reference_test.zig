const compiler = @import("grammar/compiler.zig");
const minish = @import("minish");
const ref = @import("automaton_reference_test_helpers.zig");
const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar/grammar_model.zig");
const tokenizer = @import("parser/tokenizer.zig");

const gen = minish.gen;
const Capture = grammar_model.Capture;
const Pattern = grammar_model.Pattern;
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;

const TokSpec = struct {
    kind: TokenKind,
    text: []const u8,
    kind_id: usize = 0,
};

/// Counts of the outcome classes the runs reached; the coverage test asserts each is non-zero.
const Tally = struct {
    matched: usize = 0,
    terminal_unconsumed: usize = 0,
    no_match: usize = 0,
    relaxed_match: usize = 0,
    id_hit: usize = 0,
    comment_kind_hit: usize = 0,
    capture_separator: usize = 0,
    capture_suffix_set: usize = 0,
    capture_divergence: usize = 0,
};

const token_pool = [_]TokSpec{
    .{ .kind = .keyword, .text = "fn" },
    .{ .kind = .keyword, .text = "if" },
    .{ .kind = .identifier, .text = "fn" },
    .{ .kind = .identifier, .text = "foo" },
    .{ .kind = .identifier, .text = "bar" },
    .{ .kind = .identifier, .text = "baz", .kind_id = 1 },
    .{ .kind = .comment, .text = "//", .kind_id = 1 },
    .{ .kind = .symbol, .text = "(" },
    .{ .kind = .symbol, .text = ")" },
    .{ .kind = .symbol, .text = "{" },
    .{ .kind = .symbol, .text = "}" },
};

const matcher_pool = [_]grammar_model.ComposableMatcher{
    .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } },
    .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "if" } },
    .{ .kind = .{ .one = .identifier } },
    .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "foo" } },
    .{ .kind = .punctuation, .text = .{ .exact = "(" } },
    .{ .kind = .punctuation, .text = .{ .exact = "{" } },
    .{ .kind = .{ .id = 1 } },
    .{ .kind = .{ .comment_kind = 1 } },
};

fn buildSource(allocator: std.mem.Allocator, specs: []const TokSpec) !struct { source: []const u8, tokens: []Token } {
    var buf: std.ArrayList(u8) = .empty;
    const tokens = try allocator.alloc(Token, specs.len);
    const line: u32 = 1;
    var col: u32 = 0;
    for (specs, 0..) |spec, i| {
        if (i > 0) {
            try buf.append(allocator, ' ');
            col += 1;
        }
        const start = buf.items.len;
        try buf.appendSlice(allocator, spec.text);
        const end = buf.items.len;
        tokens[i] = .{ .kind = spec.kind, .start = start, .end = end, .line = line, .col = col, .kind_id = spec.kind_id };
        col += @intCast(spec.text.len);
    }
    return .{ .source = try buf.toOwnedSlice(allocator), .tokens = tokens };
}

fn makePattern(allocator: std.mem.Allocator, seed: u8) !Pattern {
    const len: usize = @as(usize, (seed % 4)) + 1;
    const seq = try allocator.alloc(grammar_model.SequenceElement, len);
    var caps: std.ArrayList(Capture) = .empty;
    for (seq, 0..) |*el, i| {
        const m = matcher_pool[(seed +% @as(u8, @intCast(i)) *% 3) % matcher_pool.len];
        const is_optional = (i > 0) and (((seed >> @intCast(@min(i, 3))) & 1) == 1);
        el.* = .{ .matcher = m, .is_optional = is_optional };
        // Add capture on some identifier elements.
        if (m.kind == .one and m.kind.one == .identifier and ((seed +% @as(u8, @intCast(i))) % 2 == 0)) {
            const cap: Capture = switch ((seed / 3 + @as(u8, @intCast(i))) % 3) {
                0 => .{ .field_name = "name", .position = i },
                1 => .{ .field_name = "name", .position = i, .separator = "." },
                else => .{ .field_name = "name", .position = i, .separator = ".", .suffix_set = "!?" },
            };
            el.matcher.capture = cap;
            try caps.append(allocator, cap);
        }
    }
    const type_name = try std.fmt.allocPrint(allocator, "p{d}", .{seed % 5});
    return .{ .type_name = type_name, .sequence = seq, .captures = try caps.toOwnedSlice(allocator) };
}

fn expectStepEq(
    automaton: compiler.Automaton,
    reference: ref.Automaton,
    state: usize,
    token: Token,
    source: []const u8,
    tally: *Tally,
) !void {
    const text = source[token.start..token.end];
    const got = automaton.step(state, compiler.tokenView(token, text));
    const want = reference.step(state, token, source);
    if (want == null) {
        try testing.expect(got == null);
        return;
    }
    try testing.expect(got != null);
    const g = got.?;
    const w = want.?;
    try testing.expectEqual(w.next, g.next_state);
    try testing.expectEqual(w.seq_index, g.seq_index);
    switch (w.match_quality) {
        .full_match => try testing.expectEqual(compiler.MatchQuality.full_match, g.quality),
        .relaxed_match => try testing.expectEqual(compiler.MatchQuality.relaxed_match, g.quality),
        .no_match => return error.TestUnexpectedResult,
    }

    if (g.quality == .relaxed_match) tally.relaxed_match += 1;
    for (automaton.core.states[state].transitions) |tr| {
        if (tr.next_state != g.next_state) continue;
        switch (tr.matcher.kind) {
            .id => tally.id_hit += 1,
            .comment_kind => tally.comment_kind_hit += 1,
            else => {},
        }
    }
    const got_cap = automaton.captureAt(g.next_state);
    if (w.capture) |wc| {
        if (wc.separator != null) tally.capture_separator += 1;
        if (wc.suffix_set != null) tally.capture_suffix_set += 1;
        try testing.expect(got_cap != null);
        const gc = got_cap.?;
        try testing.expectEqualStrings(wc.field_name, gc.field_name);
        try testing.expectEqualStrings(wc.value, text);
        if (wc.separator) |sep| {
            try testing.expect(gc.separator != null);
            try testing.expectEqualStrings(sep, gc.separator.?);
        } else {
            try testing.expect(gc.separator == null);
        }
        if (wc.suffix_set) |ss| {
            try testing.expect(gc.suffix_set != null);
            try testing.expectEqualStrings(ss, gc.suffix_set.?);
        } else {
            try testing.expect(gc.suffix_set == null);
        }
    } else {
        try testing.expect(got_cap == null);
    }
}

fn expectSkipEq(
    automaton: compiler.Automaton,
    reference: ref.Automaton,
    state: usize,
    token: Token,
    source: []const u8,
    tally: *Tally,
) !void {
    const text = source[token.start..token.end];
    const got = automaton.stepSkipOptional(state, compiler.tokenView(token, text));
    const want = reference.skipOptionals(state, token, source);

    if (!want.skipped) {
        try testing.expect(got == .no_match);
        tally.no_match += 1;
        return;
    }
    if (want.terminal_unconsumed) {
        tally.terminal_unconsumed += 1;
        switch (got) {
            .terminal_unconsumed => |u| try testing.expectEqual(want.state, u.state),
            else => return error.TestUnexpectedResult,
        }
        return;
    }

    // skipped and matched a token
    switch (got) {
        .matched => |hit| {
            tally.matched += 1;
            try testing.expect(want.hit != null);
            const wh = want.hit.?;
            try testing.expectEqual(wh.next, hit.next_state);
            try testing.expectEqual(wh.seq_index, hit.seq_index);
            try testing.expectEqual(want.state, hit.next_state);
            switch (wh.match_quality) {
                .full_match => try testing.expectEqual(compiler.MatchQuality.full_match, hit.quality),
                .relaxed_match => try testing.expectEqual(compiler.MatchQuality.relaxed_match, hit.quality),
                .no_match => return error.TestUnexpectedResult,
            }
        },
        else => return error.TestUnexpectedResult,
    }
}

test "property: reference model agrees with compiler automaton on random patterns and tokens" {
    const Case = struct { p0: u8, p1: u8, p2: u8, n_tok: u8, t0: u8, t1: u8, t2: u8, t3: u8, t4: u8, t5: u8 };
    const case_gen = gen.structure(Case, .{
        .p0 = gen.intRange(u8, 0, 40),
        .p1 = gen.intRange(u8, 0, 40),
        .p2 = gen.intRange(u8, 0, 40),
        .n_tok = gen.intRange(u8, 0, 6),
        .t0 = gen.intRange(u8, 0, 10),
        .t1 = gen.intRange(u8, 0, 10),
        .t2 = gen.intRange(u8, 0, 10),
        .t3 = gen.intRange(u8, 0, 10),
        .t4 = gen.intRange(u8, 0, 10),
        .t5 = gen.intRange(u8, 0, 10),
    });

    try minish.check(testing.allocator, case_gen, struct {
        fn prop(c: Case) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const picks = [_]u8{ c.t0, c.t1, c.t2, c.t3, c.t4, c.t5 };
            var tally: Tally = .{};
            try checkCase(arena.allocator(), .{ c.p0, c.p1, c.p2 }, picks[0..c.n_tok], &tally);
        }
    }.prop, .{ .num_runs = 100 });
}

/// True when two patterns that share the trie state `next` carry different
/// captures at the transition's sequence index.
fn captureDiverges(patterns: []const Pattern, passing: []const usize, seq_index: usize) bool {
    var first: ?Capture = null;
    var have_first = false;
    for (passing) |pi| {
        var found: ?Capture = null;
        for (patterns[pi].captures) |c| {
            if (c.position == seq_index) found = c;
        }
        if (!have_first) {
            first = found;
            have_first = true;
        } else if ((first == null) != (found == null)) {
            return true;
        } else if (first != null and !std.mem.eql(u8, first.?.field_name, found.?.field_name)) {
            return true;
        } else if (first != null and (first.?.separator == null) != (found.?.separator == null)) {
            return true;
        }
    }
    return false;
}

/// Compiles the patterns for `seeds` with both implementations, compares the
/// tables, then compares every (state, token) step and skip.
fn checkCase(alloc: std.mem.Allocator, seeds: [3]u8, picks: []const u8, tally: *Tally) !void {
    const pcount: usize = @as(usize, (seeds[0] % 3)) + 1;
    const patterns = try alloc.alloc(Pattern, pcount);
    for (patterns, 0..) |*p, i| p.* = try makePattern(alloc, seeds[i]);

    const automaton = try compiler.compile(patterns, alloc);
    const reference = try ref.compile(patterns, alloc);

    try testing.expectEqual(reference.states.len, automaton.core.states.len);

    for (reference.states, 0..) |rs, si| {
        try testing.expectEqual(rs.events.len > 0, automaton.isTerminal(si));
        try testing.expectEqual(rs.patterns.len, automaton.passingPatternsAt(si).len);
        for (rs.patterns, automaton.passingPatternsAt(si)) |rp, gp| {
            try testing.expectEqual(rp, gp);
        }

        const rterms = rs.events;
        const gterms = automaton.terminalsAt(si);
        try testing.expectEqual(rterms.len, gterms.len);
        for (rterms, gterms) |re, ge| {
            try testing.expectEqual(re.pattern_index, ge);
        }
        for (automaton.core.states[si].transitions) |tr| {
            const passing = automaton.passingPatternsAt(tr.next_state);
            if (captureDiverges(patterns, passing, tr.seq_index)) tally.capture_divergence += 1;
        }
    }

    const specs = try alloc.alloc(TokSpec, picks.len);
    for (specs, picks) |*sp, pick| sp.* = token_pool[pick % token_pool.len];
    const built = try buildSource(alloc, specs);

    for (0..automaton.core.states.len) |state| {
        for (built.tokens) |tok| {
            try expectStepEq(automaton, reference, state, tok, built.source, tally);
            try expectSkipEq(automaton, reference, state, tok, built.source, tally);
        }
    }
}

test "reference model comparison reaches every outcome class" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var all_tokens: [token_pool.len]u8 = undefined;
    for (&all_tokens, 0..) |*t, i| t.* = @intCast(i);
    var tally: Tally = .{};
    var p0: u8 = 0;
    while (p0 <= 40) : (p0 += 1) {
        const seeds = [_]u8{ p0, (p0 *% 7 +% 3) % 41, (p0 *% 13 +% 5) % 41 };
        try checkCase(alloc, seeds, &all_tokens, &tally);
    }
    try testing.expect(tally.matched > 0);
    try testing.expect(tally.terminal_unconsumed > 0);
    try testing.expect(tally.no_match > 0);
    try testing.expect(tally.relaxed_match > 0);
    try testing.expect(tally.id_hit > 0);
    try testing.expect(tally.comment_kind_hit > 0);
    try testing.expect(tally.capture_separator > 0);
    try testing.expect(tally.capture_suffix_set > 0);
    try testing.expect(tally.capture_divergence > 0);
}
