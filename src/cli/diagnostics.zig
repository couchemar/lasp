const Diagnostic = @import("../grammar/toml_access.zig").Diagnostic;
const Expected = @import("../grammar/toml_access.zig").Expected;
const GrammarError = @import("../grammar/types.zig").GrammarError;
const query_parser = @import("../query/parser.zig");
const std = @import("std");

/// The one place the `error: ` prefix is spliced in. Message strings carry none.
const error_prefix = "error: ";

/// Comptime line format: prefix + `fmt` + newline. Rejects a `fmt` that already
/// starts with `error:` so a second prefix cannot be written by accident.
pub fn errorLineFormat(comptime fmt: []const u8) []const u8 {
    comptime if (std.mem.startsWith(u8, fmt, "error:"))
        @compileError("error format must not start with \"error:\": " ++ fmt);
    return error_prefix ++ fmt ++ "\n";
}

/// The one place the `hint: ` prefix is spliced in. A hint is advisory stderr
/// text: it never changes stdout or the exit code.
const hint_prefix = "hint: ";
/// Comptime line format: prefix + `fmt` + newline. Rejects a `fmt` that already
/// starts with `hint:`.
pub fn hintLineFormat(comptime fmt: []const u8) []const u8 {
    comptime if (std.mem.startsWith(u8, fmt, "hint:"))
        @compileError("hint format must not start with \"hint:\": " ++ fmt);
    return hint_prefix ++ fmt ++ "\n";
}
/// Prints one prefixed hint line to stderr and returns.
pub fn reportHint(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(hintLineFormat(fmt), args);
}
/// Prints one prefixed error line to stderr and returns.
pub fn reportError(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(errorLineFormat(fmt), args);
}

/// Prints one prefixed error line to stderr and exits with code 1.
pub fn fatalError(comptime fmt: []const u8, args: anytype) noreturn {
    reportError(fmt, args);
    std.process.exit(1);
}
/// Prefix-free message body for a grammar error. For `WrongValueType` it names
/// the key path and the expected type from `diag`; every other error returns
/// its row's fixed message. A buffer that is too small (or empty) falls back
/// to the fixed message.
pub fn grammarErrorDetail(err: GrammarError, diag: *const Diagnostic, buf: []u8) []const u8 {
    const row = rowFor(err);
    return render(row, diag, buf) orelse row.message;
}

/// Whether a template using `{path}` formats when the diagnostic path is
/// empty (`.print`) or falls back to the fixed message (`.fallback`).
pub const EmptyPath = enum { fallback, print };

/// A detail template: fixed text with `{path}`, `{note}`, `{lo}` and `{hi}`
/// placeholders.
pub const Template = struct {
    text: []const u8,
    empty_path: EmptyPath = .fallback,
};

/// One `by_key` body: the last segment of the diagnostic path selects it.
pub const KeyBody = struct {
    key: []const u8,
    body: []const u8,
};

/// The detail form of a grammar message row.
pub const Detail = union(enum) {
    none,
    template: Template,
    by_key: []const KeyBody,
    by_expected,
};

/// One grammar error message row: the variant, its fixed message and its
/// optional diagnostic detail form.
pub const Row = struct {
    err: GrammarError,
    message: []const u8,
    detail: Detail = .none,
};

