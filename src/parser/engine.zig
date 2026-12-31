//! @alloy_model tests/alloy/engine_cursor.als
const comment_run_index = @import("comment_run_index.zig");
const compiler = @import("../grammar/compiler.zig");
const events_mod = @import("events.zig");
const loader = @import("../grammar/loader.zig");
const resemblance = @import("resemblance.zig");
const scan_index = @import("scan_index.zig");
const std = @import("std");
const token_vocab = @import("../grammar/token_vocab.zig");
const tokenizer = @import("tokenizer.zig");
const utf8 = @import("../utf8.zig");

const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;
const Automaton = compiler.Automaton;
const MatchQuality = compiler.MatchQuality;
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const TokenMatcher = loader.TokenMatcher;

const EventInfo = struct {
    type_name: []const u8,
    pattern_index: usize,
};

// --- LookbackBuffer: dynamically-sized circular buffer ---

pub const LookbackBuffer = struct {
    entries: [][]const u8,
    capacity: usize,
    count: usize = 0,
    write_pos: usize = 0,

    pub fn init(allocator: std.mem.Allocator, requested_capacity: usize) !LookbackBuffer {
        const cap = @max(requested_capacity, 4);
        const entries = try allocator.alloc([]const u8, cap);
        @memset(entries, &.{});
        return .{ .entries = entries, .capacity = cap };
    }

    /// What one `push` overwrote: enough to undo it.
    pub const Undo = struct {
        evicted: []const u8,
        was_full: bool,
    };

    pub fn push(self: *LookbackBuffer, text: []const u8) void {
        _ = self.pushWithUndo(text);
    }

    pub fn pushWithUndo(self: *LookbackBuffer, text: []const u8) Undo {
        const undo: Undo = .{ .evicted = self.entries[self.write_pos], .was_full = self.count >= self.capacity };
        self.entries[self.write_pos] = text;
        self.write_pos = (self.write_pos + 1) % self.capacity;
        if (self.count < self.capacity) self.count += 1;
        return undo;
    }

    /// Reverses the most recent not yet undone `pushWithUndo` (last in, first out).
    pub fn unpush(self: *LookbackBuffer, undo: Undo) void {
        self.write_pos = (self.write_pos + self.capacity - 1) % self.capacity;
        self.entries[self.write_pos] = undo.evicted;
        if (!undo.was_full) self.count -= 1;
    }

    pub fn contains(self: LookbackBuffer, text: []const u8) bool {
        const valid = @min(self.count, self.capacity);
        for (0..valid) |i| {
            // Read from oldest to newest
            const idx = if (self.count >= self.capacity)
                (self.write_pos + i) % self.capacity
            else
                i;
            if (std.mem.eql(u8, self.entries[idx], text)) return true;
        }
        return false;
    }

    /// Check if any of the last `window` entries matches any value in `values`.
    pub fn containsAny(self: LookbackBuffer, values: []const []const u8, window: usize) bool {
        const valid = @min(self.count, @min(window, self.capacity));
        for (0..valid) |i| {
            // Read from newest to oldest
            const idx = if (self.count >= self.capacity)
                (self.write_pos + self.capacity - 1 - i) % self.capacity
            else if (self.count > i)
                self.count - 1 - i
            else
                break;
            for (values) |val| {
                if (std.mem.eql(u8, self.entries[idx], val)) return true;
            }
        }
        return false;
    }
};

// --- BlockStack: tracks nested open/close delimiter byte offsets ---

pub const BlockStack = struct {
    pub const Node = struct {
        offset: usize,
        parent: ?u32,
    };

    pub const Mark = struct {
        token_index: usize,
        top: ?u32,
        nodes_len: u32,
    };

    nodes: std.ArrayList(Node) = .empty,
    top_index: ?u32 = null,
    marks: std.ArrayList(Mark) = .empty,

    pub fn push(self: *BlockStack, allocator: std.mem.Allocator, offset: usize) !void {
        const idx: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(allocator, .{ .offset = offset, .parent = self.top_index });
        self.top_index = idx;
    }

    pub fn pop(self: *BlockStack) void {
        const t = self.top_index orelse return;
        self.top_index = self.nodes.items[t].parent;
    }

    pub fn top(self: BlockStack) ?usize {
        const t = self.top_index orelse return null;
        return self.nodes.items[t].offset;
    }

    pub fn markAt(self: *BlockStack, allocator: std.mem.Allocator, token_index: usize) !void {
        try self.marks.append(allocator, .{
            .token_index = token_index,
            .top = self.top_index,
            .nodes_len = @intCast(self.nodes.items.len),
        });
    }

    pub fn restoreBefore(self: *BlockStack, token_index: usize) void {
        var i: usize = self.marks.items.len;
        while (i > 0) {
            i -= 1;
            const m = self.marks.items[i];
            if (m.token_index < token_index) {
                self.top_index = m.top;
                self.nodes.shrinkRetainingCapacity(m.nodes_len);
                self.marks.shrinkRetainingCapacity(i + 1);
                return;
            }
        }
        self.top_index = null;
        self.nodes.shrinkRetainingCapacity(0);
        self.marks.clearRetainingCapacity();
    }

    /// Drops everything a rewind can no longer reach: all marks, and every
    /// node above `top_index` (popped nodes; live nodes are ancestors of the
    /// top and have smaller indexes). Called when no attempt is in flight, so
    /// memory is O(attempt length + nesting depth), not O(N).
    pub fn settle(self: *BlockStack) void {
        self.marks.clearRetainingCapacity();
        const keep: usize = if (self.top_index) |t| @as(usize, t) + 1 else 0;
        self.nodes.shrinkRetainingCapacity(keep);
    }

    pub fn deinit(self: *BlockStack, allocator: std.mem.Allocator) void {
        self.nodes.deinit(allocator);
        self.marks.deinit(allocator);
    }
};

/// Token kinds that take part in matching only when a pattern names them.
pub const Visible = struct {
    strings: bool,
    /// Bit `k` set: named comment kind id `k + 1` is referenced by a pattern
    /// (the loader allows at most 8 kinds).
    comment_kinds: u8,
};

/// Returns true for tokens the engine should skip under `visible`.
pub fn shouldSkip(token: Token, visible: Visible) bool {
    if (!tokenizer.isTrivia(token.kind)) return token.kind == .string and !visible.strings;
    if (token.kind != .comment) return true;
    return token.kind_id == 0 or token.kind_id > 8 or (visible.comment_kinds >> @intCast(token.kind_id - 1)) & 1 == 0;
}

/// The one computation of the opt-in visible kinds, made once per parse.
/// `comment_kinds` has a bit for every named comment kind a pattern
/// references. `strings` is true when any pattern sequence references the
/// string kind: a bare `string`/`STRING` matcher, or a vocabulary kind
/// reference whose Class is string. Those tokens then participate in
/// matching; otherwise they are skipped exactly as before, preserving
/// byte-identity.
fn visibleKinds(patterns: []const loader.Pattern, vocab: ?*const token_vocab.Vocabulary) Visible {
    var visible: Visible = .{ .strings = false, .comment_kinds = 0 };
    for (patterns) |p| {
        for (p.sequence) |elem| {
            switch (elem.matcher.kind) {
                .one => |k| {
                    if (k == .string) visible.strings = true;
                },
                .comment_kind => |id| {
                    if (id >= 1 and id <= 8) visible.comment_kinds |= @as(u8, 1) << @intCast(id - 1);
                },
                .id => |id| {
                    if (vocab) |v| {
                        if (v.kinds.len > id and v.kinds[id].class == .string) visible.strings = true;
                    }
                },
                else => {},
            }
        }
    }
    return visible;
}

