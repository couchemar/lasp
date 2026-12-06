const loader = @import("../grammar/loader.zig");
const std = @import("std");
const tokenizer = @import("tokenizer.zig");

// Test-only reference model for count and extent scans: the per-candidate
// forward scans the Scan_Index replaced. Production code never imports this
// module; the tests compare the index against it.
const Token = tokenizer.Token;
pub const CountResult = struct { count: u32 };
/// Result of a shared forward-only depth-balanced scan.
pub const BalancedScan = struct {
    found_open: bool,
    closed: bool,
    close_end: usize,
    separators: u32,
    saw_content: bool,
    /// Tokens examined by this scan (linearity instrumentation).
    visits: usize,
};
/// One forward-only, non-rewinding, depth-balanced loop shared by count and
/// extent scans. Finds the first token whose text == `open` at/after
/// `search_from`, sets depth := 1, then walks forward: depth += 1 on another
/// `open`, depth -= 1 on `close` (first in-region match closes when open ==
/// close — no nesting); when `separator` is non-null, tokens whose text equals
/// it count at depth 1, and any other depth-1 token marks content. Ends at the
/// `close` that returns depth to 0, or at EOF. Does NOT touch the main index.
pub fn balancedScan(
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
    open: []const u8,
    close: []const u8,
    separator: ?[]const u8,
) BalancedScan {
    var idx = search_from;
    while (idx < tokens.len) : (idx += 1) {
        if (std.mem.eql(u8, source[tokens[idx].start..tokens[idx].end], open)) break;
    }
    if (idx >= tokens.len) return .{
        .found_open = false,
        .closed = false,
        .close_end = source.len,
        .separators = 0,
        .saw_content = false,
        .visits = idx - search_from,
    };
    var depth: u32 = 1;
    var separators: u32 = 0;
    var saw_content = false;
    idx += 1;
    while (idx < tokens.len) : (idx += 1) {
        const text = source[tokens[idx].start..tokens[idx].end];
        // Check close first: when open == close, the first in-region match must
        // close (R2.6 — no nesting); for distinct delimiters the two branches are
        // mutually exclusive regardless of order.
        if (std.mem.eql(u8, text, close)) {
            depth -= 1;
            if (depth == 0) {
                return .{
                    .found_open = true,
                    .closed = true,
                    .close_end = tokens[idx].end,
                    .separators = separators,
                    .saw_content = saw_content,
                    .visits = idx - search_from + 1,
                };
            }
            continue;
        }
        if (std.mem.eql(u8, text, open)) {
            depth += 1;
            continue;
        }
        if (depth == 1) {
            if (separator) |sep| {
                if (std.mem.eql(u8, text, sep)) {
                    separators += 1;
                    continue;
                }
            }
            saw_content = true;
        }
    }
    return .{
        .found_open = true,
        .closed = false,
        .close_end = source.len,
        .separators = separators,
        .saw_content = saw_content,
        .visits = idx - search_from,
    };
}
/// Thin wrapper over `balancedScan` deriving the Count_Value exactly as the
/// pre-refactor scan did: 0 when no open was found or the region is empty of
/// non-delimiter/non-separator content, else separators + 1.
pub fn countRegionScan(
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
    spec: loader.CountSpec,
) CountResult {
    const s = balancedScan(tokens, source, search_from, spec.open, spec.close, spec.separator);
    if (!s.saw_content) return .{ .count = 0 };
    const total = s.separators + 1;
    return .{ .count = @min(total, std.math.maxInt(u32)) };
}
/// Plain forward scan for the first token byte-equal to `terminator` (and,
/// when `at_column` present, whose `Token.col` equals it). Returns that token's
/// .end, or source.len (EOF) when none found.
pub fn terminatorScan(
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
    terminator: []const u8,
    at_column: ?u16,
) usize {
    var idx = search_from;
    while (idx < tokens.len) : (idx += 1) {
        const tok = tokens[idx];
        if (std.mem.eql(u8, source[tok.start..tok.end], terminator)) {
            if (at_column) |col| {
                if (tok.col != @as(usize, col)) continue;
            }
            return tok.end;
        }
    }
    return source.len;
}
/// Computes a pattern's Region_Extent byte offset per its ExtentSpec.
pub fn computeExtent(
    spec: loader.ExtentSpec,
    tokens: []const Token,
    source: []const u8,
    search_from: usize,
) usize {
    return switch (spec.mode) {
        .balanced => |b| blk: {
            const s = balancedScan(tokens, source, search_from, b.open, b.close, null);
            break :blk if (s.closed) s.close_end else source.len;
        },
        .terminator => |t| terminatorScan(tokens, source, search_from, t.terminator, t.at_column),
    };
}
