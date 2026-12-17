//! The Schema_Table: the grammar keys of the flat sections (root keys,
//! `[language]`, `[keywords]`, `[blocks]`, `[comments]`, `[weights]`) as
//! data. The loader builds its `toml_access.Key` values from these rows
//! (`LoadCtx.key`) and keeps its own read order and checks; the rows only
//! name the key, its display path, its TOML type and the error a bad value
//! raises. `[[patterns]]`, its sub-tables and `[tokens]` stay hand-written
//! in the loader.
//!
//! A named module that imports `std` only, so the docs generator can reach
//! it; an error variant is therefore named as a string and turned into the
//! `GrammarError` value on the loader side, where a wrong name is a compile
//! error.
const std = @import("std");

/// The TOML type a key holds. Documents the key; it does not select the
/// accessor the loader calls.
pub const ValueKind = enum { string, string_array, integer, number, boolean, table, table_array, array, removed };

pub const KeyRow = struct {
    name: []const u8,
    /// Display path in the `WrongValueType` message; required when `err`
    /// is `"WrongValueType"`, empty otherwise.
    path: []const u8 = "",
    kind: ValueKind,
    /// The `GrammarError` variant a value of the wrong type raises.
    err: []const u8 = "WrongValueType",
    /// Meaning and default, one line; limits stay in the prose docs.
    doc: []const u8,
};

/// A table whose key names are author-chosen (`[keywords]`): every key has
/// this kind and its display path is `path_prefix` plus the key.
pub const OpenKeys = struct {
    /// The key cell of the generated docs row (`<category>`).
    placeholder: []const u8,
    kind: ValueKind,
    path_prefix: []const u8,
    doc: []const u8,
};

pub const Table = struct {
    id: []const u8,
    header: []const u8,
    keys: []const KeyRow,
    open_keys: ?OpenKeys = null,
};

pub const root = Table{ .id = "root", .header = "(top level)", .keys = &.{
    .{ .name = "language", .path = "language", .kind = .table, .doc = "Language metadata: association name, file extensions, role." },
    .{ .name = "keywords", .path = "keywords", .kind = .table, .doc = "Keyword lists by category; listed words tokenize as keywords." },
    .{ .name = "tokens", .path = "tokens", .kind = .table, .doc = "The token vocabulary; absent means the c_family Preset." },
    .{ .name = "patterns", .path = "patterns", .kind = .table_array, .doc = "The structural patterns; at least one is required." },
    .{ .name = "blocks", .path = "blocks", .kind = .table, .doc = "Block delimiters or indentation blocks." },
    .{ .name = "comments", .path = "comments", .kind = .table, .doc = "Comment syntax; absent means `//`, `#` and `/* */`." },
    .{ .name = "weights", .path = "weights", .kind = .table, .doc = "Evidence weights for confidence scoring." },
} };

pub const language = Table{ .id = "language", .header = "[language]", .keys = &.{
    .{ .name = "name", .path = "[language] name", .kind = .string, .doc = "Language association: a non-empty string naming the language, not the grammar." },
    .{ .name = "extensions", .kind = .string_array, .err = "InvalidExtensionsList", .doc = "File-name suffixes the grammar applies to in directory mode; absent or empty matches no files." },
    .{ .name = "role", .path = "[language] role", .kind = .string, .doc = "`\"prose\"` marks a prose detector that never competes as a language." },
} };

pub const keywords = Table{ .id = "keywords", .header = "[keywords]", .keys = &.{}, .open_keys = .{
    .placeholder = "<category>",
    .kind = .string_array,
    .path_prefix = "[keywords] ",
    .doc = "Any category name: a list of words that tokenize as keywords.",
} };

pub const blocks = Table{ .id = "blocks", .header = "[blocks]", .keys = &.{
    .{ .name = "open", .path = "[blocks] open", .kind = .string, .doc = "Block opening delimiter; empty means absent." },
    .{ .name = "close", .path = "[blocks] close", .kind = .string, .doc = "Block closing delimiter; empty means absent." },
    .{ .name = "indentation", .path = "[blocks] indentation", .kind = .boolean, .doc = "Indentation-based blocks; default false." },
} };

pub const comments = Table{ .id = "comments", .header = "[comments]", .keys = &.{
    .{ .name = "line", .kind = .string_array, .err = "InvalidCommentLineType", .doc = "Line comment prefixes; empty entries are skipped." },
    .{ .name = "kinds", .kind = .table, .err = "InvalidCommentKinds", .doc = "Named comment kinds: kind name to prefix list; the longest matching prefix across `line` and all kinds decides the kind." },
    .{ .name = "block_open", .kind = .string, .err = "InvalidCommentBlockType", .doc = "Block comment opener; needs `block_close`." },
    .{ .name = "block_close", .kind = .string, .err = "InvalidCommentBlockType", .doc = "Block comment closer; needs `block_open`." },
} };

