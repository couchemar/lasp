const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const schema = @import("grammar_schema");
const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const token_vocab = @import("token_vocab.zig");
const types = @import("types.zig");

const minimal_pattern =
    \\[[patterns]]
    \\type = "c"
    \\sequence = ["$x:IDENTIFIER"]
    \\
;

fn same(comptime a: []const u8, comptime b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn preamble(comptime table: schema.Table) []const u8 {
    const id = table.id;
    if (comptime same(id, "root")) return minimal_pattern;
    if (comptime same(id, "language")) return minimal_pattern ++ "[language]\n";
    if (comptime same(id, "keywords")) return minimal_pattern ++ "[keywords]\n";
    if (comptime same(id, "tokens")) return minimal_pattern ++ "[tokens]\n";
    if (comptime same(id, "brackets")) return minimal_pattern ++ "[brackets]\n";
    if (comptime same(id, "brackets.pair")) return minimal_pattern ++ "[brackets]\n[brackets.p]\n";
    if (comptime same(id, "blocks")) return minimal_pattern ++ "[blocks]\n";
    if (comptime same(id, "comments")) return minimal_pattern ++ "[comments]\n";
    if (comptime same(id, "weights")) return minimal_pattern ++ "[weights]\n";
    if (comptime same(id, "patterns")) return pattern_setup ++ "[[patterns]]\n";
    if (comptime same(id, "patterns.capture")) return pattern_setup ++ one_pattern ++ "[[patterns.capture]]\n";
    if (comptime same(id, "patterns.count")) return pattern_setup ++ one_pattern ++ "[[patterns.count]]\n";
    if (comptime same(id, "patterns.constraints")) return pattern_setup ++ one_pattern ++ "[[patterns.constraints]]\n";
    if (comptime same(id, "patterns.extent")) return pattern_setup ++ one_pattern ++ "[[patterns.extent]]\n";
    if (comptime same(id, "patterns.embed")) return pattern_setup ++ one_pattern ++ "[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = \"}\"\n[[patterns.embed]]\n";
    if (comptime same(id, "patterns.leading_comment")) return pattern_setup ++ one_pattern ++ "[[patterns.leading_comment]]\n";
    @compileError("merge_rows_test: no preamble for " ++ id);
}

const pattern_setup =
    \\[comments]
    \\[comments.kinds]
    \\doc = ["##"]
    \\todo = ["#!"]
    \\
;

const one_pattern =
    \\[[patterns]]
    \\type = "c"
    \\sequence = ["$x:IDENTIFIER", "$yy:IDENTIFIER"]
    \\
;

/// A value of the row's kind that the loader accepts, in one of two variants.
fn sample(comptime table: schema.Table, comptime row: schema.KeyRow, comptime variant: u8) []const u8 {
    const id = table.id;
    const n = row.name;
    if (comptime same(id, "language") and same(n, "role")) return "\"prose\"";
    if (comptime same(id, "patterns") and same(n, "position")) return "\"start\"";
    if (comptime same(n, "extends")) return "\"c_family\"";
    if (comptime same(id, "comments") and same(n, "kinds")) return if (variant == 0) "{ zz = [\"x\"] }" else "{ zz = [\"x\"], ww = [\"y\"] }";
    if (comptime same(id, "patterns.embed") and same(n, "from")) return if (variant == 0) "\"next_line\"" else "\"end\"";
    if (comptime same(id, "weights") and same(n, "min_confidence")) return if (variant == 0) "0.5" else "0.8";
    if (comptime same(id, "tokens") and same(n, "fragments")) return if (variant == 0) "{ zz = \"x\" }" else "{ zz = \"x\", ww = \"y\" }";
    if (comptime same(id, "patterns.leading_comment") and same(n, "kind")) return if (variant == 0) "\"doc\"" else "\"todo\"";
    if (comptime same(id, "patterns.leading_comment") and same(n, "field")) return if (variant == 0) "\"d1\"" else "\"d2\"";
    if (comptime same(id, "brackets.pair")) {
        if (comptime same(n, "open")) return if (variant == 0) "\"(\"" else "\"[\"";
        return if (variant == 0) "\")\"" else "\"]\"";
    }
    if (comptime same(id, "patterns.capture") and same(n, "field")) return if (variant == 0) "\"x\"" else "\"yy\"";
    if (comptime same(id, "patterns.count") and same(n, "field")) return if (variant == 0) "\"n\"" else "\"nn\"";
    if (comptime same(id, "patterns.count") and same(n, "open")) return if (variant == 0) "\"(\"" else "\"[\"";
    if (comptime same(id, "patterns.extent") and same(n, "field")) return if (variant == 0) "\"e\"" else "\"ee\"";
    if (comptime same(id, "patterns.count") and same(n, "close")) return if (variant == 0) "\")\"" else "\"]\"";
    if (comptime same(n, "remove")) {
        if (comptime same(id, "tokens")) return if (variant == 0) "[\"symbol\"]" else "[\"number\"]";
        return if (variant == 0) "[\"square\"]" else "[\"paren\"]";
    }
    if (comptime same(n, "nest")) return if (variant == 0) "\"none\"" else "\"all\"";
    return switch (row.kind) {
        .string => if (variant == 0) "\"x\"" else "\"yy\"",
        .string_array => if (variant == 0) "[\"x\"]" else "[\"x\", \"yy\"]",
        .integer => if (variant == 0) "1" else "2",
        .number => if (variant == 0) "0.5" else "1.5",
        .boolean => if (variant == 0) "true" else "false",
        .table => if (variant == 0) "{}" else "{ zz = \"x\" }",
        .table_array => if (variant == 0) "[{}]" else "[{}, {}]",
        .array => "\"none\"",
        .removed => "\"x\"",
    };
}

/// Keys a statement needs beside the target to keep the section valid.
fn companion(comptime table: schema.Table, comptime row: schema.KeyRow) []const u8 {
    const id = table.id;
    const n = row.name;
    if (comptime same(id, "comments") and same(n, "block_open")) return "block_close = \"y\"\n";
    if (comptime same(id, "comments") and same(n, "block_close")) return "block_open = \"y\"\n";
    if (comptime same(id, "blocks") and same(n, "open")) return "close = \")\"\n";
    if (comptime same(id, "blocks") and same(n, "close")) return "open = \"(\"\n";
    if (comptime same(n, "remove")) return "extends = \"c_family\"\n";
    if (comptime same(id, "patterns.capture")) {
        if (comptime !same(n, "separator")) return "separator = \".\"\n";
        return "suffix = \"!?\"\n";
    }
    return "";
}

/// Rows that cannot be stated alone: the section states the row and its companion in both texts.
fn forced(comptime table: schema.Table, comptime row: schema.KeyRow) bool {
    if (comptime same(table.id, "blocks")) return true;
    return comptime same(table.id, "comments") and (same(row.name, "block_open") or same(row.name, "block_close"));
}

const ExtentMode = enum { terminator, balanced };

fn extentMode(comptime row: schema.KeyRow) ExtentMode {
    return if (comptime same(row.name, "open") or same(row.name, "close") or same(row.name, "nest")) .balanced else .terminator;
}

/// The section text for a row: `table`'s header, its required rows and the
/// target row (when `include_target`), all at `variant` for the target.
fn section(comptime table: schema.Table, comptime row: schema.KeyRow, comptime variant: u8, comptime include_target: bool) []const u8 {
    return comptime blk: {
        var out: []const u8 = preamble(table);
        if (same(table.id, "patterns.constraints")) {
            out = out ++ "type = \"not\"\n";
            if (same(row.name, "field")) {
                out = out ++ "depth = " ++ (if (include_target) "0" else "1") ++ "\n";
            } else if (same(row.name, "depth")) {
                out = out ++ "depth = " ++ (if (include_target and variant == 1) "2" else "1") ++ "\n";
            } else {
                out = out ++ "depth = 1\n";
            }
            if (same(row.name, "values") and include_target)
                out = out ++ "values = " ++ sample(table, row, variant) ++ "\n"
            else
                out = out ++ "values = [\"a\"]\n";
            if (same(row.name, "field") and include_target) out = out ++ "field = " ++ sample(table, row, variant) ++ "\n";
            break :blk out;
        }
        if (same(table.id, "patterns.extent")) {
            const is_field = same(row.name, "field");
            out = out ++ "field = " ++ (if (is_field and include_target) sample(table, row, variant) else "\"e\"") ++ "\n";
            switch (extentMode(row)) {
                .balanced => {
                    out = out ++ "open = " ++ (if (same(row.name, "open") and include_target) sample(table, row, variant) else "\"{\"") ++ "\n";
                    out = out ++ "close = " ++ (if (same(row.name, "close") and include_target) sample(table, row, variant) else "\"}\"") ++ "\n";
                },
                .terminator => {
                    if (same(row.name, "terminator_capture")) {
                        if (!include_target) out = out ++ "terminator = \".\"\n";
                    } else if (same(row.name, "terminator")) {
                        out = out ++ "terminator = " ++ sample(table, row, if (include_target) variant else 0) ++ "\n";
                    } else {
                        out = out ++ "terminator = \".\"\n";
                    }
                },
            }
            if (include_target and !same(row.name, "field") and !same(row.name, "open") and !same(row.name, "close") and !same(row.name, "terminator"))
                out = out ++ row.name ++ " = " ++ sample(table, row, variant) ++ "\n";
            break :blk out;
        }
        for (table.keys) |other| {
            if (same(other.name, row.name)) {
                if (include_target) {
                    out = out ++ other.name ++ " = " ++ sample(table, other, variant) ++ "\n";
                    out = out ++ companion(table, other);
                }
            } else if (other.missing.len != 0) {
                out = out ++ other.name ++ " = " ++ sample(table, other, 0) ++ "\n";
            }
        }
        if (!include_target) out = out ++ companion(table, row);
        break :blk out;
    };
}

/// The statement of one root row: the section it turns on, with one key.
fn rootSection(comptime row_name: []const u8) []const u8 {
    if (comptime same(row_name, "language")) return "[language]\nname = \"x\"\n";
    if (comptime same(row_name, "keywords")) return "[keywords]\nkw = [\"foo\"]\n";
    if (comptime same(row_name, "tokens")) return "[tokens]\nextends = \"c_family\"\nzz = \"x\"\n";
    if (comptime same(row_name, "brackets")) return "[brackets]\nextends = \"c_family\"\n[brackets.p]\nopen = \"<\"\nclose = \">\"\n";
    if (comptime same(row_name, "patterns")) return "[[patterns]]\ntype = \"d\"\nsequence = [\"identifier\"]\n";
    if (comptime same(row_name, "blocks")) return "[blocks]\nopen = \"<\"\nclose = \">\"\n";
    if (comptime same(row_name, "comments")) return "[comments]\nline = [\"#\"]\n";
    if (comptime same(row_name, "weights")) return "[weights]\nkeyword = 0.7\n";
    @compileError("merge_rows_test: no root section for " ++ row_name);
}

/// Counts the top-level `Grammar` fields two models differ in (the model view).
fn countGrammarFields(a: grammar_model.Grammar, b: grammar_model.Grammar) usize {
    const fields = @typeInfo(grammar_model.Grammar).@"struct".fields;
    var n: usize = 0;
    inline for (fields) |f| {
        if (!types.deepEql(f.type, @field(a, f.name), @field(b, f.name))) n += 1;
    }
    return n;
}

/// Rows whose value is checked by another table's rows: the `patterns` table's
/// sub-table rows (their own tables test every key) and a one-variant enum.
fn excluded(comptime table: schema.Table, comptime row: schema.KeyRow) bool {
    if (comptime same(table.id, "patterns")) {
        return comptime same(row.name, "capture") or same(row.name, "count") or same(row.name, "extent") or
            same(row.name, "embed") or same(row.name, "constraints") or same(row.name, "leading_comment");
    }
    if (comptime same(table.id, "patterns.constraints")) return comptime same(row.name, "type");
    return false;
}

/// `got` is `base` with `fresh` placed first, after a leading item named
/// `leading` when `base` starts with one (Property 1's placement for one new item).
fn expectExtendOrder(a: std.mem.Allocator, comptime T: type, base: []const T, got: []const T, fresh: []const u8, leading: ?[]const u8) !void {
    var want: std.ArrayList([]const u8) = .empty;
    var rest = base;
    if (leading) |name| {
        if (rest.len > 0 and std.mem.eql(u8, rest[0].name, name)) {
            try want.append(a, name);
            rest = rest[1..];
        }
    }
    try want.append(a, fresh);
    for (rest) |item| try want.append(a, item.name);
    try testing.expectEqual(want.items.len, got.len);
    for (want.items, got) |w, g| try testing.expectEqualStrings(w, g.name);
}

const Counters = struct {
    per_table: [schema.tables.len]usize = [_]usize{0} ** schema.tables.len,
    replace: usize = 0,
    extend: usize = 0,
    cases: usize = 0,
};

// Feature: named-collection-merge, Property 2: Every row's declared merge is the loader's merge
test "property: every row's declared merge is the loader's merge" {
    @setEvalBranchQuota(1_000_000);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var counters: Counters = .{};

    inline for (schema.tables, 0..) |table, ti| {
        inline for (table.keys) |row| {
            counters.per_table[ti] += 1;
            counters.cases += 2;

            if (comptime excluded(table, row)) {
                // Checked by another table's rows (see `excluded`).
            } else {
                const text0 = section(table, row, 0, forced(table, row) or row.missing.len != 0);
                const text1 = comptime if (same(table.id, "root"))
                    preamble(table) ++ rootSection(row.name)
                else
                    section(table, row, 1, true);
                if (comptime row.kind == .removed) {
                    // A removed key is a load error, not a merged value.
                    try testing.expectError(error.DeprecatedField, parseGrammar(text1, a));
                } else {
                    const g0 = parseGrammar(text0, a) catch |err| {
                        std.debug.print("ROWFAIL {s}.{s} text0 {s}\n---\n{s}\n---\n", .{ table.id, row.name, @errorName(err), text0 });
                        return err;
                    };
                    const g1 = parseGrammar(text1, a) catch |err| {
                        std.debug.print("ROWFAIL {s}.{s} text1 {s}\n---\n{s}\n---\n", .{ table.id, row.name, @errorName(err), text1 });
                        return err;
                    };

                    switch (schema.get(table, row.name).merge) {
                        .override => {
                            const diff = countGrammarFields(g0, g1);
                            if (diff != 1) {
                                std.debug.print("row {s}.{s}: {d} fields differ\n", .{ table.id, row.name, diff });
                                return error.NotOneField;
                            }
                        },
                        .replace => {
                            counters.replace += 1;
                            const diff = countGrammarFields(g0, g1);
                            if (comptime same(table.id, "root")) {
                                // The section row itself: one top-level field changes.
                                if (diff != 1) {
                                    std.debug.print("row {s}.{s}: {d} fields differ\n", .{ table.id, row.name, diff });
                                    return error.NotOneField;
                                }
                            } else {
                                // A present [comments] section gives every key it does not state its absent value.
                                if (comptime !same(row.name, "line")) try testing.expectEqual(@as(usize, 0), g1.comments.line_prefixes.len);
                                if (comptime !same(row.name, "kinds")) try testing.expectEqual(@as(usize, 0), g1.comments.kinds.len);
                                if (comptime !same(row.name, "block_open") and !same(row.name, "block_close")) {
                                    try testing.expect(g1.comments.block_open == null);
                                    try testing.expect(g1.comments.block_close == null);
                                }
                                if (forced(table, row) and diff != 1) {
                                    std.debug.print("row {s}.{s}: {d} fields differ\n", .{ table.id, row.name, diff });
                                    return error.NotOneField;
                                }
                            }
                        },
                        .extend => {
                            counters.extend += 1;
                            // Property 1's order: the new item first (after the implicit
                            // keyword kind), then the base items in base order.
                            if (comptime same(row.name, "tokens")) {
                                try expectExtendOrder(a, token_vocab.Kind, g0.tokens.kinds, g1.tokens.kinds, "zz", "keyword");
                            } else {
                                try expectExtendOrder(a, types.BracketPair, g0.brackets, g1.brackets, "p", null);
                            }
                        },
                    }
                }
            }
        }
    }
    for (schema.tables, 0..) |t, i| {
        if (t.keys.len > 0) try testing.expect(counters.per_table[i] > 0);
    }
    try testing.expect(counters.replace > 0);
    try testing.expect(counters.extend > 0);
    try testing.expect(counters.cases >= 100);
}
