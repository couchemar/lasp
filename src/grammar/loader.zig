const std = @import("std");
const toml_access = @import("toml_access.zig");
const Node = toml_access.Node;
const Reader = toml_access.Reader;
pub const Diagnostic = toml_access.Diagnostic;
const tokenizer = @import("../parser/tokenizer.zig");
const TokenKind = tokenizer.TokenKind;

// --- Data Types ---

pub const EvidenceWeights = struct {
    keyword: f32 = 0.5,
    identifier: f32 = 0.2,
    symbol: f32 = 0.2,
    block: f32 = 0.3,
    relaxed_keyword: f32 = 0.1,
};

pub const Grammar = struct {
    language_name: ?[]const u8,
    keyword_categories: []const KeywordCategory,
    keyword_table: []const []const u8,
    patterns: []const Pattern,
    blocks: BlockConfig,
    weights: EvidenceWeights = .{},
    comments: CommentConfig = .{},
    tokens: ?tokenizer.KindVocabulary = null,
    /// File extensions this grammar applies to in `parse-dir` mode. Empty
    /// means the grammar matches no files (absent `[language]` / absent
    /// `extensions` / `extensions = []` all yield the empty slice).
    extensions: []const []const u8 = &.{},
};

pub const KeywordCategory = struct {
    name: []const u8,
    keywords: []const []const u8,
};

pub const PositionConstraint = enum {
    start, // column 0
};

pub const ConstraintType = enum {
    not,
};

pub const Constraint = struct {
    type: ConstraintType,
    depth: u8,
    field: ?[]const u8 = null,
    values: []const []const u8,
};

pub const SequenceElement = struct {
    matcher: ComposableMatcher,
    is_optional: bool = false,
};

pub const Pattern = struct {
    type_name: []const u8,
    sequence: []const SequenceElement,
    captures: []const Capture,
    position: ?PositionConstraint = null,
    constraints: []const Constraint = &.{},
    prior: f32 = 1.0,
    count_specs: []const CountSpec = &.{},
    extent: ?ExtentSpec = null,
};

/// Kind axis: a resolved reference, not a per-kind variant. The fixed default Kind_Table
/// is wrapped here; a later grammar-defined-token-kinds feature swaps the table source.
pub const KindRef = union(enum) {
    any,
    one: TokenKind,
    punctuation,
    id: usize,
};

pub const TextConstraint = union(enum) {
    any,
    exact: []const u8,
};

pub const ComposableMatcher = struct {
    kind: KindRef,
    text: TextConstraint = .any,
    capture: ?Capture = null,
};

pub const Capture = struct {
    field_name: []const u8,
    position: usize,
    separator: ?[]const u8 = null,
    suffix_set: ?[]const u8 = null,
};

/// A [[patterns.count]] table: counts top-level `separator` tokens between a
/// balanced `open`/`close` pair that follows the matched region, emitting the
/// count as an integer field named `field`.
pub const CountSpec = struct {
    field: []const u8,
    open: []const u8,
    close: []const u8,
    separator: []const u8,
};

/// A [[patterns.extent]] table mode: balanced `open`/`close` pair scanning or a
/// `terminator` token (optionally constrained to a column).
pub const ExtentMode = union(enum) {
    balanced: struct {
        open: []const u8,
        close: []const u8,
    },
    terminator: struct {
        terminator: []const u8,
        at_column: ?u16 = null,
    },
};

/// Where a matched construct's region ends, emitted as an author-named
/// integer field on the event.
pub const ExtentSpec = struct {
    field: []const u8,
    mode: ExtentMode,
};

pub const BlockConfig = struct {
    open: ?[]const u8 = null,
    close: ?[]const u8 = null,
    indentation: bool = false,
};

pub const CommentConfig = struct {
    line_prefixes: []const []const u8 = &.{ "//", "#" },
    block_open: ?[]const u8 = "/*",
    block_close: ?[]const u8 = "*/",

    pub const default = CommentConfig{};

    /// Returns a config with no comment recognition at all.
    pub const none = CommentConfig{
        .line_prefixes = &.{},
        .block_open = null,
        .block_close = null,
    };
};

pub const GrammarError = error{
    FileNotFound,
    InvalidToml,
    MissingPatterns,
    EmptyPatternSequence,
    InvalidCaptureFormat,
    InvalidPositionValue,
    InvalidWeightValue,
    InvalidPriorValue,
    InvalidKindName,
    InvalidConstraintType,
    InvalidConstraintDepth,
    InvalidConstraintField,
    InvalidConstraintValues,
    InvalidCommentLineType,
    InvalidCommentBlockType,
    UnpairedBlockDelimiter,
    CommentPrefixTooLong,
    TooManyLinePrefixes,
    BlockDelimiterTooLong,
    InvalidTokenSection,
    DuplicateKindName,
    EmptyKindName,
    InvalidRecognizer,
    InvalidCharSet,
    EmptyLiteralSet,
    DeprecatedField,
    OutOfMemory,
    InvalidCountTable,
    TooManyCountTables,
    DuplicateCountField,
    InvalidCaptureTable,
    UnknownCaptureField,
    DuplicateCaptureField,
    ParenthesizedCaptureParam,
    ExtentModeConflict,
    ExtentNoMode,
    ExtentIncompleteBalanced,
    InvalidExtentField,
    InvalidExtentDelimiter,
    DuplicateExtentField,
    ExtentAtColumnWithoutTerminator,
    InvalidExtentAtColumn,
    TooManyExtentTables,
    InvalidExtensionsList,
    WrongValueType,
};

const delimiter_chars = "(){}[]";
const symbol_chars = ",;:.@?";
const operator_chars = "+-*/=<>!&|^%~";

/// Single-character punctuation: symbols, delimiters, and operators (unified
/// punctuation matching, spec: operator-token-matching).
fn isPunctuation(s: []const u8) bool {
    if (s.len != 1) return false;
    for (delimiter_chars ++ symbol_chars ++ operator_chars) |c| {
        if (s[0] == c) return true;
    }
    return false;
}

// Writes a string with TOML basic-string escaping (backslash and double quote).
fn writeEscaped(w: anytype, s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            else => try w.writeByte(c),
        }
    }
}

/// One element of a char-set spec: a single byte or an inclusive byte range.
const SetItem = union(enum) {
    literal: u8,
    range: struct { lo: u8, hi: u8 },
};

/// Allocation-free iterator over the items of a char-set spec. The single
/// place a spec is scanned; `compileCharSet` is a fold over it.
const SpecItems = struct {
    spec: []const u8,
    pos: usize = 0,

    /// Resolves one atom: a raw byte, or `\-` / `\\`. The only place that reads `\`.
    fn atom(self: *SpecItems) GrammarError!u8 {
        const c = self.spec[self.pos];
        if (c != '\\') {
            self.pos += 1;
            return c;
        }
        if (self.pos + 1 >= self.spec.len) return error.InvalidCharSet;
        const e = self.spec[self.pos + 1];
        if (e != '-' and e != '\\') return error.InvalidCharSet;
        self.pos += 2;
        return e;
    }

    fn next(self: *SpecItems) GrammarError!?SetItem {
        if (self.pos >= self.spec.len) return null;
        const lo = try self.atom();
        // Range operator: an unescaped '-' with at least one more byte after it.
        if (self.pos + 1 < self.spec.len and self.spec[self.pos] == '-') {
            self.pos += 1;
            const hi = try self.atom();
            if (lo >= 0x80 or hi >= 0x80) return error.InvalidCharSet;
            if (lo > hi) return error.InvalidCharSet;
            return .{ .range = .{ .lo = lo, .hi = hi } };
        }
        return .{ .literal = lo };
    }
};

/// Compiles a char-set spec ("a-zA-Z0-9_") into a CharClass bitset.
fn compileCharSet(spec: []const u8) GrammarError!tokenizer.CharClass {
    var cc = tokenizer.CharClass{};
    var it = SpecItems{ .spec = spec };
    while (try it.next()) |item| {
        switch (item) {
            .literal => |b| cc.set(b),
            .range => |r| {
                var ch: u16 = r.lo;
                while (ch <= r.hi) : (ch += 1) cc.set(@intCast(ch));
            },
        }
    }
    return cc;
}

/// Resolves a kind name against the fixed default Kind_Table. Unknown name → null.
/// The single resolution point a later grammar-defined-token-kinds feature swaps.
fn resolveKind(name: []const u8) ?KindRef {
    if (std.mem.eql(u8, name, "IDENTIFIER")) return .{ .one = .identifier };
    if (std.mem.eql(u8, name, "NUMBER")) return .{ .one = .number };
    if (std.mem.eql(u8, name, "STRING")) return .{ .one = .string };
    return null;
}

/// Resolves a kind name against the default table first, then the grammar's
/// declared [tokens] vocabulary. Unknown name → null.
fn vocabKindRef(name: []const u8, vocab: ?tokenizer.KindVocabulary) ?KindRef {
    if (resolveKind(name)) |r| return r;
    if (vocab) |v| {
        for (v.kinds, 0..) |def, id| {
            if (std.mem.eql(u8, def.name, name)) return .{ .id = id };
        }
    }
    return null;
}

/// Maps a vocabulary kind index back to its declared name for serialization.
fn vocabKindName(grammar: Grammar, id: usize) []const u8 {
    if (grammar.tokens) |v| {
        if (id < v.kinds.len) return v.kinds[id].name;
    }
    return "identifier";
}

/// Parses the tail of a $field:KIND sequence element: only bare "KIND" is
/// accepted (single-token capture); any `(` is rejected. Separator/suffix
/// behavior comes from `[[patterns.capture]]` tables, not from the tail.
fn parseCaptureTail(tail: []const u8, vocab: ?tokenizer.KindVocabulary) GrammarError!KindRef {
    if (std.mem.indexOfScalar(u8, tail, '(') != null) return error.ParenthesizedCaptureParam;
    return vocabKindRef(tail, vocab) orelse error.InvalidKindName;
}

/// Parses and validates the optional `[[patterns.extent]]` table on a pattern.
/// Absent/invalid-length-0 ⇒ null (byte-identical path). Runs after captures
/// and count specs exist so field-collision checks see both lists.
fn parseExtentSpec(
    r: Reader,
    pattern_table: Node,
    captures: []const Capture,
    count_specs: []const CountSpec,
    allocator: std.mem.Allocator,
) GrammarError!?ExtentSpec {
    const extent_list = (try r.optTableArray(pattern_table, .{ .name = "extent", .path = "patterns[].extent" })) orelse return null;
    if (extent_list.len() > 1) return error.TooManyExtentTables;
    if (extent_list.len() == 0) return null;
    const et = extent_list.at(0);

    const field_str = try r.reqString(et, .{ .name = "field", .invalid = error.InvalidExtentField }, error.InvalidExtentField);
    if (field_str.len == 0 or field_str.len > 64) return error.InvalidExtentField;
    const field = try allocator.dupe(u8, field_str);

    const has_open = et.has("open");
    const has_close = et.has("close");
    const has_terminator = et.has("terminator");
    const has_at_column = et.has("at_column");

    if (has_terminator and (has_open or has_close)) return error.ExtentModeConflict;
    if (!has_open and !has_close and !has_terminator) return error.ExtentNoMode;
    if (has_open != has_close and !has_terminator) return error.ExtentIncompleteBalanced;
    if (has_at_column and !has_terminator) return error.ExtentAtColumnWithoutTerminator;

    const mode: ExtentMode = if (has_terminator) blk: {
        const term_str = try r.reqString(et, .{ .name = "terminator", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
        if (term_str.len == 0 or term_str.len > 8) return error.InvalidExtentDelimiter;
        var at_column: ?u16 = null;
        if (has_at_column) {
            const col = (try r.optInt(et, .{ .name = "at_column", .invalid = error.InvalidExtentAtColumn }, 0, 65535)).?;
            at_column = std.math.cast(u16, col) orelse return error.InvalidExtentAtColumn;
        }
        break :blk .{ .terminator = .{
            .terminator = try allocator.dupe(u8, term_str),
            .at_column = at_column,
        } };
    } else blk: {
        const open_str = try r.reqString(et, .{ .name = "open", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
        const close_str = try r.reqString(et, .{ .name = "close", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
        if (open_str.len == 0 or open_str.len > 8) return error.InvalidExtentDelimiter;
        if (close_str.len == 0 or close_str.len > 8) return error.InvalidExtentDelimiter;
        break :blk .{ .balanced = .{
            .open = try allocator.dupe(u8, open_str),
            .close = try allocator.dupe(u8, close_str),
        } };
    };

    for (captures) |cap| {
        if (std.mem.eql(u8, cap.field_name, field)) return error.DuplicateExtentField;
    }
    for (count_specs) |spec| {
        if (std.mem.eql(u8, spec.field, field)) return error.DuplicateExtentField;
    }

    return .{ .field = field, .mode = mode };
}

const SequenceElementResult = struct {
    element: SequenceElement,
    capture: ?Capture,
};

/// Parses a single pattern sequence string into a SequenceElement.
/// Handles trailing `?` suffix for optional elements.
fn parseSequenceElementV(raw: []const u8, position: usize, allocator: std.mem.Allocator, vocab: ?tokenizer.KindVocabulary) GrammarError!SequenceElementResult {
    // Check for trailing `?` suffix (optional element)
    var s = raw;
    var optional = false;
    if (s.len > 1 and s[s.len - 1] == '?') {
        optional = true;
        s = s[0 .. s.len - 1];
    }

    // Capture: $field:KIND — kind resolved via vocabKindRef.
    if (s.len > 0 and s[0] == '$') {
        const colon_idx = std.mem.indexOf(u8, s, ":") orelse return error.InvalidCaptureFormat;
        if (colon_idx < 2) return error.InvalidCaptureFormat; // need at least $x
        const field_name = try allocator.dupe(u8, s[1..colon_idx]);
        const tail = s[colon_idx + 1 ..];
        const kind = try parseCaptureTail(tail, vocab);
        const cap = Capture{
            .field_name = field_name,
            .position = position,
        };
        const matcher = ComposableMatcher{ .kind = kind, .capture = cap };
        return .{ .element = .{ .matcher = matcher, .is_optional = optional }, .capture = cap };
    }
    // Kind wildcards: identifier, number (string added in task 5)
    if (std.mem.eql(u8, s, "identifier")) {
        return .{ .element = .{ .matcher = .{ .kind = .{ .one = .identifier } }, .is_optional = optional }, .capture = null };
    }
    if (std.mem.eql(u8, s, "number")) {
        return .{ .element = .{ .matcher = .{ .kind = .{ .one = .number } }, .is_optional = optional }, .capture = null };
    }
    if (std.mem.eql(u8, s, "string")) {
        return .{ .element = .{ .matcher = .{ .kind = .{ .one = .string } }, .is_optional = optional }, .capture = null };
    }
    // Grammar vocabulary kind wildcards: bare kind name matches any token of that kind.
    if (vocab) |v| {
        for (v.kinds, 0..) |def, id| {
            if (std.mem.eql(u8, s, def.name)) {
                return .{ .element = .{ .matcher = .{ .kind = .{ .id = id } }, .is_optional = optional }, .capture = null };
            }
        }
    }
    // EXACT KIND matching (Name:KIND) — not starting with '$'
    if (s[0] != '$') {
        if (std.mem.indexOfScalar(u8, s, ':')) |colon_idx| {
            if (colon_idx > 0) {
                const kind_name = s[colon_idx + 1 ..];
                if (kind_name.len == 0) return error.InvalidKindName;
                const kind = vocabKindRef(kind_name, vocab) orelse return error.InvalidKindName;
                const exact_text = try allocator.dupe(u8, s[0..colon_idx]);
                return .{ .element = .{ .matcher = .{ .kind = kind, .text = .{ .exact = exact_text } }, .is_optional = optional }, .capture = null };
            }
        }
    }
    // Punctuation literal (single char: symbol, delimiter, or operator)
    if (isPunctuation(s)) {
        return .{ .element = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = try allocator.dupe(u8, s) } }, .is_optional = optional }, .capture = null };
    }
    // Keyword literal
    return .{ .element = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = try allocator.dupe(u8, s) } }, .is_optional = optional }, .capture = null };
}

/// Parses the optional [tokens] section into a KindVocabulary. Returns null when
/// the section is absent. Each kind declaration must contain exactly one of
/// char_class_run, delimited_span, or literal_set.
fn parseTokensSection(r: Reader, root: Node, allocator: std.mem.Allocator) GrammarError!?tokenizer.KindVocabulary {
    const tokens_key: toml_access.Key = .{ .name = "tokens", .path = "tokens" };
    const tokens_table = (try r.optTable(root, tokens_key)) orelse return null;
    var defs: std.ArrayList(tokenizer.KindDefinition) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var it = try r.tableEntries(tokens_table, tokens_key);
    while (it.next()) |entry| {
        const name = try allocator.dupe(u8, entry.key);
        if (name.len == 0) return error.EmptyKindName;
        for (names.items) |existing| {
            if (std.mem.eql(u8, existing, name)) return error.DuplicateKindName;
        }
        try names.append(allocator, name);

        const t = try r.tableOf(entry.value, .{ .name = name, .invalid = error.InvalidTokenSection });
        var rec_count: usize = 0;
        if (try r.optTable(t, .{ .name = "char_class_run", .invalid = error.InvalidRecognizer })) |ccr| {
            const start_spec = try r.reqString(ccr, .{ .name = "start", .invalid = error.InvalidRecognizer }, error.InvalidRecognizer);
            if (start_spec.len == 0) return error.InvalidCharSet;
            const start = try compileCharSet(start_spec);
            const cont = if (try r.optString(ccr, .{ .name = "continue", .invalid = error.InvalidRecognizer })) |csp|
                try compileCharSet(csp)
            else
                start;
            try defs.append(allocator, .{
                .name = name,
                .recognizer = .{ .char_class_run = .{ .start = start, .cont = cont } },
            });
            rec_count += 1;
        }
        if (try r.optTable(t, .{ .name = "delimited_span", .invalid = error.InvalidRecognizer })) |ds| {
            const open = try r.reqString(ds, .{ .name = "open", .invalid = error.InvalidRecognizer }, error.InvalidRecognizer);
            const close = try r.reqString(ds, .{ .name = "close", .invalid = error.InvalidRecognizer }, error.InvalidRecognizer);
            if (open.len == 0 or close.len == 0) return error.InvalidRecognizer;
            var escape: ?u8 = null;
            if (try r.optString(ds, .{ .name = "escape", .invalid = error.InvalidRecognizer })) |esc| {
                if (esc.len != 1) return error.InvalidRecognizer;
                escape = esc[0];
            }
            try defs.append(allocator, .{
                .name = name,
                .recognizer = .{ .delimited_span = .{
                    .open = try allocator.dupe(u8, open),
                    .close = try allocator.dupe(u8, close),
                    .escape = escape,
                } },
            });
            rec_count += 1;
        }
        if (try r.optArray(t, .{ .name = "literal_set", .invalid = error.InvalidRecognizer })) |ls| {
            if (ls.len() == 0) return error.EmptyLiteralSet;
            var lits: std.ArrayList([]const u8) = .empty;
            for (0..ls.len()) |i| {
                const lit = try r.stringOf(ls.at(i), .{ .name = "literal_set", .invalid = error.InvalidRecognizer });
                if (lit.len == 0) return error.EmptyLiteralSet;
                try lits.append(allocator, try allocator.dupe(u8, lit));
            }
            try defs.append(allocator, .{
                .name = name,
                .recognizer = .{ .literal_set = try lits.toOwnedSlice(allocator) },
            });
            rec_count += 1;
        }
        if (rec_count != 1) return error.InvalidRecognizer;
    }
    return .{ .kinds = try defs.toOwnedSlice(allocator) };
}

/// Parses a TOML grammar file from bytes into a Grammar struct.
/// All allocations use the provided arena allocator.
/// The TOML Document's internal arena is freed before returning;
/// all strings are duped into the caller's allocator.
pub fn parseGrammar(source: []const u8, allocator: std.mem.Allocator) GrammarError!Grammar {
    var diag: Diagnostic = .{};
    return parseGrammarDiag(source, allocator, &diag);
}

