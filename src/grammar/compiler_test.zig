const std = @import("std");
const testing = std.testing;
const compiler = @import("compiler.zig");
const grammar_model = @import("grammar_model.zig");
const minish = @import("minish");
const tokenizer = @import("../parser/tokenizer.zig");

const Automaton = compiler.Automaton;
const ComposableMatcher = grammar_model.ComposableMatcher;
const MatchQuality = compiler.MatchQuality;
const Pattern = grammar_model.Pattern;
const State = compiler.State;
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;
const compile = compiler.compile;
const gen = minish.gen;
const tokenView = compiler.tokenView;
fn matchQuality(m: ComposableMatcher, kind: TokenKind, text: []const u8, kind_id: usize) MatchQuality {
    return compiler.LaspSpec.match(
        .{ .kind = m.kind, .text = m.text, .has_capture = m.capture != null },
        .{ .kind = kind, .kind_id = kind_id, .text = text },
    ) orelse .no_match;
}
fn stepSrc(automaton: Automaton, state: usize, token: Token, source: []const u8) ?compiler.StepHit {
    return automaton.step(state, tokenView(token, source[token.start..token.end]));
}
fn matchersEqual(a: ComposableMatcher, b: ComposableMatcher) bool {
    return compiler.LaspSpec.matchersEqual(
        .{ .kind = a.kind, .text = a.text, .has_capture = a.capture != null },
        .{ .kind = b.kind, .text = b.text, .has_capture = b.capture != null },
    );
}

test "compile: single pattern produces correct state count" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern: "fn" identifier "(" → 4 states (root + 3)
    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compile(patterns, alloc);
    try testing.expectEqual(@as(usize, 4), automaton.core.states.len);
    // Root has no event
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);
    // Terminal state has event
    try testing.expectEqual(@as(usize, 1), automaton.core.states[3].terminals.len);
    try testing.expectEqualStrings("function", patterns[automaton.terminalsAt(3)[0]].type_name);
}

test "compile: shared prefix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Pattern 1: "fn" identifier "("
    // Pattern 2: "fn" identifier "{"
    // Should share "fn" → identifier states, diverge at "(" vs "{"
    const patterns = &[_]Pattern{
        .{
            .type_name = "function",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "fn_block",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } } },
            },
            .captures = &.{},
        },
    };

    const automaton = try compile(patterns, alloc);
    // root → (fn) → state1 → (id) → state2 → (( or {) → state3 or state4
    // 5 states total: root, after-fn, after-id, after-(, after-{
    try testing.expectEqual(@as(usize, 5), automaton.core.states.len);
    // Root has 1 transition (fn)
    try testing.expectEqual(@as(usize, 1), automaton.core.states[0].transitions.len);
    // State after identifier has 2 transitions (divergence)
    try testing.expectEqual(@as(usize, 2), automaton.core.states[2].transitions.len);
}

test "compile: empty patterns produces root-only automaton" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const automaton = try compile(&.{}, arena.allocator());
    try testing.expectEqual(@as(usize, 1), automaton.core.states.len);
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].transitions.len);
}

test "step: matching token returns next state" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
        .captures = &.{},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "fn";
    const token = Token{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 };

    const result = stepSrc(automaton, 0, token, source);
    try testing.expect(result != null);
    try testing.expectEqual(@as(usize, 1), result.?.next_state);
}

test "step: matching identifier_literal returns next state" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "test",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } } }},
        .captures = &.{},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "Config";
    const token = Token{ .kind = .identifier, .start = 0, .end = 6, .line = 1, .col = 0 };

    const result = stepSrc(automaton, 0, token, source);
    try testing.expect(result != null);
    try testing.expectEqual(@as(usize, 1), result.?.next_state);

    const fail_source = "Other";
    const fail_token = Token{ .kind = .identifier, .start = 0, .end = 5, .line = 1, .col = 0 };
    const fail_result = stepSrc(automaton, 0, fail_token, fail_source);
    try testing.expect(fail_result == null);
}

test "step: non-matching token returns null" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
        .captures = &.{},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "let";
    const token = Token{ .kind = .keyword, .start = 0, .end = 3, .line = 1, .col = 0 };

    const result = stepSrc(automaton, 0, token, source);
    try testing.expect(result == null);
}

test "step: capture returns value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 1 }},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "fn add";

    // Step 1: match "fn"
    const r1 = stepSrc(automaton, 0, .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 }, source);
    try testing.expect(r1 != null);
    try testing.expect(automaton.captureAt(r1.?.next_state) == null);

    // Step 2: match identifier "add" with capture
    const r2 = stepSrc(automaton, r1.?.next_state, .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 }, source);
    try testing.expect(r2 != null);
    const cap = automaton.captureAt(r2.?.next_state).?;
    try testing.expectEqualStrings("name", cap.field_name);
    try testing.expectEqualStrings("add", source[3..6]);
}

