//! One recognizer compiled to a non-backtracking Program (task token-vocabulary
//! 5.2): a Pike/Thompson set simulation over `Inst`s. `match` runs the
//! program with a set of live threads advanced one byte at a time and
//! remembers the last position at which `accept` was live.

const utf8 = @import("../utf8.zig");

/// A 256-entry membership bitset (the same shape the tokenizer compiles
/// char-set specs into).
pub const CharClass = struct {
    bits: [256]bool = [_]bool{false} ** 256,

    pub fn set(self: *CharClass, c: u8) void {
        self.bits[c] = true;
    }

    pub fn contains(self: CharClass, c: u8) bool {
        return self.bits[c];
    }

    pub fn single(c: u8) CharClass {
        var cc: CharClass = .{};
        cc.set(c);
        return cc;
    }

    pub fn of(bytes: []const u8) CharClass {
        var cc: CharClass = .{};
        for (bytes) |b| cc.set(b);
        return cc;
    }
};

/// Hard caps: fixed matcher arrays are sized by these,
/// so a match attempt allocates nothing.
pub const INST_CAP: usize = 255;
pub const SET_CAP: usize = 64;

/// One `until` instruction: consume through the first unescaped `close`
/// (or to end of input), scanning with a KMP prefix state (see `untilStep`).
pub const UntilInst = struct {
    close: []const u8,
    /// One code point; the code point after it is skipped.
    escape: ?u21,
};

pub const Inst = union(enum) {
    /// Consume one byte belonging to `sets[index]`.
    set: u8,
    /// Epsilon branch to one of two instruction indices.
    split: [2]u16,
    /// Epsilon jump.
    jmp: u16,
    /// Consume through the first unescaped close.
    until: UntilInst,
    accept,
};

pub const Program = struct {
    insts: []const Inst,
    sets: []const CharClass,
};

/// Test-only counters, gated by the comptime `count` flag at call sites
/// (the `ScanStats` pattern in the engine).
pub const Stats = struct {
    bytes_examined: usize = 0,
    attempts: usize = 0,
    live_max: usize = 0,
};

const Thread = struct { pc: u16, aux: u32 };

/// `aux` of a thread at an `until`: the KMP prefix length of `close` in the
/// low bits, the matched bytes of the escape's encoding, and the bytes still
/// to skip after a complete escape (the code point that follows it).
const kmp_mask: u32 = 0x00FF_FFFF;
const esc_shift = 24;
const skip_shift = 28;

const UntilStep = union(enum) { stay: u32, exit };

/// One byte of an `until` scan at `source[pos]`. After a complete escape the
/// scan skips one code point (`utf8.next`) and starts the close prefix over.
fn untilStep(u: UntilInst, aux: u32, source: []const u8, pos: usize) UntilStep {
    if (u.close.len == 0) return .exit;
    const byte = source[pos];
    const skip = aux >> skip_shift;
    if (skip != 0) return .{ .stay = (skip - 1) << skip_shift };
    var esc_done: u32 = 0;
    if (u.escape) |esc| {
        var enc: [4]u8 = undefined;
        const n = utf8.encode(esc, &enc);
        const got = (aux >> esc_shift) & 0x7;
        const next_got: u32 = if (byte == enc[got]) got + 1 else @intFromBool(byte == enc[0]);
        if (next_got == n) {
            const follow: u32 = if (pos + 1 < source.len) utf8.next(source, pos + 1).len else 0;
            return .{ .stay = follow << skip_shift };
        }
        esc_done = next_got << esc_shift;
    }
    return switch (closeStep(u.close, aux & kmp_mask, byte)) {
        .exit => .exit,
        .stay => |kmp| .{ .stay = kmp | esc_done },
    };
}

/// The KMP step of the close text: the new prefix length, or exit when
/// `byte` completes `close`.
fn closeStep(close: []const u8, kmp_aux: u32, byte: u8) UntilStep {
    const kmp: usize = @intCast(kmp_aux);
    if (kmp + 1 == close.len and byte == close[kmp]) return .exit;
    var cand: usize = @min(close.len - 1, kmp + 1);
    while (cand > 0) : (cand -= 1) {
        var ok = true;
        var j: usize = 0;
        while (j != cand) : (j += 1) {
            const sb: u8 = if (kmp + 1 - cand + j == kmp) byte else close[kmp + 1 - cand + j];
            if (sb != close[j]) {
                ok = false;
                break;
            }
        }
        if (ok) return .{ .stay = @intCast(cand) };
    }
    return .{ .stay = 0 };
}

const Sim = struct {
    prog: Program,
    seen: [INST_CAP]u32 = [_]u32{0} ** INST_CAP,
    gen: u32 = 0,

    fn addThread(self: *Sim, list: *[INST_CAP]Thread, n: *usize, pc: u16, aux: u32) void {
        switch (self.prog.insts[pc]) {
            .split => |s| {
                if (self.seen[pc] == self.gen) return;
                self.seen[pc] = self.gen;
                self.addThread(list, n, s[0], 0);
                self.addThread(list, n, s[1], 0);
            },
            .jmp => |t| {
                if (self.seen[pc] == self.gen) return;
                self.seen[pc] = self.gen;
                self.addThread(list, n, t, 0);
            },
            else => {
                for (list[0..n.*]) |th| {
                    if (th.pc == pc and th.aux == aux) return;
                }
                if (n.* >= INST_CAP) return;
                list[n.*] = .{ .pc = pc, .aux = aux };
                n.* += 1;
            },
        }
    }
};

