const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const BufferEnv = helpers.BufferEnv;
const CandidateEvent = helpers.CandidateEvent;
const CountRun = helpers.CountRun;
const LookbackBuffer = helpers.LookbackBuffer;
const MatchView = helpers.MatchView;
const ScanStats = helpers.ScanStats;
const Token = helpers.Token;
const bufferCandidateWithMinEvidence = helpers.bufferCandidateWithMinEvidence;
const candidateRanksAhead = helpers.candidateRanksAhead;
const charParse = helpers.charParse;
const compiler = helpers.compiler;
const countParse = helpers.countParse;
const count_n = helpers.count_n;
const gen = helpers.gen;
const makeCandidate = helpers.makeCandidate;
const minish = helpers.minish;
const originAt = helpers.originAt;
const parse = helpers.parse;
const parseGrammar = helpers.parseGrammar;
const partialPropSource = helpers.partialPropSource;
const partial_prop_grammar = helpers.partial_prop_grammar;
const partial_prop_words = helpers.partial_prop_words;
const partial_rule_capture_only_grammar = helpers.partial_rule_capture_only_grammar;
const partial_rule_capture_punct_grammar = helpers.partial_rule_capture_punct_grammar;
const partial_rule_decl_grammar = helpers.partial_rule_decl_grammar;
const partial_rule_exact_ident_grammar = helpers.partial_rule_exact_ident_grammar;
const partial_rule_relaxed_grammar = helpers.partial_rule_relaxed_grammar;
const presetTokens = helpers.presetTokens;
const repeatLines = helpers.repeatLines;
const saturateU16 = helpers.saturateU16;
const scan_index = helpers.scan_index;
const selectBestCandidate = helpers.selectBestCandidate;
const setKwCaptureParenSeq = helpers.setKwCaptureParenSeq;
const setKwCaptureSeq = helpers.setKwCaptureSeq;
const tailAfter = helpers.tailAfter;
const unit_tokens = helpers.unit_tokens;

test "parse: optional terminal preserves next match start" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const patterns = &[_]grammar_model.Pattern{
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
    const patterns = &[_]grammar_model.Pattern{.{ .type_name = "p", .sequence = &.{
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

    var seq: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureParenSeq(&seq, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{.{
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

    var seq: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureParenSeq(&seq, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{.{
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

    var seq: [2]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = true };
    seq[1] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    const patterns = &[_]grammar_model.Pattern{.{ .type_name = "p", .sequence = &seq, .captures = &.{} }};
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

    var seq_a: [2]grammar_model.SequenceElement = undefined;
    var seq_b: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureSeq(&seq_a, "fn", "name");
    setKwCaptureParenSeq(&seq_b, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{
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

test "partial: a candidate below the confidence floor is dropped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var seq: [3]grammar_model.SequenceElement = undefined;
    setKwCaptureParenSeq(&seq, "fn", "name");
    const patterns = &[_]grammar_model.Pattern{.{ .type_name = "fn_decl", .sequence = &seq, .captures = &.{.{ .field_name = "name", .position = 1 }} }};
    const source = "fn add";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    };

    // Control: no explicit floor — the admissible partial is emitted (meets the pattern floor).
    const kept_result = try parse(.{ .automaton = try compiler.compile(patterns, alloc), .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .min_confidence = null, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), kept_result.len);
    try testing.expect(kept_result[0].partial);

    // Explicit floor above the candidate confidence: dropped by the floor gate.
    const dropped = try parse(.{ .automaton = try compiler.compile(patterns, alloc), .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .min_confidence = 0.99, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 0), dropped.len);
}

test "partial: optional skip keeps captures at their sequence positions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // fn [pub]? $name "(" : the optional "pub" is absent, so the name sits at matched index 1.
    var seq: [4]grammar_model.SequenceElement = undefined;
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "pub" } }, .is_optional = true };
    seq[2] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 2 } } };
    seq[3] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    const patterns = &[_]grammar_model.Pattern{.{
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
    const grammar = try parseGrammar(grammar_source, alloc);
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
    const g2 = try parseGrammar(count_only, alloc);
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
    const grammar = try parseGrammar(grammar_source, alloc);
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
    const grammar = try parseGrammar(grammar_source, alloc);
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
    const grammar = try parseGrammar(grammar_source, alloc);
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

test "parse: derived floor admits admissible long-pattern partial (G7 repro)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var patterns = [_]grammar_model.Pattern{.{
        .type_name = "seven",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "aa" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "bb" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "cc" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "dd" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "ee" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "ff" } } },
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "gg" } } },
        },
        .captures = &.{},
    }};
    @import("../grammar/scoring.zig").applyDerivedFloors(&patterns, .{});

    const automaton = try compiler.compile(&patterns, alloc);
    const source = "aa bb";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 3, .end = 5, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = &patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqualStrings("seven", result[0].type_name);
    try testing.expect(result[0].partial);
}

test "parse: explicit min_confidence 0 keeps long-pattern partial" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const g = try parseGrammar(
        \\[keywords]
        \\k = ["aa","bb","cc","dd","ee","ff","gg"]
        \\[weights]
        \\min_confidence = 0
        \\[[patterns]]
        \\type = "seven"
        \\sequence = ["aa","bb","cc","dd","ee","ff","gg"]
    , alloc);

    const automaton = try compiler.compile(g.patterns, alloc);
    const source = "aa bb";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 3, .end = 5, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = g.patterns, .vocab = null, .blocks = g.blocks, .weights = g.weights, .resemble = false, .collect_alternatives = false, .min_confidence = g.min_confidence }, alloc);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expect(result[0].partial);
}

test "parse: explicit min_confidence above confidence drops partial" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const g = try parseGrammar(
        \\[keywords]
        \\k = ["aa","bb","cc","dd","ee","ff","gg"]
        \\[weights]
        \\min_confidence = 0.9
        \\[[patterns]]
        \\type = "seven"
        \\sequence = ["aa","bb","cc","dd","ee","ff","gg"]
    , alloc);

    const automaton = try compiler.compile(g.patterns, alloc);
    const source = "aa bb";
    const tokens = &[_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .keyword, .start = 3, .end = 5, .line = 1, .col = 3 },
    };

    const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = g.patterns, .vocab = null, .blocks = g.blocks, .weights = g.weights, .resemble = false, .collect_alternatives = false, .min_confidence = g.min_confidence }, alloc);
    try testing.expectEqual(@as(usize, 0), result.len);
}
