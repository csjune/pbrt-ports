// zig/src/integrators/common.zig — Shared integrator helpers & RenderStats contract.
const types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const vm = @import("../core/vecmath.zig");
const spec = @import("../core/spectrum.zig");
const bxdf = @import("../core/bxdf.zig");
const shapes = @import("../geo/shapes.zig");
const sc = @import("../scene/scene.zig");

const Float = types.Float;
const Vec3 = vm.Vec3;
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;
const SampledSpectrum = spec.SampledSpectrum;
const BxDFFlags = bxdf.BxDFFlags;

pub const shadow_eps: Float = types.shadow_eps;

pub const RenderStats = struct {
    render_time_sec: f64 = 0.0,
    total_rays: i64 = 0,
    samples_completed: i64 = 0,
    splat_scale: Float = 1.0,
};

/// SurfaceInteraction::SpawnRay with specular ray-differential propagation.
/// `eta` is the sampled relative index (including on exit); incident direction
/// derivative is multiplied by `eta`, not `1/eta`.
pub inline fn spawnRayDiff(
    si: *const SurfaceInteraction,
    rayi: *const RayDiff,
    wi: Vec3,
    flags: BxDFFlags,
    eta: Float,
) RayDiff {
    var medium: i32 = rayi.ray.medium_id;
    if (si.medium_inside != si.medium_outside) {
        medium = if (Vec3.dot(wi, si.n) > 0.0) si.medium_outside else si.medium_inside;
    }
    var rd = RayDiff{
        .ray = vm.spawnRay(si.p, si.p_err, si.n, si.time, wi, medium),
        .has_diffs = false,
    };
    const is_spec_refl = flags.eql(BxDFFlags.specular_reflection);
    const is_spec_trans = flags.eql(BxDFFlags.specular_transmission);
    if (!rayi.has_diffs or (!is_spec_refl and !is_spec_trans)) return rd;

    var n = si.shading.n;
    var dndx = Vec3.add(Vec3.scale(si.shading.dndu, si.dudx), Vec3.scale(si.shading.dndv, si.dvdx));
    var dndy = Vec3.add(Vec3.scale(si.shading.dndu, si.dudy), Vec3.scale(si.shading.dndv, si.dvdy));
    const dwodx = Vec3.sub(Vec3.neg(rayi.rx_d), si.wo);
    const dwody = Vec3.sub(Vec3.neg(rayi.ry_d), si.wo);
    if (is_spec_trans and Vec3.dot(si.wo, n) < 0.0) {
        n = Vec3.neg(n);
        dndx = Vec3.neg(dndx);
        dndy = Vec3.neg(dndy);
    }
    const wo_n = Vec3.dot(si.wo, n);
    const dx = Vec3.dot(dwodx, n) + Vec3.dot(si.wo, dndx);
    const dy = Vec3.dot(dwody, n) + Vec3.dot(si.wo, dndy);
    rd.rx_o = Vec3.add(si.p, si.dpdx);
    rd.ry_o = Vec3.add(si.p, si.dpdy);
    if (is_spec_refl) {
        rd.rx_d = Vec3.add(
            Vec3.sub(wi, dwodx),
            Vec3.scale(Vec3.add(Vec3.scale(dndx, wo_n), Vec3.scale(n, dx)), 2.0),
        );
        rd.ry_d = Vec3.add(
            Vec3.sub(wi, dwody),
            Vec3.scale(Vec3.add(Vec3.scale(dndy, wo_n), Vec3.scale(n, dy)), 2.0),
        );
    } else {
        const wi_n = Vec3.dot(wi, n);
        if (wi_n == 0.0 or eta == 0.0) return rd;
        const mu = wo_n / eta - math.cfFabs(wi_n);
        const dmu = (1.0 / eta) + (1.0 / (eta * eta)) * wo_n / wi_n;
        rd.rx_d = Vec3.add(
            Vec3.sub(wi, Vec3.scale(dwodx, eta)),
            Vec3.add(Vec3.scale(dndx, mu), Vec3.scale(n, dx * dmu)),
        );
        rd.ry_d = Vec3.add(
            Vec3.sub(wi, Vec3.scale(dwody, eta)),
            Vec3.add(Vec3.scale(dndy, mu), Vec3.scale(n, dy * dmu)),
        );
    }
    rd.has_diffs = Vec3.lenSq(rd.rx_d) <= 1e16 and Vec3.lenSq(rd.ry_d) <= 1e16 and
        Vec3.lenSq(rd.rx_o) <= 1e16 and Vec3.lenSq(rd.ry_o) <= 1e16;
    return rd;
}

