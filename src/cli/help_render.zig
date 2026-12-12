//! Renders `--help` text and the Markdown flag tables from `command_specs`.
//! Every function is evaluated at compile time: help is a constant, so
//! `helpText` needs no allocation. Visibility is decided in one place
//! (`table.isVisibleFlag`); both formatters read the same rows.
const table = @import("command_table");

comptime {
    table.validateTable();
}

/// Enough for the whole table plus the general help (checked by the compiler).
const eval_quota = 4_000_000;

/// One rendered row: `cell` is the spelling cell without alignment padding,
/// `short` says whether it starts with a short spelling, `summary` is the text
/// (the automatic annotation included).
pub const Row = struct {
    cell: []const u8,
    short: bool,
    summary: []const u8,
};

/// True when `f` is a Visible_Row of `spec`: an accepted, non-forbidden flag.
pub const isVisible = table.isVisibleFlag;

/// The Visible_Rows of `spec`, in table order.
pub fn visibleFlags(comptime spec: table.CommandSpec) []const table.FlagSpec {
    comptime {
        @setEvalBranchQuota(eval_quota);
        var count: usize = 0;
        for (spec.flags) |f| {
            if (isVisible(spec, f)) {
                count += 1;
            }
        }
        var out: [count]table.FlagSpec = undefined;
        var i: usize = 0;
        for (spec.flags) |f| {
            if (isVisible(spec, f)) {
                out[i] = f;
                i += 1;
            }
        }
        const rows = out;
        return &rows;
    }
}

/// The short spelling (`-n`) of a row, or "" when it has none.
fn shortSpelling(comptime spellings: []const []const u8) []const u8 {
    for (spellings) |s| {
        if (s.len == 2 and s[0] == '-' and s[1] != '-') {
            return s;
        }
    }
    return "";
}

/// " (needs a grammar)" when `spec` lists a `needs_grammar` rule for one of the spellings.
fn grammarNote(comptime spec: table.CommandSpec, comptime f: table.FlagSpec) []const u8 {
    for (spec.needs_grammar) |r| {
        for (f.spellings) |s| {
            if (comptime eql(r.flag, s)) {
                return " (needs a grammar)";
            }
        }
    }
    return "";
}

fn eql(comptime a: []const u8, comptime b: []const u8) bool {
    if (a.len != b.len) {
        return false;
    }
    for (a, b) |x, y| {
        if (x != y) {
            return false;
        }
    }
    return true;
}

fn cellOf(comptime short: []const u8, comptime long: []const u8, comptime value_name: []const u8) []const u8 {
    const named = if (value_name.len > 0) long ++ " " ++ value_name else long;
    return if (short.len > 0) short ++ ", " ++ named else named;
}

pub fn flagRow(comptime spec: table.CommandSpec, comptime f: table.FlagSpec) Row {
    @setEvalBranchQuota(eval_quota);
    const short = shortSpelling(f.spellings);
    return .{
        .cell = cellOf(short, table.longSpelling(f), f.value_name),
        .short = short.len > 0,
        .summary = f.summary ++ grammarNote(spec, f),
    };
}

pub fn argRow(comptime p: table.PositionalSpec) Row {
    return .{ .cell = p.name, .short = false, .summary = p.summary };
}

fn globalRow(comptime g: table.GlobalFlag) Row {
    const short = shortSpelling(g.spellings);
    return .{ .cell = cellOf(short, table.longSpelling(.{ .spellings = g.spellings, .kind = .version }), ""), .short = short.len > 0, .summary = g.summary };
}

fn spaces(comptime n: usize) []const u8 {
    return " " ** n;
}

/// The cell as printed in a text section: flag cells without a short spelling reserve its four columns.
fn textCell(comptime row: Row, comptime is_flag: bool) []const u8 {
    return if (is_flag and !row.short) "    " ++ row.cell else row.cell;
}

