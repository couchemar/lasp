const calibrate = @import("calibrate.zig");
const grammar_set = @import("grammar_set.zig");
const minish = @import("minish");
const preset_comments_helper = @import("../grammar/preset_comments_test_helpers.zig");
const std = @import("std");
const test_support = @import("../test_support.zig");
const testing = std.testing;

const gen = minish.gen;

fn grammarWith(language: ?[]const u8, extensions: []const []const u8) grammar_set.LoadedGrammar {
    return .{
        .name = "g.toml",
        .grammar = .{
            .language = language,
            .keyword_table = &.{},
            .patterns = &.{},
            .blocks = .{},
            .comments = preset_comments_helper.presetComments(),
            .extensions = extensions,
        },
        .automaton = undefined,
        .hash = 0,
    };
}

test "labelFor: examples" {
    const set = [_]grammar_set.LoadedGrammar{
        grammarWith("erlang", &.{".erl"}),
        grammarWith("python", &.{".py"}),
        grammarWith("erlang", &.{ ".erl", ".hrl" }),
        grammarWith(null, &.{".dat"}),
        grammarWith("other", &.{".both"}),
        grammarWith("another", &.{".both"}),
    };
    try testing.expectEqualStrings("erlang", calibrate.labelFor(&set, "a.erl").language);
    try testing.expectEqualStrings("python", calibrate.labelFor(&set, "x.py").language);
    try testing.expect(calibrate.labelFor(&set, "x.both") == .ambiguous);
    try testing.expect(calibrate.labelFor(&set, "x.dat") == .unlabeled);
    try testing.expect(calibrate.labelFor(&set, "x.txt") == .unlabeled);
}

const ext_pool = [_][]const u8{ ".a", ".b", ".c" };
const language_pool = [_]?[]const u8{ null, "x", "y" };

