const build_options = @import("build_options");
const events = @import("parser/events.zig");
const grammar_loader = @import("grammar/loader.zig");
const grammar_set = @import("cli/grammar_set.zig");
const json = @import("output/json.zig");
const line_render = @import("cli/line_render.zig");
const parseGrammar = @import("grammar/loader_test_helpers.zig").parseGrammar;
const pipeline = @import("cli/pipeline.zig");
const print_helpers = @import("grammar/grammar_print_test_helpers.zig");
const source_reader = @import("cli/source.zig");
const std = @import("std");
const support = @import("test_support.zig");
const tokenizer = @import("parser/tokenizer.zig");
const tokenizer_helpers = @import("parser/tokenizer_test_helpers.zig");

fn presetTokens(a: std.mem.Allocator, source: []const u8, kt: ?[]const []const u8, comments: grammar_loader.CommentConfig) ![]tokenizer.Token {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(aa, &diag));
    const toks = try tv.tokenize(source, &preset, kt, comments, aa, null);
    return a.dupe(tokenizer.Token, toks);
}
const ta = @import("grammar/toml_access.zig");
const tv = @import("grammar/token_vocab.zig");
const Sandbox = support.Sandbox;
const runLasp = support.runLasp;
const writeFixtureFile = support.writeFixtureFile;
const makeParseDirFixture = support.makeParseDirFixture;
const expectParseDirOk = support.expectParseDirOk;
const runLaspEarlyClose = support.runLaspEarlyClose;
const runLaspWithStdin = support.runLaspWithStdin;
const expectFatalResultOnePrefix = support.expectFatalResultOnePrefix;
test "readSourceFile returns file contents" {
    const allocator = std.testing.allocator;
    // Read this file itself as a basic smoke test
    const content = try source_reader.readSourceFile(std.testing.io, allocator, "src/main.zig");
    defer allocator.free(content);
    try std.testing.expect(content.len > 0);
    // A stable marker, not the first line (import order is lint-enforced).
    try std.testing.expect(std.mem.indexOf(u8, content, "pub const cli = @import(\"cli/args.zig\");") != null);
}

test "readSourceFile returns FileNotFound for missing file" {
    const allocator = std.testing.allocator;
    const result = source_reader.readSourceFile(std.testing.io, allocator, "nonexistent_file_that_does_not_exist.txt");
    try std.testing.expectError(error.FileNotFound, result);
}

const minish = @import("minish");

const gen = minish.gen;

// Feature: phase1-tokenizer-cli, Property 4: File read round trip
test "property: file read round trip" {
    const bytes_gen = gen.string(.{ .min_len = 0, .max_len = 256, .charset = .alphanumeric });

    try minish.check(std.testing.allocator, bytes_gen, struct {
        fn prop(data: []const u8) !void {
            const io = std.testing.io;
            var sb = try Sandbox.init(std.testing.allocator);
            defer sb.deinit();
            const tmp_path = try sb.join("roundtrip.tmp");
            defer std.testing.allocator.free(tmp_path);
            // Write random bytes to temp file
            const file = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            var wbuf: [256]u8 = undefined;
            var writer = file.writer(io, &wbuf);
            try writer.interface.writeAll(data);
            try writer.interface.flush();
            file.close(io);
            // Read back with readSourceFile
            const content = try source_reader.readSourceFile(std.testing.io, std.testing.allocator, tmp_path);
            defer std.testing.allocator.free(content);

            // Round trip: content must equal original data
            try std.testing.expectEqualSlices(u8, data, content);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Integration Tests ---
// --- parse-dir directory-walk tests (spec: parse-dir-directory-walk) ---
// Task 1 (exploration) + Task 2 (preservation) land BEFORE the fix: Property 1
// MUST fail on the unfixed binary (the directory-read abort), Property 2 MUST
// pass (single-file baseline captured).
// Feature: parse-dir-directory-walk, Property 1: parse-dir walks the tree and
// parses matching files (bug condition). MUST FAIL on the unfixed code.
test "parse-dir: walks tree, parses matching files, skips unmatched (P1)" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const fixture = try makeParseDirFixture(allocator, &sb);
    // The no-grammar-dir form below expects [] (Req 2.12); that holds because
    // the sandbox cwd has no default .lasp/grammars.
    const abs_tree = try sb.join(fixture.tree);
    defer allocator.free(abs_tree);
    const slash_tree = try std.fmt.allocPrint(allocator, "{s}/", .{fixture.tree});
    defer allocator.free(slash_tree);

    const forms = [_]struct { args: []const []const u8 }{
        .{ .args = &.{ "parse-dir", fixture.tree, "--grammar-dir", fixture.grammars } },
        .{ .args = &.{ "parse-dir", slash_tree, "--grammar-dir", fixture.grammars } },
        .{ .args = &.{ "parse-dir", abs_tree, "--grammar-dir", fixture.grammars } },
        .{ .args = &.{ "parse-dir", fixture.tree } },
    };

    for (forms, 0..) |form, i| {
        const result = try runLasp(allocator, form.args, sb.active());
        defer {
            allocator.free(result.stdout);
            allocator.free(result.stderr);
        }
        if (i == 3) {
            // No --grammar-dir ⇒ no grammars ⇒ [] + exit zero (Req 2.12).
            try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
            const parsed = try std.json.parseFromSlice(std.json.Value, allocator, result.stdout, .{});
            defer parsed.deinit();
            try std.testing.expect(parsed.value == .array);
            try std.testing.expectEqual(@as(usize, 0), parsed.value.array.items.len);
        } else {
            try expectParseDirOk(result, allocator);
        }
    }
}

// Feature: parse-dir-directory-walk, Property 2: non-parse-dir behavior is
// byte-identical (preservation baseline). Runs on the unfixed binary today and
// must keep passing across pipeline and output refactors.
test "property: single-file parse/query is deterministic and well-formed (P2)" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        u8,
        gen.string(.{ .min_len = 4, .max_len = 200, .charset = .custom, .custom_chars = "abcdefghijklmnopqrstuvwxyz0123456789(){}[];=+*/_ \n\t" }),
        gen.intRange(u8, 0, 3),
    );

    try minish.check(std.testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, u8 }) !void {
            const allocator = std.testing.allocator;
            const src = vals[0];
            const flag = vals[1];
            const io = std.testing.io;
            var sb = try Sandbox.init(allocator);
            defer sb.deinit();
            const tmp_path = try sb.join("parsedir_prop.tmp");
            defer allocator.free(tmp_path);
            const file = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            var wbuf: [4096]u8 = undefined;
            var writer = file.writer(io, &wbuf);
            try writer.interface.writeAll(src);
            try writer.interface.flush();
            file.close(io);
            const args: []const []const u8 = switch (flag) {
                0 => &.{ "parse", tmp_path },
                1 => &.{ "parse", tmp_path, "-g", "examples/grammars/zig.toml" },
                2 => &.{ "parse", tmp_path, "-g", "examples/grammars/zig.toml", "--node", "function", "--names-only" },
                else => &.{ "query", "*", tmp_path, "-g", "examples/grammars/zig.toml" },
            };

            const r1 = try runLasp(allocator, args, null);
            const r2 = try runLasp(allocator, args, null);
            defer {
                allocator.free(r1.stdout);
                allocator.free(r1.stderr);
            }

            defer {
                allocator.free(r2.stdout);
                allocator.free(r2.stderr);
            }

            try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, r1.term);
            // Determinism: repeated runs are byte-identical.
            try std.testing.expectEqualStrings(r1.stdout, r2.stdout);
            try std.testing.expectEqualStrings(r1.stderr, r2.stderr);
            // Raw tokens and unfiltered JSON always emit; a filtered query may
            // legitimately emit nothing when no node matches.
            if (flag == 0 or flag == 1) try std.testing.expect(r1.stdout.len > 0);
        }
    }.prop, .{ .num_runs = 100 });
}

/// Recursive structural JSON equality used by the parse-dir union property.
fn expectJsonValueEqual(a: std.json.Value, b: std.json.Value) !void {
    switch (a) {
        .null, .bool, .integer, .float => try std.testing.expectEqual(a, b),
        .number_string => try std.testing.expectEqualStrings(a.number_string, b.number_string),
        .string => try std.testing.expectEqualStrings(a.string, b.string),
        .array => |aa| {
            try std.testing.expect(b == .array);
            try std.testing.expectEqual(aa.items.len, b.array.items.len);
            for (aa.items, b.array.items) |x, y| try expectJsonValueEqual(x, y);
        },
        .object => |ao| {
            try std.testing.expect(b == .object);
            var it = ao.iterator();
            while (it.next()) |e| {
                const child = b.object.get(e.key_ptr.*) orelse return error.MissingJsonField;
                try expectJsonValueEqual(e.value_ptr.*, child);
            }
            try std.testing.expectEqual(ao.count(), b.object.count());
        },
    }
}

// Feature: parse-dir-directory-walk, Property 3: parse-dir equals the
// single-file per-grammar union — one entry per (file, grammar) pair for every
// grammar whose declared extensions match, no entry for unmatched files.
test "property: parse-dir equals single-file per-grammar union (P3)" {
    const FilePool = enum { a_erl, b_py, notes_txt, sub_c_erl };
    const list_gen = comptime gen.list(FilePool, gen.enumValue(FilePool), 1, 5);
    try minish.check(std.testing.allocator, list_gen, struct {
        fn prop(selected: []const FilePool) !void {
            const allocator = std.testing.allocator;
            const io = std.testing.io;
            var sb = try Sandbox.init(allocator);
            defer sb.deinit();
            const dir = sb.tmp.dir;
            const tree = "test_parsedir_prop3_tree";
            const grammars = "test_parsedir_prop3_grammars";
            try dir.createDir(io, tree, .default_dir);
            try dir.createDir(io, tree ++ "/sub", .default_dir);
            try dir.createDir(io, grammars, .default_dir);

            var seen = [_]bool{false} ** 4;
            for (selected) |f| seen[@intFromEnum(f)] = true;
            if (seen[@intFromEnum(FilePool.a_erl)])
                try writeFixtureFile(dir, io, tree ++ "/a.erl", "foo() -> 1.\n");
            if (seen[@intFromEnum(FilePool.b_py)])
                try writeFixtureFile(dir, io, tree ++ "/b.py", "bar()\n");
            if (seen[@intFromEnum(FilePool.notes_txt)])
                try writeFixtureFile(dir, io, tree ++ "/notes.txt", "irrelevant\n");
            if (seen[@intFromEnum(FilePool.sub_c_erl)])
                try writeFixtureFile(dir, io, tree ++ "/sub/c.erl", "baz() -> 2.\n");

            const erlang = "[language]\nname = \"erlang\"\nextensions = [\".erl\"]\n\n[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\"]\n";
            const erlang2 = "[language]\nname = \"erlang2\"\nextensions = [\".erl\"]\n\n[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\"]\n";
            const python = "[language]\nname = \"python\"\nextensions = [\".py\"]\n\n[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\", \")\"]\n";
            try writeFixtureFile(dir, io, grammars ++ "/erlang.toml", erlang);
            try writeFixtureFile(dir, io, grammars ++ "/erlang2.toml", erlang2);
            try writeFixtureFile(dir, io, grammars ++ "/python.toml", python);

            const args = [_][]const u8{ "parse-dir", tree, "--grammar-dir", grammars };
            const result = try runLasp(allocator, &args, sb.active());
            defer {
                allocator.free(result.stdout);
                allocator.free(result.stderr);
            }
            try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
            const parsed = try std.json.parseFromSlice(std.json.Value, allocator, result.stdout, .{});
            defer parsed.deinit();
            const arr = parsed.value.array;

            var expected: usize = 0;
            if (seen[@intFromEnum(FilePool.a_erl)]) expected += 2;
            if (seen[@intFromEnum(FilePool.sub_c_erl)]) expected += 2;
            if (seen[@intFromEnum(FilePool.b_py)]) expected += 1;
            try std.testing.expectEqual(expected, arr.items.len);

            for (arr.items) |entry| {
                const file = entry.object.get("file").?.string;
                const grammar = entry.object.get("grammar").?.string;
                const gpath = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ grammars, grammar });
                defer allocator.free(gpath);
                const fpath = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ tree, file });
                defer allocator.free(fpath);
                const sargs = [_][]const u8{ "parse", fpath, "-g", gpath };
                const single = try runLasp(allocator, &sargs, sb.active());
                defer {
                    allocator.free(single.stdout);
                    allocator.free(single.stderr);
                }
                const single_parsed = try std.json.parseFromSlice(std.json.Value, allocator, single.stdout, .{});
                defer single_parsed.deinit();
                try expectJsonValueEqual(
                    entry.object.get("events").?,
                    single_parsed.value.object.get("events").?,
                );
            }
        }
    }.prop, .{ .num_runs = 50 });
}

