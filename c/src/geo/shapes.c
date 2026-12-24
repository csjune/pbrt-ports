/*
 * geo/shapes.c — Complete pbrt-v4 Shape Suite, HotCurve, LoopSubdiv & Spherical Sampling
 * Zero-CRT freestanding C23 matching pbrt-v4 / v4o / pbrt-ll parity (including #568 fix).
 */
#include "geo/shapes.h"
#include "sys/mem.h"

/* ============================================================================
 * Internal SIMD f32x4 Helpers (Freestanding Clang ext_vector_type)
 * ============================================================================ */

PBRT_INLINE Float4 v4_splat(Float x) { return (Float4){ x, x, x, x }; }
PBRT_INLINE Float4 v4_min(Float4 a, Float4 b) { return a < b ? a : b; }
PBRT_INLINE Float4 v4_max(Float4 a, Float4 b) { return a > b ? a : b; }
PBRT_INLINE Float4 v4_abs(Float4 a) { return __builtin_elementwise_abs(a); }
PBRT_INLINE Float4 v4_fma(Float4 a, Float4 b, Float4 c) { return __builtin_elementwise_fma(a, b, c); }

PBRT_INLINE Float v4_hmin(Float4 v) {
    Float4 s1 = __builtin_shufflevector(v, v, 2, 3, 0, 1);
    Float4 m1 = v4_min(v, s1);
    Float4 s2 = __builtin_shufflevector(m1, m1, 1, 0, 3, 2);
    Float4 m2 = v4_min(m1, s2);
    return m2[0];
}

PBRT_INLINE Float v4_hmax(Float4 v) {
    Float4 s1 = __builtin_shufflevector(v, v, 2, 3, 0, 1);
    Float4 m1 = v4_max(v, s1);
    Float4 s2 = __builtin_shufflevector(m1, m1, 1, 0, 3, 2);
    Float4 m2 = v4_max(m1, s2);
    return m2[0];
}

PBRT_INLINE Float v4_hsum(Float4 v) {
    Float4 s1 = __builtin_shufflevector(v, v, 2, 3, 0, 1);
    Float4 a1 = v + s1;
    Float4 s2 = __builtin_shufflevector(a1, a1, 1, 0, 3, 2);
    Float4 a2 = a1 + s2;
    return a2[0];
}

/* ============================================================================
 * 1. Spherical Geometry, Bilinear Inversion, RotateFromTo & SI Helpers
 * ============================================================================ */

Float pbrt_spherical_quad_area(Vec3f a, Vec3f b, Vec3f c, Vec3f d) {
    Vec3f axb = v3_cross(a, b), bxc = v3_cross(b, c);
    Vec3f cxd = v3_cross(c, d), dxa = v3_cross(d, a);
    if (v3_len_sq(axb) == PBRT_F(0.0) || v3_len_sq(bxc) == PBRT_F(0.0) ||
        v3_len_sq(cxd) == PBRT_F(0.0) || v3_len_sq(dxa) == PBRT_F(0.0))
        return PBRT_F(0.0);
    axb = v3_norm(axb);
    bxc = v3_norm(bxc);
    cxd = v3_norm(cxd);
    dxa = v3_norm(dxa);

    Float alpha = pbrt_angle_between(dxa, v3_neg(axb));
    Float beta  = pbrt_angle_between(axb, v3_neg(bxc));
    Float gamma = pbrt_angle_between(bxc, v3_neg(cxd));
    Float delta = pbrt_angle_between(cxd, v3_neg(dxa));
    return cf_fabs(alpha + beta + gamma + delta - PBRT_F(2.0) * PBRT_PI);
}

/* The CPU reference rounds y first, then fuses x and z. Keep this local:
 * a one-bit change to a sampled position can reseed the shadow ray. */
static Float triangle_dot(Vec3f a, Vec3f b) {
    return cf_fma(a.z, b.z, cf_fma(a.x, b.x, a.y * b.y));
}

static Vec3f triangle_unit(Vec3f v) {
    Float len = cf_sqrt(triangle_dot(v, v));
    return len == PBRT_F(0.0) ? vec3(0, 0, 0) : v3_div(v, len);
}

/* SampleLinear for strictly positive weights. Match the reference's left
 * contraction under the square root and right contraction between rows. */
static Float triangle_linear(Float u, Float a, Float b) {
    Float root = cf_sqrt(cf_fma(1 - u, a * a, u * (b * b)));
    return cf_min(u * (a + b) / (a + root), PBRT_ONE_MINUS_EPS);
}

/* Triangle::Sample and Triangle::PDF use the same four weights {b,b,a,c}.
 * Keep both callers (shapes and area lights) on the compensated normal dot. */
Float pbrt_triangle_cosine_warp(const Vec3f v[3], Vec3f p, Vec3f ns, Vec2f *u, bool sample) {
    Float a = cf_max(PBRT_F(0.01), v3_abs_dot_normal(triangle_unit(v3_sub(v[0], p)), ns));
    Float b = cf_max(PBRT_F(0.01), v3_abs_dot_normal(triangle_unit(v3_sub(v[1], p)), ns));
    Float c = cf_max(PBRT_F(0.01), v3_abs_dot_normal(triangle_unit(v3_sub(v[2], p)), ns));
    if (sample) {
        u->y = triangle_linear(u->y, b + b, a + c);
        Float base = (1 - u->y) * b;
        u->x = triangle_linear(u->x, cf_fma(u->y, a, base), cf_fma(u->y, c, base));
    }
    Float x = u->x, y = u->y;
    if (x < 0 || x > 1 || y < 0 || y > 1) return 0;
    Float val = cf_fma((1 - x) * (1 - y), b, x * (1 - y) * b);
    val = cf_fma((1 - x) * y, a, val);
    return 4 * cf_fma(x * y, c, val) / (b + b + a + c);
}

/* FP32 asin for half a chord (at most sqrt(1/2)). Use the fdlibm
 * half-angle reduction and the CPU libm polynomial, without contraction.
 * See LICENSES/fdlibm.txt. No changes to the general-purpose c_asinf. */
#ifdef PBRT_FLOAT_AS_DOUBLE
static Float triangle_asin(Float x) { return c_asin(x); }
#else
static f32 triangle_asin(f32 x) {
#pragma clang fp contract(off)
    f32 t = x < 0.5f ? x * x : (1.0f - x) * 0.5f;
    f32 r = 0x1.596d28p-5f;
    r = 0x1.8c283cp-6f + t * r;
    r = 0x1.747e4ap-5f + t * r;
    r = 0x1.3301e4p-4f + t * r;
    r = t * (0x1.5555c8p-3f + t * r);
    if (x < 0.5f) return x + x * r;
    f32 root = c_sqrtf(t);
    f32 high = u32_to_f32(f32_to_u32(root) & 0xfffff000u);
    f32 low = (t - high * high) / (root + high);
    f32 corr = 2.0f * root * r - (-0x1.777a5cp-25f - 2.0f * low);
    return PBRT_PI_OVER_4 - (corr - (PBRT_PI_OVER_4 - 2.0f * high));
}
#endif

static Float triangle_angle(Vec3f a, Vec3f b) {
    bool obtuse = triangle_dot(a, b) < PBRT_F(0.0);
    Vec3f d = obtuse ? v3_add(a, b) : v3_sub(b, a);
    Float theta = PBRT_F(2.0) * triangle_asin(PBRT_F(0.5) * cf_sqrt(triangle_dot(d, d)));
    return obtuse ? PBRT_PI - theta : theta;
}

static Vec3f triangle_tangent(Vec3f v, Vec3f axis) {
    Float d = triangle_dot(v, axis);
    return triangle_unit(vec3(cf_fma(-d, axis.x, v.x), cf_fma(-d, axis.y, v.y),
                              cf_fma(-d, axis.z, v.z)));
}

Vec3f pbrt_sample_spherical_triangle(const Vec3f v[3], Vec3f p, Vec2f u, Float *out_pdf) {
    if (out_pdf) *out_pdf = PBRT_F(0.0);
    Vec3f a = v3_sub(v[0], p), b = v3_sub(v[1], p), c = v3_sub(v[2], p);
    if (v3_len_sq(a) == PBRT_F(0.0) || v3_len_sq(b) == PBRT_F(0.0) || v3_len_sq(c) == PBRT_F(0.0))
        return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    a = triangle_unit(a);
    b = triangle_unit(b);
    c = triangle_unit(c);

    Vec3f n_ab = v3_cross(a, b), n_bc = v3_cross(b, c), n_ca = v3_cross(c, a);
    if (v3_len_sq(n_ab) == PBRT_F(0.0) || v3_len_sq(n_bc) == PBRT_F(0.0) || v3_len_sq(n_ca) == PBRT_F(0.0))
        return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    n_ab = triangle_unit(n_ab);
    n_bc = triangle_unit(n_bc);
    n_ca = triangle_unit(n_ca);

    Float alpha = triangle_angle(n_ab, v3_neg(n_ca));
    Float beta  = triangle_angle(n_bc, v3_neg(n_ab));
    Float gamma = triangle_angle(n_ca, v3_neg(n_bc));

    Float a_pi  = alpha + beta + gamma;
    Float ap_pi = cf_fma(PBRT_F(1.0) - u.x, PBRT_PI, u.x * a_pi);
    if (out_pdf) {
        Float area = a_pi - PBRT_PI;
        *out_pdf = (area <= PBRT_F(0.0)) ? PBRT_F(0.0) : (PBRT_F(1.0) / area);
    }

    Vec2f alpha_cs = pbrt_azimuth_direction(alpha), ap_cs = pbrt_azimuth_direction(ap_pi);
    Float sin_alpha = alpha_cs.y, cos_alpha = alpha_cs.x;
    Float sin_phi = cf_fma(ap_cs.y, cos_alpha, -ap_cs.x * sin_alpha);
    Float cos_phi = cf_fma(ap_cs.x, cos_alpha, ap_cs.y * sin_alpha);
    Float k1 = cos_phi + cos_alpha;
    Float k2 = cf_fma(-sin_alpha, triangle_dot(a, b), sin_phi);
    Float num = cf_fma(pbrt_diff_of_products(k2, cos_phi, k1, sin_phi), cos_alpha, k2);
    Float den = pbrt_sum_of_products(k2, sin_phi, k1, cos_phi) * sin_alpha;
    Float cos_bp = (den != PBRT_F(0.0)) ? cf_clamp(num / den, -PBRT_F(1.0), PBRT_F(1.0)) : PBRT_F(1.0);
    if (cf_isnan(cos_bp)) cos_bp = PBRT_F(1.0);

    Float sin_bp = cf_safe_sqrt(cf_fma(-cos_bp, cos_bp, PBRT_F(1.0)));
    Vec3f t = triangle_tangent(c, a);
    Vec3f cp = vec3(cf_fma(sin_bp, t.x, cos_bp * a.x), cf_fma(sin_bp, t.y, cos_bp * a.y),
                    cf_fma(sin_bp, t.z, cos_bp * a.z));
    Float cos_theta = cf_fma(-u.y, PBRT_F(1.0) - triangle_dot(cp, b), PBRT_F(1.0));
    Float sin_theta = cf_safe_sqrt(cf_fma(-cos_theta, cos_theta, PBRT_F(1.0)));
    t = triangle_tangent(cp, b);
    /* The reference contracts x/y with b, and z with the tangent. */
    Vec3f w = vec3(cf_fma(cos_theta, b.x, sin_theta * t.x),
                   cf_fma(cos_theta, b.y, sin_theta * t.y),
                   cf_fma(sin_theta, t.z, cos_theta * b.z));

    Vec3f e1 = v3_sub(v[1], v[0]);
    Vec3f e2 = v3_sub(v[2], v[0]);
    Vec3f s1 = v3_cross(w, e2);
    Float divisor = triangle_dot(s1, e1);
    if (divisor == PBRT_F(0.0))
        return vec3(PBRT_F(1.0) / PBRT_F(3.0), PBRT_F(1.0) / PBRT_F(3.0), PBRT_F(1.0) / PBRT_F(3.0));

    Float inv_div = PBRT_F(1.0) / divisor;
    Vec3f s = v3_sub(p, v[0]);
    Float b1 = triangle_dot(s, s1) * inv_div;
    Float b2 = triangle_dot(w, v3_cross(s, e1)) * inv_div;

    b1 = cf_clamp(b1, PBRT_F(0.0), PBRT_F(1.0));
    b2 = cf_clamp(b2, PBRT_F(0.0), PBRT_F(1.0));
    if (b1 + b2 > PBRT_F(1.0)) {
        // v4's second division uses the updated first coordinate.
        b1 /= b1 + b2;
        b2 /= b1 + b2;
    }
    return vec3(PBRT_F(1.0) - b1 - b2, b1, b2);
}

Vec2f pbrt_invert_spherical_triangle_sample(const Vec3f v[3], Vec3f p, Vec3f w) {
    Vec3f a = v3_sub(v[0], p), b = v3_sub(v[1], p), c = v3_sub(v[2], p);
    if (v3_len_sq(a) == PBRT_F(0.0) || v3_len_sq(b) == PBRT_F(0.0) || v3_len_sq(c) == PBRT_F(0.0))
        return vec2(PBRT_F(0.0), PBRT_F(0.0));
    a = v3_norm(a);
    b = v3_norm(b);
    c = v3_norm(c);

    Vec3f n_ab = v3_cross(a, b), n_bc = v3_cross(b, c), n_ca = v3_cross(c, a);
    if (v3_len_sq(n_ab) == PBRT_F(0.0) || v3_len_sq(n_bc) == PBRT_F(0.0) || v3_len_sq(n_ca) == PBRT_F(0.0))
        return vec2(PBRT_F(0.0), PBRT_F(0.0));
    n_ab = v3_norm(n_ab);
    n_bc = v3_norm(n_bc);
    n_ca = v3_norm(n_ca);

    Float alpha = pbrt_angle_between(n_ab, v3_neg(n_ca));
    Float beta  = pbrt_angle_between(n_bc, v3_neg(n_ab));
    Float gamma = pbrt_angle_between(n_ca, v3_neg(n_bc));

    Vec3f cp = v3_norm(v3_cross(v3_cross(b, w), v3_cross(c, a)));
    if (v3_dot(cp, v3_add(a, c)) < PBRT_F(0.0))
        cp = v3_neg(cp);

    Float u0;
    if (v3_dot(a, cp) > PBRT_F(0.99999847691)) {
        u0 = PBRT_F(0.0);
    } else {
        Vec3f n_cpb = v3_cross(cp, b), n_acp = v3_cross(a, cp);
        if (v3_len_sq(n_cpb) == PBRT_F(0.0) || v3_len_sq(n_acp) == PBRT_F(0.0))
            return vec2(PBRT_F(0.5), PBRT_F(0.5));
        n_cpb = v3_norm(n_cpb);
        n_acp = v3_norm(n_acp);
        Float ap = alpha + pbrt_angle_between(n_ab, n_cpb) + pbrt_angle_between(n_acp, v3_neg(n_cpb)) - PBRT_PI;
        Float area = alpha + beta + gamma - PBRT_PI;
        u0 = (area > PBRT_F(0.0)) ? (ap / area) : PBRT_F(0.0);
    }

    Float denom = PBRT_F(1.0) - v3_dot(cp, b);
    Float u1 = (denom != PBRT_F(0.0)) ? ((PBRT_F(1.0) - v3_dot(w, b)) / denom) : PBRT_F(0.0);
    return vec2(cf_clamp(u0, PBRT_F(0.0), PBRT_F(1.0)), cf_clamp(u1, PBRT_F(0.0), PBRT_F(1.0)));
}

Vec3f pbrt_sample_spherical_rectangle(Vec3f p_ref, Vec3f s, Vec3f ex, Vec3f ey,
                                      Vec2f u, Float *out_pdf) {
    Float exl = v3_len(ex), eyl = v3_len(ey);
    if (exl == PBRT_F(0.0) || eyl == PBRT_F(0.0)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return s;
    }
    Frame r = frame_from_xy(v3_div(ex, exl), v3_div(ey, eyl));
    Vec3f d_local = frame_to_local(r, v3_sub(s, p_ref));
    Float z0 = d_local.z;
    if (z0 > PBRT_F(0.0)) {
        r.z = v3_neg(r.z);
        z0 = -z0;
    }
    Float x0 = d_local.x, y0 = d_local.y;
    Float x1 = x0 + exl, y1 = y0 + eyl;

    Vec3f v00 = vec3(x0, y0, z0), v01 = vec3(x0, y1, z0);
    Vec3f v10 = vec3(x1, y0, z0), v11 = vec3(x1, y1, z0);
    Vec3f n0 = v3_norm(v3_cross(v00, v10)), n1 = v3_norm(v3_cross(v10, v11));
    Vec3f n2 = v3_norm(v3_cross(v11, v01)), n3 = v3_norm(v3_cross(v01, v00));
    Float g0 = pbrt_angle_between(v3_neg(n0), n1);
    Float g1 = pbrt_angle_between(v3_neg(n1), n2);
    Float g2 = pbrt_angle_between(v3_neg(n2), n3);
    Float g3 = pbrt_angle_between(v3_neg(n3), n0);

    Float solid_angle = g0 + g1 + g2 + g3 - PBRT_F(2.0) * PBRT_PI;
    if (solid_angle <= PBRT_F(0.0)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return v3_add(s, v3_add(v3_scale(ex, u.x), v3_scale(ey, u.y)));
    }
    if (out_pdf) *out_pdf = cf_max(PBRT_F(0.0), PBRT_F(1.0) / solid_angle);
    if (solid_angle < PBRT_F(1e-3))
        return v3_add(s, v3_add(v3_scale(ex, u.x), v3_scale(ey, u.y)));

    Float b0 = n0.z, b1 = n2.z;
    Float au = u.x * (g0 + g1 - PBRT_F(2.0) * PBRT_PI) + (u.x - PBRT_F(1.0)) * (g2 + g3);
    Float sa, ca;
    cf_sincos(au, &sa, &ca);
    Float fu = (ca * b0 - b1) / sa;
    Float cu = cf_copysign(PBRT_F(1.0) / cf_sqrt(fu * fu + b0 * b0), fu);
    cu = cf_clamp(cu, -PBRT_ONE_MINUS_EPS, PBRT_ONE_MINUS_EPS);

    Float xu = -(cu * z0) / cf_safe_sqrt(PBRT_F(1.0) - cu * cu);
    xu = cf_clamp(xu, x0, x1);

    Float dd = cf_sqrt(xu * xu + z0 * z0);
    Float h0 = y0 / cf_sqrt(dd * dd + y0 * y0);
    Float h1 = y1 / cf_sqrt(dd * dd + y1 * y1);
    Float hv = h0 + u.y * (h1 - h0);
    Float hvsq = hv * hv;
    Float yv = (hvsq < PBRT_F(1.0) - PBRT_F(1e-6)) ? ((hv * dd) / cf_sqrt(PBRT_F(1.0) - hvsq)) : y1;

    return v3_add(p_ref, frame_from_local(r, vec3(xu, yv, z0)));
}

Vec2f pbrt_invert_spherical_rectangle_sample(Vec3f p_ref, Vec3f s, Vec3f ex, Vec3f ey,
                                             Vec3f p_rect) {
    Float exl = v3_len(ex), eyl = v3_len(ey);
    if (exl == PBRT_F(0.0) || eyl == PBRT_F(0.0)) return vec2(PBRT_F(0.0), PBRT_F(0.0));
    Frame r = frame_from_xy(v3_div(ex, exl), v3_div(ey, eyl));
    Vec3f d_local = frame_to_local(r, v3_sub(s, p_ref));
    Float z0 = d_local.z;
    if (z0 > PBRT_F(0.0)) {
        r.z = v3_neg(r.z);
        z0 = -z0;
    }
    Float z0sq = z0 * z0;
    Float x0 = d_local.x, y0 = d_local.y;
    Float x1 = x0 + exl, y1 = y0 + eyl;
    Float y0sq = y0 * y0, y1sq = y1 * y1;

    Vec3f v00 = vec3(x0, y0, z0), v01 = vec3(x0, y1, z0);
    Vec3f v10 = vec3(x1, y0, z0), v11 = vec3(x1, y1, z0);
    Vec3f n0 = v3_norm(v3_cross(v00, v10)), n1 = v3_norm(v3_cross(v10, v11));
    Vec3f n2 = v3_norm(v3_cross(v11, v01)), n3 = v3_norm(v3_cross(v01, v00));
    Float g0 = pbrt_angle_between(v3_neg(n0), n1);
    Float g1 = pbrt_angle_between(v3_neg(n1), n2);
    Float g2 = pbrt_angle_between(v3_neg(n2), n3);
    Float g3 = pbrt_angle_between(v3_neg(n3), n0);

    Float b0 = n0.z, b1 = n2.z, b0sq = b0 * b0;
    Float solid_angle = (Float)((f64)g0 + (f64)g1 + (f64)g2 + (f64)g3 - 2.0 * PBRT_PI_D);
    if (solid_angle < PBRT_F(1e-3)) {
        Vec3f pq = v3_sub(p_rect, s);
        return vec2(v3_dot(pq, ex) / v3_len_sq(ex), v3_dot(pq, ey) / v3_len_sq(ey));
    }

    Vec3f v = frame_to_local(r, v3_sub(p_rect, p_ref));
    Float xu = cf_clamp(v.x, x0, x1);
    Float yv = v.y;
    if (xu == PBRT_F(0.0)) xu = PBRT_F(1e-10);

    Float invcusq = PBRT_F(1.0) + z0sq / (xu * xu);
    Float fusq = invcusq - b0sq;
    Float fu = cf_copysign(cf_safe_sqrt(fusq), xu);
    Float sq = cf_safe_sqrt(pbrt_diff_of_products(b0, b0, b1, b1) + fusq);
    Float au = cf_atan2(-(b1 * fu) - cf_copysign(b0 * sq, fu * b0),
                      b0 * b1 - sq * cf_fabs(fu));
    if (au > PBRT_F(0.0)) au -= PBRT_F(2.0) * PBRT_PI;
    if (fu == PBRT_F(0.0)) au = PBRT_PI;
    Float u0 = (au + g2 + g3) / solid_angle;

    Float ddsq = xu * xu + z0sq;
    Float dd = cf_sqrt(ddsq);
    Float h0 = y0 / cf_sqrt(ddsq + y0sq);
    Float h1 = y1 / cf_sqrt(ddsq + y1sq);
    Float yvsq = yv * yv;
    Float dh = h0 - h1;
    Float dh2 = dh * dh;
    if (dh2 == PBRT_F(0.0))
        return vec2(cf_clamp(u0, PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.5));

    Float term0 = pbrt_diff_of_products(h0, h0, h0, h1);
    Float term1 = cf_fabs(dh) * cf_sqrt(yvsq * (ddsq + yvsq)) / (ddsq + yvsq);
    Float u1_0 = (term0 - term1) / dh2;
    Float u1_1 = (term0 + term1) / dh2;

    Float hv0 = cf_lerp(u1_0, h0, h1), hv1 = cf_lerp(u1_1, h0, h1);
    Float yz0 = (hv0 * dd) / cf_safe_sqrt(PBRT_F(1.0) - hv0 * hv0);
    Float yz1 = (hv1 * dd) / cf_safe_sqrt(PBRT_F(1.0) - hv1 * hv1);

    Float u1 = (cf_fabs(yz0 - yv) < cf_fabs(yz1 - yv)) ? u1_0 : u1_1;
    return vec2(cf_clamp(u0, PBRT_F(0.0), PBRT_F(1.0)), u1);
}

