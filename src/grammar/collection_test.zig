const std = @import("std");
const testing = std.testing;

const collection = @import("collection.zig");

const Item = struct {
    name: []const u8,
    value: u8,
};

const Overlay = collection.Overlay(Item);

fn expectNames(expected: []const []const u8, items: []const Item) !void {
    try testing.expectEqual(expected.len, items.len);
    for (expected, items) |want, got| {
        try testing.expectEqualStrings(want, got.name);
    }
}

fn baseItems() [3]Item {
    return .{
        .{ .name = "a", .value = 0 },
        .{ .name = "b", .value = 0 },
        .{ .name = "c", .value = 0 },
    };
}

fn valueOf(items: []const Item, name: []const u8) u8 {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item.value;
    }
    return 255;
}

test "mergeCollection: absent base, not extending gives the overlay in written order" {
    var failure: ?collection.MergeFailure = null;
    const declared = [_]Item{ .{ .name = "z", .value = 1 }, .{ .name = "y", .value = 2 } };
    const got = try collection.mergeCollection(Item, testing.allocator, &.{}, .{ .items = &declared, .extending = false, .removes = &.{} }, &failure);
    defer testing.allocator.free(got);
    try expectNames(&.{ "z", "y" }, got);
    try testing.expect(failure == null);
}

test "mergeCollection: no extends replaces the base" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    const declared = [_]Item{.{ .name = "z", .value = 1 }};
    const got = try collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &declared, .extending = false, .removes = &.{} }, &failure);
    defer testing.allocator.free(got);
    try expectNames(&.{"z"}, got);
}

test "mergeCollection: extends places a new item first" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    const declared = [_]Item{.{ .name = "z", .value = 1 }};
    const got = try collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &declared, .extending = true, .removes = &.{} }, &failure);
    defer testing.allocator.free(got);
    try expectNames(&.{ "z", "a", "b", "c" }, got);
}

test "mergeCollection: extends overrides in place" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    const declared = [_]Item{.{ .name = "b", .value = 9 }};
    const got = try collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &declared, .extending = true, .removes = &.{} }, &failure);
    defer testing.allocator.free(got);
    try expectNames(&.{ "a", "b", "c" }, got);
    try testing.expectEqual(@as(u8, 9), valueOf(got, "b"));
}

test "mergeCollection: extends drops a removed item" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    const got = try collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &.{}, .extending = true, .removes = &.{"b"} }, &failure);
    defer testing.allocator.free(got);
    try expectNames(&.{ "a", "c" }, got);
}

test "mergeCollection: remove without extends names the first entry" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    try testing.expectError(error.MergeFailed, collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &.{}, .extending = false, .removes = &.{ "x", "y" } }, &failure));
    try testing.expectEqualStrings("x", failure.?.remove_without_extends);
}

test "mergeCollection: an unknown removed name" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    try testing.expectError(error.MergeFailed, collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &.{}, .extending = true, .removes = &.{ "a", "zz" } }, &failure));
    try testing.expectEqualStrings("zz", failure.?.unknown_removed);
}

test "mergeCollection: a declared and removed name" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    const declared = [_]Item{.{ .name = "a", .value = 1 }};
    try testing.expectError(error.MergeFailed, collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &declared, .extending = true, .removes = &.{"a"} }, &failure));
    try testing.expectEqualStrings("a", failure.?.declared_and_removed);
}

test "mergeCollection: failure order is remove-without-extends, then unknown, then declared-and-removed" {
    var failure: ?collection.MergeFailure = null;
    const b = baseItems();
    const declared = [_]Item{.{ .name = "a", .value = 1 }};
    // remove ["zz", "a"]: "zz" is unknown, and "a" is declared and removed.
    try testing.expectError(error.MergeFailed, collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &declared, .extending = true, .removes = &.{ "zz", "a" } }, &failure));
    try testing.expectEqualStrings("zz", failure.?.unknown_removed);
    // without extends, the first remove wins over everything.
    try testing.expectError(error.MergeFailed, collection.mergeCollection(Item, testing.allocator, &b, .{ .items = &declared, .extending = false, .removes = &.{ "zz", "a" } }, &failure));
    try testing.expectEqualStrings("zz", failure.?.remove_without_extends);
}

// ---- Property 1 ------------------------------------------------------------

const minish = @import("minish");
const gen = minish.gen;

const alphabet = "abcdef";

/// A generated collection: the base size, how many items are declared, how many
/// base names are removed, whether `extends` is written, and the name offset.
const Plan = struct {
    base_count: u8,
    declared_count: u8,
    remove_count: u8,
    extending: bool,
    seed: u8,
};

const plan_gen = gen.structure(Plan, .{
    .base_count = gen.intRange(u8, 0, 4),
    .declared_count = gen.intRange(u8, 0, 3),
    .remove_count = gen.intRange(u8, 0, 2),
    .extending = gen.boolean(),
    .seed = gen.intRange(u8, 0, 5),
});

