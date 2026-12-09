//! Replays checked-in Quint ITF traces against the real region functions.
//! Test-only; no Quint, Node, Java or network at `zig build test` time.
//!
//! Only the discrete rules are replayed (Requirement 8.4): the traces carry
//! integer inputs from exactly representable domains, and the Zig side uses
//! its real f32 arithmetic. Every input is rebuilt from the trace; the test
//! holds no copy of a model constant.
const build_options = @import("build_options");
const decode = @import("quint_decode_test_helpers.zig");
const itf = @import("itf_test_helpers.zig");
const outcome = @import("outcome.zig");
const std = @import("std");
const types = @import("types.zig");
const window = @import("window.zig");
const traces_dir = build_options.quint_traces;
fn readFile(arena: std.mem.Allocator, path: []const u8) !itf.Trace {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    const bytes = try reader.interface.allocRemaining(arena, .limited(4 * 1024 * 1024));
    return itf.parseTrace(arena, bytes);
}
fn sortNames(names: []const []const u8) void {
    std.mem.sort([]const u8, @constCast(names), {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
}
/// The sorted `*.itf.json` file names of `<traces_dir>/<model>`, where
/// `traces_dir` is `tests/quint/traces` unless `-Dquint_traces=<dir>` is given. A
/// missing directory is `error.FileNotFound`; an empty one is `error.NoTraces`.
fn traceFiles(arena: std.mem.Allocator, model: []const u8) ![]const []const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ traces_dir, model });
    var dir = try std.Io.Dir.cwd().openDir(std.testing.io, path, .{ .iterate = true });
    defer dir.close(std.testing.io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".itf.json")) continue;
        try names.append(arena, try arena.dupe(u8, entry.name));
    }
    if (names.items.len == 0) {
        std.debug.print("NoTraces: {s} has no *.itf.json file\n", .{path});
        return error.NoTraces;
    }
    sortNames(names.items);
    return names.items;
}
fn describe(arena: std.mem.Allocator, o: types.Outcome) ![]const u8 {
    return switch (o) {
        .prose => "Prose",
        .unknown => "Unknown",
        .explained => |i| try std.fmt.allocPrint(arena, "Explained({d})", .{i}),
        .ambiguous => |set| blk: {
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(arena, "Ambiguous({");
            for (set, 0..) |s, n| try text.print(arena, "{s}{d}", .{ if (n == 0) "" else ", ", s });
            try text.appendSlice(arena, "})");
            break :blk text.items;
        },
    };
}
/// The real `classify` on the input recorded in `input`, compared with `want`.
/// Returns null when they agree, else the description of the two values.
fn classifyDisagreement(arena: std.mem.Allocator, input: std.json.Value, want: types.Outcome) !?[]const u8 {
    const params = try decode.decodeParams(input);
    const stats = try decode.decodeStats(arena, input);
    const labeled = try decode.decodeLabeled(try itf.field(input, "labeled"), stats.candidates.len);
    const got = try outcome.classify(arena, params, stats, labeled);
    if (outcome.outcomeEql(got, want)) return null;
    return try std.fmt.allocPrint(arena, "real {s}, model {s}", .{ try describe(arena, got), try describe(arena, want) });
}
fn reportMismatch(arena: std.mem.Allocator, label: []const u8, file: []const u8, index: usize, state: std.json.Value, input: std.json.Value, detail: []const u8) !void {
    const input_json = try std.json.Stringify.valueAlloc(arena, input, .{});
    std.debug.print("{s} replay mismatch: {s} state {d} action '{s}'\n  input: {s}\n  {s}\n", .{ label, file, index, try itf.actionTaken(state), input_json, detail });
}
/// Every state of one classify trace against the real `classify`.
fn replayClassifyFile(arena: std.mem.Allocator, file: []const u8, trace: itf.Trace) !void {
    if (trace.states.len == 0) return itf.invalid("{s} has no states", .{file});
    for (trace.states, 0..) |state, i| {
        if (i > 0 and (try itf.actionTaken(state)).len == 0) return itf.invalid("{s} state {d} has an empty mbt::actionTaken", .{ file, i });
        const input = try itf.field(state, "input");
        const want = try decode.decodeOutcome(arena, try itf.field(state, "expected"));
        if (try classifyDisagreement(arena, input, want)) |detail| {
            try reportMismatch(arena, "classify", file, i, state, input, detail);
            return error.ReplayMismatch;
        }
    }
}
/// Both runs of every state of one relations trace against the real
/// `classify`: `inputA` with `expectedA`, `inputB` with `expectedB`. The
/// relation between the runs is the model's; nothing here evaluates it.
fn replayRelationsFile(arena: std.mem.Allocator, file: []const u8, trace: itf.Trace) !void {
    if (trace.states.len == 0) return itf.invalid("{s} has no states", .{file});
    const runs = [_]struct { input: []const u8, expected: []const u8, label: []const u8 }{
        .{ .input = "inputA", .expected = "expectedA", .label = "relations run A" },
        .{ .input = "inputB", .expected = "expectedB", .label = "relations run B" },
    };
    for (trace.states, 0..) |state, i| {
        if (i > 0 and (try itf.actionTaken(state)).len == 0) return itf.invalid("{s} state {d} has an empty mbt::actionTaken", .{ file, i });
        for (runs) |run| {
            const input = try itf.field(state, run.input);
            const want = try decode.decodeOutcome(arena, try itf.field(state, run.expected));
            if (try classifyDisagreement(arena, input, want)) |detail| {
                try reportMismatch(arena, run.label, file, i, state, input, detail);
                return error.ReplayMismatch;
            }
        }
    }
}
test "Quint classify traces replay against the real classify" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "classify");
    for (names) |name| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/classify/{s}", .{ traces_dir, name });
        try replayClassifyFile(a, path, try readFile(a, path));
    }
}
test "Quint classify replay reports a mismatch when an expected value is altered" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "classify");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const trace = try readFile(a, try std.fmt.allocPrint(a, "{s}/classify/{s}", .{ traces_dir, names[0] }));
    const state = trace.states[trace.states.len - 1];
    const want = try decode.decodeOutcome(a, try itf.field(state, "expected"));
    const altered: types.Outcome = if (want == .prose) .unknown else .prose;
    const input = try itf.field(state, "input");
    try std.testing.expect(try classifyDisagreement(a, input, want) == null);
    try std.testing.expect(try classifyDisagreement(a, input, altered) != null);
}
test "Quint relations traces replay both runs against the real classify" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "relations");
    for (names) |name| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/relations/{s}", .{ traces_dir, name });
        try replayRelationsFile(a, path, try readFile(a, path));
    }
}
fn describeSeq(arena: std.mem.Allocator, seq: []const types.Outcome) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.append(arena, '[');
    for (seq, 0..) |o, n| try text.print(arena, "{s}{s}", .{ if (n == 0) "" else ", ", try describe(arena, o) });
    try text.append(arena, ']');
    return text.items;
}

