//! Replays checked-in Quint ITF traces against the real region functions.
//! Test-only; no Quint, Node, Java or network at `zig build test` time.
//!
//! Only the discrete rules are replayed (Requirement 4.8): the traces carry
//! integer inputs, and the Zig side uses its real f32 arithmetic. The trace
//! generator keeps inputs away from f32 boundaries.

const itf = @import("itf_test_helpers.zig");
const outcome = @import("outcome.zig");
const std = @import("std");
const types = @import("types.zig");
const window = @import("window.zig");

const traces_dir = "tests/quint/traces";

fn readTrace(arena: std.mem.Allocator, name: []const u8) !itf.Trace {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ traces_dir, name });
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    const bytes = try reader.interface.allocRemaining(arena, .unlimited);
    return itf.parseTrace(arena, bytes);
}

fn outcomeMatches(got: types.Outcome, want: std.json.Value) !bool {
    const tag = try itf.variantTag(want);
    const value = try itf.field(want, "value");
    return switch (got) {
        .prose => std.mem.eql(u8, tag, "Prose"),
        .unknown => std.mem.eql(u8, tag, "Unknown"),
        .explained => |i| std.mem.eql(u8, tag, "Explained") and try itf.int(value) == @as(i64, i),
        .ambiguous => |set| blk: {
            if (!std.mem.eql(u8, tag, "Ambiguous")) break :blk false;
            const items = try itf.set(value);
            if (items.len != set.len) break :blk false;
            for (items) |item| {
                const n = try itf.int(item);
                var found = false;
                for (set) |s| {
                    if (@as(i64, s) == n) found = true;
                }
                if (!found) break :blk false;
            }
            break :blk true;
        },
    };
}

// Mirrors the fixed candidate list in tests/quint/classify.qnt.
const cands = [_]outcome.CandidateWindow{
    .{ .credit = 30, .denom = 40, .observable = true, .k = 3 },
    .{ .credit = 0, .denom = 40, .observable = true, .k = 0 },
    .{ .credit = 10, .denom = 40, .observable = true, .k = 1 },
    .{ .credit = 8, .denom = 0, .observable = true, .k = 2 },
    .{ .credit = 12, .denom = 40, .observable = false, .k = 2 },
};

fn replayClassify(arena: std.mem.Allocator, state: std.json.Value) !bool {
    const labeled_n = try itf.int(try itf.field(state, "labeled"));
    const prose = try itf.int(try itf.field(state, "proseBytes"));
    const expected = try itf.field(state, "expected");
    const labeled: ?u32 = if (labeled_n >= 0) @intCast(labeled_n) else null;
    const params = types.Params{ .min_cov = 0.2, .margin = 0.15, .prose_win = 0.5 };
    const stats = outcome.WindowStats{
        .content = 40,
        .prose = @intCast(prose),
        .candidates = &cands,
    };
    const got = try outcome.classify(arena, params, stats, labeled);
    return outcomeMatches(got, expected);
}

test "Quint golden traces replay against the regions code" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const trace = try readTrace(a, "classify.itf.json");
    try std.testing.expect(trace.states.len > 0);
    for (trace.states, 0..) |state, i| {
        if (!try replayClassify(a, state)) {
            std.debug.print("classify replay mismatch at state {d} (action '{s}')\n", .{ i, try itf.actionTaken(state) });
            return error.ReplayMismatch;
        }
    }

    // Negative control: an altered expected value must be reported as a mismatch.
    const first = trace.states[0];
    const altered = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"tag\":\"Unknown\",\"value\":{\"#tup\":[]}}", .{});
    try std.testing.expect(!try outcomeMatches(.prose, altered));
    _ = first;
}

// OD5-A: the smoothing rule replayed on the real smoothSegmented.
test "Quint smooth trace replays through smoothSegmented" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const trace = try readTrace(a, "smooth.itf.json");
    const in0 = [_]u32{ 0, 1, 0 };
    const in1 = [_]u32{ 1, 1, 0, 0 };
    const inputs = [_][]const u32{ &in0, &in1 };
    for (trace.states) |state| {
        const idx: usize = @intCast(try itf.int(try itf.field(state, "segIdx")));
        const exp = try itf.field(state, "expected");
        const runs = switch (exp) {
            .array => |arr| arr.items,
            else => return error.InvalidTrace,
        };
        var want: std.ArrayList(types.Outcome) = .empty;
        for (runs) |run| {
            const o = try itf.int(try itf.field(run, "o"));
            const n: usize = @intCast(try itf.int(try itf.field(run, "n")));
            const oc: types.Outcome = if (o == 0) .unknown else .prose;
            for (0..n) |_| try want.append(a, oc);
        }
        const input = try a.alloc(types.Outcome, inputs[idx].len);
        for (inputs[idx], input) |v, *o| o.* = if (v == 0) .unknown else .prose;
        const got = try outcome.smoothSegmented(a, input, 2, &.{});
        try std.testing.expectEqual(want.items.len, got.len);
        for (want.items, got) |x, y| try std.testing.expect(outcome.outcomeEql(x, y));
    }
}

// OD5-B: each ITF step is one advance on a real ClassWindow.
test "Quint classwindow trace replays through the real ClassWindow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const trace = try readTrace(a, "classwindow.itf.json");
    const classes = [_]types.ClassStarts{
        .{ .starts = &[_]u32{ 1, 4 } },
        .{ .starts = &[_]u32{2} },
        .{ .starts = &[_]u32{5} },
    };
    var cw = try window.ClassWindow.init(a, &classes);
    for (trace.states) |state| {
        const lo: usize = @intCast(try itf.int(try itf.field(state, "lo")));
        const hi: usize = @intCast(try itf.int(try itf.field(state, "hi")));
        const want: u32 = @intCast(try itf.int(try itf.field(state, "present")));
        try std.testing.expectEqual(want, cw.advance(lo, hi));
    }
}
