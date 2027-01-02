const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const grammar_types = @import("types.zig");
const minish = @import("minish");
const presetComments = @import("preset_comments_test_helpers.zig").presetComments;
const print_helpers = @import("grammar_print_test_helpers.zig");
const gen = minish.gen;
const helpers = @import("loader_test_helpers.zig");
const Grammar = grammar_model.Grammar;
const CommentConfig = grammar_types.CommentConfig;
const parseGrammar = helpers.parseGrammar;
const expectLoadErrorWith = helpers.expectLoadErrorWith;
const plain_pat = helpers.plain_pat;
const kinds_head = helpers.kinds_head;
const doc_pat = helpers.doc_pat;

// Feature: configurable-comment-prefixes, Property 1: Comment Config Round-Trip
// **Validates: Requirements 6.4**
test "property: comment config round-trip" {
    // Generate a random valid CommentConfig: prefix count seed, per-prefix length seed,
    // and whether block delimiters are present. Map seeds into valid ranges inside the body.
    const cfg_gen = comptime gen.tuple3(u8, u8, bool, gen.intRange(u8, 0, 255), gen.intRange(u8, 0, 255), gen.boolean());

    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u8, u8, bool }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // 0-16 prefixes
            const count: usize = @as(usize, vals[0]) % 17;
            // per-prefix length 1-8
            const prefix_len: usize = @as(usize, vals[1]) % 8 + 1;
            const has_block: bool = vals[2];

            // An all-empty config (no prefixes AND no block delimiters) is intentionally
            // serialized as NO [comments] section, which parses back as presetComments()
            // (documented behavior). That case is not a faithful round-trip of the empty config,
            // so skip it here — it is covered by the dedicated formatGrammar unit test.
            if (count == 0 and !has_block) return;

            // Build arena-allocated ASCII prefixes. Avoid `"` and `\` so escaping is not
            // under test here (a separate unit test already covers escaping).
            const prefixes = try alloc.alloc([]const u8, count);
            for (prefixes, 0..) |*p, i| {
                const buf = try alloc.alloc(u8, prefix_len);
                for (buf) |*ch| {
                    // Deterministic printable ASCII letters based on index
                    ch.* = 'a' + @as(u8, @intCast(i % 26));
                }
                p.* = buf;
            }

            const cfg = CommentConfig{
                .line_prefixes = prefixes,
                .kinds = &.{},
                .block_open = if (has_block) "/*" else null,
                .block_close = if (has_block) "*/" else null,
            };

            // Assemble a minimal Grammar (one pattern, required) carrying the config.
            const original = Grammar{
                .language = "test",
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
                .weights = .{},
                .comments = cfg,
            };

            const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Line prefixes round-trip exactly.
            try testing.expectEqual(cfg.line_prefixes.len, parsed.comments.line_prefixes.len);
            for (cfg.line_prefixes, 0..) |p, i| {
                try testing.expectEqualStrings(p, parsed.comments.line_prefixes[i]);
            }

            // Block delimiters: both null or both equal.
            if (cfg.block_open) |open| {
                try testing.expect(parsed.comments.block_open != null);
                try testing.expectEqualStrings(open, parsed.comments.block_open.?);
                try testing.expectEqualStrings(cfg.block_close.?, parsed.comments.block_close.?);
            } else {
                try testing.expect(parsed.comments.block_open == null);
                try testing.expect(parsed.comments.block_close == null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: round-trip with comment kinds (doc-comments D13)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    for ([_][]const u8{
        "[comments]\nline = [\"//\", \"////\"]\n\n[comments.kinds]\ndoc = [\"///\", \"//>\"]\nmodule_doc = [\"//!\"]\n\n",
        "[comments.kinds]\nhash = [\"##\"]\n\n",
    }) |head| {
        const src = try std.fmt.allocPrint(alloc, "{s}[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\n", .{head});
        const g = try parseGrammar(src, alloc);
        const printed = try print_helpers.formatGrammar(.{ .grammar = g }, alloc);
        const back = try parseGrammar(printed, alloc);
        try testing.expectEqual(g.comments.line_prefixes.len, back.comments.line_prefixes.len);
        for (g.comments.line_prefixes, back.comments.line_prefixes) |x, y| try testing.expectEqualStrings(x, y);
        try testing.expectEqual(g.comments.kinds.len, back.comments.kinds.len);
        for (g.comments.kinds, back.comments.kinds) |x, y| {
            try testing.expectEqualStrings(x.name, y.name);
            try testing.expectEqual(x.prefixes.len, y.prefixes.len);
            for (x.prefixes, y.prefixes) |p, q| try testing.expectEqualStrings(p, q);
        }
    }
}

test "parseGrammar: valid line array with single prefix" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["%"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("%", grammar.comments.line_prefixes[0]);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: valid line array with multiple prefixes" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "#", "--"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 3), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("--", grammar.comments.line_prefixes[2]);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: valid block_open/block_close pair" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "/*"
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.comments.line_prefixes.len); // no line key -> empty
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);
}

