const grammar_model_mod = @import("../grammar/grammar_model.zig");
const grammar_set = @import("grammar_set.zig");
const minish = @import("minish");
const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
const regions_cmd = @import("regions_cmd.zig");
const shape = @import("../evidence/shape.zig");
const std = @import("std");
const test_support = @import("../test_support.zig");

const testing = std.testing;
const gen = minish.gen;
const seed_gen = gen.intRange(u32, 0, 1_000_000);
const Sandbox = test_support.Sandbox;

const base_toml =
    \\[language]
    \\name = "sh"
    \\[[patterns]]
    \\type = "echo"
    \\sequence = ["echo", "$arg:IDENTIFIER"]
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", "("]
    \\[[patterns]]
    \\type = "call_again"
    \\sequence = ["$f:IDENTIFIER", "("]
;
// Same patterns, renamed `type`s and captures, a different order.
const alias_toml =
    \\[language]
    \\name = "sh"
    \\[[patterns]]
    \\type = "invoke"
    \\sequence = ["$name:IDENTIFIER", "("]
    \\[[patterns]]
    \\type = "print"
    \\sequence = ["echo", "$value:IDENTIFIER"]
;
const prose_toml =
    \\[language]
    \\role = "prose"
    \\name = "sh"
    \\[[patterns]]
    \\type = "sentence"
    \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
;
const solo_toml =
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", "("]
;

// Feature: region-discovery, Property 2 (CLI half): an alias grammar's
// patterns land in the classes of the grammar it copies; Property 4 (prose
// half): a prose-role grammar is never a candidate.
test "buildCandidates: alias classes, duplicate patterns and the prose role" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const grammars = [_]grammar_model_mod.Grammar{
        try parseGrammar(base_toml, a),
        try parseGrammar(alias_toml, a),
        try parseGrammar(prose_toml, a),
        try parseGrammar(solo_toml, a),
    };
    const set = try regions_cmd.buildCandidates(a, &grammars);
    try testing.expectEqual(@as(usize, 2), set.candidates.len);
    try testing.expectEqualSlices(u32, &.{ 0, 1 }, set.candidates[0].grammars);
    try testing.expectEqualSlices(u32, &.{3}, set.candidates[1].grammars);
    try testing.expectEqual(@as(?[]const u8, null), set.candidates[1].language);
    // `call_again` equals `call` within the grammar: one class for both.
    try testing.expectEqualSlices(u32, &.{ 0, 1, 1 }, set.class_of[0]);
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, set.class_of[1]);
    try testing.expectEqualSlices(u32, &.{0}, set.class_of[3]);
    for (set.candidates) |cand| {
        for (cand.grammars) |gi| try testing.expect(gi != 2);
    }
}

const token_pool = [_][]const u8{ "echo", "cd", "ls", "def", "for", "in", "import", "function", "x", "y", "(", ")", "{", "}", "=", ":", "'", "#", " ", " ", "\n", "\n" };

fn randomSource(rnd: std.Random, a: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..rnd.intRangeAtMost(usize, 0, 40)) |_| {
        try out.appendSlice(a, token_pool[rnd.uintLessThan(usize, token_pool.len)]);
        if (rnd.boolean()) try out.append(a, ' ');
    }
    return out.items;
}

fn jsonInt(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .integer => |i| i,
        else => null,
    };
}

const stage_one_grammars = [_][]const u8{
    "tests/fixtures/regions/grammars/bash.toml",
    "tests/fixtures/regions/grammars/js.toml",
    "tests/fixtures/regions/grammars/python.toml",
    "tests/fixtures/grammars/extent_brace.toml",
};