Vec2f pbrt_invert_bilinear(Vec2f p, const Vec2f vert[4]) {
    Vec2f a = vert[0], b = vert[1], c = vert[3], d = vert[2];
    Vec2f e = v2_sub(b, a);
    Vec2f f = v2_sub(d, a);
    Vec2f g = v2_add(v2_sub(a, b), v2_sub(c, d));
    Vec2f h = v2_sub(p, a);

    Float k2 = pbrt_diff_of_products(g.x, f.y, g.y, f.x);
    Float k1 = pbrt_diff_of_products(e.x, f.y, e.y, f.x) +
             pbrt_diff_of_products(h.x, g.y, h.y, g.x);
    Float k0 = pbrt_diff_of_products(h.x, e.y, h.y, e.x);

    if (cf_fabs(k2) < PBRT_F(0.001)) {
        if (k1 == PBRT_F(0.0)) return vec2(PBRT_F(0.0), PBRT_F(0.0));
        Float dx = e.x * k1 - g.x * k0;
        if (cf_fabs(dx) < PBRT_F(1e-5)) {
            Float dy = e.y * k1 - g.y * k0;
            return vec2(dy != PBRT_F(0.0) ? ((h.y * k1 + f.y * k0) / dy) : PBRT_F(0.0), -k0 / k1);
        }
        return vec2((h.x * k1 + f.x * k0) / dx, -k0 / k1);
    }

    Float v0, v1;
    if (!pbrt_quadratic_f32(k2, k1, k0, &v0, &v1))
        return vec2(PBRT_F(0.0), PBRT_F(0.0));

    Float den0 = e.x + g.x * v0;
    Float u = (cf_fabs(den0) > PBRT_F(1e-8)) ? ((h.x - f.x * v0) / den0)
                                    : pbrt_safe_div(h.y - f.y * v0, e.y + g.y * v0);
    if (u < PBRT_F(0.0) || u > PBRT_F(1.0) || v0 < PBRT_F(0.0) || v0 > PBRT_F(1.0)) {
        Float den1 = e.x + g.x * v1;
        Float u1 = (cf_fabs(den1) > PBRT_F(1e-8)) ? ((h.x - f.x * v1) / den1)
                                         : pbrt_safe_div(h.y - f.y * v1, e.y + g.y * v1);
        return vec2(u1, v1);
    }
    return vec2(u, v0);
}

Transform pbrt_xf_rotate_from_to(Vec3f from, Vec3f to) {
    Vec3f refl;
    if (cf_fabs(from.x) < PBRT_F(0.72) && cf_fabs(to.x) < PBRT_F(0.72))
        refl = vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    else if (cf_fabs(from.y) < PBRT_F(0.72) && cf_fabs(to.y) < PBRT_F(0.72))
        refl = vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0));
    else
        refl = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));

    Vec3f u = v3_sub(refl, from);
    Vec3f v = v3_sub(refl, to);
    Float uu = v3_dot(u, u), vv = v3_dot(v, v), uv = v3_dot(u, v);
    if (uu == PBRT_F(0.0) || vv == PBRT_F(0.0)) return xf_identity();

    Float ua[3] = { u.x, u.y, u.z };
    Float va[3] = { v.x, v.y, v.z };
    Mat4 r = mat4_identity();
    for (i32 i = 0; i < 3; ++i) {
        for (i32 j = 0; j < 3; ++j) {
            r.m[i][j] = ((i == j) ? PBRT_F(1.0) : PBRT_F(0.0))
                      - (PBRT_F(2.0) / uu) * ua[i] * ua[j]
                      - (PBRT_F(2.0) / vv) * va[i] * va[j]
                      + (PBRT_F(4.0) * uv / (uu * vv)) * va[i] * ua[j];
        }
    }
    return (Transform){ r, mat4_transpose(r), false };
}

void pbrt_si_init_geom(SurfaceInteraction *si, Vec3f p, Vec3f p_err, Vec2f uv, Vec3f wo,
                       Vec3f dpdu, Vec3f dpdv, Vec3f dndu, Vec3f dndv,
                       Float time, bool flip_normal, i32 face_index) {
    memset(si, 0, sizeof(*si));
    si->p = p;
    si->p_err = p_err;
    si->uv = uv;
    si->wo = v3_len_sq(wo) > PBRT_F(0.0) ? v3_norm_y_first(wo) : wo;
    si->dpdu = dpdu;
    si->dpdv = dpdv;
    si->dndu = dndu;
    si->dndv = dndv;
    si->time = time;
    si->face_index = face_index;
    si->material_id = -1;
    si->area_light_id = -1;
    si->medium_inside = -1;
    si->medium_outside = -1;

    Vec3f n = v3_norm_y_first(v3_cross(dpdu, dpdv));
    if (flip_normal) n = v3_neg(n);
    si->n = n;
    si->shading.n = n;
    si->shading.dpdu = dpdu;
    si->shading.dpdv = dpdv;
    si->shading.dndu = dndu;
    si->shading.dndv = dndv;
}

void pbrt_si_set_shading_geometry(SurfaceInteraction *si, Vec3f ns,
                                  Vec3f dpdus, Vec3f dpdvs, Vec3f dndus, Vec3f dndvs,
                                  bool orientation_is_authoritative) {
    si->shading.n = ns;
    if (orientation_is_authoritative)
        si->n = v3_face_forward(si->n, si->shading.n);
    else
        si->shading.n = v3_face_forward(si->shading.n, si->n);

    si->shading.dpdu = dpdus;
    si->shading.dpdv = dpdvs;
    si->shading.dndu = dndus;
    si->shading.dndv = dndvs;
    while (v3_len_sq(si->shading.dpdu) > PBRT_F(1e16) || v3_len_sq(si->shading.dpdv) > PBRT_F(1e16)) {
        si->shading.dpdu = v3_scale(si->shading.dpdu, PBRT_F(1e-8));
        si->shading.dpdv = v3_scale(si->shading.dpdv, PBRT_F(1e-8));
    }
}

/* ============================================================================
 * 2. Exact pbrt-v4 Interval Arithmetic (for Sphere & Cylinder Quadrics)
 * ============================================================================ */

typedef struct PbrtInterval {
    Float lo, hi;
} PbrtInterval;

PBRT_INLINE PbrtInterval iv_exact(Float v) { return (PbrtInterval){ v, v }; }
PBRT_INLINE PbrtInterval iv_from_err(Float v, Float err) {
    if (err == PBRT_F(0.0)) return (PbrtInterval){ v, v };
    return (PbrtInterval){ pbrt_next_float_down(v - err), pbrt_next_float_up(v + err) };
}
PBRT_INLINE Float iv_mid(PbrtInterval i) { return PBRT_F(0.5) * (i.lo + i.hi); }
PBRT_INLINE PbrtInterval iv_neg(PbrtInterval i) { return (PbrtInterval){ -i.hi, -i.lo }; }
PBRT_INLINE PbrtInterval iv_add(PbrtInterval a, PbrtInterval b) {
    Float lo = a.lo + b.lo, hi = a.hi + b.hi;
    if (a.lo == PBRT_F(0.0) && a.hi == PBRT_F(0.0) && b.lo == PBRT_F(0.0) && b.hi == PBRT_F(0.0))
        return (PbrtInterval){ PBRT_F(0.0), PBRT_F(0.0) };
    return (PbrtInterval){ pbrt_next_float_down(lo), pbrt_next_float_up(hi) };
}
PBRT_INLINE PbrtInterval iv_sub(PbrtInterval a, PbrtInterval b) {
    Float lo = a.lo - b.hi, hi = a.hi - b.lo;
    if (a.lo == PBRT_F(0.0) && a.hi == PBRT_F(0.0) && b.lo == PBRT_F(0.0) && b.hi == PBRT_F(0.0))
        return (PbrtInterval){ PBRT_F(0.0), PBRT_F(0.0) };
    return (PbrtInterval){ pbrt_next_float_down(lo), pbrt_next_float_up(hi) };
}
PBRT_INLINE PbrtInterval iv_mul(PbrtInterval a, PbrtInterval b) {
    if ((a.lo == PBRT_F(0.0) && a.hi == PBRT_F(0.0)) || (b.lo == PBRT_F(0.0) && b.hi == PBRT_F(0.0)))
        return (PbrtInterval){ PBRT_F(0.0), PBRT_F(0.0) };
#ifndef PBRT_FLOAT_AS_DOUBLE
    f32x4 va = { a.lo, a.hi, a.lo, a.hi };
    f32x4 vb = { b.lo, b.lo, b.hi, b.hi };
    f32x4 vp = va * vb;
    return (PbrtInterval){ pbrt_next_float_down(v4_hmin(vp)), pbrt_next_float_up(v4_hmax(vp)) };
#else
    Float p0 = a.lo * b.lo, p1 = a.hi * b.lo, p2 = a.lo * b.hi, p3 = a.hi * b.hi;
    Float lo = cf_min(cf_min(p0, p1), cf_min(p2, p3));
    Float hi = cf_max(cf_max(p0, p1), cf_max(p2, p3));
    return (PbrtInterval){ pbrt_next_float_down(lo), pbrt_next_float_up(hi) };
#endif
}
PBRT_INLINE PbrtInterval iv_scale(Float s, PbrtInterval a) {
    if (s == PBRT_F(0.0) || (a.lo == PBRT_F(0.0) && a.hi == PBRT_F(0.0)))
        return (PbrtInterval){ PBRT_F(0.0), PBRT_F(0.0) };
    if (s > PBRT_F(0.0))
        return (PbrtInterval){ pbrt_next_float_down(s * a.lo), pbrt_next_float_up(s * a.hi) };
    return (PbrtInterval){ pbrt_next_float_down(s * a.hi), pbrt_next_float_up(s * a.lo) };
}
PBRT_INLINE PbrtInterval iv_div(PbrtInterval a, PbrtInterval b) {
    if (b.lo <= PBRT_F(0.0) && b.hi >= PBRT_F(0.0))
        return (PbrtInterval){ -PBRT_INF, PBRT_INF };
#ifndef PBRT_FLOAT_AS_DOUBLE
    f32x4 va = { a.lo, a.hi, a.lo, a.hi };
    f32x4 vb = { b.lo, b.lo, b.hi, b.hi };
    f32x4 vq = va / vb;
    return (PbrtInterval){ pbrt_next_float_down(v4_hmin(vq)), pbrt_next_float_up(v4_hmax(vq)) };
#else
    Float q0 = a.lo / b.lo, q1 = a.hi / b.lo, q2 = a.lo / b.hi, q3 = a.hi / b.hi;
    Float lo = cf_min(cf_min(q0, q1), cf_min(q2, q3));
    Float hi = cf_max(cf_max(q0, q1), cf_max(q2, q3));
    return (PbrtInterval){ pbrt_next_float_down(lo), pbrt_next_float_up(hi) };
#endif
}
PBRT_INLINE PbrtInterval iv_sqr(PbrtInterval a) {
    if (a.lo == PBRT_F(0.0) && a.hi == PBRT_F(0.0))
        return (PbrtInterval){ PBRT_F(0.0), PBRT_F(0.0) };
    Float alow = cf_fabs(a.lo), ahigh = cf_fabs(a.hi);
    if (alow > ahigh) { Float tmp = alow; alow = ahigh; ahigh = tmp; }
    if (a.lo <= PBRT_F(0.0) && a.hi >= PBRT_F(0.0))
        return (PbrtInterval){ PBRT_F(0.0), pbrt_next_float_up(ahigh * ahigh) };
    return (PbrtInterval){ pbrt_next_float_down(alow * alow), pbrt_next_float_up(ahigh * ahigh) };
}
PBRT_INLINE PbrtInterval iv_sqrt(PbrtInterval a) {
    Float lo = a.lo <= PBRT_F(0.0) ? PBRT_F(0.0) : pbrt_next_float_down(cf_sqrt(a.lo));
    Float hi = a.hi <= PBRT_F(0.0) ? PBRT_F(0.0) : pbrt_next_float_up(cf_sqrt(a.hi));
    return (PbrtInterval){ lo, hi };
}

typedef struct Vec3i_iv {
    PbrtInterval x, y, z;
} Vec3iv;

static Vec3iv xf_inv_point_iv(const Transform *t, Vec3f p) {
    const Mat4 *m = &t->m_inv;
    Float xp = m->m[0][0] * p.x + m->m[0][1] * p.y + m->m[0][2] * p.z + m->m[0][3];
    Float yp = m->m[1][0] * p.x + m->m[1][1] * p.y + m->m[1][2] * p.z + m->m[1][3];
    Float zp = m->m[2][0] * p.x + m->m[2][1] * p.y + m->m[2][2] * p.z + m->m[2][3];
    Float wp = m->m[3][0] * p.x + m->m[3][1] * p.y + m->m[3][2] * p.z + m->m[3][3];
    Float g3 = pbrt_gamma(3);
    Float ex = g3 * (cf_fabs(m->m[0][0] * p.x) + cf_fabs(m->m[0][1] * p.y) +
                   cf_fabs(m->m[0][2] * p.z) + cf_fabs(m->m[0][3]));
    Float ey = g3 * (cf_fabs(m->m[1][0] * p.x) + cf_fabs(m->m[1][1] * p.y) +
                   cf_fabs(m->m[1][2] * p.z) + cf_fabs(m->m[1][3]));
    Float ez = g3 * (cf_fabs(m->m[2][0] * p.x) + cf_fabs(m->m[2][1] * p.y) +
                   cf_fabs(m->m[2][2] * p.z) + cf_fabs(m->m[2][3]));
    if (wp != PBRT_F(1.0) && wp != PBRT_F(0.0)) {
        Float inv = PBRT_F(1.0) / wp;
        xp *= inv; yp *= inv; zp *= inv;
        ex *= cf_fabs(inv); ey *= cf_fabs(inv); ez *= cf_fabs(inv);
    }
    return (Vec3iv){ iv_from_err(xp, ex), iv_from_err(yp, ey), iv_from_err(zp, ez) };
}

static Vec3iv xf_inv_vec_iv(const Transform *t, Vec3f v) {
    const Mat4 *m = &t->m_inv;
    Float xv = m->m[0][0] * v.x + m->m[0][1] * v.y + m->m[0][2] * v.z;
    Float yv = m->m[1][0] * v.x + m->m[1][1] * v.y + m->m[1][2] * v.z;
    Float zv = m->m[2][0] * v.x + m->m[2][1] * v.y + m->m[2][2] * v.z;
    Float g3 = pbrt_gamma(3);
    Float ex = g3 * (cf_fabs(m->m[0][0] * v.x) + cf_fabs(m->m[0][1] * v.y) + cf_fabs(m->m[0][2] * v.z));
    Float ey = g3 * (cf_fabs(m->m[1][0] * v.x) + cf_fabs(m->m[1][1] * v.y) + cf_fabs(m->m[1][2] * v.z));
    Float ez = g3 * (cf_fabs(m->m[2][0] * v.x) + cf_fabs(m->m[2][1] * v.y) + cf_fabs(m->m[2][2] * v.z));
    return (Vec3iv){ iv_from_err(xv, ex), iv_from_err(yv, ey), iv_from_err(zv, ez) };
}

/* ============================================================================
 * 3. Triangle Mesh & Watertight Woop-Benthin-Wald Intersection
 * ============================================================================ */

void pbrt_trimesh_destroy(PbrtTriangleMesh *mesh) {
    if (!mesh) return;
    sys_free(mesh->p);
    sys_free(mesh->n);
    sys_free(mesh->s);
    sys_free(mesh->uv);
    sys_free(mesh->indices);
    sys_free(mesh->face_indices);
    memset(mesh, 0, sizeof(*mesh));
}

bool pbrt_trimesh_from_triquad(const CTriQuadMesh *tq, const Transform *render_from_obj,
                               bool reverse_orientation, PbrtTriangleMesh *out_mesh) {
    memset(out_mesh, 0, sizeof(*out_mesh));
    if (!tq || tq->n_verts <= 0 || tq->n_tris <= 0 || !tq->p || !tq->tri_indices)
        return false;
    Transform id = xf_identity();
    const Transform *xf = render_from_obj ? render_from_obj : &id;

    out_mesh->n_verts = tq->n_verts;
    out_mesh->n_tris  = tq->n_tris;
    out_mesh->reverse_orientation = reverse_orientation;
    out_mesh->transform_swaps_handedness = xf->swaps_handedness;

    out_mesh->p = (Vec3f *)sys_alloc((usize)tq->n_verts * sizeof(Vec3f));
    out_mesh->indices = (i32 *)sys_alloc((usize)tq->n_tris * 3u * sizeof(i32));
    if (!out_mesh->p || !out_mesh->indices) {
        pbrt_trimesh_destroy(out_mesh);
        return false;
    }
    for (i32 i = 0; i < tq->n_verts; ++i) {
        Vec3f po = vec3(tq->p[3 * i + 0], tq->p[3 * i + 1], tq->p[3 * i + 2]);
        out_mesh->p[i] = xf_point(xf, po);
    }
    memcpy(out_mesh->indices, tq->tri_indices, (usize)tq->n_tris * 3u * sizeof(i32));

    if (tq->n) {
        out_mesh->n = (Vec3f *)sys_alloc((usize)tq->n_verts * sizeof(Vec3f));
        if (!out_mesh->n) { pbrt_trimesh_destroy(out_mesh); return false; }
        for (i32 i = 0; i < tq->n_verts; ++i) {
            Vec3f no = vec3(tq->n[3 * i + 0], tq->n[3 * i + 1], tq->n[3 * i + 2]);
            Vec3f nw = xf_normal(xf, no);
            if (reverse_orientation) nw = v3_neg(nw);
            out_mesh->n[i] = nw;
        }
    }
    if (tq->uv) {
        out_mesh->uv = (Vec2f *)sys_alloc((usize)tq->n_verts * sizeof(Vec2f));
        if (!out_mesh->uv) { pbrt_trimesh_destroy(out_mesh); return false; }
        for (i32 i = 0; i < tq->n_verts; ++i)
            out_mesh->uv[i] = vec2(tq->uv[2 * i + 0], tq->uv[2 * i + 1]);
    }
    if (tq->tri_face_indices) {
        out_mesh->face_indices = (i32 *)sys_alloc((usize)tq->n_tris * sizeof(i32));
        if (!out_mesh->face_indices) { pbrt_trimesh_destroy(out_mesh); return false; }
        memcpy(out_mesh->face_indices, tq->tri_face_indices, (usize)tq->n_tris * sizeof(i32));
    }
    return true;
}

Bounds3f pbrt_triangle_bounds(const PbrtTriangleMesh *mesh, i32 tri_idx) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    return bounds3f_union_pt(bounds3f_make(mesh->p[v[0]], mesh->p[v[1]]), mesh->p[v[2]]);
}

Float pbrt_triangle_area(const PbrtTriangleMesh *mesh, i32 tri_idx) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    Vec3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
    return PBRT_F(0.5) * v3_len(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
}

Float pbrt_triangle_solid_angle(const PbrtTriangleMesh *mesh, i32 tri_idx, Vec3f p) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    Vec3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
    return pbrt_spherical_triangle_area(v3_norm(v3_sub(p0, p)),
                                        v3_norm(v3_sub(p1, p)),
                                        v3_norm(v3_sub(p2, p)));
}

bool pbrt_intersect_triangle_raw(Ray ray, Float t_max, Vec3f p0, Vec3f p1, Vec3f p2,
                                 PbrtTriHit *out_hit) {
    if (v3_len_sq(v3_cross(v3_sub(p2, p0), v3_sub(p1, p0))) == PBRT_F(0.0))
        return false;
    if (!(t_max > PBRT_F(0.0)))
        return false;

    Vec3f p0t = v3_sub(p0, ray.o);
    Vec3f p1t = v3_sub(p1, ray.o);
    Vec3f p2t = v3_sub(p2, ray.o);

    i32 kz = v3_max_dim(v3_abs(ray.d));
    i32 kx = (kz == 2) ? 0 : (kz + 1);
    i32 ky = (kx == 2) ? 0 : (kx + 1);

    Float dx = v3_comp(ray.d, kx);
    Float dy = v3_comp(ray.d, ky);
    Float dz = v3_comp(ray.d, kz);
    if (dz == PBRT_F(0.0) || cf_isnan(dx) || cf_isnan(dy) || cf_isnan(dz))
        return false;

    Float sx = -dx / dz;
    Float sy = -dy / dz;
    Float sz = PBRT_F(1.0) / dz;

    Float p0z0 = v3_comp(p0t, kz), p1z0 = v3_comp(p1t, kz), p2z0 = v3_comp(p2t, kz);
    Float p0x  = cf_fma(sx, p0z0, v3_comp(p0t, kx));
    Float p0y  = cf_fma(sy, p0z0, v3_comp(p0t, ky));
    Float p1x  = cf_fma(sx, p1z0, v3_comp(p1t, kx));
    Float p1y  = cf_fma(sy, p1z0, v3_comp(p1t, ky));
    Float p2x  = cf_fma(sx, p2z0, v3_comp(p2t, kx));
    Float p2y  = cf_fma(sy, p2z0, v3_comp(p2t, ky));

    Float e0 = pbrt_diff_of_products(p1x, p2y, p1y, p2x);
    Float e1 = pbrt_diff_of_products(p2x, p0y, p2y, p0x);
    Float e2 = pbrt_diff_of_products(p0x, p1y, p0y, p1x);

#ifndef PBRT_FLOAT_AS_DOUBLE
    if (PBRT_UNLIKELY(e0 == PBRT_F(0.0) || e1 == PBRT_F(0.0) || e2 == PBRT_F(0.0))) {
        e0 = (Float)((f64)p2y * (f64)p1x - (f64)p2x * (f64)p1y);
        e1 = (Float)((f64)p0y * (f64)p2x - (f64)p0x * (f64)p2y);
        e2 = (Float)((f64)p1y * (f64)p0x - (f64)p1x * (f64)p0y);
    }
#endif

    if ((e0 < PBRT_F(0.0) || e1 < PBRT_F(0.0) || e2 < PBRT_F(0.0)) && (e0 > PBRT_F(0.0) || e1 > PBRT_F(0.0) || e2 > PBRT_F(0.0)))
        return false;
    Float det = e0 + e1 + e2;
    if (det == PBRT_F(0.0))
        return false;

    Float p0z = sz * p0z0;
    Float p1z = sz * p1z0;
    Float p2z = sz * p2z0;
    Float t_scaled = cf_fma(e2, p2z, cf_fma(e1, p1z, e0 * p0z));
    if (det < PBRT_F(0.0)) {
        if (t_scaled >= PBRT_F(0.0) || t_scaled < t_max * det) return false;
    } else {
        if (t_scaled <= PBRT_F(0.0) || t_scaled > t_max * det) return false;
    }

    Float inv_det = PBRT_F(1.0) / det;
    Float b0 = e0 * inv_det;
    Float b1 = e1 * inv_det;
    Float b2 = e2 * inv_det;
    Float t  = t_scaled * inv_det;

    /* Exact pbrt-v4 conservative t > deltaT self-intersection guard */
    Float max_zt  = cf_max(cf_fabs(p0z), cf_max(cf_fabs(p1z), cf_fabs(p2z)));
    Float delta_z = pbrt_gamma(3) * max_zt;
    Float max_xt  = cf_max(cf_fabs(p0x), cf_max(cf_fabs(p1x), cf_fabs(p2x)));
    Float max_yt  = cf_max(cf_fabs(p0y), cf_max(cf_fabs(p1y), cf_fabs(p2y)));
    Float delta_x = pbrt_gamma(5) * (max_xt + max_zt);
    Float delta_y = pbrt_gamma(5) * (max_yt + max_zt);
    Float delta_e = PBRT_F(2.0) * (pbrt_gamma(2) * max_xt * max_yt + delta_y * max_xt + delta_x * max_yt);
    Float max_e   = cf_max(cf_fabs(e0), cf_max(cf_fabs(e1), cf_fabs(e2)));
    Float delta_t = PBRT_F(3.0) * (pbrt_gamma(3) * max_e * max_zt + delta_e * max_zt + delta_z * max_e)
                * cf_fabs(inv_det);
    if (!(t > delta_t))
        return false;

    if (out_hit) {
        out_hit->b0 = b0;
        out_hit->b1 = b1;
        out_hit->b2 = b2;
        out_hit->t  = t;
    }
    return true;
}

