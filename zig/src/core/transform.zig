// zig/src/core/transform.zig — 4x4 Affine/Projective Transform, Quaternion & AnimatedTransform.
// Exact pbrt-v4 & c/ parity (including Point3fi ApplyInverse(Ray, tMax) error bounds).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const vm = @import("vecmath.zig");

const Float = types.Float;
const Vec3 = vm.Vec3;
const Mat4 = vm.Mat4;
const Bounds3 = vm.Bounds3;
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;

// v4 accumulates each scene matrix product with FMA in column order.
// The rounded matrix determines both the vertices and the next CTM.
pub fn sceneMatrixProduct(a: Mat4, b: Mat4) Mat4 {
    var result: Mat4 = std.mem.zeroes(Mat4);
    for (0..4) |i| for (0..4) |k| {
        for (0..4) |j|
            result.m[i][j] = m.cfFma(a.m[i][k], b.m[k][j], result.m[i][j]);
    };
    return result;
}

pub fn sceneCompose(a: Transform, b: Transform) Transform {
    return Transform.fromPair(sceneMatrixProduct(a.m, b.m), sceneMatrixProduct(b.m_inv, a.m_inv));
}

pub const Transform = struct {
    m: Mat4 = Mat4.identity(),
    m_inv: Mat4 = Mat4.identity(),
    swaps_handedness: bool = false,

    pub inline fn identity() Transform {
        return .{};
    }

    pub inline fn fromPair(mat: Mat4, mat_inv: Mat4) Transform {
        return .{ .m = mat, .m_inv = mat_inv, .swaps_handedness = mat.det3x3() < 0.0 };
    }

    pub inline fn fromMat4(mat: Mat4) Transform {
        const inv = mat.inverse() orelse Mat4.identity();
        return fromPair(mat, inv);
    }

    pub inline fn invert(t: Transform) Transform {
        return .{ .m = t.m_inv, .m_inv = t.m, .swaps_handedness = t.swaps_handedness };
    }

    pub inline fn compose(a: Transform, b: Transform) Transform {
        return .{
            .m = Mat4.mul(a.m, b.m),
            .m_inv = Mat4.mul(b.m_inv, a.m_inv),
            .swaps_handedness = a.swaps_handedness != b.swaps_handedness,
        };
    }

    pub inline fn translate(d: Vec3) Transform {
        return .{
            .m = .{ .m = .{
                .{ 1, 0, 0, d.x },
                .{ 0, 1, 0, d.y },
                .{ 0, 0, 1, d.z },
                .{ 0, 0, 0, 1 },
            } },
            .m_inv = .{ .m = .{
                .{ 1, 0, 0, -d.x },
                .{ 0, 1, 0, -d.y },
                .{ 0, 0, 1, -d.z },
                .{ 0, 0, 0, 1 },
            } },
            .swaps_handedness = false,
        };
    }

    pub inline fn scale(x: Float, y: Float, z: Float) Transform {
        return .{
            .m = .{ .m = .{
                .{ x, 0, 0, 0 },
                .{ 0, y, 0, 0 },
                .{ 0, 0, z, 0 },
                .{ 0, 0, 0, 1 },
            } },
            .m_inv = .{ .m = .{
                .{ if (x != 0.0) 1.0 / x else 0.0, 0, 0, 0 },
                .{ 0, if (y != 0.0) 1.0 / y else 0.0, 0, 0 },
                .{ 0, 0, if (z != 0.0) 1.0 / z else 0.0, 0 },
                .{ 0, 0, 0, 1 },
            } },
            .swaps_handedness = (x * y * z) < 0.0,
        };
    }

    pub inline fn rotateX(deg: Float) Transform {
        const sc = m.cfSincos(vm.radians(deg));
        const mat = Mat4{ .m = .{
            .{ 1, 0, 0, 0 },
            .{ 0, sc.c, -sc.s, 0 },
            .{ 0, sc.s, sc.c, 0 },
            .{ 0, 0, 0, 1 },
        } };
        return .{ .m = mat, .m_inv = mat.transpose(), .swaps_handedness = false };
    }

    pub inline fn rotateY(deg: Float) Transform {
        const sc = m.cfSincos(vm.radians(deg));
        const mat = Mat4{ .m = .{
            .{ sc.c, 0, sc.s, 0 },
            .{ 0, 1, 0, 0 },
            .{ -sc.s, 0, sc.c, 0 },
            .{ 0, 0, 0, 1 },
        } };
        return .{ .m = mat, .m_inv = mat.transpose(), .swaps_handedness = false };
    }

    pub inline fn rotateZ(deg: Float) Transform {
        const sc = m.cfSincos(vm.radians(deg));
        const mat = Mat4{ .m = .{
            .{ sc.c, -sc.s, 0, 0 },
            .{ sc.s, sc.c, 0, 0 },
            .{ 0, 0, 1, 0 },
            .{ 0, 0, 0, 1 },
        } };
        return .{ .m = mat, .m_inv = mat.transpose(), .swaps_handedness = false };
    }

    pub inline fn rotate(deg: Float, axis: Vec3) Transform {
        const a = axis.norm();
        const sc = m.cfSincos(vm.radians(deg));
        const omc = 1.0 - sc.c;
        var mat = Mat4.identity();
        mat.m[0][0] = a.x * a.x + (1.0 - a.x * a.x) * sc.c;
        mat.m[0][1] = a.x * a.y * omc - a.z * sc.s;
        mat.m[0][2] = a.x * a.z * omc + a.y * sc.s;
        mat.m[1][0] = a.x * a.y * omc + a.z * sc.s;
        mat.m[1][1] = a.y * a.y + (1.0 - a.y * a.y) * sc.c;
        mat.m[1][2] = a.y * a.z * omc - a.x * sc.s;
        mat.m[2][0] = a.x * a.z * omc - a.y * sc.s;
        mat.m[2][1] = a.y * a.z * omc + a.x * sc.s;
        mat.m[2][2] = a.z * a.z + (1.0 - a.z * a.z) * sc.c;
        return .{ .m = mat, .m_inv = mat.transpose(), .swaps_handedness = false };
    }

    pub fn rotateFromTo(from: Vec3, to: Vec3) Transform {
        const refl: Vec3 = if (m.cfFabs(from.x) < @as(f32, 0.72) and m.cfFabs(to.x) < @as(f32, 0.72))
            Vec3.init(1, 0, 0)
        else if (m.cfFabs(from.y) < @as(f32, 0.72) and m.cfFabs(to.y) < @as(f32, 0.72))
            Vec3.init(0, 1, 0)
        else
            Vec3.init(0, 0, 1);
        const u = refl.sub(from);
        const v = refl.sub(to);
        const uu = Vec3.dot(u, u);
        const vv = Vec3.dot(v, v);
        const uv = Vec3.dot(u, v);
        var mat = Mat4.identity();
        const ua = [3]Float{ u.x, u.y, u.z };
        const va = [3]Float{ v.x, v.y, v.z };
        for (0..3) |i| {
            for (0..3) |j| {
                const delta: Float = if (i == j) 1.0 else 0.0;
                const t1 = if (uu > 0.0) (2.0 / uu * ua[i] * ua[j]) else 0.0;
                const t2 = if (vv > 0.0) (2.0 / vv * va[i] * va[j]) else 0.0;
                const t3 = if (uu > 0.0 and vv > 0.0) (4.0 * uv / (uu * vv) * va[i] * ua[j]) else 0.0;
                mat.m[i][j] = delta - t1 - t2 + t3;
            }
        }
        return .{ .m = mat, .m_inv = mat.transpose(), .swaps_handedness = false };
    }

    /// Exact pbrt-v4 left-handed LookAt: returns cameraFromWorld (m_inv = worldFromCamera).
    pub inline fn lookAt(pos: Vec3, look: Vec3, up: Vec3) Transform {
        var world_from_cam = Mat4.identity();
        world_from_cam.m[0][3] = pos.x;
        world_from_cam.m[1][3] = pos.y;
        world_from_cam.m[2][3] = pos.z;

        const dir = look.sub(pos).norm();
        const right = Vec3.cross(up.norm(), dir).norm();
        const new_up = Vec3.cross(dir, right);

        world_from_cam.m[0][0] = right.x;
        world_from_cam.m[0][1] = new_up.x;
        world_from_cam.m[0][2] = dir.x;
        world_from_cam.m[1][0] = right.y;
        world_from_cam.m[1][1] = new_up.y;
        world_from_cam.m[1][2] = dir.y;
        world_from_cam.m[2][0] = right.z;
        world_from_cam.m[2][1] = new_up.z;
        world_from_cam.m[2][2] = dir.z;

        const cam_from_world = world_from_cam.inverse() orelse Mat4.identity();
        return fromPair(cam_from_world, world_from_cam);
    }

    pub inline fn orthographic(znear: Float, zfar: Float) Transform {
        return compose(scale(1.0, 1.0, 1.0 / (zfar - znear)), translate(Vec3.init(0.0, 0.0, -znear)));
    }

    pub inline fn perspective(fov_deg: Float, n: Float, f: Float) Transform {
        const persp = Mat4{ .m = .{
            .{ 1, 0, 0, 0 },
            .{ 0, 1, 0, 0 },
            .{ 0, 0, f / (f - n), -f * n / (f - n) },
            .{ 0, 0, 1, 0 },
        } };
        // Match v4's tanf boundary: round the quotient, not sin and cos separately.
        const half_angle = vm.radians(fov_deg) * 0.5;
        const tangent: Float = @floatCast(m.tan(half_angle));
        const inv_tan = 1.0 / tangent;
        return compose(scale(inv_tan, inv_tan, 1.0), fromMat4(persp));
    }

    pub inline fn isIdentity(t: *const Transform) bool {
        return t.m.m[0][0] == 1.0 and t.m.m[0][1] == 0.0 and t.m.m[0][2] == 0.0 and t.m.m[0][3] == 0.0 and
            t.m.m[1][0] == 0.0 and t.m.m[1][1] == 1.0 and t.m.m[1][2] == 0.0 and t.m.m[1][3] == 0.0 and
            t.m.m[2][0] == 0.0 and t.m.m[2][1] == 0.0 and t.m.m[2][2] == 1.0 and t.m.m[2][3] == 0.0 and
            t.m.m[3][0] == 0.0 and t.m.m[3][1] == 0.0 and t.m.m[3][2] == 0.0 and t.m.m[3][3] == 1.0;
    }

    pub inline fn matApplyPoint(mat: *const Mat4, p: Vec3) Vec3 {
        const xp = mat.m[0][0] * p.x + mat.m[0][1] * p.y + mat.m[0][2] * p.z + mat.m[0][3];
        const yp = mat.m[1][0] * p.x + mat.m[1][1] * p.y + mat.m[1][2] * p.z + mat.m[1][3];
        const zp = mat.m[2][0] * p.x + mat.m[2][1] * p.y + mat.m[2][2] * p.z + mat.m[2][3];
        const wp = mat.m[3][0] * p.x + mat.m[3][1] * p.y + mat.m[3][2] * p.z + mat.m[3][3];
        if (wp == 1.0) return .{ .x = xp, .y = yp, .z = zp };
        return .{ .x = xp / wp, .y = yp / wp, .z = zp / wp };
    }

    /// ApplyInverse groups z with translation, preserving the rounded
    /// cell coordinates for translated media and camera-space points.
    pub inline fn matApplyInvPoint(mat: *const Mat4, p: Vec3) Vec3 {
        var q: [4]Float = undefined;
        inline for (0..4) |i| {
            const r = mat.m[i];
            q[i] = (r[0] * p.x + r[1] * p.y) + (r[2] * p.z + r[3]);
        }
        const result = Vec3.init(q[0], q[1], q[2]);
        return if (q[3] == 1.0) result else result.div(q[3]);
    }

    pub inline fn matApplyVec(mat: *const Mat4, v: Vec3) Vec3 {
        return .{
            .x = mat.m[0][0] * v.x + mat.m[0][1] * v.y + mat.m[0][2] * v.z,
            .y = mat.m[1][0] * v.x + mat.m[1][1] * v.y + mat.m[1][2] * v.z,
            .z = mat.m[2][0] * v.x + mat.m[2][1] * v.y + mat.m[2][2] * v.z,
        };
    }

    pub inline fn matApplyNormal(mat_inv: *const Mat4, n: Vec3) Vec3 {
        return .{
            .x = mat_inv.m[0][0] * n.x + mat_inv.m[1][0] * n.y + mat_inv.m[2][0] * n.z,
            .y = mat_inv.m[0][1] * n.x + mat_inv.m[1][1] * n.y + mat_inv.m[2][1] * n.z,
            .z = mat_inv.m[0][2] * n.x + mat_inv.m[1][2] * n.y + mat_inv.m[2][2] * n.z,
        };
    }

    pub inline fn applyPoint(t: *const Transform, p: Vec3) Vec3 {
        return matApplyPoint(&t.m, p);
    }
    pub inline fn applyVec(t: *const Transform, v: Vec3) Vec3 {
        return matApplyVec(&t.m, v);
    }
    pub inline fn applyNormal(t: *const Transform, n: Vec3) Vec3 {
        return matApplyNormal(&t.m_inv, n);
    }
    pub inline fn applyInvPoint(t: *const Transform, p: Vec3) Vec3 {
        return matApplyInvPoint(&t.m_inv, p);
    }
    pub inline fn applyInvVec(t: *const Transform, v: Vec3) Vec3 {
        return matApplyVec(&t.m_inv, v);
    }
    pub inline fn applyInvNormal(t: *const Transform, n: Vec3) Vec3 {
        return matApplyNormal(&t.m, n);
    }

    pub inline fn applyPointErr(t: *const Transform, p: Vec3, p_err: Vec3) struct { p: Vec3, err: Vec3 } {
        const mat = &t.m;
        const xp = (mat.m[0][0] * p.x + mat.m[0][1] * p.y) + (mat.m[0][2] * p.z + mat.m[0][3]);
        const yp = (mat.m[1][0] * p.x + mat.m[1][1] * p.y) + (mat.m[1][2] * p.z + mat.m[1][3]);
        const zp = (mat.m[2][0] * p.x + mat.m[2][1] * p.y) + (mat.m[2][2] * p.z + mat.m[2][3]);
        const wp = (mat.m[3][0] * p.x + mat.m[3][1] * p.y) + (mat.m[3][2] * p.z + mat.m[3][3]);
        const g3 = vm.gamma(3);
        const g3p1 = g3 + 1.0;
        var out_err = Vec3{
            .x = g3p1 * (m.cfFabs(mat.m[0][0]) * p_err.x + m.cfFabs(mat.m[0][1]) * p_err.y + m.cfFabs(mat.m[0][2]) * p_err.z) +
                g3 * (m.cfFabs(mat.m[0][0] * p.x) + m.cfFabs(mat.m[0][1] * p.y) + m.cfFabs(mat.m[0][2] * p.z) + m.cfFabs(mat.m[0][3])),
            .y = g3p1 * (m.cfFabs(mat.m[1][0]) * p_err.x + m.cfFabs(mat.m[1][1]) * p_err.y + m.cfFabs(mat.m[1][2]) * p_err.z) +
                g3 * (m.cfFabs(mat.m[1][0] * p.x) + m.cfFabs(mat.m[1][1] * p.y) + m.cfFabs(mat.m[1][2] * p.z) + m.cfFabs(mat.m[1][3])),
            .z = g3p1 * (m.cfFabs(mat.m[2][0]) * p_err.x + m.cfFabs(mat.m[2][1]) * p_err.y + m.cfFabs(mat.m[2][2]) * p_err.z) +
                g3 * (m.cfFabs(mat.m[2][0] * p.x) + m.cfFabs(mat.m[2][1] * p.y) + m.cfFabs(mat.m[2][2] * p.z) + m.cfFabs(mat.m[2][3])),
        };
        if (wp == 1.0) return .{ .p = .{ .x = xp, .y = yp, .z = zp }, .err = out_err };
        const inv = 1.0 / wp;
        out_err = out_err.scale(m.cfFabs(inv));
        return .{ .p = .{ .x = xp * inv, .y = yp * inv, .z = zp * inv }, .err = out_err };
    }

    pub inline fn applyRay(t: *const Transform, r: Ray) Ray {
        return applyRayMatrix(&t.m, r, null, null, false);
    }

    pub inline fn applyInvRay(t: *const Transform, r: Ray) Ray {
        return applyRayMatrix(&t.m_inv, r, null, null, false);
    }

    pub inline fn applyInvRayTMax(t: *const Transform, r: Ray, t_max: ?*Float) Ray {
        return applyRayMatrix(&t.m_inv, r, t_max, null, false);
    }

    pub inline fn applyInvGeometryRay(t: *const Transform, r: Ray, t_max: ?*Float, offset: ?*Float) Ray {
        return applyRayMatrix(&t.m_inv, r, t_max, offset, true);
    }

    fn projectRayOffset(d: Vec3, delta: Vec3) Float {
        const l2 = d.lenSq();
        const projection = d.dot(delta);
        if (l2 >= std.math.floatMin(Float) and !m.cfIsinf(l2) and !m.cfIsinf(projection))
            return projection / l2;
        // Preserve the parameter if squaring the direction overflows or underflows.
        const s = d.abs().maxComp();
        if (s == 0) return 0;
        const q = d.div(s);
        return (q.dot(delta) / q.lenSq()) / s;
    }

    // Invert the rounded subtraction. Choose the first representable parent
    // limit that still admits this local hit after the origin shift.
    pub inline fn restoreRayParameter(t: Float, dt: Float) Float {
        if (dt == 0) return t;
        const parent = t + dt;
        if (parent - dt < t) return vm.nextFloatUp(parent);
        const prev = vm.nextFloatDown(parent);
        return if (prev - dt >= t) prev else parent;
    }

    fn rayAxisError(affine: bool, mat: *const Mat4, comptime i: usize, a: Float, p: Float, err: Float) Float {
        // FastTwoSum recovers the smaller operand exactly for an exact translation.
        const row = mat.m[i];
        if (affine and row[i] == 1 and row[(i + 1) % 3] == 0 and row[(i + 2) % 3] == 0 and m.cfIsfinite(p)) {
            const b = row[3];
            const exact = if (m.cfFabs(a) >= m.cfFabs(b)) p - a == b else p - b == a;
            if (exact) return 0;
        }
        return err;
    }

    fn rayOriginMidpoint(lo: Float, hi: Float, comptime geometry: bool) Float {
        const mid = (lo + hi) * 0.5;
        return if (geometry and m.cfIsinf(mid)) lo * 0.5 + hi * 0.5 else mid;
    }

    // Both forward and inverse transforms offset the Point3fi origin.
    fn applyRayMatrix(mat: *const Mat4, r: Ray, t_max: ?*Float, offset: ?*Float, comptime geometry: bool) Ray {
        const x = r.o.x;
        const y = r.o.y;
        const z = r.o.z;
        const p00 = mat.m[0][0] * x;
        const p01 = mat.m[0][1] * y;
        const p02 = mat.m[0][2] * z;
        const p10 = mat.m[1][0] * x;
        const p11 = mat.m[1][1] * y;
        const p12 = mat.m[1][2] * z;
        const p20 = mat.m[2][0] * x;
        const p21 = mat.m[2][1] * y;
        const p22 = mat.m[2][2] * z;
        const xp = (p00 + p01) + (p02 + mat.m[0][3]);
        const yp = (p10 + p11) + (p12 + mat.m[1][3]);
        const zp = (p20 + p21) + (p22 + mat.m[2][3]);
        const wp = (mat.m[3][0] * x + mat.m[3][1] * y) + (mat.m[3][2] * z + mat.m[3][3]);
        const g3 = vm.gamma(3);
        var ex = g3 * (m.cfFabs(p00) + m.cfFabs(p01) + m.cfFabs(p02) + m.cfFabs(mat.m[0][3]));
        var ey = g3 * (m.cfFabs(p10) + m.cfFabs(p11) + m.cfFabs(p12) + m.cfFabs(mat.m[1][3]));
        var ez = g3 * (m.cfFabs(p20) + m.cfFabs(p21) + m.cfFabs(p22) + m.cfFabs(mat.m[2][3]));

        if (geometry) {
            const affine = mat.m[3][0] == 0 and mat.m[3][1] == 0 and mat.m[3][2] == 0 and mat.m[3][3] == 1;
            ex = rayAxisError(affine, mat, 0, x, xp, ex);
            ey = rayAxisError(affine, mat, 1, y, yp, ey);
            ez = rayAxisError(affine, mat, 2, z, zp, ez);
        }
        var lx = if (ex == 0.0) xp else vm.nextFloatDown(xp - ex);
        var hx = if (ex == 0.0) xp else vm.nextFloatUp(xp + ex);
        var ly = if (ey == 0.0) yp else vm.nextFloatDown(yp - ey);
        var hy = if (ey == 0.0) yp else vm.nextFloatUp(yp + ey);
        var lz = if (ez == 0.0) zp else vm.nextFloatDown(zp - ez);
        var hz = if (ez == 0.0) zp else vm.nextFloatUp(zp + ez);
        if (wp != 1.0) {
            const a0 = lx / wp;
            const a1 = hx / wp;
            lx = vm.nextFloatDown(if (a0 < a1) a0 else a1);
            hx = vm.nextFloatUp(if (a0 > a1) a0 else a1);
            const b0 = ly / wp;
            const b1 = hy / wp;
            ly = vm.nextFloatDown(if (b0 < b1) b0 else b1);
            hy = vm.nextFloatUp(if (b0 > b1) b0 else b1);
            const c0 = lz / wp;
            const c1 = hz / wp;
            lz = vm.nextFloatDown(if (c0 < c1) c0 else c1);
            hz = vm.nextFloatUp(if (c0 > c1) c0 else c1);
        }
        const d = matApplyVec(mat, r.d);
        var o = Vec3.init(rayOriginMidpoint(lx, hx, geometry), rayOriginMidpoint(ly, hy, geometry), rayOriginMidpoint(lz, hz, geometry));
        var dt: Float = 0;
        if (d.x != 0 or d.y != 0 or d.z != 0) {
            const err = Vec3.init(hx - lx, hy - ly, hz - lz).scale(0.5);
            const shift = d.scale(projectRayOffset(d.abs(), err));
            const original = o;
            // Adding an exact zero can round a parallel ray off a shared edge.
            if (shift.x != 0)
                o.x = rayOriginMidpoint(vm.nextFloatDown(lx + shift.x), vm.nextFloatUp(hx + shift.x), geometry);
            if (shift.y != 0)
                o.y = rayOriginMidpoint(vm.nextFloatDown(ly + shift.y), vm.nextFloatUp(hy + shift.y), geometry);
            if (shift.z != 0)
                o.z = rayOriginMidpoint(vm.nextFloatDown(lz + shift.z), vm.nextFloatUp(hz + shift.z), geometry);
            if (t_max != null or offset != null) {
                // Project the actual displacement after interval rounding.
                dt = @max(0, projectRayOffset(d, o.sub(original)));
                if (t_max) |tm| tm.* -= dt;
            }
        }
        if (offset) |p| p.* = dt;
        return .{ .o = o, .d = d, .time = r.time, .medium_id = r.medium_id };
    }

    pub inline fn applyRayDiff(t: *const Transform, rd: RayDiff) RayDiff {
        var out = RayDiff{
            .ray = t.applyRay(rd.ray),
            .has_diffs = rd.has_diffs,
        };
        if (rd.has_diffs) {
            out.rx_o = t.applyPoint(rd.rx_o);
            out.rx_d = t.applyVec(rd.rx_d);
            out.ry_o = t.applyPoint(rd.ry_o);
            out.ry_d = t.applyVec(rd.ry_d);
        }
        return out;
    }

    pub inline fn applyBounds(t: *const Transform, b: Bounds3) Bounds3 {
        var bt = Bounds3.empty();
        for (0..8) |i| bt = bt.unionPt(t.applyPoint(b.corner(i)));
        return bt;
    }

    pub inline fn applySurfaceInteraction(t: *const Transform, si: *const SurfaceInteraction) SurfaceInteraction {
        var r = si.*;
        const pe = t.applyPointErr(si.p, si.p_err);
        r.p = pe.p;
        r.p_err = pe.err;
        r.n = t.applyNormal(si.n).interactionNorm();
        r.wo = t.applyVec(si.wo).interactionNorm();
        r.dpdu = t.applyVec(si.dpdu);
        r.dpdv = t.applyVec(si.dpdv);
        r.dndu = t.applyNormal(si.dndu);
        r.dndv = t.applyNormal(si.dndv);
        r.shading.n = t.applyNormal(si.shading.n).interactionNorm();
        r.shading.dpdu = t.applyVec(si.shading.dpdu);
        r.shading.dpdv = t.applyVec(si.shading.dpdv);
        r.shading.dndu = t.applyNormal(si.shading.dndu);
        r.shading.dndv = t.applyNormal(si.shading.dndv);
        r.shading.n = r.shading.n.faceForward(r.n);
        r.dpdx = t.applyVec(si.dpdx);
        r.dpdy = t.applyVec(si.dpdy);
        return r;
    }
};

