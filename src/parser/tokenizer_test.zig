const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
const std = @import("std");
const testing = std.testing;
const minish = @import("minish");
const ta = @import("../grammar/toml_access.zig");
const tv = @import("../grammar/token_vocab.zig");
const types = @import("../grammar/types.zig");
const tz = @import("tokenizer.zig");
const CommentConfig = tz.CommentConfig;
const presetComments = @import("../grammar/preset_comments_test_helpers.zig").presetComments;
const CommentKind = types.CommentKind;
const TokenKind = tz.TokenKind;
const Token = tz.Token;
const isWhitespace = tz.isWhitespace;
const Scanner = tz.Scanner;
const PositionTracker = tz.PositionTracker;
const grammar_model = @import("../grammar/grammar_model.zig");
const H = @import("tokenizer_test_helpers.zig");
const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");
const expectTokens = H.expectTokens;
const expectTokensWithConfig = H.expectTokensWithConfig;
const findTokenByText = H.findTokenByText;
const exploreVocab = H.exploreVocab;
const checkGroundTruth = H.checkGroundTruth;
const expectedPos = H.expectedPos;
const groundTruthVocab = H.groundTruthVocab;

/// The Preset path tokenize: same tokens as the deleted built-in profile
/// (the 6.2 Equivalence_Gate proved it over the corpus).
fn tokenize(source: []const u8, keyword_table: ?[]const []const u8, comments: CommentConfig, allocator: std.mem.Allocator) ![]Token {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(aa, &diag));
    const toks = try tv.tokenize(source, &preset, keyword_table, comments, aa, null);
    return allocator.dupe(Token, toks);
}

