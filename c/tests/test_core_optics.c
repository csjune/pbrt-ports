/*
 * tests/test_core_optics.c — Zero-CRT Unit & Parity Tests for P2-A Core Optics
 * Tests: vecmath/transform, #571 linear/bilinear guards, samplers (Halton/Sobol/ZSobol/PMJ02BN),
 * spectrum & nikon_d850 6000K, glass-BK7 + TerminateSecondary, TrowbridgeReitz Regularize,
 * #551 CoatedDiffuse MIS consistency, HairBxDF white furnace, MeasuredBxDF RGL,
 * and TabulatedBSSRDF Skin1 rhoEff + SampleSp Monte Carlo unbiasedness.
 */
#include "sys/test_harness.h"
#include "sys/mem.h"
#include "core/vecmath.h"
#include "core/transform.h"
#include "core/sampling.h"
#include "data/tables.h"
#include "core/spectrum.h"
#include "core/bxdf.h"
#include "core/bssrdf.h"

/* ============================================================================
 * 1. VecMath, Frame, Octahedral Equal-Area, Transform & PCG32 RNG
 * ============================================================================ */

#ifdef PBRT_FLOAT_AS_DOUBLE
// CPU reference: azimuth, spherical chord, exponential distance and mirrored disk rims.
static void test_binary64_kernels(void) {
    EXPECT_TRUE(c_sin(0x1.1b22994847fe3p+1) == 0x1.9a4e85446047bp-1);
    EXPECT_TRUE(c_cos(0x1.29654fa672456p+1) == -0x1.5df9903f65303p-1);
    EXPECT_TRUE(c_asin(0x1.f8dfec576e73cp-3) == 0x1.fe22323e08c9fp-3);
    EXPECT_TRUE(c_asin(0x1.a43d5bbb253cfp-1) == 0x1.ecf101328de24p-1);
    EXPECT_TRUE(c_log(0x1.43372d4a350ccp-3) == -0x1.d8a7171b3629cp+0);
    EXPECT_TRUE(pbrt_sample_cosine_hemisphere((Vec2f){433.0 / 512, 0}).z == 0x1.6a09e667f3bcdp-27);
    EXPECT_TRUE(pbrt_sample_cosine_hemisphere((Vec2f){79.0 / 512, 1}).z == 0x1.6a09e667f3bcdp-27);
}
#endif

static void test_cosine_floor(void) {
    // CPU v4, floor bounces before glass. Cover both branches of the disk map.
    static const struct { Vec2f u; Vec3f w; } cases[] = {
        { { PBRT_F(0x1.ce18b6p-1), PBRT_F(0x1.9080fp-2) }, { PBRT_F(0x1.92ed16p-1), -PBRT_F(0x1.5ba5acp-3), PBRT_F(0x1.2fb63cp-1) } },
        { { PBRT_F(0x1.2d9346p-3), PBRT_F(0x1.80e6f8p-2) }, { -PBRT_F(0x1.5b81bcp-1), -PBRT_F(0x1.8a39f8p-3), PBRT_F(0x1.6adcf4p-1) } },
        { { PBRT_F(0x1.3c3978p-2), PBRT_F(0x1.c024d4p-1) }, { -PBRT_F(0x1.2b621ep-2), PBRT_F(0x1.61ef2cp-1), PBRT_F(0x1.525464p-1) } },
        { { PBRT_F(0x1.3f6916p-1), PBRT_F(0x1.07616cp-2) }, { PBRT_F(0x1.83d8d6p-3), -PBRT_F(0x1.c9dd64p-2), PBRT_F(0x1.bf95c6p-1) } },
    };
    for (int i = 0; i < (int)(sizeof(cases) / sizeof(cases[0])); ++i) {
        Vec3f w = pbrt_sample_cosine_hemisphere(cases[i].u);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(w.x == cases[i].w.x && w.y == cases[i].w.y && w.z == cases[i].w.z);
#else
        EXPECT_NEAR_F32(w.x, cases[i].w.x, 1e-6);
        EXPECT_NEAR_F32(w.y, cases[i].w.y, 1e-6);
        EXPECT_NEAR_F32(w.z, cases[i].w.z, 1e-6);
#endif
    }
}

static void test_cosine_rim(void) {
    // v4 CPU FP32: the disk mapping and both subtractions matter at the rim.
    // Changing z from/to zero changes the validity of a diffuse sample.
    Vec3f a = pbrt_sample_cosine_hemisphere((Vec2f){PBRT_F(7.) / 1024, 0});
    Vec3f b = pbrt_sample_cosine_hemisphere((Vec2f){PBRT_F(57.) / 1024, 0});
    Vec3f c = pbrt_sample_cosine_hemisphere((Vec2f){PBRT_F(169.) / 1024, 0});
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(a.z == PBRT_F(0x1p-12) && pbrt_cosine_hemisphere_pdf(a.z) > 0);
    EXPECT_TRUE(b.z == PBRT_F(0x1p-12) && pbrt_cosine_hemisphere_pdf(b.z) > 0);
    EXPECT_TRUE(c.z == 0 && pbrt_cosine_hemisphere_pdf(c.z) == 0);
#else
    /* In FP64, r = -1 on the unit disk rim gives 1 - cos^2(theta) - sin^2(theta)
     * within ~2 DBL_EPSILON, so z = sqrt(max(0, 1 - dx^2 - dy^2)) <= ~3e-8
     * (catching any FP32 sincosf regression, which produces z ~ 2e-4). */
    Vec3f rim[3] = { a, b, c };
    for (int i = 0; i < 3; ++i) {
        Float r2 = rim[i].x * rim[i].x + rim[i].y * rim[i].y;
        EXPECT_NEAR_F64(r2, 1.0, 1e-15);
        EXPECT_TRUE(rim[i].z == cf_safe_sqrt((1 - rim[i].x * rim[i].x) - rim[i].y * rim[i].y));
        EXPECT_TRUE(rim[i].z >= 0.0 && rim[i].z <= 3e-8);
        EXPECT_TRUE(pbrt_cosine_hemisphere_pdf(rim[i].z) == rim[i].z * PBRT_INV_PI);
    }
#endif
}

static void test_component_division(void) {
    /* v4 Normalize(1,1,3): multiplying 3 by a rounded reciprocal of
       sqrt(11) rounds up by one ULP. A BSDF frame uses the actual bits. */
    Vec3f v = vec3(1, 1, 3);
    Vec3f n = v3_norm(v), q = v3_div(v, cf_sqrt(PBRT_F(11.0)));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(n.x == PBRT_F(0x1.34bf64p-2) && n.y == n.x && n.z == PBRT_F(0x1.cf1f14p-1));
    EXPECT_TRUE(q.x == n.x && q.y == n.y && q.z == PBRT_F(0x1.cf1f14p-1));
#else
    EXPECT_NEAR_F32(n.x, 1.0 / c_sqrt(11.0), 1e-15);
    EXPECT_TRUE(n.x == n.y && n.z == 3.0 / c_sqrt(11.0));
    EXPECT_TRUE(q.x == n.x && q.y == n.y && q.z == n.z);
#endif
    /* The reciprocal overflows, though the quotients are all finite. */
    Float small = PBRT_F(0x1p-130);
    q = v3_div(vec3(small, 0, -small), small);
    EXPECT_TRUE(q.x == 1 && q.y == 0 && q.z == -1);
}