fn hasAccept(prog: Program, list: []const Thread) bool {
    for (list) |th| {
        if (prog.insts[th.pc] == .accept) return true;
    }
    return false;
}

/// The set of a program that is exactly one run of one set (`set s`,
/// `split 0 2`, `accept`: at least one byte of `s`), or null.
fn singleRun(prog: Program) ?CharClass {
    if (prog.insts.len != 3) return null;
    const first = switch (prog.insts[0]) {
        .set => |idx| idx,
        else => return null,
    };
    const looped = switch (prog.insts[1]) {
        .split => |s| s[0] == 0 and s[1] == 2,
        else => false,
    };
    if (!looped or prog.insts[2] != .accept) return null;
    return prog.sets[first];
}
/// The longest run of `cc` bytes at `at`, with the same counters as the
/// set simulation (each byte advanced over counts once, including the
/// one that ends the run).
fn runMatch(comptime count: bool, cc: CharClass, source: []const u8, at: usize, stats: *Stats) ?usize {
    var pos = at;
    while (pos < source.len and cc.contains(source[pos])) : (pos += 1) {}
    if (comptime count) {
        stats.bytes_examined += pos - at + @intFromBool(pos < source.len);
        if (stats.live_max < 1) stats.live_max = 1;
    }
    return if (pos > at) pos else null;
}
/// The longest accepted end position of `prog` at `at`, or null: set
/// simulation over live threads, remembering the last accept position.
/// Threads resting at an `until` instruction carry its scan state in
/// `aux`; at end of input they exit to their next instruction.
pub fn match(comptime count: bool, prog: Program, source: []const u8, at: usize, stats: *Stats) ?usize {
    if (comptime count) stats.attempts += 1;
    if (singleRun(prog)) |cc| return runMatch(count, cc, source, at, stats);
    var sim = Sim{ .prog = prog };
    var clist: [INST_CAP]Thread = undefined;
    var nlist: [INST_CAP]Thread = undefined;
    var cn: usize = 0;
    sim.gen += 1;
    sim.addThread(&clist, &cn, 0, 0);
    if (comptime count) {
        if (cn > stats.live_max) stats.live_max = cn;
    }
    var best: ?usize = null;
    var pos = at;
    while (true) {
        if (hasAccept(prog, clist[0..cn])) best = pos;
        if (pos == source.len) {
            var guard: usize = 0;
            while (guard != INST_CAP + 1) : (guard += 1) {
                var has_until = false;
                for (clist[0..cn]) |th| {
                    if (prog.insts[th.pc] == .until) has_until = true;
                }
                if (!has_until) break;
                sim.gen += 1;
                var nn: usize = 0;
                for (clist[0..cn]) |th| {
                    if (prog.insts[th.pc] == .until) {
                        sim.addThread(&nlist, &nn, th.pc + 1, 0);
                    } else {
                        sim.addThread(&nlist, &nn, th.pc, th.aux);
                    }
                }
                clist = nlist;
                cn = nn;
            }
            if (hasAccept(prog, clist[0..cn])) best = pos;
            break;
        }
        if (cn == 0) break;
        const byte = source[pos];
        sim.gen += 1;
        var nn: usize = 0;
        for (clist[0..cn]) |th| {
            switch (prog.insts[th.pc]) {
                .set => |idx| {
                    if (prog.sets[idx].contains(byte)) sim.addThread(&nlist, &nn, th.pc + 1, 0);
                },
                .until => |u| switch (untilStep(u, th.aux, source, pos)) {
                    .stay => |aux| sim.addThread(&nlist, &nn, th.pc, aux),
                    .exit => sim.addThread(&nlist, &nn, th.pc + 1, 0),
                },
                else => {},
            }
        }
        clist = nlist;
        cn = nn;
        pos += 1;
        if (comptime count) {
            stats.bytes_examined += 1;
            if (cn > stats.live_max) stats.live_max = cn;
        }
    }
    return best;
}

/// The cross-kind winner rule: `first` takes the earliest kind in
/// vocabulary order, `longest` the longest match with ties to the earlier
/// kind. `tokenize` always uses `longest`; `first` exists so the Alloy
/// `first` predicate stays replayable against the real chooser and so
/// tests can compare the two rules.
pub const Rule = enum { first, longest };

pub const Candidate = struct {
    kind_index: u16,
    len: usize,
};

pub fn choose(rule: Rule, cands: []const Candidate) ?u16 {
    var best: ?Candidate = null;
    for (cands) |cand| {
        const better = switch (rule) {
            .first => best == null or cand.kind_index < best.?.kind_index,
            .longest => best == null or cand.len > best.?.len or
                (cand.len == best.?.len and cand.kind_index < best.?.kind_index),
        };
        if (better) best = cand;
    }
    return if (best) |b| b.kind_index else null;
}
