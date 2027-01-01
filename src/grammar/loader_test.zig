const std = @import("std");
const testing = std.testing;
const json = @import("../output/json.zig");
const loader = @import("loader.zig");
const print_helpers = @import("grammar_print_test_helpers.zig");

const Diagnostic = loader.Diagnostic;
const EvidenceWeights = loader.EvidenceWeights;
const Grammar = loader.Grammar;
const PositionConstraint = loader.PositionConstraint;
const ConstraintType = loader.ConstraintType;
const Constraint = loader.Constraint;
const SequenceElement = loader.SequenceElement;
const Pattern = loader.Pattern;
const KindRef = loader.KindRef;
const TextConstraint = loader.TextConstraint;
const ComposableMatcher = loader.ComposableMatcher;
const Capture = loader.Capture;
const CountSpec = loader.CountSpec;
const ExtentMode = loader.ExtentMode;
const ExtentSpec = loader.ExtentSpec;
const BlockConfig = loader.BlockConfig;
const CommentConfig = loader.CommentConfig;

const presetComments = @import("preset_comments_test_helpers.zig").presetComments;
const GrammarError = loader.GrammarError;
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const parseGrammarDiag = loader.parseGrammarDiag;
const set_helpers = @import("token_parts_test_helpers.zig");

/// A compiled spec and its ASCII members as a byte class (a test view; the
/// code-point set itself is `set`).
const CompiledSet = struct {
    set: token_parts.CodePointSet,
    ascii: token_parts.CharClass,
    ranges: []const token_parts.CpRange,

    fn contains(self: CompiledSet, cp: u21) bool {
        return self.set.contains(cp);
    }
};

/// The ranges live as long as the test process (a few bytes per call), so a
/// test that passes `testing.allocator` has nothing to free.
fn compileCharSet(_: std.mem.Allocator, spec: []const u8) !CompiledSet {
    const set = try token_parts.compileCharSet(std.heap.page_allocator, spec);
    return .{ .set = set, .ascii = set_helpers.asciiView(set), .ranges = set.ranges };
}
const parseSequenceElementK = loader.parseSequenceElementK;
const token_parts = @import("token_parts.zig");
const token_vocab = @import("token_vocab.zig");
const empty_vocab: token_vocab.Vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} };

/// The Preset's vocabulary: the one that decides which quoted literals are punctuation.
fn presetVocab(a: std.mem.Allocator) !token_vocab.Vocabulary {
    var diag: Diagnostic = .{};
    return @import("preset_comments_test_helpers.zig").presetVocabulary(a, &diag);
}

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
    try testing.expect(loader.isLiteralWord(keyword));
    try testing.expect(loader.isLiteralWord(exact_ident));
    try testing.expect(loader.isLiteralWord(custom_word));
    try testing.expect(loader.isLiteralWord(optional_keyword));
    try testing.expect(!loader.isLiteralWord(punct));
    try testing.expect(!loader.isLiteralWord(any_ident));
    try testing.expect(!loader.isLiteralWord(capture));
}

// --- Property Tests ---

const minish = @import("minish");
const gen = minish.gen;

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

// Feature: configurable-comment-prefixes, Property 1: Comment Config Round-Trip
// **Validates: Requirements 6.4**
test "property: comment config round-trip" {
    // Generate a random valid CommentConfig: prefix count seed, per-prefix length seed,
    // and whether block delimiters are present. Map seeds into valid ranges inside the body.
    const cfg_gen = comptime gen.tuple3(u8, u8, bool, gen.intRange(u8, 0, 255), gen.intRange(u8, 0, 255), gen.boolean());

    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u8, u8, bool }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // 0-16 prefixes
            const count: usize = @as(usize, vals[0]) % 17;
            // per-prefix length 1-8
            const prefix_len: usize = @as(usize, vals[1]) % 8 + 1;
            const has_block: bool = vals[2];

            // An all-empty config (no prefixes AND no block delimiters) is intentionally
            // serialized as NO [comments] section, which parses back as presetComments()
            // (documented behavior). That case is not a faithful round-trip of the empty config,
            // so skip it here — it is covered by the dedicated formatGrammar unit test.
            if (count == 0 and !has_block) return;

            // Build arena-allocated ASCII prefixes. Avoid `"` and `\` so escaping is not
            // under test here (a separate unit test already covers escaping).
            const prefixes = try alloc.alloc([]const u8, count);
            for (prefixes, 0..) |*p, i| {
                const buf = try alloc.alloc(u8, prefix_len);
                for (buf) |*ch| {
                    // Deterministic printable ASCII letters based on index
                    ch.* = 'a' + @as(u8, @intCast(i % 26));
                }
                p.* = buf;
            }

            const cfg = CommentConfig{
                .line_prefixes = prefixes,
                .kinds = &.{},
                .block_open = if (has_block) "/*" else null,
                .block_close = if (has_block) "*/" else null,
            };

            // Assemble a minimal Grammar (one pattern, required) carrying the config.
            const original = Grammar{
                .language = "test",
                .keyword_table = &.{},
                .patterns = &.{
                    .{
                        .type_name = "function",
                        .sequence = &.{
                            .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                        },
                        .captures = &.{},
                    },
                },
                .blocks = .{},
                .weights = .{},
                .comments = cfg,
            };

            const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
            const parsed = try parseGrammar(toml_str, alloc);

            // Line prefixes round-trip exactly.
            try testing.expectEqual(cfg.line_prefixes.len, parsed.comments.line_prefixes.len);
            for (cfg.line_prefixes, 0..) |p, i| {
                try testing.expectEqualStrings(p, parsed.comments.line_prefixes[i]);
            }

            // Block delimiters: both null or both equal.
            if (cfg.block_open) |open| {
                try testing.expect(parsed.comments.block_open != null);
                try testing.expectEqualStrings(open, parsed.comments.block_open.?);
                try testing.expectEqualStrings(cfg.block_close.?, parsed.comments.block_close.?);
            } else {
                try testing.expect(parsed.comments.block_open == null);
                try testing.expect(parsed.comments.block_close == null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: round-trip with comment kinds (doc-comments D13)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    for ([_][]const u8{
        "[comments]\nline = [\"//\", \"////\"]\n\n[comments.kinds]\ndoc = [\"///\", \"//>\"]\nmodule_doc = [\"//!\"]\n\n",
        "[comments.kinds]\nhash = [\"##\"]\n\n",
    }) |head| {
        const src = try std.fmt.allocPrint(alloc, "{s}[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\n", .{head});
        const g = try parseGrammar(src, alloc);
        const printed = try print_helpers.formatGrammar(.{ .grammar = g }, alloc);
        const back = try parseGrammar(printed, alloc);
        try testing.expectEqual(g.comments.line_prefixes.len, back.comments.line_prefixes.len);
        for (g.comments.line_prefixes, back.comments.line_prefixes) |x, y| try testing.expectEqualStrings(x, y);
        try testing.expectEqual(g.comments.kinds.len, back.comments.kinds.len);
        for (g.comments.kinds, back.comments.kinds) |x, y| {
            try testing.expectEqualStrings(x.name, y.name);
            try testing.expectEqual(x.prefixes.len, y.prefixes.len);
            for (x.prefixes, y.prefixes) |p, q| try testing.expectEqualStrings(p, q);
        }
    }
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

test "parseGrammar: valid line array with single prefix" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["%"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 1), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("%", grammar.comments.line_prefixes[0]);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: valid line array with multiple prefixes" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "#", "--"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 3), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("--", grammar.comments.line_prefixes[2]);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: valid block_open/block_close pair" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "/*"
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.comments.line_prefixes.len); // no line key -> empty
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);
}

test "parseGrammar: missing [comments] section produces default config" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    const default = presetComments();
    try testing.expectEqual(default.line_prefixes.len, grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);
}

test "parseGrammar: empty line array produces empty prefixes" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = []
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 0), grammar.comments.line_prefixes.len);
    try testing.expect(grammar.comments.block_open == null);
    try testing.expect(grammar.comments.block_close == null);
}

test "parseGrammar: empty string entries treated as absent" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "", "#"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 2), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    // Empty string should be skipped, not included
    try testing.expect(!std.mem.eql(u8, "", grammar.comments.line_prefixes[0]));
    try testing.expect(!std.mem.eql(u8, "", grammar.comments.line_prefixes[1]));
}

test "parseGrammar: UnpairedBlockDelimiter when only block_open present" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "/*"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.UnpairedBlockDelimiter, result);
}

test "parseGrammar: UnpairedBlockDelimiter when only block_close present" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.UnpairedBlockDelimiter, result);
}

test "parseGrammar: CommentPrefixTooLong for prefix > 8 chars" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["//", "123456789"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.CommentPrefixTooLong, result);
}

test "parseGrammar: TooManyLinePrefixes for > 16 entries" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.TooManyLinePrefixes, result);
}

test "parseGrammar: BlockDelimiterTooLong for delimiter > 8 chars" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = "123456789"
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.BlockDelimiterTooLong, result);
}

