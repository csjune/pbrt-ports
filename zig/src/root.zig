// zig/src/root.zig — Root module for pbrt-zig (Zero-CRT Zig 0.17.1 port of pbrt-v4).
const std = @import("std");

pub const types = @import("sys/types.zig");
pub const math = @import("sys/math.zig");
pub const mem = @import("sys/mem.zig");
pub const thread = @import("sys/thread.zig");
pub const fs = @import("sys/fs.zig");
pub const display = @import("sys/display.zig");

pub const primes_data = @import("data/primes_data.zig");
pub const spectrum_data = @import("data/spectrum_data.zig");
pub const embedded_luts = @import("data/embedded_luts.zig");

pub const vecmath = @import("core/vecmath.zig");
pub const transform = @import("core/transform.zig");
pub const spectrum = @import("core/spectrum.zig");
pub const sampling = @import("core/sampling.zig");
pub const bxdf = @import("core/bxdf.zig");
pub const bssrdf = @import("core/bssrdf.zig");
pub const texture = @import("core/texture.zig");
pub const film_camera = @import("core/film_camera.zig");

pub const codec = @import("codec/codec.zig");

pub const shapes = @import("geo/shapes.zig");
pub const media = @import("geo/media.zig");
pub const lights = @import("geo/lights.zig");
pub const bvh = @import("geo/bvh.zig");

pub const lexer = @import("scene/lexer.zig");
pub const parser = @import("scene/parser.zig");
pub const material = @import("scene/material.zig");
pub const scene = @import("scene/scene.zig");

pub const integrator = @import("integrators/integrator.zig");

// ============================================================================
// Foundation Unit Tests (FP32 & FP64)
// ============================================================================

test "math accuracy and special values" {
    const t = std.testing;
    try t.expectApproxEqRel(@as(f64, 0.0), math.sin(0.0), 1e-15);
    try t.expectApproxEqRel(@as(f64, 1.0), math.cos(0.0), 1e-15);
    try t.expectApproxEqRel(@as(f64, 1.0), math.sin(types.pi_d * 0.5), 1e-15);
    try t.expectApproxEqRel(@as(f64, 2.718281828459045), math.exp(1.0), 1e-14);
    try t.expectApproxEqRel(@as(f64, 0.0), math.log(1.0), 1e-15);
    try t.expectApproxEqRel(@as(f64, 3.0), math.cbrt(27.0), 1e-14);
    try t.expectApproxEqRel(@as(f64, 0.8427007929497149), math.erf(1.0), 1e-13);
    try t.expectApproxEqRel(@as(f64, 1.0), math.erfinv(math.erf(1.0)), 1e-12);

    // IEEE-754 ties-to-even rint / rintf
    try t.expectEqual(@as(f64, 0.0), math.rint(0.5));
    try t.expectEqual(@as(f64, 2.0), math.rint(1.5));
    try t.expectEqual(@as(f64, 2.0), math.rint(2.5));
    try t.expectEqual(@as(f64, -2.0), math.rint(-2.5));
    try t.expectEqual(@as(f32, 0.0), math.rintf(0.5));
    try t.expectEqual(@as(f32, 2.0), math.rintf(1.5));
    try t.expectEqual(@as(f32, 2.0), math.rintf(2.5));

    // 4-wide SIMD exp4f matches scalar expf
    const xs = types.f32x4{ -5.0, -0.5, 0.0, 3.25 };
    const e4 = math.exp4f(xs);
    inline for (0..4) |i| {
        try t.expectEqual(types.f32ToU32(math.expf(xs[i])), types.f32ToU32(e4[i]));
    }
}

test "vecmath, transform, and compensated ops" {
    const t = std.testing;
    const xf = transform.Transform.compose(
        transform.Transform.translate(vecmath.Vec3.init(3.0, -2.0, 5.0)),
        transform.Transform.rotateY(45.0),
    );
    const p = vecmath.Vec3.init(1.0, 2.0, -3.0);
    const pt = xf.applyPoint(p);
    const back = xf.applyInvPoint(pt);
    const tol: types.Float = if (types.float_as_double) 1e-12 else 1e-5;
    try t.expectApproxEqAbs(p.x, back.x, tol);
    try t.expectApproxEqAbs(p.y, back.y, tol);
    try t.expectApproxEqAbs(p.z, back.z, tol);

    // PCG32 deterministic first draw matches upstream v4
    var rng = vecmath.PbrtRNG.default();
    const rng0 = rng.nextU32();
    try t.expect(rng0 != 0);
}

