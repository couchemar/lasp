//! Replays checked-in Alloy solutions (`tests/alloy/instances/`, exported from
//! `tests/alloy/intervals.als` by `tools/alloy_instances.sh`) against the real
//! `enclosing`, `hints` and `buildCandidates` code. Test-only; no Alloy, Java or
//! network at `zig build test` time.
//!
//! Every input is rebuilt from the instance (events become byte ranges over a
//! source of `x\n` lines, hosts become `HostEvent`s, grammars become TOML), and
//! every expectation is read from the instance: a skolem, a field, or a law the
//! assertion states. The test holds no copy of a model constant. A disagreement
//! is a Finding for the user, never an edit to an instance.
//!
//! `engine_cursor.als` is not replayed here: it describes the fixed engine that the
//! separate engine spec implements (design.md, OD3).
const alloy = @import("alloy_decode_test_helpers.zig");
const enclosing = @import("cli/enclosing.zig");
const events = @import("parser/events.zig");
const hints = @import("regions/hints.zig");
const loader = @import("grammar/loader.zig");
const regions_cmd = @import("cli/regions_cmd.zig");
const std = @import("std");
const types = @import("regions/types.zig");

const instances_dir = "tests/alloy/instances";
const line_bytes = 2;

/// What a case checks; each kind reads the skolems and relations its command exports.
const Kind = enum {
    enclosing_masks,
    inner_contains,
    inner_orders_distinct,
    inner_strict_weak,
    hints_nested,
    hints_not_outer,
    hints_unique_winner,
    candidates,
};

const Case = struct { model: []const u8, name: []const u8, kind: Kind };

/// Exactly the files `tools/alloy_instances.sh` pins.
const cases = [_]Case{
    .{ .model = "intervals", .name = "witnessUnclosedMasksClosed", .kind = .enclosing_masks },
    .{ .model = "intervals", .name = "MutantInnerThanLongerWinsBreaksContainment", .kind = .inner_contains },
    .{ .model = "intervals", .name = "MutantInnerThanNoTiebreakLeavesTies", .kind = .inner_orders_distinct },
    .{ .model = "intervals", .name = "MutantInnerThanNonStrictBreaksOrder", .kind = .inner_strict_weak },
    .{ .model = "intervals", .name = "witnessNestedSpansSelectInner", .kind = .hints_nested },
    .{ .model = "intervals", .name = "MutantInnermostLongerWinsPicksOuter", .kind = .hints_not_outer },
    .{ .model = "intervals", .name = "MutantInnermostNoTiebreakHasNoWinner", .kind = .hints_unique_winner },
    .{ .model = "intervals", .name = "MutantProseGrammarEligibleForCandidate", .kind = .candidates },
    .{ .model = "intervals", .name = "MutantCandidatesIgnoreLanguage", .kind = .candidates },
    .{ .model = "intervals", .name = "MutantAssignClassesSplitsAcrossGrammars", .kind = .candidates },
};

fn expect(ok: bool, comptime fmt: []const u8, args: anytype) error{ReplayMismatch}!void {
    if (ok) return;
    std.debug.print("ReplayMismatch: " ++ fmt ++ "\n", args);
    return error.ReplayMismatch;
}

fn readInstance(arena: std.mem.Allocator, case: Case) !alloy.Instance {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}/{s}.json", .{ instances_dir, case.model, case.name });
    const file = std.Io.Dir.cwd().openFile(std.testing.io, path, .{}) catch |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), path });
        return err;
    };
    defer file.close(std.testing.io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    const bytes = try reader.interface.allocRemaining(arena, .limited(1024 * 1024));
    return alloy.parse(arena, bytes);
}

fn isTrue(atom: []const u8) bool {
    return std.mem.startsWith(u8, atom, "True");
}

fn pos(inst: alloy.Instance, idx: []const u8) !usize {
    return alloy.position(inst, idx);
}

/// The modeled lines: every `Idx` atom but the last, which is the exclusive end.
fn lineCount(inst: alloy.Instance) !usize {
    const n = try alloy.idxCount(inst);
    return n - 1;
}

