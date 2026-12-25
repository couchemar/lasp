const std = @import("std");
const testing = std.testing;
const compiler = @import("../grammar/compiler.zig");
const engine = @import("engine.zig");
const events_mod = @import("events.zig");
const loader = @import("../grammar/loader.zig");
const presetComments = @import("../grammar/preset_comments_test_helpers.zig").presetComments;
const scan_index = @import("scan_index.zig");
const scan_ref = @import("scan_reference_test_helpers.zig");
const ta = @import("../grammar/toml_access.zig");
const tokenizer = @import("tokenizer.zig");
const tv = @import("../grammar/token_vocab.zig");

fn presetTokens(a: std.mem.Allocator, source: []const u8, kt: ?[]const []const u8, comments: loader.CommentConfig) ![]tokenizer.Token {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(aa, &diag));
    const toks = try tv.tokenize(source, &preset, kt, comments, aa, null);
    return a.dupe(tokenizer.Token, toks);
}

const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;
const Automaton = compiler.Automaton;
const CaptureValue = compiler.CaptureValue;
const MatchQuality = compiler.MatchQuality;
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const TokenMatcher = loader.TokenMatcher;
const parse = engine.parse;
const referenceLine = engine.referenceLine;
const referenceSearchFrom = engine.referenceSearchFrom;
const LookbackBuffer = engine.LookbackBuffer;
const BlockStack = engine.BlockStack;
const CandidateEvent = engine.CandidateEvent;
const ScanStats = engine.ScanStats;
const originAt = engine.originAt;
const computeMaxConstraintDepth = engine.computeMaxConstraintDepth;
const balancedScan = scan_ref.balancedScan;
const countRegionScan = scan_ref.countRegionScan;
const terminatorScan = scan_ref.terminatorScan;
const computeExtent = scan_ref.computeExtent;
const MatchOrigin = engine.MatchOrigin;
const BufferEnv = engine.BufferEnv;
const scanStartIndex = engine.scanStartIndex;
const regionTokenRange = engine.regionTokenRange;
const selectBestCandidate = engine.selectBestCandidate;
const spanScan = engine.spanScan;
const ParseConfig = engine.ParseConfig;
const ParseState = engine.ParseState;
const evaluateConstraints = engine.evaluateConstraints;
const MatchView = engine.MatchView;
const TokenRange = engine.TokenRange;
const candidateRanksAhead = engine.candidateRanksAhead;
const parseImpl = engine.parseImpl;
const tailAfter = engine.tailAfter;
const bufferCandidateWithMinEvidence = engine.bufferCandidateWithMinEvidence;
const bufferCandidate = engine.bufferCandidate;
const saturateU16 = engine.saturateU16;

test "parse: single pattern match emits event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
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
    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 7), result[0].end);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("name", result[0].captures[0].field_name);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
    try testing.expect(result[0].confidence > 0.3);
}

test "parse: identifier_literal matching pattern emits event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "test_literal",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "Config(";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 6, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("test_literal", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 7), result[0].end);
    try testing.expect(result[0].confidence > 0.3);
}

test "parse: no matching pattern emits nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "let x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: skip tokens between structural tokens" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    // "fn\n  add" — newline and indent between fn and add
    const source = "fn\n  add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .newline, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .indent, .start = 3, .end = 5, .line = 2, .col = 0 },
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 2, .col = 2 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("function", result[0].type_name);
}

test "parse: confidence computation for known tokens" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: keyword + identifier + symbol → max = 0.5 + 0.2 + 0.2 = 0.9
    const patterns = &[_]loader.Pattern{.{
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

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    // All tokens matched their expected kinds, so confidence = 1.0
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.01);
}

// --- configurable-token-kinds engine tests ---

test "parse: custom-kind matcher matches by kind id and captures text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "call",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .id = 0 }, .capture = .{ .field_name = "callee", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            .{ .matcher = .{ .kind = .{ .id = 0 }, .capture = .{ .field_name = "arg", .position = 2 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = ")" } } },
        },
        .captures = &.{
            .{ .field_name = "callee", .position = 0 },
            .{ .field_name = "arg", .position = 2 },
        },
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "foo(bar)";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0, .kind_id = 0 },
        .{ .kind = .symbol, .start = 3, .end = 4, .line = 1, .col = 3, .kind_id = 1 },
        .{ .kind = .identifier, .start = 4, .end = 7, .line = 1, .col = 4, .kind_id = 0 },
        .{ .kind = .symbol, .start = 7, .end = 8, .line = 1, .col = 7, .kind_id = 1 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("call", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 8), result[0].end);
    try testing.expectEqual(@as(usize, 2), result[0].captures.len);
    try testing.expectEqualStrings("callee", result[0].captures[0].field_name);
    try testing.expectEqualStrings("foo", result[0].captures[0].value);
    try testing.expectEqualStrings("arg", result[0].captures[1].field_name);
    try testing.expectEqualStrings("bar", result[0].captures[1].value);
}

test "parse: end-to-end [tokens] grammar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["ident", "(", "$a:ident", ")"]
        \\
        \\[tokens]
        \\ident =  { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\punct = { choice = [{ text = "(" }, { text = ")" }] }
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = try tv.tokenize("foo(bar)", &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = "foo(bar)", .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("call", result[0].type_name);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("bar", result[0].captures[0].value);
}

test "parse: custom-kind matcher rejects other vocabulary kinds" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "word",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .id = 0 } } },
            .{ .matcher = .{ .kind = .{ .id = 1 } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "ab12";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0, .kind_id = 0 },
        .{ .kind = .number, .start = 2, .end = 4, .line = 1, .col = 2, .kind_id = 1 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("word", result[0].type_name);
}

// --- grammar-projected-resemblance engine tests ---

test "parse: --resemble surfaces number resemblance alternative for hex-like token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "literal"
        \\sequence = ["hexlit"]
        \\
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number"]
        \\
        \\[tokens]
        \\hexlit = { choice = [{ text = "0x01" }, { text = "0b10" }] }
        \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "0x01 0b10 42";
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);
    try testing.expectEqual(@as(usize, 3), result.len);

    // Hex/bin literals (grammar-matched) carry an advisory `number` resemblance
    // alternative with a membership score below 1.0.
    const hex_ev = result[0];
    try testing.expectEqualStrings("literal", hex_ev.type_name);
    try testing.expectEqual(@as(usize, 1), hex_ev.alternatives.len);
    var saw_number_resemblance = false;
    for (hex_ev.alternatives) |alt| {
        if (std.mem.eql(u8, alt.type_name, "number") and alt.source == .resemblance) {
            saw_number_resemblance = true;
            try testing.expect(alt.confidence < 1.0);
        }
    }
    try testing.expect(saw_number_resemblance);

    // "42" is an exact number token and the `num` pattern licenses a primary;
    // the winner stays the grammar `num` event, and the number match also
    // appears as a full-membership resemblance alternative.
    const num_ev = result[2];
    try testing.expectEqualStrings("num", num_ev.type_name);
    var saw_exact_number = false;
    for (num_ev.alternatives) |alt| {
        if (std.mem.eql(u8, alt.type_name, "number") and alt.source == .resemblance and alt.confidence == 1.0) {
            saw_exact_number = true;
        }
    }
    try testing.expect(saw_exact_number);
}

test "parse: --resemble never changes the winner or adds unlicensed primaries" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "literal"
        \\sequence = ["hexlit"]
        \\
        \\[tokens]
        \\hexlit = { choice = [{ text = "0x01" }] }
        \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "0x01";
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

    const off = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    const on = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);

    // Same primary event.
    try testing.expectEqual(off.len, on.len);
    try testing.expectEqualStrings(off[0].type_name, on[0].type_name);
    try testing.expectEqual(off[0].start, on[0].start);
    try testing.expectEqual(off[0].end, on[0].end);
    try testing.expectApproxEqRel(off[0].confidence, on[0].confidence, 0.001);
    // Resemblance only adds alternatives.
    try testing.expectEqual(@as(usize, 0), off[0].alternatives.len);
    try testing.expect(on[0].alternatives.len > 0);
}

test "parse: resemblance requires a char-class axis" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident"]
        \\
        \\[tokens]
        \\ident =  { match = [{ one_of = "a-z" }, { zero_or_more = "a-z" }] }
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "abc";
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(usize, 1), result[0].alternatives.len);
    try testing.expect(result[0].alternatives[0].source == .resemblance);
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].alternatives[0].confidence, 0.001);
}

// Feature: grammar-projected-resemblance, Property 5/6/8/10
// P5: resemblance confidence == membership score, never exceeds 1.0, and a
//      resemblance candidate is never the winner when a grammar candidate exists.
// P6: the set of primary event types under --resemble equals the flag-off set.
// P8: output is a deterministic function of bytes+grammar under the flag.
// P10: the augmentation is single-pass and bounded by the token count.
test "property: resemblance bounded, no fabricated structure, deterministic, linear" {
    const source_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .custom, .custom_chars = "0123456789abcdefx " });

    try minish.check(testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const grammar_source =
                \\[[patterns]]
                \\type = "t"
                \\sequence = ["hex", "hex"]
                \\
                \\[tokens]
                \\hex =  { match = [{ one_of = "0-9a-fA-FxX" }, { zero_or_more = "0-9a-fA-FxX" }] }
                \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
            ;
            const grammar = try loader.parseGrammar(grammar_source, alloc);
            const automaton = try compiler.compile(grammar.patterns, alloc);
            const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);

            const off = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
            const on1 = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);
            const on2 = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = true, .collect_alternatives = true }, alloc);

            // P8: determinism under the flag.
            try testing.expectEqual(on1.len, on2.len);
            for (on1, on2) |a, b| {
                try testing.expectEqualStrings(a.type_name, b.type_name);
                try testing.expectEqual(a.start, b.start);
                try testing.expectEqual(a.end, b.end);
            }

            // P6: identical primary structure vs flag-off.
            try testing.expectEqual(off.len, on1.len);
            for (off, on1) |a, b| {
                try testing.expectEqualStrings(a.type_name, b.type_name);
                try testing.expectEqual(a.start, b.start);
                try testing.expectEqual(a.end, b.end);
                try testing.expectApproxEqRel(a.confidence, b.confidence, 0.001);
            }

            // P5/P10: alternatives are resemblance-sourced, bounded, and at most
            // one per overlapping token (so ≤ token count overall).
            var total_alts: usize = 0;
            for (on1) |ev| {
                for (ev.alternatives) |alt| {
                    try testing.expect(alt.source == .resemblance);
                    try testing.expect(alt.confidence <= 1.0);
                    total_alts += 1;
                }
            }
            try testing.expect(total_alts <= tokens.len);
        }
    }.prop, .{ .num_runs = 100 });
}

test "parse: custom-kind matcher rejects same-kind-but-wrong-id" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "only_first",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .id = 0 } } },
        },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "x";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 1 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: multiple pattern matches" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "foo( bar(";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 1, .col = 5 },
        .{ .kind = .delimiter, .start = 8, .end = 9, .line = 1, .col = 8 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("call", result[0].type_name);
    try testing.expectEqualStrings("call", result[1].type_name);
}

// --- LookbackBuffer Unit Tests ---

test "LookbackBuffer: push/contains with fewer than 4 entries" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("hello");
    lb.push("world");
    try testing.expect(lb.contains("hello"));
    try testing.expect(lb.contains("world"));
    try testing.expect(!lb.contains("missing"));
}

test "LookbackBuffer: circular overwrite after 4+ pushes" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");
    lb.push("b");
    lb.push("c");
    lb.push("d");
    // Buffer full: [a, b, c, d]
    try testing.expect(lb.contains("a"));
    lb.push("e");
    // "a" should be overwritten: [e, b, c, d]
    try testing.expect(!lb.contains("a"));
    try testing.expect(lb.contains("e"));
    try testing.expect(lb.contains("b"));
}

test "LookbackBuffer: init enforces minimum capacity of 4" {
    const lb = try LookbackBuffer.init(testing.allocator, 1);
    defer testing.allocator.free(lb.entries);
    try testing.expectEqual(@as(usize, 4), lb.capacity);

    const lb2 = try LookbackBuffer.init(testing.allocator, 0);
    defer testing.allocator.free(lb2.entries);
    try testing.expectEqual(@as(usize, 4), lb2.capacity);
}

test "LookbackBuffer: init with capacity > 4" {
    var lb = try LookbackBuffer.init(testing.allocator, 8);
    defer testing.allocator.free(lb.entries);
    try testing.expectEqual(@as(usize, 8), lb.capacity);

    // Push 8 entries — all should be retained
    lb.push("a");
    lb.push("b");
    lb.push("c");
    lb.push("d");
    lb.push("e");
    lb.push("f");
    lb.push("g");
    lb.push("h");
    try testing.expect(lb.contains("a"));
    try testing.expect(lb.contains("h"));

    // Push one more — "a" should be overwritten
    lb.push("i");
    try testing.expect(!lb.contains("a"));
    try testing.expect(lb.contains("b"));
    try testing.expect(lb.contains("i"));
}

test "LookbackBuffer: containsAny checks last window entries" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");
    lb.push("b");
    lb.push("c");
    lb.push("d");

    // Window of 2 should check last 2 entries: "c", "d"
    const values = &[_][]const u8{"a"};
    try testing.expect(!lb.containsAny(values, 2));

    const values2 = &[_][]const u8{"d"};
    try testing.expect(lb.containsAny(values2, 2));

    const values3 = &[_][]const u8{"c"};
    try testing.expect(lb.containsAny(values3, 2));

    // Window of 4 should check all entries
    try testing.expect(lb.containsAny(values, 4));
}

test "LookbackBuffer: containsAny with multiple values" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("x");
    lb.push("y");
    lb.push("z");

    const values = &[_][]const u8{ "a", "b", "y" };
    try testing.expect(lb.containsAny(values, 3));

    const values2 = &[_][]const u8{ "a", "b", "c" };
    try testing.expect(!lb.containsAny(values2, 3));
}

test "LookbackBuffer: containsAny with window larger than count" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");
    lb.push("b");

    // Window of 10 but only 2 entries — should check both
    const values = &[_][]const u8{"a"};
    try testing.expect(lb.containsAny(values, 10));
}

test "LookbackBuffer: containsAny with window of 0 matches nothing" {
    var lb = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lb.entries);
    lb.push("a");

    const values = &[_][]const u8{"a"};
    try testing.expect(!lb.containsAny(values, 0));
}

// --- BlockStack Unit Tests ---

test "BlockStack: push/pop/top basic operations" {
    var bs = BlockStack{};
    try bs.push(testing.allocator, 10);
    try bs.push(testing.allocator, 20);
    try testing.expectEqual(@as(?usize, 20), bs.top());
    bs.pop();
    try testing.expectEqual(@as(?usize, 10), bs.top());
    bs.pop();
    try testing.expectEqual(@as(?usize, null), bs.top());
    bs.deinit(testing.allocator);
}

test "BlockStack: pop on empty stack is no-op" {
    var bs = BlockStack{};
    bs.pop(); // should not crash
    try testing.expectEqual(@as(?usize, null), bs.top());
}

test "BlockStack: restoreBefore returns the top before a token and settle keeps only live nodes" {
    const a = testing.allocator;
    var bs = BlockStack{};
    defer bs.deinit(a);
    // Tokens: 0 `{`(offset 0), 1 `{`(offset 2), 2 `}`, 3 `{`(offset 6).
    try bs.push(a, 0);
    try bs.markAt(a, 0);
    try bs.push(a, 2);
    try bs.markAt(a, 1);
    bs.pop();
    try bs.markAt(a, 2);
    try bs.push(a, 6);
    try bs.markAt(a, 3);
    try testing.expectEqual(@as(?usize, 6), bs.top());
    // Rewind to token 2: the stack as it was after token 1.
    bs.restoreBefore(2);
    try testing.expectEqual(@as(?usize, 2), bs.top());
    try testing.expectEqual(@as(usize, 2), bs.nodes.items.len);
    try testing.expectEqual(@as(usize, 2), bs.marks.items.len);
    // Replaying token 2 (`}`) and settling drops the marks and the popped node.
    bs.pop();
    bs.settle();
    try testing.expectEqual(@as(?usize, 0), bs.top());
    try testing.expectEqual(@as(usize, 1), bs.nodes.items.len);
    try testing.expectEqual(@as(usize, 0), bs.marks.items.len);
}

// --- Extended Parse Unit Tests ---

test "parse: position = start at col 0 emits event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
        .position = .start,
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(usize, 0), result[0].col);
}

test "parse: position = start at col > 0 discards event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
        .captures = &.{},
        .position = .start,
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "  fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 2, .end = 4, .line = 1, .col = 2 },
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 1, .col = 5 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: block delimiters set block_start on events" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    // "{ foo(" — open brace at byte 0, then call inside block
    const source = "{ foo(";
    const tokens = &[_]Token{
        .{ .kind = .delimiter, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 2, .end = 5, .line = 1, .col = 2 },
        .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, 0), result[0].block_start);
}

test "parse: no blocks section means block_start is null" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "foo(";
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, null), result[0].block_start);
}

test "parse: unmatched close delimiter does not crash" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "call",
        .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
        .captures = &.{},
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "} foo(";
    const tokens = &[_]Token{
        .{ .kind = .delimiter, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 2, .end = 5, .line = 1, .col = 2 },
        .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
    };

    // Should not crash even with unmatched close delimiter
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, null), result[0].block_start);
}

// --- Property Tests ---

const minish = @import("minish");
const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");
const gen = minish.gen;

