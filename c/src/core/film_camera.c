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
 * Internal Atomic Helpers & Case-Insensitive Suffix Check
 * ============================================================================ */

PBRT_INLINE void sys_atomic_add_f64(_Atomic u64 *addr, f64 delta) {
    if (delta == 0.0) return;
    u64 old_u = atomic_load_explicit(addr, memory_order_relaxed);
    for (;;) {
        f64 nv = u64_to_f64(old_u) + delta;
        u64 new_u = f64_to_u64(nv);
        if (atomic_compare_exchange_weak_explicit(addr, &old_u, new_u,
                                                  memory_order_relaxed, memory_order_relaxed))
            return;
    }
}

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
    return (PbrtQuaternion){ { 0.0f, 0.0f, 0.0f }, 1.0f };
}

f32 pbrt_quat_dot(PbrtQuaternion a, PbrtQuaternion b) {
    return v3_dot(a.v, b.v) + a.w * b.w;
}

PbrtQuaternion pbrt_quat_norm(PbrtQuaternion q) {
    f32 l = c_sqrtf(pbrt_quat_dot(q, q));
    if (l <= 0.0f) return pbrt_quat_identity();
    f32 inv = 1.0f / l;
    return (PbrtQuaternion){ v3_scale(q.v, inv), q.w * inv };
}

PbrtQuaternion pbrt_quat_slerp(f32 t, PbrtQuaternion q1, PbrtQuaternion q2) {
    f32 cos_theta = pbrt_quat_dot(q1, q2);
    if (cos_theta < 0.0f) {
        q2.v = v3_neg(q2.v);
        q2.w = -q2.w;
        cos_theta = -cos_theta;
    }
    if (cos_theta > 0.9995f) {
        PbrtQuaternion q = {
            v3_add(v3_scale(q1.v, 1.0f - t), v3_scale(q2.v, t)),
            (1.0f - t) * q1.w + t * q2.w
        };
        return pbrt_quat_norm(q);
    }
    f32 theta = c_safe_acosf(cos_theta);
    f32 thetap = theta * t;
    PbrtQuaternion qperp = {
        v3_sub(q2.v, v3_scale(q1.v, cos_theta)),
        q2.w - q1.w * cos_theta
    };
    qperp = pbrt_quat_norm(qperp);
    f32 s, c;
    c_sincosf(thetap, &s, &c);
    return (PbrtQuaternion){
        v3_add(v3_scale(q1.v, c), v3_scale(qperp.v, s)),
        q1.w * c + qperp.w * s
    };
}

PbrtQuaternion pbrt_quat_from_transform(const Transform *xf) {
    const Mat4 *m = &xf->m;
    f32 trace = m->m[0][0] + m->m[1][1] + m->m[2][2];
    PbrtQuaternion quat;
    if (trace > 0.0f) {
        f32 s = c_sqrtf(trace + 1.0f);
        quat.w = s * 0.5f;
        s = 0.5f / s;
        quat.v.x = (m->m[2][1] - m->m[1][2]) * s;
        quat.v.y = (m->m[0][2] - m->m[2][0]) * s;
        quat.v.z = (m->m[1][0] - m->m[0][1]) * s;
    } else {
        static const i32 nxt[3] = { 1, 2, 0 };
        f32 q[3];
        i32 i = 0;
        if (m->m[1][1] > m->m[0][0]) i = 1;
        if (m->m[2][2] > m->m[i][i]) i = 2;
        i32 j = nxt[i];
        i32 k = nxt[j];
        f32 s = c_safe_sqrtf((m->m[i][i] - (m->m[j][j] + m->m[k][k])) + 1.0f);
        q[i] = s * 0.5f;
        if (s != 0.0f) s = 0.5f / s;
        quat.w = (m->m[k][j] - m->m[j][k]) * s;
        q[j] = (m->m[j][i] + m->m[i][j]) * s;
        q[k] = (m->m[k][i] + m->m[i][k]) * s;
        quat.v = vec3(q[0], q[1], q[2]);
    }
    return pbrt_quat_norm(quat);
}

Transform pbrt_transform_from_quat(PbrtQuaternion q) {
    q = pbrt_quat_norm(q);
    f32 xx = q.v.x * q.v.x, yy = q.v.y * q.v.y, zz = q.v.z * q.v.z;
    f32 xy = q.v.x * q.v.y, xz = q.v.x * q.v.z, yz = q.v.y * q.v.z;
    f32 wx = q.w * q.v.x,   wy = q.w * q.v.y,   wz = q.w * q.v.z;

    Mat4 m = mat4_identity();
    m.m[0][0] = 1.0f - 2.0f * (yy + zz);
    m.m[0][1] = 2.0f * (xy - wz);
    m.m[0][2] = 2.0f * (xz + wy);
    m.m[1][0] = 2.0f * (xy + wz);
    m.m[1][1] = 1.0f - 2.0f * (xx + zz);
    m.m[1][2] = 2.0f * (yz - wx);
    m.m[2][0] = 2.0f * (xz - wy);
    m.m[2][1] = 2.0f * (yz + wx);
    m.m[2][2] = 1.0f - 2.0f * (xx + yy);

    return (Transform){ m, mat4_transpose(m), false };
}

