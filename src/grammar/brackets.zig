const LoadCtx = @import("load_ctx.zig").LoadCtx;
const std = @import("std");
const ta = @import("toml_access.zig");
const token_vocab = @import("token_vocab.zig");
const types = @import("types.zig");
const GrammarError = types.GrammarError;
const BracketPair = types.BracketPair;

/// The `nest` value of a count or extent table as written (resolved by `resolveNest`).
pub const NestSpec = union(enum) {
    none,
    all,
    names: []const []const u8,
};

const max_pairs = 16;

/// The one reading of a `nest` key: absent or `"none"`, `"all"`, or a non-empty array of names.
pub fn readNest(ctx: LoadCtx, node: ta.Node, key: ta.Key) GrammarError!NestSpec {
    const raw = (try ctx.r.optStringOrStrings(node, key, ctx.allocator)) orelse return .none;
    return switch (raw) {
        .one => |s| if (std.mem.eql(u8, s, "all")) .all else if (std.mem.eql(u8, s, "none")) .none else error.InvalidNestKey,
        .many => |names| if (names.len == 0) error.InvalidNestKey else .{ .names = names },
    };
}

/// One pair table, validated: name 1-32 bytes, `open`/`close` 1-8 bytes and different.
fn readPair(r: ta.Reader, a: std.mem.Allocator, name: []const u8, entry: ta.Node) GrammarError!BracketPair {
    const pair_node = switch (entry.tag()) {
        .table => entry,
        else => return error.InvalidBracketPair,
    };
    const open = try r.reqString(pair_node, .{ .name = "open", .path = "[brackets.<name>] open", .invalid = error.InvalidBracketPair }, error.InvalidBracketPair);
    const close = try r.reqString(pair_node, .{ .name = "close", .path = "[brackets.<name>] close", .invalid = error.InvalidBracketPair }, error.InvalidBracketPair);
    if (name.len == 0 or name.len > 32) return error.InvalidBracketPair;
    if (open.len == 0 or open.len > 8 or close.len == 0 or close.len > 8) return error.InvalidBracketPair;
    if (std.mem.eql(u8, open, close)) return error.InvalidBracketPair;
    return .{ .name = try a.dupe(u8, name), .open = try a.dupe(u8, open), .close = try a.dupe(u8, close) };
}

/// The pairs of the embedded Preset, in file order.
pub fn presetBrackets(a: std.mem.Allocator) GrammarError![]const BracketPair {
    var doc = ta.parseDocument(a, token_vocab.preset_text) catch return error.InvalidToml;
    defer doc.deinit();
    const root = ta.Node.wrap(doc.root);
    var diag: ta.Diagnostic = .{};
    const r = ta.Reader{ .diag = &diag };
    const brackets_node = (try r.optTable(root, .{ .name = "brackets" })) orelse return &.{};
    var it = try r.tableEntries(brackets_node, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType });
    var out: std.ArrayList(BracketPair) = .empty;
    while (it.next()) |entry| {
        try out.append(a, try readPair(r, a, entry.key, entry.value));
    }
    return try out.toOwnedSlice(a);
}

fn hasName(pairs: []const BracketPair, name: []const u8) bool {
    for (pairs) |p| if (std.mem.eql(u8, p.name, name)) return true;
    return false;
}

/// `UnknownRemovedBracket` naming the offending `remove` entry (the diagnostic path).
fn removedBracketFail(ctx: LoadCtx, name: []const u8) GrammarError {
    ctx.diag().set(name, .table, 0, 0);
    return error.UnknownRemovedBracket;
}

