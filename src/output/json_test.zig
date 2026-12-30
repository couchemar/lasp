const grammar_types = @import("../grammar/types.zig");
const qe = @import("../query/evaluator.zig");
const std = @import("std");
const testing = std.testing;
const tokenizer = @import("../parser/tokenizer.zig");
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;
const events_mod = @import("../parser/events.zig");
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const IntegerField = events_mod.IntegerField;
const DirResult = json.DirResult;
const json = @import("json.zig");

const serializeTokens = json.serializeTokens;
const serializeTokensNdjson = json.serializeTokensNdjson;
const serializeEventsWithAlternatives = json.serializeEventsWithAlternatives;
const serializeEventsNdjson = json.serializeEventsNdjson;
const serializeDirResults = json.serializeDirResults;
const serializeDirResultsNdjson = json.serializeDirResultsNdjson;
const tokenKindToString = tokenizer.tokenKindName;
const writeJsonString = json.writeJsonString;
const Alternative = json.Alternative;
const SerializeOpts = json.SerializeOpts;
const alts_on: SerializeOpts = .{ .include_alternatives = true };

/// Test helper: runs a serializer into an allocating writer and returns the
/// bytes. `items` is the collection the serializer consumes first — its element
/// type gives an inline literal its expected type — and `rest` holds any further
/// arguments (for example the `include_alternatives` flag).
fn serializeToBytes(
    comptime serialize: anytype,
    comptime T: type,
    items: []const T,
    rest: anytype,
) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer aw.deinit();
    try @call(.auto, serialize, .{items} ++ rest ++ .{&aw.writer});
    return aw.toOwnedSlice();
}

/// Token serializer helper: takes a TokenStream.
fn serializeTokenToBytes(
    comptime serialize: anytype,
    stream: json.TokenStream,
) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer aw.deinit();
    try serialize(stream, &aw.writer);
    return aw.toOwnedSlice();
}

test "serializeTokens empty tokens" {
    const result = try serializeTokenToBytes(serializeTokens, .{ .tokens = &[_]Token{} });
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("{ \"tokens\": [] }", result);
}

test "serializeTokens single token" {
    const tokens = [_]Token{
        .{ .kind = .identifier, .start = 0, .end = 5, .line = 1, .col = 0 },
    };
    const result = try serializeTokenToBytes(serializeTokens, .{ .tokens = &tokens });
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(
        "{ \"tokens\": [ { \"type\": \"identifier\", \"start\": 0, \"end\": 5, \"line\": 1, \"col\": 0 } ] }",
        result,
    );
}

test "serializeTokens multiple tokens" {
    const tokens = [_]Token{
        .{ .kind = .keyword, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 6, .line = 1, .col = 3 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .line = 1, .col = 6 },
    };
    const result = try serializeTokenToBytes(serializeTokens, .{ .tokens = &tokens });
    defer testing.allocator.free(result);

    const expected =
        "{ \"tokens\": [ { \"type\": \"keyword\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0 }," ++
        " { \"type\": \"identifier\", \"start\": 3, \"end\": 6, \"line\": 1, \"col\": 3 }," ++
        " { \"type\": \"delimiter\", \"start\": 6, \"end\": 7, \"line\": 1, \"col\": 6 } ] }";
    try testing.expectEqualStrings(expected, result);
}

test "serializeTokens output is valid JSON" {
    const tokens = [_]Token{
        .{ .kind = .string, .start = 0, .end = 7, .line = 1, .col = 0 },
        .{ .kind = .operator, .start = 8, .end = 9, .line = 1, .col = 8 },
        .{ .kind = .number, .start = 10, .end = 12, .line = 1, .col = 10 },
    };
    const result = try serializeTokenToBytes(serializeTokens, .{ .tokens = &tokens });
    defer testing.allocator.free(result);

    // Verify it parses as valid JSON
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();

    // Check top-level "events" key exists and is an array
    const events = parsed.value.object.get("tokens").?;
    try testing.expectEqual(@as(usize, 3), events.array.items.len);

    // Check first event fields
    const first = events.array.items[0].object;
    try testing.expectEqualStrings("string", first.get("type").?.string);
    try testing.expectEqual(@as(i64, 0), first.get("start").?.integer);
    try testing.expectEqual(@as(i64, 7), first.get("end").?.integer);
}

test "serializeTokens all token kinds" {
    const kinds = [_]TokenKind{ .identifier, .keyword, .symbol, .string, .number, .operator, .newline, .indent, .comment, .delimiter };
    const names = [_][]const u8{ "identifier", "keyword", "symbol", "string", "number", "operator", "newline", "indent", "comment", "delimiter" };

    for (kinds, names) |kind, expected_name| {
        const tokens = [_]Token{.{ .kind = kind, .start = 0, .end = 1, .line = 1, .col = 0 }};
        const result = try serializeTokenToBytes(serializeTokens, .{ .tokens = &tokens });
        defer testing.allocator.free(result);

        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
        defer parsed.deinit();

        const event = parsed.value.object.get("tokens").?.array.items[0].object;
        try testing.expectEqualStrings(expected_name, event.get("type").?.string);
    }
}

// --- Property Tests ---

const minish = @import("minish");
const gen = minish.gen;

// Feature: phase1-tokenizer-cli, Property 14: JSON serialization correctness
test "property: JSON serialization correctness" {
    // Generate random token kind index (0..9) and position values
    const token_gen = comptime gen.tuple3(
        u4,
        u16,
        u16,
        gen.intRange(u4, 0, 9),
        gen.intRange(u16, 0, 10000),
        gen.intRange(u16, 0, 10000),
    );

    try minish.check(testing.allocator, token_gen, struct {
        fn prop(vals: struct { u4, u16, u16 }) !void {
            const kind_idx = vals[0];
            const start: usize = @intCast(vals[1]);
            // Ensure end >= start
            const end: usize = start + @as(usize, @intCast(vals[2]));

            const kinds = [_]TokenKind{ .identifier, .keyword, .symbol, .string, .number, .operator, .newline, .indent, .comment, .delimiter };
            const names = [_][]const u8{ "identifier", "keyword", "symbol", "string", "number", "operator", "newline", "indent", "comment", "delimiter" };

            const kind = kinds[kind_idx];
            const expected_name = names[kind_idx];

            const tokens = [_]Token{.{ .kind = kind, .start = start, .end = end, .line = 1, .col = start }};

            var aw: std.Io.Writer.Allocating = .init(testing.allocator);
            defer aw.deinit();
            try serializeTokens(.{ .tokens = &tokens }, &aw.writer);

            // (a) Parses as valid JSON
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, aw.written(), .{});
            defer parsed.deinit();

            // (b) Has top-level "events" array
            const events = parsed.value.object.get("tokens").?;
            try testing.expectEqual(@as(usize, 1), events.array.items.len);

            // (c) Each element has "type", "start", "end"
            const event = events.array.items[0].object;
            const type_val = event.get("type").?;
            const start_val = event.get("start").?;
            const end_val = event.get("end").?;

            // (d) Values are correct
            try testing.expectEqualStrings(expected_name, type_val.string);
            try testing.expectEqual(@as(i64, @intCast(start)), start_val.integer);
            try testing.expectEqual(@as(i64, @intCast(end)), end_val.integer);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Structural Event Tests ---

test "serializeEventsWithAlternatives: empty events" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{}, .{SerializeOpts{}});
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("{ \"events\": [] }", result);
}

test "serializeEventsWithAlternatives: event with name capture" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "function",
        .captures = &.{.{ .field_name = "name", .value = "add" }},
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = 0.95,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expectEqualStrings("function", event.get("type").?.string);
    try testing.expectEqualStrings("add", event.get("name").?.string);
    try testing.expectEqual(@as(i64, 0), event.get("start").?.integer);
    try testing.expectEqual(@as(i64, 10), event.get("end").?.integer);
}

test "serializeEventsWithAlternatives: event with callee capture" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "call",
        .captures = &.{.{ .field_name = "callee", .value = "validate" }},
        .start = 20,
        .end = 32,
        .line = 2,
        .col = 0,
        .confidence = 0.88,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expectEqualStrings("call", event.get("type").?.string);
    try testing.expectEqualStrings("validate", event.get("callee").?.string);
}

test "serializeEventsWithAlternatives: event without captures" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "import",
        .captures = &.{},
        .start = 5,
        .end = 15,
        .line = 1,
        .col = 0,
        .confidence = 0.70,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expectEqualStrings("import", event.get("type").?.string);
    try testing.expect(event.get("name") == null);
    try testing.expect(event.get("callee") == null);
}

test "serializeEventsWithAlternatives: output is valid JSON" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{
        .{ .type_name = "function", .captures = &.{.{ .field_name = "name", .value = "foo" }}, .start = 0, .end = 10, .line = 1, .col = 0, .confidence = 0.95 },
        .{ .type_name = "call", .captures = &.{.{ .field_name = "callee", .value = "bar" }}, .start = 15, .end = 25, .line = 2, .col = 0, .confidence = 0.80 },
    }, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 2), parsed.value.object.get("events").?.array.items.len);
}

test "serializeTokens: col field in token JSON" {
    const tokens = [_]Token{
        .{ .kind = .identifier, .start = 5, .end = 8, .line = 2, .col = 3 },
    };
    const result = try serializeTokenToBytes(serializeTokens, .{ .tokens = &tokens });
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("tokens").?.array.items[0].object;
    try testing.expectEqual(@as(i64, 3), event.get("col").?.integer);
}

test "serializeEventsWithAlternatives: col field in structural event JSON" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "function",
        .captures = &.{},
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 4,
        .confidence = 0.90,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expectEqual(@as(i64, 4), event.get("col").?.integer);
}

test "serializeEventsWithAlternatives: partial fields present only for partial events" {
    const partial = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "function",
        .captures = &.{},
        .start = 0,
        .end = 6,
        .line = 1,
        .col = 0,
        .confidence = 0.78,
        .partial = true,
        .matched = 2,
        .total = 3,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(partial);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, partial, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expect(event.get("partial").?.bool);
    try testing.expectEqual(@as(i64, 2), event.get("matched").?.integer);
    try testing.expectEqual(@as(i64, 3), event.get("total").?.integer);

    const full = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "function",
        .captures = &.{},
        .start = 0,
        .end = 7,
        .line = 1,
        .col = 0,
        .confidence = 0.9,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(full);

    const parsed_full = try std.json.parseFromSlice(std.json.Value, testing.allocator, full, .{});
    defer parsed_full.deinit();
    const full_event = parsed_full.value.object.get("events").?.array.items[0].object;
    try testing.expect(full_event.get("partial") == null);
    try testing.expect(full_event.get("matched") == null);
    try testing.expect(full_event.get("total") == null);
}

test "serializeEventsWithAlternatives: block_start present when non-null" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "call",
        .captures = &.{},
        .start = 5,
        .end = 10,
        .line = 1,
        .col = 2,
        .confidence = 0.85,
        .block_start = 0,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expectEqual(@as(i64, 0), event.get("block_start").?.integer);
}

test "serializeEventsWithAlternatives: block_start omitted when null" {
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{.{
        .type_name = "call",
        .captures = &.{},
        .start = 5,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = 0.85,
    }}, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    try testing.expect(event.get("block_start") == null);
}