fn declaredIndex(seed: u8, i: u8) u8 {
    return @intCast((@as(usize, seed) + i) % alphabet.len);
}

const Inputs = struct {
    base: []const Item,
    declared: []const Item,
    removes: []const []const u8,
    extending: bool,
};

fn inputsFor(a: std.mem.Allocator, p: Plan) !Inputs {
    var base: std.ArrayList(Item) = .empty;
    for (0..p.base_count) |i| {
        try base.append(a, .{ .name = alphabet[i .. i + 1], .value = @intCast(i) });
    }
    var declared: std.ArrayList(Item) = .empty;
    for (0..p.declared_count) |i| {
        const idx = declaredIndex(p.seed, @intCast(i));
        try declared.append(a, .{ .name = alphabet[idx .. idx + 1], .value = 100 + @as(u8, @intCast(i)) });
    }
    var removes: std.ArrayList([]const u8) = .empty;
    for (0..p.remove_count) |i| {
        if (i >= p.base_count) continue;
        var is_declared = false;
        for (0..p.declared_count) |j| {
            if (declaredIndex(p.seed, @intCast(j)) == i) is_declared = true;
        }
        if (!is_declared) try removes.append(a, alphabet[i .. i + 1]);
    }
    return .{ .base = base.items, .declared = declared.items, .removes = removes.items, .extending = p.extending };
}

fn hasFresh(p: Plan) bool {
    if (!p.extending) return false;
    for (0..p.declared_count) |i| {
        if (declaredIndex(p.seed, @intCast(i)) >= p.base_count) return true;
    }
    return false;
}

fn hasOverride(p: Plan) bool {
    if (!p.extending) return false;
    for (0..p.declared_count) |i| {
        if (declaredIndex(p.seed, @intCast(i)) < p.base_count) return true;
    }
    return false;
}

fn hasRemoved(p: Plan) bool {
    if (!p.extending) return false;
    for (0..p.remove_count) |i| {
        if (i >= p.base_count) continue;
        var is_declared = false;
        for (0..p.declared_count) |j| {
            if (declaredIndex(p.seed, @intCast(j)) == i) is_declared = true;
        }
        if (!is_declared) return true;
    }
    return false;
}

fn noExtends(p: Plan) bool {
    return !p.extending;
}

/// The design's placement rule, written independently of `mergeCollection`.
fn predict(a: std.mem.Allocator, base: []const Item, overlay: Overlay) ![]const Item {
    var out: std.ArrayList(Item) = .empty;
    if (!overlay.extending) {
        try out.appendSlice(a, overlay.items);
        return out.toOwnedSlice(a);
    }
    for (overlay.items) |item| {
        var in_base = false;
        for (base) |b| {
            if (std.mem.eql(u8, b.name, item.name)) in_base = true;
        }
        if (!in_base) try out.append(a, item);
    }
    for (base) |b| {
        var drop = false;
        for (overlay.removes) |r| {
            if (std.mem.eql(u8, r, b.name)) drop = true;
        }
        if (drop) continue;
        var chosen = b;
        for (overlay.items) |item| {
            if (std.mem.eql(u8, item.name, b.name)) chosen = item;
        }
        try out.append(a, chosen);
    }
    return out.toOwnedSlice(a);
}

// Feature: named-collection-merge, Property 1: One placement rule for every named collection
test "property: one placement rule for every named collection" {
    var coverage = [_]minish.Coverage(Plan){
        .{ .label = "new item", .predicate = hasFresh },
        .{ .label = "override", .predicate = hasOverride },
        .{ .label = "removed", .predicate = hasRemoved },
        .{ .label = "no extends", .predicate = noExtends },
    };
    try minish.checkWithCoverage(testing.allocator, plan_gen, struct {
        fn prop(p: Plan) !void {
            var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena_state.deinit();
            const a = arena_state.allocator();
            const in = try inputsFor(a, p);
            const overlay: Overlay = .{ .items = in.declared, .extending = in.extending, .removes = in.removes };
            var failure: ?collection.MergeFailure = null;
            const got = collection.mergeCollection(Item, a, in.base, overlay, &failure) catch {
                // Only a remove without extends fails by construction.
                try testing.expect(!in.extending and in.removes.len > 0);
                return;
            };
            try testing.expect(failure == null);
            const want = try predict(a, in.base, overlay);
            try testing.expectEqual(want.len, got.len);
            for (want, got) |w, g| try testing.expectEqualStrings(w.name, g.name);
            for (in.declared) |item| {
                for (got) |result_item| {
                    if (std.mem.eql(u8, item.name, result_item.name)) {
                        try testing.expectEqual(item.value, result_item.value);
                    }
                }
            }
        }
    }.prop, &coverage, .{ .num_runs = 200 });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
}

// ---- Property 3 ------------------------------------------------------------

/// A generated overlay with a `remove` list that may name base items, fresh
/// names or declared names.
const FailurePlan = struct {
    base_count: u8,
    declared_count: u8,
    remove_count: u8,
    extending: bool,
    seed: u8,
};