/* A Point3fi stores outward-rounded endpoints. Both the midpoint and half
 * width are read back before transforming it and before spawning a ray.
 * Keeping just the nominal gamma bound changes medium shadow RNG keys. */
static void round_hit_bounds(Vec3f *p, Vec3f *error) {
    PbrtInterval x = iv_from_err(p->x, error->x);
    PbrtInterval y = iv_from_err(p->y, error->y);
    PbrtInterval z = iv_from_err(p->z, error->z);
    *p = vec3(iv_mid(x), iv_mid(y), iv_mid(z));
    *error = v3_scale(vec3(x.hi - x.lo, y.hi - y.lo, z.hi - z.lo), PBRT_F(0.5));
}

void pbrt_triangle_sample_point(Vec3f p0, Vec3f p1, Vec3f p2, Vec3f b,
                                Vec3f *point, Vec3f *error) {
    Vec3f s0 = v3_scale(p0, b.x), s1 = v3_scale(p1, b.y);
    Vec3f p01 = v3_add(s0, s1);
    *point = vec3(cf_fma(b.z, p2.x, p01.x), cf_fma(b.z, p2.y, p01.y), cf_fma(b.z, p2.z, p01.z));
    // The error estimate uses the reconstructed weight, not the sampled b.z.
    Vec3f s2 = v3_scale(p2, PBRT_F(1.0) - b.x - b.y);
    *error = v3_scale(v3_add(v3_add(v3_abs(s0), v3_abs(s1)), v3_abs(s2)), pbrt_gamma(6));
    round_hit_bounds(point, error);
}

void pbrt_triangle_interaction_from_hit(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                        PbrtTriHit hit, Float time, Vec3f wo,
                                        SurfaceInteraction *out_si) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    pbrt_triangle_interaction_from_vertices(mesh, tri_idx, mesh->p[v[0]], mesh->p[v[1]],
                                            mesh->p[v[2]], hit, time, wo, out_si);
}

void pbrt_triangle_interaction_from_vertices(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                             Vec3f p0, Vec3f p1, Vec3f p2,
                                             PbrtTriHit hit, Float time, Vec3f wo,
                                             SurfaceInteraction *out_si) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    Vec2f uv[3];
    if (mesh->uv) {
        uv[0] = mesh->uv[v[0]];
        uv[1] = mesh->uv[v[1]];
        uv[2] = mesh->uv[v[2]];
    } else {
        uv[0] = vec2(PBRT_F(0.0), PBRT_F(0.0));
        uv[1] = vec2(PBRT_F(1.0), PBRT_F(0.0));
        uv[2] = vec2(PBRT_F(1.0), PBRT_F(1.0));
    }

    Vec2f duv02 = v2_sub(uv[0], uv[2]);
    Vec2f duv12 = v2_sub(uv[1], uv[2]);
    Vec3f dp02  = v3_sub(p0, p2);
    Vec3f dp12  = v3_sub(p1, p2);
    Float det = pbrt_diff_of_products(duv02.x, duv12.y, duv02.y, duv12.x);

    Vec3f dpdu = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), dpdv = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    bool degen_uv = cf_fabs(det) < PBRT_F(1e-9);
    if (!degen_uv) {
        Float inv_det = PBRT_F(1.0) / det;
        dpdu = vec3(pbrt_diff_of_products(duv12.y, dp02.x, duv02.y, dp12.x) * inv_det,
                    pbrt_diff_of_products(duv12.y, dp02.y, duv02.y, dp12.y) * inv_det,
                    pbrt_diff_of_products(duv12.y, dp02.z, duv02.y, dp12.z) * inv_det);
        dpdv = vec3(pbrt_diff_of_products(duv02.x, dp12.x, duv12.x, dp02.x) * inv_det,
                    pbrt_diff_of_products(duv02.x, dp12.y, duv12.x, dp02.y) * inv_det,
                    pbrt_diff_of_products(duv02.x, dp12.z, duv12.x, dp02.z) * inv_det);
    }
    if (degen_uv || v3_len_sq(v3_cross(dpdu, dpdv)) == PBRT_F(0.0)) {
        Vec3f ng = v3_cross(v3_sub(p2, p0), v3_sub(p1, p0));
        if (v3_len_sq(ng) == PBRT_F(0.0)) {
            f64 ax = (f64)p2.x - (f64)p0.x, ay = (f64)p2.y - (f64)p0.y, az = (f64)p2.z - (f64)p0.z;
            f64 bx = (f64)p1.x - (f64)p0.x, by = (f64)p1.y - (f64)p0.y, bz = (f64)p1.z - (f64)p0.z;
            ng = vec3((Float)(ay * bz - az * by),
                      (Float)(az * bx - ax * bz),
                      (Float)(ax * by - ay * bx));
        }
        pbrt_coordinate_system(v3_norm(ng), &dpdu, &dpdv);
    }

    Vec3f s0 = v3_scale(p0, hit.b0);
    Vec3f s1 = v3_scale(p1, hit.b1);
    Vec3f s2 = v3_scale(p2, hit.b2);
    Vec3f p_hit = v3_add(v3_add(s0, s1), s2);
    Vec3f p_err = v3_scale(v3_add(v3_add(v3_abs(s0), v3_abs(s1)), v3_abs(s2)), pbrt_gamma(7));
    round_hit_bounds(&p_hit, &p_err);
    Vec2f uv_hit = vec2(hit.b0 * uv[0].x + hit.b1 * uv[1].x + hit.b2 * uv[2].x,
                        hit.b0 * uv[0].y + hit.b1 * uv[1].y + hit.b2 * uv[2].y);

    bool flip_normal = mesh->reverse_orientation ^ mesh->transform_swaps_handedness;
    i32 face_index = mesh->face_indices ? mesh->face_indices[tri_idx] : 0;

    pbrt_si_init_geom(out_si, p_hit, p_err, uv_hit, wo, dpdu, dpdv,
                      vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)),
                      time, flip_normal, face_index);

    /* Exact v4 geometric normal override from Cross(dp02, dp12) */
    Vec3f gn = v3_norm_y_first(v3_cross(dp02, dp12));
    if (flip_normal) gn = v3_neg(gn);
    out_si->n = out_si->shading.n = gn;

    if (mesh->n || mesh->s) {
        Vec3f ns;
        if (mesh->n) {
            ns = v3_add(v3_add(v3_scale(mesh->n[v[0]], hit.b0),
                               v3_scale(mesh->n[v[1]], hit.b1)),
                        v3_scale(mesh->n[v[2]], hit.b2));
            ns = (v3_len_sq(ns) > PBRT_F(0.0)) ? v3_norm_y_first(ns) : out_si->n;
        } else {
            ns = out_si->n;
        }

        Vec3f ss;
        if (mesh->s) {
            ss = v3_add(v3_add(v3_scale(mesh->s[v[0]], hit.b0),
                               v3_scale(mesh->s[v[1]], hit.b1)),
                        v3_scale(mesh->s[v[2]], hit.b2));
            if (v3_len_sq(ss) == PBRT_F(0.0)) ss = out_si->dpdu;
        } else {
            ss = out_si->dpdu;
        }

        Vec3f ts = v3_cross(ns, ss);
        if (v3_len_sq(ts) > PBRT_F(0.0))
            ss = v3_cross(ts, ns);
        else
            pbrt_coordinate_system(ns, &ss, &ts);

        Vec3f dndu = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), dndv = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
        if (mesh->n) {
            Vec3f dn1 = v3_sub(mesh->n[v[0]], mesh->n[v[2]]);
            Vec3f dn2 = v3_sub(mesh->n[v[1]], mesh->n[v[2]]);
            if (degen_uv) {
                Vec3f dn = v3_cross(v3_sub(mesh->n[v[2]], mesh->n[v[0]]),
                                    v3_sub(mesh->n[v[1]], mesh->n[v[0]]));
                if (v3_len_sq(dn) > PBRT_F(0.0))
                    pbrt_coordinate_system(v3_norm(dn), &dndu, &dndv);
            } else {
                Float inv_det = PBRT_F(1.0) / det;
                dndu = vec3(pbrt_diff_of_products(duv12.y, dn1.x, duv02.y, dn2.x) * inv_det,
                            pbrt_diff_of_products(duv12.y, dn1.y, duv02.y, dn2.y) * inv_det,
                            pbrt_diff_of_products(duv12.y, dn1.z, duv02.y, dn2.z) * inv_det);
                dndv = vec3(pbrt_diff_of_products(duv02.x, dn2.x, duv12.x, dn1.x) * inv_det,
                            pbrt_diff_of_products(duv02.x, dn2.y, duv12.x, dn1.y) * inv_det,
                            pbrt_diff_of_products(duv02.x, dn2.z, duv12.x, dn1.z) * inv_det);
            }
        }
        pbrt_si_set_shading_geometry(out_si, ns, ss, ts, dndu, dndv, true);
    }
}

bool pbrt_triangle_intersect(const PbrtTriangleMesh *mesh, i32 tri_idx,
                             Ray ray, Float t_max,
                             SurfaceInteraction *out_si, Float *out_t_hit) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    PbrtTriHit hit;
    if (!pbrt_intersect_triangle_raw(ray, t_max, mesh->p[v[0]], mesh->p[v[1]], mesh->p[v[2]], &hit))
        return false;
    if (out_si)
        pbrt_triangle_interaction_from_hit(mesh, tri_idx, hit, ray.time, v3_neg(ray.d), out_si);
    if (out_t_hit)
        *out_t_hit = hit.t;
    return true;
}

bool pbrt_triangle_intersect_p(const PbrtTriangleMesh *mesh, i32 tri_idx,
                               Ray ray, Float t_max) {
    const i32 *v = &mesh->indices[3 * tri_idx];
    return pbrt_intersect_triangle_raw(ray, t_max, mesh->p[v[0]], mesh->p[v[1]], mesh->p[v[2]], nullptr);
}

PbrtShapeSample pbrt_triangle_sample(const PbrtTriangleMesh *mesh, i32 tri_idx, Vec2f u) {
    PbrtShapeSample ss = {0};
    const i32 *v = &mesh->indices[3 * tri_idx];
    Vec3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
    Float area = PBRT_F(0.5) * v3_len(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
    if (!(area > PBRT_F(0.0))) return ss;

    Vec3f b = pbrt_sample_uniform_triangle(u);
    pbrt_triangle_sample_point(p0, p1, p2, b, &ss.p, &ss.p_err);

    Vec3f n = v3_norm(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
    if (mesh->n) {
        Vec3f ns = v3_add(v3_add(v3_scale(mesh->n[v[0]], b.x),
                                 v3_scale(mesh->n[v[1]], b.y)),
                          v3_scale(mesh->n[v[2]], b.z));
        if (v3_len_sq(ns) > PBRT_F(0.0)) n = v3_face_forward(n, ns);
    } else if (mesh->reverse_orientation ^ mesh->transform_swaps_handedness) {
        n = v3_neg(n);
    }
    ss.n = n;

    if (mesh->uv) {
        Vec2f uv0 = mesh->uv[v[0]], uv1 = mesh->uv[v[1]], uv2 = mesh->uv[v[2]];
        ss.uv = vec2(b.x * uv0.x + b.y * uv1.x + b.z * uv2.x,
                     b.x * uv0.y + b.y * uv1.y + b.z * uv2.y);
    } else {
        ss.uv = vec2(b.y + b.z, b.z);
    }
    ss.pdf = PBRT_F(1.0) / area;
    ss.valid = true;
    return ss;
}

Float pbrt_triangle_pdf(const PbrtTriangleMesh *mesh, i32 tri_idx) {
    Float area = pbrt_triangle_area(mesh, tri_idx);
    return area > PBRT_F(0.0) ? (PBRT_F(1.0) / area) : PBRT_F(0.0);
}

static constexpr Float TRI_MIN_SPHERICAL_AREA = PBRT_F(3e-4);
static constexpr Float TRI_MAX_SPHERICAL_AREA = PBRT_F(6.22);

PbrtShapeSample pbrt_triangle_sample_from_ctx(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                              const PbrtShapeSampleContext *ctx, Vec2f u) {
    PbrtShapeSample invalid = {0};
    const i32 *v = &mesh->indices[3 * tri_idx];
    Vec3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];

    Float solid_angle = pbrt_triangle_solid_angle(mesh, tri_idx, ctx->p);
    if (solid_angle < TRI_MIN_SPHERICAL_AREA || solid_angle > TRI_MAX_SPHERICAL_AREA) {
        PbrtShapeSample ss = pbrt_triangle_sample(mesh, tri_idx, u);
        if (!ss.valid) return invalid;
        ss.time = ctx->time;
        Vec3f wi = v3_sub(ss.p, ctx->p);
        Float d2 = v3_len_sq(wi);
        if (d2 == PBRT_F(0.0)) return invalid;
        wi = v3_div(wi, cf_sqrt(d2));
        Float denom = v3_abs_dot(ss.n, v3_neg(wi)) / d2;
        if (!(denom > PBRT_F(0.0))) return invalid;
        ss.pdf /= denom;
        if (cf_isinf(ss.pdf) || cf_isnan(ss.pdf)) return invalid;
        return ss;
    }

    Vec3f pts[3] = {p0, p1, p2};
    Float pdf = PBRT_F(1.0);
    if (ctx->ns.x != PBRT_F(0.0) || ctx->ns.y != PBRT_F(0.0) || ctx->ns.z != PBRT_F(0.0))
        pdf = pbrt_triangle_cosine_warp(pts, ctx->p, ctx->ns, &u, true);

    Float tri_pdf = PBRT_F(0.0);
    Vec3f b = pbrt_sample_spherical_triangle(pts, ctx->p, u, &tri_pdf);
    if (tri_pdf == PBRT_F(0.0)) return invalid;
    pdf *= tri_pdf;

    PbrtShapeSample ss = {0};
    pbrt_triangle_sample_point(p0, p1, p2, b, &ss.p, &ss.p_err);
    Vec3f n = v3_norm(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
    if (mesh->n) {
        Vec3f ns = v3_add(v3_add(v3_scale(mesh->n[v[0]], b.x),
                                 v3_scale(mesh->n[v[1]], b.y)),
                          v3_scale(mesh->n[v[2]], b.z));
        if (v3_len_sq(ns) > PBRT_F(0.0)) n = v3_face_forward(n, ns);
    } else if (mesh->reverse_orientation ^ mesh->transform_swaps_handedness) {
        n = v3_neg(n);
    }
    ss.n = n;
    if (mesh->uv) {
        Vec2f uv0 = mesh->uv[v[0]], uv1 = mesh->uv[v[1]], uv2 = mesh->uv[v[2]];
        ss.uv = vec2(b.x * uv0.x + b.y * uv1.x + b.z * uv2.x,
                     b.x * uv0.y + b.y * uv1.y + b.z * uv2.y);
    } else {
        ss.uv = vec2(b.y + b.z, b.z);
    }
    ss.time = ctx->time;
    ss.pdf = pdf;
    ss.valid = true;
    return ss;
}

Float pbrt_triangle_pdf_from_ctx(const PbrtTriangleMesh *mesh, i32 tri_idx,
                               const PbrtShapeSampleContext *ctx, Vec3f wi) {
    Float solid_angle = pbrt_triangle_solid_angle(mesh, tri_idx, ctx->p);
    if (solid_angle < TRI_MIN_SPHERICAL_AREA || solid_angle > TRI_MAX_SPHERICAL_AREA) {
        Ray ray = pbrt_ssc_spawn_ray(ctx, wi);
        SurfaceInteraction si;
        Float t_hit = PBRT_F(0.0);
        if (!pbrt_triangle_intersect(mesh, tri_idx, ray, PBRT_INF, &si, &t_hit))
            return PBRT_F(0.0);
        Float area = pbrt_triangle_area(mesh, tri_idx);
        Float denom = area * v3_abs_dot(si.n, v3_neg(wi));
        if (!(denom > PBRT_F(0.0))) return PBRT_F(0.0);
        Float pdf = v3_dist_sq(ctx->p, si.p) / denom;
        return (cf_isinf(pdf) || cf_isnan(pdf)) ? PBRT_F(0.0) : pdf;
    }

    Float pdf = PBRT_F(1.0) / solid_angle;
    if (ctx->ns.x != PBRT_F(0.0) || ctx->ns.y != PBRT_F(0.0) || ctx->ns.z != PBRT_F(0.0)) {
        const i32 *v = &mesh->indices[3 * tri_idx];
        Vec3f pts[3] = { mesh->p[v[0]], mesh->p[v[1]], mesh->p[v[2]] };
        Vec2f u = pbrt_invert_spherical_triangle_sample(pts, ctx->p, wi);
        pdf *= pbrt_triangle_cosine_warp(pts, ctx->p, ctx->ns, &u, false);
    }
    return pdf;
}

/* ============================================================================
 * 4. Bilinear Patch Mesh ([p00, p10, p01, p11])
 * ============================================================================ */

void pbrt_blpmesh_destroy(PbrtBilinearPatchMesh *mesh) {
    if (!mesh) return;
    sys_free(mesh->p);
    sys_free(mesh->n);
    sys_free(mesh->uv);
    sys_free(mesh->indices);
    sys_free(mesh->face_indices);
    memset(mesh, 0, sizeof(*mesh));
}

bool pbrt_blpmesh_from_triquad(const CTriQuadMesh *tq, const Transform *render_from_obj,
                               bool reverse_orientation, PbrtBilinearPatchMesh *out_mesh) {
    memset(out_mesh, 0, sizeof(*out_mesh));
    if (!tq || tq->n_verts <= 0 || tq->n_quads <= 0 || !tq->p || !tq->quad_indices)
        return false;
    Transform id = xf_identity();
    const Transform *xf = render_from_obj ? render_from_obj : &id;

    out_mesh->n_verts = tq->n_verts;
    out_mesh->n_patches = tq->n_quads;
    out_mesh->reverse_orientation = reverse_orientation;
    out_mesh->transform_swaps_handedness = xf->swaps_handedness;

    out_mesh->p = (Vec3f *)sys_alloc((usize)tq->n_verts * sizeof(Vec3f));
    out_mesh->indices = (i32 *)sys_alloc((usize)tq->n_quads * 4u * sizeof(i32));
    if (!out_mesh->p || !out_mesh->indices) {
        pbrt_blpmesh_destroy(out_mesh);
        return false;
    }
    for (i32 i = 0; i < tq->n_verts; ++i)
        out_mesh->p[i] = xf_point(xf, vec3(tq->p[3 * i + 0], tq->p[3 * i + 1], tq->p[3 * i + 2]));
    memcpy(out_mesh->indices, tq->quad_indices, (usize)tq->n_quads * 4u * sizeof(i32));

    if (tq->n) {
        out_mesh->n = (Vec3f *)sys_alloc((usize)tq->n_verts * sizeof(Vec3f));
        if (!out_mesh->n) { pbrt_blpmesh_destroy(out_mesh); return false; }
        for (i32 i = 0; i < tq->n_verts; ++i) {
            Vec3f nw = xf_normal(xf, vec3(tq->n[3 * i + 0], tq->n[3 * i + 1], tq->n[3 * i + 2]));
            if (reverse_orientation) nw = v3_neg(nw);
            out_mesh->n[i] = nw;
        }
    }
    if (tq->uv) {
        out_mesh->uv = (Vec2f *)sys_alloc((usize)tq->n_verts * sizeof(Vec2f));
        if (!out_mesh->uv) { pbrt_blpmesh_destroy(out_mesh); return false; }
        for (i32 i = 0; i < tq->n_verts; ++i)
            out_mesh->uv[i] = vec2(tq->uv[2 * i + 0], tq->uv[2 * i + 1]);
    }
    if (tq->quad_face_indices) {
        out_mesh->face_indices = (i32 *)sys_alloc((usize)tq->n_quads * sizeof(i32));
        if (!out_mesh->face_indices) { pbrt_blpmesh_destroy(out_mesh); return false; }
        memcpy(out_mesh->face_indices, tq->quad_face_indices, (usize)tq->n_quads * sizeof(i32));
    }
    return true;
}

static bool blp_pts_are_rect(Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11) {
    if ((p00.x == p01.x && p00.y == p01.y && p00.z == p01.z) ||
        (p01.x == p11.x && p01.y == p11.y && p01.z == p11.z) ||
        (p11.x == p10.x && p11.y == p10.y && p11.z == p10.z) ||
        (p10.x == p00.x && p10.y == p00.y && p10.z == p00.z))
        return false;
    Vec3f cr = v3_cross(v3_sub(p10, p00), v3_sub(p01, p00));
    if (v3_len_sq(cr) == PBRT_F(0.0)) return false;
    Vec3f n = v3_norm(cr);
    if (v3_abs_dot(v3_norm(v3_sub(p11, p00)), n) > PBRT_F(1e-5))
        return false;
    Vec3f pc = v3_scale(v3_add(v3_add(p00, p01), v3_add(p10, p11)), PBRT_F(0.25));
    Float d2[4] = {
        v3_dist_sq(p00, pc), v3_dist_sq(p01, pc),
        v3_dist_sq(p10, pc), v3_dist_sq(p11, pc)
    };
    if (d2[0] == PBRT_F(0.0)) return false;
    for (i32 i = 1; i < 4; ++i)
        if (cf_fabs(d2[i] - d2[0]) / d2[0] > PBRT_F(1e-4))
            return false;
    return true;
}

Bounds3f pbrt_blp_bounds(const PbrtBilinearPatchMesh *mesh, i32 patch_idx) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    return bounds3f_union(bounds3f_make(mesh->p[v[0]], mesh->p[v[2]]),
                          bounds3f_make(mesh->p[v[1]], mesh->p[v[3]]));
}

bool pbrt_blp_is_rectangle(const PbrtBilinearPatchMesh *mesh, i32 patch_idx) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    return blp_pts_are_rect(mesh->p[v[0]], mesh->p[v[1]], mesh->p[v[2]], mesh->p[v[3]]);
}