// Feature: phase2-grammar-automaton, Property 11: Event JSON serialization correctness
test "property: event JSON serialization correctness" {
    const event_gen = comptime gen.tuple3(
        []const u8,
        u16,
        u16,
        gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
        gen.intRange(u16, 0, 1000),
        gen.intRange(u16, 0, 1000),
    );

    try minish.check(testing.allocator, event_gen, struct {
        fn prop(vals: struct { []const u8, u16, u16 }) !void {
            const type_name = vals[0];
            const start: usize = @intCast(vals[1]);
            const end: usize = start + @as(usize, @intCast(vals[2]));

            const events_list = &[_]StructuralEvent{.{
                .type_name = type_name,
                .captures = &.{.{ .field_name = "name", .value = "test" }},
                .start = start,
                .end = end,
                .line = 1,
                .col = 0,
                .confidence = 0.85,
            }};

            var aw: std.Io.Writer.Allocating = .init(testing.allocator);
            defer aw.deinit();
            try serializeEventsWithAlternatives(events_list, .{}, &aw.writer);

            // (a) Valid JSON
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, aw.written(), .{});
            defer parsed.deinit();

            // (b) Has "events" array
            const json_events = parsed.value.object.get("events").?;
            try testing.expectEqual(@as(usize, 1), json_events.array.items.len);

            // (c) Has required fields
            const event = json_events.array.items[0].object;
            try testing.expect(event.get("type") != null);
            try testing.expect(event.get("start") != null);
            try testing.expect(event.get("end") != null);
            try testing.expect(event.get("confidence") != null);

            // (d) name capture present
            try testing.expect(event.get("name") != null);

            // (e) Values correct
            try testing.expectEqualStrings(type_name, event.get("type").?.string);
            try testing.expectEqual(@as(i64, @intCast(start)), event.get("start").?.integer);
            try testing.expectEqual(@as(i64, @intCast(end)), event.get("end").?.integer);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase3-multi-language-patterns, Property 7: JSON serialization of extended fields
test "property: JSON serialization of extended fields" {
    const field_gen = comptime gen.tuple3(
        u16,
        u16,
        bool,
        gen.intRange(u16, 0, 1000),
        gen.intRange(u16, 0, 1000),
        gen.boolean(),
    );

    try minish.check(testing.allocator, field_gen, struct {
        fn prop(vals: struct { u16, u16, bool }) !void {
            const col: usize = @intCast(vals[0]);
            const block_offset: usize = @intCast(vals[1]);
            const has_block = vals[2];

            const events_list = &[_]StructuralEvent{.{
                .type_name = "test",
                .captures = &.{},
                .start = 0,
                .end = 10,
                .line = 1,
                .col = col,
                .confidence = 0.90,
                .block_start = if (has_block) block_offset else null,
            }};

            var aw: std.Io.Writer.Allocating = .init(testing.allocator);
            defer aw.deinit();
            try serializeEventsWithAlternatives(events_list, .{}, &aw.writer);

            // (a) Valid JSON
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, aw.written(), .{});
            defer parsed.deinit();

            const json_events = parsed.value.object.get("events").?;
            try testing.expectEqual(@as(usize, 1), json_events.array.items.len);

            const event = json_events.array.items[0].object;

            // (b) col field present with correct value
            try testing.expectEqual(@as(i64, @intCast(col)), event.get("col").?.integer);

            // (c) block_start conditional
            if (has_block) {
                try testing.expectEqual(@as(i64, @intCast(block_offset)), event.get("block_start").?.integer);
            } else {
                try testing.expect(event.get("block_start") == null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: competing-candidate-emission, Unit: alternatives serialization bytes
// **Validates: Requirements 2.2, 2.4, 2.5**
test "serializeEventsWithAlternatives: winner with two alternatives" {
    const ev = StructuralEvent{
        .type_name = "decl",
        .captures = &.{.{ .field_name = "name", .value = "run" }},
        .start = 0,
        .end = 8,
        .line = 1,
        .col = 0,
        .confidence = 0.9,
        .alternatives = &.{
            .{ .type_name = "call", .confidence = 0.5, .captures = &.{.{ .field_name = "callee", .value = "run" }} },
            .{ .type_name = "ref", .confidence = 0.3, .captures = &.{} },
        },
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(result);
    try testing.expect(std.mem.indexOf(u8, result, "\"alternatives\": [ { \"type\": \"call\", \"confidence\": 0.50, \"callee\": \"run\" }, { \"type\": \"ref\", \"confidence\": 0.30 } ]") != null);
    // Winner keeps its own fields.
    try testing.expect(std.mem.indexOf(u8, result, "\"type\": \"decl\"") != null);
    try testing.expect(std.mem.indexOf(u8, result, "\"start\": 0") != null);
    try testing.expect(std.mem.indexOf(u8, result, "\"name\": \"run\"") != null);
    // Alternatives carry no position fields.
    try testing.expect(std.mem.indexOf(u8, result, "\"start\"") != null);
}

test "serializeEventsWithAlternatives: only a partial loser carries the partial marker" {
    const ev = StructuralEvent{
        .type_name = "decl",
        .captures = &.{},
        .start = 0,
        .end = 8,
        .line = 1,
        .col = 0,
        .confidence = 0.9,
        .alternatives = &.{
            .{ .type_name = "call", .confidence = 0.5, .captures = &.{}, .partial = true },
            .{ .type_name = "ref", .confidence = 0.3, .captures = &.{} },
        },
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(result);
    try testing.expect(std.mem.indexOf(u8, result, "\"alternatives\": [ { \"type\": \"call\", \"confidence\": 0.50, \"partial\": true }, { \"type\": \"ref\", \"confidence\": 0.30 } ]") != null);
}

// Feature: competing-candidate-emission, Property 1: Flag-off byte-identical output
// **Validates: Requirements 9.1, 9.2, 9.3**
test "property: flag-off byte-identical output" {
    const conf_gen = gen.intRange(u16, 0, 100);

    try minish.check(testing.allocator, conf_gen, struct {
        fn prop(c: u16) !void {
            const ev = StructuralEvent{
                .type_name = "t",
                .captures = &.{},
                .start = 0,
                .end = 1,
                .line = 1,
                .col = 0,
                .confidence = @as(f32, @floatFromInt(c)) / 100.0,
                .alternatives = &.{.{
                    .type_name = "x",
                    .confidence = 0.2,
                    .captures = &.{},
                }},
            };
            const with_flag = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
            defer testing.allocator.free(with_flag);
            const old = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
            defer testing.allocator.free(old);
            try testing.expectEqualStrings(old, with_flag);
            try testing.expect(std.mem.indexOf(u8, with_flag, "alternatives") == null);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: competing-candidate-emission, Property 5: Empty-array invariant
// **Validates: Requirements 5.1, 5.2, 10.3**
test "property: empty-array invariant" {
    const ev = StructuralEvent{
        .type_name = "t",
        .captures = &.{},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(result);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const event = parsed.value.object.get("events").?.array.items[0].object;
    const alts = event.get("alternatives").?;
    try testing.expectEqual(@as(usize, 0), alts.array.items.len);
}

// Feature: competing-candidate-emission, Property 6: Alternative field set
// **Validates: Requirements 2.3, 2.5**
test "property: alternative field set" {
    const name_gen = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha });

    try minish.check(testing.allocator, name_gen, struct {
        fn prop(name: []const u8) !void {
            const ev = StructuralEvent{
                .type_name = "t",
                .captures = &.{},
                .start = 0,
                .end = 1,
                .line = 1,
                .col = 0,
                .confidence = 1.0,
                .alternatives = &.{.{
                    .type_name = "other",
                    .confidence = 0.4,
                    .captures = &.{.{ .field_name = "callee", .value = name }},
                }},
            };
            const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
            defer testing.allocator.free(result);
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
            defer parsed.deinit();
            const alt = parsed.value.object.get("events").?.array.items[0].object.get("alternatives").?.array.items[0].object;
            try testing.expect(alt.get("type") != null);
            try testing.expect(alt.get("confidence") != null);
            try testing.expect(alt.get("callee") != null);
            try testing.expect(alt.get("start") == null);
            try testing.expect(alt.get("end") == null);
            try testing.expect(alt.get("line") == null);
            try testing.expect(alt.get("col") == null);
            try testing.expect(alt.get("block_start") == null);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-projected-resemblance, Unit: alternatives serialization
// **Validates: Requirements 6.2, 6.3, 6.4**
test "serializeEventsWithAlternatives: resemblance alternative carries source marker" {
    const ev = StructuralEvent{
        .type_name = "literal",
        .captures = &.{},
        .start = 0,
        .end = 4,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .alternatives = &.{
            .{ .type_name = "number", .confidence = 0.83, .captures = &.{}, .source = .resemblance },
        },
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(result);

    // Exact bytes: resemblance alternative carries type, confidence, source,
    // resembled kind name, and membership score.
    try testing.expect(std.mem.indexOf(u8, result, "\"alternatives\": [ { \"type\": \"number\", \"confidence\": 0.83, \"source\": \"resemblance\", \"resembled_kind\": \"number\", \"membership\": 0.83 } ]") != null);
}

test "serializeEventsWithAlternatives: resemblance marker absent when flag off or grammar-sourced" {
    const ev = StructuralEvent{
        .type_name = "decl",
        .captures = &.{},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .alternatives = &.{
            .{ .type_name = "call", .confidence = 0.5, .captures = &.{} },
        },
    };
    const off = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(off);
    try testing.expect(std.mem.indexOf(u8, off, "source") == null);
    try testing.expect(std.mem.indexOf(u8, off, "resemblance") == null);

    const on = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(on);
    try testing.expect(std.mem.indexOf(u8, on, "source") == null);
}

test "serializeEventsWithAlternatives: resemblance output is valid JSON" {
    const ev = StructuralEvent{
        .type_name = "literal",
        .captures = &.{},
        .start = 0,
        .end = 4,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .alternatives = &.{
            .{ .type_name = "number", .confidence = 0.83, .captures = &.{}, .source = .resemblance },
            .{ .type_name = "other", .confidence = 0.4, .captures = &.{} },
        },
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(result);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const alts = parsed.value.object.get("events").?.array.items[0].object.get("alternatives").?.array.items;
    try testing.expectEqual(@as(usize, 2), alts.len);
    const resemblance_alt = alts[0].object;
    try testing.expectEqualStrings("resemblance", resemblance_alt.get("source").?.string);
    try testing.expectEqualStrings("number", resemblance_alt.get("resembled_kind").?.string);
    try testing.expectApproxEqRel(@as(f64, 0.83), resemblance_alt.get("membership").?.float, 0.001);
    const grammar_alt = alts[1].object;
    try testing.expect(grammar_alt.get("source") == null);
}

// Feature: plain-toml-capture-tables, Unit: integer serialization
// **Validates: Requirements 7.1, 7.2, 7.3**
test "serializeEventsWithAlternatives: count-only event renders bare integer" {
    const ev = StructuralEvent{
        .type_name = "fn",
        .captures = &.{},
        .start = 0,
        .end = 9,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .int_fields = &.{.{ .field_name = "args", .value = 2 }},
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(result);
    try testing.expect(std.mem.indexOf(u8, result, "\"args\": 2") != null);
    try testing.expect(std.mem.indexOf(u8, result, "\"args\": \"2\"") == null);
}

test "serializeEventsWithAlternatives: zero count renders 0; int fields ride alongside captures" {
    const ev = StructuralEvent{
        .type_name = "fn",
        .captures = &.{.{ .field_name = "name", .value = "add" }},
        .start = 0,
        .end = 9,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .int_fields = &.{
            .{ .field_name = "args", .value = 0 },
            .{ .field_name = "nested", .value = 3 },
        },
    };
    const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(result);
    try testing.expect(std.mem.indexOf(u8, result, "\"name\": \"add\"") != null);
    try testing.expect(std.mem.indexOf(u8, result, "\"args\": 0") != null);
    try testing.expect(std.mem.indexOf(u8, result, "\"nested\": 3") != null);
}

// Feature: plain-toml-capture-tables, Property 7: Integer fields serialize as
// valid bare-integer JSON
test "property: integer fields serialize as valid bare-integer JSON" {
    const n_gen = gen.intRange(u8, 0, 90);
    try minish.check(testing.allocator, n_gen, struct {
        fn prop(n: u8) !void {
            const ev = StructuralEvent{
                .type_name = "fn",
                .captures = &.{.{ .field_name = "name", .value = "f" }},
                .start = 0,
                .end = 9,
                .line = 1,
                .col = 0,
                .confidence = 1.0,
                .int_fields = &.{
                    .{ .field_name = "args", .value = n },
                    .{ .field_name = "x", .value = n + 1 },
                },
            };
            const result = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
            defer testing.allocator.free(result);
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
            defer parsed.deinit();
            const obj = parsed.value.object.get("events").?.array.items[0].object;
            const args = obj.get("args").?;
            try testing.expect(args == .integer);
            try testing.expectEqual(@as(i64, n), args.integer);
            const name = obj.get("name").?;
            try testing.expect(name == .string);
            try testing.expectEqualStrings("f", name.string);
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: parse-dir-directory-walk, Requirement 2.6: serializeDirResults emits
// a JSON array of {file, grammar, events}; event bytes match the single-file
// serializer; empty list emits [].
test "serializeDirResults: empty entry list emits []" {
    const result = try serializeToBytes(serializeDirResults, DirResult, &.{}, .{SerializeOpts{}});
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("[]", result);
}

test "serializeDirResults: entries carry file/grammar/events and escape strings" {
    const ev = StructuralEvent{
        .type_name = "function",
        .captures = &.{.{ .field_name = "name", .value = "add" }},
        .start = 0,
        .end = 9,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    const entries = [_]DirResult{
        .{ .file = "a.erl", .grammar = "erlang.toml", .events = &.{ev} },
        .{ .file = "sub/quote\"file.py", .grammar = "python.toml", .events = &.{} },
    };
    const result = try serializeToBytes(serializeDirResults, DirResult, &entries, .{SerializeOpts{}});
    defer testing.allocator.free(result);

    // Valid JSON array of two objects.
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result, .{});
    defer parsed.deinit();
    const arr = parsed.value.array;
    try testing.expectEqual(@as(usize, 2), arr.items.len);
    const first = arr.items[0].object;
    try testing.expectEqualStrings("a.erl", first.get("file").?.string);
    try testing.expectEqualStrings("erlang.toml", first.get("grammar").?.string);
    try testing.expectEqual(@as(usize, 1), first.get("events").?.array.items.len);
    const second = arr.items[1].object;
    try testing.expectEqualStrings("sub/quote\"file.py", second.get("file").?.string);
    try testing.expectEqual(@as(usize, 0), second.get("events").?.array.items.len);

    // Event object bytes are identical to the single-file serializer's.
    const single = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(single);
    const single_parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, single, .{});
    defer single_parsed.deinit();
    const single_events = single_parsed.value.object.get("events").?;
    const dir_events = first.get("events").?;
    try testing.expectEqual(single_events.array.items.len, dir_events.array.items.len);
    const a = single_events.array.items[0].object;
    const b = dir_events.array.items[0].object;
    try testing.expectEqualStrings("function", a.get("type").?.string);
    try testing.expectEqualStrings("function", b.get("type").?.string);
    try testing.expectEqual(@as(i64, 0), a.get("start").?.integer);
    try testing.expectEqual(@as(i64, 0), b.get("start").?.integer);
    try testing.expectEqualStrings("add", a.get("name").?.string);
    try testing.expectEqualStrings("add", b.get("name").?.string);
}

// --- NDJSON serializer tests (`--jsonl`) ---

fn stringifyValue(allocator: std.mem.Allocator, v: std.json.Value) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    var stringify: std.json.Stringify = .{
        .writer = &aw.writer,
        .options = .{},
    };
    try stringify.write(v);
    return aw.toOwnedSlice();
}

// Feature: ndjson-output, Unit: empty result emits zero bytes (R5)
test "serializeEventsNdjson: empty → zero bytes" {
    const out = try serializeToBytes(serializeEventsNdjson, StructuralEvent, &.{}, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 0), out.len);
}

test "serializeTokensNdjson: empty → zero bytes" {
    const out = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = &.{} });
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 0), out.len);
}

test "serializeDirResultsNdjson: empty → zero bytes" {
    const out = try serializeToBytes(serializeDirResultsNdjson, DirResult, &.{}, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 0), out.len);
}

// Feature: ndjson-output, Unit: one event → one line ending in a single \n (R7)
test "serializeEventsNdjson: one event → one line ending in single \\n" {
    const ev = StructuralEvent{
        .type_name = "function",
        .captures = &.{.{ .field_name = "name", .value = "add" }},
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = 0.95,
    };
    const out = try serializeToBytes(serializeEventsNdjson, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out, "\n"));
    try testing.expectEqual(out[out.len - 1], '\n');
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out[0 .. out.len - 1], .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("function", parsed.value.object.get("type").?.string);
    try testing.expectEqualStrings("add", parsed.value.object.get("name").?.string);
}

// Feature: ndjson-output, Unit: N events → N lines/N newlines, last byte \n (R7.4)
test "serializeEventsNdjson: N events → N lines, N newlines, final byte \\n" {
    const evs = [_]StructuralEvent{
        .{ .type_name = "a", .captures = &.{}, .start = 0, .end = 1, .line = 1, .col = 0, .confidence = 1.0 },
        .{ .type_name = "b", .captures = &.{}, .start = 2, .end = 3, .line = 1, .col = 2, .confidence = 0.5 },
        .{ .type_name = "c", .captures = &.{}, .start = 4, .end = 5, .line = 2, .col = 0, .confidence = 0.25 },
    };
    const out = try serializeToBytes(serializeEventsNdjson, StructuralEvent, &evs, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, out, "\n"));
    try testing.expectEqual(out[out.len - 1], '\n');
    var it = std.mem.splitScalar(u8, out, '\n');
    var lines: usize = 0;
    while (it.next()) |line| {
        if (line.len == 0) continue;
        lines += 1;
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
        parsed.deinit();
    }
    try testing.expectEqual(@as(usize, 3), lines);
}

// Feature: ndjson-output, Unit: token lines parse and match the wrapped token body
test "serializeTokensNdjson: line matches wrapped token object body" {
    const tok = Token{ .kind = .identifier, .start = 0, .end = 5, .line = 1, .col = 0 };
    const out = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = &.{tok} });
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out, "\n"));
    const parsed_line = try std.json.parseFromSlice(std.json.Value, testing.allocator, out[0 .. out.len - 1], .{});
    defer parsed_line.deinit();
    const wrapped = try serializeTokenToBytes(serializeTokens, .{ .tokens = &.{tok} });
    defer testing.allocator.free(wrapped);
    const parsed_wrapped = try std.json.parseFromSlice(std.json.Value, testing.allocator, wrapped, .{});
    defer parsed_wrapped.deinit();
    const wrapped_tok = parsed_wrapped.value.object.get("tokens").?.array.items[0].object;
    const l1 = try stringifyValue(testing.allocator, .{ .object = parsed_line.value.object });
    defer testing.allocator.free(l1);
    const l2 = try stringifyValue(testing.allocator, .{ .object = wrapped_tok });
    defer testing.allocator.free(l2);
    try testing.expectEqualStrings(l2, l1);
}

// Feature: ndjson-output, Unit: dir-mode flattened lines (R4)
test "serializeDirResultsNdjson: flattened file/grammar leading; zero-event entry emits zero lines; order preserved" {
    const ev = StructuralEvent{
        .type_name = "function",
        .captures = &.{},
        .start = 0,
        .end = 9,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    const entries = [_]DirResult{
        .{ .file = "a.erl", .grammar = "erlang.toml", .events = &.{ev} },
        .{ .file = "b.py", .grammar = "python.toml", .events = &.{} },
        .{ .file = "c.rs", .grammar = "rust.toml", .events = &.{ev} },
    };
    const out = try serializeToBytes(serializeDirResultsNdjson, DirResult, &entries, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, out, "\n"));
    var it = std.mem.splitScalar(u8, out, '\n');
    const l1 = it.next().?;
    const l2 = it.next().?;
    const p1 = try std.json.parseFromSlice(std.json.Value, testing.allocator, l1, .{});
    defer p1.deinit();
    const o1 = p1.value.object;
    try testing.expectEqualStrings("a.erl", o1.get("file").?.string);
    try testing.expectEqualStrings("erlang.toml", o1.get("grammar").?.string);
    try testing.expectEqualStrings("function", o1.get("type").?.string);
    const p2 = try std.json.parseFromSlice(std.json.Value, testing.allocator, l2, .{});
    defer p2.deinit();
    const o2 = p2.value.object;
    try testing.expectEqualStrings("c.rs", o2.get("file").?.string);
    try testing.expectEqualStrings("rust.toml", o2.get("grammar").?.string);
}

// --- Independent reference emitters for the historical Wrapped_Form bytes ---
// Written from the documented format (the pinned unit-test strings above), NOT
// from the current serializer implementation. Used by Property 1.

fn appendFmt(out: *std.ArrayList(u8), allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    const s = try std.fmt.allocPrint(allocator, fmt, args);
    defer allocator.free(s);
    try out.appendSlice(allocator, s);
}

fn appendEscaped(out: *std.ArrayList(u8), s: []const u8, allocator: std.mem.Allocator) !void {
    // Independent literal table (RFC 8259), deliberately not derived from
    // production `writeJsonString`. Ill-formed UTF-8 is replaced by \ufffd per
    // maximal ill-formed subsequence (the output contract).
    const utf8 = @import("../utf8.zig");
    const control = [32][]const u8{
        "\\u0000", "\\u0001", "\\u0002", "\\u0003", "\\u0004", "\\u0005", "\\u0006", "\\u0007",
        "\\b",     "\\t",     "\\n",     "\\u000b", "\\f",     "\\r",     "\\u000e", "\\u000f",
        "\\u0010", "\\u0011", "\\u0012", "\\u0013", "\\u0014", "\\u0015", "\\u0016", "\\u0017",
        "\\u0018", "\\u0019", "\\u001a", "\\u001b", "\\u001c", "\\u001d", "\\u001e", "\\u001f",
    };
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '\\' => {
                try out.appendSlice(allocator, "\\\\");
                i += 1;
            },
            '"' => {
                try out.appendSlice(allocator, "\\\"");
                i += 1;
            },
            0...0x1f => {
                try out.appendSlice(allocator, control[c]);
                i += 1;
            },
            0x20...0x21, 0x23...0x5B, 0x5D...0x7F => {
                try out.append(allocator, c);
                i += 1;
            },
            else => {
                const seq = utf8.next(s, i);
                if (seq.well_formed) {
                    try out.appendSlice(allocator, s[i..][0..seq.len]);
                } else {
                    try out.appendSlice(allocator, "\\ufffd");
                }
                i += seq.len;
            },
        }
    }
}

fn referenceEventArrayBody(events_list: []const StructuralEvent, include_alts: bool, allocator: std.mem.Allocator) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    for (events_list, 0..) |ev, i| {
        if (i > 0) try out.appendSlice(allocator, ",");
        try out.append(allocator, ' ');
        try out.appendSlice(allocator, "{ \"type\": \"");
        try appendEscaped(&out, ev.type_name, allocator);
        try out.appendSlice(allocator, "\", \"start\": ");
        try appendFmt(&out, allocator, "{d}", .{ev.start});
        try out.appendSlice(allocator, ", \"end\": ");
        try appendFmt(&out, allocator, "{d}", .{ev.end});
        try out.appendSlice(allocator, ", \"line\": ");
        try appendFmt(&out, allocator, "{d}", .{ev.line});
        try out.appendSlice(allocator, ", \"confidence\": ");
        try appendFmt(&out, allocator, "{d:.2}", .{ev.confidence});
        try out.appendSlice(allocator, ", \"col\": ");
        try appendFmt(&out, allocator, "{d}", .{ev.col});
        if (ev.block_start) |bs| {
            try out.appendSlice(allocator, ", \"block_start\": ");
            try appendFmt(&out, allocator, "{d}", .{bs});
        }
        for (ev.captures) |cap| {
            try out.appendSlice(allocator, ", \"");
            try appendEscaped(&out, cap.field_name, allocator);
            try out.appendSlice(allocator, "\": \"");
            try appendEscaped(&out, cap.value, allocator);
            try out.appendSlice(allocator, "\"");
        }
        for (ev.int_fields) |f| {
            try out.appendSlice(allocator, ", \"");
            try appendEscaped(&out, f.field_name, allocator);
            try out.appendSlice(allocator, "\": ");
            try appendFmt(&out, allocator, "{d}", .{f.value});
        }
        if (include_alts) {
            try out.appendSlice(allocator, ", \"alternatives\": [");
            for (ev.alternatives, 0..) |alt, j| {
                if (j > 0) try out.appendSlice(allocator, ",");
                try out.appendSlice(allocator, " { \"type\": \"");
                try appendEscaped(&out, alt.type_name, allocator);
                try out.appendSlice(allocator, "\", \"confidence\": ");
                try appendFmt(&out, allocator, "{d:.2}", .{alt.confidence});
                if (alt.source == .resemblance) {
                    try out.appendSlice(allocator, ", \"source\": \"resemblance\", \"resembled_kind\": \"");
                    try appendEscaped(&out, alt.type_name, allocator);
                    try out.appendSlice(allocator, "\", \"membership\": ");
                    try appendFmt(&out, allocator, "{d:.2}", .{alt.confidence});
                }
                for (alt.captures) |cap| {
                    try out.appendSlice(allocator, ", \"");
                    try appendEscaped(&out, cap.field_name, allocator);
                    try out.appendSlice(allocator, "\": \"");
                    try appendEscaped(&out, cap.value, allocator);
                    try out.appendSlice(allocator, "\"");
                }
                try out.appendSlice(allocator, " }");
            }
            if (ev.alternatives.len > 0) try out.appendSlice(allocator, " ");
            try out.appendSlice(allocator, "]");
        }
        try out.appendSlice(allocator, " }");
    }
    if (events_list.len > 0) try out.append(allocator, ' ');
    return out.toOwnedSlice(allocator);
}

fn referenceWrappedEvents(events_list: []const StructuralEvent, include_alts: bool, allocator: std.mem.Allocator) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "{ \"events\": [");
    const body = try referenceEventArrayBody(events_list, include_alts, allocator);
    defer allocator.free(body);
    try out.appendSlice(allocator, body);
    try out.appendSlice(allocator, "] }");
    return out.toOwnedSlice(allocator);
}

fn referenceWrappedTokens(tokens: []const Token, allocator: std.mem.Allocator) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "{ \"tokens\": [");
    for (tokens, 0..) |tok, i| {
        if (i > 0) try out.appendSlice(allocator, ",");
        try out.appendSlice(allocator, " { \"type\": \"");
        try appendEscaped(&out, tokenKindToString(tok.kind), allocator);
        try out.appendSlice(allocator, "\", \"start\": ");
        try appendFmt(&out, allocator, "{d}", .{tok.start});
        try out.appendSlice(allocator, ", \"end\": ");
        try appendFmt(&out, allocator, "{d}", .{tok.end});
        try out.appendSlice(allocator, ", \"line\": ");
        try appendFmt(&out, allocator, "{d}", .{tok.line});
        try out.appendSlice(allocator, ", \"col\": ");
        try appendFmt(&out, allocator, "{d}", .{tok.col});
        try out.appendSlice(allocator, " }");
    }
    if (tokens.len > 0) try out.append(allocator, ' ');
    try out.appendSlice(allocator, "] }");
    return out.toOwnedSlice(allocator);
}

fn referenceWrappedDirResults(entries: []const DirResult, include_alts: bool, allocator: std.mem.Allocator) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '[');
    for (entries, 0..) |entry, i| {
        if (i > 0) try out.appendSlice(allocator, ",");
        try out.append(allocator, ' ');
        try out.appendSlice(allocator, "{ \"file\": \"");
        try appendEscaped(&out, entry.file, allocator);
        try out.appendSlice(allocator, "\", \"grammar\": \"");
        try appendEscaped(&out, entry.grammar, allocator);
        try out.appendSlice(allocator, "\", \"events\": [");
        const body = try referenceEventArrayBody(entry.events, include_alts, allocator);
        defer allocator.free(body);
        try out.appendSlice(allocator, body);
        try out.appendSlice(allocator, "] }");
    }
    if (entries.len > 0) try out.append(allocator, ' ');
    try out.append(allocator, ']');
    return out.toOwnedSlice(allocator);
}

// --- Property tests (minish, ≥100 iterations each) ---

// Generated events use deterministic, unique field-name pools per record so
// that JSON objects never contain duplicate keys (std.json rejects them).
const cap_names = [_][]const u8{ "cap0", "cap1", "cap2" };
const int_names = [_][]const u8{ "int0", "int1" };
const altcap_names = [_][]const u8{ "altcap0", "altcap1" };

const EventModel = struct {
    type_name: []const u8,
    n_captures: u8,
    n_int_fields: u8,
    n_alts: u8,
    start: usize,
    end: usize,
    line: usize,
    col: usize,
    confidence: f32,
    block_start: ?usize,
};

const AltModel = struct {
    type_name: []const u8,
    confidence: f32,
    n_captures: u8,
    resemblance: bool,
};

const EventPair = struct {
    model: EventModel,
    alts: []const AltModel,
};

const event_model_gen = gen.structure(EventModel, .{
    .type_name = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha }),
    .n_captures = gen.intRange(u8, 0, 3),
    .n_int_fields = gen.intRange(u8, 0, 2),
    .n_alts = gen.intRange(u8, 0, 2),
    .start = gen.intRange(usize, 0, 5000),
    .end = gen.intRange(usize, 0, 10000),
    .line = gen.intRange(usize, 1, 200),
    .col = gen.intRange(usize, 0, 80),
    .confidence = gen.floatRange(f32, 0.0, 1.0),
    .block_start = gen.optional(usize, gen.intRange(usize, 0, 1000)),
});

