//! Characterization tests for the grammar loader's TOML key reads.
//!
//! One row per `toml_access.Key` literal read by `loader.zig`, `pattern_parser.zig` and
//! `load_ctx.zig`, plus the 11
//! `has(...)` presence checks. Every row is a complete TOML document that is
//! otherwise a valid grammar and sets one key to a wrong type or to the value
//! that raises its specific error. The rows also carry the table name and the
//! read order inside that table; the order cases feed a document with two bad
//! keys and pin that the first-read key's error wins.
const schema = @import("grammar_schema");
const std = @import("std");
const testing = std.testing;
const GrammarError = @import("types.zig").GrammarError;
const LoadCtx = @import("load_ctx.zig").LoadCtx;
const loader = @import("loader.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const ta = @import("toml_access.zig");
const toml_access = @import("toml_access.zig");

const Diagnostic = ta.Diagnostic;
const Expected = toml_access.Expected;

const DiagExpect = struct {
    path: []const u8,
    expected: Expected,
};

const Row = struct {
    table: []const u8,
    key: []const u8,
    order: u8,
    presence: bool = false,
    snippet: []const u8,
    expected: GrammarError,
    diag: ?DiagExpect = null,
};

const plain_pattern = "[[patterns]]\ntype = \"call\"\nsequence = [\"identifier\", \"(\"]\n";
const capture_pattern = "[[patterns]]\ntype = \"call\"\nsequence = [\"$name:IDENTIFIER\", \"(\"]\n";
const plain_extent = "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = \"}\"\n";

const rows = [_]Row{
    // Root keys, in parse order: language, keywords, tokens, patterns,
    // blocks, comments, weights.
    .{ .table = "root", .key = "language", .order = 1, .snippet = "language = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "language", .expected = .table } },
    .{ .table = "root", .key = "keywords", .order = 2, .snippet = "keywords = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "keywords", .expected = .table } },
    .{ .table = "root", .key = "tokens", .order = 3, .snippet = "tokens = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "tokens", .expected = .table } },
    .{ .table = "root", .key = "brackets", .order = 4, .snippet = "brackets = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "brackets", .expected = .table } },
    .{ .table = "root", .key = "patterns", .order = 5, .snippet = "patterns = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns", .expected = .table_array } },
    .{ .table = "root", .key = "blocks", .order = 6, .snippet = "blocks = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "blocks", .expected = .table } },
    .{ .table = "root", .key = "comments", .order = 7, .snippet = "comments = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "comments", .expected = .table } },
    .{ .table = "root", .key = "weights", .order = 8, .snippet = "weights = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "weights", .expected = .table } },

    // [tokens]: extends, remove, fragments.
    .{ .table = "tokens", .key = "extends", .order = 1, .snippet = "[tokens]\nextends = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "extends", .expected = .string } },
    .{ .table = "tokens", .key = "remove", .order = 2, .snippet = "[tokens]\nremove = \"x\"\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "remove", .expected = .string_array } },
    .{ .table = "tokens", .key = "fragments", .order = 3, .snippet = "[tokens]\nfragments = 1\n\n" ++ plain_pattern, .expected = error.InvalidTokenSection },

    // [language]: name, extensions, role.
    .{ .table = "language", .key = "name", .order = 1, .snippet = "[language]\nname = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[language] name", .expected = .string } },
    .{ .table = "language", .key = "extensions", .order = 2, .snippet = "[language]\nextensions = \"x\"\n\n" ++ plain_pattern, .expected = error.InvalidExtensionsList },
    .{ .table = "language", .key = "role", .order = 3, .snippet = "[language]\nrole = \"x\"\n\n" ++ plain_pattern, .expected = error.InvalidLanguageRole },

    // [[patterns]] keys, in read order: type, sequence, capture, count,
    // extent, embed, leading_comment, position, prior, exclude,
    // not_preceded_by, constraints.
    .{ .table = "patterns", .key = "type", .order = 1, .snippet = "[[patterns]]\ntype = 1\nsequence = [\"identifier\", \"(\"]\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].type", .expected = .string } },
    .{ .table = "patterns", .key = "sequence", .order = 2, .snippet = "[[patterns]]\ntype = \"call\"\nsequence = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].sequence", .expected = .string_array } },
    .{ .table = "patterns", .key = "capture", .order = 3, .snippet = plain_pattern ++ "capture = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].capture", .expected = .table_array } },
    .{ .table = "patterns", .key = "count", .order = 4, .snippet = plain_pattern ++ "count = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].count", .expected = .table_array } },
    .{ .table = "patterns", .key = "extent", .order = 5, .snippet = plain_pattern ++ "extent = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].extent", .expected = .table_array } },
    .{ .table = "patterns", .key = "embed", .order = 6, .snippet = plain_pattern ++ "embed = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].embed", .expected = .table_array } },
    .{ .table = "patterns", .key = "leading_comment", .order = 7, .snippet = plain_pattern ++ "leading_comment = 1\n", .expected = error.InvalidLeadingComment },
    .{ .table = "patterns", .key = "position", .order = 8, .snippet = plain_pattern ++ "position = \"end\"\n", .expected = error.InvalidPositionValue },
    .{ .table = "patterns", .key = "prior", .order = 9, .snippet = plain_pattern ++ "prior = 0.0\n", .expected = error.InvalidPriorValue },
    .{ .table = "patterns", .key = "exclude", .order = 10, .snippet = plain_pattern ++ "exclude = \"x\"\n", .expected = error.DeprecatedField },
    .{ .table = "patterns", .key = "not_preceded_by", .order = 11, .snippet = plain_pattern ++ "not_preceded_by = \"x\"\n", .expected = error.DeprecatedField },
    .{ .table = "patterns", .key = "constraints", .order = 12, .snippet = plain_pattern ++ "constraints = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].constraints", .expected = .table_array } },

    // [[patterns.capture]]: field, separator, suffix.
    .{ .table = "patterns.capture", .key = "field", .order = 1, .snippet = capture_pattern ++ "\n[[patterns.capture]]\nfield = 1\n", .expected = error.InvalidCaptureTable },
    .{ .table = "patterns.capture", .key = "separator", .order = 2, .snippet = capture_pattern ++ "\n[[patterns.capture]]\nfield = \"name\"\nseparator = 1\n", .expected = error.InvalidCaptureTable },
    .{ .table = "patterns.capture", .key = "suffix", .order = 3, .snippet = capture_pattern ++ "\n[[patterns.capture]]\nfield = \"name\"\nsuffix = 1\n", .expected = error.InvalidCaptureTable },

    // [[patterns.count]]: field, open, close, separator.
    .{ .table = "patterns.count", .key = "field", .order = 1, .snippet = plain_pattern ++ "\n[[patterns.count]]\nfield = 1\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n", .expected = error.InvalidCountTable },
    .{ .table = "patterns.count", .key = "open", .order = 2, .snippet = plain_pattern ++ "\n[[patterns.count]]\nfield = \"n\"\nopen = 1\nclose = \")\"\nseparator = \",\"\n", .expected = error.InvalidCountTable },
    .{ .table = "patterns.count", .key = "close", .order = 3, .snippet = plain_pattern ++ "\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = 1\nseparator = \",\"\n", .expected = error.InvalidCountTable },
    .{ .table = "patterns.count", .key = "separator", .order = 4, .snippet = plain_pattern ++ "\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = 1\n", .expected = error.InvalidCountTable },
    .{ .table = "patterns.count", .key = "nest", .order = 5, .snippet = plain_pattern ++ "\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\nnest = 1\n", .expected = error.InvalidNestKey },

    // [[patterns.constraints]]: type, depth, field, values.
    .{ .table = "patterns.constraints", .key = "type", .order = 1, .snippet = plain_pattern ++ "\n[[patterns.constraints]]\ntype = \"bad\"\ndepth = 1\nvalues = [\"x\"]\n", .expected = error.InvalidConstraintType },
    .{ .table = "patterns.constraints", .key = "depth", .order = 2, .snippet = plain_pattern ++ "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 300\nvalues = [\"x\"]\n", .expected = error.InvalidConstraintDepth },
    .{ .table = "patterns.constraints", .key = "field", .order = 3, .snippet = plain_pattern ++ "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nfield = 1\nvalues = [\"x\"]\n", .expected = error.InvalidConstraintField },
    .{ .table = "patterns.constraints", .key = "values", .order = 4, .snippet = plain_pattern ++ "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = \"x\"\n", .expected = error.InvalidConstraintValues },

    // [[patterns.extent]]: field, terminator, terminator_capture, at_column,
    // open, close.
    .{ .table = "patterns.extent", .key = "field", .order = 1, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = 1\nopen = \"{\"\nclose = \"}\"\n", .expected = error.InvalidExtentField },
    .{ .table = "patterns.extent", .key = "terminator", .order = 2, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nterminator = 1\n", .expected = error.InvalidExtentDelimiter },
    .{ .table = "patterns.extent", .key = "terminator_capture", .order = 3, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nterminator_capture = 1\n", .expected = error.InvalidExtentDelimiter },
    .{ .table = "patterns.extent", .key = "at_column", .order = 4, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nterminator = \";\"\nat_column = 70000\n", .expected = error.InvalidExtentAtColumn },
    .{ .table = "patterns.extent", .key = "open", .order = 5, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nopen = 1\nclose = \"}\"\n", .expected = error.InvalidExtentDelimiter },
    .{ .table = "patterns.extent", .key = "close", .order = 6, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = 1\n", .expected = error.InvalidExtentDelimiter },
    .{ .table = "patterns.extent", .key = "nest", .order = 7, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = \"}\"\nnest = 1\n", .expected = error.InvalidNestKey },
    .{ .table = "brackets", .key = "extends", .order = 1, .snippet = "[brackets]\nextends = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[brackets] extends", .expected = .string } },
    .{ .table = "brackets", .key = "remove", .order = 2, .snippet = "[brackets]\nremove = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[brackets] remove", .expected = .string_array } },
    .{ .table = "brackets.pair", .key = "open", .order = 1, .snippet = "[brackets.p]\nopen = 1\nclose = \")\"\n\n" ++ plain_pattern, .expected = error.InvalidBracketPair },
    .{ .table = "brackets.pair", .key = "close", .order = 2, .snippet = "[brackets.p]\nopen = \"(\"\nclose = 1\n\n" ++ plain_pattern, .expected = error.InvalidBracketPair },

    // [[patterns.embed]]: label, from.
    .{ .table = "patterns.embed", .key = "label", .order = 1, .snippet = plain_pattern ++ plain_extent ++ "\n[[patterns.embed]]\nlabel = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].embed.label", .expected = .string } },
    .{ .table = "patterns.embed", .key = "from", .order = 2, .snippet = plain_pattern ++ plain_extent ++ "\n[[patterns.embed]]\nfrom = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].embed.from", .expected = .string } },

    // [[patterns.leading_comment]]: kind, field, join.
    .{ .table = "patterns.leading_comment", .key = "kind", .order = 1, .snippet = plain_pattern ++ "\n[[patterns.leading_comment]]\nkind = 1\nfield = \"doc\"\n", .expected = error.InvalidLeadingComment },
    .{ .table = "patterns.leading_comment", .key = "field", .order = 2, .snippet = plain_pattern ++ "\n[[patterns.leading_comment]]\nkind = \"line\"\nfield = 1\n", .expected = error.InvalidLeadingComment },
    .{ .table = "patterns.leading_comment", .key = "join", .order = 3, .snippet = plain_pattern ++ "\n[[patterns.leading_comment]]\nkind = \"line\"\nfield = \"doc\"\njoin = 1\n", .expected = error.InvalidLeadingComment },

    // [blocks]: open, close.
    .{ .table = "blocks", .key = "open", .order = 1, .snippet = "[blocks]\nopen = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[blocks] open", .expected = .string } },
    .{ .table = "blocks", .key = "close", .order = 2, .snippet = "[blocks]\nclose = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[blocks] close", .expected = .string } },

    // [comments]: line, block_open, block_close.
    .{ .table = "comments", .key = "line", .order = 1, .snippet = "[comments]\nline = \"x\"\n\n" ++ plain_pattern, .expected = error.InvalidCommentLineType },
    .{ .table = "comments", .key = "kinds", .order = 2, .snippet = "[comments]\nkinds = \"x\"\n\n" ++ plain_pattern, .expected = error.InvalidCommentKinds },
    .{ .table = "comments", .key = "block_open", .order = 3, .snippet = "[comments]\nblock_open = 1\nblock_close = \"*/\"\n\n" ++ plain_pattern, .expected = error.InvalidCommentBlockType },
    .{ .table = "comments", .key = "block_close", .order = 4, .snippet = "[comments]\nblock_open = \"/*\"\nblock_close = 1\n\n" ++ plain_pattern, .expected = error.InvalidCommentBlockType },

    // [weights]: keyword, identifier, symbol, relaxed_keyword, min_confidence.
    .{ .table = "weights", .key = "keyword", .order = 1, .snippet = "[weights]\nkeyword = -1.0\n\n" ++ plain_pattern, .expected = error.InvalidWeightValue },
    .{ .table = "weights", .key = "identifier", .order = 2, .snippet = "[weights]\nidentifier = -1.0\n\n" ++ plain_pattern, .expected = error.InvalidWeightValue },
    .{ .table = "weights", .key = "symbol", .order = 3, .snippet = "[weights]\nsymbol = -1.0\n\n" ++ plain_pattern, .expected = error.InvalidWeightValue },
    .{ .table = "weights", .key = "relaxed_keyword", .order = 4, .snippet = "[weights]\nrelaxed_keyword = -1.0\n\n" ++ plain_pattern, .expected = error.InvalidWeightValue },
    .{ .table = "weights", .key = "min_confidence", .order = 5, .snippet = "[weights]\nmin_confidence = -1.0\n\n" ++ plain_pattern, .expected = error.InvalidWeightValue },

    // The 9 presence (`has`) checks: patterns.capture separator/suffix,
    // patterns.extent open/close/terminator/terminator_capture/at_column,
    // comments block_open/block_close.
    .{ .table = "patterns.capture", .key = "separator", .order = 1, .presence = true, .snippet = "[[patterns]]\ntype = \"capture_sep\"\nsequence = [\"$name:IDENTIFIER\", \"(\"]\n\n[[patterns.capture]]\nfield = \"name\"\n", .expected = error.InvalidCaptureTable },
    .{ .table = "patterns.capture", .key = "suffix", .order = 2, .presence = true, .snippet = "[[patterns]]\ntype = \"capture_suf\"\nsequence = [\"$name:IDENTIFIER\", \"(\"]\n\n[[patterns.capture]]\nfield = \"name\"\n", .expected = error.InvalidCaptureTable },
    .{ .table = "patterns.extent", .key = "open", .order = 1, .presence = true, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\n", .expected = error.ExtentIncompleteBalanced },
    .{ .table = "patterns.extent", .key = "close", .order = 2, .presence = true, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nclose = \"}\"\n", .expected = error.ExtentIncompleteBalanced },
    .{ .table = "patterns.extent", .key = "terminator", .order = 3, .presence = true, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nterminator = \";\"\nopen = \"{\"\nclose = \"}\"\n", .expected = error.ExtentModeConflict },
    .{ .table = "patterns.extent", .key = "terminator_capture", .order = 4, .presence = true, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nterminator_capture = \"x\"\nopen = \"{\"\nclose = \"}\"\n", .expected = error.TerminatorCaptureConflict },
    .{ .table = "patterns.extent", .key = "at_column", .order = 5, .presence = true, .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = \"}\"\nat_column = 0\n", .expected = error.ExtentAtColumnWithoutTerminator },
    .{ .table = "comments", .key = "block_open", .order = 1, .presence = true, .snippet = "[comments]\nblock_open = \"/*\"\n\n" ++ plain_pattern, .expected = error.UnpairedBlockDelimiter },
    .{ .table = "comments", .key = "block_close", .order = 2, .presence = true, .snippet = "[comments]\nblock_close = \"*/\"\n\n" ++ plain_pattern, .expected = error.UnpairedBlockDelimiter },
};