test "parse-dir: extension suffix match helper (P5)" {
    try std.testing.expect(grammar_set.basenameMatchesExtension("foo.erl", ".erl"));
    try std.testing.expect(!grammar_set.basenameMatchesExtension("foo.py", ".erl"));
    // Dot-less form is the broader suffix.
    try std.testing.expect(grammar_set.basenameMatchesExtension("file.cxx", "cxx"));
    try std.testing.expect(!grammar_set.basenameMatchesExtension("file.cx", "cxx"));
    // Whole-name suffix still matches.
    try std.testing.expect(grammar_set.basenameMatchesExtension("notes", "notes"));
    try std.testing.expect(!grammar_set.basenameMatchesExtension("notes.txt", "notes"));
}

// --- Broken-pipe clean-exit tests (spec: broken-pipe-clean-exit) ---
// The binary under test is `zig-out/bin/lasp` (freshly built). The large
// fixture guarantees the child's stdout stream exceeds the OS pipe buffer
// (~64 KiB), so closing the read end early forces a real EPIPE on the child's
// subsequent writes (deterministic bug reproduction).
fn makeLargeZigFixture(io: std.Io, sb: *const Sandbox) ![]const u8 {
    const path = "broken_pipe_large.zig";
    const file = try sb.tmp.dir.createFile(io, path, .{});
    var buf: [4096]u8 = undefined;
    var w = file.writer(io, &buf);
    var i: usize = 0;
    while (i < 3000) : (i += 1) {
        try w.interface.print("pub fn f{d}() void {{ var x: i32 = {d}; }}\n", .{ i, i });
    }
    try w.interface.flush();
    file.close(io);
    return path;
}

// Property 1 (bug condition): a downstream reader that closes the pipe early
// must not be a fatal error — clean exit 0 with empty stderr. On the unfixed
// binary these tests FAIL (non-zero term, stderr contains `WriteFailed`),
// confirming the bug; the same tests validate the fix later.
test "broken pipe: parse (JSON) with early-closing reader exits cleanly" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const fixture = try makeLargeZigFixture(std.testing.io, &sb);

    const result = try runLaspEarlyClose(allocator, &.{
        "parse", fixture, "-g", "examples/grammars/zig.toml",
    }, 64, sb.active());
    defer allocator.free(result.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqual(@as(usize, 0), result.stderr.len);
}

test "broken pipe: query with early-closing reader exits cleanly" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const fixture = try makeLargeZigFixture(std.testing.io, &sb);

    const result = try runLaspEarlyClose(allocator, &.{
        "query", "*", fixture, "-g", "examples/grammars/zig.toml",
    }, 64, sb.active());
    defer allocator.free(result.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqual(@as(usize, 0), result.stderr.len);
}

test "broken pipe: --jsonl with early-closing reader exits cleanly" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const fixture = try makeLargeZigFixture(std.testing.io, &sb);

    const result = try runLaspEarlyClose(allocator, &.{
        "parse", fixture, "-g", "examples/grammars/zig.toml", "--jsonl",
    }, 64, sb.active());
    defer allocator.free(result.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqual(@as(usize, 0), result.stderr.len);
}

test "broken pipe: --names-only with early-closing reader exits cleanly" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const fixture = try makeLargeZigFixture(std.testing.io, &sb);

    const result = try runLaspEarlyClose(allocator, &.{
        "parse", fixture, "-g", "examples/grammars/zig.toml", "--names-only",
    }, 64, sb.active());
    defer allocator.free(result.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqual(@as(usize, 0), result.stderr.len);
}

// Property 2 (preservation): full-reading consumers keep complete output and
// exit 0 — asserted across random valid-ish Zig sources (full-write domain).
test "property: full-read parse preserves complete output and exit 0" {
    const source_gen = gen.string(.{ .min_len = 16, .max_len = 512, .charset = .custom, .custom_chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789(){}[];=+*/_ \n\t" });

    try minish.check(std.testing.allocator, source_gen, struct {
        fn prop(src: []const u8) !void {
            const allocator = std.testing.allocator;
            const io = std.testing.io;
            var sb = try Sandbox.init(allocator);
            defer sb.deinit();
            const tmp_path = try sb.join("broken_pipe_prop.tmp");
            defer allocator.free(tmp_path);
            const file = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
            var wbuf: [4096]u8 = undefined;
            var writer = file.writer(io, &wbuf);
            try writer.interface.writeAll(src);
            try writer.interface.flush();
            file.close(io);
            const result = try runLasp(allocator, &.{ "parse", tmp_path, "-g", "examples/grammars/zig.toml" }, null);
            defer allocator.free(result.stdout);
            defer allocator.free(result.stderr);
            try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
            try std.testing.expect(result.stdout.len > 0);
        }
    }.prop, .{ .num_runs = 100 });
}

// --- Phase 3 Integration Tests ---

// Feature: composable-cli-primitives, Property 3: Node filter correctness
test "property: node filter correctness" {
    // Helper to create a StructuralEvent
    const createEvent = struct {
        fn create(allocator: std.mem.Allocator, type_name: []const u8, captures_len: usize) !events.StructuralEvent {
            var captures: []const events.CaptureEntry = &[_]events.CaptureEntry{};
            if (captures_len > 0) {
                const caps = try allocator.alloc(events.CaptureEntry, captures_len);
                for (caps) |*cap| {
                    cap.* = .{ .field_name = "name", .value = "test" };
                }
                captures = caps;
            }
            return .{
                .type_name = type_name,
                .captures = captures,
                .start = 0,
                .end = 10,
                .line = 1,
                .col = 0,
                .confidence = 1.0,
            };
        }
    }.create;

    // Generate random events with random type names
    const type_name_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    try minish.check(std.testing.allocator, type_name_gen, struct {
        fn prop(type_name: []const u8) !void {
            const allocator = std.testing.allocator;
            const num_events = 5;

            // Create events with the same type name
            var events_list: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (events_list.items) |e| {
                    allocator.free(e.captures);
                }
                events_list.deinit(allocator);
            }

            var i: usize = 0;
            while (i < num_events) : (i += 1) {
                const event = try createEvent(allocator, type_name, 0);
                try events_list.append(allocator, event);
            }

            // Apply filter (case-insensitive)
            const filter = type_name;
            var filtered: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (filtered.items) |e| {
                    allocator.free(e.captures);
                }
                filtered.deinit(allocator);
            }

            for (events_list.items) |event| {
                if (std.ascii.eqlIgnoreCase(event.type_name, filter)) {
                    try filtered.append(allocator, event);
                }
            }

            // All events should match
            try std.testing.expectEqual(events_list.items.len, filtered.items.len);
        }
    }.prop, .{ .num_runs = 100 });

    // Test that non-matching filter returns empty
    try minish.check(std.testing.allocator, type_name_gen, struct {
        fn prop(type_name: []const u8) !void {
            const allocator = std.testing.allocator;
            const num_events = 5;

            var events_list: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (events_list.items) |e| {
                    allocator.free(e.captures);
                }
                events_list.deinit(allocator);
            }

            var i: usize = 0;
            while (i < num_events) : (i += 1) {
                const event = try createEvent(allocator, type_name, 0);
                try events_list.append(allocator, event);
            }

            // Apply non-matching filter
            const filter = "call";
            var filtered: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (filtered.items) |e| {
                    allocator.free(e.captures);
                }
                filtered.deinit(allocator);
            }

            for (events_list.items) |event| {
                if (std.ascii.eqlIgnoreCase(event.type_name, filter)) {
                    try filtered.append(allocator, event);
                }
            }

            // No events should match
            try std.testing.expectEqual(@as(usize, 0), filtered.items.len);
        }
    }.prop, .{ .num_runs = 100 });

    // Test case-insensitive matching
    try minish.check(std.testing.allocator, type_name_gen, struct {
        fn prop(type_name: []const u8) !void {
            const allocator = std.testing.allocator;
            const event = try createEvent(allocator, type_name, 0);
            defer allocator.free(event.captures);

            // Test that eqlIgnoreCase works with same case
            const matches_same = std.ascii.eqlIgnoreCase(event.type_name, type_name);
            try std.testing.expect(matches_same);

            // Test with uppercase version of the same string
            if (type_name.len > 0) {
                var upper_type_name = try allocator.alloc(u8, type_name.len);
                defer allocator.free(upper_type_name);
                for (type_name, 0..) |c, i| {
                    upper_type_name[i] = std.ascii.toUpper(c);
                }
                const matches_upper = std.ascii.eqlIgnoreCase(event.type_name, upper_type_name);
                try std.testing.expect(matches_upper);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: composable-cli-primitives, Property 4: Names-only output correctness
test "property: names-only output correctness" {
    // Helper to create a StructuralEvent with captures
    const createEventWithCaptures = struct {
        fn create(allocator: std.mem.Allocator, type_name: []const u8, capture_value: []const u8) !events.StructuralEvent {
            const captures = try allocator.alloc(events.CaptureEntry, 1);
            captures[0] = .{ .field_name = "name", .value = capture_value };
            return .{
                .type_name = type_name,
                .captures = captures,
                .start = 0,
                .end = 10,
                .line = 1,
                .col = 0,
                .confidence = 1.0,
            };
        }
    }.create;

    // Helper to create a StructuralEvent without captures
    const createEventNoCaptures = struct {
        fn create(_: std.mem.Allocator, type_name: []const u8) !events.StructuralEvent {
            return .{
                .type_name = type_name,
                .captures = &[_]events.CaptureEntry{},
                .start = 0,
                .end = 10,
                .line = 1,
                .col = 0,
                .confidence = 1.0,
            };
        }
    }.create;

    // Generate random capture values
    const value_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    // Test: names-only output produces one line per event with captures
    try minish.check(std.testing.allocator, value_gen, struct {
        fn prop(capture_value: []const u8) !void {
            const allocator = std.testing.allocator;

            // Create events: some with captures, some without
            var events_list: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (events_list.items) |e| {
                    allocator.free(e.captures);
                }
                events_list.deinit(allocator);
            }

            // Add event with captures
            const event_with = try createEventWithCaptures(allocator, "function", capture_value);
            try events_list.append(allocator, event_with);

            // Add event without captures
            const event_without = try createEventNoCaptures(allocator, "function");
            try events_list.append(allocator, event_without);

            // Simulate names-only output - count lines and verify content
            var line_count: usize = 0;
            var first_capture_value: ?[]const u8 = null;
            for (events_list.items) |event| {
                if (event.captures.len > 0) {
                    line_count += 1;
                    if (first_capture_value == null) {
                        first_capture_value = event.captures[0].value;
                    }
                }
            }

            // Should have exactly one line (one event with captures)
            try std.testing.expectEqual(@as(usize, 1), line_count);
            try std.testing.expectEqualStrings(capture_value, first_capture_value.?);
        }
    }.prop, .{ .num_runs = 100 });

    // Test: all events with captures produces output lines equal to event count
    try minish.check(std.testing.allocator, value_gen, struct {
        fn prop(capture_value: []const u8) !void {
            const allocator = std.testing.allocator;
            const num_events = 3;

            var events_list: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (events_list.items) |e| {
                    allocator.free(e.captures);
                }
                events_list.deinit(allocator);
            }

            // Add events with captures
            var i: usize = 0;
            while (i < num_events) : (i += 1) {
                const event = try createEventWithCaptures(allocator, "function", capture_value);
                try events_list.append(allocator, event);
            }

            // Simulate names-only output - count lines
            var line_count: usize = 0;
            for (events_list.items) |event| {
                if (event.captures.len > 0) {
                    line_count += 1;
                    try std.testing.expectEqualStrings(capture_value, event.captures[0].value);
                }
            }

            // Should have exactly num_events lines
            try std.testing.expectEqual(num_events, line_count);
        }
    }.prop, .{ .num_runs = 100 });

    // Test: events without captures produce no output
    try minish.check(std.testing.allocator, value_gen, struct {
        fn prop(_: []const u8) !void {
            const allocator = std.testing.allocator;

            var events_list: std.ArrayList(events.StructuralEvent) = .empty;
            defer {
                for (events_list.items) |e| {
                    allocator.free(e.captures);
                }
                events_list.deinit(allocator);
            }

            // Add events without captures
            var i: usize = 0;
            while (i < 5) : (i += 1) {
                const event = try createEventNoCaptures(allocator, "function");
                try events_list.append(allocator, event);
            }

            // Simulate names-only output - count lines
            var line_count: usize = 0;
            for (events_list.items) |event| {
                if (event.captures.len > 0) {
                    line_count += 1;
                }
            }

            // Should have zero lines
            try std.testing.expectEqual(@as(usize, 0), line_count);
        }
    }.prop, .{ .num_runs = 100 });
}

// Helper: run lasp with data piped to stdin
// --- Integration Tests for Composable CLI Primitives ---

// --- Integration Tests for Structural Query Command ---
// Feature: names-only-trailing-newline, Property 2: Preservation
// JSON And Version Output Unchanged.
// These tests capture the characterizing invariants of the JSON and version output
// paths on the current (unfixed) binary. The later fix guards the end-of-main newline
// on `!parsed.names_only`, so every one of these paths must keep its single trailing
// '\n' byte-for-byte. These MUST PASS on the unfixed code.

// --- Integration Tests for Configurable Comment Prefixes (Erlang) ---
// Helper: load a grammar file and tokenize source through the real
// loader -> tokenizer path, returning tokens. Uses an arena owned by the caller.
fn tokenizeWithGrammarFile(
    arena: std.mem.Allocator,
    grammar_path: []const u8,
    source: []const u8,
) ![]tokenizer.Token {
    const grammar_source = try source_reader.readSourceFile(std.testing.io, arena, grammar_path);
    const grammar = try parseGrammar(grammar_source, arena);
    return try presetTokens(arena, source, grammar.keyword_table, grammar.comments);
}

test "integration: Erlang % lines produce comment tokens with erlang.toml" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const source = "% first comment\nfoo() -> ok.\n% second comment\n";
    const tokens = try tokenizeWithGrammarFile(a, "examples/grammars/erlang.toml", source);

    var comment_count: usize = 0;
    for (tokens) |tok| {
        if (tok.kind == .comment) comment_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), comment_count);
}

