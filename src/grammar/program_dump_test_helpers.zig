//! Test-only text rendering of the compiled programs of a vocabulary:
//! per kind its instructions and its set table (byte ranges). The
//! program-equality test compares this text with checked-in goldens.

const rec = @import("../parser/recognizer.zig");
const std = @import("std");
const tv = @import("token_vocab.zig");

fn writeSet(w: *std.Io.Writer, cc: rec.CharClass) !void {
    var first = true;
    var b: usize = 0;
    while (b < 256) {
        if (!cc.bits[b]) {
            b += 1;
            continue;
        }
        var e = b;
        while (e + 1 < 256 and cc.bits[e + 1]) e += 1;
        if (!first) try w.writeAll(",");
        first = false;
        if (e == b) try w.print("{x:0>2}", .{b}) else try w.print("{x:0>2}-{x:0>2}", .{ b, e });
        b = e + 1;
    }
}

pub fn dumpProgram(w: *std.Io.Writer, program: rec.Program) !void {
    for (program.insts, 0..) |inst, i| {
        switch (inst) {
            .set => |s| try w.print("  {d} set {d}\n", .{ i, s }),
            .split => |s| try w.print("  {d} split {d} {d}\n", .{ i, s[0], s[1] }),
            .jmp => |j| try w.print("  {d} jmp {d}\n", .{ i, j }),
            .until => |u| {
                try w.print("  {d} until close=", .{i});
                for (u.close) |c| try w.print("{x:0>2}", .{c});
                if (u.escape) |e| try w.print(" escape={x:0>2}\n", .{@as(u32, e)}) else try w.writeAll(" escape=none\n");
            },
            .accept => try w.print("  {d} accept\n", .{i}),
        }
    }
    for (program.sets, 0..) |cc, i| {
        try w.print("  set[{d}] = ", .{i});
        try writeSet(w, cc);
        try w.writeAll("\n");
    }
}

pub fn dumpVocabulary(a: std.mem.Allocator, vocab: tv.Vocabulary) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    for (vocab.kinds) |kind| {
        try aw.writer.print("kind {s} class={s}\n", .{ kind.name, @tagName(kind.class) });
        try dumpProgram(&aw.writer, kind.program);
    }
    return aw.written();
}