// ============================================================================
// Quaternion & AnimatedTransform (2-Keyframe Polar/Quaternion Decomposition)
// ============================================================================

pub const Quaternion = struct {
    v: Vec3 = .{},
    w: Float = 1.0,

    pub inline fn identity() Quaternion {
        return .{};
    }

    pub inline fn dot(a: Quaternion, b: Quaternion) Float {
        return Vec3.dot(a.v, b.v) + a.w * b.w;
    }

    pub inline fn norm(q: Quaternion) Quaternion {
        const l = m.cfSqrt(dot(q, q));
        if (!(l > 0.0)) return identity();
        return .{ .v = q.v.div(l), .w = q.w / l };
    }

    fn sinXOverX(x: Float) Float {
        return if (1.0 - x * x == 1.0) 1.0 else m.cfSin(x) / x;
    }

    fn slerpPart(q: Quaternion, t: Float, theta: Float, denominator: Float) Quaternion {
        const factor = sinXOverX(t * theta);
        return .{
            .v = q.v.scale(t).scale(factor).div(denominator),
            .w = q.w * t * factor / denominator,
        };
    }

    pub fn slerp(t: Float, q1: Quaternion, q2_in: Quaternion) Quaternion {
        const q2 = if (dot(q1, q2_in) < 0.0) Quaternion{ .v = q2_in.v.neg(), .w = -q2_in.w } else q2_in;
        // Use the chord length even for very small camera rotations.
        const chord = Quaternion{ .v = q2.v.sub(q1.v), .w = q2.w - q1.w };
        const theta = 2.0 * m.cfSafeAsin(m.cfSqrt(dot(chord, chord)) / 2.0);
        const denominator = sinXOverX(theta);
        const a = slerpPart(q1, 1.0 - t, theta, denominator);
        const b = slerpPart(q2, t, theta, denominator);
        return .{ .v = a.v.add(b.v), .w = a.w + b.w };
    }

    pub fn fromMat4(mat: *const Mat4) Quaternion {
        const trace = mat.m[0][0] + mat.m[1][1] + mat.m[2][2];
        if (trace > 0.0) {
            var s = m.cfSqrt(trace + 1.0);
            const w = s / 2.0;
            s = 0.5 / s;
            return .{
                .v = Vec3.init(
                    (mat.m[2][1] - mat.m[1][2]) * s,
                    (mat.m[0][2] - mat.m[2][0]) * s,
                    (mat.m[1][0] - mat.m[0][1]) * s,
                ),
                .w = w,
            };
        } else {
            const nxt = [3]usize{ 1, 2, 0 };
            var q = [3]Float{ 0, 0, 0 };
            var i: usize = 0;
            if (mat.m[1][1] > mat.m[0][0]) i = 1;
            if (mat.m[2][2] > mat.m[i][i]) i = 2;
            const j = nxt[i];
            const k = nxt[j];
            var s = m.cfSqrt((mat.m[i][i] - (mat.m[j][j] + mat.m[k][k])) + 1.0);
            q[i] = s * 0.5;
            if (s != 0.0) s = 0.5 / s;
            const w = (mat.m[k][j] - mat.m[j][k]) * s;
            q[j] = (mat.m[j][i] + mat.m[i][j]) * s;
            q[k] = (mat.m[k][i] + mat.m[i][k]) * s;
            return .{ .v = Vec3.init(q[0], q[1], q[2]), .w = w };
        }
    }

    pub fn toTransform(q: Quaternion) Transform {
        const xx = q.v.x * q.v.x;
        const yy = q.v.y * q.v.y;
        const zz = q.v.z * q.v.z;
        const xy = q.v.x * q.v.y;
        const xz = q.v.x * q.v.z;
        const yz = q.v.y * q.v.z;
        const wx = q.v.x * q.w;
        const wy = q.v.y * q.w;
        const wz = q.v.z * q.w;
        var mat = Mat4.identity();
        mat.m[0][0] = 1.0 - 2.0 * (yy + zz);
        mat.m[0][1] = 2.0 * (xy + wz);
        mat.m[0][2] = 2.0 * (xz - wy);
        mat.m[1][0] = 2.0 * (xy - wz);
        mat.m[1][1] = 1.0 - 2.0 * (xx + zz);
        mat.m[1][2] = 2.0 * (yz + wx);
        mat.m[2][0] = 2.0 * (xz + wy);
        mat.m[2][1] = 2.0 * (yz - wx);
        mat.m[2][2] = 1.0 - 2.0 * (xx + yy);
        return .{ .m = mat.transpose(), .m_inv = mat, .swaps_handedness = false };
    }
};