/// `n_lines` lines of `x`, separated by `\n` with no final `\n`: the region
/// LineTable counts the empty text after a final `\n` as a line, which the model
/// has no Idx for.
fn lineSource(arena: std.mem.Allocator, n_lines: usize) ![]const u8 {
    if (n_lines == 0) return "";
    const out = try arena.alloc(u8, n_lines * line_bytes - 1);
    for (0..n_lines) |i| {
        out[i * line_bytes] = 'x';
        if (i + 1 < n_lines) out[i * line_bytes + 1] = '\n';
    }
    return out;
}

/// Byte offset of the start of line `k` in `lineSource(n_lines)`; the sentinel
/// `k == n_lines` is the end of the source.
fn byteAt(k: usize, n_lines: usize) usize {
    if (k < n_lines) return k * line_bytes;
    return if (n_lines == 0) 0 else n_lines * line_bytes - 1;
}

// ---- enclosing -------------------------------------------------------------

fn eventsOf(arena: std.mem.Allocator, inst: alloy.Instance) ![]const events.StructuralEvent {
    const n = try lineCount(inst);
    const names = try alloy.atoms(arena, inst, "Event$", "start");
    const out = try arena.alloc(events.StructuralEvent, names.len);
    for (names, out) |name, *slot| {
        const start = try pos(inst, try alloy.one(inst, name, "start"));
        const end = try pos(inst, try alloy.one(inst, name, "end"));
        const region_end = try pos(inst, try alloy.one(inst, name, "regionEnd"));
        slot.* = .{
            .type_name = name,
            .captures = &.{},
            .start = byteAt(start, n),
            .end = byteAt(end, n),
            .line = start + 1,
            .col = 0,
            .confidence = 1.0,
            .unclosed = isTrue(try alloy.one(inst, name, "unclosed")),
            .region_end = byteAt(region_end, n),
        };
    }
    return out;
}

fn findEvent(evs: []const events.StructuralEvent, name: []const u8) !events.StructuralEvent {
    for (evs) |e| {
        if (std.mem.eql(u8, e.type_name, name)) return e;
    }
    return alloy.invalid("no event '{s}'", .{name});
}

fn inner(a: events.StructuralEvent, b: events.StructuralEvent) bool {
    return enclosing.innerThan({}, a, b);
}

fn regionLen(e: events.StructuralEvent) usize {
    const r = enclosing.regionOf(e);
    return r.end - r.start;
}

/// witnessUnclosedMasksClosed: the unclosed event `u` is the innermost at line `l`
/// and `containing` lists the closed `c` first, then `u`.
fn replayEnclosingMasks(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const evs = try eventsOf(arena, inst);
    const src = try lineSource(arena, try lineCount(inst));
    const line = try pos(inst, try alloy.skolem(inst, "l"));
    const span = switch (enclosing.lineSpan(src, line + 1)) {
        .span => |s| s,
        .past_end => return alloy.invalid("line {d} is past the end", .{line}),
    };
    const u = try alloy.skolem(inst, "u");
    const c = try alloy.skolem(inst, "c");
    const got = enclosing.innermost(evs, span);
    try expect(got != null and std.mem.eql(u8, got.?.type_name, u), "innermost at line {d}: expected {s}, got {s}", .{ line, u, if (got) |g| g.type_name else "none" });
    const all = try enclosing.containing(arena, evs, span);
    try expect(all.len == 2 and std.mem.eql(u8, all[0].type_name, c) and std.mem.eql(u8, all[1].type_name, u), "containing at line {d}: expected [{s}, {s}], got {d} events", .{ line, c, u, all.len });
}

/// A region properly inside another is inner.
fn replayInnerContains(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const evs = try eventsOf(arena, inst);
    const a = try findEvent(evs, try alloy.skolem(inst, "a"));
    const b = try findEvent(evs, try alloy.skolem(inst, "b"));
    try expect(inner(a, b), "innerThan({s}, {s}) is false though {s} lies inside {s}", .{ a.type_name, b.type_name, a.type_name, b.type_name });
}

/// Regions that differ in start or length are ordered one way.
fn replayInnerOrdersDistinct(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const evs = try eventsOf(arena, inst);
    const a = try findEvent(evs, try alloy.skolem(inst, "a"));
    const b = try findEvent(evs, try alloy.skolem(inst, "b"));
    const ra = enclosing.regionOf(a);
    const rb = enclosing.regionOf(b);
    try expect(ra.start != rb.start or regionLen(a) != regionLen(b), "{s} and {s} do not differ", .{ a.type_name, b.type_name });
    try expect(inner(a, b) != inner(b, a), "innerThan leaves {s} and {s} unordered or mutually inner", .{ a.type_name, b.type_name });
}

