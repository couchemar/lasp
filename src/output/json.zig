const json_escape = @import("json_escape.zig");
const query_evaluator = @import("../query/evaluator.zig");
const std = @import("std");
const tokenizer = @import("../parser/tokenizer.zig");
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;

/// One token stream: the tokens of one source for one grammar, their resolved
/// type names, and, when the caller asked for token text, the source the tokens
/// index into. Every framing reads a stream through `writeTokenObject`.
pub const TokenStream = struct {
    tokens: []const Token,
    /// The already-resolved type name of each token (the grammar layer's
    /// `tokenTypeName`); null falls back to the built-in kind name.
    names: ?[]const []const u8 = null,
    /// The source `tokens` were produced from. Non-null turns the `"text"` field on.
    text_source: ?[]const u8 = null,

    pub fn nameAt(self: TokenStream, i: usize) ?[]const u8 {
        return if (self.names) |n| n[i] else null;
    }
    /// `source[start..end]` of token `i`, or null when text is off.
    pub fn textAt(self: TokenStream, i: usize) ?[]const u8 {
        const source = self.text_source orelse return null;
        const tok = self.tokens[i];
        std.debug.assert(tok.start <= tok.end and tok.end <= source.len);
        return source[tok.start..tok.end];
    }
};

/// Serializes a token array to JSON format and writes to the provided writer.
/// Format: { "tokens": [ { "type": "...", "start": N, "end": N, "line": N }, ... ] }
pub fn serializeTokens(stream: TokenStream, writer: anytype) !void {
    try writer.writeAll("{ \"tokens\": [");
    try writeTokenArray(stream, writer);
    try writer.writeAll("] }");
}

/// The `"tokens": [ ... ]` array body without the wrapper: leading/trailing
/// spaces and commas, exactly as the wrapped framing writes them.
fn writeTokenArray(stream: TokenStream, writer: anytype) !void {
    for (0..stream.tokens.len) |i| {
        if (i > 0) try writer.writeAll(",");
        try writer.writeAll(" ");
        try writeTokenObject(stream, i, null, writer);
    }
    if (stream.tokens.len > 0) try writer.writeAll(" ");
}

/// Writes ONE raw token object: `{ "type": ..., "start": N, "end": N,
/// "line": N, "col": N }`. No surrounding array spaces, no comma. Single
/// source of token-object bytes (shared by the wrapped and NDJSON framings).
fn writeTokenObject(stream: TokenStream, i: usize, envelope: ?Envelope, writer: anytype) !void {
    const tok = stream.tokens[i];
    try writer.writeAll("{");
    if (envelope) |env| {
        try writer.writeAll(" ");
        try writeEnvelopeFields(writer, env.file, env.grammar, env.language);
        try writer.writeAll(",");
    }
    try writer.writeAll(" \"type\": ");
    try writeJsonString(writer, stream.nameAt(i) orelse tokenizer.tokenKindName(tok.kind));
    try writer.writeAll(", \"start\": ");
    try writer.print("{d}", .{tok.start});
    try writer.writeAll(", \"end\": ");
    try writer.print("{d}", .{tok.end});
    try writer.writeAll(", \"line\": ");
    try writer.print("{d}", .{tok.line});
    try writer.writeAll(", \"col\": ");
    try writer.print("{d}", .{tok.col});
    if (stream.textAt(i)) |text| {
        try writer.writeAll(", \"text\": ");
        try writeJsonString(writer, text);
    }
    try writer.writeAll(" }");
}
/// Writes `s` as a complete JSON string: opening quote, escaped body, closing
/// quote. Every string the serializer emits (values, names, file, grammar,
/// token kinds) must go through here.
pub fn writeJsonString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    try json_escape.writeJsonEscaped(w, s);
    try w.writeByte('"');
}