fn expectLoadError(snippet: []const u8, expected: GrammarError, diag_expect: ?DiagExpect) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    const result = loader.parseGrammarDiag(snippet, arena.allocator(), &diag);
    if (result) |_| {
        std.debug.print("expected {s} but grammar loaded:\n{s}\n", .{ @errorName(expected), snippet });
        return error.TestUnexpectedResult;
    } else |err| {
        if (err != expected) {
            std.debug.print("expected {s}, got {s} for:\n{s}\n", .{ @errorName(expected), @errorName(err), snippet });
            return error.TestUnexpectedResult;
        }
    }
    if (diag_expect) |d| {
        try testing.expectEqualStrings(d.path, diag.path());
        try testing.expectEqual(d.expected, diag.expected);
    }
}

test "grammar keys: every Key literal and presence check" {
    var typed: usize = 0;
    var presence: usize = 0;
    for (rows) |row| {
        if (row.presence) {
            presence += 1;
        } else {
            typed += 1;
        }
        if (row.expected == error.WrongValueType) {
            try testing.expect(row.diag != null);
        }
        expectLoadError(row.snippet, row.expected, row.diag) catch |err| {
            std.debug.print("row {s}.{s} (presence={}): {s}\n", .{ row.table, row.key, row.presence, @errorName(err) });
            return err;
        };
    }
    try testing.expectEqual(@as(usize, 65), typed);
    try testing.expectEqual(@as(usize, 9), presence);
}