/// `innerThan` over the instance's events is a strict weak order.
fn replayInnerStrictWeak(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const evs = try eventsOf(arena, inst);
    for (evs) |a| {
        try expect(!inner(a, a), "innerThan({s}, {s}) holds: not irreflexive", .{ a.type_name, a.type_name });
        for (evs) |b| {
            if (inner(a, b)) try expect(!inner(b, a), "innerThan holds both ways for {s}, {s}", .{ a.type_name, b.type_name });
            for (evs) |c| {
                if (inner(a, b) and inner(b, c)) try expect(inner(a, c), "innerThan is not transitive for {s}, {s}, {s}", .{ a.type_name, b.type_name, c.type_name });
                const ab = !inner(a, b) and !inner(b, a);
                const bc = !inner(b, c) and !inner(c, b);
                if (ab and bc) try expect(!inner(a, c) and !inner(c, a), "incomparability is not transitive for {s}, {s}, {s}", .{ a.type_name, b.type_name, c.type_name });
            }
        }
    }
}

// ---- hints -----------------------------------------------------------------

const SpanSet = struct {
    names: []const []const u8,
    spans: []const types.SpanHint,
};

/// The instance's `SpanHint` atoms as spans in `spOrder` order (the stream order
/// `innermostSpans` breaks ties by).
fn spansOf(arena: std.mem.Allocator, inst: alloy.Instance) !SpanSet {
    const Row = struct { name: []const u8, order: usize, span: types.SpanHint };
    const names = try alloy.atoms(arena, inst, "SpanHint$", "host");
    const rows = try arena.alloc(Row, names.len);
    for (names, rows) |name, *row| {
        const host = try alloy.one(inst, name, "host");
        row.* = .{
            .name = name,
            .order = try pos(inst, try alloy.one(inst, name, "spOrder")),
            .span = .{
                .first = @intCast(try pos(inst, try alloy.one(inst, host, "hFirst"))),
                .end = @intCast(try pos(inst, try alloy.one(inst, host, "hEnd"))),
                .label = try alloy.lone(inst, host, "hLabel"),
            },
        };
    }
    std.mem.sort(Row, rows, {}, struct {
        fn less(_: void, a: Row, b: Row) bool {
            return a.order < b.order;
        }
    }.less);
    const out_names = try arena.alloc([]const u8, rows.len);
    const out_spans = try arena.alloc(types.SpanHint, rows.len);
    for (rows, out_names, out_spans) |row, *n, *s| {
        n.* = row.name;
        s.* = row.span;
    }
    return .{ .names = out_names, .spans = out_spans };
}

fn indexOfName(names: []const []const u8, name: []const u8) !usize {
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, name)) return i;
    }
    return alloy.invalid("no span '{s}'", .{name});
}

fn spanCovers(sp: types.SpanHint, line: usize) bool {
    return sp.first <= line and line < sp.end;
}

fn spanLen(sp: types.SpanHint) usize {
    return sp.end - sp.first;
}

/// An outer span is never the innermost span of a line covered by a span nested in it.
fn replayHintsNotOuter(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const set = try spansOf(arena, inst);
    const n = try lineCount(inst);
    const line = try pos(inst, try alloy.skolem(inst, "l"));
    const in_idx = try indexOfName(set.names, try alloy.skolem(inst, "inner"));
    const out_idx = try indexOfName(set.names, try alloy.skolem(inst, "outer"));
    try expect(line < n and spanCovers(set.spans[in_idx], line), "line {d} is not covered by the inner span", .{line});
    const winner = try hints.innermostSpans(arena, n, set.spans);
    try expect(winner[line] != null and winner[line].? != out_idx, "innermost span at line {d} is the outer span {s}", .{ line, set.names[out_idx] });
}