/// Same as `parseGrammar`, and fills `diag` when the error is `WrongValueType`.
pub fn parseGrammarDiag(source: []const u8, allocator: std.mem.Allocator, diag: *Diagnostic) GrammarError!Grammar {
    const r = Reader{ .diag = diag };
    var doc = try toml_access.parseDocument(allocator, source);
    defer doc.deinit();

    const root = Node.wrap(doc.root);

    // --- [language] (optional) ---
    const lang_table = try r.optTable(root, .{ .name = "language", .path = "language" });
    const language_name: ?[]const u8 = if (lang_table) |lt| blk: {
        if (try r.optString(lt, .{ .name = "name", .path = "[language] name" })) |name_val| {
            break :blk try allocator.dupe(u8, name_val);
        }
        break :blk null;
    } else null;

    const extensions = blk: {
        if (lang_table) |lt| {
            if (try r.optStringArray(lt, .{ .name = "extensions", .invalid = error.InvalidExtensionsList }, allocator)) |items| {
                defer allocator.free(items);
                var exts: std.ArrayList([]const u8) = .empty;
                for (items) |item| {
                    if (item.len == 0) return error.InvalidExtensionsList;
                    try exts.append(allocator, try allocator.dupe(u8, item));
                }
                break :blk try exts.toOwnedSlice(allocator);
            }
        }
        break :blk &.{};
    };
    // --- [keywords] (optional) ---
    var categories: std.ArrayList(KeywordCategory) = .empty;
    var all_keywords: std.ArrayList([]const u8) = .empty;

    const keywords_key: toml_access.Key = .{ .name = "keywords", .path = "keywords" };
    if (try r.optTable(root, keywords_key)) |kw_table| {
        var kw_it = try r.tableEntries(kw_table, keywords_key);
        while (kw_it.next()) |entry| {
            var path_buf: [128]u8 = undefined;
            const kw_path = std.fmt.bufPrint(&path_buf, "[keywords] {s}", .{entry.key}) catch "[keywords]";
            const items = (try r.optStringArray(kw_table, .{ .name = entry.key, .path = kw_path }, allocator)).?;
            defer allocator.free(items);
            var kws: std.ArrayList([]const u8) = .empty;
            for (items) |item| {
                const kw = try allocator.dupe(u8, item);
                try kws.append(allocator, kw);
                try all_keywords.append(allocator, kw);
            }
            try categories.append(allocator, .{
                .name = try allocator.dupe(u8, entry.key),
                .keywords = try kws.toOwnedSlice(allocator),
            });
        }
    }

    const tokens_vocab = try parseTokensSection(r, root, allocator);

    // --- [[patterns]] (required) ---
    const patterns_list = try r.reqTableArray(root, .{ .name = "patterns", .path = "patterns" }, error.MissingPatterns);
    var patterns: std.ArrayList(Pattern) = .empty;

    for (0..patterns_list.len()) |pattern_idx| {
        const pattern_table = patterns_list.at(pattern_idx);
        const type_name = if (try r.optString(pattern_table, .{ .name = "type", .path = "patterns[].type" })) |t|
            try allocator.dupe(u8, t)
        else
            return error.MissingPatterns;

        const seq_key: toml_access.Key = .{ .name = "sequence", .path = "patterns[].sequence" };
        const seq_val = (try r.optArrayExpecting(pattern_table, seq_key, .string_array)) orelse return error.EmptyPatternSequence;
        if (seq_val.len() == 0) return error.EmptyPatternSequence;

        var matchers: std.ArrayList(SequenceElement) = .empty;
        var captures: std.ArrayList(Capture) = .empty;

        for (0..seq_val.len()) |idx| {
            const item = try r.stringItemOf(seq_val.at(idx), seq_key);
            const result = try parseSequenceElementV(item, idx, allocator, tokens_vocab);
            try matchers.append(allocator, result.element);
            if (result.capture) |cap| {
                try captures.append(allocator, cap);
            }
        }

        // Phase B: [[patterns.capture]] tables — attach separator/suffix to a
        // field already declared bare in `sequence`.
        if (try r.optTableArray(pattern_table, .{ .name = "capture", .path = "patterns[].capture" })) |capture_val| {
            for (0..capture_val.len()) |ct_idx| {
                const ct = capture_val.at(ct_idx);
                const field = try r.reqString(ct, .{ .name = "field", .invalid = error.InvalidCaptureTable }, error.InvalidCaptureTable);
                if (field.len == 0) return error.InvalidCaptureTable;

                var found = false;
                for (captures.items) |*cap| {
                    if (std.mem.eql(u8, cap.field_name, field)) {
                        if (cap.separator != null or cap.suffix_set != null) return error.DuplicateCaptureField;
                        const sep_has = ct.has("separator");
                        const suf_has = ct.has("suffix");
                        if (!sep_has and !suf_has) return error.InvalidCaptureTable;
                        if (try r.optString(ct, .{ .name = "separator", .invalid = error.InvalidCaptureTable })) |sep| {
                            if (sep.len == 0 or sep.len > 8) return error.InvalidCaptureTable;
                            cap.separator = try allocator.dupe(u8, sep);
                        }
                        if (try r.optString(ct, .{ .name = "suffix", .invalid = error.InvalidCaptureTable })) |suf| {
                            if (suf.len == 0 or suf.len > 8) return error.InvalidCaptureTable;
                            cap.suffix_set = try allocator.dupe(u8, suf);
                        }
                        found = true;
                        break;
                    }
                }
                if (!found) return error.UnknownCaptureField;
            }
        }

        // Phase C: [[patterns.count]] tables.
        var count_specs: std.ArrayList(CountSpec) = .empty;
        if (try r.optTableArray(pattern_table, .{ .name = "count", .path = "patterns[].count" })) |count_val| {
            if (count_val.len() > 16) return error.TooManyCountTables;
            for (0..count_val.len()) |ct_idx| {
                const ct = count_val.at(ct_idx);
                const field = try r.reqString(ct, .{ .name = "field", .invalid = error.InvalidCountTable }, error.InvalidCountTable);
                if (field.len == 0) return error.InvalidCountTable;

                for (captures.items) |cap| {
                    if (std.mem.eql(u8, cap.field_name, field)) return error.DuplicateCountField;
                }
                for (count_specs.items) |spec| {
                    if (std.mem.eql(u8, spec.field, field)) return error.DuplicateCountField;
                }

                var open: []const u8 = "";
                var close: []const u8 = "";
                var separator: []const u8 = "";
                if (try r.optString(ct, .{ .name = "open", .invalid = error.InvalidCountTable })) |v| {
                    if (v.len == 0 or v.len > 8) return error.InvalidCountTable;
                    open = try allocator.dupe(u8, v);
                } else return error.InvalidCountTable;
                if (try r.optString(ct, .{ .name = "close", .invalid = error.InvalidCountTable })) |v| {
                    if (v.len == 0 or v.len > 8) return error.InvalidCountTable;
                    close = try allocator.dupe(u8, v);
                } else return error.InvalidCountTable;
                if (try r.optString(ct, .{ .name = "separator", .invalid = error.InvalidCountTable })) |v| {
                    if (v.len == 0 or v.len > 8) return error.InvalidCountTable;
                    separator = try allocator.dupe(u8, v);
                } else return error.InvalidCountTable;

                try count_specs.append(allocator, .{
                    .field = try allocator.dupe(u8, field),
                    .open = open,
                    .close = close,
                    .separator = separator,
                });
            }
        }

        // Phase D: [[patterns.extent]] tables (validated after captures and
        // count specs exist so field collisions are caught deterministically).
        const extent_spec = try parseExtentSpec(r, pattern_table, captures.items, count_specs.items, allocator);

        try patterns.append(allocator, .{
            .type_name = type_name,
            .sequence = try matchers.toOwnedSlice(allocator),
            .captures = try captures.toOwnedSlice(allocator),
            .count_specs = try count_specs.toOwnedSlice(allocator),
            .extent = extent_spec,
            .position = blk: {
                if (try r.optString(pattern_table, .{ .name = "position", .path = "patterns[].position", .invalid = error.InvalidPositionValue })) |pos_val| {
                    if (std.mem.eql(u8, pos_val, "start")) {
                        break :blk .start;
                    } else {
                        return error.InvalidPositionValue;
                    }
                }
                break :blk null;
            },
            .prior = blk: {
                if (try r.optNumber(pattern_table, .{ .name = "prior", .invalid = error.InvalidPriorValue })) |val| {
                    if (val <= 0.0 or val > 2.0) return error.InvalidPriorValue;
                    break :blk val;
                }
                break :blk 1.0;
            },
            .constraints = blk: {
                // Reject deprecated fields
                if (pattern_table.has("exclude")) return error.DeprecatedField;
                if (pattern_table.has("not_preceded_by")) return error.DeprecatedField;

                if (try r.optTableArray(pattern_table, .{ .name = "constraints", .path = "patterns[].constraints" })) |constraints_val| {
                    var constraint_list: std.ArrayList(Constraint) = .empty;
                    for (0..constraints_val.len()) |ct_idx| {
                        const ct = constraints_val.at(ct_idx);
                        // Parse type
                        const type_str = try r.reqString(ct, .{ .name = "type", .invalid = error.InvalidConstraintType }, error.InvalidConstraintType);
                        const constraint_type: ConstraintType = if (std.mem.eql(u8, type_str, "not"))
                            .not
                        else
                            return error.InvalidConstraintType;

                        // Parse depth
                        const depth_val = (try r.optInt(ct, .{ .name = "depth", .invalid = error.InvalidConstraintDepth }, 0, 255)) orelse return error.InvalidConstraintDepth;
                        const depth: u8 = std.math.cast(u8, depth_val) orelse return error.InvalidConstraintDepth;

                        // Parse field (optional)
                        const field: ?[]const u8 = if (try r.optString(ct, .{ .name = "field", .invalid = error.InvalidConstraintField })) |f|
                            try allocator.dupe(u8, f)
                        else
                            null;

                        // Validate depth/field combination
                        if (depth == 0 and field == null) return error.InvalidConstraintDepth;
                        if (depth > 0 and field != null) return error.InvalidConstraintField;

                        // Parse values
                        const values_key: toml_access.Key = .{ .name = "values", .invalid = error.InvalidConstraintValues };
                        const values_val = (try r.optArray(ct, values_key)) orelse return error.InvalidConstraintValues;
                        if (values_val.len() == 0) return error.InvalidConstraintValues;
                        var vals: std.ArrayList([]const u8) = .empty;
                        for (0..values_val.len()) |vi| {
                            const item = try r.stringOf(values_val.at(vi), values_key);
                            try vals.append(allocator, try allocator.dupe(u8, item));
                        }

                        try constraint_list.append(allocator, .{
                            .type = constraint_type,
                            .depth = depth,
                            .field = field,
                            .values = try vals.toOwnedSlice(allocator),
                        });
                    }
                    break :blk try constraint_list.toOwnedSlice(allocator);
                }
                break :blk &.{};
            },
        });
    }

    // --- [blocks] (optional) ---
    var blocks = BlockConfig{};
    if (try r.optTable(root, .{ .name = "blocks", .path = "blocks" })) |blocks_table| {
        if (try r.optString(blocks_table, .{ .name = "open", .path = "[blocks] open" })) |v| {
            if (v.len > 0) blocks.open = try allocator.dupe(u8, v);
        }
        if (try r.optString(blocks_table, .{ .name = "close", .path = "[blocks] close" })) |v| {
            if (v.len > 0) blocks.close = try allocator.dupe(u8, v);
        }
        if (try r.optBool(blocks_table, .{ .name = "indentation", .path = "[blocks] indentation" })) |v| blocks.indentation = v;
    }

    // --- [comments] (optional) ---
    var comments = CommentConfig{};
    if (try r.optTable(root, .{ .name = "comments", .path = "comments" })) |comments_node| {
        // Explicit [comments] section exists, so we start with empty config
        // (overrides defaults)
        comments = .{
            .line_prefixes = &.{}, // Will be set below if line key exists
            .block_open = null, // Will be set below if block keys exist
            .block_close = null, // Will be set below if block keys exist
        };

        // Parse line comment prefixes
        const line_key: toml_access.Key = .{ .name = "line", .invalid = error.InvalidCommentLineType };
        if (try r.optArray(comments_node, line_key)) |line_val| {
            if (line_val.len() > 16) return error.TooManyLinePrefixes;

            var line_prefixes: std.ArrayList([]const u8) = .empty;
            for (0..line_val.len()) |i| {
                const prefix = try r.stringOf(line_val.at(i), line_key);
                if (prefix.len == 0) continue; // Skip empty entries
                if (prefix.len > 8) return error.CommentPrefixTooLong;
                try line_prefixes.append(allocator, try allocator.dupe(u8, prefix));
            }
            comments.line_prefixes = try line_prefixes.toOwnedSlice(allocator);
        }
        // else: no line key -> line_prefixes stays empty (already set above)

        // Parse block comment delimiters
        const has_open = comments_node.has("block_open");
        const has_close = comments_node.has("block_close");

        if (has_open and !has_close) return error.UnpairedBlockDelimiter;
        if (!has_open and has_close) return error.UnpairedBlockDelimiter;

        if (has_open and has_close) {
            const open = try r.reqString(comments_node, .{ .name = "block_open", .invalid = error.InvalidCommentBlockType }, error.InvalidCommentBlockType);
            const close = try r.reqString(comments_node, .{ .name = "block_close", .invalid = error.InvalidCommentBlockType }, error.InvalidCommentBlockType);

            if (open.len == 0 and close.len == 0) {
                // Both empty strings -> treat as absent (already null)
            } else {
                if (open.len == 0 or close.len == 0) {
                    // Only one is empty -> treat as absent pair (already null)
                } else {
                    if (open.len > 8) return error.BlockDelimiterTooLong;
                    if (close.len > 8) return error.BlockDelimiterTooLong;

                    comments.block_open = try allocator.dupe(u8, open);
                    comments.block_close = try allocator.dupe(u8, close);
                }
            }
        }
        // else: no block keys -> null (already set above)
    }
    // else: no [comments] section -> use default CommentConfig{}

    return Grammar{
        .language_name = language_name,
        .keyword_categories = try categories.toOwnedSlice(allocator),
        .keyword_table = try all_keywords.toOwnedSlice(allocator),
        .patterns = try patterns.toOwnedSlice(allocator),
        .blocks = blocks,
        .weights = blk: {
            var w = EvidenceWeights{};
            if (try r.optTable(root, .{ .name = "weights", .path = "weights" })) |wn| {
                if (try r.optNumber(wn, .{ .name = "keyword", .invalid = error.InvalidWeightValue })) |val| {
                    if (val < 0.0) return error.InvalidWeightValue;
                    w.keyword = val;
                }
                if (try r.optNumber(wn, .{ .name = "identifier", .invalid = error.InvalidWeightValue })) |val| {
                    if (val < 0.0) return error.InvalidWeightValue;
                    w.identifier = val;
                }
                if (try r.optNumber(wn, .{ .name = "symbol", .invalid = error.InvalidWeightValue })) |val| {
                    if (val < 0.0) return error.InvalidWeightValue;
                    w.symbol = val;
                }
                if (try r.optNumber(wn, .{ .name = "block", .invalid = error.InvalidWeightValue })) |val| {
                    if (val < 0.0) return error.InvalidWeightValue;
                    w.block = val;
                }
                if (try r.optNumber(wn, .{ .name = "relaxed_keyword", .invalid = error.InvalidWeightValue })) |val| {
                    if (val < 0.0) return error.InvalidWeightValue;
                    w.relaxed_keyword = val;
                }
            }
            break :blk w;
        },
        .comments = comments,
        .tokens = tokens_vocab,
        .extensions = extensions,
    };
}

