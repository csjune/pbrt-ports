// zig/src/geo/shapes.zig — Complete pbrt-v4 Shape Suite, HotCurve, LoopSubdiv & Spherical Sampling.
// Zero-CRT freestanding Zig 0.17.1 matching pbrt-v4 / c/ parity (FP32 & FP64, including #568 fix).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const vm = @import("../core/vecmath.zig");
const xform = @import("../core/transform.zig");
const samp = @import("../core/sampling.zig");
const codec_types = @import("../codec/types.zig");

pub const Float = types.Float;
pub const Float4 = types.Float4;
pub const Vec2 = vm.Vec2;
pub const Vec3 = vm.Vec3;
pub const Mat3 = vm.Mat3;
pub const Mat4 = vm.Mat4;
pub const Bounds3 = vm.Bounds3;
pub const Frame = vm.Frame;
pub const Ray = vm.Ray;
pub const SurfaceInteraction = vm.SurfaceInteraction;
pub const Transform = xform.Transform;
pub const PiecewiseConstant2D = samp.PiecewiseConstant2D;
pub const TriQuadMesh = codec_types.TriQuadMesh;

// ============================================================================
// Internal 4-wide SIMD Helpers (matching c/src/geo/shapes.c)
// ============================================================================

inline fn v4Splat(x: Float) Float4 {
    return @splat(x);
}

inline fn v4Min(a: Float4, b: Float4) Float4 {
    return @select(Float, a < b, a, b);
}

inline fn v4Max(a: Float4, b: Float4) Float4 {
    return @select(Float, a > b, a, b);
}

inline fn v4Abs(a: Float4) Float4 {
    return @abs(a);
}

inline fn v4Fma(a: Float4, b: Float4, c: Float4) Float4 {
    return @mulAdd(Float4, a, b, c);
}

inline fn v4Hmin(v: Float4) Float {
    const s1 = @shuffle(Float, v, undefined, [4]i32{ 2, 3, 0, 1 });
    const m1 = v4Min(v, s1);
    const s2 = @shuffle(Float, m1, undefined, [4]i32{ 1, 0, 3, 2 });
    const m2 = v4Min(m1, s2);
    return m2[0];
}

inline fn v4Hmax(v: Float4) Float {
    const s1 = @shuffle(Float, v, undefined, [4]i32{ 2, 3, 0, 1 });
    const m1 = v4Max(v, s1);
    const s2 = @shuffle(Float, m1, undefined, [4]i32{ 1, 0, 3, 2 });
    const m2 = v4Max(m1, s2);
    return m2[0];
}

inline fn v4Hsum(v: Float4) Float {
    const s1 = @shuffle(Float, v, undefined, [4]i32{ 2, 3, 0, 1 });
    const a1 = v + s1;
    const s2 = @shuffle(Float, a1, undefined, [4]i32{ 1, 0, 3, 2 });
    const a2 = a1 + s2;
    return a2[0];
}

inline fn vec3Eq(a: Vec3, b: Vec3) bool {
    return a.x == b.x and a.y == b.y and a.z == b.z;
}

// ============================================================================
// 1. Decoupled Alpha Mask Callback & Exact pbrt-v4 Stochastic Alpha Test
// ============================================================================

/// Decoupled from texture module: returns alpha in [0, 1] (or > 1 for opaque).
pub const AlphaEvalFn = *const fn (ctx: ?*anyopaque, alpha_tex_id: i32, uv: Vec2, face_index: i32) Float;

/// Pass as `alpha_u` to use exact pbrt-v4 per-hit HashFloat(ray.o, ray.d, t_hit).
pub const alpha_u_hash: Float = -1.0;

pub inline fn alphaHashU(ro: Vec3, rd: Vec3, t: Float) Float {
    const buf = [7]Float{ ro.x, ro.y, ro.z, rd.x, rd.y, rd.z, t };
    const h = vm.murmurHash64A(std.mem.asBytes(&buf), 0);
    return @as(Float, @floatFromInt(@as(u32, @truncate(h)))) * 0x1p-32;
}

/// Alpha mask acceptance test:
/// - `alpha_tex_id < 0` or `alpha_fn == null` => always accept (opaque)
/// - `a >= 1.0` => always accept; `a <= 0.0` => always reject
/// - `alpha_u < 0.0` => use pbrt-v4 HashFloat(ray.o, ray.d, t_hit)
/// - `alpha_u` in [0, 1] => accept iff `alpha_u <= a`
pub inline fn alphaTest(
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_tex_id: i32,
    uv: Vec2,
    face_index: i32,
    ray: Ray,
    t_hit: Float,
    alpha_u: Float,
) bool {
    if (alpha_tex_id < 0) return true;
    const eval = alpha_fn orelse return true;
    const a = eval(alpha_ctx, alpha_tex_id, uv, face_index);
    if (a >= 1.0) return true;
    if (a <= 0.0) return false;
    const u = if (alpha_u < 0.0) alphaHashU(ray.o, ray.d, t_hit) else alpha_u;
    return u <= a;
}

// ============================================================================
// 2. DirectionCone, Shape Sampling Types & Spherical Geometry Utilities
// ============================================================================

pub const DirectionCone = extern struct {
    w: Vec3 = .{ .x = 0, .y = 0, .z = 1 },
    cos_theta: Float = types.inf, // inf => empty; -1.0 => entire sphere

    pub inline fn empty() DirectionCone {
        return .{ .w = Vec3.init(0, 0, 1), .cos_theta = types.inf };
    }

    pub inline fn entireSphere() DirectionCone {
        return .{ .w = Vec3.init(0, 0, 1), .cos_theta = -1.0 };
    }

    pub inline fn fromDir(w: Vec3) DirectionCone {
        return .{ .w = w.norm(), .cos_theta = 1.0 };
    }

    pub inline fn init(w: Vec3, cos_theta: Float) DirectionCone {
        return .{ .w = w.norm(), .cos_theta = cos_theta };
    }

    pub inline fn isEmpty(c: DirectionCone) bool {
        return c.cos_theta == types.inf;
    }

    pub inline fn inside(c: DirectionCone, d: Vec3) bool {
        return !c.isEmpty() and Vec3.dot(c.w, d.norm()) >= c.cos_theta;
    }

    pub fn unionCone(a: DirectionCone, b: DirectionCone) DirectionCone {
        if (a.isEmpty()) return b;
        if (b.isEmpty()) return a;

        const theta_a = m.cfSafeAcos(a.cos_theta);
        const theta_b = m.cfSafeAcos(b.cos_theta);
        const theta_d = angleBetween(a.w, b.w);
        if (types.fmin(theta_d + theta_b, types.pi) <= theta_a) return a;
        if (types.fmin(theta_d + theta_a, types.pi) <= theta_b) return b;

        const theta_o = (theta_a + theta_d + theta_b) * 0.5;
        if (theta_o >= types.pi) return entireSphere();

        const theta_r = theta_o - theta_a;
        const wr = Vec3.cross(a.w, b.w);
        if (wr.lenSq() == 0.0) return entireSphere();
        const rot = Transform.rotate(vm.degrees(theta_r), wr);
        const w = rot.applyVec(a.w).norm();
        return .{ .w = w, .cos_theta = m.cfCos(theta_o) };
    }

    pub fn boundSubtendedDirections(b: Bounds3, p: Vec3) DirectionCone {
        if (b.pmin.x > b.pmax.x or b.pmin.y > b.pmax.y or b.pmin.z > b.pmax.z or
            !m.cfIsfinite(b.pmin.x) or !m.cfIsfinite(b.pmax.x))
        {
            return .{ .w = Vec3.init(0, 0, 1), .cos_theta = 1.0 };
        }
        const bs = b.boundingSphere();
        const d2 = Vec3.distSq(p, bs.center);
        if (d2 < bs.radius * bs.radius) return entireSphere();
        if (d2 == 0.0) return .{ .w = Vec3.init(0, 0, 1), .cos_theta = 1.0 };
        const w = bs.center.sub(p).norm();
        const sin2_theta_max = (bs.radius * bs.radius) / d2;
        const cos_theta_max = m.cfSafeSqrt(1.0 - sin2_theta_max);
        return .{ .w = w, .cos_theta = cos_theta_max };
    }
};

/// Convert an area density to a directional one with v4's two divisions.
/// Multiplying by the reciprocal first changes near-grazing MIS weights.
pub inline fn areaToSolidAnglePdf(area_pdf: Float, normal: Vec3, wi: Vec3, distance_sq: Float) Float {
    if (!(distance_sq > 0.0)) return 0.0;
    const jacobian = Vec3.absDotNormal(wi, normal) / distance_sq;
    if (!(jacobian > 0.0)) return 0.0;
    const pdf = area_pdf / jacobian;
    return if (pdf > 0.0 and m.cfIsfinite(pdf)) pdf else 0.0;
}

pub const ShapeSampleContext = struct {
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    n: Vec3 = .{},
    ns: Vec3 = .{},
    time: Float = 0,

    pub inline fn fromSi(si: *const SurfaceInteraction) ShapeSampleContext {
        return .{
            .p = si.p,
            .p_err = si.p_err,
            .n = si.n,
            .ns = si.shading.n,
            .time = si.time,
        };
    }

    pub inline fn offsetOrigin(self: *const ShapeSampleContext, w: Vec3) Vec3 {
        return vm.offsetRayOrigin(self.p, self.p_err, self.n, w);
    }

    pub inline fn spawnRay(self: *const ShapeSampleContext, w: Vec3) Ray {
        return Ray.init(self.offsetOrigin(w), w, self.time, -1);
    }
};

pub const ShapeSample = struct {
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    n: Vec3 = .{},
    uv: Vec2 = .{},
    time: Float = 0,
    pdf: Float = 0,
    valid: bool = false,
};

pub const ShapeIntersection = struct {
    intr: SurfaceInteraction = .{},
    t_hit: Float = 0,
};

/// Numerically accurate angle between unit vectors (Hatch / pbrt-v4).
pub inline fn angleBetween(v1: Vec3, v2: Vec3) Float {
    if (Vec3.dot(v1, v2) < 0.0) {
        return types.pi - 2.0 * m.cfSafeAsin(v1.add(v2).len() * 0.5);
    }
    return 2.0 * m.cfSafeAsin(v2.sub(v1).len() * 0.5);
}

pub inline fn sphericalTriangleArea(a: Vec3, b: Vec3, c: Vec3) Float {
    return m.cfFabs(2.0 * m.cfAtan2(
        Vec3.dot(a, Vec3.cross(b, c)),
        1.0 + Vec3.dot(a, b) + Vec3.dot(a, c) + Vec3.dot(b, c),
    ));
}

pub fn sphericalQuadArea(a: Vec3, b: Vec3, c: Vec3, d: Vec3) Float {
    var axb = Vec3.cross(a, b);
    var bxc = Vec3.cross(b, c);
    var cxd = Vec3.cross(c, d);
    var dxa = Vec3.cross(d, a);
    if (axb.lenSq() == 0.0 or bxc.lenSq() == 0.0 or cxd.lenSq() == 0.0 or dxa.lenSq() == 0.0) {
        return 0.0;
    }
    axb = axb.norm();
    bxc = bxc.norm();
    cxd = cxd.norm();
    dxa = dxa.norm();

    const alpha = angleBetween(dxa, axb.neg());
    const beta = angleBetween(axb, bxc.neg());
    const g = angleBetween(bxc, cxd.neg());
    const delta = angleBetween(cxd, dxa.neg());
    return m.cfFabs(alpha + beta + g + delta - 2.0 * types.pi);
}

/// Keep products separate: the rounded point seeds the shadow ray.
inline fn triangleDot(a: Vec3, b: Vec3) Float {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

inline fn triangleUnit(v: Vec3) Vec3 {
    const length = m.cfSqrt(triangleDot(v, v));
    return if (length == 0.0) Vec3.zero() else v.div(length);
}

/// SampleLinear for strictly positive weights.
inline fn triangleLinear(u: Float, a: Float, b: Float) Float {
    const root = m.cfSqrt((1.0 - u) * (a * a) + u * (b * b));
    return types.fmin(u * (a + b) / (a + root), types.one_minus_eps);
}

/// Triangle::Sample and Triangle::PDF share weights {b, b, a, c} with compensated normal dot.
pub fn triangleCosineWarp(v: [3]Vec3, p: Vec3, ns: Vec3, u: *Vec2, do_sample: bool) Float {
    const a = types.fmax(0.01, Vec3.absDotNormal(triangleUnit(v[0].sub(p)), ns));
    const b = types.fmax(0.01, Vec3.absDotNormal(triangleUnit(v[1].sub(p)), ns));
    const c = types.fmax(0.01, Vec3.absDotNormal(triangleUnit(v[2].sub(p)), ns));
    if (do_sample) {
        u.y = triangleLinear(u.y, b + b, a + c);
        const base = (1.0 - u.y) * b;
        u.x = triangleLinear(u.x, base + u.y * a, base + u.y * c);
    }
    const x = u.x;
    const y = u.y;
    if (x < 0.0 or x > 1.0 or y < 0.0 or y > 1.0) return 0.0;
    var val = (1.0 - x) * (1.0 - y) * b + x * (1.0 - y) * b;
    val += (1.0 - x) * y * a;
    return 4.0 * (val + x * y * c) / (b + b + a + c);
}

fn triangleAngle(a: Vec3, b: Vec3) Float {
    const obtuse = triangleDot(a, b) < 0.0;
    const d = if (obtuse) a.add(b) else b.sub(a);
    const theta = 2.0 * m.cfSafeAsin(0.5 * m.cfSqrt(triangleDot(d, d)));
    return if (obtuse) types.pi - theta else theta;
}

fn triangleTangent(v: Vec3, axis: Vec3) Vec3 {
    const d = triangleDot(v, axis);
    return triangleUnit(v.sub(axis.scale(d)));
}

pub fn sampleSphericalTriangle(v: [3]Vec3, p: Vec3, u: Vec2, out_pdf: ?*Float) Vec3 {
    if (out_pdf) |op| op.* = 0.0;
    var a = v[0].sub(p);
    var b = v[1].sub(p);
    var c = v[2].sub(p);
    if (a.lenSq() == 0.0 or b.lenSq() == 0.0 or c.lenSq() == 0.0) return Vec3.zero();
    a = triangleUnit(a);
    b = triangleUnit(b);
    c = triangleUnit(c);

    var n_ab = Vec3.cross(a, b);
    var n_bc = Vec3.cross(b, c);
    var n_ca = Vec3.cross(c, a);
    if (n_ab.lenSq() == 0.0 or n_bc.lenSq() == 0.0 or n_ca.lenSq() == 0.0) return Vec3.zero();
    n_ab = triangleUnit(n_ab);
    n_bc = triangleUnit(n_bc);
    n_ca = triangleUnit(n_ca);

    const alpha = triangleAngle(n_ab, n_ca.neg());
    const beta = triangleAngle(n_bc, n_ab.neg());
    const g = triangleAngle(n_ca, n_bc.neg());

    const a_pi = alpha + beta + g;
    const ap_pi = (1.0 - u.x) * types.pi + u.x * a_pi;
    if (out_pdf) |op| {
        const area = a_pi - types.pi;
        op.* = if (area <= 0.0) 0.0 else (1.0 / area);
    }

    const alpha_cs = samp.azimuthDirection(alpha);
    const ap_cs = samp.azimuthDirection(ap_pi);
    const sin_alpha = alpha_cs.y;
    const cos_alpha = alpha_cs.x;
    const sin_phi = ap_cs.y * cos_alpha - ap_cs.x * sin_alpha;
    const cos_phi = ap_cs.x * cos_alpha + ap_cs.y * sin_alpha;
    const k1 = cos_phi + cos_alpha;
    const k2 = sin_phi - sin_alpha * triangleDot(a, b);
    const num = k2 + vm.diffOfProducts(k2, cos_phi, k1, sin_phi) * cos_alpha;
    const den = vm.sumOfProducts(k2, sin_phi, k1, cos_phi) * sin_alpha;
    var cos_bp = if (den != 0.0) types.fclamp(num / den, -1.0, 1.0) else 1.0;
    if (m.cfIsnan(cos_bp)) cos_bp = 1.0;

    const sin_bp = m.cfSafeSqrt(1.0 - cos_bp * cos_bp);
    var t = triangleTangent(c, a);
    const cp = a.scale(cos_bp).add(t.scale(sin_bp));
    const cos_theta = 1.0 - u.y * (1.0 - triangleDot(cp, b));
    const sin_theta = m.cfSafeSqrt(1.0 - cos_theta * cos_theta);
    t = triangleTangent(cp, b);
    const w = b.scale(cos_theta).add(t.scale(sin_theta));

    const e1 = v[1].sub(v[0]);
    const e2 = v[2].sub(v[0]);
    const s1 = Vec3.cross(w, e2);
    const divisor = triangleDot(s1, e1);
    if (divisor == 0.0) return Vec3.init(1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0);

    const inv_div = 1.0 / divisor;
    const s = p.sub(v[0]);
    var b1 = triangleDot(s, s1) * inv_div;
    var b2 = triangleDot(w, Vec3.cross(s, e1)) * inv_div;

    b1 = types.fclamp(b1, 0.0, 1.0);
    b2 = types.fclamp(b2, 0.0, 1.0);
    if (b1 + b2 > 1.0) {
        // v4's second division uses the updated first coordinate.
        b1 /= b1 + b2;
        b2 /= b1 + b2;
    }
    return Vec3.init(1.0 - b1 - b2, b1, b2);
}

pub fn invertSphericalTriangleSample(v: [3]Vec3, p: Vec3, w: Vec3) Vec2 {
    var a = v[0].sub(p);
    var b = v[1].sub(p);
    var c = v[2].sub(p);
    if (a.lenSq() == 0.0 or b.lenSq() == 0.0 or c.lenSq() == 0.0) return Vec2.init(0, 0);
    a = a.norm();
    b = b.norm();
    c = c.norm();

    var n_ab = Vec3.cross(a, b);
    var n_bc = Vec3.cross(b, c);
    var n_ca = Vec3.cross(c, a);
    if (n_ab.lenSq() == 0.0 or n_bc.lenSq() == 0.0 or n_ca.lenSq() == 0.0) return Vec2.init(0, 0);
    n_ab = n_ab.norm();
    n_bc = n_bc.norm();
    n_ca = n_ca.norm();

    const alpha = angleBetween(n_ab, n_ca.neg());
    const beta = angleBetween(n_bc, n_ab.neg());
    const g = angleBetween(n_ca, n_bc.neg());

    var cp = Vec3.cross(Vec3.cross(b, w), Vec3.cross(c, a)).norm();
    if (Vec3.dot(cp, a.add(c)) < 0.0) cp = cp.neg();

    var res_u0: Float = 0.0;
    if (Vec3.dot(a, cp) > @as(f32, 0.99999847691)) {
        res_u0 = 0.0;
    } else {
        var n_cpb = Vec3.cross(cp, b);
        var n_acp = Vec3.cross(a, cp);
        if (n_cpb.lenSq() == 0.0 or n_acp.lenSq() == 0.0) return Vec2.init(0.5, 0.5);
        n_cpb = n_cpb.norm();
        n_acp = n_acp.norm();
        const ap = alpha + angleBetween(n_ab, n_cpb) + angleBetween(n_acp, n_cpb.neg()) - types.pi;
        const area = alpha + beta + g - types.pi;
        res_u0 = if (area > 0.0) (ap / area) else 0.0;
    }

    const denom = 1.0 - Vec3.dot(cp, b);
    const res_u1 = if (denom != 0.0) ((1.0 - Vec3.dot(w, b)) / denom) else 0.0;
    return Vec2.init(types.fclamp(res_u0, 0.0, 1.0), types.fclamp(res_u1, 0.0, 1.0));
}

pub fn sampleSphericalRectangle(p_ref: Vec3, s: Vec3, ex: Vec3, ey: Vec3, u: Vec2, out_pdf: ?*Float) Vec3 {
    const exl = ex.len();
    const eyl = ey.len();
    if (exl == 0.0 or eyl == 0.0) {
        if (out_pdf) |op| op.* = 0.0;
        return s;
    }
    var r = Frame.fromXY(ex.div(exl), ey.div(eyl));
    const d_local = r.toLocal(s.sub(p_ref));
    var z0 = d_local.z;
    if (z0 > 0.0) {
        r.z = r.z.neg();
        z0 = -z0;
    }
    const x0 = d_local.x;
    const y0 = d_local.y;
    const x1 = x0 + exl;
    const y1 = y0 + eyl;

    const v00 = Vec3.init(x0, y0, z0);
    const v01 = Vec3.init(x0, y1, z0);
    const v10 = Vec3.init(x1, y0, z0);
    const v11 = Vec3.init(x1, y1, z0);
    const n0 = Vec3.cross(v00, v10).norm();
    const n1 = Vec3.cross(v10, v11).norm();
    const n2 = Vec3.cross(v11, v01).norm();
    const n3 = Vec3.cross(v01, v00).norm();
    const g0 = angleBetween(n0.neg(), n1);
    const g1 = angleBetween(n1.neg(), n2);
    const g2 = angleBetween(n2.neg(), n3);
    const g3 = angleBetween(n3.neg(), n0);

    const solid_angle = g0 + g1 + g2 + g3 - 2.0 * types.pi;
    if (solid_angle <= 0.0) {
        if (out_pdf) |op| op.* = 0.0;
        return s.add(ex.scale(u.x).add(ey.scale(u.y)));
    }
    if (out_pdf) |op| op.* = types.fmax(0.0, 1.0 / solid_angle);
    if (solid_angle < 1e-3) {
        return s.add(ex.scale(u.x).add(ey.scale(u.y)));
    }

    const b0 = n0.z;
    const b1 = n2.z;
    const au = u.x * (g0 + g1 - 2.0 * types.pi) + (u.x - 1.0) * (g2 + g3);
    const sc = m.cfSincos(au);
    const fu = (sc.c * b0 - b1) / sc.s;
    var cu = m.cfCopysign(1.0 / m.cfSqrt(fu * fu + b0 * b0), fu);
    cu = types.fclamp(cu, -types.one_minus_eps, types.one_minus_eps);

    var xu = -(cu * z0) / m.cfSafeSqrt(1.0 - cu * cu);
    xu = types.fclamp(xu, x0, x1);

    const dd = m.cfSqrt(xu * xu + z0 * z0);
    const h0 = y0 / m.cfSqrt(dd * dd + y0 * y0);
    const h1 = y1 / m.cfSqrt(dd * dd + y1 * y1);
    const hv = h0 + u.y * (h1 - h0);
    const hvsq = hv * hv;
    const yv = if (hvsq < 1.0 - 1e-6) ((hv * dd) / m.cfSqrt(1.0 - hvsq)) else y1;

    return p_ref.add(r.fromLocal(Vec3.init(xu, yv, z0)));
}

pub fn invertSphericalRectangleSample(p_ref: Vec3, s: Vec3, ex: Vec3, ey: Vec3, p_rect: Vec3) Vec2 {
    const exl = ex.len();
    const eyl = ey.len();
    if (exl == 0.0 or eyl == 0.0) return Vec2.init(0, 0);
    var r = Frame.fromXY(ex.div(exl), ey.div(eyl));
    const d_local = r.toLocal(s.sub(p_ref));
    var z0 = d_local.z;
    if (z0 > 0.0) {
        r.z = r.z.neg();
        z0 = -z0;
    }
    const z0sq = z0 * z0;
    const x0 = d_local.x;
    const y0 = d_local.y;
    const x1 = x0 + exl;
    const y1 = y0 + eyl;
    const y0sq = y0 * y0;
    const y1sq = y1 * y1;

    const v00 = Vec3.init(x0, y0, z0);
    const v01 = Vec3.init(x0, y1, z0);
    const v10 = Vec3.init(x1, y0, z0);
    const v11 = Vec3.init(x1, y1, z0);
    const n0 = Vec3.cross(v00, v10).norm();
    const n1 = Vec3.cross(v10, v11).norm();
    const n2 = Vec3.cross(v11, v01).norm();
    const n3 = Vec3.cross(v01, v00).norm();
    const g0 = angleBetween(n0.neg(), n1);
    const g1 = angleBetween(n1.neg(), n2);
    const g2 = angleBetween(n2.neg(), n3);
    const g3 = angleBetween(n3.neg(), n0);

    const b0 = n0.z;
    const b1 = n2.z;
    const b0sq = b0 * b0;
    const solid_angle: Float = @floatCast(@as(f64, @floatCast(g0)) + @as(f64, @floatCast(g1)) +
        @as(f64, @floatCast(g2)) + @as(f64, @floatCast(g3)) - 2.0 * @as(f64, types.pi));
    if (solid_angle < 1e-3) {
        const pq = p_rect.sub(s);
        return Vec2.init(Vec3.dot(pq, ex) / ex.lenSq(), Vec3.dot(pq, ey) / ey.lenSq());
    }

    const v = r.toLocal(p_rect.sub(p_ref));
    var xu = types.fclamp(v.x, x0, x1);
    const yv = v.y;
    if (xu == 0.0) xu = 1e-10;

    const invcusq = 1.0 + z0sq / (xu * xu);
    const fusq = invcusq - b0sq;
    const fu = m.cfCopysign(m.cfSafeSqrt(fusq), xu);
    const sq = m.cfSafeSqrt(vm.diffOfProducts(b0, b0, b1, b1) + fusq);
    var au = m.cfAtan2(-(b1 * fu) - m.cfCopysign(b0 * sq, fu * b0), b0 * b1 - sq * m.cfFabs(fu));
    if (au > 0.0) au -= 2.0 * types.pi;
    if (fu == 0.0) au = types.pi;
    const res_u0 = (au + g2 + g3) / solid_angle;

    const ddsq = xu * xu + z0sq;
    const dd = m.cfSqrt(ddsq);
    const h0 = y0 / m.cfSqrt(ddsq + y0sq);
    const h1 = y1 / m.cfSqrt(ddsq + y1sq);
    const yvsq = yv * yv;
    const dh = h0 - h1;
    const dh2 = dh * dh;
    if (dh2 == 0.0) return Vec2.init(types.fclamp(res_u0, 0.0, 1.0), 0.5);

    const term0 = vm.diffOfProducts(h0, h0, h0, h1);
    const term1 = m.cfFabs(dh) * m.cfSqrt(yvsq * (ddsq + yvsq)) / (ddsq + yvsq);
    const uy_0 = (term0 - term1) / dh2;
    const uy_1 = (term0 + term1) / dh2;

    const hv0 = types.flerp(uy_0, h0, h1);
    const hv1 = types.flerp(uy_1, h0, h1);
    const yz0 = (hv0 * dd) / m.cfSafeSqrt(1.0 - hv0 * hv0);
    const yz1 = (hv1 * dd) / m.cfSafeSqrt(1.0 - hv1 * hv1);

    const res_u1 = if (m.cfFabs(yz0 - yv) < m.cfFabs(yz1 - yv)) uy_0 else uy_1;
    return Vec2.init(types.fclamp(res_u0, 0.0, 1.0), res_u1);
}

pub fn invertBilinear(p: Vec2, vert: [4]Vec2) Vec2 {
    const a = vert[0];
    const b = vert[1];
    const c = vert[3];
    const d = vert[2];
    const e = b.sub(a);
    const f = d.sub(a);
    const g = a.sub(b).add(c.sub(d));
    const h = p.sub(a);

    const k2 = vm.diffOfProducts(g.x, f.y, g.y, f.x);
    const k1 = vm.diffOfProducts(e.x, f.y, e.y, f.x) + vm.diffOfProducts(h.x, g.y, h.y, g.x);
    const k0 = vm.diffOfProducts(h.x, e.y, h.y, e.x);

    if (m.cfFabs(k2) < 0.001) {
        if (k1 == 0.0) return Vec2.init(0, 0);
        const dx = e.x * k1 - g.x * k0;
        if (m.cfFabs(dx) < 1e-5) {
            const dy = e.y * k1 - g.y * k0;
            return Vec2.init(if (dy != 0.0) ((h.y * k1 + f.y * k0) / dy) else 0.0, -k0 / k1);
        }
        return Vec2.init((h.x * k1 + f.x * k0) / dx, -k0 / k1);
    }

    const roots = vm.quadratic(k2, k1, k0) orelse return Vec2.init(0, 0);
    const v0 = roots.t0;
    const v1 = roots.t1;

    const den0 = e.x + g.x * v0;
    const param_u = if (m.cfFabs(den0) > 1e-8)
        ((h.x - f.x * v0) / den0)
    else
        vm.safeDiv(h.y - f.y * v0, e.y + g.y * v0);
    if (param_u < 0.0 or param_u > 1.0 or v0 < 0.0 or v0 > 1.0) {
        const den1 = e.x + g.x * v1;
        const param_u1 = if (m.cfFabs(den1) > 1e-8)
            ((h.x - f.x * v1) / den1)
        else
            vm.safeDiv(h.y - f.y * v1, e.y + g.y * v1);
        return Vec2.init(param_u1, v1);
    }
    return Vec2.init(param_u, v0);
}

pub fn rotateFromTo(from: Vec3, to: Vec3) Transform {
    const refl: Vec3 = if (m.cfFabs(from.x) < 0.72 and m.cfFabs(to.x) < 0.72)
        Vec3.init(1.0, 0.0, 0.0)
    else if (m.cfFabs(from.y) < 0.72 and m.cfFabs(to.y) < 0.72)
        Vec3.init(0.0, 1.0, 0.0)
    else
        Vec3.init(0.0, 0.0, 1.0);

    const u = refl.sub(from);
    const v = refl.sub(to);
    const uu = Vec3.dot(u, u);
    const vv = Vec3.dot(v, v);
    const uv = Vec3.dot(u, v);
    if (uu == 0.0 or vv == 0.0) return Transform.identity();

    const ua = [3]Float{ u.x, u.y, u.z };
    const va = [3]Float{ v.x, v.y, v.z };
    var r = Mat4.identity();
    for (0..3) |row| {
        for (0..3) |col| {
            const delta: Float = if (row == col) 1.0 else 0.0;
            r.m[row][col] = delta - (2.0 / uu) * ua[row] * ua[col] -
                (2.0 / vv) * va[row] * va[col] +
                (4.0 * uv / (uu * vv)) * va[row] * ua[col];
        }
    }
    return .{ .m = r, .m_inv = r.transpose(), .swaps_handedness = false };
}

pub fn siInitGeom(
    si: *SurfaceInteraction,
    p: Vec3,
    p_err: Vec3,
    uv: Vec2,
    wo: Vec3,
    dpdu: Vec3,
    dpdv: Vec3,
    dndu: Vec3,
    dndv: Vec3,
    time: Float,
    flip_normal: bool,
    face_index: i32,
) void {
    si.* = .{};
    si.p = p;
    si.p_err = p_err;
    si.uv = uv;
    si.wo = wo.interactionNorm();
    si.dpdu = dpdu;
    si.dpdv = dpdv;
    si.dndu = dndu;
    si.dndv = dndv;
    si.time = time;
    si.face_index = face_index;
    si.material_id = -1;
    si.area_light_id = -1;
    si.medium_inside = -1;
    si.medium_outside = -1;

    var n = Vec3.directionCross(dpdu, dpdv).interactionNorm();
    if (flip_normal) n = n.neg();
    si.n = n;
    si.shading.n = n;
    si.shading.dpdu = dpdu;
    si.shading.dpdv = dpdv;
    si.shading.dndu = dndu;
    si.shading.dndv = dndv;
}

pub fn siSetShadingGeometry(
    si: *SurfaceInteraction,
    ns: Vec3,
    dpdus: Vec3,
    dpdvs: Vec3,
    dndus: Vec3,
    dndvs: Vec3,
    orientation_is_authoritative: bool,
) void {
    si.shading.n = ns;
    if (orientation_is_authoritative) {
        si.n = si.n.faceForward(si.shading.n);
    } else {
        si.shading.n = si.shading.n.faceForward(si.n);
    }

    si.setShadingTangents(dpdus, dpdvs);
    si.shading.dndu = dndus;
    si.shading.dndv = dndvs;
}

// ============================================================================
// 3. Exact pbrt-v4 Interval Arithmetic (for Sphere & Cylinder Quadrics)
// ============================================================================

pub const Interval = struct {
    lo: Float = 0,
    hi: Float = 0,

    pub inline fn exact(v: Float) Interval {
        return .{ .lo = v, .hi = v };
    }

    pub inline fn fromErr(v: Float, err: Float) Interval {
        if (err == 0.0) return .{ .lo = v, .hi = v };
        return .{ .lo = vm.nextFloatDown(v - err), .hi = vm.nextFloatUp(v + err) };
    }

    pub inline fn mid(self: Interval) Float {
        return 0.5 * (self.lo + self.hi);
    }

    pub inline fn width(self: Interval) Float {
        return self.hi - self.lo;
    }

    pub inline fn neg(self: Interval) Interval {
        return .{ .lo = -self.hi, .hi = -self.lo };
    }

    pub inline fn add(a: Interval, b: Interval) Interval {
        if (a.lo == 0.0 and a.hi == 0.0 and b.lo == 0.0 and b.hi == 0.0) {
            return .{ .lo = 0.0, .hi = 0.0 };
        }
        return .{ .lo = vm.nextFloatDown(a.lo + b.lo), .hi = vm.nextFloatUp(a.hi + b.hi) };
    }

    pub inline fn sub(a: Interval, b: Interval) Interval {
        if (a.lo == 0.0 and a.hi == 0.0 and b.lo == 0.0 and b.hi == 0.0) {
            return .{ .lo = 0.0, .hi = 0.0 };
        }
        return .{ .lo = vm.nextFloatDown(a.lo - b.hi), .hi = vm.nextFloatUp(a.hi - b.lo) };
    }

    pub inline fn mul(a: Interval, b: Interval) Interval {
        if ((a.lo == 0.0 and a.hi == 0.0) or (b.lo == 0.0 and b.hi == 0.0)) {
            return .{ .lo = 0.0, .hi = 0.0 };
        }
        if (!types.float_as_double) {
            const va = Float4{ a.lo, a.hi, a.lo, a.hi };
            const vb = Float4{ b.lo, b.lo, b.hi, b.hi };
            const vp = va * vb;
            return .{ .lo = vm.nextFloatDown(v4Hmin(vp)), .hi = vm.nextFloatUp(v4Hmax(vp)) };
        } else {
            const p0 = a.lo * b.lo;
            const p1 = a.hi * b.lo;
            const p2 = a.lo * b.hi;
            const p3 = a.hi * b.hi;
            const lo = types.fmin(types.fmin(p0, p1), types.fmin(p2, p3));
            const hi = types.fmax(types.fmax(p0, p1), types.fmax(p2, p3));
            return .{ .lo = vm.nextFloatDown(lo), .hi = vm.nextFloatUp(hi) };
        }
    }

    pub inline fn scale(s: Float, a: Interval) Interval {
        if (s == 0.0 or (a.lo == 0.0 and a.hi == 0.0)) {
            return .{ .lo = 0.0, .hi = 0.0 };
        }
        if (s > 0.0) {
            return .{ .lo = vm.nextFloatDown(s * a.lo), .hi = vm.nextFloatUp(s * a.hi) };
        }
        return .{ .lo = vm.nextFloatDown(s * a.hi), .hi = vm.nextFloatUp(s * a.lo) };
    }

    pub inline fn div(a: Interval, b: Interval) Interval {
        if (b.lo <= 0.0 and b.hi >= 0.0) {
            return .{ .lo = -types.inf, .hi = types.inf };
        }
        if (!types.float_as_double) {
            const va = Float4{ a.lo, a.hi, a.lo, a.hi };
            const vb = Float4{ b.lo, b.lo, b.hi, b.hi };
            const vq = va / vb;
            return .{ .lo = vm.nextFloatDown(v4Hmin(vq)), .hi = vm.nextFloatUp(v4Hmax(vq)) };
        } else {
            const q0 = a.lo / b.lo;
            const q1 = a.hi / b.lo;
            const q2 = a.lo / b.hi;
            const q3 = a.hi / b.hi;
            const lo = types.fmin(types.fmin(q0, q1), types.fmin(q2, q3));
            const hi = types.fmax(types.fmax(q0, q1), types.fmax(q2, q3));
            return .{ .lo = vm.nextFloatDown(lo), .hi = vm.nextFloatUp(hi) };
        }
    }

    pub inline fn sqr(a: Interval) Interval {
        if (a.lo == 0.0 and a.hi == 0.0) return .{ .lo = 0.0, .hi = 0.0 };
        var alow = m.cfFabs(a.lo);
        var ahigh = m.cfFabs(a.hi);
        if (alow > ahigh) {
            const tmp = alow;
            alow = ahigh;
            ahigh = tmp;
        }
        if (a.lo <= 0.0 and a.hi >= 0.0) {
            return .{ .lo = 0.0, .hi = vm.nextFloatUp(ahigh * ahigh) };
        }
        return .{ .lo = vm.nextFloatDown(alow * alow), .hi = vm.nextFloatUp(ahigh * ahigh) };
    }

    pub inline fn sqrt(a: Interval) Interval {
        const lo: Float = if (a.lo <= 0.0) 0.0 else vm.nextFloatDown(m.cfSqrt(a.lo));
        const hi: Float = if (a.hi <= 0.0) 0.0 else vm.nextFloatUp(m.cfSqrt(a.hi));
        return .{ .lo = lo, .hi = hi };
    }
};

pub const Vec3Interval = struct {
    x: Interval,
    y: Interval,
    z: Interval,
};

fn xfInvPointIv(t: *const Transform, p: Vec3) Vec3Interval {
    const mat = &t.m_inv;
    const xp = (mat.m[0][0] * p.x + mat.m[0][1] * p.y) + (mat.m[0][2] * p.z + mat.m[0][3]);
    const yp = (mat.m[1][0] * p.x + mat.m[1][1] * p.y) + (mat.m[1][2] * p.z + mat.m[1][3]);
    const zp = (mat.m[2][0] * p.x + mat.m[2][1] * p.y) + (mat.m[2][2] * p.z + mat.m[2][3]);
    const wp = (mat.m[3][0] * p.x + mat.m[3][1] * p.y) + (mat.m[3][2] * p.z + mat.m[3][3]);
    const g3 = vm.gamma(3);
    const ex = g3 * (m.cfFabs(mat.m[0][0] * p.x) + m.cfFabs(mat.m[0][1] * p.y) +
        m.cfFabs(mat.m[0][2] * p.z) + m.cfFabs(mat.m[0][3]));
    const ey = g3 * (m.cfFabs(mat.m[1][0] * p.x) + m.cfFabs(mat.m[1][1] * p.y) +
        m.cfFabs(mat.m[1][2] * p.z) + m.cfFabs(mat.m[1][3]));
    const ez = g3 * (m.cfFabs(mat.m[2][0] * p.x) + m.cfFabs(mat.m[2][1] * p.y) +
        m.cfFabs(mat.m[2][2] * p.z) + m.cfFabs(mat.m[2][3]));
    // Round both endpoints before dividing. Even an affine inverse can
    // have a homogeneous coordinate one step away from one.
    var result = Vec3Interval{
        .x = Interval.fromErr(xp, ex),
        .y = Interval.fromErr(yp, ey),
        .z = Interval.fromErr(zp, ez),
    };
    if (wp != 1.0) {
        const w = Interval.exact(wp);
        result.x = result.x.div(w);
        result.y = result.y.div(w);
        result.z = result.z.div(w);
    }
    return result;
}

fn xfInvVecIv(t: *const Transform, v: Vec3) Vec3Interval {
    const mat = &t.m_inv;
    const xv = mat.m[0][0] * v.x + mat.m[0][1] * v.y + mat.m[0][2] * v.z;
    const yv = mat.m[1][0] * v.x + mat.m[1][1] * v.y + mat.m[1][2] * v.z;
    const zv = mat.m[2][0] * v.x + mat.m[2][1] * v.y + mat.m[2][2] * v.z;
    const g3 = vm.gamma(3);
    const ex = g3 * (m.cfFabs(mat.m[0][0] * v.x) + m.cfFabs(mat.m[0][1] * v.y) + m.cfFabs(mat.m[0][2] * v.z));
    const ey = g3 * (m.cfFabs(mat.m[1][0] * v.x) + m.cfFabs(mat.m[1][1] * v.y) + m.cfFabs(mat.m[1][2] * v.z));
    const ez = g3 * (m.cfFabs(mat.m[2][0] * v.x) + m.cfFabs(mat.m[2][1] * v.y) + m.cfFabs(mat.m[2][2] * v.z));
    return .{
        .x = Interval.fromErr(xv, ex),
        .y = Interval.fromErr(yv, ey),
        .z = Interval.fromErr(zv, ez),
    };
}

/// Outward-rounded Point3fi bounds matching v4's midpoint and half-width readback.
pub inline fn roundHitBounds(p: *Vec3, err: *Vec3) void {
    const x = Interval.fromErr(p.x, err.x);
    const y = Interval.fromErr(p.y, err.y);
    const z = Interval.fromErr(p.z, err.z);
    p.* = Vec3.init(x.mid(), y.mid(), z.mid());
    err.* = Vec3.init(x.hi - x.lo, y.hi - y.lo, z.hi - z.lo).scale(0.5);
}

// ============================================================================
// 4. Triangle Mesh & Watertight Woop-Benthin-Wald Intersection
// ============================================================================

pub const TriangleMesh = struct {
    p: []Vec3 = &.{}, // n_verts (render-space); empty if positions dropped for compact_meshes
    n: ?[]Vec3 = null, // n_verts or null
    s: ?[]Vec3 = null, // n_verts or null
    uv: ?[]Vec2 = null, // n_verts or null
    indices: []i32 = &.{}, // 3 * n_tris
    face_indices: ?[]i32 = null, // n_tris or null
    n_verts: i32 = 0,
    n_tris: i32 = 0,
    reverse_orientation: bool = false,
    transform_swaps_handedness: bool = false,
    positions_dropped: bool = false,

    pub fn deinit(self: *TriangleMesh, allocator: std.mem.Allocator) void {
        if (self.p.len > 0) allocator.free(self.p);
        if (self.n) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.s) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.uv) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.indices.len > 0) allocator.free(self.indices);
        if (self.face_indices) |arr| if (arr.len > 0) allocator.free(arr);
        self.* = .{};
    }

    /// Releases render-space positions after BVH Tri8 packing (compact_meshes mode).
    /// `triangleInteractionFromVertices` remains valid using vertices unpacked from Tri8.
    pub fn dropPositions(self: *TriangleMesh, allocator: std.mem.Allocator) void {
        if (self.p.len > 0) {
            allocator.free(self.p);
            self.p = &.{};
        }
        self.positions_dropped = true;
    }

    pub inline fn hasPositions(self: *const TriangleMesh) bool {
        return self.p.len > 0 and !self.positions_dropped;
    }

    pub fn fromTriQuad(
        allocator: std.mem.Allocator,
        tq: *const TriQuadMesh,
        render_from_obj: ?*const Transform,
        reverse_orientation: bool,
    ) !TriangleMesh {
        if (tq.n_verts <= 0 or tq.n_tris <= 0 or tq.p.len == 0 or tq.tri_indices.len == 0) {
            return error.InvalidMesh;
        }
        const id = Transform.identity();
        const xf = render_from_obj orelse &id;

        const nv: usize = @intCast(tq.n_verts);
        const nt: usize = @intCast(tq.n_tris);
        var mesh = TriangleMesh{
            .n_verts = tq.n_verts,
            .n_tris = tq.n_tris,
            .reverse_orientation = reverse_orientation,
            .transform_swaps_handedness = xf.swaps_handedness,
        };
        errdefer mesh.deinit(allocator);

        mesh.p = try allocator.alloc(Vec3, nv);
        for (0..nv) |idx| {
            const po = Vec3.init(tq.p[3 * idx + 0], tq.p[3 * idx + 1], tq.p[3 * idx + 2]);
            mesh.p[idx] = xf.applyPoint(po);
        }

        mesh.indices = try allocator.alloc(i32, nt * 3);
        @memcpy(mesh.indices, tq.tri_indices[0 .. nt * 3]);

        if (tq.n) |tq_n| {
            const normals = try allocator.alloc(Vec3, nv);
            for (0..nv) |idx| {
                const no = Vec3.init(tq_n[3 * idx + 0], tq_n[3 * idx + 1], tq_n[3 * idx + 2]);
                var nw = xf.applyNormal(no);
                if (reverse_orientation) nw = nw.neg();
                normals[idx] = nw;
            }
            mesh.n = normals;
        }

        if (tq.uv) |tq_uv| {
            const uvs = try allocator.alloc(Vec2, nv);
            for (0..nv) |idx| {
                uvs[idx] = Vec2.init(tq_uv[2 * idx + 0], tq_uv[2 * idx + 1]);
            }
            mesh.uv = uvs;
        }

        if (tq.tri_face_indices) |tfi| {
            const fi = try allocator.alloc(i32, nt);
            @memcpy(fi, tfi[0..nt]);
            mesh.face_indices = fi;
        }

        return mesh;
    }
};

