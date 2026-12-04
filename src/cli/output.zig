const cli = @import("args.zig");
const events = @import("../parser/events.zig");
const json = @import("../output/json.zig");
const std = @import("std");
const tokenizer = @import("../parser/tokenizer.zig");

/// How output is written: one JSON document plus a final newline (`wrapped`),
/// one JSON value per line (`jsonl`), or plain text, one value per line
/// (`names_only`).
pub const Framing = enum { wrapped, jsonl, names_only };

/// `parseArgs` guarantees `names_only` and `jsonl` are never both set.
pub fn framingOf(parsed: cli.ParsedArgs) Framing {
    if (parsed.flags.names_only) return .names_only;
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

/// The single output step: serializes `payload` in `framing`. Wrapped JSON is
/// followed by one final newline (`finishWrapped`); jsonl and names-only add
/// none. `names_only` on `tokens` renders as wrapped JSON (the flag is ignored
/// without a grammar). `names_only` on `dir_results` cannot happen:
/// `parseArgs` rejects it for parse-dir and `rejectNamesOnlyMulti` for several grammars.
pub fn write(stdout: *std.Io.Writer, payload: Payload, framing: Framing) !void {
    switch (payload) {
        .events => |p| switch (framing) {
            .names_only => for (p.list) |event| try writeNamesOnlyLine(stdout, event),
            .jsonl => try json.serializeEventsNdjson(p.list, p.include_alternatives, stdout),
            .wrapped => {
                try json.serializeEventsWithAlternatives(p.list, p.include_alternatives, stdout);
                try finishWrapped(stdout);
            },
        },
        .tokens => |tokens| switch (framing) {
            .jsonl => try json.serializeTokensNdjson(tokens, stdout),
            .wrapped, .names_only => {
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
            // `parseArgs` (parse-dir) and `rejectNamesOnlyMulti` (several grammars) own this rejection.
            .names_only => unreachable,
        },
    }
}
/// Called only after wrapped JSON was written: the final newline.
fn finishWrapped(stdout: *std.Io.Writer) !void {
    try stdout.writeAll("\n");
}
/// `--names-only` value selector: an event renders its first string capture;
/// an event with no string capture falls back to its leading integer field
/// (decimal digits); an event with neither renders nothing. No allocation,
/// no I/O — `writeNamesOnlyLine` delegates to this pure selector.
pub const NamesOnlyValue = union(enum) { text: []const u8, number: u32 };

pub fn namesOnlyValue(event: events.StructuralEvent) ?NamesOnlyValue {
    if (event.captures.len > 0) return .{ .text = event.captures[0].value };
    if (event.int_fields.len > 0) return .{ .number = event.int_fields[0].value };
    return null;
}

/// `--names-only` rendering: the first string capture renders; an event with
/// no string capture falls back to its leading integer field (decimal digits);
/// an event with neither prints nothing. Each value ends in a single '\n'.
pub fn writeNamesOnlyLine(stdout: *std.Io.Writer, event: events.StructuralEvent) !void {
    const value = namesOnlyValue(event) orelse return;
    switch (value) {
        .text => |t| {
            try stdout.writeAll(t);
            try stdout.writeAll("\n");
        },
        .number => |n| try stdout.print("{d}\n", .{n}),
    }
}
