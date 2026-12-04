const compiler = @import("../grammar/compiler.zig");
const events_mod = @import("events.zig");
const loader = @import("../grammar/loader.zig");
const resemblance = @import("resemblance.zig");
const std = @import("std");
const tokenizer = @import("tokenizer.zig");

const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;
const Automaton = compiler.Automaton;
const CaptureValue = compiler.CaptureValue;
const MatchResult = compiler.MatchResult;
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const TokenMatcher = loader.TokenMatcher;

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

    pub fn push(self: *LookbackBuffer, text: []const u8) void {
        self.entries[self.write_pos] = text;
        self.write_pos = (self.write_pos + 1) % self.capacity;
        if (self.count < self.capacity) self.count += 1;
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
    offsets: std.ArrayList(usize) = .empty,

    pub fn push(self: *BlockStack, allocator: std.mem.Allocator, offset: usize) !void {
        try self.offsets.append(allocator, offset);
    }

    pub fn pop(self: *BlockStack) void {
        if (self.offsets.items.len > 0) {
            _ = self.offsets.pop();
        }
    }

    pub fn top(self: BlockStack) ?usize {
        if (self.offsets.items.len == 0) return null;
        return self.offsets.items[self.offsets.items.len - 1];
    }
};

/// Returns true for token kinds the engine should skip.
fn shouldSkip(kind: TokenKind) bool {
    return switch (kind) {
        .newline, .indent, .comment, .string => true,
        else => false,
    };
}

/// True when any pattern sequence references the string kind. In that case string
/// tokens participate in matching (so `$field:STRING` / `string` can match);
/// otherwise they are skipped exactly as before, preserving byte-identity.
fn grammarUsesString(patterns: []const loader.Pattern) bool {
    for (patterns) |p| {
        for (p.sequence) |elem| {
            if (elem.matcher.kind == .one and elem.matcher.kind.one == .string) return true;
        }
    }
    return false;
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
        };
    }
    return total;
}

// --- Competing Pattern Evaluation ---

pub const CandidateEvent = struct {
    event: StructuralEvent,
    match_length: usize,
    pattern_index: usize,
    /// Token index of the first token of the match that produced this
    /// candidate (`MatchOrigin.token_index`). All candidates of a region share it.
    origin_index: usize,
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
    qualities: []const MatchResult,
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

/// Runs the automaton against the token stream, emitting structural events.
/// Skips tokens with kind: newline, indent, comment, string.
/// Processes each non-skipped token exactly once (O(N), no backtracking).
// Uses buffered emission for competing pattern evaluation: when a terminal
// state is reached, the candidate is buffered and matching continues to find
// longer matches. The best candidate is emitted when the automaton resets.
// INVARIANT: buffering a terminal candidate SHALL NOT flush the region or
// reset the state while we advance a match from a fixed pattern_start (state
// never returns to 0); the region flushes only at a true reset, a new match
// start, a post-buffer constraint rejection, or end-of-stream.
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

fn memberOf(c: u8, set: []const u8) bool {
    for (set) |s| if (c == s) return true;
    return false;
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
        if (last_end < source.len and memberOf(source[last_end], set)) {
            last_end += 1;
        }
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
    vocab: tokenizer.KindVocabulary,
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
            .pattern_index = std.math.maxInt(usize),
            .origin_index = origin_index,
            .source = .resemblance,
        });
    }
}

pub fn parse(cfg: ParseConfig, allocator: std.mem.Allocator) ![]StructuralEvent {
    var throwaway: ScanStats = .{};
    return parseImpl(false, cfg, allocator, &throwaway);
}

/// The outcome of trying to advance past optional transitions.
const SkipOutcome = struct {
    skipped: bool,
    /// A terminal was reached by skipping optionals without consuming the token.
    terminal_unconsumed: bool,
    next_i: usize,
};