/// The one place grammar error message texts are authored, in `GrammarError`
/// declaration order.
pub const rows = [_]Row{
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
    .{ .err = error.InvalidCommentKinds, .message = "[comments.kinds] must be a table of kind name (1-32 bytes) to an array of prefix strings" },
    .{ .err = error.TooManyCommentKinds, .message = "[comments.kinds] too many kinds (max 8)" },
    .{ .err = error.CommentPrefixConflict, .message = "[comments] a prefix is listed twice, in `line` and a kind or in two kinds, or equals the block opener" },
    .{ .err = error.BlockDelimiterTooLong, .message = "[comments] block delimiter too long (max 8 bytes)" },
    .{ .err = error.InvalidTokenSection, .message = "[tokens] expected a part (string or one-key table) or a table with match = [...]", .detail = .{ .template = .{ .text = "[tokens] expected a part (string or one-key table) or a table with match = [...] at {path}" } } },
    .{ .err = error.DuplicateKindName, .message = "[tokens] duplicate kind name" },
    .{ .err = error.EmptyKindName, .message = "[tokens] kind name must not be empty" },
    .{ .err = error.InvalidCharSet, .message = "[tokens] invalid char set: ranges must run low-to-high by code point, use \\- for a literal '-' and \\\\ for a literal '\\' (other escapes are not allowed)" },
    .{ .err = error.RemovedRecognizer, .message = "[tokens] recognizer was removed; see AGENT_USAGE.md \"Tokens section\"", .detail = .{ .by_key = &.{
        .{ .key = "char_class_run", .body = "char_class_run was removed; use one_of, zero_or_more or one_or_more (see AGENT_USAGE.md \"Tokens section\")" },
        .{ .key = "number_run", .body = "number_run was removed; use match with optional parts" },
        .{ .key = "delimited_span", .body = "delimited_span was removed; use text and until" },
        .{ .key = "literal_set", .body = "literal_set was removed; use choice, or one_of for single bytes" },
    } } },
    .{ .err = error.UnknownPartKey, .message = "[tokens] unknown part key (parts: text, one_of, zero_or_more, one_or_more, optional, choice, until, fragment)", .detail = .{ .template = .{ .text = "[tokens] unknown part key at {path}" } } },
    .{ .err = error.AmbiguousPart, .message = "[tokens] a part has exactly one key", .detail = .{ .template = .{ .text = "[tokens] a part has exactly one key at {path}" } } },
    .{ .err = error.EmptyMatchList, .message = "[tokens] the list is empty", .detail = .{ .template = .{ .text = "[tokens] the list is empty at {path}" } } },
    .{ .err = error.EmptyText, .message = "[tokens] text must not be empty", .detail = .{ .template = .{ .text = "[tokens] text must not be empty at {path}" } } },
    .{ .err = error.EmptyCharSet, .message = "[tokens] empty character set", .detail = .{ .template = .{ .text = "[tokens] empty character set at {path}" } } },
    .{ .err = error.EmptyUntilClose, .message = "[tokens] until needs a non-empty close", .detail = .{ .template = .{ .text = "[tokens] until needs a non-empty close at {path}" } } },
    .{ .err = error.InvalidUntilEscape, .message = "[tokens] until escape must be exactly one character", .detail = .{ .template = .{ .text = "[tokens] until escape must be exactly one character at {path}" } } },
    .{ .err = error.UnknownFragment, .message = "[tokens] unknown fragment", .detail = .{ .template = .{ .text = "[tokens] unknown fragment \"{note}\" at {path}", .empty_path = .print } } },
    .{ .err = error.FragmentCycle, .message = "[tokens] fragment cycle", .detail = .{ .template = .{ .text = "[tokens] fragment cycle: {path}" } } },
    .{ .err = error.FragmentNameConflict, .message = "[tokens] fragment name conflict", .detail = .{ .template = .{ .text = "[tokens] fragment name conflict at {path}, the name is also a {note}", .empty_path = .print } } },
    .{ .err = error.NullableTokenExpression, .message = "[tokens] the match can accept nothing (a token must be at least one byte)", .detail = .{ .template = .{ .text = "[tokens] the match can accept nothing (a token must be at least one byte) at {path}" } } },
    .{ .err = error.TokenExpressionTooLarge, .message = "[tokens] match too large (max 255 instructions)", .detail = .{ .template = .{ .text = "[tokens] match too large (max 255 instructions) at {path}" } } },
    .{ .err = error.TokenExpressionTooDeep, .message = "[tokens] too deeply nested (max 32)", .detail = .{ .template = .{ .text = "[tokens] too deeply nested (max 32) at {path}" } } },
    .{ .err = error.UnknownTokenClass, .message = "[tokens] unknown class (identifier, keyword, symbol, string, number, operator, delimiter)", .detail = .{ .template = .{ .text = "[tokens] unknown class at {path} (identifier, keyword, symbol, string, number, operator, delimiter)", .empty_path = .print } } },
    .{ .err = error.KindClassConflict, .message = "[tokens] a kind named like a class must have that class", .detail = .{ .template = .{ .text = "[tokens] kind \"{path}\" is named like a class, so its class must be \"{path}\"", .empty_path = .print } } },
    .{ .err = error.UnknownPreset, .message = "extends: unknown preset (available: c_family)", .detail = .{ .template = .{ .text = "{note} extends: unknown preset \"{path}\" (available: c_family)", .empty_path = .print } } },
    .{ .err = error.ReservedKindName, .message = "[tokens] this name is reserved", .detail = .{ .template = .{ .text = "[tokens] kind name \"{path}\" is reserved (extends, remove, fragments)", .empty_path = .print } } },
    .{ .err = error.DeprecatedField, .message = "deprecated field (exclude/not_preceded_by), use [[patterns.constraints]] instead" },
    .{ .err = error.OutOfMemory, .message = "out of memory" },
    .{ .err = error.InvalidCountTable, .message = "[[patterns.count]] must declare non-empty field, open, close, and separator strings (1-8 bytes)" },
    .{ .err = error.TooManyCountTables, .message = "too many [[patterns.count]] tables (max 16)" },
    .{ .err = error.DuplicateCountField, .message = "[[patterns.count]] field duplicates a capture or earlier count field" },
    .{ .err = error.InvalidLeadingComment, .message = "[[patterns.leading_comment]] must declare non-empty kind (1-32 bytes) and field (1-64 bytes) strings; join is an optional 1-8 byte string" },
    .{ .err = error.TooManyLeadingComments, .message = "too many [[patterns.leading_comment]] tables (max 4)" },
    .{ .err = error.DuplicateLeadingCommentField, .message = "[[patterns.leading_comment]] field duplicates a capture, count, extent or earlier leading comment field" },
    .{ .err = error.UnknownCommentKind, .message = "[[patterns.leading_comment]] kind is not declared in [comments.kinds]" },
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
    .{ .err = error.ReservedCaptureName, .message = "invalid capture name: reserved for an event field", .detail = .{ .template = .{ .text = "invalid capture name '{path}': reserved for an event field", .empty_path = .print } } },
    .{ .err = error.ReservedFieldName, .message = "invalid field name: reserved for an event field", .detail = .{ .template = .{ .text = "invalid field name '{path}': reserved for an event field", .empty_path = .print } } },
    .{ .err = error.InvalidBracketPair, .message = "[brackets] a pair needs different open and close strings of 1-8 bytes, no text may appear in two pairs, at most 16 pairs, and extends/remove are not pair names" },
    .{ .err = error.InvalidNestKey, .message = "nest must be \"none\", \"all\" or an array of distinct [brackets] pair names, none sharing a text with the table's open/close" },
    .{ .err = error.ExtentNestWithoutBalanced, .message = "[[patterns.extent]] nest requires balanced mode (open/close)" },
    .{ .err = error.UnknownRemovedName, .message = "remove: no item to remove", .detail = .{ .template = .{ .text = "{note} \"{path}\" to remove", .empty_path = .print } } },
    .{ .err = error.RemoveWithoutExtends, .message = "remove needs extends: without extends the section has no base", .detail = .{ .template = .{ .text = "{note}: \"{path}\" needs extends: without extends the section has no base", .empty_path = .print } } },
    .{ .err = error.DeclaredAndRemoved, .message = "a name is declared and listed in remove", .detail = .{ .template = .{ .text = "{note} \"{path}\" is declared and listed in remove", .empty_path = .print } } },
    .{ .err = error.NotAscii, .message = "the value must be ASCII", .detail = .{ .template = .{ .text = "{path}: \"{note}\" must be ASCII (byte {lo} is not)" } } },
    .{ .err = error.WrongValueType, .message = "invalid value type", .detail = .by_expected },
};

