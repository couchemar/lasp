//! Test-only decoder for the checked-in Alloy solutions (`alloy6 exec -t json`).
//! Never imported by a production module.
//!
//! A solution file (Alloy's JSON layout, written by `tools/alloy_instances.sh` from
//! the XML export) holds `instances[0].values`: atom name -> field name -> list of
//! tuples (each tuple a list of atom names, the owning atom dropped), and
//! `instances[0].skolems`: skolem name -> `{arity, data}`. Atom names look like `Event$0`; the position of an
//! `Idx` atom comes from the `util/ordering` atom `idxOrd/Ord$0` (`First`, `Next`).
//! `std.json` parses the file; this layer reads those relations.

const std = @import("std");

pub const Instance = struct {
    values: std.json.ObjectMap,
    skolems: std.json.ObjectMap,
};

const order_atom = "idxOrd/Ord$0";

/// Prints the detail and returns `error.InvalidInstance`.
pub fn invalid(comptime fmt: []const u8, args: anytype) error{InvalidInstance} {
    std.debug.print("InvalidInstance: " ++ fmt ++ "\n", args);
    return error.InvalidInstance;
}

fn object(v: std.json.Value, what: []const u8) !std.json.ObjectMap {
    return switch (v) {
        .object => |o| o,
        else => invalid("{s} is not an object", .{what}),
    };
}

fn array(v: std.json.Value, what: []const u8) ![]const std.json.Value {
    return switch (v) {
        .array => |a| a.items,
        else => invalid("{s} is not an array", .{what}),
    };
}

/// Decodes one solution file; the first instance is the one replayed.
pub fn parse(arena: std.mem.Allocator, bytes: []const u8) !Instance {
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{}) catch
        return invalid("solution is not JSON", .{});
    const list = try array((try object(root, "solution")).get("instances") orelse
        return invalid("missing 'instances'", .{}), "'instances'");
    if (list.len == 0) return invalid("'instances' is empty", .{});
    const first = try object(list[0], "instances[0]");
    return .{
        .values = try object(first.get("values") orelse return invalid("missing 'values'", .{}), "'values'"),
        .skolems = try object(first.get("skolems") orelse return invalid("missing 'skolems'", .{}), "'skolems'"),
    };
}

fn tupleAtom(tuple: std.json.Value, arity: usize) ![]const u8 {
    const items = try array(tuple, "a tuple");
    if (items.len != arity) return invalid("tuple has arity {d}, expected {d}", .{ items.len, arity });
    return switch (items[arity - 1]) {
        .string => |s| s,
        else => invalid("tuple element is not an atom name", .{}),
    };
}

fn tupleFirst(tuple: std.json.Value) ![]const u8 {
    const items = try array(tuple, "a tuple");
    if (items.len == 0) return invalid("empty tuple", .{});
    return switch (items[0]) {
        .string => |s| s,
        else => invalid("tuple element is not an atom name", .{}),
    };
}

fn tuples(inst: Instance, atom: []const u8, field: []const u8) ![]const std.json.Value {
    const fields = try object(inst.values.get(atom) orelse return invalid("missing atom '{s}'", .{atom}), atom);
    return array(fields.get(field) orelse return invalid("atom '{s}' has no field '{s}'", .{ atom, field }), field);
}

/// A field that holds exactly one unary tuple (`one`).
pub fn one(inst: Instance, atom: []const u8, field: []const u8) ![]const u8 {
    const rows = try tuples(inst, atom, field);
    if (rows.len != 1) return invalid("'{s}.{s}' has {d} tuples, expected 1", .{ atom, field, rows.len });
    return tupleAtom(rows[0], 1);
}

/// A field that holds at most one unary tuple (`lone`).
pub fn lone(inst: Instance, atom: []const u8, field: []const u8) !?[]const u8 {
    const rows = try tuples(inst, atom, field);
    if (rows.len == 0) return null;
    if (rows.len > 1) return invalid("'{s}.{s}' has {d} tuples, expected at most 1", .{ atom, field, rows.len });
    return try tupleAtom(rows[0], 1);
}

/// A unary field of any size, in file order.
pub fn many(arena: std.mem.Allocator, inst: Instance, atom: []const u8, field: []const u8) ![]const []const u8 {
    const rows = try tuples(inst, atom, field);
    const out = try arena.alloc([]const u8, rows.len);
    for (rows, out) |row, *slot| slot.* = try tupleAtom(row, 1);
    return out;
}