pub const TriHit = struct {
    b0: Float = 0,
    b1: Float = 0,
    b2: Float = 0,
    t: Float = 0,
};

pub fn triangleBounds(mesh: *const TriangleMesh, tri_idx: i32) Bounds3 {
    const base: usize = @intCast(tri_idx * 3);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    return Bounds3.init(mesh.p[v0], mesh.p[v1]).unionPt(mesh.p[v2]);
}

pub fn triangleNormalBounds(mesh: *const TriangleMesh, tri_idx: i32) DirectionCone {
    const base: usize = @intCast(tri_idx * 3);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const p0 = mesh.p[v0];
    const p1 = mesh.p[v1];
    const p2 = mesh.p[v2];
    var n = Vec3.directionCross(p1.sub(p0), p2.sub(p0)).norm();
    if (mesh.n) |normals| {
        const ns = normals[v0].add(normals[v1]).add(normals[v2]);
        if (ns.lenSq() > 0.0) n = n.faceForward(ns);
    } else if (mesh.reverse_orientation != mesh.transform_swaps_handedness) {
        n = n.neg();
    }
    return DirectionCone.fromDir(n);
}

pub fn triangleAreaFromVertices(p0: Vec3, p1: Vec3, p2: Vec3) Float {
    var exponent: i32 = undefined;
    const normal = Vec3.scaledCross(p1.sub(p0), p2.sub(p0), &exponent);
    const area = 0.5 * normal.len();
    return if (exponent == 0) area else m.cfLdexp(area, exponent);
}

pub fn triangleArea(mesh: *const TriangleMesh, tri_idx: i32) Float {
    const base: usize = @intCast(tri_idx * 3);
    const p0 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p1 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p2 = mesh.p[@intCast(mesh.indices[base + 2])];
    return triangleAreaFromVertices(p0, p1, p2);
}

pub fn triangleSolidAngle(mesh: *const TriangleMesh, tri_idx: i32, p: Vec3) Float {
    const base: usize = @intCast(tri_idx * 3);
    const p0 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p1 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p2 = mesh.p[@intCast(mesh.indices[base + 2])];
    return sphericalTriangleArea(
        p0.sub(p).norm(),
        p1.sub(p).norm(),
        p2.sub(p).norm(),
    );
}

// Recover the local coordinates lost when translation rounds all three
// vertices to the same position before the ray shear cancels that offset.
fn triangleProjectResidual(p: Vec3, o: Vec3, k: i32, kz: i32, dx: Float, dz: Float) Float {
    const a = p.comp(k);
    const b = -o.comp(k);
    const x = a + b;
    const xd = x - a;
    const xe = (a - (x - xd)) + (b - xd);
    const c = p.comp(kz);
    const d = -o.comp(kz);
    const z = c + d;
    const zd = z - c;
    const ze = (c - (z - zd)) + (d - zd);
    return (vm.diffOfProducts(x, dz, z, dx) + vm.diffOfProducts(xe, dz, ze, dx)) / dz;
}

inline fn triangleProjectAxis(ray: Ray, p0: Vec3, p1: Vec3, p2: Vec3, k: i32, kz: i32, values: Vec3) Vec3 {
    var v = values;
    var extent = v.abs().maxComp();
    if (extent == 0 and ray.d.comp(k) != 0 and m.cfIsfinite(ray.d.comp(kz))) {
        const z = std.math.frexp(ray.d.comp(kz));
        const dx = m.cfLdexp(ray.d.comp(k), -z.exponent);
        v = Vec3.init(
            triangleProjectResidual(p0, ray.o, k, kz, dx, z.significand),
            triangleProjectResidual(p1, ray.o, k, kz, dx, z.significand),
            triangleProjectResidual(p2, ray.o, k, kz, dx, z.significand),
        );
        extent = v.abs().maxComp();
    }
    const scale = vm.geometryScale(extent);
    return if (scale == 1) v else Vec3.init(v.x / scale, v.y / scale, v.z / scale);
}

pub fn intersectTriangleRaw(ray: Ray, t_max: Float, p0: Vec3, p1: Vec3, p2: Vec3) ?TriHit {
    if (Vec3.directionCross(p2.sub(p0), p1.sub(p0)).lenSq() == 0.0) return null;
    if (!(t_max > 0.0)) return null;

    const p0t = p0.sub(ray.o);
    const p1t = p1.sub(ray.o);
    const p2t = p2.sub(ray.o);

    const kz = ray.d.abs().maxDim();
    const kx: i32 = if (kz == 2) 0 else kz + 1;
    const ky: i32 = if (kx == 2) 0 else kx + 1;

    const dx = ray.d.comp(kx);
    const dy = ray.d.comp(ky);
    const dz = ray.d.comp(kz);
    if (dz == 0.0 or m.cfIsnan(dx) or m.cfIsnan(dy) or m.cfIsnan(dz)) return null;

    const sx = -dx / dz;
    const sy = -dy / dz;
    const sz = 1.0 / dz;

    const p0z0 = p0t.comp(kz);
    const p1z0 = p1t.comp(kz);
    const p2z0 = p2t.comp(kz);
    const x = triangleProjectAxis(ray, p0, p1, p2, kx, kz, Vec3.init(
        p0t.comp(kx) + sx * p0z0,
        p1t.comp(kx) + sx * p1z0,
        p2t.comp(kx) + sx * p2z0,
    ));
    const y = triangleProjectAxis(ray, p0, p1, p2, ky, kz, Vec3.init(
        p0t.comp(ky) + sy * p0z0,
        p1t.comp(ky) + sy * p1z0,
        p2t.comp(ky) + sy * p2z0,
    ));
    const p0x = x.x;
    const p1x = x.y;
    const p2x = x.z;
    const p0y = y.x;
    const p1y = y.y;
    const p2y = y.z;

    var e0 = vm.diffOfProducts(p1x, p2y, p1y, p2x);
    var e1 = vm.diffOfProducts(p2x, p0y, p2y, p0x);
    var e2 = vm.diffOfProducts(p0x, p1y, p0y, p1x);

    if (!types.float_as_double) {
        if (e0 == 0.0 or e1 == 0.0 or e2 == 0.0) {
            e0 = @floatCast(@as(f64, @floatCast(p2y)) * @as(f64, @floatCast(p1x)) -
                @as(f64, @floatCast(p2x)) * @as(f64, @floatCast(p1y)));
            e1 = @floatCast(@as(f64, @floatCast(p0y)) * @as(f64, @floatCast(p2x)) -
                @as(f64, @floatCast(p0x)) * @as(f64, @floatCast(p2y)));
            e2 = @floatCast(@as(f64, @floatCast(p1y)) * @as(f64, @floatCast(p0x)) -
                @as(f64, @floatCast(p1x)) * @as(f64, @floatCast(p0y)));
        }
    }

    if ((e0 < 0.0 or e1 < 0.0 or e2 < 0.0) and (e0 > 0.0 or e1 > 0.0 or e2 > 0.0)) return null;
    const det = e0 + e1 + e2;
    if (det == 0.0) return null;

    const p0z = sz * p0z0;
    const p1z = sz * p1z0;
    const p2z = sz * p2z0;
    const t_scaled = e0 * p0z + e1 * p1z + e2 * p2z;
    if (det < 0.0) {
        if (t_scaled >= 0.0 or t_scaled < t_max * det) return null;
    } else {
        if (t_scaled <= 0.0 or t_scaled > t_max * det) return null;
    }

    const inv_det = 1.0 / det;
    const b0 = e0 * inv_det;
    const b1 = e1 * inv_det;
    const b2 = e2 * inv_det;
    const t = t_scaled * inv_det;

    // Exact pbrt-v4 conservative t > deltaT self-intersection guard
    const max_zt = types.fmax(m.cfFabs(p0z), types.fmax(m.cfFabs(p1z), m.cfFabs(p2z)));
    const delta_z = vm.gamma(3) * max_zt;
    const max_xt = types.fmax(m.cfFabs(p0x), types.fmax(m.cfFabs(p1x), m.cfFabs(p2x)));
    const max_yt = types.fmax(m.cfFabs(p0y), types.fmax(m.cfFabs(p1y), m.cfFabs(p2y)));
    const delta_x = vm.gamma(5) * (max_xt + max_zt);
    const delta_y = vm.gamma(5) * (max_yt + max_zt);
    const delta_e = 2.0 * (vm.gamma(2) * max_xt * max_yt + delta_y * max_xt + delta_x * max_yt);
    const max_e = types.fmax(m.cfFabs(e0), types.fmax(m.cfFabs(e1), m.cfFabs(e2)));
    const delta_t = 3.0 * (vm.gamma(3) * max_e * max_zt + delta_e * max_zt + delta_z * max_e) * m.cfFabs(inv_det);
    // A positive lower bound on all three axial depths also suffices.
    if (!(t > delta_t or (t > 0 and @min(p0z, p1z, p2z) > delta_z))) return null;

    return .{ .b0 = b0, .b1 = b1, .b2 = b2, .t = t };
}

// Both the sampled point and error come from the rounded Point3fi.
pub fn blpRoundPoint(p00: Vec3, p10: Vec3, p01: Vec3, p11: Vec3, point: *Vec3) Vec3 {
    var err = p00.abs().add(p01.abs()).add(p10.abs()).add(p11.abs()).scale(vm.gamma(6));
    roundHitBounds(point, &err);
    return err;
}

pub fn triangleSamplePoint(p0: Vec3, p1: Vec3, p2: Vec3, b: Vec3, point: *Vec3, err: *Vec3) void {
    const s0 = p0.scale(b.x);
    const s1 = p1.scale(b.y);
    const p01 = s0.add(s1);
    point.* = p01.add(p2.scale(b.z));
    // Error estimate uses the reconstructed weight (1 - b.x - b.y), not sampled b.z.
    const s2 = p2.scale(1.0 - b.x - b.y);
    err.* = s0.abs().add(s1.abs()).add(s2.abs()).scale(vm.gamma(6));
    roundHitBounds(point, err);
}

pub fn triangleInteractionFromVertices(
    mesh: *const TriangleMesh,
    tri_idx: i32,
    p0: Vec3,
    p1: Vec3,
    p2: Vec3,
    hit: TriHit,
    time: Float,
    wo: Vec3,
) SurfaceInteraction {
    const base: usize = @intCast(tri_idx * 3);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);

    const uv: [3]Vec2 = if (mesh.uv) |uvs|
        .{ uvs[v0], uvs[v1], uvs[v2] }
    else
        .{ Vec2.init(0.0, 0.0), Vec2.init(1.0, 0.0), Vec2.init(1.0, 1.0) };

    const duv02 = uv[0].sub(uv[2]);
    const duv12 = uv[1].sub(uv[2]);
    const dp02 = p0.sub(p2);
    const dp12 = p1.sub(p2);
    const det = vm.diffOfProducts(duv02.x, duv12.y, duv02.y, duv12.x);

    var dpdu = Vec3.zero();
    var dpdv = Vec3.zero();
    const degen_uv = m.cfFabs(det) < 1e-9;
    if (!degen_uv) {
        const inv_det = 1.0 / det;
        dpdu = Vec3.init(
            vm.diffOfProducts(duv12.y, dp02.x, duv02.y, dp12.x) * inv_det,
            vm.diffOfProducts(duv12.y, dp02.y, duv02.y, dp12.y) * inv_det,
            vm.diffOfProducts(duv12.y, dp02.z, duv02.y, dp12.z) * inv_det,
        );
        dpdv = Vec3.init(
            vm.diffOfProducts(duv02.x, dp12.x, duv12.x, dp02.x) * inv_det,
            vm.diffOfProducts(duv02.x, dp12.y, duv12.x, dp02.y) * inv_det,
            vm.diffOfProducts(duv02.x, dp12.z, duv12.x, dp02.z) * inv_det,
        );
    }
    if (degen_uv or Vec3.directionCross(dpdu, dpdv).lenSq() == 0.0) {
        var ng = Vec3.directionCross(p2.sub(p0), p1.sub(p0));
        if (ng.lenSq() == 0.0) {
            const ax: f64 = @as(f64, @floatCast(p2.x)) - @as(f64, @floatCast(p0.x));
            const ay: f64 = @as(f64, @floatCast(p2.y)) - @as(f64, @floatCast(p0.y));
            const az: f64 = @as(f64, @floatCast(p2.z)) - @as(f64, @floatCast(p0.z));
            const bx: f64 = @as(f64, @floatCast(p1.x)) - @as(f64, @floatCast(p0.x));
            const by: f64 = @as(f64, @floatCast(p1.y)) - @as(f64, @floatCast(p0.y));
            const bz: f64 = @as(f64, @floatCast(p1.z)) - @as(f64, @floatCast(p0.z));
            ng = Vec3.init(
                @floatCast(ay * bz - az * by),
                @floatCast(az * bx - ax * bz),
                @floatCast(ax * by - ay * bx),
            );
        }
        const cs = vm.coordinateSystem(ng.norm());
        dpdu = cs.v2;
        dpdv = cs.v3;
    }

    const s0 = p0.scale(hit.b0);
    const s1 = p1.scale(hit.b1);
    const s2 = p2.scale(hit.b2);
    var p_hit = s0.add(s1).add(s2);
    var p_err = s0.abs().add(s1.abs()).add(s2.abs()).scale(vm.gamma(7));
    roundHitBounds(&p_hit, &p_err);

    const uv_hit = Vec2.init(
        hit.b0 * uv[0].x + hit.b1 * uv[1].x + hit.b2 * uv[2].x,
        hit.b0 * uv[0].y + hit.b1 * uv[1].y + hit.b2 * uv[2].y,
    );

    const flip_normal = mesh.reverse_orientation != mesh.transform_swaps_handedness;
    const face_index: i32 = if (mesh.face_indices) |fi| fi[@intCast(tri_idx)] else 0;

    var out_si: SurfaceInteraction = undefined;
    siInitGeom(&out_si, p_hit, p_err, uv_hit, wo, dpdu, dpdv, Vec3.zero(), Vec3.zero(), time, flip_normal, face_index);

    // Exact v4 geometric normal override from Cross(dp02, dp12)
    var gn = Vec3.directionCross(dp02, dp12).interactionNorm();
    if (flip_normal) gn = gn.neg();
    out_si.n = gn;
    out_si.shading.n = gn;

    if (mesh.n != null or mesh.s != null) {
        var ns: Vec3 = out_si.n;
        if (mesh.n) |normals| {
            const n_interp = normals[v0].scale(hit.b0).add(normals[v1].scale(hit.b1)).add(normals[v2].scale(hit.b2));
            ns = if (n_interp.lenSq() > 0.0) n_interp.norm() else out_si.n;
        }

        var ss: Vec3 = out_si.dpdu;
        if (mesh.s) |tangents| {
            const s_interp = tangents[v0].scale(hit.b0).add(tangents[v1].scale(hit.b1)).add(tangents[v2].scale(hit.b2));
            if (s_interp.lenSq() > 0.0) ss = s_interp;
        }

        var ts = Vec3.cross(ns, ss);
        if (ts.lenSq() > 0.0) {
            ss = Vec3.cross(ts, ns);
        } else {
            const cs = vm.coordinateSystem(ns);
            ss = cs.v2;
            ts = cs.v3;
        }

        var dndu = Vec3.zero();
        var dndv = Vec3.zero();
        if (mesh.n) |normals| {
            const dn1 = normals[v0].sub(normals[v2]);
            const dn2 = normals[v1].sub(normals[v2]);
            if (degen_uv) {
                const dn = Vec3.cross(normals[v2].sub(normals[v0]), normals[v1].sub(normals[v0]));
                if (dn.lenSq() > 0.0) {
                    // Preserve the magnitude of the normal differences as in v4.
                    const cs = vm.coordinateSystem(dn);
                    dndu = cs.v2;
                    dndv = cs.v3;
                }
            } else {
                const inv_det = 1.0 / det;
                dndu = Vec3.init(
                    vm.diffOfProducts(duv12.y, dn1.x, duv02.y, dn2.x) * inv_det,
                    vm.diffOfProducts(duv12.y, dn1.y, duv02.y, dn2.y) * inv_det,
                    vm.diffOfProducts(duv12.y, dn1.z, duv02.y, dn2.z) * inv_det,
                );
                dndv = Vec3.init(
                    vm.diffOfProducts(duv02.x, dn2.x, duv12.x, dn1.x) * inv_det,
                    vm.diffOfProducts(duv02.x, dn2.y, duv12.x, dn1.y) * inv_det,
                    vm.diffOfProducts(duv02.x, dn2.z, duv12.x, dn1.z) * inv_det,
                );
            }
        }
        siSetShadingGeometry(&out_si, ns, ss, ts, dndu, dndv, true);
    }

    return out_si;
}

pub fn triangleInteractionFromHit(
    mesh: *const TriangleMesh,
    tri_idx: i32,
    hit: TriHit,
    time: Float,
    wo: Vec3,
) SurfaceInteraction {
    const base: usize = @intCast(tri_idx * 3);
    const p0 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p1 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p2 = mesh.p[@intCast(mesh.indices[base + 2])];
    return triangleInteractionFromVertices(mesh, tri_idx, p0, p1, p2, hit, time, wo);
}

pub fn triangleIntersect(mesh: *const TriangleMesh, tri_idx: i32, ray: Ray, t_max: Float) ?ShapeIntersection {
    const base: usize = @intCast(tri_idx * 3);
    const p0 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p1 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p2 = mesh.p[@intCast(mesh.indices[base + 2])];
    const hit = intersectTriangleRaw(ray, t_max, p0, p1, p2) orelse return null;
    return .{
        .intr = triangleInteractionFromVertices(mesh, tri_idx, p0, p1, p2, hit, ray.time, ray.d.neg()),
        .t_hit = hit.t,
    };
}

pub fn triangleIntersectAlpha(
    mesh: *const TriangleMesh,
    tri_idx: i32,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_tex_id: i32,
    alpha_u: Float,
) ?ShapeIntersection {
    const base: usize = @intCast(tri_idx * 3);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const p0 = mesh.p[v0];
    const p1 = mesh.p[v1];
    const p2 = mesh.p[v2];
    const hit = intersectTriangleRaw(ray, t_max, p0, p1, p2) orelse return null;
    if (alpha_tex_id >= 0 and alpha_fn != null) {
        const uv_hit: Vec2 = if (mesh.uv) |uvs|
            Vec2.init(
                hit.b0 * uvs[v0].x + hit.b1 * uvs[v1].x + hit.b2 * uvs[v2].x,
                hit.b0 * uvs[v0].y + hit.b1 * uvs[v1].y + hit.b2 * uvs[v2].y,
            )
        else
            Vec2.init(hit.b1 + hit.b2, hit.b2);
        const face_index: i32 = if (mesh.face_indices) |fi| fi[@intCast(tri_idx)] else 0;
        if (!alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, uv_hit, face_index, ray, hit.t, alpha_u)) {
            return null;
        }
    }
    return .{
        .intr = triangleInteractionFromVertices(mesh, tri_idx, p0, p1, p2, hit, ray.time, ray.d.neg()),
        .t_hit = hit.t,
    };
}

pub fn triangleIntersectP(mesh: *const TriangleMesh, tri_idx: i32, ray: Ray, t_max: Float) bool {
    const base: usize = @intCast(tri_idx * 3);
    return intersectTriangleRaw(
        ray,
        t_max,
        mesh.p[@intCast(mesh.indices[base + 0])],
        mesh.p[@intCast(mesh.indices[base + 1])],
        mesh.p[@intCast(mesh.indices[base + 2])],
    ) != null;
}