/// Formats a Grammar struct back into a TOML string.
/// Used for round-trip testing.
pub fn formatGrammar(grammar: Grammar, allocator: std.mem.Allocator) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    const w = &aw.writer;

    // [language]
    if (grammar.language_name) |name| {
        try w.writeAll("[language]\nname = \"");
        try w.writeAll(name);
        try w.writeAll("\"\n");
        if (grammar.extensions.len > 0) {
            try w.writeAll("extensions = [");
            for (grammar.extensions, 0..) |ext, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try w.writeAll(ext);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }
        try w.writeAll("\n");
    }

    // [keywords]
    if (grammar.keyword_categories.len > 0) {
        try w.writeAll("[keywords]\n");
        for (grammar.keyword_categories) |cat| {
            try w.writeAll(cat.name);
            try w.writeAll(" = [");
            for (cat.keywords, 0..) |kw, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try w.writeAll(kw);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }
        try w.writeAll("\n");
    }

    // [[patterns]]
    for (grammar.patterns) |pattern| {
        try w.writeAll("[[patterns]]\ntype = \"");
        try w.writeAll(pattern.type_name);
        try w.writeAll("\"\nsequence = [");
        for (pattern.sequence, 0..) |elem, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll("\"");
            const m = elem.matcher;
            if (m.capture) |cap| {
                // Capture: bare $field:KIND (the separator/suffix parameter form
                // was removed; modifiers emit as [[patterns.capture]] tables).
                try w.writeAll("$");
                try w.writeAll(cap.field_name);
                try w.writeAll(":");
                if (m.kind == .one) {
                    switch (m.kind.one) {
                        .identifier => try w.writeAll("IDENTIFIER"),
                        .number => try w.writeAll("NUMBER"),
                        .string => try w.writeAll("STRING"),
                        else => {},
                    }
                } else if (m.kind == .id) {
                    try w.writeAll(vocabKindName(grammar, m.kind.id));
                }
            } else switch (m.kind) {
                .any => {},
                .one => |k| switch (k) {
                    .identifier => switch (m.text) {
                        .any => try w.writeAll("identifier"),
                        .exact => |t| {
                            try w.writeAll(t);
                            try w.writeAll(":IDENTIFIER");
                        },
                    },
                    .number => switch (m.text) {
                        .any => try w.writeAll("number"),
                        .exact => |t| {
                            try w.writeAll(t);
                            try w.writeAll(":NUMBER");
                        },
                    },
                    .string => switch (m.text) {
                        .any => try w.writeAll("string"),
                        .exact => |t| {
                            try w.writeAll(t);
                            try w.writeAll(":STRING");
                        },
                    },
                    .keyword => {
                        if (m.text == .exact) try w.writeAll(m.text.exact);
                    },
                    .operator, .symbol, .delimiter => {
                        if (m.text == .exact) try w.writeAll(m.text.exact);
                    },
                    else => {},
                },
                .punctuation => {
                    if (m.text == .exact) try w.writeAll(m.text.exact);
                },
                .id => |id| {
                    try w.writeAll(vocabKindName(grammar, id));
                },
            }
            if (elem.is_optional) try w.writeAll("?");
            try w.writeAll("\"");
        }
        try w.writeAll("]\n");

        // position field
        if (pattern.position) |pos| {
            switch (pos) {
                .start => try w.writeAll("position = \"start\"\n"),
            }
        }

        // prior field (only when non-default)
        if (pattern.prior != 1.0) {
            try w.print("prior = {d}\n", .{pattern.prior});
        }

        // constraints
        for (pattern.constraints) |constraint| {
            try w.writeAll("\n[[patterns.constraints]]\n");
            try w.writeAll("type = \"");
            switch (constraint.type) {
                .not => try w.writeAll("not"),
            }
            try w.writeAll("\"\n");
            try w.print("depth = {d}\n", .{constraint.depth});
            if (constraint.field) |field| {
                try w.writeAll("field = \"");
                try w.writeAll(field);
                try w.writeAll("\"\n");
            }
            try w.writeAll("values = [");
            for (constraint.values, 0..) |val, j| {
                if (j > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try w.writeAll(val);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }

        // Capture modifier tables ([[patterns.capture]]).
        captures: for (pattern.captures) |cap| {
            if (cap.separator == null and cap.suffix_set == null) continue :captures;
            try w.writeAll("\n[[patterns.capture]]\n");
            try w.writeAll("field = \"");
            try w.writeAll(cap.field_name);
            try w.writeAll("\"\n");
            if (cap.separator) |sep| {
                try w.writeAll("separator = \"");
                try writeEscaped(w, sep);
                try w.writeAll("\"\n");
            }
            if (cap.suffix_set) |suf| {
                try w.writeAll("suffix = \"");
                try writeEscaped(w, suf);
                try w.writeAll("\"\n");
            }
        }

        // Count tables ([[patterns.count]]).
        for (pattern.count_specs) |spec| {
            try w.writeAll("\n[[patterns.count]]\n");
            try w.writeAll("field = \"");
            try w.writeAll(spec.field);
            try w.writeAll("\"\n");
            try w.writeAll("open = \"");
            try writeEscaped(w, spec.open);
            try w.writeAll("\"\n");
            try w.writeAll("close = \"");
            try writeEscaped(w, spec.close);
            try w.writeAll("\"\n");
            try w.writeAll("separator = \"");
            try writeEscaped(w, spec.separator);
            try w.writeAll("\"\n");
        }

        // Extent table ([[patterns.extent]]).
        if (pattern.extent) |ext| {
            try w.writeAll("\n[[patterns.extent]]\n");
            try w.writeAll("field = \"");
            try w.writeAll(ext.field);
            try w.writeAll("\"\n");
            switch (ext.mode) {
                .balanced => |b| {
                    try w.writeAll("open = \"");
                    try writeEscaped(w, b.open);
                    try w.writeAll("\"\n");
                    try w.writeAll("close = \"");
                    try writeEscaped(w, b.close);
                    try w.writeAll("\"\n");
                },
                .terminator => |t| {
                    try w.writeAll("terminator = \"");
                    try writeEscaped(w, t.terminator);
                    try w.writeAll("\"\n");
                    if (t.at_column) |c| {
                        try w.print("at_column = {d}\n", .{c});
                    }
                },
            }
        }
        try w.writeAll("\n");
    }

    // [blocks]
    if (grammar.blocks.open != null or grammar.blocks.close != null or grammar.blocks.indentation) {
        try w.writeAll("[blocks]\n");
        if (grammar.blocks.open) |open| {
            try w.writeAll("open = \"");
            try w.writeAll(open);
            try w.writeAll("\"\n");
        }
        if (grammar.blocks.close) |close| {
            try w.writeAll("close = \"");
            try w.writeAll(close);
            try w.writeAll("\"\n");
        }
        if (grammar.blocks.indentation) {
            try w.writeAll("indentation = true\n");
        }
    }

    // [comments] — always serialize when present (even if equals default)
    if (grammar.comments.line_prefixes.len > 0 or grammar.comments.block_open != null) {
        try w.writeAll("\n[comments]\n");

        // line prefixes
        if (grammar.comments.line_prefixes.len > 0) {
            try w.writeAll("line = [");
            for (grammar.comments.line_prefixes, 0..) |prefix, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                // Escape backslash and double-quote characters
                for (prefix) |ch| {
                    switch (ch) {
                        '\\' => try w.writeAll("\\\\"),
                        '"' => try w.writeAll("\\\""),
                        else => try w.writeByte(ch),
                    }
                }
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }

        // block delimiters
        if (grammar.comments.block_open) |open| {
            try w.writeAll("block_open = \"");
            for (open) |ch| {
                switch (ch) {
                    '\\' => try w.writeAll("\\\\"),
                    '"' => try w.writeAll("\\\""),
                    else => try w.writeByte(ch),
                }
            }
            try w.writeAll("\"\n");
        }
        if (grammar.comments.block_close) |close| {
            try w.writeAll("block_close = \"");
            for (close) |ch| {
                switch (ch) {
                    '\\' => try w.writeAll("\\\\"),
                    '"' => try w.writeAll("\\\""),
                    else => try w.writeByte(ch),
                }
            }
            try w.writeAll("\"\n");
        }
    }

    // [weights] — only serialize when values differ from defaults
    {
        const defaults = EvidenceWeights{};
        const wts = grammar.weights;
        if (wts.keyword != defaults.keyword or
            wts.identifier != defaults.identifier or
            wts.symbol != defaults.symbol or
            wts.block != defaults.block or
            wts.relaxed_keyword != defaults.relaxed_keyword)
        {
            try w.writeAll("\n[weights]\n");
            if (wts.keyword != defaults.keyword) {
                try w.print("keyword = {d}\n", .{wts.keyword});
            }
            if (wts.identifier != defaults.identifier) {
                try w.print("identifier = {d}\n", .{wts.identifier});
            }
            if (wts.symbol != defaults.symbol) {
                try w.print("symbol = {d}\n", .{wts.symbol});
            }
            if (wts.block != defaults.block) {
                try w.print("block = {d}\n", .{wts.block});
            }
            if (wts.relaxed_keyword != defaults.relaxed_keyword) {
                try w.print("relaxed_keyword = {d}\n", .{wts.relaxed_keyword});
            }
        }
    }

    // [tokens] — serialize the grammar-declared vocabulary when present
    if (grammar.tokens) |vocab| {
        try w.writeAll("\n[tokens]\n");
        for (vocab.kinds) |def| {
            try w.writeAll("[tokens.");
            try w.writeAll(def.name);
            try w.writeAll("]\n");
            switch (def.recognizer) {
                .char_class_run => |r| {
                    try w.writeAll("char_class_run = { start = \"");
                    try tokenizer.writeCharSetSpec(r.start, w);
                    try w.writeAll("\", \"continue\" = \"");
                    try tokenizer.writeCharSetSpec(r.cont, w);
                    try w.writeAll("\" }\n");
                },
                .delimited_span => |d| {
                    try w.writeAll("delimited_span = { open = \"");
                    try w.writeAll(d.open);
                    try w.writeAll("\", close = \"");
                    try w.writeAll(d.close);
                    try w.writeAll("\"");
                    if (d.escape) |esc| {
                        try w.writeAll(", escape = \"");
                        try tokenizer.writeCharSpec(esc, w);
                        try w.writeAll("\"");
                    }
                    try w.writeAll(" }\n");
                },
                .literal_set => |lits| {
                    try w.writeAll("literal_set = [");
                    for (lits, 0..) |lit, j| {
                        if (j > 0) try w.writeAll(", ");
                        try w.writeAll("\"");
                        for (lit) |ch| {
                            switch (ch) {
                                '\\' => try w.writeAll("\\\\"),
                                '"' => try w.writeAll("\\\""),
                                else => try w.writeByte(ch),
                            }
                        }
                        try w.writeAll("\"");
                    }
                    try w.writeAll("]\n");
                },
            }
        }
    }

    return aw.toOwnedSlice();
}

// --- Unit Tests ---

const testing = std.testing;

test "parseGrammar: full Rust-style grammar" {
    const source =
        \\[language]
        \\name = "rust"
        \\
        \\[keywords]
        \\function = ["fn"]
        \\struct = ["struct"]
        \\import = ["use"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[[patterns]]
        \\type = "struct"
        \\sequence = ["struct", "$name:IDENTIFIER"]
        \\
        \\[blocks]
        \\open = "{"
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqualStrings("rust", grammar.language_name.?);
    try testing.expectEqual(@as(usize, 3), grammar.keyword_categories.len);
    try testing.expectEqual(@as(usize, 3), grammar.keyword_table.len);
    try testing.expectEqual(@as(usize, 2), grammar.patterns.len);
    try testing.expectEqualStrings("function", grammar.patterns[0].type_name);
    try testing.expectEqual(@as(usize, 3), grammar.patterns[0].sequence.len);
    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].captures.len);
    try testing.expectEqualStrings("name", grammar.patterns[0].captures[0].field_name);
    try testing.expectEqualStrings("{", grammar.blocks.open.?);
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

test "parseGrammar: patterns only (minimal grammar)" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expect(grammar.language_name == null);
    try testing.expectEqual(@as(usize, 0), grammar.keyword_categories.len);
    try testing.expectEqual(@as(usize, 0), grammar.keyword_table.len);
    try testing.expectEqual(@as(usize, 1), grammar.patterns.len);
    try testing.expectEqualStrings("call", grammar.patterns[0].type_name);
}

test "parseGrammar: capture parsing" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 3), seq.len);
    try testing.expect(seq[0].matcher.kind == .one and seq[0].matcher.kind.one == .keyword);
    try testing.expect(seq[1].matcher.capture != null);
    try testing.expectEqualStrings("name", seq[1].matcher.capture.?.field_name);
    try testing.expectEqual(@as(usize, 1), seq[1].matcher.capture.?.position);
    try testing.expect(seq[2].matcher.kind == .punctuation);
}

test "parseGrammar: identifier_literal parsing" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["Config:IDENTIFIER", "identifier"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 2), seq.len);
    try testing.expect(seq[0].matcher.kind == .one and seq[0].matcher.kind.one == .identifier and seq[0].matcher.text == .exact);
    try testing.expectEqualStrings("Config", seq[0].matcher.text.exact);
    try testing.expect(seq[1].matcher.kind == .one and seq[1].matcher.kind.one == .identifier and seq[1].matcher.text == .any);
}

test "parseGrammar: missing patterns returns error" {
    const source =
        \\[language]
        \\name = "test"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.MissingPatterns, result);
}

test "parseGrammar: empty sequence returns error" {
    const source =
        \\[[patterns]]
        \\type = "bad"
        \\sequence = []
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.EmptyPatternSequence, result);
}

test "parseGrammar: invalid TOML returns error" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar("this is not valid toml [[[", arena.allocator());
    try testing.expectError(error.InvalidToml, result);
}

test "parseGrammar: keyword flattening" {
    const source =
        \\[keywords]
        \\function = ["fn", "def"]
        \\class = ["class", "struct"]
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["fn", "identifier"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 4), grammar.keyword_table.len);
    // All keywords from both categories should be in the flat table
    var found_fn = false;
    var found_def = false;
    var found_class = false;
    var found_struct = false;
    for (grammar.keyword_table) |kw| {
        if (std.mem.eql(u8, kw, "fn")) found_fn = true;
        if (std.mem.eql(u8, kw, "def")) found_def = true;
        if (std.mem.eql(u8, kw, "class")) found_class = true;
        if (std.mem.eql(u8, kw, "struct")) found_struct = true;
    }
    try testing.expect(found_fn);
    try testing.expect(found_def);
    try testing.expect(found_class);
    try testing.expect(found_struct);
}

test "parseGrammar: position = start" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\position = "start"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns.len);
    try testing.expect(grammar.patterns[0].position != null);
    try testing.expectEqual(PositionConstraint.start, grammar.patterns[0].position.?);
}

test "parseGrammar: invalid position value returns error" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\position = "invalid"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidPositionValue, result);
}

test "parseGrammar: pattern with no constraints defaults to empty" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.patterns[0].constraints.len);
}

test "parseGrammar: Phase 2 grammar backward compatibility (no position/constraints)" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expect(grammar.patterns[0].position == null);
    try testing.expectEqual(@as(usize, 0), grammar.patterns[0].constraints.len);
}

test "parseGrammar: depth=0 constraint with field and values" {
    const source =
        \\[[patterns]]
        \\type = "method"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 0
        \\field = "name"
        \\values = ["print", "RegExp"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].constraints.len);
    const c = grammar.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 0), c.depth);
    try testing.expectEqualStrings("name", c.field.?);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("print", c.values[0]);
    try testing.expectEqualStrings("RegExp", c.values[1]);
}

test "parseGrammar: depth=1 constraint (no field)" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun", "="]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].constraints.len);
    const c = grammar.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 1), c.depth);
    try testing.expect(c.field == null);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("fun", c.values[0]);
    try testing.expectEqualStrings("=", c.values[1]);
}

test "parseGrammar: depth=4 constraint (lookback window)" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 4
        \\values = ["-spec", "-type"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].constraints.len);
    const c = grammar.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 4), c.depth);
    try testing.expect(c.field == null);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("-spec", c.values[0]);
    try testing.expectEqualStrings("-type", c.values[1]);
}

test "parseGrammar: multiple constraints on one pattern" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\position = "start"
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 4
        \\values = ["-spec", "-type"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun", "="]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.patterns[0].constraints.len);

    const c0 = grammar.patterns[0].constraints[0];
    try testing.expectEqual(@as(u8, 4), c0.depth);
    try testing.expectEqual(@as(usize, 2), c0.values.len);
    try testing.expectEqualStrings("-spec", c0.values[0]);

    const c1 = grammar.patterns[0].constraints[1];
    try testing.expectEqual(@as(u8, 1), c1.depth);
    try testing.expectEqual(@as(usize, 2), c1.values.len);
    try testing.expectEqualStrings("fun", c1.values[0]);

    // Position should also be parsed
    try testing.expect(grammar.patterns[0].position != null);
    try testing.expectEqual(PositionConstraint.start, grammar.patterns[0].position.?);
}

test "parseGrammar: pattern with no constraints defaults to empty slice" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.patterns[0].constraints.len);
    try testing.expect(grammar.patterns[0].position == null);
}

// --- Formatter: Constraint Serialization Tests ---

test "formatGrammar: depth=0 constraint with field serialized" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "method",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{
                    .{ .field_name = "name", .position = 0 },
                },
                .constraints = &.{
                    .{
                        .type = .not,
                        .depth = 0,
                        .field = "name",
                        .values = &.{ "print", "RegExp" },
                    },
                },
            },
        },
        .blocks = .{},
    };

    const toml_str = try formatGrammar(grammar, alloc);

    // Verify the output contains the constraint section with field
    try testing.expect(std.mem.indexOf(u8, toml_str, "[[patterns.constraints]]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "type = \"not\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 0") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "field = \"name\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "values = [\"print\", \"RegExp\"]") != null);

    // Round-trip: parse back and verify
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 1), parsed.patterns[0].constraints.len);
    const c = parsed.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 0), c.depth);
    try testing.expectEqualStrings("name", c.field.?);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("print", c.values[0]);
    try testing.expectEqualStrings("RegExp", c.values[1]);
}

test "formatGrammar: depth=1 constraint without field serialized" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{
                    .{ .field_name = "name", .position = 0 },
                },
                .constraints = &.{
                    .{
                        .type = .not,
                        .depth = 1,
                        .values = &.{ "fun", "=" },
                    },
                },
            },
        },
        .blocks = .{},
    };

    const toml_str = try formatGrammar(grammar, alloc);

    // Verify the output contains the constraint section without field
    try testing.expect(std.mem.indexOf(u8, toml_str, "[[patterns.constraints]]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "type = \"not\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 1") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "field = ") == null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "values = [\"fun\", \"=\"]") != null);

    // Round-trip: parse back and verify
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 1), parsed.patterns[0].constraints.len);
    const c = parsed.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 1), c.depth);
    try testing.expect(c.field == null);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("fun", c.values[0]);
    try testing.expectEqualStrings("=", c.values[1]);
}

test "formatGrammar: multiple constraints on one pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{
                    .{ .field_name = "name", .position = 0 },
                },
                .position = .start,
                .constraints = &.{
                    .{
                        .type = .not,
                        .depth = 4,
                        .values = &.{ "-spec", "-type" },
                    },
                    .{
                        .type = .not,
                        .depth = 1,
                        .values = &.{ "fun", "=" },
                    },
                },
            },
        },
        .blocks = .{},
    };

    const toml_str = try formatGrammar(grammar, alloc);

    // Should contain two [[patterns.constraints]] sections
    // Count occurrences
    var count: usize = 0;
    var search_start: usize = 0;
    while (std.mem.indexOfPos(u8, toml_str, search_start, "[[patterns.constraints]]")) |pos| {
        count += 1;
        search_start = pos + 1;
    }
    try testing.expectEqual(@as(usize, 2), count);

    // Verify both depth values appear
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 4") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 1") != null);

    // Round-trip: parse back and verify
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.patterns[0].constraints.len);
    try testing.expectEqual(@as(u8, 4), parsed.patterns[0].constraints[0].depth);
    try testing.expectEqual(@as(u8, 1), parsed.patterns[0].constraints[1].depth);
    // Position should also survive
    try testing.expect(parsed.patterns[0].position != null);
    try testing.expectEqual(PositionConstraint.start, parsed.patterns[0].position.?);
}

test "formatGrammar: no constraints emits no constraints section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "call",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
    };

    const toml_str = try formatGrammar(grammar, alloc);

    // Should NOT contain any constraints section
    try testing.expect(std.mem.indexOf(u8, toml_str, "[[patterns.constraints]]") == null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "constraints") == null);

    // Round-trip: parse back and verify empty constraints
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 0), parsed.patterns[0].constraints.len);
}

// --- Property Tests ---

const minish = @import("minish");
const gen = minish.gen;