test "parseGrammar: multi-character prefixes accepted" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = ["--", "%%", "<!--"]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());

    try testing.expectEqual(@as(usize, 3), grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("--", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("%%", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("<!--", grammar.comments.line_prefixes[2]);
}

test "parseGrammar: invalid line type returns InvalidCommentLineType" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\line = 123
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidCommentLineType, result);
}
test "parseGrammar: [comments.kinds] parses in table order, empty entries skipped (Requirement 2.1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar("[comments]\nline = [\"//\", \"////\"]\n\n[comments.kinds]\ndoc = [\"///\", \"\", \"//>\"]\ntodo = [\"// TODO\"]\n\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 2), g.comments.kinds.len);
    try testing.expectEqualStrings("doc", g.comments.kinds[0].name);
    try testing.expectEqual(@as(usize, 2), g.comments.kinds[0].prefixes.len);
    try testing.expectEqualStrings("///", g.comments.kinds[0].prefixes[0]);
    try testing.expectEqualStrings("//>", g.comments.kinds[0].prefixes[1]);
    try testing.expectEqualStrings("todo", g.comments.kinds[1].name);
    // An explicit section without kinds, and an absent section, have none (Requirement 2.6).
    const g2 = try parseGrammar("[comments]\nline = [\"//\"]\n\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g2.comments.kinds.len);
    const g3 = try parseGrammar(plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g3.comments.kinds.len);
}
test "parseGrammar: a bare word or $x:kind equal to a comment kind name is the kind (Requirement 3.1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar("[comments.kinds]\ndoc = [\"///\"]\ntodo = [\"// TODO\"]\n\n[[patterns]]\ntype = \"d\"\nsequence = [\"todo\", \"$t:doc\", \"doc:doc\"]\n", a);
    try testing.expectEqual(@as(usize, 2), g.patterns[0].sequence[0].matcher.kind.comment_kind);
    try testing.expect(g.patterns[0].sequence[0].matcher.text == .any);
    try testing.expectEqual(@as(usize, 1), g.patterns[0].sequence[1].matcher.kind.comment_kind);
    try testing.expectEqualStrings("t", g.patterns[0].captures[0].field_name);
    try testing.expectEqual(@as(usize, 1), g.patterns[0].sequence[2].matcher.kind.comment_kind);
    try testing.expect(g.patterns[0].sequence[2].matcher.text == .exact);
    // Without the kind, `doc` stays a keyword literal and `$t:doc` is an invalid kind name.
    const g2 = try parseGrammar("[[patterns]]\ntype = \"d\"\nsequence = [\"doc\"]\n", a);
    try testing.expect(g2.patterns[0].sequence[0].matcher.kind.one == .keyword);
    try expectLoadErrorWith(error.InvalidKindName, "", "[[patterns]]\ntype = \"d\"\nsequence = [\"$t:doc\"]\n", "");
}
const kinds_head = "[comments]\nline = [\"//\"]\n\n[comments.kinds]\ndoc = [\"///\"]\nmodule_doc = [\"//!\"]\n\n";
const doc_pat = "[[patterns]]\ntype = \"fn\"\nsequence = [\"fn\", \"$name:IDENTIFIER\"]\n";
test "parseGrammar: [[patterns.leading_comment]] loads and resolves its kind; join defaults to a newline (Requirement 4.1)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar(kinds_head ++ doc_pat ++ "\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"doc\"\n\n[[patterns.leading_comment]]\nkind = \"module_doc\"\nfield = \"module\"\njoin = \" \"\n", a);
    const specs = g.patterns[0].comment_runs;
    try testing.expectEqual(@as(usize, 2), specs.len);
    try testing.expectEqualStrings("doc", specs[0].field);
    try testing.expectEqualStrings("doc", specs[0].kind);
    try testing.expectEqual(@as(usize, 1), specs[0].kind_id);
    try testing.expectEqualStrings("///", specs[0].prefixes[0]);
    try testing.expectEqualStrings("\n", specs[0].join);
    try testing.expectEqualStrings("module", specs[1].field);
    try testing.expectEqual(@as(usize, 2), specs[1].kind_id);
    try testing.expectEqualStrings(" ", specs[1].join);
    // No table: no specs.
    const g2 = try parseGrammar(kinds_head ++ doc_pat, a);
    try testing.expectEqual(@as(usize, 0), g2.patterns[0].comment_runs.len);
}
test "parseGrammar: [[patterns.leading_comment]] errors, one per variant (Requirement 8.1, 8.2)" {
    const t = "\n[[patterns.leading_comment]]\n";
    const long_field = "f" ** 65;
    const h = kinds_head;
    // InvalidLeadingComment: kind missing, wrong type, empty, too long.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "field = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = 1\nfield = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"\"\nfield = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"" ++ ("k" ** 33) ++ "\"\nfield = \"doc\"\n");
    // InvalidLeadingComment: field missing, wrong type, empty, too long.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = 1\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"" ++ long_field ++ "\"\n");
    // InvalidLeadingComment: join wrong type, empty, 9 bytes.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\njoin = 1\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\njoin = \"\"\n");
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\njoin = \"123456789\"\n");
    // InvalidLeadingComment: a non-table element.
    try expectLoadErrorWith(error.InvalidLeadingComment, h, doc_pat, "leading_comment = [1]\n");
    // TooManyLeadingComments: five tables.
    try expectLoadErrorWith(error.TooManyLeadingComments, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"a\"\n" ++ t ++ "kind = \"doc\"\nfield = \"b\"\n" ++ t ++ "kind = \"doc\"\nfield = \"c\"\n" ++ t ++ "kind = \"doc\"\nfield = \"d\"\n" ++ t ++ "kind = \"doc\"\nfield = \"e\"\n");
    // DuplicateLeadingCommentField: a capture, a count field, the extent field, an earlier table.
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"name\"\n");
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, "\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n" ++ t ++ "kind = \"doc\"\nfield = \"n\"\n");
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, "\n[[patterns.extent]]\nfield = \"body\"\nopen = \"{\"\nclose = \"}\"\n" ++ t ++ "kind = \"doc\"\nfield = \"body\"\n");
    try expectLoadErrorWith(error.DuplicateLeadingCommentField, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\n" ++ t ++ "kind = \"module_doc\"\nfield = \"doc\"\n");
    // ReservedFieldName: a serializer key.
    try expectLoadErrorWith(error.ReservedFieldName, h, doc_pat, t ++ "kind = \"doc\"\nfield = \"type\"\n");
    // UnknownCommentKind: a kind outside [comments.kinds], and no [comments] at all.
    try expectLoadErrorWith(error.UnknownCommentKind, h, doc_pat, t ++ "kind = \"other\"\nfield = \"doc\"\n");
    try expectLoadErrorWith(error.UnknownCommentKind, "", doc_pat, t ++ "kind = \"doc\"\nfield = \"doc\"\n");
}
test "formatGrammar: round-trip with leading comment tables (doc-comments D13)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parseGrammar(kinds_head ++ doc_pat ++ "\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"doc\"\n\n[[patterns.leading_comment]]\nkind = \"module_doc\"\nfield = \"m\"\njoin = \" \\\" \"\n", a);
    const printed = try print_helpers.formatGrammar(.{ .grammar = g }, a);
    const back = try parseGrammar(printed, a);
    const x = g.patterns[0].comment_runs;
    const y = back.patterns[0].comment_runs;
    try testing.expectEqual(x.len, y.len);
    for (x, y) |p, q| {
        try testing.expectEqualStrings(p.field, q.field);
        try testing.expectEqualStrings(p.kind, q.kind);
        try testing.expectEqualStrings(p.join, q.join);
        try testing.expectEqual(p.kind_id, q.kind_id);
    }
}
test "parseGrammar: [comments.kinds] errors (Requirement 2.1, 2.5, 2.8)" {
    const many = "[comments.kinds]\nk1 = [\"a\"]\nk2 = [\"b\"]\nk3 = [\"c\"]\nk4 = [\"d\"]\nk5 = [\"e\"]\nk6 = [\"f\"]\nk7 = [\"g\"]\nk8 = [\"h\"]\nk9 = [\"i\"]\n\n";
    try expectLoadErrorWith(error.TooManyLinePrefixes, "[comments.kinds]\ndoc = [\"a\", \"b\", \"c\", \"d\", \"e\", \"f\", \"g\", \"h\", \"i\", \"j\", \"k\", \"l\", \"m\", \"n\", \"o\", \"p\", \"q\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixTooLong, "[comments.kinds]\ndoc = [\"123456789\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentKinds, "[comments.kinds]\ndoc = \"///\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments.kinds]\ndoc = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentKinds, "[comments]\nkinds = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentKinds, "[comments.kinds]\n\"" ++ ("k" ** 33) ++ "\" = [\"a\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.TooManyCommentKinds, many, plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixConflict, "[comments]\nline = [\"//\", \"///\"]\n\n[comments.kinds]\ndoc = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixConflict, "[comments.kinds]\na = [\"///\"]\nb = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.CommentPrefixConflict, "[comments]\nblock_open = \"/*\"\nblock_close = \"*/\"\n\n[comments.kinds]\ndoc = [\"/*\"]\n\n", plain_pat, "");
    // Names: a Class name and a reserved word are ReservedKindName; a [tokens] kind name is DuplicateKindName.
    try expectLoadErrorWith(error.ReservedKindName, "[comments.kinds]\nstring = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.ReservedKindName, "[comments.kinds]\nextends = [\"///\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.DuplicateKindName, "[tokens]\nword = { one_or_more = \"a-z\" }\n\n[comments.kinds]\nword = [\"///\"]\n\n", plain_pat, "");
}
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

test "parseGrammar: invalid block type returns InvalidCommentBlockType" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[comments]
        \\block_open = 123
        \\block_close = "*/"
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const result = parseGrammar(source, arena.allocator());
    try testing.expectError(error.InvalidCommentBlockType, result);
}

test "formatGrammar: round-trip with comments section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = "test",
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
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{ "%", "--" },
            .kinds = &.{},
            .block_open = "/*",
            .block_close = "*/",
        },
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    const parsed = try parseGrammar(toml_str, alloc);

    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len);
    try testing.expectEqualStrings("%", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("--", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed.comments.block_close.?);
}

test "formatGrammar: comments with special characters escaped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{ "\"q\"", "b\\s" },
            .kinds = &.{},
            .block_open = "o\"q",
            .block_close = "c\\s",
        },
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    // Should contain escaped versions
    try testing.expect(std.mem.indexOf(u8, toml_str, "\\\"q\\\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "b\\\\s") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "o\\\"q") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "c\\\\s") != null);

    // Round-trip should work
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len);
    try testing.expectEqualStrings("\"q\"", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("b\\s", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("o\"q", parsed.comments.block_open.?);
    try testing.expectEqualStrings("c\\s", parsed.comments.block_close.?);
}

test "formatGrammar: empty config omits [comments] section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = .{
            .line_prefixes = &.{},
            .kinds = &.{},
            .block_open = null,
            .block_close = null,
        },
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    // Should NOT contain [comments] section
    try testing.expect(std.mem.indexOf(u8, toml_str, "[comments]") == null);

    // Parse back - with no [comments] section, we get defaults
    const parsed = try parseGrammar(toml_str, alloc);
    try testing.expectEqual(@as(usize, 2), parsed.comments.line_prefixes.len); // defaults
    try testing.expectEqualStrings("//", parsed.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", parsed.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed.comments.block_close.?);
}

test "formatGrammar: default config produces explicit section" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const original = Grammar{
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{
            .{
                .type_name = "test",
                .sequence = &.{
                    .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } },
                },
                .captures = &.{},
            },
        },
        .blocks = .{},
        .weights = .{},
        .comments = presetComments(),
    };

    const toml_str = try print_helpers.formatGrammar(.{ .grammar = original }, alloc);
    // Should contain [comments] section even though it's the default
    try testing.expect(std.mem.indexOf(u8, toml_str, "[comments]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "line = [\"//\", \"#\"]") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "block_open = \"/*\"") != null);
    try testing.expect(std.mem.indexOf(u8, toml_str, "block_close = \"*/\"") != null);
}

test "parseGrammar + formatGrammar round-trip without [comments] section" {
    const source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
    ;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Parse grammar without [comments] section
    const grammar = try parseGrammar(source, alloc);
    // Should have default comment config
    const default = presetComments();
    try testing.expectEqual(default.line_prefixes.len, grammar.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", grammar.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", grammar.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", grammar.comments.block_open.?);
    try testing.expectEqualStrings("*/", grammar.comments.block_close.?);

    // Format it back - should now have explicit [comments] section
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[comments]") != null);

    // Parse the formatted version
    const parsed2 = try parseGrammar(formatted, alloc);
    // Should still have the same config
    try testing.expectEqual(grammar.comments.line_prefixes.len, parsed2.comments.line_prefixes.len);
    try testing.expectEqualStrings("//", parsed2.comments.line_prefixes[0]);
    try testing.expectEqualStrings("#", parsed2.comments.line_prefixes[1]);
    try testing.expectEqualStrings("/*", parsed2.comments.block_open.?);
    try testing.expectEqualStrings("*/", parsed2.comments.block_close.?);
}

// Feature: operator-token-matching, Unit: parseSequenceElement routing
// **Validates: Requirements 5.1, 5.2, 5.3, 5.4**
test "parseSequenceElement: operator characters route to symbol_literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Punctuation is what the vocabulary tokenizes as one operator, symbol or
    // delimiter token: here the Preset's.
    const vocab = try presetVocab(alloc);
    const ops = "+-*/=<>!&|^%~";
    for (ops) |c| {
        const s = [1]u8{c};
        const res = try parseSequenceElementK(&s, 0, alloc, &vocab, &.{});
        try testing.expect(res.element.matcher.kind == .punctuation);
        try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
    }

    // Existing symbol/delimiter characters continue to route identically.
    const sym_delim = "(){}[],;:.@?";
    for (sym_delim) |c| {
        const s = [1]u8{c};
        const res = try parseSequenceElementK(&s, 0, alloc, &vocab, &.{});
        try testing.expect(res.element.matcher.kind == .punctuation);
        try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
    }
}

test "parseSequenceElement: non-punctuation routes to non-punctuation matchers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementK("module", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
        try testing.expectEqualStrings("module", res.element.matcher.text.exact);
    }
    {
        const res = try parseSequenceElementK("$name:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementK("Config:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier and res.element.matcher.text == .exact);
        try testing.expectEqualStrings("Config", res.element.matcher.text.exact);
    }
    {
        const res = try parseSequenceElementK("identifier", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier);
    }
}

test "parseSequenceElement: optional suffix preserved on punctuation routing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const vocab = try presetVocab(alloc);
    const res = try parseSequenceElementK("-?", 0, alloc, &vocab, &.{});
    try testing.expect(res.element.is_optional);
    try testing.expect(res.element.matcher.kind == .punctuation);
    try testing.expectEqualStrings("-", res.element.matcher.text.exact);
}

// Feature: operator-token-matching, Property 4: Loader routes punctuation characters
// to the punctuation matcher
// **Validates: Requirements 5.1, 5.2, 5.3, 5.4**
test "property: loader routes punctuation characters to the punctuation matcher" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const idx_gen = gen.intRange(u8, 0, punct.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const c = punct[idx];
            const s = [1]u8{c};
            const vocab = try presetVocab(alloc);
            const res = try parseSequenceElementK(&s, 0, alloc, &vocab, &.{});
            try testing.expect(res.element.matcher.kind == .punctuation);
            try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
        }
    }.prop, .{ .num_runs = 100 });

    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const res = try parseSequenceElementK(word, 0, alloc, &empty_vocab, &.{});
            if (std.mem.eql(u8, word, "identifier")) {
                try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier);
            } else {
                try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Unit: loader parse and format
// **Validates: Requirements 1.1, 2.1, 2.2, 7.1, 7.2, 8.3**
test "parseSequenceElement: number parses to non-capturing number matcher" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementK("number", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(!res.element.is_optional);
        try testing.expect(res.capture == null);
    }
    {
        const res = try parseSequenceElementK("number?", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.is_optional);
        try testing.expect(res.capture == null);
    }
}

test "parseSequenceElement: near-miss number strings fall through to keyword literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const near_misses = [_][]const u8{ "numbers", "number2", "Number" };
    for (near_misses) |nm| {
        const res = try parseSequenceElementK(nm, 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
        try testing.expectEqualStrings(nm, res.element.matcher.text.exact);
    }
}

test "formatGrammar: number emits number / number?" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number", "number?"]
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "\"number\", \"number?\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "\"number?\"") != null);
}