/// Read-only inputs of one parse run.
pub const ParseConfig = struct {
    automaton: Automaton,
    tokens: []const Token,
    source: []const u8,
    patterns: []const loader.Pattern,
    vocab: ?tokenizer.KindVocabulary,
    blocks: loader.BlockConfig,
    weights: loader.EvidenceWeights,
    resemble: bool,
    collect_alternatives: bool,
};

/// The parallel per-element facts of the match in progress.
pub const MatchState = struct {
    kinds: std.ArrayList(TokenKind) = .empty,
    texts: std.ArrayList([]const u8) = .empty,
    qualities: std.ArrayList(MatchResult) = .empty,
    positions: std.ArrayList(usize) = .empty,
};

/// All mutable state of one parse run. The token loop advances `state`, `origin`,
/// `tail` and the matched-element lists; a region ends at a reset, a new match
/// start, a post-buffer rejection, or end of stream.
pub const ParseState = struct {
    allocator: std.mem.Allocator,
    automaton: Automaton,
    tokens: []const Token,
    source: []const u8,
    patterns: []const loader.Pattern,
    vocab: ?tokenizer.KindVocabulary,
    blocks: loader.BlockConfig,
    weights: loader.EvidenceWeights,
    resemble: bool,
    collect_alternatives: bool,
    stats: *ScanStats,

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

    /// Flushes buffered candidates into `result`. Selects the winner by
    /// Tiebreak_Order; with `collect_alternatives` attaches the other
    /// candidates to the winner as alternatives. Clears the candidate list.
    /// No-op when the list is empty.
    pub fn flushCandidates(self: *ParseState, comptime count: bool) !void {
        if (self.candidates.items.len == 0) return;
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
            }
            self.candidates.clearRetainingCapacity();
            return;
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
            };
            alt_idx += 1;
        }
        winner.alternatives = alts;

        try self.result.append(self.allocator, winner);
        self.candidates.clearRetainingCapacity();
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
        for (self.automaton.states[self.state].events) |event_info| {
            const buffered = if (min_evidence)
                try bufferCandidateWithMinEvidence(count, env, &self.candidates, event_info, v)
            else
                try bufferCandidate(count, env, &self.candidates, event_info, v);
            if (buffered) any_buffered = true;
        }
        return any_buffered;
    }

    /// Advances past optional transitions. On success the token was matched, or a
    /// terminal was reached by skipping optionals without consuming the token.
    fn skipOptionals(self: *ParseState, env: BufferEnv, token: Token, text: []const u8, i: usize) !SkipOutcome {
        var skipped = false;
        var terminal_unconsumed = false;
        var next_i = i;
        if (self.state > 0) {
            var skip_state = self.state;
            while (true) {
                const current_transitions = self.automaton.states[skip_state].transitions;
                var found_optional = false;
                for (current_transitions) |tr| {
                    if (tr.is_optional) {
                        // Skip this optional element (record nothing for it)
                        skip_state = tr.next_state;
                        found_optional = true;
                        break;
                    }
                }
                if (!found_optional) break;

                // Check if the new state is a terminal state
                if (self.automaton.states[skip_state].events.len > 0) {
                    self.state = skip_state;
                    skipped = true;
                    terminal_unconsumed = true;
                    break;
                }

                // Try matching the current token from the new state
                if (self.automaton.step(skip_state, token, self.source)) |skip_step_result| {
                    self.state = skip_step_result.next;
                    try self.matched.kinds.append(self.allocator, token.kind);
                    try self.matched.texts.append(self.allocator, text);
                    try self.matched.qualities.append(self.allocator, skip_step_result.match_quality);
                    try self.matched.positions.append(self.allocator, skip_step_result.seq_index);
                    self.tail = tailAfter(self.tokens, i, null);

                    if (skip_step_result.capture) |cap| {
                        try self.pending_captures.append(self.allocator, .{
                            .field_name = cap.field_name,
                            .value = cap.value,
                        });
                        if (cap.separator != null or cap.suffix_set != null) {
                            const span = spanScan(env, i, cap.separator, cap.suffix_set);
                            self.matched.texts.items[self.matched.texts.items.len - 1] = span.value;
                            self.tail = tailAfter(self.tokens, i, span);
                            next_i = span.next_index - 1;
                        }
                    }
                    skipped = true;
                    break;
                }
                // Token still doesn't match — continue skipping if more optionals
            }
        }
        return .{ .skipped = skipped, .terminal_unconsumed = terminal_unconsumed, .next_i = next_i };
    }

    /// Ends the region and retries the current token from the root. Returns the
    /// next token index (a span capture can advance it).
    fn retryFromRoot(
        self: *ParseState,
        comptime count: bool,
        env: BufferEnv,
        input: RetryInput,
    ) !usize {
        const token = input.token;
        const text = input.text;
        const i = input.i;
        const saved_prev = input.saved_prev;
        try self.flushCandidates(count);
        self.clearRegion();
        var next_i = i;

        // Re-try the current token from state 0 — it might start a new match
        if (self.automaton.step(0, token, self.source)) |retry_result| {
            self.origin = originAt(self.tokens, i);
            self.match_start_prev_token = saved_prev;
            self.state = retry_result.next;
            try self.matched.kinds.append(self.allocator, token.kind);
            try self.matched.texts.append(self.allocator, text);
            try self.matched.qualities.append(self.allocator, retry_result.match_quality);
            try self.matched.positions.append(self.allocator, retry_result.seq_index);
            self.tail = tailAfter(self.tokens, i, null);

            if (retry_result.capture) |cap| {
                try self.pending_captures.append(self.allocator, .{
                    .field_name = cap.field_name,
                    .value = cap.value,
                });
                if (cap.separator != null or cap.suffix_set != null) {
                    const span = spanScan(env, i, cap.separator, cap.suffix_set);
                    self.matched.texts.items[self.matched.texts.items.len - 1] = span.value;
                    self.tail = tailAfter(self.tokens, i, span);
                    next_i = span.next_index - 1;
                }
            }

            // Check if this immediately reaches a terminal state
            if (self.automaton.states[self.state].events.len > 0) {
                if (!try self.bufferTerminal(count, env, false)) self.clearRegion();
            }
        }
        return next_i;
    }
};

