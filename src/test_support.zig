const std = @import("std");

/// Scratch directory for CLI tests that must create files (fixture trees,
/// throwaway grammars, `.lasp/grammars`). It lives under `.zig-cache/tmp`
/// (`std.testing.tmpDir`: unique random name, removed by `deinit`), never in the
/// repo root. `tests`, `examples`, and `tools` are symlinked into it, so after
/// `enter()` the spawned binary runs with the sandbox as its cwd and
/// repo-relative arguments (`tests/fixtures/...`, `examples/grammars/...`,
/// `tools/grammars/...`) plus sandbox-relative ones (`tree/a.erl`,
/// `.lasp/grammars`) resolve exactly as they did from the repo root, so output
/// and error-message assertions are unchanged.
pub const Sandbox = struct {
    allocator: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    /// Absolute sandbox path.
    abs: []u8,
    /// Absolute path of the binary under test (the child's cwd is not the repo root).
    bin: []u8,

    pub const Options = struct {
        /// Symlink the repo's `tests` and `examples` into the sandbox.
        link_repo: bool,
    };

    pub fn init(allocator: std.mem.Allocator) !Sandbox {
        return initWith(allocator, .{ .link_repo = true });
    }

    /// A sandbox with no repository links: the `.feature` runner's scratch directory,
    /// which holds only the files a Scenario declares.
    pub fn initBare(allocator: std.mem.Allocator) !Sandbox {
        return initWith(allocator, .{ .link_repo = false });
    }

    pub fn initWith(allocator: std.mem.Allocator, options: Options) !Sandbox {
        const io = std.testing.io;
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const abs = try allocator.dupe(u8, buf[0..try tmp.dir.realPath(io, &buf)]);
        errdefer allocator.free(abs);
        const repo = buf[0..try std.Io.Dir.cwd().realPathFile(io, ".", &buf)];
        const bin = try std.fmt.allocPrint(allocator, "{s}/zig-out/bin/lasp", .{repo});
        errdefer allocator.free(bin);
        if (options.link_repo) for ([_][]const u8{ "tests", "examples", "tools" }) |name| {
            const target = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ repo, name });
            defer allocator.free(target);
            try tmp.dir.symLink(io, target, name, .{ .is_directory = true });
        };
        return .{ .allocator = allocator, .tmp = tmp, .abs = abs, .bin = bin };
    }

    /// The sandbox as the value `runLasp`/`runLaspWithStdin`/`runLaspEarlyClose`
    /// take, so spawns use this sandbox as cwd.
    pub fn active(self: *const Sandbox) ActiveSandbox {
        return .{ .cwd = self.abs, .bin = self.bin };
    }

    pub fn deinit(self: *Sandbox) void {
        self.tmp.cleanup();
        self.allocator.free(self.abs);
        self.allocator.free(self.bin);
    }

    /// Caller-owned absolute path of `rel` inside the sandbox.
    pub fn join(self: *const Sandbox, rel: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.abs, rel });
    }
};

pub const ActiveSandbox = struct { cwd: []const u8, bin: []const u8 };

pub fn laspBinary(sandbox: ?ActiveSandbox) []const u8 {
    return if (sandbox) |a| a.bin else "zig-out/bin/lasp";
}

pub fn laspCwd(sandbox: ?ActiveSandbox) std.process.Child.Cwd {
    return if (sandbox) |a| .{ .path = a.cwd } else .inherit;
}

pub fn runLasp(allocator: std.mem.Allocator, args: []const []const u8, sandbox: ?ActiveSandbox) !struct { stdout: []u8, stderr: []u8, term: std.process.Child.Term } {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, laspBinary(sandbox));
    for (args) |a| try argv.append(allocator, a);
    const result = try std.process.run(allocator, std.testing.io, .{ .argv = argv.items, .cwd = laspCwd(sandbox) });
    return .{ .stdout = result.stdout, .stderr = result.stderr, .term = result.term };
}

pub fn writeFixtureFile(dir: std.Io.Dir, io: std.Io, path: []const u8, content: []const u8) !void {
    const file = try dir.createFile(io, path, .{});
    var buf: [4096]u8 = undefined;
    var w = file.writer(io, &buf);
    try w.interface.writeAll(content);
    try w.interface.flush();
    file.close(io);
}

/// Creates (inside the given sandbox) a dir tree with a `.erl`, a `.py`, an unmatched `.txt`, a
/// recursive `.erl` in a subdirectory, and a grammar dir where the Erlang
/// grammar declares `.erl` and the Python grammar `.py`.
pub const ParseDirFixture = struct {
    tree: []const u8,
    grammars: []const u8,
};

pub fn makeParseDirFixture(allocator: std.mem.Allocator, sb: *const Sandbox) !ParseDirFixture {
    const io = std.testing.io;
    const dir = sb.tmp.dir;
    const tree = "test_parsedir_tree";
    const grammars = "test_parsedir_grammars";
    try dir.createDir(io, tree, .default_dir);
    try dir.createDir(io, tree ++ "/sub", .default_dir);
    try dir.createDir(io, grammars, .default_dir);
    try writeFixtureFile(dir, io, tree ++ "/a.erl", "foo() -> 1.\n");
    try writeFixtureFile(dir, io, tree ++ "/b.py", "bar()\n");
    try writeFixtureFile(dir, io, tree ++ "/notes.txt", "irrelevant\n");
    try writeFixtureFile(dir, io, tree ++ "/sub/c.erl", "baz() -> 2.\n");

    const erlang = try std.fmt.allocPrint(allocator, "[language]\nname = \"erlang\"\nextensions = [\".erl\"]\n\n[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\"]\n", .{});
    const python = try std.fmt.allocPrint(allocator, "[language]\nname = \"python\"\nextensions = [\".py\"]\n\n[[patterns]]\ntype = \"function\"\nsequence = [\"identifier\", \"(\", \")\"]\n", .{});
    try writeFixtureFile(dir, io, grammars ++ "/erlang.toml", erlang);
    try writeFixtureFile(dir, io, grammars ++ "/python.toml", python);
    allocator.free(erlang);
    allocator.free(python);

    return .{ .tree = tree, .grammars = grammars };
}

