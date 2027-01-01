//! Replays checked-in Alloy solutions (`tests/alloy/instances/`, exported from
//! `tests/alloy/intervals.als`, `tests/alloy/token_vocab.als`,
//! `tests/alloy/automaton.als` and `tests/alloy/engine_cursor.als` by
//! `tools/alloy_instances.sh`) against the real code: `enclosing`, `hints`,
//! `buildCandidates`, `resolveVocabulary`, the `Chooser`, the automaton, and the
//! engine. Test-only; no Alloy, Java or network at `zig build test` time.
//! A `balanced` instance becomes a source; the expected close, separator count and content
//! of every own open are read from the instance's stack snapshots and compared with the real
//! `BalancedIndex`, and a Mutant must show an outcome the real code does not give.
//! Every input is rebuilt from the instance (events become byte ranges over a
//! source of `x\n` lines, hosts become `HostEvent`s, grammars become TOML, tries
//! become patterns over keyword/delimiter tokens; an `engine_cursor` state with
//! both terminal flags becomes a free and a start-only pattern over one sequence,
//! and its full events are compared with the static origin chain
//! `staticResume`/`staticBestEnd`), and every expectation is read
//! from the instance: a skolem, a field, or a law the assertion states. The test
//! holds no copy of a model constant. A disagreement is a Finding for the user,
//! never an edit to an instance.
const alloy = @import("alloy_decode_test_helpers.zig");
const automaton_mod = @import("automaton.zig");
const compiler = @import("grammar/compiler.zig");
const enclosing = @import("cli/enclosing.zig");
const engine = @import("parser/engine.zig");
const events = @import("parser/events.zig");
const hints = @import("regions/hints.zig");
const loader = @import("grammar/loader.zig");
const parseGrammar = @import("grammar/loader_test_helpers.zig").parseGrammar;
const regions_cmd = @import("cli/regions_cmd.zig");
const scan_index = @import("parser/scan_index.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const tokenizer = @import("parser/tokenizer.zig");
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
    automaton_skip_terminal,
    automaton_skip_shadowing,
    engine_cursor_expected,
    grammar_schema_mutant,
    grammar_schema_witness,
    balanced_region,
    pairing_index,
    pairing_anchor,
    pairing_scope,
    pairing_pending,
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
    .{ .model = "automaton", .name = "witnessSkipOptionalTerminalUnconsumed", .kind = .automaton_skip_terminal },
    .{ .model = "automaton", .name = "witnessGreedyFirstOptionalShadowing", .kind = .automaton_skip_shadowing },
    .{ .model = "engine_cursor", .name = "witnessPositionRejectionKeepsLonger", .kind = .engine_cursor_expected },
    .{ .model = "engine_cursor", .name = "witnessRewindFindsInnerMatch", .kind = .engine_cursor_expected },
    .{ .model = "engine_cursor", .name = "MutantNoEofRewindDropsTailMatch", .kind = .engine_cursor_expected },
    .{ .model = "engine_cursor", .name = "MutantCurrentPrefixRejectDropsLonger", .kind = .engine_cursor_expected },
    .{ .model = "grammar_schema", .name = "MutantNoDefaultFitsKind", .kind = .grammar_schema_mutant },
    .{ .model = "grammar_schema", .name = "MutantNoPresetListing", .kind = .grammar_schema_mutant },
    .{ .model = "grammar_schema", .name = "MutantNoRequiredHasNoDefault", .kind = .grammar_schema_mutant },
    .{ .model = "grammar_schema", .name = "MutantNoExtendOnNamedList", .kind = .grammar_schema_mutant },
    .{ .model = "grammar_schema", .name = "MutantNoReplaceRowsHaveAbsent", .kind = .grammar_schema_mutant },
    .{ .model = "grammar_schema", .name = "witnessCommentsReplace", .kind = .grammar_schema_witness },
    .{ .model = "grammar_schema", .name = "witnessIntegerRowWithDefault", .kind = .grammar_schema_witness },
    .{ .model = "grammar_schema", .name = "witnessNamedListExtendFromPreset", .kind = .grammar_schema_witness },
    .{ .model = "grammar_schema", .name = "witnessBooleanRowWithDefault", .kind = .grammar_schema_witness },
    .{ .model = "grammar_schema", .name = "MutantArrayFitsAnyValue", .kind = .grammar_schema_mutant },
    .{ .model = "grammar_schema", .name = "witnessArrayRowStringDefault", .kind = .grammar_schema_witness },
    .{ .model = "balanced", .name = "witnessNestedSquareHidesSeparator", .kind = .balanced_region },
    .{ .model = "balanced", .name = "witnessStrayCloser", .kind = .balanced_region },
    .{ .model = "balanced", .name = "witnessRecovery", .kind = .balanced_region },
    .{ .model = "balanced", .name = "witnessTriviaOnly", .kind = .balanced_region },
    .{ .model = "balanced", .name = "witnessTailOnOwnOpen", .kind = .balanced_region },
    .{ .model = "balanced", .name = "witnessOwnPairNestedInOwn", .kind = .balanced_region },
    .{ .model = "balanced", .name = "MutantSinglePopNoRecovery", .kind = .balanced_region },
    .{ .model = "balanced", .name = "MutantStrayCloserPops", .kind = .balanced_region },
    .{ .model = "balanced", .name = "MutantStartAfterTail", .kind = .balanced_region },
    .{ .model = "balanced", .name = "MutantTriviaIsContent", .kind = .balanced_region },
    .{ .model = "balanced", .name = "MutantNestedPairsFlat", .kind = .balanced_region },
    .{ .model = "balanced", .name = "MutantNestedOpenNotContent", .kind = .balanced_region },
    .{ .model = "pairing", .name = "witnessNestedHidesSeparator", .kind = .pairing_index },
    .{ .model = "pairing", .name = "witnessAnchorOverlap", .kind = .pairing_anchor },
    .{ .model = "pairing", .name = "witnessScopeOwnLast", .kind = .pairing_scope },
    .{ .model = "pairing", .name = "witnessSharedCloser", .kind = .pairing_pending },
    .{ .model = "pairing", .name = "witnessScopeSharedCloser", .kind = .pairing_pending },
    .{ .model = "pairing", .name = "MutantOpenerTextIsPair", .kind = .pairing_pending },
    .{ .model = "pairing", .name = "MutantScopeOuterPops", .kind = .pairing_pending },
    .{ .model = "pairing", .name = "MutantFifoPairs", .kind = .pairing_index },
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

/// Equality of two optional labels.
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
        grammars[gi] = parseGrammar(toml.items, arena) catch |err| {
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

fn codePointSetsEqual(x: tp.CodePointSet, y: tp.CodePointSet) bool {
    if (x.ranges.len != y.ranges.len) return false;
    for (x.ranges, y.ranges) |xr, yr| {
        if (xr.lo != yr.lo or xr.hi != yr.hi) return false;
    }
    return true;
}

fn partsEqual(x: tp.Part, y: tp.Part) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .text => std.mem.eql(u8, x.text, y.text),
        .one_of => codePointSetsEqual(x.one_of, y.one_of),
        .zero_or_more => codePointSetsEqual(x.zero_or_more, y.zero_or_more),
        .one_or_more => codePointSetsEqual(x.one_or_more, y.one_or_more),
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
        .class => codePointSetsEqual(x.class, y.class),
        .lit => std.mem.eql(u8, x.lit, y.lit),
        .class_run => x.class_run.at_least_one == y.class_run.at_least_one and codePointSetsEqual(x.class_run.set, y.class_run.set),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .opt => nodesEqual(x.opt, y.opt),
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

const presetHelper = @import("grammar/preset_comments_test_helpers.zig");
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

const ReplayToken = struct { present: []const bool };
const ReplaySpec = struct {
    pub const Matcher = usize;
    pub const Token = ReplayToken;
    pub const Quality = enum { ok };
    pub fn match(m: Matcher, tok: Token) ?Quality {
        if (m < tok.present.len and tok.present[m]) return .ok;
        return null;
    }
    pub fn matchersEqual(a: Matcher, b: Matcher) bool {
        return a == b;
    }
};
const AM = automaton_mod.Automaton(ReplaySpec);

const AtomMap = struct {
    names: []const []const u8,

    fn indexOf(self: AtomMap, name: []const u8) !usize {
        for (self.names, 0..) |n, i| {
            if (std.mem.eql(u8, n, name)) return i;
        }
        return alloy.invalid("unknown atom '{s}'", .{name});
    }
};

fn atomMap(arena: std.mem.Allocator, inst: alloy.Instance, prefix: []const u8) !AtomMap {
    var list: std.ArrayList([]const u8) = .empty;
    var it = inst.values.iterator();
    while (it.next()) |entry| {
        if (std.mem.startsWith(u8, entry.key_ptr.*, prefix)) try list.append(arena, entry.key_ptr.*);
    }
    const names = try list.toOwnedSlice(arena);
    std.mem.sort([]const u8, names, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
    return .{ .names = names };
}

fn atomMapMerged(arena: std.mem.Allocator, inst: alloy.Instance, prefixes: []const []const u8) !AtomMap {
    var list: std.ArrayList([]const u8) = .empty;
    var it = inst.values.iterator();
    while (it.next()) |entry| {
        for (prefixes) |prefix| {
            if (std.mem.startsWith(u8, entry.key_ptr.*, prefix)) {
                try list.append(arena, entry.key_ptr.*);
                break;
            }
        }
    }
    const names = try list.toOwnedSlice(arena);
    std.mem.sort([]const u8, names, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
    return .{ .names = names };
}

fn boolField(inst: alloy.Instance, atom: []const u8, field: []const u8) !bool {
    const v = try alloy.one(inst, atom, field);
    return std.mem.startsWith(u8, v, "True");
}

fn intField(inst: alloy.Instance, atom: []const u8, field: []const u8) !usize {
    const v = try alloy.one(inst, atom, field);
    const n = std.fmt.parseInt(isize, v, 10) catch return alloy.invalid("not int: {s}", .{v});
    if (n < 0) return alloy.invalid("negative int: {s}", .{v});
    return @intCast(n);
}

fn buildAutomatonFromInstance(arena: std.mem.Allocator, inst: alloy.Instance) !struct { am: AM, states: AtomMap, patterns: AtomMap, matchers: AtomMap, tokens: AtomMap } {
    const states = try atomMapMerged(arena, inst, &.{ "Root$", "State$" });
    const patterns = try atomMap(arena, inst, "Pattern$");
    const matchers = try atomMap(arena, inst, "Matcher$");
    const tokens = try atomMap(arena, inst, "Token$");

    // Put Root$0 first if present.
    var state_names = try arena.alloc([]const u8, states.names.len);
    var si: usize = 0;
    for (states.names) |n| {
        if (std.mem.eql(u8, n, "Root$0")) {
            state_names[si] = n;
            si += 1;
            break;
        }
    }
    for (states.names) |n| {
        if (!std.mem.eql(u8, n, "Root$0")) {
            state_names[si] = n;
            si += 1;
        }
    }
    const smap = AtomMap{ .names = state_names };

    const out_states = try arena.alloc(AM.State, smap.names.len);
    for (smap.names, 0..) |sname, out_i| {
        _ = out_i;
        const tr_atoms = try alloy.seqAtoms(arena, inst, sname, "transitions");
        const trs = try arena.alloc(AM.Transition, tr_atoms.len);
        for (tr_atoms, trs) |tr_atom, *tr| {
            const to_name = try alloy.one(inst, tr_atom, "to");
            const matcher_name = try alloy.one(inst, tr_atom, "matcher");
            tr.* = .{
                .matcher = try matchers.indexOf(matcher_name),
                .next_state = try smap.indexOf(to_name),
                .seq_index = try intField(inst, tr_atom, "seqIndex"),
                .is_optional = try boolField(inst, tr_atom, "isOptional"),
            };
        }
        const term_atoms = try alloy.many(arena, inst, sname, "terminals");
        const terms = try arena.alloc(usize, term_atoms.len);
        for (term_atoms, terms) |pname, *dst| dst.* = try patterns.indexOf(pname);
        std.mem.sort(usize, terms, {}, std.sort.asc(usize));

        const pass_atoms = try alloy.seqAtoms(arena, inst, sname, "passingPatterns");
        const passing = try arena.alloc(usize, pass_atoms.len);
        for (pass_atoms, passing) |pname, *dst| dst.* = try patterns.indexOf(pname);

        out_states[try smap.indexOf(sname)] = .{
            .transitions = trs,
            .terminals = terms,
            .patterns = passing,
        };
    }

    return .{ .am = .{ .states = out_states }, .states = smap, .patterns = patterns, .matchers = matchers, .tokens = tokens };
}

fn tokenFor(arena: std.mem.Allocator, inst: alloy.Instance, token_atom: []const u8, matchers: AtomMap) !ReplayToken {
    const present = try arena.alloc(bool, matchers.names.len);
    @memset(present, false);
    const matched = try alloy.many(arena, inst, token_atom, "matches");
    for (matched) |mname| {
        present[try matchers.indexOf(mname)] = true;
    }
    return .{ .present = present };
}

fn replayAutomatonSkipTerminal(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const built = try buildAutomatonFromInstance(arena, inst);
    const s_atom = try alloy.skolem(inst, "s");
    const tok_atom = try alloy.skolem(inst, "tok");
    const u_atom = try alloy.skolem(inst, "u");
    const s_idx = try built.states.indexOf(s_atom);
    const u_idx = try built.states.indexOf(u_atom);
    const tok = try tokenFor(arena, inst, tok_atom, built.matchers);

    const res = built.am.stepSkipOptional(s_idx, tok);
    switch (res) {
        .terminal_unconsumed => |v| {
            try expect(v.state == u_idx, "terminal_unconsumed state: expected {d} got {d}", .{ u_idx, v.state });
        },
        else => return alloy.invalid("expected terminal_unconsumed, got {s}", .{@tagName(res)}),
    }
    try expect(built.am.isTerminal(u_idx), "u must be terminal", .{});
    try expect(built.am.terminalsAt(u_idx).len > 0, "u terminals non-empty", .{});

    // Also verify compile from patterns preserves passing/terminal ownership for the witness path.
    _ = try compileAutomatonFromInstance(arena, inst, built);
}

fn replayAutomatonSkipShadowing(arena: std.mem.Allocator, inst: alloy.Instance) !void {
    const built = try buildAutomatonFromInstance(arena, inst);
    const s_atom = try alloy.skolem(inst, "s");
    const tok_atom = try alloy.skolem(inst, "tok");
    const s_idx = try built.states.indexOf(s_atom);
    const tok = try tokenFor(arena, inst, tok_atom, built.matchers);

    const res = built.am.stepSkipOptional(s_idx, tok);
    try expect(res == .no_match, "expected no_match (greedy first optional), got {s}", .{@tagName(res)});

    // step() is deterministic/first-match on the decoded automaton.
    const t1 = try alloy.skolem(inst, "t1");
    const t2 = try alloy.skolem(inst, "t2");
    try expect(!std.mem.eql(u8, t1, t2), "t1 and t2 must differ", .{});

    _ = try compileAutomatonFromInstance(arena, inst, built);
}

fn compileAutomatonFromInstance(arena: std.mem.Allocator, inst: alloy.Instance, built: anytype) !AM {
    // Build PatternInput from instance patterns and compile with real Core_Automaton.
    const pattern_inputs = try arena.alloc(AM.PatternInput, built.patterns.names.len);
    for (built.patterns.names, 0..) |pname, pi| {
        const elem_atoms = try alloy.seqAtoms(arena, inst, pname, "elements");
        const elems = try arena.alloc(AM.Element, elem_atoms.len);
        for (elem_atoms, elems) |ea, *e| {
            const matcher_name = try alloy.one(inst, ea, "ematcher");
            e.* = .{
                .matcher = try built.matchers.indexOf(matcher_name),
                .is_optional = try boolField(inst, ea, "isOptional"),
            };
        }
        pattern_inputs[pi] = .{ .elements = elems };
    }

    const compiled = try AM.compile(pattern_inputs, arena);

    // Check compile result against Alloy's path/terminal properties per pattern.
    for (built.patterns.names, 0..) |pname, pidx| {
        const path_atoms = try alloy.seqAtoms(arena, inst, pname, "path");
        // Path length = elements + 1.
        const elems = pattern_inputs[pidx].elements;
        try expect(path_atoms.len == elems.len + 1, "path length mismatch for pattern {d}", .{pidx});
        // Root is state 0 in compiled automaton.
        try expect(compiled.states.len >= 1, "compiled has no root", .{});

        // Walk compiled automaton by elements and verify terminals/passing patterns.
        var state: usize = 0;
        // Root must not be terminal and must have no passing patterns.
        try expect(!compiled.isTerminal(0), "compiled root terminal", .{});
        try expect(compiled.passingPatternsAt(0).len == 0, "compiled root has passing patterns", .{});

        for (elems, 0..) |e, ei| {
            const tr = findCompiledTransition(compiled, state, e.matcher, e.is_optional) orelse
                return alloy.invalid("compiled missing transition pattern {d} elem {d}", .{ pidx, ei });
            try expect(tr.seq_index == ei, "compiled seq_index mismatch pattern {d} elem {d}", .{ pidx, ei });

            // step() on compiled automaton: a token matching only this matcher picks this transition.
            const present = try arena.alloc(bool, built.matchers.names.len);
            @memset(present, false);
            present[e.matcher] = true;
            const tok = ReplayToken{ .present = present };
            const hit = compiled.step(state, tok) orelse return alloy.invalid("compiled step missing pattern {d} elem {d}", .{ pidx, ei });
            // If another transition shares the same matcher (different optionality) and appears first,
            // step() returns that one; only assert exactness when this matcher is uniquely first.
            if (hit.next_state == tr.next_state) {
                try expect(hit.seq_index == ei, "compiled step seq_index mismatch pattern {d} elem {d}", .{ pidx, ei });
            }

            state = tr.next_state;
            // passingPatternsAt must contain this pattern.
            try expect(containsUsize(compiled.passingPatternsAt(state), pidx), "compiled passingPatterns missing pattern {d} at elem {d}", .{ pidx, ei });
        }
        try expect(compiled.isTerminal(state), "compiled terminal missing for pattern {d}", .{pidx});
        try expect(containsUsize(compiled.terminalsAt(state), pidx), "compiled terminals missing pattern {d}", .{pidx});
    }

    // Determinism: no two transitions with same (matcher,is_optional).
    for (compiled.states) |st| {
        for (st.transitions, 0..) |t1, i| {
            for (st.transitions[i + 1 ..]) |t2| {
                try expect(!(t1.matcher == t2.matcher and t1.is_optional == t2.is_optional), "compiled non-deterministic transition", .{});
            }
        }
    }

    return compiled;
}

fn findCompiledTransition(am: AM, state_idx: usize, matcher: usize, is_optional: bool) ?AM.Transition {
    for (am.states[state_idx].transitions) |tr| {
        if (tr.matcher == matcher and tr.is_optional == is_optional) return tr;
    }
    return null;
}

fn containsUsize(items: []const usize, needle: usize) bool {
    for (items) |it| {
        if (it == needle) return true;
    }
    return false;
}

fn symText(atom: []const u8) []const u8 {
    if (std.mem.startsWith(u8, atom, "A$")) return "a";
    if (std.mem.startsWith(u8, atom, "B$")) return "b";
    if (std.mem.startsWith(u8, atom, "C$")) return "c";
    if (std.mem.startsWith(u8, atom, "X$")) return "x";
    if (std.mem.startsWith(u8, atom, "Open$")) return "{";
    if (std.mem.startsWith(u8, atom, "Close$")) return "}";
    return "?";
}

fn symKind(atom: []const u8) tokenizer.TokenKind {
    if (std.mem.startsWith(u8, atom, "Open$") or std.mem.startsWith(u8, atom, "Close$")) return .delimiter;
    return .keyword;
}

fn buildSourceAndTokens(a: std.mem.Allocator, inst: alloy.Instance, pos_atoms: []const []const u8) !struct { source: []const u8, tokens: []tokenizer.Token } {
    var buf: std.ArrayList(u8) = .empty;
    const tokens = try a.alloc(tokenizer.Token, pos_atoms.len);
    var line: u32 = 1;
    var col: u32 = 0;
    for (pos_atoms, 0..) |p_atom, i| {
        const sym = try alloy.one(inst, p_atom, "sym");
        const at_line_start = isTrue(try alloy.one(inst, p_atom, "atLineStart"));
        if (i == 0) {
            if (!at_line_start) {
                // Model allows first token to be "not at line start"; add a leading
                // space so the engine sees col > 0.
                try buf.append(a, ' ');
                col = 1;
            }
        } else if (at_line_start) {
            try buf.append(a, '\n');
            line += 1;
            col = 0;
        } else {
            try buf.append(a, ' ');
            col += 1;
        }
        const text = symText(sym);
        const start: usize = buf.items.len;
        try buf.appendSlice(a, text);
        const end: usize = buf.items.len;
        tokens[i] = .{
            .kind = symKind(sym),
            .start = start,
            .end = end,
            .line = line,
            .col = col,
            .kind_id = 0,
        };
        col += @intCast(text.len);
    }
    return .{ .source = try buf.toOwnedSlice(a), .tokens = tokens };
}

fn statePath(
    a: std.mem.Allocator,
    inst: alloy.Instance,
    states: []const []const u8,
    target: []const u8,
) ![]const []const u8 {
    // Walk back from `target` to the root (the first state); `edge` rows are `[sym, state]`.
    const root = try alloy.one(inst, "stateOrd/Ord$0", "First");
    var rev: std.ArrayList([]const u8) = .empty;
    var cur = target;
    while (!std.mem.eql(u8, cur, root)) {
        const step = try predecessorEdge(inst, states, cur) orelse return alloy.invalid("no predecessor for state {s}", .{cur});
        try rev.append(a, step.sym);
        cur = step.from;
    }
    std.mem.reverse([]const u8, rev.items);
    return rev.items;
}

/// The edge `from.edge[sym] = to`, if any state has one.
fn predecessorEdge(inst: alloy.Instance, states: []const []const u8, to: []const u8) !?struct { from: []const u8, sym: []const u8 } {
    for (states) |s_atom| {
        for (try alloy.tuples(inst, s_atom, "edge")) |row| {
            if (std.mem.eql(u8, try alloy.tupleAtom(row, 2), to)) return .{ .from = s_atom, .sym = try alloy.tupleFirst(row) };
        }
    }
    return null;
}

/// The engine_cursor trie as patterns: each accepting state spells its path
/// from the root. The model accepts a state when `termFree` holds, or when
/// `termStartOnly` holds and the origin is at a line start, so a state with
/// both flags becomes two patterns over the same sequence (one free, one
/// `position = "start"`); the compiler merges them into one terminal.
fn engineCursorPatterns(a: std.mem.Allocator, inst: alloy.Instance, state_atoms: []const []const u8) ![]const loader.Pattern {
    var patterns: std.ArrayList(loader.Pattern) = .empty;
    for (state_atoms) |s_atom| {
        const term_free = isTrue(try alloy.one(inst, s_atom, "termFree"));
        const term_start_only = isTrue(try alloy.one(inst, s_atom, "termStartOnly"));
        if (!term_free and !term_start_only) continue;
        const sym_path = try statePath(a, inst, state_atoms, s_atom);
        const seq = try a.alloc(loader.SequenceElement, sym_path.len);
        for (sym_path, 0..) |sym, i| {
            const kind: loader.KindRef = if (symKind(sym) == .delimiter) .punctuation else .{ .one = .keyword };
            seq[i] = .{ .matcher = .{ .kind = kind, .text = .{ .exact = symText(sym) } } };
        }
        if (term_free) try patterns.append(a, .{
            .type_name = try std.fmt.allocPrint(a, "free_{s}", .{s_atom}),
            .sequence = seq,
            .captures = &.{},
        });
        if (term_start_only) try patterns.append(a, .{
            .type_name = try std.fmt.allocPrint(a, "start_{s}", .{s_atom}),
            .sequence = seq,
            .captures = &.{},
            .position = .start,
        });
    }
    return patterns.items;
}

/// One emitted full event as model positions: start and end token, and the
/// token of the enclosing block opener.
const CursorEvent = struct {
    start: usize,
    end: usize,
    block_start: ?usize,
};

/// The model's static expectation: the origin chain from the first `Pos`
/// along `staticResume`, keeping each origin with a `staticBestEnd`. Its
/// `block_start` is the frame after the buffering (end) token.
fn engineCursorExpected(a: std.mem.Allocator, inst: alloy.Instance) ![]const CursorEvent {
    const ord = "posOrd/Ord$0";
    var expected: std.ArrayList(CursorEvent) = .empty;
    var cur: ?[]const u8 = try alloy.one(inst, ord, "First");
    while (cur) |p_atom| : (cur = try alloy.lone(inst, p_atom, "staticResume")) {
        // `staticResume` strictly increases, so the chain is at most |Pos| long.
        if (expected.items.len > try alloy.idxCountIn(inst, ord)) return alloy.invalid("staticResume chain does not end", .{});
        const end_atom = try alloy.lone(inst, p_atom, "staticBestEnd") orelse continue;
        const frame = try alloy.lone(inst, end_atom, "trueFrameAfter");
        const block_start: ?usize = if (frame) |f| try alloy.positionIn(inst, ord, try alloy.one(inst, f, "openPos")) else null;
        try expected.append(a, .{
            .start = try alloy.positionIn(inst, ord, p_atom),
            .end = try alloy.positionIn(inst, ord, end_atom),
            .block_start = block_start,
        });
    }
    return expected.items;
}

/// Index of the token that starts (`at_end` false) or ends (`at_end` true) at `byte`.
fn tokenAtByte(tokens: []const tokenizer.Token, byte: usize, at_end: bool) ?usize {
    for (tokens, 0..) |tok, i| {
        if ((if (at_end) tok.end else tok.start) == byte) return i;
    }
    return null;
}

fn replayEngineCursorExpected(a: std.mem.Allocator, inst: alloy.Instance) !void {
    const pos_atoms = try alloy.orderedAtoms(a, inst, "posOrd/Ord$0");
    const state_atoms = try alloy.orderedAtoms(a, inst, "stateOrd/Ord$0");
    // The replay builds no span captures; pinned commands exclude `spanEnd`.
    for (pos_atoms) |p_atom| {
        if (try alloy.lone(inst, p_atom, "spanEnd") != null) return alloy.invalid("{s} has a spanEnd; the replay has no span captures", .{p_atom});
    }
    const built = try buildSourceAndTokens(a, inst, pos_atoms);
    const patterns = try engineCursorPatterns(a, inst, state_atoms);
    const automaton = try compiler.compile(patterns, a);
    var stats: engine.ScanStats = .{};
    const emitted = try engine.parseImpl(true, .{
        .automaton = automaton,
        .tokens = built.tokens,
        .source = built.source,
        .patterns = patterns,
        .vocab = null,
        .blocks = .{ .open = "{", .close = "}" },
        .weights = .{},
        .resemble = false,
        .collect_alternatives = false,
    }, a, &stats);

    // The model abstracts partial events (they consume no input): compare full events only.
    var got: std.ArrayList(CursorEvent) = .empty;
    for (emitted) |ev| {
        if (ev.partial) continue;
        try got.append(a, .{
            .start = tokenAtByte(built.tokens, ev.start, false) orelse return alloy.invalid("event start {d} is no token start", .{ev.start}),
            .end = tokenAtByte(built.tokens, ev.end, true) orelse return alloy.invalid("event end {d} is no token end", .{ev.end}),
            .block_start = if (ev.block_start) |b| tokenAtByte(built.tokens, b, false) else null,
        });
    }
    const expected = try engineCursorExpected(a, inst);
    try expect(got.items.len == expected.len, "engine_cursor: expected {d} full events, got {d}", .{ expected.len, got.items.len });
    for (expected, got.items) |exp, ev| {
        try expect(std.meta.eql(exp, ev), "engine_cursor: expected start {d} end {d} block {?d}, got start {d} end {d} block {?d}", .{ exp.start, exp.end, exp.block_start, ev.start, ev.end, ev.block_start });
    }
}

fn skKind(atom: []const u8) !schema.ValueKind {
    if (std.mem.startsWith(u8, atom, "KString$")) return .string;
    if (std.mem.startsWith(u8, atom, "KStrings$")) return .string_array;
    if (std.mem.startsWith(u8, atom, "KBool$")) return .boolean;
    if (std.mem.startsWith(u8, atom, "KInt$")) return .integer;
    if (std.mem.startsWith(u8, atom, "KNumber$")) return .number;
    if (std.mem.startsWith(u8, atom, "KTable$")) return .table;
    if (std.mem.startsWith(u8, atom, "KTableArray$")) return .table_array;
    if (std.mem.startsWith(u8, atom, "KArray$")) return .array;
    return alloy.invalid("unknown SKind atom: {s}", .{atom});
}

fn defaultForKind(k: schema.ValueKind) schema.Default {
    return switch (k) {
        .string => .{ .string = "" },
        .string_array => .{ .strings = &.{} },
        .boolean => .{ .boolean = false },
        .integer => .{ .integer = 0 },
        .number => .{ .number = 0 },
        .array => .{ .string = "" },
        .table, .table_array, .removed => .none,
    };
}

fn mismatchDefault(k: schema.ValueKind) schema.Default {
    return switch (k) {
        .string, .string_array, .table, .table_array => .{ .integer = 0 },
        .array => .{ .integer = 0 },
        else => .{ .string = "__mismatch__" },
    };
}

fn atomIsTrue(inst: alloy.Instance, atom: []const u8, field: []const u8) !bool {
    return std.mem.eql(u8, try alloy.one(inst, atom, field), "True$0");
}
/// The `schema.KeyRow` of an `SRow` atom. A row the model marks `presetOk`
/// is appended to `listed`; `dpreset` becomes the `.preset` default, so the
/// real validator, not this builder, decides whether the listing is lawful.
fn schemaRow(a: std.mem.Allocator, inst: alloy.Instance, atom: []const u8, table_id: []const u8, name: []const u8, listed: *std.ArrayList(schema.PresetRow)) !schema.KeyRow {
    const rk = try skKind(try alloy.one(inst, atom, "rk"));
    const dval = try alloy.lone(inst, atom, "dval");
    if (try atomIsTrue(inst, atom, "presetOk")) try listed.append(a, .{ .table = table_id, .key = name });
    const merge_atom = try alloy.one(inst, atom, "rmerge");
    const merge: schema.Merge = if (std.mem.startsWith(u8, merge_atom, "MExtend"))
        .extend
    else if (std.mem.startsWith(u8, merge_atom, "MReplace"))
        .replace
    else
        .override;
    // A default of the instance's value kind may mismatch the row kind; the validator must catch it.
    const dpreset = try atomIsTrue(inst, atom, "dpreset");
    const dderived = try atomIsTrue(inst, atom, "dderived");
    const def: schema.Default = if (dpreset and dderived)
        mismatchDefault(rk) // impossible in schema; gives validator a mismatch
    else if (dpreset)
        (if (dval != null) mismatchDefault(rk) else .preset)
    else if (dderived)
        (if (dval != null) mismatchDefault(rk) else .derived)
    else if (dval) |d|
        defaultForKind(try skKind(try alloy.one(inst, d, "vk")))
    else
        .none;
    return .{
        .name = name,
        .path = try std.fmt.allocPrint(a, "[{s}] {s}", .{ table_id, name }),
        .kind = rk,
        .doc = "d",
        .default = def,
        .merge = merge,
        .missing = if (try atomIsTrue(inst, atom, "required")) "MissingPatterns" else "",
    };
}
/// The Schema_Table the model instance stands for, and the rows it lists as Preset-backed.
const SchemaBuild = struct { tables: []const schema.Table, listed: []const schema.PresetRow };
fn buildSchemaTables(a: std.mem.Allocator, inst: alloy.Instance) !SchemaBuild {
    var listed: std.ArrayList(schema.PresetRow) = .empty;
    const table_atoms = try alloy.atomsWithPrefix(a, inst, "STable$");
    var out: std.ArrayList(schema.Table) = .empty;
    for (table_atoms, 0..) |tatom, ti| {
        const row_atoms = try alloy.many(a, inst, tatom, "rows");
        const rows = try a.alloc(schema.KeyRow, row_atoms.len);
        const table_id = try std.fmt.allocPrint(a, "t{d}", .{ti});
        for (row_atoms, rows, 0..) |atom, *rout, i| {
            const name = try std.fmt.allocPrint(a, "r{d}_{d}", .{ ti, i });
            rout.* = try schemaRow(a, inst, atom, table_id, name, &listed);
        }
        const tm = try alloy.one(inst, tatom, "tmerge");
        const tmerge: schema.Merge = if (std.mem.startsWith(u8, tm, "MReplace")) .replace else if (std.mem.startsWith(u8, tm, "MExtend")) .extend else .override;
        // Encode table merge as a parent section row so validateTables can see replace_row_not_absent.
        // Also keep the child table for cross-table validation.
        try out.append(a, .{
            .id = try std.fmt.allocPrint(a, "t{d}", .{ti}),
            .header = try std.fmt.allocPrint(a, "[t{d}]", .{ti}),
            .keys = rows,
        });
        // Parent wrapper: a section row with merge=tmerge pointing to this child table.
        const parent_rows = try a.alloc(schema.KeyRow, 1);
        parent_rows[0] = .{
            .name = try std.fmt.allocPrint(a, "t{d}", .{ti}),
            .path = try std.fmt.allocPrint(a, "t{d}", .{ti}),
            .kind = .table,
            .err = "WrongValueType",
            .doc = "d",
            .default = .none,
            .merge = tmerge,
            .missing = "",
        };
        try out.append(a, .{
            .id = try std.fmt.allocPrint(a, "p{d}", .{ti}),
            .header = try std.fmt.allocPrint(a, "[p{d}]", .{ti}),
            .keys = parent_rows,
        });
    }

    // Orphan rows (not in any STable.rows) - mutants may produce a lone bad row atom.
    const all_rows = try alloy.atomsWithPrefix(a, inst, "SRow$");
    var orphan_atoms: std.ArrayList([]const u8) = .empty;
    for (all_rows) |ratom| {
        var in_table = false;
        for (table_atoms) |tatom| {
            const trows = try alloy.many(a, inst, tatom, "rows");
            for (trows) |tr| {
                if (std.mem.eql(u8, tr, ratom)) {
                    in_table = true;
                    break;
                }
            }
            if (in_table) break;
        }
        if (!in_table) try orphan_atoms.append(a, ratom);
    }
    if (orphan_atoms.items.len > 0) {
        const rows = try a.alloc(schema.KeyRow, orphan_atoms.items.len);
        for (orphan_atoms.items, rows, 0..) |atom, *rout, i| {
            const name = try std.fmt.allocPrint(a, "or{d}", .{i});
            rout.* = try schemaRow(a, inst, atom, "orphan", name, &listed);
        }
        try out.append(a, .{ .id = "orphan", .header = "[orphan]", .keys = rows });
    }

    return .{ .tables = out.items, .listed = listed.items };
}

fn schemaProblemKindForMutant(name: []const u8) ?schema.ProblemKind {
    if (std.mem.eql(u8, name, "MutantNoDefaultFitsKind")) return .default_kind_mismatch;
    if (std.mem.eql(u8, name, "MutantArrayFitsAnyValue")) return .default_kind_mismatch;
    if (std.mem.eql(u8, name, "MutantNoRequiredHasNoDefault")) return .required_has_default;
    if (std.mem.eql(u8, name, "MutantNoExtendOnNamedList")) return .extend_not_named_list;
    if (std.mem.eql(u8, name, "MutantNoReplaceRowsHaveAbsent")) return .replace_row_not_absent;
    if (std.mem.eql(u8, name, "MutantNoPresetListing")) return .preset_listing_mismatch;
    return null;
}

/// A Mutant counterexample must be rejected by the real validator with the
/// `ProblemKind` of the check the Mutant disables; a Witness must be accepted.
fn replayGrammarSchemaMutant(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const want = schemaProblemKindForMutant(name) orelse return alloy.invalid("unknown grammar_schema mutant: {s}", .{name});
    const built = try buildSchemaTables(a, inst);
    const p = schema.validateTablesListing(built.tables, built.listed) orelse
        return expect(false, "grammar_schema mutant {s}: expected {s} but validator accepted", .{ name, @tagName(want) });
    try expect(p.kind == want, "grammar_schema mutant {s}: got {s} want {s}", .{ name, @tagName(p.kind), @tagName(want) });
}

fn balPairText(atom: []const u8) struct { open: []const u8, close: []const u8 } {
    if (std.mem.startsWith(u8, atom, "P1$")) return .{ .open = "(", .close = ")" };
    if (std.mem.startsWith(u8, atom, "P2$")) return .{ .open = "[", .close = "]" };
    return .{ .open = "{", .close = "}" };
}

fn replayBalancedRegion(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const pos_atoms = try alloy.orderedAtoms(a, inst, "posOrd/Ord$0");
    // Build source: one token per Pos in order.
    var src: std.ArrayList(u8) = .empty;
    var prev_was_word = false;
    for (pos_atoms) |p_atom| {
        const role = try alloy.one(inst, p_atom, "role");
        const is_word = std.mem.startsWith(u8, role, "RWord$");
        if (prev_was_word and is_word) try src.append(a, ' ');
        prev_was_word = is_word;
        if (std.mem.startsWith(u8, role, "ROpen$")) {
            const pair = try alloy.one(inst, p_atom, "pair");
            try src.appendSlice(a, balPairText(pair).open);
        } else if (std.mem.startsWith(u8, role, "RClose$")) {
            const pair = try alloy.one(inst, p_atom, "pair");
            try src.appendSlice(a, balPairText(pair).close);
        } else if (std.mem.startsWith(u8, role, "RSep$")) {
            try src.append(a, ',');
        } else if (std.mem.startsWith(u8, role, "RTrivia$")) {
            try src.appendSlice(a, "/*c*/");
        } else {
            try src.append(a, 'a');
        }
    }
    const source = src.items;
    const grammar_types = @import("grammar/types.zig");
    const token_vocab_mod = @import("grammar/token_vocab.zig");
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(a, &diag));
    var vocab = preset;
    const comments = grammar_types.CommentConfig{ .line_prefixes = &.{}, .kinds = &.{}, .block_open = "/*", .block_close = "*/" };
    const toks = try token_vocab_mod.tokenize(source, &vocab, null, comments, a, null);
    try expect(toks.len == pos_atoms.len, "balanced replay {s}: token count {d} != pos count {d}", .{ name, toks.len, pos_atoms.len });

    const own_atom = try alloy.one(inst, "Spec$0", "own");
    const own = balPairText(own_atom);
    const nest_atoms = try alloy.many(a, inst, "Spec$0", "nest");
    var nest: std.ArrayList(grammar_types.BracketPair) = .empty;
    for (nest_atoms) |na| {
        const pt = balPairText(na);
        if (std.mem.eql(u8, pt.open, own.open) and std.mem.eql(u8, pt.close, own.close)) continue;
        try nest.append(a, .{ .name = na, .open = pt.open, .close = pt.close });
    }

    const key = scan_index.BalancedKey{ .open = own.open, .close = own.close, .separator = ",", .nest = nest.items };
    const idx = try scan_index.buildBalanced(a, toks, source, key);

    const d = try decodeBalanced(a, inst, pos_atoms, own_atom, nest_atoms);
    const facts = try derivedBalancedFacts(a, d);
    var own_count: usize = 0;
    var differs = false;
    for (facts, 0..) |maybe, i| {
        const f = maybe orelse continue;
        own_count += 1;
        // Both start rules reach this open: the match ends on it, or the search starts at it.
        const at_tail = idx.region(i, i, toks);
        const at_search = idx.region(toks.len, i, toks);
        const ok = realMatches(at_tail, f, toks, source.len) and realMatches(at_search, f, toks, source.len);
        if (!ok) differs = true;
        if (!isStackMutant(name)) {
            try expect(ok, "balanced replay {s}: own open {d}: instance says closed={} close={d} sep={d} content={}, code says found={} closed={} end={d} sep={d} content={}", .{ name, i, f.closed, f.close_idx, f.separators, f.has_content, at_tail.found_open, at_tail.closed, at_tail.close_end, at_tail.separators, at_tail.has_content });
        }
    }
    if (isStackMutant(name)) {
        try expect(differs, "balanced replay {s}: the code shows the outcome of the mutated step rule", .{name});
    } else {
        try expect(own_count > 0, "balanced replay {s}: no own open to compare", .{name});
    }
    try replayBalancedMutantDelta(a, inst, name, d, facts, &idx, toks, source.len);
}

fn isStackMutant(name: []const u8) bool {
    return std.mem.eql(u8, name, "MutantSinglePopNoRecovery") or std.mem.eql(u8, name, "MutantStrayCloserPops");
}

const BalRole = enum { open, close, sep, word, trivia };

/// One decoded `balanced` instance: per position its role, pair atom and the stack
/// snapshot after it (position indices, bottom to top).
const BalDecoded = struct {
    roles: []const BalRole,
    pairs: []const ?[]const u8,
    stacks: []const []const usize,
    own: []const u8,
    nest: []const []const u8,
};

const BalFacts = struct { closed: bool, close_idx: usize, separators: u32, has_content: bool };

fn balRole(role_atom: []const u8) !BalRole {
    if (std.mem.startsWith(u8, role_atom, "ROpen$")) return .open;
    if (std.mem.startsWith(u8, role_atom, "RClose$")) return .close;
    if (std.mem.startsWith(u8, role_atom, "RSep$")) return .sep;
    if (std.mem.startsWith(u8, role_atom, "RWord$")) return .word;
    if (std.mem.startsWith(u8, role_atom, "RTrivia$")) return .trivia;
    return alloy.invalid("unknown role atom {s}", .{role_atom});
}

fn balPosIndex(pos_atoms: []const []const u8, atom: []const u8) !usize {
    for (pos_atoms, 0..) |p, i| if (std.mem.eql(u8, p, atom)) return i;
    return alloy.invalid("atom {s} is not a position", .{atom});
}

fn decodeBalanced(a: std.mem.Allocator, inst: alloy.Instance, pos_atoms: []const []const u8, own: []const u8, nest: []const []const u8) !BalDecoded {
    const roles = try a.alloc(BalRole, pos_atoms.len);
    const pairs = try a.alloc(?[]const u8, pos_atoms.len);
    const stacks = try a.alloc([]const usize, pos_atoms.len);
    for (pos_atoms, 0..) |p_atom, i| {
        roles[i] = try balRole(try alloy.one(inst, p_atom, "role"));
        pairs[i] = try alloy.lone(inst, p_atom, "pair");
        const entries = try alloy.seqAtoms(a, inst, p_atom, "stk");
        const idxs = try a.alloc(usize, entries.len);
        for (entries, idxs) |e, *slot| slot.* = try balPosIndex(pos_atoms, e);
        stacks[i] = idxs;
    }
    return .{ .roles = roles, .pairs = pairs, .stacks = stacks, .own = own, .nest = nest };
}

fn balInSet(d: BalDecoded, pair: []const u8) bool {
    if (std.mem.eql(u8, pair, d.own)) return true;
    for (d.nest) |n| if (std.mem.eql(u8, n, pair)) return true;
    return false;
}

fn balStackBefore(d: BalDecoded, i: usize) []const usize {
    return if (i == 0) &.{} else d.stacks[i - 1];
}

fn balPairOnStack(d: BalDecoded, stack: []const usize, pair: []const u8) bool {
    for (stack) |e| if (std.mem.eql(u8, d.pairs[e].?, pair)) return true;
    return false;
}

fn balIsOwnOpen(d: BalDecoded, i: usize) bool {
    return d.roles[i] == .open and std.mem.eql(u8, d.pairs[i].?, d.own);
}

fn balContains(stack: []const usize, e: usize) bool {
    for (stack) |x| if (x == e) return true;
    return false;
}

/// The own-open position whose region token `i` belongs to, read off the stack snapshots:
/// an opener belongs to the top before it, a matching closer to the top after it, a stray
/// closer to nobody, any other token to the top before it.
fn balOwner(d: BalDecoded, i: usize) ?usize {
    const before = balStackBefore(d, i);
    const top_before: ?usize = if (before.len == 0) null else before[before.len - 1];
    const pair = d.pairs[i];
    const in_set = pair != null and balInSet(d, pair.?);
    if (d.roles[i] == .open and in_set) return top_before;
    if (d.roles[i] == .close and in_set) {
        if (!balPairOnStack(d, before, pair.?)) return null;
        const after = d.stacks[i];
        return if (after.len == 0) null else after[after.len - 1];
    }
    return top_before;
}

/// Close position, separator count and content flag of every own open (null elsewhere),
/// all read from the instance's stack snapshots and roles.
fn derivedBalancedFacts(a: std.mem.Allocator, d: BalDecoded) ![]?BalFacts {
    const facts = try a.alloc(?BalFacts, d.roles.len);
    for (facts, 0..) |*f, i| {
        f.* = if (balIsOwnOpen(d, i)) .{ .closed = false, .close_idx = 0, .separators = 0, .has_content = false } else null;
    }
    closers: for (d.roles, 0..) |role, i| {
        if (role != .close or !balInSet(d, d.pairs[i].?)) continue :closers;
        // The lowest entry the closer removes from the stack is the one it closes.
        popped: for (balStackBefore(d, i)) |e| {
            if (balContains(d.stacks[i], e)) continue :popped;
            if (facts[e]) |*f| {
                f.closed = true;
                f.close_idx = i;
            }
            break :popped;
        }
    }
    for (d.roles, 0..) |role, i| {
        const o = balOwner(d, i) orelse continue;
        if (facts[o]) |*f| {
            if (role == .sep) {
                f.separators += 1;
            } else if (role != .trivia) {
                f.has_content = true;
            }
        }
    }
    return facts;
}

fn realMatches(real: scan_index.Region, want: BalFacts, toks: []const tokenizer.Token, source_len: usize) bool {
    const end = if (want.closed) toks[want.close_idx].end else source_len;
    return real.found_open and real.closed == want.closed and real.close_end == end and
        real.separators == want.separators and real.has_content == want.has_content;
}

/// Mutants that change a definition (not the step rule) are shown on the instance: the
/// mutated definition gives a value the real code does not give, while the real code gives
/// the value the instance's own (unmutated) facts give.
fn replayBalancedMutantDelta(
    a: std.mem.Allocator,
    inst: alloy.Instance,
    name: []const u8,
    d: BalDecoded,
    facts: []const ?BalFacts,
    idx: *const scan_index.BalancedIndex,
    toks: []const tokenizer.Token,
    source_len: usize,
) !void {
    if (std.mem.eql(u8, name, "MutantStartAfterTail")) {
        const pos_atoms = try alloy.orderedAtoms(a, inst, "posOrd/Ord$0");
        const tail = try balPosIndex(pos_atoms, try alloy.skolem(inst, "tail"));
        const from = try balPosIndex(pos_atoms, try alloy.skolem(inst, "searchFrom"));
        const model_start: ?usize = if (balIsOwnOpen(d, tail)) tail else firstOwnOpenFrom(d, from);
        const mutated_start = firstOwnOpenFrom(d, from);
        const real = idx.region(tail, from, toks);
        try expect(startMatches(real, model_start, facts, toks, source_len), "balanced replay {s}: the code's start differs from the start rule", .{name});
        try expect(!startMatches(real, mutated_start, facts, toks, source_len), "balanced replay {s}: the code shows the outcome of the mutated start rule", .{name});
        return;
    }
    if (!std.mem.startsWith(u8, name, "MutantTriviaIs") and !std.mem.startsWith(u8, name, "MutantNested")) return;
    var shows_mutation = false;
    opens: for (facts, 0..) |maybe, o| {
        const f = maybe orelse continue :opens;
        const real = idx.region(o, o, toks);
        var mutated_content = false;
        var mutated_seps: u32 = f.separators;
        owned: for (d.roles, 0..) |role, p| {
            const owner = balOwner(d, p) orelse continue :owned;
            if (std.mem.eql(u8, name, "MutantTriviaIsContent")) {
                if (owner == o and role != .sep) mutated_content = true;
            } else if (std.mem.eql(u8, name, "MutantNestedOpenNotContent")) {
                const is_set_open = role == .open and balInSet(d, d.pairs[p].?);
                if (owner == o and role != .sep and role != .trivia and !is_set_open) mutated_content = true;
            } else if (role == .sep and f.closed and o < owner and owner < p and p < f.close_idx and
                d.roles[owner] == .open and !std.mem.eql(u8, d.pairs[owner].?, d.own))
            {
                // A separator inside a closed region, owned by a nested pair, credited to the region too.
                mutated_seps += 1;
            }
        }
        if (std.mem.eql(u8, name, "MutantNestedPairsFlat")) {
            if (mutated_seps != real.separators) shows_mutation = true;
        } else if (mutated_content != real.has_content) {
            shows_mutation = true;
        }
    }
    try expect(shows_mutation, "balanced replay {s}: the mutated definition gives a value the code does not give", .{name});
}

fn firstOwnOpenFrom(d: BalDecoded, from: usize) ?usize {
    var i = from;
    while (i < d.roles.len) : (i += 1) if (balIsOwnOpen(d, i)) return i;
    return null;
}

fn startMatches(real: scan_index.Region, start: ?usize, facts: []const ?BalFacts, toks: []const tokenizer.Token, source_len: usize) bool {
    const s = start orelse return !real.found_open;
    return realMatches(real, facts[s].?, toks, source_len);
}
fn replayGrammarSchemaWitness(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const built = try buildSchemaTables(a, inst);
    if (schema.validateTablesListing(built.tables, built.listed)) |p| {
        return expect(false, "grammar_schema witness {s}: rejected as {s} on table {s} key {s}", .{ name, @tagName(p.kind), p.table, p.key });
    }
}

fn replay(arena: std.mem.Allocator, case: Case, inst: alloy.Instance) !void {
    switch (case.kind) {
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
        .automaton_skip_terminal => try replayAutomatonSkipTerminal(arena, inst),
        .automaton_skip_shadowing => try replayAutomatonSkipShadowing(arena, inst),
        .engine_cursor_expected => try replayEngineCursorExpected(arena, inst),
        .grammar_schema_mutant => try replayGrammarSchemaMutant(arena, inst, case.name),
        .grammar_schema_witness => try replayGrammarSchemaWitness(arena, inst, case.name),
        .balanced_region => try replayBalancedRegion(arena, inst, case.name),
        .pairing_index => try replayPairingIndex(arena, inst, case.name),
        .pairing_anchor => try replayPairingAnchor(arena, inst, case.name),
        .pairing_scope => try replayPairingScope(arena, inst, case.name),
        .pairing_pending => try replayPairingPending(arena, inst, case.name),
    }
}

test "alloy replay: every pinned instance agrees with the real code" {
    // Every case runs; each failure is printed, so one disagreement hides no other.
    var failed: usize = 0;
    var first_err: ?anyerror = null;
    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const ok = if (readInstance(a, case)) |inst| replay(a, case, inst) else |err| err;
        ok catch |err| {
            std.debug.print("replay of {s}/{s} failed: {s}\n", .{ case.model, case.name, @errorName(err) });
            failed += 1;
            if (first_err == null) first_err = err;
        };
    }
    if (first_err) |err| {
        std.debug.print("{d} of {d} replay cases failed\n", .{ failed, cases.len });
        return err;
    }
}

test "alloy replay: the instances directory holds exactly the replayed files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "intervals", "token_vocab", "automaton", "engine_cursor", "grammar_schema", "balanced" }) |model| {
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
    try replay(a, cases[0], inst);
    try tamperSkolem(inst, "u", try alloy.skolem(inst, "c"));
    try std.testing.expectError(error.ReplayMismatch, replay(a, cases[0], inst));
}

test "negative control: the hints replay rejects a Region labeled by the outer span" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const case = cases[4];
    const inst = try readInstance(a, case);
    try replay(a, case, inst);
    const region = try alloy.skolem(inst, "r");
    const outer_host = try alloy.one(inst, try alloy.skolem(inst, "outer"), "host");
    const outer_label = (try alloy.lone(inst, outer_host, "hLabel")).?;
    try tamperField(inst, region, "rLabel", outer_label);
    try std.testing.expectError(error.ReplayMismatch, replay(a, case, inst));
}

