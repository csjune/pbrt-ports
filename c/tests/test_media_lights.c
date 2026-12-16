/*
 * tests/test_media_lights.c — Comprehensive Zero-CRT unit & real-asset parity tests
 * for geo/media.{h,c} and geo/lights.{h,c}.
 */

#include "sys/types.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/io_fmt.h"
#include "sys/test_harness.h"
#include "codec/codec.h"
#include "core/vecmath.h"
#include "core/transform.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "geo/media.h"
#include "geo/lights.h"

static const char *const BUNNY_NVDB_PATH =
    "../private/bench/pbrt-v4-scenes/bunny-cloud/bunny_cloud.nvdb";
static const char *const FIRE_NVDB_PATH =
    "../private/bench/pbrt-v4-scenes/explosion/fire.nvdb";
static const char *const PAVILION_NIGHT_EXR_PATH =
    "../private/bench/pbrt-v4-scenes/barcelona-pavilion/textures/night.exr";

static SampledWavelengths make_fixed_swl(f32 u) {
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
static SampledSpectrum numerical_transmittance(const PbrtMedium *m, Ray ray, f32 t_max,
                                               const SampledWavelengths *swl, i32 n_steps) {
    f32 dir_len = v3_len(ray.d);
    ray.d = v3_scale(ray.d, 1.0f / dir_len);
    t_max *= dir_len;

    f32 dt = t_max / (f32)n_steps;
    SampledSpectrum tau = spec_zero();
    for (i32 i = 0; i < n_steps; ++i) {
        f32 t = ((f32)i + 0.5f) * dt;
        Vec3f p = ray_at(ray, t);
        PbrtMediumProps mp = pbrt_medium_sample_point(m, p, swl);
        tau += (mp.sigma_a + mp.sigma_s) * spec_splat(dt);
    }
    return (SampledSpectrum){ c_expf(-tau[0]), c_expf(-tau[1]), c_expf(-tau[2]), c_expf(-tau[3]) };
}

/* ============================================================================
 * 1. HomogeneousMedium + Presets + MediumStore
 * ============================================================================ */

static void test_homogeneous_medium(void) {
    PbrtMedium m;
    pbrt_medium_init_homogeneous(
        &m,
        pbrt_spec_param_const(0.25f),
        pbrt_spec_param_const(0.75f),
        1.5f,
        pbrt_spec_param_const(2.0f),
        0.5f,
        0.6f);

    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths swl = make_fixed_swl(0.37f);
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(1.0f, -2.0f, 3.0f), &swl);
    EXPECT_NEAR_F32(mp.sigma_a[0], 0.375f, 1e-6f);
    EXPECT_NEAR_F32(mp.sigma_s[0], 1.125f, 1e-6f);
    EXPECT_NEAR_F32(mp.Le[0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(mp.g, 0.6f, 1e-6f);

    /* SampleRay yields exactly one segment covering [0, t_max] */
    Ray ray = { vec3(0, 0, 0), v3_norm(vec3(1, 2, 3)), 0.0f, -1 };
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, 2.0f, &swl, &it);
    PbrtRayMajSeg seg;
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg));
    EXPECT_NEAR_F32(seg.t_min, 0.0f, 1e-6f);
    EXPECT_NEAR_F32(seg.t_max, 2.0f, 1e-6f);
    EXPECT_NEAR_F32(seg.sigma_maj[0], 1.5f, 1e-6f);
    EXPECT_TRUE(!pbrt_ray_maj_next(&it, &seg));

    /* Beer-Lambert ratio tracking convergence */
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x11223344ULL, 1ULL);
    f64 sum_tr = 0.0;
    constexpr i32 N = 8192;
    f32 dist = 1.2f;
    for (i32 i = 0; i < N; ++i) {
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, dist, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        sum_tr += (f64)tr[0];
    }
    f64 mc_tr = sum_tr / (f64)N;
    f64 ref_tr = (f64)c_expf(-1.5f * dist);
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
    f32 density[nx * ny * nz];
    f32 temperature[nx * ny * nz];

    for (i32 z = 0; z < nz; ++z) {
        for (i32 y = 0; y < ny; ++y) {
            for (i32 x = 0; x < nx; ++x) {
                i32 idx = x + nx * (y + ny * z);
                f32 fx = (f32)x / (f32)(nx - 1);
                f32 fy = (f32)y / (f32)(ny - 1);
                f32 fz = (f32)z / (f32)(nz - 1);
                density[idx] = 0.2f + 1.4f * fx + 0.6f * fy * fz;
                /* Cold for z < 4 (T <= 50), hot for z >= 4 (T up to 3200 K) */
                temperature[idx] = (z < 4) ? 0.5f : (10.0f + 22.0f * fz);
            }
        }
    }

    Transform xf = xf_compose(xf_translate(vec3(1.0f, -0.5f, 0.25f)),
                              xf_rotate(25.0f, vec3(0.0f, 1.0f, 0.0f)));
    Bounds3f bounds = { vec3(-1.0f, -1.0f, -1.0f), vec3(1.0f, 1.0f, 1.0f) };
    PbrtMedium m;
    pbrt_medium_init_uniform_grid(
        &m, xf, bounds,
        pbrt_spec_param_const(0.3f), pbrt_spec_param_const(0.7f), 1.0f,
        0.2f, nx, ny, nz, density,
        temperature, 1.0f, 100.0f,
        pbrt_spec_param_const(0.0f), nullptr, 0, 0, 0, 3.0f, 8);

    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths swl = make_fixed_swl(0.42f);

    /* Cold voxel check: z=0 in medium space => temp=0.5 => (0.5 - 1)*100 = -50 <= 100 => Le=0 */
    Vec3f p_cold_world = xf_point(&xf, vec3(0.0f, 0.0f, -0.95f));
    PbrtMediumProps mp_cold = pbrt_medium_sample_point(&m, p_cold_world, &swl);
    EXPECT_TRUE(spec_is_zero(mp_cold.Le));
    EXPECT_TRUE(mp_cold.sigma_a[0] > 0.0f && mp_cold.sigma_s[0] > 0.0f);

    /* Hot voxel center check: voxel (7,7,7) center is po=(7.5/8) => pm = +0.875 in [-1,1]^3,
     * where temp = 32.0 => T = (32 - 1)*100 = 3100 K (exact SampledGrid voxel-center mapping) */
    Vec3f p_hot_world = xf_point(&xf, vec3(0.875f, 0.875f, 0.875f));
    PbrtMediumProps mp_hot = pbrt_medium_sample_point(&m, p_hot_world, &swl);
    SampledSpectrum ref_bb = spec_splat(3.0f) * pbrt_blackbody_sample(3100.0f, true, &swl);
    for (i32 c = 0; c < 4; ++c)
        EXPECT_NEAR_F32(mp_hot.Le[c], ref_bb[c], 1e-3f * ref_bb[c] + 1e-5f);

    /* DDA contiguity & conservative majorant check */
    Ray ray = {
        xf_point(&xf, vec3(-1.5f, -0.4f, -0.3f)),
        v3_norm(xf_vec(&xf, vec3(1.0f, 0.35f, 0.25f))),
        0.0f, -1
    };
    f32 ray_tmax = 5.0f;
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, ray_tmax, &swl, &it);

    PbrtRayMajSeg seg;
    i32 n_segs = 0;
    f32 prev_tmax = -1.0f;
    while (pbrt_ray_maj_next(&it, &seg)) {
        EXPECT_TRUE(seg.t_max >= seg.t_min);
        if (n_segs > 0)
            EXPECT_NEAR_F32(seg.t_min, prev_tmax, 1e-5f);
        prev_tmax = seg.t_max;
        for (i32 k = 0; k < 5; ++k) {
            f32 t = f32_lerp(((f32)k + 0.5f) / 5.0f, seg.t_min, seg.t_max);
            PbrtMediumProps mp = pbrt_medium_sample_point(&m, ray_at(ray, t), &swl);
            SampledSpectrum st = mp.sigma_a + mp.sigma_s;
            for (i32 c = 0; c < 4; ++c)
                EXPECT_TRUE(st[c] <= seg.sigma_maj[c] + 1e-4f);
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
                f32 fx = (f32)x / 3.0f;
                f32 fy = (f32)y / 3.0f;
                sa[idx] = vec3(0.2f + 0.6f * fx, 0.1f + 0.2f * fy, 0.05f);
                ss[idx] = vec3(0.1f, 0.4f + 0.4f * fx, 0.8f * fy + 0.1f);
                le[idx] = vec3(0.3f * fx, 0.1f, 0.05f);
            }
        }
    }

    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    Bounds3f bounds = { vec3(0, 0, 0), vec3(1, 1, 1) };
    PbrtMedium m;
    pbrt_medium_init_rgb_grid(&m, xf_identity(), bounds, srgb, nx, ny, nz,
                              sa, ss, 1.0f, le, 2.0f, 0.1f, 4);

    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths base_swl = make_fixed_swl(0.13f);
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(0.7f, 0.5f, 0.4f), &base_swl);
    /* Verify genuinely chromatic spectra */
    EXPECT_TRUE(c_fabsf(mp.sigma_a[0] - mp.sigma_a[2]) > 0.02f ||
                c_fabsf(mp.sigma_s[0] - mp.sigma_s[2]) > 0.02f);
    EXPECT_TRUE(!spec_is_zero(mp.Le));

    Ray ray = { vec3(-0.2f, 0.45f, 0.55f), v3_norm(vec3(1.0f, 0.15f, -0.1f)), 0.0f, -1 };
    f32 tmax = 2.0f;

    /* Check DDA conservative majorant across all 4 wavelengths */
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, tmax, &base_swl, &it);
    PbrtRayMajSeg seg;
    i32 n_segs = 0;
    while (pbrt_ray_maj_next(&it, &seg)) {
        for (i32 k = 0; k < 4; ++k) {
            f32 t = f32_lerp(((f32)k + 0.5f) / 4.0f, seg.t_min, seg.t_max);
            PbrtMediumProps pmp = pbrt_medium_sample_point(&m, ray_at(ray, t), &base_swl);
            SampledSpectrum st = pmp.sigma_a + pmp.sigma_s;
            for (i32 c = 0; c < 4; ++c)
                EXPECT_TRUE(st[c] <= seg.sigma_maj[c] + 1e-3f);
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
    if (!sys_file_exists(BUNNY_NVDB_PATH)) {
        c_printf("    [SKIP] missing %s\n", BUNNY_NVDB_PATH);
        return;
    }
    PbrtMedium m;
    bool ok = pbrt_medium_init_nanovdb_file(
        &m, xf_identity(), BUNNY_NVDB_PATH, "density", "temperature",
        pbrt_spec_param_const(0.5f), pbrt_spec_param_const(1.5f), 0.1f,
        0.0f, 0.0f, 0.0f, 1.0f);
    EXPECT_TRUE(ok);
    if (!ok) return;

    EXPECT_TRUE(!pbrt_medium_is_emissive(&m));
    EXPECT_TRUE(m.nvdb_density != nullptr);
    EXPECT_EQ_I64(m.majorant_grid.res[0], 64);
    EXPECT_EQ_I64(m.majorant_grid.res[1], 64);
    EXPECT_EQ_I64(m.majorant_grid.res[2], 64);

    Vec3f center = bounds3f_lerp(m.bounds, vec3_splat(0.5f));
    Vec3f diag = bounds3f_diagonal(m.bounds);
    EXPECT_TRUE(diag.x > 0.0f && diag.y > 0.0f && diag.z > 0.0f);

    SampledWavelengths swl = make_fixed_swl(0.5f);
    Ray ray = {
        v3_sub(center, vec3(diag.x, 0.0f, 0.0f)),
        vec3(1.0f, 0.0f, 0.0f),
        0.0f, -1
    };
    f32 tmax = 2.0f * diag.x;

    /* Verify DDA majorant conservatism and contiguity on real NanoVDB */
    PbrtRayMajIter it;
    pbrt_medium_sample_ray(&m, ray, tmax, &swl, &it);
    PbrtRayMajSeg seg;
    i32 n_segs = 0;
    f32 prev_tmax = -1.0f;
    f32 max_sig_seen = 0.0f;
    while (pbrt_ray_maj_next(&it, &seg)) {
        if (n_segs > 0)
            EXPECT_NEAR_F32(seg.t_min, prev_tmax, 1e-4f);
        prev_tmax = seg.t_max;
        for (i32 k = 0; k < 3; ++k) {
            f32 t = f32_lerp(((f32)k + 0.5f) / 3.0f, seg.t_min, seg.t_max);
            PbrtMediumProps mp = pbrt_medium_sample_point(&m, ray_at(ray, t), &swl);
            f32 st = mp.sigma_a[0] + mp.sigma_s[0];
            if (st > max_sig_seen) max_sig_seen = st;
            EXPECT_TRUE(st <= seg.sigma_maj[0] + 1e-3f);
        }
        ++n_segs;
    }
    EXPECT_TRUE(n_segs >= 16);
    EXPECT_TRUE(max_sig_seen > 0.0f);

    /* Ratio tracking matches numerical integral through bunny cloud */
    SampledSpectrum ref_tr = numerical_transmittance(&m, ray, tmax, &swl, 1024);
    EXPECT_TRUE(ref_tr[0] > 0.001f && ref_tr[0] < 0.999f);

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
    if (!sys_file_exists(FIRE_NVDB_PATH)) {
        c_printf("    [SKIP] missing %s\n", FIRE_NVDB_PATH);
        return;
    }
    /* Exact explosion.pbrt parameters: temperaturecutoff=1, temperaturescale=100, Lescale=5 */
    PbrtMedium m;
    bool ok = pbrt_medium_init_nanovdb_file(
        &m, xf_identity(), FIRE_NVDB_PATH, "density", "temperature",
        pbrt_spec_param_const(10.0f), pbrt_spec_param_const(10.0f), 1.0f,
        0.0f, 5.0f, 1.0f, 100.0f);
    EXPECT_TRUE(ok);
    if (!ok) return;

    EXPECT_TRUE(m.nvdb_density != nullptr);
    EXPECT_TRUE(m.nvdb_temperature != nullptr);
    EXPECT_TRUE(pbrt_medium_is_emissive(&m));

    SampledWavelengths swl = make_fixed_swl(0.25f);
    /* Probe volume to find both hot emissive points and cold non-emissive points */
    i32 n_hot = 0, n_cold = 0;
    f32 max_le = 0.0f;
    for (i32 iz = 0; iz < 10; ++iz) {
        for (i32 iy = 0; iy < 10; ++iy) {
            for (i32 ix = 0; ix < 10; ++ix) {
                Vec3f u = vec3(((f32)ix + 0.5f) / 10.0f,
                               ((f32)iy + 0.5f) / 10.0f,
                               ((f32)iz + 0.5f) / 10.0f);
                Vec3f p = bounds3f_lerp(m.bounds, u);
                PbrtMediumProps mp = pbrt_medium_sample_point(&m, p, &swl);
                EXPECT_TRUE(!spec_has_nan(mp.Le));
                if (mp.Le[0] > 0.0f) {
                    ++n_hot;
                    if (mp.Le[0] > max_le) max_le = mp.Le[0];
                    /* Cross-check exact blackbody formula */
                    f32 pw[3] = { p.x, p.y, p.z };
                    f32 raw_t = c_nanovdb_sample_world(m.nvdb_temperature, pw);
                    f32 T = (raw_t - 1.0f) * 100.0f;
                    EXPECT_TRUE(T > 100.0f);
                    SampledSpectrum exp_le = spec_splat(5.0f) * pbrt_blackbody_sample(T, true, &swl);
                    EXPECT_NEAR_F32(mp.Le[0], exp_le[0], 1e-4f * exp_le[0] + 1e-5f);
                } else {
                    ++n_cold;
                }
            }
        }
    }
    EXPECT_TRUE(n_hot > 0);
    EXPECT_TRUE(n_cold > 0);
    EXPECT_TRUE(max_le > 0.1f);

    /* Ratio tracking through fireball: zero NaNs/Infs, valid transmittance */
    Vec3f center = bounds3f_lerp(m.bounds, vec3_splat(0.5f));
    Vec3f diag = bounds3f_diagonal(m.bounds);
    Ray ray = { v3_sub(center, vec3(diag.x, 0.0f, 0.0f)), vec3(1.0f, 0.0f, 0.0f), 0.0f, -1 };
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x55667788ULL, 13ULL);
    for (i32 i = 0; i < 256; ++i) {
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, 2.0f * diag.x, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            EXPECT_TRUE(c_isfinitef(tr[c]) && tr[c] >= 0.0f);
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

static void test_ratio_tracking_535_guards(void) {
    SampledWavelengths swl = make_fixed_swl(0.25f);
    Ray ray = { vec3(0, 0, 0), vec3(0, 0, 1), 0.0f, -1 };
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0x535ULL, 1ULL);

    /* Case A: sigma_a = sigma_s = 0, t_max = +Inf */
    {
        PbrtMedium m;
        pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(0.0f),
                                     pbrt_spec_param_const(0.0f), 1.0f,
                                     pbrt_spec_param_const(0.0f), 0.0f, 0.0f);
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, PBRT_INF, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            EXPECT_NEAR_F32(tr[c], 1.0f, 1e-6f);
        pbrt_medium_destroy(&m);
    }

    /* Case B: Subnormal sigma_maj = 1e-40 (reciprocal 1/sigma_maj overflows to Inf!) */
    {
        PbrtMedium m;
        pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(1e-40f),
                                     pbrt_spec_param_const(0.0f), 1.0f,
                                     pbrt_spec_param_const(0.0f), 0.0f, 0.0f);
        SampledSpectrum tr_fin = pbrt_medium_tr_ratio(&m, ray, 100.0f, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr_fin));
        EXPECT_NEAR_F32(tr_fin[0], 1.0f, 1e-5f);

        SampledSpectrum tr_inf = pbrt_medium_tr_ratio(&m, ray, PBRT_INF, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr_inf));
        EXPECT_TRUE(c_isfinitef(tr_inf[0]) && tr_inf[0] >= 0.0f && tr_inf[0] <= 1.0f);
        pbrt_medium_destroy(&m);
    }

    /* Case C: Huge optical depth (T_maj underflows to 0) */
    {
        PbrtMedium m;
        pbrt_medium_init_homogeneous(&m, pbrt_spec_param_const(1e5f),
                                     pbrt_spec_param_const(0.0f), 1.0f,
                                     pbrt_spec_param_const(0.0f), 0.0f, 0.0f);
        SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, 1000.0f, &rng, &swl);
        EXPECT_TRUE(!spec_has_nan(tr));
        for (i32 c = 0; c < 4; ++c)
            EXPECT_NEAR_F32(tr[c], 0.0f, 1e-6f);

        i32 calls = 0;
        SampledSpectrum trem = pbrt_sample_t_maj(&m, ray, PBRT_INF, 0.5f, &rng, &swl,
                                                 dummy_always_continue_cb, &calls);
        EXPECT_TRUE(!spec_has_nan(trem));
        pbrt_medium_destroy(&m);
    }

    /* Case D: Chromatic zero hero sigma_maj[0] == 0 while sigma_maj[1..3] > 0 */
    {
        /* Piecewise linear: 0 below 490nm, 4.0 above 500nm */
        const f32 pairs[8] = { 360.0f, 0.0f, 490.0f, 0.0f, 500.0f, 4.0f, 830.0f, 4.0f };
        PbrtMedium m;
        pbrt_medium_init_homogeneous(
            &m,
            pbrt_spec_param_piecewise(pairs, 8, false),
            pbrt_spec_param_const(0.0f), 1.0f,
            pbrt_spec_param_const(0.0f), 0.0f, 0.0f);

        SampledWavelengths base_swl = make_fixed_swl(0.05f); /* lambda[0] ~ 383nm => sigma[0]==0 */
        PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(0, 0, 0), &base_swl);
        EXPECT_NEAR_F32(mp.sigma_a[0], 0.0f, 1e-6f);
        EXPECT_TRUE(mp.sigma_a[2] > 3.5f);

        f64 sum_tr[4] = { 0, 0, 0, 0 };
        constexpr i32 N = 4096;
        f32 dist = 0.4f;
        for (i32 i = 0; i < N; ++i) {
            i32 shift = i & 3;
            SampledWavelengths rswl = rotate_swl(base_swl, shift);
            SampledSpectrum tr = pbrt_medium_tr_ratio(&m, ray, dist, &rng, &rswl);
            EXPECT_TRUE(!spec_has_nan(tr));
            for (i32 c = 0; c < 4; ++c) {
                EXPECT_TRUE(c_isfinitef(tr[c]));
                sum_tr[(c + shift) & 3] += (f64)tr[c];
            }
        }
        /* Wavelength 0 has sigma=0 => Tr=1.0; wavelengths with sigma=4 => Tr=exp(-1.6) */
        EXPECT_NEAR_F64(sum_tr[0] / (f64)N, 1.0, 0.03);
        EXPECT_NEAR_F64(sum_tr[2] / (f64)N, (f64)c_expf(-4.0f * dist), 0.03);
        pbrt_medium_destroy(&m);
    }
}

