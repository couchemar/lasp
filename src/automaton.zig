//! @alloy_model("tests/alloy/automaton.als")
const std = @import("std");

/// Compile-time specification of a token-predicate trie alphabet:
/// - `Matcher`: transition predicate type
/// - `Token`: input element type passed to `step`
/// - `Quality`: match-quality enum (e.g. `enum { full_match, relaxed_match }`)
/// - `match(matcher: Matcher, token: Token) ?Quality`: returns null on mismatch
/// - `matchersEqual(a: Matcher, b: Matcher) bool`: prefix-sharing equivalence
pub fn Automaton(comptime Spec: type) type {
    return struct {
        const Self = @This();

        pub const Element = struct {
            matcher: Spec.Matcher,
            is_optional: bool = false,
        };

        pub const PatternInput = struct {
            elements: []const Element,
        };

        pub const Transition = struct {
            matcher: Spec.Matcher,
            next_state: usize,
            seq_index: usize,
            is_optional: bool = false,
        };

        pub const State = struct {
            transitions: []const Transition,
            /// Pattern indices terminating at this state, in compile order.
            terminals: []const usize = &.{},
            /// Pattern indices whose path passes through this state.
            patterns: []const usize = &.{},
        };

        pub const StepHit = struct {
            next_state: usize,
            seq_index: usize,
            quality: Spec.Quality,
        };

        pub const SkipStepResult = union(enum) {
            /// Skipped one or more optional edges and matched `token` at `next_state`.
            matched: StepHit,
            /// Skipped optional edges reached a terminal `state` without consuming `token`.
            terminal_unconsumed: struct { state: usize },
            no_match,
        };

        states: []const State,

        const MutableState = struct {
            transitions: std.ArrayList(Transition),
            terminals: std.ArrayList(usize),
            patterns: std.ArrayList(usize),

            fn init() MutableState {
                return .{
                    .transitions = .empty,
                    .terminals = .empty,
                    .patterns = .empty,
                };
            }
        };

        pub fn compile(patterns: []const PatternInput, allocator: std.mem.Allocator) !Self {
            var builder: std.ArrayList(MutableState) = .empty;

            // State 0 = root.
            try builder.append(allocator, MutableState.init());

            for (patterns, 0..) |pattern, pattern_index| {
                var current: usize = 0;

                for (pattern.elements, 0..) |elem, seq_idx| {
                    const existing = findTransition(
                        builder.items[current].transitions.items,
                        elem.matcher,
                        elem.is_optional,
                    );
                    if (existing) |next_state| {
                        current = next_state;
                    } else {
                        const new_state = builder.items.len;
                        try builder.append(allocator, MutableState.init());

                        try builder.items[current].transitions.append(allocator, .{
                            .matcher = elem.matcher,
                            .next_state = new_state,
                            .seq_index = seq_idx,
                            .is_optional = elem.is_optional,
                        });
                        current = new_state;
                    }
                    try builder.items[current].patterns.append(allocator, pattern_index);
                }

                try builder.items[current].terminals.append(allocator, pattern_index);
            }

            var states: std.ArrayList(State) = .empty;
            for (builder.items) |*ms| {
                try states.append(allocator, .{
                    .transitions = try ms.transitions.toOwnedSlice(allocator),
                    .terminals = try ms.terminals.toOwnedSlice(allocator),
                    .patterns = try ms.patterns.toOwnedSlice(allocator),
                });
            }

            return .{ .states = try states.toOwnedSlice(allocator) };
        }

        pub fn step(self: Self, state_idx: usize, token: Spec.Token) ?StepHit {
            const state = self.states[state_idx];
            for (state.transitions) |tr| {
                if (Spec.match(tr.matcher, token)) |quality| {
                    return .{
                        .next_state = tr.next_state,
                        .seq_index = tr.seq_index,
                        .quality = quality,
                    };
                }
            }
            return null;
        }

        pub fn stepSkipOptional(self: Self, state_idx: usize, token: Spec.Token) SkipStepResult {
            if (state_idx == 0) return .no_match;
            var skip_state = state_idx;
            while (true) {
                var next_opt: ?usize = null;
                for (self.states[skip_state].transitions) |tr| {
                    if (tr.is_optional) {
                        next_opt = tr.next_state;
                        break;
                    }
                }
                skip_state = next_opt orelse return .no_match;
                if (self.isTerminal(skip_state)) {
                    return .{ .terminal_unconsumed = .{ .state = skip_state } };
                }
                if (self.step(skip_state, token)) |hit| {
                    return .{ .matched = hit };
                }
            }
        }

        pub fn isTerminal(self: Self, state_idx: usize) bool {
            return self.states[state_idx].terminals.len > 0;
        }

        /// True when `state_idx` has at least one outgoing transition, optional edges included.
        pub fn hasTransitions(self: Self, state_idx: usize) bool {
            return self.states[state_idx].transitions.len > 0;
        }

        pub fn terminalsAt(self: Self, state_idx: usize) []const usize {
            return self.states[state_idx].terminals;
        }

        pub fn passingPatternsAt(self: Self, state_idx: usize) []const usize {
            return self.states[state_idx].patterns;
        }

        fn findTransition(transitions: []const Transition, matcher: Spec.Matcher, is_optional: bool) ?usize {
            for (transitions) |tr| {
                if (Spec.matchersEqual(tr.matcher, matcher) and tr.is_optional == is_optional) return tr.next_state;
            }
            return null;
        }
    };
}