// Feature: number-token-primitive, Property 1: `number` and `number?` parse to a
// non-capturing number matcher
// **Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2**
test "property: number and number? parse to a non-capturing number matcher" {
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(optional: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const elem_text = if (optional) "number?" else "number";
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"num\"\nsequence = [\"{s}\"]\n", .{elem_text});
            const grammar = try parseGrammar(source, alloc);
            const elem = grammar.patterns[0].sequence[0];
            try testing.expect(elem.matcher.kind == .one and elem.matcher.kind.one == .number);
            try testing.expectEqual(optional, elem.is_optional);
            try testing.expectEqual(@as(usize, 0), grammar.patterns[0].captures.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 2: existing primitives are unaffected by the
// number branch
// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 8.1**
test "property: existing primitives are unaffected by the number branch" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const tuple_gen = comptime gen.tuple2(
        u8,
        []const u8,
        gen.intRange(u8, 0, 4),
        gen.string(.{ .min_len = 2, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const form: []const u8 = switch (vals[0]) {
                0 => "identifier",
                1 => "Config:IDENTIFIER",
                2 => "$name:IDENTIFIER",
                3 => &[1]u8{punct[vals[0]]},
                else => vals[1],
            };
            if (std.mem.eql(u8, form, "number")) return;

            const vocab = try presetVocab(alloc);
            const res = try parseSequenceElementK(form, 0, alloc, &vocab, &.{});
            switch (vals[0]) {
                0 => try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier),
                1 => {
                    try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier and res.element.matcher.text == .exact);
                    try testing.expectEqualStrings("Config", res.element.matcher.text.exact);
                },
                2 => {
                    try testing.expect(res.element.matcher.capture != null);
                    try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
                },
                3 => {
                    try testing.expect(res.element.matcher.kind == .punctuation);
                    try testing.expectEqualStrings(&[1]u8{punct[vals[0]]}, res.element.matcher.text.exact);
                },
                else => try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword),
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 6: round-trip through grammar formatting
// **Validates: Requirements 7.1, 7.2, 7.3**
test "property: round-trip through grammar formatting" {
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(optional: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const seq = if (optional)
                "[\"fn\", \"number?\", \"$name:IDENTIFIER\", \"(\", \"number\"]"
            else
                "[\"fn\", \"number\", \"$name:IDENTIFIER\", \"(\"]";
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = {s}\n", .{seq});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);

            try testing.expectEqual(@as(usize, 1), re.patterns.len);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(a.is_optional, b.is_optional);
                try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

fn matcherTag(m: ComposableMatcher) u8 {
    const kind_tag: u8 = switch (m.kind) {
        .any => 0,
        .one => |k| switch (k) {
            .keyword => 1,
            .operator, .symbol, .delimiter => 2,
            .identifier => 3,
            .number => 4,
            .string => 5,
            else => 6,
        },
        .punctuation => 2,
        .id => 7,
        .comment_kind => 8,
    };
    const text_tag: u8 = switch (m.text) {
        .any => 0,
        .exact => 1,
    };
    return kind_tag * 4 + text_tag;
}

// Feature: number-token-primitive, Property 7: grammars without number are byte-for-byte
// stable (the new branch is never taken)
// **Validates: Requirements 8.1, 8.2**
test "property: grammars without number are stable through formatting" {
    const word_gen = gen.string(.{ .min_len = 2, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "number") or std.mem.eql(u8, word, "identifier")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\", \"$name:IDENTIFIER\", \"(\"]\n", .{word});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            // The number branch must never contribute: no bare "number" primitive in output.
            try testing.expect(std.mem.indexOf(u8, formatted, "\"number\"") == null);
            try testing.expect(std.mem.indexOf(u8, formatted, "\"number?\"") == null);
            // Re-parse is stable.
            const re = try parseGrammar(formatted, alloc);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: plain-toml-capture-tables, Unit: bare captures + removed sublanguage
test "parseSequenceElement: bare captures only; '(' rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const res = try parseSequenceElementK("$name:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
    try testing.expect(res.element.matcher.capture != null);
    try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
    try testing.expect(res.element.matcher.capture.?.separator == null);
    try testing.expect(res.element.matcher.capture.?.suffix_set == null);

    try testing.expectError(error.ParenthesizedCaptureParam, parseSequenceElementK("$name:IDENTIFIER(sep=\".\")", 0, alloc, &empty_vocab, &.{}));
    try testing.expectError(error.ParenthesizedCaptureParam, parseSequenceElementK("$name:IDENTIFIER(suffix=\"!?\")", 0, alloc, &empty_vocab, &.{}));
}

test "parseGrammar: Phase B capture table attaches separator/suffix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "b"
        \\separator = "."
        \\suffix = "!?"
    ;
    const grammar = try parseGrammar(source, alloc);
    const caps = grammar.patterns[0].captures;
    try testing.expectEqual(@as(usize, 2), caps.len);
    try testing.expect(caps[1].separator != null);
    try testing.expectEqualStrings(".", caps[1].separator.?);
    try testing.expectEqualStrings("!?", caps[1].suffix_set.?);
    try testing.expect(caps[0].separator == null);
}

test "parseGrammar: Phase B validation" {
    // Unknown field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "zz"
        \\separator = "."
    , error.UnknownCaptureField);

    // Duplicate table for same field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "a"
        \\separator = "."
        \\
        \\[[patterns.capture]]
        \\field = "a"
        \\suffix = "!"
    , error.DuplicateCaptureField);

    // Neither separator nor suffix.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "a"
    , error.InvalidCaptureTable);
}

test "parseGrammar: Phase C count tables parse in order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.count]]
        \\field = "params"
        \\open = "["
        \\close = "]"
        \\separator = ";"
    ;
    const grammar = try parseGrammar(source, alloc);
    const specs = grammar.patterns[0].count_specs;
    try testing.expectEqual(@as(usize, 2), specs.len);
    try testing.expectEqualStrings("args", specs[0].field);
    try testing.expectEqualStrings("(", specs[0].open);
    try testing.expectEqualStrings(")", specs[0].close);
    try testing.expectEqualStrings(",", specs[0].separator);
    try testing.expectEqualStrings("params", specs[1].field);
}

test "parseGrammar: Phase C validation" {
    // Field collides with a capture.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "a"
        \\open = "("
        \\close = ")"
        \\separator = ","
    , error.DuplicateCountField);

    // Duplicate count fields.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "["
        \\close = "]"
        \\separator = ";"
    , error.DuplicateCountField);

    // Missing required field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\open = "("
        \\close = ")"
        \\separator = ","
    , error.InvalidCountTable);

    // Empty separator.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ""
    , error.InvalidCountTable);
}

test "formatGrammar: emits bare captures plus capture/count tables" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "b"
        \\separator = "."
        \\suffix = "!?"
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);

    // Bare captures only in sequence; no parameterized form anywhere.
    try testing.expect(std.mem.indexOf(u8, formatted, "$a:IDENTIFIER\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "$b:IDENTIFIER\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "IDENTIFIER(") == null);

    // Tables emitted.
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.capture]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "field = \"b\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "separator = \".\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "suffix = \"!?\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.count]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "field = \"n\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "open = \"(\"") != null);
}

test "property: capture/count tables survive the round-trip" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric }),
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            const sep = vals[0];
            const suffix = vals[1];
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$a:IDENTIFIER\"]\n\n[[patterns.capture]]\nfield = \"a\"\nseparator = \"{s}\"\nsuffix = \"{s}\"\n\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \"{s}\"\n", .{ sep, suffix, sep });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);

            const a = grammar.patterns[0].captures[0];
            const b = re.patterns[0].captures[0];
            try testing.expectEqualStrings(a.field_name, b.field_name);
            try testing.expectEqualStrings(sep, b.separator.?);
            try testing.expectEqualStrings(suffix, b.suffix_set.?);
            try testing.expectEqual(grammar.patterns[0].count_specs.len, re.patterns[0].count_specs.len);
            try testing.expectEqualStrings(grammar.patterns[0].count_specs[0].field, re.patterns[0].count_specs[0].field);
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: per-pattern-priors, Unit: prior parsing and validation
// **Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2, 2.3, 2.4**
test "parseGrammar: prior parsing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
            \\prior = 0.5
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 0.5), grammar.patterns[0].prior, 0.001);
    }
    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
            \\prior = 2
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 2.0), grammar.patterns[0].prior, 0.001);
    }
    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 1.0), grammar.patterns[0].prior, 0.001);
    }
}

test "parseGrammar: invalid prior values rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bad = [_][]const u8{ "0.0", "-0.1", "2.5", "\"x\"" };
    for (bad) |val| {
        const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {s}\n", .{val});
        const result = parseGrammar(source, alloc);
        try testing.expectError(error.InvalidPriorValue, result);
    }
}

// Feature: per-pattern-priors, Property 4: Prior validation accepts in-range and rejects out-of-range
// **Validates: Requirements 2.1, 2.2, 2.3, 2.4**
test "property: prior validation accepts in-range and rejects out-of-range" {
    const tuple_gen = comptime gen.tuple2(
        i32,
        u8,
        gen.intRange(i32, -50, 50),
        gen.intRange(u8, 0, 2),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { i32, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const value: f32 = 1.0 + @as(f32, @floatFromInt(vals[0])) / 50.0;
            const text: []const u8 = switch (vals[1]) {
                0 => try std.fmt.allocPrint(alloc, "{d}", .{value}),
                1 => try std.fmt.allocPrint(alloc, "0", .{}),
                else => "\"x\"",
            };
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {s}\n", .{text});
            const result = parseGrammar(source, alloc);
            const valid = vals[1] == 0 and value > 0.0 and value <= 2.0;
            if (valid) {
                const grammar = try result;
                try testing.expectApproxEqRel(value, grammar.patterns[0].prior, 0.001);
            } else {
                try testing.expectError(error.InvalidPriorValue, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Property 6: Round-trip preserves prior
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: round-trip preserves prior" {
    const prior_val_gen = gen.intRange(u16, 1, 200);

    try minish.check(testing.allocator, prior_val_gen, struct {
        fn prop(pct: u16) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const prior: f32 = @as(f32, @floatFromInt(pct)) / 100.0;
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {d}\n", .{prior});
            const input = try print_helpers.inputFromSource(source, alloc);
            const formatted = try print_helpers.formatGrammar(input, alloc);
            const re = try parseGrammar(formatted, alloc);
            try testing.expectApproxEqRel(prior, re.patterns[0].prior, 0.001);

            // Default prior omits the key; re-parse restores 1.0.
            const source_default = "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n";
            const input_default = try print_helpers.inputFromSource(source_default, alloc);
            const formatted_def = try print_helpers.formatGrammar(input_default, alloc);
            try testing.expect(std.mem.indexOf(u8, formatted_def, "prior =") == null);
            const re_def = try parseGrammar(formatted_def, alloc);
            try testing.expectApproxEqRel(@as(f32, 1.0), re_def.patterns[0].prior, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: prior emitted before constraints and only when non-default" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\prior = 0.4
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun"]
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);
    const prior_pos = std.mem.indexOf(u8, formatted, "prior = 0.4").?;
    const constraints_pos = std.mem.indexOf(u8, formatted, "[[patterns.constraints]]").?;
    try testing.expect(prior_pos < constraints_pos);
}

// Feature: composable-matcher-model, Unit: new surface forms
// **Validates: Requirements 3.1, 3.2, 3.4, 4.1, 4.4, 9.1, 9.2**
test "parseSequenceElement: typed captures and kind wildcards" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementK("$n:NUMBER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("n", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementK("$s:STRING", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("s", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementK("string", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.text == .any);
        try testing.expect(res.element.matcher.capture == null);
    }
    {
        const res = try parseSequenceElementK("limit:NUMBER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.matcher.text == .exact);
        try testing.expectEqualStrings("limit", res.element.matcher.text.exact);
        try testing.expect(res.element.matcher.capture == null);
    }
    {
        const res = try parseSequenceElementK("tag:STRING", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.text == .exact);
        try testing.expectEqualStrings("tag", res.element.matcher.text.exact);
    }
    {
        const bad = [_][]const u8{ "$f:BOGUS", "Name:BOGUS" };
        for (bad) |elem| {
            try testing.expectError(error.InvalidKindName, parseSequenceElementK(elem, 0, alloc, &empty_vocab, &.{}));
        }
    }
}

// Feature: composable-matcher-model, Property 8: Unknown-kind rejection
// **Validates: Requirements 3.4, 9.2**
test "property: unknown kind names are rejected" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$f:{s}\"]\n", .{word});
            const result = parseGrammar(source, alloc);
            if (std.mem.eql(u8, word, "IDENTIFIER") or std.mem.eql(u8, word, "NUMBER") or std.mem.eql(u8, word, "STRING")) {
                const grammar = try result;
                try testing.expect(grammar.patterns[0].captures.len > 0);
            } else {
                try testing.expectError(error.InvalidKindName, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: composable-matcher-model, Property 6: new-form round-trip
// **Validates: Requirements 7.1, 7.4**
test "property: new surface forms round-trip" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$a:NUMBER\", \"$b:STRING\", \"string\", \"{s}:NUMBER\"]\n", .{word});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(matcherTag(a.matcher), matcherTag(b.matcher));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- configurable-token-kinds loader tests ---

test "char-set compiler: literals, ranges, mixed" {
    {
        const cc = (try compileCharSet(testing.allocator, "abc")).ascii;
        try testing.expect(cc.contains('a'));
        try testing.expect(cc.contains('b'));
        try testing.expect(cc.contains('c'));
        try testing.expect(!cc.contains('d'));
    }
    {
        const cc = (try compileCharSet(testing.allocator, "a-z")).ascii;
        try testing.expect(cc.contains('a'));
        try testing.expect(cc.contains('m'));
        try testing.expect(cc.contains('z'));
        try testing.expect(!cc.contains('A'));
        try testing.expect(!cc.contains('{'));
    }
    {
        const cc = (try compileCharSet(testing.allocator, "a-zA-Z0-9_")).ascii;
        try testing.expect(cc.contains('q'));
        try testing.expect(cc.contains('Q'));
        try testing.expect(cc.contains('7'));
        try testing.expect(cc.contains('_'));
        try testing.expect(!cc.contains('-'));
        try testing.expect(!cc.contains(' '));
    }
    {
        const cc = (try compileCharSet(testing.allocator, "-a")).ascii;
        try testing.expect(cc.contains('-'));
        try testing.expect(cc.contains('a'));
    }
}

test "char-set compiler: inverted range rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "z-a"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "9-0"));
}

// --- charset-escape-and-nonascii-ranges: bug condition exploration (Property 1) ---
// These encode the FIXED behavior and MUST FAIL on unfixed code.

test "char-set exploration E1: escaped dash before a non-ASCII literal does not swallow punctuation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "a-zA-Z0-9_\\-" ++ "\xD0\x80");
    try testing.expect(!cs.contains('}'));
    try testing.expect(cs.contains('-') and cs.contains('z') and cs.contains(0x0400));
    try testing.expectEqual(@as(u21, 0x0400), cs.ranges[cs.ranges.len - 1].lo);
}

test "char-set exploration E2: escaped dash is a lone '-' and '\\' is not a member" {
    const cc = (try compileCharSet(testing.allocator, "a-z\\-")).ascii;
    try testing.expect(cc.contains('-'));
    try testing.expect(!cc.contains('\\'));
}

test "char-set exploration E3: non-ASCII range is accepted as a code-point range" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "Ѐ-ӿ");
    try testing.expect(cs.ranges.len == 1);
    try testing.expectEqual(@as(u21, 0x0400), cs.ranges[0].lo);
    try testing.expectEqual(@as(u21, 0x04FF), cs.ranges[0].hi);
}

test "char-set exploration E4: mixed ASCII/non-ASCII range endpoint is accepted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "a-é");
    // One range from 'a' to U+00E9: every code point between is a member.
    try testing.expect(cs.contains('a') and cs.contains('z') and cs.contains(0x80) and cs.contains(0xE9));
    try testing.expect(!cs.contains('A') and !cs.contains(0xEA));
    try testing.expect(cs.ranges.len == 1);
    try testing.expectEqual(@as(u21, 'a'), cs.ranges[0].lo);
    try testing.expectEqual(@as(u21, 0x00E9), cs.ranges[0].hi);
}

test "char-set exploration E5: malformed escapes are rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "a\\x"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "abc\\"));
}