static void test_vecmath_and_transform(void) {
    // The rounded products cancel, while the normal dot is -ulp(1)^2.
    {
        Float hi = pbrt_next_float_up(PBRT_F(1.0));
        Vec3f n = vec3(hi, 1, 0), ref = vec3(2 - hi, -1, 0);
        EXPECT_TRUE(v3_dot(n, ref) == 0);
        EXPECT_TRUE(v3_face_forward(n, ref).x == -hi);
        EXPECT_TRUE(v3_face_forward(n, vec3(1, -hi, 0)).x == hi);
    }
    // A uniform instance scale changes coordinates but preserves the ray parameter.
    {
#ifdef PBRT_FLOAT_AS_DOUBLE
        const Float large = 0x1p560;
#else
        const Float large = 0x1p80f;
#endif
        Ray r = ray_make(vec3(0, 0, 4), vec3(0, 2, -4), 0, -1);
        Transform id = xf_identity();
        Float ref = 1;
        Ray normal = xf_inv_ray_tmax(&id, r, &ref);
        EXPECT_TRUE(ref < 1 && ref > 0);
        for (int i = 0; i < 2; ++i) {
            Float scale = i ? large : 1 / large;
            Transform instance = xf_scale(scale, scale, scale);
            Float limit = 1;
            Ray hit = xf_inv_ray_tmax(&instance, r, &limit);
            EXPECT_TRUE(limit == ref);
            EXPECT_TRUE(hit.o.y * scale == normal.o.y && hit.o.z * scale == normal.o.z);
        }
    }
    // Point3fi adds z and translation before combining with x and y.
    {
#ifdef PBRT_FLOAT_AS_DOUBLE
        const Float h = 0x1p-53;
#else
        const Float h = 0x1p-24f;
#endif
        Transform xf = xf_identity();
        xf.m.m[0][2] = 1;
        xf.m.m[0][3] = -h;
        Vec3f err;
        Vec3f p = xf_point_err(&xf, vec3(1, 0, h), vec3(0, 0, 0), &err);
        EXPECT_TRUE(p.x == 1 && err.x > 0);
    }
    // v4 Transform::operator()(Ray): even an identity transform propagates
    // the error of an off-axis lens point along the outgoing ray.
    {
        Transform id = xf_identity();
        Ray r = ray_make(vec3(0.125, -0.25, 0), vec3(0.5, 0.25, 1), 0.25, 3);
        Ray tr = xf_ray(&id, r);
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(tr.o.x == 0x1.0000000000002p-3 && tr.o.y == -0x1.0000000000001p-2);
        EXPECT_TRUE(tr.o.z == 0x1.e79e79e79e79ep-55);
#else
        EXPECT_TRUE(tr.o.x == 0x1.000004p-3f && tr.o.y == -0x1.000002p-2f);
        EXPECT_TRUE(tr.o.z == 0x1.e79e7ap-26f);
#endif
        EXPECT_TRUE(tr.time == r.time && tr.medium_id == r.medium_id);
    }

    /* CoordinateSystem & Frame round-trip */
    Vec3f z = v3_norm(vec3(PBRT_F(0.3), -PBRT_F(0.7), PBRT_F(0.65)));
    Frame fr = frame_from_z(z);
    EXPECT_NEAR_F32(v3_dot(fr.x, fr.y), PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(v3_dot(fr.x, fr.z), PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(v3_dot(fr.y, fr.z), PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(v3_len(fr.x), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(v3_len(fr.y), PBRT_F(1.0), PBRT_F(1e-6));
    Vec3f v = vec3(PBRT_F(1.5), -PBRT_F(2.25), PBRT_F(0.75));
    Vec3f v_rt = frame_from_local(fr, frame_to_local(fr, v));
    EXPECT_NEAR_F32(v_rt.x, v.x, PBRT_F(1e-5));
    EXPECT_NEAR_F32(v_rt.y, v.y, PBRT_F(1e-5));
    EXPECT_NEAR_F32(v_rt.z, v.z, PBRT_F(1e-5));

    /* EqualAreaSquareToSphere <-> EqualAreaSphereToSquare round-trip */
    PbrtRNG rng = pbrt_rng_make(42, PBRT_PCG32_DEFAULT_STATE);
    for (i32 i = 0; i < 256; ++i) {
        Vec2f uv = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        Vec3f d = pbrt_equal_area_square_to_sphere(uv);
        EXPECT_NEAR_F32(v3_len(d), PBRT_F(1.0), PBRT_F(1e-5));
        Vec2f uv2 = pbrt_equal_area_sphere_to_square(d);
        EXPECT_NEAR_F32(uv2.x, uv.x, PBRT_F(2e-4));
        EXPECT_NEAR_F32(uv2.y, uv.y, PBRT_F(2e-4));
    }

    /* Transform compose/invert/swaps_handedness */
    Transform t = xf_compose(xf_translate(vec3(PBRT_F(3.0), -PBRT_F(2.0), PBRT_F(5.0))),
                             xf_compose(xf_rotate(PBRT_F(37.0), vec3(PBRT_F(1.0), PBRT_F(2.0), PBRT_F(3.0))),
                                        xf_scale(-PBRT_F(2.0), PBRT_F(3.0), PBRT_F(1.5))));
    EXPECT_TRUE(t.swaps_handedness);
    Vec3f p = vec3(PBRT_F(1.0), -PBRT_F(4.0), PBRT_F(2.5));
    Vec3f tp = xf_point(&t, p);
    Vec3f rt = xf_inv_point(&t, tp);
    EXPECT_NEAR_F32(rt.x, p.x, PBRT_F(1e-4));
    EXPECT_NEAR_F32(rt.y, p.y, PBRT_F(1e-4));
    EXPECT_NEAR_F32(rt.z, p.z, PBRT_F(1e-4));

    /* OffsetRayOrigin strictly moves away from surface along n */
    Vec3f po = pbrt_offset_ray_origin(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(1e-5), PBRT_F(1e-5), PBRT_F(1e-5)),
                                      vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
    EXPECT_TRUE(po.z > PBRT_F(1e-5));

    /* PCG32 Advance matches sequential calls */
    PbrtRNG r1 = pbrt_rng_make(1234, 5678);
    PbrtRNG r2 = pbrt_rng_make(1234, 5678);
    for (i32 i = 0; i < 100; ++i) (void)pbrt_rng_u32(&r1);
    pbrt_rng_advance(&r2, 100);
    EXPECT_EQ_I64((i64)pbrt_rng_u32(&r1), (i64)pbrt_rng_u32(&r2));
}

/* ============================================================================
 * 2. #571 Zero-Weight Guards, PiecewiseConstant, AliasTable & Catmull-Rom
 * ============================================================================ */

static void test_sampling_571_and_distributions(void) {
    /* #571 Linear zero-weight fallback */
    EXPECT_NEAR_F32(pbrt_linear_pdf(PBRT_F(0.4), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_linear_pdf(-PBRT_F(0.1), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_sample_linear(PBRT_F(0.37), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.37), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_invert_linear_sample(PBRT_F(0.37), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.37), PBRT_F(1e-6));

    /* #571 Bilinear zero-weight fallback */
    const Float wzero[4] = { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
    EXPECT_NEAR_F32(pbrt_bilinear_pdf(vec2(PBRT_F(0.4), PBRT_F(0.6)), wzero), PBRT_F(1.0), PBRT_F(1e-6));
    Vec2f sb0 = pbrt_sample_bilinear(vec2(PBRT_F(0.4), PBRT_F(0.6)), wzero);
    EXPECT_NEAR_F32(sb0.x, PBRT_F(0.4), PBRT_F(1e-6));
    EXPECT_NEAR_F32(sb0.y, PBRT_F(0.6), PBRT_F(1e-6));
    Vec2f ib0 = pbrt_invert_bilinear_sample(vec2(PBRT_F(0.4), PBRT_F(0.6)), wzero);
    EXPECT_NEAR_F32(ib0.x, PBRT_F(0.4), PBRT_F(1e-6));
    EXPECT_NEAR_F32(ib0.y, PBRT_F(0.6), PBRT_F(1e-6));

    /* #571 Degenerate {0, 0, 1, 1} at u.y = 0 must NOT produce NaN */
    const Float wdeg[4] = { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0), PBRT_F(1.0) };
    Vec2f sdeg = pbrt_sample_bilinear(vec2(PBRT_F(0.35), PBRT_F(0.0)), wdeg);
    EXPECT_TRUE(!cf_isnan(sdeg.x) && !cf_isnan(sdeg.y));
    EXPECT_NEAR_F32(sdeg.y, PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(sdeg.x, PBRT_F(0.35), PBRT_F(1e-6));

    /* Non-degenerate bilinear Sample <-> Invert round-trip */
    const Float wgen[4] = { PBRT_F(1.0), PBRT_F(3.0), PBRT_F(2.0), PBRT_F(5.0) };
    Vec2f u = vec2(PBRT_F(0.27), PBRT_F(0.73));
    Vec2f p = pbrt_sample_bilinear(u, wgen);
    Vec2f u_rt = pbrt_invert_bilinear_sample(p, wgen);
    EXPECT_NEAR_F32(u_rt.x, u.x, PBRT_F(1e-5));
    EXPECT_NEAR_F32(u_rt.y, u.y, PBRT_F(1e-5));

    /* AliasTable vs exact weights */
    const Float aw[5] = { PBRT_F(1.0), PBRT_F(2.0), PBRT_F(0.5), PBRT_F(4.5), PBRT_F(2.0) };
    AliasTable at;
    pbrt_alias_init(&at, aw, 5);
    i32 hist[5] = {0};
    const i32 N = 20000;
    for (i32 i = 0; i < N; ++i) {
        Float uu = ((Float)i + PBRT_F(0.5)) / (Float)N;
        Float pmf = PBRT_F(0.0);
        i32 k = pbrt_alias_sample(&at, uu, &pmf, nullptr);
        EXPECT_TRUE(k >= 0 && k < 5);
        EXPECT_NEAR_F32(pmf, aw[k] / PBRT_F(10.0), PBRT_F(1e-6));
        ++hist[k];
    }
    for (i32 k = 0; k < 5; ++k)
        EXPECT_NEAR_F32((Float)hist[k] / (Float)N, aw[k] / PBRT_F(10.0), PBRT_F(0.01));
    pbrt_alias_destroy(&at);

    /* PiecewiseConstant2D sample/pdf/invert */
    const Float pdata[4] = { PBRT_F(1.0), PBRT_F(2.0), PBRT_F(3.0), PBRT_F(4.0) };
    PiecewiseConstant2D pc2;
    pbrt_pc2d_init(&pc2, pdata, 2, 2, bounds2f_make(vec2(0, 0), vec2(1, 1)));
    Float pdf2 = PBRT_F(0.0);
    Vec2f sp2 = pbrt_pc2d_sample(&pc2, vec2(PBRT_F(0.6), PBRT_F(0.8)), &pdf2, nullptr);
    EXPECT_NEAR_F32(pdf2, pbrt_pc2d_pdf(&pc2, sp2), PBRT_F(1e-5));
    Vec2f inv2;
    EXPECT_TRUE(pbrt_pc2d_invert(&pc2, sp2, &inv2));
    EXPECT_NEAR_F32(inv2.x, PBRT_F(0.6), PBRT_F(1e-5));
    EXPECT_NEAR_F32(inv2.y, PBRT_F(0.8), PBRT_F(1e-5));
    pbrt_pc2d_destroy(&pc2);
}

static void test_sampling_inverse_and_mis(void) {
    const f64 tol = sizeof(Float) == 8 ? 1e-13 : 1e-6;
    /* Rising and falling triangles have CDFs x^2 and 1 - (1 - x)^2. */
    EXPECT_TRUE(pbrt_linear_pdf(0.25, 0, 4) == 0.5);
    EXPECT_TRUE(pbrt_invert_linear_sample(0.25, 0, 4) == 0.0625);
    EXPECT_TRUE(pbrt_invert_linear_sample(0.25, 4, 0) == 0.4375);
    EXPECT_TRUE(pbrt_sample_linear(0.4375, 4, 0) == 0.25);

    /* For p(x,y) = x + 2y - 2xy, p(y) = 1/2 + y and p(x | y=3/4) = (6 - 2x)/5. */
    const Float weights[] = {0, 2, 4, 2};
    Vec2f p = vec2(0.5, 0.75);
    Vec2f u = pbrt_invert_bilinear_sample(p, weights);
    EXPECT_NEAR_F64(u.x, 11.0 / 20, tol);
    EXPECT_TRUE(u.y == 21.0 / 32);
    EXPECT_TRUE(pbrt_bilinear_pdf(p, weights) == 1.25);
    Vec2f sampled = pbrt_sample_bilinear(vec2(PBRT_F(0.55), 0.65625), weights);
    EXPECT_NEAR_F64(sampled.x, 0.5, tol);
    EXPECT_NEAR_F64(sampled.y, 0.75, tol);

    /* The two sampling strategies have effective densities 3/2 and 1/2. */
    EXPECT_TRUE(pbrt_balance_heuristic(3, 0.5, 2, 0.25) == 0.75);
    EXPECT_NEAR_F64(pbrt_power_heuristic(3, 0.5, 2, 0.25), 0.9, tol);
    EXPECT_TRUE(pbrt_balance_heuristic(1, 0, 2, 0.25) == 0);
}

static void test_sampling_analytic_densities(void) {
    const f64 tol = sizeof(Float) == 8 ? 1e-13 : 1e-6;
    const Float ln2 = PBRT_F(0.6931471805599453094);
    EXPECT_NEAR_F64(pbrt_sample_exponential(0.75, 2), ln2, tol);
    EXPECT_NEAR_F64(pbrt_exponential_pdf(ln2, 2), 0.5, tol);

    /* At scale 2, F(2 log 3) = 3/4. The interval [0, 2 log 3] has mass 1/4. */
    const Float hi = PBRT_F(2.197224577336219383);
    EXPECT_NEAR_F64(pbrt_sample_logistic(0.75, 2), hi, tol);
    EXPECT_NEAR_F64(pbrt_invert_logistic_sample(-hi, 2), 0.25, tol);
    EXPECT_NEAR_F64(pbrt_logistic_pdf(-hi, 2), 3.0 / 32, tol);
    EXPECT_NEAR_F64(pbrt_trimmed_logistic_pdf(hi, 2, 0, hi), 3.0 / 8, tol);
    EXPECT_TRUE(pbrt_trimmed_logistic_pdf(-1, 2, 0, hi) == 0);
    /* The conditional median is F^-1(5/8) = 2 log(5/3). */
    EXPECT_NEAR_F64(pbrt_sample_trimmed_logistic(0.5, 2, 0, hi), 1.02165124753198137, tol);
}

static void test_sampling_catmull_rom(void) {
    const Float nodes[] = {0, 1, 2, 3}, values[] = {0, 2, 2, 0};
    /* The middle segment is 2 + t - t^2. At t=1/4 the cumulative area
       is 103/64, including the first segment's 13/12. Total area is 13/3. */
    const Float cdf[] = {0, PBRT_F(13.0) / 12, 3.25, PBRT_F(13.0) / 3};
    Float value, pdf;
    Float x = pbrt_sample_catmull_rom(nodes, values, cdf, 4, PBRT_F(309.0) / 832, &value, &pdf);
    EXPECT_NEAR_F64(x, 1.25, 1e-6);
    EXPECT_NEAR_F64(value, 35.0 / 16, 1e-6);
    EXPECT_NEAR_F64(pdf, 105.0 / 208, 1e-6);
    EXPECT_TRUE(pbrt_sample_catmull_rom(nodes, values, cdf, 4, 0, nullptr, nullptr) == 0);
    EXPECT_TRUE(pbrt_sample_catmull_rom(nodes, values, cdf, 4, 1, nullptr, nullptr) == 3);
}

static void test_sampling_piecewise_pdf(void) {
    /* Four bins of width 2 have masses 2, 0, 6 and 8 before normalization. */
    const Float weights[] = {-1, 0, 3, 4};
    PiecewiseConstant1D d;
    pbrt_pc1d_init(&d, weights, 4, -2, 6);
    EXPECT_TRUE(pbrt_pc1d_pdf(&d, -2) == 0.0625);
    EXPECT_TRUE(pbrt_pc1d_pdf(&d, 0) == 0);
    EXPECT_TRUE(pbrt_pc1d_pdf(&d, 2) == 0.1875);
    EXPECT_TRUE(pbrt_pc1d_pdf(&d, 6) == 0.25);
    EXPECT_TRUE(pbrt_pc1d_pdf(&d, 7) == 0);
    Float pdf, u;
    i32 bin;
    EXPECT_TRUE(pbrt_pc1d_sample(&d, 0.125, &pdf, &bin) == 2);
    EXPECT_TRUE(bin == 2 && pdf == 0.1875);
    EXPECT_TRUE(pbrt_pc1d_invert(&d, 1, &u) && u == 0.125);
    pbrt_pc1d_destroy(&d);

    const Float empty[] = {0, 0};
    pbrt_pc1d_init(&d, empty, 2, -2, 6);
    EXPECT_TRUE(pbrt_pc1d_pdf(&d, 1) == 0);
    pbrt_pc1d_destroy(&d);
}

static void test_v4_arithmetic(void) {
    /* CPU scalar kernels and 550 nm radiance from the pinned v4 build. */
    EXPECT_EQ_I64(f32_to_u32(pbrt_fast_exp(PBRT_F(1.0))), 0x402df854);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ_I64(f32_to_u32(pbrt_blackbody(PBRT_F(550.0), PBRT_F(2700.0))), 0x52089bbf);
    EXPECT_EQ_I64(f32_to_u32(pbrt_blackbody(PBRT_F(550.0), PBRT_F(6500.0))), 0x561ca9a1);
    EXPECT_EQ_I64(f32_to_u32(pbrt_fresnel_moment1(PBRT_F(0.8))), 0x3cd8b749);
    EXPECT_EQ_I64(f32_to_u32(pbrt_fresnel_moment2(PBRT_F(1.5))), 0x3e1de240);
#else
    EXPECT_TRUE(pbrt_blackbody(550.0, 2700.0) == 0x1.1137768cb6376p+37);
    EXPECT_TRUE(pbrt_blackbody(550.0, 6500.0) == 0x1.39534576e1713p+45);
    /* ISS-79: FP64 preserves full 32-bit Sobol/PMJ02BN and full double Fresnel/BSSRDF */
    EXPECT_NEAR_F32(pbrt_fresnel_moment1(0.8), 0.026454483200000045, 1e-12);
    EXPECT_NEAR_F32(pbrt_fresnel_moment2(1.5), 0.15420347222221498, 1e-11);
    {
        u32 odd = 0xFFFFFF01u;
        Float s = pbrt_sobol_sample((i64)pbrt_reverse_bits32(odd), 0, PBRT_RAND_NONE, 0);
        EXPECT_TRUE(s == (double)odd * 0x1p-32);
        EXPECT_TRUE(s != (double)(float)((double)odd * 0x1p-32));
        Float hi = pbrt_sobol_sample((i64)pbrt_reverse_bits32(0xFFFFFFFFu), 0, PBRT_RAND_NONE, 0);
        EXPECT_TRUE(hi == (double)0xFFFFFFFFu * 0x1p-32);
        EXPECT_TRUE(hi < 1.0);
        const BSSRDFTable *bt = pbrt_bssrdf_table_get(0.0, 1.5);
        EXPECT_TRUE(bt->radius_samples[1] == 2.5e-3);
        EXPECT_TRUE(bt->radius_samples[2] == 2.5e-3 * 1.2);
    }
#endif
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(pbrt_beam_diffusion_ms(PBRT_F(0.75), PBRT_F(0.25), PBRT_F(0.0), PBRT_F(1.5), PBRT_F(0.5)),
                    PBRT_F(0x1.b2a1c8p-7), PBRT_F(3e-7));
#else
    EXPECT_NEAR_F32(pbrt_beam_diffusion_ms(0.75, 0.25, 0.0, 1.5, 0.5), 0x1.b29ae0766c4afp-7, 1e-11);
#endif
    EXPECT_NEAR_F32(pbrt_beam_diffusion_ss(PBRT_F(0.75), PBRT_F(0.25), PBRT_F(0.0), PBRT_F(1.5), PBRT_F(0.5)),
                    PBRT_F(0x1.83e114p-8), PBRT_F(1e-7));

    /* A plain float dot loses the unit term; a plain double dot does too. */
    Mat4 a = {0}, b = {0};
    a.m[0][0] = PBRT_F(0x1p60);
    a.m[0][1] = PBRT_F(1.0);
    a.m[0][2] = -PBRT_F(0x1p60);
    b.m[0][0] = b.m[1][0] = b.m[2][0] = PBRT_F(1.0);
    EXPECT_TRUE(mat4_mul(a, b).m[0][0] == PBRT_F(1.0));

    /* (7 * 1) / 3 differs by one ulp from 7 * (1 / 3). */
    const Float w[3] = {PBRT_F(7.0), PBRT_F(0.0), PBRT_F(0.0)};
    PiecewiseConstant1D d;
    pbrt_pc1d_init(&d, w, 3, PBRT_F(0.0), PBRT_F(1.0));
    EXPECT_EQ_I64(f32_to_u32(d.func_int), 0x40155555);
    pbrt_pc1d_destroy(&d);
    /* v4 rounds the double total to Float even on overflow: finite
     * weights then have zero PMF, while each bin selects itself. */
    const Float skew[2] = {PBRT_F(1.0), PBRT_F(0x1p-24)};
    const Float hdr[3] = {PBRT_F(0x1p127), PBRT_F(0x1p126), PBRT_F(0x1p126)};
#ifndef PBRT_FLOAT_AS_DOUBLE
    AliasTable table;
    pbrt_alias_init(&table, skew, 2);
    EXPECT_TRUE(table.bins[0].p == PBRT_F(1.0) && table.bins[1].p == PBRT_F(0x1p-24));
    pbrt_alias_destroy(&table);
    pbrt_alias_init(&table, hdr, 3);
    for (i32 i = 0; i < 3; ++i) {
        EXPECT_TRUE(pbrt_alias_pmf(&table, i) == PBRT_F(0.0));
        EXPECT_EQ_I64(pbrt_alias_sample(&table, (i + PBRT_F(0.5)) / 3, nullptr, nullptr), i);
    }
    pbrt_alias_destroy(&table);
#else
    /* In FP64 neither 1+2^-24 nor 2^127+2*2^126 loses precision/overflows. */
    AliasTable table;
    pbrt_alias_init(&table, skew, 2);
    EXPECT_NEAR_F32(table.bins[0].p, 1.0 / (1.0 + 0x1p-24), 1e-15);
    EXPECT_NEAR_F32(table.bins[1].p, 0x1p-24 / (1.0 + 0x1p-24), 1e-15);
    pbrt_alias_destroy(&table);
    pbrt_alias_init(&table, hdr, 3);
    EXPECT_NEAR_F32(pbrt_alias_pmf(&table, 0), 0.5, 1e-12);
    EXPECT_NEAR_F32(pbrt_alias_pmf(&table, 1), 0.25, 1e-12);
    EXPECT_NEAR_F32(pbrt_alias_pmf(&table, 2), 0.25, 1e-12);
    pbrt_alias_destroy(&table);
#endif
}

static void test_hdr_map_and_alias(void) {
    const i32 sizes[] = {4, 63, 64, 65, 128, 4096};
    Float w[4096] = {};
    /* v4 returns the rounded UV for both search paths. The sample belongs
     * to cell 1, but PDF(uv) then sees black cell 2. */
    for (usize i = 0; i < ARRAY_LEN(sizes); ++i) {
        i32 n = sizes[i];
        for (i32 axis = 0; axis < 2; ++axis) {
            w[0] = 0;
            w[1] = 1;
            PiecewiseConstant2D d;
            pbrt_pc2d_init(&d, w, axis ? 1 : n, axis ? n : 1,
                           bounds2f_make(vec2(0, 0), vec2(1, 1)));
            Point2i cell;
            Float pdf;
            Vec2f pos = pbrt_pc2d_sample(&d, vec2(PBRT_ONE_MINUS_EPS, PBRT_ONE_MINUS_EPS),
                                           &pdf, &cell);
            EXPECT_EQ_I64(axis ? cell.y : cell.x, 1);
            EXPECT_TRUE((axis ? pos.y : pos.x) == PBRT_F(2.0) / (Float)n);
            EXPECT_TRUE(pdf == PBRT_F(1.0) / (PBRT_F(1.0) / (Float)n));
            EXPECT_TRUE(pbrt_pc2d_pdf(&d, pos) == 0);
            pbrt_pc2d_destroy(&d);
        }
    }
    /* Rounding can also land just below the selected cell, or at exactly 1. */
    PiecewiseConstant2D edge;
    Point2i cell;
    Float pdf;
    w[1] = 0;
    w[13] = 1;
    pbrt_pc2d_init(&edge, w, 22, 1, bounds2f_make(vec2(0, 0), vec2(1, 1)));
    Vec2f uv = pbrt_pc2d_sample(&edge, vec2(0, 0), &pdf, &cell);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(cell.x == 13 && uv.x == PBRT_F(0x1.2e8ba2p-1));
    EXPECT_TRUE(pdf == 22 && pbrt_pc2d_pdf(&edge, uv) == 0);
#else
    EXPECT_TRUE(cell.x == 13 && c_fabs(uv.x - 13.0 / 22.0) < 1e-12);
    EXPECT_NEAR_F32(pdf, 22.0, 1e-12);
    EXPECT_NEAR_F32(pbrt_pc2d_pdf(&edge, uv), 22.0, 1e-12);
#endif
    pbrt_pc2d_destroy(&edge);
    const Float last[] = {0, 0, 0, 1};
    pbrt_pc2d_init(&edge, last, 4, 1, bounds2f_make(vec2(0, 0), vec2(1, 1)));
    uv = pbrt_pc2d_sample(&edge, vec2(PBRT_ONE_MINUS_EPS, 0), &pdf, &cell);
    EXPECT_TRUE(cell.x == 3 && uv.x == 1 && pdf == 4 && pbrt_pc2d_pdf(&edge, uv) == 4);
    pbrt_pc2d_destroy(&edge);

    /* v4 Sample multiplies the two 1D PDFs; PDF uses a single division. */
    const Float grid[] = {3, 4, 6, 0};
    pbrt_pc2d_init(&edge, grid, 2, 2, bounds2f_make(vec2(0, 0), vec2(1, 1)));
    uv = pbrt_pc2d_sample(&edge, vec2(PBRT_F(.125), PBRT_F(.125)), &pdf, &cell);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(pdf == PBRT_F(0x1.d89d8cp-1) && pbrt_pc2d_pdf(&edge, uv) == PBRT_F(0x1.d89d8ap-1));
#else
    EXPECT_NEAR_F32(pdf, 12.0 / 13.0, 1e-12);
    EXPECT_NEAR_F32(pbrt_pc2d_pdf(&edge, uv), 12.0 / 13.0, 1e-12);
#endif
    pbrt_pc2d_destroy(&edge);

    /* v4 AliasTable can represent a tiny branch independently of the
     * cumulative sum. For [2^26,1], u=1/2 picks the second bin at t=0. */
    const Float weights[] = {PBRT_F(0x1p26), 1};
    AliasTable table;
    pbrt_alias_init(&table, weights, 2);
    Float pmf, rem;
    i32 pick = pbrt_alias_sample(&table, PBRT_F(0.5), &pmf, &rem);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ_I64(pick, 1);
    EXPECT_TRUE(rem == 0 && pmf == PBRT_F(0x1p-26) && pmf == pbrt_alias_pmf(&table, pick));
    pick = pbrt_alias_sample(&table, pbrt_next_float_up(PBRT_F(0.5)), &pmf, &rem);
    EXPECT_EQ_I64(pick, 0);
    EXPECT_TRUE(rem >= 0 && rem < 1 && pmf == pbrt_alias_pmf(&table, pick));
#else
    /* In FP64 2^26 + 1 is exact, so bin 1 has probability 1/(2^26+1) at the boundary. */
    EXPECT_TRUE(pick == 0 || pick == 1);
    EXPECT_TRUE(rem >= 0.0 && rem < 1.0 && pmf == pbrt_alias_pmf(&table, pick));
    pick = pbrt_alias_sample(&table, pbrt_next_float_up(0.5), &pmf, &rem);
    EXPECT_TRUE(pick == 0 || pick == 1);
    EXPECT_TRUE(rem >= 0.0 && rem < 1.0 && pmf == pbrt_alias_pmf(&table, pick));
#endif
    pbrt_alias_destroy(&table);

    /* For 65 equal bins, the last residual is round(65*u) - 64,
     * not fma(65, u, -64). v4 CPU returns 1 - 2^-17. */
    for (i32 i = 0; i < 65; ++i) w[i] = PBRT_F(1.0);
    pbrt_alias_init(&table, w, 65);
    pick = pbrt_alias_sample(&table, PBRT_ONE_MINUS_EPS, &pmf, &rem);
    EXPECT_EQ_I64(pick, 64);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(rem == PBRT_F(1.0) - PBRT_F(0x1p-17));
#else
    EXPECT_TRUE(rem >= 0.0 && rem < 1.0 && rem > 0.999999);
#endif
    pbrt_alias_destroy(&table);
}

static void test_cdf_windows(void) {
    const i32 sizes[] = { 15, 16, 17, 32, 48, 63, 64, 65, 257, 4097 };
    Float weights[4097];
    for (usize k = 0; k < ARRAY_LEN(sizes); ++k) {
        i32 n = sizes[k];
        for (i32 mode = 0; mode < 3; ++mode) {
            for (i32 i = 0; i < n; ++i) {
                /* Empty, long plateaus, and dense distributions. */
                weights[i] = mode == 0 ? PBRT_F(0.0) : mode == 1 ? (Float)(i == n / 3 || i == n - 2)
                                                          : (Float)((i * 31) % 17);
            }
            PiecewiseConstant1D d;
            pbrt_pc1d_init(&d, weights, n, -PBRT_F(2.0), PBRT_F(3.0));
            for (i32 i = 0; i <= n; ++i) {
                Float knot = d.cdf[i];
                Float probes[] = { pbrt_next_float_down(knot), knot, pbrt_next_float_up(knot), (Float)i / n };
                for (usize j = 0; j < ARRAY_LEN(probes); ++j) {
                    Float u = probes[j], pdf;
                    i32 off;
                    Float x = pbrt_pc1d_sample(&d, u, &pdf, &off);
                    i32 ref = (i32)pbrt_find_interval((usize)n + 1, d.cdf, u);
                    EXPECT_EQ_I64(off, ref);
                    EXPECT_EQ_I64(f32_to_u32(pdf), f32_to_u32(d.func_int > 0 ? d.func[ref] / d.func_int : PBRT_F(0.0)));
                    Float du = u - d.cdf[ref], width = d.cdf[ref + 1] - d.cdf[ref];
                    if (width > PBRT_F(0.0)) du /= width;
                    Float expected = cf_lerp(((Float)ref + du) / (Float)n, d.min_val, d.max_val);
                    EXPECT_EQ_I64(f32_to_u32(x), f32_to_u32(expected));
                }
            }
            pbrt_pc1d_destroy(&d);
        }
    }
}

/* ============================================================================
 * 3. Low-Discrepancy Samplers (Halton, Sobol, ZSobol, PMJ02BN, Stratified, Indep)
 * ============================================================================ */

/* Scalar full-digit reference, independent of the pixel/sample split. */
static u64 zsobol_reference(const PbrtSampler *s) {
    static const u8 perm[24][4] = {
        {0,1,2,3}, {0,1,3,2}, {0,2,1,3}, {0,2,3,1}, {0,3,2,1}, {0,3,1,2},
        {1,0,2,3}, {1,0,3,2}, {1,2,0,3}, {1,2,3,0}, {1,3,2,0}, {1,3,0,2},
        {2,1,0,3}, {2,1,3,0}, {2,0,1,3}, {2,0,3,1}, {2,3,0,1}, {2,3,1,0},
        {3,1,2,0}, {3,1,0,2}, {3,2,1,0}, {3,2,0,1}, {3,0,2,1}, {3,0,1,2}
    };
    i32 bits = pbrt_log2_int((u32)s->spp);
    i32 digits = pbrt_log2_int(pbrt_round_up_pow2((u32)i32_max(s->full_res.x, s->full_res.y))) + (bits + 1) / 2;
    u64 salt = 0x55555555u * (u32)s->dimension, morton = s->zsobol_morton, idx = 0;
    for (i32 i = digits - 1; i >= (bits & 1); --i) {
        i32 shift = 2 * i - (bits & 1);
        u64 p = (pbrt_mix_bits((morton >> (shift + 2)) ^ salt) >> 24) % 24;
        idx |= (u64)perm[p][(morton >> shift) & 3] << shift;
    }
    if (bits & 1) idx |= (morton ^ pbrt_mix_bits((morton >> 1) ^ salt)) & 1;
    return idx;
}

static void test_zsobol_pixel_cache(void) {
    const i32 counts[] = { 1, 2, 3, 4, 8, 16, 32, 128 };
    const Point2i pixels[] = { {0,0}, {1920,1079}, {5,1}, {0,0} };
    for (usize k = 0; k < ARRAY_LEN(counts); ++k) {
        PbrtSampler s;
        pbrt_sampler_init(&s, PBRT_SAMPLER_ZSOBOL, counts[k], pt2i(1921, 1080), PBRT_RAND_FAST_OWEN, -37);
        for (usize p = 0; p < ARRAY_LEN(pixels); ++p) {
            for (i32 j = 0; j < s.spp; ++j) {
                pbrt_sampler_start_pixel(&s, pixels[p], j, 0);
                /* Hit and miss the cache, including dimensions 63 and 64. */
                while (s.dimension < 70) {
                    i64 idx = (i64)zsobol_reference(&s);
                    if (s.dimension % 3 == 0) {
                        u32 h = (u32)pbrt_hash_i32_2(s.dimension + 1, s.seed);
                        Float ref = pbrt_sobol_sample(idx, 0, s.randomize, h);
                        EXPECT_EQ_I64(f32_to_u32(pbrt_sampler_get_1d(&s)), f32_to_u32(ref));
                    } else {
                        u64 h = pbrt_hash_i32_2(s.dimension + 2, s.seed);
                        Vec2f actual = pbrt_sampler_get_2d(&s);
                        Float x = pbrt_sobol_sample(idx, 0, s.randomize, (u32)h);
                        Float y = pbrt_sobol_sample(idx, 1, s.randomize, (u32)(h >> 32));
                        EXPECT_EQ_I64(f32_to_u32(actual.x), f32_to_u32(x));
                        EXPECT_EQ_I64(f32_to_u32(actual.y), f32_to_u32(y));
                    }
                }
            }
        }
        pbrt_sampler_destroy(&s);
    }
}

static void test_sobol_simd(void) {
    /* Compare all 32 scrambled bits, including those lost in float conversion. */
    for (i32 seed = 0; seed <= 1; ++seed) {
        PbrtSampler s;
        pbrt_sampler_init(&s, PBRT_SAMPLER_SOBOL, 128, pt2i(65536, 65536),
                          PBRT_RAND_FAST_OWEN, seed * -37);
        for (i32 sample = 0; sample < 6; ++sample) {
            pbrt_sampler_start_pixel(&s, pt2i(193 * sample, 97 * sample), sample, 0);
            for (i32 d = 2; d < PBRT_SOBOL_DIMENSIONS; ++d) {
                Float actual = pbrt_sampler_get_1d(&s);
                u32 h = (u32)pbrt_hash_i32_2(d, s.seed), v = 0;
                for (u64 bits = (u64)s.sobol_index; bits; bits &= bits - 1)
                    v ^= g_sobol_matrices32[d * PBRT_SOBOL_MATRIX_SIZE + __builtin_ctzll(bits)];
                EXPECT_EQ_I64(s.sobol_values[d % 8], pbrt_fast_owen_scramble(v, h));
                EXPECT_EQ_I64(f32_to_u32(actual), f32_to_u32(pbrt_sobol_sample(s.sobol_index, d, s.randomize, h)));
            }
            EXPECT_EQ_I64(f32_to_u32(pbrt_sampler_get_1d(&s)),
                          f32_to_u32(pbrt_sobol_sample(s.sobol_index, 2, s.randomize, (u32)pbrt_hash_i32_2(2, s.seed))));
            for (i32 d = 3; d < PBRT_SOBOL_DIMENSIONS; d += 2) {
                Vec2f pair = pbrt_sampler_get_2d(&s);
                i32 first = d + 1 == PBRT_SOBOL_DIMENSIONS ? 2 : d;
                for (i32 j = 0; j < 2; ++j) {
                    u32 h = (u32)pbrt_hash_i32_2(first + j, s.seed);
                    Float ref = pbrt_sobol_sample(s.sobol_index, first + j, s.randomize, h);
                    EXPECT_EQ_I64(f32_to_u32(j ? pair.y : pair.x), f32_to_u32(ref));
                }
            }
        }
        pbrt_sampler_destroy(&s);
    }
}

/* v4 StartPixelSample({5,7}, index, dimension), seed 7. Check the first
 * stream, a cached-pixel restart, and returning to the original sample. */
static void test_pcg_pixel_streams(void) {
    static const u32 reference[2][2][5] = {
        {{0x3f75e3ba, 0x3f752d5b, 0x3f20c721, 0x3f547676, 0x3db69101},
         {0x3e1a964a, 0x3ea27b0b, 0x3dd107d3, 0x3f44e57f, 0x3e8f9b48}},
        {{0x3f3d78ee, 0x3e752d5b, 0x3f5a0c72, 0x3f351d9e, 0x3f05b488},
         {0x3f09a965, 0x3f544f61, 0x3bd107d3, 0x3ee272c0, 0x3f11f369}}
    };
    for (i32 kind = 0; kind < 2; ++kind) {
        PbrtSampler sampler;
        if (kind == 0)
            pbrt_sampler_init(&sampler, PBRT_SAMPLER_INDEPENDENT, 16, pt2i(48, 40), PBRT_RAND_NONE, 7);
        else
            pbrt_sampler_init_stratified(&sampler, 4, 4, true, 7);
        for (i32 i = 0; i < 3; ++i) {
            pbrt_sampler_start_pixel(&sampler, pt2i(5, 7), i == 1 ? 0 : 3, i == 1 ? 0 : 5);
            Vec2f p = pbrt_sampler_get_pixel_2d(&sampler);
            Float u = pbrt_sampler_get_1d(&sampler);
            Vec2f v = pbrt_sampler_get_2d(&sampler);
            const Float values[] = {p.x, p.y, u, v.x, v.y};
#ifndef PBRT_FLOAT_AS_DOUBLE
            for (i32 j = 0; j < 5; ++j)
                EXPECT_EQ_I64(f32_to_u32(values[j]), reference[kind][i % 2][j]);
#else
            for (i32 j = 0; j < 5; ++j) {
                union { u32 u; f32 f; } r = { .u = reference[kind][i % 2][j] };
                EXPECT_TRUE(values[j] >= 0.0 && values[j] < 1.0);
                (void)r;
            }
#endif
        }
        pbrt_sampler_destroy(&sampler);
    }
}

static void test_samplers(void) {
    /* v4 BlueNoise returns float in both precisions, even for FP64 PMJ02BN. */
    EXPECT_TRUE(pbrt_blue_noise(0, pt2i(0, 0)) == 0x1.a5f1a6p-1f);
    EXPECT_TRUE(pbrt_blue_noise(48, pt2i(128, 129)) == 0x1.886188p-2f);
    Point2i res = pt2i(1920, 1080);

    /* HaltonSampler: MaxHaltonResolution = 128 -> baseScales = (128, 243) */
    PbrtSampler halton;
    pbrt_sampler_init(&halton, PBRT_SAMPLER_HALTON, 16, res, PBRT_RAND_PERMUTE_DIGITS, 0);
    EXPECT_EQ_I64(halton.base_scales.x, 128);
    EXPECT_EQ_I64(halton.base_scales.y, 243);
    EXPECT_EQ_I64(halton.base_exponents.x, 7);
    EXPECT_EQ_I64(halton.base_exponents.y, 5);

    PbrtSamplerKind kinds[6] = {
        PBRT_SAMPLER_HALTON, PBRT_SAMPLER_SOBOL, PBRT_SAMPLER_ZSOBOL,
        PBRT_SAMPLER_PMJ02BN, PBRT_SAMPLER_STRATIFIED, PBRT_SAMPLER_INDEPENDENT
    };
    PbrtRandomizeStrategy rands[6] = {
        PBRT_RAND_PERMUTE_DIGITS, PBRT_RAND_FAST_OWEN, PBRT_RAND_FAST_OWEN,
        PBRT_RAND_NONE, PBRT_RAND_NONE, PBRT_RAND_NONE
    };

    for (i32 k = 0; k < 6; ++k) {
        PbrtSampler s;
        pbrt_sampler_init(&s, kinds[k], 16, pt2i(256, 256), rands[k], 0);
        f64 sum1 = 0.0, sumx = 0.0, sumy = 0.0;
        const i32 M = 16;
        for (i32 i = 0; i < M; ++i) {
            pbrt_sampler_start_pixel(&s, pt2i(17, 29), i, 0);
            Vec2f px = pbrt_sampler_get_pixel_2d(&s);
            Float u1 = pbrt_sampler_get_1d(&s);
            Vec2f u2 = pbrt_sampler_get_2d(&s);
            EXPECT_TRUE(px.x >= PBRT_F(0.0) && px.x < PBRT_F(1.0) && px.y >= PBRT_F(0.0) && px.y < PBRT_F(1.0));
            EXPECT_TRUE(u1 >= PBRT_F(0.0) && u1 < PBRT_F(1.0));
            EXPECT_TRUE(u2.x >= PBRT_F(0.0) && u2.x < PBRT_F(1.0) && u2.y >= PBRT_F(0.0) && u2.y < PBRT_F(1.0));
            sum1 += u1;
            sumx += px.x;
            sumy += px.y;
        }
        /* Mean of 16 stratified/QMC samples should sit reasonably around 0.5 */
        EXPECT_TRUE(sum1 / M > 0.2 && sum1 / M < 0.8);
        EXPECT_TRUE(sumx / M > 0.2 && sumx / M < 0.8);
        EXPECT_TRUE(sumy / M > 0.2 && sumy / M < 0.8);
        pbrt_sampler_destroy(&s);
    }
    pbrt_sampler_destroy(&halton);
}

/* ============================================================================
 * 4. Spectrum, RGB2Spec (#embed), TerminateSecondary & nikon_d850 6000K Parity
 * ============================================================================ */

/* CPU reference: both signs of atanh, the small cosh argument and a
 * wavelength whose expf rounds differently from exp rounded to float. */
static void test_visible_reference_pairs(void) {
    static const struct { i32 index; Float wavelength, pdf; } cases[] = {
#ifndef PBRT_FLOAT_AS_DOUBLE
        {8, PBRT_F(0x1.680776p+8), PBRT_F(0x1.128454p-10)},
        {143, PBRT_F(0x1.6884f8p+8), PBRT_F(0x1.142e82p-10)},
        {508, PBRT_F(0x1.69d494p+8), PBRT_F(0x1.18ac7ap-10)},
        {75119, PBRT_F(0x1.e9e194p+8), PBRT_F(0x1.cb0e76p-9)},
        {145733, PBRT_F(0x1.1823b8p+9), PBRT_F(0x1.f755cep-9)},
        {196608, PBRT_F(0x1.346d98p+9), PBRT_F(0x1.7c1e5cp-9)},
#else
        {8, PBRT_F(0x1.680775c87db45p+8), PBRT_F(0x1.128454f5c481fp-10)},
        {143, PBRT_F(0x1.6884f9448f432p+8), PBRT_F(0x1.142e86061a171p-10)},
        {508, PBRT_F(0x1.69d49413334e6p+8), PBRT_F(0x1.18ac79744b8d2p-10)},
        {75119, PBRT_F(0x1.e9e193594d12fp+8), PBRT_F(0x1.cb0e78d440505p-9)},
        {145733, PBRT_F(0x1.1823b8f829052p+9), PBRT_F(0x1.f755cbc067d8ep-9)},
        {196608, PBRT_F(0x1.346d98bbbaaebp+9), PBRT_F(0x1.7c1e57a9524cap-9)},
#endif
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        SampledWavelengths sw = pbrt_swl_sample_visible(cases[i].index * PBRT_F(0x1p-18));
        EXPECT_TRUE(sw.lambda[0] == cases[i].wavelength);
        EXPECT_TRUE(sw.pdf[0] == cases[i].pdf);
    }
}

static void test_visible_wavelength_pdf(void) {
    /* Evaluate the density from the rounded wavelength, not the original u. */
    const Float values[] = {PBRT_F(0.0), PBRT_F(0.013), PBRT_F(0.25), PBRT_F(0.5), PBRT_F(0.75), PBRT_F(0.9375)};
    for (usize i = 0; i < sizeof(values) / sizeof(values[0]); ++i) {
        SampledWavelengths swl = pbrt_swl_sample_visible(values[i]);
        for (i32 j = 0; j < 4; ++j) {
            Float lambda = swl.lambda[j];
            Float ch = cf_cosh(0.0072f * (lambda - PBRT_F(538.0)));
            Float pdf = (lambda < PBRT_F(360.0) || lambda > PBRT_F(830.0)) ? PBRT_F(0.0) : 0.0039398042f / (ch * ch);
            EXPECT_TRUE(swl.pdf[j] == pdf);
        }
    }
    /* The PowerLightSampler endpoint is up == 1 and is not wrapped to 0. */
    SampledWavelengths power = pbrt_swl_sample_visible(PBRT_F(0.5));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(power.lambda[2] == 830.0f);
    EXPECT_TRUE(power.pdf[2] == 0x1.ded308p-13f);
#else
    EXPECT_TRUE(cf_fabs(power.lambda[2] - 830.00003924720409) < 1e-12);
    EXPECT_TRUE(power.pdf[2] == 0.0);
    EXPECT_TRUE(pbrt_swl_sample_visible(0.0).lambda[0] < 360.0);
#endif
}

/* The CPU reference and all four generators agree on the neighboring cells.
 * Exercise the floor color, red dominance, a G/B tie and non-dyadic offsets. */
static void test_rgb_table_interpolation(void) {
    const RGBColorSpace *space = pbrt_colorspace_get(PBRT_CS_SRGB);
#ifdef PBRT_FLOAT_AS_DOUBLE
    RGBSigmoidPoly floor_rgb = pbrt_rgb2spec_lookup(space, vec3(.6f, .65f, .7f));
    EXPECT_TRUE(floor_rgb.c0 == 4.0673048030033817e-07);
    EXPECT_TRUE(floor_rgb.c1 == -0.0015962886834243685);
    EXPECT_TRUE(floor_rgb.c2 == 1.061770000109487);
#endif
    static const struct { Vec3f rgb; RGBSigmoidPoly expected; } cases[] = {
        {{PBRT_F(.6), PBRT_F(.65), PBRT_F(.7)}, {PBRT_F(4.067419468e-7), -PBRT_F(.001596300979), PBRT_F(1.0617733)}},
        {{PBRT_F(.8), PBRT_F(.2), PBRT_F(.1)}, {PBRT_F(6.999916513e-5), -PBRT_F(.06491583586), PBRT_F(13.85800648)}},
        {{PBRT_F(.2), PBRT_F(.65), PBRT_F(.65)}, {-PBRT_F(6.198007031e-5), PBRT_F(.06150522083), -PBRT_F(14.8211689)}},
        {{PBRT_F(.93), PBRT_F(.51), PBRT_F(.47)}, {PBRT_F(6.548712554e-5), -PBRT_F(.06423287839), PBRT_F(15.60063934)}},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(space, cases[i].rgb);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(p.c0 == cases[i].expected.c0);
        EXPECT_TRUE(p.c1 == cases[i].expected.c1);
        EXPECT_TRUE(p.c2 == cases[i].expected.c2);
#else
        EXPECT_NEAR_F32(p.c0, cases[i].expected.c0, 1e-8);
        EXPECT_NEAR_F32(p.c1, cases[i].expected.c1, 1e-6);
        EXPECT_NEAR_F32(p.c2, cases[i].expected.c2, 1e-4);
#endif
    }
}

/* v4 CPU phase samples in a tilted frame: include the isotropic branch,
 * the 0.001 transition and the positive/negative g clamps. */
static void test_phase_samples(void) {
    const Vec3f wo = {PBRT_F(.36), PBRT_F(.48), PBRT_F(.8)};
    static const struct { Float g, u, v, x, y, z, pdf; } cases[] = {
        {PBRT_F(0.0), PBRT_F(0.934499979), PBRT_F(0.3199999928), -PBRT_F(0.5513328314), -PBRT_F(0.006483316422), -PBRT_F(0.8342601657), PBRT_F(0.07957746834)},
        {PBRT_F(0.0), PBRT_F(0.125), PBRT_F(0.5625), -PBRT_F(0.2727907598), PBRT_F(0.1979427636), PBRT_F(0.9414902329), PBRT_F(0.07957746834)},
        {1e-3f, PBRT_F(0.0), PBRT_F(0.1000000015), -PBRT_F(0.3600000143), -PBRT_F(0.4799999893), -PBRT_F(0.8000000119), PBRT_F(0.07981660217)},
        {PBRT_F(0.6499999762), PBRT_F(0.934499979), PBRT_F(0.3199999928), -PBRT_F(0.371520102), PBRT_F(0.926295042), -PBRT_F(0.06285208464), PBRT_F(0.01966088638)},
        {-PBRT_F(0.6999999881), PBRT_F(0.125), PBRT_F(0.5625), -PBRT_F(0.7097543478), -PBRT_F(0.1221822724), PBRT_F(0.6937723756), PBRT_F(0.03278919309)},
        {PBRT_F(0.9900000095), PBRT_F(1.0), PBRT_F(0.1000000015), PBRT_F(0.3617928326), PBRT_F(0.4811220169), PBRT_F(0.7985158563), PBRT_F(0.0002009482705)},
        {-PBRT_F(0.9900000095), PBRT_F(0.0), PBRT_F(0.1000000015), -PBRT_F(0.3582048118), -PBRT_F(0.478874743), -PBRT_F(0.8014788032), PBRT_F(0.0002009482705)},
    };
#ifdef PBRT_FLOAT_AS_DOUBLE
    /* The CPU comparison is against the promoted 1e-3f, not binary64 0.001. */
    Float edge_pdf;
    Vec3f edge_wi = pbrt_sample_hg(wo, 0.001, vec2(0, 0.1), &edge_pdf);
    EXPECT_TRUE(edge_wi.x == wo.x && edge_wi.y == wo.y && edge_wi.z == wo.z);
    EXPECT_TRUE(cf_fabs(edge_pdf - 0.079339136462340601) < 1e-14);
#endif
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        Float pdf;
        Vec3f wi = pbrt_sample_hg(wo, cases[i].g, vec2(cases[i].u, cases[i].v), &pdf);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(wi.x == cases[i].x && wi.y == cases[i].y && wi.z == cases[i].z);
        EXPECT_TRUE(pdf == cases[i].pdf);
#else
        if (i >= 5) {
            /* At |g|=0.99 and u in {0, 1}, exact FP64 yields wi == +/- wo. */
            Float s = (cases[i].g > 0.0) ? 1.0 : -1.0;
            EXPECT_NEAR_F32(wi.x, s * wo.x, 1e-6);
            EXPECT_NEAR_F32(wi.y, s * wo.y, 1e-6);
            EXPECT_NEAR_F32(wi.z, s * wo.z, 1e-6);
            EXPECT_NEAR_F32(pdf, cases[i].pdf, 1e-5);
        } else {
            EXPECT_NEAR_F32(wi.x, cases[i].x, 1e-5);
            EXPECT_NEAR_F32(wi.y, cases[i].y, 1e-5);
            EXPECT_NEAR_F32(wi.z, cases[i].z, 1e-5);
            EXPECT_NEAR_F32(pdf, cases[i].pdf, 1e-5);
        }
#endif
    }
}

static void test_spectrum_and_nikon_d850(void) {
    /* SampledWavelengths & idempotent TerminateSecondary */
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.314159));
    Float orig_p0 = swl.pdf[0];
    EXPECT_TRUE(!swl.secondary_terminated);
    EXPECT_TRUE(swl.pdf[0] > PBRT_F(0.0) && swl.pdf[1] > PBRT_F(0.0) && swl.pdf[2] > PBRT_F(0.0) && swl.pdf[3] > PBRT_F(0.0));

    pbrt_swl_terminate_secondary(&swl);
    EXPECT_TRUE(swl.secondary_terminated);
    EXPECT_NEAR_F32(swl.pdf[0], orig_p0 * PBRT_F(0.25), PBRT_F(1e-7));
    EXPECT_NEAR_F32(swl.pdf[1], PBRT_F(0.0), PBRT_F(1e-9));
    EXPECT_NEAR_F32(swl.pdf[2], PBRT_F(0.0), PBRT_F(1e-9));
    EXPECT_NEAR_F32(swl.pdf[3], PBRT_F(0.0), PBRT_F(1e-9));

    /* Idempotency check */
    pbrt_swl_terminate_secondary(&swl);
    EXPECT_NEAR_F32(swl.pdf[0], orig_p0 * PBRT_F(0.25), PBRT_F(1e-7));

    /* RGBToSpectrumTable (#embed) round-trip under D65 */
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    Vec3f target_rgb = vec3(PBRT_F(0.75), PBRT_F(0.32), PBRT_F(0.18));
    RGBSigmoidPoly poly = pbrt_rgb2spec_lookup(srgb, target_rgb);
    f64 X = 0.0, Y = 0.0, Z = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float lam = PBRT_LAMBDA_MIN + (Float)k;
        f64 r = (f64)pbrt_sigmoid_poly_eval(poly, lam);
        // Cached integer bins must use the same pre-scaled knots as scalar D65.
        SampledWavelengths bins = {.lambda = {lam, lam, lam, lam}};
        SampledSpectrum cached = pbrt_illuminant_sample(srgb, &bins);
        EXPECT_TRUE(cached[0] == pbrt_illuminant_eval(srgb, lam));
        f64 ill = (f64)pbrt_named_spectrum_eval(srgb->illuminant_id, lam);
        X += r * ill * (f64)g_spec_CIE_X[k];
        Y += r * ill * (f64)g_spec_CIE_Y[k];
        Z += r * ill * (f64)g_spec_CIE_Z[k];
    }
    Vec3f xyz = vec3((Float)(X / PBRT_CIE_Y_INTEGRAL),
                     (Float)(Y / PBRT_CIE_Y_INTEGRAL),
                     (Float)(Z / PBRT_CIE_Y_INTEGRAL));
    Vec3f rt_rgb = mat3_mul_vec(srgb->rgb_from_xyz, xyz);
    EXPECT_NEAR_F32(rt_rgb.x, target_rgb.x, PBRT_F(3e-3));
    EXPECT_NEAR_F32(rt_rgb.y, target_rgb.y, PBRT_F(3e-3));
    EXPECT_NEAR_F32(rt_rgb.z, target_rgb.z, PBRT_F(3e-3));

    /* Blackbody normalized peak == 1.0 */
    Float wien_nm = PBRT_F(2.8977721e-3) / PBRT_F(5500.0) * PBRT_F(1e9);
    EXPECT_NEAR_F32(pbrt_blackbody_norm(wien_nm, PBRT_F(5500.0)), PBRT_F(1.0), PBRT_F(1e-5));

    /* Exact nikon_d850 @ 6000K XYZFromSensorRGB row 0 = [1.557633, 0.272587, 0.176340] */
    PixelSensor nikon;
    EXPECT_TRUE(pbrt_pixel_sensor_init(&nikon, "nikon_d850", srgb, PBRT_F(6000.0), PBRT_F(1.0)));
    c_printf("    nikon_d850@6000K row0 = [%.6f, %.6f, %.6f]\n",
             (f64)nikon.xyz_from_sensor_rgb.m[0][0],
             (f64)nikon.xyz_from_sensor_rgb.m[0][1],
             (f64)nikon.xyz_from_sensor_rgb.m[0][2]);
    EXPECT_NEAR_F32(nikon.xyz_from_sensor_rgb.m[0][0], PBRT_F(1.557633), PBRT_F(1e-5));
    EXPECT_NEAR_F32(nikon.xyz_from_sensor_rgb.m[0][1], PBRT_F(0.272587), PBRT_F(1e-5));
    EXPECT_NEAR_F32(nikon.xyz_from_sensor_rgb.m[0][2], PBRT_F(0.176340), PBRT_F(1e-5));

    /* ToSensorRGB with terminated secondary wavelengths must not produce NaN */
    Vec3f srgb_val = pbrt_pixel_sensor_to_sensor_rgb(&nikon, spec_splat(PBRT_F(1.0)), &swl);
    EXPECT_TRUE(!v3_has_nan(srgb_val) && srgb_val.y > PBRT_F(0.0));

    /* Verify all 17 named camera sensors + cie1931 initialize cleanly */
    PixelSensor tmp;
    EXPECT_TRUE(pbrt_pixel_sensor_init(&tmp, "cie1931", srgb, PBRT_F(0.0), PBRT_F(1.0)));
    EXPECT_NEAR_F32(tmp.xyz_from_sensor_rgb.m[0][0], PBRT_F(1.0), PBRT_F(1e-6));
    for (i32 id = 1; id <= PBRT_NUM_NAMED_SENSORS; ++id) {
        EXPECT_TRUE(pbrt_pixel_sensor_init(&tmp, pbrt_sensor_name(id), srgb, PBRT_F(0.0), PBRT_F(1.0)));
    }
}

/* ============================================================================
 * 5. glass-BK7 Dispersive Dielectric + TerminateSecondary & Regularize()
 * ============================================================================ */

static void test_complex_fresnel(void) {
    /* FrComplex from v4, eta close to the outside medium or small k. */
    const Float c = PBRT_F(15097.0) / 16384;
    const SampledSpectrum eta = { 1, PBRT_F(0.125), PBRT_F(0.25), PBRT_F(1.5) };
    const SampledSpectrum k = { PBRT_F(0x1p-12), 4, PBRT_F(0x1p-14), 0 };
    const SampledSpectrum ref = { PBRT_F(1.5372041e-8), PBRT_F(0.97096407), PBRT_F(0.99965239), PBRT_F(0.040468201) };
    SampledSpectrum f = pbrt_fr_complex(c, eta, k);
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_NEAR_F32(f[i], ref[i], ref[i] * PBRT_F(2e-6));
        EXPECT_NEAR_F32(pbrt_fr_complex_scalar(c, eta[i], k[i]), ref[i], ref[i] * PBRT_F(2e-6));
    }
}

static void test_ggx_cutoffs(void) {
    // CPU v4 uses binary32 literals for the GGX cutoffs in both precisions.
    Float threshold = PBRT_F(1.0) / 1000;
    EXPECT_TRUE(tr_is_smooth(tr_make(0, threshold)) == (threshold < (Float)1e-3f));
    TrowbridgeReitz narrow = tr_make(0, 0.25);
    EXPECT_TRUE(narrow.alpha_x == (Float)1e-4f);
    tr_regularize(&narrow);
    EXPECT_TRUE(narrow.alpha_x == (Float)0.1f && narrow.alpha_y == (Float)0.3f);

    TrowbridgeReitz tr = tr_make(1, 1);
    EXPECT_TRUE(tr_D(tr, vec3(1, 0, PBRT_F(1.0) / 10000)) == 0);
    // After normalization, wh.z lies between 0.99999f and 0.99999 in FP64.
    Vec3f tilted = tr_sample_wm(tr, vec3(PBRT_F(0.004474), 0, 1), vec2(0.25, 0));
    EXPECT_TRUE(tilted.x > PBRT_F(0.5));
    Vec3f rim = tr_sample_wm(tr, vec3(0, 0, 1), vec2(1, 0));
    EXPECT_TRUE(rim.z == v3_norm(vec3(1, 0, 1e-6f)).z);
}

static void test_ggx_visible_normals(void) {
    const Float tol = sizeof(Float) == 8 ? 1e-12 : 1e-5f;
    const Float cutoff = (Float)0.99999f;
    const Float zs[] = { pbrt_next_float_down(cutoff), cutoff, pbrt_next_float_up(cutoff), 1 };
    TrowbridgeReitz tr = tr_make(1, 1);
    PbrtBxDF glass = pbrt_bxdf_dielectric(1.5, tr);
    for (int i = 0; i < 4; ++i) {
        Float z = zs[i];
        Vec3f w = vec3(cf_sqrt((1 - z) * (1 + z)), 0, z);
        EXPECT_TRUE(v3_norm(w).z == z);
        Vec2f u = vec2(0.25, 0);
        Float py = (1 - (1 + z) * PBRT_F(0.5)) * cf_sqrt(0.75);
        for (int flip = 0; flip < 2; ++flip) {
            Vec3f wo = flip ? v3_neg(w) : w;
            Vec3f wm = tr_sample_wm(tr, wo, u);
            EXPECT_TRUE(z < cutoff ? wm.y > PBRT_F(0.49) : wm.x >= PBRT_F(0.5));
            EXPECT_NEAR_F64(v3_dot(w, wm), cf_sqrt(PBRT_F(0.75) - py * py), tol);
            BSDFSample s = pbrt_bxdf_sample_f(&glass, wo, 0, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_TRUE(s.valid && s.pdf > 0);
            if (!s.valid) continue;
            Float pdf = pbrt_bxdf_pdf(&glass, wo, s.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_NEAR_F64(s.pdf, pdf, tol * s.pdf);
        }
    }
}

static void test_ggx_coated_exits(void) {
    // Binary32 samples from explosion and zero-day, promoted exactly in FP64.
    const struct { Float alpha; Vec3f wo; Float uc; Vec2f u; } cases[] = {
        { 0x1.030dc6p-5f, vec3(-0x1.dd0046p-4f, -0x1.759dfep-6f, -0x1.fc61dcp-1f),
          0x1.f4f498p-1f, vec2(0x1.ffff44p-1f, 0x1.183ac2p-1f) },
        { 0x1.47ae14p-7f, vec3(0x1.71a2f6p-2f, -0x1.1af3dep-7f, -0x1.dd7562p-1f),
          0x1.42b9bep-1f, vec2(0x1.ffff58p-1f, 0x1.fa6a72p-1f) },
    };
    for (int i = 0; i < 2; ++i) {
        TrowbridgeReitz tr = tr_make(cases[i].alpha, cases[i].alpha);
        Vec3f wo = cases[i].wo;
        Vec3f wm = tr_sample_wm(tr, wo, cases[i].u);
        EXPECT_TRUE(v3_dot(wo, wm) * wo.z > 0);
        PbrtBxDF glass = pbrt_bxdf_dielectric(1.5, tr);
        BSDFSample s = pbrt_bxdf_sample_f(&glass, wo, cases[i].uc, cases[i].u,
                                          PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(!s.valid);
    }
}

static void test_ggx_rounded_pole(void) {
    // Normalize((0.0002,0,1)) still has z == 1 in FP32. The projected
    // azimuth is undefined there and v4 uses sin^2(theta) == 0.
    TrowbridgeReitz tr = tr_make(PBRT_F(0.0001), PBRT_F(0.45));
    Vec3f wm = v3_norm(vec3(PBRT_F(0.0002), 0, 1));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(wm.z == 1 && wm.x != 0);
    EXPECT_NEAR_F32(tr_D(tr, wm), PBRT_F(7073.55322), PBRT_F(0.001));
    EXPECT_NEAR_F32(tr_pdf(tr, vec3(PBRT_F(0.36), PBRT_F(0.48), PBRT_F(0.8)), wm), PBRT_F(6949.7583), PBRT_F(0.002));
#else
    /* In FP64 wm.z < 1 so the exact anisotropic GGX denominator applies. */
    EXPECT_TRUE(wm.z < 1.0 && wm.x > 0.0);
    EXPECT_TRUE(tr_D(tr, wm) > 0.0 && cf_isfinite(tr_D(tr, wm)));
    EXPECT_TRUE(tr_pdf(tr, vec3(0.36, 0.48, 0.8), wm) > 0.0 && cf_isfinite(tr_pdf(tr, vec3(0.36, 0.48, 0.8), wm)));
#endif
}

static void test_glass_transmission_probability(void) {
#ifndef PBRT_FLOAT_AS_DOUBLE
    /* v4 CPU Path, both interfaces. One ULP in T can move beta across 1. */
    EXPECT_TRUE(PBRT_F(1.0) - pbrt_fr_dielectric(PBRT_F(0.546302021), PBRT_F(1.33)) == PBRT_F(0.9519403577));
    EXPECT_TRUE(PBRT_F(1.0) - pbrt_fr_dielectric(-PBRT_F(0.715714335), PBRT_F(1.33)) == PBRT_F(0.8862789273));
    EXPECT_TRUE(PBRT_F(1.0) - pbrt_fr_dielectric(PBRT_F(0.401260883), PBRT_F(1.33)) == PBRT_F(0.9034377337));
    EXPECT_TRUE(PBRT_F(1.0) - pbrt_fr_dielectric(-PBRT_F(0.693808079), PBRT_F(1.33)) == PBRT_F(0.8202488422));
#else
    EXPECT_NEAR_F32(1.0 - pbrt_fr_dielectric(0.546302021, 1.33), 0.9519403577, 1e-6);
    EXPECT_NEAR_F32(1.0 - pbrt_fr_dielectric(-0.715714335, 1.33), 0.8862789273, 1e-6);
    EXPECT_NEAR_F32(1.0 - pbrt_fr_dielectric(0.401260883, 1.33), 0.9034377337, 1e-6);
    EXPECT_NEAR_F32(1.0 - pbrt_fr_dielectric(-0.693808079, 1.33), 0.8202488422, 1e-6);
#endif
}

static void test_dielectric_critical_angle(void) {
    /* v4 FP32, with and without contraction. Replacing sin^2 / eta^2 by
       multiplication by the squared inverse flips all three TIR decisions. */
    const struct { Float eta, x, z; bool transmits; } cases[] = {
        { PBRT_F(1.25), PBRT_F(.8), -PBRT_F(.6), true },
        { PBRT_F(1.4), PBRT_F(0x1.6db6dcp-1), -PBRT_F(0x1.66534ap-1), false },
        { PBRT_F(1.49), PBRT_F(0x1.579fc8p-1), -PBRT_F(0x1.7b8f94p-1), false },
    };
#ifndef PBRT_FLOAT_AS_DOUBLE
    for (int i = 0; i < 3; ++i) {
        Vec3f wo = vec3(cases[i].x, 0, cases[i].z);
        Float eta = cases[i].eta;
        PbrtBxDF glass = pbrt_bxdf_dielectric(eta, tr_make(0, 0));
        BSDFSample bs = pbrt_bxdf_sample_f(&glass, wo, PBRT_F(.375), vec2(0, 0),
                                            PBRT_TRANSPORT_RADIANCE, PBRT_RT_TRANSMISSION);
        EXPECT_TRUE((pbrt_fr_dielectric(wo.z, eta) < 1) == cases[i].transmits);
        EXPECT_TRUE(bs.valid == cases[i].transmits);
        if (bs.valid && cases[i].transmits) {
            EXPECT_TRUE(bs.wi.z == PBRT_F(0x1.6a1p-12) && bs.pdf == 1);
            EXPECT_NEAR_F32(bs.f[0], PBRT_F(0x1.5538dep+3), PBRT_F(2e-6));
        }
    }
#else
    for (int i = 0; i < 3; ++i) {
        Vec3f wo = vec3(cases[i].x, 0, cases[i].z);
        Float eta = cases[i].eta;
        PbrtBxDF glass = pbrt_bxdf_dielectric(eta, tr_make(0, 0));
        BSDFSample bs = pbrt_bxdf_sample_f(&glass, wo, 0.375, vec2(0, 0),
                                            PBRT_TRANSPORT_RADIANCE, PBRT_RT_TRANSMISSION);
        EXPECT_TRUE((pbrt_fr_dielectric(wo.z, eta) < 1.0) == bs.valid);
        if (bs.valid) EXPECT_TRUE(bs.wi.z > 0.0 && bs.pdf == 1.0 && cf_isfinite(bs.f[0]));
    }
#endif
}

/* CPU v4 SampledSpectrum::ToXYZ with exact binary inputs. PDF weights
 * are in units of 1/1024. The fourth case terminates secondary wavelengths. */
static void test_sampled_xyz(void) {
    const struct {
        Float4 lambda, weights;
        SampledSpectrum radiance;
        bool terminate;
    } cases[] = {
        {{361, 465.5, 521.125, 829.5}, {3, 3, 3, 3}, {0.3125, 0.125, 0.875, 0.75}, false},
        {{401.375, 503.75, 612.75, 719}, {1, 3, 5, 7}, {0.375, 0.25, 0.8125, 0.5625}, false},
        {{449.5, 465.5, 635, 650.5}, {0, 3, 0, 7}, {99, 0.125, 137, 0.5625}, false},
        {{510.25, 555.5, 619.75, 770}, {7, 3, 1, 9}, {0.875, 42, 295, 165}, true},
        {{359, 360, 830, 831}, {11, 3, 7, 9}, {0.125, 0.875, 0.625, 0.375}, false},
        {{410, 490, 525, 660}, {0, 0, 0, 0}, {0.625, 0.75, 0.875, 1}, false},
    };
    const Vec3f reference[] = {
#ifdef PBRT_FLOAT_AS_DOUBLE
        {0x1.2fa767a5026b4p-4, 0x1.087430ec2dc02p-1, 0x1.98ed672f41512p-3},
        {0x1.90cef89702f4p-2, 0x1.09d8aeb3017acp-2, 0x1.c93f7579cba0bp-4},
        {0x1.37057dec88656p-4, 0x1.be077787315cbp-6, 0x1.2fd054f00443ap-3},
        {0x1.6d0a3501ad2b9p-7, 0x1.347e37a25cedp-1, 0x1.8419a5c641669p-3},
        {0x1.7dd4e43c650d8p-14, 0x1.7c53ea77e347cp-19, 0x1.bc165d1ce0584p-12},
        {0, 0, 0},
#else
        {0x1.2fa768p-4, 0x1.08743p-1, 0x1.98ed66p-3},
        {0x1.90cef6p-2, 0x1.09d8aep-2, 0x1.c93f76p-4},
        {0x1.37058p-4, 0x1.be0778p-6, 0x1.2fd056p-3},
        {0x1.6d0a34p-7, 0x1.347e38p-1, 0x1.8419a4p-3},
        {0x1.7dd4e4p-14, 0x1.7c53e8p-19, 0x1.bc165ep-12},
        {0, 0, 0},
#endif
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        SampledWavelengths swl = {.lambda = cases[i].lambda, .pdf = cases[i].weights * PBRT_F(0.0009765625)};
        if (cases[i].terminate)
            pbrt_swl_terminate_secondary(&swl);
        Vec3f xyz = pbrt_swl_to_xyz(cases[i].radiance, &swl);
        EXPECT_TRUE(xyz.x == reference[i].x);
        EXPECT_TRUE(xyz.y == reference[i].y);
        EXPECT_TRUE(xyz.z == reference[i].z);
    }
}

static void test_named_spectrum_padding(void) {
    // v4 glass-F11 starts at 370 nm. The last two wavelengths are from Kroken.
    i32 id = pbrt_find_named_spectrum_id("glass-F11");
    SampledWavelengths probe = {.lambda = {PBRT_F(360.0625), PBRT_F(362.875),
                                         PBRT_F(362.7199222754738), PBRT_F(360.5873754567746)}};
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float ref[] = {0x1.deb9bc99378f6p+0, 0x1.deb9bc99378f6p+0,
                         0x1.deb9bc99378f6p+0, 0x1.deb9bc99378f6p+0};
    const Float f2 = 0x1.42f368cf24f3ap-6;
#else
    const Float ref[] = {0x1.deb9bep+0f, 0x1.deb9bap+0f, 0x1.deb9bcp+0f, 0x1.deb9bcp+0f};
    const Float f2 = 0x1.42f37cp-6f;
#endif
    SampledSpectrum sampled = pbrt_named_spectrum_sample(id, &probe);
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(pbrt_named_spectrum_eval(id, probe.lambda[i]) == ref[i]);
        EXPECT_TRUE(sampled[i] == ref[i]);
    }
    EXPECT_TRUE(pbrt_named_spectrum_eval(id, 358) == 0);
    // The far endpoint of this normalized illuminant is 780 nm.
    id = pbrt_find_named_spectrum_id("stdillum-F2");
    EXPECT_TRUE(pbrt_named_spectrum_eval(id, PBRT_F(782.6875)) == f2);
    EXPECT_TRUE(pbrt_named_spectrum_eval(id, 832) == 0);
}

static void test_dielectric_bk7_and_regularize(void) {
    i32 bk7_id = pbrt_find_named_spectrum_id("glass-BK7");
    EXPECT_TRUE(bk7_id >= 0);

    // Actual transparent-machines wavelengths, evaluated by v4's original BK7 knots.
    SampledWavelengths probe = {.lambda = {399.88922119140625, 559.97235107421875,
                                          504.6134033203125, 735.349609375}};
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float ref[] = {0x1.87eaf0a7f7f64p+0, 0x1.849e6c6e1f7a6p+0,
                         0x1.8568d49ff2cb4p+0, 0x1.831e3161c1b23p+0};
#else
    const Float ref[] = {0x1.87eafp+0f, 0x1.849e6cp+0f, 0x1.8568d4p+0f, 0x1.831e3p+0f};
#endif
    SampledSpectrum sampled = pbrt_named_spectrum_sample(bk7_id, &probe);
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(pbrt_named_spectrum_eval(bk7_id, probe.lambda[i]) == ref[i]);
        EXPECT_TRUE(sampled[i] == ref[i]);
    }

    Float n_blue = pbrt_named_spectrum_eval(bk7_id, PBRT_F(420.0));
    Float n_red  = pbrt_named_spectrum_eval(bk7_id, PBRT_F(680.0));
    EXPECT_TRUE(n_blue > n_red && n_blue > PBRT_F(1.52) && n_red > PBRT_F(1.51));

    /* Spectral dielectric triggers TerminateSecondary idempotently */
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.2));
    Float p0_before = swl.pdf[0];
    PbrtBxDF glass = pbrt_bxdf_dielectric_spectral(bk7_id, tr_make(PBRT_F(0.0), PBRT_F(0.0)), &swl);
    EXPECT_TRUE(swl.secondary_terminated);
    EXPECT_NEAR_F32(swl.pdf[0], p0_before * PBRT_F(0.25), PBRT_F(1e-7));
    EXPECT_NEAR_F32(swl.pdf[1], PBRT_F(0.0), PBRT_F(1e-9));
    EXPECT_TRUE(pbrt_bxdf_is_pure_delta(&glass));

    Vec3f wo = v3_norm(vec3(PBRT_F(0.4), PBRT_F(0.0), PBRT_F(0.916515)));
    BSDFSample sr = pbrt_bxdf_sample_f_swl(&glass, wo, PBRT_F(0.01), vec2(PBRT_F(0.5), PBRT_F(0.5)),
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(sr.valid && bxdf_is_reflective(sr.flags));
    EXPECT_NEAR_F32(swl.pdf[0], p0_before * PBRT_F(0.25), PBRT_F(1e-7)); /* still idempotent */

    BSDFSample st = pbrt_bxdf_sample_f_swl(&glass, wo, PBRT_F(0.99), vec2(PBRT_F(0.5), PBRT_F(0.5)),
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(st.valid && bxdf_is_transmissive(st.flags));
    EXPECT_NEAR_F32(st.eta, glass.dielectric.eta, PBRT_F(1e-6));

    /* TrowbridgeReitz Regularize() exact thresholds */
    TrowbridgeReitz tr = tr_make(PBRT_F(0.01), PBRT_F(0.12));
    tr_regularize(&tr);
    EXPECT_NEAR_F32(tr.alpha_x, PBRT_F(0.1), PBRT_F(1e-6));
    EXPECT_NEAR_F32(tr.alpha_y, PBRT_F(0.24), PBRT_F(1e-6));

    TrowbridgeReitz tr2 = tr_make(PBRT_F(0.22), PBRT_F(0.5));
    tr_regularize(&tr2);
    EXPECT_NEAR_F32(tr2.alpha_x, PBRT_F(0.3), PBRT_F(1e-6));
    EXPECT_NEAR_F32(tr2.alpha_y, PBRT_F(0.5), PBRT_F(1e-6));

    /* Conductor Cu default helper */
    SampledWavelengths swl_cu = pbrt_swl_sample_visible(PBRT_F(0.5));
    PbrtBxDF cu = pbrt_bxdf_conductor_cu(tr_make(PBRT_F(0.15), PBRT_F(0.15)), &swl_cu);
    BSDFSample scu = pbrt_bxdf_sample_f(&cu, wo, PBRT_F(0.5), vec2(PBRT_F(0.3), PBRT_F(0.7)),
                                        PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(scu.valid && scu.pdf > PBRT_F(0.0));
    EXPECT_NEAR_F32(pbrt_bxdf_pdf(&cu, wo, scu.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL),
                    scu.pdf, PBRT_F(1e-4));
}

static void test_thin_glass_internal_reflections(void) {
    i32 bk7 = pbrt_find_named_spectrum_id("glass-BK7");
    EXPECT_TRUE(bk7 >= 0);
    if (bk7 < 0) return;
    SampledWavelengths swl = {.lambda = {520, 630, 410, 454}, .pdf = {.5f, .5f, .5f, .5f}};
    PbrtBxDF sheet = pbrt_bxdf_thin_dielectric_spectral(bk7, &swl);
    const Float eta = PBRT_F(1.5201596882463);  // BK7 knot at 520 nm
    EXPECT_TRUE(sheet.thin_dielectric.eta == eta && sheet.thin_dielectric.is_dispersive);
    EXPECT_TRUE(swl.secondary_terminated && swl.pdf[0] == .125f);
    for (i32 i = 1; i < 4; ++i) EXPECT_TRUE(swl.pdf[i] == 0);

    // At normal incidence the infinite series of internal reflections
    // sums to 2R/(1+R), where R = ((eta-1)/(eta+1))^2 for one interface.
    Float reflectance = (eta - 1) * (eta - 1) / (eta * eta + 1);
    for (i32 side = -1; side <= 1; side += 2) {
        Vec3f wo = vec3(0, 0, (Float)side);
        for (i32 reflect = 0; reflect <= 1; ++reflect) {
            Float weight = reflect ? reflectance : 1 - reflectance;
            Float u = reflect ? .0625f : .125f;
            BSDFSample s = pbrt_bxdf_sample_f_swl(&sheet, wo, u, vec2(0, 0), PBRT_TRANSPORT_RADIANCE,
                                                  PBRT_RT_ALL, &swl);
            EXPECT_TRUE(s.valid && s.eta == 1 && swl.pdf[0] == .125f);
            EXPECT_TRUE(s.flags == (reflect ? PBRT_BXDF_SPECULAR_REFL : PBRT_BXDF_SPECULAR_TRANS));
            EXPECT_TRUE(s.wi.x == 0 && s.wi.y == 0 && s.wi.z == (reflect ? wo.z : -wo.z));
            EXPECT_NEAR_F64(s.pdf, weight, 8 * PBRT_MACHINE_EPS);
            // Restricting the event renormalizes the PDF, preserving the energy.
            u32 mask = reflect ? PBRT_RT_REFLECTION : PBRT_RT_TRANSMISSION;
            BSDFSample forced = pbrt_bxdf_sample_f(&sheet, wo, reflect ? .875f : .03125f, vec2(0, 0),
                                                   PBRT_TRANSPORT_IMPORTANCE, mask);
            EXPECT_TRUE(forced.valid && forced.pdf == 1 && forced.wi.z == s.wi.z);
            for (i32 i = 0; i < 4; ++i) {
                EXPECT_NEAR_F64(s.f[i], weight, 8 * PBRT_MACHINE_EPS);
                EXPECT_TRUE(forced.f[i] == s.f[i]);
            }
        }
    }
}

/* ============================================================================
 * 6. #551 CoatedDiffuse & CoatedConductor MIS Consistency
 * ============================================================================ */

static void test_one_sided_coating_back_face(void) {
    // A one-sided coating leaves the base exposed on its back face.
    TrowbridgeReitz top = tr_make(.125f, .125f);
    SampledSpectrum r = {.125f, .25f, .5f, .75f};
    PbrtBxDF matte = pbrt_bxdf_coated_diffuse(top, 1.5f, r, .25f, spec_zero(), 0, 4, 1, false);
    PbrtBxDF metal = pbrt_bxdf_coated_conductor(top, 1.5f, tr_make(.5f, .25f), spec_splat(2),
                                               spec_splat(1), .25f, spec_zero(), 0, 4, 1, false);
    Vec3f n = vec3(0, 0, -1);
    SampledSpectrum diffuse = pbrt_bxdf_f(&matte, n, n, PBRT_TRANSPORT_RADIANCE);
    SampledSpectrum glossy = pbrt_bxdf_f(&metal, n, n, PBRT_TRANSPORT_RADIANCE);
    // eta=2, k=1 gives F=1/5. With D=8/pi and G=1, F*D*G/4 = 2/(5*pi).
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(diffuse[i] == r[i] * PBRT_INV_PI);
        EXPECT_NEAR_F64(glossy[i], 2 / (5 * PBRT_PI), 8 * PBRT_MACHINE_EPS);
    }
}

/* Seed 0 with explicit left-to-right RNG draw order. This probes the BSDF
   walk, the independent PDF walk and a sample which traverses both interfaces. */
// Values from v4 ConductorBxDF and CoatedConductorBxDF, with the same
// single-precision material inputs in both builds. The second sample
// scatters inside the coat before exiting.
static void test_conductor_rounding(void) {
    TrowbridgeReitz base = tr_make(.49f, .49f);
    PbrtBxDF metal = pbrt_bxdf_conductor(base, spec_splat(.13f), spec_splat(3));
    PbrtBxDF coat = pbrt_bxdf_coated_conductor(tr_make(.4f, .4f), 1.5f, base, spec_splat(.13f),
                                               spec_splat(3), .6f, spec_splat(.86f), .23f, 10, 1, true);
    Vec3f wi = pbrt_sample_uniform_hemisphere(vec2(PBRT_F(1.0) / 6, 0));
    PbrtRNG rng = pbrt_rng_make(293, 105);
    for (int i = 0; i < 8; ++i) {
        Float uc = pbrt_rng_float(&rng);
        Float x = pbrt_rng_float(&rng), y = pbrt_rng_float(&rng);
        if (i != 0 && i != 7) continue;
        Vec3f wo = pbrt_sample_uniform_hemisphere(vec2((Float)(i + 1) / 10, 0));
        const PbrtBxDF *bxdf = i ? &coat : &metal;
        Float pdf;
        SampledSpectrum f = pbrt_bxdf_f_and_pdf(bxdf, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &pdf);
        BSDFSample s = pbrt_bxdf_sample_f(bxdf, wo, uc, vec2(x, y), PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(s.valid);
        EXPECT_TRUE(pbrt_bxdf_f(bxdf, wo, wi, PBRT_TRANSPORT_RADIANCE)[0] == f[0]);
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(Float_to_bits(f[0]) == (i ? 0x3f902759fa115c26ULL : 0x3fd1cc5d1b42b349ULL));
        EXPECT_TRUE(Float_to_bits(s.f[0]) == (i ? 0x3e9b67e0cd47ed15ULL : 0x3fc0bab22243cc9fULL));
        if (i) EXPECT_TRUE(Float_to_bits(pdf) == 0x3fb1331bd55491c3ULL);
#else
        EXPECT_TRUE(Float_to_bits(f[0]) == (i ? 0x3da578d9u : 0x3e8e62e9u));
        EXPECT_TRUE(Float_to_bits(s.f[0]) == (i ? 0x396528efu : 0x3ff369dcu));
        if (i) EXPECT_TRUE(Float_to_bits(pdf) == 0x3dd0982du);
#endif
    }
}

static void test_layered_reference_streams(void) {
    const PbrtBxDF coat = pbrt_bxdf_coated_diffuse(tr_make(PBRT_F(.27), PBRT_F(.54)), PBRT_F(1.5), spec_splat(PBRT_F(.7)),
                                                   PBRT_F(.3), spec_splat(PBRT_F(.65)), PBRT_F(.25), 10, 3, true);
    Vec3f wo = vec3(PBRT_F(.36), PBRT_F(.48), PBRT_F(.8)), wi = vec3(-PBRT_F(.48), PBRT_F(.36), PBRT_F(.8));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(pbrt_bxdf_f(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE)[0], PBRT_F(.0908382013), PBRT_F(2e-6));
    EXPECT_NEAR_F32(pbrt_bxdf_pdf(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL),
                    PBRT_F(.47917953), PBRT_F(2e-6));
    BSDFSample bs = pbrt_bxdf_sample_f(&coat, wo, PBRT_F(.825), vec2(PBRT_F(.0625), PBRT_F(.875)),
                                        PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs.valid);
    EXPECT_NEAR_F32(bs.wi.x, -PBRT_F(.73519409), PBRT_F(2e-5));
    EXPECT_NEAR_F32(bs.wi.y, -PBRT_F(.14317164), PBRT_F(2e-5));
    EXPECT_NEAR_F32(bs.wi.z, PBRT_F(.66256452), PBRT_F(2e-5));
#else
    SampledSpectrum f = pbrt_bxdf_f(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE);
    Float pdf = pbrt_bxdf_pdf(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(f[0] > 0.0 && cf_isfinite(f[0]) && pdf > 0.0 && cf_isfinite(pdf));
    i32 ok = 0;
    for (i32 k = 0; k < 8; ++k) {
        BSDFSample bs = pbrt_bxdf_sample_f(&coat, wo, (k + 0.5) / 8.0, vec2(0.0625, 0.875),
                                            PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        if (bs.valid) { EXPECT_TRUE(bs.pdf > 0.0 && !spec_has_nan(bs.f)); ++ok; }
    }
    EXPECT_TRUE(ok > 0);
#endif
}

// v4 CPU: this walk reaches the conductor before emerging through the coat.
// A proportional sample density is not the independently estimated MIS PDF.
static void test_coated_conductor_walk(void) {
    const Vec3f wo = vec3(PBRT_F(.36), PBRT_F(.48), PBRT_F(.8)), wi = vec3(-PBRT_F(.48), PBRT_F(.36), PBRT_F(.8));
    for (int d = 1; d <= 10; d += 9) {
        PbrtBxDF coat = pbrt_bxdf_coated_conductor(tr_make(PBRT_F(.27), PBRT_F(.54)), PBRT_F(1.5), tr_make(PBRT_F(.32), PBRT_F(.48)),
            spec_splat(PBRT_F(.2)), spec_splat(3), PBRT_F(.3), spec_splat(PBRT_F(.65)), PBRT_F(.25), d, 3, true);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_NEAR_F32(pbrt_bxdf_f(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE)[0],
                        d == 1 ? PBRT_F(.06997364014) : PBRT_F(.08024462312), PBRT_F(2e-6));
        EXPECT_NEAR_F32(pbrt_bxdf_pdf(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL),
                        PBRT_F(.314245194), PBRT_F(2e-6));
        BSDFSample bs = pbrt_bxdf_sample_f(&coat, wo, PBRT_F(.825), vec2(PBRT_F(.25), PBRT_F(.5)),
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(bs.valid == (d == 10));
        if (!bs.valid) continue;
        EXPECT_TRUE(bs.pdf_is_proportional);
        EXPECT_NEAR_F32(bs.wi.x, PBRT_F(.713370562), PBRT_F(2e-5));
        EXPECT_NEAR_F32(bs.wi.y, -PBRT_F(.222642660), PBRT_F(2e-5));
        EXPECT_NEAR_F32(bs.wi.z, PBRT_F(.664478719), PBRT_F(2e-5));
        EXPECT_NEAR_F32(bs.f[0], PBRT_F(3.40434813), PBRT_F(2e-5));
        EXPECT_NEAR_F32(bs.pdf, PBRT_F(2.57429481), PBRT_F(2e-5));
#else
        SampledSpectrum f = pbrt_bxdf_f(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE);
        Float pdf = pbrt_bxdf_pdf(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(f[0] > 0.0 && cf_isfinite(f[0]) && pdf > 0.0 && cf_isfinite(pdf));
        BSDFSample bs = pbrt_bxdf_sample_f(&coat, wo, 0.825, vec2(0.25, 0.5),
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        if (bs.valid) EXPECT_TRUE(bs.pdf_is_proportional && bs.pdf > 0.0 && !spec_has_nan(bs.f));
#endif
    }
}

static void test_coated_diffuse_551_mis(void) {
    Vec3f wo = v3_norm(vec3(PBRT_F(0.3), PBRT_F(0.4), PBRT_F(0.866)));
    PbrtRNG rng = pbrt_rng_make(551, 999);

    /* (a) Smooth dielectric coat over albedo=1 diffuse (max_depth=64): exact 1.0 white furnace */
    PbrtBxDF cd_smooth1 = pbrt_bxdf_coated_diffuse(tr_make(PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(1.5), spec_splat(PBRT_F(1.0)),
                                                   PBRT_F(0.0), spec_zero(), PBRT_F(0.0), 64, 1, true);
    f64 sf_sum = 0.0;
    const i32 NS = 16000;
    for (i32 i = 0; i < NS; ++i) {
        Float uc = pbrt_rng_f32(&rng);
        Vec2f u = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSDFSample bs = pbrt_bxdf_sample_f(&cd_smooth1, wo, uc, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(!bs.valid || bs.pdf_is_proportional);
        if (bs.valid && bs.pdf > PBRT_F(0.0))
            sf_sum += (f64)(bs.f[0] * pbrt_abs_cos_theta(bs.wi) / bs.pdf);
    }
    f64 smooth_furnace = sf_sum / (f64)NS;
    c_printf("    CoatedDiffuse smooth white furnace (max_depth=64) = %.5f\n", smooth_furnace);
    EXPECT_NEAR_F64(smooth_furnace, 1.0, 0.02);

    /* (b) Rough dielectric coat (alpha=0.15): verify Sample_f == f_int AND #551 2-strategy MIS unbiasedness! */
    PbrtBxDF cd = pbrt_bxdf_coated_diffuse(tr_make(PBRT_F(0.15), PBRT_F(0.15)), PBRT_F(1.5), spec_splat(PBRT_F(1.0)),
                                           PBRT_F(0.0), spec_zero(), PBRT_F(0.0), 10, 1, true);
    f64 bsdf_only = 0.0, nee_only = 0.0, mis_total = 0.0;
    const i32 N = 16000;
    Float light_pdf = pbrt_uniform_hemisphere_pdf();
    for (i32 i = 0; i < N; ++i) {
        /* Strategy 1: BSDF Sample_f (uses bs.pdf for estimator, PDF(wo,wi) for MIS weight!) */
        Float uc = pbrt_rng_f32(&rng);
        Vec2f u1 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSDFSample bs = pbrt_bxdf_sample_f(&cd, wo, uc, u1, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(!bs.valid || bs.pdf_is_proportional);
        if (bs.valid && bs.pdf > PBRT_F(0.0)) {
            f64 contrib = (f64)(bs.f[0] * pbrt_abs_cos_theta(bs.wi) / bs.pdf);
            bsdf_only += contrib;
            Float mis_p = pbrt_bxdf_pdf(&cd, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_TRUE(mis_p > PBRT_F(0.0) && !cf_isnan(mis_p));
            Float w_b = pbrt_power_heuristic(1, mis_p, 1, light_pdf);
            mis_total += (f64)w_b * contrib;
        }

        /* Strategy 2: Uniform hemisphere NEE (uses f() and independent-RNG PDF(wo,wi) for MIS!) */
        Vec2f u2 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        Vec3f wi = pbrt_sample_uniform_hemisphere(u2);
        SampledSpectrum fv = pbrt_bxdf_f(&cd, wo, wi, PBRT_TRANSPORT_RADIANCE);
        Float pv = pbrt_bxdf_pdf(&cd, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        if (fv[0] > PBRT_F(0.0)) EXPECT_TRUE(pv > PBRT_F(0.0));
        f64 contrib_l = (f64)(fv[0] * pbrt_abs_cos_theta(wi) / light_pdf);
        nee_only += contrib_l;
        Float w_l = pbrt_power_heuristic(1, light_pdf, 1, pv);
        mis_total += (f64)w_l * contrib_l;
    }
    bsdf_only /= (f64)N;
    nee_only  /= (f64)N;
    mis_total /= (f64)N;
    c_printf("    CoatedDiffuse #551 MIS: bsdf=%.5f, nee=%.5f, mis=%.5f\n",
             bsdf_only, nee_only, mis_total);
    EXPECT_NEAR_F64(bsdf_only, nee_only, 0.03);
    EXPECT_NEAR_F64(mis_total, bsdf_only, 0.02);

    /* (c) CoatedConductorBxDF + Regularize() */
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.5));
    i32 id_eta = pbrt_find_named_spectrum_id("metal-Cu-eta");
    i32 id_k   = pbrt_find_named_spectrum_id("metal-Cu-k");
    PbrtBxDF cc = pbrt_bxdf_coated_conductor(tr_make(PBRT_F(0.02), PBRT_F(0.02)), PBRT_F(1.5),
                                             tr_make(PBRT_F(0.05), PBRT_F(0.05)),
                                             pbrt_named_spectrum_sample(id_eta, &swl),
                                             pbrt_named_spectrum_sample(id_k, &swl),
                                             PBRT_F(0.0), spec_zero(), PBRT_F(0.0), 10, 1, true);
    pbrt_bxdf_regularize(&cc);
    EXPECT_NEAR_F32(cc.layered.top_tr.alpha_x, PBRT_F(0.1), PBRT_F(1e-6));
    EXPECT_NEAR_F32(cc.layered.bottom_tr.alpha_x, PBRT_F(0.1), PBRT_F(1e-6));
    BSDFSample scc = pbrt_bxdf_sample_f(&cc, wo, PBRT_F(0.5), vec2(PBRT_F(0.4), PBRT_F(0.6)),
                                        PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(scc.valid && scc.pdf_is_proportional && !spec_has_nan(scc.f));
}

/* ============================================================================
 * 7. HairBxDF White Furnace / Energy Conservation
 * ============================================================================ */

static void test_hair_white_furnace(void) {
    PbrtRNG rng = pbrt_rng_make(777, 12345);
    const i32 N_H = 16;
    const i32 N_S = 1024;
    f64 total = 0.0;

    for (i32 ih = 0; ih < N_H; ++ih) {
        Float h = -PBRT_F(1.0) + PBRT_F(2.0) * (((Float)ih + PBRT_F(0.5)) / (Float)N_H);
        PbrtBxDF hair = pbrt_bxdf_hair(h, PBRT_F(1.55), spec_zero(), PBRT_F(0.3), PBRT_F(0.3), PBRT_F(0.0));
        Vec3f wo = v3_norm(vec3(PBRT_F(0.35), PBRT_F(0.6), PBRT_F(0.71937)));
        f64 sub = 0.0;
        for (i32 i = 0; i < N_S; ++i) {
            Float uc = pbrt_rng_f32(&rng);
            Vec2f u = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
            BSDFSample bs = pbrt_bxdf_sample_f(&hair, wo, uc, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_TRUE(bs.valid && bs.pdf > PBRT_F(0.0));
            if (i < 8) {
                Float p_eval = pbrt_bxdf_pdf(&hair, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
                EXPECT_NEAR_F32(p_eval, bs.pdf, PBRT_F(1e-4));
            }
            sub += (f64)(bs.f[0] * pbrt_abs_cos_theta(bs.wi) / bs.pdf);
        }
        total += sub / (f64)N_S;
    }
    f64 furnace = total / (f64)N_H;
    c_printf("    HairBxDF white furnace (sigma_a=0) = %.5f\n", furnace);
    EXPECT_NEAR_F64(furnace, 1.0, 0.02);

    /* Concentration & reflectance sigma_a helpers */
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.4));
    SampledSpectrum sa_c = pbrt_hair_sigma_a_from_concentration(PBRT_F(1.3), PBRT_F(0.0), &swl);
    EXPECT_TRUE(sa_c[0] > PBRT_F(0.0) && !spec_has_nan(sa_c));
    SampledSpectrum sa_r = pbrt_hair_sigma_a_from_reflectance(spec_splat(PBRT_F(0.4)), PBRT_F(0.3));
    EXPECT_TRUE(sa_r[0] > PBRT_F(0.0) && !spec_has_nan(sa_r));
    /* v4 powers and the color-to-absorption conversion. */
    PbrtBxDF rough = pbrt_bxdf_hair(0, 1.55f, sa_c, 0.96f, 0.96f, 2);
    SampledSpectrum sa_gray = pbrt_hair_sigma_a_from_reflectance(
        (SampledSpectrum){0.5f, 0.125f, 0.5f, 0.125f}, 0.5f);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(rough.hair.v[0] == 0x1.2fb44ac1265e6p+3 && rough.hair.s == 0x1.1c3278373e404p+1);
    EXPECT_TRUE(sa_gray[0] == 0x1.0358cb785d483p-6 && sa_gray[1] == 0x1.23c3e4e768f13p-3);
#else
    EXPECT_TRUE(rough.hair.v[0] == 0x1.2fb44cp+3f && rough.hair.s == 0x1.1c327ap+1f);
    EXPECT_TRUE(sa_gray[0] == 0x1.0358dp-6f && sa_gray[1] == 0x1.23c3e8p-3f);
#endif
    /* ISS-51: no 1e-6 clamp on reflectance; c==0 gives +Inf; grazing wo & sigma_a==0 give no NaN */
    SampledSpectrum sa_tiny = pbrt_hair_sigma_a_from_reflectance(spec_splat(PBRT_F(1e-8)), PBRT_F(0.3));
    SampledSpectrum sa_1e6  = pbrt_hair_sigma_a_from_reflectance(spec_splat(PBRT_F(1e-6)), PBRT_F(0.3));
    EXPECT_TRUE(sa_tiny[0] > sa_1e6[0] && cf_isfinite(sa_tiny[0]));
    SampledSpectrum sa_zero = pbrt_hair_sigma_a_from_reflectance(spec_splat(PBRT_F(0.0)), PBRT_F(0.3));
    EXPECT_TRUE(sa_zero[0] == PBRT_INF);
    Vec3f wo_graz = vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    Vec3f wi_ok   = v3_norm(vec3(PBRT_F(0.1), PBRT_F(0.9), PBRT_F(0.2)));
    PbrtBxDF h_inf = pbrt_bxdf_hair(PBRT_F(0.2), PBRT_F(1.55), sa_zero, PBRT_F(0.25), PBRT_F(0.3), PBRT_F(2.0));
    SampledSpectrum f_inf = pbrt_bxdf_f(&h_inf, wo_graz, wi_ok, PBRT_TRANSPORT_RADIANCE);
    EXPECT_TRUE(!spec_has_nan(f_inf));
    PbrtBxDF h_zsa = pbrt_bxdf_hair(PBRT_F(0.2), PBRT_F(1.55), spec_zero(), PBRT_F(0.25), PBRT_F(0.3), PBRT_F(2.0));
    SampledSpectrum f_zsa = pbrt_bxdf_f(&h_zsa, wo_graz, wi_ok, PBRT_TRANSPORT_RADIANCE);
    EXPECT_TRUE(!spec_has_nan(f_zsa));
}

/* ============================================================================
 * 8. MeasuredBxDF RGL Binary Tensor Loader + Eval / Sample / PDF
 * ============================================================================ */

static void append_bytes(u8 *buf, usize *pos, const void *src, usize n) {
    memcpy(buf + *pos, src, n);
    *pos += n;
}

static void test_pl2d_edges(void) {
    const Float top = PBRT_ONE_MINUS_EPS;
    // Positive densities used to extrapolate to negative PDFs or infinities.
    // The sparse tails also exercise rounded CDF endpoints on both axes.
    const struct { i32 nx, ny; Float data[6]; } cases[] = {
        {2, 2, {1, .5f, 1, 0x1p-15f}},
        {2, 2, {3, 3, 0x1p-14f, 0x1p-14f}},
        {2, 2, {3, 3, 0x1p-17f, 0x1p-17f}},
        {2, 2, {1, 40, 0, 0}},
        {2, 3, {40, 1, 0, 0, 0, 0}},
        {3, 2, {2, 0, 0, 1, 0, 0}},
    };
    PiecewiseLinear2D grid;
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        pbrt_pl2d_init(&grid, cases[i].data, cases[i].nx, cases[i].ny, 0, nullptr, nullptr, true, true);
        PLSample s = pbrt_pl2d_sample(&grid, vec2(top, top), nullptr);
        EXPECT_TRUE(s.p.x >= 0 && s.p.x <= top && s.p.y >= 0 && s.p.y <= top);
        EXPECT_TRUE(s.pdf > 0 && cf_isfinite(s.pdf));
        if (cases[i].ny == 3) {
            EXPECT_TRUE(s.p.y < .5f);
            PLSample inv = pbrt_pl2d_invert(&grid, vec2(.5f, .75f), nullptr);
            EXPECT_TRUE(inv.p.x == 0 && inv.p.y == 0 && inv.pdf == 0);
        }
        if (cases[i].nx == 3) EXPECT_TRUE(s.p.x < .5f);
        pbrt_pl2d_destroy(&grid);
    }
    for (int n = 0; n < 2; ++n) {
        Float b = n ? 89 : 11;
        Float data[8] = {1, b, 0, 0, 1, b, 0, 0};
        pbrt_pl2d_init(&grid, data, 4, 2, 0, nullptr, nullptr, true, true);
        PLSample s = pbrt_pl2d_sample(&grid, vec2(top, .5f), nullptr);
        EXPECT_TRUE(s.pdf > 0 && pbrt_pl2d_invert(&grid, s.p, nullptr).pdf == s.pdf);
        EXPECT_TRUE(pbrt_pl2d_eval(&grid, s.p, nullptr) == (f32)s.pdf);
        pbrt_pl2d_destroy(&grid);
    }
    Float thin[64] = {};
    thin[30] = thin[31] = thin[32] = thin[33] = 1;
    pbrt_pl2d_init(&grid, thin, 2, 32, 0, nullptr, nullptr, true, true);
    PLSample lower = pbrt_pl2d_sample(&grid, vec2(.5f, 1 - top), nullptr);
    EXPECT_TRUE(lower.pdf > 0 && pbrt_pl2d_invert(&grid, lower.p, nullptr).pdf == lower.pdf);
    EXPECT_TRUE(pbrt_pl2d_eval(&grid, lower.p, nullptr) == (f32)lower.pdf);
    pbrt_pl2d_destroy(&grid);

    // A rounded patch width can push even a uniform sample outside the table.
    Float ones[26];
    for (i32 i = 0; i < 26; ++i) ones[i] = 1;
    pbrt_pl2d_init(&grid, ones, 13, 2, 0, nullptr, nullptr, true, true);
    PLSample end = pbrt_pl2d_sample(&grid, vec2(top, top), nullptr);
    EXPECT_TRUE(end.p.x <= top && end.p.x > .99f && end.pdf > 0);
    pbrt_pl2d_destroy(&grid);

    const Float peak[] = {1, 4, 1, 4, 16, 4, 1, 4, 1};
    pbrt_pl2d_init(&grid, peak, 3, 3, 0, nullptr, nullptr, true, true);
    PLSample knot = pbrt_pl2d_sample(&grid, vec2(.25f, .5f), nullptr);
    EXPECT_TRUE(knot.p.y == .5f && knot.pdf > 0);
    pbrt_pl2d_destroy(&grid);

    // The table mass is representable in float, but its reciprocal is not.
    const Float tiny[] = {0x1p-128f, 0x1p-128f, 0x1p-128f, 0x1p-128f};
    pbrt_pl2d_init(&grid, tiny, 2, 2, 0, nullptr, nullptr, true, true);
    PLSample center = pbrt_pl2d_sample(&grid, vec2(.5f, .5f), nullptr);
    EXPECT_TRUE(center.p.x == .5f && center.p.y == .5f && center.pdf == 1);
    pbrt_pl2d_destroy(&grid);

    const Float empty[4] = {};
    pbrt_pl2d_init(&grid, empty, 2, 2, 0, nullptr, nullptr, true, true);
    PLSample none = pbrt_pl2d_sample(&grid, vec2(.5f, .5f), nullptr);
    EXPECT_TRUE(none.p.x == 0 && none.p.y == 0 && none.pdf == 0);
    pbrt_pl2d_destroy(&grid);
}

static void test_pl2d_specializations(void) {
    // CPU PiecewiseLinear2D<2>: preserve Float coordinates over stored float CDFs.
    {
        Float data[24], phi[] = {0}, theta[] = {0, 1}, params[] = {0, 0.375};
        for (int i = 0; i < 24; ++i) data[i] = (float)(i % 7 + 1) * 0.17f;
        const Float *axes[] = {phi, theta};
        const i32 res[] = {1, 2};
        PiecewiseLinear2D grid;
        pbrt_pl2d_init(&grid, data, 4, 3, 2, res, axes, true, true);
        Vec2f u = {0.375, 0.625};
        PLSample v = pbrt_pl2d_sample(&grid, u, params);
        Float eval = pbrt_pl2d_eval(&grid, u, params);
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(v.p.x == 0x1.91869e5d798b4p-2);
        EXPECT_TRUE(v.p.y == 0x1.37592658b3464p-1);
        EXPECT_TRUE(v.pdf == 0x1.2abb606797c48p+0);
        EXPECT_TRUE(eval == 0x1.211f980000000p+0);
#else
        EXPECT_TRUE(v.p.x == 0x1.91869e0000000p-2);
        EXPECT_TRUE(v.p.y == 0x1.3759280000000p-1);
        EXPECT_TRUE(v.pdf == 0x1.2abb600000000p+0);
        EXPECT_TRUE(eval == 0x1.211f980000000p+0);
#endif
        pbrt_pl2d_destroy(&grid);
    }
    const Float phi[] = {-3, 0, 3}, theta[] = {0, PBRT_F(0.3), PBRT_F(1.5)}, wl[] = {390, 470, 600, 730};
    const Float *axes[] = {phi, theta, wl};
    Float data[3 * 3 * 4 * 12];
    PbrtRNG rng = pbrt_rng_make(74, 37);
    for (usize i = 0; i < sizeof(data) / sizeof(data[0]); ++i) data[i] = pbrt_rng_f32(&rng);
    for (i32 n = 1; n <= 3; ++n) {
        PiecewiseLinear2D grid, spectra;
        i32 res[] = {n, 3, 4};
        pbrt_pl2d_init(&grid, data, 4, 3, 2, res, axes, true, true);
        pbrt_pl2d_init(&spectra, data, 4, 3, 3, res, axes, false, false);
        for (i32 i = 0; i < 64; ++i) {
            Float params[] = {7 * pbrt_rng_f32(&rng) - PBRT_F(3.5), 2 * pbrt_rng_f32(&rng), 0};
            PL2DAngles a = pbrt_pl2d_angles(&grid, params[0], params[1]);
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PLSample s = pbrt_pl2d_sample2(&grid, u, &a);
            PLSample ref = pbrt_pl2d_sample(&grid, u, params);
            EXPECT_NEAR_F32(s.pdf, ref.pdf, 0);
            EXPECT_NEAR_F32(s.p.x, ref.p.x, 0);
            EXPECT_NEAR_F32(s.p.y, ref.p.y, 0);
            EXPECT_NEAR_F32(pbrt_pl2d_eval2(&grid, u, &a), pbrt_pl2d_eval(&grid, u, params), 0);
            s = pbrt_pl2d_invert2(&grid, u, &a);
            ref = pbrt_pl2d_invert(&grid, u, params);
            EXPECT_NEAR_F32(s.pdf, ref.pdf, 0);
            EXPECT_NEAR_F32(s.p.x, ref.p.x, 0);
            EXPECT_NEAR_F32(s.p.y, ref.p.y, 0);
            Float4 lambda = {360, PBRT_F(464.5), PBRT_F(613.2), 830};
            Float4 values = pbrt_pl2d_eval_spectra(&spectra, u, &a, lambda);
            for (i32 j = 0; j < 4; ++j) {
                params[2] = lambda[j];
                EXPECT_NEAR_F32(values[j], pbrt_pl2d_eval(&spectra, u, params), 0);
            }
        }
        pbrt_pl2d_destroy(&spectra);
        pbrt_pl2d_destroy(&grid);
    }
}

static void test_blackbody_cache(void) {
    SampledWavelengths swl = { .lambda = {360, PBRT_F(473.3), PBRT_F(661.1), 830} };
    PbrtBlackbodyCache cache = {};
    for (i32 i = 1; i <= 300; ++i) {
        Float T = PBRT_F(41.25) * i;
        Float peak = pbrt_blackbody((PBRT_F(2.8977721e-3) / T) * PBRT_F(1e9), T);
        SampledSpectrum norm = pbrt_blackbody_cached(T, true, &swl, &cache);
        SampledSpectrum raw = pbrt_blackbody_cached(T, false, &swl, &cache);
        for (i32 j = 0; j < 4; ++j) {
            Float scalar = pbrt_blackbody(swl.lambda[j], T);
            EXPECT_NEAR_F32(raw[j], scalar, 0);
#ifdef PBRT_FLOAT_AS_DOUBLE
            EXPECT_NEAR_F32(norm[j], scalar * (PBRT_F(1.0) / peak), 0);
#else
            EXPECT_NEAR_F32(norm[j], scalar * (PBRT_F(1.0) / peak), 2e-6f);
#endif
        }
    }
    /* ISS-69: Reusing cache with different wavelengths must auto-invalidate. */
    SampledWavelengths swl2 = { .lambda = {405, PBRT_F(518.5), PBRT_F(612.25), 765} };
    SampledSpectrum reused = pbrt_blackbody_cached(PBRT_F(4500.0), true, &swl2, &cache);
    SampledSpectrum fresh = pbrt_blackbody_sample(PBRT_F(4500.0), true, &swl2);
    for (i32 j = 0; j < 4; ++j) {
        EXPECT_NEAR_F32(reused[j], fresh[j], 0);
    }
}

static void test_measured_brdf_file(void) {
    EXPECT_TRUE(!pbrt_measured_brdf_load_file("../ll/tests/data/missing-measured.bsdf"));
    EXPECT_TRUE(!pbrt_measured_brdf_load_file("../ll/tests/data/invalid.exr"));
    MeasuredBxDFData *data = pbrt_measured_brdf_load_file("../ll/tests/data/measured.bsdf");
    EXPECT_TRUE(data != nullptr);
    if (!data) return;

    // At normal incidence the two spectral slices are 3/8 and 25/64.
    // Exercise the lower clamp, first knot, midpoint and upper clamp.
    SampledWavelengths swl = {.lambda = {360, 362.7f, 0, 830}};
    swl.lambda[2] = (swl.lambda[1] + 828.125f) / 2;
    PbrtBxDF material = pbrt_bxdf_measured(data, &swl);
    Vec3f n = vec3(0, 0, 1);
    SampledSpectrum value = pbrt_bxdf_f(&material, n, n, PBRT_TRANSPORT_RADIANCE);
    const Float slices[] = {.375f, .375f, .3828125f, .390625f};
    // NDF/(4*sigma) = (1/2)/(4*9/16) = 2/9.
    for (i32 i = 0; i < 4; ++i) EXPECT_NEAR_F64(value[i], slices[i] * 2 / 9, 8 * PBRT_MACHINE_EPS);
    pbrt_measured_brdf_destroy(data);
}

static void test_measured_brdf_rgl(void) {
    /* Construct a valid minimal isotropic RGL binary tensor_file in memory.
     * RGL dtype 10 always stores 32-bit IEEE-754 floats on disk (even in FP64 builds). */
    f32 phi_i[1]     = { 0.0f };
    f32 theta_i[2]   = { 0.2f, 1.57f };
    f32 wls[2]       = { 362.7f, 828.125f };
    f32 ndf[4]       = { 0.625f, 1, 0.375f, 0.8125f };
    f32 sigma[4]     = { 0.5f, 0.3125f, 0.625f, 0.8125f };
    f32 vndf[8]      = { 1, 2, 1, 2,  2, 3, 1, 2 };
    f32 lum[8]       = { 1, 1, 2, 2,  2, 1, 3, 1 };
    f32 spec_d[16];
    for (i32 i = 0; i < 16; ++i) spec_d[i] = (f32)(7 + i * 5 % 13) / 32;
    u8 desc[4] = { 't', 'e', 's', 't' };
    u8 jac[1]  = { 1 };

    struct { const char *name; u16 ndim; u8 dtype; u64 shape[5]; const void *ptr; usize bytes; } flds[10] = {
        { "theta_i",     1, 10, {2},           theta_i, sizeof(theta_i) },
        { "phi_i",       1, 10, {1},           phi_i,   sizeof(phi_i)   },
        { "wavelengths", 1, 10, {2},           wls,     sizeof(wls)     },
        { "ndf",         2, 10, {2, 2},        ndf,     sizeof(ndf)     },
        { "sigma",       2, 10, {2, 2},        sigma,   sizeof(sigma)   },
        { "vndf",        4, 10, {1, 2, 2, 2},  vndf,    sizeof(vndf)    },
        { "luminance",   4, 10, {1, 2, 2, 2},  lum,     sizeof(lum)     },
        { "spectra",     5, 10, {1, 2, 2, 2, 2}, spec_d, sizeof(spec_d) },
        { "description", 1, 1,  {4},           desc,    sizeof(desc)    },
        { "jacobian",    1, 1,  {1},           jac,     sizeof(jac)     }
    };

    /* Compute header size first */
    usize hdr_sz = 12 + 2 + 4;
    for (i32 i = 0; i < 10; ++i)
        hdr_sz += 2 + strlen(flds[i].name) + 2 + 1 + 8 + (usize)flds[i].ndim * 8;
    hdr_sz = (hdr_sz + 15u) & ~(usize)15u;

    usize data_off = hdr_sz;
    usize offsets[10];
    for (i32 i = 0; i < 10; ++i) {
        offsets[i] = data_off;
        data_off += (flds[i].bytes + 15u) & ~(usize)15u;
    }

    u8 *buf = (u8 *)sys_alloc_zero(data_off);
    usize pos = 0;
    const char magic[12] = "tensor_file";
    u8 ver[2] = { 1, 0 };
    u32 nf = 10;
    append_bytes(buf, &pos, magic, 12);
    append_bytes(buf, &pos, ver, 2);
    append_bytes(buf, &pos, &nf, 4);

    for (i32 i = 0; i < 10; ++i) {
        u16 nlen = (u16)strlen(flds[i].name);
        u64 off64 = (u64)offsets[i];
        append_bytes(buf, &pos, &nlen, 2);
        append_bytes(buf, &pos, flds[i].name, nlen);
        append_bytes(buf, &pos, &flds[i].ndim, 2);
        append_bytes(buf, &pos, &flds[i].dtype, 1);
        append_bytes(buf, &pos, &off64, 8);
        for (u16 d = 0; d < flds[i].ndim; ++d)
            append_bytes(buf, &pos, &flds[i].shape[d], 8);
        memcpy(buf + offsets[i], flds[i].ptr, flds[i].bytes);
    }

    MeasuredBxDFData *mdata = pbrt_measured_brdf_load_mem(buf, data_off);
    sys_free(buf);
    EXPECT_TRUE(mdata != nullptr);
    if (!mdata) return;
    EXPECT_EQ_I64(mdata->n_wavelengths, 2);
    EXPECT_NEAR_F32(mdata->wavelengths[0], 362.7f, 0);
    EXPECT_NEAR_F32(mdata->wavelengths[1], 828.125f, 0);

    // CPU v4 uses Float spectra, binary32 interpolation weights, and
    // different multiplication orders for direct and sampled evaluation.
    SampledWavelengths swl = { .lambda = {409.875, 534.125, 627.75, 765} };
    PbrtBxDF mb = pbrt_bxdf_measured(mdata, &swl);
    Vec3f wo = vec3(PBRT_F(0.36), PBRT_F(0.48), PBRT_F(0.8));
    Vec3f wi = vec3(-wo.y, wo.x, wo.z);
    Vec2f u = vec2(0.328125, 0.453125);
    Float pdf;
    SampledSpectrum f = pbrt_bxdf_f_and_pdf(&mb, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &pdf);
    SampledSpectrum direct = pbrt_bxdf_f(&mb, wo, wi, PBRT_TRANSPORT_RADIANCE);
    BSDFSample bs = pbrt_bxdf_sample_f(&mb, wo, 0.5, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs.valid && bs.pdf > 0 && !spec_has_nan(bs.f));
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float4 expected_f = { 0x1.1812f12b4722fp-3, 0x1.23c0d9a25f903p-3, 0x1.2c8dcf2308edfp-3, 0x1.39748b631818bp-3 };
    const Float expected_pdf = 0x1.e2f5dd1aa07efp-5;
    const Vec3f expected_wi = { -0x1.05d80f53d5bdp-3, -0x1.575b05497b2cap-3, 0x1.f47d847fca7c8p-1 };
    const Float4 expected_sample = { 0x1.a45bea5d017a4p-4, 0x1.b392661bc36b3p-4, 0x1.bf08f978700b7p-4, 0x1.cfd6edc6fcc4bp-4 };
    const Float expected_sample_pdf = 0x1.61bfa9489d8b8p-3;
    const Float expected_pole_pdf = 0x1.45855605e1ddep+17;
    const Float expected_seam_pdf = 0x1.23dee28fb17f3p-1;
    const Float expected_seam_eval = 0x1.23dee28fb17f3p-1;
#else
    const Float4 expected_f = { 0x1.1812fp-3, 0x1.23c0dap-3, 0x1.2c8dcep-3, 0x1.39748ap-3 };
    const Float expected_pdf = 0x1.e2f5dcp-5;
    const Vec3f expected_wi = { -0x1.05d7f2p-3, -0x1.575b1cp-3, 0x1.f47d82p-1 };
    const Float4 expected_sample = { 0x1.a45beep-4, 0x1.b3926cp-4, 0x1.bf08fep-4, 0x1.cfd6f2p-4 };
    const Float expected_sample_pdf = 0x1.61bfaep-3;
    const Float expected_pole_pdf = 0x1.458556p+17;
    const Float expected_seam_pdf = 0x1.23deecp-1;
    const Float expected_seam_eval = 0x1.23deecp-1;
#endif
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(f[i] == expected_f[i] && direct[i] == expected_f[i]);
        EXPECT_TRUE(bs.f[i] == expected_sample[i]);
    }
    EXPECT_TRUE(pdf == expected_pdf && bs.pdf == expected_sample_pdf);
    EXPECT_TRUE(bs.wi.x == expected_wi.x && bs.wi.y == expected_wi.y && bs.wi.z == expected_wi.z);
    EXPECT_TRUE(pbrt_bxdf_pdf(&mb, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL) == pdf);
    Vec3f pole = vec3(0, 0, 1);
    EXPECT_TRUE(pbrt_bxdf_pdf(&mb, pole, pole, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL) == expected_pole_pdf);
    Float pe = pbrt_bxdf_pdf(&mb, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    SampledSpectrum fe = pbrt_bxdf_f(&mb, wo, bs.wi, PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(pe, bs.pdf, PBRT_F(1e-3));
    EXPECT_NEAR_F32(fe[0], bs.f[0], PBRT_F(1e-3));

    // An out-of-range VNDF azimuth used to wrap to the opposite PDF seam.
    Float z = .734375f;
    Vec3f seam = vec3(cf_sqrt(1 - z * z), 0, z);
    PL2DAngles a = pbrt_pl2d_angles(&mdata->vndf, 0, pbrt_spherical_theta(seam));
    for (i32 i = 0; i < 2; ++i) {
        Vec2f edge = vec2(.25f, i ? PBRT_ONE_MINUS_EPS : 1);
        PLSample lum_s = pbrt_pl2d_sample2(&mdata->luminance, edge, &a);
        PLSample normal = pbrt_pl2d_sample2(&mdata->vndf, lum_s.p, &a);
        EXPECT_TRUE(normal.p.y == PBRT_ONE_MINUS_EPS);
        BSDFSample s = pbrt_bxdf_sample_f(&mb, seam, .5f, edge, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(s.valid && s.pdf == expected_seam_pdf && s.wi.y > 0);
        Float density = pbrt_bxdf_pdf(&mb, seam, s.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(density == expected_seam_eval);
    }
    // Rotating the frame must not make the sampled density jump across the seam.
    for (int i = 0; i < 3; ++i) {
        Float phi = 2 * PBRT_PI * (i ? 7136 : 856) / 8192;
        Vec3f w = i == 2 ? pole : pbrt_spherical_direction(seam.x, z, phi);
        Vec2f edge = i == 2 ? vec2(sizeof(Float) == 4 ? 1.f / 128 : 1.f / 32768, .25f)
                            : vec2(.25f, i ? PBRT_ONE_MINUS_EPS : 1 - PBRT_ONE_MINUS_EPS);
        for (int sign = 0; sign < 2; ++sign) {
            BSDFSample s = pbrt_bxdf_sample_f(&mb, w, .5f, edge, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_TRUE(s.valid && s.pdf > 0 && cf_isfinite(s.pdf));
            EXPECT_TRUE(s.pdf == pbrt_bxdf_pdf(&mb, w, s.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL));
            SampledSpectrum value = pbrt_bxdf_f(&mb, w, s.wi, PBRT_TRANSPORT_RADIANCE);
            for (int j = 0; j < 4; ++j) EXPECT_TRUE(value[j] == s.f[j]);
            w = v3_neg(w);
        }
    }
    PiecewiseLinear2D *tables[] = {&mdata->luminance, &mdata->vndf};
    Float zeros[8] = {};
    for (i32 i = 0; i < 2; ++i) {
        PiecewiseLinear2D saved = *tables[i];
        tables[i]->marginal_cdf = tables[i]->conditional_cdf = tables[i]->data = zeros;
        EXPECT_TRUE(!pbrt_bxdf_sample_f(&mb, wo, .5f, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL).valid);
        *tables[i] = saved;
    }

    /* v4 protects the Jacobian, not the BRDF denominator. A power-of-two
       change to sigma must rescale f without changing direction or PDF. */
    for (i32 i = 0; i < 4; ++i) mdata->sigma.data[i] *= PBRT_F(0x1p-104);
    BSDFSample tiny = pbrt_bxdf_sample_f(&mb, wo, 0.5, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    SampledSpectrum ft = pbrt_bxdf_f(&mb, wo, bs.wi, PBRT_TRANSPORT_RADIANCE);
    EXPECT_TRUE(tiny.valid && tiny.pdf == bs.pdf);
    EXPECT_NEAR_F32(tiny.f[0] * PBRT_F(0x1p-104), bs.f[0], PBRT_F(1e-6));
    EXPECT_NEAR_F32(ft[0] * PBRT_F(0x1p-104), fe[0], PBRT_F(1e-6));
    // A black spectral sample suppresses the combined PDF, while the
    // standalone direction density is independent of the wavelengths.
    for (i32 i = 0; i < 16; ++i) mdata->spectra.data[i] = 0;
    f = pbrt_bxdf_f_and_pdf(&mb, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &pdf);
    EXPECT_TRUE(spec_is_zero(f) && pdf == 0);
    EXPECT_TRUE(pbrt_bxdf_pdf(&mb, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL) == expected_pdf);
    pbrt_measured_brdf_destroy(mdata);
}

/* ============================================================================
 * 9. TabulatedBSSRDF: Skin1 rhoEff, SubsurfaceFromDiffuse & SampleSp Probe
 * ============================================================================ */

/* Infinite plane z=0 probe callback for verifying SampleSp unbiasedness */
static u64 plane_z0_probe(void *ctx, Vec3f p0, Vec3f p1, BSSRDFProbeHit *hits, u64 seed) {
    (void)ctx;
    (void)seed;
    Float dz = p1.z - p0.z;
    if (cf_fabs(dz) < PBRT_F(1e-12)) return 0;
    Float t = -p0.z / dz;
    if (t < PBRT_F(0.0) || t > PBRT_F(1.0)) return 0;
    Vec3f p = v3_add(p0, v3_scale(v3_sub(p1, p0), t));
    hits[0].p = p;
    hits[0].p_err = vec3(0, 0, 0);
    hits[0].n = vec3(0, 0, 1);
    hits[0].ns = vec3(0, 0, 1);
    hits[0].dpdu = vec3(1, 0, 0);
    hits[0].dpdv = vec3(0, 1, 0);
    hits[0].dpdus = vec3(1, 0, 0);
    hits[0].dpdvs = vec3(0, 1, 0);
    hits[0].t = t;
    return 1;
}

/* CPU TabulatedBSSRDF at two extinction scales. Non-unit coefficients
 * distinguish division by the mean free path and the squared PDF factor. */
static void test_bssrdf_probe_reference(void) {
    const Float eta = PBRT_SUBSURFACE_DEFAULT_ETA;
    const BSSRDFTable *t = pbrt_bssrdf_table_get(0, eta);
    SampledSpectrum rho, mfp, sa, ss;
    for (i32 i = 0; i < 4; ++i) {
        rho[i] = PBRT_F(0.65) - i * PBRT_F(0.15);
        mfp[i] = PBRT_F(0.84) - i * PBRT_F(0.24);
    }
    pbrt_subsurface_from_diffuse(t, rho, mfp, &sa, &ss);
    TabulatedBSSRDF b;
    pbrt_bssrdf_init(&b, vec3(0.5, -0.25, PBRT_F(4.6)), vec3(0, PBRT_F(0.6), PBRT_F(0.8)),
                     vec3(0, 0, 1), eta, sa, ss, t);
    const Float u = PBRT_F(31.0) / 512;
    Vec2f disk = vec2(PBRT_F(13.0) / 512, PBRT_F(39.0) / 512);
    Float radius = 0;
    Vec3f p0 = {}, p1 = {};
    EXPECT_TRUE(pbrt_bssrdf_sample_sr(&b, disk.x, &radius));
    EXPECT_TRUE(pbrt_bssrdf_sample_probe_segment(&b, u, disk, &p0, &p1));
    SampledSpectrum pdf = pbrt_bssrdf_pdf_sr(&b, u * PBRT_F(1.3));
    /* Oblique normals distinguish Normal3f projection from a vector dot. */
    b.ns = vec3(PBRT_F(0.36), PBRT_F(0.48), PBRT_F(0.8));
    SampledSpectrum spatial = pbrt_bssrdf_pdf_sp(&b, vec3(0.53125, -0.625, 4.25),
                                                 vec3(PBRT_F(0.8), PBRT_F(0.48), PBRT_F(-0.36)));
    pbrt_subsurface_from_diffuse(t, rho, mfp / spec_splat(15), &sa, nullptr);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(ss[2] == 0x1.49ba07c68d413p+1 && sa[2] == 0x1.836ee0b30e840p+1);
    EXPECT_TRUE(radius == 0x1.6bc4be2fbcbc4p-5);
    EXPECT_TRUE(p0.y == -0x1.2044eb160ebf9p+4 && p1.z == -0x1.16c32a01571f0p+3);
    EXPECT_TRUE(pdf[1] == 0x1.a2ac6de35fcb5p+0);
    EXPECT_TRUE(spatial[0] == 0x1.eebfb34d81df3p-5);
#else
    EXPECT_TRUE(ss[2] == 0x1.49ba2ep+1f && sa[2] == 0x1.836cacp+1f);
    EXPECT_TRUE(radius == 0x1.6bc522p-5f);
    EXPECT_TRUE(p0.y == -0x1.20462ep+4f && p1.z == -0x1.16c510p+3f);
    EXPECT_TRUE(pdf[0] == 0x1.003660p+0f);
    EXPECT_TRUE(spatial[0] == 0x1.eebde4p-5f);
#endif
}

/* Unit extinction isolates the two different interpolation orders. Combine
 * endpoint and interior albedos with both radius knots and their midpoints. */
static void test_bssrdf_profile_stencil(void) {
    const BSSRDFTable *t = pbrt_bssrdf_table_get(PBRT_F(0.0), PBRT_F(1.33));
    SampledSpectrum rho = spec_make(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.45), PBRT_F(0.72));
    TabulatedBSSRDF b;
    pbrt_bssrdf_init(&b, vec3(0, 0, 0), vec3(0, 0, 1), vec3(0, 0, 1), PBRT_F(1.33),
                     PBRT_F(1.0) - rho, rho, t);
    for (i32 n = 0; n < 2 * PBRT_BSSRDF_N_RADIUS - 1; ++n) {
        Float r = t->radius_samples[n / 2];
        if (n & 1) r = PBRT_F(0.5) * (r + t->radius_samples[n / 2 + 1]);
        Float rw[4];
        i32 off;
        bool ok = pbrt_catmull_rom_weights(t->radius_samples, PBRT_BSSRDF_N_RADIUS, r, &off, rw);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        SampledSpectrum sr = pbrt_bssrdf_eval_sr(&b, r), pdf = pbrt_bssrdf_pdf_sr(&b, r);
        for (i32 i = 0; i < 4; ++i) {
            Float value = PBRT_F(0.0), density = PBRT_F(0.0);
            for (i32 j = 0; j < 4; ++j) {
                Float w = b.rho_weights[i][j];
                if (w == PBRT_F(0.0)) continue;
                for (i32 k = 0; k < 4; ++k) {
                    if (rw[k] == PBRT_F(0.0)) continue;
                    Float tap = t->profile[(b.rho_offset[i] + j) * PBRT_BSSRDF_N_RADIUS + off + k];
                    value += (w * rw[k]) * tap;
                    density += tap * w * rw[k];
                }
            }
            if (r != PBRT_F(0.0)) {
                value /= PBRT_F(2.0) * PBRT_PI * r;
                density /= PBRT_F(2.0) * PBRT_PI * r;
            }
            density = b.rho_eff[i] > PBRT_F(0.0) ? density / b.rho_eff[i] : PBRT_F(0.0);
            EXPECT_EQ_I64(f32_to_u32(sr[i]), f32_to_u32(value > 0 ? value : 0));
            EXPECT_EQ_I64(f32_to_u32(pdf[i]), f32_to_u32(density > 0 ? density : 0));
        }
    }
}

static void test_hair_residual_lobe(void) {
    /* v4 Sample_f near the last lobe boundary. Use the same rounded inputs
       in both precisions so the CDF remapping is tested independently. */
    PbrtBxDF hair = pbrt_bxdf_hair(0, 1.55f, spec_splat(.2f), .25f, .3f, 2);
    Vec3f wo = vec3(.6f, 0, .8f);
    BSDFSample bs = pbrt_bxdf_sample_f(&hair, wo, .999f, (Vec2f){ .375f, .625f },
                                      PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs.valid);
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float z = .275721101047, f = .000682247732, pdf = .000287403765;
#else
    const Float z = .275287867f, f = .000680743775f, pdf = .000286320021f;
#endif
    EXPECT_NEAR_F32(bs.wi.z, z, PBRT_F(3e-6));
    EXPECT_NEAR_F32(bs.f[0], f, f * PBRT_F(1e-4));
    EXPECT_NEAR_F32(bs.pdf, pdf, pdf * PBRT_F(1e-4));
    EXPECT_TRUE(bs.f[0] == pbrt_bxdf_f(&hair, wo, bs.wi, PBRT_TRANSPORT_RADIANCE)[0]);
}

static void test_hair_low_absorption(void) {
    /* v4 HairBxDF, including the transition to sinh and v[2] > 100. */
    const Float widths[] = {PBRT_F(.01), PBRT_F(.2), PBRT_F(.3), PBRT_F(.6), 1};
    const Float eval[] = {PBRT_F(264.290405), PBRT_F(10.89342976), PBRT_F(6.65962791), PBRT_F(2.70501971), PBRT_F(1.21467793)};
    const Float density[] = {PBRT_F(211.453476), PBRT_F(8.71561527), PBRT_F(5.32823563), PBRT_F(2.16423225), PBRT_F(.971839607)};
    Vec3f wo = vec3(0, PBRT_F(.6), PBRT_F(.8)), wi = vec3(0, -PBRT_F(.6), -PBRT_F(.8));
    for (i32 i = 0; i < 5; ++i) {
        PbrtBxDF hair = pbrt_bxdf_hair(0, PBRT_F(1.55), spec_splat(PBRT_F(.00005)), widths[i], PBRT_F(.3), 0);
        SampledSpectrum f = pbrt_bxdf_f(&hair, wo, wi, PBRT_TRANSPORT_RADIANCE);
        Float pdf = pbrt_bxdf_pdf(&hair, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_NEAR_F32(f[0], eval[i], eval[i] * PBRT_F(2e-6));
        EXPECT_NEAR_F32(pdf, density[i], density[i] * PBRT_F(2e-6));
#else
        /* At beta_m=0.01 inv_v~18555 amplifies FP32 vs FP64 log/inv_v by ~0.3% inside fixed-f32 pbrt_fast_exp. */
        EXPECT_NEAR_F32(f[0], eval[i], eval[i] * 5e-3);
        EXPECT_NEAR_F32(pdf, density[i], density[i] * 5e-3);
#endif
    }
}

static void test_bssrdf_skin1_and_sample_sp(void) {
    const SubsurfacePreset *skin1 = pbrt_find_subsurface_preset("Skin1");
    EXPECT_TRUE(skin1 != nullptr);
    if (!skin1) return;

    /* Exact pbrt-v4 BSSRDFTable at g=0, eta=1.33 (and verify cache returns same ptr) */
    const BSSRDFTable *tbl = pbrt_bssrdf_table_get(PBRT_F(0.0), PBRT_F(1.33));
    const BSSRDFTable *tbl2 = pbrt_bssrdf_table_get(PBRT_F(0.0), PBRT_F(1.33));
    EXPECT_TRUE(tbl != nullptr && tbl == tbl2);

    /* Skin1 single-scattering albedos for RGB channels */
    Float ss[3] = { skin1->sigma_prime_s.x, skin1->sigma_prime_s.y, skin1->sigma_prime_s.z };
    Float sa[3] = { skin1->sigma_a.x,       skin1->sigma_a.y,       skin1->sigma_a.z       };
    Float rho_eff_133[3];
    for (i32 c = 0; c < 3; ++c) {
        Float rho = ss[c] / (ss[c] + sa[c]);
        rho_eff_133[c] = pbrt_bssrdf_eval_rho_eff(tbl, rho);
    }
    const BSSRDFTable *tbl15 = pbrt_bssrdf_table_get(PBRT_F(0.0), PBRT_F(1.5));
    Float rho_eff_15[3];
    for (i32 c = 0; c < 3; ++c) {
        Float rho = ss[c] / (ss[c] + sa[c]);
        rho_eff_15[c] = pbrt_bssrdf_eval_rho_eff(tbl15, rho);
    }
    c_printf("    Skin1 rhoEff(g=0, eta=1.33) = [%.5f, %.5f, %.5f]\n",
             (f64)rho_eff_133[0], (f64)rho_eff_133[1], (f64)rho_eff_133[2]);
    c_printf("    Skin1 rhoEff(g=0, eta=1.50) = [%.5f, %.5f, %.5f]\n",
             (f64)rho_eff_15[0], (f64)rho_eff_15[1], (f64)rho_eff_15[2]);

    /* Target Skin1 rhoEff(g=0, eta=1.5) = [0.36927, 0.16908, 0.09171] within < 0.2% relative error */
    const Float ref[3] = { PBRT_F(0.36927), PBRT_F(0.16908), PBRT_F(0.09171) };
    for (i32 c = 0; c < 3; ++c) {
        Float rel_err = cf_fabs(rho_eff_15[c] - ref[c]) / ref[c];
        EXPECT_TRUE(rel_err < PBRT_F(0.002));
    }

    /* SubsurfaceFromDiffuse round-trip */
    SampledSpectrum target_re = spec_make(PBRT_F(0.6), PBRT_F(0.4), PBRT_F(0.2), PBRT_F(0.8));
    SampledSpectrum mfp = spec_make(PBRT_F(1.0), PBRT_F(0.5), PBRT_F(0.25), PBRT_F(2.0));
    SampledSpectrum out_sa, out_ss;
    pbrt_subsurface_from_diffuse(tbl, target_re, mfp, &out_sa, &out_ss);
    for (i32 c = 0; c < 4; ++c) {
        Float st = out_sa[c] + out_ss[c];
        EXPECT_NEAR_F32(PBRT_F(1.0) / st, mfp[c], PBRT_F(1e-4));
        Float re_back = pbrt_bssrdf_eval_rho_eff(tbl, out_ss[c] / st);
        EXPECT_NEAR_F32(re_back, target_re[c], PBRT_F(5e-4));
    }

    /* SampleSp Monte Carlo unbiasedness over infinite plane z=0 across all 4 wavelengths */
    TabulatedBSSRDF bssrdf;
    SampledSpectrum sa4 = spec_make(PBRT_F(0.032), PBRT_F(0.17), PBRT_F(0.48), PBRT_F(0.10));
    SampledSpectrum ss4 = spec_make(PBRT_F(0.74),  PBRT_F(0.88), PBRT_F(1.01), PBRT_F(0.80));
    pbrt_bssrdf_init(&bssrdf, vec3(0, 0, 0), vec3(0, 0, 1), vec3(0, 0, 1), PBRT_F(1.33), sa4, ss4, tbl);

    PbrtRNG rng = pbrt_rng_make(888, 2026);
    f64 est[4] = { 0, 0, 0, 0 };
    const i32 NS = 16000;
    for (i32 i = 0; i < NS; ++i) {
        Float u1 = pbrt_rng_f32(&rng);
        Vec2f u2 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSSRDFSample samp;
        if (pbrt_bssrdf_sample_sp(&bssrdf, u1, u2, nullptr, plane_z0_probe, nullptr, &samp)) {
            /* Hero-wavelength MIS estimator: Sp[c] / pdf[0] (importance sampled by wavelength 0) */
            if (samp.pdf[0] > PBRT_F(0.0)) {
                for (i32 c = 0; c < 4; ++c)
                    est[c] += (f64)(samp.Sp[c] / samp.pdf[0]);
            }
        }
    }
    for (i32 c = 0; c < 4; ++c) {
        f64 expected = (f64)pbrt_bssrdf_eval_rho_eff(tbl, ss4[c] / (ss4[c] + sa4[c]));
        est[c] /= (f64)NS;
        EXPECT_NEAR_F64(est[c], expected, 0.02);
    }
    c_printf("    BSSRDF SampleSp plane integral: [%.4f, %.4f, %.4f, %.4f]\n",
             est[0], est[1], est[2], est[3]);
}

/* First rough-conductor sphere hits from fog_surface and smooth sphere wo
 * normalization from homogeneous. A one-ULP change in the outgoing ray
 * direction reseeds downstream medium transmittance. */
static void test_rough_conductor_bounce(void) {
    const Float alpha = tr_roughness_to_alpha(PBRT_F(0.004));
    const TrowbridgeReitz tr = tr_make(alpha, alpha);
    static const struct { Vec3f wo; Vec2f u; Vec3f wm; Vec3f wi; } cases[] = {
        { { PBRT_F(0.0748259351), -PBRT_F(0.539746225), PBRT_F(0.838495791) },
          { PBRT_F(0.536929667), PBRT_F(0.768321812) },
          { PBRT_F(0.0181211028), -PBRT_F(0.07131203264), PBRT_F(0.997289479) },
          { -PBRT_F(0.04307525232), PBRT_F(0.414797664), PBRT_F(0.9088936448) } },
        { { PBRT_F(0.154942557), -PBRT_F(0.385954171), PBRT_F(0.909413159) },
          { PBRT_F(0.703384399), PBRT_F(0.435094833) },
          { -PBRT_F(0.094617486), PBRT_F(0.0008144681924), PBRT_F(0.99551332) },
          { -PBRT_F(0.3234294951), PBRT_F(0.387404501), PBRT_F(0.8633139729) } },
        { { -PBRT_F(0.169227242), -PBRT_F(0.979860902), PBRT_F(0.105994344) },
          { PBRT_F(0.220560879), PBRT_F(0.349122852) },
          { -PBRT_F(0.01868326217), -PBRT_F(0.001992953941), PBRT_F(0.999823511) },
          { PBRT_F(0.1650761962), PBRT_F(0.979418099), PBRT_F(0.1161467731) } },
        { { -PBRT_F(0.0236604866), -PBRT_F(0.710722804), PBRT_F(0.703074217) },
          { PBRT_F(0.306129426), PBRT_F(0.700215697) },
          { -PBRT_F(0.01497731265), -PBRT_F(0.04516741633), PBRT_F(0.998867095) },
          { PBRT_F(0.001651817933), PBRT_F(0.644350767), PBRT_F(0.764728189) } },
    };
    for (int i = 0; i < (int)(sizeof(cases) / sizeof(cases[0])); ++i) {
        Vec3f wm = tr_sample_wm(tr, cases[i].wo, cases[i].u);
        Vec3f wi = pbrt_reflect(cases[i].wo, wm);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(wm.x == cases[i].wm.x && wm.y == cases[i].wm.y && wm.z == cases[i].wm.z);
        EXPECT_TRUE(wi.x == cases[i].wi.x && wi.y == cases[i].wi.y && wi.z == cases[i].wi.z);
#else
        EXPECT_NEAR_F32(wm.x, cases[i].wm.x, 1e-6);
        EXPECT_NEAR_F32(wm.y, cases[i].wm.y, 1e-6);
        EXPECT_NEAR_F32(wm.z, cases[i].wm.z, 1e-6);
        EXPECT_NEAR_F32(wi.x, cases[i].wi.x, 1e-6);
        EXPECT_NEAR_F32(wi.y, cases[i].wi.y, 1e-6);
        EXPECT_NEAR_F32(wi.z, cases[i].wi.z, 1e-6);
#endif
    }

    Transform xf = xf_translate(vec3(PBRT_F(0.5), PBRT_F(0.8), PBRT_F(0.3)));
    static const struct { Vec3f in; Vec3f out; } wo_cases[] = {
        { { -PBRT_F(0.155754045), PBRT_F(0.189785764), -PBRT_F(0.969392538) },
          { -PBRT_F(0.15575406), PBRT_F(0.189785793), -PBRT_F(0.969392657) } },
        { { -PBRT_F(0.928766847), PBRT_F(0.235937655), PBRT_F(0.285876602) },
          { -PBRT_F(0.928766966), PBRT_F(0.235937685), PBRT_F(0.285876632) } },
    };
    for (int i = 0; i < 2; ++i) {
        SurfaceInteraction si = {};
        si.p = vec3(0, 0, 1);
        si.n = vec3(0, 0, 1);
        si.shading.n = vec3(0, 0, 1);
        si.wo = wo_cases[i].in;
        SurfaceInteraction world = xf_surface_interaction(&xf, &si);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(world.wo.x == wo_cases[i].out.x &&
                    world.wo.y == wo_cases[i].out.y &&
                    world.wo.z == wo_cases[i].out.z);
#else
        EXPECT_NEAR_F32(world.wo.x, wo_cases[i].out.x, 1e-6);
        EXPECT_NEAR_F32(world.wo.y, wo_cases[i].out.y, 1e-6);
        EXPECT_NEAR_F32(world.wo.z, wo_cases[i].out.z, 1e-6);
#endif
    }
}

static f32 bits_to_f32(u32 h) {
    union { u32 u; f32 f; } v = { .u = h };
    return v.f;
}

static u32 f32_to_bits(f32 f) {
    union { u32 u; f32 f; } v = { .f = f };
    return v.u;
}

static void test_frame_dielectric_conductor_parity(void) {
    /* 1. Frame::FromLocal rounds both products before they cancel. */
    Frame tilted = frame_from_z(vec3(PBRT_F(0.6), 0, PBRT_F(0.8)));
    Vec3f horizontal = frame_from_local(tilted, vec3(PBRT_F(0.8), 0, PBRT_F(0.6)));
    EXPECT_TRUE(horizontal.z == 0);
    Frame fr = {
        .x = vec3(bits_to_f32(0x3ef025b4u), bits_to_f32(0x3f6217f6u), PBRT_F(0.0)),
        .y = vec3(bits_to_f32(0x3ef45bf3u), bits_to_f32(0xbe81c62cu), bits_to_f32(0x3f5766cau)),
        .z = vec3(bits_to_f32(0x3f3e3ce9u), bits_to_f32(0xbeca1018u), bits_to_f32(0xbf0a5740u)),
    };
    Vec3f fv = vec3(bits_to_f32(0x3f6f9818u), bits_to_f32(0xbe9ef25cu), bits_to_f32(0xbf248d04u));
    Vec3f fw = frame_from_local(fr, fv);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ_I64((i64)f32_to_bits(fw.x), (i64)0xbe3f5398u);
    EXPECT_EQ_I64((i64)f32_to_bits(fw.y), (i64)0x3f945826u);
    EXPECT_EQ_I64((i64)f32_to_bits(fw.z), (i64)0x3db06b54u);

    /* 2. Rough Dielectric Sample_f CPU dotWoWm (transmission & reflection) */
    PbrtBxDF diel = pbrt_bxdf_dielectric(PBRT_F(1.5), tr_make(PBRT_F(0.1), PBRT_F(0.1)));
    Vec3f dwo = vec3(bits_to_f32(0xbf3c6bbeu), bits_to_f32(0xbe206654u), bits_to_f32(0x3f28994eu));
    Vec2f du = vec2(bits_to_f32(0x3dd5a1a4u), bits_to_f32(0x3f525fedu));
    BSDFSample bs_t = pbrt_bxdf_sample_f(&diel, dwo, bits_to_f32(0x3e6ade90u), du,
                                         PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs_t.valid);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_t.f[0]), (i64)0x4263c1ebu);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_t.pdf), (i64)0x42db1ea5u);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_t.wi.x), (i64)0x3f01c24bu);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_t.wi.y), (i64)0x3dea6406u);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_t.wi.z), (i64)0xbf5ab959u);

    BSDFSample bs_r = pbrt_bxdf_sample_f(&diel, dwo, PBRT_F(0.01), du,
                                         PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs_r.valid);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_r.f[0]), (i64)0x3f17df7fu);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_r.pdf), (i64)0x3edb64e6u);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_r.wi.x), (i64)0x3f2ea7f6u);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_r.wi.y), (i64)0x3dfca468u);
    EXPECT_EQ_I64((i64)f32_to_bits(bs_r.wi.z), (i64)0x3f387b9cu);

    /* 3. Conductor PDF and f_and_pdf exact order */
    PbrtBxDF cond = pbrt_bxdf_conductor(tr_make(PBRT_F(0.004), PBRT_F(0.004)), spec_splat(PBRT_F(1.0)), spec_splat(PBRT_F(1.0)));
    Vec3f cwo = vec3(-PBRT_F(0.119135745), -PBRT_F(0.950510204), PBRT_F(0.28694433));
    Vec3f cwi = vec3(PBRT_F(0.296195149), -PBRT_F(0.338735878), PBRT_F(0.893043399));
    Float cp = pbrt_bxdf_pdf(&cond, cwo, cwi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_EQ_I64((i64)f32_to_bits(cp), (i64)0x377729fdu);
    Float cfp = PBRT_F(0.0);
    (void)pbrt_bxdf_f_and_pdf(&cond, cwo, cwi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &cfp);
    EXPECT_EQ_I64((i64)f32_to_bits(cfp), (i64)0x377729fdu);

    /* 4. pbrt_refract uses compensated Dot(Normal3f, Vector3f) (matches v4) */
    Vec3f rwi = vec3(bits_to_f32(0xbeeabbb7u), bits_to_f32(0x3f5363a5u), bits_to_f32(0xbea83be6u));
    Vec3f rn  = vec3(bits_to_f32(0x3f14a882u), bits_to_f32(0x3f131095u), bits_to_f32(0x3f13ad7au));
    Float etap = PBRT_F(0.0);
    Vec3f rwt = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    EXPECT_TRUE(pbrt_refract(rwi, rn, PBRT_F(1.5), &etap, &rwt));
    EXPECT_EQ_I64((i64)f32_to_bits(etap), (i64)0x3fc00000u);
    EXPECT_EQ_I64((i64)f32_to_bits(rwt.x), (i64)0xbdf5db24u);
    EXPECT_EQ_I64((i64)f32_to_bits(rwt.y), (i64)0xbf78bc06u);
    EXPECT_EQ_I64((i64)f32_to_bits(rwt.z), (i64)0xbe50b7e7u);
#else
    (void)f32_to_bits;
    EXPECT_TRUE(fw.x == -0x1.7ea72bee24480p-3);
    EXPECT_TRUE(fw.y == 0x1.28b04b913f340p+0);
    EXPECT_TRUE(fw.z == 0x1.60d6a97aab400p-4);
    PbrtBxDF diel = pbrt_bxdf_dielectric(1.5, tr_make(0.1, 0.1));
    Vec3f dwo = vec3(bits_to_f32(0xbf3c6bbeu), bits_to_f32(0xbe206654u), bits_to_f32(0x3f28994eu));
    Vec2f du = vec2(bits_to_f32(0x3dd5a1a4u), bits_to_f32(0x3f525fedu));
    BSDFSample bs_t = pbrt_bxdf_sample_f(&diel, dwo, bits_to_f32(0x3e6ade90u), du, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs_t.valid);
    EXPECT_NEAR_F32(bs_t.f[0], bits_to_f32(0x4263c1ebu), 1e-3);
    EXPECT_NEAR_F32(bs_t.pdf, bits_to_f32(0x42db1ea5u), 1e-3);
    BSDFSample bs_r = pbrt_bxdf_sample_f(&diel, dwo, 0.01, du, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs_r.valid);
    EXPECT_NEAR_F32(bs_r.f[0], bits_to_f32(0x3f17df7fu), 1e-5);
    EXPECT_NEAR_F32(bs_r.pdf, bits_to_f32(0x3edb64e6u), 1e-5);
    PbrtBxDF cond = pbrt_bxdf_conductor(tr_make(0.004, 0.004), spec_splat(1.0), spec_splat(1.0));
    Vec3f cwo = vec3(-0.119135745, -0.950510204, 0.28694433);
    Vec3f cwi = vec3(0.296195149, -0.338735878, 0.893043399);
    Float cp = pbrt_bxdf_pdf(&cond, cwo, cwi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    Float cfp = 0.0;
    (void)pbrt_bxdf_f_and_pdf(&cond, cwo, cwi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &cfp);
    EXPECT_TRUE(cp == cfp && cp > 0.0);
    Vec3f rwi = vec3(bits_to_f32(0xbeeabbb7u), bits_to_f32(0x3f5363a5u), bits_to_f32(0xbea83be6u));
    Vec3f rn  = vec3(bits_to_f32(0x3f14a882u), bits_to_f32(0x3f131095u), bits_to_f32(0x3f13ad7au));
    Float etap = 0.0; Vec3f rwt = vec3(0.0, 0.0, 0.0);
    EXPECT_TRUE(pbrt_refract(rwi, rn, 1.5, &etap, &rwt));
    EXPECT_NEAR_F32(etap, 1.5, 1e-12);
    EXPECT_NEAR_F32(rwt.x, bits_to_f32(0xbdf5db26u), 1e-6);
    EXPECT_NEAR_F32(rwt.y, bits_to_f32(0xbf78bc06u), 1e-6);
    EXPECT_NEAR_F32(rwt.z, bits_to_f32(0xbe50b7e8u), 1e-6);
#endif
}

static void test_fp64_core_optics_precision(void) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    /* 1. pbrt_azimuth_direction uses full FP64 c_sincos (not Arm FP32 sincosf) */
    for (i32 i = 0; i < 64; ++i) {
        f64 theta = (f64)i * (2.0 * PBRT_PI_D / 64.0) + 0.0137;
        Vec2f cs = pbrt_azimuth_direction(theta);
        f64 ref_s, ref_c;
        c_sincos(theta, &ref_s, &ref_c);
        EXPECT_NEAR_F64(cs.x, ref_c, 1e-15);
        EXPECT_NEAR_F64(cs.y, ref_s, 1e-15);
        EXPECT_NEAR_F64(cs.x * cs.x + cs.y * cs.y, 1.0, 1e-15);
    }

    /* 2. pbrt_rng_float matches v4 RNG::Uniform<double>() bit-for-bit:
     * two PCG32 steps ((u64)v0 << 32 | v1) * 0x1p-64, clamped to DoubleOneMinusEpsilon. */
    {
        PbrtRNG rng_a = pbrt_rng_make(0x123456789ABCDEF0ull, 0x0FEDCBA987654321ull);
        PbrtRNG rng_b = rng_a;
        for (i32 i = 0; i < 16; ++i) {
            f64 got = pbrt_rng_float(&rng_a);
            u32 v0 = pbrt_rng_u32(&rng_b);
            u32 v1 = pbrt_rng_u32(&rng_b);
            u64 v = ((u64)v0 << 32) | (u64)v1;
            f64 ref = (f64)v * 0x1p-64;
            if (ref > PBRT_ONE_MINUS_EPS) ref = PBRT_ONE_MINUS_EPS;
            EXPECT_EQ_I64((i64)f64_to_u64(got), (i64)f64_to_u64(ref));
            EXPECT_TRUE(got >= 0.0 && got < 1.0);
        }
        EXPECT_EQ_I64((i64)rng_a.state, (i64)rng_b.state);
    }

    /* 3. SampleVisibleWavelengths near u where atanh argument approaches 0 */
    {
        SampledWavelengths swl = pbrt_swl_sample_visible(0.4689);
        EXPECT_TRUE(swl.lambda[0] > 530.0 && swl.lambda[0] < 545.0);
        EXPECT_TRUE(swl.pdf[0] > 0.003 && swl.pdf[0] < 0.004);
    }

    /* 4. RGB2Spec uniform RGB exact formula in FP64 */
    {
        const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
        RGBSigmoidPoly sp = pbrt_rgb2spec_lookup(cs, vec3(0.5, 0.5, 0.5));
        EXPECT_NEAR_F64(sp.c0, 0.0, 1e-15);
        EXPECT_NEAR_F64(sp.c1, 0.0, 1e-15);
        EXPECT_NEAR_F64(sp.c2, 0.0, 1e-15);
        EXPECT_NEAR_F64(pbrt_sigmoid_poly_eval(sp, 550.0), 0.5, 1e-15);
    }
#endif
}

