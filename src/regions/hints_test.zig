const evidence = @import("evidence.zig");
const hints = @import("hints.zig");
const minish = @import("minish");
const std = @import("std");
const types = @import("types.zig");
const testing = std.testing;
const gen = minish.gen;
const seed_gen = gen.intRange(u32, 0, 1_000_000);
fn randomSource(rnd: std.Random, a: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const line_n = rnd.intRangeAtMost(usize, 1, 12);
    for (0..line_n) |_| {
        const len = rnd.intRangeAtMost(usize, 0, 8);
        for (0..len) |_| try out.append(a, 'a');
        try out.append(a, '\n');
    }
    if (rnd.boolean()) _ = out.pop();
    return out.items;
}
fn randomHost(rnd: std.Random, len: usize) types.HostEvent {
    const end = rnd.intRangeAtMost(usize, 0, len);
    const extent_end = rnd.intRangeAtMost(usize, end, len);
    return .{
        .start = 0,
        .end = end,
        .extent_end = extent_end,
        .closer_len = rnd.intRangeAtMost(usize, 0, 8),
        .from_next_line = rnd.boolean(),
        .label = if (rnd.boolean()) "x" else null,
        .label_source = "g:t",
    };
}
/// Requirement 1.5 written from the text: the interior starts at the match end
/// or at the first line start at or after it, and ends before the closer.
fn referenceInterior(host: types.HostEvent, lines: evidence.LineTable) ?hints.Interior {
    var start = host.end;
    if (host.from_next_line) {
        var found: ?usize = null;
        for (0..lines.count()) |li| {
            if (lines.start(li) >= host.end) {
                found = lines.start(li);
                break;
            }
        }
        start = found orelse return null;
    }
    if (host.extent_end < host.closer_len) return null;
    const end = host.extent_end - host.closer_len;
    if (end <= start) return null;
    return .{ .start = start, .end = end };
}
/// The quadratic line loop that `fullLines` replaces (Requirement 3.4).
fn referenceFullLines(lines: evidence.LineTable, it: hints.Interior) ?struct { usize, usize } {
    var first: ?usize = null;
    var end: ?usize = null;
    for (0..lines.count()) |li| {
        if (lines.start(li) >= it.start and lines.end(li) <= it.end) {
            if (first == null) first = li;
            end = li + 1;
        }
    }
    return .{ first orelse return null, end.? };
}
// Feature: region-hints, Property 1: Interiors follow the rule
test "property: interior equals the reference of Requirement 1.5" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const source = try randomSource(rnd, a);
            const lines = try evidence.lineTable(a, source);
            const host = randomHost(rnd, source.len);
            const got = hints.interior(host, lines);
            const want = referenceInterior(host, lines);
            try testing.expectEqual(want == null, got == null);
            if (want) |w| {
                try testing.expectEqual(w.start, got.?.start);
                try testing.expectEqual(w.end, got.?.end);
            }
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: region-hints, Property 1 (Requirement 3.4): spans are full lines,
// and the binary-search derivation equals the quadratic reference.
test "property: fullLines and fromHostEvents equal the full-line reference" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const source = try randomSource(rnd, a);
            const lines = try evidence.lineTable(a, source);
            const host_list = try a.alloc(types.HostEvent, rnd.intRangeAtMost(usize, 0, 5));
            for (host_list) |*h| h.* = randomHost(rnd, source.len);
            var want_bounds: std.ArrayList(usize) = .empty;
            var want_spans: std.ArrayList([2]usize) = .empty;
            for (host_list) |h| {
                const it = hints.interior(h, lines) orelse continue;
                const ref = referenceFullLines(lines, it);
                const got = hints.fullLines(lines, it);
                try testing.expectEqual(ref == null, got == null);
                const f, const e = ref orelse continue;
                try testing.expectEqual(f, got.?[0]);
                try testing.expectEqual(e, got.?[1]);
                // A full-line span never reaches outside the interior.
                try testing.expect(lines.start(f) >= it.start and lines.end(e - 1) <= it.end);
                try want_bounds.appendSlice(a, &.{ f, e });
                if (h.label != null) try want_spans.append(a, .{ f, e });
            }
            const derived = try hints.fromHostEvents(a, host_list, source, &.{}, .{});
            const sorted = try a.dupe(usize, want_bounds.items);
            std.mem.sort(usize, sorted, {}, std.sort.asc(usize));
            var n: usize = 0;
            for (sorted) |v| {
                if (n == 0 or sorted[n - 1] != v) {
                    sorted[n] = v;
                    n += 1;
                }
            }
            try testing.expectEqualSlices(usize, sorted[0..n], derived.boundaries);
            try testing.expectEqual(want_spans.items.len, derived.spans.len);
            for (want_spans.items, derived.spans) |w, s| {
                try testing.expectEqual(w[0], @as(usize, s.first));
                try testing.expectEqual(w[1], @as(usize, s.end));
            }
        }
    }.prop, .{ .num_runs = 100 });
}
test "innermostSpans: the innermost span wins and an unlabeled gap stays null" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const spans = [_]types.SpanHint{
        .{ .first = 1, .end = 6 },
        .{ .first = 2, .end = 4 },
    };
    const got = try hints.innermostSpans(arena.allocator(), 8, &spans);
    const want = [_]?u32{ null, 0, 1, 1, 0, 0, null, null };
    try testing.expectEqualSlices(?u32, &want, got);
}