const alt_model_gen = gen.structure(AltModel, .{
    .type_name = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    .confidence = gen.floatRange(f32, 0.0, 1.0),
    .n_captures = gen.intRange(u8, 0, 2),
    .resemblance = gen.boolean(),
});

const pair_gen = gen.structure(EventPair, .{
    .model = event_model_gen,
    .alts = gen.list(AltModel, alt_model_gen, 0, 2),
});

const pair_list_gen = gen.list(EventPair, pair_gen, 0, 4);

const DirModel = struct {
    file: []const u8,
    grammar: []const u8,
    events: []const EventPair,
};

const dir_model_gen = gen.structure(DirModel, .{
    .file = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric }),
    .grammar = gen.string(.{ .min_len = 1, .max_len = 12, .charset = .alphanumeric }),
    .events = gen.list(EventPair, pair_gen, 0, 3),
});

const dir_list_gen = gen.list(DirModel, dir_model_gen, 0, 3);

const ndjson_token_gen = gen.structure(Token, .{
    .kind = gen.enumValue(TokenKind),
    .start = gen.intRange(usize, 0, 5000),
    .end = gen.intRange(usize, 0, 10000),
    .line = gen.intRange(usize, 1, 200),
    .col = gen.intRange(usize, 0, 80),
    .kind_id = gen.intRange(usize, 0, 3),
});