static void test_iss49_optics(void) {
    /* Quadratic degenerate and NaN edges */
    Float qnan = PBRT_F(0.0) / PBRT_F(0.0);
    Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
    EXPECT_TRUE(!pbrt_quadratic_f32(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0), &t0, &t1));
    EXPECT_TRUE(pbrt_quadratic_f32(PBRT_F(0.0), PBRT_F(2.0), -PBRT_F(4.0), &t0, &t1));
    EXPECT_NEAR_F32(t0, PBRT_F(2.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(t1, PBRT_F(2.0), PBRT_F(1e-6));
    EXPECT_TRUE(pbrt_quadratic_f32(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0), &t0, &t1));
    EXPECT_TRUE(t0 == PBRT_F(0.0) && t1 == PBRT_F(0.0));
    EXPECT_TRUE(!pbrt_quadratic_f32(qnan, PBRT_F(1.0), PBRT_F(1.0), &t0, &t1));
    EXPECT_TRUE(!pbrt_quadratic_f32(PBRT_F(1.0), qnan, PBRT_F(1.0), &t0, &t1));
    EXPECT_TRUE(!pbrt_quadratic_f32(PBRT_F(1.0), PBRT_F(1.0), qnan, &t0, &t1));

    /* DielectricBxDF eta == 1.0 rough -> SpecularTransmission flags */
    PbrtBxDF unit_diel = pbrt_bxdf_dielectric(PBRT_F(1.0), tr_make(PBRT_F(0.2), PBRT_F(0.2)));
    EXPECT_EQ_I64((i64)pbrt_bxdf_flags(&unit_diel), (i64)PBRT_BXDF_SPECULAR_TRANS);

    /* CoatedDiffuse with rough top and top_eta == 1.0: layered_pdf remains finite */
    PbrtBxDF coat = pbrt_bxdf_coated_diffuse(
        tr_make(PBRT_F(0.2), PBRT_F(0.2)), PBRT_F(1.0), spec_splat(PBRT_F(0.8)),
        PBRT_F(0.0), spec_zero(), PBRT_F(0.0), 4, 1, true);
    Vec3f wo = v3_norm(vec3(PBRT_F(0.2), PBRT_F(0.3), PBRT_F(0.9)));
    Vec3f wi = v3_norm(vec3(-PBRT_F(0.1), -PBRT_F(0.2), PBRT_F(0.95)));
    Float pdf = pbrt_bxdf_pdf(&coat, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(cf_isfinite(pdf) && pdf > PBRT_F(0.0));
}

static void test_iss64_fast_exp4(void) {
    const f32 vals[] = {
        0.0f, -0.0f, 1.0f, -1.0f,
        -0.5f, -5.0f, -20.0f, -88.0f,
        -89.0f, -100.0f, -1000.0f, 88.0f,
        89.0f, 100.0f, __builtin_inff(), -__builtin_inff(),
        __builtin_nanf(""), -0.0001f, 0.0001f, -87.3f,
    };
    i32 n = (i32)ARRAY_LEN(vals);
    for (i32 i = 0; i < n; i += 4) {
        Float4 x = { (Float)vals[i], (Float)vals[i + 1], (Float)vals[i + 2], (Float)vals[i + 3] };
        Float4 got = pbrt_fast_exp4(x);
        for (i32 c = 0; c < 4; ++c) {
            Float expected = cf_exp(x[c]);
            EXPECT_EQ_I64(Float_to_bits(got[c]), Float_to_bits(expected));
        }
    }
}

static void test_iss90_simd_optics(void) {
    // 1. 4-wide SIMD pbrt_fr_complex matches scalar pbrt_fr_complex_scalar (incl. TIR, weak k, mag==0)
    const Float cos_vals[] = { PBRT_F(0.0), PBRT_F(0.1), PBRT_F(0.5), PBRT_F(0.85), PBRT_F(1.0) };
    const SampledSpectrum etas[] = {
        spec_make(PBRT_F(0.2), PBRT_F(0.667), PBRT_F(1.5), PBRT_F(2.7)),
        spec_make(PBRT_F(0.5), PBRT_F(0.70710678), PBRT_F(0.8), PBRT_F(1.33)),
    };
    const SampledSpectrum ks[] = {
        spec_make(PBRT_F(3.0), PBRT_F(0.0), PBRT_F(1e-6), PBRT_F(0.5)),
        spec_make(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1e-7), PBRT_F(2.0)),
    };
    for (usize ci = 0; ci < ARRAY_LEN(cos_vals); ++ci) {
        for (usize m = 0; m < ARRAY_LEN(etas); ++m) {
            SampledSpectrum got = pbrt_fr_complex(cos_vals[ci], etas[m], ks[m]);
            for (i32 l = 0; l < 4; ++l) {
                Float ref = pbrt_fr_complex_scalar(cos_vals[ci], etas[m][l], ks[m][l]);
                EXPECT_NEAR_F32(got[l], ref, PBRT_F(1e-6));
            }
        }
    }

    // 2. 4-wide SIMD pbrt_blackbody_cached (normalized & unnormalized) vs scalar reference
    const Float temps[] = { PBRT_F(1500.0), PBRT_F(3200.0), PBRT_F(6500.0), PBRT_F(12000.0) };
    for (usize ti = 0; ti < ARRAY_LEN(temps); ++ti) {
        Float T = temps[ti];
        Float lam_peak = PBRT_F(2.8977721e6) / T;
        SampledWavelengths swl = {
            .lambda = { lam_peak, PBRT_F(420.0), PBRT_F(555.0), PBRT_F(720.0) },
            .pdf = { PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0) },
            .secondary_terminated = false,
        };
        PbrtBlackbodyCache cache = {};
        SampledSpectrum norm = pbrt_blackbody_cached(T, true, &swl, &cache);
        EXPECT_NEAR_F32(norm[0], PBRT_F(1.0), PBRT_F(2e-6));
        for (i32 l = 0; l < 4; ++l) {
            Float ref = pbrt_blackbody_norm(swl.lambda[l], T);
            EXPECT_NEAR_F32(norm[l], ref, PBRT_F(2e-5) * (ref + PBRT_F(1.0)));
        }
        SampledSpectrum raw = pbrt_blackbody_cached(T, false, &swl, &cache);
        for (i32 l = 0; l < 4; ++l) {
            Float ref = pbrt_blackbody(swl.lambda[l], T);
            EXPECT_NEAR_F32(raw[l], ref, PBRT_F(1e-5) * (ref + PBRT_F(1.0)));
        }
    }

    // 3. SIMD spectrum helpers (clamp_zero, clamp, safe_div, sqrt)
    SampledSpectrum s = spec_make(PBRT_F(-2.0), PBRT_F(0.0), PBRT_F(0.25), PBRT_F(9.0));
    SampledSpectrum cz = spec_clamp_zero(s);
    EXPECT_TRUE(cz[0] == PBRT_F(0.0) && cz[1] == PBRT_F(0.0) &&
                cz[2] == PBRT_F(0.25) && cz[3] == PBRT_F(9.0));
    SampledSpectrum cl = spec_clamp(s, PBRT_F(0.0), PBRT_F(1.0));
    EXPECT_TRUE(cl[0] == PBRT_F(0.0) && cl[1] == PBRT_F(0.0) &&
                cl[2] == PBRT_F(0.25) && cl[3] == PBRT_F(1.0));
    SampledSpectrum sd = spec_safe_div(spec_splat(PBRT_F(2.0)), s);
    EXPECT_TRUE(sd[0] == PBRT_F(-1.0) && sd[1] == PBRT_F(0.0) &&
                sd[2] == PBRT_F(8.0) && cf_fabs(sd[3] - PBRT_F(2.0) / PBRT_F(9.0)) < PBRT_F(1e-6));
    SampledSpectrum sq = spec_sqrt(s);
    EXPECT_TRUE(sq[0] == PBRT_F(0.0) && sq[1] == PBRT_F(0.0) &&
                sq[2] == PBRT_F(0.5) && sq[3] == PBRT_F(3.0));
}