/// Per-bounce surface weight before multiplying beta or adjoint factor.
/// Rounding abs_cos / pdf first can flip the roulette test at 1.
pub inline fn surfaceWeight(f: SampledSpectrum, abs_cos: Float, pdf: Float) SampledSpectrum {
    return (f * spec.specSplat(abs_cos)) / spec.specSplat(pdf);
}

/// Scale each VolPath proposal density before applying its shadow estimate.
pub inline fn volpathMisDensity(r_l: SampledSpectrum, r_u: SampledSpectrum, r_p: SampledSpectrum, p_l: Float, scatter_pdf: Float, delta: bool) Float {
    const light = r_l * (r_p * spec.specSplat(p_l));
    if (delta) return spec.specAvg(light);
    const scatter = r_u * (r_p * spec.specSplat(scatter_pdf));
    return spec.specAvg(light + scatter);
}

test "VolPath conditions each proposal before applying shadow weights" {
    const testing = @import("std").testing;
    const third = spec.specSplat(@as(Float, 1) / 3);
    const seven = spec.specSplat(7);
    try testing.expectEqual(@as(Float, 1.75), volpathMisDensity(seven, seven, third, 0.75, 1, true));
    try testing.expectEqual(@as(Float, 1.75), volpathMisDensity(spec.specZero(), seven, third, 1, 0.75, false));
    try testing.expectEqual(@as(Float, 3.5), volpathMisDensity(seven, seven, third, 0.75, 0.75, false));
}

/// Path and SPPM apply the MIS weight before multiplying by the
/// scattering term. Dividing the weight by the PDF first changes rounding.
pub inline fn misDirect(weight: Float, L: SampledSpectrum, f_cos: SampledSpectrum, pdf: Float) SampledSpectrum {
    return (spec.specSplat(weight) * L * f_cos) / spec.specSplat(pdf);
}

pub inline fn misEmission(beta: SampledSpectrum, weight: Float, Le: SampledSpectrum) SampledSpectrum {
    return beta * spec.specSplat(weight) * Le;
}

test "Path and SPPM apply MIS weights before dividing by the light PDF" {
    const testing = @import("std").testing;
    const third: Float = 1.0 / 3.0;
    const seven = spec.specSplat(7);
    try testing.expectEqual(@as(Float, 0.984375), misDirect(0.875, spec.specSplat(9), spec.specSplat(0.375), 3)[0]);
    try testing.expectEqual(@as(Float, 7.0 / 3.0), misDirect(1, seven, spec.specSplat(1), 3)[0]);
    try testing.expectEqual(@as(Float, 1.75), misEmission(spec.specSplat(third), 0.75, seven)[0]);
    try testing.expectEqual(@as(Float, 1.75), misEmission(spec.specSplat(0.75), third, seven)[0]);
}

/// Whole-segment occlusion check (matches v4 Integrator::Unoccluded).
pub inline fn surfaceUnoccluded(
    scene: *const sc.Scene,
    p0: Vec3,
    err0: Vec3,
    n0: Vec3,
    p1: Vec3,
    err1: Vec3,
    n1: Vec3,
    time: Float,
    ray_count: *i64,
) bool {
    const ray = vm.spawnRayTo(p0, err0, n0, time, p1, err1, n1, -1);
    // Squaring a valid shadow segment can overflow or underflow.
    if (!math.cfIsfinite(ray.d.x) or !math.cfIsfinite(ray.d.y) or !math.cfIsfinite(ray.d.z) or
        (ray.d.x == 0 and ray.d.y == 0 and ray.d.z == 0)) return true;
    ray_count.* += 1;
    return !scene.intersectPAlpha(ray, 1.0 - shadow_eps, shapes.alpha_u_hash);
}

test "Path and SPPM trace shadow segments whose squared length overflows or underflows" {
    const t = @import("std").testing;
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [-1 -1 0 1 -1 0 0 1 0]
    ;
    var scene = try sc.loadSceneString(t.allocator, src, "shadow.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    const far: Float = if (Float == f32) 0x1p80 else 0x1p560;
    const zero = Vec3.zero();
    var rays: i64 = 0;
    for ([_]Float{ far, 1.0 / far }) |distance| {
        try t.expect(!surfaceUnoccluded(&scene, Vec3.init(0, 0, -distance), zero, zero, Vec3.init(0, 0, distance), zero, zero, 0, &rays));
        try t.expect(surfaceUnoccluded(&scene, Vec3.init(2, 0, -distance), zero, zero, Vec3.init(2, 0, distance), zero, zero, 0, &rays));
    }
    try t.expect(surfaceUnoccluded(&scene, zero, zero, zero, zero, zero, zero, 0, &rays));
    try t.expectEqual(@as(i64, 4), rays);
}
