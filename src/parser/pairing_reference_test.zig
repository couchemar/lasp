const std = @import("std");
const testing = std.testing;

const ref = @import("pairing_reference_test_helpers.zig");
const RefPair = ref.RefPair;
const RefToken = ref.RefToken;

fn tok(text: []const u8) RefToken {
    return .{ .text = text };
}

// witnessSharedCloser: a pair with openers T1, T2 and closer T3; T1 T2 T3 T3
// closes the inner then the outer instance.
test "pairing reference: a shared closer closes the inner then the outer instance" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{.{ .openers = &.{ "T1", "T2" }, .closer = "T3" }};
    const tokens = [_]RefToken{ tok("T1"), tok("T2"), tok("T3"), tok("T3") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{});
    try testing.expectEqualSlices(u32, &.{0}, steps[0].stk);
    try testing.expectEqualSlices(u32, &.{ 0, 1 }, steps[1].stk);
    try testing.expectEqual(@as(?u32, 1), steps[2].closes);
    try testing.expectEqualSlices(u32, &.{0}, steps[2].stk);
    try testing.expectEqual(@as(?u32, 0), steps[3].closes);
    try testing.expectEqualSlices(u32, &.{}, steps[3].stk);
}

// witnessAnchorOverlap: three occurrences of an anchor: instances (1,2) and
// (2,3) share position 2, and the third is a pending call.
test "pairing reference: anchor instances chain and the last is unclosed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{.{}};
    const tokens = [_]RefToken{ tok("T1"), tok("T1"), tok("T1") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{});
    for (steps) |step| try testing.expectEqualSlices(u32, &.{}, step.stk);
    try testing.expectEqual(@as(?u32, 1), ref.anchorClose(&tokens, "T1", 0));
    try testing.expectEqual(@as(?u32, 2), ref.anchorClose(&tokens, "T1", 1));
    try testing.expectEqual(@as(?u32, null), ref.anchorClose(&tokens, "T1", 2));
}

// witnessRecoveryLeavesPendingCall: an owner instance closed past an unclosed
// nest-set instance.
test "pairing reference: recovery leaves the nested instance unclosed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{
        .{ .openers = &.{"T1"}, .closer = "T3" },
        .{ .openers = &.{"T2"}, .closer = "T4" },
    };
    const tokens = [_]RefToken{ tok("T1"), tok("T2"), tok("T3") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{1});
    try testing.expectEqual(@as(?u32, 0), steps[2].closes);
    for (steps) |step| try testing.expect(step.closes != 1);
}

// witnessPendingReturn: a stray closer between an opener and its closer.
test "pairing reference: a stray closer changes nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{
        .{ .openers = &.{"T1"}, .closer = "T3" },
        .{ .openers = &.{"T2"}, .closer = "T4" },
    };
    const tokens = [_]RefToken{ tok("T1"), tok("T4"), tok("T3") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{1});
    try testing.expect(steps[1].pending_return);
    try testing.expectEqualSlices(u32, steps[0].stk, steps[1].stk);
    try testing.expectEqual(@as(?u32, 0), steps[2].closes);
}

// witnessNestedHidesSeparator: the separator inside a nested instance is not
// counted for the owner.
test "pairing reference: a separator inside a nested instance is not the owner's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{
        .{ .openers = &.{"("}, .closer = ")" },
        .{ .openers = &.{"["}, .closer = "]" },
    };
    const tokens = [_]RefToken{ tok("("), tok("["), tok(","), tok("]"), tok(")") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{1});
    // The separator's owner is the top of the stack before it: the nested opener.
    try testing.expectEqualSlices(u32, &.{ 0, 1 }, steps[1].stk);
    try testing.expectEqual(@as(u32, 1), steps[1].stk[steps[1].stk.len - 1]);
}

// witnessScopeOwnLast: a match whose last token opens the scope pair.
test "pairing reference: an opener of the scope pair is its own scope" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{.{ .openers = &.{"T1"}, .closer = "T2" }};
    const tokens = [_]RefToken{ tok("T1"), tok("T2") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{});
    try testing.expectEqual(@as(?u32, 0), ref.scopeAt(steps, &tokens, &pairs, 0, 0));
    try testing.expectEqual(@as(?u32, null), ref.scopeAt(steps, &tokens, &pairs, 0, 1));
}

// witnessScopeSharedCloser: the scope pair has two openers, and the inner closer
// leaves the outer instance as the scope.
test "pairing reference: the inner closer leaves the outer scope" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{.{ .openers = &.{ "T1", "T2" }, .closer = "T3" }};
    const tokens = [_]RefToken{ tok("T1"), tok("T2"), tok("T3"), tok("W") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{});
    // The closer pops the inner instance; the outer stays the scope.
    try testing.expectEqual(@as(?u32, 0), ref.scopeAt(steps, &tokens, &pairs, 0, 2));
    try testing.expectEqual(@as(?u32, 0), ref.scopeAt(steps, &tokens, &pairs, 0, 3));
}

// witnessSameInstancesTwoSeparators: two separators, the same instance, two
// different separator counts.
test "pairing reference: only separator counts read the separator" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_]RefPair{.{ .openers = &.{"("}, .closer = ")" }};
    const tokens = [_]RefToken{ tok("("), tok(","), tok(")") };
    const steps = try ref.stepPairing(a, &tokens, &pairs, 0, &.{});
    const stk_with_comma = steps[2].stk.len;
    const stk_with_semicolon = stk_with_comma;
    try testing.expectEqual(stk_with_semicolon, @as(usize, 0));
    var comma_count: usize = 0;
    var semicolon_count: usize = 0;
    for (tokens, 0..) |t, i| {
        if (i == 0 or steps[i - 1].stk.len == 0) continue;
        if (t.text) |text| {
            if (std.mem.eql(u8, text, ",")) comma_count += 1;
            if (std.mem.eql(u8, text, ";")) semicolon_count += 1;
        }
    }
    try testing.expectEqual(@as(usize, 1), comma_count);
    try testing.expectEqual(@as(usize, 0), semicolon_count);
}