// --- charset-escape-and-nonascii-ranges: preservation (Property 2) ---
// These pin the behavior of escape-free ASCII specs (and non-ASCII single
// literals) on the pre-fix code and MUST PASS before and after the fix.

test "char-set preservation U1: common ASCII specs compile to expected bitsets" {
    const cc = (try compileCharSet(testing.allocator, "a-zA-Z0-9_")).ascii;
    var count: usize = 0;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        const expected = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        try testing.expectEqual(expected, b);
        if (b) count += 1;
    }
    try testing.expectEqual(@as(usize, 63), count);

    const au = (try compileCharSet(testing.allocator, "A-Z_")).ascii;
    for (au.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual((c >= 'A' and c <= 'Z') or c == '_', b);
    }
    const dg = (try compileCharSet(testing.allocator, "0-9")).ascii;
    for (dg.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= '0' and c <= '9', b);
    }
    const pr = (try compileCharSet(testing.allocator, "!-~")).ascii;
    for (pr.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= 0x21 and c <= 0x7E, b);
    }
}

test "char-set preservation U2: inverted ranges and empty spec" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "z-a"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "9-0"));
    // An empty `start` is rejected by the caller (parseTokensSection), not by compileCharSet.
    try expectGrammarError(
        "[tokens]\nid = { one_of = \"\" }\n[[patterns]]\ntype = \"x\"\nsequence = [\"id\"]\n",
        error.EmptyCharSet,
    );
}

test "char-set preservation U7: leading and trailing '-' are literal" {
    for ([_][]const u8{ "-a", "a-" }) |spec| {
        const cc = (try compileCharSet(testing.allocator, spec)).ascii;
        try testing.expect(cc.contains('-'));
        try testing.expect(cc.contains('a'));
        var count: usize = 0;
        for (cc.bits) |b| {
            if (b) count += 1;
        }
        try testing.expectEqual(@as(usize, 2), count);
    }
}

test "char-set preservation U8: non-ASCII single literals are code-point members" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "a-zé");
    try testing.expect(cs.contains(0xE9) and !cs.contains(0xC3) and !cs.contains(0xA9));
    try testing.expectEqual(@as(usize, 2), cs.ranges.len);
    try testing.expectEqual(@as(u21, 0x00E9), cs.ranges[1].lo);
    try testing.expectEqual(@as(u21, 0x00E9), cs.ranges[1].hi);
    for (cs.ascii.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= 'a' and c <= 'z', b);
    }
}

/// Preservation items for the model-based properties below: `text` is the
/// escape-free spec fragment, `bytes` its single-byte literal members, and
/// `lo..hi` its ASCII range members (`lo > hi` means none).
const PreserveItem = struct { text: []const u8, bytes: []const u8 = "", lo: u8 = 1, hi: u8 = 0 };

fn expectPreserveModel(items: []const PreserveItem) !void {
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    for (items) |it| {
        @memcpy(buf[n .. n + it.text.len], it.text);
        n += it.text.len;
    }
    const cc = (try compileCharSet(testing.allocator, buf[0..n])).ascii;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        var expected = false;
        for (items) |it| {
            if ((c >= it.lo and c <= it.hi) or std.mem.indexOfScalar(u8, it.bytes, c) != null) expected = true;
        }
        try testing.expectEqual(expected, b);
    }
}

test "property: P-preserve-ASCII escape-free ASCII specs match the item model" {
    // Single-literal and range items; ranges are always followed by a non-'-' item
    // boundary so no accidental '-' adjacency arises. A literal '-' is covered by U7.
    const table = [_]PreserveItem{
        .{ .text = "a", .bytes = "a" },
        .{ .text = "Z", .bytes = "Z" },
        .{ .text = "_", .bytes = "_" },
        .{ .text = "?", .bytes = "?" },
        .{ .text = "}", .bytes = "}" },
        .{ .text = " ", .bytes = " " },
        .{ .text = "a-z", .lo = 'a', .hi = 'z' },
        .{ .text = "A-Z", .lo = 'A', .hi = 'Z' },
        .{ .text = "0-9", .lo = '0', .hi = '9' },
        .{ .text = "!-~", .lo = 0x21, .hi = 0x7E },
        .{ .text = "0-?", .lo = '0', .hi = '?' },
    };
    const idx_gen = comptime gen.list(u8, gen.intRange(u8, 0, table.len - 1), 0, 12);
    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idxs: []const u8) !void {
            var items: [12]PreserveItem = undefined;
            for (idxs, 0..) |ix, k| items[k] = table[ix];
            try expectPreserveModel(items[0..idxs.len]);
        }
    }.prop, .{});
}

test "property: P-preserve-nonascii-literals non-ASCII code-point literals become ranges" {
    const table = [_][]const u8{ "é", "Ж", "λ", "ℤ" };
    for (table) |lit| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const cs = try compileCharSet(arena.allocator(), lit);
        try testing.expectEqual(@as(usize, 1), cs.ranges.len);
        try testing.expectEqual(cs.ranges[0].lo, cs.ranges[0].hi);
    }
}

/// What a compiled char set is expected to contain, checked one byte at a time.
const ExpectedCharSet = union(enum) {
    members: []const u8,
    range: struct { lo: u8, hi: u8 },

    fn holds(self: ExpectedCharSet, c: u8) bool {
        return switch (self) {
            .members => |m| std.mem.indexOfScalar(u8, m, c) != null,
            .range => |r| c >= r.lo and c <= r.hi,
        };
    }
};

/// Asserts the compiled set contains exactly the bytes `expected` holds.
fn expectCharSet(spec: []const u8, expected: ExpectedCharSet) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), spec);
    for (cs.ascii.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(expected.holds(c), b);
    }
    // An ASCII spec holds no code point above 0x7F.
    try testing.expect(cs.ranges[cs.ranges.len - 1].hi < 0x80);
}

/// Asserts the compiled set holds exactly `members` and no other byte.
fn expectExactSet(spec: []const u8, members: []const u8) !void {
    try expectCharSet(spec, .{ .members = members });
}

/// Asserts the compiled set is exactly the inclusive byte range `lo..hi`.
fn expectExactRange(spec: []const u8, lo: u8, hi: u8) !void {
    try expectCharSet(spec, .{ .range = .{ .lo = lo, .hi = hi } });
}
test "char-set U3: escaped '-' is a lone literal" {
    try expectExactSet("\\-", "-");
    try expectExactSet("a\\-z", "a-z");
    const cc = (try compileCharSet(testing.allocator, "a\\-z")).ascii;
    try testing.expect(!cc.contains('b'));
    try testing.expect(!cc.contains('y'));
}

test "char-set U4: escaped backslash and escaped range endpoints" {
    try expectExactSet("\\\\", "\\");
    try expectExactRange("\\\\-a", 0x5C, 0x61);
    try expectExactRange("\\--z", '-', 'z');
}

test "char-set U5: malformed escapes are rejected" {
    for ([_][]const u8{ "\\", "abc\\", "\\x", "\\a-z", "a-\\x", "a-\\" }) |spec| {
        try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, spec));
    }
}

test "char-set U6: descending non-ASCII range endpoints are rejected" {
    for ([_][]const u8{ "é-z", "é-a", "ω-α" }) |spec| {
        try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, spec));
    }
}

test "char-set U7 additions: escaped and doubled '-'" {
    try expectExactSet("\\-a", "-a");
    try expectExactSet("a\\-", "a-");
    try expectExactRange("--a", '-', 'a');
}

test "char-set U8 addition: non-ASCII literal followed by trailing '-'" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "é-");
    try testing.expect(cs.contains('-') and cs.contains(0xE9) and !cs.contains(0xC3));
    try testing.expectEqual(@as(usize, 2), cs.ranges.len);
}

test "char-set U9: '-?' is an ordinary range" {
    try expectExactRange("!-?", 0x21, 0x3F);
    const cc = (try compileCharSet(testing.allocator, "0-?")).ascii;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= '0' and c <= '?', b);
    }
    for ("0123456789:;<=>?") |c| try testing.expect(cc.contains(c));
}

test "char-set U10: 'x-?' is inverted; 'x\\-?' spells three literals" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "x-?"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "a-?"));
    try expectExactSet("x\\-?", "x-?");
}

const charset_grammar_prefix = "[[patterns]]\ntype = \"t\"\nsequence = [\"ident\"]\n\n[tokens]\n";

test "char-set U11: loader accepts an escaped '-' and rejects a malformed escape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ok = try parseGrammar(
        charset_grammar_prefix ++
            "ident = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\\\\-\" }] }\n",
        arena.allocator(),
    );
    const run = token_parts.runShape(&ok.tokens.kinds[0].node).?;
    try testing.expect(run.cont.contains('-'));
    try testing.expect(!run.cont.contains('\\'));
    try testing.expect(!run.cont.contains('}'));

    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { one_of = \"\\\\x\" }\n",
        error.InvalidCharSet,
    );
}

test "char-set U13: start and continue both reject a malformed escape" {
    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { one_of = \"\\\\x\" }\n",
        error.InvalidCharSet,
    );
    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { match = [{ one_of = \"a-z\" }, { zero_or_more = \"\\\\x\" }] }\n",
        error.InvalidCharSet,
    );
}

// --- charset-escape-and-nonascii-ranges: properties against an independent item model ---

const ModelItem = struct { lo: u8, hi: u8, is_range: bool };
const max_model_items = 8;

/// Decodes random bytes (3 per item) into well-formed items: literal bytes
/// 0x01..0x7F, or ASCII ranges with lo <= hi.
fn decodeModelItems(bytes: []const u8, out: *[max_model_items]ModelItem) usize {
    var n: usize = 0;
    var k: usize = 0;
    while (k + 2 < bytes.len and n < max_model_items) : (k += 3) {
        const lo: u8 = bytes[k + 1] % 0x7F + 1; // 0x01..0x7F
        if (bytes[k] % 2 == 0) {
            out[n] = .{ .lo = lo, .hi = lo, .is_range = false };
        } else {
            const span: u16 = 0x7F - @as(u16, lo) + 1;
            const hi: u8 = @intCast(@as(u16, lo) + bytes[k + 2] % span);
            out[n] = .{ .lo = lo, .hi = hi, .is_range = true };
        }
        n += 1;
    }
    return n;
}

fn appendEscaped(buf: []u8, n: *usize, c: u8) void {
    if (c == '-' or c == '\\') {
        buf[n.*] = '\\';
        n.* += 1;
    }
    buf[n.*] = c;
    n.* += 1;
}

/// Renders items to a spec: a literal '-' or '\\' is escaped, as are range endpoints.
fn renderModelItems(items: []const ModelItem, buf: []u8) []const u8 {
    var n: usize = 0;
    for (items) |it| {
        appendEscaped(buf, &n, it.lo);
        if (it.is_range) {
            buf[n] = '-';
            n += 1;
            appendEscaped(buf, &n, it.hi);
        }
    }
    return buf[0..n];
}

fn inModel(items: []const ModelItem, c: u8) bool {
    for (items) |it| {
        if (c >= it.lo and c <= it.hi) return true;
    }
    return false;
}

const model_gen = gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3);

test "property: P-truth compileCharSet equals the bitset computed from the items" {
    try minish.check(testing.allocator, comptime model_gen, struct {
        fn prop(bytes: []const u8) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(bytes, &items);
            var buf: [max_model_items * 6]u8 = undefined;
            const spec = renderModelItems(items[0..n], &buf);
            const cc = (try compileCharSet(testing.allocator, spec)).ascii;
            for (cc.bits, 0..) |b, i| {
                try testing.expectEqual(inModel(items[0..n], @intCast(i)), b);
            }
        }
    }.prop, .{});
}

test "property: P-no-leak no byte outside the declared items is in the set" {
    try minish.check(testing.allocator, comptime model_gen, struct {
        fn prop(bytes: []const u8) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(bytes, &items);
            var buf: [max_model_items * 6]u8 = undefined;
            const spec = renderModelItems(items[0..n], &buf);
            const cc = (try compileCharSet(testing.allocator, spec)).ascii;
            for (cc.bits, 0..) |b, i| {
                if (b) try testing.expect(inModel(items[0..n], @intCast(i)));
            }
        }
    }.prop, .{});
}

test "property: P-nonascii-reject a range with an ill-formed UTF-8 endpoint is rejected" {
    // Non-ASCII code points are accepted; ill-formed UTF-8 bytes are not.
    const tails = [_][]const u8{ "é-z", "\xFF-\xFF", "a-\x80", "\x80-a" };
    const g = comptime gen.tuple2(
        []const u8,
        u8,
        gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3),
        gen.intRange(u8, 0, tails.len - 1),
    );
    try minish.check(testing.allocator, g, struct {
        fn prop(arg: struct { []const u8, u8 }) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(arg[0], &items);
            var buf: [max_model_items * 6 + 8]u8 = undefined;
            const head = renderModelItems(items[0..n], &buf);
            const tail = tails[arg[1]];
            @memcpy(buf[head.len .. head.len + tail.len], tail);
            try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, buf[0 .. head.len + tail.len]));
        }
    }.prop, .{});
}