test "integration: Erlang % comment line is a single token, not many operators" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A single comment line. Pre-fix, `%` was tokenized as many operator tokens.
    const comment_line = "% a longer comment line with many words and symbols: foo/1 bar/2";
    const source = comment_line ++ "\n";
    const tokens = try tokenizeWithGrammarFile(a, "examples/grammars/erlang.toml", source);

    // Exactly one comment token, no operator tokens from the comment content.
    var comment_count: usize = 0;
    var operator_count: usize = 0;
    var comment_tok: ?tokenizer.Token = null;
    for (tokens) |tok| {
        switch (tok.kind) {
            .comment => {
                comment_count += 1;
                comment_tok = tok;
            },
            .operator => operator_count += 1,
            else => {},
        }
    }
    try std.testing.expectEqual(@as(usize, 1), comment_count);
    try std.testing.expectEqual(@as(usize, 0), operator_count);

    // The single comment token spans the whole comment line.
    try std.testing.expect(comment_tok != null);
    try std.testing.expectEqualStrings(comment_line, source[comment_tok.?.start..comment_tok.?.end]);
}

test "integration: Zig grammar (no [comments]) does not treat % as a comment" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Zig grammar has no [comments] section -> default C-style prefixes.
    // A line beginning with `%` must NOT become a comment token.
    const source = "% not a comment in zig\n";
    const tokens = try tokenizeWithGrammarFile(a, "examples/grammars/zig.toml", source);

    for (tokens) |tok| {
        try std.testing.expect(tok.kind != .comment);
    }
}

test "integration: Erlang % comment via stdin tokenizes as single comment token" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Mirror the stdin-fed source `% hello` through the real loader+tokenizer
    // path (the CLI emits structural events, never tokens, when a grammar is set).
    const source = "% hello";
    const tokens = try tokenizeWithGrammarFile(a, "examples/grammars/erlang.toml", source);

    var comment_count: usize = 0;
    for (tokens) |tok| {
        if (tok.kind == .comment) comment_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), comment_count);
}

// charset-escape-and-nonascii-ranges: CLI / integration test (I3).
test "charset I3: example and valid fixture grammars still load" {
    const allocator = std.testing.allocator;
    const dir = try runLasp(allocator, &.{ "parse-dir", "tests/fixtures", "--grammar-dir", "examples/grammars" }, null);
    defer {
        allocator.free(dir.stdout);
        allocator.free(dir.stderr);
    }
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, dir.term);

    // Intentionally malformed fixtures (malformed, invalid_position, bad_prior) are excluded.
    const valid = [_][]const u8{
        "charset_escape", "charset_escape_nonascii", "colliding_function_call",
        "counts",         "extent_brace",            "extent_terminator",
        "multiline_span", "multiline_span_position", "number",
        "resemblance",    "typed",                   "union",
        "zig",
    };
    for (valid) |name| {
        const path = try std.fmt.allocPrint(allocator, "tests/fixtures/grammars/{s}.toml", .{name});
        defer allocator.free(path);
        const r = try runLasp(allocator, &.{ "parse", "tests/fixtures/sample.zig", "-g", path }, null);
        defer {
            allocator.free(r.stdout);
            allocator.free(r.stderr);
        }
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, r.term);
    }
}

// --- run-pipeline-output task 1: characterization tests ---
// Pin today's error order and output framing. They pass on the unrefactored
// code and must keep passing through the refactors (design: "Characterization cases").

// Feature: names-only-prefer-string-capture
// Test-only copy of the unfixed helper (the F reference): integer first, then capture.
fn referenceWriteNamesOnlyLine(stdout: *std.Io.Writer, event: events.StructuralEvent) !void {
    if (event.int_fields.len > 0) {
        try stdout.print("{d}\n", .{event.int_fields[0].value});
        return;
    }
    if (event.captures.len > 0) {
        try stdout.writeAll(event.captures[0].value);
        try stdout.writeAll("\n");
    }
}

fn namesOnlyTestEvent(captures: []const events.CaptureEntry, ints: []const events.IntegerField) events.StructuralEvent {
    return .{
        .type_name = "test",
        .captures = captures,
        .start = 0,
        .end = 10,
        .line = 1,
        .col = 0,
        .confidence = 1.0,
        .int_fields = ints,
    };
}

fn renderNamesOnly(allocator: std.mem.Allocator, event: events.StructuralEvent, reference: bool) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    if (reference) {
        try referenceWriteNamesOnlyLine(&aw.writer, event);
    } else {
        _ = try line_render.namesOnlyLine(&aw.writer, event);
    }
    return aw.toOwnedSlice();
}

/// Generated event storage: captures "c<seed>_<i>" and u32 integer fields.
const NamesOnlyGen = struct {
    captures: []events.CaptureEntry,
    ints: []events.IntegerField,
    values: [][]u8,

    fn init(allocator: std.mem.Allocator, ncap: usize, nint: usize, seed: u32) !NamesOnlyGen {
        const captures = try allocator.alloc(events.CaptureEntry, ncap);
        errdefer allocator.free(captures);
        const values = try allocator.alloc([]u8, ncap);
        errdefer allocator.free(values);
        var made: usize = 0;
        errdefer for (values[0..made]) |v| allocator.free(v);
        while (made < ncap) : (made += 1) {
            values[made] = try std.fmt.allocPrint(allocator, "c{d}_{d}", .{ seed, made });
            captures[made] = .{ .field_name = "name", .value = values[made] };
        }
        const ints = try allocator.alloc(events.IntegerField, nint);
        for (ints, 0..) |*f, i| f.* = .{ .field_name = "n", .value = seed *% 2654435761 +% @as(u32, @intCast(i)) };
        return .{ .captures = captures, .ints = ints, .values = values };
    }

    fn deinit(self: NamesOnlyGen, allocator: std.mem.Allocator) void {
        for (self.values) |v| allocator.free(v);
        allocator.free(self.values);
        allocator.free(self.captures);
        allocator.free(self.ints);
    }
};

test "unit: namesOnlyValue prefers first string capture over integer fields" {
    const caps = [_]events.CaptureEntry{.{ .field_name = "name", .value = "add" }};
    const ints = [_]events.IntegerField{.{ .field_name = "args", .value = 3 }};
    const v = line_render.namesOnlyValue(namesOnlyTestEvent(&caps, &ints)).?;
    try std.testing.expectEqualStrings("add", v.text);
}

test "unit: namesOnlyValue extent shape (capture n + integer body) returns text" {
    const caps = [_]events.CaptureEntry{.{ .field_name = "n", .value = "foo" }};
    const ints = [_]events.IntegerField{.{ .field_name = "body", .value = 10815 }};
    const v = line_render.namesOnlyValue(namesOnlyTestEvent(&caps, &ints)).?;
    try std.testing.expectEqualStrings("foo", v.text);
}

test "unit: namesOnlyValue several captures and integers returns first capture" {
    const caps = [_]events.CaptureEntry{
        .{ .field_name = "a", .value = "first" },
        .{ .field_name = "b", .value = "second" },
    };
    const ints = [_]events.IntegerField{
        .{ .field_name = "x", .value = 0 },
        .{ .field_name = "y", .value = 9 },
    };
    const v = line_render.namesOnlyValue(namesOnlyTestEvent(&caps, &ints)).?;
    try std.testing.expectEqualStrings("first", v.text);
}

test "unit: namesOnlyValue integer-only returns number, including 0" {
    const zero = [_]events.IntegerField{.{ .field_name = "body", .value = 0 }};
    const v0 = line_render.namesOnlyValue(namesOnlyTestEvent(&.{}, &zero)).?;
    try std.testing.expectEqual(@as(u32, 0), v0.number);
    const some = [_]events.IntegerField{ .{ .field_name = "body", .value = 42 }, .{ .field_name = "z", .value = 7 } };
    const v1 = line_render.namesOnlyValue(namesOnlyTestEvent(&.{}, &some)).?;
    try std.testing.expectEqual(@as(u32, 42), v1.number);
}

test "unit: namesOnlyValue string-only returns text; neither returns null" {
    const caps = [_]events.CaptureEntry{.{ .field_name = "name", .value = "solo" }};
    const v = line_render.namesOnlyValue(namesOnlyTestEvent(&caps, &.{})).?;
    try std.testing.expectEqualStrings("solo", v.text);
    try std.testing.expect(line_render.namesOnlyValue(namesOnlyTestEvent(&.{}, &.{})) == null);
}

test "unit: writeNamesOnlyLine renders text, number, nothing, and empty capture" {
    const allocator = std.testing.allocator;
    const caps = [_]events.CaptureEntry{.{ .field_name = "name", .value = "name" }};
    const out_text = try renderNamesOnly(allocator, namesOnlyTestEvent(&caps, &.{}), false);
    defer allocator.free(out_text);
    try std.testing.expectEqualStrings("name\n", out_text);

    const ints = [_]events.IntegerField{.{ .field_name = "body", .value = 12 }};
    const out_num = try renderNamesOnly(allocator, namesOnlyTestEvent(&.{}, &ints), false);
    defer allocator.free(out_num);
    try std.testing.expectEqualStrings("12\n", out_num);

    const out_none = try renderNamesOnly(allocator, namesOnlyTestEvent(&.{}, &.{}), false);
    defer allocator.free(out_none);
    try std.testing.expectEqual(@as(usize, 0), out_none.len);

    const empty_caps = [_]events.CaptureEntry{.{ .field_name = "name", .value = "" }};
    const out_empty = try renderNamesOnly(allocator, namesOnlyTestEvent(&empty_caps, &.{}), false);
    defer allocator.free(out_empty);
    try std.testing.expectEqualStrings("\n", out_empty);
}

test "unit: writeNamesOnlyLine both kinds incl. integer 0 prints the name (bug condition)" {
    const allocator = std.testing.allocator;
    const caps = [_]events.CaptureEntry{.{ .field_name = "n", .value = "add" }};
    const ints = [_]events.IntegerField{ .{ .field_name = "args", .value = 0 }, .{ .field_name = "body", .value = 99 } };
    const out = try renderNamesOnly(allocator, namesOnlyTestEvent(&caps, &ints), false);
    defer allocator.free(out);
    try std.testing.expectEqualStrings("add\n", out);
}

