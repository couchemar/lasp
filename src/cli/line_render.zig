const events_mod = @import("../parser/events.zig");
const json = @import("../output/json.zig");
const query_evaluator = @import("../query/evaluator.zig");
const std = @import("std");
const utf8 = @import("../utf8.zig");

pub const StructuralEvent = events_mod.StructuralEvent;
pub const DirResult = json.DirResult;
pub const ResolvedValue = query_evaluator.ResolvedValue;

/// One compiled `--format` template: literal runs and placeholders, parsed
/// once. `{{`/`}}` are already resolved to literal `{`/`}` at compile time, so
/// rendering never re-interprets braces (D6-A).
pub const Segment = union(enum) {
    literal: []const u8,
    /// Field name, or a Reserved_Placeholder name (`file`, `grammar`, `language`).
    placeholder: []const u8,
};

pub const CompiledTemplate = struct {
    segments: []const Segment,
};

/// What the renderer needs beyond the event itself, for the Reserved
/// Placeholders (D5-A): the output entry's file, grammar and language.
pub const Envelope = struct {
    file: []const u8,
    grammar: []const u8,
    language: ?[]const u8,
};

/// The compiled form of whichever line-output flag was given.
pub const LineRenderSpec = union(enum) {
    none,
    names_only,
    field: []const u8,
    format: CompiledTemplate,
};

pub fn isNone(spec: LineRenderSpec) bool {
    return spec == .none;
}

/// Why a template was rejected. `empty` distinguishes `{}` from a bare brace.
pub const TemplateError = struct {
    offset: usize,
    empty: bool,
    /// True when the offending brace is a bare `}`.
    close: bool,
};

pub const CompileResult = union(enum) {
    ok: CompiledTemplate,
    invalid: TemplateError,
};

/// The one place `{`/`}`/`{{`/`}}` syntax is interpreted (Req 4.2-4.5).
/// Newlines and tabs are ordinary literal bytes.
pub fn compileTemplate(text: []const u8, allocator: std.mem.Allocator) !CompileResult {
    var segments: std.ArrayList(Segment) = .empty;
    errdefer segments.deinit(allocator);
    var literal_start: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '{') {
            if (i + 1 < text.len and text[i + 1] == '{') {
                if (literal_start < i) try segments.append(allocator, .{ .literal = text[literal_start..i] });
                try segments.append(allocator, .{ .literal = "{" });
                i += 2;
                literal_start = i;
                continue;
            }
            // The placeholder name: the shared name rule, ended by a brace.
            const j = i + 1 + utf8.nameLen(text[i + 1 ..], "{}");
            if (j >= text.len or text[j] != '}') {
                return .{ .invalid = .{ .offset = i, .empty = false, .close = false } };
            }
            if (j == i + 1) return .{ .invalid = .{ .offset = i, .empty = true, .close = false } };
            if (literal_start < i) try segments.append(allocator, .{ .literal = text[literal_start..i] });
            try segments.append(allocator, .{ .placeholder = text[i + 1 .. j] });
            i = j + 1;
            literal_start = i;
            continue;
        }
        if (c == '}') {
            if (i + 1 < text.len and text[i + 1] == '}') {
                if (literal_start < i) try segments.append(allocator, .{ .literal = text[literal_start..i] });
                try segments.append(allocator, .{ .literal = "}" });
                i += 2;
                literal_start = i;
                continue;
            }
            return .{ .invalid = .{ .offset = i, .empty = false, .close = true } };
        }
        i += 1;
    }
    if (literal_start < text.len) try segments.append(allocator, .{ .literal = text[literal_start..] });
    return .{ .ok = .{ .segments = try segments.toOwnedSlice(allocator) } };
}

/// `--names-only` value selector: an event renders its first string capture;
/// an event with no string capture falls back to its leading integer field
/// (decimal digits); an event with neither renders nothing.
pub const NamesOnlyValue = union(enum) { text: []const u8, number: u32 };

pub fn namesOnlyValue(event: StructuralEvent) ?NamesOnlyValue {
    if (event.captures.len > 0) return .{ .text = event.captures[0].value };
    if (event.int_fields.len > 0) return .{ .number = event.int_fields[0].value };
    return null;
}

/// `--names-only` rendering for one event. Returns false when nothing was
/// written (Req 1.5). Each value ends in a single '\n'.
pub fn namesOnlyLine(writer: anytype, event: StructuralEvent) !bool {
    const value = namesOnlyValue(event) orelse return false;
    switch (value) {
        .text => |t| {
            try writer.writeAll(t);
            try writer.writeAll("\n");
        },
        .number => |n| try writer.print("{d}\n", .{n}),
    }
    return true;
}

/// Resolves a placeholder or field name. The Reserved_Placeholders shadow
/// same-named event fields (Req 6.1); everything else goes through the query
/// layer's single resolver (Req 1.3).
fn resolveValue(event: StructuralEvent, name: []const u8, envelope: ?Envelope) ResolvedValue {
    if (envelope) |env| {
        if (std.mem.eql(u8, name, "file")) return .{ .string = env.file };
        if (std.mem.eql(u8, name, "grammar")) return .{ .string = env.grammar };
        if (std.mem.eql(u8, name, "language"))
            return if (env.language) |lang| .{ .string = lang } else .absent;
    }
    return query_evaluator.resolveField(event, name);
}

/// Renders one event through `spec`. Returns false exactly when the skip rule
/// applies (`--names-only`/`--field` on an event with no value); `--format`
/// always writes its line (Req 4.7).
pub fn renderLine(spec: LineRenderSpec, event: StructuralEvent, envelope: ?Envelope, writer: anytype) !bool {
    switch (spec) {
        .none => return false,
        .names_only => return namesOnlyLine(writer, event),
        .field => |name| {
            const value = resolveValue(event, name, envelope);
            if (value == .absent) return false;
            try json.formatResolvedValue(writer, value);
            try writer.writeAll("\n");
            return true;
        },
        .format => |t| {
            for (t.segments) |seg| {
                switch (seg) {
                    .literal => |text| try writer.writeAll(text),
                    .placeholder => |name| {
                        const value = resolveValue(event, name, envelope);
                        if (value == .absent) continue;
                        try json.formatResolvedValue(writer, value);
                    },
                }
            }
            try writer.writeAll("\n");
            return true;
        },
    }
}

/// The single line-output loop: entries in order, events in order, one `\n`
/// per rendered line (Req 1.2, 5.4). An entry with no events prints nothing.
pub fn writeAll(writer: anytype, entries: []const DirResult, spec: LineRenderSpec) !void {
    if (isNone(spec)) return;
    for (entries) |entry| {
        const envelope: Envelope = .{ .file = entry.file, .grammar = entry.grammar, .language = entry.language };
        for (entry.events) |event| _ = try renderLine(spec, event, envelope, writer);
    }
}
