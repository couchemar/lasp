const agents_cmd = @import("agents_cmd.zig");
const std = @import("std");
const usage_docs = @import("usage_docs");
const testing = std.testing;
const guide_path = "templates/AGENTS.lasp-consumer.md";
test "the embedded guide equals the checked-in file byte for byte" {
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, guide_path, testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(file);
    try testing.expectEqualStrings(file, agents_cmd.text);
}
test "the embedded guide starts with its title, ends with a newline and has no carriage return" {
    try testing.expect(std.mem.startsWith(u8, agents_cmd.text, "# AGENTS.md\n"));
    try testing.expect(std.mem.endsWith(u8, agents_cmd.text, "\n"));
    try testing.expect(std.mem.indexOfScalar(u8, agents_cmd.text, '\r') == null);
}
test "the embedded guide's generated blocks are current" {
    switch (try usage_docs.check(testing.allocator, agents_cmd.text)) {
        .current => {},
        .problem => return error.GeneratedBlockProblem,
        .drift => return error.GeneratedBlockOutOfDate,
    }
}
test "run writes the guide and nothing else" {
    var buf: [1 << 17]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try agents_cmd.run(&w);
    try testing.expectEqualStrings(agents_cmd.text, w.buffered());
}
