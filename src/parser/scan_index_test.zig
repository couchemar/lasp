const std = @import("std");
const testing = std.testing;

const loader = @import("../grammar/loader.zig");
const minish = @import("minish");
const scan_index = @import("scan_index.zig");
const scan_ref = @import("scan_reference_test_helpers.zig");
const tokenizer = @import("tokenizer.zig");

const presetComments = @import("../grammar/preset_comments_test_helpers.zig").presetComments;

fn presetTokens(a: std.mem.Allocator, source: []const u8, kt: ?[]const []const u8, comments: tokenizer.CommentConfig) ![]tokenizer.Token {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const preset = try tv.loadPreset(aa, "c_family", &diag);
    const toks = try tv.tokenize(source, &preset, kt, comments, aa, null);
    return a.dupe(tokenizer.Token, toks);
}
const ta = @import("../grammar/toml_access.zig");
const tv = @import("../grammar/token_vocab.zig");
const gen = minish.gen;

const Token = tokenizer.Token;

fn tokensFrom(source: []const u8, allocator: std.mem.Allocator) ![]Token {
    return try presetTokens(allocator, source, null, presetComments());
}

// Feature: unclosed-extents, Property 1: Scan_Index equals the reference scans
test "property: scan index equals the reference scans" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        []const u8,
        gen.intRange(u8, 0, 255),
        gen.intRange(u8, 0, 255),
        gen.string(.{ .min_len = 0, .max_len = 32, .charset = .custom, .custom_chars = "ab {}[],.\n" }),
    );
    try minish.check(testing.allocator, tuple_gen, struct {
        const balanced_keys = [_]scan_index.BalancedKey{
            .{ .open = "{", .close = "}", .separator = "," },
            .{ .open = "{", .close = "}", .separator = null },
            .{ .open = "[", .close = "]", .separator = "," },
            .{ .open = "{", .close = "{", .separator = "," },
            .{ .open = ",", .close = ",", .separator = null },
            .{ .open = "a", .close = "a", .separator = "b" },
            .{ .open = "a", .close = "b", .separator = "," },
        };
        const terminator_keys = [_]scan_index.TerminatorKey{
            .{ .terminator = ".", .at_column = null },
            .{ .terminator = ".", .at_column = 0 },
            .{ .terminator = ".", .at_column = 3 },
            .{ .terminator = "a", .at_column = null },
        };

        fn prop(vals: struct { u8, u8, []const u8 }) !void {
            const source = vals[2];
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const tokens = try tokensFrom(source, a);
            const search_from: usize = @as(usize, vals[0]) % (tokens.len + 1);
            const bkey = balanced_keys[vals[1] % balanced_keys.len];
            const idx = try scan_index.buildBalanced(a, tokens, source, bkey);
            const got = idx.scan(search_from, tokens);
            const want = scan_ref.balancedScan(tokens, source, search_from, bkey.open, bkey.close, bkey.separator);
            try testing.expectEqual(want.found_open, got.found_open);
            try testing.expectEqual(want.closed, got.closed);
            try testing.expectEqual(want.close_end, got.close_end);
            try testing.expectEqual(want.separators, got.separators);
            try testing.expectEqual(want.saw_content, got.saw_content);
            // Count value and extent end derive from the same index facts.
            if (bkey.separator) |sep| {
                const spec: loader.CountSpec = .{ .field = "n", .open = bkey.open, .close = bkey.close, .separator = sep };
                const want_count = scan_ref.countRegionScan(tokens, source, search_from, spec).count;
                const got_count: u32 = if (!got.saw_content) 0 else got.separators + 1;
                try testing.expectEqual(want_count, got_count);
            }
            const ext: loader.ExtentSpec = .{ .field = "e", .mode = .{ .balanced = .{ .open = bkey.open, .close = bkey.close } } };
            try testing.expectEqual(scan_ref.computeExtent(ext, tokens, source, search_from), got.close_end);
            const tkey = terminator_keys[vals[1] % terminator_keys.len];
            const tidx = try scan_index.buildTerminator(a, tokens, source, tkey);
            const want_end = scan_ref.terminatorScan(tokens, source, search_from, tkey.terminator, tkey.at_column);
            try testing.expectEqual(want_end, tidx.scan(search_from, tokens));
            const term_ext: loader.ExtentSpec = .{ .field = "e", .mode = .{ .terminator = .{ .terminator = tkey.terminator, .at_column = tkey.at_column } } };
            try testing.expectEqual(scan_ref.computeExtent(term_ext, tokens, source, search_from), tidx.scan(search_from, tokens));
        }
    }.prop, .{ .num_runs = 300 });
}

test "scan index: open == close pairs occurrences" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "a { b { c } d }";
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "{", .close = "}", .separator = null });
    const r = idx.scan(0, tokens);
    try testing.expect(r.found_open);
    try testing.expect(r.closed);
    try testing.expectEqual(@as(usize, source.len), r.close_end);
}

test "scan index: a stray close before the first open is ignored" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "} a { b }";
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "{", .close = "}", .separator = null });
    const r = idx.scan(0, tokens);
    try testing.expect(r.found_open);
    try testing.expect(r.closed);
    try testing.expectEqual(@as(usize, source.len), r.close_end);
}

test "scan index: an unclosed open stays unclosed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "a { b";
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "{", .close = "}", .separator = null });
    const r = idx.scan(0, tokens);
    try testing.expect(r.found_open);
    try testing.expect(!r.closed);
    try testing.expectEqual(@as(usize, source.len), r.close_end);
}
