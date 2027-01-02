//! Replays checked-in Quint ITF traces from tests/quint/traces/floor against the
//! real scoring and floor code. Test-only; no Quint, Node, Java or network at
//! `zig build test` time.
//!
//! Each trace state carries the model's inputs (pattern, weights, match state,
//! explicit floor) and its answers (`expAdmissible`, `expFloor`, `expBuffered`).
//! The replay rebuilds loader SequenceElements and weights, runs the post-load
//! derivation (`scoring.applyDerivedFloors`) and compares
//! `scoring.isAdmissible`, the floor in force (`scoring.floorOf`) and the
//! engine's floor gate (`scoring.meetsFloor` plus the partial rule the engine
//! applies in `bufferPartialCandidates`) with those answers. Nothing here
//! re-derives an expected value.
const build_options = @import("build_options");
const grammar_model = @import("../grammar/grammar_model.zig");
const itf = @import("../regions/itf_test_helpers.zig");
const json = @import("../json_test_helpers.zig");
const scoring = @import("../grammar/scoring.zig");
const std = @import("std");

const traces_dir = build_options.quint_traces;

fn readFile(arena: std.mem.Allocator, path: []const u8) !itf.Trace {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    const bytes = try reader.interface.allocRemaining(arena, .limited(4 * 1024 * 1024));
    return itf.parseTrace(arena, bytes);
}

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
    json.sortBytes(names.items);
    return names.items;
}

/// One model element form rebuilt as a loader element. A literal element gets
/// exact text, so `grammar_model.isLiteralWord` holds for every class except Wild
/// (`.any` is not a literal word), as in the model's admissibility facts.
fn decodeElement(v: std.json.Value) !grammar_model.SequenceElement {
    const cls = try itf.variantTag(try itf.field(v, "cls"));
    const literal = try itf.boolean(try itf.field(v, "literal"));
    const optional = try itf.boolean(try itf.field(v, "optional"));
    const kind: grammar_model.KindRef = if (std.mem.eql(u8, cls, "Keyword"))
        .{ .one = .keyword }
    else if (std.mem.eql(u8, cls, "Ident"))
        .{ .one = .identifier }
    else if (std.mem.eql(u8, cls, "Sym"))
        .{ .one = .symbol }
    else if (std.mem.eql(u8, cls, "Wild"))
        .any
    else
        return itf.invalid("unknown element class {s}", .{cls});
    const text: grammar_model.TextConstraint = if (literal) .{ .exact = "k" } else .any;
    return .{ .matcher = .{ .kind = kind, .text = text }, .is_optional = optional };
}

fn decodeWeights(v: std.json.Value) !grammar_model.EvidenceWeights {
    return .{
        .keyword = @floatFromInt(try itf.int(try itf.field(v, "wk"))),
        .identifier = @floatFromInt(try itf.int(try itf.field(v, "wi"))),
        .symbol = @floatFromInt(try itf.int(try itf.field(v, "ws"))),
        .relaxed_keyword = @floatFromInt(try itf.int(try itf.field(v, "wr"))),
    };
}

/// A model `Rat { num, den }` as f32.
fn decodeRat(v: std.json.Value) !f32 {
    const num: f32 = @floatFromInt(try itf.int(try itf.field(v, "num")));
    const den: f32 = @floatFromInt(try itf.int(try itf.field(v, "den")));
    return num / den;
}

/// Sorted sequence positions of a model position set.
fn decodePositions(arena: std.mem.Allocator, v: std.json.Value) ![]usize {
    var out: std.ArrayList(usize) = .empty;
    for (try itf.set(v)) |item| try out.append(arena, @intCast(try itf.int(item)));
    std.mem.sort(usize, out.items, {}, std.sort.asc(usize));
    return out.items;
}

/// The model's recorded answers for one state.
const Expected = struct { admissible: bool, floor: f32, buffered: bool };

fn decodeExpected(state: std.json.Value) !Expected {
    return .{
        .admissible = try itf.boolean(try itf.field(state, "expAdmissible")),
        .floor = try decodeRat(try itf.field(state, "expFloor")),
        .buffered = try itf.boolean(try itf.field(state, "expBuffered")),
    };
}

/// Tolerance for the f32 floor against the model's exact rational.
const floor_tolerance: f32 = 1e-5;

