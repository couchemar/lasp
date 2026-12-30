//! Part walker, fragment resolver, Node compiler and analyses
//! (task token-vocabulary 5.4). The walker reads part values over
//! `toml_access` nodes into normal-form `Part` trees (strings duplicated
//! into the caller's allocator); the resolver expands fragment
//! references in the merged table into `Node` trees with the size and depth caps
//! checked while lowering; the compiler lowers a `Node` to a recognizer
//! `Program`.

const load_ctx = @import("load_ctx.zig");
const rec = @import("../parser/recognizer.zig");
const std = @import("std");
const ta = @import("toml_access.zig");
const types = @import("types.zig");
const utf8 = @import("../utf8.zig");
const LoadCtx = load_ctx.LoadCtx;

pub const GrammarError = types.GrammarError;
pub const CharClass = rec.CharClass;

pub const INST_CAP: usize = 255;
pub const SET_CAP: usize = 64;
pub const DEPTH_CAP: usize = 32;
pub const KIND_CAP: usize = 255;
pub const FRAGMENT_CAP: usize = 255;

pub const Until = struct {
    close: []const u8,
    /// One code point; the scan skips the code point after it.
    escape: ?u21,
};

/// What the grammar file says (references kept; the printer's input).
pub const Part = union(enum) {
    text: []const u8,
    one_of: CodePointSet,
    zero_or_more: CodePointSet,
    one_or_more: CodePointSet,
    optional: []const Part,
    choice: []const []const Part,
    until: Until,
    fragment: []const u8,
    seq: []const Part,
};

/// What the compiler and the analyses read (no references).
pub const Node = union(enum) {
    class: CodePointSet,
    lit: []const u8,
    class_run: struct { set: CodePointSet, at_least_one: bool },
    until: Until,
    seq: []const Node,
    alt: []const Node,
    opt: *const Node,
};

pub const NamedPart = struct {
    name: []const u8,
    part: Part,
};

pub const CpRange = struct { lo: u21, hi: u21 };

/// A set of code points: one sorted list of merged scalar-value ranges.
/// A byte class exists only after `lower`.
pub const CodePointSet = struct {
    ranges: []const CpRange = &.{},

    pub fn contains(self: CodePointSet, cp: u21) bool {
        for (self.ranges) |r| {
            if (cp >= r.lo and cp <= r.hi) return true;
        }
        return false;
    }
};

pub const SetItem = union(enum) {
    literal: u21,
    range: struct { lo: u21, hi: u21 },
};

/// Allocation-free iterator over the items of a char-set spec. The single
/// place a spec is scanned; `compileCharSet` is a fold over it.
pub const SpecItems = struct {
    spec: []const u8,
    pos: usize = 0,

    /// Resolves one atom: `\-` / `\\`, or one decoded UTF-8 code point.
    fn atom(self: *SpecItems) GrammarError!u21 {
        if (self.spec[self.pos] == '\\') {
            if (self.pos + 1 >= self.spec.len) return error.InvalidCharSet;
            const e = self.spec[self.pos + 1];
            if (e != '-' and e != '\\') return error.InvalidCharSet;
            self.pos += 2;
            return e;
        }
        const seq = utf8.decode(self.spec, self.pos) orelse return error.InvalidCharSet;
        self.pos += seq.len;
        return seq.cp;
    }

    pub fn next(self: *SpecItems) GrammarError!?SetItem {
        if (self.pos >= self.spec.len) return null;
        const lo = try self.atom();
        // Range operator: an unescaped '-' with at least one more byte after it.
        if (self.pos < self.spec.len and self.spec[self.pos] == '-' and self.pos + 1 < self.spec.len) {
            self.pos += 1;
            const hi = try self.atom();
            if (lo > hi) return error.InvalidCharSet;
            return .{ .range = .{ .lo = lo, .hi = hi } };
        }
        return .{ .literal = lo };
    }
};

fn mergeRanges(a: std.mem.Allocator, items: []const CpRange) ![]const CpRange {
    if (items.len == 0) return &.{};
    const sorted = try a.dupe(CpRange, items);
    std.mem.sort(CpRange, sorted, {}, struct {
        fn lessThan(_: void, x: CpRange, y: CpRange) bool {
            return x.lo < y.lo or (x.lo == y.lo and x.hi < y.hi);
        }
    }.lessThan);
    var out: std.ArrayList(CpRange) = .empty;
    errdefer out.deinit(a);
    for (sorted) |r| {
        if (out.items.len > 0) {
            const last = &out.items[out.items.len - 1];
            const last_end: u32 = @as(u32, last.hi) + 1;
            if (@as(u32, r.lo) <= last_end) {
                if (r.hi > last.hi) last.hi = r.hi;
                continue;
            }
        }
        try out.append(a, r);
    }
    return out.toOwnedSlice(a);
}

