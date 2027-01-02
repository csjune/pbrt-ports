// zig/src/core/sampling.zig — Sampling Primitives, Splines, Distributions & Low-Discrepancy Samplers.
// Exact pbrt-v4 & c/ parity (FP32 & FP64): #571 zero-weight guards, stable exponential sampling,
// SIMD interval search, AliasTable FP64->FP32 norm, PiecewiseLinear2D, 8-wide SIMD Sobol, ZSobol 64-dim cache.
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("vecmath.zig");
const primes_data = @import("../data/primes_data.zig");
const luts = @import("../data/embedded_luts.zig");

const Float = types.Float;
const Float4 = types.Float4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Point2i = vm.Point2i;
const Bounds2 = vm.Bounds2;
const PbrtRNG = vm.PbrtRNG;

// ============================================================================
// 1. Linear & Bilinear Sampling with Exact #571 Zero-Weight Guards
// ============================================================================

pub inline fn linearPdf(x: Float, a: Float, b: Float) Float {
    if (x < 0.0 or x > 1.0) return 0.0;
    const ab = a + b;
    if (ab <= 0.0) return 1.0;
    return 2.0 * types.flerp(x, a, b) / ab;
}

pub inline fn sampleLinear(u: Float, a: Float, b: Float) Float {
    const ab = a + b;
    if (ab <= 0.0) return types.fmin(u, types.one_minus_eps);
    if (u == 0.0 and a == 0.0) return 0.0;
    const den = a + m.cfSafeSqrt(types.flerp(u, a * a, b * b));
    if (den <= 0.0) return types.fmin(u, types.one_minus_eps);
    return types.fmin(u * ab / den, types.one_minus_eps);
}

pub inline fn invertLinearSample(x: Float, a: Float, b: Float) Float {
    const ab = a + b;
    if (ab <= 0.0) return x;
    return x * (a * (2.0 - x) + b * x) / ab;
}

pub inline fn bilinearPdf(p: Vec2, w: [4]Float) Float {
    if (p.x < 0.0 or p.x > 1.0 or p.y < 0.0 or p.y > 1.0) return 0.0;
    const wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= 0.0) return 1.0;
    const val = (1.0 - p.x) * (1.0 - p.y) * w[0] + p.x * (1.0 - p.y) * w[1] +
        (1.0 - p.x) * p.y * w[2] + p.x * p.y * w[3];
    return 4.0 * val / wsum;
}

pub inline fn sampleBilinear(u: Vec2, w: [4]Float) Vec2 {
    const wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= 0.0) return .{ .x = types.fmin(u.x, types.one_minus_eps), .y = types.fmin(u.y, types.one_minus_eps) };
    const py = sampleLinear(u.y, w[0] + w[1], w[2] + w[3]);
    const px = sampleLinear(u.x, types.flerp(py, w[0], w[2]), types.flerp(py, w[1], w[3]));
    return .{ .x = px, .y = py };
}

pub inline fn invertBilinearSample(p: Vec2, w: [4]Float) Vec2 {
    const wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= 0.0) return p;
    return .{
        .x = invertLinearSample(p.x, types.flerp(p.y, w[0], w[2]), types.flerp(p.y, w[1], w[3])),
        .y = invertLinearSample(p.y, w[0] + w[1], w[2] + w[3]),
    };
}

// ============================================================================
// 2. MIS Heuristics & Geometric / Analytic Distributions
// ============================================================================

pub inline fn balanceHeuristic(nf: i32, f_pdf: Float, ng: i32, g_pdf: Float) Float {
    const num = @as(Float, @floatFromInt(nf)) * f_pdf;
    const den = num + @as(Float, @floatFromInt(ng)) * g_pdf;
    return if (den > 0.0) (num / den) else 0.0;
}

pub inline fn powerHeuristic(nf: i32, f_pdf: Float, ng: i32, g_pdf: Float) Float {
    const f = @as(Float, @floatFromInt(nf)) * f_pdf;
    const g = @as(Float, @floatFromInt(ng)) * g_pdf;
    const f2 = f * f;
    const den = f2 + g * g;
    if (m.cfIsinf(f2)) return 1.0;
    return if (den > 0.0) (f2 / den) else 0.0;
}

// The last bit of each coordinate affects the reconstructed height at the rim.
pub inline fn azimuthDirection(theta: Float) Vec2 {
    const sc = m.cfSincos(theta);
    return .{ .x = sc.c, .y = sc.s };
}

pub inline fn sampleUniformDiskPolar(u: Vec2) Vec2 {
    const r = m.cfSqrt(u.x);
    const theta = 2.0 * types.pi * u.y;
    return azimuthDirection(theta).scale(r);
}

pub inline fn sampleUniformDiskConcentric(u: Vec2) Vec2 {
    const uo = Vec2.init(2.0 * u.x - 1.0, 2.0 * u.y - 1.0);
    if (uo.x == 0.0 and uo.y == 0.0) return .{ .x = 0, .y = 0 };
    var theta: Float = undefined;
    var r: Float = undefined;
    if (m.cfFabs(uo.x) > m.cfFabs(uo.y)) {
        r = uo.x;
        theta = types.pi_over_4 * (uo.y / uo.x);
    } else {
        r = uo.y;
        theta = types.pi_over_2 - types.pi_over_4 * (uo.x / uo.y);
    }
    return azimuthDirection(theta).scale(r);
}

pub inline fn sampleUniformHemisphere(u: Vec2) Vec3 {
    const z = u.x;
    const r = m.cfSafeSqrt(1.0 - z * z);
    const phi = 2.0 * types.pi * u.y;
    const sc = m.cfFastSincos(phi);
    return .{ .x = r * sc.c, .y = r * sc.s, .z = z };
}

pub inline fn uniformHemispherePdf() Float {
    return types.inv_2pi;
}

pub inline fn sampleCosineHemisphere(u: Vec2) Vec3 {
    const d = sampleUniformDiskConcentric(u);
    const z = m.cfSafeSqrt((1.0 - d.x * d.x) - d.y * d.y);
    return .{ .x = d.x, .y = d.y, .z = z };
}

pub inline fn cosineHemispherePdf(cos_theta: Float) Float {
    return cos_theta * types.inv_pi;
}

pub inline fn sampleUniformSphere(u: Vec2) Vec3 {
    const z = 1.0 - 2.0 * u.x;
    const r = m.cfSafeSqrt(1.0 - z * z);
    const phi = 2.0 * types.pi * u.y;
    const sc = m.cfFastSincos(phi);
    return .{ .x = r * sc.c, .y = r * sc.s, .z = z };
}

pub inline fn uniformSpherePdf() Float {
    return types.inv_4pi;
}

pub inline fn sampleUniformCone(u: Vec2, cos_theta_max: Float) Vec3 {
    const cos_theta = (1.0 - u.x) + u.x * cos_theta_max;
    const sin_theta = m.cfSafeSqrt(1.0 - cos_theta * cos_theta);
    const phi = u.y * 2.0 * types.pi;
    return vm.sphericalDirection(sin_theta, cos_theta, phi);
}

pub inline fn uniformConePdf(cos_theta_max: Float) Float {
    return 1.0 / (2.0 * types.pi * (1.0 - cos_theta_max));
}

pub inline fn sampleUniformTriangle(u: Vec2) Vec3 {
    var b0: Float = undefined;
    var b1: Float = undefined;
    if (u.x < u.y) {
        b0 = u.x * 0.5;
        b1 = u.y - b0;
    } else {
        b1 = u.y * 0.5;
        b0 = u.x - b1;
    }
    return .{ .x = b0, .y = b1, .z = 1.0 - b0 - b1 };
}

pub inline fn sampleExponential(u: Float, rate: Float) Float {
    return -m.cfLog1p(-u) / rate;
}

pub inline fn exponentialPdf(x: Float, a: Float) Float {
    return a * m.cfExp(-a * x);
}

pub inline fn logisticPdf(x_in: Float, s: Float) Float {
    const x = m.cfFabs(x_in);
    const e = m.cfExp(-x / s);
    return e / (s * types.fsqr(1.0 + e));
}

pub inline fn sampleLogistic(u: Float, s: Float) Float {
    return -s * m.cfLog(1.0 / u - 1.0);
}

pub inline fn invertLogisticSample(x: Float, s: Float) Float {
    return 1.0 / (1.0 + m.cfExp(-x / s));
}

pub inline fn trimmedLogisticPdf(x: Float, s: Float, a: Float, b: Float) Float {
    if (x < a or x > b) return 0.0;
    return logisticPdf(x, s) / (invertLogisticSample(b, s) - invertLogisticSample(a, s));
}

pub inline fn sampleTrimmedLogistic(u: Float, s: Float, a: Float, b: Float) Float {
    const uu = types.flerp(u, invertLogisticSample(a, s), invertLogisticSample(b, s));
    return types.fclamp(sampleLogistic(uu, s), a, b);
}

pub inline fn hgP(cos_theta: Float, g_in: Float) Float {
    const g = types.fclamp(g_in, -0.99, 0.99);
    const denom = 1.0 + g * g + 2.0 * g * cos_theta;
    return types.inv_4pi * (1.0 - g * g) / (denom * m.cfSafeSqrt(denom));
}

pub inline fn sampleHg(wo: Vec3, g_in: Float, u: Vec2, out_pdf: ?*Float) Vec3 {
    const g = types.fclamp(g_in, -0.99, 0.99);
    const cos_theta: Float = if (m.cfFabs(g) < @as(f32, 1e-3))
        1.0 - 2.0 * u.x
    else blk: {
        const sq = (1.0 - g * g) / (1.0 + g - 2.0 * g * u.x);
        break :blk (-1.0 / (2.0 * g)) * (1.0 + g * g - sq * sq);
    };
    if (out_pdf) |p| p.* = hgP(cos_theta, g);
    const sin_theta = m.cfSafeSqrt(1.0 - cos_theta * cos_theta);
    const az = azimuthDirection(2.0 * types.pi * u.y);
    const x = sin_theta * az.x;
    const y = sin_theta * az.y;
    const z = types.fclamp(cos_theta, -1.0, 1.0);
    const sign = m.cfCopysign(1.0, wo.z);
    const a = -1.0 / (sign + wo.z);
    const b = wo.x * wo.y * a;
    const xx = 1.0 + sign * wo.x * wo.x * a;
    const yy = sign + wo.y * wo.y * a;
    const axial = wo.scale(z);
    return .{
        .x = x * xx + y * b + axial.x,
        .y = x * (sign * b) + y * yy + axial.y,
        .z = x * (-sign * wo.x) + y * (-wo.y) + axial.z,
    };
}

pub fn sampleDiscrete(weights: []const Float, u: Float, pmf: ?*Float, u_remapped: ?*Float) ?usize {
    if (weights.len == 0) {
        if (pmf) |p| p.* = 0.0;
        return null;
    }
    var sum_w: Float = 0.0;
    for (weights) |w| sum_w += w;
    if (sum_w <= 0.0) {
        if (pmf) |p| p.* = 0.0;
        return null;
    }
    var up = u * sum_w;
    if (up == sum_w) up = vm.nextFloatDown(up);
    var offset: usize = 0;
    var sum: Float = 0.0;
    while (sum + weights[offset] <= up) {
        sum += weights[offset];
        offset += 1;
        if (offset >= weights.len - 1) break;
    }
    if (pmf) |p| p.* = weights[offset] / sum_w;
    if (u_remapped) |ur| ur.* = types.fmin((up - sum) / weights[offset], types.one_minus_eps);
    return offset;
}

// ============================================================================
// 3. Fast SIMD Windowed Sorted Interval Search
// ============================================================================

inline fn lastLeWindow(v: []const Float, x: Float, lo_in: usize, hi: usize) usize {
    var lo = lo_in;
    if (types.float_as_double or v.len < 16) {
        var h = hi;
        while (lo < h) {
            const mid = lo + (h - lo + 1) / 2;
            if (v[mid] <= x) lo = mid else h = mid - 1;
        }
        return lo;
    }
    var span = hi - lo;
    while (span >= 16) : (span >>= 1) {
        const mid = lo + (span + 1) / 2;
        if (v[mid] <= x) lo = mid;
    }
    const start = @min(lo, v.len - 16);
    const a: @Vector(8, Float) = v[start..][0..8].*;
    const b: @Vector(8, Float) = v[start + 8 ..][0..8].*;
    const vx: @Vector(8, Float) = @splat(x);
    const m0: u8 = @bitCast(a <= vx);
    const m1: u8 = @bitCast(b <= vx);
    const count: usize = @popCount(@as(u16, m0) | (@as(u16, m1) << 8));
    if (count == 0) return lo;
    return @min(hi, @max(lo, start + count - 1));
}

pub inline fn sortedInterval(nodes: []const Float, x: Float) usize {
    if (nodes.len < 17) return vm.findInterval(Float, nodes, x);
    return lastLeWindow(nodes[0 .. nodes.len - 1], x, 0, nodes.len - 2);
}

// ============================================================================
// 4. Catmull-Rom Splines (Exact pbrt-v4)
// ============================================================================

pub fn catmullRomWeights(nodes: []const Float, x: Float, offset: *i32, weights: *[4]Float) bool {
    if (nodes.len < 2 or !(x >= nodes[0] and x <= nodes[nodes.len - 1])) return false;
    const idx = sortedInterval(nodes, x);
    offset.* = @as(i32, @intCast(idx)) - 1;
    const x0 = nodes[idx];
    const x1 = nodes[idx + 1];
    const t = (x - x0) / (x1 - x0);
    const t2 = t * t;
    const t3 = t2 * t;
    weights[1] = 2.0 * t3 - 3.0 * t2 + 1.0;
    weights[2] = -2.0 * t3 + 3.0 * t2;
    if (idx > 0) {
        const w0 = (t3 - 2.0 * t2 + t) * (x1 - x0) / (x1 - nodes[idx - 1]);
        weights[0] = -w0;
        weights[2] += w0;
    } else {
        const w0 = t3 - 2.0 * t2 + t;
        weights[0] = 0.0;
        weights[1] -= w0;
        weights[2] += w0;
    }
    if (idx + 2 < nodes.len) {
        const w3 = (t3 - t2) * (x1 - x0) / (nodes[idx + 2] - x0);
        weights[1] -= w3;
        weights[3] = w3;
    } else {
        const w3 = t3 - t2;
        weights[1] -= w3;
        weights[2] += w3;
        weights[3] = 0.0;
    }
    return true;
}

pub fn catmullRomEval(nodes: []const Float, values: []const Float, x: Float) Float {
    if (nodes.len < 2 or !(x >= nodes[0] and x <= nodes[nodes.len - 1])) return 0.0;
    const idx = sortedInterval(nodes, x);
    const x0 = nodes[idx];
    const x1 = nodes[idx + 1];
    const f0 = values[idx];
    const f1 = values[idx + 1];
    const width = x1 - x0;
    const d0 = if (idx > 0) width * (f1 - values[idx - 1]) / (x1 - nodes[idx - 1]) else (f1 - f0);
    const d1 = if (idx + 2 < nodes.len) width * (values[idx + 2] - f0) / (nodes[idx + 2] - x0) else (f1 - f0);
    const t = (x - x0) / width;
    const t2 = t * t;
    const t3 = t2 * t;
    return (2.0 * t3 - 3.0 * t2 + 1.0) * f0 + (-2.0 * t3 + 3.0 * t2) * f1 +
        (t3 - 2.0 * t2 + t) * d0 + (t3 - t2) * d1;
}

pub fn integrateCatmullRom(nodes: []const Float, f: []const Float, cdf: []Float) Float {
    var sum: Float = 0.0;
    cdf[0] = 0.0;
    for (0..nodes.len - 1) |i| {
        const x0 = nodes[i];
        const x1 = nodes[i + 1];
        const f0 = f[i];
        const f1 = f[i + 1];
        const width = x1 - x0;
        const d0 = if (i > 0) width * (f1 - f[i - 1]) / (x1 - nodes[i - 1]) else (f1 - f0);
        const d1 = if (i + 2 < nodes.len) width * (f[i + 2] - f0) / (nodes[i + 2] - x0) else (f1 - f0);
        sum += width * ((f0 + f1) * 0.5 + (d0 - d1) * (1.0 / 12.0));
        cdf[i + 1] = sum;
    }
    return sum;
}

