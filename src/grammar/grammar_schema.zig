//! The Schema_Table: the grammar keys of the flat sections (root keys,
//! `[language]`, `[keywords]`, `[blocks]`, `[comments]`, `[weights]`) and
//! of the seven `[[patterns]]` tables as data. The loader builds its
//! `toml_access.Key` values from these rows (`LoadCtx.key`) and keeps its
//! own read order and checks; a row names the key, its display path, its
//! TOML type, the error a bad value raises, its default, its merge rule and
//! the error an absent required key raises. The rules rows follow are in
//! `docs/architecture-engine.md` ("Schema_Table rows"). `[tokens]` stays
//! hand-written in the loader.
//!
//! A named module that imports `std` only, so the docs generator can reach
//! it; an error variant is therefore named as a string and turned into the
//! `GrammarError` value on the loader side, where a wrong name is a compile
//! error.
//! @alloy_model tests/alloy/grammar_schema.als
const std = @import("std");

/// The TOML type a key holds. Documents the key; it does not select the
/// accessor the loader calls.
pub const ValueKind = enum { string, string_array, integer, number, boolean, table, table_array, array, removed };

pub const Default = union(enum) {
    /// No default: the key is absent unless stated (an empty list for a string_array row).
    none,
    /// The value is the same-named key of the Preset file (table `comments`: keys `line`, `block_open`, `block_close`).
    preset,
    /// Computed at resolve time (not a literal default); see the row doc.
    derived,
    string: []const u8,
    strings: []const []const u8,
    boolean: bool,
    integer: i64,
    number: f32,
};

/// How a stated value combines with the layer below.
pub const Merge = enum {
    /// A scalar, or a section whose absent keys keep their defaults: a stated key replaces only itself.
    override,
    /// A list or a whole section: a stated value replaces the lower layer; an absent key of a present
    /// section takes its absent value (empty list, no string, false), not its default.
    replace,
    /// A named list: replaces the lower layer unless the section says `extends`; then it adds, overrides
    /// in place by name, and drops `remove`d names (today `[tokens]`).
    extend,
};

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
    default: Default = .none,
    merge: Merge = .override,
    /// The `GrammarError` variant raised when the key is absent and required; empty means optional.
    missing: []const u8 = "",
    /// The value is from an ASCII vocabulary: its reader calls the one ASCII
    /// check (`toml_access.requireAsciiValue`) before the value check.
    ascii: bool = false,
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
    .{ .name = "tokens", .path = "tokens", .kind = .table, .doc = "The token vocabulary; absent means the c_family Preset.", .default = .preset, .merge = .extend },
    .{ .name = "brackets", .path = "brackets", .kind = .table, .doc = "Bracket pairs a count or extent table can nest; absent means the Preset `[brackets]`.", .default = .preset, .merge = .extend },
    .{ .name = "patterns", .path = "patterns", .kind = .table_array, .doc = "The structural patterns; at least one is required.", .missing = "MissingPatterns" },
    .{ .name = "blocks", .path = "blocks", .kind = .table, .doc = "Block delimiters." },
    .{ .name = "comments", .path = "comments", .kind = .table, .doc = "Comment syntax; absent means the Preset `[comments]`.", .default = .preset, .merge = .replace },
    .{ .name = "weights", .path = "weights", .kind = .table, .doc = "Evidence weights for confidence scoring." },
} };

pub const language = Table{ .id = "language", .header = "[language]", .keys = &.{
    .{ .name = "name", .path = "[language] name", .kind = .string, .doc = "Language association: a non-empty string naming the language, not the grammar." },
    .{ .name = "extensions", .kind = .string_array, .err = "InvalidExtensionsList", .doc = "File-name suffixes the grammar applies to in directory mode; absent or empty matches no files." },
    .{ .name = "role", .path = "[language] role", .kind = .string, .doc = "`\"prose\"` marks a prose detector that never competes as a language.", .ascii = true },
} };

pub const keywords = Table{ .id = "keywords", .header = "[keywords]", .keys = &.{}, .open_keys = .{
    .placeholder = "<category>",
    .kind = .string_array,
    .path_prefix = "[keywords] ",
    .doc = "Any category name: a list of words that tokenize as keywords.",
} };

