const CharClass = @import("recognizer.zig").CharClass;

pub fn ccOf(spec: []const u8) CharClass {
    var cc = CharClass{};
    for (spec) |c| cc.set(c);
    return cc;
}