test "property: P-escape-reject a trailing '\\' or '\\' before another byte is rejected" {
    const g = comptime gen.tuple2(
        []const u8,
        u8,
        gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3),
        gen.intRange(u8, 0, 255),
    );
    try minish.check(testing.allocator, g, struct {
        fn prop(arg: struct { []const u8, u8 }) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(arg[0], &items);
            var buf: [max_model_items * 6 + 2]u8 = undefined;
            const head = renderModelItems(items[0..n], &buf);
            // arg[1] % 129 == 128 selects the trailing-lone-'\\' case; anything else
            // picks a byte that is neither '-' nor '\\'.
            const sel = arg[1] % 129;
            var len = head.len;
            buf[len] = '\\';
            len += 1;
            if (sel != 128) {
                var c: u8 = sel;
                if (c == '-' or c == '\\') c = 'x';
                buf[len] = c;
                len += 1;
            }
            try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, buf[0..len]));
        }
    }.prop, .{});
}

fn expectGrammarError(source: []const u8, expected: anyerror) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}

test "parseGrammar: [tokens] custom kinds parse into vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident", "$v:ident", "->", "quoted"]
        \\
        \\[tokens]
        \\ident = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\number = { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
        \\quoted = { match = [{ text = "'" }, { until = "'" }] }
        \\arrow = { choice = [{ text = "->" }, { text = "=>" }] }
    ;
    const grammar = try parseGrammar(source, alloc);
    const vocab = grammar.tokens;
    try testing.expectEqual(@as(usize, 4), vocab.kinds.len);

    // Declaration order preserved as priority.
    try testing.expectEqualStrings("ident", vocab.kinds[0].name);
    try testing.expectEqualStrings("number", vocab.kinds[1].name);
    try testing.expectEqualStrings("quoted", vocab.kinds[2].name);
    try testing.expectEqualStrings("arrow", vocab.kinds[3].name);

    const run0 = token_parts.runShape(&vocab.kinds[0].node).?;
    try testing.expect(run0.start.contains('A'));
    try testing.expect(run0.start.contains('_'));
    try testing.expect(run0.cont.contains('9'));
    const run1 = token_parts.runShape(&vocab.kinds[1].node).?;
    try testing.expect(run1.start.contains('5'));
    try testing.expect(!run1.cont.contains('.'));
    try testing.expect(vocab.kinds[2].class == .identifier); // custom delimited kinds derive identifier
    try testing.expectEqual(@as(usize, 2), vocab.kinds[3].part.choice.len);

    // Sequence matchers: bare custom kind references resolve to .id.
    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 4), seq.len);
    try testing.expect(seq[0].matcher.kind == .id and seq[0].matcher.kind.id == 0);
    try testing.expect(seq[1].matcher.kind == .id and seq[1].matcher.kind.id == 0);
    try testing.expect(seq[1].matcher.capture != null);
    try testing.expect(seq[3].matcher.kind == .id and seq[3].matcher.kind.id == 2);
}

test "parseGrammar: [tokens] validation errors" {
    // Duplicate kind names cannot be expressed in TOML (the parser rejects duplicate
    // keys as InvalidToml before the loader sees them); the DuplicateKindName guard
    // remains as defense-in-depth for non-TOML frontends.

    // Empty kind name.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\"" = { one_of = "a-z" }
    , error.EmptyKindName);

    // Zero recognizers on a kind.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { }
    , error.AmbiguousPart);

    // Multiple recognizers on a kind.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { char_class_run = { start = "a-z" }, literal_set = ["x"] }
    , error.RemovedRecognizer);

    // Empty char-class start set.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "" }
    , error.EmptyCharSet);

    // Inverted char-class range.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "z-a" }
    , error.InvalidCharSet);

    // Empty span open/close.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { match = [{ text = "" }, { until = "'" }] }
    , error.EmptyText);

    // Until escape must be exactly one character (one code point).
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { until = { close = "'", escape = "" } }
    , error.InvalidUntilEscape);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { until = { close = "'", escape = "ab" } }
    , error.InvalidUntilEscape);

    // Empty char set.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "" }
    , error.EmptyCharSet);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "z-a" }
    , error.InvalidCharSet);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "\\x" }
    , error.InvalidCharSet);
    // Empty literal set / member.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { choice = [] }
    , error.EmptyMatchList);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { choice = [{ text = "" }] }
    , error.EmptyText);
}

test "parseGrammar: [tokens] absent yields the Preset vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input = try print_helpers.inputFromSource("[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n", arena.allocator());
    try testing.expect(input.grammar.tokens.kinds.len != 0);
    try testing.expectEqual(@as(usize, 0), input.declared.kinds.len);
}

test "formatGrammar: [tokens] round-trips to an equivalent vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident", "number", "$s:quoted", "arrow"]
        \\
        \\[tokens]
        \\ident = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\number = { match = [{ one_of = "0-9" }, { zero_or_more = "0-9." }] }
        \\quoted = { match = [{ text = "'" }, { until = { close = "'", escape = "\\" } }] }
        \\arrow = { choice = [{ text = "->" }, { text = "=>" }] }
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
    const re = try parseGrammar(formatted, alloc);

    const v1 = grammar.tokens;
    const v2 = re.tokens;
    try testing.expectEqual(v1.kinds.len, v2.kinds.len);
    for (v1.kinds, v2.kinds) |a, b| {
        try testing.expectEqualStrings(a.name, b.name);
        try testing.expectEqual(a.class, b.class);
    }
    try testing.expectEqualStrings(formatted, try print_helpers.formatGrammar(try print_helpers.inputFromSource(formatted, alloc), alloc));

    // Matchers survive with identical kind ids.
    try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
    for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
        try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
        if (a.matcher.kind == .id) {
            try testing.expect(b.matcher.kind == .id and b.matcher.kind.id == a.matcher.kind.id);
        }
    }
}

test "formatGrammar: default-profile grammar emits no [tokens]" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource("[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n", alloc), alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[tokens]") == null);
}

// Feature: configurable-token-kinds, Property 6: Custom-kind matching and capture
test "property: custom kind bare reference resolves to kind id" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "identifier") or std.mem.eql(u8, word, "number") or std.mem.eql(u8, word, "string")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\"]\n\n[tokens]\n{s} = {{ match = [{{ one_of = \"a-z\" }}, {{ zero_or_more = \"a-z\" }}] }}\n", .{ word, word });
            const grammar = try parseGrammar(source, alloc);
            const elem = grammar.patterns[0].sequence[0];
            try testing.expect(elem.matcher.kind == .id);
            try testing.expectEqual(@as(usize, 0), elem.matcher.kind.id);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 7: Unknown-kind reference rejected
test "property: unknown custom kind reference rejected" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "IDENTIFIER") or std.mem.eql(u8, word, "NUMBER") or std.mem.eql(u8, word, "STRING")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$f:{s}\"]\n\n[tokens]\nother = {{ match = [{{ one_of = \"a-z\" }}, {{ zero_or_more = \"a-z\" }}] }}\n", .{word});
            const result = parseGrammar(source, alloc);
            if (!std.mem.eql(u8, word, "other")) {
                try testing.expectError(error.InvalidKindName, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 9: [tokens] validation rejects malformed declarations
test "property: [tokens] validation rejects malformed declarations" {
    const bad_sources = [_][]const u8{
        "[tokens]\na = { char_class_run = { start = \"\" } }\n",
        "[tokens]\na = { char_class_run = { start = \"z-a\" } }\n",
        "[tokens]\na = { char_class_run = { start = \"a-z\" }, literal_set = [\"x\"] }\n",
        "[tokens]\na = { delimited_span = { open = \"\", close = \"'\" } }\n",
        "[tokens]\na = { literal_set = [] }\n",
        "[tokens]\na = { literal_set = [\"\"] }\n",
        "[tokens]\n\"\" = { char_class_run = { start = \"a-z\" } }\n",
    };
    const idx_gen = gen.intRange(u8, 0, bad_sources.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n{s}", .{bad_sources[idx]});
            const result = parseGrammar(source, alloc);
            if (result) |_| {
                try testing.expect(false); // malformed declaration must fail
            } else |e| {
                switch (e) {
                    error.InvalidCharSet, error.RemovedRecognizer, error.EmptyKindName => {},
                    else => return e,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 10: [tokens] round-trip
test "property: [tokens] round-trip preserves vocabulary" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            const name = vals[0];
            const lit = vals[1];
            if (std.mem.eql(u8, name, "identifier")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\", \"$f:{s}\"]\n\n[tokens]\n{s} = {{ choice = [{{ text = \"{s}\" }}] }}\n", .{ name, name, name, lit });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);

            try testing.expectEqual(grammar.tokens.kinds.len, re.tokens.kinds.len);
            try testing.expectEqualStrings(grammar.tokens.kinds[0].name, re.tokens.kinds[0].name);
            switch (re.tokens.kinds[0].part) {
                .text => |txt| try testing.expectEqualStrings(lit, txt),
                .choice => |alts| try testing.expectEqualStrings(lit, alts[0][0].text),
                else => return error.UnexpectedPart,
            }
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Unit: loader data model + validation
// **Validates: Requirements 1.1-1.6, 6.1-6.9**

test "parseGrammar: balanced extent table parses and leaves sequence untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try parseGrammar(source, alloc);
    const ext = grammar.patterns[0].extent.?;
    try testing.expectEqualStrings("body", ext.field);
    try testing.expect(ext.mode == .balanced);
    try testing.expectEqualStrings("{", ext.mode.balanced.open);
    try testing.expectEqualStrings("}", ext.mode.balanced.close);
    try testing.expectEqual(@as(usize, 2), grammar.patterns[0].sequence.len);
}

test "parseGrammar: terminator extent with and without at_column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const with_col =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const g1 = try parseGrammar(with_col, alloc);
    const t1 = g1.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings(".", t1.terminator);
    try testing.expectEqual(@as(?u16, 0), t1.at_column);

    const no_col =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
    ;
    const g2 = try parseGrammar(no_col, alloc);
    const t2 = g2.patterns[0].extent.?.mode.terminator;
    try testing.expectEqual(@as(?u16, null), t2.at_column);
}

test "formatGrammar: emits both extent modes; round-trips" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
        \\
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.extent]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "open = \"{\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "terminator = \".\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "at_column = 0") != null);

    const re = try parseGrammar(formatted, alloc);
    const e1 = re.patterns[0].extent.?;
    try testing.expectEqualStrings("body", e1.field);
    try testing.expect(e1.mode == .balanced);
    const e2 = re.patterns[1].extent.?;
    try testing.expectEqualStrings("region", e2.field);
    try testing.expect(e2.mode == .terminator);
    try testing.expectEqual(@as(?u16, 0), e2.mode.terminator.at_column);
}

const embed_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"$name:IDENTIFIER\"]\n";
const embed_extent = "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\n";

test "parseGrammar: [[patterns.embed]] stores label and from" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nlabel = \"name\"\nfrom = \"end\"\n", arena.allocator());
    const embed = g.patterns[0].embed.?;
    try testing.expectEqualStrings("name", embed.label.?);
    try testing.expectEqual(loader.EmbedFrom.end, embed.from);
}

test "parseGrammar: [[patterns.embed]] defaults to next_line and no label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\n", arena.allocator());
    const embed = g.patterns[0].embed.?;
    try testing.expect(embed.label == null);
    try testing.expectEqual(loader.EmbedFrom.next_line, embed.from);
}

test "parseGrammar: [[patterns.embed]] validation errors" {
    try expectGrammarError(embed_pat ++ "\n[[patterns.embed]]\n", error.EmbedWithoutExtent);
    try expectGrammarError(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nlabel = \"nope\"\n", error.EmbedLabelNotCapture);
    try expectGrammarError(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nfrom = \"middle\"\n", error.InvalidEmbedFrom);
    try expectGrammarError(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\n\n[[patterns.embed]]\n", error.DuplicateEmbedTable);
}

test "formatGrammar: emits [[patterns.embed]] and round-trips it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nlabel = \"name\"\nfrom = \"end\"\n", a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "[[patterns.embed]]") != null);
    const back = try parseGrammar(text, a);
    try testing.expectEqualStrings("name", back.patterns[0].embed.?.label.?);
    try testing.expectEqual(loader.EmbedFrom.end, back.patterns[0].embed.?.from);
}

test "parseGrammar: [[patterns.extent]] terminator_capture names a capture" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator_capture = \"name\"\n", arena.allocator());
    const t = g.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings("name", t.capture.?);
    try testing.expectEqualStrings("", t.terminator);
}

test "parseGrammar: terminator_capture validation" {
    try expectGrammarError(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator_capture = \"nope\"\n", error.TerminatorCaptureNotCapture);
    try expectGrammarError(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nterminator_capture = \"name\"\n", error.TerminatorCaptureConflict);
    try expectGrammarError(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nopen = \"{\"\nclose = \"}\"\nterminator_capture = \"name\"\n", error.TerminatorCaptureConflict);
}

test "formatGrammar: terminator_capture round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator_capture = \"name\"\nat_column = 0\n", a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "terminator_capture = \"name\"") != null);
    const back = try parseGrammar(text, a);
    const t = back.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings("name", t.capture.?);
    try testing.expectEqual(@as(?u16, 0), t.at_column);
}