// Feature: phase2-grammar-automaton, Property 7: Engine pattern match correctness
test "property: engine pattern match correctness" {
    const name_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, name_gen, struct {
        fn prop(ident: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const patterns = &[_]loader.Pattern{.{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                },
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};

            const automaton = try compiler.compile(patterns, alloc);

            // Build source: "fn <ident>"
            var buf: [256]u8 = undefined;
            const source = std.fmt.bufPrint(&buf, "fn {s}", .{ident}) catch return;
            const tokens = &[_]Token{
                .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
                .{ .kind = .identifier, .start = 3, .end = 3 + ident.len, .line = 1, .col = 3 },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings("function", result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings(ident, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 8: Engine skip token transparency
test "property: engine skip token transparency" {
    // Generate number of skip tokens to insert (0-5)
    const skip_gen = gen.intRange(u8, 0, 5);

    try minish.check(testing.allocator, skip_gen, struct {
        fn prop(num_skips: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const patterns = &[_]loader.Pattern{.{
                .type_name = "function",
                .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);
            const source = "fn add";

            // Build token stream with skip tokens inserted between fn and add
            var tokens: std.ArrayList(Token) = .empty;
            try tokens.append(alloc, .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 });
            for (0..num_skips) |_| {
                try tokens.append(alloc, .{ .kind = .newline, .start = 2, .end = 3, .line = 1, .col = 2 });
            }
            try tokens.append(alloc, .{ .kind = .identifier, .start = 3, .end = 6, .line = 2, .col = 0 });

            const result = try parse(.{ .automaton = automaton, .tokens = tokens.items, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Should always match regardless of skip tokens
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings("function", result[0].type_name);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 9: Event field invariants
test "property: event field invariants" {
    const name_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alpha });

    try minish.check(testing.allocator, name_gen, struct {
        fn prop(ident: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const patterns = &[_]loader.Pattern{.{
                .type_name = "call",
                .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);
            var buf: [256]u8 = undefined;
            const source = std.fmt.bufPrint(&buf, "{s}(", .{ident}) catch return;
            const tokens = &[_]Token{
                .{ .kind = .identifier, .start = 0, .end = ident.len, .line = 1, .col = 0 },
                .{ .kind = .delimiter, .start = ident.len, .end = ident.len + 1, .line = 1, .col = ident.len },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            for (result) |event| {
                try testing.expect(event.start <= event.end);
                try testing.expect(event.end <= source.len);
                try testing.expect(event.confidence >= 0.3);
                try testing.expect(event.confidence <= 1.0);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 10: Confidence computation correctness
test "property: confidence computation correctness" {
    // Test that confidence = sum(weights) / max_score
    const len_gen = gen.intRange(u8, 1, 4);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(pattern_len: u8) !void {
            // Build a pattern of all keywords → each contributes 0.5
            const expected_score: f32 = 1.0; // all match perfectly

            const w = loader.EvidenceWeights{};
            var max: f32 = 0.0;
            var matched_weights: f32 = 0.0;
            for (0..pattern_len) |_| {
                max += w.keyword;
                matched_weights += w.keyword;
            }

            const confidence = events_mod.computeConfidence(matched_weights, max, 0, events_mod.default_noise_penalty_per_token, events_mod.default_max_noise_penalty);
            try testing.expectApproxEqRel(expected_score, confidence, 0.01);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 3: Position constraint enforcement
test "property: position constraint enforcement" {
    // For any pattern with position = "start", events emitted only when first token col == 0
    const col_gen = gen.intRange(u16, 0, 20);

    try minish.check(testing.allocator, col_gen, struct {
        fn prop(col_val: u16) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const col: usize = @intCast(col_val);

            const patterns = &[_]loader.Pattern{.{
                .type_name = "function",
                .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }, .{ .matcher = .{ .kind = .{ .one = .identifier } } } },
                .captures = &.{},
                .position = .start,
            }};

            const automaton = try compiler.compile(patterns, alloc);
            const source = "fn add";
            const tokens = &[_]Token{
                .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = col },
                .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = col + 3 },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            if (col == 0) {
                try testing.expectEqual(@as(usize, 1), result.len);
            } else {
                try testing.expectEqual(@as(usize, 0), result.len);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 5: Lookback buffer stores last N non-skip tokens
test "property: lookback buffer stores last N non-skip tokens" {
    const count_gen = gen.intRange(u8, 0, 10);

    try minish.check(testing.allocator, count_gen, struct {
        fn prop(num_tokens: u8) !void {
            const capacity: usize = 4;
            var lb = try LookbackBuffer.init(testing.allocator, capacity);
            defer testing.allocator.free(lb.entries);

            // Push num_tokens entries
            var expected: std.ArrayList([]const u8) = .empty;
            defer expected.deinit(testing.allocator);

            const names = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" };
            for (0..num_tokens) |i| {
                lb.push(names[i]);
                try expected.append(testing.allocator, names[i]);
            }

            // The buffer should contain the last min(count, capacity) entries
            const window_start = if (num_tokens > capacity) num_tokens - capacity else 0;
            for (window_start..num_tokens) |i| {
                try testing.expect(lb.contains(names[i]));
            }

            // Entries before the window should not be present (if overwritten)
            if (num_tokens > capacity) {
                for (0..window_start) |i| {
                    try testing.expect(!lb.contains(names[i]));
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 6: Block stack annotates events correctly
test "property: block stack annotates events correctly" {
    // Generate whether to wrap the match in a block or not
    const wrap_gen = gen.boolean();

    try minish.check(testing.allocator, wrap_gen, struct {
        fn prop(in_block: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const patterns = &[_]loader.Pattern{.{
                .type_name = "call",
                .sequence = &.{ .{ .matcher = .{ .kind = .{ .one = .identifier } } }, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } } },
                .captures = &.{},
            }};

            const automaton = try compiler.compile(patterns, alloc);

            if (in_block) {
                // "{ foo(" — open brace at byte 0
                const source = "{ foo(";
                const tokens = &[_]Token{
                    .{ .kind = .delimiter, .start = 0, .end = 1, .line = 1, .col = 0 },
                    .{ .kind = .identifier, .start = 2, .end = 5, .line = 1, .col = 2 },
                    .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
                };
                const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
                try testing.expectEqual(@as(usize, 1), result.len);
                try testing.expectEqual(@as(?usize, 0), result[0].block_start);
            } else {
                // "foo(" — no block
                const source = "foo(";
                const tokens = &[_]Token{
                    .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
                    .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
                };
                const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
                try testing.expectEqual(@as(usize, 1), result.len);
                try testing.expectEqual(@as(?usize, null), result[0].block_start);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- End-to-end integration tests: Erlang grammar ---

test "e2e: Erlang grammar still detects real function definitions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Load the actual Erlang grammar
    const file = try std.Io.Dir.cwd().openFile(testing.io, "examples/grammars/erlang.toml", .{});
    defer file.close(testing.io);
    var fbuf: [4096]u8 = undefined;
    var file_reader = file.reader(testing.io, &fbuf);
    const grammar_source = try file_reader.interface.allocRemaining(alloc, .unlimited);
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);

    // Erlang source: a real function definition at column 0
    const source = "handle_call(Request, From, State) ->\n    {reply, ok, State}.";
    const tokens = try presetTokens(alloc, source, grammar.keyword_table, grammar.comments);
    const events = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);

    // "handle_call" SHOULD be detected as a function definition
    var found_function = false;
    for (events) |ev| {
        if (std.mem.eql(u8, ev.type_name, "function")) {
            for (ev.captures) |cap| {
                if (std.mem.eql(u8, cap.field_name, "name") and std.mem.eql(u8, cap.value, "handle_call")) {
                    found_function = true;
                }
            }
        }
    }
    try testing.expect(found_function);
}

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
            var seq: std.ArrayList(loader.SequenceElement) = .empty;
            for (0..num_keywords) |_| {
                try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
            }
            try seq.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } });

            const patterns = &[_]loader.Pattern{.{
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
            var seq: std.ArrayList(loader.SequenceElement) = .empty;
            for (0..num_keywords) |_| {
                try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
            }

            const patterns = &[_]loader.Pattern{.{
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
            const confidence = events_mod.computeConfidence(matched_weights, pattern_max_score, 0, events_mod.default_noise_penalty_per_token, events_mod.default_max_noise_penalty);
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
            var seq: std.ArrayList(loader.SequenceElement) = .empty;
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

            const patterns = &[_]loader.Pattern{.{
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
    const patterns = &[_]loader.Pattern{.{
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

    const patterns = &[_]loader.Pattern{.{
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
    const patterns = &[_]loader.Pattern{.{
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
            var seq: std.ArrayList(loader.SequenceElement) = .empty;
            try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } });
            try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } });
            try seq.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true });
            if (two_optionals) {
                try seq.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = true });
            }

            const patterns = &[_]loader.Pattern{.{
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
    const patterns = &[_]loader.Pattern{.{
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
    const patterns = &[_]loader.Pattern{.{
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
    const patterns = &[_]loader.Pattern{.{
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
    const patterns = &[_]loader.Pattern{.{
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

// --- Competing Pattern Evaluation Tests (Phase 3) ---

// Feature: probabilistic-confidence-scoring, Phase 3: Competing Pattern Evaluation
// Unit tests for selectBestCandidate

test "selectBestCandidate: empty candidates returns null" {
    const candidates: []const CandidateEvent = &.{};
    try testing.expect(selectBestCandidate(candidates) == null);
}

test "selectBestCandidate: single candidate returned" {
    const candidates = &[_]CandidateEvent{.{
        .event = .{
            .type_name = "call",
            .captures = &.{},
            .start = 0,
            .end = 4,
            .line = 1,
            .col = 0,
            .confidence = 0.8,
        },
        .match_length = 2,
        .pattern_index = 0,
        .origin_index = 0,
    }};
    const best = selectBestCandidate(candidates);
    try testing.expect(best != null);
    try testing.expectEqualStrings("call", best.?.event.type_name);
}

test "selectBestCandidate: higher confidence wins" {
    const candidates = &[_]CandidateEvent{
        .{
            .event = .{
                .type_name = "call",
                .captures = &.{},
                .start = 0,
                .end = 4,
                .line = 1,
                .col = 0,
                .confidence = 0.6,
            },
            .match_length = 2,
            .pattern_index = 0,
            .origin_index = 0,
        },
        .{
            .event = .{
                .type_name = "function",
                .captures = &.{},
                .start = 0,
                .end = 7,
                .line = 1,
                .col = 0,
                .confidence = 0.9,
            },
            .match_length = 3,
            .pattern_index = 1,
            .origin_index = 0,
        },
    };
    const best = selectBestCandidate(candidates);
    try testing.expect(best != null);
    try testing.expectEqualStrings("function", best.?.event.type_name);
    try testing.expectApproxEqRel(@as(f32, 0.9), best.?.event.confidence, 0.01);
}

test "selectBestCandidate: equal confidence, longer match wins" {
    const candidates = &[_]CandidateEvent{
        .{
            .event = .{
                .type_name = "short",
                .captures = &.{},
                .start = 0,
                .end = 4,
                .line = 1,
                .col = 0,
                .confidence = 0.8,
            },
            .match_length = 2,
            .pattern_index = 0,
            .origin_index = 0,
        },
        .{
            .event = .{
                .type_name = "long",
                .captures = &.{},
                .start = 0,
                .end = 7,
                .line = 1,
                .col = 0,
                .confidence = 0.8,
            },
            .match_length = 3,
            .pattern_index = 1,
            .origin_index = 0,
        },
    };
    const best = selectBestCandidate(candidates);
    try testing.expect(best != null);
    try testing.expectEqualStrings("long", best.?.event.type_name);
}

test "selectBestCandidate: equal confidence and length, grammar order wins" {
    const candidates = &[_]CandidateEvent{
        .{
            .event = .{
                .type_name = "second",
                .captures = &.{},
                .start = 0,
                .end = 4,
                .line = 1,
                .col = 0,
                .confidence = 0.8,
            },
            .match_length = 2,
            .pattern_index = 1,
            .origin_index = 0,
        },
        .{
            .event = .{
                .type_name = "first",
                .captures = &.{},
                .start = 0,
                .end = 4,
                .line = 1,
                .col = 0,
                .confidence = 0.8,
            },
            .match_length = 2,
            .pattern_index = 0,
            .origin_index = 0,
        },
    };
    const best = selectBestCandidate(candidates);
    try testing.expect(best != null);
    try testing.expectEqualStrings("first", best.?.event.type_name);
    try testing.expectEqual(@as(usize, 0), best.?.pattern_index);
}

// Integration tests: competing patterns through the full parse pipeline

test "parse: single pattern emitted normally with buffered emission (no regression)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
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
    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
    try testing.expectApproxEqRel(@as(f32, 1.0), result[0].confidence, 0.01);
}

test "parse: competing patterns with shared prefix, longer match wins" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern A: "fn" identifier → shorter (2 tokens)
    // Pattern B: "fn" identifier "(" → longer (3 tokens)
    // Both share prefix "fn" identifier. After matching "fn identifier",
    // Pattern A reaches terminal. With buffered emission, we continue
    // and Pattern B also reaches terminal after "(". The longer/higher-confidence wins.
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "fn_decl",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "fn_call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add(";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // Should emit only one event — the longer/higher-confidence match
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("fn_call", result[0].type_name);
}

test "parse: competing patterns, shorter match emitted when longer doesn't complete" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern A: "fn" identifier → shorter
    // Pattern B: "fn" identifier "(" → longer
    // Input: "fn add ;" — only Pattern A matches
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "fn_decl",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "fn_call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add ;";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .symbol, .start = 7, .end = 8, .line = 1, .col = 7 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // ";" doesn't match "(" so the longer pattern fails.
    // The shorter pattern (fn_decl) should be emitted from the buffer.
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("fn_decl", result[0].type_name);
}

test "parse: competing patterns, end of stream flushes buffered candidate" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern A: "fn" identifier → terminal after 2 tokens
    // Pattern B: "fn" identifier "(" → needs 3 tokens
    // Input: "fn add" — only 2 tokens, stream ends at terminal for A
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "fn_decl",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "fn_call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // End of stream should flush the buffered fn_decl candidate
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("fn_decl", result[0].type_name);
}

// Feature: probabilistic-confidence-scoring, Property 6: Competing patterns — highest confidence wins
// **Validates: Requirements 3.1, 3.2, 3.3**
test "property: competing patterns — highest confidence wins" {
    // Test that selectBestCandidate always picks the highest confidence,
    // with correct tiebreakers for equal confidence.
    const conf_gen = gen.intRange(u8, 30, 100);

    try minish.check(testing.allocator, conf_gen, struct {
        fn prop(conf_pct: u8) !void {
            const conf_a: f32 = @as(f32, @floatFromInt(conf_pct)) / 100.0;
            // conf_b is always slightly lower than conf_a (unless conf_a is at minimum)
            const conf_b: f32 = if (conf_pct > 30) conf_a - 0.01 else conf_a;

            const candidates = &[_]CandidateEvent{
                .{
                    .event = .{
                        .type_name = "pattern_a",
                        .captures = &.{},
                        .start = 0,
                        .end = 4,
                        .line = 1,
                        .col = 0,
                        .confidence = conf_a,
                    },
                    .match_length = 2,
                    .pattern_index = 0,
                    .origin_index = 0,
                },
                .{
                    .event = .{
                        .type_name = "pattern_b",
                        .captures = &.{},
                        .start = 0,
                        .end = 4,
                        .line = 1,
                        .col = 0,
                        .confidence = conf_b,
                    },
                    .match_length = 2,
                    .pattern_index = 1,
                    .origin_index = 0,
                },
            };

            const best = selectBestCandidate(candidates);
            try testing.expect(best != null);

            if (conf_a > conf_b) {
                // Higher confidence wins
                try testing.expectEqualStrings("pattern_a", best.?.event.type_name);
            } else {
                // Equal confidence — same length — lower pattern_index wins
                try testing.expectEqual(@as(usize, 0), best.?.pattern_index);
            }

            // Verify the winner's confidence is >= all candidates
            for (candidates) |c| {
                try testing.expect(best.?.event.confidence >= c.event.confidence);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 4: Noise Penalty Tests ---

// Feature: probabilistic-confidence-scoring, Property 7: Noise penalty is bounded and monotonic
// **Validates: Requirements 4.1, 4.2, 4.3, 7.5**
test "property: noise penalty is bounded and monotonic" {
    const noise_gen = gen.intRange(u32, 0, 20);

    try minish.check(testing.allocator, noise_gen, struct {
        fn prop(noise_count: u32) !void {
            const matched_weights: f32 = 0.9; // typical full match
            const pattern_max_score: f32 = 0.9;
            const penalty_per_token: f32 = events_mod.default_noise_penalty_per_token;
            const max_penalty: f32 = events_mod.default_max_noise_penalty;

            // Verify penalty formula: capped_penalty = min(N * 0.1, 0.5)
            const expected_penalty = @min(@as(f32, @floatFromInt(noise_count)) * penalty_per_token, max_penalty);
            const expected_raw = @max(@as(f32, 0.0), matched_weights - expected_penalty);
            const expected_confidence = @min(expected_raw / pattern_max_score, 1.0);

            const confidence = events_mod.computeConfidence(matched_weights, pattern_max_score, noise_count, penalty_per_token, max_penalty);
            try testing.expectApproxEqRel(expected_confidence, confidence, 0.001);

            // Verify bounded: confidence in [0.0, 1.0]
            try testing.expect(confidence >= 0.0);
            try testing.expect(confidence <= 1.0);

            // Verify monotonicity: more noise → lower or equal confidence
            if (noise_count > 0) {
                const prev_confidence = events_mod.computeConfidence(matched_weights, pattern_max_score, noise_count - 1, penalty_per_token, max_penalty);
                try testing.expect(prev_confidence >= confidence);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 8: Noise exclusion in balanced delimiters
// **Validates: Requirements 4.5**
// NOTE: This tests the computeConfidence formula with noise_count parameter.
// The engine does not supply the noise inputs of the formula; it passes none.
// If the engine ever counts noise, tokens inside balanced delimiters would be excluded from noise_count.
// For now, we verify that the formula correctly handles noise_count = 0 (as if excluded).
test "property: noise exclusion in balanced delimiters (formula infrastructure)" {
    const weight_gen = gen.intRange(u16, 1, 100);

    try minish.check(testing.allocator, weight_gen, struct {
        fn prop(raw_weight: u16) !void {
            const matched_weights: f32 = @as(f32, @floatFromInt(raw_weight)) / 10.0;
            const pattern_max_score: f32 = matched_weights; // perfect match scenario

            // With noise_count = 0 (tokens inside balanced delimiters excluded), confidence = 1.0
            const confidence_no_noise = events_mod.computeConfidence(matched_weights, pattern_max_score, 0, events_mod.default_noise_penalty_per_token, events_mod.default_max_noise_penalty);
            try testing.expectApproxEqRel(@as(f32, 1.0), confidence_no_noise, 0.001);

            // With noise_count > 0 (tokens outside delimiters counted), confidence < 1.0
            const confidence_with_noise = events_mod.computeConfidence(matched_weights, pattern_max_score, 3, events_mod.default_noise_penalty_per_token, events_mod.default_max_noise_penalty);
            try testing.expect(confidence_with_noise <= confidence_no_noise);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 4: Noise Penalty Unit Tests ---

test "computeConfidence: no noise produces same result as pre-noise formula" {
    // matched_weights = 0.9, max_score = 0.9, noise = 0 → confidence = 1.0
    const confidence = events_mod.computeConfidence(0.9, 0.9, 0, 0.1, 0.5);
    try testing.expectApproxEqRel(@as(f32, 1.0), confidence, 0.001);
}

test "computeConfidence: 1 noise token reduces confidence" {
    // matched_weights = 0.9, max_score = 0.9, noise = 1
    // penalty = min(1 * 0.1, 0.5) = 0.1
    // raw = max(0, 0.9 - 0.1) = 0.8
    // confidence = 0.8 / 0.9 ≈ 0.889
    const confidence = events_mod.computeConfidence(0.9, 0.9, 1, 0.1, 0.5);
    try testing.expect(confidence < 1.0);
    try testing.expectApproxEqRel(@as(f32, 0.8 / 0.9), confidence, 0.001);
}

test "computeConfidence: 5+ noise tokens penalty capped at 0.5" {
    // matched_weights = 0.9, max_score = 0.9, noise = 5
    // penalty = min(5 * 0.1, 0.5) = 0.5
    // raw = max(0, 0.9 - 0.5) = 0.4
    // confidence = 0.4 / 0.9 ≈ 0.444
    const conf_5 = events_mod.computeConfidence(0.9, 0.9, 5, 0.1, 0.5);
    try testing.expectApproxEqRel(@as(f32, 0.4 / 0.9), conf_5, 0.001);

    // noise = 10 → penalty still capped at 0.5
    const conf_10 = events_mod.computeConfidence(0.9, 0.9, 10, 0.1, 0.5);
    try testing.expectApproxEqRel(conf_5, conf_10, 0.001);

    // noise = 100 → same cap
    const conf_100 = events_mod.computeConfidence(0.9, 0.9, 100, 0.1, 0.5);
    try testing.expectApproxEqRel(conf_5, conf_100, 0.001);
}

test "computeConfidence: noise can push confidence below threshold" {
    // matched_weights = 0.4, max_score = 0.9, noise = 3
    // penalty = min(3 * 0.1, 0.5) = 0.3
    // raw = max(0, 0.4 - 0.3) = 0.1
    // confidence = 0.1 / 0.9 ≈ 0.111 — below 0.3 threshold
    const confidence = events_mod.computeConfidence(0.4, 0.9, 3, 0.1, 0.5);
    try testing.expect(confidence < 0.3);
}

test "computeConfidence: noise cannot produce negative confidence" {
    // matched_weights = 0.2, max_score = 0.9, noise = 10
    // penalty = min(10 * 0.1, 0.5) = 0.5
    // raw = max(0, 0.2 - 0.5) = 0.0
    // confidence = 0.0 / 0.9 = 0.0
    const confidence = events_mod.computeConfidence(0.2, 0.9, 10, 0.1, 0.5);
    try testing.expectApproxEqRel(@as(f32, 0.0), confidence, 0.001);
}

test "computeConfidence: zero max_score returns 0.0 regardless of noise" {
    const confidence = events_mod.computeConfidence(0.5, 0.0, 3, 0.1, 0.5);
    try testing.expectApproxEqRel(@as(f32, 0.0), confidence, 0.001);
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
            const patterns = &[_]loader.Pattern{.{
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
            const default_weights = loader.EvidenceWeights{};
            const default_result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = default_weights, .resemble = false, .collect_alternatives = false }, alloc);

            // Run with custom weights (only keyword changed)
            const custom_weights = loader.EvidenceWeights{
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
    const patterns = &[_]loader.Pattern{.{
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
    const custom_weights = loader.EvidenceWeights{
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

// Feature: unified-constraint-system, Property 3: Depth-0 capture value filtering
// **Validates: Requirements 3.1, 3.2, 3.3, 3.5, 10.5**
test "property: depth-0 capture value filtering" {
    // Generate a random captured value and a random constraint value, plus a boolean
    // to decide whether the captured value should be in the constraint values list.
    const tuple_gen = comptime gen.tuple3(
        []const u8,
        []const u8,
        bool,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8, bool }) !void {
            const captured_value = vals[0];
            const constraint_value = vals[1];
            const should_match = vals[2];

            // Build the constraint values list:
            // If should_match is true, include the captured_value in the constraint values.
            // If should_match is false, use only constraint_value (which may or may not equal captured_value).
            const lookback = try LookbackBuffer.init(testing.allocator, 4);
            defer testing.allocator.free(lookback.entries);

            // Case 1: Captured value IS in constraint values → should reject (return false)
            if (should_match) {
                const constraint_values = &[_][]const u8{captured_value};
                const pattern = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 0,
                        .field = "name",
                        .values = constraint_values,
                    }},
                };

                const captures = &[_]CaptureEntry{.{
                    .field_name = "name",
                    .value = captured_value,
                }};

                // Req 3.1, 3.2: captured value matches constraint → reject
                const result = evaluateConstraints(pattern, captures, null, lookback);
                try testing.expect(!result);
            } else {
                // Case 2: Use constraint_value which may differ from captured_value
                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 0,
                        .field = "name",
                        .values = constraint_values,
                    }},
                };

                const captures = &[_]CaptureEntry{.{
                    .field_name = "name",
                    .value = captured_value,
                }};

                const result = evaluateConstraints(pattern, captures, null, lookback);

                // Req 3.2, 3.3, 3.5: exact byte equality check
                const values_contain_capture = std.mem.eql(u8, captured_value, constraint_value);
                if (values_contain_capture) {
                    try testing.expect(!result); // reject
                } else {
                    try testing.expect(result); // allow
                }
            }

            // Case 3: Field name doesn't match any capture → skip constraint (allow)
            // Req 3.4: field not found in captures → skip without rejecting
            {
                const constraint_values = &[_][]const u8{captured_value};
                const pattern_no_field = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 0,
                        .field = "other_field",
                        .values = constraint_values,
                    }},
                };

                const captures = &[_]CaptureEntry{.{
                    .field_name = "name",
                    .value = captured_value,
                }};

                const result = evaluateConstraints(pattern_no_field, captures, null, lookback);
                try testing.expect(result); // should always pass when field doesn't match
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 4: Depth-1 preceding token constraint
// **Validates: Requirements 4.1, 4.2, 4.3**
test "property: depth-1 preceding token constraint" {
    // Generate a random preceding token text and a random constraint value, plus a boolean
    // to decide whether the preceding token should be in the constraint values list.
    const tuple_gen = comptime gen.tuple3(
        []const u8,
        []const u8,
        bool,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8, bool }) !void {
            const prev_token_text = vals[0];
            const constraint_value = vals[1];
            const should_match = vals[2];

            const lookback = try LookbackBuffer.init(testing.allocator, 4);
            defer testing.allocator.free(lookback.entries);

            const empty_captures = &[_]CaptureEntry{};

            // Case 1: Preceding token IS in constraint values → should reject (return false)
            if (should_match) {
                const constraint_values = &[_][]const u8{prev_token_text};
                const pattern = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 1,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Req 4.1, 4.2: preceding token matches constraint → reject
                const result = evaluateConstraints(pattern, empty_captures, prev_token_text, lookback);
                try testing.expect(!result);
            } else {
                // Case 2: Use constraint_value which may differ from prev_token_text
                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 1,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                const result = evaluateConstraints(pattern, empty_captures, prev_token_text, lookback);

                // Req 4.1, 4.2: exact byte equality check
                const values_contain_prev = std.mem.eql(u8, prev_token_text, constraint_value);
                if (values_contain_prev) {
                    try testing.expect(!result); // reject
                } else {
                    try testing.expect(result); // allow
                }
            }

            // Case 3: No preceding token (null) → match should proceed (start of stream)
            // Req 4.3: no preceding token → allow
            {
                const constraint_values = &[_][]const u8{prev_token_text};
                const pattern_null_prev = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 1,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                const result = evaluateConstraints(pattern_null_prev, empty_captures, null, lookback);
                try testing.expect(result); // should always pass when no preceding token
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 5: Depth-N lookback window constraint
// **Validates: Requirements 5.1, 5.2**
test "property: depth-N lookback window constraint" {
    // Generate a random depth (2-8), a random constraint value string, and a boolean
    // to control whether the constraint value appears within the lookback window.
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        bool,
        gen.intRange(u8, 2, 8),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, bool }) !void {
            const depth: u8 = vals[0];
            const constraint_value: []const u8 = vals[1];
            const value_in_window: bool = vals[2];

            const empty_captures = &[_]CaptureEntry{};

            // Case 1: Constraint value IS within the last N tokens → should reject
            if (value_in_window) {
                var lookback = try LookbackBuffer.init(testing.allocator, depth);
                defer testing.allocator.free(lookback.entries);

                // Push some filler tokens, then push the constraint value within the window
                // Push (depth - 1) filler tokens first, then the constraint value
                for (0..@as(usize, depth) - 1) |_| {
                    lookback.push("filler");
                }
                lookback.push(constraint_value);

                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = depth,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Req 5.1, 5.2: value in last N tokens → reject
                const result = evaluateConstraints(pattern, empty_captures, null, lookback);
                try testing.expect(!result);
            } else {
                // Case 2: Constraint value is NOT within the last N tokens → should allow
                var lookback = try LookbackBuffer.init(testing.allocator, depth);
                defer testing.allocator.free(lookback.entries);

                // Push exactly depth tokens of filler (none matching constraint_value)
                // Use a filler that is guaranteed different from constraint_value
                const filler = "zzz_no_match";
                for (0..@as(usize, depth)) |_| {
                    lookback.push(filler);
                }

                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = depth,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Req 5.1, 5.2: value NOT in last N tokens → allow
                const result = evaluateConstraints(pattern, empty_captures, null, lookback);

                // The filler is "zzz_no_match" which is guaranteed different from
                // constraint_value (alpha charset, max 8 chars, min 1 char).
                // However, if constraint_value happens to equal "zzz_no_match",
                // the test would be wrong. Since constraint_value is alpha charset
                // with max 8 chars, and "zzz_no_match" is 12 chars, this can't happen.
                try testing.expect(result);
            }

            // Case 3: Value pushed OUTSIDE the window (more than N tokens ago) → should allow
            {
                // Use a larger buffer so we can push the value then push enough
                // filler to push it outside the window
                const buf_cap = @as(usize, depth) + 4;
                var lookback_outside = try LookbackBuffer.init(testing.allocator, buf_cap);
                defer testing.allocator.free(lookback_outside.entries);

                // Push the constraint value first
                lookback_outside.push(constraint_value);

                // Then push exactly `depth` filler tokens to push it outside the window
                for (0..@as(usize, depth)) |_| {
                    lookback_outside.push("other_token");
                }

                const constraint_values = &[_][]const u8{constraint_value};
                const pattern_outside = loader.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = depth,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Value was pushed depth+1 tokens ago, outside the window of depth tokens
                // "other_token" is 11 chars, constraint_value is alpha max 8 chars → no collision
                const result = evaluateConstraints(pattern_outside, empty_captures, null, lookback_outside);
                try testing.expect(result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 6: Dynamic LookbackBuffer capacity
// **Validates: Requirements 5.3, 5.4, 5.5**
test "property: dynamic LookbackBuffer capacity" {
    // Generate three random depth values (0-20) representing constraint depths
    // on 1-3 patterns. We test that computeMaxConstraintDepth returns the max,
    // and LookbackBuffer.init allocates capacity = @max(max_depth, 4).
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 20),
        gen.intRange(u8, 0, 20),
        gen.intRange(u8, 0, 20),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            const depth1: u8 = vals[0];
            const depth2: u8 = vals[1];
            const depth3: u8 = vals[2];

            const max_depth = @max(depth1, @max(depth2, depth3));
            const expected_capacity = @max(@as(usize, max_depth), 4);

            // Dummy values slice for constraints
            const dummy_values = &[_][]const u8{"x"};

            // Build three patterns, each with one constraint at the respective depth.
            // depth=0 constraints require a field, depth>0 constraints must not have a field.
            const constraint1 = loader.Constraint{
                .type = .not,
                .depth = depth1,
                .field = if (depth1 == 0) "name" else null,
                .values = dummy_values,
            };
            const constraint2 = loader.Constraint{
                .type = .not,
                .depth = depth2,
                .field = if (depth2 == 0) "name" else null,
                .values = dummy_values,
            };
            const constraint3 = loader.Constraint{
                .type = .not,
                .depth = depth3,
                .field = if (depth3 == 0) "name" else null,
                .values = dummy_values,
            };

            const constraints1 = &[_]loader.Constraint{constraint1};
            const constraints2 = &[_]loader.Constraint{constraint2};
            const constraints3 = &[_]loader.Constraint{constraint3};

            const dummy_seq = &[_]loader.SequenceElement{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            };

            const patterns = &[_]loader.Pattern{
                .{
                    .type_name = "p1",
                    .sequence = dummy_seq,
                    .captures = &.{},
                    .constraints = constraints1,
                },
                .{
                    .type_name = "p2",
                    .sequence = dummy_seq,
                    .captures = &.{},
                    .constraints = constraints2,
                },
                .{
                    .type_name = "p3",
                    .sequence = dummy_seq,
                    .captures = &.{},
                    .constraints = constraints3,
                },
            };

            // Req 5.3: computeMaxConstraintDepth returns the maximum depth across all constraints
            const computed_max = computeMaxConstraintDepth(patterns);
            try testing.expectEqual(@as(usize, max_depth), computed_max);

            // Req 5.4, 5.5: LookbackBuffer capacity = @max(max_depth, 4)
            const lookback = try LookbackBuffer.init(testing.allocator, computed_max);
            defer testing.allocator.free(lookback.entries);
            try testing.expectEqual(expected_capacity, lookback.capacity);

            // Verify minimum capacity of 4 when all depths are small
            if (max_depth < 4) {
                try testing.expectEqual(@as(usize, 4), lookback.capacity);
            } else {
                try testing.expectEqual(@as(usize, max_depth), lookback.capacity);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Unified Constraint System: Engine Unit Tests ---
// These unit tests complement the property tests (Properties 3-6) with specific
// examples that directly call evaluateConstraints and exercise the full parse pipeline.

// Requirement 10.2: Engine unit tests for unified constraint checks
// Requirement 10.5: Depth-0 capture filtering unit test

test "evaluateConstraints: depth-0 rejects when captured value matches" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = loader.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{ "print", "RegExp" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "print" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(!result); // rejected because "print" is in values
}

test "evaluateConstraints: depth-0 allows when captured value does not match" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = loader.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{ "print", "RegExp" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "myFunc" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(result); // allowed because "myFunc" is not in values
}

test "evaluateConstraints: depth-0 skips when field not found in captures" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = loader.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "callee", // field "callee" doesn't exist in captures
            .values = &.{"print"},
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "print" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(result); // allowed because field "callee" not found — constraint skipped
}

test "evaluateConstraints: depth-1 rejects when preceding token matches" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = loader.Pattern{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 1,
            .field = null,
            .values = &.{ "fun", "=" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const result = evaluateConstraints(pattern, captures, "fun", lookback);
    try testing.expect(!result); // rejected because preceding token "fun" is in values
}

test "evaluateConstraints: depth-1 passes at start of stream (null prev token)" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = loader.Pattern{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 1,
            .field = null,
            .values = &.{ "fun", "=" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(result); // allowed because no preceding token (start of stream)
}

test "evaluateConstraints: depth-N rejects when lookback contains matching token" {
    var lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    // Simulate a token history: ["-spec", "foo", "bar"]
    lookback.push("-spec");
    lookback.push("foo");
    lookback.push("bar");

    const pattern = loader.Pattern{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 4,
            .field = null,
            .values = &.{ "-spec", "-type" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(!result); // rejected because "-spec" is in the lookback window
}

test "evaluateConstraints: multiple constraints short-circuit on first rejection" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    // Pattern with two constraints:
    // 1. depth=0: reject if captured name is "print"
    // 2. depth=1: reject if preceding token is "fun"
    // If the first constraint rejects, the second is never evaluated (short-circuit).
    const pattern = loader.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{
            .{
                .type = .not,
                .depth = 0,
                .field = "name",
                .values = &.{"print"},
            },
            .{
                .type = .not,
                .depth = 1,
                .field = null,
                .values = &.{"fun"},
            },
        },
    };

    // Captured value "print" matches first constraint → rejected immediately
    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "print" }};
    const result = evaluateConstraints(pattern, captures, "something_else", lookback);
    try testing.expect(!result); // rejected by first constraint (depth-0)

    // Now test that both constraints must pass for the match to proceed
    const captures2 = &[_]CaptureEntry{.{ .field_name = "name", .value = "myFunc" }};
    const result2 = evaluateConstraints(pattern, captures2, "fun", lookback);
    try testing.expect(!result2); // first constraint passes, second rejects (preceding "fun")

    // Both constraints pass
    const captures3 = &[_]CaptureEntry{.{ .field_name = "name", .value = "myFunc" }};
    const result3 = evaluateConstraints(pattern, captures3, "something_else", lookback);
    try testing.expect(result3); // both constraints pass → allowed
}

test "parse: combined position + constraints evaluation order" {
    // Position is checked BEFORE constraints. A pattern with position = "start"
    // at col > 0 should be rejected by position check, never reaching constraint evaluation.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .position = .start,
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{"print"},
        }},
    }};

    const automaton = try compiler.compile(patterns, alloc);

    // Case 1: col > 0, captured value NOT in constraint values
    // Position check rejects → no event emitted (constraint never evaluated)
    {
        const source = "  myFunc(";
        const tokens = &[_]Token{
            .{ .kind = .identifier, .start = 2, .end = 8, .line = 1, .col = 2 },
            .{ .kind = .delimiter, .start = 8, .end = 9, .line = 1, .col = 8 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result.len); // rejected by position
    }

    // Case 2: col = 0, captured value IS in constraint values
    // Position check passes, constraint rejects → no event emitted
    {
        const source = "print(";
        const tokens = &[_]Token{
            .{ .kind = .identifier, .start = 0, .end = 5, .line = 1, .col = 0 },
            .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result.len); // rejected by constraint
    }

    // Case 3: col = 0, captured value NOT in constraint values
    // Both position and constraint pass → event emitted
    {
        const source = "myFunc(";
        const tokens = &[_]Token{
            .{ .kind = .identifier, .start = 0, .end = 6, .line = 1, .col = 0 },
            .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len); // both checks pass
        try testing.expectEqualStrings("function", result[0].type_name);
    }
}

// Feature: identical-sequence-pattern-shadowing, Property 1: Bug Condition - Identical-Sequence Patterns Shadowing
// **Validates: Requirements 1.1, 1.2, 1.3, 1.4, 2.1, 2.2, 2.3, 2.4, 2.5**
test "property: identical-sequence patterns coexist and route correctly" {
    const tuple_gen = comptime gen.tuple3(
        []const u8,
        []const u8,
        u16,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.intRange(u16, 1, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8, u16 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const fn_name = vals[0];
            const call_name = vals[1];
            const indent_val: usize = @intCast(vals[2]);

            // Two colliding patterns sharing identical sequence: IDENTIFIER "("
            // Pattern 0: function with position = "start"
            // Pattern 1: call without position
            const patterns = &[_]loader.Pattern{
                .{
                    .type_name = "function",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 0 }},
                    .position = .start,
                },
                .{
                    .type_name = "call",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                    },
                    .captures = &.{.{ .field_name = "callee", .position = 0 }},
                },
            };

            const automaton = try compiler.compile(patterns, alloc);

            // Construct source: "fn_name(\n" + indent spaces + "call_name("
            const indent_spaces = try alloc.alloc(u8, indent_val);
            @memset(indent_spaces, ' ');
            const source = try std.fmt.allocPrint(alloc, "{s}(\n{s}{s}(", .{ fn_name, indent_spaces, call_name });

            const line1_len = fn_name.len + 2; // "fn_name(\n"
            const call_start = line1_len + indent_val;
            const tokens = &[_]Token{
                .{ .kind = .identifier, .start = 0, .end = fn_name.len, .line = 1, .col = 0 },
                .{ .kind = .delimiter, .start = fn_name.len, .end = fn_name.len + 1, .line = 1, .col = fn_name.len },
                .{ .kind = .newline, .start = fn_name.len + 1, .end = line1_len, .line = 1, .col = fn_name.len + 1 },
                .{ .kind = .identifier, .start = call_start, .end = call_start + call_name.len, .line = 2, .col = indent_val },
                .{ .kind = .delimiter, .start = call_start + call_name.len, .end = call_start + call_name.len + 1, .line = 2, .col = indent_val + call_name.len },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            // Expected behavior (Property 1):
            // Both patterns coexist and route correctly:
            // 1. Column-0 foo( routes to "function"
            // 2. Indented bar( routes to "call"
            var fn_count: usize = 0;
            var call_count: usize = 0;
            for (result) |ev| {
                if (std.mem.eql(u8, ev.type_name, "function")) {
                    fn_count += 1;
                    try testing.expect(ev.captures.len > 0);
                    try testing.expectEqualStrings("name", ev.captures[0].field_name);
                    try testing.expectEqualStrings(fn_name, ev.captures[0].value);
                } else if (std.mem.eql(u8, ev.type_name, "call")) {
                    call_count += 1;
                    try testing.expect(ev.captures.len > 0);
                    try testing.expectEqualStrings("callee", ev.captures[0].field_name);
                    try testing.expectEqualStrings(call_name, ev.captures[0].value);
                }
            }

            try testing.expectEqual(@as(usize, 1), fn_count);
            try testing.expectEqual(@as(usize, 1), call_count);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: identical-sequence-pattern-shadowing, Property 2: Preservation - Non-colliding grammars event stream is preserved
// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5**
test "preservation: non-colliding grammars event stream is preserved" {
    const ident_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, ident_gen, struct {
        fn prop(name: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Two non-colliding patterns with distinct terminal sequences:
            // "fn" <name> "(" => function
            // "struct" <name> "{" => struct_def
            const patterns = &[_]loader.Pattern{
                .{
                    .type_name = "function",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                },
                .{
                    .type_name = "struct_def",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "struct" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                        .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                },
            };

            const automaton = try compiler.compile(patterns, alloc);

            const source = try std.fmt.allocPrint(alloc, "fn {s}(\nstruct {s}{{", .{ name, name });
            const fn_len = 3 + name.len + 1; // "fn name("
            const tokens = &[_]Token{
                .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
                .{ .kind = .identifier, .start = 3, .end = 3 + name.len, .line = 1, .col = 3 },
                .{ .kind = .delimiter, .start = 3 + name.len, .end = fn_len, .line = 1, .col = 3 + name.len },
                .{ .kind = .newline, .start = fn_len, .end = fn_len + 1, .line = 1, .col = fn_len },
                .{ .kind = .keyword, .start = fn_len + 1, .end = fn_len + 7, .line = 2, .col = 0 },
                .{ .kind = .identifier, .start = fn_len + 8, .end = fn_len + 8 + name.len, .line = 2, .col = 7 },
                .{ .kind = .delimiter, .start = fn_len + 8 + name.len, .end = fn_len + 9 + name.len, .line = 2, .col = 7 + name.len },
            };

            const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings("function", result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("name", result[0].captures[0].field_name);
            try testing.expectEqualStrings(name, result[0].captures[0].value);
            try testing.expectEqual(@as(usize, 1), result[0].line);
            try testing.expectEqual(@as(usize, 0), result[0].col);
            try testing.expect(result[0].confidence >= 0.99);

            try testing.expectEqualStrings("struct_def", result[1].type_name);
            try testing.expectEqual(@as(usize, 1), result[1].captures.len);
            try testing.expectEqualStrings("name", result[1].captures[0].field_name);
            try testing.expectEqualStrings(name, result[1].captures[0].value);
            try testing.expectEqual(@as(usize, 2), result[1].line);
            try testing.expectEqual(@as(usize, 0), result[1].col);
            try testing.expect(result[1].confidence >= 0.99);
        }
    }.prop, .{ .num_runs = 100 });
}

test "preservation: single function pattern grammar event stream" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 1 }},
        .position = .start,
    }};

    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn compute(";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 10, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 10, .end = 11, .line = 1, .col = 10 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("name", result[0].captures[0].field_name);
    try testing.expectEqualStrings("compute", result[0].captures[0].value);
    try testing.expectEqual(@as(usize, 1), result[0].line);
    try testing.expectEqual(@as(usize, 0), result[0].col);
    try testing.expect(result[0].confidence >= 0.99);
}

test "parse: function vs call colliding grammar emits function for col 0 and call for indented" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "function",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "name", .position = 0 }},
            .position = .start,
        },
        .{
            .type_name = "call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "callee", .position = 0 }},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);

    const source =
        \\foo()
        \\  bar()
        \\baz()
        \\    qux()
    ;
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .newline, .start = 5, .end = 6, .line = 1, .col = 5 },

        .{ .kind = .identifier, .start = 8, .end = 11, .line = 2, .col = 2 },
        .{ .kind = .delimiter, .start = 11, .end = 12, .line = 2, .col = 5 },
        .{ .kind = .delimiter, .start = 12, .end = 13, .line = 2, .col = 6 },
        .{ .kind = .newline, .start = 13, .end = 14, .line = 2, .col = 7 },

        .{ .kind = .identifier, .start = 14, .end = 17, .line = 3, .col = 0 },
        .{ .kind = .delimiter, .start = 17, .end = 18, .line = 3, .col = 3 },
        .{ .kind = .delimiter, .start = 18, .end = 19, .line = 3, .col = 4 },
        .{ .kind = .newline, .start = 19, .end = 20, .line = 3, .col = 5 },

        .{ .kind = .identifier, .start = 24, .end = 27, .line = 4, .col = 4 },
        .{ .kind = .delimiter, .start = 27, .end = 28, .line = 4, .col = 7 },
        .{ .kind = .delimiter, .start = 28, .end = 29, .line = 4, .col = 8 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 4), result.len);

    try testing.expectEqualStrings("function", result[0].type_name);
    try testing.expectEqualStrings("foo", result[0].captures[0].value);
    try testing.expectEqual(@as(usize, 0), result[0].col);

    try testing.expectEqualStrings("call", result[1].type_name);
    try testing.expectEqualStrings("bar", result[1].captures[0].value);
    try testing.expectEqual(@as(usize, 2), result[1].col);

    try testing.expectEqualStrings("function", result[2].type_name);
    try testing.expectEqualStrings("baz", result[2].captures[0].value);
    try testing.expectEqual(@as(usize, 0), result[2].col);

    try testing.expectEqualStrings("call", result[3].type_name);
    try testing.expectEqualStrings("qux", result[3].captures[0].value);
    try testing.expectEqual(@as(usize, 4), result[3].col);
}

test "parse: --node function on colliding grammar filters to only function heads" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "function",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "name", .position = 0 }},
            .position = .start,
        },
        .{
            .type_name = "call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "callee", .position = 0 }},
        },
    };

    const automaton = try compiler.compile(patterns, alloc);

    const source =
        \\ann()
        \\  call_site()
        \\compute()
    ;
    const tokens = &[_]Token{
        .{ .kind = .identifier, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .newline, .start = 5, .end = 6, .line = 1, .col = 5 },

        .{ .kind = .identifier, .start = 8, .end = 17, .line = 2, .col = 2 },
        .{ .kind = .delimiter, .start = 17, .end = 18, .line = 2, .col = 11 },
        .{ .kind = .delimiter, .start = 18, .end = 19, .line = 2, .col = 12 },
        .{ .kind = .newline, .start = 19, .end = 20, .line = 2, .col = 13 },

        .{ .kind = .identifier, .start = 20, .end = 27, .line = 3, .col = 0 },
        .{ .kind = .delimiter, .start = 27, .end = 28, .line = 3, .col = 7 },
        .{ .kind = .delimiter, .start = 28, .end = 29, .line = 3, .col = 8 },
    };

    const all_events = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 3), all_events.len);

    // Filter by node type "function"
    var fn_events: std.ArrayList(StructuralEvent) = .empty;
    for (all_events) |ev| {
        if (std.mem.eql(u8, ev.type_name, "function")) {
            try fn_events.append(alloc, ev);
        }
    }

    try testing.expectEqual(@as(usize, 2), fn_events.items.len);
    try testing.expectEqualStrings("ann", fn_events.items[0].captures[0].value);
    try testing.expectEqualStrings("compute", fn_events.items[1].captures[0].value);
}

// --- Same-Type Pattern Union: shared test helpers ---

const TestTokenItem = struct {
    kind: TokenKind,
    text: []const u8,
};

const StreamBuilt = struct {
    source: []const u8,
    tokens: []Token,
};

/// Builds a single-line source string and matching token list from items.
fn buildStream(alloc: std.mem.Allocator, items: []const TestTokenItem) !StreamBuilt {
    var total: usize = 0;
    for (items) |it| total += it.text.len;
    const source = try alloc.alloc(u8, total);
    var pos: usize = 0;
    for (items) |it| {
        @memcpy(source[pos..][0..it.text.len], it.text);
        pos += it.text.len;
    }
    const tokens = try alloc.alloc(Token, items.len);
    var offset: usize = 0;
    for (items, 0..) |it, i| {
        tokens[i] = .{
            .kind = it.kind,
            .start = offset,
            .end = offset + it.text.len,
            .line = 1,
            .col = offset,
        };
        offset += it.text.len;
    }
    return .{ .source = source, .tokens = tokens };
}

const SEP_ITEM = TestTokenItem{ .kind = .symbol, .text = ";" };
const LPAREN_ITEM = TestTokenItem{ .kind = .delimiter, .text = "(" };

fn tokenItem(kind: TokenKind, text: []const u8) TestTokenItem {
    return .{ .kind = kind, .text = text };
}

/// Fills the shared keyword + captured-identifier prefix of a sequence.
fn setKwCapture(seq: []loader.SequenceElement, kw: []const u8, field: []const u8) void {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = kw } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = field, .position = 1 } } };
}

fn setKwCaptureSeq(seq: *[2]loader.SequenceElement, kw: []const u8, field: []const u8) void {
    setKwCapture(seq, kw, field);
}

fn setKwCaptureParenSeq(seq: *[3]loader.SequenceElement, kw: []const u8, field: []const u8) void {
    setKwCapture(seq, kw, field);
    seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
}

fn setKwCaptureOptParenSeq(seq: *[3]loader.SequenceElement, kw: []const u8, field: []const u8) void {
    setKwCapture(seq, kw, field);
    seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true };
}

fn setSingleCaptureSeq(seq: *[1]loader.SequenceElement, field: []const u8) void {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = field, .position = 0 } } };
}

fn distinctStrings(a: []const u8, b: []const u8) bool {
    return !std.mem.eql(u8, a, b);
}

// Feature: same-type-pattern-union, Property 1: Union membership emits the shared type
// **Validates: Requirements 1.1, 1.2**
test "property: union membership emits the shared type" {
    const P1Input = struct {
        shared_type: []const u8,
        kw_a: []const u8,
        kw_b: []const u8,
        kw_c: []const u8,
    };
    const p1_gen = gen.structure(P1Input, .{
        .shared_type = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_c = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p1_gen, struct {
        fn prop(inp: P1Input) !void {
            const shared_type = inp.shared_type;
            const kw_a = inp.kw_a;
            const kw_b = inp.kw_b;
            const kw_c = inp.kw_c;
            if (!distinctStrings(kw_a, kw_b) or
                !distinctStrings(kw_a, kw_c) or
                !distinctStrings(kw_b, kw_c)) return;

            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [2]loader.SequenceElement = undefined;
            var seq_c: [2]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, kw_a, "a");
            setKwCaptureSeq(&seq_b, kw_b, "b");
            setKwCaptureSeq(&seq_c, kw_c, "c");

            const patterns = &[_]loader.Pattern{
                .{ .type_name = shared_type, .sequence = &seq_a, .captures = &.{.{ .field_name = "a", .position = 1 }} },
                .{ .type_name = shared_type, .sequence = &seq_b, .captures = &.{.{ .field_name = "b", .position = 1 }} },
                .{ .type_name = shared_type, .sequence = &seq_c, .captures = &.{.{ .field_name = "c", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, kw_a));
            try items.append(alloc, tokenItem(.identifier, "va"));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, kw_b));
            try items.append(alloc, tokenItem(.identifier, "vb"));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, kw_c));
            try items.append(alloc, tokenItem(.identifier, "vc"));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 3), result.len);

            const Expected = struct { field: []const u8, value: []const u8 };
            const expected = [_]Expected{
                .{ .field = "a", .value = "va" },
                .{ .field = "b", .value = "vb" },
                .{ .field = "c", .value = "vc" },
            };
            for (result, expected) |ev, exp| {
                try testing.expectEqualStrings(shared_type, ev.type_name);
                try testing.expectEqual(@as(usize, 1), ev.captures.len);
                try testing.expectEqualStrings(exp.field, ev.captures[0].field_name);
                try testing.expectEqualStrings(exp.value, ev.captures[0].value);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 2: Disjoint same-type alternatives each emit,
// carrying the matched alternative's captures
// **Validates: Requirements 2.1, 2.2**
test "property: disjoint same-type alternatives emit, carrying the matched alternative's captures" {
    const P2Input = struct {
        shared_type: []const u8,
        kw_a: []const u8,
        kw_b: []const u8,
        cap_a: []const u8,
        cap_b: []const u8,
    };
    const p2_gen = gen.structure(P2Input, .{
        .shared_type = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p2_gen, struct {
        fn prop(inp: P2Input) !void {
            if (!distinctStrings(inp.kw_a, inp.kw_b)) return;

            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [2]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw_a, "a");
            setKwCaptureSeq(&seq_b, inp.kw_b, "b");

            const patterns = &[_]loader.Pattern{
                .{ .type_name = inp.shared_type, .sequence = &seq_a, .captures = &.{.{ .field_name = "a", .position = 1 }} },
                .{ .type_name = inp.shared_type, .sequence = &seq_b, .captures = &.{.{ .field_name = "b", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw_a));
            try items.append(alloc, tokenItem(.identifier, inp.cap_a));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, inp.kw_b));
            try items.append(alloc, tokenItem(.identifier, inp.cap_b));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);

            try testing.expectEqualStrings(inp.shared_type, result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("a", result[0].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_a, result[0].captures[0].value);

            try testing.expectEqualStrings(inp.shared_type, result[1].type_name);
            try testing.expectEqual(@as(usize, 1), result[1].captures.len);
            try testing.expectEqualStrings("b", result[1].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_b, result[1].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 3: Prefix longest-wins
// **Validates: Requirements 3.4, 4.1, 4.2, 4.3**
test "property: prefix longest-wins" {
    const P3Input = struct {
        kw: []const u8,
        value: []const u8,
        same_type: bool,
    };
    const p3_gen = gen.structure(P3Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .same_type = gen.boolean(),
    });

    try minish.check(testing.allocator, p3_gen, struct {
        fn prop(inp: P3Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const type_short = if (inp.same_type) "union" else "short";
            const type_long = if (inp.same_type) "union" else "long";

            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [3]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            setKwCaptureParenSeq(&seq_b, inp.kw, "name");

            const patterns = &[_]loader.Pattern{
                .{ .type_name = type_short, .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = type_long, .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            try items.append(alloc, LPAREN_ITEM);
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Longer form B matches: exactly one primary spanning B (through "("), never a
            // separate shorter primary ending at A's span.
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings(type_long, result[0].type_name);
            try testing.expectEqual(@as(usize, 0), result[0].start);
            try testing.expectEqual(stream.tokens[2].end, result[0].end);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("name", result[0].captures[0].field_name);
            try testing.expectEqualStrings(inp.value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 4: Prefix short-only emits the shorter
// **Validates: Requirements 4.4**
test "property: prefix short-only emits the shorter" {
    const P4Input = struct {
        kw: []const u8,
        value: []const u8,
        same_type: bool,
    };
    const p4_gen = gen.structure(P4Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .same_type = gen.boolean(),
    });

    try minish.check(testing.allocator, p4_gen, struct {
        fn prop(inp: P4Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const type_short = if (inp.same_type) "union" else "short";
            const type_long = if (inp.same_type) "union" else "long";

            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [3]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            setKwCaptureParenSeq(&seq_b, inp.kw, "name");

            const patterns = &[_]loader.Pattern{
                .{ .type_name = type_short, .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = type_long, .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            try items.append(alloc, SEP_ITEM);
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Only the shorter form matches: exactly one primary covering A's span.
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings(type_short, result[0].type_name);
            try testing.expectEqual(@as(usize, 0), result[0].start);
            try testing.expectEqual(stream.tokens[1].end, result[0].end);
            try testing.expectEqualStrings(inp.value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 5: Non-overlapping matches are independent
// **Validates: Requirements 5.1, 5.2**
test "property: non-overlapping matches are independent" {
    const P5Input = struct {
        count: u8,
        kw: []const u8,
    };
    const p5_gen = gen.structure(P5Input, .{
        .count = gen.intRange(u8, 1, 5),
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p5_gen, struct {
        fn prop(inp: P5Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [2]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq, inp.kw, "name");
            const patterns = &[_]loader.Pattern{.{
                .type_name = "unit",
                .sequence = &seq,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            for (0..inp.count) |_| {
                try items.append(alloc, tokenItem(.keyword, inp.kw));
                try items.append(alloc, tokenItem(.identifier, "x"));
                try items.append(alloc, SEP_ITEM);
            }
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, inp.count), result.len);
            for (result, 0..) |ev, i| {
                try testing.expectEqual(stream.tokens[3 * i].start, ev.start);
                try testing.expectEqualStrings("unit", ev.type_name);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 6: Optional-tail and union forms yield equivalent primaries
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: optional-tail and union forms yield equivalent primaries" {
    const P6Input = struct {
        kw: []const u8,
        value: []const u8,
    };
    const p6_gen = gen.structure(P6Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p6_gen, struct {
        fn prop(inp: P6Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Optional-tail grammar: [kw, capture, "("?]
            var seq_opt: [3]loader.SequenceElement = undefined;
            setKwCaptureOptParenSeq(&seq_opt, inp.kw, "name");
            const opt_patterns = &[_]loader.Pattern{.{
                .type_name = "decl",
                .sequence = &seq_opt,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const opt_automaton = try compiler.compile(opt_patterns, alloc);

            // Union grammar: [kw, capture] and [kw, capture, "("] sharing one type
            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [3]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            setKwCaptureParenSeq(&seq_b, inp.kw, "name");
            const union_patterns = &[_]loader.Pattern{
                .{ .type_name = "decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const union_automaton = try compiler.compile(union_patterns, alloc);

            // Short shape: [kw, value, SEP]; long shape: [kw, value, "("]
            const shapes = [_]struct { items: [3]TestTokenItem, label: []const u8 }{
                .{ .items = .{ tokenItem(.keyword, inp.kw), tokenItem(.identifier, inp.value), SEP_ITEM }, .label = "short" },
                .{ .items = .{ tokenItem(.keyword, inp.kw), tokenItem(.identifier, inp.value), LPAREN_ITEM }, .label = "long" },
            };

            for (shapes) |shape| {
                const stream = try buildStream(alloc, shape.items[0..]);
                const union_result = try parse(.{ .automaton = union_automaton, .tokens = stream.tokens, .source = stream.source, .patterns = union_patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
                const opt_result = try parse(.{ .automaton = opt_automaton, .tokens = stream.tokens, .source = stream.source, .patterns = opt_patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

                try testing.expectEqual(@as(usize, 1), union_result.len);
                try testing.expectEqual(@as(usize, 1), opt_result.len);
                try testing.expectEqualStrings("decl", union_result[0].type_name);
                try testing.expectEqualStrings("decl", opt_result[0].type_name);
                try testing.expectEqual(union_result[0].start, opt_result[0].start);
                try testing.expectEqual(union_result[0].end, opt_result[0].end);
                try testing.expectEqual(union_result[0].captures.len, opt_result[0].captures.len);
                try testing.expectEqualStrings(union_result[0].captures[0].field_name, opt_result[0].captures[0].field_name);
                try testing.expectEqualStrings(union_result[0].captures[0].value, opt_result[0].captures[0].value);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 7: Different-type overlap collapses to one tiebreak-selected primary
// **Validates: Requirements 3.1, 3.2, 3.3, 3.5, 4.5**
test "property: different-type overlap collapses to one tiebreak-selected primary" {
    const P7Input = struct {
        kw: []const u8,
        value: []const u8,
        same_type: bool,
        relax: u8, // 0 = none, 1 = relax the shared first keyword, 2 = relax B's trailing keyword
    };
    const p7_gen = gen.structure(P7Input, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .same_type = gen.boolean(),
        .relax = gen.intRange(u8, 0, 2),
    });

    try minish.check(testing.allocator, p7_gen, struct {
        fn prop(inp: P7Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const type_short = if (inp.same_type) "overlap" else "short";
            const type_long = if (inp.same_type) "overlap" else "long";

            // A = [kw, capture]; B = [kw, capture, keyword_literal "?"] (A is a strict prefix).
            // B's trailing keyword can be relaxed by tokenizing it as an identifier.
            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [3]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw, "name");
            seq_b[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = inp.kw } } };
            seq_b[1] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } };
            seq_b[2] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "?" } } };

            const patterns = &[_]loader.Pattern{
                .{ .type_name = type_short, .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = type_long, .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            if (inp.relax == 1) {
                try items.append(alloc, tokenItem(.identifier, inp.kw));
            } else {
                try items.append(alloc, tokenItem(.keyword, inp.kw));
            }
            try items.append(alloc, tokenItem(.identifier, inp.value));
            if (inp.relax == 2) {
                try items.append(alloc, tokenItem(.identifier, "?"));
            } else {
                try items.append(alloc, tokenItem(.keyword, "?"));
            }
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);

            // Expected winner by Tiebreak_Order (confidence → length → grammar order):
            // - no relaxation: both full, equal confidence → longest (B)
            // - shared first keyword relaxed: A below 1.0 → B (higher confidence)
            // - B's trailing keyword relaxed: B below 1.0 → A (higher confidence, despite shorter)
            const expected_type = switch (inp.relax) {
                2 => type_short,
                else => type_long,
            };
            try testing.expectEqualStrings(expected_type, result[0].type_name);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 8: Backward compatibility for non-overlapping,
// non-prefix grammars (Requirement 9.1, 9.2, 1.4). The single-pass O(N) step count is not
// observable through the public parse() API; the loop structurally visits each token once
// (no backtracking) as reviewed in the implementation.
test "property: backward compatibility for non-overlapping, non-prefix grammars" {
    const P8Input = struct {
        kw_a: []const u8,
        kw_b: []const u8,
        cap_a: []const u8,
        cap_b: []const u8,
    };
    const p8_gen = gen.structure(P8Input, .{
        .kw_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .kw_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_a = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .cap_b = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p8_gen, struct {
        fn prop(inp: P8Input) !void {
            if (!distinctStrings(inp.kw_a, inp.kw_b)) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Distinct types per pattern: identical to pre-feature behavior.
            var seq_a: [2]loader.SequenceElement = undefined;
            var seq_b: [2]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq_a, inp.kw_a, "name");
            setKwCaptureSeq(&seq_b, inp.kw_b, "other");
            const patterns = &[_]loader.Pattern{
                .{ .type_name = "type_a", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
                .{ .type_name = "type_b", .sequence = &seq_b, .captures = &.{.{ .field_name = "other", .position = 1 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw_a));
            try items.append(alloc, tokenItem(.identifier, inp.cap_a));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, inp.kw_b));
            try items.append(alloc, tokenItem(.identifier, inp.cap_b));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings("type_a", result[0].type_name);
            try testing.expectEqualStrings("name", result[0].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_a, result[0].captures[0].value);
            try testing.expectEqual(stream.tokens[0].start, result[0].start);
            try testing.expectEqual(stream.tokens[1].end, result[0].end);
            try testing.expectEqualStrings("type_b", result[1].type_name);
            try testing.expectEqualStrings("other", result[1].captures[0].field_name);
            try testing.expectEqualStrings(inp.cap_b, result[1].captures[0].value);
            try testing.expectEqual(stream.tokens[3].start, result[1].start);
            try testing.expectEqual(stream.tokens[4].end, result[1].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Requirement 1.4: a one-pattern type behaves identically to the pre-feature engine.
test "property: single-pattern grammar emits identically to pre-feature" {
    const P8BInput = struct {
        kw: []const u8,
        value: []const u8,
    };
    const p8b_gen = gen.structure(P8BInput, .{
        .kw = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        .value = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    });
    try minish.check(testing.allocator, p8b_gen, struct {
        fn prop(inp: P8BInput) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [2]loader.SequenceElement = undefined;
            setKwCaptureSeq(&seq, inp.kw, "name");
            const patterns = &[_]loader.Pattern{.{
                .type_name = "single",
                .sequence = &seq,
                .captures = &.{.{ .field_name = "name", .position = 1 }},
            }};
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            try items.append(alloc, SEP_ITEM);
            try items.append(alloc, tokenItem(.keyword, inp.kw));
            try items.append(alloc, tokenItem(.identifier, inp.value));
            const stream = try buildStream(alloc, items.items);

            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 2), result.len);
            for (result) |ev| {
                try testing.expectEqualStrings("single", ev.type_name);
                try testing.expectEqualStrings("name", ev.captures[0].field_name);
                try testing.expectEqualStrings(inp.value, ev.captures[0].value);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Property 9: Identical-sequence union coexists via the shadowing fix
// **Validates: Requirements 8.1, 8.2, 8.3**
test "property: identical-sequence union coexists via the shadowing fix" {
    const v_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, v_gen, struct {
        fn prop(value: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_a: [1]loader.SequenceElement = undefined;
            var seq_b: [1]loader.SequenceElement = undefined;
            setSingleCaptureSeq(&seq_a, "a");
            setSingleCaptureSeq(&seq_b, "b");

            const patterns = &[_]loader.Pattern{
                .{ .type_name = "same", .sequence = &seq_a, .captures = &.{.{ .field_name = "a", .position = 0 }} },
                .{ .type_name = "same", .sequence = &seq_b, .captures = &.{.{ .field_name = "b", .position = 0 }} },
            };
            const automaton = try compiler.compile(patterns, alloc);
            const term = automaton.core.states[1];
            try testing.expectEqual(@as(usize, 2), term.terminals.len);
            try testing.expectEqual(@as(usize, 0), term.terminals[0]);
            try testing.expectEqual(@as(usize, 1), term.terminals[1]);
            try testing.expectEqualStrings("same", patterns[term.terminals[0]].type_name);
            try testing.expectEqualStrings("same", patterns[term.terminals[1]].type_name);

            const items = [_]TestTokenItem{tokenItem(.identifier, value)};
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // One event of the shared type; tiebreak picks grammar order (index 0 → field "a").
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings("same", result[0].type_name);
            try testing.expectEqual(@as(usize, 1), result[0].captures.len);
            try testing.expectEqualStrings("a", result[0].captures[0].field_name);
            try testing.expectEqualStrings(value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Same-Type Pattern Union: unit tests (concrete examples and edge cases) ---

test "parse: prefix pair emits the long form once on long input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]loader.SequenceElement = undefined;
    var seq_b: [3]loader.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "add"), LPAREN_ITEM };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(stream.tokens[2].end, result[0].end);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "parse: prefix pair emits the short form on short input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]loader.SequenceElement = undefined;
    var seq_b: [3]loader.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "add"), SEP_ITEM };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(stream.tokens[1].end, result[0].end);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "parse: same-type union with disjoint first tokens emits the shared type for each form" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]loader.SequenceElement = undefined;
    var seq_b: [2]loader.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "def", "name");
    setKwCaptureSeq(&seq_b, "class", "name");
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "thing", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "thing", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "def"), tokenItem(.identifier, "x"), SEP_ITEM, tokenItem(.keyword, "class"), tokenItem(.identifier, "y") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("thing", result[0].type_name);
    try testing.expectEqualStrings("x", result[0].captures[0].value);
    try testing.expectEqualStrings("thing", result[1].type_name);
    try testing.expectEqualStrings("y", result[1].captures[0].value);
}

test "parse: constraint-rejected terminal candidate does not produce a premature shorter primary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // A = [kw, capture] with a depth-0 constraint rejecting the captured value "bad".
    // B = [kw, capture, "("] — the longer same-start alternative.
    var seq_a: [2]loader.SequenceElement = undefined;
    var seq_b: [3]loader.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "decl",
            .sequence = &seq_a,
            .captures = &.{.{ .field_name = "name", .position = 1 }},
            .constraints = &.{.{
                .type = .not,
                .depth = 0,
                .field = "name",
                .values = &.{"bad"},
            }},
        },
        .{ .type_name = "decl", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    // Input "fn bad (" — A's constraint rejects the captured "bad" at A's terminal, but the
    // state still has an outgoing transition to B's "("; the attempt continues and B emits.
    // The rejected shorter A never becomes the primary.
    const items = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "bad"), LPAREN_ITEM };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqualStrings("bad", result[0].captures[0].value);

    // Input "fn good (" — B matches fully and wins as the longer alternative.
    const items2 = [_]TestTokenItem{ tokenItem(.keyword, "fn"), tokenItem(.identifier, "good"), LPAREN_ITEM };
    const stream2 = try buildStream(alloc, &items2);
    const result2 = try parse(.{ .automaton = automaton, .tokens = stream2.tokens, .source = stream2.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result2.len);
    try testing.expectEqualStrings("decl", result2[0].type_name);
    try testing.expectEqualStrings("good", result2[0].captures[0].value);
}

test "parse: arbitrary non-language type strings are treated opaquely" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]loader.SequenceElement = undefined;
    var seq_b: [2]loader.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "alpha", "name");
    setKwCaptureSeq(&seq_b, "beta", "name");
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "xyzzy", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "42type", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.keyword, "alpha"), tokenItem(.identifier, "a"), SEP_ITEM, tokenItem(.keyword, "beta"), tokenItem(.identifier, "b") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("xyzzy", result[0].type_name);
    try testing.expectEqualStrings("42type", result[1].type_name);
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
    var seq_a: [3]loader.SequenceElement = undefined;
    var seq_b: [3]loader.SequenceElement = undefined;
    seq_a[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq_a[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
    seq_a[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    seq_b[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq_b[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
    seq_b[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };

    const patterns_a = &[_]loader.Pattern{.{
        .type_name = "a",
        .sequence = &seq_a,
        .captures = &.{},
    }};
    const patterns_b = &[_]loader.Pattern{.{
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
    const custom_weights = loader.EvidenceWeights{ .symbol = 0.8 };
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

            var seq_a: [3]loader.SequenceElement = undefined;
            var seq_b: [3]loader.SequenceElement = undefined;
            seq_a[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
            seq_a[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
            seq_a[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
            seq_b[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
            seq_b[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
            seq_b[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };

            const patterns_a = &[_]loader.Pattern{.{
                .type_name = "a",
                .sequence = &seq_a,
                .captures = &.{},
            }};
            const patterns_b = &[_]loader.Pattern{.{
                .type_name = "b",
                .sequence = &seq_b,
                .captures = &.{},
            }};
            const auto_a = try compiler.compile(patterns_a, alloc);
            const auto_b = try compiler.compile(patterns_b, alloc);

            const weights = if (override) loader.EvidenceWeights{ .symbol = 0.8 } else loader.EvidenceWeights{};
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

    var seq: [4]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "module" } } };
    seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    seq[3] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 3 } } };
    const patterns = &[_]loader.Pattern{.{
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

    var seq: [2]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "->" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "module" } } };
    const patterns = &[_]loader.Pattern{.{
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

            var seq: [4]loader.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "-" } } };
            seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "module" } } };
            seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
            seq[3] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 3 } } };
            const patterns = &[_]loader.Pattern{.{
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
            var seq: [3]loader.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = vals[0] } } };
            seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } };
            seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
            const patterns = &[_]loader.Pattern{.{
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

    var seq: [1]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .number } } };
    const patterns = &[_]loader.Pattern{.{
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

    var seq: [2]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .number } }, .is_optional = true };
    const patterns = &[_]loader.Pattern{.{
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
            const weights = loader.EvidenceWeights{ .symbol = sym_weight };

            var seq: [1]loader.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .{ .one = .number } } };
            const patterns = &[_]loader.Pattern{.{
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

// --- Multi-Token Captures (spec: multi-token-captures) ---

fn capturePattern(seq: *[1]loader.SequenceElement, captures: *[1]loader.Capture, cap: loader.Capture) loader.Pattern {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = cap } };
    captures[0] = cap;
    return .{ .type_name = "span", .sequence = seq, .captures = captures };
}

// Feature: multi-token-captures, Unit: engine edge cases
// **Validates: Requirements 2.2, 2.3, 2.4, 2.6, 4.4, 9.1, 9.2, 9.3**
test "parse: parameterized capture spans dotted path and trailing sigil" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]loader.SequenceElement = undefined;
    const cap = loader.Capture{ .field_name = "name", .position = 0, .separator = ".", .suffix_set = "!?" };
    var caps: [1]loader.Capture = undefined;
    const patterns = &[_]loader.Pattern{capturePattern(&seq, &caps, cap)};
    const automaton = try compiler.compile(patterns, alloc);

    {
        const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "C") };
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("A.B.C", result[0].captures[0].value);
        try testing.expectEqual(stream.tokens[4].end, result[0].end);
    }
    {
        const items = [_]TestTokenItem{ tokenItem(.identifier, "foo"), tokenItem(.operator, "!") };
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("foo!", result[0].captures[0].value);
    }
}

test "parse: parameterized capture stops at non-continuation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]loader.SequenceElement = undefined;
    const cap = loader.Capture{ .field_name = "name", .position = 0, .separator = "." };
    var caps: [1]loader.Capture = undefined;
    const patterns = &[_]loader.Pattern{capturePattern(&seq, &caps, cap)};
    const automaton = try compiler.compile(patterns, alloc);

    // Dangling trailing separator at EOF: no identifier follows, span ends at "A".
    {
        const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." } };
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("A", result[0].captures[0].value);
    }
    // Separator matches but is not immediately followed by an identifier (space gap).
    {
        const src = "A. B";
        // Insert a gap byte between "." and "B": rebuild manually.
        const tokens = [_]Token{
            .{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0 },
            .{ .kind = .symbol, .start = 1, .end = 2, .line = 1, .col = 1 },
            .{ .kind = .identifier, .start = 3, .end = 4, .line = 1, .col = 3 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens[0..], .source = src, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        // The gap prevents spanning: "A" is captured alone; the later "B" is its own match.
        try testing.expectEqual(@as(usize, 2), result.len);
        try testing.expectEqualStrings("A", result[0].captures[0].value);
        try testing.expectEqualStrings("B", result[1].captures[0].value);
    }
}

test "parse: later element matches the first token after the span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0, .separator = "." } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    const patterns = &[_]loader.Pattern{.{
        .type_name = "decl",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 0, .separator = "." }},
    }};
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B"), tokenItem(.keyword, "fn") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("decl", result[0].type_name);
    try testing.expectEqualStrings("A.B", result[0].captures[0].value);
}

test "parse: depth-0 constraint evaluates against the full span value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [1]loader.SequenceElement = undefined;
    const cap = loader.Capture{ .field_name = "name", .position = 0, .separator = "." };
    const patterns = &[_]loader.Pattern{.{
        .type_name = "span",
        .sequence = &seq,
        .captures = &.{cap},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{"A.B"},
        }},
    }};
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = cap } };
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.identifier, "A"), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len); // full-span value "A.B" rejected
}

// Feature: multi-token-captures, Property 3: greedy separator span captures the exact source span
// **Validates: Requirements 2.1, 2.2, 3.2, 4.1, 4.2**
test "property: greedy separator span captures the exact source span" {
    const P3Input = struct {
        segments: u8,
        sep_idx: u8,
    };
    const seps3 = [_][]const u8{ ".", ":", "::" };
    const p3_gen = gen.structure(P3Input, .{
        .segments = gen.intRange(u8, 2, 4),
        .sep_idx = gen.intRange(u8, 0, seps3.len - 1),
    });

    try minish.check(testing.allocator, p3_gen, struct {
        fn prop(inp: P3Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [1]loader.SequenceElement = undefined;
            const cap = loader.Capture{ .field_name = "name", .position = 0, .separator = seps3[inp.sep_idx] };
            var caps: [1]loader.Capture = undefined;
            const patterns = &[_]loader.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            var items: std.ArrayList(TestTokenItem) = .empty;
            var expected: std.ArrayList(u8) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) {
                    try items.append(alloc, TestTokenItem{ .kind = .symbol, .text = seps3[inp.sep_idx] });
                    try expected.appendSlice(alloc, seps3[inp.sep_idx]);
                }
                const name = try std.fmt.allocPrint(alloc, "s{d}", .{k});
                try items.append(alloc, tokenItem(.identifier, name));
                try expected.appendSlice(alloc, name);
            }
            const stream = try buildStream(alloc, items.items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualSlices(u8, expected.items, result[0].captures[0].value);
            try testing.expectEqual(stream.tokens[stream.tokens.len - 1].end, result[0].end);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 4: multi-character separator is tokenizer-split-agnostic
// **Validates: Requirements 3.1, 3.3, 3.4**
test "property: multi-character separator is tokenizer-split-agnostic" {
    const P4Input = struct {
        segments: u8,
    };
    const p4_gen = gen.structure(P4Input, .{
        .segments = gen.intRange(u8, 2, 4),
    });

    try minish.check(testing.allocator, p4_gen, struct {
        fn prop(inp: P4Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [1]loader.SequenceElement = undefined;
            const cap = loader.Capture{ .field_name = "name", .position = 0, .separator = "::" };
            var caps: [1]loader.Capture = undefined;
            const patterns = &[_]loader.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            // "::" splits into two operator tokens.
            var items: std.ArrayList(TestTokenItem) = .empty;
            var expected: std.ArrayList(u8) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) {
                    try items.append(alloc, tokenItem(.operator, ":"));
                    try items.append(alloc, tokenItem(.operator, ":"));
                    try expected.appendSlice(alloc, "::");
                }
                const name = try std.fmt.allocPrint(alloc, "m{d}", .{k});
                try items.append(alloc, tokenItem(.identifier, name));
                try expected.appendSlice(alloc, name);
            }
            const stream = try buildStream(alloc, items.items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualSlices(u8, expected.items, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 6: suffix absorption takes exactly one adjacent set member
// **Validates: Requirements 2.3, 2.4, 4.3**
test "property: suffix absorption takes exactly one adjacent set member" {
    const P6Input = struct {
        mode: u8, // 0 no suffix, 1 in set, 2 not in set, 3 double suffix
    };
    const p6_gen = gen.structure(P6Input, .{
        .mode = gen.intRange(u8, 0, 3),
    });

    try minish.check(testing.allocator, p6_gen, struct {
        fn prop(inp: P6Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: [1]loader.SequenceElement = undefined;
            const cap = loader.Capture{ .field_name = "name", .position = 0, .suffix_set = "!?" };
            var caps: [1]loader.Capture = undefined;
            const patterns = &[_]loader.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            const src_items: [3]TestTokenItem = switch (inp.mode) {
                0 => .{ tokenItem(.identifier, "foo"), .{ .kind = .symbol, .text = "" }, .{ .kind = .symbol, .text = "" } },
                1 => .{ tokenItem(.identifier, "foo"), tokenItem(.operator, "!"), .{ .kind = .symbol, .text = "" } },
                2 => .{ tokenItem(.identifier, "foo"), .{ .kind = .symbol, .text = "." }, .{ .kind = .symbol, .text = "" } },
                else => .{ tokenItem(.identifier, "foo"), tokenItem(.operator, "!"), tokenItem(.operator, "!") },
            };
            const expected_value: []const u8 = switch (inp.mode) {
                0 => "foo",
                1 => "foo!",
                2 => "foo",
                else => "foo!",
            };
            const count: usize = switch (inp.mode) {
                0 => 1,
                1 => 2,
                2 => 2,
                else => 3,
            };
            const items = src_items[0..count];
            const stream = try buildStream(alloc, items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), result.len);
            try testing.expectEqualStrings(expected_value, result[0].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 7: confidence is contributed once regardless of span length
// **Validates: Requirements 5.1, 5.2, 5.3**
test "property: confidence is contributed once regardless of span length" {
    const P7Input = struct {
        segments: u8,
    };
    const p7_gen = gen.structure(P7Input, .{
        .segments = gen.intRange(u8, 2, 4),
    });

    try minish.check(testing.allocator, p7_gen, struct {
        fn prop(inp: P7Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq_span: [1]loader.SequenceElement = undefined;
            var seq_bare: [1]loader.SequenceElement = undefined;
            const cap_span = loader.Capture{ .field_name = "name", .position = 0, .separator = "." };
            const cap_bare = loader.Capture{ .field_name = "name", .position = 0 };
            var caps_span: [1]loader.Capture = undefined;
            var caps_bare: [1]loader.Capture = undefined;
            const patterns_span = &[_]loader.Pattern{capturePattern(&seq_span, &caps_span, cap_span)};
            const patterns_bare = &[_]loader.Pattern{capturePattern(&seq_bare, &caps_bare, cap_bare)};
            const auto_span = try compiler.compile(patterns_span, alloc);
            const auto_bare = try compiler.compile(patterns_bare, alloc);

            var items_span: std.ArrayList(TestTokenItem) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) try items_span.append(alloc, TestTokenItem{ .kind = .symbol, .text = "." });
                try items_span.append(alloc, tokenItem(.identifier, "x"));
            }
            const stream_span = try buildStream(alloc, items_span.items);
            const res_span = try parse(.{ .automaton = auto_span, .tokens = stream_span.tokens, .source = stream_span.source, .patterns = patterns_span, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            const items_bare = [_]TestTokenItem{tokenItem(.identifier, "x")};
            const stream_bare = try buildStream(alloc, &items_bare);
            const res_bare = try parse(.{ .automaton = auto_bare, .tokens = stream_bare.tokens, .source = stream_bare.source, .patterns = patterns_bare, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);

            try testing.expectEqual(@as(usize, 1), res_span.len);
            try testing.expectEqual(@as(usize, 1), res_bare.len);
            try testing.expectApproxEqRel(res_bare[0].confidence, res_span[0].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Property 8: single-token backward compatibility is byte-identical
// **Validates: Requirements 4.4, 8.1, 8.2, 8.3**
test "property: single-token backward compatibility is byte-identical" {
    const P8Input = struct {
        value: []const u8,
    };
    const p8_gen = gen.structure(P8Input, .{
        .value = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    });

    try minish.check(testing.allocator, p8_gen, struct {
        fn prop(inp: P8Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            var seq: [1]loader.SequenceElement = undefined;
            const cap = loader.Capture{ .field_name = "name", .position = 0 };
            var caps: [1]loader.Capture = undefined;
            const patterns = &[_]loader.Pattern{capturePattern(&seq, &caps, cap)};
            const automaton = try compiler.compile(patterns, alloc);

            // A bare capture captures exactly one token even when separator-like bytes follow.
            const items = [_]TestTokenItem{ tokenItem(.identifier, inp.value), .{ .kind = .symbol, .text = "." }, tokenItem(.identifier, "B") };
            const stream = try buildStream(alloc, &items);
            const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            // Two identifier matches: first is the bare capture of inp.value; second is "B".
            try testing.expectEqual(@as(usize, 2), result.len);
            try testing.expectEqualStrings(inp.value, result[0].captures[0].value);
            try testing.expectEqual(stream.tokens[0].end, result[0].end);
            try testing.expectEqualStrings("B", result[1].captures[0].value);
        }
    }.prop, .{ .num_runs = 100 });
}

fn scanEnv(tokens: []const Token, source: []const u8, stats: *ScanStats, alloc: std.mem.Allocator, scan: *scan_index.ScanCache) !BufferEnv {
    return .{
        .patterns = &.{},
        .tokens = tokens,
        .source = source,
        .weights = .{},
        .lookback = try LookbackBuffer.init(alloc, 0),
        .block_stack = .{},
        .allocator = alloc,
        .stats = stats,
        .scan = scan,
    };
}

// Feature: multi-token-captures, Property 10: span scan advances the token index monotonically
// **Validates: Requirements 6.1, 6.2, 6.3**

test "property: span scan advances the token index monotonically" {
    const P10Input = struct {
        segments: u8,
        sep_idx: u8,
    };
    const seps10 = [_][]const u8{ ".", "::" };
    const p10_gen = gen.structure(P10Input, .{
        .segments = gen.intRange(u8, 2, 4),
        .sep_idx = gen.intRange(u8, 0, seps10.len - 1),
    });

    try minish.check(testing.allocator, p10_gen, struct {
        fn prop(inp: P10Input) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var items: std.ArrayList(TestTokenItem) = .empty;
            for (0..inp.segments) |k| {
                if (k > 0) {
                    if (seps10[inp.sep_idx].len == 1) {
                        try items.append(alloc, TestTokenItem{ .kind = .symbol, .text = seps10[inp.sep_idx] });
                    } else {
                        try items.append(alloc, tokenItem(.operator, ":"));
                        try items.append(alloc, tokenItem(.operator, ":"));
                    }
                }
                try items.append(alloc, tokenItem(.identifier, "x"));
            }
            const stream = try buildStream(alloc, items.items);
            var stats: ScanStats = .{};
            var scan_cache: scan_index.ScanCache = .{};
            const scan = spanScan(try scanEnv(stream.tokens, stream.source, &stats, alloc, &scan_cache), 0, seps10[inp.sep_idx], null);
            try testing.expect(scan.next_index >= 1);
            if (scan.next_index < stream.tokens.len) {
                try testing.expect(stream.tokens[scan.next_index].start >= scan.span_end);
            }
            try testing.expectEqual(stream.source.len, scan.span_end);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Per-Pattern Priors (spec: per-pattern-priors) ---

fn priorPattern(seq: *[2]loader.SequenceElement, prior: f32) loader.Pattern {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
    return .{ .type_name = "decl", .sequence = seq, .captures = &.{}, .prior = prior };
}

test "parse: prior 1.0 yields confidence identical to no prior" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_prior: [2]loader.SequenceElement = undefined;
    var seq_bare: [2]loader.SequenceElement = undefined;
    const patterns_prior = &[_]loader.Pattern{priorPattern(&seq_prior, 1.0)};
    const patterns_bare = &[_]loader.Pattern{priorPattern(&seq_bare, 1.0)};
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

test "parse: demoting prior drops match below 0.3" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]loader.SequenceElement = undefined;
    const patterns = &[_]loader.Pattern{priorPattern(&seq, 0.4)};
    const automaton = try compiler.compile(patterns, alloc);

    const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, "x") };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // Evidence ≈ 0.5 × 0.4 = 0.2 < 0.3 → dropped.
    try testing.expectEqual(@as(usize, 0), result.len);

    // Milder prior keeps it visible at reduced confidence.
    const patterns_mild = &[_]loader.Pattern{priorPattern(&seq, 0.8)};
    const auto_mild = try compiler.compile(patterns_mild, alloc);
    const result_mild = try parse(.{ .automaton = auto_mild, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_mild, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result_mild.len);
    try testing.expect(result_mild[0].confidence < 1.0);
    try testing.expect(result_mild[0].confidence >= 0.3);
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

            var seq: [2]loader.SequenceElement = undefined;
            seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
            seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
            const patterns_implicit = &[_]loader.Pattern{.{
                .type_name = "decl",
                .sequence = &seq,
                .captures = &.{},
            }};
            const patterns_explicit = &[_]loader.Pattern{.{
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
            var seq_p: [2]loader.SequenceElement = undefined;
            var seq_b: [2]loader.SequenceElement = undefined;
            const patterns_p = &[_]loader.Pattern{priorPattern(&seq_p, prior)};
            const patterns_b = &[_]loader.Pattern{priorPattern(&seq_b, 1.0)};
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
                // Demoted below threshold: absent.
                try testing.expect(0.3 > res_b[0].confidence * prior);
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
            var seq_p: [2]loader.SequenceElement = undefined;
            var seq_b: [2]loader.SequenceElement = undefined;
            const patterns_p = &[_]loader.Pattern{priorPattern(&seq_p, prior)};
            const patterns_b = &[_]loader.Pattern{priorPattern(&seq_b, 1.0)};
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
            var seq_p: [2]loader.SequenceElement = undefined;
            var seq_b: [2]loader.SequenceElement = undefined;
            const patterns_p = &[_]loader.Pattern{priorPattern(&seq_p, prior)};
            const patterns_b = &[_]loader.Pattern{priorPattern(&seq_b, 1.0)};
            const auto_p = try compiler.compile(patterns_p, alloc);
            const auto_b = try compiler.compile(patterns_b, alloc);

            const items = [_]TestTokenItem{ tokenItem(.identifier, "fn"), tokenItem(.identifier, vals[1]) };
            const stream = try buildStream(alloc, &items);
            const res_b = try parse(.{ .automaton = auto_b, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_b, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            const res_p = try parse(.{ .automaton = auto_p, .tokens = stream.tokens, .source = stream.source, .patterns = patterns_p, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
            try testing.expectEqual(@as(usize, 1), res_b.len);
            const evidence = res_b[0].confidence;
            const final: f32 = std.math.clamp(evidence * prior, 0.0, 1.0);
            if (final < 0.3) {
                try testing.expectEqual(@as(usize, 0), res_p.len);
            } else {
                try testing.expectEqual(@as(usize, 1), res_p.len);
                try testing.expectApproxEqRel(final, res_p[0].confidence, 0.001);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Competing Candidate Emission (spec: competing-candidate-emission) ---

fn makeCandidate(type_name: []const u8, confidence: f32, length: usize, index: usize) CandidateEvent {
    return .{
        .event = .{
            .type_name = type_name,
            .captures = &.{},
            .start = 0,
            .end = length,
            .line = 1,
            .col = 0,
            .confidence = confidence,
        },
        .match_length = length,
        .pattern_index = index,
        .origin_index = 0,
    };
}

fn flushForTest(
    result: *std.ArrayList(StructuralEvent),
    candidates: *std.ArrayList(CandidateEvent),
    collect_alternatives: bool,
    alloc: std.mem.Allocator,
) !void {
    var stats: ScanStats = .{};
    const empty_automaton = try compiler.compile(&.{}, alloc);
    var st: ParseState = .{
        .allocator = alloc,
        .automaton = empty_automaton,
        .tokens = &.{},
        .source = "",
        .patterns = &.{},
        .vocab = null,
        .blocks = .{},
        .weights = .{},
        .resemble = false,
        .collect_alternatives = collect_alternatives,
        .stats = &stats,
        .lookback = try LookbackBuffer.init(alloc, 0),
        .result = result.*,
        .candidates = candidates.*,
    };
    defer {
        result.* = st.result;
        candidates.* = st.candidates;
    }
    _ = try st.flushCandidates(false);
}
test "flushCandidates: not collecting emits winner with no alternatives" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var result: std.ArrayList(StructuralEvent) = .empty;
    var candidates: std.ArrayList(CandidateEvent) = .empty;
    try candidates.append(alloc, makeCandidate("a", 0.6, 2, 0));
    try candidates.append(alloc, makeCandidate("b", 0.9, 3, 1));
    try flushForTest(&result, &candidates, false, alloc);
    try testing.expectEqual(@as(usize, 1), result.items.len);
    try testing.expectEqualStrings("b", result.items[0].type_name);
    try testing.expectEqual(@as(usize, 0), result.items[0].alternatives.len);
}

test "flushCandidates: collecting emits winner with ranked alternatives" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var result: std.ArrayList(StructuralEvent) = .empty;
    var candidates: std.ArrayList(CandidateEvent) = .empty;
    try candidates.append(alloc, makeCandidate("a", 0.6, 2, 0));
    try candidates.append(alloc, makeCandidate("b", 0.9, 3, 1));
    try candidates.append(alloc, makeCandidate("c", 0.9, 2, 2));
    try flushForTest(&result, &candidates, true, alloc);
    try testing.expectEqual(@as(usize, 1), result.items.len);
    try testing.expectEqualStrings("b", result.items[0].type_name);
    try testing.expectEqual(@as(usize, 2), result.items[0].alternatives.len);
    try testing.expectEqualStrings("c", result.items[0].alternatives[0].type_name);
    try testing.expectEqualStrings("a", result.items[0].alternatives[1].type_name);
}

// Feature: competing-candidate-emission, Property 2: Winner unchanged by the flag
// **Validates: Requirements 2.4, 9.3**
test "property: winner unchanged by the flag" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 1, 10),
        gen.intRange(u8, 0, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var candidates: std.ArrayList(CandidateEvent) = .empty;
            try candidates.append(alloc, makeCandidate("x", @as(f32, @floatFromInt(vals[0])) / 100.0, vals[1], vals[2]));
            try candidates.append(alloc, makeCandidate("y", 0.5, 2, 3));
            try candidates.append(alloc, makeCandidate("z", 0.8, 4, 5));

            const expected = selectBestCandidate(candidates.items).?;
            var result: std.ArrayList(StructuralEvent) = .empty;
            try flushForTest(&result, &candidates, true, alloc);
            try testing.expectEqual(@as(usize, 1), result.items.len);
            try testing.expectEqualStrings(expected.event.type_name, result.items[0].type_name);
            try testing.expectApproxEqRel(expected.event.confidence, result.items[0].confidence, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: competing-candidate-emission, Property 3: Alternatives completeness
// **Validates: Requirements 3.1, 3.4, 3.5**
test "property: alternatives completeness" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 1, 10),
        gen.intRange(u8, 0, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var candidates: std.ArrayList(CandidateEvent) = .empty;
            try candidates.append(alloc, makeCandidate("n", 0.4, 1, 0));
            try candidates.append(alloc, makeCandidate("a", @as(f32, @floatFromInt(vals[0])) / 100.0, vals[1], vals[2]));
            try candidates.append(alloc, makeCandidate("z", 0.8, 4, 5));

            var result: std.ArrayList(StructuralEvent) = .empty;
            try flushForTest(&result, &candidates, true, alloc);
            try testing.expectEqual(@as(usize, 1), result.items.len);
            const ev = &result.items[0];
            try testing.expectEqual(@as(usize, 2), ev.alternatives.len);
            for (ev.alternatives) |alt| {
                try testing.expect(!std.mem.eql(u8, alt.type_name, ev.type_name));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: competing-candidate-emission, Property 4: Alternatives ordering
// **Validates: Requirements 4.1, 4.2**
test "property: alternatives ordering" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 1, 10),
        gen.intRange(u8, 0, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var candidates: std.ArrayList(CandidateEvent) = .empty;
            try candidates.append(alloc, makeCandidate("n", 0.4, 1, 0));
            try candidates.append(alloc, makeCandidate("a", @as(f32, @floatFromInt(vals[0])) / 100.0, vals[1], vals[2]));
            try candidates.append(alloc, makeCandidate("z", 0.8, 4, 5));

            var result: std.ArrayList(StructuralEvent) = .empty;
            try flushForTest(&result, &candidates, true, alloc);
            const ev = result.items[0];
            // Winner ranks ahead of every alternative.
            for (ev.alternatives) |alt| {
                try testing.expect(alt.confidence <= ev.confidence);
            }
            // Alternatives non-increasing in confidence.
            for (ev.alternatives[1..], 0..) |alt, i| {
                try testing.expect(alt.confidence <= ev.alternatives[i].confidence);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Composable Matcher Model (spec: composable-matcher-model) ---

// Feature: composable-matcher-model, Unit: typed captures and string wildcard
// **Validates: Requirements 3.5, 4.2, 4.3**
test "parse: typed captures record number and string text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        var seq: [1]loader.SequenceElement = undefined;
        seq[0] = .{ .matcher = .{ .kind = .{ .one = .number }, .capture = .{ .field_name = "n", .position = 0 } } };
        const patterns = &[_]loader.Pattern{.{
            .type_name = "num",
            .sequence = &seq,
            .captures = &.{.{ .field_name = "n", .position = 0 }},
        }};
        const automaton = try compiler.compile(patterns, alloc);
        const items = [_]TestTokenItem{tokenItem(.number, "42")};
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("42", result[0].captures[0].value);
    }
    {
        var seq: [1]loader.SequenceElement = undefined;
        seq[0] = .{ .matcher = .{ .kind = .{ .one = .string }, .capture = .{ .field_name = "s", .position = 0 } } };
        const patterns = &[_]loader.Pattern{.{
            .type_name = "msg",
            .sequence = &seq,
            .captures = &.{.{ .field_name = "s", .position = 0 }},
        }};
        const automaton = try compiler.compile(patterns, alloc);
        const items = [_]TestTokenItem{.{ .kind = .string, .text = "\"hi\"" }};
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        try testing.expectEqualStrings("\"hi\"", result[0].captures[0].value);
    }
    {
        // string wildcard matches a string token; a number token does not.
        var seq: [1]loader.SequenceElement = undefined;
        seq[0] = .{ .matcher = .{ .kind = .{ .one = .string } } };
        const patterns = &[_]loader.Pattern{.{
            .type_name = "any_str",
            .sequence = &seq,
            .captures = &.{},
        }};
        const automaton = try compiler.compile(patterns, alloc);
        const items = [_]TestTokenItem{.{ .kind = .string, .text = "\"x\"" }};
        const stream = try buildStream(alloc, &items);
        const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len);
        const items2 = [_]TestTokenItem{tokenItem(.number, "7")};
        const stream2 = try buildStream(alloc, &items2);
        const result2 = try parse(.{ .automaton = automaton, .tokens = stream2.tokens, .source = stream2.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result2.len);
    }
}

// --- plain-toml-capture-tables count scan tests ---

fn countSpec(field: []const u8, open: []const u8, close: []const u8, separator: []const u8) loader.CountSpec {
    return .{ .field = field, .open = open, .close = close, .separator = separator };
}

fn tokensFromTexts(texts: []const []const u8) ![]Token {
    const tokens = try testing.allocator.alloc(Token, texts.len);
    var pos: usize = 0;
    for (texts, 0..) |t, i| {
        tokens[i] = .{ .kind = .identifier, .start = pos, .end = pos + t.len, .line = 1, .col = pos };
        pos += t.len;
    }
    return tokens;
}

fn countTest(tokens: []const Token, source: []const u8, search_from: usize, spec: loader.CountSpec, expected: u32) !void {
    const result = countRegionScan(tokens, source, search_from, spec);
    try testing.expectEqual(expected, result.count);
}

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
    const grammar = try loader.parseGrammar(grammar_source, alloc);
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
    const grammar = try loader.parseGrammar(grammar_source, alloc);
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
        const plain = try loader.parseGrammar(plain_source, alloc);
        const plain_auto = try compiler.compile(plain.patterns, alloc);
        const src = "fn add(a, b)";
        const tokens = try presetTokens(alloc, src, plain.keyword_table, plain.comments);
        const result = try parse(.{ .automaton = plain_auto, .tokens = tokens, .source = src, .patterns = plain.patterns, .vocab = &plain.tokens, .blocks = plain.blocks, .weights = plain.weights, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result[0].int_fields.len);
    }
}

// --- region-extent scan tests ---

fn extentSpecBalanced(field: []const u8, open: []const u8, close: []const u8) loader.ExtentSpec {
    return .{ .field = field, .mode = .{ .balanced = .{ .open = open, .close = close } } };
}

fn extentSpecTerminator(field: []const u8, terminator: []const u8, at_column: ?u16) loader.ExtentSpec {
    return .{ .field = field, .mode = .{ .terminator = .{ .terminator = terminator, .at_column = at_column } } };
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
    const grammar = try loader.parseGrammar(grammar_source, alloc);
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
    const grammar = try loader.parseGrammar(grammar_source, alloc);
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
            const grammar = try loader.parseGrammar(grammar_source, alloc);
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
            const g1 = try loader.parseGrammar(with_extent, alloc);
            const g2 = try loader.parseGrammar(without_extent, alloc);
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
            const grammar = try loader.parseGrammar(grammar_source, alloc);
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
// --- engine-linear-candidate-scan: characterization tests (Property 2) ---
// These pin the output of the engine as observed BEFORE the linear-scan fix.
// Literals were captured by parsing the sources below with `parse` on the
// unchanged engine and printing every event field (type, start, end, line,
// col, confidence, captures, int fields, alternatives). They must keep
// passing, unedited, after the refactor and the fix.
const CharRun = struct {
    tokens: []const Token,
    events: []const StructuralEvent,
};
fn charParse(alloc: std.mem.Allocator, grammar_source: []const u8, src: []const u8, resemble: bool, collect_alternatives: bool) !CharRun {
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
    const events = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = resemble, .collect_alternatives = collect_alternatives }, alloc);
    return .{ .tokens = tokens, .events = events };
}
fn expectCharEvent(ev: StructuralEvent, type_name: []const u8, start: usize, end: usize, line: usize, col: usize) !void {
    try testing.expectEqualStrings(type_name, ev.type_name);
    try testing.expectEqual(start, ev.start);
    try testing.expectEqual(end, ev.end);
    try testing.expectEqual(line, ev.line);
    try testing.expectEqual(col, ev.col);
    try testing.expectEqual(@as(?usize, null), ev.block_start);
}
fn expectCharInt(ev: StructuralEvent, k: usize, field: []const u8, value: u32) !void {
    try testing.expectEqualStrings(field, ev.int_fields[k].field_name);
    try testing.expectEqual(value, ev.int_fields[k].value);
}
/// The line the tokenizer stamped on the token that starts at `start`.
fn charTokenLine(tokens: []const Token, start: usize) !usize {
    for (tokens) |t| if (t.start == start) return t.line;
    return error.TestUnexpectedResult;
}
// Count tables scan for the next `(`..`)` group after the matched name, so
// the pattern stops before the paren.
const char_fn_grammar =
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
test "characterize: many matches keep exact line, col, offsets and integer fields" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var buf: [1024]u8 = undefined;
    var w: usize = 0;
    var i: usize = 0;
    while (i < 50) : (i += 1) {
        const line = try std.fmt.bufPrint(buf[w..], "fn f{d:0>2}(a, b) {{}}\n", .{i});
        w += line.len;
    }
    const run = try charParse(alloc, char_fn_grammar, buf[0..w], false, false);
    try testing.expectEqual(@as(usize, 50), run.events.len);
    // First, middle and last events, as literals (captured from the unchanged engine).
    try expectCharEvent(run.events[0], "fn", 0, 6, 1, 0);
    try testing.expectEqualStrings("f00", run.events[0].captures[0].value);
    try testing.expectEqual(@as(usize, 2), run.events[0].int_fields.len);
    try expectCharInt(run.events[0], 0, "args", 2);
    try expectCharInt(run.events[0], 1, "body", 15);
    try expectCharEvent(run.events[25], "fn", 400, 406, 26, 0);
    try testing.expectEqualStrings("f25", run.events[25].captures[0].value);
    try expectCharInt(run.events[25], 0, "args", 2);
    try expectCharInt(run.events[25], 1, "body", 415);
    try expectCharEvent(run.events[49], "fn", 784, 790, 50, 0);
    try testing.expectEqualStrings("f49", run.events[49].captures[0].value);
    try expectCharInt(run.events[49], 0, "args", 2);
    try expectCharInt(run.events[49], 1, "body", 799);
    // Every event follows the observed 16-byte line stride.
    for (run.events, 0..) |ev, k| {
        try expectCharEvent(ev, "fn", 16 * k, 16 * k + 6, k + 1, 0);
        try expectCharInt(ev, 0, "args", 2);
        try expectCharInt(ev, 1, "body", @intCast(16 * k + 15));
        try testing.expectEqual(@as(f32, 1.0), ev.confidence);
    }
}
test "characterize: multi-line tokens before a match leave line equal to the tokenizer stamp" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const src = "/* a\nb\nc */\nfn f1(x) {}\n\"s1\ns2\"\nfn f2(y, z) {}\n/* q\n*/ fn f3() {}";
    const run = try charParse(alloc, char_fn_grammar, src, false, false);
    try testing.expectEqual(@as(usize, 3), run.events.len);
    try expectCharEvent(run.events[0], "fn", 12, 17, 4, 0);
    try expectCharInt(run.events[0], 0, "args", 1);
    try expectCharInt(run.events[0], 1, "body", 23);
    try expectCharEvent(run.events[1], "fn", 32, 37, 7, 0);
    try expectCharInt(run.events[1], 0, "args", 2);
    try expectCharInt(run.events[1], 1, "body", 46);
    try expectCharEvent(run.events[2], "fn", 55, 60, 9, 3);
    try expectCharInt(run.events[2], 0, "args", 0);
    try expectCharInt(run.events[2], 1, "body", 65);
    for (run.events) |ev| try testing.expectEqual(try charTokenLine(run.tokens, ev.start), ev.line);
}
test "characterize: match at EOF without trailing newline; unclosed extent is source.len" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // Unclosed `{` runs to the end of the source (length 20).
    const unclosed = "fn a(x) {}\nfn b(y) {";
    const r1 = try charParse(alloc, char_fn_grammar, unclosed, false, false);
    try testing.expectEqual(@as(usize, 2), r1.events.len);
    try expectCharEvent(r1.events[0], "fn", 0, 4, 1, 0);
    try expectCharInt(r1.events[0], 0, "args", 1);
    try expectCharInt(r1.events[0], 1, "body", 10);
    try expectCharEvent(r1.events[1], "fn", 11, 15, 2, 0);
    try expectCharInt(r1.events[1], 0, "args", 1);
    try expectCharInt(r1.events[1], 1, "body", unclosed.len);
    // The match itself ends at EOF.
    const r2 = try charParse(alloc, char_fn_grammar, "fn e", false, false);
    try testing.expectEqual(@as(usize, 1), r2.events.len);
    try expectCharEvent(r2.events[0], "fn", 0, 4, 1, 0);
    try expectCharInt(r2.events[0], 0, "args", 0);
    try expectCharInt(r2.events[0], 1, "body", 4);
    // The last matched token is followed by one more token at EOF.
    const r3 = try charParse(alloc, char_fn_grammar, "fn d(", false, false);
    try testing.expectEqual(@as(usize, 1), r3.events.len);
    try expectCharEvent(r3.events[0], "fn", 0, 4, 1, 0);
    try expectCharInt(r3.events[0], 0, "args", 0);
    try expectCharInt(r3.events[0], 1, "body", 5);
}
test "characterize: optional-skip path computes integer fields via bufferCandidateWithMinEvidence" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar_source =
        \\[keywords]
        \\function = ["fn"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER", "(?"]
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
    const run = try charParse(alloc, grammar_source, "fn add + 1\nfn sub(a, b) { x }\nfn mul\n", false, false);
    // Kept: 3 events, not HEAD's 2. `fn mul` at EOF has every required element matched, so it
    // is now a full event (absent optional tail), the same label the skip path gives `fn add`.
    try testing.expectEqual(@as(usize, 3), run.events.len);
    // `fn add` followed by `+`: the optional `(` is absent (skip path).
    try expectCharEvent(run.events[0], "fn", 0, 6, 1, 0);
    try testing.expectApproxEqAbs(@as(f32, 0.7778), run.events[0].confidence, 0.0001);
    try testing.expectEqualStrings("add", run.events[0].captures[0].value);
    try expectCharInt(run.events[0], 0, "args", 2);
    try expectCharInt(run.events[0], 1, "body", 29);
    try expectCharEvent(run.events[1], "fn", 11, 18, 2, 0);
    try testing.expectEqual(@as(f32, 1.0), run.events[1].confidence);
    try testing.expectEqualStrings("sub", run.events[1].captures[0].value);
    // Start rule: the matched "(" is the counted pair (the count was 0 when the scan began after it).
    try expectCharInt(run.events[1], 0, "args", 2);
    try expectCharInt(run.events[1], 1, "body", 29);
    // `fn mul` at EOF: only the optional `(` is missing, so the event is full (no partial keys).
    try testing.expect(!run.events[2].partial);
    try expectCharEvent(run.events[2], "fn", 30, 36, 3, 0);
    try testing.expectApproxEqAbs(@as(f32, 0.7778), run.events[2].confidence, 0.0001);
    try testing.expectEqualStrings("mul", run.events[2].captures[0].value);
    try expectCharInt(run.events[2], 0, "args", 0);
    try expectCharInt(run.events[2], 1, "body", 37);
}
test "characterize: suffix span capture followed by a straddling literal token keeps the start >= end scan rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar_source =
        \\[keywords]
        \\function = ["def"]
        \\
        \\[tokens]
        \\ident =  { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\ne = { choice = [{ text = "!=" }] }
        \\semi = { choice = [{ text = ";" }] }
        \\
        \\[[patterns]]
        \\type = "def"
        \\sequence = ["def", "$n:ident"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\suffix = "!"
        \\
        \\[[patterns.extent]]
        \\field = "stop"
        \\terminator = ";"
    ;
    // In `foo!=bar` the suffix `!` is absorbed into the capture (end 8) while
    // the `!=` token (7..9) straddles that end; the scan starts at `bar`.
    const run = try charParse(alloc, grammar_source, "def foo!=bar; def baz!; def q!=z", false, false);
    try testing.expectEqual(@as(usize, 3), run.events.len);
    try expectCharEvent(run.events[0], "def", 0, 8, 1, 0);
    try testing.expectEqualStrings("foo!", run.events[0].captures[0].value);
    try expectCharInt(run.events[0], 0, "stop", 13);
    try expectCharEvent(run.events[1], "def", 14, 22, 1, 14);
    try testing.expectEqualStrings("baz!", run.events[1].captures[0].value);
    try expectCharInt(run.events[1], 0, "stop", 23);
    try expectCharEvent(run.events[2], "def", 24, 30, 1, 24);
    try testing.expectEqualStrings("q!", run.events[2].captures[0].value);
    try expectCharInt(run.events[2], 0, "stop", 32);
}
test "characterize: --resemble alternatives across several regions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar_source =
        \\[[patterns]]
        \\type = "literal"
        \\sequence = ["hexlit"]
        \\
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number"]
        \\
        \\[tokens]
        \\hexlit = { choice = [{ text = "0x01" }, { text = "0b10" }, { text = "0x02" }, { text = "0x03" }] }
        \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
    ;
    const run = try charParse(alloc, grammar_source, "0x01 0b10 42\n0x02\n\n0x03 7 0x01", true, true);
    try testing.expectEqual(@as(usize, 7), run.events.len);
    const Exp = struct { type_name: []const u8, start: usize, end: usize, line: usize, col: usize, alt_conf: f32 };
    const expected = [_]Exp{
        .{ .type_name = "literal", .start = 0, .end = 4, .line = 1, .col = 0, .alt_conf = 0.8333 },
        .{ .type_name = "literal", .start = 5, .end = 9, .line = 1, .col = 5, .alt_conf = 0.8333 },
        .{ .type_name = "num", .start = 10, .end = 12, .line = 1, .col = 10, .alt_conf = 1.0 },
        .{ .type_name = "literal", .start = 13, .end = 17, .line = 2, .col = 0, .alt_conf = 0.8333 },
        .{ .type_name = "literal", .start = 19, .end = 23, .line = 4, .col = 0, .alt_conf = 0.8333 },
        .{ .type_name = "num", .start = 24, .end = 25, .line = 4, .col = 5, .alt_conf = 1.0 },
        .{ .type_name = "literal", .start = 26, .end = 30, .line = 4, .col = 7, .alt_conf = 0.8333 },
    };
    for (expected, 0..) |x, k| {
        const ev = run.events[k];
        try expectCharEvent(ev, x.type_name, x.start, x.end, x.line, x.col);
        try testing.expectEqual(@as(f32, 1.0), ev.confidence);
        try testing.expectEqual(@as(usize, 1), ev.alternatives.len);
        try testing.expectEqualStrings("number", ev.alternatives[0].type_name);
        try testing.expectEqual(events_mod.CandidateSource.resemblance, ev.alternatives[0].source);
        try testing.expectApproxEqAbs(x.alt_conf, ev.alternatives[0].confidence, 0.0001);
    }
}
const unit_tokens = [_]Token{
    .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
    .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    .{ .kind = .operator, .start = 6, .end = 8, .line = 1, .col = 6 },
    .{ .kind = .identifier, .start = 9, .end = 10, .line = 1, .col = 9 },
};
test "originAt: first, middle, last token and after a multi-line string" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const o0 = originAt(&unit_tokens, 0);
    try testing.expectEqual(MatchOrigin{ .token_index = 0, .start = 0, .line = 1, .col = 0 }, o0);
    const o2 = originAt(&unit_tokens, 2);
    try testing.expectEqual(MatchOrigin{ .token_index = 2, .start = 6, .line = 1, .col = 6 }, o2);
    const o3 = originAt(&unit_tokens, 3);
    try testing.expectEqual(MatchOrigin{ .token_index = 3, .start = 9, .line = 1, .col = 9 }, o3);

    const src = "fn a\n\"p\nq\" b\nc";
    const toks = try presetTokens(alloc, src, null, presetComments());
    var seen_b = false;
    var seen_c = false;
    for (toks, 0..) |t, i| {
        const o = originAt(toks, i);
        try testing.expectEqual(i, o.token_index);
        try testing.expectEqual(t.start, o.start);
        try testing.expectEqual(t.line, o.line);
        try testing.expectEqual(t.col, o.col);
        if (std.mem.eql(u8, src[t.start..t.end], "b")) {
            try testing.expectEqual(@as(usize, 3), o.line);
            seen_b = true;
        }
        if (std.mem.eql(u8, src[t.start..t.end], "c")) {
            try testing.expectEqual(@as(usize, 4), o.line);
            seen_c = true;
        }
    }
    try testing.expect(seen_b and seen_c);
}
test "scanStartIndex: next token, straddler and end of stream" {
    var stats: ScanStats = .{};
    // Next token directly after the last matched token (tail = token 1).
    try testing.expectEqual(@as(usize, 2), scanStartIndex(true, &unit_tokens, .{ .end = 6, .index = 1 }, &stats));
    // Tail ends inside token 2 (straddler): the walk lands on the token after it.
    try testing.expectEqual(@as(usize, 3), scanStartIndex(true, &unit_tokens, .{ .end = 7, .index = 1 }, &stats));
    // Tail is the last token: nothing starts at or after its end.
    try testing.expectEqual(unit_tokens.len, scanStartIndex(true, &unit_tokens, .{ .end = 10, .index = 3 }, &stats));
    // The forward walk counts only the tokens from the tail index on.
    try testing.expectEqual(@as(usize, 2 + 3 + 1), stats.scan_start_visits);
    try testing.expectEqual(@as(usize, 0), scanStartIndex(true, &.{}, .{ .end = 0, .index = 0 }, &stats));
}
test "regionTokenRange: start, EOF, single-token and straddling regions" {
    var stats: ScanStats = .{};
    const at_start = regionTokenRange(true, &unit_tokens, 0, .{ .start = 0, .end = 2 }, &stats);
    try testing.expectEqual(TokenRange{ .begin = 0, .end = 1 }, at_start);
    const at_eof = regionTokenRange(true, &unit_tokens, 3, .{ .start = 9, .end = 10 }, &stats);
    try testing.expectEqual(TokenRange{ .begin = 3, .end = 4 }, at_eof);
    const single = regionTokenRange(true, &unit_tokens, 1, .{ .start = 3, .end = 6 }, &stats);
    try testing.expectEqual(TokenRange{ .begin = 1, .end = 2 }, single);
    const straddle = regionTokenRange(true, &unit_tokens, 2, .{ .start = 7, .end = 9 }, &stats);
    try testing.expectEqual(TokenRange{ .begin = 2, .end = 3 }, straddle);
    const none = regionTokenRange(true, &unit_tokens, 0, .{ .start = 20, .end = 30 }, &stats);
    try testing.expectEqual(TokenRange{ .begin = 0, .end = 0 }, none);
    // The walk starts at the origin token and stops at the first token past the region.
    try testing.expectEqual(@as(usize, 2 + 1 + 2 + 2 + 4), stats.resemble_visits);
}
test "bufferCandidateWithMinEvidence: rejects no required element, otherwise forwards" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "only_optional",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = true },
            },
            .captures = &.{},
        },
        .{
            .type_name = "required",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            },
            .captures = &.{},
        },
    };
    const source = "fn add !! x";
    var stats: ScanStats = .{};
    var scan_cache: scan_index.ScanCache = .{};
    const env = BufferEnv{
        .patterns = patterns,
        .tokens = &unit_tokens,
        .source = source,
        .weights = .{},
        .lookback = try LookbackBuffer.init(alloc, 0),
        .block_stack = .{},
        .allocator = alloc,
        .stats = &stats,
        .scan = &scan_cache,
    };
    const kinds = [_]TokenKind{.keyword};
    const texts = [_][]const u8{"fn"};
    const qualities = [_]MatchQuality{.full_match};
    const view = MatchView{
        .origin = originAt(&unit_tokens, 0),
        .tail = tailAfter(&unit_tokens, 0, null),
        .prev_token = null,
        .kinds = &kinds,
        .texts = &texts,
        .qualities = &qualities,
        .captures = &.{},
        .positions = &.{0},
    };
    var candidates: std.ArrayList(CandidateEvent) = .empty;

    try testing.expect(!try bufferCandidateWithMinEvidence(true, env, &candidates, .{ .type_name = "only_optional", .pattern_index = 0 }, view));
    try testing.expectEqual(@as(usize, 0), candidates.items.len);

    try testing.expect(try bufferCandidateWithMinEvidence(true, env, &candidates, .{ .type_name = "required", .pattern_index = 1 }, view));
    try testing.expectEqual(@as(usize, 1), candidates.items.len);
    const got = candidates.items[0];
    try testing.expectEqualStrings("required", got.event.type_name);
    try testing.expectEqual(@as(usize, 0), got.event.start);
    try testing.expectEqual(@as(usize, 2), got.event.end);
    try testing.expectEqual(@as(usize, 1), got.event.line);
    try testing.expectEqual(@as(usize, 0), got.origin_index);
    try testing.expectEqual(@as(usize, 1), got.pattern_index);
    // bufferCandidate itself accepts the match the wrapper rejected.
    try testing.expect(try bufferCandidate(true, env, &candidates, .{ .type_name = "only_optional", .pattern_index = 0 }, view));
}
fn expectStartsStrictlyIncreasing(source: []const u8, tokens: []const Token) !void {
    var prev_start: ?usize = null;
    for (tokens) |t| {
        try testing.expect(t.start < t.end);
        try testing.expect(t.end <= source.len);
        if (prev_start) |p| try testing.expect(t.start > p);
        prev_start = t.start;
        // Design requirement 2.7: the first token starting at `start` is the
        // token itself, so the recorded line equals the old search result.
        try testing.expectEqual(referenceLine(tokens, t.start), t.line);
    }
}
const char_token_grammar =
    \\[tokens]
    \\word =  { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
    \\q =  { match = [{ text = "'" }, { until = { close = "'", escape = "\\" } }] }
    \\dq =  { match = [{ text = "\"" }, { until = { close = "\"", escape = "\\" } }] }
    \\
    \\[[patterns]]
    \\type = "word"
    \\sequence = ["$name:word"]
;
test "characterize: token starts strictly increase and referenceLine equals the stamped line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const sources = [_][]const u8{
        "",
        "fn a(x) {}\n",
        "/* a\nb */ fn x\n\"s\ns\" y\n\n  z",
        "'a\nb' 'c' \"d\\\"e\nf\" g\r\nh\n\n\n",
        "a\n\n\nb\n  c\n\t\td",
        "// c\n# d\nx // e\n/* f\n\n*/ y",
    };
    const grammar = try loader.parseGrammar(char_token_grammar, alloc);
    for (sources) |src| {
        const default_tokens = try presetTokens(alloc, src, null, presetComments());
        try expectStartsStrictlyIncreasing(src, default_tokens);
        const vocab_tokens = try tv.tokenize(src, &grammar.tokens, null, presetComments(), alloc, null);
        try expectStartsStrictlyIncreasing(src, vocab_tokens);
    }
}
test "property: characterize token-start invariant over generated sources" {
    const src_gen = gen.string(.{ .min_len = 0, .max_len = 64, .charset = .custom, .custom_chars = "\"\"''\\\n\nab (x/*/*//#_9 \t" });
    try minish.check(testing.allocator, src_gen, struct {
        fn prop(source: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const grammar = try loader.parseGrammar(char_token_grammar, alloc);
            const default_tokens = try presetTokens(alloc, source, null, presetComments());
            try expectStartsStrictlyIncreasing(source, default_tokens);
            const block = loader.CommentConfig{ .line_prefixes = &.{"//"}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
            const vocab_tokens = try tv.tokenize(source, &grammar.tokens, null, block, alloc, null);
            try expectStartsStrictlyIncreasing(source, vocab_tokens);
        }
    }.prop, .{ .num_runs = 500 });
}
// Property 1 (bug condition) work-counter tests. They assert that the per-candidate and
// per-region lookups do not start before the match, so each counter grows at most
// linearly: at most 2.5x per doubling of the input. Deterministic (counts, not time).
const CountRun = struct {
    stats: ScanStats,
    candidates: usize,
    tokens: usize,
};
fn countParse(alloc: std.mem.Allocator, grammar_source: []const u8, src: []const u8, resemble: bool) !CountRun {
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
    var stats: ScanStats = .{};
    const cfg: ParseConfig = .{
        .automaton = automaton,
        .tokens = tokens,
        .source = src,
        .patterns = grammar.patterns,
        .vocab = &grammar.tokens,
        .blocks = grammar.blocks,
        .weights = grammar.weights,
        .resemble = resemble,
        .collect_alternatives = resemble,
    };
    const events = try parseImpl(true, cfg, alloc, &stats);
    return .{ .stats = stats, .candidates = events.len, .tokens = tokens.len };
}
fn repeatLines(alloc: std.mem.Allocator, comptime line_fmt: []const u8, n: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < n) : (i += 1) try out.print(alloc, line_fmt, .{i});
    return out.items;
}
const count_n = 200;
const count_grammar_plain =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER"]
;
const count_grammar_resemble =
    \\[[patterns]]
    \\type = "literal"
    \\sequence = ["hexlit"]
    \\
    \\[tokens]
    \\hexlit = { choice = [{ text = "0x01" }] }
    \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
;
test "work counter: line lookup visits stay linear in the number of matches" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var runs: [3]CountRun = undefined;
    for (&runs, 0..) |*r, k| {
        const src = try repeatLines(alloc, "fn f_{d}() void {{}}\n", @as(usize, count_n) << @intCast(k));
        r.* = try countParse(alloc, count_grammar_plain, src, false);
    }
    std.debug.print("\nline_visits: n={d} 2n={d} 4n={d} candidates={d}/{d}/{d}\n", .{ runs[0].stats.line_visits, runs[1].stats.line_visits, runs[2].stats.line_visits, runs[0].candidates, runs[1].candidates, runs[2].candidates });
    for (runs) |r| try testing.expect(r.stats.line_visits <= r.candidates);
    try testing.expect(@as(f64, @floatFromInt(runs[1].stats.line_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[0].stats.line_visits)));
    try testing.expect(@as(f64, @floatFromInt(runs[2].stats.line_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[1].stats.line_visits)));
}
test "work counter: scan start visits stay linear with count and extent tables" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var runs: [3]CountRun = undefined;
    for (&runs, 0..) |*r, k| {
        const src = try repeatLines(alloc, "fn f_{d}() void {{}}\n", @as(usize, count_n) << @intCast(k));
        r.* = try countParse(alloc, char_fn_grammar, src, false);
    }
    std.debug.print("\nscan_start_visits: n={d} 2n={d} 4n={d} candidates={d}/{d}/{d}\n", .{ runs[0].stats.scan_start_visits, runs[1].stats.scan_start_visits, runs[2].stats.scan_start_visits, runs[0].candidates, runs[1].candidates, runs[2].candidates });
    for (runs) |r| try testing.expect(r.stats.scan_start_visits <= r.candidates * 4);
    try testing.expect(@as(f64, @floatFromInt(runs[1].stats.scan_start_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[0].stats.scan_start_visits)));
    try testing.expect(@as(f64, @floatFromInt(runs[2].stats.scan_start_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[1].stats.scan_start_visits)));
}
test "work counter: resemblance region visits stay linear with --resemble" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var runs: [3]CountRun = undefined;
    for (&runs, 0..) |*r, k| {
        const src = try repeatLines(alloc, "0x01 {d}\n", @as(usize, count_n) << @intCast(k));
        r.* = try countParse(alloc, count_grammar_resemble, src, true);
    }
    std.debug.print("\nresemble_visits: n={d} 2n={d} 4n={d} tokens={d}/{d}/{d}\n", .{ runs[0].stats.resemble_visits, runs[1].stats.resemble_visits, runs[2].stats.resemble_visits, runs[0].tokens, runs[1].tokens, runs[2].tokens });
    for (runs) |r| try testing.expect(r.stats.resemble_visits <= r.tokens + 1);
    try testing.expect(@as(f64, @floatFromInt(runs[1].stats.resemble_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[0].stats.resemble_visits)));
    try testing.expect(@as(f64, @floatFromInt(runs[2].stats.resemble_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[1].stats.resemble_visits)));
}
test "work counter: counters are non-zero on match-bearing input" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const src = try repeatLines(alloc, "fn f_{d}() void {{}}\n", count_n);
    const a = try countParse(alloc, char_fn_grammar, src, false);
    try testing.expect(a.candidates > 0);
    try testing.expect(a.stats.line_visits >= a.candidates);
    try testing.expect(a.stats.scan_start_visits > 0);
    const rsrc = try repeatLines(alloc, "0x01 {d}\n", count_n);
    const b = try countParse(alloc, count_grammar_resemble, rsrc, true);
    try testing.expect(b.candidates > 0);
    try testing.expect(b.stats.resemble_visits > 0);
}
// --- engine-linear-candidate-scan: task 6 property tests ---
// Fix checking: the work counters stay within the linear bound on generated
// inputs. Preservation: the counting path (reference comparisons live) and the
// production path agree on generated sources over every fixture grammar.
const prop_shape_count = 7;
const prop_grammar_optional =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER", "(?"]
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
const prop_grammar_span =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER"]
    \\
    \\[[patterns.capture]]
    \\field = "n"
    \\separator = "."
    \\suffix = "!?"
    \\
    \\[[patterns.count]]
    \\field = "args"
    \\open = "("
    \\close = ")"
    \\separator = ","
;
const prop_grammar_count_only =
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
const prop_grammar_extent_only =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER"]
    \\
    \\[[patterns.extent]]
    \\field = "body"
    \\open = "{"
    \\close = "}"
;
fn propShapeGrammar(shape: usize) []const u8 {
    return switch (shape) {
        0 => count_grammar_plain,
        1 => char_fn_grammar,
        2 => prop_grammar_count_only,
        3 => prop_grammar_extent_only,
        4 => prop_grammar_optional,
        5 => prop_grammar_span,
        else => count_grammar_resemble,
    };
}
fn propShapeSource(alloc: std.mem.Allocator, shape: usize, k: usize) ![]const u8 {
    return switch (shape) {
        4 => repeatLines(alloc, "fn f_{0d}(a, b) {{ x }}\nfn g_{0d}\n", k),
        5 => repeatLines(alloc, "def a.b_{d}!(x, y) {{}}\n", k),
        6 => repeatLines(alloc, "0x01 {d}\n", k),
        else => repeatLines(alloc, "fn f_{d}(a, b) {{}}\n", k),
    };
}
fn propVisits(r: CountRun) usize {
    return r.stats.line_visits + r.stats.scan_start_visits + r.stats.resemble_visits;
}
test "property: work counters stay within the linear bound on generated many-match inputs" {
    const shape_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 1, 40),
        gen.intRange(u8, 0, prop_shape_count - 1),
    );
    try minish.check(testing.allocator, shape_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const k: usize = vals[0];
            const shape: usize = vals[1];
            const grammar_source = propShapeGrammar(shape);
            const resemble = shape == 6;
            const one = try countParse(alloc, grammar_source, try propShapeSource(alloc, shape, k), resemble);
            const two = try countParse(alloc, grammar_source, try propShapeSource(alloc, shape, 2 * k), resemble);
            for ([_]CountRun{ one, two }) |r| {
                try testing.expect(r.candidates > 0);
                try testing.expect(r.stats.line_visits <= r.candidates);
                try testing.expect(r.stats.scan_start_visits <= r.candidates * 4);
                try testing.expect(r.stats.resemble_visits <= r.tokens + 1);
            }
            const slack: f64 = 8;
            try testing.expect(@as(f64, @floatFromInt(propVisits(two))) <= 2.5 * @as(f64, @floatFromInt(propVisits(one))) + slack);
        }
    }.prop, .{ .num_runs = 150 });
}
const prop_fixture_grammars = [_]struct { name: []const u8, dir: []const u8 }{
    .{ .name = "charset_escape", .dir = "tests/fixtures/grammars" },
    .{ .name = "colliding_function_call", .dir = "tests/fixtures/grammars" },
    .{ .name = "counts", .dir = "tests/fixtures/grammars" },
    .{ .name = "extent_brace", .dir = "tests/fixtures/grammars" },
    .{ .name = "extent_terminator", .dir = "tests/fixtures/grammars" },
    .{ .name = "multiline_span", .dir = "tests/fixtures/grammars" },
    .{ .name = "multiline_span_position", .dir = "tests/fixtures/grammars" },
    .{ .name = "number", .dir = "tests/fixtures/grammars" },
    .{ .name = "resemblance", .dir = "tests/fixtures/grammars" },
    .{ .name = "typed", .dir = "tests/fixtures/grammars" },
    .{ .name = "union", .dir = "tests/fixtures/grammars" },
    .{ .name = "zig", .dir = "tests/fixtures/grammars" },
};
const prop_pieces = [_][]const u8{
    "fn ",             "foo ",      "bar",   "x",   "(",    ")",    "{",       "}",    ",",     "\n", " ", ".", "!", "=",
    "\"two\nlines\" ", "// note\n", "0x01 ", "12 ", "key ", "use ", "struct ", "pub ", "test ",
};
fn expectCapturesEqual(a: []const CaptureEntry, b: []const CaptureEntry) !void {
    try testing.expectEqual(a.len, b.len);
    for (a, b) |x, y| {
        try testing.expectEqualStrings(x.field_name, y.field_name);
        try testing.expectEqualStrings(x.value, y.value);
    }
}
fn expectEventsEqual(a: []const StructuralEvent, b: []const StructuralEvent) !void {
    try testing.expectEqual(a.len, b.len);
    for (a, b) |x, y| {
        try testing.expectEqualStrings(x.type_name, y.type_name);
        try testing.expectEqual(x.start, y.start);
        try testing.expectEqual(x.end, y.end);
        try testing.expectEqual(x.line, y.line);
        try testing.expectEqual(x.col, y.col);
        try testing.expectEqual(x.confidence, y.confidence);
        try testing.expectEqual(x.block_start, y.block_start);
        try expectCapturesEqual(x.captures, y.captures);
        try testing.expectEqual(x.int_fields.len, y.int_fields.len);
        for (x.int_fields, y.int_fields) |p, q| {
            try testing.expectEqualStrings(p.field_name, q.field_name);
            try testing.expectEqual(p.value, q.value);
        }
        try testing.expectEqual(x.alternatives.len, y.alternatives.len);
        for (x.alternatives, y.alternatives) |p, q| {
            try testing.expectEqualStrings(p.type_name, q.type_name);
            try testing.expectEqual(p.confidence, q.confidence);
            try testing.expectEqual(p.source, q.source);
            try expectCapturesEqual(p.captures, q.captures);
        }
    }
}
test "property: counting parse path with reference asserts equals the production parse" {
    const seed_gen = comptime gen.tuple2(
        u16,
        u8,
        gen.intRange(u16, 0, 65535),
        gen.intRange(u8, 0, 60),
    );
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(vals: struct { u16, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            var prng = std.Random.DefaultPrng.init(vals[0]);
            const rnd = prng.random();
            var src: std.ArrayList(u8) = .empty;
            var p: usize = 0;
            while (p < vals[1]) : (p += 1) {
                try src.appendSlice(alloc, prop_pieces[rnd.uintLessThan(usize, prop_pieces.len)]);
            }
            for (prop_fixture_grammars) |g| {
                const path = try std.fmt.allocPrint(alloc, "{s}/{s}.toml", .{ g.dir, g.name });
                const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, alloc, .limited(1 << 20));
                const grammar = try loader.parseGrammar(text, alloc);
                const automaton = try compiler.compile(grammar.patterns, alloc);
                const tokens = try tv.tokenize(src.items, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
                for ([_][2]bool{ .{ false, false }, .{ false, true }, .{ true, false }, .{ true, true } }) |flags| {
                    var stats: ScanStats = .{};
                    const cfg: ParseConfig = .{
                        .automaton = automaton,
                        .tokens = tokens,
                        .source = src.items,
                        .patterns = grammar.patterns,
                        .vocab = &grammar.tokens,
                        .blocks = grammar.blocks,
                        .weights = grammar.weights,
                        .resemble = flags[0],
                        .collect_alternatives = flags[1],
                    };
                    const counted = try parseImpl(true, cfg, alloc, &stats);
                    const plain = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src.items, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = flags[0], .collect_alternatives = flags[1] }, alloc);
                    try expectEventsEqual(plain, counted);
                }
            }
        }
    }.prop, .{ .num_runs = 120 });
}

test "parse: optional terminal preserves next match start" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "ab", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } }, .is_optional = true },
        }, .captures = &.{} },
        .{ .type_name = "xy", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "y" } } },
        }, .captures = &.{} },
    };
    const source = "a x y";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };
    const result = try parse(.{ .automaton = try compiler.compile(patterns, a), .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, a);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("ab", result[0].type_name);
    try testing.expectEqualStrings("xy", result[1].type_name);
}

test "minimum evidence rejects matched optional before unmatched required" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const patterns = &[_]loader.Pattern{.{ .type_name = "p", .sequence = &.{
        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = true },
        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "required" } } },
    }, .captures = &.{} }};
    var stats: ScanStats = .{};
    var scan_cache: scan_index.ScanCache = .{};
    const env = BufferEnv{ .patterns = patterns, .tokens = &unit_tokens, .source = "fn add !! x", .weights = .{}, .lookback = try LookbackBuffer.init(a, 0), .block_stack = .{}, .allocator = a, .stats = &stats, .scan = &scan_cache };
    const view = MatchView{
        .origin = originAt(&unit_tokens, 0),
        .tail = tailAfter(&unit_tokens, 0, null),
        .prev_token = null,
        .kinds = &.{.keyword},
        .texts = &.{"fn"},
        .qualities = &.{.full_match},
        .captures = &.{},
        .positions = &.{0},
    };
    var candidates: std.ArrayList(CandidateEvent) = .empty;
    try testing.expect(!try bufferCandidateWithMinEvidence(true, env, &candidates, .{ .type_name = "p", .pattern_index = 0 }, view));
}

test "partial: EOF after a proper prefix emits one partial event with its counts" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [3]loader.SequenceElement = undefined;
    setKwCaptureParenSeq(&seq, "fn", "name");
    const patterns = &[_]loader.Pattern{.{
        .type_name = "fn_decl",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};
    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(u16, 2), result[0].matched);
    try testing.expectEqual(@as(u16, 3), result[0].total);
    try testing.expectEqualStrings("fn_decl", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 6), result[0].end);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "partial: non-continuable token ends the prefix; retried token starts a full match" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [3]loader.SequenceElement = undefined;
    setKwCaptureParenSeq(&seq, "fn", "name");
    const patterns = &[_]loader.Pattern{.{
        .type_name = "fn_decl",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};
    const automaton = try compiler.compile(patterns, alloc);
    // "fn add" is cut short by the keyword "fn", which starts a complete "fn x (" match.
    const source = "fn add fn x (";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .keyword, .start = 7, .end = 9, .line = 1, .col = 7 },
        .{ .kind = .identifier, .start = 10, .end = 11, .line = 1, .col = 10 },
        .{ .kind = .delimiter, .start = 12, .end = 13, .line = 1, .col = 12 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(u16, 2), result[0].matched);
    try testing.expectEqual(@as(usize, 6), result[0].end);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 7), result[1].start);
    try testing.expectEqual(@as(usize, 13), result[1].end);
    try testing.expectEqualStrings("x", result[1].captures[0].value);
}

test "partial: EOF with only optional elements matched emits nothing (Minimum_Evidence)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [2]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = true };
    seq[1] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    const patterns = &[_]loader.Pattern{.{ .type_name = "p", .sequence = &seq, .captures = &.{} }};
    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "partial: full terminal wins and no partial is emitted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq_a: [2]loader.SequenceElement = undefined;
    var seq_b: [3]loader.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "fn_decl", .sequence = &seq_a, .captures = &.{.{ .field_name = "name", .position = 1 }} },
        .{ .type_name = "fn_call", .sequence = &seq_b, .captures = &.{.{ .field_name = "name", .position = 1 }} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    const plain = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), plain.len);
    try testing.expectEqualStrings("fn_decl", plain[0].type_name);
    try testing.expect(!plain[0].partial);
    try testing.expectEqual(@as(usize, 0), plain[0].alternatives.len);

    const collected = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = true }, alloc);
    try testing.expectEqual(@as(usize, 1), collected.len);
    try testing.expect(!collected[0].partial);
    try testing.expectEqual(@as(usize, 0), collected[0].alternatives.len);
}

test "partial: a partial below the 0.3 confidence floor is dropped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [3]loader.SequenceElement = undefined;
    setKwCaptureParenSeq(&seq, "fn", "name");
    const kept = &[_]loader.Pattern{.{ .type_name = "fn_decl", .sequence = &seq, .captures = &.{.{ .field_name = "name", .position = 1 }}, .prior = 1.0 }};
    const demoted = &[_]loader.Pattern{.{ .type_name = "fn_decl", .sequence = &seq, .captures = &.{.{ .field_name = "name", .position = 1 }}, .prior = 0.35 }};
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    // Control: the same prefix at full prior is emitted (0.7 / 0.9 ≈ 0.78).
    const kept_result = try parse(.{ .automaton = try compiler.compile(kept, alloc), .tokens = tokens, .source = source, .patterns = kept, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), kept_result.len);
    try testing.expect(kept_result[0].partial);

    // Demoted prior: 0.78 * 0.35 ≈ 0.27 is below the floor, so nothing is buffered.
    const demoted_result = try parse(.{ .automaton = try compiler.compile(demoted, alloc), .tokens = tokens, .source = source, .patterns = demoted, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), demoted_result.len);
}

test "partial: optional skip keeps captures at their sequence positions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // fn [pub]? $name "(" : the optional "pub" is absent, so the name sits at matched index 1.
    var seq: [4]loader.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "pub" } }, .is_optional = true };
    seq[2] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 2 } } };
    seq[3] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    const patterns = &[_]loader.Pattern{.{
        .type_name = "fn_decl",
        .sequence = &seq,
        .captures = &.{.{ .field_name = "name", .position = 2 }},
    }};
    const automaton = try compiler.compile(patterns, alloc);
    const source = "fn add ;";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .symbol, .start = 7, .end = 8, .line = 1, .col = 7 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(u16, 2), result[0].matched);
    try testing.expectEqual(@as(u16, 4), result[0].total);
    try testing.expectEqual(@as(usize, 6), result[0].end);
    try testing.expectEqual(@as(usize, 1), result[0].captures.len);
    try testing.expectEqualStrings("name", result[0].captures[0].field_name);
    try testing.expectEqualStrings("add", result[0].captures[0].value);
}

