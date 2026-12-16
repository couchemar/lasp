//! The generated blocks of the Generated_Documents (`targets`: AGENT_USAGE.md
//! and the consumer guide): the one marker parser, the splice that rewrites
//! block bodies and the drift check. The generator (`zig build docs`,
//! `zig build docs-check`) and the drift tests in `zig build test` both call
//! `check` and `regenerate`; nothing else finds a marker.
//!
//! A block is
//!
//!     <!-- generated:flags parse -->
//!     ...Markdown table rendered from the command table...
//!     <!-- /generated:flags -->
//!
//! Marker lines stand alone on their line. Text outside the markers is never
//! read beyond finding markers and never modified.
const render = @import("help_render");
const schema = @import("grammar_schema");
const std = @import("std");
const table = @import("command_table");

/// What a block renders. `flags` is a command's argument and flag table,
/// `keys` a grammar section's key table from the Schema_Table, `preset` the
/// built-in token profile (id `c_family`) as a fenced TOML block.
pub const Kind = enum { flags, keys, preset };
/// The built-in token profile file, embedded through a build module so this
/// module stays std-only.
const preset_c_family = @embedFile("preset_c_family");
const preset_id = "c_family";

/// The Generated_Documents, relative to the repository root: the one list the
/// generator and the drift test loop over.
pub const targets = [_][]const u8{ "AGENT_USAGE.md", "templates/AGENTS.lasp-consumer.md" };
/// The command that rewrites the blocks (named by the drift message).
pub const regenerate_command = "zig build docs";

const start_prefix = "<!-- generated:";
const end_prefix = "<!-- /generated:";
const marker_suffix = " -->";

pub const Block = struct {
    kind: Kind,
    /// The command name (a slice of the scanned text).
    id: []const u8,
    /// 1-based line of the start marker.
    marker_line: usize,
    /// Byte offset of the first body byte, just after the start marker line.
    body_start: usize,
    /// Byte offset of the end marker line; the body is `text[body_start..body_end]`.
    body_end: usize,
};

pub const ProblemKind = enum {
    malformed_marker,
    carriage_return,
    unknown_kind,
    unknown_id,
    duplicate_block,
    nested_start,
    end_without_start,
    end_kind_mismatch,
    unclosed_block,
};

/// A marker the parser refuses: its kind, its line and the marker text.
pub const Problem = struct {
    kind: ProblemKind,
    line: usize,
    marker: []const u8,
};

pub const Drift = struct {
    block: Block,
    /// 1-based line (in the file) of the first line that differs.
    line: usize,
    expected_line: []const u8,
    actual_line: []const u8,
};

pub const Split = union(enum) {
    blocks: []Block,
    problem: Problem,
};

fn problemText(kind: ProblemKind) []const u8 {
    return switch (kind) {
        .malformed_marker => "malformed generated-block marker",
        .carriage_return => "generated-block marker line ends in a carriage return (the file must use LF)",
        .unknown_kind => "unknown generated-block kind",
        .unknown_id => "unknown id in generated-block marker",
        .duplicate_block => "duplicate generated block",
        .nested_start => "generated block starts inside another block",
        .end_without_start => "end marker without a start marker",
        .end_kind_mismatch => "end marker kind differs from the open block",
        .unclosed_block => "generated block is never closed",
    };
}

/// Writes `<file>:<line>: <what>: <marker>`.
pub fn formatProblem(w: *std.Io.Writer, file: []const u8, p: Problem) std.Io.Writer.Error!void {
    try w.print("{s}:{d}: {s}: {s}\n", .{ file, p.line, problemText(p.kind), p.marker });
}

/// Writes the drift message: the block, the regeneration command, the first differing line.
pub fn formatDrift(w: *std.Io.Writer, file: []const u8, d: Drift) std.Io.Writer.Error!void {
    try w.print("{s} block \"{s} {s}\" (line {d}) is out of date; run `{s}`\n", .{ file, @tagName(d.block.kind), d.block.id, d.block.marker_line, regenerate_command });
    try w.print("  first difference at line {d}\n    expected: {s}\n    actual:   {s}\n", .{ d.line, d.expected_line, d.actual_line });
}