/// The atoms named `<prefix>…` (for example `Event$`) whose `required` field is
/// non-empty, sorted by name. Alloy lists unused scope atoms with empty fields; a
/// `one` field being empty marks such an atom as absent from the instance.
pub fn atoms(arena: std.mem.Allocator, inst: Instance, prefix: []const u8, required: []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (inst.values.keys()) |name| {
        if (!std.mem.startsWith(u8, name, prefix)) continue;
        if ((try tuples(inst, name, required)).len == 0) continue;
        try found.append(arena, name);
    }
    std.mem.sort([]const u8, found.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return found.items;
}

/// The atom a skolem `$<command>_<name>` holds. Names are matched by their
/// `_<name>` suffix; zero or several matches, or a non-unary value, is invalid.
pub fn skolem(inst: Instance, name: []const u8) ![]const u8 {
    var buf: [64]u8 = undefined;
    const suffix = std.fmt.bufPrint(&buf, "_{s}", .{name}) catch return invalid("skolem name too long", .{});
    var hit: ?std.json.Value = null;
    for (inst.skolems.keys(), inst.skolems.values()) |key, value| {
        if (!std.mem.endsWith(u8, key, suffix)) continue;
        if (hit != null) return invalid("several skolems end in '{s}'", .{suffix});
        hit = value;
    }
    const entry = try object(hit orelse return invalid("no skolem ends in '{s}'", .{suffix}), "skolem");
    const data = try array(entry.get("data") orelse return invalid("skolem has no 'data'", .{}), "'data'");
    if (data.len != 1) return invalid("skolem '{s}' has {d} tuples, expected 1", .{ suffix, data.len });
    return tupleAtom(data[0], 1);
}

/// 0-based position of an `Idx` atom in the `util/ordering` chain.
pub fn position(inst: Instance, idx: []const u8) !usize {
    const first = try one(inst, order_atom, "First");
    const next = try tuples(inst, order_atom, "Next");
    var cur = first;
    var pos: usize = 0;
    while (!std.mem.eql(u8, cur, idx)) : (pos += 1) {
        cur = try successor(next, cur) orelse return invalid("atom '{s}' is not in the Idx order", .{idx});
    }
    return pos;
}

/// How many `Idx` atoms the ordering holds.
pub fn idxCount(inst: Instance) !usize {
    const next = try tuples(inst, order_atom, "Next");
    var cur = try one(inst, order_atom, "First");
    var count: usize = 1;
    while (try successor(next, cur)) |n| : (count += 1) cur = n;
    return count;
}

fn successor(next: []const std.json.Value, cur: []const u8) !?[]const u8 {
    for (next) |pair| {
        if (std.mem.eql(u8, try tupleFirst(pair), cur)) return try tupleAtom(pair, 2);
    }
    return null;
}

const sample =
    \\{"duration":3,"instances":[{"messages":[],"skolems":{"$cmd_x":{"arity":1,"data":[["Event$1"]]}},
    \\"state":0,"values":{
    \\"Event$0":{"start":[["Idx$0"]],"tags":[["T$0"],["T$1"]],"opt":[]},
    \\"Event$1":{"start":[],"tags":[],"opt":[]},
    \\"idxOrd/Ord$0":{"Next":[["Idx$0","Idx$1"],["Idx$1","Idx$2"]],"First":[["Idx$0"]]}}}]}
;

test "parse: reads atoms, relations, skolems and the Idx order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inst = try parse(a, sample);
    const present = try atoms(a, inst, "Event$", "start");
    try std.testing.expectEqual(@as(usize, 1), present.len);
    try std.testing.expectEqualStrings("Event$0", present[0]);
    try std.testing.expectEqualStrings("Idx$0", try one(inst, "Event$0", "start"));
    try std.testing.expectEqual(@as(?[]const u8, null), try lone(inst, "Event$0", "opt"));
    const tags = try many(a, inst, "Event$0", "tags");
    try std.testing.expectEqual(@as(usize, 2), tags.len);
    try std.testing.expectEqualStrings("T$1", tags[1]);
    try std.testing.expectEqualStrings("Event$1", try skolem(inst, "x"));
    try std.testing.expectEqual(@as(usize, 2), try position(inst, "Idx$2"));
    try std.testing.expectEqual(@as(usize, 3), try idxCount(inst));
}

test "parse: malformed JSON is error.InvalidInstance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.InvalidInstance, parse(a, "{\"instances\": ["));
    try std.testing.expectError(error.InvalidInstance, parse(a, ""));
    try std.testing.expectError(error.InvalidInstance, parse(a, "[]"));
    try std.testing.expectError(error.InvalidInstance, parse(a, "{}"));
    try std.testing.expectError(error.InvalidInstance, parse(a, "{\"instances\":[]}"));
    try std.testing.expectError(error.InvalidInstance, parse(a, "{\"instances\":[{\"values\":{}}]}"));
    try std.testing.expectError(error.InvalidInstance, parse(a, "{\"instances\":[{\"values\":[],\"skolems\":{}}]}"));
}

test "accessors: a wrong shape is error.InvalidInstance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inst = try parse(a, sample);
    try std.testing.expectError(error.InvalidInstance, one(inst, "Event$0", "opt"));
    try std.testing.expectError(error.InvalidInstance, one(inst, "Event$0", "tags"));
    try std.testing.expectError(error.InvalidInstance, lone(inst, "Event$0", "tags"));
    try std.testing.expectError(error.InvalidInstance, one(inst, "Event$0", "nope"));
    try std.testing.expectError(error.InvalidInstance, one(inst, "Event$9", "start"));
    try std.testing.expectError(error.InvalidInstance, skolem(inst, "missing"));
    try std.testing.expectError(error.InvalidInstance, position(inst, "Idx$9"));
}
