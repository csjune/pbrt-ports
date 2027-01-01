/*
 * core/transform.h — 4x4 Affine/Projective Transform matching pbrt-v4
 * Zero-CRT freestanding C23.
 */
#ifndef PBRT_CORE_TRANSFORM_H
#define PBRT_CORE_TRANSFORM_H

#include "core/vecmath.h"

typedef struct Transform {
    Mat4 m;
    Mat4 m_inv;
    bool swaps_handedness;
} Transform;

PBRT_INLINE Transform xf_identity(void) {
    return (Transform){ mat4_identity(), mat4_identity(), false };
}

PBRT_INLINE Transform xf_from_pair(Mat4 m, Mat4 m_inv) {
    return (Transform){ m, m_inv, mat4_det3x3(m) < PBRT_F(0.0) };
}

PBRT_INLINE Transform xf_from_mat4(Mat4 m) {
    Mat4 inv;
    if (!mat4_inverse(m, &inv)) inv = mat4_identity();
    return xf_from_pair(m, inv);
}

PBRT_INLINE Transform xf_invert(Transform t) {
    return (Transform){ t.m_inv, t.m, t.swaps_handedness };
}

PBRT_INLINE Transform xf_compose(Transform a, Transform b) {
    Mat4 m = mat4_mul(a.m, b.m);
    Mat4 inv = mat4_mul(b.m_inv, a.m_inv);
    return (Transform){ m, inv, a.swaps_handedness != b.swaps_handedness };
}

/* v4's Transform composition accumulates the four columns with FMA,
 * from left to right. Keep this order for scene and instance transforms:
 * the rounded matrix determines both the vertices and the next CTM. */
PBRT_INLINE Mat4 scene_matrix_product(Mat4 a, Mat4 b) {
    Mat4 result = {};
    for (i32 i = 0; i < 4; ++i)
        for (i32 k = 0; k < 4; ++k)
            for (i32 j = 0; j < 4; ++j)
                result.m[i][j] = cf_fma(a.m[i][k], b.m[k][j], result.m[i][j]);
    return result;
}

PBRT_INLINE Transform scene_compose(Transform a, Transform b) {
    return xf_from_pair(scene_matrix_product(a.m, b.m), scene_matrix_product(b.m_inv, a.m_inv));
}

PBRT_INLINE Transform xf_translate(Vec3f d) {
    Mat4 m = {{
        { 1, 0, 0, d.x },
        { 0, 1, 0, d.y },
        { 0, 0, 1, d.z },
        { 0, 0, 0, 1 }
    }};
    Mat4 inv = {{
        { 1, 0, 0, -d.x },
        { 0, 1, 0, -d.y },
        { 0, 0, 1, -d.z },
        { 0, 0, 0,  1 }
    }};
    return (Transform){ m, inv, false };
}

PBRT_INLINE Transform xf_scale(Float x, Float y, Float z) {
    Mat4 m = {{
        { x, 0, 0, 0 },
        { 0, y, 0, 0 },
        { 0, 0, z, 0 },
        { 0, 0, 0, 1 }
    }};
    Mat4 inv = {{
        { x != PBRT_F(0.0) ? PBRT_F(1.0) / x : PBRT_F(0.0), 0, 0, 0 },
        { 0, y != PBRT_F(0.0) ? PBRT_F(1.0) / y : PBRT_F(0.0), 0, 0 },
        { 0, 0, z != PBRT_F(0.0) ? PBRT_F(1.0) / z : PBRT_F(0.0), 0 },
        { 0, 0, 0, 1 }
    }};
    return (Transform){ m, inv, (x * y * z) < PBRT_F(0.0) };
}

PBRT_INLINE Transform xf_rotate_x(Float deg) {
    Float s, c;
    cf_sincos(pbrt_radians(deg), &s, &c);
    Mat4 m = {{
        { 1, 0,  0, 0 },
        { 0, c, -s, 0 },
        { 0, s,  c, 0 },
        { 0, 0,  0, 1 }
    }};
    return (Transform){ m, mat4_transpose(m), false };
}