// Feature: pattern-specificity, Property 2: Labels follow extensions and associations
test "property: labels follow extensions and associations" {
    const seed_gen = comptime gen.intRange(u32, 0, 1_000_000);
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var prng = std.Random.DefaultPrng.init(seed);
            const rnd = prng.random();
            var set: [3]grammar_set.LoadedGrammar = undefined;
            const count = rnd.intRangeAtMost(usize, 1, 3);
            var exts: [3][1][]const u8 = undefined;
            for (set[0..count], 0..) |*lg, i| {
                exts[i] = .{ext_pool[rnd.uintLessThan(usize, ext_pool.len)]};
                lg.* = grammarWith(language_pool[rnd.uintLessThan(usize, language_pool.len)], &exts[i]);
            }
            const file_ext = ext_pool[rnd.uintLessThan(usize, ext_pool.len)];
            var name_buf: [8]u8 = undefined;
            const basename = try std.fmt.bufPrint(&name_buf, "f{s}", .{file_ext});
            // Independent expectation from the raw inputs.
            var seen_x = false;
            var seen_y = false;
            for (set[0..count], 0..) |lg, i| {
                if (!std.mem.eql(u8, exts[i][0], file_ext)) continue;
                const language = lg.grammar.language orelse continue;
                if (std.mem.eql(u8, language, "x")) seen_x = true else seen_y = true;
            }
            const got = calibrate.labelFor(set[0..count], basename);
            if (seen_x and seen_y) {
                try testing.expect(got == .ambiguous);
            } else if (seen_x) {
                try testing.expectEqualStrings("x", got.language);
            } else if (seen_y) {
                try testing.expectEqualStrings("y", got.language);
            } else {
                try testing.expect(got == .unlabeled);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

const snippets = [_][]const u8{ "foo(1).", "()", "-x", "export(a)", "def f:", "", "[\"s\"]", "bar(2) + baz(3)", "free text" };
const corpus_files = [_][]const u8{ "a.erl", "sub/c.erl", "e.py", "d.txt", "z.dat" };
const grammar_dir_arg = "tests/fixtures/calibrate/grammars";

fn writeCorpus(sb: *const test_support.Sandbox, dir: []const u8, seed: u32, reversed: bool) !void {
    const io = testing.io;
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    var contents: [corpus_files.len][]u8 = undefined;
    var made: usize = 0;
    defer for (contents[0..made]) |c| testing.allocator.free(c);
    for (corpus_files) |_| {
        var aw: std.Io.Writer.Allocating = .init(testing.allocator);
        errdefer aw.deinit();
        for (0..rnd.intRangeAtMost(usize, 1, 4)) |_| {
            try aw.writer.writeAll(snippets[rnd.uintLessThan(usize, snippets.len)]);
            try aw.writer.writeByte('\n');
        }
        contents[made] = try aw.toOwnedSlice();
        made += 1;
    }
    try sb.tmp.dir.createDirPath(io, dir);
    const sub = try std.fmt.allocPrint(testing.allocator, "{s}/sub", .{dir});
    defer testing.allocator.free(sub);
    try sb.tmp.dir.createDirPath(io, sub);
    for (0..corpus_files.len) |k| {
        const i = if (reversed) corpus_files.len - 1 - k else k;
        const path = try std.fmt.allocPrint(testing.allocator, "{s}/{s}", .{ dir, corpus_files[i] });
        defer testing.allocator.free(path);
        try test_support.writeFixtureFile(sb.tmp.dir, io, path, contents[i]);
    }
}

const RunResult = @typeInfo(@typeInfo(@TypeOf(test_support.runLasp)).@"fn".return_type.?).error_union.payload;

fn runCalibrate(sb: *const test_support.Sandbox, corpus: []const u8, extra: []const []const u8) !RunResult {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(testing.allocator);
    try argv.appendSlice(testing.allocator, &.{ "calibrate", corpus, "--grammar-dir", grammar_dir_arg });
    try argv.appendSlice(testing.allocator, extra);
    return test_support.runLasp(testing.allocator, argv.items, sb.active());
}

// Feature: pattern-specificity, Property 4: Calibration is deterministic
test "property: calibration is deterministic across file creation order" {
    const seed_gen = comptime gen.intRange(u32, 0, 1_000_000);
    try minish.check(testing.allocator, seed_gen, struct {
        fn prop(seed: u32) !void {
            var sb = try test_support.Sandbox.init(testing.allocator);
            defer sb.deinit();
            try writeCorpus(&sb, "c1", seed, false);
            try writeCorpus(&sb, "c2", seed, true);
            const first = try runCalibrate(&sb, "c1", &.{});
            defer testing.allocator.free(first.stdout);
            defer testing.allocator.free(first.stderr);
            const second = try runCalibrate(&sb, "c2", &.{});
            defer testing.allocator.free(second.stdout);
            defer testing.allocator.free(second.stderr);
            try testing.expectEqual(first.term, second.term);
            try testing.expectEqualStrings(first.stdout, second.stdout);
            try testing.expectEqualStrings(first.stderr, second.stderr);
        }
    }.prop, .{ .num_runs = 20 });
}

test "calibrate -o writes the same bytes as stdout and leaves stdout empty" {
    var sb = try test_support.Sandbox.init(testing.allocator);
    defer sb.deinit();
    try writeCorpus(&sb, "c1", 7, false);
    const plain = try runCalibrate(&sb, "c1", &.{});
    defer testing.allocator.free(plain.stdout);
    defer testing.allocator.free(plain.stderr);
    const to_file = try runCalibrate(&sb, "c1", &.{ "-o", "out.toml" });
    defer testing.allocator.free(to_file.stdout);
    defer testing.allocator.free(to_file.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, plain.term);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, to_file.term);
    try testing.expectEqualStrings("", to_file.stdout);
    const written = try sb.tmp.dir.readFileAlloc(testing.io, "out.toml", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(written);
    try testing.expectEqualStrings(plain.stdout, written);
}
