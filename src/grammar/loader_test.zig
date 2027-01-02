const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const json = @import("../output/json.zig");
const minish = @import("minish");
const presetComments = @import("preset_comments_test_helpers.zig").presetComments;
const print_helpers = @import("grammar_print_test_helpers.zig");
const gen = minish.gen;
const helpers = @import("loader_test_helpers.zig");
const EvidenceWeights = grammar_model.EvidenceWeights;
const Grammar = grammar_model.Grammar;
const PositionConstraint = grammar_model.PositionConstraint;
const ConstraintType = grammar_model.ConstraintType;
const Constraint = grammar_model.Constraint;
const SequenceElement = grammar_model.SequenceElement;
const parseGrammar = helpers.parseGrammar;
const matcherTag = helpers.matcherTag;
const expectLoadErrorWith = helpers.expectLoadErrorWith;
const plain_pat = helpers.plain_pat;

test "parseGrammar: full Rust-style grammar" {
    const source =
        \\[language]
        \\name = "rust"
        \\
        \\[keywords]
        \\function = ["fn"]
        \\struct = ["struct"]
        \\import = ["use"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[[patterns]]
        \\type = "struct"
        \\sequence = ["struct", "$name:IDENTIFIER"]
        \\
        \\[blocks]
        \\open = "{"
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input = try print_helpers.inputFromSource(source, arena.allocator());
    const grammar = input.grammar;

    try testing.expectEqualStrings("rust", grammar.language.?);
    try testing.expectEqual(@as(usize, 3), input.keyword_categories.len);
    try testing.expectEqual(@as(usize, 3), grammar.keyword_table.len);
    try testing.expectEqual(@as(usize, 2), grammar.patterns.len);
    try testing.expectEqualStrings("function", grammar.patterns[0].type_name);
    try testing.expectEqual(@as(usize, 3), grammar.patterns[0].sequence.len);
    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].captures.len);
    try testing.expectEqualStrings("name", grammar.patterns[0].captures[0].field_name);
    try testing.expectEqualStrings("{", grammar.blocks.open.?);
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

test "parseGrammar: patterns only (minimal grammar)" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input = try print_helpers.inputFromSource(source, arena.allocator());
    const grammar = input.grammar;

    try testing.expect(grammar.language == null);
    try testing.expectEqual(@as(usize, 0), input.keyword_categories.len);
    try testing.expectEqual(@as(usize, 0), grammar.keyword_table.len);
    try testing.expectEqual(@as(usize, 1), grammar.patterns.len);
    try testing.expectEqualStrings("call", grammar.patterns[0].type_name);
}

test "parseGrammar: capture parsing" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 3), seq.len);
    try testing.expect(seq[0].matcher.kind == .one and seq[0].matcher.kind.one == .keyword);
    try testing.expect(seq[1].matcher.capture != null);
    try testing.expectEqualStrings("name", seq[1].matcher.capture.?.field_name);
    try testing.expectEqual(@as(usize, 1), seq[1].matcher.capture.?.position);
    try testing.expect(seq[2].matcher.kind == .punctuation);
}

test "parseGrammar: identifier_literal parsing" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["Config:IDENTIFIER", "identifier"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 2), seq.len);
    try testing.expect(seq[0].matcher.kind == .one and seq[0].matcher.kind.one == .identifier and seq[0].matcher.text == .exact);
    try testing.expectEqualStrings("Config", seq[0].matcher.text.exact);
    try testing.expect(seq[1].matcher.kind == .one and seq[1].matcher.kind.one == .identifier and seq[1].matcher.text == .any);
}

test "parseGrammar: missing patterns returns error" {
    const source =
        \\[language]
        \\name = "test"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.MissingPatterns, result);
}

test "parseGrammar: empty sequence returns error" {
    const source =
        \\[[patterns]]
        \\type = "bad"
        \\sequence = []
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.EmptyPatternSequence, result);
}

test "parseGrammar: invalid TOML returns error" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar("this is not valid toml [[[", arena.allocator());
    try testing.expectError(error.InvalidToml, result);
}

test "parseGrammar: keyword flattening" {
    const source =
        \\[keywords]
        \\function = ["fn", "def"]
        \\class = ["class", "struct"]
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["fn", "identifier"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 4), grammar.keyword_table.len);
    // All keywords from both categories should be in the flat table
    var found_fn = false;
    var found_def = false;
    var found_class = false;
    var found_struct = false;
    for (grammar.keyword_table) |kw| {
        if (std.mem.eql(u8, kw, "fn")) found_fn = true;
        if (std.mem.eql(u8, kw, "def")) found_def = true;
        if (std.mem.eql(u8, kw, "class")) found_class = true;
        if (std.mem.eql(u8, kw, "struct")) found_struct = true;
    }
    try testing.expect(found_fn);
    try testing.expect(found_def);
    try testing.expect(found_class);
    try testing.expect(found_struct);
}

test "parseGrammar: position = start" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\position = "start"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns.len);
    try testing.expect(grammar.patterns[0].position != null);
    try testing.expectEqual(PositionConstraint.start, grammar.patterns[0].position.?);
}

test "parseGrammar: invalid position value returns error" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\position = "invalid"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidPositionValue, result);
}

test "parseGrammar: pattern with no constraints defaults to empty" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.patterns[0].constraints.len);
}

test "parseGrammar: Phase 2 grammar backward compatibility (no position/constraints)" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expect(grammar.patterns[0].position == null);
    try testing.expectEqual(@as(usize, 0), grammar.patterns[0].constraints.len);
}

test "parseGrammar: depth=0 constraint with field and values" {
    const source =
        \\[[patterns]]
        \\type = "method"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 0
        \\field = "name"
        \\values = ["print", "RegExp"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].constraints.len);
    const c = grammar.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 0), c.depth);
    try testing.expectEqualStrings("name", c.field.?);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("print", c.values[0]);
    try testing.expectEqualStrings("RegExp", c.values[1]);
}

test "parseGrammar: depth=1 constraint (no field)" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun", "="]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].constraints.len);
    const c = grammar.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 1), c.depth);
    try testing.expect(c.field == null);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("fun", c.values[0]);
    try testing.expectEqualStrings("=", c.values[1]);
}

test "parseGrammar: depth=4 constraint (lookback window)" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 4
        \\values = ["-spec", "-type"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.patterns[0].constraints.len);
    const c = grammar.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 4), c.depth);
    try testing.expect(c.field == null);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("-spec", c.values[0]);
    try testing.expectEqualStrings("-type", c.values[1]);
}

