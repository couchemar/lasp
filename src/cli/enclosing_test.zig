const std = @import("std");
const testing = std.testing;
const enclosing = @import("enclosing.zig");
const events = @import("../parser/events.zig");
const minish = @import("minish");
const StructuralEvent = events.StructuralEvent;
const Region = enclosing.Region;
const LineSpan = enclosing.LineSpan;
const LineResult = enclosing.LineResult;
const regionOf = enclosing.regionOf;
const parseLine = enclosing.parseLine;
const lineSpan = enclosing.lineSpan;
const overlaps = enclosing.overlaps;
const innerThan = enclosing.innerThan;
const innermost = enclosing.innermost;
const containing = enclosing.containing;
const H = @import("enclosing_test_helpers.zig");
const ev = H.ev;
const sameEvent = H.sameEvent;
const genEvents = H.genEvents;
const gen_event_count = H.gen_event_count;
const gen_type_names = H.gen_type_names;
const genSpan = H.genSpan;
const seed_gen = H.seed_gen;

test "regionOf: no region_end ends at end; a larger region_end wins" {
    try testing.expectEqual(@as(usize, 10), regionOf(ev(2, 10, null)).end);
    try testing.expectEqual(@as(usize, 20), regionOf(ev(2, 10, 20)).end);
}

test "parseLine: accepts positive decimals, rejects everything else" {
    try testing.expectEqual(@as(?u64, 1), parseLine("1"));
    try testing.expectEqual(@as(?u64, 7), parseLine("007"));
    try testing.expectEqual(@as(?u64, std.math.maxInt(u64)), parseLine("18446744073709551615"));
    try testing.expect(parseLine("0") == null);
    try testing.expect(parseLine("-1") == null);
    try testing.expect(parseLine("abc") == null);
    try testing.expect(parseLine("") == null);
    try testing.expect(parseLine("1.5") == null);
    try testing.expect(parseLine("18446744073709551616") == null);
}

test "lineSpan: empty source, one line, middle line, trailing newline, past end" {
    switch (lineSpan("", 1)) {
        .past_end => |c| try testing.expectEqual(@as(u64, 0), c),
        .span => return error.ShouldHaveFailed,
    }
    const one = lineSpan("abc", 1);
    try testing.expectEqual(@as(usize, 0), one.span.start);
    try testing.expectEqual(@as(usize, 3), one.span.end);
    const two = lineSpan("ab\ncd\n", 2);
    try testing.expectEqual(@as(usize, 3), two.span.start);
    try testing.expectEqual(@as(usize, 6), two.span.end);
    // No phantom line after the final newline.
    switch (lineSpan("ab\n", 2)) {
        .past_end => |c| try testing.expectEqual(@as(u64, 1), c),
        .span => return error.ShouldHaveFailed,
    }
    switch (lineSpan("ab\ncd", 3)) {
        .past_end => |c| try testing.expectEqual(@as(u64, 2), c),
        .span => return error.ShouldHaveFailed,
    }
}

test "overlaps: touching edges are excluded, one shared byte is included" {
    const span = LineSpan{ .start = 10, .end = 11 };
    try testing.expect(!overlaps(Region{ .start = 0, .end = 10 }, span)); // ends at span start
    try testing.expect(!overlaps(Region{ .start = 11, .end = 20 }, span)); // starts at span end
    try testing.expect(overlaps(Region{ .start = 10, .end = 20 }, span)); // one shared byte
    try testing.expect(overlaps(Region{ .start = 0, .end = 100 }, span)); // spans several lines
}

test "innermost: shorter region, later start, first in stream on a tie" {
    const span = LineSpan{ .start = 0, .end = 100 };
    const long = ev(0, 90, null);
    const short = ev(10, 20, null);
    try testing.expect(sameEvent(innermost(&.{ long, short }, span).?, short));
    const early = ev(10, 20, null);
    const late = ev(30, 40, null);
    try testing.expect(sameEvent(innermost(&.{ early, late }, span).?, late)); // same length, later start
    const first = ev(10, 20, null);
    const second = ev(10, 20, null);
    try testing.expect(sameEvent(innermost(&.{ first, second }, span).?, first)); // full tie: first seen
    try testing.expect(innermost(&.{ev(200, 210, null)}, span) == null);
}

test "containing: outermost first and last equals innermost" {
    const span = LineSpan{ .start = 15, .end = 16 };
    const outer = ev(0, 90, null);
    const inner = ev(10, 20, null);
    const list = try containing(testing.allocator, &.{ outer, inner }, span);
    defer testing.allocator.free(list);
    try testing.expectEqual(@as(usize, 2), list.len);
    try testing.expect(sameEvent(list[0], outer)); // outermost first
    try testing.expect(sameEvent(list[list.len - 1], inner));
    try testing.expect(sameEvent(innermost(&.{ outer, inner }, span).?, list[list.len - 1]));
}

