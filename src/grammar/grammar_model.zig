//! The grammar model: the types a loaded grammar consists of (`Grammar`,
//! `Pattern`, `SequenceElement`, ...), the literal-word/relaxable predicates
//! and the token kind-name mappings. No TOML reads; the loader and the
//! pattern-table parsers both build values of these types.
const schema = @import("grammar_schema");
const token_vocab = @import("token_vocab.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const types = @import("types.zig");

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
    comments: types.CommentConfig,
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