void pbrt_transform_decompose(const Transform *xf, Vec3f *T, Mat4 *R, Mat4 *S) {
    T->x = xf->m.m[0][3];
    T->y = xf->m.m[1][3];
    T->z = xf->m.m[2][3];

    Mat4 M = xf->m;
    for (i32 i = 0; i < 3; ++i)
        M.m[i][3] = M.m[3][i] = 0.0f;
    M.m[3][3] = 1.0f;

    /* Polar decomposition R_{k+1} = 0.5 * (R_k + (R_k^T)^{-1}) */
    *R = M;
    f32 norm = 0.0f;
    i32 count = 0;
    do {
        Mat4 Rt = mat4_transpose(*R);
        Mat4 Rit;
        if (!mat4_inverse(Rt, &Rit)) break;
        Mat4 Rnext;
        for (i32 i = 0; i < 4; ++i)
            for (i32 j = 0; j < 4; ++j)
                Rnext.m[i][j] = 0.5f * (R->m[i][j] + Rit.m[i][j]);
        norm = 0.0f;
        for (i32 i = 0; i < 3; ++i) {
            f32 n = c_fabsf(R->m[i][0] - Rnext.m[i][0]) +
                    c_fabsf(R->m[i][1] - Rnext.m[i][1]) +
                    c_fabsf(R->m[i][2] - Rnext.m[i][2]);
            norm = f32_max(norm, n);
        }
        *R = Rnext;
    } while (++count < 100 && norm > 1e-4f);

    /* Ensure proper rotation (det(R) > 0) so quaternion extraction is valid on reflections */
    if (mat4_det3x3(*R) < 0.0f) {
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
    if (c_fabsf(from.x) < 0.72f && c_fabsf(to.x) < 0.72f)
        refl = vec3(1.0f, 0.0f, 0.0f);
    else if (c_fabsf(from.y) < 0.72f && c_fabsf(to.y) < 0.72f)
        refl = vec3(0.0f, 1.0f, 0.0f);
    else
        refl = vec3(0.0f, 0.0f, 1.0f);

    Vec3f u = v3_sub(refl, from);
    Vec3f v = v3_sub(refl, to);
    f32 uu = v3_dot(u, u);
    f32 vv = v3_dot(v, v);
    if (uu < 1e-12f || vv < 1e-12f) return xf_identity();
    f32 uv = v3_dot(u, v);

    f32 ua[3] = { u.x, u.y, u.z };
    f32 va[3] = { v.x, v.y, v.z };
    Mat4 r = mat4_identity();
    for (i32 i = 0; i < 3; ++i) {
        for (i32 j = 0; j < 3; ++j) {
            r.m[i][j] = ((i == j) ? 1.0f : 0.0f) -
                        (2.0f / uu) * ua[i] * ua[j] -
                        (2.0f / vv) * va[i] * va[j] +
                        (4.0f * uv / (uu * vv)) * va[i] * ua[j];
        }
    }
    return (Transform){ r, mat4_transpose(r), false };
}

PbrtAnimatedTransform pbrt_anim_xf_static(Transform xf) {
    PbrtAnimatedTransform at = { 0 };
    at.start_xf = xf;
    at.end_xf = xf;
    at.start_time = 0.0f;
    at.end_time = 1.0f;
    at.is_animated = false;
    at.has_rotation = false;
    return at;
}

PbrtAnimatedTransform pbrt_anim_xf_make(Transform xf0, f32 t0, Transform xf1, f32 t1) {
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

    if (pbrt_quat_dot(at.R[0], at.R[1]) < 0.0f) {
        at.R[1].v = v3_neg(at.R[1].v);
        at.R[1].w = -at.R[1].w;
    }
    at.has_rotation = pbrt_quat_dot(at.R[0], at.R[1]) < 0.9995f;
    return at;
}

Transform pbrt_anim_xf_interpolate(const PbrtAnimatedTransform *at, f32 time) {
    if (!at->is_animated || time <= at->start_time) return at->start_xf;
    if (time >= at->end_time) return at->end_xf;

    f32 dt = (time - at->start_time) / (at->end_time - at->start_time);
    Vec3f trans = v3_lerp(dt, at->T[0], at->T[1]);
    PbrtQuaternion rot = pbrt_quat_slerp(dt, at->R[0], at->R[1]);

    Mat4 scale_m;
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            scale_m.m[i][j] = f32_lerp(dt, at->S[0].m[i][j], at->S[1].m[i][j]);

    Transform Txf = xf_translate(trans);
    Transform Rxf = pbrt_transform_from_quat(rot);
    Transform Sxf = xf_from_mat4(scale_m);
    return xf_compose(Txf, xf_compose(Rxf, Sxf));
}

Vec3f pbrt_anim_xf_point(const PbrtAnimatedTransform *at, Vec3f p, f32 time) {
    if (!at->is_animated || time <= at->start_time) return xf_point(&at->start_xf, p);
    if (time >= at->end_time) return xf_point(&at->end_xf, p);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_point(&t, p);
}

Vec3f pbrt_anim_xf_inv_point(const PbrtAnimatedTransform *at, Vec3f p, f32 time) {
    if (!at->is_animated || time <= at->start_time) return xf_inv_point(&at->start_xf, p);
    if (time >= at->end_time) return xf_inv_point(&at->end_xf, p);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_inv_point(&t, p);
}

Vec3f pbrt_anim_xf_vec(const PbrtAnimatedTransform *at, Vec3f v, f32 time) {
    if (!at->is_animated || time <= at->start_time) return xf_vec(&at->start_xf, v);
    if (time >= at->end_time) return xf_vec(&at->end_xf, v);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_vec(&t, v);
}

Vec3f pbrt_anim_xf_inv_vec(const PbrtAnimatedTransform *at, Vec3f v, f32 time) {
    if (!at->is_animated || time <= at->start_time) return xf_inv_vec(&at->start_xf, v);
    if (time >= at->end_time) return xf_inv_vec(&at->end_xf, v);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_inv_vec(&t, v);
}

Vec3f pbrt_anim_xf_normal(const PbrtAnimatedTransform *at, Vec3f n, f32 time) {
    if (!at->is_animated || time <= at->start_time) return xf_normal(&at->start_xf, n);
    if (time >= at->end_time) return xf_normal(&at->end_xf, n);
    Transform t = pbrt_anim_xf_interpolate(at, time);
    return xf_normal(&t, n);
}

Vec3f pbrt_anim_xf_inv_normal(const PbrtAnimatedTransform *at, Vec3f n, f32 time) {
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

Bounds3f pbrt_anim_xf_motion_bounds(const PbrtAnimatedTransform *at, Bounds3f b) {
    if (!at->is_animated) return xf_bounds(&at->start_xf, b);
    if (!at->has_rotation)
        return bounds3f_union(xf_bounds(&at->start_xf, b), xf_bounds(&at->end_xf, b));

    Bounds3f out = bounds3f_empty();
    constexpr i32 n_steps = 64;
    for (i32 i = 0; i <= n_steps; ++i) {
        f32 t = f32_lerp((f32)i / (f32)n_steps, at->start_time, at->end_time);
        Transform xf = pbrt_anim_xf_interpolate(at, t);
        out = bounds3f_union(out, xf_bounds(&xf, b));
    }
    return out;
}

/* ============================================================================
 * 2. Pixel Filters & FilterSampler
 * ============================================================================ */

static f32 gaussian_1d(f32 x, f32 sigma) {
    return c_expf(-(x * x) / (2.0f * sigma * sigma)) / (c_sqrtf(2.0f * PBRT_PI) * sigma);
}

static f32 gaussian_integral_1d(f32 x0, f32 x1, f32 sigma) {
    f32 denom = PBRT_SQRT2 * sigma;
    return 0.5f * (c_erff(x1 / denom) - c_erff(x0 / denom));
}

static f32 mitchell_1d(f32 x, f32 B, f32 C) {
    x = c_fabsf(x);
    if (x <= 1.0f) {
        return ((12.0f - 9.0f * B - 6.0f * C) * x * x * x +
                (-18.0f + 12.0f * B + 6.0f * C) * x * x +
                (6.0f - 2.0f * B)) * (1.0f / 6.0f);
    }
    if (x <= 2.0f) {
        return ((-B - 6.0f * C) * x * x * x +
                (6.0f * B + 30.0f * C) * x * x +
                (-12.0f * B - 48.0f * C) * x +
                (8.0f * B + 24.0f * C)) * (1.0f / 6.0f);
    }
    return 0.0f;
}

static f32 sinc(f32 x) {
    f32 px = PBRT_PI * x;
    return 1.0f - px * px == 1.0f ? 1.0f : c_sinf(px) / px;
}

static f32 lanczos_sinc_1d(f32 x, f32 radius, f32 tau) {
    return c_fabsf(x) > radius ? 0.0f : sinc(x) * sinc(x / tau);
}

static f32 sample_tent_1d(f32 u, f32 r) {
    if (u < 0.5f) {
        f32 u2 = 2.0f * u;
        return -r + r * pbrt_sample_linear(u2, 0.0f, 1.0f);
    }
    f32 u2 = 2.0f * (u - 0.5f);
    return r * pbrt_sample_linear(u2, 1.0f, 0.0f);
}

static void filter_build_sampler(PbrtFilter *f) {
    f->has_sampler = false;
    i32 nx = i32_clamp((i32)(32.0f * f->radius.x), 32, 256);
    i32 ny = i32_clamp((i32)(32.0f * f->radius.y), 32, 256);
    Bounds2f dom = { vec2(-f->radius.x, -f->radius.y), vec2(f->radius.x, f->radius.y) };

    f32 *vals = (f32 *)sys_alloc((usize)nx * (usize)ny * sizeof(f32));
    if (!vals) return;

    for (i32 y = 0; y < ny; ++y) {
        f32 ty = ((f32)y + 0.5f) / (f32)ny;
        for (i32 x = 0; x < nx; ++x) {
            f32 tx = ((f32)x + 0.5f) / (f32)nx;
            Vec2f p = bounds2f_lerp(dom, vec2(tx, ty));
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
    f->integral = 4.0f * radius.x * radius.y;
    f->has_sampler = false;
}

void pbrt_filter_init_triangle(PbrtFilter *f, Vec2f radius) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_TRIANGLE;
    f->radius = radius;
    f->integral = radius.x * radius.x * radius.y * radius.y;
    f->has_sampler = false;
}

void pbrt_filter_init_gaussian(PbrtFilter *f, Vec2f radius, f32 sigma) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_GAUSSIAN;
    f->radius = radius;
    f->sigma = sigma > 0.0f ? sigma : 0.5f;
    f->exp_x = gaussian_1d(radius.x, f->sigma);
    f->exp_y = gaussian_1d(radius.y, f->sigma);
    f32 ix = gaussian_integral_1d(-radius.x, radius.x, f->sigma) - 2.0f * radius.x * f->exp_x;
    f32 iy = gaussian_integral_1d(-radius.y, radius.y, f->sigma) - 2.0f * radius.y * f->exp_y;
    f->integral = ix * iy;
    filter_build_sampler(f);
}

void pbrt_filter_init_mitchell(PbrtFilter *f, Vec2f radius, f32 b, f32 c) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_MITCHELL;
    f->radius = radius;
    f->b = b;
    f->c = c;
    f->integral = 0.25f * radius.x * radius.y;
    filter_build_sampler(f);
}

void pbrt_filter_init_lanczos(PbrtFilter *f, Vec2f radius, f32 tau) {
    memset(f, 0, sizeof(*f));
    f->kind = PBRT_FILTER_LANCZOS_SINC;
    f->radius = radius;
    f->tau = tau > 0.0f ? tau : 3.0f;

    /* LanczosSincFilter::Integral. Draw y first as in the GCC reference
     * and C#; do not depend on the order of evaluation of arguments. */
    PbrtRNG rng = pbrt_rng_default();
    f32 sum = 0.0f;
    for (i32 y = 0; y < 64; ++y) {
        for (i32 x = 0; x < 64; ++x) {
            f32 uy = ((f32)y + pbrt_rng_f32(&rng)) / 64.0f;
            f32 ux = ((f32)x + pbrt_rng_f32(&rng)) / 64.0f;
            Vec2f p = vec2(f32_lerp(ux, -radius.x, radius.x),
                           f32_lerp(uy, -radius.y, radius.y));
            sum += pbrt_filter_eval(f, p);
        }
    }
    f->integral = sum / 4096.0f * (2.0f * radius.x * 2.0f * radius.y);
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

f32 pbrt_filter_eval(const PbrtFilter *f, Vec2f p) {
    switch (f->kind) {
    case PBRT_FILTER_BOX:
        return (c_fabsf(p.x) <= f->radius.x && c_fabsf(p.y) <= f->radius.y) ? 1.0f : 0.0f;
    case PBRT_FILTER_TRIANGLE:
        return f32_max(0.0f, f->radius.x - c_fabsf(p.x)) *
               f32_max(0.0f, f->radius.y - c_fabsf(p.y));
    case PBRT_FILTER_GAUSSIAN:
        return f32_max(0.0f, gaussian_1d(p.x, f->sigma) - f->exp_x) *
               f32_max(0.0f, gaussian_1d(p.y, f->sigma) - f->exp_y);
    case PBRT_FILTER_MITCHELL:
        return mitchell_1d(2.0f * p.x / f->radius.x, f->b, f->c) *
               mitchell_1d(2.0f * p.y / f->radius.y, f->b, f->c);
    case PBRT_FILTER_LANCZOS_SINC:
        return lanczos_sinc_1d(p.x, f->radius.x, f->tau) *
               lanczos_sinc_1d(p.y, f->radius.y, f->tau);
    }
    return 0.0f;
}

f32 pbrt_filter_integral(const PbrtFilter *f) {
    return f ? f->integral : 1.0f;
}

PbrtFilterSample pbrt_filter_sample(const PbrtFilter *f, Vec2f u) {
    if (!f) return (PbrtFilterSample){ vec2(0.0f, 0.0f), 1.0f };
    if (f->kind == PBRT_FILTER_BOX) {
        return (PbrtFilterSample){
            vec2(f32_lerp(u.x, -f->radius.x, f->radius.x),
                 f32_lerp(u.y, -f->radius.y, f->radius.y)),
            1.0f
        };
    }
    if (f->kind == PBRT_FILTER_TRIANGLE) {
        return (PbrtFilterSample){
            vec2(sample_tent_1d(u.x, f->radius.x), sample_tent_1d(u.y, f->radius.y)),
            1.0f
        };
    }
    if (f->has_sampler) {
        f32 pdf = 0.0f;
        Point2i pi = { 0, 0 };
        Vec2f p = pbrt_pc2d_sample(&f->sampler.dist, u, &pdf, &pi);
        f32 fval = f->sampler.f[(usize)pi.y * (usize)f->sampler.nx + (usize)pi.x];
        f32 w = (pdf > 0.0f) ? (fval / pdf) : 0.0f;
        return (PbrtFilterSample){ p, w };
    }
    return (PbrtFilterSample){ vec2(0.0f, 0.0f), 1.0f };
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
        .diagonal_mm = 35.0f,
        .sensor_name = "cie1931",
        .colorspace_id = PBRT_CS_SRGB,
        .whitebalance = 0.0f,
        .iso = 100.0f,
        .exposure_time = 1.0f,
        .scale = 1.0f,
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

    f32 diag_mm = cfg->diagonal_mm > 0.0f ? cfg->diagonal_mm : 35.0f;
    film->diagonal_m = diag_mm * 0.001f;

    if (filter) {
        pbrt_filter_clone(&film->filter, filter);
    } else {
        pbrt_filter_init_gaussian(&film->filter, vec2(1.5f, 1.5f), 0.5f);
    }
    film->filter_integral = pbrt_filter_integral(&film->filter);
    if (film->filter_integral == 0.0f) film->filter_integral = 1.0f;

    film->colorspace = pbrt_colorspace_get(cfg->colorspace_id);
    f32 iso = cfg->iso > 0.0f ? cfg->iso : 100.0f;
    f32 exp_t = cfg->exposure_time > 0.0f ? cfg->exposure_time : 1.0f;
    f32 sc = cfg->scale > 0.0f ? cfg->scale : 1.0f;
    f32 imaging_ratio = exp_t * (iso / 100.0f) * sc;
    const char *sname = (cfg->sensor_name && cfg->sensor_name[0]) ? cfg->sensor_name : "cie1931";

    if (!pbrt_pixel_sensor_init(&film->sensor, sname, film->colorspace, cfg->whitebalance,
                                imaging_ratio)) {
        pbrt_filter_destroy(&film->filter);
        return false;
    }

    film->output_rgb_from_sensor_rgb =
        mat3_mul(film->colorspace->rgb_from_xyz, film->sensor.xyz_from_sensor_rgb);
    film->max_component_value = (cfg->max_component_value > 0.0f) ? cfg->max_component_value : PBRT_INF;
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
            film->n_buckets > (film->lambda_max - film->lambda_min) * 1000.0f ||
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
        vec2((f32)film->pixel_bounds.pmin.x - r.x + 0.5f,
             (f32)film->pixel_bounds.pmin.y - r.y + 0.5f),
        vec2((f32)film->pixel_bounds.pmax.x + r.x - 0.5f,
             (f32)film->pixel_bounds.pmax.y + r.y - 0.5f)
    };
}

SampledWavelengths pbrt_film_sample_wavelengths(const PbrtFilm *film, f32 u) {
    if (film && film->kind == PBRT_FILM_SPECTRAL)
        return pbrt_swl_sample_uniform(u, film->lambda_min, film->lambda_max);
    return pbrt_swl_sample_visible(u);
}

PBRT_INLINE i32 spectral_lambda_to_bucket(const PbrtFilm *film, f32 lambda) {
    f32 b = (f32)film->n_buckets * (lambda - film->lambda_min) /
            (film->lambda_max - film->lambda_min);
    return i32_clamp((i32)b, 0, film->n_buckets - 1);
}

PBRT_INLINE void variance_add(PbrtVarianceEst *ve, f32 x) {
    ++ve->count;
    f32 delta = x - ve->mean;
    ve->mean += delta / (f32)ve->count;
    ve->s += delta * (x - ve->mean);
}

void pbrt_film_add_sample(PbrtFilm *film, Point2i p_film, SampledSpectrum L,
                          const SampledWavelengths *swl, const PbrtVisibleSurface *vs, f32 weight) {
    if (!film || !swl) return;
    if (p_film.x < film->pixel_bounds.pmin.x || p_film.x >= film->pixel_bounds.pmax.x ||
        p_film.y < film->pixel_bounds.pmin.y || p_film.y >= film->pixel_bounds.pmax.y)
        return;

    Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film->sensor, L, swl);
    if (!c_isfinitef(rgb.x) || !c_isfinitef(rgb.y) || !c_isfinitef(rgb.z)) return;

    f32 m = f32_max(rgb.x, f32_max(rgb.y, rgb.z));
    if (m > film->max_component_value && m > 0.0f)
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

            SampledSpectrum ill = pbrt_named_spectrum_sample(film->colorspace->illuminant_id, swl);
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
        f32 lm = terminated ? L[0] : spec_max_comp(L);
        if (lm > film->max_component_value && lm > 0.0f)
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
    if (!c_isfinitef(rgb.x) || !c_isfinitef(rgb.y) || !c_isfinitef(rgb.z)) return;

    f32 m = f32_max(rgb.x, f32_max(rgb.y, rgb.z));
    if (m > film->max_component_value && m > 0.0f)
        rgb = v3_scale(rgb, film->max_component_value / m);

    Vec2f r = film->filter.radius;
    i32 x0 = (i32)c_ceilf(p_film.x - 0.5f - r.x);
    i32 y0 = (i32)c_ceilf(p_film.y - 0.5f - r.y);
    i32 x1 = (i32)c_floorf(p_film.x - 0.5f + r.x);
    i32 y1 = (i32)c_floorf(p_film.y - 0.5f + r.y);

    x0 = i32_max(x0, film->pixel_bounds.pmin.x);
    y0 = i32_max(y0, film->pixel_bounds.pmin.y);
    x1 = i32_min(x1, film->pixel_bounds.pmax.x - 1);
    y1 = i32_min(y1, film->pixel_bounds.pmax.y - 1);
    if (x0 > x1 || y0 > y1) return;

    SampledSpectrum L_spec = spec_zero();
    if (film->kind == PBRT_FILM_SPECTRAL) {
        f32 lm = spec_max_comp(L);
        if (lm > film->max_component_value && lm > 0.0f)
            L *= film->max_component_value / lm;
        L_spec = spec_safe_div(L, swl->pdf) * 0.25f;
    }

    for (i32 py = y0; py <= y1; ++py) {
        for (i32 px = x0; px <= x1; ++px) {
            Vec2f offset = vec2(p_film.x - ((f32)px + 0.5f), p_film.y - ((f32)py + 0.5f));
            f32 wt = pbrt_filter_eval(&film->filter, offset);
            if (wt == 0.0f) continue;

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
                    if (L_spec[i] != 0.0f) {
                        i32 b = spectral_lambda_to_bucket(film, swl->lambda[i]);
                        sys_atomic_add_f64(&film->bucket_splats[base + (usize)b], wt * L_spec[i]);
                    }
                }
            }
        }
    }
}