test "parseGrammar: multiple constraints on one pattern" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\position = "start"
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 4
        \\values = ["-spec", "-type"]
        \\
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun", "="]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.patterns[0].constraints.len);

    const c0 = grammar.patterns[0].constraints[0];
    try testing.expectEqual(@as(u8, 4), c0.depth);
    try testing.expectEqual(@as(usize, 2), c0.values.len);
    try testing.expectEqualStrings("-spec", c0.values[0]);

    const c1 = grammar.patterns[0].constraints[1];
    try testing.expectEqual(@as(u8, 1), c1.depth);
    try testing.expectEqual(@as(usize, 2), c1.values.len);
    try testing.expectEqualStrings("fun", c1.values[0]);

    // Position should also be parsed
    try testing.expect(grammar.patterns[0].position != null);
    try testing.expectEqual(PositionConstraint.start, grammar.patterns[0].position.?);
}

test "parseGrammar: pattern with no constraints defaults to empty slice" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.patterns[0].constraints.len);
    try testing.expect(grammar.patterns[0].position == null);
}

// --- Formatter: Constraint Serialization Tests ---

test "formatGrammar: depth=0 constraint with field serialized" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .comments = presetComments(),
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "method",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{
                    .{ .field_name = "name", .position = 0 },
                },
                .constraints = &.{
                    .{
                        .type = .not,
                        .depth = 0,
                        .field = "name",
                        .values = &.{ "print", "RegExp" },
                    },
                },
            },
        },
        .blocks = .{},
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = grammar }, alloc);

    // Verify the output contains the constraint section with field
    try testing.expect(std.mem.indexOf(u8, toml_str, "[[patterns.constraints]]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "type = \"not\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 0") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "field = \"name\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "values = [\"print\", \"RegExp\"]") != null);

    // Round-trip: parse back and verify
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 1), parsed.patterns[0].constraints.len);
    const c = parsed.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 0), c.depth);
    try testing.expectEqualStrings("name", c.field.?);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("print", c.values[0]);
    try testing.expectEqualStrings("RegExp", c.values[1]);
}

test "formatGrammar: depth=1 constraint without field serialized" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .comments = presetComments(),
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{
                    .{ .field_name = "name", .position = 0 },
                },
                .constraints = &.{
                    .{
                        .type = .not,
                        .depth = 1,
                        .values = &.{ "fun", "=" },
                    },
                },
            },
        },
        .blocks = .{},
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = grammar }, alloc);

    // Verify the output contains the constraint section without field
    try testing.expect(std.mem.indexOf(u8, toml_str, "[[patterns.constraints]]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "type = \"not\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 1") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "field = ") == null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "values = [\"fun\", \"=\"]") != null);

    // Round-trip: parse back and verify
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 1), parsed.patterns[0].constraints.len);
    const c = parsed.patterns[0].constraints[0];
    try testing.expectEqual(ConstraintType.not, c.type);
    try testing.expectEqual(@as(u8, 1), c.depth);
    try testing.expect(c.field == null);
    try testing.expectEqual(@as(usize, 2), c.values.len);
    try testing.expectEqualStrings("fun", c.values[0]);
    try testing.expectEqualStrings("=", c.values[1]);
}

test "formatGrammar: multiple constraints on one pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .comments = presetComments(),
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{
                    .{ .field_name = "name", .position = 0 },
                },
                .position = .start,
                .constraints = &.{
                    .{
                        .type = .not,
                        .depth = 4,
                        .values = &.{ "-spec", "-type" },
                    },
                    .{
                        .type = .not,
                        .depth = 1,
                        .values = &.{ "fun", "=" },
                    },
                },
            },
        },
        .blocks = .{},
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = grammar }, alloc);

    // Should contain two [[patterns.constraints]] sections
    // Count occurrences
    var count: usize = 0;
    var search_start: usize = 0;
    while (std.mem.indexOfPos(u8, toml_str, search_start, "[[patterns.constraints]]")) |pos| {
        count += 1;
        search_start = pos + 1;
    }
    try testing.expectEqual(@as(usize, 2), count);

    // Verify both depth values appear
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 4") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "depth = 1") != null);

    // Round-trip: parse back and verify
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.patterns[0].constraints.len);
    try testing.expectEqual(@as(u8, 4), parsed.patterns[0].constraints[0].depth);
    try testing.expectEqual(@as(u8, 1), parsed.patterns[0].constraints[1].depth);
    // Position should also survive
    try testing.expect(parsed.patterns[0].position != null);
    try testing.expectEqual(PositionConstraint.start, parsed.patterns[0].position.?);
}

test "formatGrammar: no constraints emits no constraints section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const grammar = Grammar{
        .comments = presetComments(),
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "call",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = grammar }, alloc);

    // Should NOT contain any constraints section
    try testing.expect(std.mem.indexOf(u8, toml_str, "[[patterns.constraints]]") == null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "constraints") == null);

    // Round-trip: parse back and verify empty constraints
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 0), parsed.patterns[0].constraints.len);
}

test "isLiteralWord: exact text over a non-punctuation kind" {
    const keyword = SequenceElement{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } };
    const exact_ident = SequenceElement{ .matcher = .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } } };
    const custom_word = SequenceElement{ .matcher = .{ .kind = .{ .id = 0 }, .text = .{ .exact = "foo" } } };
    const optional_keyword = SequenceElement{ .matcher = keyword.matcher, .is_optional = true };
    const punct = SequenceElement{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } };
    const any_ident = SequenceElement{ .matcher = .{ .kind = .{ .one = .identifier } } };
    const capture = SequenceElement{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 0 } } };
    try testing.expect(grammar_model.isLiteralWord(keyword));
    try testing.expect(grammar_model.isLiteralWord(exact_ident));
    try testing.expect(grammar_model.isLiteralWord(custom_word));
    try testing.expect(grammar_model.isLiteralWord(optional_keyword));
    try testing.expect(!grammar_model.isLiteralWord(punct));
    try testing.expect(!grammar_model.isLiteralWord(any_ident));
    try testing.expect(!grammar_model.isLiteralWord(capture));
}

// --- Property Tests ---

