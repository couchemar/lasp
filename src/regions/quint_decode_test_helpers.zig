//! Test-only decoders from ITF values (see `itf_test_helpers.zig`) to the real
//! regions types. Never imported by a production module. Every function
//! returns `error.InvalidTrace` (with a printed detail, through
//! `itf.invalid`) on a missing key, a wrong shape or an out-of-range integer.
//! The model's numeric domains are not copied: the parameter denominator,
//! candidate list and outcomes all come from the trace; only the structural
//! limits (`max_candidates`, `max_outcomes`) and the `types.Params` ranges of
//! the real code appear here. The shape checks come from `itf_test_helpers.zig`,
//! which shares `json_test_helpers.zig` with the Alloy decoder.
const itf = @import("itf_test_helpers.zig");
const outcome = @import("outcome.zig");
const std = @import("std");
const types = @import("types.zig");

const max_candidates = 5;
const max_outcomes = 12;

fn u32Of(v: std.json.Value, what: []const u8) !u32 {
    const n = try itf.int(v);
    if (n < 0 or n > std.math.maxInt(u32)) return itf.invalid("{s} is outside u32: {d}", .{ what, n });
    return @intCast(n);
}

/// `{num, den}` of one parameter: `num / den` with `den > 0` and the quotient in 0..`max`
/// (the `types.Params` range of the parameter).
fn fraction(input: std.json.Value, name: []const u8, max: i64) !f32 {
    const num = try itf.int(try itf.field(input, name));
    const den = try itf.int(try itf.field(input, "den"));
    if (den <= 0) return itf.invalid("den must be positive: {d}", .{den});
    if (num < 0 or num > den * max) return itf.invalid("{s} = {d}/{d} is outside 0..{d}", .{ name, num, den, max });
    return @as(f32, @floatFromInt(num)) / @as(f32, @floatFromInt(den));
}

/// `min_cov`, `margin`, `prose_win` and `class_hint` from an Input record
/// (`minCov`, `margin`, `proseWin`, `classHint` over `den`); other fields keep
/// the `types.Params` defaults.
pub fn decodeParams(input: std.json.Value) !types.Params {
    return .{
        .min_cov = try fraction(input, "minCov", 1),
        .margin = try fraction(input, "margin", 1),
        .prose_win = try fraction(input, "proseWin", 1),
        .class_hint = try fraction(input, "classHint", 10),
    };
}

/// A list of 1 to 5 `{credit, denom, observable, k}` records.
pub fn decodeCandidates(arena: std.mem.Allocator, v: std.json.Value) ![]outcome.CandidateWindow {
    const items = try itf.list(v);
    if (items.len < 1 or items.len > max_candidates) return itf.invalid("candidate count {d} is outside 1..{d}", .{ items.len, max_candidates });
    const out = try arena.alloc(outcome.CandidateWindow, items.len);
    for (items, out) |item, *cw| {
        const credit = try u32Of(try itf.field(item, "credit"), "credit");
        const denom = try u32Of(try itf.field(item, "denom"), "denom");
        const k = try u32Of(try itf.field(item, "k"), "k");
        if (denom == 0 or credit > denom) return itf.invalid("credit {d} exceeds denom {d}", .{ credit, denom });
        if (k != 0 and k != 1 and k != 3 and k != 7) return itf.invalid("k {d} is not in {{0, 1, 3, 7}}", .{k});
        cw.* = .{
            .credit = @floatFromInt(credit),
            .denom = denom,
            .observable = try itf.boolean(try itf.field(item, "observable")),
            .k = k,
        };
    }
    return out;
}

/// `labeled`: -1 for none, else an index below `count`.
pub fn decodeLabeled(v: std.json.Value, count: usize) !?u32 {
    const n = try itf.int(v);
    if (n == -1) return null;
    if (n < 0 or n >= count) return itf.invalid("labeled index {d} is outside the {d} candidates", .{ n, count });
    return @intCast(n);
}

/// The window sums of an Input record: `content`, `prose` and `cands`.
pub fn decodeStats(arena: std.mem.Allocator, input: std.json.Value) !outcome.WindowStats {
    const content = try u32Of(try itf.field(input, "content"), "content");
    const prose = try u32Of(try itf.field(input, "prose"), "prose");
    if (prose > content) return itf.invalid("prose {d} exceeds content {d}", .{ prose, content });
    return .{
        .content = content,
        .prose = prose,
        .candidates = try decodeCandidates(arena, try itf.field(input, "cands")),
    };
}

