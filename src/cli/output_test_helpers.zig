const events = @import("../parser/events.zig");
const std = @import("std");
pub const test_caps_a = [_]events.CaptureEntry{.{ .field_name = "name", .value = "a" }};
pub const test_caps_b = [_]events.CaptureEntry{.{ .field_name = "name", .value = "b" }};

pub fn testEvent(comptime name: []const u8) events.StructuralEvent {
    const caps: []const events.CaptureEntry = if (comptime std.mem.eql(u8, name, "a")) &test_caps_a else &test_caps_b;
    return .{
        .type_name = "function",
        .captures = caps,
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .int_fields = &.{},
    };
}

const json = @import("../output/json.zig");
const output = @import("output.zig");
const Payload = output.Payload;
const Framing = output.Framing;

/// Renders `payload` in `framing`, then the expected bytes via `expect_fn`
/// (the underlying serializer) plus `suffix`, and compares.
pub fn expectCell(payload: Payload, framing: Framing, comptime which: enum { events, tokens, dir }, suffix: []const u8) !void {
    const a = std.testing.allocator;
    var got: std.Io.Writer.Allocating = .init(a);
    defer got.deinit();
    try output.write(&got.writer, payload, framing);
    var want: std.Io.Writer.Allocating = .init(a);
    defer want.deinit();
    switch (which) {
        .events => {
            const p = payload.events;
            if (framing == .jsonl)
                try json.serializeEventsNdjson(p.list, p.include_alternatives, &want.writer)
            else
                try json.serializeEventsWithAlternatives(p.list, p.include_alternatives, &want.writer);
        },
        .tokens => {
            if (framing == .jsonl)
                try json.serializeTokensNdjson(payload.tokens, &want.writer)
            else
                try json.serializeTokens(payload.tokens, &want.writer);
        },
        .dir => {
            const p = payload.dir_results;
            if (framing == .jsonl)
                try json.serializeDirResultsNdjson(p.entries, p.include_alternatives, &want.writer)
            else
                try json.serializeDirResults(p.entries, p.include_alternatives, &want.writer);
        },
    }
    try want.writer.writeAll(suffix);
    try std.testing.expectEqualStrings(want.written(), got.written());
}