/// A line covered by any span has exactly one innermost span: the shortest covering
/// span, the earliest of equal lengths.
fn replayHintsUniqueWinner(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const set = try spansOf(arena, inst);
    const n = try lineCount(inst);
    const line = try pos(inst, try alloy.skolem(inst, "l"));
    const covering = try indexOfName(set.names, try alloy.skolem(inst, "s"));
    try expect(line < n and spanCovers(set.spans[covering], line), "line {d} is not covered by span {s}", .{ line, set.names[covering] });
    const winner = try hints.innermostSpans(arena, n, set.spans);
    const w = winner[line] orelse return expect(false, "no innermost span at covered line {d}", .{line});
    try expect(spanCovers(set.spans[w], line), "winner {s} does not cover line {d}", .{ set.names[w], line });
    for (set.spans, 0..) |o, oi| {
        if (oi == w or !spanCovers(o, line)) continue;
        const shorter = spanLen(set.spans[w]) < spanLen(o);
        const earlier_tie = spanLen(set.spans[w]) == spanLen(o) and w < oi;
        try expect(shorter or earlier_tie, "winner {s} loses to covering span {s} at line {d}", .{ set.names[w], set.names[oi], line });
    }
}

fn hostsOf(arena: std.mem.Allocator, inst: alloy.Instance) ![]const types.HostEvent {
    const n = try lineCount(inst);
    const names = try alloy.atoms(arena, inst, "HostEvent$", "hFirst");
    var out: std.ArrayList(types.HostEvent) = .empty;
    for (names) |name| {
        // The pipeline drops unclosed host events before hint derivation.
        if (isTrue(try alloy.one(inst, name, "hUnclosed"))) continue;
        const first = try pos(inst, try alloy.one(inst, name, "hFirst"));
        const end = try pos(inst, try alloy.one(inst, name, "hEnd"));
        try out.append(arena, .{
            .start = byteAt(first, n),
            .end = byteAt(first, n),
            .extent_end = byteAt(end, n),
            .closer_len = 0,
            .from_next_line = false,
            .label = try alloy.lone(inst, name, "hLabel"),
        });
    }
    return out.items;
}

fn spanLess(_: void, a: types.SpanHint, b: types.SpanHint) bool {
    if (a.first != b.first) return a.first < b.first;
    if (a.end != b.end) return a.end < b.end;
    return std.mem.lessThan(u8, a.label orelse "", b.label orelse "");
}