// --- Property Tests ---

// Feature: phase2-grammar-automaton, Property 4: Automaton structural invariants
test "property: automaton structural invariants" {
    // Generate random pattern length (1-4)
    const len_gen = gen.intRange(u8, 1, 4);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(pattern_len: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build a pattern of the given length with alternating keyword/identifier
            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..pattern_len) |i| {
                if (i % 2 == 0) {
                    try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
                } else {
                    try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .identifier } } });
                }
            }

            const patterns = &[_]Pattern{.{
                .type_name = "test",
                .sequence = seq.items,
                .captures = &.{},
            }};

            const automaton = try compile(patterns, alloc);

            // (a) Root has no event
            try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);

            // (b) No state has duplicate matchers
            for (automaton.core.states) |state| {
                for (state.transitions, 0..) |tr_a, i| {
                    for (state.transitions[i + 1 ..]) |tr_b| {
                        try testing.expect(!compiler.LaspSpec.matchersEqual(tr_a.matcher, tr_b.matcher));
                    }
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 5: Pattern path correctness
test "property: pattern path correctness" {
    const len_gen = gen.intRange(u8, 1, 4);

    try minish.check(testing.allocator, len_gen, struct {
        fn prop(pattern_len: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..pattern_len) |_| {
                try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "x" } } });
            }

            const patterns = &[_]Pattern{.{
                .type_name = "test_type",
                .sequence = seq.items,
                .captures = &.{},
            }};

            const automaton = try compile(patterns, alloc);

            // Walk the path: should be exactly pattern_len transitions to terminal
            var state: usize = 0;
            for (0..pattern_len) |_| {
                try testing.expectEqual(@as(usize, 1), automaton.core.states[state].transitions.len);
                state = automaton.core.states[state].transitions[0].next_state;
            }
            // Terminal state
            try testing.expectEqual(@as(usize, 1), automaton.core.states[state].terminals.len);
            try testing.expectEqualStrings("test_type", patterns[automaton.terminalsAt(state)[0]].type_name);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 6: Prefix sharing
test "property: prefix sharing" {
    const prefix_gen = gen.intRange(u8, 1, 3);

    try minish.check(testing.allocator, prefix_gen, struct {
        fn prop(prefix_len: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Two patterns sharing a prefix of prefix_len keywords, then diverging
            var seq1: std.ArrayList(grammar_model.SequenceElement) = .empty;
            var seq2: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..prefix_len) |_| {
                try seq1.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "shared" } } });
                try seq2.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "shared" } } });
            }
            try seq1.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } });
            try seq2.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } } });

            const patterns = &[_]Pattern{
                .{ .type_name = "a", .sequence = seq1.items, .captures = &.{} },
                .{ .type_name = "b", .sequence = seq2.items, .captures = &.{} },
            };

            const automaton = try compile(patterns, alloc);

            // Walk shared prefix: each state should have exactly 1 transition
            var state: usize = 0;
            for (0..prefix_len) |_| {
                try testing.expectEqual(@as(usize, 1), automaton.core.states[state].transitions.len);
                state = automaton.core.states[state].transitions[0].next_state;
            }
            // Divergence point: should have 2 transitions
            try testing.expectEqual(@as(usize, 2), automaton.core.states[state].transitions.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: identical-sequence-pattern-shadowing, Property 2: Preservation - Non-colliding grammars have one event per terminal
// **Validates: Requirements 3.1, 3.5**
test "preservation: non-colliding grammars terminal state carries one event and root zero" {
    const prefix_gen = gen.intRange(u8, 1, 3);

    try minish.check(testing.allocator, prefix_gen, struct {
        fn prop(prefix_len: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Two patterns sharing a prefix of prefix_len keywords, then diverging to distinct terminals
            var seq1: std.ArrayList(grammar_model.SequenceElement) = .empty;
            var seq2: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..prefix_len) |_| {
                try seq1.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "shared" } } });
                try seq2.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "shared" } } });
            }
            try seq1.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } });
            try seq2.append(alloc, .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } } });

            const patterns = &[_]Pattern{
                .{ .type_name = "pattern_a", .sequence = seq1.items, .captures = &.{} },
                .{ .type_name = "pattern_b", .sequence = seq2.items, .captures = &.{} },
            };

            const automaton = try compile(patterns, alloc);

            // Root has no event
            try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);

            // Walk to terminal a
            var state_a: usize = 0;
            for (seq1.items) |elem| {
                const step_res = stepSrc(automaton, state_a, .{ .kind = if (elem.matcher.kind == .punctuation) .delimiter else .keyword, .start = 0, .end = if (elem.matcher.kind == .punctuation) 1 else 6, .line = 1, .col = 0 }, if (elem.matcher.kind == .punctuation) "(" else "shared");
                try testing.expect(step_res != null);
                state_a = step_res.?.next_state;
            }
            try testing.expectEqual(@as(usize, 1), automaton.core.states[state_a].terminals.len);
            try testing.expectEqualStrings("pattern_a", patterns[automaton.terminalsAt(state_a)[0]].type_name);

            // Walk to terminal b
            var state_b: usize = 0;
            for (seq2.items) |elem| {
                const step_res = stepSrc(automaton, state_b, .{ .kind = if (elem.matcher.kind == .punctuation) .delimiter else .keyword, .start = 0, .end = if (elem.matcher.kind == .punctuation) 1 else 6, .line = 1, .col = 0 }, if (elem.matcher.kind == .punctuation) "{" else "shared");
                try testing.expect(step_res != null);
                state_b = step_res.?.next_state;
            }
            try testing.expectEqual(@as(usize, 1), automaton.core.states[state_b].terminals.len);
            try testing.expectEqualStrings("pattern_b", patterns[automaton.terminalsAt(state_b)[0]].type_name);
            try testing.expect(state_a != state_b);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: identical-sequence-pattern-shadowing, Property 1: Identical-sequence patterns retain all events in grammar order
