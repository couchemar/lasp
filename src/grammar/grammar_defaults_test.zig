const loader = @import("loader.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const testing = std.testing;
const token_vocab = @import("token_vocab.zig");
const toml_access = @import("toml_access.zig");

const minimal_pattern =
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["identifier", "("]
    \\
;

const Want = union(enum) {
    none,
    preset,
    number: f32,
    boolean: bool,
    string: []const u8,
};
const Expected = struct { table: []const u8, key: []const u8, want: Want };
const RowRef = struct { []const u8, []const u8 };

/// The literal default of every row that has one. A row that is in neither
/// this list nor `none_rows` fails the test by name.
const expected = [_]Expected{
    .{ .table = "weights", .key = "keyword", .want = .{ .number = 0.5 } },
    .{ .table = "weights", .key = "identifier", .want = .{ .number = 0.2 } },
    .{ .table = "weights", .key = "symbol", .want = .{ .number = 0.2 } },
    .{ .table = "weights", .key = "block", .want = .{ .number = 0.3 } },
    .{ .table = "weights", .key = "relaxed_keyword", .want = .{ .number = 0.1 } },
    .{ .table = "patterns", .key = "prior", .want = .{ .number = 1.0 } },
    .{ .table = "blocks", .key = "indentation", .want = .{ .boolean = false } },
    .{ .table = "patterns.embed", .key = "from", .want = .{ .string = "next_line" } },
    .{ .table = "patterns.leading_comment", .key = "join", .want = .{ .string = "\n" } },
    .{ .table = "patterns.count", .key = "nest", .want = .{ .string = "none" } },
    .{ .table = "patterns.extent", .key = "nest", .want = .{ .string = "none" } },
    .{ .table = "root", .key = "tokens", .want = .preset },
    .{ .table = "root", .key = "brackets", .want = .preset },
    .{ .table = "root", .key = "comments", .want = .preset },
    .{ .table = "comments", .key = "line", .want = .preset },
    .{ .table = "comments", .key = "block_open", .want = .preset },
    .{ .table = "comments", .key = "block_close", .want = .preset },
};

/// Rows whose default is none (absent, or required).
const none_rows = [_]RowRef{
    .{ "root", "language" },              .{ "root", "keywords" },                 .{ "root", "patterns" },
    .{ "root", "blocks" },                .{ "root", "weights" },                  .{ "language", "name" },
    .{ "language", "extensions" },        .{ "language", "role" },                 .{ "blocks", "open" },
    .{ "blocks", "close" },               .{ "comments", "kinds" },                .{ "patterns", "type" },
    .{ "patterns", "sequence" },          .{ "patterns", "capture" },              .{ "patterns", "count" },
    .{ "patterns", "extent" },            .{ "patterns", "embed" },                .{ "patterns", "leading_comment" },
    .{ "patterns", "position" },          .{ "patterns", "exclude" },              .{ "patterns", "not_preceded_by" },
    .{ "patterns", "constraints" },       .{ "patterns.capture", "field" },        .{ "patterns.capture", "separator" },
    .{ "patterns.capture", "suffix" },    .{ "patterns.count", "field" },          .{ "patterns.count", "open" },
    .{ "patterns.count", "close" },       .{ "patterns.count", "separator" },      .{ "patterns.constraints", "type" },
    .{ "patterns.constraints", "depth" }, .{ "patterns.constraints", "field" },    .{ "patterns.constraints", "values" },
    .{ "patterns.extent", "field" },      .{ "patterns.extent", "terminator" },    .{ "patterns.extent", "terminator_capture" },
    .{ "patterns.extent", "at_column" },  .{ "patterns.extent", "open" },          .{ "patterns.extent", "close" },
    .{ "patterns.embed", "label" },       .{ "patterns.leading_comment", "kind" }, .{ "patterns.leading_comment", "field" },
    .{ "brackets", "extends" },           .{ "brackets", "remove" },               .{ "brackets.pair", "open" },
    .{ "brackets.pair", "close" },
};

fn wantFor(table: []const u8, key: []const u8) ?Want {
    for (expected) |e| {
        if (std.mem.eql(u8, e.table, table) and std.mem.eql(u8, e.key, key)) return e.want;
    }
    for (none_rows) |n| {
        if (std.mem.eql(u8, n[0], table) and std.mem.eql(u8, n[1], key)) return .none;
    }
    return null;
}

fn defaultMatches(row: schema.KeyRow, want: Want) bool {
    return switch (want) {
        .none => row.default == .none,
        .preset => row.default == .preset,
        .number => |v| row.default == .number and row.default.number == v,
        .boolean => |v| row.default == .boolean and row.default.boolean == v,
        .string => |v| row.default == .string and std.mem.eql(u8, row.default.string, v),
    };
}

fn rowExists(table: []const u8, key: []const u8) bool {
    for (schema.tables) |t| {
        if (!std.mem.eql(u8, t.id, table)) continue;
        for (t.keys) |row| {
            if (std.mem.eql(u8, row.name, key)) return true;
        }
    }
    return false;
}

test "row defaults: every Schema_Table row has a pinned literal default" {
    for (schema.tables) |t| {
        for (t.keys) |row| {
            const want = wantFor(t.id, row.name) orelse {
                std.debug.print("row {s}.{s} has no expected default in grammar_defaults_test.zig\n", .{ t.id, row.name });
                return error.UnmappedRow;
            };
            if (!defaultMatches(row, want)) {
                std.debug.print("row {s}.{s}: default differs from the pinned literal\n", .{ t.id, row.name });
                return error.DefaultDiffers;
            }
        }
    }
    for (expected) |e| {
        if (!rowExists(e.table, e.key)) {
            std.debug.print("expectation {s}.{s} names no row\n", .{ e.table, e.key });
            return error.StaleExpectation;
        }
    }
    for (none_rows) |n| {
        if (!rowExists(n[0], n[1])) {
            std.debug.print("none_rows entry {s}.{s} names no row\n", .{ n[0], n[1] });
            return error.StaleExpectation;
        }
    }
}

test "row defaults: struct defaults and the loaded empty grammar equal the pinned literals" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try loader.parseGrammar(minimal_pattern, arena.allocator());
    const w = loader.EvidenceWeights{};
    try testing.expectEqual(@as(f32, 0.5), w.keyword);
    try testing.expectEqual(@as(f32, 0.2), w.identifier);
    try testing.expectEqual(@as(f32, 0.2), w.symbol);
    try testing.expectEqual(@as(f32, 0.3), w.block);
    try testing.expectEqual(@as(f32, 0.1), w.relaxed_keyword);
    try testing.expectEqual(w, g.weights);
    try testing.expectEqual(@as(f32, 1.0), (loader.Pattern{ .type_name = "t", .sequence = &.{}, .captures = &.{} }).prior);
    try testing.expectEqual(@as(f32, 1.0), g.patterns[0].prior);
    try testing.expectEqual(loader.EmbedFrom.next_line, (loader.EmbedSpec{}).from);
    try testing.expect(!(loader.BlockConfig{}).indentation);
    try testing.expect(!g.blocks.indentation);
    try testing.expect(g.blocks.open == null and g.blocks.close == null);
    try testing.expect(g.language == null and !g.prose_role);
    try testing.expectEqual(@as(usize, 0), g.extensions.len);
}

