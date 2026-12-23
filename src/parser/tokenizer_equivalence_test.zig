//! Corpus tokenization test: every repository file tokenizes with the
//! Preset; tokens are ordered and in bounds. The Preset's behavior is
//! also pinned by the characterization scenarios, the tokenizer
//! properties and the token_parts oracle properties.
const preset_comments_helper = @import("../grammar/preset_comments_test_helpers.zig");
const std = @import("std");
const testing = std.testing;
const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");
const ta = @import("../grammar/toml_access.zig");
const tv = @import("../grammar/token_vocab.zig");
const types = @import("../grammar/types.zig");

fn loadPresetVocab(a: std.mem.Allocator) !tv.Vocabulary {
    var diag: ta.Diagnostic = .{};
    return (try presetHelper.presetVocabulary(a, &diag));
}

fn collectFiles(a: std.mem.Allocator, dir_path: []const u8, out: *std.ArrayList([]const u8)) !void {
    var dir = std.Io.Dir.cwd().openDir(std.testing.io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(std.testing.io);
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
        switch (entry.kind) {
            .directory => try collectFiles(a, path, out),
            .file => try out.append(a, path),
            else => {},
        }
    }
}

test "corpus: every repository file tokenizes with the Preset, tokens ordered and in bounds" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const preset = try loadPresetVocab(a);
    const keyword_tables = [_]?[]const []const u8{ null, &.{ "fn", "return", "add", "module" } };
    const comment_configs = [_]types.CommentConfig{ preset_comments_helper.presetComments(), .none };
    var files: std.ArrayList([]const u8) = .empty;
    try collectFiles(a, "src", &files);
    try collectFiles(a, "tests/fixtures", &files);
    try collectFiles(a, "examples", &files);
    try collectFiles(a, "docs", &files);
    {
        var dir = try std.Io.Dir.cwd().openDir(std.testing.io, ".", .{ .iterate = true });
        defer dir.close(std.testing.io);
        var it = dir.iterate();
        while (try it.next(std.testing.io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".md")) {
                try files.append(a, try a.dupe(u8, entry.name));
            }
        }
    }
    var checked: usize = 0;
    for (files.items) |path| {
        const is_src_zig = std.mem.startsWith(u8, path, "src/") and std.mem.endsWith(u8, path, ".zig");
        const is_root_md = !std.mem.containsAtLeastScalar(u8, path, 1, '/') and std.mem.endsWith(u8, path, ".md");
        if (!is_src_zig and !is_root_md and !std.mem.startsWith(u8, path, "tests/fixtures/") and !std.mem.startsWith(u8, path, "examples/") and !std.mem.startsWith(u8, path, "docs/")) continue;
        const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
        defer file.close(std.testing.io);
        var buf: [8192]u8 = undefined;
        var reader = file.reader(std.testing.io, &buf);
        const bytes = try reader.interface.allocRemaining(a, .limited(16 * 1024 * 1024));
        for (keyword_tables) |kt| {
            for (comment_configs) |comments| {
                const tokens = try tv.tokenize(bytes, &preset, kt, comments, a, null);
                var prev_start: usize = 0;
                for (tokens, 0..) |tok, idx| {
                    try testing.expect(tok.end > tok.start);
                    try testing.expect(bytes.len >= tok.end);
                    if (idx > 0) try testing.expect(tok.start > prev_start);
                    prev_start = tok.start;
                    switch (tok.kind) {
                        .comment, .newline, .indent => {},
                        else => try testing.expect(preset.kinds.len > tok.kind_id),
                    }
                }
            }
        }
        checked += 1;
    }
    try testing.expect(checked > 300);
}
