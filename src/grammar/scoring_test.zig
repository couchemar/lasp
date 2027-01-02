const grammar_model = @import("grammar_model.zig");
const scoring = @import("scoring.zig");
const std = @import("std");

fn elem(kind: grammar_model.KindRef, text: grammar_model.TextConstraint, optional: bool) grammar_model.SequenceElement {
    return .{ .matcher = .{ .kind = kind, .text = text }, .is_optional = optional };
}

fn keyword(name: []const u8) grammar_model.SequenceElement {
    return elem(.{ .one = .keyword }, .{ .exact = name }, false);
}

fn keywordOpt(name: []const u8) grammar_model.SequenceElement {
    return elem(.{ .one = .keyword }, .{ .exact = name }, true);
}

fn ident() grammar_model.SequenceElement {
    return elem(.{ .one = .identifier }, .any, false);
}

fn identOpt() grammar_model.SequenceElement {
    return elem(.{ .one = .identifier }, .any, true);
}

fn symbol() grammar_model.SequenceElement {
    return elem(.{ .one = .symbol }, .any, false);
}

fn anyElem() grammar_model.SequenceElement {
    return elem(.any, .any, false);
}

fn commentKind() grammar_model.SequenceElement {
    return elem(.{ .comment_kind = 0 }, .any, false);
}

fn exactIdent(name: []const u8) grammar_model.SequenceElement {
    return elem(.{ .one = .identifier }, .{ .exact = name }, false);
}

fn defaultWeights() grammar_model.EvidenceWeights {
    // Explicit model-default weights (Quint model uses 1/1/1/1; tests here use
    // the readable 1/1/0.5 set so symbol-vs-keyword weight is distinguishable).
    return .{ .keyword = 1.0, .identifier = 1.0, .symbol = 0.5, .relaxed_keyword = 0.5 };
}

test "elementWeight: keyword uses keyword weight" {
    try std.testing.expectEqual(@as(f32, 1.0), scoring.elementWeight(.{ .one = .keyword }, defaultWeights()));
}

test "elementWeight: identifier uses identifier weight" {
    try std.testing.expectEqual(@as(f32, 1.0), scoring.elementWeight(.{ .one = .identifier }, defaultWeights()));
}

test "elementWeight: symbol/operator/delimiter/number/string/punctuation/id use symbol weight" {
    const w = defaultWeights();
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.{ .one = .symbol }, w));
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.{ .one = .operator }, w));
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.{ .one = .delimiter }, w));
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.{ .one = .number }, w));
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.{ .one = .string }, w));
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.punctuation, w));
    try std.testing.expectEqual(@as(f32, 0.5), scoring.elementWeight(.{ .id = 0 }, w));
}

test "elementWeight: any and comment_kind are zero" {
    const w = defaultWeights();
    try std.testing.expectEqual(@as(f32, 0.0), scoring.elementWeight(.any, w));
    try std.testing.expectEqual(@as(f32, 0.0), scoring.elementWeight(.{ .comment_kind = 0 }, w));
}

test "maxScore: sums element weights over sequence" {
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), ident(), symbol(), anyElem() };
    try std.testing.expectEqual(@as(f32, 2.5), scoring.maxScore(&seq, defaultWeights()));
}

test "maxScore: zero when all weights zero" {
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), ident() };
    const w = grammar_model.EvidenceWeights{ .keyword = 0, .identifier = 0, .symbol = 0, .relaxed_keyword = 0 };
    try std.testing.expectEqual(@as(f32, 0.0), scoring.maxScore(&seq, w));
}

test "isAdmissible: two required matches and a literal word" {
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), ident(), keyword("cc") };
    const positions = [_]usize{ 0, 1 };
    try std.testing.expect(scoring.isAdmissible(&seq, &positions));
}

test "isAdmissible: rejects fewer than two required matches" {
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), ident(), keyword("cc") };
    const positions = [_]usize{0};
    try std.testing.expect(!scoring.isAdmissible(&seq, &positions));
}

test "isAdmissible: rejects when no literal word" {
    const seq = [_]grammar_model.SequenceElement{ ident(), ident(), symbol() };
    const positions = [_]usize{ 0, 1 };
    try std.testing.expect(!scoring.isAdmissible(&seq, &positions));
}

test "isAdmissible: optional elements do not count toward required two but literal optional counts" {
    // required, optional literal, required -> admissible (2 required + literal from optional)
    const seq = [_]grammar_model.SequenceElement{ ident(), keywordOpt("bb"), ident() };
    const positions = [_]usize{ 0, 1, 2 };
    try std.testing.expect(scoring.isAdmissible(&seq, &positions));
}

