const comment_run_index = @import("comment_run_index.zig");
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const types = @import("../grammar/types.zig");
const Token = tokenizer.Token;

/// One distinct balanced spec (`open`, `close`, optional `separator`).
pub const BalancedKey = struct {
    open: []const u8,
    close: []const u8,
    separator: ?[]const u8,
    /// Pairs that nest, own pair excluded, canonical (grammar) order. Empty = today's behavior.
    nest: []const types.BracketPair = &.{},

    /// The one key equality (texts, not names).
    pub fn eql(a: BalancedKey, b: BalancedKey) bool {
        if (!std.mem.eql(u8, a.open, b.open)) return false;
        if (!std.mem.eql(u8, a.close, b.close)) return false;
        if ((a.separator == null) != (b.separator == null)) return false;
        if (a.separator) |sa| if (!std.mem.eql(u8, sa, b.separator.?)) return false;
        if (a.nest.len != b.nest.len) return false;
        for (a.nest, b.nest) |an, bn| {
            if (!std.mem.eql(u8, an.open, bn.open)) return false;
            if (!std.mem.eql(u8, an.close, bn.close)) return false;
        }
        return true;
    }
};

/// One distinct terminator spec.
pub const TerminatorKey = struct {
    terminator: []const u8,
    at_column: ?u16,
};

pub const none: u32 = std.math.maxInt(u32);

const Facts = struct {
    /// Token index of the matching close, or `none` when unclosed.
    close_index: u32,
    separators: u32,
    has_content: bool,
};

const unclosed: Facts = .{ .close_index = none, .separators = 0, .has_content = false };

/// Facts of one balanced region (count or balanced extent).
pub const Region = struct {
    found_open: bool,
    closed: bool,
    close_end: usize,
    separators: u32,
    has_content: bool,

    pub fn items(self: Region) u32 {
        if (!self.has_content) return 0;
        return @min(self.separators + 1, std.math.maxInt(u32));
    }
};

/// Per-grammar index answering balanced queries in O(1) after one build pass.
pub const BalancedIndex = struct {
    /// next_open[i]: smallest j >= i whose text == open, or tokens_len.
    next_open: []u32,
    /// open_ordinal[j]: ordinal of the open at token j, or none.
    open_ordinal: []u32,
    /// facts[ordinal]: the matching close facts for that own open.
    facts: []const Facts,
    tokens_len: usize,
    source_len: usize,
    /// Pushes and pops of the pair-set stack pass; 0 for a same-text pair (no stack).
    stack_ops: u32 = 0,

    /// One lookup: the region of the own pair for a match.
    /// Start rule: if the match's last token is an own open, use it; else start at search_from.
    pub fn region(self: *const BalancedIndex, match_last: usize, search_from: usize, tokens: []const Token) Region {
        const from = if (match_last < self.tokens_len and self.open_ordinal[match_last] != none) match_last else search_from;
        const o = self.next_open[from];
        if (o >= self.tokens_len) {
            return .{ .found_open = false, .closed = false, .close_end = self.source_len, .separators = 0, .has_content = false };
        }
        const f = self.facts[self.open_ordinal[o]];
        if (f.close_index == none) {
            return .{ .found_open = true, .closed = false, .close_end = self.source_len, .separators = f.separators, .has_content = f.has_content };
        }
        return .{ .found_open = true, .closed = true, .close_end = tokens[f.close_index].end, .separators = f.separators, .has_content = f.has_content };
    }
};

fn text(source: []const u8, tokens: []const Token, i: usize) []const u8 {
    return source[tokens[i].start..tokens[i].end];
}

/// Build the index of one balanced spec: the shared arrays (`next_open`, `open_ordinal`,
/// one `Facts` per own open), then the builder the spec's shape needs fills `facts`.
pub fn buildBalanced(
    allocator: std.mem.Allocator,
    tokens: []const Token,
    source: []const u8,
    key: BalancedKey,
) !BalancedIndex {
    const n = tokens.len;
    const next_open = try allocator.alloc(u32, n + 1);
    errdefer allocator.free(next_open);
    next_open[n] = @intCast(n);
    var i = n;
    while (i > 0) {
        i -= 1;
        next_open[i] = if (std.mem.eql(u8, text(source, tokens, i), key.open)) @intCast(i) else next_open[i + 1];
    }

    const open_ordinal = try allocator.alloc(u32, n);
    errdefer allocator.free(open_ordinal);
    @memset(open_ordinal, none);
    var open_count: usize = 0;
    for (0..n) |k| {
        if (std.mem.eql(u8, text(source, tokens, k), key.open)) {
            open_ordinal[k] = @intCast(open_count);
            open_count += 1;
        }
    }
    const facts = try allocator.alloc(Facts, open_count);
    errdefer allocator.free(facts);
    @memset(facts, unclosed);

    const stack_ops = if (std.mem.eql(u8, key.open, key.close))
        try buildSameText(allocator, tokens, source, key, open_ordinal, facts)
    else
        try buildPairSet(allocator, tokens, source, key, open_ordinal, facts);
    return .{
        .next_open = next_open,
        .open_ordinal = open_ordinal,
        .facts = facts,
        .tokens_len = n,
        .source_len = source.len,
        .stack_ops = stack_ops,
    };
}