/// The grammar's pair set: the Preset's when `[brackets]` is absent, else the section's
/// own pairs, or the Preset's with the section's overrides, additions and removals.
pub fn resolve(ctx: LoadCtx, root: ta.Node) GrammarError![]const BracketPair {
    const brackets_node = (try ctx.r.optTable(root, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType })) orelse {
        return presetBrackets(ctx.allocator);
    };
    var has_extends = false;
    var remove_names: []const []const u8 = &.{};
    if (brackets_node.has("extends")) {
        has_extends = true;
        const extends_name = try ctx.r.reqString(brackets_node, .{ .name = "extends", .path = "[brackets] extends", .invalid = error.WrongValueType }, error.WrongValueType);
        if (!std.mem.eql(u8, extends_name, "c_family")) return error.UnknownBracketsPreset;
    }
    if (brackets_node.has("remove")) {
        remove_names = (try ctx.r.optStringArray(brackets_node, .{ .name = "remove", .path = "[brackets] remove", .invalid = error.WrongValueType }, ctx.allocator)) orelse &.{};
    }
    // Without `extends` there is no base pair set, so the first removed name has nothing to remove.
    if (!has_extends and remove_names.len > 0) return removedBracketFail(ctx, remove_names[0]);

    var declared: std.ArrayList(BracketPair) = .empty;
    var it = try ctx.r.tableEntries(brackets_node, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType });
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.key, "extends") or std.mem.eql(u8, entry.key, "remove")) continue;
        try declared.append(ctx.allocator, try readPair(ctx.r, ctx.allocator, entry.key, entry.value));
    }

    if (!has_extends) {
        if (declared.items.len > max_pairs) return error.InvalidBracketPair;
        try validatePairs(declared.items);
        return try declared.toOwnedSlice(ctx.allocator);
    }

    const base = try presetBrackets(ctx.allocator);
    for (remove_names) |rn| {
        if (!hasName(base, rn)) return removedBracketFail(ctx, rn);
        // Re-declaring a pair and removing it in one section contradict each other.
        if (hasName(declared.items, rn)) return error.InvalidBracketPair;
    }

    // Order: new pairs in written order, then the Preset's pairs (overridden in place, removed dropped).
    var out: std.ArrayList(BracketPair) = .empty;
    for (declared.items) |dp| {
        if (!hasName(base, dp.name)) try out.append(ctx.allocator, dp);
    }
    base_loop: for (base) |bp| {
        for (remove_names) |rn| if (std.mem.eql(u8, bp.name, rn)) continue :base_loop;
        for (declared.items) |dp| {
            if (std.mem.eql(u8, dp.name, bp.name)) {
                try out.append(ctx.allocator, dp);
                continue :base_loop;
            }
        }
        try out.append(ctx.allocator, bp);
    }
    if (out.items.len > max_pairs) return error.InvalidBracketPair;
    try validatePairs(out.items);
    return try out.toOwnedSlice(ctx.allocator);
}

fn validatePairs(pairs: []const BracketPair) GrammarError!void {
    for (pairs, 0..) |p, i| {
        for (pairs[0..i]) |q| {
            if (std.mem.eql(u8, p.name, q.name)) return error.InvalidBracketPair;
            if (std.mem.eql(u8, p.open, q.open) or std.mem.eql(u8, p.open, q.close) or
                std.mem.eql(u8, p.close, q.open) or std.mem.eql(u8, p.close, q.close))
                return error.InvalidBracketPair;
        }
    }
}

/// Is `p` the table's own pair (same texts)?
fn isOwn(p: BracketPair, own_open: []const u8, own_close: []const u8) bool {
    return std.mem.eql(u8, p.open, own_open) and std.mem.eql(u8, p.close, own_close);
}

/// Does `p` share one text with the table's own pair without being it?
fn sharesOwnText(p: BracketPair, own_open: []const u8, own_close: []const u8) bool {
    return std.mem.eql(u8, p.open, own_open) or std.mem.eql(u8, p.close, own_close) or
        std.mem.eql(u8, p.open, own_close) or std.mem.eql(u8, p.close, own_open);
}

/// The pairs that nest inside a region of `own_open`/`own_close`, in `[brackets]` order, own pair excluded.
pub fn resolveNest(
    ctx: LoadCtx,
    brackets: []const BracketPair,
    own_open: []const u8,
    own_close: []const u8,
    nest: NestSpec,
) GrammarError![]const BracketPair {
    if (nest == .none) return &.{};
    if (std.mem.eql(u8, own_open, own_close)) return error.InvalidNestKey;
    if (nest == .names) {
        const names = nest.names;
        if (names.len == 0) return error.InvalidNestKey;
        for (names, 0..) |n, i| {
            if (!hasName(brackets, n)) {
                ctx.diag().set(n, .string, 0, 0);
                return error.InvalidNestKey;
            }
            for (names[0..i]) |prev| if (std.mem.eql(u8, prev, n)) return error.InvalidNestKey;
        }
    }
    var out: std.ArrayList(BracketPair) = .empty;
    for (brackets) |p| {
        if (nest == .names) {
            var selected = false;
            for (nest.names) |n| if (std.mem.eql(u8, p.name, n)) {
                selected = true;
            };
            if (!selected) continue;
        }
        if (isOwn(p, own_open, own_close)) continue;
        if (sharesOwnText(p, own_open, own_close)) return error.InvalidNestKey;
        try out.append(ctx.allocator, p);
    }
    return try out.toOwnedSlice(ctx.allocator);
}