test "isAdmissible: exact-text identifier counts as literal word" {
    const seq = [_]grammar_model.SequenceElement{ exactIdent("const"), ident(), symbol() };
    const positions = [_]usize{ 0, 1 };
    try std.testing.expect(scoring.isAdmissible(&seq, &positions));
}

test "isAdmissible: any and comment_kind count as required when required" {
    const seq = [_]grammar_model.SequenceElement{ anyElem(), commentKind(), keyword("aa") };
    const positions = [_]usize{ 0, 1 };
    // two required matches but no literal word
    try std.testing.expect(!scoring.isAdmissible(&seq, &positions));
    const positions2 = [_]usize{ 0, 1, 2 };
    try std.testing.expect(scoring.isAdmissible(&seq, &positions2));
}

test "derivedFloor: one required element returns cap" {
    const seq = [_]grammar_model.SequenceElement{keyword("aa")};
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: prior below 1 lowers floor with prior" {
    // 5 keywords, default weights: cmin = 2/5 = 0.4, prior 0.4 => min(0.3, 0.16) = 0.16
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), keyword("bb"), keyword("cc"), keyword("dd"), keyword("ee") };
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 0.4, 0.3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.16), floor, 0.0001);
}

test "derivedFloor: two required elements last is full match so floor is cap" {
    // 2 keywords: cmin is the full match = 2/2 = 1.0, floor = min(0.3, 1.0) = 0.3
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), keyword("bb") };
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: optional elements are skipped when finding cheapest prefix" {
    // required, optional, required, required -> cheapest admissible uses positions 0,2 (skips optional 1)
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), identOpt(), ident(), keyword("dd") };
    // sequence weights: 1.0 + 1.0 + 1.0 + 1.0 = 4.0
    // cheapest admissible prefix by required walk: {0,2} = 2.0/4.0 = 0.5
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: literal word appears late (ident ident keyword)" {
    const seq = [_]grammar_model.SequenceElement{ ident(), ident(), keyword("cc") };
    // maxScore = 1 + 1 + 1 = 3; first admissible is {0,1,2}? {0,1} has no literal, so {0,1,2}
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: follows grammar weights" {
    // keywords weight 0.2, 5 elements: cmin = (0.2+0.2)/(0.2*5)=0.4/1.0=0.4
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), keyword("bb"), keyword("cc"), keyword("dd"), keyword("ee") };
    const w = grammar_model.EvidenceWeights{ .keyword = 0.2, .identifier = 1.0, .symbol = 0.5, .relaxed_keyword = 0.5 };
    const floor = scoring.derivedFloor(&seq, w, 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: zero total weight returns cap" {
    const seq = [_]grammar_model.SequenceElement{ anyElem(), anyElem(), anyElem() };
    const w = grammar_model.EvidenceWeights{ .keyword = 0, .identifier = 0, .symbol = 0, .relaxed_keyword = 0 };
    const floor = scoring.derivedFloor(&seq, w, 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: zero total weight with an admissible prefix is 0 (every confidence is 0)" {
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), keyword("bb") };
    const w = grammar_model.EvidenceWeights{ .keyword = 0, .identifier = 0, .symbol = 0, .relaxed_keyword = 0 };
    try std.testing.expectEqual(@as(f32, 0.0), scoring.derivedFloor(&seq, w, 1.0, 0.3));
}
test "derivedFloor: no admissible prefix returns cap" {
    // no literal word at all
    const seq = [_]grammar_model.SequenceElement{ ident(), ident(), ident() };
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 1.0, 0.3);
    try std.testing.expectEqual(@as(f32, 0.3), floor);
}

test "derivedFloor: confidence of cheapest admissible prefix passes its own floor (f32)" {
    // 7 keywords, default weights, prior 0.4
    const seq = [_]grammar_model.SequenceElement{ keyword("aa"), keyword("bb"), keyword("cc"), keyword("dd"), keyword("ee"), keyword("ff"), keyword("gg") };
    const w = defaultWeights();
    const prior: f32 = 0.4;
    const cap: f32 = 0.3;
    const floor = scoring.derivedFloor(&seq, w, prior, cap);
    // cheapest admissible prefix is first two keywords: (1+1)/(7*1) * prior
    const max = scoring.maxScore(&seq, w);
    const matched = scoring.elementWeight(seq[0].matcher.kind, w) + scoring.elementWeight(seq[1].matcher.kind, w);
    const conf = scoring.confidence(matched, max, prior);
    try std.testing.expect(conf >= floor);
    try std.testing.expectApproxEqAbs(floor, conf, 0.0001);
}