pub const tokens = Table{ .id = "tokens", .header = "[tokens]", .keys = &.{
    .{ .name = "extends", .path = "extends", .kind = .string, .doc = "Preset to extend: the name of a shipped Preset." },
    .{ .name = "remove", .path = "remove", .kind = .string_array, .doc = "Names of base kinds to drop." },
    .{ .name = "fragments", .path = "fragments", .kind = .table, .doc = "Named fragments referenced by kinds." },
}, .open_keys = .{
    .placeholder = "<name>",
    .kind = .table,
    .path_prefix = "[tokens] ",
    .doc = "A token kind: a part, a sequence of parts or a one-key table.",
} };

pub const brackets = Table{ .id = "brackets", .header = "[brackets]", .keys = &.{
    .{ .name = "extends", .path = "[brackets] extends", .kind = .string, .err = "WrongValueType", .doc = "Preset to extend; only `c_family`." },
    .{ .name = "remove", .path = "[brackets] remove", .kind = .string_array, .err = "WrongValueType", .doc = "Names of base pairs to drop." },
}, .open_keys = .{
    .placeholder = "<name>",
    .kind = .table,
    .path_prefix = "[brackets] ",
    .doc = "A named pair: a table with `open` and `close`.",
} };

pub const brackets_pair = Table{ .id = "brackets.pair", .header = "[brackets.<name>]", .keys = &.{
    .{ .name = "open", .kind = .string, .err = "InvalidBracketPair", .doc = "Opening text, 1 to 8 bytes.", .missing = "InvalidBracketPair" },
    .{ .name = "close", .kind = .string, .err = "InvalidBracketPair", .doc = "Closing text, 1 to 8 bytes, differs from `open`.", .missing = "InvalidBracketPair" },
} };

pub const patterns = Table{ .id = "patterns", .header = "[[patterns]]", .keys = &.{
    .{ .name = "type", .path = "patterns[].type", .kind = .string, .doc = "Pattern type name.", .missing = "MissingPatterns" },
    .{ .name = "sequence", .path = "patterns[].sequence", .kind = .string_array, .doc = "The token sequence the pattern matches.", .missing = "EmptyPatternSequence" },
    .{ .name = "capture", .path = "patterns[].capture", .kind = .table_array, .doc = "Capture modifier tables: separator or suffix handling per captured field." },
    .{ .name = "count", .path = "patterns[].count", .kind = .table_array, .doc = "Count tables: integer fields counting separators between a balanced open/close pair." },
    .{ .name = "extent", .path = "patterns[].extent", .kind = .table_array, .doc = "Extent table: an integer field holding where the matched construct's region ends; at most one." },
    .{ .name = "embed", .path = "patterns[].embed", .kind = .table_array, .doc = "Embed table: marks the extent interior as another language; needs an extent; at most one." },
    .{ .name = "leading_comment", .path = "patterns[].leading_comment", .kind = .table_array, .err = "InvalidLeadingComment", .doc = "Leading comment tables: attach the comment run above a match as a string field." },
    .{ .name = "position", .path = "patterns[].position", .kind = .string, .err = "InvalidPositionValue", .doc = "Position constraint; `start` means column 0.", .ascii = true },
    .{ .name = "prior", .kind = .number, .err = "InvalidPriorValue", .doc = "Pattern precedence in (0, 2].", .default = .{ .number = 1.0 } },
    .{ .name = "exclude", .kind = .removed, .err = "DeprecatedField", .doc = "Removed; use `[[patterns.constraints]]`." },
    .{ .name = "not_preceded_by", .kind = .removed, .err = "DeprecatedField", .doc = "Removed; use `[[patterns.constraints]]`." },
    .{ .name = "constraints", .path = "patterns[].constraints", .kind = .table_array, .doc = "Constraint tables: reject a match by a captured value or by preceding tokens." },
} };

pub const patterns_capture = Table{ .id = "patterns.capture", .header = "[[patterns.capture]]", .keys = &.{
    .{ .name = "field", .kind = .string, .err = "InvalidCaptureTable", .doc = "Capture field name to attach modifiers to.", .missing = "InvalidCaptureTable" },
    .{ .name = "separator", .kind = .string, .err = "InvalidCaptureTable", .doc = "Separator byte/string for separated captures." },
    .{ .name = "suffix", .kind = .string, .err = "InvalidCaptureTable", .doc = "Suffix byte/string for suffix captures." },
} };