pub fn decomposeTransform(xf: *const Transform) struct { T: Vec3, R: Mat4, S: Mat4, valid: bool } {
    const T = Vec3.init(xf.m.m[0][3], xf.m.m[1][3], xf.m.m[2][3]);
    var M = xf.m;
    for (0..3) |i| {
        M.m[i][3] = 0.0;
        M.m[3][i] = 0.0;
    }
    M.m[3][3] = 1.0;

    var R = M;
    var valid = true;
    var count: usize = 0;
    while (count < 100) : (count += 1) {
        const R_it = R.transpose().inverse() orelse {
            valid = false;
            break;
        };
        var R_next = Mat4.identity();
        var norm_diff: Float = 0.0;
        for (0..4) |i| {
            var row_sum: Float = 0.0;
            for (0..4) |j| {
                R_next.m[i][j] = 0.5 * (R.m[i][j] + R_it.m[i][j]);
                row_sum += m.cfFabs(R.m[i][j] - R_next.m[i][j]);
            }
            norm_diff = types.fmax(norm_diff, row_sum);
        }
        R = R_next;
        if (norm_diff <= 0.0001) break;
    }
    const R_inv = R.inverse();
    const S = sceneMatrixProduct(R_inv orelse Mat4.identity(), M);
    return .{ .T = T, .R = R, .S = S, .valid = valid and R_inv != null };
}