test "selectBestCandidate: full outranks a partial with higher confidence" {
    var partial_c = makeCandidate("partial", 0.9, 3, 0);
    partial_c.partial = true;
    partial_c.event.partial = true;
    const full_c = makeCandidate("full", 0.4, 2, 1);
    const candidates = [_]CandidateEvent{ partial_c, full_c };
    try testing.expectEqualStrings("full", selectBestCandidate(&candidates).?.event.type_name);
    try testing.expect(candidateRanksAhead({}, full_c, partial_c));
    try testing.expect(!candidateRanksAhead({}, partial_c, full_c));
}

// --- partial-parsing noise policy (D1), labels (D2), saturation (D5), linearity (D7) ---
const partial_rule_decl_grammar =
    \\[keywords]
    \\function = ["fn"]
    \\
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["fn", "$n:IDENTIFIER", "("]
;
const partial_rule_relaxed_grammar =
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["fn", "$n:IDENTIFIER", "("]
;
const partial_rule_capture_only_grammar =
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["$x:IDENTIFIER", "("]
;
const partial_rule_capture_punct_grammar =
    \\[keywords]
    \\decl = ["struct"]
    \\
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["$x:IDENTIFIER", "=", "struct"]
;
const partial_rule_exact_ident_grammar =
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["Config:IDENTIFIER", "$n:IDENTIFIER", "("]
;

