//! `lasp regions`: run every grammar over one source, then hand plain arrays to
//! `src/regions/`. This is the only place that knows grammars, weights and the
//! CLI; the region model itself is pure.

const cli = @import("args.zig");
const diagnostics = @import("diagnostics.zig");
const events = @import("../parser/events.zig");
const grammar_set = @import("grammar_set.zig");
const loader = @import("../grammar/loader.zig");
const pipeline = @import("pipeline.zig");
const regions_hints = @import("../regions/hints.zig");
const regions_outcome = @import("../regions/outcome.zig");
const regions_output = @import("../regions/output.zig");
const regions_types = @import("../regions/types.zig");
const shape = @import("../evidence/shape.zig");
const source_reader = @import("source.zig");
const specificity = @import("../evidence/specificity.zig");
const std = @import("std");
const tokenizer = @import("../parser/tokenizer.zig");
const weights_table_mod = @import("../evidence/weights_table.zig");
const fatalError = diagnostics.fatalError;

const Grammar = loader.Grammar;
const Token = tokenizer.Token;

/// One Param value, validated against the per-Param table (decision D10).
fn parseParam(comptime T: type, name: []const u8, text: []const u8) T {
    const limit = regions_types.paramLimit(name) orelse
        fatalError("invalid --param '{s}={s}': unknown parameter", .{ name, text });
    switch (@typeInfo(T)) {
        .int => {
            const v = std.fmt.parseInt(T, text, 10) catch
                fatalError("invalid --param '{s}={s}': expected an integer", .{ name, text });
            switch (limit) {
                .at_least => |min| {
                    if (v < @as(T, @intCast(min))) fatalError("invalid --param '{s}={s}': must be at least {d}", .{ name, text, min });
                },
                .between_int => |b| {
                    if (v < @as(T, @intCast(b.lo)) or v > @as(T, @intCast(b.hi))) fatalError("invalid --param '{s}={s}': must be between {d} and {d}", .{ name, text, b.lo, b.hi });
                },
                .between_float => fatalError("invalid --param '{s}={s}': expected an integer", .{ name, text }),
            }
            return v;
        },
        .float => {
            const v = std.fmt.parseFloat(T, text) catch
                fatalError("invalid --param '{s}={s}': expected a number", .{ name, text });
            switch (limit) {
                .between_float => |b| {
                    if (!(v >= b.lo and v <= b.hi)) fatalError("invalid --param '{s}={s}': must be between {d} and {d}", .{ name, text, b.lo, b.hi });
                },
                else => fatalError("invalid --param '{s}={s}': expected a number", .{ name, text }),
            }
            return v;
        },
        else => @compileError("unsupported Param type"),
    }
}

/// Applies `name=value` items in order; every `Params` field is a Param name.
fn applyParams(params: *regions_types.Params, items: []const []const u8) void {
    items: for (items) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse
            fatalError("invalid --param '{s}': expected name=value", .{item});
        const name = item[0..eq];
        const text = item[eq + 1 ..];
        inline for (std.meta.fields(regions_types.Params)) |field| {
            if (std.mem.eql(u8, name, field.name)) {
                @field(params, field.name) = parseParam(field.type, name, text);
                continue :items;
            }
        }
        fatalError("invalid --param '{s}': unknown parameter", .{item});
    }
}

const WeightSource = struct { table: ?weights_table_mod.WeightsTable = null, label: []const u8 = "shape" };

