/*
 * core/film_camera.c — C23 AnimatedTransform, Pixel Filters & FilterSampler,
 * Film (RGBFilm / GBufferFilm / SpectralFilm with PixelSensor & filter-convolved AddSplat),
 * and Cameras (Perspective / Orthographic / Spherical / Realistic with .dat lens tracing).
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "core/film_camera.h"

#include "core/bxdf.h"
#include "data/tables.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"

/* ============================================================================
 * Internal Case-Insensitive Suffix Check
 * ============================================================================ */

static bool ends_with_ci(const char *s, const char *suffix) {
    if (!s || !suffix) return false;
    usize ls = strlen(s), lq = strlen(suffix);
    if (lq > ls) return false;
    const char *p = s + (ls - lq);
    for (usize i = 0; i < lq; ++i) {
        char a = p[i], b = suffix[i];
        if (a >= 'A' && a <= 'Z') a = (char)(a - 'A' + 'a');
        if (b >= 'A' && b <= 'Z') b = (char)(b - 'A' + 'a');
        if (a != b) return false;
    }
    return true;
}

static bool mat4_equal(const Mat4 *a, const Mat4 *b) {
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            if (a->m[i][j] != b->m[i][j]) return false;
    return true;
}

/* ============================================================================
 * 1. Quaternion & AnimatedTransform
 * ============================================================================ */

PbrtQuaternion pbrt_quat_identity(void) {
    return (PbrtQuaternion){ { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) }, PBRT_F(1.0) };
}

Float pbrt_quat_dot(PbrtQuaternion a, PbrtQuaternion b) {
    return v3_dot(a.v, b.v) + a.w * b.w;
}

PbrtQuaternion pbrt_quat_norm(PbrtQuaternion q) {
    Float l = cf_sqrt(pbrt_quat_dot(q, q));
    if (l <= PBRT_F(0.0)) return pbrt_quat_identity();
    Float inv = PBRT_F(1.0) / l;
    return (PbrtQuaternion){ v3_scale(q.v, inv), q.w * inv };
}

PbrtQuaternion pbrt_quat_slerp(Float t, PbrtQuaternion q1, PbrtQuaternion q2) {
    Float cos_theta = pbrt_quat_dot(q1, q2);
    if (cos_theta < PBRT_F(0.0)) {
        q2.v = v3_neg(q2.v);
        q2.w = -q2.w;
        cos_theta = -cos_theta;
    }
    if (cos_theta > PBRT_F(0.9995)) {
        PbrtQuaternion q = {
            v3_add(v3_scale(q1.v, PBRT_F(1.0) - t), v3_scale(q2.v, t)),
            (PBRT_F(1.0) - t) * q1.w + t * q2.w
        };
        return pbrt_quat_norm(q);
    }
    Float theta = cf_safe_acos(cos_theta);
    Float thetap = theta * t;
    PbrtQuaternion qperp = {
        v3_sub(q2.v, v3_scale(q1.v, cos_theta)),
        q2.w - q1.w * cos_theta
    };
    qperp = pbrt_quat_norm(qperp);
    Float s, c;
    cf_sincos(thetap, &s, &c);
    return (PbrtQuaternion){
        v3_add(v3_scale(q1.v, c), v3_scale(qperp.v, s)),
        q1.w * c + qperp.w * s
    };
}

PbrtQuaternion pbrt_quat_from_transform(const Transform *xf) {
    const Mat4 *m = &xf->m;
    Float trace = m->m[0][0] + m->m[1][1] + m->m[2][2];
    PbrtQuaternion quat;
    if (trace > PBRT_F(0.0)) {
        Float s = cf_sqrt(trace + PBRT_F(1.0));
        quat.w = s * PBRT_F(0.5);
        s = PBRT_F(0.5) / s;
        quat.v.x = (m->m[2][1] - m->m[1][2]) * s;
        quat.v.y = (m->m[0][2] - m->m[2][0]) * s;
        quat.v.z = (m->m[1][0] - m->m[0][1]) * s;
    } else {
        static const i32 nxt[3] = { 1, 2, 0 };
        Float q[3];
        i32 i = 0;
        if (m->m[1][1] > m->m[0][0]) i = 1;
        if (m->m[2][2] > m->m[i][i]) i = 2;
        i32 j = nxt[i];
        i32 k = nxt[j];
        Float s = cf_safe_sqrt((m->m[i][i] - (m->m[j][j] + m->m[k][k])) + PBRT_F(1.0));
        q[i] = s * PBRT_F(0.5);
        if (s != PBRT_F(0.0)) s = PBRT_F(0.5) / s;
        quat.w = (m->m[k][j] - m->m[j][k]) * s;
        q[j] = (m->m[j][i] + m->m[i][j]) * s;
        q[k] = (m->m[k][i] + m->m[i][k]) * s;
        quat.v = vec3(q[0], q[1], q[2]);
    }
    return pbrt_quat_norm(quat);
}

Transform pbrt_transform_from_quat(PbrtQuaternion q) {
    q = pbrt_quat_norm(q);
    Float xx = q.v.x * q.v.x, yy = q.v.y * q.v.y, zz = q.v.z * q.v.z;
    Float xy = q.v.x * q.v.y, xz = q.v.x * q.v.z, yz = q.v.y * q.v.z;
    Float wx = q.w * q.v.x,   wy = q.w * q.v.y,   wz = q.w * q.v.z;

    Mat4 m = mat4_identity();
    m.m[0][0] = PBRT_F(1.0) - PBRT_F(2.0) * (yy + zz);
    m.m[0][1] = PBRT_F(2.0) * (xy - wz);
    m.m[0][2] = PBRT_F(2.0) * (xz + wy);
    m.m[1][0] = PBRT_F(2.0) * (xy + wz);
    m.m[1][1] = PBRT_F(1.0) - PBRT_F(2.0) * (xx + zz);
    m.m[1][2] = PBRT_F(2.0) * (yz - wx);
    m.m[2][0] = PBRT_F(2.0) * (xz - wy);
    m.m[2][1] = PBRT_F(2.0) * (yz + wx);
    m.m[2][2] = PBRT_F(1.0) - PBRT_F(2.0) * (xx + yy);

    return (Transform){ m, mat4_transpose(m), false };
}

void pbrt_transform_decompose(const Transform *xf, Vec3f *T, Mat4 *R, Mat4 *S) {
    T->x = xf->m.m[0][3];
    T->y = xf->m.m[1][3];
    T->z = xf->m.m[2][3];

    Mat4 M = xf->m;
    for (i32 i = 0; i < 3; ++i)
        M.m[i][3] = M.m[3][i] = PBRT_F(0.0);
    M.m[3][3] = PBRT_F(1.0);

    /* Polar decomposition R_{k+1} = 0.5 * (R_k + (R_k^T)^{-1}) */
    *R = M;
    Float norm = PBRT_F(0.0);
    i32 count = 0;
    do {
        Mat4 Rt = mat4_transpose(*R);
        Mat4 Rit;
        if (!mat4_inverse(Rt, &Rit)) break;
        Mat4 Rnext;
        for (i32 i = 0; i < 4; ++i)
            for (i32 j = 0; j < 4; ++j)
                Rnext.m[i][j] = PBRT_F(0.5) * (R->m[i][j] + Rit.m[i][j]);
        norm = PBRT_F(0.0);
        for (i32 i = 0; i < 3; ++i) {
            Float n = cf_fabs(R->m[i][0] - Rnext.m[i][0]) +
                    cf_fabs(R->m[i][1] - Rnext.m[i][1]) +
                    cf_fabs(R->m[i][2] - Rnext.m[i][2]);
            norm = cf_max(norm, n);
        }
        *R = Rnext;
    } while (++count < 100 && norm > PBRT_F(1e-4));

    /* Ensure proper rotation (det(R) > 0) so quaternion extraction is valid on reflections */
    if (mat4_det3x3(*R) < PBRT_F(0.0)) {
        for (i32 i = 0; i < 3; ++i)
            for (i32 j = 0; j < 3; ++j)
                R->m[i][j] = -R->m[i][j];
    }

    Mat4 Rinv;
    if (!mat4_inverse(*R, &Rinv)) Rinv = mat4_identity();
    *S = mat4_mul(Rinv, M);
}

Transform pbrt_transform_rotate_from_to(Vec3f from, Vec3f to) {
    from = v3_norm(from);
    to = v3_norm(to);
    Vec3f refl;
    if (cf_fabs(from.x) < PBRT_F(0.72) && cf_fabs(to.x) < PBRT_F(0.72))
        refl = vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    else if (cf_fabs(from.y) < PBRT_F(0.72) && cf_fabs(to.y) < PBRT_F(0.72))
        refl = vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0));
    else
        refl = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));

    Vec3f u = v3_sub(refl, from);
    Vec3f v = v3_sub(refl, to);
    Float uu = v3_dot(u, u);
    Float vv = v3_dot(v, v);
    if (uu < PBRT_F(1e-12) || vv < PBRT_F(1e-12)) return xf_identity();
    Float uv = v3_dot(u, v);

    Float ua[3] = { u.x, u.y, u.z };
    Float va[3] = { v.x, v.y, v.z };
    Mat4 r = mat4_identity();
    for (i32 i = 0; i < 3; ++i) {
        for (i32 j = 0; j < 3; ++j) {
            r.m[i][j] = ((i == j) ? PBRT_F(1.0) : PBRT_F(0.0)) -
                        (PBRT_F(2.0) / uu) * ua[i] * ua[j] -
                        (PBRT_F(2.0) / vv) * va[i] * va[j] +
                        (PBRT_F(4.0) * uv / (uu * vv)) * va[i] * ua[j];
        }
    }
    return (Transform){ r, mat4_transpose(r), false };
}

PbrtAnimatedTransform pbrt_anim_xf_static(Transform xf) {
    PbrtAnimatedTransform at = { 0 };
    at.start_xf = xf;
    at.end_xf = xf;
    at.start_time = PBRT_F(0.0);
    at.end_time = PBRT_F(1.0);
    at.is_animated = false;
    at.has_rotation = false;
    return at;
}

PbrtAnimatedTransform pbrt_anim_xf_make(Transform xf0, Float t0, Transform xf1, Float t1) {
    PbrtAnimatedTransform at = { 0 };
    at.start_xf = xf0;
    at.end_xf = xf1;
    at.start_time = t0;
    at.end_time = t1;
    at.is_animated = !mat4_equal(&xf0.m, &xf1.m) && (t0 != t1);
    if (!at.is_animated) return at;

    Mat4 Rm;
    pbrt_transform_decompose(&xf0, &at.T[0], &Rm, &at.S[0]);
    Transform R0 = xf_from_pair(Rm, mat4_transpose(Rm));
    at.R[0] = pbrt_quat_from_transform(&R0);

    pbrt_transform_decompose(&xf1, &at.T[1], &Rm, &at.S[1]);
    Transform R1 = xf_from_pair(Rm, mat4_transpose(Rm));
    at.R[1] = pbrt_quat_from_transform(&R1);

    if (pbrt_quat_dot(at.R[0], at.R[1]) < PBRT_F(0.0)) {
        at.R[1].v = v3_neg(at.R[1].v);
        at.R[1].w = -at.R[1].w;
    }
    at.has_rotation = pbrt_quat_dot(at.R[0], at.R[1]) < PBRT_F(0.9995);
    return at;
}

Transform pbrt_anim_xf_interpolate(const PbrtAnimatedTransform *at, Float time) {
    if (!at->is_animated || time <= at->start_time) return at->start_xf;
    if (time >= at->end_time) return at->end_xf;

    Float dt = (time - at->start_time) / (at->end_time - at->start_time);
    Vec3f trans = v3_lerp(dt, at->T[0], at->T[1]);
    PbrtQuaternion rot = pbrt_quat_slerp(dt, at->R[0], at->R[1]);

    Mat4 scale_m;
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            scale_m.m[i][j] = cf_lerp(dt, at->S[0].m[i][j], at->S[1].m[i][j]);

    Transform Txf = xf_translate(trans);
    Transform Rxf = pbrt_transform_from_quat(rot);
    Transform Sxf = xf_from_mat4(scale_m);
    return xf_compose(Txf, xf_compose(Rxf, Sxf));
}

Vec3f pbrt_anim_xf_point(const PbrtAnimatedTransform *at, Vec3f p, Float time) {
    if (!at->is_animated || time <= at->start_time) return xf_point(&at->start_xf, p);
    if (time >= at->end_time) return xf_point(&at->end_xf, p);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_point(&t, p);
}

Vec3f pbrt_anim_xf_inv_point(const PbrtAnimatedTransform *at, Vec3f p, Float time) {
    // Transform::ApplyInverse groups the z product with translation.
    // This residual affects the footprint computed from a camera-space point.
    Transform t = pbrt_anim_xf_interpolate(at, time);
    const Mat4 *m = &t.m_inv;
    Float q[4];
    for (i32 i = 0; i < 4; ++i)
        q[i] = (m->m[i][0] * p.x + m->m[i][1] * p.y) +
               (m->m[i][2] * p.z + m->m[i][3]);
    Vec3f result = vec3(q[0], q[1], q[2]);
    return q[3] == PBRT_F(1.0) ? result : v3_div(result, q[3]);
}

Vec3f pbrt_anim_xf_vec(const PbrtAnimatedTransform *at, Vec3f v, Float time) {
    if (!at->is_animated || time <= at->start_time) return xf_vec(&at->start_xf, v);
    if (time >= at->end_time) return xf_vec(&at->end_xf, v);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_vec(&t, v);
}

Vec3f pbrt_anim_xf_inv_vec(const PbrtAnimatedTransform *at, Vec3f v, Float time) {
    if (!at->is_animated || time <= at->start_time) return xf_inv_vec(&at->start_xf, v);
    if (time >= at->end_time) return xf_inv_vec(&at->end_xf, v);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_inv_vec(&t, v);
}

Vec3f pbrt_anim_xf_normal(const PbrtAnimatedTransform *at, Vec3f n, Float time) {
    if (!at->is_animated || time <= at->start_time) return xf_normal(&at->start_xf, n);
    if (time >= at->end_time) return xf_normal(&at->end_xf, n);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_normal(&t, n);
}

Vec3f pbrt_anim_xf_inv_normal(const PbrtAnimatedTransform *at, Vec3f n, Float time) {
    if (!at->is_animated || time <= at->start_time) return xf_inv_normal(&at->start_xf, n);
    if (time >= at->end_time) return xf_inv_normal(&at->end_xf, n);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_inv_normal(&t, n);
}

Ray pbrt_anim_xf_ray(const PbrtAnimatedTransform *at, Ray r) {
    if (!at->is_animated || r.time <= at->start_time) return xf_ray(&at->start_xf, r);
    if (r.time >= at->end_time) return xf_ray(&at->end_xf, r);
    Transform t = pbrt_anim_xf_interpolate(at, r.time);
    return xf_ray(&t, r);
}

Ray pbrt_anim_xf_inv_ray(const PbrtAnimatedTransform *at, Ray r) {
    if (!at->is_animated || r.time <= at->start_time) return xf_inv_ray(&at->start_xf, r);
    if (r.time >= at->end_time) return xf_inv_ray(&at->end_xf, r);
    Transform t = pbrt_anim_xf_interpolate(at, r.time);
    return xf_inv_ray(&t, r);
}

RayDiff pbrt_anim_xf_ray_diff(const PbrtAnimatedTransform *at, RayDiff rd) {
    if (!at->is_animated || rd.ray.time <= at->start_time) return xf_ray_diff(&at->start_xf, rd);
    if (rd.ray.time >= at->end_time) return xf_ray_diff(&at->end_xf, rd);
    Transform t = pbrt_anim_xf_interpolate(at, rd.ray.time);
    return xf_ray_diff(&t, rd);
}

typedef struct AnimInterval {
    Float lo, hi;
} AnimInterval;

static AnimInterval aiv_exact(Float v) { return (AnimInterval){ v, v }; }
static AnimInterval aiv_pair(Float lo, Float hi) {
    return (AnimInterval){ lo < hi ? lo : hi, lo < hi ? hi : lo };
}
static AnimInterval aiv_add(AnimInterval a, AnimInterval b) {
    return (AnimInterval){ pbrt_next_float_down(a.lo + b.lo), pbrt_next_float_up(a.hi + b.hi) };
}
static AnimInterval aiv_mul(AnimInterval a, AnimInterval b) {
    Float p0 = a.lo * b.lo, p1 = a.hi * b.lo, p2 = a.lo * b.hi, p3 = a.hi * b.hi;
    Float mn = p0; if (p1 < mn) mn = p1; if (p2 < mn) mn = p2; if (p3 < mn) mn = p3;
    Float mx = p0; if (p1 > mx) mx = p1; if (p2 > mx) mx = p2; if (p3 > mx) mx = p3;
    return (AnimInterval){ pbrt_next_float_down(mn), pbrt_next_float_up(mx) };
}
static bool aiv_in_range(Float v, AnimInterval i) { return v >= i.lo && v <= i.hi; }
static AnimInterval aiv_sin(AnimInterval i) {
    Float low = cf_sin(cf_max(PBRT_F(0.0), i.lo));
    Float high = cf_sin(i.hi);
    if (low > high) { Float tmp = low; low = high; high = tmp; }
    low = cf_max(-PBRT_F(1.0), pbrt_next_float_down(low));
    high = cf_min(PBRT_F(1.0), pbrt_next_float_up(high));
    if (aiv_in_range(PBRT_PI * PBRT_F(0.5), i)) high = PBRT_F(1.0);
    if (aiv_in_range(PBRT_PI * PBRT_F(1.5), i)) low = -PBRT_F(1.0);
    return (AnimInterval){ low, high };
}
static AnimInterval aiv_cos(AnimInterval i) {
    Float low = cf_cos(cf_max(PBRT_F(0.0), i.lo));
    Float high = cf_cos(i.hi);
    if (low > high) { Float tmp = low; low = high; high = tmp; }
    low = cf_max(-PBRT_F(1.0), pbrt_next_float_down(low));
    high = cf_min(PBRT_F(1.0), pbrt_next_float_up(high));
    if (aiv_in_range(PBRT_PI, i)) low = -PBRT_F(1.0);
    return (AnimInterval){ low, high };
}

typedef struct AnimDerivTerm {
    Float kc, kx, ky, kz;
} AnimDerivTerm;

static Float anim_deriv_eval(AnimDerivTerm d, Vec3f p) {
    return d.kc + d.kx * p.x + d.ky * p.y + d.kz * p.z;
}

static void anim_find_zeros(Float c1, Float c2, Float c3, Float c4, Float c5,
                            Float theta, AnimInterval t_iv, Float zeros[8], i32 *n_zeros, i32 depth) {
    AnimInterval two_t = aiv_mul(aiv_exact(PBRT_F(2.0) * theta), t_iv);
    AnimInterval dadt = aiv_add(
        aiv_add(aiv_exact(c1), aiv_mul(aiv_add(aiv_exact(c2), aiv_mul(aiv_exact(c3), t_iv)), aiv_cos(two_t))),
        aiv_mul(aiv_add(aiv_exact(c4), aiv_mul(aiv_exact(c5), t_iv)), aiv_sin(two_t)));
    if (dadt.lo > PBRT_F(0.0) || dadt.hi < PBRT_F(0.0) || dadt.lo == dadt.hi)
        return;

    if (depth > 0 && (dadt.hi - dadt.lo) > PBRT_F(1e-3)) {
        Float mid = (t_iv.lo + t_iv.hi) * PBRT_F(0.5);
        anim_find_zeros(c1, c2, c3, c4, c5, theta, aiv_pair(t_iv.lo, mid), zeros, n_zeros, depth - 1);
        anim_find_zeros(c1, c2, c3, c4, c5, theta, aiv_pair(mid, t_iv.hi), zeros, n_zeros, depth - 1);
    } else {
        Float tn = (t_iv.lo + t_iv.hi) * PBRT_F(0.5);
        for (i32 i = 0; i < 4; ++i) {
            Float ct = cf_cos(PBRT_F(2.0) * theta * tn);
            Float st = cf_sin(PBRT_F(2.0) * theta * tn);
            Float fn = c1 + (c2 + c3 * tn) * ct + (c4 + c5 * tn) * st;
            Float fpn = (c3 + PBRT_F(2.0) * (c4 + c5 * tn) * theta) * ct +
                        (c5 - PBRT_F(2.0) * (c2 + c3 * tn) * theta) * st;
            if (fn == PBRT_F(0.0) || fpn == PBRT_F(0.0)) break;
            tn -= fn / fpn;
        }
        if (tn >= t_iv.lo - PBRT_F(1e-3) && tn < t_iv.hi + PBRT_F(1e-3) && *n_zeros < 8)
            zeros[(*n_zeros)++] = tn;
    }
}

