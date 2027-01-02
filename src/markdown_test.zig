const markdown = @import("markdown");
const std = @import("std");
const testing = std.testing;

test "escapeCell escapes only a bar" {
    try testing.expectEqualStrings("a\\|b", comptime markdown.escapeCell("a|b"));
    try testing.expectEqualStrings("a<b>c", comptime markdown.escapeCell("a<b>c"));
    try testing.expectEqualStrings("plain", comptime markdown.escapeCell("plain"));
}

test "escapeText escapes a bar and an angle bracket" {
    try testing.expectEqualStrings("a\\|b\\<c>", comptime markdown.escapeText("a|b<c>"));
    try testing.expectEqualStrings("plain", comptime markdown.escapeText("plain"));
}