// Feature: phase2-grammar-automaton, Property 1: Grammar TOML round-trip
test "property: grammar TOML round-trip" {
    // Generate a random language name
    const name_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alpha });

    try minish.check(testing.allocator, name_gen, struct {
        fn prop(lang_name: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build a Grammar struct with the random name and a fixed pattern
            const original = Grammar{
                .comments = presetComments(),
                .language = lang_name,
                .keyword_table = &.{"fn"},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                        },
                        .captures = &.{
                            .{ .field_name = "name", .position = 1 },
                        },
                    },
                },
                .blocks = .{ .open = "{", .close = "}" },
            };

            // Round-trip: format → parse
            const input = print_helpers.PrintInput{
                .grammar = original,
                .keyword_categories = &.{.{ .name = "function", .keywords = &.{"fn"} }},
            };
            const toml_str = try print_helpers.formatGrammar(input, alloc);
            const parsed = try print_helpers.inputFromSource(toml_str, alloc);

            // Verify equivalence
            try testing.expectEqualStrings(lang_name, parsed.grammar.language.?);
            try testing.expectEqual(input.keyword_categories.len, parsed.keyword_categories.len);
            try testing.expectEqual(original.keyword_table.len, parsed.grammar.keyword_table.len);
            try testing.expectEqual(original.patterns.len, parsed.grammar.patterns.len);
            try testing.expectEqualStrings("function", parsed.grammar.patterns[0].type_name);
            try testing.expectEqual(original.patterns[0].sequence.len, parsed.grammar.patterns[0].sequence.len);
            try testing.expectEqual(original.patterns[0].captures.len, parsed.grammar.patterns[0].captures.len);
            try testing.expectEqualStrings("{", parsed.grammar.blocks.open.?);
            try testing.expectEqualStrings("}", parsed.grammar.blocks.close.?);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-comment-prefixes, Property 7: Unpaired Block Delimiter Rejection