test "parseGrammar: missing [comments] section produces default config" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const default = presetComments();
    try testing.expectEqual(default.line_prefixes.len, grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);
}

test "parseGrammar: empty line array produces empty prefixes" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = []
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.comments.line_prefixes.len);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: empty string entries treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "", "#"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    // Empty string should be skipped, not included
    try testing.expect(!std.mem.eql(u8, "", grammar.comments.line_prefixes[0]));
    try testing.expect(!std.mem.eql(u8, "", grammar.comments.line_prefixes[1]));
}

test "parseGrammar: UnpairedBlockDelimiter when only block_open present" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "/*"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.UnpairedBlockDelimiter, result);
}

test "parseGrammar: UnpairedBlockDelimiter when only block_close present" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.UnpairedBlockDelimiter, result);
}

test "parseGrammar: CommentPrefixTooLong for prefix > 8 chars" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "123456789"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.CommentPrefixTooLong, result);
}

test "parseGrammar: TooManyLinePrefixes for > 16 entries" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.TooManyLinePrefixes, result);
}

test "parseGrammar: BlockDelimiterTooLong for delimiter > 8 chars" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "123456789"
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.BlockDelimiterTooLong, result);
}

test "parseGrammar: multi-character prefixes accepted" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["--", "%%", "<!--"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 3), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("--", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("%%", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("<!--", grammar.comments.line_prefixes[2]);
}

test "parseGrammar: invalid line type returns InvalidCommentLineType" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = 123
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidCommentLineType, result);
}

test "parseGrammar: [comments.kinds] parses in table order, empty entries skipped (Requirement 2.1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar("[comments]\nline = [\"//\", \"////\"]\n\n[comments.kinds]\ndoc = [\"///\", \"\", \"//>\"]\ntodo = [\"// TODO\"]\n\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 2), g.comments.kinds.len);
    try testing.expectEqualStrings("doc", g.comments.kinds[0].name);
    try testing.expectEqual(@as(usize, 2), g.comments.kinds[0].prefixes.len);
    try testing.expectEqualStrings("///", g.comments.kinds[0].prefixes[0]);
    try testing.expectEqualStrings("//>", g.comments.kinds[0].prefixes[1]);
    try testing.expectEqualStrings("todo", g.comments.kinds[1].name);
    // An explicit section without kinds, and an absent section, have none (Requirement 2.6).
    const g2 = try parseGrammar("[comments]\nline = [\"//\"]\n\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g2.comments.kinds.len);
    const g3 = try parseGrammar(plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g3.comments.kinds.len);
}

test "parseGrammar: a bare word or $x:kind equal to a comment kind name is the kind (Requirement 3.1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar("[comments.kinds]\ndoc = [\"///\"]\ntodo = [\"// TODO\"]\n\n[[patterns]]\ntype = \"d\"\nsequence = [\"todo\", \"$t:doc\", \"doc:doc\"]\n", a);
    try testing.expectEqual(@as(usize, 2), g.patterns[0].sequence[0].matcher.kind.comment_kind);
    try testing.expect(g.patterns[0].sequence[0].matcher.text == .any);
    try testing.expectEqual(@as(usize, 1), g.patterns[0].sequence[1].matcher.kind.comment_kind);
    try testing.expectEqualStrings("t", g.patterns[0].captures[0].field_name);
    try testing.expectEqual(@as(usize, 1), g.patterns[0].sequence[2].matcher.kind.comment_kind);
    try testing.expect(g.patterns[0].sequence[2].matcher.text == .exact);
    // Without the kind, `doc` stays a keyword literal and `$t:doc` is an invalid kind name.
    const g2 = try parseGrammar("[[patterns]]\ntype = \"d\"\nsequence = [\"doc\"]\n", a);
    try testing.expect(g2.patterns[0].sequence[0].matcher.kind.one == .keyword);
    try expectLoadErrorWith(error.InvalidKindName, "", "[[patterns]]\ntype = \"d\"\nsequence = [\"$t:doc\"]\n", "");
}