fn sameLabel(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

/// witnessNestedSpansSelectInner: the spans and boundaries `fromHostEvents` derives
/// equal the instance's, and the innermost span of each labeled Region's first line
/// carries the Region's label and contains the Region.
fn replayHintsNested(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const n = try lineCount(inst);
    const src = try lineSource(arena, n);
    const flag = isTrue(try alloy.one(inst, "HintConfig$0", "boundaryHints"));
    const params: types.Params = .{ .boundary_hints = if (flag) 1 else 0 };
    const derived = try hints.fromHostEvents(arena, try hostsOf(arena, inst), src, &.{}, params);

    const want_bounds = try alloy.many(arena, inst, "HintConfig$0", "boundaries");
    const bounds = try arena.alloc(usize, want_bounds.len);
    for (want_bounds, bounds) |atom, *slot| slot.* = try pos(inst, atom);
    std.mem.sort(usize, bounds, {}, std.sort.asc(usize));
    try expect(std.mem.eql(usize, bounds, derived.boundaries), "boundaries: expected {any}, got {any}", .{ bounds, derived.boundaries });

    const set = try spansOf(arena, inst);
    const want_spans = try arena.dupe(types.SpanHint, set.spans);
    const got_spans = try arena.dupe(types.SpanHint, derived.spans);
    std.mem.sort(types.SpanHint, want_spans, {}, spanLess);
    std.mem.sort(types.SpanHint, got_spans, {}, spanLess);
    try expect(want_spans.len == got_spans.len, "span count: expected {d}, got {d}", .{ want_spans.len, got_spans.len });
    for (want_spans, got_spans) |w, g| {
        try expect(w.first == g.first and w.end == g.end and sameLabel(w.label, g.label), "span [{d}, {d}) label {?s} became [{d}, {d}) label {?s}", .{ w.first, w.end, w.label, g.first, g.end, g.label });
    }

    const winner = try hints.innermostSpans(arena, n, derived.spans);
    for (try alloy.atoms(arena, inst, "Region$", "rFirst")) |region| {
        const want = try alloy.lone(inst, region, "rLabel") orelse continue;
        const first = try pos(inst, try alloy.one(inst, region, "rFirst"));
        const end = try pos(inst, try alloy.one(inst, region, "rEnd"));
        const si = winner[first] orelse return expect(false, "no innermost span at the first line {d} of labeled {s}", .{ first, region });
        const sp = derived.spans[si];
        try expect(flag and sameLabel(sp.label, want) and end <= sp.end, "{s} labeled {s}: innermost span at line {d} is [{d}, {d}) label {?s}", .{ region, want, first, sp.first, sp.end, sp.label });
    }
}

// ---- candidates ------------------------------------------------------------

fn sanitized(arena: std.mem.Allocator, atom: []const u8) ![]const u8 {
    const out = try arena.dupe(u8, atom);
    std.mem.replaceScalar(u8, out, '$', '_');
    return out;
}

/// Grammars become TOML (`[language]` name and role, one `[[patterns]]` per Pattern
/// atom whose first sequence element is its shape); the real `buildCandidates` then
/// partitions them. Laws: prose grammars join no Candidate, grammars sharing a
/// Language share one Candidate, an unassociated grammar is alone, and patterns of one
/// Candidate share a class exactly when their shapes are equal.
fn replayCandidates(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const gnames = try alloy.atoms(arena, inst, "Grammar$", "proseRole");
    const pnames = try alloy.atoms(arena, inst, "Pattern$", "shape");
    const grammars = try arena.alloc(loader.Grammar, gnames.len);
    const langs = try arena.alloc(?[]const u8, gnames.len);
    const prose = try arena.alloc(bool, gnames.len);
    const pat_grammar = try arena.alloc(usize, pnames.len);
    const pat_index = try arena.alloc(usize, pnames.len);
    for (gnames, 0..) |g, gi| {
        langs[gi] = try alloy.lone(inst, g, "lang");
        prose[gi] = isTrue(try alloy.one(inst, g, "proseRole"));
        var toml: std.ArrayList(u8) = .empty;
        if (langs[gi] != null or prose[gi]) {
            try toml.appendSlice(arena, "[language]\n");
            if (langs[gi]) |l| try toml.print(arena, "name = \"{s}\"\n", .{try sanitized(arena, l)});
            if (prose[gi]) try toml.appendSlice(arena, "role = \"prose\"\n");
        }
        var count: usize = 0;
        own: for (pnames, 0..) |p, pi| {
            if (!std.mem.eql(u8, try alloy.one(inst, p, "grammar"), g)) continue :own;
            const shape = try sanitized(arena, try alloy.one(inst, p, "shape"));
            try toml.print(arena, "[[patterns]]\ntype = \"{s}\"\nsequence = [\"{s}\", \"(\"]\n", .{ try sanitized(arena, p), shape });
            pat_grammar[pi] = gi;
            pat_index[pi] = count;
            count += 1;
        }
        // The model allows a Grammar with no Pattern; the loader needs one. A filler
        // with a shape no other pattern has opens its own class and changes no
        // Candidate, and the class law below reads only the instance's Pattern atoms.
        if (count == 0) try toml.print(arena, "[[patterns]]\ntype = \"filler\"\nsequence = [\"only_{s}\", \"(\"]\n", .{try sanitized(arena, g)});
        grammars[gi] = loader.parseGrammar(toml.items, arena) catch |err| {
            std.debug.print("{s}: grammar {s} as TOML:\n{s}\n", .{ @errorName(err), g, toml.items });
            return err;
        };
    }
    const set = try regions_cmd.buildCandidates(arena, grammars);

    for (gnames, 0..) |g, gi| {
        if (prose[gi]) {
            for (set.candidates) |cand| {
                for (cand.grammars) |m| try expect(m != gi, "prose grammar {s} is a member of a Candidate", .{g});
            }
            continue;
        }
        const cand = set.candidates[set.candidate_of[gi]];
        try expect(std.mem.indexOfScalar(u32, cand.grammars, @intCast(gi)) != null, "grammar {s} is not in its Candidate", .{g});
        if (langs[gi] == null) try expect(cand.grammars.len == 1, "unassociated grammar {s} shares a Candidate", .{g});
        others: for (gnames, 0..) |h, hi| {
            if (prose[hi]) continue :others;
            const shared = langs[gi] != null and langs[hi] != null and std.mem.eql(u8, langs[gi].?, langs[hi].?);
            const together = set.candidate_of[gi] == set.candidate_of[hi];
            try expect(together == (shared or gi == hi), "grammars {s} and {s}: same Candidate is {}, expected {}", .{ g, h, together, shared or gi == hi });
        }
    }
    for (pnames, 0..) |p, pi| {
        pairs: for (pnames, 0..) |q, qi| {
            const gp = pat_grammar[pi];
            const gq = pat_grammar[qi];
            if (prose[gp] or prose[gq] or set.candidate_of[gp] != set.candidate_of[gq]) continue :pairs;
            const same_shape = std.mem.eql(u8, try alloy.one(inst, p, "shape"), try alloy.one(inst, q, "shape"));
            const same_class = set.class_of[gp][pat_index[pi]] == set.class_of[gq][pat_index[qi]];
            try expect(same_class == same_shape, "patterns {s} and {s}: same class is {}, same shape is {}", .{ p, q, same_class, same_shape });
        }
    }
}

// ---- driver ----------------------------------------------------------------

fn replay(arena: std.mem.Allocator, kind: Kind, inst: alloy.Instance) !void {
    switch (kind) {
        .enclosing_masks => try replayEnclosingMasks(arena, inst),
        .inner_contains => try replayInnerContains(arena, inst),
        .inner_orders_distinct => try replayInnerOrdersDistinct(arena, inst),
        .inner_strict_weak => try replayInnerStrictWeak(arena, inst),
        .hints_nested => try replayHintsNested(arena, inst),
        .hints_not_outer => try replayHintsNotOuter(arena, inst),
        .hints_unique_winner => try replayHintsUniqueWinner(arena, inst),
        .candidates => try replayCandidates(arena, inst),
    }
}

test "alloy replay: every pinned instance agrees with the real code" {
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const inst = try readInstance(a, case);
        replay(a, case.kind, inst) catch |err| {
            std.debug.print("replay of {s}/{s} failed: {s}\n", .{ case.model, case.name, @errorName(err) });
            return err;
        };
    }
}

