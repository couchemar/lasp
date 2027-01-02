const comment_run_index = @import("comment_run_index.zig");
const grammar_model = @import("../grammar/grammar_model.zig");
const scan_index = @import("scan_index.zig");
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const types = @import("../grammar/types.zig");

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
    spec: grammar_model.CountSpec,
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
    spec: grammar_model.ExtentSpec,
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

pub const Region = struct {
    found_open: bool,
    closed: bool,
    close_end: usize,
    separators: u32,
    has_content: bool,
};

const none: u32 = std.math.maxInt(u32);

const StackEntry = struct {
    pair_id: u8,
    /// token index of the own open (only meaningful for pair_id == 0)
    open_tok: u32,
};

const OpenFacts = struct {
    close_tok: u32 = none,
    separators: u32 = 0,
    has_content: bool = false,
};

fn tokenText(source: []const u8, tokens: []const Token, i: usize) []const u8 {
    return source[tokens[i].start..tokens[i].end];
}

fn isOwnOpen(tokens: []const Token, source: []const u8, i: usize, open: []const u8) bool {
    return i < tokens.len and std.mem.eql(u8, tokenText(source, tokens, i), open);
}

/// Reference for the new balanced region rules (whole-stream pairing, plain stack).
/// Used by tests only; production code never imports this module.
pub fn balancedRegion(
    tokens: []const Token,
    source: []const u8,
    match_last: usize,
    search_from: usize,
    open: []const u8,
    close: []const u8,
    separator: ?[]const u8,
    nest: []const types.BracketPair,
) Region {
    if (std.mem.eql(u8, open, close)) {
        return balancedRegionSameText(tokens, source, match_last, search_from, open, separator);
    }
    return balancedRegionStack(tokens, source, match_last, search_from, open, close, separator, nest);
}

fn balancedRegionSameText(
    tokens: []const Token,
    source: []const u8,
    match_last: usize,
    search_from: usize,
    open: []const u8,
    separator: ?[]const u8,
) Region {
    // Anchored same-text rule: any occurrence can be an opener.
    const from: usize = if (isOwnOpen(tokens, source, match_last, open)) match_last else search_from;
    // find first occurrence at/after from
    var o: usize = from;
    while (o < tokens.len) : (o += 1) {
        if (std.mem.eql(u8, tokenText(source, tokens, o), open)) break;
    }
    if (o >= tokens.len) {
        return .{ .found_open = false, .closed = false, .close_end = source.len, .separators = 0, .has_content = false };
    }
    // find next occurrence
    var c: usize = o + 1;
    while (c < tokens.len) : (c += 1) {
        if (std.mem.eql(u8, tokenText(source, tokens, c), open)) break;
    }
    var separators: u32 = 0;
    var has_content = false;
    const end_t: usize = if (c < tokens.len) c else tokens.len;
    var i: usize = o + 1;
    while (i < end_t) : (i += 1) {
        const t = tokenText(source, tokens, i);
        if (separator) |sep| {
            if (std.mem.eql(u8, t, sep)) {
                separators += 1;
                continue;
            }
        }
        if (!tokenizer.isTrivia(tokens[i].kind)) has_content = true;
    }
    if (c < tokens.len) {
        return .{ .found_open = true, .closed = true, .close_end = tokens[c].end, .separators = separators, .has_content = has_content };
    }
    return .{ .found_open = true, .closed = false, .close_end = source.len, .separators = separators, .has_content = has_content };
}

fn classifyPair(text: []const u8, open: []const u8, close: []const u8, nest: []const types.BracketPair) struct { kind: enum { none, open, close }, pair_id: u8 } {
    // check own pair first? order doesn't matter if no text in two roles (loader guarantees). But be safe.
    if (std.mem.eql(u8, text, close)) return .{ .kind = .close, .pair_id = 0 };
    if (std.mem.eql(u8, text, open)) return .{ .kind = .open, .pair_id = 0 };
    for (nest, 0..) |p, ni| {
        const pid: u8 = @intCast(ni + 1);
        if (std.mem.eql(u8, text, p.close)) return .{ .kind = .close, .pair_id = pid };
        if (std.mem.eql(u8, text, p.open)) return .{ .kind = .open, .pair_id = pid };
    }
    return .{ .kind = .none, .pair_id = 0 };
}

fn onStackCount(stack: []const StackEntry, pair_id: u8) u32 {
    var n: u32 = 0;
    for (stack) |e| {
        if (e.pair_id == pair_id) n += 1;
    }
    return n;
}