pub fn invertCatmullRom(nodes: []const Float, f: []const Float, u: Float) Float {
    if (!(u > f[0])) return nodes[0];
    if (!(u < f[nodes.len - 1])) return nodes[nodes.len - 1];
    const i = vm.findInterval(Float, f, u);
    const x0 = nodes[i];
    const x1 = nodes[i + 1];
    const f0 = f[i];
    const f1 = f[i + 1];
    const width = x1 - x0;
    const d0 = if (i > 0) width * (f1 - f[i - 1]) / (x1 - nodes[i - 1]) else (f1 - f0);
    const d1 = if (i + 2 < nodes.len) width * (f[i + 2] - f0) / (nodes[i + 2] - x0) else (f1 - f0);

    var a: Float = 0.0;
    var b: Float = 1.0;
    const fa = f0 - u;
    const fb = f1 - u;
    if (m.cfFabs(fa) < @as(f32, 1e-6)) return x0;
    if (m.cfFabs(fb) < @as(f32, 1e-6)) return x1;
    const start_neg = fa < 0.0;
    var t: Float = if (fb != fa) (-fa / (fb - fa)) else 0.5;
    for (0..64) |_| {
        if (!(t > a and t < b)) t = 0.5 * (a + b);
        const t2 = t * t;
        const t3 = t2 * t;
        const fhat = (2.0 * t3 - 3.0 * t2 + 1.0) * f0 + (-2.0 * t3 + 3.0 * t2) * f1 +
            (t3 - 2.0 * t2 + t) * d0 + (t3 - t2) * d1;
        const df = (6.0 * t2 - 6.0 * t) * f0 + (-6.0 * t2 + 6.0 * t) * f1 +
            (3.0 * t2 - 4.0 * t + 1.0) * d0 + (3.0 * t2 - 2.0 * t) * d1;
        const err = fhat - u;
        if (start_neg == (err < 0.0)) a = t else b = t;
        if ((b - a) < @as(f32, 1e-6) or m.cfFabs(err) < @as(f32, 1e-6)) break;
        t = if (df != 0.0) (t - err / df) else (0.5 * (a + b));
    }
    return x0 + t * width;
}

fn crSolveSegment(f0: Float, f1: Float, d0: Float, d1: Float, u_scaled: Float, out_fhat: ?*Float) Float {
    const c2 = 0.5 * d0;
    // v4 evaluates the polynomial coefficient in binary32 first.
    const c3 = @as(Float, @as(f32, 1.0 / 3.0)) * (-2.0 * d0 - d1) + f1 - f0;
    const c4 = 0.25 * (d0 + d1) + 0.5 * (f0 - f1);
    const df2 = -2.0 * d0 - d1 + 3.0 * (f1 - f0);
    const df3 = d0 + d1 + 2.0 * (f0 - f1);

    var a: Float = 0.0;
    var b: Float = 1.0;
    const fa = -u_scaled;
    const fb = vm.poly4(1.0, 0.0, f0, c2, c3, c4) - u_scaled;
    if (m.cfFabs(fa) < @as(f32, 1e-6)) {
        if (out_fhat) |of| of.* = f0;
        return 0.0;
    }
    if (m.cfFabs(fb) < @as(f32, 1e-6)) {
        if (out_fhat) |of| of.* = f1;
        return 1.0;
    }
    const start_neg = fa < 0.0;
    var t: Float = if (fb != fa) (-fa / (fb - fa)) else 0.5;
    var fhat = f0;
    for (0..64) |_| {
        if (!(t > a and t < b)) t = 0.5 * (a + b);
        const Fhat = vm.poly4(t, 0.0, f0, c2, c3, c4);
        fhat = vm.poly3(t, f0, d0, df2, df3);
        const err = Fhat - u_scaled;
        if (start_neg == (err < 0.0)) a = t else b = t;
        if ((b - a) < @as(f32, 1e-6) or m.cfFabs(err) < @as(f32, 1e-6)) break;
        t = if (fhat != 0.0) (t - err / fhat) else (0.5 * (a + b));
    }
    if (out_fhat) |of| of.* = fhat;
    return t;
}

pub fn sampleCatmullRom(nodes: []const Float, f: []const Float, cdf: []const Float, u_in: Float, fval: ?*Float, pdf: ?*Float) Float {
    const maximum = cdf[nodes.len - 1];
    const u = u_in * maximum;
    const i = vm.findInterval(Float, cdf, u);
    const x0 = nodes[i];
    const x1 = nodes[i + 1];
    const f0 = f[i];
    const f1 = f[i + 1];
    const width = x1 - x0;
    const d0 = if (i > 0) width * (f1 - f[i - 1]) / (x1 - nodes[i - 1]) else (f1 - f0);
    const d1 = if (i + 2 < nodes.len) width * (f[i + 2] - f0) / (nodes[i + 2] - x0) else (f1 - f0);
    const u_scaled = (u - cdf[i]) / width;
    var fhat: Float = 0.0;
    const t = crSolveSegment(f0, f1, d0, d1, u_scaled, &fhat);
    if (fval) |fv| fv.* = fhat;
    if (pdf) |p| p.* = if (maximum > 0.0) (fhat / maximum) else 0.0;
    return x0 + width * t;
}

fn cr2dInterpRow(arr: []const Float, n2: usize, offset: i32, w: [4]Float, idx: usize) Float {
    var v: Float = 0.0;
    for (0..4) |i| {
        if (w[i] != 0.0) {
            const row: usize = @intCast(offset + @as(i32, @intCast(i)));
            v += arr[row * n2 + idx] * w[i];
        }
    }
    return v;
}

pub fn sampleCatmullRom2D(
    nodes1: []const Float,
    nodes2: []const Float,
    values: []const Float,
    cdf: []const Float,
    alpha: Float,
    u_in: Float,
    fval: ?*Float,
    pdf: ?*Float,
) Float {
    var offset: i32 = 0;
    var weights: [4]Float = undefined;
    if (!catmullRomWeights(nodes1, alpha, &offset, &weights)) {
        if (fval) |fv| fv.* = 0.0;
        if (pdf) |p| p.* = 0.0;
        return 0.0;
    }
    const n2 = nodes2.len;
    const maximum = cr2dInterpRow(cdf, n2, offset, weights, n2 - 1);
    const u = u_in * maximum;
    var size: isize = @as(isize, @intCast(n2)) - 2;
    var first: isize = 1;
    while (size > 0) {
        const half: usize = @as(usize, @intCast(size)) >> 1;
        const mid: usize = @as(usize, @intCast(first)) + half;
        if (cr2dInterpRow(cdf, n2, offset, weights, mid) <= u) {
            first = @as(isize, @intCast(mid)) + 1;
            size -= @as(isize, @intCast(half)) + 1;
        } else {
            size = @intCast(half);
        }
    }
    const idx: usize = @intCast(std.math.clamp(first - 1, 0, @as(isize, @intCast(n2)) - 2));
    const f0 = cr2dInterpRow(values, n2, offset, weights, idx);
    const f1 = cr2dInterpRow(values, n2, offset, weights, idx + 1);
    const x0 = nodes2[idx];
    const x1 = nodes2[idx + 1];
    const width = x1 - x0;
    const u_scaled = (u - cr2dInterpRow(cdf, n2, offset, weights, idx)) / width;
    const d0 = if (idx > 0) width * (f1 - cr2dInterpRow(values, n2, offset, weights, idx - 1)) / (x1 - nodes2[idx - 1]) else (f1 - f0);
    const d1 = if (idx + 2 < n2) width * (cr2dInterpRow(values, n2, offset, weights, idx + 2) - f0) / (nodes2[idx + 2] - x0) else (f1 - f0);
    var fhat: Float = 0.0;
    const t = crSolveSegment(f0, f1, d0, d1, u_scaled, &fhat);
    if (fval) |fv| fv.* = fhat;
    if (pdf) |p| p.* = if (maximum > 0.0) (fhat / maximum) else 0.0;
    return x0 + width * t;
}

// ============================================================================
// 5. PiecewiseConstant1D, PiecewiseConstant2D, AliasTable, PiecewiseLinear2D
// ============================================================================

const pc1d_lut_bins: usize = 128;

fn pc1dUseLut(n: usize) bool {
    return n >= 64 and n <= 65535;
}

pub const PiecewiseConstant1D = struct {
    func: []Float = &.{},
    cdf: []Float = &.{},
    cdf_lut: ?[]u16 = null,
    min_val: Float = 0,
    max_val: Float = 1,
    func_int: Float = 0,
    owns_buffers: bool = false,

    pub fn init(allocator: std.mem.Allocator, f: []const Float, min_val: Float, max_val: Float) !PiecewiseConstant1D {
        const n = f.len;
        const func = try allocator.alloc(Float, n);
        errdefer allocator.free(func);
        const cdf = try allocator.alloc(Float, n + 1);
        errdefer allocator.free(cdf);
        const lut: ?[]u16 = if (pc1dUseLut(n)) try allocator.alloc(u16, pc1d_lut_bins + 1) else null;
        var d = PiecewiseConstant1D{
            .func = func,
            .cdf = cdf,
            .cdf_lut = lut,
            .min_val = min_val,
            .max_val = max_val,
            .owns_buffers = true,
        };
        d.build(f);
        return d;
    }

    pub fn build(d: *PiecewiseConstant1D, f: []const Float) void {
        const n = f.len;
        for (0..n) |i| d.func[i] = m.cfFabs(f[i]);
        d.cdf[0] = 0.0;
        const span = d.max_val - d.min_val;
        const nf: Float = @floatFromInt(n);
        for (1..n + 1) |i| {
            d.cdf[i] = d.cdf[i - 1] + d.func[i - 1] * span / nf;
        }
        d.func_int = d.cdf[n];
        if (d.func_int == 0.0) {
            for (1..n + 1) |i| d.cdf[i] = @as(Float, @floatFromInt(i)) / nf;
        } else {
            for (1..n + 1) |i| d.cdf[i] /= d.func_int;
        }
        if (d.cdf_lut) |lut| {
            lut[0] = 0;
            const inv_bins: Float = 1.0 / @as(Float, @floatFromInt(pc1d_lut_bins));
            for (1..pc1d_lut_bins) |b| {
                lut[b] = @intCast(vm.findInterval(Float, d.cdf, @as(Float, @floatFromInt(b)) * inv_bins));
            }
            lut[pc1d_lut_bins] = @intCast(n - 1);
        }
    }

    pub fn deinit(d: *PiecewiseConstant1D, allocator: std.mem.Allocator) void {
        if (d.owns_buffers) {
            if (d.func.len > 0) allocator.free(d.func);
            if (d.cdf.len > 0) allocator.free(d.cdf);
            if (d.cdf_lut) |lut| allocator.free(lut);
        }
        d.* = .{};
    }

    pub fn sample(d: *const PiecewiseConstant1D, u: Float, out_pdf: ?*Float, out_offset: ?*usize) Float {
        const n = d.func.len;
        const o: usize = if (d.cdf_lut != null and u >= 0.0 and u < 1.0) blk: {
            const lut = d.cdf_lut.?;
            var b: usize = @intFromFloat(u * @as(Float, @floatFromInt(pc1d_lut_bins)));
            if (b >= pc1d_lut_bins) b = pc1d_lut_bins - 1;
            break :blk lastLeWindow(d.cdf[0..n], u, lut[b], lut[b + 1]);
        } else if (n >= 16)
            lastLeWindow(d.cdf[0..n], u, 0, n - 1)
        else
            vm.findInterval(Float, d.cdf, u);
        if (out_offset) |oo| oo.* = o;
        var du = u - d.cdf[o];
        const span = d.cdf[o + 1] - d.cdf[o];
        if (span > 0.0) du /= span;
        if (out_pdf) |p| p.* = if (d.func_int > 0.0) (d.func[o] / d.func_int) else 0.0;
        const t = (@as(Float, @floatFromInt(o)) + du) / @as(Float, @floatFromInt(n));
        return (1.0 - t) * d.min_val + t * d.max_val;
    }

    pub fn pdf(d: *const PiecewiseConstant1D, x: Float) Float {
        if (x < d.min_val or x > d.max_val or d.func_int == 0.0) return 0.0;
        const n = d.func.len;
        const idx_f = (x - d.min_val) / (d.max_val - d.min_val) * @as(Float, @floatFromInt(n));
        const o: usize = @intCast(std.math.clamp(@as(i64, @intFromFloat(idx_f)), 0, @as(i64, @intCast(n)) - 1));
        return d.func[o] / d.func_int;
    }

    pub fn invert(d: *const PiecewiseConstant1D, x: Float) ?Float {
        if (x < d.min_val or x > d.max_val) return null;
        const n = d.func.len;
        const c = (x - d.min_val) / (d.max_val - d.min_val) * @as(Float, @floatFromInt(n));
        const o: usize = @intCast(std.math.clamp(@as(i64, @intFromFloat(c)), 0, @as(i64, @intCast(n)) - 1));
        const delta = c - @as(Float, @floatFromInt(o));
        return types.flerp(delta, d.cdf[o], d.cdf[o + 1]);
    }
};

pub const PiecewiseConstant2D = struct {
    domain: Bounds2 = Bounds2.empty(),
    nu: usize = 0,
    nv: usize = 0,
    p_cond_v: []PiecewiseConstant1D = &.{},
    cond_cdf_buf: []Float = &.{},
    cond_func_buf: []Float = &.{},
    cond_lut_buf: []u16 = &.{},
    p_marginal: PiecewiseConstant1D = .{},

    pub fn init(allocator: std.mem.Allocator, data: []const Float, nu: usize, nv: usize, domain: Bounds2) !PiecewiseConstant2D {
        const rows = nv;
        const cols = nu;
        const lut_stride: usize = if (pc1dUseLut(cols)) pc1d_lut_bins + 1 else 0;
        const p_cond_v = try allocator.alloc(PiecewiseConstant1D, rows);
        errdefer allocator.free(p_cond_v);
        const cond_cdf = try allocator.alloc(Float, rows * (cols + 1));
        errdefer allocator.free(cond_cdf);
        const cond_func = try allocator.alloc(Float, rows * cols);
        errdefer allocator.free(cond_func);
        const cond_lut: []u16 = if (lut_stride > 0) try allocator.alloc(u16, rows * lut_stride) else &.{};
        errdefer if (lut_stride > 0) allocator.free(cond_lut);

        const marginal_func = try allocator.alloc(Float, rows);
        defer allocator.free(marginal_func);

        for (0..rows) |v| {
            var row = PiecewiseConstant1D{
                .func = cond_func[v * cols .. (v + 1) * cols],
                .cdf = cond_cdf[v * (cols + 1) .. (v + 1) * (cols + 1)],
                .cdf_lut = if (lut_stride > 0) cond_lut[v * lut_stride .. (v + 1) * lut_stride] else null,
                .min_val = domain.pmin.x,
                .max_val = domain.pmax.x,
                .owns_buffers = false,
            };
            row.build(data[v * cols .. (v + 1) * cols]);
            p_cond_v[v] = row;
            marginal_func[v] = row.func_int;
        }
        const p_marginal = try PiecewiseConstant1D.init(allocator, marginal_func, domain.pmin.y, domain.pmax.y);
        return .{
            .domain = domain,
            .nu = nu,
            .nv = nv,
            .p_cond_v = p_cond_v,
            .cond_cdf_buf = cond_cdf,
            .cond_func_buf = cond_func,
            .cond_lut_buf = cond_lut,
            .p_marginal = p_marginal,
        };
    }

    pub fn deinit(d: *PiecewiseConstant2D, allocator: std.mem.Allocator) void {
        if (d.p_cond_v.len > 0) allocator.free(d.p_cond_v);
        if (d.cond_cdf_buf.len > 0) allocator.free(d.cond_cdf_buf);
        if (d.cond_func_buf.len > 0) allocator.free(d.cond_func_buf);
        if (d.cond_lut_buf.len > 0) allocator.free(d.cond_lut_buf);
        d.p_marginal.deinit(allocator);
        d.* = .{};
    }

    pub fn sample(d: *const PiecewiseConstant2D, u: Vec2, out_pdf: ?*Float, out_offset: ?*Point2i) Vec2 {
        var pdf0: Float = 0;
        var pdf1: Float = 0;
        var iv: usize = 0;
        var iu: usize = 0;
        const d1 = d.p_marginal.sample(u.y, &pdf1, &iv);
        const d0 = d.p_cond_v[iv].sample(u.x, &pdf0, &iu);
        if (out_pdf) |p| p.* = pdf0 * pdf1;
        if (out_offset) |oo| oo.* = .{ .x = @intCast(iu), .y = @intCast(iv) };
        return .{ .x = d0, .y = d1 };
    }

    pub fn pdf(d: *const PiecewiseConstant2D, p: Vec2) Float {
        const pp = d.domain.offset(p);
        if (pp.x < 0.0 or pp.x > 1.0 or pp.y < 0.0 or pp.y > 1.0) return 0.0;
        if (d.p_marginal.func_int == 0.0) return 0.0;
        const iu: usize = @intCast(std.math.clamp(@as(i64, @intFromFloat(pp.x * @as(Float, @floatFromInt(d.nu)))), 0, @as(i64, @intCast(d.nu)) - 1));
        const iv: usize = @intCast(std.math.clamp(@as(i64, @intFromFloat(pp.y * @as(Float, @floatFromInt(d.nv)))), 0, @as(i64, @intCast(d.nv)) - 1));
        return d.p_cond_v[iv].func[iu] / d.p_marginal.func_int;
    }

    pub fn invert(d: *const PiecewiseConstant2D, p: Vec2) ?Vec2 {
        const uy = d.p_marginal.invert(p.y) orelse return null;
        const pp = d.domain.offset(p);
        const iv: usize = @intCast(std.math.clamp(@as(i64, @intFromFloat(pp.y * @as(Float, @floatFromInt(d.nv)))), 0, @as(i64, @intCast(d.nv)) - 1));
        const ux = d.p_cond_v[iv].invert(p.x) orelse return null;
        return .{ .x = ux, .y = uy };
    }
};