// Feature: names-only-prefer-string-capture, Property 1: events with a string capture and
// an integer field render captures[0].value ++ "\n"
test "property: names-only prefers first string capture (Property 1)" {
    const t = comptime gen.tuple3(u8, u8, u32, gen.intRange(u8, 1, 3), gen.intRange(u8, 1, 3), gen.intRange(u32, 0, std.math.maxInt(u32)));
    try minish.check(std.testing.allocator, t, struct {
        fn prop(v: struct { u8, u8, u32 }) !void {
            const allocator = std.testing.allocator;
            const g = try NamesOnlyGen.init(allocator, v[0], v[1], v[2]);
            defer g.deinit(allocator);
            const out = try renderNamesOnly(allocator, namesOnlyTestEvent(g.captures, g.ints), false);
            defer allocator.free(out);
            const expected = try std.fmt.allocPrint(allocator, "{s}\n", .{g.captures[0].value});
            defer allocator.free(expected);
            try std.testing.expectEqualStrings(expected, out);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: names-only-prefer-string-capture, Property 2: non-bug events render as the
// unfixed reference helper does
test "property: names-only preserves non-buggy events (Property 2)" {
    const t = comptime gen.tuple3(u8, u8, u32, gen.intRange(u8, 0, 3), gen.intRange(u8, 0, 3), gen.intRange(u32, 0, std.math.maxInt(u32)));
    try minish.check(std.testing.allocator, t, struct {
        fn prop(v: struct { u8, u8, u32 }) !void {
            // Restrict to captures.len == 0 or int_fields.len == 0.
            const ncap: usize = v[0];
            const nint: usize = if (ncap > 0) 0 else v[1];
            const allocator = std.testing.allocator;
            const g = try NamesOnlyGen.init(allocator, ncap, nint, v[2]);
            defer g.deinit(allocator);
            const ev = namesOnlyTestEvent(g.captures, g.ints);
            const fixed = try renderNamesOnly(allocator, ev, false);
            defer allocator.free(fixed);
            const ref = try renderNamesOnly(allocator, ev, true);
            defer allocator.free(ref);
            try std.testing.expectEqualStrings(ref, fixed);
            if (ncap == 0 and nint > 0) {
                const digits = try std.fmt.allocPrint(allocator, "{d}\n", .{g.ints[0].value});
                defer allocator.free(digits);
                try std.testing.expectEqualStrings(digits, fixed);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: names-only-prefer-string-capture, Property 3: framing over mixed event lists
test "property: names-only framing (Property 3)" {
    const t = comptime gen.tuple2(u8, u32, gen.intRange(u8, 0, 6), gen.intRange(u32, 0, std.math.maxInt(u32)));
    try minish.check(std.testing.allocator, t, struct {
        fn prop(v: struct { u8, u32 }) !void {
            const allocator = std.testing.allocator;
            var aw: std.Io.Writer.Allocating = .init(allocator);
            defer aw.deinit();
            var renderable: usize = 0;
            var i: usize = 0;
            while (i < v[0]) : (i += 1) {
                const sel: u32 = (v[1] +% @as(u32, @intCast(i)) *% 7) % 4;
                const ncap: usize = sel & 1;
                const nint: usize = (sel >> 1) & 1;
                const g = try NamesOnlyGen.init(allocator, ncap, nint, v[1] +% @as(u32, @intCast(i)));
                defer g.deinit(allocator);
                if (ncap > 0 or nint > 0) renderable += 1;
                _ = try line_render.namesOnlyLine(&aw.writer, namesOnlyTestEvent(g.captures, g.ints));
            }
            const out = aw.written();
            try std.testing.expectEqual(renderable, std.mem.count(u8, out, "\n"));
            try std.testing.expect(out.len == 0 or out[out.len - 1] == '\n');
            try std.testing.expect(std.mem.indexOf(u8, out, "\n\n") == null);
            if (renderable == 0) try std.testing.expectEqual(@as(usize, 0), out.len);
        }
    }.prop, .{ .num_runs = 100 });
}

const CharacterizedGrammar = struct { path: []const u8, rendered: []const u8 };
// Captured from the unchanged loader (spec loader-typed-accessors task 1.1): parseGrammar then formatGrammar per file.
const characterized_grammars = [_]CharacterizedGrammar{
    .{ .path = "examples/grammars/erlang.toml", .rendered =
    \\[language]
    \\name = "erlang"
    \\extensions = [".erl", ".hrl"]
    \\
    \\[keywords]
    \\declaration = ["-module", "-export", "-export_type", "-spec", "-type", "-record", "-behaviour", "-include", "-include_lib", "-define", "-ignore_xref"]
    \\control = ["case", "of", "end", "if", "when", "try", "catch", "after", "receive", "begin", "maybe", "else"]
    \\function = ["fun"]
    \\
    \\[[patterns]]
    \\type = "module"
    \\sequence = ["-module", "(", "$name:IDENTIFIER"]
    \\
    \\[[patterns]]
    \\type = "export"
    \\sequence = ["-export", "("]
    \\
    \\[[patterns]]
    \\type = "spec"
    \\sequence = ["-spec", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "function"
    \\sequence = ["$name:IDENTIFIER", "("]
    \\position = "start"
    \\
    \\[[patterns.constraints]]
    \\type = "not"
    \\depth = 1
    \\values = ["-spec", "-type"]
    \\
    \\[[patterns.constraints]]
    \\type = "not"
    \\depth = 1
    \\values = ["fun", "="]
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", ":", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "type"
    \\sequence = ["-type", "$name:IDENTIFIER"]
    \\
    \\[[patterns]]
    \\type = "record"
    \\sequence = ["-record", "(", "$name:IDENTIFIER"]
    \\
    \\[blocks]
    \\open = "begin"
    \\close = "end"
    \\
    \\[comments]
    \\line = ["%"]
    \\
    \\[tokens]
    \\extends = "c_family"
    \\string = { fragment = "dq_span" }
    \\quoted_atom = { fragment = "sq_span" }
    \\identifier = [{ one_of = "A-Z_a-z" }, { zero_or_more = "0-9A-Z_a-z" }]
    \\number = [{ fragment = "digits" }, { optional = [".", { fragment = "digits" }] }, { optional = [{ one_of = "Ee" }, { optional = { one_of = "+\\-" } }, { fragment = "digits" }] }]
    \\
    },
    .{ .path = "examples/grammars/erlang_tokens.toml", .rendered =
    \\[language]
    \\name = "erlang"
    \\extensions = [".erl", ".hrl"]
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["atom", "(", "atom", ")"]
    \\
    \\[[patterns]]
    \\type = "quoted"
    \\sequence = ["quoted_atom"]
    \\
    \\[[patterns]]
    \\type = "assignment"
    \\sequence = ["variable", "=", "atom"]
    \\
    \\
    \\[comments]
    \\line = ["%"]
    \\
    \\[tokens]
    \\variable = [{ one_of = "A-Z_" }, { zero_or_more = "0-9A-Z_a-z" }]
    \\atom = [{ one_of = "a-z" }, { zero_or_more = "0-9_a-z" }]
    \\quoted_atom = ["'", { until = "'" }]
    \\integer = { one_or_more = "0-9" }
    \\symbol = { choice = ["(", ")", ",", ".", ";", "|", "[", "]"] }
    \\op = { choice = ["+", "-", "*", "/", "=", "<", ">"] }
    \\
    },
    .{ .path = "examples/grammars/forth_tokens.toml", .rendered =
    \\[language]
    \\name = "forth"
    \\extensions = [".fs", ".fth", ".4th", ".forth"]
    \\
    \\[[patterns]]
    \\type = "definition"
    \\sequence = ["defn_start", "$name:word"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    \\[tokens]
    \\defn_start = ":"
    \\defn_end = ";"
    \\word = { one_or_more = "!-~" }
    \\
    },
    .{ .path = "examples/grammars/markdown_tasks.toml", .rendered =
    \\[language]
    \\name = "markdown"
    \\extensions = [".md"]
    \\
    \\[[patterns]]
    \\type = "task_open"
    \\sequence = ["-", "[", "]"]
    \\
    \\[[patterns]]
    \\type = "task_done"
    \\sequence = ["-", "[", "word", "]"]
    \\
    \\
    \\[tokens]
    \\word = { one_or_more = "0-9A-Z_a-z" }
    \\mark = { choice = ["-", "[", "]"] }
    \\
    },
    .{ .path = "examples/grammars/zig.toml", .rendered =
    \\[language]
    \\name = "zig"
    \\extensions = [".zig"]
    \\
    \\[keywords]
    \\function = ["fn", "pub"]
    \\struct = ["struct", "enum", "union"]
    \\import = ["@import"]
    \\control = ["if", "else", "while", "for", "switch", "return", "break", "continue"]
    \\
    \\[[patterns]]
    \\type = "function"
    \\sequence = ["fn", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "pub_function"
    \\sequence = ["pub", "fn", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "const"
    \\sequence = ["const:IDENTIFIER", "$name:IDENTIFIER"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "decl_end"
    \\terminator = ";"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "const"
    \\sequence = ["pub", "const:IDENTIFIER", "$name:IDENTIFIER"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "decl_end"
    \\terminator = ";"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "var"
    \\sequence = ["var:IDENTIFIER", "$name:IDENTIFIER"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "decl_end"
    \\terminator = ";"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "var"
    \\sequence = ["pub", "var:IDENTIFIER", "$name:IDENTIFIER"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "decl_end"
    \\terminator = ";"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "struct"
    \\sequence = ["const:IDENTIFIER", "$name:IDENTIFIER", "=", "struct"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "struct"
    \\sequence = ["pub", "const:IDENTIFIER", "$name:IDENTIFIER", "=", "struct"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "enum"
    \\sequence = ["const:IDENTIFIER", "$name:IDENTIFIER", "=", "enum"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "enum"
    \\sequence = ["pub", "const:IDENTIFIER", "$name:IDENTIFIER", "=", "enum"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "struct"
    \\sequence = ["$name:IDENTIFIER", "=", "struct"]
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "enum"
    \\sequence = ["$name:IDENTIFIER", "=", "enum"]
    \\
    \\[[patterns.extent]]
    \\field = "body_end"
    \\open = "{"
    \\close = "}"
    \\
    \\[[patterns.leading_comment]]
    \\kind = "doc"
    \\field = "doc"
    \\join = "\n"
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", "("]
    \\
    \\[blocks]
    \\open = "{"
    \\close = "}"
    \\
    \\[comments]
    \\line = ["//", "////"]
    \\
    \\[comments.kinds]
    \\"doc" = ["///"]
    \\"module_doc" = ["//!"]
    \\
    },
    .{ .path = "tests/fixtures/grammars/charset_escape.toml", .rendered =
    \\[language]
    \\name = "text"
    \\
    \\[[patterns]]
    \\type = "chunk"
    \\sequence = ["fence", "{", "label", "$label:label", "}"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    \\[tokens]
    \\fence = "```"
    \\brace = { choice = ["{", "}"] }
    \\label = [{ one_of = "A-Z_a-z" }, { zero_or_more = "\\-0-9A-Z_a-z" }]
    \\
    },
    .{ .path = "tests/fixtures/grammars/charset_escape_nonascii.toml", .rendered =
    \\[language]
    \\name = "text"
    \\
    \\[[patterns]]
    \\type = "chunk"
    \\sequence = ["fence", "{", "label", "$label:label", "}"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    \\[tokens]
    \\fence = "```"
    \\brace = { choice = ["{", "}"] }
    \\label = [{ one_of = "A-Z_a-z" }, { zero_or_more = "\\-0-9A-Z_a-zЀ" }]
    \\
    },
    .{ .path = "tests/fixtures/grammars/colliding_function_call.toml", .rendered =
    \\[language]
    \\name = "erlang"
    \\
    \\[keywords]
    \\declaration = ["-module", "-export"]
    \\
    \\[[patterns]]
    \\type = "function"
    \\sequence = ["$name:IDENTIFIER", "("]
    \\position = "start"
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", "("]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/counts.toml", .rendered =
    \\[[patterns]]
    \\type = "fn"
    \\sequence = ["identifier", "$n:IDENTIFIER"]
    \\
    \\[[patterns.capture]]
    \\field = "n"
    \\separator = "."
    \\suffix = "!?"
    \\
    \\[[patterns.count]]
    \\field = "args"
    \\open = "("
    \\close = ")"
    \\separator = ","
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/extent_brace.toml", .rendered =
    \\[[patterns]]
    \\type = "function"
    \\sequence = ["identifier", "$n:IDENTIFIER", "("]
    \\
    \\[[patterns.extent]]
    \\field = "body"
    \\open = "{"
    \\close = "}"
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/extent_terminator.toml", .rendered =
    \\[[patterns]]
    \\type = "clause"
    \\sequence = ["identifier", "(", ")"]
    \\
    \\[[patterns.extent]]
    \\field = "region"
    \\terminator = "."
    \\at_column = 0
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/multiline_span.toml", .rendered =
    \\[language]
    \\name = "text"
    \\
    \\[[patterns]]
    \\type = "word"
    \\sequence = ["$name:word"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    \\[tokens]
    \\word = [{ one_of = "A-Z_a-z" }, { zero_or_more = "A-Z_a-z" }]
    \\q = { match = [["'", { until = { close = "'", escape = "\\" } }]], class = "string" }
    \\
    },
    .{ .path = "tests/fixtures/grammars/multiline_span_position.toml", .rendered =
    \\[language]
    \\name = "text"
    \\
    \\[[patterns]]
    \\type = "decl"
    \\sequence = ["$name:word"]
    \\position = "start"
    \\
    \\[[patterns.extent]]
    \\field = "region"
    \\terminator = "."
    \\at_column = 0
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    \\[tokens]
    \\word = [{ one_of = "A-Z_a-z" }, { zero_or_more = "A-Z_a-z" }]
    \\q = { match = [["'", { until = { close = "'", escape = "\\" } }]], class = "string" }
    \\dot = "."
    \\
    },
    .{ .path = "tests/fixtures/grammars/number.toml", .rendered =
    \\[[patterns]]
    \\type = "num"
    \\sequence = ["number"]
    \\
    \\[[patterns]]
    \\type = "decl"
    \\sequence = ["$name:IDENTIFIER", "number?"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/resemblance.toml", .rendered =
    \\[[patterns]]
    \\type = "literal"
    \\sequence = ["hexlit"]
    \\
    \\[[patterns]]
    \\type = "num"
    \\sequence = ["number"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    \\[tokens]
    \\hexlit = { choice = ["0x01", "0b10"] }
    \\number = [{ one_of = "0-9" }, { zero_or_more = "0-9" }]
    \\
    },
    .{ .path = "tests/fixtures/grammars/typed.toml", .rendered =
    \\[[patterns]]
    \\type = "msg"
    \\sequence = ["$s:STRING"]
    \\
    \\[[patterns]]
    \\type = "num"
    \\sequence = ["$n:NUMBER"]
    \\
    \\[[patterns]]
    \\type = "exact_key"
    \\sequence = ["key:STRING"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/union.toml", .rendered =
    \\[language]
    \\name = "text"
    \\
    \\[keywords]
    \\decl = ["fn", "use"]
    \\
    \\[[patterns]]
    \\type = "decl"
    \\sequence = ["fn", "$name:IDENTIFIER"]
    \\
    \\[[patterns]]
    \\type = "decl"
    \\sequence = ["fn", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["use", "$callee:IDENTIFIER"]
    \\
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
    .{ .path = "tests/fixtures/grammars/zig.toml", .rendered =
    \\[language]
    \\name = "zig"
    \\
    \\[keywords]
    \\function = ["fn"]
    \\declaration = ["const", "var", "pub"]
    \\control = ["return", "if", "else", "while", "for"]
    \\type = ["struct", "enum", "union"]
    \\
    \\[[patterns]]
    \\type = "function"
    \\sequence = ["fn", "$name:IDENTIFIER", "("]
    \\
    \\[[patterns]]
    \\type = "struct"
    \\sequence = ["struct", "$name:IDENTIFIER"]
    \\
    \\[[patterns]]
    \\type = "call"
    \\sequence = ["$callee:IDENTIFIER", "("]
    \\
    \\[blocks]
    \\open = "{"
    \\close = "}"
    \\
    \\[comments]
    \\line = ["//", "#"]
    \\block_open = "/*"
    \\block_close = "*/"
    \\
    },
};
test "characterize: shipped and fixture grammars load and render as captured" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (characterized_grammars) |entry| {
        const source = try source_reader.readSourceFile(std.testing.io, a, entry.path);
        const rendered = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, a), a);
        std.testing.expectEqualStrings(entry.rendered, rendered) catch |err| {
            std.debug.print("rendering differs for {s}\n", .{entry.path});
            return err;
        };
    }
}
test "characterize: malformed fixture grammars keep their error variant" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { path: []const u8, err: grammar_loader.GrammarError }{
        .{ .path = "tests/fixtures/grammars/malformed.toml", .err = error.InvalidToml },
        .{ .path = "tests/fixtures/grammars/invalid_position.toml", .err = error.InvalidPositionValue },
        .{ .path = "tests/fixtures/grammars/bad_prior.toml", .err = error.InvalidPriorValue },
    };
    for (cases) |c| {
        const source = try source_reader.readSourceFile(std.testing.io, a, c.path);
        try std.testing.expectError(c.err, parseGrammar(source, a));
    }
}
// --- loader-typed-accessors, task 4: bug-condition exploration (Property 1) ---
// Every audited unchecked site (design audit table) given a wrong TOML type or
// an out-of-range integer must be a grammar error: exit 1, empty stdout, one
// `error: ` line naming the key and the grammar path. These tests run the
// binary as a child process because an in-process panic would abort the runner.
// They FAIL on code before task 5 (exit 134 for crash rows, exit 0 for
// scalar-section rows); task 5 turns them green.
const crash_sec = "[[patterns]]\ntype = \"function\"\nsequence = [\"fn\"]\n";
const crash_pat = "[[patterns]]\ntype = \"function\"\nsequence = [\"fn\", \"$name:IDENTIFIER\", \"(\"]\n";
const crash_cons = crash_pat ++ "[[patterns.constraints]]\n";
fn expectGrammarRejected(
    r: anytype,
    key: []const u8,
    expected: []const u8,
    grammar_path: []const u8,
) !void {
    try expectFatalResultOnePrefix(r.term, r.stdout, r.stderr, null);
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, r.stderr, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        n += 1;
        try std.testing.expect(std.mem.indexOf(u8, line, key) != null);
        try std.testing.expect(std.mem.indexOf(u8, line, expected) != null);
        try std.testing.expect(std.mem.indexOf(u8, line, grammar_path) != null);
    }
    try std.testing.expectEqual(@as(usize, 1), n);
}
/// One audit-table case through `parse - -g`. `key` is a substring the error
/// line must contain (the key name, or the fixed message of a kept variant);
/// `expected` is the expected-type text for `WrongValueType` rows ("" when the
/// row keeps an existing variant or the wording is not fixed by the design).
fn expectCrashRejected(toml: []const u8, key: []const u8, expected: []const u8) !void {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    try writeFixtureFile(sb.tmp.dir, std.testing.io, "crash_g.toml", toml);
    const r = try runLaspWithStdin(allocator, &.{ "parse", "-", "-g", "crash_g.toml" }, "fn add(a) {}", sb.active());
    defer {
        allocator.free(r.stdout);
        allocator.free(r.stderr);
    }
    try expectGrammarRejected(r, key, expected, "crash_g.toml");
}
test "crash: language.name = 1" {
    try expectCrashRejected("[language]\nname = 1\n" ++ crash_pat, "name", "a string");
}
test "crash: language = 1 (scalar section)" {
    try expectCrashRejected("language = 1\n" ++ crash_pat, "language", "a table");
}
test "crash: keywords = 1 (scalar section)" {
    try expectCrashRejected("keywords = 1\n" ++ crash_pat, "keywords", "a table");
}
test "crash: keywords.function = \"fn\"" {
    try expectCrashRejected("[keywords]\nfunction = \"fn\"\n" ++ crash_pat, "function", "an array of strings");
}
test "crash: keywords.function = [1]" {
    try expectCrashRejected("[keywords]\nfunction = [1]\n" ++ crash_pat, "function", "an array of strings");
}
test "crash: keywords.function = { a = 1 }" {
    try expectCrashRejected("[keywords]\nfunction = { a = 1 }\n" ++ crash_pat, "function", "an array of strings");
}
test "crash: tokens = 1 (scalar section)" {
    try expectCrashRejected("tokens = 1\n" ++ crash_pat, "tokens", "a table");
}
test "crash: [patterns] as a table" {
    try expectCrashRejected("[patterns]\ntype = \"function\"\n", "patterns", "an array of tables");
}
test "crash: patterns = [1] (non-table element, not MissingPatterns)" {
    try expectCrashRejected("patterns = [1]\n", "patterns", "invalid value for");
}
test "crash: patterns.type = 1" {
    try expectCrashRejected("[[patterns]]\ntype = 1\nsequence = [\"fn\"]\n", "type", "a string");
}
test "crash: patterns.type = true" {
    try expectCrashRejected("[[patterns]]\ntype = true\nsequence = [\"fn\"]\n", "type", "a string");
}
test "crash: patterns.type = [\"x\"]" {
    try expectCrashRejected("[[patterns]]\ntype = [\"x\"]\nsequence = [\"fn\"]\n", "type", "a string");
}
test "crash: patterns.sequence = \"fn\"" {
    try expectCrashRejected("[[patterns]]\ntype = \"function\"\nsequence = \"fn\"\n", "sequence", "an array of strings");
}
test "crash: patterns.sequence = [1]" {
    try expectCrashRejected("[[patterns]]\ntype = \"function\"\nsequence = [1]\n", "sequence", "an array of strings");
}
test "crash: patterns.capture = 1" {
    try expectCrashRejected(crash_sec ++ "capture = 1\n", "capture", "an array of tables");
}
test "crash: patterns.count = 1" {
    try expectCrashRejected(crash_sec ++ "count = 1\n", "count", "an array of tables");
}
test "crash: patterns.extent = 1" {
    try expectCrashRejected(crash_sec ++ "extent = 1\n", "extent", "an array of tables");
}
test "crash: patterns.capture = [1] (non-table element)" {
    try expectCrashRejected(crash_sec ++ "capture = [1]\n", "capture", "invalid value for");
}
test "crash: patterns.count = [1] (non-table element)" {
    try expectCrashRejected(crash_sec ++ "count = [1]\n", "count", "invalid value for");
}
test "crash: patterns.extent = [1] (non-table element)" {
    try expectCrashRejected(crash_sec ++ "extent = [1]\n", "extent", "invalid value for");
}
test "crash: patterns.constraints = [1] (non-table element)" {
    try expectCrashRejected(crash_sec ++ "constraints = [1]\n", "constraints", "invalid value for");
}
test "crash: patterns.position = 1" {
    try expectCrashRejected(crash_sec ++ "position = 1\n", "position", "");
}
test "crash: patterns.constraints = 1" {
    try expectCrashRejected(crash_sec ++ "constraints = 1\n", "constraints", "an array of tables");
}
test "crash: constraint.type = 1" {
    try expectCrashRejected(crash_cons ++ "type = 1\ndepth = 1\n", "constraint", "");
}
test "crash: constraint.field = 1" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = 0\nfield = 1\nvalues = [\"x\"]\n", "field", "");
}
test "crash: constraint.values = \"x\"" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = 1\nvalues = \"x\"\n", "values", "");
}
test "crash: constraint.values = [1]" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = 1\nvalues = [1]\n", "values", "");
}
test "crash: constraint.depth = \"a\"" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = \"a\"\nvalues = [\"x\"]\n", "depth", "");
}
test "crash: constraint.depth = -1" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = -1\nvalues = [\"x\"]\n", "depth", "");
}
test "crash: constraint.depth = 256" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = 256\nvalues = [\"x\"]\n", "depth", "");
}
test "crash: constraint.depth = 300" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = 300\nvalues = [\"x\"]\n", "depth", "");
}
test "crash: constraint.depth = 1.5" {
    try expectCrashRejected(crash_cons ++ "type = \"not\"\ndepth = 1.5\nvalues = [\"x\"]\n", "depth", "");
}
test "crash: blocks = 1 (scalar section)" {
    try expectCrashRejected("blocks = 1\n" ++ crash_pat, "blocks", "a table");
}
test "crash: blocks.open = 1" {
    try expectCrashRejected("[blocks]\nopen = 1\n" ++ crash_pat, "open", "a string");
}
test "crash: blocks.close = 1" {
    try expectCrashRejected("[blocks]\nclose = 1\n" ++ crash_pat, "close", "a string");
}
test "crash: comments = 1 (scalar section)" {
    try expectCrashRejected("comments = 1\n" ++ crash_pat, "comments", "a table");
}
test "crash: weights = 1 (scalar section)" {
    try expectCrashRejected("weights = 1\n" ++ crash_pat, "weights", "a table");
}

// ---------------------------------------------------------------------------
// Executable contract: Gherkin `.feature` scenarios (spec: feature-contract)
// ---------------------------------------------------------------------------
const feature = @import("feature.zig");
const presetHelper = @import("grammar/preset_comments_test_helpers.zig");
const feature_grammar_path = "tests/features/gherkin.toml";
const feature_root = "tests/features";

const FeatureSummary = struct { passed: usize = 0, failed: usize = 0, load_errors: usize = 0 };

/// Which `.feature` files and Scenarios `runFeatureDir` runs: a file whose path contains
/// `feature` and a Scenario whose title contains `scenario`. A null field selects all.
const FeatureFilter = struct {
    feature: ?[]const u8 = null,
    scenario: ?[]const u8 = null,

    fn isActive(self: FeatureFilter) bool {
        return self.feature != null or self.scenario != null;
    }
};

/// The filter of `zig build features -Dfeature=... -Dscenario=...`: build.zig passes the
/// values as LASP_FEATURE and LASP_SCENARIO. Only the `features` step's binary
/// (`features_verbose`) reads them, so an exported variable never filters `zig build test`,
/// which stays the gate. An empty value is no filter.
fn featureFilterFromEnv() FeatureFilter {
    if (!build_options.features_verbose) return .{};
    return .{
        .feature = envFilterValue("LASP_FEATURE"),
        .scenario = envFilterValue("LASP_SCENARIO"),
    };
}

fn envFilterValue(key: []const u8) ?[]const u8 {
    const value = std.testing.environ.getPosix(key) orelse return null;
    if (value.len == 0) return null;
    return value;
}

const RunRecord = struct { stdout: []const u8, stderr: []const u8, term: std.process.Child.Term };

fn keywordWord(k: feature.Keyword) []const u8 {
    return switch (k) {
        .given => "Given",
        .when_ => "When",
        .then => "Then",
        .and_ => "And",
    };
}

/// Appends one report line (newline-terminated) to `report`.
fn reportLine(a: std.mem.Allocator, report: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !void {
    try report.print(a, fmt ++ "\n", args);
}

/// 1-based line and column of byte `offset` in `buf` (offset may equal `buf.len`).
/// Column base differs from `tokenizer_helpers.expectedPos`, which is 0-based.
fn lineCol(buf: []const u8, offset: usize) struct { line: usize, col: usize } {
    const p = tokenizer_helpers.expectedPos(buf, @min(offset, buf.len));
    return .{ .line = p.line, .col = p.col + 1 };
}

fn readWholeFile(io: std.Io, a: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var file_reader = file.reader(io, &buffer);
    return file_reader.interface.allocRemaining(a, .unlimited);
}

/// Exact byte comparison of one stream; the report text is shared by stdout and stderr.
fn expectExact(a: std.mem.Allocator, stream_name: []const u8, want: []const u8, got: []const u8) !?[]const u8 {
    if (std.mem.eql(u8, want, got)) return null;
    var off: usize = 0;
    const n = @min(want.len, got.len);
    while (off < n and want[off] == got[off]) off += 1;
    const e = lineCol(want, off);
    const g = lineCol(got, off);
    return try std.fmt.allocPrint(
        a,
        "{s} differs: expected {d} bytes, actual {d} bytes; first diff at offset {d} (expected line {d} col {d}, actual line {d} col {d})",
        .{ stream_name, want.len, got.len, off, e.line, e.col, g.line, g.col },
    );
}

fn expectAbsent(a: std.mem.Allocator, stream_name: []const u8, text: []const u8, got: []const u8) !?[]const u8 {
    const at = std.mem.indexOf(u8, got, text) orelse return null;
    return try std.fmt.allocPrint(a, "{s} contains \"{f}\" at offset {d} but must not", .{ stream_name, std.zig.fmtString(text), at });
}

/// A Scenario whose first step is a working directory runs against that directory.
fn scenarioWorkdir(sc: feature.Scenario) ?[]const u8 {
    if (sc.steps.len == 0) return null;
    const form = sc.steps[0].form orelse return null;
    return switch (form) {
        .step_workdir => |p| p,
        else => null,
    };
}

/// Returns the first working directory that is missing or resolves outside
/// `tests/fixtures` (symlinks included), as the line and path of its step.
fn checkWorkdirs(io: std.Io, feat: feature.Feature) !?struct { line: usize, path: []const u8 } {
    var fx_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const fixtures = fx_buf[0..try std.Io.Dir.cwd().realPathFile(io, "tests/fixtures", &fx_buf)];
    for (feat.scenarios) |sc| {
        const path = scenarioWorkdir(sc) orelse continue;
        const line = sc.steps[0].line;
        var d = std.Io.Dir.cwd().openDir(io, path, .{}) catch return .{ .line = line, .path = path };
        defer d.close(io);
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const real = buf[0 .. d.realPath(io, &buf) catch return .{ .line = line, .path = path }];
        const inside = std.mem.eql(u8, real, fixtures) or
            (std.mem.startsWith(u8, real, fixtures) and real.len > fixtures.len and real[fixtures.len] == '/');
        if (!inside) return .{ .line = line, .path = path };
    }
    return null;
}

/// Per-Scenario runner state.
const ScenarioCtx = struct {
    last: ?RunRecord = null,
    /// Directory that relative path-check paths resolve against (null: the repo root).
    base: ?[]const u8 = null,
    /// Working directory and binary of the spawned process (null: the repo root).
    sandbox: ?support.ActiveSandbox = null,
    /// The Scenario's scratch directory, created by its first inline file step.
    scratch: ?support.Sandbox = null,
};
const ScenarioResult = struct {
    failure: ?[]const u8,
    failed_step: ?feature.Step,
    /// Absolute path of the scratch directory the Scenario used (removed on return).
    scratch_path: ?[]const u8,
};
/// Runs one Scenario's steps in order until the first failure. The scratch directory,
/// when an inline file step created one, is removed on every exit path.
fn runScenario(a: std.mem.Allocator, io: std.Io, sc: feature.Scenario) !ScenarioResult {
    var ctx: ScenarioCtx = .{};
    defer if (ctx.scratch) |*s| s.deinit();
    if (scenarioWorkdir(sc)) |wd| {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var d = try std.Io.Dir.cwd().openDir(io, wd, .{});
        defer d.close(io);
        const abs = try a.dupe(u8, buf[0..try d.realPath(io, &buf)]);
        const repo = buf[0..try std.Io.Dir.cwd().realPathFile(io, ".", &buf)];
        const bin = try std.fmt.allocPrint(a, "{s}/zig-out/bin/lasp", .{repo});
        ctx.sandbox = .{ .cwd = abs, .bin = bin };
        ctx.base = abs;
    }
    var result: ScenarioResult = .{ .failure = null, .failed_step = null, .scratch_path = null };
    for (sc.steps) |step| {
        const msg = try runFeatureStep(a, io, step, &ctx);
        if (result.scratch_path == null) if (ctx.scratch) |s| {
            result.scratch_path = try a.dupe(u8, s.abs);
        };
        if (msg) |m| {
            result.failure = m;
            result.failed_step = step;
            break;
        }
    }
    return result;
}
/// Writes one inline file into the Scenario's scratch directory, creating the directory
/// at the first inline file and the file's parent directories. Null on success.
fn writeInlineFile(a: std.mem.Allocator, io: std.Io, ctx: *ScenarioCtx, path: []const u8, body: []const u8) !?[]const u8 {
    if (ctx.scratch == null) {
        ctx.scratch = support.Sandbox.initBare(a) catch |err|
            return try std.fmt.allocPrint(a, "cannot create scratch directory: {s}", .{@errorName(err)});
        ctx.sandbox = ctx.scratch.?.active();
        ctx.base = ctx.scratch.?.abs;
    }
    const dir = ctx.scratch.?.tmp.dir;
    if (std.fs.path.dirnamePosix(path)) |parent| dir.createDirPath(io, parent) catch |err|
        return try std.fmt.allocPrint(a, "cannot write inline file '{s}': {s}", .{ path, @errorName(err) });
    support.writeFixtureFile(dir, io, path, body) catch |err|
        return try std.fmt.allocPrint(a, "cannot write inline file '{s}': {s}", .{ path, @errorName(err) });
    return null;
}
/// Returns null when the step passes, else the failure detail (arena-owned).
/// `ctx.base` is the Scenario's working directory (relative paths resolve against it).
fn runFeatureStep(a: std.mem.Allocator, io: std.Io, step: feature.Step, ctx: *ScenarioCtx) !?[]const u8 {
    const form = step.form.?;
    switch (form) {
        .step_workdir => return null,
        .step_file_inline => |f| return writeInlineFile(a, io, ctx, f.path, f.body),
        .step_file, .step_grammar => |path| {
            const full = if (ctx.base != null and !std.mem.startsWith(u8, path, "/"))
                try std.fmt.allocPrint(a, "{s}/{s}", .{ ctx.base.?, path })
            else
                path;
            _ = std.Io.Dir.cwd().statFile(io, full, .{}) catch |err|
                return try std.fmt.allocPrint(a, "path '{s}' not found: {s}", .{ path, @errorName(err) });
            return null;
        },
        .step_run_no_args => {
            const r = runLasp(a, &.{}, ctx.sandbox) catch |err|
                return try std.fmt.allocPrint(a, "spawn failed: {s}", .{@errorName(err)});
            ctx.last = .{ .stdout = r.stdout, .stderr = r.stderr, .term = r.term };
            return null;
        },
        .step_run => |argv| {
            const r = runLasp(a, argv, ctx.sandbox) catch |err|
                return try std.fmt.allocPrint(a, "spawn failed: {s}", .{@errorName(err)});
            ctx.last = .{ .stdout = r.stdout, .stderr = r.stderr, .term = r.term };
            return null;
        },
        .step_run_stdin => |r_in| {
            const r = runLaspWithStdin(a, r_in.argv, r_in.body, ctx.sandbox) catch |err|
                return try std.fmt.allocPrint(a, "spawn failed: {s}", .{@errorName(err)});
            ctx.last = .{ .stdout = r.stdout, .stderr = r.stderr, .term = r.term };
            return null;
        },
        else => {},
    }
    const run = ctx.last orelse return "no run recorded";
    switch (form) {
        .step_exit => |want| switch (run.term) {
            .exited => |code| {
                if (code == want) return null;
                return try std.fmt.allocPrint(a, "expected exit code {d}, got {d}", .{ want, code });
            },
            .signal => |sig| return try std.fmt.allocPrint(a, "expected exit code {d}, process killed by signal {d}", .{ want, @intFromEnum(sig) }),
            else => return try std.fmt.allocPrint(a, "expected exit code {d}, process did not exit normally", .{want}),
        },
        .step_stdout_doc, .step_stdout => |want| return expectExact(a, "stdout", want, run.stdout),
        .step_stderr_doc, .step_stderr => |want| return expectExact(a, "stderr", want, run.stderr),
        .step_stdout_not_contains => |text| return expectAbsent(a, "stdout", text, run.stdout),
        .step_stderr_not_contains => |text| return expectAbsent(a, "stderr", text, run.stderr),
        .step_stdout_contains => |want| {
            if (std.mem.indexOf(u8, run.stdout, want) != null) return null;
            return try std.fmt.allocPrint(a, "stdout does not contain \"{f}\" (actual length {d} bytes)", .{ std.zig.fmtString(want), run.stdout.len });
        },
        .step_stderr_contains => |want| {
            if (std.mem.indexOf(u8, run.stderr, want) != null) return null;
            return try std.fmt.allocPrint(a, "stderr does not contain \"{f}\" (actual length {d} bytes)", .{ std.zig.fmtString(want), run.stderr.len });
        },
        .step_stdout_empty => {
            if (run.stdout.len == 0) return null;
            return try std.fmt.allocPrint(a, "expected empty stdout, actual length {d} bytes", .{run.stdout.len});
        },
        .step_stderr_empty => {
            if (run.stderr.len == 0) return null;
            return try std.fmt.allocPrint(a, "expected empty stderr, actual length {d} bytes", .{run.stderr.len});
        },
        else => unreachable,
    }
}

/// Discovers `*.feature` under `root` (recursively, ascending relative path), loads and
/// runs every Scenario, and appends the report lines to `report`. The grammar is always
/// `tests/features/gherkin.toml`; `root` only selects which files run, so negative
/// controls can point at a directory outside the repository.
fn runFeatureDir(parent: std.mem.Allocator, root: []const u8, filter: FeatureFilter, report: *std.ArrayList(u8)) !FeatureSummary {
    var arena = std.heap.ArenaAllocator.init(parent);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var summary: FeatureSummary = .{};
    var selected: usize = 0;

    const grammar_src = readWholeFile(io, a, feature_grammar_path) catch |err| {
        try reportLine(parent, report, "LOAD ERROR {s}: cannot read grammar: {s}", .{ feature_grammar_path, @errorName(err) });
        summary.load_errors += 1;
        return summary;
    };
    const parser = feature.loadParser(a, grammar_src) catch |err| {
        try reportLine(parent, report, "LOAD ERROR {s}: grammar does not load: {s}", .{ feature_grammar_path, @errorName(err) });
        summary.load_errors += 1;
        return summary;
    };

    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const repo_root = try a.dupe(u8, root_buf[0..try std.Io.Dir.cwd().realPathFile(io, ".", &root_buf)]);
    var rels: std.ArrayList([]const u8) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |err| {
        try reportLine(parent, report, "LOAD ERROR {s}: cannot open feature directory: {s}", .{ root, @errorName(err) });
        summary.load_errors += 1;
        return summary;
    };
    defer dir.close(io);
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, ".feature"))
            try rels.append(a, try a.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, rels.items, {}, grammar_set.byteLessThan);

    for (rels.items) |rel| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ root, rel });
        // An unselected file is neither read nor loaded, so its load errors stay out of a filtered run.
        if (filter.feature) |f| {
            if (std.mem.indexOf(u8, path, f) == null) continue;
        }
        const source = readWholeFile(io, a, path) catch |err| {
            try reportLine(parent, report, "LOAD ERROR {s}: cannot read file: {s}", .{ path, @errorName(err) });
            summary.load_errors += 1;
            continue;
        };
        var diag: feature.LoadError = undefined;
        const feat = feature.loadFeature(a, parser, path, source, &diag, .{ .version = build_options.version, .root = repo_root }) catch |err| switch (err) {
            error.LoadFailed => {
                try reportLine(parent, report, "LOAD ERROR {s}:{d}: {s}: {s}", .{ diag.file, diag.line, @tagName(diag.kind), diag.text });
                if (diag.kind == .unknown_step) {
                    try report.print(parent, "  vocabulary:", .{});
                    for (feature.step_form_names) |n| try report.print(parent, " {s}", .{n});
                    try report.print(parent, "\n", .{});
                }
                summary.load_errors += 1;
                continue;
            },
            else => return err,
        };
        if (try checkWorkdirs(io, feat)) |bad| {
            try reportLine(parent, report, "LOAD ERROR {s}:{d}: workdir_missing: {s}", .{ path, bad.line, bad.path });
            summary.load_errors += 1;
            continue;
        }
        scenarios: for (feat.scenarios) |sc| {
            if (filter.scenario) |s| {
                if (std.mem.indexOf(u8, sc.name, s) == null) continue :scenarios;
            }
            selected += 1;
            const result = try runScenario(a, io, sc);
            if (result.failure) |msg| {
                const st = result.failed_step.?;
                try reportLine(parent, report, "FAIL {s}: Scenario \"{s}\": line {d}: {s} ({s}): {s}", .{ path, sc.name, st.line, keywordWord(st.effective), std.mem.trim(u8, std.mem.sliceTo(st.raw, '\n'), " \t\r"), msg });
                summary.failed += 1;
            } else {
                summary.passed += 1;
                if (build_options.features_verbose) try reportLine(parent, report, "PASS {s}: Scenario \"{s}\"", .{ path, sc.name });
            }
        }
    }
    // A typo in a filter must not pass silently: selecting nothing is a load error.
    if (filter.isActive() and selected == 0 and summary.load_errors == 0) {
        try reportLine(parent, report, "FILTER no Scenario matched feature=\"{s}\" scenario=\"{s}\"", .{ filter.feature orelse "*", filter.scenario orelse "*" });
        summary.load_errors += 1;
    }
    return summary;
}

fn finishFeatureReport(report: []const u8, summary: FeatureSummary) void {
    if (report.len > 0) std.debug.print("{s}", .{report});
    std.debug.print("features: {d} passed, {d} failed, {d} load errors\n", .{ summary.passed, summary.failed, summary.load_errors });
}

// Regression guard for the wiring of `collectDirFiles` (spec:
// parse-dir-sorted-output). Not failing-first: on a filesystem that returns
// sorted order the no-op stub passes it too.
test "collectDirFiles returns sorted relative file paths and skips directories" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const dir = sb.tmp.dir;
    try dir.createDir(io, "cdf", .default_dir);
    try dir.createDir(io, "cdf/sub", .default_dir);
    try dir.createDir(io, "cdf/a-b", .default_dir);
    try dir.createDir(io, "cdf/a", .default_dir);
    try dir.createDir(io, "cdf/emptydir", .default_dir);
    const names = [_][]const u8{ "b.erl", "sub/c.erl", "a.erl", "a-b/x.erl", "a/x.erl" };
    for (names) |n| {
        const rel = try std.fmt.allocPrint(arena.allocator(), "cdf/{s}", .{n});
        try support.writeFixtureFile(dir, io, rel, "f() -> 1.\n");
    }
    var root = try dir.openDir(io, "cdf", .{ .iterate = true });
    defer root.close(io);
    const paths = try pipeline.collectDirFiles(io, arena.allocator(), root, "cdf");
    const expected = [_][]const u8{ "a-b/x.erl", "a.erl", "a/x.erl", "b.erl", "sub/c.erl" };
    try std.testing.expectEqual(expected.len, paths.len);
    for (expected, paths) |e, p| try std.testing.expectEqualStrings(e, p);
}
test "feature contract: every scenario under tests/features passes" {
    const a = std.testing.allocator;
    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(a);
    const summary = try runFeatureDir(a, feature_root, featureFilterFromEnv(), &report);
    finishFeatureReport(report.items, summary);
    try std.testing.expectEqual(@as(usize, 0), summary.failed);
    try std.testing.expectEqual(@as(usize, 0), summary.load_errors);
}

fn writeTmpFeature(dir: std.Io.Dir, name: []const u8, text: []const u8) !void {
    try support.writeFixtureFile(dir, std.testing.io, name, text);
}

test "feature runner: missing working directory is a load error, other files still run" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTmpFeature(tmp.dir, "a_missing.feature",
        \\Feature: missing
        \\  Scenario: no such directory
        \\    Given the working directory "tests/fixtures/no_such_dir_fv2"
        \\    When I run "--version"
        \\    Then the exit code is 0
        \\
    );
    try writeTmpFeature(tmp.dir, "b_good.feature",
        \\Feature: good
        \\  Scenario: runs in a fixture directory
        \\    Given the working directory "tests/fixtures/dir_sample"
        \\    And a file "a.erl"
        \\    When I run "--version"
        \\    Then the exit code is 0
        \\    And stdout contains "lasp "
        \\    And stderr is empty
        \\
    );
    try writeTmpFeature(tmp.dir, "c_fail.feature",
        \\Feature: failing
        \\  Scenario: fails inside a working directory
        \\    Given the working directory "tests/fixtures/dir_sample"
        \\    When I run "--version"
        \\    Then the exit code is 7
        \\
    );
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(a);
    const summary = try runFeatureDir(a, root, .{}, &report);
    try std.testing.expectEqual(@as(usize, 1), summary.load_errors);
    try std.testing.expectEqual(@as(usize, 1), summary.passed);
    try std.testing.expectEqual(@as(usize, 1), summary.failed);
    try std.testing.expect(std.mem.indexOf(u8, report.items, "a_missing.feature:3: workdir_missing: tests/fixtures/no_such_dir_fv2") != null);
    try std.testing.expect(std.mem.indexOf(u8, report.items, "expected exit code 7, got 0") != null);
}

fn writeFilterFixture(dir: std.Io.Dir) !void {
    try writeTmpFeature(dir, "a_first.feature",
        \\Feature: first
        \\  Scenario: alpha one
        \\    When I run "--version"
        \\    Then the exit code is 0
        \\  Scenario: beta two
        \\    When I run "--version"
        \\    Then the exit code is 0
        \\
    );
    try writeTmpFeature(dir, "b_second.feature",
        \\Feature: second
        \\  Scenario: gamma three
        \\    When I run "--version"
        \\    Then the exit code is 7
        \\
    );
}

test "feature runner: the feature and scenario filters select what runs, and a filter that selects nothing fails" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeFilterFixture(tmp.dir);
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];

    const Case = struct { filter: FeatureFilter, passed: usize, failed: usize, load_errors: usize };
    const cases = [_]Case{
        .{ .filter = .{}, .passed = 2, .failed = 1, .load_errors = 0 },
        .{ .filter = .{ .feature = "a_first" }, .passed = 2, .failed = 0, .load_errors = 0 },
        .{ .filter = .{ .scenario = "beta" }, .passed = 1, .failed = 0, .load_errors = 0 },
        .{ .filter = .{ .scenario = "gamma" }, .passed = 0, .failed = 1, .load_errors = 0 },
        .{ .filter = .{ .feature = "a_first", .scenario = "alpha" }, .passed = 1, .failed = 0, .load_errors = 0 },
        .{ .filter = .{ .feature = "b_second", .scenario = "alpha" }, .passed = 0, .failed = 0, .load_errors = 1 },
        .{ .filter = .{ .feature = "no_such_file_zz" }, .passed = 0, .failed = 0, .load_errors = 1 },
        .{ .filter = .{ .scenario = "no_such_text_zz" }, .passed = 0, .failed = 0, .load_errors = 1 },
    };
    for (cases) |c| {
        var report: std.ArrayList(u8) = .empty;
        defer report.deinit(a);
        const summary = try runFeatureDir(a, root, c.filter, &report);
        try std.testing.expectEqual(c.passed, summary.passed);
        try std.testing.expectEqual(c.failed, summary.failed);
        try std.testing.expectEqual(c.load_errors, summary.load_errors);
        const has_filter_line = std.mem.indexOf(u8, report.items, "FILTER no Scenario matched") != null;
        try std.testing.expectEqual(c.load_errors == 1, has_filter_line);
    }
}

test "feature runner: without the features step no environment filter applies" {
    // The `test` step must stay the gate even when LASP_FEATURE or LASP_SCENARIO is exported.
    if (build_options.features_verbose) return error.SkipZigTest;
    try std.testing.expect(!featureFilterFromEnv().isActive());
}

test "feature runner: checkWorkdirs rejects a directory that resolves outside tests/fixtures" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.symLink(io, "/tmp", "lnk", .{ .is_directory = true });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const link = try std.fmt.allocPrint(a, "{s}/lnk", .{root});
    defer a.free(link);
    const steps = [_]feature.Step{.{
        .keyword = .given,
        .effective = .given,
        .line = 3,
        .raw = "",
        .form = .{ .step_workdir = link },
        .doc = null,
    }};
    const scenarios = [_]feature.Scenario{.{ .name = "s", .steps = &steps }};
    const bad = (try checkWorkdirs(io, .{ .path = "x.feature", .name = "x", .scenarios = &scenarios })).?;
    try std.testing.expectEqual(@as(usize, 3), bad.line);
    try std.testing.expectEqualStrings(link, bad.path);
    const good_steps = [_]feature.Step{.{
        .keyword = .given,
        .effective = .given,
        .line = 3,
        .raw = "",
        .form = .{ .step_workdir = "tests/fixtures/dir_sample" },
        .doc = null,
    }};
    const good = [_]feature.Scenario{.{ .name = "s", .steps = &good_steps }};
    try std.testing.expect((try checkWorkdirs(io, .{ .path = "x.feature", .name = "x", .scenarios = &good })) == null);
}

fn expectPathGone(io: std.Io, path: ?[]const u8) !void {
    const p = path orelse return error.TestExpectedScratchDirectory;
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().statFile(io, p, .{}));
}
fn loadScenarios(a: std.mem.Allocator, text: []const u8) ![]const feature.Scenario {
    const parser = try feature.loadParser(a, try readWholeFile(std.testing.io, a, feature_grammar_path));
    var diag: feature.LoadError = undefined;
    const feat = feature.loadFeature(a, parser, "t.feature", text, &diag, .{ .version = build_options.version, .root = "/unused" }) catch |err| {
        std.debug.print("load error {s} line {d}: {s}\n", .{ @tagName(diag.kind), diag.line, diag.text });
        return err;
    };
    return feat.scenarios;
}
test "feature runner: scratch directories hold only inline files and are removed on every outcome" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const scenarios = try loadScenarios(a,
        \\Feature: scratch
        \\  Scenario: passes
        \\    Given a file "g.toml" with:
        \\      """
        \\      [[patterns]]
        \\      type = "function"
        \\      sequence = ["$name:identifier", "("]
        \\      """
        \\    When I run "parse - -g g.toml --names-only" with stdin:
        \\      """
        \\      foo()
        \\      """
        \\    Then stdout is "foo\n"
        \\  Scenario: a later step fails
        \\    Given a file "x.txt" with:
        \\      """
        \\      x
        \\      """
        \\    When I run "--version"
        \\    Then the exit code is 7
        \\  Scenario: nested name
        \\    Given a file "a/b/c.txt" with:
        \\      """
        \\      c
        \\      """
        \\    Then a file "a/b/c.txt"
        \\  Scenario: no repository links in the scratch directory
        \\    Given a file "x.txt" with:
        \\      """
        \\      """
        \\    Then a file "tests/features/gherkin.toml"
        \\
    );
    try std.testing.expectEqual(@as(usize, 4), scenarios.len);
    const pass = try runScenario(a, io, scenarios[0]);
    try std.testing.expect(pass.failure == null);
    try expectPathGone(io, pass.scratch_path);
    const later = try runScenario(a, io, scenarios[1]);
    try std.testing.expectEqualStrings("expected exit code 7, got 0", later.failure.?);
    try std.testing.expectEqual(@as(usize, 20), later.failed_step.?.line);
    try expectPathGone(io, later.scratch_path);
    const nested = try runScenario(a, io, scenarios[2]);
    try std.testing.expect(nested.failure == null);
    try expectPathGone(io, nested.scratch_path);
    const isolated = try runScenario(a, io, scenarios[3]);
    try std.testing.expect(std.mem.startsWith(u8, isolated.failure.?, "path 'tests/features/gherkin.toml' not found"));
    try expectPathGone(io, isolated.scratch_path);
    // Two scratch directories are distinct.
    try std.testing.expect(!std.mem.eql(u8, pass.scratch_path.?, later.scratch_path.?));
}
test "broken pipe: enclosing with early-closing reader exits cleanly" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const fixture = try makeLargeZigFixture(std.testing.io, &sb);

    const result = try runLaspEarlyClose(allocator, &.{
        "enclosing", fixture, "1", "-g", "examples/grammars/zig.toml",
    }, 64, sb.active());
    defer allocator.free(result.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqual(@as(usize, 0), result.stderr.len);
}

// Keeps a tool-grammar path: the .feature vocabulary cannot state a relation between two runs.
test "enclosing --all --jsonl emits the same event bytes as parse" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();

    const parsed = try runLasp(allocator, &.{
        "parse", "tests/fixtures/enclosing/nested.zig", "-g", "tools/grammars/zig_extent.toml", "--jsonl",
    }, sb.active());
    defer allocator.free(parsed.stdout);
    defer allocator.free(parsed.stderr);

    const enclosed = try runLasp(allocator, &.{
        "enclosing", "tests/fixtures/enclosing/nested.zig", "3", "-g", "tools/grammars/zig_extent.toml", "--all", "--jsonl",
    }, sb.active());
    defer allocator.free(enclosed.stdout);
    defer allocator.free(enclosed.stderr);

    const single = try runLasp(allocator, &.{
        "enclosing", "tests/fixtures/enclosing/nested.zig", "3", "-g", "tools/grammars/zig_extent.toml", "--jsonl",
    }, sb.active());
    defer allocator.free(single.stdout);
    defer allocator.free(single.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, parsed.term);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, enclosed.term);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, single.term);

    // Every listed event is one of parse's events, byte for byte.
    var lines = std.mem.splitScalar(u8, enclosed.stdout, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        count += 1;
        try std.testing.expect(std.mem.indexOf(u8, parsed.stdout, line) != null);
    }
    try std.testing.expect(count > 1);

    // The default result is the last (innermost) entry of the list.
    var last: []const u8 = "";
    lines = std.mem.splitScalar(u8, enclosed.stdout, '\n');
    while (lines.next()) |line| {
        if (line.len != 0) last = line;
    }
    try std.testing.expectEqualStrings(last, single.stdout[0 .. single.stdout.len - 1]);
}

test "enclosing: a missing grammar is reported before a past-the-end line" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();

    const result = try runLasp(allocator, &.{
        "enclosing", "tests/fixtures/enclosing/nested.zig", "99", "-g", "tests/fixtures/grammars/nope.toml",
    }, sb.active());
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, result.term);
    try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "failed to read grammar file") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "past the end") == null);
}

