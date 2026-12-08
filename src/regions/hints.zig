//! Hint derivation (stage 1.5): turn host events with an embed table into
//! boundary hints and raw label spans (each naming its class-hint Candidate). Pure.

const evidence = @import("evidence.zig");
const std = @import("std");
const types = @import("types.zig");

pub const Interior = struct { start: usize, end: usize };

/// Requirement 1.5: the embedded interior starts at the match end (`from =
/// "end"`) or at the start of the line after it (`next_line`), and ends at the
/// start of the closing delimiter.
pub fn interior(host: types.HostEvent, lines: evidence.LineTable) ?Interior {
    var start = host.end;
    if (host.from_next_line) {
        if (lines.count() == 0) return null;
        const li = evidence.lineOf(lines, host.end);
        const next = if (lines.start(li) == host.end) li else li + 1;
        if (next >= lines.count()) return null;
        start = lines.start(next);
    }
    if (host.closer_len > host.extent_end) return null;
    const end = host.extent_end - host.closer_len;
    if (end <= start) return null;
    return .{ .start = start, .end = end };
}

fn candidateForLabel(candidates: []const types.Candidate, label: []const u8) ?u32 {
    for (candidates, 0..) |cand, i| {
        const lang = cand.language orelse continue;
        if (std.mem.eql(u8, lang, label)) return @intCast(i);
    }
    return null;
}

fn sortUnique(usize_items: []usize) []usize {
    std.mem.sort(usize, usize_items, {}, std.sort.asc(usize));
    var n: usize = 0;
    for (usize_items) |v| {
        if (n == 0 or usize_items[n - 1] != v) {
            usize_items[n] = v;
            n += 1;
        }
    }
    return usize_items[0..n];
}

/// The lines `[first, end)` lying fully inside the interior (start >= interior
/// start and end <= interior end), by binary search; null when there is none.
pub fn fullLines(lines: evidence.LineTable, it: Interior) ?struct { usize, usize } {
    var first = evidence.lineOf(lines, it.start);
    if (lines.start(first) < it.start) first += 1;
    const last = evidence.lineOf(lines, it.end);
    const end = if (lines.end(last) > it.end) last else last + 1;
    if (first >= end) return null;
    return .{ first, end };
}
/// Requirement 3-5: Hinted_Spans (full lines only) become Window/Region
/// boundaries (none when `boundary_hints` is 0) and label spans, each with the
/// Candidate its label names exactly. An interior with no full line is ignored.
pub fn fromHostEvents(
    allocator: std.mem.Allocator,
    hosts: []const types.HostEvent,
    source: []const u8,
    candidates: []const types.Candidate,
    params: types.Params,
) !types.Hints {
    const lines = try evidence.lineTable(allocator, source);
    var boundaries: std.ArrayList(usize) = .empty;
    var spans: std.ArrayList(types.SpanHint) = .empty;

    for (hosts) |host| {
        const it = interior(host, lines) orelse continue;
        const f, const e = fullLines(lines, it) orelse continue;
        if (params.boundary_hints == 1) {
            try boundaries.append(allocator, f);
            try boundaries.append(allocator, e);
        }
        if (host.label) |label| {
            try spans.append(allocator, .{
                .first = @intCast(f),
                .end = @intCast(e),
                .label = label,
                .label_source = host.label_source,
                .candidate = candidateForLabel(candidates, label),
            });
        }
    }

    return .{
        .boundaries = sortUnique(boundaries.items),
        .spans = spans.items,
    };
}

/// Per line (0-based, `n_lines` long), the index into `spans` of the innermost
/// span covering it, or null. Spans are painted longest first so an inner span
/// overwrites an outer one (decision D7); of equal lengths the earlier span wins.
pub fn innermostSpans(allocator: std.mem.Allocator, n_lines: usize, spans: []const types.SpanHint) ![]?u32 {
    const out = try allocator.alloc(?u32, n_lines);
    @memset(out, null);
    const order = try allocator.alloc(u32, spans.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, spans, struct {
        fn lessThan(sp: []const types.SpanHint, a: u32, b: u32) bool {
            const la = sp[a].end - sp[a].first;
            const lb = sp[b].end - sp[b].first;
            if (la != lb) return la > lb;
            return a > b;
        }
    }.lessThan);
    for (order) |si| {
        const sp = spans[si];
        const hi = @min(@as(usize, sp.end), n_lines);
        if (sp.first >= hi) continue;
        @memset(out[sp.first..hi], si);
    }
    return out;
}
