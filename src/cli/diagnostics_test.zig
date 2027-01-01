const std = @import("std");
const testing = std.testing;
const diag_mod = @import("diagnostics.zig");
const loader = @import("../grammar/loader.zig");

const Diagnostic = loader.Diagnostic;
const fatalError = diag_mod.fatalError;
const grammarErrorDetail = diag_mod.grammarErrorDetail;
/// An empty diagnostic: with a zero-length buffer `grammarErrorDetail` returns
/// the row's fixed message, the same fallback production uses.
const empty_diag: Diagnostic = .{};
const selectorErrorMessage = diag_mod.selectorErrorMessage;

test "grammarErrorDetail: one message per expected type" {
    var buf: [256]u8 = undefined;
    var d: Diagnostic = .{};
    d.set("k", .string, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a string", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .string_array, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an array of strings", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .integer, 0, 255);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an integer from 0 to 255", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .number, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a number", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .boolean, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a boolean", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .table, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a table", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .table_array, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an array of tables", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .array, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an array", grammarErrorDetail(error.WrongValueType, &d, &buf));
}

test "grammarErrorDetail: small buffer falls back, other errors unchanged" {
    var small: [4]u8 = undefined;
    var d: Diagnostic = .{};
    d.set("patterns[].type", .string, 0, 0);
    try std.testing.expectEqualStrings("invalid value type", grammarErrorDetail(error.WrongValueType, &d, &small));
    try std.testing.expectEqualStrings(grammarErrorDetail(error.InvalidConstraintDepth, &empty_diag, &[_]u8{}), grammarErrorDetail(error.InvalidConstraintDepth, &d, &small));
}

test "selectorErrorMessage: nine-operator and generic numeric text" {
    try std.testing.expectEqualStrings(
        "invalid operator, expected '=', '!=', '>', '>=', '<', '<=', '~=', '^=', or '$='",
        selectorErrorMessage(error.InvalidOperator),
    );
    try std.testing.expectEqualStrings("invalid numeric value", selectorErrorMessage(error.InvalidNumericValue));
}

const ta = @import("../grammar/toml_access.zig");
const types = @import("../grammar/types.zig");

