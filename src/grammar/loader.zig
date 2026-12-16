const load_ctx = @import("load_ctx.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");
const Node = toml_access.Node;
const Reader = toml_access.Reader;
const LoadCtx = load_ctx.LoadCtx;
/// The `Key` of the Schema_Table row `name` in `table` (compile error for
/// an unknown name).
fn rowKey(comptime table: schema.Table, comptime name: []const u8) toml_access.Key {
    return comptime LoadCtx.key(schema.get(table, name));
}
pub const Diagnostic = toml_access.Diagnostic;
const token_vocab = @import("token_vocab.zig");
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
    keyword_table: []const []const u8,
    patterns: []const Pattern,
    blocks: BlockConfig,
    weights: EvidenceWeights = .{},
    comments: CommentConfig = .{},
    /// The resolved token vocabulary every grammar tokenizes with (the
    /// `c_family` Preset when `[tokens]` is absent).
    tokens: token_vocab.Vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} },
    /// File extensions this grammar applies to in `parse-dir` mode. Empty
    /// means the grammar matches no files (absent `[language]` / absent
    /// `extensions` / `extensions = []` all yield the empty slice).
    extensions: []const []const u8 = &.{},
    /// `[language] role = "prose"`: this grammar detects prose and never
    /// competes as a Language in region discovery.
    prose_role: bool = false,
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

/// Resolves a kind name against the fixed default Kind_Table. Unknown name → null.
/// The single resolution point a later grammar-defined-token-kinds feature swaps.
fn resolveKind(name: []const u8) ?KindRef {
    if (std.mem.eql(u8, name, "IDENTIFIER")) return .{ .one = .identifier };
    if (std.mem.eql(u8, name, "NUMBER")) return .{ .one = .number };
    if (std.mem.eql(u8, name, "STRING")) return .{ .one = .string };
    return null;
}

/// Resolves a kind name against the default table first, then the grammar's
/// resolved [tokens] vocabulary. Unknown name → null.
fn vocabKindRef(name: []const u8, vocab: *const token_vocab.Vocabulary) ?KindRef {
    if (resolveKind(name)) |r| return r;
    for (vocab.kinds, 0..) |def, id| {
        if (std.mem.eql(u8, def.name, name)) return .{ .id = id };
    }
    return null;
}

/// Maps a vocabulary kind index back to its declared name for serialization.
pub fn vocabKindName(grammar: Grammar, id: usize) []const u8 {
    if (grammar.tokens.kinds.len > id) return grammar.tokens.kinds[id].name;
    return "identifier";
}

/// The output name of a token's type: the resolved `[tokens]`
/// kind name for a vocabulary content token, the built-in name for structural
/// tokens and for the keyword overlay. This is the one place the rule is
/// written; the output layer receives the resolved names.
pub fn tokenTypeName(grammar: Grammar, tok: Token) []const u8 {
    return switch (tok.kind) {
        .comment, .newline, .indent, .keyword => tokenizer.tokenKindName(tok.kind),
        else => vocabKindName(grammar, tok.kind_id),
    };
}

/// Parses the tail of a $field:KIND sequence element: only bare "KIND" is
/// accepted (single-token capture); any `(` is rejected. Separator/suffix
/// behavior comes from `[[patterns.capture]]` tables, not from the tail.
fn parseCaptureTail(tail: []const u8, vocab: *const token_vocab.Vocabulary) GrammarError!KindRef {
    if (std.mem.indexOfScalar(u8, tail, '(') != null) return error.ParenthesizedCaptureParam;
    return vocabKindRef(tail, vocab) orelse error.InvalidKindName;
}

