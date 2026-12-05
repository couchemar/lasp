const query_evaluator = @import("../query/evaluator.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const Token = tokenizer.Token;
const TokenKind = tokenizer.TokenKind;

/// Maps a TokenKind to its lowercase JSON string name.
pub fn tokenKindToString(kind: TokenKind) []const u8 {
    return switch (kind) {
        .identifier => "identifier",
        .keyword => "keyword",
        .symbol => "symbol",
        .string => "string",
        .number => "number",
        .operator => "operator",
        .newline => "newline",
        .indent => "indent",
        .comment => "comment",
        .delimiter => "delimiter",
    };
}

/// Serializes a token array to JSON format and writes to the provided writer.
/// Format: { "events": [ { "type": "...", "start": N, "end": N, "line": N }, ... ] }
/// Writes directly to the writer with no intermediate string allocation.
pub fn serializeTokens(tokens: []const Token, writer: anytype) !void {
    try writer.writeAll("{ \"events\": [");

    for (tokens, 0..) |tok, i| {
        if (i > 0) try writer.writeAll(",");
        try writer.writeAll(" ");
        try writeTokenObject(tok, writer);
    }

    if (tokens.len > 0) {
        try writer.writeAll(" ");
    }
    try writer.writeAll("] }");
}

/// Writes ONE raw token object: `{ "type": ..., "start": N, "end": N,
/// "line": N, "col": N }`. No surrounding array spaces, no comma. Single
/// source of token-object bytes (shared by the wrapped and NDJSON framings).
fn writeTokenObject(tok: Token, writer: anytype) !void {
    try writer.writeAll("{ \"type\": ");
    try writeJsonString(writer, tokenKindToString(tok.kind));
    try writer.writeAll(", \"start\": ");
    try writer.print("{d}", .{tok.start});
    try writer.writeAll(", \"end\": ");
    try writer.print("{d}", .{tok.end});
    try writer.writeAll(", \"line\": ");
    try writer.print("{d}", .{tok.line});
    try writer.writeAll(", \"col\": ");
    try writer.print("{d}", .{tok.col});
    try writer.writeAll(" }");
}
/// Writes `s` escaped with the JSON string escape table, without surrounding
/// quotes. The single escape routine shared by `writeJsonString` and the line
/// renderer's `formatResolvedValue` (Req 17.2). Bytes are treated as raw bytes,
/// not decoded.
pub fn writeJsonEscaped(w: anytype, s: []const u8) !void {
    const hex = "0123456789abcdef";
    for (s) |c| {
        switch (c) {
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            0x08 => try w.writeAll("\\b"),
            0x09 => try w.writeAll("\\t"),
            0x0A => try w.writeAll("\\n"),
            0x0C => try w.writeAll("\\f"),
            0x0D => try w.writeAll("\\r"),
            0x00...0x07, 0x0B, 0x0E...0x1F => {
                try w.writeAll("\\u00");
                try w.writeByte(hex[c >> 4]);
                try w.writeByte(hex[c & 0x0F]);
            },
            else => try w.writeByte(c),
        }
    }
}

/// Writes `s` as a complete JSON string: opening quote, escaped body, closing
/// quote. Every string the serializer emits (values, names, file, grammar,
/// token kinds) must go through here.
pub fn writeJsonString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    try writeJsonEscaped(w, s);
    try w.writeByte('"');
}

