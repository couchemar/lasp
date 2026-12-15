//! Replays checked-in Alloy solutions (`tests/alloy/instances/`, exported from
//! `tests/alloy/intervals.als` and `tests/alloy/token_vocab.als` by
//! `tools/alloy_instances.sh`) against the real code: `enclosing`, `hints`,
//! `buildCandidates`, `resolveVocabulary` and the `Chooser`. Test-only; no
//! Alloy, Java or network at `zig build test` time.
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
    tv_resolve,
    tv_longest,
    tv_implicit,
    tv_cycle,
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
    .{ .model = "token_vocab", .name = "witnessLongestOnly", .kind = .tv_longest },
    .{ .model = "token_vocab", .name = "witnessOverrideKeepsPosition", .kind = .tv_resolve },
    .{ .model = "token_vocab", .name = "witnessRemovalExposesLater", .kind = .tv_resolve },
    .{ .model = "token_vocab", .name = "witnessImplicitKeywordFirst", .kind = .tv_implicit },
    .{ .model = "token_vocab", .name = "witnessFragmentOverrideThroughFragment", .kind = .tv_resolve },
    .{ .model = "token_vocab", .name = "witnessMergeOnlyCycle", .kind = .tv_cycle },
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

const sameLabel = types.sameOptionalText;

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

// ---- token_vocab -----------------------------------------------------------

const rec = @import("parser/recognizer.zig");
const tp = @import("grammar/token_parts.zig");
const tv = @import("grammar/token_vocab.zig");

fn soleAtom(inst: alloy.Instance, prefix: []const u8) ![]const u8 {
    var hit: ?[]const u8 = null;
    for (inst.values.keys()) |name| {
        if (!std.mem.startsWith(u8, name, prefix)) continue;
        if (hit != null) return alloy.invalid("several atoms named '{s}...'", .{prefix});
        hit = name;
    }
    return hit orelse return alloy.invalid("no atom named '{s}...'", .{prefix});
}

fn enumFromAtom(atom: []const u8) !tv.TokenClass {
    if (std.mem.startsWith(u8, atom, "SymbolClass")) return .symbol;
    if (std.mem.startsWith(u8, atom, "KeywordClass")) return .keyword;
    return alloy.invalid("unexpected class atom '{s}'", .{atom});
}

fn synthFragPart(a: std.mem.Allocator, inst: alloy.Instance, frag_atom: []const u8) !tp.Part {
    const body = try alloy.one(inst, frag_atom, "fbody");
    const refs = try alloy.many(a, inst, frag_atom, "frefs");
    if (refs.len == 0) return .{ .text = body };
    const parts = try a.alloc(tp.Part, refs.len + 1);
    parts[0] = .{ .text = body };
    for (parts[1..], refs) |*slot, r| slot.* = .{ .fragment = r };
    return .{ .seq = parts };
}

fn synthKindPart(a: std.mem.Allocator, inst: alloy.Instance, kind_atom: []const u8) !tp.Part {
    const uses = try alloy.many(a, inst, kind_atom, "kuses");
    if (uses.len == 0) return .{ .text = try alloy.one(inst, kind_atom, "kname") };
    if (uses.len == 1) return .{ .fragment = uses[0] };
    const parts = try a.alloc(tp.Part, uses.len);
    for (parts, uses) |*slot, u| slot.* = .{ .fragment = u };
    return .{ .seq = parts };
}

fn classesEqual(x: tp.CharClass, y: tp.CharClass) bool {
    return std.mem.eql(bool, &x.bits, &y.bits);
}

fn partsEqual(x: tp.Part, y: tp.Part) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .text => std.mem.eql(u8, x.text, y.text),
        .one_of => classesEqual(x.one_of, y.one_of),
        .zero_or_more => classesEqual(x.zero_or_more, y.zero_or_more),
        .one_or_more => classesEqual(x.one_or_more, y.one_or_more),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .fragment => std.mem.eql(u8, x.fragment, y.fragment),
        .optional => partsSliceEqual(x.optional, y.optional),
        .seq => partsSliceEqual(x.seq, y.seq),
        .choice => blk: {
            if (x.choice.len != y.choice.len) break :blk false;
            for (x.choice, y.choice) |xa, ya| {
                if (!partsSliceEqual(xa, ya)) break :blk false;
            }
            break :blk true;
        },
    };
}

fn partsSliceEqual(x: []const tp.Part, y: []const tp.Part) bool {
    if (x.len != y.len) return false;
    for (x, y) |pa, pb| {
        if (!partsEqual(pa, pb)) return false;
    }
    return true;
}

