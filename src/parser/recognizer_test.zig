//! Tests for the recognizer in `recognizer.zig`: an independent naive
//! oracle over `Node` returning every accepted end position, a test-local
//! compiler from `Node` to `Program`, and random-tree properties
//! comparing the simulation against the oracle.

const classOf = @import("../grammar/token_parts_test_helpers.zig").classOf;
const rec = @import("recognizer.zig");
const std = @import("std");

const CharClass = rec.CharClass;

const Until = struct { close: []const u8, escape: ?u8 };

/// The resolved tree the oracle and the test compiler read.
const Node = union(enum) {
    set: CharClass,
    lit: []const u8,
    run: struct { set: CharClass, at_least_one: bool },
    until: Until,
    seq: []const Node,
    alt: []const Node,
    opt: *const Node,
};

fn addEnd(arena: std.mem.Allocator, out: *std.ArrayList(usize), v: usize) !void {
    for (out.items) |e| {
        if (e == v) return;
    }
    try out.append(arena, v);
}

/// The scan for one `until`: the single end it accepts from `at`.
fn untilEnd(u: Until, src: []const u8, at: usize) usize {
    var i = at;
    while (true) {
        if (i >= src.len) return src.len;
        if (u.escape) |esc| {
            if (src[i] == esc) {
                i += 2;
                continue;
            }
        }
        if (std.mem.startsWith(u8, src[i..], u.close)) return i + u.close.len;
        i += 1;
    }
}

/// Every end position `node` accepts from `at` (exponential on purpose).
fn oracleEnds(arena: std.mem.Allocator, node: *const Node, src: []const u8, at: usize, out: *std.ArrayList(usize)) !void {
    switch (node.*) {
        .set => |cc| {
            if (src.len > at and cc.contains(src[at])) try addEnd(arena, out, at + 1);
        },
        .lit => |s| {
            if (std.mem.startsWith(u8, src[at..], s)) try addEnd(arena, out, at + s.len);
        },
        .run => |r| {
            var k: usize = 0;
            while (src.len > at + k and r.set.contains(src[at + k])) : (k += 1) {}
            var n: usize = if (r.at_least_one) 1 else 0;
            while (n != k + 1) : (n += 1) try addEnd(arena, out, at + n);
        },
        .until => |u| try addEnd(arena, out, untilEnd(u, src, at)),
        .seq => |kids| {
            var current: std.ArrayList(usize) = .empty;
            try current.append(arena, at);
            for (kids) |kid| {
                var next: std.ArrayList(usize) = .empty;
                for (current.items) |p| try oracleEnds(arena, &kid, src, p, &next);
                current = next;
            }
            for (current.items) |e| try addEnd(arena, out, e);
        },
        .alt => |kids| {
            for (kids) |kid| try oracleEnds(arena, &kid, src, at, out);
        },
        .opt => |child| {
            try addEnd(arena, out, at);
            try oracleEnds(arena, child, src, at, out);
        },
    }
}

fn oracleMax(arena: std.mem.Allocator, node: *const Node, src: []const u8, at: usize) !?usize {
    var ends: std.ArrayList(usize) = .empty;
    try oracleEnds(arena, node, src, at, &ends);
    var best: ?usize = null;
    for (ends.items) |e| {
        if (best == null or e > best.?) best = e;
    }
    return best;
}

