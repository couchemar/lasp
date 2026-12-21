const render = @import("help_render");
const schema = @import("grammar_schema");
const std = @import("std");
const table = @import("command_table");
const usage_docs = @import("usage_docs");

const testing = std.testing;

const start_parse = "<!-- generated:flags parse -->\n";
const end_flags = "<!-- /generated:flags -->\n";

fn splitProblem(text: []const u8) !usage_docs.Problem {
    switch (try usage_docs.splitBlocks(testing.allocator, text)) {
        .problem => |p| return p,
        .blocks => |b| {
            testing.allocator.free(b);
            return error.ExpectedAProblem;
        },
    }
}

test "splitBlocks finds a block with its line and body range" {
    const text = "intro\n" ++ start_parse ++ "old\n" ++ end_flags ++ "outro\n";
    const blocks = switch (try usage_docs.splitBlocks(testing.allocator, text)) {
        .blocks => |b| b,
        .problem => return error.UnexpectedProblem,
    };
    defer testing.allocator.free(blocks);
    try testing.expectEqual(@as(usize, 1), blocks.len);
    try testing.expectEqual(usage_docs.Kind.flags, blocks[0].kind);
    try testing.expectEqualStrings("parse", blocks[0].id);
    try testing.expectEqual(@as(usize, 2), blocks[0].marker_line);
    try testing.expectEqualStrings("old\n", text[blocks[0].body_start..blocks[0].body_end]);
}

test "splitBlocks refuses a missing end marker and names the start line" {
    const p = try splitProblem("a\n" ++ start_parse ++ "body\n");
    try testing.expectEqual(usage_docs.ProblemKind.unclosed_block, p.kind);
    try testing.expectEqual(@as(usize, 2), p.line);
    try testing.expectEqualStrings("<!-- generated:flags parse -->", p.marker);
}

test "splitBlocks refuses a duplicate block" {
    const p = try splitProblem(start_parse ++ end_flags ++ "x\n" ++ start_parse ++ end_flags);
    try testing.expectEqual(usage_docs.ProblemKind.duplicate_block, p.kind);
    try testing.expectEqual(@as(usize, 4), p.line);
}

