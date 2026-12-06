const std = @import("std");
const testing = std.testing;
const compiler = @import("../grammar/compiler.zig");
const engine = @import("engine.zig");
const events_mod = @import("events.zig");
const loader = @import("../grammar/loader.zig");
const minish = @import("minish");
const tokenizer = @import("tokenizer.zig");
const gen = minish.gen;
const StructuralEvent = events_mod.StructuralEvent;
/// Parses `source` with the grammar text, the way `pipeline.parseEvents` does.
fn runGrammar(alloc: std.mem.Allocator, grammar_source: []const u8, source: []const u8, alternatives: bool, resemble: bool) ![]const StructuralEvent {
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = if (grammar.tokens) |vocab|
        try tokenizer.tokenizeWithVocab(source, vocab, grammar.keyword_table, grammar.comments, alloc)
    else
        try tokenizer.tokenize(source, grammar.keyword_table, grammar.comments, alloc);
    return engine.parse(.{
        .automaton = automaton,
        .tokens = tokens,
        .source = source,
        .patterns = grammar.patterns,
        .vocab = grammar.tokens,
        .blocks = grammar.blocks,
        .weights = grammar.weights,
        .resemble = resemble,
        .collect_alternatives = alternatives or resemble,
    }, alloc);
}
const grammar_union =
    \\[keywords]
    \\decl = ["fn", "use"]
    \\
    \\[[patterns]]
    \\type = "decl"
    \\sequence = ["fn", "$name:IDENTIFIER"]
    \\
    \\[[patterns]]
    \\type = "decl"
    \\sequence = ["fn", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["use", "$callee:IDENTIFIER"]
;
// Feature: pattern-provenance, Property 1: Pattern_Index names the matching pattern
test "property: pattern_index is the index of the pattern anchored by the keyword" {
    const g = comptime gen.intRange(u16, 0, 1023);
    try minish.check(testing.allocator, g, struct {
        fn prop(v: u16) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const k: usize = 2 + v % 5;
            const shared_mask: u16 = (v / 5) % 32;
            const target: usize = (v / 160) % k;
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(a, "[keywords]\nkw = [");
            for (0..k) |i| try text.print(a, "{s}\"w{d}\"", .{ if (i == 0) "" else ", ", i });
            try text.appendSlice(a, "]\n");
            for (0..k) |i| {
                const shared = (shared_mask >> @intCast(i)) & 1 == 1;
                if (shared) {
                    try text.print(a, "\n[[patterns]]\ntype = \"shared\"\nsequence = [\"w{d}\", \"$name:IDENTIFIER\"]\n", .{i});
                } else {
                    try text.print(a, "\n[[patterns]]\ntype = \"t{d}\"\nsequence = [\"w{d}\", \"$name:IDENTIFIER\"]\n", .{ i, i });
                }
            }
            const source = try std.fmt.allocPrint(a, "w{d} nm", .{target});
            const found = try runGrammar(a, text.items, source, false, false);
            try testing.expectEqual(@as(usize, 1), found.len);
            try testing.expectEqual(@as(u32, @intCast(target)), found[0].pattern_index);
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: pattern-provenance, Req 1.5: the compiler keeps [[patterns]] file order.
test "compiler: terminal events index the patterns in file order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const grammar = try loader.parseGrammar(
        \\[keywords]
        \\kw = ["x", "y", "z"]
        \\
        \\[[patterns]]
        \\type = "t0"
        \\sequence = ["x", "$n:IDENTIFIER"]
        \\
        \\[[patterns]]
        \\type = "t1"
        \\sequence = ["y", "$n:IDENTIFIER"]
        \\
        \\[[patterns]]
        \\type = "t2"
        \\sequence = ["z", "$n:IDENTIFIER"]
    , a);
    const automaton = try compiler.compile(grammar.patterns, a);
    var seen: usize = 0;
    for (automaton.states) |state| {
        for (state.events) |info| {
            const want = try std.fmt.allocPrint(a, "t{d}", .{info.pattern_index});
            try testing.expectEqualStrings(want, info.type_name);
            try testing.expectEqualStrings(grammar.patterns[info.pattern_index].type_name, info.type_name);
            seen += 1;
        }
    }
    try testing.expectEqual(@as(usize, 3), seen);
}
test "parse: a same-type union reports the winning pattern and the loser as alternative" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const found = try runGrammar(a, grammar_union, "fn alpha (\nfn beta ;\nuse gamma\n", true, false);
    try testing.expectEqual(@as(usize, 3), found.len);
    try testing.expectEqual(@as(u32, 1), found[0].pattern_index);
    try testing.expectEqual(@as(usize, 1), found[0].alternatives.len);
    try testing.expectEqual(@as(?u32, 0), found[0].alternatives[0].pattern_index);
    try testing.expectEqual(@as(u32, 0), found[1].pattern_index);
    try testing.expectEqual(@as(u32, 2), found[2].pattern_index);
}
test "parse: a partial event carries the index of the pattern whose prefix matched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const found = try runGrammar(a,
        \\[keywords]
        \\kw = ["use", "fn"]
        \\
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["use", "$callee:IDENTIFIER"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "(", "x"]
    , "fn add(", false, false);
    try testing.expectEqual(@as(usize, 1), found.len);
    try testing.expect(found[0].partial);
    try testing.expectEqual(@as(u32, 1), found[0].pattern_index);
}
const grammar_resemble =
    \\[language]
    \\name = "zig"
    \\
    \\[[patterns]]
    \\type = "literal"
    \\sequence = ["hexlit"]
    \\
    \\[[patterns]]
    \\type = "num"
    \\sequence = ["number"]
    \\
    \\[tokens]
    \\hexlit = { literal_set = ["0x01", "0b10"] }
    \\number = { char_class_run = { start = "0-9", continue = "0-9" } }
;
// Feature: pattern-provenance, Req 1.4 and 1.6: resemblance candidates carry
// the sentinel, appear only as alternatives without an index, and never win.
test "parse: resemblance alternatives carry no index and never win" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "0x01 0b10 42";
    const with = try runGrammar(a, grammar_resemble, source, false, true);
    const without = try runGrammar(a, grammar_resemble, source, false, false);
    try testing.expectEqual(without.len, with.len);
    var resemblance_seen: usize = 0;
    for (with, without) |w, wo| {
        try testing.expectEqual(wo.pattern_index, w.pattern_index);
        try testing.expectEqualStrings(wo.type_name, w.type_name);
        try testing.expect(w.pattern_index < 2);
        for (w.alternatives) |alt| {
            if (alt.source == .resemblance) {
                resemblance_seen += 1;
                try testing.expectEqual(@as(?u32, null), alt.pattern_index);
            }
        }
    }
    try testing.expect(resemblance_seen > 0);
}
