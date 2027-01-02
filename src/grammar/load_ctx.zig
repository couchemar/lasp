//! The load context of the parse side: the TOML reader (carrying the
//! diagnostic sink) and the arena allocator, passed as one value (D12).
//! The resolve-side functions keep their `(allocator, ..., diag)` shape.
const schema = @import("grammar_schema");
const std = @import("std");
const ta = @import("toml_access.zig");
const types = @import("types.zig");
const GrammarError = types.GrammarError;
pub const LoadCtx = struct {
    r: ta.Reader,
    allocator: std.mem.Allocator,
    pub fn init(d: *ta.Diagnostic, allocator: std.mem.Allocator) LoadCtx {
        return .{ .r = .{ .diag = d }, .allocator = allocator };
    }
    pub fn diag(self: LoadCtx) *ta.Diagnostic {
        return self.r.diag;
    }
    /// The `Key` a Schema_Table row stands for; an `err` that names no
    /// `GrammarError` variant is a compile error.
    pub fn key(comptime row: schema.KeyRow) ta.Key {
        const invalid = @field(GrammarError, row.err);
        if (comptime row.missing.len != 0) {
            const missing_invalid: GrammarError = @field(GrammarError, row.missing);
            _ = @errorName(missing_invalid);
        }
        return .{ .name = row.name, .path = row.path, .invalid = invalid };
    }
    /// The seam for unknown-key handling: called once for each node that is
    /// a Schema_Table table; returns `node` unchanged while unknown keys are
    /// accepted.
    pub fn enter(self: LoadCtx, comptime table: schema.Table, node: ta.Node) ta.Node {
        _ = self;
        _ = table;
        if (comptime schema.unknown_keys == .reject)
            @compileError("unknown-key rejection is a separate spec (R7); implement the check in LoadCtx.enter first");
        return node;
    }

    /// Read a scalar key as `T` (`f32`, `bool` or `?[]const u8`), falling
    /// back to the row's default (`schema.defaultScalar`).
    /// The ASCII downgrade of a Schema_Table row: only a row marked `ascii`
    /// may call it (a compile error otherwise), and `ascii_rows_test` checks
    /// that every marked row's reader does.
    pub fn requireAscii(self: LoadCtx, comptime table: schema.Table, comptime name: []const u8, value: []const u8) GrammarError!void {
        const row = comptime schema.get(table, name);
        if (comptime !row.ascii) @compileError("LoadCtx.requireAscii on a row not marked ascii: " ++ table.id ++ "." ++ name);
        const display = comptime if (row.path.len != 0) row.path else table.header ++ " " ++ name;
        return ta.requireAsciiValue(self.diag(), display, value);
    }

    pub fn read(self: LoadCtx, comptime T: type, node: ta.Node, comptime table: schema.Table, comptime name: []const u8) GrammarError!T {
        if (comptime schema.get(table, name).merge != .override)
            @compileError("LoadCtx.read reads only override rows, not " ++ table.id ++ "." ++ name);
        const k = comptime key(schema.get(table, name));
        const fallback = comptime schema.defaultScalar(T, table, name);
        return switch (T) {
            f32 => (try self.r.optNumber(node, k)) orelse fallback,
            bool => (try self.r.optBool(node, k)) orelse fallback,
            ?[]const u8 => (try self.r.optString(node, k)) orelse fallback,
            else => @compileError("LoadCtx.read: unsupported type " ++ @typeName(T)),
        };
    }
};

/// The `Key` of the Schema_Table row `name` in `table` (compile error for
/// an unknown name).
pub fn rowKey(comptime table: schema.Table, comptime name: []const u8) ta.Key {
    return comptime LoadCtx.key(schema.get(table, name));
}
/// The `GrammarError` the Schema_Table row `name` in `table` raises when
/// it is absent (its `missing` variant).
pub fn rowMissing(comptime table: schema.Table, comptime name: []const u8) GrammarError {
    return comptime @field(GrammarError, schema.get(table, name).missing);
}
/// True when `node` states the key of the Schema_Table row `name` in `table`.
pub fn hasRow(node: ta.Node, comptime table: schema.Table, comptime name: []const u8) bool {
    return node.has(comptime schema.get(table, name).name);
}

// Convert every row once, so a bad `err` name fails the build even for a
// row the loader does not read yet.
comptime {
    for (schema.tables) |table| {
        for (table.keys) |row| _ = LoadCtx.key(row);
    }
}
