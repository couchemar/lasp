const std = @import("std");
const testing = std.testing;
const events_mod = @import("events.zig");

const Alternative = events_mod.Alternative;
const CaptureEntry = events_mod.CaptureEntry;
const StructuralEvent = events_mod.StructuralEvent;
const captureValue = events_mod.captureValue;
const computeConfidence = events_mod.computeConfidence;

// Feature: competing-candidate-emission, Unit: Alternative type and default
// **Validates: Requirements 3.1, 5.1**
test "StructuralEvent: alternatives defaults to empty" {
    const ev = StructuralEvent{
        .type_name = "t",
        .captures = &.{},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    try testing.expectEqual(@as(usize, 0), ev.alternatives.len);
}

test "Alternative: constructs and reads back" {
    const alt = Alternative{
        .type_name = "call",
        .confidence = 0.4,
        .captures = &.{.{ .field_name = "callee", .value = "foo" }},
    };
    try testing.expectEqualStrings("call", alt.type_name);
    try testing.expectApproxEqRel(@as(f32, 0.4), alt.confidence, 0.001);
    try testing.expectEqual(@as(usize, 1), alt.captures.len);
    try testing.expectEqualStrings("callee", alt.captures[0].field_name);
    try testing.expectEqualStrings("foo", alt.captures[0].value);
}