// Feature: region-discovery, Property 7: Stage 1 equals `parse`
test "property: stage 1 events equal parse --provenance --jsonl" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const io = testing.io;
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            var sb = try Sandbox.init(testing.allocator);
            defer sb.deinit();
            const source = try randomSource(rnd, a);
            try test_support.writeFixtureFile(sb.tmp.dir, io, "src.txt", source);
            const path = stage_one_grammars[rnd.uintLessThan(usize, stage_one_grammars.len)];
            const lg = try grammar_set.loadGrammarFile(io, a, path, grammar_set.fileBasename(path));
            const identity = try a.alloc(u32, lg.grammar.patterns.len);
            for (identity, 0..) |*c, i| c.* = @intCast(i);
            const ev = try regions_cmd.stageOne(a, lg, source, .{ .weights = null, .class_of = identity, .candidate = 0, .vis_lines = 3 });
            const result = try test_support.runLasp(a, &.{ "parse", "src.txt", "-g", path, "--provenance", "--jsonl" }, sb.active());
            try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
            var it = std.mem.tokenizeScalar(u8, result.stdout, '\n');
            var i: usize = 0;
            while (it.next()) |line| : (i += 1) {
                const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
                const obj = parsed.object;
                try testing.expect(i < ev.evidence.events.len);
                const e = ev.evidence.events[i];
                const pattern_index: usize = @intCast(jsonInt(obj, "pattern").?);
                const pattern = lg.grammar.patterns[pattern_index];
                try testing.expectEqual(jsonInt(obj, "start").?, @as(i64, @intCast(e.start)));
                try testing.expectEqual(jsonInt(obj, "line").?, @as(i64, e.line));
                try testing.expectEqual(@as(u32, @intCast(pattern_index)), e.class);
                try testing.expectEqual(shape.fallbackWeight(shape.shapeCategory(pattern, &lg.grammar.tokens)), e.weight);
                // Region_Bytes: the closed extent's end, else `end` (D12).
                const unclosed = obj.get("unclosed") != null;
                const region_end = if (!unclosed and pattern.extent != null)
                    jsonInt(obj, pattern.extent.?.field) orelse jsonInt(obj, "end").?
                else
                    jsonInt(obj, "end").?;
                try testing.expectEqual(region_end, @as(i64, @intCast(e.region_end)));
            }
            try testing.expectEqual(ev.evidence.events.len, i);
        }
    }.prop, .{ .num_runs = 100 });
}

test "stage 1: an event with an unclosed count and a closed extent paints start..end" {
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sb = try Sandbox.init(testing.allocator);
    defer sb.deinit();
    const toml =
        \\[keywords]
        \\function = ["fn"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.extent]]
        \\field = "body_end"
        \\open = "{"
        \\close = "}"
    ;
    try test_support.writeFixtureFile(sb.tmp.dir, io, "g.toml", toml);
    const path = try sb.join("g.toml");
    defer testing.allocator.free(path);
    const lg = try grammar_set.loadGrammarFile(io, a, path, "g.toml");
    const class_of = [_]u32{0};
    const source = "fn f ( a , b { }\n";
    const out = try regions_cmd.stageOne(a, lg, source, .{ .weights = null, .class_of = &class_of, .candidate = 0, .vis_lines = 3 });
    try testing.expectEqual(@as(usize, 1), out.evidence.events.len);
    // The extent closed at byte 16, but the count did not: Region_Bytes end at `end` (6).
    try testing.expectEqual(@as(usize, 6), out.evidence.events[0].region_end);
}

const param_choices = [_][]const u8{ "window=1", "window=5", "min_cov=0.5", "margin=0.3", "hysteresis=1", "tau_d=0.2", "vis_lines=2", "vis_share=0.8", "prose_share=0.4", "prose_win=0.7", "comment_weight=0", "class_hint=2", "boundary_hints=0" };