test "grammar keys: rows are distinct and ordered per table" {
    for (rows, 0..) |a, i| {
        for (rows[i + 1 ..]) |b| {
            if (a.presence == b.presence and std.mem.eql(u8, a.table, b.table) and std.mem.eql(u8, a.key, b.key)) {
                std.debug.print("duplicate row {s}.{s} presence={}\n", .{ a.table, a.key, a.presence });
                return error.DuplicateRow;
            }
            if (a.presence == b.presence and std.mem.eql(u8, a.table, b.table) and a.order == b.order) {
                std.debug.print("duplicate order in {s} presence={}: {} vs {}\n", .{ a.table, a.presence, a.order, b.order });
                return error.DuplicateOrder;
            }
            if (std.mem.eql(u8, a.snippet, b.snippet)) {
                std.debug.print("identical snippet for {s}.{s} and {s}.{s}\n", .{ a.table, a.key, b.table, b.key });
                return error.DuplicateSnippet;
            }
        }
    }
    for (rows) |a| {
        var count: u8 = 0;
        var max: u8 = 0;
        for (rows) |b| {
            if (a.presence == b.presence and std.mem.eql(u8, a.table, b.table)) {
                count += 1;
                max = @max(max, b.order);
            }
        }
        try testing.expectEqual(count, max);
        try testing.expect(a.order >= 1 and a.order <= max);
    }
}