const StepOutcome = struct { next_i: usize, reset: bool };
const SkipStepOutcome = struct { next_i: usize, restart: bool };
const StepInput = struct {
    token: Token,
    text: []const u8,
    i: usize,
    saved_prev: ?[]const u8,
    env: BufferEnv,
    allocator: std.mem.Allocator,
};
const SkipInput = struct {
    token: Token,
    text: []const u8,
    i: usize,
    saved_prev: ?[]const u8,
    env: BufferEnv,
};
const RetryInput = struct {
    token: Token,
    text: []const u8,
    i: usize,
    saved_prev: ?[]const u8,
};

/// One successful automaton step: record the matched element, buffer a terminal
/// candidate, and report whether the region reset (caller `continue`s).
fn applyStep(comptime count: bool, st: *ParseState, input: StepInput, step_result: anytype) !StepOutcome {
    const token = input.token;
    const text = input.text;
    const i = input.i;
    const saved_prev = input.saved_prev;
    const env = input.env;
    const allocator = input.allocator;
    if (st.state == 0) {
        // Starting a new match — flush any buffered candidates from previous region
        try st.flushCandidates(count);
        st.origin = originAt(st.tokens, i);
        st.match_start_prev_token = saved_prev;
    }
    st.state = step_result.next;
    try st.matched.kinds.append(allocator, token.kind);
    try st.matched.texts.append(allocator, text);
    try st.matched.qualities.append(allocator, step_result.match_quality);
    try st.matched.positions.append(allocator, step_result.seq_index);
    st.tail = tailAfter(st.tokens, i, null);

    var next_i = i;
    if (step_result.capture) |cap| {
        try st.pending_captures.append(allocator, .{
            .field_name = cap.field_name,
            .value = cap.value,
        });
        if (cap.separator != null or cap.suffix_set != null) {
            const span = spanScan(env, i, cap.separator, cap.suffix_set);
            st.matched.texts.items[st.matched.texts.items.len - 1] = span.value;
            st.tail = tailAfter(st.tokens, i, span);
            next_i = span.next_index - 1;
        }
    }

    if (st.automaton.states[st.state].events.len > 0) {
        const any_buffered = try st.bufferTerminal(count, env, false);
        if (!any_buffered) {
            // Constraint check failed — flush any existing candidates and reset
            try st.flushCandidates(count);
            st.clearRegion();
            return .{ .next_i = next_i, .reset = true };
        }
        // INVARIANT (same-type-pattern-union): a buffered terminal SHALL NOT
        // flush the region or reset the state; keep advancing so a longer
        // same-start alternative can buffer too.
    }
    return .{ .next_i = next_i, .reset = false };
}