// **Validates: Requirements 1.5**
test "property: unpaired block delimiter rejection" {
    // Choose which single block key to emit: true = block_open only, false = block_close only.
    const which_gen = comptime gen.boolean();

    try minish.check(testing.allocator, which_gen, struct {
        fn prop(open_only: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            // Minimal [[patterns]] block so parseGrammar does not fail with MissingPatterns.
            try w.writeAll("[[patterns]]\ntype = \"x\"\nsequence = [\"identifier\"]\n\n[comments]\n");
            if (open_only) {
                try w.writeAll("block_open = \"/*\"\n");
            } else {
                try w.writeAll("block_close = \"*/\"\n");
            }
            const source = aw.written();

            try testing.expectError(error.UnpairedBlockDelimiter, parseGrammar(source, alloc));
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 2: Grammar TOML round-trip with position
test "property: grammar TOML round-trip with position" {
    // Generate a random boolean for position (true = .start, false = null)
    const bool_gen = comptime gen.boolean();

    try minish.check(testing.allocator, bool_gen, struct {
        fn prop(has_position: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const original = Grammar{
                .comments = presetComments(),
                .language = "test",
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                            .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "name", .position = 1 } } },
                            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                        },
                        .captures = &.{
                            .{ .field_name = "name", .position = 1 },
                        },
                        .position = if (has_position) .start else null,
                    },
                },
                .blocks = .{},
            };

            // Round-trip: format → parse
            const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify position round-trips
            if (has_position) {
                try testing.expect(parsed.patterns[0].position != null);
                try testing.expectEqual(PositionConstraint.start, parsed.patterns[0].position.?);
            } else {
                try testing.expect(parsed.patterns[0].position == null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 2: Keyword table flattening
test "property: keyword table flattening" {
    // Generate random keyword strings
    const kw_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, kw_gen, struct {
        fn prop(kw: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Build TOML with two categories each containing the random keyword
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            try w.writeAll("[keywords]\ncat_a = [\"");
            try w.writeAll(kw);
            try w.writeAll("\"]\ncat_b = [\"other\"]\n\n[[patterns]]\ntype = \"x\"\nsequence = [\"identifier\"]\n");
            const source = aw.written();

            const grammar = try parseGrammar(source, alloc);

            // Flat table should contain both keywords
            try testing.expectEqual(@as(usize, 2), grammar.keyword_table.len);
            var found_kw = false;
            var found_other = false;
            for (grammar.keyword_table) |k| {
                if (std.mem.eql(u8, k, kw)) found_kw = true;
                if (std.mem.eql(u8, k, "other")) found_other = true;
            }
            try testing.expect(found_kw);
            try testing.expect(found_other);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase2-grammar-automaton, Property 3: Invalid TOML rejection
test "property: invalid TOML rejection" {
    // Generate random strings that are unlikely to be valid TOML with [[patterns]]
    const garbage_gen = gen.string(.{ .min_len = 1, .max_len = 64, .charset = .ascii });

    try minish.check(testing.allocator, garbage_gen, struct {
        fn prop(input: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();

            const result = parseGrammar(input, arena.allocator());
            // Should either fail with InvalidToml or MissingPatterns (valid TOML but no patterns)
            // It should NOT succeed unless the random string happens to be a valid grammar
            if (result) |grammar| {
                // If it somehow parsed, it must at least have patterns
                try testing.expect(grammar.patterns.len > 0);
            } else |err| {
                try testing.expect(err == error.InvalidToml or err == error.MissingPatterns);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Example Grammar File Verification Tests ---

test "example grammar: erlang.toml parses without errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const file = try std.Io.Dir.cwd().openFile(testing.io, "examples/grammars/erlang.toml", .{});
    defer file.close(testing.io);
    var fbuf: [4096]u8 = undefined;
    var file_reader = file.reader(testing.io, &fbuf);
    const source = try file_reader.interface.allocRemaining(alloc, .unlimited);
    const grammar = try parseGrammar(source, alloc);
    try testing.expectEqualStrings("erlang", grammar.language.?);
    try testing.expect(grammar.patterns.len >= 7);
    try testing.expect(grammar.keyword_table.len > 0);
    try testing.expectEqualStrings("begin", grammar.blocks.open.?);
    try testing.expectEqualStrings("end", grammar.blocks.close.?);
    // Verify function pattern has position and constraints
    for (grammar.patterns) |p| {
        if (std.mem.eql(u8, p.type_name, "function")) {
            try testing.expect(p.position != null);
            try testing.expectEqual(PositionConstraint.start, p.position.?);
            // Verify constraints replaced exclude/not_preceded_by
            try testing.expectEqual(@as(usize, 2), p.constraints.len);
            // First constraint: depth=1 preceding token (spec/type lines carry no function event)
            try testing.expectEqual(ConstraintType.not, p.constraints[0].type);
            try testing.expectEqual(@as(u8, 1), p.constraints[0].depth);
            try testing.expect(p.constraints[0].field == null);
            try testing.expectEqual(@as(usize, 2), p.constraints[0].values.len);
            try testing.expectEqualStrings("-spec", p.constraints[0].values[0]);
            try testing.expectEqualStrings("-type", p.constraints[0].values[1]);
            // Second constraint: depth=1 preceding token (replaces not_preceded_by)
            try testing.expectEqual(ConstraintType.not, p.constraints[1].type);
            try testing.expectEqual(@as(u8, 1), p.constraints[1].depth);
            try testing.expect(p.constraints[1].field == null);
            try testing.expectEqual(@as(usize, 2), p.constraints[1].values.len);
            try testing.expectEqualStrings("fun", p.constraints[1].values[0]);
            try testing.expectEqualStrings("=", p.constraints[1].values[1]);
            break;
        }
    }
}

test "example grammar: zig.toml parses without errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const file = try std.Io.Dir.cwd().openFile(testing.io, "examples/grammars/zig.toml", .{});
    defer file.close(testing.io);
    var fbuf: [4096]u8 = undefined;
    var file_reader = file.reader(testing.io, &fbuf);
    const source = try file_reader.interface.allocRemaining(alloc, .unlimited);
    const grammar = try parseGrammar(source, alloc);
    try testing.expectEqualStrings("zig", grammar.language.?);
    try testing.expect(grammar.patterns.len >= 5);
    try testing.expect(grammar.keyword_table.len > 0);
    try testing.expectEqualStrings("{", grammar.blocks.open.?);
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

// --- Bug Condition Exploration Tests (empty-blocks-misleading-error) ---
// Property 1: Empty Block Delimiters Cause Misleading Error
// These tests encode the EXPECTED (correct) behavior.
// They MUST FAIL on unfixed code — failure confirms the bug exists.

// Concrete unit test: both open and close empty
test "bug exploration: both empty block delimiters treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = ""
        \\close = ""
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());

    // Expected: parsing succeeds (no MissingPatterns error)
    const grammar = result catch |err| {
        std.debug.print("COUNTEREXAMPLE: both empty delimiters caused {s}\n", .{@errorName(err)});
        return err;
    };

    // Expected: empty strings become null, not non-null empty slices
    if (grammar.blocks.open) |open| {
        std.debug.print("COUNTEREXAMPLE: blocks.open is non-null with len={d}\n", .{open.len});
        return error.TestUnexpectedResult;
    }
    if (grammar.blocks.close) |close| {
        std.debug.print("COUNTEREXAMPLE: blocks.close is non-null with len={d}\n", .{close.len});
        return error.TestUnexpectedResult;
    }
}

// Concrete unit test: empty open only
test "bug exploration: empty open delimiter treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = ""
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());

    const grammar = result catch |err| {
        std.debug.print("COUNTEREXAMPLE: empty open + non-empty close caused {s}\n", .{@errorName(err)});
        return err;
    };

    // Expected: open = null (was empty string)
    if (grammar.blocks.open) |open| {
        std.debug.print("COUNTEREXAMPLE: blocks.open is non-null with len={d}\n", .{open.len});
        return error.TestUnexpectedResult;
    }

    // Expected: close = "}" (preserved)
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

// Concrete unit test: empty close only
test "bug exploration: empty close delimiter treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = "{"
        \\close = ""
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());

    const grammar = result catch |err| {
        std.debug.print("COUNTEREXAMPLE: non-empty open + empty close caused {s}\n", .{@errorName(err)});
        return err;
    };

    // Expected: open = "{" (preserved)
    try testing.expectEqualStrings("{", grammar.blocks.open.?);

    // Expected: close = null (was empty string)
    if (grammar.blocks.close) |close| {
        std.debug.print("COUNTEREXAMPLE: blocks.close is non-null with len={d}\n", .{close.len});
        return error.TestUnexpectedResult;
    }
}

// Property-based test: empty block delimiters should be treated as absent
test "property: empty block delimiters treated as absent" {
    // Generate a boolean (true = open empty, false = close empty) and a random pattern type
    const pair_gen = comptime gen.tuple2(
        bool,
        []const u8,
        gen.boolean(),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { bool, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const open_empty = vals[0];
            const pattern_type = vals[1];

            // Build TOML with empty delimiter(s) and a valid [[patterns]] section
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            try w.writeAll("[[patterns]]\ntype = \"");
            try w.writeAll(pattern_type);
            try w.writeAll("\"\nsequence = [\"identifier\", \"(\"]\n\n[blocks]\n");

            if (open_empty) {
                try w.writeAll("open = \"\"\nclose = \"}\"\n");
            } else {
                try w.writeAll("open = \"{\"\nclose = \"\"\n");
            }

            const source = aw.written();
            const result = parseGrammar(source, alloc);

            // Expected: parsing succeeds (no MissingPatterns)
            const grammar = result catch |err| {
                std.debug.print("COUNTEREXAMPLE: pattern_type=\"{s}\" open_empty={} caused {s}\n", .{ pattern_type, open_empty, @errorName(err) });
                return err;
            };

            // Expected: empty delimiter becomes null
            if (open_empty) {
                if (grammar.blocks.open) |open| {
                    std.debug.print("COUNTEREXAMPLE: open_empty=true but blocks.open is non-null len={d}\n", .{open.len});
                    return error.TestUnexpectedResult;
                }
                // Non-empty delimiter preserved
                try testing.expectEqualStrings("}", grammar.blocks.close.?);
            } else {
                if (grammar.blocks.close) |close| {
                    std.debug.print("COUNTEREXAMPLE: close_empty=true but blocks.close is non-null len={d}\n", .{close.len});
                    return error.TestUnexpectedResult;
                }
                // Non-empty delimiter preserved
                try testing.expectEqualStrings("{", grammar.blocks.open.?);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Preservation Property Tests (empty-blocks-misleading-error) ---
// Property 2: Non-Empty Delimiter Behavior Unchanged
// These tests capture baseline behavior on UNFIXED code for non-buggy inputs.
// They MUST PASS on both unfixed and fixed code.

// Concrete preservation test: non-empty delimiters preserved
test "preservation: non-empty delimiters preserved correctly" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = "{"
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqualStrings("{", grammar.blocks.open.?);
    try testing.expectEqualStrings("}", grammar.blocks.close.?);
}

// Concrete preservation test: multi-char delimiters preserved
test "preservation: multi-char delimiters preserved correctly" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\
        \\[blocks]
        \\open = "begin"
        \\close = "end"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqualStrings("begin", grammar.blocks.open.?);
    try testing.expectEqualStrings("end", grammar.blocks.close.?);
}

// Concrete preservation test: no [blocks] section → null defaults
test "preservation: no blocks section returns null defaults" {
    const source =
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["identifier", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expect(grammar.blocks.open == null);
    try testing.expect(grammar.blocks.close == null);
}

// Concrete preservation test: missing [[patterns]] still returns error
test "preservation: missing patterns still returns MissingPatterns" {
    const source =
        \\[language]
        \\name = "test"
        \\
        \\[blocks]
        \\open = "{"
        \\close = "}"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.MissingPatterns, result);
}

// Keys the schema no longer names are ignored, whatever their value.
test "unknown keys: blocks indentation and weights block load and have no effect" {
    const extras = [_][]const u8{
        "[blocks]\nindentation = true\n",
        "[blocks]\nindentation = 1\n",
        "[weights]\nblock = 0.9\n",
        "[weights]\nblock = -0.5\n",
        "[weights]\nblock = \"x\"\n",
    };
    for (extras) |extra| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const source = try std.fmt.allocPrint(arena.allocator(), "[[patterns]]\ntype = \"function\"\nsequence = [\"def\", \"$name:IDENTIFIER\", \"(\"]\n\n{s}", .{extra});
        const grammar = try parseGrammar(source, arena.allocator());
        try testing.expect(grammar.blocks.open == null);
        try testing.expect(grammar.blocks.close == null);
        try testing.expectEqual(EvidenceWeights{}, grammar.weights);
    }
}

// Property-based test: non-empty delimiters are always preserved
test "property: non-empty block delimiters preserved" {
    // Generate random non-empty delimiter strings (alpha, len 1-8)
    const pair_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const open_delim = vals[0];
            const close_delim = vals[1];

            // Build TOML with non-empty delimiters and a valid [[patterns]] section
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            try w.writeAll("[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\"]\n\n[blocks]\nopen = \"");
            try w.writeAll(open_delim);
            try w.writeAll("\"\nclose = \"");
            try w.writeAll(close_delim);
            try w.writeAll("\"\n");

            const source = aw.written();
            const grammar = try parseGrammar(source, alloc);

            // Non-empty delimiters must be preserved exactly
            try testing.expectEqualStrings(open_delim, grammar.blocks.open.?);
            try testing.expectEqualStrings(close_delim, grammar.blocks.close.?);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 2: Optional Element Tests ---

// Feature: probabilistic-confidence-scoring, Property 4: Optional element parsing round-trip
// **Validates: Requirements 2.1, 2.5, 2.6**
test "property: optional element parsing round-trip" {
    // Generate a random boolean for is_optional and a random matcher type (0-3)
    // 0 = keyword_literal, 1 = symbol_literal, 2 = identifier, 3 = identifier_literal
    const pair_gen = comptime gen.tuple2(
        bool,
        u8,
        gen.boolean(),
        gen.intRange(u8, 0, 3),
    );

    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { bool, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const is_optional = vals[0];
            const matcher_type = vals[1];

            // Build a Grammar with a single pattern containing one element
            const elem: SequenceElement = switch (matcher_type) {
                0 => .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } }, .is_optional = is_optional },
                1 => .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = is_optional },
                2 => .{ .matcher = .{ .kind = .{ .one = .identifier } }, .is_optional = is_optional },
                3 => .{ .matcher = .{ .kind = .{ .one = .identifier }, .text = .{ .exact = "Config" } }, .is_optional = is_optional },
                else => unreachable,
            };

            // We need at least one required element for a valid pattern,
            // so add a required keyword before the test element
            const original = Grammar{
                .comments = presetComments(),
                .language = "test",
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "test_pattern",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "def" } } },
                            elem,
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
            };

            // Round-trip: format → parse
            const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify the second element's is_optional flag is preserved
            try testing.expectEqual(@as(usize, 1), parsed.patterns.len);
            try testing.expectEqual(@as(usize, 2), parsed.patterns[0].sequence.len);

            const parsed_elem = parsed.patterns[0].sequence[1];
            try testing.expectEqual(is_optional, parsed_elem.is_optional);

            // Verify the matcher type is preserved
            const orig_tag: u8 = matcherTag(elem.matcher);
            const parsed_tag: u8 = matcherTag(parsed_elem.matcher);
            try testing.expectEqual(orig_tag, parsed_tag);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 2: Optional Element Unit Tests (loader) ---

test "parseGrammar: optional symbol_literal with ? suffix" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "{?"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 3), seq.len);
    // "{?" → symbol_literal "{" with is_optional = true
    try testing.expect(seq[2].matcher.kind == .punctuation);
    try testing.expectEqualStrings("{", seq[2].matcher.text.exact);
    try testing.expect(seq[2].is_optional);
    // First two elements should NOT be optional
    try testing.expect(!seq[0].is_optional);
    try testing.expect(!seq[1].is_optional);
}

test "parseGrammar: optional keyword_literal with ? suffix" {
    const source =
        \\[[patterns]]
        \\type = "test"
        \\sequence = ["fn?", "identifier"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 2), seq.len);
    // "fn?" → keyword_literal "fn" with is_optional = true
    try testing.expect(seq[0].matcher.kind == .one and seq[0].matcher.kind.one == .keyword);
    try testing.expectEqualStrings("fn", seq[0].matcher.text.exact);
    try testing.expect(seq[0].is_optional);
    // "identifier" → identifier with is_optional = false
    try testing.expect(seq[1].matcher.kind == .one and seq[1].matcher.kind.one == .identifier);
    try testing.expect(!seq[1].is_optional);
}

