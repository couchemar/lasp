const json_escape = @import("../output/json_escape.zig");
const std = @import("std");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");
const Node = toml_access.Node;
const Reader = toml_access.Reader;
pub const Diagnostic = toml_access.Diagnostic;
const tokenizer = @import("../parser/tokenizer.zig");
const TokenKind = tokenizer.TokenKind;
const Token = tokenizer.Token;

// --- Data Types ---

pub const EvidenceWeights = struct {
    keyword: f32 = 0.5,
    identifier: f32 = 0.2,
    symbol: f32 = 0.2,
    block: f32 = 0.3,
    relaxed_keyword: f32 = 0.1,
};

pub const Grammar = struct {
    language: ?[]const u8,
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
    /// `[language] role = "prose"`: this grammar detects prose and never
    /// competes as a Language in region discovery.
    prose_role: bool = false,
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
    embed: ?EmbedSpec = null,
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

/// True when `element` is a literal word: exact text over a non-punctuation kind
/// (a keyword, an exact-text identifier or custom-kind word). A relaxed keyword
/// match is the same element and counts. Shared by the engine's partial-event
/// noise rule and the evidence shape categories.
pub fn isLiteralWord(element: SequenceElement) bool {
    const exact = switch (element.matcher.text) {
        .exact => true,
        .any => false,
    };
    const punct = switch (element.matcher.kind) {
        .punctuation => true,
        else => false,
    };
    return exact and !punct;
}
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
        terminator: []const u8 = "",
        /// `terminator_capture`: the terminator text is this capture's value.
        capture: ?[]const u8 = null,
        at_column: ?u16 = null,
    },
};

/// Where a matched construct's region ends, emitted as an author-named
/// integer field on the event.
pub const ExtentSpec = struct {
    field: []const u8,
    mode: ExtentMode,
};

pub const EmbedFrom = enum { next_line, end };

/// `[[patterns.embed]]`: the pattern's extent interior is an embedded part of
/// another language. `label` names a capture holding the raw language label.
pub const EmbedSpec = struct {
    label: ?[]const u8 = null,
    from: EmbedFrom = .next_line,
};

pub const BlockConfig = struct {
    open: ?[]const u8 = null,
    close: ?[]const u8 = null,
    indentation: bool = false,
};

pub const CommentConfig = types.CommentConfig;
pub const GrammarError = types.GrammarError;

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

/// Worst case of `writeCharSetSpec`: two bytes per member, five per two-member range.
const max_spec_len = 640;

/// The exact inverse of `SpecItems`: writes the spec text of `cc` with the
/// spec's own escapes, so `compileCharSet` of the text gives `cc` back. `-` and
/// `\` are always literal atoms (`\-`, `\\`); the only raw `-` is a range
/// operator. Runs of two or more ASCII members are ranges; a run is split at
/// 0x80 because ranges are ASCII-only, and bytes at or above 0x80 are literals.
/// This is the only writer of spec text. It writes spec text, not a TOML string:
/// callers pass it through `writeSpecString`.
fn writeCharSetSpec(cc: tokenizer.CharClass, w: anytype) !void {
    var b: usize = 0;
    while (b < 256) {
        if (!cc.contains(@intCast(b))) {
            b += 1;
            continue;
        }
        var run_end = b + 1;
        while (run_end < 256 and cc.contains(@intCast(run_end))) run_end += 1;
        if (b < 0x80 and run_end - b >= 2) {
            const ascii_end = @min(run_end, 0x80);
            try writeSpecAtom(@intCast(b), w);
            if (ascii_end - b >= 2) {
                try w.writeByte('-');
                try writeSpecAtom(@intCast(ascii_end - 1), w);
            }
            b = ascii_end;
        } else {
            try writeSpecAtom(@intCast(b), w);
            b += 1;
        }
    }
}

fn writeSpecAtom(c: u8, w: anytype) !void {
    if (c == '-' or c == '\\') try w.writeByte('\\');
    try w.writeByte(c);
}

