const std = @import("std");
const testing = std.testing;
const helpers = @import("engine_test_helpers.zig");
const Token = helpers.Token;
const balancedScan = helpers.balancedScan;
const compiler = helpers.compiler;
const computeExtent = helpers.computeExtent;
const countRegionScan = helpers.countRegionScan;
const countSpec = helpers.countSpec;
const countTest = helpers.countTest;
const extentSpecBalanced = helpers.extentSpecBalanced;
const extentSpecTerminator = helpers.extentSpecTerminator;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;
const parseGrammar = helpers.parseGrammar;
const presetTokens = helpers.presetTokens;
const terminatorScan = helpers.terminatorScan;
const tokensFromTexts = helpers.tokensFromTexts;

test "countRegionScan: hand-built token stream unit cases" {
    {
        const texts = [_][]const u8{"("};
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "(", 0, countSpec("n", "(", ")", ","), 0);
    }
    {
        const texts = [_][]const u8{ "(", "a", ")" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "(a)", 0, countSpec("n", "(", ")", ","), 1);
    }
    {
        const texts = [_][]const u8{ "(", "a", ",", "b", ")" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "(a,b)", 0, countSpec("n", "(", ")", ","), 2);
    }
    {
        const texts = [_][]const u8{ "(", "a", ",", "(", "b", ",", "c", ")", ")" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "(a,(b,c))", 0, countSpec("n", "(", ")", ","), 2);
    }
    {
        const texts = [_][]const u8{ "(", "a", ",", "b" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "(a,b", 0, countSpec("n", "(", ")", ","), 2);
    }
    {
        const texts = [_][]const u8{ "a", "b" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "ab", 0, countSpec("n", "(", ")", ","), 0);
    }
    {
        const texts = [_][]const u8{ "(", ",", ")" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        try countTest(tokens, "(,)", 0, countSpec("n", "(", ")", ","), 0);
    }
}

// Feature: plain-toml-capture-tables, Properties 1-4
test "property: count scan depth-correct and deterministic" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = "abc()," });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            const spec = countSpec("n", "(", ")", ",");
            // One token per character (closed token stream for the scanner).
            const tokens = try testing.allocator.alloc(Token, src.len);
            defer testing.allocator.free(tokens);
            for (src, 0..) |_, i| {
                tokens[i] = .{ .kind = .identifier, .start = i, .end = i + 1, .line = 1, .col = i };
            }

            const r1 = countRegionScan(tokens, src, 0, spec);
            const r2 = countRegionScan(tokens, src, 0, spec);
            try testing.expectEqual(r1.count, r2.count);

            var depth: u32 = 0;
            var in_region = false;
            var separators: u32 = 0;
            var saw_content = false;
            for (src) |ch| {
                if (ch == '(') {
                    in_region = true;
                    depth += 1;
                    continue;
                }
                if (!in_region) continue;
                if (ch == ')') {
                    depth -= 1;
                    if (depth == 0) break;
                    continue;
                }
                if (ch == ',') {
                    if (depth == 1) separators += 1;
                    continue;
                }
                if (ch == 'a' or ch == 'b' or ch == 'c') {
                    if (depth == 1) saw_content = true;
                }
            }
            const expected: u32 = if (!in_region) 0 else if (!saw_content) 0 else @min(separators + 1, std.math.maxInt(u32));
            try testing.expectEqual(expected, r1.count);
        }
    }.prop, .{ .num_runs = 100 });
}

test "parse: count table emits integer field on winner" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "fn add(a, b, c)";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);

    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(usize, 1), result[0].int_fields.len);
    try testing.expectEqualStrings("args", result[0].int_fields[0].field_name);
    try testing.expectEqual(@as(u32, 3), result[0].int_fields[0].value);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "parse: zero-arity count renders 0; no count table yields empty int_fields" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);

    {
        const src = "fn add()";
        const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqual(@as(u32, 0), result[0].int_fields[0].value);
    }

    {
        const plain_source =
            \\[[patterns]]
            \\type = "fn"
            \\sequence = ["identifier", "$n:IDENTIFIER"]
        ;
        const plain = try parseGrammar(plain_source, alloc);
        const plain_auto = try compiler.compile(plain.patterns, alloc);
        const src = "fn add(a, b)";
        const tokens = try presetTokens(alloc, src, plain.keyword_table, plain.comments);
        const result = try parse(.{ .automaton = plain_auto, .tokens = tokens, .source = src, .patterns = plain.patterns, .vocab = &plain.tokens, .blocks = plain.blocks, .weights = plain.weights, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result[0].int_fields.len);
    }
}

