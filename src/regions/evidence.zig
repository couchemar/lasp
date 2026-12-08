//! Stage 2: turn per-grammar events into per-line evidence.
//!
//! Pure: source bytes and plain arrays in, line-indexed arrays out. One line
//! table is the single owner of line boundaries.
const std = @import("std");
const types = @import("types.zig");
pub fn isContentByte(c: u8) bool {
    return !std.ascii.isWhitespace(c);
}
/// Line boundaries plus per-line Content_Byte counts. Line `i` (0-based) spans
/// `start(i)..end(i)`; `count()` is the number of lines (0 for empty source).
pub const LineTable = struct {
    starts: []const usize,
    content: []const u32,
    source_len: usize,
    pub fn count(self: LineTable) usize {
        return self.starts.len;
    }
    pub fn start(self: LineTable, i: usize) usize {
        return self.starts[i];
    }
    pub fn end(self: LineTable, i: usize) usize {
        return if (i + 1 < self.starts.len) self.starts[i + 1] else self.source_len;
    }
};
pub fn lineTable(allocator: std.mem.Allocator, source: []const u8) !LineTable {
    if (source.len == 0) {
        return .{ .starts = try allocator.alloc(usize, 0), .content = try allocator.alloc(u32, 0), .source_len = 0 };
    }
    var starts: std.ArrayList(usize) = .empty;
    try starts.append(allocator, 0);
    for (source, 0..) |c, i| {
        if (c == '\n') try starts.append(allocator, i + 1);
    }
    const owned_starts = try starts.toOwnedSlice(allocator);
    const content = try allocator.alloc(u32, owned_starts.len);
    for (owned_starts, 0..) |s, i| {
        const e = if (i + 1 < owned_starts.len) owned_starts[i + 1] else source.len;
        var n: u32 = 0;
        for (source[s..e]) |c| {
            if (isContentByte(c)) n += 1;
        }
        content[i] = n;
    }
    return .{ .starts = owned_starts, .content = content, .source_len = source.len };
}
pub const CandidateStats = struct {
    grammars: []const u32,
    /// Credited Content_Bytes per line (candidate credit = per-byte max over its grammars).
    credit: []const f32,
    /// Coverage denominator per line: content minus prose lines and common opaque bytes.
    denominator: []const u32,
    classes: []const types.ClassStarts,
};
pub const Aggregated = struct {
    lines: LineTable,
    candidates: []const CandidateStats,
    /// Per grammar, per line: content bytes inside its long string-like tokens.
    grammar_opaque: []const []const u32,
    /// Per grammar, per line: credited content bytes from that grammar alone
    /// (zero for a grammar outside every candidate, such as the prose detector).
    grammar_credit: []const []const f32,
    /// Per line: is it a Prose_Line.
    prose: []const bool,
};
/// Walks `span`'s Content_Bytes and folds each into `values` with `combine`.
fn paint(comptime T: type, values: []T, source: []const u8, span: types.Span, value: T, comptime combine: fn (T, T) T) void {
    const end = @min(span.end, source.len);
    var i = span.start;
    while (i < end) : (i += 1) {
        if (!isContentByte(source[i])) continue;
        values[i] = combine(values[i], value);
    }
}
fn maxWeight(a: f32, b: f32) f32 {
    return @max(a, b);
}
fn markOnce(a: bool, b: bool) bool {
    return a or b;
}
fn paintMax(credit: []f32, source: []const u8, span: types.Span, weight: f32) void {
    paint(f32, credit, source, span, weight, maxWeight);
}
/// Marks in `mask` the Content_Bytes inside `span`; overlapping spans mark a
/// byte once.
fn markSpan(mask: []bool, source: []const u8, span: types.Span) void {
    paint(bool, mask, source, span, true, markOnce);
}
fn LineSum(comptime T: type) type {
    return if (T == bool) u32 else T;
}
/// Per line: the sum of the per-byte `values` (a `bool` mask counts its marks).
fn lineSums(comptime T: type, allocator: std.mem.Allocator, values: []const T, lines: LineTable) ![]LineSum(T) {
    const sums = try allocator.alloc(LineSum(T), lines.count());
    for (sums, 0..) |*s, li| {
        s.* = 0;
        for (values[lines.start(li)..lines.end(li)]) |v| s.* += if (T == bool) @intFromBool(v) else v;
    }
    return sums;
}
/// Prose_Lines: lines whose Content_Bytes the prose grammars' events cover for
/// at least `prose_share`. No prose grammar means no Prose_Line.
fn proseLines(allocator: std.mem.Allocator, source: []const u8, lines: LineTable, evidences: []const types.GrammarEvidence, prose_share: f32) ![]bool {
    const prose = try allocator.alloc(bool, lines.count());
    @memset(prose, false);
    const covered = try allocator.alloc(bool, source.len);
    @memset(covered, false);
    var any_prose = false;
    for (evidences) |ev| {
        if (!ev.prose) continue;
        any_prose = true;
        for (ev.events) |e| markSpan(covered, source, .{ .start = e.start, .end = e.region_end });
    }
    if (!any_prose) return prose;
    const counts = try lineSums(bool, allocator, covered, lines);
    for (prose, counts, lines.content) |*p, n, content| {
        if (content == 0) continue;
        p.* = @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(content)) >= prose_share;
    }
    return prose;
}
/// Paints one grammar's byte credit into `scratch` (Requirements 2.1, 2.2):
/// the maximum event weight per Content_Byte, comments at `comment_weight`.
fn paintGrammar(scratch: []f32, source: []const u8, ev: types.GrammarEvidence, comment_weight: f32) void {
    @memset(scratch, 0);
    for (ev.events) |e| paintMax(scratch, source, .{ .start = e.start, .end = e.region_end }, e.weight);
    if (comment_weight > 0) {
        for (ev.comments) |span| paintMax(scratch, source, span, comment_weight);
    }
}

