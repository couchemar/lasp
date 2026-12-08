//! Shared region-discovery types with no dependencies.
//!
//! `src/regions/` takes plain arrays in and returns Regions out: it knows no
//! language, grammar file, CLI flag or output format. The CLI layer (`regions_cmd`)
//! turns grammars and events into these values and renders the result.

/// Every threshold of the model, with the prototype-2 defaults.
pub const Params = struct {
    window: u32 = 9,
    min_cov: f32 = 0.2,
    margin: f32 = 0.15,
    hysteresis: u32 = 3,
    tau_d: f32 = 0.5,
    vis_lines: u32 = 3,
    vis_share: f32 = 0.5,
    prose_share: f32 = 0.6,
    prose_win: f32 = 0.5,
    comment_weight: f32 = 1.0,
};

/// A byte range in the source.
pub const Span = struct { start: usize, end: usize };

/// One event reduced to what the evidence stage needs. `region_end` is
/// `start..region_end` for a closed extent and `start..end` for an unclosed one
/// (decision D12); `line` is the 1-based start line; `class` is the pattern's
/// Equivalence_Class within its candidate.
pub const Ev = struct {
    start: usize,
    region_end: usize,
    line: u32,
    weight: f32,
    class: u32,
};

/// One grammar's contribution: its candidate, whether it is the prose
/// detector, its events, its comment spans and its string-like opaque spans.
pub const GrammarEvidence = struct {
    candidate: u32,
    prose: bool,
    events: []const Ev,
    comments: []const Span,
    opaque_spans: []const Span,
};

/// A Language (shared association) or an unassociated grammar (decision D3).
pub const Candidate = struct {
    language: ?[]const u8,
    grammars: []const u32,
};

/// Sorted, distinct 0-based start lines of one Equivalence_Class's qualifying events.
pub const ClassStarts = struct { starts: []const u32 };
/// Filled by spec 8 (region-hints); empty here.
pub const ClassHint = struct { start: usize, delta: f32 };
pub const Hints = struct {
    boundaries: []const usize = &.{},
    class: []const ClassHint = &.{},
};

pub const Outcome = union(enum) {
    explained: u32,
    ambiguous: []const u32,
    unknown,
    prose,
};

pub const GrammarCoverage = struct { grammar: u32, coverage: f32 };

pub const RegionCandidate = struct {
    candidate: u32,
    coverage: f32,
    score: f32,
    classes: u32,
    grammars: []const GrammarCoverage,
};

pub const Region = struct {
    start: usize,
    end: usize,
    line: u32,
    end_line: u32,
    outcome: Outcome,
    candidates: []const RegionCandidate,
    unobservable: []const u32,
};

/// Per-line record used by `--evidence`.
pub const LineCandidate = struct {
    candidate: u32,
    coverage: f32,
    score: f32,
    observable: bool,
};

pub const LineEvidence = struct {
    line: u32,
    outcome: Outcome,
    candidates: []const LineCandidate,
};

pub const Discovery = struct {
    regions: []const Region,
    evidence: []const LineEvidence,
};