const OrderCase = struct {
    table: []const u8,
    first: []const u8,
    second: []const u8,
    snippet: []const u8,
    expected: GrammarError,
    diag: ?DiagExpect = null,
};

const order_cases = [_]OrderCase{
    .{ .table = "root", .first = "language", .second = "tokens", .snippet = "language = 1\ntokens = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "language", .expected = .table } },
    .{ .table = "language", .first = "name", .second = "role", .snippet = "[language]\nname = 1\nrole = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[language] name", .expected = .string } },
    .{ .table = "patterns", .first = "type", .second = "sequence", .snippet = "[[patterns]]\ntype = 1\nsequence = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].type", .expected = .string } },
    .{ .table = "patterns.capture", .first = "field", .second = "separator", .snippet = "[[patterns]]\ntype = \"call\"\nsequence = [\"identifier\", \"(\"]\n\n[[patterns.capture]]\nfield = \"missing\"\nseparator = 1\n", .expected = error.UnknownCaptureField },
    .{ .table = "patterns.count", .first = "field", .second = "open", .snippet = "[[patterns]]\ntype = \"call\"\nsequence = [\"$name:IDENTIFIER\", \"(\"]\n\n[[patterns.count]]\nfield = \"name\"\nopen = 1\n", .expected = error.DuplicateCountField },
    .{ .table = "patterns.constraints", .first = "type", .second = "depth", .snippet = plain_pattern ++ "\n[[patterns.constraints]]\ntype = \"bad\"\ndepth = \"x\"\nvalues = [\"x\"]\n", .expected = error.InvalidConstraintType },
    .{ .table = "patterns.extent", .first = "terminator", .second = "at_column", .snippet = plain_pattern ++ "\n[[patterns.extent]]\nfield = \"body\"\nterminator = 1\nat_column = \"x\"\n", .expected = error.InvalidExtentDelimiter },
    .{ .table = "patterns.embed", .first = "label", .second = "from", .snippet = plain_pattern ++ plain_extent ++ "\n[[patterns.embed]]\nlabel = 1\nfrom = 1\n", .expected = error.WrongValueType, .diag = .{ .path = "patterns[].embed.label", .expected = .string } },
    .{ .table = "blocks", .first = "open", .second = "close", .snippet = "[blocks]\nopen = 1\nclose = 1\n\n" ++ plain_pattern, .expected = error.WrongValueType, .diag = .{ .path = "[blocks] open", .expected = .string } },
    .{ .table = "comments", .first = "line", .second = "block_open", .snippet = "[comments]\nline = \"x\"\nblock_open = 1\nblock_close = \"*/\"\n\n" ++ plain_pattern, .expected = error.InvalidCommentLineType },
    .{ .table = "weights", .first = "keyword", .second = "relaxed_keyword", .snippet = "[weights]\nkeyword = -1.0\nrelaxed_keyword = -1.0\n\n" ++ plain_pattern, .expected = error.InvalidWeightValue },
};