/// Computes the max possible confidence score for a pattern's matchers.
fn patternMaxScore(sequence: []const loader.SequenceElement, weights: loader.EvidenceWeights) f32 {
    var total: f32 = 0.0;
    for (sequence) |elem| {
        total += switch (elem.matcher.kind) {
            .any => 0.0,
            .one => |k| switch (k) {
                .keyword => weights.keyword,
                .identifier => weights.identifier,
                .string => weights.symbol,
                .operator, .symbol, .delimiter, .number => weights.symbol,
                else => 0.0,
            },
            .punctuation => weights.symbol,
            .id => weights.symbol,
            .comment_kind => 0.0,
        };
    }
    return total;
}

// --- Competing Pattern Evaluation ---

/// `CandidateEvent.pattern_index` of a resemblance candidate: it comes from
/// token resemblance, not from a grammar pattern, so no index is in range.
/// Such candidates only ever appear as alternatives, never as winners.
pub const resemblance_pattern_index: usize = std.math.maxInt(usize);
pub const CandidateEvent = struct {
    event: StructuralEvent,
    match_length: usize,
    pattern_index: usize,
    /// Token index of the first token of the match that produced this
    /// candidate (`MatchOrigin.token_index`). All candidates of a region share it.
    origin_index: usize,
    /// Token index of the last token consumed by this candidate.
    end_index: usize = 0,
    source: events_mod.CandidateSource = .grammar,
    /// True when the candidate was buffered from a proper prefix of its pattern.
    partial: bool = false,
};

/// Work counter for the per-candidate and per-region token lookups (not the
/// bounded forward scans). Only incremented when `parseImpl` runs with
/// `comptime count = true`; the production `parse` compiles the increments out.
pub const ScanStats = struct {
    /// Tokens examined by `lineOfMatch`.
    line_visits: usize = 0,
    /// Tokens examined by `scanStartIndex`.
    scan_start_visits: usize = 0,
    /// Tokens examined by `regionTokenRange`.
    resemble_visits: usize = 0,
    /// Patterns examined by `bufferPartialCandidates`.
    partial_visits: usize = 0,
    /// Tokens visited while building Scan_Index entries (one pass per distinct spec).
    index_visits: usize = 0,
    /// Pushes + pops made by balanced index builds (count mode only).
    index_stack_ops: usize = 0,
    /// Scan_Index lookups made by `buildIntFields` and CommentRunIndex lookups made by `withLeadingComments`.
    lookup_count: usize = 0,
    /// Joined comment text bytes built by the CommentRunIndex (each run at most once per key).
    comment_run_bytes: usize = 0,
    /// Visible tokens that reached automaton stepping (step/stepSkipOptional), count mode only.
    step_visits: usize = 0,
    /// Rewinds that re-fed tokens before the failing token (count mode only).
    rewinds: usize = 0,
};

/// Facts about the first token of the current match, recorded once.
pub const MatchOrigin = struct {
    token_index: usize,
    start: usize,
    line: usize,
    col: usize,
};

/// The only constructor of `MatchOrigin`: reads the facts off `tokens[i]`.
pub fn originAt(tokens: []const Token, i: usize) MatchOrigin {
    const t = tokens[i];
    return .{ .token_index = i, .start = t.start, .line = t.line, .col = t.col };
}

/// The last token consumed by the match: its end offset and its index.
const MatchTail = struct {
    end: usize,
    index: usize,
};

/// The only constructor of `MatchTail`. `i` is the index of the token just
/// matched; after a span capture the tail is the span's end and the last token
/// inside the span (`span.next_index - 1`).
pub fn tailAfter(tokens: []const Token, i: usize, span: ?SpanResult) MatchTail {
    if (span) |s| return .{ .end = s.span_end, .index = s.next_index - 1 };
    return .{ .end = tokens[i].end, .index = i };
}

/// Read-only snapshot of one match, built once per terminal state.
pub const MatchView = struct {
    origin: MatchOrigin,
    tail: MatchTail,
    prev_token: ?[]const u8,
    kinds: []const TokenKind,
    texts: []const []const u8,
    qualities: []const MatchQuality,
    captures: []const CaptureEntry,
    /// Sequence indices of the matched elements, in match order.
    positions: []const usize,
};

/// Per-run, read-only context of the buffering code, built once per loop body.
pub const BufferEnv = struct {
    patterns: []const loader.Pattern,
    tokens: []const Token,
    source: []const u8,
    weights: loader.EvidenceWeights,
    lookback: LookbackBuffer,
    block_stack: BlockStack,
    allocator: std.mem.Allocator,
    stats: *ScanStats,
    scan: *scan_index.ScanCache,
};

/// Token range `[begin, end)` that may overlap a region.
pub const TokenRange = struct { begin: usize, end: usize };

/// Byte extent of a region of buffered candidates.
const Region = struct { start: usize, end: usize };

/// Test-only copy of the old line lookup in `bufferCandidate`: the line of the
/// first token whose start equals `pattern_start`, searching from index 0,
/// defaulting to 1. The fix replaces that search with the recorded
/// `MatchOrigin.line`; this copy stays as the "old versus new" reference.
pub fn referenceLine(tokens: []const Token, pattern_start: usize) usize {
    var pattern_line: usize = 1;
    for (tokens) |t| {
        if (t.start == pattern_start) {
            pattern_line = t.line;
            break;
        }
    }
    return pattern_line;
}

/// Test-only copy of the old scan-start search in `buildIntFields`: the least
/// token index whose start is at or after `last_matched_end`, searching from
/// index 0 (`tokens.len` when none). Stays as the "old versus new" reference.
pub fn referenceSearchFrom(tokens: []const Token, last_matched_end: usize) usize {
    var search_from: usize = 0;
    while (search_from < tokens.len and tokens[search_from].start < last_matched_end) : (search_from += 1) {}
    return search_from;
}

/// Test-only reference of the CommentRunIndex lookup: a backward scan from the
/// match's first token. A qualifying comment token on the match line
/// continues the run there, so the maximal run does not end above the match
/// (null). Otherwise it collects Standalone comment tokens of kind `kind_id`
/// on consecutive lines ending at `origin_line - 1`. The "old versus new"
/// reference for `withLeadingComments` under `count` and for the index
/// property test.
pub fn referenceCommentRun(tokens: []const Token, origin_index: usize, origin_line: usize, kind_id: usize) ?comment_run_index.RunRange {
    var j: usize = origin_index + 1;
    while (j > 0 and tokens[j - 1].line == origin_line) : (j -= 1) {
        if (comment_run_index.qualifies(tokens, j - 1, kind_id)) return null;
    }
    var expected: usize = origin_line -| 1;
    var out: ?comment_run_index.RunRange = null;
    while (j > 0 and expected > 0) : (j -= 1) {
        const k = j - 1;
        const t = tokens[k];
        if (t.kind == .newline or t.kind == .indent) continue;
        if (t.line != expected or !comment_run_index.qualifies(tokens, k, kind_id)) break;
        const idx: u32 = @intCast(k);
        // Read the old end first: assigning a struct literal to `out` that
        // reads `out` would alias the result location.
        const last: u32 = if (out) |o| o.last_tok else idx;
        out = .{ .first_tok = idx, .last_tok = last };
        expected -= 1;
    }
    return out;
}

