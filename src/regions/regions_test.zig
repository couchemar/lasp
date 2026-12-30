const evidence = @import("evidence.zig");
const hints_mod = @import("hints.zig");
const minish = @import("minish");
const outcome = @import("outcome.zig");
const std = @import("std");
const types = @import("types.zig");
const window = @import("window.zig");

const testing = std.testing;
const gen = minish.gen;
const seed_gen = gen.intRange(u32, 0, 1_000_000);

test "lineTable: line bounds and Content_Bytes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const t = try evidence.lineTable(arena.allocator(), "a b\ncc\n");
    try testing.expectEqual(@as(usize, 3), t.count());
    try testing.expectEqual(@as(u32, 2), t.content[0]);
    try testing.expectEqual(@as(u32, 2), t.content[1]);
    try testing.expectEqual(@as(u32, 0), t.content[2]);
    try testing.expectEqual(@as(usize, 4), t.end(0));
    try testing.expectEqual(@as(usize, 7), t.end(1));
}

test "outcome equality compares ambiguity sets by content" {
    const a = [_]u32{ 1, 3 };
    const b = [_]u32{ 3, 1 };
    const c = [_]u32{ 1, 2 };
    try testing.expect(outcome.outcomeEql(.{ .ambiguous = &a }, .{ .ambiguous = &b }));
    try testing.expect(!outcome.outcomeEql(.{ .ambiguous = &a }, .{ .ambiguous = &c }));
    try testing.expect(outcome.outcomeEql(.{ .explained = 2 }, .{ .explained = 2 }));
    try testing.expect(!outcome.outcomeEql(.unknown, .prose));
}

// ---------------------------------------------------------------------------
// Random evidence shared by the properties below.

const weights_pool = [_]f32{ 0.0, 0.2, 0.5, 0.7, 1.0 };

const Case = struct {
    source: []const u8,
    evidences: []types.GrammarEvidence,
    candidates: []types.Candidate,
    params: types.Params,
};

fn randomSource(rnd: std.Random, a: std.mem.Allocator) ![]const u8 {
    const alphabet = "ab c";
    var out: std.ArrayList(u8) = .empty;
    const line_n = rnd.intRangeAtMost(usize, 0, 16);
    for (0..line_n) |_| {
        const len = if (rnd.uintLessThan(u8, 5) == 0) 0 else rnd.intRangeAtMost(usize, 1, 10);
        for (0..len) |_| try out.append(a, alphabet[rnd.uintLessThan(usize, alphabet.len)]);
        try out.append(a, '\n');
    }
    if (rnd.boolean() and out.items.len > 0) _ = out.pop();
    return out.items;
}

fn randomSpans(rnd: std.Random, a: std.mem.Allocator, len: usize, max: usize) ![]types.Span {
    const spans = try a.alloc(types.Span, rnd.intRangeAtMost(usize, 0, max));
    for (spans) |*s| {
        const start = rnd.intRangeAtMost(usize, 0, len);
        s.* = .{ .start = start, .end = rnd.intRangeAtMost(usize, start, len) };
    }
    return spans;
}

fn randomEvents(rnd: std.Random, a: std.mem.Allocator, source: []const u8, lines: evidence.LineTable) ![]types.Ev {
    const evs = try a.alloc(types.Ev, if (source.len == 0) 0 else rnd.intRangeAtMost(usize, 0, 10));
    for (evs) |*e| {
        const start = rnd.uintLessThan(usize, source.len);
        e.* = .{
            .start = start,
            .region_end = rnd.intRangeAtMost(usize, start, source.len),
            .line = @intCast(evidence.lineOf(lines, start) + 1),
            .weight = weights_pool[rnd.uintLessThan(usize, weights_pool.len)],
            .class = rnd.uintLessThan(u32, 4),
        };
    }
    return evs;
}