fn readWeightsTable(io: std.Io, allocator: std.mem.Allocator, path: []const u8) weights_table_mod.WeightsTable {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch
        fatalError("weights file not found: {s}", .{path});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const bytes = reader.interface.allocRemaining(allocator, .unlimited) catch
        fatalError("failed to read weights file: {s}", .{path});
    var diag: loader.Diagnostic = .{};
    return weights_table_mod.WeightsTable.load(allocator, bytes, &diag) catch |err| switch (err) {
        error.UnsupportedFormat => fatalError("unsupported weights table format in {s}", .{path}),
        error.WeightOutOfRange => fatalError("weights value out of range in {s}", .{path}),
        error.MissingKey => fatalError("missing key in weights table {s}", .{path}),
        error.UnknownCategory => fatalError("unknown shape category in weights table {s}", .{path}),
        error.InvalidToml => fatalError("invalid TOML syntax in weights file: {s}", .{path}),
        else => {
            var buf: [256]u8 = undefined;
            const gerr: loader.GrammarError = @errorCast(err);
            fatalError("invalid weights file {s}: {s}", .{ path, diagnostics.grammarErrorDetail(gerr, &diag, &buf) });
        },
    };
}

fn resolveWeights(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs) WeightSource {
    if (parsed.weights_path) |path| {
        return .{ .table = readWeightsTable(io, allocator, path), .label = path };
    }
    const default = grammar_set.default_weights_path;
    const exists = blk: {
        const file = std.Io.Dir.cwd().openFile(io, default, .{}) catch break :blk false;
        file.close(io);
        break :blk true;
    };
    if (exists) return .{ .table = readWeightsTable(io, allocator, default), .label = default };
    return .{};
}

fn sameKind(a: loader.KindRef, b: loader.KindRef) bool {
    return switch (a) {
        .any => b == .any,
        .one => |x| switch (b) {
            .one => |y| x == y,
            else => false,
        },
        .punctuation => b == .punctuation,
        .id => |x| switch (b) {
            .id => |y| x == y,
            else => false,
        },
    };
}

fn sameText(a: loader.TextConstraint, b: loader.TextConstraint) bool {
    return switch (a) {
        .any => b == .any,
        .exact => |x| switch (b) {
            .exact => |y| std.mem.eql(u8, x, y),
            else => false,
        },
    };
}

