const events = @import("../parser/events.zig");
const minish = @import("minish");
const std = @import("std");
const StructuralEvent = events.StructuralEvent;

pub const gen_event_count = 5;
pub const gen_type_names = [_][]const u8{ "function", "call", "Function", "CALL" };

pub fn ev(start: usize, end: usize, region_end: ?usize) StructuralEvent {
    return .{
        .type_name = "function",
        .captures = &.{},
        .start = start,
        .end = end,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .region_end = region_end,
    };
}

pub fn sameEvent(a: StructuralEvent, b: StructuralEvent) bool {
    return a.start == b.start and a.end == b.end and a.region_end == b.region_end and a.line == b.line;
}

/// Seeded events with independent starts and lengths, small ranges so equal
/// starts and equal region lengths occur. `line` holds the stream index (1-based)
/// so ties can be told apart.
pub fn genEvents(seed: u32) [gen_event_count]StructuralEvent {
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    var out: [gen_event_count]StructuralEvent = undefined;
    for (&out, 0..) |*slot, i| {
        const start = rnd.uintLessThan(usize, 6) * 3;
        // A match spans at least one token, so its region is never empty.
        const end = start + 1 + rnd.uintLessThan(usize, 3) * 3;
        const region_end: ?usize = if (rnd.boolean()) end + rnd.uintLessThan(usize, 3) * 3 else null;
        slot.* = ev(start, end, region_end);
        slot.line = i + 1;
        slot.type_name = gen_type_names[rnd.uintLessThan(usize, gen_type_names.len)];
    }
    return out;
}

pub const seed_gen = minish.gen.intRange(u32, 0, 1_000_000);

const LineSpan = @import("enclosing.zig").LineSpan;

/// A one-to-eight byte span at an independent offset (multi-byte, may cover
/// several events' regions).
pub fn genSpan(seed: u32) LineSpan {
    var prng = std.Random.DefaultPrng.init(seed +% 0x9e37);
    const rnd = prng.random();
    const start = rnd.uintLessThan(usize, 24);
    return .{ .start = start, .end = start + 1 + rnd.uintLessThan(usize, 8) };
}
