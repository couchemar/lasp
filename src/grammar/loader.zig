const brackets_mod = @import("brackets.zig");
const load_ctx = @import("load_ctx.zig");
const presets = @import("presets.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");
const Node = toml_access.Node;
const Reader = toml_access.Reader;
pub const LoadCtx = load_ctx.LoadCtx;
/// The `Key` of the Schema_Table row `name` in `table` (compile error for
/// an unknown name).
fn rowKey(comptime table: schema.Table, comptime name: []const u8) toml_access.Key {
    return comptime LoadCtx.key(schema.get(table, name));
}
/// The `GrammarError` the Schema_Table row `name` in `table` raises when
/// it is absent (its `missing` variant).
fn rowMissing(comptime table: schema.Table, comptime name: []const u8) GrammarError {
    return comptime @field(GrammarError, schema.get(table, name).missing);
}
/// True when `node` states the key of the Schema_Table row `name` in `table`.
fn hasRow(node: Node, comptime table: schema.Table, comptime name: []const u8) bool {
    return node.has(comptime schema.get(table, name).name);
}
pub const Diagnostic = toml_access.Diagnostic;
const token_vocab = @import("token_vocab.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const utf8 = @import("../utf8.zig");
const TokenKind = tokenizer.TokenKind;
const Token = tokenizer.Token;

// --- Data Types ---

pub const EvidenceWeights = struct {
    keyword: f32 = schema.defaultScalar(f32, schema.weights, "keyword"),
    identifier: f32 = schema.defaultScalar(f32, schema.weights, "identifier"),
    symbol: f32 = schema.defaultScalar(f32, schema.weights, "symbol"),
    relaxed_keyword: f32 = schema.defaultScalar(f32, schema.weights, "relaxed_keyword"),
};

pub const Grammar = struct {
    language: ?[]const u8,
    keyword_table: []const []const u8,
    patterns: []const Pattern,
    blocks: BlockConfig,
    weights: EvidenceWeights = .{},
    /// Optional explicit confidence floor from [weights] min_confidence.
    /// null means "use derived floor" (task 3.4 computes per-pattern).
    min_confidence: ?f32 = null,
    comments: CommentConfig,
    /// The resolved token vocabulary every grammar tokenizes with (the
    /// `c_family` Preset when `[tokens]` is absent).
    tokens: token_vocab.Vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} },
    /// Named bracket pairs (Preset `[brackets]` when the section is absent).
    brackets: []const types.BracketPair = &.{},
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
    prior: f32 = schema.defaultScalar(f32, schema.patterns, "prior"),
    /// Derived confidence floor (task 3.4): min(cap, c_min * prior), or cap.
    /// Computed post-load; not part of pattern equivalence.
    derived_floor: f32 = schema.confidence_floor_cap,
    count_specs: []const CountSpec = &.{},
    extent: ?ExtentSpec = null,
    embed: ?EmbedSpec = null,
    comment_runs: []const CommentRunSpec = &.{},

    /// Fields the equivalence view of `types.deepEqlIn` skips (the
    /// pattern-equivalence rule of region discovery): labels and selection hints that do not change which
    /// tokens a pattern describes. `captures` repeats the capture modifiers
    /// each matcher already carries.
    pub const eql_equivalence_ignore = .{ "type_name", "captures", "position", "constraints", "prior", "derived_floor", "embed", "comment_runs" };
};

