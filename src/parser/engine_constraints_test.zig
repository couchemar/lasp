const std = @import("std");
const testing = std.testing;
const grammar_model = @import("../grammar/grammar_model.zig");
const helpers = @import("engine_test_helpers.zig");
const CaptureEntry = helpers.CaptureEntry;
const LookbackBuffer = helpers.LookbackBuffer;
const Token = helpers.Token;
const compiler = helpers.compiler;
const evaluateConstraints = helpers.evaluateConstraints;
const gen = helpers.gen;
const minish = helpers.minish;
const parse = helpers.parse;

// Feature: unified-constraint-system, Property 3: Depth-0 capture value filtering
// **Validates: Requirements 3.1, 3.2, 3.3, 3.5, 10.5**
test "property: depth-0 capture value filtering" {
    // Generate a random captured value and a random constraint value, plus a boolean
    // to decide whether the captured value should be in the constraint values list.
    const tuple_gen = comptime gen.tuple3(
        []const u8,
        []const u8,
        bool,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8, bool }) !void {
            const captured_value = vals[0];
            const constraint_value = vals[1];
            const should_match = vals[2];

            // Build the constraint values list:
            // If should_match is true, include the captured_value in the constraint values.
            // If should_match is false, use only constraint_value (which may or may not equal captured_value).
            const lookback = try LookbackBuffer.init(testing.allocator, 4);
            defer testing.allocator.free(lookback.entries);

            // Case 1: Captured value IS in constraint values → should reject (return false)
            if (should_match) {
                const constraint_values = &[_][]const u8{captured_value};
                const pattern = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 0,
                        .field = "name",
                        .values = constraint_values,
                    }},
                };

                const captures = &[_]CaptureEntry{.{
                    .field_name = "name",
                    .value = captured_value,
                }};

                // Req 3.1, 3.2: captured value matches constraint → reject
                const result = evaluateConstraints(pattern, captures, null, lookback);
                try testing.expect(!result);
            } else {
                // Case 2: Use constraint_value which may differ from captured_value
                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 0,
                        .field = "name",
                        .values = constraint_values,
                    }},
                };

                const captures = &[_]CaptureEntry{.{
                    .field_name = "name",
                    .value = captured_value,
                }};

                const result = evaluateConstraints(pattern, captures, null, lookback);

                // Req 3.2, 3.3, 3.5: exact byte equality check
                const values_contain_capture = std.mem.eql(u8, captured_value, constraint_value);
                if (values_contain_capture) {
                    try testing.expect(!result); // reject
                } else {
                    try testing.expect(result); // allow
                }
            }

            // Case 3: Field name doesn't match any capture → skip constraint (allow)
            // Req 3.4: field not found in captures → skip without rejecting
            {
                const constraint_values = &[_][]const u8{captured_value};
                const pattern_no_field = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 0,
                        .field = "other_field",
                        .values = constraint_values,
                    }},
                };

                const captures = &[_]CaptureEntry{.{
                    .field_name = "name",
                    .value = captured_value,
                }};

                const result = evaluateConstraints(pattern_no_field, captures, null, lookback);
                try testing.expect(result); // should always pass when field doesn't match
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 4: Depth-1 preceding token constraint
// **Validates: Requirements 4.1, 4.2, 4.3**
test "property: depth-1 preceding token constraint" {
    // Generate a random preceding token text and a random constraint value, plus a boolean
    // to decide whether the preceding token should be in the constraint values list.
    const tuple_gen = comptime gen.tuple3(
        []const u8,
        []const u8,
        bool,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8, bool }) !void {
            const prev_token_text = vals[0];
            const constraint_value = vals[1];
            const should_match = vals[2];

            const lookback = try LookbackBuffer.init(testing.allocator, 4);
            defer testing.allocator.free(lookback.entries);

            const empty_captures = &[_]CaptureEntry{};

            // Case 1: Preceding token IS in constraint values → should reject (return false)
            if (should_match) {
                const constraint_values = &[_][]const u8{prev_token_text};
                const pattern = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 1,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Req 4.1, 4.2: preceding token matches constraint → reject
                const result = evaluateConstraints(pattern, empty_captures, prev_token_text, lookback);
                try testing.expect(!result);
            } else {
                // Case 2: Use constraint_value which may differ from prev_token_text
                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 1,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                const result = evaluateConstraints(pattern, empty_captures, prev_token_text, lookback);

                // Req 4.1, 4.2: exact byte equality check
                const values_contain_prev = std.mem.eql(u8, prev_token_text, constraint_value);
                if (values_contain_prev) {
                    try testing.expect(!result); // reject
                } else {
                    try testing.expect(result); // allow
                }
            }

            // Case 3: No preceding token (null) → match should proceed (start of stream)
            // Req 4.3: no preceding token → allow
            {
                const constraint_values = &[_][]const u8{prev_token_text};
                const pattern_null_prev = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = 1,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                const result = evaluateConstraints(pattern_null_prev, empty_captures, null, lookback);
                try testing.expect(result); // should always pass when no preceding token
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 5: Depth-N lookback window constraint
// **Validates: Requirements 5.1, 5.2**
test "property: depth-N lookback window constraint" {
    // Generate a random depth (2-8), a random constraint value string, and a boolean
    // to control whether the constraint value appears within the lookback window.
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        bool,
        gen.intRange(u8, 2, 8),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.boolean(),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, bool }) !void {
            const depth: u8 = vals[0];
            const constraint_value: []const u8 = vals[1];
            const value_in_window: bool = vals[2];

            const empty_captures = &[_]CaptureEntry{};

            // Case 1: Constraint value IS within the last N tokens → should reject
            if (value_in_window) {
                var lookback = try LookbackBuffer.init(testing.allocator, depth);
                defer testing.allocator.free(lookback.entries);

                // Push some filler tokens, then push the constraint value within the window
                // Push (depth - 1) filler tokens first, then the constraint value
                for (0..@as(usize, depth) - 1) |_| {
                    lookback.push("filler");
                }
                lookback.push(constraint_value);

                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = depth,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Req 5.1, 5.2: value in last N tokens → reject
                const result = evaluateConstraints(pattern, empty_captures, null, lookback);
                try testing.expect(!result);
            } else {
                // Case 2: Constraint value is NOT within the last N tokens → should allow
                var lookback = try LookbackBuffer.init(testing.allocator, depth);
                defer testing.allocator.free(lookback.entries);

                // Push exactly depth tokens of filler (none matching constraint_value)
                // Use a filler that is guaranteed different from constraint_value
                const filler = "zzz_no_match";
                for (0..@as(usize, depth)) |_| {
                    lookback.push(filler);
                }

                const constraint_values = &[_][]const u8{constraint_value};
                const pattern = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = depth,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Req 5.1, 5.2: value NOT in last N tokens → allow
                const result = evaluateConstraints(pattern, empty_captures, null, lookback);

                // The filler is "zzz_no_match" which is guaranteed different from
                // constraint_value (alpha charset, max 8 chars, min 1 char).
                // However, if constraint_value happens to equal "zzz_no_match",
                // the test would be wrong. Since constraint_value is alpha charset
                // with max 8 chars, and "zzz_no_match" is 12 chars, this can't happen.
                try testing.expect(result);
            }

            // Case 3: Value pushed OUTSIDE the window (more than N tokens ago) → should allow
            {
                // Use a larger buffer so we can push the value then push enough
                // filler to push it outside the window
                const buf_cap = @as(usize, depth) + 4;
                var lookback_outside = try LookbackBuffer.init(testing.allocator, buf_cap);
                defer testing.allocator.free(lookback_outside.entries);

                // Push the constraint value first
                lookback_outside.push(constraint_value);

                // Then push exactly `depth` filler tokens to push it outside the window
                for (0..@as(usize, depth)) |_| {
                    lookback_outside.push("other_token");
                }

                const constraint_values = &[_][]const u8{constraint_value};
                const pattern_outside = grammar_model.Pattern{
                    .type_name = "test",
                    .sequence = &.{
                        .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                    },
                    .captures = &.{.{ .field_name = "name", .position = 1 }},
                    .constraints = &.{.{
                        .type = .not,
                        .depth = depth,
                        .field = null,
                        .values = constraint_values,
                    }},
                };

                // Value was pushed depth+1 tokens ago, outside the window of depth tokens
                // "other_token" is 11 chars, constraint_value is alpha max 8 chars → no collision
                const result = evaluateConstraints(pattern_outside, empty_captures, null, lookback_outside);
                try testing.expect(result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Unified Constraint System: Engine Unit Tests ---
// These unit tests complement the property tests (Properties 3-6) with specific
// examples that directly call evaluateConstraints and exercise the full parse pipeline.

// Requirement 10.2: Engine unit tests for unified constraint checks
// Requirement 10.5: Depth-0 capture filtering unit test

test "evaluateConstraints: depth-0 rejects when captured value matches" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = grammar_model.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{ "print", "RegExp" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "print" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(!result); // rejected because "print" is in values
}

test "evaluateConstraints: depth-0 allows when captured value does not match" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = grammar_model.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{ "print", "RegExp" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "myFunc" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(result); // allowed because "myFunc" is not in values
}

test "evaluateConstraints: depth-0 skips when field not found in captures" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = grammar_model.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "callee", // field "callee" doesn't exist in captures
            .values = &.{"print"},
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "print" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(result); // allowed because field "callee" not found — constraint skipped
}

test "evaluateConstraints: depth-1 rejects when preceding token matches" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = grammar_model.Pattern{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 1,
            .field = null,
            .values = &.{ "fun", "=" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const result = evaluateConstraints(pattern, captures, "fun", lookback);
    try testing.expect(!result); // rejected because preceding token "fun" is in values
}

test "evaluateConstraints: depth-1 passes at start of stream (null prev token)" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    const pattern = grammar_model.Pattern{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 1,
            .field = null,
            .values = &.{ "fun", "=" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(result); // allowed because no preceding token (start of stream)
}

test "evaluateConstraints: depth-N rejects when lookback contains matching token" {
    var lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    // Simulate a token history: ["-spec", "foo", "bar"]
    lookback.push("-spec");
    lookback.push("foo");
    lookback.push("bar");

    const pattern = grammar_model.Pattern{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{.{
            .type = .not,
            .depth = 4,
            .field = null,
            .values = &.{ "-spec", "-type" },
        }},
    };

    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const result = evaluateConstraints(pattern, captures, null, lookback);
    try testing.expect(!result); // rejected because "-spec" is in the lookback window
}

test "evaluateConstraints: multiple constraints short-circuit on first rejection" {
    const lookback = try LookbackBuffer.init(testing.allocator, 4);
    defer testing.allocator.free(lookback.entries);

    // Pattern with two constraints:
    // 1. depth=0: reject if captured name is "print"
    // 2. depth=1: reject if preceding token is "fun"
    // If the first constraint rejects, the second is never evaluated (short-circuit).
    const pattern = grammar_model.Pattern{
        .type_name = "method",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .constraints = &.{
            .{
                .type = .not,
                .depth = 0,
                .field = "name",
                .values = &.{"print"},
            },
            .{
                .type = .not,
                .depth = 1,
                .field = null,
                .values = &.{"fun"},
            },
        },
    };

    // Captured value "print" matches first constraint → rejected immediately
    const captures = &[_]CaptureEntry{.{ .field_name = "name", .value = "print" }};
    const result = evaluateConstraints(pattern, captures, "something_else", lookback);
    try testing.expect(!result); // rejected by first constraint (depth-0)

    // Now test that both constraints must pass for the match to proceed
    const captures2 = &[_]CaptureEntry{.{ .field_name = "name", .value = "myFunc" }};
    const result2 = evaluateConstraints(pattern, captures2, "fun", lookback);
    try testing.expect(!result2); // first constraint passes, second rejects (preceding "fun")

    // Both constraints pass
    const captures3 = &[_]CaptureEntry{.{ .field_name = "name", .value = "myFunc" }};
    const result3 = evaluateConstraints(pattern, captures3, "something_else", lookback);
    try testing.expect(result3); // both constraints pass → allowed
}

test "parse: combined position + constraints evaluation order" {
    // Position is checked BEFORE constraints. A pattern with position = "start"
    // at col > 0 should be rejected by position check, never reaching constraint evaluation.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const patterns = &[_]grammar_model.Pattern{.{
        .type_name = "function",
        .sequence = &.{
            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
        },
        .captures = &.{.{ .field_name = "name", .position = 0 }},
        .position = .start,
        .constraints = &.{.{
            .type = .not,
            .depth = 0,
            .field = "name",
            .values = &.{"print"},
        }},
    }};

    const automaton = try compiler.compile(patterns, alloc);

    // Case 1: col > 0, captured value NOT in constraint values
    // Position check rejects → no event emitted (constraint never evaluated)
    {
        const source = "  myFunc(";
        const tokens = &[_]Token{
            .{ .kind = .identifier, .start = 2, .end = 8, .line = 1, .col = 2 },
            .{ .kind = .delimiter, .start = 8, .end = 9, .line = 1, .col = 8 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result.len); // rejected by position
    }

    // Case 2: col = 0, captured value IS in constraint values
    // Position check passes, constraint rejects → no event emitted
    {
        const source = "print(";
        const tokens = &[_]Token{
            .{ .kind = .identifier, .start = 0, .end = 5, .line = 1, .col = 0 },
            .{ .kind = .delimiter, .start = 5, .end = 6, .line = 1, .col = 5 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 0), result.len); // rejected by constraint
    }

    // Case 3: col = 0, captured value NOT in constraint values
    // Both position and constraint pass → event emitted
    {
        const source = "myFunc(";
        const tokens = &[_]Token{
            .{ .kind = .identifier, .start = 0, .end = 6, .line = 1, .col = 0 },
            .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
        };
        const result = try parse(.{ .automaton = automaton, .tokens = tokens, .source = source, .patterns = patterns, .vocab = null, .blocks = .{}, .weights = .{}, .resemble = false, .collect_alternatives = false }, alloc);
        try testing.expectEqual(@as(usize, 1), result.len); // both checks pass
        try testing.expectEqualStrings("function", result[0].type_name);
    }
}