pub const patterns_count = Table{ .id = "patterns.count", .header = "[[patterns.count]]", .keys = &.{
    .{ .name = "field", .kind = .string, .err = "InvalidCountTable", .doc = "Count field name.", .missing = "InvalidCountTable" },
    .{ .name = "open", .kind = .string, .err = "InvalidCountTable", .doc = "Opening delimiter to count.", .missing = "InvalidCountTable" },
    .{ .name = "close", .kind = .string, .err = "InvalidCountTable", .doc = "Closing delimiter to count.", .missing = "InvalidCountTable" },
    .{ .name = "separator", .kind = .string, .err = "InvalidCountTable", .doc = "Separator delimiter to count.", .missing = "InvalidCountTable" },
    .{ .name = "nest", .kind = .array, .err = "InvalidNestKey", .doc = "Pairs that nest inside the counted pair: \"none\", \"all\" or an array of `[brackets]` pair names.", .default = .{ .string = "none" }, .ascii = true },
} };

pub const patterns_constraints = Table{ .id = "patterns.constraints", .header = "[[patterns.constraints]]", .keys = &.{
    .{ .name = "type", .kind = .string, .err = "InvalidConstraintType", .doc = "Constraint type; `not` matches when a captured value is not in the list.", .missing = "InvalidConstraintType" },
    .{ .name = "depth", .kind = .integer, .err = "InvalidConstraintDepth", .doc = "Lookback depth: 0 is the captured field, 1 the preceding token, 2 or more a window of that many preceding tokens.", .missing = "InvalidConstraintDepth" },
    .{ .name = "field", .kind = .string, .err = "InvalidConstraintField", .doc = "Captured field to test (used when depth is 0)." },
    .{ .name = "values", .kind = .string_array, .err = "InvalidConstraintValues", .doc = "Values the constraint tests against.", .missing = "InvalidConstraintValues" },
} };

pub const patterns_extent = Table{ .id = "patterns.extent", .header = "[[patterns.extent]]", .keys = &.{
    .{ .name = "field", .kind = .string, .err = "InvalidExtentField", .doc = "Extent field name (byte range end).", .missing = "InvalidExtentField" },
    .{ .name = "terminator", .kind = .string, .err = "InvalidExtentDelimiter", .doc = "Terminator-mode fixed delimiter." },
    .{ .name = "terminator_capture", .kind = .string, .err = "InvalidExtentDelimiter", .doc = "Terminator-mode delimiter taken from a capture." },
    .{ .name = "at_column", .kind = .integer, .err = "InvalidExtentAtColumn", .doc = "Terminator column constraint (0-based)." },
    .{ .name = "open", .kind = .string, .err = "InvalidExtentDelimiter", .doc = "Balanced-mode opening delimiter." },
    .{ .name = "close", .kind = .string, .err = "InvalidExtentDelimiter", .doc = "Balanced-mode closing delimiter." },
    .{ .name = "nest", .kind = .array, .err = "InvalidNestKey", .doc = "Balanced mode only: as in `patterns.count`.", .default = .{ .string = "none" }, .ascii = true },
} };

pub const patterns_embed = Table{ .id = "patterns.embed", .header = "[[patterns.embed]]", .keys = &.{
    .{ .name = "label", .path = "patterns[].embed.label", .kind = .string, .doc = "Capture field whose value names the target grammar." },
    .{ .name = "from", .path = "patterns[].embed.from", .kind = .string, .doc = "Where the embedded Interior starts; `next_line` or `end`.", .default = .{ .string = "next_line" }, .ascii = true },
} };

pub const patterns_leading_comment = Table{ .id = "patterns.leading_comment", .header = "[[patterns.leading_comment]]", .keys = &.{
    .{ .name = "kind", .kind = .string, .err = "InvalidLeadingComment", .doc = "Comment kind name to attach.", .missing = "InvalidLeadingComment" },
    .{ .name = "field", .kind = .string, .err = "InvalidLeadingComment", .doc = "Output field name for the joined comment text.", .missing = "InvalidLeadingComment" },
    .{ .name = "join", .kind = .string, .err = "InvalidLeadingComment", .doc = "Joiner between comment lines.", .default = .{ .string = "\n" } },
} };

