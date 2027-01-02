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

pub fn dispatch(scene: *sc.Scene, opts: *const sc.SceneOverrides, out_stats: *RenderStats) (SppmError || path.SimpleVolPathError || bdpt.BdptError)!void {
    out_stats.* = .{};
    if (scene.use_wavefront or opts.use_wavefront) {
        wavefront.integrateWavefront(scene, opts, out_stats);
        return;
    }
    switch (scene.integrator.kind) {
        .volpath => path.integrateVolPath(scene, opts, out_stats),
        .path => path.integratePath(scene, opts, out_stats),
        .bdpt => try bdpt.integrateBdpt(scene, opts, out_stats),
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

test "dispatch maps the integrator names and honors the wavefront override" {
    const t = std.testing;
    inline for (@typeInfo(sc.IntegratorKind).@"enum".field_names) |field| {
        const kind = @field(sc.IntegratorKind, field);
        try t.expectEqual(kind, sc.IntegratorKind.fromName(kindName(kind, false)).?);
        try t.expectEqualStrings("wavefront", kindName(kind, true));
    }
}

test "dispatch simplevolpath adds emission only on absorption and respects scattering depth" {
    const t = std.testing;
    const opts = sc.SceneOverrides{ .quiet = true, .n_threads = 1, .disable_pixel_jitter = true, .disable_wavelength_jitter = true };
    // Fill all space so each ray collides, independent of the sampled direction.
    // The pure scatterer emits no radiance, even with a nonzero Le parameter.
    const Case = struct { absorption: u8, scattering: u8, depth: u8 };
    for ([_]Case{
        .{ .absorption = 1, .scattering = 0, .depth = 0 },
        .{ .absorption = 0, .scattering = 1, .depth = 0 },
        .{ .absorption = 0, .scattering = 1, .depth = 1 },
    }) |c| {
        var buf: [1024]u8 = undefined;
        const source = try std.fmt.bufPrint(&buf,
            \\Sampler "independent" "integer pixelsamples" 1
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\Integrator "simplevolpath" "integer maxdepth" {d}
            \\MakeNamedMedium "fog" "string type" "homogeneous"
            \\  "spectrum sigma_a" [360 {d} 830 {d}] "spectrum sigma_s" [360 {d} 830 {d}]
            \\  "rgb Le" [1 1 1]
            \\MediumInterface "" "fog"
            \\Camera "perspective"
            \\WorldBegin
        , .{ c.depth, c.absorption, c.absorption, c.scattering, c.scattering });
        var err: sc.ParseError = .{};
        var scene = try sc.loadSceneString(t.allocator, source, "fog.pbrt", opts, &err);
        defer scene.deinit();
        var stats: RenderStats = .{};
        try dispatch(&scene, &opts, &stats);
        try t.expectEqual(@as(i64, 1), stats.samples_completed);
        try t.expectEqual(@as(i64, 1) + c.depth, stats.total_rays);
        const rgb = scene.film.getPixelRgb(.{ .x = 0, .y = 0 }, stats.splat_scale);
        try t.expect(std.math.isFinite(rgb.x) and std.math.isFinite(rgb.y) and std.math.isFinite(rgb.z));
        try t.expectEqual(c.absorption != 0, rgb.x != 0 or rgb.y != 0 or rgb.z != 0);
    }
}