pub const weights = Table{ .id = "weights", .header = "[weights]", .keys = &.{
    .{ .name = "keyword", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a matched keyword; default 0.5." },
    .{ .name = "identifier", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a matched identifier; default 0.2." },
    .{ .name = "symbol", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a matched symbol, operator or custom kind; default 0.2." },
    .{ .name = "block", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a block; default 0.3." },
    .{ .name = "relaxed_keyword", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of an identifier accepted for a keyword; default 0.1." },
} };

/// What the loader does with a key no row names. Unknown keys are accepted
/// today; rejecting them is a separate change (R7) that writes the check in
/// `LoadCtx.enter`, which refuses to compile with `.reject` until then.
pub const UnknownKeys = enum { accept, reject };
pub const unknown_keys: UnknownKeys = .accept;

/// Every table of the schema, in loader read order.
pub const tables = [_]Table{ root, language, keywords, blocks, comments, weights };

pub const ProblemKind = enum { duplicate_table, duplicate_key, empty_doc, missing_path };
pub const Problem = struct {
    kind: ProblemKind,
    table: []const u8,
    key: []const u8,
};

/// The first rule `table` breaks: a duplicate key name, an empty `doc`
/// (rows and open keys), or a `WrongValueType` row without a display path.
pub fn validateTable(table: Table) ?Problem {
    for (table.keys, 0..) |row, i| {
        for (table.keys[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.name, row.name)) return .{ .kind = .duplicate_key, .table = table.id, .key = row.name };
        }
        if (row.doc.len == 0) return .{ .kind = .empty_doc, .table = table.id, .key = row.name };
        if (std.mem.eql(u8, row.err, "WrongValueType") and row.path.len == 0)
            return .{ .kind = .missing_path, .table = table.id, .key = row.name };
    }
    if (table.open_keys) |open| {
        if (open.doc.len == 0) return .{ .kind = .empty_doc, .table = table.id, .key = "*" };
    }
    return null;
}

/// `validateTable` over every table, plus unique table ids.
pub fn validateTables(all: []const Table) ?Problem {
    for (all, 0..) |table, i| {
        for (all[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.id, table.id)) return .{ .kind = .duplicate_table, .table = table.id, .key = "" };
        }
        if (validateTable(table)) |problem| return problem;
    }
    return null;
}

comptime {
    @setEvalBranchQuota(20000);
    if (validateTables(&tables)) |p|
        @compileError(std.fmt.comptimePrint("grammar schema: {s} in table {s}, key {s}", .{ @tagName(p.kind), p.table, p.key }));
}

/// The "Type" column text of a kind.
fn kindLabel(kind: ValueKind) []const u8 {
    return switch (kind) {
        .string => "string",
        .string_array => "array of strings",
        .integer => "integer",
        .number => "number",
        .boolean => "boolean",
        .table => "table",
        .table_array => "array of tables",
        .array => "array",
        .removed => "removed",
    };
}

fn replaceByte(comptime s: []const u8, comptime byte: u8, comptime with: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (s) |c| out = out ++ if (c == byte) with else &[_]u8{c};
        return out;
    }
}

/// One Markdown table line: the key in a code span, `|` escaped in every
/// cell and `<` in the meaning (the rule of `help_render.markdownRow`).
fn markdownRow(comptime key: []const u8, comptime kind: ValueKind, comptime doc: []const u8) []const u8 {
    const meaning = replaceByte(replaceByte(doc, '|', "\\|"), '<', "\\<");
    return "| `" ++ replaceByte(key, '|', "\\|") ++ "` | " ++ kindLabel(kind) ++ " | " ++ meaning ++ " |\n";
}

/// The generated key table of `table` in `AGENT_USAGE.md`: one row per key
/// in read order, or one row for an open key set.
pub fn renderMarkdown(comptime table: Table) []const u8 {
    comptime {
        @setEvalBranchQuota(100000);
        var out: []const u8 = "| Key | Type | Meaning |\n|---|---|---|\n";
        for (table.keys) |row| out = out ++ markdownRow(row.name, row.kind, row.doc);
        if (table.open_keys) |open| out = out ++ markdownRow(open.placeholder, open.kind, open.doc);
        return out;
    }
}

/// The row named `name` in `table`; an unknown name is a compile error.
pub fn get(comptime table: Table, comptime name: []const u8) KeyRow {
    comptime {
        for (table.keys) |row| {
            if (std.mem.eql(u8, row.name, name)) return row;
        }
        @compileError("grammar schema: no key " ++ name ++ " in table " ++ table.id);
    }
}