/// Kind axis: a resolved reference, not a per-kind variant. The fixed default Kind_Table
/// is wrapped here; a later grammar-defined-token-kinds feature swaps the table source.
pub const KindRef = union(enum) {
    any,
    one: TokenKind,
    punctuation,
    id: usize,
    /// A named comment kind: matches a `comment` token with this `kind_id`.
    comment_kind: usize,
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

/// True when a matcher is a keyword literal that the engine can also match
/// relaxed against an identifier token of the same text. This is the single
/// predicate shared by the compiler's relaxed fallback and the undeclared-keyword
/// lint.
pub fn relaxable(kind: KindRef, text: TextConstraint) bool {
    return kind == .one and kind.one == .keyword and text == .exact;
}
pub const Capture = struct {
    field_name: []const u8,
    position: usize,
    separator: ?[]const u8 = null,
    suffix_set: ?[]const u8 = null,

    /// The equivalence view skips the capture's name (pattern-equivalence rule): the same
    /// tokens with another field name describe the same construct.
    pub const eql_equivalence_ignore = .{"field_name"};
};

/// A [[patterns.count]] table: counts top-level `separator` tokens between a
/// balanced `open`/`close` pair that follows the matched region, emitting the
/// count as an integer field named `field`.
pub const CountSpec = struct {
    field: []const u8,
    open: []const u8,
    close: []const u8,
    separator: []const u8,
    /// Resolved nesting pair set (own pair excluded). Empty = own pair only.
    nest: []const types.BracketPair = &.{},
};

/// A [[patterns.leading_comment]] table: attaches the run of comments of kind
/// `kind` that ends on the line above a match as the string field `field`,
/// the lines joined with `join`. `kind_id` and `prefixes` are resolved from
/// `[comments.kinds]` after the comments section is parsed.
pub const CommentRunSpec = struct {
    field: []const u8,
    kind: []const u8,
    join: []const u8,
    kind_id: usize = 0,
    prefixes: []const []const u8 = &.{},
};

/// A [[patterns.extent]] table mode: balanced `open`/`close` pair scanning or a
/// `terminator` token (optionally constrained to a column).
pub const ExtentMode = union(enum) {
    balanced: struct {
        open: []const u8,
        close: []const u8,
        /// Resolved nesting pair set (own pair excluded). Empty = own pair only.
        nest: []const types.BracketPair = &.{},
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
    from: EmbedFrom = schema.defaultEnum(EmbedFrom, schema.patterns_embed, "from"),
};

pub const BlockConfig = struct {
    open: ?[]const u8 = null,
    close: ?[]const u8 = null,
};

pub const CommentConfig = types.CommentConfig;
pub const CommentKind = types.CommentKind;
pub const GrammarError = types.GrammarError;

/// The punctuation rule: a quoted literal is punctuation when the grammar's
/// own vocabulary tokenizes it as exactly one token that spans the whole
/// literal and whose class is operator, symbol or delimiter. No character
/// table: the literal's script and length do not matter.
fn isPunctuation(s: []const u8, vocab: *const token_vocab.Vocabulary, allocator: std.mem.Allocator) GrammarError!bool {
    const toks = try token_vocab.tokenize(s, vocab, null, CommentConfig.none, allocator, null);
    defer allocator.free(toks);
    if (toks.len != 1 or toks[0].start != 0 or toks[0].end != s.len) return false;
    return switch (toks[0].kind) {
        .operator, .symbol, .delimiter => true,
        else => false,
    };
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
/// resolved [tokens] vocabulary, then the `[comments.kinds]` names
/// (`comment_kinds[i]` is kind id `i + 1`). Unknown name → null.
fn vocabKindRef(name: []const u8, vocab: *const token_vocab.Vocabulary, comment_kinds: []const []const u8) ?KindRef {
    if (resolveKind(name)) |r| return r;
    for (vocab.kinds, 0..) |def, id| {
        if (std.mem.eql(u8, def.name, name)) return .{ .id = id };
    }
    for (comment_kinds, 0..) |ck, i| {
        if (std.mem.eql(u8, ck, name)) return .{ .comment_kind = i + 1 };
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
        .comment => if (tok.kind_id > 0 and tok.kind_id <= grammar.comments.kinds.len)
            grammar.comments.kinds[tok.kind_id - 1].name
        else
            tokenizer.tokenKindName(tok.kind),
        .newline, .indent, .keyword => tokenizer.tokenKindName(tok.kind),
        else => vocabKindName(grammar, tok.kind_id),
    };
}

/// Parses the tail of a $field:KIND sequence element: only bare "KIND" is
/// accepted (single-token capture); any `(` is rejected. Separator/suffix
/// behavior comes from `[[patterns.capture]]` tables, not from the tail.
fn parseCaptureTail(tail: []const u8, vocab: *const token_vocab.Vocabulary, comment_kinds: []const []const u8) GrammarError!KindRef {
    if (std.mem.indexOfScalar(u8, tail, '(') != null) return error.ParenthesizedCaptureParam;
    return vocabKindRef(tail, vocab, comment_kinds) orelse error.InvalidKindName;
}

const ExtentKeys = struct { open: bool, close: bool, terminator: bool, terminator_capture: bool, at_column: bool };
const ExtentKind = enum { balanced, terminator, terminator_capture };

/// The mode matrix: pure; picks the extent mode from the keys present, applying
/// the six conflict and completeness rules in order.
fn extentKind(keys: ExtentKeys) GrammarError!ExtentKind {
    if (keys.terminator_capture and (keys.terminator or keys.open or keys.close)) return error.TerminatorCaptureConflict;
    if (keys.terminator and (keys.open or keys.close)) return error.ExtentModeConflict;
    if (!keys.open and !keys.close and !keys.terminator and !keys.terminator_capture) return error.ExtentNoMode;
    if (keys.open != keys.close) return error.ExtentIncompleteBalanced;
    if (keys.at_column and !keys.terminator and !keys.terminator_capture) return error.ExtentAtColumnWithoutTerminator;
    if (keys.terminator) return .terminator;
    if (keys.terminator_capture) return .terminator_capture;
    return .balanced;
}

fn terminatorMode(ctx: LoadCtx, et: Node, claims: FieldClaims, kind: ExtentKind, at_column: bool) GrammarError!ExtentMode {
    var terminator: []const u8 = "";
    var terminator_capture: ?[]const u8 = null;
    if (kind == .terminator) {
        terminator = try readDelimiter(ctx, et, schema.patterns_extent, "terminator");
    } else {
        const cap_name = try ctx.r.reqString(et, comptime rowKey(schema.patterns_extent, "terminator_capture"), error.InvalidExtentDelimiter);
        if (cap_name.len == 0) return error.InvalidExtentDelimiter;
        if (findCapture(claims.captures, cap_name) == null) return error.TerminatorCaptureNotCapture;
        terminator_capture = try ctx.allocator.dupe(u8, cap_name);
    }
    var at_col: ?u16 = null;
    if (at_column) {
        const col = (try ctx.r.optInt(et, comptime rowKey(schema.patterns_extent, "at_column"), 0, 65535)).?;
        at_col = std.math.cast(u16, col) orelse return error.InvalidExtentAtColumn;
    }
    return .{ .terminator = .{
        .terminator = terminator,
        .capture = terminator_capture,
        .at_column = at_col,
    } };
}

fn balancedMode(ctx: LoadCtx, et: Node, brackets: []const types.BracketPair, nest_spec: brackets_mod.NestSpec) GrammarError!ExtentMode {
    const open_delim = try readDelimiter(ctx, et, schema.patterns_extent, "open");
    const close_delim = try readDelimiter(ctx, et, schema.patterns_extent, "close");
    const nest = try brackets_mod.resolveNest(ctx, brackets, open_delim, close_delim, nest_spec);
    return .{ .balanced = .{
        .open = open_delim,
        .close = close_delim,
        .nest = nest,
    } };
}

/// Parses and validates the optional `[[patterns.extent]]` table on a pattern.
/// Absent/invalid-length-0 ⇒ null (byte-identical path). Runs after captures
/// and count specs exist so field-collision checks see both lists.
fn parseExtentSpec(
    ctx: LoadCtx,
    pattern_table: Node,
    claims: FieldClaims,
    brackets: []const types.BracketPair,
) GrammarError!?ExtentSpec {
    const extent_list = (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "extent"))) orelse return null;
    if (extent_list.len() > 1) return error.TooManyExtentTables;
    if (extent_list.len() == 0) return null;
    const et = ctx.enter(schema.patterns_extent, extent_list.at(0));

    const field_row = comptime schema.get(schema.patterns_extent, "field");
    const field_str = try ctx.r.reqString(et, comptime rowKey(schema.patterns_extent, "field"), @field(GrammarError, field_row.missing));
    try checkBounded(field_str, 64, error.InvalidExtentField);
    try rejectReserved(ctx.r, field_str, error.ReservedFieldName);
    const field = try ctx.allocator.dupe(u8, field_str);

    const keys: ExtentKeys = .{
        .open = hasRow(et, schema.patterns_extent, "open"),
        .close = hasRow(et, schema.patterns_extent, "close"),
        .terminator = hasRow(et, schema.patterns_extent, "terminator"),
        .terminator_capture = hasRow(et, schema.patterns_extent, "terminator_capture"),
        .at_column = hasRow(et, schema.patterns_extent, "at_column"),
    };
    const kind = try extentKind(keys);

    const nest_spec = try brackets_mod.readNest(ctx, et, schema.patterns_extent);
    switch (nest_spec) {
        .none => {},
        else => if (kind != .balanced) return error.ExtentNestWithoutBalanced,
    }

    const mode: ExtentMode = switch (kind) {
        .balanced => try balancedMode(ctx, et, brackets, nest_spec),
        .terminator, .terminator_capture => try terminatorMode(ctx, et, claims, kind, keys.at_column),
    };

    try claimField(.{ .captures = claims.captures, .counts = claims.counts }, field, error.DuplicateExtentField);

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
    const embed_list = (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "embed"))) orelse return null;
    if (embed_list.len() > 1) return error.DuplicateEmbedTable;
    if (embed_list.len() == 0) return null;
    if (extent == null) return error.EmbedWithoutExtent;
    const et = ctx.enter(schema.patterns_embed, embed_list.at(0));

    const label = if (try ctx.read(?[]const u8, et, schema.patterns_embed, "label")) |name| blk: {
        if (findCapture(captures, name) == null) return error.EmbedLabelNotCapture;
        break :blk try ctx.allocator.dupe(u8, name);
    } else null;

    const from_text = (try ctx.read(?[]const u8, et, schema.patterns_embed, "from")).?;
    try ctx.requireAscii(schema.patterns_embed, "from", from_text);
    const from = std.meta.stringToEnum(EmbedFrom, from_text) orelse return error.InvalidEmbedFrom;

    return .{ .label = label, .from = from };
}