/// Compiles a char-set spec into a code-point set: a fold over `SpecItems`
/// into sorted, merged ranges.
pub fn compileCharSet(a: std.mem.Allocator, spec: []const u8) GrammarError!CodePointSet {
    var ranges: std.ArrayList(CpRange) = .empty;
    defer ranges.deinit(a);
    var it = SpecItems{ .spec = spec };
    while (try it.next()) |item| {
        switch (item) {
            .literal => |cp| try ranges.append(a, .{ .lo = cp, .hi = cp }),
            .range => |r| try ranges.append(a, .{ .lo = r.lo, .hi = r.hi }),
        }
    }
    return .{ .ranges = try mergeRanges(a, ranges.items) };
}

// ---- walker -----------------------------------------------------------------

fn failAt(diag: *ta.Diagnostic, path: []const u8, expected: ta.Expected, err: GrammarError) GrammarError {
    diag.set(path, expected, 0, 0);
    return err;
}

fn joinPath(a: std.mem.Allocator, base: []const u8, suffix: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}{s}", .{ base, suffix });
}

fn dotPath(a: std.mem.Allocator, base: []const u8, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}.{s}", .{ base, name });
}

fn indexPath(a: std.mem.Allocator, base: []const u8, i: usize) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}[{d}]", .{ base, i });
}

fn dupe(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    return a.dupe(u8, s);
}

fn stringOrFail(reader: ta.Reader, node: ta.Node, path: []const u8) GrammarError![]const u8 {
    return node.stringValue() orelse failAt(reader.diag, path, .string, error.WrongValueType);
}

const part_keys = [_][]const u8{ "text", "one_of", "zero_or_more", "one_or_more", "optional", "choice", "until", "fragment" };
const removed_keys = [_][]const u8{ "char_class_run", "number_run", "delimited_span", "literal_set" };

pub fn isOneOf(list: []const []const u8, key: []const u8) bool {
    for (list) |k| {
        if (std.mem.eql(u8, k, key)) return true;
    }
    return false;
}

/// Walks one part value (a kind body, a fragment body, or a nested part)
/// into a normal-form `Part`. `base_path` is the TOML path of the value
/// (`"number.match"`, `"fragments.digits"`); diagnostics carry the full
/// path of the offending sub-value.
pub fn walk(ctx: LoadCtx, node: ta.Node, base_path: []const u8) GrammarError!Part {
    return walkPart(ctx, node, base_path);
}

fn walkPart(ctx: LoadCtx, node: ta.Node, path: []const u8) GrammarError!Part {
    return switch (node.tag()) {
        .string => blk: {
            const s = node.stringValue().?;
            if (s.len == 0) break :blk failAt(ctx.diag(), path, .string, error.EmptyText);
            break :blk Part{ .text = try dupe(ctx.allocator, s) };
        },
        .array => blk: {
            const list = node.arrayValue().?;
            if (list.len() == 0) break :blk failAt(ctx.diag(), path, .array, error.EmptyMatchList);
            if (list.len() == 1) break :blk walkPart(ctx, list.at(0), path);
            const kids = try ctx.allocator.alloc(Part, list.len());
            for (kids, 0..) |*slot, i| {
                slot.* = try walkPart(ctx, list.at(i), try indexPath(ctx.allocator, path, i));
            }
            break :blk Part{ .seq = kids };
        },
        .table => walkTable(ctx, node, path, false, null),
        else => failAt(ctx.diag(), path, .string, error.InvalidTokenSection),
    };
}