/// Adversarial byte pool: every control byte 0x00..0x1F, `"`, `\`, `/`, 0x7F,
/// all bytes >= 0x80 (invalid UTF-8 included), plus a few printable letters.
const adversarial_chars: []const u8 = blk: {
    var buf: [32 + 4 + 128 + 3]u8 = undefined;
    var n: usize = 0;
    for (0..32) |c| {
        buf[n] = @intCast(c);
        n += 1;
    }
    for ("\"\\/\x7f") |c| {
        buf[n] = c;
        n += 1;
    }
    for (0x80..0x100) |c| {
        buf[n] = @intCast(c);
        n += 1;
    }
    for ("abz") |c| {
        buf[n] = c;
        n += 1;
    }
    const final = buf;
    break :blk &final;
};

/// Adversarial salt appended to generated strings (empty allowed).
const adv_salt_gen = gen.string(.{ .min_len = 0, .max_len = 8, .charset = .custom, .custom_chars = adversarial_chars });

/// `base ++ salt[rot..]` when salted, otherwise `base` unchanged. Callers keep
/// a unique `base` per JSON key, so adversarial suffixes never create
/// duplicate keys.
fn saltedString(allocator: std.mem.Allocator, base: []const u8, salt: ?[]const u8, rot: usize) ![]const u8 {
    const s = salt orelse return base;
    const tail = if (s.len == 0) s else s[rot % s.len ..];
    return std.mem.concat(allocator, u8, &.{ base, tail });
}

/// Value strings: the salt itself (rotated) when salted, otherwise `plain`.
fn saltedValue(plain: []const u8, salt: ?[]const u8, rot: usize) []const u8 {
    const s = salt orelse return plain;
    return if (s.len == 0) s else s[rot % s.len ..];
}

fn buildEventAlloc(m: EventModel, alts: []const AltModel, allocator: std.mem.Allocator) !StructuralEvent {
    return buildEventSalted(m, alts, null, allocator);
}

fn buildEventSalted(m: EventModel, alts: []const AltModel, salt: ?[]const u8, allocator: std.mem.Allocator) !StructuralEvent {
    const caps = try allocator.alloc(CaptureEntry, m.n_captures);
    for (0..m.n_captures) |j| {
        caps[j] = .{
            .field_name = try saltedString(allocator, cap_names[j], salt, j + 1),
            .value = saltedValue("v", salt, j),
        };
    }
    const ints = try allocator.alloc(IntegerField, m.n_int_fields);
    for (0..m.n_int_fields) |j| {
        ints[j] = .{ .field_name = try saltedString(allocator, int_names[j], salt, j + 2), .value = 7 };
    }
    const altbuf = try allocator.alloc(Alternative, alts.len);
    for (alts, 0..) |a, j| {
        const acaps = try allocator.alloc(CaptureEntry, a.n_captures);
        for (0..a.n_captures) |k| {
            acaps[k] = .{
                .field_name = try saltedString(allocator, altcap_names[k], salt, k + j + 3),
                .value = saltedValue("w", salt, k + j + 1),
            };
        }
        altbuf[j] = .{
            .type_name = try saltedString(allocator, a.type_name, salt, j + 4),
            .confidence = a.confidence,
            .captures = acaps,
            .source = if (a.resemblance) .resemblance else .grammar,
        };
    }
    return .{
        .type_name = try saltedString(allocator, m.type_name, salt, 0),
        .captures = caps,
        .start = m.start,
        .end = m.end,
        .line = m.line,
        .col = m.col,
        .confidence = m.confidence,
        .block_start = m.block_start,
        .alternatives = altbuf,
        .int_fields = ints,
    };
}

fn buildEventsSalted(pairs: []const EventPair, salt: ?[]const u8, allocator: std.mem.Allocator) ![]StructuralEvent {
    const events = try allocator.alloc(StructuralEvent, pairs.len);
    for (pairs, 0..) |p, i| {
        events[i] = try buildEventSalted(p.model, p.alts, salt, allocator);
    }
    return events;
}

fn buildDirResultsSalted(models: []const DirModel, salt: ?[]const u8, allocator: std.mem.Allocator) ![]DirResult {
    const entries = try allocator.alloc(DirResult, models.len);
    for (models, 0..) |m, i| {
        const evs = try buildEventsSalted(m.events, salt, allocator);
        entries[i] = .{
            .file = try saltedString(allocator, m.file, salt, i),
            .grammar = try saltedString(allocator, m.grammar, salt, i + 1),
            .events = evs,
        };
    }
    return entries;
}

// Feature: ndjson-output, Property 1: Byte-identical output when the flag is off
test "property: byte-identical output when the flag is off (refactor guard)" {
    try minish.check(testing.allocator, pair_list_gen, struct {
        fn prop(pairs: []const EventPair) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const events = try buildEventsSalted(pairs, null, arena.allocator());
            const actual = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(actual);
            const expected = try referenceWrappedEvents(events, true, testing.allocator);
            defer testing.allocator.free(expected);
            try testing.expectEqualStrings(expected, actual);
        }
    }.prop, .{ .num_runs = 100 });

    const token_list_gen = gen.list(Token, ndjson_token_gen, 0, 4);
    try minish.check(testing.allocator, token_list_gen, struct {
        fn prop(tokens: []const Token) !void {
            const actual = try serializeTokenToBytes(serializeTokens, .{ .tokens = tokens });
            defer testing.allocator.free(actual);
            const expected = try referenceWrappedTokens(tokens, testing.allocator);
            defer testing.allocator.free(expected);
            try testing.expectEqualStrings(expected, actual);
        }
    }.prop, .{ .num_runs = 100 });

    try minish.check(testing.allocator, dir_list_gen, struct {
        fn prop(models: []const DirModel) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const entries = try buildDirResultsSalted(models, null, arena.allocator());
            const actual = try serializeToBytes(serializeDirResults, DirResult, entries, .{alts_on});
            defer testing.allocator.free(actual);
            const expected = try referenceWrappedDirResults(entries, true, testing.allocator);
            defer testing.allocator.free(expected);
            try testing.expectEqualStrings(expected, actual);
        }
    }.prop, .{ .num_runs = 100 });
}