fn findRow(table: []const u8, key: []const u8) ?Row {
    for (rows) |row| {
        if (!row.presence and std.mem.eql(u8, row.table, table) and std.mem.eql(u8, row.key, key)) return row;
    }
    return null;
}

test "grammar keys: first-read bad key wins inside a table" {
    for (order_cases) |oc| {
        const first = findRow(oc.table, oc.first) orelse {
            std.debug.print("missing first row {s}.{s}\n", .{ oc.table, oc.first });
            return error.TestUnexpectedResult;
        };
        const second = findRow(oc.table, oc.second) orelse {
            std.debug.print("missing second row {s}.{s}\n", .{ oc.table, oc.second });
            return error.TestUnexpectedResult;
        };
        try testing.expect(first.order < second.order);
        expectLoadError(oc.snippet, oc.expected, oc.diag) catch |err| {
            std.debug.print("order case {s}: {s} before {s}: {s}\n", .{ oc.table, oc.first, oc.second, @errorName(err) });
            return err;
        };
    }
}

fn schemaTable(id: []const u8) ?schema.Table {
    for (schema.tables) |table| {
        if (std.mem.eql(u8, table.id, id)) return table;
    }
    return null;
}

test "grammar keys: the Schema_Table key set equals the inventory for the covered tables" {
    // Schema -> inventory: every row has a typed inventory row in the same
    // table at the same read order, and its kind matches the expected type
    // the inventory pins for a WrongValueType row.
    var schema_rows: usize = 0;
    inline for (schema.tables) |table| {
        inline for (table.keys, 0..) |row, i| {
            schema_rows += 1;
            const inv = findRow(table.id, row.name) orelse {
                std.debug.print("schema row {s}.{s} has no inventory row\n", .{ table.id, row.name });
                return error.TestUnexpectedResult;
            };
            try testing.expectEqual(@as(u8, @intCast(i + 1)), inv.order);
            if (inv.diag) |d| {
                try testing.expectEqualStrings(@tagName(d.expected), @tagName(row.kind));
                try testing.expectEqualStrings(d.path, row.path);
            }
        }
    }
    // Inventory -> schema: every typed row of a covered table is a row.
    var covered: usize = 0;
    for (rows) |inv| {
        if (inv.presence) continue;
        const table = schemaTable(inv.table) orelse continue;
        covered += 1;
        var found = false;
        for (table.keys) |row| found = found or std.mem.eql(u8, row.name, inv.key);
        if (!found) {
            std.debug.print("inventory row {s}.{s} has no schema row\n", .{ inv.table, inv.key });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectEqual(covered, schema_rows);
    try testing.expectEqual(@as(usize, 65), schema_rows);
}

test "grammar keys: LoadCtx.key equals the literal each row replaced" {
    const name = LoadCtx.key(schema.get(schema.language, "name"));
    try testing.expectEqualStrings("name", name.name);
    try testing.expectEqualStrings("[language] name", name.path);
    try testing.expectEqual(error.WrongValueType, name.invalid);
    const line = LoadCtx.key(schema.get(schema.comments, "line"));
    try testing.expectEqualStrings("line", line.name);
    try testing.expectEqualStrings("", line.path);
    try testing.expectEqual(error.InvalidCommentLineType, line.invalid);
    const keyword = LoadCtx.key(schema.get(schema.weights, "keyword"));
    try testing.expectEqual(error.InvalidWeightValue, keyword.invalid);
    try testing.expectEqualStrings("[keywords] ", schema.keywords.open_keys.?.path_prefix);
}

test "grammar schema: unknown keys are accepted (R7 not enabled)" {
    try testing.expectEqual(schema.UnknownKeys.accept, schema.unknown_keys);
}

/// Appends to `out` every key of `node` that `table` does not name (an open
/// table names every key). The `[tokens]` and `[[patterns]]` contents are
/// Hand_Written_Keys and are not walked.
fn collectUnknown(a: std.mem.Allocator, r: toml_access.Reader, table: schema.Table, node: toml_access.Node, out: *std.ArrayList([]const u8)) !void {
    if (table.open_keys != null) return;
    var it = try r.tableEntries(node, .{ .name = table.id, .path = table.id });
    while (it.next()) |entry| {
        var known = false;
        for (table.keys) |row| known = known or std.mem.eql(u8, row.name, entry.key);
        if (!known) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}.{s}", .{ table.id, entry.key }));
            continue;
        }
        if (!std.mem.eql(u8, table.id, "root")) continue;
        const sub = schemaTable(entry.key) orelse continue;
        if (entry.value.tag() == .table) try collectUnknown(a, r, sub, entry.value, out);
    }
}

