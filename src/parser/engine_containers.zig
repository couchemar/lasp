//! Containers and visibility rules for the parser engine: the lookback
//! window, the block stack and the opt-in visible kinds. No dependency on
//! `ParseState`; the parse loop (`engine.zig`) owns the state that uses them.

const grammar_model = @import("../grammar/grammar_model.zig");
const std = @import("std");
const token_vocab = @import("../grammar/token_vocab.zig");
const tokenizer = @import("tokenizer.zig");

const Token = tokenizer.Token;

// --- LookbackBuffer: dynamically-sized circular buffer ---

pub const LookbackBuffer = struct {
    entries: [][]const u8,
    capacity: usize,
    count: usize = 0,
    write_pos: usize = 0,

    pub fn init(allocator: std.mem.Allocator, requested_capacity: usize) !LookbackBuffer {
        const cap = @max(requested_capacity, 4);
        const entries = try allocator.alloc([]const u8, cap);
        @memset(entries, &.{});
        return .{ .entries = entries, .capacity = cap };
    }

    /// What one `push` overwrote: enough to undo it.
    pub const Undo = struct {
        evicted: []const u8,
        was_full: bool,
    };

    pub fn push(self: *LookbackBuffer, text: []const u8) void {
        _ = self.pushWithUndo(text);
    }

    pub fn pushWithUndo(self: *LookbackBuffer, text: []const u8) Undo {
        const undo: Undo = .{ .evicted = self.entries[self.write_pos], .was_full = self.count >= self.capacity };
        self.entries[self.write_pos] = text;
        self.write_pos = (self.write_pos + 1) % self.capacity;
        if (self.count < self.capacity) self.count += 1;
        return undo;
    }

    /// Reverses the most recent not yet undone `pushWithUndo` (last in, first out).
    pub fn unpush(self: *LookbackBuffer, undo: Undo) void {
        self.write_pos = (self.write_pos + self.capacity - 1) % self.capacity;
        self.entries[self.write_pos] = undo.evicted;
        if (!undo.was_full) self.count -= 1;
    }

    pub fn contains(self: LookbackBuffer, text: []const u8) bool {
        const valid = @min(self.count, self.capacity);
        for (0..valid) |i| {
            // Read from oldest to newest
            const idx = if (self.count >= self.capacity)
                (self.write_pos + i) % self.capacity
            else
                i;
            if (std.mem.eql(u8, self.entries[idx], text)) return true;
        }
        return false;
    }

    /// Check if any of the last `window` entries matches any value in `values`.
    pub fn containsAny(self: LookbackBuffer, values: []const []const u8, window: usize) bool {
        const valid = @min(self.count, @min(window, self.capacity));
        for (0..valid) |i| {
            // Read from newest to oldest
            const idx = if (self.count >= self.capacity)
                (self.write_pos + self.capacity - 1 - i) % self.capacity
            else if (self.count > i)
                self.count - 1 - i
            else
                break;
            for (values) |val| {
                if (std.mem.eql(u8, self.entries[idx], val)) return true;
            }
        }
        return false;
    }
};

// --- BlockStack: tracks nested open/close delimiter byte offsets ---

pub const BlockStack = struct {
    pub const Node = struct {
        offset: usize,
        parent: ?u32,
    };

    pub const Mark = struct {
        token_index: usize,
        top: ?u32,
        nodes_len: u32,
    };

    nodes: std.ArrayList(Node) = .empty,
    top_index: ?u32 = null,
    marks: std.ArrayList(Mark) = .empty,

    pub fn push(self: *BlockStack, allocator: std.mem.Allocator, offset: usize) !void {
        const idx: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(allocator, .{ .offset = offset, .parent = self.top_index });
        self.top_index = idx;
    }

    pub fn pop(self: *BlockStack) void {
        const t = self.top_index orelse return;
        self.top_index = self.nodes.items[t].parent;
    }

    pub fn top(self: BlockStack) ?usize {
        const t = self.top_index orelse return null;
        return self.nodes.items[t].offset;
    }

    pub fn markAt(self: *BlockStack, allocator: std.mem.Allocator, token_index: usize) !void {
        try self.marks.append(allocator, .{
            .token_index = token_index,
            .top = self.top_index,
            .nodes_len = @intCast(self.nodes.items.len),
        });
    }

    pub fn restoreBefore(self: *BlockStack, token_index: usize) void {
        var i: usize = self.marks.items.len;
        while (i > 0) {
            i -= 1;
            const m = self.marks.items[i];
            if (m.token_index < token_index) {
                self.top_index = m.top;
                self.nodes.shrinkRetainingCapacity(m.nodes_len);
                self.marks.shrinkRetainingCapacity(i + 1);
                return;
            }
        }
        self.top_index = null;
        self.nodes.shrinkRetainingCapacity(0);
        self.marks.clearRetainingCapacity();
    }

    /// Drops everything a rewind can no longer reach: all marks, and every
    /// node above `top_index` (popped nodes; live nodes are ancestors of the
    /// top and have smaller indexes). Called when no attempt is in flight, so
    /// memory is O(attempt length + nesting depth), not O(N).
    pub fn settle(self: *BlockStack) void {
        self.marks.clearRetainingCapacity();
        const keep: usize = if (self.top_index) |t| @as(usize, t) + 1 else 0;
        self.nodes.shrinkRetainingCapacity(keep);
    }

    pub fn deinit(self: *BlockStack, allocator: std.mem.Allocator) void {
        self.nodes.deinit(allocator);
        self.marks.deinit(allocator);
    }
};

/// Token kinds that take part in matching only when a pattern names them.
pub const Visible = struct {
    strings: bool,
    /// Bit `k` set: named comment kind id `k + 1` is referenced by a pattern
    /// (the loader allows at most 8 kinds).
    comment_kinds: u8,
};

/// Returns true for tokens the engine should skip under `visible`.
pub fn shouldSkip(token: Token, visible: Visible) bool {
    if (!tokenizer.isTrivia(token.kind)) return token.kind == .string and !visible.strings;
    if (token.kind != .comment) return true;
    return token.kind_id == 0 or token.kind_id > 8 or (visible.comment_kinds >> @intCast(token.kind_id - 1)) & 1 == 0;
}

/// The one computation of the opt-in visible kinds, made once per parse.
/// `comment_kinds` has a bit for every named comment kind a pattern
/// references. `strings` is true when any pattern sequence references the
/// string kind: a bare `string`/`STRING` matcher, or a vocabulary kind
/// reference whose Class is string. Those tokens then participate in
/// matching; otherwise they are skipped exactly as before, preserving
/// byte-identity.
pub fn visibleKinds(patterns: []const grammar_model.Pattern, vocab: ?*const token_vocab.Vocabulary) Visible {
    var visible: Visible = .{ .strings = false, .comment_kinds = 0 };
    for (patterns) |p| {
        for (p.sequence) |elem| {
            switch (elem.matcher.kind) {
                .one => |k| {
                    if (k == .string) visible.strings = true;
                },
                .comment_kind => |id| {
                    if (id >= 1 and id <= 8) visible.comment_kinds |= @as(u8, 1) << @intCast(id - 1);
                },
                .id => |id| {
                    if (vocab) |v| {
                        if (v.kinds.len > id and v.kinds[id].class == .string) visible.strings = true;
                    }
                },
                else => {},
            }
        }
    }
    return visible;
}