test "preset_rows: every listed key exists in the Preset text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try toml_access.parseDocument(a, token_vocab.preset_text);
    defer doc.deinit();
    const root = toml_access.Node.wrap(doc.root);
    var diag: toml_access.Diagnostic = .{};
    const r = toml_access.Reader{ .diag = &diag };
    for (schema.preset_rows) |entry| {
        const node = if (std.mem.eql(u8, entry.table, "root"))
            root
        else
            (try r.optTable(root, .{ .name = entry.table })) orelse {
                std.debug.print("Preset has no table {s} (listed key {s})\n", .{ entry.table, entry.key });
                return error.PresetKeyMissing;
            };
        if (!node.has(entry.key)) {
            std.debug.print("Preset has no key {s}.{s}\n", .{ entry.table, entry.key });
            return error.PresetKeyMissing;
        }
    }
}

test "preset_rows: the listing and the .preset defaults agree, both directions" {
    const row = schema.KeyRow{ .name = "k", .path = "[t] k", .kind = .string, .doc = "d" };
    var with_preset = row;
    with_preset.default = .preset;
    const plain = schema.Table{ .id = "t", .header = "[t]", .keys = &.{row} };
    const backed = schema.Table{ .id = "t", .header = "[t]", .keys = &.{with_preset} };
    const listing = [_]schema.PresetRow{.{ .table = "t", .key = "k" }};
    try testing.expectEqual(@as(?schema.Problem, null), schema.validateTablesListing(&.{plain}, &.{}));
    try testing.expectEqual(@as(?schema.Problem, null), schema.validateTablesListing(&.{backed}, &listing));
    // A .preset row that is not listed.
    const unlisted = schema.validateTablesListing(&.{backed}, &.{}) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.preset_listing_mismatch, unlisted.kind);
    // A listed row without a .preset default.
    const no_preset = schema.validateTablesListing(&.{plain}, &listing) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.preset_listing_mismatch, no_preset.kind);
    // A listed entry that names no row.
    const ghost = [_]schema.PresetRow{.{ .table = "t", .key = "missing" }};
    const missing = schema.validateTablesListing(&.{plain}, &ghost) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.preset_listing_mismatch, missing.kind);
    // The shipped schema passes against the shipped listing.
    try testing.expectEqual(@as(?schema.Problem, null), schema.validateTables(&schema.tables));
}