fn collectUnknownPatternTables(a: std.mem.Allocator, r: toml_access.Reader, root: toml_access.Node, out: *std.ArrayList([]const u8)) !void {
    const pattern_table = schemaTable("patterns") orelse return;
    const patterns_arr = (try r.optTableArray(root, .{ .name = "patterns", .path = "patterns" })) orelse return;
    for (0..patterns_arr.len()) |i| {
        const pnode = patterns_arr.at(i);
        var it = try r.tableEntries(pnode, .{ .name = "patterns[]", .path = "patterns[]" });
        entries: while (it.next()) |entry| {
            var known = false;
            for (pattern_table.keys) |row| known = known or std.mem.eql(u8, row.name, entry.key);
            if (!known) {
                try out.append(a, try std.fmt.allocPrint(a, "patterns.{s}", .{entry.key}));
                continue :entries;
            }
            const sub_name = try std.fmt.allocPrint(a, "patterns.{s}", .{entry.key});
            const sub = schemaTable(sub_name) orelse continue :entries;
            switch (entry.value.tag()) {
                .table => try collectUnknown(a, r, sub, entry.value, out),
                .array => {
                    const arr = (try r.optTableArray(pnode, .{ .name = entry.key, .path = sub_name })) orelse continue :entries;
                    for (0..arr.len()) |j| try collectUnknown(a, r, sub, arr.at(j), out);
                },
                else => {},
            }
        }
    }
}

