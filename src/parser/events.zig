const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;

// --- Data Types ---

pub const CaptureEntry = struct {
    field_name: []const u8,
    value: []const u8,
};
/// The captured text of `field`, or null when the event captured nothing there.
pub fn captureValue(captures: []const CaptureEntry, field: []const u8) ?[]const u8 {
    for (captures) |cap| {
        if (std.mem.eql(u8, cap.field_name, field)) return cap.value;
    }
    return null;
}

/// Origin of a candidate: `.grammar` (pattern match) or `.resemblance`
/// (grammar-projected token resemblance, advisory).
pub const CandidateSource = enum { grammar, resemblance };

/// An integer-valued result field (e.g. from a [[patterns.count]] table),
/// rendered as a JSON number — not a quoted string capture.
pub const IntegerField = struct {
    field_name: []const u8,
    value: u32,
};

/// A non-winning candidate from the same Candidate_Set as a winning event.
pub const Alternative = struct {
    type_name: []const u8,
    confidence: f32,
    /// Pattern that produced the candidate; null for resemblance alternatives.
    pattern_index: ?u32 = null,
    captures: []const CaptureEntry,
    /// Candidate origin (see `CandidateSource`).
    source: CandidateSource = .grammar,
    /// True when the candidate was buffered from a proper prefix of its pattern.
    partial: bool = false,
};

pub const StructuralEvent = struct {
    type_name: []const u8,
    captures: []const CaptureEntry,
    start: usize,
    end: usize,
    line: usize,
    col: usize,
    confidence: f32,
    /// 0-based index of the pattern in its grammar's `[[patterns]]` order.
    pattern_index: u32 = 0,
    block_start: ?usize = null,
    alternatives: []const Alternative = &.{},
    int_fields: []const IntegerField = &.{},
    /// True when emitted from a proper prefix of a pattern (partial code).
    partial: bool = false,
    /// Matched sequence-element count (partial only).
    matched: u16 = 0,
    /// Pattern sequence-element count (partial only).
    total: u16 = 0,
    /// True when any of the event's count or extent regions did not close.
    unclosed: bool = false,
    /// End of the region the event covers: `@max(end, extent)` when the event's
    /// own pattern declares a [[patterns.extent]] table, otherwise null (the
    /// region ends at `end`). Zig-only: no serializer reads it.
    region_end: ?usize = null,
};