// Feature: phase2-grammar-automaton, Property 1: Grammar TOML round-trip
test "property: grammar TOML round-trip" {
    // Generate a random language name
    const name_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alpha });

    try minish.check(testing.allocator, name_gen, struct {
        fn prop(lang_name: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build a Grammar struct with the random name and a fixed pattern
            const original = Grammar{
                .language_name = lang_name,
                .keyword_categories = &.{
                    .{ .name = "function", .keywords = &.{"fn"} },
                },
                .keyword_table = &.{"fn"},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                        },
                        .captures = &.{
                            .{ .field_name = "name", .position = 1 },
                        },
                    },
                },
                .blocks = .{ .open = "{", .close = "}" },
            };

            // Round-trip: format → parse
            const toml_str = try formatGrammar(original, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify equivalence
            try testing.expectEqualStrings(lang_name, parsed.language_name.?);
            try testing.expectEqual(original.keyword_categories.len, parsed.keyword_categories.len);
            try testing.expectEqual(original.keyword_table.len, parsed.keyword_table.len);
            try testing.expectEqual(original.patterns.len, parsed.patterns.len);
            try testing.expectEqualStrings("function", parsed.patterns[0].type_name);
            try testing.expectEqual(original.patterns[0].sequence.len, parsed.patterns[0].sequence.len);
            try testing.expectEqual(original.patterns[0].captures.len, parsed.patterns[0].captures.len);
            try testing.expectEqualStrings("{", parsed.blocks.open.?);
            try testing.expectEqualStrings("}", parsed.blocks.close.?);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 1: Comment Config Round-Trip
// **Validates: Requirements 6.4**
test "property: comment config round-trip" {
    // Generate a random valid CommentConfig: prefix count seed, per-prefix length seed,
    // and whether block delimiters are present. Map seeds into valid ranges inside the body.
    const cfg_gen = comptime gen.tuple3(u8, u8, bool, gen.intRange(u8, 0, 255), gen.intRange(u8, 0, 255), gen.boolean());

    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u8, u8, bool }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // 0-16 prefixes
            const count: usize = @as(usize, vals[0]) % 17;
            // per-prefix length 1-8
            const prefix_len: usize = @as(usize, vals[1]) % 8 + 1;
            const has_block: bool = vals[2];

            // An all-empty config (no prefixes AND no block delimiters) is intentionally
            // serialized as NO [comments] section, which parses back as CommentConfig.default
            // (documented behavior). That case is not a faithful round-trip of the empty config,
            // so skip it here — it is covered by the dedicated formatGrammar unit test.
            if (count == 0 and !has_block) return;

            // Build arena-allocated ASCII prefixes. Avoid `"` and `\` so escaping is not
            // under test here (a separate unit test already covers escaping).
            const prefixes = try alloc.alloc([]const u8, count);
            for (prefixes, 0..) |*p, i| {
                const buf = try alloc.alloc(u8, prefix_len);
                for (buf) |*ch| {
                    // Deterministic printable ASCII letters based on index
                    ch.* = 'a' + @as(u8, @intCast(i % 26));
                }
                p.* = buf;
            }

            const cfg = CommentConfig{
                .line_prefixes = prefixes,
                .block_open = if (has_block) "/*" else null,
                .block_close = if (has_block) "*/" else null,
            };

            // Assemble a minimal Grammar (one pattern, required) carrying the config.
            const original = Grammar{
                .language_name = "test",
                .keyword_categories = &.{},
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
                .weights = .{},
                .comments = cfg,
            };

            const toml_str = try formatGrammar(original, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Line prefixes round-trip exactly.
            try testing.expectEqual(cfg.line_prefixes.len, parsed.comments.line_prefixes.len);
            for (cfg.line_prefixes, 0..) |p, i| {
                try testing.expectEqualStrings(p, parsed.comments.line_prefixes[i]);
            }

            // Block delimiters: both null or both equal.
            if (cfg.block_open) |open| {
                try testing.expect(parsed.comments.block_open != null);
                try testing.expectEqualStrings(open, parsed.comments.block_open.?);
                try testing.expectEqualStrings(cfg.block_close.?, parsed.comments.block_close.?);
            } else {
                try testing.expect(parsed.comments.block_open == null);
                try testing.expect(parsed.comments.block_close == null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 7: Unpaired Block Delimiter Rejection
// **Validates: Requirements 1.5**
test "property: unpaired block delimiter rejection" {
    // Choose which single block key to emit: true = block_open only, false = block_close only.
    const which_gen = comptime gen.boolean();

    try minish.check(testing.allocator, which_gen, struct {
        fn prop(open_only: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            // Minimal [[patterns]] block so parseGrammar does not fail with MissingPatterns.
            try w.writeAll("[[patterns]]\ntype = \"x\"\nsequence = [\"identifier\"]\n\n[comments]\n");
            if (open_only) {
                try w.writeAll("block_open = \"/*\"\n");
            } else {
                try w.writeAll("block_close = \"*/\"\n");
            }
            const source = aw.written();

            try testing.expectError(error.UnpairedBlockDelimiter, parseGrammar(source, alloc));
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 2: Grammar TOML round-trip with position
test "property: grammar TOML round-trip with position" {
    // Generate a random boolean for position (true = .start, false = null)
    const bool_gen = comptime gen.boolean();

    try minish.check(testing.allocator, bool_gen, struct {
        fn prop(has_position: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const original = Grammar{
                .language_name = "test",
                .keyword_categories = &.{},
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                        },
                        .captures = &.{
                            .{ .field_name = "name", .position = 1 },
                        },
                        .position = if (has_position) .start else null,
                    },
                },
                .blocks = .{},
            };

            // Round-trip: format → parse
            const toml_str = try formatGrammar(original, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify position round-trips
            if (has_position) {
                try testing.expect(parsed.patterns[0].position != null);
                try testing.expectEqual(PositionConstraint.start, parsed.patterns[0].position.?);
            } else {
                try testing.expect(parsed.patterns[0].position == null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 2: Keyword table flattening
test "property: keyword table flattening" {
    // Generate random keyword strings
    const kw_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, kw_gen, struct {
        fn prop(kw: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build TOML with two categories each containing the random keyword
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            try w.writeAll("[keywords]\ncat_a = [\"");
            try w.writeAll(kw);
            try w.writeAll("\"]\ncat_b = [\"other\"]\n\n[[patterns]]\ntype = \"x\"\nsequence = [\"identifier\"]\n");
            const source = aw.written();

            const grammar = try parseGrammar(source, alloc);

            // Flat table should contain both keywords
            try testing.expectEqual(@as(usize, 2), grammar.keyword_table.len);
            var found_kw = false;
            var found_other = false;
            for (grammar.keyword_table) |k| {
                if (std.mem.eql(u8, k, kw)) found_kw = true;
                if (std.mem.eql(u8, k, "other")) found_other = true;
            }
            try testing.expect(found_kw);
            try testing.expect(found_other);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 3: Invalid TOML rejection
test "property: invalid TOML rejection" {
    // Generate random strings that are unlikely to be valid TOML with [[patterns]]
    const garbage_gen = gen.string(.{ .min_len = 1, .max_len = 64, .charset = .ascii });

    try minish.check(testing.allocator, garbage_gen, struct {
        fn prop(input: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();

            const result = parseGrammar(input, arena.allocator());
            // Should either fail with InvalidToml or MissingPatterns (valid TOML but no patterns)
            // It should NOT succeed unless the random string happens to be a valid grammar
            if (result) |grammar| {
                // If it somehow parsed, it must at least have patterns
                try testing.expect(grammar.patterns.len > 0);
            } else |err| {
                try testing.expect(err == error.InvalidToml or err == error.MissingPatterns);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Example Grammar File Verification Tests ---

test "example grammar: erlang.toml parses without errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const file = try std.Io.Dir.cwd().openFile(testing.io, "examples/grammars/erlang.toml", .{});
    defer file.close(testing.io);
    var fbuf: [4096]u8 = undefined;
    var file_reader = file.reader(testing.io, &fbuf);
    const source = try file_reader.interface.allocRemaining(alloc, .unlimited);
    const grammar = try parseGrammar(source, alloc);
    try testing.expectEqualStrings("erlang", grammar.language_name.?);
    try testing.expect(grammar.patterns.len >= 7);
    try testing.expect(grammar.keyword_table.len > 0);
    try testing.expectEqualStrings("begin", grammar.blocks.open.?);
    try testing.expectEqualStrings("end", grammar.blocks.close.?);
    // Verify function pattern has position and constraints
    for (grammar.patterns) |p| {
        if (std.mem.eql(u8, p.type_name, "function")) {
            try testing.expect(p.position != null);
            try testing.expectEqual(PositionConstraint.start, p.position.?);
            // Verify constraints replaced exclude/not_preceded_by
            try testing.expectEqual(@as(usize, 2), p.constraints.len);
            // First constraint: depth=4 lookback (replaces exclude)
            try testing.expectEqual(ConstraintType.not, p.constraints[0].type);
            try testing.expectEqual(@as(u8, 4), p.constraints[0].depth);
            try testing.expect(p.constraints[0].field == null);
            try testing.expectEqual(@as(usize, 2), p.constraints[0].values.len);
            try testing.expectEqualStrings("-spec", p.constraints[0].values[0]);
            try testing.expectEqualStrings("-type", p.constraints[0].values[1]);
            // Second constraint: depth=1 preceding token (replaces not_preceded_by)
            try testing.expectEqual(ConstraintType.not, p.constraints[1].type);
            try testing.expectEqual(@as(u8, 1), p.constraints[1].depth);
            try testing.expect(p.constraints[1].field == null);
            try testing.expectEqual(@as(usize, 2), p.constraints[1].values.len);
            try testing.expectEqualStrings("fun", p.constraints[1].values[0]);
            try testing.expectEqualStrings("=", p.constraints[1].values[1]);
            break;
        }
    }
}

test "example grammar: zig.toml parses without errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const file = try std.Io.Dir.cwd().openFile(testing.io, "examples/grammars/zig.toml", .{});
    defer file.close(testing.io);
    var fbuf: [4096]u8 = undefined;
    var file_reader = file.reader(testing.io, &fbuf);
    const source = try file_reader.interface.allocRemaining(alloc, .unlimited);
    const grammar = try parseGrammar(source, alloc);
    try testing.expectEqualStrings("zig", grammar.language_name.?);
    try testing.expect(grammar.patterns.len >= 5);
    try testing.expect(grammar.keyword_table.len > 0);
    try testing.expectEqualStrings("{", grammar.blocks.open.?);
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

// --- Bug Condition Exploration Tests (empty-blocks-misleading-error) ---
// Property 1: Empty Block Delimiters Cause Misleading Error
// These tests encode the EXPECTED (correct) behavior.
// They MUST FAIL on unfixed code — failure confirms the bug exists.

// Concrete unit test: both open and close empty
test "bug exploration: both empty block delimiters treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = ""
        \\close = ""
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());

    // Expected: parsing succeeds (no MissingPatterns error)
    const grammar = result catch |err| {
        std.debug.print("COUNTEREXAMPLE: both empty delimiters caused {s}\n", .{@errorName(err)});
        return err;
    };

    // Expected: empty strings become null, not non-null empty slices
    if (grammar.blocks.open) |open| {
        std.debug.print("COUNTEREXAMPLE: blocks.open is non-null with len={d}\n", .{open.len});
        return error.TestUnexpectedResult;
    }
    if (grammar.blocks.close) |close| {
        std.debug.print("COUNTEREXAMPLE: blocks.close is non-null with len={d}\n", .{close.len});
        return error.TestUnexpectedResult;
    }
}

// Concrete unit test: empty open only
test "bug exploration: empty open delimiter treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = ""
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());

    const grammar = result catch |err| {
        std.debug.print("COUNTEREXAMPLE: empty open + non-empty close caused {s}\n", .{@errorName(err)});
        return err;
    };

    // Expected: open = null (was empty string)
    if (grammar.blocks.open) |open| {
        std.debug.print("COUNTEREXAMPLE: blocks.open is non-null with len={d}\n", .{open.len});
        return error.TestUnexpectedResult;
    }

    // Expected: close = "}" (preserved)
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

// Concrete unit test: empty close only
test "bug exploration: empty close delimiter treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = "{"
        \\close = ""
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());

    const grammar = result catch |err| {
        std.debug.print("COUNTEREXAMPLE: non-empty open + empty close caused {s}\n", .{@errorName(err)});
        return err;
    };

    // Expected: open = "{" (preserved)
    try testing.expectEqualStrings("{", grammar.blocks.open.?);

    // Expected: close = null (was empty string)
    if (grammar.blocks.close) |close| {
        std.debug.print("COUNTEREXAMPLE: blocks.close is non-null with len={d}\n", .{close.len});
        return error.TestUnexpectedResult;
    }
}

// Property-based test: empty block delimiters should be treated as absent
test "property: empty block delimiters treated as absent" {
    // Generate a boolean (true = open empty, false = close empty) and a random pattern type
    const pair_gen = comptime gen.tuple2(
        bool,
        []const u8,
        gen.boolean(),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { bool, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const open_empty = vals[0];
            const pattern_type = vals[1];

            // Build TOML with empty delimiter(s) and a valid [[patterns]] section
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            try w.writeAll("[[patterns]]\ntype = \"");
            try w.writeAll(pattern_type);
            try w.writeAll("\"\nsequence = [\"identifier\", \"(\"]\n\n[blocks]\n");

            if (open_empty) {
                try w.writeAll("open = \"\"\nclose = \"}\"\n");
            } else {
                try w.writeAll("open = \"{\"\nclose = \"\"\n");
            }

            const source = aw.written();
            const result = parseGrammar(source, alloc);

            // Expected: parsing succeeds (no MissingPatterns)
            const grammar = result catch |err| {
                std.debug.print("COUNTEREXAMPLE: pattern_type=\"{s}\" open_empty={} caused {s}\n", .{ pattern_type, open_empty, @errorName(err) });
                return err;
            };

            // Expected: empty delimiter becomes null
            if (open_empty) {
                if (grammar.blocks.open) |open| {
                    std.debug.print("COUNTEREXAMPLE: open_empty=true but blocks.open is non-null len={d}\n", .{open.len});
                    return error.TestUnexpectedResult;
                }
                // Non-empty delimiter preserved
                try testing.expectEqualStrings("}", grammar.blocks.close.?);
            } else {
                if (grammar.blocks.close) |close| {
                    std.debug.print("COUNTEREXAMPLE: close_empty=true but blocks.close is non-null len={d}\n", .{close.len});
                    return error.TestUnexpectedResult;
                }
                // Non-empty delimiter preserved
                try testing.expectEqualStrings("{", grammar.blocks.open.?);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Preservation Property Tests (empty-blocks-misleading-error) ---
// Property 2: Non-Empty Delimiter Behavior Unchanged
// These tests capture baseline behavior on UNFIXED code for non-buggy inputs.
// They MUST PASS on both unfixed and fixed code.

// Concrete preservation test: non-empty delimiters preserved
test "preservation: non-empty delimiters preserved correctly" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = "{"
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqualStrings("{", grammar.blocks.open.?);
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

// Concrete preservation test: multi-char delimiters preserved
test "preservation: multi-char delimiters preserved correctly" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = "begin"
        \\close = "end"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqualStrings("begin", grammar.blocks.open.?);
    try testing.expectEqualStrings("end", grammar.blocks.close.?);
}

// Concrete preservation test: no [blocks] section → null defaults
test "preservation: no blocks section returns null defaults" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expect(grammar.blocks.open == null);
    try testing.expect(grammar.blocks.close == null);
    try testing.expect(grammar.blocks.indentation == false);
}

// Concrete preservation test: missing [[patterns]] still returns error
test "preservation: missing patterns still returns MissingPatterns" {
    const source =
        \\[language]
        \\name = "test"
        \\
        \\[blocks]
        \\open = "{"
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.MissingPatterns, result);
}

// Concrete preservation test: indentation-only blocks
test "preservation: indentation-only blocks with null delimiters" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["def", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\indentation = true
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expect(grammar.blocks.open == null);
    try testing.expect(grammar.blocks.close == null);
    try testing.expect(grammar.blocks.indentation == true);
}

// Property-based test: non-empty delimiters are always preserved
test "property: non-empty block delimiters preserved" {
    // Generate random non-empty delimiter strings (alpha, len 1-8)
    const pair_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const open_delim = vals[0];
            const close_delim = vals[1];

            // Build TOML with non-empty delimiters and a valid [[patterns]] section
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            try w.writeAll("[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\"]\n\n[blocks]\nopen = \"");
            try w.writeAll(open_delim);
            try w.writeAll("\"\nclose = \"");
            try w.writeAll(close_delim);
            try w.writeAll("\"\n");

            const source = aw.written();
            const grammar = try parseGrammar(source, alloc);

            // Non-empty delimiters must be preserved exactly
            try testing.expectEqualStrings(open_delim, grammar.blocks.open.?);
            try testing.expectEqualStrings(close_delim, grammar.blocks.close.?);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 2: Optional Element Tests ---

// Feature: probabilistic-confidence-scoring, Property 4: Optional element parsing round-trip
// **Validates: Requirements 2.1, 2.5, 2.6**
test "property: optional element parsing round-trip" {
    // Generate a random boolean for is_optional and a random matcher type (0-3)
    // 0 = keyword_literal, 1 = symbol_literal, 2 = identifier, 3 = identifier_literal
    const pair_gen = comptime gen.tuple2(
        bool,
        u8,
        gen.boolean(),
        gen.intRange(u8, 0, 3),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { bool, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const is_optional = vals[0];
            const matcher_type = vals[1];

            // Build a Grammar with a single pattern containing one element
            const elem: SequenceElement = switch (matcher_type) {
                0 => .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = is_optional },
                1 => .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = is_optional },
                2 => .{ .matcher = .{ .kind = .{ .one = .identifier } }, .is_optional = is_optional },
                3 => .{ .matcher = .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } }, .is_optional = is_optional },
                else => unreachable,
            };

            // We need at least one required element for a valid pattern,
            // so add a required keyword before the test element
            const original = Grammar{
                .language_name = "test",
                .keyword_categories = &.{},
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "test_pattern",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "def" } } },
                            elem,
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
            };

            // Round-trip: format → parse
            const toml_str = try formatGrammar(original, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify the second element's is_optional flag is preserved
            try testing.expectEqual(@as(usize, 1), parsed.patterns.len);
            try testing.expectEqual(@as(usize, 2), parsed.patterns[0].sequence.len);

            const parsed_elem = parsed.patterns[0].sequence[1];
            try testing.expectEqual(is_optional, parsed_elem.is_optional);

            // Verify the matcher type is preserved
            const orig_tag: u8 = matcherTag(elem.matcher);
            const parsed_tag: u8 = matcherTag(parsed_elem.matcher);
            try testing.expectEqual(orig_tag, parsed_tag);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 2: Optional Element Unit Tests (loader) ---

test "parseGrammar: optional symbol_literal with ? suffix" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "{?"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 3), seq.len);
    // "{?" → symbol_literal "{" with is_optional = true
    try testing.expect(seq[2].matcher.kind == .punctuation);
    try testing.expectEqualStrings("{", seq[2].matcher.text.exact);
    try testing.expect(seq[2].is_optional);
    // First two elements should NOT be optional
    try testing.expect(!seq[0].is_optional);
    try testing.expect(!seq[1].is_optional);
}

test "parseGrammar: optional keyword_literal with ? suffix" {
    const source =
        \\[[patterns]]
        \\type = "test"
        \\sequence = ["fn?", "identifier"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 2), seq.len);
    // "fn?" → keyword_literal "fn" with is_optional = true
    try testing.expect(seq[0].matcher.kind == .one and seq[0].matcher.kind.one == .keyword);
    try testing.expectEqualStrings("fn", seq[0].matcher.text.exact);
    try testing.expect(seq[0].is_optional);
    // "identifier" → identifier with is_optional = false
    try testing.expect(seq[1].matcher.kind == .one and seq[1].matcher.kind.one == .identifier);
    try testing.expect(!seq[1].is_optional);
}

test "parseGrammar: optional identifier with ? suffix" {
    const source =
        \\[[patterns]]
        \\type = "test"
        \\sequence = ["fn", "identifier?"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 2), seq.len);
    // "identifier?" → identifier with is_optional = true
    try testing.expect(seq[1].matcher.kind == .one and seq[1].matcher.kind.one == .identifier);
    try testing.expect(seq[1].is_optional);
}

test "formatGrammar: round-trip preserves optional elements" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = true },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
    };

    const toml_str = try formatGrammar(original, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectEqual(@as(usize, 3), parsed.patterns[0].sequence.len);
    try testing.expect(!parsed.patterns[0].sequence[0].is_optional);
    try testing.expect(!parsed.patterns[0].sequence[1].is_optional);
    try testing.expect(parsed.patterns[0].sequence[2].is_optional);
    try testing.expect(parsed.patterns[0].sequence[2].matcher.kind == .punctuation);
    try testing.expectEqualStrings("{", parsed.patterns[0].sequence[2].matcher.text.exact);
}

// --- Phase 5: Configurable Weights Property Tests ---

// Feature: probabilistic-confidence-scoring, Property 9: Weight parsing with defaults
// **Validates: Requirements 5.1, 5.2, 5.3**
test "property: weight parsing with defaults" {
    // Generate a random bitmask (0-31) to select which weight keys to include,
    // and random percentage values (0-100) for each key.
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, 31),
        gen.intRange(u8, 0, 100),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const bitmask = vals[0];
            const pct = vals[1];
            const weight_val: f32 = @as(f32, @floatFromInt(pct)) / 100.0;

            const keys = [_][]const u8{ "keyword", "identifier", "symbol", "block", "relaxed_keyword" };
            const defaults = [_]f32{ 0.5, 0.2, 0.2, 0.3, 0.1 };

            // Build TOML with a [weights] section containing only selected keys
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            try w.writeAll("[[patterns]]\ntype = \"test\"\nsequence = [\"identifier\", \"(\"]\n\n");

            var has_any = false;
            for (0..5) |i| {
                if (bitmask & (@as(u8, 1) << @intCast(i)) != 0) {
                    if (!has_any) {
                        try w.writeAll("[weights]\n");
                        has_any = true;
                    }
                    try w.print("{s} = {d:.2}\n", .{ keys[i], weight_val });
                }
            }

            const source = aw.written();
            const grammar = try parseGrammar(source, alloc);

            // Verify: specified keys have custom values, omitted keys have defaults
            const parsed_vals = [_]f32{
                grammar.weights.keyword,
                grammar.weights.identifier,
                grammar.weights.symbol,
                grammar.weights.block,
                grammar.weights.relaxed_keyword,
            };

            for (0..5) |i| {
                if (bitmask & (@as(u8, 1) << @intCast(i)) != 0) {
                    // Specified key: should have custom value
                    try testing.expectApproxEqAbs(weight_val, parsed_vals[i], 0.01);
                } else {
                    // Omitted key: should have default value
                    try testing.expectApproxEqAbs(defaults[i], parsed_vals[i], 0.001);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 10: Negative weight rejection
// **Validates: Requirements 5.5**
test "property: negative weight rejection" {
    // Generate a random key index (0-4) and a random negative percentage (1-100)
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, 4),
        gen.intRange(u8, 1, 100),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const key_idx = vals[0];
            const pct = vals[1];
            const neg_val: f32 = -@as(f32, @floatFromInt(pct)) / 100.0;

            const keys = [_][]const u8{ "keyword", "identifier", "symbol", "block", "relaxed_keyword" };

            // Build TOML with a negative weight value
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            try w.writeAll("[[patterns]]\ntype = \"test\"\nsequence = [\"identifier\", \"(\"]\n\n[weights]\n");
            try w.print("{s} = {d:.2}\n", .{ keys[key_idx], neg_val });

            const source = aw.written();
            const result = parseGrammar(source, alloc);
            try testing.expectError(error.InvalidWeightValue, result);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 11: Grammar TOML round-trip with weights
// **Validates: Requirements 5.6**
test "property: grammar TOML round-trip with weights" {
    // Generate 5 random percentage values (0-100) for each weight key
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 0, 100),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Use the 3 generated values to derive 5 weight values
            const w_keyword: f32 = @as(f32, @floatFromInt(vals[0])) / 100.0;
            const w_identifier: f32 = @as(f32, @floatFromInt(vals[1])) / 100.0;
            const w_symbol: f32 = @as(f32, @floatFromInt(vals[2])) / 100.0;
            // Derive block and relaxed_keyword from combinations
            const w_block: f32 = @as(f32, @floatFromInt((vals[0] +% vals[1]) % 101)) / 100.0;
            const w_relaxed: f32 = @as(f32, @floatFromInt((vals[1] +% vals[2]) % 101)) / 100.0;

            const original = Grammar{
                .language_name = "test",
                .keyword_categories = &.{},
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
                .weights = .{
                    .keyword = w_keyword,
                    .identifier = w_identifier,
                    .symbol = w_symbol,
                    .block = w_block,
                    .relaxed_keyword = w_relaxed,
                },
            };

            // Round-trip: format → parse
            const toml_str = try formatGrammar(original, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify weight values are preserved
            try testing.expectApproxEqAbs(w_keyword, parsed.weights.keyword, 0.01);
            try testing.expectApproxEqAbs(w_identifier, parsed.weights.identifier, 0.01);
            try testing.expectApproxEqAbs(w_symbol, parsed.weights.symbol, 0.01);
            try testing.expectApproxEqAbs(w_block, parsed.weights.block, 0.01);
            try testing.expectApproxEqAbs(w_relaxed, parsed.weights.relaxed_keyword, 0.01);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 5: Configurable Weights Unit Tests (loader) ---

test "parseGrammar: partial weight spec uses defaults for omitted keys" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[weights]
        \\keyword = 0.6
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    // keyword overridden
    try testing.expectApproxEqAbs(@as(f32, 0.6), grammar.weights.keyword, 0.001);
    // others use defaults
    try testing.expectApproxEqAbs(@as(f32, 0.2), grammar.weights.identifier, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.2), grammar.weights.symbol, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.3), grammar.weights.block, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.1), grammar.weights.relaxed_keyword, 0.001);
}

test "parseGrammar: negative weight returns InvalidWeightValue" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[weights]
        \\keyword = -0.5
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidWeightValue, result);
}

test "parseGrammar: round-trip with all weight fields" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{
            .keyword = 0.7,
            .identifier = 0.3,
            .symbol = 0.15,
            .block = 0.4,
            .relaxed_keyword = 0.05,
        },
    };

    const toml_str = try formatGrammar(original, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectApproxEqAbs(@as(f32, 0.7), parsed.weights.keyword, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.3), parsed.weights.identifier, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.15), parsed.weights.symbol, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.4), parsed.weights.block, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.05), parsed.weights.relaxed_keyword, 0.01);
}