test "partial rule: a lone capture prefix emits nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const run = try charParse(arena.allocator(), partial_rule_capture_only_grammar, "foo", false, false);
    try testing.expectEqual(@as(usize, 0), run.events.len);
}

test "partial rule: capture plus punctuation prefix emits nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const run = try charParse(arena.allocator(), partial_rule_capture_punct_grammar, "x =", false, false);
    try testing.expectEqual(@as(usize, 0), run.events.len);
}

test "partial rule: keyword plus capture prefix emits a partial 2/3" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const run = try charParse(arena.allocator(), partial_rule_decl_grammar, "fn add", false, false);
    try testing.expectEqual(@as(usize, 1), run.events.len);
    try testing.expect(run.events[0].partial);
    try testing.expectEqual(@as(u16, 2), run.events[0].matched);
    try testing.expectEqual(@as(u16, 3), run.events[0].total);
}

test "partial rule: a relaxed keyword counts as a literal word" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const run = try charParse(arena.allocator(), partial_rule_relaxed_grammar, "fn add", false, false);
    try testing.expectEqual(@as(usize, 1), run.events.len);
    try testing.expect(run.events[0].partial);
    try testing.expectEqual(@as(u16, 2), run.events[0].matched);
}

test "partial rule: an exact-text identifier counts as a literal word" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const run = try charParse(arena.allocator(), partial_rule_exact_ident_grammar, "Config x", false, false);
    try testing.expectEqual(@as(usize, 1), run.events.len);
    try testing.expect(run.events[0].partial);
    try testing.expectEqual(@as(u16, 2), run.events[0].matched);
    try testing.expectEqual(@as(u16, 3), run.events[0].total);
}