/// Line of the match's first token: the tokenizer stamped it, and token starts
/// strictly increase, so the origin token is the one the old search found.
/// Under `count` the result is compared with the old search from token 0.
fn lineOfMatch(comptime count: bool, tokens: []const Token, origin: MatchOrigin, stats: *ScanStats) usize {
    if (comptime count) stats.line_visits += 1;
    const line = origin.line;
    if (comptime count) std.debug.assert(line == referenceLine(tokens, origin.start));
    return line;
}

/// Index of the first token starting at or after the match tail's end (or
/// `tokens.len`). Walks forward from the last matched token; one counted
/// visit per token examined.
pub fn scanStartIndex(comptime count: bool, tokens: []const Token, tail: MatchTail, stats: *ScanStats) usize {
    var j: usize = tail.index;
    while (j < tokens.len) : (j += 1) {
        if (comptime count) stats.scan_start_visits += 1;
        if (tokens[j].start >= tail.end) break;
    }
    if (comptime count) std.debug.assert(j == referenceSearchFrom(tokens, tail.end));
    return j;
}

/// Token range holding every token that overlaps `region`. Starts at the
/// region's origin token and stops at the first token starting at or after
/// the region's end; one counted visit per token examined. Callers still test
/// each token for overlap.
pub fn regionTokenRange(comptime count: bool, tokens: []const Token, origin_index: usize, region: Region, stats: *ScanStats) TokenRange {
    var begin: usize = tokens.len;
    var end: usize = 0;
    var j: usize = origin_index;
    while (j < tokens.len) : (j += 1) {
        const tok = tokens[j];
        if (comptime count) stats.resemble_visits += 1;
        if (tok.start >= region.end) break;
        if (tok.end <= region.start) continue;
        if (j < begin) begin = j;
        end = j + 1;
    }
    if (comptime count) {
        // Old whole-file walk: nothing before the origin overlaps.
        var ob: usize = tokens.len;
        var oe: usize = 0;
        for (tokens, 0..) |tok, k| {
            if (tok.end <= region.start or tok.start >= region.end) continue;
            if (k < ob) ob = k;
            oe = k + 1;
        }
        std.debug.assert(ob == begin and oe == end);
    }
    if (begin > end) return .{ .begin = 0, .end = 0 };
    return .{ .begin = begin, .end = end };
}

fn regionSharesOrigin(candidates: []const CandidateEvent) bool {
    if (candidates.len == 0) return true;
    for (candidates[1..]) |c| {
        if (c.origin_index != candidates[0].origin_index) return false;
    }
    return true;
}

/// True when the region holds a full (non-partial) candidate.
fn regionHasFull(candidates: []const CandidateEvent) bool {
    for (candidates) |c| {
        if (!c.partial) return true;
    }
    return false;
}

/// Tiebreak_Order: a full candidate ranks ahead of a partial one. Within a class,
/// higher confidence, then longer match_length, then lower pattern_index (grammar order).
/// Returns true when `a` ranks ahead of `b`.
pub fn candidateRanksAhead(_: void, a: CandidateEvent, b: CandidateEvent) bool {
    if (a.partial != b.partial) return !a.partial;
    if (a.event.confidence != b.event.confidence)
        return a.event.confidence > b.event.confidence;
    if (a.match_length != b.match_length)
        return a.match_length > b.match_length;
    return a.pattern_index < b.pattern_index;
}

/// Selects the best candidate from a list of competing pattern matches, by Tiebreak_Order
/// (see `candidateRanksAhead`).
pub fn selectBestCandidate(candidates: []const CandidateEvent) ?CandidateEvent {
    if (candidates.len == 0) return null;
    var best = candidates[0];
    for (candidates[1..]) |c| {
        if (candidateRanksAhead({}, c, best)) best = c;
    }
    return best;
}

/// Scans all patterns' constraints and returns the maximum depth value.
/// Used to size the LookbackBuffer dynamically based on grammar needs.
pub fn computeMaxConstraintDepth(patterns: []const loader.Pattern) usize {
    var max_depth: usize = 0;
    for (patterns) |p| {
        for (p.constraints) |c| {
            if (c.depth > max_depth) max_depth = c.depth;
        }
    }
    return max_depth;
}

// Uses buffered emission for competing pattern evaluation: when a terminal
// state is reached, the candidate is buffered and matching continues to find
// longer matches. The best candidate is emitted when the attempt ends.
// INVARIANT: buffering a terminal candidate SHALL NOT flush the region or
// reset the state while we advance a match from a fixed origin (state never
// returns to 0); the region flushes only in `endAttempt` or at a new match start.
const SpanResult = struct {
    span_end: usize,
    next_index: usize,
    value: []const u8,
};

fn firstTokenWithStartGE(tokens: []const Token, from: usize, byte: usize) ?usize {
    var j = from;
    while (j < tokens.len) : (j += 1) {
        if (tokens[j].start >= byte) return j;
    }
    return null;
}

/// The byte length of the code point at `source[at]` when it is one of the
/// code points of `set` (the suffix text), else 0. An ill-formed sequence is
/// never a member.
fn suffixMemberLen(source: []const u8, at: usize, set: []const u8) usize {
    const here = utf8.decode(source, at) orelse return 0;
    var i: usize = 0;
    while (i < set.len) {
        const member = utf8.decode(set, i) orelse return 0;
        if (member.cp == here.cp) return here.len;
        i += member.len;
    }
    return 0;
}

// Greedy span scan for a parameterized capture ($name:IDENTIFIER(sep="...", suffix="...")).
// Separator continuation uses source-byte adjacency; the captured value is the exact source
// span. Forward-only: next_index is always >= first_token_index + 1.
pub fn spanScan(
    env: BufferEnv,
    first_token_index: usize,
    separator: ?[]const u8,
    suffix_set: ?[]const u8,
) SpanResult {
    const tokens = env.tokens;
    const source = env.source;
    const first = tokens[first_token_index];
    var last_end = first.end;
    var cursor = first_token_index;

    if (separator) |sep| {
        while (true) {
            const sep_start = last_end;
            const sep_end = sep_start + sep.len;
            if (sep_end > source.len) break;
            if (!std.mem.eql(u8, source[sep_start..sep_end], sep)) break;
            const next_tok_index = firstTokenWithStartGE(tokens, cursor + 1, sep_end) orelse break;
            const nt = tokens[next_tok_index];
            if (nt.start != sep_end) break;
            if (nt.kind != .identifier) break;
            cursor = next_tok_index;
            last_end = nt.end;
        }
    }

    if (suffix_set) |set| {
        if (last_end < source.len) last_end += suffixMemberLen(source, last_end, set);
    }

    var next_index = cursor + 1;
    while (next_index < tokens.len and tokens[next_index].end <= last_end) : (next_index += 1) {}

    return .{
        .span_end = last_end,
        .next_index = next_index,
        .value = source[first.start..last_end],
    };
}

