//! Program equality: the compiled programs of the Preset and of every
//! shipped grammar with ASCII-only specs equal checked-in goldens
//! (`tests/fixtures/programs/`), generated from the tree that preceded the
//! code-point char-set model. A grammar with non-ASCII specs is pinned by its
//! own scenarios, not here.

const dump = @import("program_dump_test_helpers.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const presetHelper = @import("preset_comments_test_helpers.zig");
const std = @import("std");
const ta = @import("toml_access.zig");
const testing = std.testing;

const grammars = [_][]const u8{
    "bash",          "blood",        "c",              "css",   "erlang",
    "erlang_tokens", "forth_tokens", "html",           "java",  "javascript",
    "json",          "markdown",     "markdown_tasks", "prose", "python",
    "rattle",        "typescript",   "zig",
};

fn readFile(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.Io.Dir.cwd().openFile(testing.io, path, .{});
    defer file.close(testing.io);
    var buf: [8192]u8 = undefined;
    var reader = file.reader(testing.io, &buf);
    return reader.interface.allocRemaining(a, .limited(16 * 1024 * 1024));
}

fn expectGolden(a: std.mem.Allocator, name: []const u8, actual: []const u8) !void {
    const path = try std.fmt.allocPrint(a, "tests/fixtures/programs/{s}.txt", .{name});
    const golden = try readFile(a, path);
    try testing.expectEqualStrings(golden, actual);
}

test "program equality: the c_family Preset compiles to its golden program" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = try presetHelper.presetVocabulary(a, &diag);
    try expectGolden(a, "preset", try dump.dumpVocabulary(a, vocab));
}

test "program equality: every ASCII shipped grammar compiles to its golden program" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (grammars) |name| {
        const path = try std.fmt.allocPrint(a, "examples/grammars/{s}.toml", .{name});
        const grammar = try parseGrammar(try readFile(a, path), a);
        expectGolden(a, name, try dump.dumpVocabulary(a, grammar.tokens)) catch |err| {
            std.debug.print("program equality failed for grammar {s}\n", .{name});
            return err;
        };
    }
}

/// The character table of the single-byte punctuation rule that the
/// vocabulary-based rule replaced; kept here as the oracle of the guard below.
const old_punctuation_chars = "(){}[]" ++ ",;:.@?" ++ "+-*/=<>!&|^%~";

fn oldIsPunctuation(s: []const u8) bool {
    return s.len == 1 and std.mem.indexOfScalar(u8, old_punctuation_chars, s[0]) != null;
}

test "punctuation literals of every shipped grammar keep their class under the vocabulary rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const all = grammars ++ [_][]const u8{"antt"};
    var checked: usize = 0;
    for (all) |name| {
        const path = try std.fmt.allocPrint(a, "examples/grammars/{s}.toml", .{name});
        const grammar = try parseGrammar(try readFile(a, path), a);
        for (grammar.patterns) |pattern| {
            elements: for (pattern.sequence) |element| {
                const text = switch (element.matcher.text) {
                    .exact => |t| t,
                    .any => continue :elements,
                };
                const is_punct = element.matcher.kind == .punctuation;
                const is_word = element.matcher.kind == .one and element.matcher.kind.one == .keyword;
                if (!is_punct and !is_word) continue :elements;
                checked += 1;
                if (oldIsPunctuation(text) != is_punct) {
                    std.debug.print("punctuation class changed in {s}: \"{s}\" (old {}, new {})\n", .{ name, text, oldIsPunctuation(text), is_punct });
                    return error.TestUnexpectedResult;
                }
            }
        }
    }
    try testing.expect(checked > 0);
}