/// Detail templates for `WrongValueType`, one per `Expected` value.
const wrong_type_templates = std.EnumArray(Expected, Template).init(.{
    .string = .{ .text = "invalid value for '{path}': expected a string", .empty_path = .print },
    .string_array = .{ .text = "invalid value for '{path}': expected an array of strings", .empty_path = .print },
    .integer = .{ .text = "invalid value for '{path}': expected an integer from {lo} to {hi}", .empty_path = .print },
    .number = .{ .text = "invalid value for '{path}': expected a number", .empty_path = .print },
    .boolean = .{ .text = "invalid value for '{path}': expected a boolean", .empty_path = .print },
    .table = .{ .text = "invalid value for '{path}': expected a table", .empty_path = .print },
    .table_array = .{ .text = "invalid value for '{path}': expected an array of tables", .empty_path = .print },
    .array = .{ .text = "invalid value for '{path}': expected an array", .empty_path = .print },
});

const placeholders = [_][]const u8{ "path", "note", "lo", "hi" };

fn isPlaceholder(name: []const u8) bool {
    for (placeholders) |placeholder| {
        if (std.mem.eql(u8, name, placeholder)) return true;
    }
    return false;
}

fn templateUsesPlaceholder(text: []const u8, placeholder: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != '{') continue;
        const close = std.mem.indexOfScalarPos(u8, text, i + 1, '}') orelse return false;
        if (std.mem.eql(u8, text[i + 1 .. close], placeholder)) return true;
        i = close;
    }
    return false;
}