test "parseGrammar: omitted weights section uses all defaults" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const defaults = EvidenceWeights{};
    try testing.expectApproxEqAbs(defaults.keyword, grammar.weights.keyword, 0.001);
    try testing.expectApproxEqAbs(defaults.identifier, grammar.weights.identifier, 0.001);
    try testing.expectApproxEqAbs(defaults.symbol, grammar.weights.symbol, 0.001);
    try testing.expectApproxEqAbs(defaults.block, grammar.weights.block, 0.001);
    try testing.expectApproxEqAbs(defaults.relaxed_keyword, grammar.weights.relaxed_keyword, 0.001);
}

test "parseGrammar: exclude field returns DeprecatedField error" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\exclude = ["-spec"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.DeprecatedField, result);
}

test "parseGrammar: not_preceded_by field returns DeprecatedField error" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\not_preceded_by = ["fun"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.DeprecatedField, result);
}

// Feature: unified-constraint-system, Property 2: Invalid constraint configuration rejection
// **Validates: Requirements 1.3, 1.4, 1.6, 1.7**
test "property: invalid constraint configuration rejection" {
    // Generate a case selector (0-3) and random strings for type/field names
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        u8,
        gen.intRange(u8, 0, 3),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.intRange(u8, 1, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const case = vals[0];
            const rand_str = vals[1];
            const rand_depth = vals[2];

            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            // Common pattern prefix
            try w.writeAll(
                \\[[patterns]]
                \\type = "function"
                \\sequence = ["$name:IDENTIFIER", "("]
                \\
                \\[[patterns.constraints]]
                \\
            );

            switch (case) {
                0 => {
                    // Case 1: type is a random non-"not" string → InvalidConstraintType
                    // Ensure the random string is not "not"
                    const type_str = if (std.mem.eql(u8, rand_str, "not")) "invalid" else rand_str;
                    try w.writeAll("type = \"");
                    try w.writeAll(type_str);
                    try w.writeAll("\"\ndepth = 1\nvalues = [\"x\"]\n");

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintType, result);
                },
                1 => {
                    // Case 2: depth=0 with no field → InvalidConstraintDepth
                    try w.writeAll("type = \"not\"\ndepth = 0\nvalues = [\"x\"]\n");

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintDepth, result);
                },
                2 => {
                    // Case 3: depth>0 with a field present → InvalidConstraintField
                    try w.print("type = \"not\"\ndepth = {d}\nfield = \"{s}\"\nvalues = [\"x\"]\n", .{ rand_depth, rand_str });

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintField, result);
                },
                3 => {
                    // Case 4: values is empty array → InvalidConstraintValues
                    try w.writeAll("type = \"not\"\ndepth = 1\nvalues = []\n");

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintValues, result);
                },
                else => unreachable,
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 1: Grammar TOML round-trip with constraints
// **Validates: Requirements 1.1, 1.2, 1.5, 7.1, 7.2, 7.3, 7.4, 10.3, 10.4**
test "property: grammar TOML round-trip with constraints" {
    // Generate depth (0-8), a random alphanumeric string (for field name and values),
    // and num_values (1-3)
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        u8,
        gen.intRange(u8, 0, 8),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alphanumeric }),
        gen.intRange(u8, 1, 3),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const depth = vals[0];
            const rand_str = vals[1];
            const num_values = vals[2];

            // Build TOML source with a pattern containing a constraint
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            try w.writeAll(
                \\[[patterns]]
                \\type = "method"
                \\sequence = ["$name:IDENTIFIER", "("]
                \\
                \\[[patterns.constraints]]
                \\type = "not"
                \\
            );

            try w.print("depth = {d}\n", .{depth});

            // For depth=0, include a field key; for depth>0, omit it
            if (depth == 0) {
                try w.writeAll("field = \"");
                try w.writeAll(rand_str);
                try w.writeAll("\"\n");
            }

            // Build values array with num_values entries derived from rand_str
            try w.writeAll("values = [");
            for (0..num_values) |i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try w.writeAll(rand_str);
                try w.print("{d}", .{i});
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");

            const source = aw.written();

            // Step 1: Parse the TOML source
            const grammar1 = try parseGrammar(source, alloc);

            // Step 2: Format back to TOML
            const formatted = try formatGrammar(grammar1, alloc);

            // Step 3: Parse the formatted output
            const grammar2 = try parseGrammar(formatted, alloc);

            // Step 4: Verify constraints match
            try testing.expectEqual(@as(usize, 1), grammar1.patterns.len);
            try testing.expectEqual(@as(usize, 1), grammar2.patterns.len);

            const c1 = grammar1.patterns[0].constraints;
            const c2 = grammar2.patterns[0].constraints;

            try testing.expectEqual(c1.len, c2.len);
            try testing.expectEqual(@as(usize, 1), c1.len);

            // Verify constraint type
            try testing.expectEqual(c1[0].type, c2[0].type);
            try testing.expectEqual(ConstraintType.not, c2[0].type);

            // Verify depth
            try testing.expectEqual(c1[0].depth, c2[0].depth);
            try testing.expectEqual(depth, c2[0].depth);

            // Verify field
            if (depth == 0) {
                try testing.expect(c1[0].field != null);
                try testing.expect(c2[0].field != null);
                try testing.expectEqualStrings(c1[0].field.?, c2[0].field.?);
                try testing.expectEqualStrings(rand_str, c2[0].field.?);
            } else {
                try testing.expect(c1[0].field == null);
                try testing.expect(c2[0].field == null);
            }

            // Verify values
            try testing.expectEqual(c1[0].values.len, c2[0].values.len);
            try testing.expectEqual(@as(usize, num_values), c2[0].values.len);
            for (c1[0].values, c2[0].values) |v1, v2| {
                try testing.expectEqualStrings(v1, v2);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 6: Configurable Comment Prefixes Unit Tests ---

test "parseGrammar: valid line array with single prefix" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["%"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("%", grammar.comments.line_prefixes[0]);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: valid line array with multiple prefixes" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "#", "--"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 3), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("--", grammar.comments.line_prefixes[2]);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: valid block_open/block_close pair" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "/*"
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.comments.line_prefixes.len); // no line key -> empty
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);
}

test "parseGrammar: missing [comments] section produces default config" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const default = CommentConfig.default;
    try testing.expectEqual(default.line_prefixes.len, grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);
}

test "parseGrammar: empty line array produces empty prefixes" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = []
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.comments.line_prefixes.len);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: empty string entries treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "", "#"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    // Empty string should be skipped, not included
    try testing.expect(!std.mem.eql(u8, "", grammar.comments.line_prefixes[0]));
    try testing.expect(!std.mem.eql(u8, "", grammar.comments.line_prefixes[1]));
}

test "parseGrammar: UnpairedBlockDelimiter when only block_open present" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "/*"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.UnpairedBlockDelimiter, result);
}

test "parseGrammar: UnpairedBlockDelimiter when only block_close present" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.UnpairedBlockDelimiter, result);
}

test "parseGrammar: CommentPrefixTooLong for prefix > 8 chars" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "123456789"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.CommentPrefixTooLong, result);
}

test "parseGrammar: TooManyLinePrefixes for > 16 entries" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.TooManyLinePrefixes, result);
}

test "parseGrammar: BlockDelimiterTooLong for delimiter > 8 chars" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "123456789"
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.BlockDelimiterTooLong, result);
}

test "parseGrammar: multi-character prefixes accepted" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["--", "%%", "<!--"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 3), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("--", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("%%", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("<!--", grammar.comments.line_prefixes[2]);
}

test "parseGrammar: invalid line type returns InvalidCommentLineType" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = 123
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidCommentLineType, result);
}
test "parseGrammar: [language] extensions parses into Grammar.extensions" {
    const source =
        \\[language]
        \\name = "erlang"
        \\extensions = [".erl", ".escript"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.extensions.len);
    try testing.expectEqualStrings(".erl", grammar.extensions[0]);
    try testing.expectEqualStrings(".escript", grammar.extensions[1]);
}

test "parseGrammar: absent or empty extensions yield empty slice" {
    // No [language] table at all.
    const no_language =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    // [language] present, extensions key absent.
    const no_key =
        \\[language]
        \\name = "x"
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    // Explicit empty array.
    const empty_array =
        \\[language]
        \\name = "x"
        \\extensions = []
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g1 = try parseGrammar(no_language, arena.allocator());
    const g2 = try parseGrammar(no_key, arena.allocator());
    const g3 = try parseGrammar(empty_array, arena.allocator());
    try testing.expectEqual(@as(usize, 0), g1.extensions.len);
    try testing.expectEqual(@as(usize, 0), g2.extensions.len);
    try testing.expectEqual(@as(usize, 0), g3.extensions.len);
}

test "parseGrammar: invalid extensions return InvalidExtensionsList" {
    const non_array =
        \\[language]
        \\name = "x"
        \\extensions = ".erl"
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    const non_string =
        \\[language]
        \\name = "x"
        \\extensions = [123]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    const empty_string =
        \\[language]
        \\name = "x"
        \\extensions = [""]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidExtensionsList, parseGrammar(non_array, arena.allocator()));
    try testing.expectError(error.InvalidExtensionsList, parseGrammar(non_string, arena.allocator()));
    try testing.expectError(error.InvalidExtensionsList, parseGrammar(empty_string, arena.allocator()));
}

test "formatGrammar: emits extensions under [language] and round-trips" {
    const source =
        \\[language]
        \\name = "erlang"
        \\extensions = [".erl", ".escript"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());
    const formatted = try formatGrammar(grammar, arena.allocator());
    try testing.expect(std.mem.indexOf(u8, formatted, "extensions = [\".erl\", \".escript\"]") != null);
    const reparsed = try parseGrammar(formatted, arena.allocator());
    try testing.expectEqual(@as(usize, 2), reparsed.extensions.len);
    try testing.expectEqualStrings(".erl", reparsed.extensions[0]);
    try testing.expectEqualStrings(".escript", reparsed.extensions[1]);
}

test "parseGrammar: invalid block type returns InvalidCommentBlockType" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = 123
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidCommentBlockType, result);
}

test "formatGrammar: round-trip with comments section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language_name = "test",
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{ "%", "--" },
            .block_open = "/*",
            .block_close = "*/",
        },
    };

    const toml_str = try formatGrammar(original, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len);
    try testing.expectEqualStrings("%", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("--", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed.comments.block_close.?);
}

test "formatGrammar: comments with special characters escaped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{ "\"q\"", "b\\s" },
            .block_open = "o\"q",
            .block_close = "c\\s",
        },
    };

    const toml_str = try formatGrammar(original, alloc);
    // Should contain escaped versions
    try testing.expect(std.mem.indexOf(u8, toml_str, "\\\"q\\\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "b\\\\s") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "o\\\"q") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "c\\\\s") != null);

    // Round-trip should work
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len);
    try testing.expectEqualStrings("\"q\"", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("b\\s", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("o\"q", parsed.comments.block_open.?);
    try testing.expectEqualStrings("c\\s", parsed.comments.block_close.?);
}

test "formatGrammar: empty config omits [comments] section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{},
            .block_open = null,
            .block_close = null,
        },
    };

    const toml_str = try formatGrammar(original, alloc);
    // Should NOT contain [comments] section
    try testing.expect(std.mem.indexOf(u8, toml_str, "[comments]") == null);

    // Parse back - with no [comments] section, we get defaults
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len); // defaults
    try testing.expectEqualStrings("//", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed.comments.block_close.?);
}

test "formatGrammar: default config produces explicit section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language_name = null,
        .keyword_categories = &.{},
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = CommentConfig.default,
    };

    const toml_str = try formatGrammar(original, alloc);
    // Should contain [comments] section even though it's the default
    try testing.expect(std.mem.indexOf(u8, toml_str, "[comments]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "line = [\"//\", \"#\"]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "block_open = \"/*\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "block_close = \"*/\"") != null);
}

test "parseGrammar + formatGrammar round-trip without [comments] section" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Parse grammar without [comments] section
    const grammar = try parseGrammar(source, alloc);
    // Should have default comment config
    const default = CommentConfig.default;
    try testing.expectEqual(default.line_prefixes.len, grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);

    // Format it back - should now have explicit [comments] section
    const formatted = try formatGrammar(grammar, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[comments]") != null);

    // Parse the formatted version
    const parsed2 = try parseGrammar(formatted, alloc);
    // Should still have the same config
    try testing.expectEqual(grammar.comments.line_prefixes.len, parsed2.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", parsed2.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", parsed2.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed2.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed2.comments.block_close.?);
}

// Feature: operator-token-matching, Unit: parseSequenceElement routing
// **Validates: Requirements 5.1, 5.2, 5.3, 5.4**
test "parseSequenceElement: operator characters route to symbol_literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ops = "+-*/=<>!&|^%~";
    for (ops) |c| {
        const s = [1]u8{c};
        const res = try parseSequenceElementV(&s, 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .punctuation);
        try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
    }

    // Existing symbol/delimiter characters continue to route identically.
    const sym_delim = "(){}[],;:.@?";
    for (sym_delim) |c| {
        const s = [1]u8{c};
        const res = try parseSequenceElementV(&s, 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .punctuation);
        try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
    }
}

test "parseSequenceElement: non-punctuation routes to non-punctuation matchers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementV("module", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
        try testing.expectEqualStrings("module", res.element.matcher.text.exact);
    }
    {
        const res = try parseSequenceElementV("$name:IDENTIFIER", 0, alloc, null);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementV("Config:IDENTIFIER", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier and res.element.matcher.text == .exact);
        try testing.expectEqualStrings("Config", res.element.matcher.text.exact);
    }
    {
        const res = try parseSequenceElementV("identifier", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier);
    }
}

test "parseSequenceElement: optional suffix preserved on punctuation routing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const res = try parseSequenceElementV("-?", 0, alloc, null);
    try testing.expect(res.element.is_optional);
    try testing.expect(res.element.matcher.kind == .punctuation);
    try testing.expectEqualStrings("-", res.element.matcher.text.exact);
}

// Feature: operator-token-matching, Property 4: Loader routes punctuation characters
// to the punctuation matcher
// **Validates: Requirements 5.1, 5.2, 5.3, 5.4**
test "property: loader routes punctuation characters to the punctuation matcher" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const idx_gen = gen.intRange(u8, 0, punct.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const c = punct[idx];
            const s = [1]u8{c};
            const res = try parseSequenceElementV(&s, 0, alloc, null);
            try testing.expect(res.element.matcher.kind == .punctuation);
            try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
        }
    }.prop, .{ .num_runs = 100 });

    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const res = try parseSequenceElementV(word, 0, alloc, null);
            if (std.mem.eql(u8, word, "identifier")) {
                try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier);
            } else {
                try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Unit: loader parse and format
// **Validates: Requirements 1.1, 2.1, 2.2, 7.1, 7.2, 8.3**
test "parseSequenceElement: number parses to non-capturing number matcher" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementV("number", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(!res.element.is_optional);
        try testing.expect(res.capture == null);
    }
    {
        const res = try parseSequenceElementV("number?", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.is_optional);
        try testing.expect(res.capture == null);
    }
}

test "parseSequenceElement: near-miss number strings fall through to keyword literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const near_misses = [_][]const u8{ "numbers", "number2", "Number" };
    for (near_misses) |nm| {
        const res = try parseSequenceElementV(nm, 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
        try testing.expectEqualStrings(nm, res.element.matcher.text.exact);
    }
}

test "formatGrammar: number emits number / number?" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number", "number?"]
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try formatGrammar(grammar, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "\"number\", \"number?\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "\"number?\"") != null);
}