/// True when a block of `kind` can render `id`.
fn knownId(kind: Kind, id: []const u8) bool {
    return expectedBody(kind, id) != null;
}

/// The rendering of a block: what its body must equal. Null for an unknown id
/// (a command with a flag table for `flags`, a Schema_Table id for `keys`,
/// `c_family` for `preset`).
pub fn expectedBody(kind: Kind, id: []const u8) ?[]const u8 {
    switch (kind) {
        .flags => inline for (table.command_specs) |spec| {
            if (!spec.global and std.mem.eql(u8, spec.name, id)) {
                return comptime render.renderMarkdown(spec);
            }
        },
        .keys => inline for (schema.tables) |t| {
            if (std.mem.eql(u8, t.id, id)) {
                return comptime schema.renderMarkdown(t);
            }
        },
        .preset => if (std.mem.eql(u8, id, preset_id)) {
            return "```toml\n" ++ preset_c_family ++ "```\n";
        },
    }
    return null;
}

/// A start marker that has been read and not yet closed.
const Open = struct { kind: Kind, id: []const u8, marker_line: usize, marker: []const u8, body_start: usize };

fn problemAt(kind: ProblemKind, line: usize, marker: []const u8) Problem {
    return .{ .kind = kind, .line = line, .marker = marker };
}

/// Reads one start marker line (`<!-- generated:<kind> <id> -->`).
fn parseStart(line: []const u8, line_no: usize, body_start: usize) union(enum) { open: Open, problem: Problem } {
    const inner = line[start_prefix.len .. line.len - marker_suffix.len];
    const space = std.mem.indexOfScalar(u8, inner, ' ') orelse return .{ .problem = problemAt(.malformed_marker, line_no, line) };
    const kind = std.meta.stringToEnum(Kind, inner[0..space]) orelse return .{ .problem = problemAt(.unknown_kind, line_no, line) };
    const id = inner[space + 1 ..];
    if (!knownId(kind, id)) {
        return .{ .problem = problemAt(.unknown_id, line_no, line) };
    }
    return .{ .open = .{ .kind = kind, .id = id, .marker_line = line_no, .marker = line, .body_start = body_start } };
}

/// The problem a marker line has before its meaning is read, or null.
fn lineProblem(line: []const u8, line_no: usize) ?Problem {
    if (line.len > 0 and line[line.len - 1] == '\r') {
        return problemAt(.carriage_return, line_no, std.mem.trimEnd(u8, line, "\r"));
    }
    if (!std.mem.endsWith(u8, line, marker_suffix)) {
        return problemAt(.malformed_marker, line_no, line);
    }
    return null;
}

/// Appends every block of `text` to `blocks`; returns the first marker problem, or null.
fn scan(gpa: std.mem.Allocator, text: []const u8, blocks: *std.ArrayList(Block)) std.mem.Allocator.Error!?Problem {
    var open: ?Open = null;
    var line_no: usize = 0;
    var offset: usize = 0;
    while (offset < text.len) {
        line_no += 1;
        const nl = std.mem.indexOfScalarPos(u8, text, offset, '\n');
        const next = if (nl) |i| i + 1 else text.len;
        const line = text[offset .. nl orelse text.len];
        defer offset = next;
        const is_start = std.mem.startsWith(u8, line, start_prefix);
        if (is_start or std.mem.startsWith(u8, line, end_prefix)) {
            if (lineProblem(line, line_no)) |p| {
                return p;
            }
            if (is_start) {
                const started = switch (parseStart(line, line_no, next)) {
                    .problem => |p| return p,
                    .open => |o| o,
                };
                if (open != null) {
                    return problemAt(.nested_start, line_no, line);
                }
                for (blocks.items) |b| {
                    if (b.kind == started.kind and std.mem.eql(u8, b.id, started.id)) {
                        return problemAt(.duplicate_block, line_no, line);
                    }
                }
                open = started;
            } else {
                const o = open orelse return problemAt(.end_without_start, line_no, line);
                if (!std.mem.eql(u8, line[end_prefix.len .. line.len - marker_suffix.len], @tagName(o.kind))) {
                    return problemAt(.end_kind_mismatch, line_no, line);
                }
                try blocks.append(gpa, .{ .kind = o.kind, .id = o.id, .marker_line = o.marker_line, .body_start = o.body_start, .body_end = offset });
                open = null;
            }
        }
    }
    if (open) |o| {
        return problemAt(.unclosed_block, o.marker_line, o.marker);
    }
    return null;
}

