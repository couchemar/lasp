//! @alloy_model tests/alloy/engine_cursor.als
const compiler = @import("../grammar/compiler.zig");
const engine_candidates = @import("engine_candidates.zig");
const engine_containers = @import("engine_containers.zig");
const events_mod = @import("events.zig");
const grammar_model = @import("../grammar/grammar_model.zig");
const scan_index = @import("scan_index.zig");
const std = @import("std");
const token_vocab = @import("../grammar/token_vocab.zig");
const tokenizer = @import("tokenizer.zig");

const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;
const Automaton = compiler.Automaton;
const MatchQuality = compiler.MatchQuality;
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const BufferEnv = engine_candidates.BufferEnv;
const CandidateEvent = engine_candidates.CandidateEvent;
const EventInfo = engine_candidates.EventInfo;
const MatchOrigin = engine_candidates.MatchOrigin;
const MatchTail = engine_candidates.MatchTail;
const MatchView = engine_candidates.MatchView;
const ScanStats = engine_candidates.ScanStats;
const appendResemblanceCandidates = engine_candidates.appendResemblanceCandidates;
const bufferCandidate = engine_candidates.bufferCandidate;
const bufferCandidateWithMinEvidence = engine_candidates.bufferCandidateWithMinEvidence;
const bufferPartialCandidates = engine_candidates.bufferPartialCandidates;
const candidateRanksAhead = engine_candidates.candidateRanksAhead;
const computeMaxConstraintDepth = engine_candidates.computeMaxConstraintDepth;
const originAt = engine_candidates.originAt;
const regionHasFull = engine_candidates.regionHasFull;
const regionSharesOrigin = engine_candidates.regionSharesOrigin;
const resemblance_pattern_index = engine_candidates.resemblance_pattern_index;
const selectBestCandidate = engine_candidates.selectBestCandidate;
const spanScan = engine_candidates.spanScan;
const tailAfter = engine_candidates.tailAfter;
const BlockStack = engine_containers.BlockStack;
const LookbackBuffer = engine_containers.LookbackBuffer;
const Visible = engine_containers.Visible;
const shouldSkip = engine_containers.shouldSkip;
const visibleKinds = engine_containers.visibleKinds;
pub fn parse(cfg: ParseConfig, allocator: std.mem.Allocator) ![]StructuralEvent {
    var throwaway: ScanStats = .{};
    return parseImpl(false, cfg, allocator, &throwaway);
}

/// Read-only inputs of one parse run.
pub const ParseConfig = struct {
    automaton: Automaton,
    tokens: []const Token,
    source: []const u8,
    patterns: []const grammar_model.Pattern,
    vocab: ?*const token_vocab.Vocabulary,
    blocks: grammar_model.BlockConfig,
    weights: grammar_model.EvidenceWeights,
    /// Explicit confidence floor from [weights] min_confidence; null means derived.
    min_confidence: ?f32 = null,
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
    patterns: []const grammar_model.Pattern,
    vocab: ?*const token_vocab.Vocabulary,
    blocks: grammar_model.BlockConfig,
    weights: grammar_model.EvidenceWeights,
    min_confidence: ?f32 = null,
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
            .min_confidence = self.min_confidence,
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
        .min_confidence = cfg.min_confidence,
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
