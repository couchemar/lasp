const std = @import("std");
const testing = std.testing;
const events_mod = @import("../parser/events.zig");
const json_escape = @import("../output/json_escape.zig");
const lr = @import("line_render.zig");
const minish = @import("minish");
const qe = @import("../query/evaluator.zig");
const gen = minish.gen;

const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const IntegerField = events_mod.IntegerField;

fn makeEvent(captures: []const CaptureEntry, ints: []const IntegerField) StructuralEvent {
    return .{
        .type_name = "function",
        .captures = captures,
        .int_fields = ints,
        .start = 0,
        .end = 10,
        .line = 3,
        .col = 2,
        .confidence = 0.5,
        .partial = true,
        .matched = 2,
        .total = 3,
    };
}

fn renderAlloc(
    spec: lr.LineRenderSpec,
    event: StructuralEvent,
    env: ?lr.Envelope,
    allocator: std.mem.Allocator,
) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    _ = try lr.renderLine(spec, event, env, &aw.writer);
    return aw.toOwnedSlice();
}

fn compileOk(text: []const u8, allocator: std.mem.Allocator) !lr.CompiledTemplate {
    return switch (try lr.compileTemplate(text, allocator)) {
        .ok => |t| t,
        .invalid => error.TestUnexpectedResult,
    };
}

fn expectSegments(text: []const u8, expected: []const lr.Segment, allocator: std.mem.Allocator) !void {
    const t = try compileOk(text, allocator);
    try testing.expectEqual(expected.len, t.segments.len);
    for (expected, t.segments) |want, got| {
        switch (want) {
            .literal => |s| switch (got) {
                .literal => |g| try testing.expectEqualStrings(s, g),
                else => return error.TestUnexpectedResult,
            },
            .placeholder => |s| switch (got) {
                .placeholder => |g| try testing.expectEqualStrings(s, g),
                else => return error.TestUnexpectedResult,
            },
        }
    }
}

test "compileTemplate: literal only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try expectSegments("abc", &.{.{ .literal = "abc" }}, arena.allocator());
}

test "compileTemplate: placeholder only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try expectSegments("{name}", &.{.{ .placeholder = "name" }}, arena.allocator());
}

test "compileTemplate: mixed literal and placeholder" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try expectSegments("a{name}b", &.{
        .{ .literal = "a" },
        .{ .placeholder = "name" },
        .{ .literal = "b" },
    }, arena.allocator());
}

test "compileTemplate: doubled braces are literal braces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try expectSegments("{{x}}", &.{
        .{ .literal = "{" },
        .{ .literal = "x" },
        .{ .literal = "}" },
    }, arena.allocator());
}

test "compileTemplate: empty placeholder is rejected at its offset" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    switch (try lr.compileTemplate("ab{}", arena.allocator())) {
        .invalid => |e| {
            try testing.expectEqual(@as(usize, 2), e.offset);
            try testing.expect(e.empty);
        },
        .ok => return error.TestUnexpectedResult,
    }
}

test "compileTemplate: unescaped open brace is rejected at its offset" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    switch (try lr.compileTemplate("ab{", arena.allocator())) {
        .invalid => |e| {
            try testing.expectEqual(@as(usize, 2), e.offset);
            try testing.expect(!e.empty);
            try testing.expect(!e.close);
        },
        .ok => return error.TestUnexpectedResult,
    }
}

test "compileTemplate: unescaped close brace is rejected at its offset" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    switch (try lr.compileTemplate("ab}c", arena.allocator())) {
        .invalid => |e| {
            try testing.expectEqual(@as(usize, 2), e.offset);
            try testing.expect(e.close);
        },
        .ok => return error.TestUnexpectedResult,
    }
}

test "compileTemplate: newline and tab are literal bytes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try expectSegments("a\n\tb", &.{.{ .literal = "a\n\tb" }}, arena.allocator());
}

test "renderLine names_only: text, number, and skip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const caps = [_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const out_text = try renderAlloc(.names_only, makeEvent(&caps, &.{}), null, a);
    try testing.expectEqualStrings("add\n", out_text);

    const ints = [_]IntegerField{.{ .field_name = "n", .value = 7 }};
    const out_num = try renderAlloc(.names_only, makeEvent(&.{}, &ints), null, a);
    try testing.expectEqualStrings("7\n", out_num);

    const out_none = try renderAlloc(.names_only, makeEvent(&.{}, &.{}), null, a);
    try testing.expectEqual(@as(usize, 0), out_none.len);
}

test "renderLine field: present, absent, integer, position, confidence, partial, type" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const caps = [_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const ints = [_]IntegerField{.{ .field_name = "n", .value = 42 }};
    const event = makeEvent(&caps, &ints);

    const cases = [_]struct { name: []const u8, want: []const u8 }{
        .{ .name = "name", .want = "add\n" },
        .{ .name = "n", .want = "42\n" },
        .{ .name = "line", .want = "3\n" },
        .{ .name = "col", .want = "2\n" },
        .{ .name = "start", .want = "0\n" },
        .{ .name = "end", .want = "10\n" },
        .{ .name = "confidence", .want = "0.50\n" },
        .{ .name = "partial", .want = "true\n" },
        .{ .name = "type", .want = "function\n" },
    };
    for (cases) |c| {
        const out = try renderAlloc(.{ .field = c.name }, event, null, a);
        try testing.expectEqualStrings(c.want, out);
    }

    const absent = try renderAlloc(.{ .field = "nope" }, event, null, a);
    try testing.expectEqual(@as(usize, 0), absent.len);
}

