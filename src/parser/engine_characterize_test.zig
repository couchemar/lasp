const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const types = @import("../grammar/types.zig");
const BufferEnv = helpers.BufferEnv;
const CandidateEvent = helpers.CandidateEvent;
const CountRun = helpers.CountRun;
const LookbackBuffer = helpers.LookbackBuffer;
const MatchOrigin = helpers.MatchOrigin;
const MatchQuality = helpers.MatchQuality;
const MatchView = helpers.MatchView;
const ParseConfig = helpers.ParseConfig;
const ScanStats = helpers.ScanStats;
const TokenKind = helpers.TokenKind;
const TokenRange = helpers.TokenRange;
const bufferCandidate = helpers.bufferCandidate;
const bufferCandidateWithMinEvidence = helpers.bufferCandidateWithMinEvidence;
const charParse = helpers.charParse;
const charTokenLine = helpers.charTokenLine;
const char_fn_grammar = helpers.char_fn_grammar;
const char_token_grammar = helpers.char_token_grammar;
const compiler = helpers.compiler;
const countParse = helpers.countParse;
const count_grammar_plain = helpers.count_grammar_plain;
const count_grammar_resemble = helpers.count_grammar_resemble;
const count_n = helpers.count_n;
const expectCharEvent = helpers.expectCharEvent;
const expectCharInt = helpers.expectCharInt;
const expectEventsEqual = helpers.expectEventsEqual;
const expectStartsStrictlyIncreasing = helpers.expectStartsStrictlyIncreasing;
const gen = helpers.gen;
const minish = helpers.minish;
const originAt = helpers.originAt;
const parse = helpers.parse;
const parseGrammar = helpers.parseGrammar;
const parseImpl = helpers.parseImpl;
const presetComments = helpers.presetComments;
const presetTokens = helpers.presetTokens;
const propShapeGrammar = helpers.propShapeGrammar;
const propShapeSource = helpers.propShapeSource;
const propVisits = helpers.propVisits;
const prop_fixture_grammars = helpers.prop_fixture_grammars;
const prop_pieces = helpers.prop_pieces;
const prop_shape_count = helpers.prop_shape_count;
const regionTokenRange = helpers.regionTokenRange;
const repeatLines = helpers.repeatLines;
const scanStartIndex = helpers.scanStartIndex;
const scan_index = helpers.scan_index;
const tailAfter = helpers.tailAfter;
const tv = helpers.tv;
const unit_tokens = helpers.unit_tokens;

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
    const patterns = &[_]grammar_model.Pattern{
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
    const grammar = try parseGrammar(char_token_grammar, alloc);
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
            const grammar = try parseGrammar(char_token_grammar, alloc);
            const default_tokens = try presetTokens(alloc, source, null, presetComments());
            try expectStartsStrictlyIncreasing(source, default_tokens);
            const block = types.CommentConfig{ .line_prefixes = &.{"//"}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
            const vocab_tokens = try tv.tokenize(source, &grammar.tokens, null, block, alloc, null);
            try expectStartsStrictlyIncreasing(source, vocab_tokens);
        }
    }.prop, .{ .num_runs = 500 });
}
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
                const grammar = try parseGrammar(text, alloc);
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