fn nodesEqual(x: *const tp.Node, y: *const tp.Node) bool {
    if (std.meta.activeTag(x.*) != std.meta.activeTag(y.*)) return false;
    return switch (x.*) {
        .set => classesEqual(x.set, y.set),
        .lit => std.mem.eql(u8, x.lit, y.lit),
        .run => x.run.at_least_one == y.run.at_least_one and classesEqual(x.run.set, y.run.set),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .seq => blk: {
            if (x.seq.len != y.seq.len) break :blk false;
            for (x.seq, y.seq) |*pa, *pb| {
                if (!nodesEqual(pa, pb)) break :blk false;
            }
            break :blk true;
        },
        .alt => blk: {
            if (x.alt.len != y.alt.len) break :blk false;
            for (x.alt, y.alt) |*pa, *pb| {
                if (!nodesEqual(pa, pb)) break :blk false;
            }
            break :blk true;
        },
        .opt => nodesEqual(x.opt, y.opt),
    };
}

const TVExpectedKind = struct {
    atom: []const u8,
    src: []const u8,
    name: []const u8,
    class_atom: []const u8,
    origin_atom: []const u8,
    is_implicit: bool,
};

const TVExpected = struct {
    kinds: []const TVExpectedKind,
    frags: []const tp.NamedPart,
};

fn tvExpected(a: std.mem.Allocator, inst: alloy.Instance) !TVExpected {
    const r = try soleAtom(inst, "Resolved$");
    const implicit_atom = try alloy.lone(inst, r, "implicit");
    var rk_atoms = try alloy.many(a, inst, r, "rkinds");
    if (implicit_atom) |ia| {
        var present = false;
        for (rk_atoms) |x| {
            if (std.mem.eql(u8, x, ia)) present = true;
        }
        if (!present) {
            const grown = try a.alloc([]const u8, rk_atoms.len + 1);
            @memcpy(grown[0..rk_atoms.len], rk_atoms);
            grown[rk_atoms.len] = ia;
            rk_atoms = grown;
        }
    }
    const PosEntry = struct { pos: i64, idx: usize };
    const entries = try a.alloc(PosEntry, rk_atoms.len);
    for (rk_atoms, entries, 0..) |atom, *slot, i| {
        slot.* = .{ .pos = try alloy.intVal(inst, atom, "pos"), .idx = i };
    }
    std.mem.sort(PosEntry, entries, {}, struct {
        fn lessThan(_: void, pa: PosEntry, pb: PosEntry) bool {
            return pa.pos < pb.pos;
        }
    }.lessThan);
    const kinds = try a.alloc(TVExpectedKind, rk_atoms.len);
    for (entries, kinds) |e, *slot| {
        const rk = rk_atoms[e.idx];
        const src = try alloy.one(inst, rk, "rsrc");
        slot.* = .{
            .atom = rk,
            .src = src,
            .name = try alloy.one(inst, src, "kname"),
            .class_atom = try alloy.one(inst, rk, "rclass"),
            .origin_atom = try alloy.one(inst, rk, "origin"),
            .is_implicit = implicit_atom != null and std.mem.eql(u8, implicit_atom.?, rk),
        };
    }
    const frag_atoms = try alloy.many(a, inst, r, "rfrags");
    const frags = try a.alloc(tp.NamedPart, frag_atoms.len);
    for (frag_atoms, frags) |fa, *slot| {
        slot.* = .{ .name = try alloy.one(inst, fa, "fname"), .part = try synthFragPart(a, inst, fa) };
    }
    return .{ .kinds = kinds, .frags = frags };
}

fn expectedClassForSrc(expected: TVExpected, src: []const u8) ?tv.TokenClass {
    for (expected.kinds) |k| {
        if (std.mem.eql(u8, k.src, src)) {
            if (std.mem.startsWith(u8, k.class_atom, "SymbolClass")) return .symbol;
            if (std.mem.startsWith(u8, k.class_atom, "KeywordClass")) return .keyword;
            return null;
        }
    }
    return null;
}

fn buildDeclaredKind(a: std.mem.Allocator, inst: alloy.Instance, kind_atom: []const u8, class_override: ?tv.TokenClass) !tv.DeclaredKind {
    var class: ?tv.TokenClass = class_override;
    if (class == null) {
        if (try alloy.lone(inst, kind_atom, "writtenClass")) |w| {
            class = try enumFromAtom(w);
        }
    }
    return .{
        .name = try alloy.one(inst, kind_atom, "kname"),
        .class = class,
        .part = try synthKindPart(a, inst, kind_atom),
    };
}