test "renderLine format: absent placeholder prints an empty substitution" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = [_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const t = try compileOk("x{nope}y", a);
    const out = try renderAlloc(.{ .format = t }, makeEvent(&caps, &.{}), null, a);
    try testing.expectEqualStrings("xy\n", out);
}

test "renderLine: reserved placeholders shadow same-named captures" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = [_]CaptureEntry{
        .{ .field_name = "file", .value = "capture" },
        .{ .field_name = "grammar", .value = "capture" },
    };
    const env: lr.Envelope = .{ .file = "a.zig", .grammar = "g.toml", .language = null };
    const t = try compileOk("{file}:{grammar}", a);

    const out = try renderAlloc(.{ .format = t }, makeEvent(&caps, &.{}), env, a);
    try testing.expectEqualStrings("a.zig:g.toml\n", out);

    const field_file = try renderAlloc(.{ .field = "file" }, makeEvent(&caps, &.{}), env, a);
    try testing.expectEqualStrings("a.zig\n", field_file);
}

test "renderLine: format with no placeholder prints the literal once per event" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try compileOk("plain", a);
    const out = try renderAlloc(.{ .format = t }, makeEvent(&.{}, &.{}), null, a);
    try testing.expectEqualStrings("plain\n", out);
}

test "renderLine: none writes nothing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const out = try renderAlloc(.none, makeEvent(&.{}, &.{}), null, arena.allocator());
    try testing.expectEqual(@as(usize, 0), out.len);
}

/// Independent oracle for Property 1: expand the template left to right.
fn expandOracle(
    text: []const u8,
    event: StructuralEvent,
    env: ?lr.Envelope,
    allocator: std.mem.Allocator,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '{' and i + 1 < text.len and text[i + 1] == '{') {
            try out.append(allocator, '{');
            i += 2;
            continue;
        }
        if (text[i] == '}' and i + 1 < text.len and text[i + 1] == '}') {
            try out.append(allocator, '}');
            i += 2;
            continue;
        }
        if (text[i] == '{') {
            var j = i + 1;
            while (j < text.len and text[j] != '}') : (j += 1) {}
            const name = text[i + 1 .. j];
            if (env) |e| {
                if (std.mem.eql(u8, name, "file")) {
                    try out.appendSlice(allocator, e.file);
                    i = j + 1;
                    continue;
                }
                if (std.mem.eql(u8, name, "grammar")) {
                    try out.appendSlice(allocator, e.grammar);
                    i = j + 1;
                    continue;
                }
            }
            switch (qe.resolveField(event, name)) {
                .string => |s| try out.appendSlice(allocator, s),
                .integer => |n| try out.print(allocator, "{d}", .{n}),
                .position => |n| try out.print(allocator, "{d}", .{n}),
                .floating => |f| try out.print(allocator, "{d:.2}", .{f}),
                .absent => {},
            }
            i = j + 1;
            continue;
        }
        try out.append(allocator, text[i]);
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}

