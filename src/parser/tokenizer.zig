pub const CommentConfig = @import("../grammar/types.zig").CommentConfig;
const std = @import("std");
const utf8 = @import("../utf8.zig");

pub const TokenKind = enum {
    identifier,
    keyword,
    symbol,
    string,
    number,
    operator,
    newline,
    indent,
    comment,
    delimiter,
};

/// The lowercase name of a built-in token kind, as the JSON output writes it.
pub fn tokenKindName(kind: TokenKind) []const u8 {
    return switch (kind) {
        .identifier => "identifier",
        .keyword => "keyword",
        .symbol => "symbol",
        .string => "string",
        .number => "number",
        .operator => "operator",
        .newline => "newline",
        .indent => "indent",
        .comment => "comment",
        .delimiter => "delimiter",
    };
}

/// Trivia kinds never carry region content.
pub fn isTrivia(kind: TokenKind) bool {
    return switch (kind) {
        .newline, .indent, .comment => true,
        else => false,
    };
}

pub const Token = struct {
    kind: TokenKind,
    start: usize,
    end: usize,
    line: usize,
    col: usize,
    /// Index into the grammar's `Vocabulary` kinds for content tokens; for a
    /// `comment` token, `1 + index` into `CommentConfig.kinds` (0 = plain).
    /// 0 for other structural tokens.
    kind_id: usize = 0,
};

/// A matched comment: its end offset (exclusive) and its kind id (0 = plain,
/// else `1 + index` into `CommentConfig.kinds`).
pub const Comment = struct { end: usize, kind_id: usize };

/// Try to match a comment starting at position `start` in `source`.
/// Returns `null` if no comment matches at this position.
/// The one place a comment's kind is decided: the longest prefix among the
/// line prefixes, every named kind's prefixes and the block opener wins, and
/// the comment has the kind owning that prefix. For ties of equal length
/// (identical prefixes; the loader rejects one in two lists), the earlier
/// entry wins, line prefixes before kinds before the block delimiter.
pub fn tryMatchComment(source: []const u8, start: usize, config: CommentConfig) ?Comment {
    // Short-circuit if we're at EOF
    if (start >= source.len) return null;

    var best_match: ?usize = null;
    var best_len: usize = 0;
    var best_priority: u32 = 0; // Lower number = higher priority (0=line[0], 1=line[1], ..., large=block)
    var best_id: usize = 0;

    // Plain line prefixes first (id 0), then each kind's prefixes (id 1 + index), in array order
    var priority: u32 = 0;
    var list_idx: usize = 0;
    while (list_idx <= config.kinds.len) : (list_idx += 1) {
        const list = if (list_idx == 0) config.line_prefixes else config.kinds[list_idx - 1].prefixes;
        for (list) |prefix| {
            defer priority += 1;
            if (std.mem.startsWith(u8, source[start..], prefix)) {
                // A line comment ends before the newline or at EOF.
                var pos = start + prefix.len;
                while (pos < source.len and source[pos] != '\n') : (pos += 1) {}
                // Longer prefix wins, or same length and lower priority number wins
                if (prefix.len > best_len or (prefix.len == best_len and priority < best_priority)) {
                    best_len = prefix.len;
                    best_priority = priority;
                    best_match = pos;
                    best_id = list_idx;
                }
            }
        }
    }

    // Check block comment (has lower priority than all line prefixes)
    const block_priority = priority + 1;
    if (config.block_open) |open| {
        if (std.mem.startsWith(u8, source[start..], open)) {
            const open_len = open.len;
            const open_end = start + open_len;
            var pos = open_end;
            var found_close = false;

            if (config.block_close) |close| {
                // Find matching close delimiter
                while (pos <= source.len - close.len) {
                    if (std.mem.startsWith(u8, source[pos..], close)) {
                        // Found closing delimiter
                        const end = pos + close.len;
                        found_close = true;
                        // Longer prefix wins, or same length and this has lower priority number
                        // (but block always has higher priority number than line prefixes)
                        if (open_len > best_len or (open_len == best_len and block_priority < best_priority)) {
                            best_len = open_len;
                            best_priority = block_priority;
                            best_match = end;
                            best_id = 0;
                        }
                        break;
                    }
                    pos += 1;
                }
            }

            if (!found_close) {
                // No closing delimiter found - extend to EOF
                const end = source.len;
                if (open_len > best_len or (open_len == best_len and block_priority < best_priority)) {
                    best_len = open_len;
                    best_priority = block_priority;
                    best_match = end;
                    best_id = 0;
                }
            }
        }
    }

    const end = best_match orelse return null;
    return .{ .end = end, .kind_id = best_id };
}