fn walkTable(ctx: LoadCtx, node: ta.Node, path: []const u8, skip_class: bool, class_out: ?*?[]const u8) GrammarError!Part {
    var it = try ctx.r.tableEntries(node, .{ .name = "" });
    var entries: std.ArrayList(ta.Entry) = .empty;
    var class_node: ?ta.Node = null;
    while (it.next()) |e| {
        if (skip_class and std.mem.eql(u8, e.key, "class")) {
            class_node = e.value;
            continue;
        }
        try entries.append(ctx.allocator, e);
    }
    if (class_node) |cn| {
        const s = try stringOrFail(ctx.r, cn, try dotPath(ctx.allocator, path, "class"));
        class_out.?.* = try dupe(ctx.allocator, s);
    }
    for (entries.items) |e| {
        if (isOneOf(&removed_keys, e.key)) {
            return failAt(ctx.diag(), try dotPath(ctx.allocator, path, e.key), .table, error.RemovedRecognizer);
        }
    }
    for (entries.items) |e| {
        if (!isOneOf(&part_keys, e.key)) {
            return failAt(ctx.diag(), try dotPath(ctx.allocator, path, e.key), .table, error.UnknownPartKey);
        }
    }
    if (entries.items.len != 1) {
        return failAt(ctx.diag(), path, .table, error.AmbiguousPart);
    }
    const e = entries.items[0];
    const key_path = try dotPath(ctx.allocator, path, e.key);
    if (std.mem.eql(u8, e.key, "text")) {
        const s = try stringOrFail(ctx.r, e.value, key_path);
        if (s.len == 0) return failAt(ctx.diag(), key_path, .string, error.EmptyText);
        return .{ .text = try dupe(ctx.allocator, s) };
    }
    if (std.mem.eql(u8, e.key, "one_of") or std.mem.eql(u8, e.key, "zero_or_more") or std.mem.eql(u8, e.key, "one_or_more")) {
        const s = try stringOrFail(ctx.r, e.value, key_path);
        if (s.len == 0) return failAt(ctx.diag(), key_path, .string, error.EmptyCharSet);
        const cc = compileCharSet(ctx.allocator, s) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return failAt(ctx.diag(), key_path, .string, error.InvalidCharSet),
        };
        if (std.mem.eql(u8, e.key, "one_of")) return .{ .one_of = cc };
        if (std.mem.eql(u8, e.key, "zero_or_more")) return .{ .zero_or_more = cc };
        return .{ .one_or_more = cc };
    }
    if (std.mem.eql(u8, e.key, "optional")) return walkOptional(ctx, e.value, key_path);
    if (std.mem.eql(u8, e.key, "choice")) return walkChoice(ctx, e.value, key_path);
    if (std.mem.eql(u8, e.key, "until")) return walkUntil(ctx, e.value, key_path);
    // fragment
    const s = try stringOrFail(ctx.r, e.value, key_path);
    if (s.len == 0) return failAt(ctx.diag(), key_path, .string, error.InvalidTokenSection);
    return .{ .fragment = try dupe(ctx.allocator, s) };
}

pub const KindValue = struct {
    part: Part,
    class_name: ?[]const u8,
};

/// Walks a kind value: a part, or a table whose part may carry a
/// sibling `class` string (validated by the vocabulary layer).
pub fn walkKindValue(ctx: LoadCtx, node: ta.Node, base_path: []const u8) GrammarError!KindValue {
    if (node.tag() != .table) {
        return .{ .part = try walkPart(ctx, node, base_path), .class_name = null };
    }
    var class_name: ?[]const u8 = null;
    const part = try walkTable(ctx, node, base_path, true, &class_name);
    return .{ .part = part, .class_name = class_name };
}

/// Walks a value in a part-or-list position (an `optional` body or one
/// choice alternative) into the part slice it denotes.
fn walkPartOrList(ctx: LoadCtx, node: ta.Node, path: []const u8) GrammarError![]const Part {
    if (node.arrayValue()) |list| {
        if (list.len() == 0) return failAt(ctx.diag(), path, .array, error.EmptyMatchList);
        if (list.len() == 1) {
            const one = try ctx.allocator.alloc(Part, 1);
            one[0] = try walkPart(ctx, list.at(0), path);
            return one;
        }
        const kids = try ctx.allocator.alloc(Part, list.len());
        for (kids, 0..) |*slot, i| {
            slot.* = try walkPart(ctx, list.at(i), try indexPath(ctx.allocator, path, i));
        }
        return kids;
    }
    const one = try ctx.allocator.alloc(Part, 1);
    one[0] = try walkPart(ctx, node, path);
    return one;
}

fn walkOptional(ctx: LoadCtx, node: ta.Node, path: []const u8) GrammarError!Part {
    return .{ .optional = try walkPartOrList(ctx, node, path) };
}