pub const AnimatedTransform = struct {
    start_xf: Transform = Transform.identity(),
    end_xf: Transform = Transform.identity(),
    start_time: Float = 0,
    end_time: Float = 1,
    is_animated: bool = false,
    has_rotation: bool = false,
    decomposition_failed: bool = false,
    T: [2]Vec3 = .{ Vec3.zero(), Vec3.zero() },
    R: [2]Quaternion = .{ Quaternion.identity(), Quaternion.identity() },
    S: [2]Mat4 = .{ Mat4.identity(), Mat4.identity() },

    pub fn static(xf: Transform) AnimatedTransform {
        return .{
            .start_xf = xf,
            .end_xf = xf,
            .is_animated = false,
        };
    }

    pub fn make(xf0: Transform, t0: Float, xf1: Transform, t1: Float) AnimatedTransform {
        var equal = true;
        for (0..4) |i| for (0..4) |j| {
            if (xf0.m.m[i][j] != xf1.m.m[i][j]) equal = false;
        };
        if (equal or t0 == t1) return static(xf0);
        const d0 = decomposeTransform(&xf0);
        const d1 = decomposeTransform(&xf1);
        const r0 = Quaternion.fromMat4(&d0.R);
        var r1 = Quaternion.fromMat4(&d1.R);
        if (Quaternion.dot(r0, r1) < 0.0) {
            r1 = .{ .v = r1.v.neg(), .w = -r1.w };
        }
        const has_rot = Quaternion.dot(r0, r1) < @as(f32, 0.9995);
        return .{
            .start_xf = xf0,
            .end_xf = xf1,
            .start_time = t0,
            .end_time = t1,
            .is_animated = true,
            .has_rotation = has_rot,
            .decomposition_failed = !d0.valid or !d1.valid,
            .T = .{ d0.T, d1.T },
            .R = .{ r0, r1 },
            .S = .{ d0.S, d1.S },
        };
    }

    pub fn interpolate(at: *const AnimatedTransform, time: Float) Transform {
        if (!at.is_animated or time <= at.start_time) return at.start_xf;
        if (time >= at.end_time) return at.end_xf;
        const dt = (time - at.start_time) / (at.end_time - at.start_time);
        const trans = Vec3.lerp(dt, at.T[0], at.T[1]);
        const rot = Quaternion.slerp(dt, at.R[0], at.R[1]);
        var scl = Mat4.identity();
        for (0..3) |i| for (0..3) |j| {
            scl.m[i][j] = types.flerp(dt, at.S[0].m[i][j], at.S[1].m[i][j]);
        };
        return sceneCompose(sceneCompose(Transform.translate(trans), rot.toTransform()), Transform.fromMat4(scl));
    }

    pub inline fn applyPoint(at: *const AnimatedTransform, p: Vec3, time: Float) Vec3 {
        if (!at.is_animated) return at.start_xf.applyPoint(p);
        const xf = at.interpolate(time);
        return xf.applyPoint(p);
    }

    pub inline fn applyInvPoint(at: *const AnimatedTransform, p: Vec3, time: Float) Vec3 {
        const xf = at.interpolate(time);
        return xf.applyInvPoint(p);
    }

    pub inline fn applyVec(at: *const AnimatedTransform, v: Vec3, time: Float) Vec3 {
        if (!at.is_animated) return at.start_xf.applyVec(v);
        const xf = at.interpolate(time);
        return xf.applyVec(v);
    }

    pub inline fn applyInvVec(at: *const AnimatedTransform, v: Vec3, time: Float) Vec3 {
        if (!at.is_animated) return at.start_xf.applyInvVec(v);
        const xf = at.interpolate(time);
        return xf.applyInvVec(v);
    }

    pub inline fn applyNormal(at: *const AnimatedTransform, n: Vec3, time: Float) Vec3 {
        if (!at.is_animated) return at.start_xf.applyNormal(n);
        const xf = at.interpolate(time);
        return xf.applyNormal(n);
    }

    pub inline fn applyInvNormal(at: *const AnimatedTransform, n: Vec3, time: Float) Vec3 {
        if (!at.is_animated) return at.start_xf.applyInvNormal(n);
        const xf = at.interpolate(time);
        return xf.applyInvNormal(n);
    }

    pub inline fn applyRay(at: *const AnimatedTransform, r: Ray) Ray {
        if (!at.is_animated) return at.start_xf.applyRay(r);
        const xf = at.interpolate(r.time);
        return xf.applyRay(r);
    }

    pub inline fn applyInvRay(at: *const AnimatedTransform, r: Ray) Ray {
        if (!at.is_animated) return at.start_xf.applyInvRay(r);
        const xf = at.interpolate(r.time);
        return xf.applyInvRay(r);
    }

    pub inline fn applyRayDiff(at: *const AnimatedTransform, rd: RayDiff) RayDiff {
        if (!at.is_animated) return at.start_xf.applyRayDiff(rd);
        const xf = at.interpolate(rd.ray.time);
        return xf.applyRayDiff(rd);
    }

    pub fn motionBounds(at: *const AnimatedTransform, b: Bounds3) Bounds3 {
        if (!at.is_animated) return at.start_xf.applyBounds(b);
        var bounds = Bounds3.empty();
        const n_steps: usize = if (at.has_rotation) 128 else 2;
        for (0..n_steps) |i| {
            const t = types.flerp(@as(Float, @floatFromInt(i)) / @as(Float, @floatFromInt(n_steps - 1)), at.start_time, at.end_time);
            const xf = at.interpolate(t);
            bounds = bounds.unionBox(xf.applyBounds(b));
        }
        return bounds;
    }
};