/// 1-4 grammars over 1..grammar_n candidates, no prose grammar unless `prose`.
fn randomCase(rnd: std.Random, a: std.mem.Allocator, prose: bool) !Case {
    const source = try randomSource(rnd, a);
    const lines = try evidence.lineTable(a, source);
    const grammar_n = rnd.intRangeAtMost(usize, 1, 4);
    const cand_n = rnd.intRangeAtMost(usize, 1, grammar_n);
    const owner = try a.alloc(u32, grammar_n);
    for (owner, 0..) |*o, gi| o.* = if (gi < cand_n) @intCast(gi) else rnd.uintLessThan(u32, @intCast(cand_n));
    const candidates = try a.alloc(types.Candidate, cand_n);
    for (candidates, 0..) |*c, ci| {
        var members: std.ArrayList(u32) = .empty;
        for (owner, 0..) |o, gi| {
            if (o == ci) try members.append(a, @intCast(gi));
        }
        c.* = .{ .language = null, .grammars = members.items };
    }
    const total = grammar_n + @intFromBool(prose);
    const evidences = try a.alloc(types.GrammarEvidence, total);
    for (evidences, 0..) |*ev, gi| {
        ev.* = .{
            .candidate = if (gi < grammar_n) owner[gi] else 0,
            .prose = gi >= grammar_n,
            .events = try randomEvents(rnd, a, source, lines),
            .comments = try randomSpans(rnd, a, source.len, 2),
            .opaque_spans = try randomSpans(rnd, a, source.len, if (rnd.boolean()) 0 else 2),
        };
    }
    const params: types.Params = .{
        .window = rnd.intRangeAtMost(u32, 1, 9),
        .min_cov = weights_pool[rnd.uintLessThan(usize, 3)],
        .margin = weights_pool[rnd.uintLessThan(usize, 4)],
        .hysteresis = rnd.intRangeAtMost(u32, 1, 4),
        .tau_d = weights_pool[rnd.intRangeAtMost(usize, 1, 3)],
        .vis_share = weights_pool[rnd.intRangeAtMost(usize, 1, 4)],
        .comment_weight = weights_pool[rnd.uintLessThan(usize, weights_pool.len)],
    };
    return .{ .source = source, .evidences = evidences, .candidates = candidates, .params = params };
}

fn approxEq(x: f32, y: f32) bool {
    return @abs(x - y) <= 1e-3;
}

// Feature: region-discovery, Property 1: Byte credit equals the brute-force reference
test "property: byte credit equals the brute-force reference" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const c = try randomCase(prng.random(), a, false);
            const agg = try evidence.aggregate(a, c.source, c.evidences, c.candidates, c.params);
            const lines = agg.lines;
            for (c.candidates, agg.candidates) |cand, stats| {
                for (0..lines.count()) |li| {
                    var credit: f32 = 0;
                    var denom: u32 = 0;
                    bytes: for (lines.start(li)..lines.end(li)) |b| {
                        if (!evidence.isContentByte(c.source[b])) continue :bytes;
                        var best: f32 = 0;
                        var opaque_in_all = true;
                        for (cand.grammars) |gi| {
                            best = @max(best, referenceByte(c.evidences[gi], b, c.params.comment_weight));
                            if (!inSpans(c.evidences[gi].opaque_spans, b)) opaque_in_all = false;
                        }
                        if (opaque_in_all) continue :bytes;
                        credit += best;
                        denom += 1;
                    }
                    try testing.expect(approxEq(credit, stats.credit[li]));
                    try testing.expectEqual(denom, stats.denominator[li]);
                }
                for (cand.grammars) |gi| {
                    for (0..lines.count()) |li| {
                        var own: f32 = 0;
                        for (lines.start(li)..lines.end(li)) |b| {
                            if (evidence.isContentByte(c.source[b])) own += referenceByte(c.evidences[gi], b, c.params.comment_weight);
                        }
                        try testing.expect(approxEq(own, agg.grammar_credit[gi][li]));
                    }
                }
            }
        }
        /// Max weight of the events covering byte `b`, else the comment weight
        /// inside a comment, else 0 (Requirements 2.1, 2.2).
        fn referenceByte(ev: types.GrammarEvidence, b: usize, comment_weight: f32) f32 {
            var best: f32 = 0;
            for (ev.events) |e| {
                if (e.start <= b and b < e.region_end) best = @max(best, e.weight);
            }
            if (comment_weight > 0 and inSpans(ev.comments, b)) best = @max(best, comment_weight);
            return best;
        }
        fn inSpans(spans: []const types.Span, b: usize) bool {
            for (spans) |s| {
                if (s.start <= b and b < s.end) return true;
            }
            return false;
        }
    }.prop, .{ .num_runs = 100 });
}