/// Formats one Resolved_Value exactly as the JSON serializers render the same
/// source value: strings escaped without quotes (Req 17.1), integers and
/// positions as bare decimal digits, `confidence` as `{d:.2}`. The single
/// formatter shared by the line renderer (Req 8.5); the JSON writers keep their
/// direct `print` calls with the same format strings (Req 11.3).
pub fn formatResolvedValue(w: anytype, value: query_evaluator.ResolvedValue) !void {
    switch (value) {
        .string => |s| try writeJsonEscaped(w, s),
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

/// Writes `"file": S, "grammar": S`; callers supply the surrounding punctuation.
fn writeEnvelopeFields(w: anytype, file: []const u8, grammar: []const u8) !void {
    try writeField(w, "file", file);
    try writeStringField(w, "grammar", grammar);
}

const events_mod = @import("../parser/events.zig");
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
pub const Alternative = events_mod.Alternative;
const IntegerField = events_mod.IntegerField;
const CandidateSource = events_mod.CandidateSource;

/// Serializes structural events to JSON format.
/// Format: { "events": [ { "type": "...", "start": N, "end": N, "line": N, "confidence": F, ... } ] }
/// When include_alternatives is true, every event also carries an "alternatives"
/// array listing the non-winning candidates of its region (type, confidence,
/// captures only).
pub fn serializeEvents(events_list: []const StructuralEvent, writer: anytype) !void {
    try serializeEventsWithAlternatives(events_list, false, writer);
}

pub fn serializeEventsWithAlternatives(events_list: []const StructuralEvent, include_alternatives: bool, writer: anytype) !void {
    try writer.writeAll("{ \"events\": [");
    try writeEventArray(events_list, include_alternatives, writer);
    try writer.writeAll("] }");
}

/// Leading envelope fields for Dir_Mode flattened NDJSON records (R4).
const Envelope = struct {
    file: []const u8,
    grammar: []const u8,
};

/// Writes ONE structural event object: `{ "type": ..., "start": N, ... }`.
/// No leading/trailing array spaces, no comma. When `envelope` is non-null,
/// `file` and `grammar` are written as the FIRST two fields (R4.2 order),
/// before the event body fields; otherwise the object opens straight into the
/// event body. Single source of structural-event-object bytes.
fn writeEventObject(
    event: StructuralEvent,
    include_alternatives: bool,
    envelope: ?Envelope,
    writer: anytype,
) !void {
    try writer.writeAll("{");
    if (envelope) |env| {
        try writer.writeAll(" ");
        try writeEnvelopeFields(writer, env.file, env.grammar);
        try writer.writeAll(",");
    }
    try writeEventHeader(writer, event);
    if (event.partial) try writePartialFields(writer, event);
    try writeBlockFields(writer, event);
    try writeCaptureFields(writer, event.captures);

    // Integer fields render as bare JSON numbers — never quoted (Req 7.1).
    for (event.int_fields) |f| {
        try writer.writeAll(", ");
        try writeJsonString(writer, f.field_name);
        try writer.writeAll(": ");
        try writer.print("{d}", .{f.value});
    }
    if (include_alternatives) try writeAlternatives(writer, event);

    try writer.writeAll(" }");
}

fn writeEventHeader(writer: anytype, event: StructuralEvent) !void {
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

fn writeBlockFields(writer: anytype, event: StructuralEvent) !void {
    if (event.block_start) |bs| {
        try writer.writeAll(", \"block_start\": ");
        try writer.print("{d}", .{bs});
    }
    if (event.block_end) |be| {
        try writer.writeAll(", \"block_end\": ");
        try writer.print("{d}", .{be});
    }
}

fn writeAlternatives(writer: anytype, event: StructuralEvent) !void {
    try writer.writeAll(", \"alternatives\": [");
    for (event.alternatives, 0..) |alt, j| {
        if (j > 0) try writer.writeAll(",");
        try writer.writeAll(" { \"type\": ");
        try writeJsonString(writer, alt.type_name);
        try writer.writeAll(", \"confidence\": ");
        try writer.print("{d:.2}", .{alt.confidence});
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
fn writeEventArray(events_list: []const StructuralEvent, include_alternatives: bool, writer: anytype) !void {
    for (events_list, 0..) |event, i| {
        if (i > 0) try writer.writeAll(",");
        try writer.writeAll(" ");
        try writeEventObject(event, include_alternatives, null, writer);
    }

    if (events_list.len > 0) {
        try writer.writeAll(" ");
    }
}

/// One `parse-dir` output entry: the walked file path, the grammar (file name)
/// that matched it, and that grammar's structural events for the file.
pub const DirResult = struct {
    file: []const u8,
    grammar: []const u8,
    events: []const StructuralEvent,
};

/// Serializes parse-dir results as a JSON array of `{file, grammar, events}`
/// objects; `[]` when there are no entries.
pub fn serializeDirResults(entries: []const DirResult, include_alternatives: bool, writer: anytype) !void {
    try writer.writeAll("[");
    for (entries, 0..) |entry, i| {
        if (i > 0) try writer.writeAll(",");
        try writer.writeAll(" { ");
        try writeEnvelopeFields(writer, entry.file, entry.grammar);
        try writer.writeAll(", \"events\": [");
        try writeEventArray(entry.events, include_alternatives, writer);
        try writer.writeAll("] }");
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
pub fn serializeEventsNdjson(events_list: []const StructuralEvent, include_alternatives: bool, writer: anytype) !void {
    for (events_list) |event| {
        try writeEventObject(event, include_alternatives, null, writer);
        try writer.writeAll("\n");
    }
}

/// Raw-token NDJSON: one line per token, `writeTokenObject` + "\n". Zero
/// tokens → zero bytes.
pub fn serializeTokensNdjson(tokens: []const Token, writer: anytype) !void {
    for (tokens) |tok| {
        try writeTokenObject(tok, writer);
        try writer.writeAll("\n");
    }
}

/// Dir_Mode NDJSON: for each entry, for each event, one Flattened_Record line
/// = `writeEventObject(event, ..., .{ .file = entry.file, .grammar =
/// entry.grammar }, writer)` + "\n". An entry with zero events emits zero lines
/// (R4.6, R2.7). Entry order is the order given (`parse-dir` sorts by
/// relative path in byte order, then grammar load order), matching the
/// Wrapped_Form DirResult array order (R2.4, R2.5).
pub fn serializeDirResultsNdjson(entries: []const DirResult, include_alternatives: bool, writer: anytype) !void {
    for (entries) |entry| {
        for (entry.events) |event| {
            try writeEventObject(event, include_alternatives, .{ .file = entry.file, .grammar = entry.grammar }, writer);
            try writer.writeAll("\n");
        }
    }
}