pub const AliasBin = struct {
    q: Float = 1.0,
    p: Float = 0.0,
    alias: i32 = -1,
};

pub const AliasTable = struct {
    bins: []AliasBin = &.{},

    pub fn init(allocator: std.mem.Allocator, weights: []const Float) !AliasTable {
        const n = weights.len;
        const bins = try allocator.alloc(AliasBin, n);
        @memset(bins, .{});
        if (n == 0) return .{ .bins = bins };

        var total: f64 = 0.0;
        for (weights) |w| total += @floatCast(w);
        const sum: Float = @floatCast(total);
        if (sum <= 0.0) {
            const nf: Float = @floatFromInt(n);
            for (bins) |*b| {
                b.p = 1.0 / nf;
                b.q = 1.0;
                b.alias = -1;
            }
            return .{ .bins = bins };
        }

        for (0..n) |i| bins[i].p = weights[i] / sum;

        const Outcome = struct { p_hat: Float, index: usize };
        const under = try allocator.alloc(Outcome, n);
        defer allocator.free(under);
        const over = try allocator.alloc(Outcome, n);
        defer allocator.free(over);
        var n_under: usize = 0;
        var n_over: usize = 0;

        const nf: Float = @floatFromInt(n);
        for (0..n) |i| {
            const p_hat = bins[i].p * nf;
            if (p_hat < 1.0) {
                under[n_under] = .{ .p_hat = p_hat, .index = i };
                n_under += 1;
            } else {
                over[n_over] = .{ .p_hat = p_hat, .index = i };
                n_over += 1;
            }
        }

        while (n_under > 0 and n_over > 0) {
            n_under -= 1;
            n_over -= 1;
            const un = under[n_under];
            const ov = over[n_over];
            bins[un.index].q = un.p_hat;
            bins[un.index].alias = @intCast(ov.index);
            const p_excess = un.p_hat + ov.p_hat - 1.0;
            if (p_excess < 1.0) {
                under[n_under] = .{ .p_hat = p_excess, .index = ov.index };
                n_under += 1;
            } else {
                over[n_over] = .{ .p_hat = p_excess, .index = ov.index };
                n_over += 1;
            }
        }
        while (n_over > 0) {
            n_over -= 1;
            bins[over[n_over].index].q = 1.0;
            bins[over[n_over].index].alias = -1;
        }
        while (n_under > 0) {
            n_under -= 1;
            bins[under[n_under].index].q = 1.0;
            bins[under[n_under].index].alias = -1;
        }
        return .{ .bins = bins };
    }

    pub fn deinit(t: *AliasTable, allocator: std.mem.Allocator) void {
        if (t.bins.len > 0) allocator.free(t.bins);
        t.bins = &.{};
    }

    pub inline fn pmf(t: *const AliasTable, idx: usize) Float {
        return if (idx < t.bins.len) t.bins[idx].p else 0.0;
    }

    pub fn sample(t: *const AliasTable, u: Float, out_pmf: ?*Float, out_u_remapped: ?*Float) usize {
        const n = t.bins.len;
        const scaled = u * @as(Float, @floatFromInt(n));
        const offset: usize = @min(@as(usize, @intFromFloat(scaled)), n - 1);
        const up = types.fmin(scaled - @as(Float, @floatFromInt(offset)), types.one_minus_eps);
        if (up < t.bins[offset].q) {
            if (out_pmf) |p| p.* = t.bins[offset].p;
            if (out_u_remapped) |ur| ur.* = types.fmin(up / t.bins[offset].q, types.one_minus_eps);
            return offset;
        } else {
            const alias: usize = if (t.bins[offset].alias < 0) offset else @intCast(t.bins[offset].alias);
            if (out_pmf) |p| p.* = t.bins[alias].p;
            if (out_u_remapped) |ur| {
                const denom = 1.0 - t.bins[offset].q;
                ur.* = if (denom > 0.0) types.fmin((up - t.bins[offset].q) / denom, types.one_minus_eps) else 0.0;
            }
            return alias;
        }
    }
};

// ============================================================================
// 6. Conditional PiecewiseLinear2D (dim = 0..3, for MeasuredBxDF RGL)
// ============================================================================

pub const PLSample = struct { p: Vec2, pdf: Float };
pub const PL2DAngles = struct { offset: u32, weights: [4]Float };

