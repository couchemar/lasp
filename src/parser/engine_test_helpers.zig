pub const std = @import("std");
pub const testing = std.testing;
pub const compiler = @import("../grammar/compiler.zig");
pub const engine = @import("engine.zig");
pub const engine_candidates = @import("engine_candidates.zig");
pub const engine_containers = @import("engine_containers.zig");
pub const events_mod = @import("events.zig");
pub const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
pub const presetComments = @import("../grammar/preset_comments_test_helpers.zig").presetComments;
pub const scan_index = @import("scan_index.zig");
pub const scan_ref = @import("scan_reference_test_helpers.zig");
pub const scoring = @import("../grammar/scoring.zig");
pub const ta = @import("../grammar/toml_access.zig");
pub const tokenizer = @import("tokenizer.zig");
pub const tv = @import("../grammar/token_vocab.zig");

pub fn presetTokens(a: std.mem.Allocator, source: []const u8, kt: ?[]const []const u8, comments: types.CommentConfig) ![]tokenizer.Token {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(aa, &diag));
    const toks = try tv.tokenize(source, &preset, kt, comments, aa, null);
    return a.dupe(tokenizer.Token, toks);
}

pub const Token = tokenizer.Token;

pub const TokenKind = tokenizer.TokenKind;
pub const Automaton = compiler.Automaton;
pub const CaptureValue = compiler.CaptureValue;
pub const MatchQuality = compiler.MatchQuality;
pub const StructuralEvent = events_mod.StructuralEvent;
pub const CaptureEntry = events_mod.CaptureEntry;
pub const parse = engine.parse;
pub const referenceLine = engine_candidates.referenceLine;
pub const referenceSearchFrom = engine_candidates.referenceSearchFrom;
pub const LookbackBuffer = engine_containers.LookbackBuffer;
pub const BlockStack = engine_containers.BlockStack;
pub const CandidateEvent = engine_candidates.CandidateEvent;
pub const ScanStats = engine_candidates.ScanStats;
pub const originAt = engine_candidates.originAt;
pub const computeMaxConstraintDepth = engine_candidates.computeMaxConstraintDepth;
pub const balancedScan = scan_ref.balancedScan;
pub const countRegionScan = scan_ref.countRegionScan;
pub const terminatorScan = scan_ref.terminatorScan;
pub const computeExtent = scan_ref.computeExtent;
pub const MatchOrigin = engine_candidates.MatchOrigin;
pub const BufferEnv = engine_candidates.BufferEnv;
pub const scanStartIndex = engine_candidates.scanStartIndex;
pub const regionTokenRange = engine_candidates.regionTokenRange;
pub const selectBestCandidate = engine_candidates.selectBestCandidate;
pub const spanScan = engine_candidates.spanScan;
pub const ParseConfig = engine.ParseConfig;
pub const ParseState = engine.ParseState;
pub const evaluateConstraints = engine_candidates.evaluateConstraints;
pub const MatchView = engine_candidates.MatchView;
pub const TokenRange = engine_candidates.TokenRange;
pub const candidateRanksAhead = engine_candidates.candidateRanksAhead;
pub const parseImpl = engine.parseImpl;
pub const tailAfter = engine_candidates.tailAfter;
pub const bufferCandidateWithMinEvidence = engine_candidates.bufferCandidateWithMinEvidence;
pub const bufferCandidate = engine_candidates.bufferCandidate;
pub const saturateU16 = engine_candidates.saturateU16;

// --- Property Tests ---

const grammar_model = @import("../grammar/grammar_model.zig");
pub const minish = @import("minish");
pub const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");
const types = @import("../grammar/types.zig");
pub const gen = minish.gen;

// --- Same-Type Pattern Union: shared test helpers ---

pub const TestTokenItem = struct {
    kind: TokenKind,
    text: []const u8,
};

pub const StreamBuilt = struct {
    source: []const u8,
    tokens: []Token,
};

