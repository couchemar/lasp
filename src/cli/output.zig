const cli = @import("args.zig");
const events = @import("../parser/events.zig");
const json = @import("../output/json.zig");
const std = @import("std");
const tokenizer = @import("../parser/tokenizer.zig");

/// How JSON output is written: one document plus a final newline (`wrapped`),
/// or one JSON value per line (`jsonl`). Line output (`--names-only`,
/// `--field`, `--format`) is rendered by `line_render` before `write`.
pub const Framing = enum { wrapped, jsonl };

/// `parseArgs` guarantees `names_only` and `jsonl` are never both set; line
/// output never reaches `write`.
pub fn framingOf(parsed: cli.ParsedArgs) Framing {
    if (parsed.flags.jsonl) return .jsonl;
    return .wrapped;
}

/// What a command produced.
pub const Payload = union(enum) {
    events: struct { list: []const events.StructuralEvent, opts: json.SerializeOpts },
    tokens: struct { list: []const tokenizer.Token, names: ?[]const []const u8 },
    dir_results: struct { entries: []const json.DirResult, opts: json.SerializeOpts },
};
/// The serializer switches of a command, derived from its parsed flags in this
/// one place so a command cannot forget one. `--resemble` also needs the
/// alternatives array, because that is where resemblance candidates appear.
pub fn serializeOptsOf(parsed: cli.ParsedArgs) json.SerializeOpts {
    return .{
        .include_alternatives = parsed.flags.alternatives or parsed.flags.resemble,
        .provenance = parsed.flags.provenance,
    };
}

/// One entry prints as bare events; several print as `DirResult` entries.
/// Asserts `entries.len >= 1`.
pub fn forGrammars(entries: []const json.DirResult, opts: json.SerializeOpts) Payload {
    std.debug.assert(entries.len >= 1);
    if (entries.len == 1) return .{ .events = .{ .list = entries[0].events, .opts = opts } };
    return .{ .dir_results = .{ .entries = entries, .opts = opts } };
}

/// One entry prints as a bare token stream; several print as `DirResult` entries.
/// Asserts `entries.len >= 1`.
pub fn forTokens(entries: []const json.DirResult, opts: json.SerializeOpts) Payload {
    std.debug.assert(entries.len >= 1);
    if (entries.len == 1) return .{ .tokens = .{ .list = entries[0].tokens, .names = entries[0].token_names } };
    return .{ .dir_results = .{ .entries = entries, .opts = opts } };
}

/// The single JSON output step: serializes `payload` in `framing`. Wrapped JSON
/// is followed by one final newline (`finishWrapped`); jsonl adds none. A token
/// payload renders as a token stream in either framing.
pub fn write(stdout: *std.Io.Writer, payload: Payload, framing: Framing) !void {
    switch (payload) {
        .events => |p| switch (framing) {
            .jsonl => try json.serializeEventsNdjson(p.list, p.opts, stdout),
            .wrapped => {
                try json.serializeEventsWithAlternatives(p.list, p.opts, stdout);
                try finishWrapped(stdout);
            },
        },
        .tokens => |p| switch (framing) {
            .jsonl => try json.serializeTokensNdjson(p.list, p.names, stdout),
            .wrapped => {
                try json.serializeTokens(p.list, p.names, stdout);
                try finishWrapped(stdout);
            },
        },
        .dir_results => |p| switch (framing) {
            .jsonl => try json.serializeDirResultsNdjson(p.entries, p.opts, stdout),
            .wrapped => {
                try json.serializeDirResults(p.entries, p.opts, stdout);
                try finishWrapped(stdout);
            },
        },
    }
}
/// Called only after wrapped JSON was written: the final newline.
fn finishWrapped(stdout: *std.Io.Writer) !void {
    try stdout.writeAll("\n");
}

/// True only when a stdout write failure's concrete cause is a broken pipe
/// (EPIPE). Unknown cause (null) or any other error → false, so those stay
/// fatal. Broken-pipe write failures are a normal, expected shell-pipeline
/// event and become a clean exit.
pub fn shouldCleanExitOnWriteFailed(cause: ?std.Io.File.Writer.Error) bool {
    return if (cause) |c| c == error.BrokenPipe else false;
}
/// The writer for the process's standard output. Streaming, never positional:
/// when stdout is a regular file (`>`, `>>`, a shared log), a positional writer
/// starts at offset 0 and overwrites what is already there, while a streaming
/// writer continues at the descriptor's current offset.
pub fn stdoutWriter(file: std.Io.File, io: std.Io, buffer: []u8) std.Io.File.Writer {
    return file.writerStreaming(io, buffer);
}