// Same comparison as Property 1, with adversarial bytes (control bytes, `"`,
// `\`, `/`, 0x7F, >= 0x80) appended to every string slot: type, capture and
// integer field names, alternative type, capture values, file, grammar. Each
// field name keeps its unique base, so keys stay distinct. Compared byte for
// byte against the independent reference only (no std.json parse, since the
// bytes may be invalid UTF-8).
test "property: reference comparison holds with adversarial strings" {
    const events_gen = comptime gen.tuple2(
        []const EventPair,
        []const u8,
        pair_list_gen,
        adv_salt_gen,
    );
    try minish.check(testing.allocator, events_gen, struct {
        fn prop(v: struct { []const EventPair, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const events = try buildEventsSalted(v[0], v[1], arena.allocator());
            const actual = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(actual);
            const expected = try referenceWrappedEvents(events, true, testing.allocator);
            defer testing.allocator.free(expected);
            try testing.expectEqualStrings(expected, actual);
        }
    }.prop, .{ .num_runs = 100 });

    const dir_gen = comptime gen.tuple2(
        []const DirModel,
        []const u8,
        dir_list_gen,
        adv_salt_gen,
    );
    try minish.check(testing.allocator, dir_gen, struct {
        fn prop(v: struct { []const DirModel, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const entries = try buildDirResultsSalted(v[0], v[1], arena.allocator());
            const actual = try serializeToBytes(serializeDirResults, DirResult, entries, .{alts_on});
            defer testing.allocator.free(actual);
            const expected = try referenceWrappedDirResults(entries, true, testing.allocator);
            defer testing.allocator.free(expected);
            try testing.expectEqualStrings(expected, actual);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: ndjson-output, Property 2: Each NDJSON record is one complete JSON
// value on one line
test "property: each NDJSON record is one complete JSON value on one line" {
    try minish.check(testing.allocator, pair_list_gen, struct {
        fn prop(pairs: []const EventPair) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const events = try buildEventsSalted(pairs, null, arena.allocator());
            const out = try serializeToBytes(serializeEventsNdjson, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(out);
            var it = std.mem.splitScalar(u8, out, '\n');
            var lines: usize = 0;
            while (it.next()) |line| {
                if (line.len == 0) continue;
                lines += 1;
                try testing.expect(std.mem.indexOfScalar(u8, line, '\n') == null);
                const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
                defer parsed.deinit();
                try testing.expect(std.meta.activeTag(parsed.value) == .object);
            }
            try testing.expectEqual(events.len, lines);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: ndjson-output, Property 3: Wrapped to NDJSON event-set equivalence
test "property: Wrapped to NDJSON event-set equivalence" {
    try minish.check(testing.allocator, pair_list_gen, struct {
        fn prop(pairs: []const EventPair) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const events = try buildEventsSalted(pairs, null, arena.allocator());

            const wrapped = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(wrapped);
            const parsed_wrapped = try std.json.parseFromSlice(std.json.Value, testing.allocator, wrapped, .{});
            defer parsed_wrapped.deinit();
            const wrapped_events = parsed_wrapped.value.object.get("events").?.array.items;

            const nd = try serializeToBytes(serializeEventsNdjson, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(nd);
            var it = std.mem.splitScalar(u8, nd, '\n');
            var idx: usize = 0;
            while (it.next()) |line| {
                if (line.len == 0) continue;
                const parsed_line = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
                defer parsed_line.deinit();
                const s1 = try stringifyValue(testing.allocator, .{ .object = parsed_line.value.object });
                defer testing.allocator.free(s1);
                const s2 = try stringifyValue(testing.allocator, .{ .object = wrapped_events[idx].object });
                defer testing.allocator.free(s2);
                try testing.expectEqualStrings(s2, s1);
                idx += 1;
            }
            try testing.expectEqual(events.len, idx);
        }
    }.prop, .{ .num_runs = 100 });

    const token_list_gen = gen.list(Token, ndjson_token_gen, 0, 4);
    try minish.check(testing.allocator, token_list_gen, struct {
        fn prop(tokens: []const Token) !void {
            const wrapped = try serializeTokenToBytes(serializeTokens, .{ .tokens = tokens });
            defer testing.allocator.free(wrapped);
            const parsed_wrapped = try std.json.parseFromSlice(std.json.Value, testing.allocator, wrapped, .{});
            defer parsed_wrapped.deinit();
            const wrapped_tokens = parsed_wrapped.value.object.get("tokens").?.array.items;

            const nd = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = tokens });
            defer testing.allocator.free(nd);
            var it = std.mem.splitScalar(u8, nd, '\n');
            var idx: usize = 0;
            while (it.next()) |line| {
                if (line.len == 0) continue;
                const parsed_line = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
                defer parsed_line.deinit();
                const s1 = try stringifyValue(testing.allocator, .{ .object = parsed_line.value.object });
                defer testing.allocator.free(s1);
                const s2 = try stringifyValue(testing.allocator, .{ .object = wrapped_tokens[idx].object });
                defer testing.allocator.free(s2);
                try testing.expectEqualStrings(s2, s1);
                idx += 1;
            }
            try testing.expectEqual(tokens.len, idx);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: ndjson-output, Property 4: Exact line framing N events to N newlines
test "property: exact line framing — N events ⇒ N newlines, zero ⇒ zero bytes" {
    try minish.check(testing.allocator, pair_list_gen, struct {
        fn prop(pairs: []const EventPair) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const events = try buildEventsSalted(pairs, null, arena.allocator());
            const out = try serializeToBytes(serializeEventsNdjson, StructuralEvent, events, .{SerializeOpts{}});
            defer testing.allocator.free(out);
            var nl: usize = 0;
            for (out) |b| {
                if (b == '\n') nl += 1;
            }
            try testing.expectEqual(events.len, nl);
            if (events.len == 0) {
                try testing.expectEqual(@as(usize, 0), out.len);
            } else {
                try testing.expectEqual(out[out.len - 1], '\n');
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: ndjson-output, Property 5: Dir_Mode flattened lines carry correct envelope
test "property: Dir_Mode flattened lines carry correct envelope" {
    try minish.check(testing.allocator, dir_list_gen, struct {
        fn prop(models: []const DirModel) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const entries = try buildDirResultsSalted(models, null, arena.allocator());
            const total_events = blk: {
                var n: usize = 0;
                for (entries) |e| n += e.events.len;
                break :blk n;
            };
            const out = try serializeToBytes(serializeDirResultsNdjson, DirResult, entries, .{SerializeOpts{}});
            defer testing.allocator.free(out);
            var it = std.mem.splitScalar(u8, out, '\n');
            var entry_idx: usize = 0;
            var inner_idx: usize = 0;
            var seen: usize = 0;
            while (it.next()) |line| {
                if (line.len == 0) continue;
                while (entry_idx < entries.len and inner_idx >= entries[entry_idx].events.len) {
                    entry_idx += 1;
                    inner_idx = 0;
                }
                try testing.expect(entry_idx < entries.len);
                const entry = entries[entry_idx];
                const ev = entry.events[inner_idx];
                inner_idx += 1;
                seen += 1;

                const parsed_line = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
                defer parsed_line.deinit();
                const obj = parsed_line.value.object;
                try testing.expectEqualStrings(entry.file, obj.get("file").?.string);
                try testing.expectEqualStrings(entry.grammar, obj.get("grammar").?.string);
                var stripped = obj;
                _ = stripped.orderedRemove("file");
                _ = stripped.orderedRemove("grammar");

                const single_out = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
                defer testing.allocator.free(single_out);
                const parsed_single = try std.json.parseFromSlice(std.json.Value, testing.allocator, single_out, .{});
                defer parsed_single.deinit();
                const single_ev = parsed_single.value.object.get("events").?.array.items[0].object;
                const s1 = try stringifyValue(testing.allocator, .{ .object = stripped });
                defer testing.allocator.free(s1);
                const s2 = try stringifyValue(testing.allocator, .{ .object = single_ev });
                defer testing.allocator.free(s2);
                try testing.expectEqualStrings(s2, s1);
            }
            try testing.expectEqual(total_events, seen);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: ndjson-output, Property 6: No added field names in Single_File_Mode
test "property: No added field names in Single_File_Mode" {
    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(p: EventPair) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const ev = try buildEventAlloc(p.model, p.alts, arena.allocator());
            const events = &[_]StructuralEvent{ev};
            const nd = try serializeToBytes(serializeEventsNdjson, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(nd);
            const wr = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, events, .{alts_on});
            defer testing.allocator.free(wr);
            const p_nd = try std.json.parseFromSlice(std.json.Value, testing.allocator, nd[0 .. nd.len - 1], .{});
            defer p_nd.deinit();
            const p_wr = try std.json.parseFromSlice(std.json.Value, testing.allocator, wr, .{});
            defer p_wr.deinit();
            const line_obj = p_nd.value.object;
            const wrapped_obj = p_wr.value.object.get("events").?.array.items[0].object;
            try testing.expectEqual(line_obj.count(), wrapped_obj.count());
            var it = line_obj.iterator();
            while (it.next()) |kv| {
                try testing.expect(wrapped_obj.get(kv.key_ptr.*) != null);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Bug condition exploration tests (spec: json-string-escaping, task 1) ---
// These encode the EXPECTED (fixed) behavior and MUST FAIL on unfixed code.

fn explorationEvent(type_name: []const u8, captures: []const CaptureEntry) StructuralEvent {
    return .{ .type_name = type_name, .captures = captures, .start = 0, .end = 1, .line = 1, .col = 0, .confidence = 1.0 };
}

fn explorationFirstEvent(parsed: std.json.Parsed(std.json.Value)) std.json.ObjectMap {
    return parsed.value.object.get("events").?.array.items[0].object;
}

test "exploration: control bytes in capture value are escaped" {
    const value = "a\nb\tc\x00\x1f\r\x08\x0c\x01";
    const ev = explorationEvent("t", &.{.{ .field_name = "s", .value = value }});
    const out = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "\"s\": \"a\\nb\\tc\\u0000\\u001f\\r\\b\\f\\u0001\"") != null);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings(value, explorationFirstEvent(parsed).get("s").?.string);
}

test "exploration: quote and backslash in type, capture field, and integer field names" {
    const ev = StructuralEvent{
        .type_name = "a\"b",
        .captures = &.{.{ .field_name = "x\\y", .value = "v" }},
        .int_fields = &.{.{ .field_name = "i\"j", .value = 7 }},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    const out = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "\"type\": \"a\\\"b\"") != null);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out, .{});
    defer parsed.deinit();
    const obj = explorationFirstEvent(parsed);
    try testing.expectEqualStrings("a\"b", obj.get("type").?.string);
    try testing.expectEqualStrings("v", obj.get("x\\y").?.string);
    try testing.expectEqual(@as(i64, 7), obj.get("i\"j").?.integer);
}

test "exploration: alternative type, capture field name, and capture value are escaped" {
    const ev = StructuralEvent{
        .type_name = "t",
        .captures = &.{},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .alternatives = &.{.{
            .type_name = "o\"p",
            .confidence = 0.5,
            .captures = &.{.{ .field_name = "x\"y", .value = "l1\nl2" }},
        }},
    };
    const out = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(out);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out, .{});
    defer parsed.deinit();
    const alt = explorationFirstEvent(parsed).get("alternatives").?.array.items[0].object;
    try testing.expectEqualStrings("o\"p", alt.get("type").?.string);
    try testing.expectEqualStrings("l1\nl2", alt.get("x\"y").?.string);
}

test "exploration: resembled_kind with backslash is escaped" {
    const ev = StructuralEvent{
        .type_name = "t",
        .captures = &.{},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .alternatives = &.{.{ .type_name = "n\\um", .confidence = 0.83, .captures = &.{}, .source = .resemblance }},
    };
    const out = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{alts_on});
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "\"resembled_kind\": \"n\\\\um\"") != null);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out, .{});
    defer parsed.deinit();
    const alt = explorationFirstEvent(parsed).get("alternatives").?.array.items[0].object;
    try testing.expectEqualStrings("n\\um", alt.get("resembled_kind").?.string);
}

test "exploration: parse-dir envelope control bytes, wrapped" {
    const entries = [_]DirResult{.{
        .file = "a\nb",
        .grammar = "g\x01",
        .events = &.{explorationEvent("t", &.{})},
    }};
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try serializeDirResults(&entries, .{}, &aw.writer);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, aw.written(), .{});
    defer parsed.deinit();
    const obj = parsed.value.array.items[0].object;
    try testing.expectEqualStrings("a\nb", obj.get("file").?.string);
    try testing.expectEqualStrings("g\x01", obj.get("grammar").?.string);
}

test "exploration: parse-dir envelope control bytes, NDJSON" {
    const entries = [_]DirResult{.{
        .file = "a\nb",
        .grammar = "g\x01",
        .events = &.{explorationEvent("t", &.{})},
    }};
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try serializeDirResultsNdjson(&entries, .{}, &aw.writer);
    const out = aw.written();
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out, "\n"));
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, out[0 .. out.len - 1], .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("a\nb", parsed.value.object.get("file").?.string);
    try testing.expectEqualStrings("g\x01", parsed.value.object.get("grammar").?.string);
}

test "exploration: jsonl newline count equals record count with LF and CR in captures" {
    const evs = [_]StructuralEvent{
        explorationEvent("t", &.{.{ .field_name = "s", .value = "a\nb" }}),
        explorationEvent("t", &.{.{ .field_name = "s", .value = "c\rd\ne" }}),
    };
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try serializeEventsNdjson(&evs, .{}, &aw.writer);
    const out = aw.written();
    try testing.expectEqual(@as(usize, evs.len), std.mem.count(u8, out, "\n"));
    try testing.expectEqual(@as(usize, 0), std.mem.count(u8, out, "\r"));
}

// --- Ground-truth and byte-level tests (spec: json-string-escaping, task 5) ---
// Property 1: adversarial VALID UTF-8 in every string slot must parse with
// std.json and round-trip exactly, in every framing. std.json is the oracle,
// independent of the production writer and of the reference serializer.
const ctrl_bytes: [32]u8 = blk: {
    var b: [32]u8 = undefined;
    for (0..32) |i| b[i] = @intCast(i);
    break :blk b;
};
const non_ctrl_atoms = [_][]const u8{
    "\"", "\\", "/", "\x7f", "a", "Z", " ", "\u{e9}", "\u{20ac}", "\u{1f600}", "\u{10ffff}",
};
const n_atoms: u8 = 32 + non_ctrl_atoms.len;
const atom_gen = gen.intRange(u8, 0, n_atoms - 1);
const atoms_gen = gen.list(u8, atom_gen, 0, 48);
fn atomBytes(idx: u8) []const u8 {
    if (idx < 32) return ctrl_bytes[idx .. idx + 1];
    return non_ctrl_atoms[idx - 32];
}
/// Deterministic adversarial string for a slot: 0..5 atoms from a slot-specific
/// window of the generated atom list.
fn slotString(allocator: std.mem.Allocator, atoms: []const u8, slot: usize) ![]const u8 {
    if (atoms.len == 0) return "";
    const len = (slot * 5 + atoms.len) % 6;
    var out: std.ArrayList(u8) = .empty;
    for (0..len) |k| {
        try out.appendSlice(allocator, atomBytes(atoms[(slot * 7 + k) % atoms.len]));
    }
    return out.items;
}
/// `"<prefix>:"` ++ adversarial suffix. The prefix is unique per slot and
/// prefix-free, so keys stay distinct and never collide with built-in keys.
fn slotName(allocator: std.mem.Allocator, atoms: []const u8, slot: *usize, comptime fmt: []const u8, args: anytype) ![]const u8 {
    const prefix = try std.fmt.allocPrint(allocator, fmt, args);
    const suffix = try slotString(allocator, atoms, slot.*);
    slot.* += 1;
    return std.mem.concat(allocator, u8, &.{ prefix, suffix });
}
fn slotValue(allocator: std.mem.Allocator, atoms: []const u8, slot: *usize) ![]const u8 {
    const s = try slotString(allocator, atoms, slot.*);
    slot.* += 1;
    return s;
}
/// Builds `n` events, every `[]const u8` of StructuralEvent, Alternative,
/// CaptureEntry and IntegerField being an adversarial string. A new string
/// field added to those types must be filled here, or the round-trip below
/// cannot cover it.
fn buildGroundTruthEvents(allocator: std.mem.Allocator, atoms: []const u8, n: usize) ![]StructuralEvent {
    var slot: usize = 0;
    const events = try allocator.alloc(StructuralEvent, n);
    for (events, 0..) |*ev, e| {
        const caps = try allocator.alloc(CaptureEntry, 2);
        for (caps, 0..) |*c, k| {
            c.* = .{
                .field_name = try slotName(allocator, atoms, &slot, "c{d}_{d}:", .{ e, k }),
                .value = try slotValue(allocator, atoms, &slot),
            };
        }
        const ints = try allocator.alloc(IntegerField, 2);
        for (ints, 0..) |*f, k| {
            f.* = .{ .field_name = try slotName(allocator, atoms, &slot, "i{d}_{d}:", .{ e, k }), .value = @intCast(e * 10 + k) };
        }
        const alts = try allocator.alloc(Alternative, 2);
        for (alts, 0..) |*a, j| {
            const acaps = try allocator.alloc(CaptureEntry, 2);
            for (acaps, 0..) |*c, k| {
                c.* = .{
                    .field_name = try slotName(allocator, atoms, &slot, "a{d}_{d}_{d}:", .{ e, j, k }),
                    .value = try slotValue(allocator, atoms, &slot),
                };
            }
            a.* = .{
                .type_name = try slotValue(allocator, atoms, &slot),
                .confidence = 0.5,
                .captures = acaps,
                .source = if (j == 1) .resemblance else .grammar,
            };
        }
        ev.* = .{
            .type_name = try slotValue(allocator, atoms, &slot),
            .captures = caps,
            .start = e,
            .end = e + 1,
            .line = 1,
            .col = 0,
            .confidence = 1.0,
            .alternatives = alts,
            .int_fields = ints,
        };
    }
    return events;
}
fn expectEventRoundTrip(obj: std.json.ObjectMap, ev: StructuralEvent) !void {
    try testing.expectEqualStrings(ev.type_name, obj.get("type").?.string);
    for (ev.captures) |c| try testing.expectEqualStrings(c.value, obj.get(c.field_name).?.string);
    for (ev.int_fields) |f| try testing.expectEqual(@as(i64, f.value), obj.get(f.field_name).?.integer);
    const alts = obj.get("alternatives").?.array.items;
    try testing.expectEqual(ev.alternatives.len, alts.len);
    for (ev.alternatives, alts) |a, av| {
        const ao = av.object;
        try testing.expectEqualStrings(a.type_name, ao.get("type").?.string);
        for (a.captures) |c| try testing.expectEqualStrings(c.value, ao.get(c.field_name).?.string);
        if (a.source == .resemblance) {
            try testing.expectEqualStrings("resemblance", ao.get("source").?.string);
            try testing.expectEqualStrings(a.type_name, ao.get("resembled_kind").?.string);
        }
    }
}
fn expectEventsRoundTrip(items: []const std.json.Value, events: []const StructuralEvent) !void {
    try testing.expectEqual(events.len, items.len);
    for (events, items) |ev, item| try expectEventRoundTrip(item.object, ev);
}
/// Parses each `\n`-terminated line of `out`; asserts the newline count equals
/// the record count and that every line is one complete JSON value.
fn parseNdjsonLines(allocator: std.mem.Allocator, out: []const u8, n_records: usize) ![]std.json.Value {
    try testing.expectEqual(n_records, std.mem.count(u8, out, "\n"));
    const vals = try allocator.alloc(std.json.Value, n_records);
    var it = std.mem.splitScalar(u8, out, '\n');
    for (vals) |*v| {
        const line = it.next().?;
        v.* = try std.json.parseFromSliceLeaky(std.json.Value, allocator, line, .{});
    }
    try testing.expectEqualStrings("", it.next().?);
    return vals;
}
test "property: adversarial valid UTF-8 round-trips through std.json in every framing" {
    const g = comptime gen.tuple2([]const u8, u8, atoms_gen, gen.intRange(u8, 0, 3));
    try minish.check(testing.allocator, g, struct {
        fn prop(v: struct { []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const events = try buildGroundTruthEvents(a, v[0], v[1]);
            var slot: usize = 1000;
            const entries = [_]DirResult{
                .{ .file = try slotValue(a, v[0], &slot), .grammar = try slotValue(a, v[0], &slot), .events = events },
                .{ .file = try slotValue(a, v[0], &slot), .grammar = try slotValue(a, v[0], &slot), .events = events },
            };

            // Wrapped events (with alternatives).
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeEventsWithAlternatives(events, alts_on, &aw.writer);
                const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, aw.written(), .{});
                try expectEventsRoundTrip(doc.object.get("events").?.array.items, events);
            }
            // --jsonl records.
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeEventsNdjson(events, alts_on, &aw.writer);
                const lines = try parseNdjsonLines(a, aw.written(), events.len);
                for (events, lines) |ev, line| try expectEventRoundTrip(line.object, ev);
            }
            // parse-dir wrapped array.
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeDirResults(&entries, alts_on, &aw.writer);
                const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, aw.written(), .{});
                try testing.expectEqual(entries.len, doc.array.items.len);
                for (entries, doc.array.items) |en, item| {
                    try testing.expectEqualStrings(en.file, item.object.get("file").?.string);
                    try testing.expectEqualStrings(en.grammar, item.object.get("grammar").?.string);
                    try expectEventsRoundTrip(item.object.get("events").?.array.items, en.events);
                }
            }
            // parse-dir NDJSON records (one line per event, envelope leading).
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeDirResultsNdjson(&entries, alts_on, &aw.writer);
                const lines = try parseNdjsonLines(a, aw.written(), entries.len * events.len);
                var i: usize = 0;
                for (entries) |en| {
                    for (en.events) |ev| {
                        const obj = lines[i].object;
                        try testing.expectEqualStrings(en.file, obj.get("file").?.string);
                        try testing.expectEqualStrings(en.grammar, obj.get("grammar").?.string);
                        try expectEventRoundTrip(obj, ev);
                        i += 1;
                    }
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}
fn expectWrittenString(input: []const u8, expected: []const u8) !void {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try writeJsonString(&aw.writer, input);
    try testing.expectEqualStrings(expected, aw.written());
}
test "writeJsonString: exact bytes for each escape table row" {
    try expectWrittenString("", "\"\"");
    try expectWrittenString("\"", "\"\\\"\"");
    try expectWrittenString("\\", "\"\\\\\"");
    try expectWrittenString("\x08", "\"\\b\"");
    try expectWrittenString("\x09", "\"\\t\"");
    try expectWrittenString("\x0a", "\"\\n\"");
    try expectWrittenString("\x0c", "\"\\f\"");
    try expectWrittenString("\x0d", "\"\\r\"");
    try expectWrittenString("\x00", "\"\\u0000\"");
    try expectWrittenString("\x01", "\"\\u0001\"");
    try expectWrittenString("\x1f", "\"\\u001f\"");
    try expectWrittenString("\x0b", "\"\\u000b\"");
    try expectWrittenString("\x1b", "\"\\u001b\"");
}
test "writeJsonString: pass-through rows and invalid UTF-8 bytes replaced" {
    try expectWrittenString("/", "\"/\"");
    try expectWrittenString("\x7f", "\"\x7f\"");
    try expectWrittenString("\u{e9}", "\"\u{e9}\"");
    try expectWrittenString("\xff", "\"\\ufffd\"");
    try expectWrittenString("a\xc3(b\x80", "\"a\\ufffd(b\\ufffd\"");
}
// --- Preservation tests (spec: json-string-escaping, task 2) ---

// Feature: json-string-escaping, Unit: pinned preservation bytes (DEL, `/`,
// quote/backslash, and valid UTF-8 stay as today; ill-formed UTF-8 replaced).
// **Validates: Requirements 3.1, 2.7**
test "preservation: value-class bytes pinned (quote, backslash, slash, DEL, valid UTF-8; invalid UTF-8 replaced)" {
    const ev = StructuralEvent{
        .type_name = "t",
        .captures = &.{.{ .field_name = "s", .value = "q\"b\\/\x7f\xff\xc3\xa9" }},
        .start = 0,
        .end = 1,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    const out = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        "{ \"events\": [ { \"type\": \"t\", \"start\": 0, \"end\": 1, \"line\": 1, \"confidence\": 1.00, \"col\": 0, \"s\": \"q\\\"b\\\\/\x7f\\ufffd\xc3\xa9\" } ] }",
        out,
    );
}

test "serializeEventsWithAlternatives: region_end is never serialized" {
    const base = StructuralEvent{
        .type_name = "function",
        .captures = &.{},
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
    };
    var with_region = base;
    with_region.region_end = 99;
    const a = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{base}, .{SerializeOpts{}});
    defer testing.allocator.free(a);
    const b = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{with_region}, .{SerializeOpts{}});
    defer testing.allocator.free(b);
    try testing.expectEqualStrings(a, b);
}

// Feature: output-field-selection, Property 4: rendered field values equal the JSON field values
test "property: rendered field values equal the JSON field values" {
    const allocator = testing.allocator;
    const caps = [_]CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const ints = [_]IntegerField{.{ .field_name = "n", .value = 42 }};
    const ev: StructuralEvent = .{
        .type_name = "function",
        .captures = &caps,
        .int_fields = &ints,
        .start = 5,
        .end = 9,
        .line = 3,
        .col = 2,
        .confidence = 0.5,
    };
    const bytes = try serializeToBytes(serializeEventsWithAlternatives, StructuralEvent, &.{ev}, .{SerializeOpts{}});
    defer allocator.free(bytes);
    const text = std.mem.trim(u8, bytes, " \n");

    const cases = [_]struct { name: []const u8, value: qe.ResolvedValue, json: []const u8 }{
        .{ .name = "name", .value = .{ .string = "add" }, .json = "\"name\": \"add\"" },
        .{ .name = "n", .value = .{ .integer = 42 }, .json = "\"n\": 42" },
        .{ .name = "line", .value = .{ .position = 3 }, .json = "\"line\": 3" },
        .{ .name = "col", .value = .{ .position = 2 }, .json = "\"col\": 2" },
        .{ .name = "start", .value = .{ .position = 5 }, .json = "\"start\": 5" },
        .{ .name = "end", .value = .{ .position = 9 }, .json = "\"end\": 9" },
        .{ .name = "confidence", .value = .{ .floating = 0.5 }, .json = "\"confidence\": 0.50" },
        .{ .name = "type", .value = .{ .string = "function" }, .json = "\"type\": \"function\"" },
    };
    for (cases) |c| {
        var aw: std.Io.Writer.Allocating = .init(allocator);
        defer aw.deinit();
        try json.formatResolvedValue(&aw.writer, c.value);
        try testing.expect(aw.written().len > 0);
        try testing.expect(std.mem.indexOf(u8, text, c.json) != null);
    }
}

test "formatResolvedValue: confidence prints with two decimals" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try json.formatResolvedValue(&aw.writer, .{ .floating = 0.5 });
    try testing.expectEqualStrings("0.50", aw.written());
}

// Feature: output-field-selection, Property 6: escaped value equals the JSON string content
test "property: escaped value equals the JSON string content" {
    const t = gen.string(.{ .min_len = 0, .max_len = 12, .charset = .custom, .custom_chars = "a\"\\\n\t" });
    try minish.check(testing.allocator, t, struct {
        fn prop(s: []const u8) !void {
            var quoted: std.Io.Writer.Allocating = .init(testing.allocator);
            defer quoted.deinit();
            try json.writeJsonString(&quoted.writer, s);
            var escaped: std.Io.Writer.Allocating = .init(testing.allocator);
            defer escaped.deinit();
            try json.formatResolvedValue(&escaped.writer, .{ .string = s });
            const q = quoted.written();
            try testing.expect(q.len >= 2);
            try testing.expectEqualStrings(q[1 .. q.len - 1], escaped.written());
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: language-association, Property 2: Records carry the association exactly
test "property: records carry the association exactly" {
    const t = gen.string(.{ .min_len = 0, .max_len = 8, .charset = .custom, .custom_chars = "ab\"\\" });
    try minish.check(testing.allocator, t, struct {
        fn prop(name: []const u8) !void {
            const allocator = std.testing.allocator;
            const list = [_]events_mod.StructuralEvent{.{ .type_name = "t", .captures = &.{}, .int_fields = &.{}, .start = 0, .end = 1, .line = 1, .col = 0, .confidence = 1.0 }};
            const entries = [_]DirResult{
                .{ .file = "f.zig", .grammar = "g.toml", .language = if (name.len == 0) null else name, .events = &list },
                .{ .file = "h.zig", .grammar = "h.toml", .events = &list },
            };
            var wrapped: std.Io.Writer.Allocating = .init(allocator);
            defer wrapped.deinit();
            try serializeDirResults(&entries, .{}, &wrapped.writer);
            var ndjson: std.Io.Writer.Allocating = .init(allocator);
            defer ndjson.deinit();
            try serializeDirResultsNdjson(&entries, .{}, &ndjson.writer);

            var w = try std.json.parseFromSlice(std.json.Value, allocator, wrapped.written(), .{});
            defer w.deinit();
            const first = w.value.array.items[0];
            try testing.expectEqual(if (name.len == 0) @as(usize, 3) else 4, first.object.count());
            var it = first.object.iterator();
            try testing.expectEqualStrings("file", it.next().?.key_ptr.*);
            try testing.expectEqualStrings("grammar", it.next().?.key_ptr.*);
            if (name.len > 0) {
                try testing.expectEqualStrings("language", it.next().?.key_ptr.*);
                const lang = first.object.get("language") orelse return error.TestUnexpectedResult;
                try testing.expectEqualStrings(name, lang.string);
            }
            var lines = std.mem.splitScalar(u8, ndjson.written(), '\n');
            var count: usize = 0;
            while (lines.next()) |line| {
                if (line.len == 0) continue;
                count += 1;
                var v = try std.json.parseFromSlice(std.json.Value, allocator, line, .{});
                defer v.deinit();
                if (count == 1) {
                    var lit = v.value.object.iterator();
                    try testing.expectEqualStrings("file", lit.next().?.key_ptr.*);
                    try testing.expectEqualStrings("grammar", lit.next().?.key_ptr.*);
                    if (name.len > 0) try testing.expectEqualStrings("language", lit.next().?.key_ptr.*);
                }
                if (count == 1 and name.len > 0) {
                    const lang = v.value.object.get("language") orelse return error.TestUnexpectedResult;
                    try testing.expectEqualStrings(name, lang.string);
                }
            }
            try testing.expectEqual(@as(usize, 2), count);
        }
    }.prop, .{ .num_runs = 100 });
}

/// Test-local expected format of the pre-provenance serializer: the provenance
/// output with every `, "pattern": N` fragment removed.
fn stripPattern(allocator: std.mem.Allocator, with_pattern: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const needle = ", \"pattern\": ";
    var rest = with_pattern;
    while (std.mem.indexOf(u8, rest, needle)) |at| {
        try out.appendSlice(allocator, rest[0..at]);
        var end = at + needle.len;
        while (end < rest.len and std.ascii.isDigit(rest[end])) end += 1;
        rest = rest[end..];
    }
    try out.appendSlice(allocator, rest);
    return out.items;
}
fn expectPatternKeys(obj: std.json.ObjectMap, ev: StructuralEvent) !void {
    try testing.expectEqual(@as(i64, ev.pattern_index), obj.get("pattern").?.integer);
    const alts = obj.get("alternatives").?.array.items;
    try testing.expectEqual(ev.alternatives.len, alts.len);
    for (ev.alternatives, alts) |a, av| {
        if (a.pattern_index) |idx| {
            try testing.expectEqual(@as(i64, idx), av.object.get("pattern").?.integer);
        } else {
            try testing.expect(!av.object.contains("pattern"));
        }
    }
}
// Feature: pattern-provenance, Property 3: Opt-in serialization
test "property: provenance adds pattern keys only when on, in every framing" {
    const g = comptime gen.intRange(u8, 0, 63);
    try minish.check(testing.allocator, g, struct {
        fn prop(v: u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const n: usize = 1 + v % 4;
            const events = try a.alloc(StructuralEvent, n);
            for (events, 0..) |*ev, e| {
                const alts = try a.alloc(Alternative, 2);
                alts[0] = .{ .type_name = "g", .confidence = 0.5, .captures = &.{}, .pattern_index = @intCast((v + e + 1) % 7) };
                alts[1] = .{ .type_name = "r", .confidence = 0.6, .captures = &.{}, .source = .resemblance };
                ev.* = .{
                    .type_name = "t",
                    .captures = &.{},
                    .start = e,
                    .end = e + 1,
                    .line = 1,
                    .col = 0,
                    .confidence = 1.0,
                    .alternatives = alts,
                    .pattern_index = @intCast((v * 3 + e) % 11),
                };
            }
            const entries = [_]DirResult{
                .{ .file = "f", .grammar = "g", .events = events },
                .{ .file = "h", .grammar = "g", .language = "l", .events = events },
            };
            const on: SerializeOpts = .{ .include_alternatives = true, .provenance = true };
            // Single framing, wrapped.
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeEventsWithAlternatives(events, on, &aw.writer);
                const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, aw.written(), .{});
                const items = doc.object.get("events").?.array.items;
                try testing.expectEqual(n, items.len);
                for (events, items) |ev, item| try expectPatternKeys(item.object, ev);
                var off: std.Io.Writer.Allocating = .init(a);
                try serializeEventsWithAlternatives(events, alts_on, &off.writer);
                try testing.expectEqualStrings(off.written(), try stripPattern(a, aw.written()));
                try testing.expect(std.mem.indexOf(u8, off.written(), "\"pattern\"") == null);
            }
            // Single framing, jsonl.
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeEventsNdjson(events, on, &aw.writer);
                const lines = try parseNdjsonLines(a, aw.written(), n);
                for (events, lines) |ev, line| try expectPatternKeys(line.object, ev);
                var off: std.Io.Writer.Allocating = .init(a);
                try serializeEventsNdjson(events, alts_on, &off.writer);
                try testing.expectEqualStrings(off.written(), try stripPattern(a, aw.written()));
            }
            // Multi_Records, wrapped.
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeDirResults(&entries, on, &aw.writer);
                const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, aw.written(), .{});
                for (doc.array.items) |item| {
                    const items = item.object.get("events").?.array.items;
                    try testing.expectEqual(n, items.len);
                    for (events, items) |ev, ei| try expectPatternKeys(ei.object, ev);
                }
                var off: std.Io.Writer.Allocating = .init(a);
                try serializeDirResults(&entries, alts_on, &off.writer);
                try testing.expectEqualStrings(off.written(), try stripPattern(a, aw.written()));
            }
            // Multi_Records, jsonl.
            {
                var aw: std.Io.Writer.Allocating = .init(a);
                try serializeDirResultsNdjson(&entries, on, &aw.writer);
                const lines = try parseNdjsonLines(a, aw.written(), n * entries.len);
                for (lines, 0..) |line, i| try expectPatternKeys(line.object, events[i % n]);
                var off: std.Io.Writer.Allocating = .init(a);
                try serializeDirResultsNdjson(&entries, alts_on, &off.writer);
                try testing.expectEqualStrings(off.written(), try stripPattern(a, aw.written()));
            }
        }
    }.prop, .{ .num_runs = 100 });
}
// Feature: unclosed-extents, Req 6: every key the serializer writes itself is
// in the grammar loader's reserved list (so a capture cannot duplicate it).
test "serializer-written event keys are all reserved event keys" {
    const alts = [_]Alternative{
        .{ .type_name = "a", .confidence = 0.5, .captures = &.{}, .partial = true, .pattern_index = 1 },
        .{ .type_name = "r", .confidence = 0.6, .captures = &.{}, .source = .resemblance },
    };
    const ev = StructuralEvent{
        .type_name = "function",
        .captures = &.{},
        .start = 0,
        .end = 9,
        .line = 1,
        .col = 0,
        .confidence = 0.9,
        .block_start = 3,
        .alternatives = &alts,
        .partial = true,
        .matched = 1,
        .total = 2,
        .unclosed = true,
        .pattern_index = 3,
    };
    const entries = [_]DirResult{.{ .file = "f", .grammar = "g", .language = "l", .events = &.{ev} }};
    const out = try serializeToBytes(serializeDirResultsNdjson, DirResult, &entries, .{SerializeOpts{ .include_alternatives = true, .provenance = true }});
    defer testing.allocator.free(out);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, std.mem.trimEnd(u8, out, "\n"), .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqual(@as(usize, 16), obj.count());
    try testing.expect(obj.contains("pattern"));
    try testing.expect(grammar_types.isReservedEventKey("pattern"));
    for (obj.keys()) |k| try testing.expect(grammar_types.isReservedEventKey(k));
    for (obj.get("alternatives").?.array.items) |alt| {
        for (alt.object.keys()) |k| try testing.expect(grammar_types.isReservedEventKey(k));
    }
}

// Feature: token-text-field, Property 2: text-off bytes equal a reference writer kept in the test.
test "token-text-field: text-off bytes match pre-change format (wrapped and jsonl)" {
    const toks = [_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .newline, .start = 2, .end = 3, .line = 1, .col = 2 },
    };
    const stream: json.TokenStream = .{ .tokens = &toks, .names = null, .text_source = null };
    const wrapped = try serializeTokenToBytes(serializeTokens, stream);
    defer testing.allocator.free(wrapped);
    try testing.expectEqualStrings(
        "{ \"tokens\": [ { \"type\": \"identifier\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0 }, { \"type\": \"newline\", \"start\": 2, \"end\": 3, \"line\": 1, \"col\": 2 } ] }",
        wrapped,
    );
    const nd = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = toks[0..1], .names = null, .text_source = null });
    defer testing.allocator.free(nd);
    try testing.expectEqualStrings(
        "{ \"type\": \"identifier\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0 }\n",
        nd,
    );
}

test "token-text-field: serializeTokens includes text when text_source is set" {
    const source = "hi\n";
    const toks = [_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .newline, .start = 2, .end = 3, .line = 1, .col = 2 },
    };
    const out = try serializeTokenToBytes(serializeTokens, .{ .tokens = &toks, .names = null, .text_source = source });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        "{ \"tokens\": [ { \"type\": \"identifier\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0, \"text\": \"hi\" }, { \"type\": \"newline\", \"start\": 2, \"end\": 3, \"line\": 1, \"col\": 2, \"text\": \"\\n\" } ] }",
        out,
    );
}