/// Appends advisory resemblance candidates for the tokens overlapping a region
/// whose grammar candidates are in `candidates`. Each token with a
/// Resembled_Kind above the floor yields one candidate tagged `.resemblance`
/// with confidence equal to its membership score. Pure post-match
/// augmentation: nothing is emitted here (candidates still flow through the
/// normal selection path), and only char-class kinds can be resembled.
fn appendResemblanceCandidates(
    comptime count: bool,
    env: BufferEnv,
    vocab: *const token_vocab.Vocabulary,
    candidates: *std.ArrayList(CandidateEvent),
) !void {
    const tokens = env.tokens;
    const source = env.source;
    var region_start: usize = std.math.maxInt(usize);
    var region_end: usize = 0;
    for (candidates.items) |cand| {
        if (cand.event.start < region_start) region_start = cand.event.start;
        if (cand.event.end > region_end) region_end = cand.event.end;
    }
    if (region_end <= region_start) return;

    const origin_index = candidates.items[0].origin_index;
    const range = regionTokenRange(count, tokens, origin_index, .{ .start = region_start, .end = region_end }, env.stats);
    for (tokens[range.begin..range.end]) |tok| {
        if (tok.end <= region_start or tok.start >= region_end) continue;
        const hit = resemblance.resembledKind(source[tok.start..tok.end], vocab) orelse continue;
        try candidates.append(env.allocator, .{
            .event = .{
                .type_name = vocab.kinds[hit.kind_index].name,
                .captures = &.{},
                .start = tok.start,
                .end = tok.end,
                .line = tok.line,
                .col = tok.col,
                .confidence = hit.score,
            },
            .match_length = tok.end - tok.start,
            .pattern_index = resemblance_pattern_index,
            .origin_index = origin_index,
            .end_index = origin_index,
            .source = .resemblance,
        });
    }
}

pub fn parse(cfg: ParseConfig, allocator: std.mem.Allocator) ![]StructuralEvent {
    var throwaway: ScanStats = .{};
    return parseImpl(false, cfg, allocator, &throwaway);
}

/// Read-only inputs of one parse run.
pub const ParseConfig = struct {
    automaton: Automaton,
    tokens: []const Token,
    source: []const u8,
    patterns: []const loader.Pattern,
    vocab: ?*const token_vocab.Vocabulary,
    blocks: loader.BlockConfig,
    weights: loader.EvidenceWeights,
    resemble: bool,
    collect_alternatives: bool,
};

/// The parallel per-element facts of the match in progress.
pub const MatchState = struct {
    kinds: std.ArrayList(TokenKind) = .empty,
    texts: std.ArrayList([]const u8) = .empty,
    qualities: std.ArrayList(MatchQuality) = .empty,
    positions: std.ArrayList(usize) = .empty,
};

/// The side state one iterated visible token changed: what its lookback push
/// overwrote and the `prev_token_text` before it.
const PushRecord = struct {
    token_index: usize,
    undo: LookbackBuffer.Undo,
    saved_prev: ?[]const u8,
};

/// All mutable state of one parse run. The token loop advances `state`, `origin`,
/// `tail` and the matched-element lists; a region ends when its attempt ends
/// (`endAttempt`) or at a new match start.
pub const ParseState = struct {
    allocator: std.mem.Allocator,
    automaton: Automaton,
    tokens: []const Token,
    source: []const u8,
    patterns: []const loader.Pattern,
    vocab: ?*const token_vocab.Vocabulary,
    blocks: loader.BlockConfig,
    weights: loader.EvidenceWeights,
    resemble: bool,
    collect_alternatives: bool,
    stats: *ScanStats,
    scan: scan_index.ScanCache = .{},
    visible: Visible = .{ .strings = false, .comment_kinds = 0 },

    result: std.ArrayList(StructuralEvent) = .empty,
    pending_captures: std.ArrayList(CaptureEntry) = .empty,
    matched: MatchState = .{},
    candidates: std.ArrayList(CandidateEvent) = .empty,

    lookback: LookbackBuffer,
    block_stack: BlockStack = .{},
    prev_token_text: ?[]const u8 = null,
    match_start_prev_token: ?[]const u8 = null,

    state: usize = 0,
    origin: MatchOrigin = .{ .token_index = 0, .start = 0, .line = 1, .col = 0 },
    // End offset (exclusive) and index of the most recently matched sequence token.
    // A region spans the matched tokens only: a candidate buffered at a terminal
    // reached by skipping optionals ends here, not at the non-matching token
    // that triggered the skip (keeps optional-tail and union forms equivalent).
    tail: MatchTail = .{ .end = 0, .index = 0 },
    /// Token index of the last token the current attempt's first element
    /// consumed (the span's last token after a span capture).
    first_end_index: usize = 0,
    /// Last token index of the previous failed attempt that emitted a partial.
    last_partial_end: ?usize = null,
    /// One record per lookback push of the current attempt, so a rewind can undo them.
    pushes: std.ArrayList(PushRecord) = .empty,

    fn makeEnv(self: *ParseState) BufferEnv {
        return .{
            .patterns = self.patterns,
            .tokens = self.tokens,
            .source = self.source,
            .weights = self.weights,
            .lookback = self.lookback,
            .block_stack = self.block_stack,
            .allocator = self.allocator,
            .stats = self.stats,
            .scan = &self.scan,
        };
    }

    /// Ends the current region: back to the root with no matched elements.
    fn clearRegion(self: *ParseState) void {
        self.state = 0;
        self.pending_captures.clearRetainingCapacity();
        self.matched.kinds.clearRetainingCapacity();
        self.matched.texts.clearRetainingCapacity();
        self.matched.qualities.clearRetainingCapacity();
        self.matched.positions.clearRetainingCapacity();
    }

    /// Drops the rewind bookkeeping of finished attempts. Called at the top of
    /// the loop while no attempt is in flight: a rewind never goes back before
    /// the next attempt's origin, so older marks and push records are dead.
    fn settleTrail(self: *ParseState) void {
        self.block_stack.settle();
        self.pushes.clearRetainingCapacity();
    }

    /// Puts the block stack, the lookback window and `prev_token_text` back to
    /// what the forward loop had before it reached token `resume_index`. Tokens
    /// a span capture consumed were never iterated, so they were never pushed
    /// and are not restored either.
    fn restoreSideState(self: *ParseState, resume_index: usize) void {
        self.block_stack.restoreBefore(resume_index);
        var n = self.pushes.items.len;
        while (n > 0 and self.pushes.items[n - 1].token_index >= resume_index) {
            n -= 1;
            const rec = self.pushes.items[n];
            self.lookback.unpush(rec.undo);
            self.prev_token_text = rec.saved_prev;
        }
        self.pushes.shrinkRetainingCapacity(n);
    }

    /// Single exit of an attempt, and the only place the resume index is
    /// computed. Buffers the attempt's partial candidates (only when its origin
    /// lies after the last token of the previous partial), flushes, rewinds
    /// the per-attempt state and returns the token index to continue at:
    /// `max(first_end_index, winner_end) + 1`. A partial winner counts as none.
    /// `failing_index` is the first token the attempt did not consume.
    fn endAttempt(self: *ParseState, comptime count: bool, env: BufferEnv, failing_index: usize) !usize {
        if (self.state > 0 and !regionHasFull(self.candidates.items)) {
            try bufferPartialCandidates(count, env, &self.candidates, self.automaton, self.state, self.view());
            const after_last_partial = if (self.last_partial_end) |e| self.origin.token_index > e else true;
            var kept: usize = 0;
            for (self.candidates.items) |c| {
                // A proper-prefix partial inside the previous reported partial is dropped.
                if (c.partial and !after_last_partial) continue;
                if (c.partial) self.last_partial_end = self.tail.index;
                self.candidates.items[kept] = c;
                kept += 1;
            }
            self.candidates.shrinkRetainingCapacity(kept);
        }
        const winner_end = try self.flushCandidates(count);
        const resume_at = @max(self.first_end_index, winner_end orelse self.first_end_index) + 1;
        std.debug.assert(resume_at > self.origin.token_index and resume_at <= failing_index);
        if (count and resume_at < failing_index) self.stats.rewinds += 1;
        self.clearRegion();
        self.tail = .{ .end = 0, .index = 0 };
        self.restoreSideState(resume_at);
        return resume_at;
    }

    /// Flushes buffered candidates into `result`. Selects the winner by
    /// Tiebreak_Order; with `collect_alternatives` attaches the other
    /// candidates to the winner as alternatives. Clears the candidate list.
    /// Returns the end index of the emitted full winner, or null when there is
    /// no winner or the winner is partial.
    pub fn flushCandidates(self: *ParseState, comptime count: bool) !?usize {
        if (self.candidates.items.len == 0) return null;
        if (comptime count) std.debug.assert(regionSharesOrigin(self.candidates.items));

        // Resemblance augments only a region holding a full candidate: an
        // advisory candidate must never become the primary of a partial-only region.
        if (self.resemble and regionHasFull(self.candidates.items)) {
            if (self.vocab) |v| {
                try appendResemblanceCandidates(count, self.makeEnv(), v, &self.candidates);
            }
        }

        if (!self.collect_alternatives) {
            // Exact current behavior: argmax winner, no allocation.
            if (selectBestCandidate(self.candidates.items)) |winner| {
                try self.result.append(self.allocator, winner.event);
                const winner_end: ?usize = if (!winner.partial) winner.end_index else null;
                self.candidates.clearRetainingCapacity();
                return winner_end;
            }
            self.candidates.clearRetainingCapacity();
            return null;
        }

        // Collecting: sort a copy by Tiebreak_Order so [0] is the winner and
        // [1..] are the alternatives in ranked order.
        const ordered = try self.allocator.alloc(CandidateEvent, self.candidates.items.len);
        @memcpy(ordered, self.candidates.items);
        std.mem.sort(CandidateEvent, ordered, {}, candidateRanksAhead);

        // Grammar candidates are authoritative: a resemblance candidate can
        // only be a non-winning alternative (Requirement 4.4). The first
        // grammar-source entry in the sorted order is the best licensed candidate.
        var winner_idx: usize = 0;
        for (ordered, 0..) |cand, ix| {
            if (cand.source == .grammar) {
                winner_idx = ix;
                break;
            }
        }

        var winner = ordered[winner_idx].event;
        const winner_partial = ordered[winner_idx].partial;
        const winner_end_index = ordered[winner_idx].end_index;
        const alts = try self.allocator.alloc(events_mod.Alternative, ordered.len - 1);
        var alt_idx: usize = 0;
        for (ordered, 0..) |cand, ix| {
            if (ix == winner_idx) continue;
            alts[alt_idx] = .{
                .type_name = cand.event.type_name,
                .confidence = cand.event.confidence,
                .captures = cand.event.captures,
                .source = cand.source,
                .partial = cand.partial,
                .pattern_index = if (cand.pattern_index == resemblance_pattern_index) null else @intCast(cand.pattern_index),
            };
            alt_idx += 1;
        }
        winner.alternatives = alts;

        try self.result.append(self.allocator, winner);
        self.candidates.clearRetainingCapacity();
        return if (!winner_partial) winner_end_index else null;
    }

    fn view(self: *ParseState) MatchView {
        return .{
            .origin = self.origin,
            .tail = self.tail,
            .prev_token = self.match_start_prev_token,
            .kinds = self.matched.kinds.items,
            .texts = self.matched.texts.items,
            .qualities = self.matched.qualities.items,
            .captures = self.pending_captures.items,
            .positions = self.matched.positions.items,
        };
    }

    /// Buffers every event of the current terminal state. With `min_evidence`
    /// the Minimum-Evidence rule applies (the optional-skip path).
    fn bufferTerminal(self: *ParseState, comptime count: bool, env: BufferEnv, min_evidence: bool) !bool {
        var any_buffered = false;
        const v = self.view();
        for (self.automaton.terminalsAt(self.state)) |pattern_index| {
            const event_info = EventInfo{
                .type_name = env.patterns[pattern_index].type_name,
                .pattern_index = pattern_index,
            };
            const buffered = if (min_evidence)
                try bufferCandidateWithMinEvidence(count, env, &self.candidates, event_info, v)
            else
                try bufferCandidate(count, env, &self.candidates, event_info, v);
            if (buffered) any_buffered = true;
        }
        return any_buffered;
    }

    /// Records one matched token (normal step, optional-skip match, or root retry).
    fn recordMatchedToken(self: *ParseState, env: BufferEnv, hit: anytype, token: Token, text: []const u8, i: usize) !usize {
        self.state = hit.next_state;
        try self.matched.kinds.append(self.allocator, token.kind);
        try self.matched.texts.append(self.allocator, text);
        try self.matched.qualities.append(self.allocator, hit.quality);
        try self.matched.positions.append(self.allocator, hit.seq_index);
        self.tail = tailAfter(self.tokens, i, null);

        var next_i = i;
        if (self.automaton.captureAt(hit.next_state)) |cap| {
            try self.pending_captures.append(self.allocator, .{
                .field_name = cap.field_name,
                .value = text,
            });
            if (cap.separator != null or cap.suffix_set != null) {
                const span = spanScan(env, i, cap.separator, cap.suffix_set);
                self.matched.texts.items[self.matched.texts.items.len - 1] = span.value;
                self.tail = tailAfter(self.tokens, i, span);
                next_i = span.next_index - 1;
            }
        }
        return next_i;
    }
};