fn buildDeclared(a: std.mem.Allocator, inst: alloy.Instance, kind_atoms: []const []const u8, frag_atoms: []const []const u8, expected: ?TVExpected) !struct { kinds: []const tv.DeclaredKind, frags: []const tp.NamedPart } {
    const kinds = try a.alloc(tv.DeclaredKind, kind_atoms.len);
    for (kind_atoms, kinds) |ka, *slot| {
        const override: ?tv.TokenClass = if (expected) |e| expectedClassForSrc(e, ka) else null;
        slot.* = try buildDeclaredKind(a, inst, ka, override);
    }
    const frags = try a.alloc(tp.NamedPart, frag_atoms.len);
    for (frag_atoms, frags) |fa, *slot| {
        slot.* = .{ .name = try alloy.one(inst, fa, "fname"), .part = try synthFragPart(a, inst, fa) };
    }
    return .{ .kinds = kinds, .frags = frags };
}

const TVInputs = struct {
    preset: tv.Vocabulary,
    declared: tv.Declared,
    words: []const []const u8,
};

fn tvInputs(a: std.mem.Allocator, inst: alloy.Instance, expected: TVExpected) !TVInputs {
    const preset_atom = try soleAtom(inst, "Preset$");
    const decl_atom = try soleAtom(inst, "Declared$");
    const preset_kinds = try alloy.seqAtoms(a, inst, preset_atom, "pkinds");
    const preset_frags = try alloy.many(a, inst, preset_atom, "pfrags");
    const preset_declared_parts = try buildDeclared(a, inst, preset_kinds, preset_frags, null);
    // The witness Preset is partial (its kinds may reference fragments
    // only the merged table provides), so build the preset vocabulary
    // directly; resolution recomputes inherited nodes/programs against
    // the merged table anyway.
    const preset_kind_objs = try a.alloc(tv.Kind, preset_declared_parts.kinds.len);
    for (preset_declared_parts.kinds, preset_kinds, preset_kind_objs) |dk, ka, *slot| {
        slot.* = .{
            .name = dk.name,
            .class = expectedClassForSrc(expected, ka) orelse dk.class orelse .symbol,
            .class_declared = dk.class != null,
            .origin = .inherited,
            .part = dk.part,
            .node = .{ .lit = dk.name },
            .program = .{ .insts = &.{}, .sets = &.{} },
        };
    }
    const preset = tv.Vocabulary{ .kinds = preset_kind_objs, .frags = preset_declared_parts.frags, .dispatch = tv.buildDispatch(preset_kind_objs) };
    const decl_kinds = try alloy.seqAtoms(a, inst, decl_atom, "dkinds");
    const decl_frags = try alloy.many(a, inst, decl_atom, "dfrags");
    const decl_parts = try buildDeclared(a, inst, decl_kinds, decl_frags, expected);
    const extends_it = isTrue(try alloy.one(inst, decl_atom, "extendsIt"));
    const implicit_kw = isTrue(try alloy.one(inst, decl_atom, "implicitKw"));
    // The witness only constrains the removals it names; other atoms in
    // `removes` may not name a preset kind. Keep only real base kinds.
    const all_removes = try alloy.many(a, inst, decl_atom, "removes");
    var removes: std.ArrayList([]const u8) = .empty;
    for (all_removes) |r| {
        for (preset.kinds) |pk| {
            if (std.mem.eql(u8, pk.name, r)) try removes.append(a, r);
        }
    }
    return .{
        .preset = preset,
        .declared = .{
            .preset_name = if (extends_it) "c_family" else null,
            .removes = removes.items,
            .kinds = decl_parts.kinds,
            .frags = decl_parts.frags,
        },
        .words = if (implicit_kw) &.{"kw-implicit-word"} else &.{},
    };
}

const ta = @import("grammar/toml_access.zig");

fn replayTokenVocabCommon(a: std.mem.Allocator, inst: alloy.Instance, expect_cycle: bool) !void {
    const expected = try tvExpected(a, inst);
    const inputs = try tvInputs(a, inst, expected);
    var diag: ta.Diagnostic = .{};
    const got = tv.resolveVocabulary(a, &inputs.preset, inputs.declared, inputs.words, &diag) catch |err| {
        if (expect_cycle and err == error.FragmentCycle) return;
        return expect(false, "resolveVocabulary failed with {s} at {s}", .{ @errorName(err), diag.path() });
    };
    try expect(!expect_cycle, "merge-only cycle resolved without FragmentCycle", .{});
    try expect(got.kinds.len == expected.kinds.len, "resolved kind count: expected {d}, got {d}", .{ expected.kinds.len, got.kinds.len });
    for (expected.kinds, got.kinds) |want, have| {
        const want_name = if (want.is_implicit) "keyword" else want.name;
        try expect(std.mem.eql(u8, want_name, have.name), "resolved order: expected kind {s}, got {s}", .{ want_name, have.name });
        try expect(have.class == (try enumFromAtom(want.class_atom)), "kind {s}: expected class {s}, got {s}", .{ want_name, want.class_atom, @tagName(have.class) });
        try expect((have.origin == .declared) == std.mem.startsWith(u8, want.origin_atom, "Declared"), "kind {s}: expected origin {s}, got {s}", .{ want_name, want.origin_atom, @tagName(have.origin) });
        if (!want.is_implicit) {
            var exp_diag: ta.Diagnostic = .{};
            const want_node = try tp.resolvePart(a, expected.frags, try synthKindPart(a, inst, want.src), &exp_diag, want.name);
            try expect(nodesEqual(&want_node, &have.node), "kind {s}: resolved node differs from the instance fragment table", .{want_name});
        }
    }
    try expect(got.frags.len == expected.frags.len, "merged fragment count: expected {d}, got {d}", .{ expected.frags.len, got.frags.len });
    for (expected.frags) |want| {
        var found: ?tp.NamedPart = null;
        for (got.frags) |gf| {
            if (std.mem.eql(u8, gf.name, want.name)) found = gf;
        }
        const have = found orelse return expect(false, "merged table lacks fragment {s}", .{want.name});
        try expect(partsEqual(want.part, have.part), "fragment {s}: merged body differs", .{want.name});
    }
}

