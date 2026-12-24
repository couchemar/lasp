//! Test-only reference stepper for the pairing law: the step rule of
//! `tests/alloy/pairing.als` written in Zig. It is the executable form the
//! planned single pairing replays its new code against. Production code never
//! imports it.

const std = @import("std");

/// A reference pair: its opener texts and its closer (none for an anchor pair).
pub const RefPair = struct {
    openers: []const []const u8 = &.{},
    closer: ?[]const u8 = null,
};

/// A reference token: its text (null for another token) and whether it is trivia.
pub const RefToken = struct {
    text: ?[]const u8 = null,
    trivia: bool = false,
};

/// The stack state after one token.
pub const Step = struct {
    /// Opener token indices, bottom to top.
    stk: []const u32,
    /// The opener this token closed, if it recovered.
    closes: ?u32 = null,
    /// A closer with no entry of its pair.
    pending_return: bool = false,
};

/// The pair whose opener text is this stack entry's text, if any.
fn pairOfEntry(tokens: []const RefToken, pairs: []const RefPair, entry: u32) ?usize {
    const text = tokens[entry].text orelse return null;
    for (pairs, 0..) |pair, i| {
        for (pair.openers) |opener| {
            if (std.mem.eql(u8, opener, text)) return i;
        }
    }
    return null;
}

fn inSet(set: []const usize, i: usize) bool {
    for (set) |x| {
        if (x == i) return true;
    }
    return false;
}

/// The stack pass over `tokens` for the pair set `owner` plus `nest` (pair
/// indices): an opener pushes, a closer pops down to and including the topmost
/// entry of its pair (or is a pending return), anything else leaves it.
pub fn stepPairing(a: std.mem.Allocator, tokens: []const RefToken, pairs: []const RefPair, owner: usize, nest: []const usize) ![]Step {
    var steps: std.ArrayList(Step) = .empty;
    var stack: std.ArrayList(u32) = .empty;
    for (tokens, 0..) |tok, i| {
        var closes: ?u32 = null;
        var pending_return = false;
        if (!tok.trivia) {
            if (tok.text) |text| {
                var pushed = false;
                for (0..pairs.len) |pi| {
                    if (pi == owner or inSet(nest, pi)) {
                        for (pairs[pi].openers) |opener| {
                            if (std.mem.eql(u8, opener, text)) {
                                try stack.append(a, @intCast(i));
                                pushed = true;
                            }
                        }
                    }
                }
                if (!pushed) {
                    for (0..pairs.len) |pi| {
                        if (pi == owner or inSet(nest, pi)) {
                            if (pairs[pi].closer) |closer| {
                                if (std.mem.eql(u8, closer, text)) {
                                    var found: ?usize = null;
                                    var k = stack.items.len;
                                    while (k > 0) {
                                        k -= 1;
                                        if (pairOfEntry(tokens, pairs, stack.items[k]) == pi) {
                                            found = k;
                                            break;
                                        }
                                    }
                                    if (found) |f| {
                                        closes = stack.items[f];
                                        stack.shrinkRetainingCapacity(f);
                                    } else {
                                        pending_return = true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        try steps.append(a, .{ .stk = try a.dupe(u32, stack.items), .closes = closes, .pending_return = pending_return });
    }
    return steps.toOwnedSlice(a);
}

/// The next occurrence of `text` after `p`: the anchor instance of occurrence
/// `p` closes there, and the last occurrence is unclosed.
pub fn anchorClose(tokens: []const RefToken, text: []const u8, p: u32) ?u32 {
    var i: usize = p + 1;
    while (i < tokens.len) : (i += 1) {
        if (tokens[i].text) |t| {
            if (std.mem.eql(u8, t, text)) return @intCast(i);
        }
    }
    return null;
}

/// The scope stack of today's block tracking with a shared closer: it pushes
/// only openers whose text is `tracked`, and a closer of `scope` pops its top
/// whatever opened the entry that closer ends. Returns the top after each token.
pub fn scopeTopsSharedCloser(a: std.mem.Allocator, tokens: []const RefToken, pairs: []const RefPair, scope: usize, tracked: []const u8) ![]?u32 {
    const tops = try a.alloc(?u32, tokens.len);
    var stack: std.ArrayList(u32) = .empty;
    for (tokens, tops, 0..) |tok, *top, i| {
        if (!tok.trivia) {
            if (tok.text) |text| {
                if (std.mem.eql(u8, text, tracked)) {
                    try stack.append(a, @intCast(i));
                } else if (pairs[scope].closer) |closer| {
                    if (std.mem.eql(u8, text, closer) and stack.items.len > 0) _ = stack.pop();
                }
            }
        }
        top.* = if (stack.items.len > 0) stack.items[stack.items.len - 1] else null;
    }
    return tops;
}

/// The innermost open instance of `scope` enclosing position `p`, including an
/// opener at `p` itself: the topmost scope entry of the stack after `p`.
pub fn scopeAt(steps: []const Step, tokens: []const RefToken, pairs: []const RefPair, scope: usize, p: usize) ?u32 {
    const stk = steps[p].stk;
    var k = stk.len;
    while (k > 0) {
        k -= 1;
        if (pairOfEntry(tokens, pairs, stk[k]) == scope) return stk[k];
    }
    return null;
}