/// Formats one Resolved_Value exactly as the JSON serializers render the same
/// source value: strings escaped without quotes (Req 17.1), integers and
/// positions as bare decimal digits, `confidence` as `{d:.2}`. The single
/// formatter shared by the line renderer (Req 8.5); the JSON writers keep their
/// direct `print` calls with the same format strings (Req 11.3).
pub fn formatResolvedValue(w: anytype, value: query_evaluator.ResolvedValue) !void {
    switch (value) {
        .string => |s| try json_escape.writeJsonEscaped(w, s),
        .integer => |n| try w.print("{d}", .{n}),
        .position => |n| try w.print("{d}", .{n}),
        .floating => |f| try w.print("{d:.2}", .{f}),
        .absent => {},
    }
}

/// Writes `"name": "value"` with both strings escaped.
fn writeField(w: anytype, name: []const u8, value: []const u8) !void {
    try writeJsonString(w, name);
    try w.writeAll(": ");
    try writeJsonString(w, value);
}

/// Writes `, "name": "value"` with both strings escaped.
fn writeStringField(w: anytype, name: []const u8, value: []const u8) !void {
    try w.writeAll(", ");
    try writeField(w, name, value);
}

/// Writes every capture as a `, "field": "value"` pair (events and alternatives).
fn writeCaptureFields(w: anytype, captures: []const CaptureEntry) !void {
    for (captures) |cap| try writeStringField(w, cap.field_name, cap.value);
}

/// Writes `"file": S, "grammar": S` and, when the grammar declares one,
/// `"language": S`; callers supply the surrounding punctuation.
fn writeEnvelopeFields(w: anytype, file: []const u8, grammar: []const u8, language: ?[]const u8) !void {
    try writeField(w, "file", file);
    try writeStringField(w, "grammar", grammar);
    if (language) |lang| try writeStringField(w, "language", lang);
}

const events_mod = @import("../parser/events.zig");
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
pub const Alternative = events_mod.Alternative;
const IntegerField = events_mod.IntegerField;
const CandidateSource = events_mod.CandidateSource;

/// Serializes structural events to JSON format.
/// Format: { "events": [ { "type": "...", "start": N, "end": N, "line": N, "confidence": F, ... } ] }
/// When `opts.include_alternatives` is true, every event also carries an "alternatives"
/// array listing the non-winning candidates of its region (type, confidence,
/// captures only).
pub fn serializeEvents(events_list: []const StructuralEvent, writer: anytype) !void {
    try serializeEventsWithAlternatives(events_list, .{}, writer);
}

/// The opt-in output switches shared by every event serializer. The defaults
/// are the historical byte stream.
pub const SerializeOpts = struct {
    /// Every event carries an "alternatives" array.
    include_alternatives: bool = false,
    /// Every event and grammar alternative carries `"pattern": N`.
    provenance: bool = false,
};
pub fn serializeEventsWithAlternatives(events_list: []const StructuralEvent, opts: SerializeOpts, writer: anytype) !void {
    try writer.writeAll("{ \"events\": [");
    try writeEventArray(events_list, opts, writer);
    try writer.writeAll("] }");
}

const Envelope = struct {
    file: []const u8,
    grammar: []const u8,
    language: ?[]const u8,
};

/// Writes ONE structural event object: `{ "type": ..., "start": N, ... }`.
/// No leading/trailing array spaces, no comma. When `envelope` is non-null,
/// `file` and `grammar` are written as the FIRST two fields (R4.2 order),
/// before the event body fields; otherwise the object opens straight into the
/// event body. Single source of structural-event-object bytes.
fn writeEventObject(
    event: StructuralEvent,
    opts: SerializeOpts,
    envelope: ?Envelope,
    writer: anytype,
) !void {
    try writer.writeAll("{");
    if (envelope) |env| {
        try writer.writeAll(" ");
        try writeEnvelopeFields(writer, env.file, env.grammar, env.language);
        try writer.writeAll(",");
    }
    try writeEventHeader(writer, event, opts.provenance);
    if (event.partial) try writePartialFields(writer, event);
    if (event.unclosed) try writer.writeAll(", \"unclosed\": true");
    try writeBlockStart(writer, event);
    try writeCaptureFields(writer, event.captures);

    // Integer fields render as bare JSON numbers — never quoted (Req 7.1).
    for (event.int_fields) |f| {
        try writer.writeAll(", ");
        try writeJsonString(writer, f.field_name);
        try writer.writeAll(": ");
        try writer.print("{d}", .{f.value});
    }
    if (opts.include_alternatives) try writeAlternatives(writer, event, opts.provenance);

    try writer.writeAll(" }");
}