Bounds3f pbrt_anim_xf_motion_bounds(const PbrtAnimatedTransform *at, Bounds3f b) {
    if (!at->is_animated) return xf_bounds(&at->start_xf, b);
    if (!at->has_rotation)
        return bounds3f_union(xf_bounds(&at->start_xf, b), xf_bounds(&at->end_xf, b));

    Float cos_theta = pbrt_quat_dot(at->R[0], at->R[1]);
    Float theta = cf_acos(cf_clamp(cos_theta, -PBRT_F(1.0), PBRT_F(1.0)));
    PbrtQuaternion qperp = pbrt_quat_norm((PbrtQuaternion){
        v3_sub(at->R[1].v, v3_scale(at->R[0].v, cos_theta)),
        at->R[1].w - at->R[0].w * cos_theta
    });

    Float t0x = at->T[0].x, t0y = at->T[0].y, t0z = at->T[0].z;
    Float t1x = at->T[1].x, t1y = at->T[1].y, t1z = at->T[1].z;
    Float q0x = at->R[0].v.x, q0y = at->R[0].v.y, q0z = at->R[0].v.z, q0w = at->R[0].w;
    Float qperpx = qperp.v.x, qperpy = qperp.v.y, qperpz = qperp.v.z, qperpw = qperp.w;
    Float s000 = at->S[0].m[0][0], s001 = at->S[0].m[0][1], s002 = at->S[0].m[0][2];
    Float s010 = at->S[0].m[1][0], s011 = at->S[0].m[1][1], s012 = at->S[0].m[1][2];
    Float s020 = at->S[0].m[2][0], s021 = at->S[0].m[2][1], s022 = at->S[0].m[2][2];
    Float s100 = at->S[1].m[0][0], s101 = at->S[1].m[0][1], s102 = at->S[1].m[0][2];
    Float s110 = at->S[1].m[1][0], s111 = at->S[1].m[1][1], s112 = at->S[1].m[1][2];
    Float s120 = at->S[1].m[2][0], s121 = at->S[1].m[2][1], s122 = at->S[1].m[2][2];

    AnimDerivTerm c1[3], c2[3], c3[3], c4[3], c5[3];
    c1[0] = (AnimDerivTerm){
            -t0x + t1x,
            (-PBRT_F(1.0) + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s000 +
                q0w * q0z * s010 - qperpx * qperpy * s010 + qperpw * qperpz * s010 -
                q0w * q0y * s020 - qperpw * qperpy * s020 - qperpx * qperpz * s020 +
                s100 - q0y * q0y * s100 - q0z * q0z * s100 - qperpy * qperpy * s100 -
                qperpz * qperpz * s100 - q0w * q0z * s110 + qperpx * qperpy * s110 -
                qperpw * qperpz * s110 + q0w * q0y * s120 + qperpw * qperpy * s120 +
                qperpx * qperpz * s120 +
                q0x * (-(q0y * s010) - q0z * s020 + q0y * s110 + q0z * s120),
            (-PBRT_F(1.0) + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s001 +
                q0w * q0z * s011 - qperpx * qperpy * s011 + qperpw * qperpz * s011 -
                q0w * q0y * s021 - qperpw * qperpy * s021 - qperpx * qperpz * s021 +
                s101 - q0y * q0y * s101 - q0z * q0z * s101 - qperpy * qperpy * s101 -
                qperpz * qperpz * s101 - q0w * q0z * s111 + qperpx * qperpy * s111 -
                qperpw * qperpz * s111 + q0w * q0y * s121 + qperpw * qperpy * s121 +
                qperpx * qperpz * s121 +
                q0x * (-(q0y * s011) - q0z * s021 + q0y * s111 + q0z * s121),
            (-PBRT_F(1.0) + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s002 +
                q0w * q0z * s012 - qperpx * qperpy * s012 + qperpw * qperpz * s012 -
                q0w * q0y * s022 - qperpw * qperpy * s022 - qperpx * qperpz * s022 +
                s102 - q0y * q0y * s102 - q0z * q0z * s102 - qperpy * qperpy * s102 -
                qperpz * qperpz * s102 - q0w * q0z * s112 + qperpx * qperpy * s112 -
                qperpw * qperpz * s112 + q0w * q0y * s122 + qperpw * qperpy * s122 +
                qperpx * qperpz * s122 +
                q0x * (-(q0y * s012) - q0z * s022 + q0y * s112 + q0z * s122)};

        c2[0] = (AnimDerivTerm){
            PBRT_F(0.0),
            -(qperpy * qperpy * s000) - qperpz * qperpz * s000 + qperpx * qperpy * s010 -
                qperpw * qperpz * s010 + qperpw * qperpy * s020 + qperpx * qperpz * s020 +
                q0y * q0y * (s000 - s100) + q0z * q0z * (s000 - s100) +
                qperpy * qperpy * s100 + qperpz * qperpz * s100 - qperpx * qperpy * s110 +
                qperpw * qperpz * s110 - qperpw * qperpy * s120 - qperpx * qperpz * s120 +
                PBRT_F(2.0) * q0x * qperpy * s010 * theta - PBRT_F(2.0) * q0w * qperpz * s010 * theta +
                PBRT_F(2.0) * q0w * qperpy * s020 * theta + PBRT_F(2.0) * q0x * qperpz * s020 * theta +
                q0y * (q0x * (-s010 + s110) + q0w * (-s020 + s120) +
                       PBRT_F(2.0) * (-PBRT_F(2.0) * qperpy * s000 + qperpx * s010 + qperpw * s020) * theta) +
                q0z * (q0w * (s010 - s110) + q0x * (-s020 + s120) -
                       PBRT_F(2.0) * (PBRT_F(2.0) * qperpz * s000 + qperpw * s010 - qperpx * s020) * theta),
            -(qperpy * qperpy * s001) - qperpz * qperpz * s001 + qperpx * qperpy * s011 -
                qperpw * qperpz * s011 + qperpw * qperpy * s021 + qperpx * qperpz * s021 +
                q0y * q0y * (s001 - s101) + q0z * q0z * (s001 - s101) +
                qperpy * qperpy * s101 + qperpz * qperpz * s101 - qperpx * qperpy * s111 +
                qperpw * qperpz * s111 - qperpw * qperpy * s121 - qperpx * qperpz * s121 +
                PBRT_F(2.0) * q0x * qperpy * s011 * theta - PBRT_F(2.0) * q0w * qperpz * s011 * theta +
                PBRT_F(2.0) * q0w * qperpy * s021 * theta + PBRT_F(2.0) * q0x * qperpz * s021 * theta +
                q0y * (q0x * (-s011 + s111) + q0w * (-s021 + s121) +
                       PBRT_F(2.0) * (-PBRT_F(2.0) * qperpy * s001 + qperpx * s011 + qperpw * s021) * theta) +
                q0z * (q0w * (s011 - s111) + q0x * (-s021 + s121) -
                       PBRT_F(2.0) * (PBRT_F(2.0) * qperpz * s001 + qperpw * s011 - qperpx * s021) * theta),
            -(qperpy * qperpy * s002) - qperpz * qperpz * s002 + qperpx * qperpy * s012 -
                qperpw * qperpz * s012 + qperpw * qperpy * s022 + qperpx * qperpz * s022 +
                q0y * q0y * (s002 - s102) + q0z * q0z * (s002 - s102) +
                qperpy * qperpy * s102 + qperpz * qperpz * s102 - qperpx * qperpy * s112 +
                qperpw * qperpz * s112 - qperpw * qperpy * s122 - qperpx * qperpz * s122 +
                PBRT_F(2.0) * q0x * qperpy * s012 * theta - PBRT_F(2.0) * q0w * qperpz * s012 * theta +
                PBRT_F(2.0) * q0w * qperpy * s022 * theta + PBRT_F(2.0) * q0x * qperpz * s022 * theta +
                q0y * (q0x * (-s012 + s112) + q0w * (-s022 + s122) +
                       PBRT_F(2.0) * (-PBRT_F(2.0) * qperpy * s002 + qperpx * s012 + qperpw * s022) * theta) +
                q0z * (q0w * (s012 - s112) + q0x * (-s022 + s122) -
                       PBRT_F(2.0) * (PBRT_F(2.0) * qperpz * s002 + qperpw * s012 - qperpx * s022) * theta)};

        c3[0] = (AnimDerivTerm){
            PBRT_F(0.0),
            -PBRT_F(2.0) *
                (q0x * qperpy * s010 - q0w * qperpz * s010 + q0w * qperpy * s020 +
                 q0x * qperpz * s020 - q0x * qperpy * s110 + q0w * qperpz * s110 -
                 q0w * qperpy * s120 - q0x * qperpz * s120 +
                 q0y * (-PBRT_F(2.0) * qperpy * s000 + qperpx * s010 + qperpw * s020 +
                        PBRT_F(2.0) * qperpy * s100 - qperpx * s110 - qperpw * s120) +
                 q0z * (-PBRT_F(2.0) * qperpz * s000 - qperpw * s010 + qperpx * s020 +
                        PBRT_F(2.0) * qperpz * s100 + qperpw * s110 - qperpx * s120)) *
                theta,
            -PBRT_F(2.0) *
                (q0x * qperpy * s011 - q0w * qperpz * s011 + q0w * qperpy * s021 +
                 q0x * qperpz * s021 - q0x * qperpy * s111 + q0w * qperpz * s111 -
                 q0w * qperpy * s121 - q0x * qperpz * s121 +
                 q0y * (-PBRT_F(2.0) * qperpy * s001 + qperpx * s011 + qperpw * s021 +
                        PBRT_F(2.0) * qperpy * s101 - qperpx * s111 - qperpw * s121) +
                 q0z * (-PBRT_F(2.0) * qperpz * s001 - qperpw * s011 + qperpx * s021 +
                        PBRT_F(2.0) * qperpz * s101 + qperpw * s111 - qperpx * s121)) *
                theta,
            -PBRT_F(2.0) *
                (q0x * qperpy * s012 - q0w * qperpz * s012 + q0w * qperpy * s022 +
                 q0x * qperpz * s022 - q0x * qperpy * s112 + q0w * qperpz * s112 -
                 q0w * qperpy * s122 - q0x * qperpz * s122 +
                 q0y * (-PBRT_F(2.0) * qperpy * s002 + qperpx * s012 + qperpw * s022 +
                        PBRT_F(2.0) * qperpy * s102 - qperpx * s112 - qperpw * s122) +
                 q0z * (-PBRT_F(2.0) * qperpz * s002 - qperpw * s012 + qperpx * s022 +
                        PBRT_F(2.0) * qperpz * s102 + qperpw * s112 - qperpx * s122)) *
                theta};

        c4[0] = (AnimDerivTerm){
            PBRT_F(0.0),
            -(q0x * qperpy * s010) + q0w * qperpz * s010 - q0w * qperpy * s020 -
                q0x * qperpz * s020 + q0x * qperpy * s110 - q0w * qperpz * s110 +
                q0w * qperpy * s120 + q0x * qperpz * s120 + PBRT_F(2.0) * q0y * q0y * s000 * theta +
                PBRT_F(2.0) * q0z * q0z * s000 * theta - PBRT_F(2.0) * qperpy * qperpy * s000 * theta -
                PBRT_F(2.0) * qperpz * qperpz * s000 * theta + PBRT_F(2.0) * qperpx * qperpy * s010 * theta -
                PBRT_F(2.0) * qperpw * qperpz * s010 * theta + PBRT_F(2.0) * qperpw * qperpy * s020 * theta +
                PBRT_F(2.0) * qperpx * qperpz * s020 * theta +
                q0y * (-(qperpx * s010) - qperpw * s020 + PBRT_F(2.0) * qperpy * (s000 - s100) +
                       qperpx * s110 + qperpw * s120 - PBRT_F(2.0) * q0x * s010 * theta -
                       PBRT_F(2.0) * q0w * s020 * theta) +
                q0z * (PBRT_F(2.0) * qperpz * s000 + qperpw * s010 - qperpx * s020 -
                       PBRT_F(2.0) * qperpz * s100 - qperpw * s110 + qperpx * s120 +
                       PBRT_F(2.0) * q0w * s010 * theta - PBRT_F(2.0) * q0x * s020 * theta),
            -(q0x * qperpy * s011) + q0w * qperpz * s011 - q0w * qperpy * s021 -
                q0x * qperpz * s021 + q0x * qperpy * s111 - q0w * qperpz * s111 +
                q0w * qperpy * s121 + q0x * qperpz * s121 + PBRT_F(2.0) * q0y * q0y * s001 * theta +
                PBRT_F(2.0) * q0z * q0z * s001 * theta - PBRT_F(2.0) * qperpy * qperpy * s001 * theta -
                PBRT_F(2.0) * qperpz * qperpz * s001 * theta + PBRT_F(2.0) * qperpx * qperpy * s011 * theta -
                PBRT_F(2.0) * qperpw * qperpz * s011 * theta + PBRT_F(2.0) * qperpw * qperpy * s021 * theta +
                PBRT_F(2.0) * qperpx * qperpz * s021 * theta +
                q0y * (-(qperpx * s011) - qperpw * s021 + PBRT_F(2.0) * qperpy * (s001 - s101) +
                       qperpx * s111 + qperpw * s121 - PBRT_F(2.0) * q0x * s011 * theta -
                       PBRT_F(2.0) * q0w * s021 * theta) +
                q0z * (PBRT_F(2.0) * qperpz * s001 + qperpw * s011 - qperpx * s021 -
                       PBRT_F(2.0) * qperpz * s101 - qperpw * s111 + qperpx * s121 +
                       PBRT_F(2.0) * q0w * s011 * theta - PBRT_F(2.0) * q0x * s021 * theta),
            -(q0x * qperpy * s012) + q0w * qperpz * s012 - q0w * qperpy * s022 -
                q0x * qperpz * s022 + q0x * qperpy * s112 - q0w * qperpz * s112 +
                q0w * qperpy * s122 + q0x * qperpz * s122 + PBRT_F(2.0) * q0y * q0y * s002 * theta +
                PBRT_F(2.0) * q0z * q0z * s002 * theta - PBRT_F(2.0) * qperpy * qperpy * s002 * theta -
                PBRT_F(2.0) * qperpz * qperpz * s002 * theta + PBRT_F(2.0) * qperpx * qperpy * s012 * theta -
                PBRT_F(2.0) * qperpw * qperpz * s012 * theta + PBRT_F(2.0) * qperpw * qperpy * s022 * theta +
                PBRT_F(2.0) * qperpx * qperpz * s022 * theta +
                q0y * (-(qperpx * s012) - qperpw * s022 + PBRT_F(2.0) * qperpy * (s002 - s102) +
                       qperpx * s112 + qperpw * s122 - PBRT_F(2.0) * q0x * s012 * theta -
                       PBRT_F(2.0) * q0w * s022 * theta) +
                q0z * (PBRT_F(2.0) * qperpz * s002 + qperpw * s012 - qperpx * s022 -
                       PBRT_F(2.0) * qperpz * s102 - qperpw * s112 + qperpx * s122 +
                       PBRT_F(2.0) * q0w * s012 * theta - PBRT_F(2.0) * q0x * s022 * theta)};

        c5[0] = (AnimDerivTerm){
            PBRT_F(0.0),
            PBRT_F(2.0) *
                (qperpy * qperpy * s000 + qperpz * qperpz * s000 -
                 qperpx * qperpy * s010 + qperpw * qperpz * s010 -
                 qperpw * qperpy * s020 - qperpx * qperpz * s020 -
                 qperpy * qperpy * s100 - qperpz * qperpz * s100 +
                 q0y * q0y * (-s000 + s100) + q0z * q0z * (-s000 + s100) +
                 qperpx * qperpy * s110 - qperpw * qperpz * s110 +
                 q0y * (q0x * (s010 - s110) + q0w * (s020 - s120)) +
                 qperpw * qperpy * s120 + qperpx * qperpz * s120 +
                 q0z * (-(q0w * s010) + q0x * s020 + q0w * s110 - q0x * s120)) *
                theta,
            PBRT_F(2.0) *
                (qperpy * qperpy * s001 + qperpz * qperpz * s001 -
                 qperpx * qperpy * s011 + qperpw * qperpz * s011 -
                 qperpw * qperpy * s021 - qperpx * qperpz * s021 -
                 qperpy * qperpy * s101 - qperpz * qperpz * s101 +
                 q0y * q0y * (-s001 + s101) + q0z * q0z * (-s001 + s101) +
                 qperpx * qperpy * s111 - qperpw * qperpz * s111 +
                 q0y * (q0x * (s011 - s111) + q0w * (s021 - s121)) +
                 qperpw * qperpy * s121 + qperpx * qperpz * s121 +
                 q0z * (-(q0w * s011) + q0x * s021 + q0w * s111 - q0x * s121)) *
                theta,
            PBRT_F(2.0) *
                (qperpy * qperpy * s002 + qperpz * qperpz * s002 -
                 qperpx * qperpy * s012 + qperpw * qperpz * s012 -
                 qperpw * qperpy * s022 - qperpx * qperpz * s022 -
                 qperpy * qperpy * s102 - qperpz * qperpz * s102 +
                 q0y * q0y * (-s002 + s102) + q0z * q0z * (-s002 + s102) +
                 qperpx * qperpy * s112 - qperpw * qperpz * s112 +
                 q0y * (q0x * (s012 - s112) + q0w * (s022 - s122)) +
                 qperpw * qperpy * s122 + qperpx * qperpz * s122 +
                 q0z * (-(q0w * s012) + q0x * s022 + q0w * s112 - q0x * s122)) *
                theta};

        c1[1] = (AnimDerivTerm){
            -t0y + t1y,
            -(qperpx * qperpy * s000) - qperpw * qperpz * s000 - s010 + q0z * q0z * s010 +
                qperpx * qperpx * s010 + qperpz * qperpz * s010 - q0y * q0z * s020 +
                qperpw * qperpx * s020 - qperpy * qperpz * s020 + qperpx * qperpy * s100 +
                qperpw * qperpz * s100 + q0w * q0z * (-s000 + s100) +
                q0x * q0x * (s010 - s110) + s110 - q0z * q0z * s110 -
                qperpx * qperpx * s110 - qperpz * qperpz * s110 +
                q0x * (q0y * (-s000 + s100) + q0w * (s020 - s120)) + q0y * q0z * s120 -
                qperpw * qperpx * s120 + qperpy * qperpz * s120,
            -(qperpx * qperpy * s001) - qperpw * qperpz * s001 - s011 + q0z * q0z * s011 +
                qperpx * qperpx * s011 + qperpz * qperpz * s011 - q0y * q0z * s021 +
                qperpw * qperpx * s021 - qperpy * qperpz * s021 + qperpx * qperpy * s101 +
                qperpw * qperpz * s101 + q0w * q0z * (-s001 + s101) +
                q0x * q0x * (s011 - s111) + s111 - q0z * q0z * s111 -
                qperpx * qperpx * s111 - qperpz * qperpz * s111 +
                q0x * (q0y * (-s001 + s101) + q0w * (s021 - s121)) + q0y * q0z * s121 -
                qperpw * qperpx * s121 + qperpy * qperpz * s121,
            -(qperpx * qperpy * s002) - qperpw * qperpz * s002 - s012 + q0z * q0z * s012 +
                qperpx * qperpx * s012 + qperpz * qperpz * s012 - q0y * q0z * s022 +
                qperpw * qperpx * s022 - qperpy * qperpz * s022 + qperpx * qperpy * s102 +
                qperpw * qperpz * s102 + q0w * q0z * (-s002 + s102) +
                q0x * q0x * (s012 - s112) + s112 - q0z * q0z * s112 -
                qperpx * qperpx * s112 - qperpz * qperpz * s112 +
                q0x * (q0y * (-s002 + s102) + q0w * (s022 - s122)) + q0y * q0z * s122 -
                qperpw * qperpx * s122 + qperpy * qperpz * s122};

        c2[1] = (AnimDerivTerm){
            PBRT_F(0.0),
            qperpx * qperpy * s000 + qperpw * qperpz * s000 + q0z * q0z * s010 -
                qperpx * qperpx * s010 - qperpz * qperpz * s010 - q0y * q0z * s020 -
                qperpw * qperpx * s020 + qperpy * qperpz * s020 - qperpx * qperpy * s100 -
                qperpw * qperpz * s100 + q0x * q0x * (s010 - s110) - q0z * q0z * s110 +
                qperpx * qperpx * s110 + qperpz * qperpz * s110 + q0y * q0z * s120 +
                qperpw * qperpx * s120 - qperpy * qperpz * s120 +
                PBRT_F(2.0) * q0z * qperpw * s000 * theta + PBRT_F(2.0) * q0y * qperpx * s000 * theta -
                PBRT_F(4.0) * q0z * qperpz * s010 * theta + PBRT_F(2.0) * q0z * qperpy * s020 * theta +
                PBRT_F(2.0) * q0y * qperpz * s020 * theta +
                q0x * (q0w * s020 + q0y * (-s000 + s100) - q0w * s120 +
                       PBRT_F(2.0) * qperpy * s000 * theta - PBRT_F(4.0) * qperpx * s010 * theta -
                       PBRT_F(2.0) * qperpw * s020 * theta) +
                q0w * (-(q0z * s000) + q0z * s100 + PBRT_F(2.0) * qperpz * s000 * theta -
                       PBRT_F(2.0) * qperpx * s020 * theta),
            qperpx * qperpy * s001 + qperpw * qperpz * s001 + q0z * q0z * s011 -
                qperpx * qperpx * s011 - qperpz * qperpz * s011 - q0y * q0z * s021 -
                qperpw * qperpx * s021 + qperpy * qperpz * s021 - qperpx * qperpy * s101 -
                qperpw * qperpz * s101 + q0x * q0x * (s011 - s111) - q0z * q0z * s111 +
                qperpx * qperpx * s111 + qperpz * qperpz * s111 + q0y * q0z * s121 +
                qperpw * qperpx * s121 - qperpy * qperpz * s121 +
                PBRT_F(2.0) * q0z * qperpw * s001 * theta + PBRT_F(2.0) * q0y * qperpx * s001 * theta -
                PBRT_F(4.0) * q0z * qperpz * s011 * theta + PBRT_F(2.0) * q0z * qperpy * s021 * theta +
                PBRT_F(2.0) * q0y * qperpz * s021 * theta +
                q0x * (q0w * s021 + q0y * (-s001 + s101) - q0w * s121 +
                       PBRT_F(2.0) * qperpy * s001 * theta - PBRT_F(4.0) * qperpx * s011 * theta -
                       PBRT_F(2.0) * qperpw * s021 * theta) +
                q0w * (-(q0z * s001) + q0z * s101 + PBRT_F(2.0) * qperpz * s001 * theta -
                       PBRT_F(2.0) * qperpx * s021 * theta),
            qperpx * qperpy * s002 + qperpw * qperpz * s002 + q0z * q0z * s012 -
                qperpx * qperpx * s012 - qperpz * qperpz * s012 - q0y * q0z * s022 -
                qperpw * qperpx * s022 + qperpy * qperpz * s022 - qperpx * qperpy * s102 -
                qperpw * qperpz * s102 + q0x * q0x * (s012 - s112) - q0z * q0z * s112 +
                qperpx * qperpx * s112 + qperpz * qperpz * s112 + q0y * q0z * s122 +
                qperpw * qperpx * s122 - qperpy * qperpz * s122 +
                PBRT_F(2.0) * q0z * qperpw * s002 * theta + PBRT_F(2.0) * q0y * qperpx * s002 * theta -
                PBRT_F(4.0) * q0z * qperpz * s012 * theta + PBRT_F(2.0) * q0z * qperpy * s022 * theta +
                PBRT_F(2.0) * q0y * qperpz * s022 * theta +
                q0x * (q0w * s022 + q0y * (-s002 + s102) - q0w * s122 +
                       PBRT_F(2.0) * qperpy * s002 * theta - PBRT_F(4.0) * qperpx * s012 * theta -
                       PBRT_F(2.0) * qperpw * s022 * theta) +
                q0w * (-(q0z * s002) + q0z * s102 + PBRT_F(2.0) * qperpz * s002 * theta -
                       PBRT_F(2.0) * qperpx * s022 * theta)};

        c3[1] = (AnimDerivTerm){
            PBRT_F(0.0),
            PBRT_F(2.0) *
                (-(q0x * qperpy * s000) - q0w * qperpz * s000 + PBRT_F(2.0) * q0x * qperpx * s010 +
                 q0x * qperpw * s020 + q0w * qperpx * s020 + q0x * qperpy * s100 +
                 q0w * qperpz * s100 - PBRT_F(2.0) * q0x * qperpx * s110 - q0x * qperpw * s120 -
                 q0w * qperpx * s120 +
                 q0z * (PBRT_F(2.0) * qperpz * s010 - qperpy * s020 + qperpw * (-s000 + s100) -
                        PBRT_F(2.0) * qperpz * s110 + qperpy * s120) +
                 q0y *
                     (-(qperpx * s000) - qperpz * s020 + qperpx * s100 + qperpz * s120)) *
                theta,
            PBRT_F(2.0) *
                (-(q0x * qperpy * s001) - q0w * qperpz * s001 + PBRT_F(2.0) * q0x * qperpx * s011 +
                 q0x * qperpw * s021 + q0w * qperpx * s021 + q0x * qperpy * s101 +
                 q0w * qperpz * s101 - PBRT_F(2.0) * q0x * qperpx * s111 - q0x * qperpw * s121 -
                 q0w * qperpx * s121 +
                 q0z * (PBRT_F(2.0) * qperpz * s011 - qperpy * s021 + qperpw * (-s001 + s101) -
                        PBRT_F(2.0) * qperpz * s111 + qperpy * s121) +
                 q0y *
                     (-(qperpx * s001) - qperpz * s021 + qperpx * s101 + qperpz * s121)) *
                theta,
            PBRT_F(2.0) *
                (-(q0x * qperpy * s002) - q0w * qperpz * s002 + PBRT_F(2.0) * q0x * qperpx * s012 +
                 q0x * qperpw * s022 + q0w * qperpx * s022 + q0x * qperpy * s102 +
                 q0w * qperpz * s102 - PBRT_F(2.0) * q0x * qperpx * s112 - q0x * qperpw * s122 -
                 q0w * qperpx * s122 +
                 q0z * (PBRT_F(2.0) * qperpz * s012 - qperpy * s022 + qperpw * (-s002 + s102) -
                        PBRT_F(2.0) * qperpz * s112 + qperpy * s122) +
                 q0y *
                     (-(qperpx * s002) - qperpz * s022 + qperpx * s102 + qperpz * s122)) *
                theta};

        c4[1] = (AnimDerivTerm){
            PBRT_F(0.0),
            -(q0x * qperpy * s000) - q0w * qperpz * s000 + PBRT_F(2.0) * q0x * qperpx * s010 +
                q0x * qperpw * s020 + q0w * qperpx * s020 + q0x * qperpy * s100 +
                q0w * qperpz * s100 - PBRT_F(2.0) * q0x * qperpx * s110 - q0x * qperpw * s120 -
                q0w * qperpx * s120 + PBRT_F(2.0) * qperpx * qperpy * s000 * theta +
                PBRT_F(2.0) * qperpw * qperpz * s000 * theta + PBRT_F(2.0) * q0x * q0x * s010 * theta +
                PBRT_F(2.0) * q0z * q0z * s010 * theta - PBRT_F(2.0) * qperpx * qperpx * s010 * theta -
                PBRT_F(2.0) * qperpz * qperpz * s010 * theta + PBRT_F(2.0) * q0w * q0x * s020 * theta -
                PBRT_F(2.0) * qperpw * qperpx * s020 * theta + PBRT_F(2.0) * qperpy * qperpz * s020 * theta +
                q0y * (-(qperpx * s000) - qperpz * s020 + qperpx * s100 + qperpz * s120 -
                       PBRT_F(2.0) * q0x * s000 * theta) +
                q0z * (PBRT_F(2.0) * qperpz * s010 - qperpy * s020 + qperpw * (-s000 + s100) -
                       PBRT_F(2.0) * qperpz * s110 + qperpy * s120 - PBRT_F(2.0) * q0w * s000 * theta -
                       PBRT_F(2.0) * q0y * s020 * theta),
            -(q0x * qperpy * s001) - q0w * qperpz * s001 + PBRT_F(2.0) * q0x * qperpx * s011 +
                q0x * qperpw * s021 + q0w * qperpx * s021 + q0x * qperpy * s101 +
                q0w * qperpz * s101 - PBRT_F(2.0) * q0x * qperpx * s111 - q0x * qperpw * s121 -
                q0w * qperpx * s121 + PBRT_F(2.0) * qperpx * qperpy * s001 * theta +
                PBRT_F(2.0) * qperpw * qperpz * s001 * theta + PBRT_F(2.0) * q0x * q0x * s011 * theta +
                PBRT_F(2.0) * q0z * q0z * s011 * theta - PBRT_F(2.0) * qperpx * qperpx * s011 * theta -
                PBRT_F(2.0) * qperpz * qperpz * s011 * theta + PBRT_F(2.0) * q0w * q0x * s021 * theta -
                PBRT_F(2.0) * qperpw * qperpx * s021 * theta + PBRT_F(2.0) * qperpy * qperpz * s021 * theta +
                q0y * (-(qperpx * s001) - qperpz * s021 + qperpx * s101 + qperpz * s121 -
                       PBRT_F(2.0) * q0x * s001 * theta) +
                q0z * (PBRT_F(2.0) * qperpz * s011 - qperpy * s021 + qperpw * (-s001 + s101) -
                       PBRT_F(2.0) * qperpz * s111 + qperpy * s121 - PBRT_F(2.0) * q0w * s001 * theta -
                       PBRT_F(2.0) * q0y * s021 * theta),
            -(q0x * qperpy * s002) - q0w * qperpz * s002 + PBRT_F(2.0) * q0x * qperpx * s012 +
                q0x * qperpw * s022 + q0w * qperpx * s022 + q0x * qperpy * s102 +
                q0w * qperpz * s102 - PBRT_F(2.0) * q0x * qperpx * s112 - q0x * qperpw * s122 -
                q0w * qperpx * s122 + PBRT_F(2.0) * qperpx * qperpy * s002 * theta +
                PBRT_F(2.0) * qperpw * qperpz * s002 * theta + PBRT_F(2.0) * q0x * q0x * s012 * theta +
                PBRT_F(2.0) * q0z * q0z * s012 * theta - PBRT_F(2.0) * qperpx * qperpx * s012 * theta -
                PBRT_F(2.0) * qperpz * qperpz * s012 * theta + PBRT_F(2.0) * q0w * q0x * s022 * theta -
                PBRT_F(2.0) * qperpw * qperpx * s022 * theta + PBRT_F(2.0) * qperpy * qperpz * s022 * theta +
                q0y * (-(qperpx * s002) - qperpz * s022 + qperpx * s102 + qperpz * s122 -
                       PBRT_F(2.0) * q0x * s002 * theta) +
                q0z * (PBRT_F(2.0) * qperpz * s012 - qperpy * s022 + qperpw * (-s002 + s102) -
                       PBRT_F(2.0) * qperpz * s112 + qperpy * s122 - PBRT_F(2.0) * q0w * s002 * theta -
                       PBRT_F(2.0) * q0y * s022 * theta)};

        c5[1] = (AnimDerivTerm){
            PBRT_F(0.0),
            -PBRT_F(2.0) *
                (qperpx * qperpy * s000 + qperpw * qperpz * s000 + q0z * q0z * s010 -
                 qperpx * qperpx * s010 - qperpz * qperpz * s010 - q0y * q0z * s020 -
                 qperpw * qperpx * s020 + qperpy * qperpz * s020 -
                 qperpx * qperpy * s100 - qperpw * qperpz * s100 +
                 q0w * q0z * (-s000 + s100) + q0x * q0x * (s010 - s110) -
                 q0z * q0z * s110 + qperpx * qperpx * s110 + qperpz * qperpz * s110 +
                 q0x * (q0y * (-s000 + s100) + q0w * (s020 - s120)) + q0y * q0z * s120 +
                 qperpw * qperpx * s120 - qperpy * qperpz * s120) *
                theta,
            -PBRT_F(2.0) *
                (qperpx * qperpy * s001 + qperpw * qperpz * s001 + q0z * q0z * s011 -
                 qperpx * qperpx * s011 - qperpz * qperpz * s011 - q0y * q0z * s021 -
                 qperpw * qperpx * s021 + qperpy * qperpz * s021 -
                 qperpx * qperpy * s101 - qperpw * qperpz * s101 +
                 q0w * q0z * (-s001 + s101) + q0x * q0x * (s011 - s111) -
                 q0z * q0z * s111 + qperpx * qperpx * s111 + qperpz * qperpz * s111 +
                 q0x * (q0y * (-s001 + s101) + q0w * (s021 - s121)) + q0y * q0z * s121 +
                 qperpw * qperpx * s121 - qperpy * qperpz * s121) *
                theta,
            -PBRT_F(2.0) *
                (qperpx * qperpy * s002 + qperpw * qperpz * s002 + q0z * q0z * s012 -
                 qperpx * qperpx * s012 - qperpz * qperpz * s012 - q0y * q0z * s022 -
                 qperpw * qperpx * s022 + qperpy * qperpz * s022 -
                 qperpx * qperpy * s102 - qperpw * qperpz * s102 +
                 q0w * q0z * (-s002 + s102) + q0x * q0x * (s012 - s112) -
                 q0z * q0z * s112 + qperpx * qperpx * s112 + qperpz * qperpz * s112 +
                 q0x * (q0y * (-s002 + s102) + q0w * (s022 - s122)) + q0y * q0z * s122 +
                 qperpw * qperpx * s122 - qperpy * qperpz * s122) *
                theta};

        c1[2] = (AnimDerivTerm){
            -t0z + t1z,
            (qperpw * qperpy * s000 - qperpx * qperpz * s000 - q0y * q0z * s010 -
             qperpw * qperpx * s010 - qperpy * qperpz * s010 - s020 + q0y * q0y * s020 +
             qperpx * qperpx * s020 + qperpy * qperpy * s020 - qperpw * qperpy * s100 +
             qperpx * qperpz * s100 + q0x * q0z * (-s000 + s100) + q0y * q0z * s110 +
             qperpw * qperpx * s110 + qperpy * qperpz * s110 +
             q0w * (q0y * (s000 - s100) + q0x * (-s010 + s110)) +
             q0x * q0x * (s020 - s120) + s120 - q0y * q0y * s120 -
             qperpx * qperpx * s120 - qperpy * qperpy * s120),
            (qperpw * qperpy * s001 - qperpx * qperpz * s001 - q0y * q0z * s011 -
             qperpw * qperpx * s011 - qperpy * qperpz * s011 - s021 + q0y * q0y * s021 +
             qperpx * qperpx * s021 + qperpy * qperpy * s021 - qperpw * qperpy * s101 +
             qperpx * qperpz * s101 + q0x * q0z * (-s001 + s101) + q0y * q0z * s111 +
             qperpw * qperpx * s111 + qperpy * qperpz * s111 +
             q0w * (q0y * (s001 - s101) + q0x * (-s011 + s111)) +
             q0x * q0x * (s021 - s121) + s121 - q0y * q0y * s121 -
             qperpx * qperpx * s121 - qperpy * qperpy * s121),
            (qperpw * qperpy * s002 - qperpx * qperpz * s002 - q0y * q0z * s012 -
             qperpw * qperpx * s012 - qperpy * qperpz * s012 - s022 + q0y * q0y * s022 +
             qperpx * qperpx * s022 + qperpy * qperpy * s022 - qperpw * qperpy * s102 +
             qperpx * qperpz * s102 + q0x * q0z * (-s002 + s102) + q0y * q0z * s112 +
             qperpw * qperpx * s112 + qperpy * qperpz * s112 +
             q0w * (q0y * (s002 - s102) + q0x * (-s012 + s112)) +
             q0x * q0x * (s022 - s122) + s122 - q0y * q0y * s122 -
             qperpx * qperpx * s122 - qperpy * qperpy * s122)};

        c2[2] = (AnimDerivTerm){
            PBRT_F(0.0),
            (q0w * q0y * s000 - q0x * q0z * s000 - qperpw * qperpy * s000 +
             qperpx * qperpz * s000 - q0w * q0x * s010 - q0y * q0z * s010 +
             qperpw * qperpx * s010 + qperpy * qperpz * s010 + q0x * q0x * s020 +
             q0y * q0y * s020 - qperpx * qperpx * s020 - qperpy * qperpy * s020 -
             q0w * q0y * s100 + q0x * q0z * s100 + qperpw * qperpy * s100 -
             qperpx * qperpz * s100 + q0w * q0x * s110 + q0y * q0z * s110 -
             qperpw * qperpx * s110 - qperpy * qperpz * s110 - q0x * q0x * s120 -
             q0y * q0y * s120 + qperpx * qperpx * s120 + qperpy * qperpy * s120 -
             PBRT_F(2.0) * q0y * qperpw * s000 * theta + PBRT_F(2.0) * q0z * qperpx * s000 * theta -
             PBRT_F(2.0) * q0w * qperpy * s000 * theta + PBRT_F(2.0) * q0x * qperpz * s000 * theta +
             PBRT_F(2.0) * q0x * qperpw * s010 * theta + PBRT_F(2.0) * q0w * qperpx * s010 * theta +
             PBRT_F(2.0) * q0z * qperpy * s010 * theta + PBRT_F(2.0) * q0y * qperpz * s010 * theta -
             PBRT_F(4.0) * q0x * qperpx * s020 * theta - PBRT_F(4.0) * q0y * qperpy * s020 * theta),
            (q0w * q0y * s001 - q0x * q0z * s001 - qperpw * qperpy * s001 +
             qperpx * qperpz * s001 - q0w * q0x * s011 - q0y * q0z * s011 +
             qperpw * qperpx * s011 + qperpy * qperpz * s011 + q0x * q0x * s021 +
             q0y * q0y * s021 - qperpx * qperpx * s021 - qperpy * qperpy * s021 -
             q0w * q0y * s101 + q0x * q0z * s101 + qperpw * qperpy * s101 -
             qperpx * qperpz * s101 + q0w * q0x * s111 + q0y * q0z * s111 -
             qperpw * qperpx * s111 - qperpy * qperpz * s111 - q0x * q0x * s121 -
             q0y * q0y * s121 + qperpx * qperpx * s121 + qperpy * qperpy * s121 -
             PBRT_F(2.0) * q0y * qperpw * s001 * theta + PBRT_F(2.0) * q0z * qperpx * s001 * theta -
             PBRT_F(2.0) * q0w * qperpy * s001 * theta + PBRT_F(2.0) * q0x * qperpz * s001 * theta +
             PBRT_F(2.0) * q0x * qperpw * s011 * theta + PBRT_F(2.0) * q0w * qperpx * s011 * theta +
             PBRT_F(2.0) * q0z * qperpy * s011 * theta + PBRT_F(2.0) * q0y * qperpz * s011 * theta -
             PBRT_F(4.0) * q0x * qperpx * s021 * theta - PBRT_F(4.0) * q0y * qperpy * s021 * theta),
            (q0w * q0y * s002 - q0x * q0z * s002 - qperpw * qperpy * s002 +
             qperpx * qperpz * s002 - q0w * q0x * s012 - q0y * q0z * s012 +
             qperpw * qperpx * s012 + qperpy * qperpz * s012 + q0x * q0x * s022 +
             q0y * q0y * s022 - qperpx * qperpx * s022 - qperpy * qperpy * s022 -
             q0w * q0y * s102 + q0x * q0z * s102 + qperpw * qperpy * s102 -
             qperpx * qperpz * s102 + q0w * q0x * s112 + q0y * q0z * s112 -
             qperpw * qperpx * s112 - qperpy * qperpz * s112 - q0x * q0x * s122 -
             q0y * q0y * s122 + qperpx * qperpx * s122 + qperpy * qperpy * s122 -
             PBRT_F(2.0) * q0y * qperpw * s002 * theta + PBRT_F(2.0) * q0z * qperpx * s002 * theta -
             PBRT_F(2.0) * q0w * qperpy * s002 * theta + PBRT_F(2.0) * q0x * qperpz * s002 * theta +
             PBRT_F(2.0) * q0x * qperpw * s012 * theta + PBRT_F(2.0) * q0w * qperpx * s012 * theta +
             PBRT_F(2.0) * q0z * qperpy * s012 * theta + PBRT_F(2.0) * q0y * qperpz * s012 * theta -
             PBRT_F(4.0) * q0x * qperpx * s022 * theta - PBRT_F(4.0) * q0y * qperpy * s022 * theta)};

        c3[2] = (AnimDerivTerm){
            PBRT_F(0.0),
            -PBRT_F(2.0) *
                (-(q0w * qperpy * s000) + q0x * qperpz * s000 + q0x * qperpw * s010 +
                 q0w * qperpx * s010 - PBRT_F(2.0) * q0x * qperpx * s020 + q0w * qperpy * s100 -
                 q0x * qperpz * s100 - q0x * qperpw * s110 - q0w * qperpx * s110 +
                 q0z * (qperpx * s000 + qperpy * s010 - qperpx * s100 - qperpy * s110) +
                 PBRT_F(2.0) * q0x * qperpx * s120 +
                 q0y * (qperpz * s010 - PBRT_F(2.0) * qperpy * s020 + qperpw * (-s000 + s100) -
                        qperpz * s110 + PBRT_F(2.0) * qperpy * s120)) *
                theta,
            -PBRT_F(2.0) *
                (-(q0w * qperpy * s001) + q0x * qperpz * s001 + q0x * qperpw * s011 +
                 q0w * qperpx * s011 - PBRT_F(2.0) * q0x * qperpx * s021 + q0w * qperpy * s101 -
                 q0x * qperpz * s101 - q0x * qperpw * s111 - q0w * qperpx * s111 +
                 q0z * (qperpx * s001 + qperpy * s011 - qperpx * s101 - qperpy * s111) +
                 PBRT_F(2.0) * q0x * qperpx * s121 +
                 q0y * (qperpz * s011 - PBRT_F(2.0) * qperpy * s021 + qperpw * (-s001 + s101) -
                        qperpz * s111 + PBRT_F(2.0) * qperpy * s121)) *
                theta,
            -PBRT_F(2.0) *
                (-(q0w * qperpy * s002) + q0x * qperpz * s002 + q0x * qperpw * s012 +
                 q0w * qperpx * s012 - PBRT_F(2.0) * q0x * qperpx * s022 + q0w * qperpy * s102 -
                 q0x * qperpz * s102 - q0x * qperpw * s112 - q0w * qperpx * s112 +
                 q0z * (qperpx * s002 + qperpy * s012 - qperpx * s102 - qperpy * s112) +
                 PBRT_F(2.0) * q0x * qperpx * s122 +
                 q0y * (qperpz * s012 - PBRT_F(2.0) * qperpy * s022 + qperpw * (-s002 + s102) -
                        qperpz * s112 + PBRT_F(2.0) * qperpy * s122)) *
                theta};

        c4[2] = (AnimDerivTerm){
            PBRT_F(0.0),
            q0w * qperpy * s000 - q0x * qperpz * s000 - q0x * qperpw * s010 -
                q0w * qperpx * s010 + PBRT_F(2.0) * q0x * qperpx * s020 - q0w * qperpy * s100 +
                q0x * qperpz * s100 + q0x * qperpw * s110 + q0w * qperpx * s110 -
                PBRT_F(2.0) * q0x * qperpx * s120 - PBRT_F(2.0) * qperpw * qperpy * s000 * theta +
                PBRT_F(2.0) * qperpx * qperpz * s000 * theta - PBRT_F(2.0) * q0w * q0x * s010 * theta +
                PBRT_F(2.0) * qperpw * qperpx * s010 * theta + PBRT_F(2.0) * qperpy * qperpz * s010 * theta +
                PBRT_F(2.0) * q0x * q0x * s020 * theta + PBRT_F(2.0) * q0y * q0y * s020 * theta -
                PBRT_F(2.0) * qperpx * qperpx * s020 * theta - PBRT_F(2.0) * qperpy * qperpy * s020 * theta +
                q0z * (-(qperpx * s000) - qperpy * s010 + qperpx * s100 + qperpy * s110 -
                       PBRT_F(2.0) * q0x * s000 * theta) +
                q0y * (-(qperpz * s010) + PBRT_F(2.0) * qperpy * s020 + qperpw * (s000 - s100) +
                       qperpz * s110 - PBRT_F(2.0) * qperpy * s120 + PBRT_F(2.0) * q0w * s000 * theta -
                       PBRT_F(2.0) * q0z * s010 * theta),
            q0w * qperpy * s001 - q0x * qperpz * s001 - q0x * qperpw * s011 -
                q0w * qperpx * s011 + PBRT_F(2.0) * q0x * qperpx * s021 - q0w * qperpy * s101 +
                q0x * qperpz * s101 + q0x * qperpw * s111 + q0w * qperpx * s111 -
                PBRT_F(2.0) * q0x * qperpx * s121 - PBRT_F(2.0) * qperpw * qperpy * s001 * theta +
                PBRT_F(2.0) * qperpx * qperpz * s001 * theta - PBRT_F(2.0) * q0w * q0x * s011 * theta +
                PBRT_F(2.0) * qperpw * qperpx * s011 * theta + PBRT_F(2.0) * qperpy * qperpz * s011 * theta +
                PBRT_F(2.0) * q0x * q0x * s021 * theta + PBRT_F(2.0) * q0y * q0y * s021 * theta -
                PBRT_F(2.0) * qperpx * qperpx * s021 * theta - PBRT_F(2.0) * qperpy * qperpy * s021 * theta +
                q0z * (-(qperpx * s001) - qperpy * s011 + qperpx * s101 + qperpy * s111 -
                       PBRT_F(2.0) * q0x * s001 * theta) +
                q0y * (-(qperpz * s011) + PBRT_F(2.0) * qperpy * s021 + qperpw * (s001 - s101) +
                       qperpz * s111 - PBRT_F(2.0) * qperpy * s121 + PBRT_F(2.0) * q0w * s001 * theta -
                       PBRT_F(2.0) * q0z * s011 * theta),
            q0w * qperpy * s002 - q0x * qperpz * s002 - q0x * qperpw * s012 -
                q0w * qperpx * s012 + PBRT_F(2.0) * q0x * qperpx * s022 - q0w * qperpy * s102 +
                q0x * qperpz * s102 + q0x * qperpw * s112 + q0w * qperpx * s112 -
                PBRT_F(2.0) * q0x * qperpx * s122 - PBRT_F(2.0) * qperpw * qperpy * s002 * theta +
                PBRT_F(2.0) * qperpx * qperpz * s002 * theta - PBRT_F(2.0) * q0w * q0x * s012 * theta +
                PBRT_F(2.0) * qperpw * qperpx * s012 * theta + PBRT_F(2.0) * qperpy * qperpz * s012 * theta +
                PBRT_F(2.0) * q0x * q0x * s022 * theta + PBRT_F(2.0) * q0y * q0y * s022 * theta -
                PBRT_F(2.0) * qperpx * qperpx * s022 * theta - PBRT_F(2.0) * qperpy * qperpy * s022 * theta +
                q0z * (-(qperpx * s002) - qperpy * s012 + qperpx * s102 + qperpy * s112 -
                       PBRT_F(2.0) * q0x * s002 * theta) +
                q0y * (-(qperpz * s012) + PBRT_F(2.0) * qperpy * s022 + qperpw * (s002 - s102) +
                       qperpz * s112 - PBRT_F(2.0) * qperpy * s122 + PBRT_F(2.0) * q0w * s002 * theta -
                       PBRT_F(2.0) * q0z * s012 * theta)};

        c5[2] = (AnimDerivTerm){
            PBRT_F(0.0),
            PBRT_F(2.0) *
                (qperpw * qperpy * s000 - qperpx * qperpz * s000 + q0y * q0z * s010 -
                 qperpw * qperpx * s010 - qperpy * qperpz * s010 - q0y * q0y * s020 +
                 qperpx * qperpx * s020 + qperpy * qperpy * s020 +
                 q0x * q0z * (s000 - s100) - qperpw * qperpy * s100 +
                 qperpx * qperpz * s100 +
                 q0w * (q0y * (-s000 + s100) + q0x * (s010 - s110)) - q0y * q0z * s110 +
                 qperpw * qperpx * s110 + qperpy * qperpz * s110 + q0y * q0y * s120 -
                 qperpx * qperpx * s120 - qperpy * qperpy * s120 +
                 q0x * q0x * (-s020 + s120)) *
                theta,
            PBRT_F(2.0) *
                (qperpw * qperpy * s001 - qperpx * qperpz * s001 + q0y * q0z * s011 -
                 qperpw * qperpx * s011 - qperpy * qperpz * s011 - q0y * q0y * s021 +
                 qperpx * qperpx * s021 + qperpy * qperpy * s021 +
                 q0x * q0z * (s001 - s101) - qperpw * qperpy * s101 +
                 qperpx * qperpz * s101 +
                 q0w * (q0y * (-s001 + s101) + q0x * (s011 - s111)) - q0y * q0z * s111 +
                 qperpw * qperpx * s111 + qperpy * qperpz * s111 + q0y * q0y * s121 -
                 qperpx * qperpx * s121 - qperpy * qperpy * s121 +
                 q0x * q0x * (-s021 + s121)) *
                theta,
            PBRT_F(2.0) *
                (qperpw * qperpy * s002 - qperpx * qperpz * s002 + q0y * q0z * s012 -
                 qperpw * qperpx * s012 - qperpy * qperpz * s012 - q0y * q0y * s022 +
                 qperpx * qperpx * s022 + qperpy * qperpy * s022 +
                 q0x * q0z * (s002 - s102) - qperpw * qperpy * s102 +
                 qperpx * qperpz * s102 +
                 q0w * (q0y * (-s002 + s102) + q0x * (s012 - s112)) - q0y * q0z * s112 +
                 qperpw * qperpx * s112 + qperpy * qperpz * s112 + q0y * q0y * s122 -
                 qperpx * qperpx * s122 - qperpy * qperpy * s122 +
                 q0x * q0x * (-s022 + s122)) *
                theta};

    Bounds3f out = bounds3f_empty();
    for (i32 corner = 0; corner < 8; ++corner) {
        Vec3f p = bounds3f_corner(b, corner);
        out = bounds3f_union_pt(out, xf_point(&at->start_xf, p));
        out = bounds3f_union_pt(out, xf_point(&at->end_xf, p));
        for (i32 c = 0; c < 3; ++c) {
            Float zeros[8];
            i32 n_zeros = 0;
            anim_find_zeros(anim_deriv_eval(c1[c], p), anim_deriv_eval(c2[c], p),
                            anim_deriv_eval(c3[c], p), anim_deriv_eval(c4[c], p),
                            anim_deriv_eval(c5[c], p), theta, aiv_pair(PBRT_F(0.0), PBRT_F(1.0)),
                            zeros, &n_zeros, 8);
            for (i32 i = 0; i < n_zeros; ++i) {
                Float t = cf_lerp(zeros[i], at->start_time, at->end_time);
                out = bounds3f_union_pt(out, pbrt_anim_xf_point(at, p, t));
            }
        }
    }
    return out;
}

/* ============================================================================
 * 2. Pixel Filters & FilterSampler
 * ============================================================================ */

static Float gaussian_1d(Float x, Float sigma, Float edge) {
    return PBRT_F(1.0) / cf_sqrt(PBRT_F(2.0) * PBRT_PI * sigma * sigma) *
           pbrt_fast_exp(-(x * x) / (PBRT_F(2.0) * sigma * sigma)) - edge;
}

static Float gaussian_integral_1d(Float x0, Float x1, Float sigma) {
    Float denom = PBRT_SQRT2 * sigma;
    return PBRT_F(0.5) * (cf_erf(x1 / denom) - cf_erf(x0 / denom));
}

static Float mitchell_1d(Float x, Float B, Float C) {
    x = cf_fabs(x);
    if (x <= PBRT_F(1.0)) {
        return ((PBRT_F(12.0) - PBRT_F(9.0) * B - PBRT_F(6.0) * C) * x * x * x +
                (-PBRT_F(18.0) + PBRT_F(12.0) * B + PBRT_F(6.0) * C) * x * x +
                (PBRT_F(6.0) - PBRT_F(2.0) * B)) * (PBRT_F(1.0) / PBRT_F(6.0));
    }
    if (x <= PBRT_F(2.0)) {
        return ((-B - PBRT_F(6.0) * C) * x * x * x +
                (PBRT_F(6.0) * B + PBRT_F(30.0) * C) * x * x +
                (-PBRT_F(12.0) * B - PBRT_F(48.0) * C) * x +
                (PBRT_F(8.0) * B + PBRT_F(24.0) * C)) * (PBRT_F(1.0) / PBRT_F(6.0));
    }
    return PBRT_F(0.0);
}

static Float sinc(Float x) {
    Float px = PBRT_PI * x;
    return PBRT_F(1.0) - px * px == PBRT_F(1.0) ? PBRT_F(1.0) : cf_sin(px) / px;
}

static Float lanczos_sinc_1d(Float x, Float radius, Float tau) {
    return cf_fabs(x) > radius ? PBRT_F(0.0) : sinc(x) * sinc(x / tau);
}

static Float sample_tent_1d(Float u, Float r) {
    if (u < PBRT_F(0.5)) {
        Float u2 = PBRT_F(2.0) * u;
        return -r + r * pbrt_sample_linear(u2, PBRT_F(0.0), PBRT_F(1.0));
    }
    Float u2 = PBRT_F(2.0) * (u - PBRT_F(0.5));
    return r * pbrt_sample_linear(u2, PBRT_F(1.0), PBRT_F(0.0));
}

static void filter_build_sampler(PbrtFilter *f) {
    f->has_sampler = false;
    /* Match v4's int(32 * radius). Reject unrepresentable dimensions rather
     * than downsampling a valid kernel. The 2D CDF stores two floats per
     * cell plus row headers and an optional 129-entry u16 guide per row. */
    Float width = PBRT_F(32.0) * f->radius.x, height = PBRT_F(32.0) * f->radius.y;
    if (!(width < PBRT_F(0x1p31) && height < PBRT_F(0x1p31))) return;
    i32 nx = (i32)cf_max(1, width), ny = (i32)cf_max(1, height);
    usize pitch = sizeof(PiecewiseConstant1D) + (2 * (usize)nx + 1) * sizeof(Float) + 129 * sizeof(u16);
    if ((usize)ny > 0x7fffffffffffffffULL / pitch) return;
    Bounds2f dom = { vec2(-f->radius.x, -f->radius.y), vec2(f->radius.x, f->radius.y) };

    Float *vals = (Float *)sys_alloc((usize)nx * (usize)ny * sizeof(Float));
    if (!vals) return;

    for (i32 y = 0; y < ny; ++y) {
        /* v4 computes the midpoint ratios in float, then lerps in Float. */
        Float ty = (y + 0.5f) / ny;
        Float py = (1 - ty) * dom.pmin.y + ty * dom.pmax.y;
        for (i32 x = 0; x < nx; ++x) {
            Float tx = (x + 0.5f) / nx;
            Vec2f p = vec2((1 - tx) * dom.pmin.x + tx * dom.pmax.x, py);
            vals[(usize)y * (usize)nx + (usize)x] = pbrt_filter_eval(f, p);
        }
    }

    f->sampler.domain = dom;
    f->sampler.nx = nx;
    f->sampler.ny = ny;
    f->sampler.f = vals;
    pbrt_pc2d_init(&f->sampler.dist, vals, nx, ny, dom);
    f->has_sampler = true;
}

void pbrt_filter_init_box(PbrtFilter *f, Vec2f radius) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_BOX;
    f->radius = radius;
    f->integral = PBRT_F(4.0) * radius.x * radius.y;
    f->has_sampler = false;
}

void pbrt_filter_init_triangle(PbrtFilter *f, Vec2f radius) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_TRIANGLE;
    f->radius = radius;
    f->integral = radius.x * radius.x * radius.y * radius.y;
    f->has_sampler = false;
}

void pbrt_filter_init_gaussian(PbrtFilter *f, Vec2f radius, Float sigma) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_GAUSSIAN;
    f->radius = radius;
    f->sigma = sigma > PBRT_F(0.0) ? sigma : PBRT_F(0.5);
    f->exp_x = gaussian_1d(radius.x, f->sigma, PBRT_F(0.0));
    f->exp_y = gaussian_1d(radius.y, f->sigma, PBRT_F(0.0));
    Float ix = gaussian_integral_1d(-radius.x, radius.x, f->sigma) - PBRT_F(2.0) * radius.x * f->exp_x;
    Float iy = gaussian_integral_1d(-radius.y, radius.y, f->sigma) - PBRT_F(2.0) * radius.y * f->exp_y;
    f->integral = ix * iy;
    filter_build_sampler(f);
}