/// `Explained(i) | Ambiguous(Set[int]) | Unknown | Prose`.
pub fn decodeOutcome(arena: std.mem.Allocator, v: std.json.Value) !types.Outcome {
    const tag = try itf.variantTag(v);
    if (std.mem.eql(u8, tag, "Prose")) return .prose;
    if (std.mem.eql(u8, tag, "Unknown")) return .unknown;
    const value = try itf.field(v, "value");
    if (std.mem.eql(u8, tag, "Explained")) return .{ .explained = try u32Of(value, "Explained index") };
    if (std.mem.eql(u8, tag, "Ambiguous")) {
        const items = try itf.set(value);
        if (items.len < 2) return itf.invalid("Ambiguous needs at least two candidates, got {d}", .{items.len});
        const out = try arena.alloc(u32, items.len);
        for (items, out) |item, *o| o.* = try u32Of(item, "Ambiguous index");
        return .{ .ambiguous = out };
    }
    return itf.invalid("unknown Outcome tag '{s}'", .{tag});
}

/// A list of 1 to 12 Outcomes.
pub fn decodeOutcomeList(arena: std.mem.Allocator, v: std.json.Value) ![]types.Outcome {
    const items = try itf.list(v);
    if (items.len < 1 or items.len > max_outcomes) return itf.invalid("outcome count {d} is outside 1..{d}", .{ items.len, max_outcomes });
    const out = try arena.alloc(types.Outcome, items.len);
    for (items, out) |item, *o| o.* = try decodeOutcome(arena, item);
    return out;
}

/// `hysteresis`: an integer of at least 1.
pub fn decodeHysteresis(v: std.json.Value) !u32 {
    const n = try u32Of(v, "hysteresis");
    if (n < 1) return itf.invalid("hysteresis must be at least 1", .{});
    return n;
}

/// Boundaries: strictly increasing, each in `1..len-1`.
pub fn decodeBoundaries(arena: std.mem.Allocator, v: std.json.Value, len: usize) ![]usize {
    const items = try itf.list(v);
    const out = try arena.alloc(usize, items.len);
    var prev: usize = 0;
    for (items, out) |item, *b| {
        const n = try itf.int(item);
        if (n < 1 or n >= len or n <= prev) return itf.invalid("boundary {d} is not strictly increasing inside 1..{d}", .{ n, len -| 1 });
        b.* = @intCast(n);
        prev = b.*;
    }
    return out;
}

/// Entries `{line, cls}` sorted by line, grouped by class into `ClassStarts`
/// (classes in ascending order, distinct sorted start lines, empty classes
/// omitted).
pub fn decodeEntries(arena: std.mem.Allocator, v: std.json.Value) ![]types.ClassStarts {
    const items = try itf.list(v);
    var max_class: u32 = 0;
    var prev_line: u32 = 0;
    for (items) |item| {
        const line = try u32Of(try itf.field(item, "line"), "line");
        if (line < prev_line) return itf.invalid("entries are not sorted by line", .{});
        prev_line = line;
        max_class = @max(max_class, try u32Of(try itf.field(item, "cls"), "cls"));
    }
    var groups: std.ArrayList(types.ClassStarts) = .empty;
    var cls: u32 = 0;
    while (cls <= max_class and items.len > 0) : (cls += 1) {
        var starts: std.ArrayList(u32) = .empty;
        entries: for (items) |item| {
            if (try u32Of(try itf.field(item, "cls"), "cls") != cls) continue :entries;
            const line = try u32Of(try itf.field(item, "line"), "line");
            if (starts.items.len == 0 or starts.items[starts.items.len - 1] != line) try starts.append(arena, line);
        }
        if (starts.items.len > 0) try groups.append(arena, .{ .starts = try starts.toOwnedSlice(arena) });
    }
    return groups.toOwnedSlice(arena);
}

fn parse(arena: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
}

test "decode: params divide num by the trace's den" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const v = try parse(arena.allocator(),
        \\{"minCov": {"#bigint": "2"}, "margin": {"#bigint": "1"}, "proseWin": {"#bigint": "4"},
        \\ "classHint": {"#bigint": "0"}, "den": {"#bigint": "8"}}
    );
    const p = try decodeParams(v);
    try std.testing.expectEqual(@as(f32, 0.25), p.min_cov);
    try std.testing.expectEqual(@as(f32, 0.125), p.margin);
    try std.testing.expectEqual(@as(f32, 0.5), p.prose_win);
    try std.testing.expectEqual(@as(f32, 0), p.class_hint);
}