test "partial rule: two captures without a literal word emit nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar =
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER", "("]
    ;
    const run = try charParse(arena.allocator(), grammar, "foo bar", false, false);
    try testing.expectEqual(@as(usize, 0), run.events.len);
}

test "partial label: an absent optional tail at EOF is a full event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar =
        \\[keywords]
        \\function = ["fn"]
        \\
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["fn", "$n:IDENTIFIER", "(?"]
    ;
    const run = try charParse(arena.allocator(), grammar, "fn add", false, false);
    try testing.expectEqual(@as(usize, 1), run.events.len);
    try testing.expect(!run.events[0].partial);
    try testing.expectApproxEqAbs(@as(f32, 0.7778), run.events[0].confidence, 0.0001);
}

test "partial label: an optional in the middle leaves an unmatched required element partial" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar =
        \\[keywords]
        \\word = ["a", "b", "c"]
        \\
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["a", "$x:IDENTIFIER", "b?", "c"]
    ;
    const run = try charParse(arena.allocator(), grammar, "a foo b", false, false);
    try testing.expectEqual(@as(usize, 1), run.events.len);
    try testing.expect(run.events[0].partial);
    try testing.expectEqual(@as(u16, 3), run.events[0].matched);
    try testing.expectEqual(@as(u16, 4), run.events[0].total);
}