// **Validates: Requirements 2.1, 3.5**
test "property: identical-sequence patterns retain all events on shared terminal" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        []const u8,
        gen.intRange(u8, 1, 4),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const seq_len = vals[0];
            const type_a = vals[1];
            const type_b = vals[2];

            // Build identical sequence for both patterns
            var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
            for (0..seq_len) |_| {
                try seq.append(alloc, .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "kw" } } });
            }

            const patterns = &[_]Pattern{
                .{ .type_name = type_a, .sequence = seq.items, .captures = &.{} },
                .{ .type_name = type_b, .sequence = seq.items, .captures = &.{} },
            };

            const automaton = try compile(patterns, alloc);

            // Root has 0 events
            try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);

            // Walk to terminal
            var state: usize = 0;
            for (0..seq_len) |_| {
                try testing.expectEqual(@as(usize, 1), automaton.core.states[state].transitions.len);
                state = automaton.core.states[state].transitions[0].next_state;
            }

            // Shared terminal state must retain both events in grammar order
            const term = automaton.core.states[state];
            try testing.expectEqual(@as(usize, 2), term.terminals.len);
            try testing.expectEqualStrings(type_a, patterns[term.terminals[0]].type_name);
            try testing.expectEqual(@as(usize, 0), term.terminals[0]);
            try testing.expectEqualStrings(type_b, patterns[term.terminals[1]].type_name);
            try testing.expectEqual(@as(usize, 1), term.terminals[1]);

            // Structural invariants: no state has duplicate transitions, root has 0 events
            for (automaton.core.states) |st| {
                for (st.transitions, 0..) |tr_a, i| {
                    for (st.transitions[i + 1 ..]) |tr_b| {
                        try testing.expect(!compiler.LaspSpec.matchersEqual(tr_a.matcher, tr_b.matcher));
                    }
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 1: LaspSpec.match correctness
// **Validates: Requirements 1.1, 1.2, 1.3, 1.4**
test "property: LaspSpec.match correctness for keyword_literal" {
    const text_gen = gen.string(.{ .min_len = 1, .max_len = 12, .charset = .alpha });

    try minish.check(testing.allocator, text_gen, struct {
        fn prop(keyword_text: []const u8) !void {
            const matcher: ComposableMatcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = keyword_text } };

            // Case 1: kind=.keyword, text matches → full_match
            try testing.expectEqual(MatchQuality.full_match, matchQuality(matcher, .keyword, keyword_text, 0));

            // Case 2: kind=.identifier, text matches → relaxed_match
            try testing.expectEqual(MatchQuality.relaxed_match, matchQuality(matcher, .identifier, keyword_text, 0));

            // Case 3: kind=.identifier, text does NOT match → no_match
            try testing.expectEqual(MatchQuality.no_match, matchQuality(matcher, .identifier, "ZZZZZ_NOMATCH", 0));

            // Case 4: other kinds → no_match
            try testing.expectEqual(MatchQuality.no_match, matchQuality(matcher, .delimiter, keyword_text, 0));
            try testing.expectEqual(MatchQuality.no_match, matchQuality(matcher, .symbol, keyword_text, 0));
            try testing.expectEqual(MatchQuality.no_match, matchQuality(matcher, .string, keyword_text, 0));
            try testing.expectEqual(MatchQuality.no_match, matchQuality(matcher, .number, keyword_text, 0));
            try testing.expectEqual(MatchQuality.no_match, matchQuality(matcher, .operator, keyword_text, 0));
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring: step returns quality
test "step: keyword match returns full_match quality" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
        .captures = &.{},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "fn";
    const token = Token{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 };

    const result = stepSrc(automaton, 0, token, source);
    try testing.expect(result != null);
    try testing.expectEqual(MatchQuality.full_match, result.?.quality);
}

test "step: identifier matching keyword_literal returns relaxed_match quality" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
        .captures = &.{},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "fn";
    // Token kind is .identifier but text matches "fn"
    const token = Token{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 };

    const result = stepSrc(automaton, 0, token, source);
    try testing.expect(result != null);
    try testing.expectEqual(MatchQuality.relaxed_match, result.?.quality);
}

test "step: non-keyword non-identifier token does not match keyword_literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
        .captures = &.{},
    }};

    const automaton = try compile(patterns, arena.allocator());
    const source = "fn";
    // Token kind is .delimiter — should not match keyword_literal
    const token = Token{ .kind = .delimiter, .start = 0, .end = 2, .line = 1, .col = 0 };

    const result = stepSrc(automaton, 0, token, source);
    try testing.expect(result == null);
}