Float pbrt_blp_area(const PbrtBilinearPatchMesh *mesh, i32 patch_idx) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    Vec3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Vec3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];
    if (blp_pts_are_rect(p00, p10, p01, p11))
        return v3_dist(p00, p01) * v3_dist(p00, p10);

    constexpr i32 na = 3;
    Vec3f grid[na + 1][na + 1];
    for (i32 i = 0; i <= na; ++i) {
        Float u = (Float)i / (Float)na;
        for (i32 j = 0; j <= na; ++j) {
            Float vv = (Float)j / (Float)na;
            grid[i][j] = v3_lerp(u, v3_lerp(vv, p00, p01), v3_lerp(vv, p10, p11));
        }
    }
    Float area = PBRT_F(0.0);
    for (i32 i = 0; i < na; ++i)
        for (i32 j = 0; j < na; ++j)
            area += PBRT_F(0.5) * v3_len(v3_cross(v3_sub(grid[i + 1][j + 1], grid[i][j]),
                                           v3_sub(grid[i + 1][j], grid[i][j + 1])));
    return area;
}

typedef enum { BLP_ANY, BLP_CLOSEST, BLP_ALL } BLPQuery;

PBRT_INLINE Float4 blp_diff_of_products(Float4 a, Float4 b, Float4 c, Float4 d) {
    Float4 cd = c * d;
    return __builtin_elementwise_fma(a, b, -cd) + __builtin_elementwise_fma(-c, d, cd);
}

PBRT_INLINE i32 blp_solve(Ray ray, Float t_max, Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                          BLPQuery query, PbrtBLPHit *out_hits) {
    if (!(t_max > PBRT_F(0.0))) return 0;

    /* Three scalar triple products, evaluated in parallel. Each lane uses
     * the same compensated cross product and dot order as v3_cross/v3_dot. */
    Vec3f e = v3_sub(p10, p00), f = v3_sub(p01, p11);
    Vec3f o0 = v3_sub(p00, ray.o), o1 = v3_sub(p10, ray.o);
    Vec3f e0 = v3_sub(p01, p00), e1 = v3_sub(p11, p10);
    Float4 ux = { e.x, o0.x, o1.x, 0 }, vx = { f.x, ray.d.x, ray.d.x, 0 };
    Float4 uy = { e.y, o0.y, o1.y, 0 }, vy = { f.y, ray.d.y, ray.d.y, 0 };
    Float4 uz = { e.z, o0.z, o1.z, 0 }, vz = { f.z, ray.d.z, ray.d.z, 0 };
    Float4 cx = blp_diff_of_products(uy, vz, uz, vy);
    Float4 cy = blp_diff_of_products(uz, vx, ux, vz);
    Float4 cz = blp_diff_of_products(ux, vy, uy, vx);
    Float4 dots = cx * (Float4){ ray.d.x, e0.x, e1.x, 0 } +
                 cy * (Float4){ ray.d.y, e0.y, e1.y, 0 } +
                 cz * (Float4){ ray.d.z, e0.z, e1.z, 0 };
    Float a = dots[0], c = dots[1], b = dots[2] - (a + c);

    Float u1, u2;
    if (!pbrt_quadratic_f32(a, b, c, &u1, &u2))
        return 0;

    bool valid1 = u1 >= PBRT_F(0.0) && u1 <= PBRT_F(1.0);
    bool valid2 = u2 != u1 && u2 >= PBRT_F(0.0) && u2 <= PBRT_F(1.0);
    if (!valid1 && !valid2) return 0;

    i32 n_hits = 0;
    i32 n_roots = valid1 && valid2 ? 2 : 1;
    for (i32 r = 0; r < n_roots; ++r) {
        Float ur = (valid1 && r == 0) ? u1 : u2;

        Vec3f uo = v3_lerp(ur, p00, p10);
        Vec3f ud = v3_sub(v3_lerp(ur, p01, p11), uo);
        Vec3f delta_o = v3_sub(uo, ray.o);
        Vec3f perp = v3_cross(ray.d, ud);
        Float p2 = v3_len_sq(perp);
        if (!(p2 > PBRT_F(0.0))) continue;

        Mat3 mv = {{
            { delta_o.x, ray.d.x, perp.x },
            { delta_o.y, ray.d.y, perp.y },
            { delta_o.z, ray.d.z, perp.z }
        }};
        Mat3 mt = {{
            { delta_o.x, ud.x, perp.x },
            { delta_o.y, ud.y, perp.y },
            { delta_o.z, ud.z, perp.z }
        }};
        Float vr = mat3_det(mv);
        if (!(vr >= PBRT_F(0.0) && vr <= p2)) continue;
        Float tr = mat3_det(mt);
        /* Only surviving roots need the ray/patch error bound. */
        Float eps = pbrt_gamma(30) * (v3_max_comp(v3_abs(ray.o)) + v3_max_comp(v3_abs(ray.d)) +
                                    v3_max_comp(v3_abs(p00)) + v3_max_comp(v3_abs(p10)) +
                                    v3_max_comp(v3_abs(p01)) + v3_max_comp(v3_abs(p11)));
        if (!(tr > p2 * eps)) continue;
        Float t = tr / p2;
        if (!(t < t_max)) continue;
        if (query == BLP_ANY) return 1;
        if (query == BLP_CLOSEST) {
            t_max = t;
            n_hits = 0;
        }
        out_hits[n_hits++] = (PbrtBLPHit){ vec2(ur, vr / p2), t };
    }
    if (query == BLP_ALL && n_hits == 2 && out_hits[1].t < out_hits[0].t) {
        PbrtBLPHit tmp = out_hits[0];
        out_hits[0] = out_hits[1];
        out_hits[1] = tmp;
    }
    return n_hits;
}

i32 pbrt_intersect_blp_raw_all(Ray ray, Float t_max,
                               Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                               PbrtBLPHit out_hits[2]) {
    return blp_solve(ray, t_max, p00, p10, p01, p11, BLP_ALL, out_hits);
}

bool pbrt_intersect_blp_raw(Ray ray, Float t_max,
                            Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                            PbrtBLPHit *out_hit) {
    if (!out_hit)
        return blp_solve(ray, t_max, p00, p10, p01, p11, BLP_ANY, nullptr) != 0;
    return blp_solve(ray, t_max, p00, p10, p01, p11, BLP_CLOSEST, out_hit) != 0;
}

void pbrt_blp_interaction_from_hit(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                                   Vec2f uv, Float time, Vec3f wo,
                                   SurfaceInteraction *out_si) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    Vec3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Vec3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    Vec3f pu0 = v3_lerp(uv.y, p00, p01), pu1 = v3_lerp(uv.y, p10, p11);
    Vec3f p   = v3_lerp(uv.x, pu0, pu1);
    Vec3f dpdu = v3_sub(pu1, pu0);
    Vec3f dpdv = v3_sub(v3_lerp(uv.x, p01, p11), v3_lerp(uv.x, p00, p10));

    Vec2f st = uv;
    Float duds = PBRT_F(1.0), dudt = PBRT_F(0.0), dvds = PBRT_F(0.0), dvdt = PBRT_F(1.0);
    if (mesh->uv) {
        Vec2f uv00 = mesh->uv[v[0]], uv10 = mesh->uv[v[1]];
        Vec2f uv01 = mesh->uv[v[2]], uv11 = mesh->uv[v[3]];
        st = v2_lerp(uv.x, v2_lerp(uv.y, uv00, uv01), v2_lerp(uv.y, uv10, uv11));

        Vec2f dstdu = v2_sub(v2_lerp(uv.y, uv10, uv11), v2_lerp(uv.y, uv00, uv01));
        Vec2f dstdv = v2_sub(v2_lerp(uv.x, uv01, uv11), v2_lerp(uv.x, uv00, uv10));
        duds = cf_fabs(dstdu.x) < PBRT_F(1e-8) ? PBRT_F(0.0) : (PBRT_F(1.0) / dstdu.x);
        dvds = cf_fabs(dstdv.x) < PBRT_F(1e-8) ? PBRT_F(0.0) : (PBRT_F(1.0) / dstdv.x);
        dudt = cf_fabs(dstdu.y) < PBRT_F(1e-8) ? PBRT_F(0.0) : (PBRT_F(1.0) / dstdu.y);
        dvdt = cf_fabs(dstdv.y) < PBRT_F(1e-8) ? PBRT_F(0.0) : (PBRT_F(1.0) / dstdv.y);

        Vec3f dpds = v3_add(v3_scale(dpdu, duds), v3_scale(dpdv, dvds));
        Vec3f dpdt = v3_add(v3_scale(dpdu, dudt), v3_scale(dpdv, dvdt));
        Vec3f cr_st = v3_cross(dpds, dpdt);
        if (v3_len_sq(cr_st) > PBRT_F(0.0)) {
            if (v3_dot(v3_cross(dpdu, dpdv), cr_st) < PBRT_F(0.0))
                dpdt = v3_neg(dpdt);
            dpdu = dpds;
            dpdv = dpdt;
        }
    }

    Vec3f d2pduv = v3_add(v3_sub(p00, p01), v3_sub(p11, p10));
    Float E = v3_dot(dpdu, dpdu), F = v3_dot(dpdu, dpdv), G = v3_dot(dpdv, dpdv);
    Vec3f n_geom = v3_norm(v3_cross(dpdu, dpdv));
    Float f_ff = v3_dot(n_geom, d2pduv);
    Float egf2 = pbrt_diff_of_products(E, G, F, F);
    Float inv_egf2 = (egf2 == PBRT_F(0.0)) ? PBRT_F(0.0) : (PBRT_F(1.0) / egf2);
    Vec3f dndu = v3_add(v3_scale(dpdu, (f_ff * F) * inv_egf2),
                        v3_scale(dpdv, (-f_ff * E) * inv_egf2));
    Vec3f dndv = v3_add(v3_scale(dpdu, (-f_ff * G) * inv_egf2),
                        v3_scale(dpdv, (f_ff * F) * inv_egf2));
    Vec3f dnds = v3_add(v3_scale(dndu, duds), v3_scale(dndv, dvds));
    Vec3f dndt = v3_add(v3_scale(dndu, dudt), v3_scale(dndv, dvdt));
    dndu = dnds;
    dndv = dndt;

    Vec3f p_abs_sum = v3_add(v3_add(v3_abs(p00), v3_abs(p01)),
                             v3_add(v3_abs(p10), v3_abs(p11)));
    Vec3f p_err = v3_scale(p_abs_sum, pbrt_gamma(6));

    i32 face_index = mesh->face_indices ? mesh->face_indices[patch_idx] : 0;
    bool flip_normal = mesh->reverse_orientation ^ mesh->transform_swaps_handedness;
    pbrt_si_init_geom(out_si, p, p_err, st, wo, dpdu, dpdv, dndu, dndv, time, flip_normal, face_index);

    if (mesh->n) {
        Vec3f n00 = mesh->n[v[0]], n10 = mesh->n[v[1]];
        Vec3f n01 = mesh->n[v[2]], n11 = mesh->n[v[3]];
        Vec3f ns = v3_lerp(uv.x, v3_lerp(uv.y, n00, n01), v3_lerp(uv.y, n10, n11));
        if (v3_len_sq(ns) > PBRT_F(0.0)) {
            ns = v3_norm(ns);
            Vec3f dn_u = v3_sub(v3_lerp(uv.y, n10, n11), v3_lerp(uv.y, n00, n01));
            Vec3f dn_v = v3_sub(v3_lerp(uv.x, n01, n11), v3_lerp(uv.x, n00, n10));
            Vec3f dn_s = v3_add(v3_scale(dn_u, duds), v3_scale(dn_v, dvds));
            Vec3f dn_t = v3_add(v3_scale(dn_u, dudt), v3_scale(dn_v, dvdt));
            Transform rot = pbrt_xf_rotate_from_to(v3_norm(out_si->n), ns);
            pbrt_si_set_shading_geometry(out_si, ns, xf_vec(&rot, dpdu), xf_vec(&rot, dpdv),
                                         dn_s, dn_t, true);
        }
    }
}

bool pbrt_blp_intersect(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                        Ray ray, Float t_max,
                        SurfaceInteraction *out_si, Float *out_t_hit) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    PbrtBLPHit hit;
    if (!pbrt_intersect_blp_raw(ray, t_max, mesh->p[v[0]], mesh->p[v[1]],
                                mesh->p[v[2]], mesh->p[v[3]], &hit))
        return false;
    if (out_si)
        pbrt_blp_interaction_from_hit(mesh, patch_idx, hit.uv, ray.time, v3_neg(ray.d), out_si);
    if (out_t_hit)
        *out_t_hit = hit.t;
    return true;
}

bool pbrt_blp_intersect_p(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                          Ray ray, Float t_max) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    return pbrt_intersect_blp_raw(ray, t_max, mesh->p[v[0]], mesh->p[v[1]],
                                  mesh->p[v[2]], mesh->p[v[3]], nullptr);
}

PbrtShapeSample pbrt_blp_sample(const PbrtBilinearPatchMesh *mesh, i32 patch_idx, Vec2f u) {
    PbrtShapeSample ss = {0};
    const i32 *v = &mesh->indices[4 * patch_idx];
    Vec3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Vec3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    Float pdf = PBRT_F(1.0);
    Vec2f uv;
    if (mesh->image_dist) {
        uv = pbrt_pc2d_sample(mesh->image_dist, u, &pdf, nullptr);
    } else if (!blp_pts_are_rect(p00, p10, p01, p11)) {
        Float w[4] = {
            v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p01, p00))),
            v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p11, p10))),
            v3_len(v3_cross(v3_sub(p01, p00), v3_sub(p11, p01))),
            v3_len(v3_cross(v3_sub(p11, p10), v3_sub(p11, p01)))
        };
        uv  = pbrt_sample_bilinear(u, w);
        pdf = pbrt_bilinear_pdf(uv, w);
    } else {
        uv = u;
    }

    Vec3f pu0 = v3_lerp(uv.y, p00, p01), pu1 = v3_lerp(uv.y, p10, p11);
    Vec3f p   = v3_lerp(uv.x, pu0, pu1);
    Vec3f dpdu = v3_sub(pu1, pu0);
    Vec3f dpdv = v3_sub(v3_lerp(uv.x, p01, p11), v3_lerp(uv.x, p00, p10));
    Vec3f cr = v3_cross(dpdu, dpdv);
    Float cr_len = v3_len(cr);
    if (!(cr_len > PBRT_F(0.0))) return ss;

    Vec2f st = uv;
    if (mesh->uv) {
        Vec2f uv00 = mesh->uv[v[0]], uv10 = mesh->uv[v[1]];
        Vec2f uv01 = mesh->uv[v[2]], uv11 = mesh->uv[v[3]];
        st = v2_lerp(uv.x, v2_lerp(uv.y, uv00, uv01), v2_lerp(uv.y, uv10, uv11));
    }

    Vec3f n = v3_div(cr, cr_len);
    if (mesh->n) {
        Vec3f ns = v3_lerp(uv.x, v3_lerp(uv.y, mesh->n[v[0]], mesh->n[v[2]]),
                           v3_lerp(uv.y, mesh->n[v[1]], mesh->n[v[3]]));
        if (v3_len_sq(ns) > PBRT_F(0.0)) n = v3_face_forward(n, ns);
    } else if (mesh->reverse_orientation ^ mesh->transform_swaps_handedness) {
        n = v3_neg(n);
    }

    Vec3f p_abs_sum = v3_add(v3_add(v3_abs(p00), v3_abs(p01)),
                             v3_add(v3_abs(p10), v3_abs(p11)));
    ss.p = p;
    ss.p_err = v3_scale(p_abs_sum, pbrt_gamma(6));
    ss.n = n;
    ss.uv = st;
    ss.pdf = pdf / cr_len;
    ss.valid = true;
    return ss;
}

Float pbrt_blp_pdf(const PbrtBilinearPatchMesh *mesh, i32 patch_idx, Vec2f uv_st) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    Vec3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Vec3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    Vec2f uv = uv_st;
    if (mesh->uv) {
        Vec2f uvs[4] = { mesh->uv[v[0]], mesh->uv[v[1]], mesh->uv[v[2]], mesh->uv[v[3]] };
        uv = pbrt_invert_bilinear(uv, uvs);
    }

    Float pdf;
    if (mesh->image_dist) {
        pdf = pbrt_pc2d_pdf(mesh->image_dist, uv);
    } else if (!blp_pts_are_rect(p00, p10, p01, p11)) {
        Float w[4] = {
            v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p01, p00))),
            v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p11, p10))),
            v3_len(v3_cross(v3_sub(p01, p00), v3_sub(p11, p01))),
            v3_len(v3_cross(v3_sub(p11, p10), v3_sub(p11, p01)))
        };
        pdf = pbrt_bilinear_pdf(uv, w);
    } else {
        pdf = PBRT_F(1.0);
    }

    Vec3f pu0 = v3_lerp(uv.y, p00, p01), pu1 = v3_lerp(uv.y, p10, p11);
    Vec3f dpdu = v3_sub(pu1, pu0);
    Vec3f dpdv = v3_sub(v3_lerp(uv.x, p01, p11), v3_lerp(uv.x, p00, p10));
    Float cr_len = v3_len(v3_cross(dpdu, dpdv));
    return cr_len > PBRT_F(0.0) ? (pdf / cr_len) : PBRT_F(0.0);
}

static constexpr Float BLP_MIN_SPHERICAL_AREA = PBRT_F(1e-4);

PbrtShapeSample pbrt_blp_sample_from_ctx(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                                         const PbrtShapeSampleContext *ctx, Vec2f u) {
    PbrtShapeSample invalid = {0};
    const i32 *v = &mesh->indices[4 * patch_idx];
    Vec3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Vec3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    Vec3f v00 = v3_norm(v3_sub(p00, ctx->p));
    Vec3f v10 = v3_norm(v3_sub(p10, ctx->p));
    Vec3f v01 = v3_norm(v3_sub(p01, ctx->p));
    Vec3f v11 = v3_norm(v3_sub(p11, ctx->p));
    if (!blp_pts_are_rect(p00, p10, p01, p11) || mesh->image_dist ||
        pbrt_spherical_quad_area(v00, v10, v11, v01) <= BLP_MIN_SPHERICAL_AREA) {
        PbrtShapeSample ss = pbrt_blp_sample(mesh, patch_idx, u);
        if (!ss.valid) return invalid;
        ss.time = ctx->time;
        Vec3f wi = v3_sub(ss.p, ctx->p);
        Float d2 = v3_len_sq(wi);
        if (d2 == PBRT_F(0.0)) return invalid;
        wi = v3_div(wi, cf_sqrt(d2));
        Float denom = v3_abs_dot(ss.n, v3_neg(wi)) / d2;
        if (!(denom > PBRT_F(0.0))) return invalid;
        ss.pdf /= denom;
        if (cf_isinf(ss.pdf) || cf_isnan(ss.pdf)) return invalid;
        return ss;
    }

    Float pdf = PBRT_F(1.0);
    if (ctx->ns.x != PBRT_F(0.0) || ctx->ns.y != PBRT_F(0.0) || ctx->ns.z != PBRT_F(0.0)) {
        Float w[4] = {
            cf_max(PBRT_F(0.01), v3_abs_dot(v00, ctx->ns)),
            cf_max(PBRT_F(0.01), v3_abs_dot(v10, ctx->ns)),
            cf_max(PBRT_F(0.01), v3_abs_dot(v01, ctx->ns)),
            cf_max(PBRT_F(0.01), v3_abs_dot(v11, ctx->ns))
        };
        u = pbrt_sample_bilinear(u, w);
        pdf *= pbrt_bilinear_pdf(u, w);
    }

    Vec3f eu = v3_sub(p10, p00), ev = v3_sub(p01, p00);
    Float quad_pdf = PBRT_F(0.0);
    Vec3f p = pbrt_sample_spherical_rectangle(ctx->p, p00, eu, ev, u, &quad_pdf);
    if (quad_pdf == PBRT_F(0.0)) return invalid;
    pdf *= quad_pdf;

    Vec2f uv = vec2(v3_dot(v3_sub(p, p00), eu) / v3_dist_sq(p10, p00),
                    v3_dot(v3_sub(p, p00), ev) / v3_dist_sq(p01, p00));
    Vec3f n = v3_norm(v3_cross(eu, ev));
    if (mesh->n) {
        Vec3f ns = v3_lerp(uv.x, v3_lerp(uv.y, mesh->n[v[0]], mesh->n[v[2]]),
                           v3_lerp(uv.y, mesh->n[v[1]], mesh->n[v[3]]));
        if (v3_len_sq(ns) > PBRT_F(0.0)) n = v3_face_forward(n, ns);
    } else if (mesh->reverse_orientation ^ mesh->transform_swaps_handedness) {
        n = v3_neg(n);
    }

    Vec2f st = uv;
    if (mesh->uv) {
        Vec2f uv00 = mesh->uv[v[0]], uv10 = mesh->uv[v[1]];
        Vec2f uv01 = mesh->uv[v[2]], uv11 = mesh->uv[v[3]];
        st = v2_lerp(uv.x, v2_lerp(uv.y, uv00, uv01), v2_lerp(uv.y, uv10, uv11));
    }

    PbrtShapeSample ss = {0};
    ss.p = p;
    ss.p_err = v3_scale(v3_add(v3_add(v3_abs(p00), v3_abs(p01)),
                               v3_add(v3_abs(p10), v3_abs(p11))), pbrt_gamma(6));
    ss.n = n;
    ss.uv = st;
    ss.time = ctx->time;
    ss.pdf = pdf;
    ss.valid = true;
    return ss;
}

Float pbrt_blp_pdf_from_ctx(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                          const PbrtShapeSampleContext *ctx, Vec3f wi) {
    const i32 *v = &mesh->indices[4 * patch_idx];
    Vec3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Vec3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    Ray ray = pbrt_ssc_spawn_ray(ctx, wi);
    SurfaceInteraction si;
    Float t_hit = PBRT_F(0.0);
    if (!pbrt_blp_intersect(mesh, patch_idx, ray, PBRT_INF, &si, &t_hit))
        return PBRT_F(0.0);

    Vec3f v00 = v3_norm(v3_sub(p00, ctx->p));
    Vec3f v10 = v3_norm(v3_sub(p10, ctx->p));
    Vec3f v01 = v3_norm(v3_sub(p01, ctx->p));
    Vec3f v11 = v3_norm(v3_sub(p11, ctx->p));
    Float qarea = pbrt_spherical_quad_area(v00, v10, v11, v01);
    if (!blp_pts_are_rect(p00, p10, p01, p11) || mesh->image_dist ||
        qarea <= BLP_MIN_SPHERICAL_AREA) {
        Float denom = v3_abs_dot(si.n, v3_neg(wi));
        if (!(denom > PBRT_F(0.0))) return PBRT_F(0.0);
        Float pdf = pbrt_blp_pdf(mesh, patch_idx, si.uv) * (v3_dist_sq(ctx->p, si.p) / denom);
        return (cf_isinf(pdf) || cf_isnan(pdf)) ? PBRT_F(0.0) : pdf;
    }

    Float pdf = PBRT_F(1.0) / qarea;
    if (ctx->ns.x != PBRT_F(0.0) || ctx->ns.y != PBRT_F(0.0) || ctx->ns.z != PBRT_F(0.0)) {
        Float w[4] = {
            cf_max(PBRT_F(0.01), v3_abs_dot(v00, ctx->ns)),
            cf_max(PBRT_F(0.01), v3_abs_dot(v10, ctx->ns)),
            cf_max(PBRT_F(0.01), v3_abs_dot(v01, ctx->ns)),
            cf_max(PBRT_F(0.01), v3_abs_dot(v11, ctx->ns))
        };
        Vec2f u = pbrt_invert_spherical_rectangle_sample(ctx->p, p00, v3_sub(p10, p00),
                                                         v3_sub(p01, p00), si.p);
        return pbrt_bilinear_pdf(u, w) * pdf;
    }
    return pdf;
}

