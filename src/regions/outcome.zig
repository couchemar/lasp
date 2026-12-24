//! Stage 3: per-line Outcomes, hysteresis and Regions.
const evidence = @import("evidence.zig");
const hints_mod = @import("hints.zig");
const std = @import("std");
const types = @import("types.zig");
const window = @import("window.zig");
pub const PerLine = struct {
    /// One Outcome per line (0-based).
    outcome: []types.Outcome,
    /// Per candidate, per line.
    coverage: [][]f32,
    score: [][]f32,
    observable: [][]bool,
    classes: [][]u32,
};
fn sameSet(a: []const u32, b: []const u32) bool {
    if (a.len != b.len) return false;
    for (a) |x| {
        var found = false;
        for (b) |y| {
            if (x == y) found = true;
        }
        if (!found) return false;
    }
    return true;
}
pub fn outcomeEql(a: types.Outcome, b: types.Outcome) bool {
    return switch (a) {
        .explained => |x| switch (b) {
            .explained => |y| x == y,
            else => false,
        },
        .ambiguous => |xs| switch (b) {
            .ambiguous => |ys| sameSet(xs, ys),
            else => false,
        },
        .unknown => b == .unknown,
        .prose => b == .prose,
    };
}
fn isBlank(content: u32) bool {
    return content == 0;
}
/// One candidate's sums over one Window.
pub const CandidateWindow = struct {
    credit: f32,
    denom: u32,
    observable: bool,
    /// Equivalence_Classes with a qualifying event start in the Window.
    k: u32,
    pub fn coverage(self: CandidateWindow) f32 {
        return if (self.denom > 0) self.credit / @as(f32, @floatFromInt(self.denom)) else 0;
    }
    pub fn score(self: CandidateWindow) f32 {
        return self.coverage() * @log2(1.0 + @as(f32, @floatFromInt(self.k)));
    }
};
/// Everything Requirement 4 reads about one Window.
pub const WindowStats = struct {
    content: u32,
    prose: u32,
    candidates: []const CandidateWindow,
};
/// Requirement 4 for one Window: `prose` when Prose_Line bytes reach
/// `prose_win`; else eligible candidates are observable with coverage at least
/// `min_cov` and score above 0, and those within the relative margin of the
/// best win. `score > 0` implies credited bytes > 0 (Requirement 4.6).
/// `labeled` is the class-hint Candidate of the Window's line (decision D8):
/// `unknown` when it is unobservable (4.3), else its score is multiplied by
/// `1 + class_hint` when it is eligible on its unscaled evidence.
/// @quint_model("tests/quint/classify.qnt")
/// @quint_model("tests/quint/relations.qnt")
pub fn classify(allocator: std.mem.Allocator, params: types.Params, stats: WindowStats, labeled: ?u32) !types.Outcome {
    if (stats.content > 0 and
        @as(f32, @floatFromInt(stats.prose)) / @as(f32, @floatFromInt(stats.content)) >= params.prose_win) return .prose;
    if (labeled) |li| {
        if (!stats.candidates[li].observable) return .unknown;
    }
    var best: f32 = 0;
    for (stats.candidates, 0..) |cw, ci| {
        if (eligible(params, cw)) best = @max(best, hintedScore(params, cw, ci, labeled));
    }
    const floor = best * (1.0 - params.margin);
    var winners: std.ArrayList(u32) = .empty;
    for (stats.candidates, 0..) |cw, ci| {
        if (eligible(params, cw) and hintedScore(params, cw, ci, labeled) >= floor) try winners.append(allocator, @intCast(ci));
    }
    return switch (winners.items.len) {
        0 => .unknown,
        1 => .{ .explained = winners.items[0] },
        else => .{ .ambiguous = try winners.toOwnedSlice(allocator) },
    };
}
fn eligible(params: types.Params, cw: CandidateWindow) bool {
    return cw.observable and cw.coverage() >= params.min_cov and cw.score() > 0;
}
/// The score `classify` compares: scaled by `1 + class_hint` for the labeled Candidate.
fn hintedScore(params: types.Params, cw: CandidateWindow, ci: usize, labeled: ?u32) f32 {
    const factor: f32 = if (labeled != null and labeled.? == ci) 1.0 + params.class_hint else 1.0;
    return cw.score() * factor;
}
/// Window sums over lines: prefix tables for every per-line quantity a Window
/// reads, plus one sliding class counter per candidate. Windows must be
/// visited with non-decreasing bounds (`windowBounds` in line order).
const WindowScan = struct {
    agg: evidence.Aggregated,
    vis_share: f32,
    content: []const u32,
    prose: []const u32,
    credit: []const []const f32,
    denom: []const []const u32,
    grammar_opaque: []const []const u32,
    class_windows: []window.ClassWindow,
    /// One entry per candidate, reused by every `stats` call.
    row: []CandidateWindow,
    fn init(allocator: std.mem.Allocator, agg: evidence.Aggregated, vis_share: f32) !WindowScan {
        const prose_bytes = try allocator.alloc(u32, agg.lines.count());
        for (prose_bytes, agg.prose, agg.lines.content) |*p, is_prose, c| p.* = if (is_prose) c else 0;
        const credit = try allocator.alloc([]const f32, agg.candidates.len);
        const denom = try allocator.alloc([]const u32, agg.candidates.len);
        for (agg.candidates, credit, denom) |cand, *cr, *de| {
            cr.* = try window.prefixSums(f32, allocator, cand.credit);
            de.* = try window.prefixSums(u32, allocator, cand.denominator);
        }
        const grammar_opaque = try allocator.alloc([]const u32, agg.grammar_opaque.len);
        for (agg.grammar_opaque, grammar_opaque) |row, *out| out.* = try window.prefixSums(u32, allocator, row);
        const class_windows = try allocator.alloc(window.ClassWindow, agg.candidates.len);
        for (agg.candidates, class_windows) |cand, *clw| clw.* = try window.ClassWindow.init(allocator, cand.classes);
        return .{
            .agg = agg,
            .vis_share = vis_share,
            .content = try window.prefixSums(u32, allocator, agg.lines.content),
            .prose = try window.prefixSums(u32, allocator, prose_bytes),
            .credit = credit,
            .denom = denom,
            .grammar_opaque = grammar_opaque,
            .class_windows = class_windows,
            .row = try allocator.alloc(CandidateWindow, agg.candidates.len),
        };
    }
    /// The sums over Window `b`; the candidate entries live until the next call.
    fn stats(self: WindowScan, b: window.Bounds) WindowStats {
        const content = window.rangeSum(u32, self.content, b.lo, b.hi);
        for (self.agg.candidates, self.row, self.class_windows, 0..) |cand, *cw, *clw, ci| {
            // A grammar is unobservable when its opaque bytes exceed 1 - vis_share
            // of the Window; the candidate when all its grammars are (2.6).
            var observable = false;
            for (cand.grammars) |gi| {
                const opaque_win: f32 = @floatFromInt(window.rangeSum(u32, self.grammar_opaque[gi], b.lo, b.hi));
                if (!(content > 0 and opaque_win > (1.0 - self.vis_share) * @as(f32, @floatFromInt(content)))) observable = true;
            }
            cw.* = .{
                .credit = window.rangeSum(f32, self.credit[ci], b.lo, b.hi),
                .denom = window.rangeSum(u32, self.denom[ci], b.lo, b.hi),
                .observable = observable,
                .k = clw.advance(b.lo, b.hi),
            };
        }
        return .{ .content = content, .prose = window.rangeSum(u32, self.prose, b.lo, b.hi), .candidates = self.row };
    }
};
fn allocRows(comptime T: type, allocator: std.mem.Allocator, rows: usize, cols: usize) ![][]T {
    const out = try allocator.alloc([]T, rows);
    for (out) |*row| row.* = try allocator.alloc(T, cols);
    return out;
}
/// Blank lines take the nearest preceding non-blank Outcome, or the first
/// non-blank one at the start of the file (Requirement 4.7).
fn fillBlankLines(outcome: []types.Outcome, content: []const u32) void {
    var first_nonblank: ?types.Outcome = null;
    for (outcome, content) |o, c| {
        if (!isBlank(c)) {
            first_nonblank = o;
            break;
        }
    }
    var prev: ?types.Outcome = null;
    for (outcome, content) |*o, c| {
        if (isBlank(c)) {
            o.* = prev orelse first_nonblank orelse .unknown;
        } else {
            prev = o.*;
        }
    }
}
/// Requirement 4 for every line, plus the blank-line rule (4.7). `span_of` is
/// `hints.innermostSpans` per line (empty when there are no spans); with
/// `class_hint > 0` each line's innermost span names its labeled Candidate.
pub fn classifyAll(
    allocator: std.mem.Allocator,
    agg: evidence.Aggregated,
    params: types.Params,
    hints: types.Hints,
    span_of: []const ?u32,
) !PerLine {
    const n = agg.lines.count();
    const cand_n = agg.candidates.len;
    const scan = try WindowScan.init(allocator, agg, params.vis_share);
    const per: PerLine = .{
        .outcome = try allocator.alloc(types.Outcome, n),
        .coverage = try allocRows(f32, allocator, cand_n, n),
        .score = try allocRows(f32, allocator, cand_n, n),
        .observable = try allocRows(bool, allocator, cand_n, n),
        .classes = try allocRows(u32, allocator, cand_n, n),
    };
    const class_hints = params.class_hint > 0 and span_of.len == n;
    for (0..n) |line| {
        const stats = scan.stats(window.windowBounds(line, params.window, n, hints));
        for (stats.candidates, 0..) |cw, ci| {
            per.coverage[ci][line] = cw.coverage();
            per.score[ci][line] = cw.score();
            per.observable[ci][line] = cw.observable;
            per.classes[ci][line] = cw.k;
        }
        const labeled: ?u32 = if (!class_hints) null else if (span_of[line]) |si| hints.spans[si].candidate else null;
        per.outcome[line] = try classify(allocator, params, stats, labeled);
    }
    fillBlankLines(per.outcome, agg.lines.content);
    return per;
}
/// Replaces every run shorter than `hysteresis` by the Outcome of the previous
/// kept run (after earlier replacements), except the first run, then coalesces.
pub fn smooth(allocator: std.mem.Allocator, outcomes: []const types.Outcome, hysteresis: u32) ![]types.Outcome {
    return smoothSegmented(allocator, outcomes, hysteresis, &.{});
}