// --- Character classification helpers ---

pub fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Single source of truth for `line`/`col`. Bytes `[0, scanned)` have been
/// folded in; `advance` scans only the bytes consumed since the last call.
/// Only `\n` ends a line.
pub const PositionTracker = struct {
    line: usize = 1,
    line_start: usize = 0,
    scanned: usize = 0,

    pub fn advance(self: *PositionTracker, source: []const u8, to: usize) void {
        std.debug.assert(to >= self.scanned and to <= source.len);
        var p = self.scanned;
        while (p < to) : (p += 1) {
            if (source[p] == '\n') {
                self.line += 1;
                self.line_start = p + 1;
            }
        }
        self.scanned = to;
    }

    /// Position of a token that starts at `start`. Catches the tracker up over
    /// any skipped bytes (whitespace, unknown bytes) first.
    pub fn stampAt(self: *PositionTracker, source: []const u8, start: usize) struct { line: usize, col: usize } {
        self.advance(source, start);
        return .{ .line = self.line, .col = start - self.line_start };
    }
};

/// Shared scanning state for both tokenizer profiles. `emit` is the only place
/// a Token is built; `stepStructural` is the one implementation of newline,
/// indent, whitespace and comment handling.
pub const Scanner = struct {
    source: []const u8,
    comments: CommentConfig,
    allocator: std.mem.Allocator,
    tokens: std.ArrayList(Token) = .empty,
    tracker: PositionTracker = .{},
    i: usize = 0,
    at_line_start: bool = true,

    pub fn init(source: []const u8, comments: CommentConfig, allocator: std.mem.Allocator) Scanner {
        return .{ .source = source, .comments = comments, .allocator = allocator };
    }

    pub fn done(self: *const Scanner) bool {
        return self.i >= self.source.len;
    }

    /// Advances over input no kind claimed: one code point, or one maximal
    /// ill-formed subsequence. The one place unclaimed input is skipped.
    pub fn skipUnclaimed(self: *Scanner) void {
        self.i += utf8.next(self.source, self.i).len;
    }

    /// Stamps line/col from `start`, folds the token's bytes into the tracker
    /// and moves the cursor to `end`.
    pub fn emit(self: *Scanner, kind: TokenKind, start: usize, end: usize, kind_id: usize) !void {
        std.debug.assert(start <= end and end <= self.source.len);
        const pos = self.tracker.stampAt(self.source, start);
        try self.tokens.append(self.allocator, .{
            .kind = kind,
            .start = start,
            .end = end,
            .line = pos.line,
            .col = pos.col,
            .kind_id = kind_id,
        });
        self.tracker.advance(self.source, end);
        self.i = end;
    }

    /// Returns true when it consumed input (the caller `continue`s); false means
    /// the cursor sits on a content byte and `at_line_start` has been cleared.
    pub fn stepStructural(self: *Scanner) !bool {
        const source = self.source;
        const c = source[self.i];

        if (c == '\n') {
            try self.emit(.newline, self.i, self.i + 1, 0);
            self.at_line_start = true;
            const indent_start = self.i;
            var j = indent_start;
            while (j < source.len and isWhitespace(source[j])) : (j += 1) {}
            if (j > indent_start) try self.emit(.indent, indent_start, j, 0);
            return true;
        }

        if (isWhitespace(c)) {
            if (self.at_line_start) {
                const indent_start = self.i;
                var j = indent_start;
                while (j < source.len and isWhitespace(source[j])) : (j += 1) {}
                try self.emit(.indent, indent_start, j, 0);
                self.at_line_start = false;
            } else {
                self.i += 1;
            }
            return true;
        }

        self.at_line_start = false;

        if (tryMatchComment(source, self.i, self.comments)) |comment| {
            try self.emit(.comment, self.i, comment.end, comment.kind_id);
            return true;
        }
        return false;
    }

    pub fn finish(self: *Scanner) ![]Token {
        return self.tokens.toOwnedSlice(self.allocator);
    }
};

/// Independent ground truth for a token position: a plain loop over
/// `source[0..start]`, not the tracker. 1-based line, 0-based column.
pub fn expectedPos(source: []const u8, start: usize) struct { line: usize, col: usize } {
    var line: usize = 1;
    var line_start: usize = 0;
    for (source[0..start], 0..) |b, k| {
        if (b == '\n') {
            line += 1;
            line_start = k + 1;
        }
    }
    return .{ .line = line, .col = start - line_start };
}
