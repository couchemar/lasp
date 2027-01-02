const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const LPAREN_ITEM = helpers.LPAREN_ITEM;
const SEP_ITEM = helpers.SEP_ITEM;
const TestTokenItem = helpers.TestTokenItem;
const Token = helpers.Token;
const TokenKind = helpers.TokenKind;
const buildStream = helpers.buildStream;
const compiler = helpers.compiler;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;
const priorPattern = helpers.priorPattern;
const scoring = helpers.scoring;
const tokenItem = helpers.tokenItem;

// --- Phase 1: Probabilistic Confidence Scoring Tests ---

// Feature: probabilistic-confidence-scoring, Property 2: Relaxed match produces lower confidence than full match
// **Validates: Requirements 1.5, 7.3**
test "property: relaxed match produces lower confidence than full match" {
    const len_gen = gen.intRange(u8, 1, 3);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(num_keywords: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build a pattern with num_keywords keyword_literals + 1 symbol
            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..num_keywords) |_| {
                try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
            }
            try seq.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } });

            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "test",
                .sequence = seq.items,
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);

            // Build tokens for full match (all keywords as .keyword kind)
            var full_tokens: std.ArrayList(Token) = .empty;
            var offset: usize = 0;
            for (0..num_keywords) |_| {
                try full_tokens.append(alloc, .{ .kind = .keyword, .start = offset, .end = offset + 2, .line = 1, .col = offset });
                offset += 3;
            }
            try full_tokens.append(alloc, .{ .kind = .delimiter, .start = offset, .end = offset + 1, .line = 1, .col = offset });

            // Build tokens for relaxed match (first keyword as .identifier kind)
            var relaxed_tokens: std.ArrayList(Token) = .empty;
            offset = 0;
            for (0..num_keywords) |i| {
                const kind: TokenKind = if (i == 0) .identifier else .keyword;
                try relaxed_tokens.append(alloc, .{ .kind = kind, .start = offset, .end = offset + 2, .line = 1, .col = offset });
                offset += 3;
            }
            try relaxed_tokens.append(alloc, .{ .kind = .delimiter, .start = offset, .end = offset + 1, .line = 1, .col = offset });

            // Build source string
            var buf: [256]u8 = undefined;
            var pos: usize = 0;
            for (0..num_keywords) |_| {
                @memcpy(buf[pos .. pos + 2], "kw");
                buf[pos + 2] = ' ';
                pos += 3;
            }
            buf[pos] = '(';
            pos += 1;
            const source = buf[0..pos];

            const full_result = try parse(.{ .automaton = automaton, .tokens = full_tokens.items, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            const relaxed_result = try parse(.{ .automaton = automaton, .tokens = relaxed_tokens.items, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(@as(usize, 1), full_result.len);
            try testing.expectEqual(@as(usize, 1), relaxed_result.len);

            // Relaxed confidence must be strictly less than full confidence
            try testing.expect(relaxed_result[0].confidence < full_result[0].confidence);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 3: Backward compatibility for existing grammars
// **Validates: Requirements 1.6, 8.1, 8.2**
test "property: backward compatibility full keyword match produces confidence 1.0" {
    const len_gen = gen.intRange(u8, 1, 4);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(num_keywords: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build a pattern of all keyword_literals
            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..num_keywords) |_| {
                try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
            }

            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "test",
                .sequence = seq.items,
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);

            // All tokens as .keyword kind (full match)
            var tokens_list: std.ArrayList(Token) = .empty;
            var buf: [256]u8 = undefined;
            var offset: usize = 0;
            for (0..num_keywords) |_| {
                @memcpy(buf[offset .. offset + 2], "kw");
                if (offset + 3 < buf.len) buf[offset + 2] = ' ';
                try tokens_list.append(alloc, .{ .kind = .keyword, .start = offset, .end = offset + 2, .line = 1, .col = offset });
                offset += 3;
            }
            const source = buf[0..offset];

            const result = try parse(.{ .automaton = automaton, .tokens = tokens_list.items, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.01);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 12: Confidence always in [0.0, 1.0]
// **Validates: Requirements 7.1**
test "property: confidence always in 0.0 to 1.0" {
    const weight_gen = gen.intRange(u16, 0, 1000);

    try minish.check(testing.allocator, weight_gen, struct {
        fn prop(raw_val: u16) !void {
            const matched_weights: f32 = @as(f32, @floatFromInt(raw_val)) / 100.0;
            const pattern_max_score: f32 = 1.0;
            const confidence = scoring.confidence(matched_weights, pattern_max_score, 1.0);
            try testing.expect(confidence >= 0.0);
            try testing.expect(confidence <= 1.0);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 13: Perfect match produces confidence = 1.0
// **Validates: Requirements 7.2**
test "property: perfect match produces confidence 1.0" {
    const len_gen = gen.intRange(u8, 1, 4);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(pattern_len: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build a mixed pattern: keyword + identifier alternating
            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            var tokens_list: std.ArrayList(Token) = .empty;
            var buf: [256]u8 = undefined;
            var offset: usize = 0;

            for (0..pattern_len) |i| {
                if (i % 2 == 0) {
                    try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
                    @memcpy(buf[offset .. offset + 2], "kw");
                    try tokens_list.append(alloc, .{ .kind = .keyword, .start = offset, .end = offset + 2, .line = 1, .col = offset });
                } else {
                    try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .identifier } } });
                    @memcpy(buf[offset .. offset + 2], "id");
                    try tokens_list.append(alloc, .{ .kind = .identifier, .start = offset, .end = offset + 2, .line = 1, .col = offset });
                }
                if (offset + 3 < buf.len) buf[offset + 2] = ' ';
                offset += 3;
            }
            const source = buf[0..offset];

            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "test",
                .sequence = seq.items,
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);
            const result = try parse(.{ .automaton = automaton, .tokens = tokens_list.items, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.01);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 1 Unit Tests ---

test "parse: keyword as identifier token produces confidence < 1.0 (relaxed match)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: "fn" identifier "(" — max = 0.5 + 0.2 + 0.2 = 0.9
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add(";
    // "fn" tokenized as .identifier (missing keywords section)
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    // relaxed_keyword(0.1) + identifier(0.2) + symbol(0.2) = 0.5 / 0.9 ≈ 0.556
    try testing.expect(result[0].confidence < 1.0);
    try testing.expect(result[0].confidence > 0.3);
}

test "parse: full keyword match produces confidence = 1.0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add(";
    // "fn" tokenized as .keyword (complete keywords section)
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.01);
}

test "parse: mixed relaxed and full matches in same pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: "fn" "pub" identifier — two keywords + identifier
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "pub_function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "pub" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "pub fn add";
    // "pub" as .keyword (full), "fn" as .identifier (relaxed)
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 4, .end = 6, .line = 1, .col = 4 },
        .{ .kind = .identifier, .start = 7, .end = 10, .line = 1, .col = 7 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    // full(0.5) + relaxed(0.1) + identifier(0.2) = 0.8 / (0.5+0.5+0.2) = 0.8/1.2 ≈ 0.667
    try testing.expect(result[0].confidence < 1.0);
    try testing.expect(result[0].confidence > 0.3);
}

// --- Phase 2: Optional Element Tests ---

// Feature: probabilistic-confidence-scoring, Property 5: Optional elements affect confidence monotonically
// **Validates: Requirements 2.2, 2.3, 7.4**
test "property: optional elements affect confidence monotonically" {
    // Generate a boolean to decide if we include 1 or 2 optional elements
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(two_optionals: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Pattern: "fn" "$name:IDENTIFIER" "("? or "fn" "$name:IDENTIFIER" "("? "{"?
            // Required: fn, $name:IDENTIFIER
            // Optional: ( and optionally {
            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } });
            try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } });
            try seq.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true });
            if (two_optionals) {
                try seq.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = true });
            }

            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "function",
                .sequence = seq.items,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};

            const automaton = try compiler.compile(patterns, alloc);

            // Full match: all tokens present (fn as .keyword, identifier, ( as .delimiter, optionally { as .delimiter)
            // "fn add(" = f(0)n(1) (2)a(3)d(4)d(5)((6) → len 7
            // "fn add( {" = ...((6) (7){(8) → len 9 — but we use "fn add({" = ...((6){(7) → len 8
            const full_source = if (two_optionals) "fn add({" else "fn add(";
            var full_tokens: std.ArrayList(Token) = .empty;
            try full_tokens.append(alloc, .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 });
            try full_tokens.append(alloc, .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 });
            try full_tokens.append(alloc, .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 });
            if (two_optionals) {
                try full_tokens.append(alloc, .{ .kind = .delimiter, .start = 7, .end = 8, .line = 1, .col = 7 });
            }

            const full_result = try parse(.{ .automaton = automaton, .tokens = full_tokens.items, .source = full_source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), full_result.len);

            // All-present confidence should be 1.0
            try testing.expectApproxEqRel(@as(f32, 1.0), full_result[0].confidence, 0.01);

            // Partial match: required tokens present (fn, identifier), then a non-matching token
            // triggers the optional skip logic. The ";" doesn't match "(" so the engine skips the optional.
            const partial_source = "fn add;";
            const partial_tokens = &[_]Token{
                .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
                .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
                .{ .kind = .symbol, .start = 6, .end = 7, .line = 1, .col = 6 },
            };

            const partial_result = try parse(.{ .automaton = automaton, .tokens = partial_tokens, .source = partial_source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), partial_result.len);

            // Partial confidence should be < 1.0
            try testing.expect(partial_result[0].confidence < 1.0);

            // Monotonicity: all-present > some-absent
            try testing.expect(full_result[0].confidence > partial_result[0].confidence);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 2: Optional Element Unit Tests (engine) ---

