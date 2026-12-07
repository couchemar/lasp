const minish = @import("minish");
const specificity = @import("specificity.zig");
const std = @import("std");
const testing = std.testing;
const gen = minish.gen;

test "weight: examples" {
    try testing.expectEqual(@as(?f32, 1.0), specificity.weight(1, 0));
    try testing.expectEqual(@as(?f32, 0.0), specificity.weight(5, 5));
    try testing.expectEqual(@as(?f32, null), specificity.weight(0, 0));
    try testing.expectEqual(@as(?f32, null), specificity.weight(0, 7));
    // n_fire_other above N_other clamps to N_other.
    try testing.expectEqual(@as(?f32, 0.0), specificity.weight(3, 9));
}

test "hashHex: sixteen lowercase digits" {
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("0000000000000000", specificity.hashHex(0, &buf));
    try testing.expectEqualStrings("00000000000000ff", specificity.hashHex(255, &buf));
    try testing.expectEqualStrings("ffffffffffffffff", specificity.hashHex(std.math.maxInt(u64), &buf));
    try testing.expectEqualStrings("af4df0349d82fd39", specificity.hashHex(0xaf4df0349d82fd39, &buf));
}

// Feature: pattern-specificity, Property 3: The weight formula is bounded and monotone
test "property: weight is bounded and monotone" {
    const tuple_gen = comptime gen.tuple3(
        u16,
        u16,
        u16,
        gen.intRange(u16, 0, 5000),
        gen.intRange(u16, 0, 5000),
        gen.intRange(u16, 0, 5000),
    );
    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u16, u16, u16 }) !void {
            const n: u64 = @as(u64, vals[0]) + 1;
            const x = @as(u64, vals[1]) % (n + 1);
            const y = @as(u64, vals[2]) % (n + 1);
            const a = @min(x, y);
            const b = @max(x, y);
            const wa = specificity.weight(n, a).?;
            const wb = specificity.weight(n, b).?;
            try testing.expect(wa >= 0.0 and wa <= 1.0);
            try testing.expect(wb >= 0.0 and wb <= 1.0);
            try testing.expectEqual(@as(f32, 1.0), specificity.weight(n, 0).?);
            try testing.expect(wa >= wb);
            try testing.expectEqual(@as(?f32, null), specificity.weight(0, x));
        }
    }.prop, .{ .num_runs = 100 });
}
