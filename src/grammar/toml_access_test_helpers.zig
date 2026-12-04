const std = @import("std");
const ta = @import("toml_access.zig");
const toml = @import("toml");
const Node = ta.Node;

pub fn testDoc(src: []const u8) !*toml.Document {
    return ta.parseDocument(std.testing.allocator, src);
}

pub fn rootNode(doc: *toml.Document) Node {
    return Node.wrap(doc.root);
}