/// Writes the char-set spec of `cc` as the body of a TOML basic string: the
/// spec text from `writeCharSetSpec`, escaped once by `writeTomlEscaped`.
fn writeSpecString(cc: tokenizer.CharClass, w: anytype) !void {
    var buf: [max_spec_len]u8 = undefined;
    var spec: std.Io.Writer = .fixed(&buf);
    try writeCharSetSpec(cc, &spec);
    try json_escape.writeTomlEscaped(w, spec.buffered());
}

/// Compiles a char-set spec ("a-zA-Z0-9_") into a CharClass bitset.
pub fn compileCharSet(spec: []const u8) GrammarError!tokenizer.CharClass {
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

/// The output name of a token's type (decision D6): the declared `[tokens]`
/// kind name for a vocabulary content token, the built-in name for structural
/// tokens and for the keyword overlay. Grammars without `[tokens]` keep the
/// built-in names. This is the one place the rule is written; the output layer
/// receives the resolved names.
pub fn tokenTypeName(grammar: Grammar, tok: Token) []const u8 {
    if (grammar.tokens == null) return tokenizer.tokenKindName(tok.kind);
    return switch (tok.kind) {
        .comment, .newline, .indent, .keyword => tokenizer.tokenKindName(tok.kind),
        else => vocabKindName(grammar, tok.kind_id),
    };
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
    try rejectReserved(r, field_str, error.ReservedFieldName);
    const field = try allocator.dupe(u8, field_str);

    const has_open = et.has("open");
    const has_close = et.has("close");
    const has_terminator = et.has("terminator");
    const has_terminator_capture = et.has("terminator_capture");
    const has_at_column = et.has("at_column");
    const has_terminator_mode = has_terminator or has_terminator_capture;

    if (has_terminator and has_terminator_capture) return error.TerminatorCaptureConflict;
    if (has_terminator_capture and (has_open or has_close)) return error.TerminatorCaptureConflict;
    if (has_terminator and (has_open or has_close)) return error.ExtentModeConflict;
    if (!has_open and !has_close and !has_terminator_mode) return error.ExtentNoMode;
    if (has_open != has_close and !has_terminator_mode) return error.ExtentIncompleteBalanced;
    if (has_at_column and !has_terminator_mode) return error.ExtentAtColumnWithoutTerminator;

    const mode: ExtentMode = if (has_terminator_mode) blk: {
        var terminator: []const u8 = "";
        var terminator_capture: ?[]const u8 = null;
        if (has_terminator) {
            const term_str = try r.reqString(et, .{ .name = "terminator", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
            if (term_str.len == 0 or term_str.len > 8) return error.InvalidExtentDelimiter;
            terminator = try allocator.dupe(u8, term_str);
        } else {
            const cap_name = try r.reqString(et, .{ .name = "terminator_capture", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
            if (cap_name.len == 0) return error.InvalidExtentDelimiter;
            var found = false;
            for (captures) |cap| {
                if (std.mem.eql(u8, cap.field_name, cap_name)) found = true;
            }
            if (!found) return error.TerminatorCaptureNotCapture;
            terminator_capture = try allocator.dupe(u8, cap_name);
        }
        var at_column: ?u16 = null;
        if (has_at_column) {
            const col = (try r.optInt(et, .{ .name = "at_column", .invalid = error.InvalidExtentAtColumn }, 0, 65535)).?;
            at_column = std.math.cast(u16, col) orelse return error.InvalidExtentAtColumn;
        }
        break :blk .{ .terminator = .{
            .terminator = terminator,
            .capture = terminator_capture,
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

/// Parses and validates the optional `[[patterns.embed]]` table. It requires
/// an extent on the same pattern (the Interior is the extent's interior) and,
/// when `label` is present, that it names a declared capture.
fn parseEmbedSpec(
    r: Reader,
    pattern_table: Node,
    captures: []const Capture,
    extent: ?ExtentSpec,
    allocator: std.mem.Allocator,
) GrammarError!?EmbedSpec {
    const embed_list = (try r.optTableArray(pattern_table, .{ .name = "embed", .path = "patterns[].embed" })) orelse return null;
    if (embed_list.len() > 1) return error.DuplicateEmbedTable;
    if (embed_list.len() == 0) return null;
    if (extent == null) return error.EmbedWithoutExtent;
    const et = embed_list.at(0);

    const label = if (try r.optString(et, .{ .name = "label", .path = "patterns[].embed.label" })) |name| blk: {
        var found = false;
        for (captures) |cap| {
            if (std.mem.eql(u8, cap.field_name, name)) found = true;
        }
        if (!found) return error.EmbedLabelNotCapture;
        break :blk try allocator.dupe(u8, name);
    } else null;

    const from = if (try r.optString(et, .{ .name = "from", .path = "patterns[].embed.from" })) |value| blk: {
        if (std.mem.eql(u8, value, "next_line")) break :blk EmbedFrom.next_line;
        if (std.mem.eql(u8, value, "end")) break :blk EmbedFrom.end;
        return error.InvalidEmbedFrom;
    } else EmbedFrom.next_line;

    return .{ .label = label, .from = from };
}

const SequenceElementResult = struct {
    element: SequenceElement,
    capture: ?Capture,
};

/// Parses a single pattern sequence string into a SequenceElement.
/// Handles trailing `?` suffix for optional elements.
pub fn parseSequenceElementV(raw: []const u8, position: usize, allocator: std.mem.Allocator, vocab: ?tokenizer.KindVocabulary) GrammarError!SequenceElementResult {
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
        if (try r.optTable(t, .{ .name = "number_run", .invalid = error.InvalidRecognizer })) |nr| {
            const start_spec = try r.reqString(nr, .{ .name = "start", .invalid = error.InvalidRecognizer }, error.InvalidRecognizer);
            if (start_spec.len == 0) return error.InvalidCharSet;
            const start = try compileCharSet(start_spec);
            const cont = if (try r.optString(nr, .{ .name = "continue", .invalid = error.InvalidRecognizer })) |csp|
                try compileCharSet(csp)
            else
                start;
            var fraction: ?u8 = null;
            if (try r.optString(nr, .{ .name = "fraction", .invalid = error.InvalidRecognizer })) |fr| {
                if (fr.len != 1) return error.InvalidNumberFraction;
                fraction = fr[0];
            }
            var exponent: ?tokenizer.CharClass = null;
            if (try r.optString(nr, .{ .name = "exponent", .invalid = error.InvalidRecognizer })) |ex| {
                if (ex.len == 0) return error.InvalidCharSet;
                exponent = try compileCharSet(ex);
            }
            try defs.append(allocator, .{
                .name = name,
                .recognizer = .{ .number_run = .{ .start = start, .cont = cont, .fraction = fraction, .exponent = exponent } },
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

    const language = try parseLanguageSection(r, root, allocator);
    const keywords = try parseKeywordsSection(r, root, allocator);
    const tokens_vocab = try parseTokensSection(r, root, allocator);
    const patterns = try parsePatternsSection(r, root, allocator, tokens_vocab);
    const blocks = try parseBlocksSection(r, root, allocator);
    const comments = try parseCommentsSection(r, root, allocator);

    return Grammar{
        .language = language.name,
        .keyword_categories = keywords.categories,
        .keyword_table = keywords.keywords,
        .patterns = patterns,
        .blocks = blocks,
        .weights = try parseWeightsSection(r, root),
        .comments = comments,
        .tokens = tokens_vocab,
        .extensions = language.extensions,
        .prose_role = language.prose_role,
    };
}

/// The `[language]` section: an optional name, an optional extension list and
/// an optional prose role.
const LanguageSection = struct {
    name: ?[]const u8,
    extensions: []const []const u8,
    prose_role: bool,
};

/// The `[keywords]` section: per-category tables plus the flattened table.
const KeywordsSection = struct {
    categories: []const KeywordCategory,
    keywords: []const []const u8,
};

fn parseLanguageSection(r: Reader, root: Node, allocator: std.mem.Allocator) GrammarError!LanguageSection {
    const lang_table = try r.optTable(root, .{ .name = "language", .path = "language" });
    const language_name: ?[]const u8 = if (lang_table) |lt| blk: {
        if (try r.optString(lt, .{ .name = "name", .path = "[language] name" })) |name_val| {
            if (std.mem.trim(u8, name_val, " \t\r\n").len == 0) return error.EmptyLanguageName;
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
    const prose_role = if (lang_table) |lt| blk: {
        const role = try r.optString(lt, .{ .name = "role", .path = "[language] role" });
        if (role) |value| {
            if (std.mem.eql(u8, value, "prose")) break :blk true;
            return error.InvalidLanguageRole;
        }
        break :blk false;
    } else false;
    return .{ .name = language_name, .extensions = extensions, .prose_role = prose_role };
}

fn parseKeywordsSection(r: Reader, root: Node, allocator: std.mem.Allocator) GrammarError!KeywordsSection {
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
    return .{
        .categories = try categories.toOwnedSlice(allocator),
        .keywords = try all_keywords.toOwnedSlice(allocator),
    };
}

fn parsePatternsSection(
    r: Reader,
    root: Node,
    allocator: std.mem.Allocator,
    tokens_vocab: ?tokenizer.KindVocabulary,
) GrammarError![]const Pattern {
    const patterns_list = try r.reqTableArray(root, .{ .name = "patterns", .path = "patterns" }, error.MissingPatterns);
    var patterns: std.ArrayList(Pattern) = .empty;

    for (0..patterns_list.len()) |pattern_idx| {
        try patterns.append(allocator, try parsePattern(r, patterns_list.at(pattern_idx), allocator, tokens_vocab));
    }
    return try patterns.toOwnedSlice(allocator);
}

fn parsePattern(
    r: Reader,
    pattern_table: Node,
    allocator: std.mem.Allocator,
    tokens_vocab: ?tokenizer.KindVocabulary,
) GrammarError!Pattern {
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
            try rejectReserved(r, cap.field_name, error.ReservedCaptureName);
            try captures.append(allocator, cap);
        }
    }

    // Phase B: [[patterns.capture]] tables — attach separator/suffix to a
    // field already declared bare in `sequence`.
    try applyCaptureTables(r, pattern_table, captures.items, allocator);

    // Phase C: [[patterns.count]] tables.
    const count_specs = try parseCountTables(r, pattern_table, captures.items, allocator);

    // Phase D: [[patterns.extent]] tables (validated after captures and
    // count specs exist so field collisions are caught deterministically).
    const extent_spec = try parseExtentSpec(r, pattern_table, captures.items, count_specs, allocator);
    const embed_spec = try parseEmbedSpec(r, pattern_table, captures.items, extent_spec, allocator);

    return .{
        .type_name = type_name,
        .sequence = try matchers.toOwnedSlice(allocator),
        .captures = try captures.toOwnedSlice(allocator),
        .count_specs = count_specs,
        .extent = extent_spec,
        .embed = embed_spec,
        .position = try parsePatternPosition(r, pattern_table),
        .prior = try parsePatternPrior(r, pattern_table),
        .constraints = try parsePatternConstraints(r, pattern_table, allocator),
    };
}

/// The one reserved-name check: a capture or integer field named like a key
/// the event serializer writes itself fails with `err`, naming the field in `r.diag`.
fn rejectReserved(r: Reader, name: []const u8, err: GrammarError) GrammarError!void {
    if (!types.isReservedEventKey(name)) return;
    r.diag.set(name, .string, 0, 0);
    return err;
}

fn applyCaptureTables(
    r: Reader,
    pattern_table: Node,
    captures: []Capture,
    allocator: std.mem.Allocator,
) GrammarError!void {
    if (try r.optTableArray(pattern_table, .{ .name = "capture", .path = "patterns[].capture" })) |capture_val| {
        for (0..capture_val.len()) |ct_idx| {
            const ct = capture_val.at(ct_idx);
            const field = try r.reqString(ct, .{ .name = "field", .invalid = error.InvalidCaptureTable }, error.InvalidCaptureTable);
            if (field.len == 0) return error.InvalidCaptureTable;

            var found = false;
            for (captures) |*cap| {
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
}

fn parseCountTables(
    r: Reader,
    pattern_table: Node,
    captures: []const Capture,
    allocator: std.mem.Allocator,
) GrammarError![]const CountSpec {
    var count_specs: std.ArrayList(CountSpec) = .empty;
    if (try r.optTableArray(pattern_table, .{ .name = "count", .path = "patterns[].count" })) |count_val| {
        if (count_val.len() > 16) return error.TooManyCountTables;
        for (0..count_val.len()) |ct_idx| {
            const ct = count_val.at(ct_idx);
            const field = try r.reqString(ct, .{ .name = "field", .invalid = error.InvalidCountTable }, error.InvalidCountTable);
            if (field.len == 0) return error.InvalidCountTable;
            try rejectReserved(r, field, error.ReservedFieldName);

            for (captures) |cap| {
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
    return try count_specs.toOwnedSlice(allocator);
}

fn parsePatternPosition(r: Reader, pattern_table: Node) GrammarError!?PositionConstraint {
    if (try r.optString(pattern_table, .{ .name = "position", .path = "patterns[].position", .invalid = error.InvalidPositionValue })) |pos_val| {
        if (std.mem.eql(u8, pos_val, "start")) return .start;
        return error.InvalidPositionValue;
    }
    return null;
}

fn parsePatternPrior(r: Reader, pattern_table: Node) GrammarError!f32 {
    if (try r.optNumber(pattern_table, .{ .name = "prior", .invalid = error.InvalidPriorValue })) |val| {
        if (val <= 0.0 or val > 2.0) return error.InvalidPriorValue;
        return val;
    }
    return 1.0;
}

fn parsePatternConstraints(
    r: Reader,
    pattern_table: Node,
    allocator: std.mem.Allocator,
) GrammarError![]const Constraint {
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
        return try constraint_list.toOwnedSlice(allocator);
    }
    return &.{};
}

fn parseBlocksSection(r: Reader, root: Node, allocator: std.mem.Allocator) GrammarError!BlockConfig {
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
    return blocks;
}

fn parseCommentsSection(r: Reader, root: Node, allocator: std.mem.Allocator) GrammarError!CommentConfig {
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
    return comments;
}

fn parseWeightsSection(r: Reader, root: Node) GrammarError!EvidenceWeights {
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
    return w;
}

/// Formats a Grammar struct back into a TOML string.
/// Used for round-trip testing.
pub fn formatGrammar(grammar: Grammar, allocator: std.mem.Allocator) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    const w = &aw.writer;
    try writeLanguageSection(w, grammar);
    try writeKeywordsSection(w, grammar);
    try writePatternsSection(w, grammar);
    try writeBlocksSection(w, grammar);
    try writeCommentsSection(w, grammar);
    try writeWeightsSection(w, grammar);
    try writeTokensSection(w, grammar);
    return aw.toOwnedSlice();
}

fn writeLanguageSection(w: anytype, grammar: Grammar) !void {
    if (grammar.language == null and !grammar.prose_role) return;
    try w.writeAll("[language]\n");
    if (grammar.language) |name| {
        try w.writeAll("name = \"");
        try json_escape.writeTomlEscaped(w, name);
        try w.writeAll("\"\n");
    }
    if (grammar.extensions.len > 0) {
        try w.writeAll("extensions = [");
        for (grammar.extensions, 0..) |ext, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll("\"");
            try json_escape.writeTomlEscaped(w, ext);
            try w.writeAll("\"");
        }
        try w.writeAll("]\n");
    }
    if (grammar.prose_role) try w.writeAll("role = \"prose\"\n");
    try w.writeAll("\n");
}

fn writeKeywordsSection(w: anytype, grammar: Grammar) !void {
    if (grammar.keyword_categories.len > 0) {
        try w.writeAll("[keywords]\n");
        for (grammar.keyword_categories) |cat| {
            try w.writeAll(cat.name);
            try w.writeAll(" = [");
            for (cat.keywords, 0..) |kw, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try json_escape.writeTomlEscaped(w, kw);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }
        try w.writeAll("\n");
    }
}

fn writePatternsSection(w: anytype, grammar: Grammar) !void {
    for (grammar.patterns) |pattern| try writePattern(w, grammar, pattern);
}

fn writePattern(w: anytype, grammar: Grammar, pattern: Pattern) !void {
    try w.writeAll("[[patterns]]\ntype = \"");
    try json_escape.writeTomlEscaped(w, pattern.type_name);
    try w.writeAll("\"\n");
    try writeSequence(w, grammar, pattern);
    if (pattern.position) |pos| {
        switch (pos) {
            .start => try w.writeAll("position = \"start\"\n"),
        }
    }
    if (pattern.prior != 1.0) try w.print("prior = {d}\n", .{pattern.prior});
    try writeConstraints(w, pattern);
    try writeCaptureTables(w, pattern);
    try writeCountTables(w, pattern);
    try writeExtentTable(w, pattern);
    try writeEmbedTable(w, pattern);
    try w.writeAll("\n");
}

fn writeSequence(w: anytype, grammar: Grammar, pattern: Pattern) !void {
    try w.writeAll("sequence = [");
    for (pattern.sequence, 0..) |elem, i| {
        if (i > 0) try w.writeAll(", ");
        try w.writeAll("\"");
        const m = elem.matcher;
        if (m.capture) |cap| {
            // Capture: bare $field:KIND (the separator/suffix parameter form
            // was removed; modifiers emit as [[patterns.capture]] tables).
            try w.writeAll("$");
            try json_escape.writeTomlEscaped(w, cap.field_name);
            try w.writeAll(":");
            if (m.kind == .one) {
                switch (m.kind.one) {
                    .identifier => try w.writeAll("IDENTIFIER"),
                    .number => try w.writeAll("NUMBER"),
                    .string => try w.writeAll("STRING"),
                    else => {},
                }
            } else if (m.kind == .id) {
                try json_escape.writeTomlEscaped(w, vocabKindName(grammar, m.kind.id));
            }
        } else switch (m.kind) {
            .any => {},
            .one => |k| switch (k) {
                .identifier => switch (m.text) {
                    .any => try w.writeAll("identifier"),
                    .exact => |t| {
                        try json_escape.writeTomlEscaped(w, t);
                        try w.writeAll(":IDENTIFIER");
                    },
                },
                .number => switch (m.text) {
                    .any => try w.writeAll("number"),
                    .exact => |t| {
                        try json_escape.writeTomlEscaped(w, t);
                        try w.writeAll(":NUMBER");
                    },
                },
                .string => switch (m.text) {
                    .any => try w.writeAll("string"),
                    .exact => |t| {
                        try json_escape.writeTomlEscaped(w, t);
                        try w.writeAll(":STRING");
                    },
                },
                .keyword => {
                    if (m.text == .exact) try json_escape.writeTomlEscaped(w, m.text.exact);
                },
                .operator, .symbol, .delimiter => {
                    if (m.text == .exact) try json_escape.writeTomlEscaped(w, m.text.exact);
                },
                else => {},
            },
            .punctuation => {
                if (m.text == .exact) try json_escape.writeTomlEscaped(w, m.text.exact);
            },
            .id => |id| {
                try json_escape.writeTomlEscaped(w, vocabKindName(grammar, id));
            },
        }
        if (elem.is_optional) try w.writeAll("?");
        try w.writeAll("\"");
    }
    try w.writeAll("]\n");
}

fn writeConstraints(w: anytype, pattern: Pattern) !void {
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
            try json_escape.writeTomlEscaped(w, field);
            try w.writeAll("\"\n");
        }
        try w.writeAll("values = [");
        for (constraint.values, 0..) |val, j| {
            if (j > 0) try w.writeAll(", ");
            try w.writeAll("\"");
            try json_escape.writeTomlEscaped(w, val);
            try w.writeAll("\"");
        }
        try w.writeAll("]\n");
    }
}

fn writeCaptureTables(w: anytype, pattern: Pattern) !void {
    captures: for (pattern.captures) |cap| {
        if (cap.separator == null and cap.suffix_set == null) continue :captures;
        try w.writeAll("\n[[patterns.capture]]\n");
        try w.writeAll("field = \"");
        try json_escape.writeTomlEscaped(w, cap.field_name);
        try w.writeAll("\"\n");
        if (cap.separator) |sep| {
            try w.writeAll("separator = \"");
            try json_escape.writeTomlEscaped(w, sep);
            try w.writeAll("\"\n");
        }
        if (cap.suffix_set) |suf| {
            try w.writeAll("suffix = \"");
            try json_escape.writeTomlEscaped(w, suf);
            try w.writeAll("\"\n");
        }
    }
}

fn writeCountTables(w: anytype, pattern: Pattern) !void {
    for (pattern.count_specs) |spec| {
        try w.writeAll("\n[[patterns.count]]\n");
        try w.writeAll("field = \"");
        try json_escape.writeTomlEscaped(w, spec.field);
        try w.writeAll("\"\n");
        try w.writeAll("open = \"");
        try json_escape.writeTomlEscaped(w, spec.open);
        try w.writeAll("\"\n");
        try w.writeAll("close = \"");
        try json_escape.writeTomlEscaped(w, spec.close);
        try w.writeAll("\"\n");
        try w.writeAll("separator = \"");
        try json_escape.writeTomlEscaped(w, spec.separator);
        try w.writeAll("\"\n");
    }
}

fn writeExtentTable(w: anytype, pattern: Pattern) !void {
    if (pattern.extent) |ext| {
        try w.writeAll("\n[[patterns.extent]]\n");
        try w.writeAll("field = \"");
        try json_escape.writeTomlEscaped(w, ext.field);
        try w.writeAll("\"\n");
        switch (ext.mode) {
            .balanced => |b| {
                try w.writeAll("open = \"");
                try json_escape.writeTomlEscaped(w, b.open);
                try w.writeAll("\"\n");
                try w.writeAll("close = \"");
                try json_escape.writeTomlEscaped(w, b.close);
                try w.writeAll("\"\n");
            },
            .terminator => |t| {
                if (t.capture) |cap| {
                    try w.writeAll("terminator_capture = \"");
                    try json_escape.writeTomlEscaped(w, cap);
                    try w.writeAll("\"\n");
                } else {
                    try w.writeAll("terminator = \"");
                    try json_escape.writeTomlEscaped(w, t.terminator);
                    try w.writeAll("\"\n");
                }
                if (t.at_column) |c| {
                    try w.print("at_column = {d}\n", .{c});
                }
            },
        }
    }
}

fn writeEmbedTable(w: anytype, pattern: Pattern) !void {
    const embed = pattern.embed orelse return;
    try w.writeAll("\n[[patterns.embed]]\n");
    if (embed.label) |label| {
        try w.writeAll("label = \"");
        try json_escape.writeTomlEscaped(w, label);
        try w.writeAll("\"\n");
    }
    if (embed.from == .end) try w.writeAll("from = \"end\"\n");
}

fn writeBlocksSection(w: anytype, grammar: Grammar) !void {
    if (grammar.blocks.open != null or grammar.blocks.close != null or grammar.blocks.indentation) {
        try w.writeAll("[blocks]\n");
        if (grammar.blocks.open) |open| {
            try w.writeAll("open = \"");
            try json_escape.writeTomlEscaped(w, open);
            try w.writeAll("\"\n");
        }
        if (grammar.blocks.close) |close| {
            try w.writeAll("close = \"");
            try json_escape.writeTomlEscaped(w, close);
            try w.writeAll("\"\n");
        }
        if (grammar.blocks.indentation) {
            try w.writeAll("indentation = true\n");
        }
    }
}

fn writeCommentsSection(w: anytype, grammar: Grammar) !void {
    // always serialize when present (even if equals default)
    if (grammar.comments.line_prefixes.len > 0 or grammar.comments.block_open != null) {
        try w.writeAll("\n[comments]\n");

        // line prefixes
        if (grammar.comments.line_prefixes.len > 0) {
            try w.writeAll("line = [");
            for (grammar.comments.line_prefixes, 0..) |prefix, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                // Escape backslash and double-quote characters
                try json_escape.writeTomlEscaped(w, prefix);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }

        // block delimiters
        if (grammar.comments.block_open) |open| {
            try w.writeAll("block_open = \"");
            try json_escape.writeTomlEscaped(w, open);
            try w.writeAll("\"\n");
        }
        if (grammar.comments.block_close) |close| {
            try w.writeAll("block_close = \"");
            try json_escape.writeTomlEscaped(w, close);
            try w.writeAll("\"\n");
        }
    }
}

fn writeWeightsSection(w: anytype, grammar: Grammar) !void {
    // only serialize when values differ from defaults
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

fn writeTokensSection(w: anytype, grammar: Grammar) !void {
    // serialize the grammar-declared vocabulary when present
    if (grammar.tokens) |vocab| {
        try w.writeAll("\n[tokens]\n");
        for (vocab.kinds) |def| {
            try w.writeAll("[tokens.");
            try w.writeAll(def.name);
            try w.writeAll("]\n");
            switch (def.recognizer) {
                .char_class_run => |r| {
                    try w.writeAll("char_class_run = { start = \"");
                    try writeSpecString(r.start, w);
                    try w.writeAll("\", \"continue\" = \"");
                    try writeSpecString(r.cont, w);
                    try w.writeAll("\" }\n");
                },
                .number_run => |r| {
                    try w.writeAll("number_run = { start = \"");
                    try writeSpecString(r.start, w);
                    try w.writeAll("\", \"continue\" = \"");
                    try writeSpecString(r.cont, w);
                    if (r.fraction) |f| {
                        try w.writeAll("\", \"fraction\" = \"");
                        try json_escape.writeTomlEscaped(w, &.{f});
                    }
                    if (r.exponent) |e| {
                        try w.writeAll("\", \"exponent\" = \"");
                        try writeSpecString(e, w);
                    }
                    try w.writeAll("\" }\n");
                },
                .delimited_span => |d| {
                    try w.writeAll("delimited_span = { open = \"");
                    try json_escape.writeTomlEscaped(w, d.open);
                    try w.writeAll("\", close = \"");
                    try json_escape.writeTomlEscaped(w, d.close);
                    try w.writeAll("\"");
                    if (d.escape) |esc| {
                        try w.writeAll(", escape = \"");
                        try json_escape.writeTomlEscaped(w, &.{esc});
                        try w.writeAll("\"");
                    }
                    try w.writeAll(" }\n");
                },
                .literal_set => |lits| {
                    try w.writeAll("literal_set = [");
                    for (lits, 0..) |lit, j| {
                        if (j > 0) try w.writeAll(", ");
                        try w.writeAll("\"");
                        try json_escape.writeTomlEscaped(w, lit);
                        try w.writeAll("\"");
                    }
                    try w.writeAll("]\n");
                },
            }
        }
    }
}