test "compile: two identical-sequence patterns produce shared terminal state with multiple events in grammar order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]Pattern{
        .{
            .type_name = "function",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "name", .position = 0 }},
        },
        .{
            .type_name = "call",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "callee", .position = 0 } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{.{ .field_name = "callee", .position = 0 }},
        },
    };

    const automaton = try compile(patterns, alloc);

    // Root state 0 has 0 events
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);

    // Terminal state should have 2 events in grammar order
    try testing.expectEqual(@as(usize, 1), automaton.core.states[0].transitions.len);
    const state_1 = automaton.core.states[0].transitions[0].next_state;
    try testing.expectEqual(@as(usize, 1), automaton.core.states[state_1].transitions.len);
    const terminal_state = automaton.core.states[state_1].transitions[0].next_state;

    const term = automaton.core.states[terminal_state];
    try testing.expectEqual(@as(usize, 2), term.terminals.len);

    // Event 0: function
    try testing.expectEqualStrings("function", patterns[term.terminals[0]].type_name);
    try testing.expectEqual(@as(usize, 0), term.terminals[0]);
    try testing.expectEqual(@as(usize, 1), patterns[term.terminals[0]].captures.len);
    try testing.expectEqualStrings("name", patterns[term.terminals[0]].captures[0].field_name);

    // Event 1: call
    try testing.expectEqualStrings("call", patterns[term.terminals[1]].type_name);
    try testing.expectEqual(@as(usize, 1), term.terminals[1]);
    try testing.expectEqual(@as(usize, 1), patterns[term.terminals[1]].captures.len);
    try testing.expectEqualStrings("callee", patterns[term.terminals[1]].captures[0].field_name);
}

test "compile: single pattern terminal carries exactly one event and root zero" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
        },
        .captures = &.{},
    }};

    const automaton = try compile(patterns, alloc);
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);
    try testing.expectEqual(@as(usize, 1), automaton.core.states[1].terminals.len);
    try testing.expectEqualStrings("function", patterns[automaton.terminalsAt(1)[0]].type_name);
    try testing.expectEqual(@as(usize, 0), automaton.core.states[1].terminals[0]);
}

test "compile: shared-prefix patterns create distinct terminals each with one event" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]Pattern{
        .{
            .type_name = "func",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "block",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } } },
            },
            .captures = &.{},
        },
    };

    const automaton = try compile(patterns, alloc);
    // Root state
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].terminals.len);

    // State 1 is shared "fn"
    const fn_state = automaton.core.states[0].transitions[0].next_state;
    try testing.expectEqual(@as(usize, 0), automaton.core.states[fn_state].terminals.len);
    try testing.expectEqual(@as(usize, 2), automaton.core.states[fn_state].transitions.len);

    const term_a = automaton.core.states[fn_state].transitions[0].next_state;
    const term_b = automaton.core.states[fn_state].transitions[1].next_state;
    try testing.expect(term_a != term_b);

    try testing.expectEqual(@as(usize, 1), automaton.core.states[term_a].terminals.len);
    try testing.expectEqual(@as(usize, 1), automaton.core.states[term_b].terminals.len);
}