fn expectSameDiscovery(x: types.Discovery, y: types.Discovery) !void {
    try testing.expectEqual(x.regions.len, y.regions.len);
    for (x.regions, y.regions) |r, s| {
        try testing.expectEqual(r.start, s.start);
        try testing.expectEqual(r.end, s.end);
        try testing.expectEqual(r.line, s.line);
        try testing.expectEqual(r.end_line, s.end_line);
        try testing.expect(outcome.outcomeEql(r.outcome, s.outcome));
        try testing.expectEqualSlices(u32, r.unobservable, s.unobservable);
        try testing.expectEqual(r.candidates.len, s.candidates.len);
        for (r.candidates, s.candidates) |rc, sc| {
            try testing.expectEqual(rc.candidate, sc.candidate);
            try testing.expectEqual(rc.coverage, sc.coverage);
            try testing.expectEqual(rc.score, sc.score);
            try testing.expectEqual(rc.classes, sc.classes);
            // Only the per-grammar list may grow; the common prefix is equal.
            try testing.expect(sc.grammars.len >= rc.grammars.len);
            for (rc.grammars, sc.grammars[0..rc.grammars.len]) |g, h| {
                try testing.expectEqual(g.grammar, h.grammar);
                try testing.expectEqual(g.coverage, h.coverage);
            }
        }
    }
    try testing.expectEqual(x.evidence.len, y.evidence.len);
    for (x.evidence, y.evidence) |e, f| {
        try testing.expectEqual(e.line, f.line);
        try testing.expect(outcome.outcomeEql(e.outcome, f.outcome));
        for (e.candidates, f.candidates) |p, q| {
            try testing.expectEqual(p.coverage, q.coverage);
            try testing.expectEqual(p.score, q.score);
            try testing.expectEqual(p.observable, q.observable);
        }
    }
}

// Feature: region-discovery, Property 2: Duplicate and alias grammars change nothing
// An exact duplicate and a `type`-renamed alias both reach `src/regions/` as
// the same events with the same class ids (the CLI half, equal class ids for
// an alias, is in `src/cli/regions_cmd_test.zig`).
test "property: a duplicate or alias grammar changes no Outcome, Region or score" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const c = try randomCase(rnd, a, rnd.boolean());
            const base = try outcome.discover(a, c.source, c.evidences, c.candidates, c.params, .{});
            // Copy one candidate grammar and append it to the same candidate.
            const ci = rnd.uintLessThan(usize, c.candidates.len);
            const members = c.candidates[ci].grammars;
            const copied = members[rnd.uintLessThan(usize, members.len)];
            const evidences = try a.alloc(types.GrammarEvidence, c.evidences.len + 1);
            @memcpy(evidences[0..c.evidences.len], c.evidences);
            evidences[c.evidences.len] = c.evidences[copied];
            const candidates = try a.dupe(types.Candidate, c.candidates);
            const grown = try a.alloc(u32, members.len + 1);
            @memcpy(grown[0..members.len], members);
            grown[members.len] = @intCast(c.evidences.len);
            candidates[ci].grammars = grown;
            const dup = try outcome.discover(a, c.source, evidences, candidates, c.params, .{});
            try expectSameDiscovery(base, dup);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-discovery, Property 3: The outcome rule matches its specification