// --- Feature: enclosing-lookup, Property 1 ---
test "property: containment matches the oracle" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            const span = genSpan(seed);
            const events_list = genEvents(seed);
            const got = try containing(testing.allocator, &events_list, span);
            defer testing.allocator.free(got);
            // Brute-force oracle: a region overlaps iff it shares a byte.
            var expected: usize = 0;
            for (events_list) |e| {
                const r = regionOf(e);
                var shared = false;
                var p = r.start;
                while (p < r.end) : (p += 1) {
                    if (p >= span.start and p < span.end) shared = true;
                }
                if (shared) expected += 1;
            }
            try testing.expectEqual(expected, got.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Feature: enclosing-lookup, Property 2 ---
test "property: the single-pass innermost is the last element of the --all list" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            const span = genSpan(seed);
            const events_list = genEvents(seed);
            const list = try containing(testing.allocator, &events_list, span);
            defer testing.allocator.free(list);
            const best = innermost(&events_list, span);
            if (list.len == 0) {
                try testing.expect(best == null);
            } else {
                try testing.expect(sameEvent(best.?, list[list.len - 1]));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Feature: enclosing-lookup, Property 3 ---
test "property: every returned event overlaps the requested line, and no excluded event does" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            const span = genSpan(seed);
            const events_list = genEvents(seed);
            const list = try containing(testing.allocator, &events_list, span);
            defer testing.allocator.free(list);
            for (list) |e| try testing.expect(overlaps(regionOf(e), span));
            for (events_list) |e| {
                const kept = for (list) |k| {
                    if (sameEvent(k, e)) break true;
                } else false;
                try testing.expectEqual(overlaps(regionOf(e), span), kept);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Feature: enclosing-lookup, Property 4 ---
test "property: filter-then-rank equals rank-then-filter, and innermost ranks the filtered set" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            const span = genSpan(seed);
            const events_list = genEvents(seed);
            // The same case-insensitive type match `--node` applies before ranking.
            const wanted = if (seed % 2 == 0) "function" else "CALL";
            var kept: [gen_event_count]StructuralEvent = undefined;
            var n: usize = 0;
            for (events_list) |e| {
                if (std.ascii.eqlIgnoreCase(e.type_name, wanted)) {
                    kept[n] = e;
                    n += 1;
                }
            }
            const filtered_first = try containing(testing.allocator, kept[0..n], span);
            defer testing.allocator.free(filtered_first);
            const full = try containing(testing.allocator, &events_list, span);
            defer testing.allocator.free(full);
            // Rank first, then drop other types: same sequence.
            var idx: usize = 0;
            for (full) |e| {
                if (!std.ascii.eqlIgnoreCase(e.type_name, wanted)) continue;
                try testing.expect(idx < filtered_first.len);
                try testing.expect(sameEvent(e, filtered_first[idx]));
                idx += 1;
            }
            try testing.expectEqual(filtered_first.len, idx);
            const best = innermost(kept[0..n], span);
            if (filtered_first.len == 0) {
                try testing.expect(best == null);
            } else {
                try testing.expect(sameEvent(best.?, filtered_first[filtered_first.len - 1]));
            }
        }
    }.prop, .{ .num_runs = 100 });
}
test "property: containing orders outermost first and keeps reverse stream order on exact ties" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            const span = genSpan(seed);
            const events_list = genEvents(seed);
            const list = try containing(testing.allocator, &events_list, span);
            defer testing.allocator.free(list);
            if (list.len < 2) return;
            for (list[0 .. list.len - 1], list[1..]) |a, b| {
                try testing.expect(!innerThan({}, a, b)); // never more inner before less inner
                if (!innerThan({}, b, a)) {
                    // Equal start and region length: the earlier stream event is the inner one.
                    try testing.expect(a.line > b.line);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Feature: enclosing-lookup, Property 5 ---
test "property: lineSpan agrees with a line-splitting oracle" {
    const tuple_gen = comptime minish.gen.tuple2(u8, u8, minish.gen.intRange(u8, 0, 255), minish.gen.intRange(u8, 0, 255));
    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            // Build a source of 'a' and '\n' from the seed bits.
            var buf: [16]u8 = undefined;
            const len: usize = vals[0] % 16;
            for (0..len) |i| {
                buf[i] = if ((vals[1] >> @intCast(i % 8)) & 1 == 0) 'a' else '\n';
            }
            const source = buf[0..len];
            const line: u64 = (vals[0] % 20) + 1;
            // Oracle: split on '\n', drop a trailing empty segment.
            var count: u64 = 0;
            var start: usize = 0;
            var i: usize = 0;
            var expected: ?LineSpan = null;
            while (i < source.len) {
                if (source[i] == '\n') {
                    count += 1;
                    if (count == line) expected = .{ .start = start, .end = i + 1 };
                    start = i + 1;
                }
                i += 1;
            }
            if (start < source.len) {
                count += 1;
                if (count == line) expected = .{ .start = start, .end = source.len };
            }
            switch (lineSpan(source, line)) {
                .span => |s| try testing.expect(expected != null and s.start == expected.?.start and s.end == expected.?.end),
                .past_end => |c| try testing.expectEqual(count, c),
            }
        }
    }.prop, .{ .num_runs = 100 });
}