const CreditInputs = struct {
    lines: LineTable,
    prose: []const bool,
    /// Per byte: the candidate's credit (max over its grammars).
    byte_credit: []const f32,
    /// Per byte: how many of the candidate's grammars hold it opaque.
    opaque_seen: []const u32,
    grammar_n: u32,
};
/// Per-line credit and denominator of one candidate. Bytes opaque in every
/// grammar of the candidate leave both numerator and denominator (Requirement
/// 2.7); Prose_Lines contribute nothing (3.3).
fn candidateCredit(allocator: std.mem.Allocator, in: CreditInputs) !struct { credit: []f32, denominator: []u32 } {
    const line_count = in.lines.count();
    const credit = try allocator.alloc(f32, line_count);
    const denominator = try allocator.alloc(u32, line_count);
    for (0..line_count) |li| {
        credit[li] = 0;
        denominator[li] = 0;
        if (in.prose[li]) continue;
        var common_opaque: u32 = 0;
        for (in.lines.start(li)..in.lines.end(li)) |i| {
            if (in.grammar_n > 0 and in.opaque_seen[i] == in.grammar_n) {
                common_opaque += 1;
            } else {
                credit[li] += in.byte_credit[i];
            }
        }
        denominator[li] = in.lines.content[li] -| common_opaque;
    }
    return .{ .credit = credit, .denominator = denominator };
}
/// Per Equivalence_Class of a candidate: the sorted distinct start lines of its
/// events whose weight is at least `tau_d` (Requirement 2.4).
fn classStarts(allocator: std.mem.Allocator, evidences: []const types.GrammarEvidence, grammars: []const u32, tau_d: f32) ![]types.ClassStarts {
    var class_n: usize = 0;
    for (grammars) |gi| {
        for (evidences[gi].events) |e| class_n = @max(class_n, @as(usize, e.class) + 1);
    }
    const lists = try allocator.alloc(std.ArrayList(u32), class_n);
    for (lists) |*l| l.* = .empty;
    for (grammars) |gi| {
        for (evidences[gi].events) |e| {
            if (e.weight >= tau_d) try lists[e.class].append(allocator, e.line -| 1);
        }
    }
    const classes = try allocator.alloc(types.ClassStarts, class_n);
    for (classes, lists) |*out, *l| {
        std.mem.sort(u32, l.items, {}, std.sort.asc(u32));
        var n: usize = 0;
        for (l.items) |v| {
            if (n == 0 or l.items[n - 1] != v) {
                l.items[n] = v;
                n += 1;
            }
        }
        out.* = .{ .starts = l.items[0..n] };
    }
    return classes;
}
const OpaqueMasks = struct {
    masks: []const []bool,
    rows: []const []const u32,
};

