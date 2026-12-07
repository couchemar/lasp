const std = @import("std");

/// Distinct corpus lines on which a pattern starts an event: lines of the
/// grammar's own language and lines of every other language.
pub const Counts = struct { own: u32 = 0, other: u32 = 0 };

/// What evidence needs to know about a loaded grammar: identity (file basename)
/// and the hash of its file bytes. Plain values, so `src/evidence/` never
/// imports `src/cli/`.
pub const GrammarRef = struct { identity: []const u8, hash: u64 };

/// Specificity weight of a pattern (decision D3):
/// `log((N_other + 1) / (n_fire_other + 1)) / log(N_other + 1)`, in [0, 1].
/// Null when the corpus holds no line of another language (`N_other = 0`).
/// `n_fire_other` above `N_other` is clamped to `N_other`.
pub fn weight(n_other_lines: u64, n_fire_other: u64) ?f32 {
    if (n_other_lines == 0) return null;
    const total: f64 = @floatFromInt(n_other_lines + 1);
    const fired: f64 = @floatFromInt(@min(n_fire_other, n_other_lines) + 1);
    const w = @log(total / fired) / @log(total);
    return @floatCast(std.math.clamp(w, 0.0, 1.0));
}

/// Renders a grammar file hash as 16 lowercase hex digits (the form written to
/// and read from the Weights_Table).
pub fn hashHex(hash: u64, buf: *[16]u8) []const u8 {
    const digits = "0123456789abcdef";
    var h = hash;
    var i: usize = buf.len;
    while (i > 0) {
        i -= 1;
        buf[i] = digits[@intCast(h & 0xf)];
        h >>= 4;
    }
    return buf[0..];
}
