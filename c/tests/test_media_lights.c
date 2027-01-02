/*
 * tests/test_media_lights.c — Comprehensive Zero-CRT unit & real-asset parity tests
 * for geo/media.{h,c} and geo/lights.{h,c}.
 */

#include "sys/types.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/io_fmt.h"
#include "sys/test_harness.h"
#include "codec/codec.h"
#include "nanovdb_fixture.h"
#include "core/vecmath.h"
#include "core/transform.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "core/texture.h"
#include "geo/media.h"
#include "geo/shapes.h"
#include "geo/lights.h"

static const char *const BUNNY_NVDB_REL = "bunny-cloud/bunny_cloud.nvdb";
static const char *const FIRE_NVDB_REL = "explosion/fire.nvdb";
static const char *const PAVILION_NIGHT_EXR_REL = "barcelona-pavilion/textures/night.exr";

static SampledWavelengths make_fixed_swl(Float u) {
    return pbrt_swl_sample_uniform(u, PBRT_LAMBDA_MIN, PBRT_LAMBDA_MAX);
}

static SampledWavelengths rotate_swl(SampledWavelengths swl, i32 shift) {
    SampledWavelengths out = swl;
    for (i32 i = 0; i < 4; ++i) {
        i32 j = (i + shift) & 3;
        out.lambda[i] = swl.lambda[j];
        out.pdf[i]    = swl.pdf[j];
    }
    return out;
}

static CImage make_synth_image(i32 w, i32 h, Vec3f (*fn)(i32 x, i32 y, i32 w, i32 h)) {
    CImage img = {};
    img.width = w;
    img.height = h;
    img.n_channels = 3;
    img.fmt = CIMG_FMT_FLOAT;
    img.colorspace = CIMG_CS_SRGB;
    img.pixels_f32 = (f32 *)sys_alloc((usize)w * (usize)h * 3u * sizeof(f32));
    for (i32 y = 0; y < h; ++y) {
        for (i32 x = 0; x < w; ++x) {
            Vec3f c = fn(x, y, w, h);
            usize idx = ((usize)y * (usize)w + (usize)x) * 3u;
            img.pixels_f32[idx + 0] = c.x;
            img.pixels_f32[idx + 1] = c.y;
            img.pixels_f32[idx + 2] = c.z;
        }
    }
    return img;
}

/* Numerical midpoint Beer-Lambert transmittance along [0, t_max] */
static SampledSpectrum numerical_transmittance(const PbrtMedium *m, Ray ray, Float t_max,
                                               const SampledWavelengths *swl, i32 n_steps) {
    Float dir_len = v3_len(ray.d);
    ray.d = v3_scale(ray.d, PBRT_F(1.0) / dir_len);
    t_max *= dir_len;

    Float dt = t_max / (Float)n_steps;
    SampledSpectrum tau = spec_zero();
    for (i32 i = 0; i < n_steps; ++i) {
        Float t = ((Float)i + PBRT_F(0.5)) * dt;
        Vec3f p = ray_at(ray, t);
        PbrtMediumProps mp = pbrt_medium_sample_point(m, p, swl);
        tau += (mp.sigma_a + mp.sigma_s) * spec_splat(dt);
    }
    return (SampledSpectrum){ cf_exp(-tau[0]), cf_exp(-tau[1]), cf_exp(-tau[2]), cf_exp(-tau[3]) };
}

/* ============================================================================
 * 1. HomogeneousMedium + Presets + MediumStore
 * ============================================================================ */

/* DenselySampledSpectrum from the CPU fog_point control. The first RGB
 * distinguishes channel division, the second isolates the sigmoid square. */
static void test_fog_spectra(void) {
    const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    const Vec3f rgb[] = {{PBRT_F(.15), PBRT_F(.10), PBRT_F(.05)}, {PBRT_F(.10), PBRT_F(.15), PBRT_F(.20)}};
    const Float expected[][4] = {
        {PBRT_F(0.0278721489), PBRT_F(0.03983360529), PBRT_F(0.1331357062), PBRT_F(0.1658870727)},
        {PBRT_F(0.2294083089), PBRT_F(0.2127260417), PBRT_F(0.1170311496), PBRT_F(0.073500745)},
    };
    SampledWavelengths sw = {.lambda = {365, 410, 608, 710}};
    for (int j = 0; j < 2; ++j) {
        PbrtSpecParam baked = pbrt_spec_param_rgb_unbounded(cs, rgb[j]);
        PbrtSpecParam live = baked;
        live.baked_valid = false;
        PbrtSpectrum tex = pbrt_spec_rgb_unbounded(rgb[j], PBRT_CS_SRGB);
        PbrtSpectrum uncached = tex;
        uncached.baked_valid = false;
        SampledSpectrum t = pbrt_spectrum_eval(&tex, &sw);
        SampledSpectrum u = pbrt_spectrum_eval(&uncached, &sw);
        SampledSpectrum a = pbrt_spec_param_sample_tabulated(&baked, &sw);
        SampledSpectrum b = pbrt_spec_param_sample_tabulated(&live, &sw);
        for (int i = 0; i < 4; ++i) {
#ifndef PBRT_FLOAT_AS_DOUBLE
            EXPECT_TRUE(t[i] == expected[j][i]);
            EXPECT_TRUE(u[i] == expected[j][i]);
            EXPECT_TRUE(pbrt_spectrum_eval_lambda(&tex, sw.lambda[i]) == expected[j][i]);
            EXPECT_TRUE(pbrt_spectrum_eval_lambda(&uncached, sw.lambda[i]) == expected[j][i]);
            EXPECT_TRUE(a[i] == expected[j][i]);
            EXPECT_TRUE(b[i] == expected[j][i]);
            EXPECT_TRUE(pbrt_spec_param_eval(&baked, sw.lambda[i]) == expected[j][i]);
            EXPECT_TRUE(pbrt_spec_param_eval(&live, sw.lambda[i]) == expected[j][i]);
#else
            EXPECT_NEAR_F32(t[i], expected[j][i], 1e-6);
            EXPECT_TRUE(u[i] == t[i]);
            EXPECT_TRUE(pbrt_spectrum_eval_lambda(&tex, sw.lambda[i]) == t[i]);
            EXPECT_TRUE(pbrt_spectrum_eval_lambda(&uncached, sw.lambda[i]) == t[i]);
            EXPECT_NEAR_F32(a[i], expected[j][i], 1e-6);
            EXPECT_TRUE(b[i] == a[i]);
            EXPECT_TRUE(pbrt_spec_param_eval(&baked, sw.lambda[i]) == a[i]);
            EXPECT_TRUE(pbrt_spec_param_eval(&live, sw.lambda[i]) == a[i]);
#endif
        }
    }
}

static void test_homogeneous_medium(void) {
    PbrtMedium m;
    pbrt_medium_init_homogeneous(
        &m,
        pbrt_spec_param_const(PBRT_F(0.25)),
        pbrt_spec_param_const(PBRT_F(0.75)),
        PBRT_F(1.5),
        pbrt_spec_param_const(PBRT_F(2.0)),
        PBRT_F(0.5),
        PBRT_F(0.6));

    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.37));
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(PBRT_F(1.0), -PBRT_F(2.0), PBRT_F(3.0)), &swl);
    EXPECT_NEAR_F32(mp.sigma_a[0], PBRT_F(0.375), PBRT_F(1e-6));
    EXPECT_NEAR_F32(mp.sigma_s[0], PBRT_F(1.125), PBRT_F(1e-6));
    EXPECT_NEAR_F32(mp.Le[0], PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(mp.g, PBRT_F(0.6), PBRT_F(1e-6));

    /* SampleRay yields exactly one segment covering [0, t_max] */
    Ray ray = { vec3(0, 0, 0), v3_norm(vec3(1, 2, 3)), PBRT_F(0.0), -1 };
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, PBRT_F(2.0), &swl, &it);
    PbrtRayMajSeg seg;
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg));
    EXPECT_NEAR_F32(seg.t_min, PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(seg.t_max, PBRT_F(2.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(seg.sigma_maj[0], PBRT_F(1.5), PBRT_F(1e-6));
    EXPECT_TRUE(!pbrt_ray_maj_next(&it, &seg));

    /* Beer-Lambert ratio tracking convergence */
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x11223344ULL, 1ULL);
    f64 sum_tr = 0.0;
    constexpr i32 N = 8192;
    Float dist = PBRT_F(1.2);
    for (i32 i = 0; i < N; ++i) {
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, dist, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        sum_tr += (f64)tr[0];
    }
    f64 mc_tr = sum_tr / (f64)N;
    f64 ref_tr = (f64)cf_exp(-PBRT_F(1.5) * dist);
    EXPECT_NEAR_F64(mc_tr, ref_tr, 0.02);

    /* Presets & MediumStore */
    PbrtSpecParam pa, ps;
    EXPECT_TRUE(pbrt_medium_get_scattering_preset("Cream", &pa, &ps));
    EXPECT_TRUE(pbrt_spec_param_max_value(&ps) > pbrt_spec_param_max_value(&pa));
    EXPECT_TRUE(!pbrt_medium_get_scattering_preset("NonExistentPresetXYZ", &pa, &ps));
    pbrt_spec_param_destroy(&pa);
    pbrt_spec_param_destroy(&ps);

    PbrtMediumStore store;
    pbrt_medium_store_init(&store);
    i32 id = pbrt_medium_store_add(&store, m);
    EXPECT_EQ_I64(id, 0);
    EXPECT_TRUE(pbrt_medium_store_get(&store, id) != nullptr);
    EXPECT_TRUE(pbrt_medium_store_get(&store, 1) == nullptr);
    pbrt_medium_store_destroy(&store);
}

/* ============================================================================
 * 2. UniformGridMedium (Density + Temperature Blackbody + DDA + Ratio Tracking)
 * ============================================================================ */

static void test_uniform_grid_medium(void) {
    constexpr i32 nx = 8, ny = 8, nz = 8;
    Float density[nx * ny * nz];
    Float temperature[nx * ny * nz];

    for (i32 z = 0; z < nz; ++z) {
        for (i32 y = 0; y < ny; ++y) {
            for (i32 x = 0; x < nx; ++x) {
                i32 idx = x + nx * (y + ny * z);
                Float fx = (Float)x / (Float)(nx - 1);
                Float fy = (Float)y / (Float)(ny - 1);
                Float fz = (Float)z / (Float)(nz - 1);
                density[idx] = PBRT_F(0.2) + PBRT_F(1.4) * fx + PBRT_F(0.6) * fy * fz;
                /* Cold for z < 4 (T <= 50), hot for z >= 4 (T up to 3200 K) */
                temperature[idx] = (z < 4) ? PBRT_F(0.5) : (PBRT_F(10.0) + PBRT_F(22.0) * fz);
            }
        }
    }

    Transform xf = xf_compose(xf_translate(vec3(PBRT_F(1.0), -PBRT_F(0.5), PBRT_F(0.25))),
                              xf_rotate(PBRT_F(25.0), vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0))));
    Bounds3f bounds = { vec3(-PBRT_F(1.0), -PBRT_F(1.0), -PBRT_F(1.0)), vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)) };
    PbrtMedium m;
    pbrt_medium_init_uniform_grid(
        &m, xf, bounds,
        pbrt_spec_param_const(PBRT_F(0.3)), pbrt_spec_param_const(PBRT_F(0.7)), PBRT_F(1.0),
        PBRT_F(0.2), nx, ny, nz, density,
        temperature, PBRT_F(1.0), PBRT_F(100.0),
        pbrt_spec_param_const(PBRT_F(0.0)), nullptr, 0, 0, 0, PBRT_F(3.0), 8);

    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.42));

    /* Cold voxel check: z=0 in medium space => temp=0.5 => (0.5 - 1)*100 = -50 <= 100 => Le=0 */
    Vec3f p_cold_world = xf_point(&xf, vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(0.95)));
    PbrtMediumProps mp_cold = pbrt_medium_sample_point(&m, p_cold_world, &swl);
    EXPECT_TRUE(spec_is_zero(mp_cold.Le));
    EXPECT_TRUE(mp_cold.sigma_a[0] > PBRT_F(0.0) && mp_cold.sigma_s[0] > PBRT_F(0.0));

    /* Hot voxel center check: voxel (7,7,7) center is po=(7.5/8) => pm = +0.875 in [-1,1]^3,
     * where temp = 32.0 => T = (32 - 1)*100 = 3100 K (exact SampledGrid voxel-center mapping) */
    Vec3f p_hot_world = xf_point(&xf, vec3(PBRT_F(0.875), PBRT_F(0.875), PBRT_F(0.875)));
    PbrtMediumProps mp_hot = pbrt_medium_sample_point(&m, p_hot_world, &swl);
    /* The default emission multiplier is a one-voxel grid, zero outside its bounds. */
    Float weight = PBRT_F(1.5) - PBRT_F(7.5) / PBRT_F(8.0);
    SampledSpectrum ref_bb = spec_splat(PBRT_F(3.0) * weight * weight * weight) *
                             pbrt_blackbody_sample(PBRT_F(3100.0), true, &swl);
    for (i32 c = 0; c < 4; ++c)
        EXPECT_NEAR_F32(mp_hot.Le[c], ref_bb[c], PBRT_F(1e-3) * ref_bb[c] + PBRT_F(1e-5));

    /* DDA contiguity & conservative majorant check */
    Ray ray = {
        xf_point(&xf, vec3(-PBRT_F(1.5), -PBRT_F(0.4), -PBRT_F(0.3))),
        v3_norm(xf_vec(&xf, vec3(PBRT_F(1.0), PBRT_F(0.35), PBRT_F(0.25)))),
        PBRT_F(0.0), -1
    };
    Float ray_tmax = PBRT_F(5.0);
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, ray_tmax, &swl, &it);

    PbrtRayMajSeg seg;
    i32 n_segs = 0;
    Float prev_tmax = -PBRT_F(1.0);
    while (pbrt_ray_maj_next(&it, &seg)) {
        EXPECT_TRUE(seg.t_max >= seg.t_min);
        if (n_segs > 0)
            EXPECT_NEAR_F32(seg.t_min, prev_tmax, PBRT_F(1e-5));
        prev_tmax = seg.t_max;
        for (i32 k = 0; k < 5; ++k) {
            Float t = cf_lerp(((Float)k + PBRT_F(0.5)) / PBRT_F(5.0), seg.t_min, seg.t_max);
            PbrtMediumProps mp = pbrt_medium_sample_point(&m, ray_at(ray, t), &swl);
            SampledSpectrum st = mp.sigma_a + mp.sigma_s;
            for (i32 c = 0; c < 4; ++c)
                EXPECT_TRUE(st[c] <= seg.sigma_maj[c] + PBRT_F(1e-4));
        }
        ++n_segs;
    }
    EXPECT_TRUE(n_segs >= 4);

    /* Monte Carlo ratio tracking vs numerical Beer-Lambert integral */
    SampledSpectrum ref_tr = numerical_transmittance(&m, ray, ray_tmax, &swl, 1024);
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x22334455ULL, 7ULL);
    f64 sum_tr = 0.0;
    constexpr i32 N = 12000;
    for (i32 i = 0; i < N; ++i) {
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, ray_tmax, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        sum_tr += (f64)tr[0];
    }
    EXPECT_NEAR_F64(sum_tr / (f64)N, (f64)ref_tr[0], 0.02);

    pbrt_medium_destroy(&m);
}

/* ============================================================================
 * 3. RGBGridMedium (Chromatic RGB Unbounded + Illuminant + Ratio Tracking)
 * ============================================================================ */

static void test_rgb_grid_medium(void) {
    constexpr i32 nx = 4, ny = 4, nz = 4;
    Vec3f sa[nx * ny * nz], ss[nx * ny * nz], le[nx * ny * nz];
    for (i32 z = 0; z < nz; ++z) {
        for (i32 y = 0; y < ny; ++y) {
            for (i32 x = 0; x < nx; ++x) {
                i32 idx = x + nx * (y + ny * z);
                Float fx = (Float)x / PBRT_F(3.0);
                Float fy = (Float)y / PBRT_F(3.0);
                sa[idx] = vec3(PBRT_F(0.2) + PBRT_F(0.6) * fx, PBRT_F(0.1) + PBRT_F(0.2) * fy, PBRT_F(0.05));
                ss[idx] = vec3(PBRT_F(0.1), PBRT_F(0.4) + PBRT_F(0.4) * fx, PBRT_F(0.8) * fy + PBRT_F(0.1));
                le[idx] = vec3(PBRT_F(0.3) * fx, PBRT_F(0.1), PBRT_F(0.05));
            }
        }
    }

    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    Bounds3f bounds = { vec3(0, 0, 0), vec3(1, 1, 1) };
    PbrtMedium m;
    pbrt_medium_init_rgb_grid(&m, xf_identity(), bounds, srgb, nx, ny, nz,
                              sa, ss, PBRT_F(1.0), le, PBRT_F(2.0), PBRT_F(0.1), 4);

    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths base_swl = make_fixed_swl(PBRT_F(0.13));
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(PBRT_F(0.7), PBRT_F(0.5), PBRT_F(0.4)), &base_swl);
    /* Verify genuinely chromatic spectra */
    EXPECT_TRUE(cf_fabs(mp.sigma_a[0] - mp.sigma_a[2]) > PBRT_F(0.02) ||
                cf_fabs(mp.sigma_s[0] - mp.sigma_s[2]) > PBRT_F(0.02));
    EXPECT_TRUE(!spec_is_zero(mp.Le));

    Ray ray = { vec3(-PBRT_F(0.2), PBRT_F(0.45), PBRT_F(0.55)), v3_norm(vec3(PBRT_F(1.0), PBRT_F(0.15), -PBRT_F(0.1))), PBRT_F(0.0), -1 };
    Float tmax = PBRT_F(2.0);

    /* Check DDA conservative majorant across all 4 wavelengths */
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, tmax, &base_swl, &it);
    PbrtRayMajSeg seg;
    i32 n_segs = 0;
    while (pbrt_ray_maj_next(&it, &seg)) {
        for (i32 k = 0; k < 4; ++k) {
            Float t = cf_lerp(((Float)k + PBRT_F(0.5)) / PBRT_F(4.0), seg.t_min, seg.t_max);
            PbrtMediumProps pmp = pbrt_medium_sample_point(&m, ray_at(ray, t), &base_swl);
            SampledSpectrum st = pmp.sigma_a + pmp.sigma_s;
            for (i32 c = 0; c < 4; ++c)
                EXPECT_TRUE(st[c] <= seg.sigma_maj[c] + PBRT_F(1e-3));
        }
        ++n_segs;
    }
    EXPECT_TRUE(n_segs >= 2);

    /* Unbiased Hero-MIS spectral ratio tracking across cyclic hero wavelength rotations */
    SampledSpectrum ref_tr = numerical_transmittance(&m, ray, tmax, &base_swl, 512);
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x33445566ULL, 3ULL);
    f64 sum_tr[4] = { 0, 0, 0, 0 };
    constexpr i32 N = 16000;
    for (i32 i = 0; i < N; ++i) {
        i32 shift = i & 3;
        SampledWavelengths swl = rotate_swl(base_swl, shift);
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, tmax, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            sum_tr[(c + shift) & 3] += (f64)tr[c];
    }
    for (i32 c = 0; c < 4; ++c)
        EXPECT_NEAR_F64(sum_tr[c] / (f64)N, (f64)ref_tr[c], 0.025);

    pbrt_medium_destroy(&m);
}

/* ============================================================================
 * 4. Real NanoVDB Media: bunny_cloud.nvdb & explosion/fire.nvdb
 * ============================================================================ */

static void test_nanovdb_bunny_cloud(void) {
    char bunny_path[512];
    if (!test_scene_path(bunny_path, sizeof(bunny_path), BUNNY_NVDB_REL) ||
        !sys_file_exists(bunny_path)) {
        c_printf("    [SKIP] missing %s\n", BUNNY_NVDB_REL);
        return;
    }
    PbrtMedium m;
    bool ok = pbrt_medium_init_nanovdb_file(
        &m, xf_identity(), bunny_path, "density", "temperature",
        pbrt_spec_param_const(PBRT_F(0.5)), pbrt_spec_param_const(PBRT_F(1.5)), PBRT_F(0.1),
        PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
    EXPECT_TRUE(ok);
    if (!ok) return;

    EXPECT_TRUE(!pbrt_medium_is_emissive(&m));
    EXPECT_TRUE(m.nvdb_density != nullptr);
    EXPECT_EQ_I64(m.majorant_grid.res[0], 64);
    EXPECT_EQ_I64(m.majorant_grid.res[1], 64);
    EXPECT_EQ_I64(m.majorant_grid.res[2], 64);

    Vec3f center = bounds3f_lerp(m.bounds, vec3_splat(PBRT_F(0.5)));
    Vec3f diag = bounds3f_diagonal(m.bounds);
    EXPECT_TRUE(diag.x > PBRT_F(0.0) && diag.y > PBRT_F(0.0) && diag.z > PBRT_F(0.0));

    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    Ray ray = {
        v3_sub(center, vec3(diag.x, PBRT_F(0.0), PBRT_F(0.0))),
        vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)),
        PBRT_F(0.0), -1
    };
    Float tmax = PBRT_F(2.0) * diag.x;

    /* Verify DDA majorant conservatism and contiguity on real NanoVDB */
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, tmax, &swl, &it);
    PbrtRayMajSeg seg;
    i32 n_segs = 0;
    Float prev_tmax = -PBRT_F(1.0);
    Float max_sig_seen = PBRT_F(0.0);
    while (pbrt_ray_maj_next(&it, &seg)) {
        if (n_segs > 0)
            EXPECT_NEAR_F32(seg.t_min, prev_tmax, PBRT_F(1e-4));
        prev_tmax = seg.t_max;
        for (i32 k = 0; k < 3; ++k) {
            Float t = cf_lerp(((Float)k + PBRT_F(0.5)) / PBRT_F(3.0), seg.t_min, seg.t_max);
            PbrtMediumProps mp = pbrt_medium_sample_point(&m, ray_at(ray, t), &swl);
            Float st = mp.sigma_a[0] + mp.sigma_s[0];
            if (st > max_sig_seen) max_sig_seen = st;
            EXPECT_TRUE(st <= seg.sigma_maj[0] + PBRT_F(1e-3));
        }
        ++n_segs;
    }
    EXPECT_TRUE(n_segs >= 16);
    EXPECT_TRUE(max_sig_seen > PBRT_F(0.0));

    /* Ratio tracking matches numerical integral through bunny cloud */
    SampledSpectrum ref_tr = numerical_transmittance(&m, ray, tmax, &swl, 1024);
    EXPECT_TRUE(ref_tr[0] > PBRT_F(0.001) && ref_tr[0] < PBRT_F(0.999));

    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x44556677ULL, 11ULL);
    f64 sum_tr = 0.0;
    constexpr i32 N = 4096;
    for (i32 i = 0; i < N; ++i) {
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, tmax, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        sum_tr += (f64)tr[0];
    }
    EXPECT_NEAR_F64(sum_tr / (f64)N, (f64)ref_tr[0], 0.03);

    pbrt_medium_destroy(&m);
}

static void test_nanovdb_explosion_fire(void) {
    char fire_path[512];
    if (!test_scene_path(fire_path, sizeof(fire_path), FIRE_NVDB_REL) ||
        !sys_file_exists(fire_path)) {
        c_printf("    [SKIP] missing %s\n", FIRE_NVDB_REL);
        return;
    }
    /* Exact explosion.pbrt parameters: temperaturecutoff=1, temperaturescale=100, Lescale=5 */
    PbrtMedium m;
    bool ok = pbrt_medium_init_nanovdb_file(
        &m, xf_identity(), fire_path, "density", "temperature",
        pbrt_spec_param_const(PBRT_F(10.0)), pbrt_spec_param_const(PBRT_F(10.0)), PBRT_F(1.0),
        PBRT_F(0.0), PBRT_F(5.0), PBRT_F(1.0), PBRT_F(100.0));
    EXPECT_TRUE(ok);
    if (!ok) return;

    EXPECT_TRUE(m.nvdb_density != nullptr);
    EXPECT_TRUE(m.nvdb_temperature != nullptr);
    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    /* Check the union-domain majorant against a direct voxel search, not a
     * resampled density-domain maximum. fire.nvdb has axis-aligned maps. */
    i32 wrong = 0;
    for (i32 y = 0; y < 64; ++y) {
        Float step = PBRT_F(1.0) / 64;
        Vec3f p0 = bounds3f_lerp(m.bounds, vec3(32 * step, y * step, 32 * step));
        Vec3f p1 = bounds3f_lerp(m.bounds, vec3(33 * step, (y+1) * step, 33 * step));
        Float w0[3] = {p0.x, p0.y, p0.z};
        Float w1[3] = {p1.x, p1.y, p1.z};
        Float lo[3], hi[3];
        c_nanovdb_world_to_index(m.nvdb_density, w0, lo);
        c_nanovdb_world_to_index(m.nvdb_density, w1, hi);
        f32 ref = 0;
        for (i32 k = (i32)c_floor(lo[2])-1; k <= (i32)c_ceil(hi[2])+1; ++k)
            for (i32 j = (i32)c_floor(lo[1])-1; j <= (i32)c_ceil(hi[1])+1; ++j)
                for (i32 i = (i32)c_floor(lo[0])-1; i <= (i32)c_ceil(hi[0])+1; ++i) {
                    f32 d = c_nanovdb_get_voxel(m.nvdb_density, i, j, k);
                    if (d > ref) ref = d;
                }
        if (pbrt_majorant_grid_lookup(&m.majorant_grid, 32, y, 32) != ref) ++wrong;
    }
    EXPECT_EQ_I64(wrong, 0);

    /* Probe volume to find both hot emissive points and cold non-emissive points */
    i32 n_hot = 0, n_cold = 0;
    Float max_le = PBRT_F(0.0);
    for (i32 iz = 0; iz < 10; ++iz) {
        for (i32 iy = 0; iy < 10; ++iy) {
            for (i32 ix = 0; ix < 10; ++ix) {
                Vec3f u = vec3(((Float)ix + PBRT_F(0.5)) / PBRT_F(10.0),
                               ((Float)iy + PBRT_F(0.5)) / PBRT_F(10.0),
                               ((Float)iz + PBRT_F(0.5)) / PBRT_F(10.0));
                Vec3f p = bounds3f_lerp(m.bounds, u);
                PbrtMediumProps mp = pbrt_medium_sample_point(&m, p, &swl);
                EXPECT_TRUE(!spec_has_nan(mp.Le));
                if (mp.Le[0] > PBRT_F(0.0)) {
                    ++n_hot;
                    if (mp.Le[0] > max_le) max_le = mp.Le[0];
                    /* Cross-check exact blackbody formula */
                    Float pw[3] = {p.x, p.y, p.z};
                    Float raw_t = c_nanovdb_sample_world(m.nvdb_temperature, pw);
                    Float T = (raw_t - PBRT_F(1.0)) * PBRT_F(100.0);
                    EXPECT_TRUE(T > PBRT_F(100.0));
                    SampledSpectrum exp_le = spec_splat(PBRT_F(5.0)) * pbrt_blackbody_sample(T, true, &swl);
                    EXPECT_NEAR_F32(mp.Le[0], exp_le[0], PBRT_F(1e-4) * exp_le[0] + PBRT_F(1e-5));
                } else {
                    ++n_cold;
                }
            }
        }
    }
    EXPECT_TRUE(n_hot > 0);
    EXPECT_TRUE(n_cold > 0);
    EXPECT_TRUE(max_le > PBRT_F(0.1));

    /* Ratio tracking through fireball: zero NaNs/Infs, valid transmittance */
    Vec3f center = bounds3f_lerp(m.bounds, vec3_splat(PBRT_F(0.5)));
    Vec3f diag = bounds3f_diagonal(m.bounds);
    Ray ray = { v3_sub(center, vec3(diag.x, PBRT_F(0.0), PBRT_F(0.0))), vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.0), -1 };
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x55667788ULL, 13ULL);
    for (i32 i = 0; i < 256; ++i) {
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, PBRT_F(2.0) * diag.x, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            EXPECT_TRUE(cf_isfinite(tr[c]) && tr[c] >= PBRT_F(0.0));
    }

    pbrt_medium_destroy(&m);
}

/* ============================================================================
 * 5. #535 Ratio-Tracking Safety Guards (Zero sigma_maj, Subnormal, T_maj->0, Inf)
 * ============================================================================ */

static bool dummy_always_continue_cb(Vec3f p, PbrtMediumProps mp,
                                     SampledSpectrum sigma_maj,
                                     SampledSpectrum T_maj, void *ctx) {
    (void)p; (void)mp; (void)sigma_maj; (void)T_maj;
    i32 *count = (i32 *)ctx;
    ++(*count);
    return (*count) < 64;
}

static bool capture_first_event(Vec3f p, PbrtMediumProps props, SampledSpectrum majorant,
                                SampledSpectrum tr, void *ctx) {
    (void)props;
    (void)majorant;
    Float *event = ctx;
    event[0] = p.z;
    event[1] = tr[0];
    return false;
}

static bool capture_collision_point(Vec3f p, PbrtMediumProps props, SampledSpectrum majorant,
                                    SampledSpectrum tr, void *ctx) {
    (void)props;
    (void)majorant;
    (void)tr;
    *(Vec3f *)ctx = p;
    return false;
}

static void test_majorant_scatter_position(void) {
    // First collisions from the CPU fog_neutral scene. The shadow RNG hashes
    // every bit of p: neither reciprocal multiplication nor reassociation is safe.
    static const struct { Vec3f direction; Float u; Vec3f point; } samples[] = {
        {{-PBRT_F(0.17148483), -PBRT_F(0.4331907), PBRT_F(0.8848382)}, PBRT_F(0.89239603),
         {-PBRT_F(1.5291632), -PBRT_F(3.8628447), PBRT_F(7.8902726)}},
        {{-PBRT_F(0.4130139), -PBRT_F(0.38155666), PBRT_F(0.82694256)}, PBRT_F(0.90060216),
         {-PBRT_F(3.81397676468), -PBRT_F(3.5234849453), PBRT_F(7.63640117645)}},
        {{-PBRT_F(0.35857248), -PBRT_F(0.36075738), PBRT_F(0.8609761)}, PBRT_F(0.8189316),
         {-PBRT_F(2.45103001595), -PBRT_F(2.46596503258), PBRT_F(5.88522100449)}},
    };
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 535, 1);
    PbrtMedium m;
    pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(PBRT_F(.10)), pbrt_spec_param_const(PBRT_F(.15)),
                                 1, pbrt_spec_param_const(0), 0, 0);
    for (i32 i = 0; i < 3; ++i) {
        Ray ray = ray_make(vec3(0, 0, 0), samples[i].direction, 0, -1);
        Vec3f p = {};
        pbrt_sample_t_maj(&m, ray, PBRT_INF, samples[i].u, &rng, &swl, capture_collision_point, &p);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(p.x == samples[i].point.x && p.y == samples[i].point.y && p.z == samples[i].point.z);
#else
        EXPECT_NEAR_F32(p.x, samples[i].point.x, 1e-5);
        EXPECT_NEAR_F32(p.y, samples[i].point.y, 1e-5);
        EXPECT_NEAR_F32(p.z, samples[i].point.z, 1e-5);
#endif
    }
    // Second collision, nonzero origin. Fusing the multiply-add changes all three
    // coordinates returned by v4 SampleT_maj in this fog_neutral sample.
    Ray next = ray_make(vec3(-PBRT_F(.4865855), -PBRT_F(.61537629), PBRT_F(1.5193783)),
                        vec3(-PBRT_F(.89092582), -PBRT_F(.24332856), -PBRT_F(.38346118)), 0, -1);
    Vec3f p = {};
    pbrt_sample_t_maj(&m, next, PBRT_INF, PBRT_F(.61387312), &rng, &swl, capture_collision_point, &p);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(p.x == -PBRT_F(3.87776756) && p.y == -PBRT_F(1.54157162) && p.z == PBRT_F(.059788108));