pub const PiecewiseLinear2D = struct {
    dim: i32 = 0,
    size_x: usize = 0,
    size_y: usize = 0,
    inv_patch_size: Vec2 = .{},
    param_size: [3]u32 = .{ 0, 0, 0 },
    param_strides: [3]u32 = .{ 0, 0, 0 },
    param_values: [3][]Float = .{ &.{}, &.{}, &.{} },
    data: []Float = &.{},
    marginal_cdf: []Float = &.{},
    conditional_cdf: []Float = &.{},

    // CPU v4 stores float tables even in double mode. Promote only after rounding.
    inline fn stored(x: Float) Float {
        return @as(f32, @floatCast(x));
    }

    pub fn init(
        allocator: std.mem.Allocator,
        data: []const Float,
        x_size: usize,
        y_size: usize,
        dim: i32,
        param_res: []const usize,
        param_values_in: []const []const Float,
        normalize: bool,
        build_cdf: bool,
    ) !PiecewiseLinear2D {
        var pl = PiecewiseLinear2D{
            .dim = dim,
            .size_x = x_size,
            .size_y = y_size,
            .inv_patch_size = Vec2.init(@floatFromInt(x_size - 1), @floatFromInt(y_size - 1)),
        };
        errdefer pl.deinit(allocator);

        var slices: u32 = 1;
        var i: i32 = dim - 1;
        while (i >= 0) : (i -= 1) {
            const ui: usize = @intCast(i);
            pl.param_size[ui] = @intCast(param_res[ui]);
            pl.param_values[ui] = try allocator.dupe(Float, param_values_in[ui][0..param_res[ui]]);
            for (pl.param_values[ui]) |*v| v.* = stored(v.*);
            pl.param_strides[ui] = if (param_res[ui] > 1) slices else 0;
            slices *= pl.param_size[ui];
        }

        const n_values = x_size * y_size;
        pl.data = try allocator.alloc(Float, @as(usize, slices) * n_values);

        if (build_cdf) {
            pl.marginal_cdf = try allocator.alloc(Float, @as(usize, slices) * y_size);
            pl.conditional_cdf = try allocator.alloc(Float, @as(usize, slices) * n_values);
            for (0..slices) |s| {
                const mcdf = pl.marginal_cdf[s * y_size .. (s + 1) * y_size];
                const ccdf = pl.conditional_cdf[s * n_values .. (s + 1) * n_values];
                const dout = pl.data[s * n_values .. (s + 1) * n_values];
                const din = data[s * n_values .. (s + 1) * n_values];
                for (0..y_size) |y| {
                    var sum: f64 = 0.0;
                    var idx = y * x_size;
                    ccdf[idx] = 0.0;
                    for (0..x_size - 1) |_| {
                        sum += 0.5 * (@as(f64, stored(din[idx])) + @as(f64, stored(din[idx + 1])));
                        ccdf[idx + 1] = @as(f32, @floatCast(sum));
                        idx += 1;
                    }
                }
                mcdf[0] = 0.0;
                var msum: f64 = 0.0;
                for (0..y_size - 1) |y| {
                    msum += 0.5 * (@as(f64, @floatCast(ccdf[(y + 1) * x_size - 1])) + @as(f64, @floatCast(ccdf[(y + 2) * x_size - 1])));
                    mcdf[y + 1] = @as(f32, @floatCast(msum));
                }
                const total: f32 = @floatCast(mcdf[y_size - 1]);
                if (!(total > 0) or !std.math.isFinite(total)) {
                    @memset(ccdf, 0);
                    @memset(mcdf, 0);
                    @memset(dout, 0);
                } else if (total <= 0x1p-128) {
                    // Only divide directly when the float reciprocal would overflow.
                    for (ccdf) |*v| v.* = @as(f32, @floatCast(v.*)) / total;
                    for (mcdf) |*v| v.* = @as(f32, @floatCast(v.*)) / total;
                    for (dout, din) |*v, x| v.* = @as(f32, @floatCast(x)) / total;
                } else {
                    const inv_norm: Float = @as(f32, 1.0) / total;
                    for (0..n_values) |k| ccdf[k] = stored(ccdf[k] * inv_norm);
                    for (0..y_size) |k| mcdf[k] = stored(mcdf[k] * inv_norm);
                    for (0..n_values) |k| dout[k] = stored(stored(din[k]) * inv_norm);
                }
            }
        } else {
            const hprod = pl.inv_patch_size.x * pl.inv_patch_size.y;
            for (0..slices) |s| {
                const dout = pl.data[s * n_values .. (s + 1) * n_values];
                const din = data[s * n_values .. (s + 1) * n_values];
                var norm: Float = stored(1.0 / hprod);
                if (normalize) {
                    var sum: f64 = 0.0;
                    for (0..y_size - 1) |y| {
                        var idx = y * x_size;
                        for (0..x_size - 1) |_| {
                            const avg = 0.25 * (@as(f32, @floatCast(din[idx])) + @as(f32, @floatCast(din[idx + 1])) +
                                @as(f32, @floatCast(din[idx + x_size])) + @as(f32, @floatCast(din[idx + x_size + 1])));
                            sum += @floatCast(avg);
                            idx += 1;
                        }
                    }
                    norm = if (sum > 0.0) @as(f32, @floatCast(1.0 / sum)) else 0.0;
                }
                for (0..n_values) |k| dout[k] = stored(stored(din[k]) * norm);
            }
        }
        return pl;
    }

    pub fn deinit(pl: *PiecewiseLinear2D, allocator: std.mem.Allocator) void {
        for (0..3) |i| {
            if (pl.param_values[i].len > 0) allocator.free(pl.param_values[i]);
        }
        if (pl.data.len > 0) allocator.free(pl.data);
        if (pl.marginal_cdf.len > 0) allocator.free(pl.marginal_cdf);
        if (pl.conditional_cdf.len > 0) allocator.free(pl.conditional_cdf);
        pl.* = .{};
    }

    inline fn lookup2(pl: *const PiecewiseLinear2D, arr: []const Float, base: usize, size: usize, w: []const Float) Float {
        const dp: usize = @as(usize, pl.param_strides[0]) * size;
        const dt: usize = @as(usize, pl.param_strides[1]) * size;
        if (dp == 0) return m.cfFma(arr[base], w[2], arr[base + dt] * w[3]);
        const a = m.cfFma(arr[base], w[0], arr[base + dp] * w[1]);
        const b = m.cfFma(arr[base + dt], w[0], arr[base + dt + dp] * w[1]);
        return m.cfFma(a, w[2], b * w[3]);
    }

    inline fn lookup(pl: *const PiecewiseLinear2D, arr: []const Float, idx0: usize, size: usize, w: []const Float, dim: i32) Float {
        if (dim == 0) return arr[idx0];
        if (dim == 1) return m.cfFma(arr[idx0], w[0], arr[idx0 + @as(usize, pl.param_strides[0]) * size] * w[1]);
        const a = pl.lookup2(arr, idx0, size, w);
        if (dim == 2) return a;
        const b = pl.lookup2(arr, idx0 + @as(usize, pl.param_strides[2]) * size, size, w);
        return m.cfFma(a, w[4], b * w[5]);
    }

    inline fn axisWeights(pl: *const PiecewiseLinear2D, d: usize, value: Float, w: *[2]Float) u32 {
        if (pl.param_size[d] <= 1) {
            w[0] = 1.0;
            w[1] = 0.0;
            return 0;
        }
        const v = pl.param_values[d];
        const idx = sortedInterval(v, value);
        const p0 = v[idx];
        const p1 = v[idx + 1];
        // All lookups subtract knots in renderer precision before rounding
        // the weight to the precision of the measured table.
        const width = p1 - p0;
        const t: f32 = if (width > 0) @floatCast(types.fclamp((value - p0) / width, 0.0, 1.0)) else 0;
        w[0] = 1.0 - t;
        w[1] = t;
        return pl.param_strides[d] * @as(u32, @intCast(idx));
    }

    fn paramWeights(pl: *const PiecewiseLinear2D, params: []const Float, pw: *[6]Float) u32 {
        var offset: u32 = 0;
        for (0..@intCast(pl.dim)) |d| {
            var w2: [2]Float = undefined;
            offset += pl.axisWeights(d, params[d], &w2);
            pw[2 * d] = w2[0];
            pw[2 * d + 1] = w2[1];
        }
        return offset;
    }

    pub fn angles(pl: *const PiecewiseLinear2D, phi: Float, theta: Float) PL2DAngles {
        var w0: [2]Float = undefined;
        var w1: [2]Float = undefined;
        const o0 = pl.axisWeights(0, phi, &w0);
        const o1 = pl.axisWeights(1, theta, &w1);
        return .{ .offset = o0 + o1, .weights = .{ w0[0], w0[1], w1[0], w1[1] } };
    }

    const Patch = struct { index: usize, wx: [2]Float, wy: [2]Float };

    inline fn getPatch(pl: *const PiecewiseLinear2D, pos: Vec2) Patch {
        const px = types.fclamp(pos.x * pl.inv_patch_size.x, 0.0, pl.inv_patch_size.x);
        const py = types.fclamp(pos.y * pl.inv_patch_size.y, 0.0, pl.inv_patch_size.y);
        const ox: usize = @min(@as(usize, @intFromFloat(px)), pl.size_x - 2);
        const oy: usize = @min(@as(usize, @intFromFloat(py)), pl.size_y - 2);
        const w1x = px - @as(Float, @floatFromInt(ox));
        const w1y = py - @as(Float, @floatFromInt(oy));
        return .{ .index = ox + oy * pl.size_x, .wx = .{ 1.0 - w1x, w1x }, .wy = .{ 1.0 - w1y, w1y } };
    }

    fn evalImpl(pl: *const PiecewiseLinear2D, pos: Vec2, dim: i32, slice_offset: u32, pw: []const Float) Float {
        const patch = pl.getPatch(pos);
        const slice_size = pl.size_x * pl.size_y;
        const index = patch.index + @as(usize, slice_offset) * slice_size;
        const v00 = pl.lookup(pl.data, index, slice_size, pw, dim);
        const v10 = pl.lookup(pl.data, index + 1, slice_size, pw, dim);
        const v01 = pl.lookup(pl.data, index + pl.size_x, slice_size, pw, dim);
        const v11 = pl.lookup(pl.data, index + pl.size_x + 1, slice_size, pw, dim);
        const hprod = pl.inv_patch_size.x * pl.inv_patch_size.y;
        const a = m.cfFma(patch.wx[0], v00, patch.wx[1] * v10);
        const b = m.cfFma(patch.wx[0], v01, patch.wx[1] * v11);
        const value = m.cfFma(patch.wy[0], a, patch.wy[1] * b) * hprod;
        // Only spectra use PiecewiseLinear2D<3, Float> in the CPU reference.
        return if (dim == 3) value else stored(value);
    }

    pub fn eval(pl: *const PiecewiseLinear2D, pos: Vec2, params: []const Float) Float {
        var pw: [6]Float = .{ 0, 0, 0, 0, 0, 0 };
        const off = pl.paramWeights(params, &pw);
        return pl.evalImpl(pos, pl.dim, off, &pw);
    }

    pub fn eval2(pl: *const PiecewiseLinear2D, pos: Vec2, ang: *const PL2DAngles) Float {
        return pl.evalImpl(pos, 2, ang.offset, &ang.weights);
    }

    // Recover the same cell weights that evaluation will use. A one-ULP
    // adjustment can still round back to the knot on multiplication.
    inline fn sampleCell(a: Float, b: Float, index: usize, n: Float, u: *Float) Float {
        const i: Float = @floatFromInt(index);
        const flat = a == b or m.cfFabs(a - b) < @as(Float, @as(f32, 1e-4)) * (a + b);
        const twice = 2.0 * u.*;
        const t = types.fclamp(
            if (flat) twice / (a + b) else (a - m.cfSafeSqrt(a * a - twice * (a - b))) / (a - b),
            if (a == 0) 1.0 - types.one_minus_eps else 0,
            if (i + 1 == n or b == 0) types.one_minus_eps else 1,
        );
        var p = (i + t) / n;
        for (0..2) |_| {
            const q = p * n;
            if (q > i + 1 or (q == i + 1 and t < 1)) {
                p = vm.nextFloatDown(p);
            } else if (q < i or (q == i and t > 0)) {
                p = vm.nextFloatUp(p);
            } else break;
        }
        u.* = p * n - i;
        return p;
    }

    const no_sample = PLSample{ .p = Vec2.init(0, 0), .pdf = 0 };

    fn sampleImpl(pl: *const PiecewiseLinear2D, u: Vec2, dim: i32, slice_offset: u32, pw: []const Float) PLSample {
        var sx = types.fclamp(u.x, 1.0 - types.one_minus_eps, types.one_minus_eps);
        var sy = types.fclamp(u.y, 1.0 - types.one_minus_eps, types.one_minus_eps);
        const m_off = @as(usize, slice_offset) * pl.size_y;
        // Rounding the stored CDF can put the target in an empty trailing cell.
        const marginal = stored(pl.lookup(pl.marginal_cdf, m_off + pl.size_y - 1, pl.size_y, pw, dim));
        sy = types.fmin(sy, marginal);

        var sz: isize = @as(isize, @intCast(pl.size_y)) - 2;
        var first: isize = 1;
        while (sz > 0) {
            const half: usize = @as(usize, @intCast(sz)) >> 1;
            const mid: usize = @as(usize, @intCast(first)) + half;
            const mv = stored(pl.lookup(pl.marginal_cdf, m_off + mid, pl.size_y, pw, dim));
            if (mv < sy) {
                first = @as(isize, @intCast(mid)) + 1;
                sz -= @as(isize, @intCast(half)) + 1;
            } else {
                sz = @intCast(half);
            }
        }
        const row: usize = @intCast(std.math.clamp(first - 1, 0, @as(isize, @intCast(pl.size_y)) - 2));
        sy -= stored(pl.lookup(pl.marginal_cdf, m_off + row, pl.size_y, pw, dim));

        const slice_size = pl.size_x * pl.size_y;
        var off = row * pl.size_x + @as(usize, slice_offset) * slice_size;
        const r0 = pl.lookup(pl.conditional_cdf, off + pl.size_x - 1, slice_size, pw, dim);
        const r1 = pl.lookup(pl.conditional_cdf, off + pl.size_x * 2 - 1, slice_size, pw, dim);
        if (!(r0 + r1 > 0)) return no_sample;
        const y = sampleCell(r0, r1, row, pl.inv_patch_size.y, &sy);
        sx *= (1.0 - sy) * r0 + sy * r1;
        // Match the float lookups and final float rounding used in the search.
        const conditional = stored((1.0 - sy) * stored(r0) + sy * stored(r1));
        sx = types.fmin(sx, conditional);

        sz = @as(isize, @intCast(pl.size_x)) - 2;
        first = 1;
        while (sz > 0) {
            const half: usize = @as(usize, @intCast(sz)) >> 1;
            const mid: usize = @as(usize, @intCast(first)) + half;
            const v0 = stored(pl.lookup(pl.conditional_cdf, off + mid, slice_size, pw, dim));
            const v1 = stored(pl.lookup(pl.conditional_cdf, off + pl.size_x + mid, slice_size, pw, dim));
            if (stored((1.0 - sy) * v0 + sy * v1) < sx) {
                first = @as(isize, @intCast(mid)) + 1;
                sz -= @as(isize, @intCast(half)) + 1;
            } else {
                sz = @intCast(half);
            }
        }
        const col: usize = @intCast(std.math.clamp(first - 1, 0, @as(isize, @intCast(pl.size_x)) - 2));
        {
            const v0 = stored(pl.lookup(pl.conditional_cdf, off + col, slice_size, pw, dim));
            const v1 = stored(pl.lookup(pl.conditional_cdf, off + pl.size_x + col, slice_size, pw, dim));
            sx -= stored((1.0 - sy) * v0 + sy * v1);
        }
        off += col;
        const v00 = pl.lookup(pl.data, off, slice_size, pw, dim);
        const v10 = pl.lookup(pl.data, off + 1, slice_size, pw, dim);
        const v01 = pl.lookup(pl.data, off + pl.size_x, slice_size, pw, dim);
        const v11 = pl.lookup(pl.data, off + pl.size_x + 1, slice_size, pw, dim);
        const c0 = m.cfFma(1.0 - sy, v00, sy * v01);
        const c1 = m.cfFma(1.0 - sy, v10, sy * v11);
        if (!(c0 + c1 > 0)) return no_sample;
        const x = sampleCell(c0, c1, col, pl.inv_patch_size.x, &sx);
        const hprod = pl.inv_patch_size.x * pl.inv_patch_size.y;
        return .{ .p = Vec2.init(x, y), .pdf = m.cfFma(1.0 - sx, c0, sx * c1) * hprod };
    }

    pub fn sample(pl: *const PiecewiseLinear2D, u: Vec2, params: []const Float) PLSample {
        var pw: [6]Float = .{ 0, 0, 0, 0, 0, 0 };
        const off = pl.paramWeights(params, &pw);
        return pl.sampleImpl(u, pl.dim, off, &pw);
    }

    pub fn sample2(pl: *const PiecewiseLinear2D, u: Vec2, ang: *const PL2DAngles) PLSample {
        return pl.sampleImpl(u, 2, ang.offset, &ang.weights);
    }

    fn invertImpl(pl: *const PiecewiseLinear2D, s_in: Vec2, dim: i32, slice_offset: u32, pw: []const Float) PLSample {
        var sx = types.fclamp(s_in.x * pl.inv_patch_size.x, 0.0, pl.inv_patch_size.x);
        var sy = types.fclamp(s_in.y * pl.inv_patch_size.y, 0.0, pl.inv_patch_size.y);
        const px: usize = @min(@as(usize, @intFromFloat(sx)), pl.size_x - 2);
        const py: usize = @min(@as(usize, @intFromFloat(sy)), pl.size_y - 2);
        sx -= @floatFromInt(px);
        sy -= @floatFromInt(py);
        const slice_size = pl.size_x * pl.size_y;
        const off = px + py * pl.size_x + @as(usize, slice_offset) * slice_size;

        const v00 = pl.lookup(pl.data, off, slice_size, pw, dim);
        const v10 = pl.lookup(pl.data, off + 1, slice_size, pw, dim);
        const v01 = pl.lookup(pl.data, off + pl.size_x, slice_size, pw, dim);
        const v11 = pl.lookup(pl.data, off + pl.size_x + 1, slice_size, pw, dim);
        const w0x = 1.0 - sx;
        const w0y = 1.0 - sy;
        const c0 = m.cfFma(w0y, v00, sy * v01);
        const c1 = m.cfFma(w0y, v10, sy * v11);
        const pdf_val = m.cfFma(w0x, c0, sx * c1);

        sx *= c0 + 0.5 * sx * (c1 - c0);
        const v0 = pl.lookup(pl.conditional_cdf, off, slice_size, pw, dim);
        const v1 = pl.lookup(pl.conditional_cdf, off + pl.size_x, slice_size, pw, dim);
        sx += (1.0 - sy) * v0 + sy * v1;

        const row_off = py * pl.size_x + @as(usize, slice_offset) * slice_size;
        const r0 = pl.lookup(pl.conditional_cdf, row_off + pl.size_x - 1, slice_size, pw, dim);
        const r1 = pl.lookup(pl.conditional_cdf, row_off + pl.size_x * 2 - 1, slice_size, pw, dim);
        const rinterp = (1.0 - sy) * r0 + sy * r1;
        if (!(rinterp > 0)) return no_sample;
        sx /= rinterp;

        sy *= r0 + 0.5 * sy * (r1 - r0);
        const m_off = py + @as(usize, slice_offset) * pl.size_y;
        sy += pl.lookup(pl.marginal_cdf, m_off, pl.size_y, pw, dim);
        const hprod = pl.inv_patch_size.x * pl.inv_patch_size.y;
        return .{ .p = Vec2.init(sx, sy), .pdf = pdf_val * hprod };
    }

    pub fn invert(pl: *const PiecewiseLinear2D, s_in: Vec2, params: []const Float) PLSample {
        var pw: [6]Float = .{ 0, 0, 0, 0, 0, 0 };
        const off = pl.paramWeights(params, &pw);
        return pl.invertImpl(s_in, pl.dim, off, &pw);
    }

    pub fn invert2(pl: *const PiecewiseLinear2D, s_in: Vec2, ang: *const PL2DAngles) PLSample {
        return pl.invertImpl(s_in, 2, ang.offset, &ang.weights);
    }

    inline fn corners4(arr: []const Float, idx: usize, width: usize) Float4 {
        return .{ arr[idx], arr[idx + 1], arr[idx + width], arr[idx + width + 1] };
    }

    inline fn blend4(a: Float4, b: Float4, w0: Float, w1: Float) Float4 {
        return @mulAdd(Float4, a, @splat(w0), b * @as(Float4, @splat(w1)));
    }

    inline fn angleCorners(arr: []const Float, idx: usize, width: usize, dp: usize, dt: usize, w: [4]Float) Float4 {
        var a = corners4(arr, idx, width);
        var b = corners4(arr, idx + dt, width);
        if (dp != 0) {
            a = blend4(a, corners4(arr, idx + dp, width), w[0], w[1]);
            b = blend4(b, corners4(arr, idx + dt + dp, width), w[0], w[1]);
        }
        return blend4(a, b, w[2], w[3]);
    }

    pub fn evalSpectra(pl: *const PiecewiseLinear2D, pos: Vec2, ang: *const PL2DAngles, lambda: Float4) Float4 {
        const patch = pl.getPatch(pos);
        const slice_size = pl.size_x * pl.size_y;
        const dp: usize = @as(usize, pl.param_strides[0]) * slice_size;
        const dt: usize = @as(usize, pl.param_strides[1]) * slice_size;
        const dl: usize = @as(usize, pl.param_strides[2]) * slice_size;
        const base = patch.index + @as(usize, ang.offset) * @as(usize, pl.param_size[2]) * slice_size;
        var corners: [4]Float4 = undefined;
        inline for (0..4) |i| {
            var w: [2]Float = undefined;
            const p_off = base + @as(usize, pl.axisWeights(2, lambda[i], &w)) * slice_size;
            const a = angleCorners(pl.data, p_off, pl.size_x, dp, dt, ang.weights);
            const b = angleCorners(pl.data, p_off + dl, pl.size_x, dp, dt, ang.weights);
            corners[i] = blend4(a, b, w[0], w[1]);
        }
        var v: [4]Float4 = undefined;
        inline for (0..4) |k| v[k] = .{ corners[0][k], corners[1][k], corners[2][k], corners[3][k] };
        const a = blend4(v[0], v[1], patch.wx[0], patch.wx[1]);
        const b = blend4(v[2], v[3], patch.wx[0], patch.wx[1]);
        const result = blend4(a, b, patch.wy[0], patch.wy[1]) * @as(Float4, @splat(pl.inv_patch_size.x * pl.inv_patch_size.y));
        return result;
    }
};

// ============================================================================
// 7. Low-Discrepancy Primitives & Unified Sampler
// ============================================================================

pub const RandomizeStrategy = enum(u8) {
    none = 0,
    permute_digits = 1,
    fast_owen = 2,
    owen = 3,
};

pub const SamplerKind = enum(u8) {
    zsobol = 0,
    independent = 1,
    halton = 2,
    sobol = 3,
    padded_sobol = 4,
    pmj02bn = 5,
    stratified = 6,
};

// ZSobol stores the sample index in the low floor(log2(spp)) bits.
// IndependentSampler keeps the requested count even in quick renders.
pub inline fn sampleCount(kind: SamplerKind, requested: i32, quick: bool) i32 {
    if (requested <= 1 or (quick and kind != .independent)) return 1;
    if (kind == .zsobol) return @as(i32, 1) << @intCast(vm.log2Int(@intCast(requested)));
    return requested;
}

pub const max_halton_resolution: i32 = 128;
pub const prime_table_size: usize = 1000;
pub const sobol_dimensions: usize = 1024;
pub const sobol_matrix_size: usize = 52;
pub const pmj02bn_sets: usize = 5;
pub const pmj02bn_samples: usize = 65536;
pub const bluenoise_res: i32 = 128;
pub const bluenoise_count: i32 = 48;

inline fn mulHi64(a: u64, b: u64) u64 {
    return @truncate((@as(u128, a) * @as(u128, b)) >> 64);
}

pub fn radicalInverse(base_index: usize, a_in: u64) Float {
    var a = a_in;
    if (base_index == 0) {
        const limit: u64 = (~@as(u64, 0)) / 2 - 2;
        var inv_base_m: Float = 1.0;
        var rev: u64 = 0;
        while (a != 0 and rev < limit) {
            rev = (rev << 1) | (a & 1);
            inv_base_m *= 0.5;
            a >>= 1;
        }
        return types.fmin(@as(Float, @floatFromInt(rev)) * inv_base_m, types.one_minus_eps);
    }
    if (base_index == 1 and (a >> 63) == 0) {
        const limit: u64 = (~@as(u64, 0)) / 3 - 3;
        const inv_base: Float = 1.0 / 3.0;
        var inv_base_m: Float = 1.0;
        var rev: u64 = 0;
        while (a != 0 and rev < limit) {
            const next = mulHi64(a, 0xaaaaaaaaaaaaaaab) >> 1;
            const digit = a - next * 3;
            rev = rev * 3 + digit;
            inv_base_m *= inv_base;
            a = next;
        }
        return types.fmin(@as(Float, @floatFromInt(rev)) * inv_base_m, types.one_minus_eps);
    }
    const base: u64 = @intCast(primes_data.primes[base_index]);
    const limit: u64 = (~@as(u64, 0)) / base - base;
    const inv_base: Float = 1.0 / @as(Float, @floatFromInt(base));
    var inv_base_m: Float = 1.0;
    var rev: u64 = 0;
    while (a != 0 and rev < limit) {
        const next = a / base;
        const digit = a - next * base;
        rev = rev * base + digit;
        inv_base_m *= inv_base;
        a = next;
    }
    return types.fmin(@as(Float, @floatFromInt(rev)) * inv_base_m, types.one_minus_eps);
}

pub fn inverseRadicalInverse(inverse_in: u64, base: u64, n_digits: i32) u64 {
    var inverse = inverse_in;
    var index: u64 = 0;
    var i: i32 = 0;
    while (i < n_digits) : (i += 1) {
        const digit = inverse % base;
        inverse /= base;
        index = index * base + digit;
    }
    return index;
}

pub fn owenScrambledRadicalInverse(base_index: usize, a_in: u64, hash: u32) Float {
    var a = a_in;
    const base: u64 = @intCast(primes_data.primes[base_index]);
    const limit: u64 = (~@as(u64, 0)) / base - base;
    const inv_base: Float = 1.0 / @as(Float, @floatFromInt(base));
    var inv_base_m: Float = 1.0;
    var rev: u64 = 0;
    while (1.0 - inv_base_m < 1.0 and rev < limit) {
        const next = a / base;
        var digit: u32 = @intCast(a - next * base);
        const digit_hash: u32 = @truncate(vm.mixBits(@as(u64, hash) ^ rev));
        digit = @intCast(vm.permutationElement(digit, @intCast(base), digit_hash));
        rev = rev * base + digit;
        inv_base_m *= inv_base;
        a = next;
    }
    return types.fmin(inv_base_m * @as(Float, @floatFromInt(rev)), types.one_minus_eps);
}