test "parseGrammar: optional identifier with ? suffix" {
    const source =
        \\[[patterns]]
        \\type = "test"
        \\sequence = ["fn", "identifier?"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 2), seq.len);
    // "identifier?" → identifier with is_optional = true
    try testing.expect(seq[1].matcher.kind == .one and seq[1].matcher.kind.one == .identifier);
    try testing.expect(seq[1].is_optional);
}

test "formatGrammar: round-trip preserves optional elements" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                    .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "{" } }, .is_optional = true },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .comments = presetComments(),
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectEqual(@as(usize, 3), parsed.patterns[0].sequence.len);
    try testing.expect(!parsed.patterns[0].sequence[0].is_optional);
    try testing.expect(!parsed.patterns[0].sequence[1].is_optional);
    try testing.expect(parsed.patterns[0].sequence[2].is_optional);
    try testing.expect(parsed.patterns[0].sequence[2].matcher.kind == .punctuation);
    try testing.expectEqualStrings("{", parsed.patterns[0].sequence[2].matcher.text.exact);
}

// --- Phase 5: Configurable Weights Property Tests ---

// Feature: probabilistic-confidence-scoring, Property 9: Weight parsing with defaults
// **Validates: Requirements 5.1, 5.2, 5.3**
test "property: weight parsing with defaults" {
    // Generate a random bitmask (0-31) to select which weight keys to include,
    // and random percentage values (0-100) for each key.
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, 15),
        gen.intRange(u8, 0, 100),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const bitmask = vals[0];
            const pct = vals[1];
            const weight_val: f32 = @as(f32, @floatFromInt(pct)) / 100.0;

            const keys = [_][]const u8{ "keyword", "identifier", "symbol", "relaxed_keyword" };
            const defaults = [_]f32{ 0.5, 0.2, 0.2, 0.1 };

            // Build TOML with a [weights] section containing only selected keys
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            try w.writeAll("[[patterns]]\ntype = \"test\"\nsequence = [\"identifier\", \"(\"]\n\n");

            var has_any = false;
            for (0..4) |i| {
                if (bitmask & (@as(u8, 1) << @intCast(i)) != 0) {
                    if (!has_any) {
                        try w.writeAll("[weights]\n");
                        has_any = true;
                    }
                    try w.print("{s} = {d:.2}\n", .{ keys[i], weight_val });
                }
            }

            const source = aw.written();
            const grammar = try parseGrammar(source, alloc);

            // Verify: specified keys have custom values, omitted keys have defaults
            const parsed_vals = [_]f32{
                grammar.weights.keyword,
                grammar.weights.identifier,
                grammar.weights.symbol,
                grammar.weights.relaxed_keyword,
            };

            for (0..4) |i| {
                if (bitmask & (@as(u8, 1) << @intCast(i)) != 0) {
                    // Specified key: should have custom value
                    try testing.expectApproxEqAbs(weight_val, parsed_vals[i], 0.01);
                } else {
                    // Omitted key: should have default value
                    try testing.expectApproxEqAbs(defaults[i], parsed_vals[i], 0.001);
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 10: Negative weight rejection
// **Validates: Requirements 5.5**
test "property: negative weight rejection" {
    // Generate a random key index (0-3) and a random negative percentage (1-100)
    const tuple_gen = comptime gen.tuple2(
        u8,
        u8,
        gen.intRange(u8, 0, 3),
        gen.intRange(u8, 1, 100),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const key_idx = vals[0];
            const pct = vals[1];
            const neg_val: f32 = -@as(f32, @floatFromInt(pct)) / 100.0;

            const keys = [_][]const u8{ "keyword", "identifier", "symbol", "relaxed_keyword" };

            // Build TOML with a negative weight value
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;
            try w.writeAll("[[patterns]]\ntype = \"test\"\nsequence = [\"identifier\", \"(\"]\n\n[weights]\n");
            try w.print("{s} = {d:.2}\n", .{ keys[key_idx], neg_val });

            const source = aw.written();
            const result = parseGrammar(source, alloc);
            try testing.expectError(error.InvalidWeightValue, result);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: probabilistic-confidence-scoring, Property 11: Grammar TOML round-trip with weights
// **Validates: Requirements 5.6**
test "property: grammar TOML round-trip with weights" {
    // Generate random percentage values (0-100) for the weight keys
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        u8,
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 0, 100),
        gen.intRange(u8, 0, 100),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Use the 3 generated values to derive 4 weight values
            const w_keyword: f32 = @as(f32, @floatFromInt(vals[0])) / 100.0;
            const w_identifier: f32 = @as(f32, @floatFromInt(vals[1])) / 100.0;
            const w_symbol: f32 = @as(f32, @floatFromInt(vals[2])) / 100.0;
            // Derive relaxed_keyword from a combination
            const w_relaxed: f32 = @as(f32, @floatFromInt((vals[1] +% vals[2]) % 101)) / 100.0;

            const original = Grammar{
                .language = "test",
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                            .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                            .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = "(" } } },
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
                .weights = .{
                    .keyword = w_keyword,
                    .identifier = w_identifier,
                    .symbol = w_symbol,
                    .relaxed_keyword = w_relaxed,
                },
                .comments = presetComments(),
            };

            // Round-trip: format → parse
            const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Verify weight values are preserved
            try testing.expectApproxEqAbs(w_keyword, parsed.weights.keyword, 0.01);
            try testing.expectApproxEqAbs(w_identifier, parsed.weights.identifier, 0.01);
            try testing.expectApproxEqAbs(w_symbol, parsed.weights.symbol, 0.01);
            try testing.expectApproxEqAbs(w_relaxed, parsed.weights.relaxed_keyword, 0.01);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 5: Configurable Weights Unit Tests (loader) ---

test "parseGrammar: partial weight spec uses defaults for omitted keys" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[weights]
        \\keyword = 0.6
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    // keyword overridden
    try testing.expectApproxEqAbs(@as(f32, 0.6), grammar.weights.keyword, 0.001);
    // others use defaults
    try testing.expectApproxEqAbs(@as(f32, 0.2), grammar.weights.identifier, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.2), grammar.weights.symbol, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.1), grammar.weights.relaxed_keyword, 0.001);
}