#else
    EXPECT_NEAR_F32(p.x, -3.87776756, 1e-5);
    EXPECT_NEAR_F32(p.y, -1.54157162, 1e-5);
    EXPECT_NEAR_F32(p.z, .059788108, 1e-5);
#endif
    pbrt_medium_destroy(&m);
}

static void test_majorant_extreme_directions(void) {
    PbrtMedium m;
    pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(1), pbrt_spec_param_const(0),
                                  1, pbrt_spec_param_const(0), 0, 0);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    const Float large = sizeof(Float) == 4 ? 0x1p90 : 0x1p650;
    const Float scales[] = {1, large, 1/large, 0};
    for (int i = 0; i < 4; ++i) {
        Float d = scales[i];
        Ray ray = ray_make(vec3_splat(0), vec3(0, 0, d), 0, 0);
        PbrtRNG actual = pbrt_rng_make(7, 99), expected = actual;
        Vec3f p = vec3_splat(-1);
        (void)pbrt_sample_t_maj(&m, ray, d ? 2 / d : 1, PBRT_F(0.5), &actual, &swl,
                                capture_collision_point, &p);
        if (d) (void)pbrt_rng_float(&expected);
        EXPECT_TRUE(actual.state == expected.state);
        EXPECT_TRUE(p.z == (d ? pbrt_sample_exponential(PBRT_F(0.5), 1) : -1));
    }
    pbrt_medium_destroy(&m);

    // Inverse point transforms pair the large z term with translation.
    Transform xf = xf_identity();
    xf.m_inv.m[0][2] = PBRT_F(0x1p55);
    xf.m_inv.m[0][3] = -PBRT_F(0x1p55);
    EXPECT_TRUE(xf_inv_point(&xf, vec3(PBRT_F(0.5), 0, 1)).x == PBRT_F(0.5));
}

typedef struct MediumFirstEvent {
    Vec3f p;
    PbrtMediumProps props;
    Float majorant;
} MediumFirstEvent;

static bool medium_capture_event(Vec3f p, PbrtMediumProps props, SampledSpectrum majorant,
                               SampledSpectrum tr, void *raw) {
    (void)tr;
    *(MediumFirstEvent *)raw = (MediumFirstEvent){p, props, majorant[0]};
    return false;
}

static void test_cloud_medium(void) {
    /* v4 DNoise(.5,.5,.5) and CloudMedium::SamplePoint for default,
     * unperturbed and custom clouds at (.375,.625,.125). */
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Vec3f gradient = {-0x1.06b44f11ec8f2p+0, 0x1.74bc171dd0a13p-1, 0x1.5b12c37b6774bp-2};
    const Float density[] = {0x1.8319e30fc3ee8p-2, 0x1.66643c2ed68b7p-2, 0x1.3cb403489e4f8p-2};
    const Float start = 0x1.ffffffffffff4p-1;
    const Float tiny = 0x1p-1074;
#else
    const Vec3f gradient = {-0x1.06b458p+0f, 0x1.74bc1ep-1f, 0x1.5b12c8p-2f};
    const Float density[] = {0x1.831b66p-2f, 0x1.66643ap-2f, 0x1.3cb25p-2f};
    const Float start = 0x1.ffffe8p-1f;
    const Float tiny = 0x1p-149f;
#endif
    Vec3f dn = pbrt_dnoise3(vec3(0.5f, 0.5f, 0.5f));
    EXPECT_TRUE(dn.x == gradient.x && dn.y == gradient.y && dn.z == gradient.z);
    Transform tr = xf_compose(xf_translate(vec3(-3, 4, 2)), xf_scale(2, 0.5f, 4));
    Bounds3f bounds = bounds3f_make(vec3(0, 0, 0), vec3(1, 1, 1));
    PbrtMedium m;
    pbrt_medium_init_cloud(&m, tr, bounds, pbrt_spec_param_const(1), pbrt_spec_param_const(2),
                           -0.375f, 1, 1, 5);
    SampledWavelengths swl = make_fixed_swl(0.5f);
    Vec3f p = xf_point(&tr, vec3(0.375f, 0.625f, 0.125f));
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, p, &swl);
    EXPECT_TRUE(!pbrt_medium_is_emissive(&m) && mp.g == -0.375f);
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(mp.sigma_a[i] == density[0] && mp.sigma_s[i] == 2 * density[0]);
        EXPECT_TRUE(mp.Le[i] == 0);
    }
    m.cloud_wispiness = 0;
    EXPECT_TRUE(pbrt_medium_sample_point(&m, p, &swl).sigma_a[0] == density[1]);
    m.cloud_wispiness = -1;
    EXPECT_TRUE(pbrt_medium_sample_point(&m, p, &swl).sigma_a[0] == density[1]);
    m.cloud_density = 1.75f;
    m.cloud_wispiness = 0.625f;
    m.cloud_frequency = 3.25f;
    EXPECT_TRUE(pbrt_medium_sample_point(&m, p, &swl).sigma_a[0] == density[2]);
    EXPECT_TRUE(pbrt_medium_sample_point(&m, xf_point(&tr, vec3(0, 0, 0)), &swl).sigma_a[0] == 1);
    EXPECT_TRUE(pbrt_medium_sample_point(&m, xf_point(&tr, vec3(1, 1, 1)), &swl).sigma_a[0] == 0);

    Ray ray = {p, vec3(0, 0, 1), 0, 0};
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 7, 99);
    MediumFirstEvent event = {};
    pbrt_sample_t_maj(&m, ray, 1, 0, &rng, &swl, medium_capture_event, &event);
    EXPECT_TRUE(event.majorant == 3 && event.props.sigma_a[0] == density[2]);
    EXPECT_TRUE(event.props.sigma_s[0] == 2 * density[2] && event.props.g == -0.375f);
    m.cloud_density = 0;
    EXPECT_TRUE(pbrt_medium_sample_point(&m, xf_point(&tr, vec3(0, 0.25f, 0)), &swl).sigma_a[0] == 0.5f);

    /* The clipped majorant is independent of the point density. */
    PbrtRayMajIter it;
    PbrtRayMajSeg seg = {};
    ray = (Ray){vec3(-5, 4.125f, 4.5f), vec3(2, 0, 0), 0, 0};
    pbrt_medium_sample_ray(&m, ray, 3, &swl, &it);
    EXPECT_TRUE(!it.is_dda && pbrt_ray_maj_next(&it, &seg));
    EXPECT_TRUE(seg.t_min == start && seg.t_max == 2 && seg.sigma_maj[0] == 3);
    EXPECT_TRUE(!pbrt_ray_maj_next(&it, &seg));
    pbrt_medium_sample_ray(&m, ray, 0.5f, &swl, &it);
    EXPECT_TRUE(!pbrt_ray_maj_next(&it, &seg));
    ray.o.y = 5;
    pbrt_medium_sample_ray(&m, ray, 3, &swl, &it);
    EXPECT_TRUE(!pbrt_ray_maj_next(&it, &seg));

    m.render_from_medium = xf_identity();
    ray = (Ray){vec3(0, 0.5f, 0.5f), vec3(tiny, 0, 1), 0, 0};
    pbrt_medium_sample_ray(&m, ray, 1, &swl, &it);
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg) && seg.t_min == 0 && seg.t_max > 0);

    /* An outward ray on a closed face still draws once, with no collision. */
    ray.d = vec3(-1, 0, 0);
    pbrt_medium_sample_ray(&m, ray, 1, &swl, &it);
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg) && seg.t_min == 0 && seg.t_max == 0);
    EXPECT_TRUE(!pbrt_ray_maj_next(&it, &seg));
    PbrtRNG expected = rng;
    (void)pbrt_rng_float(&expected);
    event = (MediumFirstEvent){};
    SampledSpectrum trans = pbrt_sample_t_maj(&m, ray, 1, 0, &rng, &swl, medium_capture_event, &event);
    EXPECT_TRUE(rng.state == expected.state && trans[0] == 1 && event.majorant == 0);

    ray.o = vec3(0.5f, 0.5f, 0.5f);
    ray.d = vec3(0, 0, 0);
    pbrt_medium_sample_ray(&m, ray, 3, &swl, &it);
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg) && seg.t_min == 0 && seg.t_max == 3);
    (void)pbrt_rng_float(&expected);
    trans = pbrt_sample_t_maj(&m, ray, 3, 0, &rng, &swl, medium_capture_event, &event);
    EXPECT_TRUE(rng.state == expected.state && trans[0] == 1 && event.majorant == 0);
    pbrt_medium_destroy(&m);
}

static CNanoVdbGrid *make_medium_grid(f64 scale, f64 tx, f32 offset, f32 slope, bool peak) {
    char name[64], path[128];
    c_snprintf(name, sizeof(name), "c23_test_nvdb_medium-%llu.nvdb", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    usize size;
    u8 *raw = make_synth_nvdb_grid(1, 0, 0, 0, 0, &size);
    test_nvdb_map(raw, scale, tx, 0, 0, 8 * scale);
    if (peak) {
        wr_f32(raw + TEST_NVDB_VALUES + 4 * (7 << 3), 3);
    } else {
        for (int i = 0; i < 512; ++i)
            wr_f32(raw + TEST_NVDB_VALUES + 4*i, offset + slope * (f32)(i >> 6));
    }
    bool ok = sys_write_entire_file(path, raw, size);
    sys_free(raw);
    if (!ok) return nullptr;
    CNanoVdbGrid *g = c_nanovdb_load(path, nullptr);
    sys_unlink(path);
    return g;
}

static void test_nvdb_translated_maps(void) {
    const Float offset = sizeof(Float) == 4 ? 1 : 100000004;
    CNanoVdbGrid *density = make_medium_grid(0.5, offset, 1, 1, false);
    CNanoVdbGrid *temp = make_medium_grid(0.5, offset + 0.125, 2000, 100, false);
    EXPECT_TRUE(density && temp);
    if (!density || !temp) {
        c_nanovdb_free(density);
        c_nanovdb_free(temp);
        return;
    }
    PbrtMedium m;
    EXPECT_TRUE(pbrt_medium_init_nanovdb(&m, xf_identity(), density, true, temp, true,
                pbrt_spec_param_const(1), pbrt_spec_param_const(1), 1, 0, 2, 0, 1));
    EXPECT_TRUE(m.bounds.pmin.x == offset && m.bounds.pmax.x == offset + PBRT_F(4.125));
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    for (int i = 0; i < 2; ++i) {
        Vec3f p = vec3(offset + PBRT_F(1.125) + (Float)i / 4, 1, 1);
        Float d = PBRT_F(3.25) + (Float)i / 2;
        SampledSpectrum le = 2 * pbrt_blackbody_sample((Float)(2200 + i*50), true, &swl);
        PbrtMediumProps mp = pbrt_medium_sample_point(&m, p, &swl);
        EXPECT_TRUE(mp.sigma_a[0] == d && spec_is_zero(mp.Le - le));
        Ray ray = ray_make(p, vec3(1, 0, 0), 0, 0);
        PbrtRNG rng = pbrt_rng_make(1, 2);
        MediumFirstEvent event = {};
        (void)pbrt_sample_t_maj(&m, ray, PBRT_F(0.001), 0, &rng, &swl, medium_capture_event, &event);
        EXPECT_TRUE(event.p.x == p.x && event.props.sigma_s[0] == d);
        EXPECT_TRUE(spec_is_zero(event.props.Le - le));
        EXPECT_TRUE(event.majorant >= 2 * d);
        if (!(event.majorant > 0)) continue;
        // Emission uses the temperature grid's independent translation.
        for (int wave = 0; wave < 2; ++wave) {
            PbrtTrackingHit hit;
            SampledSpectrum L = spec_zero(), beta = spec_make(1, 2, 3, 4);
            SampledSpectrum ru = spec_make(2, 4, 6, 8), rl = spec_splat(1);
            rng = pbrt_rng_make(1, 2);
            (void)pbrt_medium_nvdb_delta_track_achrom_acc(&m, ray, PBRT_F(0.001), 0, &rng,
                nullptr, nullptr, nullptr, &swl, true, wave != 0, beta, ru, &rl, &L, &hit);
            EXPECT_TRUE(hit.interactions == 1);
            Float avg = spec_avg(ru * event.majorant / event.majorant);
            SampledSpectrum want = wave ? beta * d * le / (event.majorant * avg)
                                        : (beta / event.majorant) * d * le / avg;
            EXPECT_TRUE(spec_is_zero(L - want));
        }
    }
    pbrt_medium_destroy(&m);
}

static void test_nvdb_cell_boundaries(void) {
    // The upper face of cell 39 maps just above index 5. The padded
    // footprint includes (0, 7, 0) even though the local density is zero.
    CNanoVdbGrid *density = make_medium_grid(1.95, 0, 0, 0, true);
    EXPECT_TRUE(density != nullptr);
    if (!density) return;
    PbrtMedium m;
    EXPECT_TRUE(pbrt_medium_init_nanovdb(&m, xf_identity(), density, true, nullptr, false,
                pbrt_spec_param_const(1), pbrt_spec_param_const(1), 1, 0, 0, 0, 1));
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    const Float cell = PBRT_F(1.95) / 8;
    for (int y = 38; y <= 39; ++y) {
        Vec3f p = vec3(cell/2, ((Float)y + PBRT_F(0.5)) * cell, cell/2);
        EXPECT_TRUE(pbrt_medium_sample_point(&m, p, &swl).sigma_a[0] == 0);
        PbrtRNG actual = pbrt_rng_make(1, 2), expected = actual;
        MediumFirstEvent event = {};
        Ray ray = ray_make(p, vec3(1, 0, 0), 0, 0);
        (void)pbrt_sample_t_maj(&m, ray, cell/4, PBRT_F(0.001), &actual, &swl, medium_capture_event, &event);
        if (y == 39) (void)pbrt_rng_float(&expected);
        EXPECT_TRUE(actual.state == expected.state);
        EXPECT_TRUE(event.majorant == (y == 39 ? 6 : 0));
        if (y == 39) {
            // A forced null collision leaves Tr at 1/20. v4's 0.05f is
            // equal to that value in FP32 and slightly larger in FP64.
            const Float tr0 = PBRT_F(1.0) / 20;
            SampledSpectrum tr = spec_splat(tr0), rl = spec_splat(1), ru = spec_zero();
            actual = pbrt_rng_make(1, 2);
            expected = actual;
            (void)pbrt_rng_float(&expected);  // next distance
            Float want = tr0;
#ifdef PBRT_FLOAT_AS_DOUBLE
            want = pbrt_rng_float(&expected) < 0.75f ? 0 : 4 * tr0;
#endif
            if (want > 0) (void)pbrt_rng_float(&expected);  // overshoot
            (void)pbrt_nvdb_sample_t_maj_shadow(&m, ray, cell / 1024, 0, &actual, &swl,
                                               nullptr, &tr, &rl, &ru);
            EXPECT_TRUE(tr[0] == want && actual.state == expected.state);
        }
    }

    // A diagonal crosses three planes at once. Both zero-length segments
    // consume an overshoot, and Wavefront prefetches a mode even on a miss.
    Float voxels[8] = {1, 1, 1, 1, 1, 1, 1, 1};
    m.tracking.grid = (PbrtMajorantGrid){{vec3_splat(0), vec3_splat(2)}, {2, 2, 2}, voxels};
    m.tracking.sigma_a = m.tracking.sigma_s = PBRT_F(1e-7);
    for (int miss = 0; miss < 2; ++miss) {
        Ray ray = ray_make(vec3_splat(miss ? 3 : PBRT_F(0.25)), vec3_splat(1), 0, 0);
        for (int mode = 0; mode < 3; ++mode) {
            PbrtRNG actual = pbrt_rng_make(5, 13), expected = actual;
            int draws = (miss ? 0 : 4) + (mode == 0 ? 0 : 1);
            for (int k = 0; k < draws; ++k) (void)pbrt_rng_float(&expected);
            SampledSpectrum tr = spec_splat(1), ru = tr, rl = tr;
            if (mode == 2) {
                EXPECT_TRUE(pbrt_medium_nvdb_ratio_track_achrom(&m, ray, 1, &actual, &tr, &rl, &ru));
            } else {
                PbrtTrackingHit hit;
                i32 rc = pbrt_medium_nvdb_delta_track_achrom_acc(&m, ray, 1, PBRT_F(0.5), &actual,
                    nullptr, nullptr, nullptr, &swl, false, mode == 1, tr, ru, &rl, nullptr, &hit);
                EXPECT_TRUE(rc == 0 && hit.interactions == 0);
            }
            EXPECT_TRUE(actual.state == expected.state);
        }
    }
    pbrt_medium_destroy(&m);
}

static void test_grid_boundary_and_ray_inverse(void) {
    /* Camera ray from (0,0,0) under Translate(0,-1.6,5)^-1 gets conservative
     * translation rounding error (+|mInv[i][3]|, ISS-49), advancing rayMed.o
     * strictly into voxel (7, 6, 1) with no spurious zero-length segment. */
    Transform xf = xf_translate(vec3(PBRT_F(0.0), -PBRT_F(1.6), PBRT_F(5.0)));
    Vec3f rd = vec3(-PBRT_F(0.421390265), PBRT_F(0.343649507), PBRT_F(0.839246869));
    Bounds3f bounds = { vec3(-PBRT_F(5.0), -PBRT_F(1.0), -PBRT_F(6.0)), vec3(PBRT_F(5.0), PBRT_F(5.0), PBRT_F(3.0)) };
    const Float density[8] = { 1, 1, 1, 1, 1, 1, 1, 1 };
    PbrtMedium m;
    pbrt_medium_init_uniform_grid(
        &m, xf, bounds,
        pbrt_spec_param_const(PBRT_F(0.1)), pbrt_spec_param_const(PBRT_F(0.15)), PBRT_F(1.0),
        PBRT_F(0.0), 2, 2, 2, density,
        nullptr, PBRT_F(1.0), PBRT_F(0.0),
        pbrt_spec_param_const(PBRT_F(0.0)), nullptr, 0, 0, 0, PBRT_F(0.0), 16);

    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    Ray ray = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), rd, PBRT_F(0.0), -1);
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, PBRT_F(100.0), &swl, &it);
    PbrtRayMajSeg s0, s1, s2;
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &s0));
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &s1));
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &s2));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(s0.t_min == PBRT_F(0.0) && s0.t_max == PBRT_F(0.0727474317));
    EXPECT_TRUE(s1.t_min == PBRT_F(0.0727474317) && s1.t_max == PBRT_F(0.148941949));
    EXPECT_TRUE(s2.t_min == PBRT_F(0.148941949) && s2.t_max == PBRT_F(0.819185734));
#else
    EXPECT_TRUE(s0.t_min == 0.0 && c_fabs(s0.t_max - 0.0727489889) < 1e-5);
    EXPECT_TRUE(s1.t_min == s0.t_max && c_fabs(s1.t_max - 0.148943067) < 1e-5);
    EXPECT_TRUE(s2.t_min == s1.t_max && c_fabs(s2.t_max - 0.819187) < 1e-4);
#endif

    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0ULL, 1ULL);
    Vec3f hit = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    pbrt_sample_t_maj(&m, ray, PBRT_F(100.0), PBRT_F(0.01), &rng, &swl, capture_collision_point, &hit);
    Float hit_t = v3_len(hit);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(hit_t > PBRT_F(0.039) && hit_t < PBRT_F(0.042));
#else
    /* With 53-bit RNG draws in FP64, the collision can land in either segment. */
    EXPECT_TRUE(hit_t > 0.0 && hit_t < 100.0);
#endif

    pbrt_medium_destroy(&m);
}

static void test_exponential_rounding(void) {
#ifndef PBRT_FLOAT_AS_DOUBLE
    // -log1p(-u) preserves tiny distances and rounds before division.
    EXPECT_TRUE(pbrt_sample_exponential(PBRT_F(0x1p-23), 1) == PBRT_F(0x1.000002p-23));
    EXPECT_TRUE(pbrt_sample_exponential(PBRT_F(0x1.c3a9cp-3), 1) == PBRT_F(0x1.fe437ap-3));
    EXPECT_TRUE(pbrt_sample_exponential(PBRT_F(0x1.c7362p-2), 1) == PBRT_F(0x1.2d097cp-1));
    EXPECT_TRUE(pbrt_sample_exponential(PBRT_F(0x1.5485fep-1), 1) == PBRT_F(0x1.180860p+0));
#else
    EXPECT_NEAR_F32(pbrt_sample_exponential(0x1p-23, 1.0), -c_log(1.0 - 0x1p-23), 1e-15);
    EXPECT_NEAR_F32(pbrt_sample_exponential(0x1.c3a9cp-3, 1.0), -c_log(1.0 - 0x1.c3a9cp-3), 1e-15);
    EXPECT_NEAR_F32(pbrt_sample_exponential(0x1.c7362p-2, 1.0), -c_log(1.0 - 0x1.c7362p-2), 1e-15);
    EXPECT_NEAR_F32(pbrt_sample_exponential(0x1.5485fep-1, 1.0), -c_log(1.0 - 0x1.5485fep-1), 1e-15);
#endif
}

static void test_exponential_support(void) {
    EXPECT_TRUE(cf_isfinite(pbrt_sample_exponential(PBRT_ONE_MINUS_EPS, 1)));
    EXPECT_TRUE(pbrt_sample_exponential(1, 1) == PBRT_INF);
}

static void test_majorant_float_events(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    Ray ray = { vec3(0, 0, 0), vec3(0, 0, 1), PBRT_F(0.0), -1 };
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 535, 1);
    PbrtMedium m;
    pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(1), pbrt_spec_param_const(0), 1,
                                 pbrt_spec_param_const(0), 0, 0);
    /* Both the surviving segment and a collision use v4 FastExp. */
    Float event[2] = { -1, -1 };
    SampledSpectrum tr = pbrt_sample_t_maj(&m, ray, PBRT_F(0.25), PBRT_F(0.75), &rng, &swl, capture_first_event, event);
    EXPECT_TRUE(event[0] == -1 && tr[0] == pbrt_fast_exp(-PBRT_F(0.25)));
    pbrt_sample_t_maj(&m, ray, 2, PBRT_F(0.75), &rng, &swl, capture_first_event, event);
    EXPECT_TRUE(event[0] > 0 && event[1] == pbrt_fast_exp(-event[0]));
    pbrt_medium_destroy(&m);

    /* 128 + log(2) / 1e8 rounds to 128. Advancing one ULP instead
       inserts a huge optical depth and loses the first event. */
    const Float density[] = { 1, 1, 1, 1, 1, 1, 1, 1 };
    Bounds3f b = { vec3(-1, -1, 128), vec3(1, 1, 129) };
    pbrt_medium_init_uniform_grid(&m, xf_identity(), b, pbrt_spec_param_const(PBRT_F(1e8)),
        pbrt_spec_param_const(0), 1, 0, 2, 2, 2, density, nullptr, 1, 1,
        pbrt_spec_param_const(0), nullptr, 0, 0, 0, 0, 1);
    event[0] = event[1] = -1;
    pbrt_sample_t_maj(&m, ray, 200, PBRT_F(0.5), &rng, &swl, capture_first_event, event);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(event[0] == 128 && event[1] == 1);
#else
    /* In FP64, 128 + log(2)/1e8 > 128 so the event sits strictly inside [128, 129]. */
    EXPECT_TRUE(event[0] >= 128.0 && event[0] < 128.00001 && event[1] > 0.0 && event[1] <= 1.0);
#endif
    pbrt_medium_destroy(&m);
}

static void test_ratio_tracking_535_guards(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    Ray ray = { vec3(0, 0, 0), vec3(0, 0, 1), PBRT_F(0.0), -1 };
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x535ULL, 1ULL);

    /* Case A: sigma_a = sigma_s = 0, t_max = +Inf */
    {
        PbrtMedium m;
        pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(PBRT_F(0.0)),
                                     pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(1.0),
                                     pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(0.0));
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, PBRT_INF, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            EXPECT_NEAR_F32(tr[c], PBRT_F(1.0), PBRT_F(1e-6));
        pbrt_medium_destroy(&m);
    }

    /* Case B: Subnormal sigma_maj = 1e-40 (reciprocal 1/sigma_maj overflows to Inf!) */
    {
        PbrtMedium m;
        pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(PBRT_F(1e-40)),
                                     pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(1.0),
                                     pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(0.0));
        SampledSpectrum tr_fin = pbrt_medium_tr_ratio(&m, ray, PBRT_F(100.0), &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr_fin));
        EXPECT_NEAR_F32(tr_fin[0], PBRT_F(1.0), PBRT_F(1e-5));

        SampledSpectrum tr_inf = pbrt_medium_tr_ratio(&m, ray, PBRT_INF, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr_inf));
        EXPECT_TRUE(cf_isfinite(tr_inf[0]) && tr_inf[0] >= PBRT_F(0.0) && tr_inf[0] <= PBRT_F(1.0));
        pbrt_medium_destroy(&m);
    }

    /* Case C: Huge optical depth (T_maj underflows to 0) */
    {
        PbrtMedium m;
        pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(PBRT_F(1e5)),
                                     pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(1.0),
                                     pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(0.0));
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, PBRT_F(1000.0), &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            EXPECT_NEAR_F32(tr[c], PBRT_F(0.0), PBRT_F(1e-6));

        i32 calls = 0;
        SampledSpectrum trem = pbrt_sample_t_maj(&m, ray, PBRT_INF, PBRT_F(0.5), &rng, &swl,
                                                 dummy_always_continue_cb, &calls);
        EXPECT_TRUE(!spec_has_nan(trem));
        pbrt_medium_destroy(&m);
    }

    /* Case D: Chromatic zero hero sigma_maj[0] == 0 while sigma_maj[1..3] > 0 */
    {
        /* Piecewise linear: 0 below 490nm, 4.0 above 500nm */
        const Float pairs[8] = { PBRT_F(360.0), PBRT_F(0.0), PBRT_F(490.0), PBRT_F(0.0), PBRT_F(500.0), PBRT_F(4.0), PBRT_F(830.0), PBRT_F(4.0) };
        PbrtMedium m;
        pbrt_medium_init_homogeneous(
            &m,
            pbrt_spec_param_piecewise(pairs, 8, false),
            pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(1.0),
            pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(0.0));

        SampledWavelengths base_swl = make_fixed_swl(PBRT_F(0.05)); /* lambda[0] ~ 383nm => sigma[0]==0 */
        PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(0, 0, 0), &base_swl);
        EXPECT_NEAR_F32(mp.sigma_a[0], PBRT_F(0.0), PBRT_F(1e-6));
        EXPECT_TRUE(mp.sigma_a[2] > PBRT_F(3.5));

        f64 sum_tr[4] = { 0, 0, 0, 0 };
        constexpr i32 N = 4096;
        Float dist = PBRT_F(0.4);
        for (i32 i = 0; i < N; ++i) {
            i32 shift = i & 3;
            SampledWavelengths rswl = rotate_swl(base_swl, shift);
            SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, dist, &rng, &rswl);
            EXPECT_TRUE(!spec_has_nan(tr));
            for (i32 c = 0; c < 4; ++c) {
                EXPECT_TRUE(cf_isfinite(tr[c]));
                sum_tr[(c + shift) & 3] += (f64)tr[c];
            }
        }
        /* Wavelength 0 has sigma=0 => Tr=1.0; wavelengths with sigma=4 => Tr=exp(-1.6) */
        EXPECT_NEAR_F64(sum_tr[0] / (f64)N, 1.0, 0.03);
        EXPECT_NEAR_F64(sum_tr[2] / (f64)N, (f64)cf_exp(-PBRT_F(4.0) * dist), 0.03);
        pbrt_medium_destroy(&m);
    }
}

/* ============================================================================
 * 6. Delta Lights: Point, Distant, Spot
 * ============================================================================ */