/* ============================================================================
 * 5. Sphere, Cylinder, Disk (Exact Interval Arithmetic + Alpha Pass-Through)
 * ============================================================================ */

typedef struct QuadricHit {
    Float   t_hit;
    Vec3f p_obj;
    Float   phi;
} QuadricHit;

/* --- Sphere --- */

PbrtSphere pbrt_sphere_make(Transform render_from_obj, bool reverse_orientation,
                            Float radius, Float z_min, Float z_max, Float phi_max_deg) {
    Float zlo = cf_min(z_min, z_max);
    Float zhi = cf_max(z_min, z_max);
    Float rabs = cf_fabs(radius);
    PbrtSphere s;
    s.render_from_obj = render_from_obj;
    s.radius = radius;
    s.inv_radius = (radius != PBRT_F(0.0)) ? (PBRT_F(1.0) / radius) : PBRT_F(0.0);
    s.z_min = cf_clamp(zlo, -rabs, rabs);
    s.z_max = cf_clamp(zhi, -rabs, rabs);
    s.theta_z_min = cf_safe_acos(s.z_min / radius);
    s.theta_z_max = cf_safe_acos(s.z_max / radius);
    s.phi_max = pbrt_radians(cf_clamp(phi_max_deg, PBRT_F(0.0), PBRT_F(360.0)));
    s.reverse_orientation = reverse_orientation;
    s.is_full_sphere = (s.z_min <= -rabs && s.z_max >= rabs && s.phi_max == PBRT_F(2.0) * PBRT_PI);
    const Mat4 *m = &render_from_obj.m;
    const Mat4 *mi = &render_from_obj.m_inv;
    bool rot_id = (m->m[0][0] == PBRT_F(1.0) && m->m[0][1] == PBRT_F(0.0) && m->m[0][2] == PBRT_F(0.0) &&
                   m->m[1][0] == PBRT_F(0.0) && m->m[1][1] == PBRT_F(1.0) && m->m[1][2] == PBRT_F(0.0) &&
                   m->m[2][0] == PBRT_F(0.0) && m->m[2][1] == PBRT_F(0.0) && m->m[2][2] == PBRT_F(1.0) &&
                   m->m[3][0] == PBRT_F(0.0) && m->m[3][1] == PBRT_F(0.0) && m->m[3][2] == PBRT_F(0.0) &&
                   m->m[3][3] == PBRT_F(1.0) &&
                   mi->m[3][0] == PBRT_F(0.0) && mi->m[3][1] == PBRT_F(0.0) && mi->m[3][2] == PBRT_F(0.0) &&
                   mi->m[3][3] == PBRT_F(1.0));
    s.is_translate_only = rot_id;
    s.is_identity = rot_id && (m->m[0][3] == PBRT_F(0.0) && m->m[1][3] == PBRT_F(0.0) && m->m[2][3] == PBRT_F(0.0));
    return s;
}

Bounds3f pbrt_sphere_bounds(const PbrtSphere *s) {
    Float r = cf_fabs(s->radius);
    return xf_bounds(&s->render_from_obj,
                     bounds3f_make(vec3(-r, -r, s->z_min), vec3(r, r, s->z_max)));
}

Float pbrt_sphere_area(const PbrtSphere *s) {
    return s->phi_max * s->radius * (s->z_max - s->z_min);
}

/* Same interval and tMax tests for ordinary rays, alpha and medium boundaries.
 * Only the alpha path needs to retain a second accepted intersection. */
static i32 sphere_basic_intersect(const PbrtSphere *s, Ray r, Float t_max, bool both,
                                  QuadricHit out[2]) {
    if (!(t_max > PBRT_F(0.0))) return 0;
    Vec3iv oi = xf_inv_point_iv(&s->render_from_obj, r.o);
    Vec3iv di = xf_inv_vec_iv(&s->render_from_obj, r.d);

    PbrtInterval a = iv_add(iv_add(iv_sqr(di.x), iv_sqr(di.y)), iv_sqr(di.z));
    if (!(a.lo > PBRT_F(0.0))) return 0;
    PbrtInterval b = iv_scale(PBRT_F(2.0), iv_add(iv_add(iv_mul(di.x, oi.x), iv_mul(di.y, oi.y)),
                                           iv_mul(di.z, oi.z)));
    PbrtInterval rad_iv = iv_exact(s->radius);
    PbrtInterval c = iv_sub(iv_add(iv_add(iv_sqr(oi.x), iv_sqr(oi.y)), iv_sqr(oi.z)),
                            iv_sqr(rad_iv));

    /* Exact v4 numerically stable discriminant via closest approach vector v */
    PbrtInterval f = iv_div(b, iv_scale(PBRT_F(2.0), a));
    PbrtInterval vx = iv_sub(oi.x, iv_mul(f, di.x));
    PbrtInterval vy = iv_sub(oi.y, iv_mul(f, di.y));
    PbrtInterval vz = iv_sub(oi.z, iv_mul(f, di.z));
    PbrtInterval len = iv_sqrt(iv_add(iv_add(iv_sqr(vx), iv_sqr(vy)), iv_sqr(vz)));
    PbrtInterval discrim = iv_mul(iv_mul(iv_scale(PBRT_F(4.0), a), iv_add(rad_iv, len)),
                                  iv_sub(rad_iv, len));
    if (!(discrim.lo >= PBRT_F(0.0))) return 0;

    PbrtInterval root_disc = iv_sqrt(discrim);
    PbrtInterval q = (iv_mid(b) < PBRT_F(0.0))
                   ? iv_scale(-PBRT_F(0.5), iv_sub(b, root_disc))
                   : iv_scale(-PBRT_F(0.5), iv_add(b, root_disc));
    PbrtInterval t0 = iv_div(q, a);
    PbrtInterval t1 = iv_div(c, q);
    if (t0.lo > t1.lo) { PbrtInterval tmp = t0; t0 = t1; t1 = tmp; }

    if (t0.hi > t_max || t1.lo <= PBRT_F(0.0)) return 0;

    Vec3f o_mid = vec3(iv_mid(oi.x), iv_mid(oi.y), iv_mid(oi.z));
    Vec3f d_mid = vec3(iv_mid(di.x), iv_mid(di.y), iv_mid(di.z));
    PbrtInterval cands[2] = { t0, t1 };
    i32 n_out = 0;
    for (i32 k = 0; k < 2 && (both || !n_out); ++k) {
        if (k == 1 && cands[1].lo == cands[0].lo && cands[1].hi == cands[0].hi)
            break;
        if (!(cands[k].lo > PBRT_F(0.0)) || !(cands[k].hi <= t_max)) continue;
        Float th = iv_mid(cands[k]);
        if (!cf_isfinite(th)) continue;
        /* Match the CPU reference's fused point evaluation and squared
         * radius. A last-bit change here also changes layered BSDF seeds. */
        Vec3f ph = vec3(cf_fma(th, d_mid.x, o_mid.x), cf_fma(th, d_mid.y, o_mid.y),
                        cf_fma(th, d_mid.z, o_mid.z));
        Float dist = cf_sqrt(cf_fma(ph.z, ph.z, cf_fma(ph.x, ph.x, ph.y * ph.y)));
        if (dist > PBRT_F(0.0)) ph = v3_scale(ph, s->radius / dist);
        if (s->is_full_sphere) {
            out[n_out++] = (QuadricHit){ th, ph, PBRT_F(0.0) };
            continue;
        }
        if (ph.x == PBRT_F(0.0) && ph.y == PBRT_F(0.0)) ph.x = PBRT_F(1e-5) * s->radius;
        Float phi = cf_atan2(ph.y, ph.x);
        if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
        if ((s->z_min > -s->radius && ph.z < s->z_min) ||
            (s->z_max < s->radius && ph.z > s->z_max) ||
            phi > s->phi_max)
            continue;
        out[n_out++] = (QuadricHit){ th, ph, phi };
    }
    return n_out;
}

static SurfaceInteraction sphere_si_from_hit(const PbrtSphere *s, QuadricHit qh,
                                             Vec3f wo, Float time) {
    Vec3f p_hit = qh.p_obj;
    Float phi = qh.phi;
    if (s->is_full_sphere) {
        if (p_hit.x == PBRT_F(0.0) && p_hit.y == PBRT_F(0.0)) p_hit.x = PBRT_F(1e-5) * s->radius;
        phi = cf_atan2(p_hit.y, p_hit.x);
        if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
    }
    Float u = phi / s->phi_max;
    Float cos_theta = cf_clamp(p_hit.z / s->radius, -PBRT_F(1.0), PBRT_F(1.0));
    Float theta = cf_safe_acos(cos_theta);
    Float dtheta = s->theta_z_max - s->theta_z_min;
    Float v = (dtheta != PBRT_F(0.0)) ? ((theta - s->theta_z_min) / dtheta) : PBRT_F(0.0);

    Float z_rad = cf_sqrt(cf_fma(p_hit.x, p_hit.x, p_hit.y * p_hit.y));
    Float cos_phi = (z_rad > PBRT_F(0.0)) ? (p_hit.x / z_rad) : PBRT_F(1.0);
    Float sin_phi = (z_rad > PBRT_F(0.0)) ? (p_hit.y / z_rad) : PBRT_F(0.0);
    Vec3f dpdu = vec3(-s->phi_max * p_hit.y, s->phi_max * p_hit.x, PBRT_F(0.0));
    Float sin_theta = cf_safe_sqrt(cf_fma(-cos_theta, cos_theta, PBRT_F(1.0)));
    Vec3f dpdv = v3_scale(vec3(p_hit.z * cos_phi, p_hit.z * sin_phi, -s->radius * sin_theta), dtheta);

    Vec3f d2pduu = v3_scale(vec3(p_hit.x, p_hit.y, PBRT_F(0.0)), -s->phi_max * s->phi_max);
    Vec3f d2pduv = v3_scale(vec3(-sin_phi, cos_phi, PBRT_F(0.0)), dtheta * p_hit.z * s->phi_max);
    Vec3f d2pdvv = v3_scale(p_hit, -dtheta * dtheta);

    Float E = v3_dot(dpdu, dpdu), F = v3_dot(dpdu, dpdv), G = v3_dot(dpdv, dpdv);
    Vec3f n = v3_norm_y_first(v3_cross(dpdu, dpdv));
    Float e = v3_dot(n, d2pduu), f_ff = v3_dot(n, d2pduv), g = v3_dot(n, d2pdvv);
    Float egf2 = pbrt_diff_of_products(E, G, F, F);
    Float inv_egf2 = (egf2 == PBRT_F(0.0)) ? PBRT_F(0.0) : (PBRT_F(1.0) / egf2);
    Vec3f dndu = v3_add(v3_scale(dpdu, (f_ff * F - e * G) * inv_egf2),
                        v3_scale(dpdv, (e * F - f_ff * E) * inv_egf2));
    Vec3f dndv = v3_add(v3_scale(dpdu, (g * F - f_ff * G) * inv_egf2),
                        v3_scale(dpdv, (f_ff * F - g * E) * inv_egf2));

    Vec3f p_err = v3_scale(v3_abs(p_hit), pbrt_gamma(5));
    bool flip_normal = s->reverse_orientation ^ s->render_from_obj.swaps_handedness;
    Vec3f wo_obj = xf_inv_vec(&s->render_from_obj, wo);

    SurfaceInteraction si_obj;
    round_hit_bounds(&p_hit, &p_err);
    pbrt_si_init_geom(&si_obj, p_hit, p_err, vec2(u, v), wo_obj, dpdu, dpdv, dndu, dndv,
                      time, flip_normal, 0);
    SurfaceInteraction si = xf_surface_interaction(&s->render_from_obj, &si_obj);
    round_hit_bounds(&si.p, &si.p_err);
    return si;
}

bool pbrt_sphere_intersect(const PbrtSphere *s, Ray ray, Float t_max,
                           PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                           i32 alpha_tex_id, Float alpha_u,
                           SurfaceInteraction *out_si, Float *out_t_hit) {
    bool alpha = alpha_tex_id >= 0 && alpha_fn;
    QuadricHit hits[2];
    i32 n = sphere_basic_intersect(s, ray, t_max, alpha, hits);
    if (PBRT_LIKELY(!alpha)) {
        if (!n) return false;
        if (out_si) *out_si = sphere_si_from_hit(s, hits[0], v3_neg(ray.d), ray.time);
        if (out_t_hit) *out_t_hit = hits[0].t_hit;
        return true;
    }
    for (i32 i = 0; i < n; ++i) {
        Float phi = hits[i].phi;
        if (s->is_full_sphere) {
            Vec3f ph = hits[i].p_obj;
            if (ph.x == PBRT_F(0.0) && ph.y == PBRT_F(0.0)) ph.x = PBRT_F(1e-5) * s->radius;
            phi = cf_atan2(ph.y, ph.x);
            if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
            hits[i].phi = phi;
        }
        Float u = phi / s->phi_max;
        Float theta = cf_safe_acos(cf_clamp(hits[i].p_obj.z / s->radius, -PBRT_F(1.0), PBRT_F(1.0)));
        Float dtheta = s->theta_z_max - s->theta_z_min;
        Float v = (dtheta != PBRT_F(0.0)) ? ((theta - s->theta_z_min) / dtheta) : PBRT_F(0.0);
        if (!pbrt_alpha_test(alpha_fn, alpha_ctx, alpha_tex_id, vec2(u, v), 0,
                             ray, hits[i].t_hit, alpha_u))
            continue;
        if (out_si) *out_si = sphere_si_from_hit(s, hits[i], v3_neg(ray.d), ray.time);
        if (out_t_hit) *out_t_hit = hits[i].t_hit;
        return true;
    }
    return false;
}

/* The medium boundary needs the same offset as the shaded surface. */
bool pbrt_sphere_intersect_interface(const PbrtSphere *s, Ray ray, Float t_max,
                                     SurfaceInteraction *out_si, Float *out_t_hit) {
    QuadricHit hits[2];
    if (!sphere_basic_intersect(s, ray, t_max, false, hits)) return false;
    if (out_si) {
        Vec3f p_hit = hits[0].p_obj;
        if (s->is_full_sphere && p_hit.x == PBRT_F(0.0) && p_hit.y == PBRT_F(0.0))
            p_hit.x = PBRT_F(1e-5) * s->radius;
        Vec3f p_err = v3_scale(v3_abs(p_hit), pbrt_gamma(5));
        Vec3f n_obj = p_hit;
        bool flip_normal = s->reverse_orientation ^ s->render_from_obj.swaps_handedness;
        round_hit_bounds(&p_hit, &p_err);
        Vec3f pe_w;
        Vec3f p_w = xf_point_err(&s->render_from_obj, p_hit, p_err, &pe_w);
        round_hit_bounds(&p_w, &pe_w);
        Vec3f n_w = v3_norm_y_first(xf_normal(&s->render_from_obj, n_obj));
        if (flip_normal) n_w = v3_neg(n_w);
        SurfaceInteraction si = {0};
        si.p = p_w;
        si.p_err = pe_w;
        si.n = n_w;
        si.shading.n = n_w;
        si.wo = v3_neg(ray.d);
        si.time = ray.time;
        *out_si = si;
    }
    if (out_t_hit) *out_t_hit = hits[0].t_hit;
    return true;
}

bool pbrt_sphere_intersect_p(const PbrtSphere *s, Ray ray, Float t_max,
                             PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                             i32 alpha_tex_id, Float alpha_u) {
    return pbrt_sphere_intersect(s, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u,
                                 nullptr, nullptr);
}

PbrtShapeSample pbrt_sphere_sample(const PbrtSphere *s, Vec2f u) {
    PbrtShapeSample ss = {0};
    Float area = pbrt_sphere_area(s);
    if (!(area > PBRT_F(0.0))) return ss;
    Vec3f p_obj = v3_scale(pbrt_sample_uniform_sphere(u), s->radius);
    Float d = v3_len(p_obj);
    if (d > PBRT_F(0.0)) p_obj = v3_scale(p_obj, s->radius / d);
    Vec3f p_obj_err = v3_scale(v3_abs(p_obj), pbrt_gamma(5));

    Vec3f n = v3_norm(xf_normal(&s->render_from_obj, p_obj));
    if (s->reverse_orientation) n = v3_neg(n);

    Float theta = cf_safe_acos(cf_clamp(p_obj.z / s->radius, -PBRT_F(1.0), PBRT_F(1.0)));
    Float phi = cf_atan2(p_obj.y, p_obj.x);
    if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
    Float dtheta = s->theta_z_max - s->theta_z_min;
    Vec2f uv = vec2(phi / s->phi_max, dtheta != PBRT_F(0.0) ? ((theta - s->theta_z_min) / dtheta) : PBRT_F(0.0));

    ss.p = xf_point_err(&s->render_from_obj, p_obj, p_obj_err, &ss.p_err);
    ss.n = n;
    ss.uv = uv;
    ss.pdf = PBRT_F(1.0) / area;
    ss.valid = true;
    return ss;
}

Float pbrt_sphere_pdf(const PbrtSphere *s) {
    Float a = pbrt_sphere_area(s);
    return a > PBRT_F(0.0) ? (PBRT_F(1.0) / a) : PBRT_F(0.0);
}

