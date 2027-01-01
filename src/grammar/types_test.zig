const std = @import("std");
const testing = std.testing;

const types = @import("types.zig");

test "deepEql: structs compare field by field" {
    const S = struct { a: u8, b: ?[]const u8 };
    try testing.expect(types.deepEql(S, .{ .a = 1, .b = null }, .{ .a = 1, .b = null }));
    try testing.expect(!types.deepEql(S, .{ .a = 1, .b = null }, .{ .a = 2, .b = null }));
    try testing.expect(!types.deepEql(S, .{ .a = 1, .b = "x" }, .{ .a = 1, .b = null }));
}

test "deepEql: tagged unions compare tag then payload" {
    const U = union(enum) { a: u8, b: []const u8 };
    try testing.expect(types.deepEql(U, .{ .a = 1 }, .{ .a = 1 }));
    try testing.expect(!types.deepEql(U, .{ .a = 1 }, .{ .a = 2 }));
    try testing.expect(!types.deepEql(U, .{ .a = 1 }, .{ .b = "x" }));
    try testing.expect(types.deepEql(U, .{ .b = "x" }, .{ .b = "x" }));
}

test "deepEql: slices compare length then elements" {
    const a = [_]u8{ 1, 2, 3 };
    const b = [_]u8{ 1, 2, 3 };
    const c = [_]u8{ 1, 2, 4 };
    try testing.expect(types.deepEql([]const u8, &a, &b));
    try testing.expect(!types.deepEql([]const u8, &a, &c));
    try testing.expect(!types.deepEql([]const u8, a[0..2], &b));
}

test "deepEql: single pointers compare pointees" {
    var x: u8 = 1;
    var y: u8 = 1;
    var z: u8 = 2;
    try testing.expect(types.deepEql(*u8, &x, &y));
    try testing.expect(!types.deepEql(*u8, &x, &z));
}

test "deepEql: arrays compare element by element" {
    try testing.expect(types.deepEql([2]u8, .{ 1, 2 }, .{ 1, 2 }));
    try testing.expect(!types.deepEql([2]u8, .{ 1, 2 }, .{ 1, 3 }));
}

test "deepEql: optionals and floats" {
    try testing.expect(types.deepEql(?u8, null, null));
    try testing.expect(!types.deepEql(?u8, null, 1));
    try testing.expect(types.deepEql(?u8, 1, 1));
    try testing.expect(types.deepEql(f32, 1.5, 1.5));
    try testing.expect(!types.deepEql(f32, 1.5, 1.25));
}

test "deepEql: enums, ints and bools compare by value" {
    const E = enum { a, b };
    try testing.expect(types.deepEql(E, .a, .a));
    try testing.expect(!types.deepEql(E, .a, .b));
    try testing.expect(types.deepEql(u16, 7, 7));
    try testing.expect(!types.deepEql(u16, 7, 8));
    try testing.expect(types.deepEql(bool, true, true));
    try testing.expect(!types.deepEql(bool, true, false));
}

test "deepEql: the equivalence view skips ignored fields, the model view does not" {
    const S = struct {
        name: []const u8,
        label: []const u8,
        cache: u8,

        pub const eql_derived = .{"cache"};
        pub const eql_equivalence_ignore = .{"label"};
    };
    const x = S{ .name = "n", .label = "a", .cache = 1 };
    const y = S{ .name = "n", .label = "b", .cache = 2 };
    // A derived field differs: both views skip it.
    try testing.expect(types.deepEqlIn(.model, S, x, y) == false);
    try testing.expect(types.deepEqlIn(.equivalence, S, x, y));
    // The name is compared in both views.
    const z = S{ .name = "m", .label = "a", .cache = 1 };
    try testing.expect(!types.deepEqlIn(.equivalence, S, x, z));
}

test "eqlListProblem: valid list, unknown name, duplicate" {
    const S = struct { a: u8, b: u8 };
    try testing.expectEqual(types.EqlListProblem.none, types.eqlListProblem(S, .{ "a", "b" }).problem);
    const unknown = types.eqlListProblem(S, .{ "a", "zzz" });
    try testing.expectEqual(types.EqlListProblem.unknown_field, unknown.problem);
    try testing.expectEqualStrings("zzz", unknown.field);
    const duplicate = types.eqlListProblem(S, .{ "a", "a" });
    try testing.expectEqual(types.EqlListProblem.duplicate, duplicate.problem);
    try testing.expectEqualStrings("a", duplicate.field);
}