PBRT_INLINE Transform xf_rotate_y(Float deg) {
    Float s, c;
    cf_sincos(pbrt_radians(deg), &s, &c);
    Mat4 m = {{
        {  c, 0, s, 0 },
        {  0, 1, 0, 0 },
        { -s, 0, c, 0 },
        {  0, 0, 0, 1 }
    }};
    return (Transform){ m, mat4_transpose(m), false };
}

PBRT_INLINE Transform xf_rotate_z(Float deg) {
    Float s, c;
    cf_sincos(pbrt_radians(deg), &s, &c);
    Mat4 m = {{
        { c, -s, 0, 0 },
        { s,  c, 0, 0 },
        { 0,  0, 1, 0 },
        { 0,  0, 0, 1 }
    }};
    return (Transform){ m, mat4_transpose(m), false };
}

PBRT_INLINE Transform xf_rotate(Float deg, Vec3f axis) {
    Vec3f a = v3_norm(axis);
    Float s, c;
    cf_sincos(pbrt_radians(deg), &s, &c);
    Float omc = PBRT_F(1.0) - c;
    Mat4 m = mat4_identity();
    m.m[0][0] = a.x * a.x + (PBRT_F(1.0) - a.x * a.x) * c;
    m.m[0][1] = a.x * a.y * omc - a.z * s;
    m.m[0][2] = a.x * a.z * omc + a.y * s;
    m.m[1][0] = a.x * a.y * omc + a.z * s;
    m.m[1][1] = a.y * a.y + (PBRT_F(1.0) - a.y * a.y) * c;
    m.m[1][2] = a.y * a.z * omc - a.x * s;
    m.m[2][0] = a.x * a.z * omc - a.y * s;
    m.m[2][1] = a.y * a.z * omc + a.x * s;
    m.m[2][2] = a.z * a.z + (PBRT_F(1.0) - a.z * a.z) * c;
    return (Transform){ m, mat4_transpose(m), false };
}

/* Exact pbrt-v4 left-handed LookAt: returns cameraFromWorld (m_inv = worldFromCamera) */
PBRT_INLINE Transform xf_look_at(Vec3f pos, Vec3f look, Vec3f up) {
    Mat4 world_from_cam = mat4_identity();
    world_from_cam.m[0][3] = pos.x;
    world_from_cam.m[1][3] = pos.y;
    world_from_cam.m[2][3] = pos.z;

    Vec3f dir = v3_norm(v3_sub(look, pos));
    Vec3f right = v3_norm(v3_cross(v3_norm(up), dir));
    Vec3f new_up = v3_cross(dir, right);

    world_from_cam.m[0][0] = right.x;  world_from_cam.m[0][1] = new_up.x; world_from_cam.m[0][2] = dir.x;
    world_from_cam.m[1][0] = right.y;  world_from_cam.m[1][1] = new_up.y; world_from_cam.m[1][2] = dir.y;
    world_from_cam.m[2][0] = right.z;  world_from_cam.m[2][1] = new_up.z; world_from_cam.m[2][2] = dir.z;

    Mat4 cam_from_world;
    if (!mat4_inverse(world_from_cam, &cam_from_world)) cam_from_world = mat4_identity();
    return xf_from_pair(cam_from_world, world_from_cam);
}

PBRT_INLINE Transform xf_orthographic(Float znear, Float zfar) {
    return xf_compose(xf_scale(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0) / (zfar - znear)),
                      xf_translate((Vec3f){ PBRT_F(0.0), PBRT_F(0.0), -znear }));
}

PBRT_INLINE Transform xf_perspective(Float fov_deg, Float n, Float f) {
    Mat4 persp = {{
        { PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(0.0), f / (f - n), -f * n / (f - n) },
        { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0) }
    }};
    Float inv_tan = PBRT_F(1.0) / cf_tan(pbrt_radians(fov_deg) * PBRT_F(0.5));
    return xf_compose(xf_scale(inv_tan, inv_tan, PBRT_F(1.0)), xf_from_mat4(persp));
}

