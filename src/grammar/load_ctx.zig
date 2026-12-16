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
        return .{ .name = row.name, .path = row.path, .invalid = @field(GrammarError, row.err) };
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
};

// Convert every row once, so a bad `err` name fails the build even for a
// row the loader does not read yet.
comptime {
    for (schema.tables) |table| {
        for (table.keys) |row| _ = LoadCtx.key(row);
    }
}