const SequenceElementResult = struct {
    element: SequenceElement,
    capture: ?Capture,
};

/// Parses a single pattern sequence string into a SequenceElement.
/// Handles trailing `?` suffix for optional elements. The grammar's
/// `[comments.kinds]` names are a second source of kind references
/// (`comment_kinds[i]` is kind id `i + 1`); `&.{}` for none.
pub fn parseSequenceElementK(raw: []const u8, position: usize, allocator: std.mem.Allocator, vocab: *const token_vocab.Vocabulary, comment_kinds: []const []const u8) GrammarError!SequenceElementResult {
    // Check for trailing `?` suffix (optional element)
    var s = raw;
    var optional = false;
    if (s.len > 1 and s[s.len - 1] == '?') {
        optional = true;
        s = s[0 .. s.len - 1];
    }

    // Capture: $field:KIND — kind resolved via vocabKindRef.
    if (s.len > 0 and s[0] == '$') {
        // The field name: the shared name rule, ended by `:`.
        const colon_idx = 1 + utf8.nameLen(s[1..], ":");
        if (colon_idx >= s.len or s[colon_idx] != ':') return error.InvalidCaptureFormat;
        if (colon_idx < 2) return error.InvalidCaptureFormat; // need at least $x
        const field_name = try allocator.dupe(u8, s[1..colon_idx]);
        const tail = s[colon_idx + 1 ..];
        const kind = try parseCaptureTail(tail, vocab, comment_kinds);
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
        for (comment_kinds, 0..) |name, i| {
            if (std.mem.eql(u8, s, name)) {
                return .{ .element = .{ .matcher = .{ .kind = .{ .comment_kind = i + 1 } }, .is_optional = optional }, .capture = null };
            }
        }
    }
    // EXACT KIND matching (Name:KIND) — not starting with '$'
    if (s[0] != '$') {
        const colon_idx = utf8.nameLen(s, ":");
        if (colon_idx < s.len and s[colon_idx] == ':') {
            if (colon_idx > 0) {
                const kind_name = s[colon_idx + 1 ..];
                if (kind_name.len == 0) return error.InvalidKindName;
                const kind = vocabKindRef(kind_name, vocab, comment_kinds) orelse return error.InvalidKindName;
                const exact_text = try allocator.dupe(u8, s[0..colon_idx]);
                return .{ .element = .{ .matcher = .{ .kind = kind, .text = .{ .exact = exact_text } }, .is_optional = optional }, .capture = null };
            }
        }
    }
    // Punctuation literal: one operator, symbol or delimiter token of the vocabulary.
    if (try isPunctuation(s, vocab, allocator)) {
        return .{ .element = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = try allocator.dupe(u8, s) } }, .is_optional = optional }, .capture = null };
    }
    // Keyword literal
    return .{ .element = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = try allocator.dupe(u8, s) } }, .is_optional = optional }, .capture = null };
}

/// The grammar's resolved token vocabulary: the `c_family` Preset when
/// `[tokens]` is absent, otherwise the declared section resolved over its
/// `extends` base (no base when `extends` is absent).
fn loadTokens(ctx: LoadCtx, root: Node, keyword_table: []const []const u8, preset_cache: *PresetCache) GrammarError!token_vocab.Vocabulary {
    comptime std.debug.assert(sectionMerge("tokens") == .extend);
    const tokens_node = (try ctx.r.optTable(root, rowKey(schema.root, "tokens"))) orelse {
        return (try preset_cache.get(presets.default_name)).vocabulary;
    };
    const declared = try token_vocab.parseTokensSection(ctx, tokens_node);
    var preset: ?token_vocab.Vocabulary = null;
    if (declared.preset_name) |name| {
        if (presets.find(name) == null) {
            ctx.diag().setNote("[tokens]");
            ctx.diag().set(name, .table, 0, 0);
            return error.UnknownPreset;
        }
        preset = (try preset_cache.get(name)).vocabulary;
    }
    return token_vocab.resolveVocabulary(ctx.allocator, if (preset) |*p| p else null, declared, keyword_table, ctx.diag());
}