// Source: docs/grammar-dsl.md "Comments Section" (a present section states all it keeps; omitting it gives the Preset comment syntax).
test "comments: present section with block pair only has no line comments" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try loader.parseGrammar(
        \\[comments]
        \\block_open = "/*"
        \\block_close = "*/"
        \\
        \\
    ++ minimal_pattern, arena.allocator());
    try testing.expectEqual(@as(usize, 0), g.comments.line_prefixes.len);
    try testing.expectEqualStrings("/*", g.comments.block_open.?);
    try testing.expectEqualStrings("*/", g.comments.block_close.?);
    try testing.expectEqual(@as(usize, 0), g.comments.kinds.len);
}

test "comments: present section with kinds only has no line prefixes and no block pair" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try loader.parseGrammar(
        \\[comments.kinds]
        \\doc = ["///"]
        \\
        \\
    ++ minimal_pattern, arena.allocator());
    try testing.expectEqual(@as(usize, 0), g.comments.line_prefixes.len);
    try testing.expect(g.comments.block_open == null);
    try testing.expect(g.comments.block_close == null);
    try testing.expectEqual(@as(usize, 1), g.comments.kinds.len);
}

test "comments: empty [comments] section means no comment syntax" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try loader.parseGrammar(
        \\[comments]
        \\
        \\
    ++ minimal_pattern, arena.allocator());
    try testing.expectEqual(@as(usize, 0), g.comments.line_prefixes.len);
    try testing.expect(g.comments.block_open == null);
    try testing.expect(g.comments.block_close == null);
    try testing.expectEqual(@as(usize, 0), g.comments.kinds.len);
}

test "comments: absent section yields Preset comment syntax" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try loader.parseGrammar(minimal_pattern, arena.allocator());
    const preset = try loader.presetComments(arena.allocator());
    try testing.expectEqual(preset.line_prefixes.len, g.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", g.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", g.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", g.comments.block_open.?);
    try testing.expectEqualStrings("*/", g.comments.block_close.?);
}