// Feature: output-field-selection, Property 1: Template compile is lossless for escaped braces
test "property: template compile is lossless for escaped braces" {
    const t = gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = "ab{}" });
    try minish.check(testing.allocator, t, struct {
        fn prop(text: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const compiled = try lr.compileTemplate(text, a);
            switch (compiled) {
                .invalid => {},
                .ok => |t2| {
                    const caps = [_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
                    const event = makeEvent(&caps, &.{});
                    const got = try renderAlloc(.{ .format = t2 }, event, null, a);
                    const want = try expandOracle(text, event, null, a);
                    const want_nl = try std.fmt.allocPrint(a, "{s}\n", .{want});
                    try testing.expectEqualStrings(want_nl, got);
                },
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: output-field-selection, Property 2: --field X matches --format '{X}' modulo the skip rule
test "property: field X matches format {X} when the field resolves" {
    const names = [_][]const u8{ "name", "n", "line", "col", "start", "end", "confidence", "partial", "type" };
    const t = gen.intRange(u8, 0, 9);
    try minish.check(testing.allocator, t, struct {
        fn prop(seed: u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const name = names[seed % names.len];
            const caps = [_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
            const ints = [_]IntegerField{.{ .field_name = "n", .value = 42 }};
            const event = makeEvent(&caps, &ints);
            const as_field = try renderAlloc(.{ .field = name }, event, null, a);
            const text = try std.fmt.allocPrint(a, "{{{s}}}", .{name});
            const compiled = try compileOk(text, a);
            const as_format = try renderAlloc(.{ .format = compiled }, event, null, a);
            try testing.expectEqualStrings(as_format, as_field);
            try testing.expect(as_field.len > 0);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: output-field-selection, Property 3: --names-only is byte-identical to today's output
test "property: names-only is byte-identical to the value rule" {
    const t = gen.tuple3(u8, u8, u32, gen.intRange(u8, 0, 3), gen.intRange(u8, 0, 3), gen.intRange(u32, 0, 100));
    try minish.check(testing.allocator, t, struct {
        fn prop(v: struct { u8, u8, u32 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const caps = try a.alloc(CaptureEntry, v[0]);
            for (caps) |*c| c.* = .{ .field_name = "name", .value = "x" };
            const ints = try a.alloc(IntegerField, v[1]);
            for (ints, 0..) |*f, i| f.* = .{ .field_name = "n", .value = @as(u32, @intCast(i)) + v[2] };
            const event = makeEvent(caps, ints);

            const got = try renderAlloc(.names_only, event, null, a);
            var want: std.ArrayList(u8) = .empty;
            if (lr.namesOnlyValue(event)) |value| {
                switch (value) {
                    .text => |s| try want.appendSlice(a, s),
                    .number => |n| try want.print(a, "{d}", .{n}),
                }
                try want.append(a, '\n');
            }
            try testing.expectEqualStrings(want.items, got);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: output-field-selection, Property 5: an unresolved placeholder never aborts rendering
test "property: an unresolved placeholder never aborts rendering" {
    const t = gen.string(.{ .min_len = 0, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, t, struct {
        fn prop(literal: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const text = try std.fmt.allocPrint(a, "{s}{{nope}}", .{literal});
            const compiled = try compileOk(text, a);
            const event = makeEvent(&.{}, &.{});
            const out = try renderAlloc(.{ .format = compiled }, event, null, a);
            const want = try std.fmt.allocPrint(a, "{s}\n", .{literal});
            try testing.expectEqualStrings(want, out);

            const skipped = try renderAlloc(.{ .field = "nope" }, event, null, a);
            try testing.expectEqual(@as(usize, 0), skipped.len);
        }
    }.prop, .{ .num_runs = 100 });
}

test "renderLine field: a newline in a capture is escaped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = [_]CaptureEntry{.{ .field_name = "text", .value = "'one\ntwo\nthree'" }};
    const out = try renderAlloc(.{ .field = "text" }, makeEvent(&caps, &.{}), null, a);
    try testing.expectEqualStrings("'one\\ntwo\\nthree'\n", out);
}

test "renderLine format: the value is escaped but the template is not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = [_]CaptureEntry{.{ .field_name = "text", .value = "x\ny" }};
    const t = try compileOk("[\t{text}]", a);
    const out = try renderAlloc(.{ .format = t }, makeEvent(&caps, &.{}), null, a);
    try testing.expectEqualStrings("[\tx\\ny]\n", out);
}

test "renderLine names_only: a capture newline stays raw" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = [_]CaptureEntry{.{ .field_name = "text", .value = "a\nb" }};
    const out = try renderAlloc(.names_only, makeEvent(&caps, &.{}), null, a);
    try testing.expectEqualStrings("a\nb\n", out);
}

// Feature: language-association, Property 3: Placeholder renders the association
test "property: placeholder renders the association" {
    const t = gen.string(.{ .min_len = 0, .max_len = 8, .charset = .custom, .custom_chars = "abé" });
    try minish.check(testing.allocator, t, struct {
        fn prop(name: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const caps = [_]CaptureEntry{.{ .field_name = "language", .value = "capture" }};
            const event = makeEvent(&caps, &.{});
            const env: lr.Envelope = .{
                .file = "f.zig",
                .grammar = "g.toml",
                .language = if (name.len == 0) null else name,
            };
            const tpl = try compileOk("{language}", a);
            const out = try renderAlloc(.{ .format = tpl }, event, env, a);
            if (name.len == 0) {
                try testing.expectEqualStrings("\n", out);
            } else {
                var aw: std.Io.Writer.Allocating = .init(a);
                defer aw.deinit();
                try json_escape.writeJsonEscaped(&aw.writer, name);
                const escaped = try aw.toOwnedSlice();
                defer a.free(escaped);
                const want = try std.fmt.allocPrint(a, "{s}\n", .{escaped});
                try testing.expectEqualStrings(want, out);
            }

            const field = try renderAlloc(.{ .field = "language" }, event, env, a);
            if (name.len == 0) {
                try testing.expectEqual(@as(usize, 0), field.len);
            } else {
                var aw: std.Io.Writer.Allocating = .init(a);
                defer aw.deinit();
                try json_escape.writeJsonEscaped(&aw.writer, name);
                const escaped = try aw.toOwnedSlice();
                defer a.free(escaped);
                try testing.expectEqualStrings(try std.fmt.allocPrint(a, "{s}\n", .{escaped}), field);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "renderLine: a language capture is shadowed by the entry value" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = [_]CaptureEntry{.{ .field_name = "language", .value = "capture" }};
    const env: lr.Envelope = .{ .file = "f.zig", .grammar = "g.toml", .language = "erlang" };
    const tpl = try compileOk("{language}", a);
    const out = try renderAlloc(.{ .format = tpl }, makeEvent(&caps, &.{}), env, a);
    try testing.expectEqualStrings("erlang\n", out);
}