test "partial label: an all-optional pattern emits nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar =
        \\[keywords]
        \\word = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["a?", "b?"]
    ;
    const run = try charParse(arena.allocator(), grammar, "a", false, false);
    try testing.expectEqual(@as(usize, 0), run.events.len);
}

test "partial label: a full-by-optional and a partial candidate share one region" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar =
        \\[keywords]
        \\function = ["fn"]
        \\
        \\[[patterns]]
        \\type = "opt"
        \\sequence = ["fn", "$n:IDENTIFIER", "(?"]
        \\
        \\[[patterns]]
        \\type = "req"
        \\sequence = ["fn", "$n:IDENTIFIER", "(", ")"]
    ;
    const run = try charParse(arena.allocator(), grammar, "fn add", false, true);
    try testing.expectEqual(@as(usize, 1), run.events.len);
    // The full candidate outranks the partial one, whatever the confidences.
    try testing.expectEqualStrings("opt", run.events[0].type_name);
    try testing.expect(!run.events[0].partial);
    try testing.expectEqual(@as(usize, 1), run.events[0].alternatives.len);
    try testing.expectEqualStrings("req", run.events[0].alternatives[0].type_name);
    try testing.expect(run.events[0].alternatives[0].partial);
}

test "partial: matched and total counts saturate at the u16 maximum" {
    try testing.expectEqual(@as(u16, 5), saturateU16(5));
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), saturateU16(std.math.maxInt(u16)));
    try testing.expectEqual(@as(u16, std.math.maxInt(u16)), saturateU16(70000));
}