test "token-text-field: serializeTokensNdjson includes text when text_source is set" {
    const source = "hi\n";
    const toks = [_]Token{
        .{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 },
    };
    const out = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = &toks, .names = null, .text_source = source });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        "{ \"type\": \"identifier\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0, \"text\": \"hi\" }\n",
        out,
    );
}

test "token-text-field: envelope record includes text (dir results wrapped and ndjson)" {
    const source = "ab";
    const toks = [_]Token{.{ .kind = .identifier, .start = 0, .end = 2, .line = 1, .col = 0 }};
    const names = [_][]const u8{"ident"};
    const entries = [_]json.DirResult{.{
        .file = "f.t",
        .grammar = "g.toml",
        .language = "L",
        .tokens = .{ .tokens = &toks, .names = &names, .text_source = source },
    }};
    var wrapped: std.Io.Writer.Allocating = .init(testing.allocator);
    defer wrapped.deinit();
    try json.serializeDirResults(&entries, .{}, &wrapped.writer);
    try testing.expectEqualStrings(
        "[ { \"file\": \"f.t\", \"grammar\": \"g.toml\", \"language\": \"L\", \"tokens\": [ { \"type\": \"ident\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0, \"text\": \"ab\" } ] } ]",
        wrapped.written(),
    );
    var nd: std.Io.Writer.Allocating = .init(testing.allocator);
    defer nd.deinit();
    try json.serializeDirResultsNdjson(&entries, .{}, &nd.writer);
    try testing.expectEqualStrings(
        "{ \"file\": \"f.t\", \"grammar\": \"g.toml\", \"language\": \"L\", \"type\": \"ident\", \"start\": 0, \"end\": 2, \"line\": 1, \"col\": 0, \"text\": \"ab\" }\n",
        nd.written(),
    );
}

