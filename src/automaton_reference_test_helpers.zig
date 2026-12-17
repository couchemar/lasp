//! Frozen test-only reference model of the pre-refactor `compiler.Automaton`
//! and `engine.skipOptionals` semantics. Never imported by a production module.

const loader = @import("grammar/loader.zig");
const std = @import("std");
const tokenizer = @import("parser/tokenizer.zig");

const ComposableMatcher = loader.ComposableMatcher;
const Capture = loader.Capture;
const Pattern = loader.Pattern;
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;

pub const Transition = struct {
    matcher: ComposableMatcher,
    next_state: usize,
    seq_index: usize,
    capture: ?Capture = null,
    is_optional: bool = false,
};

pub const EventInfo = struct {
    type_name: []const u8,
    pattern_index: usize,
};

pub const State = struct {
    transitions: []const Transition,
    events: []const EventInfo = &.{},
    patterns: []const usize = &.{},
};

pub const CaptureValue = struct {
    field_name: []const u8,
    value: []const u8,
    separator: ?[]const u8 = null,
    suffix_set: ?[]const u8 = null,
};

pub const MatchResult = enum {
    no_match,
    full_match,
    relaxed_match,
};

pub const StepHit = struct {
    next: usize,
    capture: ?CaptureValue,
    match_quality: MatchResult,
    seq_index: usize,
};

pub const SkipResult = struct {
    skipped: bool,
    terminal_unconsumed: bool,
    state: usize,
    hit: ?StepHit,
};

pub const Automaton = struct {
    states: []const State,

    pub fn step(self: Automaton, state_idx: usize, token: Token, source: []const u8) ?StepHit {
        const state = self.states[state_idx];
        const text = source[token.start..token.end];

        for (state.transitions) |tr| {
            const quality = matchesTransition(tr.matcher, token.kind, text, token.kind_id);
            if (quality != .no_match) {
                const cap: ?CaptureValue = if (tr.capture) |c|
                    .{
                        .field_name = c.field_name,
                        .value = text,
                        .separator = c.separator,
                        .suffix_set = c.suffix_set,
                    }
                else
                    null;
                return .{ .next = tr.next_state, .capture = cap, .match_quality = quality, .seq_index = tr.seq_index };
            }
        }
        return null;
    }

    pub fn skipOptionals(self: Automaton, state_idx: usize, token: Token, source: []const u8) SkipResult {
        if (state_idx == 0) {
            return .{ .skipped = false, .terminal_unconsumed = false, .state = state_idx, .hit = null };
        }
        var skip_state = state_idx;
        while (true) {
            const current_transitions = self.states[skip_state].transitions;
            var found_optional = false;
            for (current_transitions) |tr| {
                if (tr.is_optional) {
                    skip_state = tr.next_state;
                    found_optional = true;
                    break;
                }
            }
            if (!found_optional) {
                return .{ .skipped = false, .terminal_unconsumed = false, .state = state_idx, .hit = null };
            }
            if (self.states[skip_state].events.len > 0) {
                return .{ .skipped = true, .terminal_unconsumed = true, .state = skip_state, .hit = null };
            }
            if (self.step(skip_state, token, source)) |hit| {
                return .{ .skipped = true, .terminal_unconsumed = false, .state = hit.next, .hit = hit };
            }
        }
    }
};

pub fn matchesTransition(matcher: ComposableMatcher, kind: TokenKind, text: []const u8, kind_id: usize) MatchResult {
    const kind_ok = switch (matcher.kind) {
        .any => true,
        .one => |k| kind == k,
        .punctuation => kind == .operator or kind == .symbol or kind == .delimiter,
        .id => |id| kind != .comment and kind_id == id,
        .comment_kind => |id| kind == .comment and kind_id == id,
    };
    const text_ok = switch (matcher.text) {
        .any => true,
        .exact => |t| std.mem.eql(u8, text, t),
    };
    if (kind_ok and text_ok) return .full_match;
    if (matcher.kind == .one and matcher.kind.one == .keyword and matcher.text == .exact and
        kind == .identifier and std.mem.eql(u8, text, matcher.text.exact)) return .relaxed_match;
    return .no_match;
}

const MutableState = struct {
    transitions: std.ArrayList(Transition),
    events: std.ArrayList(EventInfo),
    patterns: std.ArrayList(usize) = .empty,

    fn init() MutableState {
        return .{ .transitions = .empty, .events = .empty };
    }
};

pub fn compile(patterns: []const Pattern, allocator: std.mem.Allocator) !Automaton {
    var builder: std.ArrayList(MutableState) = .empty;
    try builder.append(allocator, MutableState.init());

    for (patterns, 0..) |pattern, pattern_index| {
        var current: usize = 0;
        for (pattern.sequence, 0..) |elem, seq_idx| {
            const matcher = elem.matcher;
            const existing = findTransition(builder.items[current].transitions.items, matcher, elem.is_optional);
            if (existing) |next_state| {
                current = next_state;
            } else {
                const new_state = builder.items.len;
                try builder.append(allocator, MutableState.init());
                const cap = findCaptureAtPosition(pattern.captures, seq_idx);
                try builder.items[current].transitions.append(allocator, .{
                    .matcher = matcher,
                    .next_state = new_state,
                    .capture = cap,
                    .is_optional = elem.is_optional,
                    .seq_index = seq_idx,
                });
                current = new_state;
            }
            try builder.items[current].patterns.append(allocator, pattern_index);
        }
        try builder.items[current].events.append(allocator, .{
            .type_name = pattern.type_name,
            .pattern_index = pattern_index,
        });
    }

    var states: std.ArrayList(State) = .empty;
    for (builder.items) |*ms| {
        try states.append(allocator, .{
            .transitions = try ms.transitions.toOwnedSlice(allocator),
            .events = try ms.events.toOwnedSlice(allocator),
            .patterns = try ms.patterns.toOwnedSlice(allocator),
        });
    }

    return .{ .states = try states.toOwnedSlice(allocator) };
}

fn findTransition(transitions: []const Transition, matcher: ComposableMatcher, is_optional: bool) ?usize {
    for (transitions) |tr| {
        if (matchersEqual(tr.matcher, matcher) and tr.is_optional == is_optional) return tr.next_state;
    }
    return null;
}

pub fn matchersEqual(a: ComposableMatcher, b: ComposableMatcher) bool {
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
    } and (a.capture != null) == (b.capture != null);
}

fn findCaptureAtPosition(captures: []const Capture, position: usize) ?Capture {
    for (captures) |c| {
        if (c.position == position) return c;
    }
    return null;
}