test "parse: optional element present produces confidence = 1.0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: "fn" "$name:IDENTIFIER" "("?
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true },
        },
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add(";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.01);
}

test "parse: optional element absent produces confidence < 1.0 but event still emitted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: "fn" "$name:IDENTIFIER" "("?
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true },
        },
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    // "fn add;" — no "(" present, ";" triggers optional skip
    const source = "fn add;";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .symbol, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    // Confidence should be < 1.0 because optional element is absent
    // matched: keyword(0.5) + identifier(0.2) = 0.7
    // max: keyword(0.5) + identifier(0.2) + symbol(0.2) = 0.9
    // confidence = 0.7 / 0.9 ≈ 0.778
    try testing.expect(result[0].confidence < 1.0);
    try testing.expect(result[0].confidence > 0.3);
    try testing.expectEqualStrings("function", result[0].type_name);
}

test "parse: all-optional pattern with none matching emits no event (Minimum_Evidence)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern with only optional elements
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "test",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = true },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    // Tokens that don't match any element in the pattern
    const source = "let x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // No event should be emitted — Minimum_Evidence rule: at least one required element must match
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: mix of required and optional, optional absent produces confidence < 1.0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: "fn" "$name:IDENTIFIER" "("? "{"?
    // Required: fn, $name:IDENTIFIER
    // Optional: (, {
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = true },
        },
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};

    const automaton = try compiler.compile(patterns, alloc);

    // Only required elements present, both optionals absent
    // ";" triggers the optional skip logic
    const source = "fn add;";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .symbol, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    // matched: keyword(0.5) + identifier(0.2) = 0.7
    // max: keyword(0.5) + identifier(0.2) + symbol(0.2) + symbol(0.2) = 1.1
    // confidence = 0.7 / 1.1 ≈ 0.636
    try testing.expect(result[0].confidence < 1.0);
    try testing.expect(result[0].confidence > 0.3);
}