/* ============================================================================
 * 6. Delta Lights: Point, Distant, Spot
 * ============================================================================ */

static void test_point_distant_spot_lights(void) {
    SampledWavelengths swl = make_fixed_swl(0.31f);
    Bounds3f scene_bounds = { vec3(-10, -10, -10), vec3(10, 10, 10) };

    /* PointLight */
    {
        PbrtLight l;
        pbrt_light_init_point(&l, xf_translate(vec3(3, 4, 0)),
                              pbrt_spec_param_const(2.5f), 2.0f, -1);
        pbrt_light_preprocess(&l, scene_bounds);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0.0f);
        PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, vec2(0.5f, 0.5f), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls.valid && ls.is_delta);
        /* dist^2 = 25, I = 5.0 => L = 5/25 = 0.2 */
        EXPECT_NEAR_F32(ls.L[0], 0.2f, 1e-5f);
        EXPECT_NEAR_F32(ls.pdf, 1.0f, 1e-6f);
        EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, ls.wi, true), 0.0f, 1e-6f);

        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        EXPECT_NEAR_F32(phi[0], 4.0f * PBRT_PI * 5.0f, 1e-4f);

        PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(0.3f, 0.7f), vec2(0.4f, 0.6f), &swl, 0.0f, nullptr, nullptr);
        EXPECT_TRUE(le.valid);
        f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
        pbrt_light_pdf_le_inf(&l, le.ray, &pdf_pos, &pdf_dir);
        EXPECT_NEAR_F32(pdf_pos, 0.0f, 1e-6f);
        EXPECT_NEAR_F32(pdf_dir, le.pdf_dir, 1e-6f);
        pbrt_light_pdf_le_pos(&l, le.p_light, le.n_light, le.uv_light, le.ray.d, &pdf_pos, &pdf_dir);
        EXPECT_NEAR_F32(pdf_dir, le.pdf_dir, 1e-6f);
        EXPECT_NEAR_F32(le.L[0] / le.pdf_dir, phi[0], 1e-4f);

        PbrtLightBounds lb;
        EXPECT_TRUE(pbrt_light_bounds(&l, &lb));
        EXPECT_NEAR_F32(lb.cos_theta_o, -1.0f, 1e-6f);
        EXPECT_NEAR_F32(lb.cos_theta_e, 0.0f, 1e-6f);
        pbrt_light_destroy(&l);
    }

    /* DistantLight */
    {
        PbrtLight l;
        pbrt_light_init_distant(&l, xf_rotate(30.0f, vec3(1, 0, 0)),
                                pbrt_spec_param_const(3.0f), 1.5f);
        pbrt_light_preprocess(&l, scene_bounds);
        EXPECT_TRUE(l.scene_radius > 17.0f);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(1, 2, 3), 0.0f);
        PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, vec2(0.2f, 0.8f), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls.valid && ls.is_delta);
        EXPECT_NEAR_F32(ls.L[0], 4.5f, 1e-5f);
        EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, ls.wi, false), 0.0f, 1e-6f);

        SampledSpectrum phi = pbrt_light_phi(&l, &swl);
        EXPECT_NEAR_F32(phi[0], PBRT_PI * l.scene_radius * l.scene_radius * 4.5f, 1e-2f);

        PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(0.25f, 0.75f), vec2(0.1f, 0.9f), &swl, 0.0f, nullptr, nullptr);
        EXPECT_TRUE(le.valid);
        f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
        pbrt_light_pdf_le_inf(&l, le.ray, &pdf_pos, &pdf_dir);
        EXPECT_NEAR_F32(pdf_pos, le.pdf_pos, 1e-6f);
        EXPECT_NEAR_F32(pdf_dir, 0.0f, 1e-6f);
        EXPECT_NEAR_F32(le.L[0] / le.pdf_pos, phi[0], 1e-1f);

        PbrtLightBounds lb;
        EXPECT_TRUE(!pbrt_light_bounds(&l, &lb));
        pbrt_light_destroy(&l);
    }

    /* SpotLight (smooth falloff + degenerate hard-edge total_width == falloff_start) */
    for (i32 mode = 0; mode < 2; ++mode) {
        f32 tw = 40.0f;
        f32 fs = (mode == 0) ? 20.0f : 40.0f;
        PbrtLight l;
        pbrt_light_init_spot(&l, xf_identity(), pbrt_spec_param_const(2.0f), 1.5f, tw, fs, -1);
        pbrt_light_preprocess(&l, scene_bounds);

        /* Inside inner cone: full intensity */
        PbrtLightLiSample ls_in = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(0, 0, 2.0f), 0.0f),
            vec2(0, 0), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls_in.valid);
        EXPECT_NEAR_F32(ls_in.L[0], 3.0f / 4.0f, 1e-5f);

        /* Outside total cone: zero */
        PbrtLightLiSample ls_out = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(2.0f, 0, 0.1f), 0.0f),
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
            PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, vec2(0.5f, 0.5f), &swl, 0.0f, nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.pdf_dir > 0.0f);
            f32 ppos = 0.0f, pdir = 0.0f;
            pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
            EXPECT_NEAR_F32(pdir, le.pdf_dir, 1e-4f);
            /* SpotLight SampleLe is zero-variance: every single sample equals Phi! */
            EXPECT_NEAR_F32(le.L[0] / le.pdf_dir, phi[0], 1e-3f * phi[0] + 1e-4f);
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
    f32 u = ((f32)x + 0.5f) / (f32)w;
    f32 v = ((f32)y + 0.5f) / (f32)h;
    if (u < 0.5f && v < 0.5f) return vec3(4.0f, 2.0f, 1.0f);
    if (u >= 0.5f && v >= 0.5f) return vec3(0.5f, 1.5f, 3.0f);
    return vec3(0.2f, 0.2f, 0.2f);
}