fn expectParamsEcho(echo: std.json.ObjectMap, args: []const []const u8) !void {
    var want: @import("../regions/types.zig").Params = .{};
    for (args) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=').?;
        inline for (std.meta.fields(@TypeOf(want))) |field| {
            if (std.mem.eql(u8, item[0..eq], field.name)) {
                @field(want, field.name) = switch (@typeInfo(field.type)) {
                    .int => try std.fmt.parseInt(field.type, item[eq + 1 ..], 10),
                    else => try std.fmt.parseFloat(field.type, item[eq + 1 ..]),
                };
            }
        }
    }
    try testing.expectEqual(@as(usize, std.meta.fields(@TypeOf(want)).len), echo.count());
    inline for (std.meta.fields(@TypeOf(want))) |field| {
        const v = echo.get(field.name).?;
        switch (@typeInfo(field.type)) {
            .int => try testing.expectEqual(@as(i64, @field(want, field.name)), v.integer),
            else => {
                const got: f64 = switch (v) {
                    .float => |f| f,
                    .integer => |n| @floatFromInt(n),
                    else => return error.TestUnexpectedResult,
                };
                try testing.expect(@abs(got - @as(f64, @field(want, field.name))) < 0.006);
            },
        }
    }
}

// Feature: region-discovery, Property 6: Output is well-formed and deterministic
test "property: regions output is well-formed, deterministic and echoes the params" {
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const io = testing.io;
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            var sb = try Sandbox.init(testing.allocator);
            defer sb.deinit();
            try test_support.writeFixtureFile(sb.tmp.dir, io, "src.txt", try randomSource(rnd, a));
            var args: std.ArrayList([]const u8) = .empty;
            try args.appendSlice(a, &.{ "regions", "src.txt", "--grammar-dir", "tests/fixtures/regions/grammars" });
            var chosen: std.ArrayList([]const u8) = .empty;
            for (0..rnd.intRangeAtMost(usize, 0, 3)) |_| {
                const p = param_choices[rnd.uintLessThan(usize, param_choices.len)];
                try chosen.append(a, p);
                try args.appendSlice(a, &.{ "--param", p });
            }
            const wrapped = try test_support.runLasp(a, args.items, sb.active());
            try args.appendSlice(a, &.{ "--jsonl", "--evidence" });
            const first = try test_support.runLasp(a, args.items, sb.active());
            const second = try test_support.runLasp(a, args.items, sb.active());
            try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, first.term);
            try testing.expectEqualStrings(first.stdout, second.stdout);

            const Kind = enum { params, region, evidence };
            var last: Kind = .params;
            var it = std.mem.splitScalar(u8, first.stdout, '\n');
            var n: usize = 0;
            while (it.next()) |line| {
                if (line.len == 0) {
                    // Only the final newline leaves an empty tail.
                    try testing.expect(it.peek() == null);
                    continue;
                }
                const value = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
                const kind = std.meta.stringToEnum(Kind, value.object.get("kind").?.string).?;
                if (n == 0) {
                    try testing.expectEqual(Kind.params, kind);
                    try expectParamsEcho(value.object.get("params").?.object, chosen.items);
                } else {
                    try testing.expect(kind != .params);
                    try testing.expect(@intFromEnum(kind) >= @intFromEnum(last));
                }
                try testing.expectEqualStrings("src.txt", value.object.get("file").?.string);
                last = kind;
                n += 1;
            }

            try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, wrapped.term);
            const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, wrapped.stdout, .{});
            for ([_][]const u8{ "file", "params", "weights", "stale_grammars", "regions" }) |key| {
                try testing.expect(doc.object.get(key) != null);
            }
            try testing.expectEqual(@as(usize, 5), doc.object.count());
            try expectParamsEcho(doc.object.get("params").?.object, chosen.items);
        }
    }.prop, .{ .num_runs = 100 });
}