const MsgCase = struct { err: types.GrammarError, message: []const u8 };
const msg_cases = [_]MsgCase{
    .{ .err = error.InvalidToml, .message = "invalid TOML syntax in grammar file" },
    .{ .err = error.MissingPatterns, .message = "grammar file missing required [[patterns]] section" },
    .{ .err = error.EmptyPatternSequence, .message = "pattern has empty sequence" },
    .{ .err = error.InvalidCaptureFormat, .message = "invalid capture format, expected $name:IDENTIFIER" },
    .{ .err = error.InvalidPositionValue, .message = "invalid position value, expected 'start'" },
    .{ .err = error.InvalidWeightValue, .message = "invalid weight value, weights must be finite and non-negative, and min_confidence must be between 0 and 1" },
    .{ .err = error.InvalidPriorValue, .message = "invalid prior value, prior must be greater than 0.0 and at most 2.0" },
    .{ .err = error.InvalidKindName, .message = "invalid kind name, expected IDENTIFIER, NUMBER, or STRING" },
    .{ .err = error.InvalidConstraintType, .message = "invalid constraint type" },
    .{ .err = error.InvalidConstraintDepth, .message = "invalid constraint depth (expected an integer from 0 to 255)" },
    .{ .err = error.InvalidConstraintField, .message = "invalid constraint field" },
    .{ .err = error.InvalidConstraintValues, .message = "invalid constraint values" },
    .{ .err = error.InvalidCommentLineType, .message = "[comments] line must be an array of strings" },
    .{ .err = error.InvalidCommentBlockType, .message = "[comments] block_open/block_close must be strings" },
    .{ .err = error.UnpairedBlockDelimiter, .message = "[comments] block_open and block_close must both be present or both absent" },
    .{ .err = error.CommentPrefixTooLong, .message = "[comments] line prefix too long (max 8 bytes)" },
    .{ .err = error.TooManyLinePrefixes, .message = "[comments] too many line prefixes (max 16)" },
    .{ .err = error.BlockDelimiterTooLong, .message = "[comments] block delimiter too long (max 8 bytes)" },
    .{ .err = error.InvalidTokenSection, .message = "[tokens] expected a part (string or one-key table) or a table with match = [...]" },
    .{ .err = error.DuplicateKindName, .message = "[tokens] duplicate kind name" },
    .{ .err = error.EmptyKindName, .message = "[tokens] kind name must not be empty" },
    .{ .err = error.InvalidCharSet, .message = "[tokens] invalid char set: ranges must run low-to-high by code point, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed)" },
    .{ .err = error.RemovedRecognizer, .message = "[tokens] recognizer was removed; see AGENT_USAGE.md \"Tokens section\"" },
    .{ .err = error.UnknownPartKey, .message = "[tokens] unknown part key (parts: text, one_of, zero_or_more, one_or_more, optional, choice, until, fragment)" },
    .{ .err = error.AmbiguousPart, .message = "[tokens] a part has exactly one key" },
    .{ .err = error.EmptyMatchList, .message = "[tokens] the list is empty" },
    .{ .err = error.EmptyText, .message = "[tokens] text must not be empty" },
    .{ .err = error.EmptyCharSet, .message = "[tokens] empty character set" },
    .{ .err = error.EmptyUntilClose, .message = "[tokens] until needs a non-empty close" },
    .{ .err = error.InvalidUntilEscape, .message = "[tokens] until escape must be exactly one character" },
    .{ .err = error.UnknownFragment, .message = "[tokens] unknown fragment" },
    .{ .err = error.FragmentCycle, .message = "[tokens] fragment cycle" },
    .{ .err = error.FragmentNameConflict, .message = "[tokens] fragment name conflict" },
    .{ .err = error.NullableTokenExpression, .message = "[tokens] the match can accept nothing (a token must be at least one byte)" },
    .{ .err = error.TokenExpressionTooLarge, .message = "[tokens] match too large (max 255 instructions)" },
    .{ .err = error.TokenExpressionTooDeep, .message = "[tokens] too deeply nested (max 32)" },
    .{ .err = error.UnknownTokenClass, .message = "[tokens] unknown class (identifier, keyword, symbol, string, number, operator, delimiter)" },
    .{ .err = error.KindClassConflict, .message = "[tokens] a kind named like a class must have that class" },
    .{ .err = error.UnknownPreset, .message = "extends: unknown preset (available: c_family)" },
    .{ .err = error.ReservedKindName, .message = "[tokens] this name is reserved" },
    .{ .err = error.DeprecatedField, .message = "deprecated field (exclude/not_preceded_by), use [[patterns.constraints]] instead" },
    .{ .err = error.OutOfMemory, .message = "out of memory" },
    .{ .err = error.InvalidCountTable, .message = "[[patterns.count]] must declare non-empty field, open, close, and separator strings (1-8 bytes)" },
    .{ .err = error.TooManyCountTables, .message = "too many [[patterns.count]] tables (max 16)" },
    .{ .err = error.DuplicateCountField, .message = "[[patterns.count]] field duplicates a capture or earlier count field" },
    .{ .err = error.InvalidCaptureTable, .message = "[[patterns.capture]] must declare a non-empty field and at least one of separator/suffix (1-8 bytes)" },
    .{ .err = error.UnknownCaptureField, .message = "[[patterns.capture]] field is not a declared capture" },
    .{ .err = error.DuplicateCaptureField, .message = "[[patterns.capture]] duplicate table for the same field" },
    .{ .err = error.ParenthesizedCaptureParam, .message = "parenthesized capture parameters are removed; use [[patterns.capture]] tables" },
    .{ .err = error.ExtentModeConflict, .message = "[[patterns.extent]] cannot combine terminator with open/close" },
    .{ .err = error.ExtentNoMode, .message = "[[patterns.extent]] must declare balanced open/close or a terminator" },
    .{ .err = error.ExtentIncompleteBalanced, .message = "[[patterns.extent]] balanced mode requires both open and close" },
    .{ .err = error.InvalidExtentField, .message = "[[patterns.extent]] field must be 1-64 bytes" },
    .{ .err = error.InvalidExtentDelimiter, .message = "[[patterns.extent]] open/close/terminator must be 1-8 bytes" },
    .{ .err = error.DuplicateExtentField, .message = "[[patterns.extent]] field duplicates a capture or count field" },
    .{ .err = error.ExtentAtColumnWithoutTerminator, .message = "[[patterns.extent]] at_column requires terminator mode" },
    .{ .err = error.InvalidExtentAtColumn, .message = "[[patterns.extent]] at_column must be an integer in 0..65535" },
    .{ .err = error.TooManyExtentTables, .message = "at most one [[patterns.extent]] table per pattern" },
    .{ .err = error.InvalidExtensionsList, .message = "[language] extensions must be an array of non-empty strings" },
    .{ .err = error.EmptyLanguageName, .message = "invalid value for '[language] name': expected a non-empty string" },
    .{ .err = error.InvalidLanguageRole, .message = "invalid value for '[language] role': expected \"prose\"" },
    .{ .err = error.EmbedWithoutExtent, .message = "invalid [[patterns.embed]]: the pattern has no [[patterns.extent]]" },
    .{ .err = error.DuplicateEmbedTable, .message = "at most one [[patterns.embed]] table is allowed per pattern" },
    .{ .err = error.EmbedLabelNotCapture, .message = "invalid [[patterns.embed]] label: it must name a capture of the pattern" },
    .{ .err = error.InvalidEmbedFrom, .message = "invalid value for '[[patterns.embed]] from': expected \"next_line\" or \"end\"" },
    .{ .err = error.TerminatorCaptureNotCapture, .message = "invalid '[[patterns.extent]] terminator_capture': it must name a capture of the pattern" },
    .{ .err = error.TerminatorCaptureConflict, .message = "[[patterns.extent]] cannot combine terminator_capture with terminator or open/close" },
    .{ .err = error.ReservedCaptureName, .message = "invalid capture name: reserved for an event field" },
    .{ .err = error.ReservedFieldName, .message = "invalid field name: reserved for an event field" },
    .{ .err = error.InvalidBracketPair, .message = "[brackets] a pair needs different open and close strings of 1-8 bytes, no text may appear in two pairs, at most 16 pairs, and extends/remove are not pair names" },
    .{ .err = error.InvalidNestKey, .message = "nest must be \"none\", \"all\" or an array of distinct [brackets] pair names, none sharing a text with the table's open/close" },
    .{ .err = error.ExtentNestWithoutBalanced, .message = "[[patterns.extent]] nest requires balanced mode (open/close)" },
    .{ .err = error.WrongValueType, .message = "invalid value type" },
};