test "parseGrammar: [[patterns.leading_comment]] loads and resolves its kind; join defaults to a newline (Requirement 4.1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar(kinds_head ++ doc_pat ++ "\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"doc\"\n\n[[patterns.leading_comment]]\nkind = \"module_doc\"\nfield = \"module\"\njoin = \" \"\n", a);
    const specs = g.patterns[0].comment_runs;
    try testing.expectEqual(@as(usize, 2), specs.len);
    try testing.expectEqualStrings("doc", specs[0].field);
    try testing.expectEqualStrings("doc", specs[0].kind);
    try testing.expectEqual(@as(usize, 1), specs[0].kind_id);
    try testing.expectEqualStrings("///", specs[0].prefixes[0]);
    try testing.expectEqualStrings("\n", specs[0].join);
    try testing.expectEqualStrings("module", specs[1].field);
    try testing.expectEqual(@as(usize, 2), specs[1].kind_id);
    try testing.expectEqualStrings(" ", specs[1].join);
    // No table: no specs.
    const g2 = try parseGrammar(kinds_head ++ doc_pat, a);
    try testing.expectEqual(@as(usize, 0), g2.patterns[0].comment_runs.len);
}

test "parseGrammar: [[patterns.leading_comment]] errors, one per variant (Requirement 8.1, 8.2)" {
    const t = "\n[[patterns.leading_comment]]\n";
    const long_field = "f" ** 65;
    const h = kinds_head;
    // InvalidLeadingComment: kind missing, wrong type, empty, too long.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "field = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = 1\nfield = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"\"\nfield = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"" ++ ("k" ** 33) ++ "\"\nfield = \"doc\"\n");
    // InvalidLeadingComment: field missing, wrong type, empty, too long.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = 1\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"" ++ long_field ++ "\"\n");
    // InvalidLeadingComment: join wrong type, empty, 9 bytes.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\njoin = 1\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\njoin = \"\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\njoin = \"123456789\"\n");
    // InvalidLeadingComment: a non-table element.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, "leading_comment = [1]\n");
    // TooManyLeadingComments: five tables.
    try expectLoadErrorWith(error.TooManyLeadingComments, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"a\"\n" ++ t ++ "kind = \"doc\"\nfield = \"b\"\n" ++ t ++ "kind = \"doc\"\nfield = \"c\"\n" ++ t ++ "kind = \"doc\"\nfield = \"d\"\n" ++ t ++ "kind = \"doc\"\nfield = \"e\"\n");
    // DuplicateLeadingCommentField: a capture, a count field, the extent field, an earlier table.
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"name\"\n");
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, "\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n" ++ t ++ "kind = \"doc\"\nfield = \"n\"\n");
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = \"}\"\n" ++ t ++ "kind = \"doc\"\nfield = \"body\"\n");
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\n" ++ t ++ "kind = \"module_doc\"\nfield = \"doc\"\n");
    // ReservedFieldName: a serializer key.
    try expectLoadErrorWith(error.ReservedFieldName, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"type\"\n");
    // UnknownCommentKind: a kind outside [comments.kinds], and no [comments] at all.
    try expectLoadErrorWith(error.UnknownCommentKind, h, doc_pat, t ++ "kind = \"other\"\nfield = \"doc\"\n");
    try expectLoadErrorWith(error.UnknownCommentKind, "", doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\n");
}

test "formatGrammar: round-trip with leading comment tables (doc-comments D13)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar(kinds_head ++ doc_pat ++ "\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"doc\"\n\n[[patterns.leading_comment]]\nkind = \"module_doc\"\nfield = \"m\"\njoin = \" \\\" \"\n", a);
    const printed = try print_helpers.formatGrammar(.{ .grammar = g }, a);
    const back = try parseGrammar(printed, a);
    const x = g.patterns[0].comment_runs;
    const y = back.patterns[0].comment_runs;
    try testing.expectEqual(x.len, y.len);
    for (x, y) |p, q| {
        try testing.expectEqualStrings(p.field, q.field);
        try testing.expectEqualStrings(p.kind, q.kind);
        try testing.expectEqualStrings(p.join, q.join);
        try testing.expectEqual(p.kind_id, q.kind_id);
    }
}