/// Where the loop continues after one token. `restepped` is true when an
/// attempt ended on a mismatch at this token and the resume index is this
/// token again (it is stepped a second time from the root; the work counter
/// does not count that visit).
const Advance = struct { cursor: usize, restepped: bool = false };
const StepInput = struct {
    token: Token,
    text: []const u8,
    i: usize,
    saved_prev: ?[]const u8,
    env: BufferEnv,
};
const SkipInput = struct {
    token: Token,
    text: []const u8,
    i: usize,
    env: BufferEnv,
};

/// What a terminal that buffered nothing does: an attempt whose terminal state
/// still has outgoing transitions goes on (a longer pattern shares the prefix);
/// at a dead end the attempt ends. Returns the cursor to continue at.
fn afterRejectedTerminal(comptime count: bool, st: *ParseState, env: BufferEnv, next_i: usize) !Advance {
    if (st.automaton.hasTransitions(st.state)) return .{ .cursor = next_i + 1 };
    return .{ .cursor = try st.endAttempt(count, env, next_i + 1) };
}

/// One successful automaton step: record the matched element and buffer a
/// terminal candidate.
fn applyStep(comptime count: bool, st: *ParseState, input: StepInput, step_result: anytype) !Advance {
    const token = input.token;
    const text = input.text;
    const i = input.i;
    const saved_prev = input.saved_prev;
    const env = input.env;
    if (st.state == 0) {
        // Starting a new match — flush any buffered candidates from previous region
        _ = try st.flushCandidates(count);
        st.origin = originAt(st.tokens, i);
        st.match_start_prev_token = saved_prev;
    }
    const was_root = st.state == 0;
    const next_i = try st.recordMatchedToken(env, step_result, token, text, i);
    if (was_root) st.first_end_index = st.tail.index;

    if (st.automaton.isTerminal(st.state)) {
        const any_buffered = try st.bufferTerminal(count, env, false);
        if (!any_buffered) return afterRejectedTerminal(count, st, env, next_i);
        // INVARIANT (same-type-pattern-union): a buffered terminal SHALL NOT
        // flush the region or reset the state; keep advancing so a longer
        // same-start alternative can buffer too.
    }
    return .{ .cursor = next_i + 1 };
}