void pbrt_filter_init_mitchell(PbrtFilter *f, Vec2f radius, Float b, Float c) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_MITCHELL;
    f->radius = radius;
    f->b = b;
    f->c = c;
    f->integral = PBRT_F(0.25) * radius.x * radius.y;
    filter_build_sampler(f);
}

void pbrt_filter_init_lanczos(PbrtFilter *f, Vec2f radius, Float tau) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_LANCZOS_SINC;
    f->radius = radius;
    f->tau = tau > PBRT_F(0.0) ? tau : PBRT_F(3.0);

    /* LanczosSincFilter::Integral. Sequence draws explicitly left-to-right
     * (x then y) so behavior is independent of host compiler. */
    PbrtRNG rng = pbrt_rng_default();
    Float sum = PBRT_F(0.0);
    for (i32 y = 0; y < 64; ++y) {
        for (i32 x = 0; x < 64; ++x) {
            Float ux = ((Float)x + pbrt_rng_float(&rng)) / PBRT_F(64.0);
            Float uy = ((Float)y + pbrt_rng_float(&rng)) / PBRT_F(64.0);
            Vec2f p = vec2(cf_lerp(ux, -radius.x, radius.x),
                           cf_lerp(uy, -radius.y, radius.y));
            sum += pbrt_filter_eval(f, p);
        }
    }
    f->integral = sum / PBRT_F(4096.0) * (PBRT_F(2.0) * radius.x * PBRT_F(2.0) * radius.y);
    filter_build_sampler(f);
}

