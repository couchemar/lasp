const std = @import("std");
const testing = std.testing;
const events = @import("../parser/events.zig");
const json = @import("../output/json.zig");
const output = @import("output.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const Payload = output.Payload;
const Framing = output.Framing;
const write = output.write;
const forGrammars = output.forGrammars;
const framingOf = output.framingOf;
const cli = @import("args.zig");
const H = @import("output_test_helpers.zig");
const test_caps_a = H.test_caps_a;
const test_caps_b = H.test_caps_b;
const testEvent = H.testEvent;
const expectCell = H.expectCell;
test "output.write events: wrapped adds one newline, jsonl adds none" {
    const list = [_]events.StructuralEvent{ testEvent("a"), testEvent("b") };
    const p: Payload = .{ .events = .{ .list = &list, .include_alternatives = false } };
    try expectCell(p, .wrapped, .events, "\n");
    try expectCell(p, .jsonl, .events, "");
}

test "output.write tokens: wrapped adds one newline, jsonl none" {
    const toks = [_]tokenizer.Token{.{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0, .kind_id = 0 }};
    const p: Payload = .{ .tokens = &toks };
    try expectCell(p, .wrapped, .tokens, "\n");
    try expectCell(p, .jsonl, .tokens, "");
}

test "output.write dir_results: wrapped adds one newline, jsonl none" {
    const list = [_]events.StructuralEvent{testEvent("a")};
    const entries = [_]json.DirResult{.{ .file = "f.zig", .grammar = "g.toml", .events = &list }};
    const p: Payload = .{ .dir_results = .{ .entries = &entries, .include_alternatives = false } };
    try expectCell(p, .wrapped, .dir, "\n");
    try expectCell(p, .jsonl, .dir, "");
}

test "forGrammars: one entry is bare events, several are dir_results" {
    const list = [_]events.StructuralEvent{testEvent("a")};
    const one = [_]json.DirResult{.{ .file = "f", .grammar = "g", .events = &list }};
    const two = [_]json.DirResult{ one[0], one[0] };
    try std.testing.expect(forGrammars(&one, true) == .events);
    try std.testing.expect(forGrammars(&one, true).events.include_alternatives);
    try std.testing.expect(forGrammars(&two, false) == .dir_results);
    try std.testing.expectEqual(@as(usize, 2), forGrammars(&two, false).dir_results.entries.len);
}

test "framingOf: jsonl, neither; names-only is line output" {
    const base = try cli.parseArgs(&.{ "parse", "f.zig" });
    try std.testing.expectEqual(Framing.wrapped, framingOf(base));
    const jl = try cli.parseArgs(&.{ "parse", "f.zig", "--jsonl" });
    try std.testing.expectEqual(Framing.jsonl, framingOf(jl));
    const no = try cli.parseArgs(&.{ "parse", "f.zig", "--names-only" });
    try std.testing.expectEqual(Framing.wrapped, framingOf(no));
}

test "Framing has no names-only member" {
    try testing.expect(!@hasField(Framing, "names_only"));
}