fn walkChoice(ctx: LoadCtx, node: ta.Node, path: []const u8) GrammarError!Part {
    const list = node.arrayValue() orelse return failAt(ctx.diag(), path, .array, error.WrongValueType);
    if (list.len() == 0) return failAt(ctx.diag(), path, .array, error.EmptyMatchList);
    if (list.len() == 1) return walkPart(ctx, list.at(0), path);
    const alts = try ctx.allocator.alloc([]const Part, list.len());
    for (alts, 0..) |*slot, i| {
        slot.* = try walkPartOrList(ctx, list.at(i), try indexPath(ctx.allocator, path, i));
    }
    return .{ .choice = alts };
}

fn walkUntil(ctx: LoadCtx, node: ta.Node, path: []const u8) GrammarError!Part {
    if (node.stringValue()) |s| {
        if (s.len == 0) return failAt(ctx.diag(), path, .string, error.EmptyUntilClose);
        return .{ .until = .{ .close = try dupe(ctx.allocator, s), .escape = null } };
    }
    if (node.tag() != .table) return failAt(ctx.diag(), path, .string, error.WrongValueType);
    var it = try ctx.r.tableEntries(node, .{ .name = "" });
    var close: ?[]const u8 = null;
    var escape: ?u21 = null;
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key, "close")) {
            const p = try joinPath(ctx.allocator, path, ".close");
            const s = try stringOrFail(ctx.r, e.value, p);
            if (s.len == 0) return failAt(ctx.diag(), p, .string, error.EmptyUntilClose);
            close = try dupe(ctx.allocator, s);
        } else if (std.mem.eql(u8, e.key, "escape")) {
            const p = try joinPath(ctx.allocator, path, ".escape");
            const s = try stringOrFail(ctx.r, e.value, p);
            const one = if (s.len == 0) null else utf8.decode(s, 0);
            if (one == null or one.?.len != s.len) return failAt(ctx.diag(), p, .string, error.InvalidUntilEscape);
            escape = one.?.cp;
        } else {
            return failAt(ctx.diag(), try dotPath(ctx.allocator, path, e.key), .table, error.UnknownPartKey);
        }
    }
    const c = close orelse return failAt(ctx.diag(), try joinPath(ctx.allocator, path, ".close"), .string, error.EmptyUntilClose);
    return .{ .until = .{ .close = c, .escape = escape } };
}

// ---- fragment table checks and resolution -----------------------------------

fn collectRefs(a: std.mem.Allocator, part: Part, out: *std.ArrayList([]const u8)) !void {
    switch (part) {
        .fragment => |name| try out.append(a, name),
        .optional => |kids| {
            for (kids) |kid| try collectRefs(a, kid, out);
        },
        .seq => |kids| {
            for (kids) |kid| try collectRefs(a, kid, out);
        },
        .choice => |alts| {
            for (alts) |alt| {
                for (alt) |kid| try collectRefs(a, kid, out);
            }
        },
        else => {},
    }
}

fn fragByName(frags: []const NamedPart, name: []const u8) ?NamedPart {
    for (frags) |f| {
        if (std.mem.eql(u8, f.name, name)) return f;
    }
    return null;
}

/// Text of a fragment cycle (`a -> b -> a`): the names on the walk stack
/// `names` joined by `" -> "`, with the repeated `name` appended.
fn cycleChain(a: std.mem.Allocator, names: []const []const u8, name: []const u8) ![]const u8 {
    const chain_parts = try a.alloc([]const u8, names.len + 1);
    @memcpy(chain_parts[0..names.len], names);
    chain_parts[chain_parts.len - 1] = name;
    return try std.mem.join(a, " -> ", chain_parts);
}

/// No fragment is named like a kind or a class.
fn checkNameClashes(a: std.mem.Allocator, frags: []const NamedPart, kind_names: []const []const u8, class_names: []const []const u8, diag: *ta.Diagnostic, path_prefix: []const u8) GrammarError!void {
    for (frags) |f| {
        const clash: ?[]const u8 = if (isOneOf(kind_names, f.name)) "kind" else if (isOneOf(class_names, f.name)) "class" else null;
        if (clash) |what| {
            diag.set(try dotPath(a, path_prefix, f.name), .table, 0, 0);
            diag.setNote(what);
            return error.FragmentNameConflict;
        }
    }
}

/// Every fragment reference names a fragment in the table (a cycle walk
/// needs every name present).
fn checkReferences(a: std.mem.Allocator, frags: []const NamedPart, diag: *ta.Diagnostic, path_prefix: []const u8) GrammarError!void {
    for (frags) |f| {
        var refs: std.ArrayList([]const u8) = .empty;
        try collectRefs(a, f.part, &refs);
        for (refs.items) |r| {
            if (fragByName(frags, r) == null) {
                diag.set(try dotPath(a, path_prefix, f.name), .table, 0, 0);
                diag.setNote(r);
                return error.UnknownFragment;
            }
        }
    }
}