// Merge laws, replayed on the real loader for every row of every section.
// The model laws are StatedKeyChangesOnlyItself (override sections),
// ReplaceSectionZeroesAbsentKeys (replace sections) and
// AbsentSectionYieldsDefaults (every section); see tests/alloy/grammar_schema.als.
const Stated = struct { key: []const u8, want: []const u8 };
const Sample = struct {
    table: []const u8,
    key: []const u8,
    /// The whole section text, header included.
    toml: []const u8,
    /// Every key the text states, with its effective value; the row's own key first.
    stated: []const Stated,
};
const samples = [_]Sample{
    .{ .table = "weights", .key = "keyword", .toml = "[weights]\nkeyword = 0.9\n", .stated = &.{.{ .key = "keyword", .want = "0.9" }} },
    .{ .table = "weights", .key = "identifier", .toml = "[weights]\nidentifier = 0.9\n", .stated = &.{.{ .key = "identifier", .want = "0.9" }} },
    .{ .table = "weights", .key = "symbol", .toml = "[weights]\nsymbol = 0.9\n", .stated = &.{.{ .key = "symbol", .want = "0.9" }} },
    .{ .table = "weights", .key = "block", .toml = "[weights]\nblock = 0.9\n", .stated = &.{.{ .key = "block", .want = "0.9" }} },
    .{ .table = "weights", .key = "relaxed_keyword", .toml = "[weights]\nrelaxed_keyword = 0.9\n", .stated = &.{.{ .key = "relaxed_keyword", .want = "0.9" }} },
    .{ .table = "blocks", .key = "open", .toml = "[blocks]\nopen = \"{\"\n", .stated = &.{.{ .key = "open", .want = "{" }} },
    .{ .table = "blocks", .key = "close", .toml = "[blocks]\nclose = \"}\"\n", .stated = &.{.{ .key = "close", .want = "}" }} },
    .{ .table = "blocks", .key = "indentation", .toml = "[blocks]\nindentation = true\n", .stated = &.{.{ .key = "indentation", .want = "true" }} },
    .{ .table = "language", .key = "name", .toml = "[language]\nname = \"x\"\n", .stated = &.{.{ .key = "name", .want = "x" }} },
    .{ .table = "language", .key = "extensions", .toml = "[language]\nextensions = [\".x\"]\n", .stated = &.{.{ .key = "extensions", .want = ".x" }} },
    .{ .table = "language", .key = "role", .toml = "[language]\nrole = \"prose\"\n", .stated = &.{.{ .key = "role", .want = "prose" }} },
    .{ .table = "comments", .key = "line", .toml = "[comments]\nline = [\"--\"]\n", .stated = &.{.{ .key = "line", .want = "--" }} },
    .{ .table = "comments", .key = "kinds", .toml = "[comments.kinds]\ndoc = [\"///\"]\n", .stated = &.{.{ .key = "kinds", .want = "1" }} },
    .{ .table = "comments", .key = "block_open", .toml = "[comments]\nblock_open = \"(*\"\nblock_close = \"*)\"\n", .stated = &.{ .{ .key = "block_open", .want = "(*" }, .{ .key = "block_close", .want = "*)" } } },
    .{ .table = "comments", .key = "block_close", .toml = "[comments]\nblock_open = \"(*\"\nblock_close = \"*)\"\n", .stated = &.{ .{ .key = "block_close", .want = "*)" }, .{ .key = "block_open", .want = "(*" } } },
};

fn sampleFor(table: []const u8, key: []const u8) ?Sample {
    for (samples) |s| {
        if (std.mem.eql(u8, s.table, table) and std.mem.eql(u8, s.key, key)) return s;
    }
    return null;
}

