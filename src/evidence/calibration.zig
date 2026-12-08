const shape = @import("shape.zig");

/// Why a corpus file was not used for calibration.
pub const SkipReason = enum { ambiguous, unlabeled };

/// Why a grammar was not measured.
pub const GrammarSkipReason = enum { no_language, prose_role };

pub const LangLines = struct { language: []const u8, lines: u64 };

pub const SkippedFile = struct { file: []const u8, reason: SkipReason };

pub const SkippedGrammar = struct { grammar: []const u8, reason: GrammarSkipReason };

/// One (grammar, pattern index) row of the Weights_Table. `weight` is null for
/// an unseen pattern and for a grammar with no other-language lines.
pub const Entry = struct {
    grammar: []const u8,
    grammar_hash: []const u8,
    pattern: u32,
    type_name: []const u8,
    category: shape.ShapeCategory,
    n_fire_own: u32,
    n_fire_other: u32,
    lines_other: u64,
    weight: ?f32,
};

/// The measured result `lasp calibrate` prints. Plain data: the writer renders
/// it and the loader reads it back as `[]Entry`.
pub const Calibration = struct {
    grammar_dir: []const u8,
    labeled_files: u32,
    languages: []const LangLines,
    skipped: []const SkippedFile,
    skipped_grammars: []const SkippedGrammar,
    no_other_language: []const []const u8,
    entries: []const Entry,
};