pub fn triangleSample(mesh: *const TriangleMesh, tri_idx: i32, u: Vec2) ShapeSample {
    var ss = ShapeSample{};
    const base: usize = @intCast(tri_idx * 3);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const p0 = mesh.p[v0];
    const p1 = mesh.p[v1];
    const p2 = mesh.p[v2];
    const area = triangleAreaFromVertices(p0, p1, p2);
    if (!(area > 0.0)) return ss;

    const b = samp.sampleUniformTriangle(u);
    triangleSamplePoint(p0, p1, p2, b, &ss.p, &ss.p_err);

    var n = Vec3.directionCross(p1.sub(p0), p2.sub(p0)).norm();
    if (mesh.n) |normals| {
        const ns = normals[v0].scale(b.x).add(normals[v1].scale(b.y)).add(normals[v2].scale(b.z));
        if (ns.lenSq() > 0.0) n = n.faceForward(ns);
    } else if (mesh.reverse_orientation != mesh.transform_swaps_handedness) {
        n = n.neg();
    }
    ss.n = n;

    if (mesh.uv) |uvs| {
        const uv0 = uvs[v0];
        const uv1 = uvs[v1];
        const uv2 = uvs[v2];
        ss.uv = Vec2.init(
            b.x * uv0.x + b.y * uv1.x + b.z * uv2.x,
            b.x * uv0.y + b.y * uv1.y + b.z * uv2.y,
        );
    } else {
        ss.uv = Vec2.init(b.y + b.z, b.z);
    }
    ss.pdf = 1.0 / area;
    ss.valid = true;
    return ss;
}

pub fn trianglePdf(mesh: *const TriangleMesh, tri_idx: i32) Float {
    const area = triangleArea(mesh, tri_idx);
    return if (area > 0.0) (1.0 / area) else 0.0;
}

const tri_min_spherical_area: Float = 3e-4;
const tri_max_spherical_area: Float = 6.22;

pub fn triangleSampleFromCtx(mesh: *const TriangleMesh, tri_idx: i32, ctx: *const ShapeSampleContext, u_in: Vec2) ShapeSample {
    const invalid = ShapeSample{};
    const base: usize = @intCast(tri_idx * 3);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const p0 = mesh.p[v0];
    const p1 = mesh.p[v1];
    const p2 = mesh.p[v2];

    const solid_angle = triangleSolidAngle(mesh, tri_idx, ctx.p);
    if (solid_angle < tri_min_spherical_area or solid_angle > tri_max_spherical_area) {
        var ss = triangleSample(mesh, tri_idx, u_in);
        if (!ss.valid) return invalid;
        ss.time = ctx.time;
        var wi = ss.p.sub(ctx.p);
        const d2 = wi.lenSq();
        if (d2 == 0.0) return invalid;
        wi = wi.div(m.cfSqrt(d2));
        ss.pdf = areaToSolidAnglePdf(ss.pdf, ss.n, wi, d2);
        if (ss.pdf == 0) return invalid;
        return ss;
    }

    const pts = [3]Vec3{ p0, p1, p2 };
    var u = u_in;
    var pdf: Float = 1.0;
    if (ctx.ns.x != 0.0 or ctx.ns.y != 0.0 or ctx.ns.z != 0.0) {
        pdf = triangleCosineWarp(pts, ctx.p, ctx.ns, &u, true);
    }

    var tri_pdf: Float = 0.0;
    const b = sampleSphericalTriangle(pts, ctx.p, u, &tri_pdf);
    if (tri_pdf == 0.0) return invalid;
    pdf *= tri_pdf;

    var ss = ShapeSample{};
    triangleSamplePoint(p0, p1, p2, b, &ss.p, &ss.p_err);
    var n = Vec3.directionCross(p1.sub(p0), p2.sub(p0)).norm();
    if (mesh.n) |normals| {
        const ns = normals[v0].scale(b.x).add(normals[v1].scale(b.y)).add(normals[v2].scale(b.z));
        if (ns.lenSq() > 0.0) n = n.faceForward(ns);
    } else if (mesh.reverse_orientation != mesh.transform_swaps_handedness) {
        n = n.neg();
    }
    ss.n = n;
    if (mesh.uv) |uvs| {
        const uv0 = uvs[v0];
        const uv1 = uvs[v1];
        const uv2 = uvs[v2];
        ss.uv = Vec2.init(
            b.x * uv0.x + b.y * uv1.x + b.z * uv2.x,
            b.x * uv0.y + b.y * uv1.y + b.z * uv2.y,
        );
    } else {
        ss.uv = Vec2.init(b.y + b.z, b.z);
    }
    ss.time = ctx.time;
    ss.pdf = pdf;
    ss.valid = true;
    return ss;
}

pub fn trianglePdfFromCtx(mesh: *const TriangleMesh, tri_idx: i32, ctx: *const ShapeSampleContext, wi: Vec3) Float {
    const solid_angle = triangleSolidAngle(mesh, tri_idx, ctx.p);
    if (solid_angle < tri_min_spherical_area or solid_angle > tri_max_spherical_area) {
        const ray = ctx.spawnRay(wi);
        const hit = triangleIntersect(mesh, tri_idx, ray, types.inf) orelse return 0.0;
        const area = triangleArea(mesh, tri_idx);
        return areaToSolidAnglePdf(1.0 / area, hit.intr.n, wi, Vec3.distSq(ctx.p, hit.intr.p));
    }

    var pdf = 1.0 / solid_angle;
    if (ctx.ns.x != 0.0 or ctx.ns.y != 0.0 or ctx.ns.z != 0.0) {
        const base: usize = @intCast(tri_idx * 3);
        const pts = [3]Vec3{
            mesh.p[@intCast(mesh.indices[base + 0])],
            mesh.p[@intCast(mesh.indices[base + 1])],
            mesh.p[@intCast(mesh.indices[base + 2])],
        };
        var u = invertSphericalTriangleSample(pts, ctx.p, wi);
        pdf *= triangleCosineWarp(pts, ctx.p, ctx.ns, &u, false);
    }
    return pdf;
}

pub const Triangle = struct {
    mesh: *const TriangleMesh,
    tri_idx: i32,

    pub inline fn bounds(self: Triangle) Bounds3 {
        return triangleBounds(self.mesh, self.tri_idx);
    }
    pub inline fn normalBounds(self: Triangle) DirectionCone {
        return triangleNormalBounds(self.mesh, self.tri_idx);
    }
    pub inline fn area(self: Triangle) Float {
        return triangleArea(self.mesh, self.tri_idx);
    }
    pub inline fn solidAngle(self: Triangle, p: Vec3) Float {
        return triangleSolidAngle(self.mesh, self.tri_idx, p);
    }
    pub inline fn intersect(self: Triangle, ray: Ray, t_max: Float) ?ShapeIntersection {
        return triangleIntersect(self.mesh, self.tri_idx, ray, t_max);
    }
    pub inline fn intersectAlpha(
        self: Triangle,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        return triangleIntersectAlpha(self.mesh, self.tri_idx, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u);
    }
    pub inline fn intersectP(self: Triangle, ray: Ray, t_max: Float) bool {
        return triangleIntersectP(self.mesh, self.tri_idx, ray, t_max);
    }
    pub inline fn sample(self: Triangle, u: Vec2) ShapeSample {
        return triangleSample(self.mesh, self.tri_idx, u);
    }
    pub inline fn pdf(self: Triangle) Float {
        return trianglePdf(self.mesh, self.tri_idx);
    }
    pub inline fn sampleFromCtx(self: Triangle, ctx: *const ShapeSampleContext, u: Vec2) ShapeSample {
        return triangleSampleFromCtx(self.mesh, self.tri_idx, ctx, u);
    }
    pub inline fn pdfFromCtx(self: Triangle, ctx: *const ShapeSampleContext, wi: Vec3) Float {
        return trianglePdfFromCtx(self.mesh, self.tri_idx, ctx, wi);
    }
};

// ============================================================================
// 5. Bilinear Patch Mesh ([p00, p10, p01, p11] matching v4 & codec/ply)
// ============================================================================

pub const BilinearPatchMesh = struct {
    p: []Vec3 = &.{}, // n_verts (render-space)
    n: ?[]Vec3 = null, // n_verts or null
    uv: ?[]Vec2 = null, // n_verts or null
    indices: []i32 = &.{}, // 4 * n_patches: [p00, p10, p01, p11]
    face_indices: ?[]i32 = null, // n_patches or null
    image_dist: ?*const PiecewiseConstant2D = null, // optional emission distribution
    n_verts: i32 = 0,
    n_patches: i32 = 0,
    reverse_orientation: bool = false,
    transform_swaps_handedness: bool = false,

    pub fn deinit(self: *BilinearPatchMesh, allocator: std.mem.Allocator) void {
        if (self.p.len > 0) allocator.free(self.p);
        if (self.n) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.uv) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.indices.len > 0) allocator.free(self.indices);
        if (self.face_indices) |arr| if (arr.len > 0) allocator.free(arr);
        self.* = .{};
    }

    pub fn fromTriQuad(
        allocator: std.mem.Allocator,
        tq: *const TriQuadMesh,
        render_from_obj: ?*const Transform,
        reverse_orientation: bool,
    ) !BilinearPatchMesh {
        if (tq.n_verts <= 0 or tq.n_quads <= 0 or tq.p.len == 0 or tq.quad_indices.len == 0) {
            return error.InvalidMesh;
        }
        const id = Transform.identity();
        const xf = render_from_obj orelse &id;

        const nv: usize = @intCast(tq.n_verts);
        const np: usize = @intCast(tq.n_quads);
        var mesh = BilinearPatchMesh{
            .n_verts = tq.n_verts,
            .n_patches = tq.n_quads,
            .reverse_orientation = reverse_orientation,
            .transform_swaps_handedness = xf.swaps_handedness,
        };
        errdefer mesh.deinit(allocator);

        mesh.p = try allocator.alloc(Vec3, nv);
        for (0..nv) |idx| {
            mesh.p[idx] = xf.applyPoint(Vec3.init(tq.p[3 * idx + 0], tq.p[3 * idx + 1], tq.p[3 * idx + 2]));
        }

        mesh.indices = try allocator.alloc(i32, np * 4);
        @memcpy(mesh.indices, tq.quad_indices[0 .. np * 4]);

        if (tq.n) |tq_n| {
            const normals = try allocator.alloc(Vec3, nv);
            for (0..nv) |idx| {
                var nw = xf.applyNormal(Vec3.init(tq_n[3 * idx + 0], tq_n[3 * idx + 1], tq_n[3 * idx + 2]));
                if (reverse_orientation) nw = nw.neg();
                normals[idx] = nw;
            }
            mesh.n = normals;
        }

        if (tq.uv) |tq_uv| {
            const uvs = try allocator.alloc(Vec2, nv);
            for (0..nv) |idx| {
                uvs[idx] = Vec2.init(tq_uv[2 * idx + 0], tq_uv[2 * idx + 1]);
            }
            mesh.uv = uvs;
        }

        if (tq.quad_face_indices) |qfi| {
            const fi = try allocator.alloc(i32, np);
            @memcpy(fi, qfi[0..np]);
            mesh.face_indices = fi;
        }

        return mesh;
    }
};

pub const BlpHit = struct {
    uv: Vec2 = .{},
    t: Float = 0,
};

fn blpPtsAreRect(p00: Vec3, p10: Vec3, p01: Vec3, p11: Vec3) bool {
    if (vec3Eq(p00, p01) or vec3Eq(p01, p11) or vec3Eq(p11, p10) or vec3Eq(p10, p00)) {
        return false;
    }
    const cr = Vec3.cross(p10.sub(p00), p01.sub(p00));
    if (cr.lenSq() == 0.0) return false;
    const n = cr.norm();
    if (Vec3.absDot(p11.sub(p00).norm(), n) > 1e-5) return false;
    const pc = p00.add(p01).add(p10.add(p11)).scale(0.25);
    const d2 = [4]Float{
        Vec3.distSq(p00, pc),
        Vec3.distSq(p01, pc),
        Vec3.distSq(p10, pc),
        Vec3.distSq(p11, pc),
    };
    if (d2[0] == 0.0) return false;
    for (1..4) |idx| {
        if (m.cfFabs(d2[idx] - d2[0]) / d2[0] > 1e-4) return false;
    }
    return true;
}

pub fn blpBounds(mesh: *const BilinearPatchMesh, patch_idx: i32) Bounds3 {
    const base: usize = @intCast(patch_idx * 4);
    const b0 = Bounds3.init(mesh.p[@intCast(mesh.indices[base + 0])], mesh.p[@intCast(mesh.indices[base + 2])]);
    const b1 = Bounds3.init(mesh.p[@intCast(mesh.indices[base + 1])], mesh.p[@intCast(mesh.indices[base + 3])]);
    return b0.unionBox(b1);
}

pub fn blpNormalBounds(mesh: *const BilinearPatchMesh, patch_idx: i32) DirectionCone {
    const base: usize = @intCast(patch_idx * 4);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const v3: usize = @intCast(mesh.indices[base + 3]);
    const p00 = mesh.p[v0];
    const p10 = mesh.p[v1];
    const p01 = mesh.p[v2];
    const p11 = mesh.p[v3];

    const ns: ?[4]Vec3 = if (mesh.n) |n| .{ n[v0], n[v1], n[v2], n[v3] } else null;
    return blpNormalCone(p00, p10, p01, p11, ns, mesh.reverse_orientation != mesh.transform_swaps_handedness);
}

// Emitter bounds and the intersectable patch use the same ordered corner sum.
pub fn blpNormalCone(p00: Vec3, p10: Vec3, p01: Vec3, p11: Vec3, ns4: ?[4]Vec3, reverse: bool) DirectionCone {
    if (vec3Eq(p00, p10) or vec3Eq(p10, p11) or vec3Eq(p11, p01) or vec3Eq(p01, p00)) {
        const dpdu = Vec3.lerp(0.5, p10, p11).sub(Vec3.lerp(0.5, p00, p01));
        const dpdv = Vec3.lerp(0.5, p01, p11).sub(Vec3.lerp(0.5, p00, p10));
        var n = Vec3.directionCross(dpdu, dpdv).interactionNorm();
        if (ns4) |normals| {
            const ns = normals[0].add(normals[1]).add(normals[2]).add(normals[3]).scale(0.25);
            if (ns.lenSq() > 0.0) n = n.faceForward(ns);
        } else if (reverse) {
            n = n.neg();
        }
        return DirectionCone.fromDir(n);
    }

    var n00 = Vec3.cross(p10.sub(p00), p01.sub(p00)).norm();
    var n10 = Vec3.cross(p11.sub(p10), p00.sub(p10)).norm();
    var n01 = Vec3.cross(p00.sub(p01), p11.sub(p01)).norm();
    var n11 = Vec3.cross(p01.sub(p11), p10.sub(p11)).norm();
    if (ns4) |normals| {
        if (normals[0].lenSq() > 0.0) n00 = n00.faceForward(normals[0]);
        if (normals[1].lenSq() > 0.0) n10 = n10.faceForward(normals[1]);
        if (normals[2].lenSq() > 0.0) n01 = n01.faceForward(normals[2]);
        if (normals[3].lenSq() > 0.0) n11 = n11.faceForward(normals[3]);
    } else if (reverse) {
        n00 = n00.neg();
        n10 = n10.neg();
        n01 = n01.neg();
        n11 = n11.neg();
    }

    const n = n00.add(n10).add(n01).add(n11).norm();
    if (n.lenSq() == 0.0) return DirectionCone.entireSphere();
    const cos_theta = types.fmin(
        types.fmin(Vec3.dot(n, n00), Vec3.dot(n, n01)),
        types.fmin(Vec3.dot(n, n10), Vec3.dot(n, n11)),
    );
    return DirectionCone.init(n, types.fclamp(cos_theta, -1.0, 1.0));
}

pub fn blpIsRectangle(mesh: *const BilinearPatchMesh, patch_idx: i32) bool {
    const base: usize = @intCast(patch_idx * 4);
    return blpPtsAreRect(
        mesh.p[@intCast(mesh.indices[base + 0])],
        mesh.p[@intCast(mesh.indices[base + 1])],
        mesh.p[@intCast(mesh.indices[base + 2])],
        mesh.p[@intCast(mesh.indices[base + 3])],
    );
}

pub fn blpArea(mesh: *const BilinearPatchMesh, patch_idx: i32) Float {
    const base: usize = @intCast(patch_idx * 4);
    const p00 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p10 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p01 = mesh.p[@intCast(mesh.indices[base + 2])];
    const p11 = mesh.p[@intCast(mesh.indices[base + 3])];
    if (blpPtsAreRect(p00, p10, p01, p11)) {
        return Vec3.dist(p00, p01) * Vec3.dist(p00, p10);
    }

    const na: usize = 3;
    var grid: [na + 1][na + 1]Vec3 = undefined;
    for (0..na + 1) |gi| {
        const u = @as(Float, @floatFromInt(gi)) / @as(Float, @floatFromInt(na));
        for (0..na + 1) |gj| {
            const vv = @as(Float, @floatFromInt(gj)) / @as(Float, @floatFromInt(na));
            grid[gi][gj] = Vec3.lerp(u, Vec3.lerp(vv, p00, p01), Vec3.lerp(vv, p10, p11));
        }
    }
    var area: Float = 0.0;
    for (0..na) |gi| {
        for (0..na) |gj| {
            area += 0.5 * Vec3.cross(
                grid[gi + 1][gj + 1].sub(grid[gi][gj]),
                grid[gi + 1][gj].sub(grid[gi][gj + 1]),
            ).len();
        }
    }
    return area;
}

pub fn blpSolidAngle(mesh: *const BilinearPatchMesh, patch_idx: i32, p: Vec3) Float {
    const base: usize = @intCast(patch_idx * 4);
    const p00 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p10 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p01 = mesh.p[@intCast(mesh.indices[base + 2])];
    const p11 = mesh.p[@intCast(mesh.indices[base + 3])];
    return sphericalQuadArea(
        p00.sub(p).norm(),
        p10.sub(p).norm(),
        p11.sub(p).norm(),
        p01.sub(p).norm(),
    );
}

const BlpQuery = enum { any, closest, all };

inline fn blpDiffOfProducts(a: Float4, b: Float4, c: Float4, d: Float4) Float4 {
    const cd = c * d;
    return v4Fma(a, b, -cd) + v4Fma(-c, d, cd);
}

inline fn blpSolveScaled(
    ray: Ray,
    t_max_in: Float,
    p00: Vec3,
    p10: Vec3,
    p01: Vec3,
    p11: Vec3,
    comptime query: BlpQuery,
    out_hits: ?[*]BlpHit,
) i32 {
    var t_max = t_max_in;
    if (!(t_max > 0.0)) return 0;

    // Three scalar triple products evaluated in parallel with exact compensated cross + dot order.
    const e = p10.sub(p00);
    const f = p01.sub(p11);
    const o0 = p00.sub(ray.o);
    const o1 = p10.sub(ray.o);
    const e0 = p01.sub(p00);
    const e1 = p11.sub(p10);
    const ux = Float4{ e.x, o0.x, o1.x, 0 };
    const vx = Float4{ f.x, ray.d.x, ray.d.x, 0 };
    const uy = Float4{ e.y, o0.y, o1.y, 0 };
    const vy = Float4{ f.y, ray.d.y, ray.d.y, 0 };
    const uz = Float4{ e.z, o0.z, o1.z, 0 };
    const vz = Float4{ f.z, ray.d.z, ray.d.z, 0 };
    const cx = blpDiffOfProducts(uy, vz, uz, vy);
    const cy = blpDiffOfProducts(uz, vx, ux, vz);
    const cz = blpDiffOfProducts(ux, vy, uy, vx);
    const dots = cx * Float4{ ray.d.x, e0.x, e1.x, 0 } +
        cy * Float4{ ray.d.y, e0.y, e1.y, 0 } +
        cz * Float4{ ray.d.z, e0.z, e1.z, 0 };
    const a = dots[0];
    const c = dots[1];
    const b = dots[2] - (a + c);

    const roots = vm.quadratic(a, b, c) orelse return 0;
    const root1 = roots.t0;
    const root2 = roots.t1;

    const valid1 = root1 >= 0.0 and root1 <= 1.0;
    const valid2 = root2 != root1 and root2 >= 0.0 and root2 <= 1.0;
    if (!valid1 and !valid2) return 0;

    var n_hits: usize = 0;
    const n_roots: usize = if (valid1 and valid2) 2 else 1;
    for (0..n_roots) |r_idx| {
        const ur = if (valid1 and r_idx == 0) root1 else root2;

        const uo = Vec3.lerp(ur, p00, p10);
        const ud = Vec3.lerp(ur, p01, p11).sub(uo);
        const delta_o = uo.sub(ray.o);
        const perp = Vec3.cross(ray.d, ud);
        const p2 = perp.lenSq();
        if (!(p2 > 0.0)) continue;

        const mv = Mat3{ .m = .{
            .{ delta_o.x, ray.d.x, perp.x },
            .{ delta_o.y, ray.d.y, perp.y },
            .{ delta_o.z, ray.d.z, perp.z },
        } };
        const mt = Mat3{ .m = .{
            .{ delta_o.x, ud.x, perp.x },
            .{ delta_o.y, ud.y, perp.y },
            .{ delta_o.z, ud.z, perp.z },
        } };
        const vr = mv.det();
        if (!(vr >= 0.0 and vr <= p2)) continue;
        const tr = mt.det();
        const t = tr / p2;
        if (!(t > 0 and t < t_max)) continue;
        const extent = ray.o.abs().maxComp() + p00.abs().maxComp() + p10.abs().maxComp() +
            p01.abs().maxComp() + p11.abs().maxComp();
        const err = vm.gamma(30) * extent;
        const distance = t * ray.d.abs().maxComp();
        if (!(distance > err)) continue;
        if (distance * distance <= err * extent) {
            const v = vr / p2;
            const du = Vec3.lerp(v, p10.sub(p00), p11.sub(p01));
            const n = Vec3.cross(du, ud);
            const nd = Vec3.dot(n, ray.d);
            if (nd * Vec3.dot(n, delta_o.add(ud.scale(v))) < 0 and
                nd * nd > vm.gamma(30) * n.lenSq() * ray.d.lenSq()) continue;
        }
        if (query == .any) return 1;
        if (query == .closest) {
            t_max = t;
            n_hits = 0;
        }
        out_hits.?[n_hits] = .{ .uv = Vec2.init(ur, vr / p2), .t = t };
        n_hits += 1;
    }
    if (query == .all and n_hits == 2 and out_hits.?[1].t < out_hits.?[0].t) {
        const tmp = out_hits.?[0];
        out_hits.?[0] = out_hits.?[1];
        out_hits.?[1] = tmp;
    }
    return @intCast(n_hits);
}

/// Returns 0, 1, or 2 hits sorted by ascending t (supports alpha pass-through on twisted quads).
fn blpSolve(
    ray: Ray,
    t_max: Float,
    p00: Vec3,
    p10: Vec3,
    p01: Vec3,
    p11: Vec3,
    comptime query: BlpQuery,
    out_hits: ?[*]BlpHit,
) i32 {
    // Scale the triple products before squaring. Restore t before testing
    // the open endpoint and preserve the two ordered roots for alpha tests.
    const limit: Float = if (types.float_as_double) 0x1p150 else 0x1p18;
    const dir = ray.d.abs().maxComp();
    const pos = ray.o.abs().max(p00.abs().max(p10.abs()).max(p01.abs().max(p11.abs()))).maxComp();
    if (@max(dir, pos) <= limit and @min(dir, pos) >= 1 / limit)
        return blpSolveScaled(ray, t_max, p00, p10, p01, p11, query, out_hits);
    if (!(dir > 0 and pos > 0 and m.cfIsfinite(dir) and m.cfIsfinite(pos))) return 0;
    const pe = std.math.frexp(pos).exponent;
    const de = std.math.frexp(dir).exponent;
    const ps = m.cfLdexp(0.5, pe);
    const ds = m.cfLdexp(0.5, de);
    var r = ray;
    r.o = ray.o.div(ps);
    r.d = ray.d.div(ds);
    var hits: [2]BlpHit = undefined;
    const count = blpSolveScaled(r, std.math.inf(Float), p00.div(ps), p10.div(ps), p01.div(ps), p11.div(ps), .all, &hits);
    var n: usize = 0;
    for (hits[0..@intCast(count)]) |hit| {
        const t = m.cfLdexp(hit.t, pe - de);
        if (!(t > 0 and t < t_max)) continue;
        if (query == .any) return 1;
        out_hits.?[n] = .{ .uv = hit.uv, .t = t };
        n += 1;
        if (query == .closest) break;
    }
    return @intCast(n);
}

pub fn intersectBlpRawAll(
    ray: Ray,
    t_max: Float,
    p00: Vec3,
    p10: Vec3,
    p01: Vec3,
    p11: Vec3,
    out_hits: *[2]BlpHit,
) i32 {
    return blpSolve(ray, t_max, p00, p10, p01, p11, .all, out_hits);
}

pub fn intersectBlpRaw(
    ray: Ray,
    t_max: Float,
    p00: Vec3,
    p10: Vec3,
    p01: Vec3,
    p11: Vec3,
) ?BlpHit {
    var hit: [1]BlpHit = undefined;
    if (blpSolve(ray, t_max, p00, p10, p01, p11, .closest, &hit) == 0) return null;
    return hit[0];
}

pub fn intersectBlpRawP(
    ray: Ray,
    t_max: Float,
    p00: Vec3,
    p10: Vec3,
    p01: Vec3,
    p11: Vec3,
) bool {
    return blpSolve(ray, t_max, p00, p10, p01, p11, .any, null) != 0;
}

pub fn blpInteractionFromHit(
    mesh: *const BilinearPatchMesh,
    patch_idx: i32,
    uv: Vec2,
    time: Float,
    wo: Vec3,
) SurfaceInteraction {
    const base: usize = @intCast(patch_idx * 4);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const v3: usize = @intCast(mesh.indices[base + 3]);
    const p00 = mesh.p[v0];
    const p10 = mesh.p[v1];
    const p01 = mesh.p[v2];
    const p11 = mesh.p[v3];

    const pu0 = Vec3.lerp(uv.y, p00, p01);
    const pu1 = Vec3.lerp(uv.y, p10, p11);
    var p = Vec3.lerp(uv.x, pu0, pu1);
    var dpdu = pu1.sub(pu0);
    var dpdv = Vec3.lerp(uv.x, p01, p11).sub(Vec3.lerp(uv.x, p00, p10));

    var st = uv;
    var duds: Float = 1.0;
    var dudt: Float = 0.0;
    var dvds: Float = 0.0;
    var dvdt: Float = 1.0;
    if (mesh.uv) |uvs| {
        const uv00 = uvs[v0];
        const uv10 = uvs[v1];
        const uv01 = uvs[v2];
        const uv11 = uvs[v3];
        st = Vec2.lerp(uv.x, Vec2.lerp(uv.y, uv00, uv01), Vec2.lerp(uv.y, uv10, uv11));

        const dstdu = Vec2.lerp(uv.y, uv10, uv11).sub(Vec2.lerp(uv.y, uv00, uv01));
        const dstdv = Vec2.lerp(uv.x, uv01, uv11).sub(Vec2.lerp(uv.x, uv00, uv10));
        duds = if (m.cfFabs(dstdu.x) < 1e-8) 0.0 else (1.0 / dstdu.x);
        dvds = if (m.cfFabs(dstdv.x) < 1e-8) 0.0 else (1.0 / dstdv.x);
        dudt = if (m.cfFabs(dstdu.y) < 1e-8) 0.0 else (1.0 / dstdu.y);
        dvdt = if (m.cfFabs(dstdv.y) < 1e-8) 0.0 else (1.0 / dstdv.y);

        const dpds = dpdu.scale(duds).add(dpdv.scale(dvds));
        var dpdt = dpdu.scale(dudt).add(dpdv.scale(dvdt));
        const cr_st = Vec3.cross(dpds, dpdt);
        if (cr_st.lenSq() > 0.0) {
            if (Vec3.dot(Vec3.cross(dpdu, dpdv), cr_st) < 0.0) dpdt = dpdt.neg();
            dpdu = dpds;
            dpdv = dpdt;
        }
    }

    const d2pduv = p00.sub(p01).add(p11.sub(p10));
    const E = Vec3.dot(dpdu, dpdu);
    const F = Vec3.dot(dpdu, dpdv);
    const G = Vec3.dot(dpdv, dpdv);
    const n_geom = Vec3.cross(dpdu, dpdv).norm();
    const f_ff = Vec3.dot(n_geom, d2pduv);
    const egf2 = vm.diffOfProducts(E, G, F, F);
    const inv_egf2: Float = if (egf2 == 0.0) 0.0 else (1.0 / egf2);
    var dndu = dpdu.scale((f_ff * F) * inv_egf2).add(dpdv.scale((-f_ff * E) * inv_egf2));
    var dndv = dpdu.scale((-f_ff * G) * inv_egf2).add(dpdv.scale((f_ff * F) * inv_egf2));
    const dnds = dndu.scale(duds).add(dndv.scale(dvds));
    const dndt = dndu.scale(dudt).add(dndv.scale(dvdt));
    dndu = dnds;
    dndv = dndt;

    const p_err = blpRoundPoint(p00, p10, p01, p11, &p);

    const face_index: i32 = if (mesh.face_indices) |fi| fi[@intCast(patch_idx)] else 0;
    const flip_normal = mesh.reverse_orientation != mesh.transform_swaps_handedness;
    var out_si: SurfaceInteraction = undefined;
    siInitGeom(&out_si, p, p_err, st, wo, dpdu, dpdv, dndu, dndv, time, flip_normal, face_index);

    if (mesh.n) |normals| {
        const n00 = normals[v0];
        const n10 = normals[v1];
        const n01 = normals[v2];
        const n11 = normals[v3];
        var ns = Vec3.lerp(uv.x, Vec3.lerp(uv.y, n00, n01), Vec3.lerp(uv.y, n10, n11));
        if (ns.lenSq() > 0.0) {
            ns = ns.norm();
            const dn_u = Vec3.lerp(uv.y, n10, n11).sub(Vec3.lerp(uv.y, n00, n01));
            const dn_v = Vec3.lerp(uv.x, n01, n11).sub(Vec3.lerp(uv.x, n00, n10));
            const dn_s = dn_u.scale(duds).add(dn_v.scale(dvds));
            const dn_t = dn_u.scale(dudt).add(dn_v.scale(dvdt));
            const rot = rotateFromTo(out_si.n.norm(), ns);
            siSetShadingGeometry(&out_si, ns, rot.applyVec(dpdu), rot.applyVec(dpdv), dn_s, dn_t, true);
        }
    }
    return out_si;
}

pub fn blpIntersect(mesh: *const BilinearPatchMesh, patch_idx: i32, ray: Ray, t_max: Float) ?ShapeIntersection {
    const base: usize = @intCast(patch_idx * 4);
    const hit = intersectBlpRaw(
        ray,
        t_max,
        mesh.p[@intCast(mesh.indices[base + 0])],
        mesh.p[@intCast(mesh.indices[base + 1])],
        mesh.p[@intCast(mesh.indices[base + 2])],
        mesh.p[@intCast(mesh.indices[base + 3])],
    ) orelse return null;
    return .{
        .intr = blpInteractionFromHit(mesh, patch_idx, hit.uv, ray.time, ray.d.neg()),
        .t_hit = hit.t,
    };
}

pub fn blpIntersectAlpha(
    mesh: *const BilinearPatchMesh,
    patch_idx: i32,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_tex_id: i32,
    alpha_u: Float,
) ?ShapeIntersection {
    if (alpha_tex_id < 0 or alpha_fn == null) {
        return blpIntersect(mesh, patch_idx, ray, t_max);
    }
    const base: usize = @intCast(patch_idx * 4);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const v3: usize = @intCast(mesh.indices[base + 3]);
    var hits: [2]BlpHit = undefined;
    const n_hits = intersectBlpRawAll(ray, t_max, mesh.p[v0], mesh.p[v1], mesh.p[v2], mesh.p[v3], &hits);
    const face_index: i32 = if (mesh.face_indices) |fi| fi[@intCast(patch_idx)] else 0;
    for (0..@intCast(n_hits)) |hi| {
        const h = hits[hi];
        const st: Vec2 = if (mesh.uv) |uvs|
            Vec2.lerp(h.uv.x, Vec2.lerp(h.uv.y, uvs[v0], uvs[v2]), Vec2.lerp(h.uv.y, uvs[v1], uvs[v3]))
        else
            h.uv;
        if (!alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, st, face_index, ray, h.t, alpha_u)) continue;
        return .{
            .intr = blpInteractionFromHit(mesh, patch_idx, h.uv, ray.time, ray.d.neg()),
            .t_hit = h.t,
        };
    }
    return null;
}

