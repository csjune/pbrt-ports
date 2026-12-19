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

static void test_vecmath_and_transform(void) {
    /* CoordinateSystem & Frame round-trip */
    Vec3f z = v3_norm(vec3(0.3f, -0.7f, 0.65f));
    Frame fr = frame_from_z(z);
    EXPECT_NEAR_F32(v3_dot(fr.x, fr.y), 0.0f, 1e-6f);
    EXPECT_NEAR_F32(v3_dot(fr.x, fr.z), 0.0f, 1e-6f);
    EXPECT_NEAR_F32(v3_dot(fr.y, fr.z), 0.0f, 1e-6f);
    EXPECT_NEAR_F32(v3_len(fr.x), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(v3_len(fr.y), 1.0f, 1e-6f);
    Vec3f v = vec3(1.5f, -2.25f, 0.75f);
    Vec3f v_rt = frame_from_local(fr, frame_to_local(fr, v));
    EXPECT_NEAR_F32(v_rt.x, v.x, 1e-5f);
    EXPECT_NEAR_F32(v_rt.y, v.y, 1e-5f);
    EXPECT_NEAR_F32(v_rt.z, v.z, 1e-5f);

    /* EqualAreaSquareToSphere <-> EqualAreaSphereToSquare round-trip */
    PbrtRNG rng = pbrt_rng_make(42, PBRT_PCG32_DEFAULT_STATE);
    for (i32 i = 0; i < 256; ++i) {
        Vec2f uv = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        Vec3f d = pbrt_equal_area_square_to_sphere(uv);
        EXPECT_NEAR_F32(v3_len(d), 1.0f, 1e-5f);
        Vec2f uv2 = pbrt_equal_area_sphere_to_square(d);
        EXPECT_NEAR_F32(uv2.x, uv.x, 2e-4f);
        EXPECT_NEAR_F32(uv2.y, uv.y, 2e-4f);
    }

    /* Transform compose/invert/swaps_handedness */
    Transform t = xf_compose(xf_translate(vec3(3.0f, -2.0f, 5.0f)),
                             xf_compose(xf_rotate(37.0f, vec3(1.0f, 2.0f, 3.0f)),
                                        xf_scale(-2.0f, 3.0f, 1.5f)));
    EXPECT_TRUE(t.swaps_handedness);
    Vec3f p = vec3(1.0f, -4.0f, 2.5f);
    Vec3f tp = xf_point(&t, p);
    Vec3f rt = xf_inv_point(&t, tp);
    EXPECT_NEAR_F32(rt.x, p.x, 1e-4f);
    EXPECT_NEAR_F32(rt.y, p.y, 1e-4f);
    EXPECT_NEAR_F32(rt.z, p.z, 1e-4f);

    /* OffsetRayOrigin strictly moves away from surface along n */
    Vec3f po = pbrt_offset_ray_origin(vec3(0.0f, 0.0f, 0.0f), vec3(1e-5f, 1e-5f, 1e-5f),
                                      vec3(0.0f, 0.0f, 1.0f), vec3(0.0f, 0.0f, 1.0f));
    EXPECT_TRUE(po.z > 1e-5f);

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
    EXPECT_NEAR_F32(pbrt_linear_pdf(0.4f, 0.0f, 0.0f), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_linear_pdf(-0.1f, 0.0f, 0.0f), 0.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_sample_linear(0.37f, 0.0f, 0.0f), 0.37f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_invert_linear_sample(0.37f, 0.0f, 0.0f), 0.37f, 1e-6f);

    /* #571 Bilinear zero-weight fallback */
    const f32 wzero[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
    EXPECT_NEAR_F32(pbrt_bilinear_pdf(vec2(0.4f, 0.6f), wzero), 1.0f, 1e-6f);
    Vec2f sb0 = pbrt_sample_bilinear(vec2(0.4f, 0.6f), wzero);
    EXPECT_NEAR_F32(sb0.x, 0.4f, 1e-6f);
    EXPECT_NEAR_F32(sb0.y, 0.6f, 1e-6f);
    Vec2f ib0 = pbrt_invert_bilinear_sample(vec2(0.4f, 0.6f), wzero);
    EXPECT_NEAR_F32(ib0.x, 0.4f, 1e-6f);
    EXPECT_NEAR_F32(ib0.y, 0.6f, 1e-6f);

    /* #571 Degenerate {0, 0, 1, 1} at u.y = 0 must NOT produce NaN */
    const f32 wdeg[4] = { 0.0f, 0.0f, 1.0f, 1.0f };
    Vec2f sdeg = pbrt_sample_bilinear(vec2(0.35f, 0.0f), wdeg);
    EXPECT_TRUE(!c_isnanf(sdeg.x) && !c_isnanf(sdeg.y));
    EXPECT_NEAR_F32(sdeg.y, 0.0f, 1e-6f);
    EXPECT_NEAR_F32(sdeg.x, 0.35f, 1e-6f);

    /* Non-degenerate bilinear Sample <-> Invert round-trip */
    const f32 wgen[4] = { 1.0f, 3.0f, 2.0f, 5.0f };
    Vec2f u = vec2(0.27f, 0.73f);
    Vec2f p = pbrt_sample_bilinear(u, wgen);
    Vec2f u_rt = pbrt_invert_bilinear_sample(p, wgen);
    EXPECT_NEAR_F32(u_rt.x, u.x, 1e-5f);
    EXPECT_NEAR_F32(u_rt.y, u.y, 1e-5f);

    /* AliasTable vs exact weights */
    const f32 aw[5] = { 1.0f, 2.0f, 0.5f, 4.5f, 2.0f };
    AliasTable at;
    pbrt_alias_init(&at, aw, 5);
    i32 hist[5] = {0};
    const i32 N = 20000;
    for (i32 i = 0; i < N; ++i) {
        f32 uu = ((f32)i + 0.5f) / (f32)N;
        f32 pmf = 0.0f;
        i32 k = pbrt_alias_sample(&at, uu, &pmf, nullptr);
        EXPECT_TRUE(k >= 0 && k < 5);
        EXPECT_NEAR_F32(pmf, aw[k] / 10.0f, 1e-6f);
        ++hist[k];
    }
    for (i32 k = 0; k < 5; ++k)
        EXPECT_NEAR_F32((f32)hist[k] / (f32)N, aw[k] / 10.0f, 0.01f);
    pbrt_alias_destroy(&at);

    /* PiecewiseConstant2D sample/pdf/invert */
    const f32 pdata[4] = { 1.0f, 2.0f, 3.0f, 4.0f };
    PiecewiseConstant2D pc2;
    pbrt_pc2d_init(&pc2, pdata, 2, 2, bounds2f_make(vec2(0, 0), vec2(1, 1)));
    f32 pdf2 = 0.0f;
    Vec2f sp2 = pbrt_pc2d_sample(&pc2, vec2(0.6f, 0.8f), &pdf2, nullptr);
    EXPECT_NEAR_F32(pdf2, pbrt_pc2d_pdf(&pc2, sp2), 1e-5f);
    Vec2f inv2;
    EXPECT_TRUE(pbrt_pc2d_invert(&pc2, sp2, &inv2));
    EXPECT_NEAR_F32(inv2.x, 0.6f, 1e-5f);
    EXPECT_NEAR_F32(inv2.y, 0.8f, 1e-5f);
    pbrt_pc2d_destroy(&pc2);
}

static void test_v4_arithmetic(void) {
    /* CPU v4 FastExp / Blackbody (550 nm). Ordinary exp is not the same
     * function. Allow small logf/Fresnel differences in BeamDiffusion. */
    EXPECT_EQ_I64(f32_to_u32(pbrt_fast_exp(1.0f)), 0x402df485);
    EXPECT_EQ_I64(f32_to_u32(pbrt_blackbody(550.0f, 2700.0f)), 0x52089c92);
    EXPECT_EQ_I64(f32_to_u32(pbrt_blackbody(550.0f, 6500.0f)), 0x561ca713);
    EXPECT_EQ_I64(f32_to_u32(pbrt_fresnel_moment1(0.8f)), 0x3cd8b709);
    EXPECT_EQ_I64(f32_to_u32(pbrt_fresnel_moment2(1.5f)), 0x3e1de4b5);
    EXPECT_NEAR_F32(pbrt_beam_diffusion_ms(0.75f, 0.25f, 0.0f, 1.5f, 0.5f),
                    0.0132634351f, 3e-7f);
    EXPECT_NEAR_F32(pbrt_beam_diffusion_ss(0.75f, 0.25f, 0.0f, 1.5f, 0.5f),
                    0.005918721668f, 1e-7f);

    /* A plain float dot loses the unit term; a plain double dot does too. */
    Mat4 a = {0}, b = {0};
    a.m[0][0] = 0x1p60f;
    a.m[0][1] = 1.0f;
    a.m[0][2] = -0x1p60f;
    b.m[0][0] = b.m[1][0] = b.m[2][0] = 1.0f;
    EXPECT_TRUE(mat4_mul(a, b).m[0][0] == 1.0f);

    /* (7 * 1) / 3 differs by one ulp from 7 * (1 / 3). */
    const f32 w[3] = {7.0f, 0.0f, 0.0f};
    PiecewiseConstant1D d;
    pbrt_pc1d_init(&d, w, 3, 0.0f, 1.0f);
    EXPECT_EQ_I64(f32_to_u32(d.func_int), 0x40155555);
    pbrt_pc1d_destroy(&d);
    /* Rounding the double total to Float is intentional; an overflowed
     * total must not turn a valid distribution into two zero PMFs. */
    const f32 skew[2] = {1.0f, 0x1p-24f};
    const f32 hdr[2] = {0x1p127f, 0x1p127f};
    AliasTable table;
    pbrt_alias_init(&table, skew, 2);
    EXPECT_TRUE(table.bins[0].p == 1.0f && table.bins[1].p == 0x1p-24f);
    pbrt_alias_destroy(&table);
    pbrt_alias_init(&table, hdr, 2);
    EXPECT_TRUE(table.bins[0].p == 0.5f && table.bins[1].p == 0.5f);
    pbrt_alias_destroy(&table);
}

static void test_cdf_windows(void) {
    const i32 sizes[] = { 15, 16, 17, 32, 48, 63, 64, 65, 257, 4097 };
    f32 weights[4097];
    for (usize k = 0; k < ARRAY_LEN(sizes); ++k) {
        i32 n = sizes[k];
        for (i32 mode = 0; mode < 3; ++mode) {
            for (i32 i = 0; i < n; ++i) {
                /* Empty, long plateaus, and dense distributions. */
                weights[i] = mode == 0 ? 0.0f : mode == 1 ? (f32)(i == n / 3 || i == n - 2)
                                                          : (f32)((i * 31) % 17);
            }
            PiecewiseConstant1D d;
            pbrt_pc1d_init(&d, weights, n, -2.0f, 3.0f);
            for (i32 i = 0; i <= n; ++i) {
                f32 knot = d.cdf[i];
                f32 probes[] = { pbrt_next_float_down(knot), knot, pbrt_next_float_up(knot), (f32)i / n };
                for (usize j = 0; j < ARRAY_LEN(probes); ++j) {
                    f32 u = probes[j], pdf;
                    i32 off;
                    f32 x = pbrt_pc1d_sample(&d, u, &pdf, &off);
                    i32 ref = (i32)pbrt_find_interval_f32((usize)n + 1, d.cdf, u);
                    EXPECT_EQ_I64(off, ref);
                    EXPECT_EQ_I64(f32_to_u32(pdf), f32_to_u32(d.func_int > 0 ? d.func[ref] / d.func_int : 0.0f));
                    f32 du = u - d.cdf[ref], width = d.cdf[ref + 1] - d.cdf[ref];
                    if (width > 0.0f) du /= width;
                    f32 expected = f32_lerp(((f32)ref + du) / (f32)n, d.min_val, d.max_val);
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
                        f32 ref = pbrt_sobol_sample(idx, 0, s.randomize, h);
                        EXPECT_EQ_I64(f32_to_u32(pbrt_sampler_get_1d(&s)), f32_to_u32(ref));
                    } else {
                        u64 h = pbrt_hash_i32_2(s.dimension + 2, s.seed);
                        Vec2f actual = pbrt_sampler_get_2d(&s);
                        f32 x = pbrt_sobol_sample(idx, 0, s.randomize, (u32)h);
                        f32 y = pbrt_sobol_sample(idx, 1, s.randomize, (u32)(h >> 32));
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
                f32 actual = pbrt_sampler_get_1d(&s);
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
                    f32 ref = pbrt_sobol_sample(s.sobol_index, first + j, s.randomize, h);
                    EXPECT_EQ_I64(f32_to_u32(j ? pair.y : pair.x), f32_to_u32(ref));
                }
            }
        }
        pbrt_sampler_destroy(&s);
    }
}

static void test_samplers(void) {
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
            f32 u1 = pbrt_sampler_get_1d(&s);
            Vec2f u2 = pbrt_sampler_get_2d(&s);
            EXPECT_TRUE(px.x >= 0.0f && px.x < 1.0f && px.y >= 0.0f && px.y < 1.0f);
            EXPECT_TRUE(u1 >= 0.0f && u1 < 1.0f);
            EXPECT_TRUE(u2.x >= 0.0f && u2.x < 1.0f && u2.y >= 0.0f && u2.y < 1.0f);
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

static void test_spectrum_and_nikon_d850(void) {
    /* SampledWavelengths & idempotent TerminateSecondary */
    SampledWavelengths swl = pbrt_swl_sample_visible(0.314159f);
    f32 orig_p0 = swl.pdf[0];
    EXPECT_TRUE(!swl.secondary_terminated);
    EXPECT_TRUE(swl.pdf[0] > 0.0f && swl.pdf[1] > 0.0f && swl.pdf[2] > 0.0f && swl.pdf[3] > 0.0f);

    pbrt_swl_terminate_secondary(&swl);
    EXPECT_TRUE(swl.secondary_terminated);
    EXPECT_NEAR_F32(swl.pdf[0], orig_p0 * 0.25f, 1e-7f);
    EXPECT_NEAR_F32(swl.pdf[1], 0.0f, 1e-9f);
    EXPECT_NEAR_F32(swl.pdf[2], 0.0f, 1e-9f);
    EXPECT_NEAR_F32(swl.pdf[3], 0.0f, 1e-9f);

    /* Idempotency check */
    pbrt_swl_terminate_secondary(&swl);
    EXPECT_NEAR_F32(swl.pdf[0], orig_p0 * 0.25f, 1e-7f);

    /* RGBToSpectrumTable (#embed) round-trip under D65 */
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    Vec3f target_rgb = vec3(0.75f, 0.32f, 0.18f);
    RGBSigmoidPoly poly = pbrt_rgb2spec_lookup(srgb, target_rgb);
    f64 X = 0.0, Y = 0.0, Z = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        f64 r = (f64)pbrt_sigmoid_poly_eval(poly, lam);
        f64 ill = (f64)pbrt_named_spectrum_eval(srgb->illuminant_id, lam);
        X += r * ill * (f64)g_spec_CIE_X[k];
        Y += r * ill * (f64)g_spec_CIE_Y[k];
        Z += r * ill * (f64)g_spec_CIE_Z[k];
    }
    Vec3f xyz = vec3((f32)(X / PBRT_CIE_Y_INTEGRAL),
                     (f32)(Y / PBRT_CIE_Y_INTEGRAL),
                     (f32)(Z / PBRT_CIE_Y_INTEGRAL));
    Vec3f rt_rgb = mat3_mul_vec(srgb->rgb_from_xyz, xyz);
    EXPECT_NEAR_F32(rt_rgb.x, target_rgb.x, 3e-3f);
    EXPECT_NEAR_F32(rt_rgb.y, target_rgb.y, 3e-3f);
    EXPECT_NEAR_F32(rt_rgb.z, target_rgb.z, 3e-3f);

    /* Blackbody normalized peak == 1.0 */
    f32 wien_nm = 2.8977721e-3f / 5500.0f * 1e9f;
    EXPECT_NEAR_F32(pbrt_blackbody_norm(wien_nm, 5500.0f), 1.0f, 1e-5f);

    /* Exact nikon_d850 @ 6000K XYZFromSensorRGB row 0 = [1.557633, 0.272587, 0.176340] */
    PixelSensor nikon;
    EXPECT_TRUE(pbrt_pixel_sensor_init(&nikon, "nikon_d850", srgb, 6000.0f, 1.0f));
    c_printf("    nikon_d850@6000K row0 = [%.6f, %.6f, %.6f]\n",
             (f64)nikon.xyz_from_sensor_rgb.m[0][0],
             (f64)nikon.xyz_from_sensor_rgb.m[0][1],
             (f64)nikon.xyz_from_sensor_rgb.m[0][2]);
    EXPECT_NEAR_F32(nikon.xyz_from_sensor_rgb.m[0][0], 1.557633f, 1e-5f);
    EXPECT_NEAR_F32(nikon.xyz_from_sensor_rgb.m[0][1], 0.272587f, 1e-5f);
    EXPECT_NEAR_F32(nikon.xyz_from_sensor_rgb.m[0][2], 0.176340f, 1e-5f);

    /* ToSensorRGB with terminated secondary wavelengths must not produce NaN */
    Vec3f srgb_val = pbrt_pixel_sensor_to_sensor_rgb(&nikon, spec_splat(1.0f), &swl);
    EXPECT_TRUE(!v3_has_nan(srgb_val) && srgb_val.y > 0.0f);

    /* Verify all 17 named camera sensors + cie1931 initialize cleanly */
    PixelSensor tmp;
    EXPECT_TRUE(pbrt_pixel_sensor_init(&tmp, "cie1931", srgb, 0.0f, 1.0f));
    EXPECT_NEAR_F32(tmp.xyz_from_sensor_rgb.m[0][0], 1.0f, 1e-6f);
    for (i32 id = 1; id <= PBRT_NUM_NAMED_SENSORS; ++id) {
        EXPECT_TRUE(pbrt_pixel_sensor_init(&tmp, pbrt_sensor_name(id), srgb, 0.0f, 1.0f));
    }
}

/* ============================================================================
 * 5. glass-BK7 Dispersive Dielectric + TerminateSecondary & Regularize()
 * ============================================================================ */

static void test_dielectric_bk7_and_regularize(void) {
    i32 bk7_id = pbrt_find_named_spectrum_id("glass-BK7");
    EXPECT_TRUE(bk7_id >= 0);

    f32 n_blue = pbrt_named_spectrum_eval(bk7_id, 420.0f);
    f32 n_red  = pbrt_named_spectrum_eval(bk7_id, 680.0f);
    EXPECT_TRUE(n_blue > n_red && n_blue > 1.52f && n_red > 1.51f);

    /* Spectral dielectric triggers TerminateSecondary idempotently */
    SampledWavelengths swl = pbrt_swl_sample_visible(0.2f);
    f32 p0_before = swl.pdf[0];
    PbrtBxDF glass = pbrt_bxdf_dielectric_spectral(bk7_id, tr_make(0.0f, 0.0f), &swl);
    EXPECT_TRUE(swl.secondary_terminated);
    EXPECT_NEAR_F32(swl.pdf[0], p0_before * 0.25f, 1e-7f);
    EXPECT_NEAR_F32(swl.pdf[1], 0.0f, 1e-9f);
    EXPECT_TRUE(pbrt_bxdf_is_pure_delta(&glass));

    Vec3f wo = v3_norm(vec3(0.4f, 0.0f, 0.916515f));
    BSDFSample sr = pbrt_bxdf_sample_f_swl(&glass, wo, 0.01f, vec2(0.5f, 0.5f),
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(sr.valid && bxdf_is_reflective(sr.flags));
    EXPECT_NEAR_F32(swl.pdf[0], p0_before * 0.25f, 1e-7f); /* still idempotent */

    BSDFSample st = pbrt_bxdf_sample_f_swl(&glass, wo, 0.99f, vec2(0.5f, 0.5f),
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(st.valid && bxdf_is_transmissive(st.flags));
    EXPECT_NEAR_F32(st.eta, glass.dielectric.eta, 1e-6f);

    /* TrowbridgeReitz Regularize() exact thresholds */
    TrowbridgeReitz tr = tr_make(0.01f, 0.12f);
    tr_regularize(&tr);
    EXPECT_NEAR_F32(tr.alpha_x, 0.1f, 1e-6f);
    EXPECT_NEAR_F32(tr.alpha_y, 0.24f, 1e-6f);

    TrowbridgeReitz tr2 = tr_make(0.22f, 0.5f);
    tr_regularize(&tr2);
    EXPECT_NEAR_F32(tr2.alpha_x, 0.3f, 1e-6f);
    EXPECT_NEAR_F32(tr2.alpha_y, 0.5f, 1e-6f);

    /* Conductor Cu default helper */
    SampledWavelengths swl_cu = pbrt_swl_sample_visible(0.5f);
    PbrtBxDF cu = pbrt_bxdf_conductor_cu(tr_make(0.15f, 0.15f), &swl_cu);
    BSDFSample scu = pbrt_bxdf_sample_f(&cu, wo, 0.5f, vec2(0.3f, 0.7f),
                                        PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(scu.valid && scu.pdf > 0.0f);
    EXPECT_NEAR_F32(pbrt_bxdf_pdf(&cu, wo, scu.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL),
                    scu.pdf, 1e-4f);
}

/* ============================================================================
 * 6. #551 CoatedDiffuse & CoatedConductor MIS Consistency
 * ============================================================================ */

static void test_coated_diffuse_551_mis(void) {
    Vec3f wo = v3_norm(vec3(0.3f, 0.4f, 0.866f));
    PbrtRNG rng = pbrt_rng_make(551, 999);

    /* (a) Smooth dielectric coat over albedo=1 diffuse (max_depth=64): exact 1.0 white furnace */
    PbrtBxDF cd_smooth1 = pbrt_bxdf_coated_diffuse(tr_make(0.0f, 0.0f), 1.5f, spec_splat(1.0f),
                                                   0.0f, spec_zero(), 0.0f, 64, 1, true);
    f64 sf_sum = 0.0;
    const i32 NS = 16000;
    for (i32 i = 0; i < NS; ++i) {
        f32 uc = pbrt_rng_f32(&rng);
        Vec2f u = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSDFSample bs = pbrt_bxdf_sample_f(&cd_smooth1, wo, uc, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(!bs.valid || bs.pdf_is_proportional);
        if (bs.valid && bs.pdf > 0.0f)
            sf_sum += (f64)(bs.f[0] * pbrt_abs_cos_theta(bs.wi) / bs.pdf);
    }
    f64 smooth_furnace = sf_sum / (f64)NS;
    c_printf("    CoatedDiffuse smooth white furnace (max_depth=64) = %.5f\n", smooth_furnace);
    EXPECT_NEAR_F64(smooth_furnace, 1.0, 0.02);

    /* (b) Rough dielectric coat (alpha=0.15): verify Sample_f == f_int AND #551 2-strategy MIS unbiasedness! */
    PbrtBxDF cd = pbrt_bxdf_coated_diffuse(tr_make(0.15f, 0.15f), 1.5f, spec_splat(1.0f),
                                           0.0f, spec_zero(), 0.0f, 10, 1, true);
    f64 bsdf_only = 0.0, nee_only = 0.0, mis_total = 0.0;
    const i32 N = 16000;
    f32 light_pdf = pbrt_uniform_hemisphere_pdf();
    for (i32 i = 0; i < N; ++i) {
        /* Strategy 1: BSDF Sample_f (uses bs.pdf for estimator, PDF(wo,wi) for MIS weight!) */
        f32 uc = pbrt_rng_f32(&rng);
        Vec2f u1 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSDFSample bs = pbrt_bxdf_sample_f(&cd, wo, uc, u1, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        EXPECT_TRUE(!bs.valid || bs.pdf_is_proportional);
        if (bs.valid && bs.pdf > 0.0f) {
            f64 contrib = (f64)(bs.f[0] * pbrt_abs_cos_theta(bs.wi) / bs.pdf);
            bsdf_only += contrib;
            f32 mis_p = pbrt_bxdf_pdf(&cd, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_TRUE(mis_p > 0.0f && !c_isnanf(mis_p));
            f32 w_b = pbrt_power_heuristic(1, mis_p, 1, light_pdf);
            mis_total += (f64)w_b * contrib;
        }

        /* Strategy 2: Uniform hemisphere NEE (uses f() and independent-RNG PDF(wo,wi) for MIS!) */
        Vec2f u2 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        Vec3f wi = pbrt_sample_uniform_hemisphere(u2);
        SampledSpectrum fv = pbrt_bxdf_f(&cd, wo, wi, PBRT_TRANSPORT_RADIANCE);
        f32 pv = pbrt_bxdf_pdf(&cd, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        if (fv[0] > 0.0f) EXPECT_TRUE(pv > 0.0f);
        f64 contrib_l = (f64)(fv[0] * pbrt_abs_cos_theta(wi) / light_pdf);
        nee_only += contrib_l;
        f32 w_l = pbrt_power_heuristic(1, light_pdf, 1, pv);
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
    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    i32 id_eta = pbrt_find_named_spectrum_id("metal-Cu-eta");
    i32 id_k   = pbrt_find_named_spectrum_id("metal-Cu-k");
    PbrtBxDF cc = pbrt_bxdf_coated_conductor(tr_make(0.02f, 0.02f), 1.5f,
                                             tr_make(0.05f, 0.05f),
                                             pbrt_named_spectrum_sample(id_eta, &swl),
                                             pbrt_named_spectrum_sample(id_k, &swl),
                                             0.0f, spec_zero(), 0.0f, 10, 1, true);
    pbrt_bxdf_regularize(&cc);
    EXPECT_NEAR_F32(cc.layered.top_tr.alpha_x, 0.1f, 1e-6f);
    EXPECT_NEAR_F32(cc.layered.bottom_tr.alpha_x, 0.1f, 1e-6f);
    BSDFSample scc = pbrt_bxdf_sample_f(&cc, wo, 0.5f, vec2(0.4f, 0.6f),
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
        f32 h = -1.0f + 2.0f * (((f32)ih + 0.5f) / (f32)N_H);
        PbrtBxDF hair = pbrt_bxdf_hair(h, 1.55f, spec_zero(), 0.3f, 0.3f, 0.0f);
        Vec3f wo = v3_norm(vec3(0.35f, 0.6f, 0.71937f));
        f64 sub = 0.0;
        for (i32 i = 0; i < N_S; ++i) {
            f32 uc = pbrt_rng_f32(&rng);
            Vec2f u = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
            BSDFSample bs = pbrt_bxdf_sample_f(&hair, wo, uc, u, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
            EXPECT_TRUE(bs.valid && bs.pdf > 0.0f);
            if (i < 8) {
                f32 p_eval = pbrt_bxdf_pdf(&hair, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
                EXPECT_NEAR_F32(p_eval, bs.pdf, 1e-4f);
            }
            sub += (f64)(bs.f[0] * pbrt_abs_cos_theta(bs.wi) / bs.pdf);
        }
        total += sub / (f64)N_S;
    }
    f64 furnace = total / (f64)N_H;
    c_printf("    HairBxDF white furnace (sigma_a=0) = %.5f\n", furnace);
    EXPECT_NEAR_F64(furnace, 1.0, 0.02);

    /* Concentration & reflectance sigma_a helpers */
    SampledWavelengths swl = pbrt_swl_sample_visible(0.4f);
    SampledSpectrum sa_c = pbrt_hair_sigma_a_from_concentration(1.3f, 0.0f, &swl);
    EXPECT_TRUE(sa_c[0] > 0.0f && !spec_has_nan(sa_c));
    SampledSpectrum sa_r = pbrt_hair_sigma_a_from_reflectance(spec_splat(0.4f), 0.3f);
    EXPECT_TRUE(sa_r[0] > 0.0f && !spec_has_nan(sa_r));
}

/* ============================================================================
 * 8. MeasuredBxDF RGL Binary Tensor Loader + Eval / Sample / PDF
 * ============================================================================ */

static void append_bytes(u8 *buf, usize *pos, const void *src, usize n) {
    memcpy(buf + *pos, src, n);
    *pos += n;
}

static void test_pl2d_specializations(void) {
    const f32 phi[] = {-3, 0, 3}, theta[] = {0, 0.3f, 1.5f}, wl[] = {390, 470, 600, 730};
    const f32 *axes[] = {phi, theta, wl};
    f32 data[3 * 3 * 4 * 12];
    PbrtRNG rng = pbrt_rng_make(74, 37);
    for (usize i = 0; i < sizeof(data) / sizeof(data[0]); ++i) data[i] = pbrt_rng_f32(&rng);
    for (i32 n = 1; n <= 3; ++n) {
        PiecewiseLinear2D grid, spectra;
        i32 res[] = {n, 3, 4};
        pbrt_pl2d_init(&grid, data, 4, 3, 2, res, axes, true, true);
        pbrt_pl2d_init(&spectra, data, 4, 3, 3, res, axes, false, false);
        for (i32 i = 0; i < 64; ++i) {
            f32 params[] = {7 * pbrt_rng_f32(&rng) - 3.5f, 2 * pbrt_rng_f32(&rng), 0};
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
            f32x4 lambda = {360, 464.5f, 613.2f, 830};
            f32x4 values = pbrt_pl2d_eval_spectra(&spectra, u, &a, lambda);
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
    SampledWavelengths swl = { .lambda = {360, 473.3f, 661.1f, 830} };
    PbrtBlackbodyCache cache = {};
    for (i32 i = 1; i <= 300; ++i) {
        f32 T = 41.25f * i;
        f32 peak = pbrt_blackbody((2.8977721e-3f / T) * 1e9f, T);
        SampledSpectrum norm = pbrt_blackbody_cached(T, true, &swl, &cache);
        SampledSpectrum raw = pbrt_blackbody_cached(T, false, &swl, &cache);
        for (i32 j = 0; j < 4; ++j) {
            f32 scalar = pbrt_blackbody(swl.lambda[j], T);
            EXPECT_NEAR_F32(raw[j], scalar, 0);
            EXPECT_NEAR_F32(norm[j], scalar * (1.0f / peak), 0);
        }
    }
}

static void test_measured_brdf_rgl(void) {
    /* Construct a valid minimal isotropic RGL binary tensor_file in memory */
    f32 phi_i[1]     = { 0.0f };
    f32 theta_i[2]   = { 0.0f, PBRT_PI_OVER_2 };
    f32 wls[2]       = { 400.0f, 700.0f };
    f32 ndf[4]       = { 1.0f, 1.0f, 1.0f, 1.0f };
    f32 sigma[4]     = { 0.5f, 0.5f, 0.5f, 0.5f };
    f32 vndf[8]      = { 1, 2, 1, 2,  1, 2, 1, 2 };
    f32 lum[8]       = { 1, 1, 2, 2,  1, 1, 2, 2 };
    f32 spec_d[16];
    for (i32 i = 0; i < 16; ++i) spec_d[i] = 0.25f + 0.02f * (f32)i;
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

    SampledWavelengths swl = pbrt_swl_sample_visible(0.42f);
    PbrtBxDF mb = pbrt_bxdf_measured(mdata, &swl);
    Vec3f wo = v3_norm(vec3(0.25f, 0.1f, 0.963f));
    BSDFSample bs = pbrt_bxdf_sample_f(&mb, wo, 0.5f, vec2(0.37f, 0.61f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_TRUE(bs.valid && bs.pdf > 0.0f && !spec_has_nan(bs.f));
    f32 pe = pbrt_bxdf_pdf(&mb, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    SampledSpectrum fe = pbrt_bxdf_f(&mb, wo, bs.wi, PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(pe, bs.pdf, 1e-3f);
    EXPECT_NEAR_F32(fe[0], bs.f[0], 1e-3f);

    pbrt_measured_brdf_destroy(mdata);
}

/* ============================================================================
 * 9. TabulatedBSSRDF: Skin1 rhoEff, SubsurfaceFromDiffuse & SampleSp Probe
 * ============================================================================ */

/* Infinite plane z=0 probe callback for verifying SampleSp unbiasedness */
static u64 plane_z0_probe(void *ctx, Vec3f p0, Vec3f p1, BSSRDFProbeHit *hits, f32 u) {
    (void)ctx;
    (void)u;
    f32 dz = p1.z - p0.z;
    if (c_fabsf(dz) < 1e-12f) return 0;
    f32 t = -p0.z / dz;
    if (t < 0.0f || t > 1.0f) return 0;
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

/* Unit extinction isolates the two different interpolation orders. Combine
 * endpoint and interior albedos with both radius knots and their midpoints. */
static void test_bssrdf_profile_stencil(void) {
    const BSSRDFTable *t = pbrt_bssrdf_table_get(0.0f, 1.33f);
    SampledSpectrum rho = spec_make(0.0f, 1.0f, 0.45f, 0.72f);
    TabulatedBSSRDF b;
    pbrt_bssrdf_init(&b, vec3(0, 0, 0), vec3(0, 0, 1), vec3(0, 0, 1), 1.33f,
                     1.0f - rho, rho, t);
    for (i32 n = 0; n < 2 * PBRT_BSSRDF_N_RADIUS - 1; ++n) {
        f32 r = t->radius_samples[n / 2];
        if (n & 1) r = 0.5f * (r + t->radius_samples[n / 2 + 1]);
        f32 rw[4];
        i32 off;
        bool ok = pbrt_catmull_rom_weights(t->radius_samples, PBRT_BSSRDF_N_RADIUS, r, &off, rw);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        SampledSpectrum sr = pbrt_bssrdf_eval_sr(&b, r), pdf = pbrt_bssrdf_pdf_sr(&b, r);
        for (i32 i = 0; i < 4; ++i) {
            f32 value = 0.0f, density = 0.0f;
            for (i32 j = 0; j < 4; ++j) {
                f32 w = b.rho_weights[i][j];
                if (w == 0.0f) continue;
                for (i32 k = 0; k < 4; ++k) {
                    if (rw[k] == 0.0f) continue;
                    f32 tap = t->profile[(b.rho_offset[i] + j) * PBRT_BSSRDF_N_RADIUS + off + k];
                    value += (w * rw[k]) * tap;
                    density += tap * w * rw[k];
                }
            }
            if (r != 0.0f) {
                value /= 2.0f * PBRT_PI * r;
                density /= 2.0f * PBRT_PI * r;
            }
            density = b.rho_eff[i] > 0.0f ? density / b.rho_eff[i] : 0.0f;
            EXPECT_EQ_I64(f32_to_u32(sr[i]), f32_to_u32(f32_max(0.0f, value)));
            EXPECT_EQ_I64(f32_to_u32(pdf[i]), f32_to_u32(f32_max(0.0f, density)));
        }
    }
}

static void test_hair_low_absorption(void) {
    PbrtBxDF hair = pbrt_bxdf_hair(0, 1.55f, spec_splat(0.00005f), .3f, .3f, 0);
    Vec3f wo = vec3(0, .6f, .8f), wi = vec3(0, -.6f, -.8f);
    SampledSpectrum f = pbrt_bxdf_f(&hair, wo, wi, PBRT_TRANSPORT_RADIANCE);
    f32 pdf = pbrt_bxdf_pdf(&hair, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    // pbrt-v4 reference; its longitudinal lobe uses FastExp rather than exp.
    EXPECT_NEAR_F32(f[0], 6.65904331f, 0.001f);
    EXPECT_NEAR_F32(pdf, 5.32776833f, 0.001f);
}

static void test_bssrdf_skin1_and_sample_sp(void) {
    const SubsurfacePreset *skin1 = pbrt_find_subsurface_preset("Skin1");
    EXPECT_TRUE(skin1 != nullptr);
    if (!skin1) return;

    /* Exact pbrt-v4 BSSRDFTable at g=0, eta=1.33 (and verify cache returns same ptr) */
    const BSSRDFTable *tbl = pbrt_bssrdf_table_get(0.0f, 1.33f);
    const BSSRDFTable *tbl2 = pbrt_bssrdf_table_get(0.0f, 1.33f);
    EXPECT_TRUE(tbl != nullptr && tbl == tbl2);

    /* Skin1 single-scattering albedos for RGB channels */
    f32 ss[3] = { skin1->sigma_prime_s.x, skin1->sigma_prime_s.y, skin1->sigma_prime_s.z };
    f32 sa[3] = { skin1->sigma_a.x,       skin1->sigma_a.y,       skin1->sigma_a.z       };
    f32 rho_eff_133[3];
    for (i32 c = 0; c < 3; ++c) {
        f32 rho = ss[c] / (ss[c] + sa[c]);
        rho_eff_133[c] = pbrt_bssrdf_eval_rho_eff(tbl, rho);
    }
    const BSSRDFTable *tbl15 = pbrt_bssrdf_table_get(0.0f, 1.5f);
    f32 rho_eff_15[3];
    for (i32 c = 0; c < 3; ++c) {
        f32 rho = ss[c] / (ss[c] + sa[c]);
        rho_eff_15[c] = pbrt_bssrdf_eval_rho_eff(tbl15, rho);
    }
    c_printf("    Skin1 rhoEff(g=0, eta=1.33) = [%.5f, %.5f, %.5f]\n",
             (f64)rho_eff_133[0], (f64)rho_eff_133[1], (f64)rho_eff_133[2]);
    c_printf("    Skin1 rhoEff(g=0, eta=1.50) = [%.5f, %.5f, %.5f]\n",
             (f64)rho_eff_15[0], (f64)rho_eff_15[1], (f64)rho_eff_15[2]);

    /* Target Skin1 rhoEff(g=0, eta=1.5) = [0.36927, 0.16908, 0.09171] within < 0.2% relative error */
    const f32 ref[3] = { 0.36927f, 0.16908f, 0.09171f };
    for (i32 c = 0; c < 3; ++c) {
        f32 rel_err = c_fabsf(rho_eff_15[c] - ref[c]) / ref[c];
        EXPECT_TRUE(rel_err < 0.002f);
    }

    /* SubsurfaceFromDiffuse round-trip */
    SampledSpectrum target_re = spec_make(0.6f, 0.4f, 0.2f, 0.8f);
    SampledSpectrum mfp = spec_make(1.0f, 0.5f, 0.25f, 2.0f);
    SampledSpectrum out_sa, out_ss;
    pbrt_subsurface_from_diffuse(tbl, target_re, mfp, &out_sa, &out_ss);
    for (i32 c = 0; c < 4; ++c) {
        f32 st = out_sa[c] + out_ss[c];
        EXPECT_NEAR_F32(1.0f / st, mfp[c], 1e-4f);
        f32 re_back = pbrt_bssrdf_eval_rho_eff(tbl, out_ss[c] / st);
        EXPECT_NEAR_F32(re_back, target_re[c], 5e-4f);
    }

    /* SampleSp Monte Carlo unbiasedness over infinite plane z=0 across all 4 wavelengths */
    TabulatedBSSRDF bssrdf;
    SampledSpectrum sa4 = spec_make(0.032f, 0.17f, 0.48f, 0.10f);
    SampledSpectrum ss4 = spec_make(0.74f,  0.88f, 1.01f, 0.80f);
    pbrt_bssrdf_init(&bssrdf, vec3(0, 0, 0), vec3(0, 0, 1), vec3(0, 0, 1), 1.33f, sa4, ss4, tbl);

    PbrtRNG rng = pbrt_rng_make(888, 2026);
    f64 est[4] = { 0, 0, 0, 0 };
    const i32 NS = 16000;
    for (i32 i = 0; i < NS; ++i) {
        f32 u1 = pbrt_rng_f32(&rng);
        Vec2f u2 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSSRDFSample samp;
        if (pbrt_bssrdf_sample_sp(&bssrdf, u1, u2, plane_z0_probe, nullptr, &samp)) {
            /* Hero-wavelength MIS estimator: Sp[c] / pdf[0] (importance sampled by wavelength 0) */
            if (samp.pdf[0] > 0.0f) {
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

int c_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    c_printf("=== P2-A Core Optics Unit & Parity Test Suite ===\n");
    TEST_RUN(vecmath_and_transform);
    TEST_RUN(sampling_571_and_distributions);
    TEST_RUN(v4_arithmetic);
    TEST_RUN(cdf_windows);
    TEST_RUN(zsobol_pixel_cache);
    TEST_RUN(sobol_simd);
    TEST_RUN(samplers);
    TEST_RUN(spectrum_and_nikon_d850);
    TEST_RUN(dielectric_bk7_and_regularize);
    TEST_RUN(coated_diffuse_551_mis);
    TEST_RUN(hair_low_absorption);
    TEST_RUN(hair_white_furnace);
    TEST_RUN(pl2d_specializations);
    TEST_RUN(blackbody_cache);
    TEST_RUN(measured_brdf_rgl);
    TEST_RUN(bssrdf_profile_stencil);
    TEST_RUN(bssrdf_skin1_and_sample_sp);
    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