fn nullable(node: *const Node) bool {
    return switch (node.*) {
        .set, .lit, .until => false,
        .run => |r| !r.at_least_one,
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

fn nodeFirstInto(node: *const Node, acc: *CharClass) void {
    switch (node.*) {
        .set => |cc| {
            for (0..256) |i| {
                if (cc.bits[i]) acc.bits[i] = true;
            }
        },
        .lit => |s| {
            if (s.len > 0) acc.set(s[0]);
        },
        .run => |r| {
            for (0..256) |i| {
                if (r.set.bits[i]) acc.bits[i] = true;
            }
        },
        .until => {
            for (0..256) |i| acc.bits[i] = true;
        },
        .seq => |kids| {
            for (kids) |kid| {
                nodeFirstInto(&kid, acc);
                if (!nullable(&kid)) break;
            }
        },
        .alt => |kids| {
            for (kids) |kid| nodeFirstInto(&kid, acc);
        },
        .opt => |child| nodeFirstInto(child, acc),
    }
}

// ---- test-local compiler Node -> Program ----------------------------------

const Compiler = struct {
    arena: std.mem.Allocator,
    insts: std.ArrayList(rec.Inst) = .empty,
    sets: std.ArrayList(CharClass) = .empty,

    fn emit(self: *Compiler, inst: rec.Inst) !usize {
        try self.insts.append(self.arena, inst);
        return self.insts.items.len - 1;
    }

    fn setIndex(self: *Compiler, cc: CharClass) !u8 {
        for (self.sets.items, 0..) |s, i| {
            if (std.mem.eql(bool, &s.bits, &cc.bits)) return @intCast(i);
        }
        try self.sets.append(self.arena, cc);
        return @intCast(self.sets.items.len - 1);
    }

    fn here(self: *Compiler) u16 {
        return @intCast(self.insts.items.len);
    }

    fn compileNode(self: *Compiler, node: *const Node) !void {
        switch (node.*) {
            .set => |cc| {
                _ = try self.emit(.{ .set = try self.setIndex(cc) });
            },
            .lit => |s| {
                for (s) |b| {
                    _ = try self.emit(.{ .set = try self.setIndex(CharClass.single(b)) });
                }
            },
            .run => |r| {
                const idx = try self.setIndex(r.set);
                if (r.at_least_one) {
                    const body = self.here();
                    _ = try self.emit(.{ .set = idx });
                    const sp = try self.emit(.{ .split = .{ body, 0 } });
                    self.insts.items[sp].split[1] = self.here();
                } else {
                    const sp = try self.emit(.{ .split = .{ self.here() + 1, 0 } });
                    _ = try self.emit(.{ .set = idx });
                    _ = try self.emit(.{ .jmp = @intCast(sp) });
                    self.insts.items[sp].split[1] = self.here();
                }
            },
            .until => |u| {
                _ = try self.emit(.{ .until = .{ .close = u.close, .escape = if (u.escape) |e| e else null } });
            },
            .seq => |kids| {
                for (kids) |kid| try self.compileNode(&kid);
            },
            .opt => |child| {
                const sp = try self.emit(.{ .split = .{ self.here() + 1, 0 } });
                try self.compileNode(child);
                self.insts.items[sp].split[1] = self.here();
            },
            .alt => |kids| {
                var jmps: std.ArrayList(usize) = .empty;
                for (kids[0 .. kids.len - 1]) |kid| {
                    const sp = try self.emit(.{ .split = .{ self.here() + 1, 0 } });
                    try self.compileNode(&kid);
                    const j = try self.emit(.{ .jmp = 0 });
                    try jmps.append(self.arena, j);
                    self.insts.items[sp].split[1] = self.here();
                }
                try self.compileNode(&kids[kids.len - 1]);
                for (jmps.items) |j| self.insts.items[j].jmp = self.here();
            },
        }
    }
};

fn compile(arena: std.mem.Allocator, node: *const Node) !rec.Program {
    var c: Compiler = .{ .arena = arena };
    try c.compileNode(node);
    _ = try c.emit(.accept);
    return .{ .insts = c.insts.items, .sets = c.sets.items };
}

// ---- random trees and inputs ----------------------------------------------

const Rng = struct {
    state: u64,

    fn next(self: *Rng) u64 {
        var x = self.state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.state = x;
        return x *% 0x2545F4914F6CDD1D;
    }

    fn below(self: *Rng, n: usize) usize {
        return @intCast(self.next() % @as(u64, @intCast(n)));
    }
};

fn leaf(arena: std.mem.Allocator, rng: *Rng) !*Node {
    const node = try arena.create(Node);
    const sets = [_]CharClass{ classOf("a"), classOf("b"), classOf("ab"), classOf("x"), classOf("12"), classOf(".\\") };
    const lits = [_][]const u8{ "a", "ab", "x", "b1", "." };
    const closes = [_][]const u8{ "x", "ab", "." };
    switch (rng.below(5)) {
        0 => node.* = .{ .set = sets[rng.below(sets.len)] },
        1 => node.* = .{ .lit = lits[rng.below(lits.len)] },
        2 => node.* = .{ .run = .{ .set = sets[rng.below(sets.len)], .at_least_one = rng.below(2) == 0 } },
        3 => node.* = .{ .until = .{ .close = closes[rng.below(closes.len)], .escape = if (rng.below(2) == 0) '\\' else null } },
        else => node.* = .{ .set = sets[rng.below(sets.len)] },
    }
    return node;
}

fn genTree(arena: std.mem.Allocator, rng: *Rng, depth: usize) !*Node {
    if (depth == 0) return leaf(arena, rng);
    return switch (rng.below(7)) {
        0, 1, 2, 3 => leaf(arena, rng),
        4 => blk: {
            const node = try arena.create(Node);
            const nk = 2 + rng.below(2);
            const kids = try arena.alloc(Node, nk);
            for (kids) |*kid| kid.* = (try genTree(arena, rng, depth - 1)).*;
            node.* = .{ .seq = kids };
            break :blk node;
        },
        5 => blk: {
            const node = try arena.create(Node);
            const nk = 2 + rng.below(2);
            const kids = try arena.alloc(Node, nk);
            for (kids) |*kid| kid.* = (try genTree(arena, rng, depth - 1)).*;
            node.* = .{ .alt = kids };
            break :blk node;
        },
        else => blk: {
            const node = try arena.create(Node);
            node.* = .{ .opt = try genTree(arena, rng, depth - 1) };
            break :blk node;
        },
    };
}

fn genInput(rng: *Rng, buf: []u8, min_len: usize) []const u8 {
    const alphabet = "abx1.\\";
    const len = min_len + rng.below(6 - min_len);
    for (buf[0..len]) |*b| b.* = alphabet[rng.below(alphabet.len)];
    return buf[0..len];
}

test "oracle: hand cases pin the reference semantics" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const u: Node = .{ .until = .{ .close = "x", .escape = '\\' } };
    try std.testing.expectEqual(@as(usize, 3), try oracleMax(a, &u, "abx", 0));
    try std.testing.expectEqual(@as(usize, 2), try oracleMax(a, &u, "ab", 0));
    try std.testing.expectEqual(@as(usize, 5), try oracleMax(a, &u, "a\\xbx", 0));
    try std.testing.expectEqual(@as(usize, 2), try oracleMax(a, &u, "a\\", 0));
    const seq_node: Node = .{ .seq = &.{ .{ .lit = "a" }, .{ .until = .{ .close = "x", .escape = null } }, .{ .lit = "b" } } };
    try std.testing.expectEqual(@as(?usize, null), try oracleMax(a, &seq_node, "a1x2xb", 0));
    try std.testing.expectEqual(@as(?usize, 4), try oracleMax(a, &seq_node, "a1xb", 0));
}

test "match: equals the oracle maximum on random trees" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var seed: u64 = 1;
    while (seed != 65) : (seed += 1) {
        var rng = Rng{ .state = seed *% 0x9E3779B97F4A7C15 };
        const tree = try genTree(a, &rng, 3);
        const prog = try compile(a, tree);
        var buf: [6]u8 = undefined;
        var stats: rec.Stats = .{};
        for (0..3) |_| {
            const src = genInput(&rng, &buf, 0);
            const want = try oracleMax(a, tree, src, 0);
            const got = rec.match(true, prog, src, 0, &stats);
            try std.testing.expectEqual(want, got);
        }
    }
}