pub fn blpIntersectP(mesh: *const BilinearPatchMesh, patch_idx: i32, ray: Ray, t_max: Float) bool {
    const base: usize = @intCast(patch_idx * 4);
    return intersectBlpRawP(
        ray,
        t_max,
        mesh.p[@intCast(mesh.indices[base + 0])],
        mesh.p[@intCast(mesh.indices[base + 1])],
        mesh.p[@intCast(mesh.indices[base + 2])],
        mesh.p[@intCast(mesh.indices[base + 3])],
    );
}

pub fn blpSample(mesh: *const BilinearPatchMesh, patch_idx: i32, u: Vec2) ShapeSample {
    var ss = ShapeSample{};
    const base: usize = @intCast(patch_idx * 4);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const v3: usize = @intCast(mesh.indices[base + 3]);
    const p00 = mesh.p[v0];
    const p10 = mesh.p[v1];
    const p01 = mesh.p[v2];
    const p11 = mesh.p[v3];

    var pdf: Float = 1.0;
    var uv: Vec2 = u;
    if (mesh.image_dist) |dist| {
        uv = dist.sample(u, &pdf, null);
    } else if (!blpPtsAreRect(p00, p10, p01, p11)) {
        const w = [4]Float{
            Vec3.cross(p10.sub(p00), p01.sub(p00)).len(),
            Vec3.cross(p10.sub(p00), p11.sub(p10)).len(),
            Vec3.cross(p01.sub(p00), p11.sub(p01)).len(),
            Vec3.cross(p11.sub(p10), p11.sub(p01)).len(),
        };
        uv = samp.sampleBilinear(u, w);
        pdf = samp.bilinearPdf(uv, w);
    }

    const pu0 = Vec3.lerp(uv.y, p00, p01);
    const pu1 = Vec3.lerp(uv.y, p10, p11);
    const p = Vec3.lerp(uv.x, pu0, pu1);
    const dpdu = pu1.sub(pu0);
    const dpdv = Vec3.lerp(uv.x, p01, p11).sub(Vec3.lerp(uv.x, p00, p10));
    const cr = Vec3.cross(dpdu, dpdv);
    const cr_len = cr.len();
    if (!(cr_len > 0.0)) return ss;

    var st = uv;
    if (mesh.uv) |uvs| {
        st = Vec2.lerp(uv.x, Vec2.lerp(uv.y, uvs[v0], uvs[v2]), Vec2.lerp(uv.y, uvs[v1], uvs[v3]));
    }

    var n = cr.div(cr_len);
    if (mesh.n) |normals| {
        const ns = Vec3.lerp(uv.x, Vec3.lerp(uv.y, normals[v0], normals[v2]), Vec3.lerp(uv.y, normals[v1], normals[v3]));
        if (ns.lenSq() > 0.0) n = n.faceForward(ns);
    } else if (mesh.reverse_orientation != mesh.transform_swaps_handedness) {
        n = n.neg();
    }

    ss.p = p;
    ss.p_err = blpRoundPoint(p00, p10, p01, p11, &ss.p);
    ss.n = n;
    ss.uv = st;
    ss.pdf = pdf / cr_len;
    ss.valid = true;
    return ss;
}

pub fn blpPdf(mesh: *const BilinearPatchMesh, patch_idx: i32, uv_st: Vec2) Float {
    const base: usize = @intCast(patch_idx * 4);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const v3: usize = @intCast(mesh.indices[base + 3]);
    const p00 = mesh.p[v0];
    const p10 = mesh.p[v1];
    const p01 = mesh.p[v2];
    const p11 = mesh.p[v3];

    var uv = uv_st;
    if (mesh.uv) |uvs| {
        uv = invertBilinear(uv, .{ uvs[v0], uvs[v1], uvs[v2], uvs[v3] });
    }

    const pdf: Float = if (mesh.image_dist) |dist|
        dist.pdf(uv)
    else if (!blpPtsAreRect(p00, p10, p01, p11)) blk: {
        const w = [4]Float{
            Vec3.cross(p10.sub(p00), p01.sub(p00)).len(),
            Vec3.cross(p10.sub(p00), p11.sub(p10)).len(),
            Vec3.cross(p01.sub(p00), p11.sub(p01)).len(),
            Vec3.cross(p11.sub(p10), p11.sub(p01)).len(),
        };
        break :blk samp.bilinearPdf(uv, w);
    } else 1.0;

    const pu0 = Vec3.lerp(uv.y, p00, p01);
    const pu1 = Vec3.lerp(uv.y, p10, p11);
    const dpdu = pu1.sub(pu0);
    const dpdv = Vec3.lerp(uv.x, p01, p11).sub(Vec3.lerp(uv.x, p00, p10));
    const cr_len = Vec3.cross(dpdu, dpdv).len();
    return if (cr_len > 0.0) (pdf / cr_len) else 0.0;
}

const blp_min_spherical_area: Float = 1e-4;

pub fn blpSampleFromCtx(mesh: *const BilinearPatchMesh, patch_idx: i32, ctx: *const ShapeSampleContext, u_in: Vec2) ShapeSample {
    const invalid = ShapeSample{};
    const base: usize = @intCast(patch_idx * 4);
    const v0: usize = @intCast(mesh.indices[base + 0]);
    const v1: usize = @intCast(mesh.indices[base + 1]);
    const v2: usize = @intCast(mesh.indices[base + 2]);
    const v3: usize = @intCast(mesh.indices[base + 3]);
    const p00 = mesh.p[v0];
    const p10 = mesh.p[v1];
    const p01 = mesh.p[v2];
    const p11 = mesh.p[v3];

    const d00 = p00.sub(ctx.p).norm();
    const d10 = p10.sub(ctx.p).norm();
    const d01 = p01.sub(ctx.p).norm();
    const d11 = p11.sub(ctx.p).norm();
    if (!blpPtsAreRect(p00, p10, p01, p11) or mesh.image_dist != null or
        sphericalQuadArea(d00, d10, d11, d01) <= blp_min_spherical_area)
    {
        var ss = blpSample(mesh, patch_idx, u_in);
        if (!ss.valid) return invalid;
        ss.time = ctx.time;
        var wi = ss.p.sub(ctx.p);
        const d2 = wi.lenSq();
        if (d2 == 0.0) return invalid;
        wi = wi.div(m.cfSqrt(d2));
        ss.pdf = areaToSolidAnglePdf(ss.pdf, ss.n, wi, d2);
        if (ss.pdf == 0) return invalid;
        return ss;
    }

    var u = u_in;
    var pdf: Float = 1.0;
    if (ctx.ns.x != 0.0 or ctx.ns.y != 0.0 or ctx.ns.z != 0.0) {
        const w = [4]Float{
            types.fmax(0.01, Vec3.absDotNormal(d00, ctx.ns)),
            types.fmax(0.01, Vec3.absDotNormal(d10, ctx.ns)),
            types.fmax(0.01, Vec3.absDotNormal(d01, ctx.ns)),
            types.fmax(0.01, Vec3.absDotNormal(d11, ctx.ns)),
        };
        u = samp.sampleBilinear(u, w);
        pdf *= samp.bilinearPdf(u, w);
    }

    const eu = p10.sub(p00);
    const ev = p01.sub(p00);
    var quad_pdf: Float = 0.0;
    const p = sampleSphericalRectangle(ctx.p, p00, eu, ev, u, &quad_pdf);
    if (quad_pdf == 0.0) return invalid;
    pdf *= quad_pdf;

    const uv = Vec2.init(
        Vec3.dot(p.sub(p00), eu) / Vec3.distSq(p10, p00),
        Vec3.dot(p.sub(p00), ev) / Vec3.distSq(p01, p00),
    );
    var n = Vec3.cross(eu, ev).norm();
    if (mesh.n) |normals| {
        const ns = Vec3.lerp(uv.x, Vec3.lerp(uv.y, normals[v0], normals[v2]), Vec3.lerp(uv.y, normals[v1], normals[v3]));
        if (ns.lenSq() > 0.0) n = n.faceForward(ns);
    } else if (mesh.reverse_orientation != mesh.transform_swaps_handedness) {
        n = n.neg();
    }

    var st = uv;
    if (mesh.uv) |uvs| {
        st = Vec2.lerp(uv.x, Vec2.lerp(uv.y, uvs[v0], uvs[v2]), Vec2.lerp(uv.y, uvs[v1], uvs[v3]));
    }

    return .{
        .p = p,
        // v4's spherical rectangle sample has no position interval.
        .p_err = Vec3.zero(),
        .n = n,
        .uv = st,
        .time = ctx.time,
        .pdf = pdf,
        .valid = true,
    };
}

pub fn blpPdfFromCtx(mesh: *const BilinearPatchMesh, patch_idx: i32, ctx: *const ShapeSampleContext, wi: Vec3) Float {
    const base: usize = @intCast(patch_idx * 4);
    const p00 = mesh.p[@intCast(mesh.indices[base + 0])];
    const p10 = mesh.p[@intCast(mesh.indices[base + 1])];
    const p01 = mesh.p[@intCast(mesh.indices[base + 2])];
    const p11 = mesh.p[@intCast(mesh.indices[base + 3])];

    const ray = ctx.spawnRay(wi);
    const hit = blpIntersect(mesh, patch_idx, ray, types.inf) orelse return 0.0;

    const d00 = p00.sub(ctx.p).norm();
    const d10 = p10.sub(ctx.p).norm();
    const d01 = p01.sub(ctx.p).norm();
    const d11 = p11.sub(ctx.p).norm();
    const qarea = sphericalQuadArea(d00, d10, d11, d01);
    if (!blpPtsAreRect(p00, p10, p01, p11) or mesh.image_dist != null or qarea <= blp_min_spherical_area) {
        const denom = Vec3.absDotNormal(wi, hit.intr.n);
        if (!(denom > 0.0)) return 0.0;
        const pdf = blpPdf(mesh, patch_idx, hit.intr.uv) * (Vec3.distSq(ctx.p, hit.intr.p) / denom);
        return if (m.cfIsinf(pdf) or m.cfIsnan(pdf)) 0.0 else pdf;
    }

    const pdf = 1.0 / qarea;
    if (ctx.ns.x != 0.0 or ctx.ns.y != 0.0 or ctx.ns.z != 0.0) {
        const w = [4]Float{
            types.fmax(0.01, Vec3.absDotNormal(d00, ctx.ns)),
            types.fmax(0.01, Vec3.absDotNormal(d10, ctx.ns)),
            types.fmax(0.01, Vec3.absDotNormal(d01, ctx.ns)),
            types.fmax(0.01, Vec3.absDotNormal(d11, ctx.ns)),
        };
        const u = invertSphericalRectangleSample(ctx.p, p00, p10.sub(p00), p01.sub(p00), hit.intr.p);
        return samp.bilinearPdf(u, w) * pdf;
    }
    return pdf;
}

pub const BilinearPatch = struct {
    mesh: *const BilinearPatchMesh,
    patch_idx: i32,

    pub inline fn bounds(self: BilinearPatch) Bounds3 {
        return blpBounds(self.mesh, self.patch_idx);
    }
    pub inline fn normalBounds(self: BilinearPatch) DirectionCone {
        return blpNormalBounds(self.mesh, self.patch_idx);
    }
    pub inline fn isRectangle(self: BilinearPatch) bool {
        return blpIsRectangle(self.mesh, self.patch_idx);
    }
    pub inline fn area(self: BilinearPatch) Float {
        return blpArea(self.mesh, self.patch_idx);
    }
    pub inline fn solidAngle(self: BilinearPatch, p: Vec3) Float {
        return blpSolidAngle(self.mesh, self.patch_idx, p);
    }
    pub inline fn intersect(self: BilinearPatch, ray: Ray, t_max: Float) ?ShapeIntersection {
        return blpIntersect(self.mesh, self.patch_idx, ray, t_max);
    }
    pub inline fn intersectAlpha(
        self: BilinearPatch,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        return blpIntersectAlpha(self.mesh, self.patch_idx, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u);
    }
    pub inline fn intersectP(self: BilinearPatch, ray: Ray, t_max: Float) bool {
        return blpIntersectP(self.mesh, self.patch_idx, ray, t_max);
    }
    pub inline fn sample(self: BilinearPatch, u: Vec2) ShapeSample {
        return blpSample(self.mesh, self.patch_idx, u);
    }
    pub inline fn pdf(self: BilinearPatch, uv_st: Vec2) Float {
        return blpPdf(self.mesh, self.patch_idx, uv_st);
    }
    pub inline fn sampleFromCtx(self: BilinearPatch, ctx: *const ShapeSampleContext, u: Vec2) ShapeSample {
        return blpSampleFromCtx(self.mesh, self.patch_idx, ctx, u);
    }
    pub inline fn pdfFromCtx(self: BilinearPatch, ctx: *const ShapeSampleContext, wi: Vec3) Float {
        return blpPdfFromCtx(self.mesh, self.patch_idx, ctx, wi);
    }
};

// ============================================================================
// 6. Analytic Quadrics: Sphere, Cylinder, Disk (Exact Interval Arithmetic)
// ============================================================================

const QuadricHit = struct {
    t_hit: Float = 0,
    p_obj: Vec3 = .{},
    phi: Float = 0,
};

fn intersectQuadric(
    shape: anytype,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_tex_id: i32,
    alpha_u: Float,
) ?ShapeIntersection {
    const near = shape.basicIntersect(ray, t_max) orelse return null;
    const si = shape.siFromHit(near, ray.d.neg(), ray.time);
    if (alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, si.uv, 0, ray, near.t_hit, alpha_u))
        return .{ .intr = si, .t_hit = near.t_hit };

    // A rejected hit changes both inputs to the next alpha hash. Recompute
    // the far surface using the offset ray and only the remaining interval.
    const next = vm.spawnRay(si.p, si.p_err, si.n, ray.time, ray.d, ray.medium_id);
    const far = shape.basicIntersect(next, t_max - near.t_hit) orelse return null;
    const back = shape.siFromHit(far, ray.d.neg(), ray.time);
    if (!alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, back.uv, 0, next, far.t_hit, alpha_u))
        return null;
    return .{ .intr = back, .t_hit = near.t_hit + far.t_hit };
}

