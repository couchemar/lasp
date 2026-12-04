const std = @import("std");
const t = @import("tokenizer.zig");
const Token = t.Token;
const TokenKind = t.TokenKind;
const CharClass = t.CharClass;
const CommentConfig = t.CommentConfig;
const KindDefinition = t.KindDefinition;
const KindVocabulary = t.KindVocabulary;

pub fn expectTokens(source: []const u8, keyword_table: ?[]const []const u8, expected: []const struct { kind: TokenKind, text: []const u8 }) !void {
    const tokens = try t.tokenize(source, keyword_table, CommentConfig.default, std.testing.allocator);
    defer std.testing.allocator.free(tokens);
    try std.testing.expectEqual(expected.len, tokens.len);
    for (expected, 0..) |exp, idx| {
        try std.testing.expectEqual(exp.kind, tokens[idx].kind);
        try std.testing.expectEqualStrings(exp.text, source[tokens[idx].start..tokens[idx].end]);
    }
}

pub fn expectTokensWithConfig(source: []const u8, keyword_table: ?[]const []const u8, comments: CommentConfig, expected: []const struct { kind: TokenKind, text: []const u8 }) !void {
    const tokens = try t.tokenize(source, keyword_table, comments, std.testing.allocator);
    defer std.testing.allocator.free(tokens);
    try std.testing.expectEqual(expected.len, tokens.len);
    for (expected, 0..) |exp, idx| {
        try std.testing.expectEqual(exp.kind, tokens[idx].kind);
        try std.testing.expectEqualStrings(exp.text, source[tokens[idx].start..tokens[idx].end]);
    }
}

pub fn ccAlphaNum() CharClass {
    var cc = t.ccAlpha();
    var d: u8 = '0';
    while (d <= '9') : (d += 1) cc.set(d);
    return cc;
}

pub fn ccDigits() CharClass {
    var cc = CharClass{};
    var d: u8 = '0';
    while (d <= '9') : (d += 1) cc.set(d);
    return cc;
}

pub fn findTokenByText(source: []const u8, tokens: []const Token, text: []const u8) ?Token {
    for (tokens) |tok| {
        if (std.mem.eql(u8, source[tok.start..@min(tok.end, source.len)], text)) return tok;
    }
    return null;
}

pub fn exploreVocab() KindVocabulary {
    const S = struct {
        const kinds = [_]KindDefinition{
            .{ .name = "word", .recognizer = .{ .char_class_run = .{ .start = t.ccAlpha(), .cont = t.ccAlpha() } } },
            .{ .name = "q", .recognizer = .{ .delimited_span = .{ .open = "'", .close = "'", .escape = null } } },
        };
    };
    return KindVocabulary{ .kinds = &S.kinds };
}

pub fn checkGroundTruth(source: []const u8, tokens: []const Token) !void {
    for (tokens, 0..) |tok, k| {
        const want = t.expectedPos(source, tok.start);
        try std.testing.expectEqual(want.line, tok.line);
        try std.testing.expectEqual(want.col, tok.col);
        try std.testing.expect(tok.start <= tok.end);
        try std.testing.expect(tok.end <= source.len);
        if (k > 0) {
            try std.testing.expect(tok.start >= tokens[k - 1].end);
            try std.testing.expect(tok.line >= tokens[k - 1].line);
        }
    }
}

pub fn groundTruthVocab() KindVocabulary {
    const S = struct {
        const kinds = [_]KindDefinition{
            .{ .name = "word", .recognizer = .{ .char_class_run = .{ .start = t.ccAlpha(), .cont = t.ccAlpha() } } },
            .{ .name = "q", .recognizer = .{ .delimited_span = .{ .open = "'", .close = "'", .escape = '\\' } } },
            .{ .name = "dq", .recognizer = .{ .delimited_span = .{ .open = "\"", .close = "\"", .escape = '\\' } } },
        };
    };
    return KindVocabulary{ .kinds = &S.kinds };
}