test "match: progress on random non-nullable trees" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var seed: u64 = 100;
    while (seed != 164) : (seed += 1) {
        var rng = Rng{ .state = seed *% 0x9E3779B97F4A7C15 };
        const tree = try genTree(a, &rng, 3);
        if (nullable(tree)) continue;
        const prog = try compile(a, tree);
        var buf: [6]u8 = undefined;
        var stats: rec.Stats = .{};
        const src = genInput(&rng, &buf, 1);
        if (rec.match(true, prog, src, 0, &stats)) |end| {
            try std.testing.expect(end > 0);
        }
    }
}

test "match: first byte of every match is in the node first set" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var seed: u64 = 200;
    while (seed != 264) : (seed += 1) {
        var rng = Rng{ .state = seed *% 0x9E3779B97F4A7C15 };
        const tree = try genTree(a, &rng, 3);
        const prog = try compile(a, tree);
        var buf: [6]u8 = undefined;
        var stats: rec.Stats = .{};
        const src = genInput(&rng, &buf, 1);
        if (rec.match(true, prog, src, 0, &stats)) |end| {
            if (end > 0) {
                var first: CharClass = .{};
                nodeFirstInto(tree, &first);
                try std.testing.expect(first.contains(src[0]));
            }
        }
    }
}

test "match: until accepts exactly the scan end, also composed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var stats: rec.Stats = .{};
    const u: Node = .{ .until = .{ .close = "x", .escape = '\\' } };
    const prog_u = try compile(a, &u);
    try std.testing.expectEqual(@as(?usize, 3), rec.match(true, prog_u, "abx", 0, &stats));
    try std.testing.expectEqual(@as(?usize, 2), rec.match(true, prog_u, "ab", 0, &stats));
    try std.testing.expectEqual(@as(?usize, 5), rec.match(true, prog_u, "a\\xbx", 0, &stats));
    try std.testing.expectEqual(@as(?usize, 2), rec.match(true, prog_u, "a\\", 0, &stats));
    // Multi-byte close: a partial prefix in the content must not survive a
    // mismatching byte (KMP fallback uses the current byte, not a stale one).
    const uu3: Node = .{ .until = .{ .close = "\"\"\"", .escape = null } };
    const prog_uu3 = try compile(a, &uu3);
    try std.testing.expectEqual(@as(?usize, 6), rec.match(true, prog_uu3, "a\"b\"\"\"", 0, &stats));
    try std.testing.expectEqual(@as(?usize, 5), rec.match(true, prog_uu3, "ab\"\"\"", 0, &stats));

    const seq_node: Node = .{ .seq = &.{ .{ .lit = "a" }, .{ .until = .{ .close = "x", .escape = null } }, .{ .lit = "b" } } };
    const prog_seq = try compile(a, &seq_node);
    try std.testing.expectEqual(@as(?usize, null), rec.match(true, prog_seq, "a1x2xb", 0, &stats));
    try std.testing.expectEqual(@as(?usize, 4), rec.match(true, prog_seq, "a1xb", 0, &stats));

    const opt_node: Node = .{ .seq = &.{ .{ .opt = &Node{ .until = .{ .close = "x", .escape = null } } }, .{ .lit = "b" } } };
    const prog_opt = try compile(a, &opt_node);
    try std.testing.expectEqual(@as(?usize, 1), rec.match(true, prog_opt, "b", 0, &stats));
    try std.testing.expectEqual(@as(?usize, 2), rec.match(true, prog_opt, "xb", 0, &stats));

    const alt_node: Node = .{ .alt = &.{ .{ .seq = &.{ .{ .lit = "a" }, .{ .until = .{ .close = "x", .escape = null } } } }, .{ .lit = "ab" } } };
    const prog_alt = try compile(a, &alt_node);
    try std.testing.expectEqual(@as(?usize, 3), rec.match(true, prog_alt, "abx", 0, &stats));
}