pub const Sphere = struct {
    render_from_obj: Transform = Transform.identity(),
    radius: Float = 1.0,
    inv_radius: Float = 1.0,
    z_min: Float = -1.0,
    z_max: Float = 1.0,
    theta_z_min: Float = types.pi,
    theta_z_max: Float = 0.0,
    phi_max: Float = 2.0 * types.pi,
    reverse_orientation: bool = false,
    is_full_sphere: bool = true,
    is_identity: bool = true,
    is_translate_only: bool = true,

    pub fn init(
        render_from_obj: Transform,
        reverse_orientation: bool,
        radius: Float,
        z_min_in: Float,
        z_max_in: Float,
        phi_max_deg: Float,
    ) Sphere {
        const zlo = types.fmin(z_min_in, z_max_in);
        const zhi = types.fmax(z_min_in, z_max_in);
        const rabs = m.cfFabs(radius);
        const z_min = types.fclamp(zlo, -rabs, rabs);
        const z_max = types.fclamp(zhi, -rabs, rabs);
        const phi_max = vm.radians(types.fclamp(phi_max_deg, 0.0, 360.0));
        const mat = &render_from_obj.m;
        const mi = &render_from_obj.m_inv;
        const rot_id = mat.m[0][0] == 1.0 and mat.m[0][1] == 0.0 and mat.m[0][2] == 0.0 and
            mat.m[1][0] == 0.0 and mat.m[1][1] == 1.0 and mat.m[1][2] == 0.0 and
            mat.m[2][0] == 0.0 and mat.m[2][1] == 0.0 and mat.m[2][2] == 1.0 and
            mat.m[3][0] == 0.0 and mat.m[3][1] == 0.0 and mat.m[3][2] == 0.0 and
            mat.m[3][3] == 1.0 and
            mi.m[3][0] == 0.0 and mi.m[3][1] == 0.0 and mi.m[3][2] == 0.0 and
            mi.m[3][3] == 1.0;
        return .{
            .render_from_obj = render_from_obj,
            .radius = radius,
            .inv_radius = if (radius != 0.0) (1.0 / radius) else 0.0,
            .z_min = z_min,
            .z_max = z_max,
            .theta_z_min = m.cfSafeAcos(z_min / radius),
            .theta_z_max = m.cfSafeAcos(z_max / radius),
            .phi_max = phi_max,
            .reverse_orientation = reverse_orientation,
            .is_full_sphere = z_min <= -rabs and z_max >= rabs and phi_max == 2.0 * types.pi,
            .is_translate_only = rot_id,
            .is_identity = rot_id and mat.m[0][3] == 0.0 and mat.m[1][3] == 0.0 and mat.m[2][3] == 0.0,
        };
    }

    pub fn bounds(self: *const Sphere) Bounds3 {
        const r = m.cfFabs(self.radius);
        return self.render_from_obj.applyBounds(Bounds3.init(Vec3.init(-r, -r, self.z_min), Vec3.init(r, r, self.z_max)));
    }

    pub inline fn normalBounds(self: *const Sphere) DirectionCone {
        _ = self;
        return DirectionCone.entireSphere();
    }

    pub inline fn area(self: *const Sphere) Float {
        return self.phi_max * self.radius * (self.z_max - self.z_min);
    }

    fn basicIntersect(self: *const Sphere, r: Ray, t_max: Float) ?QuadricHit {
        if (!(t_max > 0.0)) return null;
        const oi = xfInvPointIv(&self.render_from_obj, r.o);
        const di = xfInvVecIv(&self.render_from_obj, r.d);

        const a = di.x.sqr().add(di.y.sqr()).add(di.z.sqr());
        if (!(a.lo > 0.0)) return null;
        const b = Interval.scale(2.0, di.x.mul(oi.x).add(di.y.mul(oi.y)).add(di.z.mul(oi.z)));
        const rad_iv = Interval.exact(self.radius);
        const c = oi.x.sqr().add(oi.y.sqr()).add(oi.z.sqr()).sub(rad_iv.sqr());

        // Exact v4 numerically stable discriminant via closest approach vector v
        const f = b.div(Interval.scale(2.0, a));
        const vx = oi.x.sub(f.mul(di.x));
        const vy = oi.y.sub(f.mul(di.y));
        const vz = oi.z.sub(f.mul(di.z));
        const len_iv = vx.sqr().add(vy.sqr()).add(vz.sqr()).sqrt();
        const discrim = Interval.scale(4.0, a).mul(rad_iv.add(len_iv)).mul(rad_iv.sub(len_iv));
        if (!(discrim.lo >= 0.0)) return null;

        const root_disc = discrim.sqrt();
        const q = if (b.mid() < 0.0)
            Interval.scale(-0.5, b.sub(root_disc))
        else
            Interval.scale(-0.5, b.add(root_disc));
        var t0 = q.div(a);
        var t1 = c.div(q);
        if (t0.lo > t1.lo) {
            const tmp = t0;
            t0 = t1;
            t1 = tmp;
        }

        if (t0.hi > t_max or t1.lo <= 0.0) return null;

        const o_mid = Vec3.init(oi.x.mid(), oi.y.mid(), oi.z.mid());
        const d_mid = Vec3.init(di.x.mid(), di.y.mid(), di.z.mid());
        const cands = [2]Interval{ t0, t1 };
        var k: usize = 0;
        while (k < 2) : (k += 1) {
            if (k == 1 and cands[1].lo == cands[0].lo and cands[1].hi == cands[0].hi) break;
            if (!(cands[k].lo > 0.0) or !(cands[k].hi <= t_max)) continue;
            const th = cands[k].mid();
            if (!m.cfIsfinite(th)) continue;
            var ph = o_mid.add(d_mid.scale(th));
            const dist = ph.len();
            if (dist > 0.0) ph = ph.scale(self.radius / dist);
            if (self.is_full_sphere) {
                return .{ .t_hit = th, .p_obj = ph, .phi = 0.0 };
            }
            if (ph.x == 0.0 and ph.y == 0.0) ph.x = 1e-5 * self.radius;
            var phi = m.cfAtan2(ph.y, ph.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
            if ((self.z_min > -self.radius and ph.z < self.z_min) or
                (self.z_max < self.radius and ph.z > self.z_max) or
                phi > self.phi_max)
            {
                continue;
            }
            return .{ .t_hit = th, .p_obj = ph, .phi = phi };
        }
        return null;
    }

    fn siFromHit(self: *const Sphere, qh: QuadricHit, wo: Vec3, time: Float) SurfaceInteraction {
        var p_hit = qh.p_obj;
        var phi = qh.phi;
        if (self.is_full_sphere) {
            if (p_hit.x == 0.0 and p_hit.y == 0.0) p_hit.x = 1e-5 * self.radius;
            phi = m.cfAtan2(p_hit.y, p_hit.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
        }
        const u = phi / self.phi_max;
        const cos_theta = types.fclamp(p_hit.z / self.radius, -1.0, 1.0);
        const theta = m.cfSafeAcos(cos_theta);
        const dtheta = self.theta_z_max - self.theta_z_min;
        const v: Float = if (dtheta != 0.0) ((theta - self.theta_z_min) / dtheta) else 0.0;

        const radial = Vec3.init(p_hit.x, p_hit.y, 0).interactionNorm();
        const cos_phi = radial.x;
        const sin_phi = radial.y;
        const dpdu = Vec3.init(-self.phi_max * p_hit.y, self.phi_max * p_hit.x, 0.0);
        const sin_theta = m.cfSafeSqrt(1.0 - cos_theta * cos_theta);
        const dpdv = Vec3.init(p_hit.z * cos_phi, p_hit.z * sin_phi, -self.radius * sin_theta).scale(dtheta);

        const E = Vec3.dot(dpdu, dpdu);
        const F = Vec3.dot(dpdu, dpdv);
        const G = Vec3.dot(dpdv, dpdv);
        const egf2 = vm.diffOfProducts(E, G, F, F);
        var dndu: Vec3 = undefined;
        var dndv: Vec3 = undefined;
        // The determinant scales as radius^4. Differentiate p / radius
        // directly when the determinant or its reciprocal loses range.
        const min_normal = std.math.floatMin(Float);
        if (egf2 >= min_normal and egf2 <= 1 / min_normal) {
            const d2pduu = Vec3.init(p_hit.x, p_hit.y, 0.0).scale(-self.phi_max * self.phi_max);
            const d2pduv = Vec3.init(-sin_phi, cos_phi, 0.0).scale(dtheta * p_hit.z * self.phi_max);
            const d2pdvv = p_hit.scale(-dtheta * dtheta);
            const n = Vec3.cross(dpdu, dpdv).interactionNorm();
            const e = Vec3.dot(n, d2pduu);
            const f_ff = Vec3.dot(n, d2pduv);
            const g = Vec3.dot(n, d2pdvv);
            const inv_egf2 = 1 / egf2;
            dndu = dpdu.scale((f_ff * F - e * G) * inv_egf2).add(dpdv.scale((e * F - f_ff * E) * inv_egf2));
            dndv = dpdu.scale((g * F - f_ff * G) * inv_egf2).add(dpdv.scale((f_ff * F - g * E) * inv_egf2));
        } else {
            dndu = dpdu.div(self.radius);
            dndv = dpdv.div(self.radius);
        }

        var p_err = p_hit.abs().scale(vm.gamma(5));
        const flip_normal = self.reverse_orientation != self.render_from_obj.swaps_handedness;
        const wo_obj = self.render_from_obj.applyInvVec(wo);

        var si_obj: SurfaceInteraction = undefined;
        roundHitBounds(&p_hit, &p_err);
        siInitGeom(&si_obj, p_hit, p_err, Vec2.init(u, v), wo_obj, dpdu, dpdv, dndu, dndv, time, flip_normal, 0);
        var si = self.render_from_obj.applySurfaceInteraction(&si_obj);
        roundHitBounds(&si.p, &si.p_err);
        return si;
    }

    pub fn intersect(
        self: *const Sphere,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        return intersectQuadric(self, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u);
    }

    /// Medium boundary intersection with exact shaded-surface offset bounds.
    pub fn intersectInterface(self: *const Sphere, ray: Ray, t_max: Float) ?ShapeIntersection {
        return self.intersect(ray, t_max, null, null, -1, 0);
    }

    pub fn intersectP(
        self: *const Sphere,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) bool {
        if (alpha_tex_id < 0 or alpha_fn == null) return self.basicIntersect(ray, t_max) != null;
        return self.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u) != null;
    }

    pub fn sample(self: *const Sphere, u: Vec2) ShapeSample {
        var ss = ShapeSample{};
        const a = self.area();
        if (!(a > 0.0)) return ss;
        var p_obj: Vec3 = undefined;
        var phi: Float = undefined;
        if (self.is_full_sphere) {
            p_obj = samp.sampleUniformSphere(u).scale(self.radius);
            const d = p_obj.len();
            if (d > 0.0) p_obj = p_obj.scale(self.radius / d);
            phi = m.cfAtan2(p_obj.y, p_obj.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
        } else {
            // Surface area is uniform in z and azimuth. Keep the sampled z at the cuts.
            const z = types.flerp(u.x, self.z_max, self.z_min);
            const r = m.cfSafeSqrt(self.radius * self.radius - z * z);
            phi = if (r == 0) 0 else u.y * self.phi_max;
            const sc = m.cfSincos(phi);
            p_obj = Vec3.init(r * sc.c, r * sc.s, z);
        }
        var p_obj_err = p_obj.abs().scale(vm.gamma(5));

        var n = self.render_from_obj.applyNormal(p_obj).norm();
        if (self.reverse_orientation) n = n.neg();

        const theta = m.cfSafeAcos(types.fclamp(p_obj.z / self.radius, -1.0, 1.0));
        const dtheta = self.theta_z_max - self.theta_z_min;
        const uv = Vec2.init(phi / self.phi_max, if (dtheta != 0.0) ((theta - self.theta_z_min) / dtheta) else 0.0);

        roundHitBounds(&p_obj, &p_obj_err);
        const pe = self.render_from_obj.applyPointErr(p_obj, p_obj_err);
        ss.p = pe.p;
        ss.p_err = pe.err;
        roundHitBounds(&ss.p, &ss.p_err);
        ss.n = n;
        ss.uv = uv;
        ss.pdf = 1.0 / a;
        ss.valid = true;
        return ss;
    }

    pub inline fn pdf(self: *const Sphere) Float {
        const a = self.area();
        return if (a > 0.0) (1.0 / a) else 0.0;
    }

    pub fn sampleFromCtx(self: *const Sphere, ctx: *const ShapeSampleContext, u: Vec2) ShapeSample {
        const invalid = ShapeSample{};
        if (!(self.area() > 0)) return invalid;
        const p_center = self.render_from_obj.applyPoint(Vec3.zero());
        const p_origin = ctx.offsetOrigin(p_center.sub(ctx.p));
        if (Vec3.distSq(p_origin, p_center) <= self.radius * self.radius) {
            var ss = self.sample(u);
            if (!ss.valid) return invalid;
            ss.time = ctx.time;
            var wi = ss.p.sub(ctx.p);
            const d2 = wi.lenSq();
            if (d2 == 0.0) return invalid;
            wi = wi.div(m.cfSqrt(d2));
            ss.pdf = areaToSolidAnglePdf(ss.pdf, ss.n, wi, d2);
            if (ss.pdf == 0) return invalid;
            return ss;
        }

        const sin_theta_max = self.radius / Vec3.dist(ctx.p, p_center);
        const sin2_theta_max = sin_theta_max * sin_theta_max;
        const cos_theta_max = m.cfSafeSqrt(1.0 - sin2_theta_max);
        var one_minus_cos_max = 1.0 - cos_theta_max;

        var cos_theta = (cos_theta_max - 1.0) * u.x + 1.0;
        var sin2_theta = 1.0 - cos_theta * cos_theta;
        if (sin2_theta_max < 0.00068523) {
            sin2_theta = sin2_theta_max * u.x;
            cos_theta = m.cfSqrt(1.0 - sin2_theta);
            one_minus_cos_max = sin2_theta_max * 0.5;
        }
        if (!(one_minus_cos_max > 0.0)) return invalid;

        const cos_alpha = sin2_theta / sin_theta_max +
            cos_theta * m.cfSafeSqrt(1.0 - sin2_theta / sin2_theta_max);
        const sin_alpha = m.cfSafeSqrt(1.0 - cos_alpha * cos_alpha);

        const phi = u.y * 2.0 * types.pi;
        const w = vm.sphericalDirection(sin_alpha, cos_alpha, phi);
        const sampling_frame = Frame.fromZ(p_center.sub(ctx.p).norm());
        var n = sampling_frame.fromLocal(w.neg());
        const p = p_center.add(n.scale(self.radius));
        if (!self.is_full_sphere) {
            // Reject missing directions without resampling. The far root can be
            // the first visible point when the near root is outside the cuts.
            const wi = p.sub(ctx.p);
            if (wi.lenSq() == 0) return invalid;
            const ray = ctx.spawnRay(wi.norm());
            const hit = self.intersect(ray, types.inf, null, null, -1, 0) orelse return invalid;
            return .{
                .p = hit.intr.p,
                .p_err = hit.intr.p_err,
                .n = hit.intr.n,
                .uv = hit.intr.uv,
                .time = ctx.time,
                .pdf = 1.0 / (2.0 * types.pi * one_minus_cos_max),
                .valid = true,
            };
        }
        if (self.reverse_orientation) n = n.neg();

        const p_obj = Transform.matApplyPoint(&self.render_from_obj.m_inv, p);
        const theta = m.cfSafeAcos(types.fclamp(p_obj.z / self.radius, -1.0, 1.0));
        var sphere_phi = m.cfAtan2(p_obj.y, p_obj.x);
        if (sphere_phi < 0.0) sphere_phi += 2.0 * types.pi;
        const dtheta = self.theta_z_max - self.theta_z_min;

        var ss = ShapeSample{
            .p = p,
            .p_err = p.abs().scale(vm.gamma(5)),
            .n = n,
            .uv = Vec2.init(sphere_phi / self.phi_max, if (dtheta != 0.0) ((theta - self.theta_z_min) / dtheta) else 0.0),
            .time = ctx.time,
            .pdf = 1.0 / (2.0 * types.pi * one_minus_cos_max),
            .valid = true,
        };
        roundHitBounds(&ss.p, &ss.p_err);
        return ss;
    }

    pub fn pdfFromCtx(self: *const Sphere, ctx: *const ShapeSampleContext, wi: Vec3) Float {
        if (!(self.area() > 0)) return 0;
        const p_center = self.render_from_obj.applyPoint(Vec3.zero());
        const p_origin = ctx.offsetOrigin(p_center.sub(ctx.p));
        if (Vec3.distSq(p_origin, p_center) <= self.radius * self.radius) {
            const ray = ctx.spawnRay(wi);
            const hit = self.intersect(ray, types.inf, null, null, -1, 0.0) orelse return 0.0;
            return areaToSolidAnglePdf(1.0 / self.area(), hit.intr.n, wi, Vec3.distSq(ctx.p, hit.intr.p));
        }

        if (!self.is_full_sphere and !self.intersectP(ctx.spawnRay(wi), types.inf, null, null, -1, 0))
            return 0;
        const sin2_theta_max = (self.radius * self.radius) / Vec3.distSq(ctx.p, p_center);
        const cos_theta_max = m.cfSafeSqrt(1.0 - sin2_theta_max);
        var one_minus_cos_max = 1.0 - cos_theta_max;
        if (sin2_theta_max < 0.00068523) one_minus_cos_max = sin2_theta_max * 0.5;
        return if (one_minus_cos_max > 0.0) (1.0 / (2.0 * types.pi * one_minus_cos_max)) else 0.0;
    }
};

pub const Cylinder = struct {
    render_from_obj: Transform = Transform.identity(),
    radius: Float = 1.0,
    z_min: Float = -1.0,
    z_max: Float = 1.0,
    phi_max: Float = 2.0 * types.pi,
    reverse_orientation: bool = false,

    pub fn init(
        render_from_obj: Transform,
        reverse_orientation: bool,
        radius: Float,
        z_min: Float,
        z_max: Float,
        phi_max_deg: Float,
    ) Cylinder {
        return .{
            .render_from_obj = render_from_obj,
            .radius = radius,
            .z_min = types.fmin(z_min, z_max),
            .z_max = types.fmax(z_min, z_max),
            .phi_max = vm.radians(types.fclamp(phi_max_deg, 0.0, 360.0)),
            .reverse_orientation = reverse_orientation,
        };
    }

    pub fn bounds(self: *const Cylinder) Bounds3 {
        const r = m.cfFabs(self.radius);
        return self.render_from_obj.applyBounds(Bounds3.init(Vec3.init(-r, -r, self.z_min), Vec3.init(r, r, self.z_max)));
    }

    pub inline fn normalBounds(self: *const Cylinder) DirectionCone {
        _ = self;
        return DirectionCone.entireSphere();
    }

    pub inline fn area(self: *const Cylinder) Float {
        return (self.z_max - self.z_min) * self.radius * self.phi_max;
    }

    fn basicIntersect(self: *const Cylinder, r: Ray, t_max: Float) ?QuadricHit {
        if (!(t_max > 0.0)) return null;
        const oi = xfInvPointIv(&self.render_from_obj, r.o);
        const di = xfInvVecIv(&self.render_from_obj, r.d);

        const a = di.x.sqr().add(di.y.sqr());
        if (!(a.lo > 0.0)) return null;
        const b = Interval.scale(2.0, di.x.mul(oi.x).add(di.y.mul(oi.y)));
        const rad_iv = Interval.exact(self.radius);
        const c = oi.x.sqr().add(oi.y.sqr()).sub(rad_iv.sqr());

        const f = b.div(Interval.scale(2.0, a));
        const vx = oi.x.sub(f.mul(di.x));
        const vy = oi.y.sub(f.mul(di.y));
        const len_iv = vx.sqr().add(vy.sqr()).sqrt();
        const discrim = Interval.scale(4.0, a).mul(rad_iv.add(len_iv)).mul(rad_iv.sub(len_iv));
        if (!(discrim.lo >= 0.0)) return null;

        const root_disc = discrim.sqrt();
        const q = if (b.mid() < 0.0)
            Interval.scale(-0.5, b.sub(root_disc))
        else
            Interval.scale(-0.5, b.add(root_disc));
        var t0 = q.div(a);
        var t1 = if (q.lo <= 0.0 and q.hi >= 0.0) t0 else c.div(q);
        if (t0.lo > t1.lo) {
            const tmp = t0;
            t0 = t1;
            t1 = tmp;
        }

        if (t0.hi > t_max or t1.lo <= 0.0) return null;

        const o_mid = Vec3.init(oi.x.mid(), oi.y.mid(), oi.z.mid());
        const d_mid = Vec3.init(di.x.mid(), di.y.mid(), di.z.mid());
        const cands = [2]Interval{ t0, t1 };
        for (0..2) |k| {
            if (k == 1 and cands[1].lo == cands[0].lo and cands[1].hi == cands[0].hi) break;
            if (!(cands[k].lo > 0.0) or !(cands[k].hi <= t_max)) continue;
            const th = cands[k].mid();
            if (!m.cfIsfinite(th)) continue;
            var ph = o_mid.add(d_mid.scale(th));
            const hit_rad = m.cfSqrt(ph.x * ph.x + ph.y * ph.y);
            if (hit_rad > 0.0) {
                ph.x *= self.radius / hit_rad;
                ph.y *= self.radius / hit_rad;
            }
            var phi = m.cfAtan2(ph.y, ph.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
            if (ph.z < self.z_min or ph.z > self.z_max or phi > self.phi_max) continue;
            return .{ .t_hit = th, .p_obj = ph, .phi = phi };
        }
        return null;
    }

    fn siFromHit(self: *const Cylinder, qh: QuadricHit, wo: Vec3, time: Float) SurfaceInteraction {
        var p_hit = qh.p_obj;
        const u = qh.phi / self.phi_max;
        const dz = self.z_max - self.z_min;
        const v: Float = if (dz != 0.0) ((p_hit.z - self.z_min) / dz) else 0.0;

        const dpdu = Vec3.init(-self.phi_max * p_hit.y, self.phi_max * p_hit.x, 0.0);
        const dpdv = Vec3.init(0.0, 0.0, dz);
        const d2pduu = Vec3.init(p_hit.x, p_hit.y, 0.0).scale(-self.phi_max * self.phi_max);

        const E = Vec3.dot(dpdu, dpdu);
        const F = Vec3.dot(dpdu, dpdv);
        const G = Vec3.dot(dpdv, dpdv);
        const n = Vec3.cross(dpdu, dpdv).norm();
        const e = Vec3.dot(n, d2pduu);
        const egf2 = vm.diffOfProducts(E, G, F, F);
        const inv_egf2: Float = if (egf2 == 0.0) 0.0 else (1.0 / egf2);
        const dndu = dpdu.scale((-e * G) * inv_egf2).add(dpdv.scale((e * F) * inv_egf2));
        const dndv = Vec3.zero();

        var p_err = Vec3.init(m.cfFabs(p_hit.x), m.cfFabs(p_hit.y), 0.0).scale(vm.gamma(3));
        const flip_normal = self.reverse_orientation != self.render_from_obj.swaps_handedness;
        const wo_obj = self.render_from_obj.applyInvVec(wo);

        var si_obj: SurfaceInteraction = undefined;
        roundHitBounds(&p_hit, &p_err);
        siInitGeom(&si_obj, p_hit, p_err, Vec2.init(u, v), wo_obj, dpdu, dpdv, dndu, dndv, time, flip_normal, 0);
        var si = self.render_from_obj.applySurfaceInteraction(&si_obj);
        roundHitBounds(&si.p, &si.p_err);
        return si;
    }

    pub fn intersect(
        self: *const Cylinder,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        return intersectQuadric(self, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u);
    }

    pub fn intersectP(
        self: *const Cylinder,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) bool {
        if (alpha_tex_id < 0 or alpha_fn == null) return self.basicIntersect(ray, t_max) != null;
        return self.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u) != null;
    }

    pub fn sample(self: *const Cylinder, u: Vec2) ShapeSample {
        var ss = ShapeSample{};
        const a = self.area();
        if (!(a > 0.0)) return ss;
        const z = types.flerp(u.x, self.z_min, self.z_max);
        const phi = u.y * self.phi_max;
        const sc = m.cfSincos(phi);
        var p_obj = Vec3.init(self.radius * sc.c, self.radius * sc.s, z);
        const hit_rad = m.cfSqrt(p_obj.x * p_obj.x + p_obj.y * p_obj.y);
        if (hit_rad > 0.0) {
            p_obj.x *= self.radius / hit_rad;
            p_obj.y *= self.radius / hit_rad;
        }
        var p_obj_err = Vec3.init(m.cfFabs(p_obj.x), m.cfFabs(p_obj.y), 0.0).scale(vm.gamma(3));
        var n = self.render_from_obj.applyNormal(Vec3.init(p_obj.x, p_obj.y, 0.0)).norm();
        if (self.reverse_orientation) n = n.neg();
        const dz = self.z_max - self.z_min;
        ss.n = n;
        ss.uv = Vec2.init(phi / self.phi_max, if (dz != 0.0) ((p_obj.z - self.z_min) / dz) else 0.0);
        roundHitBounds(&p_obj, &p_obj_err);
        const pe = self.render_from_obj.applyPointErr(p_obj, p_obj_err);
        ss.p = pe.p;
        ss.p_err = pe.err;
        roundHitBounds(&ss.p, &ss.p_err);
        ss.pdf = 1.0 / a;
        ss.valid = true;
        return ss;
    }

    pub inline fn pdf(self: *const Cylinder) Float {
        const a = self.area();
        return if (a > 0.0) (1.0 / a) else 0.0;
    }

    pub fn sampleFromCtx(self: *const Cylinder, ctx: *const ShapeSampleContext, u: Vec2) ShapeSample {
        const invalid = ShapeSample{};
        var ss = self.sample(u);
        if (!ss.valid) return invalid;
        ss.time = ctx.time;
        var wi = ss.p.sub(ctx.p);
        const d2 = wi.lenSq();
        if (d2 == 0.0) return invalid;
        wi = wi.div(m.cfSqrt(d2));
        ss.pdf = areaToSolidAnglePdf(ss.pdf, ss.n, wi, d2);
        if (ss.pdf == 0) return invalid;
        return ss;
    }

    pub fn pdfFromCtx(self: *const Cylinder, ctx: *const ShapeSampleContext, wi: Vec3) Float {
        const ray = ctx.spawnRay(wi);
        const hit = self.intersect(ray, types.inf, null, null, -1, 0.0) orelse return 0.0;
        return areaToSolidAnglePdf(1.0 / self.area(), hit.intr.n, wi, Vec3.distSq(ctx.p, hit.intr.p));
    }
};

pub const Disk = struct {
    render_from_obj: Transform = Transform.identity(),
    height: Float = 0.0,
    radius: Float = 1.0,
    inner_radius: Float = 0.0,
    phi_max: Float = 2.0 * types.pi,
    reverse_orientation: bool = false,

    pub fn init(
        render_from_obj: Transform,
        reverse_orientation: bool,
        height: Float,
        radius: Float,
        inner_radius: Float,
        phi_max_deg: Float,
    ) Disk {
        return .{
            .render_from_obj = render_from_obj,
            .height = height,
            .radius = radius,
            .inner_radius = inner_radius,
            .phi_max = vm.radians(types.fclamp(phi_max_deg, 0.0, 360.0)),
            .reverse_orientation = reverse_orientation,
        };
    }

    pub fn bounds(self: *const Disk) Bounds3 {
        const r = m.cfFabs(self.radius);
        return self.render_from_obj.applyBounds(Bounds3.init(Vec3.init(-r, -r, self.height), Vec3.init(r, r, self.height)));
    }

    pub fn normalBounds(self: *const Disk) DirectionCone {
        var n = self.render_from_obj.applyNormal(Vec3.init(0, 0, 1));
        if (self.reverse_orientation) n = n.neg();
        return DirectionCone.fromDir(n);
    }

    pub inline fn area(self: *const Disk) Float {
        return self.phi_max * 0.5 * (self.radius * self.radius - self.inner_radius * self.inner_radius);
    }

    const DiskHit = struct { p: Vec3, phi: Float, dist2: Float, t: Float };

    fn basicIntersect(self: *const Disk, ray: Ray, t_max: Float) ?DiskHit {
        if (!(t_max > 0.0)) return null;
        // Disk::BasicIntersect uses the transformed interval midpoints
        // and an unfused multiply-add for the point on the plane.
        const oi = xfInvPointIv(&self.render_from_obj, ray.o);
        const di = xfInvVecIv(&self.render_from_obj, ray.d);
        const dz = di.z.mid();
        if (dz == 0.0) return null;

        const t_hit = (self.height - oi.z.mid()) / dz;
        if (!(t_hit > 0.0 and t_hit < t_max)) return null;
        const p_hit = Vec3.init(oi.x.mid() + t_hit * di.x.mid(), oi.y.mid() + t_hit * di.y.mid(), self.height);
        const dist2 = p_hit.x * p_hit.x + p_hit.y * p_hit.y;
        if (!(dist2 <= self.radius * self.radius and dist2 >= self.inner_radius * self.inner_radius)) {
            return null;
        }

        var phi: Float = if (p_hit.x == 0 and p_hit.y == 0) 0 else m.cfAtan2(p_hit.y, p_hit.x);
        if (phi < 0.0) phi += 2.0 * types.pi;
        if (!(phi <= self.phi_max)) return null;
        return .{ .p = p_hit, .phi = phi, .dist2 = dist2, .t = t_hit };
    }

    pub fn intersect(
        self: *const Disk,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        const hit = self.basicIntersect(ray, t_max) orelse return null;
        const p_hit = hit.p;
        const phi = hit.phi;
        const dist2 = hit.dist2;
        const t_hit = hit.t;
        const r_hit = m.cfSqrt(dist2);
        const u = phi / self.phi_max;
        const dr = self.radius - self.inner_radius;
        const v: Float = if (dr != 0.0) ((self.radius - r_hit) / dr) else 0.0;

        if (!alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, Vec2.init(u, v), 0, ray, t_hit, alpha_u)) {
            return null;
        }

        var dpdu = Vec3.init(-self.phi_max * p_hit.y, self.phi_max * p_hit.x, 0.0);
        const dpdv = if (r_hit > 0.0)
            Vec3.init(p_hit.x, p_hit.y, 0.0).scale(self.inner_radius - self.radius).div(r_hit)
        else
            Vec3.init(self.inner_radius - self.radius, 0.0, 0.0);
        if (r_hit == 0.0) dpdu = Vec3.init(0.0, self.phi_max * self.radius, 0.0);
        const flip_normal = self.reverse_orientation != self.render_from_obj.swaps_handedness;
        const wo_obj = self.render_from_obj.applyInvVec(ray.d.neg());
        var si_obj: SurfaceInteraction = undefined;
        siInitGeom(&si_obj, p_hit, Vec3.zero(), Vec2.init(u, v), wo_obj, dpdu, dpdv, Vec3.zero(), Vec3.zero(), ray.time, flip_normal, 0);
        var out_si = self.render_from_obj.applySurfaceInteraction(&si_obj);
        roundHitBounds(&out_si.p, &out_si.p_err);
        return .{ .intr = out_si, .t_hit = t_hit };
    }

    pub fn intersectP(
        self: *const Disk,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) bool {
        const hit = self.basicIntersect(ray, t_max) orelse return false;
        if (alpha_tex_id >= 0 and alpha_fn != null) {
            const r_hit = m.cfSqrt(hit.dist2);
            const u = hit.phi / self.phi_max;
            const dr = self.radius - self.inner_radius;
            const v: Float = if (dr != 0.0) ((self.radius - r_hit) / dr) else 0.0;
            return alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, Vec2.init(u, v), 0, ray, hit.t, alpha_u);
        }
        return true;
    }

    pub fn sample(self: *const Disk, u: Vec2) ShapeSample {
        var ss = ShapeSample{};
        const a = self.area();
        if (!(a > 0.0)) return ss;
        var p_obj: Vec3 = undefined;
        var phi: Float = undefined;
        var r_s: Float = undefined;
        if (self.inner_radius == 0 and self.phi_max >= 2.0 * types.pi) {
            const pd = samp.sampleUniformDiskConcentric(u);
            p_obj = Vec3.init(pd.x * self.radius, pd.y * self.radius, self.height);
            phi = m.cfAtan2(pd.y, pd.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
            r_s = m.cfSqrt(p_obj.x * p_obj.x + p_obj.y * p_obj.y);
        } else {
            r_s = m.cfSqrt(types.flerp(u.x, self.inner_radius * self.inner_radius, self.radius * self.radius));
            phi = if (r_s == 0) 0 else u.y * self.phi_max;
            const sc = m.cfSincos(phi);
            p_obj = Vec3.init(r_s * sc.c, r_s * sc.s, self.height);
        }
        const pe = self.render_from_obj.applyPointErr(p_obj, Vec3.zero());
        var n = self.render_from_obj.applyNormal(Vec3.init(0.0, 0.0, 1.0)).norm();
        if (self.reverse_orientation) n = n.neg();

        const dr = self.radius - self.inner_radius;
        ss.p = pe.p;
        ss.p_err = pe.err;
        roundHitBounds(&ss.p, &ss.p_err);
        ss.n = n;
        ss.uv = Vec2.init(
            if (self.phi_max > 0.0) (phi / self.phi_max) else 0.0,
            if (dr != 0.0) ((self.radius - r_s) / dr) else 0.0,
        );
        ss.pdf = 1.0 / a;
        ss.valid = true;
        return ss;
    }

    pub inline fn pdf(self: *const Disk) Float {
        const a = self.area();
        return if (a > 0.0) (1.0 / a) else 0.0;
    }

    pub fn sampleFromCtx(self: *const Disk, ctx: *const ShapeSampleContext, u: Vec2) ShapeSample {
        const invalid = ShapeSample{};
        var ss = self.sample(u);
        if (!ss.valid) return invalid;
        ss.time = ctx.time;
        var wi = ss.p.sub(ctx.p);
        const d2 = wi.lenSq();
        if (d2 == 0.0) return invalid;
        wi = wi.div(m.cfSqrt(d2));
        ss.pdf = areaToSolidAnglePdf(ss.pdf, ss.n, wi, d2);
        if (ss.pdf == 0) return invalid;
        return ss;
    }

    pub fn pdfFromCtx(self: *const Disk, ctx: *const ShapeSampleContext, wi: Vec3) Float {
        if (!(self.area() > 0)) return 0;
        const ray = ctx.spawnRay(wi);
        const hit = self.intersect(ray, types.inf, null, null, -1, 0.0) orelse return 0.0;
        return areaToSolidAnglePdf(1.0 / self.area(), hit.intr.n, wi, Vec3.distSq(ctx.p, hit.intr.p));
    }
};

// ============================================================================
// 7. Cubic Bezier Curves (Flat, Cylinder with #568 Fix, Ribbon) & HotCurve
// ============================================================================

pub const CurveType = enum(u8) {
    flat = 0,
    cylinder = 1,
    ribbon = 2,
};

pub const CurveCommon = struct {
    cp: [4]Vec3 = .{ Vec3.zero(), Vec3.zero(), Vec3.zero(), Vec3.zero() },
    width: [2]Float = .{ 0, 0 },
    n: [2]Vec3 = .{ Vec3.zero(), Vec3.zero() },
    normal_angle: Float = 0,
    inv_sin_normal_angle: Float = 0,
    type: CurveType = .flat,
    reverse_orientation: bool = false,
    transform_swaps_handedness: bool = false,

    pub fn init(
        cp: [4]Vec3,
        w0: Float,
        w1: Float,
        curve_type: CurveType,
        ribbon_n: ?[2]Vec3,
        reverse_orientation: bool,
        transform_swaps_handedness: bool,
    ) CurveCommon {
        var cc = CurveCommon{
            .cp = cp,
            .width = .{ w0, w1 },
            .type = curve_type,
            .reverse_orientation = reverse_orientation,
            .transform_swaps_handedness = transform_swaps_handedness,
        };
        if (curve_type == .ribbon) {
            if (ribbon_n) |rn| {
                cc.n[0] = rn[0].norm();
                cc.n[1] = rn[1].norm();
                cc.normal_angle = angleBetween(cc.n[0], cc.n[1]);
                const sn = m.cfSin(cc.normal_angle);
                cc.inv_sin_normal_angle = if (sn != 0.0) (1.0 / sn) else 0.0;
            }
        }
        return cc;
    }
};

pub const CurveRibbonData = struct {
    n0: Vec3 = .{},
    n1: Vec3 = .{},
    normal_angle: Float = 0,
    inv_sin_normal_angle: Float = 0,
};

pub const hc_group_mask: u32 = 0x00FF_FFFF;
pub const hc_type_shift: u5 = 24;
pub const hc_type_mask: u32 = 0x0300_0000;
pub const hc_flag_flip_normal: u32 = 1 << 26;
pub const hc_flag_has_alpha: u32 = 1 << 27;

/// 64-byte FP32 parent curve record for direct BVH leaf traversal.
pub const HotCurve = struct {
    cp: [4]Vec3 = @splat(Vec3.zero()), // Parent object-space control points
    width: [2]Float = .{ 0, 0 },
    u_min_q: u16 = 0,
    du_m1_q: u16 = 0,
    group_flags: u32 = 0,

    pub inline fn uMin(self: *const HotCurve) Float {
        return @as(Float, @floatFromInt(self.u_min_q)) * (1.0 / 65536.0);
    }

    pub inline fn du(self: *const HotCurve) Float {
        return @as(Float, @floatFromInt(@as(u32, self.du_m1_q) + 1)) * (1.0 / 65536.0);
    }

    pub inline fn uMax(self: *const HotCurve) Float {
        return self.uMin() + self.du();
    }

    pub inline fn group(self: *const HotCurve) u32 {
        return self.group_flags & hc_group_mask;
    }

    pub inline fn curveType(self: *const HotCurve) CurveType {
        return @fromBackingInt(@intCast(@as(u8, @truncate((self.group_flags >> hc_type_shift) & 3))));
    }

    pub inline fn hasAlpha(self: *const HotCurve) bool {
        return (self.group_flags & hc_flag_has_alpha) != 0;
    }

    // Keep the segment unchanged when the squared direction overflows or
    // underflows. The BVH and alpha tests use the original ray parameter.
    fn scaleRay(ray: *Ray) Float {
        const len2 = ray.d.lenSq();
        if (len2 >= std.math.floatMin(Float) and m.cfIsfinite(len2)) return 1;
        const scale = ray.d.abs().maxComp();
        if (!(scale > 0) or !m.cfIsfinite(scale)) return 0;
        ray.d = ray.d.div(scale);
        return scale;
    }

    fn frame(self: *const HotCurve, ray: Ray, scale: Float, cp: *[4]Vec3) Transform {
        cp.* = curveCubicSubseg(self.cp, self.uMin(), self.uMax());
        var dx = Vec3.directionCross(ray.d, cp[3].sub(cp[0]));
        if (dx.lenSq() == 0) dx = vm.coordinateSystem(ray.d.interactionNorm()).v2;
        // At a distant origin even an entire step can disappear on addition.
        const to = ray.o.add(ray.d);
        if (scale != 1 or (to.x == ray.o.x and to.y == ray.o.y and to.z == ray.o.z)) {
            for (cp) |*p| p.* = p.sub(ray.o);
            return Transform.lookAt(Vec3.zero(), ray.d, dx);
        }
        return Transform.lookAt(ray.o, to, dx);
    }

    pub fn intersectRaw(
        self: *const HotCurve,
        ribbon: ?*const CurveRibbonData,
        alpha_tex_id: i32,
        xf: *const Transform,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        orig_ray: Ray,
        alpha_u: Float,
        out_hit: ?*CurveHit,
    ) bool {
        var dt: Float = undefined;
        var limit = t_max;
        var ray = xf.applyInvGeometryRay(orig_ray, &limit, &dt);
        const scale = scaleRay(&ray);
        if (scale == 0) return false;
        const len = ray.d.len();
        const width = types.fmax(self.width[0], self.width[1]);
        if (!(len > 0 and width > 0 and limit > 0)) return false;
        // Each of the ten levels has at most one pending right sibling.
        var stack: [11]CurveSegment = undefined;
        var n: usize = 1;
        var cp: [4]Vec3 = undefined;
        const tr = self.frame(ray, scale, &cp);
        for (&cp) |*p| p.* = tr.applyPoint(p.*);
        stack[0] = .{ .p = cp, .u0 = self.uMin(), .u1 = self.uMax(), .depth = curveDepth(cp, width) };
        var found = false;
        while (n != 0) {
            n -= 1;
            const s = stack[n];
            var p = s.p;
            const hw = 0.5 * types.fmax(types.flerp(s.u0, self.width[0], self.width[1]), types.flerp(s.u1, self.width[0], self.width[1]));
            const b = Bounds3.init(p[0], p[1]).unionBox(Bounds3.init(p[2], p[3]));
            if (b.pmin.x - hw > 0 or b.pmax.x + hw < 0 or b.pmin.y - hw > 0 or b.pmax.y + hw < 0 or
                b.pmax.z + hw < 0 or (b.pmin.z - hw) / len / scale > limit) continue;
            if (s.depth > 0) {
                s.subdivide(&stack[n + 1], &stack[n]); // LIFO, left child first
                n += 2;
                continue;
            }
            // Scale the transverse coordinates and width together. Depth
            // stays in object units for the segment test.
            var extent = width;
            for (p) |point| extent = @max(extent, @abs(point.x), @abs(point.y));
            const plane_scale = vm.geometryScale(extent);
            if (plane_scale != 1) {
                for (&p) |*point| {
                    point.x /= plane_scale;
                    point.y /= plane_scale;
                }
            }
            if ((p[1].y - p[0].y) * -p[0].y + p[0].x * (p[0].x - p[1].x) < 0 or
                (p[2].y - p[3].y) * -p[3].y + p[3].x * (p[3].x - p[2].x) < 0) continue;
            const dx = p[3].x - p[0].x;
            const dy = p[3].y - p[0].y;
            const denom = dx * dx + dy * dy;
            if (denom == 0) continue;
            // v4 Dot(Vector2f, Vector2f) compensates the two products.
            const w = vm.sumOfProducts(-p[0].x, dx, -p[0].y, dy) / denom;
            const u = types.fclamp(types.flerp(w, s.u0, s.u1), s.u0, s.u1);
            var hit_w = types.flerp(u, self.width[0], self.width[1]);
            var normal = Vec3.zero();
            if (ribbon) |rib| {
                const a = rib.normal_angle;
                normal = if (a == 0) rib.n0 else rib.n0.scale(m.cfSin((1 - u) * a) * rib.inv_sin_normal_angle).add(rib.n1.scale(m.cfSin(u * a) * rib.inv_sin_normal_angle));
                hit_w *= Vec3.absDotNormal(ray.d, normal) / len;
            }
            var dp: Vec3 = undefined;
            const pc = curveEval(p, types.fclamp(w, 0, 1), &dp);
            const d2 = pc.x * pc.x + pc.y * pc.y;
            const plane_width = hit_w / plane_scale;
            if (!(plane_width > 0) or d2 > plane_width * plane_width * 0.25) continue;
            // A multiply-back can round down and exclude the reported endpoint.
            const local_t = pc.z / len;
            if (pc.z < 0 or !(local_t / scale <= limit)) continue;
            if (found and local_t > out_hit.?.local_t) continue;
            const t = Transform.restoreRayParameter(local_t / scale, dt);
            const dv = m.cfSqrt(d2) / plane_width;
            const v = 0.5 + (if (dp.x * -pc.y + pc.x * dp.y > 0) dv else -dv);
            if (alpha_tex_id >= 0 and alpha_fn != null and !alphaTest(alpha_fn, alpha_ctx, alpha_tex_id, Vec2.init(u, v), 0, orig_ray, t, alpha_u)) continue;
            const hit = out_hit orelse return true;
            hit.* = .{ .t = t, .local_t = local_t, .u = u, .v = v, .hit_width = hit_w, .n_hit = normal };
            found = true;
        }
        return found;
    }

    pub fn fillSi(self: *const HotCurve, hit: *const CurveHit, xf: *const Transform, orig_ray: Ray) SurfaceInteraction {
        var ray = xf.applyInvGeometryRay(orig_ray, null, null);
        const scale = scaleRay(&ray);
        var dpdu: Vec3 = undefined;
        _ = curveEval(self.cp, hit.u, &dpdu);
        const tangent_scale = vm.geometryScale(dpdu.abs().maxComp());
        const tangent = if (tangent_scale == 1) dpdu else dpdu.div(tangent_scale);
        var dpdv: Vec3 = undefined;
        if (self.curveType() == .ribbon) {
            dpdv = Vec3.cross(hit.n_hit, tangent).interactionNorm().scale(hit.hit_width);
        } else {
            var cp: [4]Vec3 = undefined;
            const tr = self.frame(ray, scale, &cp);
            const d = tr.applyVec(tangent);
            var dv = Vec3.init(-d.y, d.x, 0).interactionNorm().scale(hit.hit_width);
            if (self.curveType() == .cylinder) {
                const rot = Transform.rotate(types.flerp(hit.v, -90, 90), d);
                dv = rot.applyVec(dv);
            }
            dpdv = tr.applyInvVec(dv);
        }
        const flip = (self.group_flags & hc_flag_flip_normal) != 0;
        var si: SurfaceInteraction = undefined;
        // Read back Point3fi in object space and again in rendering space
        // before offsetting any secondary rays.
        var p = ray.at(hit.local_t);
        var err = Vec3.splat(hit.hit_width);
        roundHitBounds(&p, &err);
        siInitGeom(&si, p, err, Vec2.init(hit.u, hit.v), ray.d.neg(), dpdu, dpdv, Vec3.zero(), Vec3.zero(), ray.time, flip, 0);
        var result = xf.applySurfaceInteraction(&si);
        roundHitBounds(&result.p, &result.p_err);
        return result;
    }
};

comptime {
    if (!types.float_as_double) {
        std.debug.assert(@sizeOf(HotCurve) == 64);
    }
}

pub const CurveHit = struct {
    t: Float = 0, // Caller ray, used to order hits
    local_t: Float = 0, // Shifted, rescaled ray, used to evaluate the hit
    u: Float = 0, // Parent parameter
    v: Float = 0, // Transverse parameter in [0, 1]
    hit_width: Float = 0,
    n_hit: Vec3 = .{}, // Ribbon interpolated normal
};

pub fn blossomCubic(cp: [4]Vec3, t0: Float, t1: Float, t2: Float) Vec3 {
    const a0 = Vec3.lerp(t0, cp[0], cp[1]);
    const a1 = Vec3.lerp(t0, cp[1], cp[2]);
    const a2 = Vec3.lerp(t0, cp[2], cp[3]);
    const b0 = Vec3.lerp(t1, a0, a1);
    const b1 = Vec3.lerp(t1, a1, a2);
    return Vec3.lerp(t2, b0, b1);
}

pub fn curveCubicSubseg(cp: [4]Vec3, u_min: Float, u_max: Float) [4]Vec3 {
    return .{
        blossomCubic(cp, u_min, u_min, u_min),
        blossomCubic(cp, u_min, u_min, u_max),
        blossomCubic(cp, u_min, u_max, u_max),
        blossomCubic(cp, u_max, u_max, u_max),
    };
}

pub fn curveElevateQuadToCubic(q: [3]Vec3) [4]Vec3 {
    return .{
        q[0],
        Vec3.lerp(2.0 / 3.0, q[0], q[1]),
        Vec3.lerp(1.0 / 3.0, q[1], q[2]),
        q[2],
    };
}

pub fn curveBsplineToBezier(bs: [4]Vec3) [4]Vec3 {
    const p01 = Vec3.lerp(2.0 / 3.0, bs[0], bs[1]);
    const p12 = Vec3.lerp(1.0 / 3.0, bs[1], bs[2]);
    const p21 = Vec3.lerp(2.0 / 3.0, bs[1], bs[2]);
    const p23 = Vec3.lerp(1.0 / 3.0, bs[2], bs[3]);
    return .{
        Vec3.lerp(0.5, p01, p12),
        p12,
        p21,
        Vec3.lerp(0.5, p21, p23),
    };
}

fn curveEval(p: [4]Vec3, u: Float, deriv: *Vec3) Vec3 {
    const a = Vec3.lerp(u, p[0], p[1]);
    const b = Vec3.lerp(u, p[1], p[2]);
    const c = Vec3.lerp(u, p[2], p[3]);
    const l = Vec3.lerp(u, a, b);
    const r = Vec3.lerp(u, b, c);
    const d = r.sub(l);
    deriv.* = if (d.lenSq() > 0) d.scale(3) else p[3].sub(p[0]);
    return Vec3.lerp(u, l, r);
}

const CurveSegment = struct {
    p: [4]Vec3,
    u0: Float,
    u1: Float,
    depth: i32,

    fn subdivide(s: *const CurveSegment, left: *CurveSegment, right: *CurveSegment) void {
        const p = s.p;
        const mid = p[0].add(p[1].scale(3)).add(p[2].scale(3)).add(p[3]).scale(0.125);
        const u = (s.u0 + s.u1) / 2;
        left.* = .{
            .p = .{ p[0], p[0].add(p[1]).scale(0.5), p[0].add(p[1].scale(2)).add(p[2]).scale(0.25), mid },
            .u0 = s.u0,
            .u1 = u,
            .depth = s.depth - 1,
        };
        right.* = .{
            .p = .{ mid, p[1].add(p[2].scale(2)).add(p[3]).scale(0.25), p[2].add(p[3]).scale(0.5), p[3] },
            .u0 = u,
            .u1 = s.u1,
            .depth = s.depth - 1,
        };
    }
};

fn curveDepth(cp: [4]Vec3, width: Float) i32 {
    var l0: Float = 0;
    for (0..2) |i| {
        const d = cp[i].sub(cp[i + 1].scale(2)).add(cp[i + 2]);
        l0 = types.fmax(l0, d.abs().maxComp());
    }
    const arg: Float = @as(f32, @as(f32, 1.41421356237) * 6) * l0 / (8 * (width * @as(f32, 0.05)));
    var max_depth: i32 = 0;
    if (arg > 1.0) {
        const l2: i32 = if (types.float_as_double) blk: {
            const bits = types.f64ToU64(arg);
            const e_raw: i32 = @as(i32, @intCast(bits >> 52)) - 1023;
            const sig: u64 = bits & 0x000F_FFFF_FFFF_FFFF;
            break :blk e_raw + @as(i32, if (sig >= 0x0006a09e667f3bcd) 1 else 0);
        } else blk: {
            const bits = types.f32ToU32(arg);
            const e_raw: i32 = @as(i32, @intCast(bits >> 23)) - 127;
            const sig: u32 = bits & 0x007F_FFFF;
            break :blk e_raw + @as(i32, if (sig >= 0x003504F3) 1 else 0);
        };
        max_depth = std.math.clamp(l2 >> 1, 0, 10);
    }
    return max_depth;
}

pub const Curve = struct {
    cp: [4]Vec3 = .{ Vec3.zero(), Vec3.zero(), Vec3.zero(), Vec3.zero() },
    width: [2]Float = .{ 0, 0 },
    u_min: Float = 0,
    u_max: Float = 1,
    n: [2]Vec3 = .{ Vec3.zero(), Vec3.zero() },
    normal_angle: Float = 0,
    inv_sin_normal_angle: Float = 0,
    type: CurveType = .flat,
    split_depth: u8 = 0,
    reverse_orientation: bool = false,
    transform_swaps_handedness: bool = false,

    pub fn init(
        cp: [4]Vec3,
        w0: Float,
        w1: Float,
        curve_type: CurveType,
        ribbon_n: ?[2]Vec3,
        u_min: Float,
        u_max: Float,
        split_depth: u8,
        reverse_orientation: bool,
        transform_swaps_handedness: bool,
    ) Curve {
        var c = Curve{
            .cp = cp,
            .width = .{ w0, w1 },
            .u_min = u_min,
            .u_max = u_max,
            .type = curve_type,
            .split_depth = split_depth,
            .reverse_orientation = reverse_orientation,
            .transform_swaps_handedness = transform_swaps_handedness,
        };
        if (curve_type == .ribbon) {
            if (ribbon_n) |rn| {
                c.n[0] = rn[0].norm();
                c.n[1] = rn[1].norm();
                c.normal_angle = angleBetween(c.n[0], c.n[1]);
                const sn = m.cfSin(c.normal_angle);
                c.inv_sin_normal_angle = if (sn != 0.0) (1.0 / sn) else 0.0;
            }
        }
        return c;
    }

    pub fn fromCommon(common: *const CurveCommon, u_min: Float, u_max: Float, split_depth: u8) Curve {
        return .{
            .cp = common.cp,
            .width = common.width,
            .u_min = u_min,
            .u_max = u_max,
            .n = common.n,
            .normal_angle = common.normal_angle,
            .inv_sin_normal_angle = common.inv_sin_normal_angle,
            .type = common.type,
            .split_depth = split_depth,
            .reverse_orientation = common.reverse_orientation,
            .transform_swaps_handedness = common.transform_swaps_handedness,
        };
    }

    /// Splits curve into `(1 << split_depth)` parent-parameter sub-segments written to `out_segs`.
    pub fn split(self: *const Curve, out_segs: []Curve) usize {
        const shift: u4 = @intCast(@min(self.split_depth, 10));
        const n_segs: usize = @as(usize, 1) << shift;
        const n_segs_f: Float = @floatFromInt(n_segs);
        const du = (self.u_max - self.u_min) / n_segs_f;
        for (0..n_segs) |si| {
            var seg = self.*;
            const si_f: Float = @floatFromInt(si);
            const a = self.u_min + si_f * du;
            const b = if (si + 1 == n_segs) self.u_max else (self.u_min + @as(Float, @floatFromInt(si + 1)) * du);
            seg.u_min = a;
            seg.u_max = b;
            seg.split_depth = 0;
            out_segs[si] = seg;
        }
        return n_segs;
    }

    /// Extracts a single parent-parameter sub-segment `seg_idx` in `[0, 1 << split_depth)` on the fly.
    pub fn extractSubseg(self: *const Curve, seg_idx: u32) Curve {
        if (self.split_depth == 0) return self.*;
        const shift: u5 = @intCast(@min(self.split_depth, 10));
        const n_segs: u32 = @as(u32, 1) << shift;
        const n_segs_f: Float = @floatFromInt(n_segs);
        const du = (self.u_max - self.u_min) / n_segs_f;
        var seg = self.*;
        const si_f: Float = @floatFromInt(seg_idx);
        const a = self.u_min + si_f * du;
        const b = if (seg_idx + 1 == n_segs) self.u_max else (self.u_min + @as(Float, @floatFromInt(seg_idx + 1)) * du);
        seg.u_min = a;
        seg.u_max = b;
        seg.split_depth = 0;
        return seg;
    }

    pub fn packHot(
        self: *const Curve,
        group_id: u32,
        has_alpha: bool,
        out_hot: *HotCurve,
        out_ribbon: ?*CurveRibbonData,
    ) void {
        out_hot.cp = self.cp;
        out_hot.width = self.width;

        const u0_f = types.fclamp(m.cfFloor(self.u_min * 65536.0 + 0.5), 0.0, 65535.0);
        const u0_i: i32 = @intFromFloat(u0_f);
        const u1_f = types.fclamp(m.cfFloor(self.u_max * 65536.0 + 0.5), @as(Float, @floatFromInt(u0_i + 1)), 65536.0);
        const u1_i: i32 = @intFromFloat(u1_f);
        out_hot.u_min_q = @intCast(u0_i);
        out_hot.du_m1_q = @intCast(u1_i - u0_i - 1);

        var gf: u32 = (group_id & hc_group_mask) | ((@as(u32, @backingInt(self.type)) & 3) << hc_type_shift);
        if (self.reverse_orientation != self.transform_swaps_handedness) gf |= hc_flag_flip_normal;
        if (has_alpha) gf |= hc_flag_has_alpha;
        out_hot.group_flags = gf;

        if (out_ribbon) |rib| {
            if (self.type == .ribbon) {
                rib.n0 = self.n[0];
                rib.n1 = self.n[1];
                rib.normal_angle = self.normal_angle;
                rib.inv_sin_normal_angle = self.inv_sin_normal_angle;
            }
        }
    }

    pub fn bounds(self: *const Curve) Bounds3 {
        const cp: [4]Vec3 = if (!(self.u_min == 0.0 and self.u_max == 1.0))
            curveCubicSubseg(self.cp, self.u_min, self.u_max)
        else
            self.cp;
        var b = Bounds3.init(cp[0], cp[1]).unionBox(Bounds3.init(cp[2], cp[3]));
        const wa = types.flerp(self.u_min, self.width[0], self.width[1]);
        const wb = types.flerp(self.u_max, self.width[0], self.width[1]);
        const hw = 0.5 * types.fmax(wa, wb);
        b.pmin = b.pmin.sub(Vec3.splat(hw));
        b.pmax = b.pmax.add(Vec3.splat(hw));
        return b;
    }

    pub inline fn normalBounds(self: *const Curve) DirectionCone {
        _ = self;
        return DirectionCone.entireSphere();
    }

    pub fn area(self: *const Curve) Float {
        const cp: [4]Vec3 = if (!(self.u_min == 0.0 and self.u_max == 1.0))
            curveCubicSubseg(self.cp, self.u_min, self.u_max)
        else
            self.cp;
        const wa = types.flerp(self.u_min, self.width[0], self.width[1]);
        const wb = types.flerp(self.u_max, self.width[0], self.width[1]);
        const length = Vec3.dist(cp[0], cp[1]) + Vec3.dist(cp[1], cp[2]) + Vec3.dist(cp[2], cp[3]);
        return length * 0.5 * (wa + wb);
    }

    pub fn intersect(
        self: *const Curve,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        const identity = Transform.identity();
        var hc: HotCurve = .{};
        var rib: CurveRibbonData = .{};
        self.packHot(0, alpha_tex_id >= 0, &hc, &rib);
        var hit: CurveHit = .{};
        const rib_ptr: ?*const CurveRibbonData = if (self.type == .ribbon) &rib else null;
        if (!hc.intersectRaw(rib_ptr, alpha_tex_id, &identity, t_max, alpha_fn, alpha_ctx, ray, alpha_u, &hit)) {
            return null;
        }
        return .{
            .intr = hc.fillSi(&hit, &identity, ray),
            .t_hit = hit.t,
        };
    }

    pub fn intersectP(
        self: *const Curve,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) bool {
        const identity = Transform.identity();
        var hc: HotCurve = .{};
        var rib: CurveRibbonData = .{};
        self.packHot(0, alpha_tex_id >= 0, &hc, &rib);
        const rib_ptr: ?*const CurveRibbonData = if (self.type == .ribbon) &rib else null;
        return hc.intersectRaw(rib_ptr, alpha_tex_id, &identity, t_max, alpha_fn, alpha_ctx, ray, alpha_u, null);
    }
};

// ============================================================================
// 8. Exact pbrt-v4 Loop Subdivision Surface Tessellator
// ============================================================================

inline fn sdNext(idx: usize) usize {
    return (idx + 1) % 3;
}

inline fn sdPrev(idx: usize) usize {
    return (idx + 2) % 3;
}

const SDVertex = struct {
    p: Vec3 = .{},
    start_face: ?*SDFace = null,
    child: ?*SDVertex = null,
    id: i32 = 0,
    regular: bool = false,
    boundary: bool = false,
};

const SDFace = struct {
    v: [3]?*SDVertex = .{ null, null, null },
    f: [3]?*SDFace = .{ null, null, null },
    children: [4]?*SDFace = .{ null, null, null, null },
};

fn sdFaceVnum(f: *const SDFace, vert: *const SDVertex) usize {
    for (0..3) |idx| {
        if (f.v[idx] == vert) return idx;
    }
    return 0;
}

fn sdFaceNext(f: *const SDFace, vert: *const SDVertex) ?*SDFace {
    return f.f[sdFaceVnum(f, vert)];
}

fn sdFacePrev(f: *const SDFace, vert: *const SDVertex) ?*SDFace {
    return f.f[sdPrev(sdFaceVnum(f, vert))];
}

fn sdFaceNextVert(f: *const SDFace, vert: *const SDVertex) *SDVertex {
    return f.v[sdNext(sdFaceVnum(f, vert))].?;
}

fn sdFacePrevVert(f: *const SDFace, vert: *const SDVertex) *SDVertex {
    return f.v[sdPrev(sdFaceVnum(f, vert))].?;
}

fn sdFaceOtherVert(f: *const SDFace, v0: *const SDVertex, v1: *const SDVertex) *SDVertex {
    for (0..3) |idx| {
        if (f.v[idx] != v0 and f.v[idx] != v1) return f.v[idx].?;
    }
    return f.v[0].?;
}

fn sdVertValence(v: *const SDVertex) usize {
    var f = v.start_face orelse return 0;
    if (!v.boundary) {
        var nf: usize = 1;
        while (sdFaceNext(f, v)) |next_f| {
            if (next_f == v.start_face) break;
            f = next_f;
            nf += 1;
        }
        return nf;
    } else {
        var nf: usize = 1;
        while (sdFaceNext(f, v)) |next_f| {
            f = next_f;
            nf += 1;
        }
        f = v.start_face.?;
        while (sdFacePrev(f, v)) |prev_f| {
            f = prev_f;
            nf += 1;
        }
        return nf + 1;
    }
}

fn sdVertOneRing(v: *const SDVertex, ring: []Vec3) void {
    var out_idx: usize = 0;
    if (!v.boundary) {
        var face = v.start_face.?;
        while (true) {
            ring[out_idx] = sdFaceNextVert(face, v).p;
            out_idx += 1;
            const next_f = sdFaceNext(face, v) orelse break;
            if (next_f == v.start_face) break;
            face = next_f;
        }
    } else {
        var face = v.start_face.?;
        while (sdFaceNext(face, v)) |f2| {
            face = f2;
        }
        ring[out_idx] = sdFaceNextVert(face, v).p;
        out_idx += 1;
        while (true) {
            ring[out_idx] = sdFacePrevVert(face, v).p;
            out_idx += 1;
            face = sdFacePrev(face, v) orelse break;
        }
    }
}

inline fn sdBeta(valence: usize) Float {
    return if (valence == 3)
        (3.0 / 16.0)
    else
        (3.0 / (8.0 * @as(Float, @floatFromInt(valence))));
}

inline fn sdLoopGamma(valence: usize) Float {
    return 1.0 / (@as(Float, @floatFromInt(valence)) + 3.0 / (8.0 * sdBeta(valence)));
}

fn sdWeightOneRing(v: *const SDVertex, beta: Float, scratch: []Vec3) Vec3 {
    const val = sdVertValence(v);
    if (val == 0) return v.p;
    var stack_ring: [64]Vec3 = undefined;
    const ring: []Vec3 = if (val <= 64) stack_ring[0..val] else scratch[0..val];
    sdVertOneRing(v, ring);
    var p = v.p.scale(1.0 - @as(Float, @floatFromInt(val)) * beta);
    for (0..val) |idx| {
        p = p.add(ring[idx].scale(beta));
    }
    return p;
}

fn sdWeightBoundary(v: *const SDVertex, beta: Float, scratch: []Vec3) Vec3 {
    const val = sdVertValence(v);
    if (val < 2) return v.p;
    var stack_ring: [64]Vec3 = undefined;
    const ring: []Vec3 = if (val <= 64) stack_ring[0..val] else scratch[0..val];
    sdVertOneRing(v, ring);
    var p = v.p.scale(1.0 - 2.0 * beta);
    p = p.add(ring[0].scale(beta));
    p = p.add(ring[val - 1].scale(beta));
    return p;
}

const SDEdgeEntry = struct {
    key: u64 = 0, // 0 = empty; otherwise ((u64)(v0+1) << 32) | (u64)(v1+1)
    f0: ?*SDFace = null,
    odd_v: ?*SDVertex = null,
    f0_edge: usize = 0,
};

const SDEdgeMap = struct {
    entries: []SDEdgeEntry = &.{},
    mask: usize = 0,

    fn init(allocator: std.mem.Allocator, expected_edges: usize) !SDEdgeMap {
        var cap: usize = 16;
        while (cap < expected_edges * 2 + 8) cap <<= 1;
        const entries = try allocator.alloc(SDEdgeEntry, cap);
        @memset(entries, .{});
        return .{ .entries = entries, .mask = cap - 1 };
    }

    fn deinit(self: *SDEdgeMap, allocator: std.mem.Allocator) void {
        if (self.entries.len > 0) allocator.free(self.entries);
        self.* = .{};
    }

    fn findOrInsert(self: *SDEdgeMap, key: u64, found: *bool) *SDEdgeEntry {
        var idx: usize = @as(usize, @truncate(vm.mixBits(key))) & self.mask;
        while (true) {
            const e = &self.entries[idx];
            if (e.key == 0) {
                e.key = key;
                found.* = false;
                return e;
            }
            if (e.key == key) {
                found.* = true;
                return e;
            }
            idx = (idx + 1) & self.mask;
        }
    }
};

inline fn sdEdgeKey(id0: i32, id1: i32) u64 {
    const a: u32 = @intCast(if (id0 < id1) id0 else id1);
    const b: u32 = @intCast(if (id0 < id1) id1 else id0);
    return (@as(u64, a + 1) << 32) | @as(u64, b + 1);
}

/// Exact pbrt-v4 Loop subdivision surface tessellator emitting a render-space `TriangleMesh`.
pub fn loopSubdivide(
    allocator: std.mem.Allocator,
    render_from_obj: ?*const Transform,
    reverse_orientation: bool,
    n_levels_in: i32,
    indices: []const i32,
    p: []const Vec3,
) !TriangleMesh {
    if (p.len == 0 or indices.len < 3 or (indices.len % 3) != 0) {
        return error.InvalidMesh;
    }
    const n_levels: usize = if (n_levels_in < 0) 0 else @intCast(n_levels_in);
    const id = Transform.identity();
    const xf = render_from_obj orelse &id;

    var arena = mem.Arena.init(allocator);
    defer arena.deinit();
    const tmp_alloc = arena.allocator();

    const n_verts = p.len;
    const n_faces = indices.len / 3;

    var verts = try allocator.alloc(*SDVertex, n_verts);
    defer allocator.free(verts);
    var faces = try allocator.alloc(*SDFace, n_faces);
    defer allocator.free(faces);

    const v_init = try tmp_alloc.alloc(SDVertex, n_verts);
    @memset(v_init, .{});
    const f_init = try tmp_alloc.alloc(SDFace, n_faces);
    @memset(f_init, .{});

    for (0..n_verts) |vi| {
        v_init[vi].p = p[vi];
        v_init[vi].id = @intCast(vi);
        verts[vi] = &v_init[vi];
    }
    for (0..n_faces) |fi| {
        const f = &f_init[fi];
        faces[fi] = f;
        for (0..3) |j| {
            const vi = indices[3 * fi + j];
            if (vi < 0 or @as(usize, @intCast(vi)) >= n_verts) {
                return error.InvalidMesh;
            }
            const v_ptr = verts[@intCast(vi)];
            f.v[j] = v_ptr;
            v_ptr.start_face = f;
        }
    }

    // Connect neighbor faces across shared edges
    {
        var emap = try SDEdgeMap.init(allocator, n_faces * 3);
        defer emap.deinit(allocator);
        for (0..n_faces) |fi| {
            const f = faces[fi];
            for (0..3) |e| {
                const key = sdEdgeKey(f.v[e].?.id, f.v[sdNext(e)].?.id);
                var found = false;
                const ent = emap.findOrInsert(key, &found);
                if (!found) {
                    ent.f0 = f;
                    ent.f0_edge = e;
                } else {
                    ent.f0.?.f[ent.f0_edge] = f;
                    f.f[e] = ent.f0;
                }
            }
        }
    }

    // Finish vertex initialization (boundary & regular flags)
    for (0..n_verts) |vi| {
        const v = verts[vi];
        const sf = v.start_face orelse continue;
        var f: ?*SDFace = sf;
        while (true) {
            f = sdFaceNext(f.?, v);
            if (f == null or f == sf) break;
        }
        v.boundary = (f == null);
        const val = sdVertValence(v);
        v.regular = (!v.boundary and val == 6) or (v.boundary and val == 4);
    }

    var ring_scratch = try allocator.alloc(Vec3, 256);
    defer allocator.free(ring_scratch);

    var cur_nv = n_verts;
    var cur_nf = n_faces;
    for (0..n_levels) |_| {
        const max_new_v = cur_nv + cur_nf * 3;
        const new_nf = cur_nf * 4;
        const new_verts = try allocator.alloc(*SDVertex, max_new_v);
        errdefer allocator.free(new_verts);
        const new_faces = try allocator.alloc(*SDFace, new_nf);
        errdefer allocator.free(new_faces);
        var new_nv: usize = 0;

        // Allocate child even vertices
        const even_pool = try tmp_alloc.alloc(SDVertex, cur_nv);
        @memset(even_pool, .{});
        for (0..cur_nv) |vi| {
            const cv = &even_pool[vi];
            cv.regular = verts[vi].regular;
            cv.boundary = verts[vi].boundary;
            cv.id = @intCast(new_nv);
            verts[vi].child = cv;
            new_verts[new_nv] = cv;
            new_nv += 1;
        }

        // Allocate 4 child faces per face
        const face_pool = try tmp_alloc.alloc(SDFace, new_nf);
        @memset(face_pool, .{});
        for (0..cur_nf) |fi| {
            for (0..4) |k| {
                const cf = &face_pool[fi * 4 + k];
                faces[fi].children[k] = cf;
                new_faces[fi * 4 + k] = cf;
            }
        }

        // Update even vertex positions
        for (0..cur_nv) |vi| {
            const v = verts[vi];
            const val = sdVertValence(v);
            if (val > ring_scratch.len) {
                ring_scratch = try allocator.realloc(ring_scratch, val * 2);
            }
            if (!v.boundary) {
                const b: Float = if (v.regular) (1.0 / 16.0) else sdBeta(val);
                v.child.?.p = sdWeightOneRing(v, b, ring_scratch);
            } else {
                v.child.?.p = sdWeightBoundary(v, 1.0 / 8.0, ring_scratch);
            }
        }

        // Compute new odd edge vertices
        var emap = try SDEdgeMap.init(allocator, cur_nf * 3);
        defer emap.deinit(allocator);
        for (0..cur_nf) |fi| {
            const face = faces[fi];
            for (0..3) |k| {
                const va = face.v[k].?;
                const vb = face.v[sdNext(k)].?;
                const key = sdEdgeKey(va.id, vb.id);
                var found = false;
                const ent = emap.findOrInsert(key, &found);
                if (!found) {
                    const ov = try tmp_alloc.create(SDVertex);
                    ov.* = .{
                        .id = @intCast(new_nv),
                        .regular = true,
                        .boundary = (face.f[k] == null),
                        .start_face = face.children[3],
                    };
                    // Keep v4's term order. Each new point feeds later levels and normals.
                    const weight: Float = if (ov.boundary) 0.5 else 0.375;
                    ov.p = va.p.scale(weight).add(vb.p.scale(weight));
                    if (!ov.boundary) {
                        const o0 = sdFaceOtherVert(face, va, vb).p;
                        const o1 = sdFaceOtherVert(face.f[k].?, va, vb).p;
                        ov.p = ov.p.add(o0.scale(0.125)).add(o1.scale(0.125));
                    }
                    ent.odd_v = ov;
                    new_verts[new_nv] = ov;
                    new_nv += 1;
                }
            }
        }

        // Update even vertex start_face pointers
        for (0..cur_nv) |vi| {
            const v = verts[vi];
            if (v.start_face) |sf| {
                const vn = sdFaceVnum(sf, v);
                v.child.?.start_face = sf.children[vn];
            }
        }

        // Update face neighbor pointers
        for (0..cur_nf) |fi| {
            const face = faces[fi];
            for (0..3) |j| {
                face.children[3].?.f[j] = face.children[sdNext(j)];
                face.children[j].?.f[sdNext(j)] = face.children[3];

                if (face.f[j]) |f2| {
                    face.children[j].?.f[j] = f2.children[sdFaceVnum(f2, face.v[j].?)];
                } else {
                    face.children[j].?.f[j] = null;
                }
                if (face.f[sdPrev(j)]) |f2| {
                    face.children[j].?.f[sdPrev(j)] = f2.children[sdFaceVnum(f2, face.v[j].?)];
                } else {
                    face.children[j].?.f[sdPrev(j)] = null;
                }
            }
        }

        // Update face vertex pointers
        for (0..cur_nf) |fi| {
            const face = faces[fi];
            for (0..3) |j| {
                face.children[j].?.v[j] = face.v[j].?.child;
                const key = sdEdgeKey(face.v[j].?.id, face.v[sdNext(j)].?.id);
                var found = false;
                const ov = emap.findOrInsert(key, &found).odd_v;
                face.children[j].?.v[sdNext(j)] = ov;
                face.children[sdNext(j)].?.v[j] = ov;
                face.children[3].?.v[j] = ov;
            }
        }

        allocator.free(verts);
        allocator.free(faces);
        verts = new_verts;
        faces = new_faces;
        cur_nv = new_nv;
        cur_nf = new_nf;
    }

    // Push vertices to limit surface
    const p_limit = try allocator.alloc(Vec3, cur_nv);
    errdefer allocator.free(p_limit);
    for (0..cur_nv) |vi| {
        const val = sdVertValence(verts[vi]);
        if (val > ring_scratch.len) {
            ring_scratch = try allocator.realloc(ring_scratch, val * 2);
        }
        if (verts[vi].boundary) {
            p_limit[vi] = sdWeightBoundary(verts[vi], 1.0 / 5.0, ring_scratch);
        } else {
            p_limit[vi] = sdWeightOneRing(verts[vi], sdLoopGamma(val), ring_scratch);
        }
    }
    for (0..cur_nv) |vi| verts[vi].p = p_limit[vi];

    // Compute exact limit surface tangents & vertex normals
    const ns = try allocator.alloc(Vec3, cur_nv);
    errdefer allocator.free(ns);
    for (0..cur_nv) |vi| {
        const v = verts[vi];
        const val = sdVertValence(v);
        if (val > ring_scratch.len) {
            ring_scratch = try allocator.realloc(ring_scratch, val * 2);
        }
        var S = Vec3.zero();
        var T = Vec3.zero();
        if (val >= 2) {
            sdVertOneRing(v, ring_scratch[0..val]);
            if (!v.boundary) {
                const val_f: Float = @floatFromInt(val);
                for (0..val) |j| {
                    const sc = m.cfSincos(2.0 * types.pi * @as(Float, @floatFromInt(j)) / val_f);
                    S = S.add(ring_scratch[j].scale(sc.c));
                    T = T.add(ring_scratch[j].scale(sc.s));
                }
            } else {
                S = ring_scratch[val - 1].sub(ring_scratch[0]);
                if (val == 2) {
                    T = ring_scratch[0].add(ring_scratch[1]).sub(v.p.scale(2.0));
                } else if (val == 3) {
                    T = ring_scratch[1].sub(v.p);
                } else if (val == 4) {
                    T = ring_scratch[0].scale(-1.0)
                        .add(ring_scratch[1].scale(2.0))
                        .add(ring_scratch[2].scale(2.0))
                        .add(ring_scratch[3].scale(-1.0))
                        .add(v.p.scale(-2.0));
                } else {
                    const theta = types.pi / @as(Float, @floatFromInt(val - 1));
                    const sc = m.cfSincos(theta);
                    T = ring_scratch[0].add(ring_scratch[val - 1]).scale(sc.s);
                    for (1..val - 1) |k| {
                        const wt = (2.0 * sc.c - 2.0) * m.cfSin(@as(Float, @floatFromInt(k)) * theta);
                        T = T.add(ring_scratch[k].scale(wt));
                    }
                    T = T.neg();
                }
            }
        }
        // oneRing winds clockwise around Cross(v1-v0, v2-v0), so Cross(T, S) aligns with face normals.
        // Normalize in object space before applyNormal without renormalizing after (matches v4).
        var n = Vec3.cross(T, S);
        const nlen2 = n.lenSq();
        if (nlen2 > 0.0) n = n.div(m.cfSqrt(nlen2));
        n = xf.applyNormal(n);
        if (reverse_orientation) n = n.neg();
        ns[vi] = n;
    }

    // Emit final TriangleMesh in render space
    for (0..cur_nv) |vi| p_limit[vi] = xf.applyPoint(p_limit[vi]);

    const out_idx = try allocator.alloc(i32, cur_nf * 3);
    errdefer allocator.free(out_idx);
    for (0..cur_nf) |fi| {
        out_idx[3 * fi + 0] = faces[fi].v[0].?.id;
        out_idx[3 * fi + 1] = faces[fi].v[1].?.id;
        out_idx[3 * fi + 2] = faces[fi].v[2].?.id;
    }

    return .{
        .p = p_limit,
        .n = ns,
        .s = null,
        .uv = null,
        .indices = out_idx,
        .face_indices = null,
        .n_verts = @intCast(cur_nv),
        .n_tris = @intCast(cur_nf),
        .reverse_orientation = reverse_orientation,
        .transform_swaps_handedness = xf.swaps_handedness,
        .positions_dropped = false,
    };
}

/// Convenience wrapper emitting a `TriQuadMesh` from Loop subdivision (for codec/displacement pipelines).
pub fn loopSubdivideTriQuad(
    allocator: std.mem.Allocator,
    render_from_obj: ?*const Transform,
    reverse_orientation: bool,
    n_levels: i32,
    indices: []const i32,
    p: []const Vec3,
) !TriQuadMesh {
    var tm = try loopSubdivide(allocator, render_from_obj, reverse_orientation, n_levels, indices, p);
    defer tm.deinit(allocator);

    const nv: usize = @intCast(tm.n_verts);
    const nt: usize = @intCast(tm.n_tris);
    var tq = TriQuadMesh{
        .n_verts = tm.n_verts,
        .n_tris = tm.n_tris,
    };
    errdefer tq.deinit(allocator);

    tq.p = try allocator.alloc(Float, nv * 3);
    for (0..nv) |vi| {
        tq.p[3 * vi + 0] = tm.p[vi].x;
        tq.p[3 * vi + 1] = tm.p[vi].y;
        tq.p[3 * vi + 2] = tm.p[vi].z;
    }
    if (tm.n) |normals| {
        const n_arr = try allocator.alloc(Float, nv * 3);
        for (0..nv) |vi| {
            n_arr[3 * vi + 0] = normals[vi].x;
            n_arr[3 * vi + 1] = normals[vi].y;
            n_arr[3 * vi + 2] = normals[vi].z;
        }
        tq.n = n_arr;
    }
    tq.tri_indices = try allocator.alloc(i32, nt * 3);
    @memcpy(tq.tri_indices, tm.indices[0 .. nt * 3]);
    return tq;
}

// ============================================================================
// 9. Unified Shape Tagged Union
// ============================================================================

pub const Shape = union(enum) {
    triangle: Triangle,
    bilinear_patch: BilinearPatch,
    sphere: Sphere,
    cylinder: Cylinder,
    disk: Disk,
    curve: Curve,

    pub fn bounds(self: *const Shape) Bounds3 {
        return switch (self.*) {
            .triangle => |t| t.bounds(),
            .bilinear_patch => |b| b.bounds(),
            .sphere => |*s| s.bounds(),
            .cylinder => |*c| c.bounds(),
            .disk => |*d| d.bounds(),
            .curve => |*c| c.bounds(),
        };
    }

    pub fn normalBounds(self: *const Shape) DirectionCone {
        return switch (self.*) {
            .triangle => |t| t.normalBounds(),
            .bilinear_patch => |b| b.normalBounds(),
            .sphere => |*s| s.normalBounds(),
            .cylinder => |*c| c.normalBounds(),
            .disk => |*d| d.normalBounds(),
            .curve => |*c| c.normalBounds(),
        };
    }

    pub fn area(self: *const Shape) Float {
        return switch (self.*) {
            .triangle => |t| t.area(),
            .bilinear_patch => |b| b.area(),
            .sphere => |*s| s.area(),
            .cylinder => |*c| c.area(),
            .disk => |*d| d.area(),
            .curve => |*c| c.area(),
        };
    }

    pub fn intersect(self: *const Shape, ray: Ray, t_max: Float) ?ShapeIntersection {
        return self.intersectAlpha(ray, t_max, null, null, -1, 0.0);
    }

    pub fn intersectAlpha(
        self: *const Shape,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) ?ShapeIntersection {
        return switch (self.*) {
            .triangle => |t| t.intersectAlpha(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .bilinear_patch => |b| b.intersectAlpha(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .sphere => |*s| s.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .cylinder => |*c| c.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .disk => |*d| d.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .curve => |*c| c.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
        };
    }

    pub fn intersectP(self: *const Shape, ray: Ray, t_max: Float) bool {
        return self.intersectPAlpha(ray, t_max, null, null, -1, 0.0);
    }

    pub fn intersectPAlpha(
        self: *const Shape,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_tex_id: i32,
        alpha_u: Float,
    ) bool {
        return switch (self.*) {
            .triangle => |t| if (alpha_tex_id >= 0 and alpha_fn != null)
                t.intersectAlpha(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u) != null
            else
                t.intersectP(ray, t_max),
            .bilinear_patch => |b| if (alpha_tex_id >= 0 and alpha_fn != null)
                b.intersectAlpha(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u) != null
            else
                b.intersectP(ray, t_max),
            .sphere => |*s| s.intersectP(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .cylinder => |*c| c.intersectP(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .disk => |*d| d.intersectP(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
            .curve => |*c| c.intersectP(ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u),
        };
    }

    pub fn sample(self: *const Shape, u: Vec2) ShapeSample {
        return switch (self.*) {
            .triangle => |t| t.sample(u),
            .bilinear_patch => |b| b.sample(u),
            .sphere => |*s| s.sample(u),
            .cylinder => |*c| c.sample(u),
            .disk => |*d| d.sample(u),
            .curve => ShapeSample{},
        };
    }

    pub fn pdf(self: *const Shape, uv_st: Vec2) Float {
        return switch (self.*) {
            .triangle => |t| t.pdf(),
            .bilinear_patch => |b| b.pdf(uv_st),
            .sphere => |*s| s.pdf(),
            .cylinder => |*c| c.pdf(),
            .disk => |*d| d.pdf(),
            .curve => 0.0,
        };
    }

    pub fn sampleFromCtx(self: *const Shape, ctx: *const ShapeSampleContext, u: Vec2) ShapeSample {
        return switch (self.*) {
            .triangle => |t| t.sampleFromCtx(ctx, u),
            .bilinear_patch => |b| b.sampleFromCtx(ctx, u),
            .sphere => |*s| s.sampleFromCtx(ctx, u),
            .cylinder => |*c| c.sampleFromCtx(ctx, u),
            .disk => |*d| d.sampleFromCtx(ctx, u),
            .curve => ShapeSample{},
        };
    }

    pub fn pdfFromCtx(self: *const Shape, ctx: *const ShapeSampleContext, wi: Vec3) Float {
        return switch (self.*) {
            .triangle => |t| t.pdfFromCtx(ctx, wi),
            .bilinear_patch => |b| b.pdfFromCtx(ctx, wi),
            .sphere => |*s| s.pdfFromCtx(ctx, wi),
            .cylinder => |*c| c.pdfFromCtx(ctx, wi),
            .disk => |*d| d.pdfFromCtx(ctx, wi),
            .curve => 0.0,
        };
    }
};

// ============================================================================
// 10. Comprehensive Unit Tests (FP32 & FP64)
// ============================================================================

test "CPU spherical triangle sample at a fog vertex" {
    const t = std.testing;
    const v = [3]Vec3{ Vec3.init(-2, 2.4, 4), Vec3.init(1, 2.4, 4), Vec3.init(1, 2.4, 6) };
    const p = Vec3.init(-0.533063114, 0.232054368, 1.30021596);
    var pdf: Float = 0;
    const b = sampleSphericalTriangle(v, p, Vec2.init(0.360257745, 0.658791959), &pdf);
    if (Float == f32) {
        try t.expectEqual(Vec3.init(0.579846144, 0.20503065, 0.215123191), b);
        try t.expectEqual(@as(Float, 10.0406332), pdf);
    } else {
        try t.expectApproxEqAbs(@as(Float, 0.57985), b.x, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 10.040656), pdf, 1e-4);
    }
}

test "CPU spherical triangle sample with a tilted shading normal" {
    const t = std.testing;
    // The fixture stores binary32 positions even when Float is binary64.
    var pts = [_]Vec3{ Vec3.init(-2, @as(f32, 2.4), 4), Vec3.init(1, @as(f32, 2.4), 4), Vec3.init(1, @as(f32, 2.4), 6) };
    var indices = [_]i32{ 0, 1, 2 };
    const mesh = TriangleMesh{ .p = &pts, .indices = &indices, .n_verts = 3, .n_tris = 1 };
    const ctx = ShapeSampleContext{
        .p = Vec3.init(@as(f32, -0.219585404), @as(f32, -0.485771805), @as(f32, 5.14683676)),
        .ns = Vec3.init(@as(f32, -0.89948076), @as(f32, 0.392784745), @as(f32, -0.191453934)),
    };
    const u = Vec2.init(@as(f32, 0.561192632), @as(f32, 0.788225651));
    const ss = triangleSampleFromCtx(&mesh, 0, &ctx, u);
    try t.expect(ss.valid);
    if (Float == f32) {
        try t.expectEqual(Vec3.init(-0.736964107, 2.4000001, 4.7080307), ss.p);
        try t.expectEqual(@as(Float, 6.17742157), ss.pdf);
    } else {
        try t.expectEqual(Vec3.init(-0.73696643506126902, 2.4000000953674316, 4.7080295148667943), ss.p);
        try t.expectEqual(@as(Float, 6.177418952262923), ss.pdf);
    }
}

fn checkTriangleTangents(width: Float, z: Float, expected: Float) !void {
    var pts = [_]Vec3{ Vec3.zero(), Vec3.init(width, 0, z), Vec3.init(0, 1, 0) };
    var normals: [3]Vec3 = @splat(Vec3.init(0, 0, 1));
    var indices = [_]i32{ 0, 1, 2 };
    const mesh = TriangleMesh{ .p = &pts, .n = &normals, .indices = &indices, .n_verts = 3, .n_tris = 1 };
    const hit = TriHit{ .b0 = 0.5, .b1 = 0.25, .b2 = 0.25, .t = 1 };
    const si = triangleInteractionFromHit(&mesh, 0, hit, 0, Vec3.init(0, 0, 1));
    try std.testing.expectEqual(width, si.dpdu.x);
    try std.testing.expectEqual(z, si.dpdu.z);
    try std.testing.expectEqual(expected, si.shading.dpdu.x);
    try std.testing.expectEqual(expected, si.shading.dpdv.y);
}

test "Triangle shading tangents retain v4 scale" {
    const tiny: Float = if (types.float_as_double) 0x1p-600 else 0x1p-100;
    try checkTriangleTangents(7, tiny, 7);
    try checkTriangleTangents(tiny, 0, 1);
    if (types.float_as_double) {
        try checkTriangleTangents(100000001, 0, 100000001); // Below sqrt(1e16f).
        try checkTriangleTangents(100002128, 0, 0x1.00016504e7706p+0);
        try checkTriangleTangents(0x1p600, 0, 0x1.442e4fb67195fp+15);
    } else {
        try checkTriangleTangents(100000000, 0, 100000000);
        try checkTriangleTangents(100002128, 0, 0x1.000166p+0);
        try checkTriangleTangents(0x1p100, 0, 0x1.357c2ap+20);
    }
}

test "Collapsed UVs preserve the v4 normal derivatives" {
    var pts = [_]Vec3{ Vec3.zero(), Vec3.init(1, 0, 0), Vec3.init(0, 1, 0) };
    var normals = [_]Vec3{ Vec3.init(0, 0, 1), Vec3.init(0, 1, 0), Vec3.init(1, 0, 0) };
    var uvs: [3]Vec2 = @splat(Vec2.init(0, 0));
    var indices = [_]i32{ 0, 1, 2 };
    const mesh = TriangleMesh{ .p = &pts, .n = &normals, .uv = &uvs, .indices = &indices, .n_verts = 3, .n_tris = 1 };
    const hit = TriHit{ .b0 = 0.5, .b1 = 0.25, .b2 = 0.25, .t = 1 };
    const si = triangleInteractionFromHit(&mesh, 0, hit, 0, Vec3.init(0, 0, 1));
    try std.testing.expectEqual(Vec3.init(0.5, -0.5, -1), si.shading.dndu);
    try std.testing.expectEqual(Vec3.init(-0.5, 0.5, -1), si.shading.dndv);
}

test "Triangle watertight intersection, shading normals, dropPositions & spherical sampling" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;

    // Two triangles sharing diagonal edge (0,0,0)-(1,1,0) on z=0 plane
    const pts = try alloc.dupe(Vec3, &.{
        Vec3.init(0, 0, 0),
        Vec3.init(1, 0, 0),
        Vec3.init(1, 1, 0),
        Vec3.init(0, 1, 0),
    });
    const idx = try alloc.dupe(i32, &.{ 0, 1, 2, 0, 2, 3 });
    const uvs = try alloc.dupe(Vec2, &.{
        Vec2.init(0, 0),
        Vec2.init(1, 0),
        Vec2.init(1, 1),
        Vec2.init(0, 1),
    });
    var mesh = TriangleMesh{
        .p = pts,
        .uv = uvs,
        .indices = idx,
        .n_verts = 4,
        .n_tris = 2,
    };
    defer mesh.deinit(alloc);

    const tri0 = Triangle{ .mesh = &mesh, .tri_idx = 0 };
    const tri1 = Triangle{ .mesh = &mesh, .tri_idx = 1 };
    try t.expectApproxEqAbs(@as(Float, 0.5), tri0.area(), tol);
    try t.expectApproxEqAbs(@as(Float, 2.0), tri0.pdf(), tol);

    // Hit interior of tri0
    const ray = Ray.init(Vec3.init(0.75, 0.25, -2.0), Vec3.init(0, 0, 1), 0.0, -1);
    const hit0 = tri0.intersect(ray, 10.0);
    try t.expect(hit0 != null);
    try t.expectApproxEqAbs(@as(Float, 2.0), hit0.?.t_hit, tol);
    try t.expectApproxEqAbs(@as(Float, 0.75), hit0.?.intr.uv.x, tol);
    try t.expectApproxEqAbs(@as(Float, 0.25), hit0.?.intr.uv.y, tol);
    try t.expect(!tri1.intersectP(ray, 10.0));

    // Watertightness along shared diagonal edge: every ray on x == y hits at least one triangle
    for (1..10) |step| {
        const s = @as(Float, @floatFromInt(step)) * 0.1;
        const edge_ray = Ray.init(Vec3.init(s, s, -1.0), Vec3.init(0, 0, 1), 0.0, -1);
        try t.expect(tri0.intersectP(edge_ray, 5.0) or tri1.intersectP(edge_ray, 5.0));
    }

    // Normal bounds
    const nb = tri0.normalBounds();
    try t.expectApproxEqAbs(@as(Float, 1.0), m.cfFabs(nb.w.z), tol);

    // Spherical triangle sampling & PDF consistency
    const ctx = ShapeSampleContext{
        .p = Vec3.init(0.5, 0.25, 1.0),
        .p_err = Vec3.zero(),
        .n = Vec3.init(0, 0, -1),
        .ns = Vec3.init(0, 0, -1),
        .time = 0.0,
    };
    const ss = tri0.sampleFromCtx(&ctx, Vec2.init(0.35, 0.65));
    try t.expect(ss.valid);
    try t.expect(ss.pdf > 0.0);
    const wi = ss.p.sub(ctx.p).norm();
    const pdf_eval = tri0.pdfFromCtx(&ctx, wi);
    try t.expectApproxEqRel(ss.pdf, pdf_eval, if (types.float_as_double) 1e-6 else 1e-2);

    // Vertex drop metadata compatibility: interactionFromVertices still works after dropPositions
    const saved_p0 = mesh.p[0];
    const saved_p1 = mesh.p[1];
    const saved_p2 = mesh.p[2];
    const raw = intersectTriangleRaw(ray, 10.0, saved_p0, saved_p1, saved_p2).?;
    mesh.dropPositions(alloc);
    try t.expect(!mesh.hasPositions());
    const si_dropped = triangleInteractionFromVertices(&mesh, 0, saved_p0, saved_p1, saved_p2, raw, 0.0, ray.d.neg());
    try t.expectApproxEqAbs(@as(Float, 0.75), si_dropped.p.x, tol);
    try t.expectApproxEqAbs(@as(Float, 0.25), si_dropped.p.y, tol);
}

test "BilinearPatch inverts texture coordinates for area and image densities" {
    const t = std.testing;
    const eps: Float = if (types.float_as_double) 1e-12 else 2e-6;
    // P(u,v) = ((2-v)u, v, 0) has Jacobian 2-v and area 3/2.
    var points = [_]Vec3{ Vec3.zero(), Vec3.init(2, 0, 0), Vec3.init(0, 1, 0), Vec3.init(1, 1, 0) };
    var st = [_]Vec2{ Vec2.init(0, 0), Vec2.init(1, 0), Vec2.init(0, 1), Vec2.init(0.5, 0.75) };
    var indices = [_]i32{ 0, 1, 2, 3 };
    var mesh = BilinearPatchMesh{ .p = &points, .uv = &st, .indices = &indices, .n_verts = 4, .n_patches = 1 };
    const patch = BilinearPatch{ .mesh = &mesh, .patch_idx = 0 };
    const area = patch.sample(Vec2.init(0.25, 0.5));
    try t.expect(area.valid and area.n.z == 1);
    try t.expectApproxEqAbs(@as(Float, 2 - @sqrt(2.5)), area.p.y, eps);
    try t.expectApproxEqAbs(0.25 * (2 - area.p.y), area.p.x, eps);
    try t.expectApproxEqAbs(@as(Float, 2.0 / 3.0), area.pdf, eps);
    try t.expectApproxEqAbs(@as(Float, 2.0 / 3.0), patch.pdf(area.uv), eps);

    // Only u >= 0.5 emits. The sampled coordinate u = 0.625 maps to
    // s = 0.390625, so using s for the density would lose the sample.
    const domain = vm.Bounds2.init(Vec2.init(0, 0), Vec2.init(1, 1));
    var dist = try PiecewiseConstant2D.init(t.allocator, &.{ 0, 1 }, 2, 1, domain);
    defer dist.deinit(t.allocator);
    mesh.image_dist = &dist;
    mesh.reverse_orientation = true;
    const image = patch.sample(Vec2.init(0.25, 0.75));
    try t.expect(image.valid and image.n.z == -1);
    try t.expectApproxEqAbs(@as(Float, 0.78125), image.p.x, eps);
    try t.expectApproxEqAbs(@as(Float, 0.75), image.p.y, eps);
    try t.expectApproxEqAbs(@as(Float, 0.390625), image.uv.x, eps);
    try t.expectApproxEqAbs(@as(Float, 0.6328125), image.uv.y, eps);
    try t.expectApproxEqAbs(@as(Float, 2.0 / 1.25), image.pdf, eps);
    try t.expectApproxEqAbs(@as(Float, 2.0 / 1.25), patch.pdf(image.uv), eps);
    try t.expectEqual(@as(Float, 0), patch.pdf(Vec2.init(0.125, 0)));

    mesh.image_dist = null;
    points[2] = points[0];
    points[3] = points[1];
    try t.expect(!patch.sample(Vec2.init(0.5, 0.5)).valid);
    try t.expectEqual(@as(Float, 0), patch.pdf(Vec2.init(0, 0)));
}

test "BilinearPatch dual-root twisted saddle intersection & spherical rectangle sampling" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-9 else 1e-4;

    // 1) Planar rectangle patch for spherical rectangle sampling & PDF consistency
    const rect_p = try alloc.dupe(Vec3, &.{
        Vec3.init(0, 0, 0),
        Vec3.init(2, 0, 0),
        Vec3.init(0, 3, 0),
        Vec3.init(2, 3, 0),
    });
    const rect_idx = try alloc.dupe(i32, &.{ 0, 1, 2, 3 });
    var rect_mesh = BilinearPatchMesh{
        .p = rect_p,
        .indices = rect_idx,
        .n_verts = 4,
        .n_patches = 1,
    };
    defer rect_mesh.deinit(alloc);

    const rect_patch = BilinearPatch{ .mesh = &rect_mesh, .patch_idx = 0 };
    try t.expect(rect_patch.isRectangle());
    try t.expectApproxEqAbs(@as(Float, 6.0), rect_patch.area(), tol);

    const ctx = ShapeSampleContext{
        .p = Vec3.init(1.0, 1.5, 2.0),
        .p_err = Vec3.zero(),
        .n = Vec3.init(0, 0, -1),
        .ns = Vec3.init(0, 0, -1),
        .time = 0.0,
    };
    const ss = rect_patch.sampleFromCtx(&ctx, Vec2.init(0.4, 0.7));
    try t.expect(ss.valid);
    try t.expect(ss.pdf > 0.0);
    const wi = ss.p.sub(ctx.p).norm();
    const pdf_eval = rect_patch.pdfFromCtx(&ctx, wi);
    try t.expectApproxEqRel(ss.pdf, pdf_eval, if (types.float_as_double) 1e-6 else 1e-3);

    // 2) Twisted hyperbolic paraboloid saddle z = (2u-1)(2v-1): ray grazing across both branches hits TWICE!
    // p00=(-1,-1,1), p10=(1,-1,-1), p01=(-1,1,-1), p11=(1,1,1) => P(u,v) = (2u-1, 2v-1, (2u-1)(2v-1))
    const p00 = Vec3.init(-1, -1, 1);
    const p10 = Vec3.init(1, -1, -1);
    const p01 = Vec3.init(-1, 1, -1);
    const p11 = Vec3.init(1, 1, 1);
    // Line x = y, z = 0.25 intersects z = x*y = x^2 = 0.25 at x = y = -0.5 and x = y = +0.5!
    const dual_ray = Ray.init(Vec3.init(-2.0, -2.0, 0.25), Vec3.init(1.0, 1.0, 0.0).norm(), 0.0, -1);
    var hits: [2]BlpHit = undefined;
    const n_hits = intersectBlpRawAll(dual_ray, 10.0, p00, p10, p01, p11, &hits);
    try t.expectEqual(@as(i32, 2), n_hits);
    try t.expect(hits[0].t < hits[1].t);
    try t.expectApproxEqAbs(@as(Float, 0.25), hits[0].uv.x, tol);
    try t.expectApproxEqAbs(@as(Float, 0.25), hits[0].uv.y, tol);
    try t.expectApproxEqAbs(@as(Float, 0.75), hits[1].uv.x, tol);
    try t.expectApproxEqAbs(@as(Float, 0.75), hits[1].uv.y, tol);

    // Closest hit returns the nearer root
    const closest = intersectBlpRaw(dual_ray, 10.0, p00, p10, p01, p11).?;
    try t.expectApproxEqAbs(hits[0].t, closest.t, tol);
}

test "quadric alpha hashes the restarted ray on the far surface" {
    const t = std.testing;
    const half = struct {
        fn evaluate(_: ?*anyopaque, _: i32, _: Vec2, _: i32) Float {
            return 0.5;
        }
    }.evaluate;
    const sphere = Sphere.init(Transform.identity(), false, 1, -1, 1, 360);
    const cylinder = Cylinder.init(Transform.identity(), false, 1, -1, 1, 360);
    const ys = [_]i32{ 27, -34, -104, -15 };
    const expected = if (Float == f64)
        [_]Float{ 0x1.ff493d86e816p+1, 0, 0x1.f4f626f85d819p+1, 0 }
    else
        [_]Float{ 0x1.ff4938p+1, 0, 0x1.f4f62p+1, 0 };
    inline for (.{ sphere, cylinder }, 0..) |shape, kind| {
        for (0..2) |j| {
            const i = 2 * kind + j;
            const r = Ray.init(Vec3.init(-3, @as(Float, @floatFromInt(ys[i])) / 256, 0), Vec3.init(1, 0, 0), 0, -1);
            const hit = shape.intersect(r, 5, half, null, 0, alpha_u_hash);
            try t.expectEqual(expected[i] != 0, hit != null);
            if (hit) |h| {
                try t.expectEqual(expected[i], h.t_hit);
                try t.expect(h.intr.p.x > 0);
            }
            try t.expect(!shape.intersectP(r, 3, half, null, 0, alpha_u_hash));
            try t.expectEqual(expected[i] != 0, shape.intersectP(r, 5, half, null, 0, alpha_u_hash));
        }
    }
}

test "extreme sphere frames agree with boundary hits including the pole" {
    const limit: i32 = if (types.float_as_double) 510 else 62;
    for ([_]i32{ -limit, limit }) |e| {
        const r = m.cfLdexp(1, e);
        const sphere = Sphere.init(Transform.identity(), false, r, -r, r, 360);
        for ([_]Vec3{ Vec3.init(1, 0, 0), Vec3.init(0.6, 0.8, 0), Vec3.init(0, 0, 1) }) |d| {
            const ray = Ray.init(Vec3.zero(), d, 0, -1);
            const hit = sphere.intersect(ray, std.math.inf(Float), null, null, -1, 0) orelse return error.TestUnexpectedResult;
            try std.testing.expect(hit.intr.n.sub(d).len() < vm.gamma(32));
            try std.testing.expectApproxEqAbs(types.pi, hit.intr.dndv.len(), 4 * vm.gamma(32));
            const boundary = sphere.intersectInterface(ray, std.math.inf(Float)) orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(hit.t_hit, boundary.t_hit);
            try std.testing.expectEqual(hit.intr.n, boundary.intr.n);
        }
    }
}

test "bilinear shadow rays preserve a strict endpoint and the second root at all scales" {
    const limit: i32 = if (types.float_as_double) 560 else 80;
    for ([_]Float{ m.cfLdexp(1, -limit), 1, 512, 1024, m.cfLdexp(1, limit) }) |scale| {
        for (0..3) |mode| {
            const size: Float = if (mode == 0) 1 else scale;
            const speed: Float = if (mode == 1) 1 else scale;
            const a = Vec3.init(0.5, -0.5, 3).scale(size);
            const b = Vec3.init(1.5, -0.5, 3).scale(size);
            const c = Vec3.init(0.5, 0.5, 3).scale(size);
            const d = Vec3.init(1.5, 0.5, 3).scale(size);
            const ray = Ray.init(Vec3.init(0, 0, 4 * size), Vec3.init(speed, 0, -speed), 0, -1);
            const t = size / speed;
            try std.testing.expect(!intersectBlpRawP(ray, t, a, b, c, d));
            const hit = intersectBlpRaw(ray, vm.nextFloatUp(t), a, b, c, d) orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(t, hit.t);
            try std.testing.expectEqual(Vec2.init(0.5, 0.5), hit.uv);
        }
        const ray = Ray.init(Vec3.init(0.25, 0.25, 0.0625), Vec3.splat(scale), 0, -1);
        var hits: [2]BlpHit = undefined;
        const count = intersectBlpRawAll(ray, 1 / scale, Vec3.zero(), Vec3.init(1, 0, 0), Vec3.init(0, 1, 0), Vec3.splat(1), &hits);
        try std.testing.expectEqual(1, count);
        try std.testing.expectEqual(@as(Float, 0.5), hits[0].t * scale);
        try std.testing.expectEqual(@as(Float, 0.75), hits[0].uv.x);
    }
}

test "sphere intersection preserves the inverse shear's exact cancellation" {
    // A camera-space instance can cancel z against the translation. The
    // inverse shear must evaluate y + (z - 4) before forming intervals.
    var mat = Mat4.identity();
    mat.m[1][2] = -1;
    mat.m[1][3] = -4;
    mat.m[2][3] = 8;
    const sphere = Sphere.init(Transform.fromMat4(mat), false, 1, -1, 1, 360);
    const ray = Ray.init(Vec3.init(0, 0.6, 4), Vec3.init(0, -1, 1), 0, -1);
    const hit = sphere.intersect(ray, 10, null, null, -1, 0).?;
    const distance: Float = if (types.float_as_double) 0x1.999999999999ap+1 else 0x1.99999cp+1;
    const normal_y: Float = if (types.float_as_double) 0x1.e5b9d136c6d96p-1 else 0x1.e5b9d6p-1;
    try std.testing.expectEqual(distance, hit.t_hit);
    try std.testing.expectEqual(normal_y, hit.intr.n.y);
}

test "quadrics divide the transformed origin interval when inverse w rounds below one" {
    const t = std.testing;
    const xf = Transform.fromMat4(Transform.scale(107, 1, 1).m);
    try t.expectEqual(vm.nextFloatDown(1), xf.m_inv.m[3][3]);
    const sphere = Sphere.init(xf, false, 1, -1, 1, 360);
    const cylinder = Cylinder.init(xf, false, 1, -1, 1, 360);
    const disk = Disk.init(xf, false, 0, 1, 0, 360);
    const ray = Ray.init(Vec3.init(0, 1.625, 0.5), Vec3.init(0, -1, 0), 0, -1);
    const axial = Ray.init(Vec3.init(0, 0.5, 1.625), Vec3.init(0, 0, -1), 0, -1);
    const ball = sphere.intersect(ray, 2, null, null, -1, 0).?;
    const side = cylinder.intersect(ray, 2, null, null, -1, 0).?;
    const face = disk.intersect(axial, 2, null, null, -1, 0).?;
    try t.expectEqual(1.625 - m.cfSqrt(0.75), ball.t_hit);
    try t.expectEqual(@as(Float, 0.625), side.t_hit);
    try t.expectEqual(@as(Float, 1.625), face.t_hit);
}

test "Sphere, Cylinder, and Disk analytic quadrics with interval bounds & sampling" {
    const t = std.testing;
    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;

    // Sphere
    const xf_s = Transform.translate(Vec3.init(0, 0, 5));
    const sphere = Sphere.init(xf_s, false, 2.0, -2.0, 2.0, 360.0);
    try t.expect(sphere.is_full_sphere);
    try t.expectApproxEqAbs(@as(Float, 4.0 * types.pi * 4.0), sphere.area(), tol * 10.0);

    const ray_s = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0.0, -1);
    const hit_s = sphere.intersect(ray_s, 100.0, null, null, -1, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 3.0), hit_s.t_hit, tol);
    try t.expectApproxEqAbs(@as(Float, 3.0), hit_s.intr.p.z, tol);
    try t.expect(hit_s.intr.p_err.z > 0.0);
    try t.expectApproxEqAbs(@as(Float, -1.0), hit_s.intr.n.z, tol);

    // Sphere interface hit matches shaded surface position
    const hit_iface = sphere.intersectInterface(ray_s, 100.0).?;
    try t.expectApproxEqAbs(hit_s.t_hit, hit_iface.t_hit, tol);

    // An oblique hit can have the same interval midpoint but change the
    // BSDF seed after the object-space reprojection and normal transform.
    if (!types.float_as_double) {
        const ball = Sphere.init(Transform.translate(Vec3.init(0.5, -0.8, 5.3)), false, 0.8, -0.8, 0.8, 360.0);
        const ray = Ray.init(Vec3.zero(), Vec3.init(0.023327226, -0.019546723, 0.99953675), 0.0, -1);
        const oblique = ball.intersect(ray, 100.0, null, null, -1, 0.0).?;
        try t.expectEqual(@as(Float, 5.206593), oblique.t_hit);
        try t.expectEqual(@as(Float, 0.121455312), oblique.intr.p.x);
        try t.expectEqual(@as(Float, -0.101771772), oblique.intr.p.y);
        try t.expectEqual(@as(Float, -0.119773768), oblique.intr.shading.n.z);
    }

    // Sphere cone sampling from outside
    const ctx_s = ShapeSampleContext{
        .p = Vec3.zero(),
        .p_err = Vec3.zero(),
        .n = Vec3.init(0, 0, 1),
        .ns = Vec3.init(0, 0, 1),
        .time = 0.0,
    };
    const ss_s = sphere.sampleFromCtx(&ctx_s, Vec2.init(0.5, 0.25));
    try t.expect(ss_s.valid);
    try t.expectApproxEqAbs(@as(Float, 2.0), Vec3.dist(ss_s.p, Vec3.init(0, 0, 5)), tol * 10.0);
    const pdf_s = sphere.pdfFromCtx(&ctx_s, ss_s.p.sub(ctx_s.p).norm());
    try t.expectApproxEqRel(ss_s.pdf, pdf_s, tol * 10.0);

    // Cylinder
    const cyl = Cylinder.init(Transform.identity(), false, 1.5, -2.0, 2.0, 360.0);
    try t.expectApproxEqAbs(@as(Float, 4.0 * 1.5 * 2.0 * types.pi), cyl.area(), tol * 10.0);
    const ray_c = Ray.init(Vec3.init(-5.0, 0.0, 0.5), Vec3.init(1, 0, 0), 0.0, -1);
    const hit_c = cyl.intersect(ray_c, 20.0, null, null, -1, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 3.5), hit_c.t_hit, tol);
    try t.expectApproxEqAbs(@as(Float, -1.5), hit_c.intr.p.x, tol);
    try t.expectApproxEqAbs(@as(Float, 0.5), hit_c.intr.p.z, tol);
    const ss_c = cyl.sample(Vec2.init(0.5, 0.25));
    try t.expect(ss_c.valid);
    try t.expectApproxEqAbs(@as(Float, 1.5), m.cfSqrt(ss_c.p.x * ss_c.p.x + ss_c.p.y * ss_c.p.y), tol);

    // Disk (annulus)
    const disk = Disk.init(Transform.identity(), false, 2.0, 3.0, 1.0, 360.0);
    try t.expectApproxEqAbs(@as(Float, types.pi * 8.0), disk.area(), tol * 10.0);
    const ray_d_hit = Ray.init(Vec3.init(2.0, 0.0, 0.0), Vec3.init(0, 0, 1), 0.0, -1);
    const ray_d_hole = Ray.init(Vec3.init(0.5, 0.0, 0.0), Vec3.init(0, 0, 1), 0.0, -1);
    const hit_d = disk.intersect(ray_d_hit, 10.0, null, null, -1, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 2.0), hit_d.t_hit, tol);
    try t.expect(!disk.intersectP(ray_d_hole, 10.0, null, null, -1, 0.0));
    const nb_d = disk.normalBounds();
    try t.expectApproxEqAbs(@as(Float, 1.0), nb_d.w.z, tol);

    // Disk::BasicIntersect rounds the ray product before adding the origin.
    const large_disk = Disk.init(Transform.identity(), false, 0, 1000, 0, 360);
    const grazing = Ray.init(Vec3.init(0, 170, 50), Vec3.init(0x1.a9c52cp-3, -0x1.c7c17p-1, -0x1.9f36f8p-2), 0, -1);
    const grazing_hit = large_disk.intersect(grazing, types.inf, null, null, -1, 0).?;
    try t.expectEqual(@as(Float, if (types.float_as_double) 0x1.ed3d204024891p+6 else 0x1.ed3d2p+6), grazing_hit.t_hit);
    try t.expectEqual(@as(Float, if (types.float_as_double) -0x1.7a79976da4accp+8 else -0x1.7a7998p+8), grazing_hit.intr.dpdu.x);

    // A sector includes the center and uses the phi=0 tangent frame there.
    const sector = Disk.init(Transform.identity(), false, 2, 2, 0, 90);
    const axis = Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0, -1);
    try t.expect(sector.intersectP(axis, 10, null, null, -1, 0));
    const center = sector.intersect(axis, 10, null, null, -1, 0).?.intr;
    try t.expect(center.uv.x == 0 and center.uv.y == 1);
    try t.expectApproxEqAbs(@as(Float, 1), center.n.z, tol);
    try t.expectApproxEqAbs(@as(Float, types.pi), center.dpdu.y, tol);
    try t.expectEqual(@as(Float, -2), center.dpdv.x);
}