/// The merge rule a root section row declares.
fn sectionMerge(comptime id: []const u8) schema.Merge {
    return schema.get(schema.root, id).merge;
}

/// Every row whose merge is not `override` has one implementation, named here
/// (`<table id>.<row name>`). A new such row with no entry fails the build.
const merge_implementations = [_][]const u8{ "root.tokens", "root.brackets", "root.comments" };

comptime {
    for (schema.tables) |table| {
        for (table.keys) |row| {
            if (row.merge != .override) {
                const id = std.fmt.comptimePrint("{s}.{s}", .{ table.id, row.name });
                var implemented = false;
                for (merge_implementations) |known| {
                    if (std.mem.eql(u8, known, id)) implemented = true;
                }
                if (!implemented) @compileError("grammar schema: merge rule of " ++ id ++ " has no implementation");
            }
        }
    }
}

/// Parses a TOML grammar file from bytes into a Grammar struct.
/// All allocations use the provided arena allocator.
/// The TOML Document's internal arena is freed before returning;
/// all strings are duped into the caller's allocator.
/// Fills `diag` when the error is `WrongValueType`.
pub fn parseGrammarDiag(source: []const u8, allocator: std.mem.Allocator, diag: *Diagnostic) GrammarError!Grammar {
    var preset_parses: usize = 0;
    return parseGrammarCounting(source, allocator, diag, &preset_parses);
}
/// Same as `parseGrammarDiag`, and sets `preset_parses` to the number of
/// Presets the load parsed (a grammar that states every section itself parses none).
pub fn parseGrammarCounting(source: []const u8, allocator: std.mem.Allocator, diag: *Diagnostic, preset_parses: *usize) GrammarError!Grammar {
    const ctx = LoadCtx.init(diag, allocator);
    var doc = try toml_access.parseDocument(allocator, source);
    defer doc.deinit();

    const root = ctx.enter(schema.root, Node.wrap(doc.root));

    // The Presets of this load, each parsed at most once, on first use.
    var preset = PresetCache{ .ctx = ctx };
    defer preset_parses.* = preset.parses;

    const language = try parseLanguageSection(ctx, root);
    const keyword_table = try parseKeywordsSection(ctx, root);
    const tokens_vocab = try loadTokens(ctx, root, keyword_table, &preset);
    const brackets = try brackets_mod.resolve(ctx, root, &preset);
    const comment_kinds = commentKindNames(ctx, root);
    const parsed_patterns = try parsePatternsSection(ctx, root, &tokens_vocab, comment_kinds, brackets);
    const blocks = try parseBlocksSection(ctx, root);
    const comments = try parseCommentsSection(ctx, root, &tokens_vocab, &preset);
    const weights_section = try parseWeightsSection(ctx, root);
    const patterns = try resolveLeadingKinds(ctx.allocator, parsed_patterns, comments);

    return Grammar{
        .language = language.name,
        .keyword_table = keyword_table,
        .patterns = patterns,
        .blocks = blocks,
        .weights = weights_section.weights,
        .min_confidence = weights_section.min_confidence,
        .comments = comments,
        .tokens = tokens_vocab,
        .extensions = language.extensions,
        .prose_role = language.prose_role,
        .brackets = brackets,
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
        if (try ctx.read(?[]const u8, lt, schema.language, "name")) |name_val| {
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
        break :blk schema.defaultStrings(schema.language, "extensions");
    };
    const prose_role = if (lang_table) |lt| blk: {
        const role = try ctx.read(?[]const u8, lt, schema.language, "role");
        if (role) |value| {
            try ctx.requireAscii(schema.language, "role", value);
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
    comment_kinds: []const []const u8,
    brackets: []const types.BracketPair,
) GrammarError![]const Pattern {
    const patterns_list = try ctx.r.reqTableArray(root, rowKey(schema.root, "patterns"), rowMissing(schema.root, "patterns"));
    var patterns: std.ArrayList(Pattern) = .empty;

    for (0..patterns_list.len()) |pattern_idx| {
        try patterns.append(ctx.allocator, try parsePattern(ctx, patterns_list.at(pattern_idx), tokens_vocab, comment_kinds, brackets));
    }
    return try patterns.toOwnedSlice(ctx.allocator);
}

/// The keys of `[comments.kinds]` in table order (kind id = index + 1), read
/// without raising: an ill-shaped table yields none and the full parse of
/// `[comments]` reports it later, in its original place. Patterns are parsed
/// before `[comments]`, so references to a kind need the names first.
fn commentKindNames(ctx: LoadCtx, root: Node) []const []const u8 {
    const comments_table = (ctx.r.optTable(root, rowKey(schema.root, "comments")) catch return &.{}) orelse return &.{};
    const kinds_key = rowKey(schema.comments, "kinds");
    const kinds_table = (ctx.r.optTable(comments_table, kinds_key) catch return &.{}) orelse return &.{};
    var names: std.ArrayList([]const u8) = .empty;
    var it = ctx.r.tableEntries(kinds_table, kinds_key) catch return &.{};
    while (it.next()) |entry| {
        names.append(ctx.allocator, ctx.allocator.dupe(u8, entry.key) catch return &.{}) catch return &.{};
    }
    return names.items;
}

fn parsePattern(
    ctx: LoadCtx,
    pattern_table_in: Node,
    tokens_vocab: *const token_vocab.Vocabulary,
    comment_kinds: []const []const u8,
    brackets: []const types.BracketPair,
) GrammarError!Pattern {
    const pattern_table = ctx.enter(schema.patterns, pattern_table_in);
    const type_name = if (try ctx.r.optString(pattern_table, rowKey(schema.patterns, "type"))) |t|
        try ctx.allocator.dupe(u8, t)
    else
        return rowMissing(schema.patterns, "type");

    const seq_key = rowKey(schema.patterns, "sequence");
    const seq_val = (try ctx.r.optArrayExpecting(pattern_table, seq_key, .string_array)) orelse return rowMissing(schema.patterns, "sequence");
    if (seq_val.len() == 0) return rowMissing(schema.patterns, "sequence");

    var matchers: std.ArrayList(SequenceElement) = .empty;
    var captures: std.ArrayList(Capture) = .empty;

    for (0..seq_val.len()) |idx| {
        const item = try ctx.r.stringItemOf(seq_val.at(idx), seq_key);
        const result = try parseSequenceElementK(item, idx, ctx.allocator, tokens_vocab, comment_kinds);
        try matchers.append(ctx.allocator, result.element);
        if (result.capture) |cap| {
            try rejectReserved(ctx.r, cap.field_name, error.ReservedCaptureName);
            try captures.append(ctx.allocator, cap);
        }
    }

    // Phase B: [[patterns.capture]] tables — attach separator/suffix to a
    // field already declared bare in `sequence`.
    try applyCaptureTables(ctx, pattern_table, captures.items);

    const base_claims: FieldClaims = .{ .captures = captures.items };

    // Phase C: [[patterns.count]] tables.
    const count_specs = try parseCountTables(ctx, pattern_table, base_claims, brackets);

    // Phase D: [[patterns.extent]] tables (validated after captures and
    // count specs exist so field collisions are caught deterministically).
    const extent_spec = try parseExtentSpec(ctx, pattern_table, .{ .captures = captures.items, .counts = count_specs }, brackets);
    const embed_spec = try parseEmbedSpec(ctx, pattern_table, captures.items, extent_spec);

    // Phase E: [[patterns.leading_comment]] tables (after every other field
    // source, so collisions with captures, counts and the extent are all visible).
    const comment_runs = try parseLeadingComments(ctx, pattern_table, .{ .captures = captures.items, .counts = count_specs, .extent = extent_spec });

    return .{
        .comment_runs = comment_runs,
        .type_name = type_name,
        .sequence = try matchers.toOwnedSlice(ctx.allocator),
        .captures = try captures.toOwnedSlice(ctx.allocator),
        .count_specs = count_specs,
        .extent = extent_spec,
        .embed = embed_spec,
        .position = try parsePatternPosition(ctx, pattern_table),
        .prior = try parsePatternPrior(ctx, pattern_table),
        .constraints = try parsePatternConstraints(ctx, pattern_table),
    };
}

const max_delimiter_bytes = 8;

/// The one length rule: 1 to `max` bytes, else `err`.
fn checkBounded(text: []const u8, max: usize, err: GrammarError) GrammarError!void {
    if (text.len == 0 or text.len > max) return err;
}

/// A required string row of `table`, 1 to `max_delimiter_bytes` bytes, copied into the load allocator.
/// The error (wrong type, absent, empty, too long) is the row's `err`.
fn readDelimiter(ctx: LoadCtx, node: Node, comptime table: schema.Table, comptime row_name: []const u8) GrammarError![]const u8 {
    const row = comptime schema.get(table, row_name);
    comptime std.debug.assert(row.missing.len == 0 or std.mem.eql(u8, row.missing, row.err));
    const text = try ctx.r.reqString(node, comptime rowKey(table, row_name), @field(GrammarError, row.err));
    try checkBounded(text, max_delimiter_bytes, @field(GrammarError, row.err));
    return try ctx.allocator.dupe(u8, text);
}

/// The same for an optional row: null when the key is absent.
fn readOptDelimiter(ctx: LoadCtx, node: Node, comptime table: schema.Table, comptime row_name: []const u8) GrammarError!?[]const u8 {
    const row = comptime schema.get(table, row_name);
    const text = (try ctx.r.optString(node, comptime rowKey(table, row_name))) orelse return null;
    try checkBounded(text, max_delimiter_bytes, @field(GrammarError, row.err));
    return try ctx.allocator.dupe(u8, text);
}

/// Names of the fields already declared on one pattern.
const FieldClaims = struct {
    captures: []const Capture = &.{},
    counts: []const CountSpec = &.{},
    extent: ?ExtentSpec = null,
    comment_runs: []const CommentRunSpec = &.{},
};

/// The one duplicate-field check; `err` is the error of the table that claims `name`.
fn claimField(claims: FieldClaims, name: []const u8, err: GrammarError) GrammarError!void {
    for (claims.captures) |cap| {
        if (std.mem.eql(u8, cap.field_name, name)) return err;
    }
    for (claims.counts) |spec| {
        if (std.mem.eql(u8, spec.field, name)) return err;
    }
    if (claims.extent) |ext| {
        if (std.mem.eql(u8, ext.field, name)) return err;
    }
    for (claims.comment_runs) |spec| {
        if (std.mem.eql(u8, spec.field, name)) return err;
    }
}

/// Index of the first capture named `name`.
fn findCapture(captures: []const Capture, name: []const u8) ?usize {
    for (captures, 0..) |cap, i| {
        if (std.mem.eql(u8, cap.field_name, name)) return i;
    }
    return null;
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
    if (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "capture"))) |capture_val| {
        for (0..capture_val.len()) |ct_idx| {
            const ct = ctx.enter(schema.patterns_capture, capture_val.at(ct_idx));
            const field_row = comptime schema.get(schema.patterns_capture, "field");
            const field = try ctx.r.reqString(ct, comptime rowKey(schema.patterns_capture, "field"), @field(GrammarError, field_row.missing));
            if (field.len == 0) return @field(GrammarError, field_row.missing);

            const cap_idx = findCapture(captures, field) orelse return error.UnknownCaptureField;
            const cap = &captures[cap_idx];
            if (cap.separator != null or cap.suffix_set != null) return error.DuplicateCaptureField;
            const sep_row = comptime schema.get(schema.patterns_capture, "separator");
            const suf_row = comptime schema.get(schema.patterns_capture, "suffix");
            const sep_has = ct.has(sep_row.name);
            const suf_has = ct.has(suf_row.name);
            if (!sep_has and !suf_has) return error.InvalidCaptureTable;
            if (try readOptDelimiter(ctx, ct, schema.patterns_capture, "separator")) |sep| {
                cap.separator = sep;
            }
            if (try readOptDelimiter(ctx, ct, schema.patterns_capture, "suffix")) |suf| {
                cap.suffix_set = suf;
            }
        }
    }
}

fn parseCountTables(
    ctx: LoadCtx,
    pattern_table: Node,
    claims: FieldClaims,
    brackets: []const types.BracketPair,
) GrammarError![]const CountSpec {
    var count_specs: std.ArrayList(CountSpec) = .empty;
    if (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "count"))) |count_val| {
        if (count_val.len() > 16) return error.TooManyCountTables;
        for (0..count_val.len()) |ct_idx| {
            const ct = ctx.enter(schema.patterns_count, count_val.at(ct_idx));
            const field_row = comptime schema.get(schema.patterns_count, "field");
            const field = try ctx.r.reqString(ct, comptime rowKey(schema.patterns_count, "field"), @field(GrammarError, field_row.missing));
            if (field.len == 0) return error.InvalidCountTable;
            try rejectReserved(ctx.r, field, error.ReservedFieldName);

            try claimField(.{ .captures = claims.captures, .counts = count_specs.items }, field, error.DuplicateCountField);

            const open = try readDelimiter(ctx, ct, schema.patterns_count, "open");
            const close = try readDelimiter(ctx, ct, schema.patterns_count, "close");
            const separator = try readDelimiter(ctx, ct, schema.patterns_count, "separator");

            const nest_spec = try brackets_mod.readNest(ctx, ct, schema.patterns_count);
            const nest = try brackets_mod.resolveNest(ctx, brackets, open, close, nest_spec);

            try count_specs.append(ctx.allocator, .{
                .field = try ctx.allocator.dupe(u8, field),
                .open = open,
                .close = close,
                .separator = separator,
                .nest = nest,
            });
        }
    }
    return try count_specs.toOwnedSlice(ctx.allocator);
}