pub const blocks = Table{ .id = "blocks", .header = "[blocks]", .keys = &.{
    .{ .name = "open", .path = "[blocks] open", .kind = .string, .doc = "Block opening delimiter; empty means absent." },
    .{ .name = "close", .path = "[blocks] close", .kind = .string, .doc = "Block closing delimiter; empty means absent." },
} };

pub const comments = Table{ .id = "comments", .header = "[comments]", .keys = &.{
    .{ .name = "line", .kind = .string_array, .err = "InvalidCommentLineType", .doc = "Line comment prefixes; empty entries are skipped.", .default = .preset },
    .{ .name = "kinds", .kind = .table, .err = "InvalidCommentKinds", .doc = "Named comment kinds: kind name to prefix list; the longest matching prefix across `line` and all kinds decides the kind." },
    .{ .name = "block_open", .kind = .string, .err = "InvalidCommentBlockType", .doc = "Block comment opener; needs `block_close`.", .default = .preset },
    .{ .name = "block_close", .kind = .string, .err = "InvalidCommentBlockType", .doc = "Block comment closer; needs `block_open`.", .default = .preset },
} };

/// Cap for the derived confidence floor (Req 2.5 / D1). The one named place.
pub const confidence_floor_cap: f32 = 0.3;

pub const weights = Table{ .id = "weights", .header = "[weights]", .keys = &.{
    .{ .name = "keyword", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a matched keyword.", .default = .{ .number = 0.5 } },
    .{ .name = "identifier", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a matched identifier.", .default = .{ .number = 0.2 } },
    .{ .name = "symbol", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of a matched symbol, operator or custom kind.", .default = .{ .number = 0.2 } },
    .{ .name = "relaxed_keyword", .kind = .number, .err = "InvalidWeightValue", .doc = "Weight of an identifier accepted for a keyword.", .default = .{ .number = 0.1 } },
    .{ .name = "min_confidence", .kind = .number, .err = "InvalidWeightValue", .doc = "Minimum confidence to emit a candidate (0..1); absent means the derived floor (cap 0.3).", .default = .derived },
} };

/// What the loader does with a key no row names. Unknown keys are accepted
/// today; the enter seam (`LoadCtx.enter`) is called for every Schema_Table
/// table node (including pattern and pattern-sub-table nodes). Rejecting them
/// is a separate change (R7) that writes the check in `LoadCtx.enter`, which
/// refuses to compile with `.reject` until then.
pub const UnknownKeys = enum { accept, reject };
pub const unknown_keys: UnknownKeys = .accept;

/// Every table of the schema, in loader read order.
pub const tables = [_]Table{ root, language, keywords, tokens, brackets, brackets_pair, patterns, patterns_capture, patterns_count, patterns_constraints, patterns_extent, patterns_embed, patterns_leading_comment, blocks, comments, weights };

pub const ProblemKind = enum {
    duplicate_table,
    duplicate_key,
    empty_doc,
    missing_path,
    default_kind_mismatch,
    required_has_default,
    extend_not_named_list,
    replace_row_not_absent,
    preset_listing_mismatch,
};
pub const Problem = struct {
    kind: ProblemKind,
    table: []const u8,
    key: []const u8,
};

fn defaultFitsKind(row: KeyRow) bool {
    return switch (row.default) {
        .none => true,
        .preset => switch (row.kind) {
            .string, .string_array, .table, .table_array => true,
            else => false,
        },
        .derived => true,
        .string => row.kind == .string or row.kind == .array,
        .strings => row.kind == .string_array or row.kind == .array,
        .boolean => row.kind == .boolean,
        .integer => row.kind == .integer,
        .number => row.kind == .number,
    };
}

fn absentRepresentable(kind: ValueKind) bool {
    return switch (kind) {
        .string, .string_array, .boolean, .table, .table_array, .array, .removed => true,
        .integer, .number => false,
    };
}

fn isNamedListKind(kind: ValueKind) bool {
    return kind == .table or kind == .table_array;
}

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
        if (!defaultFitsKind(row))
            return .{ .kind = .default_kind_mismatch, .table = table.id, .key = row.name };
        if (row.missing.len != 0 and row.default != .none)
            return .{ .kind = .required_has_default, .table = table.id, .key = row.name };
        if (row.merge == .extend and !isNamedListKind(row.kind))
            return .{ .kind = .extend_not_named_list, .table = table.id, .key = row.name };
    }
    if (table.open_keys) |open| {
        if (open.doc.len == 0) return .{ .kind = .empty_doc, .table = table.id, .key = "*" };
    }
    return null;
}

fn findTable(all: []const Table, id: []const u8) ?Table {
    for (all) |t| {
        if (std.mem.eql(u8, t.id, id)) return t;
    }
    return null;
}

/// One row the schema lists as Preset-backed: its default is read from the
/// same-named key of the Preset file.
pub const PresetRow = struct { table: []const u8, key: []const u8 };

/// The Preset-backed rows: a row has the `.preset` default exactly when it
/// is listed here, and a test reads every listed key from the Preset text.
pub const preset_rows = [_]PresetRow{
    .{ .table = "root", .key = "tokens" },
    .{ .table = "root", .key = "brackets" },
    .{ .table = "root", .key = "comments" },
    .{ .table = "comments", .key = "line" },
    .{ .table = "comments", .key = "block_open" },
    .{ .table = "comments", .key = "block_close" },
};

fn isListed(listed: []const PresetRow, table: []const u8, key: []const u8) bool {
    for (listed) |entry| {
        if (std.mem.eql(u8, entry.table, table) and std.mem.eql(u8, entry.key, key)) return true;
    }
    return false;
}

fn listedRowExists(all: []const Table, entry: PresetRow) bool {
    const table = findTable(all, entry.table) orelse return false;
    for (table.keys) |row| {
        if (std.mem.eql(u8, row.name, entry.key)) return true;
    }
    return false;
}

/// `validateTable` over every table, plus unique table ids and cross-table
/// rules, against the shipped `preset_rows`.
pub fn validateTables(all: []const Table) ?Problem {
    return validateTablesListing(all, &preset_rows);
}

/// `validateTables` against an explicit Preset listing. Rule
/// `preset_listing_mismatch`: a row has the `.preset` default exactly when
/// `listed` names it, and every listed entry names a row of `all`.
pub fn validateTablesListing(all: []const Table, listed: []const PresetRow) ?Problem {
    for (all, 0..) |table, i| {
        for (all[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.id, table.id)) return .{ .kind = .duplicate_table, .table = table.id, .key = "" };
        }
        if (validateTable(table)) |problem| return problem;
    }
    // replace_row_not_absent: a replace-merged section row points to a child table whose rows
    // must all have absent-representable kinds.
    for (all) |table| {
        for (table.keys) |row| {
            if (row.merge == .replace and isNamedListKind(row.kind)) {
                if (findTable(all, row.name)) |child| {
                    for (child.keys) |child_row| {
                        if (!absentRepresentable(child_row.kind))
                            return .{ .kind = .replace_row_not_absent, .table = child.id, .key = child_row.name };
                    }
                }
            }
        }
    }
    for (all) |table| {
        for (table.keys) |row| {
            if ((row.default == .preset) != isListed(listed, table.id, row.name))
                return .{ .kind = .preset_listing_mismatch, .table = table.id, .key = row.name };
        }
    }
    for (listed) |entry| {
        if (!listedRowExists(all, entry)) return .{ .kind = .preset_listing_mismatch, .table = entry.table, .key = entry.key };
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
fn markdownRow(comptime key: []const u8, comptime kind: ValueKind, comptime default_cell: []const u8, comptime doc: []const u8) []const u8 {
    const meaning = replaceByte(replaceByte(doc, '|', "\\|"), '<', "\\<");
    return "| `" ++ replaceByte(key, '|', "\\|") ++ "` | " ++ kindLabel(kind) ++ " | " ++ default_cell ++ " | " ++ meaning ++ " |\n";
}

/// The generated key table of `table` in `AGENT_USAGE.md`: one row per key
/// in read order, or one row for an open key set.
pub fn renderMarkdown(comptime table: Table) []const u8 {
    comptime {
        @setEvalBranchQuota(100000);
        var out: []const u8 = "| Key | Type | Default | Meaning |\n|---|---|---|---|\n";
        for (table.keys) |row| out = out ++ markdownRow(row.name, row.kind, defaultCell(row), row.doc);
        if (table.open_keys) |open| out = out ++ markdownRow(open.placeholder, open.kind, "-", open.doc);
        return out;
    }
}

/// The row named `name` in `table`; an unknown name is a compile error.
pub fn get(comptime table: Table, comptime name: []const u8) KeyRow {
    inline for (table.keys) |row| {
        if (comptime std.mem.eql(u8, row.name, name)) return row;
    }
    @compileError("grammar schema: no key " ++ name ++ " in table " ++ table.id);
}

/// The row's scalar default as `T`: `f32` (number), `bool` (boolean) or
/// `?[]const u8` (string; a row with no default gives null). Any other
/// pairing of `T` and default is a compile error.
pub fn defaultScalar(comptime T: type, comptime table: Table, comptime name: []const u8) T {
    const row = comptime get(table, name);
    const msg = "grammar schema: the default of " ++ table.id ++ "." ++ name ++ " is not a " ++ @typeName(T);
    return switch (comptime row.default) {
        .number => |v| if (T == f32) v else @compileError(msg),
        .boolean => |v| if (T == bool) v else @compileError(msg),
        .string => |v| if (T == ?[]const u8) v else @compileError(msg),
        .none => if (T == ?[]const u8) null else @compileError(msg),
        else => @compileError(msg),
    };
}

pub fn defaultStrings(comptime table: Table, comptime name: []const u8) []const []const u8 {
    const row = comptime get(table, name);
    return switch (comptime row.default) {
        .strings => |v| v,
        .none => &.{},
        else => @compileError("grammar schema: defaultStrings expects a strings or none default for " ++ table.id ++ "." ++ name),
    };
}

pub fn defaultEnum(comptime E: type, comptime table: Table, comptime name: []const u8) E {
    const row = comptime get(table, name);
    const text = switch (comptime row.default) {
        .string => |v| v,
        else => @compileError("grammar schema: defaultEnum expects a string default for " ++ table.id ++ "." ++ name),
    };
    if (!@hasField(E, text)) {
        @compileError(std.fmt.comptimePrint("grammar schema: defaultEnum value '{s}' (len={d}) not a variant of {s} for {s}.{s}", .{ text, text.len, @typeName(E), table.id, name }));
    }
    return @field(E, text);
}

fn escapeCellText(comptime s: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (s) |c| {
            switch (c) {
                '\\' => out = out ++ "\\\\",
                '"' => out = out ++ "\\\"",
                '|' => out = out ++ "\\|",
                '\n' => out = out ++ "\\n",
                else => out = out ++ &[1]u8{c},
            }
        }
        return out;
    }
}

fn formatNumber(comptime v: f32) []const u8 {
    const s = std.fmt.comptimePrint("{d}", .{v});
    if (std.mem.indexOfScalar(u8, s, '.') != null) return s;
    return s ++ ".0";
}

/// Renders a row's default for the generated Markdown table.
pub fn defaultCell(comptime row: KeyRow) []const u8 {
    return switch (row.default) {
        .none => if (row.missing.len != 0) "required" else "-",
        .preset => "the `c_family` Preset block",
        .derived => "derived",
        .string => |v| "`\"" ++ escapeCellText(v) ++ "\"`",
        .strings => |vals| blk: {
            var out: []const u8 = "`[";
            for (vals, 0..) |v, i| {
                if (i != 0) out = out ++ ", ";
                out = out ++ "\"" ++ escapeCellText(v) ++ "\"";
            }
            break :blk out ++ "]`";
        },
        .boolean => |v| if (v) "`true`" else "`false`",
        .integer => |v| std.fmt.comptimePrint("`{d}`", .{v}),
        .number => |v| "`" ++ formatNumber(v) ++ "`",
    };
}
