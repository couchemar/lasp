const std = @import("std");
const testing = std.testing;
const loader = @import("loader.zig");
const types = @import("types.zig");

const Diagnostic = toml_access.Diagnostic;
const GrammarError = grammar_types.GrammarError;
const grammar_model = @import("grammar_model.zig");
const grammar_types = @import("types.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const toml_access = @import("toml_access.zig");
const parseGrammarDiag = loader.parseGrammarDiag;

fn expectErr(name: []const u8, source: []const u8, expected: GrammarError, diag_path: []const u8) !void {
    var diag: Diagnostic = .{};
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    if (parseGrammarDiag(source, arena.allocator(), &diag)) |_| {
        std.debug.print("case '{s}': expected error {s}, got success\n", .{ name, @errorName(expected) });
        return error.TestUnexpectedResult;
    } else |err| {
        if (err != expected) {
            std.debug.print("case '{s}': expected {s}, got {s}\n", .{ name, @errorName(expected), @errorName(err) });
            return error.TestUnexpectedResult;
        }
        try testing.expectEqualStrings(diag_path, diag.path());
    }
}

fn expectOk(name: []const u8, source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    _ = parseGrammar(source, arena.allocator()) catch |err| {
        std.debug.print("case '{s}': expected success, got {s}\n", .{ name, @errorName(err) });
        return err;
    };
}

// Boundary pins: length and type limits of each delimiter site.
// Eight delimiter sites x {empty, 1 byte, 8 bytes, 9 bytes, integer, absent for required keys}.
// Sites: extent terminator, extent open, extent close, capture separator, capture suffix,
//        count open, count close, count separator.

test "boundary pins: extent terminator (InvalidExtentDelimiter)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "e"
        \\
    ;
    try expectErr("empty", base ++ "terminator = \"\"\n", error.InvalidExtentDelimiter, "");
    try expectOk("1 byte", base ++ "terminator = \";\"\n");
    try expectOk("8 bytes", base ++ "terminator = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "terminator = \"123456789\"\n", error.InvalidExtentDelimiter, "");
    try expectErr("integer", base ++ "terminator = 42\n", error.InvalidExtentDelimiter, "");
    // absent: not a required key (absence means no terminator mode); not applicable.
}

test "boundary pins: extent open (InvalidExtentDelimiter)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "e"
        \\close = ")"
        \\
    ;
    try expectErr("empty", base ++ "open = \"\"\n", error.InvalidExtentDelimiter, "");
    try expectOk("1 byte", base ++ "open = \"(\"\n");
    try expectOk("8 bytes", base ++ "open = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "open = \"123456789\"\n", error.InvalidExtentDelimiter, "");
    try expectErr("integer", base ++ "open = 42\n", error.InvalidExtentDelimiter, "");
    // absent: with close present but open absent -> ExtentIncompleteBalanced (mode error), not a missing-key delimiter error.
}

test "boundary pins: extent close (InvalidExtentDelimiter)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "e"
        \\open = "("
        \\
    ;
    try expectErr("empty", base ++ "close = \"\"\n", error.InvalidExtentDelimiter, "");
    try expectOk("1 byte", base ++ "close = \")\"\n");
    try expectOk("8 bytes", base ++ "close = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "close = \"123456789\"\n", error.InvalidExtentDelimiter, "");
    try expectErr("integer", base ++ "close = 42\n", error.InvalidExtentDelimiter, "");
    // absent: with open present but close absent -> ExtentIncompleteBalanced.
}

test "boundary pins: capture separator (InvalidCaptureTable)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\
    ;
    try expectErr("empty", base ++ "separator = \"\"\n", error.InvalidCaptureTable, "");
    try expectOk("1 byte", base ++ "separator = \".\"\n");
    try expectOk("8 bytes", base ++ "separator = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "separator = \"123456789\"\n", error.InvalidCaptureTable, "");
    try expectErr("integer", base ++ "separator = 42\n", error.InvalidCaptureTable, "");
    // absent: separator is optional (suffix may be provided instead); no missing-key case.
}

test "boundary pins: capture suffix (InvalidCaptureTable)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\
    ;
    try expectErr("empty", base ++ "suffix = \"\"\n", error.InvalidCaptureTable, "");
    try expectOk("1 byte", base ++ "suffix = \"!\"\n");
    try expectOk("8 bytes", base ++ "suffix = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "suffix = \"123456789\"\n", error.InvalidCaptureTable, "");
    try expectErr("integer", base ++ "suffix = 42\n", error.InvalidCaptureTable, "");
    // absent: suffix is optional (separator may be provided instead); no missing-key case.
}

test "boundary pins: count open (InvalidCountTable)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\close = ")"
        \\separator = ","
        \\
    ;
    try expectErr("empty", base ++ "open = \"\"\n", error.InvalidCountTable, "");
    try expectOk("1 byte", base ++ "open = \"(\"\n");
    try expectOk("8 bytes", base ++ "open = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "open = \"123456789\"\n", error.InvalidCountTable, "");
    try expectErr("integer", base ++ "open = 42\n", error.InvalidCountTable, "");
    try expectErr("absent required",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\close = ")"
        \\separator = ","
        \\
    , error.InvalidCountTable, "");
}

