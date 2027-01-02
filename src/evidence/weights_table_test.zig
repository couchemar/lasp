const calibration = @import("calibration.zig");
const grammar_model = @import("../grammar/grammar_model.zig");
const minish = @import("minish");
const shape = @import("shape.zig");
const specificity = @import("specificity.zig");
const std = @import("std");
const token_vocab = @import("../grammar/token_vocab.zig");
const weights_table = @import("weights_table.zig");
const empty_vocab: token_vocab.Vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} };
const testing = std.testing;

const gen = minish.gen;
const Entry = calibration.Entry;
const WeightsTable = weights_table.WeightsTable;

fn emptyCalibration(entries: []const Entry) calibration.Calibration {
    return .{
        .grammar_dir = "grammars",
        .labeled_files = 3,
        .languages = &.{ .{ .language = "bash", .lines = 4 }, .{ .language = "c++ \"x\"", .lines = 9 } },
        .skipped = &.{ .{ .file = "a\\b.txt", .reason = .unlabeled }, .{ .file = "c.erl", .reason = .ambiguous } },
        .skipped_grammars = &.{.{ .grammar = "g.toml", .reason = .no_language }},
        .no_other_language = &.{"p.toml"},
        .entries = entries,
    };
}

fn render(allocator: std.mem.Allocator, table: calibration.Calibration) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    try weights_table.writeTable(&aw.writer, table);
    return aw.toOwnedSlice();
}

fn sampleEntry(grammar: []const u8, hash: []const u8, index: u32, weight: ?f32) Entry {
    return .{
        .grammar = grammar,
        .grammar_hash = hash,
        .pattern = index,
        .type_name = "call",
        .category = .generic,
        .n_fire_own = 3,
        .n_fire_other = 2,
        .lines_other = 5,
        .weight = weight,
    };
}

const generic_pattern = grammar_model.Pattern{
    .type_name = "call",
    .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "n", .position = 0 } } }},
    .captures = &.{},
};

const word_pattern = grammar_model.Pattern{
    .type_name = "kw",
    .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
    .captures = &.{},
};

test "writeTable: exact bytes for a small table" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const out = try render(arena.allocator(), emptyCalibration(&.{
        sampleEntry("g.toml", "00000000000000ff", 0, 0.38685),
        sampleEntry("g.toml", "00000000000000ff", 1, null),
    }));
    try testing.expectEqualStrings(
        \\[meta]
        \\format = 1
        \\grammar_dir = "grammars"
        \\labeled_files = 3
        \\skipped = [ { file = "a\\b.txt", reason = "unlabeled" }, { file = "c.erl", reason = "ambiguous" } ]
        \\skipped_grammars = [ { grammar = "g.toml", reason = "no_language" } ]
        \\no_other_language = [ "p.toml" ]
        \\[meta.lines]
        \\bash = 4
        \\"c++ \"x\"" = 9
        \\[[pattern]]
        \\grammar = "g.toml"
        \\grammar_hash = "00000000000000ff"
        \\pattern = 0
        \\type = "call"
        \\category = "generic"
        \\n_fire_own = 3
        \\n_fire_other = 2
        \\lines_other = 5
        \\weight = 0.3869
        \\[[pattern]]
        \\grammar = "g.toml"
        \\grammar_hash = "00000000000000ff"
        \\pattern = 1
        \\type = "call"
        \\category = "generic"
        \\n_fire_own = 3
        \\n_fire_other = 2
        \\lines_other = 5
        \\
    , out);
}

test "writeTomlString: quote, backslash, newline, DEL and control bytes" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try weights_table.writeTomlString(&aw.writer, "a\"b\\c\nd\x7f\x01\t");
    try testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\u007F\\u0001\\t\"", aw.written());
}

fn expectLoadError(expected: anyerror, key: []const u8, bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: weights_table.Diagnostic = .{};
    try testing.expectError(expected, WeightsTable.load(arena.allocator(), bytes, &diag));
    try testing.expectEqualStrings(key, diag.path());
}

const valid_entry =
    \\[[pattern]]
    \\grammar = "g.toml"
    \\grammar_hash = "00000000000000ff"
    \\pattern = 0
    \\type = "call"
    \\category = "generic"
    \\n_fire_own = 1
    \\n_fire_other = 1
    \\lines_other = 2
    \\
;

test "load: validation errors name the key" {
    const meta1 = "[meta]\nformat = 1\n";
    try expectLoadError(error.MissingKey, "meta", "[[pattern]]\n");
    try expectLoadError(error.MissingKey, "meta.format", "[meta]\n");
    try expectLoadError(error.UnsupportedFormat, "meta.format", "[meta]\nformat = 2\n");
    try expectLoadError(error.WrongValueType, "meta.format", "[meta]\nformat = \"1\"\n");
    try expectLoadError(error.WeightOutOfRange, "pattern[0].weight", meta1 ++ valid_entry ++ "weight = 1.5\n");
    try expectLoadError(error.WeightOutOfRange, "pattern[0].weight", meta1 ++ valid_entry ++ "weight = -0.1\n");
    try expectLoadError(error.MissingKey, "pattern[0].grammar_hash", meta1 ++ "[[pattern]]\ngrammar = \"g\"\n");
    try expectLoadError(error.WrongValueType, "pattern[1].pattern", meta1 ++ valid_entry ++ "[[pattern]]\ngrammar = \"g\"\ngrammar_hash = \"h\"\ntype = \"t\"\ncategory = \"word\"\npattern = \"x\"\n");
    try expectLoadError(error.UnknownCategory, "pattern[0].category", meta1 ++ "[[pattern]]\ngrammar = \"g\"\ngrammar_hash = \"h\"\ntype = \"t\"\ncategory = \"nope\"\n");
    try expectLoadError(error.InvalidToml, "", "not toml [");
}