/// Builder for a same-text pair (`open == close`): every occurrence opens, and the next
/// occurrence closes it. Facts come from prefix sums over the tokens between the two.
fn buildSameText(
    allocator: std.mem.Allocator,
    tokens: []const Token,
    source: []const u8,
    key: BalancedKey,
    open_ordinal: []const u32,
    facts: []Facts,
) !u32 {
    const n = tokens.len;
    const prefix_sep = try allocator.alloc(u32, n + 1);
    defer allocator.free(prefix_sep);
    const prefix_content = try allocator.alloc(u32, n + 1);
    defer allocator.free(prefix_content);
    prefix_sep[0] = 0;
    prefix_content[0] = 0;
    for (0..n) |k| {
        const is_sep = if (key.separator) |sep| std.mem.eql(u8, text(source, tokens, k), sep) else false;
        const is_content = !is_sep and !tokenizer.isTrivia(tokens[k].kind);
        prefix_sep[k + 1] = prefix_sep[k] + @intFromBool(is_sep);
        prefix_content[k + 1] = prefix_content[k] + @intFromBool(is_content);
    }

    const occ_idx = try allocator.alloc(u32, facts.len);
    defer allocator.free(occ_idx);
    for (0..n) |k| {
        if (open_ordinal[k] != none) occ_idx[open_ordinal[k]] = @intCast(k);
    }
    for (facts, 0..) |*f, oi| {
        const o_tok = occ_idx[oi];
        const c_tok: u32 = if (oi + 1 < facts.len) occ_idx[oi + 1] else none;
        const c_end: u32 = if (c_tok == none) @intCast(n) else c_tok;
        f.* = .{
            .close_index = c_tok,
            .separators = prefix_sep[c_end] - prefix_sep[o_tok + 1],
            .has_content = prefix_content[c_end] - prefix_content[o_tok + 1] > 0,
        };
    }
    return 0;
}

const Pair = struct { open: []const u8, close: []const u8 };

const StackEntry = struct { pair_id: u16, ordinal: u32 };

/// The own-pair owner on top of the stack, if the top is an own-pair instance.
fn ownOwner(stack: []const StackEntry) ?StackEntry {
    if (stack.len == 0) return null;
    const top = stack[stack.len - 1];
    return if (top.pair_id == 0) top else null;
}

/// Builder for distinct open/close texts: one forward pass with a stack over the pair set
/// (own pair first, then `nest`). A closer pops down to its nearest open (opens above it
/// stay unclosed); a closer with no open on the stack is ignored. Each token is credited
/// to the own-pair instance on top of the stack. Returns the pushes plus pops made.
fn buildPairSet(
    allocator: std.mem.Allocator,
    tokens: []const Token,
    source: []const u8,
    key: BalancedKey,
    open_ordinal: []const u32,
    facts: []Facts,
) !u32 {
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(allocator);
    try pairs.append(allocator, .{ .open = key.open, .close = key.close });
    for (key.nest) |p| try pairs.append(allocator, .{ .open = p.open, .close = p.close });

    var stack: std.ArrayList(StackEntry) = .empty;
    defer stack.deinit(allocator);
    const on_stack = try allocator.alloc(u32, pairs.items.len);
    defer allocator.free(on_stack);
    @memset(on_stack, 0);

    var stack_ops: u32 = 0;
    for (0..tokens.len) |k| {
        const t = text(source, tokens, k);
        var classified: enum { none, open, close } = .none;
        var pair_id: u16 = 0;
        for (pairs.items, 0..) |p, pid| {
            if (std.mem.eql(u8, t, p.close)) {
                classified = .close;
                pair_id = @intCast(pid);
                break;
            }
            if (std.mem.eql(u8, t, p.open)) {
                classified = .open;
                pair_id = @intCast(pid);
                break;
            }
        }

        switch (classified) {
            .close => {
                if (on_stack[pair_id] == 0) continue; // stray: ignored, not content
                while (stack.pop()) |top| {
                    on_stack[top.pair_id] -= 1;
                    stack_ops += 1;
                    if (top.pair_id == pair_id) {
                        if (pair_id == 0) facts[top.ordinal].close_index = @intCast(k);
                        break;
                    }
                }
                if (ownOwner(stack.items)) |owner| facts[owner.ordinal].has_content = true;
            },
            .open => {
                if (ownOwner(stack.items)) |owner| facts[owner.ordinal].has_content = true;
                const ord: u32 = if (pair_id == 0) open_ordinal[k] else none;
                try stack.append(allocator, .{ .pair_id = pair_id, .ordinal = ord });
                on_stack[pair_id] += 1;
                stack_ops += 1;
            },
            .none => {
                const owner = ownOwner(stack.items) orelse continue;
                if (key.separator) |sep| {
                    if (std.mem.eql(u8, t, sep)) {
                        facts[owner.ordinal].separators += 1;
                        continue;
                    }
                }
                if (!tokenizer.isTrivia(tokens[k].kind)) facts[owner.ordinal].has_content = true;
            },
        }
    }
    return stack_ops;
}