void pbrt_filter_clone(PbrtFilter *dst, const PbrtFilter *src) {
    if (!dst || !src) return;
    switch (src->kind) {
    case PBRT_FILTER_BOX:
        pbrt_filter_init_box(dst, src->radius);
        break;
    case PBRT_FILTER_TRIANGLE:
        pbrt_filter_init_triangle(dst, src->radius);
        break;
    case PBRT_FILTER_GAUSSIAN:
        pbrt_filter_init_gaussian(dst, src->radius, src->sigma);
        break;
    case PBRT_FILTER_MITCHELL:
        pbrt_filter_init_mitchell(dst, src->radius, src->b, src->c);
        break;
    case PBRT_FILTER_LANCZOS_SINC:
        pbrt_filter_init_lanczos(dst, src->radius, src->tau);
        break;
    }
}

void pbrt_filter_destroy(PbrtFilter *f) {
    if (!f) return;
    if (f->has_sampler) {
        pbrt_pc2d_destroy(&f->sampler.dist);
        sys_free(f->sampler.f);
    }
    memset(f, 0, sizeof(*f));
}

Float pbrt_filter_eval(const PbrtFilter *f, Vec2f p) {
    switch (f->kind) {
    case PBRT_FILTER_BOX:
        return (cf_fabs(p.x) <= f->radius.x && cf_fabs(p.y) <= f->radius.y) ? PBRT_F(1.0) : PBRT_F(0.0);
    case PBRT_FILTER_TRIANGLE:
        return cf_max(PBRT_F(0.0), f->radius.x - cf_fabs(p.x)) *
               cf_max(PBRT_F(0.0), f->radius.y - cf_fabs(p.y));
    case PBRT_FILTER_GAUSSIAN:
        return cf_max(PBRT_F(0.0), gaussian_1d(p.x, f->sigma, f->exp_x)) *
               cf_max(PBRT_F(0.0), gaussian_1d(p.y, f->sigma, f->exp_y));
    case PBRT_FILTER_MITCHELL:
        return mitchell_1d(PBRT_F(2.0) * p.x / f->radius.x, f->b, f->c) *
               mitchell_1d(PBRT_F(2.0) * p.y / f->radius.y, f->b, f->c);
    case PBRT_FILTER_LANCZOS_SINC:
        return lanczos_sinc_1d(p.x, f->radius.x, f->tau) *
               lanczos_sinc_1d(p.y, f->radius.y, f->tau);
    }
    return PBRT_F(0.0);
}

Float pbrt_filter_integral(const PbrtFilter *f) {
    return f ? f->integral : PBRT_F(1.0);
}