Vec3f pbrt_film_get_pixel_rgb(const PbrtFilm *film, Point2i p, f32 splat_scale) {
    if (!film) return vec3(0.0f, 0.0f, 0.0f);
    if (p.x < film->pixel_bounds.pmin.x || p.x >= film->pixel_bounds.pmax.x ||
        p.y < film->pixel_bounds.pmin.y || p.y >= film->pixel_bounds.pmax.y)
        return vec3(0.0f, 0.0f, 0.0f);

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

    Vec3f rgb = vec3((f32)r, (f32)g, (f32)b);
    /* v4 normalizes the camera RGB as Float, then adds the scaled double splat. */
    f32 weight = (f32)wsum;
    if (weight != 0.0f) {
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

static bool write_multichannel_exr(const char *path, i32 w, i32 h, Bounds2i pixel_bounds,
                                   Point2i full_res, PbrtColorSpaceId cs_id, bool write_half,
                                   f32 render_time_sec, i32 spp,
                                   bool spectral, i32 n_ch, const char *const *ch_names, const f32 *const *planes) {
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
        f32 chr[8] = { cs->r.x, cs->r.y, cs->g.x, cs->g.y, cs->b.x, cs->b.y, cs->w.x, cs->w.y };
        mc_push_attr(&ob, "chromaticities", "chromaticities", chr, 32);
    }
    if (render_time_sec > 0.0f)
        mc_push_attr(&ob, "renderTimeSeconds", "float", &render_time_sec, 4);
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

    usize max_raw = (usize)LPB * (usize)w * (usize)n_ch * bps;
    u8 *raw_blk = (u8 *)sys_alloc(max_raw);
    u8 *tmp_blk = (u8 *)sys_alloc(max_raw);
    if (!raw_blk || !tmp_blk) {
        sys_free(raw_blk);
        sys_free(tmp_blk);
        sys_free(order);
        sys_free(ob.data);
        return false;
    }

    for (i32 ci = 0; ci < n_chunks; ++ci) {
        i32 y0 = ci * LPB;
        i32 bh = (y0 + LPB <= h) ? LPB : (h - y0);
        usize raw_sz = (usize)bh * (usize)w * (usize)n_ch * bps;
        usize rpos = 0;
        for (i32 ly = 0; ly < bh; ++ly) {
            i32 y = y0 + ly;
            for (i32 c = 0; c < n_ch; ++c) {
                const f32 *src = planes[order[c]] + (usize)y * (usize)w;
                if (write_half) {
                    for (i32 x = 0; x < w; ++x) {
                        u16 hv = f32_to_half(src[x]);
                        memcpy(raw_blk + rpos, &hv, 2);
                        rpos += 2;
                    }
                } else {
                    memcpy(raw_blk + rpos, src, (usize)w * 4);
                    rpos += (usize)w * 4;
                }
            }
        }

        mc_deinterleave_predict(raw_blk, tmp_blk, raw_sz);
        usize zlen = 0;
        u8 *zbuf = c_zlib_compress(tmp_blk, raw_sz, &zlen, 6);

        u64 chunk_off = (u64)ob.len;
        memcpy(ob.data + tbl_off + (usize)ci * 8, &chunk_off, 8);
        mc_push_i32(&ob, dw[1] + y0);
        if (zbuf && zlen < raw_sz) {
            mc_push_i32(&ob, (i32)zlen);
            mc_push(&ob, zbuf, zlen);
        } else {
            mc_push_i32(&ob, (i32)raw_sz);
            mc_push(&ob, raw_blk, raw_sz);
        }
        sys_free(zbuf);
    }

    sys_free(raw_blk);
    sys_free(tmp_blk);
    sys_free(order);

    bool ok = sys_write_entire_file(path, ob.data, ob.len);
    sys_free(ob.data);
    return ok;
}

static f32 clamp_fp16_if_needed(f32 v, bool fp16) {
    if (!fp16) return v;
    if (v > 65504.0f) return 65504.0f;
    return v;
}

static bool write_rgb_image(const PbrtFilm *film, const char *path, f32 splat_scale, bool half);

bool pbrt_film_write_image(const PbrtFilm *film, const char *path, f32 splat_scale) {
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
        f32 *slab = (f32 *)sys_alloc(25 * npix * sizeof(f32));
        if (!slab) return false;
        const f32 *planes[25];
        for (i32 c = 0; c < 25; ++c) planes[c] = slab + (usize)c * npix;

        for (i32 y = 0; y < film->height; ++y) {
            for (i32 x = 0; x < film->width; ++x) {
                usize idx = (usize)y * (usize)film->width + (usize)x;
                Point2i p = pt2i(film->pixel_bounds.pmin.x + x, film->pixel_bounds.pmin.y + y);
                Vec3f rgb = pbrt_film_get_pixel_rgb(film, p, splat_scale);
                const PbrtGBufferPixel *px = &film->gbuf_pixels[idx];

                /* v4 casts sums to Float before division. Albedo includes the
                 * background weight; position and derivatives do not. */
                f32 w = (f32)px->weight_sum, gw = (f32)px->gbuffer_weight_sum;
                if (w == 0.0f) w = 1.0f;
                if (gw == 0.0f) gw = 1.0f;
                Vec3f pt = vec3(px->p_sum.x / gw, px->p_sum.y / gw, px->p_sum.z / gw);
                Vec2f uv = vec2(px->uv_sum.x / gw, px->uv_sum.y / gw);
                Vec3f n = (v3_len_sq(px->n_sum) > 0.0f) ? v3_norm(px->n_sum) : vec3(0, 0, 0);
                Vec3f ns = (v3_len_sq(px->ns_sum) > 0.0f) ? v3_norm(px->ns_sum) : vec3(0, 0, 0);

                f32 vals[25] = {
                    clamp_fp16_if_needed(rgb.x, film->write_fp16),
                    clamp_fp16_if_needed(rgb.y, film->write_fp16),
                    clamp_fp16_if_needed(rgb.z, film->write_fp16),
                    (f32)px->albedo_sum[0] / w,
                    (f32)px->albedo_sum[1] / w,
                    (f32)px->albedo_sum[2] / w,
                    pt.x, pt.y, pt.z,
                    c_fabsf(px->dzdx_sum / gw),
                    c_fabsf(px->dzdy_sum / gw),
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
        f32 *slab = (f32 *)sys_alloc((usize)n_ch * npix * sizeof(f32));
        const char **names = (const char **)sys_alloc((usize)n_ch * sizeof(char *));
        char *name_buf = (char *)sys_alloc((usize)n_ch * 32);
        const f32 **planes = (const f32 **)sys_alloc((usize)n_ch * sizeof(f32 *));
        if (!slab || !names || !name_buf || !planes) {
            sys_free(slab); sys_free(names); sys_free(name_buf); sys_free(planes);
            return false;
        }
        names[0] = "R";
        names[1] = "G";
        names[2] = "B";
        for (i32 b = 0; b < film->n_buckets; ++b) {
            char *dst = name_buf + (usize)(3 + b) * 32;
            f32 lam = f32_lerp(((f32)b + 0.5f) / (f32)film->n_buckets,
                               film->lambda_min, film->lambda_max);
            c_snprintf(dst, 32, "S0.%.3fnm", (f64)lam);
            /* OpenEXR spectral convention: '.' in number -> ',' */
            for (char *p = dst + 3; *p; ++p)
                if (*p == '.') *p = ',';
            if (b && strcmp(dst, names[2 + b]) == 0) {
                sys_free(slab); sys_free(names); sys_free(name_buf); sys_free(planes);
                return false;
            }
            names[3 + b] = dst;
        }
        for (i32 c = 0; c < n_ch; ++c) planes[c] = slab + (usize)c * npix;

        f32 denominator = (film->lambda_max - film->lambda_min) * film->filter_integral;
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
                    f32 val = (f32)(splat_scale * bs * PBRT_CIE_Y_INTEGRAL * film->n_buckets / denominator);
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

bool pbrt_film_write_float_rgb(const PbrtFilm *film, const char *path, f32 splat_scale) {
    return film && path && film->width > 0 && film->height > 0 &&
           write_rgb_image(film, path, splat_scale, false);
}

static bool write_rgb_image(const PbrtFilm *film, const char *path, f32 splat_scale, bool half) {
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
            pixels[off + 0] = clamp_fp16_if_needed(rgb.x, clamp_half);
            pixels[off + 1] = clamp_fp16_if_needed(rgb.y, clamp_half);
            pixels[off + 2] = clamp_fp16_if_needed(rgb.z, clamp_half);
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
        f32 xy[8] = { cs->r.x, cs->r.y, cs->g.x, cs->g.y, cs->b.x, cs->b.y, cs->w.x, cs->w.y };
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

Bounds2f pbrt_camera_default_screen_window(Point2i full_res, f32 frame_aspect_ratio) {
    f32 frame = (frame_aspect_ratio > 0.0f)
                    ? frame_aspect_ratio
                    : ((f32)full_res.x / (f32)full_res.y);
    if (frame > 1.0f)
        return (Bounds2f){ vec2(-frame, -1.0f), vec2(frame, 1.0f) };
    return (Bounds2f){ vec2(-1.0f, -1.0f / frame), vec2(1.0f, 1.0f / frame) };
}

static void camera_init_base(PbrtCamera *cam, PbrtCameraKind kind,
                             const PbrtAnimatedTransform *render_from_camera,
                             const PbrtFilm *film, f32 shutter_open, f32 shutter_close,
                             i32 medium_id) {
    memset(cam, 0, sizeof(*cam));
    cam->kind = kind;
    cam->render_from_camera = render_from_camera
                                  ? *render_from_camera
                                  : pbrt_anim_xf_static(xf_identity());
    if (shutter_close < shutter_open) {
        f32 tmp = shutter_open;
        shutter_open = shutter_close;
        shutter_close = tmp;
    }
    cam->shutter_open = shutter_open;
    cam->shutter_close = shutter_close;
    cam->film = film;
    cam->medium_id = medium_id;
}

static void camera_init_projective(PbrtCamera *cam, Transform screen_from_camera,
                                   Bounds2f screen_window, f32 lens_radius, f32 focal_distance) {
    cam->screen_from_camera = screen_from_camera;
    cam->lens_radius = lens_radius;
    cam->focal_distance = focal_distance;

    Transform ndc_from_screen = xf_compose(
        xf_scale(1.0f / (screen_window.pmax.x - screen_window.pmin.x),
                 1.0f / (screen_window.pmax.y - screen_window.pmin.y), 1.0f),
        xf_translate(vec3(-screen_window.pmin.x, -screen_window.pmax.y, 0.0f)));
    Transform raster_from_ndc =
        xf_scale((f32)cam->film->full_resolution.x, -(f32)cam->film->full_resolution.y, 1.0f);
    cam->raster_from_screen = xf_compose(raster_from_ndc, ndc_from_screen);
    cam->screen_from_raster = xf_invert(cam->raster_from_screen);
    cam->camera_from_raster = xf_compose(xf_invert(screen_from_camera), cam->screen_from_raster);
}

static void camera_find_min_differentials(PbrtCamera *cam) {
    cam->min_pos_diff_x = cam->min_pos_diff_y = vec3(PBRT_INF, PBRT_INF, PBRT_INF);
    cam->min_dir_diff_x = cam->min_dir_diff_y = vec3(PBRT_INF, PBRT_INF, PBRT_INF);

    PbrtCameraSample sample = {
        .p_film = vec2(0.0f, 0.0f),
        .p_lens = vec2(0.5f, 0.5f),
        .time = 0.5f,
        .filter_weight = 1.0f
    };
    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);

    constexpr i32 N = 256;
    for (i32 i = 0; i < N; ++i) {
        f32 t = (f32)i / (f32)(N - 1);
        sample.p_film.x = t * (f32)cam->film->full_resolution.x;
        sample.p_film.y = t * (f32)cam->film->full_resolution.y;

        RayDiff rd;
        if (pbrt_camera_generate_ray_diff(cam, sample, &swl, &rd) <= 0.0f || !rd.has_diffs)
            continue;

        Vec3f dox = pbrt_anim_xf_inv_vec(&cam->render_from_camera,
                                         v3_sub(rd.rx_o, rd.ray.o), rd.ray.time);
        if (v3_len_sq(dox) < v3_len_sq(cam->min_pos_diff_x)) cam->min_pos_diff_x = dox;

        Vec3f doy = pbrt_anim_xf_inv_vec(&cam->render_from_camera,
                                         v3_sub(rd.ry_o, rd.ray.o), rd.ray.time);
        if (v3_len_sq(doy) < v3_len_sq(cam->min_pos_diff_y)) cam->min_pos_diff_y = doy;

        Vec3f d  = v3_norm(rd.ray.d);
        Vec3f dx = v3_norm(rd.rx_d);
        Vec3f dy = v3_norm(rd.ry_d);
        Frame f = frame_from_z(d);
        Vec3f df = frame_to_local(f, d);
        Vec3f dxf = v3_norm(frame_to_local(f, dx));
        Vec3f dyf = v3_norm(frame_to_local(f, dy));
        Vec3f diff_x = v3_sub(dxf, df);
        Vec3f diff_y = v3_sub(dyf, df);
        if (v3_len_sq(diff_x) < v3_len_sq(cam->min_dir_diff_x)) cam->min_dir_diff_x = diff_x;
        if (v3_len_sq(diff_y) < v3_len_sq(cam->min_dir_diff_y)) cam->min_dir_diff_y = diff_y;
    }

    if (!c_isfinitef(cam->min_pos_diff_x.x)) cam->min_pos_diff_x = vec3(0, 0, 0);
    if (!c_isfinitef(cam->min_pos_diff_y.x)) cam->min_pos_diff_y = vec3(0, 0, 0);
    if (!c_isfinitef(cam->min_dir_diff_x.x)) cam->min_dir_diff_x = vec3(0, 0, 0);
    if (!c_isfinitef(cam->min_dir_diff_y.x)) cam->min_dir_diff_y = vec3(0, 0, 0);
}

bool pbrt_camera_init_perspective(PbrtCamera *cam,
                                  const PbrtAnimatedTransform *render_from_camera,
                                  const PbrtFilm *film, f32 shutter_open, f32 shutter_close,
                                  i32 medium_id, f32 fov_deg, Bounds2f screen_window,
                                  f32 lens_radius, f32 focal_distance) {
    if (!cam || !film) return false;
    camera_init_base(cam, PBRT_CAM_PERSPECTIVE, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);
    camera_init_projective(cam, xf_perspective(fov_deg, 1e-2f, 1000.0f),
                           screen_window, lens_radius, focal_distance);

    Vec3f p0 = xf_point(&cam->camera_from_raster, vec3(0.0f, 0.0f, 0.0f));
    cam->dx_camera = v3_sub(xf_point(&cam->camera_from_raster, vec3(1.0f, 0.0f, 0.0f)), p0);
    cam->dy_camera = v3_sub(xf_point(&cam->camera_from_raster, vec3(0.0f, 1.0f, 0.0f)), p0);

    Vec2f r = film->filter.radius;
    Vec3f p_corner = xf_point(&cam->camera_from_raster, vec3(-r.x, -r.y, 0.0f));
    cam->cos_total_width = v3_norm(p_corner).z;

    Point2i res = film->full_resolution;
    Vec3f pmin = xf_point(&cam->camera_from_raster, vec3(0.0f, 0.0f, 0.0f));
    Vec3f pmax = xf_point(&cam->camera_from_raster, vec3((f32)res.x, (f32)res.y, 0.0f));
    pmin = v3_div(pmin, pmin.z);
    pmax = v3_div(pmax, pmax.z);
    cam->area_z1 = c_fabsf((pmax.x - pmin.x) * (pmax.y - pmin.y));

    camera_find_min_differentials(cam);
    return true;
}

bool pbrt_camera_init_orthographic(PbrtCamera *cam,
                                   const PbrtAnimatedTransform *render_from_camera,
                                   const PbrtFilm *film, f32 shutter_open, f32 shutter_close,
                                   i32 medium_id, Bounds2f screen_window,
                                   f32 lens_radius, f32 focal_distance) {
    if (!cam || !film) return false;
    camera_init_base(cam, PBRT_CAM_ORTHOGRAPHIC, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);
    camera_init_projective(cam, xf_orthographic(0.0f, 1.0f),
                           screen_window, lens_radius, focal_distance);

    cam->dx_camera = xf_vec(&cam->camera_from_raster, vec3(1.0f, 0.0f, 0.0f));
    cam->dy_camera = xf_vec(&cam->camera_from_raster, vec3(0.0f, 1.0f, 0.0f));
    cam->min_dir_diff_x = cam->min_dir_diff_y = vec3(0.0f, 0.0f, 0.0f);
    cam->min_pos_diff_x = cam->dx_camera;
    cam->min_pos_diff_y = cam->dy_camera;
    return true;
}

bool pbrt_camera_init_spherical(PbrtCamera *cam,
                                const PbrtAnimatedTransform *render_from_camera,
                                const PbrtFilm *film, f32 shutter_open, f32 shutter_close,
                                i32 medium_id, PbrtSphericalMapping mapping) {
    if (!cam || !film) return false;
    camera_init_base(cam, PBRT_CAM_SPHERICAL, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);
    cam->spherical_mapping = mapping;
    camera_find_min_differentials(cam);
    return true;
}

/* ---------------- RealisticCamera Implementation ---------------- */

static f32 realistic_lens_rear_z(const PbrtCamera *cam) {
    return cam->elements[cam->n_elements - 1].thickness;
}

static f32 realistic_lens_front_z(const PbrtCamera *cam) {
    f32 z = 0.0f;
    for (i32 i = 0; i < cam->n_elements; ++i)
        z += cam->elements[i].thickness;
    return z;
}

static f32 realistic_rear_radius(const PbrtCamera *cam) {
    return cam->elements[cam->n_elements - 1].aperture_radius;
}

static bool realistic_intersect_sphere(f32 radius, f32 z_center, Ray ray, f32 *t_out, Vec3f *n_out) {
    Vec3f o = vec3(ray.o.x, ray.o.y, ray.o.z - z_center);
    f32 A = v3_len_sq(ray.d);
    f32 B = 2.0f * v3_dot(ray.d, o);
    f32 C = v3_len_sq(o) - radius * radius;
    f32 t0 = 0.0f, t1 = 0.0f;
    if (!pbrt_quadratic_f32(A, B, C, &t0, &t1)) return false;

    bool use_closer = (ray.d.z > 0.0f) ^ (radius < 0.0f);
    f32 t = use_closer ? f32_min(t0, t1) : f32_max(t0, t1);
    if (t < 0.0f) return false;

    Vec3f n = v3_norm(v3_add(o, v3_scale(ray.d, t)));
    n = v3_face_forward(n, v3_neg(ray.d));
    *t_out = t;
    *n_out = n;
    return true;
}

f32 pbrt_realistic_trace_from_film(const PbrtCamera *cam, Ray r_cam, Ray *r_out) {
    f32 element_z = 0.0f;
    Ray r_lens = ray_make(vec3(r_cam.o.x, r_cam.o.y, -r_cam.o.z),
                          vec3(r_cam.d.x, r_cam.d.y, -r_cam.d.z),
                          r_cam.time, r_cam.medium_id);

    for (i32 i = cam->n_elements - 1; i >= 0; --i) {
        const PbrtLensElement *el = &cam->elements[i];
        element_z -= el->thickness;

        f32 t = 0.0f;
        Vec3f n = vec3(0, 0, 1);
        bool is_stop = (el->curvature_radius == 0.0f);
        if (is_stop) {
            if (r_lens.d.z == 0.0f) return 0.0f;
            t = (element_z - r_lens.o.z) / r_lens.d.z;
            if (t < 0.0f) return 0.0f;
        } else {
            f32 z_center = element_z + el->curvature_radius;
            if (!realistic_intersect_sphere(el->curvature_radius, z_center, r_lens, &t, &n))
                return 0.0f;
        }

        Vec3f p_hit = ray_at(r_lens, t);
        if (p_hit.x * p_hit.x + p_hit.y * p_hit.y > el->aperture_radius * el->aperture_radius)
            return 0.0f;
        r_lens.o = p_hit;

        if (!is_stop) {
            f32 eta_i = (el->eta != 0.0f) ? el->eta : 1.0f;
            f32 eta_t = (i > 0 && cam->elements[i - 1].eta != 0.0f)
                            ? cam->elements[i - 1].eta
                            : 1.0f;
            Vec3f wt;
            if (!pbrt_refract(v3_norm(v3_neg(r_lens.d)), n, eta_t / eta_i, nullptr, &wt))
                return 0.0f;
            r_lens.d = wt;
        }
    }

    if (r_out) {
        *r_out = ray_make(vec3(r_lens.o.x, r_lens.o.y, -r_lens.o.z),
                          vec3(r_lens.d.x, r_lens.d.y, -r_lens.d.z),
                          r_lens.time, r_lens.medium_id);
    }
    return 1.0f;
}

f32 pbrt_realistic_trace_from_scene(const PbrtCamera *cam, Ray r_cam, Ray *r_out) {
    f32 element_z = -realistic_lens_front_z(cam);
    Ray r_lens = ray_make(vec3(r_cam.o.x, r_cam.o.y, -r_cam.o.z),
                          vec3(r_cam.d.x, r_cam.d.y, -r_cam.d.z),
                          r_cam.time, r_cam.medium_id);

    for (i32 i = 0; i < cam->n_elements; ++i) {
        const PbrtLensElement *el = &cam->elements[i];
        f32 t = 0.0f;
        Vec3f n = vec3(0, 0, 1);
        bool is_stop = (el->curvature_radius == 0.0f);
        if (is_stop) {
            if (r_lens.d.z == 0.0f) return 0.0f;
            t = (element_z - r_lens.o.z) / r_lens.d.z;
            if (t < 0.0f) return 0.0f;
        } else {
            f32 z_center = element_z + el->curvature_radius;
            if (!realistic_intersect_sphere(el->curvature_radius, z_center, r_lens, &t, &n))
                return 0.0f;
        }

        Vec3f p_hit = ray_at(r_lens, t);
        if (p_hit.x * p_hit.x + p_hit.y * p_hit.y > el->aperture_radius * el->aperture_radius)
            return 0.0f;
        r_lens.o = p_hit;

        if (!is_stop) {
            f32 eta_i = (i == 0 || cam->elements[i - 1].eta == 0.0f)
                            ? 1.0f
                            : cam->elements[i - 1].eta;
            f32 eta_t = (el->eta != 0.0f) ? el->eta : 1.0f;
            Vec3f wt;
            if (!pbrt_refract(v3_norm(v3_neg(r_lens.d)), n, eta_t / eta_i, nullptr, &wt))
                return 0.0f;
            r_lens.d = wt;
        }
        element_z += el->thickness;
    }

    if (r_out) {
        *r_out = ray_make(vec3(r_lens.o.x, r_lens.o.y, -r_lens.o.z),
                          vec3(r_lens.d.x, r_lens.d.y, -r_lens.d.z),
                          r_lens.time, r_lens.medium_id);
    }
    return 1.0f;
}

static void realistic_cardinal_points(Ray r_in, Ray r_out, f32 *pz, f32 *fz) {
    f32 tf = -r_out.o.x / r_out.d.x;
    *fz = -ray_at(r_out, tf).z;
    f32 tp = (r_in.o.x - r_out.o.x) / r_out.d.x;
    *pz = -ray_at(r_out, tp).z;
}

static bool realistic_focus_thick_lens(PbrtCamera *cam, f32 focus_distance) {
    f32 x = 0.001f * cam->film->diagonal_m;
    Ray r_scene = ray_make(vec3(x, 0.0f, realistic_lens_front_z(cam) + 1.0f),
                           vec3(0.0f, 0.0f, -1.0f), 0.0f, -1);
    Ray r_film;
    if (pbrt_realistic_trace_from_scene(cam, r_scene, &r_film) == 0.0f) return false;
    f32 pz[2], fz[2];
    realistic_cardinal_points(r_scene, r_film, &pz[0], &fz[0]);

    r_film = ray_make(vec3(x, 0.0f, realistic_lens_rear_z(cam) - 1.0f),
                      vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    if (pbrt_realistic_trace_from_film(cam, r_film, &r_scene) == 0.0f) return false;
    realistic_cardinal_points(r_film, r_scene, &pz[1], &fz[1]);

    f32 f = fz[0] - pz[0];
    cam->focal_length_approx = f;
    f32 z = -focus_distance;
    f32 c = (pz[1] - z - pz[0]) * (pz[1] - z - 4.0f * f - pz[0]);
    if (c <= 0.0f) return false;
    f32 delta = 0.5f * (pz[1] - z + pz[0] - c_sqrtf(c));
    cam->elements[cam->n_elements - 1].thickness += delta;
    return true;
}

static Bounds2f realistic_bound_exit_pupil(const PbrtCamera *cam, f32 film_x0, f32 film_x1) {
    Bounds2f pupil = bounds2f_empty();
    constexpr i32 n_samples = 65536;
    f32 rear_r = realistic_rear_radius(cam);
    f32 rear_z = realistic_lens_rear_z(cam);
    Bounds2f proj_rear = { vec2(-1.5f * rear_r, -1.5f * rear_r),
                           vec2( 1.5f * rear_r,  1.5f * rear_r) };

    for (i32 i = 0; i < n_samples; ++i) {
        Vec3f p_film = vec3(f32_lerp(((f32)i + 0.5f) / (f32)n_samples, film_x0, film_x1), 0.0f, 0.0f);
        f32 u0 = pbrt_radical_inverse(0, (u64)i);
        f32 u1 = pbrt_radical_inverse(1, (u64)i);
        Vec2f p_rear2 = bounds2f_lerp(proj_rear, vec2(u0, u1));
        if (p_rear2.x >= pupil.pmin.x && p_rear2.x <= pupil.pmax.x &&
            p_rear2.y >= pupil.pmin.y && p_rear2.y <= pupil.pmax.y)
            continue;

        Vec3f p_rear = vec3(p_rear2.x, p_rear2.y, rear_z);
        Ray r = ray_make(p_film, v3_sub(p_rear, p_film), 0.0f, -1);
        if (pbrt_realistic_trace_from_film(cam, r, nullptr) > 0.0f) {
            pupil.pmin = v2_min(pupil.pmin, p_rear2);
            pupil.pmax = v2_max(pupil.pmax, p_rear2);
        }
    }

    if (pupil.pmin.x > pupil.pmax.x || pupil.pmin.y > pupil.pmax.y)
        return pupil;

    f32 expand = 2.0f * v2_len(bounds2f_diagonal(proj_rear)) / c_sqrtf((f32)n_samples);
    pupil.pmin.x -= expand;
    pupil.pmin.y -= expand;
    pupil.pmax.x += expand;
    pupil.pmax.y += expand;
    return pupil;
}

typedef struct {
    Vec3f p_pupil;
    f32   pdf;
    bool  valid;
} RealisticExitPupilSample;

static RealisticExitPupilSample realistic_sample_exit_pupil(const PbrtCamera *cam,
                                                            Vec2f p_film, Vec2f u_lens) {
    RealisticExitPupilSample out = { 0 };
    f32 r_film = v2_len(p_film);
    f32 half_diag = 0.5f * cam->film->diagonal_m;
    i32 r_idx = (half_diag > 0.0f)
                    ? (i32)(r_film / half_diag * (f32)cam->n_exit_pupil_bins)
                    : 0;
    r_idx = i32_clamp(r_idx, 0, cam->n_exit_pupil_bins - 1);
    Bounds2f pb = cam->exit_pupil_bounds[r_idx];
    f32 area = bounds2f_area(pb);
    if (area <= 0.0f) return out;

    Vec2f p_lens = bounds2f_lerp(pb, u_lens);
    f32 sin_t = (r_film != 0.0f) ? (p_film.y / r_film) : 0.0f;
    f32 cos_t = (r_film != 0.0f) ? (p_film.x / r_film) : 1.0f;
    out.p_pupil = vec3(cos_t * p_lens.x - sin_t * p_lens.y,
                       sin_t * p_lens.x + cos_t * p_lens.y,
                       realistic_lens_rear_z(cam));
    out.pdf = 1.0f / area;
    out.valid = true;
    return out;
}

bool pbrt_realistic_parse_lens_dat(const u8 *data, usize size, f32 **out_params, i32 *out_n_floats) {
    if (!data || !out_params || !out_n_floats) return false;
    *out_params = nullptr;
    *out_n_floats = 0;

    i32 cap = 64;
    i32 n = 0;
    f32 *vals = (f32 *)sys_alloc((usize)cap * sizeof(f32));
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
        f32 v = c_strtof(p, &end);
        if (end == p) {
            /* Skip unrecognized token to next whitespace */
            while (*p && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') ++p;
            continue;
        }
        if (n == cap) {
            i32 ncap = cap * 2;
            f32 *nv = (f32 *)sys_realloc(vals, (usize)ncap * sizeof(f32));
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
                                            f32 shutter_open, f32 shutter_close,
                                            i32 medium_id, const f32 *lens_params, i32 n_floats,
                                            f32 focus_distance, f32 aperture_diameter_mm) {
    if (!cam || !film || !lens_params || n_floats < 4 || (n_floats % 4) != 0) return false;
    camera_init_base(cam, PBRT_CAM_REALISTIC, render_from_camera, film,
                     shutter_open, shutter_close, medium_id);

    f32 aspect = (f32)film->full_resolution.y / (f32)film->full_resolution.x;
    f32 diag = film->diagonal_m;
    f32 x = c_sqrtf((diag * diag) / (1.0f + aspect * aspect));
    f32 y = aspect * x;
    cam->physical_extent = (Bounds2f){ vec2(-0.5f * x, -0.5f * y), vec2(0.5f * x, 0.5f * y) };

    i32 n_elem = n_floats / 4;
    cam->elements = (PbrtLensElement *)sys_alloc((usize)n_elem * sizeof(PbrtLensElement));
    if (!cam->elements) return false;
    cam->n_elements = n_elem;

    f32 req_stop_d = (aperture_diameter_mm > 0.0f) ? (aperture_diameter_mm * 0.001f) : PBRT_INF;
    for (i32 i = 0; i < n_elem; ++i) {
        f32 curv_r = lens_params[4 * i + 0] * 0.001f;
        f32 thick  = lens_params[4 * i + 1] * 0.001f;
        f32 eta    = lens_params[4 * i + 2];
        f32 ap_d   = lens_params[4 * i + 3] * 0.001f;
        if (curv_r == 0.0f && req_stop_d < ap_d)
            ap_d = req_stop_d;
        cam->elements[i] = (PbrtLensElement){ curv_r, thick, eta, 0.5f * ap_d };
    }

    if (focus_distance > 0.0f) {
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
        f32 r0 = (f32)i / (f32)n_bins * (0.5f * diag);
        f32 r1 = (f32)(i + 1) / (f32)n_bins * (0.5f * diag);
        cam->exit_pupil_bounds[i] = realistic_bound_exit_pupil(cam, r0, r1);
    }

    camera_find_min_differentials(cam);
    return true;
}

bool pbrt_camera_init_realistic_from_file(PbrtCamera *cam,
                                          const PbrtAnimatedTransform *render_from_camera,
                                          const PbrtFilm *film,
                                          f32 shutter_open, f32 shutter_close,
                                          i32 medium_id, const char *lens_dat_path,
                                          f32 focus_distance, f32 aperture_diameter_mm) {
    if (!lens_dat_path) return false;
    usize sz = 0;
    u8 *data = sys_read_entire_file(lens_dat_path, &sz);
    if (!data) return false;
    f32 *params = nullptr;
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

f32 pbrt_camera_generate_ray(const PbrtCamera *cam, PbrtCameraSample sample,
                             SampledWavelengths *swl, Ray *out_ray) {
    (void)swl;
    if (!cam || !out_ray) return 0.0f;
    f32 time = pbrt_camera_sample_time(cam, sample.time);

    switch (cam->kind) {
    case PBRT_CAM_PERSPECTIVE: {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, 0.0f));
        Ray r = ray_make(vec3(0.0f, 0.0f, 0.0f), v3_norm(p_cam), time, cam->medium_id);
        if (cam->lens_radius > 0.0f) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            f32 ft = cam->focal_distance / r.d.z;
            Vec3f p_focus = ray_at(r, ft);
            r.o = vec3(p_lens.x, p_lens.y, 0.0f);
            r.d = v3_norm(v3_sub(p_focus, r.o));
        }
        *out_ray = pbrt_anim_xf_ray(&cam->render_from_camera, r);
        return 1.0f;
    }
    case PBRT_CAM_ORTHOGRAPHIC: {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, 0.0f));
        Ray r = ray_make(p_cam, vec3(0.0f, 0.0f, 1.0f), time, cam->medium_id);
        if (cam->lens_radius > 0.0f) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            f32 ft = cam->focal_distance / r.d.z;
            Vec3f p_focus = ray_at(r, ft);
            r.o = vec3(p_lens.x, p_lens.y, 0.0f);
            r.d = v3_norm(v3_sub(p_focus, r.o));
        }
        *out_ray = pbrt_anim_xf_ray(&cam->render_from_camera, r);
        return 1.0f;
    }
    case PBRT_CAM_SPHERICAL: {
        Vec2f uv = vec2(sample.p_film.x / (f32)cam->film->full_resolution.x,
                        sample.p_film.y / (f32)cam->film->full_resolution.y);
        Vec3f dir;
        if (cam->spherical_mapping == PBRT_SPHERICAL_EQUIRECTANGULAR) {
            f32 theta = PBRT_PI * uv.y;
            f32 phi = 2.0f * PBRT_PI * uv.x;
            f32 st, ct;
            c_sincosf(theta, &st, &ct);
            dir = pbrt_spherical_direction(st, ct, phi);
        } else {
            uv = pbrt_wrap_equal_area_square(uv);
            dir = pbrt_equal_area_square_to_sphere(uv);
        }
        /* Match pbrt-v4 SphericalCamera: swap y and z */
        f32 tmp = dir.y;
        dir.y = dir.z;
        dir.z = tmp;
        Ray r = ray_make(vec3(0.0f, 0.0f, 0.0f), dir, time, cam->medium_id);
        *out_ray = pbrt_anim_xf_ray(&cam->render_from_camera, r);
        return 1.0f;
    }
    case PBRT_CAM_REALISTIC: {
        Vec2f s = vec2(sample.p_film.x / (f32)cam->film->full_resolution.x,
                       sample.p_film.y / (f32)cam->film->full_resolution.y);
        Vec2f p_film2 = bounds2f_lerp(cam->physical_extent, s);
        Vec3f p_film = vec3(-p_film2.x, p_film2.y, 0.0f);

        RealisticExitPupilSample eps =
            realistic_sample_exit_pupil(cam, vec2(p_film.x, p_film.y), sample.p_lens);
        if (!eps.valid) return 0.0f;

        Ray r_film = ray_make(p_film, v3_sub(eps.p_pupil, p_film), time, cam->medium_id);
        Ray r_cam;
        f32 tr_w = pbrt_realistic_trace_from_film(cam, r_film, &r_cam);
        if (tr_w == 0.0f) return 0.0f;

        r_cam.time = time;
        r_cam.medium_id = cam->medium_id;
        Ray r_ren = pbrt_anim_xf_ray(&cam->render_from_camera, r_cam);
        r_ren.d = v3_norm(r_ren.d);
        *out_ray = r_ren;

        f32 cos_theta = v3_norm(r_film.d).z;
        f32 c2 = cos_theta * cos_theta;
        f32 rear_z = realistic_lens_rear_z(cam);
        return tr_w * (c2 * c2) / (eps.pdf * rear_z * rear_z);
    }
    }
    return 0.0f;
}

f32 pbrt_camera_generate_ray_diff(const PbrtCamera *cam, PbrtCameraSample sample,
                                  SampledWavelengths *swl, RayDiff *out_rd) {
    if (!cam || !out_rd) return 0.0f;
    f32 time = pbrt_camera_sample_time(cam, sample.time);

    if (cam->kind == PBRT_CAM_PERSPECTIVE) {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, 0.0f));
        RayDiff rd = { 0 };
        rd.ray = ray_make(vec3(0.0f, 0.0f, 0.0f), v3_norm(p_cam), time, cam->medium_id);
        if (cam->lens_radius > 0.0f) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            f32 ft = cam->focal_distance / rd.ray.d.z;
            Vec3f p_focus = ray_at(rd.ray, ft);
            rd.ray.o = vec3(p_lens.x, p_lens.y, 0.0f);
            rd.ray.d = v3_norm(v3_sub(p_focus, rd.ray.o));

            Vec3f dx = v3_norm(v3_add(p_cam, cam->dx_camera));
            Vec3f pf_x = v3_scale(dx, cam->focal_distance / dx.z);
            rd.rx_o = vec3(p_lens.x, p_lens.y, 0.0f);
            rd.rx_d = v3_norm(v3_sub(pf_x, rd.rx_o));

            Vec3f dy = v3_norm(v3_add(p_cam, cam->dy_camera));
            Vec3f pf_y = v3_scale(dy, cam->focal_distance / dy.z);
            rd.ry_o = vec3(p_lens.x, p_lens.y, 0.0f);
            rd.ry_d = v3_norm(v3_sub(pf_y, rd.ry_o));
        } else {
            rd.rx_o = rd.ry_o = rd.ray.o;
            rd.rx_d = v3_norm(v3_add(p_cam, cam->dx_camera));
            rd.ry_d = v3_norm(v3_add(p_cam, cam->dy_camera));
        }
        rd.has_diffs = true;
        *out_rd = pbrt_anim_xf_ray_diff(&cam->render_from_camera, rd);
        return 1.0f;
    }

    if (cam->kind == PBRT_CAM_ORTHOGRAPHIC) {
        Vec3f p_cam = xf_point(&cam->camera_from_raster, vec3(sample.p_film.x, sample.p_film.y, 0.0f));
        RayDiff rd = { 0 };
        rd.ray = ray_make(p_cam, vec3(0.0f, 0.0f, 1.0f), time, cam->medium_id);
        if (cam->lens_radius > 0.0f) {
            Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(sample.p_lens),
                                    cam->lens_radius);
            f32 ft = cam->focal_distance / rd.ray.d.z;
            Vec3f p_focus = ray_at(rd.ray, ft);
            rd.ray.o = vec3(p_lens.x, p_lens.y, 0.0f);
            rd.ray.d = v3_norm(v3_sub(p_focus, rd.ray.o));

            Vec3f pf_x = v3_add(v3_add(p_cam, cam->dx_camera), vec3(0.0f, 0.0f, cam->focal_distance));
            rd.rx_o = vec3(p_lens.x, p_lens.y, 0.0f);
            rd.rx_d = v3_norm(v3_sub(pf_x, rd.rx_o));

            Vec3f pf_y = v3_add(v3_add(p_cam, cam->dy_camera), vec3(0.0f, 0.0f, cam->focal_distance));
            rd.ry_o = vec3(p_lens.x, p_lens.y, 0.0f);
            rd.ry_d = v3_norm(v3_sub(pf_y, rd.ry_o));
        } else {
            rd.rx_o = v3_add(rd.ray.o, cam->dx_camera);
            rd.ry_o = v3_add(rd.ray.o, cam->dy_camera);
            rd.rx_d = rd.ry_d = rd.ray.d;
        }
        rd.has_diffs = true;
        *out_rd = pbrt_anim_xf_ray_diff(&cam->render_from_camera, rd);
        return 1.0f;
    }

    /* Generic finite-difference ray differential (Spherical & Realistic, exact pbrt-v4) */
    Ray base_ray;
    f32 w = pbrt_camera_generate_ray(cam, sample, swl, &base_ray);
    if (w <= 0.0f) return 0.0f;

    RayDiff rd = { 0 };
    rd.ray = base_ray;
    bool got_x = false, got_y = false;
    static const f32 eps_list[2] = { 0.05f, -0.05f };

    for (i32 k = 0; k < 2; ++k) {
        f32 eps = eps_list[k];
        PbrtCameraSample sh = sample;
        sh.p_film.x += eps;
        Ray rx;
        if (pbrt_camera_generate_ray(cam, sh, swl, &rx) > 0.0f) {
            rd.rx_o = v3_add(base_ray.o, v3_scale(v3_sub(rx.o, base_ray.o), 1.0f / eps));
            rd.rx_d = v3_add(base_ray.d, v3_scale(v3_sub(rx.d, base_ray.d), 1.0f / eps));
            got_x = true;
            break;
        }
    }
    for (i32 k = 0; k < 2; ++k) {
        f32 eps = eps_list[k];
        PbrtCameraSample sh = sample;
        sh.p_film.y += eps;
        Ray ry;
        if (pbrt_camera_generate_ray(cam, sh, swl, &ry) > 0.0f) {
            rd.ry_o = v3_add(base_ray.o, v3_scale(v3_sub(ry.o, base_ray.o), 1.0f / eps));
            rd.ry_d = v3_add(base_ray.d, v3_scale(v3_sub(ry.d, base_ray.d), 1.0f / eps));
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

    Vec3f cam_fwd = pbrt_anim_xf_vec(&cam->render_from_camera, vec3(0.0f, 0.0f, 1.0f), ray.time);
    f32 cos_theta = v3_dot(ray.d, cam_fwd);
    if (cos_theta <= cam->cos_total_width) return spec_zero();

    f32 t_focus = (cam->lens_radius > 0.0f ? cam->focal_distance : 1.0f) / cos_theta;
    Vec3f p_focus = ray_at(ray, t_focus);
    Vec3f p_cam = pbrt_anim_xf_inv_point(&cam->render_from_camera, p_focus, ray.time);
    Vec3f p_raster = xf_inv_point(&cam->camera_from_raster, p_cam);

    if (out_p_raster) *out_p_raster = vec2(p_raster.x, p_raster.y);

    Bounds2f sb = pbrt_film_sample_bounds(cam->film);
    if (p_raster.x < sb.pmin.x || p_raster.x > sb.pmax.x ||
        p_raster.y < sb.pmin.y || p_raster.y > sb.pmax.y)
        return spec_zero();

    f32 lens_area = (cam->lens_radius != 0.0f) ? (PBRT_PI * cam->lens_radius * cam->lens_radius) : 1.0f;
    f32 c2 = cos_theta * cos_theta;
    return spec_splat(1.0f / (cam->area_z1 * lens_area * c2 * c2));
}

void pbrt_camera_pdf_we(const PbrtCamera *cam, Ray ray, f32 *out_pdf_pos, f32 *out_pdf_dir) {
    if (out_pdf_pos) *out_pdf_pos = 0.0f;
    if (out_pdf_dir) *out_pdf_dir = 0.0f;
    if (!cam || cam->kind != PBRT_CAM_PERSPECTIVE) return;

    Vec3f cam_fwd = pbrt_anim_xf_vec(&cam->render_from_camera, vec3(0.0f, 0.0f, 1.0f), ray.time);
    f32 cos_theta = v3_dot(ray.d, cam_fwd);
    if (cos_theta <= cam->cos_total_width) return;

    f32 t_focus = (cam->lens_radius > 0.0f ? cam->focal_distance : 1.0f) / cos_theta;
    Vec3f p_focus = ray_at(ray, t_focus);
    Vec3f p_cam = pbrt_anim_xf_inv_point(&cam->render_from_camera, p_focus, ray.time);
    Vec3f p_raster = xf_inv_point(&cam->camera_from_raster, p_cam);

    Bounds2f sb = pbrt_film_sample_bounds(cam->film);
    if (p_raster.x < sb.pmin.x || p_raster.x > sb.pmax.x ||
        p_raster.y < sb.pmin.y || p_raster.y > sb.pmax.y)
        return;

    f32 lens_area = (cam->lens_radius != 0.0f) ? (PBRT_PI * cam->lens_radius * cam->lens_radius) : 1.0f;
    if (out_pdf_pos) *out_pdf_pos = 1.0f / lens_area;
    if (out_pdf_dir) *out_pdf_dir = 1.0f / (cam->area_z1 * cos_theta * cos_theta * cos_theta);
}

bool pbrt_camera_sample_wi(const PbrtCamera *cam, Vec3f p_ref, Vec3f n_ref,
                           f32 time, Vec2f u, PbrtCameraWiSample *out_sample) {
    (void)n_ref;
    if (!cam || !out_sample || cam->kind != PBRT_CAM_PERSPECTIVE) return false;

    Vec2f p_lens = v2_scale(pbrt_sample_uniform_disk_concentric(u), cam->lens_radius);
    Vec3f p_lens_ren = pbrt_anim_xf_point(&cam->render_from_camera,
                                          vec3(p_lens.x, p_lens.y, 0.0f), time);
    Vec3f n_lens = v3_norm(pbrt_anim_xf_vec(&cam->render_from_camera,
                                            vec3(0.0f, 0.0f, 1.0f), time));

    Vec3f wi = v3_sub(p_lens_ren, p_ref);
    f32 dist = v3_len(wi);
    if (dist <= 0.0f) return false;
    wi = v3_scale(wi, 1.0f / dist);

    f32 lens_area = (cam->lens_radius != 0.0f) ? (PBRT_PI * cam->lens_radius * cam->lens_radius) : 1.0f;
    f32 abs_cos = v3_abs_dot(n_lens, wi);
    if (abs_cos <= 0.0f) return false;
    f32 pdf = (dist * dist) / (abs_cos * lens_area);

    Vec2f p_raster = vec2(0.0f, 0.0f);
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
                                    f32 time, i32 spp, Vec3f *dpdx, Vec3f *dpdy) {
    if (!cam || !dpdx || !dpdy) return;
    Vec3f p_cam = pbrt_anim_xf_inv_point(&cam->render_from_camera, p, time);
    Transform down_z = pbrt_transform_rotate_from_to(v3_norm(p_cam), vec3(0.0f, 0.0f, 1.0f));
    Vec3f p_dz = xf_point(&down_z, p_cam);
    Vec3f n_cam = pbrt_anim_xf_inv_normal(&cam->render_from_camera, n, time);
    Vec3f n_dz = xf_normal(&down_z, n_cam);
    f32 d = n_dz.z * p_dz.z;

    Vec3f x_o = cam->min_pos_diff_x;
    Vec3f x_d = v3_add(vec3(0.0f, 0.0f, 1.0f), cam->min_dir_diff_x);
    f32 denom_x = v3_dot(n_dz, x_d);
    f32 tx = (denom_x != 0.0f) ? (-(v3_dot(n_dz, x_o) - d) / denom_x) : 0.0f;

    Vec3f y_o = cam->min_pos_diff_y;
    Vec3f y_d = v3_add(vec3(0.0f, 0.0f, 1.0f), cam->min_dir_diff_y);
    f32 denom_y = v3_dot(n_dz, y_d);
    f32 ty = (denom_y != 0.0f) ? (-(v3_dot(n_dz, y_o) - d) / denom_y) : 0.0f;

    Vec3f px = v3_add(x_o, v3_scale(x_d, tx));
    Vec3f py = v3_add(y_o, v3_scale(y_d, ty));

    f32 spp_scale = (spp > 1) ? f32_max(0.125f, 1.0f / c_sqrtf((f32)spp)) : 1.0f;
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
    if (rd && rd->has_diffs && v3_dot(si->n, rd->rx_d) != 0.0f &&
        v3_dot(si->n, rd->ry_d) != 0.0f) {
        f32 d = -v3_dot(si->n, si->p);
        f32 tx = (-v3_dot(si->n, rd->rx_o) - d) / v3_dot(si->n, rd->rx_d);
        Vec3f px = v3_add(rd->rx_o, v3_scale(rd->rx_d, tx));
        f32 ty = (-v3_dot(si->n, rd->ry_o) - d) / v3_dot(si->n, rd->ry_d);
        Vec3f py = v3_add(rd->ry_o, v3_scale(rd->ry_d, ty));
        si->dpdx = v3_sub(px, si->p);
        si->dpdy = v3_sub(py, si->p);
    } else if (cam) {
        pbrt_camera_approximate_dp_dxy(cam, si->p, si->n, si->time, spp, &si->dpdx, &si->dpdy);
    } else {
        si->dpdx = si->dpdy = vec3(0.0f, 0.0f, 0.0f);
    }

    f32 ata00 = v3_dot(si->dpdu, si->dpdu);
    f32 ata01 = v3_dot(si->dpdu, si->dpdv);
    f32 ata11 = v3_dot(si->dpdv, si->dpdv);
    f32 det = pbrt_diff_of_products(ata00, ata11, ata01, ata01);
    f32 inv_det = (det != 0.0f) ? (1.0f / det) : 0.0f;
    if (!c_isfinitef(inv_det)) inv_det = 0.0f;

    f32 atb0x = v3_dot(si->dpdu, si->dpdx);
    f32 atb1x = v3_dot(si->dpdv, si->dpdx);
    f32 atb0y = v3_dot(si->dpdu, si->dpdy);
    f32 atb1y = v3_dot(si->dpdv, si->dpdy);

    f32 dudx = pbrt_diff_of_products(ata11, atb0x, ata01, atb1x) * inv_det;
    f32 dvdx = pbrt_diff_of_products(ata00, atb1x, ata01, atb0x) * inv_det;
    f32 dudy = pbrt_diff_of_products(ata11, atb0y, ata01, atb1y) * inv_det;
    f32 dvdy = pbrt_diff_of_products(ata00, atb1y, ata01, atb0y) * inv_det;

    si->dudx = c_isfinitef(dudx) ? f32_clamp(dudx, -1e8f, 1e8f) : 0.0f;
    si->dvdx = c_isfinitef(dvdx) ? f32_clamp(dvdx, -1e8f, 1e8f) : 0.0f;
    si->dudy = c_isfinitef(dudy) ? f32_clamp(dudy, -1e8f, 1e8f) : 0.0f;
    si->dvdy = c_isfinitef(dvdy) ? f32_clamp(dvdy, -1e8f, 1e8f) : 0.0f;
}