test "eqlSharedName: a name in both lists" {
    try testing.expectEqualStrings("a", types.eqlSharedName(.{"a"}, .{ "b", "a" }).?);
    try testing.expect(types.eqlSharedName(.{"a"}, .{"b"}) == null);
}

// ---- grammar-model-core coverage -------------------------------------------

const comment_run_index = @import("../parser/comment_run_index.zig");
const compiler = @import("compiler.zig");
const loader = @import("loader.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const scan_index = @import("../parser/scan_index.zig");
const token_vocab = @import("token_vocab.zig");

const EntryKind = enum { field, variant };

const Entry = struct {
    type: type,
    kind: EntryKind,
    name: []const u8,
};

const WalkCap = 4096;

const Walk = struct {
    entries: [WalkCap]Entry,
    len: usize,
};

/// One walk of the type graph from `type_roots`: every field of every struct and
/// every variant of every tagged union, each type once.
fn walk(comptime type_roots: anytype) Walk {
    return comptime blk: {
        @setEvalBranchQuota(1_000_000);
        var queue: [WalkCap]type = undefined;
        var queue_len: usize = 0;
        var seen: [WalkCap]type = undefined;
        var seen_len: usize = 0;
        var entries: [WalkCap]Entry = undefined;
        var entry_len: usize = 0;

        for (type_roots) |t| {
            queue[queue_len] = t;
            queue_len += 1;
        }

        var i: usize = 0;
        while (i < queue_len) : (i += 1) {
            const T = queue[i];
            var is_seen = false;
            for (seen[0..seen_len]) |s| {
                if (s == T) is_seen = true;
            }
            if (is_seen) continue;
            if (seen_len == WalkCap or entry_len == WalkCap or queue_len == WalkCap) @compileError("walk: capacity");
            seen[seen_len] = T;
            seen_len += 1;

            switch (@typeInfo(T)) {
                .pointer => |p| {
                    queue[queue_len] = p.child;
                    queue_len += 1;
                },
                .array => |x| {
                    queue[queue_len] = x.child;
                    queue_len += 1;
                },
                .optional => |o| {
                    queue[queue_len] = o.child;
                    queue_len += 1;
                },
                .error_union => |eu| {
                    queue[queue_len] = eu.payload;
                    queue[queue_len + 1] = eu.error_set;
                    queue_len += 2;
                },
                .@"struct" => |st| for (st.fields) |f| {
                    entries[entry_len] = .{ .type = T, .kind = .field, .name = f.name };
                    entry_len += 1;
                    queue[queue_len] = f.type;
                    queue_len += 1;
                },
                .@"union" => |u| for (u.fields) |f| {
                    entries[entry_len] = .{ .type = T, .kind = .variant, .name = f.name };
                    entry_len += 1;
                    queue[queue_len] = f.type;
                    queue_len += 1;
                },
                else => {},
            }
        }
        break :blk .{ .entries = entries, .len = entry_len };
    };
}

const model_roots = [_]type{
    loader.Grammar,
    scan_index.BalancedKey,
    scan_index.TerminatorKey,
    comment_run_index.RunKey,
    compiler.LaspMatcher,
};

const model_walk = walk(&model_roots);
const pattern_walk = walk(&[_]type{loader.Pattern});

fn inPatternSubtree(comptime T: type) bool {
    inline for (0..pattern_walk.len) |i| {
        if (pattern_walk.entries[i].type == T) return true;
    }
    return false;
}

fn inList(comptime list: anytype, comptime name: []const u8) bool {
    inline for (list) |item| {
        if (std.mem.eql(u8, item, name)) return true;
    }
    return false;
}

fn isSkipped(comptime view: types.EqlView, comptime T: type, comptime name: []const u8) bool {
    if (@hasDecl(T, "eql_derived") and inList(T.eql_derived, name)) return true;
    if (view == .equivalence and @hasDecl(T, "eql_equivalence_ignore")) return inList(T.eql_equivalence_ignore, name);
    return false;
}

fn namesLen(comptime actual: anytype) usize {
    return switch (@typeInfo(@TypeOf(actual))) {
        .@"struct" => |s| s.fields.len,
        .pointer => actual.len,
        else => @compileError("namesLen: unsupported " ++ @typeName(@TypeOf(actual))),
    };
}

fn nameAt(comptime actual: anytype, comptime i: usize) []const u8 {
    return switch (@typeInfo(@TypeOf(actual))) {
        .@"struct", .pointer => actual[i],
        else => @compileError("nameAt: unsupported " ++ @typeName(@TypeOf(actual))),
    };
}

fn expectNames(comptime expected: []const []const u8, comptime actual: anytype) !void {
    try testing.expectEqual(expected.len, namesLen(actual));
    inline for (0..expected.len) |i| {
        try testing.expectEqualStrings(expected[i], nameAt(actual, i));
    }
}

/// The ignore declarations of every reachable type, pinned (design section 2).
const skip_pins = .{
    .{ .type = token_vocab.Kind, .model = &.{ "node", "program" }, .equivalence = &.{} },
    .{ .type = token_vocab.Vocabulary, .model = &.{"dispatch"}, .equivalence = &.{} },
    .{ .type = loader.Pattern, .model = &.{}, .equivalence = &.{ "type_name", "captures", "position", "constraints", "prior", "derived_floor", "embed", "comment_runs" } },
    .{ .type = loader.Capture, .model = &.{}, .equivalence = &.{"field_name"} },
    .{ .type = types.BracketPair, .model = &.{}, .equivalence = &.{"name"} },
};

fn expectPinnedSkips(comptime T: type) !void {
    var found = false;
    inline for (skip_pins) |pin| {
        if (pin.type == T) {
            found = true;
            if (@hasDecl(T, "eql_derived")) try expectNames(pin.model, T.eql_derived) else try expectNames(pin.model, .{});
            if (@hasDecl(T, "eql_equivalence_ignore")) try expectNames(pin.equivalence, T.eql_equivalence_ignore) else try expectNames(pin.equivalence, .{});
        }
    }
    if (!found) {
        try testing.expect(!@hasDecl(T, "eql_derived"));
        try testing.expect(!@hasDecl(T, "eql_equivalence_ignore"));
    }
}

test "deepEql: skipped names per view are pinned for every reachable type" {
    inline for (0..model_walk.len) |i| {
        try expectPinnedSkips(model_walk.entries[i].type);
    }
}

// ---- grammar-model-core coverage: mutation table ----------------------------

fn isMutable(comptime F: type) bool {
    return switch (@typeInfo(F)) {
        .@"enum" => |e| e.fields.len > 1,
        .void => false,
        else => true,
    };
}

fn loadCoverageGrammar(a: std.mem.Allocator) !loader.Grammar {
    const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/fixtures/grammars/model_coverage.toml", a, .limited(1 << 20));
    return parseGrammar(source, a);
}

/// The first value of type `T` in `value` (slices, optionals, structs and
/// active union payloads; single pointers are not followed). Depth-limited so
/// a self-referential type cannot recurse forever. When `T` is a tagged union
/// and `tag` is set, only a value whose ACTIVE tag is `tag` matches.
fn findValue(comptime T: type, comptime tag: ?[]const u8, value: anytype, comptime depth: usize) ?T {
    if (depth > 64) return null;
    const V = @TypeOf(value);
    if (V == T) {
        if (tag) |name| {
            const Tag = @typeInfo(T).@"union".tag_type.?;
            if (@as(Tag, value) == @field(Tag, name)) return value;
        } else {
            return value;
        }
    }
    switch (@typeInfo(V)) {
        .@"struct" => |s| {
            inline for (s.fields) |f| {
                if (findValue(T, tag, @field(value, f.name), depth + 1)) |v| return v;
            }
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse return null;
            inline for (u.fields) |f| {
                if (@as(Tag, value) == @field(Tag, f.name)) {
                    if (findValue(T, tag, @field(value, f.name), depth + 1)) |v| return v;
                }
            }
        },
        .pointer => |p| {
            if (p.size == .slice) {
                for (value) |item| {
                    if (findValue(T, tag, item, depth + 1)) |v| return v;
                }
            }
        },
        .optional => {
            if (value) |x| {
                if (findValue(T, tag, x, depth + 1)) |v| return v;
            }
        },
        else => {},
    }
    return null;
}

fn with(comptime T: type, comptime field: []const u8, base: T, value: @FieldType(T, field)) T {
    var x = base;
    @field(x, field) = value;
    return x;
}

fn mutateText(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    _ = a;
    if (@FieldType(T, field) == ?[]const u8) {
        const v: ?[]const u8 = if (@field(base, field) == null) "mutated" else null;
        return with(T, field, base, v);
    }
    return with(T, field, base, "mutated");
}

fn mutateInt(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    _ = a;
    return with(T, field, base, @field(base, field) +% 1);
}

fn mutateBool(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    _ = a;
    return with(T, field, base, !@field(base, field));
}

fn mutateFloat(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    _ = a;
    return with(T, field, base, @field(base, field) + 1.0);
}

fn mutateEnum(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    _ = a;
    const F = @FieldType(T, field);
    const info = @typeInfo(F).@"enum";
    if (comptime info.fields.len < 2) return error.NoChange;
    const i: usize = @intFromEnum(@field(base, field));
    return with(T, field, base, @enumFromInt((i + 1) % info.fields.len));
}

fn mutateOptional(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    const F = @FieldType(T, field);
    const info = @typeInfo(F).optional;
    if (@field(base, field) != null) return with(T, field, base, null);
    return with(T, field, base, try sampleValue(a, info.child));
}

fn mutateGeneric(a: std.mem.Allocator, comptime T: type, comptime field: []const u8, base: T) !T {
    const F = @FieldType(T, field);
    const changed = try changedValue(a, F, @field(base, field));
    return with(T, field, base, changed);
}

/// The errors of the mutation helpers: nothing to change, or a failed allocation.
const ChangeError = error{ NoChange, OutOfMemory };

/// A different value of the same type, found structurally.
fn changedValue(a: std.mem.Allocator, comptime F: type, v: F) ChangeError!F {
    switch (@typeInfo(F)) {
        .int => return v +% 1,
        .bool => return !v,
        .float => return v + 1.0,
        .@"enum" => |e| {
            if (comptime e.fields.len < 2) return error.NoChange;
            const i: usize = @intFromEnum(v);
            return @enumFromInt((i + 1) % e.fields.len);
        },
        .optional => |o| {
            if (v) |x| return try changedValue(a, o.child, x);
            return try sampleValue(a, o.child);
        },
        .pointer => |p| {
            if (p.size != .slice) return error.NoChange;
            if (p.child == u8) return if (std.mem.eql(u8, v, "~")) "~~" else "~";
            const out = try a.alloc(p.child, if (v.len == 0) 1 else v.len);
            if (v.len == 0) {
                out[0] = try sampleValue(a, p.child);
                return out;
            }
            @memcpy(out, v);
            out[0] = try changedValue(a, p.child, v[0]);
            return out;
        },
        .@"struct" => |s| {
            inline for (s.fields) |f| {
                const maybe: ?@FieldType(F, f.name) = changedValue(a, f.type, @field(v, f.name)) catch null;
                if (maybe) |changed| {
                    var c = v;
                    @field(c, f.name) = changed;
                    // Only a change the model view can see counts.
                    if (!types.deepEql(F, v, c)) return c;
                }
            }
            return error.NoChange;
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse return error.NoChange;
            inline for (u.fields) |f| {
                if (@as(Tag, v) == @field(Tag, f.name)) {
                    const maybe: ?@FieldType(F, f.name) = changedValue(a, f.type, @field(v, f.name)) catch null;
                    if (maybe) |changed| {
                        var c = v;
                        @field(c, f.name) = changed;
                        if (!types.deepEql(F, v, c)) return c;
                    }
                }
            }
            inline for (u.fields) |f| {
                if (@as(Tag, v) != @field(Tag, f.name)) {
                    const maybe: ?@FieldType(F, f.name) = sampleValue(a, f.type) catch null;
                    if (maybe) |payload| {
                        const c = @unionInit(F, f.name, payload);
                        if (!types.deepEql(F, v, c)) return c;
                    }
                }
            }
            return error.NoChange;
        },
        else => return error.NoChange,
    }
}

/// Any value of the type, for fields that are absent or empty in the base.
fn sampleValue(a: std.mem.Allocator, comptime F: type) ChangeError!F {
    switch (@typeInfo(F)) {
        .int => return 7,
        .bool => return true,
        .float => return 1.5,
        .@"enum" => return @enumFromInt(0),
        .optional => return null,
        .pointer => |p| {
            if (p.size != .slice) return error.NoChange;
            return try a.alloc(p.child, 0);
        },
        .@"struct" => |s| {
            var out: F = undefined;
            inline for (s.fields) |f| @field(out, f.name) = try sampleValue(a, f.type);
            return out;
        },
        .@"union" => |u| {
            if (u.fields.len == 0) return error.NoChange;
            const f = u.fields[0];
            return @unionInit(F, f.name, try sampleValue(a, f.type));
        },
        else => return error.NoChange,
    }
}

/// One mutation case per compared field: the entry names the type and the field
/// and says how to change it. A field without an entry fails the coverage test.
const mutation_table = .{
    // loader.Pattern
    .{ .type = loader.Pattern, .field = "type_name", .mutate = mutateText },
    .{ .type = loader.Pattern, .field = "sequence", .mutate = mutateGeneric },
    .{ .type = loader.Pattern, .field = "captures", .mutate = mutateGeneric },
    .{ .type = loader.Pattern, .field = "position", .mutate = mutateOptional },
    .{ .type = loader.Pattern, .field = "constraints", .mutate = mutateGeneric },
    .{ .type = loader.Pattern, .field = "prior", .mutate = mutateFloat },
    .{ .type = loader.Pattern, .field = "derived_floor", .mutate = mutateFloat },
    .{ .type = loader.Pattern, .field = "count_specs", .mutate = mutateGeneric },
    .{ .type = loader.Pattern, .field = "extent", .mutate = mutateOptional },
    .{ .type = loader.Pattern, .field = "embed", .mutate = mutateOptional },
    .{ .type = loader.Pattern, .field = "comment_runs", .mutate = mutateGeneric },
    // loader.SequenceElement
    .{ .type = loader.SequenceElement, .field = "matcher", .mutate = mutateGeneric },
    .{ .type = loader.SequenceElement, .field = "is_optional", .mutate = mutateBool },
    // loader.ComposableMatcher
    .{ .type = loader.ComposableMatcher, .field = "kind", .mutate = mutateGeneric },
    .{ .type = loader.ComposableMatcher, .field = "text", .mutate = mutateGeneric },
    .{ .type = loader.ComposableMatcher, .field = "capture", .mutate = mutateOptional },
    // loader.KindRef
    .{ .type = loader.KindRef, .field = "one", .mutate = mutateEnum },
    .{ .type = loader.KindRef, .field = "id", .mutate = mutateInt },
    .{ .type = loader.KindRef, .field = "comment_kind", .mutate = mutateInt },
    // loader.TextConstraint
    .{ .type = loader.TextConstraint, .field = "exact", .mutate = mutateText },
    // loader.Capture
    .{ .type = loader.Capture, .field = "field_name", .mutate = mutateText },
    .{ .type = loader.Capture, .field = "position", .mutate = mutateInt },
    .{ .type = loader.Capture, .field = "separator", .mutate = mutateText },
    .{ .type = loader.Capture, .field = "suffix_set", .mutate = mutateText },
    // loader.CountSpec
    .{ .type = loader.CountSpec, .field = "field", .mutate = mutateText },
    .{ .type = loader.CountSpec, .field = "open", .mutate = mutateText },
    .{ .type = loader.CountSpec, .field = "close", .mutate = mutateText },
    .{ .type = loader.CountSpec, .field = "separator", .mutate = mutateText },
    .{ .type = loader.CountSpec, .field = "nest", .mutate = mutateGeneric },
    // loader.ExtentSpec
    .{ .type = loader.ExtentSpec, .field = "field", .mutate = mutateText },
    .{ .type = loader.ExtentSpec, .field = "mode", .mutate = mutateGeneric },
    // loader.ExtentMode.balanced
    .{ .type = @FieldType(loader.ExtentMode, "balanced"), .field = "open", .mutate = mutateText },
    .{ .type = @FieldType(loader.ExtentMode, "balanced"), .field = "close", .mutate = mutateText },
    .{ .type = @FieldType(loader.ExtentMode, "balanced"), .field = "nest", .mutate = mutateGeneric },
    // loader.ExtentMode.terminator
    .{ .type = @FieldType(loader.ExtentMode, "terminator"), .field = "terminator", .mutate = mutateText },
    .{ .type = @FieldType(loader.ExtentMode, "terminator"), .field = "capture", .mutate = mutateText },
    .{ .type = @FieldType(loader.ExtentMode, "terminator"), .field = "at_column", .mutate = mutateOptional },
    // loader.EmbedSpec
    .{ .type = loader.EmbedSpec, .field = "label", .mutate = mutateText },
    .{ .type = loader.EmbedSpec, .field = "from", .mutate = mutateEnum },
    // loader.CommentRunSpec
    .{ .type = loader.CommentRunSpec, .field = "field", .mutate = mutateText },
    .{ .type = loader.CommentRunSpec, .field = "kind", .mutate = mutateText },
    .{ .type = loader.CommentRunSpec, .field = "join", .mutate = mutateText },
    .{ .type = loader.CommentRunSpec, .field = "kind_id", .mutate = mutateInt },
    .{ .type = loader.CommentRunSpec, .field = "prefixes", .mutate = mutateGeneric },
    // loader.Constraint
    .{ .type = loader.Constraint, .field = "depth", .mutate = mutateInt },
    .{ .type = loader.Constraint, .field = "field", .mutate = mutateText },
    .{ .type = loader.Constraint, .field = "values", .mutate = mutateGeneric },
    // types.BracketPair
    .{ .type = types.BracketPair, .field = "name", .mutate = mutateText },
    .{ .type = types.BracketPair, .field = "open", .mutate = mutateText },
    .{ .type = types.BracketPair, .field = "close", .mutate = mutateText },
    // loader.Grammar, top level
    .{ .type = loader.Grammar, .field = "language", .mutate = mutateOptional },
    .{ .type = loader.Grammar, .field = "keyword_table", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "patterns", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "blocks", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "weights", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "min_confidence", .mutate = mutateOptional },
    .{ .type = loader.Grammar, .field = "comments", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "tokens", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "brackets", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "extensions", .mutate = mutateGeneric },
    .{ .type = loader.Grammar, .field = "prose_role", .mutate = mutateBool },
};

/// Runs the table entry for `T.field`. For a union variant `tag` is the variant
/// name and the base value is one whose active tag it is, so the mutation
/// never touches an inactive field.
fn expectMutationCase(a: std.mem.Allocator, grammar: loader.Grammar, comptime T: type, comptime field: []const u8, comptime tag: ?[]const u8) !void {
    const base = findValue(T, tag, grammar, 0) orelse {
        std.debug.print("no base value for {s}\n", .{@typeName(T)});
        return error.NoBaseValue;
    };
    var covered = false;
    inline for (mutation_table) |c| {
        if (comptime c.type == T) {
            if (comptime std.mem.eql(u8, c.field, field)) {
                const changed = c.mutate(a, T, field, base) catch {
                    std.debug.print("mutation failed for {s}.{s}\n", .{ @typeName(T), field });
                    return error.MutationFailed;
                };
                if (types.deepEql(T, base, changed)) {
                    std.debug.print("mutation did not change {s}.{s}\n", .{ @typeName(T), field });
                    return error.MutationDidNotChange;
                }
                covered = true;
            }
        }
    }
    if (!covered) {
        std.debug.print("no mutation case for {s}.{s}\n", .{ @typeName(T), field });
        return error.NoMutationCase;
    }
}

test "deepEql: every compared pattern and Grammar field has a mutation case" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const grammar = try loadCoverageGrammar(arena);
    @setEvalBranchQuota(10_000_000);
    inline for (0..model_walk.len) |i| {
        const e = model_walk.entries[i];
        if (comptime e.type == loader.Grammar or inPatternSubtree(e.type)) {
            if (comptime !isSkipped(.model, e.type, e.name) and isMutable(@FieldType(e.type, e.name))) {
                // A variant whose payload is a struct is covered by that struct's field entries.
                if (comptime e.kind == .field) {
                    try expectMutationCase(arena, grammar, e.type, e.name, null);
                } else if (comptime @typeInfo(@FieldType(e.type, e.name)) != .@"struct") {
                    try expectMutationCase(arena, grammar, e.type, e.name, e.name);
                }
            }
        }
    }
}

test "deepEql: a struct that declares its own eql is reported" {
    const WithEql = struct {
        a: u8,
        pub fn eql(_: @This(), _: @This()) bool {
            return true;
        }
    };
    const Plain = struct { a: u8 };
    try testing.expect(types.declaresEql(WithEql));
    try testing.expect(!types.declaresEql(Plain));
}
