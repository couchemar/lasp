//! Output for `lasp regions`: wrapped JSON and the `--jsonl` records.
//!
//! Every string goes through `writeJsonString`; floats print with two decimals.

const json = @import("../output/json.zig");
const std = @import("std");
const types = @import("types.zig");

fn writeFloat(w: *std.Io.Writer, v: f32) !void {
    try w.print("{d:.2}", .{v});
}

/// Why a candidate scores exactly 0 despite coverage: no pattern class at or
/// above tau_d, so the diversity factor log2(1+k) is 0.
fn writeZeroScoreReason(w: *std.Io.Writer, coverage: f32, classes: u32) !void {
    if (classes == 0 and coverage > 0.0) {
        try w.writeAll(",\"zero_score_reason\":\"no_class_at_or_above_tau_d\"");
    }
}

fn writeParams(w: *std.Io.Writer, p: types.Params) !void {
    try w.print("{{\"window\":{d},\"min_cov\":", .{p.window});
    try writeFloat(w, p.min_cov);
    try w.writeAll(",\"margin\":");
    try writeFloat(w, p.margin);
    try w.print(",\"hysteresis\":{d},\"tau_d\":", .{p.hysteresis});
    try writeFloat(w, p.tau_d);
    try w.print(",\"vis_lines\":{d},\"vis_share\":", .{p.vis_lines});
    try writeFloat(w, p.vis_share);
    try w.writeAll(",\"prose_share\":");
    try writeFloat(w, p.prose_share);
    try w.writeAll(",\"prose_win\":");
    try writeFloat(w, p.prose_win);
    try w.writeAll(",\"comment_weight\":");
    try writeFloat(w, p.comment_weight);
    try w.writeAll(",\"class_hint\":");
    try writeFloat(w, p.class_hint);
    try w.print(",\"boundary_hints\":{d}", .{p.boundary_hints});
    try w.writeAll("}");
}

/// A candidate's display label: its language, else its grammar identity.
pub fn candidateLabel(cand: types.Candidate, grammar_names: []const []const u8) []const u8 {
    return cand.language orelse grammar_names[cand.grammars[0]];
}

fn writeLabelField(w: *std.Io.Writer, cand: types.Candidate, grammar_names: []const []const u8) !void {
    if (cand.language) |lang| {
        try w.writeAll("\"language\":");
        try json.writeJsonString(w, lang);
    } else {
        try w.writeAll("\"language\":null,\"grammar\":");
        try json.writeJsonString(w, grammar_names[cand.grammars[0]]);
    }
}

fn writeStringArray(w: *std.Io.Writer, items: []const []const u8) !void {
    try w.writeAll("[");
    for (items, 0..) |s, i| {
        if (i > 0) try w.writeAll(",");
        try json.writeJsonString(w, s);
    }
    try w.writeAll("]");
}

fn writeOutcome(w: *std.Io.Writer, outcome: types.Outcome, candidates: []const types.Candidate, grammar_names: []const []const u8) !void {
    switch (outcome) {
        .explained => |ci| {
            try w.writeAll("\"outcome\":\"explained\",");
            try writeLabelField(w, candidates[ci], grammar_names);
        },
        .ambiguous => |set| {
            try w.writeAll("\"outcome\":\"ambiguous\",\"languages\":[");
            for (set, 0..) |ci, i| {
                if (i > 0) try w.writeAll(",");
                try json.writeJsonString(w, candidateLabel(candidates[ci], grammar_names));
            }
            try w.writeAll("]");
        },
        .unknown => try w.writeAll("\"outcome\":\"unknown\""),
        .prose => try w.writeAll("\"outcome\":\"prose\""),
    }
}

fn writeCandidateDetail(w: *std.Io.Writer, rc: types.RegionCandidate, candidates: []const types.Candidate, grammar_names: []const []const u8) !void {
    try w.writeAll("{");
    try writeLabelField(w, candidates[rc.candidate], grammar_names);
    try w.writeAll(",\"coverage\":");
    try writeFloat(w, rc.coverage);
    try w.writeAll(",\"score\":");
    try writeFloat(w, rc.score);
    try w.print(",\"classes\":{d}", .{rc.classes});
    try writeZeroScoreReason(w, rc.coverage, rc.classes);
    try w.writeAll(",\"grammars\":[");
    for (rc.grammars, 0..) |g, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"grammar\":");
        try json.writeJsonString(w, grammar_names[g.grammar]);
        try w.writeAll(",\"coverage\":");
        try writeFloat(w, g.coverage);
        try w.writeAll("}");
    }
    try w.writeAll("]}");
}