PbrtFilterSample pbrt_filter_sample(const PbrtFilter *f, Vec2f u) {
    if (!f) return (PbrtFilterSample){ vec2(PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(1.0) };
    if (f->kind == PBRT_FILTER_BOX) {
        return (PbrtFilterSample){
            vec2(cf_lerp(u.x, -f->radius.x, f->radius.x),
                 cf_lerp(u.y, -f->radius.y, f->radius.y)),
            PBRT_F(1.0)
        };
    }
    if (f->kind == PBRT_FILTER_TRIANGLE) {
        return (PbrtFilterSample){
            vec2(sample_tent_1d(u.x, f->radius.x), sample_tent_1d(u.y, f->radius.y)),
            PBRT_F(1.0)
        };
    }
    if (f->has_sampler) {
        Float pdf = PBRT_F(0.0);
        Point2i pi = { 0, 0 };
        Vec2f p = pbrt_pc2d_sample(&f->sampler.dist, u, &pdf, &pi);
        Float fval = f->sampler.f[(usize)pi.y * (usize)f->sampler.nx + (usize)pi.x];
        Float w = (pdf > PBRT_F(0.0)) ? (fval / pdf) : PBRT_F(0.0);
        return (PbrtFilterSample){ p, w };
    }
    return (PbrtFilterSample){ vec2(PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(1.0) };
}

/* ============================================================================
 * 3. Film (RGBFilm, GBufferFilm, SpectralFilm + Multi-Channel EXR Writer)
 * ============================================================================ */

PbrtVisibleSurface pbrt_visible_surface_from_si(const SurfaceInteraction *si,
                                                SampledSpectrum albedo) {
    PbrtVisibleSurface vs = { 0 };
    if (!si) return vs;
    vs.set = true;
    vs.p = si->p;
    vs.n = v3_face_forward(si->n, si->wo);
    vs.ns = v3_face_forward(si->shading.n, si->wo);
    vs.dpdx = si->dpdx;
    vs.dpdy = si->dpdy;
    vs.uv = si->uv;
    vs.time = si->time;
    vs.albedo = albedo;
    return vs;
}

PbrtFilmConfig pbrt_film_config_default(i32 width, i32 height) {
    return (PbrtFilmConfig){
        .kind = PBRT_FILM_RGB,
        .full_resolution = pt2i(width, height),
        .pixel_bounds = { pt2i(0, 0), pt2i(width, height) },
        .diagonal_mm = PBRT_F(35.0),
        .sensor_name = "cie1931",
        .colorspace_id = PBRT_CS_SRGB,
        .whitebalance = PBRT_F(0.0),
        .iso = PBRT_F(100.0),
        .exposure_time = PBRT_F(1.0),
        .scale = PBRT_F(1.0),
        .max_component_value = PBRT_INF,
        .write_fp16 = true,
        .output_from_render = pbrt_anim_xf_static(xf_identity()),
        .apply_inverse = false,
        .lambda_min = PBRT_LAMBDA_MIN,
        .lambda_max = PBRT_LAMBDA_MAX,
        .n_buckets = 16
    };
}

bool pbrt_film_init(PbrtFilm *film, const PbrtFilmConfig *cfg, const PbrtFilter *filter) {
    if (!film || !cfg) return false;
    if (cfg->full_resolution.x <= 0 || cfg->full_resolution.y <= 0) return false;

    memset(film, 0, sizeof(*film));
    film->kind = cfg->kind;
    film->full_resolution = cfg->full_resolution;

    Bounds2i pb = cfg->pixel_bounds;
    if (pb.pmax.x <= pb.pmin.x || pb.pmax.y <= pb.pmin.y) {
        pb = (Bounds2i){ pt2i(0, 0), cfg->full_resolution };
    }
    pb = bounds2i_intersect(pb, (Bounds2i){ pt2i(0, 0), cfg->full_resolution });
    if (pb.pmax.x <= pb.pmin.x || pb.pmax.y <= pb.pmin.y) return false;
    film->pixel_bounds = pb;
    film->width = pb.pmax.x - pb.pmin.x;
    film->height = pb.pmax.y - pb.pmin.y;

    Float diag_mm = cfg->diagonal_mm > PBRT_F(0.0) ? cfg->diagonal_mm : PBRT_F(35.0);
    film->diagonal_m = diag_mm * PBRT_F(0.001);

    if (filter) {
        pbrt_filter_clone(&film->filter, filter);
    } else {
        pbrt_filter_init_gaussian(&film->filter, vec2(PBRT_F(1.5), PBRT_F(1.5)), PBRT_F(0.5));
    }
    film->filter_integral = pbrt_filter_integral(&film->filter);
    if (film->filter_integral == PBRT_F(0.0)) film->filter_integral = PBRT_F(1.0);

    film->colorspace = pbrt_colorspace_get(cfg->colorspace_id);
    Float iso = cfg->iso > PBRT_F(0.0) ? cfg->iso : PBRT_F(100.0);
    Float exp_t = cfg->exposure_time > PBRT_F(0.0) ? cfg->exposure_time : PBRT_F(1.0);
    Float sc = cfg->scale > PBRT_F(0.0) ? cfg->scale : PBRT_F(1.0);
    Float imaging_ratio = exp_t * (iso / PBRT_F(100.0)) * sc;
    const char *sname = (cfg->sensor_name && cfg->sensor_name[0]) ? cfg->sensor_name : "cie1931";

    if (!pbrt_pixel_sensor_init(&film->sensor, sname, film->colorspace, cfg->whitebalance,
                                imaging_ratio)) {
        pbrt_filter_destroy(&film->filter);
        return false;
    }

    film->output_rgb_from_sensor_rgb =
        mat3_mul(film->colorspace->rgb_from_xyz, film->sensor.xyz_from_sensor_rgb);
    film->max_component_value = (cfg->max_component_value > PBRT_F(0.0)) ? cfg->max_component_value : PBRT_INF;
    film->write_fp16 = cfg->write_fp16;

    usize npix = (usize)film->width * (usize)film->height;
    if (film->kind == PBRT_FILM_RGB) {
        film->rgb_pixels = (PbrtRGBPixel *)sys_alloc_zero(npix * sizeof(PbrtRGBPixel));
        if (!film->rgb_pixels) {
            pbrt_filter_destroy(&film->filter);
            return false;
        }
    } else if (film->kind == PBRT_FILM_GBUFFER) {
        film->output_from_render = cfg->output_from_render;
        film->apply_inverse = cfg->apply_inverse;
        film->gbuf_pixels = (PbrtGBufferPixel *)sys_alloc_zero(npix * sizeof(PbrtGBufferPixel));
        if (!film->gbuf_pixels) {
            pbrt_filter_destroy(&film->filter);
            return false;
        }
    } else if (film->kind == PBRT_FILM_SPECTRAL) {
        film->lambda_min = cfg->lambda_min;
        film->lambda_max = cfg->lambda_max;
        film->n_buckets = cfg->n_buckets;
        if (!(film->lambda_min >= PBRT_LAMBDA_MIN && film->lambda_max <= PBRT_LAMBDA_MAX &&
              film->lambda_min < film->lambda_max) || film->n_buckets <= 0 ||
            film->n_buckets > (film->lambda_max - film->lambda_min) * PBRT_F(1000.0) ||
            npix > (usize)-1 / sizeof(_Atomic u64) / (usize)film->n_buckets) {
            pbrt_filter_destroy(&film->filter);
            return false;
        }
        usize nb = npix * (usize)film->n_buckets;
        film->spec_pixels = (PbrtSpectralPixel *)sys_alloc_zero(npix * sizeof(PbrtSpectralPixel));
        film->bucket_sums = (_Atomic u64 *)sys_alloc_zero(nb * sizeof(_Atomic u64));
        film->bucket_weights = (_Atomic u64 *)sys_alloc_zero(nb * sizeof(_Atomic u64));
        film->bucket_splats = (_Atomic u64 *)sys_alloc_zero(nb * sizeof(_Atomic u64));
        if (!film->spec_pixels || !film->bucket_sums || !film->bucket_weights || !film->bucket_splats) {
            pbrt_film_destroy(film);
            return false;
        }
    }
    return true;
}

void pbrt_film_destroy(PbrtFilm *film) {
    if (!film) return;
    pbrt_filter_destroy(&film->filter);
    sys_free(film->rgb_pixels);
    sys_free(film->gbuf_pixels);
    sys_free(film->spec_pixels);
    sys_free(film->bucket_sums);
    sys_free(film->bucket_weights);
    sys_free(film->bucket_splats);
    memset(film, 0, sizeof(*film));
}

void pbrt_film_reset(PbrtFilm *film) {
    if (!film) return;
    usize npix = (usize)film->width * (usize)film->height;
    if (film->rgb_pixels) memset(film->rgb_pixels, 0, npix * sizeof(PbrtRGBPixel));
    if (film->gbuf_pixels) memset(film->gbuf_pixels, 0, npix * sizeof(PbrtGBufferPixel));
    if (film->spec_pixels) {
        memset(film->spec_pixels, 0, npix * sizeof(PbrtSpectralPixel));
        usize nb = npix * (usize)film->n_buckets;
        memset(film->bucket_sums, 0, nb * sizeof(_Atomic u64));
        memset(film->bucket_weights, 0, nb * sizeof(_Atomic u64));
        memset(film->bucket_splats, 0, nb * sizeof(_Atomic u64));
    }
}

Bounds2f pbrt_film_sample_bounds(const PbrtFilm *film) {
    Vec2f r = film->filter.radius;
    return (Bounds2f){
        vec2((Float)film->pixel_bounds.pmin.x - r.x + PBRT_F(0.5),
             (Float)film->pixel_bounds.pmin.y - r.y + PBRT_F(0.5)),
        vec2((Float)film->pixel_bounds.pmax.x + r.x - PBRT_F(0.5),
             (Float)film->pixel_bounds.pmax.y + r.y - PBRT_F(0.5))
    };
}

SampledWavelengths pbrt_film_sample_wavelengths(const PbrtFilm *film, Float u) {
    if (film && film->kind == PBRT_FILM_SPECTRAL)
        return pbrt_swl_sample_uniform(u, film->lambda_min, film->lambda_max);
    return pbrt_swl_sample_visible(u);
}

PBRT_INLINE i32 spectral_lambda_to_bucket(const PbrtFilm *film, Float lambda) {
    Float b = (Float)film->n_buckets * (lambda - film->lambda_min) /
            (film->lambda_max - film->lambda_min);
    return i32_clamp((i32)b, 0, film->n_buckets - 1);
}

PBRT_INLINE void variance_add(PbrtVarianceEst *ve, Float x) {
    ++ve->count;
    Float delta = x - ve->mean;
    ve->mean += delta / (Float)ve->count;
    ve->s += delta * (x - ve->mean);
}

void pbrt_film_add_sample(PbrtFilm *film, Point2i p_film, SampledSpectrum L,
                          const SampledWavelengths *swl, const PbrtVisibleSurface *vs, Float weight) {
    if (!film || !swl) return;
    if (p_film.x < film->pixel_bounds.pmin.x || p_film.x >= film->pixel_bounds.pmax.x ||
        p_film.y < film->pixel_bounds.pmin.y || p_film.y >= film->pixel_bounds.pmax.y)
        return;

    Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film->sensor, L, swl);
    if (!cf_isfinite(rgb.x) || !cf_isfinite(rgb.y) || !cf_isfinite(rgb.z)) return;

    Float m = cf_max(rgb.x, cf_max(rgb.y, rgb.z));
    if (m > film->max_component_value && m > PBRT_F(0.0))
        rgb = v3_scale(rgb, film->max_component_value / m);

    usize idx = (usize)(p_film.y - film->pixel_bounds.pmin.y) * (usize)film->width +
                (usize)(p_film.x - film->pixel_bounds.pmin.x);

    if (film->kind == PBRT_FILM_RGB) {
        PbrtRGBPixel *px = &film->rgb_pixels[idx];
        sys_atomic_add_f64(&px->rgb_sum[0], weight * rgb.x);
        sys_atomic_add_f64(&px->rgb_sum[1], weight * rgb.y);
        sys_atomic_add_f64(&px->rgb_sum[2], weight * rgb.z);
        sys_atomic_add_f64(&px->weight_sum, (f64)weight);
    } else if (film->kind == PBRT_FILM_GBUFFER) {
        PbrtGBufferPixel *px = &film->gbuf_pixels[idx];
        sys_spin_lock(&px->lock);
        if (vs && vs->set) {
            px->gbuffer_weight_sum += (f64)weight;
            variance_add(&px->variance[0], rgb.x);
            variance_add(&px->variance[1], rgb.y);
            variance_add(&px->variance[2], rgb.z);

            Vec3f gp, gn, gns, gdpdx, gdpdy;
            if (film->apply_inverse) {
                gp    = pbrt_anim_xf_inv_point(&film->output_from_render, vs->p, vs->time);
                gn    = pbrt_anim_xf_inv_normal(&film->output_from_render, vs->n, vs->time);
                gns   = pbrt_anim_xf_inv_normal(&film->output_from_render, vs->ns, vs->time);
                gdpdx = pbrt_anim_xf_inv_vec(&film->output_from_render, vs->dpdx, vs->time);
                gdpdy = pbrt_anim_xf_inv_vec(&film->output_from_render, vs->dpdy, vs->time);
            } else {
                gp    = pbrt_anim_xf_point(&film->output_from_render, vs->p, vs->time);
                gn    = pbrt_anim_xf_normal(&film->output_from_render, vs->n, vs->time);
                gns   = pbrt_anim_xf_normal(&film->output_from_render, vs->ns, vs->time);
                gdpdx = pbrt_anim_xf_vec(&film->output_from_render, vs->dpdx, vs->time);
                gdpdy = pbrt_anim_xf_vec(&film->output_from_render, vs->dpdy, vs->time);
            }
            px->p_sum = v3_add(px->p_sum, v3_scale(gp, weight));
            px->n_sum = v3_add(px->n_sum, v3_scale(gn, weight));
            px->ns_sum = v3_add(px->ns_sum, v3_scale(gns, weight));
            px->dzdx_sum += weight * gdpdx.z;
            px->dzdy_sum += weight * gdpdy.z;
            px->uv_sum = v2_add(px->uv_sum, v2_scale(vs->uv, weight));

            SampledSpectrum ill = pbrt_illuminant_sample(film->colorspace, swl);
            Vec3f alb_xyz = pbrt_swl_to_xyz(vs->albedo * ill, swl);
            Vec3f alb_rgb = mat3_mul_vec(film->colorspace->rgb_from_xyz, alb_xyz);
            px->albedo_sum[0] += weight * alb_rgb.x;
            px->albedo_sum[1] += weight * alb_rgb.y;
            px->albedo_sum[2] += weight * alb_rgb.z;
        }
        px->rgb_sum[0] += weight * rgb.x;
        px->rgb_sum[1] += weight * rgb.y;
        px->rgb_sum[2] += weight * rgb.z;
        px->weight_sum += (f64)weight;
        sys_spin_unlock(&px->lock);
    } else if (film->kind == PBRT_FILM_SPECTRAL) {
        PbrtSpectralPixel *px = &film->spec_pixels[idx];
        sys_atomic_add_f64(&px->rgb_sum[0], weight * rgb.x);
        sys_atomic_add_f64(&px->rgb_sum[1], weight * rgb.y);
        sys_atomic_add_f64(&px->rgb_sum[2], weight * rgb.z);
        sys_atomic_add_f64(&px->rgb_weight_sum, (f64)weight);

        bool terminated = swl->secondary_terminated;
        Float lm = terminated ? L[0] : spec_max_comp(L);
        if (lm > film->max_component_value && lm > PBRT_F(0.0))
            L *= film->max_component_value / lm;
        L *= weight * PBRT_CIE_Y_INTEGRAL;

        usize base = idx * (usize)film->n_buckets;
        if (terminated) {
            i32 b = spectral_lambda_to_bucket(film, swl->lambda[0]);
            sys_atomic_add_f64(&film->bucket_sums[base + (usize)b], 4.0 * (f64)L[0]);
            sys_atomic_add_f64(&film->bucket_weights[base + (usize)b], 4.0 * (f64)weight);
        } else {
            for (i32 i = 0; i < 4; ++i) {
                i32 b = spectral_lambda_to_bucket(film, swl->lambda[i]);
                sys_atomic_add_f64(&film->bucket_sums[base + (usize)b], (f64)L[i]);
                sys_atomic_add_f64(&film->bucket_weights[base + (usize)b], (f64)weight);
            }
        }
    }
}

/* CRITICAL parity fix: filter-convolved AddSplat over ceil(p - 0.5 - r) .. floor(p - 0.5 + r) */
void pbrt_film_add_splat(PbrtFilm *film, Vec2f p_film, SampledSpectrum L,
                         const SampledWavelengths *swl) {
    if (!film || !swl || spec_has_nan(L)) return;

    Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film->sensor, L, swl);
    if (!cf_isfinite(rgb.x) || !cf_isfinite(rgb.y) || !cf_isfinite(rgb.z)) return;

    Float m = cf_max(rgb.x, cf_max(rgb.y, rgb.z));
    if (m > film->max_component_value && m > PBRT_F(0.0))
        rgb = v3_scale(rgb, film->max_component_value / m);

    Vec2f r = film->filter.radius;
    i32 x0 = (i32)cf_ceil(p_film.x - PBRT_F(0.5) - r.x);
    i32 y0 = (i32)cf_ceil(p_film.y - PBRT_F(0.5) - r.y);
    i32 x1 = (i32)cf_floor(p_film.x - PBRT_F(0.5) + r.x);
    i32 y1 = (i32)cf_floor(p_film.y - PBRT_F(0.5) + r.y);

    x0 = i32_max(x0, film->pixel_bounds.pmin.x);
    y0 = i32_max(y0, film->pixel_bounds.pmin.y);
    x1 = i32_min(x1, film->pixel_bounds.pmax.x - 1);
    y1 = i32_min(y1, film->pixel_bounds.pmax.y - 1);
    if (x0 > x1 || y0 > y1) return;

    SampledSpectrum L_spec = spec_zero();
    if (film->kind == PBRT_FILM_SPECTRAL) {
        Float lm = spec_max_comp(L);
        if (lm > film->max_component_value && lm > PBRT_F(0.0))
            L *= film->max_component_value / lm;
        L_spec = spec_safe_div(L, swl->pdf) * PBRT_F(0.25);
    }

    for (i32 py = y0; py <= y1; ++py) {
        for (i32 px = x0; px <= x1; ++px) {
            Vec2f offset = vec2(p_film.x - ((Float)px + PBRT_F(0.5)), p_film.y - ((Float)py + PBRT_F(0.5)));
            Float wt = pbrt_filter_eval(&film->filter, offset);
            if (wt == PBRT_F(0.0)) continue;

            usize idx = (usize)(py - film->pixel_bounds.pmin.y) * (usize)film->width +
                        (usize)(px - film->pixel_bounds.pmin.x);
            _Atomic u64 *splat;
            if (film->kind == PBRT_FILM_RGB)
                splat = film->rgb_pixels[idx].splat_rgb;
            else if (film->kind == PBRT_FILM_GBUFFER)
                splat = film->gbuf_pixels[idx].splat_rgb;
            else if (film->kind == PBRT_FILM_SPECTRAL)
                splat = film->spec_pixels[idx].splat_rgb;
            else
                return;
            /* Like RGBFilm::AddSplat, widen the filtered contribution before summing. */
            sys_atomic_add_f64(&splat[0], wt * rgb.x);
            sys_atomic_add_f64(&splat[1], wt * rgb.y);
            sys_atomic_add_f64(&splat[2], wt * rgb.z);
            if (film->kind == PBRT_FILM_SPECTRAL) {
                usize base = idx * (usize)film->n_buckets;
                for (i32 i = 0; i < 4; ++i) {
                    if (L_spec[i] != PBRT_F(0.0)) {
                        i32 b = spectral_lambda_to_bucket(film, swl->lambda[i]);
                        sys_atomic_add_f64(&film->bucket_splats[base + (usize)b], wt * L_spec[i]);
                    }
                }
            }
        }
    }
}

Vec3f pbrt_film_get_pixel_rgb(const PbrtFilm *film, Point2i p, Float splat_scale) {
    if (!film) return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    if (p.x < film->pixel_bounds.pmin.x || p.x >= film->pixel_bounds.pmax.x ||
        p.y < film->pixel_bounds.pmin.y || p.y >= film->pixel_bounds.pmax.y)
        return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));

    usize idx = (usize)(p.y - film->pixel_bounds.pmin.y) * (usize)film->width +
                (usize)(p.x - film->pixel_bounds.pmin.x);

    f64 r = 0.0, g = 0.0, b = 0.0, wsum = 0.0;
    const _Atomic u64 *splat;

    if (film->kind == PBRT_FILM_RGB) {
        const PbrtRGBPixel *px = &film->rgb_pixels[idx];
        r = u64_to_f64(atomic_load_explicit(&px->rgb_sum[0], memory_order_relaxed));
        g = u64_to_f64(atomic_load_explicit(&px->rgb_sum[1], memory_order_relaxed));
        b = u64_to_f64(atomic_load_explicit(&px->rgb_sum[2], memory_order_relaxed));
        wsum = u64_to_f64(atomic_load_explicit(&px->weight_sum, memory_order_relaxed));
        splat = px->splat_rgb;
    } else if (film->kind == PBRT_FILM_GBUFFER) {
        const PbrtGBufferPixel *px = &film->gbuf_pixels[idx];
        r = px->rgb_sum[0];
        g = px->rgb_sum[1];
        b = px->rgb_sum[2];
        wsum = px->weight_sum;
        splat = px->splat_rgb;
    } else if (film->kind == PBRT_FILM_SPECTRAL) {
        const PbrtSpectralPixel *px = &film->spec_pixels[idx];
        r = u64_to_f64(atomic_load_explicit(&px->rgb_sum[0], memory_order_relaxed));
        g = u64_to_f64(atomic_load_explicit(&px->rgb_sum[1], memory_order_relaxed));
        b = u64_to_f64(atomic_load_explicit(&px->rgb_sum[2], memory_order_relaxed));
        wsum = u64_to_f64(atomic_load_explicit(&px->rgb_weight_sum, memory_order_relaxed));
        splat = px->splat_rgb;
    } else {
        return vec3(0, 0, 0);
    }

    Vec3f rgb = vec3((Float)r, (Float)g, (Float)b);
    /* v4 normalizes the camera RGB as Float, then adds the scaled double splat. */
    Float weight = (Float)wsum;
    if (weight != PBRT_F(0.0)) {
        rgb.x /= weight;
        rgb.y /= weight;
        rgb.z /= weight;
    }

    f64 sr = u64_to_f64(atomic_load_explicit(&splat[0], memory_order_relaxed));
    f64 sg = u64_to_f64(atomic_load_explicit(&splat[1], memory_order_relaxed));
    f64 sb = u64_to_f64(atomic_load_explicit(&splat[2], memory_order_relaxed));
    rgb.x += splat_scale * sr / film->filter_integral;
    rgb.y += splat_scale * sg / film->filter_integral;
    rgb.z += splat_scale * sb / film->filter_integral;

    return mat3_mul_vec(film->output_rgb_from_sensor_rgb, rgb);
}

Vec3f pbrt_film_to_output_rgb(const PbrtFilm *film, SampledSpectrum L,
                              const SampledWavelengths *swl) {
    Vec3f srgb = pbrt_pixel_sensor_to_sensor_rgb(&film->sensor, L, swl);
    return mat3_mul_vec(film->output_rgb_from_sensor_rgb, srgb);
}

/* Lightweight OpenEXR 2.0 multi-channel ZIP scanline writer (for GBuffer & Spectral EXRs) */
typedef struct {
    u8   *data;
    usize len;
    usize cap;
} McExrBuf;

static bool mc_reserve(McExrBuf *b, usize extra) {
    if (extra <= b->cap - b->len) return true;
    usize ncap = b->cap ? b->cap * 2 : 4096;
    while (ncap < b->len + extra) ncap *= 2;
    u8 *np = (u8 *)sys_realloc(b->data, ncap);
    if (!np) return false;
    b->data = np;
    b->cap = ncap;
    return true;
}

static bool mc_push(McExrBuf *b, const void *src, usize n) {
    if (!mc_reserve(b, n)) return false;
    memcpy(b->data + b->len, src, n);
    b->len += n;
    return true;
}

static bool mc_push_u8(McExrBuf *b, u8 v)  { return mc_push(b, &v, 1); }
static bool mc_push_i32(McExrBuf *b, i32 v) { return mc_push(b, &v, 4); }
static bool mc_push_u32(McExrBuf *b, u32 v) { return mc_push(b, &v, 4); }

static bool mc_push_attr(McExrBuf *b, const char *name, const char *type,
                         const void *val, u32 sz) {
    if (!mc_push(b, name, strlen(name) + 1)) return false;
    if (!mc_push(b, type, strlen(type) + 1)) return false;
    if (!mc_push_u32(b, sz)) return false;
    if (sz > 0 && !mc_push(b, val, sz)) return false;
    return true;
}

static void mc_deinterleave_predict(const u8 *src, u8 *dst, usize n) {
    usize half = (n + 1) >> 1;
    usize i0 = 0, i1 = half;
    for (usize i = 0; i < n; ++i) {
        if ((i & 1u) == 0u) dst[i0++] = src[i];
        else                dst[i1++] = src[i];
    }
    for (usize i = n; i > 1; --i)
        dst[i - 1] = (u8)((u32)dst[i - 1] - (u32)dst[i - 2] + 128u);
}

typedef struct {
    u8 *raw_blk;
    u8 *tmp_blk;
} McExrScratch;

typedef struct {
    i32                w, h, n_ch, lpb;
    usize              bps;
    bool               write_half;
    const i32         *order;
    const Float *const *planes;
    u8               **chunk_bufs;
    usize             *chunk_lens;
    McExrScratch      *scratches;
    i32                n_scratches;
    _Atomic i32        failed;
} McExrWriteCtx;

static void mc_exr_write_chunk_range(i64 begin, i64 end, i32 tid, void *raw) {
    McExrWriteCtx *ctx = (McExrWriteCtx *)raw;
    usize max_raw = (usize)ctx->lpb * (usize)ctx->w * (usize)ctx->n_ch * ctx->bps;
    i32 slot = (tid >= 0 && tid < ctx->n_scratches) ? tid : 0;
    McExrScratch *sc = &ctx->scratches[slot];
    if (!sc->raw_blk) sc->raw_blk = (u8 *)sys_alloc(max_raw);
    if (!sc->tmp_blk) sc->tmp_blk = (u8 *)sys_alloc(max_raw);
    if (!sc->raw_blk || !sc->tmp_blk) {
        atomic_store_explicit(&ctx->failed, 1, memory_order_release);
        return;
    }
    u8 *raw_blk = sc->raw_blk;
    u8 *tmp_blk = sc->tmp_blk;
    i32 w = ctx->w, h = ctx->h, n_ch = ctx->n_ch;

    for (i32 ci = (i32)begin; ci < (i32)end; ++ci) {
        if (atomic_load_explicit(&ctx->failed, memory_order_relaxed) != 0)
            break;
        i32 y0 = ci * ctx->lpb;
        i32 bh = (y0 + ctx->lpb <= h) ? ctx->lpb : (h - y0);
        usize raw_sz = (usize)bh * (usize)w * (usize)n_ch * ctx->bps;
        usize rpos = 0;
        for (i32 ly = 0; ly < bh; ++ly) {
            i32 y = y0 + ly;
            for (i32 c = 0; c < n_ch; ++c) {
                const Float *src = ctx->planes[ctx->order[c]] + (usize)y * (usize)w;
                if (ctx->write_half) {
                    for (i32 x = 0; x < w; ++x) {
                        u16 hv = f32_to_half((f32)src[x]);
                        memcpy(raw_blk + rpos, &hv, 2);
                        rpos += 2;
                    }
                } else {
#ifdef PBRT_FLOAT_AS_DOUBLE
                    for (i32 x = 0; x < w; ++x) {
                        f32 fv = (f32)src[x];
                        memcpy(raw_blk + rpos, &fv, 4);
                        rpos += 4;
                    }
#else
                    memcpy(raw_blk + rpos, src, (usize)w * 4);
                    rpos += (usize)w * 4;
#endif
                }
            }
        }

        mc_deinterleave_predict(raw_blk, tmp_blk, raw_sz);
        usize zlen = 0;
        u8 *zbuf = c_zlib_compress(tmp_blk, raw_sz, &zlen, 6);
        if (zbuf && zlen < raw_sz) {
            ctx->chunk_bufs[ci] = zbuf;
            ctx->chunk_lens[ci] = zlen;
        } else {
            sys_free(zbuf);
            u8 *copy = (u8 *)sys_alloc(raw_sz);
            if (!copy) {
                atomic_store_explicit(&ctx->failed, 1, memory_order_release);
                break;
            }
            memcpy(copy, raw_blk, raw_sz);
            ctx->chunk_bufs[ci] = copy;
            ctx->chunk_lens[ci] = raw_sz;
        }
    }
}