test "Point3fi and inverse camera points group z with translation" {
    const h: Float = if (Float == f32) 0x1p-24 else 0x1p-53;
    var xf = Transform.identity();
    xf.m.m[0][2] = 1;
    xf.m.m[0][3] = -h;
    const result = xf.applyPointErr(Vec3.init(1, 0, h), Vec3.zero());
    try std.testing.expectEqual(@as(Float, 1), result.p.x);
    try std.testing.expect(result.err.x > 0);
    const at = AnimatedTransform.static(Transform.fromPair(xf.m_inv, xf.m));
    try std.testing.expectEqual(@as(Float, 1), at.applyInvPoint(Vec3.init(1, 0, h), 0).x);
}

test "forward transform propagates lens point error along a non-unit ray" {
    const id = Transform.identity();
    const r = Ray.init(Vec3.init(0.125, -0.25, 0), Vec3.init(0.5, 0.25, 1), 0.25, 3);
    const tr = id.applyRay(r);
    // v4 Transform::operator()(Ray), not just the transformed origin.
    const expected = if (Float == f32)
        Vec3.init(0x1.000004p-3, -0x1.000002p-2, 0x1.e79e7ap-26)
    else
        Vec3.init(0x1.0000000000002p-3, -0x1.0000000000001p-2, 0x1.e79e79e79e79ep-55);
    try std.testing.expectEqual(expected, tr.o);
    try std.testing.expectEqual(r.time, tr.time);
    try std.testing.expectEqual(r.medium_id, tr.medium_id);
}

