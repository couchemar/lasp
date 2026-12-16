//! `lasp agents`: prints the consumer guide (`templates/AGENTS.lasp-consumer.md`).
const std = @import("std");
/// The guide, byte for byte.
pub const text: []const u8 = @embedFile("agents_template");
/// Writes the guide to `stdout`; reads no file and no stdin.
pub fn run(stdout: *std.Io.Writer) !void {
    try stdout.writeAll(text);
}