test "curve restores parent parameter but evaluates the shifted ray" {
    const t = std.testing;
    const cp = [4]Vec3{ Vec3.init(-3, 0, 1), Vec3.init(-1, 0, 1), Vec3.init(1, 0, 1), Vec3.init(3, 0, 1) };
    const curve = Curve.init(cp, 0.25, 0.25, .flat, null, 0, 1, 0, false, false);
    const ray = Ray.init(Vec3.init(0, 0, 2), Vec3.init(0, 0, -1), 0, -1);
    const hit = curve.intersect(ray, types.inf, null, null, -1, 0) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(Float, 1), hit.t_hit);
    try t.expectEqual(@as(Float, 1), hit.intr.p.z);
    try t.expect(curve.intersectP(ray, hit.t_hit, null, null, -1, 0));
    try t.expect(!curve.intersectP(ray, vm.nextFloatDown(hit.t_hit), null, null, -1, 0));
}

test "extreme curve ray directions, transverse control points and distant origins" {
    const t = std.testing;
    const large: Float = if (types.float_as_double) 0x1p560 else 0x1p80;
    const normals = [2]Vec3{ Vec3.init(0, -1, 0), Vec3.init(0, -1, 0) };
    for ([_]Float{ 1 / large, 1, large }) |d| {
        const ray = Ray.init(Vec3.zero(), Vec3.init(0, d, 0), 0, -1);
        // Vary the ray alone, then the transverse plane and width too.
        for ([_]Float{ 1, d }) |s| {
            const cp = [4]Vec3{
                Vec3.init(-3 * s, 2 * d, 0), Vec3.init(-s, 2 * d, 0),
                Vec3.init(s, 2 * d, 0),      Vec3.init(3 * s, 2 * d, 0),
            };
            const miss = Ray.init(Vec3.init(0, 0, s / 4), ray.d, 0, -1);
            for ([_]CurveType{ .flat, .cylinder, .ribbon }) |kind| {
                const curve = Curve.init(cp, s / 4, s / 4, kind, normals, 0, 1, 0, false, false);
                try t.expect(!curve.intersectP(ray, 1, null, null, -1, 0));
                try t.expect(!curve.intersectP(miss, 3, null, null, -1, 0));
                try t.expect(curve.intersectP(ray, 3, null, null, -1, 0));
                const hit = curve.intersect(ray, 3, null, null, -1, 0) orelse return error.TestUnexpectedResult;
                const si = hit.intr;
                try t.expect(hit.t_hit == 2 and si.uv.x == 0.5 and si.uv.y == 0.5);
                try t.expect(@abs(si.p.y - 2 * d) <= si.p_err.y);
                try t.expect(si.wo.x == 0 and si.wo.y == -1 and si.wo.z == 0);
                try t.expectApproxEqAbs(@as(Float, 1), si.n.lenSq(), @as(Float, 1e-5));
                try t.expectApproxEqAbs(@as(Float, 1), si.dpdv.div(s / 4).lenSq(), @as(Float, 1e-5));
            }
        }
    }
    // The product tMax * scale can round to either side of the endpoint.
    for ([_]Float{ 1, 1.015625, 1.21875 }) |y| {
        const points = [4]Vec3{ Vec3.init(-3, y, 0), Vec3.init(-1, y, 0), Vec3.init(1, y, 0), Vec3.init(3, y, 0) };
        const flat = Curve.init(points, 0.25, 0.25, .flat, null, 0, 1, 0, false, false);
        for ([_]Float{ 1.0625 * large, 2.3125 * large, 1 / (1.625 * large) }) |d| {
            const r = Ray.init(Vec3.zero(), Vec3.init(0, d, 0), 0, -1);
            const h = flat.intersect(r, types.inf, null, null, -1, 0) orelse return error.TestUnexpectedResult;
            try t.expectEqual(y / d, h.t_hit);
            try t.expect(flat.intersectP(r, h.t_hit, null, null, -1, 0));
            try t.expect(!flat.intersectP(r, vm.nextFloatDown(h.t_hit), null, null, -1, 0));
        }
    }
    // A unit direction can vanish entirely when added to the origin.
    const cp = [4]Vec3{ Vec3.init(-3, 0, 0), Vec3.init(-1, 0, 0), Vec3.init(1, 0, 0), Vec3.init(3, 0, 0) };
    const curve = Curve.init(cp, 0.25, 0.25, .flat, null, 0, 1, 0, false, false);
    const ray = Ray.init(Vec3.init(0, large, 0), Vec3.init(0, -1, 0), 0, -1);
    try t.expect(!curve.intersectP(ray, large / 2, null, null, -1, 0));
    const hit = curve.intersect(ray, 2 * large, null, null, -1, 0) orelse return error.TestUnexpectedResult;
    try t.expectApproxEqAbs(@as(Float, 1), hit.t_hit / large, @as(Float, 1e-5));
}