/* Matrix-level point/vec/normal application */
PBRT_INLINE Vec3f mat4_apply_point(const Mat4 *m, Vec3f p) {
    Float xp = m->m[0][0] * p.x + m->m[0][1] * p.y + m->m[0][2] * p.z + m->m[0][3];
    Float yp = m->m[1][0] * p.x + m->m[1][1] * p.y + m->m[1][2] * p.z + m->m[1][3];
    Float zp = m->m[2][0] * p.x + m->m[2][1] * p.y + m->m[2][2] * p.z + m->m[2][3];
    Float wp = m->m[3][0] * p.x + m->m[3][1] * p.y + m->m[3][2] * p.z + m->m[3][3];
    if (wp == PBRT_F(1.0)) return (Vec3f){ xp, yp, zp };
    return (Vec3f){ xp / wp, yp / wp, zp / wp };
}

/* ApplyInverse groups z with the translation. Regrouping it can select
 * a different NanoVDB stencil when a camera or medium is far from zero. */
PBRT_INLINE Vec3f mat4_apply_inv_point(const Mat4 *m, Vec3f p) {
    Float q[4];
    for (i32 i = 0; i < 4; ++i) {
        const Float *r = m->m[i];
        q[i] = (r[0] * p.x + r[1] * p.y) + (r[2] * p.z + r[3]);
    }
    Vec3f v = {q[0], q[1], q[2]};
    return q[3] == PBRT_F(1.0) ? v : v3_div(v, q[3]);
}

PBRT_INLINE Vec3f mat4_apply_vec(const Mat4 *m, Vec3f v) {
    return (Vec3f){
        m->m[0][0] * v.x + m->m[0][1] * v.y + m->m[0][2] * v.z,
        m->m[1][0] * v.x + m->m[1][1] * v.y + m->m[1][2] * v.z,
        m->m[2][0] * v.x + m->m[2][1] * v.y + m->m[2][2] * v.z
    };
}

PBRT_INLINE Vec3f mat4_apply_normal(const Mat4 *m_inv, Vec3f n) {
    return (Vec3f){
        m_inv->m[0][0] * n.x + m_inv->m[1][0] * n.y + m_inv->m[2][0] * n.z,
        m_inv->m[0][1] * n.x + m_inv->m[1][1] * n.y + m_inv->m[2][1] * n.z,
        m_inv->m[0][2] * n.x + m_inv->m[1][2] * n.y + m_inv->m[2][2] * n.z
    };
}

/* Transform application helpers */
PBRT_INLINE Vec3f xf_point(const Transform *t, Vec3f p) { return mat4_apply_point(&t->m, p); }
PBRT_INLINE Vec3f xf_vec(const Transform *t, Vec3f v) { return mat4_apply_vec(&t->m, v); }
PBRT_INLINE Vec3f xf_normal(const Transform *t, Vec3f n) { return mat4_apply_normal(&t->m_inv, n); }

PBRT_INLINE Vec3f xf_inv_point(const Transform *t, Vec3f p) { return mat4_apply_inv_point(&t->m_inv, p); }
PBRT_INLINE Vec3f xf_inv_vec(const Transform *t, Vec3f v) { return mat4_apply_vec(&t->m_inv, v); }
PBRT_INLINE Vec3f xf_inv_normal(const Transform *t, Vec3f n) { return mat4_apply_normal(&t->m, n); }