test "decode: malformed params are InvalidTrace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.InvalidTrace, decodeParams(try parse(a, "{}")));
    const zero_den = try parse(a,
        \\{"minCov": {"#bigint": "0"}, "margin": {"#bigint": "0"}, "proseWin": {"#bigint": "0"},
        \\ "classHint": {"#bigint": "0"}, "den": {"#bigint": "0"}}
    );
    try std.testing.expectError(error.InvalidTrace, decodeParams(zero_den));
    const over = try parse(a,
        \\{"minCov": {"#bigint": "9"}, "margin": {"#bigint": "0"}, "proseWin": {"#bigint": "0"},
        \\ "classHint": {"#bigint": "0"}, "den": {"#bigint": "8"}}
    );
    try std.testing.expectError(error.InvalidTrace, decodeParams(over));
}

test "decode: candidates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try parse(a,
        \\[{"credit": {"#bigint": "6"}, "denom": {"#bigint": "8"}, "observable": true, "k": {"#bigint": "3"}},
        \\ {"credit": {"#bigint": "0"}, "denom": {"#bigint": "1"}, "observable": false, "k": {"#bigint": "0"}}]
    );
    const cands = try decodeCandidates(a, v);
    try std.testing.expectEqual(@as(usize, 2), cands.len);
    try std.testing.expectEqual(@as(f32, 6), cands[0].credit);
    try std.testing.expectEqual(@as(u32, 8), cands[0].denom);
    try std.testing.expect(cands[0].observable);
    try std.testing.expectEqual(@as(u32, 3), cands[0].k);
    try std.testing.expect(!cands[1].observable);
}

test "decode: malformed candidates are InvalidTrace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a, "{}")));
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a, "[]")));
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a, "[{}]")));
    // credit above denom
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a,
        \\[{"credit": {"#bigint": "9"}, "denom": {"#bigint": "8"}, "observable": true, "k": {"#bigint": "3"}}]
    )));
    // k outside {0, 1, 3, 7}
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a,
        \\[{"credit": {"#bigint": "1"}, "denom": {"#bigint": "8"}, "observable": true, "k": {"#bigint": "2"}}]
    )));
    // negative credit
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a,
        \\[{"credit": {"#bigint": "-1"}, "denom": {"#bigint": "8"}, "observable": true, "k": {"#bigint": "1"}}]
    )));
    // observable is not a bool
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a,
        \\[{"credit": {"#bigint": "1"}, "denom": {"#bigint": "8"}, "observable": 1, "k": {"#bigint": "1"}}]
    )));
    // six candidates
    const one = "{\"credit\": {\"#bigint\": \"1\"}, \"denom\": {\"#bigint\": \"8\"}, \"observable\": true, \"k\": {\"#bigint\": \"1\"}}";
    const six = try std.fmt.allocPrint(a, "[{s},{s},{s},{s},{s},{s}]", .{ one, one, one, one, one, one });
    try std.testing.expectError(error.InvalidTrace, decodeCandidates(a, try parse(a, six)));
}

test "decode: labeled and stats" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(@as(?u32, null), try decodeLabeled(try parse(a, "{\"#bigint\": \"-1\"}"), 2));
    try std.testing.expectEqual(@as(?u32, 1), try decodeLabeled(try parse(a, "{\"#bigint\": \"1\"}"), 2));
    try std.testing.expectError(error.InvalidTrace, decodeLabeled(try parse(a, "{\"#bigint\": \"2\"}"), 2));
    try std.testing.expectError(error.InvalidTrace, decodeLabeled(try parse(a, "{\"#bigint\": \"-2\"}"), 2));
    const input = try parse(a,
        \\{"cands": [{"credit": {"#bigint": "1"}, "denom": {"#bigint": "2"}, "observable": true, "k": {"#bigint": "1"}}],
        \\ "content": {"#bigint": "4"}, "prose": {"#bigint": "5"}}
    );
    try std.testing.expectError(error.InvalidTrace, decodeStats(a, input));
}

test "decode: outcome variants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect((try decodeOutcome(a, try parse(a, "{\"tag\": \"Prose\", \"value\": {\"#tup\": []}}"))) == .prose);
    try std.testing.expect((try decodeOutcome(a, try parse(a, "{\"tag\": \"Unknown\", \"value\": {\"#tup\": []}}"))) == .unknown);
    const ex = try decodeOutcome(a, try parse(a, "{\"tag\": \"Explained\", \"value\": {\"#bigint\": \"3\"}}"));
    try std.testing.expectEqual(@as(u32, 3), ex.explained);
    const amb = try decodeOutcome(a, try parse(a, "{\"tag\": \"Ambiguous\", \"value\": {\"#set\": [{\"#bigint\": \"0\"}, {\"#bigint\": \"2\"}]}}"));
    try std.testing.expectEqualSlices(u32, &.{ 0, 2 }, amb.ambiguous);
}