/// Tokenize with a grammar declaring the given [tokens] kinds (one pattern).
fn vocabTokens(a: std.mem.Allocator, tokens_toml: []const u8, source: []const u8, kt: ?[]const []const u8, comments: CommentConfig) ![]Token {
    const src = try std.fmt.allocPrint(a, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n[tokens]\n{s}\n", .{tokens_toml});
    const g = try parseGrammar(src, a);
    return tv.tokenize(source, &g.tokens, kt, comments, a, null);
}

test "tokenize identifier" {
    try expectTokens("hello world", null, &.{
        .{ .kind = .identifier, .text = "hello" },
        .{ .kind = .identifier, .text = "world" },
    });
}

test "tokenize keyword with table" {
    const kw = &[_][]const u8{ "fn", "pub" };
    try expectTokens("fn hello pub", kw, &.{
        .{ .kind = .keyword, .text = "fn" },
        .{ .kind = .identifier, .text = "hello" },
        .{ .kind = .keyword, .text = "pub" },
    });
}

test "tokenize no keywords without table" {
    try expectTokens("fn pub", null, &.{
        .{ .kind = .identifier, .text = "fn" },
        .{ .kind = .identifier, .text = "pub" },
    });
}

test "tokenize number integer" {
    try expectTokens("42", null, &.{
        .{ .kind = .number, .text = "42" },
    });
}

test "tokenize number decimal" {
    try expectTokens("3.14", null, &.{
        .{ .kind = .number, .text = "3.14" },
    });
}

test "tokenize string double quotes" {
    try expectTokens("\"hello\"", null, &.{
        .{ .kind = .string, .text = "\"hello\"" },
    });
}

test "tokenize string single quotes" {
    try expectTokens("'world'", null, &.{
        .{ .kind = .string, .text = "'world'" },
    });
}

test "tokenize string with escape" {
    try expectTokens("\"he\\\"llo\"", null, &.{
        .{ .kind = .string, .text = "\"he\\\"llo\"" },
    });
}

test "tokenize operators" {
    try expectTokens("+ - * /", null, &.{
        .{ .kind = .operator, .text = "+" },
        .{ .kind = .operator, .text = "-" },
        .{ .kind = .operator, .text = "*" },
        .{ .kind = .operator, .text = "/" },
    });
}

test "tokenize delimiters" {
    try expectTokens("(){}", null, &.{
        .{ .kind = .delimiter, .text = "(" },
        .{ .kind = .delimiter, .text = ")" },
        .{ .kind = .delimiter, .text = "{" },
        .{ .kind = .delimiter, .text = "}" },
    });
}

test "tokenize symbols" {
    try expectTokens(",;:.", null, &.{
        .{ .kind = .symbol, .text = "," },
        .{ .kind = .symbol, .text = ";" },
        .{ .kind = .symbol, .text = ":" },
        .{ .kind = .symbol, .text = "." },
    });
}

test "tokenize line comment //" {
    try expectTokens("// a comment\nx", null, &.{
        .{ .kind = .comment, .text = "// a comment" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize line comment #" {
    try expectTokens("# a comment\nx", null, &.{
        .{ .kind = .comment, .text = "# a comment" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize block comment" {
    try expectTokens("/* block */x", null, &.{
        .{ .kind = .comment, .text = "/* block */" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize newline and indent" {
    try expectTokens("a\n  b", null, &.{
        .{ .kind = .identifier, .text = "a" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .indent, .text = "  " },
        .{ .kind = .identifier, .text = "b" },
    });
}

test "tokenize indent at start of input" {
    try expectTokens("  x", null, &.{
        .{ .kind = .indent, .text = "  " },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize empty input" {
    const tokens = try tokenize("", null, presetComments(), testing.allocator);
    try testing.expectEqual(@as(usize, 0), tokens.len);
}

test "tokenize unclosed string" {
    try expectTokens("\"hello", null, &.{
        .{ .kind = .string, .text = "\"hello" },
    });
}

test "tokenize unclosed block comment" {
    try expectTokens("/* stuff", null, &.{
        .{ .kind = .comment, .text = "/* stuff" },
    });
}

test "tokenize skips non-indentation whitespace" {
    try expectTokens("a   b", null, &.{
        .{ .kind = .identifier, .text = "a" },
        .{ .kind = .identifier, .text = "b" },
    });
}

test "tokenize mixed expression" {
    try expectTokens("x = 42 + y", null, &.{
        .{ .kind = .identifier, .text = "x" },
        .{ .kind = .operator, .text = "=" },
        .{ .kind = .number, .text = "42" },
        .{ .kind = .operator, .text = "+" },
        .{ .kind = .identifier, .text = "y" },
    });
}

// --- Configurable Comment Unit Tests ---

test "tokenize Erlang % line comment" {
    const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("% comment\nx", null, config, &.{
        .{ .kind = .comment, .text = "% comment" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize Lua -- line comment" {
    const config = CommentConfig{ .line_prefixes = &.{"--"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("-- comment\nx", null, config, &.{
        .{ .kind = .comment, .text = "-- comment" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize Haskell {- -} block comment" {
    const config = CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "{-", .block_close = "-}" };
    try expectTokensWithConfig("{- block -}x", null, config, &.{
        .{ .kind = .comment, .text = "{- block -}" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize mixed line + block config" {
    const config = CommentConfig{ .line_prefixes = &.{ "%", "--" }, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
    try expectTokensWithConfig("% line\n/* block */x", null, config, &.{
        .{ .kind = .comment, .text = "% line" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .comment, .text = "/* block */" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize with CommentConfig.none produces zero comment tokens" {
    const source = "// not a comment\n# also not";
    const tokens = try tokenize(source, null, CommentConfig.none, testing.allocator);
    defer testing.allocator.free(tokens);
    for (tokens) |t| {
        try testing.expect(t.kind != .comment);
    }
}

test "tokenize comment with quote characters does not open string" {
    const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("% it's a comment with 'quotes'", null, config, &.{
        .{ .kind = .comment, .text = "% it's a comment with 'quotes'" },
    });
}

test "tokenize comment prefix inside string stays string content" {
    const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("\"foo % bar\"", null, config, &.{
        .{ .kind = .string, .text = "\"foo % bar\"" },
    });
}

test "tokenize unbalanced apostrophe in comment does not swallow subsequent code" {
    const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("% it's\nx = 1", null, config, &.{
        .{ .kind = .comment, .text = "% it's" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .identifier, .text = "x" },
        .{ .kind = .operator, .text = "=" },
        .{ .kind = .number, .text = "1" },
    });
}

test "tokenize real string literal unaffected by comment recognition" {
    const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("'atom'", null, config, &.{
        .{ .kind = .string, .text = "'atom'" },
    });
}

test "tokenize trailing line comment after code" {
    const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("foo() %% note", null, config, &.{
        .{ .kind = .identifier, .text = "foo" },
        .{ .kind = .delimiter, .text = "(" },
        .{ .kind = .delimiter, .text = ")" },
        .{ .kind = .comment, .text = "%% note" },
    });
}

test "tokenize block comment at EOF without close delimiter" {
    const config = CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
    try expectTokensWithConfig("/* stuff", null, config, &.{
        .{ .kind = .comment, .text = "/* stuff" },
    });
}

test "tokenize multi-line block comment increments line counter" {
    const config = CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
    const source = "/* line1\n  line2\n  */x";
    const tokens = try tokenize(source, null, config, testing.allocator);
    defer testing.allocator.free(tokens);
    try testing.expectEqual(@as(usize, 2), tokens.len);
    try testing.expectEqual(TokenKind.comment, tokens[0].kind);
    try testing.expectEqual(@as(usize, 0), tokens[0].start);
    try testing.expectEqual(@as(usize, 21), tokens[0].end); // "/* line1\n  line2\n  */"
    try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
    try testing.expectEqual(@as(usize, 21), tokens[1].start); // "x" starts after comment
}

test "tokenize multi-line block comment col is relative to starting line" {
    const config = CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
    // Comment starts at column 2 on line 1 and ends on line 3.
    // The col/line must reflect where the token STARTED, not where it ended.
    const source = "x /* a\nb\nc */ y";
    const tokens = try tokenize(source, null, config, testing.allocator);
    defer testing.allocator.free(tokens);
    // tokens: identifier("x"), comment, identifier("y")
    try testing.expectEqual(@as(usize, 3), tokens.len);
    try testing.expectEqual(TokenKind.comment, tokens[1].kind);
    try testing.expectEqual(@as(usize, 2), tokens[1].start);
    try testing.expectEqual(@as(usize, 1), tokens[1].line); // starting line, not ending line
    try testing.expectEqual(@as(usize, 2), tokens[1].col); // column on the starting line
    // "y" sits on line 3 after "c */ "
    try testing.expectEqual(TokenKind.identifier, tokens[2].kind);
    try testing.expectEqual(@as(usize, 3), tokens[2].line);
}

test "tokenize partial prefix match does not trigger comment" {
    const config = CommentConfig{ .line_prefixes = &.{"--"}, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("- x", null, config, &.{
        .{ .kind = .operator, .text = "-" },
        .{ .kind = .identifier, .text = "x" },
    });
}

test "tokenize longest match when overlapping prefixes" {
    const config = CommentConfig{ .line_prefixes = &.{ "-", "--", "---" }, .kinds = &.{}, .block_open = null, .block_close = null };
    try expectTokensWithConfig("--- comment\nx", null, config, &.{
        .{ .kind = .comment, .text = "--- comment" },
        .{ .kind = .newline, .text = "\n" },
        .{ .kind = .identifier, .text = "x" },
    });
}

// --- Column Tracking Unit Tests ---

test "column tracking: first line tokens have col equal to start offset" {
    const source = "hello world";
    const tokens = try tokenize(source, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    try testing.expectEqual(@as(usize, 2), tokens.len);
    // "hello" starts at byte 0
    try testing.expectEqual(@as(usize, 0), tokens[0].col);
    // "world" starts at byte 6
    try testing.expectEqual(@as(usize, 6), tokens[1].col);
}

test "column tracking: tokens after newline have col relative to newline" {
    const source = "a\n  bc";
    const tokens = try tokenize(source, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    // tokens: identifier("a"), newline, indent("  "), identifier("bc")
    try testing.expectEqual(@as(usize, 4), tokens.len);
    try testing.expectEqual(@as(usize, 0), tokens[0].col); // "a" at byte 0, line_start=0
    try testing.expectEqual(@as(usize, 1), tokens[1].col); // newline at byte 1, line_start=0
    try testing.expectEqual(@as(usize, 0), tokens[2].col); // indent at byte 2, line_start=2
    try testing.expectEqual(@as(usize, 2), tokens[3].col); // "bc" at byte 4, line_start=2
}

test "column tracking: tab counts as 1 column (byte-level)" {
    const source = "\tx";
    const tokens = try tokenize(source, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    // tokens: indent("\t"), identifier("x")
    try testing.expectEqual(@as(usize, 2), tokens.len);
    try testing.expectEqual(@as(usize, 0), tokens[0].col); // indent at byte 0
    try testing.expectEqual(@as(usize, 1), tokens[1].col); // "x" at byte 1
}

test "column tracking: multiple lines with varying indentation" {
    const source = "fn add\n    x\n  y";
    const tokens = try tokenize(source, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    // Line 1: "fn"(col=0) "add"(col=3)
    // newline(col=6)
    // Line 2: indent "    "(col=0) "x"(col=4)
    // newline(col=5)
    // Line 3: indent "  "(col=0) "y"(col=2)
    try testing.expectEqual(@as(usize, 0), tokens[0].col); // "fn"
    try testing.expectEqual(@as(usize, 3), tokens[1].col); // "add"
    // tokens[2] = newline
    try testing.expectEqual(@as(usize, 0), tokens[3].col); // indent "    "
    try testing.expectEqual(@as(usize, 4), tokens[4].col); // "x"
    // tokens[5] = newline
    try testing.expectEqual(@as(usize, 0), tokens[6].col); // indent "  "
    try testing.expectEqual(@as(usize, 2), tokens[7].col); // "y"
}

// --- Property Tests ---

const gen = minish.gen;

// Feature: phase3-multi-language-patterns, Property 1: Column tracking correctness
test "property: column tracking correctness" {
    // For any source byte string, every token has col == token.start - (position after most recent newline before token.start)
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 256, .charset = .ascii });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(source: []const u8) !void {
            const tokens = try tokenize(source, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            for (tokens) |tok| {
                // Find the position after the most recent newline before token.start
                var line_start: usize = 0;
                for (source[0..tok.start]) |ch| {
                    if (ch == '\n') {
                        line_start = 0; // will be set properly below
                    }
                }
                // Recompute: scan for last newline before t.start
                line_start = 0;
                var j: usize = 0;
                while (j < tok.start) : (j += 1) {
                    if (source[j] == '\n') {
                        line_start = j + 1;
                    }
                }
                const expected_col = tok.start - line_start;
                try testing.expectEqual(expected_col, tok.col);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 5: Token bounds invariant
test "property: token bounds invariant" { // For any source bytes, every token satisfies start <= end <= source.len
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 256, .charset = .ascii });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(source: []const u8) !void {
            const tokens = try tokenize(source, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            for (tokens) |t| {
                try testing.expect(t.start <= t.end);
                try testing.expect(t.end <= source.len);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 6: Identifier classification
test "property: identifier classification" {
    // For any string matching [a-zA-Z_][a-zA-Z0-9_]* surrounded by whitespace,
    // tokenizer produces .identifier (no keyword table)
    const ident_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .alpha });

    try minish.check(testing.allocator, ident_gen, struct {
        fn prop(ident: []const u8) !void {
            // Use "x <ident> x" to avoid leading whitespace triggering indent
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "x {s} x", .{ident}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Expect: identifier("x"), identifier(ident), identifier("x")
            try testing.expectEqual(@as(usize, 3), tokens.len);
            try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
            try testing.expectEqualStrings(ident, input[tokens[1].start..tokens[1].end]);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 7: Keyword classification correctness
test "property: keyword classification correctness" {
    const ident_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alpha });

    // Part A: with keyword table, matching identifier → .keyword
    try minish.check(testing.allocator, ident_gen, struct {
        fn prop(word: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "x {s} x", .{word}) catch return;

            const kw_table = &[_][]const u8{word};
            const tokens = try tokenize(input, kw_table, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Expect: identifier("x"), keyword(word), identifier("x")
            try testing.expectEqual(@as(usize, 3), tokens.len);
            try testing.expectEqual(TokenKind.keyword, tokens[1].kind);
        }
    }.prop, .{ .num_runs = 100 });

    // Part B: without keyword table, no .keyword tokens ever
    try minish.check(testing.allocator, ident_gen, struct {
        fn prop(word: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "x {s} x", .{word}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            for (tokens) |t| {
                try testing.expect(t.kind != .keyword);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 8: Comment recognition
test "property: comment recognition" {
    // Content for comments: alphanumeric to avoid accidental comment terminators
    const content_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .alphanumeric });

    // Line comment with //
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "//{s}\n", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // First token should be .comment spanning from // to before \n
            try testing.expect(tokens.len >= 1);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(2 + content.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });

    // Line comment with #
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "#{s}\n", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expect(tokens.len >= 1);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(1 + content.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });

    // Block comment with /* ... */
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "/*{s}*/", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expectEqual(@as(usize, 1), tokens.len);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(input.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 9: String literal recognition
test "property: string literal recognition" {
    // Use alphanumeric content to avoid unescaped quotes or backslashes
    const content_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .alphanumeric });

    // Double-quoted strings
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "\"{s}\"", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expectEqual(@as(usize, 1), tokens.len);
            try testing.expectEqual(TokenKind.string, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(input.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });

    // Single-quoted strings
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "'{s}'", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expectEqual(@as(usize, 1), tokens.len);
            try testing.expectEqual(TokenKind.string, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(input.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });

    // Escaped quotes don't terminate early
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            // Build: "content\"content"
            const input = std.fmt.bufPrint(&buf, "\"{s}\\\"{s}\"", .{ content, content }) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expectEqual(@as(usize, 1), tokens.len);
            try testing.expectEqual(TokenKind.string, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(input.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 10: Number literal recognition
test "property: number literal recognition" {
    // Integer digits
    const digits_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .numeric });

    // Integer numbers
    try minish.check(testing.allocator, digits_gen, struct {
        fn prop(digits: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "x {s} x", .{digits}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Expect: identifier("x"), number(digits), identifier("x")
            try testing.expectEqual(@as(usize, 3), tokens.len);
            try testing.expectEqual(TokenKind.number, tokens[1].kind);
            try testing.expectEqualStrings(digits, input[tokens[1].start..tokens[1].end]);
        }
    }.prop, .{ .num_runs = 100 });

    // Decimal numbers: integer_part.fractional_part
    const pair_gen = gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .numeric }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .numeric }),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(parts: struct { []const u8, []const u8 }) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "x {s}.{s} x", .{ parts[0], parts[1] }) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Expect: identifier("x"), number(N.N), identifier("x")
            try testing.expectEqual(@as(usize, 3), tokens.len);
            try testing.expectEqual(TokenKind.number, tokens[1].kind);

            // Token text should be "integer.fractional"
            var expected_buf: [64]u8 = undefined;
            const expected = std.fmt.bufPrint(&expected_buf, "{s}.{s}", .{ parts[0], parts[1] }) catch return;
            try testing.expectEqualStrings(expected, input[tokens[1].start..tokens[1].end]);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 11: Indent recognition
test "property: indent recognition" {
    // Generate whitespace strings of spaces and tabs
    const ws_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .custom, .custom_chars = " \t" });

    try minish.check(testing.allocator, ws_gen, struct {
        fn prop(ws: []const u8) !void {
            var buf: [256]u8 = undefined;
            // "\n<whitespace>x" — indent after newline
            const input = std.fmt.bufPrint(&buf, "\n{s}x", .{ws}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Expect: newline, indent, identifier
            try testing.expect(tokens.len >= 2);
            try testing.expectEqual(TokenKind.newline, tokens[0].kind);
            try testing.expectEqual(TokenKind.indent, tokens[1].kind);

            // Indent token should cover exactly the whitespace
            const indent_text = input[tokens[1].start..tokens[1].end];
            try testing.expectEqualStrings(ws, indent_text);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 12: Non-indentation whitespace skipping
test "property: non-indentation whitespace skipping" {
    // Generate whitespace of varying length between two identifiers
    const ws_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .custom, .custom_chars = " \t" });

    try minish.check(testing.allocator, ws_gen, struct {
        fn prop(ws: []const u8) !void {
            var buf: [256]u8 = undefined;
            // "a<whitespace>b" — whitespace between tokens, not at line start
            const input = std.fmt.bufPrint(&buf, "a{s}b", .{ws}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Should produce exactly two identifier tokens, no whitespace tokens
            try testing.expectEqual(@as(usize, 2), tokens.len);
            try testing.expectEqual(TokenKind.identifier, tokens[0].kind);
            try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 13: Unclosed construct resilience
test "property: unclosed construct resilience" {
    const content_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .alphanumeric });

    // Unclosed double-quoted string
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "\"{s}", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            // Should produce a string token extending to end of input
            try testing.expect(tokens.len >= 1);
            const last = tokens[tokens.len - 1];
            try testing.expectEqual(TokenKind.string, last.kind);
            try testing.expectEqual(input.len, last.end);
        }
    }.prop, .{ .num_runs = 100 });

    // Unclosed single-quoted string
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "'{s}", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expect(tokens.len >= 1);
            const last = tokens[tokens.len - 1];
            try testing.expectEqual(TokenKind.string, last.kind);
            try testing.expectEqual(input.len, last.end);
        }
    }.prop, .{ .num_runs = 100 });

    // Unclosed block comment
    try minish.check(testing.allocator, content_gen, struct {
        fn prop(content: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "/*{s}", .{content}) catch return;

            const tokens = try tokenize(input, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            try testing.expect(tokens.len >= 1);
            const last = tokens[tokens.len - 1];
            try testing.expectEqual(TokenKind.comment, last.kind);
            try testing.expectEqual(input.len, last.end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 2: Line Comment Single Token Emission
// **Validates: Requirements 3.1, 3.5**
test "property: line comment single token emission" {
    // Alphanumeric body keeps the comment on one line and avoids accidental
    // secondary prefixes, so the "exactly one .comment token" assertion is deterministic.
    const body_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .alphanumeric });

    try minish.check(testing.allocator, body_gen, struct {
        fn prop(body: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "%{s}\n", .{body}) catch return;

            const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
            const tokens = try tokenize(input, null, config, testing.allocator);
            defer testing.allocator.free(tokens);

            // First token is the single comment, spanning prefix to EOL (exclusive of \n).
            try testing.expect(tokens.len >= 1);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(1 + body.len, tokens[0].end); // "%" (len 1) + body
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 3: Default Config Behavioral Equivalence
// **Validates: Requirements 2.1, 2.2**
test "property: default config behavioral equivalence" {
    // Invariant check against the DOCUMENTED default behavior (// and # line comments to EOL,
    // /* */ block comments). There is no removed hardcoded path to diff against — the
    // assertions describe default comment semantics structurally. If a generated source makes
    // the tokenizer disagree with this invariant, that is a possible production bug — report,
    // do NOT patch.
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 256, .charset = .ascii });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(source: []const u8) !void {
            const tokens = try tokenize(source, null, presetComments(), testing.allocator);
            defer testing.allocator.free(tokens);

            for (tokens) |t| {
                if (t.kind != .comment) continue;
                const text = source[t.start..t.end];
                const is_line = std.mem.startsWith(u8, text, "//") or std.mem.startsWith(u8, text, "#");
                const is_block = std.mem.startsWith(u8, text, "/*");
                // Every comment token must begin with a default prefix.
                try testing.expect(is_line or is_block);

                if (is_line) {
                    // Line comment is EOL-exclusive: it must not contain a newline.
                    try testing.expect(std.mem.indexOfScalar(u8, text, '\n') == null);
                } else {
                    // Block comment either ends just past a */ close or extends to EOF (unclosed).
                    const closed = std.mem.endsWith(u8, text, "*/") and text.len >= 4;
                    const unclosed = t.end == source.len;
                    try testing.expect(closed or unclosed);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 4: Block Comment Line Tracking
// **Validates: Requirements 4.5**
test "property: block comment line tracking" {
    // N internal newlines inside a block comment; the token after the comment must sit N lines
    // below the comment's starting line.
    const n_gen = gen.intRange(u8, 0, 8);

    try minish.check(testing.allocator, n_gen, struct {
        fn prop(n: u8) !void {
            var aw: std.Io.Writer.Allocating = .init(testing.allocator);
            defer aw.deinit();
            const w = &aw.writer;
            try w.writeAll("/*");
            var i: usize = 0;
            while (i < n) : (i += 1) {
                try w.writeByte('\n');
            }
            try w.writeAll("*/x");
            const input = aw.written();

            const config = CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
            const tokens = try tokenize(input, null, config, testing.allocator);
            defer testing.allocator.free(tokens);

            // Locate the comment token and the following identifier ("x").
            try testing.expectEqual(@as(usize, 2), tokens.len);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
            try testing.expectEqual(tokens[0].line + n, tokens[1].line);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 5: Longest Match Priority
// **Validates: Requirements 7.2, 7.3**
test "property: longest match priority" {
    // Config lists both a short prefix and a longer superset; a source starting with the longer
    // prefix must select the longer one and emit a single comment token.
    const body_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .alphanumeric });

    try minish.check(testing.allocator, body_gen, struct {
        fn prop(body: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "--{s}\n", .{body}) catch return;

            const config = CommentConfig{ .line_prefixes = &.{ "-", "--" }, .kinds = &.{}, .block_open = null, .block_close = null };
            const tokens = try tokenize(input, null, config, testing.allocator);
            defer testing.allocator.free(tokens);

            // Single leading comment token spanning the "--" prefix plus body (EOL-exclusive).
            try testing.expect(tokens.len >= 1);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(2 + body.len, tokens[0].end); // "--" (len 2) + body
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 6: Empty Config Produces No Comment Tokens
// **Validates: Requirements 3.4, 4.3**
test "property: empty config produces no comment tokens" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 256, .charset = .ascii });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(source: []const u8) !void {
            const tokens = try tokenize(source, null, CommentConfig.none, testing.allocator);
            defer testing.allocator.free(tokens);

            for (tokens) |t| {
                try testing.expect(t.kind != .comment);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 8: Token Count Reduction for Configured Languages
// **Validates: Requirements 3.1**
test "property: token count reduction" {
    // A comment line with >=2 content tokens collapses to a single comment token when the
    // prefix is configured, so the configured run yields strictly fewer tokens than CommentConfig.none.
    const body_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alpha });

    try minish.check(testing.allocator, body_gen, struct {
        fn prop(body: []const u8) !void {
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "% {s} {s} {s}\n", .{ body, body, body }) catch return;

            const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
            const configured = try tokenize(input, null, config, testing.allocator);
            defer testing.allocator.free(configured);

            const none = try tokenize(input, null, CommentConfig.none, testing.allocator);
            defer testing.allocator.free(none);

            try testing.expect(configured.len < none.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 9: Quote-in-Comment Does Not Open a String
// **Validates: Requirements 8.1, 8.2, 7.2**
test "property: quote in comment does not open string" {
    // Body is alphanumeric-ish plus quote characters (', ", backtick) but no newline, so the
    // comment stays one line. Quotes inside a comment must not open a string token.
    const body_gen = gen.string(.{ .min_len = 0, .max_len = 48, .charset = .custom, .custom_chars = "abc '\"`" });

    try minish.check(testing.allocator, body_gen, struct {
        fn prop(body: []const u8) !void {
            var buf: [256]u8 = undefined;
            // Single leading space exercises the optional-leading-whitespace case.
            const input = std.fmt.bufPrint(&buf, "% {s}\n", .{body}) catch return;

            const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
            const tokens = try tokenize(input, null, config, testing.allocator);
            defer testing.allocator.free(tokens);

            // Exactly one comment token for the line, and zero string tokens from the quotes.
            var comment_count: usize = 0;
            for (tokens) |t| {
                if (t.kind == .comment) comment_count += 1;
                try testing.expect(t.kind != .string);
            }
            try testing.expectEqual(@as(usize, 1), comment_count);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 10: Comment Does Not Swallow Subsequent Code
// **Validates: Requirements 8.3, 8.4**
// NOTE: asserted at the TOKEN level. tokenizer.zig cannot import engine.zig without creating an
// import cycle (engine imports tokenizer), so the parse-level assertion is intentionally omitted;
// token-level resumption still validates Requirements 8.3/8.4.
test "property: comment does not swallow subsequent code" {
    // An odd number of apostrophes in a comment line must not open a string that swallows the
    // following code line.
    const n_gen = gen.intRange(u8, 1, 9);

    try minish.check(testing.allocator, n_gen, struct {
        fn prop(n_raw: u8) !void {
            const odd: usize = @as(usize, n_raw) | 1; // force odd count of apostrophes
            var aw: std.Io.Writer.Allocating = .init(testing.allocator);
            defer aw.deinit();
            const w = &aw.writer;
            try w.writeAll("% ");
            var i: usize = 0;
            while (i < odd) : (i += 1) {
                try w.writeByte('\'');
            }
            try w.writeAll("\nx = 1");
            const input = aw.written();

            const config = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };
            const tokens = try tokenize(input, null, config, testing.allocator);
            defer testing.allocator.free(tokens);

            // Expect: comment, newline, identifier("x"), operator("="), number("1").
            try testing.expectEqual(@as(usize, 5), tokens.len);
            try testing.expectEqual(TokenKind.comment, tokens[0].kind);
            try testing.expectEqual(TokenKind.newline, tokens[1].kind);
            try testing.expectEqual(TokenKind.identifier, tokens[2].kind);
            try testing.expectEqualStrings("x", input[tokens[2].start..tokens[2].end]);
            try testing.expectEqual(TokenKind.operator, tokens[3].kind);
            try testing.expectEqualStrings("=", input[tokens[3].start..tokens[3].end]);
            try testing.expectEqual(TokenKind.number, tokens[4].kind);
            try testing.expectEqualStrings("1", input[tokens[4].start..tokens[4].end]);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Grammar vocabulary scan tests (configurable-token-kinds) ---

test "vocab tokenize: char run greedy + start/continue split" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tokens = try vocabTokens(a, "identifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }\nnumber = { match = [{ one_of = \"0-9\" }, { zero_or_more = \"0-9\" }] }", "foo123 abc 42", null, presetComments());

    try testing.expectEqual(@as(usize, 3), tokens.len);
    try testing.expectEqual(TokenKind.identifier, tokens[0].kind);
    try testing.expectEqual(@as(usize, 0), tokens[0].kind_id);
    try testing.expectEqualStrings("foo123", "foo123 abc 42"[tokens[0].start..tokens[0].end]);
    try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
    try testing.expectEqualStrings("abc", "foo123 abc 42"[tokens[1].start..tokens[1].end]);
    try testing.expectEqual(TokenKind.number, tokens[2].kind);
    try testing.expectEqual(@as(usize, 1), tokens[2].kind_id);
    try testing.expectEqualStrings("42", "foo123 abc 42"[tokens[2].start..tokens[2].end]);
}

test "vocab tokenize: longest kind wins over first-declared" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Both kinds match at the same position; the longest match wins.
    const tokens = try vocabTokens(a, "letters = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z_\" }] }\nalnum = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }", "a1", null, presetComments());

    try testing.expectEqual(@as(usize, 1), tokens.len);
    try testing.expectEqual(@as(usize, 1), tokens[0].kind_id);
    try testing.expectEqualStrings("a1", "a1"[tokens[0].start..tokens[0].end]);
    try testing.expectEqual(@as(usize, 2), tokens[0].end);
}

test "vocab tokenize: delimited span with escape and EOF fallback" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toml = "string = { match = [{ text = \"\\\"\" }, { until = { close = \"\\\"\", escape = \"\\\\\" } }] }";

    // Escaped quote does not close; token spans to the closing quote.
    const src1 = "\"a\\\"b\"";
    const t1 = try vocabTokens(a, toml, src1, null, presetComments());
    try testing.expectEqual(@as(usize, 1), t1.len);
    try testing.expectEqual(@as(usize, 0), t1[0].start);
    try testing.expectEqual(src1.len, t1[0].end);

    // Unclosed span extends to EOF.
    const src2 = "\"abc";
    const t2 = try vocabTokens(a, toml, src2, null, presetComments());
    try testing.expectEqual(@as(usize, 1), t2.len);
    try testing.expectEqual(src2.len, t2[0].end);
}

test "vocab tokenize: literal choice longest match wins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tokens = try vocabTokens(a, "arrow = { choice = [{ text = \"->\" }, { text = \"-\" }] }", "-> -", null, presetComments());

    try testing.expectEqual(@as(usize, 2), tokens.len);
    try testing.expectEqualStrings("->", "-> -"[tokens[0].start..tokens[0].end]);
    try testing.expectEqualStrings("-", "-> -"[tokens[1].start..tokens[1].end]);
}

test "vocab tokenize: structural kinds still emitted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tokens = try vocabTokens(a, "identifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }", "a\n  b", null, presetComments());

    try testing.expectEqual(@as(usize, 4), tokens.len);
    try testing.expectEqual(TokenKind.identifier, tokens[0].kind);
    try testing.expectEqual(TokenKind.newline, tokens[1].kind);
    try testing.expectEqual(TokenKind.indent, tokens[2].kind);
    try testing.expectEqualStrings("  ", "a\n  b"[tokens[2].start..tokens[2].end]);
    try testing.expectEqual(TokenKind.identifier, tokens[3].kind);
}

test "vocab tokenize: comments via Config and unknown byte advance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cfg = CommentConfig{ .line_prefixes = &.{"%"}, .kinds = &.{}, .block_open = null, .block_close = null };

    const tokens = try vocabTokens(a, "identifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }", "% hi\nx@y", null, cfg);
    // comment, newline, identifier("x"), identifier("y") - '@' skipped.
    try testing.expectEqual(@as(usize, 4), tokens.len);
    try testing.expectEqual(TokenKind.comment, tokens[0].kind);
    try testing.expectEqual(TokenKind.newline, tokens[1].kind);
    try testing.expectEqual(TokenKind.identifier, tokens[2].kind);
    try testing.expectEqualStrings("x", "% hi\nx@y"[tokens[2].start..tokens[2].end]);
    try testing.expectEqual(TokenKind.identifier, tokens[3].kind);
    try testing.expectEqualStrings("y", "% hi\nx@y"[tokens[3].start..tokens[3].end]);
}

test "vocab tokenize: keyword overlay promotes identifier-run kind" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const keywords = [_][]const u8{"fn"};

    const tokens = try vocabTokens(a, "identifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }", "fn foo", &keywords, presetComments());
    try testing.expectEqual(@as(usize, 2), tokens.len);
    try testing.expectEqual(TokenKind.keyword, tokens[0].kind);
    try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
}

test "vocab tokenize: empty source yields no tokens" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tokens = try vocabTokens(a, "", "", null, presetComments());
    try testing.expectEqual(@as(usize, 0), tokens.len);
}

test "vocab tokenize: hard cases (bases, sigils, operators)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/fixtures/grammars/hard_cases.toml", a, .limited(1 << 20));
    const g = try parseGrammar(src, a);
    const Case = struct { input: []const u8, name: []const u8, end: usize };
    const cases = [_]Case{
        .{ .input = "0x1F", .name = "hex_number", .end = 4 },
        .{ .input = "16#ff", .name = "based_number", .end = 5 },
        .{ .input = "$c", .name = "char_literal", .end = 2 },
        .{ .input = "$\\n", .name = "char_literal", .end = 3 },
        .{ .input = "@foo", .name = "attribute", .end = 4 },
        .{ .input = "->", .name = "operator", .end = 2 },
        .{ .input = "<<-", .name = "operator", .end = 3 },
        .{ .input = "1_000.5", .name = "number", .end = 7 },
    };
    for (cases) |c| {
        const tokens = try tv.tokenize(c.input, &g.tokens, null, presetComments(), a, null);
        try testing.expectEqual(@as(usize, 1), tokens.len);
        try testing.expectEqualStrings(c.name, grammar_model.tokenTypeName(g, tokens[0]));
        try testing.expectEqual(@as(usize, 0), tokens[0].start);
        try testing.expectEqual(c.end, tokens[0].end);
    }
}

test "vocab tokenize: number with optional fraction, exponent and sign" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toml = "number = { match = [{ one_of = \"0-9\" }, { zero_or_more = \"0-9\" }, { optional = [{ text = \".\" }, { one_or_more = \"0-9\" }] }, { optional = [{ one_of = \"eE\" }, { optional = { one_of = \"+-\" } }, { one_or_more = \"0-9\" }] }], class = \"number\" }";
    const full = try vocabTokens(a, toml, "1.5e-2", null, presetComments());
    try testing.expectEqual(@as(usize, 1), full.len);
    try testing.expectEqual(@as(usize, 6), full[0].end);
    const bare = try vocabTokens(a, toml, "1.", null, presetComments());
    try testing.expectEqual(@as(usize, 1), bare[0].end);
}

// Feature: configurable-token-kinds, Property 2: Char-class-run greedy maximal match
test "property: char run greedy maximal match" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .alphanumeric });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "x{s}", .{word}) catch return;
            const tokens = try vocabTokens(a, "identifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }", input, null, presetComments());
            try testing.expectEqual(@as(usize, 1), tokens.len);
            try testing.expectEqual(input.len, tokens[0].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 3: Recognizer priority determinism
test "property: recognizer priority determinism" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 24, .charset = .alphanumeric });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const toml = "letters = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z_\" }] }\nalnum = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }";
            var buf: [256]u8 = undefined;
            const input = std.fmt.bufPrint(&buf, "a{s}", .{word}) catch return;
            const t1 = try vocabTokens(a, toml, input, null, presetComments());
            const t2 = try vocabTokens(a, toml, input, null, presetComments());
            try testing.expectEqual(t1.len, t2.len);
            for (t1, t2) |x, y| {
                try testing.expectEqual(x.kind_id, y.kind_id);
                try testing.expectEqual(x.start, y.start);
                try testing.expectEqual(x.end, y.end);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 4: Delimited-span boundaries and escapes
test "property: delimited boundaries and escapes" {
    const body_gen = gen.string(.{ .min_len = 0, .max_len = 32, .charset = .custom, .custom_chars = "abc XYZ123 " });

    try minish.check(testing.allocator, body_gen, struct {
        fn prop(body: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const toml = "string = { match = [{ text = \"\\\"\" }, { until = { close = \"\\\"\", escape = \"\\\\\" } }] }\nidentifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }";
            var aw: std.Io.Writer.Allocating = .init(testing.allocator);
            defer aw.deinit();
            const w = &aw.writer;
            try w.writeByte('"');
            try w.writeAll(body);
            try w.writeByte('"');
            try w.writeByte('x');
            const input = aw.written();

            const tokens = try vocabTokens(a, toml, input, null, presetComments());
            try testing.expectEqual(@as(usize, 2), tokens.len);
            // First token spans open quote through close quote.
            try testing.expectEqual(@as(usize, 0), tokens[0].start);
            try testing.expectEqual(input.len - 1, tokens[0].end);
            try testing.expectEqual(TokenKind.identifier, tokens[1].kind);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 5: Literal-set exact membership
test "property: literal choice exact membership" {
    const idx_gen = gen.intRange(u8, 0, 2);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const lits = [_][]const u8{ "->", "=>", "::" };
            const input = lits[idx];
            const tokens = try vocabTokens(a, "op = { choice = [{ text = \"->\" }, { text = \"=>\" }, { text = \"::\" }] }", input, null, presetComments());
            try testing.expectEqual(@as(usize, 1), tokens.len);
            try testing.expectEqualStrings(input, input[tokens[0].start..tokens[0].end]);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 8: Single-pass linearity (coverage + no overlap)
test "property: vocab scan is single-pass and total" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 128, .charset = .custom, .custom_chars = "abc123 \n\t" });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(source: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const tokens = try vocabTokens(a, "identifier = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }\nnumber = { match = [{ one_of = \"0-9\" }, { zero_or_more = \"0-9\" }] }", source, null, presetComments());

            // Tokens are ordered and non-overlapping.
            var prev_end: usize = 0;
            for (tokens) |tok| {
                try testing.expect(tok.start >= prev_end);
                try testing.expect(tok.end > tok.start);
                prev_end = tok.end;
            }
            // Unknown bytes are skipped, so coverage may be partial - but never beyond source.
            try testing.expect(tokens.len == 0 or tokens[tokens.len - 1].end <= source.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Bug condition exploration tests (spec: tokenizer-line-tracking, task 1) ---
// These encode the EXPECTED post-fix behavior and FAIL on the unfixed tokenizers.

// Counterexample (unfixed): `x` reports line 2; true line 4.
test "line tracking: Repro 1 default string" {
    const src = "\"a\nb\nc\"\nx\n";
    const tokens = try tokenize(src, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    const x = findTokenByText(src, tokens, "x") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 4), x.line);
    try testing.expectEqual(@as(usize, 0), x.col);
}

// Counterexample (unfixed): `x` reports line 1, col 7; true line 2, col 4.
test "line tracking: Repro 1b col after multi-line string" {
    const src = "\"a\nb\"  x";
    const tokens = try tokenize(src, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    const x = findTokenByText(src, tokens, "x") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 2), x.line);
    try testing.expectEqual(@as(usize, 4), x.col);
}

// Counterexample (unfixed): `x` reports line 2; true line 4.
test "line tracking: Repro 2 vocab delimited" {
    const src = "'a\nb\nc'\nx\n";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vocab = try exploreVocab(a);
    const tokens = try tv.tokenize(src, &vocab, null, presetComments(), a, null);
    const x = findTokenByText(src, tokens, "x") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 4), x.line);
    try testing.expectEqual(@as(usize, 0), x.col);
}

// Unterminated span variant: the span token spans to EOF and starts at its true line/col.
// (Expected to pass on unfixed code: the span start is stamped before any newline inside it.)
test "line tracking: Repro 2 vocab unterminated delimited" {
    const src = "ab\n  'a\nb\nc";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vocab = try exploreVocab(a);
    const tokens = try tv.tokenize(src, &vocab, null, presetComments(), a, null);
    const sp = tokens[tokens.len - 1];
    try testing.expectEqual(src.len, sp.end);
    try testing.expectEqual(@as(usize, 5), sp.start);
    try testing.expectEqual(@as(usize, 2), sp.line);
    try testing.expectEqual(@as(usize, 2), sp.col);
}

// Counterexample (unfixed): `x` col 0, true col 7; newline token col 1, true col 8.
test "column tracking: block comment on first line" {
    const src = "/* a */x\n";
    const dtokens = try tokenize(src, null, presetComments(), testing.allocator);
    defer testing.allocator.free(dtokens);
    const dx = findTokenByText(src, dtokens, "x") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 1), dx.line);
    try testing.expectEqual(@as(usize, 7), dx.col);
    try testing.expectEqual(TokenKind.newline, dtokens[dtokens.len - 1].kind);
    try testing.expectEqual(@as(usize, 8), dtokens[dtokens.len - 1].col);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const vocab = try exploreVocab(arena.allocator());
    const vtokens = try tv.tokenize(src, &vocab, null, presetComments(), arena.allocator(), null);
    const vx = findTokenByText(src, vtokens, "x") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 1), vx.line);
    try testing.expectEqual(@as(usize, 7), vx.col);
    try testing.expectEqual(TokenKind.newline, vtokens[vtokens.len - 1].kind);
    try testing.expectEqual(@as(usize, 8), vtokens[vtokens.len - 1].col);
}

// Counterexample (unfixed): string token end is 6, source length 5.
// Tokenizer-level only: the unfixed engine aborts on the out-of-bounds slice.
test "end clamp: trailing backslash in string" {
    const src = "\"abc\\";
    try testing.expectEqual(@as(usize, 5), src.len);
    const tokens = try tokenize(src, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    try testing.expect(tokens.len >= 1);
    try testing.expectEqual(@as(usize, 5), tokens[0].end);
    for (tokens) |t| try testing.expect(t.end <= src.len);
}

test "PositionTracker: advance and stampAt on a multi-line string" {
    const source = "\"a\nb\"  x";
    var t: PositionTracker = .{};
    const p0 = t.stampAt(source, 0);
    try testing.expectEqual(@as(usize, 1), p0.line);
    try testing.expectEqual(@as(usize, 0), p0.col);
    t.advance(source, 5);
    try testing.expectEqual(@as(usize, 2), t.line);
    try testing.expectEqual(@as(usize, 3), t.line_start);
    const px = t.stampAt(source, 7);
    try testing.expectEqual(@as(usize, 2), px.line);
    try testing.expectEqual(@as(usize, 4), px.col);
}

test "Scanner: emit stamps position and moves the cursor" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var sc = Scanner.init("a\nb", presetComments(), arena.allocator());
    try sc.emit(.identifier, 0, 1, 0);
    _ = try sc.stepStructural();
    try sc.emit(.identifier, 2, 3, 0);
    const toks = try sc.finish();
    try testing.expectEqual(@as(usize, 3), toks.len);
    try testing.expectEqual(@as(usize, 2), toks[2].line);
    try testing.expect(sc.done());
}

// --- Additional tests (spec: tokenizer-line-tracking, task 4) ---

/// Independent ground truth for a token position: a plain loop over
/// `source[0..start]`, not the tracker. 1-based line, 0-based column.
/// Every token: ground-truth line/col, bounds, ordered non-overlapping spans,
/// non-decreasing line.
const block_comment_config = CommentConfig{ .line_prefixes = &.{"//"}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
const gt_keywords = [_][]const u8{ "ab", "x" };

// minish draws each character index uniformly, so repeated characters in
// `custom_chars` weight the alphabet toward quotes, escapes and newlines.
test "property: default tokenizer positions are ground truth" {
    const src_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .custom, .custom_chars = "\"\"''\\\\\n\nab (x" });
    try minish.check(testing.allocator, src_gen, struct {
        fn prop(source: []const u8) !void {
            const kts = [_]?[]const []const u8{ null, &gt_keywords };
            for (kts) |kt| {
                const tokens = try tokenize(source, kt, presetComments(), testing.allocator);
                defer testing.allocator.free(tokens);
                try checkGroundTruth(source, tokens);
            }
        }
    }.prop, .{ .num_runs = 500 });
}

test "property: default tokenizer positions with block comments" {
    const src_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .custom, .custom_chars = "/*/*\n\n\"ab " });
    try minish.check(testing.allocator, src_gen, struct {
        fn prop(source: []const u8) !void {
            const tokens = try tokenize(source, null, block_comment_config, testing.allocator);
            defer testing.allocator.free(tokens);
            try checkGroundTruth(source, tokens);
        }
    }.prop, .{ .num_runs = 500 });
}

test "property: vocab tokenizer positions are ground truth" {
    const src_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .custom, .custom_chars = "\"\"''\\\\\n\nab (x" });
    try minish.check(testing.allocator, src_gen, struct {
        fn prop(source: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const vocab = try groundTruthVocab(a);
            const kts = [_]?[]const []const u8{ null, &gt_keywords };
            for (kts) |kt| {
                const tokens = try tv.tokenize(source, &vocab, kt, presetComments(), a, null);
                try checkGroundTruth(source, tokens);
            }
        }
    }.prop, .{ .num_runs = 500 });
}

test "property: vocab tokenizer positions with block comments" {
    const src_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .custom, .custom_chars = "/*/*\n\n\"'ab " });
    try minish.check(testing.allocator, src_gen, struct {
        fn prop(source: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const vocab = try groundTruthVocab(a);
            const tokens = try tv.tokenize(source, &vocab, null, block_comment_config, a, null);
            try checkGroundTruth(source, tokens);
        }
    }.prop, .{ .num_runs = 500 });
}

// Guard (passes before and after the fix): the recognizer returns `source.len`
// when the escape skip runs past the end.
test "end clamp: delimited trailing escape" {
    const src = "'abc\\";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vocab = try groundTruthVocab(a);
    const tokens = try tv.tokenize(src, &vocab, null, presetComments(), a, null);
    try testing.expect(tokens.len >= 1);
    try testing.expectEqual(src.len, tokens[0].end);
    for (tokens) |t| try testing.expect(t.end <= src.len);
}

test "empty source returns an empty slice from both tokenizers" {
    const d = try tokenize("", null, presetComments(), testing.allocator);
    try testing.expectEqual(@as(usize, 0), d.len);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const vocab = try groundTruthVocab(arena.allocator());
    const v = try tv.tokenize("", &vocab, null, presetComments(), arena.allocator(), null);
    try testing.expectEqual(@as(usize, 0), v.len);
}

test "escaped quote stays one string token with unchanged positions" {
    const src = "\"he\\\"llo\" x";
    const tokens = try tokenize(src, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    try testing.expectEqual(@as(usize, 2), tokens.len);
    try testing.expectEqual(TokenKind.string, tokens[0].kind);
    try testing.expectEqual(@as(usize, 0), tokens[0].start);
    try testing.expectEqual(@as(usize, 9), tokens[0].end);
    try testing.expectEqual(@as(usize, 1), tokens[1].line);
    try testing.expectEqual(@as(usize, 10), tokens[1].col);
}

test "carriage return is not a line break" {
    const src = "a\r\nb\rc";
    const tokens = try tokenize(src, null, presetComments(), testing.allocator);
    defer testing.allocator.free(tokens);
    const c = findTokenByText(src, tokens, "c") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 2), c.line);
    try testing.expectEqual(@as(usize, 2), c.col);
    try checkGroundTruth(src, tokens);
}
test "property: token starts strictly increase with start < end for both tokenizers" {
    const src_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .custom, .custom_chars = "\"\"''\\\\\n\nab (x/*/*\t" });
    try minish.check(testing.allocator, src_gen, struct {
        fn prop(source: []const u8) !void {
            const d = try tokenize(source, null, block_comment_config, testing.allocator);
            defer testing.allocator.free(d);
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const vocab = try groundTruthVocab(a);
            const v = try tv.tokenize(source, &vocab, null, block_comment_config, a, null);
            for ([_][]const Token{ d, v }) |tokens| {
                for (tokens, 0..) |t, i| {
                    try testing.expect(t.start < t.end);
                    try testing.expect(t.end <= source.len);
                    if (i > 0) try testing.expect(t.start > tokens[i - 1].start);
                }
            }
        }
    }.prop, .{ .num_runs = 500 });
}

// --- doc-comments: named comment kinds (Requirement 2) ---

const doc_k: []const CommentKind = &.{
    .{ .name = "doc", .prefixes = &.{"///"} },
    .{ .name = "module_doc", .prefixes = &.{"//!"} },
};
const doc_k_four: []const CommentKind = &.{.{ .name = "four", .prefixes = &.{"////"} }};
const doc_k_slash: []const CommentKind = &.{.{ .name = "slashes", .prefixes = &.{"//"} }};
const doc_k_bang: []const CommentKind = &.{.{ .name = "bang", .prefixes = &.{"//!"} }};
const doc_k_two_len: []const CommentKind = &.{.{ .name = "doc", .prefixes = &.{ "//>", "//>>>" } }};

/// Configs the loader accepts: no prefix appears in two lists or equals the block opener.
const doc_cfgs = [_]CommentConfig{
    .{ .line_prefixes = &.{ "//", "////" }, .kinds = doc_k, .block_open = "/*", .block_close = "*/" },
    .{ .line_prefixes = &.{"//"}, .kinds = doc_k_four, .block_open = null, .block_close = null },
    .{ .line_prefixes = &.{"/"}, .kinds = doc_k_slash, .block_open = "/!", .block_close = "!/" },
    .{ .line_prefixes = &.{}, .kinds = doc_k_bang, .block_open = "/*", .block_close = "*/" },
    .{ .line_prefixes = &.{"//"}, .kinds = doc_k_two_len, .block_open = null, .block_close = null },
};
/// Bytes the random comment inputs are made of.
const doc_alphabet = "/!*>a \n";

test "tryMatchComment: the longest declared prefix decides the kind (Requirement 2.2, 2.4)" {
    // `kind` is the expected kind id (0 plain, 1.. named), null for no comment.
    const Case = struct { src: []const u8, cfg: usize, kind: ?usize, end: usize };
    const cases = [_]Case{
        .{ .src = "// plain", .cfg = 0, .kind = 0, .end = 8 },
        .{ .src = "/// doc\nx", .cfg = 0, .kind = 1, .end = 7 },
        .{ .src = "//// four", .cfg = 0, .kind = 0, .end = 9 },
        .{ .src = "//! mod", .cfg = 0, .kind = 2, .end = 7 },
        .{ .src = "/* b */x", .cfg = 0, .kind = 0, .end = 7 },
        .{ .src = "x // no", .cfg = 0, .kind = null, .end = 0 },
        .{ .src = "//// four", .cfg = 1, .kind = 1, .end = 9 },
        .{ .src = "// x", .cfg = 2, .kind = 1, .end = 4 },
        .{ .src = "/ x", .cfg = 2, .kind = 0, .end = 3 },
        .{ .src = "/// x", .cfg = 3, .kind = null, .end = 0 },
        .{ .src = "//>>> x", .cfg = 4, .kind = 1, .end = 7 },
        .{ .src = "//> x", .cfg = 4, .kind = 1, .end = 5 },
        .{ .src = "// x", .cfg = 4, .kind = 0, .end = 4 },
    };
    for (cases) |c| {
        const got = tz.tryMatchComment(c.src, 0, doc_cfgs[c.cfg]);
        if (c.kind) |want| {
            try testing.expect(got != null);
            try testing.expectEqual(want, got.?.kind_id);
            try testing.expectEqual(c.end, got.?.end);
        } else try testing.expect(got == null);
    }
}

test "tokenize: named kinds emit comment tokens carrying the kind id (Requirement 2.4, 2.7)" {
    const src = "// plain\n/// doc\n//! mod\n//// four\n";
    const toks = try tokenize(src, null, doc_cfgs[0], testing.allocator);
    defer testing.allocator.free(toks);
    var ids: [4]usize = undefined;
    var n: usize = 0;
    for (toks) |t| {
        if (t.kind != .comment) continue;
        ids[n] = t.kind_id;
        n += 1;
    }
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2, 0 }, &ids);
}

test "tryMatchComment: a block close not shorter than the rest of the source leaves the comment unclosed" {
    const cfg = CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "«", .block_close = "»»»»" };
    // The close text is longer than the bytes after the opener, and equal to them.
    const cases = [_][]const u8{ "«x", "«", "«»»»", "«x»»»" };
    for (cases) |src| {
        const got = tz.tryMatchComment(src, 0, cfg) orelse return error.TestExpectedMatch;
        try testing.expectEqual(src.len, got.end);
    }
    // Exactly the close text remaining closes the comment at its end.
    const closed = tz.tryMatchComment("«x»»»» y", 0, cfg) orelse return error.TestExpectedMatch;
    try testing.expectEqual(@as(usize, "«x»»»»".len), closed.end);
    const exact = tz.tryMatchComment("«»»»»", 0, cfg) orelse return error.TestExpectedMatch;
    try testing.expectEqual(@as(usize, "«»»»»".len), exact.end);
}
/// A comment-kind chooser: the kind id of the comment at `start`, or null.
const KindFn = fn ([]const u8, usize, CommentConfig) ?usize;

fn implKind(source: []const u8, start: usize, cfg: CommentConfig) ?usize {
    return if (tz.tryMatchComment(source, start, cfg)) |c| c.kind_id else null;
}

/// Brute-force oracle of Requirement 2.2: the kind id of the longest declared
/// prefix that matches at `start` (`line` and the block opener plain, kind
/// `i` is id `i + 1`).
fn oracleKind(source: []const u8, start: usize, cfg: CommentConfig) ?usize {
    const rest = source[start..];
    var best_len: usize = 0;
    var best: ?usize = null;
    for (cfg.line_prefixes) |p| {
        if (std.mem.startsWith(u8, rest, p) and p.len > best_len) {
            best_len = p.len;
            best = 0;
        }
    }
    for (cfg.kinds, 1..) |k, id| {
        for (k.prefixes) |p| {
            if (std.mem.startsWith(u8, rest, p) and p.len > best_len) {
                best_len = p.len;
                best = id;
            }
        }
    }
    if (cfg.block_open) |o| {
        if (std.mem.startsWith(u8, rest, o) and o.len > best_len) best = 0;
    }
    return best;
}

/// Mutant: the shortest matching prefix decides the kind.
fn mutantShortestKind(source: []const u8, start: usize, cfg: CommentConfig) ?usize {
    const rest = source[start..];
    var best_len: usize = std.math.maxInt(usize);
    var best: ?usize = null;
    for (cfg.line_prefixes) |p| {
        if (std.mem.startsWith(u8, rest, p) and p.len < best_len) {
            best_len = p.len;
            best = 0;
        }
    }
    for (cfg.kinds, 1..) |k, id| {
        for (k.prefixes) |p| {
            if (std.mem.startsWith(u8, rest, p) and p.len < best_len) {
                best_len = p.len;
                best = id;
            }
        }
    }
    if (cfg.block_open) |o| {
        if (std.mem.startsWith(u8, rest, o) and o.len < best_len) best = 0;
    }
    return best;
}

/// Mutant: a matching `line` prefix wins whatever its length (the plain list
/// beats the kinds, as if `line` won every tie).
fn mutantLineWinsKind(source: []const u8, start: usize, cfg: CommentConfig) ?usize {
    const rest = source[start..];
    for (cfg.line_prefixes) |p| {
        if (std.mem.startsWith(u8, rest, p)) return 0;
    }
    return oracleKind(source, start, cfg);
}

/// Property of Requirement 2.2 over random inputs and the accepted configs:
/// `impl` gives the oracle's kind at every position.
fn kindProperty(comptime impl: KindFn) type {
    return struct {
        fn prop(v: struct { u8, []const u8 }) !void {
            var buf: [32]u8 = undefined;
            const n = @min(v[1].len, buf.len);
            for (v[1][0..n], 0..) |b, k| buf[k] = doc_alphabet[b];
            const source = buf[0..n];
            const cfg = doc_cfgs[v[0]];
            for (0..source.len) |i| {
                if (impl(source, i, cfg) != oracleKind(source, i, cfg)) return error.KindDiffersFromOracle;
            }
        }
    };
}
const kind_input_gen = gen.tuple2(
    u8,
    []const u8,
    gen.intRange(u8, 0, doc_cfgs.len - 1),
    gen.list(u8, gen.intRange(u8, 0, doc_alphabet.len - 1), 0, 32),
);

// Feature: doc-comments, Property 1: the longest declared prefix decides the comment kind
test "property: comment kind equals the longest-prefix oracle (Requirement 2.2)" {
    try minish.check(testing.allocator, comptime kind_input_gen, kindProperty(implKind).prop, .{ .num_runs = 300 });
}

test "property mutants: shortest-wins and line-wins kinds fail the oracle property (Requirement 12.3)" {
    try testing.expectError(error.KindDiffersFromOracle, minish.check(testing.allocator, comptime kind_input_gen, kindProperty(mutantShortestKind).prop, .{ .num_runs = 300, .seed = 7 }));
    try testing.expectError(error.KindDiffersFromOracle, minish.check(testing.allocator, comptime kind_input_gen, kindProperty(mutantLineWinsKind).prop, .{ .num_runs = 300, .seed = 7 }));
}

// Feature: doc-comments, Property 2: without kinds the comment decision is the old one
test "property: a config without kinds matches the pre-change tryMatchComment (Requirement 2.6)" {
    // Index `plain_cfgs.len` stands for the Preset's comments (read at run time).
    const plain_cfgs = [_]CommentConfig{
        .{ .line_prefixes = &.{ "//", "////", "/" }, .kinds = &.{}, .block_open = "/*", .block_close = "*/" },
        .{ .line_prefixes = &.{"!"}, .kinds = &.{}, .block_open = null, .block_close = null },
    };
    try minish.check(testing.allocator, comptime gen.tuple2(
        u8,
        []const u8,
        gen.intRange(u8, 0, plain_cfgs.len),
        gen.list(u8, gen.intRange(u8, 0, doc_alphabet.len - 1), 0, 32),
    ), struct {
        fn prop(v: struct { u8, []const u8 }) !void {
            var buf: [32]u8 = undefined;
            const n = @min(v[1].len, buf.len);
            for (v[1][0..n], 0..) |b, k| buf[k] = doc_alphabet[b];
            const source = buf[0..n];
            const cfg = if (v[0] < plain_cfgs.len) plain_cfgs[v[0]] else presetComments();
            for (0..source.len) |i| {
                const new = tz.tryMatchComment(source, i, cfg);
                const old = H.referenceTryMatchComment(source, i, cfg);
                try testing.expectEqual(old == null, new == null);
                if (new) |c| {
                    try testing.expectEqual(@as(usize, 0), c.kind_id);
                    try testing.expectEqual(old.?, c.end);
                }
            }
        }
    }.prop, .{ .num_runs = 300 });
}