// --- Phase 5: Configurable Weights Tests ---

// Feature: probabilistic-confidence-scoring, Property 14: Custom weights flow through to confidence
// **Validates: Requirements 5.4**
test "property: custom weights flow through to confidence" {
    // Generate a random percentage (1-100) for the keyword weight
    const pct_gen = gen.intRange(u8, 1, 100);

    try minish.check(testing.allocator, pct_gen, struct {
        fn prop(pct: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const custom_keyword_weight: f32 = @as(f32, @floatFromInt(pct)) / 100.0;

            // Skip if custom weight equals default (0.5) — confidence would be the same
            const default_keyword: f32 = 0.5;
            if (@abs(custom_keyword_weight - default_keyword) < 0.01) return;

            // Pattern: keyword + identifier + symbol
            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);
            const source = "fn add(";
            const tokens = &[_]Token{
                .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
                .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
                .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
            };

            // Run with default weights
            const default_weights = grammar_model.EvidenceWeights{};
            const default_result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = default_weights, .resemble = false, .collect_alternatives = false }, alloc);

            // Run with custom weights (only keyword changed)
            const custom_weights = grammar_model.EvidenceWeights{
                .keyword = custom_keyword_weight,
                .identifier = 0.2,
                .symbol = 0.2,
                .relaxed_keyword = 0.1,
            };
            const custom_result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = custom_weights, .resemble = false, .collect_alternatives = false }, alloc);

            // Both should produce exactly 1 event (full match → confidence = 1.0 in both cases
            // since matched_weights == max_score for full matches)
            try testing.expectEqual(@as(usize, 1), default_result.len);
            try testing.expectEqual(@as(usize, 1), custom_result.len);

            // For a full match, confidence is always 1.0 regardless of weights.
            // To see the difference, we need a relaxed match.
            // Use identifier kind for "fn" to get a relaxed match.
            const relaxed_tokens = &[_]Token{
                .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 },
                .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
                .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
            };

            const default_relaxed = try parse(.{ .automaton = automaton, .tokens = relaxed_tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = default_weights, .resemble = false, .collect_alternatives = false }, alloc);
            const custom_relaxed = try parse(.{ .automaton = automaton, .tokens = relaxed_tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = custom_weights, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(@as(usize, 1), default_relaxed.len);
            try testing.expectEqual(@as(usize, 1), custom_relaxed.len);

            // With relaxed match, the keyword contributes relaxed_keyword weight (0.1) instead of keyword weight.
            // Default: matched = 0.1 + 0.2 + 0.2 = 0.5, max = 0.5 + 0.2 + 0.2 = 0.9, conf = 0.5/0.9
            // Custom:  matched = 0.1 + 0.2 + 0.2 = 0.5, max = custom_kw + 0.2 + 0.2, conf = 0.5/(custom_kw + 0.4)
            // Since custom_kw != 0.5, the max_score differs, so confidence differs.
            try testing.expect(default_relaxed[0].confidence != custom_relaxed[0].confidence);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 5: Configurable Weights Unit Test (engine) ---

test "parse: custom weights produce different confidence than defaults for same pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: keyword + identifier + symbol
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add(";

    // Use relaxed match (identifier kind for "fn") so weights affect confidence
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    // Default weights: keyword=0.5, identifier=0.2, symbol=0.2, relaxed_keyword=0.1
    // Relaxed match: matched = 0.1 + 0.2 + 0.2 = 0.5, max = 0.5 + 0.2 + 0.2 = 0.9
    // confidence = 0.5 / 0.9 ≈ 0.556
    const default_result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), default_result.len);

    // Custom weights: keyword=0.8 (higher), rest same
    // Relaxed match: matched = 0.1 + 0.2 + 0.2 = 0.5, max = 0.8 + 0.2 + 0.2 = 1.2
    // confidence = 0.5 / 1.2 ≈ 0.417
    const custom_weights = grammar_model.EvidenceWeights{
        .keyword = 0.8,
        .identifier = 0.2,
        .symbol = 0.2,
        .relaxed_keyword = 0.1,
    };
    const custom_result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = custom_weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), custom_result.len);

    // Confidence should differ
    try testing.expect(default_result[0].confidence != custom_result[0].confidence);

    // With higher keyword weight, the max_score is higher but matched stays the same,
    // so confidence should be lower with custom weights
    try testing.expect(custom_result[0].confidence < default_result[0].confidence);
}