fn writeRegionBody(w: *std.Io.Writer, r: types.Region, candidates: []const types.Candidate, grammar_names: []const []const u8) !void {
    try w.print("\"start\":{d},\"end\":{d},\"line\":{d},\"end_line\":{d},", .{ r.start, r.end, r.line, r.end_line });
    try writeOutcome(w, r.outcome, candidates, grammar_names);
    try w.writeAll(",\"candidates\":[");
    for (r.candidates, 0..) |rc, i| {
        if (i > 0) try w.writeAll(",");
        try writeCandidateDetail(w, rc, candidates, grammar_names);
    }
    try w.writeAll("],\"unobservable\":[");
    for (r.unobservable, 0..) |ci, i| {
        if (i > 0) try w.writeAll(",");
        try json.writeJsonString(w, candidateLabel(candidates[ci], grammar_names));
    }
    try w.writeAll("]");
    if (r.label) |label| {
        try w.writeAll(",\"label\":");
        try json.writeJsonString(w, label);
        if (r.label_source) |src| {
            try w.writeAll(",\"label_source\":");
            try json.writeJsonString(w, src);
        }
    }
}

/// Everything one `lasp regions` result prints.
pub const Context = struct {
    file: []const u8,
    params: types.Params,
    /// The weights source: a table path or `shape`.
    weights: []const u8,
    stale: []const []const u8,
    discovery: types.Discovery,
    candidates: []const types.Candidate,
    grammar_names: []const []const u8,
};

/// `"file":...,"params":{...},"weights":...,"stale_grammars":[...]`, shared by
/// the wrapped object and the `params` record.
fn writeHeaderFields(w: *std.Io.Writer, ctx: Context) !void {
    try w.writeAll("\"file\":");
    try json.writeJsonString(w, ctx.file);
    try w.writeAll(",\"params\":");
    try writeParams(w, ctx.params);
    try w.writeAll(",\"weights\":");
    try json.writeJsonString(w, ctx.weights);
    try w.writeAll(",\"stale_grammars\":");
    try writeStringArray(w, ctx.stale);
}

pub fn writeWrapped(w: *std.Io.Writer, ctx: Context) !void {
    try w.writeAll("{");
    try writeHeaderFields(w, ctx);
    try w.writeAll(",\"regions\":[");
    for (ctx.discovery.regions, 0..) |r, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{");
        try writeRegionBody(w, r, ctx.candidates, ctx.grammar_names);
        try w.writeAll("}");
    }
    try w.writeAll("]}\n");
}

pub fn writeJsonl(w: *std.Io.Writer, ctx: Context, with_evidence: bool) !void {
    const candidates = ctx.candidates;
    const grammar_names = ctx.grammar_names;
    try w.writeAll("{\"kind\":\"params\",");
    try writeHeaderFields(w, ctx);
    try w.writeAll("}\n");

    for (ctx.discovery.regions) |r| {
        try w.writeAll("{\"kind\":\"region\",\"file\":");
        try json.writeJsonString(w, ctx.file);
        try w.writeAll(",");
        try writeRegionBody(w, r, candidates, grammar_names);
        try w.writeAll("}\n");
    }

    if (!with_evidence) return;
    for (ctx.discovery.evidence) |ev| {
        try w.writeAll("{\"kind\":\"evidence\",\"file\":");
        try json.writeJsonString(w, ctx.file);
        try w.print(",\"line\":{d},", .{ev.line});
        try writeOutcome(w, ev.outcome, candidates, grammar_names);
        try w.writeAll(",\"candidates\":[");
        for (ev.candidates, 0..) |c, i| {
            if (i > 0) try w.writeAll(",");
            try w.writeAll("{");
            try writeLabelField(w, candidates[c.candidate], grammar_names);
            try w.writeAll(",\"coverage\":");
            try writeFloat(w, c.coverage);
            try w.writeAll(",\"score\":");
            try writeFloat(w, c.score);
            try w.print(",\"classes\":{d}", .{c.classes});
            try writeZeroScoreReason(w, c.coverage, c.classes);
            try w.print(",\"observable\":{s}}}", .{if (c.observable) "true" else "false"});
        }
        try w.writeAll("]}\n");
    }
}