/// One failed automaton step: skip optionals, then either end the region
/// (partial candidate) or retry the triggering token from the root.
fn applySkip(comptime count: bool, st: *ParseState, input: SkipInput) !Advance {
    const token = input.token;
    const text = input.text;
    const i = input.i;
    const env = input.env;
    const token_view = compiler.tokenView(token, text);
    const skip_result = st.automaton.stepSkipOptional(st.state, token_view);
    switch (skip_result) {
        .matched => |hit| {
            const next_i = try st.recordMatchedToken(env, hit, token, text, i);
            if (st.automaton.isTerminal(st.state)) {
                const any_buffered = try st.bufferTerminal(count, env, true);
                if (!any_buffered) return afterRejectedTerminal(count, st, env, next_i);
            }
            return .{ .cursor = next_i + 1 };
        },
        .terminal_unconsumed => |t| {
            st.state = t.state;
            // The skip stopped at a terminal without consuming the token: buffer its
            // events (the result does not matter), then end the attempt.
            _ = try st.bufferTerminal(count, env, true);
            return failedAt(count, st, env, i);
        },
        .no_match => {
            if (st.state == 0) {
                // Token does not start any match from root; nothing to rewind.
                _ = try st.flushCandidates(count);
                return .{ .cursor = i + 1 };
            }
            return failedAt(count, st, env, i);
        },
    }
}

/// Ends the attempt at a token it did not consume. When the resume index is
/// that token, it is stepped again from the root and reported as `restepped`.
fn failedAt(comptime count: bool, st: *ParseState, env: BufferEnv, failing_index: usize) !Advance {
    const resume_at = try st.endAttempt(count, env, failing_index);
    return .{ .cursor = resume_at, .restepped = resume_at == failing_index };
}
/// Runs the automaton against the token stream, emitting structural events in
/// order of start. Skip-kind tokens (newline, indent, unreferenced comments and
/// strings) take no part in matching. A failed attempt rewinds to the index
/// `endAttempt` computes, so a token is stepped at most `L + 2` times.
/// `parse` with an optional work counter: with `count == true` the per-candidate
/// and per-region lookups add to `stats`; with `false` the increments are
/// compiled out.
pub fn parseImpl(
    comptime count: bool,
    cfg: ParseConfig,
    allocator: std.mem.Allocator,
    stats: *ScanStats,
) ![]StructuralEvent {
    var st: ParseState = .{
        .allocator = allocator,
        .automaton = cfg.automaton,
        .tokens = cfg.tokens,
        .source = cfg.source,
        .patterns = cfg.patterns,
        .vocab = cfg.vocab,
        .blocks = cfg.blocks,
        .weights = cfg.weights,
        .resemble = cfg.resemble,
        .collect_alternatives = cfg.collect_alternatives,
        .stats = stats,
        .lookback = try LookbackBuffer.init(allocator, computeMaxConstraintDepth(cfg.patterns)),
        .visible = visibleKinds(cfg.patterns, cfg.vocab),
    };

    var i: usize = 0;
    var restepped: bool = false;
    outer: while (true) {
        while (i < st.tokens.len) {
            const adv = try stepToken(count, &st, i, restepped);
            i = adv.cursor;
            restepped = adv.restepped;
        }

        // End of stream ends an open attempt; a rewind resumes inside the stream.
        if (st.state > 0 or st.candidates.items.len > 0) {
            const resume_at = try st.endAttempt(count, st.makeEnv(), st.tokens.len);
            if (resume_at < st.tokens.len) {
                i = resume_at;
                restepped = false;
                continue :outer;
            }
        }
        break;
    }

    return st.result.toOwnedSlice(allocator);
}

/// One loop iteration: block tracking, the skip check, the lookback push and
/// one automaton step (or optional-skip step) of token `i`.
fn stepToken(comptime count: bool, st: *ParseState, i: usize, restepped: bool) !Advance {
    const allocator = st.allocator;
    if (st.state == 0) st.settleTrail();
    const token = st.tokens[i];
    const text = st.source[token.start..token.end];

    // Block tracking (before skip check)
    if (st.blocks.open) |open| {
        if (std.mem.eql(u8, text, open)) {
            try st.block_stack.push(allocator, token.start);
        }
    }
    if (st.blocks.close) |close| {
        if (std.mem.eql(u8, text, close)) {
            st.block_stack.pop();
        }
    }
    // One mark per iterated token, after block tracking, skip-kind tokens included.
    try st.block_stack.markAt(allocator, i);
    if (shouldSkip(token, st.visible)) return .{ .cursor = i + 1 };

    // Push to lookback before stepping; the record lets a rewind undo the push.
    // `saved_prev` is `prev_token_text` before this token, for constraint evaluation.
    const saved_prev = st.prev_token_text;
    const undo = st.lookback.pushWithUndo(text);
    try st.pushes.append(allocator, .{ .token_index = i, .undo = undo, .saved_prev = saved_prev });
    st.prev_token_text = text;

    // Read-only buffering context for this token.
    const env = st.makeEnv();
    if (count and !restepped) st.stats.step_visits += 1;
    if (st.automaton.step(st.state, compiler.tokenView(token, text))) |step_result| {
        return applyStep(count, st, .{ .token = token, .text = text, .i = i, .saved_prev = saved_prev, .env = env }, step_result);
    }
    return applySkip(count, st, .{ .token = token, .text = text, .i = i, .env = env });
}

/// Evaluates all constraints on a pattern. Returns true if all pass, false if any rejects.
pub fn evaluateConstraints(
    pattern: loader.Pattern,
    pending_captures: []const CaptureEntry,
    match_start_prev_token: ?[]const u8,
    lookback: LookbackBuffer,
) bool {
    for (pattern.constraints) |constraint| {
        switch (constraint.type) {
            .not => {
                if (constraint.depth == 0) {
                    // Depth 0: check captured field value
                    if (constraint.field) |field_name| {
                        for (pending_captures) |cap| {
                            if (std.mem.eql(u8, cap.field_name, field_name)) {
                                for (constraint.values) |val| {
                                    if (std.mem.eql(u8, cap.value, val)) return false;
                                }
                                break;
                            }
                        }
                    }
                    // Field not found in captures → skip constraint (don't reject)
                } else if (constraint.depth == 1) {
                    // Depth 1: check immediately preceding token
                    if (match_start_prev_token) |prev_text| {
                        for (constraint.values) |val| {
                            if (std.mem.eql(u8, prev_text, val)) return false;
                        }
                    }
                    // No preceding token (start of stream) → pass
                } else {
                    // Depth 2..N: check lookback window
                    if (lookback.containsAny(constraint.values, constraint.depth)) return false;
                }
            },
        }
    }
    return true;
}

/// The integer-field list for a buffered candidate's pattern plus the region
/// end the event covers. `region_end` is null unless the pattern declares an
/// extent table (a count field never sets it).
const IntFieldsResult = struct {
    fields: []const events_mod.IntegerField,
    region_end: ?usize,
    unclosed: bool,
};

/// The only place Scan_Index lookups are counted: one lookup per call, and
/// `tokens.len` index visits when the call built a new index.
fn countIndexUse(comptime count: bool, env: BufferEnv, built_before: usize, built_stack_ops: u32) void {
    if (!count) return;
    env.stats.lookup_count += 1;
    if (env.scan.builtCount() != built_before) {
        env.stats.index_visits += env.tokens.len;
        env.stats.index_stack_ops += built_stack_ops;
    }
}