test "partial: work counter is linear" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar =
        \\[keywords]
        \\function = ["fn"]
        \\
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["fn", "$n:IDENTIFIER", "("]
    ;
    var runs: [3]CountRun = undefined;
    for (&runs, 0..) |*r, k| {
        const src = try repeatLines(alloc, "fn f_{d}\n", @as(usize, count_n) << @intCast(k));
        r.* = try countParse(alloc, grammar, src, false);
    }
    // One pattern per state: at most one examined pattern per region (one region per line).
    for (runs, 0..) |r, k| {
        try testing.expectEqual(@as(usize, count_n) << @intCast(k), r.candidates);
        try testing.expect(r.stats.partial_visits > 0);
        try testing.expect(r.stats.partial_visits <= r.candidates * 1);
    }
    const v0: f64 = @floatFromInt(runs[0].stats.partial_visits);
    const v1: f64 = @floatFromInt(runs[1].stats.partial_visits);
    const v2: f64 = @floatFromInt(runs[2].stats.partial_visits);
    try testing.expect(v1 / v0 >= 1.5 and v1 / v0 <= 2.5);
    try testing.expect(v2 / v1 >= 1.5 and v2 / v1 <= 2.5);
}

const partial_prop_grammar =
    \\[keywords]
    \\decl = ["fn", "struct"]
    \\
    \\[[patterns]]
    \\type = "function"
    \\sequence = ["fn", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "struct"
    \\sequence = ["$name:IDENTIFIER", "=", "struct"]
    \\
    \\[[patterns]]
    \\type = "tail"
    \\sequence = ["fn", "$name:IDENTIFIER", "(?"]
;
const partial_prop_words = [_][]const u8{ "fn", "add", "(", ")", "=", "struct", "x", ";" };

fn partialPropSource(alloc: std.mem.Allocator, idxs: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (idxs) |ix| {
        try out.appendSlice(alloc, partial_prop_words[ix]);
        try out.append(alloc, ' ');
    }
    return out.items;
}

// Feature: partial-parsing-events, Property 1: every partial event satisfies the noise policy
test "property: partial events carry unique captures, a bounded confidence and two required matches" {
    const idx_gen = comptime gen.list(u8, gen.intRange(u8, 0, partial_prop_words.len - 1), 0, 16);
    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idxs: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const run = try charParse(alloc, partial_prop_grammar, try partialPropSource(alloc, idxs), false, false);
            for (run.events) |ev| {
                try testing.expect(ev.confidence >= 0.3 and ev.confidence <= 1.0);
                for (ev.captures, 0..) |c, i| {
                    for (ev.captures[0..i]) |prev| try testing.expect(!std.mem.eql(u8, prev.field_name, c.field_name));
                }
                if (!ev.partial) continue;
                try testing.expect(ev.matched >= 2);
                try testing.expect(ev.matched < ev.total);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: partial-parsing-events, Property 2: an input made of complete constructs has no partial event
test "property: complete constructs produce no partial event" {
    const count_gen = gen.intRange(u8, 1, 12);
    try minish.check(testing.allocator, count_gen, struct {
        fn prop(n: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const src = try repeatLines(alloc, "fn f{d} ( ) ;\n", n);
            const run = try charParse(alloc, partial_prop_grammar, src, false, false);
            try testing.expect(run.events.len > 0);
            for (run.events) |ev| try testing.expect(!ev.partial);
        }
    }.prop, .{ .num_runs = 100 });
}

test "region_end: set from the pattern extent, null without an extent table" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "fn foo(a) { if (x) { y(); } }";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    const expected = std.mem.lastIndexOfScalar(u8, src, '}').? + 1;
    try testing.expectEqual(@as(?usize, expected), result[0].region_end);

    // A count-only pattern records no region.
    const count_only =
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
    const g2 = try loader.parseGrammar(count_only, alloc);
    const a2 = try compiler.compile(g2.patterns, alloc);
    const r2 = try parse(.{ .automaton = a2, .tokens = tokens, .source = src, .patterns = g2.patterns, .vocab = &g2.tokens, .blocks = g2.blocks, .weights = g2.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), r2.len);
    try testing.expect(r2[0].region_end == null);
}

test "region_end: a partial event records the extent scanned from its matched prefix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER", "(", "x"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "fn add(\n{\n a\n}\nz\n";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(?usize, 14), result[0].region_end);
}
test "region_end: terminator mode records the end of the terminator token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "stop"
        \\terminator = ";"
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "fn foo;\nz";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(@as(?usize, 7), result[0].region_end);
}
test "region_end: a same-type union gives each event its own alternative's region" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar_source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER", "("]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const src = "fn a\nfn b() { }";
    const tokens = try presetTokens(alloc, src, grammar.keyword_table, grammar.comments);
    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    for (result) |e| {
        if (e.start == 0) {
            try testing.expect(e.region_end == null); // first alternative has no extent
        } else if (e.start == 5) {
            try testing.expectEqual(@as(?usize, src.len), e.region_end); // second alternative
        } else {
            return error.UnexpectedStart;
        }
    }
}

// --- doc-comments: visibility (Requirement 3) ---
const doc_fn_grammar =
    \\[keywords]
    \\function = ["fn", "pub"]
    \\[[patterns]]
    \\type = "doc_fn"
    \\sequence = ["doc", "pub", "fn", "$name:IDENTIFIER"]
    \\[comments]
    \\line = ["//"]
    \\[comments.kinds]
    \\doc = ["///"]
;
test "comment kind element: zero weight in max and matched score, confidence 1.0 (Requirement 3.6)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const r = try charParse(arena.allocator(), doc_fn_grammar, "/// d\npub fn f() {}\n", false, false);
    try testing.expectEqual(@as(usize, 1), r.events.len);
    try expectCharEvent(r.events[0], "doc_fn", 0, 14, 1, 0);
    try testing.expectEqual(@as(f32, 1.0), r.events[0].confidence);
}
test "named comment tokens stay invisible when no pattern names them (Requirement 3.2)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g =
        \\[keywords]
        \\function = ["fn", "pub"]
        \\[[patterns]]
        \\type = "two"
        \\sequence = ["pub", "fn", "$name:IDENTIFIER", "("]
        \\[comments.kinds]
        \\doc = ["///"]
    ;
    // A named comment inside the match does not break it.
    const r = try charParse(arena.allocator(), g, "pub fn\n/// d\nf(", false, false);
    try testing.expectEqual(@as(usize, 1), r.events.len);
    try testing.expectEqual(@as(usize, 1), r.events[0].captures.len);
    try testing.expectEqualStrings("f", r.events[0].captures[0].value);
}

// --- doc-comments: CommentRunIndex counters and selection independence (Requirement 4.6, 7) ---
const doc_table_grammar =
    \\[keywords]
    \\function = ["fn"]
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["fn", "$n:IDENTIFIER"]
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "again"
    \\[comments]
    \\line = ["//"]
    \\[comments.kinds]
    \\doc = ["///"]