// Feature: same-type-pattern-union, Unit: identical-sequence same-type alternatives land
// on one terminal with both events in grammar order (Requirement 8.1, 8.2).
test "compile: identical-sequence same-type alternatives land on one terminal in grammar order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]Pattern{
        .{
            .type_name = "same",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "a", .position = 0 } } },
            },
            .captures = &.{.{ .field_name = "a", .position = 0 }},
        },
        .{
            .type_name = "same",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "b", .position = 0 } } },
            },
            .captures = &.{.{ .field_name = "b", .position = 0 }},
        },
    };

    const automaton = try compile(patterns, alloc);
    const term = automaton.core.states[1];
    try testing.expectEqual(@as(usize, 2), term.terminals.len);
    try testing.expectEqualStrings("same", patterns[term.terminals[0]].type_name);
    try testing.expectEqual(@as(usize, 0), term.terminals[0]);
    try testing.expectEqualStrings("a", patterns[term.terminals[0]].captures[0].field_name);
    try testing.expectEqualStrings("same", patterns[term.terminals[1]].type_name);
    try testing.expectEqual(@as(usize, 1), term.terminals[1]);
    try testing.expectEqualStrings("b", patterns[term.terminals[1]].captures[0].field_name);
}

// Feature: operator-token-matching, Unit: LaspSpec.match punctuation matching
// **Validates: Requirements 1.1, 1.2, 1.3, 1.4, 2.1, 2.2, 2.3, 7.2, 8.1, 8.2, 8.3**
test "LaspSpec.match: operator tokens full-match equal-text punctuation literal" {
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .operator, "-", 0) == .full_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .operator, "+", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "&" } }, .operator, "&", 0) == .full_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "?" } }, .operator, "?", 0) == .full_match);
}

test "LaspSpec.match: punctuation literals reject non-punctuation tokens" {
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .identifier, "-", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .keyword, "-", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .string, "-", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .number, "-", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .newline, "-", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .indent, "-", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "-" } }, .comment, "-", 0) == .no_match);
}

test "LaspSpec.match: symbol and delimiter matching preserved" {
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "(" } }, .delimiter, "(", 0) == .full_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = ":" } }, .symbol, ":", 0) == .full_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = "(" } }, .delimiter, ")", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .punctuation, .text = .{ .exact = ":" } }, .symbol, ";", 0) == .no_match);
}

// Feature: operator-token-matching, Property 1: Operator tokens full-match an equal-text
// punctuation literal
// **Validates: Requirements 1.1, 1.2**
test "property: operator tokens full-match an equal-text punctuation literal" {
    const ops = "+-*/=<>!&|^%~";
    const idx_gen = gen.intRange(u8, 0, ops.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            const c = ops[idx];
            const m: ComposableMatcher = .{ .kind = .punctuation, .text = .{ .exact = &[1]u8{c} } };
            try testing.expect(matchQuality(m, .operator, &[1]u8{c}, 0) == .full_match);
            // Different operator text → no match, never relaxed.
            const other = ops[(idx + 1) % ops.len];
            try testing.expect(matchQuality(m, .operator, &[1]u8{other}, 0) == .no_match);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: operator-token-matching, Property 2: Symbol and delimiter matching is preserved
// **Validates: Requirements 1.3, 1.4, 7.2**
test "property: symbol and delimiter matching is preserved" {
    const syms = ",;:.@?";
    const delims = "(){}[]";
    const idx_gen = gen.intRange(u8, 0, syms.len + delims.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            const c = if (idx < syms.len) syms[idx] else delims[idx - syms.len];
            const kind: TokenKind = if (idx < syms.len) .symbol else .delimiter;
            const m: ComposableMatcher = .{ .kind = .punctuation, .text = .{ .exact = &[1]u8{c} } };
            try testing.expect(matchQuality(m, kind, &[1]u8{c}, 0) == .full_match);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: operator-token-matching, Property 3: Punctuation literals reject non-punctuation tokens
// **Validates: Requirements 2.1, 2.2, 2.3, 8.1, 8.2**
test "property: punctuation literals reject non-punctuation tokens" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const kinds = [_]TokenKind{ .identifier, .keyword, .string, .number, .newline, .indent, .comment };
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, punct.len - 1),
        gen.intRange(u8, 0, kinds.len - 1),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            const c = punct[vals[0]];
            const kind = kinds[vals[1]];
            const m: ComposableMatcher = .{ .kind = .punctuation, .text = .{ .exact = &[1]u8{c} } };
            // Even when the token text equals the literal, non-punctuation kinds reject.
            try testing.expect(matchQuality(m, kind, &[1]u8{c}, 0) == .no_match);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: operator-token-matching, Property 6: Punctuation matching is single-token and exact
// **Validates: Requirements 3.1, 3.2, 8.3**
test "property: punctuation matching is single-token and exact" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const all_kinds = [_]TokenKind{ .identifier, .keyword, .symbol, .string, .number, .operator, .newline, .indent, .comment, .delimiter };
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, punct.len - 1),
        gen.intRange(u8, 0, all_kinds.len - 1),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            const c = punct[vals[0]];
            const kind = all_kinds[vals[1]];
            const m: ComposableMatcher = .{ .kind = .punctuation, .text = .{ .exact = &[1]u8{c} } };
            const is_punct_kind = kind == .operator or kind == .symbol or kind == .delimiter;
            const expected: MatchQuality = if (is_punct_kind) .full_match else .no_match;
            try testing.expect(matchQuality(m, kind, &[1]u8{c}, 0) == expected);
            try testing.expect(matchQuality(m, kind, "x", 0) == .no_match);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Unit: compiler match and equality
// **Validates: Requirements 4.1, 4.2, 5.1, 5.2**
test "LaspSpec.match: number matcher matches numeric tokens only" {
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .number, "42", 0) == .full_match);
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .number, "x", 0) == .full_match); // kind wildcard, text ignored
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .identifier, "42", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .keyword, "42", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .symbol, "42", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .delimiter, "42", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .operator, "42", 0) == .no_match);
    try testing.expect(matchQuality(.{ .kind = .{ .one = .number } }, .string, "42", 0) == .no_match);
}