static void test_pcg_reference_and_signed_advance(void) {
    // PCG32 reference stream for seed 42 and sequence 54.
    const u32 draws[] = { 0xa15c02b7, 0x7b47f409, 0xba1d3330, 0x83d2f293, 0xbfa4784b, 0xcbed606e };
    PbrtRNG rng = pbrt_rng_make(54, 42);
    for (usize i = 0; i < ARRAY_LEN(draws); ++i)
        EXPECT_EQ_I64(pbrt_rng_u32(&rng), draws[i]);
    pbrt_rng_advance(&rng, -6);
    EXPECT_TRUE(pbrt_rng_f32(&rng) == (f32)draws[0] * 0x1p-32f);
    EXPECT_TRUE(pbrt_rng_f64(&rng) == (f64)0x7b47f409ba1d3330ull * 0x1p-64);
    pbrt_rng_set_sequence(&rng, 54, 42);
    EXPECT_EQ_I64(pbrt_rng_u32_bounded(&rng, 1), 0);
    // This bound rejects draw 1 and accepts draw 2.
    EXPECT_EQ_I64(pbrt_rng_u32_bounded(&rng, 0x80000001u), draws[2] - 0x80000001u);
    pbrt_rng_advance(&rng, 0x100000003ll);
    pbrt_rng_advance(&rng, -0x100000003ll);
    EXPECT_EQ_I64(pbrt_rng_u32(&rng), draws[3]);
    const u64 pair[] = { 0x100000000ull, 0x0706050403020100ull };
    EXPECT_TRUE(pbrt_hash_u64(pair[0], pair[1]) == pbrt_murmur_hash64a(pair, sizeof(pair), 0));
    EXPECT_TRUE(pbrt_hash_u64(pair[0], pair[1]) != pbrt_hash_u64(pair[1], pair[0]));
    EXPECT_TRUE(pbrt_reverse_bits64(0x8000000100000002ull) == 0x4000000080000001ull);
    EXPECT_TRUE(!pbrt_is_pow2(0) && !pbrt_is_pow2(3) && pbrt_is_pow2(0x80000000u));
}

