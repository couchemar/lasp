//! Rewrites (`zig build docs`) or checks (`zig build docs-check`) the generated
//! blocks of every Generated_Document in `usage_docs.targets` (the reference
//! `AGENT_USAGE.md` and the consumer guide). The renderers and the marker
//! parser are the ones the drift tests in `zig build test` use
//! (`src/cli/usage_docs.zig`).
//!
//! Usage: gen_usage_docs [--check]
//! Exit codes: 0 done (or no drift), 1 drift found by --check, 2 usage error,
//! unreadable or unwritable file, or a marker problem (nothing written).
const std = @import("std");
const usage_docs = @import("usage_docs");
const exit_ok: u8 = 0;
const exit_drift: u8 = 1;
const exit_failure: u8 = 2;
pub fn main(init: std.process.Init) !void {
    var err_buffer: [2048]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(init.io, &err_buffer);
    const stderr = &stderr_writer.interface;
    const code = try run(init, stderr);
    try stderr.flush();
    if (code != exit_ok) {
        std.process.exit(code);
    }
}
fn run(init: std.process.Init, stderr: *std.Io.Writer) !u8 {
    const io = init.io;
    const gpa = init.gpa;
    var check_only = false;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa);
    defer args.deinit();
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--check")) {
            check_only = true;
        } else {
            try stderr.print("error: unknown argument: {s}\nusage: gen_usage_docs [--check]\n", .{arg});
            return exit_failure;
        }
    }
    var texts: [usage_docs.targets.len][]u8 = undefined;
    var read: usize = 0;
    defer for (texts[0..read]) |t| gpa.free(t);
    for (usage_docs.targets) |path| {
        texts[read] = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(8 << 20)) catch |err| {
            try stderr.print("error: cannot read {s}: {s}\n", .{ path, @errorName(err) });
            return exit_failure;
        };
        read += 1;
    }
    if (check_only) {
        return checkAll(gpa, stderr, &texts);
    }
    return rewriteAll(gpa, io, stderr, &texts);
}
/// Reports every marker problem and the first drifted block of every target.
fn checkAll(gpa: std.mem.Allocator, stderr: *std.Io.Writer, texts: []const []u8) !u8 {
    var code = exit_ok;
    for (usage_docs.targets, texts) |path, text| {
        switch (try usage_docs.check(gpa, text)) {
            .current => {},
            .problem => |p| {
                try usage_docs.formatProblem(stderr, path, p);
                code = exit_failure;
            },
            .drift => |d| {
                try usage_docs.formatDrift(stderr, path, d);
                code = @max(code, exit_drift);
            },
        }
    }
    return code;
}
/// Regenerates every target and writes only when every target regenerated.
fn rewriteAll(gpa: std.mem.Allocator, io: std.Io, stderr: *std.Io.Writer, texts: []const []u8) !u8 {
    var fresh: [usage_docs.targets.len][]u8 = undefined;
    var made: usize = 0;
    defer for (fresh[0..made]) |t| gpa.free(t);
    var failed = false;
    for (usage_docs.targets, texts) |path, text| {
        switch (try usage_docs.regenerate(gpa, text)) {
            .text => |t| {
                fresh[made] = t;
                made += 1;
            },
            .problem => |p| {
                try usage_docs.formatProblem(stderr, path, p);
                failed = true;
            },
        }
    }
    if (failed) {
        return exit_failure;
    }
    for (usage_docs.targets, texts, fresh[0..made]) |path, text, new_text| {
        if (std.mem.eql(u8, new_text, text)) {
            continue;
        }
        writeAtomic(io, path, new_text) catch |err| {
            try stderr.print("error: cannot write {s}: {s}\n", .{ path, @errorName(err) });
            return exit_failure;
        };
    }
    return exit_ok;
}
/// Writes `data` to a temporary file next to `path` and renames it over `path`,
/// so a failed write leaves the original untouched.
fn writeAtomic(io: std.Io, path: []const u8, data: []const u8) !void {
    var atomic = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, data);
    try atomic.replace(io);
}