/// A `[[patterns.leading_comment]]` string of 1 to `max` bytes; wrong type,
/// empty or too long is `InvalidLeadingComment`. Absent is null.
fn leadingString(ctx: LoadCtx, table: Node, comptime field_name: []const u8, max: usize) GrammarError!?[]const u8 {
    const v = (try ctx.r.optString(table, comptime rowKey(schema.patterns_leading_comment, field_name))) orelse return null;
    try checkBounded(v, max, error.InvalidLeadingComment);
    return try ctx.allocator.dupe(u8, v);
}

fn parseLeadingComments(
    ctx: LoadCtx,
    pattern_table: Node,
    claims: FieldClaims,
) GrammarError![]const CommentRunSpec {
    const tables = (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "leading_comment"))) orelse return &.{};
    if (tables.len() > 4) return error.TooManyLeadingComments;
    var specs: std.ArrayList(CommentRunSpec) = .empty;
    for (0..tables.len()) |idx| {
        const lt = ctx.enter(schema.patterns_leading_comment, tables.at(idx));
        const kind = (try leadingString(ctx, lt, "kind", 32)) orelse return rowMissing(schema.patterns_leading_comment, "kind");
        const field = (try leadingString(ctx, lt, "field", 64)) orelse return rowMissing(schema.patterns_leading_comment, "field");
        try rejectReserved(ctx.r, field, error.ReservedFieldName);
        try claimField(.{ .captures = claims.captures, .counts = claims.counts, .extent = claims.extent, .comment_runs = specs.items }, field, error.DuplicateLeadingCommentField);
        const default_join = comptime schema.defaultScalar(?[]const u8, schema.patterns_leading_comment, "join").?;
        const join = (try leadingString(ctx, lt, "join", 8)) orelse default_join;
        try specs.append(ctx.allocator, .{ .field = field, .kind = kind, .join = join });
    }
    return specs.toOwnedSlice(ctx.allocator);
}