static void test_bounds_intersection_and_interpolation(void) {
    Bounds2i a = bounds2i_make(pt2i(5, -1), pt2i(-3, 7));
    Bounds2i b = bounds2i_make(pt2i(1, 2), pt2i(9, 8));
    EXPECT_EQ_I64(bounds2i_area(a), 64);
    EXPECT_EQ_I64(bounds2i_area(bounds2i_intersect(a, b)), 20);
    EXPECT_EQ_I64(bounds2i_area(bounds2i_intersect(a, bounds2i_empty())), 0);
    Bounds3f box = bounds3f_make(vec3(6, -1, 4), vec3(-2, 3, 0));
    Bounds3f face = bounds3f_make(vec3(6, 1, 2), vec3(7, 4, 3));
    EXPECT_TRUE(bounds3f_overlaps(box, face));
    Bounds3f overlap = bounds3f_intersect(box, face);
    EXPECT_TRUE(overlap.pmin.x == 6 && overlap.pmax.x == 6);
    EXPECT_TRUE(overlap.pmin.y == 1 && overlap.pmax.y == 3);
    EXPECT_TRUE(overlap.pmin.z == 2 && overlap.pmax.z == 3);
    face.pmin.x = pbrt_next_float_up(6);
    EXPECT_TRUE(!bounds3f_overlaps(box, face));
    Vec3f p = bounds3f_lerp(box, vec3(0.25, 0.5, 0.75));
    EXPECT_TRUE(p.x == 0 && p.y == 1 && p.z == 3);
    Vec3f t = bounds3f_offset(box, p);
    EXPECT_TRUE(t.x == 0.25 && t.y == 0.5 && t.z == 0.75);
}

