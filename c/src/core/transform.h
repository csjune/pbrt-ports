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
    return (Transform){ m, m_inv, mat4_det3x3(m) < 0.0f };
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

PBRT_INLINE Transform xf_scale(f32 x, f32 y, f32 z) {
    Mat4 m = {{
        { x, 0, 0, 0 },
        { 0, y, 0, 0 },
        { 0, 0, z, 0 },
        { 0, 0, 0, 1 }
    }};
    Mat4 inv = {{
        { x != 0.0f ? 1.0f / x : 0.0f, 0, 0, 0 },
        { 0, y != 0.0f ? 1.0f / y : 0.0f, 0, 0 },
        { 0, 0, z != 0.0f ? 1.0f / z : 0.0f, 0 },
        { 0, 0, 0, 1 }
    }};
    return (Transform){ m, inv, (x * y * z) < 0.0f };
}

PBRT_INLINE Transform xf_rotate_x(f32 deg) {
    f32 s, c;
    c_sincosf(pbrt_radians(deg), &s, &c);
    Mat4 m = {{
        { 1, 0,  0, 0 },
        { 0, c, -s, 0 },
        { 0, s,  c, 0 },
        { 0, 0,  0, 1 }
    }};
    return (Transform){ m, mat4_transpose(m), false };
}

PBRT_INLINE Transform xf_rotate_y(f32 deg) {
    f32 s, c;
    c_sincosf(pbrt_radians(deg), &s, &c);
    Mat4 m = {{
        {  c, 0, s, 0 },
        {  0, 1, 0, 0 },
        { -s, 0, c, 0 },
        {  0, 0, 0, 1 }
    }};
    return (Transform){ m, mat4_transpose(m), false };
}

PBRT_INLINE Transform xf_rotate_z(f32 deg) {
    f32 s, c;
    c_sincosf(pbrt_radians(deg), &s, &c);
    Mat4 m = {{
        { c, -s, 0, 0 },
        { s,  c, 0, 0 },
        { 0,  0, 1, 0 },
        { 0,  0, 0, 1 }
    }};
    return (Transform){ m, mat4_transpose(m), false };
}