test "boundary pins: count close (InvalidCountTable)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\separator = ","
        \\
    ;
    try expectErr("empty", base ++ "close = \"\"\n", error.InvalidCountTable, "");
    try expectOk("1 byte", base ++ "close = \")\"\n");
    try expectOk("8 bytes", base ++ "close = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "close = \"123456789\"\n", error.InvalidCountTable, "");
    try expectErr("integer", base ++ "close = 42\n", error.InvalidCountTable, "");
    try expectErr("absent required",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\separator = ","
        \\
    , error.InvalidCountTable, "");
}

test "boundary pins: count separator (InvalidCountTable)" {
    const base =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\
    ;
    try expectErr("empty", base ++ "separator = \"\"\n", error.InvalidCountTable, "");
    try expectOk("1 byte", base ++ "separator = \",\"\n");
    try expectOk("8 bytes", base ++ "separator = \"12345678\"\n");
    try expectErr("9 bytes", base ++ "separator = \"123456789\"\n", error.InvalidCountTable, "");
    try expectErr("integer", base ++ "separator = 42\n", error.InvalidCountTable, "");
    try expectErr("absent required",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\
    , error.InvalidCountTable, "");
}

test "boundary pins: 3-byte UTF-8 delimiter characters are accepted (byte length, not char count)" {
    // "€" is 3 bytes in UTF-8. Delimiters are bounded by bytes (1..8), so 3 bytes is fine.
    try expectOk("extent terminator 3-byte char",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "e"
        \\terminator = "€"
        \\
    );
    try expectOk("count open 3-byte char",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "€"
        \\close = ")"
        \\separator = ","
        \\
    );
}

test "boundary pins: terminator_capture has no 8-byte cap (9 bytes loads)" {
    // terminator_capture is a capture name (empty-only check), not a delimiter.
    try expectOk("9-byte terminator_capture loads",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$longname9:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "e"
        \\terminator_capture = "longname9"
        \\
    );
}

test "boundary pins: count field has no length cap (65 bytes loads)" {
    // Count field is non-empty only (InvalidCountTable), no 64-byte cap.
    const long_name = "a" ** 65;
    _ = long_name;
    try expectOk("65-byte count field loads",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
    );
}

test "boundary pins: extent field is capped at 64 bytes" {
    try expectErr("65-byte extent field fails",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        \\terminator = ";"
        \\
    , error.InvalidExtentField, "");
}

test "boundary pins: leading comment field is capped at 64 bytes" {
    var diag: Diagnostic = .{};
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source =
        \\[[comments]]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        \\
    ;
    if (parseGrammarDiag(source, arena.allocator(), &diag)) |_| {
        return error.TestUnexpectedResult;
    } else |err| {
        try testing.expectEqual(@as(GrammarError, error.InvalidLeadingComment), err);
        // Pins the current diagnostic path: this failure reports "comments", not an empty path.
        try testing.expectEqualStrings("comments", diag.path());
    }
}