/// Splits `text` into its generated blocks, or reports the first marker problem.
/// The caller frees the returned blocks.
pub fn splitBlocks(gpa: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Split {
    var blocks: std.ArrayList(Block) = .empty;
    errdefer blocks.deinit(gpa);
    if (try scan(gpa, text, &blocks)) |p| {
        blocks.deinit(gpa);
        return .{ .problem = p };
    }
    return .{ .blocks = try blocks.toOwnedSlice(gpa) };
}

/// The first line at which `expected` and `actual` differ (1-based, relative to the block body).
fn firstDifference(expected: []const u8, actual: []const u8) struct { line: usize, expected: []const u8, actual: []const u8 } {
    var e = std.mem.splitScalar(u8, expected, '\n');
    var a = std.mem.splitScalar(u8, actual, '\n');
    var n: usize = 0;
    while (true) {
        n += 1;
        const el = e.next();
        const al = a.next();
        if (el == null and al == null) {
            return .{ .line = n, .expected = "", .actual = "" };
        }
        const el_text = el orelse "(end of block)";
        const al_text = al orelse "(end of block)";
        if (!std.mem.eql(u8, el_text, al_text) or el == null or al == null) {
            return .{ .line = n, .expected = el_text, .actual = al_text };
        }
    }
}

/// The first block whose body differs from its rendering, or null.
fn firstDrift(text: []const u8, blocks: []const Block) ?Drift {
    for (blocks) |b| {
        const want = expectedBody(b.kind, b.id) orelse continue;
        const have = text[b.body_start..b.body_end];
        if (!std.mem.eql(u8, want, have)) {
            const diff = firstDifference(want, have);
            return .{ .block = b, .line = b.marker_line + diff.line, .expected_line = diff.expected, .actual_line = diff.actual };
        }
    }
    return null;
}

pub const Check = union(enum) {
    current,
    problem: Problem,
    drift: Drift,
};

/// Compares every generated block of `text` with its rendering.
pub fn check(gpa: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Check {
    switch (try splitBlocks(gpa, text)) {
        .problem => |p| return .{ .problem = p },
        .blocks => |blocks| {
            defer gpa.free(blocks);
            if (firstDrift(text, blocks)) |d| {
                return .{ .drift = d };
            }
            return .current;
        },
    }
}

pub const Regenerated = union(enum) {
    /// The new text, owned by the caller.
    text: []u8,
    problem: Problem,
};

/// `text` with every generated block body replaced by its rendering. Nothing is
/// produced when a marker is refused, so a caller never writes a partial file.
pub fn regenerate(gpa: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Regenerated {
    const blocks = switch (try splitBlocks(gpa, text)) {
        .problem => |p| return .{ .problem = p },
        .blocks => |b| b,
    };
    defer gpa.free(blocks);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var from: usize = 0;
    for (blocks) |b| {
        try out.appendSlice(gpa, text[from..b.body_start]);
        try out.appendSlice(gpa, expectedBody(b.kind, b.id).?);
        from = b.body_end;
    }
    try out.appendSlice(gpa, text[from..]);
    return .{ .text = try out.toOwnedSlice(gpa) };
}
