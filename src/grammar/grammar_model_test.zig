const std = @import("std");
const testing = std.testing;

const grammar_model = @import("grammar_model.zig");
const minish = @import("minish");
const model = @import("grammar_model_test_helpers.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const types = @import("types.zig");

const GrammarModel = model.GrammarModel;

const hasOptional = model.hasOptional;
const hasCaptureMods = model.hasCaptureMods;
const hasCountNest = model.hasCountNest;
const hasBalancedExtent = model.hasBalancedExtent;
const hasTerminatorExtent = model.hasTerminatorExtent;
const hasConstraint = model.hasConstraint;
const hasEmbed = model.hasEmbed;
const hasLeadingComment = model.hasLeadingComment;

// Feature: grammar-model-core, Testing Strategy 3: the grammar-text generator
// draws every form the model needs and always produces a valid grammar.
test "property: the grammar-text generator produces valid grammars and every form" {
    var coverage = [_]minish.Coverage(GrammarModel){
        .{ .label = "optional element", .predicate = hasOptional },
        .{ .label = "capture with modifiers", .predicate = hasCaptureMods },
        .{ .label = "count with nest", .predicate = hasCountNest },
        .{ .label = "balanced extent", .predicate = hasBalancedExtent },
        .{ .label = "terminator extent", .predicate = hasTerminatorExtent },
        .{ .label = "constraint", .predicate = hasConstraint },
        .{ .label = "embed", .predicate = hasEmbed },
        .{ .label = "leading comment", .predicate = hasLeadingComment },
    };
    try minish.checkWithCoverage(testing.allocator, model.grammar_model_gen, struct {
        fn prop(m: GrammarModel) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const text = try model.renderGrammar(a, m);
            _ = try parseGrammar(text, a);
        }
    }.prop, &coverage, .{ .num_runs = 200 });
    for (coverage) |c| {
        if (c.hits == 0) std.debug.print("no hit for {s}\n", .{c.label});
        try testing.expect(c.hits > 0);
    }
}

// Feature: grammar-model-core, Property 1: Loading is deterministic under the model view
test "property: loading is deterministic under the model view" {
    try minish.check(testing.allocator, model.grammar_model_gen, struct {
        fn prop(m: GrammarModel) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const text = try model.renderGrammar(a, m);
            const m1 = try parseGrammar(text, a);
            const m2 = try parseGrammar(text, a);
            try testing.expect(types.deepEql(grammar_model.Grammar, m1, m2));
            const variant = try model.layoutVariant(a, text);
            const m3 = try parseGrammar(variant, a);
            try testing.expect(types.deepEql(grammar_model.Grammar, m1, m3));
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-model-core, Property 2: A change to a compared input changes the model
test "property: a change to a compared input changes the model" {
    try minish.check(testing.allocator, model.mutation_case_gen, struct {
        fn prop(c: model.MutationCase) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const before = try model.renderGrammar(a, c.grammar);
            const after = try model.renderGrammar(a, model.applyMutation(c.grammar, c.mutation));
            try testing.expect(!std.mem.eql(u8, before, after));
            const m1 = try parseGrammar(before, a);
            const m2 = try parseGrammar(after, a);
            if (types.deepEql(grammar_model.Grammar, m1, m2)) {
                std.debug.print("mutation {s} is not visible in the model\n", .{@tagName(c.mutation)});
                return error.MutationInvisible;
            }
        }
    }.prop, .{ .num_runs = 150 });
}
