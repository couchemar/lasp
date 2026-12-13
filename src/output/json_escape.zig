const std = @import("std");

/// Writes `s` escaped with the JSON string escape table, without surrounding
/// quotes. The single escape routine shared by `json.writeJsonString`, the line
/// renderer's `formatResolvedValue` (Req 17.2) and the grammar formatter. It
/// lives in a dependency-free module so `src/grammar` need not import the
/// serializer. Bytes are treated as raw bytes, not decoded. DEL (0x7F) passes
/// through, as JSON allows it raw.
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

/// Writes `s` as the body of a TOML basic string, without surrounding quotes:
/// the JSON escape table (every escape in it is valid TOML) plus DEL (0x7F),
/// which TOML forbids raw and JSON allows. The one TOML string writer used by
/// `formatGrammar`.
pub fn writeTomlEscaped(w: anytype, s: []const u8) !void {
    var rest = s;
    while (std.mem.indexOfScalar(u8, rest, 0x7F)) |del| {
        try writeJsonEscaped(w, rest[0..del]);
        try w.writeAll("\\u007f");
        rest = rest[del + 1 ..];
    }
    try writeJsonEscaped(w, rest);
}
