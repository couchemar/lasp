const grammar_set = @import("grammar_set.zig");
const loader = @import("../grammar/loader.zig");
const minish = @import("minish");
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
    const grammars = [_]loader.Grammar{
        try loader.parseGrammar(base_toml, a),
        try loader.parseGrammar(alias_toml, a),
        try loader.parseGrammar(prose_toml, a),
        try loader.parseGrammar(solo_toml, a),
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