test "property: classify matches the reference of Requirement 4" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const cands = try a.alloc(outcome.CandidateWindow, rnd.intRangeAtMost(usize, 0, 5));
            for (cands) |*cw| {
                const denom = rnd.intRangeAtMost(u32, 0, 20);
                cw.* = .{
                    .credit = @as(f32, @floatFromInt(rnd.intRangeAtMost(u32, 0, denom))) * weights_pool[rnd.uintLessThan(usize, weights_pool.len)],
                    .denom = denom,
                    .observable = rnd.uintLessThan(u8, 4) != 0,
                    .k = rnd.intRangeAtMost(u32, 0, 3),
                };
            }
            const content = rnd.intRangeAtMost(u32, 0, 20);
            const stats: outcome.WindowStats = .{ .content = content, .prose = rnd.intRangeAtMost(u32, 0, content), .candidates = cands };
            const params: types.Params = .{
                .min_cov = weights_pool[rnd.uintLessThan(usize, weights_pool.len)],
                .margin = weights_pool[rnd.uintLessThan(usize, weights_pool.len)],
                .prose_win = weights_pool[rnd.intRangeAtMost(usize, 1, 4)],
            };
            const got = try outcome.classify(a, params, stats, null);
            try testing.expect(outcome.outcomeEql(try reference(a, params, stats), got));
        }
        /// Requirement 3.4 then 4.1-4.5, written from the text.
        fn reference(a: std.mem.Allocator, params: types.Params, stats: outcome.WindowStats) !types.Outcome {
            if (stats.content > 0) {
                const share = @as(f32, @floatFromInt(stats.prose)) / @as(f32, @floatFromInt(stats.content));
                if (share >= params.prose_win) return .prose;
            }
            const scores = try a.alloc(f32, stats.candidates.len);
            const ok = try a.alloc(bool, stats.candidates.len);
            var best: f32 = 0;
            for (stats.candidates, scores, ok) |cw, *s, *e| {
                const cov: f32 = if (cw.denom == 0) 0 else cw.credit / @as(f32, @floatFromInt(cw.denom));
                s.* = cov * @log2(1.0 + @as(f32, @floatFromInt(cw.k)));
                e.* = cw.observable and cov >= params.min_cov and s.* > 0;
                if (e.* and s.* > best) best = s.*;
            }
            var set: std.ArrayList(u32) = .empty;
            for (scores, ok, 0..) |s, e, i| {
                if (e and s >= best * (1.0 - params.margin)) try set.append(a, @intCast(i));
            }
            return switch (set.items.len) {
                0 => .unknown,
                1 => .{ .explained = set.items[0] },
                else => .{ .ambiguous = set.items },
            };
        }
    }.prop, .{ .num_runs = 100 });
}

fn outcomeNames(o: types.Outcome, one: *[1]u32) []const u32 {
    return switch (o) {
        .explained => |ci| blk: {
            one[0] = ci;
            break :blk one;
        },
        .ambiguous => |set| set,
        .unknown, .prose => &.{},
    };
}