test "alloy replay: the instances directory holds exactly the replayed files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try std.fmt.allocPrint(a, "{s}/intervals", .{instances_dir});
    var dir = std.Io.Dir.cwd().openDir(std.testing.io, path, .{ .iterate = true }) catch |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), path });
        return err;
    };
    defer dir.close(std.testing.io);
    var seen: usize = 0;
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        if (entry.kind != .file) continue;
        var known = false;
        for (cases) |case| {
            const file = try std.fmt.allocPrint(a, "{s}.json", .{case.name});
            if (std.mem.eql(u8, file, entry.name)) known = true;
        }
        try expect(known, "{s} has no replay case", .{entry.name});
        seen += 1;
    }
    try expect(seen == cases.len, "{d} instance files, {d} replay cases", .{ seen, cases.len });
}

/// Replaces the single atom of a skolem in the parsed tree.
fn tamperSkolem(inst: alloy.Instance, name: []const u8, atom: []const u8) !void {
    var buf: [64]u8 = undefined;
    const suffix = try std.fmt.bufPrint(&buf, "_{s}", .{name});
    for (inst.skolems.keys(), inst.skolems.values()) |key, *value| {
        if (!std.mem.endsWith(u8, key, suffix)) continue;
        const data = value.object.getPtr("data").?;
        data.array.items[0].array.items[0] = .{ .string = atom };
        return;
    }
    return alloy.invalid("no skolem ends in '{s}'", .{suffix});
}

/// Replaces the single atom of a unary field in the parsed tree.
fn tamperField(inst: alloy.Instance, atom: []const u8, field: []const u8, value: []const u8) !void {
    var fields = inst.values.get(atom).?.object;
    const rows = fields.getPtr(field).?;
    rows.array.items[0].array.items[0] = .{ .string = value };
}

test "negative control: the enclosing replay rejects a wrong innermost event" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inst = try readInstance(a, cases[0]);
    try replay(a, cases[0].kind, inst);
    try tamperSkolem(inst, "u", try alloy.skolem(inst, "c"));
    try std.testing.expectError(error.ReplayMismatch, replay(a, cases[0].kind, inst));
}

test "negative control: the hints replay rejects a Region labeled by the outer span" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const case = cases[4];
    const inst = try readInstance(a, case);
    try replay(a, case.kind, inst);
    const region = try alloy.skolem(inst, "r");
    const outer_host = try alloy.one(inst, try alloy.skolem(inst, "outer"), "host");
    const outer_label = (try alloy.lone(inst, outer_host, "hLabel")).?;
    try tamperField(inst, region, "rLabel", outer_label);
    try std.testing.expectError(error.ReplayMismatch, replay(a, case.kind, inst));
}
