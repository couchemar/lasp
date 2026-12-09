//! Test-only ITF (Apalache trace format, ADR-015) decoder for the Quint replay.
//! Never imported by a production module.
//!
//! Integers arrive as `{"#bigint": "n"}`, tuples as `{"#tup": [...]}`, sets as
//! `{"#set": [...]}`, maps as `{"#map": [[k, v], ...]}` and variants as
//! `{"tag": "T", "value": v}`. `std.json` parses the file; this layer unwraps
//! those encodings.

const std = @import("std");

pub const Trace = struct { states: []const std.json.Value };

/// Prints the detail and returns `error.InvalidTrace`.
pub fn invalid(comptime fmt: []const u8, args: anytype) error{InvalidTrace} {
    std.debug.print("InvalidTrace: " ++ fmt ++ "\n", args);
    return error.InvalidTrace;
}

fn object(v: std.json.Value) !std.json.ObjectMap {
    return switch (v) {
        .object => |o| o,
        else => invalid("expected an object", .{}),
    };
}

/// The `states` array of a trace object.
pub fn parseTrace(arena: std.mem.Allocator, bytes: []const u8) !Trace {
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{}) catch
        return invalid("trace is not JSON", .{});
    const states = (try object(root)).get("states") orelse return invalid("missing 'states'", .{});
    return .{ .states = switch (states) {
        .array => |a| a.items,
        else => return invalid("'states' is not an array", .{}),
    } };
}

/// `{"#bigint": "n"}` as an i64.
pub fn int(v: std.json.Value) !i64 {
    const big = (try object(v)).get("#bigint") orelse return invalid("expected #bigint", .{});
    const text = switch (big) {
        .string => |s| s,
        else => return invalid("#bigint is not a string", .{}),
    };
    return std.fmt.parseInt(i64, text, 10) catch invalid("#bigint is not an i64", .{});
}

/// A record field.
pub fn field(v: std.json.Value, name: []const u8) !std.json.Value {
    return (try object(v)).get(name) orelse invalid("missing field '{s}'", .{name});
}

fn tagged(v: std.json.Value, tag: []const u8) ![]const std.json.Value {
    const inner = (try object(v)).get(tag) orelse return invalid("expected {s}", .{tag});
    return switch (inner) {
        .array => |a| a.items,
        else => invalid("{s} is not an array", .{tag}),
    };
}

/// A Quint list: a plain JSON array.
pub fn list(v: std.json.Value) ![]const std.json.Value {
    return switch (v) {
        .array => |a| a.items,
        else => invalid("expected a list", .{}),
    };
}
/// A Quint bool: a plain JSON boolean.
pub fn boolean(v: std.json.Value) !bool {
    return switch (v) {
        .bool => |b| b,
        else => invalid("expected a bool", .{}),
    };
}
/// `{"#tup": [...]}`.
pub fn tuple(v: std.json.Value) ![]const std.json.Value {
    return tagged(v, "#tup");
}

/// `{"#set": [...]}`.
pub fn set(v: std.json.Value) ![]const std.json.Value {
    return tagged(v, "#set");
}

/// `{"#map": [[k, v], ...]}` as the list of pairs.
pub fn mapPairs(v: std.json.Value) ![]const std.json.Value {
    return tagged(v, "#map");
}

/// The `tag` of a variant.
pub fn variantTag(v: std.json.Value) ![]const u8 {
    const tag = (try object(v)).get("tag") orelse return invalid("expected a variant tag", .{});
    return switch (tag) {
        .string => |s| s,
        else => invalid("variant tag is not a string", .{}),
    };
}

/// `mbt::actionTaken` of a state (empty for anonymous actions).
pub fn actionTaken(state: std.json.Value) ![]const u8 {
    const v = try field(state, "mbt::actionTaken");
    return switch (v) {
        .string => |s| s,
        else => invalid("mbt::actionTaken is not a string", .{}),
    };
}

// --- Tests on literal ITF fragments ---

test "ITF: parses states and reads a bigint" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const trace = try parseTrace(arena.allocator(),
        \\{ "vars": ["n"], "states": [ { "#meta": {"index": 0}, "n": {"#bigint": "42"} } ] }
    );
    try std.testing.expectEqual(@as(usize, 1), trace.states.len);
    try std.testing.expectEqual(@as(i64, 42), try int(try field(trace.states[0], "n")));
}

test "ITF: reads tuple, set, map and variant" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{ "t": {"#tup": [{"#bigint": "1"}, {"#bigint": "2"}]},
        \\  "s": {"#set": [{"#bigint": "3"}]},
        \\  "m": {"#map": [[{"#bigint": "1"}, {"#bigint": "2"}]]},
        \\  "x": {"tag": "Explained", "value": {"#bigint": "0"}} }
    , .{});
    try std.testing.expectEqual(@as(usize, 2), (try tuple(try field(v, "t"))).len);
    try std.testing.expectEqual(@as(usize, 1), (try set(try field(v, "s"))).len);
    try std.testing.expectEqual(@as(usize, 1), (try mapPairs(try field(v, "m"))).len);
    try std.testing.expectEqualStrings("Explained", try variantTag(try field(v, "x")));
}

test "ITF: reads list and bool; other shapes are InvalidTrace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const v = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), "{\"l\": [true, false], \"b\": true, \"n\": 1}", .{});
    const items = try list(try field(v, "l"));
    try std.testing.expectEqual(@as(usize, 2), items.len);
    try std.testing.expect(try boolean(items[0]));
    try std.testing.expect(!try boolean(items[1]));
    try std.testing.expectError(error.InvalidTrace, list(try field(v, "n")));
    try std.testing.expectError(error.InvalidTrace, boolean(try field(v, "n")));
}
test "ITF: reads mbt keys and tolerates the repeated vars quirk" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const trace = try parseTrace(arena.allocator(),
        \\{ "vars": ["x", "mbt::actionTaken", "mbt::nondetPicks", "mbt::actionTaken", "mbt::nondetPicks"],
        \\  "states": [ { "x": {"#bigint": "0"}, "mbt::actionTaken": "advance", "mbt::nondetPicks": {} } ] }
    );
    try std.testing.expectEqualStrings("advance", try actionTaken(trace.states[0]));
}

test "ITF: malformed input is InvalidTrace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.InvalidTrace, parseTrace(a, "{ not json"));
    try std.testing.expectError(error.InvalidTrace, parseTrace(a, "{}"));
    try std.testing.expectError(error.InvalidTrace, int(.null));
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"n\": 1}", .{});
    try std.testing.expectError(error.InvalidTrace, int(try field(v, "n")));
    try std.testing.expectError(error.InvalidTrace, field(v, "missing"));
    try std.testing.expectError(error.InvalidTrace, variantTag(v));
    const bad = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"n\": {\"#bigint\": \"x\"}}", .{});
    try std.testing.expectError(error.InvalidTrace, int(try field(bad, "n")));
}