/// One text section: every row indented by two, summaries in one column (widest cell plus two).
fn section(comptime rows: []const Row, comptime is_flag: bool) []const u8 {
    comptime {
        var widest: usize = 0;
        for (rows) |r| {
            widest = @max(widest, textCell(r, is_flag).len);
        }
        var out: []const u8 = "";
        for (rows) |r| {
            const cell = textCell(r, is_flag);
            out = out ++ "  " ++ cell ++ spaces(widest - cell.len + 2) ++ r.summary ++ "\n";
        }
        return out;
    }
}

fn flagRows(comptime spec: table.CommandSpec) []const Row {
    comptime {
        const visible = visibleFlags(spec);
        var out: [visible.len]Row = undefined;
        for (visible, 0..) |f, i| {
            out[i] = flagRow(spec, f);
        }
        const rows = out;
        return &rows;
    }
}

/// One row per item, made by `make`.
fn mapRows(comptime items: anytype, comptime make: anytype) []const Row {
    comptime {
        var out: [items.len]Row = undefined;
        for (items, 0..) |item, i| {
            out[i] = make(item);
        }
        const rows = out;
        return &rows;
    }
}

fn argRows(comptime spec: table.CommandSpec) []const Row {
    return mapRows(spec.positionals, argRow);
}

fn globalRows() []const Row {
    return mapRows(table.general.global_flags, globalRow);
}

/// The help of one command: title, usage, arguments, flags, the global flags and the notes.
pub fn commandHelp(comptime spec: table.CommandSpec) []const u8 {
    comptime {
        @setEvalBranchQuota(eval_quota);
        var out: []const u8 = "lasp " ++ spec.name ++ " - " ++ spec.summary ++ "\n\nUsage:\n  " ++ spec.usage ++ "\n";
        if (spec.positionals.len > 0) {
            out = out ++ "\nArguments:\n" ++ section(argRows(spec), false);
        }
        if (visibleFlags(spec).len > 0) {
            out = out ++ "\nFlags:\n" ++ section(flagRows(spec), true);
        }
        out = out ++ "\nGlobal flags:\n" ++ section(globalRows(), true);
        if (spec.notes.len > 0) {
            out = out ++ "\n" ++ spec.notes ++ "\n";
        }
        return out;
    }
}

/// The general help: usage lines in table order, the global flags, the pointer and the notes.
pub fn generalHelp() []const u8 {
    comptime {
        @setEvalBranchQuota(eval_quota);
        var out: []const u8 = table.general.title ++ "\n\nUsage:\n";
        for (table.command_specs) |spec| {
            if (!spec.global) {
                out = out ++ "  " ++ spec.usage ++ "\n";
            }
        }
        for (table.command_specs) |spec| {
            if (spec.global) {
                out = out ++ "  " ++ spec.usage ++ "\n";
            }
        }
        return out ++ "\nFlags:\n" ++ section(globalRows(), true) ++ "\n" ++ table.general.pointer ++ "\n\n" ++ table.general.notes ++ "\n";
    }
}

/// `s` with every `from` byte replaced by `to`.
fn replaceByte(comptime s: []const u8, comptime from: u8, comptime to: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (s) |c| {
            out = out ++ if (c == from) to else &[_]u8{c};
        }
        return out;
    }
}

/// One Markdown table line: the cell in a code span (`|` escaped), the summary (`<` escaped).
pub fn markdownRow(comptime row: Row) []const u8 {
    const cell = replaceByte(row.cell, '|', "\\|");
    const summary = replaceByte(row.summary, '<', "\\<");
    return "| `" ++ cell ++ "` | " ++ summary ++ " |\n";
}

/// The Markdown table of a command's arguments and Visible_Rows (the generated block of the reference).
pub fn renderMarkdown(comptime spec: table.CommandSpec) []const u8 {
    comptime {
        @setEvalBranchQuota(eval_quota);
        var out: []const u8 = "| Argument / flag | Meaning |\n|---|---|\n";
        for (argRows(spec)) |r| {
            out = out ++ markdownRow(r);
        }
        for (flagRows(spec)) |r| {
            out = out ++ markdownRow(r);
        }
        return out;
    }
}