/// Parses and validates the optional `[[patterns.extent]]` table on a pattern.
/// Absent/invalid-length-0 ⇒ null (byte-identical path). Runs after captures
/// and count specs exist so field-collision checks see both lists.
fn parseExtentSpec(
    ctx: LoadCtx,
    pattern_table: Node,
    captures: []const Capture,
    count_specs: []const CountSpec,
) GrammarError!?ExtentSpec {
    const extent_list = (try ctx.r.optTableArray(pattern_table, .{ .name = "extent", .path = "patterns[].extent" })) orelse return null;
    if (extent_list.len() > 1) return error.TooManyExtentTables;
    if (extent_list.len() == 0) return null;
    const et = extent_list.at(0);

    const field_str = try ctx.r.reqString(et, .{ .name = "field", .invalid = error.InvalidExtentField }, error.InvalidExtentField);
    if (field_str.len == 0 or field_str.len > 64) return error.InvalidExtentField;
    try rejectReserved(ctx.r, field_str, error.ReservedFieldName);
    const field = try ctx.allocator.dupe(u8, field_str);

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
            const term_str = try ctx.r.reqString(et, .{ .name = "terminator", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
            if (term_str.len == 0 or term_str.len > 8) return error.InvalidExtentDelimiter;
            terminator = try ctx.allocator.dupe(u8, term_str);
        } else {
            const cap_name = try ctx.r.reqString(et, .{ .name = "terminator_capture", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
            if (cap_name.len == 0) return error.InvalidExtentDelimiter;
            var found = false;
            for (captures) |cap| {
                if (std.mem.eql(u8, cap.field_name, cap_name)) found = true;
            }
            if (!found) return error.TerminatorCaptureNotCapture;
            terminator_capture = try ctx.allocator.dupe(u8, cap_name);
        }
        var at_column: ?u16 = null;
        if (has_at_column) {
            const col = (try ctx.r.optInt(et, .{ .name = "at_column", .invalid = error.InvalidExtentAtColumn }, 0, 65535)).?;
            at_column = std.math.cast(u16, col) orelse return error.InvalidExtentAtColumn;
        }
        break :blk .{ .terminator = .{
            .terminator = terminator,
            .capture = terminator_capture,
            .at_column = at_column,
        } };
    } else blk: {
        const open_str = try ctx.r.reqString(et, .{ .name = "open", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
        const close_str = try ctx.r.reqString(et, .{ .name = "close", .invalid = error.InvalidExtentDelimiter }, error.InvalidExtentDelimiter);
        if (open_str.len == 0 or open_str.len > 8) return error.InvalidExtentDelimiter;
        if (close_str.len == 0 or close_str.len > 8) return error.InvalidExtentDelimiter;
        break :blk .{ .balanced = .{
            .open = try ctx.allocator.dupe(u8, open_str),
            .close = try ctx.allocator.dupe(u8, close_str),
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
    ctx: LoadCtx,
    pattern_table: Node,
    captures: []const Capture,
    extent: ?ExtentSpec,
) GrammarError!?EmbedSpec {
    const embed_list = (try ctx.r.optTableArray(pattern_table, .{ .name = "embed", .path = "patterns[].embed" })) orelse return null;
    if (embed_list.len() > 1) return error.DuplicateEmbedTable;
    if (embed_list.len() == 0) return null;
    if (extent == null) return error.EmbedWithoutExtent;
    const et = embed_list.at(0);

    const label = if (try ctx.r.optString(et, .{ .name = "label", .path = "patterns[].embed.label" })) |name| blk: {
        var found = false;
        for (captures) |cap| {
            if (std.mem.eql(u8, cap.field_name, name)) found = true;
        }
        if (!found) return error.EmbedLabelNotCapture;
        break :blk try ctx.allocator.dupe(u8, name);
    } else null;

    const from = if (try ctx.r.optString(et, .{ .name = "from", .path = "patterns[].embed.from" })) |value| blk: {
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
pub fn parseSequenceElementV(raw: []const u8, position: usize, allocator: std.mem.Allocator, vocab: *const token_vocab.Vocabulary) GrammarError!SequenceElementResult {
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
    {
        for (vocab.kinds, 0..) |def, id| {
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

/// The grammar's resolved token vocabulary: the `c_family` Preset when
/// `[tokens]` is absent, otherwise the declared section resolved over its
/// `extends` base (no base when `extends` is absent).
fn loadTokens(ctx: LoadCtx, root: Node, keyword_table: []const []const u8) GrammarError!token_vocab.Vocabulary {
    const tokens_node = (try ctx.r.optTable(root, rowKey(schema.root, "tokens"))) orelse {
        return token_vocab.loadPreset(ctx.allocator, "c_family", ctx.diag());
    };
    const declared = try token_vocab.parseTokensSection(ctx, tokens_node);
    var preset: ?token_vocab.Vocabulary = null;
    if (declared.preset_name) |name| preset = try token_vocab.loadPreset(ctx.allocator, name, ctx.diag());
    return token_vocab.resolveVocabulary(ctx.allocator, if (preset) |*p| p else null, declared, keyword_table, ctx.diag());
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
    const ctx = LoadCtx.init(diag, allocator);
    var doc = try toml_access.parseDocument(allocator, source);
    defer doc.deinit();

    const root = ctx.enter(schema.root, Node.wrap(doc.root));

    const language = try parseLanguageSection(ctx, root);
    const keyword_table = try parseKeywordsSection(ctx, root);
    const tokens_vocab = try loadTokens(ctx, root, keyword_table);
    const patterns = try parsePatternsSection(ctx, root, &tokens_vocab);
    const blocks = try parseBlocksSection(ctx, root);
    const comments = try parseCommentsSection(ctx, root);

    return Grammar{
        .language = language.name,
        .keyword_table = keyword_table,
        .patterns = patterns,
        .blocks = blocks,
        .weights = try parseWeightsSection(ctx, root),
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

fn parseLanguageSection(ctx: LoadCtx, root: Node) GrammarError!LanguageSection {
    const lang_table = if (try ctx.r.optTable(root, rowKey(schema.root, "language"))) |lt| ctx.enter(schema.language, lt) else null;
    const language_name: ?[]const u8 = if (lang_table) |lt| blk: {
        if (try ctx.r.optString(lt, rowKey(schema.language, "name"))) |name_val| {
            if (std.mem.trim(u8, name_val, " \t\r\n").len == 0) return error.EmptyLanguageName;
            break :blk try ctx.allocator.dupe(u8, name_val);
        }
        break :blk null;
    } else null;

    const extensions = blk: {
        if (lang_table) |lt| {
            if (try ctx.r.optStringArray(lt, rowKey(schema.language, "extensions"), ctx.allocator)) |items| {
                defer ctx.allocator.free(items);
                var exts: std.ArrayList([]const u8) = .empty;
                for (items) |item| {
                    if (item.len == 0) return error.InvalidExtensionsList;
                    try exts.append(ctx.allocator, try ctx.allocator.dupe(u8, item));
                }
                break :blk try exts.toOwnedSlice(ctx.allocator);
            }
        }
        break :blk &.{};
    };
    const prose_role = if (lang_table) |lt| blk: {
        const role = try ctx.r.optString(lt, rowKey(schema.language, "role"));
        if (role) |value| {
            if (std.mem.eql(u8, value, "prose")) break :blk true;
            return error.InvalidLanguageRole;
        }
        break :blk false;
    } else false;
    return .{ .name = language_name, .extensions = extensions, .prose_role = prose_role };
}

fn parseKeywordsSection(ctx: LoadCtx, root: Node) GrammarError![]const []const u8 {
    var all_keywords: std.ArrayList([]const u8) = .empty;

    const keywords_key = rowKey(schema.root, "keywords");
    if (try ctx.r.optTable(root, keywords_key)) |keywords_node| {
        const kw_table = ctx.enter(schema.keywords, keywords_node);
        var kw_it = try ctx.r.tableEntries(kw_table, keywords_key);
        while (kw_it.next()) |entry| {
            var path_buf: [128]u8 = undefined;
            const kw_path = std.fmt.bufPrint(&path_buf, schema.keywords.open_keys.?.path_prefix ++ "{s}", .{entry.key}) catch "[keywords]";
            const items = (try ctx.r.optStringArray(kw_table, .{ .name = entry.key, .path = kw_path }, ctx.allocator)).?;
            defer ctx.allocator.free(items);
            for (items) |item| {
                const kw = try ctx.allocator.dupe(u8, item);
                try all_keywords.append(ctx.allocator, kw);
            }
        }
    }
    return all_keywords.toOwnedSlice(ctx.allocator);
}

fn parsePatternsSection(
    ctx: LoadCtx,
    root: Node,
    tokens_vocab: *const token_vocab.Vocabulary,
) GrammarError![]const Pattern {
    const patterns_list = try ctx.r.reqTableArray(root, rowKey(schema.root, "patterns"), error.MissingPatterns);
    var patterns: std.ArrayList(Pattern) = .empty;

    for (0..patterns_list.len()) |pattern_idx| {
        try patterns.append(ctx.allocator, try parsePattern(ctx, patterns_list.at(pattern_idx), tokens_vocab));
    }
    return try patterns.toOwnedSlice(ctx.allocator);
}

fn parsePattern(
    ctx: LoadCtx,
    pattern_table: Node,
    tokens_vocab: *const token_vocab.Vocabulary,
) GrammarError!Pattern {
    const type_name = if (try ctx.r.optString(pattern_table, .{ .name = "type", .path = "patterns[].type" })) |t|
        try ctx.allocator.dupe(u8, t)
    else
        return error.MissingPatterns;

    const seq_key: toml_access.Key = .{ .name = "sequence", .path = "patterns[].sequence" };
    const seq_val = (try ctx.r.optArrayExpecting(pattern_table, seq_key, .string_array)) orelse return error.EmptyPatternSequence;
    if (seq_val.len() == 0) return error.EmptyPatternSequence;

    var matchers: std.ArrayList(SequenceElement) = .empty;
    var captures: std.ArrayList(Capture) = .empty;

    for (0..seq_val.len()) |idx| {
        const item = try ctx.r.stringItemOf(seq_val.at(idx), seq_key);
        const result = try parseSequenceElementV(item, idx, ctx.allocator, tokens_vocab);
        try matchers.append(ctx.allocator, result.element);
        if (result.capture) |cap| {
            try rejectReserved(ctx.r, cap.field_name, error.ReservedCaptureName);
            try captures.append(ctx.allocator, cap);
        }
    }

    // Phase B: [[patterns.capture]] tables — attach separator/suffix to a
    // field already declared bare in `sequence`.
    try applyCaptureTables(ctx, pattern_table, captures.items);

    // Phase C: [[patterns.count]] tables.
    const count_specs = try parseCountTables(ctx, pattern_table, captures.items);

    // Phase D: [[patterns.extent]] tables (validated after captures and
    // count specs exist so field collisions are caught deterministically).
    const extent_spec = try parseExtentSpec(ctx, pattern_table, captures.items, count_specs);
    const embed_spec = try parseEmbedSpec(ctx, pattern_table, captures.items, extent_spec);

    return .{
        .type_name = type_name,
        .sequence = try matchers.toOwnedSlice(ctx.allocator),
        .captures = try captures.toOwnedSlice(ctx.allocator),
        .count_specs = count_specs,
        .extent = extent_spec,
        .embed = embed_spec,
        .position = try parsePatternPosition(ctx.r, pattern_table),
        .prior = try parsePatternPrior(ctx.r, pattern_table),
        .constraints = try parsePatternConstraints(ctx, pattern_table),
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
    ctx: LoadCtx,
    pattern_table: Node,
    captures: []Capture,
) GrammarError!void {
    if (try ctx.r.optTableArray(pattern_table, .{ .name = "capture", .path = "patterns[].capture" })) |capture_val| {
        for (0..capture_val.len()) |ct_idx| {
            const ct = capture_val.at(ct_idx);
            const field = try ctx.r.reqString(ct, .{ .name = "field", .invalid = error.InvalidCaptureTable }, error.InvalidCaptureTable);
            if (field.len == 0) return error.InvalidCaptureTable;

            var found = false;
            for (captures) |*cap| {
                if (std.mem.eql(u8, cap.field_name, field)) {
                    if (cap.separator != null or cap.suffix_set != null) return error.DuplicateCaptureField;
                    const sep_has = ct.has("separator");
                    const suf_has = ct.has("suffix");
                    if (!sep_has and !suf_has) return error.InvalidCaptureTable;
                    if (try ctx.r.optString(ct, .{ .name = "separator", .invalid = error.InvalidCaptureTable })) |sep| {
                        if (sep.len == 0 or sep.len > 8) return error.InvalidCaptureTable;
                        cap.separator = try ctx.allocator.dupe(u8, sep);
                    }
                    if (try ctx.r.optString(ct, .{ .name = "suffix", .invalid = error.InvalidCaptureTable })) |suf| {
                        if (suf.len == 0 or suf.len > 8) return error.InvalidCaptureTable;
                        cap.suffix_set = try ctx.allocator.dupe(u8, suf);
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
    ctx: LoadCtx,
    pattern_table: Node,
    captures: []const Capture,
) GrammarError![]const CountSpec {
    var count_specs: std.ArrayList(CountSpec) = .empty;
    if (try ctx.r.optTableArray(pattern_table, .{ .name = "count", .path = "patterns[].count" })) |count_val| {
        if (count_val.len() > 16) return error.TooManyCountTables;
        for (0..count_val.len()) |ct_idx| {
            const ct = count_val.at(ct_idx);
            const field = try ctx.r.reqString(ct, .{ .name = "field", .invalid = error.InvalidCountTable }, error.InvalidCountTable);
            if (field.len == 0) return error.InvalidCountTable;
            try rejectReserved(ctx.r, field, error.ReservedFieldName);

            for (captures) |cap| {
                if (std.mem.eql(u8, cap.field_name, field)) return error.DuplicateCountField;
            }
            for (count_specs.items) |spec| {
                if (std.mem.eql(u8, spec.field, field)) return error.DuplicateCountField;
            }

            var open: []const u8 = "";
            var close: []const u8 = "";
            var separator: []const u8 = "";
            if (try ctx.r.optString(ct, .{ .name = "open", .invalid = error.InvalidCountTable })) |v| {
                if (v.len == 0 or v.len > 8) return error.InvalidCountTable;
                open = try ctx.allocator.dupe(u8, v);
            } else return error.InvalidCountTable;
            if (try ctx.r.optString(ct, .{ .name = "close", .invalid = error.InvalidCountTable })) |v| {
                if (v.len == 0 or v.len > 8) return error.InvalidCountTable;
                close = try ctx.allocator.dupe(u8, v);
            } else return error.InvalidCountTable;
            if (try ctx.r.optString(ct, .{ .name = "separator", .invalid = error.InvalidCountTable })) |v| {
                if (v.len == 0 or v.len > 8) return error.InvalidCountTable;
                separator = try ctx.allocator.dupe(u8, v);
            } else return error.InvalidCountTable;

            try count_specs.append(ctx.allocator, .{
                .field = try ctx.allocator.dupe(u8, field),
                .open = open,
                .close = close,
                .separator = separator,
            });
        }
    }
    return try count_specs.toOwnedSlice(ctx.allocator);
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
    ctx: LoadCtx,
    pattern_table: Node,
) GrammarError![]const Constraint {
    // Reject deprecated fields
    if (pattern_table.has("exclude")) return error.DeprecatedField;
    if (pattern_table.has("not_preceded_by")) return error.DeprecatedField;

    if (try ctx.r.optTableArray(pattern_table, .{ .name = "constraints", .path = "patterns[].constraints" })) |constraints_val| {
        var constraint_list: std.ArrayList(Constraint) = .empty;
        for (0..constraints_val.len()) |ct_idx| {
            const ct = constraints_val.at(ct_idx);
            // Parse type
            const type_str = try ctx.r.reqString(ct, .{ .name = "type", .invalid = error.InvalidConstraintType }, error.InvalidConstraintType);
            const constraint_type: ConstraintType = if (std.mem.eql(u8, type_str, "not"))
                .not
            else
                return error.InvalidConstraintType;

            // Parse depth
            const depth_val = (try ctx.r.optInt(ct, .{ .name = "depth", .invalid = error.InvalidConstraintDepth }, 0, 255)) orelse return error.InvalidConstraintDepth;
            const depth: u8 = std.math.cast(u8, depth_val) orelse return error.InvalidConstraintDepth;

            // Parse field (optional)
            const field: ?[]const u8 = if (try ctx.r.optString(ct, .{ .name = "field", .invalid = error.InvalidConstraintField })) |f|
                try ctx.allocator.dupe(u8, f)
            else
                null;

            // Validate depth/field combination
            if (depth == 0 and field == null) return error.InvalidConstraintDepth;
            if (depth > 0 and field != null) return error.InvalidConstraintField;

            // Parse values
            const values_key: toml_access.Key = .{ .name = "values", .invalid = error.InvalidConstraintValues };
            const values_val = (try ctx.r.optArray(ct, values_key)) orelse return error.InvalidConstraintValues;
            if (values_val.len() == 0) return error.InvalidConstraintValues;
            var vals: std.ArrayList([]const u8) = .empty;
            for (0..values_val.len()) |vi| {
                const item = try ctx.r.stringOf(values_val.at(vi), values_key);
                try vals.append(ctx.allocator, try ctx.allocator.dupe(u8, item));
            }

            try constraint_list.append(ctx.allocator, .{
                .type = constraint_type,
                .depth = depth,
                .field = field,
                .values = try vals.toOwnedSlice(ctx.allocator),
            });
        }
        return try constraint_list.toOwnedSlice(ctx.allocator);
    }
    return &.{};
}

fn parseBlocksSection(ctx: LoadCtx, root: Node) GrammarError!BlockConfig {
    var blocks = BlockConfig{};
    if (try ctx.r.optTable(root, rowKey(schema.root, "blocks"))) |blocks_node| {
        const blocks_table = ctx.enter(schema.blocks, blocks_node);
        if (try ctx.r.optString(blocks_table, rowKey(schema.blocks, "open"))) |v| {
            if (v.len > 0) blocks.open = try ctx.allocator.dupe(u8, v);
        }
        if (try ctx.r.optString(blocks_table, rowKey(schema.blocks, "close"))) |v| {
            if (v.len > 0) blocks.close = try ctx.allocator.dupe(u8, v);
        }
        if (try ctx.r.optBool(blocks_table, rowKey(schema.blocks, "indentation"))) |v| blocks.indentation = v;
    }
    return blocks;
}

fn parseCommentsSection(ctx: LoadCtx, root: Node) GrammarError!CommentConfig {
    var comments = CommentConfig{};
    if (try ctx.r.optTable(root, rowKey(schema.root, "comments"))) |comments_table| {
        const comments_node = ctx.enter(schema.comments, comments_table);
        // Explicit [comments] section exists, so we start with empty config
        // (overrides defaults)
        comments = .{
            .line_prefixes = &.{}, // Will be set below if line key exists
            .block_open = null, // Will be set below if block keys exist
            .block_close = null, // Will be set below if block keys exist
        };

        // Parse line comment prefixes
        const line_key = rowKey(schema.comments, "line");
        if (try ctx.r.optArray(comments_node, line_key)) |line_val| {
            if (line_val.len() > 16) return error.TooManyLinePrefixes;

            var line_prefixes: std.ArrayList([]const u8) = .empty;
            for (0..line_val.len()) |i| {
                const prefix = try ctx.r.stringOf(line_val.at(i), line_key);
                if (prefix.len == 0) continue; // Skip empty entries
                if (prefix.len > 8) return error.CommentPrefixTooLong;
                try line_prefixes.append(ctx.allocator, try ctx.allocator.dupe(u8, prefix));
            }
            comments.line_prefixes = try line_prefixes.toOwnedSlice(ctx.allocator);
        }
        // else: no line key -> line_prefixes stays empty (already set above)

        // Parse block comment delimiters
        const open_key = rowKey(schema.comments, "block_open");
        const close_key = rowKey(schema.comments, "block_close");
        const has_open = comments_node.has(open_key.name);
        const has_close = comments_node.has(close_key.name);

        if (has_open and !has_close) return error.UnpairedBlockDelimiter;
        if (!has_open and has_close) return error.UnpairedBlockDelimiter;

        if (has_open and has_close) {
            const open = try ctx.r.reqString(comments_node, open_key, error.InvalidCommentBlockType);
            const close = try ctx.r.reqString(comments_node, close_key, error.InvalidCommentBlockType);

            if (open.len == 0 and close.len == 0) {
                // Both empty strings -> treat as absent (already null)
            } else {
                if (open.len == 0 or close.len == 0) {
                    // Only one is empty -> treat as absent pair (already null)
                } else {
                    if (open.len > 8) return error.BlockDelimiterTooLong;
                    if (close.len > 8) return error.BlockDelimiterTooLong;

                    comments.block_open = try ctx.allocator.dupe(u8, open);
                    comments.block_close = try ctx.allocator.dupe(u8, close);
                }
            }
        }
        // else: no block keys -> null (already set above)
    }
    // else: no [comments] section -> use default CommentConfig{}
    return comments;
}

fn parseWeightsSection(ctx: LoadCtx, root: Node) GrammarError!EvidenceWeights {
    const r = ctx.r;
    var w = EvidenceWeights{};
    if (try r.optTable(root, rowKey(schema.root, "weights"))) |weights_node| {
        const wn = ctx.enter(schema.weights, weights_node);
        if (try r.optNumber(wn, rowKey(schema.weights, "keyword"))) |val| {
            if (val < 0.0) return error.InvalidWeightValue;
            w.keyword = val;
        }
        if (try r.optNumber(wn, rowKey(schema.weights, "identifier"))) |val| {
            if (val < 0.0) return error.InvalidWeightValue;
            w.identifier = val;
        }
        if (try r.optNumber(wn, rowKey(schema.weights, "symbol"))) |val| {
            if (val < 0.0) return error.InvalidWeightValue;
            w.symbol = val;
        }
        if (try r.optNumber(wn, rowKey(schema.weights, "block"))) |val| {
            if (val < 0.0) return error.InvalidWeightValue;
            w.block = val;
        }
        if (try r.optNumber(wn, rowKey(schema.weights, "relaxed_keyword"))) |val| {
            if (val < 0.0) return error.InvalidWeightValue;
            w.relaxed_keyword = val;
        }
    }
    return w;
}