/// One failed automaton step: skip optionals, then either end the region
/// (partial candidate) or retry the triggering token from the root.
fn applySkip(comptime count: bool, st: *ParseState, input: SkipInput) !SkipStepOutcome {
    const token = input.token;
    const text = input.text;
    const i = input.i;
    const saved_prev = input.saved_prev;
    const env = input.env;
    const outcome = try st.skipOptionals(env, token, text, i);
    var next_i = outcome.next_i;
    var retry_from_root = !outcome.skipped;
    if (outcome.skipped) {
        if (st.automaton.states[st.state].events.len > 0) {
            const any_buffered = try st.bufferTerminal(count, env, true);
            if (!any_buffered and !outcome.terminal_unconsumed) {
                // The region ends without a full candidate: a proper prefix becomes partial.
                try bufferPartialCandidates(count, env, &st.candidates, st.automaton, st.state, st.view());
                try st.flushCandidates(count);
                st.clearRegion();
                return .{ .next_i = next_i, .restart = true };
            }
            // Skipping did not consume the triggering token; retry it from the root.
            if (outcome.terminal_unconsumed) retry_from_root = true;
        }
    }
    if (retry_from_root) {
        if (st.state > 0 and !regionHasFull(st.candidates.items)) {
            try bufferPartialCandidates(count, env, &st.candidates, st.automaton, st.state, st.view());
        }
        next_i = try st.retryFromRoot(count, env, .{ .token = token, .text = text, .i = next_i, .saved_prev = saved_prev });
    }
    return .{ .next_i = next_i, .restart = false };
}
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
    };

    var i: usize = 0;
    const include_strings = grammarUsesString(st.patterns);
    while (i < st.tokens.len) : (i += 1) {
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

        if (shouldSkip(token.kind) and !(include_strings and token.kind == .string)) continue;

        // Push to lookback before st.automaton stepping
        st.lookback.push(text);

        // Snapshot prev_token_text before updating for constraint evaluation
        const saved_prev = st.prev_token_text;
        st.prev_token_text = text;

        // Read-only buffering context for this token.
        const env = st.makeEnv();

        if (st.automaton.step(st.state, token, st.source)) |step_result| {
            const outcome = try applyStep(count, &st, .{ .token = token, .text = text, .i = i, .saved_prev = saved_prev, .env = env, .allocator = allocator }, step_result);
            i = outcome.next_i;
            if (outcome.reset) continue;
        } else {
            const outcome = try applySkip(count, &st, .{ .token = token, .text = text, .i = i, .saved_prev = saved_prev, .env = env });
            i = outcome.next_i;
            if (outcome.restart) continue;
        }
    }

    // End of stream ends an open region: a proper prefix becomes a partial candidate.
    if (st.state > 0 and !regionHasFull(st.candidates.items)) {
        const eof_env = st.makeEnv();
        try bufferPartialCandidates(count, eof_env, &st.candidates, st.automaton, st.state, st.view());
    }

    // Flush any remaining candidates at end of token stream
    try st.flushCandidates(count);

    return st.result.toOwnedSlice(allocator);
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

const CountResult = struct { count: u32 };