static void test_point_distant_spot_lights(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.31));
    Bounds3f scene_bounds = { vec3(-10, -10, -10), vec3(10, 10, 10) };

    /* PointLight */
    {
        PbrtLight l;
        pbrt_light_init_point(&l, xf_translate(vec3(3, 4, 0)),
                              pbrt_spec_param_const(PBRT_F(2.5)), PBRT_F(2.0), -1);
        pbrt_light_preprocess(&l, scene_bounds);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
        PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, vec2(PBRT_F(0.5), PBRT_F(0.5)), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls.valid && ls.is_delta);
        /* dist^2 = 25, I = 5.0 => L = 5/25 = 0.2 */
        EXPECT_NEAR_F32(ls.L[0], PBRT_F(0.2), PBRT_F(1e-5));
        EXPECT_NEAR_F32(ls.pdf, PBRT_F(1.0), PBRT_F(1e-6));
        EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, ls.wi, true), PBRT_F(0.0), PBRT_F(1e-6));

        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        EXPECT_NEAR_F32(phi[0], PBRT_F(4.0) * PBRT_PI * PBRT_F(5.0), PBRT_F(1e-4));

        PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(PBRT_F(0.3), PBRT_F(0.7)), vec2(PBRT_F(0.4), PBRT_F(0.6)), &swl, PBRT_F(0.0), nullptr, nullptr);
        EXPECT_TRUE(le.valid);
        Float pdf_pos = PBRT_F(0.0), pdf_dir = PBRT_F(0.0);
        pbrt_light_pdf_le_inf(&l, le.ray, &pdf_pos, &pdf_dir);
        EXPECT_NEAR_F32(pdf_pos, PBRT_F(0.0), PBRT_F(1e-6));
        EXPECT_NEAR_F32(pdf_dir, le.pdf_dir, PBRT_F(1e-6));
        pbrt_light_pdf_le_pos(&l, le.p_light, le.n_light, le.uv_light, le.ray.d, &pdf_pos, &pdf_dir);
        EXPECT_NEAR_F32(pdf_dir, le.pdf_dir, PBRT_F(1e-6));
        EXPECT_NEAR_F32(le.L[0] / le.pdf_dir, phi[0], PBRT_F(1e-4));

        PbrtLightBounds lb;
        EXPECT_TRUE(pbrt_light_bounds(&l, &lb));
        EXPECT_NEAR_F32(lb.cos_theta_o, -PBRT_F(1.0), PBRT_F(1e-6));
        EXPECT_NEAR_F32(lb.cos_theta_e, PBRT_F(0.0), PBRT_F(1e-6));
        pbrt_light_destroy(&l);
    }

    /* PointLight::Bounds uses the maximum of the tabulated emission, not
     * the product of maxima or the peak outside the visible range. */
    {
        const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
        PbrtSpecParam sources[] = {
            pbrt_spec_param_rgb_illuminant(cs, vec3(1, 0, 0)),
            pbrt_spec_param_rgb_illuminant(cs, vec3(0, 0, 1)),
            pbrt_spec_param_blackbody(2500),
        };
        for (int j = 0; j < 3; ++j) {
            PbrtLight light;
            pbrt_light_init_point(&light, xf_identity(), sources[j], PBRT_F(1.0), -1);
            PbrtLightBounds bounds;
            EXPECT_TRUE(pbrt_light_bounds(&light, &bounds));
            Float peak = 0;
            for (int nm = 360; nm <= 830; ++nm)
                peak = cf_max(peak, pbrt_spec_param_eval(&sources[j], (Float)nm));
            EXPECT_NEAR_F32(bounds.phi, PBRT_F(4.0) * PBRT_PI * peak, PBRT_F(2e-6));
            pbrt_light_destroy(&light);
        }
    }

    /* DistantLight */
    {
        PbrtLight l;
        pbrt_light_init_distant(&l, xf_rotate(PBRT_F(30.0), vec3(1, 0, 0)),
                                pbrt_spec_param_const(PBRT_F(3.0)), PBRT_F(1.5));
        pbrt_light_preprocess(&l, scene_bounds);
        EXPECT_TRUE(l.scene_radius > PBRT_F(17.0));

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(1, 2, 3), PBRT_F(0.0));
        PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, vec2(PBRT_F(0.2), PBRT_F(0.8)), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls.valid && ls.is_delta);
        EXPECT_NEAR_F32(ls.L[0], PBRT_F(4.5), PBRT_F(1e-5));
        EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, ls.wi, false), PBRT_F(0.0), PBRT_F(1e-6));

        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        EXPECT_NEAR_F32(phi[0], PBRT_PI * l.scene_radius * l.scene_radius * PBRT_F(4.5), PBRT_F(1e-2));

        PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(PBRT_F(0.25), PBRT_F(0.75)), vec2(PBRT_F(0.1), PBRT_F(0.9)), &swl, PBRT_F(0.0), nullptr, nullptr);
        EXPECT_TRUE(le.valid);
        Float pdf_pos = PBRT_F(0.0), pdf_dir = PBRT_F(0.0);
        pbrt_light_pdf_le_inf(&l, le.ray, &pdf_pos, &pdf_dir);
        EXPECT_NEAR_F32(pdf_pos, le.pdf_pos, PBRT_F(1e-6));
        EXPECT_NEAR_F32(pdf_dir, PBRT_F(0.0), PBRT_F(1e-6));
        EXPECT_NEAR_F32(le.L[0] / le.pdf_pos, phi[0], PBRT_F(1e-1));

        PbrtLightBounds lb;
        EXPECT_TRUE(!pbrt_light_bounds(&l, &lb));
        pbrt_light_destroy(&l);
    }

    /* SpotLight (smooth falloff + degenerate hard-edge total_width == falloff_start) */
    for (i32 mode = 0; mode < 2; ++mode) {
        Float tw = PBRT_F(40.0);
        Float fs = (mode == 0) ? PBRT_F(20.0) : PBRT_F(40.0);
        PbrtLight l;
        pbrt_light_init_spot(&l, xf_identity(), pbrt_spec_param_const(PBRT_F(2.0)), PBRT_F(1.5), tw, fs, -1);
        pbrt_light_preprocess(&l, scene_bounds);

        /* Inside inner cone: full intensity */
        PbrtLightLiSample ls_in = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(0, 0, PBRT_F(2.0)), PBRT_F(0.0)),
            vec2(0, 0), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls_in.valid);
        EXPECT_NEAR_F32(ls_in.L[0], PBRT_F(3.0) / PBRT_F(4.0), PBRT_F(1e-5));

        /* Outside total cone: zero */
        PbrtLightLiSample ls_out = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(PBRT_F(2.0), 0, PBRT_F(0.1)), PBRT_F(0.0)),
            vec2(0, 0), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(!ls_out.valid);

        /* Phi matches SampleLe (exact importance sampling!) and PDF_Le matches SampleLe */
        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        PbrtRNG rng;
        pbrt_rng_set_sequence(&rng, 0x7711ULL + (u64)mode, 1ULL);
        f64 sum_est = 0.0;
        constexpr i32 N = 1024;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, vec2(PBRT_F(0.5), PBRT_F(0.5)), &swl, PBRT_F(0.0), nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.pdf_dir > PBRT_F(0.0));
            Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
            pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
            EXPECT_NEAR_F32(pdir, le.pdf_dir, PBRT_F(1e-4));
            /* SpotLight SampleLe is zero-variance: every single sample equals Phi! */
            EXPECT_NEAR_F32(le.L[0] / le.pdf_dir, phi[0], PBRT_F(1e-3) * phi[0] + PBRT_F(1e-4));
            sum_est += (f64)(le.L[0] / le.pdf_dir);
        }
        EXPECT_NEAR_F64(sum_est / (f64)N, (f64)phi[0], 0.01 * (f64)phi[0] + 1e-3);
        pbrt_light_destroy(&l);
    }
}

/* ============================================================================
 * 7. ProjectionLight & GoniometricLight
 * ============================================================================ */

static Vec3f synth_quadrant_img(i32 x, i32 y, i32 w, i32 h) {
    Float u = ((Float)x + PBRT_F(0.5)) / (Float)w;
    Float v = ((Float)y + PBRT_F(0.5)) / (Float)h;
    if (u < PBRT_F(0.5) && v < PBRT_F(0.5)) return vec3(PBRT_F(4.0), PBRT_F(2.0), PBRT_F(1.0));
    if (u >= PBRT_F(0.5) && v >= PBRT_F(0.5)) return vec3(PBRT_F(0.5), PBRT_F(1.5), PBRT_F(3.0));
    return vec3(PBRT_F(0.2), PBRT_F(0.2), PBRT_F(0.2));
}

static void test_portal_blackbody_xyz(void) {
    /* Portal lights without an image convert L to a 1x1 RGB image via
       SpectrumToXYZ. Preserve the active precision throughout its dot products. */
    PbrtSpecParam bb = pbrt_spec_param_blackbody(6500);
    Vec3f xyz = pbrt_spec_param_to_xyz(&bb);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(xyz.x == 0.85823464075970168);
    EXPECT_TRUE(xyz.y == 0.8858886572052953);
    EXPECT_TRUE(xyz.z == 0.99324117800511458);
#else
    EXPECT_TRUE(xyz.x == 0.85823440551757812f);
    EXPECT_TRUE(xyz.y == 0.88588869571685791f);
    EXPECT_TRUE(xyz.z == 0.99324113130569458f);
#endif
}

// A 7x7 floating-point map that distinguishes v4's channel accumulation
// from rounding once per pixel even in an FP32 build.
static void test_infinite_image_illuminance(void) {
    f32 values[7 * 7 * 3];
    for (i32 y = 0; y < 7; ++y)
        for (i32 x = 0; x < 7; ++x)
            for (i32 c = 0; c < 3; ++c)
                values[3 * (7 * y + x) + c] = (1 + (1 + 3*x + 5*y + 11*c) % 32) / 32.f;
    CImage im = { .width = 7, .height = 7, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                  .pixels_f32 = values };
    const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtSpecParam ill = pbrt_spec_param_named(cs->illuminant_id);
    Float ke = pbrt_light_image_illuminance(&im, cs);
    Float scale = (1 / pbrt_spec_param_to_photometric(&ill)) * (23 / ke);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(scale == 0.12473756609268845);
#else
    EXPECT_TRUE(scale == 0.1247376874089241f);
#endif
}

static void test_image_light_normalization(void) {
    // The same two-sided sphere and 13 x 7 sRGB map as the v4 power fixture.
    // The non-square raster also distinguishes float screen fractions from
    // renderer-precision fractions when normalizing a projection light.
    u8 pixels[13 * 7 * 3];
    for (i32 y = 0; y < 7; ++y)
        for (i32 x = 0; x < 13; ++x)
            for (i32 c = 0; c < 3; ++c)
                pixels[3 * (13 * y + x) + c] =
                    (u8)(10 + (13 + 53*x + 87*y + 43*c + 19*y*x + 17*y*c + 29*x*c) % 244);
    CImage im = { .width = 13, .height = 7, .n_channels = 3, .fmt = CIMG_FMT_U8,
                  .u8_encoding = CIMG_ENC_SRGB, .pixels_u8 = pixels };
    const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtSpecParam ill = pbrt_spec_param_named(cs->illuminant_id);
    Float phot = pbrt_spec_param_to_photometric(&ill);
    Float r = PBRT_F(0.7), area = 2 * PBRT_PI * r * (r + r);
    Float ke = pbrt_light_image_mean_luminance(&im, cs) * (2 * area * PBRT_PI);
    Float scale = (1 / phot) * (23 / ke);
    Float illum = pbrt_light_image_illuminance(&im, cs);
    PbrtLight light;
    bool ok = pbrt_light_init_projection(&light, xf_identity(), im, false, cs, 1, 63, -1);
    EXPECT_TRUE(ok);
    if (!ok) return;
    Float proj = pbrt_light_projection_power(&light);
    pbrt_light_destroy(&light);
    Float sum_y;
    CImage map;
    ok = pbrt_light_goniometric_image(&im, &map, &sum_y);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_TRUE(map.n_channels == 1 && map.pixels_u8 && !map.pixels_f32);
    c_image_free(&map);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(scale == 0.018753395283143345);
    EXPECT_TRUE(proj == 0x1.ed80ccd9b9612p-2);
    EXPECT_TRUE(illum == 0x1.cdd3dc82dbf66p-1);
    EXPECT_TRUE(sum_y == 0x1.b555782ddd34cp+4);
#else
    EXPECT_TRUE(scale == 0.018753424286842346f);
    EXPECT_TRUE(proj == 0x1.ed80aep-2f);
    EXPECT_TRUE(illum == 0x1.cdd3cap-1f);
    EXPECT_TRUE(sum_y == 0x1.b5557ap+4f);
#endif
}

static void test_byte_light_radiance(void) {
    // RGBIlluminantSpectrum::Sample for linear and sRGB bytes, computed by
    // the reference renderer. An intermediate float image loses FP64 bits.
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float expected[2][4] = {
        {0x1.3f0e918d3ea94p-1, 0x1.7c01cd199f353p-3, 0x1.9b56f675ffb8dp-6, 0x1.567245712ea20p-8},
        {0x1.1415d3b072bfap-2, 0x1.9aa29bbdfc008p-5, 0x1.eab905295fe41p-8, 0x1.dd4b5cd441489p-10},
    };
#else
    const Float expected[2][4] = {
        {0x1.3f0ea4p-1f, 0x1.7c01f8p-3f, 0x1.9b56f6p-6f, 0x1.56721cp-8f},
        {0x1.1415d4p-2f, 0x1.9aa296p-5f, 0x1.eab8f6p-8f, 0x1.dd4b9p-10f},
    };
#endif
    u8 pixels[3] = {17, 98, 143};
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    Float scale = 1.357f;
    for (i32 e = 0; e < 2; ++e) {
        CImage img = { .width = 1, .height = 1, .n_channels = 3, .fmt = CIMG_FMT_U8,
                       .u8_encoding = e ? CIMG_ENC_SRGB : CIMG_ENC_LINEAR, .pixels_u8 = pixels };
        PbrtLight light;
        bool ok = pbrt_light_init_image_infinite(&light, xf_identity(), img, false, nullptr, scale);
        EXPECT_TRUE(ok);
        if (!ok) return;
        pbrt_light_preprocess(&light, (Bounds3f){vec3(-1, 0, 0), vec3(1, 0, 0)});
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0);
        Vec2f uv = vec2(0.23f, 0.35f);
        PbrtLightLeSample le = pbrt_light_sample_le(&light, uv, vec2(0.5f, 0.5f), &swl, 0, nullptr, nullptr);
        SampledSpectrum phi = pbrt_light_phi(&light, &swl);
        EXPECT_TRUE(le.valid);
        for (i32 k = 0; k < 4; ++k) {
            EXPECT_TRUE(le.L[k] == scale * expected[e][k]);
            EXPECT_TRUE(phi[k] == 4 * PBRT_PI * PBRT_PI * scale * expected[e][k]);
        }
        for (i32 comp = 0; comp <= 1; ++comp) {
            PbrtLightLiSample li = pbrt_light_sample_li(&light, ctx, uv, &swl, comp != 0, nullptr, nullptr);
            EXPECT_TRUE(li.valid && li.pdf == PBRT_INV_4PI);
            for (i32 k = 0; k < 4; ++k) EXPECT_TRUE(li.L[k] == scale * expected[e][k]);
        }
        pbrt_light_destroy(&light);
    }
}

static void test_point_light_scale_order(void) {
    f32 value = 0.713f;
    CImage map = { .width = 1, .height = 1, .n_channels = 1, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = &value };
    PbrtLight lights[3];
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    Float intensity = 1.237f, scale = 1.357f;
    pbrt_light_init_point(&lights[0], xf_identity(), pbrt_spec_param_const(intensity), scale, -1);
    pbrt_light_init_spot(&lights[1], xf_identity(), pbrt_spec_param_const(intensity), scale, 45, 30, -1);
    EXPECT_TRUE(pbrt_light_init_goniometric(&lights[2], xf_identity(), pbrt_spec_param_const(intensity),
                                             scale, map, false, -1));
    for (i32 i = 1; i < 16; ++i) {
        Vec3f p = vec3(0.125f, 0.25f, 0.65f + i * 0.17f);
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(p, 0);
        for (i32 j = 0; j < 3; ++j) {
            PbrtLightLiSample li = pbrt_light_sample_li(&lights[j], ctx, vec2(0, 0), &swl, false, nullptr, nullptr);
            Float emitted = scale * intensity;
            if (j == 2) emitted *= value;
            EXPECT_TRUE(li.valid && li.L[0] == emitted / v3_len_sq(p));
        }
    }
    for (i32 j = 0; j < 3; ++j) pbrt_light_destroy(&lights[j]);
}

/* Exact SampleLe / PDF_Le values from the nonuniform projection and
 * goniometric maps below. An extra normalization changes both directions. */
static void test_image_emission_directions(void) {
    f32 pixels[105];
    for (i32 i = 0; i < 105; ++i)
        pixels[i] = ((i * 7) % 23 + 1) / 32.f;
    CImage im = {.width = 7, .height = 5, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                 .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels};
    PbrtLight light[2];
    EXPECT_TRUE(pbrt_light_init_projection(&light[0], xf_rotate_x(21), im, false,
                                           pbrt_colorspace_get(PBRT_CS_SRGB), 23, 73, -1));
    im.width = 5;
    im.n_channels = 1;
    EXPECT_TRUE(pbrt_light_init_goniometric(&light[1], xf_rotate_y(37), pbrt_spec_param_const(1),
                                            23, im, false, -1));
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.25));
    const Vec2f u[] = {{3.5f / 128, 0.5f / 128}, {95.5f / 128, 23.5f / 128}};
    const Float expected[2][3] = {
#ifdef PBRT_FLOAT_AS_DOUBLE
        {-0x1.2eb06c8b32b83p-1, 0x1.c048f18f9ab56p-2, 0x1.c048f18f9ab54p-2},
        {0x1.2ad3d02a3674ep-2, 0x1.015412e40fc9dp-3, 0x1.015412e40fc9dp-3},
#else
        {-0x1.2eb06cp-1f, 0x1.c048fep-2f, 0x1.c048f4p-2f},
        {0x1.2ad3c8p-2f, 0x1.015414p-3f, 0x1.015414p-3f},
#endif
    };
    for (i32 i = 0; i < 2; ++i) {
        PbrtLightLeSample le = pbrt_light_sample_le(&light[i], u[i], vec2(0, 0), &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.ray.d.x == expected[i][0]);
        EXPECT_TRUE(le.pdf_dir == expected[i][1]);
        Float pos, dir;
        pbrt_light_pdf_le_inf(&light[i], le.ray, &pos, &dir);
        EXPECT_TRUE(pos == 0 && dir == expected[i][2]);
        pbrt_light_destroy(&light[i]);
    }
}

static void test_projection_goniometric_lights(void) {
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.45));
    Bounds3f scene_bounds = { vec3(-10, -10, -10), vec3(10, 10, 10) };

    /* ProjectionLight */
    {
        CImage img = make_synth_image(16, 16, synth_quadrant_img);
        PbrtLight l;
        EXPECT_TRUE(pbrt_light_init_projection(&l, xf_identity(), img, true, srgb, PBRT_F(1.0), PBRT_F(60.0), -1));
        pbrt_light_preprocess(&l, scene_bounds);

        /* Inside frustum */
        PbrtLightLiSample ls_in = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(-PBRT_F(0.3), PBRT_F(0.2), PBRT_F(2.0)), PBRT_F(0.0)),
            vec2(0, 0), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls_in.valid && ls_in.L[0] > PBRT_F(0.0));

        /* Behind projector => zero */
        PbrtLightLiSample ls_behind = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(2.0)), PBRT_F(0.0)),
            vec2(0, 0), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(!ls_behind.valid);

        /* SampleLe / PDF_Le consistency and Monte Carlo power match */
        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        PbrtRNG rng;
        pbrt_rng_set_sequence(&rng, 0x8811ULL, 1ULL);
        f64 sum_phi = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, vec2(PBRT_F(0.5), PBRT_F(0.5)), &swl, PBRT_F(0.0), nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.pdf_dir > PBRT_F(0.0));
            Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
            pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
            EXPECT_NEAR_F32(pdir, le.pdf_dir, PBRT_F(1e-3) * le.pdf_dir + PBRT_F(1e-4));
            sum_phi += (f64)(le.L[0] / le.pdf_dir);
        }
        EXPECT_NEAR_F64(sum_phi / (f64)N, (f64)phi[0], 0.03 * (f64)phi[0] + 1e-3);
        /* Compare against uniform-hemisphere integral of SampleLi*d^2 over frustum */
        f64 sum_ref = 0.0;
        constexpr i32 M = 16384;
        for (i32 i = 0; i < M; ++i) {
            Vec3f w = pbrt_sample_uniform_hemisphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
            PbrtLightLiSample ls = pbrt_light_sample_li(
                &l, pbrt_light_ctx_point(w, PBRT_F(0.0)), vec2(0, 0), &swl, true, nullptr, nullptr);
            if (ls.valid)
                sum_ref += (f64)ls.L[0] * (2.0 * (f64)PBRT_PI);
        }
        EXPECT_NEAR_F64(sum_phi / (f64)N, sum_ref / (f64)M, 0.05 * (sum_ref / (f64)M) + 1e-3);
        pbrt_light_destroy(&l);
    }

    /* In scan order, 2^24 + 1 rounds to 2^24 at every step. The reference
     * Phi uses a Float sum, not a double sum rounded after the last pixel. */
    {
        CImage img = make_synth_image(2, 2, synth_quadrant_img);
        for (i32 i = 0; i < 4; ++i)
            img.pixels_f32[3 * i] = i == 0 ? PBRT_F(0x1p24) : PBRT_F(1.0);
        PbrtLight l;
        EXPECT_TRUE(pbrt_light_init_goniometric(&l, xf_identity(),
                                                pbrt_spec_param_const(PBRT_F(1.0)), PBRT_F(1.0),
                                                img, true, -1));
        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
#ifndef PBRT_FLOAT_AS_DOUBLE
        for (i32 i = 0; i < 4; ++i)
            EXPECT_TRUE(phi[i] == PBRT_PI * PBRT_F(0x1p24));
        PbrtLightBounds bounds;
        EXPECT_TRUE(pbrt_light_bounds(&l, &bounds));
        EXPECT_TRUE(bounds.phi == PBRT_PI * PBRT_F(0x1p24));
#else
        for (i32 i = 0; i < 4; ++i)
            EXPECT_NEAR_F32(phi[i], PBRT_PI * (0x1p24 + 3.0), 1e-6);
        PbrtLightBounds bounds;
        EXPECT_TRUE(pbrt_light_bounds(&l, &bounds));
        EXPECT_NEAR_F32(bounds.phi, PBRT_PI * (0x1p24 + 3.0), 1e-6);
#endif
        pbrt_light_destroy(&l);
    }

    /* Projection uses the maximum channel per pixel; area bounds add all
     * channels in scan order. The first value dominates in Float only. */
    {
        CImage img = make_synth_image(2, 2, synth_quadrant_img);
        for (int i = 0; i < 12; ++i)
            img.pixels_f32[i] = i == 0 ? PBRT_F(0x1p24) : PBRT_F(1.0);
        PbrtLight l;
        PbrtLightBounds bounds;
        EXPECT_TRUE(pbrt_light_init_projection(&l, xf_identity(), img, false, srgb, PBRT_F(1.0), PBRT_F(60.0), -1));
        EXPECT_TRUE(pbrt_light_bounds(&l, &bounds));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(bounds.phi == PBRT_F(0x1p22));
#else
        EXPECT_NEAR_F32(bounds.phi, (0x1p24 + 3.0) * 0.25, 1e-6);
#endif
        pbrt_light_destroy(&l);
        PbrtLightShape tri = pbrt_lshape_triangle(vec3(0, 0, 0), vec3(2, 0, 0), vec3(0, 1, 0),
                                                  nullptr, nullptr, 0, false);
        pbrt_light_init_diffuse_area(&l, xf_identity(), tri, pbrt_spec_param_const(PBRT_F(1.0)),
                                     &img, true, srgb, PBRT_F(1.0), false, -1, false, -1);
        EXPECT_TRUE(pbrt_light_bounds(&l, &bounds));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(bounds.phi == (PBRT_F(0x1p24) / PBRT_F(12.0)) * PBRT_PI);
#else
        EXPECT_NEAR_F32(bounds.phi, ((0x1p24 + 11.0) / 12.0) * PBRT_PI, 1e-6);
#endif
        pbrt_light_destroy(&l);
    }

    /* GoniometricLight */
    {
        CImage img = make_synth_image(16, 16, synth_quadrant_img);
        PbrtLight l;
        EXPECT_TRUE(pbrt_light_init_goniometric(&l, xf_identity(),
                                                pbrt_spec_param_const(PBRT_F(2.0)), PBRT_F(1.0),
                                                img, true, -1));
        pbrt_light_preprocess(&l, scene_bounds);

        PbrtRNG rng;
        pbrt_rng_set_sequence(&rng, 0x8822ULL, 1ULL);
        f64 sum_phi = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, vec2(PBRT_F(0.5), PBRT_F(0.5)), &swl, PBRT_F(0.0), nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.pdf_dir > PBRT_F(0.0));
            Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
            pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
            EXPECT_NEAR_F32(pdir, le.pdf_dir, PBRT_F(1e-3) * le.pdf_dir + PBRT_F(1e-4));
            sum_phi += (f64)(le.L[0] / le.pdf_dir);
        }
        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        EXPECT_NEAR_F64(sum_phi / (f64)N, (f64)phi[0], 0.04 * (f64)phi[0] + 1e-2);
        pbrt_light_destroy(&l);
    }
}

/* ============================================================================
 * 8. UniformInfiniteLight (4 * pi^2 * R^2 Power Parity!)
 * ============================================================================ */

/* At distance 223, a triangle with area 2 uses area sampling.
 * (1 / 2) / (1 / 223^2) differs from 223^2 / 2 in both precisions. */
static void test_triangle_area_density(void) {
    Vec3f p[3] = { vec3(-1, -1, 223), vec3(1, -1, 223), vec3(0, 1, 223) };
    i32 indices[3] = { 0, 1, 2 };
    PbrtTriangleMesh mesh = { .p = p, .indices = indices, .n_verts = 3, .n_tris = 1 };
    PbrtShapeSampleContext ctx = {0};
    Vec2f u = vec2(0.5, 0.5);
    Vec3f wi = vec3(0, 0, 1);
    Float expected = PBRT_F(0.5) / (PBRT_F(1.0) / (223 * 223));
    PbrtShapeSample sample = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, u);
    EXPECT_TRUE(sample.valid && sample.pdf == expected);
    EXPECT_TRUE(pbrt_triangle_pdf_from_ctx(&mesh, 0, &ctx, wi) == expected);

    PbrtLightShape tri = pbrt_lshape_triangle(p[0], p[1], p[2], nullptr, nullptr, 0, false);
    PbrtLight light;
    pbrt_light_init_diffuse_area(&light, xf_identity(), tri, pbrt_spec_param_const(1),
                                 nullptr, false, nullptr, 1, true, -1, false, -1);
    SampledWavelengths swl = make_fixed_swl(0.5);
    PbrtLightSampleCtx ref = pbrt_light_ctx_point(ctx.p, 0);
    PbrtLightLiSample li = pbrt_light_sample_li(&light, ref, u, &swl, false, nullptr, nullptr);
    EXPECT_TRUE(li.valid && li.pdf == expected);
    EXPECT_TRUE(pbrt_light_pdf_li(&light, ref, wi, false) == expected);
    pbrt_light_destroy(&light);

    /* The 0.1-degree guard is a float literal even in the double renderer. */
    Vec3f octant[3] = { vec3(1, 0, 0), vec3(0, 1, 0), vec3(0, 0, 1) };
    Vec3f edge = v3_norm(vec3(1, 0, PBRT_F(0.00175)));
    Vec2f uv = pbrt_invert_spherical_triangle_sample(octant, ctx.p, edge);
    EXPECT_TRUE(uv.x == 0);
}

/* Both the light disk and its position density depend on the exact bound.
 * This radius separates Pi * (r * r) from (Pi * r) * r in both precisions. */
static void test_light_disk_pdf(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.51));
    const Float r = PBRT_F(0x1.04p-15);
    const Float pdf = PBRT_F(1.0) / (PBRT_PI * (r * r));
    Bounds3f bounds = { vec3(-r, 0, 0), vec3(r, 0, 0) };
    for (i32 distant = 0; distant < 2; ++distant) {
        PbrtLight l;
        if (distant)
            pbrt_light_init_distant(&l, xf_identity(), pbrt_spec_param_const(1), 1);
        else
            pbrt_light_init_uniform_infinite(&l, xf_identity(), pbrt_spec_param_const(1), 1);
        pbrt_light_preprocess(&l, bounds);
        PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(0.25, 0.75), vec2(0.5, 0.5),
                                                    &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos == pdf);
        Float ppos, pdir;
        pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
        EXPECT_TRUE(ppos == (distant ? PBRT_F(1.0) / (PBRT_PI * r * r) : pdf));
        // The radius is representable at both scales even though its square is not.
        i32 power = sizeof(Float) == 4 ? 80 : 560;
        for (i32 sign = -1; sign <= 1; sign += 2) {
            Float d = cf_ldexp(1, power * sign);
            Vec3f diag = vec3(0, 3 * d, 4 * d);
            pbrt_light_preprocess(&l, bounds3f_make(v3_neg(diag), diag));
            EXPECT_TRUE(l.scene_radius == 5 * d);
        }
        pbrt_light_destroy(&l);
    }
}

static void test_uniform_infinite_light(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.51));
    Bounds3f scene_bounds = { vec3(-4, -3, -2), vec3(4, 3, 2) };

    PbrtLight l;
    pbrt_light_init_uniform_infinite(&l, xf_identity(), pbrt_spec_param_const(PBRT_F(2.0)), PBRT_F(1.5));
    pbrt_light_preprocess(&l, scene_bounds);

    Float R = l.scene_radius;
    EXPECT_TRUE(R > PBRT_F(5.0));

    /* Critical parity check: Phi = 4 * pi^2 * R^2 * scale * L */
    SampledSpectrum phi = pbrt_light_phi(&l, &swl);
    Float expected_phi = PBRT_F(4.0) * PBRT_PI * PBRT_PI * R * R * PBRT_F(3.0);
    EXPECT_NEAR_F32(phi[0], expected_phi, PBRT_F(1e-3) * expected_phi);

    /* Le on ray miss */
    Ray r = { vec3(0, 0, 0), v3_norm(vec3(1, -2, 3)), PBRT_F(0.0), -1 };
    EXPECT_NEAR_F32(pbrt_light_le(&l, r, &swl)[0], PBRT_F(3.0), PBRT_F(1e-6));

    /* SampleLi: allow_incomplete_pdf=true => invalid; false => uniform sphere */
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
    PbrtLightLiSample ls_inc = pbrt_light_sample_li(&l, ctx, vec2(PBRT_F(0.3), PBRT_F(0.7)), &swl, true, nullptr, nullptr);
    EXPECT_TRUE(!ls_inc.valid);
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, r.d, true), PBRT_F(0.0), PBRT_F(1e-6));

    PbrtLightLiSample ls_full = pbrt_light_sample_li(&l, ctx, vec2(PBRT_F(0.3), PBRT_F(0.7)), &swl, false, nullptr, nullptr);
    EXPECT_TRUE(ls_full.valid);
    EXPECT_NEAR_F32(ls_full.pdf, PBRT_INV_4PI, PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, ls_full.wi, false), ls_full.pdf, PBRT_F(1e-6));
    EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, ctx.p, ls_full.wi) == ls_full.pdf);

    /* SampleLe / PDF_Le_inf consistency: L / (pdf_pos * pdf_dir) == 4 * pi^2 * R^2 * L */
    PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(PBRT_F(0.4), PBRT_F(0.6)), vec2(PBRT_F(0.2), PBRT_F(0.8)), &swl, PBRT_F(0.0), nullptr, nullptr);
    EXPECT_TRUE(le.valid);
    Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
    pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
    EXPECT_NEAR_F32(ppos, le.pdf_pos, PBRT_F(1e-6));
    EXPECT_NEAR_F32(pdir, le.pdf_dir, PBRT_F(1e-6));
    EXPECT_NEAR_F32(le.L[0] / (le.pdf_pos * le.pdf_dir), expected_phi, PBRT_F(1e-3) * expected_phi);

    pbrt_light_destroy(&l);

    /* The fixed light is dense, but an RGB texel's sigmoid is continuous. */
    const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    Vec3f rgb = vec3(PBRT_F(0.125), PBRT_F(0.75), PBRT_F(0.375));
    PbrtSpecParam sp = pbrt_spec_param_rgb_illuminant(cs, rgb);
    pbrt_light_init_uniform_infinite(&l, xf_identity(), sp, PBRT_F(1.0));
    SampledWavelengths f = { .lambda = { PBRT_F(449.25), PBRT_F(550.5), PBRT_F(359.5), PBRT_F(830.5) } };
    SampledWavelengths knots = { .lambda = { 449, 551, 360, 830 } };
    SampledSpectrum fixed = pbrt_light_le(&l, r, &f);
    SampledSpectrum at_knots = pbrt_spec_param_sample(&sp, &knots);
    SampledSpectrum texel = pbrt_rgb_illuminant_sample(cs, rgb, &f);
    SampledSpectrum mod = pbrt_rgb_unbounded_sample(cs, rgb, &f);
    for (int i = 0; i < 3; ++i) {
        Float ill = pbrt_named_spectrum_eval(cs->illuminant_id, knots.lambda[i]);
        EXPECT_TRUE(ill > 0 && fixed[i] == at_knots[i]);
        EXPECT_NEAR_F32(texel[i], mod[i] * ill, PBRT_F(1e-6));
        EXPECT_TRUE(pbrt_illuminant_eval(cs, f.lambda[i]) == ill);
    }
    EXPECT_TRUE(texel[1] != fixed[1]);
    EXPECT_TRUE(fixed[3] == 0 && texel[3] == 0);
    pbrt_light_destroy(&l);
}

/* ============================================================================
 * 9. ImageInfiniteLight on Real Scene EXR (Compensated vs Raw + 4*pi^2*R^2!)
 * ============================================================================ */