test "grammar messages: every variant" {
    try testing.expectEqual(@as(usize, 74 - 1), msg_cases.len);
    for (msg_cases) |c| try testing.expectEqualStrings(c.message, grammarErrorDetail(c.err, &empty_diag, &[_]u8{}));
}

const DetailCase = struct { err: types.GrammarError, filled: []const u8, empty: []const u8, small: []const u8 };
const detail_cases = [_]DetailCase{
    .{ .err = error.InvalidTokenSection, .filled = "[tokens] expected a part (string or one-key table) or a table with match = [...] at a.b.c", .empty = "[tokens] expected a part (string or one-key table) or a table with match = [...]", .small = "[tokens] expected a part (string or one-key table) or a table with match = [...]" },
    .{ .err = error.RemovedRecognizer, .filled = "[tokens] recognizer was removed; see AGENT_USAGE.md \"Tokens section\"", .empty = "[tokens] recognizer was removed; see AGENT_USAGE.md \"Tokens section\"", .small = "[tokens] recognizer was removed; see AGENT_USAGE.md \"Tokens section\"" },
    .{ .err = error.UnknownPartKey, .filled = "[tokens] unknown part key at a.b.c", .empty = "[tokens] unknown part key (parts: text, one_of, zero_or_more, one_or_more, optional, choice, until, fragment)", .small = "[tokens] unknown part key (parts: text, one_of, zero_or_more, one_or_more, optional, choice, until, fragment)" },
    .{ .err = error.AmbiguousPart, .filled = "[tokens] a part has exactly one key at a.b.c", .empty = "[tokens] a part has exactly one key", .small = "[tokens] a part has exactly one key" },
    .{ .err = error.EmptyMatchList, .filled = "[tokens] the list is empty at a.b.c", .empty = "[tokens] the list is empty", .small = "[tokens] the list is empty" },
    .{ .err = error.EmptyText, .filled = "[tokens] text must not be empty at a.b.c", .empty = "[tokens] text must not be empty", .small = "[tokens] text must not be empty" },
    .{ .err = error.EmptyCharSet, .filled = "[tokens] empty character set at a.b.c", .empty = "[tokens] empty character set", .small = "[tokens] empty character set" },
    .{ .err = error.EmptyUntilClose, .filled = "[tokens] until needs a non-empty close at a.b.c", .empty = "[tokens] until needs a non-empty close", .small = "[tokens] until needs a non-empty close" },
    .{ .err = error.InvalidUntilEscape, .filled = "[tokens] until escape must be exactly one character at a.b.c", .empty = "[tokens] until escape must be exactly one character", .small = "[tokens] until escape must be exactly one character" },
    .{ .err = error.UnknownFragment, .filled = "[tokens] unknown fragment \"n\" at a.b.c", .empty = "[tokens] unknown fragment \"\" at ", .small = "[tokens] unknown fragment" },
    .{ .err = error.FragmentCycle, .filled = "[tokens] fragment cycle: a.b.c", .empty = "[tokens] fragment cycle", .small = "[tokens] fragment cycle" },
    .{ .err = error.FragmentNameConflict, .filled = "[tokens] fragment name conflict at a.b.c, the name is also a n", .empty = "[tokens] fragment name conflict at , the name is also a ", .small = "[tokens] fragment name conflict" },
    .{ .err = error.NullableTokenExpression, .filled = "[tokens] the match can accept nothing (a token must be at least one byte) at a.b.c", .empty = "[tokens] the match can accept nothing (a token must be at least one byte)", .small = "[tokens] the match can accept nothing (a token must be at least one byte)" },
    .{ .err = error.TokenExpressionTooLarge, .filled = "[tokens] match too large (max 255 instructions) at a.b.c", .empty = "[tokens] match too large (max 255 instructions)", .small = "[tokens] match too large (max 255 instructions)" },
    .{ .err = error.TokenExpressionTooDeep, .filled = "[tokens] too deeply nested (max 32) at a.b.c", .empty = "[tokens] too deeply nested (max 32)", .small = "[tokens] too deeply nested (max 32)" },
    .{ .err = error.UnknownTokenClass, .filled = "[tokens] unknown class at a.b.c (identifier, keyword, symbol, string, number, operator, delimiter)", .empty = "[tokens] unknown class at  (identifier, keyword, symbol, string, number, operator, delimiter)", .small = "[tokens] unknown class (identifier, keyword, symbol, string, number, operator, delimiter)" },
    .{ .err = error.KindClassConflict, .filled = "[tokens] kind \"a.b.c\" is named like a class, so its class must be \"a.b.c\"", .empty = "[tokens] kind \"\" is named like a class, so its class must be \"\"", .small = "[tokens] a kind named like a class must have that class" },
    .{ .err = error.UnknownPreset, .filled = "n extends: unknown preset \"a.b.c\" (available: c_family)", .empty = " extends: unknown preset \"\" (available: c_family)", .small = "extends: unknown preset (available: c_family)" },
    .{ .err = error.UnknownRemovedName, .filled = "n \"a.b.c\" to remove", .empty = " \"\" to remove", .small = "remove: no item to remove" },
    .{ .err = error.RemoveWithoutExtends, .filled = "n: \"a.b.c\" needs extends: without extends the section has no base", .empty = ": \"\" needs extends: without extends the section has no base", .small = "remove needs extends: without extends the section has no base" },
    .{ .err = error.DeclaredAndRemoved, .filled = "n \"a.b.c\" is declared and listed in remove", .empty = " \"\" is declared and listed in remove", .small = "a name is declared and listed in remove" },
    .{ .err = error.ReservedKindName, .filled = "[tokens] kind name \"a.b.c\" is reserved (extends, remove, fragments)", .empty = "[tokens] kind name \"\" is reserved (extends, remove, fragments)", .small = "[tokens] this name is reserved" },
    .{ .err = error.ReservedCaptureName, .filled = "invalid capture name 'a.b.c': reserved for an event field", .empty = "invalid capture name '': reserved for an event field", .small = "invalid capture name: reserved for an event field" },
    .{ .err = error.ReservedFieldName, .filled = "invalid field name 'a.b.c': reserved for an event field", .empty = "invalid field name '': reserved for an event field", .small = "invalid field name: reserved for an event field" },
};