/// Result of a shared forward-only depth-balanced scan.
const BalancedScan = struct {
    found_open: bool,
    closed: bool,
    close_end: usize,
    separators: u32,
    saw_content: bool,
    /// Tokens examined by this scan (linearity instrumentation).
    visits: usize,
};

/// One forward-only, non-rewinding, depth-balanced loop shared by count and
/// extent scans. Finds the first token whose text == `open` at/after
/// `search_from`, sets depth := 1, then walks forward: depth += 1 on another
/// `open`, depth -= 1 on `close` (first in-region match closes when open ==
/// close — no nesting); when `separator` is non-null, tokens whose text equals
/// it count at depth 1, and any other depth-1 token marks content. Ends at the
/// `close` that returns depth to 0, or at EOF. Does NOT touch the main index.
pub fn balancedScan(
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
    open: []const u8,
    close: []const u8,
    separator: ?[]const u8,
) BalancedScan {
    var idx = search_from;
    while (idx < tokens.len) : (idx += 1) {
        if (std.mem.eql(u8, source[tokens[idx].start..tokens[idx].end], open)) break;
    }
    if (idx >= tokens.len) return .{
        .found_open = false,
        .closed = false,
        .close_end = source.len,
        .separators = 0,
        .saw_content = false,
        .visits = idx - search_from,
    };

    var depth: u32 = 1;
    var separators: u32 = 0;
    var saw_content = false;
    idx += 1;
    while (idx < tokens.len) : (idx += 1) {
        const text = source[tokens[idx].start..tokens[idx].end];
        // Check close first: when open == close, the first in-region match must
        // close (R2.6 — no nesting); for distinct delimiters the two branches are
        // mutually exclusive regardless of order.
        if (std.mem.eql(u8, text, close)) {
            depth -= 1;
            if (depth == 0) {
                return .{
                    .found_open = true,
                    .closed = true,
                    .close_end = tokens[idx].end,
                    .separators = separators,
                    .saw_content = saw_content,
                    .visits = idx - search_from + 1,
                };
            }
            continue;
        }
        if (std.mem.eql(u8, text, open)) {
            depth += 1;
            continue;
        }
        if (depth == 1) {
            if (separator) |sep| {
                if (std.mem.eql(u8, text, sep)) {
                    separators += 1;
                    continue;
                }
            }
            saw_content = true;
        }
    }

    return .{
        .found_open = true,
        .closed = false,
        .close_end = source.len,
        .separators = separators,
        .saw_content = saw_content,
        .visits = idx - search_from,
    };
}

/// Thin wrapper over `balancedScan` deriving the Count_Value exactly as the
/// pre-refactor scan did: 0 when no open was found or the region is empty of
/// non-delimiter/non-separator content, else separators + 1.
pub fn countRegionScan(
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
    spec: loader.CountSpec,
) CountResult {
    const s = balancedScan(tokens, source, search_from, spec.open, spec.close, spec.separator);
    if (!s.saw_content) return .{ .count = 0 };
    const total = s.separators + 1;
    return .{ .count = @min(total, std.math.maxInt(u32)) };
}

/// Plain forward scan for the first token byte-equal to `terminator` (and,
/// when `at_column` present, whose `Token.col` equals it). Returns that token's
/// .end, or source.len (EOF) when none found.
pub fn terminatorScan(
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
    terminator: []const u8,
    at_column: ?u16,
) usize {
    var idx = search_from;
    while (idx < tokens.len) : (idx += 1) {
        const tok = tokens[idx];
        if (std.mem.eql(u8, source[tok.start..tok.end], terminator)) {
            if (at_column) |col| {
                if (tok.col != @as(usize, col)) continue;
            }
            return tok.end;
        }
    }
    return source.len;
}

/// Computes a pattern's Region_Extent byte offset per its ExtentSpec.
pub fn computeExtent(
    spec: loader.ExtentSpec,
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
) usize {
    return switch (spec.mode) {
        .balanced => |b| blk: {
            const s = balancedScan(tokens, source, search_from, b.open, b.close, null);
            break :blk if (s.closed) s.close_end else source.len;
        },
        .terminator => |t| terminatorScan(tokens, source, search_from, t.terminator, t.at_column),
    };
}