/// Fills `kind_id` and `prefixes` of every `[[patterns.leading_comment]]`
/// from `[comments.kinds]`; a kind that is not declared there is
/// `UnknownCommentKind`. Runs after the patterns and the comments are parsed,
/// so the order in which existing errors win is unchanged.
fn resolveLeadingKinds(allocator: std.mem.Allocator, patterns: []const Pattern, comments: CommentConfig) GrammarError![]const Pattern {
    const out = try allocator.alloc(Pattern, patterns.len);
    for (patterns, out) |p, *o| {
        o.* = p;
        if (p.comment_runs.len == 0) continue;
        const runs = try allocator.alloc(CommentRunSpec, p.comment_runs.len);
        for (p.comment_runs, runs) |spec, *r| {
            r.* = spec;
            const id = for (comments.kinds, 1..) |k, kid| {
                if (std.mem.eql(u8, k.name, spec.kind)) break kid;
            } else return error.UnknownCommentKind;
            r.kind_id = id;
            r.prefixes = comments.kinds[id - 1].prefixes;
        }
        o.comment_runs = runs;
    }
    return out;
}

fn parsePatternPosition(ctx: LoadCtx, pattern_table: Node) GrammarError!?PositionConstraint {
    if (try ctx.r.optString(pattern_table, rowKey(schema.patterns, "position"))) |pos_val| {
        try ctx.requireAscii(schema.patterns, "position", pos_val);
        if (std.mem.eql(u8, pos_val, "start")) return .start;
        return error.InvalidPositionValue;
    }
    return null;
}

fn parsePatternPrior(ctx: LoadCtx, pattern_table: Node) GrammarError!f32 {
    const val = try ctx.read(f32, pattern_table, schema.patterns, "prior");
    if (val <= 0.0 or val > 2.0) return error.InvalidPriorValue;
    return val;
}