test "decode: malformed outcomes are InvalidTrace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.InvalidTrace, decodeOutcome(a, try parse(a, "{}")));
    try std.testing.expectError(error.InvalidTrace, decodeOutcome(a, try parse(a, "{\"tag\": \"Maybe\", \"value\": {\"#tup\": []}}")));
    try std.testing.expectError(error.InvalidTrace, decodeOutcome(a, try parse(a, "{\"tag\": \"Explained\", \"value\": {\"#bigint\": \"-1\"}}")));
    try std.testing.expectError(error.InvalidTrace, decodeOutcome(a, try parse(a, "{\"tag\": \"Explained\"}")));
    try std.testing.expectError(error.InvalidTrace, decodeOutcome(a, try parse(a, "{\"tag\": \"Ambiguous\", \"value\": {\"#set\": [{\"#bigint\": \"0\"}]}}")));
    try std.testing.expectError(error.InvalidTrace, decodeOutcome(a, try parse(a, "{\"tag\": \"Ambiguous\", \"value\": {\"#bigint\": \"0\"}}")));
}

test "decode: outcome list and hysteresis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try decodeOutcomeList(a, try parse(a, "[{\"tag\": \"Prose\", \"value\": {\"#tup\": []}}, {\"tag\": \"Explained\", \"value\": {\"#bigint\": \"1\"}}]"));
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expect(list[0] == .prose);
    try std.testing.expectEqual(@as(u32, 1), list[1].explained);
    try std.testing.expectError(error.InvalidTrace, decodeOutcomeList(a, try parse(a, "[]")));
    try std.testing.expectError(error.InvalidTrace, decodeOutcomeList(a, try parse(a, "{}")));
    try std.testing.expectEqual(@as(u32, 3), try decodeHysteresis(try parse(a, "{\"#bigint\": \"3\"}")));
    try std.testing.expectError(error.InvalidTrace, decodeHysteresis(try parse(a, "{\"#bigint\": \"0\"}")));
    try std.testing.expectError(error.InvalidTrace, decodeHysteresis(try parse(a, "{\"#bigint\": \"-2\"}")));
}

test "decode: boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok = try decodeBoundaries(a, try parse(a, "[{\"#bigint\": \"2\"}, {\"#bigint\": \"5\"}]"), 6);
    try std.testing.expectEqualSlices(usize, &.{ 2, 5 }, ok);
    try std.testing.expectEqual(@as(usize, 0), (try decodeBoundaries(a, try parse(a, "[]"), 1)).len);
    try std.testing.expectError(error.InvalidTrace, decodeBoundaries(a, try parse(a, "{}"), 6));
    try std.testing.expectError(error.InvalidTrace, decodeBoundaries(a, try parse(a, "[{\"#bigint\": \"0\"}]"), 6));
    try std.testing.expectError(error.InvalidTrace, decodeBoundaries(a, try parse(a, "[{\"#bigint\": \"6\"}]"), 6));
    try std.testing.expectError(error.InvalidTrace, decodeBoundaries(a, try parse(a, "[{\"#bigint\": \"3\"}, {\"#bigint\": \"3\"}]"), 6));
}

test "decode: entries group by class" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const groups = try decodeEntries(a, try parse(a,
        \\[{"line": {"#bigint": "1"}, "cls": {"#bigint": "2"}}, {"line": {"#bigint": "1"}, "cls": {"#bigint": "0"}},
        \\ {"line": {"#bigint": "4"}, "cls": {"#bigint": "2"}}, {"line": {"#bigint": "4"}, "cls": {"#bigint": "2"}}]
    ));
    try std.testing.expectEqual(@as(usize, 2), groups.len);
    try std.testing.expectEqualSlices(u32, &.{1}, groups[0].starts);
    try std.testing.expectEqualSlices(u32, &.{ 1, 4 }, groups[1].starts);
    try std.testing.expectEqual(@as(usize, 0), (try decodeEntries(a, try parse(a, "[]"))).len);
}

test "decode: malformed entries are InvalidTrace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.InvalidTrace, decodeEntries(a, try parse(a, "{}")));
    try std.testing.expectError(error.InvalidTrace, decodeEntries(a, try parse(a, "[{\"line\": {\"#bigint\": \"1\"}}]")));
    try std.testing.expectError(error.InvalidTrace, decodeEntries(a, try parse(a, "[{\"line\": {\"#bigint\": \"-1\"}, \"cls\": {\"#bigint\": \"0\"}}]")));
    try std.testing.expectError(error.InvalidTrace, decodeEntries(a, try parse(a,
        \\[{"line": {"#bigint": "4"}, "cls": {"#bigint": "0"}}, {"line": {"#bigint": "1"}, "cls": {"#bigint": "0"}}]
    )));
}
