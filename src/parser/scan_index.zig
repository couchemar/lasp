const comment_run_index = @import("comment_run_index.zig");
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;

/// One distinct balanced spec (`open`, `close`, optional `separator`).
pub const BalancedKey = struct {
    open: []const u8,
    close: []const u8,
    separator: ?[]const u8,
};

/// One distinct terminator spec.
pub const TerminatorKey = struct {
    terminator: []const u8,
    at_column: ?u16,
};

pub const MatchInfo = struct {
    /// Token index of the matching close, or `none` when unclosed.
    close_index: u32,
    separators: u32,
    saw_content: bool,
};

pub const none: u32 = std.math.maxInt(u32);

pub const BalancedResult = struct {
    found_open: bool,
    closed: bool,
    close_end: usize,
    separators: u32,
    saw_content: bool,
};

/// Per-grammar index answering balanced queries in O(1) after one build pass.
pub const BalancedIndex = struct {
    /// next_open[i]: smallest j >= i whose text == open, or tokens_len.
    next_open: []u32,
    /// open_ordinal[j]: ordinal of the open at token j, or none.
    open_ordinal: []u32,
    /// match[ordinal]: the matching close facts.
    match: []MatchInfo,
    /// open == close only: next_occ[i] is the next occurrence at/after i.
    next_occ: []u32,
    /// open == close only: prefix counts of separator/content tokens before i.
    prefix_sep: []u32,
    prefix_content: []u32,
    tokens_len: usize,
    source_len: usize,

    pub fn scan(self: *const BalancedIndex, search_from: usize, tokens: []const Token) BalancedResult {
        if (self.next_occ.len > 0) {
            const o = self.next_occ[search_from];
            if (o >= self.tokens_len) {
                return .{ .found_open = false, .closed = false, .close_end = self.source_len, .separators = 0, .saw_content = false };
            }
            const c = self.next_occ[o + 1];
            const closed = c < self.tokens_len;
            const end = if (closed) tokens[c].end else self.source_len;
            const sep = self.prefix_sep[c] - self.prefix_sep[o + 1];
            const content = self.prefix_content[c] - self.prefix_content[o + 1];
            return .{ .found_open = true, .closed = closed, .close_end = end, .separators = sep, .saw_content = content > 0 };
        }
        const o = self.next_open[search_from];
        if (o >= self.tokens_len) {
            return .{ .found_open = false, .closed = false, .close_end = self.source_len, .separators = 0, .saw_content = false };
        }
        const m = self.match[self.open_ordinal[o]];
        if (m.close_index == none) {
            return .{ .found_open = true, .closed = false, .close_end = self.source_len, .separators = m.separators, .saw_content = m.saw_content };
        }
        return .{ .found_open = true, .closed = true, .close_end = tokens[m.close_index].end, .separators = m.separators, .saw_content = m.saw_content };
    }
};

fn text(source: []const u8, tokens: []const Token, i: usize) []const u8 {
    return source[tokens[i].start..tokens[i].end];
}

/// One backward pass for next_open, then one forward stack pass for matches.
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

    if (std.mem.eql(u8, key.open, key.close)) {
        const next_occ = try allocator.alloc(u32, n + 1);
        errdefer allocator.free(next_occ);
        next_occ[n] = @intCast(n);
        var j = n;
        while (j > 0) {
            j -= 1;
            next_occ[j] = if (std.mem.eql(u8, text(source, tokens, j), key.open)) @intCast(j) else next_occ[j + 1];
        }
        const prefix_sep = try allocator.alloc(u32, n + 1);
        errdefer allocator.free(prefix_sep);
        const prefix_content = try allocator.alloc(u32, n + 1);
        errdefer allocator.free(prefix_content);
        prefix_sep[0] = 0;
        prefix_content[0] = 0;
        for (0..n) |k| {
            const is_sep = key.separator != null and std.mem.eql(u8, text(source, tokens, k), key.separator.?);
            prefix_sep[k + 1] = prefix_sep[k] + @intFromBool(is_sep);
            prefix_content[k + 1] = prefix_content[k] + @intFromBool(!is_sep);
        }
        return .{
            .next_open = next_open,
            .open_ordinal = &.{},
            .match = &.{},
            .next_occ = next_occ,
            .prefix_sep = prefix_sep,
            .prefix_content = prefix_content,
            .tokens_len = n,
            .source_len = source.len,
        };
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
    const match = try allocator.alloc(MatchInfo, open_count);
    errdefer allocator.free(match);
    for (match) |*m| m.* = .{ .close_index = none, .separators = 0, .saw_content = false };

    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(allocator);
    for (0..n) |k| {
        const t = text(source, tokens, k);
        if (std.mem.eql(u8, t, key.close)) {
            if (stack.items.len > 0) {
                const ord = stack.pop().?;
                match[ord].close_index = @intCast(k);
            }
            continue;
        }
        if (std.mem.eql(u8, t, key.open)) {
            try stack.append(allocator, open_ordinal[k]);
            continue;
        }
        if (stack.items.len > 0) {
            const ord = stack.items[stack.items.len - 1];
            if (key.separator) |sep| {
                if (std.mem.eql(u8, t, sep)) {
                    match[ord].separators += 1;
                    continue;
                }
            }
            match[ord].saw_content = true;
        }
    }
    return .{
        .next_open = next_open,
        .open_ordinal = open_ordinal,
        .match = match,
        .next_occ = &.{},
        .prefix_sep = &.{},
        .prefix_content = &.{},
        .tokens_len = n,
        .source_len = source.len,
    };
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
            if (std.mem.eql(u8, e.key.open, key.open) and
                std.mem.eql(u8, e.key.close, key.close) and
                ((e.key.separator == null and key.separator == null) or
                    (e.key.separator != null and key.separator != null and std.mem.eql(u8, e.key.separator.?, key.separator.?))))
                return &e.index;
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