test "match: live-state count stays within the instruction cap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var seed: u64 = 300;
    while (seed != 340) : (seed += 1) {
        var rng = Rng{ .state = seed *% 0x9E3779B97F4A7C15 };
        const tree = try genTree(a, &rng, 3);
        const prog = try compile(a, tree);
        var buf: [6]u8 = undefined;
        var stats: rec.Stats = .{};
        const src = genInput(&rng, &buf, 1);
        _ = rec.match(true, prog, src, 0, &stats);
        try std.testing.expect(stats.live_max <= rec.INST_CAP);
    }
}

test "choose: longest wins, ties go to the earlier kind; first kept for the replay" {
    const cands = [_]rec.Candidate{
        .{ .kind_index = 0, .len = 1 },
        .{ .kind_index = 1, .len = 4 },
        .{ .kind_index = 2, .len = 4 },
    };
    try std.testing.expectEqual(@as(?u16, 1), rec.choose(.longest, &cands));
    try std.testing.expectEqual(@as(?u16, 0), rec.choose(.first, &cands));
    const tied = [_]rec.Candidate{
        .{ .kind_index = 2, .len = 3 },
        .{ .kind_index = 0, .len = 3 },
        .{ .kind_index = 1, .len = 1 },
    };
    try std.testing.expectEqual(@as(?u16, 0), rec.choose(.longest, &tied));
    try std.testing.expectEqual(@as(?u16, null), rec.choose(.longest, &.{}));
}