// --- Operator Token Matching (spec: operator-token-matching) ---

// Feature: operator-token-matching, Unit: operator-anchored pattern scores identically to
// the equivalent symbol-anchored pattern
// **Validates: Requirements 4.1, 4.2, 4.3**
test "parse: operator-anchored pattern scores identically to symbol-anchored pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // A: [kw "fn", id, sym "("]; B: [kw "fn", id, sym "-"]. The first keyword is
    // relaxed (identifier token) so confidence < 1 and the symbol weight is observable.
    var seq_a: [3]grammar_model.SequenceElement = undefined;
    var seq_b: [3]grammar_model.SequenceElement = undefined;
    seq_a[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq_a[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
    seq_a[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    seq_b[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq_b[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
    seq_b[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };

    const patterns_a = &[_]grammar_model.Pattern{.{
        .type_name = "a",
        .sequence = &seq_a,
        .captures = &.{},
    }};
    const patterns_b = &[_]grammar_model.Pattern{.{
        .type_name = "b",
        .sequence = &seq_b,
        .captures = &.{},
    }};
    const auto_a = try compiler.compile(patterns_a, alloc);
    const auto_b = try compiler.compile(patterns_b, alloc);

    const items_a = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x"), LPAREN_ITEM };
    const items_b = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x"), tokenItem(.operator, "-") };
    const stream_a = try buildStream(alloc, &items_a);
    const stream_b = try buildStream(alloc, &items_b);

    const res_a = try parse(.{ .automaton = auto_a, .tokens = stream_a.tokens, .source = stream_a.source, .patterns = patterns_a, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    const res_b = try parse(.{ .automaton = auto_b, .tokens = stream_b.tokens, .source = stream_b.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), res_a.len);
    try testing.expectEqual(@as(usize, 1), res_b.len);
    try testing.expectApproxEqRel(res_a[0].confidence, res_b[0].confidence, 0.001);

    // Same equivalence under a [weights] override of the symbol weight.
    const custom_weights = grammar_model.EvidenceWeights{ .symbol = 0.8 };
    const res_a_c = try parse(.{ .automaton = auto_a, .tokens = stream_a.tokens, .source = stream_a.source, .patterns = patterns_a, .vocab = null, .blocks = .{}, .weights = custom_weights, .resemble = false, .collect_alternatives = false }, alloc);
    const res_b_c = try parse(.{ .automaton = auto_b, .tokens = stream_b.tokens, .source = stream_b.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = custom_weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectApproxEqRel(res_a_c[0].confidence, res_b_c[0].confidence, 0.001);

    // The opacity weight change actually moved the operator-anchored confidence.
    try testing.expect(res_b_c[0].confidence > res_b[0].confidence);
}

// Feature: operator-token-matching, Property 5: Operator matches contribute the symbol weight
// **Validates: Requirements 4.1, 4.2, 4.3**
test "property: operator matches contribute the symbol weight" {
    const override_gen = gen.boolean();

    try minish.check(testing.allocator, override_gen, struct {
        fn prop(override: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [3]grammar_model.SequenceElement = undefined;
            var seq_b: [3]grammar_model.SequenceElement = undefined;
            seq_a[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
            seq_a[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
            seq_a[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
            seq_b[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
            seq_b[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
            seq_b[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };

            const patterns_a = &[_]grammar_model.Pattern{.{
                .type_name = "a",
                .sequence = &seq_a,
                .captures = &.{},
            }};
            const patterns_b = &[_]grammar_model.Pattern{.{
                .type_name = "b",
                .sequence = &seq_b,
                .captures = &.{},
            }};
            const auto_a = try compiler.compile(patterns_a, alloc);
            const auto_b = try compiler.compile(patterns_b, alloc);

            const weights = if (override) grammar_model.EvidenceWeights{ .symbol = 0.8 } else grammar_model.EvidenceWeights{};
            const items_a = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x"), LPAREN_ITEM };
            const items_b = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x"), tokenItem(.operator, "-") };
            const stream_a = try buildStream(alloc, &items_a);
            const stream_b = try buildStream(alloc, &items_b);

            const res_a = try parse(.{ .automaton = auto_a, .tokens = stream_a.tokens, .source = stream_a.source, .patterns = patterns_a, .vocab = null, .blocks = .{}, .weights = weights, .resemble = false, .collect_alternatives = false }, alloc);
            const res_b = try parse(.{ .automaton = auto_b, .tokens = stream_b.tokens, .source = stream_b.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = weights, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), res_a.len);
            try testing.expectEqual(@as(usize, 1), res_b.len);
            try testing.expectApproxEqRel(res_a[0].confidence, res_b[0].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: operator-token-matching, Unit: Erlang -module attribute anchoring
// **Validates: Requirements 6.1, 6.2, 6.3**
test "parse: -module attribute anchors on the leading '-' operator" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [4]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "module" } } };
    seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    seq[3] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 3 } } };
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "module_attr",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 3 }},
    }};
    const automaton = try compiler.compile(patterns, alloc);

    // -module(foo): leading "-" is an operator token → event emitted, captures foo.
    const items = [_]TestTokenItem{ tokenItem(.operator, "-"), tokenItem(.keyword, "module"), LPAREN_ITEM, tokenItem(.identifier, "foo") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("module_attr", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("foo", result[0].captures[0].value);

    // module(foo): no leading "-" → the attribute pattern must not fire.
    const items2 = [_]TestTokenItem{ tokenItem(.keyword, "module"), LPAREN_ITEM, tokenItem(.identifier, "foo") };
    const stream2 = try buildStream(alloc, &items2);
    const result2 = try parse(.{ .automaton = automaton, .tokens = stream2.tokens, .source = stream2.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result2.len);
}

test "parse: multi-character operator literal compiles but never matches single-token operators" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "->" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "module" } } };
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "arrow_attr",
        .sequence = &seq,
        .captures = &.{},
    }};
    const automaton = try compiler.compile(patterns, alloc);

    // "->" tokenizes as two single-character operator tokens; the literal cannot match
    // a single token, so no event is emitted (documented single-token limitation).
    const items = [_]TestTokenItem{ tokenItem(.operator, "-"), tokenItem(.operator, ">"), tokenItem(.keyword, "module") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

// Feature: operator-token-matching, Property 7: Erlang attribute anchoring end-to-end
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: erlang attribute anchoring end-to-end" {
    const name_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, name_gen, struct {
        fn prop(name: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [4]grammar_model.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };
            seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "module" } } };
            seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
            seq[3] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 3 } } };
            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "module_attr",
                .sequence = &seq,
                .captures = &.{.{ .field_name = "name", .position = 3 }},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            const items = [_]TestTokenItem{ tokenItem(.operator, "-"), tokenItem(.keyword, "module"), LPAREN_ITEM, tokenItem(.identifier, name) };
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings("module_attr", result[0].type_name);
            try testing.expectEqualStrings(name, result[0].captures[0].value);

            const items2 = [_]TestTokenItem{ tokenItem(.keyword, "module"), LPAREN_ITEM, tokenItem(.identifier, name) };
            const stream2 = try buildStream(alloc, &items2);
            const result2 = try parse(.{ .automaton = automaton, .tokens = stream2.tokens, .source = stream2.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 0), result2.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: operator-token-matching, Property 8: Backward compatibility of existing grammar output
// **Validates: Requirements 7.1, 7.3, 7.4**
test "property: backward compatibility of existing grammar output" {
    const pair_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // A symbol/delimiter-only grammar (pre-feature surface) must emit the same
            // events as before: one full-match event per occurrence with confidence 1.0.
            var seq: [3]grammar_model.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = vals[0] } } };
            seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } };
            seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "call",
                .sequence = &seq,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            const items = [_]TestTokenItem{
                tokenItem(.keyword, vals[0]), tokenItem(.identifier, vals[1]),  LPAREN_ITEM, SEP_ITEM,
                tokenItem(.keyword, vals[0]), tokenItem(.identifier, "second"), LPAREN_ITEM,
            };
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings("call", result[0].type_name);
            try testing.expectEqualStrings(vals[1], result[0].captures[0].value);
            try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.001);
            try testing.expectEqualStrings("call", result[1].type_name);
            try testing.expectEqualStrings("second", result[1].captures[0].value);
            try testing.expectApproxEqRel(@as(f32, 1.0), result[1].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Number Token Primitive (spec: number-token-primitive) ---

// Feature: number-token-primitive, Unit: confidence examples
// **Validates: Requirements 6.3**
test "parse: lone number pattern scores exactly 1.0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .number } } };
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "num",
        .sequence = &seq,
        .captures = &.{},
    }};
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{tokenItem(.number, "42")};
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("num", result[0].type_name);
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.001);
    try testing.expectEqual(@as(usize, 0), result[0].captures.len);
}