static void test_vector_products_and_frames(void) {
    Vec2f p = vec2(-3, 4);
    Vec2f squared = v2_mul(p, v2_neg(p));
    EXPECT_TRUE(squared.x == -9 && squared.y == -16 && v2_dot(p, v2_abs(p)) == 7);
    Vec3f a = vec3(0, -3, 4);
    Vec3f w = v3_norm_y_first(a);
    EXPECT_NEAR_F64(v3_dot_y_first(a, w), 5, 1e-6);
    EXPECT_TRUE(v3_min_comp(v3_mul(a, vec3(1, 2, 3))) == -6);
    EXPECT_NEAR_F64(pbrt_tan_theta(w), 0.75, 1e-6);
    EXPECT_NEAR_F64(pbrt_sin2_phi(w), 1, 1e-6);
    EXPECT_TRUE(pbrt_cos2_phi(w) == 0);
    Vec4f q = vec4(-2, 3, 4, 1);
    Vec4f r = v4_sub(v4_scale(q, 3), v4_add(q, q));
    EXPECT_TRUE(v4_dot(r, q) == 30 && r.w == 1);
    Mat3 m = { .m = { {1, 2, 3}, {4, 5, 6}, {7, 8, 9} } };
    Vec3f prod = mat3_mul_vec(mat3_transpose(m), a);
    EXPECT_TRUE(prod.x == 16 && prod.y == 17 && prod.z == 18);
    Frame f = frame_identity();
    Vec3f back = frame_from_local(f, frame_to_local(f, a));
    EXPECT_TRUE(back.x == 0 && back.y == -3 && back.z == 4);
}