fn unknownKeysOf(a: std.mem.Allocator, source: []const u8) ![]const []const u8 {
    var diag: Diagnostic = .{};
    const r = toml_access.Reader{ .diag = &diag };
    const doc = try toml_access.parseDocument(a, source);
    defer doc.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    const root = toml_access.Node.wrap(doc.root);
    try collectUnknown(a, r, schema.root, root, &out);
    try collectUnknownPatternTables(a, r, root, &out);
    return out.toOwnedSlice(a);
}

test "grammar schema: every key of every loadable corpus grammar is a row key" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var loaded: usize = 0;
    var saw_fixture_unknowns = false;
    for ([_][]const u8{ "examples/grammars", "tests/fixtures/grammars" }) |dir_path| {
        var dir = try std.Io.Dir.cwd().openDir(testing.io, dir_path, .{ .iterate = true });
        defer dir.close(testing.io);
        var it = dir.iterate();
        files: while (try it.next(testing.io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue :files;
            const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
            const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
            _ = parseGrammar(source, a) catch continue :files;
            loaded += 1;
            const unknown = try unknownKeysOf(a, source);
            if (std.mem.eql(u8, path, "tests/fixtures/grammars/unknown_keys.toml")) {
                // The fixture of the unknown-key scenario: its typos are
                // found here and accepted by the loader. Count grew when the
                // corpus walk widened to pattern tables (namee in [language],
                // postition/priorr/namee in [[patterns]], bogus_section at root).
                try testing.expectEqual(@as(usize, 5), unknown.len);
                saw_fixture_unknowns = true;
                continue :files;
            }
            if (unknown.len != 0) {
                std.debug.print("{s}: keys outside the Schema_Table: {s}\n", .{ path, unknown[0] });
                return error.TestUnexpectedResult;
            }
        }
    }
    try testing.expect(saw_fixture_unknowns);
    try testing.expect(loaded >= 60);
}

test "grammar schema: validateTable reports new ProblemKinds" {
    const bad_default = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .kind = .number, .err = "InvalidWeightValue", .doc = "d", .default = .{ .string = "x" } },
    } };
    const required_has_default = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .kind = .string, .err = "InvalidExtensionsList", .doc = "d", .missing = "MissingPatterns", .default = .{ .string = "x" } },
    } };
    const extend_not_named_list = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .kind = .string, .err = "InvalidExtensionsList", .doc = "d", .merge = .extend },
    } };
    const replace_child = schema.Table{ .id = "child", .header = "[child]", .keys = &.{
        .{ .name = "n", .kind = .number, .err = "InvalidWeightValue", .doc = "d" },
    } };
    const replace_bad = schema.Table{ .id = "parent", .header = "[parent]", .keys = &.{
        .{ .name = "child", .kind = .table, .err = "InvalidExtensionsList", .doc = "d", .merge = .replace },
    } };
    const p1 = schema.validateTable(bad_default) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.default_kind_mismatch, p1.kind);
    const p2 = schema.validateTable(required_has_default) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.required_has_default, p2.kind);
    const p3 = schema.validateTable(extend_not_named_list) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.extend_not_named_list, p3.kind);
    // replace_row_not_absent: a replace-merged section whose child table has a row
    // with no representable absent value (number). The validator must see the child table.
    const p4 = schema.validateTables(&.{ replace_bad, replace_child }) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.replace_row_not_absent, p4.kind);
}

