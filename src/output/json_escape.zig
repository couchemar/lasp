/// Writes `s` escaped with the JSON string escape table, without surrounding
/// quotes. The single escape routine shared by `json.writeJsonString` and the
/// line renderer's `formatResolvedValue` (Req 17.2). It lives in a
/// dependency-free module so callers need not import the serializer. Bytes are
/// treated as raw bytes, not decoded. DEL (0x7F) passes through, as JSON allows
/// it raw.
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
