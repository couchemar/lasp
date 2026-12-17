//! CommentRunIndex: per-parse answer to "which run of comments of one kind
//! ends on the line directly above this token", built in one pass over the
//! tokens per distinct (kind id, join) key. The one place a comment run's
//! adjacency and its text are decided (doc-comments design D7, D8).
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const Token = tokenizer.Token;

/// One distinct `[[patterns.leading_comment]]` spec as the index sees it.
pub const RunKey = struct { kind_id: usize, join: []const u8 };

/// A run's token range: its first and last comment token (indices into tokens).
pub const RunRange = struct { first_tok: u32, last_tok: u32 };

const Run = struct {
    range: RunRange,
    last_line: usize,
    /// The joined text, built on first use and shared by every lookup.
    text: ?[]const u8 = null,
};

const none = std.math.maxInt(u32);

/// True when `tokens[i]` can be part of a run of kind `kind_id`: a named
/// comment token of that kind that is Standalone (the first token of its
/// line: no token before it, or a newline or indent token).
pub fn qualifies(tokens: []const Token, i: usize, kind_id: usize) bool {
    const t = tokens[i];
    if (t.kind != .comment or kind_id == 0 or t.kind_id != kind_id) return false;
    if (i == 0) return true;
    const prev = tokens[i - 1].kind;
    return prev == .newline or prev == .indent;
}

/// The text of one comment line (D8): the longest of `prefixes` that the
/// token text starts with removed, then one leading ASCII space, then one
/// trailing carriage return. Everything else stays verbatim.
pub fn lineText(token_text: []const u8, prefixes: []const []const u8) []const u8 {
    var cut: usize = 0;
    for (prefixes) |p| {
        if (p.len > cut and std.mem.startsWith(u8, token_text, p)) cut = p.len;
    }
    var s = token_text[cut..];
    if (s.len > 0 and s[0] == ' ') s = s[1..];
    if (s.len > 0 and s[s.len - 1] == '\r') s = s[0 .. s.len - 1];
    return s;
}

pub const CommentRunIndex = struct {
    runs: []Run,
    /// Per token index i: the ordinal of the latest run that started before
    /// token i (`none` when there is none).
    last_run_before: []u32,

    /// The maximal run whose last line is `origin_line - 1`, for a match whose
    /// first token is `origin_index`. O(1).
    pub fn lookupRun(self: *const CommentRunIndex, origin_index: usize, origin_line: usize) ?u32 {
        std.debug.assert(origin_index < self.last_run_before.len);
        const r = self.last_run_before[origin_index];
        if (r == none) return null;
        if (self.runs[r].last_line + 1 != origin_line) return null;
        return r;
    }

    pub fn range(self: *const CommentRunIndex, run: u32) RunRange {
        return self.runs[run].range;
    }

    /// The joined text of `run`, built once and memoized. `built_bytes`, when
    /// given, is increased by the bytes built (the `comment_run_bytes` counter).
    pub fn text(
        self: *CommentRunIndex,
        allocator: std.mem.Allocator,
        tokens: []const Token,
        source: []const u8,
        key: RunKey,
        prefixes: []const []const u8,
        run: u32,
        built_bytes: ?*usize,
    ) ![]const u8 {
        const r = &self.runs[run];
        if (r.text) |t| return t;
        var out: std.ArrayList(u8) = .empty;
        var first = true;
        var k: usize = r.range.first_tok;
        while (k <= r.range.last_tok) : (k += 1) {
            const t = tokens[k];
            if (!qualifies(tokens, k, key.kind_id)) continue;
            if (!first) try out.appendSlice(allocator, key.join);
            first = false;
            try out.appendSlice(allocator, lineText(source[t.start..t.end], prefixes));
        }
        const joined = try out.toOwnedSlice(allocator);
        if (built_bytes) |b| b.* += joined.len;
        r.text = joined;
        return joined;
    }
};

/// One pass over `tokens`: consecutive-line runs of Standalone comment tokens
/// of `key.kind_id`. A line comment fills the rest of its line, so two
/// qualifying tokens on consecutive lines have only structural tokens
/// between them, and the line test is the whole adjacency rule.
pub fn build(allocator: std.mem.Allocator, tokens: []const Token, key: RunKey) !CommentRunIndex {
    std.debug.assert(tokens.len < none);
    const last_run_before = try allocator.alloc(u32, tokens.len);
    var runs: std.ArrayList(Run) = .empty;
    var current: u32 = none;
    for (tokens, 0..) |t, i| {
        last_run_before[i] = current;
        if (!qualifies(tokens, i, key.kind_id)) continue;
        const idx: u32 = @intCast(i);
        if (current != none and runs.items[current].last_line + 1 == t.line) {
            runs.items[current].last_line = t.line;
            runs.items[current].range.last_tok = idx;
        } else {
            try runs.append(allocator, .{ .range = .{ .first_tok = idx, .last_tok = idx }, .last_line = t.line });
            current = @intCast(runs.items.len - 1);
        }
    }
    return .{ .runs = try runs.toOwnedSlice(allocator), .last_run_before = last_run_before };
}
