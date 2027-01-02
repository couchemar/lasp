const std = @import("std");
const testing = std.testing;
const helpers = @import("engine_test_helpers.zig");
const charParse = helpers.charParse;
const countParse = helpers.countParse;
const doc_fn_grammar = helpers.doc_fn_grammar;
const doc_select_grammar = helpers.doc_select_grammar;
const doc_select_lines = helpers.doc_select_lines;
const doc_table_grammar = helpers.doc_table_grammar;
const expectCharEvent = helpers.expectCharEvent;
const expectSameSelection = helpers.expectSameSelection;
const gen = helpers.gen;
const minish = helpers.minish;
const namedCommentBytes = helpers.namedCommentBytes;
const parseGrammar = helpers.parseGrammar;
const tv = helpers.tv;
const withoutLeadingTables = helpers.withoutLeadingTables;

test "comment kind element: zero weight in max and matched score, confidence 1.0 (Requirement 3.6)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try charParse(arena.allocator(), doc_fn_grammar, "/// d\npub fn f() {}\n", false, false);
    try testing.expectEqual(@as(usize, 1), r.events.len);
    try expectCharEvent(r.events[0], "doc_fn", 0, 14, 1, 0);
    try testing.expectEqual(@as(f32, 1.0), r.events[0].confidence);
}
test "named comment tokens stay invisible when no pattern names them (Requirement 3.2)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g =
        \\[keywords]
        \\function = ["fn", "pub"]
        \\[[patterns]]
        \\type = "two"
        \\sequence = ["pub", "fn", "$name:IDENTIFIER", "("]
        \\[comments.kinds]
        \\doc = ["///"]
    ;
    // A named comment inside the match does not break it.
    const r = try charParse(arena.allocator(), g, "pub fn\n/// d\nf(", false, false);
    try testing.expectEqual(@as(usize, 1), r.events.len);
    try testing.expectEqual(@as(usize, 1), r.events[0].captures.len);
    try testing.expectEqualStrings("f", r.events[0].captures[0].value);
}
test "comment run counters: one build per distinct key, one lookup per candidate and table, bounded text bytes (Requirement 7.3)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "/// one\n/// two\nfn a fn b\n\nfn c\n/// three\nfn d\n";
    const r = try countParse(a, doc_table_grammar, src, false);
    try testing.expectEqual(@as(usize, 4), r.candidates);
    // Both tables share (kind, join): one index, one pass of tokens.len.
    try testing.expectEqual(r.tokens, r.stats.index_visits);
    // One counted lookup per accepted candidate per table.
    try testing.expectEqual(@as(usize, 4 * 2), r.stats.lookup_count);
    // Each run's text is built once ("one\ntwo", "three").
    try testing.expectEqual(@as(usize, "one\ntwo".len + "three".len), r.stats.comment_run_bytes);
    const grammar = try parseGrammar(doc_table_grammar, a);
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, a, null);
    try testing.expect(r.stats.comment_run_bytes <= namedCommentBytes(tokens));
}
test "comment run counters: adversarial 10 000-line run and 10 000 matches on one line stay linear (Requirement 7.4)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = 10_000;
    var src: std.ArrayList(u8) = .empty;
    for (0..n) |_| try src.appendSlice(a, "/// x\n");
    for (0..n) |_| try src.appendSlice(a, "fn a ");
    const grammar_one =
        \\[keywords]
        \\function = ["fn"]
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER"]
        \\[[patterns.leading_comment]]
        \\kind = "doc"
        \\field = "doc"
        \\[comments.kinds]
        \\doc = ["///"]
    ;
    const r = try countParse(a, grammar_one, src.items, false);
    try testing.expectEqual(@as(usize, n), r.candidates);
    try testing.expectEqual(r.tokens, r.stats.index_visits);
    try testing.expectEqual(@as(usize, n), r.stats.lookup_count);
    // The 10 000-line text is built once: n bytes of "x" plus n - 1 joins.
    try testing.expectEqual(@as(usize, 2 * n - 1), r.stats.comment_run_bytes);
    try testing.expect(r.stats.comment_run_bytes <= n * "/// x".len);
}
test "balanced index counters: stack_ops counted and linear (Requirement 7.3)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const grammar =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["$n:IDENTIFIER"]
        \\position = "start"
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\suffix = "!?"
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    // Thousands of calls: each call pushes and pops its parenthesis once, so the
    // stack work is exactly 2 per call and doubles with the input.
    const calls_small: usize = 2000;
    const calls_large: usize = 4000;
    var small_src: std.ArrayList(u8) = .empty;
    for (0..calls_small) |_| try small_src.appendSlice(a, "f(a, b, c)\n");
    var large_src: std.ArrayList(u8) = .empty;
    for (0..calls_large) |_| try large_src.appendSlice(a, "f(a, b, c)\n");
    const small = try countParse(a, grammar, small_src.items, false);
    const large = try countParse(a, grammar, large_src.items, false);
    try testing.expectEqual(2 * calls_small, small.stats.index_stack_ops);
    try testing.expectEqual(2 * calls_large, large.stats.index_stack_ops);
    try testing.expect(large.stats.index_stack_ops <= 2 * large.tokens);
    // One build per parse, one lookup per candidate.
    try testing.expectEqual(small.tokens, small.stats.index_visits);
    try testing.expectEqual(large.tokens, large.stats.index_visits);
    try testing.expectEqual(calls_small, small.stats.lookup_count);
    try testing.expectEqual(calls_large, large.stats.lookup_count);
    try testing.expectEqual(2 * small.stats.index_stack_ops, large.stats.index_stack_ops);
}
// Feature: doc-comments, Property 4: doc tables never change which events are selected
test "property: removing every leading comment table leaves the event list unchanged (Requirement 4.6)" {
    try minish.check(testing.allocator, comptime gen.list(u8, gen.intRange(u8, 0, doc_select_lines.len - 1), 0, 16), struct {
        fn prop(picks: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var src: std.ArrayList(u8) = .empty;
            for (picks) |p| {
                try src.appendSlice(a, doc_select_lines[p]);
                try src.append(a, '\n');
            }
            const plain = try withoutLeadingTables(a, doc_select_grammar);
            for ([_]bool{ false, true }) |alts| {
                const with = try charParse(a, doc_select_grammar, src.items, false, alts);
                const without = try charParse(a, plain, src.items, false, alts);
                try expectSameSelection(with.events, without.events);
            }
        }
    }.prop, .{ .num_runs = 300 });
}