test "parseGrammar: negative weight returns InvalidWeightValue" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[weights]
        \\keyword = -0.5
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidWeightValue, result);
}

test "parseGrammar: round-trip with all weight fields" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "function",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                    .{ .matcher = .{ .kind = .{ .one = .identifier } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{
            .keyword = 0.7,
            .identifier = 0.3,
            .symbol = 0.15,
            .relaxed_keyword = 0.05,
        },
        .comments = presetComments(),
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectApproxEqAbs(@as(f32, 0.7), parsed.weights.keyword, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.3), parsed.weights.identifier, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.15), parsed.weights.symbol, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.05), parsed.weights.relaxed_keyword, 0.01);
}

test "parseGrammar: omitted weights section uses all defaults" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const defaults = EvidenceWeights{};
    try testing.expectApproxEqAbs(defaults.keyword, grammar.weights.keyword, 0.001);
    try testing.expectApproxEqAbs(defaults.identifier, grammar.weights.identifier, 0.001);
    try testing.expectApproxEqAbs(defaults.symbol, grammar.weights.symbol, 0.001);
    try testing.expectApproxEqAbs(defaults.relaxed_keyword, grammar.weights.relaxed_keyword, 0.001);
}

test "parseGrammar: exclude field returns DeprecatedField error" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\exclude = ["-spec"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.DeprecatedField, result);
}

