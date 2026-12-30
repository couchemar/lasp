const collection = @import("collection.zig");
const LoadCtx = @import("load_ctx.zig").LoadCtx;
const presets = @import("presets.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const ta = @import("toml_access.zig");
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
/// The string form is an ASCII vocabulary (`"none"`, `"all"`); pair names in
/// the array form are names and may be any UTF-8 text.
pub fn readNest(ctx: LoadCtx, node: ta.Node, comptime table: schema.Table) GrammarError!NestSpec {
    const raw = (try ctx.r.optStringOrStrings(node, comptime LoadCtx.key(schema.get(table, "nest")), ctx.allocator)) orelse return .none;
    return switch (raw) {
        .one => |s| blk: {
            try ctx.requireAscii(table, "nest", s);
            break :blk if (std.mem.eql(u8, s, "all")) .all else if (std.mem.eql(u8, s, "none")) .none else error.InvalidNestKey;
        },
        .many => |names| if (names.len == 0) error.InvalidNestKey else .{ .names = names },
    };
}

/// One pair table, validated: name 1-32 bytes, `open`/`close` 1-8 bytes and different.
fn readPair(ctx: LoadCtx, name: []const u8, entry: ta.Node) GrammarError!BracketPair {
    const pair_node = switch (entry.tag()) {
        .table => entry,
        else => return error.InvalidBracketPair,
    };
    const open = try ctx.r.reqString(pair_node, LoadCtx.key(schema.get(schema.brackets_pair, "open")), error.InvalidBracketPair);
    const close = try ctx.r.reqString(pair_node, LoadCtx.key(schema.get(schema.brackets_pair, "close")), error.InvalidBracketPair);
    if (name.len == 0 or name.len > 32) return error.InvalidBracketPair;
    if (open.len == 0 or open.len > 8 or close.len == 0 or close.len > 8) return error.InvalidBracketPair;
    if (std.mem.eql(u8, open, close)) return error.InvalidBracketPair;
    return .{ .name = try ctx.allocator.dupe(u8, name), .open = try ctx.allocator.dupe(u8, open), .close = try ctx.allocator.dupe(u8, close) };
}

/// Maps a merge failure of `[brackets]` to its grammar error.
fn bracketsMergeError(ctx: LoadCtx, failure: collection.MergeFailure) GrammarError {
    switch (failure) {
        .remove_without_extends => |name| {
            ctx.diag().setNote("[brackets] remove");
            ctx.diag().set(name, .table, 0, 0);
            return error.RemoveWithoutExtends;
        },
        .unknown_removed => |name| {
            ctx.diag().setNote("[brackets] remove: no pair");
            ctx.diag().set(name, .table, 0, 0);
            return error.UnknownRemovedName;
        },
        .declared_and_removed => |name| {
            ctx.diag().setNote("[brackets]");
            ctx.diag().set(name, .table, 0, 0);
            return error.DeclaredAndRemoved;
        },
    }
}

/// The grammar's pair set: the Preset's when `[brackets]` is absent, else the section's
/// own pairs, or the named Preset's with the section's overrides, additions and
/// removals. `bases.pairs(name)` supplies the pair set of the named Preset; it
/// is called only when the section needs a base (absent, or `extends`), so a
/// section with its own pairs parses no Preset.
pub fn resolve(ctx: LoadCtx, root: ta.Node, bases: anytype) GrammarError![]const BracketPair {
    comptime std.debug.assert(schema.get(schema.root, "brackets").merge == .extend);
    const brackets_node = (try ctx.r.optTable(root, LoadCtx.key(schema.get(schema.root, "brackets")))) orelse return bases.pairs(presets.default_name);
    const extends_key = comptime LoadCtx.key(schema.get(schema.brackets, "extends"));
    const remove_key = comptime LoadCtx.key(schema.get(schema.brackets, "remove"));
    var extends_name: ?[]const u8 = null;
    if (brackets_node.has(extends_key.name)) {
        const name = try ctx.r.reqString(brackets_node, extends_key, error.WrongValueType);
        try ta.requireAsciiValue(ctx.diag(), "[brackets] extends", name);
        if (presets.find(name) == null) {
            ctx.diag().setNote("[brackets]");
            ctx.diag().set(name, .table, 0, 0);
            return error.UnknownPreset;
        }
        extends_name = name;
    }
    const extending = extends_name != null;
    var remove_names: []const []const u8 = &.{};
    if (brackets_node.has(remove_key.name)) {
        remove_names = (try ctx.r.optStringArray(brackets_node, remove_key, ctx.allocator)) orelse &.{};
    }
    // Before any pair table is read, so this error precedes every pair error.
    if (collection.removeWithoutExtends(extending, remove_names)) |first| return bracketsMergeError(ctx, first);

    var declared: std.ArrayList(BracketPair) = .empty;
    var it = try ctx.r.tableEntries(brackets_node, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType });
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.key, extends_key.name) or std.mem.eql(u8, entry.key, remove_key.name)) continue;
        try declared.append(ctx.allocator, try readPair(ctx, entry.key, entry.value));
    }

    const base: []const BracketPair = if (extends_name) |name| try bases.pairs(name) else &.{};
    var failure: ?collection.MergeFailure = null;
    const merged = collection.mergeCollection(BracketPair, ctx.allocator, base, .{ .items = declared.items, .extending = extending, .removes = remove_names }, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MergeFailed => return bracketsMergeError(ctx, failure.?),
    };
    if (merged.len > max_pairs) return error.InvalidBracketPair;
    try validatePairs(merged);
    return merged;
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
            if (!collection.hasName(BracketPair, brackets, n)) {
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