test "matchersEqual: number matchers equal each other, never other variants" {
    const num_m: ComposableMatcher = .{ .kind = .{ .one = .number } };
    try testing.expect(matchersEqual(num_m, num_m));
    const variants = [_]ComposableMatcher{
        .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } },
        .{ .kind = .punctuation, .text = .{ .exact = "(" } },
        .{ .kind = .{ .one = .identifier } },
        .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "n", .position = 0 } },
        .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } },
    };
    for (variants) |v| {
        try testing.expect(!matchersEqual(v, num_m));
        try testing.expect(!matchersEqual(num_m, v));
    }
}

test "automaton step: number matcher advances one token with no capture" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const patterns = &[_]Pattern{.{
        .type_name = "num",
        .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .number } } }},
        .captures = &.{},
    }};
    const auto = try compile(patterns, alloc);
    const res = stepSrc(auto, 0, .{ .kind = .number, .start = 0, .end = 2, .line = 1, .col = 0 }, "42");
    try testing.expect(res != null);
    try testing.expectEqual(@as(usize, 1), res.?.next_state);
    try testing.expect(auto.captureAt(res.?.next_state) == null);
    const no = stepSrc(auto, 0, .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 }, "42");
    try testing.expect(no == null);
}

// Feature: number-token-primitive, Property 3: the number matcher matches numeric tokens
// only, by kind, without capture
// **Validates: Requirements 4.1, 4.2, 4.3, 4.4**
test "property: number matcher matches numeric tokens only, by kind, without capture" {
    const kinds = [_]TokenKind{ .identifier, .keyword, .symbol, .string, .number, .operator, .newline, .indent, .comment, .delimiter };
    const tuple_gen = comptime gen.tuple2(
        u8,
        []const u8,
        gen.intRange(u8, 0, kinds.len - 1),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alphanumeric }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8 }) !void {
            const kind = kinds[vals[0]];
            const m: ComposableMatcher = .{ .kind = .{ .one = .number } };
            const expected: MatchQuality = if (kind == .number) .full_match else .no_match;
            try testing.expect(matchQuality(m, kind, vals[1], 0) == expected);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 4: number-matcher equality
// **Validates: Requirements 5.1, 5.2**
test "property: number-matcher equality" {
    const samples = [_]ComposableMatcher{
        .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } },
        .{ .kind = .punctuation, .text = .{ .exact = "(" } },
        .{ .kind = .{ .one = .identifier } },
        .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "n", .position = 0 } },
        .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } },
        .{ .kind = .{ .one = .number } },
    };
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, samples.len - 1),
        gen.intRange(u8, 0, samples.len - 1),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            const a = samples[vals[0]];
            const b = samples[vals[1]];
            const expected = vals[0] == vals[1];
            try testing.expectEqual(expected, matchersEqual(a, b));
            const a_is_number = a.kind == .one and a.kind.one == .number;
            const b_is_number = b.kind == .one and b.kind.one == .number;
            if (a_is_number != b_is_number) {
                try testing.expect(!matchersEqual(a, b));
            }
            if (a_is_number and b_is_number) {
                try testing.expect(matchersEqual(a, b));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: multi-token-captures, Unit: compiled transition retains sep/suffix
// **Validates: Requirements 2.1**
test "compile: parameterized capture transition carries sep/suffix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]Pattern{.{
        .type_name = "t",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0, .separator = ".", .suffix_set = "!?" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0, .separator = ".", .suffix_set = "!?" }},
    }};
    const automaton = try compile(patterns, alloc);
    const cap = automaton.captureAt(1).?;
    try testing.expectEqualStrings("name", cap.field_name);
    try testing.expectEqualStrings(".", cap.separator.?);
    try testing.expectEqualStrings("!?", cap.suffix_set.?);
}