static void test_image_infinite_rounded_uv(void) {
    /* Only (1,0) or (3,0) is bright. UV.x rounds to 0.5 or 1; respectively
     * the adjacent texel and the opposite row at the octahedral seam are black. */
    for (i32 x = 1; x <= 3; x += 2) {
        f32 pixels[4 * 4 * 3] = {};
        pixels[3 * x] = pixels[3 * x + 1] = pixels[3 * x + 2] = 1;
        CImage img = { .width = 4, .height = 4, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                       .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels };
        PbrtLight l;
        EXPECT_TRUE(pbrt_light_init_image_infinite(&l, xf_identity(), img, false, nullptr, 1));
        SampledWavelengths swl = make_fixed_swl(PBRT_F(.42));
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0);
        Vec2f u = vec2(PBRT_ONE_MINUS_EPS, PBRT_F(.5));
        for (i32 comp = 0; comp < 2; ++comp) {
            PbrtLightLiSample mid = pbrt_light_sample_li(&l, ctx, vec2(PBRT_F(.5), PBRT_F(.5)), &swl, comp, nullptr, nullptr);
            PbrtLightLiSample li = pbrt_light_sample_li(&l, ctx, u, &swl, comp, nullptr, nullptr);
            EXPECT_TRUE(mid.valid && mid.L[0] > 0);
            EXPECT_TRUE(li.valid && li.pdf == 16 * PBRT_INV_4PI && li.L[0] == 0);
        }
        PbrtLightLeSample le = pbrt_light_sample_le(&l, u, vec2(PBRT_F(.5), PBRT_F(.5)), &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_dir == 16 * PBRT_INV_4PI && le.L[0] == 0);
        pbrt_light_destroy(&l);
    }
}

/* A direction that rounds onto the north pole maps to (0.5, 0.5).
 * Normalizing again would move it into the black texel on the left. */
static void test_image_infinite_pdf_direction(void) {
    f32 pixels[2 * 2 * 3] = {};
    pixels[9] = pixels[10] = pixels[11] = 1;
    CImage img = { .width = 2, .height = 2, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                   .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels };
    PbrtLight l;
    EXPECT_TRUE(pbrt_light_init_image_infinite(&l, xf_identity(), img, false, nullptr, 1));
    pbrt_light_preprocess(&l, bounds3f_make(vec3(-1, -1, -1), vec3(1, 1, 1)));
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3_splat(0), 0);
    Vec3f wi = vec3(-0x1p-11, 0, 1);
    Float expected = PBRT_F(1.0) / PBRT_PI;
    EXPECT_TRUE(pbrt_light_pdf_li(&l, ctx, wi, false) == expected);
    EXPECT_TRUE(pbrt_light_pdf_li(&l, ctx, wi, true) == expected);
    Float pos, dir;
    pbrt_light_pdf_le_inf(&l, ray_make(ctx.p, v3_neg(wi), 0, -1), &pos, &dir);
    EXPECT_TRUE(dir == expected);
    EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, ctx.p, wi) == expected);
    pbrt_light_destroy(&l);
}

static void test_image_infinite_light_real_exr(void) {
    char exr_path[512];
    if (!test_scene_path(exr_path, sizeof(exr_path), PAVILION_NIGHT_EXR_REL) ||
        !sys_file_exists(exr_path)) {
        c_printf("    [SKIP] missing %s\n", PAVILION_NIGHT_EXR_REL);
        return;
    }
    CImage img = {};
    bool ok = c_image_read(exr_path, CIMG_ENC_AUTO, PBRT_F(1.0), &img);
    EXPECT_TRUE(ok);
    if (!ok) return;

    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.42));
    Bounds3f scene_bounds = { vec3(-5, -5, -5), vec3(5, 5, 5) };

    PbrtLight l;
    Transform xf = xf_rotate(PBRT_F(35.0), vec3(0, 1, 0));
    EXPECT_TRUE(pbrt_light_init_image_infinite(&l, xf, img, true, srgb, PBRT_F(1.25)));
    pbrt_light_preprocess(&l, scene_bounds);

    /* Verify Phi matches 4 * pi^2 * R^2 * mean(L_spectral(pixel)) */
    f64 sum_spec0 = 0.0;
    usize npix = (usize)l.image.width * (usize)l.image.height;
    for (usize i = 0; i < npix; ++i) {
        const f32 *px = &l.image.pixels_f32[i * (usize)l.image.n_channels];
        Vec3f rgb = vec3(cf_max(px[0], PBRT_F(0.0)), cf_max(px[1], PBRT_F(0.0)), cf_max(px[2], PBRT_F(0.0)));
        sum_spec0 += (f64)(PBRT_F(1.25) * pbrt_rgb_illuminant_sample(srgb, rgb, &swl)[0]);
    }
    f64 avg_spec0 = sum_spec0 / (f64)npix;
    SampledSpectrum phi = pbrt_light_phi(&l, &swl);
    f64 factor_4pi2R2 = 4.0 * PBRT_PI_D * PBRT_PI_D * (f64)l.scene_radius * (f64)l.scene_radius;
    EXPECT_NEAR_F64((f64)phi[0], factor_4pi2R2 * avg_spec0, 1e-4 * (f64)phi[0] + 1e-4);

    /* Verify SampleLi PDF matches PDF_Li in BOTH compensated and uncompensated modes,
     * AND uncompensated Monte Carlo integral matches 4*pi * avg_L!
     * Note: Under 35-deg rotation, ~0.5% of samples fall within 1e-6 of a texel edge on a
     * high-res discontinuous EXR and round to an adjacent texel; verify >98.5% exact match! */
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x9911ULL, 1ULL);

    f64 mc_raw_L = 0.0;
    i32 n_comp_zero_raw_pos = 0;
    i32 n_pdf_diff = 0;
    i32 n_raw_edge_mismatch = 0;
    i32 n_comp_edge_mismatch = 0;
    constexpr i32 N = 8192;
    for (i32 i = 0; i < N; ++i) {
        Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));

        /* Uncompensated (allow_incomplete_pdf = false) */
        PbrtLightLiSample ls_raw = pbrt_light_sample_li(&l, ctx, u, &swl, false, nullptr, nullptr);
        EXPECT_TRUE(ls_raw.valid && ls_raw.pdf > PBRT_F(0.0));
        Float pdf_raw = pbrt_light_pdf_li(&l, ctx, ls_raw.wi, false);
        if (cf_fabs(pdf_raw - ls_raw.pdf) > PBRT_F(1e-3) * ls_raw.pdf + PBRT_F(1e-5))
            ++n_raw_edge_mismatch;
        mc_raw_L += (f64)(ls_raw.L[0] / ls_raw.pdf);

        /* Compare compensated PDF at the same direction */
        Float pdf_comp_at_raw = pbrt_light_pdf_li(&l, ctx, ls_raw.wi, true);
        if (pdf_comp_at_raw == PBRT_F(0.0) && pdf_raw > PBRT_F(0.0))
            ++n_comp_zero_raw_pos;
        if (cf_fabs(pdf_comp_at_raw - pdf_raw) > PBRT_F(1e-4))
            ++n_pdf_diff;

        /* Compensated (allow_incomplete_pdf = true) */
        PbrtLightLiSample ls_comp = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls_comp.valid && ls_comp.pdf > PBRT_F(0.0));
        Float pdf_comp = pbrt_light_pdf_li(&l, ctx, ls_comp.wi, true);
        if (cf_fabs(pdf_comp - ls_comp.pdf) > PBRT_F(1e-3) * ls_comp.pdf + PBRT_F(1e-5))
            ++n_comp_edge_mismatch;
    }

    EXPECT_TRUE(n_raw_edge_mismatch < N / 100);
    EXPECT_TRUE(n_comp_edge_mismatch < N / 100);

    /* Compensated distribution MUST strictly zero out below-average pixels */
    EXPECT_TRUE(n_comp_zero_raw_pos > 100);
    EXPECT_TRUE(n_pdf_diff > 1000);

    /* Uncompensated Monte Carlo integral == 4 * pi * avg_L */
    f64 expected_sph_int = 4.0 * PBRT_PI_D * avg_spec0;
    EXPECT_NEAR_F64(mc_raw_L / (f64)N, expected_sph_int, 0.03 * expected_sph_int + 1e-4);

    /* SampleLe / PDF_Le_inf consistency and Phi check */
    f64 mc_phi = 0.0;
    i32 n_le_edge_mismatch = 0;
    constexpr i32 N_LE = 4096;
    for (i32 i = 0; i < N_LE; ++i) {
        Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, u2, &swl, PBRT_F(0.0), nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos > PBRT_F(0.0) && le.pdf_dir > PBRT_F(0.0));
        Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
        pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
        EXPECT_NEAR_F32(ppos, le.pdf_pos, PBRT_F(1e-5));
        if (cf_fabs(pdir - le.pdf_dir) > PBRT_F(1e-3) * le.pdf_dir + PBRT_F(1e-5))
            ++n_le_edge_mismatch;
        mc_phi += (f64)(le.L[0] / (le.pdf_pos * le.pdf_dir));
    }
    EXPECT_TRUE(n_le_edge_mismatch < N_LE / 100);
    EXPECT_NEAR_F64(mc_phi / (f64)N_LE, (f64)phi[0], 0.04 * (f64)phi[0] + 1e-3);

    pbrt_light_destroy(&l);
}

/* ============================================================================
 * 10. PortalImageInfiniteLight (WindowedPC2D, Zero Outside Portal, Solid Angle)
 * ============================================================================ */

static Vec3f synth_env_img(i32 x, i32 y, i32 w, i32 h) {
    Float u = ((Float)x + PBRT_F(0.5)) / (Float)w;
    Float v = ((Float)y + PBRT_F(0.5)) / (Float)h;
    Float bright = PBRT_F(0.4) + PBRT_F(3.0) * cf_sin(u * PBRT_PI) * cf_sin(v * PBRT_PI);
    Float spot = ((u - PBRT_F(0.35)) * (u - PBRT_F(0.35)) + (v - PBRT_F(0.6)) * (v - PBRT_F(0.6)) < PBRT_F(0.04)) ? PBRT_F(8.0) : PBRT_F(0.0);
    return vec3(bright + spot, PBRT_F(0.8) * bright + PBRT_F(0.5) * spot, PBRT_F(0.5) * bright);
}

static void test_portal_window_precision(void) {
    // A bright column outside the window must not erase a unit column inside.
    const Float values[] = {0x1p26, 1, 0x1p26, 1};
    PbrtWindowedPC2D dist;
    pbrt_wpc2d_init(&dist, values, 2, 2);
    Bounds2f right = bounds2f_make(vec2(0.5, 0), vec2(1, 1));
    Bounds2f inner = bounds2f_make(vec2(0.625, 0.25), vec2(0.875, 0.75));
    EXPECT_TRUE(pbrt_sat_integral(&dist.sat, right) == 0.5);
    EXPECT_TRUE(pbrt_sat_integral(&dist.sat, inner) == 0.125);
    Vec2f sample = {0};
    Float pdf = 0;
    EXPECT_TRUE(pbrt_wpc2d_sample(&dist, vec2(0.25, 0.25), right, &sample, &pdf));
    EXPECT_TRUE(sample.x == 0.625 && sample.y == 0.25 && pdf == 2);
    EXPECT_TRUE(pbrt_wpc2d_pdf(&dist, sample, right) == pdf);
    pbrt_wpc2d_destroy(&dist);

    // A one-texel map seen through the central half of each axis has
    // density 4 in image space. Evaluate its Jacobian on the supplied wi.
    f32 texel[] = {1, 1, 1};
    CImage image = {.width = 1, .height = 1, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = texel};
    Vec3f corners[4] = {vec3(-1, -1, -1), vec3(1, -1, -1),
                        vec3(1, 1, -1), vec3(-1, 1, -1)};
    PbrtLight l;
    bool ready = pbrt_light_init_portal_infinite(&l, xf_identity(), &image,
                                                pbrt_colorspace_get(PBRT_CS_SRGB), 1, corners);
    EXPECT_TRUE(ready);
    if (!ready) return;
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0);
    Bounds2f window = bounds2f_make(vec2(0.25, 0.25), vec2(0.75, 0.75));
    Float density = pbrt_wpc2d_pdf(&l.portal_distrib, vec2(0.5, 0.5), window);
    EXPECT_NEAR_F32(density, 4, PBRT_F(1e-6));
    for (i32 i = 1; i <= 16; ++i) {
        Vec3f wi = v3_norm(vec3((Float)i / 32, 0.25, -1));
        Float xy = wi.x * wi.y;
        Float jac = (PBRT_PI * PBRT_PI) * (-wi.z + xy * xy / -wi.z);
        EXPECT_TRUE(pbrt_light_pdf_li(&l, ctx, wi, false) == density / jac);
    }
    pbrt_light_destroy(&l);
}

static void test_portal_grid_coordinates(void) {
    // The window ends exactly on a texel boundary in renderer precision.
    // The bright neighbor contributes neither to the PDF nor to the CDF.
    for (i32 i = 0; i < 2; ++i) {
        i32 n = i ? 25 : 3, k = i ? 7 : 1;
        Float values[25] = {};
        values[k - 1] = 1;
        values[k] = i ? 0x1p52f : 0x1p26f;
        Float lo = (Float)(k - 1) / n, hi = (Float)k / n;
        for (i32 y = 0; y < 2; ++y) {
            PbrtWindowedPC2D d;
            pbrt_wpc2d_init(&d, values, y ? 1 : n, y ? n : 1);
            Bounds2f b = y ? bounds2f_make(vec2(0, lo), vec2(1, hi))
                           : bounds2f_make(vec2(lo, 0), vec2(hi, 1));
            EXPECT_TRUE(pbrt_sat_integral(&d.sat, b) == (Float)1 / n);
            Vec2f p = {};
            Float pdf = 0;
            EXPECT_TRUE(pbrt_wpc2d_sample(&d, vec2(.5f, .5f), b, &p, &pdf));
            EXPECT_TRUE(pdf == n && pbrt_wpc2d_pdf(&d, p, b) == pdf);
            EXPECT_NEAR_F64(y ? p.y : p.x, (lo + hi) / 2, pbrt_gamma(8));
            pbrt_wpc2d_destroy(&d);
        }
    }
}

static void test_portal_conditional_column(void) {
    // The selected column emits only in the first row. Its bright neighbor
    // emits only in the second, so even a rounded sliver changes the median.
    const struct { i32 n, x; Float bright, u; } cases[] = {
        {3, 0, 0x1p26f, 0}, {3, 0, 0x1p26f, 0x1p-28f}, {25, 6, 0x1p52f, 0x1p-54f},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        i32 n = cases[i].n, x = cases[i].x;
        Float values[50] = {};
        values[x] = 1;
        values[n + x + 1] = cases[i].bright;
        PbrtWindowedPC2D dist;
        pbrt_wpc2d_init(&dist, values, n, 2);
        for (i32 clipped = 0; clipped <= 1; ++clipped) {
            Float inset = clipped ? PBRT_F(0.125) : 0;
            Bounds2f b = bounds2f_make(vec2(0, inset), vec2(1, 1 - inset));
            Vec2f p = {};
            Float pdf = 0;
            EXPECT_TRUE(pbrt_wpc2d_sample(&dist, vec2(cases[i].u, .5f), b, &p, &pdf));
            EXPECT_TRUE((i32)(p.x * n) == x && p.y == (inset + PBRT_F(0.5)) / 2);
            EXPECT_TRUE(pdf > 0 && pdf == pbrt_wpc2d_pdf(&dist, p, b));
        }
        pbrt_wpc2d_destroy(&dist);
    }
}

static void test_portal_thin_integral(void) {
    // The last texel has unit density. Interpolated prefixes on opposite
    // edges of a one-ULP window may round to the same double.
    for (i32 axes = 1; axes <= 3; ++axes) {
        i32 nx = (axes & 1) ? 2 : 1, ny = (axes & 2) ? 2 : 1;
        Float values[4] = {2, 2, 2, 2};
        values[nx * ny - 1] = 1;
        PbrtWindowedPC2D d;
        pbrt_wpc2d_init(&d, values, nx, ny);
        for (i32 edge = 0; edge < 2; ++edge) {
            Float lo = edge ? pbrt_next_float_down(1) : PBRT_F(0.5);
            Float hi = pbrt_next_float_up(lo);
            Bounds2f b = bounds2f_make(vec2(nx == 2 ? lo : 0, ny == 2 ? lo : 0),
                                       vec2(nx == 2 ? hi : 1, ny == 2 ? hi : 1));
            Float area = axes == 3 ? (hi - lo) * (hi - lo) : hi - lo;
            EXPECT_TRUE(pbrt_sat_integral(&d.sat, b) == area);
            Float pdf = 0;
            Vec2f p = {};
            EXPECT_TRUE(pbrt_wpc2d_sample(&d, vec2(.5f, .5f), b, &p, &pdf));
            EXPECT_TRUE(pdf == 1 / area && pbrt_wpc2d_pdf(&d, p, b) == pdf);
            b.pmin = b.pmax;
            EXPECT_TRUE(pbrt_sat_integral(&d.sat, b) == 0);
            EXPECT_TRUE(!pbrt_wpc2d_sample(&d, vec2(.5f, .5f), b, &p, &pdf));
        }
        pbrt_wpc2d_destroy(&d);
    }

    // Multiplying by 3 can map both edges to 1. At 9/10 the two
    // sides have equal mass despite a 1:2 ratio of covered widths.
    for (i32 split = 0; split <= 1; ++split) {
        i32 n = split ? 10 : 3, k = split ? 9 : 1;
        Float edge = (Float)k / n;
        Float lo = split ? pbrt_next_float_down(edge) : edge;
        Float hi = pbrt_next_float_up(edge);
        if (split) hi = pbrt_next_float_up(hi);
        Float values[10] = {};
        values[k - 1] = 2;
        values[k] = 1;
        Float mass = 2 * (edge - lo) + (hi - edge);
        for (i32 y = 0; y <= 1; ++y) {
            PbrtWindowedPC2D d;
            pbrt_wpc2d_init(&d, values, y ? 1 : n, y ? n : 1);
            Bounds2f b = y ? bounds2f_make(vec2(0, lo), vec2(1, hi))
                           : bounds2f_make(vec2(lo, 0), vec2(hi, 1));
            EXPECT_TRUE(pbrt_sat_integral(&d.sat, b) == mass);
            Float pdf = 0;
            Vec2f p = {};
            EXPECT_TRUE(pbrt_wpc2d_sample(&d, vec2(.5f, .5f), b, &p, &pdf));
            EXPECT_TRUE((y ? p.y : p.x) >= edge);
            EXPECT_TRUE(pdf == 1 / mass && pbrt_wpc2d_pdf(&d, p, b) == pdf);
            pbrt_wpc2d_destroy(&d);
        }
    }

    // Three columns of coverage straddle a row boundary. The weighted
    // row sums are 15 and 12, respectively.
    const Float cells[8] = {2, 4, 6, 8, 1, 3, 5, 7};
    Float lo = pbrt_next_float_down(.5f), hi = pbrt_next_float_up(.5f);
    Bounds2f b = bounds2f_make(vec2(.125f, lo), vec2(.875f, hi));
    PbrtSummedAreaTable sat;
    pbrt_sat_init(&sat, cells, 4, 2);
    EXPECT_TRUE(pbrt_sat_integral(&sat, b) == (15 * (.5f - lo) + 12 * (hi - .5f)) / 4);
    pbrt_sat_destroy(&sat);
}

static void test_portal_sparse_cdf(void) {
    // Endpoints of a CDF plateau must still select the only lit texel.
    const Float u[] = {0, .5f, PBRT_ONE_MINUS_EPS, 1};
    const i32 widths[] = {3, 6, 11, 22};
    Bounds2f full = bounds2f_make(vec2(0, 0), vec2(1, 1));
    for (i32 y = 0; y <= 1; ++y) {
        for (usize i = 0; i < sizeof(widths) / sizeof(widths[0]); ++i) {
            i32 n = widths[i];
            for (i32 k = 0; k < n; ++k) {
                Float values[22] = {};
                values[k] = 1;
                PbrtWindowedPC2D d;
                pbrt_wpc2d_init(&d, values, y ? 1 : n, y ? n : 1);
                for (usize j = 0; j < sizeof(u) / sizeof(u[0]); ++j) {
                    Vec2f p = {};
                    Float pdf = 0;
                    EXPECT_TRUE(pbrt_wpc2d_sample(&d, vec2(u[j], u[j]), full, &p, &pdf));
                    EXPECT_TRUE(i32_min((i32)((y ? p.y : p.x) * n), n - 1) == k);
                    EXPECT_TRUE(pdf > 0 && pdf == pbrt_wpc2d_pdf(&d, p, full));
                }
                pbrt_wpc2d_destroy(&d);
            }
        }

        // In FP32 both endpoints of the one-ULP window round to cell 5.
        // Widening it by one more ULP makes cell 4 representable again.
        Float values[11] = {[4] = 1};
        PbrtWindowedPC2D d;
        pbrt_wpc2d_init(&d, values, y ? 1 : 11, y ? 11 : 1);
        Float hi = (Float)5 / 11, lo = hi;
        for (i32 step = 1; step <= 2; ++step) {
            lo = pbrt_next_float_down(lo);
            Bounds2f b = y ? bounds2f_make(vec2(0, lo), vec2(1, hi))
                           : bounds2f_make(vec2(lo, 0), vec2(hi, 1));
            Vec2f p = {};
            Float pdf = 0;
            bool ok = pbrt_wpc2d_sample(&d, vec2(1, 1), b, &p, &pdf);
            EXPECT_TRUE(ok == (lo * 11 < 5));
            if (ok) {
                Float v = y ? p.y : p.x;
                EXPECT_TRUE(v >= lo && v <= hi && (i32)(v * 11) == 4);
                EXPECT_TRUE(pdf > 0 && pdf == pbrt_wpc2d_pdf(&d, p, b));
            }
        }
        pbrt_wpc2d_destroy(&d);
    }
}

static void test_portal_window_endpoints(void) {
    // A rounded k/n can index a black cell just outside either end of the window.
    const i32 cases[][2] = {{11, 5}, {11, 9}, {23, 7}, {23, 15}, {47, 24}};
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        i32 n = cases[i][0], k = cases[i][1];
        for (i32 lower = 0; lower <= 1; ++lower) {
            Float values[47];
            for (i32 j = 0; j < n; ++j) values[j] = lower ? j >= k : j < k;
            Float lo = (k - (lower ? 0 : PBRT_F(0.25))) / n;
            Float hi = (k + (lower ? PBRT_F(0.25) : 0)) / n;
            Float u = lower ? 0 : PBRT_ONE_MINUS_EPS;
            for (i32 y = 0; y <= 1; ++y) {
                PbrtWindowedPC2D dist;
                pbrt_wpc2d_init(&dist, values, y ? 1 : n, y ? n : 1);
                Bounds2f b = y ? bounds2f_make(vec2(0, lo), vec2(1, hi))
                               : bounds2f_make(vec2(lo, 0), vec2(hi, 1));
                Vec2f p = {};
                Float pdf = 0;
                EXPECT_TRUE(pbrt_wpc2d_sample(&dist, y ? vec2(.5f, u) : vec2(u, .5f), b, &p, &pdf));
                EXPECT_TRUE((i32)((y ? p.y : p.x) * n) == (lower ? k : k - 1));
                EXPECT_TRUE(pdf > 0 && pdf == pbrt_wpc2d_pdf(&dist, p, b));
                pbrt_wpc2d_destroy(&dist);
            }
        }
    }
}

static void test_portal_sample_edges(void) {
    f32 texel[] = {1, 1, 1};
    CImage image = {.width = 1, .height = 1, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = texel};
    Vec3f corners[] = {{-1, -1, 1}, {-1, 1, 1}, {1, 1, 1}, {1, -1, 1}};
    PbrtLight light;
    bool ready = pbrt_light_init_portal_infinite(&light, xf_identity(), &image,
                                                pbrt_colorspace_get(PBRT_CS_SRGB), 1, corners);
    EXPECT_TRUE(ready);
    if (!ready) return;
    pbrt_light_preprocess(&light, (Bounds3f){vec3(-2, -2, -2), vec3(2, 2, 2)});
    SampledWavelengths swl = make_fixed_swl(.25f);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, -1, -.5f), 0);
    PbrtLightLiSample li = pbrt_light_sample_li(&light, ctx, vec2(0, 5.f / 16), &swl,
                                               false, nullptr, nullptr);
    EXPECT_TRUE(li.valid && li.pdf > 0 && li.L[0] > 0);
    EXPECT_TRUE(li.pdf == pbrt_light_pdf_li(&light, ctx, li.wi, false));
    EXPECT_TRUE(pbrt_light_le(&light, ray_make(ctx.p, li.wi, 0, -1), &swl)[0] == li.L[0]);
    Vec3f outside = v3_norm(vec3(-2, 1, 1));
    EXPECT_TRUE(pbrt_light_pdf_li(&light, ctx, outside, false) == 0);
    EXPECT_TRUE(spec_is_zero(pbrt_light_le(&light, ray_make(ctx.p, outside, 0, -1), &swl)));

    // At grazing angles the unit x component can round to exactly one.
    Vec3f zero = vec3(0, 0, 0);
    Vec3f grazing = v3_norm(vec3(1, 0, sizeof(Float) == 4 ? 0x1p-15f : 0x1p-30f));
    Float dir = 0;
    pbrt_light_pdf_le_inf(&light, ray_make(zero, v3_neg(grazing), 0, -1), nullptr, &dir);
    EXPECT_NEAR_F64(dir * (PBRT_PI * PBRT_PI) * grazing.z, 1, pbrt_gamma(8));

    Vec2f u[] = {{0, 0}, {0, .5f}, {PBRT_ONE_MINUS_EPS, .5f}, {0, 1}, {1, 0}};
    for (usize i = 0; i < sizeof(u) / sizeof(u[0]); ++i) {
        PbrtLightLeSample le = pbrt_light_sample_le(&light, u[i], vec2(.5f, .5f), &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_dir > 0 && le.ray.d.x * (u[i].x == 0 ? 1 : -1) > 0);
        if (u[i].x == 1 || u[i].y == 1) EXPECT_TRUE(le.ray.d.x == -le.ray.d.y);
        pbrt_light_pdf_le_inf(&light, le.ray, nullptr, &dir);
        EXPECT_NEAR_F64(le.pdf_dir, dir, pbrt_gamma(16) * le.pdf_dir);
    }
    pbrt_light_destroy(&light);
}

static void test_portal_narrow_window(void) {
    // A rounded midpoint at u=1/4 is in the next column. A valid sample
    // from the narrow overlap must retain the first column's probability.
    f32 pixels[4 * 4 * 3];
    for (i32 i = 0; i < 4 * 4 * 3; ++i) pixels[i] = 1;
    CImage image = {.width = 4, .height = 4, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels};
    Float lo = pbrt_next_float_down(-1), hi = -1;
    if (sizeof(Float) == 4) lo = pbrt_next_float_down(lo);
    else hi = pbrt_next_float_up(hi);
    Vec3f corners[] = {{lo, -1, 1}, {lo, 1, 1}, {hi, 1, 1}, {hi, -1, 1}};
    PbrtLight light;
    bool ready = pbrt_light_init_portal_infinite(&light, xf_identity(), &image,
                                                pbrt_colorspace_get(PBRT_CS_SRGB), 1, corners);
    EXPECT_TRUE(ready);
    if (!ready) return;
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0);
    SampledWavelengths swl = make_fixed_swl(.25f);
    i32 valid = 0;
    for (i32 i = 0; i < 128; ++i) {
        Vec2f u = vec2(0, (Float)i / 128);
        PbrtLightLiSample li = pbrt_light_sample_li(&light, ctx, u, &swl, false, nullptr, nullptr);
        if (!li.valid) continue;
        ++valid;
        Float x = (cf_atan2(li.wi.x, li.wi.z) + PBRT_PI_OVER_2) / PBRT_PI;
        EXPECT_TRUE(x < PBRT_F(0.25));
        EXPECT_TRUE(li.pdf > 0 && li.pdf == pbrt_light_pdf_li(&light, ctx, li.wi, false));
    }
    EXPECT_TRUE(valid > 0);
    pbrt_light_destroy(&light);
}

static void test_portal_emission_support(void) {
    f32 texel[] = {1, 1, 1};
    CImage image = {.width = 1, .height = 1, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = texel};
    SampledWavelengths swl = make_fixed_swl(.25f);
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    Vec2f half = vec2(.5f, .5f);
    Vec3f zero = vec3(0, 0, 0);
    PbrtLight light;
    Vec3f corners[] = {{-.5f, -2, -3}, {.5f, -2, -3}, {.5f, -1, -3}, {-.5f, -1, -3}};
    bool ready = pbrt_light_init_portal_infinite(&light, xf_identity(), &image, srgb, 1, corners);
    EXPECT_TRUE(ready);
    if (!ready) return;
    pbrt_light_preprocess(&light, (Bounds3f){vec3(-1, -1, -1), vec3(1, 1, 1)});
    // A hit on the portal behind the disk (negative ray parameter) is valid.
    // The opposite direction misses the aperture but has the same proposal.
    for (i32 miss = 0; miss < 2; ++miss) {
        Vec2f uv = vec2(miss ? .625f : .375f, .5f);
        PbrtLightLeSample s = pbrt_light_sample_le(&light, uv, half, &swl, .25f, nullptr, nullptr);
        EXPECT_TRUE(s.valid && s.pdf_pos > 0 && s.pdf_dir > 0);
        EXPECT_TRUE(s.ray.time == .25f && s.ray.o.z > -3 && s.ray.d.z > 0);
        EXPECT_TRUE((s.ray.d.y < 0) == miss);
        EXPECT_TRUE(spec_is_zero(s.L) == miss);
        Ray to_light = ray_make(zero, v3_neg(s.ray.d), s.ray.time, -1);
        EXPECT_TRUE(pbrt_light_le(&light, to_light, &swl)[0] == s.L[0]);
        Float pos, dir;
        pbrt_light_pdf_le_inf(&light, s.ray, &pos, &dir);
        EXPECT_TRUE(pos == s.pdf_pos);
        EXPECT_NEAR_F64(dir, s.pdf_dir, pbrt_gamma(16) * s.pdf_dir);
    }
    pbrt_light_destroy(&light);

    Vec3f square[] = {{-1, -1, 1}, {-1, 1, 1}, {1, 1, 1}, {1, -1, 1}};
    ready = pbrt_light_init_portal_infinite(&light, xf_identity(), &image, srgb, 1, square);
    EXPECT_TRUE(ready);
    if (!ready) return;
    // Test all four edges at a corner, and one representable step outside.
    for (i32 i = 0; i < 4; ++i) {
        for (i32 miss = 0; miss < 2; ++miss) {
            Float hi = miss ? pbrt_next_float_up(1) : 1;
            Float x = i == 0 ? -hi : i == 1 ? hi : 1;
            Float y = i == 2 ? -hi : i == 3 ? hi : 1;
            pbrt_light_preprocess(&light, (Bounds3f){vec3(x, y, -2), vec3(x, y, 2)});
            PbrtLightLeSample s = pbrt_light_sample_le(&light, half, half, &swl, 0, nullptr, nullptr);
            EXPECT_TRUE(s.valid && s.pdf_pos > 0 && s.pdf_dir > 0 && spec_is_zero(s.L) == miss);
            EXPECT_TRUE(s.ray.o.x == x && s.ray.o.y == y && s.ray.o.z == 2);
            EXPECT_TRUE(!pbrt_light_accepts_first_scatter(&light, s.ray.o));
        }
    }
    EXPECT_TRUE(!pbrt_light_accepts_first_scatter(&light, vec3(0, 0, 1)));
    EXPECT_TRUE(pbrt_light_accepts_first_scatter(&light, vec3(0, 0, pbrt_next_float_down(1))));
    pbrt_light_destroy(&light);
}

static Vec3f portal_test_corner(Float x, Float y, bool rotated) {
    return rotated ? vec3(3 * x, 4 * x, y) : vec3(x, y, 0);
}

