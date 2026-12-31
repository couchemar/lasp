const args_mod = @import("args.zig");
const diagnostics = @import("diagnostics.zig");
const grammar_set = @import("grammar_set.zig");
const lint = @import("../grammar/lint.zig");
const std = @import("std");

pub fn run(io: std.Io, allocator: std.mem.Allocator, parsed: args_mod.ParsedArgs, stdout: *std.Io.Writer) !void {
    const lg = try grammar_set.loadGrammarFile(io, allocator, parsed.target_path, parsed.target_path);
    const findings = try lint.undeclaredKeywords(allocator, &lg.grammar);

    for (findings) |f| {
        const pattern_type = if (f.pattern_index < lg.grammar.patterns.len)
            lg.grammar.patterns[f.pattern_index].type_name
        else
            "?";
        try diagnostics.formatLintFinding(stdout, .{
            .pattern_index = f.pattern_index,
            .pattern_type = pattern_type,
            .word = f.word,
            .uses = f.uses,
        });
        try stdout.writeAll("\n");
    }

    if (findings.len > 0) {
        try stdout.flush();
        std.process.exit(1);
    }
}