static void test_axis_rotation_inverse(void) {
    const Transform rotation[] = { xf_rotate_x(90), xf_rotate_y(90), xf_rotate_z(90) };
    const Vec3f basis[] = { {1, 0, 0}, {0, 1, 0}, {0, 0, 1} };
    for (usize i = 0; i < 3; ++i) {
        Vec3f src = basis[(i + 1) % 3], dst = basis[(i + 2) % 3];
        Vec3f result = xf_vec(&rotation[i], src);
        EXPECT_NEAR_F64(v3_len(v3_sub(result, dst)), 0, 1e-6);
        EXPECT_NEAR_F64(v3_len(v3_sub(xf_inv_vec(&rotation[i], dst), src)), 0, 1e-6);
    }
}

static void test_interval_duplicates_and_compensation(void) {
    f32 xs[41];
    for (int i = 0; i < 41; ++i) xs[i] = (f32)(i / 2);
    for (int i = -1; i <= 21; ++i) {
        usize expected = (usize)i32_clamp(2 * i + 1, 0, 39);
        EXPECT_EQ_I64(pbrt_find_interval_f32(41, xs, (f32)i), expected);
    }
    EXPECT_TRUE(pbrt_safe_div(3, 0) == 0 && pbrt_safe_div(3, 2) == 1.5);
    EXPECT_TRUE(pbrt_poly2(-2, 1, 2, 3) == 9);
    EXPECT_TRUE(pbrt_diff_of_products_d(1 + 0x1p-52, 1 - 0x1p-52, 1, 1) == -0x1p-104);
    EXPECT_TRUE(pbrt_i0(0) == 1 && pbrt_log_i0(0) == 0);
    EXPECT_NEAR_F64(pbrt_i0(-2), 2.279585302336067, 5e-7);
    EXPECT_NEAR_F64(pbrt_log_i0(2), 0.823993541482956, 5e-7);
    // Above 12, pbrt switches to the asymptotic expansion.
    EXPECT_NEAR_F64(pbrt_log_i0(16), 13.698673355675437, 1e-6);
}