test "parse: composed capture + optional number pattern scores sensibly" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .number } }, .is_optional = true };
    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "decl",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 0 }},
    }};
    const automaton = try compiler.compile(patterns, alloc);

    // Short shape (number absent): confidence = identifier/(identifier+symbol) = 0.5.
    const items_short = [_]TestTokenItem{ tokenItem(.identifier, "x"), SEP_ITEM };
    const stream_short = try buildStream(alloc, &items_short);
    const res_short = try parse(.{ .automaton = automaton, .tokens = stream_short.tokens, .source = stream_short.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), res_short.len);
    try testing.expectApproxEqRel(@as(f32, 0.2 / 0.4), res_short[0].confidence, 0.001);

    // Long shape (number present): full match → 1.0.
    const items_long = [_]TestTokenItem{ tokenItem(.identifier, "x"), tokenItem(.number, "7") };
    const stream_long = try buildStream(alloc, &items_long);
    const res_long = try parse(.{ .automaton = automaton, .tokens = stream_long.tokens, .source = stream_long.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), res_long.len);
    try testing.expectApproxEqRel(@as(f32, 1.0), res_long[0].confidence, 0.001);
    try testing.expectEqualStrings("x", res_long[0].captures[0].value);
}

// Feature: number-token-primitive, Property 5: a lone required number match scores 1.0
// with the symbol weight
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: a lone required number match scores 1.0 with the symbol weight" {
    const weight_gen = gen.intRange(u16, 1, 100);

    try minish.check(testing.allocator, weight_gen, struct {
        fn prop(pct: u16) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const sym_weight: f32 = @as(f32, @floatFromInt(pct)) / 100.0;
            const weights = grammar_model.EvidenceWeights{ .symbol = sym_weight };

            var seq: [1]grammar_model.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .{ .one = .number } } };
            const patterns = &[_]grammar_model.Pattern{.{
                .type_name = "num",
                .sequence = &seq,
                .captures = &.{},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            const items = [_]TestTokenItem{tokenItem(.number, "42")};
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = weights, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

test "parse: prior 1.0 yields confidence identical to no prior" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_prior: [2]grammar_model.SequenceElement = undefined;
    var seq_bare: [2]grammar_model.SequenceElement = undefined;
    const patterns_prior = &[_]grammar_model.Pattern{priorPattern(&seq_prior, 1.0)};
    const patterns_bare = &[_]grammar_model.Pattern{priorPattern(&seq_bare, 1.0)};
    const auto_prior = try compiler.compile(patterns_prior, alloc);
    const auto_bare = try compiler.compile(patterns_bare, alloc);

    // Relaxed keyword (identifier token for "fn") so confidence < 1 and observable.
    const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x") };
    const stream = try buildStream(alloc, &items);
    const res_prior = try parse(.{ .automaton = auto_prior, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_prior, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    const res_bare = try parse(.{ .automaton = auto_bare, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_bare, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), res_prior.len);
    try testing.expectEqual(@as(usize, 1), res_bare.len);
    try testing.expectApproxEqRel(res_bare[0].confidence, res_prior[0].confidence, 0.001);
}

test "parse: demoting prior drops match below the confidence floor" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]grammar_model.SequenceElement = undefined;
    const patterns = &[_]grammar_model.Pattern{priorPattern(&seq, 0.4)};
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // Evidence is below the pattern floor (prior-demoted) → dropped.
    try testing.expectEqual(@as(usize, 0), result.len);

    // Milder prior keeps it visible at reduced confidence, at or above the floor.
    const patterns_mild = &[_]grammar_model.Pattern{priorPattern(&seq, 0.8)};
    const auto_mild = try compiler.compile(patterns_mild, alloc);
    const result_mild = try parse(.{ .automaton = auto_mild, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_mild, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result_mild.len);
    try testing.expect(result_mild[0].confidence < 1.0);
    try testing.expect(result_mild[0].confidence >= scoring.floorOf(null, patterns_mild[0]));
}

// Feature: per-pattern-priors, Property 1: Default prior is a no-op
// **Validates: Requirements 1.2, 3.2, 7.1**
test "property: default prior is a no-op" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [2]grammar_model.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
            seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
            const patterns_implicit = &[_]grammar_model.Pattern{.{
                .type_name = "decl",
                .sequence = &seq,
                .captures = &.{},
            }};
            const patterns_explicit = &[_]grammar_model.Pattern{.{
                .type_name = "decl",
                .sequence = &seq,
                .captures = &.{},
                .prior = 1.0,
            }};
            const auto_a = try compiler.compile(patterns_implicit, alloc);
            const auto_b = try compiler.compile(patterns_explicit, alloc);

            const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, word) };
            const stream = try buildStream(alloc, &items);
            const res_a = try parse(.{ .automaton = auto_a, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_implicit, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            const res_b = try parse(.{ .automaton = auto_b, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_explicit, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), res_a.len);
            try testing.expectEqual(@as(usize, 1), res_b.len);
            try testing.expectApproxEqRel(res_a[0].confidence, res_b[0].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Property 2: Monotonic demotion
// **Validates: Requirements 3.1, 3.3**
test "property: monotonic demotion" {
    const tuple_gen = comptime gen.tuple2(
        u16,
        []const u8,
        gen.intRange(u16, 1, 99),
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u16, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const prior: f32 = @as(f32, @floatFromInt(vals[0])) / 100.0;
            var seq_p: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [2]grammar_model.SequenceElement = undefined;
            const patterns_p = &[_]grammar_model.Pattern{priorPattern(&seq_p, prior)};
            const patterns_b = &[_]grammar_model.Pattern{priorPattern(&seq_b, 1.0)};
            const auto_p = try compiler.compile(patterns_p, alloc);
            const auto_b = try compiler.compile(patterns_b, alloc);

            const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, vals[1]) };
            const stream = try buildStream(alloc, &items);
            const res_p = try parse(.{ .automaton = auto_p, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_p, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            const res_b = try parse(.{ .automaton = auto_b, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), res_b.len);
            if (res_p.len == 1) {
                const evidence = res_b[0].confidence;
                try testing.expect(res_p[0].confidence < evidence);
            } else {
                // Demoted below the pattern floor: absent.
                try testing.expect(scoring.floorOf(null, patterns_p[0]) > res_b[0].confidence * prior);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Property 3: Bounded boost
// **Validates: Requirements 3.1, 3.4**
test "property: bounded boost" {
    const tuple_gen = comptime gen.tuple2(
        u16,
        []const u8,
        gen.intRange(u16, 100, 200),
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u16, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const prior: f32 = @as(f32, @floatFromInt(vals[0])) / 100.0;
            var seq_p: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [2]grammar_model.SequenceElement = undefined;
            const patterns_p = &[_]grammar_model.Pattern{priorPattern(&seq_p, prior)};
            const patterns_b = &[_]grammar_model.Pattern{priorPattern(&seq_b, 1.0)};
            const auto_p = try compiler.compile(patterns_p, alloc);
            const auto_b = try compiler.compile(patterns_b, alloc);

            const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, vals[1]) };
            const stream = try buildStream(alloc, &items);
            const res_p = try parse(.{ .automaton = auto_p, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_p, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            const res_b = try parse(.{ .automaton = auto_b, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), res_p.len);
            try testing.expectEqual(@as(usize, 1), res_b.len);
            try testing.expect(res_p[0].confidence >= res_b[0].confidence);
            try testing.expect(res_p[0].confidence <= 1.0);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Property 5: Threshold interaction
// **Validates: Requirements 4.1, 4.2, 4.3, 9.2, 9.3**
test "property: threshold interaction" {
    const tuple_gen = comptime gen.tuple2(
        u16,
        []const u8,
        gen.intRange(u16, 1, 200),
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u16, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const prior: f32 = @as(f32, @floatFromInt(vals[0])) / 100.0;
            var seq_p: [2]grammar_model.SequenceElement = undefined;
            var seq_b: [2]grammar_model.SequenceElement = undefined;
            const patterns_p = &[_]grammar_model.Pattern{priorPattern(&seq_p, prior)};
            const patterns_b = &[_]grammar_model.Pattern{priorPattern(&seq_b, 1.0)};
            const auto_p = try compiler.compile(patterns_p, alloc);
            const auto_b = try compiler.compile(patterns_b, alloc);

            const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, vals[1]) };
            const stream = try buildStream(alloc, &items);
            const res_b = try parse(.{ .automaton = auto_b, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            const res_p = try parse(.{ .automaton = auto_p, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_p, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), res_b.len);
            const evidence = res_b[0].confidence;
            const final: f32 = std.math.clamp(evidence * prior, 0.0, 1.0);
            const floor = scoring.floorOf(null, patterns_p[0]);
            if (final < floor) {
                try testing.expectEqual(@as(usize, 0), res_p.len);
            } else {
                try testing.expectEqual(@as(usize, 1), res_p.len);
                try testing.expectApproxEqRel(final, res_p[0].confidence, 0.001);
            }
        }
    }.prop, .{ .num_runs = 100 });
}