const CycleState = enum { white, grey, black };

fn fragIndex(frags: []const NamedPart, name: []const u8) usize {
    for (frags, 0..) |fr, i| {
        if (std.mem.eql(u8, fr.name, name)) return i;
    }
    unreachable;
}

/// Cycle check by DFS over fragment-to-fragment references.
const CycleWalk = struct {
    a: std.mem.Allocator,
    frags: []const NamedPart,
    states: []CycleState,
    stack: std.ArrayList([]const u8) = .empty,
    diag: *ta.Diagnostic,

    fn visit(self: *CycleWalk, i: usize) GrammarError!void {
        self.states[i] = .grey;
        try self.stack.append(self.a, self.frags[i].name);
        defer _ = self.stack.pop();
        var refs: std.ArrayList([]const u8) = .empty;
        try collectRefs(self.a, self.frags[i].part, &refs);
        for (refs.items) |r| {
            const j = fragIndex(self.frags, r);
            if (self.states[j] == .grey) {
                // The grey stack slice from the repeated fragment
                // back to it is the cycle chain (`a -> b -> a`).
                var at: usize = 0;
                for (self.stack.items, 0..) |on, idx| {
                    if (std.mem.eql(u8, on, self.frags[j].name)) {
                        at = idx;
                        break;
                    }
                }
                self.diag.set(try cycleChain(self.a, self.stack.items[at..], self.frags[j].name), .table, 0, 0);
                return error.FragmentCycle;
            }
            if (self.states[j] == .white) try self.visit(j);
        }
        self.states[i] = .black;
    }
};

fn checkCycles(a: std.mem.Allocator, frags: []const NamedPart, diag: *ta.Diagnostic) GrammarError!void {
    const states = try a.alloc(CycleState, frags.len);
    for (states) |*s| s.* = .white;
    var dfs = CycleWalk{ .a = a, .frags = frags, .states = states, .diag = diag };
    for (frags, 0..) |_, i| {
        if (states[i] == .white) try dfs.visit(i);
    }
}

/// Merge-ready fragment checks: name collisions against kind and
/// class names, unknown references, and cycles over the given (merged)
/// table. `path_prefix` is the TOML path of the fragments table itself
/// (`"fragments"`); diagnostics point at `"<prefix>.<name>"`.
pub fn validateFragments(a: std.mem.Allocator, frags: []const NamedPart, kind_names: []const []const u8, class_names: []const []const u8, diag: *ta.Diagnostic, path_prefix: []const u8) GrammarError!void {
    if (frags.len > FRAGMENT_CAP) {
        diag.set(path_prefix, .table, 0, 0);
        return error.TokenExpressionTooLarge;
    }
    try checkNameClashes(a, frags, kind_names, class_names, diag, path_prefix);
    try checkReferences(a, frags, diag, path_prefix);
    try checkCycles(a, frags, diag);
}