/// One content-byte mask per grammar plus its per-line counts.
fn opaqueMasks(allocator: std.mem.Allocator, source: []const u8, lines: LineTable, evidences: []const types.GrammarEvidence) !OpaqueMasks {
    const masks = try allocator.alloc([]bool, evidences.len);
    const rows = try allocator.alloc([]const u32, evidences.len);
    for (masks, rows, evidences) |*mask, *row, ev| {
        mask.* = try allocator.alloc(bool, source.len);
        @memset(mask.*, false);
        for (ev.opaque_spans) |span| markSpan(mask.*, source, span);
        row.* = try lineSums(bool, allocator, mask.*, lines);
    }
    return .{ .masks = masks, .rows = rows };
}

const CandidateStatsInputs = struct {
    source: []const u8,
    lines: LineTable,
    evidences: []const types.GrammarEvidence,
    candidates: []const types.Candidate,
    prose: []const bool,
    opaque_masks: []const []bool,
    params: types.Params,
};

/// Per candidate: byte-max credit, line credit/denominator, class starts, and
/// the per-grammar line credit used by region-level evidence.
fn candidateStats(allocator: std.mem.Allocator, in: CandidateStatsInputs) !struct { stats: []CandidateStats, grammar_credit: []const []const f32 } {
    const zero_row = try allocator.alloc(f32, in.lines.count());
    @memset(zero_row, 0);
    const grammar_credit = try allocator.alloc([]const f32, in.evidences.len);
    @memset(grammar_credit, zero_row);
    const scratch = try allocator.alloc(f32, in.source.len);
    const byte_credit = try allocator.alloc(f32, in.source.len);
    const opaque_seen = try allocator.alloc(u32, in.source.len);
    const stats = try allocator.alloc(CandidateStats, in.candidates.len);
    for (in.candidates, stats) |cand, *out| {
        @memset(byte_credit, 0);
        @memset(opaque_seen, 0);
        for (cand.grammars) |gi| {
            // Each grammar is painted once: its own line sums and the candidate max.
            paintGrammar(scratch, in.source, in.evidences[gi], in.params.comment_weight);
            grammar_credit[gi] = try lineSums(f32, allocator, scratch, in.lines);
            for (byte_credit, scratch) |*b, v| b.* = @max(b.*, v);
            for (opaque_seen, in.opaque_masks[gi]) |*seen, m| seen.* += @intFromBool(m);
        }
        const cc = try candidateCredit(allocator, .{
            .lines = in.lines,
            .prose = in.prose,
            .byte_credit = byte_credit,
            .opaque_seen = opaque_seen,
            .grammar_n = @intCast(cand.grammars.len),
        });
        out.* = .{
            .grammars = cand.grammars,
            .credit = cc.credit,
            .denominator = cc.denominator,
            .classes = try classStarts(allocator, in.evidences, cand.grammars, in.params.tau_d),
        };
    }
    return .{ .stats = stats, .grammar_credit = grammar_credit };
}

/// Stage 2 entry point. `candidates[c].grammars` indexes `evidences`.
pub fn aggregate(
    allocator: std.mem.Allocator,
    source: []const u8,
    evidences: []const types.GrammarEvidence,
    candidates: []const types.Candidate,
    params: types.Params,
) !Aggregated {
    const lines = try lineTable(allocator, source);
    const opaque_result = try opaqueMasks(allocator, source, lines, evidences);
    const prose = try proseLines(allocator, source, lines, evidences, params.prose_share);
    const computed = try candidateStats(allocator, .{
        .source = source,
        .lines = lines,
        .evidences = evidences,
        .candidates = candidates,
        .prose = prose,
        .opaque_masks = opaque_result.masks,
        .params = params,
    });
    return .{
        .lines = lines,
        .candidates = computed.stats,
        .grammar_opaque = opaque_result.rows,
        .grammar_credit = computed.grammar_credit,
        .prose = prose,
    };
}
/// 0-based line index containing byte `pos`.
pub fn lineOf(lines: LineTable, pos: usize) usize {
    var lo: usize = 0;
    var hi: usize = lines.count();
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (lines.start(mid) <= pos) lo = mid + 1 else hi = mid;
    }
    return if (lo == 0) 0 else lo - 1;
}
