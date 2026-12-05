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
    events: struct { list: []const events.StructuralEvent, include_alternatives: bool },
    tokens: []const tokenizer.Token,
    dir_results: struct { entries: []const json.DirResult, include_alternatives: bool },
};

/// One entry prints as bare events; several print as `DirResult` entries.
/// Asserts `entries.len >= 1`.
pub fn forGrammars(entries: []const json.DirResult, include_alternatives: bool) Payload {
    std.debug.assert(entries.len >= 1);
    if (entries.len == 1) return .{ .events = .{ .list = entries[0].events, .include_alternatives = include_alternatives } };
    return .{ .dir_results = .{ .entries = entries, .include_alternatives = include_alternatives } };
}

/// The single JSON output step: serializes `payload` in `framing`. Wrapped JSON
/// is followed by one final newline (`finishWrapped`); jsonl adds none. Raw
/// tokens always render as wrapped JSON.
pub fn write(stdout: *std.Io.Writer, payload: Payload, framing: Framing) !void {
    switch (payload) {
        .events => |p| switch (framing) {
            .jsonl => try json.serializeEventsNdjson(p.list, p.include_alternatives, stdout),
            .wrapped => {
                try json.serializeEventsWithAlternatives(p.list, p.include_alternatives, stdout);
                try finishWrapped(stdout);
            },
        },
        .tokens => |tokens| switch (framing) {
            .jsonl => try json.serializeTokensNdjson(tokens, stdout),
            .wrapped => {
                try json.serializeTokens(tokens, stdout);
                try finishWrapped(stdout);
            },
        },
        .dir_results => |p| switch (framing) {
            .jsonl => try json.serializeDirResultsNdjson(p.entries, p.include_alternatives, stdout),
            .wrapped => {
                try json.serializeDirResults(p.entries, p.include_alternatives, stdout);
                try finishWrapped(stdout);
            },
        },
    }
}
/// Called only after wrapped JSON was written: the final newline.
fn finishWrapped(stdout: *std.Io.Writer) !void {
    try stdout.writeAll("\n");
}