test "boundary pins: [comments.kinds] names length (InvalidCommentKinds for 0 and 33)" {
    // 0-byte name: empty quoted TOML key. 1-byte and 32-byte load; 0 and 33 fail.
    try expectErr(
        "0-byte kind name fails",
        "[[patterns]]\n" ++
            "type = \"fn\"\n" ++
            "sequence = [\"identifier\"]\n" ++
            "\n" ++
            "[comments]\n" ++
            "line = [\"#\"]\n" ++
            "\n" ++
            "[comments.kinds]\n" ++
            "\"\" = [\"#\"]\n",
        error.InvalidCommentKinds,
        "",
    );
    try expectOk(
        "1-byte kind name loads",
        "[[patterns]]\n" ++
            "type = \"fn\"\n" ++
            "sequence = [\"identifier\"]\n" ++
            "\n" ++
            "[comments]\n" ++
            "line = [\"#\"]\n" ++
            "\n" ++
            "[comments.kinds]\n" ++
            "a = [\"##\"]\n",
    );
    try expectOk(
        "32-byte kind name loads",
        "[[patterns]]\n" ++
            "type = \"fn\"\n" ++
            "sequence = [\"identifier\"]\n" ++
            "\n" ++
            "[comments]\n" ++
            "line = [\"#\"]\n" ++
            "\n" ++
            "[comments.kinds]\n" ++
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = [\"##\"]\n",
    );
    try expectErr(
        "33-byte kind name fails",
        "[[patterns]]\n" ++
            "type = \"fn\"\n" ++
            "sequence = [\"identifier\"]\n" ++
            "\n" ++
            "[comments]\n" ++
            "line = [\"#\"]\n" ++
            "\n" ++
            "[comments.kinds]\n" ++
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = [\"##\"]\n",
        error.InvalidCommentKinds,
        "",
    );
}

test "mode flags: 32-row pin (parseGrammar, literals from unchanged code)" {
    const Row = struct {
        open: bool,
        close: bool,
        terminator: bool,
        terminator_capture: bool,
        at_column: bool,
        expected: ?GrammarError,
    };
    const rows = [_]Row{
        .{ .open = false, .close = false, .terminator = false, .terminator_capture = false, .at_column = false, .expected = error.ExtentNoMode },
        .{ .open = false, .close = false, .terminator = false, .terminator_capture = false, .at_column = true, .expected = error.ExtentNoMode },
        .{ .open = false, .close = false, .terminator = false, .terminator_capture = true, .at_column = false, .expected = null },
        .{ .open = false, .close = false, .terminator = false, .terminator_capture = true, .at_column = true, .expected = null },
        .{ .open = false, .close = false, .terminator = true, .terminator_capture = false, .at_column = false, .expected = null },
        .{ .open = false, .close = false, .terminator = true, .terminator_capture = false, .at_column = true, .expected = null },
        .{ .open = false, .close = false, .terminator = true, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = false, .close = false, .terminator = true, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
        .{ .open = false, .close = true, .terminator = false, .terminator_capture = false, .at_column = false, .expected = error.ExtentIncompleteBalanced },
        .{ .open = false, .close = true, .terminator = false, .terminator_capture = false, .at_column = true, .expected = error.ExtentIncompleteBalanced },
        .{ .open = false, .close = true, .terminator = false, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = false, .close = true, .terminator = false, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
        .{ .open = false, .close = true, .terminator = true, .terminator_capture = false, .at_column = false, .expected = error.ExtentModeConflict },
        .{ .open = false, .close = true, .terminator = true, .terminator_capture = false, .at_column = true, .expected = error.ExtentModeConflict },
        .{ .open = false, .close = true, .terminator = true, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = false, .close = true, .terminator = true, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = false, .terminator = false, .terminator_capture = false, .at_column = false, .expected = error.ExtentIncompleteBalanced },
        .{ .open = true, .close = false, .terminator = false, .terminator_capture = false, .at_column = true, .expected = error.ExtentIncompleteBalanced },
        .{ .open = true, .close = false, .terminator = false, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = false, .terminator = false, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = false, .terminator = true, .terminator_capture = false, .at_column = false, .expected = error.ExtentModeConflict },
        .{ .open = true, .close = false, .terminator = true, .terminator_capture = false, .at_column = true, .expected = error.ExtentModeConflict },
        .{ .open = true, .close = false, .terminator = true, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = false, .terminator = true, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = true, .terminator = false, .terminator_capture = false, .at_column = false, .expected = null },
        .{ .open = true, .close = true, .terminator = false, .terminator_capture = false, .at_column = true, .expected = error.ExtentAtColumnWithoutTerminator },
        .{ .open = true, .close = true, .terminator = false, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = true, .terminator = false, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = true, .terminator = true, .terminator_capture = false, .at_column = false, .expected = error.ExtentModeConflict },
        .{ .open = true, .close = true, .terminator = true, .terminator_capture = false, .at_column = true, .expected = error.ExtentModeConflict },
        .{ .open = true, .close = true, .terminator = true, .terminator_capture = true, .at_column = false, .expected = error.TerminatorCaptureConflict },
        .{ .open = true, .close = true, .terminator = true, .terminator_capture = true, .at_column = true, .expected = error.TerminatorCaptureConflict },
    };

    for (rows, 0..) |row, i| {
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(testing.allocator);
        try list.appendSlice(testing.allocator,
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier", "$t:IDENTIFIER"]
            \\
            \\[[patterns.extent]]
            \\field = "e"
            \\
        );
        if (row.open) try list.appendSlice(testing.allocator, "open = \"(\"\n");
        if (row.close) try list.appendSlice(testing.allocator, "close = \")\"\n");
        if (row.terminator) try list.appendSlice(testing.allocator, "terminator = \";\"\n");
        if (row.terminator_capture) try list.appendSlice(testing.allocator, "terminator_capture = \"t\"\n");
        if (row.at_column) try list.appendSlice(testing.allocator, "at_column = 0\n");
        const source = list.items;

        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        if (row.expected) |expected| {
            var diag: Diagnostic = .{};
            if (parseGrammarDiag(source, arena.allocator(), &diag)) |_| {
                std.debug.print("row {d}: expected {s}, got success\n", .{ i, @errorName(expected) });
                return error.TestUnexpectedResult;
            } else |err| {
                if (err != expected) {
                    std.debug.print("row {d}: expected {s}, got {s}\n", .{ i, @errorName(expected), @errorName(err) });
                    return error.TestUnexpectedResult;
                }
            }
        } else {
            _ = parseGrammar(source, arena.allocator()) catch |err| {
                std.debug.print("row {d}: expected success, got {s}\n", .{ i, @errorName(err) });
                return err;
            };
        }
    }
}
test "value pins: ExtentSpec/CountSpec full deepEql (literal expected)" {
    // Balanced extent (nest default = none => empty nest set).
    {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const g = try parseGrammar(
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier"]
            \\
            \\[[patterns.extent]]
            \\field = "e"
            \\open = "("
            \\close = ")"
            \\
        , arena.allocator());
        const actual = g.patterns[0].extent.?;
        const expected: grammar_model.ExtentSpec = .{
            .field = "e",
            .mode = .{ .balanced = .{ .open = "(", .close = ")", .nest = &.{} } },
        };
        try testing.expect(types.deepEql(grammar_model.ExtentSpec, actual, expected));
    }

    // Terminator extent.
    {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const g = try parseGrammar(
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier"]
            \\
            \\[[patterns.extent]]
            \\field = "e"
            \\terminator = ";"
            \\
        , arena.allocator());
        const actual = g.patterns[0].extent.?;
        const expected: grammar_model.ExtentSpec = .{
            .field = "e",
            .mode = .{ .terminator = .{ .terminator = ";", .capture = null, .at_column = null } },
        };
        try testing.expect(types.deepEql(grammar_model.ExtentSpec, actual, expected));
    }

    // Captured terminator with at_column.
    {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const g = try parseGrammar(
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier", "$t:IDENTIFIER"]
            \\
            \\[[patterns.extent]]
            \\field = "e"
            \\terminator_capture = "t"
            \\at_column = 0
            \\
        , arena.allocator());
        const actual = g.patterns[0].extent.?;
        const expected: grammar_model.ExtentSpec = .{
            .field = "e",
            .mode = .{ .terminator = .{ .terminator = "", .capture = "t", .at_column = 0 } },
        };
        try testing.expect(types.deepEql(grammar_model.ExtentSpec, actual, expected));
    }

    // Count with nest = "all" (own pair paren excluded; c_family preset gives square, brace).
    {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const g = try parseGrammar(
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier"]
            \\
            \\[[patterns.count]]
            \\field = "args"
            \\open = "("
            \\close = ")"
            \\separator = ","
            \\nest = "all"
            \\
        , arena.allocator());
        const actual = g.patterns[0].count_specs[0];
        const expected_nest: []const types.BracketPair = &.{
            .{ .name = "square", .open = "[", .close = "]" },
            .{ .name = "brace", .open = "{", .close = "}" },
        };
        const expected: grammar_model.CountSpec = .{
            .field = "args",
            .open = "(",
            .close = ")",
            .separator = ",",
            .nest = expected_nest,
        };
        try testing.expect(types.deepEql(grammar_model.CountSpec, actual, expected));
    }
}

// --- hand-written leading-comment and capture-table cases: which error wins when several apply ---

test "leading-comment order: reserved field wins (ReservedFieldName)" {
    try expectErr("reserved field type with capture present",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "type"
        \\
    , error.ReservedFieldName, "type");
}

test "leading-comment order: field repeating a capture => DuplicateLeadingCommentField" {
    try expectErr("repeats capture",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "n"
        \\
    , error.DuplicateLeadingCommentField, "");
}

test "leading-comment order: field repeating a count field => DuplicateLeadingCommentField" {
    try expectErr("repeats count",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "args"
        \\
    , error.DuplicateLeadingCommentField, "");
}

test "leading-comment order: field repeating extent field => DuplicateLeadingCommentField" {
    try expectErr("repeats extent",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "e"
        \\terminator = ";"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "e"
        \\
    , error.DuplicateLeadingCommentField, "");
}

test "leading-comment order: field repeating an earlier leading comment => DuplicateLeadingCommentField" {
    try expectErr("repeats earlier leading comment",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\todo = ["TODO"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "doc"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "todo"
        \\field = "doc"
        \\
    , error.DuplicateLeadingCommentField, "");
}

test "leading-comment order: duplicate leading-comment field wins over 9-byte join" {
    try expectErr("duplicate wins over bad join",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\todo = ["TODO"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "doc"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "todo"
        \\field = "doc"
        \\join = "123456789"
        \\
    , error.DuplicateLeadingCommentField, "");
}

test "leading-comment order: 9-byte join alone => InvalidLeadingComment" {
    try expectErr("bad join",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "doc"
        \\join = "123456789"
        \\
    , error.InvalidLeadingComment, "");
}

test "leading-comment order: empty kind with reserved field => InvalidLeadingComment (kind read first)" {
    try expectErr("empty kind read before reserved field",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = ""
        \\field = "type"
        \\
    , error.InvalidLeadingComment, "");
}

test "leading-comment order: five leading-comment tables => TooManyLeadingComments" {
    try expectErr("too many leading comments",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\k1 = ["#1"]
        \\k2 = ["#2"]
        \\k3 = ["#3"]
        \\k4 = ["#4"]
        \\k5 = ["#5"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "k1"
        \\field = "a"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "k2"
        \\field = "b"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "k3"
        \\field = "c"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "k4"
        \\field = "d"
        \\
        \\[[patterns.leading_comment]]
        \\kind = "k5"
        \\field = "e"
        \\
    , error.TooManyLeadingComments, "");
}

test "claim order: extent absent skips the extent claim" {
    // No extent declared; a leading-comment field named "e" is fine (no extent to conflict with).
    try expectOk("extent absent skips extent claim",
        \\[comments]
        \\line = ["#"]
        \\
        \\[comments.kinds]
        \\note = ["##"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.leading_comment]]
        \\kind = "note"
        \\field = "e"
        \\
    );
}

test "capture table order: unknown capture field with bad separator => UnknownCaptureField" {
    try expectErr("unknown field hides bad separator",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "nope"
        \\separator = "123456789"
        \\
    , error.UnknownCaptureField, "");
}

test "capture table order: duplicate capture field wins over bad separator => DuplicateCaptureField" {
    try expectErr("duplicate capture field wins over bad separator",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "123456789"
        \\
    , error.DuplicateCaptureField, "");
}

test "capture table order: capture table with neither separator nor suffix => InvalidCaptureTable" {
    try expectErr("no separator and no suffix",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\
    , error.InvalidCaptureTable, "");
}

test "capture table order: 9-byte separator with valid suffix => InvalidCaptureTable" {
    try expectErr("bad separator with valid suffix",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "123456789"
        \\suffix = "!"
        \\
    , error.InvalidCaptureTable, "");
}

test "capture table order: empty capture field => InvalidCaptureTable" {
    try expectErr("empty capture field",
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = ""
        \\separator = "."
        \\
    , error.InvalidCaptureTable, "");
}

test "capture table order: 8-byte separator and suffix load; values equal input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "12345678"
        \\suffix = "abcdefgh"
        \\
    , arena.allocator());
    const cap = g.patterns[0].captures[0];
    try testing.expectEqualStrings("n", cap.field_name);
    try testing.expectEqualStrings("12345678", cap.separator.?);
    try testing.expectEqualStrings("abcdefgh", cap.suffix_set.?);
}

const ExtentFieldState = enum { valid, empty, reserved, repeats_capture, repeats_count, integer };
const ExtentAtCol = enum { absent, valid0, bad70000 };
const ExtentNestState = enum { absent, all, integer };
const ExtentModeScenario = enum {
    none,
    balanced_valid,
    balanced_empty_open,
    balanced_9byte_close,
    terminator_valid,
    terminator_empty,
    terminator_integer,
    captured_terminator_valid,
    unknown_capture,
    empty_capture_name,
    open_with_terminator,
    open_with_terminator_capture,
    open_only,
    close_only,
    terminator_with_terminator_capture,

    fn hasOpen(self: ExtentModeScenario) bool {
        return switch (self) {
            .balanced_valid, .balanced_empty_open, .balanced_9byte_close, .open_with_terminator, .open_with_terminator_capture, .open_only => true,
            else => false,
        };
    }
    fn hasClose(self: ExtentModeScenario) bool {
        return switch (self) {
            .balanced_valid, .balanced_empty_open, .balanced_9byte_close, .close_only => true,
            else => false,
        };
    }
    fn hasTerminator(self: ExtentModeScenario) bool {
        return switch (self) {
            .terminator_valid, .terminator_empty, .terminator_integer, .open_with_terminator, .terminator_with_terminator_capture => true,
            else => false,
        };
    }
    fn hasTerminatorCapture(self: ExtentModeScenario) bool {
        return switch (self) {
            .captured_terminator_valid, .unknown_capture, .empty_capture_name, .open_with_terminator_capture, .terminator_with_terminator_capture => true,
            else => false,
        };
    }
};

const ExtentOutcome = union(enum) {
    ok_balanced,
    ok_terminator,
    ok_captured_terminator,
    err: GrammarError,
};

fn extentOracle(fs: ExtentFieldState, ms: ExtentModeScenario, ac: ExtentAtCol, ns: ExtentNestState) ExtentOutcome {
    // field: wrong type
    if (fs == .integer) return .{ .err = error.InvalidExtentField };
    // field: empty
    if (fs == .empty) return .{ .err = error.InvalidExtentField };
    // field: reserved name
    if (fs == .reserved) return .{ .err = error.ReservedFieldName };

    // mode matrix, in load order
    const has_open = ms.hasOpen();
    const has_close = ms.hasClose();
    const has_terminator = ms.hasTerminator();
    const has_terminator_capture = ms.hasTerminatorCapture();
    const has_at_column = ac != .absent;
    if (has_terminator_capture and (has_terminator or has_open or has_close)) return .{ .err = error.TerminatorCaptureConflict };
    if (has_terminator and (has_open or has_close)) return .{ .err = error.ExtentModeConflict };
    if (!has_terminator and !has_terminator_capture and !has_open and !has_close) return .{ .err = error.ExtentNoMode };
    if (has_open != has_close) return .{ .err = error.ExtentIncompleteBalanced };
    if (has_at_column and !has_terminator and !has_terminator_capture) return .{ .err = error.ExtentAtColumnWithoutTerminator };

    // nest read
    if (ns == .integer) return .{ .err = error.InvalidNestKey };
    // nest on a non-balanced mode
    const is_terminator_mode = has_terminator or has_terminator_capture;
    if (ns == .all and is_terminator_mode) return .{ .err = error.ExtentNestWithoutBalanced };

    // mode-specific delimiter and capture checks
    if (has_terminator) {
        if (ms == .terminator_empty or ms == .terminator_integer) return .{ .err = error.InvalidExtentDelimiter };
        if (ac == .bad70000) return .{ .err = error.InvalidExtentAtColumn };
    } else if (has_terminator_capture) {
        if (ms == .empty_capture_name) return .{ .err = error.InvalidExtentDelimiter };
        if (ms == .unknown_capture) return .{ .err = error.TerminatorCaptureNotCapture };
        if (ac == .bad70000) return .{ .err = error.InvalidExtentAtColumn };
    } else {
        if (ms == .balanced_empty_open) return .{ .err = error.InvalidExtentDelimiter };
        if (ms == .balanced_9byte_close) return .{ .err = error.InvalidExtentDelimiter };
    }

    // duplicate field (claimed last)
    if (fs == .repeats_capture or fs == .repeats_count) return .{ .err = error.DuplicateExtentField };

    if (has_terminator) return .ok_terminator;
    if (has_terminator_capture) return .ok_captured_terminator;
    return .ok_balanced;
}

test "order enumeration: extent table (810 grammars, oracle from Load order)" {
    const field_states = [_]ExtentFieldState{ .valid, .empty, .reserved, .repeats_capture, .repeats_count, .integer };
    const mode_scenarios = [_]ExtentModeScenario{
        .none,             .balanced_valid,     .balanced_empty_open,                .balanced_9byte_close,
        .terminator_valid, .terminator_empty,   .terminator_integer,                 .captured_terminator_valid,
        .unknown_capture,  .empty_capture_name, .open_with_terminator,               .open_with_terminator_capture,
        .open_only,        .close_only,         .terminator_with_terminator_capture,
    };
    const at_cols = [_]ExtentAtCol{ .absent, .valid0, .bad70000 };
    const nests = [_]ExtentNestState{ .absent, .all, .integer };

    var case_count: usize = 0;
    for (field_states) |fs| {
        for (mode_scenarios) |ms| {
            for (at_cols) |ac| {
                for (nests) |ns| {
                    case_count += 1;
                    const outcome = extentOracle(fs, ms, ac, ns);

                    var list: std.ArrayList(u8) = .empty;
                    defer list.deinit(testing.allocator);
                    try list.appendSlice(testing.allocator,
                        \\[[patterns]]
                        \\type = "fn"
                        \\sequence = ["identifier", "$cap:IDENTIFIER"]
                        \\
                    );
                    if (fs == .repeats_count) {
                        try list.appendSlice(testing.allocator,
                            \\[[patterns.count]]
                            \\field = "cnt"
                            \\open = "("
                            \\close = ")"
                            \\separator = ","
                            \\
                        );
                    }
                    try list.appendSlice(testing.allocator,
                        \\[[patterns.extent]]
                        \\
                    );
                    // field
                    switch (fs) {
                        .valid => try list.appendSlice(testing.allocator, "field = \"e\"\n"),
                        .empty => try list.appendSlice(testing.allocator, "field = \"\"\n"),
                        .reserved => try list.appendSlice(testing.allocator, "field = \"type\"\n"),
                        .repeats_capture => try list.appendSlice(testing.allocator, "field = \"cap\"\n"),
                        .repeats_count => try list.appendSlice(testing.allocator, "field = \"cnt\"\n"),
                        .integer => try list.appendSlice(testing.allocator, "field = 1\n"),
                    }
                    // mode keys
                    switch (ms) {
                        .none => {},
                        .balanced_valid => try list.appendSlice(testing.allocator, "open = \"(\"\nclose = \")\"\n"),
                        .balanced_empty_open => try list.appendSlice(testing.allocator, "open = \"\"\nclose = \")\"\n"),
                        .balanced_9byte_close => try list.appendSlice(testing.allocator, "open = \"(\"\nclose = \"123456789\"\n"),
                        .terminator_valid => try list.appendSlice(testing.allocator, "terminator = \";\"\n"),
                        .terminator_empty => try list.appendSlice(testing.allocator, "terminator = \"\"\n"),
                        .terminator_integer => try list.appendSlice(testing.allocator, "terminator = 1\n"),
                        .captured_terminator_valid => try list.appendSlice(testing.allocator, "terminator_capture = \"cap\"\n"),
                        .unknown_capture => try list.appendSlice(testing.allocator, "terminator_capture = \"nope\"\n"),
                        .empty_capture_name => try list.appendSlice(testing.allocator, "terminator_capture = \"\"\n"),
                        .open_with_terminator => try list.appendSlice(testing.allocator, "open = \"(\"\nterminator = \";\"\n"),
                        .open_with_terminator_capture => try list.appendSlice(testing.allocator, "open = \"(\"\nterminator_capture = \"cap\"\n"),
                        .open_only => try list.appendSlice(testing.allocator, "open = \"(\"\n"),
                        .close_only => try list.appendSlice(testing.allocator, "close = \")\"\n"),
                        .terminator_with_terminator_capture => try list.appendSlice(testing.allocator, "terminator = \";\"\nterminator_capture = \"cap\"\n"),
                    }
                    switch (ac) {
                        .absent => {},
                        .valid0 => try list.appendSlice(testing.allocator, "at_column = 0\n"),
                        .bad70000 => try list.appendSlice(testing.allocator, "at_column = 70000\n"),
                    }
                    switch (ns) {
                        .absent => {},
                        .all => try list.appendSlice(testing.allocator, "nest = \"all\"\n"),
                        .integer => try list.appendSlice(testing.allocator, "nest = 1\n"),
                    }
                    const source = list.items;

                    var arena = std.heap.ArenaAllocator.init(testing.allocator);
                    defer arena.deinit();
                    switch (outcome) {
                        .err => |expected| {
                            var diag: Diagnostic = .{};
                            if (parseGrammarDiag(source, arena.allocator(), &diag)) |_| {
                                std.debug.print("extent case {d} fs={s} ms={s} ac={s} ns={s}: expected {s}, got success\nsource:\n{s}\n", .{ case_count, @tagName(fs), @tagName(ms), @tagName(ac), @tagName(ns), @errorName(expected), source });
                                return error.TestUnexpectedResult;
                            } else |err| {
                                if (err != expected) {
                                    std.debug.print("extent case {d} fs={s} ms={s} ac={s} ns={s}: expected {s}, got {s}\nsource:\n{s}\n", .{ case_count, @tagName(fs), @tagName(ms), @tagName(ac), @tagName(ns), @errorName(expected), @errorName(err), source });
                                    return error.TestUnexpectedResult;
                                }
                                if (expected == error.ReservedFieldName) {
                                    try testing.expectEqualStrings("type", diag.path());
                                }
                            }
                        },
                        .ok_balanced, .ok_terminator, .ok_captured_terminator => {
                            const g = parseGrammar(source, arena.allocator()) catch |err| {
                                std.debug.print("extent case {d} fs={s} ms={s} ac={s} ns={s}: expected success, got {s}\nsource:\n{s}\n", .{ case_count, @tagName(fs), @tagName(ms), @tagName(ac), @tagName(ns), @errorName(err), source });
                                return err;
                            };
                            const ext = g.patterns[0].extent.?;
                            try testing.expectEqualStrings("e", ext.field);
                            switch (outcome) {
                                .ok_balanced => try testing.expect(ext.mode == .balanced),
                                .ok_terminator, .ok_captured_terminator => try testing.expect(ext.mode == .terminator),
                                .err => unreachable,
                            }
                        },
                    }
                }
            }
        }
    }
    try testing.expectEqual(@as(usize, 810), case_count);
}

const CountFieldState = enum { valid, empty, integer, reserved, repeats_capture, repeats_earlier_count };
const CountDelimState = enum { valid, absent, empty, nine_bytes, integer };
const CountNestState = enum { absent, integer };

const CountOutcome = union(enum) {
    ok,
    err: GrammarError,
};

fn countOracle(fs: CountFieldState, open: CountDelimState, close: CountDelimState, sep: CountDelimState, ns: CountNestState) CountOutcome {
    // field: present, string, non-empty
    if (fs == .integer) return .{ .err = error.InvalidCountTable };
    if (fs == .empty) return .{ .err = error.InvalidCountTable };
    // reserved
    if (fs == .reserved) return .{ .err = error.ReservedFieldName };
    // duplicate (capture or earlier count)
    if (fs == .repeats_capture or fs == .repeats_earlier_count) return .{ .err = error.DuplicateCountField };
    // delimiters open, close, separator (required string 1-8 bytes)
    if (open != .valid) return .{ .err = error.InvalidCountTable };
    if (close != .valid) return .{ .err = error.InvalidCountTable };
    if (sep != .valid) return .{ .err = error.InvalidCountTable };
    // nest read
    if (ns == .integer) return .{ .err = error.InvalidNestKey };
    return .ok;
}

test "order enumeration: count table (1500 grammars + 17 tables, oracle from Load order)" {
    const field_states = [_]CountFieldState{ .valid, .empty, .integer, .reserved, .repeats_capture, .repeats_earlier_count };
    const delim_states = [_]CountDelimState{ .valid, .absent, .empty, .nine_bytes, .integer };
    const nest_states = [_]CountNestState{ .absent, .integer };

    var case_count: usize = 0;
    for (field_states) |fs| {
        for (delim_states) |os| {
            for (delim_states) |cs| {
                for (delim_states) |ss| {
                    for (nest_states) |ns| {
                        case_count += 1;
                        const outcome = countOracle(fs, os, cs, ss, ns);

                        var list: std.ArrayList(u8) = .empty;
                        defer list.deinit(testing.allocator);
                        try list.appendSlice(testing.allocator,
                            \\[[patterns]]
                            \\type = "fn"
                            \\sequence = ["identifier", "$cap:IDENTIFIER"]
                            \\
                        );
                        if (fs == .repeats_earlier_count) {
                            try list.appendSlice(testing.allocator,
                                \\[[patterns.count]]
                                \\field = "prev"
                                \\open = "("
                                \\close = ")"
                                \\separator = ","
                                \\
                            );
                        }
                        try list.appendSlice(testing.allocator,
                            \\[[patterns.count]]
                            \\
                        );
                        switch (fs) {
                            .valid => try list.appendSlice(testing.allocator, "field = \"args\"\n"),
                            .empty => try list.appendSlice(testing.allocator, "field = \"\"\n"),
                            .integer => try list.appendSlice(testing.allocator, "field = 1\n"),
                            .reserved => try list.appendSlice(testing.allocator, "field = \"type\"\n"),
                            .repeats_capture => try list.appendSlice(testing.allocator, "field = \"cap\"\n"),
                            .repeats_earlier_count => try list.appendSlice(testing.allocator, "field = \"prev\"\n"),
                        }
                        switch (os) {
                            .valid => try list.appendSlice(testing.allocator, "open = \"(\"\n"),
                            .absent => {},
                            .empty => try list.appendSlice(testing.allocator, "open = \"\"\n"),
                            .nine_bytes => try list.appendSlice(testing.allocator, "open = \"123456789\"\n"),
                            .integer => try list.appendSlice(testing.allocator, "open = 1\n"),
                        }
                        switch (cs) {
                            .valid => try list.appendSlice(testing.allocator, "close = \")\"\n"),
                            .absent => {},
                            .empty => try list.appendSlice(testing.allocator, "close = \"\"\n"),
                            .nine_bytes => try list.appendSlice(testing.allocator, "close = \"123456789\"\n"),
                            .integer => try list.appendSlice(testing.allocator, "close = 1\n"),
                        }
                        switch (ss) {
                            .valid => try list.appendSlice(testing.allocator, "separator = \",\"\n"),
                            .absent => {},
                            .empty => try list.appendSlice(testing.allocator, "separator = \"\"\n"),
                            .nine_bytes => try list.appendSlice(testing.allocator, "separator = \"123456789\"\n"),
                            .integer => try list.appendSlice(testing.allocator, "separator = 1\n"),
                        }
                        switch (ns) {
                            .absent => {},
                            .integer => try list.appendSlice(testing.allocator, "nest = 1\n"),
                        }
                        const source = list.items;

                        var arena = std.heap.ArenaAllocator.init(testing.allocator);
                        defer arena.deinit();
                        switch (outcome) {
                            .err => |expected| {
                                var diag: Diagnostic = .{};
                                if (parseGrammarDiag(source, arena.allocator(), &diag)) |_| {
                                    std.debug.print("count case {d} fs={s} o={s} c={s} s={s} n={s}: expected {s}, got success\nsource:\n{s}\n", .{ case_count, @tagName(fs), @tagName(os), @tagName(cs), @tagName(ss), @tagName(ns), @errorName(expected), source });
                                    return error.TestUnexpectedResult;
                                } else |err| {
                                    if (err != expected) {
                                        std.debug.print("count case {d} fs={s} o={s} c={s} s={s} n={s}: expected {s}, got {s}\nsource:\n{s}\n", .{ case_count, @tagName(fs), @tagName(os), @tagName(cs), @tagName(ss), @tagName(ns), @errorName(expected), @errorName(err), source });
                                        return error.TestUnexpectedResult;
                                    }
                                    if (expected == error.ReservedFieldName) {
                                        try testing.expectEqualStrings("type", diag.path());
                                    }
                                }
                            },
                            .ok => {
                                const g = parseGrammar(source, arena.allocator()) catch |err| {
                                    std.debug.print("count case {d} fs={s} o={s} c={s} s={s} n={s}: expected success, got {s}\nsource:\n{s}\n", .{ case_count, @tagName(fs), @tagName(os), @tagName(cs), @tagName(ss), @tagName(ns), @errorName(err), source });
                                    return err;
                                };
                                // success case compared by field and mode (count has no mode; check field)
                                const specs = g.patterns[0].count_specs;
                                const spec = specs[specs.len - 1];
                                try testing.expectEqualStrings(if (fs == .repeats_earlier_count) "prev" else "args", spec.field);
                            },
                        }
                    }
                }
            }
        }
    }
    try testing.expectEqual(@as(usize, 1500), case_count);

    // 17 count tables => TooManyCountTables (before any table is read)
    {
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(testing.allocator);
        try list.appendSlice(testing.allocator,
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier"]
            \\
        );
        for (0..17) |i| {
            var buf: [128]u8 = undefined;
            const chunk = try std.fmt.bufPrint(&buf,
                \\[[patterns.count]]
                \\field = "f{d}"
                \\open = "("
                \\close = ")"
                \\separator = ","
                \\
            , .{i});
            try list.appendSlice(testing.allocator, chunk);
        }
        try expectErr("17 count tables", list.items, error.TooManyCountTables, "");
    }
}