PBRT_INLINE Vec3f xf_point_err(const Transform *t, Vec3f p, Vec3f p_err, Vec3f *out_err) {
    const Mat4 *m = &t->m;
    Float xp = (m->m[0][0] * p.x + m->m[0][1] * p.y) + (m->m[0][2] * p.z + m->m[0][3]);
    Float yp = (m->m[1][0] * p.x + m->m[1][1] * p.y) + (m->m[1][2] * p.z + m->m[1][3]);
    Float zp = (m->m[2][0] * p.x + m->m[2][1] * p.y) + (m->m[2][2] * p.z + m->m[2][3]);
    Float wp = (m->m[3][0] * p.x + m->m[3][1] * p.y) + (m->m[3][2] * p.z + m->m[3][3]);
    Float g3 = pbrt_gamma(3);
    Float g3p1 = g3 + PBRT_F(1.0);
    out_err->x = g3p1 * (cf_fabs(m->m[0][0]) * p_err.x + cf_fabs(m->m[0][1]) * p_err.y + cf_fabs(m->m[0][2]) * p_err.z)
               + g3   * (cf_fabs(m->m[0][0] * p.x) + cf_fabs(m->m[0][1] * p.y) + cf_fabs(m->m[0][2] * p.z) + cf_fabs(m->m[0][3]));
    out_err->y = g3p1 * (cf_fabs(m->m[1][0]) * p_err.x + cf_fabs(m->m[1][1]) * p_err.y + cf_fabs(m->m[1][2]) * p_err.z)
               + g3   * (cf_fabs(m->m[1][0] * p.x) + cf_fabs(m->m[1][1] * p.y) + cf_fabs(m->m[1][2] * p.z) + cf_fabs(m->m[1][3]));
    out_err->z = g3p1 * (cf_fabs(m->m[2][0]) * p_err.x + cf_fabs(m->m[2][1]) * p_err.y + cf_fabs(m->m[2][2]) * p_err.z)
               + g3   * (cf_fabs(m->m[2][0] * p.x) + cf_fabs(m->m[2][1] * p.y) + cf_fabs(m->m[2][2] * p.z) + cf_fabs(m->m[2][3]));
    if (wp == PBRT_F(1.0)) return (Vec3f){ xp, yp, zp };
    Float inv = PBRT_F(1.0) / wp;
    *out_err = v3_scale(*out_err, cf_fabs(inv));
    return (Vec3f){ xp * inv, yp * inv, zp * inv };
}

PBRT_INLINE Float pbrt_project_ray_offset(Vec3f d, Vec3f delta) {
    Float l2 = v3_len_sq(d), projection = v3_dot(d, delta);
    if (l2 >= PBRT_MIN_NORMAL && !cf_isinf(l2) && !cf_isinf(projection))
        return projection / l2;
    // Keep the parameter even if squaring the transformed direction overflows.
    Float scale = v3_max_comp(v3_abs(d));
    if (scale == 0) return 0;
    Vec3f q = v3_div(d, scale);
    return (v3_dot(q, delta) / v3_len_sq(q)) / scale;
}

// Invert the rounded subtraction. Choose the first representable parent
// limit that still admits this local hit after the origin shift.
PBRT_INLINE Float pbrt_restore_ray_parameter(Float t, Float dt) {
    if (dt == 0) return t;
    Float parent = t + dt;
    if (parent - dt < t) return pbrt_next_float_up(parent);
    Float prev = pbrt_next_float_down(parent);
    return prev - dt >= t ? prev : parent;
}

/* Transform::operator() and ApplyInverse both offset a Point3fi origin. */
PBRT_INLINE Float ray_axis_error(bool affine, const Float row[4], int i, Float a, Float p, Float error) {
    // FastTwoSum recovers the smaller operand exactly for an exact translation.
    if (affine && row[i] == 1 && row[(i + 1) % 3] == 0 && row[(i + 2) % 3] == 0 && cf_isfinite(p)) {
        Float b = row[3];
        if (cf_fabs(a) >= cf_fabs(b) ? p - a == b : p - b == a) return 0;
    }
    return error;
}

PBRT_INLINE Float ray_origin_midpoint(Float lo, Float hi, bool geometry) {
    Float mid = (lo + hi) * PBRT_F(0.5);
    return geometry && cf_isinf(mid) ? lo * PBRT_F(0.5) + hi * PBRT_F(0.5) : mid;
}