fn sameSeq(a: []const types.Outcome, b: []const types.Outcome) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!outcome.outcomeEql(x, y)) return false;
    }
    return true;
}

/// The real `smoothSegmented` on `input` with the state's `hysteresis` and
/// `boundaries`, compared with `want`. Returns null when they agree, else the
/// description of the two sequences.
fn smoothDisagreement(arena: std.mem.Allocator, state: std.json.Value, input: []const types.Outcome, want: []const types.Outcome) !?[]const u8 {
    const hysteresis = try decode.decodeHysteresis(try itf.field(state, "hysteresis"));
    const boundaries = try decode.decodeBoundaries(arena, try itf.field(state, "boundaries"), input.len);
    const got = try outcome.smoothSegmented(arena, input, hysteresis, boundaries);
    if (sameSeq(got, want)) return null;
    return try std.fmt.allocPrint(arena, "on {s}: real {s}, model {s}", .{ try describeSeq(arena, input), try describeSeq(arena, got), try describeSeq(arena, want) });
}

/// Every state of one smooth trace: the real `smoothSegmented` on `outcomes`
/// against `expected`, and on `expected` against `expectedTwice`.
fn replaySmoothFile(arena: std.mem.Allocator, file: []const u8, trace: itf.Trace) !void {
    if (trace.states.len == 0) return itf.invalid("{s} has no states", .{file});
    for (trace.states, 0..) |state, i| {
        if (i > 0 and (try itf.actionTaken(state)).len == 0) return itf.invalid("{s} state {d} has an empty mbt::actionTaken", .{ file, i });
        const outcomes = try decode.decodeOutcomeList(arena, try itf.field(state, "outcomes"));
        const expected = try decode.decodeOutcomeList(arena, try itf.field(state, "expected"));
        const twice = try decode.decodeOutcomeList(arena, try itf.field(state, "expectedTwice"));
        const runs = [_]struct { input: []const types.Outcome, want: []const types.Outcome, label: []const u8 }{
            .{ .input = outcomes, .want = expected, .label = "smooth first pass" },
            .{ .input = expected, .want = twice, .label = "smooth second pass" },
        };
        for (runs) |run| {
            if (try smoothDisagreement(arena, state, run.input, run.want)) |detail| {
                std.debug.print("{s} replay mismatch: {s} state {d} action '{s}'\n  hysteresis {s}, boundaries {s}\n  {s}\n", .{
                    run.label,
                    file,
                    i,
                    try itf.actionTaken(state),
                    try std.json.Stringify.valueAlloc(arena, try itf.field(state, "hysteresis"), .{}),
                    try std.json.Stringify.valueAlloc(arena, try itf.field(state, "boundaries"), .{}),
                    detail,
                });
                return error.ReplayMismatch;
            }
        }
    }
}