static void test_portal_distant_aperture_edges(void) {
    /* A power-of-two disk radius gives a line through the origin exactly.
     * Rounding both corner offsets to -o must not admit a miss. */
    const Float large = sizeof(Float) == 4 ? 0x1p30f : 0x1p59;
    f32 texel[] = {1, 1, 1};
    CImage image = {.width = 1, .height = 1, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = texel};
    SampledWavelengths swl = make_fixed_swl(0.25f);
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    for (i32 size = 0; size < 2; ++size) {
        Float radius = size ? large : 1;
        Float h = radius / large;
        for (i32 rotated = 0; rotated < 2; ++rotated) {
            for (i32 side = -2; side <= 1; ++side) {
                Float lo = side * h, hi = (side + 1) * h;
                Vec3f corners[] = {portal_test_corner(lo, -h, rotated), portal_test_corner(lo, h, rotated),
                                   portal_test_corner(hi, h, rotated), portal_test_corner(hi, -h, rotated)};
                PbrtLight light;
                bool ready = pbrt_light_init_portal_infinite(&light, xf_identity(), &image, srgb, 1, corners);
                EXPECT_TRUE(ready);
                if (!ready) return;
                pbrt_light_preprocess(&light, bounds3f_make(vec3(0, 0, -radius), vec3(0, 0, radius)));
                PbrtLightLeSample s = pbrt_light_sample_le(
                    &light, vec2(0.625f, 0.5f), vec2(0.5f, 0.5f), &swl, 0, nullptr, nullptr);
                EXPECT_TRUE(s.valid && s.pdf_pos > 0 && s.pdf_dir > 0);
                Vec3f p = ray_at(s.ray, radius);
                EXPECT_TRUE(p.x == 0 && p.y == 0 && p.z == 0);
                EXPECT_TRUE((s.L[0] > 0) == (lo <= 0 && hi >= 0));
                pbrt_light_destroy(&light);
            }
        }
    }
}

static void test_portal_emission_density(void) {
    f32 texel[] = {1, 1, 1};
    CImage image = {.width = 1, .height = 1, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = texel};
    Vec3f center = vec3(0, 0, 1), miss = v3_norm(vec3(2, 0, 1));
    Vec3f zero = vec3(0, 0, 0);
    for (i32 x = 0; x <= 8; x += 8) {
        Vec3f corners[] = {vec3(x - 1, -1, 1), vec3(x - 1, 1, 1),
                          vec3(x + 1, 1, 1), vec3(x + 1, -1, 1)};
        PbrtLight l;
        bool ready = pbrt_light_init_portal_infinite(&l, xf_identity(), &image,
                                                    pbrt_colorspace_get(PBRT_CS_SRGB), 1, corners);
        EXPECT_TRUE(ready);
        if (!ready) return;
        pbrt_light_preprocess(&l, (Bounds3f){vec3(-1, -1, -1), vec3(1, 1, 1)});
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(x, 0, 0), 0);

        /* SampleLi covers one quarter of the unit square. SampleLe uses all
           of it, even when translating the portal hides it from the origin. */
        Float pi2 = PBRT_PI * PBRT_PI;
        Float direct = 4 / pi2;
        EXPECT_TRUE(pbrt_light_pdf_li(&l, ctx, center, false) == direct);
        EXPECT_TRUE(pbrt_light_pdf_li(&l, ctx, miss, false) == 0);
        if (x) EXPECT_TRUE(pbrt_light_pdf_li(&l, pbrt_light_ctx_point(zero, 0), center, false) == 0);
        Float emitted = 0;
        pbrt_light_pdf_le_inf(&l, ray_make(zero, v3_neg(miss), 0, -1), nullptr, &emitted);
        EXPECT_TRUE(emitted > 0);
        EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, zero, center) == 1 / pi2);
        EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, zero, miss) == emitted);
        EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, ctx.p, miss) == emitted);
        pbrt_light_destroy(&l);
    }
}

static void test_portal_image_infinite_light(void) {
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.38));
    CImage eq_img = make_synth_image(32, 32, synth_env_img);

    /* Tilted rectangular portal in render space */
    Transform rot = xf_rotate(PBRT_F(22.0), vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)));
    Vec3f portal[4] = {
        xf_point(&rot, vec3(-PBRT_F(1.2), -PBRT_F(0.8), PBRT_F(2.0))),
        xf_point(&rot, vec3( PBRT_F(1.2), -PBRT_F(0.8), PBRT_F(2.0))),
        xf_point(&rot, vec3( PBRT_F(1.2),  PBRT_F(0.8), PBRT_F(2.0))),
        xf_point(&rot, vec3(-PBRT_F(1.2),  PBRT_F(0.8), PBRT_F(2.0))),
    };

    PbrtLight l;
    EXPECT_TRUE(pbrt_light_init_portal_infinite(&l, xf_identity(), &eq_img, srgb, PBRT_F(1.0), portal));
    c_image_free(&eq_img);
    pbrt_light_preprocess(&l, (Bounds3f){ vec3(-5, -5, -5), vec3(5, 5, 5) });

    /* Portal frame z = Cross(p03, p01) = -z in rotated space, so front side (room interior)
     * is at z = +4.0 looking in -z through the portal at z = +2.0! */
    Vec3f p_in = xf_point(&rot, vec3(PBRT_F(0.15), -PBRT_F(0.1), PBRT_F(4.0)));
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(p_in, PBRT_F(0.0));

    /* Back side of portal (z = 0) cannot see through the portal */
    PbrtLightSampleCtx ctx_back = pbrt_light_ctx_point(xf_point(&rot, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0))), PBRT_F(0.0));
    EXPECT_TRUE(!pbrt_light_sample_li(&l, ctx_back, vec2(PBRT_F(0.5), PBRT_F(0.5)), &swl, true, nullptr, nullptr).valid);

    /* Le MUST be strictly ZERO for directions outside the portal & away from portal */
    Vec3f dir_away = v3_norm(xf_vec(&rot, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))));
    EXPECT_TRUE(spec_is_zero(pbrt_light_le(&l, (Ray){ p_in, dir_away, PBRT_F(0.0), -1 }, &swl)));
    Vec3f dir_miss = v3_norm(xf_vec(&rot, vec3(PBRT_F(5.0), PBRT_F(0.0), -PBRT_F(2.0))));
    EXPECT_TRUE(spec_is_zero(pbrt_light_le(&l, (Ray){ p_in, dir_miss, PBRT_F(0.0), -1 }, &swl)));
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, dir_miss, true), PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, dir_away, true), PBRT_F(0.0), PBRT_F(1e-6));

    /* A light subpath chooses an emission direction from the whole map. */
    Vec3f center = v3_neg(dir_away);
    Float inside = pbrt_light_pdf_li(&l, ctx, center, false);
    Float outside = pbrt_light_infinite_origin_pdf(&l, p_in, dir_miss);
    EXPECT_TRUE(inside > 0 && outside > 0);
    EXPECT_TRUE(pbrt_light_pdf_li(&l, ctx, dir_miss, false) == 0);
    EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, p_in, dir_away) == 0);
    Float full_in, full_out;
    pbrt_light_pdf_le_inf(&l, ray_make(p_in, v3_neg(center), 0, -1), nullptr, &full_in);
    pbrt_light_pdf_le_inf(&l, ray_make(p_in, v3_neg(dir_miss), 0, -1), nullptr, &full_out);
    EXPECT_TRUE(full_in > 0 && full_in < inside && full_out > 0);
    EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, p_in, center) == full_in);
    EXPECT_TRUE(pbrt_light_infinite_origin_pdf(&l, ctx_back.p, center) == full_in);
    EXPECT_TRUE(outside == full_out);

    /* Exact analytical solid angle of portal from p_in */
    Float expected_omega = pbrt_spherical_quad_area(
        v3_norm(v3_sub(portal[0], p_in)),
        v3_norm(v3_sub(portal[1], p_in)),
        v3_norm(v3_sub(portal[2], p_in)),
        v3_norm(v3_sub(portal[3], p_in)));
    EXPECT_TRUE(expected_omega > PBRT_F(0.3) && expected_omega < PBRT_F(2.0));

    /* SampleLi / PDF_Li exact consistency + Monte Carlo solid angle & radiance integral */
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0xA11CEULL, 1ULL);
    f64 sum_inv_pdf = 0.0;
    f64 sum_L_over_pdf = 0.0;
    i32 n_portal_edge = 0;
    constexpr i32 N = 8192;
    for (i32 i = 0; i < N; ++i) {
        Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));

        Float pdf_check = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
        if (cf_fabs(pdf_check - ls.pdf) > PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4))
            ++n_portal_edge;

        SampledSpectrum le_check = pbrt_light_le(&l, (Ray){ p_in, ls.wi, PBRT_F(0.0), -1 }, &swl);
        if (cf_fabs(le_check[0] - ls.L[0]) > PBRT_F(2e-3) * ls.L[0] + PBRT_F(1e-4))
            ++n_portal_edge;

        sum_inv_pdf += 1.0 / (f64)ls.pdf;
        sum_L_over_pdf += (f64)(ls.L[0] / ls.pdf);
    }
    EXPECT_TRUE(n_portal_edge == 0);
    EXPECT_NEAR_F64(sum_inv_pdf / (f64)N, (f64)expected_omega, 0.025 * (f64)expected_omega);

    /* Cross-check irradiance integral with uniform sphere rejection sampling */
    f64 ref_L_int = 0.0;
    constexpr i32 M = 65536;
    for (i32 i = 0; i < M; ++i) {
        Vec3f w = pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
        SampledSpectrum le = pbrt_light_le(&l, (Ray){ p_in, w, PBRT_F(0.0), -1 }, &swl);
        ref_L_int += (f64)le[0] * (4.0 * (f64)PBRT_PI);
    }
    ref_L_int /= (f64)M;
    EXPECT_NEAR_F64(sum_L_over_pdf / (f64)N, ref_L_int, 0.04 * ref_L_int + 1e-3);

    /* SampleLe / PDF_Le_inf consistency */
    for (i32 i = 0; i < 512; ++i) {
        Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, u2, &swl, PBRT_F(0.0), nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos > PBRT_F(0.0) && le.pdf_dir > PBRT_F(0.0));
        Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
        pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
        EXPECT_NEAR_F32(ppos, le.pdf_pos, PBRT_F(1e-4));
        EXPECT_NEAR_F32(pdir, le.pdf_dir, PBRT_F(2e-3) * le.pdf_dir + PBRT_F(1e-4));
    }

    pbrt_light_destroy(&l);
}

/* ============================================================================
 * 11. DiffuseAreaLight (Triangle, BLP, Textured BLP, Sphere, Disk, Cylinder, Alpha)
 * ============================================================================ */

static Float checker_alpha_cb(void *ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index) {
    (void)ctx; (void)face_index;
    if (alpha_tex_id != 42) return PBRT_F(1.0);
    return (uv.x >= PBRT_F(0.5)) ? PBRT_F(1.0) : PBRT_F(0.0);
}

static void verify_area_light_le(const PbrtLight *l, const SampledWavelengths *swl, u64 seed) {
    SampledSpectrum phi = pbrt_light_phi(l, swl);
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, seed, 1ULL);
    f64 sum_phi = 0.0;
    constexpr i32 N = 4096;
    for (i32 i = 0; i < N; ++i) {
        Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        PbrtLightLeSample le = pbrt_light_sample_le(l, u1, u2, swl, PBRT_F(0.0), nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos > PBRT_F(0.0) && le.pdf_dir > PBRT_F(0.0));
        Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
        pbrt_light_pdf_le_pos(l, le.p_light, le.n_light, le.uv_light, le.ray.d, &ppos, &pdir);
        EXPECT_NEAR_F32(ppos, le.pdf_pos, PBRT_F(1e-3) * le.pdf_pos + PBRT_F(1e-5));
        EXPECT_NEAR_F32(pdir, le.pdf_dir, PBRT_F(1e-3) * le.pdf_dir + PBRT_F(1e-5));
        Float cos_n = v3_abs_dot(le.n_light, le.ray.d);
        sum_phi += (f64)(le.L[0] * cos_n / (le.pdf_pos * le.pdf_dir));
    }
    EXPECT_NEAR_F64(sum_phi / (f64)N, (f64)phi[0], 0.03 * (f64)phi[0] + 1e-3);
}

/* First medium vertex in fog_tri_single. v4 hashes the exact shadow ray. */
static void test_triangle_medium_vertex(void) {
    Vec3f v[] = {vec3(-2, PBRT_F(2.4), 4), vec3(1, PBRT_F(2.4), 4), vec3(1, PBRT_F(2.4), 6)};
    Vec3f p = vec3(-PBRT_F(.533063114), PBRT_F(.232054368), PBRT_F(1.30021596));
    Float pdf;
    Vec3f b = pbrt_sample_spherical_triangle(v, p, vec2(PBRT_F(.360257745), PBRT_F(.658791959)), &pdf);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(b.x == PBRT_F(0.579846144));
    EXPECT_TRUE(b.y == PBRT_F(0.20503065));
    EXPECT_TRUE(b.z == PBRT_F(0.215123191));
    EXPECT_TRUE(pdf == PBRT_F(10.0406332));

    /* Verify the rounded Point3fi endpoint before the shadow offset. */
    i32 indices[] = {0, 1, 2};
    PbrtTriangleMesh mesh = {.indices = indices, .p = v, .n_tris = 1};
    PbrtShapeSampleContext ctx = {.p = vec3(-PBRT_F(1.13824642), PBRT_F(.340398312), PBRT_F(2.84526849))};
    PbrtShapeSample ss = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, vec2(PBRT_F(.620486677), PBRT_F(.542191386)));
    EXPECT_TRUE(ss.valid && ss.p.x == -PBRT_F(0.224251211) && ss.p.y == PBRT_F(2.4000001) && ss.p.z == PBRT_F(4.66419458));
    EXPECT_TRUE(ss.p_err.y == PBRT_F(1.1920929e-6));

    /* A floor vertex in fog_area also warps u with the shading normal. */
    ctx.p = vec3(PBRT_F(.621968746), -PBRT_F(1.59999919), PBRT_F(3.87044764));
    ctx.ns = vec3(0, 1, 0);
    ss = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, vec2(PBRT_F(.684673131), PBRT_F(.934282303)));
    EXPECT_TRUE(ss.valid && ss.p.x == PBRT_F(0.0994434953) && ss.p.y == PBRT_F(2.4000001) && ss.p.z == PBRT_F(5.31996727));
    EXPECT_TRUE(ss.pdf == PBRT_F(5.83415937));

    /* Non-axis-aligned normal: exercise v4's compensated normal dot. */
    ctx.p = vec3(-PBRT_F(.219585404), -PBRT_F(.485771805), PBRT_F(5.14683676));
    ctx.ns = vec3(-PBRT_F(.89948076), PBRT_F(.392784745), -PBRT_F(.191453934));
    ss = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, vec2(PBRT_F(.561192632), PBRT_F(.788225651)));
    EXPECT_TRUE(ss.valid && ss.p.x == -PBRT_F(0.736964107) && ss.p.z == PBRT_F(4.7080307));
    EXPECT_TRUE(ss.pdf == PBRT_F(6.17742157));
#else
    EXPECT_NEAR_F32(b.x, 0.579846144, 1e-5);
    EXPECT_NEAR_F32(b.y, 0.20503065, 1e-5);
    EXPECT_NEAR_F32(b.z, 0.215123191, 1e-5);
    EXPECT_NEAR_F32(pdf, 10.0406332, 1e-4);
    i32 indices[] = {0, 1, 2};
    PbrtTriangleMesh mesh = {.indices = indices, .p = v, .n_tris = 1};
    PbrtShapeSampleContext ctx = {.p = vec3(-1.13824642, .340398312, 2.84526849)};
    PbrtShapeSample ss = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, vec2(.620486677, .542191386));
    EXPECT_TRUE(ss.valid && c_fabs(ss.p.x + 0.224251211) < 1e-5 && c_fabs(ss.p.y - 2.4) < 1e-6 && c_fabs(ss.p.z - 4.66419458) < 1e-5);
    EXPECT_TRUE(ss.p_err.y > 0.0 && ss.p_err.y < 1e-12);
    ctx.p = vec3(.621968746, -1.59999919, 3.87044764);
    ctx.ns = vec3(0, 1, 0);
    ss = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, vec2(.684673131, .934282303));
    EXPECT_TRUE(ss.valid && c_fabs(ss.p.x - 0.0994434953) < 1e-5 && c_fabs(ss.p.z - 5.31996727) < 1e-5);
    EXPECT_NEAR_F32(ss.pdf, 5.83415937, 1e-4);
    ctx.p = vec3(-.219585404, -.485771805, 5.14683676);
    ctx.ns = vec3(-.89948076, .392784745, -.191453934);
    ss = pbrt_triangle_sample_from_ctx(&mesh, 0, &ctx, vec2(.561192632, .788225651));
    EXPECT_TRUE(ss.valid && c_fabs(ss.p.x + 0.73696363) < 1e-5 && c_fabs(ss.p.z - 4.70803118) < 1e-5);
    EXPECT_NEAR_F32(ss.pdf, 6.1774168, 1e-4);
#endif
}

// v4 SampleLi/PDF_Li. The rectangle samples solid angle directly, while the
// warped patch normal and endpoint error come through an area interaction.
static void test_curved_area_light_rounding(void) {
    // v4 SampleLe and SampleLi on a rotated, translated emitter.
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.29));
    Transform t = xf_compose(xf_translate(vec3(0.375, PBRT_F(1.4), -3.25)), xf_rotate_y(23));
    Vec2f u = vec2(39.5 / 64, 6.5 / 64);
    PbrtLightShape shapes[] = {
        pbrt_lshape_sphere(t, PBRT_F(0.7), -PBRT_F(0.7), PBRT_F(0.7), 360, false),
        pbrt_lshape_cylinder(t, PBRT_F(0.7), -2, 2, 300, false),
    };
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float unit = 0x1p-50, v = 0x1.5269312fca13cp-1;
#else
    const Float unit = 0x1p-21f, v = 0x1.52692ap-1f;
#endif
    for (i32 i = 0; i < 2; ++i) {
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, t, shapes[i], pbrt_spec_param_const(1),
                                     nullptr, false, nullptr, 1, true, -1, false, -1);
        PbrtLightLeSample le = pbrt_light_sample_le(&l, u, vec2(0.25, 0.5), &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid);
        EXPECT_TRUE(le.p_light_err.x == unit && le.p_light_err.z == 2 * unit);
        EXPECT_TRUE(le.p_light_err.y == (i ? unit : 1.25 * unit));
        if (i == 0) {
            PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0.25, 0.5, 0.75), 0);
            PbrtLightLiSample li = pbrt_light_sample_li(&l, ctx, u, &swl, false, nullptr, nullptr);
            EXPECT_TRUE(li.valid && li.uv_light.y == v);
            EXPECT_TRUE(li.p_light_err.x == unit / 32 && li.p_light_err.y == 1.25 * unit);
            EXPECT_TRUE(li.p_light_err.z == 2 * unit);
        }
        pbrt_light_destroy(&l);
    }

    // An offset context must not reapply the old interval when testing
    // which side of a curved light the surface point is on.
    Vec3f n = vec3(0, 0, 1);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(n, vec3(unit, unit, unit), n, n, 0);
    pbrt_light_ctx_offset(&ctx, n);
    EXPECT_TRUE(ctx.p.z > 1 && v3_len_sq(ctx.p_err) == 0);
    EXPECT_TRUE(ctx.n.z == 1 && ctx.ns.z == 1);
}

static void test_patch_light_rounding(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.29));
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float pdf[] = { 0x1.051a470f191a0p+2, 0x1.86e84529dffbfp+2, 0x1.dad2064bd8cfep+2 };
    const Float nx[] = { 0, 0x1.38255b9fe8b4p-11, 0x1.0eb03cc4450dp-2 };
    const Float err_y[] = { 0, 0x1.cp-47, 0x1.cp-47 };
#else
    const Float pdf[] = { 0x1.051a7ap+2f, 0x1.86e846p+2f, 0x1.dad1fcp+2f };
    const Float nx[] = { 0, 0x1.382aa0p-11f, 0x1.0eb044p-2f };
    const Float err_y[] = { 0, 0x1.bp-18f, 0x1.cp-18f };
#endif
    const Vec3f p[] = { vec3(-3.625, 0, -2), vec3(-4, 0, -4), vec3(-3.875, 0, -0.625) };
    const Vec2f u[] = { vec2(219.5, 194.5), vec2(0.5, 0.5), vec2(73.5, 236.5) };
    for (int i = 0; i < 3; ++i) {
        PbrtLightShape shape = pbrt_lshape_blp(
            vec3(-2, 4, -1), vec3(1, 4, -1), vec3(-2, 4, 1),
            vec3(1, i ? PBRT_F(4.9) : 4, 1), nullptr, nullptr, 0, false);
        PbrtLight light;
        pbrt_light_init_diffuse_area(&light, xf_identity(), shape, pbrt_spec_param_const(1),
                                     nullptr, false, nullptr, 1, true, -1, false, -1);
        Vec3f n = v3_norm(vec3(i == 2 ? 0 : -1, 2, -1));
        PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(p[i], vec3(0, 0, 0), n, n, 0);
        PbrtLightLiSample s = pbrt_light_sample_li(&light, ctx, vec2(u[i].x / 257, u[i].y / 257),
                                                   &swl, false, nullptr, nullptr);
        EXPECT_TRUE(s.valid);
        EXPECT_TRUE(pbrt_light_pdf_li(&light, ctx, s.wi, false) == pdf[i]);
        EXPECT_TRUE(s.n_light.x == nx[i]);
        EXPECT_TRUE(s.p_light_err.y == err_y[i]);
        pbrt_light_destroy(&light);
    }
}

static void test_bilinear_emission_channels(void) {
    u8 pixels[] = {85, 85, 85, 255, 85, 85, 85, 0};
    CImage img = { .width = 2, .height = 1, .n_channels = 4, .fmt = CIMG_FMT_U8,
                   .has_alpha = true, .alpha_linear = true, .u8_encoding = CIMG_ENC_LINEAR,
                   .pixels_u8 = pixels };
    for (int i = 0; i < 2; ++i) {
        img.texture_only_alpha = i != 0;
        PiecewiseConstant2D *d = pbrt_blp_emission_distribution(&img);
        EXPECT_TRUE(d != nullptr);
        if (!d) return;
        EXPECT_NEAR_F32(pbrt_pc2d_pdf(d, vec2(.25f, .5f)), i ? 1 : 4.f / 3, 1e-6f);
        EXPECT_NEAR_F32(pbrt_pc2d_pdf(d, vec2(.75f, .5f)), i ? 1 : 2.f / 3, 1e-6f);
        pbrt_pc2d_destroy(d);
        sys_free(d);
    }
    img.width = img.height = INT32_MAX;
    EXPECT_TRUE(pbrt_blp_emission_distribution(&img) == nullptr);
}

static void test_area_emission_pdf(void) {
    PbrtLightShape shape = pbrt_lshape_triangle(vec3(0, 0, 0), vec3(2, 0, 0), vec3(0, 2, 0),
                                                nullptr, nullptr, 0, false);
    Vec3f n = vec3(0, 0, 1);
    Vec3f dirs[] = { n, vec3(1, 0, 0), v3_neg(n) };
    const Float half = PBRT_INV_PI * PBRT_F(0.5);
    const Float expected[][3] = { { PBRT_INV_PI, 0, 0 }, { half, 0, half } };
    for (int two_sided = 0; two_sided < 2; ++two_sided) {
        PbrtLight light;
        pbrt_light_init_diffuse_area(&light, xf_identity(), shape, pbrt_spec_param_const(1),
                                     nullptr, false, nullptr, 1, two_sided, -1, false, -1);
        for (int i = 0; i < 3; ++i) {
            Float pos, dir;
            pbrt_light_pdf_le_pos(&light, vec3(0.5, 0.5, 0), n, vec2(0.25, 0.25), dirs[i], &pos, &dir);
            EXPECT_TRUE(pos == PBRT_F(0.5));
            EXPECT_TRUE(dir == expected[two_sided][i]);
        }
        pbrt_light_destroy(&light);
    }
}

static void test_diffuse_area_lights(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.29));
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0xD1FFULL, 1ULL);

    /* A. Triangle Area Light (Spherical Triangle + Shading-Normal Cosine Warp + Alpha Callback) */
    {
        Vec2f uvs[3] = { vec2(0, 0), vec2(1, 0), vec2(0, 1) };
        PbrtLightShape tri = pbrt_lshape_triangle(
            vec3(-PBRT_F(1.0), -PBRT_F(0.5), PBRT_F(2.0)),
            vec3( PBRT_F(1.2), -PBRT_F(0.3), PBRT_F(2.2)),
            vec3( PBRT_F(0.1),  PBRT_F(1.3), PBRT_F(1.8)),
            uvs, nullptr, 0, false);
        /* Reverse orientation so normal faces -z (towards origin) */
        tri.reverse_orientation = true;
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_identity(), tri, pbrt_spec_param_const(PBRT_F(2.0)),
                                     nullptr, false, nullptr, PBRT_F(1.0), false, -1, false, -1);

        Vec3f p_ref = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
        Float ref_omega = pbrt_spherical_triangle_area(
            v3_norm(v3_sub(tri.tri.p0, p_ref)),
            v3_norm(v3_sub(tri.tri.p1, p_ref)),
            v3_norm(v3_sub(tri.tri.p2, p_ref)));

        /* 1) Medium context (ns == 0): exact spherical triangle solid angle */
        PbrtLightSampleCtx ctx_med = pbrt_light_ctx_point(p_ref, PBRT_F(0.0));
        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_med, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx_med, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4));
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)ref_omega, 0.02 * (f64)ref_omega);

        /* 2) Surface context (ns != 0): cosine-warped spherical triangle sampling */
        PbrtLightSampleCtx ctx_surf = pbrt_light_ctx_surface(
            p_ref, vec3(0, 0, 0), vec3(0, 0, 1), v3_norm(vec3(PBRT_F(0.3), PBRT_F(0.2), PBRT_F(1.0))), PBRT_F(0.0));
        f64 sum_inv_s = 0.0;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_surf, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx_surf, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(3e-3) * ls.pdf + PBRT_F(1e-4));
            sum_inv_s += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv_s / (f64)N, (f64)ref_omega, 0.03 * (f64)ref_omega);

        /* 3) SampleLe / PDF_Le consistency */
        verify_area_light_le(&l, &swl, 0xD101ULL);

        /* 4) Alpha callback test */
        l.alpha_tex_id = 42;
        SampledSpectrum la0 = pbrt_light_l_area(&l, vec3(0, 0, 2), vec3(0, 0, -1),
                                                vec2(PBRT_F(0.25), PBRT_F(0.2)), vec3(0, 0, -1),
                                                &swl, checker_alpha_cb, nullptr);
        SampledSpectrum la1 = pbrt_light_l_area(&l, vec3(0, 0, 2), vec3(0, 0, -1),
                                                vec2(PBRT_F(0.75), PBRT_F(0.2)), vec3(0, 0, -1),
                                                &swl, checker_alpha_cb, nullptr);
        EXPECT_TRUE(spec_is_zero(la0));
        EXPECT_NEAR_F32(la1[0], PBRT_F(2.0), PBRT_F(1e-5));
        /* Back-face of one-sided light returns 0 */
        SampledSpectrum l_back = pbrt_light_l_area(&l, vec3(0, 0, 2), vec3(0, 0, -1),
                                                   vec2(PBRT_F(0.75), PBRT_F(0.2)), vec3(0, 0, 1),
                                                   &swl, checker_alpha_cb, nullptr);
        EXPECT_TRUE(spec_is_zero(l_back));

        pbrt_light_destroy(&l);
    }

    /* B. Rectangle with constant, textured, and explicitly importance-sampled emission. */
    for (i32 textured = 0; textured < 3; ++textured) {
        PbrtLightShape blp = pbrt_lshape_blp(
            vec3(-PBRT_F(1.0), -PBRT_F(0.5), PBRT_F(2.5)),
            vec3( PBRT_F(1.0), -PBRT_F(0.5), PBRT_F(2.5)),
            vec3(-PBRT_F(1.0),  PBRT_F(0.5), PBRT_F(2.5)),
            vec3( PBRT_F(1.0),  PBRT_F(0.5), PBRT_F(2.5)),
            nullptr, nullptr, 0, true);
        EXPECT_TRUE(blp.blp.is_rectangle);
        EXPECT_NEAR_F32(blp.area, PBRT_F(2.0), PBRT_F(1e-5));

        CImage tex = {};
        if (textured)
            tex = make_synth_image(16, 16, synth_quadrant_img);
        PiecewiseConstant2D *dist = textured == 2 ? pbrt_blp_emission_distribution(&tex) : nullptr;
        if (textured == 2) EXPECT_TRUE(dist != nullptr);
        blp.blp.emission_distrib = dist;

        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_identity(), blp, pbrt_spec_param_const(PBRT_F(3.0)),
                                     textured ? &tex : nullptr, textured != 0,
                                     textured ? srgb : nullptr, PBRT_F(1.0), true, -1, false, -1);

        Vec3f p_ref = vec3(PBRT_F(0.2), -PBRT_F(0.1), PBRT_F(0.0));
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(p_ref, PBRT_F(0.0));
        Float ref_omega = pbrt_spherical_quad_area(
            v3_norm(v3_sub(blp.blp.p00, p_ref)),
            v3_norm(v3_sub(blp.blp.p10, p_ref)),
            v3_norm(v3_sub(blp.blp.p11, p_ref)),
            v3_norm(v3_sub(blp.blp.p01, p_ref)));

        f64 sum_inv = 0.0;
        constexpr i32 side = 64;
        constexpr i32 N = side * side;
        for (i32 i = 0; i < N; ++i) {
            /* C does not specify argument evaluation order. Draw x first on every target. */
            Float x = pbrt_rng_f32(&rng);
            Float y = pbrt_rng_f32(&rng);
            if (dist) {
                /* Rare samples from dim quadrants have large reciprocal PDFs.
                   Jitter one draw per cell of the uniform input square. */
                x = cf_min(((Float)(i % side) + x) / (Float)side, PBRT_ONE_MINUS_EPS);
                y = cf_min(((Float)(i / side) + y) / (Float)side, PBRT_ONE_MINUS_EPS);
            }
            Vec2f u = vec2(x, y);
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4));
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)ref_omega, 0.03 * (f64)ref_omega);

        verify_area_light_le(&l, &swl, 0xD200ULL + (u64)textured);
        pbrt_light_destroy(&l);
        if (dist) {
            pbrt_pc2d_destroy(dist);
            sys_free(dist);
        }
    }

    /* A quarter turn maps u.y = 1/2 to phi = pi/4 on both emitters.
       The sphere has z = 3/8 and the annulus has squared radius 23/32. */
    {
        Transform t = xf_translate(vec3(0, 0, 4));
        PbrtLightShape cut[2] = {
            pbrt_lshape_sphere(t, 1, 0, 1, 90, false),
            pbrt_lshape_disk(t, 0, 1, PBRT_F(0.5), 90, false),
        };
        for (i32 i = 0; i < 2; ++i) {
            PbrtLight l;
            pbrt_light_init_diffuse_area(&l, t, cut[i], pbrt_spec_param_const(1),
                                         nullptr, false, nullptr, 1, true, -1, false, -1);
            PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(PBRT_F(0.625), PBRT_F(0.5)), vec2(PBRT_F(0.25), PBRT_F(0.5)),
                                                        &swl, 0, nullptr, nullptr);
            EXPECT_TRUE(le.valid);
            Float xy = i ? PBRT_F(0.5994789404140899) : PBRT_F(0.6555055301063447);
            EXPECT_NEAR_F32(le.p_light.x, xy, PBRT_F(2e-6));
            EXPECT_NEAR_F32(le.p_light.y, xy, PBRT_F(2e-6));
            EXPECT_NEAR_F32(le.p_light.z, i ? 4 : PBRT_F(4.375), PBRT_F(2e-6));
            EXPECT_NEAR_F32(le.uv_light.x, PBRT_F(0.5), PBRT_F(2e-6));
            EXPECT_NEAR_F32(le.uv_light.y, i ? PBRT_F(0.304417504218683) : PBRT_F(0.244714587078246), PBRT_F(2e-6));
            EXPECT_NEAR_F32(le.pdf_pos, i ? PBRT_F(1.6976527) : PBRT_F(0.63661975), PBRT_F(2e-6));
            pbrt_light_destroy(&l);
        }
    }

    /* C. Sphere Area Light (External Cone Sampling + Internal Sampling) */
    {
        PbrtLightShape sph = pbrt_lshape_sphere(xf_translate(vec3(0, 0, PBRT_F(4.0))),
                                                PBRT_F(1.0), -PBRT_F(1.0), PBRT_F(1.0), PBRT_F(360.0), false);
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_translate(vec3(0, 0, PBRT_F(4.0))), sph,
                                     pbrt_spec_param_const(PBRT_F(1.5)), nullptr, false,
                                     nullptr, PBRT_F(1.0), true, -1, false, -1);

        /* Outside sphere at origin (dist=4, r=1 => sin_theta_max = 0.25) */
        PbrtLightSampleCtx ctx_out = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
        Float cos_tmax = cf_sqrt(PBRT_F(1.0) - PBRT_F(1.0) / PBRT_F(16.0));
        Float expected_omega = PBRT_F(2.0) * PBRT_PI * (PBRT_F(1.0) - cos_tmax);
        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_out, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx_out, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4));
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)expected_omega, 0.02 * (f64)expected_omega);

        /* Inside sphere at (0, 0, 4.1): solid angle == 4*pi */
        PbrtLightSampleCtx ctx_in = pbrt_light_ctx_point(vec3(0, 0, PBRT_F(4.1)), PBRT_F(0.0));
        f64 sum_in = 0.0;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_in, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx_in, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4));
            sum_in += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_in / (f64)N, 4.0 * (f64)PBRT_PI, 0.03 * 4.0 * (f64)PBRT_PI);

        verify_area_light_le(&l, &swl, 0xD301ULL);
        pbrt_light_destroy(&l);
    }

    /* D. Disk Area Light */
    {
        PbrtLightShape disk = pbrt_lshape_disk(xf_translate(vec3(0, 0, PBRT_F(3.0))),
                                               PBRT_F(0.0), PBRT_F(1.5), PBRT_F(0.0), PBRT_F(360.0), true);
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_translate(vec3(0, 0, PBRT_F(3.0))), disk,
                                     pbrt_spec_param_const(PBRT_F(2.0)), nullptr, false,
                                     nullptr, PBRT_F(1.0), false, -1, false, -1);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
        /* Solid angle of disk of radius 1.5 at z=3 from origin: 2*pi*(1 - 3/sqrt(9+2.25)) */
        Float expected_omega = PBRT_F(2.0) * PBRT_PI * (PBRT_F(1.0) - PBRT_F(3.0) / cf_sqrt(PBRT_F(11.25)));
        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4));
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)expected_omega, 0.025 * (f64)expected_omega);

        verify_area_light_le(&l, &swl, 0xD401ULL);
        pbrt_light_destroy(&l);
    }

    /* E. Cylinder Area Light */
    {
        PbrtLightShape cyl = pbrt_lshape_cylinder(xf_translate(vec3(0, 0, PBRT_F(5.0))),
                                                  PBRT_F(0.8), -PBRT_F(1.0), PBRT_F(1.0), PBRT_F(360.0), false);
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_translate(vec3(0, 0, PBRT_F(5.0))), cyl,
                                     pbrt_spec_param_const(PBRT_F(1.0)), nullptr, false,
                                     nullptr, PBRT_F(1.0), true, -1, false, -1);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(PBRT_F(3.0), PBRT_F(0.0), PBRT_F(5.0)), PBRT_F(0.0));
        i32 n_front = 0;
        for (i32 i = 0; i < 512; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > PBRT_F(0.0));
            Float pdf_c = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
            /* Closest-hit ray intersection matches SampleLi exactly on visible front half;
             * back half is self-occluded so nearest-hit PDF has smaller d^2 */
            Float cos_cyl = v3_dot(ls.n_light, v3_neg(ls.wi));
            if (cos_cyl > PBRT_F(0.05)) {
                ++n_front;
                EXPECT_NEAR_F32(pdf_c, ls.pdf, PBRT_F(2e-3) * ls.pdf + PBRT_F(1e-4));
            } else if (cos_cyl < -PBRT_F(0.05)) {
                EXPECT_TRUE(pdf_c > PBRT_F(0.0) && pdf_c <= ls.pdf * PBRT_F(1.01));
            }
        }
        EXPECT_TRUE(n_front > 100);

        verify_area_light_le(&l, &swl, 0xD501ULL);
        pbrt_light_destroy(&l);
    }
}