const cfqFiles = [_]struct { path: []const u8, grammar: []const u8 }{
    .{ .path = "tests/fixtures/dir_sample/a.erl", .grammar = "tests/fixtures/grammars_dir/erlang.toml" },
    .{ .path = "tests/fixtures/dir_sample/b.py", .grammar = "tests/fixtures/grammars_dir/python.toml" },
    .{ .path = "tests/fixtures/dir_sample/sub/c.erl", .grammar = "tests/fixtures/grammars_dir/erlang.toml" },
};

fn cfqExpected(allocator: std.mem.Allocator, selector: []const u8, sandbox: ?support.ActiveSandbox) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (cfqFiles) |f| {
        const r = try runLasp(allocator, &.{ "query", selector, f.path, "-g", f.grammar, "--jsonl" }, sandbox);
        defer allocator.free(r.stdout);
        defer allocator.free(r.stderr);
        try out.appendSlice(allocator, r.stdout);
    }
    return out.toOwnedSlice(allocator);
}

fn cfqStripPrefix(allocator: std.mem.Allocator, stream: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, stream, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const idx = std.mem.indexOf(u8, line, "\"type\"") orelse return error.ExpectedType;
        try out.appendSlice(allocator, "{ ");
        try out.appendSlice(allocator, line[idx..]);
        try out.append(allocator, '\n');
    }
    return out.toOwnedSlice(allocator);
}

