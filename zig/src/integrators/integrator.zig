// zig/src/integrators/integrator.zig — Unified Zero-CRT Integrator Dispatch Module.
const std = @import("std");
const sc = @import("../scene/scene.zig");

pub const common = @import("common.zig");
pub const path = @import("path.zig");
pub const wavefront = @import("wavefront.zig");
pub const bdpt = @import("bdpt.zig");
pub const sppm = @import("sppm.zig");
pub const function = @import("function.zig");

pub const RenderStats = common.RenderStats;
pub const SppmError = sppm.SppmError;
pub const shadow_eps = common.shadow_eps;
pub const spawnRayDiff = common.spawnRayDiff;
pub const surfaceWeight = common.surfaceWeight;
pub const surfaceUnoccluded = common.surfaceUnoccluded;

pub fn kindName(k: sc.IntegratorKind, wf: bool) []const u8 {
    if (wf) return "wavefront";
    return switch (k) {
        .volpath => "volpath",
        .path => "path",
        .bdpt => "bdpt",
        .lightpath => "lightpath",
        .mlt => "mlt",
        .sppm => "sppm",
        .ao => "ao",
        .simplepath => "simplepath",
        .simplevolpath => "simplevolpath",
        .randomwalk => "randomwalk",
        .function => "function",
    };
}

pub fn dispatch(scene: *sc.Scene, opts: *const sc.SceneOverrides, out_stats: *RenderStats) (SppmError || path.SimpleVolPathError)!void {
    out_stats.* = .{};
    if (scene.use_wavefront or opts.use_wavefront) {
        wavefront.integrateWavefront(scene, opts, out_stats);
        return;
    }
    switch (scene.integrator.kind) {
        .volpath => path.integrateVolPath(scene, opts, out_stats),
        .path => path.integratePath(scene, opts, out_stats),
        .bdpt => bdpt.integrateBdpt(scene, opts, out_stats),
        .lightpath => bdpt.integrateLightPath(scene, opts, out_stats),
        .mlt => bdpt.integrateMlt(scene, opts, out_stats),
        .sppm => try sppm.integrateSppm(scene, opts, out_stats),
        .ao => path.integrateAO(scene, opts, out_stats),
        .simplepath => path.integrateSimplePath(scene, opts, out_stats),
        .simplevolpath => try path.integrateSimpleVolPath(scene, opts, out_stats),
        .randomwalk => path.integrateRandomWalk(scene, opts, out_stats),
        .function => {}, // The CLI handles report and preview output separately.
    }
}