test "grammar messages: detail forms (filled, empty, 4-byte buffer)" {
    try testing.expectEqual(@as(usize, 24), detail_cases.len);
    var filled: Diagnostic = .{};
    filled.set("a.b.c", .string, 7, 9);
    filled.setNote("n");
    var empty: Diagnostic = .{};
    var buf: [256]u8 = undefined;
    var small: [4]u8 = undefined;
    for (detail_cases) |c| {
        try testing.expectEqualStrings(c.filled, grammarErrorDetail(c.err, &filled, &buf));
        try testing.expectEqualStrings(c.empty, grammarErrorDetail(c.err, &empty, &buf));
        try testing.expectEqualStrings(c.small, grammarErrorDetail(c.err, &filled, &small));
    }
}

const RemovedCase = struct { path: []const u8, body: []const u8 };
const removed_cases = [_]RemovedCase{
    .{ .path = "a.b.char_class_run", .body = "char_class_run was removed; use one_of, zero_or_more or one_or_more (see AGENT_USAGE.md \"Tokens section\")" },
    .{ .path = "a.b.number_run", .body = "number_run was removed; use match with optional parts" },
    .{ .path = "a.b.delimited_span", .body = "delimited_span was removed; use text and until" },
    .{ .path = "a.b.literal_set", .body = "literal_set was removed; use choice, or one_of for single bytes" },
    .{ .path = "a.b.c", .body = "[tokens] recognizer was removed; see AGENT_USAGE.md \"Tokens section\"" },
};