/// `smooth` run independently on each segment between sorted `boundaries`
/// (decision D9): a run never absorbs, or is absorbed by, a run across an edge.
/// @quint_model("tests/quint/smooth.qnt")
pub fn smoothSegmented(allocator: std.mem.Allocator, outcomes: []const types.Outcome, hysteresis: u32, boundaries: []const usize) ![]types.Outcome {
    if (boundaries.len == 0) return smoothOne(allocator, outcomes, hysteresis);
    const out = try allocator.alloc(types.Outcome, outcomes.len);
    var start: usize = 0;
    for (boundaries) |b| {
        if (b <= start or b >= outcomes.len) continue;
        const part = try smoothOne(allocator, outcomes[start..b], hysteresis);
        @memcpy(out[start..b], part);
        start = b;
    }
    const part = try smoothOne(allocator, outcomes[start..], hysteresis);
    @memcpy(out[start..], part);
    return out;
}

fn smoothOne(allocator: std.mem.Allocator, outcomes: []const types.Outcome, hysteresis: u32) ![]types.Outcome {
    if (outcomes.len == 0) return allocator.alloc(types.Outcome, 0);
    const Run = struct { outcome: types.Outcome, len: usize };
    var runs: std.ArrayList(Run) = .empty;
    var start: usize = 0;
    for (outcomes, 0..) |o, i| {
        if (i > 0 and !outcomeEql(outcomes[i - 1], o)) {
            try runs.append(allocator, .{ .outcome = outcomes[start], .len = i - start });
            start = i;
        }
    }
    try runs.append(allocator, .{ .outcome = outcomes[start], .len = outcomes.len - start });
    var kept: std.ArrayList(Run) = .empty;
    for (runs.items, 0..) |run, i| {
        const effective = if (i == 0 or run.len >= hysteresis) run.outcome else kept.items[kept.items.len - 1].outcome;
        if (kept.items.len > 0 and outcomeEql(kept.items[kept.items.len - 1].outcome, effective)) {
            kept.items[kept.items.len - 1].len += run.len;
        } else {
            try kept.append(allocator, .{ .outcome = effective, .len = run.len });
        }
    }
    const out = try allocator.alloc(types.Outcome, outcomes.len);
    var i: usize = 0;
    for (kept.items) |run| {
        for (0..run.len) |_| {
            out[i] = run.outcome;
            i += 1;
        }
    }
    return out;
}
/// Candidates with coverage above zero over lines `[start, end)`, in output
/// order: score descending, coverage descending, candidate index.
fn regionCandidates(allocator: std.mem.Allocator, agg: evidence.Aggregated, start: usize, end: usize) ![]types.RegionCandidate {
    var cands: std.ArrayList(types.RegionCandidate) = .empty;
    for (agg.candidates, 0..) |cand, ci| {
        var denom_total: u32 = 0;
        var credit_total: f32 = 0;
        for (start..end) |li| {
            denom_total += cand.denominator[li];
            credit_total += cand.credit[li];
        }
        if (denom_total == 0 or credit_total == 0) continue;
        const denom: f32 = @floatFromInt(denom_total);
        var k: u32 = 0;
        for (cand.classes) |cl| {
            if (window.classPresentInRange(cl.starts, start, end)) k += 1;
        }
        const grammars = try allocator.alloc(types.GrammarCoverage, cand.grammars.len);
        for (cand.grammars, grammars) |gi, *g| {
            var gc: f32 = 0;
            for (start..end) |li| gc += agg.grammar_credit[gi][li];
            g.* = .{ .grammar = gi, .coverage = gc / denom };
        }
        const cw = CandidateWindow{ .credit = credit_total, .denom = denom_total, .observable = true, .k = k };
        try cands.append(allocator, .{ .candidate = @intCast(ci), .coverage = cw.coverage(), .score = cw.score(), .classes = k, .grammars = grammars });
    }
    std.mem.sort(types.RegionCandidate, cands.items, {}, struct {
        fn lessThan(_: void, a: types.RegionCandidate, b: types.RegionCandidate) bool {
            if (a.score != b.score) return a.score > b.score;
            if (a.coverage != b.coverage) return a.coverage > b.coverage;
            return a.candidate < b.candidate;
        }
    }.lessThan);
    return cands.toOwnedSlice(allocator);
}
/// Candidates unobservable on more than half the lines `[start, end)`.
fn regionUnobservable(allocator: std.mem.Allocator, per_line: PerLine, start: usize, end: usize) ![]u32 {
    var out: std.ArrayList(u32) = .empty;
    for (per_line.observable, 0..) |row, ci| {
        var hidden: usize = 0;
        for (row[start..end]) |o| {
            if (!o) hidden += 1;
        }
        if (hidden * 2 > end - start) try out.append(allocator, @intCast(ci));
    }
    return out.toOwnedSlice(allocator);
}
/// Region-level evidence over a run of lines, as one span (design D: the
/// reported numbers describe what the agent will read).
pub fn buildRegions(
    allocator: std.mem.Allocator,
    agg: evidence.Aggregated,
    per_line: PerLine,
    smoothed: []const types.Outcome,
    boundaries: []const usize,
) ![]types.Region {
    const lines = agg.lines;
    var regions: std.ArrayList(types.Region) = .empty;
    var start: usize = 0;
    var bi: usize = 0; // boundaries are sorted and unique; i + 1 only grows
    for (smoothed, 0..) |o, i| {
        const at_end = i + 1 == smoothed.len;
        while (bi < boundaries.len and boundaries[bi] < i + 1) bi += 1;
        const next_is_boundary = !at_end and bi < boundaries.len and boundaries[bi] == i + 1;
        if (!at_end and outcomeEql(smoothed[i + 1], o) and !next_is_boundary) continue;
        const end = i + 1;
        try regions.append(allocator, .{
            .start = lines.start(start),
            .end = lines.end(end - 1),
            .line = @intCast(start + 1),
            .end_line = @intCast(end),
            .outcome = smoothed[start],
            .candidates = try regionCandidates(allocator, agg, start, end),
            .unobservable = try regionUnobservable(allocator, per_line, start, end),
        });
        start = end;
    }
    return regions.toOwnedSlice(allocator);
}
fn lineEvidence(allocator: std.mem.Allocator, agg: evidence.Aggregated, per_line: PerLine) ![]types.LineEvidence {
    var out: std.ArrayList(types.LineEvidence) = .empty;
    for (agg.lines.content, 0..) |content, li| {
        if (isBlank(content)) continue;
        const cands = try allocator.alloc(types.LineCandidate, agg.candidates.len);
        for (cands, 0..) |*c, ci| {
            c.* = .{
                .candidate = @intCast(ci),
                .coverage = per_line.coverage[ci][li],
                .score = per_line.score[ci][li],
                .classes = per_line.classes[ci][li],
                .observable = per_line.observable[ci][li],
            };
        }
        try out.append(allocator, .{ .line = @intCast(li + 1), .outcome = per_line.outcome[li], .candidates = cands });
    }
    return out.toOwnedSlice(allocator);
}
pub fn discover(
    allocator: std.mem.Allocator,
    source: []const u8,
    evidences: []const types.GrammarEvidence,
    candidates: []const types.Candidate,
    params: types.Params,
    hints: types.Hints,
) !types.Discovery {
    const agg = try evidence.aggregate(allocator, source, evidences, candidates, params);
    const span_of = try hints_mod.innermostSpans(allocator, agg.lines.count(), hints.spans);
    const per_line = try classifyAll(allocator, agg, params, hints, span_of);
    const smoothed = try smoothSegmented(allocator, per_line.outcome, params.hysteresis, hints.boundaries);
    const regions = try buildRegions(allocator, agg, per_line, smoothed, hints.boundaries);
    // Requirement 5.1/5.2: with boundary hints on, a Region lying fully inside
    // the innermost span of its first line reports that span's raw label and
    // source (D7).
    if (params.boundary_hints == 1) {
        for (regions) |*r| {
            const si = span_of[r.line - 1] orelse continue;
            const sp = hints.spans[si];
            if (r.end_line > sp.end) continue;
            r.label = sp.label;
            r.label_source = sp.label_source;
        }
    }
    return .{
        .regions = regions,
        .evidence = try lineEvidence(allocator, agg, per_line),
    };
}