inline fn fastOwenFromReversed(v_in: u32, seed: u32) u32 {
    var v = v_in;
    v ^= v *% 0x3d20adea;
    v +%= seed;
    v *%= (seed >> 16) | 1;
    v ^= v *% 0x05526c56;
    v ^= v *% 0x53a22864;
    return vm.reverseBits32(v);
}

pub fn fastOwenScramble(v: u32, seed: u32) u32 {
    return fastOwenFromReversed(vm.reverseBits32(v), seed);
}

pub fn owenScramble(v_in: u32, seed: u32) u32 {
    var v = v_in;
    if ((seed & 1) != 0) v ^= (@as(u32, 1) << 31);
    var b: u5 = 1;
    while (b < 32) : (b += 1) {
        const sh: u5 = @intCast(32 - @as(u6, b));
        const mask: u32 = (~@as(u32, 0)) << sh;
        const h: u32 = @truncate(vm.mixBits(@as(u64, v & mask) ^ @as(u64, seed)));
        if ((h & (@as(u32, 1) << b)) != 0) {
            v ^= (@as(u32, 1) << @as(u5, @intCast(31 - @as(u6, b))));
        }
        if (b == 31) break;
    }
    return v;
}

inline fn sobolDim1Reversed(a: u64) u32 {
    var u: u32 = @as(u32, @truncate(a)) ^ @as(u32, @truncate(a >> 32));
    u ^= (u >> 1) & 0x55555555;
    u ^= (u >> 2) & 0x33333333;
    u ^= (u >> 4) & 0x0f0f0f0f;
    u ^= (u >> 8) & 0x00ff00ff;
    u ^= (u >> 16);
    return u;
}

inline fn sobolRandomizeToFloat(v_in: u32, strategy: RandomizeStrategy, hash: u32) Float {
    const v: u32 = switch (strategy) {
        .none => v_in,
        .permute_digits => v_in ^ hash,
        .fast_owen => fastOwenScramble(v_in, hash),
        .owen => owenScramble(v_in, hash),
    };
    return types.fmin(@as(Float, @floatFromInt(v)) * 0x1p-32, types.one_minus_eps);
}

pub fn sobolSample(a: i64, dimension: usize, strategy: RandomizeStrategy, hash: u32) Float {
    var v: u32 = 0;
    var ua: u64 = @bitCast(a);
    if (dimension == 0) {
        v = vm.reverseBits32(@truncate(ua));
    } else if (dimension == 1) {
        v = vm.reverseBits32(sobolDim1Reversed(ua));
    } else {
        ua &= (@as(u64, 1) << sobol_matrix_size) - 1;
        const m32 = luts.sobolMatrices32();
        const mat = m32[dimension * sobol_matrix_size ..];
        while (ua != 0) {
            v ^= mat[@ctz(ua)];
            ua &= ua - 1;
        }
    }
    return sobolRandomizeToFloat(v, strategy, hash);
}

pub fn sobolIntervalToIndex(log2_scale: u32, frame: u64, p: Point2i) u64 {
    if (log2_scale == 0) return frame;
    const m2: u6 = @intCast(log2_scale << 1);
    var index: u64 = frame << m2;
    const mask52: u64 = (@as(u64, 1) << 52) - 1;
    const vdc_all = luts.vdcSobolMatrices();
    const vdc_m = vdc_all[(log2_scale - 1) * 52 ..];
    var delta: u64 = 0;
    var f = frame & mask52;
    while (f != 0) {
        delta ^= vdc_m[@ctz(f)];
        f &= f - 1;
    }
    const vdc_inv_all = luts.vdcSobolMatricesInv();
    const vdc_inv = vdc_inv_all[(log2_scale - 1) * 52 ..];
    const px: u32 = @bitCast(p.x);
    const py: u32 = @bitCast(p.y);
    var b = (((@as(u64, px) << @as(u6, @intCast(log2_scale))) | @as(u64, py)) ^ delta) & mask52;
    while (b != 0) {
        index ^= vdc_inv[@ctz(b)];
        b &= b - 1;
    }
    return index;
}

pub fn getPmj02bnSample(set_index: i32, sample_index: i32) Vec2 {
    const s: usize = @intCast(vm.modI32(set_index, @intCast(pmj02bn_sets)));
    const i: usize = @intCast(vm.modI32(sample_index, @intCast(pmj02bn_samples)));
    const off = (s * pmj02bn_samples + i) * 2;
    const tbl = luts.pmj02Samples();
    return .{
        .x = @floatCast(@as(f64, @floatFromInt(tbl[off])) * 0x1p-32),
        .y = @floatCast(@as(f64, @floatFromInt(tbl[off + 1])) * 0x1p-32),
    };
}

pub fn blueNoise(texture_index: i32, p: Point2i) Float {
    const t: usize = @intCast(vm.modI32(texture_index, bluenoise_count));
    const x: usize = @intCast(vm.modI32(p.x, bluenoise_res));
    const y: usize = @intCast(vm.modI32(p.y, bluenoise_res));
    const idx = (t * @as(usize, bluenoise_res) + x) * @as(usize, bluenoise_res) + y;
    // BlueNoise() returns a binary32 value even in v4 double builds.
    return @as(f32, @floatFromInt(luts.bluenoiseTextures()[idx])) / 65535.0;
}

// ============================================================================
// Halton Digit Permutations & Transposed 8-Wide SIMD Sobol Cache
// ============================================================================

pub const DigitPermTable = struct {
    seed: i32 = 0,
    offsets: [prime_table_size]i32 = undefined,
    n_digits: [prime_table_size]i32 = undefined,
    div_mult: [prime_table_size]u64 = undefined,
    div_shift: [prime_table_size]u8 = undefined,
    tail_safe: [prime_table_size]bool = undefined,
    inv_base_n: [prime_table_size]Float = undefined,
    tail_offsets: [prime_table_size]i32 = undefined,
    perms: []u16 = &.{},
    base_pow_rem: []u64 = &.{},
    zero_tail: []u64 = &.{},

    pub fn build(allocator: std.mem.Allocator, seed: i32) !DigitPermTable {
        var tbl = DigitPermTable{ .seed = seed };
        var total_perms: usize = 0;
        var total_tail: usize = 0;
        for (0..prime_table_size) |p| {
            const base: u32 = @intCast(primes_data.primes[p]);
            var nd: i32 = 0;
            const inv_base: Float = 1.0 / @as(Float, @floatFromInt(base));
            var inv_base_m: Float = 1.0;
            while (1.0 - @as(Float, @floatFromInt(base - 1)) * inv_base_m < 1.0) {
                nd += 1;
                inv_base_m *= inv_base;
            }
            tbl.offsets[p] = @intCast(total_perms);
            tbl.n_digits[p] = nd;
            tbl.inv_base_n[p] = inv_base_m;
            total_perms += @as(usize, @intCast(nd)) * @as(usize, base);

            const shift: u8 = @intCast(vm.log2Int(base));
            tbl.div_shift[p] = shift;
            if ((base & (base - 1)) == 0) {
                tbl.div_mult[p] = 0;
            } else {
                var rem: u64 = @as(u64, 1) << @intCast(shift);
                var q: u64 = 0;
                var bit: i32 = 63;
                while (bit >= 0) : (bit -= 1) {
                    const ub: u6 = @intCast(bit);
                    rem = (rem << 1) | ((@as(u64, base - 1) >> ub) & 1);
                    if (rem >= base) {
                        rem -= base;
                        q |= @as(u64, 1) << ub;
                    }
                }
                tbl.div_mult[p] = q;
            }

            const limit: u64 = (~@as(u64, 0)) / @as(u64, base) - @as(u64, base);
            var safe = true;
            var max_before_last: u64 = 1;
            var i: i32 = 0;
            while (i < nd - 1) : (i += 1) {
                if (max_before_last > limit / @as(u64, base)) {
                    safe = false;
                    break;
                }
                max_before_last *= @as(u64, base);
            }
            if (safe and max_before_last > limit) safe = false;
            tbl.tail_safe[p] = safe;
            tbl.tail_offsets[p] = if (safe) @intCast(total_tail) else -1;
            if (safe) total_tail += @as(usize, @intCast(nd)) + 1;
        }

        tbl.perms = try allocator.alloc(u16, total_perms);
        errdefer allocator.free(tbl.perms);
        tbl.base_pow_rem = try allocator.alloc(u64, total_tail);
        errdefer allocator.free(tbl.base_pow_rem);
        tbl.zero_tail = try allocator.alloc(u64, total_tail);

        for (0..prime_table_size) |p| {
            const base: usize = @intCast(primes_data.primes[p]);
            const nd: usize = @intCast(tbl.n_digits[p]);
            const dst = tbl.perms[@intCast(tbl.offsets[p])..];
            for (0..nd) |d| {
                const dseed = vm.hashI32_3(@intCast(base), @intCast(d), seed);
                for (0..base) |v| {
                    dst[d * base + v] = @intCast(vm.permutationElement(@intCast(v), @intCast(base), @truncate(dseed)));
                }
            }
            if (tbl.tail_safe[p]) {
                const toff: usize = @intCast(tbl.tail_offsets[p]);
                const bpr = tbl.base_pow_rem[toff..];
                const zt = tbl.zero_tail[toff..];
                bpr[nd] = 1;
                zt[nd] = 0;
                var k: isize = @as(isize, @intCast(nd)) - 1;
                while (k >= 0) : (k -= 1) {
                    const uk: usize = @intCast(k);
                    bpr[uk] = bpr[uk + 1] * @as(u64, base);
                    zt[uk] = @as(u64, dst[uk * base]) * bpr[uk + 1] + zt[uk + 1];
                }
            }
        }
        return tbl;
    }

    pub fn deinit(tbl: *DigitPermTable, allocator: std.mem.Allocator) void {
        if (tbl.perms.len > 0) allocator.free(tbl.perms);
        if (tbl.base_pow_rem.len > 0) allocator.free(tbl.base_pow_rem);
        if (tbl.zero_tail.len > 0) allocator.free(tbl.zero_tail);
        tbl.* = .{};
    }
};

var g_halton_lock: thread.SpinLock = .{};
var g_halton_seed0: DigitPermTable = .{};
var g_halton_seed0_ready: std.atomic.Value(u32) = .init(0);

var g_sobol_rev: [sobol_dimensions / 8][sobol_matrix_size]types.u32x8 = undefined;
var g_sobol_seed0: [sobol_dimensions / 8]types.u32x8 = undefined;
var g_sobol_rev_state: std.atomic.Value(u32) = .init(0);
var g_dim_hash_seed0: [1024]u64 = undefined;
var g_dim_hash_state: std.atomic.Value(u32) = .init(0);

fn ensureSobolRevTable() void {
    if (g_sobol_rev_state.load(.acquire) == 2) return;
    if (g_sobol_rev_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        const m32 = luts.sobolMatrices32();
        for (0..sobol_dimensions / 8) |blk| {
            var s8: types.u32x8 = @splat(0);
            inline for (0..8) |lane| {
                const d = blk * 8 + lane;
                s8[lane] = @truncate(vm.hashI32_2(@intCast(d), 0));
            }
            g_sobol_seed0[blk] = s8;
            for (0..sobol_matrix_size) |b| {
                var r8: types.u32x8 = @splat(0);
                inline for (0..8) |lane| {
                    const d = blk * 8 + lane;
                    r8[lane] = vm.reverseBits32(m32[d * sobol_matrix_size + b]);
                }
                g_sobol_rev[blk][b] = r8;
            }
        }
        g_sobol_rev_state.store(2, .release);
    } else {
        while (g_sobol_rev_state.load(.acquire) != 2) std.atomic.spinLoopHint();
    }
}

fn ensureDimHashSeed0() void {
    if (g_dim_hash_state.load(.acquire) == 2) return;
    if (g_dim_hash_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        for (0..1024) |d| g_dim_hash_seed0[d] = vm.hashI32_2(@intCast(d), 0);
        g_dim_hash_state.store(2, .release);
    } else {
        while (g_dim_hash_state.load(.acquire) != 2) std.atomic.spinLoopHint();
    }
}

inline fn samplerDimHash(dim: i32, seed: i32) u64 {
    if (seed == 0 and dim >= 0 and dim < 1024) return g_dim_hash_seed0[@intCast(dim)];
    return vm.hashI32_2(dim, seed);
}

inline fn haltonScrambledRadicalInverse(base_index: usize, a_in: u64, tbl: *const DigitPermTable) Float {
    var a = a_in;
    const base: u64 = @intCast(primes_data.primes[base_index]);
    const perms = tbl.perms[@intCast(tbl.offsets[base_index])..];
    const n_digits: usize = @intCast(tbl.n_digits[base_index]);

    if (tbl.tail_safe[base_index] and (a >> 63) == 0) {
        const toff: usize = @intCast(tbl.tail_offsets[base_index]);
        const bpr = tbl.base_pow_rem[toff..];
        const zt = tbl.zero_tail[toff..];
        const inv_base_n = tbl.inv_base_n[base_index];
        if (a == 0) return types.fmin(inv_base_n * @as(Float, @floatFromInt(zt[0])), types.one_minus_eps);
        var rev: u64 = 0;
        var digit_idx: usize = 0;
        const mult = tbl.div_mult[base_index];
        const shift: u6 = @intCast(tbl.div_shift[base_index]);
        if (mult == 0) {
            const mask = (@as(u64, 1) << shift) - 1;
            while (a != 0 and digit_idx < n_digits) {
                const dv: usize = @intCast(a & mask);
                rev = (rev << shift) + @as(u64, perms[digit_idx * @as(usize, @intCast(base)) + dv]);
                a >>= shift;
                digit_idx += 1;
            }
        } else {
            while (a != 0 and digit_idx < n_digits) {
                const next = mulHi64(a, mult) >> shift;
                const dv: usize = @intCast(a - next * base);
                rev = rev * base + @as(u64, perms[digit_idx * @as(usize, @intCast(base)) + dv]);
                a = next;
                digit_idx += 1;
            }
        }
        if (digit_idx < n_digits) rev = rev * bpr[digit_idx] + zt[digit_idx];
        return types.fmin(inv_base_n * @as(Float, @floatFromInt(rev)), types.one_minus_eps);
    }

    const limit: u64 = (~@as(u64, 0)) / base - base;
    const inv_base: Float = 1.0 / @as(Float, @floatFromInt(base));
    var inv_base_m: Float = 1.0;
    var rev: u64 = 0;
    var digit_idx: usize = 0;
    while (1.0 - @as(Float, @floatFromInt(base - 1)) * inv_base_m < 1.0 and rev < limit and digit_idx < n_digits) {
        const next = a / base;
        const dv: usize = @intCast(a - next * base);
        rev = rev * base + @as(u64, perms[digit_idx * @as(usize, @intCast(base)) + dv]);
        inv_base_m *= inv_base;
        digit_idx += 1;
        a = next;
    }
    return types.fmin(inv_base_m * @as(Float, @floatFromInt(rev)), types.one_minus_eps);
}

fn extendedGcd(a: u64, b: u64) struct { x: i64, y: i64 } {
    if (b == 0) return .{ .x = 1, .y = 0 };
    const d: i64 = @intCast(a / b);
    const sub = extendedGcd(b, a % b);
    return .{ .x = sub.y, .y = sub.x - d * sub.y };
}

fn multiplicativeInverse(a: i64, n: i64) i32 {
    const g = extendedGcd(@intCast(a), @intCast(n));
    return @intCast(vm.modI64(g.x, n));
}