// Feature: region-discovery, Property 4: No explanation without visible evidence
// Line claim: on every non-blank line (per-line Outcomes, before smoothing) the
// named candidates are observable and have credited bytes in the Window.
// Region claim, with `hysteresis = 1` so a Region's Outcome is its lines'
// Outcome: some non-blank line of the Region shows the named candidate
// observable with credited bytes.
test "property: no line names an unobservable or zero-credit candidate" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            var c = try randomCase(rnd, a, rnd.boolean());
            if (rnd.boolean()) c.params.hysteresis = 1;
            const d = try outcome.discover(a, c.source, c.evidences, c.candidates, c.params, .{});
            var one: [1]u32 = undefined;
            for (d.evidence) |ev| {
                for (outcomeNames(ev.outcome, &one)) |ci| {
                    const lc = ev.candidates[ci];
                    try testing.expect(lc.observable);
                    try testing.expect(lc.coverage > 0);
                    try testing.expect(lc.score > 0);
                }
            }
            if (c.params.hysteresis != 1) return;
            for (d.regions) |r| {
                for (outcomeNames(r.outcome, &one)) |ci| {
                    // Some non-blank line of the Region names ci with visible evidence.
                    var seen = false;
                    lines: for (d.evidence) |ev| {
                        if (ev.line < r.line or ev.line > r.end_line) continue :lines;
                        if (ev.candidates[ci].observable and ev.candidates[ci].coverage > 0) seen = true;
                    }
                    try testing.expect(seen);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

fn runsOf(a: std.mem.Allocator, seq: []const types.Outcome) ![]usize {
    var lens: std.ArrayList(usize) = .empty;
    var i: usize = 0;
    while (i < seq.len) {
        var j = i + 1;
        while (j < seq.len and outcome.outcomeEql(seq[j], seq[i])) j += 1;
        try lens.append(a, j - i);
        i = j;
    }
    return lens.items;
}

/// Requirement 5.1 from its text: a run shorter than `hysteresis` takes the
/// Outcome of the previous kept run (after earlier replacements); the first
/// run is exempt.
fn referenceSmooth(a: std.mem.Allocator, seq: []const types.Outcome, hysteresis: u32) ![]types.Outcome {
    const out = try a.alloc(types.Outcome, seq.len);
    var i: usize = 0;
    var first = true;
    while (i < seq.len) {
        var j = i + 1;
        while (j < seq.len and outcome.outcomeEql(seq[j], seq[i])) j += 1;
        const value = if (first or j - i >= hysteresis) seq[i] else out[i - 1];
        for (out[i..j]) |*o| o.* = value;
        first = false;
        i = j;
    }
    return out;
}

// Feature: region-discovery, Property 5: Regions partition the file after hysteresis
test "property: smoothing equals Requirement 5.1 and leaves no short non-first run" {
    const alphabet = [_]types.Outcome{ .unknown, .prose, .{ .explained = 0 }, .{ .explained = 1 } };
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const seq = try a.alloc(types.Outcome, rnd.intRangeAtMost(usize, 0, 40));
            for (seq) |*o| o.* = alphabet[rnd.uintLessThan(usize, alphabet.len)];
            const hys = rnd.intRangeAtMost(u32, 1, 5);
            const got = try outcome.smoothSegmented(a, seq, hys, &.{});
            const want = try referenceSmooth(a, seq, hys);
            try testing.expectEqual(seq.len, got.len);
            for (want, got) |x, y| try testing.expect(outcome.outcomeEql(x, y));
            const lens = try runsOf(a, got);
            if (lens.len > 1) {
                for (lens[1..]) |len| try testing.expect(len >= hys);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "smoothing: exhaustive short sequences keep every non-first run at least hysteresis" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const alphabet = [_]types.Outcome{ .unknown, .prose, .{ .explained = 0 } };
    var buf: [6]types.Outcome = undefined;
    for (0..5) |len| {
        var total: usize = 1;
        for (0..len) |_| total *= alphabet.len;
        for (0..total) |code| {
            var c = code;
            for (0..len) |i| {
                buf[i] = alphabet[c % alphabet.len];
                c /= alphabet.len;
            }
            hysteresis: for (1..5) |hys| {
                const smoothed = try outcome.smoothSegmented(a, buf[0..len], @intCast(hys), &.{});
                try testing.expectEqual(len, smoothed.len);
                const lens = try runsOf(a, smoothed);
                if (lens.len < 2) continue :hysteresis;
                for (lens[1..]) |run_len| try testing.expect(run_len >= hys);
            }
        }
    }
}

test "property: Regions are contiguous, ordered and cover every line once" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const c = try randomCase(rnd, a, rnd.boolean());
            const d = try outcome.discover(a, c.source, c.evidences, c.candidates, c.params, .{});
            const lines = try evidence.lineTable(a, c.source);
            if (lines.count() == 0) {
                try testing.expectEqual(@as(usize, 0), d.regions.len);
                return;
            }
            try testing.expect(d.regions.len > 0);
            try testing.expectEqual(@as(usize, 0), d.regions[0].start);
            try testing.expectEqual(@as(u32, 1), d.regions[0].line);
            const last = d.regions[d.regions.len - 1];
            try testing.expectEqual(c.source.len, last.end);
            try testing.expectEqual(@as(u32, @intCast(lines.count())), last.end_line);
            for (d.regions) |r| try testing.expect(r.line <= r.end_line and r.start <= r.end);
            if (d.regions.len < 2) return;
            for (d.regions[0 .. d.regions.len - 1], d.regions[1..]) |r, s| {
                try testing.expectEqual(r.end, s.start);
                try testing.expectEqual(r.end_line + 1, s.line);
                try testing.expect(!outcome.outcomeEql(r.outcome, s.outcome));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// ---------------------------------------------------------------------------
// Windows and class counts.

test "windowBounds: radius, file ends, hint boundaries and the empty guard" {
    try testing.expectEqual(window.Bounds{ .lo = 5, .hi = 6 }, window.windowBounds(5, 1, 10, .{}));
    try testing.expectEqual(window.Bounds{ .lo = 3, .hi = 8 }, window.windowBounds(5, 5, 10, .{}));
    // An even window rounds the radius down: 4 / 2 = 2 lines each side.
    try testing.expectEqual(window.Bounds{ .lo = 3, .hi = 8 }, window.windowBounds(5, 4, 10, .{}));
    try testing.expectEqual(window.Bounds{ .lo = 0, .hi = 5 }, window.windowBounds(0, 9, 10, .{}));
    try testing.expectEqual(window.Bounds{ .lo = 5, .hi = 10 }, window.windowBounds(9, 9, 10, .{}));
    const hints: types.Hints = .{ .boundaries = &[_]usize{ 4, 7 } };
    try testing.expectEqual(window.Bounds{ .lo = 4, .hi = 7 }, window.windowBounds(5, 9, 10, hints));
    try testing.expectEqual(window.Bounds{ .lo = 0, .hi = 4 }, window.windowBounds(2, 9, 10, hints));
    try testing.expectEqual(window.Bounds{ .lo = 7, .hi = 10 }, window.windowBounds(8, 9, 10, hints));
    // Past the last line of the file the upper bound collapses onto the lower one.
    try testing.expectEqual(window.Bounds{ .lo = 12, .hi = 12 }, window.windowBounds(12, 1, 10, .{ .boundaries = &[_]usize{12} }));
}

test "diversity k counts classes, not class start lines (Requirement 2.4)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Class 0 starts on lines 1, 2 and 3; class 1 on line 2.
    const source = "x x\nx x\nx x\n";
    const ev = types.GrammarEvidence{
        .candidate = 0,
        .prose = false,
        .events = &[_]types.Ev{
            .{ .start = 0, .region_end = 1, .line = 1, .weight = 1, .class = 0 },
            .{ .start = 4, .region_end = 5, .line = 2, .weight = 1, .class = 0 },
            .{ .start = 6, .region_end = 7, .line = 2, .weight = 1, .class = 1 },
            .{ .start = 8, .region_end = 9, .line = 3, .weight = 1, .class = 0 },
        },
        .comments = &.{},
        .opaque_spans = &.{},
    };
    const cands = [_]types.Candidate{.{ .language = "x", .grammars = &[_]u32{0} }};
    const agg = try evidence.aggregate(a, source, &[_]types.GrammarEvidence{ev}, &cands, .{});
    const per = try outcome.classifyAll(a, agg, .{}, .{}, &.{});
    try testing.expectEqual(@as(u32, 2), per.classes[0][1]);
}

// ClassWindow equals a brute-force class count over monotone Windows,
// including Windows clipped by hint boundaries.
test "property: ClassWindow equals the brute-force class count" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const line_n = rnd.intRangeAtMost(usize, 0, 30);
            const classes = try a.alloc(types.ClassStarts, rnd.intRangeAtMost(usize, 0, 5));
            for (classes) |*cl| {
                var starts: std.ArrayList(u32) = .empty;
                for (0..line_n) |li| {
                    if (rnd.uintLessThan(u8, 4) == 0) try starts.append(a, @intCast(li));
                }
                cl.* = .{ .starts = starts.items };
            }
            const boundaries = try a.alloc(usize, rnd.intRangeAtMost(usize, 0, 3));
            for (boundaries) |*b| b.* = rnd.intRangeAtMost(usize, 0, line_n);
            const hints: types.Hints = .{ .boundaries = boundaries };
            const win = rnd.intRangeAtMost(u32, 1, 11);
            var cw = try window.ClassWindow.init(a, classes);
            for (0..line_n) |line| {
                const b = window.windowBounds(line, win, line_n, hints);
                var want: u32 = 0;
                for (classes) |cl| {
                    var present = false;
                    for (cl.starts) |s| {
                        if (s >= b.lo and s < b.hi) present = true;
                    }
                    if (present) want += 1;
                    try testing.expectEqual(present, window.classPresentInRange(cl.starts, b.lo, b.hi));
                }
                try testing.expectEqual(want, cw.advance(b.lo, b.hi));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// ---------------------------------------------------------------------------
// Blank lines and empty sources.

test "blank lines take the previous non-blank Outcome, leading blanks the first one" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Lines: blank, "x x x" (explained), blank, "y" (unknown), blank.
    const source = "\nx x x\n\ny\n";
    const ev = types.GrammarEvidence{
        .candidate = 0,
        .prose = false,
        .events = &[_]types.Ev{.{ .start = 1, .region_end = 6, .line = 2, .weight = 1, .class = 0 }},
        .comments = &.{},
        .opaque_spans = &.{},
    };
    const cands = [_]types.Candidate{.{ .language = "x", .grammars = &[_]u32{0} }};
    const agg = try evidence.aggregate(a, source, &[_]types.GrammarEvidence{ev}, &cands, .{});
    const per = try outcome.classifyAll(a, agg, .{ .window = 1, .hysteresis = 1 }, .{}, &.{});
    try testing.expectEqual(@as(usize, 5), per.outcome.len);
    try testing.expect(outcome.outcomeEql(.{ .explained = 0 }, per.outcome[0]));
    try testing.expect(outcome.outcomeEql(.{ .explained = 0 }, per.outcome[1]));
    try testing.expect(outcome.outcomeEql(.{ .explained = 0 }, per.outcome[2]));
    try testing.expect(outcome.outcomeEql(.unknown, per.outcome[3]));
    try testing.expect(outcome.outcomeEql(.unknown, per.outcome[4]));
}

test "an all-blank source is unknown on every line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cands = [_]types.Candidate{.{ .language = "x", .grammars = &[_]u32{0} }};
    const ev = types.GrammarEvidence{ .candidate = 0, .prose = false, .events = &.{}, .comments = &.{}, .opaque_spans = &.{} };
    const d = try outcome.discover(a, "\n \n\n", &[_]types.GrammarEvidence{ev}, &cands, .{}, .{});
    try testing.expectEqual(@as(usize, 1), d.regions.len);
    try testing.expect(outcome.outcomeEql(.unknown, d.regions[0].outcome));
    try testing.expectEqual(@as(usize, 0), d.evidence.len);
}

test "an empty source gives no Region and no evidence" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cands = [_]types.Candidate{.{ .language = "x", .grammars = &[_]u32{0} }};
    const ev = types.GrammarEvidence{ .candidate = 0, .prose = false, .events = &.{}, .comments = &.{}, .opaque_spans = &.{} };
    const d = try outcome.discover(a, "", &[_]types.GrammarEvidence{ev}, &cands, .{}, .{});
    try testing.expectEqual(@as(usize, 0), d.regions.len);
    try testing.expectEqual(@as(usize, 0), d.evidence.len);
}
// ---------------------------------------------------------------------------
// Hints (spec region-hints), Properties 4-6.
const label_pool = [_][]const u8{ "alpha", "beta", "gamma" };
/// Random full-line spans over `n_lines`; boundaries are the sorted unique span
/// edges (what `hints.fromHostEvents` derives with `boundary_hints` 1).
fn randomHints(rnd: std.Random, a: std.mem.Allocator, n_lines: usize, cand_n: usize, with_boundaries: bool) !types.Hints {
    var spans: std.ArrayList(types.SpanHint) = .empty;
    var bounds: std.ArrayList(usize) = .empty;
    if (n_lines > 0) {
        for (0..rnd.intRangeAtMost(usize, 0, 4)) |_| {
            const first = rnd.uintLessThan(usize, n_lines);
            const end = rnd.intRangeAtMost(usize, first + 1, n_lines);
            try spans.append(a, .{
                .first = @intCast(first),
                .end = @intCast(end),
                .label = label_pool[rnd.uintLessThan(usize, label_pool.len)],
                .label_source = "g:t",
                .candidate = if (rnd.boolean()) rnd.uintLessThan(u32, @intCast(cand_n)) else null,
            });
            try bounds.appendSlice(a, &.{ first, end });
        }
    }
    std.mem.sort(usize, bounds.items, {}, std.sort.asc(usize));
    var n: usize = 0;
    for (bounds.items) |v| {
        if (n == 0 or bounds.items[n - 1] != v) {
            bounds.items[n] = v;
            n += 1;
        }
    }
    return .{ .boundaries = if (with_boundaries) bounds.items[0..n] else &.{}, .spans = spans.items };
}
// Feature: region-hints, Property 4: Nothing crosses a hint edge
test "property: no Window and no Region crosses a hint edge" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const c = try randomCase(rnd, a, rnd.boolean());
            const lines = try evidence.lineTable(a, c.source);
            const h = try randomHints(rnd, a, lines.count(), c.candidates.len, true);
            var params = c.params;
            params.boundary_hints = 1;
            const d = try outcome.discover(a, c.source, c.evidences, c.candidates, params, h);
            for (h.boundaries) |b| {
                if (b == 0 or b >= lines.count()) continue;
                for (d.regions) |r| try testing.expect(!(r.line <= b and b < r.end_line));
                for (0..lines.count()) |li| {
                    const wb = window.windowBounds(li, params.window, lines.count(), h);
                    try testing.expect(!(wb.lo < b and b < wb.hi));
                }
            }
            // Boundary and class hints both off: the output is the no-hints output.
            var off = c.params;
            off.boundary_hints = 0;
            off.class_hint = 0;
            const plain = try outcome.discover(a, c.source, c.evidences, c.candidates, off, .{});
            const spans_only: types.Hints = .{ .spans = h.spans };
            const hinted = try outcome.discover(a, c.source, c.evidences, c.candidates, off, spans_only);
            try expectSameDiscovery(plain, hinted);
            for (hinted.regions) |r| try testing.expect(r.label == null);
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: region-hints, Property 5: Boundary hints ignore labels
test "property: replacing every label changes only the label fields" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const c = try randomCase(rnd, a, rnd.boolean());
            const lines = try evidence.lineTable(a, c.source);
            const h = try randomHints(rnd, a, lines.count(), c.candidates.len, true);
            const relabeled = try a.dupe(types.SpanHint, h.spans);
            for (relabeled) |*s| s.label = "other";
            var params = c.params;
            params.class_hint = 0;
            const x = try outcome.discover(a, c.source, c.evidences, c.candidates, params, h);
            const y = try outcome.discover(a, c.source, c.evidences, c.candidates, params, .{ .boundaries = h.boundaries, .spans = relabeled });
            try expectSameDiscovery(x, y);
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: region-hints, Property 6: Class hints never create evidence
test "property: a class hint explains only eligible candidates or forces unknown" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            const c = try randomCase(rnd, a, rnd.boolean());
            const lines = try evidence.lineTable(a, c.source);
            const h = try randomHints(rnd, a, lines.count(), c.candidates.len, false);
            var params = c.params;
            params.class_hint = weights_pool[rnd.intRangeAtMost(usize, 1, weights_pool.len - 1)] * 5;
            const with = try outcome.discover(a, c.source, c.evidences, c.candidates, params, h);
            params.class_hint = 0;
            const without = try outcome.discover(a, c.source, c.evidences, c.candidates, params, h);
            const span_of = try hints_mod.innermostSpans(a, lines.count(), h.spans);
            try testing.expectEqual(without.evidence.len, with.evidence.len);
            for (with.evidence, without.evidence) |w, wo| {
                try testing.expectEqual(w.line, wo.line);
                const labeled: ?u32 = if (span_of[w.line - 1]) |si| h.spans[si].candidate else null;
                if (outcome.outcomeEql(w.outcome, wo.outcome)) continue;
                var one: [1]u32 = undefined;
                const named = outcomeNames(w.outcome, &one);
                switch (w.outcome) {
                    .unknown => {
                        // Requirement 4.3: only an unobservable labeled Candidate forces unknown.
                        const lc = labeled orelse return error.UnknownWithoutLabel;
                        try testing.expect(!w.candidates[lc].observable);
                    },
                    .explained, .ambiguous => {
                        for (named) |ci| {
                            const lc = w.candidates[ci];
                            try testing.expect(lc.observable and lc.score > 0 and lc.coverage >= params.min_cov);
                        }
                        // A changed Outcome must involve the labeled Candidate.
                        const lab = labeled orelse return error.ChangedWithoutLabel;
                        try testing.expect(std.mem.indexOfScalar(u32, named, lab) != null);
                    },
                    .prose => return error.HintCreatedProse,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}