static bool write_multichannel_exr(const char *path, i32 w, i32 h, Bounds2i pixel_bounds,
                                   Point2i full_res, PbrtColorSpaceId cs_id, bool write_half,
                                   Float render_time_sec, i32 spp,
                                   bool spectral, i32 n_ch, const char *const *ch_names, const Float *const *planes) {
    /* OpenEXR requires channels sorted lexicographically by name */
    i32 *order = (i32 *)sys_alloc((usize)n_ch * sizeof(i32));
    if (!order) return false;
    for (i32 i = 0; i < n_ch; ++i) order[i] = i;
    for (i32 i = 1; i < n_ch; ++i) {
        i32 key = order[i];
        i32 j = i - 1;
        while (j >= 0 && strcmp(ch_names[order[j]], ch_names[key]) > 0) {
            order[j + 1] = order[j];
            --j;
        }
        order[j + 1] = key;
    }

    i32 pt = write_half ? 1 : 2; /* HALF=1, FLOAT=2 */
    usize bps = write_half ? 2 : 4;

    McExrBuf ob = { 0 };
    if (!mc_reserve(&ob, 4096)) {
        sys_free(order);
        return false;
    }

    mc_push_u32(&ob, 0x01312F76u);
    mc_push_u32(&ob, 2u);

    McExrBuf chlist = { 0 };
    for (i32 c = 0; c < n_ch; ++c) {
        const char *nm = ch_names[order[c]];
        mc_push(&chlist, nm, strlen(nm) + 1);
        mc_push_i32(&chlist, pt);
        u8 pad[4] = { 0, 0, 0, 0 };
        mc_push(&chlist, pad, 4);
        mc_push_i32(&chlist, 1);
        mc_push_i32(&chlist, 1);
    }
    mc_push_u8(&chlist, 0);
    mc_push_attr(&ob, "channels", "chlist", chlist.data, (u32)chlist.len);
    sys_free(chlist.data);

    u8 comp = 3; /* ZIP */
    mc_push_attr(&ob, "compression", "compression", &comp, 1);

    i32 dw[4] = { pixel_bounds.pmin.x, pixel_bounds.pmin.y,
                  pixel_bounds.pmax.x - 1, pixel_bounds.pmax.y - 1 };
    i32 disp[4] = { 0, 0, full_res.x - 1, full_res.y - 1 };
    mc_push_attr(&ob, "dataWindow", "box2i", dw, 16);
    mc_push_attr(&ob, "displayWindow", "box2i", disp, 16);

    u8 line_order = 0;
    mc_push_attr(&ob, "lineOrder", "lineOrder", &line_order, 1);
    f32 aspect = 1.0f;
    mc_push_attr(&ob, "pixelAspectRatio", "float", &aspect, 4);
    f32 swc[2] = { 0.0f, 0.0f };
    mc_push_attr(&ob, "screenWindowCenter", "v2f", swc, 8);
    f32 sww = 1.0f;
    mc_push_attr(&ob, "screenWindowWidth", "float", &sww, 4);

    if (cs_id != PBRT_CS_SRGB) {
        const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
        f32 chr[8] = { (f32)cs->r.x, (f32)cs->r.y, (f32)cs->g.x, (f32)cs->g.y,
                       (f32)cs->b.x, (f32)cs->b.y, (f32)cs->w.x, (f32)cs->w.y };
        mc_push_attr(&ob, "chromaticities", "chromaticities", chr, 32);
    }
    if (render_time_sec > PBRT_F(0.0)) {
        f32 rt_f32 = (f32)render_time_sec;
        mc_push_attr(&ob, "renderTimeSeconds", "float", &rt_f32, 4);
    }
    if (spp > 0)
        mc_push_attr(&ob, "samplesPerPixel", "int", &spp, 4);

    if (spectral) {
        mc_push_attr(&ob, "spectralLayoutVersion", "string", "1.0", 3);
        mc_push_attr(&ob, "emissiveUnits", "string", "W.m^-2.sr^-1", 12);
    }
    mc_push_u8(&ob, 0); /* End header */

    constexpr i32 LPB = 16;
    i32 n_chunks = (h + LPB - 1) / LPB;
    usize tbl_off = ob.len;
    if (!mc_reserve(&ob, (usize)n_chunks * 8)) {
        sys_free(order);
        sys_free(ob.data);
        return false;
    }
    memset(ob.data + tbl_off, 0, (usize)n_chunks * 8);
    ob.len += (usize)n_chunks * 8;

    u8 **chunk_bufs = (u8 **)sys_alloc_zero((usize)n_chunks * sizeof(u8 *));
    usize *chunk_lens = (usize *)sys_alloc_zero((usize)n_chunks * sizeof(usize));
    bool use_par = (sys_parallel_nthreads() > 1 && n_chunks >= 4);
    i32 n_slots = use_par ? sys_parallel_nthreads() : 1;
    if (n_slots < 1) n_slots = 1;
    McExrScratch *scratches = (McExrScratch *)sys_alloc_zero((usize)n_slots * sizeof(McExrScratch));
    if (!chunk_bufs || !chunk_lens || !scratches) {
        sys_free(chunk_bufs);
        sys_free(chunk_lens);
        sys_free(scratches);
        sys_free(order);
        sys_free(ob.data);
        return false;
    }

    McExrWriteCtx wctx = {};
    wctx.w = w; wctx.h = h; wctx.n_ch = n_ch; wctx.lpb = LPB;
    wctx.bps = bps; wctx.write_half = write_half;
    wctx.order = order; wctx.planes = planes;
    wctx.chunk_bufs = chunk_bufs; wctx.chunk_lens = chunk_lens;
    wctx.scratches = scratches; wctx.n_scratches = n_slots;
    atomic_init(&wctx.failed, 0);

    if (use_par)
        sys_parallel_for(0, n_chunks, 1, mc_exr_write_chunk_range, &wctx);
    else
        mc_exr_write_chunk_range(0, n_chunks, 0, &wctx);

    for (i32 i = 0; i < n_slots; ++i) {
        sys_free(scratches[i].raw_blk);
        sys_free(scratches[i].tmp_blk);
    }
    sys_free(scratches);

    bool ok = (atomic_load_explicit(&wctx.failed, memory_order_acquire) == 0);
    if (ok) {
        for (i32 ci = 0; ci < n_chunks; ++ci) {
            i32 y0 = ci * LPB;
            u64 chunk_off = (u64)ob.len;
            memcpy(ob.data + tbl_off + (usize)ci * 8, &chunk_off, 8);
            mc_push_i32(&ob, dw[1] + y0);
            mc_push_i32(&ob, (i32)chunk_lens[ci]);
            mc_push(&ob, chunk_bufs[ci], chunk_lens[ci]);
        }
    }
    for (i32 ci = 0; ci < n_chunks; ++ci)
        sys_free(chunk_bufs[ci]);
    sys_free(chunk_bufs);
    sys_free(chunk_lens);
    sys_free(order);

    if (ok)
        ok = sys_write_entire_file(path, ob.data, ob.len);
    sys_free(ob.data);
    return ok;
}

static Float clamp_fp16_if_needed(Float v, bool fp16) {
    if (!fp16) return v;
    if (v > PBRT_F(65504.0)) return PBRT_F(65504.0);
    return v;
}

static bool write_rgb_image(const PbrtFilm *film, const char *path, Float splat_scale, bool half);

bool pbrt_film_write_image(const PbrtFilm *film, const char *path, Float splat_scale) {
    if (!film || !path || film->width <= 0 || film->height <= 0) return false;
    usize npix = (usize)film->width * (usize)film->height;

    if (film->kind == PBRT_FILM_GBUFFER && ends_with_ci(path, ".exr")) {
        static const char *const gbuf_names[25] = {
            "R", "G", "B",
            "Albedo.R", "Albedo.G", "Albedo.B",
            "P.X", "P.Y", "P.Z",
            "dzdx", "dzdy",
            "N.X", "N.Y", "N.Z",
            "Ns.X", "Ns.Y", "Ns.Z",
            "u", "v",
            "Variance.R", "Variance.G", "Variance.B",
            "RelativeVariance.R", "RelativeVariance.G", "RelativeVariance.B"
        };
        Float *slab = (Float *)sys_alloc(25 * npix * sizeof(Float));
        if (!slab) return false;
        const Float *planes[25];
        for (i32 c = 0; c < 25; ++c) planes[c] = slab + (usize)c * npix;

        for (i32 y = 0; y < film->height; ++y) {
            for (i32 x = 0; x < film->width; ++x) {
                usize idx = (usize)y * (usize)film->width + (usize)x;
                Point2i p = pt2i(film->pixel_bounds.pmin.x + x, film->pixel_bounds.pmin.y + y);
                Vec3f rgb = pbrt_film_get_pixel_rgb(film, p, splat_scale);
                const PbrtGBufferPixel *px = &film->gbuf_pixels[idx];

                /* v4 casts sums to Float before division. Albedo includes the
                 * background weight; position and derivatives do not. */
                Float w = (Float)px->weight_sum, gw = (Float)px->gbuffer_weight_sum;
                if (w == PBRT_F(0.0)) w = PBRT_F(1.0);
                if (gw == PBRT_F(0.0)) gw = PBRT_F(1.0);
                Vec3f pt = vec3(px->p_sum.x / gw, px->p_sum.y / gw, px->p_sum.z / gw);
                Vec2f uv = vec2(px->uv_sum.x / gw, px->uv_sum.y / gw);
                Vec3f n = (v3_len_sq(px->n_sum) > PBRT_F(0.0)) ? v3_norm(px->n_sum) : vec3(0, 0, 0);
                Vec3f ns = (v3_len_sq(px->ns_sum) > PBRT_F(0.0)) ? v3_norm(px->ns_sum) : vec3(0, 0, 0);

                Float vals[25] = {
                    clamp_fp16_if_needed(rgb.x, film->write_fp16),
                    clamp_fp16_if_needed(rgb.y, film->write_fp16),
                    clamp_fp16_if_needed(rgb.z, film->write_fp16),
                    (Float)px->albedo_sum[0] / w,
                    (Float)px->albedo_sum[1] / w,
                    (Float)px->albedo_sum[2] / w,
                    pt.x, pt.y, pt.z,
                    cf_fabs(px->dzdx_sum / gw),
                    cf_fabs(px->dzdy_sum / gw),
                    n.x, n.y, n.z,
                    ns.x, ns.y, ns.z,
                    uv.x, uv.y,
                    pbrt_variance(&px->variance[0]),
                    pbrt_variance(&px->variance[1]),
                    pbrt_variance(&px->variance[2]),
                    pbrt_relative_variance(&px->variance[0]),
                    pbrt_relative_variance(&px->variance[1]),
                    pbrt_relative_variance(&px->variance[2])
                };
                for (i32 c = 0; c < 25; ++c)
                    slab[(usize)c * npix + idx] = vals[c];
            }
        }
        bool ok = write_multichannel_exr(path, film->width, film->height, film->pixel_bounds,
                                         film->full_resolution, film->colorspace->id,
                                         film->write_fp16, film->render_time_sec, film->spp,
                                         false, 25, gbuf_names, planes);
        sys_free(slab);
        return ok;
    }

    if (film->kind == PBRT_FILM_SPECTRAL && ends_with_ci(path, ".exr")) {
        i32 n_ch = 3 + film->n_buckets;
        Float *slab = (Float *)sys_alloc((usize)n_ch * npix * sizeof(Float));
        const char **names = (const char **)sys_alloc((usize)n_ch * sizeof(char *));
        char *name_buf = (char *)sys_alloc((usize)n_ch * 32);
        const Float **planes = (const Float **)sys_alloc((usize)n_ch * sizeof(Float *));
        if (!slab || !names || !name_buf || !planes) {
            sys_free(slab); sys_free(names); sys_free(name_buf); sys_free(planes);
            return false;
        }
        names[0] = "R";
        names[1] = "G";
        names[2] = "B";
        for (i32 b = 0; b < film->n_buckets; ++b) {
            char *dst = name_buf + (usize)(3 + b) * 32;
            Float lam = cf_lerp(((Float)b + PBRT_F(0.5)) / (Float)film->n_buckets,
                               film->lambda_min, film->lambda_max);
            /* Match v4 StringPrintf("%.3fnm", lam) and ll roundeven (IEEE round-half-to-even),
             * with OpenEXR spectral convention '.' -> ','. */
            u64 milli = (lam > PBRT_F(0.0)) ? (u64)c_rint((f64)lam * 1000.0) : 0u;
            c_snprintf(dst, 32, "S0.%llu,%03llunm",
                       (unsigned long long)(milli / 1000u),
                       (unsigned long long)(milli % 1000u));
            if (b && strcmp(dst, names[2 + b]) == 0) {
                sys_free(slab); sys_free(names); sys_free(name_buf); sys_free(planes);
                return false;
            }
            names[3 + b] = dst;
        }
        for (i32 c = 0; c < n_ch; ++c) planes[c] = slab + (usize)c * npix;

        Float denominator = (film->lambda_max - film->lambda_min) * film->filter_integral;
        for (i32 y = 0; y < film->height; ++y) {
            for (i32 x = 0; x < film->width; ++x) {
                usize idx = (usize)y * (usize)film->width + (usize)x;
                Point2i p = pt2i(film->pixel_bounds.pmin.x + x, film->pixel_bounds.pmin.y + y);
                Vec3f rgb = pbrt_film_get_pixel_rgb(film, p, splat_scale);
                slab[0 * npix + idx] = clamp_fp16_if_needed(rgb.x, film->write_fp16);
                slab[1 * npix + idx] = clamp_fp16_if_needed(rgb.y, film->write_fp16);
                slab[2 * npix + idx] = clamp_fp16_if_needed(rgb.z, film->write_fp16);

                usize base = idx * (usize)film->n_buckets;
                for (i32 b = 0; b < film->n_buckets; ++b) {
                    f64 bsum = u64_to_f64(atomic_load_explicit(&film->bucket_sums[base + (usize)b],
                                                               memory_order_relaxed));
                    f64 bw = u64_to_f64(atomic_load_explicit(&film->bucket_weights[base + (usize)b],
                                                             memory_order_relaxed));
                    f64 bs = u64_to_f64(atomic_load_explicit(&film->bucket_splats[base + (usize)b],
                                                             memory_order_relaxed));
                    Float val = (Float)(splat_scale * bs * PBRT_CIE_Y_INTEGRAL * film->n_buckets / denominator);
                    if (bw > 0.0) val += bsum / bw;
                    slab[(usize)(3 + b) * npix + idx] = clamp_fp16_if_needed(val, film->write_fp16);
                }
            }
        }
        bool ok = write_multichannel_exr(path, film->width, film->height, film->pixel_bounds,
                                         film->full_resolution, film->colorspace->id,
                                         film->write_fp16, film->render_time_sec, film->spp,
                                         true, n_ch, names, planes);
        sys_free(slab); sys_free(names); sys_free(name_buf); sys_free(planes);
        return ok;
    }

    return write_rgb_image(film, path, splat_scale, film->write_fp16);
}

bool pbrt_film_write_float_rgb(const PbrtFilm *film, const char *path, Float splat_scale) {
    return film && path && film->width > 0 && film->height > 0 &&
           write_rgb_image(film, path, splat_scale, false);
}

static bool write_rgb_image(const PbrtFilm *film, const char *path, Float splat_scale, bool half) {
    usize npix = (usize)film->width * (usize)film->height;
    /* Standard RGB image output (EXR / PNG / PFM / QOI) */
    f32 *pixels = (f32 *)sys_alloc(npix * 3 * sizeof(f32));
    if (!pixels) return false;
    bool clamp_half = ends_with_ci(path, ".exr") && half;
    for (i32 y = 0; y < film->height; ++y) {
        for (i32 x = 0; x < film->width; ++x) {
            Point2i p = pt2i(film->pixel_bounds.pmin.x + x, film->pixel_bounds.pmin.y + y);
            Vec3f rgb = pbrt_film_get_pixel_rgb(film, p, splat_scale);
            usize off = ((usize)y * (usize)film->width + (usize)x) * 3;
            pixels[off + 0] = (f32)clamp_fp16_if_needed(rgb.x, clamp_half);
            pixels[off + 1] = (f32)clamp_fp16_if_needed(rgb.y, clamp_half);
            pixels[off + 2] = (f32)clamp_fp16_if_needed(rgb.z, clamp_half);
        }
    }

    CImage img = {
        .width = film->width,
        .height = film->height,
        .n_channels = 3,
        .fmt = half ? CIMG_FMT_HALF : CIMG_FMT_FLOAT,
        .colorspace = (CImgColorSpace)film->colorspace->id,
        .has_alpha = false,
        .alpha_linear = false,
        .pixels_f32 = pixels,
        .pixels_u8 = nullptr,
        .data_x0 = film->pixel_bounds.pmin.x,
        .data_y0 = film->pixel_bounds.pmin.y,
        .data_x1 = film->pixel_bounds.pmax.x,
        .data_y1 = film->pixel_bounds.pmax.y,
        .full_w = film->full_resolution.x,
        .full_h = film->full_resolution.y,
        .render_time_sec = film->render_time_sec,
        .spp = film->spp
    };

    bool ok;
    if (ends_with_ci(path, ".exr")) {
        const RGBColorSpace *cs = film->colorspace;
        f32 xy[8] = { (f32)cs->r.x, (f32)cs->r.y, (f32)cs->g.x, (f32)cs->g.y,
                      (f32)cs->b.x, (f32)cs->b.y, (f32)cs->w.x, (f32)cs->w.y };
        ok = c_exr_write_chromaticities(path, &img, half, xy);
    } else if (ends_with_ci(path, ".png")) ok = c_png_write(path, &img);
    else if (ends_with_ci(path, ".pfm")) ok = c_pfm_write(path, &img);
    else if (ends_with_ci(path, ".qoi")) ok = c_qoi_write(path, &img);
    else                                 ok = c_image_write(path, &img);

    sys_free(pixels);
    return ok;
}

/* ============================================================================
 * 4. Cameras (Perspective, Orthographic, Spherical, Realistic)
 * ============================================================================ */

Bounds2f pbrt_camera_default_screen_window(Point2i full_res, Float frame_aspect_ratio) {
    Float frame = (frame_aspect_ratio > PBRT_F(0.0))
                    ? frame_aspect_ratio
                    : ((Float)full_res.x / (Float)full_res.y);
    if (frame > PBRT_F(1.0))
        return (Bounds2f){ vec2(-frame, -PBRT_F(1.0)), vec2(frame, PBRT_F(1.0)) };
    return (Bounds2f){ vec2(-PBRT_F(1.0), -PBRT_F(1.0) / frame), vec2(PBRT_F(1.0), PBRT_F(1.0) / frame) };
}

static void camera_init_base(PbrtCamera *cam, PbrtCameraKind kind,
                             const PbrtAnimatedTransform *render_from_camera,
                             const PbrtFilm *film, Float shutter_open, Float shutter_close,
                             i32 medium_id) {
    memset(cam, 0, sizeof(*cam));
    cam->kind = kind;
    cam->render_from_camera = render_from_camera
                                  ? *render_from_camera
                                  : pbrt_anim_xf_static(xf_identity());
    if (shutter_close < shutter_open) {
        Float tmp = shutter_open;
        shutter_open = shutter_close;
        shutter_close = tmp;
    }
    cam->shutter_open = shutter_open;
    cam->shutter_close = shutter_close;
    cam->film = film;
    cam->medium_id = medium_id;
}

static void camera_init_projective(PbrtCamera *cam, Transform screen_from_camera,
                                   Bounds2f screen_window, Float lens_radius, Float focal_distance) {
    cam->screen_from_camera = screen_from_camera;
    cam->lens_radius = lens_radius;
    cam->focal_distance = focal_distance;

    Transform ndc_from_screen = xf_compose(
        xf_scale(PBRT_F(1.0) / (screen_window.pmax.x - screen_window.pmin.x),
                 PBRT_F(1.0) / (screen_window.pmax.y - screen_window.pmin.y), PBRT_F(1.0)),
        xf_translate(vec3(-screen_window.pmin.x, -screen_window.pmax.y, PBRT_F(0.0))));
    Transform raster_from_ndc =
        xf_scale((Float)cam->film->full_resolution.x, -(Float)cam->film->full_resolution.y, PBRT_F(1.0));
    cam->raster_from_screen = xf_compose(raster_from_ndc, ndc_from_screen);
    cam->screen_from_raster = xf_invert(cam->raster_from_screen);
    cam->camera_from_raster = xf_compose(xf_invert(screen_from_camera), cam->screen_from_raster);
}