/* ============================================================================
 * 12. Light Samplers: Uniform, Power (AliasTable), and Exact LightBVH
 * ============================================================================ */

/* Reference BVHLightSampler: (x, y, power), one u in the leaf's interval,
 * and the PMF from the corresponding traversal. Check both directions. */
typedef struct TreeLightProbe {
    Float x, y, power, u, pmf;
} TreeLightProbe;

static void check_light_tree(const TreeLightProbe *data, i32 n, Vec3f p) {
    PbrtLight lights[6];
    PbrtLightSampler ls;
    PbrtSpecParam white = pbrt_spec_param_rgb_illuminant(pbrt_colorspace_get(PBRT_CS_SRGB), vec3(1,1,1));
    for (i32 i = 0; i < n; ++i)
        pbrt_light_init_point(&lights[i], xf_translate(vec3(data[i].x, data[i].y, 0)),
                              white, data[i].power, -1);
    pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, n);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(p, 0);
    for (i32 i = 0; i < n; ++i) {
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_NEAR_F32(pbrt_light_sampler_pmf(&ls, ctx, i), data[i].pmf, PBRT_F(1e-6));
        i32 id = -1;
        Float pmf = 0;
        EXPECT_TRUE(pbrt_light_sampler_sample(&ls, ctx, data[i].u, &id, &pmf));
        EXPECT_EQ_I64(id, i);
        EXPECT_NEAR_F32(pmf, data[i].pmf, PBRT_F(1e-6));
#else
        EXPECT_NEAR_F32(pbrt_light_sampler_pmf(&ls, ctx, i), data[i].pmf, 1e-4);
        i32 id = -1;
        Float pmf = 0;
        EXPECT_TRUE(pbrt_light_sampler_sample(&ls, ctx, data[i].u, &id, &pmf));
        EXPECT_EQ_I64(id, i);
        EXPECT_NEAR_F32(pmf, data[i].pmf, 1e-4);
#endif
    }
    pbrt_light_sampler_destroy(&ls);
    for (i32 i = 0; i < n; ++i) pbrt_light_destroy(&lights[i]);
}

static void test_light_tree_intervals(void) {
    /* X bucket 0 costs less but is not a candidate. v4 splits on Y. */
    const TreeLightProbe split[] = {
        {-3,-5,  1, PBRT_F(.005), PBRT_F(.012178779)}, {-4,-4,100, PBRT_F(.50), PBRT_F(.979556978)},
        { 4,-6,  1, PBRT_F(.016), PBRT_F(.008264231)}
    };
    check_light_tree(split, 3, vec3(0, 0, 2));
    /* X and Y costs tie to within 1 ULP in the symmetric layout. The
     * asymmetric extent here distinguishes order without depending on FMA. */
    const TreeLightProbe partition[] = {
        { 1,-6,   1, PBRT_F(.00005), PBRT_F(.000137047)}, {-3, 4,1000, PBRT_F(.75),   PBRT_F(.463705391)},
        {-2, 2,   5, PBRT_F(.534),   PBRT_F(.005603064)}, {-3,-2,1000, PBRT_F(.25),   PBRT_F(.528775692)},
        { 0,-4,   2, PBRT_F(.0004),  PBRT_F(.000561893)}, { 6,-4,  10, PBRT_F(.0012), PBRT_F(.001216906)}
    };
    check_light_tree(partition, 6, vec3(0, 0, 2));

    /* Decode endpoints before averaging, even for translated point lights. */
    const TreeLightProbe translated[] = {
        {999997,     0, 1, PBRT_F(.50),  PBRT_F(.661213398)}, {PBRT_F(999997.125), 0, 1, PBRT_F(.9),    PBRT_F(.330606699)},
        {PBRT_F(999998.5),  0, 1, PBRT_F(.995), PBRT_F(.007166203)}, {1000001,     0, 1, PBRT_F(.9999), PBRT_F(.001013756)}
    };
    check_light_tree(translated, 4, vec3(999997, 0, PBRT_F(.125)));
}

static void test_deep_light_trails(void) {
    constexpr i32 N = 64;
    PbrtLight lights[N];
    /* Each of the first 30 SAH splits peels off a distant point. */
    Float x = PBRT_F(0x1p48);
    for (i32 i = 0; i < N; ++i) {
        pbrt_light_init_point(&lights[i], xf_translate(vec3(x, x, 0)),
                              pbrt_spec_param_const(PBRT_F(1.0) + i), 1, -1);
        x *= PBRT_F(0.125);
    }
    PbrtLightSampler ls;
    pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, N);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 1), 0);
    i32 deep = 0;
    for (i32 i = 0; i < 512; ++i) {
        i32 idx = -1;
        Float pmf = 0;
        bool ok = pbrt_light_sampler_sample(&ls, ctx, (i + PBRT_F(0.5)) / 512, &idx, &pmf);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        if (ls.light_bit_trails[idx] >> 32) ++deep;
        EXPECT_TRUE(pmf > 0);
        EXPECT_NEAR_F32(pmf, pbrt_light_sampler_pmf(&ls, ctx, idx), PBRT_F(1e-7));
    }
    EXPECT_TRUE(deep > 0);
    pbrt_light_sampler_destroy(&ls);
    for (i32 i = 0; i < N; ++i) pbrt_light_destroy(&lights[i]);
}

static void test_achromatic_spectrum(void) {
    PbrtMedium m;
    PbrtSpecParam zero = pbrt_spec_param_const(0);
    Float pairs[] = {500, 0, 501, 1, 502, 0};
    PbrtSpecParam sa = pbrt_spec_param_piecewise(pairs, 6, false);
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(!m.is_achromatic);
    SampledWavelengths swl = { .lambda = {500, 501, 502, 503} };
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(0, 0, 0), &swl);
    EXPECT_NEAR_F32(mp.sigma_a[1], 1, 0);
    /* The continuous input is triangular, but both tracking and collisions
     * read the rounded 1 nm table. A half-integer tie rounds upwards. */
    swl = (SampledWavelengths){ .lambda = {PBRT_F(500.25), PBRT_F(500.5), PBRT_F(501.25), PBRT_F(501.5)} };
    EXPECT_NEAR_F32(pbrt_spec_param_sample(&sa, &swl)[0], PBRT_F(0.25), 0);
    mp = pbrt_medium_sample_point(&m, vec3(0, 0, 0), &swl);
    Ray ray = { vec3(0, 0, 0), vec3(1, 0, 0), 0, -1 };
    PbrtRayMajIter it;
    PbrtRayMajSeg seg;
    pbrt_medium_sample_ray(&m, ray, 1, &swl, &it);
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg));
    for (int i = 0; i < 4; ++i) {
        EXPECT_NEAR_F32(mp.sigma_a[i], i == 1 || i == 2 ? PBRT_F(1.0) : PBRT_F(0.0), 0);
        EXPECT_NEAR_F32(seg.sigma_maj[i], mp.sigma_a[i], 0);
    }
    pbrt_medium_destroy(&m);
    pairs[3] = 0;
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(m.is_achromatic);
    pbrt_medium_destroy(&m);
    const Float band[] = {400, 1, 700, 1};
    sa = pbrt_spec_param_piecewise(band, 4, true);
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(!m.is_achromatic);
    swl = (SampledWavelengths){ .lambda = {399, 400, 700, 701} };
    mp = pbrt_medium_sample_point(&m, vec3(0, 0, 0), &swl);
    EXPECT_TRUE(mp.sigma_a[0] == 0 && mp.sigma_a[1] == 1);
    EXPECT_TRUE(mp.sigma_a[2] == 1 && mp.sigma_a[3] == 0);
    pbrt_medium_destroy(&m);
    Float dense[PBRT_N_CIE_SAMPLES];
    for (i32 i = 0; i < PBRT_N_CIE_SAMPLES; ++i) dense[i] = 1;
    sa = (PbrtSpecParam){ .kind = PBRT_SP_DENSE, .dense = dense };
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(m.is_achromatic);
    pbrt_medium_destroy(&m);
    dense[141] = PBRT_F(1.000001);
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(!m.is_achromatic);
    pbrt_medium_destroy(&m);
}

/* CPU v4's compact bounds use binary32 fractions even with double positions.
 * The oblique normal also separates compensated and ordinary dot products. */
static void test_light_tree_directional_pdf(void) {
    Vec3f positions[] = {vec3(0, 2, 0), vec3(1, 3, -2), vec3(-1, 3, -1)};
    PbrtLight lights[3];
    for (i32 i = 0; i < 3; ++i)
        pbrt_light_init_point(&lights[i], xf_translate(positions[i]), pbrt_spec_param_const(1), 1, -1);
    PbrtLightSampler ls;
    pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, 3);
    /* Preserve the supplied normal. Only the zero vector denotes a medium,
     * even when the squared length of a nonzero normal rounds to zero. */
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float tiny = 0x1p-600;
    const Float expected[] = {0x1.d544f161961aap-3, 0x1.7d0d6c99e4ae2p-3,
                              0x1.0fd742ec6081ap-1, 0x1.fffcf418083bep-1};
#else
    const Float tiny = 0x1p-80f;
    const Float expected[] = {0x1.d5459p-3f, 0x1.7d0dbap-3f, 0x1.0fd742p-1f, 0x1.480c8cp-1f};
#endif
    Vec3f normals[] = {v3_norm(vec3(3, -4, 12)), vec3(0.25, -0.75, 0.5), vec3(0, 0, 0), vec3(0, tiny, 0)};
    const i32 ids[] = {1, 1, 0, 2};
    for (i32 i = 0; i < 4; ++i) {
        PbrtLightSampleCtx ctx = {.p = vec3(-0.875, -0.75, 1.125), .n = normals[i], .ns = normals[i]};
        i32 index = -1;
        Float pdf = 0;
        EXPECT_TRUE(pbrt_light_sampler_sample(&ls, ctx, 0.5, &index, &pdf));
        EXPECT_TRUE(index == ids[i] && pdf == expected[i]);
        EXPECT_TRUE(pbrt_light_sampler_pmf(&ls, ctx, ids[i]) == expected[i]);
    }
    pbrt_light_sampler_destroy(&ls);
    for (i32 i = 0; i < 3; ++i) pbrt_light_destroy(&lights[i]);
}

/* With one bounded leaf and a zero-power neighbor, reverse probabilities
 * must agree with both a successful sample and a rejected root. */
static void test_light_tree_single_leaf(void) {
    Vec3f p = vec3(0, 1, 0), n = vec3(0, 0, 1);
    PbrtLight lights[2];
    pbrt_light_init_point(&lights[0], xf_translate(p), pbrt_spec_param_const(1), 1, -1);
    pbrt_light_init_point(&lights[1], xf_translate(p), pbrt_spec_param_const(1), 0, -1);
    PbrtLightSampler ls;
    pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, 2);
    PbrtLightSampleCtx ctx = {};
    i32 selected = -1;
    Float pdf = 0;
    EXPECT_TRUE(pbrt_light_sampler_sample(&ls, ctx, 0.5, &selected, &pdf));
    EXPECT_TRUE(selected == 0 && pdf == 1);
    EXPECT_TRUE(pbrt_light_sampler_pmf(&ls, ctx, 0) == pdf);
    EXPECT_TRUE(pbrt_light_sampler_pmf(&ls, ctx, 1) == 0);
    ctx = pbrt_light_ctx_surface(p, vec3(0, 0, 0), n, n, 0);
    EXPECT_TRUE(!pbrt_light_sampler_sample(&ls, ctx, 0.5, &selected, &pdf));
    EXPECT_TRUE(pbrt_light_sampler_pmf(&ls, ctx, 0) == 0);
    pbrt_light_sampler_destroy(&ls);
    for (i32 i = 0; i < 2; ++i) pbrt_light_destroy(&lights[i]);
}

/* Five distant lights and one bounded group expose single-reciprocal
 * rounding in FP32 and premature conversion to float in FP64. */
static void test_infinite_group_pmf(void) {
    PbrtLight lights[6];
    pbrt_light_init_point(lights, xf_identity(), pbrt_spec_param_const(1), 1, -1);
    for (i32 i = 1; i < 6; ++i)
        pbrt_light_init_distant(lights + i, xf_identity(), pbrt_spec_param_const(1), 1);
    const PbrtLightSamplerKind kinds[] = { PBRT_LSAMPLER_BVH, PBRT_LSAMPLER_EXHAUSTIVE };
    PbrtLightSampleCtx ctx = { .p = vec3(0, 0, 2) };
    for (i32 i = 0; i < 2; ++i) {
        PbrtLightSampler ls;
        pbrt_light_sampler_init(&ls, kinds[i], lights, 6);
        i32 selected = -1;
        Float pdf = 0;
        EXPECT_TRUE(pbrt_light_sampler_sample(&ls, ctx, PBRT_F(0.25), &selected, &pdf));
        EXPECT_TRUE(selected == 2 && pdf == (PBRT_F(5.0) / 6) / 5);
        EXPECT_TRUE(pbrt_light_sampler_pmf(&ls, ctx, selected) == pdf);
        pbrt_light_sampler_destroy(&ls);
    }
    for (i32 i = 0; i < 6; ++i) pbrt_light_destroy(lights + i);
}

static void test_light_samplers(void) {
    constexpr i32 N_LIGHTS = 22;
    PbrtLight lights[N_LIGHTS];
    i32 k = 0;

    /* 0: Bright nearby point light at (1, 1, 1) */
    pbrt_light_init_point(&lights[k++], xf_translate(vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0))),
                          pbrt_spec_param_const(PBRT_F(200.0)), PBRT_F(1.0), -1);
    /* 1: Far dim point light at (-25, -20, -30) */
    pbrt_light_init_point(&lights[k++], xf_translate(vec3(-PBRT_F(25.0), -PBRT_F(20.0), -PBRT_F(30.0))),
                          pbrt_spec_param_const(PBRT_F(0.2)), PBRT_F(1.0), -1);
    /* 2..5: Spread-out point lights */
    const Vec3f pt_pos[4] = {
        vec3(-8, 6, 3), vec3(12, -4, 7), vec3(4, 15, -9), vec3(-14, 2, 11)
    };
    const Float pt_pow[4] = { PBRT_F(5.0), PBRT_F(40.0), PBRT_F(15.0), PBRT_F(80.0) };
    for (i32 i = 0; i < 4; ++i)
        pbrt_light_init_point(&lights[k++], xf_translate(pt_pos[i]),
                              pbrt_spec_param_const(pt_pow[i]), PBRT_F(1.0), -1);

    /* 6..9: Spot lights aimed in different directions */
    pbrt_light_init_spot(&lights[k++], xf_translate(vec3(0, 10, 0)),
                         pbrt_spec_param_const(PBRT_F(30.0)), PBRT_F(1.0), PBRT_F(45.0), PBRT_F(25.0), -1);
    pbrt_light_init_spot(&lights[k++], xf_compose(xf_translate(vec3(5, 5, -5)), xf_rotate(PBRT_F(90.0), vec3(1, 0, 0))),
                         pbrt_spec_param_const(PBRT_F(60.0)), PBRT_F(1.0), PBRT_F(35.0), PBRT_F(20.0), -1);
    pbrt_light_init_spot(&lights[k++], xf_compose(xf_translate(vec3(-6, 3, 6)), xf_rotate(-PBRT_F(60.0), vec3(0, 1, 0))),
                         pbrt_spec_param_const(PBRT_F(12.0)), PBRT_F(1.0), PBRT_F(50.0), PBRT_F(30.0), -1);
    pbrt_light_init_spot(&lights[k++], xf_compose(xf_translate(vec3(2, -8, 2)), xf_rotate(PBRT_F(180.0), vec3(1, 0, 0))),
                         pbrt_spec_param_const(PBRT_F(25.0)), PBRT_F(1.0), PBRT_F(60.0), PBRT_F(40.0), -1);

    /* 10..13: One-sided and two-sided Triangle area lights */
    for (i32 i = 0; i < 4; ++i) {
        Vec3f o = vec3((Float)(i - 2) * PBRT_F(5.0), PBRT_F(4.0), (Float)(i % 2) * PBRT_F(6.0) - PBRT_F(3.0));
        PbrtLightShape tri = pbrt_lshape_triangle(
            v3_add(o, vec3(-1, 0, -1)),
            v3_add(o, vec3( 1, 0, -1)),
            v3_add(o, vec3( 0, 0,  1)),
            nullptr, nullptr, 0, (i & 1) != 0);
        pbrt_light_init_diffuse_area(&lights[k++], xf_identity(), tri,
                                     pbrt_spec_param_const(PBRT_F(10.0) * (Float)(i + 1)),
                                     nullptr, false, nullptr, PBRT_F(1.0), (i >= 2), -1, false, -1);
    }

    /* 14..15: BLP & Sphere area lights */
    PbrtLightShape blp = pbrt_lshape_blp(
        vec3(8, 2, -2), vec3(10, 2, -2), vec3(8, 4, -2), vec3(10, 4, -2),
        nullptr, nullptr, 0, false);
    pbrt_light_init_diffuse_area(&lights[k++], xf_identity(), blp,
                                 pbrt_spec_param_const(PBRT_F(18.0)), nullptr, false,
                                 nullptr, PBRT_F(1.0), true, -1, false, -1);

    PbrtLightShape sph = pbrt_lshape_sphere(xf_translate(vec3(-4, -3, 8)), PBRT_F(0.75), -PBRT_F(0.75), PBRT_F(0.75), PBRT_F(360.0), false);
    pbrt_light_init_diffuse_area(&lights[k++], xf_translate(vec3(-4, -3, 8)), sph,
                                 pbrt_spec_param_const(PBRT_F(22.0)), nullptr, false,
                                 nullptr, PBRT_F(1.0), true, -1, false, -1);

    /* 16..17: Disk area lights */
    PbrtLightShape d1 = pbrt_lshape_disk(xf_translate(vec3(0, 8, 5)), PBRT_F(0.0), PBRT_F(1.2), PBRT_F(0.0), PBRT_F(360.0), true);
    pbrt_light_init_diffuse_area(&lights[k++], xf_translate(vec3(0, 8, 5)), d1,
                                 pbrt_spec_param_const(PBRT_F(15.0)), nullptr, false,
                                 nullptr, PBRT_F(1.0), false, -1, false, -1);
    PbrtLightShape d2 = pbrt_lshape_disk(xf_translate(vec3(6, -5, -10)), PBRT_F(0.0), PBRT_F(0.8), PBRT_F(0.0), PBRT_F(360.0), false);
    pbrt_light_init_diffuse_area(&lights[k++], xf_translate(vec3(6, -5, -10)), d2,
                                 pbrt_spec_param_const(PBRT_F(3.0)), nullptr, false,
                                 nullptr, PBRT_F(1.0), false, -1, false, -1);

    /* 18: Zero-power bounded light (must have PMF == 0 in Power & BVH!) */
    pbrt_light_init_point(&lights[k++], xf_translate(vec3(2, 2, 2)),
                          pbrt_spec_param_const(PBRT_F(0.0)), PBRT_F(1.0), -1);

    /* 19..21: Infinite lights (Distant + UniformInfinite + ImageInfinite) */
    pbrt_light_init_distant(&lights[k++], xf_rotate(PBRT_F(40.0), vec3(1, 1, 0)),
                            pbrt_spec_param_const(PBRT_F(1.2)), PBRT_F(1.0));
    pbrt_light_init_uniform_infinite(&lights[k++], xf_identity(),
                                     pbrt_spec_param_const(PBRT_F(0.15)), PBRT_F(1.0));
    CImage env = make_synth_image(16, 16, synth_env_img);
    EXPECT_TRUE(pbrt_light_init_image_infinite(&lights[k++], xf_identity(), env, true,
                                               pbrt_colorspace_get(PBRT_CS_SRGB), PBRT_F(0.1)));

    EXPECT_EQ_I64(k, N_LIGHTS);

    Bounds3f scene_bounds = { vec3(-30, -25, -35), vec3(20, 20, 20) };
    for (i32 i = 0; i < N_LIGHTS; ++i)
        pbrt_light_preprocess(&lights[i], scene_bounds);

    /* v4 reservoir trace: a black bounded light in the middle must consume a draw. */
    PbrtLight points[3];
    for (i32 i = 0; i < 3; ++i)
        pbrt_light_init_point(&points[i], xf_translate(vec3(0, 0, 1)),
                              pbrt_spec_param_const(PBRT_F(1.0)), i == 1 ? PBRT_F(0.0) : (Float)(i + 1), -1);
    PbrtLightSampler ex;
    pbrt_light_sampler_init(&ex, PBRT_LSAMPLER_EXHAUSTIVE, points, 3);
    PbrtLightSampleCtx q = pbrt_light_ctx_surface(vec3(0,0,0), vec3(0,0,0), vec3(0,0,1), vec3(0,1,0), 0);
    u64 bits = 0;
    i32 count = 0;
    for (i32 i = 0; i < 65536; ++i) {
        i32 id = -1;
        Float pmf = 0;
        EXPECT_TRUE(pbrt_light_sampler_sample(&ex, q, ((Float)i + PBRT_F(0.5)) / PBRT_F(65536.0), &id, &pmf));
        EXPECT_TRUE(id == 0 || id == 2);
        EXPECT_NEAR_F32(pmf, id == 2 ? PBRT_F(0.75) : PBRT_F(0.25), PBRT_F(1e-6));
        if (id == 2) {
            count++;
            if (i < 64) bits |= 1ull << i;
        }
    }
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ_I64(count, 49230);
    EXPECT_TRUE(bits == 13308136413463576059ull);
#else
    (void)bits;
    EXPECT_TRUE(count > 48000 && count < 50500);