test "query directory mode equals the per-file query events" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();

    const dir = try runLasp(allocator, &.{
        "query", "function", "tests/fixtures/dir_sample", "--grammar-dir", "tests/fixtures/grammars_dir", "--jsonl",
    }, sb.active());
    defer allocator.free(dir.stdout);
    defer allocator.free(dir.stderr);

    const expected = try cfqExpected(allocator, "function", sb.active());
    defer allocator.free(expected);
    const stripped = try cfqStripPrefix(allocator, dir.stdout);
    defer allocator.free(stripped);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, dir.term);
    try std.testing.expectEqualStrings(expected, stripped);
}

test "property: directory mode events equal per-file query for every selector" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();

    const selectors = [_][]const u8{ "function", "call", "*", "nosuchtype" };
    for (selectors) |sel| {
        const dir = try runLasp(allocator, &.{
            "query", sel, "tests/fixtures/dir_sample", "--grammar-dir", "tests/fixtures/grammars_dir", "--jsonl",
        }, sb.active());
        defer allocator.free(dir.stdout);
        defer allocator.free(dir.stderr);
        const expected = try cfqExpected(allocator, sel, sb.active());
        defer allocator.free(expected);
        const stripped = try cfqStripPrefix(allocator, dir.stdout);
        defer allocator.free(stripped);
        try std.testing.expectEqualStrings(expected, stripped);
    }
}