test "geometry rays preserve only exact translation axes" {
    const t = std.testing;
    const large: Float = if (Float == f32) 0x1p23 else 0x1p52;
    const high: Float = if (Float == f32) 0x1.8p127 else 0x1.8p1023;
    for ([_]Float{ -1, 1 }) |sign| {
        const tr = Transform.translate(Vec3.init(0, 0, -sign * large));
        for ([_]Float{ 0.5, 0.75, vm.nextFloatDown(1), 1 }) |distance| {
            const r = Ray.init(Vec3.init(0, 0, sign * distance), Vec3.init(0, 0, sign), 0, -1);
            var limit: Float = 8;
            var dt: Float = 0;
            const q = tr.applyInvGeometryRay(r, &limit, &dt);
            var ref: Float = 8;
            const ordinary = tr.applyInvRayTMax(r, &ref);
            try t.expect(ref < 8);
            if (distance == 1) {
                try t.expect(q.o.z == sign * (large + 1) and limit == 8 and dt == 0);
            } else {
                try t.expect(q.o.z == ordinary.o.z and limit == ref and dt > 0);
            }
        }
        const far = Ray.init(Vec3.init(sign * high, 0, 0), Vec3.init(1, 0, 0), 0, -1);
        const undo = Transform.translate(Vec3.init(sign * high, 0, 0));
        var limit: Float = 8;
        const id = Transform.identity();
        try t.expectEqual(far.o.x, id.applyInvGeometryRay(far, &limit, null).o.x);
        try t.expectEqual(@as(Float, 0), undo.applyInvGeometryRay(far, &limit, null).o.x);
        try t.expectEqual(@as(Float, 8), limit);
    }
    const mixed = Transform.compose(Transform.translate(Vec3.init(0, 0, -large)), Transform.scale(0.5, 1, 1));
    var r = Ray.init(Vec3.init(1, 0, 1), Vec3.init(0, 0, 1), 0, -1);
    var limit: Float = 8;
    try t.expectEqual(large + 1, mixed.applyInvGeometryRay(r, &limit, null).o.z);
    try t.expectEqual(@as(Float, 8), limit);
    r.d = Vec3.init(1, 0, 0);
    _ = mixed.applyInvGeometryRay(r, &limit, null);
    try t.expect(limit < 8);
}