test "computeExtent: balanced hand-built streams" {
    // Outer close end.
    {
        const texts = [_][]const u8{ "{", "a", "{", "b", "}", "c", "}" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        const source = "{a{b}c}";
        const spec = extentSpecBalanced("ext", "{", "}");
        try testing.expectEqual(source.len, computeExtent(spec, tokens, source, 0));
    }
    // Unclosed → EOF.
    {
        const texts = [_][]const u8{ "{", "a", "{", "b" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        const source = "{a{b";
        const spec = extentSpecBalanced("ext", "{", "}");
        try testing.expectEqual(source.len, computeExtent(spec, tokens, source, 0));
    }
    // No open → EOF.
    {
        const texts = [_][]const u8{ "a", "b" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        const source = "ab";
        const spec = extentSpecBalanced("ext", "{", "}");
        try testing.expectEqual(source.len, computeExtent(spec, tokens, source, 0));
    }
    // open == close: first occurrence opens, second closes (no nesting).
    {
        const texts = [_][]const u8{ "\"", "x", "\"", "y" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        const source = "\"x\"y";
        const spec = extentSpecBalanced("ext", "\"", "\"");
        try testing.expectEqual(@as(usize, 3), computeExtent(spec, tokens, source, 0));
    }
}

test "terminatorScan: first qualifying terminator end; col filter; EOF" {
    // "." at col 0 skipped earlier non-col-0 "." (col 3).
    {
        const tokens = try testing.allocator.alloc(Token, 5);
        defer testing.allocator.free(tokens);
        tokens[0] = .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 };
        tokens[1] = .{ .kind = .symbol, .start = 3, .end = 4, .line = 1, .col = 3 };
        tokens[2] = .{ .kind = .identifier, .start = 5, .end = 7, .line = 1, .col = 5 };
        tokens[3] = .{ .kind = .symbol, .start = 7, .end = 8, .line = 2, .col = 0 };
        tokens[4] = .{ .kind = .identifier, .start = 9, .end = 11, .line = 2, .col = 2 };
        const source = "foo. ok.";
        try testing.expectEqual(@as(usize, 8), terminatorScan(tokens, source, 0, ".", 0));
    }
    // No terminator → EOF.
    {
        const texts = [_][]const u8{ "foo", "bar" };
        const tokens = try tokensFromTexts(&texts);
        defer testing.allocator.free(tokens);
        const source = "foobar";
        try testing.expectEqual(source.len, terminatorScan(tokens, source, 0, ".", null));
    }
}

// Feature: region-extent, Property 1: Balanced extent is the matching close end
test "property: balanced extent is the matching close end offset" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = "{}ab" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            const tokens = try testing.allocator.alloc(Token, src.len);
            defer testing.allocator.free(tokens);
            for (src, 0..) |_, i| {
                tokens[i] = .{ .kind = .identifier, .start = i, .end = i + 1, .line = 1, .col = i };
            }
            const spec = extentSpecBalanced("ext", "{", "}");
            const got = computeExtent(spec, tokens, src, 0);

            // Independent reference over the byte string.
            const open_idx = std.mem.indexOfScalar(u8, src, '{') orelse src.len;
            var expected: usize = src.len;
            if (open_idx < src.len) {
                var depth: u32 = 1;
                var i = open_idx + 1;
                while (i < src.len) : (i += 1) {
                    if (src[i] == '{') {
                        depth += 1;
                    } else if (src[i] == '}') {
                        depth -= 1;
                        if (depth == 0) {
                            expected = i + 1;
                            break;
                        }
                    }
                }
            }
            try testing.expectEqual(expected, got);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 2: Equal open/close delimiter has no nesting
test "property: equal open/close delimiter has no nesting" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = "|ab" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            const tokens = try testing.allocator.alloc(Token, src.len);
            defer testing.allocator.free(tokens);
            for (src, 0..) |_, i| {
                tokens[i] = .{ .kind = .identifier, .start = i, .end = i + 1, .line = 1, .col = i };
            }
            const spec = extentSpecBalanced("ext", "|", "|");
            const got = computeExtent(spec, tokens, src, 0);

            const first = std.mem.indexOfScalar(u8, src, '|') orelse src.len;
            var expected: usize = src.len;
            if (first < src.len) {
                if (std.mem.indexOfScalarPos(u8, src, first + 1, '|')) |second| {
                    expected = second + 1;
                }
            }
            try testing.expectEqual(expected, got);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 3: Terminator extent is the first qualifying
// terminator end
test "property: terminator extent is the first qualifying terminator end" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = ".ab" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            const tokens = try testing.allocator.alloc(Token, src.len);
            defer testing.allocator.free(tokens);
            for (src, 0..) |_, i| {
                tokens[i] = .{ .kind = .identifier, .start = i, .end = i + 1, .line = 1, .col = i };
            }
            const spec = extentSpecTerminator("ext", ".", null);
            const got = computeExtent(spec, tokens, src, 0);
            const expected = if (std.mem.indexOfScalar(u8, src, '.')) |idx| idx + 1 else src.len;
            try testing.expectEqual(expected, got);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 4: at_column constrains the qualifying
// terminator by column
test "property: at_column constrains the qualifying terminator by column" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        bool,
        gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = ".ab" }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, bool }) !void {
            const src = vals[0];
            const dot_col_zero = vals[1];
            const at_column: u16 = if (dot_col_zero) @as(u16, 0) else @as(u16, 5);
            const tokens = try testing.allocator.alloc(Token, src.len);
            defer testing.allocator.free(tokens);
            var col: usize = 0;
            for (src, 0..) |ch, i| {
                const tok_col: usize = if (ch == '.') (if (dot_col_zero) 0 else 5) else col;
                tokens[i] = .{ .kind = .identifier, .start = i, .end = i + 1, .line = 1, .col = tok_col };
                if (ch != '.') col += 1;
            }
            const spec = extentSpecTerminator("ext", ".", at_column);
            const got = computeExtent(spec, tokens, src, 0);

            var expected: usize = src.len;
            var i: usize = 0;
            while (i < src.len) : (i += 1) {
                if (src[i] == '.' and tokens[i].col == @as(usize, at_column)) {
                    expected = i + 1;
                    break;
                }
            }
            try testing.expectEqual(expected, got);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 10: Region scans visit each token a bounded
// number of times
test "property: region scans visit each token at most once" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 200, .charset = .custom, .custom_chars = "{}ab" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            const tokens = try testing.allocator.alloc(Token, src.len);
            defer testing.allocator.free(tokens);
            for (src, 0..) |_, i| {
                tokens[i] = .{ .kind = .identifier, .start = i, .end = i + 1, .line = 1, .col = i };
            }
            const s = balancedScan(tokens, src, 0, "{", "}", null);
            try testing.expect(s.visits <= src.len);
            const s2 = balancedScan(tokens, src, 0, "{", "}", null);
            try testing.expect(s2.visits <= src.len);
            const term = terminatorScan(tokens, src, 0, ".", null);
            try testing.expect(term <= src.len);
        }
    }.prop, .{ .num_runs = 100 });
}