/// The integer-field list for a buffered candidate's pattern plus the region
/// end the event covers. `region_end` is null unless the pattern declares an
/// extent table (a count field never sets it).
const IntFieldsResult = struct {
    fields: []const events_mod.IntegerField,
    region_end: ?usize,
};

/// Builds the integer-field list for a buffered candidate's pattern: count
/// fields first, then the optional extent field (when `pattern.extent` is
/// non-null). Empty when the pattern declares neither (byte-identical path).
fn buildIntFields(
    comptime count: bool,
    env: BufferEnv,
    pattern: loader.Pattern,
    tail: MatchTail,
) !IntFieldsResult {
    if (pattern.count_specs.len == 0 and pattern.extent == null)
        return .{ .fields = &.{}, .region_end = null };
    const search_from = scanStartIndex(count, env.tokens, tail, env.stats);

    var fields: std.ArrayList(events_mod.IntegerField) = .empty;
    for (pattern.count_specs) |spec| {
        const cr = countRegionScan(env.tokens, env.source, search_from, spec);
        try fields.append(env.allocator, .{ .field_name = spec.field, .value = cr.count });
    }
    var region_end: ?usize = null;
    if (pattern.extent) |ext| {
        const extent = computeExtent(ext, env.tokens, env.source, search_from);
        std.debug.assert(extent >= tail.end); // scans start at or after the match end
        try fields.append(env.allocator, .{ .field_name = ext.field, .value = @intCast(extent) });
        region_end = @max(tail.end, extent);
    }
    return .{ .fields = try fields.toOwnedSlice(env.allocator), .region_end = region_end };
}
/// Checks constraints (position) and confidence,
/// then buffers a candidate event if all checks pass. Used for the normal
/// (non-optional-skip) code path.
/// Returns true if the candidate was buffered, false if rejected.
pub fn bufferCandidate(
    comptime count: bool,
    env: BufferEnv,
    candidates: *std.ArrayList(CandidateEvent),
    event_info: compiler.EventInfo,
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
        try buildIntFields(count, env, p, view.tail)
    else
        .{ .fields = &.{}, .region_end = null };

    const event = StructuralEvent{
        .type_name = event_info.type_name,
        .captures = event_captures,
        .int_fields = built.fields,
        .region_end = built.region_end,
        .start = view.origin.start,
        .end = view.tail.end,
        .line = pattern_line,
        .col = view.origin.col,
        .confidence = confidence,
        .block_start = env.block_stack.top(),
    };

    try candidates.append(allocator, .{
        .event = event,
        .match_length = view.kinds.len,
        .pattern_index = event_info.pattern_index,
        .origin_index = view.origin.token_index,
    });

    return true;
}

fn candidatePattern(env: BufferEnv, event_info: compiler.EventInfo) ?loader.Pattern {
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
    event_info: compiler.EventInfo,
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
    for (positions) |pos| {
        if (pos < pattern.sequence.len and !pattern.sequence[pos].is_optional) return true;
    }
    return false;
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
        const m = pattern.sequence[pos].matcher;
        const exact = switch (m.text) {
            .exact => true,
            .any => false,
        };
        const punct = switch (m.kind) {
            .punctuation => true,
            else => false,
        };
        if (exact and !punct) return true;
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

/// True when `events` holds a terminal for pattern `pattern_index`.
fn hasEventFor(events: []const compiler.EventInfo, pattern_index: usize) bool {
    for (events) |ev| {
        if (ev.pattern_index == pattern_index) return true;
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
    const node = automaton.states[state];
    for (node.patterns) |pattern_index| {
        if (hasEventFor(node.events, pattern_index)) continue;
        if (comptime count) env.stats.partial_visits += 1;
        const pattern = env.patterns[pattern_index];
        if (!hasRequiredMatch(pattern, view.positions)) continue;
        const event_info = compiler.EventInfo{ .type_name = pattern.type_name, .pattern_index = pattern_index };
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
