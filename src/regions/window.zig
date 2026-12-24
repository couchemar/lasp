//! Stage 3 helpers: prefix sums, Window bounds and class presence.
//!
//! Every Window sum is a difference of two prefix entries. Class presence in a
//! Window uses one sliding counter per candidate (`ClassWindow`), and presence
//! in a Region one binary search per class (`classPresentInRange`), so stages 2
//! and 3 stay `O(N × C + L × C)`.
const std = @import("std");
const types = @import("types.zig");
/// `out[i]` is the sum of `values[0..i]`; `out.len == values.len + 1`.
pub fn prefixSums(comptime T: type, allocator: std.mem.Allocator, values: []const T) ![]T {
    const out = try allocator.alloc(T, values.len + 1);
    out[0] = 0;
    for (values, 0..) |v, i| out[i + 1] = out[i] + v;
    return out;
}
/// Sum of the values in `[lo, hi)` from a `prefixSums` table.
pub fn rangeSum(comptime T: type, prefix: []const T, lo: usize, hi: usize) T {
    return prefix[hi] - prefix[lo];
}
pub const Bounds = struct { lo: usize, hi: usize };
/// The half-open line range `[lo, hi)` of the Window around 0-based `line`:
/// `window / 2` lines each side, clipped to the file and to hint boundaries.
/// `lo` and `hi` never decrease as `line` grows, which `ClassWindow` relies on.
pub fn windowBounds(line: usize, window: u32, line_count: usize, hints: types.Hints) Bounds {
    const radius: usize = window / 2;
    var lo = line -| radius;
    var hi = @min(line_count, line + radius + 1);
    if (hints.boundaries.len > 0) {
        var lower: usize = 0;
        var upper: usize = line_count;
        for (hints.boundaries) |b| {
            if (b <= line and b > lower) lower = b;
            if (b > line and b < upper) upper = b;
        }
        lo = @max(lo, lower);
        hi = @min(hi, upper);
        if (hi < lo) hi = lo;
    }
    return .{ .lo = lo, .hi = hi };
}
/// Whether the sorted start lines `starts` hold a line in `[lo, hi)`.
pub fn classPresentInRange(starts: []const u32, lo: usize, hi: usize) bool {
    const first = std.sort.lowerBound(u32, starts, lo, struct {
        fn order(target: usize, item: u32) std.math.Order {
            return std.math.order(target, item);
        }
    }.order);
    return first < starts.len and starts[first] < hi;
}
/// Sliding count of the Equivalence_Classes with a start line inside the
/// current Window. Calls to `advance` must not decrease `lo` or `hi`.
pub const ClassWindow = struct {
    const Entry = struct { line: u32, class: u32 };
    entries: []const Entry,
    counts: []u32,
    present: u32 = 0,
    added: usize = 0,
    removed: usize = 0,
    pub fn init(allocator: std.mem.Allocator, classes: []const types.ClassStarts) !ClassWindow {
        var total: usize = 0;
        for (classes) |cl| total += cl.starts.len;
        const entries = try allocator.alloc(Entry, total);
        var i: usize = 0;
        for (classes, 0..) |cl, ci| {
            for (cl.starts) |s| {
                entries[i] = .{ .line = s, .class = @intCast(ci) };
                i += 1;
            }
        }
        std.mem.sort(Entry, entries, {}, struct {
            fn lessThan(_: void, a: Entry, b: Entry) bool {
                return a.line < b.line;
            }
        }.lessThan);
        const counts = try allocator.alloc(u32, classes.len);
        @memset(counts, 0);
        return .{ .entries = entries, .counts = counts };
    }
    /// Moves the Window to `[lo, hi)` and returns the number of classes present.
    /// @quint_model("tests/quint/classwindow.qnt")
    pub fn advance(self: *ClassWindow, lo: usize, hi: usize) u32 {
        while (self.added < self.entries.len and self.entries[self.added].line < hi) : (self.added += 1) {
            const c = self.entries[self.added].class;
            if (self.counts[c] == 0) self.present += 1;
            self.counts[c] += 1;
        }
        while (self.removed < self.added and self.entries[self.removed].line < lo) : (self.removed += 1) {
            const c = self.entries[self.removed].class;
            self.counts[c] -= 1;
            if (self.counts[c] == 0) self.present -= 1;
        }
        return self.present;
    }
};