test "automaton step: surfaces capture metadata on the transition" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const patterns = &[_]Pattern{.{
        .type_name = "t",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0, .separator = ".", .suffix_set = null } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0, .separator = ".", .suffix_set = null }},
    }};
    const auto = try compile(patterns, alloc);
    const res = stepSrc(auto, 0, .{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0 }, "A");
    try testing.expect(res != null);
    const cap = auto.captureAt(res.?.next_state).?;
    try testing.expectEqualStrings("name", cap.field_name);
    try testing.expectEqualStrings(".", cap.separator.?);
    try testing.expect(cap.suffix_set == null);
}

test "compile: records pattern indices per state and seq_index on step" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // ab = ["a", "b"], abc = ["a", "b", "c"] — shared prefix states.
    const patterns = &[_]Pattern{
        .{
            .type_name = "ab",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "abc",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "c" } } },
            },
            .captures = &.{},
        },
    };
    const automaton = try compile(patterns, alloc);

    // Root records nothing; every state on a pattern's path records it.
    try testing.expectEqual(@as(usize, 0), automaton.core.states[0].patterns.len);
    const state_a = automaton.core.states[0].transitions[0].next_state;
    try testing.expectEqual(@as(usize, 2), automaton.core.states[state_a].patterns.len);
    const state_b = automaton.core.states[state_a].transitions[0].next_state;
    try testing.expectEqual(@as(usize, 2), automaton.core.states[state_b].patterns.len);
    // Only the longer pattern continues past "b".
    const state_c = automaton.core.states[state_b].transitions[0].next_state;
    try testing.expectEqual(@as(usize, 1), automaton.core.states[state_c].patterns.len);
    try testing.expectEqual(@as(usize, 1), automaton.core.states[state_c].patterns[0]);

    // seq_index is the sequence position of the matched transition.
    const r1 = stepSrc(automaton, 0, .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 }, "a");
    try testing.expectEqual(@as(usize, 0), r1.?.seq_index);
    const r2 = stepSrc(automaton, state_a, .{ .kind = .keyword, .start = 0, .end = 1, .line = 1, .col = 0 }, "b");
    try testing.expectEqual(@as(usize, 1), r2.?.seq_index);
}

test "compile: optional and required transitions with same matcher stay distinct" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // "ab" = ["a", "b"] (b required), "aopt" = ["a", "b?"] (b optional).
    // The two "b" transitions share a matcher but differ in optionality, so
    // they must not collapse into one trie edge.
    const required_first = &[_]Pattern{
        .{
            .type_name = "ab",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } } },
            },
            .captures = &.{},
        },
        .{
            .type_name = "aopt",
            .sequence = &.{
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "a" } } },
                .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "b" } }, .is_optional = true },
            },
            .captures = &.{},
        },
    };
    const optional_first = &[_]Pattern{
        required_first[1],
        required_first[0],
    };

    const a_req = try compile(required_first, alloc);
    const a_opt = try compile(optional_first, alloc);

    // After "a" both automatons must offer two "b" transitions: one required,
    // one optional. Order must not change the set.
    const state_a_req = a_req.core.states[0].transitions[0].next_state;
    const state_a_opt = a_opt.core.states[0].transitions[0].next_state;
    try testing.expectEqual(@as(usize, 2), a_req.core.states[state_a_req].transitions.len);
    try testing.expectEqual(@as(usize, 2), a_opt.core.states[state_a_opt].transitions.len);

    var req_optional_count: usize = 0;
    for (a_req.core.states[state_a_req].transitions) |tr| {
        if (tr.is_optional) req_optional_count += 1;
    }
    var opt_optional_count: usize = 0;
    for (a_opt.core.states[state_a_opt].transitions) |tr| {
        if (tr.is_optional) opt_optional_count += 1;
    }
    try testing.expectEqual(@as(usize, 1), req_optional_count);
    try testing.expectEqual(@as(usize, 1), opt_optional_count);

    // The terminal reached by skipping the optional "b" belongs only to "aopt".
    // Step "a" then check that exactly one of the two "b" edges is optional in
    // both builds, and that the optional edge leads to a terminal carrying only
    // the "aopt" event.
    const trs_req = a_req.core.states[state_a_req].transitions;
    for (trs_req) |tr| {
        if (tr.is_optional) {
            try testing.expectEqual(@as(usize, 1), a_req.core.states[tr.next_state].terminals.len);
            const opt_pat = a_req.terminalsAt(tr.next_state)[0];
            try testing.expectEqualStrings("aopt", required_first[opt_pat].type_name);
        } else {
            try testing.expectEqual(@as(usize, 1), a_req.core.states[tr.next_state].terminals.len);
            const req_pat = a_req.terminalsAt(tr.next_state)[0];
            try testing.expectEqualStrings("ab", required_first[req_pat].type_name);
        }
    }
}