/// Builds a single-line source string and matching token list from items.
pub fn buildStream(alloc: std.mem.Allocator, items: []const TestTokenItem) !StreamBuilt {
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

pub const SEP_ITEM = TestTokenItem{ .kind = .symbol, .text = ";" };
pub const LPAREN_ITEM = TestTokenItem{ .kind = .delimiter, .text = "(" };

pub fn tokenItem(kind: TokenKind, text: []const u8) TestTokenItem {
    return .{ .kind = kind, .text = text };
}

/// Fills the shared keyword + captured-identifier prefix of a sequence.
pub fn setKwCapture(seq: []grammar_model.SequenceElement, kw: []const u8, field: []const u8) void {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = kw } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = field, .position = 1 } } };
}

pub fn setKwCaptureSeq(seq: *[2]grammar_model.SequenceElement, kw: []const u8, field: []const u8) void {
    setKwCapture(seq, kw, field);
}

pub fn setKwCaptureParenSeq(seq: *[3]grammar_model.SequenceElement, kw: []const u8, field: []const u8) void {
    setKwCapture(seq, kw, field);
    seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
}

pub fn setKwCaptureOptParenSeq(seq: *[3]grammar_model.SequenceElement, kw: []const u8, field: []const u8) void {
    setKwCapture(seq, kw, field);
    seq[2] = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } }, .is_optional = true };
}

pub fn setSingleCaptureSeq(seq: *[1]grammar_model.SequenceElement, field: []const u8) void {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = field, .position = 0 } } };
}

pub fn distinctStrings(a: []const u8, b: []const u8) bool {
    return !std.mem.eql(u8, a, b);
}

// --- Multi-Token Captures (spec: multi-token-captures) ---

pub fn capturePattern(seq: *[1]grammar_model.SequenceElement, captures: *[1]grammar_model.Capture, cap: grammar_model.Capture) grammar_model.Pattern {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = cap } };
    captures[0] = cap;
    return .{ .type_name = "span", .sequence = seq, .captures = captures };
}