test "splitBlocks refuses an unknown kind and an unknown or global command" {
    const kind = try splitProblem("<!-- generated:usage parse -->\n<!-- /generated:usage -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.unknown_kind, kind.kind);
    try testing.expectEqual(@as(usize, 1), kind.line);
    const id = try splitProblem("<!-- generated:flags frobnicate -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.unknown_id, id.kind);
    const global = try splitProblem("<!-- generated:flags version -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.unknown_id, global.kind);
}

test "splitBlocks refuses a nested start, a stray end and a mismatched end" {
    const nested = try splitProblem(start_parse ++ "<!-- generated:flags query -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.nested_start, nested.kind);
    try testing.expectEqual(@as(usize, 2), nested.line);
    const stray = try splitProblem("text\n" ++ end_flags);
    try testing.expectEqual(usage_docs.ProblemKind.end_without_start, stray.kind);
    try testing.expectEqual(@as(usize, 2), stray.line);
    const mismatch = try splitProblem(start_parse ++ "<!-- /generated:usage -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.end_kind_mismatch, mismatch.kind);
}

test "splitBlocks refuses malformed markers and CRLF" {
    const malformed = try splitProblem("<!-- generated:flags parse\n");
    try testing.expectEqual(usage_docs.ProblemKind.malformed_marker, malformed.kind);
    const no_id = try splitProblem("<!-- generated:flags -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.malformed_marker, no_id.kind);
    const crlf = try splitProblem("<!-- generated:flags parse -->\r\n<!-- /generated:flags -->\r\n");
    try testing.expectEqual(usage_docs.ProblemKind.carriage_return, crlf.kind);
    try testing.expectEqual(@as(usize, 1), crlf.line);
}

test "a file without markers has no blocks and regenerates to itself" {
    const text = "# title\n\nno markers here\n";
    const out = switch (try usage_docs.regenerate(testing.allocator, text)) {
        .text => |t| t,
        .problem => return error.UnexpectedProblem,
    };
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(text, out);
    try testing.expect(try usage_docs.check(testing.allocator, text) == .current);
}

test "regenerate replaces only the block bodies and is idempotent" {
    const text = "before\n" ++ start_parse ++ "stale\n" ++ end_flags ++ "between\n" ++ "<!-- generated:flags query -->\n<!-- /generated:flags -->\n" ++ "after\n";
    const once = switch (try usage_docs.regenerate(testing.allocator, text)) {
        .text => |t| t,
        .problem => return error.UnexpectedProblem,
    };
    defer testing.allocator.free(once);
    try testing.expect(std.mem.startsWith(u8, once, "before\n" ++ start_parse ++ "| Argument / flag | Meaning |\n"));
    try testing.expect(std.mem.indexOf(u8, once, "stale") == null);
    try testing.expect(std.mem.indexOf(u8, once, end_flags ++ "between\n<!-- generated:flags query -->\n| Argument / flag |") != null);
    try testing.expect(std.mem.endsWith(u8, once, end_flags ++ "after\n"));
    const twice = switch (try usage_docs.regenerate(testing.allocator, once)) {
        .text => |t| t,
        .problem => return error.UnexpectedProblem,
    };
    defer testing.allocator.free(twice);
    try testing.expectEqualStrings(once, twice);
    try testing.expect(try usage_docs.check(testing.allocator, once) == .current);
}

test "check names the block, the line and the first differing line" {
    const text = start_parse ++ "| Argument / flag | Meaning |\n|---|---|\n| `<file\\|->` | edited |\n" ++ end_flags;
    const result = try usage_docs.check(testing.allocator, text);
    const d = switch (result) {
        .drift => |d| d,
        else => return error.ExpectedDrift,
    };
    try testing.expectEqual(@as(usize, 1), d.block.marker_line);
    try testing.expectEqual(@as(usize, 4), d.line);
    try testing.expectEqualStrings("| `<file\\|->` | edited |", d.actual_line);
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try usage_docs.formatDrift(&w, "AGENT_USAGE.md", d);
    const msg = w.buffered();
    try testing.expect(std.mem.indexOf(u8, msg, "block \"flags parse\" (line 1) is out of date; run `zig build docs`") != null);
    try testing.expect(std.mem.indexOf(u8, msg, "expected: | `<file\\|->` | Source file path") != null);
}

test "formatProblem names the file, the line and the marker" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try usage_docs.formatProblem(&w, "AGENT_USAGE.md", .{ .kind = .unclosed_block, .line = 7, .marker = "<!-- generated:flags parse -->" });
    try testing.expectEqualStrings("AGENT_USAGE.md:7: generated block is never closed: <!-- generated:flags parse -->\n", w.buffered());
}

test "markdownRow escapes a bar in the cell and an angle bracket in the summary" {
    const line = comptime render.markdownRow(.{ .cell = "<file|->", .short = false, .summary = "read <x> now" });
    try testing.expectEqualStrings("| `<file\\|->` | read \\<x> now |\n", line);
}

test "every command with a flag table has an expected body for its block" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const body = usage_docs.expectedBody(.flags, spec.name) orelse return error.NoBody;
            try testing.expectEqualStrings(comptime render.renderMarkdown(spec), body);
        }
    }
    try testing.expect(usage_docs.expectedBody(.flags, "version") == null);
}
test "keys blocks name Schema_Table ids, flags blocks name commands" {
    inline for (schema.tables) |t| {
        const body = usage_docs.expectedBody(.keys, t.id) orelse return error.NoBody;
        try testing.expectEqualStrings(comptime schema.renderMarkdown(t), body);
        try testing.expect(usage_docs.expectedBody(.flags, t.id) == null);
    }
    try testing.expect(usage_docs.expectedBody(.keys, "parse") == null);
    const text = "<!-- generated:keys language -->\nold\n<!-- /generated:keys -->\n";
    const blocks = switch (try usage_docs.splitBlocks(testing.allocator, text)) {
        .blocks => |b| b,
        .problem => return error.UnexpectedProblem,
    };
    defer testing.allocator.free(blocks);
    try testing.expectEqual(usage_docs.Kind.keys, blocks[0].kind);
    try testing.expectEqualStrings("language", blocks[0].id);
    const unknown = try splitProblem("<!-- generated:keys parse -->\n<!-- /generated:keys -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.unknown_id, unknown.kind);
    const mismatch = try splitProblem("<!-- generated:keys language -->\n<!-- /generated:flags -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.end_kind_mismatch, mismatch.kind);
}
test "renderMarkdown: header, one row per key in order, escapes, determinism" {
    const t = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a|b", .path = "[t] a", .kind = .string, .doc = "one <x> | two" },
        .{ .name = "c", .kind = .number, .err = "InvalidWeightValue", .doc = "three" },
    } };
    const out = comptime schema.renderMarkdown(t);
    try testing.expectEqualStrings(
        "| Key | Type | Default | Meaning |\n|---|---|---|---|\n" ++
            "| `a\\|b` | string | - | one \\<x> \\| two |\n" ++
            "| `c` | number | - | three |\n",
        out,
    );
    try testing.expectEqualStrings(out, comptime schema.renderMarkdown(t));
    const open = comptime schema.renderMarkdown(schema.keywords);
    try testing.expectEqualStrings("| Key | Type | Default | Meaning |\n|---|---|---|---|\n| `<category>` | array of strings | - | " ++ schema.keywords.open_keys.?.doc ++ " |\n", open);
    const weights = comptime schema.renderMarkdown(schema.weights);
    try testing.expectEqual(schema.weights.keys.len + 2, std.mem.count(u8, weights, "\n"));
}

test "preset block: a fenced TOML body, the c_family id only, idempotent regeneration" {
    const body = usage_docs.expectedBody(.preset, "c_family").?;
    try testing.expect(std.mem.startsWith(u8, body, "```toml\n"));
    try testing.expect(std.mem.endsWith(u8, body, "\n```\n"));
    try testing.expect(std.mem.indexOf(u8, body, "[tokens]") != null);
    try testing.expect(usage_docs.expectedBody(.preset, "other") == null);
    const text = "<!-- generated:preset c_family -->\nold\n<!-- /generated:preset -->\n";
    const once = switch (try usage_docs.regenerate(testing.allocator, text)) {
        .text => |t| t,
        .problem => return error.ExpectedText,
    };
    defer testing.allocator.free(once);
    try testing.expect(std.mem.indexOf(u8, once, body) != null);
    const twice = switch (try usage_docs.regenerate(testing.allocator, once)) {
        .text => |t| t,
        .problem => return error.ExpectedText,
    };
    defer testing.allocator.free(twice);
    try testing.expectEqualStrings(once, twice);
    switch (try usage_docs.check(testing.allocator, once)) {
        .current => {},
        else => return error.ExpectedCurrent,
    }
}
test "a preset marker with another id is an unknown_id problem" {
    const p = try splitProblem("<!-- generated:preset nope -->\n<!-- /generated:preset -->\n");
    try testing.expectEqual(usage_docs.ProblemKind.unknown_id, p.kind);
    try testing.expectEqual(@as(usize, 1), p.line);
}
test "targets lists the reference and the consumer guide" {
    try testing.expectEqual(2, usage_docs.targets.len);
    try testing.expectEqualStrings("AGENT_USAGE.md", usage_docs.targets[0]);
    try testing.expectEqualStrings("templates/AGENTS.lasp-consumer.md", usage_docs.targets[1]);
}
test "generated blocks of every target match the tables" {
    for (usage_docs.targets) |path| {
        const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(8 << 20));
        defer testing.allocator.free(text);
        var buf: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        switch (try usage_docs.check(testing.allocator, text)) {
            .current => {},
            .problem => |p| {
                try usage_docs.formatProblem(&w, path, p);
                std.debug.print("{s}", .{w.buffered()});
                return error.GeneratedBlockProblem;
            },
            .drift => |d| {
                try usage_docs.formatDrift(&w, path, d);
                std.debug.print("{s}", .{w.buffered()});
                return error.GeneratedBlockOutOfDate;
            },
        }
    }
}

test "renderMarkdown: four-column header with Default column" {
    const t = schema.Table{ .id = "t", .header = "[t]", .keys = &.{
        .{ .name = "a", .path = "[t] a", .kind = .string, .doc = "meaning" },
    } };
    const out = comptime schema.renderMarkdown(t);
    try testing.expectEqualStrings(
        "| Key | Type | Default | Meaning |\n|---|---|---|---|\n" ++
            "| `a` | string | - | meaning |\n",
        out,
    );
}

test "defaultCell: formats every Default variant" {
    const cases = [_]struct { row: schema.KeyRow, want: []const u8 }{
        .{ .row = .{ .name = "x", .kind = .string, .doc = "d", .default = .none }, .want = "-" },
        .{ .row = .{ .name = "x", .kind = .string, .doc = "d", .missing = "MissingPatterns", .default = .none }, .want = "required" },
        .{ .row = .{ .name = "x", .kind = .table, .doc = "d", .default = .preset }, .want = "the `c_family` Preset block" },
        .{ .row = .{ .name = "x", .kind = .string, .doc = "d", .default = .{ .string = "next_line" } }, .want = "`\"next_line\"`" },
        .{ .row = .{ .name = "x", .kind = .string, .doc = "d", .default = .{ .string = "a|b\n\"c\\d" } }, .want = "`\"a\\|b\\n\\\"c\\\\d\"`" },
        .{ .row = .{ .name = "x", .kind = .string_array, .doc = "d", .default = .{ .strings = &.{ "a", "b" } } }, .want = "`[\"a\", \"b\"]`" },
        .{ .row = .{ .name = "x", .kind = .boolean, .doc = "d", .default = .{ .boolean = false } }, .want = "`false`" },
        .{ .row = .{ .name = "x", .kind = .boolean, .doc = "d", .default = .{ .boolean = true } }, .want = "`true`" },
        .{ .row = .{ .name = "x", .kind = .integer, .doc = "d", .default = .{ .integer = 2 } }, .want = "`2`" },
        .{ .row = .{ .name = "x", .kind = .number, .doc = "d", .default = .{ .number = 0.5 } }, .want = "`0.5`" },
        .{ .row = .{ .name = "x", .kind = .number, .doc = "d", .default = .{ .number = 1.0 } }, .want = "`1.0`" },
        .{ .row = .{ .name = "x", .kind = .number, .doc = "d", .default = .{ .number = 0.2 } }, .want = "`0.2`" },
    };
    inline for (cases) |c| {
        try testing.expectEqualStrings(c.want, comptime schema.defaultCell(c.row));
    }
}

test "keys blocks: seven pattern tables are known Schema_Table ids" {
    const ids = [_][]const u8{
        "patterns",
        "patterns.capture",
        "patterns.count",
        "patterns.extent",
        "patterns.embed",
        "patterns.leading_comment",
        "patterns.constraints",
    };
    inline for (ids) |id| {
        const body = usage_docs.expectedBody(.keys, id) orelse return error.NoBody;
        try testing.expect(body.len > 0);
    }
}

test "usage docs include brackets and nest rows (task 4.4 red)" {
    const text =
        "before\n" ++
        "<!-- generated:keys brackets -->\n<!-- /generated:keys -->\n" ++
        "<!-- generated:keys brackets.pair -->\n<!-- /generated:keys -->\n" ++
        "<!-- generated:keys patterns.count -->\n<!-- /generated:keys -->\n" ++
        "after\n";
    const out = switch (try usage_docs.regenerate(testing.allocator, text)) {
        .text => |t| t,
        .problem => return error.UnexpectedProblem,
    };
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "`extends`") != null);
    try testing.expect(std.mem.indexOf(u8, out, "`open`") != null);
    try testing.expect(std.mem.indexOf(u8, out, "`nest`") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\"none\"") != null);
}