test "formatGrammar: control chars in strings render escaped and round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$x:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "x"
        \\separator = "\n\t\"\\"
        \\
    , a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "separator = \"\\n\\t\\\"\\\\\"\n") != null);
    const back = try parseGrammar(text, a);
    try testing.expectEqualStrings(input.grammar.patterns[0].captures[0].separator.?, back.patterns[0].captures[0].separator.?);
}

/// parse -> format -> parse -> format: the text is a fixed point and both
/// parses carry the same vocabulary. Returns the first parse's formatted text.
fn expectFormatRoundTrip(source: []const u8, a: std.mem.Allocator) ![]const u8 {
    const g1 = try parseGrammar(source, a);
    const text1 = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, a), a);
    const g2 = try parseGrammar(text1, a);
    const text2 = try print_helpers.formatGrammar(try print_helpers.inputFromSource(text1, a), a);
    try testing.expectEqualStrings(text1, text2);
    try testing.expectEqual(g1.patterns.len, g2.patterns.len);
    for (g1.patterns, g2.patterns) |p1, p2| try testing.expectEqualStrings(p1.type_name, p2.type_name);
    try testing.expectEqual(g1.tokens.kinds.len, g2.tokens.kinds.len);
    for (g1.tokens.kinds, g2.tokens.kinds) |k1, k2| {
        try testing.expectEqualStrings(k1.name, k2.name);
        try testing.expectEqual(k1.class, k2.class);
    }
    return text1;
}

fn partsListEqualTp(x: []const token_parts.Part, y: []const token_parts.Part) bool {
    if (x.len != y.len) return false;
    for (x, y) |a, b| {
        if (!partsEqualTp(a, b)) return false;
    }
    return true;
}

fn codePointSetsEqualTp(x: token_parts.CodePointSet, y: token_parts.CodePointSet) bool {
    if (x.ranges.len != y.ranges.len) return false;
    for (x.ranges, y.ranges) |xr, yr| {
        if (xr.lo != yr.lo or xr.hi != yr.hi) return false;
    }
    return true;
}

fn partsEqualTp(x: token_parts.Part, y: token_parts.Part) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .text => std.mem.eql(u8, x.text, y.text),
        .one_of => codePointSetsEqualTp(x.one_of, y.one_of),
        .zero_or_more => codePointSetsEqualTp(x.zero_or_more, y.zero_or_more),
        .one_or_more => codePointSetsEqualTp(x.one_or_more, y.one_or_more),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .fragment => std.mem.eql(u8, x.fragment, y.fragment),
        .optional => partsListEqualTp(x.optional, y.optional),
        .seq => partsListEqualTp(x.seq, y.seq),
        .choice => blk: {
            if (x.choice.len != y.choice.len) break :blk false;
            for (x.choice, y.choice) |xa, ya| {
                if (!partsListEqualTp(xa, ya)) break :blk false;
            }
            break :blk true;
        },
    };
}

test "property: formatGrammar round-trips random [tokens] grammars, declared and resolved" {
    const cfg_gen = comptime gen.tuple2(u64, u64, gen.intRange(u64, 0, std.math.maxInt(u64)), gen.intRange(u64, 0, std.math.maxInt(u64)));
    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u64, u64 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const v1 = vals[0];
            const v2 = vals[1];
            const b0: u8 = @intCast(v1 & 0xFF);
            const b1: u8 = @intCast((v1 >> 8) & 0xFF);
            const b2: u8 = @intCast((v1 >> 16) & 0xFF);
            const b3: u8 = @intCast((v1 >> 24) & 0xFF);
            const b4: u8 = @intCast((v1 >> 32) & 0xFF);
            const use_extends = (v2 & 1) != 0;
            const use_frags = (v2 & 2) != 0;
            const specs = [_][]const u8{ "a-z", "0-9", "ab_", "A-Z" };
            const names = [_][]const u8{ "alpha", "beta", "ga mma.x" };
            const classes = [_][]const u8{ "identifier", "number", "string", "symbol" };
            const n_kinds: usize = 1 + b0 % 3;
            var w: std.Io.Writer.Allocating = .init(a);
            const wr = &w.writer;
            try wr.print("[language]\nname = \"t\"\nextensions = [\".t\"]\n\n[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\"", .{names[0]});
            if (n_kinds > 1) try wr.print(", \"$cap:{s}\"", .{names[1]});
            try wr.writeAll("]\n\n[tokens]\n");
            if (use_extends) {
                try wr.writeAll("extends = \"c_family\"\n");
                if ((v2 & 12) != 0) {
                    try wr.writeAll("remove = [");
                    if ((v2 & 4) != 0) try wr.writeAll("\"symbol\"");
                    if ((v2 & 12) == 12) try wr.writeAll(", ");
                    if ((v2 & 8) != 0) try wr.writeAll("\"delimiter\"");
                    try wr.writeAll("]\n");
                }
            }
            for (0..n_kinds) |i| {
                const tmpl = (@as(usize, b1) + i * 7) % 6;
                const spec = specs[(b2 + i) % specs.len];
                const spec2 = specs[(b3 + i) % specs.len];
                const parts: []const u8 = switch (tmpl) {
                    0 => try std.fmt.allocPrint(a, "{{ text = \"x{d}\" }}", .{i}),
                    1 => try std.fmt.allocPrint(a, "{{ one_of = \"{s}\" }}, {{ zero_or_more = \"{s}\" }}", .{ spec, spec2 }),
                    2 => "{ choice = [{ text = \"!\" }, { text = \"?\" }] }",
                    3 => "{ text = \"'\" }, { until = \"'\" }",
                    4 => try std.fmt.allocPrint(a, "{{ one_of = \"{s}\" }}, {{ optional = [{{ text = \"!\" }}] }}", .{spec}),
                    else => if (use_frags) "{ fragment = \"frag 0.x\" }" else "{ text = \"x\" }",
                };
                const pick_class = (b4 + i) % 3 == 0;
                if (pick_class) {
                    try wr.print("\"{s}\" = {{ match = [{s}], class = \"{s}\" }}\n", .{ names[i], parts, classes[(b4 + i) % classes.len] });
                } else {
                    try wr.print("\"{s}\" = {{ match = [{s}] }}\n", .{ names[i], parts });
                }
            }
            if (use_frags) {
                try wr.print("\n[tokens.fragments]\n\"frag 0.x\" = {{ one_of = \"{s}\" }}\n", .{specs[b3 % specs.len]});
                if (b4 % 2 == 0) try wr.writeAll("frag1 = [{ fragment = \"frag 0.x\" }, { text = \"z\" }]\n");
            }
            const source = w.written();
            const g1 = try print_helpers.inputFromSource(source, a);
            const text1 = try print_helpers.formatGrammar(g1, a);
            const g2 = try print_helpers.inputFromSource(text1, a);
            const text2 = try print_helpers.formatGrammar(g2, a);
            try testing.expectEqualStrings(text1, text2);
            const d1 = g1.declared;
            const d2 = g2.declared;
            try testing.expectEqual(d1.preset_name == null, d2.preset_name == null);
            if (d1.preset_name) |n1| try testing.expectEqualStrings(n1, d2.preset_name.?);
            try testing.expectEqual(d1.removes.len, d2.removes.len);
            for (d1.removes, d2.removes) |r1, r2| try testing.expectEqualStrings(r1, r2);
            try testing.expectEqual(d1.kinds.len, d2.kinds.len);
            for (d1.kinds, d2.kinds) |k1, k2| {
                try testing.expectEqualStrings(k1.name, k2.name);
                try testing.expectEqual(k1.class == null, k2.class == null);
                if (k1.class) |c1| try testing.expectEqual(c1, k2.class.?);
                try testing.expect(partsEqualTp(k1.part, k2.part));
            }
            try testing.expectEqual(d1.frags.len, d2.frags.len);
            for (d1.frags, d2.frags) |f1, f2| {
                try testing.expectEqualStrings(f1.name, f2.name);
                try testing.expect(partsEqualTp(f1.part, f2.part));
            }
            try testing.expectEqual(g1.grammar.tokens.kinds.len, g2.grammar.tokens.kinds.len);
            for (g1.grammar.tokens.kinds, g2.grammar.tokens.kinds) |k1, k2| {
                try testing.expectEqualStrings(k1.name, k2.name);
                try testing.expectEqual(k1.class, k2.class);
                try testing.expectEqual(k1.class_declared, k2.class_declared);
                try testing.expectEqual(k1.origin, k2.origin);
            }
            try testing.expectEqual(g1.grammar.tokens.frags.len, g2.grammar.tokens.frags.len);
            for (g1.grammar.tokens.frags, g2.grammar.tokens.frags) |f1, f2| {
                try testing.expectEqualStrings(f1.name, f2.name);
                try testing.expect(partsEqualTp(f1.part, f2.part));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: char-set spec with literal backslash and dash round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["fn"]
        \\
        \\[tokens]
        \\word = { match = [{ one_of = "a-z\\-" }, { zero_or_more = "a-z0-9_\\-\\\\" }] }
        \\
    , arena.allocator());
}

test "formatGrammar: literal dash between other items stays a literal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["fn"]
        \\
        \\[tokens]
        \\word = { match = [{ one_of = "!\\-a" }, { zero_or_more = "!\\-a" }] }
        \\
    , arena.allocator());
}

test "formatGrammar: newline and DEL in a char-set spec round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["fn"]
        \\
        \\[tokens]
        \\word = { match = [{ one_of = "a\n\u007F" }, { zero_or_more = "a\u007F-\u007F" }] }
        \\
    , arena.allocator());
}

test "formatGrammar: a code-point range crossing 0x80 renders as one loadable range" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try token_parts.compileCharSet(a, "~-\xc2\x81");
    const declared = token_vocab.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{.{ .name = "w", .class = null, .part = .{ .seq = &.{ .{ .one_of = set }, .{ .zero_or_more = set } } } }}, .frags = &.{} };
    const g = Grammar{
        .comments = presetComments(),
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{.{
            .type_name = "t",
            .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
            .captures = &.{},
        }},
        .blocks = .{},
    };
    // One range over code points: the printer has no split at 0x80.
    const text = try print_helpers.formatGrammar(.{ .grammar = g, .declared = declared }, a);
    try testing.expect(std.mem.indexOf(u8, text, "\"~-\xc2\x81\"") != null);
    const back = try parseGrammar(text, a);
    try testing.expectEqualSlices(token_parts.CpRange, set.ranges, back.tokens.kinds[0].part.seq[0].one_of.ranges);
}

test "formatGrammar: DEL in a string renders escaped and round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t\u007Fx"
        \\sequence = ["fn"]
        \\
    , arena.allocator());
    try testing.expect(std.mem.indexOfScalar(u8, text, 0x7F) == null);
}

// Feature: formatGrammar escaping, Property 12: round-trip preservation of
// char-set specs and strings. Source bytes cover `-`, `\`, `"`, control bytes
// and DEL; the set also gets one range.
test "property: formatGrammar round-trips char-set specs and strings" {
    const tricky = "a-z\\\"\x00\x01\x08\x09\x0a\x1f\x7f!~ 0";
    const str_gen = comptime gen.string(.{ .min_len = 1, .max_len = 8, .charset = .custom, .custom_chars = tricky });
    const gen_in = comptime gen.tuple3(
        []const u8,
        []const u8,
        struct { u8, u8 },
        str_gen,
        str_gen,
        gen.tuple2(u8, u8, gen.intRange(u8, 0, 127), gen.intRange(u8, 0, 127)),
    );
    try minish.check(testing.allocator, gen_in, struct {
        fn prop(input: struct { []const u8, []const u8, struct { u8, u8 } }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const lits, const text, const range = input;
            var cc = token_parts.CharClass{};
            cc.set('a');
            for (lits) |b| cc.set(b);
            if (range[0] <= range[1]) {
                for (range[0]..@as(usize, range[1]) + 1) |b| cc.set(@intCast(b));
            }
            const set = try set_helpers.ofClass(a, cc);
            const declared = token_vocab.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{
                .{ .name = "w", .class = null, .part = .{ .seq = &.{ .{ .one_of = set }, .{ .zero_or_more = set } } } },
                .{ .name = "d", .class = null, .part = .{ .seq = &.{ .{ .text = text }, .{ .until = .{ .close = lits, .escape = lits[0] } } } } },
                .{ .name = "l", .class = null, .part = .{ .choice = &.{ &.{.{ .text = text }}, &.{.{ .text = lits }} } } },
                .{ .name = "n", .class = null, .part = .{ .seq = &.{ .{ .one_of = set }, .{ .zero_or_more = set }, .{ .optional = &.{.{ .text = lits[0..1] }} }, .{ .optional = &.{.{ .one_of = set }} } } } },
            }, .frags = &.{} };
            const g = Grammar{
                .comments = presetComments(),
                .language = null,
                .keyword_table = &.{},
                .patterns = &.{.{
                    .type_name = text,
                    .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "x", .position = 0 } } }},
                    .captures = &.{.{ .field_name = "x", .position = 0, .separator = lits }},
                }},
                .blocks = .{},
            };
            const text1 = try print_helpers.formatGrammar(.{ .grammar = g, .declared = declared }, a);
            const back = try parseGrammar(text1, a);
            try testing.expectEqualStrings(text1, try print_helpers.formatGrammar(try print_helpers.inputFromSource(text1, a), a));
            try testing.expectEqualStrings(text, back.patterns[0].type_name);
            try testing.expectEqualStrings(lits, back.patterns[0].captures[0].separator.?);
            const kinds = back.tokens.kinds;
            try testing.expectEqual(@as(usize, 4), kinds.len);
            try testing.expectEqualStrings("w", kinds[0].name);
            try testing.expectEqualStrings("d", kinds[1].name);
            try testing.expectEqualStrings("l", kinds[2].name);
            try testing.expectEqualStrings("n", kinds[3].name);
        }
    }.prop, .{ .num_runs = 200 });
}