/// True when any template body of `row` contains `{placeholder}`.
pub fn usesPlaceholder(row: Row, placeholder: []const u8) bool {
    return switch (row.detail) {
        .none => false,
        .template => |t| templateUsesPlaceholder(t.text, placeholder),
        .by_key => |bodies| blk: {
            for (bodies) |body| {
                if (templateUsesPlaceholder(body.body, placeholder)) break :blk true;
            }
            break :blk false;
        },
        .by_expected => blk: {
            for (wrong_type_templates.values) |t| {
                if (templateUsesPlaceholder(t.text, placeholder)) break :blk true;
            }
            break :blk false;
        },
    };
}

/// Appends `value` to `buf[*out..]`; false when the buffer is too small.
fn appendBytes(buf: []u8, out: *usize, value: []const u8) bool {
    if (buf.len - out.* < value.len) return false;
    @memcpy(buf[out.* .. out.* + value.len], value);
    out.* += value.len;
    return true;
}

/// Appends one decimal integer; false when the buffer is too small.
fn appendInt(buf: []u8, out: *usize, value: i64) bool {
    const written = std.fmt.bufPrint(buf[out.*..], "{d}", .{value}) catch return false;
    out.* += written.len;
    return true;
}

/// Fills `text` in one pass, replacing `{path}`, `{note}`, `{lo}` and `{hi}`.
/// Inserted text is copied, never rescanned. Returns null when the buffer is
/// too small.
pub fn fill(buf: []u8, text: []const u8, diag: *const Diagnostic) ?[]const u8 {
    var out: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '{') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '}')) |close| {
                const name = text[i + 1 .. close];
                if (std.mem.eql(u8, name, "path")) {
                    if (!appendBytes(buf, &out, diag.path())) return null;
                    i = close + 1;
                    continue;
                }
                if (std.mem.eql(u8, name, "note")) {
                    if (!appendBytes(buf, &out, diag.note())) return null;
                    i = close + 1;
                    continue;
                }
                if (std.mem.eql(u8, name, "lo")) {
                    if (!appendInt(buf, &out, diag.lo)) return null;
                    i = close + 1;
                    continue;
                }
                if (std.mem.eql(u8, name, "hi")) {
                    if (!appendInt(buf, &out, diag.hi)) return null;
                    i = close + 1;
                    continue;
                }
            }
        }
        if (!appendBytes(buf, &out, text[i .. i + 1])) return null;
        i += 1;
    }
    return buf[0..out];
}

