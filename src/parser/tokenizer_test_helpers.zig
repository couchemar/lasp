const loader = @import("../grammar/loader.zig");
const std = @import("std");
const t = @import("tokenizer.zig");
const ta = @import("../grammar/toml_access.zig");
const token_vocab = @import("../grammar/token_vocab.zig");
const Token = t.Token;
const TokenKind = t.TokenKind;
const CommentConfig = t.CommentConfig;

fn presetTokens(a: std.mem.Allocator, source: []const u8, keyword_table: ?[]const []const u8, comments: CommentConfig) ![]Token {
    var diag: ta.Diagnostic = .{};
    const preset = try token_vocab.loadPreset(a, "c_family", &diag);
    return token_vocab.tokenize(source, &preset, keyword_table, comments, a, null);
}

pub fn expectTokens(source: []const u8, keyword_table: ?[]const []const u8, expected: []const struct { kind: TokenKind, text: []const u8 }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const tokens = try presetTokens(arena.allocator(), source, keyword_table, CommentConfig.default);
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
    const g = try loader.parseGrammar(explore_source, a);
    return g.tokens;
}

pub fn checkGroundTruth(source: []const u8, tokens: []const Token) !void {
    for (tokens, 0..) |tok, k| {
        const want = t.expectedPos(source, tok.start);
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
    const g = try loader.parseGrammar(ground_truth_source, a);
    return g.tokens;
}