PBRT_INLINE Transform xf_rotate(f32 deg, Vec3f axis) {
    Vec3f a = v3_norm(axis);
    f32 s, c;
    c_sincosf(pbrt_radians(deg), &s, &c);
    f32 omc = 1.0f - c;
    Mat4 m = mat4_identity();
    m.m[0][0] = a.x * a.x + (1.0f - a.x * a.x) * c;
    m.m[0][1] = a.x * a.y * omc - a.z * s;
    m.m[0][2] = a.x * a.z * omc + a.y * s;
    m.m[1][0] = a.x * a.y * omc + a.z * s;
    m.m[1][1] = a.y * a.y + (1.0f - a.y * a.y) * c;
    m.m[1][2] = a.y * a.z * omc - a.x * s;
    m.m[2][0] = a.x * a.z * omc - a.y * s;
    m.m[2][1] = a.y * a.z * omc + a.x * s;
    m.m[2][2] = a.z * a.z + (1.0f - a.z * a.z) * c;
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

PBRT_INLINE Transform xf_orthographic(f32 znear, f32 zfar) {
    return xf_compose(xf_scale(1.0f, 1.0f, 1.0f / (zfar - znear)),
                      xf_translate((Vec3f){ 0.0f, 0.0f, -znear }));
}

PBRT_INLINE Transform xf_perspective(f32 fov_deg, f32 n, f32 f) {
    Mat4 persp = {{
        { 1.0f, 0.0f, 0.0f, 0.0f },
        { 0.0f, 1.0f, 0.0f, 0.0f },
        { 0.0f, 0.0f, f / (f - n), -f * n / (f - n) },
        { 0.0f, 0.0f, 1.0f, 0.0f }
    }};
    f32 inv_tan = 1.0f / c_tanf(pbrt_radians(fov_deg) * 0.5f);
    return xf_compose(xf_scale(inv_tan, inv_tan, 1.0f), xf_from_mat4(persp));
}

/* Matrix-level point/vec/normal application */
PBRT_INLINE Vec3f mat4_apply_point(const Mat4 *m, Vec3f p) {
    f32 xp = m->m[0][0] * p.x + m->m[0][1] * p.y + m->m[0][2] * p.z + m->m[0][3];
    f32 yp = m->m[1][0] * p.x + m->m[1][1] * p.y + m->m[1][2] * p.z + m->m[1][3];
    f32 zp = m->m[2][0] * p.x + m->m[2][1] * p.y + m->m[2][2] * p.z + m->m[2][3];
    f32 wp = m->m[3][0] * p.x + m->m[3][1] * p.y + m->m[3][2] * p.z + m->m[3][3];
    if (wp == 1.0f) return (Vec3f){ xp, yp, zp };
    f32 inv = 1.0f / wp;
    return (Vec3f){ xp * inv, yp * inv, zp * inv };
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

PBRT_INLINE Vec3f xf_inv_point(const Transform *t, Vec3f p) { return mat4_apply_point(&t->m_inv, p); }
PBRT_INLINE Vec3f xf_inv_vec(const Transform *t, Vec3f v) { return mat4_apply_vec(&t->m_inv, v); }
PBRT_INLINE Vec3f xf_inv_normal(const Transform *t, Vec3f n) { return mat4_apply_normal(&t->m, n); }

PBRT_INLINE Vec3f xf_point_err(const Transform *t, Vec3f p, Vec3f p_err, Vec3f *out_err) {
    const Mat4 *m = &t->m;
    f32 xp = m->m[0][0] * p.x + m->m[0][1] * p.y + m->m[0][2] * p.z + m->m[0][3];
    f32 yp = m->m[1][0] * p.x + m->m[1][1] * p.y + m->m[1][2] * p.z + m->m[1][3];
    f32 zp = m->m[2][0] * p.x + m->m[2][1] * p.y + m->m[2][2] * p.z + m->m[2][3];
    f32 wp = m->m[3][0] * p.x + m->m[3][1] * p.y + m->m[3][2] * p.z + m->m[3][3];
    f32 g3 = pbrt_gamma(3);
    f32 g3p1 = g3 + 1.0f;
    out_err->x = g3p1 * (c_fabsf(m->m[0][0]) * p_err.x + c_fabsf(m->m[0][1]) * p_err.y + c_fabsf(m->m[0][2]) * p_err.z)
               + g3   * (c_fabsf(m->m[0][0] * p.x) + c_fabsf(m->m[0][1] * p.y) + c_fabsf(m->m[0][2] * p.z) + c_fabsf(m->m[0][3]));
    out_err->y = g3p1 * (c_fabsf(m->m[1][0]) * p_err.x + c_fabsf(m->m[1][1]) * p_err.y + c_fabsf(m->m[1][2]) * p_err.z)
               + g3   * (c_fabsf(m->m[1][0] * p.x) + c_fabsf(m->m[1][1] * p.y) + c_fabsf(m->m[1][2] * p.z) + c_fabsf(m->m[1][3]));
    out_err->z = g3p1 * (c_fabsf(m->m[2][0]) * p_err.x + c_fabsf(m->m[2][1]) * p_err.y + c_fabsf(m->m[2][2]) * p_err.z)
               + g3   * (c_fabsf(m->m[2][0] * p.x) + c_fabsf(m->m[2][1] * p.y) + c_fabsf(m->m[2][2] * p.z) + c_fabsf(m->m[2][3]));
    if (wp == 1.0f) return (Vec3f){ xp, yp, zp };
    f32 inv = 1.0f / wp;
    *out_err = v3_scale(*out_err, c_fabsf(inv));
    return (Vec3f){ xp * inv, yp * inv, zp * inv };
}

PBRT_INLINE Ray xf_ray(const Transform *t, Ray r) {
    return (Ray){ xf_point(t, r.o), xf_vec(t, r.d), r.time, r.medium_id };
}

PBRT_INLINE Ray xf_inv_ray(const Transform *t, Ray r) {
    return (Ray){ xf_inv_point(t, r.o), xf_inv_vec(t, r.d), r.time, r.medium_id };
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
    r.n = v3_norm(xf_normal(t, si->n));
    r.wo = v3_norm(xf_vec(t, si->wo));
    r.dpdu = xf_vec(t, si->dpdu);
    r.dpdv = xf_vec(t, si->dpdv);
    r.dndu = xf_normal(t, si->dndu);
    r.dndv = xf_normal(t, si->dndv);
    r.shading.n = v3_norm(xf_normal(t, si->shading.n));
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