test "Quint smooth traces replay through the real smoothSegmented" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "smooth");
    for (names) |name| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/smooth/{s}", .{ traces_dir, name });
        try replaySmoothFile(a, path, try readFile(a, path));
    }
}
/// One classwindow trace: the entries of state 0 (constant over the trace)
/// grouped into `ClassStarts` build one real `ClassWindow`, and every state
/// (OD5-B: each ITF step is one `advance`) moves it to `[lo, hi)` and compares
/// the returned count with `present`.
fn replayClassWindowFile(arena: std.mem.Allocator, file: []const u8, trace: itf.Trace) !void {
    if (trace.states.len == 0) return itf.invalid("{s} has no states", .{file});
    const first_entries = try itf.field(trace.states[0], "entries");
    const entries_json = try std.json.Stringify.valueAlloc(arena, first_entries, .{});
    var cw = try window.ClassWindow.init(arena, try decode.decodeEntries(arena, first_entries));
    for (trace.states, 0..) |state, i| {
        if (i > 0 and (try itf.actionTaken(state)).len == 0) return itf.invalid("{s} state {d} has an empty mbt::actionTaken", .{ file, i });
        if (!std.mem.eql(u8, entries_json, try std.json.Stringify.valueAlloc(arena, try itf.field(state, "entries"), .{}))) {
            return itf.invalid("{s} state {d} changes the entries", .{ file, i });
        }
        const lo: usize = @intCast(try itf.int(try itf.field(state, "lo")));
        const hi: usize = @intCast(try itf.int(try itf.field(state, "hi")));
        const want: u32 = @intCast(try itf.int(try itf.field(state, "present")));
        const got = cw.advance(lo, hi);
        if (got != want) {
            std.debug.print("classwindow replay mismatch: {s} state {d} action '{s}'\n  entries: {s}\n  window [{d}, {d}): real present {d}, model present {d}\n", .{ file, i, try itf.actionTaken(state), entries_json, lo, hi, got, want });
            return error.ReplayMismatch;
        }
    }
}
test "Quint classwindow traces replay through the real ClassWindow" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "classwindow");
    for (names) |name| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/classwindow/{s}", .{ traces_dir, name });
        try replayClassWindowFile(a, path, try readFile(a, path));
    }
}