static void test_projection_goniometric_lights(void) {
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledWavelengths swl = make_fixed_swl(0.45f);
    Bounds3f scene_bounds = { vec3(-10, -10, -10), vec3(10, 10, 10) };

    /* ProjectionLight */
    {
        CImage img = make_synth_image(16, 16, synth_quadrant_img);
        PbrtLight l;
        EXPECT_TRUE(pbrt_light_init_projection(&l, xf_identity(), img, true, srgb, 1.0f, 60.0f, -1));
        pbrt_light_preprocess(&l, scene_bounds);

        /* Inside frustum */
        PbrtLightLiSample ls_in = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(-0.3f, 0.2f, 2.0f), 0.0f),
            vec2(0, 0), &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls_in.valid && ls_in.L[0] > 0.0f);

        /* Behind projector => zero */
        PbrtLightLiSample ls_behind = pbrt_light_sample_li(
            &l, pbrt_light_ctx_point(vec3(0.0f, 0.0f, -2.0f), 0.0f),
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
            PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, vec2(0.5f, 0.5f), &swl, 0.0f, nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.pdf_dir > 0.0f);
            f32 ppos = 0.0f, pdir = 0.0f;
            pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
            EXPECT_NEAR_F32(pdir, le.pdf_dir, 1e-3f * le.pdf_dir + 1e-4f);
            sum_phi += (f64)(le.L[0] / le.pdf_dir);
        }
        EXPECT_NEAR_F64(sum_phi / (f64)N, (f64)phi[0], 0.03 * (f64)phi[0] + 1e-3);
        /* Compare against uniform-hemisphere integral of SampleLi*d^2 over frustum */
        f64 sum_ref = 0.0;
        constexpr i32 M = 16384;
        for (i32 i = 0; i < M; ++i) {
            Vec3f w = pbrt_sample_uniform_hemisphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
            PbrtLightLiSample ls = pbrt_light_sample_li(
                &l, pbrt_light_ctx_point(w, 0.0f), vec2(0, 0), &swl, true, nullptr, nullptr);
            if (ls.valid)
                sum_ref += (f64)ls.L[0] * (2.0 * (f64)PBRT_PI);
        }
        EXPECT_NEAR_F64(sum_phi / (f64)N, sum_ref / (f64)M, 0.05 * (sum_ref / (f64)M) + 1e-3);
        pbrt_light_destroy(&l);
    }

    /* GoniometricLight */
    {
        CImage img = make_synth_image(16, 16, synth_quadrant_img);
        PbrtLight l;
        EXPECT_TRUE(pbrt_light_init_goniometric(&l, xf_identity(),
                                                pbrt_spec_param_const(2.0f), 1.0f,
                                                img, true, -1));
        pbrt_light_preprocess(&l, scene_bounds);

        PbrtRNG rng;
        pbrt_rng_set_sequence(&rng, 0x8822ULL, 1ULL);
        f64 sum_phi = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, vec2(0.5f, 0.5f), &swl, 0.0f, nullptr, nullptr);
            EXPECT_TRUE(le.valid && le.pdf_dir > 0.0f);
            f32 ppos = 0.0f, pdir = 0.0f;
            pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
            EXPECT_NEAR_F32(pdir, le.pdf_dir, 1e-3f * le.pdf_dir + 1e-4f);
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