// Feature: number-token-primitive, Property 1: `number` and `number?` parse to a
// non-capturing number matcher
// **Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2**
test "property: number and number? parse to a non-capturing number matcher" {
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(optional: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const elem_text = if (optional) "number?" else "number";
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"num\"\nsequence = [\"{s}\"]\n", .{elem_text});
            const grammar = try parseGrammar(source, alloc);
            const elem = grammar.patterns[0].sequence[0];
            try testing.expect(elem.matcher.kind == .one and elem.matcher.kind.one == .number);
            try testing.expectEqual(optional, elem.is_optional);
            try testing.expectEqual(@as(usize, 0), grammar.patterns[0].captures.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 2: existing primitives are unaffected by the
// number branch
// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 8.1**
test "property: existing primitives are unaffected by the number branch" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const tuple_gen = comptime gen.tuple2(
        u8,
        []const u8,
        gen.intRange(u8, 0, 4),
        gen.string(.{ .min_len = 2, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const form: []const u8 = switch (vals[0]) {
                0 => "identifier",
                1 => "Config:IDENTIFIER",
                2 => "$name:IDENTIFIER",
                3 => &[1]u8{punct[vals[0]]},
                else => vals[1],
            };
            if (std.mem.eql(u8, form, "number")) return;

            const res = try parseSequenceElementV(form, 0, alloc, null);
            switch (vals[0]) {
                0 => try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier),
                1 => {
                    try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier and res.element.matcher.text == .exact);
                    try testing.expectEqualStrings("Config", res.element.matcher.text.exact);
                },
                2 => {
                    try testing.expect(res.element.matcher.capture != null);
                    try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
                },
                3 => {
                    try testing.expect(res.element.matcher.kind == .punctuation);
                    try testing.expectEqualStrings(&[1]u8{punct[vals[0]]}, res.element.matcher.text.exact);
                },
                else => try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword),
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 6: round-trip through grammar formatting
// **Validates: Requirements 7.1, 7.2, 7.3**
test "property: round-trip through grammar formatting" {
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(optional: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const seq = if (optional)
                "[\"fn\", \"number?\", \"$name:IDENTIFIER\", \"(\", \"number\"]"
            else
                "[\"fn\", \"number\", \"$name:IDENTIFIER\", \"(\"]";
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = {s}\n", .{seq});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            const re = try parseGrammar(formatted, alloc);

            try testing.expectEqual(@as(usize, 1), re.patterns.len);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(a.is_optional, b.is_optional);
                try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

fn matcherTag(m: ComposableMatcher) u8 {
    const kind_tag: u8 = switch (m.kind) {
        .any => 0,
        .one => |k| switch (k) {
            .keyword => 1,
            .operator, .symbol, .delimiter => 2,
            .identifier => 3,
            .number => 4,
            .string => 5,
            else => 6,
        },
        .punctuation => 2,
        .id => 7,
    };
    const text_tag: u8 = switch (m.text) {
        .any => 0,
        .exact => 1,
    };
    return kind_tag * 4 + text_tag;
}

// Feature: number-token-primitive, Property 7: grammars without number are byte-for-byte
// stable (the new branch is never taken)
// **Validates: Requirements 8.1, 8.2**
test "property: grammars without number are stable through formatting" {
    const word_gen = gen.string(.{ .min_len = 2, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "number") or std.mem.eql(u8, word, "identifier")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\", \"$name:IDENTIFIER\", \"(\"]\n", .{word});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            // The number branch must never contribute: no bare "number" primitive in output.
            try testing.expect(std.mem.indexOf(u8, formatted, "\"number\"") == null);
            try testing.expect(std.mem.indexOf(u8, formatted, "\"number?\"") == null);
            // Re-parse is stable.
            const re = try parseGrammar(formatted, alloc);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: plain-toml-capture-tables, Unit: bare captures + removed sublanguage
test "parseSequenceElement: bare captures only; '(' rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const res = try parseSequenceElementV("$name:IDENTIFIER", 0, alloc, null);
    try testing.expect(res.element.matcher.capture != null);
    try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
    try testing.expect(res.element.matcher.capture.?.separator == null);
    try testing.expect(res.element.matcher.capture.?.suffix_set == null);

    try testing.expectError(error.ParenthesizedCaptureParam, parseSequenceElementV("$name:IDENTIFIER(sep=\".\")", 0, alloc, null));
    try testing.expectError(error.ParenthesizedCaptureParam, parseSequenceElementV("$name:IDENTIFIER(suffix=\"!?\")", 0, alloc, null));
}

test "parseGrammar: Phase B capture table attaches separator/suffix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "b"
        \\separator = "."
        \\suffix = "!?"
    ;
    const grammar = try parseGrammar(source, alloc);
    const caps = grammar.patterns[0].captures;
    try testing.expectEqual(@as(usize, 2), caps.len);
    try testing.expect(caps[1].separator != null);
    try testing.expectEqualStrings(".", caps[1].separator.?);
    try testing.expectEqualStrings("!?", caps[1].suffix_set.?);
    try testing.expect(caps[0].separator == null);
}

test "parseGrammar: Phase B validation" {
    // Unknown field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "zz"
        \\separator = "."
    , error.UnknownCaptureField);

    // Duplicate table for same field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "a"
        \\separator = "."
        \\
        \\[[patterns.capture]]
        \\field = "a"
        \\suffix = "!"
    , error.DuplicateCaptureField);

    // Neither separator nor suffix.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "a"
    , error.InvalidCaptureTable);
}

test "parseGrammar: Phase C count tables parse in order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.count]]
        \\field = "params"
        \\open = "["
        \\close = "]"
        \\separator = ";"
    ;
    const grammar = try parseGrammar(source, alloc);
    const specs = grammar.patterns[0].count_specs;
    try testing.expectEqual(@as(usize, 2), specs.len);
    try testing.expectEqualStrings("args", specs[0].field);
    try testing.expectEqualStrings("(", specs[0].open);
    try testing.expectEqualStrings(")", specs[0].close);
    try testing.expectEqualStrings(",", specs[0].separator);
    try testing.expectEqualStrings("params", specs[1].field);
}

test "parseGrammar: Phase C validation" {
    // Field collides with a capture.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "a"
        \\open = "("
        \\close = ")"
        \\separator = ","
    , error.DuplicateCountField);

    // Duplicate count fields.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "["
        \\close = "]"
        \\separator = ";"
    , error.DuplicateCountField);

    // Missing required field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\open = "("
        \\close = ")"
        \\separator = ","
    , error.InvalidCountTable);

    // Empty separator.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ""
    , error.InvalidCountTable);
}

test "formatGrammar: emits bare captures plus capture/count tables" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "b"
        \\separator = "."
        \\suffix = "!?"
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try formatGrammar(grammar, alloc);

    // Bare captures only in sequence; no parameterized form anywhere.
    try testing.expect(std.mem.indexOf(u8, formatted, "$a:IDENTIFIER\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "$b:IDENTIFIER\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "IDENTIFIER(") == null);

    // Tables emitted.
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.capture]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "field = \"b\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "separator = \".\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "suffix = \"!?\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.count]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "field = \"n\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "open = \"(\"") != null);
}

test "property: capture/count tables survive the round-trip" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric }),
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            const sep = vals[0];
            const suffix = vals[1];
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$a:IDENTIFIER\"]\n\n[[patterns.capture]]\nfield = \"a\"\nseparator = \"{s}\"\nsuffix = \"{s}\"\n\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \"{s}\"\n", .{ sep, suffix, sep });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            const re = try parseGrammar(formatted, alloc);

            const a = grammar.patterns[0].captures[0];
            const b = re.patterns[0].captures[0];
            try testing.expectEqualStrings(a.field_name, b.field_name);
            try testing.expectEqualStrings(sep, b.separator.?);
            try testing.expectEqualStrings(suffix, b.suffix_set.?);
            try testing.expectEqual(grammar.patterns[0].count_specs.len, re.patterns[0].count_specs.len);
            try testing.expectEqualStrings(grammar.patterns[0].count_specs[0].field, re.patterns[0].count_specs[0].field);
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: per-pattern-priors, Unit: prior parsing and validation
// **Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2, 2.3, 2.4**
test "parseGrammar: prior parsing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
            \\prior = 0.5
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 0.5), grammar.patterns[0].prior, 0.001);
    }
    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
            \\prior = 2
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 2.0), grammar.patterns[0].prior, 0.001);
    }
    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 1.0), grammar.patterns[0].prior, 0.001);
    }
}

test "parseGrammar: invalid prior values rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bad = [_][]const u8{ "0.0", "-0.1", "2.5", "\"x\"" };
    for (bad) |val| {
        const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {s}\n", .{val});
        const result = parseGrammar(source, alloc);
        try testing.expectError(error.InvalidPriorValue, result);
    }
}

// Feature: per-pattern-priors, Property 4: Prior validation accepts in-range and rejects out-of-range
// **Validates: Requirements 2.1, 2.2, 2.3, 2.4**
test "property: prior validation accepts in-range and rejects out-of-range" {
    const tuple_gen = comptime gen.tuple2(
        i32,
        u8,
        gen.intRange(i32, -50, 50),
        gen.intRange(u8, 0, 2),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { i32, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const value: f32 = 1.0 + @as(f32, @floatFromInt(vals[0])) / 50.0;
            const text: []const u8 = switch (vals[1]) {
                0 => try std.fmt.allocPrint(alloc, "{d}", .{value}),
                1 => try std.fmt.allocPrint(alloc, "0", .{}),
                else => "\"x\"",
            };
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {s}\n", .{text});
            const result = parseGrammar(source, alloc);
            const valid = vals[1] == 0 and value > 0.0 and value <= 2.0;
            if (valid) {
                const grammar = try result;
                try testing.expectApproxEqRel(value, grammar.patterns[0].prior, 0.001);
            } else {
                try testing.expectError(error.InvalidPriorValue, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Property 6: Round-trip preserves prior
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: round-trip preserves prior" {
    const prior_val_gen = gen.intRange(u16, 1, 200);

    try minish.check(testing.allocator, prior_val_gen, struct {
        fn prop(pct: u16) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const prior: f32 = @as(f32, @floatFromInt(pct)) / 100.0;
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {d}\n", .{prior});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            const re = try parseGrammar(formatted, alloc);
            try testing.expectApproxEqRel(prior, re.patterns[0].prior, 0.001);

            // Default prior omits the key; re-parse restores 1.0.
            const source_default = "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n";
            const def = try parseGrammar(source_default, alloc);
            const formatted_def = try formatGrammar(def, alloc);
            try testing.expect(std.mem.indexOf(u8, formatted_def, "prior =") == null);
            const re_def = try parseGrammar(formatted_def, alloc);
            try testing.expectApproxEqRel(@as(f32, 1.0), re_def.patterns[0].prior, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: prior emitted before constraints and only when non-default" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\prior = 0.4
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun"]
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try formatGrammar(grammar, alloc);
    const prior_pos = std.mem.indexOf(u8, formatted, "prior = 0.4").?;
    const constraints_pos = std.mem.indexOf(u8, formatted, "[[patterns.constraints]]").?;
    try testing.expect(prior_pos < constraints_pos);
}

// Feature: composable-matcher-model, Unit: new surface forms
// **Validates: Requirements 3.1, 3.2, 3.4, 4.1, 4.4, 9.1, 9.2**
test "parseSequenceElement: typed captures and kind wildcards" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementV("$n:NUMBER", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("n", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementV("$s:STRING", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("s", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementV("string", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.text == .any);
        try testing.expect(res.element.matcher.capture == null);
    }
    {
        const res = try parseSequenceElementV("limit:NUMBER", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.matcher.text == .exact);
        try testing.expectEqualStrings("limit", res.element.matcher.text.exact);
        try testing.expect(res.element.matcher.capture == null);
    }
    {
        const res = try parseSequenceElementV("tag:STRING", 0, alloc, null);
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.text == .exact);
        try testing.expectEqualStrings("tag", res.element.matcher.text.exact);
    }
    {
        const bad = [_][]const u8{ "$f:BOGUS", "Name:BOGUS" };
        for (bad) |elem| {
            try testing.expectError(error.InvalidKindName, parseSequenceElementV(elem, 0, alloc, null));
        }
    }
}

// Feature: composable-matcher-model, Property 8: Unknown-kind rejection
// **Validates: Requirements 3.4, 9.2**
test "property: unknown kind names are rejected" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$f:{s}\"]\n", .{word});
            const result = parseGrammar(source, alloc);
            if (std.mem.eql(u8, word, "IDENTIFIER") or std.mem.eql(u8, word, "NUMBER") or std.mem.eql(u8, word, "STRING")) {
                const grammar = try result;
                try testing.expect(grammar.patterns[0].captures.len > 0);
            } else {
                try testing.expectError(error.InvalidKindName, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: composable-matcher-model, Property 6: new-form round-trip
// **Validates: Requirements 7.1, 7.4**
test "property: new surface forms round-trip" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$a:NUMBER\", \"$b:STRING\", \"string\", \"{s}:NUMBER\"]\n", .{word});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            const re = try parseGrammar(formatted, alloc);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(matcherTag(a.matcher), matcherTag(b.matcher));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- configurable-token-kinds loader tests ---

test "char-set compiler: literals, ranges, mixed" {
    {
        const cc = try compileCharSet("abc");
        try testing.expect(cc.contains('a'));
        try testing.expect(cc.contains('b'));
        try testing.expect(cc.contains('c'));
        try testing.expect(!cc.contains('d'));
    }
    {
        const cc = try compileCharSet("a-z");
        try testing.expect(cc.contains('a'));
        try testing.expect(cc.contains('m'));
        try testing.expect(cc.contains('z'));
        try testing.expect(!cc.contains('A'));
        try testing.expect(!cc.contains('{'));
    }
    {
        const cc = try compileCharSet("a-zA-Z0-9_");
        try testing.expect(cc.contains('q'));
        try testing.expect(cc.contains('Q'));
        try testing.expect(cc.contains('7'));
        try testing.expect(cc.contains('_'));
        try testing.expect(!cc.contains('-'));
        try testing.expect(!cc.contains(' '));
    }
    {
        const cc = try compileCharSet("-a");
        try testing.expect(cc.contains('-'));
        try testing.expect(cc.contains('a'));
    }
}

test "char-set compiler: inverted range rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet("z-a"));
    try testing.expectError(error.InvalidCharSet, compileCharSet("9-0"));
}

// --- charset-escape-and-nonascii-ranges: bug condition exploration (Property 1) ---
// These encode the FIXED behavior and MUST FAIL on unfixed code.

test "char-set exploration E1: escaped dash before a non-ASCII literal does not swallow punctuation" {
    const cc = try compileCharSet("a-zA-Z0-9_\\-" ++ "\xD0\x80");
    try testing.expect(!cc.contains('}'));
}

test "char-set exploration E2: escaped dash is a lone '-' and '\\' is not a member" {
    const cc = try compileCharSet("a-z\\-");
    try testing.expect(cc.contains('-'));
    try testing.expect(!cc.contains('\\'));
}

test "char-set exploration E3: non-ASCII range is rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet("Ѐ-ӿ"));
}

test "char-set exploration E4: mixed ASCII/non-ASCII range endpoint is rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet("a-é"));
}

test "char-set exploration E5: malformed escapes are rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet("a\\x"));
    try testing.expectError(error.InvalidCharSet, compileCharSet("abc\\"));
}

// --- charset-escape-and-nonascii-ranges: preservation (Property 2) ---
// These pin the behavior of escape-free ASCII specs (and non-ASCII single
// literals) on the pre-fix code and MUST PASS before and after the fix.

test "char-set preservation U1: common ASCII specs compile to expected bitsets" {
    const cc = try compileCharSet("a-zA-Z0-9_");
    var count: usize = 0;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        const expected = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        try testing.expectEqual(expected, b);
        if (b) count += 1;
    }
    try testing.expectEqual(@as(usize, 63), count);

    const au = try compileCharSet("A-Z_");
    for (au.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual((c >= 'A' and c <= 'Z') or c == '_', b);
    }
    const dg = try compileCharSet("0-9");
    for (dg.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= '0' and c <= '9', b);
    }
    const pr = try compileCharSet("!-~");
    for (pr.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= 0x21 and c <= 0x7E, b);
    }
}

test "char-set preservation U2: inverted ranges and empty spec" {
    try testing.expectError(error.InvalidCharSet, compileCharSet("z-a"));
    try testing.expectError(error.InvalidCharSet, compileCharSet("9-0"));
    // An empty `start` is rejected by the caller (parseTokensSection), not by compileCharSet.
    try expectGrammarError(
        "[tokens]\nid = { char_class_run = { start = \"\" } }\n[[patterns]]\ntype = \"x\"\nsequence = [\"id\"]\n",
        error.InvalidCharSet,
    );
}

test "char-set preservation U7: leading and trailing '-' are literal" {
    for ([_][]const u8{ "-a", "a-" }) |spec| {
        const cc = try compileCharSet(spec);
        try testing.expect(cc.contains('-'));
        try testing.expect(cc.contains('a'));
        var count: usize = 0;
        for (cc.bits) |b| {
            if (b) count += 1;
        }
        try testing.expectEqual(@as(usize, 2), count);
    }
}

test "char-set preservation U8: non-ASCII single literals are byte-level members" {
    const cc = try compileCharSet("a-zé");
    try testing.expect(cc.contains(0xC3));
    try testing.expect(cc.contains(0xA9));
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual((c >= 'a' and c <= 'z') or c == 0xC3 or c == 0xA9, b);
    }
}

/// Preservation items for the model-based properties below: `text` is the
/// escape-free spec fragment, `bytes` its single-byte literal members, and
/// `lo..hi` its ASCII range members (`lo > hi` means none).
const PreserveItem = struct { text: []const u8, bytes: []const u8 = "", lo: u8 = 1, hi: u8 = 0 };

fn expectPreserveModel(items: []const PreserveItem) !void {
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    for (items) |it| {
        @memcpy(buf[n .. n + it.text.len], it.text);
        n += it.text.len;
    }
    const cc = try compileCharSet(buf[0..n]);
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        var expected = false;
        for (items) |it| {
            if ((c >= it.lo and c <= it.hi) or std.mem.indexOfScalar(u8, it.bytes, c) != null) expected = true;
        }
        try testing.expectEqual(expected, b);
    }
}

test "property: P-preserve-ASCII escape-free ASCII specs match the item model" {
    // Single-literal and range items; ranges are always followed by a non-'-' item
    // boundary so no accidental '-' adjacency arises. A literal '-' is covered by U7.
    const table = [_]PreserveItem{
        .{ .text = "a", .bytes = "a" },
        .{ .text = "Z", .bytes = "Z" },
        .{ .text = "_", .bytes = "_" },
        .{ .text = "?", .bytes = "?" },
        .{ .text = "}", .bytes = "}" },
        .{ .text = " ", .bytes = " " },
        .{ .text = "a-z", .lo = 'a', .hi = 'z' },
        .{ .text = "A-Z", .lo = 'A', .hi = 'Z' },
        .{ .text = "0-9", .lo = '0', .hi = '9' },
        .{ .text = "!-~", .lo = 0x21, .hi = 0x7E },
        .{ .text = "0-?", .lo = '0', .hi = '?' },
    };
    const idx_gen = comptime gen.list(u8, gen.intRange(u8, 0, table.len - 1), 0, 12);
    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idxs: []const u8) !void {
            var items: [12]PreserveItem = undefined;
            for (idxs, 0..) |ix, k| items[k] = table[ix];
            try expectPreserveModel(items[0..idxs.len]);
        }
    }.prop, .{});
}

test "property: P-preserve-nonascii-literals non-ASCII literals match the item model" {
    const table = [_]PreserveItem{
        .{ .text = "a", .bytes = "a" },
        .{ .text = "0", .bytes = "0" },
        .{ .text = "_", .bytes = "_" },
        .{ .text = "a-z", .lo = 'a', .hi = 'z' },
        .{ .text = "0-9", .lo = '0', .hi = '9' },
        .{ .text = "A-F", .lo = 'A', .hi = 'F' },
        .{ .text = "\xC3", .bytes = "\xC3" },
        .{ .text = "\xA9", .bytes = "\xA9" },
        .{ .text = "\xD0\x80", .bytes = "\xD0\x80" },
        .{ .text = "\xE4\xB8\xAD", .bytes = "\xE4\xB8\xAD" },
    };
    const idx_gen = comptime gen.list(u8, gen.intRange(u8, 0, table.len - 1), 0, 8);
    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idxs: []const u8) !void {
            var items: [8]PreserveItem = undefined;
            for (idxs, 0..) |ix, k| items[k] = table[ix];
            try expectPreserveModel(items[0..idxs.len]);
        }
    }.prop, .{});
}

// --- charset-escape-and-nonascii-ranges: unit tests U3-U13 ---

/// Asserts the compiled set holds exactly `members` and no other byte.
fn expectExactSet(spec: []const u8, members: []const u8) !void {
    const cc = try compileCharSet(spec);
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(std.mem.indexOfScalar(u8, members, c) != null, b);
    }
}

/// Asserts the compiled set is exactly the inclusive byte range `lo..hi`.
fn expectExactRange(spec: []const u8, lo: u8, hi: u8) !void {
    const cc = try compileCharSet(spec);
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= lo and c <= hi, b);
    }
}

test "char-set U3: escaped '-' is a lone literal" {
    try expectExactSet("\\-", "-");
    try expectExactSet("a\\-z", "a-z");
    const cc = try compileCharSet("a\\-z");
    try testing.expect(!cc.contains('b'));
    try testing.expect(!cc.contains('y'));
}

test "char-set U4: escaped backslash and escaped range endpoints" {
    try expectExactSet("\\\\", "\\");
    try expectExactRange("\\\\-a", 0x5C, 0x61);
    try expectExactRange("\\--z", '-', 'z');
}

test "char-set U5: malformed escapes are rejected" {
    for ([_][]const u8{ "\\", "abc\\", "\\x", "\\a-z", "a-\\x", "a-\\" }) |spec| {
        try testing.expectError(error.InvalidCharSet, compileCharSet(spec));
    }
}

test "char-set U6: non-ASCII range endpoints are rejected" {
    for ([_][]const u8{ "Ѐ-ӿ", "a-é", "é-z", "é-a" }) |spec| {
        try testing.expectError(error.InvalidCharSet, compileCharSet(spec));
    }
}

test "char-set U7 additions: escaped and doubled '-'" {
    try expectExactSet("\\-a", "-a");
    try expectExactSet("a\\-", "a-");
    try expectExactRange("--a", '-', 'a');
}