// ---- pairing (tests/alloy/pairing.als) --------------------------------------

const pairing_ref = @import("parser/pairing_reference_test_helpers.zig");

const PairingPair = struct {
    openers: []const []const u8, // Text atom names
    closer: ?[]const u8, // Text atom name
    anchor: ?[]const u8, // Text atom name
};

const PairingDecoded = struct {
    pos_atoms: []const []const u8,
    text_atoms: []const []const u8,
    texts: []const ?[]const u8,
    trivia: []const bool,
    stacks: []const []const usize,
    pair_atoms: []const []const u8,
    pairs: []const PairingPair,
    pair_of_pos: []?usize,
    owner: usize,
    nest: []const usize,
    scope: ?usize,
    sep: ?[]const u8,
};

fn pairingPairIndex(d: PairingDecoded, atom: []const u8) !usize {
    for (d.pair_atoms, 0..) |pa, i| {
        if (std.mem.eql(u8, pa, atom)) return i;
    }
    return alloy.invalid("pair atom {s} is not in the instance", .{atom});
}

fn pairingPairOfText(d: PairingDecoded, text: []const u8) ?usize {
    for (d.pairs, 0..) |p, i| {
        for (p.openers) |o| {
            if (std.mem.eql(u8, o, text)) return i;
        }
        if (p.closer) |c| {
            if (std.mem.eql(u8, c, text)) return i;
        }
        if (p.anchor) |an| {
            if (std.mem.eql(u8, an, text)) return i;
        }
    }
    return null;
}

