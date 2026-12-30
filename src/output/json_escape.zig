const utf8 = @import("../utf8.zig");

/// Writes `s` escaped with the JSON string escape table, without surrounding
/// quotes. The single escape routine shared by `json.writeJsonString` and the
/// line renderer's `formatResolvedValue` (Req 17.2). It lives in a
/// dependency-light module so callers need not import the serializer. DEL (0x7F)
/// passes through, as JSON allows it raw. Ill-formed UTF-8 bytes are replaced by
/// the JSON escape `\ufffd`, one per maximal ill-formed subsequence, so the
/// output is always valid UTF-8.
pub fn writeJsonEscaped(w: anytype, s: []const u8) !void {
    const hex = "0123456789abcdef";
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '\\' => {
                try w.writeAll("\\\\");
                i += 1;
            },
            '"' => {
                try w.writeAll("\\\"");
                i += 1;
            },
            0x08 => {
                try w.writeAll("\\b");
                i += 1;
            },
            0x09 => {
                try w.writeAll("\\t");
                i += 1;
            },
            0x0A => {
                try w.writeAll("\\n");
                i += 1;
            },
            0x0C => {
                try w.writeAll("\\f");
                i += 1;
            },
            0x0D => {
                try w.writeAll("\\r");
                i += 1;
            },
            0x00...0x07, 0x0B, 0x0E...0x1F => {
                try w.writeAll("\\u00");
                try w.writeByte(hex[c >> 4]);
                try w.writeByte(hex[c & 0x0F]);
                i += 1;
            },
            0x20...0x21, 0x23...0x5B, 0x5D...0x7F => {
                // ASCII fast path: copy a run of plain ASCII bytes.
                const start = i;
                i += 1;
                while (i < s.len) : (i += 1) {
                    const b = s[i];
                    if (b == '\\' or b == '"' or b < 0x20 or b >= 0x80) break;
                }
                try w.writeAll(s[start..i]);
            },
            else => {
                // Non-ASCII (>= 0x80): emit well-formed UTF-8 as-is; replace each
                // maximal ill-formed subsequence with U+FFFD.
                const seq = utf8.next(s, i);
                if (seq.well_formed) {
                    try w.writeAll(s[i..][0..seq.len]);
                } else {
                    try w.writeAll("\\ufffd");
                }
                i += seq.len;
            },
        }
    }
}