const Resolver = struct {
    a: std.mem.Allocator,
    frags: []const NamedPart,
    diag: *ta.Diagnostic,
    count: usize = 0,
    stack: std.ArrayList([]const u8) = .empty,

    fn fail(self: *Resolver, path: []const u8, err: GrammarError) GrammarError {
        self.diag.set(path, .table, 0, 0);
        return err;
    }

    fn expandList(self: *Resolver, parts: []const Part, path: []const u8, depth: usize) GrammarError!Node {
        if (parts.len == 1) return self.expand(parts[0], path, depth);
        const kids = try self.a.alloc(Node, parts.len);
        for (kids, parts, 0..) |*slot, part, i| slot.* = try self.expand(part, try indexPath(self.a, path, i), depth + 1);
        return .{ .seq = kids };
    }

    fn expand(self: *Resolver, part: Part, path: []const u8, depth: usize) GrammarError!Node {
        if (depth > DEPTH_CAP) return self.fail(path, error.TokenExpressionTooDeep);
        self.count += 1;
        if (self.count > INST_CAP) return self.fail(path, error.TokenExpressionTooLarge);
        return switch (part) {
            .text => .{ .lit = part.text },
            .one_of => .{ .class = part.one_of },
            .zero_or_more => .{ .class_run = .{ .set = part.zero_or_more, .at_least_one = false } },
            .one_or_more => .{ .class_run = .{ .set = part.one_or_more, .at_least_one = true } },
            .until => .{ .until = part.until },
            .seq => blk: {
                const kids = try self.a.alloc(Node, part.seq.len);
                for (kids, part.seq, 0..) |*slot, kid, i| slot.* = try self.expand(kid, try indexPath(self.a, path, i), depth + 1);
                break :blk Node{ .seq = kids };
            },
            .optional => blk: {
                const inner = try self.expandList(part.optional, try dotPath(self.a, path, "optional"), depth + 1);
                const holder = try self.a.create(Node);
                holder.* = inner;
                break :blk Node{ .opt = holder };
            },
            .choice => blk: {
                const alts = try self.a.alloc(Node, part.choice.len);
                const choice_path = try dotPath(self.a, path, "choice");
                for (alts, part.choice, 0..) |*slot, alt, i| slot.* = try self.expandList(alt, try indexPath(self.a, choice_path, i), depth + 1);
                break :blk Node{ .alt = alts };
            },
            .fragment => |name| blk: {
                const f = fragByName(self.frags, name) orelse {
                    self.diag.setNote(name);
                    return self.fail(path, error.UnknownFragment);
                };
                for (self.stack.items) |on| {
                    if (std.mem.eql(u8, on, name)) {
                        return self.fail(try cycleChain(self.a, self.stack.items, name), error.FragmentCycle);
                    }
                }
                try self.stack.append(self.a, name);
                defer _ = self.stack.pop();
                const frag_path = try dotPath(self.a, "fragments", name);
                break :blk try self.expand(f.part, frag_path, depth + 1);
            },
        };
    }
};

/// Expands references against the merged fragment table into a `Node`,
/// checking the depth and instruction caps while lowering.
pub fn resolvePart(a: std.mem.Allocator, frags: []const NamedPart, part: Part, diag: *ta.Diagnostic, path: []const u8) GrammarError!Node {
    var r = Resolver{ .a = a, .frags = frags, .diag = diag };
    return r.expand(part, path, 0);
}

// ---- lowering ----------------------------------------------------------------

/// A code-point set as byte patterns: `one_byte` holds every 1-byte
/// sequence coalesced into one class (an ASCII-only set is exactly the old
/// class), `seqs` the multi-byte sequences in range order.
pub const Lowered = struct {
    one_byte: CharClass,
    has_one_byte: bool,
    seqs: []const utf8.ByteSeq,
};

/// The one lowering of a code-point set to byte sequences. The caller frees `seqs`.
pub fn lower(a: std.mem.Allocator, set: CodePointSet) GrammarError!Lowered {
    var all: std.ArrayList(utf8.ByteSeq) = .empty;
    defer all.deinit(a);
    for (set.ranges) |r| try utf8.rangeSequences(r.lo, r.hi, &all, a);
    var one: CharClass = .{};
    var has_one = false;
    var multi: std.ArrayList(utf8.ByteSeq) = .empty;
    errdefer multi.deinit(a);
    for (all.items) |bs| {
        if (bs.len == 1) {
            var b: u16 = bs.r[0].lo;
            while (b <= bs.r[0].hi) : (b += 1) one.set(@intCast(b));
            has_one = true;
        } else {
            try multi.append(a, bs);
        }
    }
    return .{ .one_byte = one, .has_one_byte = has_one, .seqs = try multi.toOwnedSlice(a) };
}

// ---- compiler to Program -----------------------------------------------------

