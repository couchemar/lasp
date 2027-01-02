const grammar_model = @import("../grammar/grammar_model.zig");
const minish = @import("minish");
const shape = @import("shape.zig");
const std = @import("std");
const token_vocab = @import("../grammar/token_vocab.zig");
const tokenizer = @import("../parser/tokenizer.zig");

const empty_vocab: token_vocab.Vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} };
const testing = std.testing;
const gen = minish.gen;

const Element = grammar_model.SequenceElement;
const Category = shape.ShapeCategory;

fn word(text: []const u8) Element {
    return .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = text } } };
}

fn punct(text: []const u8) Element {
    return .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = text } } };
}

fn identCapture() Element {
    return .{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "n", .position = 0 } } };
}

fn kindWildcard(kind: tokenizer.TokenKind) Element {
    return .{ .matcher = .{ .kind = .{ .one = kind } } };
}

fn vocabKind(id: usize) Element {
    return .{ .matcher = .{ .kind = .{ .id = id } } };
}

fn pattern(sequence: []const Element) grammar_model.Pattern {
    return .{ .type_name = "t", .sequence = sequence, .captures = &.{} };
}

const test_kinds = [_]token_vocab.Kind{
    .{ .name = "span", .class = .string, .class_declared = false, .origin = .declared, .part = .{ .text = "'" }, .node = .{ .lit = "'" }, .program = .{ .insts = &.{}, .sets = &.{} } },
    .{ .name = "run", .class = .identifier, .class_declared = false, .origin = .declared, .part = .{ .one_of = .{} }, .node = .{ .class = .{} }, .program = .{ .insts = &.{}, .sets = &.{} } },
};

fn testVocab() token_vocab.Vocabulary {
    return .{ .kinds = &test_kinds, .frags = &.{}, .dispatch = .{} };
}

test "shapeCategory: one example per category" {
    const vocab = testVocab();
    try testing.expectEqual(Category.word, shape.shapeCategory(pattern(&.{ word("fn"), identCapture(), punct("(") }), &empty_vocab));
    try testing.expectEqual(Category.opseq, shape.shapeCategory(pattern(&.{ punct("("), punct(")") }), &empty_vocab));
    try testing.expectEqual(Category.@"struct", shape.shapeCategory(pattern(&.{ punct("["), kindWildcard(.string) }), &empty_vocab));
    try testing.expectEqual(Category.@"struct", shape.shapeCategory(pattern(&.{ kindWildcard(.number), punct(",") }), &empty_vocab));
    try testing.expectEqual(Category.@"struct", shape.shapeCategory(pattern(&.{ punct("="), vocabKind(0) }), &vocab));
    try testing.expectEqual(Category.sigil, shape.shapeCategory(pattern(&.{ punct("-"), identCapture() }), &empty_vocab));
    try testing.expectEqual(Category.generic, shape.shapeCategory(pattern(&.{ identCapture(), punct("(") }), &empty_vocab));
}

test "shapeCategory: a char-class vocabulary kind or a missing vocabulary is not struct" {
    const vocab = testVocab();
    try testing.expectEqual(Category.generic, shape.shapeCategory(pattern(&.{ punct("="), vocabKind(1) }), &vocab));
    try testing.expectEqual(Category.generic, shape.shapeCategory(pattern(&.{ punct("="), vocabKind(0) }), &empty_vocab));
    try testing.expectEqual(Category.generic, shape.shapeCategory(pattern(&.{ punct("="), vocabKind(9) }), &vocab));
}

test "shapeCategory: a string that touches no punctuation is generic" {
    try testing.expectEqual(Category.generic, shape.shapeCategory(pattern(&.{ identCapture(), kindWildcard(.string) }), &empty_vocab));
}

test "fallbackWeight: zero for generic, one otherwise" {
    try testing.expectEqual(@as(f32, 0.0), shape.fallbackWeight(.generic));
    try testing.expectEqual(@as(f32, 1.0), shape.fallbackWeight(.word));
    try testing.expectEqual(@as(f32, 1.0), shape.fallbackWeight(.opseq));
    try testing.expectEqual(@as(f32, 1.0), shape.fallbackWeight(.@"struct"));
    try testing.expectEqual(@as(f32, 1.0), shape.fallbackWeight(.sigil));
}

test "categoryName: the tag name" {
    try testing.expectEqualStrings("struct", shape.categoryName(.@"struct"));
    try testing.expectEqualStrings("opseq", shape.categoryName(.opseq));
}

/// Element shapes the generator draws from.
const Tag = enum { word, punct, ident_capture, string, number, span, run };

const tag_count = @typeInfo(Tag).@"enum".fields.len;

/// Test-local classifier written from the text of decision D4, over tags only.
fn classify(tags: []const Tag) Category {
    for (tags) |t| {
        if (t == .word) return .word;
    }
    for (tags, 0..) |t, i| {
        if (t == .punct and i + 1 < tags.len and tags[i + 1] == .punct) return .opseq;
    }
    for (tags, 0..) |t, i| {
        const is_struct_kind = t == .string or t == .number or t == .span;
        if (!is_struct_kind) continue;
        if (i > 0 and tags[i - 1] == .punct) return .@"struct";
        if (i + 1 < tags.len and tags[i + 1] == .punct) return .@"struct";
    }
    if (tags.len >= 2 and tags[0] == .punct and tags[1] == .ident_capture) return .sigil;
    return .generic;
}

fn elementFor(tag: Tag) Element {
    return switch (tag) {
        .word => word("kw"),
        .punct => punct(";"),
        .ident_capture => identCapture(),
        .string => kindWildcard(.string),
        .number => kindWildcard(.number),
        .span => vocabKind(0),
        .run => vocabKind(1),
    };
}

// Feature: pattern-specificity, Property 1: Shape categories follow the rules
test "property: shape categories follow the rules" {
    const seed_gen = comptime gen.intRange(u32, 0, 1_000_000);
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            var tags: [6]Tag = undefined;
            var elements: [6]Element = undefined;
            const len = rnd.intRangeAtMost(usize, 1, 6);
            for (0..len) |i| {
                tags[i] = @enumFromInt(rnd.uintLessThan(u8, tag_count));
                elements[i] = elementFor(tags[i]);
            }
            const vocab = testVocab();
            const got = shape.shapeCategory(pattern(elements[0..len]), &vocab);
            try testing.expectEqual(classify(tags[0..len]), got);
            const expected_weight: f32 = if (got == .generic) 0.0 else 1.0;
            try testing.expectEqual(expected_weight, shape.fallbackWeight(got));
        }
    }.prop, .{ .num_runs = 100 });
}