test "query directory mode omits pairs without matches" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();

    const r = try runLasp(allocator, &.{
        "query", "nosuchtype", "tests/fixtures/dir_sample", "--grammar-dir", "tests/fixtures/grammars_dir",
    }, sb.active());
    defer allocator.free(r.stdout);
    defer allocator.free(r.stderr);

    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, r.term);
    try std.testing.expectEqualStrings("[]\n", r.stdout);
}

test "query directory mode rejects --names-only and -g" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();

    const names = try runLasp(allocator, &.{
        "query", "function", "tests/fixtures/dir_sample", "--grammar-dir", "tests/fixtures/grammars_dir", "--names-only",
    }, sb.active());
    defer allocator.free(names.stdout);
    defer allocator.free(names.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, names.term);
    try std.testing.expectEqual(@as(usize, 0), names.stdout.len);
    try std.testing.expect(std.mem.indexOf(u8, names.stderr, "not supported when the target is a directory") != null);

    const g = try runLasp(allocator, &.{
        "query", "function", "tests/fixtures/dir_sample", "-g", "examples/grammars/zig.toml",
    }, sb.active());
    defer allocator.free(g.stdout);
    defer allocator.free(g.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, g.term);
    try std.testing.expectEqual(@as(usize, 0), g.stdout.len);
    try std.testing.expect(std.mem.indexOf(u8, g.stderr, "use --grammar-dir") != null);
}