test "parseGrammar: extent validation errors" {
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
        \\close = "}"
        \\terminator = "."
    , error.ExtentModeConflict);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
    , error.ExtentNoMode);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
    , error.ExtentIncompleteBalanced);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = ""
        \\open = "{"
        \\close = "}"
    , error.InvalidExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\terminator = ""
    , error.InvalidExtentDelimiter);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
        \\close = "}"
        \\at_column = 0
    , error.ExtentAtColumnWithoutTerminator);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\terminator = "."
        \\at_column = 70000
    , error.InvalidExtentAtColumn);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "n"
        \\open = "{"
        \\close = "}"
    , error.DuplicateExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.extent]]
        \\field = "args"
        \\open = "{"
        \\close = "}"
    , error.DuplicateExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "a"
        \\open = "{"
        \\close = "}"
        \\
        \\[[patterns.extent]]
        \\field = "b"
        \\terminator = "."
    , error.TooManyExtentTables);
}

// Feature: region-extent, Property 12: Malformed extent tables are rejected at
// load time
test "property: malformed extent tables are rejected at load time" {
    const bad_tables = [_][]const u8{
        "open = \"{\"\nclose = \"}\"\nterminator = \".\"",
        "field = \"x\"",
        "field = \"x\"\nopen = \"{\"",
        "field = \"\"\nopen = \"{\"\nclose = \"}\"",
        "field = \"x\"\nterminator = \"\"",
        "field = \"x\"\nopen = \"{\"\nclose = \"}\"\nat_column = 0",
        "field = \"x\"\nterminator = \".\"\nat_column = 70000",
        "field = \"x\"\nterminator = \".\"\nat_column = -1",
    };
    const idx_gen = gen.intRange(u8, 0, bad_tables.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n\n[[patterns.extent]]\n{s}\n", .{bad_tables[idx]});
            const result = parseGrammar(source, alloc);
            if (result) |g| {
                try testing.expect(g.patterns[0].extent == null);
            } else |e| {
                switch (e) {
                    error.ExtentModeConflict,
                    error.ExtentNoMode,
                    error.ExtentIncompleteBalanced,
                    error.InvalidExtentField,
                    error.InvalidExtentDelimiter,
                    error.ExtentAtColumnWithoutTerminator,
                    error.InvalidExtentAtColumn,
                    error.DuplicateExtentField,
                    => {},
                    else => return e,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 13: Extent values are grammar-driven (round-
// trip half)
test "property: extent tables round-trip unchanged" {
    const text_gen = gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric });
    try minish.check(testing.allocator, text_gen, struct {
        fn prop(tok: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n\n[[patterns.extent]]\nfield = \"n\"\nopen = \"{s}\"\nclose = \"{s}\"\n", .{ tok, tok });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);
            const a = grammar.patterns[0].extent.?;
            const b = re.patterns[0].extent.?;
            try testing.expectEqualStrings(a.field, b.field);
            try testing.expect(a.mode == .balanced and b.mode == .balanced);
            try testing.expectEqualStrings(a.mode.balanced.open, b.mode.balanced.open);
            try testing.expectEqualStrings(a.mode.balanced.close, b.mode.balanced.close);
        }
    }.prop, .{ .num_runs = 100 });
}
// Spec loader-typed-accessors, task 1 (Property 2: Preservation). These pin the
// loader's behavior on valid grammars and on the already-guarded error sites as
// it was before the typed-accessor work; they must pass unchanged afterwards.
const char_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"$n:IDENTIFIER\"]\n";
const plain_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\n";
fn expectLoadErrorWith(expected: GrammarError, head: []const u8, pattern: []const u8, tail: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source = try std.fmt.allocPrint(arena.allocator(), "{s}{s}{s}", .{ head, pattern, tail });
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}
test "characterize: omitted optional keys load as before" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(plain_pat, a);
    const g = input.grammar;
    try testing.expect(g.language == null);
    try testing.expectEqual(@as(usize, 0), g.extensions.len);
    try testing.expectEqual(@as(usize, 0), input.keyword_categories.len);
    try testing.expectEqual(@as(usize, 0), g.keyword_table.len);
    try testing.expect(g.blocks.open == null and g.blocks.close == null);
    try testing.expect(input.declared.kinds.len == 0 and input.declared.preset_name == null);
    try testing.expectEqual((EvidenceWeights{}).keyword, g.weights.keyword);
    try testing.expectEqual((EvidenceWeights{}).relaxed_keyword, g.weights.relaxed_keyword);
    try testing.expectEqual(@as(usize, 2), g.comments.line_prefixes.len);
    try testing.expectEqualStrings("/*", g.comments.block_open.?);
    const p = g.patterns[0];
    try testing.expect(p.position == null and p.extent == null);
    try testing.expectEqual(@as(f32, 1.0), p.prior);
    try testing.expectEqual(@as(usize, 0), p.constraints.len);
    try testing.expectEqual(@as(usize, 0), p.captures.len);
    try testing.expectEqual(@as(usize, 0), p.count_specs.len);
}
test "characterize: omitted keys inside present sections load as before" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // [language] without name or extensions.
    const g1 = try parseGrammar("[language]\n" ++ plain_pat, a);
    try testing.expect(g1.language == null);
    try testing.expectEqual(@as(usize, 0), g1.extensions.len);
    // [blocks] with only open.
    const g2 = try parseGrammar("[blocks]\nopen = \"{\"\n" ++ plain_pat, a);
    try testing.expectEqualStrings("{", g2.blocks.open.?);
    try testing.expect(g2.blocks.close == null);
    // Empty [comments] overrides the default with no recognition.
    const g3 = try parseGrammar("[comments]\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g3.comments.line_prefixes.len);
    try testing.expect(g3.comments.block_open == null and g3.comments.block_close == null);
    // Partial [weights] keeps defaults for the omitted keys.
    const g4 = try parseGrammar("[weights]\nkeyword = 0.25\n" ++ plain_pat, a);
    try testing.expectEqual(@as(f32, 0.25), g4.weights.keyword);
    try testing.expectEqual((EvidenceWeights{}).identifier, g4.weights.identifier);
    // Integer weights and priors load as numbers.
    const g5 = try parseGrammar("[weights]\nsymbol = 1\n\n[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\nprior = 2\n", a);
    try testing.expectEqual(@as(f32, 1.0), g5.weights.symbol);
    try testing.expectEqual(@as(f32, 2.0), g5.patterns[0].prior);
    // Constraint without field at depth > 0, pattern with position.
    const g6 = try parseGrammar(plain_pat ++ "position = \"start\"\n\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = [\"x\"]\n", a);
    try testing.expect(g6.patterns[0].position.? == .start);
    try testing.expect(g6.patterns[0].constraints[0].field == null);
    try testing.expectEqual(@as(u8, 1), g6.patterns[0].constraints[0].depth);
    // Extent terminator without at_column.
    const g7 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\n", a);
    try testing.expect(g7.patterns[0].extent.?.mode.terminator.at_column == null);
    // Tokens: an until span without escape, a run shape without a continue part.
    const g8 = try parseGrammar("[tokens]\ns = { match = [{ text = \"'\" }, { until = \"'\" }] }\nw = { match = [{ one_of = \"a-z\" }, { zero_or_more = \"a-z\" }] }\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 2), g8.tokens.kinds.len);
}
test "characterize: guarded rows keep their variant (extensions, comments, weights, prior)" {
    // Row 3: [language] extensions.
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = \"erl\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = [\"\"]\n\n", plain_pat, "");
    // Row 30: [comments] line.
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments]\nline = \"//\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments]\nline = [1]\n\n", plain_pat, "");
    // Row 32: [comments] block_open / block_close.
    try expectLoadErrorWith(error.InvalidCommentBlockType, "[comments]\nblock_open = 1\nblock_close = \"*/\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentBlockType, "[comments]\nblock_open = \"/*\"\nblock_close = 1\n\n", plain_pat, "");
    // Row 34: [weights].
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nkeyword = \"x\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nidentifier = true\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nsymbol = -1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nrelaxed_keyword = [1]\n\n", plain_pat, "");
    // Row 21: prior.
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = \"x\"\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = 0\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = 2.5\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = true\n");
}
test "characterize: guarded rows keep their variant (tokens)" {
    // Row 8: [tokens] entries and recognizer fields.
    try expectLoadErrorWith(error.InvalidTokenSection, "[tokens]\na = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { continue = \"a\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { start = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { start = \"\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { start = \"a\", continue = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = 1, close = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"\", close = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\", close = \"'\", escape = \"ab\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\", close = \"'\", escape = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = \"x\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = []\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = [\"\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.AmbiguousPart, "[tokens.a]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = [\"x\"]\nchar_class_run = { start = \"a\" }\n\n", plain_pat, "");
}
test "characterize: guarded rows keep their variant (capture, count, extent)" {
    // Row 15: [[patterns.capture]].
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = 1\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"\"\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nseparator = 1\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nseparator = \"\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nsuffix = \"123456789\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nsuffix = 1\n");
    try expectLoadErrorWith(error.UnknownCaptureField, "", char_pat, "\n[[patterns.capture]]\nfield = \"zz\"\nsuffix = \"!\"\n");
    // Row 17: [[patterns.count]].
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = 1\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = 1\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \"\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\nseparator = \"123456789\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\nseparator = 1\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\n");
    // Row 19: [[patterns.extent]].
    try expectLoadErrorWith(error.InvalidExtentField, "", plain_pat, "\n[[patterns.extent]]\nfield = 1\nopen = \"{\"\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentField, "", plain_pat, "\n[[patterns.extent]]\nopen = \"{\"\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = 1\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \"\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nopen = 1\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nopen = \"{\"\nclose = 1\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = \"0\"\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = -1\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 65536\n");
    // Boundary values stay valid.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g0 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 0\n", a);
    try testing.expectEqual(@as(?u16, 0), g0.patterns[0].extent.?.mode.terminator.at_column);
    const g1 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 65535\n", a);
    try testing.expectEqual(@as(?u16, 65535), g1.patterns[0].extent.?.mode.terminator.at_column);
}
test "characterize: non-type errors do not move" {
    try expectGrammarError("[language]\nname = \"x\"\n", error.MissingPatterns);
    try expectGrammarError("[[patterns\n", error.InvalidToml);
    try expectGrammarError("[[patterns]]\ntype = \"t\"\nsequence = []\n", error.EmptyPatternSequence);
    try expectLoadErrorWith(error.DeprecatedField, "", plain_pat, "exclude = [\"x\"]\n");
    try expectLoadErrorWith(error.DeprecatedField, "", plain_pat, "not_preceded_by = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = \"end\"\n");
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"only\"\ndepth = 1\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "\n[[patterns.constraints]]\ndepth = 1\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintField, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nfield = \"n\"\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintValues, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\n");
    try expectLoadErrorWith(error.InvalidConstraintValues, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = []\n");
    try expectGrammarError("[[patterns]]\ntype = \"t\"\nsequence = [\"$n\"]\n", error.InvalidCaptureFormat);
    try expectGrammarError("[[patterns]]\ntype = \"t\"\nsequence = [\"$n:IDENTIFIER(x)\"]\n", error.ParenthesizedCaptureParam);
    try expectGrammarError("[comments]\nblock_open = \"/*\"\n" ++ plain_pat, error.UnpairedBlockDelimiter);
    try expectGrammarError("[comments]\nline = [\"123456789\"]\n" ++ plain_pat, error.CommentPrefixTooLong);
}
test "characterize: a guarded fault is reported before a later unchecked fault" {
    // Language extensions (guarded) come before keywords (unchecked).
    try expectGrammarError("keywords = 1\n\n[language]\nextensions = 1\n\n" ++ plain_pat, error.InvalidExtensionsList);
    // Within one pattern: prior (guarded) is read before constraints (unchecked).
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = \"x\"\nconstraints = 1\n");
    // Position (named variant) is read before prior and constraints.
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = \"end\"\nprior = \"x\"\nconstraints = 1\n");
    // Count table (guarded) is read before extent (unchecked).
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "extent = 1\n\n[[patterns.count]]\nfield = 1\n");
}
// --- loader-typed-accessors, task 6: in-process property tests (after the fix) ---
// One row per audited key. `pre` precedes the `key = value` line, `post` follows
// it, so every row builds a complete grammar. `path` is the diagnostic path of
// the key when a wrong value is reported as `WrongValueType`; rows that keep an
// existing variant leave it empty. `valid` is a correctly typed, in-range value.
const WrongExpected = enum { string, string_array, table, table_array, boolean, integer, number };
const TypedSite = struct {
    pre: []const u8,
    key: []const u8,
    post: []const u8,
    expected: WrongExpected,
    path: []const u8,
    valid: []const u8,
};
const ext_pre = plain_pat ++ "[[patterns.extent]]\nfield = \"b\"\nterminator = \".\"\n";
const typed_sites = [_]TypedSite{
    .{ .pre = "", .key = "language", .post = plain_pat, .expected = .table, .path = "language", .valid = "{ name = \"x\" }" },
    .{ .pre = "[language]\n", .key = "name", .post = plain_pat, .expected = .string, .path = "[language] name", .valid = "\"x\"" },
    .{ .pre = "", .key = "keywords", .post = plain_pat, .expected = .table, .path = "keywords", .valid = "{ function = [\"fn\"] }" },
    .{ .pre = "[keywords]\n", .key = "function", .post = plain_pat, .expected = .string_array, .path = "[keywords] function", .valid = "[\"fn\"]" },
    .{ .pre = "", .key = "tokens", .post = plain_pat, .expected = .table, .path = "tokens", .valid = "{ ident = { one_of = \"a-z\" } }" },
    .{ .pre = "", .key = "blocks", .post = plain_pat, .expected = .table, .path = "blocks", .valid = "{ open = \"{\", close = \"}\" }" },
    .{ .pre = "[blocks]\n", .key = "open", .post = plain_pat, .expected = .string, .path = "[blocks] open", .valid = "\"{\"" },
    .{ .pre = "", .key = "comments", .post = plain_pat, .expected = .table, .path = "comments", .valid = "{ line = [\"#\"] }" },
    .{ .pre = "", .key = "weights", .post = plain_pat, .expected = .table, .path = "weights", .valid = "{ keyword = 0.5 }" },
    .{ .pre = "[weights]\n", .key = "keyword", .post = plain_pat, .expected = .number, .path = "", .valid = "0.5" },
    .{ .pre = "[[patterns]]\n", .key = "type", .post = "sequence = [\"(\"]\n", .expected = .string, .path = "patterns[].type", .valid = "\"t\"" },
    .{ .pre = "[[patterns]]\ntype = \"t\"\n", .key = "sequence", .post = "", .expected = .string_array, .path = "patterns[].sequence", .valid = "[\"(\"]" },
    .{ .pre = plain_pat, .key = "capture", .post = "", .expected = .table_array, .path = "patterns[].capture", .valid = "[]" },
    .{ .pre = plain_pat, .key = "count", .post = "", .expected = .table_array, .path = "patterns[].count", .valid = "[{ field = \"n\", open = \"(\", close = \")\", separator = \",\" }]" },
    .{ .pre = plain_pat, .key = "extent", .post = "", .expected = .table_array, .path = "patterns[].extent", .valid = "[{ field = \"b\", terminator = \".\" }]" },
    .{ .pre = plain_pat, .key = "constraints", .post = "", .expected = .table_array, .path = "patterns[].constraints", .valid = "[{ type = \"not\", depth = 1, values = [\"x\"] }]" },
    .{ .pre = plain_pat, .key = "position", .post = "", .expected = .string, .path = "", .valid = "\"start\"" },
    .{ .pre = plain_pat, .key = "prior", .post = "", .expected = .number, .path = "", .valid = "1.0" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\nvalues = [\"x\"]\n", .key = "depth", .post = "", .expected = .integer, .path = "", .valid = "1" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nvalues = [\"x\"]\n", .key = "field", .post = "", .expected = .string, .path = "", .valid = "\"x\"" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\n", .key = "values", .post = "", .expected = .string_array, .path = "", .valid = "[\"x\"]" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ndepth = 1\nvalues = [\"x\"]\n", .key = "type", .post = "", .expected = .string, .path = "", .valid = "\"not\"" },
    .{ .pre = ext_pre, .key = "at_column", .post = "", .expected = .integer, .path = "", .valid = "5" },
};
const WrongKind = enum { int, negative, too_large, float, boolean, string, array, table };
const wrong_kind_text = [_][]const u8{ "1", "-1", "99999999999", "1.5", "true", "\"s\"", "[1]", "{ a = 1 }" };

/// True when `kind` is a different TOML tag than the site expects, or an
/// integer outside the site's range. Valid or unjudgeable values return false.
fn isWrongForSite(site: TypedSite, kind: WrongKind) bool {
    return switch (site.expected) {
        .string => kind != .string,
        .string_array, .table_array => true,
        .table => kind != .table,
        .boolean => kind != .boolean,
        .integer => kind != .int,
        // Both TOML numbers load as a number; only the other tags are wrong.
        .number => switch (kind) {
            .boolean, .string, .array, .table => true,
            else => false,
        },
    };
}
fn buildSiteGrammar(alloc: std.mem.Allocator, site: TypedSite, value: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}{s} = {s}\n{s}", .{ site.pre, site.key, value, site.post });
}

// Feature: loader-typed-accessors, Property 1: a wrong type or range is a grammar error
// **Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.9**
test "property: wrong value at any audited site is a grammar error" {
    const pair_gen = comptime gen.tuple2(u8, u8, gen.intRange(u8, 0, typed_sites.len - 1), gen.intRange(u8, 0, wrong_kind_text.len - 1));
    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            const site = typed_sites[vals[0]];
            const kind: WrongKind = @enumFromInt(vals[1]);
            if (!isWrongForSite(site, kind)) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try buildSiteGrammar(alloc, site, wrong_kind_text[vals[1]]);
            var diag: Diagnostic = .{};
            if (parseGrammarDiag(source, alloc, &diag)) |_| {
                std.debug.print("accepted a wrong value: {s}\n", .{source});
                return error.TestUnexpectedResult;
            } else |err| {
                if (err == error.WrongValueType) {
                    testing.expectEqualStrings(site.path, diag.path()) catch |e| {
                        std.debug.print("grammar: {s}\n", .{source});
                        return e;
                    };
                }
            }
        }
    }.prop, .{ .num_runs = 600 });
}