/// The cached index for `key` (a `BalancedKey` or a `TerminatorKey`), counted.
fn indexFor(comptime count: bool, env: BufferEnv, key: anytype) !if (@TypeOf(key) == scan_index.BalancedKey) *const scan_index.BalancedIndex else *const scan_index.TerminatorIndex {
    const before = env.scan.builtCount();
    const idx = if (@TypeOf(key) == scan_index.BalancedKey)
        try env.scan.balanced(env.allocator, env.tokens, env.source, key)
    else
        try env.scan.terminator(env.allocator, env.tokens, env.source, key);
    const stack_ops: u32 = if (@TypeOf(key) == scan_index.BalancedKey) idx.stack_ops else 0;
    countIndexUse(count, env, before, stack_ops);
    return idx;
}

/// Builds the integer-field list for a buffered candidate's pattern: count
/// fields first, then the optional extent field (when `pattern.extent` is
/// non-null). Empty when the pattern declares neither (byte-identical path).
fn buildIntFields(
    comptime count: bool,
    env: BufferEnv,
    pattern: loader.Pattern,
    tail: MatchTail,
    captures: []const events_mod.CaptureEntry,
) !IntFieldsResult {
    if (pattern.count_specs.len == 0 and pattern.extent == null)
        return .{ .fields = &.{}, .region_end = null, .unclosed = false };
    const search_from = scanStartIndex(count, env.tokens, tail, env.stats);

    var fields: std.ArrayList(events_mod.IntegerField) = .empty;
    var unclosed = false;
    for (pattern.count_specs) |spec| {
        const idx = try indexFor(count, env, scan_index.BalancedKey{
            .open = spec.open,
            .close = spec.close,
            .separator = spec.separator,
            .nest = spec.nest,
        });
        const r = idx.region(tail.index, search_from, env.tokens);
        try fields.append(env.allocator, .{ .field_name = spec.field, .value = r.items() });
        unclosed = unclosed or !r.closed;
    }
    var region_end: ?usize = null;
    if (pattern.extent) |ext| {
        switch (ext.mode) {
            .balanced => |b| {
                const idx = try indexFor(count, env, scan_index.BalancedKey{
                    .open = b.open,
                    .close = b.close,
                    .separator = null,
                    .nest = b.nest,
                });
                const r = idx.region(tail.index, search_from, env.tokens);
                std.debug.assert(r.close_end >= tail.end); // scans start at or after the match end
                try fields.append(env.allocator, .{ .field_name = ext.field, .value = @intCast(r.close_end) });
                region_end = @max(tail.end, r.close_end);
                unclosed = unclosed or !r.closed;
            },
            .terminator => |t| {
                // An absent or empty delimiter capture makes the extent unclosed.
                const text: []const u8 = if (t.capture) |cap_name|
                    events_mod.captureValue(captures, cap_name) orelse ""
                else
                    t.terminator;
                if (text.len > 0) {
                    const idx = try indexFor(count, env, scan_index.TerminatorKey{
                        .terminator = text,
                        .at_column = t.at_column,
                    });
                    const end = idx.scan(search_from, env.tokens);
                    std.debug.assert(end >= tail.end);
                    try fields.append(env.allocator, .{ .field_name = ext.field, .value = @intCast(end) });
                    region_end = @max(tail.end, end);
                    unclosed = unclosed or !idx.found(search_from);
                } else {
                    try fields.append(env.allocator, .{ .field_name = ext.field, .value = @intCast(env.source.len) });
                    region_end = env.source.len;
                    unclosed = true;
                }
            },
        }
    }
    return .{ .fields = try fields.toOwnedSlice(env.allocator), .region_end = region_end, .unclosed = unclosed };
}
/// The pattern's captures followed by one string field per
/// `[[patterns.leading_comment]]` table whose run exists directly above the
/// match (tables with no run add nothing). One CommentRunIndex lookup per
/// table; the joined text is built once per run and shared. Under `count`
/// the lookup is compared with the backward-scan reference.
fn withLeadingComments(
    comptime count: bool,
    env: BufferEnv,
    pattern: loader.Pattern,
    origin: MatchOrigin,
    captures: []const CaptureEntry,
) ![]const CaptureEntry {
    const origin_line = origin.line;
    var out: std.ArrayList(CaptureEntry) = .empty;
    try out.appendSlice(env.allocator, captures);
    for (pattern.comment_runs) |spec| {
        const key = comment_run_index.RunKey{ .kind_id = spec.kind_id, .join = spec.join };
        const before = env.scan.builtCount();
        const idx = try env.scan.commentRun(env.allocator, env.tokens, key);
        countIndexUse(count, env, before, 0);
        const run = idx.lookupRun(origin.token_index, origin_line);
        if (comptime count) {
            const ref = referenceCommentRun(env.tokens, origin.token_index, origin_line, spec.kind_id);
            std.debug.assert((run == null) == (ref == null));
            if (run) |r| std.debug.assert(std.meta.eql(idx.range(r), ref.?));
        }
        const r = run orelse continue;
        const bytes: ?*usize = if (comptime count) &env.stats.comment_run_bytes else null;
        const value = try idx.text(env.allocator, env.tokens, env.source, key, spec.prefixes, r, bytes);
        try out.append(env.allocator, .{ .field_name = spec.field, .value = value });
    }
    return out.toOwnedSlice(env.allocator);
}

/// Checks constraints (position) and confidence,
/// then buffers a candidate event if all checks pass. Used for the normal
/// (non-optional-skip) code path.
/// Returns true if the candidate was buffered, false if rejected.
pub fn bufferCandidate(
    comptime count: bool,
    env: BufferEnv,
    candidates: *std.ArrayList(CandidateEvent),
    event_info: EventInfo,
    view: MatchView,
) !bool {
    const allocator = env.allocator;
    const pattern = candidatePattern(env, event_info);

    // Position constraint check
    if (pattern) |p| {
        if (p.position) |pos| {
            switch (pos) {
                .start => {
                    if (view.origin.col != 0) return false;
                },
            }
        }
    }

    const event_captures = try candidateCaptures(allocator, pattern, view);

    // Unified constraint evaluation (replaces exclude + not_preceded_by)
    if (pattern) |p| {
        if (!evaluateConstraints(p, event_captures, view.prev_token, env.lookback)) {
            return false;
        }
    }

    const confidence = candidateConfidence(pattern, view, env.weights);
    if (confidence < 0.3) return false;

    // Line number of the first token in the pattern
    const pattern_line = lineOfMatch(count, env.tokens, view.origin, env.stats);

    const built: IntFieldsResult = if (pattern) |p|
        try buildIntFields(count, env, p, view.tail, event_captures)
    else
        .{ .fields = &.{}, .region_end = null, .unclosed = false };

    // Attached comment fields come after every selection input is final, so
    // they never influence constraints, confidence, extents or the winner.
    const final_captures = if (pattern) |p|
        (if (p.comment_runs.len > 0) try withLeadingComments(count, env, p, view.origin, event_captures) else event_captures)
    else
        event_captures;

    std.debug.assert(event_info.pattern_index < env.patterns.len);
    const event = StructuralEvent{
        .type_name = event_info.type_name,
        .captures = final_captures,
        .int_fields = built.fields,
        .unclosed = built.unclosed,
        .region_end = built.region_end,
        .start = view.origin.start,
        .end = view.tail.end,
        .line = pattern_line,
        .col = view.origin.col,
        .confidence = confidence,
        .pattern_index = @intCast(event_info.pattern_index),
        .block_start = env.block_stack.top(),
    };

    try candidates.append(allocator, .{
        .event = event,
        .match_length = view.kinds.len,
        .pattern_index = event_info.pattern_index,
        .origin_index = view.origin.token_index,
        .end_index = view.tail.index,
    });

    return true;
}

