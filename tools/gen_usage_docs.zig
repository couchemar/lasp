//! Rewrites (`zig build docs`) or checks (`zig build docs-check`) the generated
//! flag tables of AGENT_USAGE.md. The renderer and the marker parser are the
//! ones the drift test in `zig build test` uses (`src/cli/usage_docs.zig`).
//!
//! Usage: gen_usage_docs [--check]
//! Exit codes: 0 done (or no drift), 1 drift found by --check, 2 usage error,
//! unreadable or unwritable file, or a marker problem (nothing written).
const std = @import("std");
const usage_docs = @import("usage_docs");

const target_path = "AGENT_USAGE.md";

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

    const text = std.Io.Dir.cwd().readFileAlloc(io, target_path, gpa, .limited(8 << 20)) catch |err| {
        try stderr.print("error: cannot read {s}: {s}\n", .{ target_path, @errorName(err) });
        return exit_failure;
    };
    defer gpa.free(text);

    if (check_only) {
        switch (try usage_docs.check(gpa, text)) {
            .current => return exit_ok,
            .problem => |p| {
                try usage_docs.formatProblem(stderr, target_path, p);
                return exit_failure;
            },
            .drift => |d| {
                try usage_docs.formatDrift(stderr, target_path, d);
                return exit_drift;
            },
        }
    }

    const fresh = switch (try usage_docs.regenerate(gpa, text)) {
        .text => |t| t,
        .problem => |p| {
            try usage_docs.formatProblem(stderr, target_path, p);
            return exit_failure;
        },
    };
    defer gpa.free(fresh);
    if (std.mem.eql(u8, fresh, text)) {
        return exit_ok;
    }
    writeAtomic(io, fresh) catch |err| {
        try stderr.print("error: cannot write {s}: {s}\n", .{ target_path, @errorName(err) });
        return exit_failure;
    };
    return exit_ok;
}

/// Writes `data` to a temporary file next to the target and renames it over the
/// target, so a failed write leaves the original untouched.
fn writeAtomic(io: std.Io, data: []const u8) !void {
    var atomic = try std.Io.Dir.cwd().createFileAtomic(io, target_path, .{ .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, data);
    try atomic.replace(io);
}