fn parsePatternConstraints(
    ctx: LoadCtx,
    pattern_table: Node,
) GrammarError![]const Constraint {
    // Reject deprecated fields
    if (hasRow(pattern_table, schema.patterns, "exclude")) return error.DeprecatedField;
    if (hasRow(pattern_table, schema.patterns, "not_preceded_by")) return error.DeprecatedField;

    if (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "constraints"))) |constraints_val| {
        var constraint_list: std.ArrayList(Constraint) = .empty;
        for (0..constraints_val.len()) |ct_idx| {
            const ct = ctx.enter(schema.patterns_constraints, constraints_val.at(ct_idx));
            // Parse type
            const type_row = comptime schema.get(schema.patterns_constraints, "type");
            const type_str = try ctx.r.reqString(ct, comptime rowKey(schema.patterns_constraints, "type"), @field(GrammarError, type_row.missing));
            const constraint_type: ConstraintType = if (std.mem.eql(u8, type_str, "not"))
                .not
            else
                return error.InvalidConstraintType;

            // Parse depth
            const depth_row = comptime schema.get(schema.patterns_constraints, "depth");
            const depth_val = (try ctx.r.optInt(ct, comptime rowKey(schema.patterns_constraints, "depth"), 0, 255)) orelse return @field(GrammarError, depth_row.missing);
            const depth: u8 = std.math.cast(u8, depth_val) orelse return error.InvalidConstraintDepth;

            // Parse field (optional)
            const field: ?[]const u8 = if (try ctx.r.optString(ct, comptime rowKey(schema.patterns_constraints, "field"))) |f|
                try ctx.allocator.dupe(u8, f)
            else
                null;

            // Validate depth/field combination
            if (depth == 0 and field == null) return error.InvalidConstraintDepth;
            if (depth > 0 and field != null) return error.InvalidConstraintField;

            // Parse values
            const values_row = comptime schema.get(schema.patterns_constraints, "values");
            const values_key = comptime rowKey(schema.patterns_constraints, "values");
            const values_val = (try ctx.r.optArray(ct, values_key)) orelse return @field(GrammarError, values_row.missing);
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
        if (try ctx.read(?[]const u8, blocks_table, schema.blocks, "open")) |v| {
            if (v.len > 0) blocks.open = try ctx.allocator.dupe(u8, v);
        }
        if (try ctx.read(?[]const u8, blocks_table, schema.blocks, "close")) |v| {
            if (v.len > 0) blocks.close = try ctx.allocator.dupe(u8, v);
        }
    }
    return blocks;
}

/// One shipped Preset, read once: every layer a grammar can inherit.
pub const Preset = struct {
    vocabulary: token_vocab.Vocabulary,
    comments: CommentConfig,
    pairs: []const types.BracketPair,
};

/// The empty Preset: a cache that never loads, used while the Preset document
/// itself is parsed (its layers cannot fall back to another Preset).
const empty_preset = Preset{
    .vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} },
    .comments = CommentConfig.none,
    .pairs = &.{},
};

/// The one Preset reader: finds `name` in `presets.registry` and parses its
/// text once. Each layer goes through the function a grammar's own section
/// uses. `UnknownPreset` names `name` and lists `presets.available`.
pub fn loadPreset(ctx: LoadCtx, name: []const u8) GrammarError!Preset {
    const entry = presets.find(name) orelse {
        ctx.diag().setNote("[tokens]");
        ctx.diag().set(name, .table, 0, 0);
        return error.UnknownPreset;
    };
    var doc = try toml_access.parseDocument(ctx.allocator, entry.text);
    defer doc.deinit();
    const root = toml_access.Node.wrap(doc.root);
    const preset_ctx = LoadCtx.init(ctx.diag(), ctx.allocator);
    const tokens_node = (try preset_ctx.r.optTable(root, .{ .name = "tokens", .path = "tokens" })) orelse
        return error.InvalidTokenSection;
    const declared = try token_vocab.parseTokensSection(preset_ctx, tokens_node);
    var vocabulary = try token_vocab.resolveVocabulary(ctx.allocator, null, declared, &.{}, ctx.diag());
    // Preset kinds are not author-declared: inherited origin keeps them out of
    // resemblance when a grammar uses the Preset whole (no `[tokens]`).
    const mutable = try ctx.allocator.dupe(token_vocab.Kind, vocabulary.kinds);
    for (mutable) |*k| k.origin = .inherited;
    vocabulary.kinds = mutable;
    var no_other_preset = PresetCache{ .ctx = preset_ctx, .slot = empty_preset };
    const comments = try parseCommentsSection(preset_ctx, root, &vocabulary, &no_other_preset);
    const pairs = try brackets_mod.resolve(preset_ctx, root, &no_other_preset);
    return .{ .vocabulary = vocabulary, .comments = comments, .pairs = pairs };
}

/// The Presets of one grammar load, each parsed on first use. One Preset
/// ships, so there is one slot and `name` is only checked by `loadPreset`.
/// When a second Preset ships, key the slot by name and pass the base per name.
const PresetCache = struct {
    ctx: LoadCtx,
    slot: ?Preset = null,
    /// How many times `loadPreset` ran for this load.
    parses: usize = 0,
    fn get(self: *PresetCache, name: []const u8) GrammarError!Preset {
        if (self.slot) |preset| return preset;
        const preset = try loadPreset(self.ctx, name);
        self.parses += 1;
        self.slot = preset;
        return preset;
    }
    /// The pair set of the named Preset (the base `brackets.resolve` asks for).
    pub fn pairs(self: *PresetCache, name: []const u8) GrammarError![]const types.BracketPair {
        return (try self.get(name)).pairs;
    }
};

