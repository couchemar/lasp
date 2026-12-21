//! Shared grammar types with no dependencies.
//!
//! The loader, tokenizer, typed TOML access and CLI diagnostics all reference
//! these, so they live here to keep the module import graph acyclic.

const std = @import("std");
/// A grammar-named kind of line comment (`[comments.kinds]`): its name and
/// the prefixes that make a comment of that kind.
pub const CommentKind = struct {
    name: []const u8,
    prefixes: []const []const u8,
};

pub const CommentConfig = struct {
    line_prefixes: []const []const u8,
    /// Named kinds; a comment is of the kind owning its longest matching
    /// prefix across `line_prefixes`, every kind and the block opener. Token
    /// `kind_id` is `1 + index` here, 0 for the plain kind.
    kinds: []const CommentKind,
    block_open: ?[]const u8,
    block_close: ?[]const u8,

    /// Returns a config with no comment recognition at all.
    pub const none = CommentConfig{
        .line_prefixes = &.{},
        .kinds = &.{},
        .block_open = null,
        .block_close = null,
    };
};

/// A named bracket pair (`(` `)`), declared in the Preset or a grammar `[brackets]` section.
pub const BracketPair = struct {
    name: []const u8,
    open: []const u8,
    close: []const u8,
    /// Pairs are the same structure when their texts match; the name is a label.
    pub fn eql(a: BracketPair, b: BracketPair) bool {
        return std.mem.eql(u8, a.open, b.open) and std.mem.eql(u8, a.close, b.close);
    }
};
/// Structural equality over every field of a spec type: strings and slices
/// element by element, optionals, unions, structs and scalars. A type with its
/// own `eql` decl is compared by it. A field added to a spec is covered
/// without touching this function.
pub fn deepEql(comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .pointer => |p| {
            if (p.size != .slice) @compileError("deepEql: unsupported pointer type " ++ @typeName(T));
            if (a.len != b.len) return false;
            for (a, b) |x, y| {
                if (!deepEql(p.child, x, y)) return false;
            }
            return true;
        },
        .optional => |o| {
            if (a == null or b == null) return a == null and b == null;
            return deepEql(o.child, a.?, b.?);
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("deepEql: untagged union " ++ @typeName(T));
            if (@as(Tag, a) != @as(Tag, b)) return false;
            inline for (u.fields) |f| {
                if (@as(Tag, a) == @field(Tag, f.name)) {
                    return deepEql(f.type, @field(a, f.name), @field(b, f.name));
                }
            }
            return false;
        },
        .@"struct" => |s| {
            if (@hasDecl(T, "eql")) return T.eql(a, b);
            inline for (s.fields) |f| {
                if (!deepEql(f.type, @field(a, f.name), @field(b, f.name))) return false;
            }
            return true;
        },
        else => return a == b,
    }
}
pub const GrammarError = error{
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
    CommentPrefixConflict,
    InvalidCommentKinds,
    TooManyCommentKinds,
    InvalidLeadingComment,
    TooManyLeadingComments,
    DuplicateLeadingCommentField,
    UnknownCommentKind,
    BlockDelimiterTooLong,
    InvalidTokenSection,
    DuplicateKindName,
    EmptyKindName,
    InvalidCharSet,
    RemovedRecognizer,
    UnknownPartKey,
    AmbiguousPart,
    EmptyMatchList,
    EmptyText,
    EmptyCharSet,
    EmptyUntilClose,
    InvalidUntilEscape,
    UnknownFragment,
    FragmentCycle,
    FragmentNameConflict,
    NullableTokenExpression,
    TokenExpressionTooLarge,
    TokenExpressionTooDeep,
    UnknownTokenClass,
    KindClassConflict,
    UnknownPreset,
    UnknownRemovedKind,
    ReservedKindName,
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
    EmptyLanguageName,
    InvalidLanguageRole,
    EmbedWithoutExtent,
    DuplicateEmbedTable,
    EmbedLabelNotCapture,
    InvalidEmbedFrom,
    TerminatorCaptureNotCapture,
    TerminatorCaptureConflict,
    ReservedCaptureName,
    ReservedFieldName,
    WrongValueType,
    InvalidBracketPair,
    UnknownBracketsPreset,
    UnknownRemovedBracket,
    InvalidNestKey,
    ExtentNestWithoutBalanced,
};
/// Keys the event serializer writes itself (event body, partial and block
/// fields, alternative entries, and the multi-record envelope). A capture
/// name or an integer field name equal to one of them would write a duplicate
/// JSON key, so the loader rejects them. The one definition: the serializer
/// test checks every key it writes against this list.
pub const reserved_event_keys = [_][]const u8{
    "type",
    "start",
    "end",
    "line",
    "col",
    "confidence",
    "partial",
    "matched",
    "total",
    "unclosed",
    "pattern",
    "block_start",
    "block_end",
    "alternatives",
    "source",
    "resembled_kind",
    "membership",
    "file",
    "grammar",
    "language",
};
pub fn isReservedEventKey(name: []const u8) bool {
    for (reserved_event_keys) |key| {
        if (std.mem.eql(u8, key, name)) return true;
    }
    return false;
}
