//! @alloy_model("tests/alloy/intervals.als")
const events = @import("../parser/events.zig");
const std = @import("std");
const StructuralEvent = events.StructuralEvent;

/// The byte region `[start, end)` an event covers: `region_end` when the engine
/// recorded one, otherwise `end`. No clamp: the engine guarantees
/// `region_end >= end` (Requirement 2.4).
pub const Region = struct { start: usize, end: usize };

pub fn regionOf(event: StructuralEvent) Region {
    return .{ .start = event.start, .end = event.region_end orelse event.end };
}

pub const LineSpan = struct { start: usize, end: usize };

pub const LineResult = union(enum) {
    span: LineSpan,
    /// The line is past the end; carries the source's line count.
    past_end: u64,
};

/// Requirement 1.3 / 8.3: a non-empty run of decimal digits that fits `u64`
/// and is not zero; everything else is null.
pub fn parseLine(text: []const u8) ?u64 {
    if (text.len == 0) return null;
    for (text) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    const value = std.fmt.parseInt(u64, text, 10) catch return null;
    if (value == 0) return null;
    return value;
}

/// One walk over `source`: the span of 1-based `line`, or the line count when
/// the line does not exist. Only `\n` ends a line; the empty text after a final
/// `\n` is not a line and empty source has no lines (Requirements 1.4, 1.5).
pub fn lineSpan(source: []const u8, line: u64) LineResult {
    var count: u64 = 0;
    var i: usize = 0;
    while (i < source.len) {
        const end = if (std.mem.indexOfScalarPos(u8, source, i, '\n')) |nl| nl + 1 else source.len;
        count += 1;
        if (count == line) return .{ .span = .{ .start = i, .end = end } };
        i = end;
    }
    return .{ .past_end = count };
}

/// Requirements 3.2-3.4: a half-open region and a half-open span share at
/// least one byte.
pub fn overlaps(region: Region, span: LineSpan) bool {
    return region.start < span.end and span.start < region.end;
}

/// The one innermost ordering (Requirements 4.1, 4.2, 11.7): true when `a` is
/// strictly more inner than `b`. Equal on both keys means neither is inner, so
/// stream order keeps the first seen (Requirement 4.3).
pub fn innerThan(_: void, a: StructuralEvent, b: StructuralEvent) bool {
    const ra = regionOf(a);
    const rb = regionOf(b);
    const la = ra.end - ra.start;
    const lb = rb.end - rb.start;
    if (la != lb) return la < lb;
    return ra.start > rb.start;
}

/// Default result: one pass keeping the best so far. O(E), constant memory.
pub fn innermost(all: []const StructuralEvent, span: LineSpan) ?StructuralEvent {
    var best: ?StructuralEvent = null;
    for (all) |e| {
        if (!overlaps(regionOf(e), span)) continue;
        if (best == null or innerThan({}, e, best.?)) best = e;
    }
    return best;
}

/// `--all`: the containing events, outermost first (Requirements 5.1, 5.2).
pub fn containing(allocator: std.mem.Allocator, all: []const StructuralEvent, span: LineSpan) ![]StructuralEvent {
    var out: std.ArrayList(StructuralEvent) = .empty;
    for (all) |e| {
        if (overlaps(regionOf(e), span)) try out.append(allocator, e);
    }
    const items = try out.toOwnedSlice(allocator);
    std.sort.block(StructuralEvent, items, {}, innerThan); // stable: innermost first, stream order inside ties
    std.mem.reverse(StructuralEvent, items); // outermost first
    return items;
}