fn writeEventHeader(writer: anytype, event: StructuralEvent, provenance: bool) !void {
    try writer.writeAll(" \"type\": ");
    try writeJsonString(writer, event.type_name);
    try writer.writeAll(", \"start\": ");
    try writer.print("{d}", .{event.start});
    try writer.writeAll(", \"end\": ");
    try writer.print("{d}", .{event.end});
    try writer.writeAll(", \"line\": ");
    try writer.print("{d}", .{event.line});
    try writer.writeAll(", \"confidence\": ");
    try writer.print("{d:.2}", .{event.confidence});
    if (provenance) {
        try writer.writeAll(", \"pattern\": ");
        try writer.print("{d}", .{event.pattern_index});
    }
    // Include col field
    try writer.writeAll(", \"col\": ");
    try writer.print("{d}", .{event.col});
}

/// Partial-event fields: emitted only for a proper-prefix match (Req 2).
fn writePartialFields(writer: anytype, event: StructuralEvent) !void {
    try writer.writeAll(", \"partial\": true, \"matched\": ");
    try writer.print("{d}", .{event.matched});
    try writer.writeAll(", \"total\": ");
    try writer.print("{d}", .{event.total});
}

fn writeBlockStart(writer: anytype, event: StructuralEvent) !void {
    if (event.block_start) |bs| {
        try writer.writeAll(", \"block_start\": ");
        try writer.print("{d}", .{bs});
    }
}

fn writeAlternatives(writer: anytype, event: StructuralEvent, provenance: bool) !void {
    try writer.writeAll(", \"alternatives\": [");
    for (event.alternatives, 0..) |alt, j| {
        if (j > 0) try writer.writeAll(",");
        try writer.writeAll(" { \"type\": ");
        try writeJsonString(writer, alt.type_name);
        try writer.writeAll(", \"confidence\": ");
        try writer.print("{d:.2}", .{alt.confidence});
        if (provenance and alt.pattern_index != null) {
            try writer.writeAll(", \"pattern\": ");
            try writer.print("{d}", .{alt.pattern_index.?});
        }
        if (alt.partial) try writer.writeAll(", \"partial\": true");
        if (alt.source == .resemblance) {
            // Advisory grammar-projected resemblance: mark the source and
            // repeat the resembled kind name + membership score (the
            // score IS the confidence).
            try writer.writeAll(", \"source\": \"resemblance\", \"resembled_kind\": ");
            try writeJsonString(writer, alt.type_name);
            try writer.writeAll(", \"membership\": ");
            try writer.print("{d:.2}", .{alt.confidence});
        }
        try writeCaptureFields(writer, alt.captures);
        try writer.writeAll(" }");
    }
    if (event.alternatives.len > 0) try writer.writeAll(" ");
    try writer.writeAll("]");
}

/// Writes the `"events": [ ... ]` array body (without the wrapper object or
/// the closing bracket). A trailing space is emitted after a non-empty array,
/// matching the historical single-file byte stream exactly. The array framing
/// (leading/trailing spaces, commas) lives here — NOT in writeEventObject —
/// so the object primitive emits bare `{ ... }` for NDJSON lines.
fn writeEventArray(events_list: []const StructuralEvent, opts: SerializeOpts, writer: anytype) !void {
    for (events_list, 0..) |event, i| {
        if (i > 0) try writer.writeAll(",");
        try writer.writeAll(" ");
        try writeEventObject(event, opts, null, writer);
    }

    if (events_list.len > 0) {
        try writer.writeAll(" ");
    }
}

