const automaton_mod = @import("../automaton.zig");
const loader = @import("loader.zig");
const std = @import("std");
const tokenizer = @import("../parser/tokenizer.zig");

const ComposableMatcher = loader.ComposableMatcher;
const Capture = loader.Capture;
const Pattern = loader.Pattern;
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;

// --- Data Types ---

pub const MatchQuality = enum {
    no_match,
    full_match,
    relaxed_match,
};

pub const TokenView = struct {
    kind: TokenKind,
    kind_id: usize,
    text: []const u8,
};

pub fn tokenView(token: Token, text: []const u8) TokenView {
    return .{ .kind = token.kind, .kind_id = token.kind_id, .text = text };
}

pub const LaspMatcher = struct {
    kind: loader.KindRef,
    text: loader.TextConstraint,
    has_capture: bool,
};

fn matchesKindText(mkind: loader.KindRef, mtext: loader.TextConstraint, kind: TokenKind, text: []const u8, kind_id: usize) MatchQuality {
    const kind_ok = switch (mkind) {
        .any => true,
        .one => |k| kind == k,
        .punctuation => kind == .operator or kind == .symbol or kind == .delimiter,
        .id => |id| kind != .comment and kind_id == id,
        .comment_kind => |id| kind == .comment and kind_id == id,
    };
    const text_ok = switch (mtext) {
        .any => true,
        .exact => |t| std.mem.eql(u8, text, t),
    };
    if (kind_ok and text_ok) return .full_match;
    // Relaxed keyword fallback: a keyword-kind exact-text matcher also matches an
    // identifier token of equal text, at reduced confidence (preserved behavior).
    if (mkind == .one and mkind.one == .keyword and mtext == .exact and
        kind == .identifier and std.mem.eql(u8, text, mtext.exact)) return .relaxed_match;
    return .no_match;
}

pub fn matchesTransition(matcher: ComposableMatcher, kind: TokenKind, text: []const u8, kind_id: usize) MatchQuality {
    return matchesKindText(matcher.kind, matcher.text, kind, text, kind_id);
}

pub const LaspSpec = struct {
    pub const Matcher = LaspMatcher;
    pub const Token = TokenView;
    pub const Quality = MatchQuality;

    pub fn match(m: Matcher, tok: TokenView) ?Quality {
        const result = matchesKindText(m.kind, m.text, tok.kind, tok.text, tok.kind_id);
        return switch (result) {
            .full_match => .full_match,
            .relaxed_match => .relaxed_match,
            .no_match => null,
        };
    }

    pub fn matchersEqual(a: Matcher, b: Matcher) bool {
        return laspMatchersEqual(a, b);
    }
};

pub const Core = automaton_mod.Automaton(LaspSpec);

pub const StepHit = struct {
    next_state: usize,
    seq_index: usize,
    quality: MatchQuality,
};

pub const Automaton = struct {
    core: Core,
    state_captures: []const ?Capture,

    pub const State = Core.State;
    pub const Transition = Core.Transition;
    pub const SkipStepResult = Core.SkipStepResult;

    pub fn step(self: Automaton, state_idx: usize, token: TokenView) ?StepHit {
        const hit = self.core.step(state_idx, token) orelse return null;
        return .{
            .next_state = hit.next_state,
            .seq_index = hit.seq_index,
            .quality = hit.quality,
        };
    }

    pub fn stepSkipOptional(self: Automaton, state_idx: usize, token: TokenView) Core.SkipStepResult {
        return self.core.stepSkipOptional(state_idx, token);
    }

    pub fn isTerminal(self: Automaton, state_idx: usize) bool {
        return self.core.isTerminal(state_idx);
    }

    /// True when `state_idx` has at least one outgoing transition, optional edges included.
    pub fn hasTransitions(self: Automaton, state_idx: usize) bool {
        return self.core.hasTransitions(state_idx);
    }

    pub fn terminalsAt(self: Automaton, state_idx: usize) []const usize {
        return self.core.terminalsAt(state_idx);
    }

    pub fn passingPatternsAt(self: Automaton, state_idx: usize) []const usize {
        return self.core.passingPatternsAt(state_idx);
    }

    pub fn captureAt(self: Automaton, state_idx: usize) ?Capture {
        return self.state_captures[state_idx];
    }
};

/// Compiles a list of patterns into a deterministic prefix trie automaton.
pub fn compile(patterns: []const Pattern, allocator: std.mem.Allocator) !Automaton {
    const inputs = try allocator.alloc(Core.PatternInput, patterns.len);
    for (patterns, inputs) |pattern, *out| {
        const elems = try allocator.alloc(Core.Element, pattern.sequence.len);
        for (pattern.sequence, elems) |seq_elem, *e| {
            e.* = .{
                .matcher = .{
                    .kind = seq_elem.matcher.kind,
                    .text = seq_elem.matcher.text,
                    .has_capture = seq_elem.matcher.capture != null,
                },
                .is_optional = seq_elem.is_optional,
            };
        }
        out.* = .{ .elements = elems };
    }

    const core = try Core.compile(inputs, allocator);

    const state_captures = try allocator.alloc(?Capture, core.states.len);
    @memset(state_captures, null);
    for (core.states) |st| {
        for (st.transitions) |tr| {
            const owner = core.passingPatternsAt(tr.next_state)[0];
            state_captures[tr.next_state] = findCaptureAtPosition(patterns[owner].captures, tr.seq_index);
        }
    }

    return .{ .core = core, .state_captures = state_captures };
}

pub fn laspMatchersEqual(a: LaspMatcher, b: LaspMatcher) bool {
    if (std.meta.activeTag(a.kind) != std.meta.activeTag(b.kind)) return false;
    return switch (a.kind) {
        .any => true,
        .one => |ka| ka == b.kind.one,
        .punctuation => true,
        .id => |id| id == b.kind.id,
        .comment_kind => |id| id == b.kind.comment_kind,
    } and switch (a.text) {
        .any => b.text == .any,
        .exact => |ta| b.text == .exact and std.mem.eql(u8, ta, b.text.exact),
    } and a.has_capture == b.has_capture;
}

fn findCaptureAtPosition(captures: []const Capture, position: usize) ?Capture {
    for (captures) |c| {
        if (c.position == position) return c;
    }
    return null;
}