// ---- Linear derivation: scale and equivalence with the enumeration oracle ----

/// Reference oracle: the former exponential enumeration of every reachable exact
/// prefix state (required positions included, optional positions included or
/// skipped). It lives only here; production derives the floor in one linear pass.
fn oracleCheapest(
    seq: []const grammar_model.SequenceElement,
    w: grammar_model.EvidenceWeights,
    i: usize,
    positions: []usize,
    n: usize,
    max: f32,
    best: *?f32,
) void {
    if (scoring.isAdmissible(seq, positions[0..n])) {
        var matched: f32 = 0.0;
        for (positions[0..n]) |p| matched += scoring.elementWeight(seq[p].matcher.kind, w);
        // floor.qnt `cmin`: with max_score 0 an admissible state has ratio 0.
        const ratio = if (max <= 0.0) 0.0 else @min(matched / max, 1.0);
        if (best.*) |b| {
            if (ratio < b) best.* = ratio;
        } else best.* = ratio;
    }
    if (i == seq.len) return;
    positions[n] = i;
    oracleCheapest(seq, w, i + 1, positions, n + 1, max, best);
    if (seq[i].is_optional) oracleCheapest(seq, w, i + 1, positions, n, max, best);
}

fn oracleDerivedFloor(seq: []const grammar_model.SequenceElement, w: grammar_model.EvidenceWeights, prior: f32, cap: f32) f32 {
    const max = scoring.maxScore(seq, w);
    var positions: [16]usize = undefined;
    var best: ?f32 = null;
    oracleCheapest(seq, w, 0, &positions, 0, max, &best);
    const cmin = best orelse return cap;
    return @min(cap, cmin * prior);
}

test "derivedFloor: equals the enumeration oracle on random small patterns" {
    var prng = std.Random.DefaultPrng.init(0x5eed_f100);
    const rnd = prng.random();
    const weight_steps = [_]f32{ 0.0, 0.5, 1.0, 2.0 };
    const priors = [_]f32{ 0.25, 0.5, 1.0, 2.0 };
    var case: usize = 0;
    while (case < 3000) : (case += 1) {
        var seq: [10]grammar_model.SequenceElement = undefined;
        const len = rnd.intRangeAtMost(usize, 1, seq.len);
        for (seq[0..len]) |*e| {
            const optional = rnd.boolean();
            e.* = switch (rnd.uintLessThan(u8, 5)) {
                0 => elem(.{ .one = .keyword }, .{ .exact = "kw" }, optional),
                1 => elem(.{ .one = .identifier }, .any, optional),
                2 => elem(.{ .one = .symbol }, .any, optional),
                3 => elem(.any, .any, optional),
                else => elem(.{ .one = .identifier }, .{ .exact = "name" }, optional),
            };
        }
        const w = grammar_model.EvidenceWeights{
            .keyword = weight_steps[rnd.uintLessThan(usize, weight_steps.len)],
            .identifier = weight_steps[rnd.uintLessThan(usize, weight_steps.len)],
            .symbol = weight_steps[rnd.uintLessThan(usize, weight_steps.len)],
            .relaxed_keyword = 0.5,
        };
        const prior = priors[rnd.uintLessThan(usize, priors.len)];
        const got = scoring.derivedFloor(seq[0..len], w, prior, scoring.floor_cap);
        const want = oracleDerivedFloor(seq[0..len], w, prior, scoring.floor_cap);
        try std.testing.expectApproxEqAbs(want, got, 1e-6);
    }
}

test "derivedFloor: a pattern with many optional elements derives at once" {
    // The enumeration needed 2^n prefix states (28 optionals took minutes) and
    // a fixed 64-position buffer; the linear pass has neither limit.
    var seq: [200]grammar_model.SequenceElement = undefined;
    seq[0] = keyword("aa");
    seq[1] = ident();
    for (seq[2..]) |*e| e.* = identOpt();
    const floor = scoring.derivedFloor(&seq, defaultWeights(), 1.0, 0.3);
    // cheapest admissible prefix is the two required elements: 2 of max 200.
    try std.testing.expectApproxEqAbs(@as(f32, 0.01), floor, 1e-6);

    var long: [100]grammar_model.SequenceElement = undefined;
    for (&long, 0..) |*e, i| e.* = if (i < 28) keywordOpt("kw") else keyword("aa");
    const long_floor = scoring.derivedFloor(&long, defaultWeights(), 1.0, 0.3);
    // Skip every optional: the two first required keywords, 2 of max 100.
    try std.testing.expectApproxEqAbs(@as(f32, 0.02), long_floor, 1e-6);
}
