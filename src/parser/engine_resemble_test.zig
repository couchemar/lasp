const std = @import("std");
const testing = std.testing;
const helpers = @import("engine_test_helpers.zig");
const charParse = helpers.charParse;
const compiler = helpers.compiler;
const events_mod = helpers.events_mod;
const expectCharEvent = helpers.expectCharEvent;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;
const parseGrammar = helpers.parseGrammar;
const tv = helpers.tv;

// --- grammar-projected-resemblance engine tests ---

test "parse: --resemble surfaces number resemblance alternative for hex-like token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "literal"
        \\sequence = ["hexlit"]
        \\
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number"]
        \\
        \\[tokens]
        \\hexlit = { choice = [{ text = "0x01" }, { text = "0b10" }] }
        \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "0x01 0b10 42";
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);
    try testing.expectEqual(@as(usize, 3), result.len);

    // Hex/bin literals (grammar-matched) carry an advisory `number` resemblance
    // alternative with a membership score below 1.0.
    const hex_ev = result[0];
    try testing.expectEqualStrings("literal", hex_ev.type_name);
    try testing.expectEqual(@as(usize, 1), hex_ev.alternatives.len);
    var saw_number_resemblance = false;
    for (hex_ev.alternatives) |alt| {
        if (std.mem.eql(u8, alt.type_name, "number") and alt.source == .resemblance) {
            saw_number_resemblance = true;
            try testing.expect(alt.confidence < 1.0);
        }
    }
    try testing.expect(saw_number_resemblance);

    // "42" is an exact number token and the `num` pattern licenses a primary;
    // the winner stays the grammar `num` event, and the number match also
    // appears as a full-membership resemblance alternative.
    const num_ev = result[2];
    try testing.expectEqualStrings("num", num_ev.type_name);
    var saw_exact_number = false;
    for (num_ev.alternatives) |alt| {
        if (std.mem.eql(u8, alt.type_name, "number") and alt.source == .resemblance and alt.confidence == 1.0) {
            saw_exact_number = true;
        }
    }
    try testing.expect(saw_exact_number);
}

test "parse: --resemble never changes the winner or adds unlicensed primaries" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "literal"
        \\sequence = ["hexlit"]
        \\
        \\[tokens]
        \\hexlit = { choice = [{ text = "0x01" }] }
        \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "0x01";
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

    const off = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    const on = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);

    // Same primary event.
    try testing.expectEqual(off.len, on.len);
    try testing.expectEqualStrings(off[0].type_name, on[0].type_name);
    try testing.expectEqual(off[0].start, on[0].start);
    try testing.expectEqual(off[0].end, on[0].end);
    try testing.expectApproxEqRel(off[0].confidence, on[0].confidence, 0.001);
    // Resemblance only adds alternatives.
    try testing.expectEqual(@as(usize, 0), off[0].alternatives.len);
    try testing.expect(on[0].alternatives.len > 0);
}

test "parse: resemblance requires a char-class axis" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident"]
        \\
        \\[tokens]
        \\ident =  { match = [{ one_of = "a-z" }, { zero_or_more = "a-z" }] }
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "abc";
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(usize, 1), result[0].alternatives.len);
    try testing.expect(result[0].alternatives[0].source == .resemblance);
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].alternatives[0].confidence, 0.001);
}

