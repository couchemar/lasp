const std = @import("std");
const testing = std.testing;

const brackets = @import("brackets.zig");
const load_ctx = @import("load_ctx.zig");
const LoadCtx = @import("load_ctx.zig").LoadCtx;
const loader = @import("loader.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const ta = @import("toml_access.zig");
const types = @import("types.zig");

fn ctxWithDiag(diag: *ta.Diagnostic, a: std.mem.Allocator) LoadCtx {
    return LoadCtx.init(diag, a);
}

test "the Preset returns c_family pairs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    const pairs = (try loader.loadPreset(load_ctx.LoadCtx.init(&diag, arena.allocator()), "c_family")).pairs;
    try testing.expectEqual(@as(usize, 3), pairs.len);
    try testing.expectEqualStrings("paren", pairs[0].name);
    try testing.expectEqualStrings("(", pairs[0].open);
    try testing.expectEqualStrings(")", pairs[0].close);
    try testing.expectEqualStrings("square", pairs[1].name);
    try testing.expectEqualStrings("[", pairs[1].open);
    try testing.expectEqualStrings("]", pairs[1].close);
    try testing.expectEqualStrings("brace", pairs[2].name);
    try testing.expectEqualStrings("{", pairs[2].open);
    try testing.expectEqualStrings("}", pairs[2].close);
}

test "grammar without brackets section gets preset pairs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator());
    try testing.expectEqual(@as(usize, 3), g.brackets.len);
    try testing.expectEqualStrings("paren", g.brackets[0].name);
}

test "brackets extends c_family keeps preset pairs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[brackets]
        \\extends = "c_family"
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator());
    try testing.expectEqual(@as(usize, 3), g.brackets.len);
}

test "brackets extends remove drops a pair" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[brackets]
        \\extends = "c_family"
        \\remove = ["square"]
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator());
    try testing.expectEqual(@as(usize, 2), g.brackets.len);
    try testing.expectEqualStrings("paren", g.brackets[0].name);
    try testing.expectEqualStrings("brace", g.brackets[1].name);
}

test "brackets override by name replaces in place" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[brackets]
        \\extends = "c_family"
        \\brace = { open = "begin", close = "end" }
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator());
    try testing.expectEqual(@as(usize, 3), g.brackets.len);
    try testing.expectEqualStrings("brace", g.brackets[2].name);
    try testing.expectEqualStrings("begin", g.brackets[2].open);
    try testing.expectEqualStrings("end", g.brackets[2].close);
}

test "brackets without extends replaces preset" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[brackets.paren]
        \\open = "("
        \\close = ")"
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator());
    try testing.expectEqual(@as(usize, 1), g.brackets.len);
    try testing.expectEqualStrings("paren", g.brackets[0].name);
}

test "brackets reject equal open and close (InvalidBracketPair)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidBracketPair, parseGrammar(
        \\[brackets.bad]
        \\open = "("
        \\close = "("
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator()));
}

test "brackets reject unknown preset (UnknownPreset)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.UnknownPreset, parseGrammar(
        \\[brackets]
        \\extends = "bogus"
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator()));
}

test "brackets reject unknown remove (UnknownRemovedName)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.UnknownRemovedName, parseGrammar(
        \\[brackets]
        \\extends = "c_family"
        \\remove = ["nope"]
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator()));
}

test "nest bad value is InvalidNestKey" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidNestKey, parseGrammar(
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\nest = "bogus"
    , arena.allocator()));
}

test "nest on terminator extent is ExtentNestWithoutBalanced" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.ExtentNestWithoutBalanced, parseGrammar(
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
        \\[[patterns.extent]]
        \\field = "body"
        \\terminator = "end"
        \\nest = "all"
    , arena.allocator()));
}
test "nest = none on a terminator extent stays accepted (it is the default)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
        \\[[patterns.extent]]
        \\field = "body"
        \\terminator = "end"
        \\nest = "none"
    , arena.allocator());
    try testing.expectEqual(@as(usize, 1), g.patterns.len);
}
test "a pair re-declared and listed in remove is DeclaredAndRemoved" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.DeclaredAndRemoved, parseGrammar(
        \\[brackets]
        \\extends = "c_family"
        \\remove = ["paren"]
        \\[brackets.paren]
        \\open = "<"
        \\close = ">"
        \\
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["IDENTIFIER"]
    , arena.allocator()));
}

test "resolveNest none returns empty" {
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, testing.allocator);
    const pairs = [_]types.BracketPair{.{ .name = "paren", .open = "(", .close = ")" }};
    const got = try brackets.resolveNest(ctx, &pairs, "(", ")", .none);
    try testing.expectEqual(@as(usize, 0), got.len);
}

test "resolveNest all returns non-own pairs in canonical order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, arena.allocator());
    const pairs = [_]types.BracketPair{
        .{ .name = "paren", .open = "(", .close = ")" },
        .{ .name = "square", .open = "[", .close = "]" },
        .{ .name = "brace", .open = "{", .close = "}" },
    };
    const got = try brackets.resolveNest(ctx, &pairs, "(", ")", .all);
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqualStrings("square", got[0].name);
    try testing.expectEqualStrings("brace", got[1].name);
}

test "resolveNest list returns named pairs in canonical order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, arena.allocator());
    const pairs = [_]types.BracketPair{
        .{ .name = "paren", .open = "(", .close = ")" },
        .{ .name = "square", .open = "[", .close = "]" },
        .{ .name = "brace", .open = "{", .close = "}" },
    };
    const names = [_][]const u8{ "brace", "square" };
    const got = try brackets.resolveNest(ctx, &pairs, "(", ")", .{ .names = &names });
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqualStrings("square", got[0].name);
    try testing.expectEqualStrings("brace", got[1].name);
}

test "resolveNest rejects unknown name" {
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, testing.allocator);
    const pairs = [_]types.BracketPair{.{ .name = "paren", .open = "(", .close = ")" }};
    const names = [_][]const u8{"nope"};
    try testing.expectError(error.InvalidNestKey, brackets.resolveNest(ctx, &pairs, "(", ")", .{ .names = &names }));
}

test "resolveNest rejects duplicate names" {
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, testing.allocator);
    const pairs = [_]types.BracketPair{
        .{ .name = "paren", .open = "(", .close = ")" },
        .{ .name = "square", .open = "[", .close = "]" },
    };
    const names = [_][]const u8{ "square", "square" };
    try testing.expectError(error.InvalidNestKey, brackets.resolveNest(ctx, &pairs, "(", ")", .{ .names = &names }));
}

test "resolveNest rejects empty array" {
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, testing.allocator);
    const pairs = [_]types.BracketPair{.{ .name = "paren", .open = "(", .close = ")" }};
    const names = [_][]const u8{};
    try testing.expectError(error.InvalidNestKey, brackets.resolveNest(ctx, &pairs, "(", ")", .{ .names = &names }));
}

test "resolveNest rejects same-text own pair with non-none nest" {
    var diag: ta.Diagnostic = .{};
    const ctx = ctxWithDiag(&diag, testing.allocator);
    const pairs = [_]types.BracketPair{.{ .name = "pipe", .open = "|", .close = "|" }};
    try testing.expectError(error.InvalidNestKey, brackets.resolveNest(ctx, &pairs, "|", "|", .all));
}