/// Renders the detail body of `row`, or null when the fixed message should be
/// used.
fn render(row: Row, diag: *const Diagnostic, buf: []u8) ?[]const u8 {
    return switch (row.detail) {
        .none => null,
        .template => |t| {
            if (t.empty_path == .fallback and usesPlaceholder(row, "path") and diag.path().len == 0) return null;
            return fill(buf, t.text, diag);
        },
        .by_key => |bodies| {
            const path = diag.path();
            const key = if (std.mem.lastIndexOfScalar(u8, path, '.')) |dot| path[dot + 1 ..] else path;
            for (bodies) |body| {
                if (std.mem.eql(u8, body.key, key)) return fill(buf, body.body, diag);
            }
            return null;
        },
        .by_expected => {
            const template = wrong_type_templates.get(diag.expected);
            return fill(buf, template.text, diag);
        },
    };
}

/// The row for `err`. The table is validated at compile time, so every
/// `GrammarError` variant has one.
fn rowFor(err: GrammarError) Row {
    for (rows) |row| {
        if (row.err == err) return row;
    }
    unreachable;
}

pub const ProblemKind = enum {
    missing_variant,
    extra_variant,
    duplicate_variant,
    empty_message,
    error_prefix,
    empty_template,
    bad_placeholder,
    unbalanced_brace,
    empty_key,
    duplicate_key,
};

pub const Problem = struct {
    kind: ProblemKind,
    variant: []const u8 = "",
    detail: []const u8 = "",
};

fn validateTemplate(variant: []const u8, text: []const u8) ?Problem {
    if (text.len == 0) return .{ .kind = .empty_template, .variant = variant };
    if (std.mem.startsWith(u8, text, "error:")) return .{ .kind = .error_prefix, .variant = variant, .detail = text };
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '{') {
            const close = std.mem.indexOfScalarPos(u8, text, i + 1, '}') orelse return .{ .kind = .unbalanced_brace, .variant = variant, .detail = text };
            const name = text[i + 1 .. close];
            if (std.mem.indexOfScalar(u8, name, '{') != null) return .{ .kind = .unbalanced_brace, .variant = variant, .detail = text };
            if (!isPlaceholder(name)) return .{ .kind = .bad_placeholder, .variant = variant, .detail = name };
            i = close;
        } else if (text[i] == '}') {
            return .{ .kind = .unbalanced_brace, .variant = variant, .detail = text };
        }
    }
    return null;
}

/// Validates a message table: one row per `GrammarError` variant, no unknown
/// rows, non-empty prefix-free texts, valid template placeholders/braces and
/// non-empty unique `by_key` keys.
pub fn validateRows(rows_slice: []const Row) ?Problem {
    @setEvalBranchQuota(20000);
    inline for (@typeInfo(GrammarError).error_set.?) |info| {
        const value = @field(GrammarError, info.name);
        var count: usize = 0;
        for (rows_slice) |row| {
            if (row.err == value) count += 1;
        }
        if (count == 0) return .{ .kind = .missing_variant, .variant = info.name };
        if (count > 1) return .{ .kind = .duplicate_variant, .variant = info.name };
    }
    for (rows_slice) |row| {
        const variant = @errorName(row.err);
        var member = false;
        inline for (@typeInfo(GrammarError).error_set.?) |info| {
            if (row.err == @field(GrammarError, info.name)) member = true;
        }
        if (!member) return .{ .kind = .extra_variant, .variant = variant };
        if (row.message.len == 0) return .{ .kind = .empty_message, .variant = variant };
        if (std.mem.startsWith(u8, row.message, "error:")) return .{ .kind = .error_prefix, .variant = variant, .detail = row.message };
        switch (row.detail) {
            .none => {},
            .template => |t| {
                if (validateTemplate(variant, t.text)) |problem| return problem;
            },
            .by_key => |bodies| {
                for (bodies, 0..) |body, i| {
                    if (body.key.len == 0) return .{ .kind = .empty_key, .variant = variant };
                    for (bodies[0..i]) |prev| {
                        if (std.mem.eql(u8, prev.key, body.key)) return .{ .kind = .duplicate_key, .variant = variant, .detail = body.key };
                    }
                    if (validateTemplate(variant, body.body)) |problem| return problem;
                }
            },
            .by_expected => {
                for (wrong_type_templates.values) |t| {
                    if (validateTemplate(variant, t.text)) |problem| return problem;
                }
            },
        }
    }
    return null;
}