;
fn namedCommentBytes(tokens: []const Token) usize {
    var n: usize = 0;
    for (tokens) |t| {
        if (t.kind == .comment and t.kind_id > 0) n += t.end - t.start;
    }
    return n;
}
test "comment run counters: one build per distinct key, one lookup per candidate and table, bounded text bytes (Requirement 7.3)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "/// one\n/// two\nfn a fn b\n\nfn c\n/// three\nfn d\n";
    const r = try countParse(a, doc_table_grammar, src, false);
    try testing.expectEqual(@as(usize, 4), r.candidates);
    // Both tables share (kind, join): one index, one pass of tokens.len.
    try testing.expectEqual(r.tokens, r.stats.index_visits);
    // One counted lookup per accepted candidate per table.
    try testing.expectEqual(@as(usize, 4 * 2), r.stats.lookup_count);
    // Each run's text is built once ("one\ntwo", "three").
    try testing.expectEqual(@as(usize, "one\ntwo".len + "three".len), r.stats.comment_run_bytes);
    const grammar = try loader.parseGrammar(doc_table_grammar, a);
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, a, null);
    try testing.expect(r.stats.comment_run_bytes <= namedCommentBytes(tokens));
}
test "comment run counters: adversarial 10 000-line run and 10 000 matches on one line stay linear (Requirement 7.4)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = 10_000;
    var src: std.ArrayList(u8) = .empty;
    for (0..n) |_| try src.appendSlice(a, "/// x\n");
    for (0..n) |_| try src.appendSlice(a, "fn a ");
    const grammar_one =
        \\[keywords]
        \\function = ["fn"]
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER"]
        \\[[patterns.leading_comment]]
        \\kind = "doc"
        \\field = "doc"
        \\[comments.kinds]
        \\doc = ["///"]
    ;
    const r = try countParse(a, grammar_one, src.items, false);
    try testing.expectEqual(@as(usize, n), r.candidates);
    try testing.expectEqual(r.tokens, r.stats.index_visits);
    try testing.expectEqual(@as(usize, n), r.stats.lookup_count);
    // The 10 000-line text is built once: n bytes of "x" plus n - 1 joins.
    try testing.expectEqual(@as(usize, 2 * n - 1), r.stats.comment_run_bytes);
    try testing.expect(r.stats.comment_run_bytes <= n * "/// x".len);
}
test "balanced index counters: stack_ops counted and linear (Requirement 7.3)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const grammar =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["$n:IDENTIFIER"]
        \\position = "start"
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\suffix = "!?"
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    // Thousands of calls: each call pushes and pops its parenthesis once, so the
    // stack work is exactly 2 per call and doubles with the input.
    const calls_small: usize = 2000;
    const calls_large: usize = 4000;
    var small_src: std.ArrayList(u8) = .empty;
    for (0..calls_small) |_| try small_src.appendSlice(a, "f(a, b, c)\n");
    var large_src: std.ArrayList(u8) = .empty;
    for (0..calls_large) |_| try large_src.appendSlice(a, "f(a, b, c)\n");
    const small = try countParse(a, grammar, small_src.items, false);
    const large = try countParse(a, grammar, large_src.items, false);
    try testing.expectEqual(2 * calls_small, small.stats.index_stack_ops);
    try testing.expectEqual(2 * calls_large, large.stats.index_stack_ops);
    try testing.expect(large.stats.index_stack_ops <= 2 * large.tokens);
    // One build per parse, one lookup per candidate.
    try testing.expectEqual(small.tokens, small.stats.index_visits);
    try testing.expectEqual(large.tokens, large.stats.index_visits);
    try testing.expectEqual(calls_small, small.stats.lookup_count);
    try testing.expectEqual(calls_large, large.stats.lookup_count);
    try testing.expectEqual(2 * small.stats.index_stack_ops, large.stats.index_stack_ops);
}
/// `grammar_source` without its `[[patterns.leading_comment]]` tables.
fn withoutLeadingTables(a: std.mem.Allocator, grammar_source: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, grammar_source, '\n');
    var skipping = false;
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "[[patterns.leading_comment]]")) {
            skipping = true;
            continue;
        }
        if (skipping and (std.mem.startsWith(u8, line, "kind") or std.mem.startsWith(u8, line, "field") or std.mem.startsWith(u8, line, "join"))) continue;
        skipping = false;
        try out.appendSlice(a, line);
        try out.append(a, '\n');
    }
    return out.items;
}
const doc_select_grammar =
    \\[keywords]
    \\function = ["fn", "pub"]
    \\[[patterns]]
    \\type = "pub_fn"
    \\sequence = ["pub", "fn", "$n:IDENTIFIER", "("]
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["fn", "$n:IDENTIFIER", "("]
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = " "
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$c:IDENTIFIER", "("]
    \\[comments]
    \\line = ["//"]
    \\[comments.kinds]
    \\doc = ["///"]
;
const doc_select_lines = [_][]const u8{ "/// a", "/// b c", "", "pub fn f(", "fn g(", "pub fn", "h(", "// p", "x /// t" };
fn expectSameSelection(with: []const StructuralEvent, without: []const StructuralEvent) !void {
    try testing.expectEqual(without.len, with.len);
    for (with, without) |x, y| {
        try testing.expectEqualStrings(y.type_name, x.type_name);
        try testing.expectEqual(y.start, x.start);
        try testing.expectEqual(y.end, x.end);
        try testing.expectEqual(y.line, x.line);
        try testing.expectEqual(y.col, x.col);
        try testing.expectEqual(y.confidence, x.confidence);
        try testing.expectEqual(y.partial, x.partial);
        try testing.expectEqual(y.int_fields.len, x.int_fields.len);
        // The pattern's own captures come first and are unchanged; doc fields follow.
        try testing.expect(x.captures.len >= y.captures.len);
        try expectCapturesEqual(y.captures, x.captures[0..y.captures.len]);
        try testing.expectEqual(y.alternatives.len, x.alternatives.len);
        for (x.alternatives, y.alternatives) |ax, ay| {
            try testing.expectEqualStrings(ay.type_name, ax.type_name);
            try testing.expectEqual(ay.confidence, ax.confidence);
            try testing.expectEqual(ay.pattern_index, ax.pattern_index);
        }
    }
}
// Feature: doc-comments, Property 4: doc tables never change which events are selected
test "property: removing every leading comment table leaves the event list unchanged (Requirement 4.6)" {
    try minish.check(testing.allocator, comptime gen.list(u8, gen.intRange(u8, 0, doc_select_lines.len - 1), 0, 16), struct {
        fn prop(picks: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var src: std.ArrayList(u8) = .empty;
            for (picks) |p| {
                try src.appendSlice(a, doc_select_lines[p]);
                try src.append(a, '\n');
            }
            const plain = try withoutLeadingTables(a, doc_select_grammar);
            for ([_]bool{ false, true }) |alts| {
                const with = try charParse(a, doc_select_grammar, src.items, false, alts);
                const without = try charParse(a, plain, src.items, false, alts);
                try expectSameSelection(with.events, without.events);
            }
        }
    }.prop, .{ .num_runs = 300 });
}

// --- Engine overlapping-starts (spec: engine-overlapping-starts) ---

test "parse: rewind after mismatch finds a match starting inside the aborted span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "bx", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqualStrings("bx", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 2), result[1].start);
    try testing.expectEqual(@as(usize, 5), result[1].end);
}

test "parse: rewind after dead-end rejection finds a match at the failing token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // ab = [a, b] with position=start (rejected when origin is not at col 0, dead end).
    // bd = [b, d]
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "ab",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            },
            .captures = &.{},
            .position = .start,
        },
        .{ .type_name = "bd", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "d" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // x a b d  (a is at col 2 so ab is rejected by position=start)
    const source = "x a b d";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("bd", result[0].type_name);
    try testing.expectEqual(@as(usize, 4), result[0].start);
    try testing.expectEqual(@as(usize, 7), result[0].end);
}

test "parse: rewind at end of input finds a match starting inside the open attempt" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "b1", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqualStrings("b1", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 2), result[1].start);
}

test "parse: position-rejected terminal continues to a longer match (prefix-continue)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "short",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            },
            .captures = &.{},
            .position = .start,
        },
        .{ .type_name = "long", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // x a b (a at col 2, not start)
    const source = "x a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("long", result[0].type_name);
    try testing.expectEqual(@as(usize, 2), result[0].start);
}

test "parse: constraint-rejected terminal continues to a longer match (prefix-continue)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "short",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            },
            .captures = &.{},
            .constraints = &.{.{
                .type = .not,
                .depth = 1,
                .field = null,
                .values = &.{"bad"},
            }},
        },
        .{ .type_name = "long", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // bad a b
    const source = "bad a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("long", result[0].type_name);
    try testing.expectEqual(@as(usize, 4), result[0].start);
}

test "parse: block_start is correct after rewind over a block delimiter in the aborted span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // aobq = [a, "{", b, q] - aborts at d (expects q), so { is inside the aborted span.
    // bd   = [b, d]          - starts inside the aborted span and must be found after rewind.
    // cd   = [c, d]          - comes after } and must have no block_start.
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "aobq", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .delimiter }, .text = .{ .exact = "{" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "q" } } },
        }, .captures = &.{} },
        .{ .type_name = "bd", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "d" } } },
        }, .captures = &.{} },
        .{ .type_name = "cd", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "d" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // a { b d } c d
    const source = "a { b d } c d";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .delimiter, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
        .{ .kind = .delimiter, .start = 8, .end = 9, .line = 1, .col = 8 },
        .{ .kind = .keyword, .start = 10, .end = 11, .line = 1, .col = 10 },
        .{ .kind = .keyword, .start = 12, .end = 13, .line = 1, .col = 12 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{ .open = "{", .close = "}" }, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // The aborted attempt keeps its partial (`a { b` matched 3 of 4, buffered at
    // the failing `d`, inside the block). The rewind to `{` re-tracks it once,
    // so `bd` sits in the block opened at offset 2 and `cd` after `}` in none.
    // A stack that kept the first `{` push would push it twice and leave `cd` inside a block.
    try testing.expectEqual(@as(usize, 3), result.len);
    try testing.expectEqualStrings("aobq", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(?usize, 2), result[0].block_start);
    try testing.expectEqualStrings("bd", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqual(@as(usize, 4), result[1].start);
    try testing.expectEqual(@as(?usize, 2), result[1].block_start);
    try testing.expectEqualStrings("cd", result[2].type_name);
    try testing.expectEqual(@as(?usize, null), result[2].block_start);
}

/// Parses `src` with a TOML grammar through the real tokenizer (count mode, so
/// the engine's debug assertions run).
fn parseWithToml(alloc: std.mem.Allocator, grammar_source: []const u8, src: []const u8, alternatives: bool) ![]StructuralEvent {
    const grammar = try loader.parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
    var stats: ScanStats = .{};
    return parseImpl(true, .{
        .automaton = automaton,
        .tokens = tokens,
        .source = src,
        .patterns = grammar.patterns,
        .vocab = &grammar.tokens,
        .blocks = grammar.blocks,
        .weights = grammar.weights,
        .resemble = false,
        .collect_alternatives = alternatives,
    }, alloc, &stats);
}

/// Grammar of the lookback-after-rewind test: `p1 = [v w a q]` fails at the
/// fourth token, `p2 = [a b]` carries a `not` constraint over the last
/// `{depth}` tokens with the value `v`.
fn lookbackGrammar(alloc: std.mem.Allocator, depth: usize) ![]const u8 {
    return std.fmt.allocPrint(alloc,
        \\[keywords]
        \\structure = ["v", "w", "a", "b", "q"]
        \\
        \\[[patterns]]
        \\type = "p1"
        \\sequence = ["v", "w", "a", "q"]
        \\
        \\[[patterns]]
        \\type = "p2"
        \\sequence = ["a", "b"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = {d}
        \\values = ["v"]
    , .{depth});
}

test "parse: a deep not constraint after a rewind sees the forward lookback window" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `v w a b`: p1 matches `v w a` and fails at `b` (partial p1), the rewind
    // resumes at `w`, and p2 matches `a b` at token 2. When p2 buffers, the
    // forward loop's window is `v w a b`, newest last: depth 4 holds `v`
    // (rejected), depth 3 does not (accepted). A rewind that left the first
    // pushes of `w a b` in the window would push `v` out of depth 4.
    const deep = try parseWithToml(alloc, try lookbackGrammar(alloc, 4), "v w a b", false);
    try testing.expectEqual(@as(usize, 1), deep.len);
    try testing.expectEqualStrings("p1", deep[0].type_name);
    try testing.expect(deep[0].partial);

    const shallow = try parseWithToml(alloc, try lookbackGrammar(alloc, 3), "v w a b", false);
    try testing.expectEqual(@as(usize, 2), shallow.len);
    try testing.expectEqualStrings("p1", shallow[0].type_name);
    try testing.expectEqualStrings("p2", shallow[1].type_name);
    try testing.expectEqual(@as(usize, 4), shallow[1].start);
    try testing.expectEqual(@as(usize, 7), shallow[1].end);
}

test "parse: after a span capture the restored previous token is the one the forward loop saw" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `name` captures `A.B` as one span but is rejected (position = start, the
    // span starts at column 2) at a dead end, so the attempt ends and resumes
    // after the span. The forward loop never iterated `.` or `B`, so the token
    // before `q` is `A`: `q_not_a` is rejected, `q_not_b` is buffered.
    const grammar =
        \\[keywords]
        \\structure = ["k", "q"]
        \\
        \\[[patterns]]
        \\type = "name"
        \\sequence = ["$n:IDENTIFIER"]
        \\position = "start"
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\
        \\[[patterns]]
        \\type = "q_not_a"
        \\sequence = ["q"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["A"]
        \\
        \\[[patterns]]
        \\type = "q_not_b"
        \\sequence = ["q"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["B"]
    ;
    const result = try parseWithToml(alloc, grammar, "k A.B q", false);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("q_not_b", result[0].type_name);
}

test "parse: alternatives after rewind report the winner from the rewound attempt" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // abc = [a,b,c] fails at x, rewind finds bx = [b,x].
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "bx", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
        }, .captures = &.{} },
        .{ .type_name = "bx2", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b x";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = true }, alloc);
    // One region per attempt: the aborted attempt's region holds only its
    // partial `abc` (no alternatives); the rewound attempt's region holds `bx`
    // and `bx2` (same sequence, grammar order wins), so `bx2` is `bx`'s only
    // alternative and nothing from the aborted attempt joins it.
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(usize, 0), result[0].alternatives.len);
    try testing.expectEqualStrings("bx", result[1].type_name);
    try testing.expectEqual(@as(usize, 2), result[1].start);
    try testing.expectEqual(@as(usize, 1), result[1].alternatives.len);
    try testing.expectEqualStrings("bx2", result[1].alternatives[0].type_name);
}

test "parse: no premature flush - rejected terminal with outgoing transition does not emit a partial" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // short = [a] position=start (rejected at non-start but has outgoing transition to b).
    // long  = [a, b]
    // Input: x a c  (a at col 2, long fails at c) -> no event at all.
    const patterns = &[_]loader.Pattern{
        .{
            .type_name = "short",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            },
            .captures = &.{},
            .position = .start,
        },
        .{ .type_name = "long", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "x a c";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}

test "parse: no premature flush - a buffered shorter terminal defers to the longer match and survives its failure" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const grammar =
        \\[keywords]
        \\structure = ["a", "b", "c", "x"]
        \\
        \\[[patterns]]
        \\type = "short"
        \\sequence = ["a"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "b", "c"]
        \\
        \\[[patterns]]
        \\type = "bx"
        \\sequence = ["b", "x"]
    ;
    // `short` is buffered at `a` and must neither flush nor reset: `long` wins alone.
    const whole = try parseWithToml(alloc, grammar, "a b c", false);
    try testing.expectEqual(@as(usize, 1), whole.len);
    try testing.expectEqualStrings("long", whole[0].type_name);
    try testing.expectEqual(@as(usize, 5), whole[0].end);
    // `long` fails at `x`: the buffered `short` is the winner (no partial
    // beside a full candidate) and the attempt resumes after it, at `b`.
    const failed = try parseWithToml(alloc, grammar, "a b x", false);
    try testing.expectEqual(@as(usize, 2), failed.len);
    try testing.expectEqualStrings("short", failed[0].type_name);
    try testing.expect(!failed[0].partial);
    try testing.expectEqualStrings("bx", failed[1].type_name);
    try testing.expectEqual(@as(usize, 2), failed[1].start);
}

test "parse: a confidence-floor rejected terminal continues to a longer match (prefix-continue)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `short` scores 1.0 x prior 0.2 = 0.2, below the 0.3 floor, so it buffers
    // nothing; its terminal has an edge to `long`, which must still match.
    const grammar =
        \\[keywords]
        \\structure = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "short"
        \\sequence = ["a"]
        \\prior = 0.2
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "b"]
    ;
    const result = try parseWithToml(alloc, grammar, "a b", false);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("long", result[0].type_name);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 3), result[0].end);
}

test "parse: optional-skip terminal_unconsumed followed by a rewind finds the inner match" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // At `y` the attempt `a b c` skips the optional `d` and stops at `long`'s
    // terminal without consuming `y` (terminal_unconsumed). `long` is rejected
    // (position = start, origin at column 2), so the winner is `short` (ends at
    // token 1) and the rewind resumes at `b`, where `bc` matches.
    const grammar =
        \\[keywords]
        \\structure = ["a", "b", "c", "d", "x", "y"]
        \\
        \\[[patterns]]
        \\type = "short"
        \\sequence = ["a"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "b", "c", "d?"]
        \\position = "start"
        \\
        \\[[patterns]]
        \\type = "bc"
        \\sequence = ["b", "c"]
    ;
    const result = try parseWithToml(alloc, grammar, "x a b c y", false);
    try testing.expectEqual(@as(usize, 2), result.len);
    try testing.expectEqualStrings("short", result[0].type_name);
    try testing.expectEqual(@as(usize, 2), result[0].start);
    try testing.expectEqualStrings("bc", result[1].type_name);
    try testing.expectEqual(@as(usize, 4), result[1].start);
    try testing.expectEqual(@as(usize, 7), result[1].end);
}

test "parse: partial candidates from rewound attempts do not overlap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // abc = [a,b,c], b1 = [b]
    // Input: a b a b -> two partial abc (0-3,4-7) and two b1 (2-3,6-7), partials do not overlap.
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "abc", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
        }, .captures = &.{} },
        .{ .type_name = "b1", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    const source = "a b a b";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 2, .end = 3, .line = 1, .col = 2 },
        .{ .kind = .keyword, .start = 4, .end = 5, .line = 1, .col = 4 },
        .{ .kind = .keyword, .start = 6, .end = 7, .line = 1, .col = 6 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 4), result.len);
    try testing.expectEqualStrings("abc", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqualStrings("b1", result[1].type_name);
    try testing.expect(!result[1].partial);
    try testing.expectEqualStrings("abc", result[2].type_name);
    try testing.expect(result[2].partial);
    try testing.expectEqualStrings("b1", result[3].type_name);
    try testing.expect(!result[3].partial);
    // No two partials overlap.
    var last_partial_end: ?usize = null;
    for (result) |ev| {
        if (!ev.partial) continue;
        if (last_partial_end) |end_prev| {
            try testing.expect(ev.start >= end_prev);
        }
        last_partial_end = ev.end;
    }
}

test "parse: a rewound attempt that starts inside the previous partial reports no partial of its own" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `a a a a x` against `p = [a a a b]`: the attempt at token 0 fails at
    // token 3 with the partial `a a a` (tokens 0-2). The rewound attempts at
    // tokens 1 and 2 also fail with two or more literal matches, but their
    // origins lie inside that partial, so they report nothing; the attempt at
    // token 3 matches one element (below the partial rule). One event in all.
    const grammar =
        \\[keywords]
        \\structure = ["a", "b", "x"]
        \\
        \\[[patterns]]
        \\type = "p"
        \\sequence = ["a", "a", "a", "b"]
    ;
    const result = try parseWithToml(alloc, grammar, "a a a a x", false);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("p", result[0].type_name);
    try testing.expect(result[0].partial);
    try testing.expectEqual(@as(usize, 0), result[0].start);
    try testing.expectEqual(@as(usize, 5), result[0].end);
}

test "parse: rewind after a span-capture first element resumes after the span" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // p1 = [ $name:IDENTIFIER separated by ".", "q" ] - span consumes A.B then fails at x.
    // b1 = [b]
    var seq: [2]loader.SequenceElement = undefined;
    const cap = loader.Capture{ .field_name = "name", .position = 0, .separator = "." };
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = cap } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "q" } } };
    var caps: [1]loader.Capture = .{cap};
    const patterns = &[_]loader.Pattern{
        .{ .type_name = "p1", .sequence = &seq, .captures = &caps },
        .{ .type_name = "b1", .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
        }, .captures = &.{} },
    };
    const automaton = try compiler.compile(patterns, alloc);
    // A.B x b  => span consumes A,.,B then sees x (not q), rewind should skip past span and find b
    const items = [_]TestTokenItem{
        tokenItem(.identifier, "A"),
        .{ .kind = .symbol, .text = "." },
        tokenItem(.identifier, "B"),
        tokenItem(.keyword, "x"),
        tokenItem(.keyword, "b"),
    };
    const stream = try buildStream(alloc, &items);
    const result = try parse(.{ .automaton = automaton, .tokens = stream.tokens, .source = stream.source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    // b must be found; no event should start inside the consumed span (at '.' or 'B').
    var found_b = false;
    for (result) |ev| {
        if (std.mem.eql(u8, ev.type_name, "b1")) found_b = true;
        try testing.expect(ev.start != stream.tokens[1].start);
        try testing.expect(ev.start != stream.tokens[2].start);
    }
    try testing.expect(found_b);
}

test "parse: tokens a span capture consumed never start a match after the rewind" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `path` captures `A.B` as one span (its first element) and then fails at
    // `x` (expects `q`). The resume index is the first token after the span,
    // so `dot` (a `.` pattern) must not fire on the `.` inside it. Resuming
    // at the token after the origin would emit `dot` at offset 1.
    const grammar =
        \\[keywords]
        \\structure = ["q", "x"]
        \\
        \\[[patterns]]
        \\type = "path"
        \\sequence = ["$n:IDENTIFIER", "q"]
        \\
        \\[[patterns.capture]]
        \\field = "n"
        \\separator = "."
        \\
        \\[[patterns]]
        \\type = "dot"
        \\sequence = ["."]
    ;
    const result = try parseWithToml(alloc, grammar, "A.B x", false);
    try testing.expectEqual(@as(usize, 0), result.len);
    // Control: the same `.` outside a span is a match.
    const control = try parseWithToml(alloc, grammar, "x . x", false);
    try testing.expectEqual(@as(usize, 1), control.len);
    try testing.expectEqualStrings("dot", control[0].type_name);
}

test "work counter: no-overlap input has zero rewinds and one step visit per visible token" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const r = try countParse(alloc, count_grammar_plain, "fn f_0() void {}", false);
    try testing.expectEqual(@as(usize, 0), r.stats.rewinds);
    try testing.expectEqual(r.tokens, r.stats.step_visits);
}

test "work counter: step visits stay linear and bounded per token for a fixed grammar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var runs: [3]CountRun = undefined;
    for (&runs, 0..) |*r, k| {
        const src = try repeatLines(alloc, "fn f_{d}() void {{}}\n", @as(usize, count_n) << @intCast(k));
        r.* = try countParse(alloc, count_grammar_plain, src, false);
    }
    // L = 2 for count_grammar_plain (identifier, $n:IDENTIFIER)
    const L: usize = 2;
    for (runs) |r| try testing.expect(r.stats.step_visits <= (L + 2) * r.tokens);
    try testing.expect(@as(f64, @floatFromInt(runs[1].stats.step_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[0].stats.step_visits)));
    try testing.expect(@as(f64, @floatFromInt(runs[2].stats.step_visits)) <= 2.5 * @as(f64, @floatFromInt(runs[1].stats.step_visits)));
}

test "work counter: adversarial overlapping input is linear in pattern length (rewind exercised)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // Grammar: long = [a, a, a, a, b] (L=5). Input: N tokens all "a".
    const grammar_l5 =
        \\[keywords]
        \\structure = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "a", "a", "a", "b"]
    ;
    // Grammar: long = [a, a, a, a, a, a, a, a, b] (L=9).
    const grammar_l9 =
        \\[keywords]
        \\structure = ["a", "b"]
        \\
        \\[[patterns]]
        \\type = "long"
        \\sequence = ["a", "a", "a", "a", "a", "a", "a", "a", "b"]
    ;
    const N: usize = 40;
    // Build "a a a ... a" (N tokens)
    var src_buf: std.ArrayList(u8) = .empty;
    for (0..N) |i| {
        if (i > 0) try src_buf.append(alloc, ' ');
        try src_buf.append(alloc, 'a');
    }
    const src = src_buf.items;
    const r5 = try countParse(alloc, grammar_l5, src, false);
    const r9 = try countParse(alloc, grammar_l9, src, false);
    const L5: usize = 5;
    const L9: usize = 9;
    // Lower bound: rewinds revisit tokens, so the adversarial case is really exercised.
    try testing.expect(r5.stats.rewinds > 0 and r9.stats.rewinds > 0);
    try testing.expect(r5.stats.step_visits >= (L5 - 1) * r5.tokens / 2);
    try testing.expect(r9.stats.step_visits >= (L9 - 1) * r9.tokens / 2);
    // Upper bound: linear in N and in L, never N*N.
    try testing.expect(r5.stats.step_visits <= (L5 + 2) * r5.tokens);
    try testing.expect(r9.stats.step_visits <= (L9 + 2) * r9.tokens);
    // Growth is linear in L for fixed N (ratio bounded, not quadratic).
    const ratio = @as(f64, @floatFromInt(r9.stats.step_visits)) / @as(f64, @floatFromInt(@max(r5.stats.step_visits, 1)));
    try testing.expect(ratio <= 3.0);
}

test "shouldSkip and isTrivia over all kinds and comment kind ids" {
    const kinds = [_]TokenKind{ .identifier, .keyword, .symbol, .string, .number, .operator, .delimiter, .newline, .indent, .comment };
    for (kinds) |k| {
        const v_none = engine.Visible{ .strings = false, .comment_kinds = 0 };
        const v_str = engine.Visible{ .strings = true, .comment_kinds = 0 };
        const skipped_none = engine.shouldSkip(.{ .kind = k, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 0 }, v_none);
        const skipped_str = engine.shouldSkip(.{ .kind = k, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 0 }, v_str);
        switch (k) {
            .newline, .indent => {
                try testing.expect(skipped_none);
                try testing.expect(skipped_str);
            },
            .string => {
                try testing.expect(skipped_none);
                try testing.expect(!skipped_str);
            },
            .comment => {
                try testing.expect(skipped_none);
            },
            else => {
                try testing.expect(!skipped_none);
                try testing.expect(!skipped_str);
            },
        }
    }
    for (0..10) |kid| {
        const token = Token{ .kind = .comment, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = @intCast(kid) };
        const v_all = engine.Visible{ .strings = false, .comment_kinds = 0xff };
        const v_none = engine.Visible{ .strings = false, .comment_kinds = 0 };
        const skipped_all = engine.shouldSkip(token, v_all);
        const skipped_none = engine.shouldSkip(token, v_none);
        if (kid == 0 or kid > 8) {
            try testing.expect(skipped_all);
            try testing.expect(skipped_none);
        } else {
            try testing.expect(!skipped_all);
            try testing.expect(skipped_none);
        }
    }
}