fn parseCommentsSection(ctx: LoadCtx, root: Node, vocab: *const token_vocab.Vocabulary, preset_cache: *PresetCache) GrammarError!CommentConfig {
    comptime std.debug.assert(sectionMerge("comments") == .replace);
    const comments_table = (try ctx.r.optTable(root, rowKey(schema.root, "comments"))) orelse return (try preset_cache.get(presets.default_name)).comments;
    const comments_node = ctx.enter(schema.comments, comments_table);
    // Explicit [comments] section exists, so we start with empty config
    // (overrides defaults / replace semantics).
    var comments = CommentConfig.none;

    // Line comment prefixes, then the named kinds (same list rules); an
    // absent key leaves the list empty.
    const line_key = rowKey(schema.comments, "line");
    comments.line_prefixes = try parsePrefixList(ctx, comments_node, line_key, line_key);
    comments.kinds = try parseCommentKinds(ctx, comments_node, vocab);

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

    try rejectPrefixConflicts(comments);
    return comments;
}

/// `[comments.kinds]`: kind name to prefix list, at most 8 kinds in table
/// order (kind id = index + 1). Names are 1-32 bytes, not reserved (`extends`,
/// `remove`, `fragments`, a Class name) and not a `[tokens]` kind name.
fn parseCommentKinds(ctx: LoadCtx, comments_node: Node, vocab: *const token_vocab.Vocabulary) GrammarError![]const CommentKind {
    const key = rowKey(schema.comments, "kinds");
    const kinds_table = (try ctx.r.optTable(comments_node, key)) orelse return &.{};
    var kinds: std.ArrayList(CommentKind) = .empty;
    var it = try ctx.r.tableEntries(kinds_table, key);
    while (it.next()) |entry| {
        if (kinds.items.len >= 8) return error.TooManyCommentKinds;
        try checkBounded(entry.key, 32, error.InvalidCommentKinds);
        const list_key: toml_access.Key = .{ .name = entry.key, .invalid = error.InvalidCommentKinds };
        const item_key: toml_access.Key = .{ .name = entry.key, .invalid = error.InvalidCommentLineType };
        const prefixes = try parsePrefixList(ctx, kinds_table, list_key, item_key);
        try checkCommentKindName(ctx, entry.key, vocab);
        try kinds.append(ctx.allocator, .{ .name = try ctx.allocator.dupe(u8, entry.key), .prefixes = prefixes });
    }
    return kinds.toOwnedSlice(ctx.allocator);
}

/// A comment kind name must stay unambiguous in patterns, by the existing
/// kind-name rules: a reserved word (`extends`, `remove`, `fragments`) or a
/// Class name is `ReservedKindName`, a `[tokens]` kind name is
/// `DuplicateKindName`; the diagnostic names the kind.
fn checkCommentKindName(ctx: LoadCtx, name: []const u8, vocab: *const token_vocab.Vocabulary) GrammarError!void {
    for (token_vocab.reserved_names ++ token_vocab.class_names) |reserved| {
        if (std.mem.eql(u8, reserved, name)) {
            ctx.diag().set(name, .string, 0, 0);
            return error.ReservedKindName;
        }
    }
    for (vocab.kinds) |def| {
        if (std.mem.eql(u8, def.name, name)) {
            ctx.diag().set(name, .string, 0, 0);
            return error.DuplicateKindName;
        }
    }
}

/// One prefix text belongs to one list: the same prefix in two lists (`line`
/// and the kinds), or equal to the block opener, is `CommentPrefixConflict`.
fn rejectPrefixConflicts(comments: CommentConfig) GrammarError!void {
    for (comments.kinds, 0..) |kind, ki| {
        for (kind.prefixes) |p| {
            for (comments.line_prefixes) |line| {
                if (std.mem.eql(u8, p, line)) return error.CommentPrefixConflict;
            }
            if (comments.block_open) |open| {
                if (std.mem.eql(u8, p, open)) return error.CommentPrefixConflict;
            }
            for (comments.kinds[ki + 1 ..]) |other| {
                for (other.prefixes) |q| {
                    if (std.mem.eql(u8, p, q)) return error.CommentPrefixConflict;
                }
            }
        }
    }
}

/// A `[comments]` prefix list (`line`, or one kind of `kinds`): at most 16
/// entries, each 1-8 bytes, empty entries skipped. Empty when the key is absent.
fn parsePrefixList(ctx: LoadCtx, comments_node: Node, key: toml_access.Key, item_key: toml_access.Key) GrammarError![]const []const u8 {
    const val = try ctx.r.optArray(comments_node, key) orelse return &.{};
    if (val.len() > 16) return error.TooManyLinePrefixes;
    var prefixes: std.ArrayList([]const u8) = .empty;
    for (0..val.len()) |i| {
        const prefix = try ctx.r.stringOf(val.at(i), item_key);
        if (prefix.len == 0) continue; // Skip empty entries
        if (prefix.len > 8) return error.CommentPrefixTooLong;
        try prefixes.append(ctx.allocator, try ctx.allocator.dupe(u8, prefix));
    }
    return prefixes.toOwnedSlice(ctx.allocator);
}

const WeightsSection = struct {
    weights: EvidenceWeights,
    min_confidence: ?f32,
};

fn parseWeightsSection(ctx: LoadCtx, root: Node) GrammarError!WeightsSection {
    const r = ctx.r;
    var w = EvidenceWeights{};
    var min_confidence: ?f32 = null;
    if (try r.optTable(root, rowKey(schema.root, "weights"))) |weights_node| {
        const wn = ctx.enter(schema.weights, weights_node);
        inline for (schema.weights.keys) |row| {
            if (comptime std.mem.eql(u8, row.name, "min_confidence")) {
                const k = comptime LoadCtx.key(row);
                if (try r.optNumber(wn, k)) |v| {
                    if (!std.math.isFinite(v) or v < 0.0 or v > 1.0) return @field(GrammarError, row.err);
                    min_confidence = v;
                }
                continue;
            }
            const v = try ctx.read(f32, wn, schema.weights, row.name);
            if (v < 0.0) return @field(GrammarError, row.err);
            @field(w, row.name) = v;
        }
    }
    return .{ .weights = w, .min_confidence = min_confidence };
}