test "grammar messages: RemovedRecognizer key bodies" {
    try testing.expectEqual(@as(usize, 5), removed_cases.len);
    var buf: [256]u8 = undefined;
    for (removed_cases) |c| {
        var d: Diagnostic = .{};
        d.set(c.path, .string, 0, 0);
        try testing.expectEqualStrings(c.body, grammarErrorDetail(error.RemovedRecognizer, &d, &buf));
    }
}

const WrongTypeCase = struct { expected: ta.Expected, filled: []const u8, empty: []const u8, small: []const u8 };
const wrong_type_cases = [_]WrongTypeCase{
    .{ .expected = .string, .filled = "invalid value for 'a.b.c': expected a string", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .string_array, .filled = "invalid value for 'a.b.c': expected an array of strings", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .integer, .filled = "invalid value for 'a.b.c': expected an integer from 7 to 9", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .number, .filled = "invalid value for 'a.b.c': expected a number", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .boolean, .filled = "invalid value for 'a.b.c': expected a boolean", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .table, .filled = "invalid value for 'a.b.c': expected a table", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .table_array, .filled = "invalid value for 'a.b.c': expected an array of tables", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
    .{ .expected = .array, .filled = "invalid value for 'a.b.c': expected an array", .empty = "invalid value for '': expected a string", .small = "invalid value type" },
};

test "grammar messages: WrongValueType expected types" {
    try testing.expectEqual(@as(usize, 8), wrong_type_cases.len);
    var d: Diagnostic = .{};
    var empty: Diagnostic = .{};
    var buf: [256]u8 = undefined;
    var buf2: [256]u8 = undefined;
    var small: [4]u8 = undefined;
    for (wrong_type_cases) |c| {
        d.set("a.b.c", c.expected, 7, 9);
        try testing.expectEqualStrings(c.filled, grammarErrorDetail(error.WrongValueType, &d, &buf));
        try testing.expectEqualStrings(c.empty, grammarErrorDetail(error.WrongValueType, &empty, &buf2));
        try testing.expectEqualStrings(c.small, grammarErrorDetail(error.WrongValueType, &d, &small));
    }
}

fn expectProblem(problem: ?diag_mod.Problem, kind: diag_mod.ProblemKind, variant: []const u8) !void {
    const p = problem orelse return error.ExpectedProblem;
    try testing.expectEqual(kind, p.kind);
    try testing.expectEqualStrings(variant, p.variant);
}

test "grammar messages: validateRows names each bad-table case" {
    try testing.expect(diag_mod.validateRows(&diag_mod.rows) == null);

    // Missing row: drop the first row (InvalidToml).
    try expectProblem(diag_mod.validateRows(diag_mod.rows[1..]), .missing_variant, "InvalidToml");

    // Duplicate row: append a second InvalidToml row.
    var duplicate: [diag_mod.rows.len + 1]diag_mod.Row = undefined;
    for (0..diag_mod.rows.len) |i| duplicate[i] = diag_mod.rows[i];
    duplicate[diag_mod.rows.len] = diag_mod.rows[0];
    try expectProblem(diag_mod.validateRows(&duplicate), .duplicate_variant, "InvalidToml");

    var bad = diag_mod.rows;
    bad[0].detail = .{ .template = .{ .text = "bad {bogus}" } };
    try expectProblem(diag_mod.validateRows(&bad), .bad_placeholder, "InvalidToml");

    bad[0].detail = .{ .template = .{ .text = "bad {path" } };
    try expectProblem(diag_mod.validateRows(&bad), .unbalanced_brace, "InvalidToml");

    bad[0].message = "error: prefixed";
    try expectProblem(diag_mod.validateRows(&bad), .error_prefix, "InvalidToml");

    const bodies = [_]diag_mod.KeyBody{
        .{ .key = "same", .body = "first" },
        .{ .key = "same", .body = "second" },
    };
    bad[0].message = "invalid TOML syntax in grammar file";
    bad[0].detail = .{ .by_key = &bodies };
    try expectProblem(diag_mod.validateRows(&bad), .duplicate_key, "InvalidToml");
}

test "grammar messages: fill replaces each placeholder once, without rescanning" {
    var d: Diagnostic = .{};
    d.set("a.b", .integer, 7, 9);
    d.setNote("n");
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("p=a.b n=n lo=7 hi=9", diag_mod.fill(&buf, "p={path} n={note} lo={lo} hi={hi}", &d).?);

    d.set("{note}", .string, 0, 0);
    try testing.expectEqualStrings("x={note}", diag_mod.fill(&buf, "x={path}", &d).?);

    var small: [4]u8 = undefined;
    try testing.expect(diag_mod.fill(&small, "x={path}", &d) == null);
}

test "grammar messages: 84 rows, 26 detail forms, 58 path-less variants" {
    try testing.expectEqual(@as(usize, 84), diag_mod.rows.len);
    var details: usize = 0;
    for (diag_mod.rows) |row| {
        switch (row.detail) {
            .none => {},
            else => details += 1,
        }
    }
    try testing.expectEqual(@as(usize, 26), details);
    try testing.expectEqual(@as(usize, 58), diag_mod.rows.len - details);
}

test "formatLintFinding: uses = 1" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try diag_mod.formatLintFinding(&aw.writer, .{
        .pattern_index = 0,
        .pattern_type = "function",
        .word = "func",
        .uses = 1,
    });
    try testing.expectEqualStrings(
        "WARNING pattern 0 (function): \"func\" is not declared in [keywords] (1 use); declare it, or write \"func:IDENTIFIER\" if it is a plain identifier",
        aw.written(),
    );
}

test "formatLintFinding: uses > 1" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try diag_mod.formatLintFinding(&aw.writer, .{
        .pattern_index = 0,
        .pattern_type = "first",
        .word = "repeat",
        .uses = 2,
    });
    try testing.expectEqualStrings(
        "WARNING pattern 0 (first): \"repeat\" is not declared in [keywords] (2 uses); declare it, or write \"repeat:IDENTIFIER\" if it is a plain identifier",
        aw.written(),
    );
}