test "grammar schema: row shapes for later keys are accepted" {
    const t = schema.Table{ .id = "future", .header = "[future]", .keys = &.{
        .{ .name = "min_matched", .kind = .integer, .err = "WrongValueType", .path = "[future] min_matched", .doc = "d", .default = .{ .integer = 2 } },
        .{ .name = "pairs", .kind = .table_array, .err = "InvalidExtensionsList", .doc = "d", .default = .preset, .merge = .extend },
        .{ .name = "enabled", .kind = .boolean, .err = "WrongValueType", .path = "[future] enabled", .doc = "d", .default = .{ .boolean = false } },
        .{ .name = "weight", .kind = .number, .err = "InvalidWeightValue", .doc = "d", .default = .{ .number = 0.1 } },
    } };
    try testing.expectEqual(@as(?schema.Problem, null), schema.validateTable(t));
}

test "grammar schema: validateTable names the broken rule" {
    try testing.expectEqual(@as(?schema.Problem, null), schema.validateTables(&schema.tables));
    const dup = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .path = "[t] a", .kind = .string, .doc = "d" },
        .{ .name = "a", .path = "[t] a", .kind = .string, .doc = "d" },
    } };
    const empty_doc = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .path = "[t] a", .kind = .string, .doc = "" },
    } };
    const no_path = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .kind = .string, .doc = "d" },
    } };
    const open_no_doc = schema.Table{ .id = "t", .header = "[t]", .keys = &.{}, .open_keys = .{ .placeholder = "<name>", .kind = .string_array, .path_prefix = "[t] ", .doc = "" } };
    const own_err = schema.Table{ .id = "u", .header = "[u]", .keys = &.{
        .{ .name = "a", .kind = .number, .err = "InvalidWeightValue", .doc = "d" },
    } };
    const cases = [_]struct { table: schema.Table, kind: schema.ProblemKind, key: []const u8 }{
        .{ .table = dup, .kind = .duplicate_key, .key = "a" },
        .{ .table = empty_doc, .kind = .empty_doc, .key = "a" },
        .{ .table = no_path, .kind = .missing_path, .key = "a" },
        .{ .table = open_no_doc, .kind = .empty_doc, .key = "*" },
    };
    for (cases) |c| {
        const p = schema.validateTable(c.table) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(c.kind, p.kind);
        try testing.expectEqualStrings("t", p.table);
        try testing.expectEqualStrings(c.key, p.key);
    }
    try testing.expectEqual(@as(?schema.Problem, null), schema.validateTable(own_err));
    const twice = schema.validateTables(&.{ own_err, own_err }) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(schema.ProblemKind.duplicate_table, twice.kind);
    try testing.expectEqualStrings("u", twice.table);
}

test "grammar schema: balanced-region rows exist (task 4.4 red)" {
    var brackets: ?schema.Table = null;
    var brackets_pair: ?schema.Table = null;
    var patterns_count: ?schema.Table = null;
    var patterns_extent: ?schema.Table = null;
    for (schema.tables) |t| {
        if (std.mem.eql(u8, t.id, "brackets")) brackets = t;
        if (std.mem.eql(u8, t.id, "brackets.pair")) brackets_pair = t;
        if (std.mem.eql(u8, t.id, "patterns.count")) patterns_count = t;
        if (std.mem.eql(u8, t.id, "patterns.extent")) patterns_extent = t;
    }
    try testing.expect(brackets != null);
    try testing.expect(brackets_pair != null);
    // nest rows on count and extent tables
    const pc = patterns_count.?;
    const pe = patterns_extent.?;
    var pc_nest = false;
    var pe_nest = false;
    for (pc.keys) |k| {
        if (std.mem.eql(u8, k.name, "nest")) {
            pc_nest = true;
            try testing.expectEqualStrings("none", k.default.string);
        }
    }
    for (pe.keys) |k| {
        if (std.mem.eql(u8, k.name, "nest")) {
            pe_nest = true;
            try testing.expectEqualStrings("none", k.default.string);
        }
    }
    try testing.expect(pc_nest);
    try testing.expect(pe_nest);
}

test "grammar schema: array row accepts string/strings default, rejects integer default" {
    const t = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .path = "[t] a", .kind = .array, .doc = "d", .default = .{ .string = "none" }, .merge = .override, .missing = "" },
    } };
    try testing.expect(schema.validateTable(t) == null);

    const t2 = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .path = "[t] a", .kind = .array, .doc = "d", .default = .{ .strings = &.{} }, .merge = .override, .missing = "" },
    } };
    try testing.expect(schema.validateTable(t2) == null);

    const t3 = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .path = "[t] a", .kind = .array, .doc = "d", .default = .{ .integer = 0 }, .merge = .override, .missing = "" },
    } };
    try testing.expectEqual(schema.ProblemKind.default_kind_mismatch, schema.validateTable(t3).?.kind);
}
