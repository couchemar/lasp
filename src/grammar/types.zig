//! Shared grammar types with no dependencies.
//!
//! The loader, tokenizer, typed TOML access and CLI diagnostics all reference
//! these, so they live here to keep the module import graph acyclic.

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
    EmptyLanguageName,
    WrongValueType,
};