/// One backward pass for the first qualifying terminator at/after each token.
pub fn buildTerminator(
    allocator: std.mem.Allocator,
    tokens: []const Token,
    source: []const u8,
    key: TerminatorKey,
) !TerminatorIndex {
    const n = tokens.len;
    const next_term = try allocator.alloc(u32, n + 1);
    errdefer allocator.free(next_term);
    next_term[n] = @intCast(n);
    var i = n;
    while (i > 0) {
        i -= 1;
        var hit = std.mem.eql(u8, text(source, tokens, i), key.terminator);
        if (hit) {
            if (key.at_column) |col| hit = tokens[i].col == @as(usize, col);
        }
        next_term[i] = if (hit) @intCast(i) else next_term[i + 1];
    }
    return .{ .next_term = next_term, .tokens_len = n, .source_len = source.len };
}

pub const TerminatorIndex = struct {
    next_term: []u32,
    tokens_len: usize,
    source_len: usize,

    /// Token end of the first terminator at/after `search_from`, or source.len.
    pub fn scan(self: *const TerminatorIndex, search_from: usize, tokens: []const Token) usize {
        const i = self.next_term[search_from];
        if (i >= self.tokens_len) return self.source_len;
        return tokens[i].end;
    }

    pub fn found(self: *const TerminatorIndex, search_from: usize) bool {
        return self.next_term[search_from] < self.tokens_len;
    }
};

const Entry = struct {
    key: BalancedKey,
    index: BalancedIndex,
};

const TermEntry = struct {
    key: TerminatorKey,
    index: TerminatorIndex,
};

const CommentRunEntry = struct {
    key: comment_run_index.RunKey,
    index: comment_run_index.CommentRunIndex,
};

/// Per-parse cache: one index per distinct spec, built lazily on first use.
pub const ScanCache = struct {
    balanced_entries: std.ArrayList(Entry) = .empty,
    terminator_entries: std.ArrayList(TermEntry) = .empty,
    comment_run_entries: std.ArrayList(CommentRunEntry) = .empty,

    /// Number of indexes built so far (one per distinct spec used).
    pub fn builtCount(self: *const ScanCache) usize {
        return self.balanced_entries.items.len + self.terminator_entries.items.len + self.comment_run_entries.items.len;
    }

    /// The CommentRunIndex of `key` (one per distinct kind and join). Mutable:
    /// a run's text is memoized in the index on first use.
    pub fn commentRun(
        self: *ScanCache,
        allocator: std.mem.Allocator,
        tokens: []const Token,
        key: comment_run_index.RunKey,
    ) !*comment_run_index.CommentRunIndex {
        for (self.comment_run_entries.items) |*e| {
            if (e.key.kind_id == key.kind_id and std.mem.eql(u8, e.key.join, key.join))
                return &e.index;
        }
        try self.comment_run_entries.append(allocator, .{ .key = key, .index = try comment_run_index.build(allocator, tokens, key) });
        return &self.comment_run_entries.items[self.comment_run_entries.items.len - 1].index;
    }

    pub fn balanced(
        self: *ScanCache,
        allocator: std.mem.Allocator,
        tokens: []const Token,
        source: []const u8,
        key: BalancedKey,
    ) !*const BalancedIndex {
        for (self.balanced_entries.items) |*e| {
            if (e.key.eql(key)) return &e.index;
        }
        try self.balanced_entries.append(allocator, .{ .key = key, .index = try buildBalanced(allocator, tokens, source, key) });
        return &self.balanced_entries.items[self.balanced_entries.items.len - 1].index;
    }

    pub fn terminator(
        self: *ScanCache,
        allocator: std.mem.Allocator,
        tokens: []const Token,
        source: []const u8,
        key: TerminatorKey,
    ) !*const TerminatorIndex {
        for (self.terminator_entries.items) |*e| {
            if (std.mem.eql(u8, e.key.terminator, key.terminator) and e.key.at_column == key.at_column)
                return &e.index;
        }
        try self.terminator_entries.append(allocator, .{ .key = key, .index = try buildTerminator(allocator, tokens, source, key) });
        return &self.terminator_entries.items[self.terminator_entries.items.len - 1].index;
    }
};