pub const Sampler = struct {
    kind: SamplerKind = .zsobol,
    randomize: RandomizeStrategy = .fast_owen,
    spp: i32 = 1,
    seed: i32 = 0,
    full_res: Point2i = .{ .x = 1, .y = 1 },

    pixel: Point2i = .{},
    sample_index: i32 = 0,
    dimension: i32 = 0,
    rng: PbrtRNG = PbrtRNG.default(),

    base_scales: Point2i = .{},
    base_exponents: Point2i = .{},
    mult_inverse: [2]i32 = .{ 0, 0 },
    halton_index: i64 = 0,
    digit_perms: ?*const DigitPermTable = null,
    owns_digit_perms: bool = false,

    sobol_scale: i32 = 1,
    sobol_log2_scale: i32 = 0,
    sobol_index: i64 = -1,
    sobol_n_bits: usize = 0,
    sobol_block: i32 = -1,
    sobol_values: [8]u32 = @splat(0),
    sobol_bits: [sobol_matrix_size]u8 = @splat(0),
    zsobol_log2_spp: i32 = 0,
    zsobol_pixel_digits: i32 = 0,
    zsobol_morton: u64 = 0,

    cached_pixel: Point2i = .{ .x = std.math.minInt(i32), .y = std.math.minInt(i32) },
    cached_pixel_meta: u64 = 0,

    zsobol_prefix_key: u64 = 0,
    zsobol_valid: u64 = 0,
    zsobol_prefix: [64]u64 = @splat(0),

    strat_x: i32 = 1,
    strat_y: i32 = 1,
    strat_jitter: bool = true,

    pmj_tile_size: i32 = 1,
    pmj_pixel_samples: []Vec2 = &.{},
    owns_pmj_samples: bool = false,

    pub fn init(allocator: std.mem.Allocator, kind: SamplerKind, spp_in: i32, full_res_in: Point2i, randomize: RandomizeStrategy, seed: i32) !Sampler {
        var s = Sampler{
            .kind = kind,
            .randomize = randomize,
            .spp = sampleCount(kind, spp_in, false),
            .seed = seed,
            .full_res = .{ .x = @max(@as(i32, 1), full_res_in.x), .y = @max(@as(i32, 1), full_res_in.y) },
        };
        if (kind == .halton) {
            for (0..2) |i| {
                const base: i32 = if (i == 0) 2 else 3;
                const res_i = if (i == 0) s.full_res.x else s.full_res.y;
                const limit = @min(res_i, max_halton_resolution);
                var sc: i32 = 1;
                var ex: i32 = 0;
                while (sc < limit) {
                    sc *= base;
                    ex += 1;
                }
                if (i == 0) {
                    s.base_scales.x = sc;
                    s.base_exponents.x = ex;
                } else {
                    s.base_scales.y = sc;
                    s.base_exponents.y = ex;
                }
            }
            s.mult_inverse[0] = multiplicativeInverse(s.base_scales.y, s.base_scales.x);
            s.mult_inverse[1] = multiplicativeInverse(s.base_scales.x, s.base_scales.y);

            if (randomize == .permute_digits) {
                if (seed == 0) {
                    if (g_halton_seed0_ready.load(.acquire) == 0) {
                        g_halton_lock.lock();
                        defer g_halton_lock.unlock();
                        if (g_halton_seed0_ready.load(.monotonic) == 0) {
                            // Use page_allocator for process-lifetime global seed-0 table so tests don't flag leaks.
                            g_halton_seed0 = try DigitPermTable.build(std.heap.page_allocator, 0);
                            g_halton_seed0_ready.store(1, .release);
                        }
                    }
                    s.digit_perms = &g_halton_seed0;
                    s.owns_digit_perms = false;
                } else {
                    const tbl = try allocator.create(DigitPermTable);
                    errdefer allocator.destroy(tbl);
                    tbl.* = try DigitPermTable.build(allocator, seed);
                    s.digit_perms = tbl;
                    s.owns_digit_perms = true;
                }
            }
        } else if (kind == .sobol) {
            ensureSobolRevTable();
            ensureDimHashSeed0();
            const mres: u32 = @intCast(@max(s.full_res.x, s.full_res.y));
            const sc = vm.roundUpPow2(mres);
            s.sobol_scale = @intCast(sc);
            s.sobol_log2_scale = vm.log2Int(sc);
        } else if (kind == .zsobol) {
            ensureDimHashSeed0();
            s.zsobol_log2_spp = vm.log2Int(@intCast(s.spp));
            const res = vm.roundUpPow2(@intCast(@max(s.full_res.x, s.full_res.y)));
            s.zsobol_pixel_digits = vm.log2Int(res);
        } else if (kind == .pmj02bn) {
            const clamped_spp = @min(s.spp, @as(i32, pmj02bn_samples));
            s.spp = clamped_spp;
            var shift = vm.log4Int(pmj02bn_samples) - vm.log4Int(vm.roundUpPow4(@intCast(clamped_spp)));
            if (shift < 0) shift = 0;
            s.pmj_tile_size = @as(i32, 1) << @intCast(shift);
            const n_tiles: usize = @intCast(s.pmj_tile_size * s.pmj_tile_size);
            const n_pix_samples = n_tiles * @as(usize, @intCast(clamped_spp));
            s.pmj_pixel_samples = try allocator.alloc(Vec2, n_pix_samples);
            errdefer allocator.free(s.pmj_pixel_samples);
            @memset(s.pmj_pixel_samples, .{});
            s.owns_pmj_samples = true;

            const n_stored = try allocator.alloc(i32, n_tiles);
            defer allocator.free(n_stored);
            @memset(n_stored, 0);

            for (0..pmj02bn_samples) |i| {
                var p = getPmj02bnSample(0, @intCast(i));
                p.x *= @floatFromInt(s.pmj_tile_size);
                p.y *= @floatFromInt(s.pmj_tile_size);
                const ix = std.math.clamp(@as(i32, @intFromFloat(p.x)), 0, s.pmj_tile_size - 1);
                const iy = std.math.clamp(@as(i32, @intFromFloat(p.y)), 0, s.pmj_tile_size - 1);
                const poff: usize = @intCast(ix + iy * s.pmj_tile_size);
                if (n_stored[poff] == clamped_spp) continue;
                const soff = poff * @as(usize, @intCast(clamped_spp)) + @as(usize, @intCast(n_stored[poff]));
                s.pmj_pixel_samples[soff] = .{ .x = p.x - m.cfFloor(p.x), .y = p.y - m.cfFloor(p.y) };
                n_stored[poff] += 1;
            }
        } else if (kind == .stratified) {
            var side: i32 = @intFromFloat(m.cfSqrt(@floatFromInt(s.spp)));
            if (side < 1) side = 1;
            s.strat_x = side;
            s.strat_y = @divTrunc(s.spp + side - 1, side);
            s.spp = s.strat_x * s.strat_y;
            s.strat_jitter = true;
        }
        return s;
    }

    pub fn initStratified(x_samples: i32, y_samples: i32, jitter: bool, seed: i32) Sampler {
        const sx = @max(@as(i32, 1), x_samples);
        const sy = @max(@as(i32, 1), y_samples);
        return .{
            .kind = .stratified,
            .strat_x = sx,
            .strat_y = sy,
            .spp = sx * sy,
            .strat_jitter = jitter,
            .seed = seed,
        };
    }

    pub fn clone(src: *const Sampler) Sampler {
        var dst = src.*;
        dst.owns_digit_perms = false;
        dst.owns_pmj_samples = false;
        dst.cached_pixel = .{ .x = std.math.minInt(i32), .y = std.math.minInt(i32) };
        dst.sobol_index = -1;
        dst.sobol_block = -1;
        dst.zsobol_valid = 0;
        return dst;
    }

    pub fn deinit(s: *Sampler, allocator: std.mem.Allocator) void {
        if (s.owns_digit_perms) {
            if (s.digit_perms) |dp| {
                const mut_dp: *DigitPermTable = @constCast(dp);
                mut_dp.deinit(allocator);
                allocator.destroy(mut_dp);
            }
        }
        if (s.owns_pmj_samples and s.pmj_pixel_samples.len > 0) {
            allocator.free(s.pmj_pixel_samples);
        }
        s.digit_perms = null;
        s.pmj_pixel_samples = &.{};
        s.owns_digit_perms = false;
        s.owns_pmj_samples = false;
    }

    pub fn startPixel(s: *Sampler, p: Point2i, sample_index: i32, dim: i32) void {
        s.pixel = p;
        s.sample_index = sample_index;
        const same_pixel = (p.x == s.cached_pixel.x and p.y == s.cached_pixel.y);
        switch (s.kind) {
            .independent, .stratified => {
                s.dimension = dim;
                if (!same_pixel) {
                    s.cached_pixel = p;
                    s.cached_pixel_meta = vm.hashI32_3(p.x, p.y, s.seed);
                }
                s.rng.setSequence(s.cached_pixel_meta, vm.mixBits(s.cached_pixel_meta));
                // Keep the sample stride in RNG words and skip one nextFloat() per dimension.
                const words_per_dimension = @sizeOf(Float) / @sizeOf(u32);
                s.rng.advance(@as(i64, sample_index) * 65536 + @as(i64, dim) * words_per_dimension);
            },
            .halton => {
                const stride = s.base_scales.x * s.base_scales.y;
                if (!same_pixel) {
                    s.cached_pixel = p;
                    var base_idx: u64 = 0;
                    if (stride > 1) {
                        const pmx: u64 = @intCast(vm.modI32(p.x, max_halton_resolution));
                        const pmy: u64 = @intCast(vm.modI32(p.y, max_halton_resolution));
                        const d0 = inverseRadicalInverse(pmx, 2, s.base_exponents.x);
                        const d1 = inverseRadicalInverse(pmy, 3, s.base_exponents.y);
                        const h = d0 * @as(u64, @intCast(@divTrunc(stride, s.base_scales.x))) * @as(u64, @intCast(s.mult_inverse[0])) +
                            d1 * @as(u64, @intCast(@divTrunc(stride, s.base_scales.y))) * @as(u64, @intCast(s.mult_inverse[1]));
                        base_idx = h % @as(u64, @intCast(stride));
                    }
                    s.cached_pixel_meta = base_idx;
                }
                s.halton_index = @as(i64, @intCast(s.cached_pixel_meta)) + @as(i64, sample_index) * @as(i64, stride);
                s.dimension = @max(@as(i32, 2), dim);
            },
            .sobol => {
                s.dimension = @max(@as(i32, 2), dim);
                const sidx = sobolIntervalToIndex(@intCast(s.sobol_log2_scale), @intCast(sample_index), p);
                s.sobol_index = @bitCast(sidx);
                s.sobol_block = -1;
                var ua = sidx & ((@as(u64, 1) << sobol_matrix_size) - 1);
                var nb: usize = 0;
                while (ua != 0) {
                    s.sobol_bits[nb] = @intCast(@ctz(ua));
                    nb += 1;
                    ua &= ua - 1;
                }
                s.sobol_n_bits = nb;
            },
            .padded_sobol => {
                s.dimension = dim;
            },
            .zsobol => {
                s.dimension = dim;
                if (!same_pixel) {
                    s.cached_pixel = p;
                    const px: u32 = @bitCast(p.x);
                    const py: u32 = @bitCast(p.y);
                    s.cached_pixel_meta = vm.encodeMorton2(px, py) << @as(u6, @intCast(s.zsobol_log2_spp));
                }
                const si: u32 = @bitCast(sample_index);
                s.zsobol_morton = s.cached_pixel_meta | @as(u64, si);
            },
            .pmj02bn => {
                s.dimension = @max(@as(i32, 2), dim);
            },
        }
    }

    fn sobolFillBlock(s: *Sampler, block: i32) void {
        @branchHint(.cold);
        const ub: usize = @intCast(block);
        const mat = &g_sobol_rev[ub];
        var v: types.u32x8 = @splat(0);
        var seed = g_sobol_seed0[ub];
        if (s.seed != 0) {
            inline for (0..8) |lane| {
                seed[lane] = @truncate(vm.hashI32_2(block * 8 + @as(i32, @intCast(lane)), s.seed));
            }
        }
        for (0..s.sobol_n_bits) |i| v ^= mat[s.sobol_bits[i]];
        v ^= v *% @as(types.u32x8, @splat(0x3d20adea));
        v +%= seed;
        v *%= (seed >> @as(@Vector(8, u5), @splat(16))) | @as(types.u32x8, @splat(1));
        v ^= v *% @as(types.u32x8, @splat(0x05526c56));
        v ^= v *% @as(types.u32x8, @splat(0x53a22864));
        v = @bitReverse(v);
        s.sobol_values = v;
        s.sobol_block = block;
    }

    inline fn sobolFastDim(s: *Sampler, dim: i32) Float {
        const block = @divTrunc(dim, 8);
        if (s.sobol_block != block) s.sobolFillBlock(block);
        return types.fmin(@as(Float, @floatFromInt(s.sobol_values[@intCast(@rem(dim, 8))])) * 0x1p-32, types.one_minus_eps);
    }

    inline fn zsobolPermuteDigits(value: u64, count: i32, salt: u64) u64 {
        const pack4 = struct {
            fn f(a: u8, b: u8, c: u8, d: u8) u8 {
                return a | (b << 2) | (c << 4) | (d << 6);
            }
        }.f;
        const perm_packed = [24]u8{
            pack4(0, 1, 2, 3), pack4(0, 1, 3, 2), pack4(0, 2, 1, 3), pack4(0, 2, 3, 1),
            pack4(0, 3, 2, 1), pack4(0, 3, 1, 2), pack4(1, 0, 2, 3), pack4(1, 0, 3, 2),
            pack4(1, 2, 0, 3), pack4(1, 2, 3, 0), pack4(1, 3, 2, 0), pack4(1, 3, 0, 2),
            pack4(2, 1, 0, 3), pack4(2, 1, 3, 0), pack4(2, 0, 1, 3), pack4(2, 0, 3, 1),
            pack4(2, 3, 0, 1), pack4(2, 3, 1, 0), pack4(3, 1, 2, 0), pack4(3, 1, 0, 2),
            pack4(3, 2, 1, 0), pack4(3, 2, 0, 1), pack4(3, 0, 2, 1), pack4(3, 0, 1, 2),
        };
        var result: u64 = 0;
        var i: i32 = 0;
        while (i < count) : (i += 1) {
            const sh: u6 = @intCast(2 * i);
            const digit: u3 = @intCast((value >> sh) & 3);
            const higher = if (2 * i + 2 >= 64) 0 else (value >> @as(u6, @intCast(2 * i + 2)));
            const perm: usize = @intCast((vm.mixBits(higher ^ salt) >> 24) % 24);
            const mapped: u64 = (perm_packed[perm] >> @as(u3, digit * 2)) & 3;
            result |= mapped << sh;
        }
        return result;
    }

    fn zsobolGetSampleIndex(s: *Sampler) u64 {
        const dim: u32 = @bitCast(s.dimension);
        // The CPU expression multiplies unsigned 32-bit values before the 64-bit XOR.
        const salt: u64 = @as(u32, 0x55555555) *% dim;
        const bits = s.zsobol_log2_spp;
        const morton = s.zsobol_morton;
        const sh_bits: u6 = @intCast(bits);
        const key = morton >> sh_bits;
        var prefix: u64 = undefined;
        if (dim < 64 and bits > 0) {
            if (key != s.zsobol_prefix_key) {
                s.zsobol_prefix_key = key;
                s.zsobol_valid = 0;
            }
            const bit = @as(u64, 1) << @as(u6, @intCast(dim));
            if ((s.zsobol_valid & bit) == 0) {
                s.zsobol_prefix[dim] = zsobolPermuteDigits(key, s.zsobol_pixel_digits, salt);
                s.zsobol_valid |= bit;
            }
            prefix = s.zsobol_prefix[dim];
        } else {
            prefix = zsobolPermuteDigits(key, s.zsobol_pixel_digits, salt);
        }
        const odd: u6 = @intCast(bits & 1);
        var idx = (prefix << sh_bits) | (zsobolPermuteDigits(morton >> odd, @divTrunc(bits, 2), salt) << odd);
        if (odd != 0) idx |= (morton ^ vm.mixBits((morton >> 1) ^ salt)) & 1;
        return idx;
    }

    fn haltonSampleDim(s: *const Sampler, dim: usize) Float {
        const hidx: u64 = @bitCast(s.halton_index);
        if (s.randomize == .none) return radicalInverse(dim, hidx);
        if (s.randomize == .permute_digits) {
            if (s.digit_perms) |dp| return haltonScrambledRadicalInverse(dim, hidx, dp);
        }
        const h: u32 = @truncate(vm.mixBits(@as(u64, 1 + (dim << 4))));
        return owenScrambledRadicalInverse(dim, hidx, h);
    }

    pub fn get1D(s: *Sampler) Float {
        switch (s.kind) {
            .independent => return s.rng.nextFloat(),
            .stratified => {
                const h = vm.hashI32_4(s.pixel.x, s.pixel.y, s.dimension, s.seed);
                const stratum = vm.permutationElement(@intCast(s.sample_index), @intCast(s.spp), @truncate(h));
                s.dimension += 1;
                const delta = if (s.strat_jitter) s.rng.nextFloat() else 0.5;
                return types.fmin((@as(Float, @floatFromInt(stratum)) + delta) / @as(Float, @floatFromInt(s.spp)), types.one_minus_eps);
            },
            .halton => {
                if (s.dimension >= prime_table_size) s.dimension = 2;
                const d: usize = @intCast(s.dimension);
                s.dimension += 1;
                return s.haltonSampleDim(d);
            },
            .sobol => {
                if (s.dimension >= sobol_dimensions) s.dimension = 2;
                const dim = s.dimension;
                s.dimension += 1;
                if (s.randomize == .fast_owen) return s.sobolFastDim(dim);
                const h: u32 = @truncate(samplerDimHash(dim, s.seed));
                const m32 = luts.sobolMatrices32();
                const mat = m32[@as(usize, @intCast(dim)) * sobol_matrix_size ..];
                var v: u32 = 0;
                for (0..s.sobol_n_bits) |i| v ^= mat[s.sobol_bits[i]];
                return sobolRandomizeToFloat(v, s.randomize, h);
            },
            .padded_sobol => {
                const h = vm.hashI32_4(s.pixel.x, s.pixel.y, s.dimension, s.seed);
                const idx = vm.permutationElement(@intCast(s.sample_index), @intCast(s.spp), @truncate(h));
                s.dimension += 1;
                return sobolSample(idx, 0, s.randomize, @truncate(h >> 32));
            },
            .zsobol => {
                const sidx = s.zsobolGetSampleIndex();
                s.dimension += 1;
                const h: u32 = @truncate(samplerDimHash(s.dimension, s.seed));
                if (s.randomize == .fast_owen) {
                    const v = fastOwenFromReversed(@truncate(sidx), h);
                    return types.fmin(@as(Float, @floatFromInt(v)) * 0x1p-32, types.one_minus_eps);
                }
                return sobolSample(@bitCast(sidx), 0, s.randomize, h);
            },
            .pmj02bn => {
                const h = vm.hashI32_4(s.pixel.x, s.pixel.y, s.dimension, s.seed);
                const idx = vm.permutationElement(@intCast(s.sample_index), @intCast(s.spp), @truncate(h));
                const delta = blueNoise(s.dimension, s.pixel);
                s.dimension += 1;
                return types.fmin((@as(Float, @floatFromInt(idx)) + delta) / @as(Float, @floatFromInt(s.spp)), types.one_minus_eps);
            },
        }
    }

    pub fn get2D(s: *Sampler) Vec2 {
        switch (s.kind) {
            .independent => {
                const x = s.rng.nextFloat();
                const y = s.rng.nextFloat();
                return .{ .x = x, .y = y };
            },
            .stratified => {
                const h = vm.hashI32_4(s.pixel.x, s.pixel.y, s.dimension, s.seed);
                const stratum = vm.permutationElement(@intCast(s.sample_index), @intCast(s.spp), @truncate(h));
                s.dimension += 2;
                const sx = @rem(stratum, s.strat_x);
                const sy = @divTrunc(stratum, s.strat_x);
                const dx = if (s.strat_jitter) s.rng.nextFloat() else 0.5;
                const dy = if (s.strat_jitter) s.rng.nextFloat() else 0.5;
                return .{
                    .x = types.fmin((@as(Float, @floatFromInt(sx)) + dx) / @as(Float, @floatFromInt(s.strat_x)), types.one_minus_eps),
                    .y = types.fmin((@as(Float, @floatFromInt(sy)) + dy) / @as(Float, @floatFromInt(s.strat_y)), types.one_minus_eps),
                };
            },
            .halton => {
                if (s.dimension + 1 >= prime_table_size) s.dimension = 2;
                const dim: usize = @intCast(s.dimension);
                s.dimension += 2;
                return .{ .x = s.haltonSampleDim(dim), .y = s.haltonSampleDim(dim + 1) };
            },
            .sobol => {
                if (s.dimension + 1 >= sobol_dimensions) s.dimension = 2;
                const d0 = s.dimension;
                s.dimension += 2;
                if (s.randomize == .fast_owen) {
                    const x = s.sobolFastDim(d0);
                    return .{ .x = x, .y = s.sobolFastDim(d0 + 1) };
                }
                const h0: u32 = @truncate(samplerDimHash(d0, s.seed));
                const h1: u32 = @truncate(samplerDimHash(d0 + 1, s.seed));
                const m32 = luts.sobolMatrices32();
                const m0 = m32[@as(usize, @intCast(d0)) * sobol_matrix_size ..];
                const m1 = m0[sobol_matrix_size..];
                var v0: u32 = 0;
                var v1: u32 = 0;
                for (0..s.sobol_n_bits) |i| {
                    const b = s.sobol_bits[i];
                    v0 ^= m0[b];
                    v1 ^= m1[b];
                }
                return .{
                    .x = sobolRandomizeToFloat(v0, s.randomize, h0),
                    .y = sobolRandomizeToFloat(v1, s.randomize, h1),
                };
            },
            .padded_sobol => {
                const h = vm.hashI32_4(s.pixel.x, s.pixel.y, s.dimension, s.seed);
                const idx = vm.permutationElement(@intCast(s.sample_index), @intCast(s.spp), @truncate(h));
                s.dimension += 2;
                return .{
                    .x = sobolSample(idx, 0, s.randomize, @truncate(h)),
                    .y = sobolSample(idx, 1, s.randomize, @truncate(h >> 32)),
                };
            },
            .zsobol => {
                const sidx = s.zsobolGetSampleIndex();
                s.dimension += 2;
                const bits = samplerDimHash(s.dimension, s.seed);
                if (s.randomize == .fast_owen) {
                    const v0 = fastOwenFromReversed(@truncate(sidx), @truncate(bits));
                    const v1 = fastOwenFromReversed(sobolDim1Reversed(sidx), @truncate(bits >> 32));
                    return .{
                        .x = types.fmin(@as(Float, @floatFromInt(v0)) * 0x1p-32, types.one_minus_eps),
                        .y = types.fmin(@as(Float, @floatFromInt(v1)) * 0x1p-32, types.one_minus_eps),
                    };
                }
                return .{
                    .x = sobolSample(@bitCast(sidx), 0, s.randomize, @truncate(bits)),
                    .y = sobolSample(@bitCast(sidx), 1, s.randomize, @truncate(bits >> 32)),
                };
            },
            .pmj02bn => {
                var idx = s.sample_index;
                const inst = @divTrunc(s.dimension, 2);
                if (inst >= pmj02bn_sets) {
                    const h = vm.hashI32_4(s.pixel.x, s.pixel.y, s.dimension, s.seed);
                    idx = vm.permutationElement(@intCast(s.sample_index), @intCast(s.spp), @truncate(h));
                }
                var u = getPmj02bnSample(inst, idx);
                u.x += blueNoise(s.dimension, s.pixel);
                u.y += blueNoise(s.dimension + 1, s.pixel);
                if (u.x >= 1.0) u.x -= 1.0;
                if (u.y >= 1.0) u.y -= 1.0;
                s.dimension += 2;
                return .{ .x = types.fmin(u.x, types.one_minus_eps), .y = types.fmin(u.y, types.one_minus_eps) };
            },
        }
    }

    pub fn getPixel2D(s: *Sampler) Vec2 {
        return switch (s.kind) {
            .halton => .{
                .x = radicalInverse(0, @as(u64, @bitCast(s.halton_index)) >> @as(u6, @intCast(s.base_exponents.x))),
                .y = radicalInverse(1, @as(u64, @bitCast(s.halton_index)) / @as(u64, @intCast(s.base_scales.y))),
            },
            .sobol => .{
                .x = types.fclamp(sobolSample(s.sobol_index, 0, .none, 0) * @as(Float, @floatFromInt(s.sobol_scale)) - @as(Float, @floatFromInt(s.pixel.x)), 0.0, types.one_minus_eps),
                .y = types.fclamp(sobolSample(s.sobol_index, 1, .none, 0) * @as(Float, @floatFromInt(s.sobol_scale)) - @as(Float, @floatFromInt(s.pixel.y)), 0.0, types.one_minus_eps),
            },
            .pmj02bn => blk: {
                const px = vm.modI32(s.pixel.x, s.pmj_tile_size);
                const py = vm.modI32(s.pixel.y, s.pmj_tile_size);
                const off: usize = @intCast((px + py * s.pmj_tile_size) * s.spp + @rem(s.sample_index, s.spp));
                break :blk s.pmj_pixel_samples[off];
            },
            else => s.get2D(),
        };
    }
};

