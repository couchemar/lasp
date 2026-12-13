const grammar_loader = @import("../grammar/loader.zig");
const grammar_set = @import("grammar_set.zig");
const std = @import("std");
const test_support = @import("../test_support.zig");
const testing = std.testing;

const grammarMatches = grammar_set.grammarMatches;

test "loadGrammarFile: hash covers the file bytes and ref carries identity and hash" {
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sb = try test_support.Sandbox.init(testing.allocator);
    defer sb.deinit();
    const one = "[[patterns]]\ntype = \"call\"\nsequence = [\"identifier\", \"(\"]\n";
    const two = "[[patterns]]\ntype = \"call\"\nsequence = [\"identifier\", \"(\", \")\"]\n";
    try test_support.writeFixtureFile(sb.tmp.dir, io, "one.toml", one);
    try test_support.writeFixtureFile(sb.tmp.dir, io, "two.toml", two);
    const path_one = try sb.join("one.toml");
    defer testing.allocator.free(path_one);
    const path_two = try sb.join("two.toml");
    defer testing.allocator.free(path_two);
    const lg_one = try grammar_set.loadGrammarFile(io, a, path_one, "one.toml");
    const lg_two = try grammar_set.loadGrammarFile(io, a, path_two, "two.toml");
    try testing.expectEqual(std.hash.Wyhash.hash(0, one), lg_one.hash);
    try testing.expect(lg_one.hash != lg_two.hash);
    try testing.expectEqualStrings("one.toml", lg_one.ref().identity);
    try testing.expectEqual(lg_one.hash, lg_one.ref().hash);
}

test "grammarMatches: no extensions never match, otherwise any suffix" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pattern = "[[patterns]]\ntype = \"call\"\nsequence = [\"$callee:IDENTIFIER\", \"(\"]\n";
    const none = try grammar_loader.parseGrammar(pattern, a);
    try std.testing.expect(!grammarMatches(none, "foo.erl"));
    const some = try grammar_loader.parseGrammar("[language]\nextensions = [\".erl\", \"cxx\"]\n" ++ pattern, a);
    try std.testing.expect(grammarMatches(some, "foo.erl"));
    try std.testing.expect(grammarMatches(some, "file.cxx"));
    try std.testing.expect(!grammarMatches(some, "foo.py"));
}
test "noFileMatches: hint only for a non-empty set and a non-empty target with zero matches" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pattern = "[[patterns]]\ntype = \"call\"\nsequence = [\"$callee:IDENTIFIER\", \"(\"]\n";
    const bare = try grammar_loader.parseGrammar(pattern, a);
    const erl = try grammar_loader.parseGrammar("[language]\nextensions = [\".erl\"]\n" ++ pattern, a);
    const set_bare = [_]grammar_set.LoadedGrammar{.{ .name = "bare.toml", .grammar = bare, .automaton = undefined, .hash = 0 }};
    const set_mixed = [_]grammar_set.LoadedGrammar{
        .{ .name = "bare.toml", .grammar = bare, .automaton = undefined, .hash = 0 },
        .{ .name = "erl.toml", .grammar = erl, .automaton = undefined, .hash = 0 },
    };
    const files = [_][]const u8{ "a.zig", "sub/b.txt" };
    const with_erl = [_][]const u8{ "a.zig", "sub/c.erl" };
    try std.testing.expect(grammar_set.noFileMatches(&set_bare, &files));
    try std.testing.expect(grammar_set.noFileMatches(&set_mixed, &files));
    try std.testing.expect(!grammar_set.noFileMatches(&set_mixed, &with_erl));
    try std.testing.expect(!grammar_set.noFileMatches(&set_mixed, &.{}));
    try std.testing.expect(!grammar_set.noFileMatches(&.{}, &files));
    try std.testing.expect(grammar_set.anyLacksExtensions(&set_mixed));
}