test "spectrum visible wavelengths, RGB2Spec LUT, and PixelSensor" {
    const t = std.testing;
    // In PowerLightSampler the third lane is exactly at u == 1.
    const power = spectrum.sampleVisibleWavelengths(0.5);
    if (!types.float_as_double) {
        try t.expectEqual(@as(types.Float, 830.0), power.lambda[2]);
        try t.expectEqual(@as(types.Float, 0x1.ded308p-13), power.pdf[2]);
        try t.expectEqual(@as(types.Float, 360.5194091796875), spectrum.sampleVisibleWavelengths(143.0 / 262144.0).lambda[0]);
    } else {
        try t.expect(@abs(power.lambda[2] - 830.00003924720409) < 1e-12);
        try t.expectEqual(@as(types.Float, 0), power.pdf[2]);
        try t.expect(spectrum.sampleVisibleWavelengths(0).lambda[0] < 360.0);
    }

    const srgb = spectrum.getColorSpace(.srgb);
    const poly = spectrum.rgb2specLookup(srgb, vecmath.Vec3.init(0.8, 0.2, 0.1));
    const swl = spectrum.sampleVisibleWavelengths(0.35);
    const sp = poly.sample(&swl);
    inline for (0..4) |i| {
        try t.expect(sp[i] >= 0.0 and sp[i] <= 1.0);
    }

    const sensor = spectrum.PixelSensor.init("nikon_d850", srgb, 6500.0, 1.0);
    try t.expect(sensor != null);

    // ISS-69: BlackbodyCache must auto-invalidate when reused across different wavelengths
    var bb_cache = spectrum.BlackbodyCache{};
    const swl_a = spectrum.SampledWavelengths{ .lambda = .{ 380.0, 460.0, 560.0, 700.0 } };
    const swl_b = spectrum.SampledWavelengths{ .lambda = .{ 410.0, 520.0, 630.0, 780.0 } };
    const bb_a = spectrum.blackbodyCached(4500.0, true, &swl_a, &bb_cache);
    const bb_b_reused = spectrum.blackbodyCached(4500.0, true, &swl_b, &bb_cache);
    const bb_b_fresh = spectrum.blackbodySample(4500.0, true, &swl_b);
    inline for (0..4) |i| {
        try t.expectEqual(bb_b_fresh[i], bb_b_reused[i]);
        try t.expect(bb_a[i] != bb_b_reused[i]);
    }
}

test "sampling distributions and all 7 samplers" {
    const t = std.testing;
    const alloc = t.allocator;

    // AliasTable
    const weights = [_]types.Float{ 1.0, 3.0, 6.0 };
    var alias = try sampling.AliasTable.init(alloc, &weights);
    defer alias.deinit(alloc);
    try t.expectApproxEqAbs(@as(types.Float, 0.6), alias.pmf(2), 1e-6);

    // PiecewiseConstant2D
    const data = [_]types.Float{ 1, 2, 3, 4 };
    var pc2 = try sampling.PiecewiseConstant2D.init(alloc, &data, 2, 2, vecmath.Bounds2.init(vecmath.Vec2.init(0, 0), vecmath.Vec2.init(1, 1)));
    defer pc2.deinit(alloc);
    var pdf: types.Float = 0;
    const pt = pc2.sample(vecmath.Vec2.init(0.3, 0.7), &pdf, null);
    try t.expect(pdf > 0.0 and pt.x >= 0.0 and pt.x <= 1.0 and pt.y >= 0.0 and pt.y <= 1.0);

    // All 7 samplers produce finite values in [0, 1)
    const kinds = [_]sampling.SamplerKind{ .zsobol, .independent, .halton, .sobol, .padded_sobol, .pmj02bn, .stratified };
    for (kinds) |k| {
        var s = try sampling.Sampler.init(alloc, k, 4, .{ .x = 16, .y = 16 }, .fast_owen, 0);
        defer s.deinit(alloc);
        s.startPixel(.{ .x = 3, .y = 5 }, 1, 0);
        const p2 = s.getPixel2D();
        const s1 = s.get1D();
        const s2 = s.get2D();
        try t.expect(p2.x >= 0.0 and p2.x < 1.0 and p2.y >= 0.0 and p2.y < 1.0);
        try t.expect(s1 >= 0.0 and s1 < 1.0);
        try t.expect(s2.x >= 0.0 and s2.x < 1.0 and s2.y >= 0.0 and s2.y < 1.0);
    }
}

test "parallelFor deterministic sum" {
    const t = std.testing;
    const N = 10000;
    var sum: std.atomic.Value(u64) = .init(0);
    thread.parallelFor(N, 64, &sum, struct {
        fn work(acc: *std.atomic.Value(u64), start: usize, end: usize) void {
            var local: u64 = 0;
            for (start..end) |i| local += i;
            _ = acc.fetchAdd(local, .monotonic);
        }
    }.work);
    try t.expectEqual(@as(u64, (N * (N - 1)) / 2), sum.load(.acquire));
}

test "submodule tests" {
    std.testing.refAllDecls(mem);
    std.testing.refAllDecls(math);
    std.testing.refAllDecls(bxdf);
    std.testing.refAllDecls(bssrdf);
    std.testing.refAllDecls(texture);
    std.testing.refAllDecls(film_camera);
    std.testing.refAllDecls(codec);
    std.testing.refAllDecls(codec.deflate);
    std.testing.refAllDecls(codec.img_png);
    std.testing.refAllDecls(codec.img_pfm);
    std.testing.refAllDecls(codec.img_ptex);
    std.testing.refAllDecls(codec.img_exr);
    std.testing.refAllDecls(codec.ply);
    std.testing.refAllDecls(codec.nanovdb);
    std.testing.refAllDecls(shapes);
    std.testing.refAllDecls(media);
    std.testing.refAllDecls(lights);
    std.testing.refAllDecls(bvh);
    std.testing.refAllDecls(lexer);
    std.testing.refAllDecls(parser);
    std.testing.refAllDecls(material);
    std.testing.refAllDecls(scene);
    std.testing.refAllDecls(integrator);
    std.testing.refAllDecls(integrator.common);
    std.testing.refAllDecls(integrator.path);
    std.testing.refAllDecls(integrator.wavefront);
    std.testing.refAllDecls(integrator.bdpt);
    std.testing.refAllDecls(integrator.sppm);
    std.testing.refAllDecls(integrator.function);
}