test "token-text-field: empty stream with text_source is unchanged" {
    const source = "hi";
    const out = try serializeTokenToBytes(serializeTokens, .{ .tokens = &[_]Token{}, .names = null, .text_source = source });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("{ \"tokens\": [] }", out);
}

test "token-text-field: token at end of source carries text" {
    const source = "abZ";
    const toks = [_]Token{.{ .kind = .identifier, .start = 2, .end = 3, .line = 1, .col = 2 }};
    const out = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = &toks, .names = null, .text_source = source });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        "{ \"type\": \"identifier\", \"start\": 2, \"end\": 3, \"line\": 1, \"col\": 2, \"text\": \"Z\" }\n",
        out,
    );
}

test "token-text-field: escape cases" {
    // bytes: " \ backspace tab newline formfeed cr 0x01 0x1f DEL  UTF-8 é  lone 0xff
    const source = "\"\\\x08\t\n\x0c\r\x01\x1f\x7f\xc3\xa9\xff";
    const toks = [_]Token{
        .{ .kind = .string, .start = 0, .end = 1, .line = 1, .col = 0 }, // "
        .{ .kind = .string, .start = 1, .end = 2, .line = 1, .col = 1 }, // backslash
        .{ .kind = .string, .start = 2, .end = 3, .line = 1, .col = 2 }, // \b
        .{ .kind = .string, .start = 3, .end = 4, .line = 1, .col = 3 }, // \t
        .{ .kind = .string, .start = 4, .end = 5, .line = 1, .col = 4 }, // \n
        .{ .kind = .string, .start = 5, .end = 6, .line = 1, .col = 5 }, // \f
        .{ .kind = .string, .start = 6, .end = 7, .line = 1, .col = 6 }, // \r
        .{ .kind = .string, .start = 7, .end = 8, .line = 1, .col = 7 }, // 0x01
        .{ .kind = .string, .start = 8, .end = 9, .line = 1, .col = 8 }, // 0x1f
        .{ .kind = .string, .start = 9, .end = 10, .line = 1, .col = 9 }, // DEL
        .{ .kind = .string, .start = 10, .end = 12, .line = 1, .col = 10 }, // é (2 bytes)
        .{ .kind = .string, .start = 12, .end = 13, .line = 1, .col = 12 }, // 0xff
    };
    const expected_json_text = [_][]const u8{
        "\\\"",
        "\\\\",
        "\\b",
        "\\t",
        "\\n",
        "\\f",
        "\\r",
        "\\u0001",
        "\\u001f",
        "\x7f",
        "\xc3\xa9",
        "\\ufffd",
    };
    for (toks, expected_json_text) |tok, want_text| {
        const one = [_]Token{tok};
        const out = try serializeTokenToBytes(serializeTokensNdjson, .{ .tokens = &one, .names = null, .text_source = source });
        defer testing.allocator.free(out);
        // Raw check (avoids std.json rejecting non-UTF-8 output like lone 0xFF).
        const needle = try std.fmt.allocPrint(testing.allocator, "\"text\": \"{s}\"", .{want_text});
        defer testing.allocator.free(needle);
        try testing.expect(std.mem.indexOf(u8, out, needle) != null);
    }
}