PBRT_INLINE Ray mat4_apply_ray_impl(const Mat4 *m, Ray r, Float *t_max, Float *offset, bool geometry) {
    Float x = r.o.x, y = r.o.y, z = r.o.z;
    Float xp, yp, zp, wp, ex, ey, ez;
    {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
        Float p00 = m->m[0][0] * x, p01 = m->m[0][1] * y, p02 = m->m[0][2] * z;
        Float p10 = m->m[1][0] * x, p11 = m->m[1][1] * y, p12 = m->m[1][2] * z;
        Float p20 = m->m[2][0] * x, p21 = m->m[2][1] * y, p22 = m->m[2][2] * z;
        xp = (p00 + p01) + (p02 + m->m[0][3]);
        yp = (p10 + p11) + (p12 + m->m[1][3]);
        zp = (p20 + p21) + (p22 + m->m[2][3]);
        wp = (m->m[3][0] * x + m->m[3][1] * y) + (m->m[3][2] * z + m->m[3][3]);
        Float g3 = pbrt_gamma(3);
        ex = g3 * (cf_fabs(p00) + cf_fabs(p01) + cf_fabs(p02) + cf_fabs(m->m[0][3]));
        ey = g3 * (cf_fabs(p10) + cf_fabs(p11) + cf_fabs(p12) + cf_fabs(m->m[1][3]));
        ez = g3 * (cf_fabs(p20) + cf_fabs(p21) + cf_fabs(p22) + cf_fabs(m->m[2][3]));
    }
    if (geometry) {
        bool affine = m->m[3][0] == 0 && m->m[3][1] == 0 && m->m[3][2] == 0 && m->m[3][3] == 1;
        ex = ray_axis_error(affine, m->m[0], 0, x, xp, ex);
        ey = ray_axis_error(affine, m->m[1], 1, y, yp, ey);
        ez = ray_axis_error(affine, m->m[2], 2, z, zp, ez);
    }
    Float lx = ex == PBRT_F(0.0) ? xp : pbrt_next_float_down(xp - ex);
    Float hx = ex == PBRT_F(0.0) ? xp : pbrt_next_float_up(xp + ex);
    Float ly = ey == PBRT_F(0.0) ? yp : pbrt_next_float_down(yp - ey);
    Float hy = ey == PBRT_F(0.0) ? yp : pbrt_next_float_up(yp + ey);
    Float lz = ez == PBRT_F(0.0) ? zp : pbrt_next_float_down(zp - ez);
    Float hz = ez == PBRT_F(0.0) ? zp : pbrt_next_float_up(zp + ez);
    if (wp != PBRT_F(1.0)) {
        Float a0 = lx / wp, a1 = hx / wp;
        lx = pbrt_next_float_down(a0 < a1 ? a0 : a1);
        hx = pbrt_next_float_up(a0 > a1 ? a0 : a1);
        Float b0 = ly / wp, b1 = hy / wp;
        ly = pbrt_next_float_down(b0 < b1 ? b0 : b1);
        hy = pbrt_next_float_up(b0 > b1 ? b0 : b1);
        Float c0 = lz / wp, c1 = hz / wp;
        lz = pbrt_next_float_down(c0 < c1 ? c0 : c1);
        hz = pbrt_next_float_up(c0 > c1 ? c0 : c1);
    }
    Vec3f d = mat4_apply_vec(m, r.d);
    Vec3f o = vec3(ray_origin_midpoint(lx, hx, geometry), ray_origin_midpoint(ly, hy, geometry),
                   ray_origin_midpoint(lz, hz, geometry));
    Float dt = 0;
    if (d.x != 0 || d.y != 0 || d.z != 0) {
        Vec3f err = v3_scale(vec3(hx - lx, hy - ly, hz - lz), PBRT_F(0.5));
        Vec3f shift = v3_scale(d, pbrt_project_ray_offset(v3_abs(d), err));
        Vec3f original = o;
        // Adding an exact zero can round a parallel ray off a shared edge.
        if (shift.x != 0)
            o.x = ray_origin_midpoint(pbrt_next_float_down(lx + shift.x),
                                      pbrt_next_float_up(hx + shift.x), geometry);
        if (shift.y != 0)
            o.y = ray_origin_midpoint(pbrt_next_float_down(ly + shift.y),
                                      pbrt_next_float_up(hy + shift.y), geometry);
        if (shift.z != 0)
            o.z = ray_origin_midpoint(pbrt_next_float_down(lz + shift.z),
                                      pbrt_next_float_up(hz + shift.z), geometry);
        if (t_max || offset) {
            // Project the actual displacement after interval rounding.
            dt = cf_max(0, pbrt_project_ray_offset(d, v3_sub(o, original)));
            if (t_max) *t_max -= dt;
        }
    }
    if (offset) *offset = dt;
    return (Ray){ o, d, r.time, r.medium_id };
}