#endif
    pbrt_light_sampler_destroy(&ex);
    pbrt_light_sampler_init(&ex, PBRT_LSAMPLER_EXHAUSTIVE, &points[1], 1);
    EXPECT_TRUE(!pbrt_light_sampler_sample(&ex, q, PBRT_F(0.25), nullptr, nullptr));
    pbrt_light_sampler_destroy(&ex);

    /* Positive d^2 below 1e-12 must still give the v4 inverse-square ratio. */
    for (i32 i = 0; i < 2; ++i)
        pbrt_light_init_point(&points[i], xf_translate(vec3(0, 0, (i + 1) * PBRT_F(0x1p-22))),
                              pbrt_spec_param_const(PBRT_F(1.0)), PBRT_F(1.0), -1);
    pbrt_light_sampler_init(&ex, PBRT_LSAMPLER_BVH, points, 2);
    q = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
    EXPECT_NEAR_F32(pbrt_light_sampler_pmf(&ex, q, 0), PBRT_F(0.8), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_light_sampler_pmf(&ex, q, 1), PBRT_F(0.2), PBRT_F(1e-6));
    pbrt_light_sampler_destroy(&ex);

    // UniformLightSampler computes 1.f / count before promotion.
    pbrt_light_sampler_init(&ex, PBRT_LSAMPLER_UNIFORM, lights, 3);
    Float uniform_p = 0;
    i32 uniform_id = -1;
    EXPECT_TRUE(pbrt_light_sampler_sample(&ex, q, PBRT_F(0.5), &uniform_id, &uniform_p));
    EXPECT_EQ_I64(uniform_id, 1);
    EXPECT_TRUE(uniform_p == (Float)0x1.555556p-2f);
    EXPECT_TRUE(pbrt_light_sampler_pmf(&ex, q, 1) == uniform_p);
    pbrt_light_sampler_destroy(&ex);

    const PbrtLightSamplerKind kinds[4] = {
        PBRT_LSAMPLER_UNIFORM, PBRT_LSAMPLER_POWER, PBRT_LSAMPLER_BVH, PBRT_LSAMPLER_EXHAUSTIVE
    };

    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0xB745ULL, 1ULL);

    for (i32 ki = 0; ki < 4; ++ki) {
        PbrtLightSampler ls;
        pbrt_light_sampler_init(&ls, kinds[ki], lights, N_LIGHTS);

        /* 1) Check sum(PMF) == 1.0 across 32 random shading contexts (surface + medium) */
        for (i32 c = 0; c < 32; ++c) {
            Vec3f p = vec3((pbrt_rng_f32(&rng) - PBRT_F(0.5)) * PBRT_F(30.0),
                           (pbrt_rng_f32(&rng) - PBRT_F(0.5)) * PBRT_F(20.0),
                           (pbrt_rng_f32(&rng) - PBRT_F(0.5)) * PBRT_F(30.0));
            Vec3f ns = (c < 24)
                           ? pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)))
                           : vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
            PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(p, vec3(0, 0, 0), ns, ns, PBRT_F(0.0));

            f64 sum_pmf = 0.0;
            for (i32 i = 0; i < N_LIGHTS; ++i) {
                Float pmf = pbrt_light_sampler_pmf(&ls, ctx, i);
                EXPECT_TRUE(cf_isfinite(pmf) && pmf >= PBRT_F(0.0) && pmf <= PBRT_F(1.0001));
                sum_pmf += (f64)pmf;
            }
            if (kinds[ki] != PBRT_LSAMPLER_BVH) {
                EXPECT_NEAR_F64(sum_pmf, 1.0, 1e-5);
            } else {
                /* Exact pbrt-v4 LightBVH: sum(PMF) <= 1.0 (dead branches where parent union
                 * cone overlaps p while both directional child cones miss p have prob 1 - sum) */
                EXPECT_TRUE(sum_pmf > 0.75 && sum_pmf <= 1.0 + 1e-5);
            }

            /* Zero-power bounded light #18 must have PMF == 0 for Power & BVH */
            if (kinds[ki] != PBRT_LSAMPLER_UNIFORM)
                EXPECT_NEAR_F32(pbrt_light_sampler_pmf(&ls, ctx, 18), PBRT_F(0.0), PBRT_F(1e-7));

            /* Verify every successful Sample(ctx, u) returns exact PMF(ctx, idx) */
            for (i32 s = 0; s < 64; ++s) {
                i32 idx = -1;
                Float spmf = PBRT_F(0.0);
                bool ok_s = pbrt_light_sampler_sample(&ls, ctx, pbrt_rng_f32(&rng), &idx, &spmf);
                if (kinds[ki] != PBRT_LSAMPLER_BVH)
                    EXPECT_TRUE(ok_s);
                if (ok_s) {
                    EXPECT_TRUE(idx >= 0 && idx < N_LIGHTS);
                    Float ref_pmf = pbrt_light_sampler_pmf(&ls, ctx, idx);
                    EXPECT_NEAR_F32(spmf, ref_pmf, PBRT_F(1e-6));
                }
            }
        }

        /* 2) Histogram verification against PMF at fixed shading point (including null branch rate) */
        PbrtLightSampleCtx ctx_h = pbrt_light_ctx_surface(
            vec3(PBRT_F(0.5), PBRT_F(0.5), PBRT_F(0.5)), vec3(0, 0, 0),
            v3_norm(vec3(1, 1, 1)), v3_norm(vec3(1, 1, 1)), PBRT_F(0.0));
        i32 counts[N_LIGHTS] = {};
        i32 null_count = 0;
        constexpr i32 N_HIST = 40000;
        for (i32 s = 0; s < N_HIST; ++s) {
            i32 idx = -1;
            Float spmf = PBRT_F(0.0);
            if (pbrt_light_sampler_sample(&ls, ctx_h, pbrt_rng_f32(&rng), &idx, &spmf))
                counts[idx]++;
            else
                null_count++;
        }
        f64 sum_th = 0.0;
        for (i32 i = 0; i < N_LIGHTS; ++i) {
            f64 emp = (f64)counts[i] / (f64)N_HIST;
            f64 th  = (f64)pbrt_light_sampler_pmf(&ls, ctx_h, i);
            sum_th += th;
            EXPECT_NEAR_F64(emp, th, 0.01);
        }
        EXPECT_NEAR_F64((f64)null_count / (f64)N_HIST, 1.0 - sum_th, 0.01);

        /* 3) Context-less sampling / PMF sum == 1.0 */
        f64 sum_noctx = 0.0;
        for (i32 i = 0; i < N_LIGHTS; ++i)
            sum_noctx += (f64)pbrt_light_sampler_pmf_no_ctx(&ls, i);
        EXPECT_NEAR_F64(sum_noctx, 1.0, 1e-5);
        for (i32 s = 0; s < 64; ++s) {
            i32 idx = -1;
            Float spmf = PBRT_F(0.0);
            EXPECT_TRUE(pbrt_light_sampler_sample_no_ctx(&ls, pbrt_rng_f32(&rng), &idx, &spmf));
            EXPECT_NEAR_F32(spmf, pbrt_light_sampler_pmf_no_ctx(&ls, idx), PBRT_F(1e-6));
        }

        /* 4) BVH importance selectivity: 3 infinite lights => BVH share is 1/(3+1)=0.25;
         * nearby bright light #0 gets most of the BVH share and >> 100x far dim light #1! */
        if (kinds[ki] == PBRT_LSAMPLER_BVH) {
            Float pmf_near_bright = pbrt_light_sampler_pmf(&ls, ctx_h, 0);
            Float pmf_far_dim     = pbrt_light_sampler_pmf(&ls, ctx_h, 1);
            EXPECT_TRUE(pmf_near_bright > PBRT_F(0.10));
            EXPECT_TRUE(pmf_near_bright > PBRT_F(1000.0) * pmf_far_dim);
        }

        pbrt_light_sampler_destroy(&ls);
    }

    /* 5) Pure isotropic BVHLightSampler (no directional dead branches): exact sum(PMF) == 1.0! */
    {
        constexpr i32 N_ISO = 13;
        PbrtLight iso_lights[N_ISO];
        for (i32 i = 0; i < 12; ++i) {
            Vec3f pos = vec3((Float)(i % 4) * PBRT_F(5.0) - PBRT_F(7.5),
                             (Float)((i / 4) % 3) * PBRT_F(4.0) - PBRT_F(4.0),
                             (Float)(i - 6) * PBRT_F(2.0));
            pbrt_light_init_point(&iso_lights[i], xf_translate(pos),
                                  pbrt_spec_param_const(PBRT_F(1.0) + (Float)(i * i)), PBRT_F(1.0), -1);
            pbrt_light_preprocess(&iso_lights[i], scene_bounds);
        }
        pbrt_light_init_distant(&iso_lights[12], xf_identity(), pbrt_spec_param_const(PBRT_F(1.0)), PBRT_F(1.0));
        pbrt_light_preprocess(&iso_lights[12], scene_bounds);

        PbrtLightSampler bvh_iso;
        pbrt_light_sampler_init(&bvh_iso, PBRT_LSAMPLER_BVH, iso_lights, N_ISO);
        for (i32 c = 0; c < 32; ++c) {
            Vec3f p = vec3((pbrt_rng_f32(&rng) - PBRT_F(0.5)) * PBRT_F(20.0),
                           (pbrt_rng_f32(&rng) - PBRT_F(0.5)) * PBRT_F(20.0),
                           (pbrt_rng_f32(&rng) - PBRT_F(0.5)) * PBRT_F(20.0));
            Vec3f ns = (c < 20)
                           ? pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)))
                           : vec3(0, 0, 0);
            PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(p, vec3(0, 0, 0), ns, ns, PBRT_F(0.0));
            f64 sum = 0.0;
            for (i32 i = 0; i < N_ISO; ++i)
                sum += (f64)pbrt_light_sampler_pmf(&bvh_iso, ctx, i);
            EXPECT_NEAR_F64(sum, 1.0, 1e-5);
        }
        pbrt_light_sampler_destroy(&bvh_iso);
        for (i32 i = 0; i < N_ISO; ++i)
            pbrt_light_destroy(&iso_lights[i]);
    }

    for (i32 i = 0; i < N_LIGHTS; ++i)
        pbrt_light_destroy(&lights[i]);
}

// A ZIP segment with a known eight-voxel stencil and a larger density at
// the origin. Both maps are identity. The enclosing box spans 64 cells of size 1.5.
static bool write_nvdb_fixture(const char *path) {
    usize size;
    u8 *g = make_synth_nvdb_grid(1, 0, 5, 0, 0, &size);
    test_nvdb_map(g, 1, 0, 0, 0, 96);
    const f32 stencil[8] = {0.1f, 0.7f, 0.3f, 0.9f, 0.2f, 0.6f, 0.8f, 0.4f};
    for (int i = 0; i < 8; ++i) {
        int off = 64 * (2 + (i >> 2)) + 8 * (2 + ((i >> 1) & 1)) + 2 + (i & 1);
        wr_f32(g + size - 2048 + off * 4, stencil[i]);
    }
    usize zip_len;
    u8 *zip = c_zlib_compress(g, size, &zip_len, 6);
    sys_free(g);
    if (!zip) return false;
    u8 *file = sys_alloc_zero(208 + zip_len);
    wr_u64(file, 0x304244566f6e614eull);
    wr_u32(file + 8, 32u << 21);
    wr_u16(file + 12, 1);
    wr_u16(file + 14, 1);
    wr_u64(file + 16, size);
    wr_u64(file + 24, 8 + zip_len);
    wr_u64(file + 32, test_nvdb_strhash("density"));
    wr_u32(file + 152, sizeof("density"));
    memcpy(file + 192, "density", sizeof("density"));
    wr_u64(file + 200, zip_len);
    memcpy(file + 208, zip, zip_len);
    bool ok = sys_write_entire_file(path, file, 208 + zip_len);
    sys_free(file);
    sys_free(zip);
    return ok;
}

static u32 test_f32_bits(f32 v) { u32 u; __builtin_memcpy(&u, &v, 4); return u; }
static f32 test_u32_f32(u32 u)  { f32 v; __builtin_memcpy(&v, &u, 4); return v; }

static void test_emitter_normal_cones(void) {
    /* DirectionCone and LightBounds each normalize the sheared disk normal once. */
    Transform shear = xf_identity();
    shear.m.m[2][0] = -26;
    shear.m.m[2][1] = -45;
    shear.m_inv.m[2][0] = 26;
    shear.m_inv.m[2][1] = 45;
    PbrtLightShape disk = pbrt_lshape_disk(shear, 0, 1, 0, 360, true);
    PbrtDirCone cone = pbrt_lshape_normal_bounds(&disk);
    PbrtLightBounds bounds = pbrt_light_bounds_make(pbrt_lshape_bounds(&disk), cone.w, 1,
                                                      cone.cos_theta, 0, false);
    PbrtLightShape patch = pbrt_lshape_blp(vec3(0, 0, 0), vec3(2, 0, 0), vec3(0, 2, 0),
                                          vec3(2.6875, 2, -1.5), nullptr, nullptr, 0, false);
    PbrtDirCone nb = pbrt_lshape_normal_bounds(&patch);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(cone.w.x == -0x1.0018400925effp-1);
    EXPECT_TRUE(bounds.w.x == -0x1.0018400925f00p-1);
    EXPECT_TRUE(nb.w.x == 0x1.fc81ce7648c0ap-3);
    EXPECT_TRUE(nb.cos_theta == 0x1.d19432d132978p-1);
    EXPECT_TRUE(patch.area == 0x1.500747ce0cc98p+2);
#else
    EXPECT_TRUE(cone.w.x == -0x1.001840p-1f);
    EXPECT_TRUE(bounds.w.x == -0x1.001842p-1f);
    EXPECT_TRUE(nb.w.x == 0x1.fc81ccp-3f);
    EXPECT_TRUE(nb.cos_theta == 0x1.d19434p-1f);
    EXPECT_TRUE(patch.area == 0x1.500746p+2f);
#endif
}

static void test_nanovdb_disk_equal_area_and_light_parity(void) {
    /* 1. Disk::BasicIntersect rounds the ray product before adding the origin. */
    {
        PbrtDisk disk = {
            .render_from_obj = xf_identity(),
            .height = PBRT_F(0.0), .radius = PBRT_F(1000.0), .inner_radius = PBRT_F(0.0),
            .phi_max = PBRT_F(2.0) * PBRT_PI, .reverse_orientation = false
        };
        Ray r = ray_make(vec3(PBRT_F(0.0), PBRT_F(170.0), PBRT_F(50.0)),
                         vec3(test_u32_f32(0x3e54e296u), test_u32_f32(0xbf63e0b8u), test_u32_f32(0xbecf9b7cu)),
                         PBRT_F(0.0), -1);
        SurfaceInteraction si = {};
        Float t_hit = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_disk_intersect(&disk, r, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.0), &si, &t_hit));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(t_hit), 0x42f69e90u);
        EXPECT_EQ_I64(test_f32_bits(si.dpdu.x), 0xc3bd3cccu);
#else
        EXPECT_TRUE(t_hit == 0x1.ed3d204024891p+6);
        EXPECT_TRUE(si.dpdu.x == -0x1.7a79976da4accp+8);
#endif

        /* Translated disk must apply Point3fi outward-rounded error bounds before ray offset. */
        PbrtDisk dtrans = disk;
        dtrans.render_from_obj = xf_translate(vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(50.0)));
        Ray r2 = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(1.0)), PBRT_F(0.0), -1);
        SurfaceInteraction si2 = {};
        Float t2 = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_disk_intersect(&dtrans, r2, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.0), &si2, &t2));
        Vec3f po = pbrt_offset_ray_origin(si2.p, si2.p_err, si2.n, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(po.z), 0xc247fffcu);
#else
        EXPECT_TRUE(po.z > -50.0 && po.z < -50.0 + 1e-10);
#endif
    }

    /* 2. EqualAreaSquareToSphere separately rounded r*r, (cosPhi * r) * rad, and portable sincosf rounding */
    {
        Float sc_s = PBRT_F(0.0), sc_c = PBRT_F(0.0);
        cf_sincos(test_u32_f32(0x3f8e53edu), &sc_s, &sc_c);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(sc_c), 0x3ee2c741u);
#else
        EXPECT_NEAR_F32(sc_c, test_u32_f32(0x3ee2c741u), 1e-6);
#endif
        cf_sincos(test_u32_f32(0x3f7d559bu), &sc_s, &sc_c);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(sc_c), 0x3f0c8d8au);
#else
        EXPECT_NEAR_F32(sc_c, test_u32_f32(0x3f0c8d8au), 1e-6);
#endif
        Vec3f ea0 = pbrt_equal_area_square_to_sphere(vec2(test_u32_f32(0x3b808000u), test_u32_f32(0x3f101000u)));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(ea0.x), 0xbf799e9fu);
        EXPECT_EQ_I64(test_f32_bits(ea0.y), 0x3c5f1292u);
        EXPECT_EQ_I64(test_f32_bits(ea0.z), 0xbe62c3d0u);
#else
        EXPECT_NEAR_F32(ea0.x, test_u32_f32(0xbf799e9fu), 1e-6);
        EXPECT_NEAR_F32(ea0.y, test_u32_f32(0x3c5f1292u), 1e-6);
        EXPECT_TRUE(ea0.z == -0x1.c587a3ep-3);
#endif
        Vec3f ea1 = pbrt_equal_area_square_to_sphere(vec2(test_u32_f32(0x3effb535u), test_u32_f32(0x3f0faf57u)));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(ea1.z), 0x3f7c1584u);
#else
        EXPECT_TRUE(ea1.z == 0x1.f82b0902099ep-1);
#endif
    }

    /* 3. mat4_apply_vec separately rounded products matching v4 Transform::Apply(Vector3f) */
    {
        Transform rot = xf_rotate(PBRT_F(10.0), vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f rv = xf_vec(&rot, vec3(PBRT_F(0.125), PBRT_F(0.25), PBRT_F(0.875)));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(rv.y), 0x3dc10b44u);
        EXPECT_EQ_I64(test_f32_bits(rv.z), 0x3f67b5ddu);
#else
        EXPECT_NEAR_F32(rv.y, test_u32_f32(0x3dc10b44u), 1e-6);
        EXPECT_NEAR_F32(rv.z, test_u32_f32(0x3f67b5ddu), 1e-6);
#endif
    }

    /* 4. ImageInfiniteLight: / 3.0f pixel average and unnormalized wi */
    {
        f32 px2[2 * 1 * 3] = { 2.0f, 2.0f, 1.0f, 0.25f, 0.25f, 0.25f };
        CImage img2 = { .width = 2, .height = 1, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                        .colorspace = CIMG_CS_SRGB, .pixels_f32 = px2 };
        PbrtLight l2;
        EXPECT_TRUE(pbrt_light_init_image_infinite(&l2, xf_identity(), img2, false, nullptr, PBRT_F(1.0)));
        SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), PBRT_F(0.0));
        PbrtLightLiSample ls2 = pbrt_light_sample_li(&l2, ctx, vec2(PBRT_F(0.25), PBRT_F(0.5)), &swl, false, nullptr, nullptr);
        EXPECT_TRUE(ls2.valid);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(ls2.pdf), 0x3e0db793u);
#else
        EXPECT_NEAR_F32(ls2.pdf, test_u32_f32(0x3e0db793u), 1e-6);
#endif
        pbrt_light_destroy(&l2);

        f32 px16[16 * 16 * 3] = {};
        usize idx = (7u * 16u + 1u) * 3u;
        px16[idx + 0] = px16[idx + 1] = px16[idx + 2] = PBRT_F(1.0);
        CImage img16 = { .width = 16, .height = 16, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                         .colorspace = CIMG_CS_SRGB, .pixels_f32 = px16 };
        PbrtLight l16;
        EXPECT_TRUE(pbrt_light_init_image_infinite(&l16, xf_identity(), img16, false, nullptr, PBRT_F(1.0)));
        pbrt_light_preprocess(&l16, (Bounds3f){ vec3(-PBRT_F(1000.5), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(1000.5), PBRT_F(0.0), PBRT_F(0.0)) });
        PbrtLightSampleCtx ctx_endpoint = pbrt_light_ctx_point(vec3(PBRT_F(3.0) / PBRT_F(16384.0), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.0));
        PbrtLightLiSample ls16 = pbrt_light_sample_li(&l16, ctx_endpoint, vec2(PBRT_F(0.5), PBRT_F(0.5)), &swl, false, nullptr, nullptr);
        EXPECT_TRUE(ls16.valid);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_EQ_I64(test_f32_bits(ls16.wi.z), 0x3e700000u);
#else
        EXPECT_NEAR_F32(ls16.wi.z, test_u32_f32(0x3e700000u), 1e-6);
#endif
        // CPU rounds the displacement before adding the context point.
        Float dx = ls16.wi.x * PBRT_F(2001.0);
        EXPECT_TRUE(ls16.p_light.x == dx + PBRT_F(3.0) / PBRT_F(16384.0));
        pbrt_light_destroy(&l16);
    }

    /* 5. NanoVDB Z-Y-X trilinear order & v4 majorantGrid floor(i0-1)..ceil(i1+1) bounds */
    {
        const char *tmp_path = "build/test_tmp/pbrt_c_test_nvdb_parity.nvdb";
        EXPECT_TRUE(write_nvdb_fixture(tmp_path));
        CNanoVdbGrid *g = c_nanovdb_load(tmp_path, "density");
        sys_unlink(tmp_path);
        EXPECT_TRUE(g != nullptr);
        if (g) {
            CNanoVdbAccessor acc;
            c_nanovdb_accessor_init(&acc, g);
            Float s0 = c_nanovdb_sample_index_acc(&acc, 2.125f, 2.375f, 2.625f);
            Float s1 = c_nanovdb_sample_index_acc_fast(&acc, 2.125f, 2.375f, 2.625f);
#ifdef PBRT_FLOAT_AS_DOUBLE
            EXPECT_TRUE(s0 == 0x1.15999969ep-1);
#else
            EXPECT_EQ_I64(test_f32_bits(s0), 0x3f0accccu);
#endif
            EXPECT_TRUE(s1 == s0);

            f32 *maj = (f32 *)sys_alloc(64u * 64u * 64u * sizeof(f32));
            c_nanovdb_build_majorant(g, 64, 64, 64, maj);
            /* Cell (1,0,0) spans world x=[1.5,3.0]: v4 floor(1.5-1)=0 includes voxel (0,0,0)=5.0. */
            EXPECT_EQ_I64(test_f32_bits(maj[1]), test_f32_bits(5.0f));
            sys_free(maj);
            c_nanovdb_free(g);
        }
    }
}

typedef struct NvdbDeltaRefCtx {
    PbrtRNG *rng;
    bool scattered;
    bool absorbed;
    bool lane_mismatch;
    Float scatter_t;
    Vec3f ray_o, ray_d;
} NvdbDeltaRefCtx;

static bool nvdb_delta_ref_cb(Vec3f p, PbrtMediumProps mp,
                              SampledSpectrum sigma_maj, SampledSpectrum T_maj, void *raw) {
    NvdbDeltaRefCtx *ctx = (NvdbDeltaRefCtx *)raw;
    for (i32 lane = 1; lane < 4; ++lane) {
        if (cf_fabs(mp.sigma_a[lane] - mp.sigma_a[0]) > PBRT_F(1e-6) ||
            cf_fabs(mp.sigma_s[lane] - mp.sigma_s[0]) > PBRT_F(1e-6) ||
            cf_fabs(sigma_maj[lane] - sigma_maj[0]) > PBRT_F(1e-6) ||
            cf_fabs(T_maj[lane] - T_maj[0]) > PBRT_F(1e-6)) {
            ctx->lane_mismatch = true;
        }
    }
    Float sm = sigma_maj[0];
    if (!(sm > PBRT_F(0.0))) return true;
    Float p_abs = mp.sigma_a[0] / sm;
    Float p_sct = mp.sigma_s[0] / sm;
    /* VolPath samples even the degenerate distribution {0, 0, 1}. */
    Float u_mode = pbrt_rng_float(ctx->rng);
    if (u_mode < p_abs) {
        ctx->absorbed = true;
        return false;
    } else if (u_mode < p_abs + p_sct) {
        ctx->scattered = true;
        ctx->scatter_t = v3_dot(v3_sub(p, ctx->ray_o), ctx->ray_d) / v3_dot(ctx->ray_d, ctx->ray_d);
        return false;
    }
    return true;
}

static void test_nvdb_dda_positive_and_negative_rays(void) {
    /* Exercise fused NanoVDB DDA fast paths (ratio + delta tracking) in all 8 octants
     * (+x,+y,+z through -x,-y,-z) against generic pbrt_medium_tr_ratio / pbrt_sample_t_maj.
     * Directly catches DDA edge-offset sign bugs (vox + positive vs vox - positive) and
     * RNG stream advance mismatches in FP64. */
    const char *tmp_path = "build/test_tmp/pbrt_c_test_nvdb_dda_octants.nvdb";
    EXPECT_TRUE(write_nvdb_fixture(tmp_path));
    CNanoVdbGrid *g = c_nanovdb_load(tmp_path, "density");
    sys_unlink(tmp_path);
    EXPECT_TRUE(g != nullptr);
    if (!g) return;

    PbrtMedium m;
    EXPECT_TRUE(pbrt_medium_init_nanovdb(
        &m, xf_identity(), g, true, nullptr, false,
        pbrt_spec_param_const(PBRT_F(0.2)), pbrt_spec_param_const(PBRT_F(0.8)),
        PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));

    /* Loose majorant above empty space. Force a candidate at distance zero
     * followed by escape. SampleT_maj consumes next distance, VolPath mode,
     * then the distance following the overshoot, even with zero density. */
    {
        PbrtNvdbTracking tr = m.tracking;
        tr.grid.bounds.pmin = vec3_splat(PBRT_F(128.0));
        tr.grid.bounds.pmax = vec3_splat(PBRT_F(129.0));
        Float voxel = PBRT_F(1.0);
        tr.grid.voxels = &voxel; /* the segment stays entirely in cell 0 */
        PbrtTrackingRay ray = { vec3_splat(PBRT_F(128.001)), vec3(1, 0, 0),
                                PBRT_F(0.001), PBRT_F(1.0) };
        CNanoVdbAccessor acc;
        c_nanovdb_accessor_init(&acc, g);
        PbrtRNG expected = pbrt_rng_make(101, 202), actual = expected;
        for (int draw = 0; draw < 3; ++draw) (void)pbrt_rng_float(&expected);
        PbrtTrackingHit hit;
        EXPECT_TRUE(pbrt_nvdb_delta(&tr, &ray, 0, &actual, &acc, &hit) == 0);
        EXPECT_TRUE(hit.rl_scale == 1);
        EXPECT_TRUE(actual.state == expected.state);
    }

    /* Aim through active voxel cluster around (2.125, 2.375, 2.625) so rays traverse
     * multiple 64^3 majorant cells and hit non-zero density in all 8 octants. */
    Vec3f target = vec3(PBRT_F(2.125), PBRT_F(2.375), PBRT_F(2.625));
    Float span = PBRT_F(16.0);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.35));

    for (i32 oct = 0; oct < 8; ++oct) {
        Vec3f dir = v3_norm(vec3(
            (oct & 1) ? PBRT_F(0.61) : -PBRT_F(0.61),
            (oct & 2) ? PBRT_F(0.47) : -PBRT_F(0.47),
            (oct & 4) ? PBRT_F(0.64) : -PBRT_F(0.64)));
        Vec3f orig = v3_sub(target, v3_scale(dir, span * PBRT_F(0.5)));
        Ray ray = ray_make(orig, dir, PBRT_F(0.0), -1);

        /* 1. Ratio tracking: fast path vs generic pbrt_medium_tr_ratio */
        f64 sum_fast = 0.0, sum_gen = 0.0;
        constexpr i32 N = 512;
        for (i32 i = 0; i < N; ++i) {
            PbrtRNG rng_fast = pbrt_rng_make(0xA11CE000ull + (u64)oct * 1024u + (u64)i, 7ull);
            PbrtRNG rng_gen  = rng_fast;

            SampledSpectrum tr_fast = spec_splat(PBRT_F(1.0));
            EXPECT_TRUE(pbrt_medium_nvdb_ratio_track_achrom(&m, ray, span, &rng_fast, &tr_fast, nullptr, nullptr));
            SampledSpectrum tr_gen = pbrt_medium_tr_ratio(&m, ray, span, &rng_gen, &swl);

            EXPECT_TRUE(cf_isfinite(tr_fast[0]) && tr_fast[0] >= PBRT_F(0.0));
            /* Same RNG stream + identical DDA traversal => all 4 lanes of Tr and RNG state match.
             * Checking lanes 0..3 catches YMM upper-128-bit clobbering (e.g., AVX vzeroupper
             * inside cold preserve_all NanoVDB miss helpers corrupting f64x4 lanes 2..3). */
            for (i32 lane = 0; lane < 4; ++lane) {
                EXPECT_TRUE(cf_isfinite(tr_gen[lane]) && tr_gen[lane] >= PBRT_F(0.0));
                EXPECT_NEAR_F64((f64)tr_fast[lane], (f64)tr_gen[lane], 1e-4);
                EXPECT_NEAR_F64((f64)tr_gen[lane], (f64)tr_gen[0], 1e-6);
            }
            EXPECT_EQ_I64((i64)rng_fast.state, (i64)rng_gen.state);
            sum_fast += (f64)tr_fast[0];
            sum_gen  += (f64)tr_gen[0];
        }
        EXPECT_NEAR_F64(sum_fast / (f64)N, sum_gen / (f64)N, 1e-4);
        /* Volume has non-trivial density along ray, so mean transmittance must be < 0.9 */
        EXPECT_TRUE(sum_fast / (f64)N < 0.9);

        /* 2. Delta tracking: fast path vs generic pbrt_sample_t_maj */
        i32 n_events = 0;
        for (i32 i = 0; i < 64; ++i) {
            PbrtRNG rng_fast = pbrt_rng_make(0xD317A000ull + (u64)oct * 1024u + (u64)i, 19ull);
            PbrtRNG rng_gen  = rng_fast;
            Float u_init = pbrt_rng_float(&rng_fast);
            Float u_init_g = pbrt_rng_float(&rng_gen);
            EXPECT_TRUE(u_init == u_init_g);

            SampledSpectrum L = spec_splat(PBRT_F(0.0));
            Float out_t = PBRT_F(0.0), out_rl = PBRT_F(1.0), out_g = PBRT_F(0.0);
            i32 ev_fast = pbrt_medium_nvdb_delta_track_achrom(
                &m, ray, span, u_init, &rng_fast, &swl, false,
                spec_splat(PBRT_F(1.0)), PBRT_F(1.0), &L, &out_t, &out_rl, &out_g);

            NvdbDeltaRefCtx ctx = { .rng = &rng_gen, .ray_o = orig, .ray_d = dir };
            SampledSpectrum T_rem = pbrt_sample_t_maj(&m, ray, span, u_init_g, &rng_gen, &swl, nvdb_delta_ref_cb, &ctx);
            i32 ev_gen = ctx.absorbed ? 2 : (ctx.scattered ? 1 : 0);

            EXPECT_TRUE(!ctx.lane_mismatch);
            for (i32 lane = 1; lane < 4; ++lane)
                EXPECT_NEAR_F64((f64)T_rem[lane], (f64)T_rem[0], 1e-6);
            EXPECT_EQ_I64(ev_fast, ev_gen);
            EXPECT_EQ_I64((i64)rng_fast.state, (i64)rng_gen.state);
            if (ev_fast > 0) ++n_events;
            if (ev_fast == 1)
                EXPECT_NEAR_F64((f64)out_t, (f64)ctx.scatter_t, 1e-4);
        }
        EXPECT_TRUE(n_events > 0);
    }

    /* ISS-75: pure scattering (sigma_a == 0) must NEVER phantom-absorb at d == maj_d even
     * when u_ev == FloatOneMinusEpsilon (0xadf2bdec1e6a2b31 produces u_ev = 1 - 2^-24). */
    PbrtMedium m_pure;
    EXPECT_TRUE(pbrt_medium_init_nanovdb(
        &m_pure, xf_identity(), g, false, nullptr, false,
        pbrt_spec_param_const(PBRT_F(0.0)), pbrt_spec_param_const(PBRT_F(1.0)),
        PBRT_F(49.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
    for (i32 i = 0; i < 64; ++i) {
        PbrtRNG r_p = (i == 0) ? pbrt_rng_make(0ull, 0xadf2bdec1e6a2b31ull)
                               : pbrt_rng_make(0x750000ull + (u64)i, 13ull);
        SampledSpectrum L = spec_splat(PBRT_F(0.0));
        Float out_t = PBRT_F(0.0), out_rl = PBRT_F(1.0), out_g = PBRT_F(0.0);
        Ray r0 = ray_make(vec3(PBRT_F(-2.0), PBRT_F(2.375), PBRT_F(2.625)),
                          vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
        i32 ev = pbrt_medium_nvdb_delta_track_achrom(
            &m_pure, r0, PBRT_F(16.0), PBRT_F(0.5), &r_p, &swl, false,
            spec_splat(PBRT_F(1.0)), PBRT_F(1.0), &L, &out_t, &out_rl, &out_g);
        EXPECT_TRUE(ev != 2);
        EXPECT_TRUE(cf_isfinite(out_rl));
    }
    pbrt_medium_destroy(&m_pure);

    pbrt_medium_destroy(&m);
}

static void test_iss45_49_lights_and_erfinv(void) {
    /* 1. BoundSubtendedDirections zero-extent coincident point */
    Bounds3f zero_b = { vec3(0, 0, 0), vec3(0, 0, 0) };
    PbrtDirCone cone = pbrt_bound_subtended_directions(zero_b, vec3(0, 0, 0));
    EXPECT_TRUE(cf_isfinite(cone.cos_theta) && cone.cos_theta == PBRT_F(1.0));

    /* 2. BVHLightSampler coincident + overflow lights stay finite with matching Sample/PMF */
    PbrtLight lights[3];
    PbrtSpecParam white = pbrt_spec_param_const(PBRT_F(1.0));
    Float huge = PBRT_FLOAT_MAX / PBRT_F(1e4);
    pbrt_light_init_point(&lights[0], xf_translate(vec3(0, 0, 0)), white, huge, -1);
    pbrt_light_init_point(&lights[1], xf_translate(vec3(0, 0, 0)), white, huge, -1);
    pbrt_light_init_point(&lights[2], xf_translate(vec3(0, 0, PBRT_F(1e-3))), white, huge, -1);

    PbrtLightSampler ls;
    pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, 3);
    PbrtRNG rng = pbrt_rng_make(1337, 1);
    Vec3f normals[2] = { vec3(0, 0, 0), vec3(0, 0, 1) };
    for (int ni = 0; ni < 2; ++ni) {
        PbrtLightSampleCtx ctx = { vec3(0, 0, 0), vec3(0, 0, 0), normals[ni], normals[ni], PBRT_F(0.0) };
        for (int i = 0; i < 64; ++i) {
            i32 lid = -1;
            Float pmf = PBRT_F(0.0);
            bool ok = pbrt_light_sampler_sample(&ls, ctx, pbrt_rng_f32(&rng), &lid, &pmf);
            EXPECT_TRUE(ok && lid >= 0 && lid < 3);
            EXPECT_TRUE(cf_isfinite(pmf) && pmf > PBRT_F(0.0));
            Float pmf2 = pbrt_light_sampler_pmf(&ls, ctx, lid);
            EXPECT_TRUE(cf_isfinite(pmf2));
            EXPECT_NEAR_F32(pmf, pmf2, pmf * PBRT_F(1e-5));
        }
    }
    pbrt_light_sampler_destroy(&ls);

    /* 3. c_erfinv tails and +/-1 clamp */
    EXPECT_TRUE(c_erfinv(0.0) == 0.0);
    EXPECT_TRUE(c_isfinite(c_erfinv(1.0)) && c_erfinv(1.0) > 0.0);
    EXPECT_TRUE(c_isfinite(c_erfinv(-1.0)) && c_erfinv(-1.0) < 0.0);
    const f64 xs[4] = { 0.5, 0.99, 1.0 - 1e-12, 0x1.fffffffffffffp-1 };
    for (int i = 0; i < 4; ++i) {
        f64 y = c_erfinv(xs[i]);
        EXPECT_TRUE(c_isfinite(y));
        EXPECT_NEAR_F64(c_erf(y), xs[i], 1e-12);
        EXPECT_NEAR_F64(c_erfinv(-xs[i]), -y, 1e-12);
    }
}

typedef struct TestShadowCtx {
    SampledSpectrum T_ray, r_l, r_u;
    PbrtRNG *rng;
} TestShadowCtx;

static bool test_shadow_cb(Vec3f p, PbrtMediumProps mp, SampledSpectrum sigma_maj,
                           SampledSpectrum T_maj, void *raw) {
    (void)p;
    TestShadowCtx *st = (TestShadowCtx *)raw;
    Float pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) { st->T_ray = spec_zero(); return false; }
    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    SampledSpectrum vpdf = spec_splat(pdf);
    st->T_ray *= (T_maj * sigma_n) / vpdf;
    st->r_l *= (T_maj * sigma_maj) / vpdf;
    st->r_u *= (T_maj * sigma_n) / vpdf;
    Float avg_r = spec_avg(st->r_l + st->r_u);
    if (!(avg_r > PBRT_F(0.0)) || !cf_isfinite(avg_r)) { st->T_ray = spec_zero(); return false; }
    SampledSpectrum Tr = st->T_ray / spec_splat(avg_r);
    if (spec_max_comp(Tr) < PBRT_F(0.05)) {
        if (pbrt_rng_float(st->rng) < PBRT_F(0.75)) st->T_ray = spec_zero();
        else st->T_ray = st->T_ray / spec_splat(PBRT_F(0.25));
    }
    return spec_any_nonzero(st->T_ray);
}

typedef struct TestVolCtx {
    PbrtRNG *rng;
    SampledSpectrum beta, r_u, r_l, T_hit, sigma_s_hit;
    Vec3f p_hit;
    i32 status;
} TestVolCtx;

static bool test_vol_cb(Vec3f p, PbrtMediumProps mp, SampledSpectrum sigma_maj,
                        SampledSpectrum T_maj, void *raw) {
    TestVolCtx *st = (TestVolCtx *)raw;
    if (!spec_any_nonzero(st->beta) || !(sigma_maj[0] > PBRT_F(0.0)) || !(T_maj[0] > PBRT_F(0.0))) {
        st->status = PBRT_NVDB_STEP_TERMINATED;
        return false;
    }
    Float p_absorb  = cf_max(PBRT_F(0.0), mp.sigma_a[0] / sigma_maj[0]);
    Float p_scatter = cf_max(PBRT_F(0.0), mp.sigma_s[0] / sigma_maj[0]);
    Float p_null    = cf_max(PBRT_F(0.0), PBRT_F(1.0) - p_absorb - p_scatter);
    Float p_sum     = p_absorb + p_scatter + p_null;
    if (!(p_sum > PBRT_F(0.0)) || !cf_isfinite(p_sum)) {
        st->status = PBRT_NVDB_STEP_TERMINATED;
        return false;
    }
    Float um = pbrt_rng_float(st->rng) * p_sum;
    if (um < p_absorb) { st->status = PBRT_NVDB_STEP_TERMINATED; return false; }
    if (um < p_absorb + p_scatter) {
        st->status = PBRT_NVDB_STEP_SCATTERED;
        st->T_hit = T_maj;
        st->p_hit = p;
        st->sigma_s_hit = mp.sigma_s;
        return false;
    }
    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    Float pdf = T_maj[0] * sigma_n[0];
    if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) { st->beta = spec_zero(); return false; }
    SampledSpectrum vpdf = spec_splat(pdf);
    st->beta *= (T_maj * sigma_n) / vpdf;
    st->r_u *= (T_maj * sigma_n) / vpdf;
    st->r_l *= (T_maj * sigma_maj) / vpdf;
    return spec_any_nonzero(st->beta) && spec_any_nonzero(st->r_u);
}