test "parseGrammar: not_preceded_by field returns DeprecatedField error" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["$name:IDENTIFIER", "("]
        \\not_preceded_by = ["fun"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.DeprecatedField, result);
}

// Feature: unified-constraint-system, Property 2: Invalid constraint configuration rejection
// **Validates: Requirements 1.3, 1.4, 1.6, 1.7**
test "property: invalid constraint configuration rejection" {
    // Generate a case selector (0-3) and random strings for type/field names
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        u8,
        gen.intRange(u8, 0, 3),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.intRange(u8, 1, 10),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const case = vals[0];
            const rand_str = vals[1];
            const rand_depth = vals[2];

            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            // Common pattern prefix
            try w.writeAll(
                \\[[patterns]]
                \\type = "function"
                \\sequence = ["$name:IDENTIFIER", "("]
                \\
                \\[[patterns.constraints]]
                \\
            );

            switch (case) {
                0 => {
                    // Case 1: type is a random non-"not" string → InvalidConstraintType
                    // Ensure the random string is not "not"
                    const type_str = if (std.mem.eql(u8, rand_str, "not")) "invalid" else rand_str;
                    try w.writeAll("type = \"");
                    try w.writeAll(type_str);
                    try w.writeAll("\"\ndepth = 1\nvalues = [\"x\"]\n");

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintType, result);
                },
                1 => {
                    // Case 2: depth=0 with no field → InvalidConstraintDepth
                    try w.writeAll("type = \"not\"\ndepth = 0\nvalues = [\"x\"]\n");

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintDepth, result);
                },
                2 => {
                    // Case 3: depth>0 with a field present → InvalidConstraintField
                    try w.print("type = \"not\"\ndepth = {d}\nfield = \"{s}\"\nvalues = [\"x\"]\n", .{ rand_depth, rand_str });

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintField, result);
                },
                3 => {
                    // Case 4: values is empty array → InvalidConstraintValues
                    try w.writeAll("type = \"not\"\ndepth = 1\nvalues = []\n");

                    const source = aw.written();
                    const result = parseGrammar(source, alloc);
                    try testing.expectError(error.InvalidConstraintValues, result);
                },
                else => unreachable,
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: unified-constraint-system, Property 1: Grammar TOML round-trip with constraints
// **Validates: Requirements 1.1, 1.2, 1.5, 7.1, 7.2, 7.3, 7.4, 10.3, 10.4**
test "property: grammar TOML round-trip with constraints" {
    // Generate depth (0-8), a random alphanumeric string (for field name and values),
    // and num_values (1-3)
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        u8,
        gen.intRange(u8, 0, 8),
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alphanumeric }),
        gen.intRange(u8, 1, 3),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const depth = vals[0];
            const rand_str = vals[1];
            const num_values = vals[2];

            // Build TOML source with a pattern containing a constraint
            var aw: std.Io.Writer.Allocating = .init(alloc);
            const w = &aw.writer;

            try w.writeAll(
                \\[[patterns]]
                \\type = "method"
                \\sequence = ["$name:IDENTIFIER", "("]
                \\
                \\[[patterns.constraints]]
                \\type = "not"
                \\
            );

            try w.print("depth = {d}\n", .{depth});

            // For depth=0, include a field key; for depth>0, omit it
            if (depth == 0) {
                try w.writeAll("field = \"");
                try w.writeAll(rand_str);
                try w.writeAll("\"\n");
            }

            // Build values array with num_values entries derived from rand_str
            try w.writeAll("values = [");
            for (0..num_values) |i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try w.writeAll(rand_str);
                try w.print("{d}", .{i});
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");

            const source = aw.written();

            // Step 1: Parse the TOML source
            const grammar1 = try parseGrammar(source, alloc);

            // Step 2: Format back to TOML
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);

            // Step 3: Parse the formatted output
            const grammar2 = try parseGrammar(formatted, alloc);

            // Step 4: Verify constraints match
            try testing.expectEqual(@as(usize, 1), grammar1.patterns.len);
            try testing.expectEqual(@as(usize, 1), grammar2.patterns.len);

            const c1 = grammar1.patterns[0].constraints;
            const c2 = grammar2.patterns[0].constraints;

            try testing.expectEqual(c1.len, c2.len);
            try testing.expectEqual(@as(usize, 1), c1.len);

            // Verify constraint type
            try testing.expectEqual(c1[0].type, c2[0].type);
            try testing.expectEqual(ConstraintType.not, c2[0].type);

            // Verify depth
            try testing.expectEqual(c1[0].depth, c2[0].depth);
            try testing.expectEqual(depth, c2[0].depth);

            // Verify field
            if (depth == 0) {
                try testing.expect(c1[0].field != null);
                try testing.expect(c2[0].field != null);
                try testing.expectEqualStrings(c1[0].field.?, c2[0].field.?);
                try testing.expectEqualStrings(rand_str, c2[0].field.?);
            } else {
                try testing.expect(c1[0].field == null);
                try testing.expect(c2[0].field == null);
            }

            // Verify values
            try testing.expectEqual(c1[0].values.len, c2[0].values.len);
            try testing.expectEqual(@as(usize, num_values), c2[0].values.len);
            for (c1[0].values, c2[0].values) |v1, v2| {
                try testing.expectEqualStrings(v1, v2);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 6: Configurable Comment Prefixes Unit Tests ---

test "parseGrammar: [language] extensions parses into Grammar.extensions" {
    const source =
        \\[language]
        \\name = "erlang"
        \\extensions = [".erl", ".escript"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.extensions.len);
    try testing.expectEqualStrings(".erl", grammar.extensions[0]);
    try testing.expectEqualStrings(".escript", grammar.extensions[1]);
}

test "parseGrammar: absent or empty extensions yield empty slice" {
    // No [language] table at all.
    const no_language =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    // [language] present, extensions key absent.
    const no_key =
        \\[language]
        \\name = "x"
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    // Explicit empty array.
    const empty_array =
        \\[language]
        \\name = "x"
        \\extensions = []
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g1 = try parseGrammar(no_language, arena.allocator());
    const g2 = try parseGrammar(no_key, arena.allocator());
    const g3 = try parseGrammar(empty_array, arena.allocator());
    try testing.expectEqual(@as(usize, 0), g1.extensions.len);
    try testing.expectEqual(@as(usize, 0), g2.extensions.len);
    try testing.expectEqual(@as(usize, 0), g3.extensions.len);
}

test "parseGrammar: invalid extensions return InvalidExtensionsList" {
    const non_array =
        \\[language]
        \\name = "x"
        \\extensions = ".erl"
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    const non_string =
        \\[language]
        \\name = "x"
        \\extensions = [123]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;
    const empty_string =
        \\[language]
        \\name = "x"
        \\extensions = [""]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidExtensionsList, parseGrammar(non_array, arena.allocator()));
    try testing.expectError(error.InvalidExtensionsList, parseGrammar(non_string, arena.allocator()));
    try testing.expectError(error.InvalidExtensionsList, parseGrammar(empty_string, arena.allocator()));
}