/// The effective value of row `key` of section `table` in `g`, as text.
fn effective(a: std.mem.Allocator, g: loader.Grammar, table: []const u8, key: []const u8) ![]const u8 {
    const eq = std.mem.eql;
    if (eq(u8, table, "weights")) {
        inline for (schema.weights.keys) |row| {
            if (eq(u8, key, row.name)) return std.fmt.allocPrint(a, "{d}", .{@field(g.weights, row.name)});
        }
    }
    if (eq(u8, table, "blocks")) {
        if (eq(u8, key, "open")) return g.blocks.open orelse "-";
        if (eq(u8, key, "close")) return g.blocks.close orelse "-";
        if (eq(u8, key, "indentation")) return if (g.blocks.indentation) "true" else "false";
    }
    if (eq(u8, table, "language")) {
        if (eq(u8, key, "name")) return g.language orelse "-";
        if (eq(u8, key, "extensions")) return std.mem.join(a, ",", g.extensions);
        if (eq(u8, key, "role")) return if (g.prose_role) "prose" else "-";
    }
    if (eq(u8, table, "comments")) {
        if (eq(u8, key, "line")) return std.mem.join(a, ",", g.comments.line_prefixes);
        if (eq(u8, key, "kinds")) return std.fmt.allocPrint(a, "{d}", .{g.comments.kinds.len});
        if (eq(u8, key, "block_open")) return g.comments.block_open orelse "-";
        if (eq(u8, key, "block_close")) return g.comments.block_close orelse "-";
    }
    std.debug.print("effective(): no reader for {s}.{s}\n", .{ table, key });
    return error.UnmappedRow;
}

/// The text `effective` gives for a row of this kind that nothing states in a present replace section.
fn absentText(kind: schema.ValueKind) []const u8 {
    return switch (kind) {
        .string, .boolean => "-",
        .string_array => "",
        .table, .table_array => "0",
        else => "?",
    };
}

fn sectionMerge(comptime id: []const u8) schema.Merge {
    return schema.get(schema.root, id).merge;
}

fn isStated(stated: []const Stated, key: []const u8) ?[]const u8 {
    for (stated) |s| {
        if (std.mem.eql(u8, s.key, key)) return s.want;
    }
    return null;
}

test "merge laws: override sections change only the stated key, replace sections zero the rest, absent yields defaults" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = try loader.parseGrammar(minimal_pattern, a);
    inline for (.{ schema.language, schema.blocks, schema.comments, schema.weights }) |table| {
        const merge = comptime sectionMerge(table.id);
        for (table.keys) |row| {
            const sample = sampleFor(table.id, row.name) orelse {
                std.debug.print("row {s}.{s} has no merge sample\n", .{ table.id, row.name });
                return error.UnmappedRow;
            };
            const text = try std.mem.concat(a, u8, &.{ sample.toml, "\n", minimal_pattern });
            const g = try loader.parseGrammar(text, a);
            for (table.keys) |other| {
                const got = try effective(a, g, table.id, other.name);
                if (isStated(sample.stated, other.name)) |want| {
                    try testing.expectEqualStrings(want, got);
                } else if (merge == .replace) {
                    // ReplaceSectionZeroesAbsentKeys: an unstated row takes its absent value, never its default.
                    try testing.expectEqualStrings(absentText(other.kind), got);
                } else {
                    // StatedKeyChangesOnlyItself: an unstated row keeps what an absent section gives it.
                    try testing.expectEqualStrings(try effective(a, base, table.id, other.name), got);
                }
            }
        }
    }
}

test "merge laws: [tokens] extends adds to the Preset, a declared section without extends replaces it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(schema.get(schema.root, "tokens").merge == .extend);
    const absent = try loader.parseGrammar(minimal_pattern, a);
    const extended = try loader.parseGrammar("[tokens]\nextends = \"c_family\"\nword = \"foo\"\n\n" ++ minimal_pattern, a);
    const replaced = try loader.parseGrammar("[tokens]\nword = \"foo\"\n\n" ++ minimal_pattern, a);
    try testing.expectEqual(absent.tokens.kinds.len + 1, extended.tokens.kinds.len);
    try testing.expectEqual(@as(usize, 1), replaced.tokens.kinds.len);
}