static void camera_find_min_differentials(PbrtCamera *cam) {
    cam->min_pos_diff_x = cam->min_pos_diff_y = vec3(PBRT_INF, PBRT_INF, PBRT_INF);
    cam->min_dir_diff_x = cam->min_dir_diff_y = vec3(PBRT_INF, PBRT_INF, PBRT_INF);

    PbrtCameraSample sample = {
        .p_film = vec2(PBRT_F(0.0), PBRT_F(0.0)),
        .p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5)),
        .time = PBRT_F(0.5),
        .filter_weight = PBRT_F(1.0)
    };
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.5));

    constexpr i32 N = 512;
    for (i32 i = 0; i < N; ++i) {
        Float t = (Float)i / (Float)(N - 1);
        sample.p_film.x = t * (Float)cam->film->full_resolution.x;
        sample.p_film.y = t * (Float)cam->film->full_resolution.y;

        RayDiff rd;
        if (pbrt_camera_generate_ray_diff(cam, sample, &swl, &rd) <= PBRT_F(0.0) || !rd.has_diffs)
            continue;

        Vec3f dox = pbrt_anim_xf_inv_vec(&cam->render_from_camera,
                                         v3_sub(rd.rx_o, rd.ray.o), rd.ray.time);
        if (v3_len(dox) < v3_len(cam->min_pos_diff_x)) cam->min_pos_diff_x = dox;

        Vec3f doy = pbrt_anim_xf_inv_vec(&cam->render_from_camera,
                                         v3_sub(rd.ry_o, rd.ray.o), rd.ray.time);
        if (v3_len(doy) < v3_len(cam->min_pos_diff_y)) cam->min_pos_diff_y = doy;

        Vec3f d  = v3_norm(rd.ray.d);
        Vec3f dx = v3_norm(rd.rx_d);
        Vec3f dy = v3_norm(rd.ry_d);
        Frame f = frame_from_z(d);
        Vec3f df = frame_to_local(f, d);
        Vec3f dxf = v3_norm(frame_to_local(f, dx));
        Vec3f dyf = v3_norm(frame_to_local(f, dy));
        Vec3f diff_x = v3_sub(dxf, df);
        Vec3f diff_y = v3_sub(dyf, df);
        if (v3_len(diff_x) < v3_len(cam->min_dir_diff_x)) cam->min_dir_diff_x = diff_x;
        if (v3_len(diff_y) < v3_len(cam->min_dir_diff_y)) cam->min_dir_diff_y = diff_y;
    }

    if (!cf_isfinite(cam->min_pos_diff_x.x)) cam->min_pos_diff_x = vec3(0, 0, 0);
    if (!cf_isfinite(cam->min_pos_diff_y.x)) cam->min_pos_diff_y = vec3(0, 0, 0);
    if (!cf_isfinite(cam->min_dir_diff_x.x)) cam->min_dir_diff_x = vec3(0, 0, 0);
    if (!cf_isfinite(cam->min_dir_diff_y.x)) cam->min_dir_diff_y = vec3(0, 0, 0);
}

bool pbrt_camera_init_perspective(PbrtCamera *cam,
                                  const PbrtAnimatedTransform *render_from_camera,
                                  const PbrtFilm *film, Float shutter_open, Float shutter_close,
                                  i32 medium_id, Float fov_deg, Bounds2f screen_window,
                                  Float lens_radius, Float focal_distance) {
    if (!cam || !film) return false;
    camera_init_base(cam, PBRT_CAM_PERSPECTIVE, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);
    camera_init_projective(cam, xf_perspective(fov_deg, (Float)1e-2f, PBRT_F(1000.0)),
                           screen_window, lens_radius, focal_distance);

    Vec3f p0 = xf_point(&cam->camera_from_raster, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
    cam->dx_camera = v3_sub(xf_point(&cam->camera_from_raster, vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0))), p0);
    cam->dy_camera = v3_sub(xf_point(&cam->camera_from_raster, vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0))), p0);

    Vec2f r = film->filter.radius;
    Vec3f p_corner = xf_point(&cam->camera_from_raster, vec3(-r.x, -r.y, PBRT_F(0.0)));
    cam->cos_total_width = v3_norm(p_corner).z;

    Point2i res = film->full_resolution;
    Vec3f pmin = xf_point(&cam->camera_from_raster, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
    Vec3f pmax = xf_point(&cam->camera_from_raster, vec3((Float)res.x, (Float)res.y, PBRT_F(0.0)));
    pmin = v3_div(pmin, pmin.z);
    pmax = v3_div(pmax, pmax.z);
    cam->area_z1 = cf_fabs((pmax.x - pmin.x) * (pmax.y - pmin.y));

    camera_find_min_differentials(cam);
    return true;
}

bool pbrt_camera_init_orthographic(PbrtCamera *cam,
                                   const PbrtAnimatedTransform *render_from_camera,
                                   const PbrtFilm *film, Float shutter_open, Float shutter_close,
                                   i32 medium_id, Bounds2f screen_window,
                                   Float lens_radius, Float focal_distance) {
    if (!cam || !film) return false;
    camera_init_base(cam, PBRT_CAM_ORTHOGRAPHIC, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);
    camera_init_projective(cam, xf_orthographic(PBRT_F(0.0), PBRT_F(1.0)),
                           screen_window, lens_radius, focal_distance);

    cam->dx_camera = xf_vec(&cam->camera_from_raster, vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)));
    cam->dy_camera = xf_vec(&cam->camera_from_raster, vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)));
    cam->min_dir_diff_x = cam->min_dir_diff_y = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    cam->min_pos_diff_x = cam->dx_camera;
    cam->min_pos_diff_y = cam->dy_camera;
    return true;
}

bool pbrt_camera_init_spherical(PbrtCamera *cam,
                                const PbrtAnimatedTransform *render_from_camera,
                                const PbrtFilm *film, Float shutter_open, Float shutter_close,
                                i32 medium_id, PbrtSphericalMapping mapping) {
    if (!cam || !film) return false;
    camera_init_base(cam, PBRT_CAM_SPHERICAL, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);
    cam->spherical_mapping = mapping;
    camera_find_min_differentials(cam);
    return true;
}

/* ---------------- RealisticCamera Implementation ---------------- */

static Float realistic_lens_rear_z(const PbrtCamera *cam) {
    return cam->elements[cam->n_elements - 1].thickness;
}

static Float realistic_lens_front_z(const PbrtCamera *cam) {
    Float z = PBRT_F(0.0);
    for (i32 i = 0; i < cam->n_elements; ++i)
        z += cam->elements[i].thickness;
    return z;
}

static Float realistic_rear_radius(const PbrtCamera *cam) {
    return cam->elements[cam->n_elements - 1].aperture_radius;
}

static bool realistic_intersect_sphere(Float radius, Float z_center, Ray ray, Float *t_out, Vec3f *n_out) {
    Vec3f o = vec3(ray.o.x, ray.o.y, ray.o.z - z_center);
    Float A = v3_len_sq(ray.d);
    Float B = PBRT_F(2.0) * v3_dot(ray.d, o);
    Float C = v3_len_sq(o) - radius * radius;
    Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
    if (!pbrt_quadratic_f32(A, B, C, &t0, &t1)) return false;

    bool use_closer = (ray.d.z > PBRT_F(0.0)) ^ (radius < PBRT_F(0.0));
    Float t = use_closer ? cf_min(t0, t1) : cf_max(t0, t1);
    if (t < PBRT_F(0.0)) return false;

    Vec3f n = v3_norm(v3_add(o, v3_scale(ray.d, t)));
    n = v3_face_forward(n, v3_neg(ray.d));
    *t_out = t;
    *n_out = n;
    return true;
}

Float pbrt_realistic_trace_from_film(const PbrtCamera *cam, Ray r_cam, Ray *r_out) {
    Float element_z = PBRT_F(0.0);
    Ray r_lens = ray_make(vec3(r_cam.o.x, r_cam.o.y, -r_cam.o.z),
                          vec3(r_cam.d.x, r_cam.d.y, -r_cam.d.z),
                          r_cam.time, r_cam.medium_id);

    for (i32 i = cam->n_elements - 1; i >= 0; --i) {
        const PbrtLensElement *el = &cam->elements[i];
        element_z -= el->thickness;

        Float t = PBRT_F(0.0);
        Vec3f n = vec3(0, 0, 1);
        bool is_stop = (el->curvature_radius == PBRT_F(0.0));
        if (is_stop) {
            if (r_lens.d.z == PBRT_F(0.0)) return PBRT_F(0.0);
            t = (element_z - r_lens.o.z) / r_lens.d.z;
            if (t < PBRT_F(0.0)) return PBRT_F(0.0);
        } else {
            Float z_center = element_z + el->curvature_radius;
            if (!realistic_intersect_sphere(el->curvature_radius, z_center, r_lens, &t, &n))
                return PBRT_F(0.0);
        }

        Vec3f p_hit = ray_at(r_lens, t);
        if (p_hit.x * p_hit.x + p_hit.y * p_hit.y > el->aperture_radius * el->aperture_radius)
            return PBRT_F(0.0);
        r_lens.o = p_hit;

        if (!is_stop) {
            Float eta_i = (el->eta != PBRT_F(0.0)) ? el->eta : PBRT_F(1.0);
            Float eta_t = (i > 0 && cam->elements[i - 1].eta != PBRT_F(0.0))
                            ? cam->elements[i - 1].eta
                            : PBRT_F(1.0);
            Vec3f wt;
            if (!pbrt_refract(v3_norm(v3_neg(r_lens.d)), n, eta_t / eta_i, nullptr, &wt))
                return PBRT_F(0.0);
            r_lens.d = wt;
        }
    }

    if (r_out) {
        *r_out = ray_make(vec3(r_lens.o.x, r_lens.o.y, -r_lens.o.z),
                          vec3(r_lens.d.x, r_lens.d.y, -r_lens.d.z),
                          r_lens.time, r_lens.medium_id);
    }
    return PBRT_F(1.0);
}

Float pbrt_realistic_trace_from_scene(const PbrtCamera *cam, Ray r_cam, Ray *r_out) {
    Float element_z = -realistic_lens_front_z(cam);
    Ray r_lens = ray_make(vec3(r_cam.o.x, r_cam.o.y, -r_cam.o.z),
                          vec3(r_cam.d.x, r_cam.d.y, -r_cam.d.z),
                          r_cam.time, r_cam.medium_id);

    for (i32 i = 0; i < cam->n_elements; ++i) {
        const PbrtLensElement *el = &cam->elements[i];
        Float t = PBRT_F(0.0);
        Vec3f n = vec3(0, 0, 1);
        bool is_stop = (el->curvature_radius == PBRT_F(0.0));
        if (is_stop) {
            if (r_lens.d.z == PBRT_F(0.0)) return PBRT_F(0.0);
            t = (element_z - r_lens.o.z) / r_lens.d.z;
            if (t < PBRT_F(0.0)) return PBRT_F(0.0);
        } else {
            Float z_center = element_z + el->curvature_radius;
            if (!realistic_intersect_sphere(el->curvature_radius, z_center, r_lens, &t, &n))
                return PBRT_F(0.0);
        }

        Vec3f p_hit = ray_at(r_lens, t);
        if (p_hit.x * p_hit.x + p_hit.y * p_hit.y > el->aperture_radius * el->aperture_radius)
            return PBRT_F(0.0);
        r_lens.o = p_hit;

        if (!is_stop) {
            Float eta_i = (i == 0 || cam->elements[i - 1].eta == PBRT_F(0.0))
                            ? PBRT_F(1.0)
                            : cam->elements[i - 1].eta;
            Float eta_t = (el->eta != PBRT_F(0.0)) ? el->eta : PBRT_F(1.0);
            Vec3f wt;
            if (!pbrt_refract(v3_norm(v3_neg(r_lens.d)), n, eta_t / eta_i, nullptr, &wt))
                return PBRT_F(0.0);
            r_lens.d = wt;
        }
        element_z += el->thickness;
    }

    if (r_out) {
        *r_out = ray_make(vec3(r_lens.o.x, r_lens.o.y, -r_lens.o.z),
                          vec3(r_lens.d.x, r_lens.d.y, -r_lens.d.z),
                          r_lens.time, r_lens.medium_id);
    }
    return PBRT_F(1.0);
}

static void realistic_cardinal_points(Ray r_in, Ray r_out, Float *pz, Float *fz) {
    Float tf = -r_out.o.x / r_out.d.x;
    *fz = -ray_at(r_out, tf).z;
    Float tp = (r_in.o.x - r_out.o.x) / r_out.d.x;
    *pz = -ray_at(r_out, tp).z;
}

static bool realistic_focus_thick_lens(PbrtCamera *cam, Float focus_distance) {
    Float x = PBRT_F(0.001) * cam->film->diagonal_m;
    Ray r_scene = ray_make(vec3(x, PBRT_F(0.0), realistic_lens_front_z(cam) + PBRT_F(1.0)),
                           vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(1.0)), PBRT_F(0.0), -1);
    Ray r_film;
    if (pbrt_realistic_trace_from_scene(cam, r_scene, &r_film) == PBRT_F(0.0)) return false;
    Float pz[2], fz[2];
    realistic_cardinal_points(r_scene, r_film, &pz[0], &fz[0]);

    r_film = ray_make(vec3(x, PBRT_F(0.0), realistic_lens_rear_z(cam) - PBRT_F(1.0)),
                      vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    if (pbrt_realistic_trace_from_film(cam, r_film, &r_scene) == PBRT_F(0.0)) return false;
    realistic_cardinal_points(r_film, r_scene, &pz[1], &fz[1]);

    Float f = fz[0] - pz[0];
    cam->focal_length_approx = f;
    Float z = -focus_distance;
    Float c = (pz[1] - z - pz[0]) * (pz[1] - z - PBRT_F(4.0) * f - pz[0]);
    if (c <= PBRT_F(0.0)) return false;
    Float delta = PBRT_F(0.5) * (pz[1] - z + pz[0] - cf_sqrt(c));
    cam->elements[cam->n_elements - 1].thickness += delta;
    return true;
}

static Bounds2f realistic_bound_exit_pupil(const PbrtCamera *cam, Float film_x0, Float film_x1) {
    Bounds2f pupil = bounds2f_empty();
    constexpr i32 n_samples = 65536;
    Float rear_r = realistic_rear_radius(cam);
    Float rear_z = realistic_lens_rear_z(cam);
    Bounds2f proj_rear = { vec2(-PBRT_F(1.5) * rear_r, -PBRT_F(1.5) * rear_r),
                           vec2( PBRT_F(1.5) * rear_r,  PBRT_F(1.5) * rear_r) };

    for (i32 i = 0; i < n_samples; ++i) {
        Vec3f p_film = vec3(cf_lerp(((Float)i + PBRT_F(0.5)) / (Float)n_samples, film_x0, film_x1), PBRT_F(0.0), PBRT_F(0.0));
        Float u0 = pbrt_radical_inverse(0, (u64)i);
        Float u1 = pbrt_radical_inverse(1, (u64)i);
        Vec2f p_rear2 = bounds2f_lerp(proj_rear, vec2(u0, u1));
        if (p_rear2.x >= pupil.pmin.x && p_rear2.x <= pupil.pmax.x &&
            p_rear2.y >= pupil.pmin.y && p_rear2.y <= pupil.pmax.y)
            continue;

        Vec3f p_rear = vec3(p_rear2.x, p_rear2.y, rear_z);
        Ray r = ray_make(p_film, v3_sub(p_rear, p_film), PBRT_F(0.0), -1);
        if (pbrt_realistic_trace_from_film(cam, r, nullptr) > PBRT_F(0.0)) {
            pupil.pmin = v2_min(pupil.pmin, p_rear2);
            pupil.pmax = v2_max(pupil.pmax, p_rear2);
        }
    }

    if (pupil.pmin.x > pupil.pmax.x || pupil.pmin.y > pupil.pmax.y)
        return pupil;

    Float expand = PBRT_F(2.0) * v2_len(bounds2f_diagonal(proj_rear)) / cf_sqrt((Float)n_samples);
    pupil.pmin.x -= expand;
    pupil.pmin.y -= expand;
    pupil.pmax.x += expand;
    pupil.pmax.y += expand;
    return pupil;
}

typedef struct {
    Vec3f p_pupil;
    Float   pdf;
    bool  valid;
} RealisticExitPupilSample;

static RealisticExitPupilSample realistic_sample_exit_pupil(const PbrtCamera *cam,
                                                            Vec2f p_film, Vec2f u_lens) {
    RealisticExitPupilSample out = { 0 };
    Float r_film = v2_len(p_film);
    Float half_diag = PBRT_F(0.5) * cam->film->diagonal_m;
    i32 r_idx = (half_diag > PBRT_F(0.0))
                    ? (i32)(r_film / half_diag * (Float)cam->n_exit_pupil_bins)
                    : 0;
    r_idx = i32_clamp(r_idx, 0, cam->n_exit_pupil_bins - 1);
    Bounds2f pb = cam->exit_pupil_bounds[r_idx];
    Float area = bounds2f_area(pb);
    if (area <= PBRT_F(0.0)) return out;

    Vec2f p_lens = bounds2f_lerp(pb, u_lens);
    Float sin_t = (r_film != PBRT_F(0.0)) ? (p_film.y / r_film) : PBRT_F(0.0);
    Float cos_t = (r_film != PBRT_F(0.0)) ? (p_film.x / r_film) : PBRT_F(1.0);
    out.p_pupil = vec3(cos_t * p_lens.x - sin_t * p_lens.y,
                       sin_t * p_lens.x + cos_t * p_lens.y,
                       realistic_lens_rear_z(cam));
    out.pdf = PBRT_F(1.0) / area;
    out.valid = true;
    return out;
}

bool pbrt_realistic_parse_lens_dat(const u8 *data, usize size, Float **out_params, i32 *out_n_floats) {
    if (!data || !out_params || !out_n_floats) return false;
    *out_params = nullptr;
    *out_n_floats = 0;

    i32 cap = 64;
    i32 n = 0;
    Float *vals = (Float *)sys_alloc((usize)cap * sizeof(Float));
    if (!vals) return false;

    /* Copy into null-terminated buffer so c_strtof never overreads */
    char *buf = (char *)sys_alloc(size + 1);
    if (!buf) {
        sys_free(vals);
        return false;
    }
    memcpy(buf, data, size);
    buf[size] = '\0';

    const char *p = buf;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') ++p;
        if (!*p) break;
        if (*p == '#') {
            while (*p && *p != '\n') ++p;
            continue;
        }
        const char *end = nullptr;
#ifdef PBRT_FLOAT_AS_DOUBLE
        Float v = c_strtod(p, &end);
#else
        Float v = c_strtof(p, &end);
#endif
        if (end == p) {
            /* Skip unrecognized token to next whitespace */
            while (*p && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') ++p;
            continue;
        }
        if (n == cap) {
            i32 ncap = cap * 2;
            Float *nv = (Float *)sys_realloc(vals, (usize)ncap * sizeof(Float));
            if (!nv) {
                sys_free(vals);
                sys_free(buf);
                return false;
            }
            vals = nv;
            cap = ncap;
        }
        vals[n++] = v;
        p = end;
    }

    sys_free(buf);
    if (n == 0 || (n % 4) != 0) {
        sys_free(vals);
        return false;
    }
    *out_params = vals;
    *out_n_floats = n;
    return true;
}

bool pbrt_camera_init_realistic_from_params(PbrtCamera *cam,
                                            const PbrtAnimatedTransform *render_from_camera,
                                            const PbrtFilm *film,
                                            Float shutter_open, Float shutter_close,
                                            i32 medium_id, const Float *lens_params, i32 n_floats,
                                            Float focus_distance, Float aperture_diameter_mm) {
    if (!cam || !film || !lens_params || n_floats < 4 || (n_floats % 4) != 0) return false;
    camera_init_base(cam, PBRT_CAM_REALISTIC, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);

    Float aspect = (Float)film->full_resolution.y / (Float)film->full_resolution.x;
    Float diag = film->diagonal_m;
    Float x = cf_sqrt((diag * diag) / (PBRT_F(1.0) + aspect * aspect));
    Float y = aspect * x;
    cam->physical_extent = (Bounds2f){ vec2(-PBRT_F(0.5) * x, -PBRT_F(0.5) * y), vec2(PBRT_F(0.5) * x, PBRT_F(0.5) * y) };

    i32 n_elem = n_floats / 4;
    cam->elements = (PbrtLensElement *)sys_alloc((usize)n_elem * sizeof(PbrtLensElement));
    if (!cam->elements) return false;
    cam->n_elements = n_elem;

    Float req_stop_d = (aperture_diameter_mm > PBRT_F(0.0)) ? (aperture_diameter_mm * PBRT_F(0.001)) : PBRT_INF;
    for (i32 i = 0; i < n_elem; ++i) {
        Float curv_r = lens_params[4 * i + 0] * PBRT_F(0.001);
        Float thick  = lens_params[4 * i + 1] * PBRT_F(0.001);
        Float eta    = lens_params[4 * i + 2];
        Float ap_d   = lens_params[4 * i + 3] * PBRT_F(0.001);
        if (curv_r == PBRT_F(0.0) && req_stop_d < ap_d)
            ap_d = req_stop_d;
        cam->elements[i] = (PbrtLensElement){ curv_r, thick, eta, PBRT_F(0.5) * ap_d };
    }

    if (focus_distance > PBRT_F(0.0)) {
        if (!realistic_focus_thick_lens(cam, focus_distance)) {
            pbrt_camera_destroy(cam);
            return false;
        }
    }

    constexpr i32 n_bins = 64;
    cam->exit_pupil_bounds = (Bounds2f *)sys_alloc((usize)n_bins * sizeof(Bounds2f));
    if (!cam->exit_pupil_bounds) {
        pbrt_camera_destroy(cam);
        return false;
    }
    cam->n_exit_pupil_bins = n_bins;
    for (i32 i = 0; i < n_bins; ++i) {
        Float r0 = (Float)i / (Float)n_bins * (PBRT_F(0.5) * diag);
        Float r1 = (Float)(i + 1) / (Float)n_bins * (PBRT_F(0.5) * diag);
        cam->exit_pupil_bounds[i] = realistic_bound_exit_pupil(cam, r0, r1);
    }

    camera_find_min_differentials(cam);
    return true;
}