test "split curve: v4 non-unit ray, parent derivative and shadow thresholds" {
    const cp = [4]Vec3{ Vec3.init(-1, 0, 0), Vec3.init(@as(f32, -0.4), @as(f32, 0.35), @as(f32, 0.3)), Vec3.init(@as(f32, 0.4), @as(f32, -0.2), @as(f32, -0.1)), Vec3.init(1, 0, @as(f32, 0.2)) };
    for ([_]CurveType{ .flat, .cylinder }) |kind| {
        const parent = Curve.init(cp, 0.25, @as(f32, 0.08), kind, null, 0, 1, 2, false, false);
        const seg = parent.extractSubseg(1);
        for (0..8) |i| {
            const y: f32 = 0.14 + @as(f32, @floatFromInt(i)) * 0.025;
            const ray = Ray.init(Vec3.init(@as(f32, -0.37), y, -1.5), Vec3.init(@as(f32, 0.17), @as(f32, -0.08), @as(f32, 1.2)), 0, -1);
            const hit = seg.intersect(ray, 10, null, null, -1, 0);
            try std.testing.expectEqual(i < 6, hit != null);
            try std.testing.expectEqual(i < 6, seg.intersectP(ray, 10, null, null, -1, 0));
            if (hit) |h| {
                try std.testing.expect(!seg.intersectP(ray, vm.nextFloatDown(h.t_hit), null, null, -1, 0));
                try std.testing.expect(seg.intersectP(ray, h.t_hit, null, null, -1, 0));
                try std.testing.expect(seg.intersect(ray, h.t_hit, null, null, -1, 0) != null);
                if (i == 0) {
                    try std.testing.expectEqual(@as(Float, if (Float == f32) 0x1.56c1a2p+0 else 0x1.56c1a2881f44dp+0), h.t_hit);
                    try std.testing.expectEqual(@as(Float, if (Float == f32) 0x1.0c1ea4p+1 else 0x1.0c1ea3ed7dbcap+1), h.intr.dpdu.x);
                    try std.testing.expectEqual(@as(Float, if (Float == f32) 0x1.69174p-3 else 0x1.691731e97d4dcp-3), h.intr.p_err.x);
                    try std.testing.expectEqual(@as(Float, if (Float == f32) 0x1.69173ap-3 else 0x1.691731e97d4d8p-3), h.intr.p_err.y);
                }
            }
        }
    }
}