const Compiler = struct {
    a: std.mem.Allocator,
    diag: *ta.Diagnostic,
    path: []const u8,
    insts: std.ArrayList(rec.Inst) = .empty,
    sets: std.ArrayList(CharClass) = .empty,

    fn fail(self: *Compiler, err: GrammarError) GrammarError {
        self.diag.set(self.path, .table, 0, 0);
        return err;
    }

    fn emit(self: *Compiler, inst: rec.Inst) GrammarError!usize {
        if (self.insts.items.len >= INST_CAP) return self.fail(error.TokenExpressionTooLarge);
        try self.insts.append(self.a, inst);
        return self.insts.items.len - 1;
    }

    fn setIndex(self: *Compiler, cc: CharClass) GrammarError!u8 {
        for (self.sets.items, 0..) |s, i| {
            if (std.mem.eql(bool, &s.bits, &cc.bits)) return @intCast(i);
        }
        if (self.sets.items.len >= SET_CAP) return self.fail(error.TokenExpressionTooLarge);
        try self.sets.append(self.a, cc);
        return @intCast(self.sets.items.len - 1);
    }

    fn here(self: *Compiler) u16 {
        return @intCast(self.insts.items.len);
    }

    fn byteClass(br: utf8.ByteRange) CharClass {
        var cc = CharClass{};
        var b: u16 = br.lo;
        while (b <= br.hi) : (b += 1) cc.set(@intCast(b));
        return cc;
    }

    /// Emits one alternative of a lowered class: the coalesced 1-byte class
    /// (`seq == null`) or one multi-byte sequence of byte-class instructions.
    fn emitAlternative(self: *Compiler, one_byte: CharClass, seq: ?utf8.ByteSeq) GrammarError!void {
        const bs = seq orelse {
            _ = try self.emit(.{ .set = try self.setIndex(one_byte) });
            return;
        };
        for (bs.r[0..bs.len]) |br| {
            _ = try self.emit(.{ .set = try self.setIndex(byteClass(br)) });
        }
    }

    /// Emits the matcher of one code-point set: a single `set` instruction
    /// when every member is one byte (the program of a byte-class set), else
    /// an alternation of the 1-byte class and one sequence per multi-byte
    /// range.
    fn emitClass(self: *Compiler, set: CodePointSet) GrammarError!void {
        const low = try lower(self.a, set);
        defer self.a.free(low.seqs);
        const has_one = low.has_one_byte;
        const total = low.seqs.len + @intFromBool(has_one);
        if (low.seqs.len == 0) return self.emitAlternative(low.one_byte, null);
        var jmps: std.ArrayList(usize) = .empty;
        defer jmps.deinit(self.a);
        var k: usize = 0;
        while (k < total) : (k += 1) {
            const last = k + 1 == total;
            const sp = if (last) 0 else try self.emit(.{ .split = .{ self.here() + 1, 0 } });
            if (has_one and k == 0) {
                try self.emitAlternative(low.one_byte, null);
            } else {
                try self.emitAlternative(low.one_byte, low.seqs[k - @intFromBool(has_one)]);
            }
            if (last) break;
            try jmps.append(self.a, try self.emit(.{ .jmp = 0 }));
            self.insts.items[sp].split[1] = self.here();
        }
        for (jmps.items) |j| self.insts.items[j].jmp = self.here();
    }

    fn compileNode(self: *Compiler, node: *const Node, depth: usize) GrammarError!void {
        if (depth > DEPTH_CAP) return self.fail(error.TokenExpressionTooDeep);
        switch (node.*) {
            .class => |set| try self.emitClass(set),
            .lit => |s| {
                for (s) |b| {
                    _ = try self.emit(.{ .set = try self.setIndex(CharClass.single(b)) });
                }
            },
            .class_run => |r| {
                if (r.at_least_one) {
                    const body = self.here();
                    try self.emitClass(r.set);
                    const sp = try self.emit(.{ .split = .{ body, 0 } });
                    self.insts.items[sp].split[1] = self.here();
                } else {
                    const sp = try self.emit(.{ .split = .{ self.here() + 1, 0 } });
                    try self.emitClass(r.set);
                    _ = try self.emit(.{ .jmp = @intCast(sp) });
                    self.insts.items[sp].split[1] = self.here();
                }
            },
            .until => |u| {
                _ = try self.emit(.{ .until = .{ .close = u.close, .escape = u.escape } });
            },
            .seq => |kids| {
                for (kids) |kid| try self.compileNode(&kid, depth + 1);
            },
            .opt => |child| {
                const sp = try self.emit(.{ .split = .{ self.here() + 1, 0 } });
                try self.compileNode(child, depth + 1);
                self.insts.items[sp].split[1] = self.here();
            },
            .alt => |kids| {
                var jmps: std.ArrayList(usize) = .empty;
                for (kids[0 .. kids.len - 1]) |kid| {
                    const sp = try self.emit(.{ .split = .{ self.here() + 1, 0 } });
                    try self.compileNode(&kid, depth + 1);
                    const j = try self.emit(.{ .jmp = 0 });
                    try jmps.append(self.a, j);
                    self.insts.items[sp].split[1] = self.here();
                }
                try self.compileNode(&kids[kids.len - 1], depth + 1);
                for (jmps.items) |j| self.insts.items[j].jmp = self.here();
            },
        }
    }
};