// Feature: loader-typed-accessors, Property 2: valid values still load
// **Validates: Requirements 3.1, 3.2**
test "property: a correctly typed value loads at every audited site" {
    const site_gen = comptime gen.intRange(u8, 0, typed_sites.len - 1);
    try minish.check(testing.allocator, site_gen, struct {
        fn prop(idx: u8) !void {
            const site = typed_sites[idx];
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try buildSiteGrammar(alloc, site, site.valid);
            var diag: Diagnostic = .{};
            _ = parseGrammarDiag(source, alloc, &diag) catch |err| {
                std.debug.print("rejected a valid value ({s}): {s}\n", .{ @errorName(err), source });
                return err;
            };
        }
    }.prop, .{ .num_runs = 100 });
}

fn depthGrammar(alloc: std.mem.Allocator, depth: i64) ![]const u8 {
    // Depth 0 needs a `field`; every other depth must not have one.
    const field_line: []const u8 = if (depth == 0) "field = \"name\"\n" else "";
    return std.fmt.allocPrint(
        alloc,
        "[[patterns]]\ntype = \"t\"\nsequence = [\"$name:IDENTIFIER\"]\n[[patterns.constraints]]\ntype = \"not\"\ndepth = {d}\n{s}values = [\"x\"]\n",
        .{ depth, field_line },
    );
}
fn expectDepthRejected(alloc: std.mem.Allocator, depth: i64) !void {
    const source = try depthGrammar(alloc, depth);
    var diag: Diagnostic = .{};
    try testing.expectError(error.InvalidConstraintDepth, parseGrammarDiag(source, alloc, &diag));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "invalid constraint depth (expected an integer from 0 to 255)",
        diagnostics.grammarErrorDetail(error.InvalidConstraintDepth, &diag, &buf),
    );
}
const diagnostics = @import("../cli/diagnostics.zig");

// Feature: loader-typed-accessors, Property 2: integer boundary, no wrap or truncation
// **Validates: Requirements 2.4, 3.1**
test "property: constraint depth outside 0..255 is rejected with the range message" {
    const neg_gen = comptime gen.intRange(i64, -100000, -1);
    try minish.check(testing.allocator, neg_gen, struct {
        fn prop(depth: i64) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            try expectDepthRejected(arena.allocator(), depth);
        }
    }.prop, .{ .num_runs = 100 });
    const big_gen = comptime gen.intRange(i64, 256, 1 << 40);
    try minish.check(testing.allocator, big_gen, struct {
        fn prop(depth: i64) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            try expectDepthRejected(arena.allocator(), depth);
        }
    }.prop, .{ .num_runs = 100 });
    // Edges, including values that would wrap if truncated to u8 (256 -> 0, 511 -> 255).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]i64{ -1, 256, 257, 511, 65536, std.math.maxInt(i64), std.math.minInt(i64) + 1 }) |d| {
        try expectDepthRejected(arena.allocator(), d);
    }
}
test "property: constraint depth inside 0..255 loads with exactly that depth" {
    const depth_gen = comptime gen.intRange(u8, 0, 255);
    try minish.check(testing.allocator, depth_gen, struct {
        fn prop(depth: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try depthGrammar(alloc, depth);
            const g = try parseGrammar(source, alloc);
            try testing.expectEqual(@as(usize, 1), g.patterns[0].constraints.len);
            try testing.expectEqual(depth, g.patterns[0].constraints[0].depth);
        }
    }.prop, .{ .num_runs = 256 });
}

// Feature: loader-typed-accessors, Property 2: check order is unchanged by the fix
// **Validates: Requirements 3.2**
test "order of checks: a guarded fault wins over a later wrong-typed value" {
    // Constraint `type` (guarded) is read before `depth`, `field` and `values`.
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "[[patterns.constraints]]\ntype = \"bad\"\ndepth = \"x\"\nfield = 1\nvalues = 1\n");
    // Constraint `depth` is read before `field` and `values`.
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "[[patterns.constraints]]\ntype = \"not\"\ndepth = 300\nfield = 1\nvalues = 1\n");
    // Pattern `position` (guarded) is read before a non-array `constraints`.
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = 1\nconstraints = 1\n");
    // Language extensions (guarded) before a scalar `keywords` section.
    try expectGrammarError("keywords = 1\n\n[language]\nextensions = [1]\n\n" ++ plain_pat, error.InvalidExtensionsList);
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

// Feature: pattern-provenance, Req 2.2: `pattern` is a reserved event key, so a
// capture, count field or extent field cannot carry it.
test "parseGrammar: a count, extent or capture named pattern is rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const count_src =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER", "("]
        \\
        \\[[patterns.count]]
        \\field = "pattern"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    try testing.expectError(error.ReservedFieldName, parseGrammar(count_src, arena.allocator()));
    const extent_src =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "pattern"
        \\open = "{"
        \\close = "}"
    ;
    try testing.expectError(error.ReservedFieldName, parseGrammar(extent_src, arena.allocator()));
    const capture_src =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$pattern:IDENTIFIER"]
    ;
    try testing.expectError(error.ReservedCaptureName, parseGrammar(capture_src, arena.allocator()));
}
test "parseGrammar: a capture, count, extent or leading-comment field named block_end loads" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const types = @import("types.zig");
    try testing.expect(!types.isReservedEventKey("block_end"));
    try testing.expect(types.isReservedEventKey("block_start"));
    const capture = try parseGrammar("[[patterns]]\ntype = \"fn\"\nsequence = [\"fn\", \"$block_end:IDENTIFIER\"]\n", a);
    try testing.expectEqualStrings("block_end", capture.patterns[0].captures[0].field_name);
    const count = try parseGrammar(plain_pat ++ "\n[[patterns.count]]\nfield = \"block_end\"\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n", a);
    try testing.expectEqual(@as(usize, 1), count.patterns[0].count_specs.len);
    const extent = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"block_end\"\nopen = \"{\"\nclose = \"}\"\n", a);
    try testing.expect(extent.patterns[0].extent != null);
    const lead = try parseGrammar(kinds_head ++ doc_pat ++ "\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"block_end\"\n", a);
    try testing.expectEqual(@as(usize, 1), lead.patterns[0].comment_runs.len);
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

test "parseGrammar: new-form [tokens] section loads" {
    const source =
        \\[language]
        \\name = "t"
        \\extensions = [".t"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[tokens]
        \\extends = "c_family"
        \\remove = ["symbol"]
        \\num = { match = [{ one_or_more = "0-9" }], class = "number" }
        \\word = { one_of = "a-z" }
        \\
        \\[tokens.fragments]
        \\digits = { one_or_more = "0-9" }
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());
    try testing.expect(grammar.tokens.kinds.len != 0);
}

test "formatGrammar: fragment references print as references" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\[language]
        \\name = "t"
        \\extensions = [".t"]
        \\
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["w"]
        \\
        \\[tokens]
        \\w = { fragment = "run" }
        \\
        \\[tokens.fragments]
        \\run = { fragment = "wordrun" }
        \\wordrun = [{ one_of = "a-z" }, { zero_or_more = "a-z0-9_" }]
        \\
    ;
    const text = try expectFormatRoundTrip(src, a);
    try std.testing.expect(std.mem.indexOf(u8, text, "{ fragment = \"run\" }") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "{ fragment = \"wordrun\" }") != null);
}

// confidence-docs-and-keyword-lint task 1.1: relaxable() classifies element forms.
// Red until task 2.1 adds loader.relaxable (compile error counts as red).
test "relaxable: every parseSequenceElementK element form" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const vocab = try presetVocab(alloc);

    // Plain literal: keyword + exact text.
    {
        const res = try parseSequenceElementK("func", 0, alloc, &empty_vocab, &.{});
        try testing.expect(loader.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Optional literal: matcher is the same; optional flag does not change relaxability.
    {
        const res = try parseSequenceElementK("func?", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.is_optional);
        try testing.expect(loader.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // word:IDENTIFIER: exact-text identifier matcher (full match, not relaxed).
    {
        const res = try parseSequenceElementK("func:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!loader.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Punctuation literal.
    {
        const res = try parseSequenceElementK("(", 0, alloc, &vocab, &.{});
        try testing.expect(!loader.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Class wildcards (identifier / number / string).
    {
        const id = try parseSequenceElementK("identifier", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!loader.relaxable(id.element.matcher.kind, id.element.matcher.text));
        const num = try parseSequenceElementK("number", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!loader.relaxable(num.element.matcher.kind, num.element.matcher.text));
        const str = try parseSequenceElementK("string", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!loader.relaxable(str.element.matcher.kind, str.element.matcher.text));
    }
    // Vocabulary kind wildcard (named comment kind form).
    {
        const res = try parseSequenceElementK("line", 0, alloc, &empty_vocab, &.{"line"});
        try testing.expect(!loader.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Capture.
    {
        const res = try parseSequenceElementK("$name:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!loader.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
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