test "Curve flat, cylinder (#568 normal rotation), and ribbon intersection + Shape union" {
    const t = std.testing;
    const tol: Float = if (types.float_as_double) 1e-8 else 1e-3;

    const cp = [4]Vec3{
        Vec3.init(-1.0, 0.0, 0.0),
        Vec3.init(-0.33, 0.0, 0.0),
        Vec3.init(0.33, 0.0, 0.0),
        Vec3.init(1.0, 0.0, 0.0),
    };
    const ray_center = Ray.init(Vec3.init(0.0, 0.0, -3.0), Vec3.init(0, 0, 1), 0.0, -1);
    const ray_off = Ray.init(Vec3.init(0.0, 0.08, -3.0), Vec3.init(0, 0, 1), 0.0, -1);
    const ray_miss = Ray.init(Vec3.init(0.0, 0.5, -3.0), Vec3.init(0, 0, 1), 0.0, -1);

    // Flat curve
    const c_flat = Curve.init(cp, 0.2, 0.2, .flat, null, 0.0, 1.0, 0, false, false);
    const hf = c_flat.intersect(ray_center, 10.0, null, null, -1, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 3.0), hf.t_hit, tol);
    try t.expect(!c_flat.intersectP(ray_miss, 10.0, null, null, -1, 0.0));

    // Cylinder curve: verify #568 fix rotates normal away from ray center at off-center v != 0.5
    const c_cyl = Curve.init(cp, 0.2, 0.2, .cylinder, null, 0.0, 1.0, 0, false, false);
    const hc_center = c_cyl.intersect(ray_center, 10.0, null, null, -1, 0.0).?;
    const hc_off = c_cyl.intersect(ray_off, 10.0, null, null, -1, 0.0).?;
    try t.expect(m.cfFabs(hc_center.intr.n.z) > 0.99);
    // At y = +0.08 on width 0.2 (half-width 0.1), normal tilts strongly in +Y!
    try t.expect(m.cfFabs(hc_off.intr.n.y) > 0.5);
    try t.expect(m.cfFabs(hc_off.intr.n.z) < 0.9);

    // Ribbon curve
    const rib_n = [2]Vec3{ Vec3.init(0, 0, -1), Vec3.init(0, 0, -1) };
    const c_rib = Curve.init(cp, 0.2, 0.2, .ribbon, rib_n, 0.0, 1.0, 0, false, false);
    const hr = c_rib.intersect(ray_center, 10.0, null, null, -1, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 3.0), hr.t_hit, tol);
    try t.expectApproxEqAbs(@as(Float, 1.0), m.cfFabs(hr.intr.n.z), tol);

    // Unified Shape union dispatch
    const shape_s = Shape{ .sphere = Sphere.init(Transform.identity(), false, 1.0, -1.0, 1.0, 360.0) };
    try t.expect(shape_s.intersect(Ray.init(Vec3.init(0, 0, -5), Vec3.init(0, 0, 1), 0, -1), 10.0) != null);
    try t.expectApproxEqAbs(@as(Float, 4.0 * types.pi), shape_s.area(), tol * 10.0);
}

test "LoopSubdiv preserves v4 edge weights and normal rounding" {
    const alloc = std.testing.allocator;
    // Asymmetric octahedron from the observatory.
    const p = [_]Vec3{
        Vec3.init(0, -0.24, 0), Vec3.init(0.16, 0, 0), Vec3.init(0, 0, -0.16),
        Vec3.init(-0.16, 0, 0), Vec3.init(0, 0, 0.16), Vec3.init(0, 0.31, 0),
    };
    const idx = [_]i32{
        0, 2, 1, 0, 3, 2, 0, 4, 3, 0, 1, 4,
        1, 2, 5, 2, 3, 5, 3, 4, 5, 4, 1, 5,
    };
    var sub = try loopSubdivide(alloc, null, false, 2, &idx, &p);
    defer sub.deinit(alloc);
    try std.testing.expectEqual(@as(i32, 66), sub.n_verts);
    const y: Float = if (types.float_as_double) 0x1.1eb851eb851eap-7 else 0x1.1eb854p-7;
    const nx: Float = if (types.float_as_double) 0x1.b29af26279980p-1 else 0x1.b29aeep-1;
    try std.testing.expectEqual(y, sub.p[2].y);
    try std.testing.expectEqual(nx, sub.n.?[25].x);
}

test "LoopSubdiv closed tetrahedron & open boundary mesh" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;

    // 1) Closed regular tetrahedron (4 verts, 4 tris) -> 2 levels = 4 * 16 = 64 tris
    const tet_p = [_]Vec3{
        Vec3.init(1, 1, 1),
        Vec3.init(1, -1, -1),
        Vec3.init(-1, 1, -1),
        Vec3.init(-1, -1, 1),
    };
    const tet_idx = [_]i32{
        0, 1, 2,
        0, 3, 1,
        0, 2, 3,
        1, 3, 2,
    };
    var sub_tet = try loopSubdivide(alloc, null, false, 2, &tet_idx, &tet_p);
    defer sub_tet.deinit(alloc);

    try t.expectEqual(@as(i32, 64), sub_tet.n_tris);
    try t.expectEqual(@as(i32, 34), sub_tet.n_verts); // V - E + F = 2 => 34 - 96 + 64 = 2
    try t.expect(sub_tet.n != null);
    for (sub_tet.n.?) |nrm| {
        try t.expectApproxEqAbs(@as(Float, 1.0), nrm.len(), tol);
    }

    // 2) Open planar quad (2 triangles with boundary vertices) -> 1 level = 8 tris
    const quad_p = [_]Vec3{
        Vec3.init(0, 0, 0),
        Vec3.init(1, 0, 0),
        Vec3.init(1, 1, 0),
        Vec3.init(0, 1, 0),
    };
    const quad_idx = [_]i32{ 0, 1, 2, 0, 2, 3 };
    var sub_quad = try loopSubdivide(alloc, null, false, 1, &quad_idx, &quad_p);
    defer sub_quad.deinit(alloc);

    try t.expectEqual(@as(i32, 8), sub_quad.n_tris);
    try t.expectEqual(@as(i32, 9), sub_quad.n_verts);
    // Planar mesh stays on z = 0 and has +Z/-Z normals
    for (sub_quad.p) |pt| {
        try t.expectApproxEqAbs(@as(Float, 0.0), pt.z, tol);
    }
    for (sub_quad.n.?) |nrm| {
        try t.expectApproxEqAbs(@as(Float, 1.0), m.cfFabs(nrm.z), tol);
    }

    // 3) TriQuadMesh helper
    var tq = try loopSubdivideTriQuad(alloc, null, false, 1, &tet_idx, &tet_p);
    defer tq.deinit(alloc);
    try t.expectEqual(@as(i32, 16), tq.n_tris);
    try t.expectEqual(@as(i32, 10), tq.n_verts);

    // 4) Triangulated unit cube (8 verts, 12 tris) -> 1 level = 48 tris, 2 levels = 192 tris
    const cube_p = [_]Vec3{
        Vec3.init(-1, -1, -1), Vec3.init(1, -1, -1),
        Vec3.init(1, 1, -1),   Vec3.init(-1, 1, -1),
        Vec3.init(-1, -1, 1),  Vec3.init(1, -1, 1),
        Vec3.init(1, 1, 1),    Vec3.init(-1, 1, 1),
    };
    const cube_idx = [_]i32{
        0, 2, 1, 0, 3, 2, // -Z
        4, 5, 6, 4, 6, 7, // +Z
        0, 1, 5, 0, 5, 4, // -Y
        2, 3, 7, 2, 7, 6, // +Y
        0, 4, 7, 0, 7, 3, // -X
        1, 2, 6, 1, 6, 5, // +X
    };
    var sub_cube = try loopSubdivide(alloc, null, false, 2, &cube_idx, &cube_p);
    defer sub_cube.deinit(alloc);
    try t.expectEqual(@as(i32, 192), sub_cube.n_tris);
    try t.expectEqual(@as(i32, 98), sub_cube.n_verts); // V - E + F = 98 - 288 + 192 = 2
    for (sub_cube.n.?) |nrm| {
        try t.expectApproxEqAbs(@as(Float, 1.0), nrm.len(), tol);
    }
}

test "Alpha pass-through on Sphere/Cylinder/BilinearPatch, Curve split/basis, & TriQuad conversion" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-9 else 1e-4;

    // Alpha callback that rejects u < 0.5 and accepts u >= 0.5
    const AlphaHalf = struct {
        fn eval(_: ?*anyopaque, _: i32, uv: Vec2, _: i32) Float {
            return if (uv.x < 0.5) 0.0 else 1.0;
        }
    };

    // Sphere at origin r=1: ray from (-3, 0, 0) along +X hits front at (-1,0,0) (phi=pi -> u=0.5)
    // and back at (+1,0,0) (phi=0 -> u=0.0). Shoot from (+3, 0, 0) along -X so front is u=0 (rejected)
    // and back is u=0.5 (accepted)!
    const sp = Sphere.init(Transform.identity(), false, 1.0, -1.0, 1.0, 360.0);
    const ray_sx = Ray.init(Vec3.init(3.0, 0.0, 0.0), Vec3.init(-1, 0, 0), 0.0, -1);
    const hit_front = sp.intersect(ray_sx, 10.0, null, null, -1, 0.0).?;
    const hit_back = sp.intersect(ray_sx, 10.0, AlphaHalf.eval, null, 0, 0.5).?;
    try t.expectApproxEqAbs(@as(Float, 2.0), hit_front.t_hit, tol);
    try t.expectApproxEqAbs(@as(Float, 4.0), hit_back.t_hit, tol);

    // Twisted BilinearPatch dual-root alpha pass-through: front hit at u=0.25 (rejected) -> back at u=0.75 (accepted)!
    const blp_p = try alloc.dupe(Vec3, &.{
        Vec3.init(-1, -1, 1),
        Vec3.init(1, -1, -1),
        Vec3.init(-1, 1, -1),
        Vec3.init(1, 1, 1),
    });
    const blp_idx = try alloc.dupe(i32, &.{ 0, 1, 2, 3 });
    var blp_mesh = BilinearPatchMesh{
        .p = blp_p,
        .indices = blp_idx,
        .n_verts = 4,
        .n_patches = 1,
    };
    defer blp_mesh.deinit(alloc);
    const blp = BilinearPatch{ .mesh = &blp_mesh, .patch_idx = 0 };
    const dual_ray = Ray.init(Vec3.init(-2.0, -2.0, 0.25), Vec3.init(1.0, 1.0, 0.0).norm(), 0.0, -1);
    const blp_front = blp.intersect(dual_ray, 10.0).?;
    const blp_back = blp.intersectAlpha(dual_ray, 10.0, AlphaHalf.eval, null, 0, 0.5).?;
    try t.expect(blp_back.t_hit > blp_front.t_hit + 0.5);
    try t.expectApproxEqAbs(@as(Float, 0.75), blp_back.intr.uv.x, tol);

    // Curve split & extractSubseg & basis conversion
    const qcp = [3]Vec3{ Vec3.init(0, 0, 0), Vec3.init(0.5, 1.0, 0), Vec3.init(1.0, 0, 0) };
    const ccp = curveElevateQuadToCubic(qcp);
    const common = CurveCommon.init(ccp, 0.1, 0.2, .flat, null, false, false);
    const parent = Curve.fromCommon(&common, 0.0, 1.0, 2);
    var segs: [4]Curve = undefined;
    const n_segs = parent.split(&segs);
    try t.expectEqual(@as(usize, 4), n_segs);
    for (0..4) |si| {
        const ex = parent.extractSubseg(@intCast(si));
        try t.expectApproxEqAbs(segs[si].u_min, ex.u_min, tol);
        try t.expectApproxEqAbs(segs[si].u_max, ex.u_max, tol);
        try t.expectApproxEqAbs(segs[si].cp[0].x, ex.cp[0].x, tol);
        try t.expectApproxEqAbs(segs[si].cp[3].y, ex.cp[3].y, tol);
    }

    // TriQuadMesh -> TriangleMesh & BilinearPatchMesh conversion
    var tq = TriQuadMesh{
        .p = try alloc.dupe(Float, &.{ 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0 }),
        .n = try alloc.dupe(Float, &.{ 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1 }),
        .uv = try alloc.dupe(Float, &.{ 0, 0, 1, 0, 1, 1, 0, 1 }),
        .n_verts = 4,
        .tri_indices = try alloc.dupe(i32, &.{ 0, 1, 2 }),
        .n_tris = 1,
        .quad_indices = try alloc.dupe(i32, &.{ 0, 1, 3, 2 }),
        .n_quads = 1,
    };
    defer tq.deinit(alloc);

    const xf = Transform.translate(Vec3.init(10, 0, 0));
    var tm = try TriangleMesh.fromTriQuad(alloc, &tq, &xf, false);
    defer tm.deinit(alloc);
    try t.expectApproxEqAbs(@as(Float, 10.0), tm.p[0].x, tol);
    try t.expectEqual(@as(i32, 1), tm.n_tris);

    var bm = try BilinearPatchMesh.fromTriQuad(alloc, &tq, &xf, false);
    defer bm.deinit(alloc);
    try t.expectApproxEqAbs(@as(Float, 10.0), bm.p[0].x, tol);
    try t.expectEqual(@as(i32, 1), bm.n_patches);
}

test "quadrics use reciprocal clipped area and have zero density for empty surfaces" {
    const t = std.testing;
    const xf = Transform.translate(Vec3.init(1, -2, 3));
    const sphere = Sphere.init(xf, false, 2, 1, -3, 180);
    const cylinder = Cylinder.init(xf, true, 3, 2, -2, 90);
    const disk = Disk.init(xf, true, 1, 3, 1, 180);
    const u = Vec2.init(0.5, 0.25);
    const s = sphere.sample(u);
    const c = cylinder.sample(u);
    const d = disk.sample(Vec2.init(0.75, 0.5));
    try t.expect(s.valid and c.valid and d.valid);
    try t.expectEqual(sphere.pdf(), s.pdf);
    try t.expectEqual(cylinder.pdf(), c.pdf);
    try t.expectEqual(disk.pdf(), d.pdf);
    try t.expectApproxEqAbs(@as(Float, 1), s.pdf * 6 * types.pi, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1), c.pdf * 6 * types.pi, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1), d.pdf * 4 * types.pi, 1e-6);
    const xy = m.cfSqrt(15.0 / 8.0);
    try t.expectApproxEqAbs(@as(Float, 0), s.p.dist(Vec3.init(1 + xy, -2 + xy, 2.5)), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.25), s.uv.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.6293540651172504), s.uv.y, 1e-6);
    try t.expectApproxEqAbs(@as(Float, -3), c.n.dot(c.p.sub(Vec3.init(1, -2, 3))), 1e-6);
    try t.expectEqual(Vec2.init(0.25, 0.5), c.uv);
    try t.expectApproxEqAbs(@as(Float, 0), d.p.dist(Vec3.init(1, -2 + m.cfSqrt(7), 4)), 1e-6);
    try t.expect(d.n.z == -1 and d.uv.x == 0.5);
    try t.expectApproxEqAbs((3 - m.cfSqrt(7)) / 2, d.uv.y, 1e-6);

    const empty_s = Sphere.init(xf, false, 1, -1, 1, -10);
    const empty_c = Cylinder.init(xf, false, 1, 2, 2, 360);
    const empty_d = Disk.init(xf, false, 0, 1, 1, 360);
    try t.expect(empty_s.pdf() == 0 and !empty_s.sample(u).valid);
    try t.expect(empty_c.pdf() == 0 and !empty_c.sample(u).valid);
    try t.expect(empty_d.pdf() == 0 and !empty_d.sample(u).valid);
}

test "surface sample contexts offset on the geometric normal and shape rotations preserve orientation" {
    const t = std.testing;
    const x = Vec3.init(1, 0, 0);
    const y = Vec3.init(0, 1, 0);
    const z = Vec3.init(0, 0, 1);
    const si = SurfaceInteraction{
        .p = Vec3.init(1, 2, 3),
        .p_err = Vec3.init(0, 0, 0.125),
        .time = 0.75,
        .n = z,
        .shading = .{ .n = y },
    };
    const ctx = ShapeSampleContext.fromSi(&si);
    try t.expectEqual(z, ctx.n);
    try t.expectEqual(y, ctx.ns);
    try t.expectEqual(si.p_err, ctx.p_err);
    for ([_]Float{ -1, 1 }) |side| {
        const ray = ctx.spawnRay(z.scale(side));
        try t.expect(ray.o.x == 1 and ray.o.y == 2 and (ray.o.z - 3) * side > 0.125);
        try t.expect(ray.d.z == side and ray.time == 0.75 and ray.medium_id == -1);
    }
    const from = [_]Vec3{ x, x, y, z, Vec3.init(2, -1, 3).norm() };
    const to = [_]Vec3{ x, y, z, z.neg(), Vec3.init(-3, 1, 2).norm() };
    for (from, to) |a, b| {
        const rot = rotateFromTo(a, b);
        try t.expectApproxEqAbs(@as(Float, 0), rot.applyVec(a).dist(b), 1e-6);
        try t.expectApproxEqAbs(@as(Float, 0), rot.applyInvVec(b).dist(a), 1e-6);
        const cross = Vec3.cross(rot.applyVec(x), rot.applyVec(y));
        try t.expectApproxEqAbs(@as(Float, 0), cross.dist(rot.applyVec(z)), 1e-6);
    }
}

test "varying width curve areas sum over subsegments and the arch hit requires subdivision" {
    const t = std.testing;
    const line = [4]Vec3{ Vec3.zero(), Vec3.init(1, 0, 0), Vec3.init(2, 0, 0), Vec3.init(3, 0, 0) };
    const parent = Curve.init(line, 0.25, 0.75, .flat, null, 0, 1, 2, false, false);
    try t.expectEqual(@as(Float, 1.5), parent.area());
    var sum: Float = 0;
    for (0..4) |i| {
        const part = parent.extractSubseg(@intCast(i));
        const area = part.area();
        try t.expectEqual(@as(Float, @floatFromInt(15 + 6 * i)) / 64, area);
        sum += area;
    }
    try t.expectEqual(parent.area(), sum);
    // The midpoint of this arch is (0, 1.5, 2), far from the unsplit chord.
    const arch = [4]Vec3{ Vec3.init(-3, 0, 2), Vec3.init(-1, 2, 2), Vec3.init(1, 2, 2), Vec3.init(3, 0, 2) };
    const bent = Curve.init(arch, 0.125, 0.125, .flat, null, 0, 1, 0, false, false);
    var ray = Ray.init(Vec3.init(0, 1.5, 0), Vec3.init(0, 0, 1), 0, -1);
    const hit = bent.intersect(ray, 3, null, null, -1, 0) orelse return error.TestUnexpectedResult;
    try t.expectApproxEqAbs(@as(Float, 2), hit.t_hit, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.5), hit.intr.uv.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 6), hit.intr.dpdu.x, 1e-6);
    ray.o.y = 0;
    try t.expect(!bent.intersectP(ray, 3, null, null, -1, 0));
}

test "clipped quadrics sample only their support, skip missing roots and preserve the cone PDF" {
    const t = std.testing;
    const center = Vec3.init(2, -3, 4);
    const xf = Transform.translate(center);
    const x = Vec3.init(1, 0, 0);
    const z = Vec3.init(0, 0, 1);
    const band = Sphere.init(xf, true, 1, -0.5, 0.5, 90);
    const disk = Disk.init(xf, false, 0, 3, 1, 90);
    const inside = ShapeSampleContext{ .p = center, .time = 0.25 };
    const above = ShapeSampleContext{ .p = center.add(z.scale(3)), .time = 0.5 };
    for (0..8) |i| {
        for (0..8) |j| {
            const u = Vec2.init((@as(Float, @floatFromInt(i)) + 0.5) / 8, (@as(Float, @floatFromInt(j)) + 0.5) / 8);
            const s = band.sampleFromCtx(&inside, u);
            try t.expect(s.valid and s.time == inside.time);
            const q = s.p.sub(center);
            try t.expect(q.x > 0 and q.y > 0);
            try t.expectApproxEqAbs(0.5 - u.x, q.z, 1e-6);
            try t.expectApproxEqAbs(@as(Float, -1), q.dot(s.n), 1e-6);
            try t.expectApproxEqAbs(u.y, s.uv.x, 1e-6);
            try t.expectApproxEqAbs(@as(Float, 2 / types.pi), s.pdf, 2e-6);
            try t.expectApproxEqAbs(s.pdf, band.pdfFromCtx(&inside, q.norm()), 2e-6);

            const d = disk.sampleFromCtx(&above, u);
            try t.expect(d.valid and d.time == above.time);
            const p = d.p.sub(center);
            try t.expect(p.x > 0 and p.y > 0 and p.z == 0);
            try t.expectApproxEqAbs(1 + 8 * u.x, p.lenSq(), 5e-6);
            try t.expectApproxEqAbs(u.y, d.uv.x, 1e-6);
            try t.expectApproxEqAbs(d.pdf, disk.pdfFromCtx(&above, d.p.sub(above.p).norm()), 1e-5);
        }
    }
    try t.expectEqual(@as(Float, 0), disk.pdfFromCtx(&above, z.neg()));
    try t.expectEqual(@as(Float, 0), disk.pdfFromCtx(&above, Vec3.init(0, -2, -3).norm()));
    try t.expectEqual(@as(Float, 0), band.pdfFromCtx(&inside, x.neg()));

    // The axial proposal hits the far root on a quarter sphere, the
    // near root on a full turn, and neither root when seen from above.
    const side = ShapeSampleContext{ .p = center.sub(x.scale(3)), .time = 0.75 };
    const axis = Vec2.init(0, 0.375);
    const cone = 1 / (2 * types.pi * (1 - m.cfSqrt(8.0 / 9.0)));
    const back = band.sampleFromCtx(&side, axis);
    try t.expect(back.valid and back.time == side.time);
    try t.expectApproxEqAbs(@as(Float, 0), back.p.dist(center.add(x)), 1e-6);
    try t.expectApproxEqAbs(@as(Float, -1), back.n.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.5), back.uv.y, 1e-6);
    try t.expectApproxEqAbs(cone, back.pdf, 1e-5);
    try t.expectApproxEqAbs(back.pdf, band.pdfFromCtx(&side, x), 1e-5);
    try t.expect(!band.sampleFromCtx(&above, axis).valid);
    try t.expectEqual(@as(Float, 0), band.pdfFromCtx(&above, z.neg()));
    try t.expectEqual(@as(Float, 0), band.pdfFromCtx(&side, x.neg()));
    const belt = Sphere.init(xf, false, 1, -0.5, 0.5, 360);
    const front = belt.sampleFromCtx(&side, axis);
    try t.expect(front.valid);
    try t.expectApproxEqAbs(@as(Float, 0), front.p.dist(center.sub(x)), 1e-6);
    try t.expectApproxEqAbs(cone, front.pdf, 1e-5);

    const cap = Sphere.init(xf, false, 1, 0, 1, 90);
    const sector = Disk.init(xf, false, 0, 1, 0, 90);
    const pole = cap.sample(axis);
    const origin = sector.sample(axis);
    try t.expect(pole.valid and pole.uv.x == 0 and pole.uv.y == 1);
    try t.expect(origin.valid and origin.uv.x == 0 and origin.uv.y == 1);
    const empty = Sphere.init(xf, false, 1, 0, 0, 360);
    const ring = Disk.init(xf, false, 0, 1, 1, 360);
    try t.expect(!empty.sampleFromCtx(&side, axis).valid);
    try t.expectEqual(@as(Float, 0), empty.pdfFromCtx(&side, x));
    try t.expect(!ring.sampleFromCtx(&above, axis).valid);
    try t.expectEqual(@as(Float, 0), ring.pdfFromCtx(&above, Vec3.init(1, 0, -3).norm()));

    const full = Disk.init(Transform.identity(), false, 2, 3, 0, 360);
    for ([_]Vec2{ axis, Vec2.init(0.5, 0.5), Vec2.init(0.625, 0.5) }) |u| {
        const pd = samp.sampleUniformDiskConcentric(u);
        try t.expectApproxEqAbs(@as(Float, 0), full.sample(u).p.dist(Vec3.init(3 * pd.x, 3 * pd.y, 2)), 1e-6);
    }
}

test "clipped sphere handles surface origins, displaced rays and a grid of full cone proposals" {
    const t = std.testing;
    const band = Sphere.init(Transform.identity(), false, 1, -0.5, 0.5, 180);
    const surface = ShapeSampleContext{ .p = Vec3.init(1, 0, 0), .time = 0.5 };
    try t.expect(!band.sampleFromCtx(&surface, Vec2.init(0.5, 0)).valid);
    try t.expectEqual(@as(Float, 0), band.pdfFromCtx(&surface, Vec3.init(1, 0, 0)));
    const across = band.sampleFromCtx(&surface, Vec2.init(0.5, 0.5));
    try t.expect(across.valid);
    try t.expectApproxEqAbs(2 * m.cfSqrt(2) / types.pi, across.pdf, 1e-6);
    try t.expectApproxEqAbs(across.pdf, band.pdfFromCtx(&surface, Vec3.init(-1, 1, 0).norm()), 2e-6);
    const displaced = ShapeSampleContext{
        .p = Vec3.init(0, -3, 0),
        .p_err = Vec3.init(0.125, 0, 0),
        .n = Vec3.init(1, 0, 0),
        .time = 0.375,
    };
    const shifted = band.sampleFromCtx(&displaced, Vec2.init(0, 0.25));
    try t.expect(shifted.valid and shifted.time == displaced.time);
    try t.expectApproxEqAbs(@as(Float, 0.125), shifted.p.x, 2e-6);
    try t.expectApproxEqAbs(m.cfSqrt(1 - 0.125 * 0.125), shifted.p.y, 2e-6);
    try t.expectApproxEqAbs(shifted.pdf, band.pdfFromCtx(&displaced, Vec3.init(0, 1, 0)), 2e-6);

    // Compare a grid of proposals with independent intersection queries.
    const xf = Transform.translate(Vec3.init(2, -3, 4));
    const half = Sphere.init(xf, true, 1, -0.5, 0.5, 180);
    const full = Sphere.init(xf, true, 1, -1, 1, 360);
    const ctx = ShapeSampleContext{ .p = Vec3.init(2, -6, 4), .time = 0.625 };
    var accepted: usize = 0;
    for (0..256) |i| {
        const u = Vec2.init((@as(Float, @floatFromInt(i % 16)) + 0.5) / 16, (@as(Float, @floatFromInt(i / 16)) + 0.5) / 16);
        const proposal = full.sampleFromCtx(&ctx, u);
        const sample = half.sampleFromCtx(&ctx, u);
        try t.expect(proposal.valid);
        const wi = proposal.p.sub(ctx.p).norm();
        const hit = half.intersect(ctx.spawnRay(wi), types.inf, null, null, -1, 0);
        const pdf = half.pdfFromCtx(&ctx, wi);
        try t.expectEqual(hit != null, sample.valid);
        if (hit) |h| {
            accepted += 1;
            try t.expectApproxEqAbs(@as(Float, 0), sample.p.dist(h.intr.p), 2e-5);
            try t.expectEqual(ctx.time, sample.time);
            try t.expectEqual(proposal.pdf, sample.pdf);
            try t.expectApproxEqAbs(sample.pdf, pdf, 5e-6);
        } else try t.expectEqual(@as(Float, 0), pdf);
    }
    try t.expect(accepted > 0 and accepted < 256);
}