// Feature: grammar-set-selection, Property 1: The Explicit_Set ignores extensions
test "property: the explicit set ignores extensions" {
    // code: grammar count (2..3) plus, per grammar, an extensions choice
    // (none, non-matching, matching) and whether `[language] name` is declared.
    const t = gen.intRange(u32, 0, 431);
    try minish.check(std.testing.allocator, t, struct {
        fn prop(code: u32) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const allocator = arena.allocator();
            var sb = try Sandbox.init(allocator);
            defer sb.deinit();
            const io = std.testing.io;
            try writeFixtureFile(sb.tmp.dir, io, "t.txt", "fn add() void {}\n");
            const n: usize = 2 + code % 2;
            var rest = code / 2;
            var names: [3][]const u8 = undefined;
            var langs: [3]?[]const u8 = undefined;
            for (0..n) |i| {
                const choice = rest % 6;
                rest /= 6;
                const exts = switch (choice % 3) {
                    0 => "",
                    1 => "extensions = [\".zzz\"]\n",
                    else => "extensions = [\".txt\"]\n",
                };
                names[i] = try std.fmt.allocPrint(allocator, "g{d}.toml", .{i});
                langs[i] = if (choice < 3) try std.fmt.allocPrint(allocator, "lang{d}", .{i}) else null;
                const name_line = if (langs[i]) |l| try std.fmt.allocPrint(allocator, "name = \"{s}\"\n", .{l}) else "";
                const body = try std.fmt.allocPrint(
                    allocator,
                    "[language]\n{s}{s}\n[[patterns]]\ntype = \"f\"\nsequence = [\"fn\", \"$n:IDENTIFIER\", \"(\"]\n",
                    .{ name_line, exts },
                );
                try writeFixtureFile(sb.tmp.dir, io, names[i], body);
            }
            const r = try runLasp(allocator, &.{ "parse", "t.txt", "--grammar-dir", ".", "--jsonl" }, sb.active());
            defer allocator.free(r.stdout);
            defer allocator.free(r.stderr);
            try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, r.term);
            var lines = std.mem.splitScalar(u8, r.stdout, '\n');
            var idx: usize = 0;
            while (lines.next()) |line| {
                if (line.len == 0) continue;
                var v = try std.json.parseFromSlice(std.json.Value, allocator, line, .{});
                defer v.deinit();
                try std.testing.expectEqualStrings(names[idx], v.value.object.get("grammar").?.string);
                if (langs[idx]) |l| {
                    try std.testing.expectEqualStrings(l, v.value.object.get("language").?.string);
                } else {
                    try std.testing.expect(v.value.object.get("language") == null);
                }
                idx += 1;
            }
            try std.testing.expectEqual(n, idx);
        }
    }.prop, .{ .num_runs = 100 });
}

fn expectExplicitMatchesDefault(parent: std.mem.Allocator, n: u8) !void {
    var arena = std.heap.ArenaAllocator.init(parent);
    defer arena.deinit();
    const allocator = arena.allocator();
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const io = std.testing.io;
    try writeFixtureFile(sb.tmp.dir, io, "t.txt", "fn add() void {}\n");
    try sb.tmp.dir.createDir(io, ".lasp", .default_dir);
    try sb.tmp.dir.createDir(io, ".lasp/grammars", .default_dir);
    for (0..n) |i| {
        const name = try std.fmt.allocPrint(allocator, "g{d}.toml", .{i});
        const body = try std.fmt.allocPrint(
            allocator,
            "[language]\nname = \"lang{d}\"\nextensions = [\".txt\"]\n\n[[patterns]]\ntype = \"f\"\nsequence = [\"fn\", \"$n:IDENTIFIER\", \"(\"]\n",
            .{i},
        );
        try writeFixtureFile(sb.tmp.dir, io, name, body);
        const gdir = try std.fmt.allocPrint(allocator, ".lasp/grammars/g{d}.toml", .{i});
        try writeFixtureFile(sb.tmp.dir, io, gdir, body);
    }
    const modes = [_][]const []const u8{
        &.{},
        &.{"--jsonl"},
        &.{ "--node", "f" },
        &.{ "--format", "{grammar}:{language}:{line}" },
    };
    for (modes) |mode| {
        var explicit_args: std.ArrayList([]const u8) = .empty;
        try explicit_args.appendSlice(allocator, &.{ "parse", "t.txt", "--grammar-dir", "." });
        try explicit_args.appendSlice(allocator, mode);
        var default_args: std.ArrayList([]const u8) = .empty;
        try default_args.appendSlice(allocator, &.{ "parse", "t.txt" });
        try default_args.appendSlice(allocator, mode);
        const explicit = try runLasp(allocator, explicit_args.items, sb.active());
        defer allocator.free(explicit.stdout);
        defer allocator.free(explicit.stderr);
        const default_out = try runLasp(allocator, default_args.items, sb.active());
        defer allocator.free(default_out.stdout);
        defer allocator.free(default_out.stderr);
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, explicit.term);
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, default_out.term);
        try std.testing.expectEqualStrings(default_out.stdout, explicit.stdout);
    }
}

// Feature: grammar-set-selection, Property 2: Explicit and default selection agree when every grammar matches
// The domain is the grammar counts 2 and 3. Both are run, so no generator is needed.
test "explicit and default selection agree when every grammar matches: 2 grammars" {
    try expectExplicitMatchesDefault(std.testing.allocator, 2);
}

test "explicit and default selection agree when every grammar matches: 3 grammars" {
    try expectExplicitMatchesDefault(std.testing.allocator, 3);
}

test "token-text-field: invalid UTF-8 bytes in token text are replaced (0x01 escaped, 0xFF -> \\ufffd)" {
    const allocator = std.testing.allocator;
    var sb = try Sandbox.init(allocator);
    defer sb.deinit();
    const io = std.testing.io;
    // comment contains 0x01, string token contains a lone 0xFF
    const src = "// A\x01B\n\"\xff\"\n";
    try support.writeFixtureFile(sb.tmp.dir, io, "b.bin", src);
    const r = try runLasp(allocator, &.{ "parse", "b.bin", "--tokens", "--jsonl", "--token-text" }, sb.active());
    defer allocator.free(r.stdout);
    defer allocator.free(r.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, r.term);
    try std.testing.expect(std.mem.indexOf(u8, r.stdout, "\\u0001") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.stdout, "\\ufffd") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.stdout, "\xff") == null);
}