test "regions reads .lasp/weights.toml when present, else uses the shape fallback" {
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sb = try Sandbox.init(testing.allocator);
    defer sb.deinit();
    const args = [_][]const u8{ "regions", "tests/fixtures/regions/sources/heredoc.sh", "--grammar-dir", "tests/fixtures/regions/grammars", "--jsonl" };
    const before = try test_support.runLasp(a, &args, sb.active());
    try testing.expect(std.mem.indexOf(u8, before.stdout, "\"weights\":\"shape\",\"stale_grammars\":[]") != null);
    const table = try std.Io.Dir.cwd().readFileAlloc(io, "tests/fixtures/regions/weights/calibrated.toml", a, .limited(1 << 20));
    try sb.tmp.dir.createDir(io, ".lasp", .default_dir);
    try test_support.writeFixtureFile(sb.tmp.dir, io, ".lasp/weights.toml", table);
    const after = try test_support.runLasp(a, &args, sb.active());
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, after.term);
    try testing.expect(std.mem.indexOf(u8, after.stdout, "\"weights\":\".lasp/weights.toml\",\"stale_grammars\":[]") != null);
}

test "a prose-role grammar never appears as a candidate in the output" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try test_support.runLasp(a, &.{ "regions", "tests/fixtures/regions/sources/prose.md", "--grammar-dir", "tests/fixtures/regions/grammars_prose", "--jsonl", "--evidence" }, null);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try testing.expect(std.mem.indexOf(u8, result.stdout, "\"outcome\":\"prose\"") != null);
    try testing.expect(std.mem.indexOf(u8, result.stdout, "prose.toml") == null);
    try testing.expect(std.mem.indexOf(u8, result.stdout, "\"candidates\":[]") != null);
}

// ---- grammar-model-core, Property 3 ----------------------------------------

const grammar_model = @import("../grammar/grammar_model_test_helpers.zig");
const grammar_types = @import("../grammar/types.zig");
const reference = @import("regions_equivalence_reference_test_helpers.zig");

const Relation = enum { same, mutated, independent };

const PatternCase = struct {
    a: grammar_model.GrammarModel,
    b: grammar_model.GrammarModel,
    mutation: grammar_model.Mutation,
    relation: Relation,
};

const pattern_case_gen = gen.structure(PatternCase, .{
    .a = grammar_model.grammar_model_gen,
    .b = grammar_model.grammar_model_gen,
    .mutation = gen.enumValue(grammar_model.Mutation),
    .relation = gen.enumValue(Relation),
});

/// The mutations the equivalence view ignores: labels and selection hints.
fn isLabelMutation(m: grammar_model.Mutation) bool {
    return m == .capture or m == .type or m == .prior;
}

fn predictsEqual(c: PatternCase) bool {
    return c.relation == .same or (c.relation == .mutated and isLabelMutation(c.mutation));
}

fn predictsUnequal(c: PatternCase) bool {
    return c.relation == .mutated and !isLabelMutation(c.mutation);
}

// Feature: grammar-model-core, Property 3: The equivalence view equals the old samePattern
test "property: the equivalence view equals the old samePattern" {
    var coverage = [_]minish.Coverage(PatternCase){
        .{ .label = "equal result", .predicate = predictsEqual },
        .{ .label = "unequal result", .predicate = predictsUnequal },
    };
    try minish.checkWithCoverage(testing.allocator, pattern_case_gen, struct {
        fn prop(c: PatternCase) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const b_model = switch (c.relation) {
                .same => c.a,
                .mutated => grammar_model.applyMutation(c.a, c.mutation),
                .independent => c.b,
            };
            const ta = try grammar_model.renderGrammar(a, c.a);
            const tb = try grammar_model.renderGrammar(a, b_model);
            const pa = (try parseGrammar(ta, a)).patterns[0];
            const pb = (try parseGrammar(tb, a)).patterns[0];
            const got = regions_cmd.samePattern(pa, pb);
            const want = reference.samePattern(pa, pb);
            try testing.expectEqual(want, got);
            switch (c.relation) {
                .same => try testing.expect(got),
                .mutated => if (isLabelMutation(c.mutation)) {
                    try testing.expect(got);
                } else {
                    try testing.expect(!got);
                },
                .independent => {},
            }
        }
    }.prop, &coverage, .{ .num_runs = 300 });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
}