/// Disagreement between the real code and `want` for the inputs of `state`, or
/// null when they agree.
fn floorDisagreement(arena: std.mem.Allocator, state: std.json.Value, want: Expected) !?[]const u8 {
    const pattern_v = try itf.field(state, "pattern");
    var seq: std.ArrayList(grammar_model.SequenceElement) = .empty;
    for (try itf.list(try itf.field(pattern_v, "seq"))) |item| try seq.append(arena, try decodeElement(item));
    const weights = try decodeWeights(try itf.field(state, "weights"));
    const prior = try decodeRat(try itf.field(pattern_v, "prior"));
    const match_v = try itf.field(state, "state");
    const positions = try decodePositions(arena, try itf.field(match_v, "matched"));
    const relaxed = try decodePositions(arena, try itf.field(match_v, "relaxed"));
    const explicit_v = try itf.field(state, "explicit");
    const explicit: ?f32 = if (std.mem.eql(u8, try itf.variantTag(explicit_v), "WithExplicit"))
        try decodeRat(try itf.field(explicit_v, "value"))
    else
        null;

    // The loaded pattern, with its floor derived by the one post-load step.
    const patterns = try arena.alloc(grammar_model.Pattern, 1);
    patterns[0] = .{ .type_name = "p", .sequence = seq.items, .captures = &.{}, .prior = prior };
    scoring.applyDerivedFloors(patterns, weights);
    const pattern = patterns[0];

    const admissible = scoring.isAdmissible(pattern.sequence, positions);
    if (admissible != want.admissible)
        return try std.fmt.allocPrint(arena, "admissible: real={} model={}", .{ admissible, want.admissible });

    const floor = scoring.floorOf(explicit, pattern);
    if (!std.math.approxEqAbs(f32, floor, want.floor, floor_tolerance))
        return try std.fmt.allocPrint(arena, "floor: real={d} model={d}", .{ floor, want.floor });

    // Matched weight as the engine sums it: a relaxed position weighs
    // relaxed_keyword, an exact one its element weight.
    var matched: f32 = 0.0;
    for (positions) |pos| {
        const is_relaxed = std.mem.indexOfScalar(usize, relaxed, pos) != null;
        matched += if (is_relaxed) weights.relaxed_keyword else scoring.elementWeight(pattern.sequence[pos].matcher.kind, weights);
    }
    const confidence = scoring.confidence(matched, scoring.maxScore(pattern.sequence, weights), prior);
    // The engine's decision: the floor gate of bufferCandidate, and for a
    // proper prefix the partial rule of bufferPartialCandidates.
    const eligible = scoring.allRequiredMatched(pattern.sequence, positions) or admissible;
    const buffered = eligible and scoring.meetsFloor(confidence, explicit, pattern);
    if (buffered != want.buffered)
        return try std.fmt.allocPrint(arena, "buffered: real={} model={} confidence={d} floor={d}", .{ buffered, want.buffered, confidence, floor });
    return null;
}

fn replayFloorFile(arena: std.mem.Allocator, file: []const u8, trace: itf.Trace) !void {
    if (trace.states.len == 0) return itf.invalid("{s} has no states", .{file});
    for (trace.states, 0..) |state, i| {
        if (i > 0 and (try itf.actionTaken(state)).len == 0) return itf.invalid("{s} state {d} has an empty mbt::actionTaken", .{ file, i });
        if (try floorDisagreement(arena, state, try decodeExpected(state))) |detail| {
            const state_json = try std.json.Stringify.valueAlloc(arena, state, .{});
            std.debug.print("floor replay mismatch: {s} state {d}\n  state: {s}\n  {s}\n", .{ file, i, state_json, detail });
            return error.ReplayMismatch;
        }
    }
}

test "Quint floor traces replay against the real scoring" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "floor");
    for (names) |name| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/floor/{s}", .{ traces_dir, name });
        try replayFloorFile(a, path, try readFile(a, path));
    }
}

test "Quint floor replay reports a mismatch when an expected value is altered" {
    var names_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer names_arena.deinit();
    const names = try traceFiles(names_arena.allocator(), "floor");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const trace = try readFile(a, try std.fmt.allocPrint(a, "{s}/floor/{s}", .{ traces_dir, names[0] }));
    const state = trace.states[trace.states.len - 1];
    const want = try decodeExpected(state);
    try std.testing.expect(try floorDisagreement(a, state, want) == null);
    const alterations = [_]Expected{
        .{ .admissible = !want.admissible, .floor = want.floor, .buffered = want.buffered },
        .{ .admissible = want.admissible, .floor = want.floor + 0.05, .buffered = want.buffered },
        .{ .admissible = want.admissible, .floor = want.floor, .buffered = !want.buffered },
    };
    for (alterations) |altered| {
        try std.testing.expect(try floorDisagreement(a, state, altered) != null);
    }
}