static void check_nvdb_specialized_tracking(const char *path, bool synthetic) {
    PbrtMedium m;
    bool ok = pbrt_medium_init_nanovdb_file(
        &m, xf_identity(), path, "density", "temperature",
        pbrt_spec_param_const(PBRT_F(0.5)), pbrt_spec_param_const(PBRT_F(1.5)), PBRT_F(0.2),
        PBRT_F(0.3), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
    EXPECT_TRUE(ok);
    if (!ok) return;

    Vec3f center = bounds3f_lerp(m.bounds, vec3_splat(PBRT_F(0.5)));
    Vec3f diag = bounds3f_diagonal(m.bounds);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    Ray ray = {
        v3_sub(center, vec3(diag.x, PBRT_F(0.0), PBRT_F(0.0))),
        v3_norm(vec3(PBRT_F(1.0), PBRT_F(0.08), -PBRT_F(0.05))),
        PBRT_F(0.0), -1
    };
    Float tmax = PBRT_F(2.5) * diag.x;
    if (synthetic) {
        /* Cross the occupied stencil and the empty cells on both sides. */
        ray.o = vec3(-2, PBRT_F(2.125), PBRT_F(2.75));
        tmax = 10;
    }

    CNanoVdbAccessor acc_d_cache = {};
    CNanoVdbAccessor acc_t_cache = {};
    bool escaped = false, scattered = false, absorbed = false;
    for (u64 seed = 1; seed <= (synthetic ? 128u : 32u); ++seed) {
        PbrtRNG rng_ref = pbrt_rng_make(seed, 17);
        PbrtRNG rng_fast = rng_ref;
        Float u_ref = pbrt_rng_float(&rng_ref);
        Float u_fast = pbrt_rng_float(&rng_fast);
        TestShadowCtx sctx = { spec_splat(PBRT_F(1.0)), spec_splat(PBRT_F(1.0)), spec_splat(PBRT_F(1.0)), &rng_ref };
        SampledSpectrum tm_ref = pbrt_sample_t_maj(&m, ray, tmax, u_ref, &rng_ref, &swl, test_shadow_cb, &sctx);
        SampledSpectrum tr_f = spec_splat(PBRT_F(1.0)), rl_f = spec_splat(PBRT_F(1.0)), ru_f = spec_splat(PBRT_F(1.0));
        SampledSpectrum tm_fast = pbrt_nvdb_sample_t_maj_shadow(&m, ray, tmax, u_fast, &rng_fast, &swl, &acc_d_cache, &tr_f, &rl_f, &ru_f);
        EXPECT_TRUE(rng_ref.state == rng_fast.state);
        for (i32 c = 0; c < 4; ++c) {
            EXPECT_TRUE(tm_ref[c] == tm_fast[c]);
            EXPECT_TRUE(sctx.T_ray[c] == tr_f[c]);
            EXPECT_TRUE(sctx.r_l[c] == rl_f[c]);
            EXPECT_TRUE(sctx.r_u[c] == ru_f[c]);
        }

        rng_ref = pbrt_rng_make(seed, 99);
        rng_fast = rng_ref;
        u_ref = pbrt_rng_float(&rng_ref);
        u_fast = pbrt_rng_float(&rng_fast);
        TestVolCtx vctx = { &rng_ref, spec_splat(PBRT_F(1.0)), spec_splat(PBRT_F(1.0)), spec_splat(PBRT_F(1.0)), spec_zero(), spec_zero(), vec3(0,0,0), PBRT_NVDB_STEP_ESCAPED };
        SampledSpectrum vtm_ref = pbrt_sample_t_maj(&m, ray, tmax, u_ref, &rng_ref, &swl, test_vol_cb, &vctx);
        SampledSpectrum L_f = spec_zero(), beta_f = spec_splat(PBRT_F(1.0)), ru_vf = spec_splat(PBRT_F(1.0)), rl_vf = spec_splat(PBRT_F(1.0));
        SampledSpectrum vtm_fast = spec_zero(), ss_f = spec_zero();
        Vec3f p_f = vec3(0,0,0);
        Float g_f = PBRT_F(0.0);
        PbrtNvdbStepStatus st = pbrt_nvdb_sample_t_maj_volpath(&m, ray, tmax, u_fast, &rng_fast, &swl,
                                                               &acc_d_cache, &acc_t_cache, 0, 5,
                                                               &L_f, &beta_f, &ru_vf, &rl_vf,
                                                               &vtm_fast, &p_f, &ss_f, &g_f);
        EXPECT_EQ_I64((i64)st, (i64)vctx.status);
        EXPECT_TRUE(rng_ref.state == rng_fast.state);
        escaped |= st == PBRT_NVDB_STEP_ESCAPED;
        scattered |= st == PBRT_NVDB_STEP_SCATTERED;
        absorbed |= st == PBRT_NVDB_STEP_TERMINATED;
        for (i32 c = 0; c < 4; ++c) {
            EXPECT_TRUE(L_f[c] == 0);
            EXPECT_TRUE(beta_f[c] == vctx.beta[c]);
            EXPECT_TRUE(ru_vf[c] == vctx.r_u[c]);
            EXPECT_TRUE(rl_vf[c] == vctx.r_l[c]);
            if (st == PBRT_NVDB_STEP_ESCAPED)
                EXPECT_TRUE(vtm_fast[c] == vtm_ref[c]);
            else if (st == PBRT_NVDB_STEP_SCATTERED) {
                EXPECT_TRUE(vtm_fast[c] == vctx.T_hit[c]);
                EXPECT_TRUE(ss_f[c] == vctx.sigma_s_hit[c]);
            }
        }
        if (st == PBRT_NVDB_STEP_SCATTERED) {
            EXPECT_TRUE(p_f.x == vctx.p_hit.x && p_f.y == vctx.p_hit.y && p_f.z == vctx.p_hit.z);
            EXPECT_TRUE(g_f == PBRT_F(0.3));
        }
    }
    if (synthetic) EXPECT_TRUE(escaped && scattered && absorbed);
    pbrt_medium_destroy(&m);
}

static void test_nvdb_specialized_tracking_stencil(void) {
    const char *path = "build/test_tmp/pbrt_c_test_nvdb_tracking.nvdb";
    bool ok = write_nvdb_fixture(path);
    EXPECT_TRUE(ok);
    if (!ok) return;
    check_nvdb_specialized_tracking(path, true);
    sys_unlink(path);
}

static void test_iss64_nvdb_specialized_tracking(void) {
    char bunny_path[512];
    if (!test_scene_path(bunny_path, sizeof(bunny_path), BUNNY_NVDB_REL) ||
        !sys_file_exists(bunny_path)) {
        c_printf("    [SKIP] missing %s\n", BUNNY_NVDB_REL);
        return;
    }
    check_nvdb_specialized_tracking(bunny_path, false);
}

/* ============================================================================
 * Zero-CRT Test Entrypoint
 * ============================================================================ */

static void test_deep_light_pmf_intervals(void) {
    // v4 DeepBitTrail, plus a larger tree that needs bit 33 even after the
    // depth-30 median split. The light array is already in traversal order.
    const i32 sizes[] = { 35, 39 };
    for (usize k = 0; k < ARRAY_LEN(sizes); ++k) {
        i32 n = sizes[k];
        PbrtLight lights[39];
        Float x = k == 0 ? PBRT_F(0x1p-51) : PBRT_F(0x1p-57);
        for (i32 i = 0; i < n; ++i) {
            pbrt_light_init_point(&lights[i], xf_translate(vec3(x, x, 0)),
                                  pbrt_spec_param_const(1), i == 1 ? 2 : 1, -1);
            x *= 8;
        }
        PbrtLightSampler ls;
        pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, n);
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, x / 8), 0);
        Float sum = 0;
        u64 trails = 0;
        for (i32 i = 0; i < n; ++i) {
            Float pmf = pbrt_light_sampler_pmf(&ls, ctx, i);
            EXPECT_TRUE(pmf > 0);
            i32 selected = -1;
            Float pdf = 0;
            EXPECT_TRUE(pbrt_light_sampler_sample(&ls, ctx, sum + pmf / 2, &selected, &pdf));
            EXPECT_EQ_I64(selected, i);
            EXPECT_NEAR_F64(pdf, pmf, 1e-6);
            sum += pmf;
            trails |= ls.light_bit_trails[i];
        }
        EXPECT_NEAR_F64(sum, 1, 1e-5);
        EXPECT_TRUE((trails >> (32 + k)) != 0);
        pbrt_light_sampler_destroy(&ls);
        for (i32 i = 0; i < n; ++i) pbrt_light_destroy(&lights[i]);
    }
}

static void test_infinite_emission_transformed_direction(void) {
    f32 pixels[12] = {};
    pixels[9] = 1;
    pixels[10] = 0.5f;
    pixels[11] = 0.25f;
    CImage img = { .width = 2, .height = 2, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                   .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels };
    PbrtLight light;
    const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    bool ok = pbrt_light_init_image_infinite(&light, xf_rotate_y(90), img, false, cs, 2);
    EXPECT_TRUE(ok);
    if (!ok) return;
    SampledWavelengths swl = make_fixed_swl(0.5);
    SampledSpectrum expected = pbrt_rgb_illuminant_sample(cs, vec3(1, 0.5, 0.25), &swl);
    Ray ray = ray_make(vec3(1, 2, 3), vec3(4, 1, -1), 0, -1);
    SampledSpectrum lit = pbrt_light_le(&light, ray, &swl);
    ray.d = vec3(4, 1, 1);
    SampledSpectrum dark = pbrt_light_le(&light, ray, &swl);
    for (int j = 0; j < 4; ++j) {
        EXPECT_TRUE(lit[j] == 2 * expected[j] && lit[j] > 0);
        EXPECT_TRUE(dark[j] == 0);
    }
    pbrt_light_destroy(&light);
}

static void test_direction_cone_identity_and_opposites(void) {
    PbrtDirCone empty = pbrt_dir_cone_empty();
    PbrtDirCone x = pbrt_dir_cone_make(vec3(2, 0, 0), 1);
    PbrtDirCone y = pbrt_dir_cone_make(vec3(0, 1, 0), 1);
    EXPECT_TRUE(pbrt_dir_cone_is_empty(pbrt_dir_cone_union(empty, empty)));
    EXPECT_TRUE(pbrt_dir_cone_union(x, empty).w.x == 1);
    EXPECT_TRUE(pbrt_dir_cone_union(empty, y).w.y == 1);
    PbrtDirCone xy = pbrt_dir_cone_union(x, y);
    EXPECT_NEAR_F64(xy.cos_theta, 0.7071067811865475, 1e-6);
    EXPECT_NEAR_F64(xy.w.x, xy.cos_theta, 1e-6);
    EXPECT_NEAR_F64(xy.w.y, xy.cos_theta, 1e-6);
    EXPECT_TRUE(pbrt_dir_cone_union(x, pbrt_dir_cone_make(vec3(-1, 0, 0), 1)).cos_theta == -1);
}

static void test_medium_spectral_absorption_and_emission(void) {
    SampledWavelengths swl = { .lambda = {450, 520, 610, 700}, .pdf = {1, 1, 1, 1} };
    Vec3f rgb = vec3(0.25, 0.75, 0.5);
    const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtSpecParam albedo = pbrt_spec_param_rgb_albedo(nullptr, rgb);
    PbrtSpecParam daylight = pbrt_spec_param_named_str("stdillum-D65");
    PbrtSpecParam unknown = pbrt_spec_param_named_str("no-such-illuminant");
    EXPECT_TRUE(albedo.cs == cs && albedo.kind == PBRT_SP_RGB_ALBEDO);
    EXPECT_TRUE(daylight.kind == PBRT_SP_NAMED && pbrt_spec_param_max_value(&daylight) > 0);
    EXPECT_TRUE(unknown.kind == PBRT_SP_CONSTANT && pbrt_spec_param_max_value(&unknown) == 0);
    SampledSpectrum absorption = pbrt_rgb_albedo_sample(cs, rgb, &swl);
    SampledSpectrum emission = pbrt_named_spectrum_sample(daylight.named_id, &swl);
    EXPECT_TRUE(!pbrt_medium_is_emissive(nullptr));
    for (i32 i = 0; i < 3; ++i) {
        PbrtMedium medium;
        pbrt_medium_init_homogeneous(&medium, albedo, pbrt_spec_param_const(0.25), 2,
                                     i == 2 ? unknown : daylight, i == 1 ? 0 : 0.5, -0.25);
        EXPECT_TRUE(pbrt_medium_is_emissive(&medium) == (i == 0));
        PbrtMediumProps props = pbrt_medium_sample_point(&medium, vec3(3, 4, 5), &swl);
        EXPECT_TRUE(props.g == -0.25);
        for (i32 lane = 0; lane < 4; ++lane) {
            EXPECT_TRUE(props.sigma_a[lane] == 2 * absorption[lane]);
            EXPECT_TRUE(props.sigma_s[lane] == 0.5);
            EXPECT_TRUE(props.Le[lane] == (i == 0 ? emission[lane] * 0.5 : 0));
        }
        pbrt_medium_destroy(&medium);
    }
}

static void test_nvdb_single_absorption_emission(void) {
    CNanoVdbGrid *density = make_medium_grid(1, 0, 2, 0, false);
    CNanoVdbGrid *temp = make_medium_grid(1, 0, 1300, 0, false);
    EXPECT_TRUE(density && temp);
    if (!density || !temp) {
        c_nanovdb_free(density);
        c_nanovdb_free(temp);
        return;
    }
    PbrtMedium med = {};
    bool ok = pbrt_medium_init_nanovdb(&med, xf_identity(), density, true, temp, true,
        pbrt_spec_param_const(1), pbrt_spec_param_const(0), 1, 0, 4, 100, 2);
    EXPECT_TRUE(ok && pbrt_medium_is_emissive(&med));
    if (!ok) return;
    // u=0 fixes the first event at the ray origin. Pure absorption has unit probability.
    Ray ray = ray_make(vec3(2, 2, 2), vec3(1, 0, 0), 0, 0);
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    SampledSpectrum bb = pbrt_blackbody_sample(2400, true, &swl);
    const SampledSpectrum initial = spec_splat(PBRT_F(0.25));
    const SampledSpectrum weight = spec_make(1, 2, 4, 8);
    // Density cancels the majorant, leaving Le_scale / average(r_u) = 4 / 2.
    const SampledSpectrum expected = initial + weight * spec_splat(2) * bb;
    PbrtRNG after = pbrt_rng_make(1, 2);
    (void)pbrt_rng_float(&after);
    (void)pbrt_rng_float(&after);
    for (int i = 0; i < 3; ++i) {
        PbrtRNG rng = pbrt_rng_make(1, 2);
        SampledSpectrum L = initial, beta = weight, ru = spec_splat(2), rl = spec_splat(1);
        if (i == 2) beta[3] = PBRT_INF;
        SampledSpectrum tr, ss;
        Vec3f p;
        Float g;
        PbrtNvdbStepStatus status = pbrt_nvdb_sample_t_maj_volpath(&med, ray, 1, 0, &rng, &swl,
            nullptr, nullptr, i == 1 ? 1 : 0, 1, &L, &beta, &ru, &rl, &tr, &p, &ss, &g);
        EXPECT_TRUE(status == PBRT_NVDB_STEP_TERMINATED && rng.state == after.state);
        // At max depth or with a nonfinite lane the whole contribution must be skipped.
        for (int ch = 0; ch < 4; ++ch) {
            EXPECT_TRUE(expected[ch] > initial[ch]);
            EXPECT_TRUE(L[ch] == (i == 0 ? expected[ch] : initial[ch]));
        }
    }
    pbrt_medium_destroy(&med);
}

static void test_clipped_area_light_sampling(void) {
    const Transform xf = xf_translate(vec3(0, 0, 4));
    const PbrtLightShape shapes[] = {
        pbrt_lshape_sphere(xf, 1, 0, 1, 90, false),
        pbrt_lshape_disk(xf, 0, 1, PBRT_F(0.5), 90, false),
        pbrt_lshape_sphere(xf, 1, 0, 0, 360, false),
        pbrt_lshape_disk(xf, 0, 1, 1, 360, false),
    };
    const SampledWavelengths swl = make_fixed_swl(PBRT_F(0.5));
    const PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0);
    const Vec3f axis = vec3(0, 0, 1);
    const Vec2f u = vec2(PBRT_F(0.625), PBRT_F(0.5));
    for (int i = 0; i < 4; ++i) {
        PbrtLight light;
        pbrt_light_init_diffuse_area(&light, xf, shapes[i], pbrt_spec_param_const(1),
                                     nullptr, false, nullptr, 1, true, -1, false, -1);
        if (i >= 2) {
            EXPECT_TRUE(!pbrt_light_sample_li(&light, ctx, u, &swl, false, nullptr, nullptr).valid);
            EXPECT_TRUE(!pbrt_light_sample_le(&light, u, u, &swl, 0, nullptr, nullptr).valid);
            EXPECT_TRUE(pbrt_light_pdf_li(&light, ctx, axis, false) == 0);
            Float pos, dir;
            pbrt_light_pdf_le_pos(&light, vec3(0, 0, 4), axis, u, axis, &pos, &dir);
            EXPECT_TRUE(pos == 0);
            EXPECT_NEAR_F64(dir, 0.5 / PBRT_PI, 1e-6);
            pbrt_light_destroy(&light);
            continue;
        }
        for (int side = 0; side < 2; ++side) {
            Vec2f u_dir = vec2(side ? PBRT_F(0.75) : PBRT_F(0.25), PBRT_F(0.5));
            PbrtLightLeSample le = pbrt_light_sample_le(&light, u, u_dir, &swl, 0, nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.has_surface_normal && le.L[0] == 1);
            EXPECT_NEAR_F64(v3_dot(le.n_light, le.ray.d), side ? -1 : 1, 1e-6);
            EXPECT_NEAR_F64(le.pdf_pos, 1 / shapes[i].area, 1e-6);
            EXPECT_NEAR_F64(le.pdf_dir, 0.5 / PBRT_PI, 1e-6);
            Float pos, dir;
            pbrt_light_pdf_le_pos(&light, le.p_light, le.n_light, le.uv_light, le.ray.d, &pos, &dir);
            EXPECT_NEAR_F64(pos, le.pdf_pos, 1e-6);
            EXPECT_NEAR_F64(dir, le.pdf_dir, 1e-6);
        }
        if (i == 0) {
            // Only one azimuth reaches the far quarter. Its density stays
            // that of the original cone, without conditioning on acceptance.
            PbrtSphere full = pbrt_sphere_make(xf, false, 1, -1, 1, 360);
            const PbrtShapeSampleContext sc = {};
            for (int j = 0; j < 4; ++j) {
                Vec2f v = vec2(PBRT_F(0.25), (j + PBRT_F(0.5)) / 4);
                PbrtShapeSample proposal = pbrt_sphere_sample_from_ctx(&full, &sc, v);
                Vec3f wi = v3_norm(proposal.p);
                PbrtLightLiSample li = pbrt_light_sample_li(&light, ctx, v, &swl, false, nullptr, nullptr);
                EXPECT_TRUE(proposal.valid && li.valid == (j == 2));
                Float pdf = pbrt_light_pdf_li(&light, ctx, wi, false);
                if (j != 2) {
                    EXPECT_TRUE(pdf == 0);
                    continue;
                }
                EXPECT_TRUE(li.p_light.z > 4 && li.p_light.x > 0 && li.p_light.y > 0);
                EXPECT_NEAR_F64(v3_dist(li.wi, wi), 0, 2e-6);
                EXPECT_NEAR_F64(li.pdf, proposal.pdf, 1e-6);
                EXPECT_NEAR_F64(pdf, li.pdf, 1e-5);
                EXPECT_NEAR_F64(pbrt_light_pdf_li(&light, ctx, li.wi, false), li.pdf, 1e-5);
            }
        } else {
            EXPECT_TRUE(pbrt_light_pdf_li(&light, ctx, axis, false) == 0);
            PbrtLightLiSample li = pbrt_light_sample_li(&light, ctx, u, &swl, false, nullptr, nullptr);
            EXPECT_TRUE(li.valid);
            const Float d2 = PBRT_F(16.0) + PBRT_F(23.0) / 32;
            EXPECT_NEAR_F64(li.pdf, d2 * cf_sqrt(d2) / (4 * shapes[i].area), 1e-5);
            EXPECT_NEAR_F64(pbrt_light_pdf_li(&light, ctx, li.wi, false), li.pdf, 1e-5);
        }
        pbrt_light_destroy(&light);
    }
}

static Float area_test_alpha(void *ctx, i32 tex_id, Vec2f uv, i32 face) {
    (void)uv;
    EXPECT_TRUE(tex_id == 5 && face == 17);
    return *(const Float *)ctx;
}

static void test_area_alpha_samples_and_pdfs(void) {
    SampledWavelengths swl = make_fixed_swl(PBRT_F(0.25));
    PbrtLightShape tri = pbrt_lshape_triangle(vec3(0, 0, 2), vec3(2, 0, 2), vec3(0, 2, 2),
                                              nullptr, nullptr, 17, false);
    PbrtLight light;
    pbrt_light_init_diffuse_area(&light, xf_identity(), tri, pbrt_spec_param_const(2),
                                 nullptr, false, nullptr, 1, false, 5, false, -1);
    const Vec2f u[] = {vec2(0.375, 0.375), vec2(0.5, 0.875)};
    const Vec3f p[] = {vec3(0.375, 1.25, 2), vec3(1.25, 0.25, 2)};
    const Vec3f n = vec3(0, 0, 1);
    // v4 HashFloat(Point3f) at the exact surface positions, before ray offset.
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float threshold[] = {0x1.1c7c728p-4, 0x1.88e45222p-1};
#else
    const Float threshold[] = {0x1.8c0dfp-2f, 0x1.6a1a86p-1f};
#endif
    for (i32 i = 0; i < 2; ++i) {
        // The distant receiver forces area sampling, with a vertical
        // connection of length 128 and solid-angle density 128^2 / 2.
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(v3_add(p[i], vec3(0, 0, 128)), 0);
        EXPECT_TRUE(pbrt_light_pdf_li(&light, ctx, v3_neg(n), false) == 8192);
        Float values[] = {0, 1, 0.5, threshold[i], pbrt_next_float_down(threshold[i])};
        const bool accepted[] = {false, true, i == 0, true, false};
        for (usize j = 0; j < ARRAY_LEN(values); ++j) {
            PbrtLightLeSample le = pbrt_light_sample_le(&light, u[i], vec2(0.5, 0.5), &swl, 0,
                                                         area_test_alpha, &values[j]);
            EXPECT_TRUE(le.valid == accepted[j]);
            if (le.valid) {
                EXPECT_TRUE(le.p_light.x == p[i].x && le.p_light.y == p[i].y && le.p_light.z == 2);
                EXPECT_TRUE(le.pdf_pos == 0.5 && le.pdf_dir == PBRT_INV_PI);
                EXPECT_TRUE(le.L[0] == 2);
            }
            PbrtLightLiSample li = pbrt_light_sample_li(&light, ctx, u[i], &swl, false,
                                                         area_test_alpha, &values[j]);
            EXPECT_TRUE(li.valid == accepted[j]);
            if (li.valid) {
                EXPECT_TRUE(v3_dist_sq(li.p_light, p[i]) == 0 && li.wi.z == -1);
                EXPECT_TRUE(li.pdf == 8192 && li.L[0] == 2);
            }
            SampledSpectrum L = pbrt_light_l_area(&light, p[i], n, vec2(0, 0), n, &swl,
                                                  area_test_alpha, &values[j]);
            EXPECT_TRUE(accepted[j] ? L[0] == 2 : spec_is_zero(L));
        }
        Float pos, dir;
        pbrt_light_pdf_le_pos(&light, p[i], n, vec2(0, 0), n, &pos, &dir);
        EXPECT_TRUE(pos == 0.5 && dir == PBRT_INV_PI);
    }
    Float half = PBRT_F(0.5);
    for (int negative = 0; negative < 2; ++negative) {
        Vec3f q = vec3(negative ? -0.0 : 0.0, 0, 2);
        SampledSpectrum L = pbrt_light_l_area(&light, q, n, vec2(0, 0), n, &swl, area_test_alpha, &half);
        EXPECT_TRUE(negative ? L[0] == 2 : spec_is_zero(L));
    }
    pbrt_light_destroy(&light);
}

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    (void)argc;
    (void)argv;
    c_printf("=== Media & Lights Test Suite ===\n");

    TEST_RUN(area_alpha_samples_and_pdfs);
    TEST_RUN(clipped_area_light_sampling);
    TEST_RUN(nvdb_single_absorption_emission);
    TEST_RUN(medium_spectral_absorption_and_emission);
    TEST_RUN(deep_light_pmf_intervals);
    TEST_RUN(infinite_emission_transformed_direction);
    TEST_RUN(direction_cone_identity_and_opposites);
    TEST_RUN(fog_spectra);
    TEST_RUN(homogeneous_medium);
    TEST_RUN(cloud_medium);
    TEST_RUN(uniform_grid_medium);
    TEST_RUN(grid_boundary_and_ray_inverse);
    TEST_RUN(emitter_normal_cones);
    TEST_RUN(nanovdb_disk_equal_area_and_light_parity);
    TEST_RUN(nvdb_dda_positive_and_negative_rays);
    TEST_RUN(rgb_grid_medium);
    TEST_RUN(nanovdb_bunny_cloud);
    TEST_RUN(nanovdb_explosion_fire);
    TEST_RUN(majorant_scatter_position);
    TEST_RUN(majorant_extreme_directions);
    TEST_RUN(nvdb_translated_maps);
    TEST_RUN(nvdb_cell_boundaries);
    TEST_RUN(exponential_support);
    TEST_RUN(exponential_rounding);
    TEST_RUN(majorant_float_events);
    TEST_RUN(ratio_tracking_535_guards);

    TEST_RUN(point_distant_spot_lights);
    TEST_RUN(portal_blackbody_xyz);
    TEST_RUN(infinite_image_illuminance);
    TEST_RUN(image_light_normalization);
    TEST_RUN(byte_light_radiance);
    TEST_RUN(point_light_scale_order);
    TEST_RUN(image_emission_directions);
    TEST_RUN(projection_goniometric_lights);
    TEST_RUN(triangle_area_density);
    TEST_RUN(light_disk_pdf);
    TEST_RUN(uniform_infinite_light);
    TEST_RUN(image_infinite_rounded_uv);
    TEST_RUN(image_infinite_pdf_direction);
    TEST_RUN(image_infinite_light_real_exr);
    TEST_RUN(portal_window_precision);
    TEST_RUN(portal_grid_coordinates);
    TEST_RUN(portal_conditional_column);
    TEST_RUN(portal_thin_integral);
    TEST_RUN(portal_sparse_cdf);
    TEST_RUN(portal_window_endpoints);
    TEST_RUN(portal_sample_edges);
    TEST_RUN(portal_narrow_window);
    TEST_RUN(portal_emission_support);
    TEST_RUN(portal_distant_aperture_edges);
    TEST_RUN(portal_emission_density);
    TEST_RUN(portal_image_infinite_light);
    TEST_RUN(triangle_medium_vertex);
    TEST_RUN(curved_area_light_rounding);
    TEST_RUN(patch_light_rounding);
    TEST_RUN(bilinear_emission_channels);
    TEST_RUN(area_emission_pdf);
    TEST_RUN(diffuse_area_lights);
    TEST_RUN(light_tree_directional_pdf);
    TEST_RUN(light_tree_single_leaf);
    TEST_RUN(infinite_group_pmf);
    TEST_RUN(light_samplers);
    TEST_RUN(light_tree_intervals);
    TEST_RUN(deep_light_trails);
    TEST_RUN(achromatic_spectrum);
    TEST_RUN(iss45_49_lights_and_erfinv);
    TEST_RUN(nvdb_specialized_tracking_stencil);
    TEST_RUN(iss64_nvdb_specialized_tracking);

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed ? 1 : 0;
}
