//! Shared region-discovery types with no dependencies.
//!
//! `src/regions/` takes plain arrays in and returns Regions out: it knows no
//! language, grammar file, CLI flag or output format. The CLI layer (`regions_cmd`)
//! turns grammars and events into these values and renders the result.

const std = @import("std");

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
    class_hint: f32 = 0.5,
    boundary_hints: u32 = 1,
};

/// The accepted range of one Param (decision D10), read by the CLI parser.
pub const ParamLimit = union(enum) {
    at_least: u32,
    between_int: struct { lo: u32, hi: u32 },
    between_float: struct { lo: f32, hi: f32 },
};

pub const ParamLimitEntry = struct { name: []const u8, limit: ParamLimit };

/// One row per `Params` field, in declaration order.
pub const param_limits = [_]ParamLimitEntry{
    .{ .name = "window", .limit = .{ .at_least = 1 } },
    .{ .name = "min_cov", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "margin", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "hysteresis", .limit = .{ .at_least = 1 } },
    .{ .name = "tau_d", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "vis_lines", .limit = .{ .at_least = 1 } },
    .{ .name = "vis_share", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "prose_share", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "prose_win", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "comment_weight", .limit = .{ .between_float = .{ .lo = 0, .hi = 1 } } },
    .{ .name = "class_hint", .limit = .{ .between_float = .{ .lo = 0, .hi = 10 } } },
    .{ .name = "boundary_hints", .limit = .{ .between_int = .{ .lo = 0, .hi = 1 } } },
};

pub fn paramLimit(name: []const u8) ?ParamLimit {
    for (param_limits) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.limit;
    }
    return null;
}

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
/// A labeled hinted span, lines `first..end` (end exclusive): its raw label,
/// where it came from (decision D5), and the Candidate whose Language equals
/// the label byte-for-byte (the class hint target), if any.
pub const SpanHint = struct {
    first: u32,
    end: u32,
    label: ?[]const u8 = null,
    label_source: ?[]const u8 = null,
    candidate: ?u32 = null,
};
pub const Hints = struct {
    boundaries: []const usize = &.{},
    spans: []const SpanHint = &.{},
};

/// One host event reduced to what hint derivation needs: the match end, the
/// closed extent end, the closing delimiter's length, the embed's `from`, and
/// the raw label with its source.
pub const HostEvent = struct {
    start: usize,
    end: usize,
    extent_end: usize,
    closer_len: usize,
    from_next_line: bool,
    label: ?[]const u8 = null,
    label_source: ?[]const u8 = null,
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
    label: ?[]const u8 = null,
    label_source: ?[]const u8 = null,
};

/// Per-line record used by `--evidence`.
pub const LineCandidate = struct {
    candidate: u32,
    coverage: f32,
    score: f32,
    classes: u32,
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

/// Equality of two optional texts: both absent, or both present and equal.
pub fn sameOptionalText(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}