test "sampling laws for linear and bilinear inverses and MIS weights" {
    const t = std.testing;
    const tol: Float = if (Float == f64) 1e-13 else 1e-6;
    // Rising and falling triangles have CDFs x^2 and 1 - (1 - x)^2.
    try t.expect(linearPdf(0.25, 0, 4) == 0.5);
    try t.expect(invertLinearSample(0.25, 0, 4) == 0.0625);
    try t.expect(invertLinearSample(0.25, 4, 0) == 0.4375);
    try t.expect(sampleLinear(0.4375, 4, 0) == 0.25);

    // For p(x,y) = x + 2y - 2xy, p(y) = 1/2 + y and p(x | y=3/4) = (6 - 2x)/5.
    const weights = [4]Float{ 0, 2, 4, 2 };
    const p = Vec2.init(0.5, 0.75);
    const u = invertBilinearSample(p, weights);
    try t.expectApproxEqAbs(@as(Float, 11.0 / 20.0), u.x, tol);
    try t.expect(u.y == 21.0 / 32.0);
    try t.expect(bilinearPdf(p, weights) == 1.25);
    const sampled = sampleBilinear(Vec2.init(0.55, 0.65625), weights);
    try t.expectApproxEqAbs(@as(Float, 0.5), sampled.x, tol);
    try t.expectApproxEqAbs(@as(Float, 0.75), sampled.y, tol);

    // The two sampling strategies have effective densities 3/2 and 1/2.
    try t.expect(balanceHeuristic(3, 0.5, 2, 0.25) == 0.75);
    try t.expectApproxEqAbs(@as(Float, 0.9), powerHeuristic(3, 0.5, 2, 0.25), tol);
    try t.expect(balanceHeuristic(1, 0, 2, 0.25) == 0);
}

test "sampling laws for exponential and trimmed logistic distributions" {
    const t = std.testing;
    const tol: Float = if (Float == f64) 1e-13 else 1e-6;
    const ln2: Float = 0.6931471805599453094;
    try t.expectApproxEqAbs(ln2, sampleExponential(0.75, 2), tol);
    try t.expectApproxEqAbs(@as(Float, 0.5), exponentialPdf(ln2, 2), tol);

    // At scale 2, F(2 log 3) = 3/4. The interval [0, 2 log 3] has mass 1/4.
    const hi: Float = 2.197224577336219383;
    try t.expectApproxEqAbs(hi, sampleLogistic(0.75, 2), tol);
    try t.expectApproxEqAbs(@as(Float, 0.25), invertLogisticSample(-hi, 2), tol);
    try t.expectApproxEqAbs(@as(Float, 3.0 / 32.0), logisticPdf(-hi, 2), tol);
    try t.expectApproxEqAbs(@as(Float, 3.0 / 8.0), trimmedLogisticPdf(hi, 2, 0, hi), tol);
    try t.expect(trimmedLogisticPdf(-1, 2, 0, hi) == 0);
    // The conditional median is F^-1(5/8) = 2 log(5/3).
    try t.expectApproxEqAbs(@as(Float, 1.02165124753198137), sampleTrimmedLogistic(0.5, 2, 0, hi), tol);
}

test "sampling laws for the integrated Catmull-Rom spline" {
    const t = std.testing;
    const nodes = [_]Float{ 0, 1, 2, 3 };
    const values = [_]Float{ 0, 2, 2, 0 };
    // The middle segment is 2 + t - t^2. At t=1/4 the cumulative area
    // is 103/64, including the first segment's 13/12. Total area is 13/3.
    const cdf = [_]Float{ 0, 13.0 / 12.0, 3.25, 13.0 / 3.0 };
    var value: Float = 0;
    var pdf: Float = 0;
    const x = sampleCatmullRom(&nodes, &values, &cdf, 309.0 / 832.0, &value, &pdf);
    try t.expectApproxEqAbs(@as(Float, 1.25), x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 35.0 / 16.0), value, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 105.0 / 208.0), pdf, 1e-6);
    try t.expect(sampleCatmullRom(&nodes, &values, &cdf, 0, null, null) == 0);
    try t.expect(sampleCatmullRom(&nodes, &values, &cdf, 1, null, null) == 3);
}

test "sampling laws at piecewise constant density boundaries" {
    const t = std.testing;
    // Four bins of width 2 have masses 2, 0, 6 and 8 before normalization.
    var d = try PiecewiseConstant1D.init(t.allocator, &.{ -1, 0, 3, 4 }, -2, 6);
    defer d.deinit(t.allocator);
    try t.expect(d.pdf(-2) == 0.0625);
    try t.expect(d.pdf(0) == 0);
    try t.expect(d.pdf(2) == 0.1875);
    try t.expect(d.pdf(6) == 0.25);
    try t.expect(d.pdf(7) == 0);
    var pdf: Float = 0;
    var bin: usize = 0;
    try t.expect(d.sample(0.125, &pdf, &bin) == 2);
    try t.expect(bin == 2 and pdf == 0.1875);
    try t.expect(d.invert(1) == 0.125);

    var empty = try PiecewiseConstant1D.init(t.allocator, &.{ 0, 0 }, -2, 6);
    defer empty.deinit(t.allocator);
    try t.expect(empty.pdf(1) == 0);
}

test "PMJ02BN blue noise is decoded in binary32 for both precisions" {
    try std.testing.expect(blueNoise(0, Point2i.init(0, 0)) == 0x1.a5f1a6p-1);
    try std.testing.expect(blueNoise(48, Point2i.init(128, 129)) == 0x1.886188p-2);
}

test "independent draws and stratified jitter resume at the requested dimension" {
    const pixel = Point2i{ .x = 13, .y = 9 };
    const seed = 37;
    var samplers = [_]Sampler{
        try Sampler.init(std.testing.allocator, .independent, 16, .{ .x = 32, .y = 32 }, .none, seed),
        Sampler.initStratified(4, 4, true, seed),
        Sampler.initStratified(4, 4, false, seed),
    };
    for (&samplers) |*s| {
        defer s.deinit(std.testing.allocator);
        for ([_]i32{ 0, 1, 11 }) |index| {
            if (s.kind == .independent) {
                const seq = vm.hashI32_3(pixel.x, pixel.y, seed);
                var rng = vm.PbrtRNG.init(seq, vm.mixBits(seq));
                rng.advance(@as(i64, index) * 65536);
                s.startPixel(pixel, index, 0);
                try std.testing.expectEqual(rng.nextFloat(), s.get1D());
            }
            for ([_]i32{ 1, 5, 6, 13, 16, 20, 26 }) |dim| {
                s.startPixel(pixel, index, 0);
                for (0..@as(usize, @intCast(dim))) |_| _ = s.get1D();
                const uc = s.get1D();
                const u = s.get2D();
                s.startPixel(pixel, index, dim);
                try std.testing.expectEqual(uc, s.get1D());
                try std.testing.expectEqual(u, s.get2D());
            }
        }
    }
}

test "ZSobol wraps the dimension salt before extending to Morton width" {
    // CPU ZSobolSampler::GetSampleIndex at the last non-wrapping dimension,
    // the first two wrapping dimensions and the prefix cache boundary.
    const dimensions = [_]i32{ 3, 4, 5, 63, 64 };
    const cases = [_]struct { spp: i32, sample: i32, indices: [dimensions.len]u64 }{
        .{ .spp = 1, .sample = 0, .indices = .{ 729438, 1589851, 1215141, 3226700, 3191080 } },
        .{ .spp = 8, .sample = 5, .indices = .{ 5835511, 12718810, 9721128, 25813602, 25528644 } },
        .{ .spp = 16, .sample = 5, .indices = .{ 11671018, 25437631, 19442260, 51627200, 51057293 } },
    };
    for (cases) |case| {
        var s = try Sampler.init(std.testing.allocator, .zsobol, case.spp, .{ .x = 1920, .y = 1080 }, .fast_owen, 0);
        defer s.deinit(std.testing.allocator);
        for (dimensions, case.indices) |dim, expected| {
            s.startPixel(.{ .x = 137, .y = 517 }, case.sample, dim);
            try std.testing.expectEqual(expected, s.zsobolGetSampleIndex());
            // Exercise reuse of the prefix when present, including an odd sample bit count.
            try std.testing.expectEqual(expected, s.zsobolGetSampleIndex());
        }
    }
}