test "parse: balanced extent emits integer field on winner (after counts)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "fn foo(a, b) { if (x) { y(); } }";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);

    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(usize, 2), result[0].int_fields.len);
    try testing.expectEqualStrings("args", result[0].int_fields[0].field_name);
    try testing.expectEqual(@as(u32, 2), result[0].int_fields[0].value);
    try testing.expectEqualStrings("body", result[0].int_fields[1].field_name);
    const expected_extent = std.mem.lastIndexOfScalar(u8, src, '}').? + 1;
    try testing.expectEqual(@as(u32, @intCast(expected_extent)), result[0].int_fields[1].value);
}

test "parse: terminator extent with at_column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier", "(", ")"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "foo() ->\n  x.y,\n  ok\n.\nbar() -> ok.\n";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);

    try testing.expectEqual(@as(usize, 2), result.len);
    // The clause's terminating "." is the first col-0 dot: the standalone "." line.
    const col0_dot = std.mem.indexOf(u8, src, ".\n").? + 1;
    try testing.expectEqual(@as(u32, @intCast(col0_dot)), result[0].int_fields[0].value);
}

// Feature: region-extent, Property 5: Emitted extent is an in-bounds
// non-negative integer
test "property: emitted extent is an in-bounds non-negative integer" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 48, .charset = .custom, .custom_chars = "abcdef(){}" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const grammar_source =
                \\[[patterns]]
                \\type = "fn"
                \\sequence = ["identifier", "("]
                \\
                \\[[patterns.extent]]
                \\field = "body"
                \\open = "{"
                \\close = "}"
            ;
            const grammar = try parseGrammar(grammar_source, alloc);
            const automaton = try compiler.compile(grammar.patterns, alloc);
            const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
            for (result) |ev| {
                for (ev.int_fields) |f| {
                    if (std.mem.eql(u8, f.field_name, "body")) {
                        try testing.expect(f.value <= src.len);
                    }
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 8: Extent computation is observationally
// pure w.r.t. the event stream
test "property: extent adds only its field to the event stream" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 48, .charset = .custom, .custom_chars = "abcdef(){}" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const with_extent =
                \\[[patterns]]
                \\type = "fn"
                \\sequence = ["identifier", "("]
                \\
                \\[[patterns.extent]]
                \\field = "body"
                \\open = "{"
                \\close = "}"
            ;
            const without_extent =
                \\[[patterns]]
                \\type = "fn"
                \\sequence = ["identifier", "("]
            ;
            const g1 = try parseGrammar(with_extent, alloc);
            const g2 = try parseGrammar(without_extent, alloc);
            const a1 = try compiler.compile(g1.patterns, alloc);
            const a2 = try compiler.compile(g2.patterns, alloc);
            const t1 = try presetTokens(alloc, src, g1.keyword_table, g1.comments);
            const t2 = try presetTokens(alloc, src, g2.keyword_table, g2.comments);
            const r1 = try parse(.{ .automaton = a1, .tokens = t1, .source = src, .patterns = g1.patterns, .vocab = &g1.tokens, .blocks = g1.blocks, .weights = g1.weights, .resemble = false, .collect_alternatives = false }, alloc);
            const r2 = try parse(.{ .automaton = a2, .tokens = t2, .source = src, .patterns = g2.patterns, .vocab = &g2.tokens, .blocks = g2.blocks, .weights = g2.weights, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(r1.len, r2.len);
            for (r1, r2) |a, b| {
                try testing.expectEqualStrings(a.type_name, b.type_name);
                try testing.expectEqual(a.start, b.start);
                try testing.expectEqual(a.end, b.end);
                try testing.expectApproxEqRel(a.confidence, b.confidence, 0.001);
                try testing.expectEqual(a.captures.len, b.captures.len);
                try testing.expectEqual(a.int_fields.len, b.int_fields.len + 1);
                for (b.int_fields, 0..) |f, i| {
                    try testing.expectEqualStrings(f.field_name, a.int_fields[i].field_name);
                    try testing.expectEqual(f.value, a.int_fields[i].value);
                }
                try testing.expectEqualStrings("body", a.int_fields[a.int_fields.len - 1].field_name);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 11: Parsing is deterministic across runs
test "property: parsing with extent is deterministic across runs" {
    const source_gen = gen.string(.{ .min_len = 0, .max_len = 48, .charset = .custom, .custom_chars = "abcdef(){}" });
    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const grammar_source =
                \\[[patterns]]
                \\type = "fn"
                \\sequence = ["identifier", "("]
                \\
                \\[[patterns.extent]]
                \\field = "body"
                \\open = "{"
                \\close = "}"
            ;
            const grammar = try parseGrammar(grammar_source, alloc);
            const automaton = try compiler.compile(grammar.patterns, alloc);
            const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
            const r1 = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
            const r2 = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(r1.len, r2.len);
            for (r1, r2) |a, b| {
                try testing.expectEqual(a.start, b.start);
                try testing.expectEqual(a.end, b.end);
                try testing.expectEqual(a.int_fields.len, b.int_fields.len);
                for (a.int_fields, b.int_fields) |fa, fb| {
                    try testing.expectEqualStrings(fa.field_name, fb.field_name);
                    try testing.expectEqual(fa.value, fb.value);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}