test "instance ray projection keeps the parameter across extreme scales" {
    const large: Float = if (Float == f32) 0x1p80 else 0x1p560;
    const r = Ray.init(Vec3.init(0, 0, 4), Vec3.init(0, 2, -4), 0, -1);
    const id = Transform.identity();
    var reference: Float = 1;
    const normal = id.applyInvRayTMax(r, &reference);
    try std.testing.expect(reference < 1 and reference > 0);
    for ([_]Float{ large, 1 / large }) |s| {
        const instance = Transform.scale(s, s, s);
        var limit: Float = 1;
        const hit = instance.applyInvRayTMax(r, &limit);
        try std.testing.expectEqual(reference, limit);
        try std.testing.expectEqual(normal.o.y, hit.o.y * s);
        try std.testing.expectEqual(normal.o.z, hit.o.z * s);
    }
}

test "right-handed quarter turns and their inverses permute the axes" {
    const t = std.testing;
    const rotations = [_]Transform{ Transform.rotateX(90), Transform.rotateY(90), Transform.rotateZ(90) };
    const basis = [_]Vec3{ Vec3.init(1, 0, 0), Vec3.init(0, 1, 0), Vec3.init(0, 0, 1) };
    for (&rotations, 0..) |*rotation, i| {
        const src = basis[(i + 1) % 3];
        const dst = basis[(i + 2) % 3];
        try t.expectApproxEqAbs(@as(Float, 0), rotation.applyVec(src).sub(dst).len(), 1e-6);
        try t.expectApproxEqAbs(@as(Float, 0), rotation.applyInvVec(dst).sub(src).len(), 1e-6);
    }
}