PbrtShapeSample pbrt_sphere_sample_from_ctx(const PbrtSphere *s,
                                            const PbrtShapeSampleContext *ctx, Vec2f u) {
    PbrtShapeSample invalid = {0};
    Vec3f p_center = xf_point(&s->render_from_obj, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
    Vec3f p_origin = pbrt_ssc_offset_origin(ctx, v3_sub(p_center, ctx->p));
    if (v3_dist_sq(p_origin, p_center) <= s->radius * s->radius) {
        PbrtShapeSample ss = pbrt_sphere_sample(s, u);
        if (!ss.valid) return invalid;
        ss.time = ctx->time;
        Vec3f wi = v3_sub(ss.p, ctx->p);
        Float d2 = v3_len_sq(wi);
        if (d2 == PBRT_F(0.0)) return invalid;
        wi = v3_div(wi, cf_sqrt(d2));
        Float denom = v3_abs_dot(ss.n, v3_neg(wi)) / d2;
        if (!(denom > PBRT_F(0.0))) return invalid;
        ss.pdf /= denom;
        if (cf_isinf(ss.pdf) || cf_isnan(ss.pdf)) return invalid;
        return ss;
    }

    Float sin_theta_max = s->radius / v3_dist(ctx->p, p_center);
    Float sin2_theta_max = sin_theta_max * sin_theta_max;
    Float cos_theta_max = cf_safe_sqrt(PBRT_F(1.0) - sin2_theta_max);
    Float one_minus_cos_max = PBRT_F(1.0) - cos_theta_max;

    Float cos_theta = (cos_theta_max - PBRT_F(1.0)) * u.x + PBRT_F(1.0);
    Float sin2_theta = PBRT_F(1.0) - cos_theta * cos_theta;
    if (sin2_theta_max < PBRT_F(0.00068523)) {
        sin2_theta = sin2_theta_max * u.x;
        cos_theta = cf_sqrt(PBRT_F(1.0) - sin2_theta);
        one_minus_cos_max = sin2_theta_max * PBRT_F(0.5);
    }
    if (!(one_minus_cos_max > PBRT_F(0.0))) return invalid;

    Float cos_alpha = sin2_theta / sin_theta_max +
                    cos_theta * cf_safe_sqrt(PBRT_F(1.0) - sin2_theta / sin2_theta_max);
    Float sin_alpha = cf_safe_sqrt(PBRT_F(1.0) - cos_alpha * cos_alpha);

    Float phi = u.y * PBRT_F(2.0) * PBRT_PI;
    Vec3f w = pbrt_spherical_direction(sin_alpha, cos_alpha, phi);
    Frame sampling_frame = frame_from_z(v3_norm(v3_sub(p_center, ctx->p)));
    Vec3f n = frame_from_local(sampling_frame, v3_neg(w));
    Vec3f p = v3_add(p_center, v3_scale(n, s->radius));
    if (s->reverse_orientation) n = v3_neg(n);

    Vec3f p_obj = xf_inv_point(&s->render_from_obj, p);
    Float theta = cf_safe_acos(cf_clamp(p_obj.z / s->radius, -PBRT_F(1.0), PBRT_F(1.0)));
    Float sphere_phi = cf_atan2(p_obj.y, p_obj.x);
    if (sphere_phi < PBRT_F(0.0)) sphere_phi += PBRT_F(2.0) * PBRT_PI;
    Float dtheta = s->theta_z_max - s->theta_z_min;

    PbrtShapeSample ss = {0};
    ss.p = p;
    ss.p_err = v3_scale(v3_abs(p), pbrt_gamma(5));
    ss.n = n;
    ss.uv = vec2(sphere_phi / s->phi_max,
                 dtheta != PBRT_F(0.0) ? ((theta - s->theta_z_min) / dtheta) : PBRT_F(0.0));
    ss.time = ctx->time;
    ss.pdf = PBRT_F(1.0) / (PBRT_F(2.0) * PBRT_PI * one_minus_cos_max);
    ss.valid = true;
    return ss;
}

Float pbrt_sphere_pdf_from_ctx(const PbrtSphere *s,
                             const PbrtShapeSampleContext *ctx, Vec3f wi) {
    Vec3f p_center = xf_point(&s->render_from_obj, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
    Vec3f p_origin = pbrt_ssc_offset_origin(ctx, v3_sub(p_center, ctx->p));
    if (v3_dist_sq(p_origin, p_center) <= s->radius * s->radius) {
        Ray ray = pbrt_ssc_spawn_ray(ctx, wi);
        SurfaceInteraction si;
        Float t_hit = PBRT_F(0.0);
        if (!pbrt_sphere_intersect(s, ray, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.0), &si, &t_hit))
            return PBRT_F(0.0);
        Float denom = pbrt_sphere_area(s) * v3_abs_dot(si.n, v3_neg(wi));
        if (!(denom > PBRT_F(0.0))) return PBRT_F(0.0);
        Float pdf = v3_dist_sq(ctx->p, si.p) / denom;
        return (cf_isinf(pdf) || cf_isnan(pdf)) ? PBRT_F(0.0) : pdf;
    }

    Float sin2_theta_max = (s->radius * s->radius) / v3_dist_sq(ctx->p, p_center);
    Float cos_theta_max = cf_safe_sqrt(PBRT_F(1.0) - sin2_theta_max);
    Float one_minus_cos_max = PBRT_F(1.0) - cos_theta_max;
    if (sin2_theta_max < PBRT_F(0.00068523))
        one_minus_cos_max = sin2_theta_max * PBRT_F(0.5);
    return one_minus_cos_max > PBRT_F(0.0) ? (PBRT_F(1.0) / (PBRT_F(2.0) * PBRT_PI * one_minus_cos_max)) : PBRT_F(0.0);
}

/* --- Cylinder --- */

PbrtCylinder pbrt_cylinder_make(Transform render_from_obj, bool reverse_orientation,
                                Float radius, Float z_min, Float z_max, Float phi_max_deg) {
    PbrtCylinder c;
    c.render_from_obj = render_from_obj;
    c.radius = radius;
    c.z_min = cf_min(z_min, z_max);
    c.z_max = cf_max(z_min, z_max);
    c.phi_max = pbrt_radians(cf_clamp(phi_max_deg, PBRT_F(0.0), PBRT_F(360.0)));
    c.reverse_orientation = reverse_orientation;
    return c;
}

Bounds3f pbrt_cylinder_bounds(const PbrtCylinder *c) {
    Float r = cf_fabs(c->radius);
    return xf_bounds(&c->render_from_obj,
                     bounds3f_make(vec3(-r, -r, c->z_min), vec3(r, r, c->z_max)));
}

Float pbrt_cylinder_area(const PbrtCylinder *c) {
    return (c->z_max - c->z_min) * c->radius * c->phi_max;
}

static i32 cylinder_basic_intersect_all(const PbrtCylinder *cyl, Ray r, Float t_max, QuadricHit out[2]) {
    if (!(t_max > PBRT_F(0.0))) return 0;
    Vec3iv oi = xf_inv_point_iv(&cyl->render_from_obj, r.o);
    Vec3iv di = xf_inv_vec_iv(&cyl->render_from_obj, r.d);

    PbrtInterval a = iv_add(iv_sqr(di.x), iv_sqr(di.y));
    if (!(a.lo > PBRT_F(0.0))) return 0;
    PbrtInterval b = iv_scale(PBRT_F(2.0), iv_add(iv_mul(di.x, oi.x), iv_mul(di.y, oi.y)));
    PbrtInterval rad_iv = iv_exact(cyl->radius);
    PbrtInterval c = iv_sub(iv_add(iv_sqr(oi.x), iv_sqr(oi.y)), iv_sqr(rad_iv));

    PbrtInterval f = iv_div(b, iv_scale(PBRT_F(2.0), a));
    PbrtInterval vx = iv_sub(oi.x, iv_mul(f, di.x));
    PbrtInterval vy = iv_sub(oi.y, iv_mul(f, di.y));
    PbrtInterval len = iv_sqrt(iv_add(iv_sqr(vx), iv_sqr(vy)));
    PbrtInterval discrim = iv_mul(iv_scale(PBRT_F(4.0), a),
                                  iv_mul(iv_add(rad_iv, len), iv_sub(rad_iv, len)));
    if (!(discrim.lo >= PBRT_F(0.0))) return 0;

    PbrtInterval root_disc = iv_sqrt(discrim);
    PbrtInterval q = (iv_mid(b) < PBRT_F(0.0))
                   ? iv_scale(-PBRT_F(0.5), iv_sub(b, root_disc))
                   : iv_scale(-PBRT_F(0.5), iv_add(b, root_disc));
    PbrtInterval t0 = iv_div(q, a);
    PbrtInterval t1 = (q.lo <= PBRT_F(0.0) && q.hi >= PBRT_F(0.0)) ? t0 : iv_div(c, q);
    if (t0.lo > t1.lo) { PbrtInterval tmp = t0; t0 = t1; t1 = tmp; }

    if (t0.hi > t_max || t1.lo <= PBRT_F(0.0)) return 0;

    Vec3f o_mid = vec3(iv_mid(oi.x), iv_mid(oi.y), iv_mid(oi.z));
    Vec3f d_mid = vec3(iv_mid(di.x), iv_mid(di.y), iv_mid(di.z));
    PbrtInterval cands[2] = { t0, t1 };
    i32 n_out = 0;
    for (i32 k = 0; k < 2; ++k) {
        if (k == 1 && cands[1].lo == cands[0].lo && cands[1].hi == cands[0].hi)
            break;
        if (!(cands[k].lo > PBRT_F(0.0)) || !(cands[k].hi <= t_max)) continue;
        Float th = iv_mid(cands[k]);
        if (!cf_isfinite(th)) continue;
        Vec3f ph = v3_add(o_mid, v3_scale(d_mid, th));
        Float hit_rad = cf_sqrt(ph.x * ph.x + ph.y * ph.y);
        if (hit_rad > PBRT_F(0.0)) {
            ph.x *= cyl->radius / hit_rad;
            ph.y *= cyl->radius / hit_rad;
        }
        Float phi = cf_atan2(ph.y, ph.x);
        if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
        if (ph.z < cyl->z_min || ph.z > cyl->z_max || phi > cyl->phi_max)
            continue;
        out[n_out++] = (QuadricHit){ th, ph, phi };
    }
    return n_out;
}

static SurfaceInteraction cylinder_si_from_hit(const PbrtCylinder *cyl, QuadricHit qh,
                                               Vec3f wo, Float time) {
    Vec3f p_hit = qh.p_obj;
    Float phi = qh.phi;
    Float u = phi / cyl->phi_max;
    Float dz = cyl->z_max - cyl->z_min;
    Float v = (dz != PBRT_F(0.0)) ? ((p_hit.z - cyl->z_min) / dz) : PBRT_F(0.0);

    Vec3f dpdu = vec3(-cyl->phi_max * p_hit.y, cyl->phi_max * p_hit.x, PBRT_F(0.0));
    Vec3f dpdv = vec3(PBRT_F(0.0), PBRT_F(0.0), dz);
    Vec3f d2pduu = v3_scale(vec3(p_hit.x, p_hit.y, PBRT_F(0.0)), -cyl->phi_max * cyl->phi_max);

    Float E = v3_dot(dpdu, dpdu), F = v3_dot(dpdu, dpdv), G = v3_dot(dpdv, dpdv);
    Vec3f n = v3_norm_y_first(v3_cross(dpdu, dpdv));
    Float e = v3_dot(n, d2pduu);
    Float egf2 = pbrt_diff_of_products(E, G, F, F);
    Float inv_egf2 = (egf2 == PBRT_F(0.0)) ? PBRT_F(0.0) : (PBRT_F(1.0) / egf2);
    Vec3f dndu = v3_add(v3_scale(dpdu, (-e * G) * inv_egf2),
                        v3_scale(dpdv, (e * F) * inv_egf2));
    Vec3f dndv = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));

    Vec3f p_err = v3_scale(vec3(cf_fabs(p_hit.x), cf_fabs(p_hit.y), PBRT_F(0.0)), pbrt_gamma(3));
    bool flip_normal = cyl->reverse_orientation ^ cyl->render_from_obj.swaps_handedness;
    Vec3f wo_obj = xf_inv_vec(&cyl->render_from_obj, wo);

    SurfaceInteraction si_obj;
    round_hit_bounds(&p_hit, &p_err);
    pbrt_si_init_geom(&si_obj, p_hit, p_err, vec2(u, v), wo_obj, dpdu, dpdv, dndu, dndv,
                      time, flip_normal, 0);
    SurfaceInteraction si = xf_surface_interaction(&cyl->render_from_obj, &si_obj);
    round_hit_bounds(&si.p, &si.p_err);
    return si;
}

bool pbrt_cylinder_intersect(const PbrtCylinder *cyl, Ray ray, Float t_max,
                             PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                             i32 alpha_tex_id, Float alpha_u,
                             SurfaceInteraction *out_si, Float *out_t_hit) {
    QuadricHit hits[2];
    i32 n = cylinder_basic_intersect_all(cyl, ray, t_max, hits);
    Float dz = cyl->z_max - cyl->z_min;
    for (i32 i = 0; i < n; ++i) {
        if (alpha_tex_id >= 0 && alpha_fn) {
            Float u = hits[i].phi / cyl->phi_max;
            Float v = (dz != PBRT_F(0.0)) ? ((hits[i].p_obj.z - cyl->z_min) / dz) : PBRT_F(0.0);
            if (!pbrt_alpha_test(alpha_fn, alpha_ctx, alpha_tex_id, vec2(u, v), 0,
                                 ray, hits[i].t_hit, alpha_u))
                continue;
        }
        if (out_si) *out_si = cylinder_si_from_hit(cyl, hits[i], v3_neg(ray.d), ray.time);
        if (out_t_hit) *out_t_hit = hits[i].t_hit;
        return true;
    }
    return false;
}

bool pbrt_cylinder_intersect_p(const PbrtCylinder *cyl, Ray ray, Float t_max,
                               PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                               i32 alpha_tex_id, Float alpha_u) {
    return pbrt_cylinder_intersect(cyl, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u,
                                   nullptr, nullptr);
}

PbrtShapeSample pbrt_cylinder_sample(const PbrtCylinder *cyl, Vec2f u) {
    PbrtShapeSample ss = {0};
    Float area = pbrt_cylinder_area(cyl);
    if (!(area > PBRT_F(0.0))) return ss;
    Float z = cf_lerp(u.x, cyl->z_min, cyl->z_max);
    Float phi = u.y * cyl->phi_max;
    Float sp, cp;
    cf_sincos(phi, &sp, &cp);
    Vec3f p_obj = vec3(cyl->radius * cp, cyl->radius * sp, z);
    Float hit_rad = cf_sqrt(p_obj.x * p_obj.x + p_obj.y * p_obj.y);
    if (hit_rad > PBRT_F(0.0)) {
        p_obj.x *= cyl->radius / hit_rad;
        p_obj.y *= cyl->radius / hit_rad;
    }
    Vec3f p_obj_err = v3_scale(vec3(cf_fabs(p_obj.x), cf_fabs(p_obj.y), PBRT_F(0.0)), pbrt_gamma(3));
    ss.p = xf_point_err(&cyl->render_from_obj, p_obj, p_obj_err, &ss.p_err);
    Vec3f n = v3_norm(xf_normal(&cyl->render_from_obj, vec3(p_obj.x, p_obj.y, PBRT_F(0.0))));
    if (cyl->reverse_orientation) n = v3_neg(n);
    ss.n = n;
    Float dz = cyl->z_max - cyl->z_min;
    ss.uv = vec2(phi / cyl->phi_max, dz != PBRT_F(0.0) ? ((p_obj.z - cyl->z_min) / dz) : PBRT_F(0.0));
    ss.pdf = PBRT_F(1.0) / area;
    ss.valid = true;
    return ss;
}

Float pbrt_cylinder_pdf(const PbrtCylinder *cyl) {
    Float a = pbrt_cylinder_area(cyl);
    return a > PBRT_F(0.0) ? (PBRT_F(1.0) / a) : PBRT_F(0.0);
}

PbrtShapeSample pbrt_cylinder_sample_from_ctx(const PbrtCylinder *cyl,
                                              const PbrtShapeSampleContext *ctx, Vec2f u) {
    PbrtShapeSample invalid = {0};
    PbrtShapeSample ss = pbrt_cylinder_sample(cyl, u);
    if (!ss.valid) return invalid;
    ss.time = ctx->time;
    Vec3f wi = v3_sub(ss.p, ctx->p);
    Float d2 = v3_len_sq(wi);
    if (d2 == PBRT_F(0.0)) return invalid;
    wi = v3_div(wi, cf_sqrt(d2));
    Float denom = v3_abs_dot(ss.n, v3_neg(wi)) / d2;
    if (!(denom > PBRT_F(0.0))) return invalid;
    ss.pdf /= denom;
    if (cf_isinf(ss.pdf) || cf_isnan(ss.pdf)) return invalid;
    return ss;
}

Float pbrt_cylinder_pdf_from_ctx(const PbrtCylinder *cyl,
                               const PbrtShapeSampleContext *ctx, Vec3f wi) {
    Ray ray = pbrt_ssc_spawn_ray(ctx, wi);
    SurfaceInteraction si;
    Float t_hit = PBRT_F(0.0);
    if (!pbrt_cylinder_intersect(cyl, ray, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.0), &si, &t_hit))
        return PBRT_F(0.0);
    Float denom = pbrt_cylinder_area(cyl) * v3_abs_dot(si.n, v3_neg(wi));
    if (!(denom > PBRT_F(0.0))) return PBRT_F(0.0);
    Float pdf = v3_dist_sq(ctx->p, si.p) / denom;
    return (cf_isinf(pdf) || cf_isnan(pdf)) ? PBRT_F(0.0) : pdf;
}

/* --- Disk --- */

PbrtDisk pbrt_disk_make(Transform render_from_obj, bool reverse_orientation,
                        Float height, Float radius, Float inner_radius, Float phi_max_deg) {
    PbrtDisk d;
    d.render_from_obj = render_from_obj;
    d.height = height;
    d.radius = radius;
    d.inner_radius = inner_radius;
    d.phi_max = pbrt_radians(cf_clamp(phi_max_deg, PBRT_F(0.0), PBRT_F(360.0)));
    d.reverse_orientation = reverse_orientation;
    return d;
}

Bounds3f pbrt_disk_bounds(const PbrtDisk *d) {
    Float r = cf_fabs(d->radius);
    return xf_bounds(&d->render_from_obj,
                     bounds3f_make(vec3(-r, -r, d->height), vec3(r, r, d->height)));
}

Float pbrt_disk_area(const PbrtDisk *d) {
    return d->phi_max * PBRT_F(0.5) * (d->radius * d->radius - d->inner_radius * d->inner_radius);
}

bool pbrt_disk_intersect(const PbrtDisk *d, Ray ray, Float t_max,
                         PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                         i32 alpha_tex_id, Float alpha_u,
                         SurfaceInteraction *out_si, Float *out_t_hit) {
    if (!(t_max > PBRT_F(0.0))) return false;
    Vec3f o = xf_inv_point(&d->render_from_obj, ray.o);
    Vec3f dir = xf_inv_vec(&d->render_from_obj, ray.d);
    if (dir.z == PBRT_F(0.0)) return false;

    Float t_hit = (d->height - o.z) / dir.z;
    if (!(t_hit > PBRT_F(0.0) && t_hit < t_max)) return false;

    Vec3f p_hit = vec3(cf_fma(t_hit, dir.x, o.x),
                       cf_fma(t_hit, dir.y, o.y),
                       cf_fma(t_hit, dir.z, o.z));
    Float dist2 = p_hit.x * p_hit.x + p_hit.y * p_hit.y;
    if (!(dist2 <= d->radius * d->radius && dist2 >= d->inner_radius * d->inner_radius))
        return false;

    Float phi = cf_atan2(p_hit.y, p_hit.x);
    if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
    if (!(phi <= d->phi_max)) return false;

    Float r_hit = cf_sqrt(dist2);
    Float u = phi / d->phi_max;
    Float dr = d->radius - d->inner_radius;
    Float v = (dr != PBRT_F(0.0)) ? ((d->radius - r_hit) / dr) : PBRT_F(0.0);

    if (!pbrt_alpha_test(alpha_fn, alpha_ctx, alpha_tex_id, vec2(u, v), 0, ray, t_hit, alpha_u))
        return false;

    if (out_si) {
        p_hit.z = d->height;
        Vec3f dpdu = vec3(-d->phi_max * p_hit.y, d->phi_max * p_hit.x, PBRT_F(0.0));
        Vec3f dpdv = (r_hit > PBRT_F(0.0))
                   ? v3_scale(vec3(p_hit.x, p_hit.y, PBRT_F(0.0)), (d->inner_radius - d->radius) / r_hit)
                   : vec3(d->inner_radius - d->radius, PBRT_F(0.0), PBRT_F(0.0));
        if (r_hit == PBRT_F(0.0))
            dpdu = vec3(PBRT_F(0.0), d->phi_max * d->radius, PBRT_F(0.0));
        bool flip_normal = d->reverse_orientation ^ d->render_from_obj.swaps_handedness;
        Vec3f wo_obj = xf_inv_vec(&d->render_from_obj, v3_neg(ray.d));
        SurfaceInteraction si_obj;
        pbrt_si_init_geom(&si_obj, p_hit, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec2(u, v), wo_obj,
                          dpdu, dpdv, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)),
                          ray.time, flip_normal, 0);
        *out_si = xf_surface_interaction(&d->render_from_obj, &si_obj);
        round_hit_bounds(&out_si->p, &out_si->p_err);
    }
    if (out_t_hit) *out_t_hit = t_hit;
    return true;
}

bool pbrt_disk_intersect_p(const PbrtDisk *d, Ray ray, Float t_max,
                           PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                           i32 alpha_tex_id, Float alpha_u) {
    return pbrt_disk_intersect(d, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u,
                               nullptr, nullptr);
}

PbrtShapeSample pbrt_disk_sample(const PbrtDisk *d, Vec2f u) {
    PbrtShapeSample ss = {0};
    Float area = pbrt_disk_area(d);
    if (!(area > PBRT_F(0.0))) return ss;
    /* As in v4 Disk::Sample, use the full concentric mapping even for
       annuli and sectors. Intersection/PDF queries still honor cuts. */
    Vec2f pd = pbrt_sample_uniform_disk_concentric(u);
    Vec3f p_obj = vec3(pd.x * d->radius, pd.y * d->radius, d->height);
    Float phi = cf_atan2(pd.y, pd.x);
    if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
    Float r_s = cf_sqrt(p_obj.x * p_obj.x + p_obj.y * p_obj.y);
    ss.p = xf_point_err(&d->render_from_obj, p_obj, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), &ss.p_err);
    Vec3f n = v3_norm(xf_normal(&d->render_from_obj, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))));
    if (d->reverse_orientation) n = v3_neg(n);
    ss.n = n;

    Float dr = d->radius - d->inner_radius;
    ss.uv = vec2(d->phi_max > PBRT_F(0.0) ? (phi / d->phi_max) : PBRT_F(0.0),
                 dr != PBRT_F(0.0) ? ((d->radius - r_s) / dr) : PBRT_F(0.0));
    ss.pdf = PBRT_F(1.0) / area;
    ss.valid = true;
    return ss;
}

Float pbrt_disk_pdf(const PbrtDisk *d) {
    Float a = pbrt_disk_area(d);
    return a > PBRT_F(0.0) ? (PBRT_F(1.0) / a) : PBRT_F(0.0);
}

PbrtShapeSample pbrt_disk_sample_from_ctx(const PbrtDisk *d,
                                          const PbrtShapeSampleContext *ctx, Vec2f u) {
    PbrtShapeSample invalid = {0};
    PbrtShapeSample ss = pbrt_disk_sample(d, u);
    if (!ss.valid) return invalid;
    ss.time = ctx->time;
    Vec3f wi = v3_sub(ss.p, ctx->p);
    Float d2 = v3_len_sq(wi);
    if (d2 == PBRT_F(0.0)) return invalid;
    wi = v3_div(wi, cf_sqrt(d2));
    Float denom = v3_abs_dot(ss.n, v3_neg(wi)) / d2;
    if (!(denom > PBRT_F(0.0))) return invalid;
    ss.pdf /= denom;
    if (cf_isinf(ss.pdf) || cf_isnan(ss.pdf)) return invalid;
    return ss;
}

Float pbrt_disk_pdf_from_ctx(const PbrtDisk *d,
                           const PbrtShapeSampleContext *ctx, Vec3f wi) {
    Ray ray = pbrt_ssc_spawn_ray(ctx, wi);
    SurfaceInteraction si;
    Float t_hit = PBRT_F(0.0);
    if (!pbrt_disk_intersect(d, ray, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.0), &si, &t_hit))
        return PBRT_F(0.0);
    Float denom = pbrt_disk_area(d) * v3_abs_dot(si.n, v3_neg(wi));
    if (!(denom > PBRT_F(0.0))) return PBRT_F(0.0);
    Float pdf = v3_dist_sq(ctx->p, si.p) / denom;
    return (cf_isinf(pdf) || cf_isnan(pdf)) ? PBRT_F(0.0) : pdf;
}

/* ============================================================================
 * 6. Cubic Bezier Curves (Flat, Cylinder with #568 Fix, Ribbon) & HotCurve
 * ============================================================================ */

static Vec3f blossom_cubic(const Vec3f cp[4], Float u0, Float u1, Float u2) {
    Vec3f a0 = v3_lerp(u0, cp[0], cp[1]);
    Vec3f a1 = v3_lerp(u0, cp[1], cp[2]);
    Vec3f a2 = v3_lerp(u0, cp[2], cp[3]);
    Vec3f b0 = v3_lerp(u1, a0, a1);
    Vec3f b1 = v3_lerp(u1, a1, a2);
    return v3_lerp(u2, b0, b1);
}

void pbrt_curve_cubic_subseg(const Vec3f cp[4], Float u_min, Float u_max, Vec3f out_cp[4]) {
    out_cp[0] = blossom_cubic(cp, u_min, u_min, u_min);
    out_cp[1] = blossom_cubic(cp, u_min, u_min, u_max);
    out_cp[2] = blossom_cubic(cp, u_min, u_max, u_max);
    out_cp[3] = blossom_cubic(cp, u_max, u_max, u_max);
}

void pbrt_curve_elevate_quad_to_cubic(const Vec3f q[3], Vec3f out_cp[4]) {
    out_cp[0] = q[0];
    out_cp[1] = v3_lerp(PBRT_F(2.0) / PBRT_F(3.0), q[0], q[1]);
    out_cp[2] = v3_lerp(PBRT_F(1.0) / PBRT_F(3.0), q[1], q[2]);
    out_cp[3] = q[2];
}

void pbrt_curve_bspline_to_bezier(const Vec3f bs[4], Vec3f out_cp[4]) {
    Vec3f p01 = v3_lerp(PBRT_F(2.0) / PBRT_F(3.0), bs[0], bs[1]);
    Vec3f p12 = v3_lerp(PBRT_F(1.0) / PBRT_F(3.0), bs[1], bs[2]);
    Vec3f p21 = v3_lerp(PBRT_F(2.0) / PBRT_F(3.0), bs[1], bs[2]);
    Vec3f p23 = v3_lerp(PBRT_F(1.0) / PBRT_F(3.0), bs[2], bs[3]);
    out_cp[0] = v3_lerp(PBRT_F(0.5), p01, p12);
    out_cp[1] = p12;
    out_cp[2] = p21;
    out_cp[3] = v3_lerp(PBRT_F(0.5), p21, p23);
}

PbrtCurve pbrt_curve_make(const Vec3f cp[4], Float w0, Float w1,
                          PbrtCurveType type, const Vec3f ribbon_n[2],
                          Float u_min, Float u_max, u8 split_depth,
                          bool reverse_orientation, bool transform_swaps_handedness) {
    PbrtCurve c = {0};
    for (i32 i = 0; i < 4; ++i) c.cp[i] = cp[i];
    c.width[0] = w0;
    c.width[1] = w1;
    c.u_min = u_min;
    c.u_max = u_max;
    c.type = type;
    c.split_depth = split_depth;
    c.reverse_orientation = reverse_orientation;
    c.transform_swaps_handedness = transform_swaps_handedness;
    if (type == PBRT_CURVE_RIBBON && ribbon_n) {
        c.n[0] = v3_norm(ribbon_n[0]);
        c.n[1] = v3_norm(ribbon_n[1]);
        c.normal_angle = pbrt_angle_between(c.n[0], c.n[1]);
        Float sn = cf_sin(c.normal_angle);
        c.inv_sin_normal_angle = (sn != PBRT_F(0.0)) ? (PBRT_F(1.0) / sn) : PBRT_F(0.0);
    }
    return c;
}

i32 pbrt_curve_split(const PbrtCurve *src, PbrtCurve *out_segs) {
    i32 n_segs = 1 << (src->split_depth > 10 ? 10 : src->split_depth);
    Float du = (src->u_max - src->u_min) / (Float)n_segs;
    for (i32 i = 0; i < n_segs; ++i) {
        PbrtCurve seg = *src;
        Float a = src->u_min + (Float)i * du;
        Float b = (i + 1 == n_segs) ? src->u_max : (src->u_min + (Float)(i + 1) * du);
        if (src->flags & PBRT_CURVE_FLAG_PREBLOSSOMED) {
            Float s0 = (Float)i / (Float)n_segs;
            Float s1 = (Float)(i + 1) / (Float)n_segs;
            pbrt_curve_cubic_subseg(src->cp, s0, s1, seg.cp);
        } else {
            pbrt_curve_cubic_subseg(src->cp, a, b, seg.cp);
        }
        seg.u_min = a;
        seg.u_max = b;
        seg.split_depth = 0;
        seg.flags |= PBRT_CURVE_FLAG_PREBLOSSOMED;
        out_segs[i] = seg;
    }
    return n_segs;
}