fn replayTokenVocab(a: std.mem.Allocator, inst: alloy.Instance) !void {
    return replayTokenVocabCommon(a, inst, false);
}

fn replayTokenVocabCycle(a: std.mem.Allocator, inst: alloy.Instance) !void {
    return replayTokenVocabCommon(a, inst, true);
}

fn rankOf(expected: TVExpected, inst: alloy.Instance, rkind_atom: []const u8) !u16 {
    // A candidate's kind may sit outside the resolved list (the model
    // quantifies over all candidates); its `pos` is its order index.
    const kind_pos = try alloy.intVal(inst, rkind_atom, "pos");
    _ = expected;
    return @intCast(kind_pos);
}

fn replayTokenVocabWinner(a: std.mem.Allocator, inst: alloy.Instance, first_skolem: []const u8, longest_skolem: []const u8) !void {
    try replayTokenVocab(a, inst);
    const expected = try tvExpected(a, inst);
    const first_cand = try alloy.skolem(inst, first_skolem);
    const longest_cand = try alloy.skolem(inst, longest_skolem);
    const first_ck = try alloy.one(inst, first_cand, "ck");
    const longest_ck = try alloy.one(inst, longest_cand, "ck");
    const cands = [_]rec.Candidate{
        .{ .kind_index = try rankOf(expected, inst, first_ck), .len = @intCast(try alloy.intVal(inst, first_cand, "clen")) },
        .{ .kind_index = try rankOf(expected, inst, longest_ck), .len = @intCast(try alloy.intVal(inst, longest_cand, "clen")) },
    };
    const first_winner = rec.choose(.first, &cands) orelse return expect(false, "Chooser(.first) returned no winner", .{});
    const longest_winner = rec.choose(.longest, &cands) orelse return expect(false, "Chooser(.longest) returned no winner", .{});
    try expect(first_winner == cands[0].kind_index, "Chooser(.first): expected kind index {d}, got {d}", .{ cands[0].kind_index, first_winner });
    try expect(longest_winner == cands[1].kind_index, "Chooser(.longest): expected kind index {d}, got {d}", .{ cands[1].kind_index, longest_winner });
}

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
        .tv_resolve => try replayTokenVocab(arena, inst),
        .tv_longest => try replayTokenVocabWinner(arena, inst, "a", "b"),
        .tv_implicit => try replayTokenVocabWinner(arena, inst, "cImp", "cOther"),
        .tv_cycle => try replayTokenVocabCycle(arena, inst),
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
    for ([_][]const u8{ "intervals", "token_vocab" }) |model| {
        var wanted: usize = 0;
        for (cases) |case| {
            if (std.mem.eql(u8, case.model, model)) wanted += 1;
        }
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ instances_dir, model });
        var dir = std.Io.Dir.cwd().openDir(std.testing.io, path, .{ .iterate = true }) catch |err| {
            std.debug.print("{s}: {s}\n", .{ @errorName(err), path });
            return err;
        };
        defer dir.close(std.testing.io);
        var seen: usize = 0;
        var it = dir.iterate();
        entries: while (try it.next(std.testing.io)) |entry| {
            if (entry.kind != .file) continue :entries;
            var known = false;
            match: for (cases) |case| {
                if (!std.mem.eql(u8, case.model, model)) continue :match;
                const file = try std.fmt.allocPrint(a, "{s}.json", .{case.name});
                if (std.mem.eql(u8, file, entry.name)) known = true;
            }
            try expect(known, "{s}/{s} has no replay case", .{ model, entry.name });
            seen += 1;
        }
        try expect(seen == wanted, "{s}: {d} instance files, {d} replay cases", .{ model, seen, wanted });
    }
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