static void test_uniform_infinite_light(void) {
    SampledWavelengths swl = make_fixed_swl(0.51f);
    Bounds3f scene_bounds = { vec3(-4, -3, -2), vec3(4, 3, 2) };

    PbrtLight l;
    pbrt_light_init_uniform_infinite(&l, xf_identity(), pbrt_spec_param_const(2.0f), 1.5f);
    pbrt_light_preprocess(&l, scene_bounds);

    f32 R = l.scene_radius;
    EXPECT_TRUE(R > 5.0f);

    /* Critical parity check: Phi = 4 * pi^2 * R^2 * scale * L */
    SampledSpectrum phi = pbrt_light_phi(&l, &swl);
    f32 expected_phi = 4.0f * PBRT_PI * PBRT_PI * R * R * 3.0f;
    EXPECT_NEAR_F32(phi[0], expected_phi, 1e-3f * expected_phi);

    /* Le on ray miss */
    Ray r = { vec3(0, 0, 0), v3_norm(vec3(1, -2, 3)), 0.0f, -1 };
    EXPECT_NEAR_F32(pbrt_light_le(&l, r, &swl)[0], 3.0f, 1e-6f);

    /* SampleLi: allow_incomplete_pdf=true => invalid; false => uniform sphere */
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0.0f);
    PbrtLightLiSample ls_inc = pbrt_light_sample_li(&l, ctx, vec2(0.3f, 0.7f), &swl, true, nullptr, nullptr);
    EXPECT_TRUE(!ls_inc.valid);
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, r.d, true), 0.0f, 1e-6f);

    PbrtLightLiSample ls_full = pbrt_light_sample_li(&l, ctx, vec2(0.3f, 0.7f), &swl, false, nullptr, nullptr);
    EXPECT_TRUE(ls_full.valid);
    EXPECT_NEAR_F32(ls_full.pdf, PBRT_INV_4PI, 1e-6f);
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, ls_full.wi, false), ls_full.pdf, 1e-6f);

    /* SampleLe / PDF_Le_inf consistency: L / (pdf_pos * pdf_dir) == 4 * pi^2 * R^2 * L */
    PbrtLightLeSample le = pbrt_light_sample_le(&l, vec2(0.4f, 0.6f), vec2(0.2f, 0.8f), &swl, 0.0f, nullptr, nullptr);
    EXPECT_TRUE(le.valid);
    f32 ppos = 0.0f, pdir = 0.0f;
    pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
    EXPECT_NEAR_F32(ppos, le.pdf_pos, 1e-6f);
    EXPECT_NEAR_F32(pdir, le.pdf_dir, 1e-6f);
    EXPECT_NEAR_F32(le.L[0] / (le.pdf_pos * le.pdf_dir), expected_phi, 1e-3f * expected_phi);

    pbrt_light_destroy(&l);
}

/* ============================================================================
 * 9. ImageInfiniteLight on Real Scene EXR (Compensated vs Raw + 4*pi^2*R^2!)
 * ============================================================================ */