PBRT_INLINE Ray mat4_apply_geometry_ray(const Mat4 *m, Ray r, Float *t_max, Float *offset) {
    return mat4_apply_ray_impl(m, r, t_max, offset, true);
}

PBRT_INLINE Ray mat4_apply_ray_tmax(const Mat4 *m, Ray r, Float *t_max) {
    return mat4_apply_ray_impl(m, r, t_max, nullptr, false);
}

PBRT_INLINE Ray xf_ray(const Transform *t, Ray r) {
    return mat4_apply_ray_tmax(&t->m, r, nullptr);
}

PBRT_INLINE Ray xf_inv_ray(const Transform *t, Ray r) {
    return mat4_apply_ray_tmax(&t->m_inv, r, nullptr);
}

PBRT_INLINE Ray xf_inv_ray_tmax(const Transform *t, Ray r, Float *t_max) {
    return mat4_apply_ray_tmax(&t->m_inv, r, t_max);
}

PBRT_INLINE RayDiff xf_ray_diff(const Transform *t, RayDiff rd) {
    RayDiff out;
    out.ray = xf_ray(t, rd.ray);
    out.has_diffs = rd.has_diffs;
    if (rd.has_diffs) {
        out.rx_o = xf_point(t, rd.rx_o);
        out.rx_d = xf_vec(t, rd.rx_d);
        out.ry_o = xf_point(t, rd.ry_o);
        out.ry_d = xf_vec(t, rd.ry_d);
    }
    return out;
}

PBRT_INLINE Bounds3f xf_bounds(const Transform *t, Bounds3f b) {
    Bounds3f bt = bounds3f_empty();
    for (i32 i = 0; i < 8; ++i)
        bt = bounds3f_union_pt(bt, xf_point(t, bounds3f_corner(b, i)));
    return bt;
}

PBRT_INLINE SurfaceInteraction xf_surface_interaction(const Transform *t, const SurfaceInteraction *si) {
    SurfaceInteraction r = *si;
    r.p = xf_point_err(t, si->p, si->p_err, &r.p_err);
    r.n = v3_interaction_norm(xf_normal(t, si->n));
    r.wo = v3_interaction_norm(xf_vec(t, si->wo));
    r.dpdu = xf_vec(t, si->dpdu);
    r.dpdv = xf_vec(t, si->dpdv);
    r.dndu = xf_normal(t, si->dndu);
    r.dndv = xf_normal(t, si->dndv);
    r.shading.n = v3_interaction_norm(xf_normal(t, si->shading.n));
    r.shading.dpdu = xf_vec(t, si->shading.dpdu);
    r.shading.dpdv = xf_vec(t, si->shading.dpdv);
    r.shading.dndu = xf_normal(t, si->shading.dndu);
    r.shading.dndv = xf_normal(t, si->shading.dndv);
    r.shading.n = v3_face_forward(r.shading.n, r.n);
    r.dpdx = xf_vec(t, si->dpdx);
    r.dpdy = xf_vec(t, si->dpdy);
    return r;
}

#endif /* PBRT_CORE_TRANSFORM_H */