fn sameOptionalText(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

fn sameCapture(a: ?loader.Capture, b: ?loader.Capture) bool {
    if (a == null or b == null) return a == null and b == null;
    const x = a.?;
    const y = b.?;
    return x.position == y.position and
        sameOptionalText(x.separator, y.separator) and
        sameOptionalText(x.suffix_set, y.suffix_set);
}

fn sameExtentMode(a: loader.ExtentMode, b: loader.ExtentMode) bool {
    return switch (a) {
        .balanced => |x| switch (b) {
            .balanced => |y| std.mem.eql(u8, x.open, y.open) and std.mem.eql(u8, x.close, y.close),
            else => false,
        },
        .terminator => |x| switch (b) {
            .terminator => |y| std.mem.eql(u8, x.terminator, y.terminator) and sameOptionalText(x.capture, y.capture) and x.at_column == y.at_column,
            else => false,
        },
    };
}

/// Decision D4: same sequence element by element ignoring capture names, and
/// the same count and extent specs.
fn samePattern(a: loader.Pattern, b: loader.Pattern) bool {
    if (a.sequence.len != b.sequence.len) return false;
    for (a.sequence, b.sequence) |x, y| {
        if (!sameKind(x.matcher.kind, y.matcher.kind)) return false;
        if (!sameText(x.matcher.text, y.matcher.text)) return false;
        if (!sameCapture(x.matcher.capture, y.matcher.capture)) return false;
        if (x.is_optional != y.is_optional) return false;
    }
    if (a.count_specs.len != b.count_specs.len) return false;
    for (a.count_specs, b.count_specs) |x, y| {
        if (!std.mem.eql(u8, x.field, y.field) or !std.mem.eql(u8, x.open, y.open) or
            !std.mem.eql(u8, x.close, y.close) or !std.mem.eql(u8, x.separator, y.separator)) return false;
    }
    if ((a.extent == null) != (b.extent == null)) return false;
    if (a.extent) |x| {
        const y = b.extent.?;
        if (!std.mem.eql(u8, x.field, y.field)) return false;
        if (!sameExtentMode(x.mode, y.mode)) return false;
    }
    return true;
}

fn isStringLike(grammar: Grammar, tok: Token) bool {
    if (tok.kind == .string) return true;
    if (grammar.tokens) |vocab| {
        if (tok.kind_id < vocab.kinds.len) {
            return switch (vocab.kinds[tok.kind_id].recognizer) {
                .delimited_span => true,
                else => false,
            };
        }
    }
    return false;
}

/// The Grammar_Set: every grammar of `--grammar-dir`, else of `.lasp/grammars`,
/// with no extension gate (decision D2).
fn loadSet(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs) []grammar_set.LoadedGrammar {
    const grammars = blk: {
        if (parsed.grammar) |g| {
            switch (g) {
                .dir => |dir| break :blk grammar_set.loadGrammarsFromDir(io, allocator, dir) catch
                    fatalError("grammar directory not found: {s}", .{dir}),
                .file => unreachable, // -g is not a regions flag
            }
        }
        break :blk grammar_set.loadDefaultGrammars(io, allocator) catch
            fatalError("regions command requires grammars (--grammar-dir or .lasp/grammars)", .{});
    };
    if (grammars.len == 0) fatalError("regions command requires grammars (--grammar-dir or .lasp/grammars)", .{});
    return grammars;
}

/// Candidates and Equivalence_Classes for a Grammar_Set (indexes follow `grammars`).
pub const CandidateSet = struct {
    candidates: []const regions_types.Candidate,
    /// Per grammar: its candidate (0 for a prose-role grammar, which has none).
    candidate_of: []const u32,
    /// Per grammar, per Pattern_Index: the Equivalence_Class within its candidate.
    class_of: []const []const u32,
};

/// Candidates: one per shared Language_Association, one per unassociated
/// grammar; prose-role grammars never compete (D3, D7). Then the D4 classes.
pub fn buildCandidates(allocator: std.mem.Allocator, grammars: []const Grammar) !CandidateSet {
    var groups: std.ArrayList(regions_types.Candidate) = .empty;
    var lang_index = std.StringHashMap(usize).init(allocator);
    const candidate_of = try allocator.alloc(u32, grammars.len);
    @memset(candidate_of, 0);
    for (grammars, 0..) |grammar, gi| {
        if (grammar.prose_role) continue;
        if (grammar.language) |lang| {
            const gop = try lang_index.getOrPut(lang);
            if (!gop.found_existing) {
                gop.value_ptr.* = groups.items.len;
                try groups.append(allocator, .{ .language = lang, .grammars = try allocator.alloc(u32, 0) });
            }
            const ci = gop.value_ptr.*;
            const old = groups.items[ci].grammars;
            const grown = try allocator.alloc(u32, old.len + 1);
            @memcpy(grown[0..old.len], old);
            grown[old.len] = @intCast(gi);
            groups.items[ci].grammars = grown;
            candidate_of[gi] = @intCast(ci);
        } else {
            const ci = groups.items.len;
            const one = try allocator.alloc(u32, 1);
            one[0] = @intCast(gi);
            try groups.append(allocator, .{ .language = null, .grammars = one });
            candidate_of[gi] = @intCast(ci);
        }
    }
    const class_of = try allocator.alloc([]const u32, grammars.len);
    for (class_of, grammars) |*row, grammar| {
        const zeros = try allocator.alloc(u32, grammar.patterns.len);
        @memset(zeros, 0);
        row.* = zeros;
    }
    for (groups.items) |cand| try assignClasses(allocator, grammars, cand.grammars, class_of);
    return .{ .candidates = groups.items, .candidate_of = candidate_of, .class_of = class_of };
}

/// Decision D4 within one candidate: a pattern equal to an earlier pattern of
/// the candidate (an earlier grammar, or earlier in the same grammar) shares
/// its class; otherwise it opens the next class. Only already-assigned
/// patterns are compared, so a duplicate grammar later in the set reuses the
/// classes of the first one.
fn assignClasses(allocator: std.mem.Allocator, grammars: []const Grammar, members: []const u32, class_of: [][]const u32) !void {
    var next: u32 = 0;
    for (members) |gi| {
        const row = try allocator.alloc(u32, grammars[gi].patterns.len);
        for (grammars[gi].patterns, 0..) |pattern, pi| {
            const found: ?u32 = search: for (members) |gj| {
                for (grammars[gj].patterns, 0..) |other, opi| {
                    if (gj == gi and opi >= pi) break :search null;
                    if (samePattern(pattern, other)) break :search if (gj == gi) row[opi] else class_of[gj][opi];
                }
            } else null;
            row[pi] = found orelse blk: {
                next += 1;
                break :blk next - 1;
            };
        }
        class_of[gi] = row;
    }
}

/// What stage 1 needs besides the grammar and the source.
pub const StageOneInput = struct {
    weights: ?weights_table_mod.WeightsTable,
    /// Per Pattern_Index: the Equivalence_Class (`CandidateSet.class_of` row).
    class_of: []const u32,
    candidate: u32,
    vis_lines: u32,
};

pub const StageOneResult = struct {
    evidence: regions_types.GrammarEvidence,
    hosts: []const regions_types.HostEvent,
};

/// Length of the extent's closing delimiter (the terminator's captured text for
/// `terminator_capture`).
fn closerLength(pattern: loader.Pattern, captures: []const events.CaptureEntry) usize {
    const ext = pattern.extent.?;
    return switch (ext.mode) {
        .balanced => |b| b.close.len,
        .terminator => |t| blk: {
            if (t.capture) |name| {
                const v = events.captureValue(captures, name) orelse break :blk 0;
                break :blk v.len;
            }
            break :blk t.terminator.len;
        },
    };
}

/// Stage 1 for one grammar: tokenize once, run the engine on those tokens and
/// keep each event's start, Region_Bytes (`end` when unclosed, D12), line,
/// Effective_Weight and class; comment spans and opaque spans (string-like
/// tokens spanning at least `vis_lines` lines) come from the same tokens.
/// Closed host events (embed table + extent) are collected for hint derivation.
pub fn stageOne(allocator: std.mem.Allocator, lg: grammar_set.LoadedGrammar, source: []const u8, in: StageOneInput) !StageOneResult {
    const grammar = lg.grammar;
    const tokens = try pipeline.grammarTokens(allocator, lg, source);
    const found = try pipeline.parseTokens(allocator, lg, source, tokens, .{});
    const spans = try collectSpans(allocator, grammar, source, tokens, in.vis_lines);

    var hosts: std.ArrayList(regions_types.HostEvent) = .empty;
    for (found) |ev| {
        const pattern = grammar.patterns[ev.pattern_index];
        const embed = pattern.embed orelse continue;
        if (ev.unclosed) continue;
        const extent_end = ev.region_end orelse continue;
        const label = if (embed.label) |name| events.captureValue(ev.captures, name) else null;
        try hosts.append(allocator, .{
            .start = ev.start,
            .end = ev.end,
            .extent_end = extent_end,
            .closer_len = closerLength(pattern, ev.captures),
            .from_next_line = embed.from == .next_line,
            .label = label,
            .label_source = if (label != null) try std.fmt.allocPrint(allocator, "{s}:{s}", .{ lg.name, ev.type_name }) else null,
        });
    }

    return .{
        .evidence = .{
            .candidate = in.candidate,
            .prose = grammar.prose_role,
            .events = try reduceEvents(allocator, lg, found, in.weights, in.class_of),
            .comments = spans.comments,
            .opaque_spans = spans.opaque_spans,
        },
        .hosts = hosts.items,
    };
}

/// One event per engine match, with its Region_Bytes and Effective_Weight.
fn reduceEvents(allocator: std.mem.Allocator, lg: grammar_set.LoadedGrammar, found: []const events.StructuralEvent, weights: ?weights_table_mod.WeightsTable, class_of: []const u32) ![]regions_types.Ev {
    const grammar = lg.grammar;
    const evs = try allocator.alloc(regions_types.Ev, found.len);
    for (found, evs) |ev, *out| {
        const pattern = grammar.patterns[ev.pattern_index];
        const weight = if (weights) |t|
            t.effective(lg.ref(), ev.pattern_index, pattern, grammar.tokens)
        else
            shape.fallbackWeight(shape.shapeCategory(pattern, grammar.tokens));
        out.* = .{
            .start = ev.start,
            .region_end = if (ev.unclosed) ev.end else (ev.region_end orelse ev.end),
            .line = @intCast(ev.line),
            .weight = weight,
            .class = class_of[ev.pattern_index],
        };
    }
    return evs;
}

const Spans = struct { comments: []const regions_types.Span, opaque_spans: []const regions_types.Span };

/// Comment spans and opaque spans (string-like tokens spanning `vis_lines`) from
/// the grammar's one token stream.
fn collectSpans(allocator: std.mem.Allocator, grammar: Grammar, source: []const u8, tokens: []const Token, vis_lines: u32) !Spans {
    var opaque_spans: std.ArrayList(regions_types.Span) = .empty;
    var comments: std.ArrayList(regions_types.Span) = .empty;
    for (tokens) |tok| {
        if (tok.kind == .comment) {
            try comments.append(allocator, .{ .start = tok.start, .end = tok.end });
        } else if (isStringLike(grammar, tok)) {
            const span_lines = 1 + std.mem.count(u8, source[tok.start..tok.end], "\n");
            if (span_lines >= vis_lines) try opaque_spans.append(allocator, .{ .start = tok.start, .end = tok.end });
        }
    }
    return .{ .comments = comments.items, .opaque_spans = opaque_spans.items };
}

pub fn run(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs, stdout: *std.Io.Writer) !void {
    if (parsed.flags.evidence and !parsed.flags.jsonl) {
        fatalError("--evidence requires --jsonl", .{});
    }
    var params = regions_types.Params{};
    applyParams(&params, parsed.params.items);
    const weights = resolveWeights(io, allocator, parsed);
    const source = source_reader.readOrFatal(source_reader.readSourceOrStdin, io, allocator, parsed.target_path);
    const loaded = loadSet(io, allocator, parsed);

    const grammars = try allocator.alloc(Grammar, loaded.len);
    const grammar_names = try allocator.alloc([]const u8, loaded.len);
    const refs = try allocator.alloc(specificity.GrammarRef, loaded.len);
    for (loaded, grammars, grammar_names, refs) |lg, *g, *name, *ref| {
        g.* = lg.grammar;
        name.* = lg.name;
        ref.* = lg.ref();
    }
    const set = try buildCandidates(allocator, grammars);

    const evidences = try allocator.alloc(regions_types.GrammarEvidence, loaded.len);
    var hosts: std.ArrayList(regions_types.HostEvent) = .empty;
    for (loaded, evidences, 0..) |lg, *ev, gi| {
        const one = try stageOne(allocator, lg, source, .{
            .weights = weights.table,
            .class_of = set.class_of[gi],
            .candidate = set.candidate_of[gi],
            .vis_lines = params.vis_lines,
        });
        ev.* = one.evidence;
        try hosts.appendSlice(allocator, one.hosts);
    }

    const hints = try regions_hints.fromHostEvents(allocator, hosts.items, source, set.candidates, params);

    const ctx: regions_output.Context = .{
        .file = parsed.target_path,
        .params = params,
        .weights = weights.label,
        .stale = if (weights.table) |t| try t.staleGrammars(allocator, refs) else &.{},
        .discovery = try regions_outcome.discover(allocator, source, evidences, set.candidates, params, hints),
        .candidates = set.candidates,
        .grammar_names = grammar_names,
    };
    if (parsed.flags.jsonl) {
        try regions_output.writeJsonl(stdout, ctx, parsed.flags.evidence);
    } else {
        try regions_output.writeWrapped(stdout, ctx);
    }
}