bool pbrt_camera_init_realistic_from_file(PbrtCamera *cam,
                                          const PbrtAnimatedTransform *render_from_camera,
                                          const PbrtFilm *film,
                                          Float shutter_open, Float shutter_close,
                                          i32 medium_id, const char *lens_dat_path,
                                          Float focus_distance, Float aperture_diameter_mm) {
    if (!lens_dat_path) return false;
    usize sz = 0;
    u8 *data = sys_read_entire_file(lens_dat_path, &sz);
    if (!data) return false;
    Float *params = nullptr;
    i32 n_floats = 0;
    bool parsed = pbrt_realistic_parse_lens_dat(data, sz, &params, &n_floats);
    sys_free(data);
    if (!parsed) return false;
    bool ok = pbrt_camera_init_realistic_from_params(cam, render_from_camera, film,
                                                     shutter_open, shutter_close, medium_id,
                                                     params, n_floats, focus_distance,
                                                     aperture_diameter_mm);
    sys_free(params);
    return ok;
}

void pbrt_camera_destroy(PbrtCamera *cam) {
    if (!cam) return;
    sys_free(cam->elements);
    sys_free(cam->exit_pupil_bounds);
    memset(cam, 0, sizeof(*cam));
}

/* ---------------- Ray Generation & Differentials ---------------- */

Float pbrt_camera_generate_ray(const PbrtCamera *cam, PbrtCameraSample sample,
                             SampledWavelengths *swl, Ray *out_ray) {
    (void)swl;
    if (!cam || !out_ray) return PBRT_F(0.0);
    Float time = pbrt_camera_sample_time(cam, sample.time);

    switch (cam->kind) {
    case PBRT_CAM_PERSPECTIVE: {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, PBRT_F(0.0)));
        Ray r = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), v3_norm(p_cam), time, cam->medium_id);
        if (cam->lens_radius > PBRT_F(0.0)) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            Float ft = cam->focal_distance / r.d.z;
            Vec3f p_focus = ray_at(r, ft);
            r.o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            r.d = v3_norm(v3_sub(p_focus, r.o));
        }
        *out_ray = pbrt_anim_xf_ray(&cam->render_from_camera, r);
        return PBRT_F(1.0);
    }
    case PBRT_CAM_ORTHOGRAPHIC: {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, PBRT_F(0.0)));
        Ray r = ray_make(p_cam, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), time, cam->medium_id);
        if (cam->lens_radius > PBRT_F(0.0)) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            Float ft = cam->focal_distance / r.d.z;
            Vec3f p_focus = ray_at(r, ft);
            r.o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            r.d = v3_norm(v3_sub(p_focus, r.o));
        }
        *out_ray = pbrt_anim_xf_ray(&cam->render_from_camera, r);
        return PBRT_F(1.0);
    }
    case PBRT_CAM_SPHERICAL: {
        Vec2f uv = vec2(sample.p_film.x / (Float)cam->film->full_resolution.x,
                        sample.p_film.y / (Float)cam->film->full_resolution.y);
        Vec3f dir;
        if (cam->spherical_mapping == PBRT_SPHERICAL_EQUIRECTANGULAR) {
            Float theta = PBRT_PI * uv.y;
            Float phi = PBRT_F(2.0) * PBRT_PI * uv.x;
            Float st, ct;
            cf_sincos(theta, &st, &ct);
            dir = pbrt_spherical_direction(st, ct, phi);
        } else {
            uv = pbrt_wrap_equal_area_square(uv);
            dir = pbrt_equal_area_square_to_sphere(uv);
        }
        /* Match pbrt-v4 SphericalCamera: swap y and z */
        Float tmp = dir.y;
        dir.y = dir.z;
        dir.z = tmp;
        Ray r = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), dir, time, cam->medium_id);
        *out_ray = pbrt_anim_xf_ray(&cam->render_from_camera, r);
        return PBRT_F(1.0);
    }
    case PBRT_CAM_REALISTIC: {
        Vec2f s = vec2(sample.p_film.x / (Float)cam->film->full_resolution.x,
                       sample.p_film.y / (Float)cam->film->full_resolution.y);
        Vec2f p_film2 = bounds2f_lerp(cam->physical_extent, s);
        Vec3f p_film = vec3(-p_film2.x, p_film2.y, PBRT_F(0.0));

        RealisticExitPupilSample eps =
            realistic_sample_exit_pupil(cam, vec2(p_film.x, p_film.y), sample.p_lens);
        if (!eps.valid) return PBRT_F(0.0);

        Ray r_film = ray_make(p_film, v3_sub(eps.p_pupil, p_film), time, cam->medium_id);
        Ray r_cam;
        Float tr_w = pbrt_realistic_trace_from_film(cam, r_film, &r_cam);
        if (tr_w == PBRT_F(0.0)) return PBRT_F(0.0);

        r_cam.time = time;
        r_cam.medium_id = cam->medium_id;
        Ray r_ren = pbrt_anim_xf_ray(&cam->render_from_camera, r_cam);
        r_ren.d = v3_norm(r_ren.d);
        *out_ray = r_ren;

        Float cos_theta = v3_norm(r_film.d).z;
        Float c2 = cos_theta * cos_theta;
        Float rear_z = realistic_lens_rear_z(cam);
        return tr_w * (c2 * c2) / (eps.pdf * rear_z * rear_z);
    }
    }
    return PBRT_F(0.0);
}

Float pbrt_camera_generate_ray_diff(const PbrtCamera *cam, PbrtCameraSample sample,
                                  SampledWavelengths *swl, RayDiff *out_rd) {
    if (!cam || !out_rd) return PBRT_F(0.0);
    Float time = pbrt_camera_sample_time(cam, sample.time);

    if (cam->kind == PBRT_CAM_PERSPECTIVE) {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, PBRT_F(0.0)));
        RayDiff rd = { 0 };
        rd.ray = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), v3_norm(p_cam), time, cam->medium_id);
        if (cam->lens_radius > PBRT_F(0.0)) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            Float ft = cam->focal_distance / rd.ray.d.z;
            Vec3f p_focus = ray_at(rd.ray, ft);
            rd.ray.o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            rd.ray.d = v3_norm(v3_sub(p_focus, rd.ray.o));

            Vec3f dx = v3_norm(v3_add(p_cam, cam->dx_camera));
            Vec3f pf_x = v3_scale(dx, cam->focal_distance / dx.z);
            rd.rx_o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            rd.rx_d = v3_norm(v3_sub(pf_x, rd.rx_o));

            Vec3f dy = v3_norm(v3_add(p_cam, cam->dy_camera));
            Vec3f pf_y = v3_scale(dy, cam->focal_distance / dy.z);
            rd.ry_o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            rd.ry_d = v3_norm(v3_sub(pf_y, rd.ry_o));
        } else {
            rd.rx_o = rd.ry_o = rd.ray.o;
            rd.rx_d = v3_norm(v3_add(p_cam, cam->dx_camera));
            rd.ry_d = v3_norm(v3_add(p_cam, cam->dy_camera));
        }
        rd.has_diffs = true;
        *out_rd = pbrt_anim_xf_ray_diff(&cam->render_from_camera, rd);
        return PBRT_F(1.0);
    }

    if (cam->kind == PBRT_CAM_ORTHOGRAPHIC) {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, PBRT_F(0.0)));
        RayDiff rd = { 0 };
        rd.ray = ray_make(p_cam, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), time, cam->medium_id);
        if (cam->lens_radius > PBRT_F(0.0)) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            Float ft = cam->focal_distance / rd.ray.d.z;
            Vec3f p_focus = ray_at(rd.ray, ft);
            rd.ray.o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            rd.ray.d = v3_norm(v3_sub(p_focus, rd.ray.o));

            Vec3f pf_x = v3_add(v3_add(p_cam, cam->dx_camera), vec3(PBRT_F(0.0), PBRT_F(0.0), cam->focal_distance));
            rd.rx_o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            rd.rx_d = v3_norm(v3_sub(pf_x, rd.rx_o));

            Vec3f pf_y = v3_add(v3_add(p_cam, cam->dy_camera), vec3(PBRT_F(0.0), PBRT_F(0.0), cam->focal_distance));
            rd.ry_o = vec3(p_lens.x, p_lens.y, PBRT_F(0.0));
            rd.ry_d = v3_norm(v3_sub(pf_y, rd.ry_o));
        } else {
            rd.rx_o = v3_add(rd.ray.o, cam->dx_camera);
            rd.ry_o = v3_add(rd.ray.o, cam->dy_camera);
            rd.rx_d = rd.ry_d = rd.ray.d;
        }
        rd.has_diffs = true;
        *out_rd = pbrt_anim_xf_ray_diff(&cam->render_from_camera, rd);
        return PBRT_F(1.0);
    }

    /* Generic finite-difference ray differential (Spherical & Realistic, exact pbrt-v4) */
    Ray base_ray;
    Float w = pbrt_camera_generate_ray(cam, sample, swl, &base_ray);
    if (w <= PBRT_F(0.0)) return PBRT_F(0.0);

    RayDiff rd = { 0 };
    rd.ray = base_ray;
    bool got_x = false, got_y = false;
    static const Float eps_list[2] = { PBRT_F(0.05), -PBRT_F(0.05) };

    for (i32 k = 0; k < 2; ++k) {
        Float eps = eps_list[k];
        PbrtCameraSample sh = sample;
        sh.p_film.x += eps;
        Ray rx;
        if (pbrt_camera_generate_ray(cam, sh, swl, &rx) > PBRT_F(0.0)) {
            rd.rx_o = v3_add(base_ray.o, v3_scale(v3_sub(rx.o, base_ray.o), PBRT_F(1.0) / eps));
            rd.rx_d = v3_add(base_ray.d, v3_scale(v3_sub(rx.d, base_ray.d), PBRT_F(1.0) / eps));
            got_x = true;
            break;
        }
    }
    for (i32 k = 0; k < 2; ++k) {
        Float eps = eps_list[k];
        PbrtCameraSample sh = sample;
        sh.p_film.y += eps;
        Ray ry;
        if (pbrt_camera_generate_ray(cam, sh, swl, &ry) > PBRT_F(0.0)) {
            rd.ry_o = v3_add(base_ray.o, v3_scale(v3_sub(ry.o, base_ray.o), PBRT_F(1.0) / eps));
            rd.ry_d = v3_add(base_ray.d, v3_scale(v3_sub(ry.d, base_ray.d), PBRT_F(1.0) / eps));
            got_y = true;
            break;
        }
    }
    rd.has_diffs = got_x && got_y;
    *out_rd = rd;
    return w;
}

/* ---------------- We / PDF_We / SampleWi (for BDPT / LightPath / MLT) ---------------- */

SampledSpectrum pbrt_camera_we(const PbrtCamera *cam, Ray ray, Vec2f *out_p_raster) {
    if (!cam || cam->kind != PBRT_CAM_PERSPECTIVE) return spec_zero();

    Vec3f cam_fwd = pbrt_anim_xf_vec(&cam->render_from_camera, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), ray.time);
    Float cos_theta = v3_dot(ray.d, cam_fwd);
    if (cos_theta <= cam->cos_total_width) return spec_zero();

    Float t_focus = (cam->lens_radius > PBRT_F(0.0) ? cam->focal_distance : PBRT_F(1.0)) / cos_theta;
    Vec3f p_focus = ray_at(ray, t_focus);
    Vec3f p_cam = pbrt_anim_xf_inv_point(&cam->render_from_camera, p_focus, ray.time);
    Vec3f p_raster = xf_inv_point(&cam->camera_from_raster, p_cam);

    if (out_p_raster) *out_p_raster = vec2(p_raster.x, p_raster.y);

    Bounds2f sb = pbrt_film_sample_bounds(cam->film);
    if (p_raster.x < sb.pmin.x || p_raster.x > sb.pmax.x ||
        p_raster.y < sb.pmin.y || p_raster.y > sb.pmax.y)
        return spec_zero();

    Float lens_area = (cam->lens_radius != PBRT_F(0.0)) ? (PBRT_PI * cam->lens_radius * cam->lens_radius) : PBRT_F(1.0);
    Float c2 = cos_theta * cos_theta;
    return spec_splat(PBRT_F(1.0) / (cam->area_z1 * lens_area * c2 * c2));
}

void pbrt_camera_pdf_we(const PbrtCamera *cam, Ray ray, Float *out_pdf_pos, Float *out_pdf_dir) {
    if (out_pdf_pos) *out_pdf_pos = PBRT_F(0.0);
    if (out_pdf_dir) *out_pdf_dir = PBRT_F(0.0);
    if (!cam || cam->kind != PBRT_CAM_PERSPECTIVE) return;

    Vec3f cam_fwd = pbrt_anim_xf_vec(&cam->render_from_camera, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), ray.time);
    Float cos_theta = v3_dot(ray.d, cam_fwd);
    if (cos_theta <= cam->cos_total_width) return;

    Float t_focus = (cam->lens_radius > PBRT_F(0.0) ? cam->focal_distance : PBRT_F(1.0)) / cos_theta;
    Vec3f p_focus = ray_at(ray, t_focus);
    Vec3f p_cam = pbrt_anim_xf_inv_point(&cam->render_from_camera, p_focus, ray.time);
    Vec3f p_raster = xf_inv_point(&cam->camera_from_raster, p_cam);

    Bounds2f sb = pbrt_film_sample_bounds(cam->film);
    if (p_raster.x < sb.pmin.x || p_raster.x > sb.pmax.x ||
        p_raster.y < sb.pmin.y || p_raster.y > sb.pmax.y)
        return;

    Float lens_area = (cam->lens_radius != PBRT_F(0.0)) ? (PBRT_PI * cam->lens_radius * cam->lens_radius) : PBRT_F(1.0);
    if (out_pdf_pos) *out_pdf_pos = PBRT_F(1.0) / lens_area;
    if (out_pdf_dir) *out_pdf_dir = PBRT_F(1.0) / (cam->area_z1 * cos_theta * cos_theta * cos_theta);
}

bool pbrt_camera_sample_wi(const PbrtCamera *cam, Vec3f p_ref, Vec3f n_ref,
                           Float time, Vec2f u, PbrtCameraWiSample *out_sample) {
    (void)n_ref;
    if (!cam || !out_sample || cam->kind != PBRT_CAM_PERSPECTIVE) return false;

    Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(u), cam->lens_radius);
    Vec3f p_lens_ren = pbrt_anim_xf_point(&cam->render_from_camera,
                                          vec3(p_lens.x, p_lens.y, PBRT_F(0.0)), time);
    Vec3f n_lens = v3_norm(pbrt_anim_xf_vec(&cam->render_from_camera,
                                            vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), time));

    Vec3f wi = v3_sub(p_lens_ren, p_ref);
    Float dist = v3_len(wi);
    if (dist <= PBRT_F(0.0)) return false;
    wi = v3_div(wi, dist);

    Float lens_area = (cam->lens_radius != PBRT_F(0.0)) ? (PBRT_PI * cam->lens_radius * cam->lens_radius) : PBRT_F(1.0);
    Float abs_cos = v3_abs_dot(n_lens, wi);
    if (abs_cos <= PBRT_F(0.0)) return false;
    Float pdf = (dist * dist) / (abs_cos * lens_area);

    Vec2f p_raster = vec2(PBRT_F(0.0), PBRT_F(0.0));
    Ray cam_ray = ray_make(p_lens_ren, v3_neg(wi), time, cam->medium_id);
    SampledSpectrum Wi = pbrt_camera_we(cam, cam_ray, &p_raster);
    if (spec_is_zero(Wi)) return false;

    out_sample->Wi = Wi;
    out_sample->wi = wi;
    out_sample->pdf = pdf;
    out_sample->p_raster = p_raster;
    out_sample->p_lens = p_lens_ren;
    out_sample->n_lens = n_lens;
    out_sample->time = time;
    out_sample->medium_id = cam->medium_id;
    return true;
}

/* ---------------- Approximate_dp_dxy & ComputeDifferentials ---------------- */

void pbrt_camera_approximate_dp_dxy(const PbrtCamera *cam, Vec3f p, Vec3f n,
                                    Float time, i32 spp, Vec3f *dpdx, Vec3f *dpdy) {
    if (!cam || !dpdx || !dpdy) return;
    Vec3f p_cam = pbrt_anim_xf_inv_point(&cam->render_from_camera, p, time);
    // pbrt_transform_rotate_from_to normalizes its inputs.
    Transform down_z = pbrt_transform_rotate_from_to(p_cam, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
    Vec3f p_dz = xf_point(&down_z, p_cam);
    Vec3f n_cam = pbrt_anim_xf_inv_normal(&cam->render_from_camera, n, time);
    Vec3f n_dz = xf_normal(&down_z, n_cam);
    Float d = n_dz.z * p_dz.z;

    Vec3f x_o = cam->min_pos_diff_x;
    Vec3f x_d = v3_add(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), cam->min_dir_diff_x);
    Float denom_x = v3_dot_normal(x_d, n_dz);
    Float tx = (denom_x != PBRT_F(0.0)) ? (-(v3_dot_normal(x_o, n_dz) - d) / denom_x) : PBRT_F(0.0);

    Vec3f y_o = cam->min_pos_diff_y;
    Vec3f y_d = v3_add(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), cam->min_dir_diff_y);
    Float denom_y = v3_dot_normal(y_d, n_dz);
    Float ty = (denom_y != PBRT_F(0.0)) ? (-(v3_dot_normal(y_o, n_dz) - d) / denom_y) : PBRT_F(0.0);

    Vec3f px = v3_add(x_o, v3_scale(x_d, tx));
    Vec3f py = v3_add(y_o, v3_scale(y_d, ty));

    Float spp_scale = (spp > 1) ? cf_max(PBRT_F(0.125), PBRT_F(1.0) / cf_sqrt((Float)spp)) : PBRT_F(1.0);
    *dpdx = v3_scale(pbrt_anim_xf_vec(&cam->render_from_camera,
                                      xf_inv_vec(&down_z, v3_sub(px, p_dz)), time),
                     spp_scale);
    *dpdy = v3_scale(pbrt_anim_xf_vec(&cam->render_from_camera,
                                      xf_inv_vec(&down_z, v3_sub(py, p_dz)), time),
                     spp_scale);
}

void pbrt_si_compute_differentials(SurfaceInteraction *si, const RayDiff *rd,
                                   const PbrtCamera *cam, i32 spp) {
    if (!si) return;
    if (rd && rd->has_diffs && v3_dot_normal(rd->rx_d, si->n) != PBRT_F(0.0) &&
        v3_dot_normal(rd->ry_d, si->n) != PBRT_F(0.0)) {
        Float d = -v3_dot_normal(si->p, si->n);
        Float tx = (-v3_dot_normal(rd->rx_o, si->n) - d) / v3_dot_normal(rd->rx_d, si->n);
        Vec3f px = v3_add(rd->rx_o, v3_scale(rd->rx_d, tx));
        Float ty = (-v3_dot_normal(rd->ry_o, si->n) - d) / v3_dot_normal(rd->ry_d, si->n);
        Vec3f py = v3_add(rd->ry_o, v3_scale(rd->ry_d, ty));
        si->dpdx = v3_sub(px, si->p);
        si->dpdy = v3_sub(py, si->p);
    } else if (cam) {
        pbrt_camera_approximate_dp_dxy(cam, si->p, si->n, si->time, spp, &si->dpdx, &si->dpdy);
    } else {
        si->dpdx = si->dpdy = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    }

    Float ata00 = v3_dot(si->dpdu, si->dpdu);
    Float ata01 = v3_dot(si->dpdu, si->dpdv);
    Float ata11 = v3_dot(si->dpdv, si->dpdv);
    Float det = pbrt_diff_of_products(ata00, ata11, ata01, ata01);
    Float inv_det = (det != PBRT_F(0.0)) ? (PBRT_F(1.0) / det) : PBRT_F(0.0);
    if (!cf_isfinite(inv_det)) inv_det = PBRT_F(0.0);

    Float atb0x = v3_dot(si->dpdu, si->dpdx);
    Float atb1x = v3_dot(si->dpdv, si->dpdx);
    Float atb0y = v3_dot(si->dpdu, si->dpdy);
    Float atb1y = v3_dot(si->dpdv, si->dpdy);

    Float dudx = pbrt_diff_of_products(ata11, atb0x, ata01, atb1x) * inv_det;
    Float dvdx = pbrt_diff_of_products(ata00, atb1x, ata01, atb0x) * inv_det;
    Float dudy = pbrt_diff_of_products(ata11, atb0y, ata01, atb1y) * inv_det;
    Float dvdy = pbrt_diff_of_products(ata00, atb1y, ata01, atb0y) * inv_det;

    si->dudx = cf_isfinite(dudx) ? cf_clamp(dudx, -PBRT_F(1e8), PBRT_F(1e8)) : PBRT_F(0.0);
    si->dvdx = cf_isfinite(dvdx) ? cf_clamp(dvdx, -PBRT_F(1e8), PBRT_F(1e8)) : PBRT_F(0.0);
    si->dudy = cf_isfinite(dudy) ? cf_clamp(dudy, -PBRT_F(1e8), PBRT_F(1e8)) : PBRT_F(0.0);
    si->dvdy = cf_isfinite(dvdy) ? cf_clamp(dvdy, -PBRT_F(1e8), PBRT_F(1e8)) : PBRT_F(0.0);
}