/// One `parse-dir` output entry: the walked file path, the grammar (file name)
/// that matched it, and that grammar's structural events — or, under
/// `--tokens`, its token stream — for the file.
pub const DirResult = struct {
    file: []const u8,
    grammar: []const u8,
    /// The grammar's `[language] name`, when it declares one.
    language: ?[]const u8 = null,
    events: []const StructuralEvent = &.{},
    /// Non-null when the entry carries a token stream instead of `events`.
    tokens: ?TokenStream = null,
};

/// Serializes parse-dir results as a JSON array of `{file, grammar, events}`
/// objects; `[]` when there are no entries.
pub fn serializeDirResults(entries: []const DirResult, opts: SerializeOpts, writer: anytype) !void {
    try writer.writeAll("[");
    for (entries, 0..) |entry, i| {
        if (i > 0) try writer.writeAll(",");
        try writer.writeAll(" { ");
        try writeEnvelopeFields(writer, entry.file, entry.grammar, entry.language);
        if (entry.tokens) |stream| {
            try writer.writeAll(", \"tokens\": [");
            try writeTokenArray(stream, writer);
            try writer.writeAll("] }");
        } else {
            try writer.writeAll(", \"events\": [");
            try writeEventArray(entry.events, opts, writer);
            try writer.writeAll("] }");
        }
    }
    if (entries.len > 0) try writer.writeAll(" ");
    try writer.writeAll("]");
}

// ---------------------------------------------------------------------------
// NDJSON serializers (`--jsonl`): one JSON value per line, each terminated by
// exactly one "\n". No document wrapper, no leading byte, no trailing document
// newline. N records → N newlines; 0 records → 0 bytes (R5, R7.4).
// ---------------------------------------------------------------------------

/// Single_File_Mode NDJSON: one line per event, `writeEventObject(..., null,
/// ...)` + "\n". Zero events → zero bytes.
pub fn serializeEventsNdjson(events_list: []const StructuralEvent, opts: SerializeOpts, writer: anytype) !void {
    for (events_list) |event| {
        try writeEventObject(event, opts, null, writer);
        try writer.writeAll("\n");
    }
}

/// Raw-token NDJSON: one line per token, `writeTokenObject` + "\n". Zero
/// tokens → zero bytes.
pub fn serializeTokensNdjson(stream: TokenStream, writer: anytype) !void {
    for (0..stream.tokens.len) |i| {
        try writeTokenObject(stream, i, null, writer);
        try writer.writeAll("\n");
    }
}

/// Dir_Mode NDJSON: for each entry, for each event, one Flattened_Record line
/// = `writeEventObject(event, ..., .{ .file = entry.file, .grammar =
/// entry.grammar }, writer)` + "\n". An entry with zero events emits zero lines
/// (R4.6, R2.7). Entry order is the order given (`parse-dir` sorts by
/// relative path in byte order, then grammar load order), matching the
/// Wrapped_Form DirResult array order (R2.4, R2.5).
pub fn serializeDirResultsNdjson(entries: []const DirResult, opts: SerializeOpts, writer: anytype) !void {
    for (entries) |entry| {
        if (entry.tokens) |stream| {
            for (0..stream.tokens.len) |i| {
                try writeTokenObject(stream, i, .{ .file = entry.file, .grammar = entry.grammar, .language = entry.language }, writer);
                try writer.writeAll("\n");
            }
        } else {
            for (entry.events) |event| {
                try writeEventObject(event, opts, .{ .file = entry.file, .grammar = entry.grammar, .language = entry.language }, writer);
                try writer.writeAll("\n");
            }
        }
    }
}