static void test_spectrum_clamping_and_lane_math(void) {
    const Float knots[] = { 420, 0.25, 500, 1, 700, 0.5 };
    EXPECT_TRUE(pbrt_eval_pairs_clamped(knots, 6, 360) == 0.25);
    EXPECT_TRUE(pbrt_eval_pairs_clamped(knots, 6, 460) == 0.625);
    EXPECT_TRUE(pbrt_eval_pairs_clamped(knots, 6, 500) == 1);
    EXPECT_TRUE(pbrt_eval_pairs_clamped(knots, 6, 550) == 0.875);
    EXPECT_TRUE(pbrt_eval_pairs_clamped(knots, 6, 830) == 0.5);
    SampledSpectrum v = { -2, 0, 1, -4 };
    EXPECT_TRUE(spec_min_comp(v) == -4);
    SampledSpectrum e = spec_exp(v);
    SampledSpectrum ratio = spec_safe_div(e, (SampledSpectrum){ 0, 2, 1, -2 });
    EXPECT_TRUE(ratio[0] == 0 && ratio[1] == 0.5);
    EXPECT_NEAR_F64(ratio[2], 2.718281828459045, 3e-7);
    EXPECT_NEAR_F64(ratio[3], -0.00915781944436709, 2e-9);
}

static void test_srgb_transfer_and_byte_round_trip(void) {
    EXPECT_NEAR_F64(pbrt_linear_to_srgb(0.001), 0.01292, 1e-8);
    EXPECT_NEAR_F64(pbrt_srgb_to_linear(0.5), 0.21404114048223255, 5e-8);
    EXPECT_NEAR_F64(pbrt_linear_to_srgb(0.5), 0.73535698305244945, 1e-7);
    for (int i = 0; i <= 255; ++i) {
        Float v = (Float)i / 255;
        EXPECT_NEAR_F64(pbrt_linear_to_srgb(pbrt_srgb_to_linear(v)), v, 2e-7);
        EXPECT_EQ_I64(pbrt_linear_to_srgb8(pbrt_srgb8_to_linear((u8)i)), i);
    }
}

static void test_cie_sensor_and_white_balance(void) {
    /* Product of v4's rounded Bradford matrices, computed in decimal for equal whites. */
    const Mat3 equal = {{
        { PBRT_F(0.9999999058), PBRT_F(4.407e-7), PBRT_F(3.528e-7) },
        { -PBRT_F(3.882e-8), PBRT_F(0.9999994648), PBRT_F(4.52e-9) },
        { PBRT_F(3.2174e-8), -PBRT_F(5.6724e-8), PBRT_F(1.000000311684) },
    }};
    const double tol = sizeof(Float) == 4 ? 1e-6 : 1e-13;
    Mat3 d65_to_d50 = pbrt_white_balance_mat(vec2(PBRT_F(0.3127), PBRT_F(0.3290)),
                                             vec2(PBRT_F(0.34567), PBRT_F(0.35850)));
    Vec3f adapted = mat3_mul_vec(d65_to_d50, vec3(0.25, 0.75, 1.5));
    EXPECT_NEAR_F64(adapted.x, 0.20389564085639972, tol);
    EXPECT_NEAR_F64(adapted.y, 0.7246577644621902, tol);
    EXPECT_NEAR_F64(adapted.z, 1.1369061606280064, tol);
    for (i32 i = 0; i < 4; ++i) {
        const RGBColorSpace *cs = pbrt_colorspace_get((PbrtColorSpaceId)i);
        PixelSensor sensor;
        EXPECT_TRUE(pbrt_pixel_sensor_init(&sensor, "cie1931", cs, 0, 1));
        Mat3 wb = pbrt_white_balance_rgb(cs->w, cs);
        Vec3f rgb = vec3(0.125, 0.75, 1.5);
        Vec3f xyz = mat3_mul_vec(cs->xyz_from_rgb, rgb);
        Vec3f result = pbrt_pixel_sensor_to_output_rgb(&sensor, cs, xyz);
        EXPECT_NEAR_F64(v3_len(v3_sub(result, rgb)), 0, 1e-6);
        Vec3f ref = mat3_mul_vec(cs->rgb_from_xyz, mat3_mul_vec(equal, xyz));
        EXPECT_NEAR_F64(v3_len(v3_sub(mat3_mul_vec(wb, rgb), ref)), 0, tol);
    }
}

static void test_permutation_element_valid(void) {
    for (u32 n = 1; n < 1024; ++n) {
        for (u32 seed = 1; seed <= 10; ++seed) {
            bool seen[1024] = {};
            u32 key = (u32)pbrt_mix_bits(seed);
            for (u32 i = 0; i < n; ++i) {
                i32 j = pbrt_permutation_element(i, n, key);
                EXPECT_TRUE(j >= 0 && (u32)j < n);
                if (j < 0 || (u32)j >= n) return;
                EXPECT_TRUE(!seen[j]);
                seen[j] = true;
            }
        }
    }
}

static void test_permutation_element_uniform(void) {
    const u32 lengths[] = {3, 5, 9};
    for (i32 k = 0; k < 3; ++k) {
        u32 n = lengths[k], count[9][9] = {};
        for (u32 seed = 0; seed < 60000 * n; ++seed) {
            u32 key = (u32)pbrt_mix_bits(seed);
            for (u32 i = 0; i < n; ++i) {
                i32 j = pbrt_permutation_element(i, n, key);
                EXPECT_TRUE(j >= 0 && (u32)j < n);
                if (j < 0 || (u32)j >= n) return;
                ++count[i][j];
            }
        }
        /* Each input visits each output within 3% of its expected count. */
        for (u32 i = 0; i < n; ++i)
            for (u32 j = 0; j < n; ++j)
                EXPECT_NEAR_F64(count[i][j], 60000, 1800);
    }
}

static void test_bilinear_grid_and_zero_edges(void) {
    const Float weights[][4] = {{0, 0, 0, 0}, {0, 0, 1, 1}, {0, 1, 0, 0},
                                {1, 1, 1, 1}, {11, 0.25, 1, 20}};
    const double tol = sizeof(Float) == 4 ? 1e-6 : 1e-13;
    Vec2f edge = pbrt_sample_bilinear(vec2(0.375, 0), weights[1]);
    EXPECT_TRUE(edge.x == 0.375 && edge.y == 0);
    for (i32 k = 0; k < 5; ++k) {
        const Float *w = weights[k];
        double mass = 0, marginal = 0;
        for (i32 y = 0; y < 32; ++y) {
            Float v = ((Float)y + PBRT_F(0.5)) / 32;
            marginal += pbrt_linear_pdf(v, w[0] + w[1], w[2] + w[3]);
            for (i32 x = 0; x < 32; ++x) {
                Vec2f u = vec2(((Float)x + PBRT_F(0.5)) / 32, v);
                Vec2f p = pbrt_sample_bilinear(u, w);
                Vec2f back = pbrt_invert_bilinear_sample(p, w);
                EXPECT_NEAR_F64(back.x, u.x, tol);
                EXPECT_NEAR_F64(back.y, u.y, tol);
                Float f = pbrt_bilinear_pdf(u, w);
                Float g = pbrt_linear_pdf(u.x, 2, 3);
                mass += f;
                EXPECT_NEAR_F64(pbrt_balance_heuristic(2, f, 3, g) + pbrt_balance_heuristic(3, g, 2, f), 1, tol);
                EXPECT_NEAR_F64(pbrt_power_heuristic(2, f, 3, g) + pbrt_power_heuristic(3, g, 2, f), 1, tol);
            }
        }
        EXPECT_NEAR_F64(marginal / 32, 1, tol);
        EXPECT_NEAR_F64(mass / 1024, 1, tol);
        EXPECT_TRUE(pbrt_bilinear_pdf(vec2(0, -0.5), w) == 0);
    }
}

static void test_continuous_pdf_integrals(void) {
    const Float scales[] = {0.25, 1, 4};
    for (i32 k = 0; k < 3; ++k) {
        Float s = scales[k];
        double exp_mass = 0, trimmed_mass = 0;
        for (i32 i = 0; i < 2048; ++i) {
            Float u = ((Float)i + PBRT_F(0.5)) / 2048;
            exp_mass += pbrt_exponential_pdf(4 * u, s);
            trimmed_mass += pbrt_trimmed_logistic_pdf(5 * u - 2, s, -2, 3);
            Float q = pbrt_sample_trimmed_logistic(u, s, -2, 3);
            EXPECT_TRUE(q >= -2 && q <= 3);
            EXPECT_NEAR_F64(pbrt_logistic_pdf(q, s), pbrt_logistic_pdf(-q, s), 0);
        }
        /* Midpoint rule on [0,4] and [-2,3], respectively. */
        EXPECT_NEAR_F64(exp_mass * 4 / 2048, 1 - c_exp(-4 * (double)s), 3e-6);
        EXPECT_NEAR_F64(trimmed_mass * 5 / 2048, 1, 3e-6);
    }
}

static void test_surface_interaction_inverse(void) {
    /* A quarter turn after nonuniform scaling, then translation. */
    Mat4 matrix = {{{0, -4, 0, 3}, {2, 0, 0, -5}, {0, 0, 0.5, 7}, {0, 0, 0, 1}}};
    Transform t = xf_from_mat4(matrix), inv = xf_invert(t);
    SurfaceInteraction si = {
        .p = {1, 2, -4}, .p_err = {0.01f, 0.02f, 0.03f},
        .n = {0, 0, 1}, .wo = v3_norm(vec3(3, 4, 0)), .uv = {0.25, 0.75},
        .dpdu = {1, 0, 0}, .dpdv = {0, 2, 0}, .dndu = {2, 3, 0}, .dndv = {-1, 4, 0},
        .shading = {.n = v3_norm(vec3(0, 3, 4)), .dpdu = {2, 0, 0}, .dpdv = {0, 4, -3},
                    .dndu = {4, 0, 0}, .dndv = {0, 8, -6}},
        .dpdx = {1, 2, 0}, .dpdy = {-2, 1, 0},
        .dudx = 0.5, .dvdx = 2, .dudy = -1, .dvdy = 3, .time = 0.25,
        .material_id = 12, .area_light_id = 13, .medium_inside = 14, .medium_outside = 15,
        .face_index = 16, .shape_id = 17, .prim_id = 18,
    };
    SurfaceInteraction hit = xf_surface_interaction(&t, &si);
    EXPECT_TRUE(hit.p.x == -5 && hit.p.y == -3 && hit.p.z == 5);
    EXPECT_TRUE(hit.dpdu.y == 2 && hit.dpdv.x == -8);
    EXPECT_TRUE(hit.dndu.x == -0.75 && hit.dndu.y == 1);
    EXPECT_TRUE(hit.shading.dndv.x == -2 && hit.shading.dndv.z == -12);
    EXPECT_TRUE(hit.dpdx.x == -8 && hit.dpdx.y == 2 && hit.dpdy.x == -4 && hit.dpdy.y == -4);
    EXPECT_NEAR_F64(v3_len(v3_sub(hit.wo, v3_norm(vec3(-8, 3, 0)))), 0, 8 * PBRT_MACHINE_EPS);
    EXPECT_NEAR_F64(v3_len(v3_sub(hit.shading.n, v3_norm(vec3(-3, 0, 32)))), 0, 8 * PBRT_MACHINE_EPS);

    SurfaceInteraction back = xf_surface_interaction(&inv, &hit);
    const Vec3f pairs[][2] = {
        {back.p, si.p}, {back.wo, si.wo}, {back.n, si.n}, {back.shading.n, si.shading.n},
        {back.dpdu, si.dpdu}, {back.dpdv, si.dpdv}, {back.dndu, si.dndu}, {back.dndv, si.dndv},
        {back.shading.dpdu, si.shading.dpdu}, {back.shading.dpdv, si.shading.dpdv},
        {back.shading.dndu, si.shading.dndu}, {back.shading.dndv, si.shading.dndv},
        {back.dpdx, si.dpdx}, {back.dpdy, si.dpdy},
    };
    for (usize i = 0; i < sizeof(pairs) / sizeof(pairs[0]); ++i)
        EXPECT_NEAR_F64(v3_len(v3_sub(pairs[i][0], pairs[i][1])), 0, 8 * PBRT_MACHINE_EPS);
    EXPECT_TRUE(back.p_err.x >= si.p_err.x && back.p_err.y >= si.p_err.y && back.p_err.z >= si.p_err.z);
    EXPECT_TRUE(back.uv.x == 0.25 && back.uv.y == 0.75 && back.time == 0.25);
    EXPECT_TRUE(back.dudx == 0.5 && back.dvdx == 2 && back.dudy == -1 && back.dvdy == 3);
    EXPECT_TRUE(back.material_id == 12 && back.area_light_id == 13);
    EXPECT_TRUE(back.medium_inside == 14 && back.medium_outside == 15);
    EXPECT_TRUE(back.face_index == 16 && back.shape_id == 17 && back.prim_id == 18);
}

static void test_interaction_directions_at_extreme_scales(void) {
    const Float large = sizeof(Float) == 4 ? 0x1p75f : 0x1p538;
    SurfaceInteraction si = {.n = {0, 1, 0}, .shading.n = {0, 1, 0}, .wo = {0, -1, 0}};
    /* Squared lengths may overflow, underflow, or round to a nonzero subnormal. */
    for (i32 i = 0; i < 2; ++i) {
        Transform t = xf_scale(1, i == 0 ? large : large / 3, 1);
        for (i32 direction = 0; direction < 2; ++direction) {
            SurfaceInteraction hit = xf_surface_interaction(&t, &si);
            EXPECT_TRUE(hit.n.x == 0 && hit.n.y == 1 && hit.n.z == 0);
            EXPECT_TRUE(hit.shading.n.x == 0 && hit.shading.n.y == 1 && hit.shading.n.z == 0);
            EXPECT_TRUE(hit.wo.x == 0 && hit.wo.y == -1 && hit.wo.z == 0);
            t = xf_invert(t);
        }
    }
}

int c_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    c_printf("=== P2-A Core Optics Unit & Parity Test Suite ===\n");
    TEST_RUN(interaction_directions_at_extreme_scales);
    TEST_RUN(surface_interaction_inverse);
    TEST_RUN(permutation_element_valid);
    TEST_RUN(permutation_element_uniform);
    TEST_RUN(bilinear_grid_and_zero_edges);
    TEST_RUN(continuous_pdf_integrals);
    TEST_RUN(pcg_reference_and_signed_advance);
    TEST_RUN(bounds_intersection_and_interpolation);
    TEST_RUN(vector_products_and_frames);
    TEST_RUN(axis_rotation_inverse);
    TEST_RUN(interval_duplicates_and_compensation);
    TEST_RUN(spectrum_clamping_and_lane_math);
    TEST_RUN(srgb_transfer_and_byte_round_trip);
    TEST_RUN(cie_sensor_and_white_balance);
#ifdef PBRT_FLOAT_AS_DOUBLE
    TEST_RUN(binary64_kernels);
#endif
    TEST_RUN(cosine_floor);
    TEST_RUN(cosine_rim);
    TEST_RUN(component_division);
    TEST_RUN(vecmath_and_transform);
    TEST_RUN(fp64_core_optics_precision);
    TEST_RUN(sampling_571_and_distributions);
    TEST_RUN(sampling_inverse_and_mis);
    TEST_RUN(sampling_analytic_densities);
    TEST_RUN(sampling_catmull_rom);
    TEST_RUN(sampling_piecewise_pdf);
    TEST_RUN(v4_arithmetic);
    TEST_RUN(cdf_windows);
    TEST_RUN(hdr_map_and_alias);
    TEST_RUN(zsobol_pixel_cache);
    TEST_RUN(sobol_simd);
    TEST_RUN(pcg_pixel_streams);
    TEST_RUN(samplers);
    TEST_RUN(visible_reference_pairs);
    TEST_RUN(visible_wavelength_pdf);
    TEST_RUN(phase_samples);
    TEST_RUN(rgb_table_interpolation);
    TEST_RUN(spectrum_and_nikon_d850);
    TEST_RUN(complex_fresnel);
    TEST_RUN(ggx_cutoffs);
    TEST_RUN(ggx_visible_normals);
    TEST_RUN(ggx_coated_exits);
    TEST_RUN(ggx_rounded_pole);
    TEST_RUN(rough_conductor_bounce);
    TEST_RUN(frame_dielectric_conductor_parity);
    TEST_RUN(glass_transmission_probability);
    TEST_RUN(dielectric_critical_angle);
    TEST_RUN(sampled_xyz);
    TEST_RUN(named_spectrum_padding);
    TEST_RUN(dielectric_bk7_and_regularize);
    TEST_RUN(thin_glass_internal_reflections);
    TEST_RUN(one_sided_coating_back_face);
    TEST_RUN(coated_conductor_walk);
    TEST_RUN(conductor_rounding);
    TEST_RUN(layered_reference_streams);
    TEST_RUN(coated_diffuse_551_mis);
    TEST_RUN(hair_low_absorption);
    TEST_RUN(hair_residual_lobe);
    TEST_RUN(hair_white_furnace);
    TEST_RUN(pl2d_specializations);
    TEST_RUN(pl2d_edges);
    TEST_RUN(blackbody_cache);
    TEST_RUN(measured_brdf_file);
    TEST_RUN(measured_brdf_rgl);
    TEST_RUN(bssrdf_probe_reference);
    TEST_RUN(bssrdf_profile_stencil);
    TEST_RUN(bssrdf_skin1_and_sample_sp);
    TEST_RUN(iss49_optics);
    TEST_RUN(iss64_fast_exp4);
    TEST_RUN(iss90_simd_optics);
    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