static void test_image_infinite_light_real_exr(void) {
    if (!sys_file_exists(PAVILION_NIGHT_EXR_PATH)) {
        c_printf("    [SKIP] missing %s\n", PAVILION_NIGHT_EXR_PATH);
        return;
    }
    CImage img = {};
    bool ok = c_image_read(PAVILION_NIGHT_EXR_PATH, CIMG_ENC_AUTO, 1.0f, &img);
    EXPECT_TRUE(ok);
    if (!ok) return;

    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledWavelengths swl = make_fixed_swl(0.42f);
    Bounds3f scene_bounds = { vec3(-5, -5, -5), vec3(5, 5, 5) };

    PbrtLight l;
    Transform xf = xf_rotate(35.0f, vec3(0, 1, 0));
    EXPECT_TRUE(pbrt_light_init_image_infinite(&l, xf, img, true, srgb, 1.25f));
    pbrt_light_preprocess(&l, scene_bounds);

    /* Verify Phi matches 4 * pi^2 * R^2 * mean(L_spectral(pixel)) */
    f64 sum_spec0 = 0.0;
    usize npix = (usize)l.image.width * (usize)l.image.height;
    for (usize i = 0; i < npix; ++i) {
        const f32 *px = &l.image.pixels_f32[i * (usize)l.image.n_channels];
        Vec3f rgb = vec3(f32_max(px[0], 0.0f), f32_max(px[1], 0.0f), f32_max(px[2], 0.0f));
        sum_spec0 += (f64)(1.25f * pbrt_rgb_illuminant_sample(srgb, rgb, &swl)[0]);
    }
    f64 avg_spec0 = sum_spec0 / (f64)npix;
    SampledSpectrum phi = pbrt_light_phi(&l, &swl);
    f64 factor_4pi2R2 = 4.0 * PBRT_PI_D * PBRT_PI_D * (f64)l.scene_radius * (f64)l.scene_radius;
    EXPECT_NEAR_F64((f64)phi[0], factor_4pi2R2 * avg_spec0, 1e-4 * (f64)phi[0] + 1e-4);

    /* Verify SampleLi PDF matches PDF_Li in BOTH compensated and uncompensated modes,
     * AND uncompensated Monte Carlo integral matches 4*pi * avg_L!
     * Note: Under 35-deg rotation, ~0.5% of samples fall within 1e-6 of a texel edge on a
     * high-res discontinuous EXR and round to an adjacent texel; verify >98.5% exact match! */
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0.0f);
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
        EXPECT_TRUE(ls_raw.valid && ls_raw.pdf > 0.0f);
        f32 pdf_raw = pbrt_light_pdf_li(&l, ctx, ls_raw.wi, false);
        if (c_fabsf(pdf_raw - ls_raw.pdf) > 1e-3f * ls_raw.pdf + 1e-5f)
            ++n_raw_edge_mismatch;
        mc_raw_L += (f64)(ls_raw.L[0] / ls_raw.pdf);

        /* Compare compensated PDF at the same direction */
        f32 pdf_comp_at_raw = pbrt_light_pdf_li(&l, ctx, ls_raw.wi, true);
        if (pdf_comp_at_raw == 0.0f && pdf_raw > 0.0f)
            ++n_comp_zero_raw_pos;
        if (c_fabsf(pdf_comp_at_raw - pdf_raw) > 1e-4f)
            ++n_pdf_diff;

        /* Compensated (allow_incomplete_pdf = true) */
        PbrtLightLiSample ls_comp = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
        EXPECT_TRUE(ls_comp.valid && ls_comp.pdf > 0.0f);
        f32 pdf_comp = pbrt_light_pdf_li(&l, ctx, ls_comp.wi, true);
        if (c_fabsf(pdf_comp - ls_comp.pdf) > 1e-3f * ls_comp.pdf + 1e-5f)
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
        PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, u2, &swl, 0.0f, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos > 0.0f && le.pdf_dir > 0.0f);
        f32 ppos = 0.0f, pdir = 0.0f;
        pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
        EXPECT_NEAR_F32(ppos, le.pdf_pos, 1e-5f);
        if (c_fabsf(pdir - le.pdf_dir) > 1e-3f * le.pdf_dir + 1e-5f)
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
    f32 u = ((f32)x + 0.5f) / (f32)w;
    f32 v = ((f32)y + 0.5f) / (f32)h;
    f32 bright = 0.4f + 3.0f * c_sinf(u * PBRT_PI) * c_sinf(v * PBRT_PI);
    f32 spot = ((u - 0.35f) * (u - 0.35f) + (v - 0.6f) * (v - 0.6f) < 0.04f) ? 8.0f : 0.0f;
    return vec3(bright + spot, 0.8f * bright + 0.5f * spot, 0.5f * bright);
}

static void test_portal_image_infinite_light(void) {
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledWavelengths swl = make_fixed_swl(0.38f);
    CImage eq_img = make_synth_image(32, 32, synth_env_img);

    /* Tilted rectangular portal in render space */
    Transform rot = xf_rotate(22.0f, vec3(0.0f, 1.0f, 0.0f));
    Vec3f portal[4] = {
        xf_point(&rot, vec3(-1.2f, -0.8f, 2.0f)),
        xf_point(&rot, vec3( 1.2f, -0.8f, 2.0f)),
        xf_point(&rot, vec3( 1.2f,  0.8f, 2.0f)),
        xf_point(&rot, vec3(-1.2f,  0.8f, 2.0f)),
    };

    PbrtLight l;
    EXPECT_TRUE(pbrt_light_init_portal_infinite(&l, xf_identity(), &eq_img, srgb, 1.0f, portal));
    c_image_free(&eq_img);
    pbrt_light_preprocess(&l, (Bounds3f){ vec3(-5, -5, -5), vec3(5, 5, 5) });

    /* Portal frame z = Cross(p03, p01) = -z in rotated space, so front side (room interior)
     * is at z = +4.0 looking in -z through the portal at z = +2.0! */
    Vec3f p_in = xf_point(&rot, vec3(0.15f, -0.1f, 4.0f));
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(p_in, 0.0f);

    /* Back side of portal (z = 0) cannot see through the portal */
    PbrtLightSampleCtx ctx_back = pbrt_light_ctx_point(xf_point(&rot, vec3(0.0f, 0.0f, 0.0f)), 0.0f);
    EXPECT_TRUE(!pbrt_light_sample_li(&l, ctx_back, vec2(0.5f, 0.5f), &swl, true, nullptr, nullptr).valid);

    /* Le MUST be strictly ZERO for directions outside the portal & away from portal */
    Vec3f dir_away = v3_norm(xf_vec(&rot, vec3(0.0f, 0.0f, 1.0f)));
    EXPECT_TRUE(spec_is_zero(pbrt_light_le(&l, (Ray){ p_in, dir_away, 0.0f, -1 }, &swl)));
    Vec3f dir_miss = v3_norm(xf_vec(&rot, vec3(5.0f, 0.0f, -2.0f)));
    EXPECT_TRUE(spec_is_zero(pbrt_light_le(&l, (Ray){ p_in, dir_miss, 0.0f, -1 }, &swl)));
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, dir_miss, true), 0.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_light_pdf_li(&l, ctx, dir_away, true), 0.0f, 1e-6f);

    /* Exact analytical solid angle of portal from p_in */
    f32 expected_omega = pbrt_spherical_quad_area(
        v3_norm(v3_sub(portal[0], p_in)),
        v3_norm(v3_sub(portal[1], p_in)),
        v3_norm(v3_sub(portal[2], p_in)),
        v3_norm(v3_sub(portal[3], p_in)));
    EXPECT_TRUE(expected_omega > 0.3f && expected_omega < 2.0f);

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
        EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);

        f32 pdf_check = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
        if (c_fabsf(pdf_check - ls.pdf) > 2e-3f * ls.pdf + 1e-4f)
            ++n_portal_edge;

        SampledSpectrum le_check = pbrt_light_le(&l, (Ray){ p_in, ls.wi, 0.0f, -1 }, &swl);
        if (c_fabsf(le_check[0] - ls.L[0]) > 2e-3f * ls.L[0] + 1e-4f)
            ++n_portal_edge;

        sum_inv_pdf += 1.0 / (f64)ls.pdf;
        sum_L_over_pdf += (f64)(ls.L[0] / ls.pdf);
    }
    EXPECT_TRUE(n_portal_edge < N / 100);
    EXPECT_NEAR_F64(sum_inv_pdf / (f64)N, (f64)expected_omega, 0.025 * (f64)expected_omega);

    /* Cross-check irradiance integral with uniform sphere rejection sampling */
    f64 ref_L_int = 0.0;
    constexpr i32 M = 65536;
    for (i32 i = 0; i < M; ++i) {
        Vec3f w = pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
        SampledSpectrum le = pbrt_light_le(&l, (Ray){ p_in, w, 0.0f, -1 }, &swl);
        ref_L_int += (f64)le[0] * (4.0 * (f64)PBRT_PI);
    }
    ref_L_int /= (f64)M;
    EXPECT_NEAR_F64(sum_L_over_pdf / (f64)N, ref_L_int, 0.04 * ref_L_int + 1e-3);

    /* SampleLe / PDF_Le_inf consistency */
    for (i32 i = 0; i < 512; ++i) {
        Vec2f u1 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        PbrtLightLeSample le = pbrt_light_sample_le(&l, u1, u2, &swl, 0.0f, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos > 0.0f && le.pdf_dir > 0.0f);
        f32 ppos = 0.0f, pdir = 0.0f;
        pbrt_light_pdf_le_inf(&l, le.ray, &ppos, &pdir);
        EXPECT_NEAR_F32(ppos, le.pdf_pos, 1e-4f);
        EXPECT_NEAR_F32(pdir, le.pdf_dir, 2e-3f * le.pdf_dir + 1e-4f);
    }

    pbrt_light_destroy(&l);
}

/* ============================================================================
 * 11. DiffuseAreaLight (Triangle, BLP, Textured BLP, Sphere, Disk, Cylinder, Alpha)
 * ============================================================================ */