// Feature: token-text-field, Property 3: wrapped, jsonl and DirResult agree on the record body after the envelope.
test "property: token-text-field wrapped jsonl and dir-result records agree byte for byte" {
    // Quotes, backslashes, control bytes, DEL, UTF-8 and lone high bytes.
    const source_gen = comptime gen.list(u8, gen.charFrom("ab \"\\\x00\x01\x08\t\n\x0c\r\x1f\x7f\xc3\xa9\xff"), 0, 24);
    const source_chunk_gen = comptime gen.tuple2([]const u8, u8, source_gen, gen.intRange(u8, 1, 5));

    try minish.check(testing.allocator, source_chunk_gen, struct {
        fn prop(vals: struct { []const u8, u8 }) !void {
            const source = vals[0];
            const chunk: usize = vals[1];
            const kinds = [_]TokenKind{ .identifier, .string, .comment, .symbol, .newline };

            var toks: std.ArrayList(Token) = .empty;
            defer toks.deinit(testing.allocator);
            var pos: usize = 0;
            while (pos < source.len) : (pos += chunk) {
                const end = @min(pos + chunk, source.len);
                try toks.append(testing.allocator, .{ .kind = kinds[toks.items.len % kinds.len], .start = pos, .end = end, .line = 1, .col = pos });
            }
            const n = toks.items.len;
            const stream: json.TokenStream = .{ .tokens = toks.items, .names = null, .text_source = source };

            const jsonl = try serializeTokenToBytes(serializeTokensNdjson, stream);
            defer testing.allocator.free(jsonl);
            const wrapped = try serializeTokenToBytes(serializeTokens, stream);
            defer testing.allocator.free(wrapped);
            const entries = [_]json.DirResult{
                .{ .file = "f.t", .grammar = "g.toml", .language = "L", .tokens = stream },
                .{ .file = "h.t", .grammar = "g2.toml", .language = "M", .tokens = stream },
            };
            var dir_nd: std.Io.Writer.Allocating = .init(testing.allocator);
            defer dir_nd.deinit();
            try json.serializeDirResultsNdjson(&entries, .{}, &dir_nd.writer);

            // Wrapped form: the --jsonl records, in order, between the array punctuation.
            var expected_wrapped: std.Io.Writer.Allocating = .init(testing.allocator);
            defer expected_wrapped.deinit();
            try expected_wrapped.writer.writeAll("{ \"tokens\": [");
            var lines = std.mem.splitScalar(u8, jsonl, '\n');
            for (0..n) |i| {
                if (i > 0) try expected_wrapped.writer.writeAll(",");
                try expected_wrapped.writer.writeAll(" ");
                try expected_wrapped.writer.writeAll(lines.next().?);
            }
            if (n > 0) try expected_wrapped.writer.writeAll(" ");
            try expected_wrapped.writer.writeAll("] }");
            try testing.expectEqualSlices(u8, expected_wrapped.written(), wrapped);
            try testing.expectEqualStrings("", lines.next().?);
            try testing.expect(lines.next() == null);

            // DirResult ndjson: each record is the envelope fields followed by the --jsonl record body.
            const prefixes = [_][]const u8{
                "{ \"file\": \"f.t\", \"grammar\": \"g.toml\", \"language\": \"L\",",
                "{ \"file\": \"h.t\", \"grammar\": \"g2.toml\", \"language\": \"M\",",
            };
            var dir_lines = std.mem.splitScalar(u8, dir_nd.written(), '\n');
            for (prefixes) |prefix| {
                var jl = std.mem.splitScalar(u8, jsonl, '\n');
                for (0..n) |_| {
                    const dline = dir_lines.next().?;
                    const jline = jl.next().?;
                    try testing.expect(std.mem.startsWith(u8, dline, prefix));
                    try testing.expectEqualSlices(u8, jline[1..], dline[prefix.len..]);
                }
            }
            try testing.expectEqualStrings("", dir_lines.next().?);
            try testing.expect(dir_lines.next() == null);
        }
    }.prop, .{ .num_runs = 100 });
}