test "binary64 azimuth, spherical chord, distance and disk rims" {
    if (Float != f64) return;
    try std.testing.expectEqual(@as(f64, 0x1.9a4e85446047bp-1), m.sin(0x1.1b22994847fe3p+1));
    try std.testing.expectEqual(@as(f64, -0x1.5df9903f65303p-1), m.cos(0x1.29654fa672456p+1));
    try std.testing.expectEqual(@as(f64, 0x1.fe22323e08c9fp-3), m.asin(0x1.f8dfec576e73cp-3));
    try std.testing.expectEqual(@as(f64, 0x1.ecf101328de24p-1), m.asin(0x1.a43d5bbb253cfp-1));
    try std.testing.expectEqual(@as(f64, -0x1.d8a7171b3629cp+0), m.log(0x1.43372d4a350ccp-3));
    try std.testing.expectEqual(@as(f64, 0x1.6a09e667f3bcdp-27), sampleCosineHemisphere(Vec2.init(433.0 / 512.0, 0)).z);
    try std.testing.expectEqual(@as(f64, 0x1.6a09e667f3bcdp-27), sampleCosineHemisphere(Vec2.init(79.0 / 512.0, 1)).z);
}

test "cosine disk azimuth and independently rounded rim support" {
    for ([_]Float{ 7, 57, 169 }, 0..) |n, i| {
        const w = sampleCosineHemisphere(Vec2.init(n / 1024, 0));
        const expected = m.cfSafeSqrt((1 - w.x * w.x) - w.y * w.y);
        try std.testing.expectEqual(expected, w.z);
        try std.testing.expectEqual(expected > 0, cosineHemispherePdf(w.z) > 0);
        if (Float == f32) try std.testing.expectEqual(@as(Float, if (i < 2) 0x1p-12 else 0), w.z);
    }
    if (Float == f32) {
        const first = sampleCosineHemisphere(Vec2.init(0x1.ce18b6p-1, 0x1.9080fp-2));
        try std.testing.expectEqual(@as(Float, -0x1.5ba5acp-3), first.y);
        const w = sampleCosineHemisphere(Vec2.init(0x1.3c3978p-2, 0x1.c024d4p-1));
        try std.testing.expectEqual(@as(Float, -0x1.2b621ep-2), w.x);
        try std.testing.expectEqual(@as(Float, 0x1.61ef2cp-1), w.y);
    }
}

test "phase samples match CPU directions and the sampled PDF" {
    const wo = Vec3.init(0.36, 0.48, 0.8);
    if (Float == f64) {
        // 0.001 is below the original 1e-3f threshold, its f32 promotion is not.
        var pdf: Float = 0;
        const uv = Vec2.init(0, 0.1);
        try std.testing.expectEqual(wo, sampleHg(wo, 0.001, uv, &pdf));
        try std.testing.expectApproxEqAbs(@as(Float, 0.079339136462340601), pdf, 1e-14);
        try std.testing.expectEqual(Vec3.init(-0.36, -0.48, -0.8), sampleHg(wo, @as(f32, 1e-3), uv, &pdf));
        try std.testing.expectApproxEqAbs(@as(Float, 0.079816602417079677), pdf, 1e-14);
        return;
    }
    const cases = [_][7]Float{
        .{ 0.0, 0.934499979, 0.3199999928, -0.5513328314, -0.006483316422, -0.8342601657, 0.07957746834 },
        .{ 0.0, 0.125, 0.5625, -0.2727907598, 0.1979427636, 0.9414902329, 0.07957746834 },
        .{ 0.001000000047, 0.0, 0.1000000015, -0.3600000143, -0.4799999893, -0.8000000119, 0.07981660217 },
        .{ 0.6499999762, 0.934499979, 0.3199999928, -0.371520102, 0.926295042, -0.06285208464, 0.01966088638 },
        .{ -0.6999999881, 0.125, 0.5625, -0.7097543478, -0.1221822724, 0.6937723756, 0.03278919309 },
        .{ 0.9900000095, 1.0, 0.1000000015, 0.3617928326, 0.4811220169, 0.7985158563, 0.0002009482705 },
        .{ -0.9900000095, 0.0, 0.1000000015, -0.3582048118, -0.478874743, -0.8014788032, 0.0002009482705 },
    };
    for (cases) |v| {
        var pdf: Float = 0;
        const wi = sampleHg(wo, v[0], Vec2.init(v[1], v[2]), &pdf);
        try std.testing.expectEqual(Vec3.init(v[3], v[4], v[5]), wi);
        try std.testing.expectEqual(v[6], pdf);
    }
}

test "measured material inverse CDF stays in the selected cell and table" {
    const alloc = std.testing.allocator;
    const top = types.one_minus_eps;
    // Positive densities used to extrapolate to negative PDFs or infinities.
    // The sparse tails also exercise rounded CDF endpoints on both axes.
    const cases = [_]struct { nx: usize, ny: usize, data: []const Float }{
        .{ .nx = 2, .ny = 2, .data = &.{ 1, 0.5, 1, 0x1p-15 } },
        .{ .nx = 2, .ny = 2, .data = &.{ 3, 3, 0x1p-14, 0x1p-14 } },
        .{ .nx = 2, .ny = 2, .data = &.{ 3, 3, 0x1p-17, 0x1p-17 } },
        .{ .nx = 2, .ny = 2, .data = &.{ 1, 40, 0, 0 } },
        .{ .nx = 2, .ny = 3, .data = &.{ 40, 1, 0, 0, 0, 0 } },
        .{ .nx = 3, .ny = 2, .data = &.{ 2, 0, 0, 1, 0, 0 } },
    };
    for (cases) |case| {
        var grid = try PiecewiseLinear2D.init(alloc, case.data, case.nx, case.ny, 0, &.{}, &.{}, true, true);
        defer grid.deinit(alloc);
        const s = grid.sample(Vec2.init(top, top), &.{});
        try std.testing.expect(s.p.x >= 0 and s.p.x <= top and s.p.y >= 0 and s.p.y <= top);
        try std.testing.expect(s.pdf > 0 and m.cfIsfinite(s.pdf));
        if (case.ny == 3) {
            try std.testing.expect(s.p.y < 0.5);
            const inv = grid.invert(Vec2.init(0.5, 0.75), &.{});
            try std.testing.expect(inv.p.x == 0 and inv.p.y == 0 and inv.pdf == 0);
        }
        if (case.nx == 3) try std.testing.expect(s.p.x < 0.5);
    }
    // A rounded patch width can push even a uniform sample outside the table.
    const ones: [26]Float = @splat(1);
    var uniform = try PiecewiseLinear2D.init(alloc, &ones, 13, 2, 0, &.{}, &.{}, true, true);
    defer uniform.deinit(alloc);
    const end = uniform.sample(Vec2.init(top, top), &.{});
    try std.testing.expect(end.p.x <= top and end.p.x > 0.99 and end.pdf > 0);

    var peak = try PiecewiseLinear2D.init(alloc, &.{ 1, 4, 1, 4, 16, 4, 1, 4, 1 }, 3, 3, 0, &.{}, &.{}, true, true);
    defer peak.deinit(alloc);
    const knot = peak.sample(Vec2.init(0.25, 0.5), &.{});
    try std.testing.expect(knot.p.y == 0.5 and knot.pdf > 0);

    // The table mass is representable in float, but its reciprocal is not.
    const values: [4]Float = @splat(0x1p-128);
    var tiny = try PiecewiseLinear2D.init(alloc, &values, 2, 2, 0, &.{}, &.{}, true, true);
    defer tiny.deinit(alloc);
    const center = tiny.sample(Vec2.init(0.5, 0.5), &.{});
    try std.testing.expect(center.p.x == 0.5 and center.p.y == 0.5 and center.pdf == 1);

    var empty = try PiecewiseLinear2D.init(alloc, &.{ 0, 0, 0, 0 }, 2, 2, 0, &.{}, &.{}, true, true);
    defer empty.deinit(alloc);
    const none = empty.sample(Vec2.init(0.5, 0.5), &.{});
    try std.testing.expect(none.p.x == 0 and none.p.y == 0 and none.pdf == 0);
}

test "measured material returned coordinates retain density" {
    const alloc = std.testing.allocator;
    for ([_]Float{ 11, 89 }) |b| {
        var grid = try PiecewiseLinear2D.init(alloc, &.{ 1, b, 0, 0, 1, b, 0, 0 }, 4, 2, 0, &.{}, &.{}, true, true);
        defer grid.deinit(alloc);
        const s = grid.sample(Vec2.init(types.one_minus_eps, 0.5), &.{});
        try std.testing.expect(s.pdf > 0);
        try std.testing.expectEqual(s.pdf, grid.invert(s.p, &.{}).pdf);
        try std.testing.expectEqual(@as(Float, @as(f32, @floatCast(s.pdf))), grid.eval(s.p, &.{}));
    }
    var thin: [64]Float = @splat(0);
    @memset(thin[30..34], 1);
    var grid = try PiecewiseLinear2D.init(alloc, &thin, 2, 32, 0, &.{}, &.{}, true, true);
    defer grid.deinit(alloc);
    const s = grid.sample(Vec2.init(0.5, 1.0 - types.one_minus_eps), &.{});
    try std.testing.expect(s.pdf > 0);
    try std.testing.expectEqual(s.pdf, grid.invert(s.p, &.{}).pdf);
    try std.testing.expectEqual(@as(Float, @as(f32, @floatCast(s.pdf))), grid.eval(s.p, &.{}));
}

test "measured material patch coordinates and CDF storage match CPU v4" {
    const alloc = std.testing.allocator;
    var data: [24]Float = undefined;
    for (&data, 0..) |*x, i| x.* = @as(f32, @floatFromInt(i % 7 + 1)) * 0.17;
    var grid = try PiecewiseLinear2D.init(alloc, &data, 4, 3, 2, &.{ 1, 2 }, &.{ &.{0}, &.{ 0, 1 } }, true, true);
    defer grid.deinit(alloc);
    const u = Vec2.init(0.375, 0.625);
    const v = grid.sample(u, &.{ 0, 0.375 });
    const eval = grid.eval(u, &.{ 0, 0.375 });
    if (Float == f64) {
        try std.testing.expectEqual(@as(Float, 0x1.91869e5d798b4p-2), v.p.x);
        try std.testing.expectEqual(@as(Float, 0x1.37592658b3464p-1), v.p.y);
        try std.testing.expectEqual(@as(Float, 0x1.2abb606797c48p+0), v.pdf);
        try std.testing.expectEqual(@as(Float, 0x1.211f980000000p+0), eval);
    } else {
        try std.testing.expectEqual(@as(Float, 0x1.91869e0000000p-2), v.p.x);
        try std.testing.expectEqual(@as(Float, 0x1.3759280000000p-1), v.p.y);
        try std.testing.expectEqual(@as(Float, 0x1.2abb600000000p+0), v.pdf);
        try std.testing.expectEqual(@as(Float, 0x1.211f980000000p+0), eval);
    }
}

test "permutation elements cover every index exactly once for lengths through 1023" {
    for (1..1024) |length| {
        const n: u32 = @intCast(length);
        for (1..11) |seed| {
            var seen: [1024]bool = @splat(false);
            const key: u32 = @truncate(vm.mixBits(seed));
            for (0..n) |i| {
                const j = vm.permutationElement(@intCast(i), n, key);
                try std.testing.expect(j >= 0 and j < n);
                const index: usize = @intCast(j);
                try std.testing.expect(!seen[index]);
                seen[index] = true;
            }
        }
    }
}

test "permutation elements spread each input uniformly over non-power-of-two lengths" {
    for ([_]u32{ 3, 5, 9 }) |n| {
        var count: [9][9]u32 = @splat(@splat(0));
        for (0..60000 * n) |seed| {
            const key: u32 = @truncate(vm.mixBits(seed));
            for (0..n) |i| {
                const j = vm.permutationElement(@intCast(i), n, key);
                try std.testing.expect(j >= 0 and j < n);
                count[i][@intCast(j)] += 1;
            }
        }
        // Each input visits each output within 3% of its expected count.
        for (0..n) |i| {
            for (0..n) |j| try std.testing.expect(count[i][j] >= 58200 and count[i][j] <= 61800);
        }
    }
}

test "bilinear grid normalization, zero edges and complementary MIS weights" {
    const weights = [_][4]Float{
        .{ 0, 0, 0, 0 }, .{ 0, 0, 1, 1 }, .{ 0, 1, 0, 0 }, .{ 1, 1, 1, 1 }, .{ 11, 0.25, 1, 20 },
    };
    const tol: Float = if (Float == f32) 1e-6 else 1e-13;
    const edge = sampleBilinear(Vec2.init(0.375, 0), weights[1]);
    try std.testing.expect(edge.x == 0.375 and edge.y == 0);
    for (weights) |w| {
        var mass: f64 = 0;
        var marginal: f64 = 0;
        for (0..32) |y| {
            const v = (@as(Float, @floatFromInt(y)) + 0.5) / 32;
            marginal += linearPdf(v, w[0] + w[1], w[2] + w[3]);
            for (0..32) |x| {
                const u = Vec2.init((@as(Float, @floatFromInt(x)) + 0.5) / 32, v);
                const p = sampleBilinear(u, w);
                const back = invertBilinearSample(p, w);
                try std.testing.expectApproxEqAbs(u.x, back.x, tol);
                try std.testing.expectApproxEqAbs(u.y, back.y, tol);
                const f = bilinearPdf(u, w);
                const g = linearPdf(u.x, 2, 3);
                mass += f;
                try std.testing.expectApproxEqAbs(@as(Float, 1), balanceHeuristic(2, f, 3, g) + balanceHeuristic(3, g, 2, f), tol);
                try std.testing.expectApproxEqAbs(@as(Float, 1), powerHeuristic(2, f, 3, g) + powerHeuristic(3, g, 2, f), tol);
            }
        }
        try std.testing.expectApproxEqAbs(@as(f64, 1), marginal / 32, tol);
        try std.testing.expectApproxEqAbs(@as(f64, 1), mass / 1024, tol);
        try std.testing.expect(bilinearPdf(Vec2.init(0, -0.5), w) == 0);
    }
}

test "exponential and trimmed logistic PDFs integrate to the analytic interval mass" {
    for ([_]Float{ 0.25, 1, 4 }) |s| {
        var exp_mass: f64 = 0;
        var trimmed_mass: f64 = 0;
        for (0..2048) |i| {
            const u = (@as(Float, @floatFromInt(i)) + 0.5) / 2048;
            exp_mass += exponentialPdf(4 * u, s);
            trimmed_mass += trimmedLogisticPdf(5 * u - 2, s, -2, 3);
            const q = sampleTrimmedLogistic(u, s, -2, 3);
            try std.testing.expect(q >= -2 and q <= 3);
            try std.testing.expectEqual(logisticPdf(q, s), logisticPdf(-q, s));
        }
        // Midpoint rule on [0,4] and [-2,3], respectively.
        try std.testing.expectApproxEqAbs(1 - @exp(-4 * @as(f64, s)), exp_mass * 4 / 2048, 3e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 1), trimmed_mass * 5 / 2048, 3e-6);
    }
}

test "PMJ tile creation frees partial tables and clones borrow the stratified pixel samples" {
    const t = std.testing;
    try t.checkAllAllocationFailures(t.allocator, struct {
        fn check(alloc: std.mem.Allocator) !void {
            var owner = try Sampler.init(alloc, .pmj02bn, 16, Point2i.init(128, 128), .fast_owen, 71);
            defer owner.deinit(alloc);
            const pixel = Point2i.init(3, 5);
            owner.startPixel(pixel, 7, 0);
            const saved = owner.getPixel2D();
            {
                var clone = owner.clone();
                defer clone.deinit(alloc);
                var occupied: [16]bool = @splat(false);
                for (0..16) |i| {
                    // Pixel samples repeat one tile away, even across the origin.
                    clone.startPixel(Point2i.init(pixel.x - owner.pmj_tile_size, pixel.y), @intCast(i), 0);
                    const sample = clone.getPixel2D();
                    if (i == 7) try t.expectEqual(saved, sample);
                    try t.expect(sample.x >= 0 and sample.x < 1 and sample.y >= 0 and sample.y < 1);
                    const x: usize = @intFromFloat(4 * sample.x);
                    const y: usize = @intFromFloat(4 * sample.y);
                    try t.expect(!occupied[y * 4 + x]);
                    occupied[y * 4 + x] = true;
                }
            }
            try t.expectEqual(saved, owner.getPixel2D());
        }
    }.check, .{});
}