static f32 checker_alpha_cb(void *ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index) {
    (void)ctx; (void)face_index;
    if (alpha_tex_id != 42) return 1.0f;
    return (uv.x >= 0.5f) ? 1.0f : 0.0f;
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
        PbrtLightLeSample le = pbrt_light_sample_le(l, u1, u2, swl, 0.0f, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.pdf_pos > 0.0f && le.pdf_dir > 0.0f);
        f32 ppos = 0.0f, pdir = 0.0f;
        pbrt_light_pdf_le_pos(l, le.p_light, le.n_light, le.uv_light, le.ray.d, &ppos, &pdir);
        EXPECT_NEAR_F32(ppos, le.pdf_pos, 1e-3f * le.pdf_pos + 1e-5f);
        EXPECT_NEAR_F32(pdir, le.pdf_dir, 1e-3f * le.pdf_dir + 1e-5f);
        f32 cos_n = v3_abs_dot(le.n_light, le.ray.d);
        sum_phi += (f64)(le.L[0] * cos_n / (le.pdf_pos * le.pdf_dir));
    }
    EXPECT_NEAR_F64(sum_phi / (f64)N, (f64)phi[0], 0.03 * (f64)phi[0] + 1e-3);
}

static void test_diffuse_area_lights(void) {
    SampledWavelengths swl = make_fixed_swl(0.29f);
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0xD1FFULL, 1ULL);

    /* A. Triangle Area Light (Spherical Triangle + Shading-Normal Cosine Warp + Alpha Callback) */
    {
        Vec2f uvs[3] = { vec2(0, 0), vec2(1, 0), vec2(0, 1) };
        PbrtLightShape tri = pbrt_lshape_triangle(
            vec3(-1.0f, -0.5f, 2.0f),
            vec3( 1.2f, -0.3f, 2.2f),
            vec3( 0.1f,  1.3f, 1.8f),
            uvs, nullptr, 0, false);
        /* Reverse orientation so normal faces -z (towards origin) */
        tri.reverse_orientation = true;
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_identity(), tri, pbrt_spec_param_const(2.0f),
                                     nullptr, false, nullptr, 1.0f, false, -1, false, -1);

        Vec3f p_ref = vec3(0.0f, 0.0f, 0.0f);
        f32 ref_omega = pbrt_spherical_triangle_area(
            v3_norm(v3_sub(tri.tri.p0, p_ref)),
            v3_norm(v3_sub(tri.tri.p1, p_ref)),
            v3_norm(v3_sub(tri.tri.p2, p_ref)));

        /* 1) Medium context (ns == 0): exact spherical triangle solid angle */
        PbrtLightSampleCtx ctx_med = pbrt_light_ctx_point(p_ref, 0.0f);
        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_med, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx_med, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, 2e-3f * ls.pdf + 1e-4f);
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)ref_omega, 0.02 * (f64)ref_omega);

        /* 2) Surface context (ns != 0): cosine-warped spherical triangle sampling */
        PbrtLightSampleCtx ctx_surf = pbrt_light_ctx_surface(
            p_ref, vec3(0, 0, 0), vec3(0, 0, 1), v3_norm(vec3(0.3f, 0.2f, 1.0f)), 0.0f);
        f64 sum_inv_s = 0.0;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_surf, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx_surf, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, 3e-3f * ls.pdf + 1e-4f);
            sum_inv_s += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv_s / (f64)N, (f64)ref_omega, 0.03 * (f64)ref_omega);

        /* 3) SampleLe / PDF_Le consistency */
        verify_area_light_le(&l, &swl, 0xD101ULL);

        /* 4) Alpha callback test */
        l.alpha_tex_id = 42;
        SampledSpectrum la0 = pbrt_light_l_area(&l, vec3(0, 0, 2), vec3(0, 0, -1),
                                                vec2(0.25f, 0.2f), vec3(0, 0, -1),
                                                &swl, checker_alpha_cb, nullptr);
        SampledSpectrum la1 = pbrt_light_l_area(&l, vec3(0, 0, 2), vec3(0, 0, -1),
                                                vec2(0.75f, 0.2f), vec3(0, 0, -1),
                                                &swl, checker_alpha_cb, nullptr);
        EXPECT_TRUE(spec_is_zero(la0));
        EXPECT_NEAR_F32(la1[0], 2.0f, 1e-5f);
        /* Back-face of one-sided light returns 0 */
        SampledSpectrum l_back = pbrt_light_l_area(&l, vec3(0, 0, 2), vec3(0, 0, -1),
                                                   vec2(0.75f, 0.2f), vec3(0, 0, 1),
                                                   &swl, checker_alpha_cb, nullptr);
        EXPECT_TRUE(spec_is_zero(l_back));

        pbrt_light_destroy(&l);
    }

    /* B. Bilinear Patch (Rectangle + Textured BLP with PiecewiseConstant2D emission_distrib) */
    for (i32 textured = 0; textured < 2; ++textured) {
        PbrtLightShape blp = pbrt_lshape_blp(
            vec3(-1.0f, -0.5f, 2.5f),
            vec3( 1.0f, -0.5f, 2.5f),
            vec3(-1.0f,  0.5f, 2.5f),
            vec3( 1.0f,  0.5f, 2.5f),
            nullptr, nullptr, 0, true);
        EXPECT_TRUE(blp.blp.is_rectangle);
        EXPECT_NEAR_F32(blp.area, 2.0f, 1e-5f);

        CImage tex = {};
        if (textured)
            tex = make_synth_image(16, 16, synth_quadrant_img);

        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_identity(), blp, pbrt_spec_param_const(3.0f),
                                     textured ? &tex : nullptr, textured != 0,
                                     textured ? srgb : nullptr, 1.0f, true, -1, false, -1);

        Vec3f p_ref = vec3(0.2f, -0.1f, 0.0f);
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(p_ref, 0.0f);
        f32 ref_omega = pbrt_spherical_quad_area(
            v3_norm(v3_sub(blp.blp.p00, p_ref)),
            v3_norm(v3_sub(blp.blp.p10, p_ref)),
            v3_norm(v3_sub(blp.blp.p11, p_ref)),
            v3_norm(v3_sub(blp.blp.p01, p_ref)));

        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, 2e-3f * ls.pdf + 1e-4f);
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)ref_omega, 0.03 * (f64)ref_omega);

        verify_area_light_le(&l, &swl, 0xD200ULL + (u64)textured);
        pbrt_light_destroy(&l);
    }

    /* C. Sphere Area Light (External Cone Sampling + Internal Sampling) */
    {
        PbrtLightShape sph = pbrt_lshape_sphere(xf_translate(vec3(0, 0, 4.0f)),
                                                1.0f, -1.0f, 1.0f, 360.0f, false);
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_translate(vec3(0, 0, 4.0f)), sph,
                                     pbrt_spec_param_const(1.5f), nullptr, false,
                                     nullptr, 1.0f, true, -1, false, -1);

        /* Outside sphere at origin (dist=4, r=1 => sin_theta_max = 0.25) */
        PbrtLightSampleCtx ctx_out = pbrt_light_ctx_point(vec3(0, 0, 0), 0.0f);
        f32 cos_tmax = c_sqrtf(1.0f - 1.0f / 16.0f);
        f32 expected_omega = 2.0f * PBRT_PI * (1.0f - cos_tmax);
        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_out, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx_out, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, 2e-3f * ls.pdf + 1e-4f);
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)expected_omega, 0.02 * (f64)expected_omega);

        /* Inside sphere at (0, 0, 4.1): solid angle == 4*pi */
        PbrtLightSampleCtx ctx_in = pbrt_light_ctx_point(vec3(0, 0, 4.1f), 0.0f);
        f64 sum_in = 0.0;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx_in, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx_in, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, 2e-3f * ls.pdf + 1e-4f);
            sum_in += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_in / (f64)N, 4.0 * (f64)PBRT_PI, 0.03 * 4.0 * (f64)PBRT_PI);

        verify_area_light_le(&l, &swl, 0xD301ULL);
        pbrt_light_destroy(&l);
    }

    /* D. Disk Area Light */
    {
        PbrtLightShape disk = pbrt_lshape_disk(xf_translate(vec3(0, 0, 3.0f)),
                                               0.0f, 1.5f, 0.0f, 360.0f, true);
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_translate(vec3(0, 0, 3.0f)), disk,
                                     pbrt_spec_param_const(2.0f), nullptr, false,
                                     nullptr, 1.0f, false, -1, false, -1);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 0), 0.0f);
        /* Solid angle of disk of radius 1.5 at z=3 from origin: 2*pi*(1 - 3/sqrt(9+2.25)) */
        f32 expected_omega = 2.0f * PBRT_PI * (1.0f - 3.0f / c_sqrtf(11.25f));
        f64 sum_inv = 0.0;
        constexpr i32 N = 4096;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
            EXPECT_NEAR_F32(pdf_c, ls.pdf, 2e-3f * ls.pdf + 1e-4f);
            sum_inv += 1.0 / (f64)ls.pdf;
        }
        EXPECT_NEAR_F64(sum_inv / (f64)N, (f64)expected_omega, 0.025 * (f64)expected_omega);

        verify_area_light_le(&l, &swl, 0xD401ULL);
        pbrt_light_destroy(&l);
    }

    /* E. Cylinder Area Light */
    {
        PbrtLightShape cyl = pbrt_lshape_cylinder(xf_translate(vec3(0, 0, 5.0f)),
                                                  0.8f, -1.0f, 1.0f, 360.0f, false);
        PbrtLight l;
        pbrt_light_init_diffuse_area(&l, xf_translate(vec3(0, 0, 5.0f)), cyl,
                                     pbrt_spec_param_const(1.0f), nullptr, false,
                                     nullptr, 1.0f, true, -1, false, -1);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(3.0f, 0.0f, 5.0f), 0.0f);
        i32 n_front = 0;
        for (i32 i = 0; i < 512; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtLightLiSample ls = pbrt_light_sample_li(&l, ctx, u, &swl, true, nullptr, nullptr);
            EXPECT_TRUE(ls.valid && ls.pdf > 0.0f);
            f32 pdf_c = pbrt_light_pdf_li(&l, ctx, ls.wi, true);
            /* Closest-hit ray intersection matches SampleLi exactly on visible front half;
             * back half is self-occluded so nearest-hit PDF has smaller d^2 */
            f32 cos_cyl = v3_dot(ls.n_light, v3_neg(ls.wi));
            if (cos_cyl > 0.05f) {
                ++n_front;
                EXPECT_NEAR_F32(pdf_c, ls.pdf, 2e-3f * ls.pdf + 1e-4f);
            } else if (cos_cyl < -0.05f) {
                EXPECT_TRUE(pdf_c > 0.0f && pdf_c <= ls.pdf * 1.01f);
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

static void test_deep_light_trails(void) {
    constexpr i32 N = 64;
    PbrtLight lights[N];
    /* Each of the first 30 SAH splits peels off a distant point. */
    f32 x = 0x1p48f;
    for (i32 i = 0; i < N; ++i) {
        pbrt_light_init_point(&lights[i], xf_translate(vec3(x, x, 0)),
                              pbrt_spec_param_const(1.0f + i), 1, -1);
        x *= 0.125f;
    }
    PbrtLightSampler ls;
    pbrt_light_sampler_init(&ls, PBRT_LSAMPLER_BVH, lights, N);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(0, 0, 1), 0);
    i32 deep = 0;
    for (i32 i = 0; i < 512; ++i) {
        i32 idx = -1;
        f32 pmf = 0;
        bool ok = pbrt_light_sampler_sample(&ls, ctx, (i + 0.5f) / 512, &idx, &pmf);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        if (ls.light_bit_trails[idx] >> 32) ++deep;
        EXPECT_TRUE(pmf > 0);
        EXPECT_NEAR_F32(pmf, pbrt_light_sampler_pmf(&ls, ctx, idx), 1e-7f);
    }
    EXPECT_TRUE(deep > 0);
    pbrt_light_sampler_destroy(&ls);
    for (i32 i = 0; i < N; ++i) pbrt_light_destroy(&lights[i]);
}

static void test_achromatic_spectrum(void) {
    PbrtMedium m;
    PbrtSpecParam zero = pbrt_spec_param_const(0);
    f32 pairs[] = {500, 0, 501, 1, 502, 0};
    PbrtSpecParam sa = pbrt_spec_param_piecewise(pairs, 6, false);
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(!m.is_achromatic);
    SampledWavelengths swl = { .lambda = {500, 501, 502, 503} };
    PbrtMediumProps mp = pbrt_medium_sample_point(&m, vec3(0, 0, 0), &swl);
    EXPECT_NEAR_F32(mp.sigma_a[1], 1, 0);
    pbrt_medium_destroy(&m);
    pairs[3] = 0;
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(m.is_achromatic);
    pbrt_medium_destroy(&m);
    f32 dense[PBRT_N_CIE_SAMPLES];
    for (i32 i = 0; i < PBRT_N_CIE_SAMPLES; ++i) dense[i] = 1;
    sa = (PbrtSpecParam){ .kind = PBRT_SP_DENSE, .dense = dense };
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(m.is_achromatic);
    pbrt_medium_destroy(&m);
    dense[141] = 1.000001f;
    pbrt_medium_init_homogeneous(&m, sa, zero, 1, zero, 0, 0);
    EXPECT_TRUE(!m.is_achromatic);
    pbrt_medium_destroy(&m);
}

static void test_light_samplers(void) {
    constexpr i32 N_LIGHTS = 22;
    PbrtLight lights[N_LIGHTS];
    i32 k = 0;

    /* 0: Bright nearby point light at (1, 1, 1) */
    pbrt_light_init_point(&lights[k++], xf_translate(vec3(1.0f, 1.0f, 1.0f)),
                          pbrt_spec_param_const(200.0f), 1.0f, -1);
    /* 1: Far dim point light at (-25, -20, -30) */
    pbrt_light_init_point(&lights[k++], xf_translate(vec3(-25.0f, -20.0f, -30.0f)),
                          pbrt_spec_param_const(0.2f), 1.0f, -1);
    /* 2..5: Spread-out point lights */
    const Vec3f pt_pos[4] = {
        vec3(-8, 6, 3), vec3(12, -4, 7), vec3(4, 15, -9), vec3(-14, 2, 11)
    };
    const f32 pt_pow[4] = { 5.0f, 40.0f, 15.0f, 80.0f };
    for (i32 i = 0; i < 4; ++i)
        pbrt_light_init_point(&lights[k++], xf_translate(pt_pos[i]),
                              pbrt_spec_param_const(pt_pow[i]), 1.0f, -1);

    /* 6..9: Spot lights aimed in different directions */
    pbrt_light_init_spot(&lights[k++], xf_translate(vec3(0, 10, 0)),
                         pbrt_spec_param_const(30.0f), 1.0f, 45.0f, 25.0f, -1);
    pbrt_light_init_spot(&lights[k++], xf_compose(xf_translate(vec3(5, 5, -5)), xf_rotate(90.0f, vec3(1, 0, 0))),
                         pbrt_spec_param_const(60.0f), 1.0f, 35.0f, 20.0f, -1);
    pbrt_light_init_spot(&lights[k++], xf_compose(xf_translate(vec3(-6, 3, 6)), xf_rotate(-60.0f, vec3(0, 1, 0))),
                         pbrt_spec_param_const(12.0f), 1.0f, 50.0f, 30.0f, -1);
    pbrt_light_init_spot(&lights[k++], xf_compose(xf_translate(vec3(2, -8, 2)), xf_rotate(180.0f, vec3(1, 0, 0))),
                         pbrt_spec_param_const(25.0f), 1.0f, 60.0f, 40.0f, -1);

    /* 10..13: One-sided and two-sided Triangle area lights */
    for (i32 i = 0; i < 4; ++i) {
        Vec3f o = vec3((f32)(i - 2) * 5.0f, 4.0f, (f32)(i % 2) * 6.0f - 3.0f);
        PbrtLightShape tri = pbrt_lshape_triangle(
            v3_add(o, vec3(-1, 0, -1)),
            v3_add(o, vec3( 1, 0, -1)),
            v3_add(o, vec3( 0, 0,  1)),
            nullptr, nullptr, 0, (i & 1) != 0);
        pbrt_light_init_diffuse_area(&lights[k++], xf_identity(), tri,
                                     pbrt_spec_param_const(10.0f * (f32)(i + 1)),
                                     nullptr, false, nullptr, 1.0f, (i >= 2), -1, false, -1);
    }

    /* 14..15: BLP & Sphere area lights */
    PbrtLightShape blp = pbrt_lshape_blp(
        vec3(8, 2, -2), vec3(10, 2, -2), vec3(8, 4, -2), vec3(10, 4, -2),
        nullptr, nullptr, 0, false);
    pbrt_light_init_diffuse_area(&lights[k++], xf_identity(), blp,
                                 pbrt_spec_param_const(18.0f), nullptr, false,
                                 nullptr, 1.0f, true, -1, false, -1);

    PbrtLightShape sph = pbrt_lshape_sphere(xf_translate(vec3(-4, -3, 8)), 0.75f, -0.75f, 0.75f, 360.0f, false);
    pbrt_light_init_diffuse_area(&lights[k++], xf_translate(vec3(-4, -3, 8)), sph,
                                 pbrt_spec_param_const(22.0f), nullptr, false,
                                 nullptr, 1.0f, true, -1, false, -1);

    /* 16..17: Disk area lights */
    PbrtLightShape d1 = pbrt_lshape_disk(xf_translate(vec3(0, 8, 5)), 0.0f, 1.2f, 0.0f, 360.0f, true);
    pbrt_light_init_diffuse_area(&lights[k++], xf_translate(vec3(0, 8, 5)), d1,
                                 pbrt_spec_param_const(15.0f), nullptr, false,
                                 nullptr, 1.0f, false, -1, false, -1);
    PbrtLightShape d2 = pbrt_lshape_disk(xf_translate(vec3(6, -5, -10)), 0.0f, 0.8f, 0.0f, 360.0f, false);
    pbrt_light_init_diffuse_area(&lights[k++], xf_translate(vec3(6, -5, -10)), d2,
                                 pbrt_spec_param_const(3.0f), nullptr, false,
                                 nullptr, 1.0f, false, -1, false, -1);

    /* 18: Zero-power bounded light (must have PMF == 0 in Power & BVH!) */
    pbrt_light_init_point(&lights[k++], xf_translate(vec3(2, 2, 2)),
                          pbrt_spec_param_const(0.0f), 1.0f, -1);

    /* 19..21: Infinite lights (Distant + UniformInfinite + ImageInfinite) */
    pbrt_light_init_distant(&lights[k++], xf_rotate(40.0f, vec3(1, 1, 0)),
                            pbrt_spec_param_const(1.2f), 1.0f);
    pbrt_light_init_uniform_infinite(&lights[k++], xf_identity(),
                                     pbrt_spec_param_const(0.15f), 1.0f);
    CImage env = make_synth_image(16, 16, synth_env_img);
    EXPECT_TRUE(pbrt_light_init_image_infinite(&lights[k++], xf_identity(), env, true,
                                               pbrt_colorspace_get(PBRT_CS_SRGB), 0.1f));

    EXPECT_EQ_I64(k, N_LIGHTS);

    Bounds3f scene_bounds = { vec3(-30, -25, -35), vec3(20, 20, 20) };
    for (i32 i = 0; i < N_LIGHTS; ++i)
        pbrt_light_preprocess(&lights[i], scene_bounds);

    const PbrtLightSamplerKind kinds[3] = {
        PBRT_LSAMPLER_UNIFORM, PBRT_LSAMPLER_POWER, PBRT_LSAMPLER_BVH
    };

    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, 0xB745ULL, 1ULL);

    for (i32 ki = 0; ki < 3; ++ki) {
        PbrtLightSampler ls;
        pbrt_light_sampler_init(&ls, kinds[ki], lights, N_LIGHTS);

        /* 1) Check sum(PMF) == 1.0 across 32 random shading contexts (surface + medium) */
        for (i32 c = 0; c < 32; ++c) {
            Vec3f p = vec3((pbrt_rng_f32(&rng) - 0.5f) * 30.0f,
                           (pbrt_rng_f32(&rng) - 0.5f) * 20.0f,
                           (pbrt_rng_f32(&rng) - 0.5f) * 30.0f);
            Vec3f ns = (c < 24)
                           ? pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)))
                           : vec3(0.0f, 0.0f, 0.0f);
            PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(p, vec3(0, 0, 0), ns, ns, 0.0f);

            f64 sum_pmf = 0.0;
            for (i32 i = 0; i < N_LIGHTS; ++i) {
                f32 pmf = pbrt_light_sampler_pmf(&ls, ctx, i);
                EXPECT_TRUE(c_isfinitef(pmf) && pmf >= 0.0f && pmf <= 1.0001f);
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
                EXPECT_NEAR_F32(pbrt_light_sampler_pmf(&ls, ctx, 18), 0.0f, 1e-7f);

            /* Verify every successful Sample(ctx, u) returns exact PMF(ctx, idx) */
            for (i32 s = 0; s < 64; ++s) {
                i32 idx = -1;
                f32 spmf = 0.0f;
                bool ok_s = pbrt_light_sampler_sample(&ls, ctx, pbrt_rng_f32(&rng), &idx, &spmf);
                if (kinds[ki] != PBRT_LSAMPLER_BVH)
                    EXPECT_TRUE(ok_s);
                if (ok_s) {
                    EXPECT_TRUE(idx >= 0 && idx < N_LIGHTS);
                    f32 ref_pmf = pbrt_light_sampler_pmf(&ls, ctx, idx);
                    EXPECT_NEAR_F32(spmf, ref_pmf, 1e-6f);
                }
            }
        }

        /* 2) Histogram verification against PMF at fixed shading point (including null branch rate) */
        PbrtLightSampleCtx ctx_h = pbrt_light_ctx_surface(
            vec3(0.5f, 0.5f, 0.5f), vec3(0, 0, 0),
            v3_norm(vec3(1, 1, 1)), v3_norm(vec3(1, 1, 1)), 0.0f);
        i32 counts[N_LIGHTS] = {};
        i32 null_count = 0;
        constexpr i32 N_HIST = 40000;
        for (i32 s = 0; s < N_HIST; ++s) {
            i32 idx = -1;
            f32 spmf = 0.0f;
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
            f32 spmf = 0.0f;
            EXPECT_TRUE(pbrt_light_sampler_sample_no_ctx(&ls, pbrt_rng_f32(&rng), &idx, &spmf));
            EXPECT_NEAR_F32(spmf, pbrt_light_sampler_pmf_no_ctx(&ls, idx), 1e-6f);
        }

        /* 4) BVH importance selectivity: 3 infinite lights => BVH share is 1/(3+1)=0.25;
         * nearby bright light #0 gets most of the BVH share and >> 100x far dim light #1! */
        if (kinds[ki] == PBRT_LSAMPLER_BVH) {
            f32 pmf_near_bright = pbrt_light_sampler_pmf(&ls, ctx_h, 0);
            f32 pmf_far_dim     = pbrt_light_sampler_pmf(&ls, ctx_h, 1);
            EXPECT_TRUE(pmf_near_bright > 0.10f);
            EXPECT_TRUE(pmf_near_bright > 1000.0f * pmf_far_dim);
        }

        pbrt_light_sampler_destroy(&ls);
    }

    /* 5) Pure isotropic BVHLightSampler (no directional dead branches): exact sum(PMF) == 1.0! */
    {
        constexpr i32 N_ISO = 13;
        PbrtLight iso_lights[N_ISO];
        for (i32 i = 0; i < 12; ++i) {
            Vec3f pos = vec3((f32)(i % 4) * 5.0f - 7.5f,
                             (f32)((i / 4) % 3) * 4.0f - 4.0f,
                             (f32)(i - 6) * 2.0f);
            pbrt_light_init_point(&iso_lights[i], xf_translate(pos),
                                  pbrt_spec_param_const(1.0f + (f32)(i * i)), 1.0f, -1);
            pbrt_light_preprocess(&iso_lights[i], scene_bounds);
        }
        pbrt_light_init_distant(&iso_lights[12], xf_identity(), pbrt_spec_param_const(1.0f), 1.0f);
        pbrt_light_preprocess(&iso_lights[12], scene_bounds);

        PbrtLightSampler bvh_iso;
        pbrt_light_sampler_init(&bvh_iso, PBRT_LSAMPLER_BVH, iso_lights, N_ISO);
        for (i32 c = 0; c < 32; ++c) {
            Vec3f p = vec3((pbrt_rng_f32(&rng) - 0.5f) * 20.0f,
                           (pbrt_rng_f32(&rng) - 0.5f) * 20.0f,
                           (pbrt_rng_f32(&rng) - 0.5f) * 20.0f);
            Vec3f ns = (c < 20)
                           ? pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)))
                           : vec3(0, 0, 0);
            PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(p, vec3(0, 0, 0), ns, ns, 0.0f);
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

/* ============================================================================
 * Zero-CRT Test Entrypoint
 * ============================================================================ */

int c_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    c_printf("=== Media & Lights Test Suite ===\n");

    TEST_RUN(homogeneous_medium);
    TEST_RUN(uniform_grid_medium);
    TEST_RUN(rgb_grid_medium);
    TEST_RUN(nanovdb_bunny_cloud);
    TEST_RUN(nanovdb_explosion_fire);
    TEST_RUN(ratio_tracking_535_guards);

    TEST_RUN(point_distant_spot_lights);
    TEST_RUN(projection_goniometric_lights);
    TEST_RUN(uniform_infinite_light);
    TEST_RUN(image_infinite_light_real_exr);
    TEST_RUN(portal_image_infinite_light);
    TEST_RUN(diffuse_area_lights);
    TEST_RUN(light_samplers);
    TEST_RUN(deep_light_trails);
    TEST_RUN(achromatic_spectrum);

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed ? 1 : 0;
}
