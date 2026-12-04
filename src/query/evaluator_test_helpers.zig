const events_mod = @import("../parser/events.zig");
const std = @import("std");
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const IntegerField = events_mod.IntegerField;
const filter_mod = @import("filter.zig");
const AttributeCondition = filter_mod.AttributeCondition;
const ComparisonOp = filter_mod.ComparisonOp;
const AttributeValue = filter_mod.AttributeValue;
const ev = @import("evaluator.zig");

pub const cap_names_pool = [_][]const u8{ "name", "kind", "callee" };
pub const int_names_pool = [_][]const u8{ "args", "level" };
pub const string_pool = [_][]const u8{ "deadline", "test_deadline", "foo", "client.export_quotes", "other", "" };
pub const type_pool = [_][]const u8{ "function", "call", "import" };

pub fn makeEvent(type_name: []const u8, captures: []const CaptureEntry, confidence: f32) StructuralEvent {
    return .{
        .type_name = type_name,
        .captures = captures,
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = confidence,
    };
}

pub fn makeEventFull(type_name: []const u8, caps: []const CaptureEntry, ints: []const IntegerField, confidence: f32) StructuralEvent {
    return .{
        .type_name = type_name,
        .captures = caps,
        .int_fields = ints,
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = confidence,
    };
}

/// Independent reference for the PRE-refactor evaluator (the original
/// `matchesCondition`), used only by Property 1.
pub fn refMatchesCondition(event: StructuralEvent, cond: AttributeCondition) bool {
    return switch (cond.op) {
        .eq => blk: {
            if (cond.value == .number) {
                const iv = ev.lookupInt(event.int_fields, cond.field);
                break :blk if (iv) |v| @as(f32, @floatFromInt(v)) == cond.value.number.float else false;
            }
            const cv = ev.lookupCapture(event.captures, cond.field);
            if (cv) |val| break :blk std.mem.eql(u8, val, cond.value.string);
            break :blk false;
        },
        .neq => blk: {
            if (cond.value == .number) {
                const iv = ev.lookupInt(event.int_fields, cond.field);
                break :blk if (iv) |v| @as(f32, @floatFromInt(v)) != cond.value.number.float else true;
            }
            const cv = ev.lookupCapture(event.captures, cond.field);
            if (cv) |val| break :blk !std.mem.eql(u8, val, cond.value.string);
            break :blk true;
        },
        .gt => blk: {
            const threshold = cond.value.number.float;
            if (ev.lookupInt(event.int_fields, cond.field)) |v| break :blk @as(f32, @floatFromInt(v)) > threshold;
            if (std.mem.eql(u8, cond.field, "confidence")) break :blk event.confidence > threshold;
            const cv = ev.lookupCapture(event.captures, cond.field);
            if (cv) |val| {
                const parsed = std.fmt.parseFloat(f32, val) catch break :blk false;
                break :blk parsed > threshold;
            }
            break :blk false;
        },
        .contains, .prefix, .suffix, .gte, .lt, .lte => unreachable,
    };
}

pub fn eventFromSeed(alloc: std.mem.Allocator, seed: u8, idx: usize) !StructuralEvent {
    const tn = type_pool[(seed +% @as(u8, @intCast(idx * 3))) % type_pool.len];
    const confidence: f32 = @as(f32, @floatFromInt(seed % 11)) / 10.0;
    // Deterministic capture/int presence from seed bits.
    const have_cap = (@as(u16, seed) >> @intCast(@as(u4, @intCast((idx % 8) + 1)))) & 1 == 1;
    const have_int = (@as(u16, seed) >> @intCast(@as(u4, @intCast(idx % 8)))) & 1 == 1;
    const caps_slice = if (have_cap) blk: {
        const caps = try alloc.alloc(CaptureEntry, 1);
        caps[0] = .{ .field_name = cap_names_pool[idx % cap_names_pool.len], .value = string_pool[(seed +% @as(u8, @intCast(idx))) % string_pool.len] };
        break :blk caps;
    } else &[_]CaptureEntry{};
    const ints_slice = if (have_int) blk: {
        const ints = try alloc.alloc(IntegerField, 1);
        ints[0] = .{ .field_name = int_names_pool[idx % int_names_pool.len], .value = seed };
        break :blk ints;
    } else &[_]IntegerField{};
    return makeEventFull(tn, caps_slice, ints_slice, confidence);
}

pub fn condFromSeed(seed: u8, idx: usize) !AttributeCondition {
    // 0..2: legacy ops; 3..5: substring ops (only used by later properties).
    const op: ComparisonOp = switch (seed % 6) {
        0 => .eq,
        1 => .neq,
        2 => .gt,
        3 => .contains,
        4 => .prefix,
        else => .suffix,
    };
    const field = switch (op) {
        .gt => if (idx % 2 == 0) "confidence" else int_names_pool[idx % int_names_pool.len],
        .contains, .prefix, .suffix => cap_names_pool[idx % cap_names_pool.len],
        else => if (idx % 3 == 0) int_names_pool[idx % int_names_pool.len] else cap_names_pool[idx % cap_names_pool.len],
    };
    const value: AttributeValue = switch (op) {
        .gt => .{ .number = .{ .float = @as(f32, @floatFromInt(seed % 10)) } },
        .contains, .prefix, .suffix => .{ .string = string_pool[(seed +% @as(u8, @intCast(idx * 2))) % string_pool.len] },
        else => if (idx % 3 == 0) .{ .number = .{ .float = @as(f32, @floatFromInt(seed % 10)) } } else .{ .string = string_pool[(seed +% @as(u8, @intCast(idx))) % string_pool.len] },
    };
    return .{ .field = field, .op = op, .value = value };
}

pub fn makePosEvent(line: usize, col: usize, start: usize, end: usize) StructuralEvent {
    return .{
        .type_name = "function",
        .captures = &.{},
        .start = start,
        .end = end,
        .line = line,
        .col = col,
        .confidence = 1.0,
    };
}

pub fn runOne(event: StructuralEvent, cond: AttributeCondition) !bool {
    const events = [_]StructuralEvent{event};
    const conds = [_]AttributeCondition{cond};
    const result = try ev.evaluate(&events, .{ .type_selector = .wildcard, .conditions = &conds }, std.testing.allocator);
    defer std.testing.allocator.free(result);
    return result.len == 1;
}
