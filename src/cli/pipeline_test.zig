const std = @import("std");
const testing = std.testing;
const engine = @import("../parser/engine.zig");
const grammar_set = @import("grammar_set.zig");
const minish = @import("minish");
const pipeline_mod = @import("pipeline.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const tv = @import("../grammar/token_vocab.zig");

const LoadedGrammar = grammar_set.LoadedGrammar;
const Token = tokenizer.Token;
const gen = minish.gen;
const parseEvents = pipeline_mod.parseEvents;
const sortDirPaths = pipeline_mod.sortDirPaths;

test "parseEvents equals the inline query sequence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const grammar_compiler = @import("../grammar/compiler.zig");
    const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
    const grammar_source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["$callee:IDENTIFIER", "("]
        \\
    ;
    const grammar = try parseGrammar(grammar_source, a);
    const automaton = try grammar_compiler.compile(grammar.patterns, a);
    const lg: LoadedGrammar = .{ .name = "t", .grammar = grammar, .automaton = automaton, .hash = 0 };
    const src = "fn add(a) {}\nfn sub(b) { add(b) }\n";

    const preset = pipeline_mod.loadBuiltinPreset(a);
    const got = try parseEvents(a, lg, src, .{});

    const tokens = try tv.tokenize(src, &preset.vocabulary, grammar.keyword_table, grammar.comments, a, null);
    const want = try engine.parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .min_confidence = grammar.min_confidence, .resemble = false, .collect_alternatives = false }, a);

    try std.testing.expect(want.len > 0);
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try std.testing.expectEqualStrings(w.type_name, g.type_name);
        try std.testing.expectEqual(w.start, g.start);
        try std.testing.expectEqual(w.end, g.end);
        try std.testing.expectEqual(w.line, g.line);
        try std.testing.expectEqual(w.confidence, g.confidence);
        try std.testing.expectEqual(w.captures.len, g.captures.len);
        for (w.captures, g.captures) |wc, gc| try std.testing.expectEqualStrings(wc.value, gc.value);
    }
}
test "sortDirPaths sorts a reversed list in byte order" {
    var paths = [_][]const u8{ "d", "c", "b", "a" };
    sortDirPaths(&paths);
    try std.testing.expectEqualSlices([]const u8, &.{ "a", "b", "c", "d" }, &paths);
}
test "sortDirPaths sorts the dir_order names in byte order" {
    var paths = [_][]const u8{ "b.erl", "a/x.erl", "Z.erl", "a.erl", "a-b/x.erl" };
    sortDirPaths(&paths);
    const expected = [_][]const u8{ "Z.erl", "a-b/x.erl", "a.erl", "a/x.erl", "b.erl" };
    try std.testing.expectEqualSlices([]const u8, &expected, &paths);
}
test "sortDirPaths pins the D1 byte-order example" {
    var paths = [_][]const u8{ "a/x.erl", "a.erl", "a-b/x.erl" };
    sortDirPaths(&paths);
    try std.testing.expectEqualSlices([]const u8, &.{ "a-b/x.erl", "a.erl", "a/x.erl" }, &paths);
}
test "sortDirPaths keeps an empty list and a single path" {
    var none = [_][]const u8{};
    sortDirPaths(&none);
    try std.testing.expectEqual(@as(usize, 0), none.len);
    var one = [_][]const u8{"only.erl"};
    sortDirPaths(&one);
    try std.testing.expectEqualSlices([]const u8, &.{"only.erl"}, &one);
}
test "fileBasename of a walker path equals the walker basename" {
    try std.testing.expectEqualStrings("c.erl", grammar_set.fileBasename("sub/c.erl"));
    try std.testing.expectEqualStrings("a.erl", grammar_set.fileBasename("a.erl"));
}
test "property: sortDirPaths returns a sorted permutation, whatever the input order" {
    const t = gen.string(.{ .min_len = 0, .max_len = 40, .charset = .custom, .custom_chars = "ab-./Z," });
    try minish.check(std.testing.allocator, t, struct {
        fn prop(data: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            // `,` separates the generated paths.
            var list: std.ArrayList([]const u8) = .empty;
            var it = std.mem.splitScalar(u8, data, ',');
            while (it.next()) |p| try list.append(a, p);
            const original = try a.dupe([]const u8, list.items);
            const reversed = try a.dupe([]const u8, list.items);
            std.mem.reverse([]const u8, reversed);
            sortDirPaths(list.items);
            sortDirPaths(reversed);
            // Non-decreasing under byte order.
            for (list.items[1..], 0..) |p, i| {
                try std.testing.expect(!std.mem.lessThan(u8, p, list.items[i]));
            }
            // Same result from a differently ordered copy.
            try std.testing.expectEqual(list.items.len, reversed.len);
            for (list.items, reversed) |x, y| try std.testing.expectEqualStrings(x, y);
            // Every input path is still present (same length, same members).
            try std.testing.expectEqual(original.len, list.items.len);
            for (original) |o| {
                var found = false;
                for (list.items) |p| {
                    if (std.mem.eql(u8, o, p)) found = true;
                }
                try std.testing.expect(found);
            }
        }
    }.prop, .{ .num_runs = 100 });
}
