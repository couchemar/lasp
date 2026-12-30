const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
const preset_comments_helper = @import("../grammar/preset_comments_test_helpers.zig");
const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");
const std = @import("std");
const t = @import("tokenizer.zig");
const ta = @import("../grammar/toml_access.zig");
const token_vocab = @import("../grammar/token_vocab.zig");
const Token = t.Token;
const TokenKind = t.TokenKind;
const CommentConfig = t.CommentConfig;

fn presetTokens(a: std.mem.Allocator, source: []const u8, keyword_table: ?[]const []const u8, comments: CommentConfig) ![]Token {
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(a, &diag));
    return token_vocab.tokenize(source, &preset, keyword_table, comments, a, null);
}

pub fn expectTokens(source: []const u8, keyword_table: ?[]const []const u8, expected: []const struct { kind: TokenKind, text: []const u8 }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const tokens = try presetTokens(arena.allocator(), source, keyword_table, preset_comments_helper.presetComments());
    try std.testing.expectEqual(expected.len, tokens.len);
    for (expected, 0..) |exp, idx| {
        try std.testing.expectEqual(exp.kind, tokens[idx].kind);
        try std.testing.expectEqualStrings(exp.text, source[tokens[idx].start..tokens[idx].end]);
    }
}

pub fn expectTokensWithConfig(source: []const u8, keyword_table: ?[]const []const u8, comments: CommentConfig, expected: []const struct { kind: TokenKind, text: []const u8 }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const tokens = try presetTokens(arena.allocator(), source, keyword_table, comments);
    try std.testing.expectEqual(expected.len, tokens.len);
    for (expected, 0..) |exp, idx| {
        try std.testing.expectEqual(exp.kind, tokens[idx].kind);
        try std.testing.expectEqualStrings(exp.text, source[tokens[idx].start..tokens[idx].end]);
    }
}

/// Test-only copy of `tryMatchComment` as it was before named comment kinds:
/// the end offset of the comment at `start`, longest prefix among
/// `line_prefixes` (ties by array order) and the block opener; ignores `kinds`.
/// The "old versus new" reference for configs without kinds.
pub fn referenceTryMatchComment(source: []const u8, start: usize, config: CommentConfig) ?usize {
    if (start >= source.len) return null;
    var best_match: ?usize = null;
    var best_len: usize = 0;
    var best_priority: u32 = 0;
    for (config.line_prefixes, 0..) |prefix, idx| {
        if (std.mem.startsWith(u8, source[start..], prefix)) {
            var pos = start + prefix.len;
            while (pos < source.len and source[pos] != '\n') : (pos += 1) {}
            const priority = @as(u32, @intCast(idx));
            if (prefix.len > best_len or (prefix.len == best_len and priority < best_priority)) {
                best_len = prefix.len;
                best_priority = priority;
                best_match = pos;
            }
        }
    }
    if (config.block_open) |open| {
        if (std.mem.startsWith(u8, source[start..], open)) {
            const priority = @as(u32, @intCast(config.line_prefixes.len)) + 1;
            var end: usize = source.len;
            if (config.block_close) |close| {
                var pos = start + open.len;
                while (pos + close.len <= source.len) : (pos += 1) {
                    if (std.mem.startsWith(u8, source[pos..], close)) {
                        end = pos + close.len;
                        break;
                    }
                }
            }
            if (open.len > best_len or (open.len == best_len and priority < best_priority)) {
                best_match = end;
            }
        }
    }
    return best_match;
}
pub fn findTokenByText(source: []const u8, tokens: []const Token, text: []const u8) ?Token {
    for (tokens) |tok| {
        if (std.mem.eql(u8, source[tok.start..@min(tok.end, source.len)], text)) return tok;
    }
    return null;
}

const explore_source =
    \\[[patterns]]
    \\type = "t"
    \\sequence = ["word", "q"]
    \\
    \\[tokens]
    \\word = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z_" }] }
    \\q = { match = [{ text = "'" }, { until = "'" }] }
;

pub fn exploreVocab(a: std.mem.Allocator) !token_vocab.Vocabulary {
    const g = try parseGrammar(explore_source, a);
    return g.tokens;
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

pub fn checkGroundTruth(source: []const u8, tokens: []const Token) !void {
    for (tokens, 0..) |tok, k| {
        const want = expectedPos(source, tok.start);
        try std.testing.expectEqual(want.line, tok.line);
        try std.testing.expectEqual(want.col, tok.col);
        try std.testing.expect(tok.end >= tok.start);
        try std.testing.expect(source.len >= tok.end);
        if (k > 0) {
            try std.testing.expect(tok.start >= tokens[k - 1].end);
            try std.testing.expect(tok.line >= tokens[k - 1].line);
        }
    }
}

const ground_truth_source =
    \\[[patterns]]
    \\type = "t"
    \\sequence = ["word", "q", "dq"]
    \\
    \\[tokens]
    \\word = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z_" }] }
    \\q = { match = [{ text = "'" }, { until = { close = "'", escape = "\\" } }] }
    \\dq = { match = [{ text = "\"" }, { until = { close = "\"", escape = "\\" } }] }
;

pub fn groundTruthVocab(a: std.mem.Allocator) !token_vocab.Vocabulary {
    const g = try parseGrammar(ground_truth_source, a);
    return g.tokens;
}