void pbrt_curve_extract_subseg(const PbrtCurve *parent, u32 seg_idx, PbrtCurve *out_seg) {
    if (parent->split_depth == 0) {
        *out_seg = *parent;
        return;
    }
    u32 n_segs = 1u << (parent->split_depth > 10 ? 10 : parent->split_depth);
    Float du = (parent->u_max - parent->u_min) / (Float)n_segs;
    PbrtCurve seg = *parent;
    Float a = parent->u_min + (Float)seg_idx * du;
    Float b = (seg_idx + 1u == n_segs) ? parent->u_max : (parent->u_min + (Float)(seg_idx + 1u) * du);
    if (parent->flags & PBRT_CURVE_FLAG_PREBLOSSOMED) {
        Float s0 = (Float)seg_idx / (Float)n_segs;
        Float s1 = (Float)(seg_idx + 1u) / (Float)n_segs;
        pbrt_curve_cubic_subseg(parent->cp, s0, s1, seg.cp);
    } else {
        pbrt_curve_cubic_subseg(parent->cp, a, b, seg.cp);
    }
    seg.u_min = a;
    seg.u_max = b;
    seg.split_depth = 0;
    seg.flags |= PBRT_CURVE_FLAG_PREBLOSSOMED;
    *out_seg = seg;
}

void pbrt_curve_pack_hot(const PbrtCurve *src, u32 group_id, bool has_alpha,
                         PbrtHotCurve *out_hot, PbrtCurveRibbonData *out_ribbon) {
    Vec3f seg_cp[4];
    const Vec3f *cp = src->cp;
    if (!(src->flags & PBRT_CURVE_FLAG_PREBLOSSOMED) &&
        !(src->u_min == PBRT_F(0.0) && src->u_max == PBRT_F(1.0))) {
        pbrt_curve_cubic_subseg(src->cp, src->u_min, src->u_max, seg_cp);
        cp = seg_cp;
    }
    out_hot->cp_x = (Float4){ cp[0].x, cp[1].x, cp[2].x, cp[3].x };
    out_hot->cp_y = (Float4){ cp[0].y, cp[1].y, cp[2].y, cp[3].y };
    out_hot->cp_z = (Float4){ cp[0].z, cp[1].z, cp[2].z, cp[3].z };
    out_hot->width[0] = cf_lerp(src->u_min, src->width[0], src->width[1]);
    out_hot->width[1] = cf_lerp(src->u_max, src->width[0], src->width[1]);

    i32 u0_i = i32_clamp((i32)cf_floor(src->u_min * PBRT_F(65536.0) + PBRT_F(0.5)), 0, 65535);
    i32 u1_i = i32_clamp((i32)cf_floor(src->u_max * PBRT_F(65536.0) + PBRT_F(0.5)), u0_i + 1, 65536);
    out_hot->u_min_q = (u16)u0_i;
    out_hot->du_m1_q = (u16)(u1_i - u0_i - 1);

    u32 gf = (group_id & PBRT_HC_GROUP_MASK) | (((u32)src->type & 3u) << PBRT_HC_TYPE_SHIFT);
    if (src->reverse_orientation ^ src->transform_swaps_handedness)
        gf |= PBRT_HC_FLAG_FLIP_NORMAL;
    if (has_alpha)
        gf |= PBRT_HC_FLAG_HAS_ALPHA;
    out_hot->group_flags = gf;

    if (out_ribbon && src->type == PBRT_CURVE_RIBBON) {
        out_ribbon->n0 = src->n[0];
        out_ribbon->n1 = src->n[1];
        out_ribbon->normal_angle = src->normal_angle;
        out_ribbon->inv_sin_normal_angle = src->inv_sin_normal_angle;
    }
}

Bounds3f pbrt_curve_bounds(const PbrtCurve *c) {
    Vec3f seg[4];
    const Vec3f *cp = c->cp;
    if (!(c->flags & PBRT_CURVE_FLAG_PREBLOSSOMED) && !(c->u_min == PBRT_F(0.0) && c->u_max == PBRT_F(1.0))) {
        pbrt_curve_cubic_subseg(c->cp, c->u_min, c->u_max, seg);
        cp = seg;
    }
    Bounds3f b = bounds3f_union(bounds3f_make(cp[0], cp[1]), bounds3f_make(cp[2], cp[3]));
    Float wa = cf_lerp(c->u_min, c->width[0], c->width[1]);
    Float wb = cf_lerp(c->u_max, c->width[0], c->width[1]);
    Float hw = PBRT_F(0.5) * cf_max(wa, wb);
    b.pmin = v3_sub(b.pmin, vec3_splat(hw));
    b.pmax = v3_add(b.pmax, vec3_splat(hw));
    return b;
}

Float pbrt_curve_area(const PbrtCurve *c) {
    Vec3f seg[4];
    const Vec3f *cp = c->cp;
    if (!(c->flags & PBRT_CURVE_FLAG_PREBLOSSOMED) && !(c->u_min == PBRT_F(0.0) && c->u_max == PBRT_F(1.0))) {
        pbrt_curve_cubic_subseg(c->cp, c->u_min, c->u_max, seg);
        cp = seg;
    }
    Float wa = cf_lerp(c->u_min, c->width[0], c->width[1]);
    Float wb = cf_lerp(c->u_max, c->width[0], c->width[1]);
    Float len = v3_dist(cp[0], cp[1]) + v3_dist(cp[1], cp[2]) + v3_dist(cp[2], cp[3]);
    return len * PBRT_F(0.5) * (wa + wb);
}

PBRT_INLINE void subdiv_bezier4(Float4 p, Float4 *left, Float4 *right) {
    const Float4 half = v4_splat(PBRT_F(0.5));
    Float4 p1  = __builtin_shufflevector(p, p, 1, 2, 3, 3);
    Float4 m1  = (p + p1) * half;                           /* [p01, p12, p23, p3] */
    Float4 m1s = __builtin_shufflevector(m1, m1, 1, 2, 2, 3);
    Float4 m2  = (m1 + m1s) * half;                         /* [p012, p123, p23, p3] */
    Float4 m2s = __builtin_shufflevector(m2, m2, 1, 1, 2, 3);
    Float4 r   = (m2 + m2s) * half;                         /* [pMid, p123, p23, p3] */
    Float4 l01 = __builtin_shufflevector(p, m1, 0, 4, 0, 4);
    Float4 l23 = __builtin_shufflevector(m2, r, 0, 4, 0, 4);
    *left  = __builtin_shufflevector(l01, l23, 0, 1, 4, 5);
    *right = r;
}

PBRT_INLINE bool curve_overlaps_ray4(Float4 vx, Float4 vy, Float4 vz, Float hw, Float z_max, Float *out_minz) {
    if (v4_hmin(vy) > hw || v4_hmax(vy) < -hw) return false;
    if (v4_hmin(vx) > hw || v4_hmax(vx) < -hw) return false;
    Float mnz = v4_hmin(vz);
    if (mnz > z_max + hw || v4_hmax(vz) < -hw) return false;
    *out_minz = mnz;
    return true;
}

PBRT_NOINLINE PBRT_COLD static bool curve_subdiv_hot(
    Float4 rx, Float4 ry, Float4 rz,
    const PbrtHotCurve *hc, const PbrtCurveRibbonData *ribbon,
    i32 alpha_tex_id,
    Vec3f ex, Vec3f ey, Vec3f ez,
    Float ray_len, Float inv_rl, Float t_max,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Ray orig_ray, Float alpha_u,
    PbrtCurveHit *out_hit) {

    /* Vectorized L0 = max_{i in 0..1, c in x..z} |cp[i].c - 2*cp[i+1].c + cp[i+2].c| */
    Float4 n2 = v4_splat(-PBRT_F(2.0));
    Float4 p0xy = __builtin_shufflevector(rx, ry, 0, 1, 4, 5);
    Float4 p1xy = __builtin_shufflevector(rx, ry, 1, 2, 5, 6);
    Float4 p2xy = __builtin_shufflevector(rx, ry, 2, 3, 6, 7);
    Float4 axy  = v4_abs(v4_fma(n2, p1xy, p0xy + p2xy));

    Float4 p0z = __builtin_shufflevector(rz, rz, 0, 1, 0, 1);
    Float4 p1z = __builtin_shufflevector(rz, rz, 1, 2, 1, 2);
    Float4 p2z = __builtin_shufflevector(rz, rz, 2, 3, 2, 3);
    Float4 az  = v4_abs(v4_fma(n2, p1z, p0z + p2z));

    Float l0 = v4_hmax(v4_max(axy, az));
    i32 max_depth = 0;
    Float mw = cf_max(hc->width[0], hc->width[1]);
    Float arg = (mw > PBRT_F(0.0)) ? (l0 * (PBRT_SQRT2 * PBRT_F(6.0) / (PBRT_F(8.0) * PBRT_F(0.05))) / mw) : PBRT_F(0.0);
    if (arg > PBRT_F(1.0)) {
#ifdef PBRT_FLOAT_AS_DOUBLE
        u64 bits = f64_to_u64(arg);
        i32 e_raw = (i32)(bits >> 52) - 1023;
        u64 sig = bits & 0x000FFFFFFFFFFFFFull;
        i32 l2 = e_raw + (sig >= 0x0006a09e667f3bcdull ? 1 : 0);
#else
        u32 bits = f32_to_u32(arg);
        i32 e_raw = (i32)(bits >> 23) - 127;
        i32 sig = (i32)(bits & 0x007FFFFFu);
        i32 l2 = e_raw + (sig >= 0x003504F3 ? 1 : 0);
#endif
        max_depth = i32_clamp(l2 >> 1, 0, 10);
    }

    typedef struct CurveStackEntry {
        alignas(alignof(Float4)) Float4 cx, cy, cz;
        Float   s0, s1;
        Float   wa, wb;
        i32   depth;
    } CurveStackEntry;

    CurveStackEntry stack[16];
    stack[0] = (CurveStackEntry){ rx, ry, rz, PBRT_F(0.0), PBRT_F(1.0), hc->width[0], hc->width[1], max_depth };
    i32 sp = 1;

    Float cur_t = t_max;
    Float z_max = ray_len * t_max;
    bool hit_any = false;
    bool is_ribbon = (pbrt_hot_curve_type(hc) == PBRT_CURVE_RIBBON) && (ribbon != nullptr);
    bool has_alpha = (alpha_tex_id >= 0) && (alpha_fn != nullptr);
    Float hc_u_min = pbrt_hot_curve_u_min(hc);
    Float hc_u_max = pbrt_hot_curve_u_max(hc);

    while (sp > 0) {
        CurveStackEntry cur = stack[--sp];
        if (cur.depth > 0) {
            Float4 lx, rx_s, ly, ry_s, lz, rz_s;
            subdiv_bezier4(cur.cx, &lx, &rx_s);
            subdiv_bezier4(cur.cy, &ly, &ry_s);
            subdiv_bezier4(cur.cz, &lz, &rz_s);

            Float smid = PBRT_F(0.5) * (cur.s0 + cur.s1);
            Float wmid = PBRT_F(0.5) * (cur.wa + cur.wb);
            Float hw0 = PBRT_F(0.5) * cf_max(cur.wa, wmid);
            Float hw1 = PBRT_F(0.5) * cf_max(wmid, cur.wb);
            Float mz0 = PBRT_F(0.0), mz1 = PBRT_F(0.0);
            bool ok0 = curve_overlaps_ray4(lx, ly, lz, hw0, z_max, &mz0);
            bool ok1 = curve_overlaps_ray4(rx_s, ry_s, rz_s, hw1, z_max, &mz1);

            if (ok0 && ok1) {
                if (mz0 <= mz1) {
                    stack[sp++] = (CurveStackEntry){ rx_s, ry_s, rz_s, smid, cur.s1, wmid, cur.wb, cur.depth - 1 };
                    stack[sp++] = (CurveStackEntry){ lx, ly, lz, cur.s0, smid, cur.wa, wmid, cur.depth - 1 };
                } else {
                    stack[sp++] = (CurveStackEntry){ lx, ly, lz, cur.s0, smid, cur.wa, wmid, cur.depth - 1 };
                    stack[sp++] = (CurveStackEntry){ rx_s, ry_s, rz_s, smid, cur.s1, wmid, cur.wb, cur.depth - 1 };
                }
            } else if (ok0) {
                stack[sp++] = (CurveStackEntry){ lx, ly, lz, cur.s0, smid, cur.wa, wmid, cur.depth - 1 };
            } else if (ok1) {
                stack[sp++] = (CurveStackEntry){ rx_s, ry_s, rz_s, smid, cur.s1, wmid, cur.wb, cur.depth - 1 };
            }
            continue;
        }

        /* Leaf test: endpoint tangent perpendiculars */
        Float c0x = cur.cx[0], c1x = cur.cx[1], c2x = cur.cx[2], c3x = cur.cx[3];
        Float c0y = cur.cy[0], c1y = cur.cy[1], c2y = cur.cy[2], c3y = cur.cy[3];

        Float edge0 = cf_fma(c0x, c0x - c1x, (c1y - c0y) * (-c0y));
        if (!(edge0 >= PBRT_F(0.0))) continue;
        Float edge1 = cf_fma(c3x, c3x - c2x, (c2y - c3y) * (-c3y));
        if (!(edge1 >= PBRT_F(0.0))) continue;

        Float sx = c3x - c0x, sy = c3y - c0y;
        Float denom = cf_fma(sy, sy, sx * sx);
        if (!(denom > PBRT_F(0.0))) continue;
        Float w = cf_fma(-c0y, sy, -c0x * sx) / denom;
        Float wc = cf_clamp(w, PBRT_F(0.0), PBRT_F(1.0));
        Float s_hit = cf_clamp(cf_lerp(w, cur.s0, cur.s1), cur.s0, cur.s1);
        Float hit_w = cf_lerp(wc, cur.wa, cur.wb);

        Vec3f n_hit = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
        if (is_ribbon) {
            if (ribbon->normal_angle == PBRT_F(0.0)) {
                n_hit = ribbon->n0;
            } else {
                Float u_rib = cf_lerp(s_hit, hc_u_min, hc_u_max);
                Float s0 = cf_sin((PBRT_F(1.0) - u_rib) * ribbon->normal_angle) * ribbon->inv_sin_normal_angle;
                Float s1 = cf_sin(u_rib * ribbon->normal_angle) * ribbon->inv_sin_normal_angle;
                n_hit = v3_add(v3_scale(ribbon->n0, s0), v3_scale(ribbon->n1, s1));
            }
            hit_w *= v3_abs_dot(n_hit, ez);
        }
        if (!(hit_w > PBRT_F(0.0))) continue;

        /* Cubic Bernstein evaluation for X, Y (defer Z & derivative until inside width) */
        Float omt = PBRT_F(1.0) - wc;
        Float omt2 = omt * omt, wc2 = wc * wc;
        Float4 bv = { omt * omt2, PBRT_F(3.0) * wc * omt2, PBRT_F(3.0) * wc2 * omt, wc * wc2 };
        Float pcx = v4_hsum(cur.cx * bv);
        Float pcy = v4_hsum(cur.cy * bv);
        Float dist2 = cf_fma(pcy, pcy, pcx * pcx);
        if (dist2 > PBRT_F(0.25) * hit_w * hit_w) continue;

        Float pcz = v4_hsum(cur.cz * bv);
        if (pcz <= PBRT_F(0.0) || pcz > z_max) continue;

        Float t_hit = pcz * inv_rl;
        if (t_hit > cur_t) continue;

        if (!out_hit && !has_alpha)
            return true;

        /* Compute transverse v coordinate (needed for out_hit or alpha UV) */
        Float tw2 = PBRT_F(2.0) * wc * omt;
        Float4 dv = { -omt2, omt2 - tw2, tw2 - wc2, wc2 };
        Float dpx = v4_hsum(cur.cx * dv);
        Float dpy = v4_hsum(cur.cy * dv);
        Float dpz = v4_hsum(cur.cz * dv);
        if (dpx * dpx + dpy * dpy + dpz * dpz <= PBRT_F(0.0)) {
            dpx = sx;
            dpy = sy;
        }
        Float dist = cf_sqrt(dist2);
        Float ef = cf_fma(pcx, dpy, dpx * (-pcy));
        Float v_hit = (ef > PBRT_F(0.0)) ? (PBRT_F(0.5) + dist / hit_w) : (PBRT_F(0.5) - dist / hit_w);
        v_hit = cf_clamp(v_hit, PBRT_F(0.0), PBRT_F(1.0));

        if (has_alpha) {
            Float u_hit = cf_clamp(cf_lerp(s_hit, hc_u_min, hc_u_max), hc_u_min, hc_u_max);
            if (!pbrt_alpha_test(alpha_fn, alpha_ctx, alpha_tex_id, vec2(u_hit, v_hit), 0,
                                 orig_ray, t_hit, alpha_u))
                continue;
            if (!out_hit) return true;
        }

        cur_t = t_hit;
        z_max = pcz;
        out_hit->t = t_hit;
        out_hit->s = s_hit;
        out_hit->v = v_hit;
        out_hit->hit_width = hit_w;
        out_hit->n_hit = n_hit;
        out_hit->ex = ex;
        out_hit->ey = ey;
        out_hit->ez = ez;
        hit_any = true;
    }
    return hit_any;
}

bool pbrt_hot_curve_intersect_raw(const PbrtHotCurve *hc, const PbrtCurveRibbonData *ribbon,
                                  i32 alpha_tex_id,
                                  Vec3f ro, Vec3f dir, Float ray_len, Float inv_rl,
                                  Float t_max, PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                  Ray orig_ray, Float alpha_u, PbrtCurveHit *out_hit) {
    Float wmax = cf_max(hc->width[0], hc->width[1]);
    if (PBRT_UNLIKELY(!(wmax > PBRT_F(0.0)) || !(t_max > PBRT_F(0.0))))
        return false;

    Float hw = PBRT_F(0.5) * wmax;
    Float4 dx = hc->cp_x - v4_splat(ro.x);
    Float4 dy = hc->cp_y - v4_splat(ro.y);
    Float4 dz = hc->cp_z - v4_splat(ro.z);

    /* Z-first overlap reject before cross/sqrt */
    Float4 rz = v4_fma(dz, v4_splat(dir.z), v4_fma(dy, v4_splat(dir.y), dx * v4_splat(dir.x)));
    Float z_max = ray_len * t_max;
    if (v4_hmax(rz) < -hw || v4_hmin(rz) > z_max + hw)
        return false;

    /* Chord = cp3 - cp0 */
    Vec3f chord = vec3(dx[3] - dx[0], dy[3] - dy[0], dz[3] - dz[0]);
    Vec3f dy_raw = v3_cross(dir, chord);
    Float dy2 = v3_len_sq(dy_raw);

    Vec3f ey;
    Float4 ry;
    if (PBRT_LIKELY(dy2 > PBRT_F(0.0))) {
        /* Zero-sqrt narrow-axis Y early rejection */
        Float4 uy = v4_fma(dz, v4_splat(dy_raw.z),
                          v4_fma(dy, v4_splat(dy_raw.y), dx * v4_splat(dy_raw.x)));
        Float dout = cf_max(-v4_hmax(uy), v4_hmin(uy));
        if (dout > PBRT_F(0.0) && dout * dout > hw * hw * dy2)
            return false;
        Float inv_dy = PBRT_F(1.0) / cf_sqrt(dy2);
        ey = v3_scale(dy_raw, inv_dy);
        ry = uy * v4_splat(inv_dy);
    } else {
        Vec3f tmp;
        pbrt_coordinate_system(dir, &ey, &tmp);
        ry = v4_fma(dz, v4_splat(ey.z), v4_fma(dy, v4_splat(ey.y), dx * v4_splat(ey.x)));
        if (v4_hmax(ry) < -hw || v4_hmin(ry) > hw)
            return false;
    }

    Vec3f ex = v3_cross(ey, dir);
    Float4 rx = v4_fma(dz, v4_splat(ex.z), v4_fma(dy, v4_splat(ex.y), dx * v4_splat(ex.x)));
    if (v4_hmax(rx) < -hw || v4_hmin(rx) > hw)
        return false;

    return curve_subdiv_hot(rx, ry, rz, hc, ribbon, alpha_tex_id, ex, ey, dir, ray_len, inv_rl, t_max,
                            alpha_fn, alpha_ctx, orig_ray, alpha_u, out_hit);
}

void pbrt_hot_curve_fill_si(const PbrtHotCurve *hc, const PbrtCurveHit *hit,
                            Ray ray, SurfaceInteraction *out_si) {
    Float hc_u_min = pbrt_hot_curve_u_min(hc);
    Float du_seg   = pbrt_hot_curve_du(hc);
    Float hc_u_max = hc_u_min + du_seg;
    Float u_hit = cf_clamp(cf_lerp(hit->s, hc_u_min, hc_u_max), hc_u_min, hc_u_max);
    Float wc = cf_clamp(hit->s, PBRT_F(0.0), PBRT_F(1.0));

    /* Evaluate cubic Bezier tangent dC_seg/ds on pre-blossomed control points, then scale by 1/du_seg */
    Vec3f p0 = vec3(hc->cp_x[0], hc->cp_y[0], hc->cp_z[0]);
    Vec3f p1 = vec3(hc->cp_x[1], hc->cp_y[1], hc->cp_z[1]);
    Vec3f p2 = vec3(hc->cp_x[2], hc->cp_y[2], hc->cp_z[2]);
    Vec3f p3 = vec3(hc->cp_x[3], hc->cp_y[3], hc->cp_z[3]);
    Vec3f a0 = v3_lerp(wc, p0, p1), a1 = v3_lerp(wc, p1, p2), a2 = v3_lerp(wc, p2, p3);
    Vec3f b0 = v3_lerp(wc, a0, a1), b1 = v3_lerp(wc, a1, a2);
    Vec3f dpds = v3_sub(b1, b0);
    Vec3f dpdu_seg = (v3_len_sq(dpds) > PBRT_F(0.0)) ? v3_scale(dpds, PBRT_F(3.0)) : v3_sub(p3, p0);
    Vec3f dpdu = (du_seg > PBRT_F(0.0)) ? v3_scale(dpdu_seg, PBRT_F(1.0) / du_seg) : dpdu_seg;
    if (v3_len_sq(dpdu) == PBRT_F(0.0)) dpdu = hit->ex;

    PbrtCurveType ctype = pbrt_hot_curve_type(hc);
    Vec3f dpdv;
    if (ctype == PBRT_CURVE_RIBBON) {
        dpdv = v3_scale(v3_norm(v3_cross(hit->n_hit, dpdu)), hit->hit_width);
    } else {
        Vec3f dpdu_plane = vec3(v3_dot(dpdu, hit->ex),
                                v3_dot(dpdu, hit->ey),
                                v3_dot(dpdu, hit->ez));
        Vec3f dvp0 = vec3(-dpdu_plane.y, dpdu_plane.x, PBRT_F(0.0));
        Vec3f dpdv_plane = v3_scale(v3_len_sq(dvp0) > PBRT_F(0.0) ? v3_norm(dvp0) : vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)),
                                    hit->hit_width);
        if (ctype == PBRT_CURVE_CYLINDER) {
            /* CRITICAL #568 FIX: Rotate(+theta, dpduPlane) with theta in [-90, +90] deg! */
            Float theta_rad = pbrt_radians(cf_lerp(hit->v, -PBRT_F(90.0), PBRT_F(90.0)));
            Float sr, cr;
            cf_sincos(theta_rad, &sr, &cr);
            Vec3f axis = v3_norm(dpdu_plane);
            Float kdv = v3_dot(axis, dpdv_plane);
            dpdv_plane = v3_add(v3_add(v3_scale(dpdv_plane, cr),
                                       v3_scale(v3_cross(axis, dpdv_plane), sr)),
                                v3_scale(axis, kdv * (PBRT_F(1.0) - cr)));
        }
        dpdv = v3_add(v3_add(v3_scale(hit->ex, dpdv_plane.x),
                             v3_scale(hit->ey, dpdv_plane.y)),
                      v3_scale(hit->ez, dpdv_plane.z));
    }

    Vec3f p_hit = ray_at(ray, hit->t);
    Vec3f p_err = vec3_splat(hit->hit_width);
    bool flip_normal = (hc->group_flags & PBRT_HC_FLAG_FLIP_NORMAL) != 0u;
    pbrt_si_init_geom(out_si, p_hit, p_err, vec2(u_hit, hit->v), v3_neg(hit->ez),
                      dpdu, dpdv, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)),
                      ray.time, flip_normal, 0);
}