fn problemText(comptime p: Problem) []const u8 {
    return switch (p.kind) {
        .missing_variant => std.fmt.comptimePrint("grammar message table: no row for GrammarError.{s}", .{p.variant}),
        .extra_variant => std.fmt.comptimePrint("grammar message table: row for unknown GrammarError.{s}", .{p.variant}),
        .duplicate_variant => std.fmt.comptimePrint("grammar message table: duplicate row for GrammarError.{s}", .{p.variant}),
        .empty_message => std.fmt.comptimePrint("grammar message table: GrammarError.{s} has an empty message", .{p.variant}),
        .error_prefix => std.fmt.comptimePrint("grammar message table: GrammarError.{s} starts with \"error:\": {s}", .{ p.variant, p.detail }),
        .empty_template => std.fmt.comptimePrint("grammar message table: GrammarError.{s} has an empty template", .{p.variant}),
        .bad_placeholder => std.fmt.comptimePrint("grammar message table: GrammarError.{s} template has unknown placeholder {{{s}}}", .{ p.variant, p.detail }),
        .unbalanced_brace => std.fmt.comptimePrint("grammar message table: GrammarError.{s} template has an unbalanced brace: {s}", .{ p.variant, p.detail }),
        .empty_key => std.fmt.comptimePrint("grammar message table: GrammarError.{s} by_key has an empty key", .{p.variant}),
        .duplicate_key => std.fmt.comptimePrint("grammar message table: GrammarError.{s} by_key repeats key \"{s}\"", .{ p.variant, p.detail }),
    };
}

comptime {
    if (validateRows(&rows)) |problem| @compileError(problemText(problem));
}

/// Prefix-free message body for an error from `query_parser.parse`.
pub fn selectorErrorMessage(err: query_parser.ParseError) []const u8 {
    return switch (err) {
        error.EmptySelector => "empty selector string",
        error.UnclosedBracket => "unclosed bracket in selector",
        error.MissingFieldName => "missing field name in attribute condition",
        error.MissingOperator => "missing or invalid operator in attribute condition",
        error.MissingValue => "missing value in attribute condition",
        error.UnclosedQuote => "unclosed quote in attribute value",
        error.InvalidOperator => "invalid operator, expected '=', '!=', '>', '>=', '<', '<=', '~=', '^=', or '$='",
        error.ExpectedQuotedValue => "substring operators (~=, ^=, $=) require a quoted string value",
        error.InvalidNumericValue => "invalid numeric value",
        error.UnexpectedCharacter => "unexpected character in selector",
        error.OutOfMemory => "out of memory",
    };
}

/// One-line fatal for a `<line>` that is not a positive integer.
pub fn fatalInvalidLine(text: []const u8) noreturn {
    fatalError("invalid line '{s}', expected a positive integer", .{text});
}

/// One-line fatal for a `<line>` past the end of the source.
pub fn fatalLinePastEnd(line: u64, count: u64) noreturn {
    fatalError("line {d} is past the end of the file ({d} lines)", .{ line, count });
}

/// One lint finding (the row type for `lasp check` output).
pub const LintFinding = struct {
    pattern_index: usize,
    pattern_type: []const u8,
    word: []const u8,
    uses: usize,
};

/// Renders one lint finding line (stdout, no "error:" prefix). The one line-format site.
pub fn formatLintFinding(w: *std.Io.Writer, f: LintFinding) std.Io.Writer.Error!void {
    const use_word: []const u8 = if (f.uses == 1) "use" else "uses";
    return w.print("WARNING pattern {d} ({s}): \"{s}\" is not declared in [keywords] ({d} {s}); declare it, or write \"{s}:IDENTIFIER\" if it is a plain identifier", .{
        f.pattern_index,
        f.pattern_type,
        f.word,
        f.uses,
        use_word,
        f.word,
    });
}