// ---- grammar-model-core, Property 5 ----------------------------------------

const automaton_reference = @import("../automaton_reference_test_helpers.zig");
const grammar_types = @import("types.zig");

const KindPick = enum { any, one, punctuation, id, comment_kind };
const TextPick = enum { any, exact };

/// One matcher drawn independently of its representation.
const MatcherModel = struct {
    kind: KindPick,
    one: TokenKind,
    id: u8,
    comment_kind: u8,
    text: TextPick,
    exact: []const u8,
    has_capture: bool,
};

const matcher_model_gen = gen.structure(MatcherModel, .{
    .kind = gen.enumValue(KindPick),
    .one = gen.enumValue(TokenKind),
    .id = gen.intRange(u8, 0, 9),
    .comment_kind = gen.intRange(u8, 0, 9),
    .text = gen.enumValue(TextPick),
    .exact = gen.string(.{ .min_len = 0, .max_len = 6, .charset = .custom, .custom_chars = "ab()" }),
    .has_capture = gen.boolean(),
});

/// How the second matcher relates to the first. The pairs are generated by
/// relation, because two independent matchers rarely agree.
const MatcherRelation = enum { same, mutated, independent };

const MatcherCase = struct {
    a: MatcherModel,
    b: MatcherModel,
    relation: MatcherRelation,
    /// Picks the one field a `mutated` pair changes.
    which: u8,
};

const matcher_case_gen = gen.structure(MatcherCase, .{
    .a = matcher_model_gen,
    .b = matcher_model_gen,
    .relation = gen.enumValue(MatcherRelation),
    .which = gen.intRange(u8, 0, 255),
});

/// `m` with exactly one field changed so that the matcher differs. The
/// payload change applies only to a kind that carries one, and the exact-text
/// change only to an exact text; otherwise the capture flag flips.
fn mutateMatcher(m: MatcherModel, which: u8) MatcherModel {
    var r = m;
    const has_payload = m.kind == .one or m.kind == .id or m.kind == .comment_kind;
    switch (which % 4) {
        0 => r.kind = if (m.kind == .any) .punctuation else .any,
        1 => r.text = if (m.text == .any) .exact else .any,
        2 => r.has_capture = !m.has_capture,
        else => if (m.text == .exact) {
            r.exact = "x";
        } else if (has_payload) {
            switch (m.kind) {
                .one => r.one = @enumFromInt((@intFromEnum(m.one) + 1) % std.meta.fields(TokenKind).len),
                .id => r.id = m.id + 1,
                else => r.comment_kind = m.comment_kind + 1,
            }
        } else {
            r.has_capture = !m.has_capture;
        },
    }
    return r;
}

fn matchersSame(c: MatcherCase) bool {
    return c.relation == .same;
}

fn matchersMutated(c: MatcherCase) bool {
    return c.relation == .mutated;
}

fn buildMatcher(m: MatcherModel) ComposableMatcher {
    const kind: grammar_model.KindRef = switch (m.kind) {
        .any => .any,
        .one => .{ .one = m.one },
        .punctuation => .punctuation,
        .id => .{ .id = m.id },
        .comment_kind => .{ .comment_kind = m.comment_kind },
    };
    const text: grammar_model.TextConstraint = if (m.text == .any) .any else .{ .exact = m.exact };
    return .{
        .kind = kind,
        .text = text,
        .capture = if (m.has_capture) grammar_model.Capture{ .field_name = "x", .position = 0 } else null,
    };
}

// Feature: grammar-model-core, Property 5: Trie prefix sharing is unchanged
test "property: trie prefix sharing is unchanged" {
    var coverage = [_]minish.Coverage(MatcherCase){
        .{ .label = "equal", .predicate = matchersSame },
        .{ .label = "unequal", .predicate = matchersMutated },
    };
    try minish.checkWithCoverage(testing.allocator, matcher_case_gen, struct {
        fn prop(c: MatcherCase) !void {
            const second = switch (c.relation) {
                .same => c.a,
                .mutated => mutateMatcher(c.a, c.which),
                .independent => c.b,
            };
            const a = buildMatcher(c.a);
            const b = buildMatcher(second);
            const la: compiler.LaspMatcher = .{ .kind = a.kind, .text = a.text, .has_capture = a.capture != null };
            const lb: compiler.LaspMatcher = .{ .kind = b.kind, .text = b.text, .has_capture = b.capture != null };
            const want = automaton_reference.matchersEqual(a, b);
            const got = grammar_types.deepEql(compiler.LaspMatcher, la, lb);
            try testing.expectEqual(want, got);
            switch (c.relation) {
                .same => try testing.expect(got),
                .mutated => try testing.expect(!got),
                .independent => {},
            }
        }
    }.prop, &coverage, .{ .num_runs = 300 });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
}