// ---- grammar-model-core, Property 4 ----------------------------------------

/// A change to one key of a generated pattern grammar. Label changes add or
/// remove a table or rename a label; structure changes move what the pattern
/// matches.
const Change = enum {
    type_name,
    capture_name,
    position,
    prior,
    constraint,
    embed,
    leading_comment,
    optional,
    literal,
    count_key,
    extent_key,
};

fn isLabelChange(c: Change) bool {
    return switch (c) {
        .type_name, .capture_name, .position, .prior, .constraint, .embed, .leading_comment => true,
        .optional, .literal, .count_key, .extent_key => false,
    };
}

fn applyChange(m: grammar_model.GrammarModel, c: Change) grammar_model.GrammarModel {
    var out = m;
    switch (c) {
        .type_name => out.type_name = grammar_model.nextEnum(grammar_model.TypePick, m.type_name),
        .capture_name => out.capture_name = grammar_model.nextEnum(grammar_model.CaptureName, m.capture_name),
        .position => out.position_start = !m.position_start,
        .prior => out.prior = grammar_model.nextEnum(grammar_model.PriorChoice, m.prior),
        .constraint => out.with_constraint = !m.with_constraint,
        .embed => out.with_embed = !m.with_embed,
        .leading_comment => out.with_leading_comment = !m.with_leading_comment,
        .optional => out.with_optional = !m.with_optional,
        .literal => out.literal = grammar_model.nextEnum(grammar_model.LiteralPick, m.literal),
        .count_key => out.separator = grammar_model.nextEnum(grammar_model.SeparatorPick, m.separator),
        .extent_key => {
            if (m.extent == .terminator) {
                out.terminator = grammar_model.nextEnum(grammar_model.TerminatorPick, m.terminator);
            } else {
                out.extent = .terminator;
            }
        },
    }
    return out;
}

const LabelCase = struct {
    grammar: grammar_model.GrammarModel,
    change: Change,
};

const label_case_gen = gen.structure(LabelCase, .{
    .grammar = grammar_model.grammar_model_gen,
    .change = gen.enumValue(Change),
});

fn labelChange(c: LabelCase) bool {
    if (c.change == .embed and c.grammar.extent == .none) return false;
    return isLabelChange(c.change);
}

fn structureChange(c: LabelCase) bool {
    return !isLabelChange(c.change);
}

// Feature: grammar-model-core, Property 4: Labels never split a class, structure always does
test "property: labels never split a class, structure always does" {
    var coverage = [_]minish.Coverage(LabelCase){
        .{ .label = "label change", .predicate = labelChange },
        .{ .label = "structure change", .predicate = structureChange },
    };
    try minish.checkWithCoverage(testing.allocator, label_case_gen, struct {
        fn prop(c: LabelCase) !void {
            // Embed needs an extent; that case is not generated.
            if (c.change == .embed and c.grammar.extent == .none) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const changed = applyChange(c.grammar, c.change);
            const before = try grammar_model.renderGrammar(a, c.grammar);
            const after = try grammar_model.renderGrammar(a, changed);
            try testing.expect(!std.mem.eql(u8, before, after));
            const g1 = try parseGrammar(before, a);
            const g2 = try parseGrammar(after, a);
            // The model view is unequal in every case.
            try testing.expect(!grammar_types.deepEql(grammar_model_mod.Grammar, g1, g2));
            const equivalent = grammar_types.deepEqlIn(.equivalence, grammar_model_mod.Pattern, g1.patterns[0], g2.patterns[0]);
            if (isLabelChange(c.change)) {
                try testing.expect(equivalent);
            } else {
                try testing.expect(!equivalent);
            }
        }
    }.prop, &coverage, .{ .num_runs = 300 });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
}