test "formatGrammar: emits extensions under [language] and round-trips" {
    const source =
        \\[language]
        \\name = "erlang"
        \\extensions = [".erl", ".escript"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input = try print_helpers.inputFromSource(source, arena.allocator());
    const formatted = try print_helpers.formatGrammar(input, arena.allocator());
    try testing.expect(std.mem.indexOf(u8, formatted, "extensions = [\".erl\", \".escript\"]") != null);
    const reparsed = try parseGrammar(formatted, arena.allocator());
    try testing.expectEqual(@as(usize, 2), reparsed.extensions.len);
    try testing.expectEqualStrings(".erl", reparsed.extensions[0]);
    try testing.expectEqualStrings(".escript", reparsed.extensions[1]);
}

test "parseGrammar: [language] name loads as the language association" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar("[language]\nname = \"python\"\nextensions = [\".py\"]\n\n" ++ plain_pat, arena.allocator());
    try testing.expectEqualStrings("python", g.language.?);
}

test "parseGrammar: absent table and absent key record no association" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const no_table = try parseGrammar(plain_pat, arena.allocator());
    try testing.expect(no_table.language == null);
    const no_key = try parseGrammar("[language]\nextensions = [\".py\"]\n\n" ++ plain_pat, arena.allocator());
    try testing.expect(no_key.language == null);
}

test "parseGrammar: an empty name returns EmptyLanguageName" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try testing.expectError(
        error.EmptyLanguageName,
        parseGrammar("[language]\nname = \"\"\n\n" ++ plain_pat, arena.allocator()),
    );
}

test "parseGrammar: a whitespace-only name returns EmptyLanguageName" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try testing.expectError(
        error.EmptyLanguageName,
        parseGrammar("[language]\nname = \"  \\t\"\n\n" ++ plain_pat, arena.allocator()),
    );
}

test "parseGrammar: [language] role = prose marks a prose detector" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar("[language]\nrole = \"prose\"\n\n" ++ plain_pat, arena.allocator());
    try testing.expect(g.prose_role);
    try testing.expect(g.language == null);
}

test "parseGrammar: any role other than prose is InvalidLanguageRole" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try testing.expectError(
        error.InvalidLanguageRole,
        parseGrammar("[language]\nrole = \"code\"\n\n" ++ plain_pat, arena.allocator()),
    );
}

test "formatGrammar: emits the prose role and round-trips it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource("[language]\nname = \"md\"\nrole = \"prose\"\n\n" ++ plain_pat, a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "role = \"prose\"") != null);
    const back = try parseGrammar(text, a);
    try testing.expect(back.prose_role);
    try testing.expectEqualStrings("md", back.language.?);
}

// Feature: language-association, Property 1: Association round trip
test "property: association round trip" {
    const t = gen.string(.{ .min_len = 1, .max_len = 12, .charset = .custom, .custom_chars = "a\"\\\n\t" });
    try minish.check(std.testing.allocator, t, struct {
        fn prop(name: []const u8) !void {
            // A whitespace-only name is an error (own test); the round trip covers valid names.
            if (std.mem.trim(u8, name, " \t\r\n").len == 0) return;
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const allocator = arena.allocator();
            var src: std.ArrayList(u8) = .empty;
            defer src.deinit(allocator);
            try src.appendSlice(allocator, "[language]\nname = ");
            var quoted: std.Io.Writer.Allocating = .init(allocator);
            defer quoted.deinit();
            try json.writeJsonString(&quoted.writer, name);
            try src.appendSlice(allocator, quoted.written());
            try src.appendSlice(allocator, "\n\n" ++ plain_pat);
            const g = try parseGrammar(src.items, allocator);
            try testing.expectEqualStrings(name, g.language.?);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(src.items, allocator), allocator);
            const again = try parseGrammar(formatted, allocator);
            try testing.expectEqualStrings(name, again.language.?);
        }
    }.prop, .{ .num_runs = 100 });
}

test "parseGrammar: a non-ASCII association round trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "[language]\nname = \"é\"\n\n" ++ plain_pat;
    const g = try parseGrammar(source, arena.allocator());
    try testing.expectEqualStrings("é", g.language.?);
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, arena.allocator()), arena.allocator());
    const again = try parseGrammar(formatted, arena.allocator());
    try testing.expectEqualStrings("é", again.language.?);
}

test "parseGrammar: min_confidence absent gives null" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const grammar = try parseGrammar(
        \\[keywords]
        \\k = ["a"]
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["a"]
    , allocator);
    try testing.expectEqual(@as(?f32, null), grammar.min_confidence);
}

test "parseGrammar: min_confidence accepts boundary values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    {
        const grammar = try parseGrammar(
            \\[keywords]
            \\k = ["a"]
            \\[weights]
            \\min_confidence = 0
            \\[[patterns]]
            \\type = "x"
            \\sequence = ["a"]
        , allocator);
        try testing.expectEqual(@as(?f32, 0.0), grammar.min_confidence);
    }
    {
        const grammar = try parseGrammar(
            \\[keywords]
            \\k = ["a"]
            \\[weights]
            \\min_confidence = 1
            \\[[patterns]]
            \\type = "x"
            \\sequence = ["a"]
        , allocator);
        try testing.expectEqual(@as(?f32, 1.0), grammar.min_confidence);
    }
}

test "parseGrammar: min_confidence rejects out of range and non-number" {
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nmin_confidence = -0.1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nmin_confidence = 1.5\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nmin_confidence = \"high\"\n\n", plain_pat, "");
}