/// Asserts the EXPECTED post-fix behavior for one parse-dir form:
/// exit zero, valid JSON array, every entry's `file` is `.erl`/`.py`, the
/// `.txt` appears in no entry, and no `failed to read file` on stderr.
pub fn expectParseDirOk(result: anytype, allocator: std.mem.Allocator) !void {
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "failed to read file") == null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "notes.txt") == null);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, result.stdout, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value == .array);
    for (parsed.value.array.items) |entry| {
        const f = entry.object.get("file").?.string;
        try std.testing.expect(
            std.mem.endsWith(u8, f, ".erl") or std.mem.endsWith(u8, f, ".py"),
        );
        try std.testing.expect(entry.object.get("grammar").? == .string);
        try std.testing.expect(entry.object.get("events").? == .array);
        try std.testing.expect(std.mem.indexOf(u8, f, "notes.txt") == null);
    }
}

/// Spawns LASP, reads exactly `prefix_len` bytes of stdout, closes the read end
/// (simulating `head -c N`), then waits. Returns the term and captured stderr.
pub fn runLaspEarlyClose(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    prefix_len: usize,
    sandbox: ?ActiveSandbox,
) !struct { term: std.process.Child.Term, stderr: []u8 } {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, laspBinary(sandbox));
    for (args) |a| try argv.append(allocator, a);
    var child = try std.process.spawn(std.testing.io, .{
        .argv = argv.items,
        .cwd = laspCwd(sandbox),
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer if (child.stdout) |f| f.close(std.testing.io);
    defer if (child.stderr) |f| f.close(std.testing.io);

    // Drain a small prefix of stdout, then close the read end.
    var buf: [4096]u8 = undefined;
    if (child.stdout) |out| {
        var prefix_read: usize = 0;
        var r = out.reader(std.testing.io, &buf);
        while (prefix_read < prefix_len) {
            var slices = [1][]u8{buf[prefix_read..]};
            const n = try r.interface.readVec(&slices);
            if (n == 0) break;
            prefix_read += n;
        }
        out.close(std.testing.io);
        child.stdout = null;
    }

    const term = try child.wait(std.testing.io);

    var stderr_out: []u8 = &[_]u8{};
    if (child.stderr) |err_f| {
        var ebuf: [4096]u8 = undefined;
        var er = err_f.reader(std.testing.io, &ebuf);
        stderr_out = try er.interface.allocRemaining(allocator, .limited(1 << 20));
        child.stderr = null;
    }
    return .{ .term = term, .stderr = stderr_out };
}

pub fn runLaspWithStdin(allocator: std.mem.Allocator, args: []const []const u8, stdin_data: []const u8, sandbox: ?ActiveSandbox) !struct { stdout: []u8, stderr: []u8, term: std.process.Child.Term } {
    const io = std.testing.io;
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, laspBinary(sandbox));
    for (args) |a| try argv.append(allocator, a);
    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .cwd = laspCwd(sandbox),
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io);

    // Write stdin data and close the pipe
    if (child.stdin) |stdin_file| {
        var wbuf: [4096]u8 = undefined;
        var writer = stdin_file.writer(io, &wbuf);
        try writer.interface.writeAll(stdin_data);
        try writer.interface.flush();
        stdin_file.close(io);
        child.stdin = null;
    }

    // Collect stdout and stderr concurrently (mirrors std.process.run).
    var multi_reader_buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: std.Io.File.MultiReader = undefined;
    multi_reader.init(allocator, io, multi_reader_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi_reader.deinit();

    while (multi_reader.fill(64, .none)) |_| {} else |err| switch (err) {
        error.EndOfStream => {},
        else => return err,
    }
    try multi_reader.checkAnyError();

    const term = try child.wait(io);

    const stdout_slice = try multi_reader.toOwnedSlice(0);
    errdefer allocator.free(stdout_slice);
    const stderr_slice = try multi_reader.toOwnedSlice(1);

    return .{ .stdout = stdout_slice, .stderr = stderr_slice, .term = term };
}

/// Asserts every non-empty stderr line starts with `error: ` and that
/// `error: error:` occurs nowhere.
pub fn expectOnePrefixPerLine(stderr: []const u8) !void {
    try std.testing.expect(std.mem.indexOf(u8, stderr, "error: error:") == null);
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try std.testing.expect(std.mem.startsWith(u8, line, "error: "));
    }
}

pub fn expectFatalResultOnePrefix(term: std.process.Child.Term, stdout: []const u8, stderr: []const u8, expected_stderr: ?[]const u8) !void {
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 1 }, term);
    try std.testing.expectEqual(@as(usize, 0), stdout.len);
    try expectOnePrefixPerLine(stderr);
    if (expected_stderr) |exp| try std.testing.expectEqualStrings(exp, stderr);
}