test "char-set U8 addition: non-ASCII literal followed by trailing '-'" {
    try expectExactSet("é-", "\xC3\xA9-");
}

test "char-set U9: '-?' is an ordinary range" {
    try expectExactRange("!-?", 0x21, 0x3F);
    const cc = try compileCharSet("0-?");
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= '0' and c <= '?', b);
    }
    for ("0123456789:;<=>?") |c| try testing.expect(cc.contains(c));
}

test "char-set U10: 'x-?' is inverted; 'x\\-?' spells three literals" {
    try testing.expectError(error.InvalidCharSet, compileCharSet("x-?"));
    try testing.expectError(error.InvalidCharSet, compileCharSet("a-?"));
    try expectExactSet("x\\-?", "x-?");
}

const charset_grammar_prefix = "[[patterns]]\ntype = \"t\"\nsequence = [\"ident\"]\n\n[tokens]\n";

test "char-set U11: loader accepts an escaped '-' and rejects a malformed escape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ok = try parseGrammar(
        charset_grammar_prefix ++
            "ident = { char_class_run = { start = \"a-zA-Z_\", continue = \"a-zA-Z0-9_\\\\-\" } }\n",
        arena.allocator(),
    );
    const run = ok.tokens.?.kinds[0].recognizer.char_class_run;
    try testing.expect(run.cont.contains('-'));
    try testing.expect(!run.cont.contains('\\'));
    try testing.expect(!run.cont.contains('}'));

    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { char_class_run = { start = \"\\\\x\" } }\n",
        error.InvalidCharSet,
    );
}

test "char-set U13: start and continue both reject a malformed escape" {
    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { char_class_run = { start = \"\\\\x\" } }\n",
        error.InvalidCharSet,
    );
    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { char_class_run = { start = \"a-z\", continue = \"\\\\x\" } }\n",
        error.InvalidCharSet,
    );
}

// --- charset-escape-and-nonascii-ranges: properties against an independent item model ---

const ModelItem = struct { lo: u8, hi: u8, is_range: bool };
const max_model_items = 8;

/// Decodes random bytes (3 per item) into well-formed items: literal bytes
/// 0x01..0x7F, or ASCII ranges with lo <= hi.
fn decodeModelItems(bytes: []const u8, out: *[max_model_items]ModelItem) usize {
    var n: usize = 0;
    var k: usize = 0;
    while (k + 2 < bytes.len and n < max_model_items) : (k += 3) {
        const lo: u8 = bytes[k + 1] % 0x7F + 1; // 0x01..0x7F
        if (bytes[k] % 2 == 0) {
            out[n] = .{ .lo = lo, .hi = lo, .is_range = false };
        } else {
            const span: u16 = 0x7F - @as(u16, lo) + 1;
            const hi: u8 = @intCast(@as(u16, lo) + bytes[k + 2] % span);
            out[n] = .{ .lo = lo, .hi = hi, .is_range = true };
        }
        n += 1;
    }
    return n;
}

fn appendEscaped(buf: []u8, n: *usize, c: u8) void {
    if (c == '-' or c == '\\') {
        buf[n.*] = '\\';
        n.* += 1;
    }
    buf[n.*] = c;
    n.* += 1;
}

/// Renders items to a spec: a literal '-' or '\\' is escaped, as are range endpoints.
fn renderModelItems(items: []const ModelItem, buf: []u8) []const u8 {
    var n: usize = 0;
    for (items) |it| {
        appendEscaped(buf, &n, it.lo);
        if (it.is_range) {
            buf[n] = '-';
            n += 1;
            appendEscaped(buf, &n, it.hi);
        }
    }
    return buf[0..n];
}

fn inModel(items: []const ModelItem, c: u8) bool {
    for (items) |it| {
        if (c >= it.lo and c <= it.hi) return true;
    }
    return false;
}

const model_gen = gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3);

test "property: P-truth compileCharSet equals the bitset computed from the items" {
    try minish.check(testing.allocator, comptime model_gen, struct {
        fn prop(bytes: []const u8) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(bytes, &items);
            var buf: [max_model_items * 6]u8 = undefined;
            const spec = renderModelItems(items[0..n], &buf);
            const cc = try compileCharSet(spec);
            for (cc.bits, 0..) |b, i| {
                try testing.expectEqual(inModel(items[0..n], @intCast(i)), b);
            }
        }
    }.prop, .{});
}

test "property: P-no-leak no byte outside the declared items is in the set" {
    try minish.check(testing.allocator, comptime model_gen, struct {
        fn prop(bytes: []const u8) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(bytes, &items);
            var buf: [max_model_items * 6]u8 = undefined;
            const spec = renderModelItems(items[0..n], &buf);
            const cc = try compileCharSet(spec);
            for (cc.bits, 0..) |b, i| {
                if (b) try testing.expect(inModel(items[0..n], @intCast(i)));
            }
        }
    }.prop, .{});
}

test "property: P-nonascii-reject a range with a raw non-ASCII endpoint is rejected" {
    const tails = [_][]const u8{ "é-z", "a-é", "Ѐ-ӿ", "\xFF-\xFF", "a-\x80", "\x80-a" };
    const g = comptime gen.tuple2(
        []const u8,
        u8,
        gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3),
        gen.intRange(u8, 0, tails.len - 1),
    );
    try minish.check(testing.allocator, g, struct {
        fn prop(arg: struct { []const u8, u8 }) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(arg[0], &items);
            var buf: [max_model_items * 6 + 8]u8 = undefined;
            const head = renderModelItems(items[0..n], &buf);
            const tail = tails[arg[1]];
            @memcpy(buf[head.len .. head.len + tail.len], tail);
            try testing.expectError(error.InvalidCharSet, compileCharSet(buf[0 .. head.len + tail.len]));
        }
    }.prop, .{});
}

test "property: P-escape-reject a trailing '\\' or '\\' before another byte is rejected" {
    const g = comptime gen.tuple2(
        []const u8,
        u8,
        gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3),
        gen.intRange(u8, 0, 255),
    );
    try minish.check(testing.allocator, g, struct {
        fn prop(arg: struct { []const u8, u8 }) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(arg[0], &items);
            var buf: [max_model_items * 6 + 2]u8 = undefined;
            const head = renderModelItems(items[0..n], &buf);
            // arg[1] % 129 == 128 selects the trailing-lone-'\\' case; anything else
            // picks a byte that is neither '-' nor '\\'.
            const sel = arg[1] % 129;
            var len = head.len;
            buf[len] = '\\';
            len += 1;
            if (sel != 128) {
                var c: u8 = sel;
                if (c == '-' or c == '\\') c = 'x';
                buf[len] = c;
                len += 1;
            }
            try testing.expectError(error.InvalidCharSet, compileCharSet(buf[0..len]));
        }
    }.prop, .{});
}

fn expectGrammarError(source: []const u8, expected: anyerror) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}

test "parseGrammar: [tokens] custom kinds parse into vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident", "$v:ident", "->", "quoted"]
        \\
        \\[tokens]
        \\ident = { char_class_run = { start = "a-zA-Z_", continue = "a-zA-Z0-9_" } }
        \\number = { char_class_run = { start = "0-9" } }
        \\quoted = { delimited_span = { open = "'", close = "'" } }
        \\arrow = { literal_set = ["->", "=>"] }
    ;
    const grammar = try parseGrammar(source, alloc);
    const vocab = grammar.tokens.?;
    try testing.expectEqual(@as(usize, 4), vocab.kinds.len);

    // Declaration order preserved as priority.
    try testing.expectEqualStrings("ident", vocab.kinds[0].name);
    try testing.expectEqualStrings("number", vocab.kinds[1].name);
    try testing.expectEqualStrings("quoted", vocab.kinds[2].name);
    try testing.expectEqualStrings("arrow", vocab.kinds[3].name);

    try testing.expect(vocab.kinds[0].recognizer == .char_class_run);
    try testing.expect(vocab.kinds[0].recognizer.char_class_run.start.contains('A'));
    try testing.expect(vocab.kinds[0].recognizer.char_class_run.start.contains('_'));
    try testing.expect(vocab.kinds[0].recognizer.char_class_run.cont.contains('9'));
    try testing.expect(vocab.kinds[1].recognizer == .char_class_run);
    try testing.expect(vocab.kinds[1].recognizer.char_class_run.start.contains('5'));
    try testing.expect(!vocab.kinds[1].recognizer.char_class_run.cont.contains('.'));
    try testing.expect(vocab.kinds[2].recognizer == .delimited_span);
    try testing.expectEqualStrings("'", vocab.kinds[2].recognizer.delimited_span.open);
    try testing.expect(vocab.kinds[3].recognizer == .literal_set);
    try testing.expectEqual(@as(usize, 2), vocab.kinds[3].recognizer.literal_set.len);

    // Sequence matchers: bare custom kind references resolve to .id.
    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 4), seq.len);
    try testing.expect(seq[0].matcher.kind == .id and seq[0].matcher.kind.id == 0);
    try testing.expect(seq[1].matcher.kind == .id and seq[1].matcher.kind.id == 0);
    try testing.expect(seq[1].matcher.capture != null);
    try testing.expect(seq[3].matcher.kind == .id and seq[3].matcher.kind.id == 2);
}

test "parseGrammar: [tokens] validation errors" {
    // Duplicate kind names cannot be expressed in TOML (the parser rejects duplicate
    // keys as InvalidToml before the loader sees them); the DuplicateKindName guard
    // remains as defense-in-depth for non-TOML frontends.

    // Empty kind name.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\"" = { char_class_run = { start = "a-z" } }
    , error.EmptyKindName);

    // Zero recognizers on a kind.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { }
    , error.InvalidRecognizer);

    // Multiple recognizers on a kind.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { char_class_run = { start = "a-z" }, literal_set = ["x"] }
    , error.InvalidRecognizer);

    // Empty char-class start set.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { char_class_run = { start = "" } }
    , error.InvalidCharSet);

    // Inverted char-class range.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { char_class_run = { start = "z-a" } }
    , error.InvalidCharSet);

    // Empty span open/close.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { delimited_span = { open = "", close = "'" } }
    , error.InvalidRecognizer);

    // Empty literal set / member.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { literal_set = [] }
    , error.EmptyLiteralSet);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { literal_set = [""] }
    , error.EmptyLiteralSet);
}

test "parseGrammar: [tokens] absent yields no vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar("[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n", arena.allocator());
    try testing.expect(grammar.tokens == null);
}

test "formatGrammar: [tokens] round-trips to an equivalent vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident", "number", "$s:quoted", "arrow"]
        \\
        \\[tokens]
        \\ident = { char_class_run = { start = "a-zA-Z_", continue = "a-zA-Z0-9_" } }
        \\number = { char_class_run = { start = "0-9", continue = "0-9." } }
        \\quoted = { delimited_span = { open = "'", close = "'", escape = "\\" } }
        \\arrow = { literal_set = ["->", "=>"] }
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try formatGrammar(grammar, alloc);
    const re = try parseGrammar(formatted, alloc);

    const v1 = grammar.tokens.?;
    const v2 = re.tokens.?;
    try testing.expectEqual(v1.kinds.len, v2.kinds.len);
    for (v1.kinds, v2.kinds) |a, b| {
        try testing.expectEqualStrings(a.name, b.name);
        try testing.expect(std.meta.activeTag(a.recognizer) == std.meta.activeTag(b.recognizer));
        switch (a.recognizer) {
            .char_class_run => |ra| {
                const rb = b.recognizer.char_class_run;
                var ch: usize = 0;
                while (ch < 256) : (ch += 1) {
                    try testing.expectEqual(ra.start.bits[ch], rb.start.bits[ch]);
                    try testing.expectEqual(ra.cont.bits[ch], rb.cont.bits[ch]);
                }
            },
            .delimited_span => |da| {
                const db = b.recognizer.delimited_span;
                try testing.expectEqualStrings(da.open, db.open);
                try testing.expectEqualStrings(da.close, db.close);
                try testing.expectEqual(da.escape, db.escape);
            },
            .literal_set => |la| {
                const lb = b.recognizer.literal_set;
                try testing.expectEqual(la.len, lb.len);
                for (la, lb) |x, y| try testing.expectEqualStrings(x, y);
            },
        }
    }

    // Matchers survive with identical kind ids.
    try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
    for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
        try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
        if (a.matcher.kind == .id) {
            try testing.expect(b.matcher.kind == .id and b.matcher.kind.id == a.matcher.kind.id);
        }
    }
}

test "formatGrammar: default-profile grammar emits no [tokens]" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar = try parseGrammar("[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n", alloc);
    const formatted = try formatGrammar(grammar, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[tokens]") == null);
}

// Feature: configurable-token-kinds, Property 6: Custom-kind matching and capture
test "property: custom kind bare reference resolves to kind id" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "identifier") or std.mem.eql(u8, word, "number") or std.mem.eql(u8, word, "string")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\"]\n\n[tokens]\n{s} = {{ char_class_run = {{ start = \"a-z\" }} }}\n", .{ word, word });
            const grammar = try parseGrammar(source, alloc);
            const elem = grammar.patterns[0].sequence[0];
            try testing.expect(elem.matcher.kind == .id);
            try testing.expectEqual(@as(usize, 0), elem.matcher.kind.id);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 7: Unknown-kind reference rejected
test "property: unknown custom kind reference rejected" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "IDENTIFIER") or std.mem.eql(u8, word, "NUMBER") or std.mem.eql(u8, word, "STRING")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$f:{s}\"]\n\n[tokens]\nother = {{ char_class_run = {{ start = \"a-z\" }} }}\n", .{word});
            const result = parseGrammar(source, alloc);
            if (!std.mem.eql(u8, word, "other")) {
                try testing.expectError(error.InvalidKindName, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 9: [tokens] validation rejects malformed declarations
test "property: [tokens] validation rejects malformed declarations" {
    const bad_sources = [_][]const u8{
        "[tokens]\na = { char_class_run = { start = \"\" } }\n",
        "[tokens]\na = { char_class_run = { start = \"z-a\" } }\n",
        "[tokens]\na = { char_class_run = { start = \"a-z\" }, literal_set = [\"x\"] }\n",
        "[tokens]\na = { delimited_span = { open = \"\", close = \"'\" } }\n",
        "[tokens]\na = { literal_set = [] }\n",
        "[tokens]\na = { literal_set = [\"\"] }\n",
        "[tokens]\n\"\" = { char_class_run = { start = \"a-z\" } }\n",
    };
    const idx_gen = gen.intRange(u8, 0, bad_sources.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n{s}", .{bad_sources[idx]});
            const result = parseGrammar(source, alloc);
            if (result) |_| {
                try testing.expect(false); // malformed declaration must fail
            } else |e| {
                switch (e) {
                    error.InvalidCharSet, error.InvalidRecognizer, error.EmptyLiteralSet, error.EmptyKindName => {},
                    else => return e,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 10: [tokens] round-trip
test "property: [tokens] round-trip preserves vocabulary" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            const name = vals[0];
            const lit = vals[1];
            if (std.mem.eql(u8, name, "identifier")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\", \"$f:{s}\"]\n\n[tokens]\n{s} = {{ literal_set = [\"{s}\"] }}\n", .{ name, name, name, lit });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            const re = try parseGrammar(formatted, alloc);

            try testing.expectEqual(grammar.tokens.?.kinds.len, re.tokens.?.kinds.len);
            try testing.expectEqualStrings(grammar.tokens.?.kinds[0].name, re.tokens.?.kinds[0].name);
            try testing.expectEqualStrings(lit, re.tokens.?.kinds[0].recognizer.literal_set[0]);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Unit: loader data model + validation
// **Validates: Requirements 1.1-1.6, 6.1-6.9**

test "parseGrammar: balanced extent table parses and leaves sequence untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try parseGrammar(source, alloc);
    const ext = grammar.patterns[0].extent.?;
    try testing.expectEqualStrings("body", ext.field);
    try testing.expect(ext.mode == .balanced);
    try testing.expectEqualStrings("{", ext.mode.balanced.open);
    try testing.expectEqualStrings("}", ext.mode.balanced.close);
    try testing.expectEqual(@as(usize, 2), grammar.patterns[0].sequence.len);
}

test "parseGrammar: terminator extent with and without at_column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const with_col =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const g1 = try parseGrammar(with_col, alloc);
    const t1 = g1.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings(".", t1.terminator);
    try testing.expectEqual(@as(?u16, 0), t1.at_column);

    const no_col =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
    ;
    const g2 = try parseGrammar(no_col, alloc);
    const t2 = g2.patterns[0].extent.?.mode.terminator;
    try testing.expectEqual(@as(?u16, null), t2.at_column);
}

test "formatGrammar: emits both extent modes; round-trips" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
        \\
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try formatGrammar(grammar, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.extent]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "open = \"{\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "terminator = \".\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "at_column = 0") != null);

    const re = try parseGrammar(formatted, alloc);
    const e1 = re.patterns[0].extent.?;
    try testing.expectEqualStrings("body", e1.field);
    try testing.expect(e1.mode == .balanced);
    const e2 = re.patterns[1].extent.?;
    try testing.expectEqualStrings("region", e2.field);
    try testing.expect(e2.mode == .terminator);
    try testing.expectEqual(@as(?u16, 0), e2.mode.terminator.at_column);
}

test "parseGrammar: extent validation errors" {
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
        \\close = "}"
        \\terminator = "."
    , error.ExtentModeConflict);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
    , error.ExtentNoMode);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
    , error.ExtentIncompleteBalanced);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = ""
        \\open = "{"
        \\close = "}"
    , error.InvalidExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\terminator = ""
    , error.InvalidExtentDelimiter);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
        \\close = "}"
        \\at_column = 0
    , error.ExtentAtColumnWithoutTerminator);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\terminator = "."
        \\at_column = 70000
    , error.InvalidExtentAtColumn);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "n"
        \\open = "{"
        \\close = "}"
    , error.DuplicateExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.extent]]
        \\field = "args"
        \\open = "{"
        \\close = "}"
    , error.DuplicateExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "a"
        \\open = "{"
        \\close = "}"
        \\
        \\[[patterns.extent]]
        \\field = "b"
        \\terminator = "."
    , error.TooManyExtentTables);
}

