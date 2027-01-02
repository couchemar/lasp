//! Markdown table escaping shared by the generated tables of `AGENT_USAGE.md`
//! and the consumer guide. Every generated table cell goes through one of
//! these two functions: code-spanned cells and keys escape `|` only; prose
//! cells escape `|` and `<`.

/// `s` with every `|` escaped as `\|` (the code-span cell rule).
pub fn escapeCell(comptime s: []const u8) []const u8 {
    comptime {
        return replace(s, false);
    }
}

/// `s` with every `|` escaped as `\|` and every `<` as `\<` (the prose cell rule).
pub fn escapeText(comptime s: []const u8) []const u8 {
    comptime {
        return replace(s, true);
    }
}

fn replace(comptime s: []const u8, comptime escape_angle: bool) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (s) |c| {
            if (c == '|') {
                out = out ++ "\\|";
            } else if (escape_angle and c == '<') {
                out = out ++ "\\<";
            } else {
                out = out ++ &[_]u8{c};
            }
        }
        return out;
    }
}