// Feature: grammar-projected-resemblance, Property 5/6/8/10
// P5: resemblance confidence == membership score, never exceeds 1.0, and a
//      resemblance candidate is never the winner when a grammar candidate exists.
// P6: the set of primary event types under --resemble equals the flag-off set.
// P8: output is a deterministic function of bytes+grammar under the flag.
// P10: the augmentation is single-pass and bounded by the token count.
test "property: resemblance bounded, no fabricated structure, deterministic, linear" {
    const source_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .custom, .custom_chars = "0123456789abcdefx " });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const grammar_source =
                \\[[patterns]]
                \\type = "t"
                \\sequence = ["hex", "hex"]
                \\
                \\[tokens]
                \\hex =  { match = [{ one_of = "0-9a-fA-FxX" }, { zero_or_more = "0-9a-fA-FxX" }] }
                \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
            ;
            const grammar = try parseGrammar(grammar_source, alloc);
            const automaton = try compiler.compile(grammar.patterns, alloc);
            const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

            const off = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
            const on1 = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);
            const on2 = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);

            // P8: determinism under the flag.
            try testing.expectEqual(on1.len, on2.len);
            for (on1, on2) |a, b| {
                try testing.expectEqualStrings(a.type_name, b.type_name);
                try testing.expectEqual(a.start, b.start);
                try testing.expectEqual(a.end, b.end);
            }

            // P6: identical primary structure vs flag-off.
            try testing.expectEqual(off.len, on1.len);
            for (off, on1) |a, b| {
                try testing.expectEqualStrings(a.type_name, b.type_name);
                try testing.expectEqual(a.start, b.start);
                try testing.expectEqual(a.end, b.end);
                try testing.expectApproxEqRel(a.confidence, b.confidence, 0.001);
            }

            // P5/P10: alternatives are resemblance-sourced, bounded, and at most
            // one per overlapping token (so ≤ token count overall).
            var total_alts: usize = 0;
            for (on1) |ev| {
                for (ev.alternatives) |alt| {
                    try testing.expect(alt.source == .resemblance);
                    try testing.expect(alt.confidence <= 1.0);
                    total_alts += 1;
                }
            }
            try testing.expect(total_alts <= tokens.len);
        }
    }.prop, .{ .num_runs = 100 });
}
test "characterize: --resemble alternatives across several regions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar_source =
        \\[[patterns]]
        \\type = "literal"
        \\sequence = ["hexlit"]
        \\
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number"]
        \\
        \\[tokens]
        \\hexlit = { choice = [{ text = "0x01" }, { text = "0b10" }, { text = "0x02" }, { text = "0x03" }] }
        \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
    ;
    const run = try charParse(alloc, grammar_source, "0x01 0b10 42\n0x02\n\n0x03 7 0x01", true, true);
    try testing.expectEqual(@as(usize, 7), run.events.len);
    const Exp = struct { type_name: []const u8, start: usize, end: usize, line: usize, col: usize, alt_conf: f32 };
    const expected = [_]Exp{
        .{ .type_name = "literal", .start = 0, .end = 4, .line = 1, .col = 0, .alt_conf = 0.8333 },
        .{ .type_name = "literal", .start = 5, .end = 9, .line = 1, .col = 5, .alt_conf = 0.8333 },
        .{ .type_name = "num", .start = 10, .end = 12, .line = 1, .col = 10, .alt_conf = 1.0 },
        .{ .type_name = "literal", .start = 13, .end = 17, .line = 2, .col = 0, .alt_conf = 0.8333 },
        .{ .type_name = "literal", .start = 19, .end = 23, .line = 4, .col = 0, .alt_conf = 0.8333 },
        .{ .type_name = "num", .start = 24, .end = 25, .line = 4, .col = 5, .alt_conf = 1.0 },
        .{ .type_name = "literal", .start = 26, .end = 30, .line = 4, .col = 7, .alt_conf = 0.8333 },
    };
    for (expected, 0..) |x, k| {
        const ev = run.events[k];
        try expectCharEvent(ev, x.type_name, x.start, x.end, x.line, x.col);
        try testing.expectEqual(@as(f32, 1.0), ev.confidence);
        try testing.expectEqual(@as(usize, 1), ev.alternatives.len);
        try testing.expectEqualStrings("number", ev.alternatives[0].type_name);
        try testing.expectEqual(events_mod.CandidateSource.resemblance, ev.alternatives[0].source);
        try testing.expectApproxEqAbs(x.alt_conf, ev.alternatives[0].confidence, 0.0001);
    }
}