const failure_plan_gen = gen.structure(FailurePlan, .{
    .base_count = gen.intRange(u8, 0, 4),
    .declared_count = gen.intRange(u8, 0, 3),
    .remove_count = gen.intRange(u8, 0, 3),
    .extending = gen.boolean(),
    .seed = gen.intRange(u8, 0, 5),
});

fn removeIndex(p: FailurePlan, i: u8) u8 {
    return @intCast((@as(usize, p.seed) + i * 5) % alphabet.len);
}

const FailureInputs = struct {
    base: []const Item,
    declared: []const Item,
    removes: []const []const u8,
    extending: bool,
};

fn failureInputs(a: std.mem.Allocator, p: FailurePlan) !FailureInputs {
    var b: std.ArrayList(Item) = .empty;
    for (0..p.base_count) |i| try b.append(a, .{ .name = alphabet[i .. i + 1], .value = @intCast(i) });
    var d: std.ArrayList(Item) = .empty;
    for (0..p.declared_count) |i| {
        const idx = declaredIndex(p.seed, @intCast(i));
        try d.append(a, .{ .name = alphabet[idx .. idx + 1], .value = 100 + @as(u8, @intCast(i)) });
    }
    var rm: std.ArrayList([]const u8) = .empty;
    for (0..p.remove_count) |i| {
        const idx = removeIndex(p, @intCast(i));
        try rm.append(a, alphabet[idx .. idx + 1]);
    }
    return .{ .base = b.items, .declared = d.items, .removes = rm.items, .extending = p.extending };
}

fn hasItem(items: []const Item, name: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return true;
    }
    return false;
}

/// The design's failure rule, written independently of `mergeCollection`.
const Expected = union(enum) {
    ok,
    remove_without_extends: []const u8,
    unknown_removed: []const u8,
    declared_and_removed: []const u8,
};

fn expectedFailure(in: FailureInputs) Expected {
    if (!in.extending and in.removes.len > 0) return .{ .remove_without_extends = in.removes[0] };
    if (in.extending) {
        for (in.removes) |r| {
            if (!hasItem(in.base, r)) return .{ .unknown_removed = r };
        }
        for (in.removes) |r| {
            if (hasItem(in.declared, r)) return .{ .declared_and_removed = r };
        }
    }
    return .ok;
}

fn expectFailure(want: Expected, failure: ?collection.MergeFailure) !void {
    if (want == .ok) {
        try testing.expect(failure == null);
        return;
    }
    try testing.expect(failure != null);
    const got = failure.?;
    try testing.expectEqualStrings(@tagName(want), @tagName(got));
    switch (want) {
        .ok => unreachable,
        .remove_without_extends => |n| try testing.expectEqualStrings(n, got.remove_without_extends),
        .unknown_removed => |n| try testing.expectEqualStrings(n, got.unknown_removed),
        .declared_and_removed => |n| try testing.expectEqualStrings(n, got.declared_and_removed),
    }
}

fn isRemoveWithoutExtends(p: FailurePlan) bool {
    return !p.extending and p.remove_count > 0;
}
fn isUnknownRemoved(p: FailurePlan) bool {
    if (!p.extending) return false;
    var unknown = false;
    for (0..p.remove_count) |i| {
        if (removeIndex(p, @intCast(i)) >= p.base_count) unknown = true;
    }
    return unknown;
}
fn isDeclaredAndRemoved(p: FailurePlan) bool {
    if (!p.extending) return false;
    var all_known = true;
    var declared = false;
    for (0..p.remove_count) |i| {
        const idx = removeIndex(p, @intCast(i));
        if (idx >= p.base_count) all_known = false;
        for (0..p.declared_count) |j| {
            if (declaredIndex(p.seed, @intCast(j)) == idx) declared = true;
        }
    }
    return all_known and declared;
}

// Feature: named-collection-merge, Property 3: Remove failures are one error each, in one order
test "property: remove failures are one error each, in one order" {
    var coverage = [_]minish.Coverage(FailurePlan){
        .{ .label = "remove without extends", .predicate = isRemoveWithoutExtends },
        .{ .label = "unknown removed name", .predicate = isUnknownRemoved },
        .{ .label = "declared and removed", .predicate = isDeclaredAndRemoved },
    };
    try minish.checkWithCoverage(testing.allocator, failure_plan_gen, struct {
        fn prop(p: FailurePlan) !void {
            var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena_state.deinit();
            const a = arena_state.allocator();
            const in = try failureInputs(a, p);
            var failure: ?collection.MergeFailure = null;
            const result = collection.mergeCollection(Item, a, in.base, .{ .items = in.declared, .extending = in.extending, .removes = in.removes }, &failure);
            const want = expectedFailure(in);
            if (want == .ok) {
                _ = try result;
            } else {
                try testing.expectError(error.MergeFailed, result);
            }
            try expectFailure(want, failure);
        }
    }.prop, &coverage, .{ .num_runs = 200 });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
}