/// Compiles a `Node` to a recognizer `Program`, checking the caps
/// and rejecting a nullable match.
pub fn compile(a: std.mem.Allocator, node: Node, diag: *ta.Diagnostic, path: []const u8) GrammarError!rec.Program {
    var c = Compiler{ .a = a, .diag = diag, .path = path };
    if (nullable(&node)) {
        diag.set(path, .table, 0, 0);
        return error.NullableTokenExpression;
    }
    try c.compileNode(&node, 0);
    _ = try c.emit(.accept);
    return .{ .insts = c.insts.items, .sets = c.sets.items };
}

// ---- analyses ----------------------------------------------------------------

pub fn nullable(node: *const Node) bool {
    return switch (node.*) {
        .class, .until => false,
        .lit => |s| s.len == 0,
        .class_run => |r| !r.at_least_one,
        .seq => |kids| blk: {
            for (kids) |kid| {
                if (!nullable(&kid)) break :blk false;
            }
            break :blk true;
        },
        .alt => |kids| blk: {
            for (kids) |kid| {
                if (nullable(&kid)) break :blk true;
            }
            break :blk false;
        },
        .opt => true,
    };
}

pub fn finiteLiteral(node: *const Node) bool {
    return switch (node.*) {
        .class, .lit => true,
        .class_run, .until => false,
        .opt => finiteLiteral(node.opt),
        .seq => |kids| blk: {
            for (kids) |kid| {
                if (!finiteLiteral(&kid)) break :blk false;
            }
            break :blk true;
        },
        .alt => |kids| blk: {
            for (kids) |kid| {
                if (!finiteLiteral(&kid)) break :blk false;
            }
            break :blk true;
        },
    };
}

pub fn firstSet(node: *const Node) CharClass {
    var acc: CharClass = .{};
    firstInto(node, &acc);
    return acc;
}

/// The first byte of the encoding of `cp`. Range ends of a set are scalar
/// values or the surrogate-block edges, which share their lead byte (ED) with
/// a scalar value, so a surrogate is encoded as U+D7FF.
fn leadByte(cp: u21) u8 {
    var enc: [4]u8 = undefined;
    const scalar = if (cp >= 0xD800 and cp <= 0xDFFF) 0xD7FF else cp;
    _ = utf8.encode(scalar, &enc);
    return enc[0];
}

/// The exact first bytes of a code-point set: for each encoded-length
/// segment a range touches, the lead bytes from its low to its high end
/// (lead bytes are monotone in the code point, so none between is skipped).
fn firstBytesInto(set: CodePointSet, acc: *CharClass) void {
    const segments = [_]CpRange{ .{ .lo = 0, .hi = 0x7F }, .{ .lo = 0x80, .hi = 0x7FF }, .{ .lo = 0x800, .hi = 0xFFFF }, .{ .lo = 0x10000, .hi = 0x10FFFF } };
    for (set.ranges) |r| {
        segs: for (segments) |seg| {
            const lo = @max(r.lo, seg.lo);
            const hi = @min(r.hi, seg.hi);
            if (lo > hi) continue :segs;
            var b: u16 = leadByte(lo);
            while (b <= leadByte(hi)) : (b += 1) acc.set(@intCast(b));
        }
    }
}

fn firstInto(node: *const Node, acc: *CharClass) void {
    switch (node.*) {
        .lit => |s| {
            if (s.len > 0) acc.set(s[0]);
        },
        .class => |cps| firstBytesInto(cps, acc),
        .class_run => |r| firstBytesInto(r.set, acc),
        .until => {
            for (0..256) |i| acc.bits[i] = true;
        },
        .seq => |kids| {
            for (kids) |kid| {
                firstInto(&kid, acc);
                if (!nullable(&kid)) break;
            }
        },
        .alt => |kids| {
            for (kids) |kid| firstInto(&kid, acc);
        },
        .opt => |child| firstInto(child, acc),
    }
}

pub const RunShape = struct {
    start: CodePointSet,
    cont: CodePointSet,
};

/// The two resolved run shapes of the resemblance rule, read over
/// the expanded `Node` so references are transparent.
pub fn runShape(node: *const Node) ?RunShape {
    switch (node.*) {
        .class_run => |r| {
            if (r.at_least_one) return .{ .start = r.set, .cont = r.set };
            return null;
        },
        .seq => |kids| {
            if (kids.len != 2) return null;
            if (kids[0] == .class and kids[1] == .class_run)
                return .{ .start = kids[0].class, .cont = kids[1].class_run.set };
            return null;
        },
        else => return null,
    }
}
