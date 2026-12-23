//! One merge rule for named collections: `extends`, `remove`, override by
//! name, and replace when `extends` is absent.
const std = @import("std");

/// What a named collection is called in messages.
pub const Collection = struct {
    /// Section label used in messages, e.g. "[tokens]" or "[brackets]".
    section: []const u8,
    /// Item noun used in messages, e.g. "kind", "fragment" or "pair".
    noun: []const u8,
};

/// The section as written: items in written order, the `extends` name and
/// the `remove` list. `extending` is true when `extends` names a preset
/// (the caller resolves the name first).
pub fn Overlay(comptime T: type) type {
    return struct {
        items: []const T,
        extending: bool,
        removes: []const []const u8,
    };
}

/// Why a merge failed; the caller turns it into a grammar error.
pub const MergeFailure = union(enum) {
    remove_without_extends: []const u8,
    unknown_removed: []const u8,
    declared_and_removed: []const u8,
};

/// Does an item of `items` carry `name`?
pub fn hasName(comptime T: type, items: []const T, name: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return true;
    }
    return false;
}
/// The first merge check on its own: without `extends`, a non-empty `remove`
/// fails with its first name. A section reader calls it before it reads any
/// item, so this error precedes every item error; `mergeCollection` repeats it.
pub fn removeWithoutExtends(extending: bool, removes: []const []const u8) ?MergeFailure {
    if (!extending and removes.len > 0) return .{ .remove_without_extends = removes[0] };
    return null;
}

/// The one merge rule of named collections (Phase B design 8.1).
/// - not extending: the overlay's items in written order;
/// - extending: overlay items whose names are not in `base`, in written order,
///   then `base` items in base order, each replaced by the same-named overlay
///   item if there is one, with `removes` dropped.
/// `T` has a `name: []const u8` field.
///
/// Check order, so error precedence is fixed:
/// 1. without `extends`, a non-empty `remove` fails with its first name;
/// 2. each `remove` name must name a base item;
/// 3. a name both declared and removed fails.
pub fn mergeCollection(
    comptime T: type,
    allocator: std.mem.Allocator,
    base: []const T,
    overlay: Overlay(T),
    failure: *?MergeFailure,
) error{ MergeFailed, OutOfMemory }![]const T {
    comptime std.debug.assert(@hasField(T, "name"));
    failure.* = null;
    if (removeWithoutExtends(overlay.extending, overlay.removes)) |first| {
        failure.* = first;
        return error.MergeFailed;
    }
    if (overlay.extending) {
        for (overlay.removes) |name| {
            if (!hasName(T, base, name)) {
                failure.* = .{ .unknown_removed = name };
                return error.MergeFailed;
            }
        }
        for (overlay.removes) |name| {
            if (hasName(T, overlay.items, name)) {
                failure.* = .{ .declared_and_removed = name };
                return error.MergeFailed;
            }
        }
    }

    var out: std.ArrayList(T) = .empty;
    if (!overlay.extending) {
        try out.appendSlice(allocator, overlay.items);
        return out.toOwnedSlice(allocator);
    }
    for (overlay.items) |item| {
        if (!hasName(T, base, item.name)) try out.append(allocator, item);
    }
    for (base) |base_item| {
        var removed = false;
        for (overlay.removes) |name| {
            if (std.mem.eql(u8, name, base_item.name)) removed = true;
        }
        if (removed) continue;
        var replaced = base_item;
        for (overlay.items) |item| {
            if (std.mem.eql(u8, item.name, base_item.name)) replaced = item;
        }
        try out.append(allocator, replaced);
    }
    return out.toOwnedSlice(allocator);
}