test "parseGrammar: [comments.kinds] errors (Requirement 2.1, 2.5, 2.8)" {
    const many = "[comments.kinds]\nk1 = [\"a\"]\nk2 = [\"b\"]\nk3 = [\"c\"]\nk4 = [\"d\"]\nk5 = [\"e\"]\nk6 = [\"f\"]\nk7 = [\"g\"]\nk8 = [\"h\"]\nk9 = [\"i\"]\n\n";
    try expectLoadErrorWith(error.TooManyLinePrefixes, "[comments.kinds]\ndoc = [\"a\", \"b\", \"c\", \"d\", \"e\", \"f\", \"g\", \"h\", \"i\", \"j\", \"k\", \"l\", \"m\", \"n\", \"o\", \"p\", \"q\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixTooLong, "[comments.kinds]\ndoc = [\"123456789\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentKinds, "[comments.kinds]\ndoc = \"///\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments.kinds]\ndoc = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentKinds, "[comments]\nkinds = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentKinds, "[comments.kinds]\n\"" ++ ("k" ** 33) ++ "\" = [\"a\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.TooManyCommentKinds, many, plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixConflict, "[comments]\nline = [\"//\", \"///\"]\n\n[comments.kinds]\ndoc = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixConflict, "[comments.kinds]\na = [\"///\"]\nb = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixConflict, "[comments]\nblock_open = \"/*\"\nblock_close = \"*/\"\n\n[comments.kinds]\ndoc = [\"/*\"]\n\n", plain_pat, "");
    // Names: a Class name and a reserved word are ReservedKindName; a [tokens] kind name is DuplicateKindName.
    try expectLoadErrorWith(error.ReservedKindName, "[comments.kinds]\nstring = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.ReservedKindName, "[comments.kinds]\nextends = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.DuplicateKindName, "[tokens]\nword = { one_or_more = \"a-z\" }\n\n[comments.kinds]\nword = [\"///\"]\n\n", plain_pat, "");
}

test "parseGrammar: invalid block type returns InvalidCommentBlockType" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = 123
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidCommentBlockType, result);
}

test "formatGrammar: round-trip with comments section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = "test",
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{ "%", "--" },
            .kinds = &.{},
            .block_open = "/*",
            .block_close = "*/",
        },
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len);
    try testing.expectEqualStrings("%", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("--", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed.comments.block_close.?);
}

test "formatGrammar: comments with special characters escaped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{ "\"q\"", "b\\s" },
            .kinds = &.{},
            .block_open = "o\"q",
            .block_close = "c\\s",
        },
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    // Should contain escaped versions
    try testing.expect(std.mem.indexOf(u8, toml_str, "\\\"q\\\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "b\\\\s") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "o\\\"q") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "c\\\\s") != null);

    // Round-trip should work
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len);
    try testing.expectEqualStrings("\"q\"", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("b\\s", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("o\"q", parsed.comments.block_open.?);
    try testing.expectEqualStrings("c\\s", parsed.comments.block_close.?);
}

test "formatGrammar: empty config omits [comments] section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{},
            .kinds = &.{},
            .block_open = null,
            .block_close = null,
        },
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    // Should NOT contain [comments] section
    try testing.expect(std.mem.indexOf(u8, toml_str, "[comments]") == null);

    // Parse back - with no [comments] section, we get defaults
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len); // defaults
    try testing.expectEqualStrings("//", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed.comments.block_close.?);
}

test "formatGrammar: default config produces explicit section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = presetComments(),
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    // Should contain [comments] section even though it's the default
    try testing.expect(std.mem.indexOf(u8, toml_str, "[comments]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "line = [\"//\", \"#\"]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "block_open = \"/*\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "block_close = \"*/\"") != null);
}

test "parseGrammar + formatGrammar round-trip without [comments] section" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Parse grammar without [comments] section
    const grammar = try parseGrammar(source, alloc);
    // Should have default comment config
    const default = presetComments();
    try testing.expectEqual(default.line_prefixes.len, grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);

    // Format it back - should now have explicit [comments] section
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[comments]") != null);

    // Parse the formatted version
    const parsed2 = try parseGrammar(formatted, alloc);
    // Should still have the same config
    try testing.expectEqual(grammar.comments.line_prefixes.len, parsed2.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", parsed2.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", parsed2.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed2.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed2.comments.block_close.?);
}