fn balancedRegionStack(
    tokens: []const Token,
    source: []const u8,
    match_last: usize,
    search_from: usize,
    open: []const u8,
    close: []const u8,
    separator: ?[]const u8,
    nest: []const types.BracketPair,
) Region {
    // Full-stream stack pass. Collect facts per own-open token index.
    var facts_by_tok: std.AutoHashMap(u32, OpenFacts) = .init(std.heap.page_allocator);
    defer facts_by_tok.deinit();
    var stack: std.ArrayList(StackEntry) = .empty;
    defer stack.deinit(std.heap.page_allocator);

    for (0..tokens.len) |i| {
        const t = tokenText(source, tokens, i);
        const cl = classifyPair(t, open, close, nest);
        switch (cl.kind) {
            .close => {
                if (onStackCount(stack.items, cl.pair_id) == 0) continue; // stray
                // recovery: pop until matching pair_id; entries above stay unclosed
                while (stack.items.len > 0) {
                    const popped = stack.pop().?;
                    if (popped.pair_id == cl.pair_id) {
                        if (popped.pair_id == 0) {
                            if (facts_by_tok.getPtr(popped.open_tok)) |f| {
                                if (f.close_tok == none) f.close_tok = @intCast(i);
                            }
                        }
                        break;
                    }
                    // popped by recovery: remains unclosed (close_tok stays none)
                }
                // credit_content to new top: the closer is content of the enclosing owner
                if (stack.items.len > 0) {
                    const top = stack.items[stack.items.len - 1];
                    if (top.pair_id == 0) {
                        if (facts_by_tok.getPtr(top.open_tok)) |f| f.has_content = true;
                    }
                }
            },
            .open => {
                // credit_content to current top before push
                if (stack.items.len > 0) {
                    const top = stack.items[stack.items.len - 1];
                    if (top.pair_id == 0) {
                        if (facts_by_tok.getPtr(top.open_tok)) |f| f.has_content = true;
                    }
                }
                // push
                if (cl.pair_id == 0) {
                    facts_by_tok.put(@intCast(i), .{}) catch return .{ .found_open = false, .closed = false, .close_end = source.len, .separators = 0, .has_content = false };
                    stack.append(std.heap.page_allocator, .{ .pair_id = 0, .open_tok = @intCast(i) }) catch return .{ .found_open = false, .closed = false, .close_end = source.len, .separators = 0, .has_content = false };
                } else {
                    stack.append(std.heap.page_allocator, .{ .pair_id = cl.pair_id, .open_tok = none }) catch return .{ .found_open = false, .closed = false, .close_end = source.len, .separators = 0, .has_content = false };
                }
            },
            .none => {
                if (stack.items.len == 0) continue;
                const top = stack.items[stack.items.len - 1];
                if (top.pair_id != 0) continue;
                const f = facts_by_tok.getPtr(top.open_tok) orelse continue;
                if (separator) |sep| {
                    if (std.mem.eql(u8, t, sep)) {
                        f.separators += 1;
                        continue;
                    }
                }
                if (!tokenizer.isTrivia(tokens[i].kind)) f.has_content = true;
            },
        }
    }

    // start rule
    const from: usize = if (isOwnOpen(tokens, source, match_last, open)) match_last else search_from;
    var open_tok: usize = from;
    while (open_tok < tokens.len) : (open_tok += 1) {
        if (std.mem.eql(u8, tokenText(source, tokens, open_tok), open)) break;
    }
    if (open_tok >= tokens.len) {
        return .{ .found_open = false, .closed = false, .close_end = source.len, .separators = 0, .has_content = false };
    }
    const f = facts_by_tok.get(@intCast(open_tok)) orelse return .{ .found_open = false, .closed = false, .close_end = source.len, .separators = 0, .has_content = false };
    if (f.close_tok == none) {
        return .{ .found_open = true, .closed = false, .close_end = source.len, .separators = f.separators, .has_content = f.has_content };
    }
    return .{ .found_open = true, .closed = true, .close_end = tokens[f.close_tok].end, .separators = f.separators, .has_content = f.has_content };
}

/// Frozen copy of `BalancedKey.eql` (`scan_index.zig`) before `grammar-model-core`.
pub fn balancedKeyEql(a: scan_index.BalancedKey, b: scan_index.BalancedKey) bool {
    if (!std.mem.eql(u8, a.open, b.open)) return false;
    if (!std.mem.eql(u8, a.close, b.close)) return false;
    if ((a.separator == null) != (b.separator == null)) return false;
    if (a.separator) |sa| if (!std.mem.eql(u8, sa, b.separator.?)) return false;
    if (a.nest.len != b.nest.len) return false;
    for (a.nest, b.nest) |an, bn| {
        if (!std.mem.eql(u8, an.open, bn.open)) return false;
        if (!std.mem.eql(u8, an.close, bn.close)) return false;
    }
    return true;
}

/// Frozen copy of the inline `TerminatorKey` comparison in `ScanCache.terminator`.
pub fn terminatorKeyEql(a: scan_index.TerminatorKey, b: scan_index.TerminatorKey) bool {
    return std.mem.eql(u8, a.terminator, b.terminator) and a.at_column == b.at_column;
}

/// Frozen copy of the inline `RunKey` comparison in `ScanCache.commentRun`.
pub fn runKeyEql(a: comment_run_index.RunKey, b: comment_run_index.RunKey) bool {
    return a.kind_id == b.kind_id and std.mem.eql(u8, a.join, b.join);
}
