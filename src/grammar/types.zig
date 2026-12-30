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
    /// The equivalence view skips the pair's name: a name is a label, the
    /// texts are the structure (pattern-equivalence rule). The model view keeps it, because
    /// `nest` refers to pairs by name in the grammar text.
    pub const eql_equivalence_ignore = .{"name"};
};
/// Which declared field lists a comparison skips.
pub const EqlView = enum {
    /// Skips `eql_derived` fields only: two values are the same model.
    model,
    /// Also skips `eql_equivalence_ignore` fields: two patterns describe the
    /// same construct (labels and selection hints are not compared).
    equivalence,
};

/// Whether a struct declares its own `eql`: a compile error in `deepEqlIn`,
/// so no hand-written comparison can come back.
pub fn declaresEql(comptime T: type) bool {
    return @hasDecl(T, "eql");
}

/// Whether `view` skips `field_name` of `T`: `eql_derived` in every view,
/// `eql_equivalence_ignore` in the equivalence view too.
fn skipsField(comptime view: EqlView, comptime T: type, comptime field_name: []const u8) bool {
    if (@hasDecl(T, "eql_derived")) {
        inline for (T.eql_derived) |name| {
            if (std.mem.eql(u8, name, field_name)) return true;
        }
    }
    if (view == .equivalence and @hasDecl(T, "eql_equivalence_ignore")) {
        inline for (T.eql_equivalence_ignore) |name| {
            if (std.mem.eql(u8, name, field_name)) return true;
        }
    }
    return false;
}

/// The problem a declared ignore list has (comptime predicate).
pub const EqlListProblem = enum { none, unknown_field, duplicate };

/// One declared ignore list's finding: the problem and the offending field.
pub const EqlListFinding = struct {
    problem: EqlListProblem = .none,
    field: []const u8 = "",
};

/// Checks one declared list: every name is a field of `T`, no name twice.
pub fn eqlListProblem(comptime T: type, comptime list: anytype) EqlListFinding {
    inline for (list, 0..) |name, i| {
        if (!@hasField(T, name)) return .{ .problem = .unknown_field, .field = name };
        inline for (list, 0..) |other, j| {
            if (i < j and std.mem.eql(u8, name, other)) return .{ .problem = .duplicate, .field = name };
        }
    }
    return .{};
}

/// The first name in both lists, if any.
pub fn eqlSharedName(comptime derived: anytype, comptime ignore: anytype) ?[]const u8 {
    inline for (ignore) |name| {
        inline for (derived) |other| {
            if (std.mem.eql(u8, name, other)) return name;
        }
    }
    return null;
}

/// Turns one finding into its compile error, naming the type and the field.
fn reportEqlList(comptime T: type, comptime kind: []const u8, comptime finding: EqlListFinding) void {
    comptime switch (finding.problem) {
        .none => {},
        .unknown_field => @compileError("deepEql: " ++ @typeName(T) ++ " `" ++ kind ++ "` names unknown field \"" ++ finding.field ++ "\""),
        .duplicate => @compileError("deepEql: " ++ @typeName(T) ++ " `" ++ kind ++ "` lists \"" ++ finding.field ++ "\" twice"),
    };
}

/// The comptime ignore-list check, once per type: valid lists, and no name in
/// both `eql_derived` and `eql_equivalence_ignore`.
fn checkEqlDecls(comptime T: type) void {
    if (@hasDecl(T, "eql_derived")) reportEqlList(T, "eql_derived", eqlListProblem(T, T.eql_derived));
    if (@hasDecl(T, "eql_equivalence_ignore")) {
        reportEqlList(T, "eql_equivalence_ignore", eqlListProblem(T, T.eql_equivalence_ignore));
        if (@hasDecl(T, "eql_derived")) {
            if (comptime eqlSharedName(T.eql_derived, T.eql_equivalence_ignore)) |name| {
                @compileError("deepEql: " ++ @typeName(T) ++ " lists \"" ++ name ++ "\" in both `eql_derived` and `eql_equivalence_ignore`");
            }
        }
    }
}

/// The one structural equality, model view.
pub fn deepEql(comptime T: type, a: T, b: T) bool {
    return deepEqlIn(.model, T, a, b);
}

/// The one structural equality, in a view: every field of every struct and
/// every payload of every tagged union, over the type graph. A struct that
/// declares its own `eql` is a compile error (no escape hatch). A field added
/// to a spec is covered without touching this function.
pub fn deepEqlIn(comptime view: EqlView, comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .slice => {
                if (a.len != b.len) return false;
                for (a, b) |x, y| {
                    if (!deepEqlIn(view, p.child, x, y)) return false;
                }
                return true;
            },
            .one => return deepEqlIn(view, p.child, a.*, b.*),
            else => @compileError("deepEql: unsupported pointer type " ++ @typeName(T)),
        },
        .array => |arr| {
            for (a, b) |x, y| {
                if (!deepEqlIn(view, arr.child, x, y)) return false;
            }
            return true;
        },
        .optional => |o| {
            if (a == null or b == null) return a == null and b == null;
            return deepEqlIn(view, o.child, a.?, b.?);
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("deepEql: untagged union " ++ @typeName(T));
            if (@as(Tag, a) != @as(Tag, b)) return false;
            inline for (u.fields) |f| {
                if (@as(Tag, a) == @field(Tag, f.name)) {
                    return deepEqlIn(view, f.type, @field(a, f.name), @field(b, f.name));
                }
            }
            return false;
        },
        .@"struct" => |s| {
            checkEqlDecls(T);
            if (comptime declaresEql(T)) @compileError("deepEql: " ++ @typeName(T) ++ " declares `eql`; use deepEql or an ignore list instead");
            inline for (s.fields) |f| {
                if (!skipsField(view, T, f.name)) {
                    if (!deepEqlIn(view, f.type, @field(a, f.name), @field(b, f.name))) return false;
                }
            }
            return true;
        },
        .float => return a == b,
        .int, .bool, .@"enum" => return a == b,
        .void => return true,
        else => @compileError("deepEql: unsupported type " ++ @typeName(T)),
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
    InvalidNestKey,
    ExtentNestWithoutBalanced,
    UnknownRemovedName,
    RemoveWithoutExtends,
    DeclaredAndRemoved,
    /// A value from an ASCII vocabulary holds a byte at or above 0x80.
    NotAscii,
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
