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
    /// Index into the grammar's KindVocabulary for content tokens; 0 for structural
    /// tokens and for the default-profile path.
    kind_id: usize = 0,
};

/// A 256-entry membership bitset compiled from a char-set spec.
pub const CharClass = struct {
    bits: [256]bool = [_]bool{false} ** 256,

    pub fn set(self: *CharClass, c: u8) void {
        self.bits[c] = true;
    }

    pub fn contains(self: CharClass, c: u8) bool {
        return self.bits[c];
    }
};

pub const CharClassRun = struct {
    start: CharClass,
    cont: CharClass,
};

pub const DelimitedSpan = struct {
    open: []const u8,
    close: []const u8,
    escape: ?u8,
};

/// A numeric run with an optional fraction and exponent: digits, then
/// optionally one fraction separator byte followed by more digits (`1.5`),
/// then optionally one exponent marker byte (any byte of the `exponent` set),
/// an optional `+`/`-` sign, and more digits (`1.5e-2`, `1.0E3`). Each part is
/// taken only when a digit follows it, so a form-ending separator (`1.`) or a
/// bare exponent marker (`1e`) stays a separate token.
pub const NumberRun = struct {
    start: CharClass,
    cont: CharClass,
    fraction: ?u8,
    exponent: ?CharClass,
};

pub const Recognizer = union(enum) {
    char_class_run: CharClassRun,
    number_run: NumberRun,
    delimited_span: DelimitedSpan,
    literal_set: []const []const u8,
};

pub const KindDefinition = struct {
    name: []const u8,
    recognizer: Recognizer,
};