pub fn scanEnv(tokens: []const Token, source: []const u8, stats: *ScanStats, alloc: std.mem.Allocator, scan: *scan_index.ScanCache) !BufferEnv {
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

// --- Per-Pattern Priors (spec: per-pattern-priors) ---

pub fn priorPattern(seq: *[2]grammar_model.SequenceElement, prior: f32) grammar_model.Pattern {
    seq[0] = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    seq[1] = .{ .matcher = .{ .kind = .{ .one = .identifier } } };
    return .{ .type_name = "decl", .sequence = seq, .captures = &.{}, .prior = prior };
}

// --- Competing Candidate Emission (spec: competing-candidate-emission) ---

pub fn makeCandidate(type_name: []const u8, confidence: f32, length: usize, index: usize) CandidateEvent {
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

pub fn flushForTest(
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

// --- plain-toml-capture-tables count scan tests ---

pub fn countSpec(field: []const u8, open: []const u8, close: []const u8, separator: []const u8) grammar_model.CountSpec {
    return .{ .field = field, .open = open, .close = close, .separator = separator };
}

pub fn tokensFromTexts(texts: []const []const u8) ![]Token {
    const tokens = try testing.allocator.alloc(Token, texts.len);
    var pos: usize = 0;
    for (texts, 0..) |t, i| {
        tokens[i] = .{ .kind = .identifier, .start = pos, .end = pos + t.len, .line = 1, .col = pos };
        pos += t.len;
    }
    return tokens;
}

pub fn countTest(tokens: []const Token, source: []const u8, search_from: usize, spec: grammar_model.CountSpec, expected: u32) !void {
    const result = countRegionScan(tokens, source, search_from, spec);
    try testing.expectEqual(expected, result.count);
}

// --- region-extent scan tests ---

pub fn extentSpecBalanced(field: []const u8, open: []const u8, close: []const u8) grammar_model.ExtentSpec {
    return .{ .field = field, .mode = .{ .balanced = .{ .open = open, .close = close } } };
}

pub fn extentSpecTerminator(field: []const u8, terminator: []const u8, at_column: ?u16) grammar_model.ExtentSpec {
    return .{ .field = field, .mode = .{ .terminator = .{ .terminator = terminator, .at_column = at_column } } };
}
// --- engine-linear-candidate-scan: characterization tests (Property 2) ---
// These pin the output of the engine as observed BEFORE the linear-scan fix.
// Literals were captured by parsing the sources below with `parse` on the
// unchanged engine and printing every event field (type, start, end, line,
// col, confidence, captures, int fields, alternatives). They must keep
// passing, unedited, after the refactor and the fix.
pub const CharRun = struct {
    tokens: []const Token,
    events: []const StructuralEvent,
};
pub fn charParse(alloc: std.mem.Allocator, grammar_source: []const u8, src: []const u8, resemble: bool, collect_alternatives: bool) !CharRun {
    const grammar = try parseGrammar(grammar_source, alloc);
    const automaton = try compiler.compile(grammar.patterns, alloc);
    const tokens = try tv.tokenize(src, &grammar.tokens, grammar.keyword_table, grammar.comments, alloc, null);
    const events = try parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = resemble, .collect_alternatives = collect_alternatives }, alloc);
    return .{ .tokens = tokens, .events = events };
}
pub fn expectCharEvent(ev: StructuralEvent, type_name: []const u8, start: usize, end: usize, line: usize, col: usize) !void {
    try testing.expectEqualStrings(type_name, ev.type_name);
    try testing.expectEqual(start, ev.start);
    try testing.expectEqual(end, ev.end);
    try testing.expectEqual(line, ev.line);
    try testing.expectEqual(col, ev.col);
    try testing.expectEqual(@as(?usize, null), ev.block_start);
}
pub fn expectCharInt(ev: StructuralEvent, k: usize, field: []const u8, value: u32) !void {
    try testing.expectEqualStrings(field, ev.int_fields[k].field_name);
    try testing.expectEqual(value, ev.int_fields[k].value);
}
/// The line the tokenizer stamped on the token that starts at `start`.
pub fn charTokenLine(tokens: []const Token, start: usize) !usize {
    for (tokens) |t| if (t.start == start) return t.line;
    return error.TestUnexpectedResult;
}
// Count tables scan for the next `(`..`)` group after the matched name, so
// the pattern stops before the paren.
pub const char_fn_grammar =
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
pub const unit_tokens = [_]Token{
    .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
    .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
    .{ .kind = .operator, .start = 6, .end = 8, .line = 1, .col = 6 },
    .{ .kind = .identifier, .start = 9, .end = 10, .line = 1, .col = 9 },
};
pub fn expectStartsStrictlyIncreasing(source: []const u8, tokens: []const Token) !void {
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
pub const char_token_grammar =
    \\[tokens]
    \\word =  { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
    \\q =  { match = [{ text = "'" }, { until = { close = "'", escape = "\\" } }] }
    \\dq =  { match = [{ text = "\"" }, { until = { close = "\"", escape = "\\" } }] }
    \\
    \\[[patterns]]
    \\type = "word"
    \\sequence = ["$name:word"]
;
// Property 1 (bug condition) work-counter tests. They assert that the per-candidate and
// per-region lookups do not start before the match, so each counter grows at most
// linearly: at most 2.5x per doubling of the input. Deterministic (counts, not time).
pub const CountRun = struct {
    stats: ScanStats,
    candidates: usize,
    tokens: usize,
};
pub fn countParse(alloc: std.mem.Allocator, grammar_source: []const u8, src: []const u8, resemble: bool) !CountRun {
    const grammar = try parseGrammar(grammar_source, alloc);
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
pub fn repeatLines(alloc: std.mem.Allocator, comptime line_fmt: []const u8, n: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < n) : (i += 1) try out.print(alloc, line_fmt, .{i});
    return out.items;
}
pub const count_n = 200;
pub const count_grammar_plain =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER"]
;
pub const count_grammar_resemble =
    \\[[patterns]]
    \\type = "literal"
    \\sequence = ["hexlit"]
    \\
    \\[tokens]
    \\hexlit = { choice = [{ text = "0x01" }] }
    \\number =  { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
;
// --- engine-linear-candidate-scan: task 6 property tests ---
// Fix checking: the work counters stay within the linear bound on generated
// inputs. Preservation: the counting path (reference comparisons live) and the
// production path agree on generated sources over every fixture grammar.
pub const prop_shape_count = 7;
pub const prop_grammar_optional =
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
pub const prop_grammar_span =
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
pub const prop_grammar_count_only =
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
pub const prop_grammar_extent_only =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER"]
    \\
    \\[[patterns.extent]]
    \\field = "body"
    \\open = "{"
    \\close = "}"
;
pub fn propShapeGrammar(shape: usize) []const u8 {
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
pub fn propShapeSource(alloc: std.mem.Allocator, shape: usize, k: usize) ![]const u8 {
    return switch (shape) {
        4 => repeatLines(alloc, "fn f_{0d}(a, b) {{ x }}\nfn g_{0d}\n", k),
        5 => repeatLines(alloc, "def a.b_{d}!(x, y) {{}}\n", k),
        6 => repeatLines(alloc, "0x01 {d}\n", k),
        else => repeatLines(alloc, "fn f_{d}(a, b) {{}}\n", k),
    };
}
pub fn propVisits(r: CountRun) usize {
    return r.stats.line_visits + r.stats.scan_start_visits + r.stats.resemble_visits;
}
pub const prop_fixture_grammars = [_]struct { name: []const u8, dir: []const u8 }{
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
pub const prop_pieces = [_][]const u8{
    "fn ",             "foo ",      "bar",   "x",   "(",    ")",    "{",       "}",    ",",     "\n", " ", ".", "!", "=",
    "\"two\nlines\" ", "// note\n", "0x01 ", "12 ", "key ", "use ", "struct ", "pub ", "test ",
};
pub fn expectCapturesEqual(a: []const CaptureEntry, b: []const CaptureEntry) !void {
    try testing.expectEqual(a.len, b.len);
    for (a, b) |x, y| {
        try testing.expectEqualStrings(x.field_name, y.field_name);
        try testing.expectEqualStrings(x.value, y.value);
    }
}
pub fn expectEventsEqual(a: []const StructuralEvent, b: []const StructuralEvent) !void {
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

// --- partial-parsing noise policy (D1), labels (D2), saturation (D5), linearity (D7) ---
pub const partial_rule_decl_grammar =
    \\[keywords]
    \\function = ["fn"]
    \\
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["fn", "$n:IDENTIFIER", "("]
;
pub const partial_rule_relaxed_grammar =
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["fn", "$n:IDENTIFIER", "("]
;
pub const partial_rule_capture_only_grammar =
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["$x:IDENTIFIER", "("]
;
pub const partial_rule_capture_punct_grammar =
    \\[keywords]
    \\decl = ["struct"]
    \\
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["$x:IDENTIFIER", "=", "struct"]
;
pub const partial_rule_exact_ident_grammar =
    \\[[patterns]]
    \\type = "p"
    \\sequence = ["Config:IDENTIFIER", "$n:IDENTIFIER", "("]
;

pub const partial_prop_grammar =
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
pub const partial_prop_words = [_][]const u8{ "fn", "add", "(", ")", "=", "struct", "x", ";" };

pub fn partialPropSource(alloc: std.mem.Allocator, idxs: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (idxs) |ix| {
        try out.appendSlice(alloc, partial_prop_words[ix]);
        try out.append(alloc, ' ');
    }
    return out.items;
}

// --- doc-comments: visibility (Requirement 3) ---
pub const doc_fn_grammar =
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

// --- doc-comments: CommentRunIndex counters and selection independence (Requirement 4.6, 7) ---
pub const doc_table_grammar =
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
pub fn namedCommentBytes(tokens: []const Token) usize {
    var n: usize = 0;
    for (tokens) |t| {
        if (t.kind == .comment and t.kind_id > 0) n += t.end - t.start;
    }
    return n;
}
/// `grammar_source` without its `[[patterns.leading_comment]]` tables.
pub fn withoutLeadingTables(a: std.mem.Allocator, grammar_source: []const u8) ![]const u8 {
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
pub const doc_select_grammar =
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
pub const doc_select_lines = [_][]const u8{ "/// a", "/// b c", "", "pub fn f(", "fn g(", "pub fn", "h(", "// p", "x /// t" };
pub fn expectSameSelection(with: []const StructuralEvent, without: []const StructuralEvent) !void {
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

/// Parses `src` with a TOML grammar through the real tokenizer (count mode, so
/// the engine's debug assertions run).
pub fn parseWithToml(alloc: std.mem.Allocator, grammar_source: []const u8, src: []const u8, alternatives: bool) ![]StructuralEvent {
    const grammar = try parseGrammar(grammar_source, alloc);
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
pub fn lookbackGrammar(alloc: std.mem.Allocator, depth: usize) ![]const u8 {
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