// Feature: region-extent, Property 12: Malformed extent tables are rejected at
// load time
test "property: malformed extent tables are rejected at load time" {
    const bad_tables = [_][]const u8{
        "open = \"{\"\nclose = \"}\"\nterminator = \".\"",
        "field = \"x\"",
        "field = \"x\"\nopen = \"{\"",
        "field = \"\"\nopen = \"{\"\nclose = \"}\"",
        "field = \"x\"\nterminator = \"\"",
        "field = \"x\"\nopen = \"{\"\nclose = \"}\"\nat_column = 0",
        "field = \"x\"\nterminator = \".\"\nat_column = 70000",
        "field = \"x\"\nterminator = \".\"\nat_column = -1",
    };
    const idx_gen = gen.intRange(u8, 0, bad_tables.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n\n[[patterns.extent]]\n{s}\n", .{bad_tables[idx]});
            const result = parseGrammar(source, alloc);
            if (result) |g| {
                try testing.expect(g.patterns[0].extent == null);
            } else |e| {
                switch (e) {
                    error.ExtentModeConflict,
                    error.ExtentNoMode,
                    error.ExtentIncompleteBalanced,
                    error.InvalidExtentField,
                    error.InvalidExtentDelimiter,
                    error.ExtentAtColumnWithoutTerminator,
                    error.InvalidExtentAtColumn,
                    error.DuplicateExtentField,
                    => {},
                    else => return e,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 13: Extent values are grammar-driven (round-
// trip half)
test "property: extent tables round-trip unchanged" {
    const text_gen = gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric });
    try minish.check(testing.allocator, text_gen, struct {
        fn prop(tok: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n\n[[patterns.extent]]\nfield = \"n\"\nopen = \"{s}\"\nclose = \"{s}\"\n", .{ tok, tok });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try formatGrammar(grammar, alloc);
            const re = try parseGrammar(formatted, alloc);
            const a = grammar.patterns[0].extent.?;
            const b = re.patterns[0].extent.?;
            try testing.expectEqualStrings(a.field, b.field);
            try testing.expect(a.mode == .balanced and b.mode == .balanced);
            try testing.expectEqualStrings(a.mode.balanced.open, b.mode.balanced.open);
            try testing.expectEqualStrings(a.mode.balanced.close, b.mode.balanced.close);
        }
    }.prop, .{ .num_runs = 100 });
}
// Spec loader-typed-accessors, task 1 (Property 2: Preservation). These pin the
// loader's behavior on valid grammars and on the already-guarded error sites as
// it was before the typed-accessor work; they must pass unchanged afterwards.
const char_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"$n:IDENTIFIER\"]\n";
const plain_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\n";
fn expectLoadError(expected: GrammarError, source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}
fn expectLoadErrorWith(expected: GrammarError, head: []const u8, pattern: []const u8, tail: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source = try std.fmt.allocPrint(arena.allocator(), "{s}{s}{s}", .{ head, pattern, tail });
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}
test "characterize: omitted optional keys load as before" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar(plain_pat, a);
    try testing.expect(g.language_name == null);
    try testing.expectEqual(@as(usize, 0), g.extensions.len);
    try testing.expectEqual(@as(usize, 0), g.keyword_categories.len);
    try testing.expectEqual(@as(usize, 0), g.keyword_table.len);
    try testing.expect(g.blocks.open == null and g.blocks.close == null and !g.blocks.indentation);
    try testing.expect(g.tokens == null);
    try testing.expectEqual((EvidenceWeights{}).keyword, g.weights.keyword);
    try testing.expectEqual((EvidenceWeights{}).relaxed_keyword, g.weights.relaxed_keyword);
    try testing.expectEqual(@as(usize, 2), g.comments.line_prefixes.len);
    try testing.expectEqualStrings("/*", g.comments.block_open.?);
    const p = g.patterns[0];
    try testing.expect(p.position == null and p.extent == null);
    try testing.expectEqual(@as(f32, 1.0), p.prior);
    try testing.expectEqual(@as(usize, 0), p.constraints.len);
    try testing.expectEqual(@as(usize, 0), p.captures.len);
    try testing.expectEqual(@as(usize, 0), p.count_specs.len);
}
test "characterize: omitted keys inside present sections load as before" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // [language] without name or extensions.
    const g1 = try parseGrammar("[language]\n" ++ plain_pat, a);
    try testing.expect(g1.language_name == null);
    try testing.expectEqual(@as(usize, 0), g1.extensions.len);
    // [blocks] with only open.
    const g2 = try parseGrammar("[blocks]\nopen = \"{\"\n" ++ plain_pat, a);
    try testing.expectEqualStrings("{", g2.blocks.open.?);
    try testing.expect(g2.blocks.close == null and !g2.blocks.indentation);
    // Empty [comments] overrides the default with no recognition.
    const g3 = try parseGrammar("[comments]\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g3.comments.line_prefixes.len);
    try testing.expect(g3.comments.block_open == null and g3.comments.block_close == null);
    // Partial [weights] keeps defaults for the omitted keys.
    const g4 = try parseGrammar("[weights]\nkeyword = 0.25\n" ++ plain_pat, a);
    try testing.expectEqual(@as(f32, 0.25), g4.weights.keyword);
    try testing.expectEqual((EvidenceWeights{}).identifier, g4.weights.identifier);
    // Integer weights and priors load as numbers.
    const g5 = try parseGrammar("[weights]\nsymbol = 1\n\n[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\nprior = 2\n", a);
    try testing.expectEqual(@as(f32, 1.0), g5.weights.symbol);
    try testing.expectEqual(@as(f32, 2.0), g5.patterns[0].prior);
    // Constraint without field at depth > 0, pattern with position.
    const g6 = try parseGrammar(plain_pat ++ "position = \"start\"\n\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = [\"x\"]\n", a);
    try testing.expect(g6.patterns[0].position.? == .start);
    try testing.expect(g6.patterns[0].constraints[0].field == null);
    try testing.expectEqual(@as(u8, 1), g6.patterns[0].constraints[0].depth);
    // Extent terminator without at_column.
    const g7 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\n", a);
    try testing.expect(g7.patterns[0].extent.?.mode.terminator.at_column == null);
    // Tokens: delimited_span without escape, char_class_run without continue.
    const g8 = try parseGrammar("[tokens]\ns = { delimited_span = { open = \"'\", close = \"'\" } }\nw = { char_class_run = { start = \"a-z\" } }\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 2), g8.tokens.?.kinds.len);
}
test "characterize: guarded rows keep their variant (extensions, comments, weights, prior)" {
    // Row 3: [language] extensions.
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = \"erl\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = [\"\"]\n\n", plain_pat, "");
    // Row 30: [comments] line.
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments]\nline = \"//\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments]\nline = [1]\n\n", plain_pat, "");
    // Row 32: [comments] block_open / block_close.
    try expectLoadErrorWith(error.InvalidCommentBlockType, "[comments]\nblock_open = 1\nblock_close = \"*/\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentBlockType, "[comments]\nblock_open = \"/*\"\nblock_close = 1\n\n", plain_pat, "");
    // Row 34: [weights].
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nkeyword = \"x\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nidentifier = true\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nsymbol = -1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nblock = -0.5\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nrelaxed_keyword = [1]\n\n", plain_pat, "");
    // Row 21: prior.
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = \"x\"\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = 0\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = 2.5\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = true\n");
}
test "characterize: guarded rows keep their variant (tokens)" {
    // Row 8: [tokens] entries and recognizer fields.
    try expectLoadErrorWith(error.InvalidTokenSection, "[tokens]\na = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nchar_class_run = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nchar_class_run = { continue = \"a\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nchar_class_run = { start = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCharSet, "[tokens.a]\nchar_class_run = { start = \"\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nchar_class_run = { start = \"a\", continue = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\ndelimited_span = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\ndelimited_span = { open = 1, close = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\ndelimited_span = { open = \"\", close = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\", close = \"'\", escape = \"ab\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\", close = \"'\", escape = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nliteral_set = \"x\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.EmptyLiteralSet, "[tokens.a]\nliteral_set = []\n\n", plain_pat, "");
    try expectLoadErrorWith(error.EmptyLiteralSet, "[tokens.a]\nliteral_set = [\"\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nliteral_set = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidRecognizer, "[tokens.a]\nliteral_set = [\"x\"]\nchar_class_run = { start = \"a\" }\n\n", plain_pat, "");
}
test "characterize: guarded rows keep their variant (capture, count, extent)" {
    // Row 15: [[patterns.capture]].
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = 1\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"\"\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nseparator = 1\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nseparator = \"\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nsuffix = \"123456789\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nsuffix = 1\n");
    try expectLoadErrorWith(error.UnknownCaptureField, "", char_pat, "\n[[patterns.capture]]\nfield = \"zz\"\nsuffix = \"!\"\n");
    // Row 17: [[patterns.count]].
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = 1\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = 1\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \"\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\nseparator = \"123456789\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\nseparator = 1\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\n");
    // Row 19: [[patterns.extent]].
    try expectLoadErrorWith(error.InvalidExtentField, "", plain_pat, "\n[[patterns.extent]]\nfield = 1\nopen = \"{\"\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentField, "", plain_pat, "\n[[patterns.extent]]\nopen = \"{\"\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = 1\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \"\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nopen = 1\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nopen = \"{\"\nclose = 1\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = \"0\"\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = -1\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 65536\n");
    // Boundary values stay valid.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g0 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 0\n", a);
    try testing.expectEqual(@as(?u16, 0), g0.patterns[0].extent.?.mode.terminator.at_column);
    const g1 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 65535\n", a);
    try testing.expectEqual(@as(?u16, 65535), g1.patterns[0].extent.?.mode.terminator.at_column);
}
test "characterize: non-type errors do not move" {
    try expectLoadError(error.MissingPatterns, "[language]\nname = \"x\"\n");
    try expectLoadError(error.InvalidToml, "[[patterns\n");
    try expectLoadError(error.EmptyPatternSequence, "[[patterns]]\ntype = \"t\"\nsequence = []\n");
    try expectLoadErrorWith(error.DeprecatedField, "", plain_pat, "exclude = [\"x\"]\n");
    try expectLoadErrorWith(error.DeprecatedField, "", plain_pat, "not_preceded_by = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = \"end\"\n");
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"only\"\ndepth = 1\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "\n[[patterns.constraints]]\ndepth = 1\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintField, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nfield = \"n\"\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintValues, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\n");
    try expectLoadErrorWith(error.InvalidConstraintValues, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = []\n");
    try expectLoadError(error.InvalidCaptureFormat, "[[patterns]]\ntype = \"t\"\nsequence = [\"$n\"]\n");
    try expectLoadError(error.ParenthesizedCaptureParam, "[[patterns]]\ntype = \"t\"\nsequence = [\"$n:IDENTIFIER(x)\"]\n");
    try expectLoadError(error.UnpairedBlockDelimiter, "[comments]\nblock_open = \"/*\"\n" ++ plain_pat);
    try expectLoadError(error.CommentPrefixTooLong, "[comments]\nline = [\"123456789\"]\n" ++ plain_pat);
}
test "characterize: a guarded fault is reported before a later unchecked fault" {
    // Language extensions (guarded) come before keywords (unchecked).
    try expectLoadError(error.InvalidExtensionsList, "keywords = 1\n\n[language]\nextensions = 1\n\n" ++ plain_pat);
    // Within one pattern: prior (guarded) is read before constraints (unchecked).
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = \"x\"\nconstraints = 1\n");
    // Position (named variant) is read before prior and constraints.
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = \"end\"\nprior = \"x\"\nconstraints = 1\n");
    // Count table (guarded) is read before extent (unchecked).
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "extent = 1\n\n[[patterns.count]]\nfield = 1\n");
}
// --- loader-typed-accessors, task 6: in-process property tests (after the fix) ---
// One row per audited key. `pre` precedes the `key = value` line, `post` follows
// it, so every row builds a complete grammar. `path` is the diagnostic path of
// the key when a wrong value is reported as `WrongValueType`; rows that keep an
// existing variant leave it empty. `valid` is a correctly typed, in-range value.
const WrongExpected = enum { string, string_array, table, table_array, boolean, integer, number };
const TypedSite = struct {
    pre: []const u8,
    key: []const u8,
    post: []const u8,
    expected: WrongExpected,
    path: []const u8,
    valid: []const u8,
};
const ext_pre = plain_pat ++ "[[patterns.extent]]\nfield = \"b\"\nterminator = \".\"\n";
const typed_sites = [_]TypedSite{
    .{ .pre = "", .key = "language", .post = plain_pat, .expected = .table, .path = "language", .valid = "{ name = \"x\" }" },
    .{ .pre = "[language]\n", .key = "name", .post = plain_pat, .expected = .string, .path = "[language] name", .valid = "\"x\"" },
    .{ .pre = "", .key = "keywords", .post = plain_pat, .expected = .table, .path = "keywords", .valid = "{ function = [\"fn\"] }" },
    .{ .pre = "[keywords]\n", .key = "function", .post = plain_pat, .expected = .string_array, .path = "[keywords] function", .valid = "[\"fn\"]" },
    .{ .pre = "", .key = "tokens", .post = plain_pat, .expected = .table, .path = "tokens", .valid = "{ ident = { char_class_run = { start = \"a-z\" } } }" },
    .{ .pre = "", .key = "blocks", .post = plain_pat, .expected = .table, .path = "blocks", .valid = "{ open = \"{\", close = \"}\" }" },
    .{ .pre = "[blocks]\n", .key = "open", .post = plain_pat, .expected = .string, .path = "[blocks] open", .valid = "\"{\"" },
    .{ .pre = "[blocks]\n", .key = "indentation", .post = plain_pat, .expected = .boolean, .path = "[blocks] indentation", .valid = "true" },
    .{ .pre = "", .key = "comments", .post = plain_pat, .expected = .table, .path = "comments", .valid = "{ line = [\"#\"] }" },
    .{ .pre = "", .key = "weights", .post = plain_pat, .expected = .table, .path = "weights", .valid = "{ keyword = 0.5 }" },
    .{ .pre = "[weights]\n", .key = "keyword", .post = plain_pat, .expected = .number, .path = "", .valid = "0.5" },
    .{ .pre = "[[patterns]]\n", .key = "type", .post = "sequence = [\"(\"]\n", .expected = .string, .path = "patterns[].type", .valid = "\"t\"" },
    .{ .pre = "[[patterns]]\ntype = \"t\"\n", .key = "sequence", .post = "", .expected = .string_array, .path = "patterns[].sequence", .valid = "[\"(\"]" },
    .{ .pre = plain_pat, .key = "capture", .post = "", .expected = .table_array, .path = "patterns[].capture", .valid = "[]" },
    .{ .pre = plain_pat, .key = "count", .post = "", .expected = .table_array, .path = "patterns[].count", .valid = "[{ field = \"n\", open = \"(\", close = \")\", separator = \",\" }]" },
    .{ .pre = plain_pat, .key = "extent", .post = "", .expected = .table_array, .path = "patterns[].extent", .valid = "[{ field = \"b\", terminator = \".\" }]" },
    .{ .pre = plain_pat, .key = "constraints", .post = "", .expected = .table_array, .path = "patterns[].constraints", .valid = "[{ type = \"not\", depth = 1, values = [\"x\"] }]" },
    .{ .pre = plain_pat, .key = "position", .post = "", .expected = .string, .path = "", .valid = "\"start\"" },
    .{ .pre = plain_pat, .key = "prior", .post = "", .expected = .number, .path = "", .valid = "1.0" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\nvalues = [\"x\"]\n", .key = "depth", .post = "", .expected = .integer, .path = "", .valid = "1" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nvalues = [\"x\"]\n", .key = "field", .post = "", .expected = .string, .path = "", .valid = "\"x\"" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\n", .key = "values", .post = "", .expected = .string_array, .path = "", .valid = "[\"x\"]" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ndepth = 1\nvalues = [\"x\"]\n", .key = "type", .post = "", .expected = .string, .path = "", .valid = "\"not\"" },
    .{ .pre = ext_pre, .key = "at_column", .post = "", .expected = .integer, .path = "", .valid = "5" },
};
const WrongKind = enum { int, negative, too_large, float, boolean, string, array, table };
const wrong_kind_text = [_][]const u8{ "1", "-1", "99999999999", "1.5", "true", "\"s\"", "[1]", "{ a = 1 }" };

/// True when `kind` is a different TOML tag than the site expects, or an
/// integer outside the site's range. Valid or unjudgeable values return false.
fn isWrongForSite(site: TypedSite, kind: WrongKind) bool {
    return switch (site.expected) {
        .string => kind != .string,
        .string_array, .table_array => true,
        .table => kind != .table,
        .boolean => kind != .boolean,
        .integer => kind != .int,
        // Both TOML numbers load as a number; only the other tags are wrong.
        .number => switch (kind) {
            .boolean, .string, .array, .table => true,
            else => false,
        },
    };
}
fn buildSiteGrammar(alloc: std.mem.Allocator, site: TypedSite, value: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}{s} = {s}\n{s}", .{ site.pre, site.key, value, site.post });
}

// Feature: loader-typed-accessors, Property 1: a wrong type or range is a grammar error
// **Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.9**
test "property: wrong value at any audited site is a grammar error" {
    const pair_gen = comptime gen.tuple2(u8, u8, gen.intRange(u8, 0, typed_sites.len - 1), gen.intRange(u8, 0, wrong_kind_text.len - 1));
    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            const site = typed_sites[vals[0]];
            const kind: WrongKind = @enumFromInt(vals[1]);
            if (!isWrongForSite(site, kind)) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try buildSiteGrammar(alloc, site, wrong_kind_text[vals[1]]);
            var diag: Diagnostic = .{};
            if (parseGrammarDiag(source, alloc, &diag)) |_| {
                std.debug.print("accepted a wrong value: {s}\n", .{source});
                return error.TestUnexpectedResult;
            } else |err| {
                if (err == error.WrongValueType) {
                    testing.expectEqualStrings(site.path, diag.path()) catch |e| {
                        std.debug.print("grammar: {s}\n", .{source});
                        return e;
                    };
                }
            }
        }
    }.prop, .{ .num_runs = 600 });
}

// Feature: loader-typed-accessors, Property 2: valid values still load
// **Validates: Requirements 3.1, 3.2**
test "property: a correctly typed value loads at every audited site" {
    const site_gen = comptime gen.intRange(u8, 0, typed_sites.len - 1);
    try minish.check(testing.allocator, site_gen, struct {
        fn prop(idx: u8) !void {
            const site = typed_sites[idx];
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try buildSiteGrammar(alloc, site, site.valid);
            var diag: Diagnostic = .{};
            _ = parseGrammarDiag(source, alloc, &diag) catch |err| {
                std.debug.print("rejected a valid value ({s}): {s}\n", .{ @errorName(err), source });
                return err;
            };
        }
    }.prop, .{ .num_runs = 100 });
}

fn depthGrammar(alloc: std.mem.Allocator, depth: i64) ![]const u8 {
    // Depth 0 needs a `field`; every other depth must not have one.
    const field_line: []const u8 = if (depth == 0) "field = \"name\"\n" else "";
    return std.fmt.allocPrint(
        alloc,
        "[[patterns]]\ntype = \"t\"\nsequence = [\"$name:IDENTIFIER\"]\n[[patterns.constraints]]\ntype = \"not\"\ndepth = {d}\n{s}values = [\"x\"]\n",
        .{ depth, field_line },
    );
}
fn expectDepthRejected(alloc: std.mem.Allocator, depth: i64) !void {
    const source = try depthGrammar(alloc, depth);
    var diag: Diagnostic = .{};
    try testing.expectError(error.InvalidConstraintDepth, parseGrammarDiag(source, alloc, &diag));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "invalid constraint depth (expected an integer from 0 to 255)",
        diagnostics.grammarErrorDetail(error.InvalidConstraintDepth, &diag, &buf),
    );
}
const diagnostics = @import("../cli/diagnostics.zig");

// Feature: loader-typed-accessors, Property 2: integer boundary, no wrap or truncation
// **Validates: Requirements 2.4, 3.1**
test "property: constraint depth outside 0..255 is rejected with the range message" {
    const neg_gen = comptime gen.intRange(i64, -100000, -1);
    try minish.check(testing.allocator, neg_gen, struct {
        fn prop(depth: i64) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            try expectDepthRejected(arena.allocator(), depth);
        }
    }.prop, .{ .num_runs = 100 });
    const big_gen = comptime gen.intRange(i64, 256, 1 << 40);
    try minish.check(testing.allocator, big_gen, struct {
        fn prop(depth: i64) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            try expectDepthRejected(arena.allocator(), depth);
        }
    }.prop, .{ .num_runs = 100 });
    // Edges, including values that would wrap if truncated to u8 (256 -> 0, 511 -> 255).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]i64{ -1, 256, 257, 511, 65536, std.math.maxInt(i64), std.math.minInt(i64) + 1 }) |d| {
        try expectDepthRejected(arena.allocator(), d);
    }
}
test "property: constraint depth inside 0..255 loads with exactly that depth" {
    const depth_gen = comptime gen.intRange(u8, 0, 255);
    try minish.check(testing.allocator, depth_gen, struct {
        fn prop(depth: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try depthGrammar(alloc, depth);
            const g = try parseGrammar(source, alloc);
            try testing.expectEqual(@as(usize, 1), g.patterns[0].constraints.len);
            try testing.expectEqual(depth, g.patterns[0].constraints[0].depth);
        }
    }.prop, .{ .num_runs = 256 });
}

// Feature: loader-typed-accessors, Property 2: check order is unchanged by the fix
// **Validates: Requirements 3.2**
test "order of checks: a guarded fault wins over a later wrong-typed value" {
    // Constraint `type` (guarded) is read before `depth`, `field` and `values`.
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "[[patterns.constraints]]\ntype = \"bad\"\ndepth = \"x\"\nfield = 1\nvalues = 1\n");
    // Constraint `depth` is read before `field` and `values`.
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "[[patterns.constraints]]\ntype = \"not\"\ndepth = 300\nfield = 1\nvalues = 1\n");
    // Pattern `position` (guarded) is read before a non-array `constraints`.
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = 1\nconstraints = 1\n");
    // Language extensions (guarded) before a scalar `keywords` section.
    try expectLoadError(error.InvalidExtensionsList, "keywords = 1\n\n[language]\nextensions = [1]\n\n" ++ plain_pat);
}