fn candidatePattern(env: BufferEnv, event_info: EventInfo) ?loader.Pattern {
    if (event_info.pattern_index < env.patterns.len) return env.patterns[event_info.pattern_index];
    return findPattern(env.patterns, event_info.type_name);
}

/// Event captures from the pattern definition, mapped through the matched positions.
fn candidateCaptures(allocator: std.mem.Allocator, pattern: ?loader.Pattern, view: MatchView) ![]CaptureEntry {
    var out: std.ArrayList(CaptureEntry) = .empty;
    errdefer out.deinit(allocator);
    if (pattern) |p| {
        for (p.captures) |cap| {
            // Captures name sequence positions; texts are in match order, so map
            // through `positions`. A skipped optional element has no text and no capture.
            if (matchedIndexOf(view.positions, cap.position)) |k| {
                try out.append(allocator, .{
                    .field_name = cap.field_name,
                    .value = view.texts[k],
                });
            }
        }
    } else {
        for (view.captures) |cap| {
            try out.append(allocator, cap);
        }
    }
    return out.toOwnedSlice(allocator);
}

/// Evidence confidence (weights ratio) times the pattern prior, clamped to [0, 1].
fn candidateConfidence(pattern: ?loader.Pattern, view: MatchView, weights: loader.EvidenceWeights) f32 {
    const max_score = if (pattern) |p| patternMaxScore(p.sequence, weights) else 1.0;
    var matched_weights: f32 = 0.0;
    for (view.kinds, view.qualities) |kind, quality| {
        if (quality == .relaxed_match) {
            matched_weights += weights.relaxed_keyword;
        } else {
            matched_weights += switch (kind) {
                .keyword => weights.keyword,
                .identifier => weights.identifier,
                .delimiter, .symbol, .operator => weights.symbol,
                .number => weights.symbol,
                .string => weights.symbol,
                else => 0.0,
            };
        }
    }
    const evidence_confidence = events_mod.computeConfidence(matched_weights, max_score, 0, events_mod.default_noise_penalty_per_token, events_mod.default_max_noise_penalty);
    const prior: f32 = if (pattern) |p| p.prior else 1.0;
    return std.math.clamp(evidence_confidence * prior, 0.0, 1.0);
}

/// Like bufferCandidate but also checks Minimum_Evidence rule (at least one
/// required element must have matched). Used for the optional-skip code path.
pub fn bufferCandidateWithMinEvidence(
    comptime count: bool,
    env: BufferEnv,
    candidates: *std.ArrayList(CandidateEvent),
    event_info: EventInfo,
    view: MatchView,
) !bool {
    const pattern = if (event_info.pattern_index < env.patterns.len)
        env.patterns[event_info.pattern_index]
    else
        findPattern(env.patterns, event_info.type_name);

    // Minimum_Evidence: at least one matched position must refer to a required
    // (non-optional) element of the pattern. A pattern with no required element
    // never satisfies the rule.
    const has_required_match = if (pattern) |p| hasRequiredMatch(p, view.positions) else view.positions.len > 0;

    if (!has_required_match) return false;

    return bufferCandidate(count, env, candidates, event_info, view);
}

/// True when one of `positions` refers to a required (non-optional) element of `pattern`.
fn hasRequiredMatch(pattern: loader.Pattern, positions: []const usize) bool {
    return requiredMatchCount(pattern, positions) > 0;
}

/// Number of `positions` that refer to required (non-optional) elements of `pattern`.
fn requiredMatchCount(pattern: loader.Pattern, positions: []const usize) usize {
    var n: usize = 0;
    for (positions) |pos| {
        if (pos < pattern.sequence.len and !pattern.sequence[pos].is_optional) n += 1;
    }
    return n;
}

/// True when one of `positions` refers to a literal-word element: exact text over a
/// non-punctuation kind (a keyword, an exact-text identifier or custom-kind word).
/// A relaxed keyword match is the same element and counts.
fn hasLiteralWordMatch(pattern: loader.Pattern, positions: []const usize) bool {
    for (positions) |pos| {
        if (pos >= pattern.sequence.len) continue;
        if (loader.isLiteralWord(pattern.sequence[pos])) return true;
    }
    return false;
}

/// True when every required (non-optional) element of `pattern` has a matched position.
fn allRequiredMatched(pattern: loader.Pattern, positions: []const usize) bool {
    for (pattern.sequence, 0..) |el, i| {
        if (el.is_optional) continue;
        if (matchedIndexOf(positions, i) == null) return false;
    }
    return true;
}

/// Casts a count to u16, saturating at the maximum instead of trapping.
pub fn saturateU16(n: usize) u16 {
    return std.math.cast(u16, n) orelse std.math.maxInt(u16);
}

/// Index into the matched lists of the token that matched sequence element `seq_index`,
/// or null when that element was skipped as optional.
fn matchedIndexOf(positions: []const usize, seq_index: usize) ?usize {
    for (positions, 0..) |pos, k| {
        if (pos == seq_index) return k;
    }
    return null;
}

/// True when `terminals` holds pattern `pattern_index`.
fn hasEventFor(terminals: []const usize, pattern_index: usize) bool {
    for (terminals) |id| {
        if (id == pattern_index) return true;
    }
    return false;
}

/// Buffers a partial candidate for every pattern whose path passes through `state` without
/// reaching its terminal: the region ended inside that pattern's sequence. Candidates go
/// through `bufferCandidate` (constraints, confidence ratio, floor) after the Minimum_Evidence
/// check, and are stamped partial with the matched and total element counts. Must run before
/// the region's matched facts are cleared. No pattern is buffered twice: a pattern's path ends
/// at its terminal and the trie is a tree, so a region that buffered P's full candidate never
/// returns to P's path.
fn bufferPartialCandidates(
    comptime count: bool,
    env: BufferEnv,
    candidates: *std.ArrayList(CandidateEvent),
    automaton: Automaton,
    state: usize,
    view: MatchView,
) !void {
    if (state == 0 or regionHasFull(candidates.items)) return;
    const terminals = automaton.terminalsAt(state);
    for (automaton.passingPatternsAt(state)) |pattern_index| {
        if (hasEventFor(terminals, pattern_index)) continue;
        if (comptime count) env.stats.partial_visits += 1;
        const pattern = env.patterns[pattern_index];
        if (!hasRequiredMatch(pattern, view.positions)) continue;
        const event_info = EventInfo{ .type_name = pattern.type_name, .pattern_index = pattern_index };
        // Only optional elements remain: the region-end candidate is a full event.
        if (allRequiredMatched(pattern, view.positions)) {
            _ = try bufferCandidate(count, env, candidates, event_info, view);
            continue;
        }
        // Noise policy: a proper prefix needs two matched required elements and a literal word.
        if (requiredMatchCount(pattern, view.positions) < 2 or !hasLiteralWordMatch(pattern, view.positions)) continue;
        const buffered = try bufferCandidate(count, env, candidates, event_info, view);
        if (!buffered) continue;
        const cand = &candidates.items[candidates.items.len - 1];
        cand.partial = true;
        cand.event.partial = true;
        cand.event.matched = saturateU16(view.positions.len);
        cand.event.total = saturateU16(pattern.sequence.len);
    }
}

fn findPattern(patterns: []const loader.Pattern, type_name: []const u8) ?loader.Pattern {
    for (patterns) |p| {
        if (std.mem.eql(u8, p.type_name, type_name)) return p;
    }
    return null;
}