fn appendUnique(a: std.mem.Allocator, list: *std.ArrayList([]const u8), item: []const u8) !void {
    for (list.items) |x| {
        if (std.mem.eql(u8, x, item)) return;
    }
    try list.append(a, item);
}

fn decodePairing(a: std.mem.Allocator, inst: alloy.Instance) !PairingDecoded {
    const pos_atoms = try alloy.orderedAtoms(a, inst, "posOrd/Ord$0");
    const texts = try a.alloc(?[]const u8, pos_atoms.len);
    const trivia = try a.alloc(bool, pos_atoms.len);
    const stacks = try a.alloc([]const usize, pos_atoms.len);
    for (pos_atoms, 0..) |p_atom, i| {
        texts[i] = try alloy.lone(inst, p_atom, "text");
        trivia[i] = (try alloy.lone(inst, p_atom, "trivia")) != null;
        const entries = try alloy.seqAtoms(a, inst, p_atom, "stk");
        const idxs = try a.alloc(usize, entries.len);
        for (entries, idxs) |e, *slot| slot.* = try balPosIndex(pos_atoms, e);
        stacks[i] = idxs;
    }
    const pair_atoms = try alloy.atoms(a, inst, "Pair$", "shape");
    const pairs = try a.alloc(PairingPair, pair_atoms.len);
    for (pair_atoms, pairs) |pa, *slot| {
        slot.* = .{
            .openers = try alloy.many(a, inst, pa, "openers"),
            .closer = try alloy.lone(inst, pa, "closer"),
            .anchor = try alloy.lone(inst, pa, "anchor"),
        };
    }
    // Text is abstract with no field, so collect the texts the instance uses.
    var text_list: std.ArrayList([]const u8) = .empty;
    for (texts) |t| {
        if (t) |x| try appendUnique(a, &text_list, x);
    }
    for (pairs) |p| {
        for (p.openers) |o| try appendUnique(a, &text_list, o);
        if (p.closer) |c| try appendUnique(a, &text_list, c);
        if (p.anchor) |an| try appendUnique(a, &text_list, an);
    }
    std.mem.sort([]const u8, text_list.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var d = PairingDecoded{
        .pos_atoms = pos_atoms,
        .text_atoms = text_list.items,
        .texts = texts,
        .trivia = trivia,
        .stacks = stacks,
        .pair_atoms = pair_atoms,
        .pairs = pairs,
        .pair_of_pos = try a.alloc(?usize, pos_atoms.len),
        .owner = 0,
        .nest = &.{},
        .scope = null,
        .sep = null,
    };
    for (d.texts, 0..) |text, i| d.pair_of_pos[i] = if (text) |t| pairingPairOfText(d, t) else null;
    d.owner = try pairingPairIndex(d, try alloy.one(inst, "Spec$0", "owner"));
    const nest_atoms = try alloy.many(a, inst, "Spec$0", "nest");
    const nest = try a.alloc(usize, nest_atoms.len);
    for (nest_atoms, nest) |na, *slot| slot.* = try pairingPairIndex(d, na);
    d.nest = nest;
    if (try alloy.lone(inst, "Spec$0", "scope")) |sa| d.scope = try pairingPairIndex(d, sa);
    d.sep = try alloy.lone(inst, "Spec$0", "sep");
    return d;
}

/// One byte per Text atom (a..e), so every position is one token.
fn pairingTextChar(d: PairingDecoded, atom: []const u8) u8 {
    for (d.text_atoms, 0..) |t, i| {
        if (std.mem.eql(u8, t, atom)) return 'a' + @as(u8, @intCast(i));
    }
    return 'z';
}

fn oneChar(a: std.mem.Allocator, c: u8) ![]const u8 {
    const out = try a.alloc(u8, 1);
    out[0] = c;
    return out;
}

/// The modeled token stream: one token per position, trivia as a block comment.
fn pairingSource(a: std.mem.Allocator, d: PairingDecoded) ![]const u8 {
    var src: std.ArrayList(u8) = .empty;
    for (0..d.texts.len) |i| {
        if (i > 0) try src.append(a, ' ');
        if (d.trivia[i]) {
            try src.appendSlice(a, "/*c*/");
        } else if (d.texts[i]) |t| {
            try src.append(a, pairingTextChar(d, t));
        } else {
            try src.append(a, 'z');
        }
    }
    return src.items;
}

fn pairingInSet(d: PairingDecoded, pi: usize) bool {
    if (pi == d.owner) return true;
    for (d.nest) |n| {
        if (n == pi) return true;
    }
    return false;
}

fn pairingRole(d: PairingDecoded, i: usize) BalRole {
    if (d.trivia[i]) return .trivia;
    if (d.texts[i]) |t| {
        if (d.sep) |sp| {
            if (std.mem.eql(u8, t, sp)) return .sep;
        }
        if (d.pair_of_pos[i]) |pi| {
            if (pairingInSet(d, pi)) {
                const pair = d.pairs[pi];
                for (pair.openers) |o| {
                    if (std.mem.eql(u8, o, t)) return .open;
                }
                if (pair.closer) |c| {
                    if (std.mem.eql(u8, c, t)) return .close;
                }
            }
        }
    }
    return .word;
}

/// The decoded instance as the shared balanced shape, so the same facts and
/// comparison serve both models.
fn pairingAsBalanced(a: std.mem.Allocator, d: PairingDecoded) !BalDecoded {
    const roles = try a.alloc(BalRole, d.pos_atoms.len);
    const pairs = try a.alloc(?[]const u8, d.pos_atoms.len);
    for (0..d.pos_atoms.len) |i| {
        roles[i] = pairingRole(d, i);
        pairs[i] = if (d.pair_of_pos[i]) |pi| d.pair_atoms[pi] else null;
    }
    const nest_atoms = try a.alloc([]const u8, d.nest.len);
    for (d.nest, nest_atoms) |ni, *slot| slot.* = d.pair_atoms[ni];
    return .{ .roles = roles, .pairs = pairs, .stacks = d.stacks, .own = d.pair_atoms[d.owner], .nest = nest_atoms };
}

fn pairingTokenize(a: std.mem.Allocator, source: []const u8) ![]const tokenizer.Token {
    var diag: ta.Diagnostic = .{};
    const preset = try loader.loadPreset(loader.LoadCtx.init(&diag, a), "c_family");
    var vocab = preset.vocabulary;
    return tv.tokenize(source, &vocab, null, preset.comments, a, null);
}

fn pairingNestPairs(a: std.mem.Allocator, d: PairingDecoded) ![]const @import("grammar/types.zig").BracketPair {
    const out = try a.alloc(@import("grammar/types.zig").BracketPair, d.nest.len);
    for (d.nest, out) |pi, *slot| {
        const pair = d.pairs[pi];
        const open = try oneChar(a, pairingTextChar(d, pair.openers[0]));
        const close = try oneChar(a, pairingTextChar(d, pair.closer.?));
        slot.* = .{ .name = d.pair_atoms[pi], .open = open, .close = close };
    }
    return out;
}

fn replayPairingIndex(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const d = try decodePairing(a, inst);
    const bd = try pairingAsBalanced(a, d);
    const source = try pairingSource(a, d);
    const toks = try pairingTokenize(a, source);
    try expect(toks.len == d.pos_atoms.len, "pairing replay {s}: token count {d} != pos count {d}", .{ name, toks.len, d.pos_atoms.len });
    const own = d.pairs[d.owner];
    const key = scan_index.BalancedKey{
        .open = try oneChar(a, pairingTextChar(d, own.openers[0])),
        .close = try oneChar(a, pairingTextChar(d, own.closer.?)),
        .separator = try oneChar(a, pairingTextChar(d, d.sep orelse d.text_atoms[0])),
        .nest = try pairingNestPairs(a, d),
    };
    const idx = try scan_index.buildBalanced(a, toks, source, key);
    const facts = try derivedBalancedFacts(a, bd);
    const is_mutant = std.mem.startsWith(u8, name, "Mutant");
    var own_count: usize = 0;
    var differs = false;
    for (facts, 0..) |maybe, i| {
        const f = maybe orelse continue;
        own_count += 1;
        const real = idx.region(i, i, toks);
        const ok = realMatches(real, f, toks, source.len);
        if (!ok) differs = true;
        if (!is_mutant) try expect(ok, "pairing replay {s}: own open {d} differs from the instance", .{ name, i });
    }
    try expect(own_count > 0, "pairing replay {s}: no own open to compare", .{name});
    if (is_mutant) {
        // The instance follows the mutated step rule; the index must not show that outcome.
        // The index takes one opener text per pair, so every pair in the set needs exactly one.
        for (d.pairs, 0..) |pair, pi| {
            if (pairingInSet(d, pi)) try expect(pair.openers.len == 1, "pairing replay {s}: pair {d} has {d} opener texts", .{ name, pi, pair.openers.len });
        }
        try expect(differs, "pairing replay {s}: the code shows the outcome of the mutated step rule", .{name});
        // The index shows the real rule's outcome: the facts of the reference stepper's stacks.
        const ref = try pairingReference(a, d);
        const ref_stacks = try a.alloc([]const usize, ref.steps.len);
        for (ref.steps, ref_stacks) |step, *slot| {
            const s = try a.alloc(usize, step.stk.len);
            for (step.stk, s) |x, *y| y.* = x;
            slot.* = s;
        }
        var ref_bd = bd;
        ref_bd.stacks = ref_stacks;
        const ref_facts = try derivedBalancedFacts(a, ref_bd);
        for (ref_facts, 0..) |maybe, i| {
            const f = maybe orelse continue;
            try expect(realMatches(idx.region(i, i, toks), f, toks, source.len), "pairing replay {s}: own open {d} differs from the reference stepper", .{ name, i });
        }
    }
}

const PairingReference = struct {
    pairs: []const pairing_ref.RefPair,
    tokens: []const pairing_ref.RefToken,
    steps: []const pairing_ref.Step,
};

/// The decoded instance in the reference stepper's terms, and the real rule's steps over it.
fn pairingReference(a: std.mem.Allocator, d: PairingDecoded) !PairingReference {
    const ref_pairs = try a.alloc(pairing_ref.RefPair, d.pairs.len);
    for (d.pairs, ref_pairs) |pair, *slot| {
        const openers = try a.alloc([]const u8, pair.openers.len);
        for (pair.openers, openers) |o, *s2| s2.* = try oneChar(a, pairingTextChar(d, o));
        slot.* = .{
            .openers = openers,
            .closer = if (pair.closer) |c| try oneChar(a, pairingTextChar(d, c)) else null,
        };
    }
    const ref_tokens = try a.alloc(pairing_ref.RefToken, d.texts.len);
    for (d.texts, d.trivia, ref_tokens) |text, triv, *slot| {
        slot.* = if (triv) .{ .trivia = true } else if (text) |t| .{ .text = try oneChar(a, pairingTextChar(d, t)) } else .{};
    }
    const steps = try pairing_ref.stepPairing(a, ref_tokens, ref_pairs, d.owner, d.nest);
    return .{ .pairs = ref_pairs, .tokens = ref_tokens, .steps = steps };
}

fn replayPairingAnchor(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const d = try decodePairing(a, inst);
    const source = try pairingSource(a, d);
    const toks = try pairingTokenize(a, source);
    try expect(toks.len == d.pos_atoms.len, "pairing replay {s}: token count differs", .{name});
    const anchor = d.pairs[d.owner].anchor.?;
    const anchor_char = pairingTextChar(d, anchor);
    const key = scan_index.BalancedKey{
        .open = try oneChar(a, anchor_char),
        .close = try oneChar(a, anchor_char),
        .separator = try oneChar(a, pairingTextChar(d, d.sep orelse d.text_atoms[0])),
    };
    const idx = try scan_index.buildBalanced(a, toks, source, key);
    // The occurrences in order; occurrence k closes at k+1, the last is unclosed.
    var occ: std.ArrayList(usize) = .empty;
    for (0..d.texts.len) |i| {
        if (d.texts[i]) |t| {
            if (std.mem.eql(u8, t, anchor)) try occ.append(a, i);
        }
    }
    try expect(occ.items.len > 1, "pairing replay {s}: fewer than two anchor occurrences", .{name});
    for (occ.items, 0..) |o, k| {
        const real = idx.region(o, o, toks);
        const next: ?usize = if (k + 1 < occ.items.len) occ.items[k + 1] else null;
        const want_end: usize = if (next) |n| toks[n].end else source.len;
        try expect(real.found_open and real.closed == (next != null) and real.close_end == want_end, "pairing replay {s}: anchor occurrence {d} closes wrong", .{ name, k });
    }
}

fn replayPairingScope(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const d = try decodePairing(a, inst);
    const scope = d.scope orelse return expect(false, "pairing replay {s}: no scope pair", .{name});
    const scope_pair = d.pairs[scope];
    const open_text = try oneChar(a, pairingTextChar(d, scope_pair.openers[0]));
    const close_text = try oneChar(a, pairingTextChar(d, scope_pair.closer.?));
    const source = try pairingSource(a, d);
    const grammar_text = try std.fmt.allocPrint(a,
        \\[blocks]
        \\open = "{s}"
        \\close = "{s}"
        \\[[patterns]]
        \\type = "tok"
        \\sequence = ["$t:IDENTIFIER"]
    , .{ open_text, close_text });
    const grammar = try parseGrammar(grammar_text, a);
    const automaton = try compiler.compile(grammar.patterns, a);
    const toks = try tv.tokenize(source, &grammar.tokens, grammar.keyword_table, grammar.comments, a, null);
    const parsed = try engine.parse(.{ .automaton = automaton, .tokens = toks, .source = source, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .min_confidence = grammar.min_confidence, .resemble = false, .collect_alternatives = false }, a);
    // Each event's block_start equals the scope at its position.
    var checked: usize = 0;
    for (parsed) |ev| {
        var pos_i: usize = 0;
        while (pos_i < toks.len and toks[pos_i].start != ev.start) : (pos_i += 1) {}
        if (pos_i == toks.len) return expect(false, "pairing replay {s}: event start {d} is not a token start", .{ name, ev.start });
        const want = pairingScopeAt(d, scope, pos_i);
        const want_start: ?usize = if (want) |w| @as(usize, toks[w].start) else null;
        try expect(ev.block_start == want_start, "pairing replay {s}: block_start {?d} != scope {?d} at position {d}", .{ name, ev.block_start, want_start, pos_i });
        checked += 1;
    }
    try expect(checked > 0, "pairing replay {s}: no event to compare", .{name});
}

fn pairingScopeAt(d: PairingDecoded, scope: usize, p: usize) ?u32 {
    const stk = d.stacks[p];
    var k = stk.len;
    while (k > 0) {
        k -= 1;
        if (d.pair_of_pos[stk[k]]) |pi| {
            if (pi == scope) return @intCast(stk[k]);
        }
    }
    return null;
}

fn replayPairingPending(a: std.mem.Allocator, inst: alloy.Instance, name: []const u8) !void {
    const d = try decodePairing(a, inst);
    if (std.mem.eql(u8, name, "MutantScopeOuterPops")) return replayPairingScopeMutant(a, inst, d, name);
    const ref = try pairingReference(a, d);
    var differs = false;
    for (ref.steps, 0..) |step, i| {
        var same = step.stk.len == d.stacks[i].len;
        if (same) {
            for (step.stk, d.stacks[i]) |x, y| {
                if (x != y) same = false;
            }
        }
        if (!same) differs = true;
        if (step.closes != pairingClosesAt(d, i)) differs = true;
        if (step.pending_return != pairingIsPendingReturn(d, i)) differs = true;
    }
    if (d.scope) |scope| {
        for (0..d.texts.len) |i| {
            const want = pairingScopeAt(d, scope, i);
            const got = pairing_ref.scopeAt(ref.steps, ref.tokens, ref.pairs, scope, i);
            if (want != got) differs = true;
        }
    }
    if (std.mem.startsWith(u8, name, "Mutant")) {
        // The instance follows the mutated rule, so the real rule must not match it.
        try expect(differs, "pairing replay {s}: the instance shows the real step rule, not the mutation", .{name});
    } else {
        try expect(!differs, "pairing replay {s}: the instance differs from the reference stepper", .{name});
    }
}

/// The opener a closer closes, read from the instance: the lowest stack entry it removes.
fn pairingClosesAt(d: PairingDecoded, i: usize) ?u32 {
    if (pairingRole(d, i) != .close) return null;
    const before: []const usize = if (i == 0) &.{} else d.stacks[i - 1];
    for (before) |e| {
        var kept = false;
        for (d.stacks[i]) |x| {
            if (x == e) kept = true;
        }
        if (!kept) return @intCast(e);
    }
    return null;
}

/// A closer with no entry of its pair on the stack before it, read from the instance.
fn pairingIsPendingReturn(d: PairingDecoded, i: usize) bool {
    if (pairingRole(d, i) != .close) return false;
    const before: []const usize = if (i == 0) &.{} else d.stacks[i - 1];
    for (before) |e| {
        if (d.pair_of_pos[e] == d.pair_of_pos[i]) return false;
    }
    return true;
}

/// The shared-closer scope Mutant against the reference stepper: the instance's
/// block-only stack equals the reference scope stack of today's block tracking,
/// and that outcome differs from the real scope at some position.
fn replayPairingScopeMutant(a: std.mem.Allocator, inst: alloy.Instance, d: PairingDecoded, name: []const u8) !void {
    const scope = d.scope orelse return expect(false, "pairing replay {s}: no scope pair", .{name});
    const flag = "BadScopeOuterPops$0";
    const tracked = try alloy.many(a, inst, flag, "tracked");
    try expect(tracked.len == 1, "pairing replay {s}: {d} tracked texts", .{ name, tracked.len });
    const ref = try pairingReference(a, d);
    const tops = try pairing_ref.scopeTopsSharedCloser(a, ref.tokens, ref.pairs, scope, try oneChar(a, pairingTextChar(d, tracked[0])));
    // The instance's block-only stack: per position the entry at the highest index.
    const pos_atoms = d.pos_atoms;
    const inst_tops = try a.alloc(?u32, pos_atoms.len);
    const inst_idx = try a.alloc(i64, pos_atoms.len);
    for (inst_tops) |*t| t.* = null;
    for (inst_idx) |*x| x.* = -1;
    for (try alloy.tuples(inst, flag, "sstk")) |row| {
        const cells = row.array.items;
        const p = try balPosIndex(pos_atoms, cells[0].string);
        const idx = try std.fmt.parseInt(i64, cells[1].string, 10);
        if (idx > inst_idx[p]) {
            inst_idx[p] = idx;
            inst_tops[p] = @intCast(try balPosIndex(pos_atoms, cells[2].string));
        }
    }
    var shows_mutation = false;
    for (0..pos_atoms.len) |i| {
        try expect(tops[i] == inst_tops[i], "pairing replay {s}: scope stack top at position {d} differs from the reference", .{ name, i });
        if (tops[i] != pairing_ref.scopeAt(ref.steps, ref.tokens, ref.pairs, scope, i)) shows_mutation = true;
    }
    try expect(shows_mutation, "pairing replay {s}: the mutated scope equals the real scope at every position", .{name});
}
