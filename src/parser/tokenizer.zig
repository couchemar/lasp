pub const CommentConfig = @import("../grammar/types.zig").CommentConfig;
const std = @import("std");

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

pub const Token = struct {
    kind: TokenKind,
    start: usize,
    end: usize,
    line: usize,
    col: usize,
    /// Index into the grammar's `Vocabulary` kinds for content tokens; 0 for
    /// structural tokens.
    kind_id: usize = 0,
};

/// Try to match a comment starting at position `start` in `source`.
/// Returns `null` if no comment matches at this position, or the end position
/// (exclusive) of the comment.
/// Implements longest-match semantics: returns the match with longest prefix.
/// For ties of equal length, prefers line prefixes over block delimiter.
fn tryMatchComment(source: []const u8, start: usize, config: CommentConfig) ?usize {
    // Short-circuit if we're at EOF
    if (start >= source.len) return null;

    var best_match: ?usize = null;
    var best_len: usize = 0;
    var best_priority: u32 = 0; // Lower number = higher priority (0=line[0], 1=line[1], ..., large=block)

    // Check all line comment prefixes first (in array order, lower priority number)
    for (config.line_prefixes, 0..) |prefix, idx| {
        if (std.mem.startsWith(u8, source[start..], prefix)) {
            // Found a line comment - scan to end of line or EOF
            var pos = start + prefix.len;
            while (pos < source.len and source[pos] != '\n') : (pos += 1) {}
            // Include the newline in the comment? No - line comment ends at newline exclusive
            const end = pos; // Don't include newline

            // Priority: idx (0 for first line prefix, 1 for second, etc.)
            const priority = @as(u32, @intCast(idx));

            // Check if this is better than current best
            // Longer prefix wins, or same length and lower priority number wins
            const is_better = if (prefix.len > best_len) true else if (prefix.len == best_len and priority < best_priority) true else false;

            if (is_better) {
                best_len = prefix.len;
                best_priority = priority;
                best_match = end;
            }
        }
    }

    // Check block comment (has lower priority than all line prefixes)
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
                        // Block priority is after all line prefixes
                        const priority = @as(u32, @intCast(config.line_prefixes.len)) + 1;

                        // Check if this is better than current best
                        // Longer prefix wins, or same length and this has lower priority number
                        // (but block always has higher priority number than line prefixes)
                        const is_better = if (open_len > best_len) true else if (open_len == best_len and priority < best_priority) true else false;

                        if (is_better) {
                            best_len = open_len;
                            best_priority = priority;
                            best_match = end;
                        }
                        break;
                    }
                    pos += 1;
                }
            }

            if (!found_close) {
                // No closing delimiter found - extend to EOF
                const end = source.len;
                const priority = @as(u32, @intCast(config.line_prefixes.len)) + 1;

                if (open_len > best_len or (open_len == best_len and priority < best_priority)) {
                    best_len = open_len;
                    best_priority = priority;
                    best_match = end;
                }
            }
        }
    }

    return best_match;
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

        if (tryMatchComment(source, self.i, self.comments)) |end| {
            try self.emit(.comment, self.i, end, 0);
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