bool pbrt_curve_intersect(const PbrtCurve *c, Ray ray, Float t_max,
                          PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                          i32 alpha_tex_id, Float alpha_u,
                          SurfaceInteraction *out_si, Float *out_t_hit) {
    Float rd2 = v3_len_sq(ray.d);
    if (!(rd2 > PBRT_F(0.0)) || !(t_max > PBRT_F(0.0))) return false;
    Float rl = cf_sqrt(rd2);
    Float inv_rl = PBRT_F(1.0) / rl;
    Vec3f dir = v3_scale(ray.d, inv_rl);

    PbrtHotCurve hc;
    PbrtCurveRibbonData rib = {0};
    pbrt_curve_pack_hot(c, 0u, alpha_tex_id >= 0, &hc, &rib);
    PbrtCurveHit hit;
    bool ok = pbrt_hot_curve_intersect_raw(&hc, c->type == PBRT_CURVE_RIBBON ? &rib : nullptr,
                                           alpha_tex_id,
                                           ray.o, dir, rl, inv_rl, t_max,
                                           alpha_fn, alpha_ctx, ray, alpha_u,
                                           out_si || out_t_hit ? &hit : nullptr);
    if (!ok) return false;
    if (out_si) pbrt_hot_curve_fill_si(&hc, &hit, ray, out_si);
    if (out_t_hit) *out_t_hit = hit.t;
    return true;
}

bool pbrt_curve_intersect_p(const PbrtCurve *c, Ray ray, Float t_max,
                            PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                            i32 alpha_tex_id, Float alpha_u) {
    return pbrt_curve_intersect(c, ray, t_max, alpha_fn, alpha_ctx, alpha_tex_id, alpha_u,
                                nullptr, nullptr);
}

/* ============================================================================
 * 7. Exact pbrt-v4 Loop Subdivision Surface Tessellator (Zero-libc SysArena)
 * ============================================================================ */

#define SD_NEXT(i) (((i) + 1) % 3)
#define SD_PREV(i) (((i) + 2) % 3)

typedef struct SDFace SDFace;

typedef struct SDVertex {
    Vec3f            p;
    SDFace          *start_face;
    struct SDVertex *child;
    i32              id;
    bool             regular;
    bool             boundary;
} SDVertex;

struct SDFace {
    SDVertex *v[3];
    SDFace   *f[3];
    SDFace   *children[4];
};

static i32 sd_face_vnum(const SDFace *f, const SDVertex *vert) {
    for (i32 i = 0; i < 3; ++i)
        if (f->v[i] == vert) return i;
    return 0;
}

static SDFace *sd_face_next(const SDFace *f, const SDVertex *vert) {
    return f->f[sd_face_vnum(f, vert)];
}

static SDFace *sd_face_prev(const SDFace *f, const SDVertex *vert) {
    return f->f[SD_PREV(sd_face_vnum(f, vert))];
}

static SDVertex *sd_face_next_vert(const SDFace *f, const SDVertex *vert) {
    return f->v[SD_NEXT(sd_face_vnum(f, vert))];
}

static SDVertex *sd_face_prev_vert(const SDFace *f, const SDVertex *vert) {
    return f->v[SD_PREV(sd_face_vnum(f, vert))];
}

static SDVertex *sd_face_other_vert(const SDFace *f, const SDVertex *v0, const SDVertex *v1) {
    for (i32 i = 0; i < 3; ++i)
        if (f->v[i] != v0 && f->v[i] != v1) return f->v[i];
    return f->v[0];
}

static i32 sd_vert_valence(const SDVertex *v) {
    SDFace *f = v->start_face;
    if (!f) return 0;
    if (!v->boundary) {
        i32 nf = 1;
        while ((f = sd_face_next(f, v)) != nullptr && f != v->start_face)
            ++nf;
        return nf;
    } else {
        i32 nf = 1;
        while ((f = sd_face_next(f, v)) != nullptr)
            ++nf;
        f = v->start_face;
        while ((f = sd_face_prev(f, v)) != nullptr)
            ++nf;
        return nf + 1;
    }
}

static void sd_vert_one_ring(const SDVertex *v, Vec3f *ring) {
    if (!v->boundary) {
        SDFace *face = v->start_face;
        do {
            *ring++ = sd_face_next_vert(face, v)->p;
            face = sd_face_next(face, v);
        } while (face != nullptr && face != v->start_face);
    } else {
        SDFace *face = v->start_face, *f2;
        while ((f2 = sd_face_next(face, v)) != nullptr)
            face = f2;
        *ring++ = sd_face_next_vert(face, v)->p;
        do {
            *ring++ = sd_face_prev_vert(face, v)->p;
            face = sd_face_prev(face, v);
        } while (face != nullptr);
    }
}

static Float sd_beta(i32 valence) {
    return (valence == 3) ? (PBRT_F(3.0) / PBRT_F(16.0)) : (PBRT_F(3.0) / (PBRT_F(8.0) * (Float)valence));
}

static Float sd_loop_gamma(i32 valence) {
    return PBRT_F(1.0) / ((Float)valence + PBRT_F(3.0) / (PBRT_F(8.0) * sd_beta(valence)));
}

static Vec3f sd_weight_one_ring(const SDVertex *v, Float beta, Vec3f *scratch, i32 *scratch_cap) {
    i32 val = sd_vert_valence(v);
    if (val <= 0) return v->p;
    if (val > *scratch_cap) {
        *scratch_cap = val * 2;
        /* Caller reallocated or pass large enough buffer; fallback stack if small */
    }
    Vec3f stack_ring[64];
    Vec3f *ring = (val <= 64) ? stack_ring : scratch;
    sd_vert_one_ring(v, ring);
    Vec3f p = v3_scale(v->p, PBRT_F(1.0) - (Float)val * beta);
    for (i32 i = 0; i < val; ++i)
        p = v3_add(p, v3_scale(ring[i], beta));
    return p;
}

static Vec3f sd_weight_boundary(const SDVertex *v, Float beta, Vec3f *scratch) {
    i32 val = sd_vert_valence(v);
    if (val < 2) return v->p;
    Vec3f stack_ring[64];
    Vec3f *ring = (val <= 64) ? stack_ring : scratch;
    sd_vert_one_ring(v, ring);
    Vec3f p = v3_scale(v->p, PBRT_F(1.0) - PBRT_F(2.0) * beta);
    p = v3_add(p, v3_scale(ring[0], beta));
    p = v3_add(p, v3_scale(ring[val - 1], beta));
    return p;
}

/* Open-addressed hash table keyed by undirected edge (min_id, max_id) */
typedef struct SDEdgeEntry {
    u64       key; /* 0 = empty; otherwise ((u64)(v0+1) << 32) | (u64)(v1+1) */
    SDFace   *f0;
    SDVertex *odd_v;
    i32       f0_edge;
} SDEdgeEntry;

typedef struct SDEdgeMap {
    SDEdgeEntry *entries;
    usize        mask;
} SDEdgeMap;

PBRT_INLINE u64 sd_edge_key(i32 id0, i32 id1) {
    i32 a = id0 < id1 ? id0 : id1;
    i32 b = id0 < id1 ? id1 : id0;
    return ((u64)(u32)(a + 1) << 32) | (u64)(u32)(b + 1);
}

static void sd_map_init(SDEdgeMap *m, usize expected_edges) {
    usize cap = 16;
    while (cap < expected_edges * 2u + 8u) cap <<= 1;
    m->entries = (SDEdgeEntry *)sys_alloc_zero(cap * sizeof(SDEdgeEntry));
    m->mask = cap - 1u;
}

static void sd_map_destroy(SDEdgeMap *m) {
    sys_free(m->entries);
    m->entries = nullptr;
    m->mask = 0;
}

static SDEdgeEntry *sd_map_find_or_insert(SDEdgeMap *m, u64 key, bool *found) {
    usize idx = (usize)pbrt_mix_bits(key) & m->mask;
    for (;;) {
        SDEdgeEntry *e = &m->entries[idx];
        if (e->key == 0ull) {
            e->key = key;
            *found = false;
            return e;
        }
        if (e->key == key) {
            *found = true;
            return e;
        }
        idx = (idx + 1u) & m->mask;
    }
}

bool pbrt_loop_subdiv(const Transform *render_from_obj, bool reverse_orientation,
                      i32 n_levels, const i32 *indices, i32 n_indices,
                      const Vec3f *p, i32 n_verts, PbrtTriangleMesh *out_mesh) {
    memset(out_mesh, 0, sizeof(*out_mesh));
    if (!indices || !p || n_verts <= 0 || n_indices < 3 || (n_indices % 3) != 0)
        return false;
    if (n_levels < 0) n_levels = 0;

    Transform id = xf_identity();
    const Transform *xf = render_from_obj ? render_from_obj : &id;

    SysArena arena;
    sys_arena_init(&arena, 256u * 1024u);

    i32 n_faces = n_indices / 3;
    SDVertex **verts = (SDVertex **)sys_alloc((usize)n_verts * sizeof(SDVertex *));
    SDFace   **faces = (SDFace **)sys_alloc((usize)n_faces * sizeof(SDFace *));
    SDVertex  *v_init = (SDVertex *)sys_arena_alloc_zero(&arena, (usize)n_verts * sizeof(SDVertex), 8);
    SDFace    *f_init = (SDFace *)sys_arena_alloc_zero(&arena, (usize)n_faces * sizeof(SDFace), 8);
    for (i32 i = 0; i < n_verts; ++i) {
        v_init[i].p = p[i];
        v_init[i].id = i;
        verts[i] = &v_init[i];
    }
    for (i32 i = 0; i < n_faces; ++i) {
        SDFace *f = &f_init[i];
        faces[i] = f;
        for (i32 j = 0; j < 3; ++j) {
            i32 vi = indices[3 * i + j];
            if (vi < 0 || vi >= n_verts) {
                sys_free(verts); sys_free(faces); sys_arena_destroy(&arena);
                return false;
            }
            f->v[j] = verts[vi];
            verts[vi]->start_face = f;
        }
    }

    /* Connect neighbor faces across shared edges */
    SDEdgeMap emap;
    sd_map_init(&emap, (usize)n_faces * 3u);
    for (i32 i = 0; i < n_faces; ++i) {
        SDFace *f = faces[i];
        for (i32 e = 0; e < 3; ++e) {
            u64 key = sd_edge_key(f->v[e]->id, f->v[SD_NEXT(e)]->id);
            bool found = false;
            SDEdgeEntry *ent = sd_map_find_or_insert(&emap, key, &found);
            if (!found) {
                ent->f0 = f;
                ent->f0_edge = e;
            } else {
                ent->f0->f[ent->f0_edge] = f;
                f->f[e] = ent->f0;
            }
        }
    }
    sd_map_destroy(&emap);

    /* Finish vertex initialization (boundary & regular flags) */
    for (i32 i = 0; i < n_verts; ++i) {
        SDVertex *v = verts[i];
        if (!v->start_face) continue;
        SDFace *f = v->start_face;
        do {
            f = sd_face_next(f, v);
        } while (f != nullptr && f != v->start_face);
        v->boundary = (f == nullptr);
        i32 val = sd_vert_valence(v);
        v->regular = (!v->boundary && val == 6) || (v->boundary && val == 4);
    }

    i32 ring_cap = 256;
    Vec3f *ring_scratch = (Vec3f *)sys_alloc((usize)ring_cap * sizeof(Vec3f));

    i32 cur_nv = n_verts;
    i32 cur_nf = n_faces;
    for (i32 lvl = 0; lvl < n_levels; ++lvl) {
        i32 max_new_v = cur_nv + cur_nf * 3;
        i32 new_nf = cur_nf * 4;
        SDVertex **new_verts = (SDVertex **)sys_alloc((usize)max_new_v * sizeof(SDVertex *));
        SDFace   **new_faces = (SDFace **)sys_alloc((usize)new_nf * sizeof(SDFace *));
        i32 new_nv = 0;

        /* Allocate child even vertices */
        SDVertex *even_pool = (SDVertex *)sys_arena_alloc_zero(&arena, (usize)cur_nv * sizeof(SDVertex), 8);
        for (i32 i = 0; i < cur_nv; ++i) {
            SDVertex *cv = &even_pool[i];
            cv->regular  = verts[i]->regular;
            cv->boundary = verts[i]->boundary;
            cv->id       = new_nv;
            verts[i]->child = cv;
            new_verts[new_nv++] = cv;
        }

        /* Allocate 4 child faces per face */
        SDFace *face_pool = (SDFace *)sys_arena_alloc_zero(&arena, (usize)new_nf * sizeof(SDFace), 8);
        for (i32 i = 0; i < cur_nf; ++i) {
            for (i32 k = 0; k < 4; ++k) {
                SDFace *cf = &face_pool[i * 4 + k];
                faces[i]->children[k] = cf;
                new_faces[i * 4 + k] = cf;
            }
        }

        /* Update even vertex positions */
        for (i32 i = 0; i < cur_nv; ++i) {
            SDVertex *v = verts[i];
            i32 val = sd_vert_valence(v);
            if (val > ring_cap) {
                ring_cap = val * 2;
                ring_scratch = (Vec3f *)sys_realloc(ring_scratch, (usize)ring_cap * sizeof(Vec3f));
            }
            if (!v->boundary) {
                Float b = v->regular ? (PBRT_F(1.0) / PBRT_F(16.0)) : sd_beta(val);
                v->child->p = sd_weight_one_ring(v, b, ring_scratch, &ring_cap);
            } else {
                v->child->p = sd_weight_boundary(v, PBRT_F(1.0) / PBRT_F(8.0), ring_scratch);
            }
        }

        /* Compute new odd edge vertices */
        sd_map_init(&emap, (usize)cur_nf * 3u);
        for (i32 i = 0; i < cur_nf; ++i) {
            SDFace *face = faces[i];
            for (i32 k = 0; k < 3; ++k) {
                SDVertex *va = face->v[k];
                SDVertex *vb = face->v[SD_NEXT(k)];
                u64 key = sd_edge_key(va->id, vb->id);
                bool found = false;
                SDEdgeEntry *ent = sd_map_find_or_insert(&emap, key, &found);
                if (!found) {
                    SDVertex *ov = (SDVertex *)sys_arena_alloc_zero(&arena, sizeof(SDVertex), 8);
                    ov->id = new_nv;
                    ov->regular = true;
                    ov->boundary = (face->f[k] == nullptr);
                    ov->start_face = face->children[3];
                    if (ov->boundary) {
                        ov->p = v3_scale(v3_add(va->p, vb->p), PBRT_F(0.5));
                    } else {
                        Vec3f o0 = sd_face_other_vert(face, va, vb)->p;
                        Vec3f o1 = sd_face_other_vert(face->f[k], va, vb)->p;
                        ov->p = v3_add(v3_scale(v3_add(va->p, vb->p), PBRT_F(3.0) / PBRT_F(8.0)),
                                       v3_scale(v3_add(o0, o1), PBRT_F(1.0) / PBRT_F(8.0)));
                    }
                    ent->odd_v = ov;
                    new_verts[new_nv++] = ov;
                }
            }
        }

        /* Update even vertex start_face pointers */
        for (i32 i = 0; i < cur_nv; ++i) {
            SDVertex *v = verts[i];
            if (v->start_face) {
                i32 vn = sd_face_vnum(v->start_face, v);
                v->child->start_face = v->start_face->children[vn];
            }
        }

        /* Update face neighbor pointers */
        for (i32 i = 0; i < cur_nf; ++i) {
            SDFace *face = faces[i];
            for (i32 j = 0; j < 3; ++j) {
                face->children[3]->f[j] = face->children[SD_NEXT(j)];
                face->children[j]->f[SD_NEXT(j)] = face->children[3];

                SDFace *f2 = face->f[j];
                face->children[j]->f[j] = f2 ? f2->children[sd_face_vnum(f2, face->v[j])] : nullptr;
                f2 = face->f[SD_PREV(j)];
                face->children[j]->f[SD_PREV(j)] = f2 ? f2->children[sd_face_vnum(f2, face->v[j])] : nullptr;
            }
        }

        /* Update face vertex pointers */
        for (i32 i = 0; i < cur_nf; ++i) {
            SDFace *face = faces[i];
            for (i32 j = 0; j < 3; ++j) {
                face->children[j]->v[j] = face->v[j]->child;
                u64 key = sd_edge_key(face->v[j]->id, face->v[SD_NEXT(j)]->id);
                bool found = false;
                SDVertex *ov = sd_map_find_or_insert(&emap, key, &found)->odd_v;
                face->children[j]->v[SD_NEXT(j)] = ov;
                face->children[SD_NEXT(j)]->v[j] = ov;
                face->children[3]->v[j] = ov;
            }
        }
        sd_map_destroy(&emap);

        sys_free(verts);
        sys_free(faces);
        verts = new_verts;
        faces = new_faces;
        cur_nv = new_nv;
        cur_nf = new_nf;
    }

    /* Push vertices to limit surface */
    Vec3f *p_limit = (Vec3f *)sys_alloc((usize)cur_nv * sizeof(Vec3f));
    for (i32 i = 0; i < cur_nv; ++i) {
        i32 val = sd_vert_valence(verts[i]);
        if (val > ring_cap) {
            ring_cap = val * 2;
            ring_scratch = (Vec3f *)sys_realloc(ring_scratch, (usize)ring_cap * sizeof(Vec3f));
        }
        if (verts[i]->boundary)
            p_limit[i] = sd_weight_boundary(verts[i], PBRT_F(1.0) / PBRT_F(5.0), ring_scratch);
        else
            p_limit[i] = sd_weight_one_ring(verts[i], sd_loop_gamma(val), ring_scratch, &ring_cap);
    }
    for (i32 i = 0; i < cur_nv; ++i)
        verts[i]->p = p_limit[i];

    /* Compute exact limit surface tangents & vertex normals */
    Vec3f *ns = (Vec3f *)sys_alloc((usize)cur_nv * sizeof(Vec3f));
    for (i32 i = 0; i < cur_nv; ++i) {
        SDVertex *v = verts[i];
        i32 val = sd_vert_valence(v);
        if (val > ring_cap) {
            ring_cap = val * 2;
            ring_scratch = (Vec3f *)sys_realloc(ring_scratch, (usize)ring_cap * sizeof(Vec3f));
        }
        Vec3f S = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), T = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
        if (val >= 2) {
            sd_vert_one_ring(v, ring_scratch);
            if (!v->boundary) {
                for (i32 j = 0; j < val; ++j) {
                    Float sj, cj;
                    cf_sincos(PBRT_F(2.0) * PBRT_PI * (Float)j / (Float)val, &sj, &cj);
                    S = v3_add(S, v3_scale(ring_scratch[j], cj));
                    T = v3_add(T, v3_scale(ring_scratch[j], sj));
                }
            } else {
                S = v3_sub(ring_scratch[val - 1], ring_scratch[0]);
                if (val == 2) {
                    T = v3_sub(v3_add(ring_scratch[0], ring_scratch[1]), v3_scale(v->p, PBRT_F(2.0)));
                } else if (val == 3) {
                    T = v3_sub(ring_scratch[1], v->p);
                } else if (val == 4) {
                    T = v3_add(v3_add(v3_scale(ring_scratch[0], -PBRT_F(1.0)),
                                      v3_scale(ring_scratch[1], PBRT_F(2.0))),
                               v3_add(v3_scale(ring_scratch[2], PBRT_F(2.0)),
                                      v3_add(v3_scale(ring_scratch[3], -PBRT_F(1.0)),
                                             v3_scale(v->p, -PBRT_F(2.0)))));
                } else {
                    Float theta = PBRT_PI / (Float)(val - 1);
                    Float st, ct;
                    cf_sincos(theta, &st, &ct);
                    T = v3_scale(v3_add(ring_scratch[0], ring_scratch[val - 1]), st);
                    for (i32 k = 1; k < val - 1; ++k) {
                        Float wt = (PBRT_F(2.0) * ct - PBRT_F(2.0)) * cf_sin((Float)k * theta);
                        T = v3_add(T, v3_scale(ring_scratch[k], wt));
                    }
                    T = v3_neg(T);
                }
            }
        }
        /* oneRing winds clockwise around Cross(v1-v0, v2-v0), so Cross(T, S) aligns with face normals.
         * Normalize in object space before xf_normal without renormalizing after (matches v4). */
        Vec3f n = v3_cross(T, S);
        Float nlen2 = v3_len_sq(n);
        if (nlen2 > PBRT_F(0.0))
            n = v3_scale(n, PBRT_F(1.0) / cf_sqrt(nlen2));
        n = xf_normal(xf, n);
        if (reverse_orientation) n = v3_neg(n);
        ns[i] = n;
    }

    /* Emit final PbrtTriangleMesh in render space */
    for (i32 i = 0; i < cur_nv; ++i)
        p_limit[i] = xf_point(xf, p_limit[i]);

    i32 *out_idx = (i32 *)sys_alloc((usize)cur_nf * 3u * sizeof(i32));
    for (i32 i = 0; i < cur_nf; ++i) {
        out_idx[3 * i + 0] = faces[i]->v[0]->id;
        out_idx[3 * i + 1] = faces[i]->v[1]->id;
        out_idx[3 * i + 2] = faces[i]->v[2]->id;
    }

    out_mesh->p = p_limit;
    out_mesh->n = ns;
    out_mesh->s = nullptr;
    out_mesh->uv = nullptr;
    out_mesh->indices = out_idx;
    out_mesh->face_indices = nullptr;
    out_mesh->n_verts = cur_nv;
    out_mesh->n_tris = cur_nf;
    out_mesh->reverse_orientation = reverse_orientation;
    out_mesh->transform_swaps_handedness = xf->swaps_handedness;

    sys_free(ring_scratch);
    sys_free(verts);
    sys_free(faces);
    sys_arena_destroy(&arena);
    return true;
}