test "inverse surface interaction restores derivatives, media and identifiers" {
    const t = std.testing;
    // A quarter turn after nonuniform scaling, then translation.
    const xf = Transform.fromMat4(.{ .m = .{
        .{ 0, -4, 0, 3 }, .{ 2, 0, 0, -5 }, .{ 0, 0, 0.5, 7 }, .{ 0, 0, 0, 1 },
    } });
    const si = SurfaceInteraction{
        .p = Vec3.init(1, 2, -4),
        .p_err = Vec3.init(0.01, 0.02, 0.03),
        .n = Vec3.init(0, 0, 1),
        .wo = Vec3.init(3, 4, 0).norm(),
        .uv = vm.Vec2.init(0.25, 0.75),
        .dpdu = Vec3.init(1, 0, 0),
        .dpdv = Vec3.init(0, 2, 0),
        .dndu = Vec3.init(2, 3, 0),
        .dndv = Vec3.init(-1, 4, 0),
        .shading = .{
            .n = Vec3.init(0, 3, 4).norm(),
            .dpdu = Vec3.init(2, 0, 0),
            .dpdv = Vec3.init(0, 4, -3),
            .dndu = Vec3.init(4, 0, 0),
            .dndv = Vec3.init(0, 8, -6),
        },
        .dpdx = Vec3.init(1, 2, 0),
        .dpdy = Vec3.init(-2, 1, 0),
        .dudx = 0.5,
        .dvdx = 2,
        .dudy = -1,
        .dvdy = 3,
        .time = 0.25,
        .material_id = 12,
        .area_light_id = 13,
        .medium_inside = 14,
        .medium_outside = 15,
        .face_index = 16,
        .shape_id = 17,
        .prim_id = 18,
    };
    const hit = xf.applySurfaceInteraction(&si);
    try t.expectEqual(Vec3.init(-5, -3, 5), hit.p);
    try t.expect(hit.dpdu.y == 2 and hit.dpdv.x == -8);
    try t.expect(hit.dndu.x == -0.75 and hit.dndu.y == 1);
    try t.expect(hit.shading.dndv.x == -2 and hit.shading.dndv.z == -12);
    try t.expectEqual(Vec3.init(-8, 2, 0), hit.dpdx);
    try t.expectEqual(Vec3.init(-4, -4, 0), hit.dpdy);
    try t.expectApproxEqAbs(@as(Float, 0), hit.wo.sub(Vec3.init(-8, 3, 0).norm()).len(), 8 * types.machine_eps);
    try t.expectApproxEqAbs(@as(Float, 0), hit.shading.n.sub(Vec3.init(-3, 0, 32).norm()).len(), 8 * types.machine_eps);

    const back = xf.invert().applySurfaceInteraction(&hit);
    inline for (.{ "p", "wo", "n", "dpdu", "dpdv", "dndu", "dndv", "dpdx", "dpdy" }) |field| {
        try t.expectApproxEqAbs(@as(Float, 0), @field(back, field).sub(@field(si, field)).len(), 8 * types.machine_eps);
    }
    inline for (.{ "n", "dpdu", "dpdv", "dndu", "dndv" }) |field| {
        try t.expectApproxEqAbs(@as(Float, 0), @field(back.shading, field).sub(@field(si.shading, field)).len(), 8 * types.machine_eps);
    }
    try t.expect(back.p_err.x >= si.p_err.x and back.p_err.y >= si.p_err.y and back.p_err.z >= si.p_err.z);
    inline for (.{ "uv", "time", "dudx", "dvdx", "dudy", "dvdy", "material_id", "area_light_id", "medium_inside", "medium_outside", "face_index", "shape_id", "prim_id" }) |field| {
        try t.expectEqual(@field(si, field), @field(back, field));
    }
}

test "transformed interaction directions remain unit length at extreme scales" {
    const large: Float = if (Float == f32) 0x1p75 else 0x1p538;
    const si = SurfaceInteraction{
        .n = Vec3.init(0, 1, 0),
        .shading = .{ .n = Vec3.init(0, 1, 0) },
        .wo = Vec3.init(0, -1, 0),
    };
    // Squared lengths may overflow, underflow, or round to a nonzero subnormal.
    for ([_]Float{ large, large / 3 }) |scale| {
        const xf = Transform.scale(1, scale, 1);
        for ([_]Transform{ xf, xf.invert() }) |tr| {
            const hit = tr.applySurfaceInteraction(&si);
            try std.testing.expectEqual(si.n, hit.n);
            try std.testing.expectEqual(si.shading.n, hit.shading.n);
            try std.testing.expectEqual(si.wo, hit.wo);
        }
    }
}