pub const KindVocabulary = struct {
    kinds: []const KindDefinition,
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

pub fn isAlpha(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
}

pub fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

pub fn isAlphaNum(c: u8) bool {
    return isAlpha(c) or isDigit(c) or c == '_';
}

/// True when `c` is one of the bytes in `set`.
fn oneOf(c: u8, set: []const u8) bool {
    return std.mem.indexOfScalar(u8, set, c) != null;
}

pub fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn isKeyword(text: []const u8, keyword_table: []const []const u8) bool {
    for (keyword_table) |kw| {
        if (std.mem.eql(u8, text, kw)) return true;
    }
    return false;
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

/// Tokenizes source bytes into an array of Tokens.
/// Keywords are recognized via the optional keyword_table.
/// Comment recognition uses the provided CommentConfig.
/// All allocations use the provided allocator (arena).
pub fn tokenize(
    source: []const u8,
    keyword_table: ?[]const []const u8,
    comments: CommentConfig,
    allocator: std.mem.Allocator,
) ![]Token {
    if (source.len == 0) return &[_]Token{};

    var sc = Scanner.init(source, comments, allocator);

    while (!sc.done()) {
        if (try sc.stepStructural()) continue;

        const i = sc.i;
        const c = source[i];

        // String literals: "..." or '...'
        if (c == '"' or c == '\'') {
            var j = i + 1;
            scan: while (j < source.len) {
                if (source[j] == '\\') {
                    j = @min(j + 2, source.len); // skip escaped char; never past EOF
                    continue :scan;
                }
                if (source[j] == c) {
                    j += 1;
                    break;
                }
                j += 1;
            }
            // If we exited without finding closing quote, j == source.len (unclosed string)
            try sc.emit(.string, i, j, 0);
            continue;
        }

        // Numbers: [0-9]+ with optional single '.'
        if (isDigit(c)) {
            var j = i;
            while (j < source.len and isDigit(source[j])) : (j += 1) {}
            if (j < source.len and source[j] == '.') {
                j += 1;
                while (j < source.len and isDigit(source[j])) : (j += 1) {}
            }
            try sc.emit(.number, i, j, 0);
            continue;
        }

        // Identifiers and keywords: [a-zA-Z_][a-zA-Z0-9_]*
        if (isAlpha(c) or c == '_') {
            var j = i;
            while (j < source.len and isAlphaNum(source[j])) : (j += 1) {}
            const kind: TokenKind = if (keyword_table) |kt|
                (if (isKeyword(source[i..j], kt)) TokenKind.keyword else TokenKind.identifier)
            else
                .identifier;
            try sc.emit(kind, i, j, 0);
            continue;
        }

        if (oneOf(c, "+-*/=<>!&|^%~")) {
            try sc.emit(.operator, i, i + 1, 0);
            continue;
        }
        if (oneOf(c, "(){}[]")) {
            try sc.emit(.delimiter, i, i + 1, 0);
            continue;
        }
        if (oneOf(c, ",;:.@?")) {
            try sc.emit(.symbol, i, i + 1, 0);
            continue;
        }

        // Unknown bytes — skip
        sc.i += 1;
    }

    return sc.finish();
}

// --- Vocabulary-driven scan ([tokens] grammars) ---

fn tryRecognizer(rec: Recognizer, source: []const u8, at: usize) ?usize {
    return switch (rec) {
        .char_class_run => |r| {
            if (at >= source.len or !r.start.contains(source[at])) return null;
            var end = at + 1;
            while (end < source.len and r.cont.contains(source[end])) : (end += 1) {}
            return end;
        },
        .number_run => |r| {
            if (at >= source.len or !r.start.contains(source[at])) return null;
            var end = at + 1;
            while (true) {
                if (end >= source.len) break;
                if (!r.cont.contains(source[end])) break;
                end += 1;
            }
            if (r.fraction) |f| {
                if (source.len > end + 1 and source[end] == f and r.cont.contains(source[end + 1])) {
                    end += 1;
                    while (true) {
                        if (end >= source.len) break;
                        if (!r.cont.contains(source[end])) break;
                        end += 1;
                    }
                }
            }
            if (r.exponent) |e| {
                var p = end;
                if (source.len > p and e.contains(source[p])) {
                    p += 1;
                    if (source.len > p and (source[p] == '+' or source[p] == '-')) p += 1;
                    if (source.len > p and r.cont.contains(source[p])) {
                        end = p;
                        while (true) {
                            if (end >= source.len) break;
                            if (!r.cont.contains(source[end])) break;
                            end += 1;
                        }
                    }
                }
            }
            return end;
        },
        .delimited_span => |d| {
            if (!std.mem.startsWith(u8, source[at..], d.open)) return null;
            var pos = at + d.open.len;
            while (pos < source.len) {
                if (d.escape) |esc| {
                    if (source[pos] == esc) {
                        pos += 2;
                        continue;
                    }
                }
                if (std.mem.startsWith(u8, source[pos..], d.close)) {
                    return pos + d.close.len;
                }
                pos += 1;
            }
            return source.len; // unclosed span extends to EOF
        },
        .literal_set => |set| {
            var best: usize = 0;
            for (set) |lit| {
                if (lit.len > best and std.mem.startsWith(u8, source[at..], lit)) {
                    best = lit.len;
                }
            }
            if (best > 0) return at + best;
            return null;
        },
    };
}

fn kindTokenKind(name: []const u8, rec: Recognizer) TokenKind {
    if (std.mem.eql(u8, name, "identifier")) return .identifier;
    if (std.mem.eql(u8, name, "keyword")) return .keyword;
    if (std.mem.eql(u8, name, "symbol")) return .symbol;
    if (std.mem.eql(u8, name, "string")) return .string;
    if (std.mem.eql(u8, name, "number")) return .number;
    if (std.mem.eql(u8, name, "operator")) return .operator;
    if (std.mem.eql(u8, name, "delimiter")) return .delimiter;
    // Custom (non-built-in) kind names fall back to a content kind derived from
    // their recognizer shape so default matching paths (e.g. .punctuation
    // matchers against literal-set tokens) keep working.
    return switch (rec) {
        .char_class_run, .delimited_span => .identifier,
        .number_run => .number,
        .literal_set => .symbol,
    };
}

/// Tokenizes source using a grammar-declared KindVocabulary. Structural kinds
/// (newline/indent/comment) and whitespace handling mirror the default path.
pub fn tokenizeWithVocab(
    source: []const u8,
    vocab: KindVocabulary,
    keyword_table: ?[]const []const u8,
    comments: CommentConfig,
    allocator: std.mem.Allocator,
) ![]Token {
    if (source.len == 0) return &[_]Token{};

    var sc = Scanner.init(source, comments, allocator);

    while (!sc.done()) {
        if (try sc.stepStructural()) continue;

        const i = sc.i;
        var matched = false;
        for (vocab.kinds, 0..) |def, id| {
            if (tryRecognizer(def.recognizer, source, i)) |end| {
                var kind = kindTokenKind(def.name, def.recognizer);
                // [keywords] overlay: identifier runs whose text is in the keyword
                // table emit as keyword-kind tokens.
                if (kind == .identifier) {
                    if (keyword_table) |kt| {
                        if (isKeyword(source[i..end], kt)) kind = .keyword;
                    }
                }
                try sc.emit(kind, i, end, id);
                matched = true;
                break;
            }
        }
        if (matched) continue;

        sc.i += 1; // unknown byte advances by one
    }

    return sc.finish();
}

pub fn ccAlpha() CharClass {
    var cc = CharClass{};
    cc.set('a');
    cc.set('b');
    cc.set('c');
    cc.set('d');
    cc.set('e');
    cc.set('f');
    cc.set('g');
    cc.set('h');
    cc.set('i');
    cc.set('j');
    cc.set('k');
    cc.set('l');
    cc.set('m');
    cc.set('n');
    cc.set('o');
    cc.set('p');
    cc.set('q');
    cc.set('r');
    cc.set('s');
    cc.set('t');
    cc.set('u');
    cc.set('v');
    cc.set('w');
    cc.set('x');
    cc.set('y');
    cc.set('z');
    cc.set('A');
    cc.set('B');
    cc.set('C');
    cc.set('D');
    cc.set('E');
    cc.set('F');
    cc.set('G');
    cc.set('H');
    cc.set('I');
    cc.set('J');
    cc.set('K');
    cc.set('L');
    cc.set('M');
    cc.set('N');
    cc.set('O');
    cc.set('P');
    cc.set('Q');
    cc.set('R');
    cc.set('S');
    cc.set('T');
    cc.set('U');
    cc.set('V');
    cc.set('W');
    cc.set('X');
    cc.set('Y');
    cc.set('Z');
    cc.set('_');
    return cc;
}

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