test "load: a table without patterns has no entries" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: weights_table.Diagnostic = .{};
    const t = try WeightsTable.load(arena.allocator(), "[meta]\nformat = 1\n", &diag);
    try testing.expectEqual(@as(usize, 0), t.entries.len);
}

test "effective: measured weight, stale hash and unseen fall back to the shape category" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var hex_buf: [16]u8 = undefined;
    const fresh_hex = try a.dupe(u8, specificity.hashHex(0xabc, &hex_buf));
    const table = WeightsTable{ .entries = &.{
        sampleEntry("fresh.toml", fresh_hex, 0, 0.25),
        sampleEntry("fresh.toml", fresh_hex, 1, null),
        sampleEntry("old.toml", "0000000000000001", 0, 0.25),
    } };
    const fresh = specificity.GrammarRef{ .identity = "fresh.toml", .hash = 0xabc };
    const old = specificity.GrammarRef{ .identity = "old.toml", .hash = 0xabc };
    const other = specificity.GrammarRef{ .identity = "none.toml", .hash = 0xabc };
    try testing.expectEqual(@as(f32, 0.25), table.effective(fresh, 0, generic_pattern, &empty_vocab));
    try testing.expectEqual(@as(f32, 1.0), table.effective(fresh, 1, word_pattern, &empty_vocab));
    try testing.expectEqual(@as(f32, 0.0), table.effective(fresh, 7, generic_pattern, &empty_vocab));
    try testing.expectEqual(@as(f32, 1.0), table.effective(old, 0, word_pattern, &empty_vocab));
    try testing.expectEqual(@as(f32, 0.0), table.effective(other, 0, generic_pattern, &empty_vocab));
    const stale = try table.staleGrammars(testing.allocator, &.{ fresh, old, other });
    defer testing.allocator.free(stale);
    try testing.expectEqual(@as(usize, 1), stale.len);
    try testing.expectEqualStrings("old.toml", stale[0]);
}

const name_chars = "ab\"\\ ._-\t";

fn randomName(rnd: std.Random, allocator: std.mem.Allocator) ![]const u8 {
    const buf = try allocator.alloc(u8, rnd.intRangeAtMost(usize, 1, 6));
    for (buf) |*c| c.* = name_chars[rnd.uintLessThan(usize, name_chars.len)];
    return buf;
}

// Feature: pattern-specificity, Property 5: Table round trip and effective weight
test "property: table round trip and effective weight" {
    const seed_gen = comptime gen.intRange(u32, 0, 1_000_000);
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const grammar_hash: u64 = rnd.int(u64);
            var hex_buf: [16]u8 = undefined;
            const fresh_hex = specificity.hashHex(grammar_hash, &hex_buf);
            const stale_hex = "ffffffffffffffff";
            const count = rnd.intRangeAtMost(usize, 0, 5);
            const entries = try a.alloc(Entry, count);
            const name = try randomName(rnd, a);
            for (entries, 0..) |*e, i| {
                const weighted = rnd.boolean();
                const category: shape.ShapeCategory = @enumFromInt(rnd.uintLessThan(u8, 5));
                e.* = .{
                    .grammar = name,
                    .grammar_hash = try a.dupe(u8, if (rnd.boolean()) fresh_hex else stale_hex),
                    .pattern = @intCast(i),
                    .type_name = try randomName(rnd, a),
                    .category = category,
                    .n_fire_own = rnd.int(u16),
                    .n_fire_other = rnd.int(u16),
                    .lines_other = rnd.int(u32),
                    .weight = if (weighted) @as(f32, @floatFromInt(rnd.intRangeAtMost(u32, 0, 10000))) / 10000.0 else null,
                };
            }
            const text = try render(a, emptyCalibration(entries));
            var diag: weights_table.Diagnostic = .{};
            const loaded = try WeightsTable.load(a, text, &diag);
            try testing.expectEqual(entries.len, loaded.entries.len);
            for (entries, loaded.entries) |want, got| {
                try testing.expectEqualStrings(want.grammar, got.grammar);
                try testing.expectEqualStrings(want.grammar_hash, got.grammar_hash);
                try testing.expectEqualStrings(want.type_name, got.type_name);
                try testing.expectEqual(want.pattern, got.pattern);
                try testing.expectEqual(want.category, got.category);
                try testing.expectEqual(want.n_fire_own, got.n_fire_own);
                try testing.expectEqual(want.n_fire_other, got.n_fire_other);
                try testing.expectEqual(want.lines_other, got.lines_other);
                try testing.expectEqual(want.weight == null, got.weight == null);
                if (want.weight) |w| try testing.expectEqual(@round(w * 10000.0), @round(got.weight.? * 10000.0));
            }
            const ref = specificity.GrammarRef{ .identity = name, .hash = grammar_hash };
            for (entries, 0..) |e, i| {
                const got = loaded.effective(ref, @intCast(i), generic_pattern, &empty_vocab);
                const fresh = std.mem.eql(u8, e.grammar_hash, fresh_hex);
                if (fresh and e.weight != null) {
                    try testing.expectEqual(@round(e.weight.? * 10000.0), @round(got * 10000.0));
                } else {
                    try testing.expectEqual(shape.fallbackWeight(shape.shapeCategory(generic_pattern, &empty_vocab)), got);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}
