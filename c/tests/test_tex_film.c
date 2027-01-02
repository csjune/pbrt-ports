/*
 * tests/test_tex_film.c — Comprehensive Zero-CRT unit & parity tests for
 * core/texture.{h,c} and core/film_camera.{h,c}.
 */
#include "codec/codec.h"
#include "core/film_camera.h"
#include "core/texture.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/test_harness.h"

/* ============================================================================
 * 1. PbrtSpectrum Tests
 * ============================================================================ */

static void test_spectrum_descriptor(void) {
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.37));

    PbrtSpectrum sc = pbrt_spec_constant(PBRT_F(0.75));
    SampledSpectrum v = pbrt_spectrum_eval(&sc, &swl);
    EXPECT_NEAR_F32(v[0], PBRT_F(0.75), PBRT_F(1e-6));
    EXPECT_NEAR_F32(v[3], PBRT_F(0.75), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_spectrum_max_value(&sc), PBRT_F(0.75), PBRT_F(1e-6));

    PbrtSpectrum sa = pbrt_spec_rgb_albedo(vec3(PBRT_F(0.8), PBRT_F(0.2), PBRT_F(0.1)), PBRT_CS_SRGB);
    SampledSpectrum va = pbrt_spectrum_eval(&sa, &swl);
    EXPECT_TRUE(spec_min_comp(va) >= PBRT_F(0.0) && spec_max_comp(va) <= PBRT_F(1.0));
    EXPECT_TRUE(pbrt_spectrum_max_value(&sa) >= spec_max_comp(va) - PBRT_F(1e-4));

    PbrtSpectrum su = pbrt_spec_rgb_unbounded(vec3(PBRT_F(2.5), PBRT_F(0.5), PBRT_F(0.2)), PBRT_CS_SRGB);
    SampledSpectrum vu = pbrt_spectrum_eval(&su, &swl);
    EXPECT_TRUE(spec_max_comp(vu) > PBRT_F(0.0));
    EXPECT_TRUE(pbrt_spectrum_max_value(&su) >= spec_max_comp(vu) - PBRT_F(1e-3));

    PbrtSpectrum si = pbrt_spec_rgb_illuminant(vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)), PBRT_CS_SRGB);
    SampledSpectrum vi = pbrt_spectrum_eval(&si, &swl);
    EXPECT_TRUE(spec_min_comp(vi) > PBRT_F(0.0));
    EXPECT_TRUE(pbrt_spectrum_max_value(&si) > PBRT_F(0.0));

    PbrtSpectrum bb = pbrt_spec_blackbody(PBRT_F(6500.0), true);
    SampledSpectrum vbb = pbrt_spectrum_eval(&bb, &swl);
    EXPECT_TRUE(spec_min_comp(vbb) > PBRT_F(0.0) && spec_max_comp(vbb) <= PBRT_F(1.0001));
    EXPECT_NEAR_F32(pbrt_spectrum_max_value(&bb), PBRT_F(1.0), PBRT_F(1e-5));

    PbrtSpectrum nm = pbrt_spec_named_by_name("stdillum-D65");
    EXPECT_TRUE(nm.named.id >= 0);
    SampledSpectrum vnm = pbrt_spectrum_eval(&nm, &swl);
    EXPECT_TRUE(spec_min_comp(vnm) > PBRT_F(0.0));

    static const Float pairs[6] = { PBRT_F(400.0), PBRT_F(0.2), PBRT_F(550.0), PBRT_F(0.8), PBRT_F(700.0), PBRT_F(0.4) };
    PbrtSpectrum pwl = pbrt_spec_pwl(pairs, 6, PBRT_F(2.0), true);
    EXPECT_TRUE(pbrt_spectrum_eval_lambda(&pwl, PBRT_F(350.0)) == 0);
    EXPECT_NEAR_F32(pbrt_spectrum_eval_lambda(&pwl, PBRT_F(550.0)), PBRT_F(1.6), PBRT_F(1e-5));
    EXPECT_TRUE(pbrt_spectrum_eval_lambda(&pwl, PBRT_F(750.0)) == 0);
    SampledWavelengths endpoints = {.lambda = {PBRT_F(399.5), 400, 700, PBRT_F(700.5)}};
    SampledSpectrum bounds = pbrt_spectrum_eval(&pwl, &endpoints);
    EXPECT_TRUE(bounds[0] == 0 && bounds[1] == PBRT_F(0.4));
    EXPECT_TRUE(bounds[2] == PBRT_F(0.8) && bounds[3] == 0);
    EXPECT_NEAR_F32(pbrt_spectrum_max_value(&pwl), PBRT_F(1.6), PBRT_F(1e-5));
    pbrt_spectrum_destroy(&pwl);
}

/* ============================================================================
 * 2. MIPMap Tests (Filters, Wrap Modes, Non-Pow2 Lanczos, Alpha, Level-0 Normal)
 * ============================================================================ */

static void test_mipmap_filters_and_wrap(void) {
    /* 13x9 non-pow2 constant image -> Lanczos pow2 upsampling (16x16) preserves constant */
    CImage cimg = { 0 };
    cimg.width = 13;
    cimg.height = 9;
    cimg.n_channels = 4;
    cimg.fmt = CIMG_FMT_FLOAT;
    cimg.colorspace = CIMG_CS_SRGB;
    cimg.has_alpha = true;
    cimg.alpha_linear = true;
    cimg.pixels_f32 = (f32 *)sys_alloc((usize)(13 * 9 * 4) * sizeof(f32));
    for (i32 i = 0; i < 13 * 9; ++i) {
        cimg.pixels_f32[4 * i + 0] = PBRT_F(0.25);
        cimg.pixels_f32[4 * i + 1] = PBRT_F(0.50);
        cimg.pixels_f32[4 * i + 2] = PBRT_F(0.75);
        cimg.pixels_f32[4 * i + 3] = PBRT_F(0.30); /* linear alpha */
    }

    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_EWA;
    opt.wrap_x = PBRT_WRAP_REPEAT;
    opt.wrap_y = PBRT_WRAP_REPEAT;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &cimg, opt));
    EXPECT_EQ_I64(mm.levels[0].width, 16);
    EXPECT_EQ_I64(mm.levels[0].height, 16);
    EXPECT_EQ_I64(mm.n_levels, 5); /* 16, 8, 4, 2, 1 */

    Float rgba[4];
    pbrt_mipmap_lookup_rgba(&mm, vec2(PBRT_F(0.37), PBRT_F(0.61)), vec2(PBRT_F(0.05), PBRT_F(0.01)), vec2(PBRT_F(0.01), PBRT_F(0.04)), rgba);
    EXPECT_NEAR_F32(rgba[0], PBRT_F(0.25), PBRT_F(1e-3));
    EXPECT_NEAR_F32(rgba[1], PBRT_F(0.50), PBRT_F(1e-3));
    EXPECT_NEAR_F32(rgba[2], PBRT_F(0.75), PBRT_F(1e-3));
    EXPECT_NEAR_F32(rgba[3], PBRT_F(0.30), PBRT_F(1e-3));
    EXPECT_NEAR_F32(pbrt_mipmap_lookup_alpha(&mm, vec2(PBRT_F(0.5), PBRT_F(0.5))), PBRT_F(0.30), PBRT_F(1e-3));

    /* Wrap BLACK outside [0, 1] */
    mm.wrap_x = PBRT_WRAP_BLACK;
    mm.wrap_y = PBRT_WRAP_BLACK;
    mm.filter_mode = PBRT_FILTER_POINT;
    Vec3f blk = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(1.5), PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(blk.x, PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(blk.y, PBRT_F(0.0), PBRT_F(1e-6));

    /* Wrap CLAMP outside [0, 1] */
    mm.wrap_x = PBRT_WRAP_CLAMP;
    mm.wrap_y = PBRT_WRAP_CLAMP;
    Vec3f clp = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(2.5), -PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(clp.x, PBRT_F(0.25), PBRT_F(1e-3));
    EXPECT_NEAR_F32(clp.z, PBRT_F(0.75), PBRT_F(1e-3));

    /* Scale + invert */
    mm.scale = PBRT_F(2.0);
    mm.invert = true;
    Vec3f inv = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.5), PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(inv.x, PBRT_F(0.5), PBRT_F(1e-3));  /* 1 - 2 * 0.25 */
    EXPECT_NEAR_F32(inv.y, PBRT_F(0.0), PBRT_F(1e-3));  /* 1 - 2 * 0.50 */
    EXPECT_NEAR_F32(inv.z, PBRT_F(0.0), PBRT_F(1e-3));  /* max(0, 1 - 2 * 0.75) */

    pbrt_mipmap_destroy(&mm);
    sys_free(cimg.pixels_f32);
}

static void test_ewa_fp32_reference(void) {
    /* pbrt-v4 MIPMap::Filter<RGB>, symmetric footprint at the image center.
     * R separates sequential FP32 from HDR accumulation, B exposes an early
     * reciprocal rounding or a recalculated LUT entry. */
    f32 pixels[12] = {0x1p26f, 1, 65504, 1, 2, 65504, -0x1p26f, 3, 65504, 0, 4, 65504};
    CImage img = {.width = 2, .height = 2, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                  .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels};
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_EWA;
    opt.wrap_x = opt.wrap_y = PBRT_WRAP_REPEAT;
    PbrtMIPMap mm = {};
    bool ok = pbrt_mipmap_init_from_image(&mm, &img, opt);
    EXPECT_TRUE(ok);
    if (!ok) return;
    Vec3f rgb = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.5), PBRT_F(0.5)), vec2(PBRT_F(0.25), 0), vec2(0, PBRT_F(0.25)));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(rgb.x == PBRT_F(0.0));
    EXPECT_TRUE(rgb.y == PBRT_F(2.5));
    EXPECT_TRUE(rgb.z == PBRT_F(0x1.ffc002p+15));
#else
    /* In FP64 2^26 + 1 does not swallow the +1, so the 4-texel average is exactly 0.25. */
    EXPECT_NEAR_F32(rgb.x, 0.25, 1e-6);
    EXPECT_NEAR_F32(rgb.y, 2.5, 1e-6);
    EXPECT_NEAR_F32(rgb.z, 65504.0, 1.0);
#endif
    pbrt_mipmap_destroy(&mm);
}

static void test_ewa_wide_footprint(void) {
    /* v4 MIPMap::Filter<RGB>: one white column. The diagonal ellipse's
     * bounding box exceeds 4096 texels; a bilinear lookup would return 1. */
    constexpr i32 n = 256;
    static f32 pixels[n * n * 3];
    for (i32 y = 0; y < n; ++y)
        for (i32 c = 0; c < 3; ++c) pixels[(y * n + n / 2) * 3 + c] = 1;
    CImage img = {.width = n, .height = n, .n_channels = 3, .fmt = CIMG_FMT_FLOAT,
                  .colorspace = CIMG_CS_SRGB, .pixels_f32 = pixels};
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_EWA;
    opt.wrap_x = opt.wrap_y = PBRT_WRAP_REPEAT;
    opt.max_anisotropy = 128;
    PbrtMIPMap mm = {};
    bool ok = pbrt_mipmap_init_from_image(&mm, &img, opt);
    EXPECT_TRUE(ok);
    if (!ok) return;
    Vec2f st = vec2(PBRT_F(128.5) / n, PBRT_F(128.5) / n);
    Vec3f rgb = pbrt_mipmap_lookup_rgb(&mm, st, vec2(PBRT_F(40.) / n, PBRT_F(40.) / n), vec2(0, PBRT_F(1.) / n));
    EXPECT_NEAR_F32(rgb.x, PBRT_F(0.0246871039), PBRT_F(1e-6));
    /* The same footprint at 60 crosses a LUT bin if Clang contracts the
     * quadratic. These are the v4 Float results with contraction off. */
    rgb = pbrt_mipmap_lookup_rgb(&mm, st, vec2(PBRT_F(60.) / n, PBRT_F(60.) / n), vec2(0, PBRT_F(1.) / n));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(rgb.x, PBRT_F(0.016479373), PBRT_F(2e-7));
#else
    EXPECT_NEAR_F32(rgb.x, 0.016479373, 5e-6);
#endif
    EXPECT_TRUE(rgb.x == rgb.y && rgb.y == rgb.z);
    pbrt_mipmap_destroy(&mm);
}

static void test_mipmap_level0_normal_unblurred(void) {
    /* 16x16 high-contrast 1-texel checkerboard normal map:
     * even texels = (0.1, 0.5, 0.9), odd texels = (0.9, 0.5, 0.9).
     * Coarse MIP levels average to (0.5, 0.5, 0.9), whereas level-0 Bilerp stays sharp! */
    CImage img = { 0 };
    img.width = 16;
    img.height = 16;
    img.n_channels = 3;
    img.fmt = CIMG_FMT_FLOAT;
    img.colorspace = CIMG_CS_SRGB;
    img.pixels_f32 = (f32 *)sys_alloc((usize)(16 * 16 * 3) * sizeof(f32));
    for (i32 y = 0; y < 16; ++y) {
        for (i32 x = 0; x < 16; ++x) {
            usize off = ((usize)y * 16 + (usize)x) * 3;
            Float r = ((x + y) & 1) ? PBRT_F(0.9) : PBRT_F(0.1);
            img.pixels_f32[off + 0] = r;
            img.pixels_f32[off + 1] = PBRT_F(0.5);
            img.pixels_f32[off + 2] = PBRT_F(0.9);
        }
    }

    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_TRILINEAR;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));

    /* Center of texel (0, 0) is st = (0.5/16, 0.5/16) -> exact value 0.1 */
    Vec2f st = vec2(PBRT_F(0.5) / PBRT_F(16.0), PBRT_F(0.5) / PBRT_F(16.0));
    /* Huge footprint blurs Trilinear/EWA completely to average 0.5 */
    Vec3f blurred_tri = pbrt_mipmap_lookup_rgb(&mm, st, vec2(PBRT_F(0.5), PBRT_F(0.0)), vec2(PBRT_F(0.0), PBRT_F(0.5)));
    EXPECT_NEAR_F32(blurred_tri.x, PBRT_F(0.5), PBRT_F(1e-4));

    mm.filter_mode = PBRT_FILTER_EWA;
    Vec3f blurred_ewa = pbrt_mipmap_lookup_rgb(&mm, st, vec2(PBRT_F(0.5), PBRT_F(0.0)), vec2(PBRT_F(0.0), PBRT_F(0.5)));
    EXPECT_NEAR_F32(blurred_ewa.x, PBRT_F(0.5), PBRT_F(1e-2));

    /* Level-0 normal lookup MUST stay razor sharp (0.1 at even texel, 0.9 at odd texel)! */
    Vec3f sharp0 = pbrt_mipmap_lookup_normal(&mm, st);
    Vec3f sharp1 = pbrt_mipmap_lookup_normal(&mm, vec2(PBRT_F(1.5) / PBRT_F(16.0), PBRT_F(0.5) / PBRT_F(16.0)));
    EXPECT_NEAR_F32(sharp0.x, PBRT_F(0.1), PBRT_F(1e-5));
    EXPECT_NEAR_F32(sharp1.x, PBRT_F(0.9), PBRT_F(1e-5));

    pbrt_mipmap_destroy(&mm);
    sys_free(img.pixels_f32);
}

static void test_mipmap_resize_one_axis(void) {
    /* Both f32 filter passes are required even when one size is unchanged. */
    f32 pixels[] = { 0.25f, 0.75f, 0.5f, 1.f, 0.f, 0.125f };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_POINT;
    opt.wrap_x = opt.wrap_y = PBRT_WRAP_REPEAT;
#ifdef PBRT_FLOAT_AS_DOUBLE
    const FloatBits bits[] = { 0x3fcf0f76c0000000, 0x3fcac6e960000000 };
#else
    const FloatBits bits[] = { 0x3e787bb3, 0x3e563749 };
#endif
    for (int vertical = 0; vertical < 2; ++vertical) {
        CImage img = { .width = vertical ? 2 : 3, .height = vertical ? 3 : 2,
                       .n_channels = 1, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = pixels };
        PbrtMIPMap mm;
        EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
        Float value = pbrt_mipmap_lookup_float(&mm, vec2(0.125, 0.125), vec2(0, 0), vec2(0, 0));
        EXPECT_TRUE(Float_to_bits(value) == bits[vertical]);
        pbrt_mipmap_destroy(&mm);
    }
}

static void test_bilerp_cpu_rounding(void) {
    union { u32 u; f32 f; } v0 = { .u = 0x3f7b74c6u }, v1 = { .u = 0x3f7b74c6u },
                            v2 = { .u = 0x3f3ce7b5u }, v3 = { .u = 0x3f391a26u },
                            ux = { .u = 0x3f1c84a8u }, uy = { .u = 0x3ef70e00u };
    CImage img = {};
    img.width = 2;
    img.height = 2;
    img.n_channels = 1;
    img.fmt = CIMG_FMT_FLOAT;
    img.colorspace = CIMG_CS_SRGB;
    img.pixels_f32 = (f32 *)sys_alloc(4 * sizeof(f32));
    img.pixels_f32[0] = v0.f;
    img.pixels_f32[1] = v1.f;
    img.pixels_f32[2] = v2.f;
    img.pixels_f32[3] = v3.f;
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_BILINEAR;
    opt.wrap_x = PBRT_WRAP_CLAMP;
    opt.wrap_y = PBRT_WRAP_CLAMP;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
    Float got = pbrt_mipmap_lookup_float(&mm, vec2(ux.f, uy.f), vec2(0, 0), vec2(0, 0));
    // CPU bilerp uses four products and three sums. Fusing them changes
    // this particular displacement by one binary32 unit in the last place.
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(Float_to_bits(got) == 0x3feba2d0c673deef);
#else
    EXPECT_TRUE(Float_to_bits(got) == 0x3f5d1686);
#endif
    pbrt_mipmap_destroy(&mm);
    sys_free(img.pixels_f32);
}

/* ============================================================================
 * 3. Procedural Textures, Real Bench Assets, Alpha, BumpMap & NormalMap
 * ============================================================================ */

static void test_image_mapping_derivatives(void) {
    Transform xf = xf_translate(vec3(1, 0, 0));
    PbrtTexEvalCtx ctx = { .dpdx = vec3(0, 2, 3), .dpdy = vec3(1, -1, -2) };
    PbrtTexMapping2D cyl = pbrt_map2d_cylindrical(xf);
    PbrtTexMapping2D sph = pbrt_map2d_spherical(xf);
    Vec2f st, dx, dy;
    pbrt_map2d_eval(&cyl, &ctx, &st, &dx, &dy);
    EXPECT_NEAR_F32(st.x, PBRT_F(0.5), PBRT_F(1e-6));
    EXPECT_NEAR_F32(dx.x, PBRT_INV_PI, PBRT_F(1e-6));
    EXPECT_NEAR_F32(dx.y, PBRT_F(3.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(dy.x, -PBRT_INV_2PI, PBRT_F(1e-6));
    EXPECT_NEAR_F32(dy.y, -PBRT_F(2.0), PBRT_F(1e-6));
    pbrt_map2d_eval(&sph, &ctx, &st, &dx, &dy);
    EXPECT_NEAR_F32(st.x, PBRT_F(0.5), PBRT_F(1e-6));
    EXPECT_TRUE(st.y == 0);
    EXPECT_NEAR_F32(dx.x, -3 * PBRT_INV_PI, PBRT_F(1e-6));
    EXPECT_NEAR_F32(dx.y, PBRT_INV_PI, PBRT_F(1e-6));
    EXPECT_NEAR_F32(dy.x, 2 * PBRT_INV_PI, PBRT_F(1e-6));
    EXPECT_NEAR_F32(dy.y, -PBRT_INV_2PI, PBRT_F(1e-6));

    PbrtTexMapping2D plane = pbrt_map2d_planar(vec3(2, 3, -1), vec3(3, 0, 2),
                                              PBRT_F(0.25), -PBRT_F(0.5));
    plane.texture_from_render = xf;
    pbrt_map2d_eval(&plane, &ctx, &st, &dx, &dy);
    EXPECT_TRUE(st.x == PBRT_F(2.25) && st.y == PBRT_F(2.5));
    EXPECT_TRUE(dx.x == 3 && dx.y == 6 && dy.x == 1 && dy.y == -1);
    for (i32 z = -1; z <= 1; ++z) {
        ctx.p = vec3(-1, 0, (Float)z);
        pbrt_map2d_eval(&sph, &ctx, &st, &dx, &dy);
        EXPECT_NEAR_F64(st.x, (1 - z) * 0.5, 1e-6);
        EXPECT_TRUE(st.y == 0 && dx.x == 0 && dx.y == 0 && dy.x == 0 && dy.y == 0);
        pbrt_map2d_eval(&cyl, &ctx, &st, &dx, &dy);
        EXPECT_NEAR_F64(st.x, 0.5, 1e-6);
        EXPECT_TRUE(st.y == (Float)z && dx.x == 0 && dy.x == 0 && dx.y == 3 && dy.y == -2);
    }
}

static void test_procedural_and_real_textures(void) {
    /* Near a cell boundary the fade weight is sensitive to reassociation. */
    Float noise = pbrt_noise3(vec3(PBRT_F(.28125), -PBRT_F(.0029296875), PBRT_F(1.28125)));
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(noise == -0x1.a5319ffdb349bp-2);
#else
    EXPECT_TRUE(noise == -0x1.a531b4p-2f);
#endif

    PbrtTextureStore store;
    pbrt_tex_store_init(&store);

    PbrtTexMapping2D uv_map = pbrt_map2d_uv(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    PbrtTexMapping3D id_map = pbrt_map3d_identity();
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.25));

    i32 fc0 = pbrt_tex_add_float_constant(&store, PBRT_F(0.2));
    i32 fc1 = pbrt_tex_add_float_constant(&store, PBRT_F(0.8));
    i32 famt = pbrt_tex_add_float_constant(&store, PBRT_F(0.25));
    i32 fmix = pbrt_tex_add_float_mix(&store, fc0, fc1, famt);
    i32 fsc = pbrt_tex_add_float_scale(&store, fmix, fc1);
    i32 fdmix = pbrt_tex_add_float_directionmix(&store, fc1, fc0, vec3(0, 0, 1));
    i32 fbilerp = pbrt_tex_add_float_bilerp(&store, uv_map, PBRT_F(0.0), PBRT_F(1.0), PBRT_F(2.0), PBRT_F(3.0));
    i32 fchk_pt = pbrt_tex_add_float_checkerboard2d(&store, pbrt_map2d_uv(PBRT_F(2.0), PBRT_F(2.0), 0, 0),
                                                    fc0, fc1, PBRT_CHECKER_AA_NONE);
    i32 fchk_aa = pbrt_tex_add_float_checkerboard2d(&store, pbrt_map2d_uv(PBRT_F(2.0), PBRT_F(2.0), 0, 0),
                                                    fc0, fc1, PBRT_CHECKER_AA_CLOSED_FORM);
    i32 fchk_3d = pbrt_tex_add_float_checkerboard3d(&store, id_map, fc0, fc1);
    i32 fdots = pbrt_tex_add_float_dots(&store, pbrt_map2d_uv(PBRT_F(4.0), PBRT_F(4.0), 0, 0), fc1, fc0);
    i32 ffbm = pbrt_tex_add_float_fbm(&store, id_map, 6, PBRT_F(0.5));
    i32 fwrink = pbrt_tex_add_float_wrinkled(&store, id_map, 6, PBRT_F(0.5));
    i32 fwind = pbrt_tex_add_float_windy(&store, id_map);
    i32 fmarb = pbrt_tex_add_float_marble(&store, id_map, 6, PBRT_F(0.5), PBRT_F(1.0), PBRT_F(0.2));

    PbrtTexEvalCtx ctx = {
        .p = vec3(PBRT_F(0.3), PBRT_F(0.7), PBRT_F(1.2)),
        .dpdx = vec3(PBRT_F(0.01), PBRT_F(0.0), PBRT_F(0.0)),
        .dpdy = vec3(PBRT_F(0.0), PBRT_F(0.01), PBRT_F(0.0)),
        .n = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)),
        .uv = vec2(PBRT_F(0.25), PBRT_F(0.25)),
        .dudx = PBRT_F(0.01), .dvdx = PBRT_F(0.0),
        .dudy = PBRT_F(0.0),  .dvdy = PBRT_F(0.01),
        .face_index = 0
    };

    /* Mix: (1 - 0.25)*0.2 + 0.25*0.8 = 0.35 */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fmix, &ctx), PBRT_F(0.35), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fsc, &ctx), PBRT_F(0.28), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fdmix, &ctx), PBRT_F(0.8), PBRT_F(1e-6));
    /* Bilerp at (0.25, 0.25): 0.75*0.75*0 + 0.75*0.25*1 + 0.25*0.75*2 + 0.25*0.25*3 = 0.75 */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fbilerp, &ctx), PBRT_F(0.75), PBRT_F(1e-6));

    /* Checkerboard 2D parity: st=(0.5, 0.5) -> floor(0.5)+floor(0.5)=0 -> tex1 (0.2) */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_pt, &ctx), PBRT_F(0.2), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_aa, &ctx), PBRT_F(0.2), PBRT_F(1e-3));
    ctx.uv = vec2(PBRT_F(0.75), PBRT_F(0.25)); /* st=(1.5, 0.5) -> parity 1 -> tex2 (0.8) */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_pt, &ctx), PBRT_F(0.8), PBRT_F(1e-6));
    /* Huge filter width AA converges to average 0.5 */
    PbrtTexEvalCtx blur_ctx = ctx;
    blur_ctx.dudx = PBRT_F(4.0); blur_ctx.dvdy = PBRT_F(4.0);
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_aa, &blur_ctx), PBRT_F(0.5), PBRT_F(0.05));

    /* Checkerboard 3D at (0.3, 0.7, 1.2) -> (0+0+1)&1 = 1 -> tex2 (0.8) */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_3d, &ctx), PBRT_F(0.8), PBRT_F(0.05));

    /* Procedural noise textures produce finite reasonable values */
    Float v_dots = pbrt_tex_eval_float(&store, fdots, &ctx);
    EXPECT_TRUE(v_dots == PBRT_F(0.2) || v_dots == PBRT_F(0.8));
    EXPECT_TRUE(cf_isfinite(pbrt_tex_eval_float(&store, ffbm, &ctx)));
    EXPECT_TRUE(pbrt_tex_eval_float(&store, fwrink, &ctx) >= PBRT_F(0.0));
    EXPECT_TRUE(cf_isfinite(pbrt_tex_eval_float(&store, fwind, &ctx)));
    Float v_marb = pbrt_tex_eval_float(&store, fmarb, &ctx);
    EXPECT_TRUE(v_marb > PBRT_F(0.2) && v_marb < PBRT_F(1.2));

    /* Spectrum Marble + Checkerboard */
    i32 smarb = pbrt_tex_add_spec_marble(&store, id_map, 6, PBRT_F(0.5), PBRT_F(1.0), PBRT_F(0.2));
    SampledSpectrum smv = pbrt_tex_eval_spectrum(&store, smarb, &ctx, &swl);
    EXPECT_TRUE(spec_min_comp(smv) > PBRT_F(0.0) && spec_max_comp(smv) <= PBRT_F(1.0));

    /* Alpha callback contract PbrtAlphaEvalFn */
    PbrtAlphaEvalFn alpha_fn = pbrt_tex_eval_alpha;
    EXPECT_NEAR_F32(alpha_fn(&store, fc1, vec2(PBRT_F(0.5), PBRT_F(0.5)), 0), PBRT_F(0.8), PBRT_F(1e-6));

    /* Real EXR & PNG textures from pbrt-v4-scenes if present on disk */
    char exr_path[512], png_path[512];
    if (test_scene_asset(exr_path, sizeof(exr_path), "barcelona-pavilion/textures/sky.exr")) {
        PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
        opt.encoding = CIMG_ENC_LINEAR;
        i32 mm_exr = pbrt_tex_store_load_mipmap(&store, exr_path, opt);
        EXPECT_TRUE(mm_exr >= 0);
        i32 stex = pbrt_tex_add_spec_imagemap(&store, uv_map, mm_exr,
                                              PBRT_RGB_SPEC_ILLUMINANT, PBRT_F(1.0), false);
        SampledSpectrum sky = pbrt_tex_eval_spectrum(&store, stex, &ctx, &swl);
        EXPECT_TRUE(!spec_has_nan(sky) && spec_max_comp(sky) > PBRT_F(0.0));
    }
    if (test_scene_asset(png_path, sizeof(png_path), "barcelona-pavilion/textures/Mies-BCN_M01.png")) {
        PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
        opt.encoding = CIMG_ENC_AUTO;
        i32 mm_png = pbrt_tex_store_load_mipmap(&store, png_path, opt);
        EXPECT_TRUE(mm_png >= 0);
        i32 ftex = pbrt_tex_add_float_imagemap(&store, uv_map, mm_png, PBRT_TEX_CH_Y, PBRT_F(1.0), false);
        i32 stex = pbrt_tex_add_spec_imagemap(&store, uv_map, mm_png,
                                              PBRT_RGB_SPEC_ALBEDO, PBRT_F(1.0), false);
        Float fv = pbrt_tex_eval_float(&store, ftex, &ctx);
        SampledSpectrum sv = pbrt_tex_eval_spectrum(&store, stex, &ctx, &swl);
        EXPECT_TRUE(fv >= PBRT_F(0.0) && fv <= PBRT_F(1.01));
        EXPECT_TRUE(!spec_has_nan(sv) && spec_min_comp(sv) >= PBRT_F(0.0));
    }

    pbrt_tex_store_destroy(&store);
}

static void test_bump_and_normal_map(void) {
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);

    /* Analytical linear height ramp: h(u, v) = 0.5*u + 0.25*v via Bilerp(0, 0.25, 0.5, 0.75) */
    i32 bump_id = pbrt_tex_add_float_bilerp(&store, pbrt_map2d_uv(1, 1, 0, 0),
                                            PBRT_F(0.0), PBRT_F(0.25), PBRT_F(0.5), PBRT_F(0.75));

    SurfaceInteraction si = { 0 };
    si.p = vec3(PBRT_F(0.5), PBRT_F(0.5), PBRT_F(0.0));
    si.n = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
    si.uv = vec2(PBRT_F(0.5), PBRT_F(0.5));
    si.dpdu = vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    si.dpdv = vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0));
    si.shading.n = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
    si.shading.dpdu = vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    si.shading.dpdv = vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0));
    si.dudx = PBRT_F(0.02);
    si.dvdy = PBRT_F(0.02);

    pbrt_bump_map(&store, bump_id, &si);
    /* Expected normal: norm((-0.5, -0.25, 1.0)) */
    Vec3f exp_n = v3_norm(vec3(-PBRT_F(0.5), -PBRT_F(0.25), PBRT_F(1.0)));
    EXPECT_NEAR_F32(si.shading.n.x, exp_n.x, PBRT_F(1e-4));
    EXPECT_NEAR_F32(si.shading.n.y, exp_n.y, PBRT_F(1e-4));
    EXPECT_NEAR_F32(si.shading.n.z, exp_n.z, PBRT_F(1e-4));

    /* A flat bump keeps both input derivatives, even on a tilted surface. */
    i32 flat_id = pbrt_tex_add_float_constant(&store, PBRT_F(0.5));
    SurfaceInteraction si_smooth = { 0 };
    si_smooth.n = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
    si_smooth.shading.n = v3_norm(vec3(PBRT_F(0.2), -PBRT_F(0.1), PBRT_F(1.0)));
    si_smooth.shading.dpdu = vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0));
    si_smooth.shading.dpdv = vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0));
    Vec3f saved_ns = si_smooth.shading.n;
    pbrt_bump_map(&store, flat_id, &si_smooth);
    EXPECT_TRUE(si_smooth.shading.dpdu.x == 1 && si_smooth.shading.dpdu.z == 0);
    EXPECT_TRUE(si_smooth.shading.dpdv.y == 1 && si_smooth.shading.dpdv.z == 0);
    EXPECT_TRUE(si_smooth.shading.n.z == 1);

    Frame tilted = frame_from_z(saved_ns);
    si_smooth.shading.n = saved_ns;
    si_smooth.shading.dpdu = tilted.x;
    si_smooth.shading.dpdv = tilted.y;
    pbrt_bump_map(&store, flat_id, &si_smooth);
    EXPECT_NEAR_F32(si_smooth.shading.n.x, saved_ns.x, PBRT_F(1e-5));
    EXPECT_NEAR_F32(si_smooth.shading.n.y, saved_ns.y, PBRT_F(1e-5));
    EXPECT_NEAR_F32(si_smooth.shading.n.z, saved_ns.z, PBRT_F(1e-5));

    /* NormalMap test: uniform tilted tangent normal (0.6, 0.0, 0.8) -> encoded (0.8, 0.5, 0.9) */
    CImage nimg = { 0 };
    nimg.width = 4; nimg.height = 4; nimg.n_channels = 3; nimg.fmt = CIMG_FMT_FLOAT;
    nimg.pixels_f32 = (f32 *)sys_alloc(4 * 4 * 3 * sizeof(f32));
    for (i32 i = 0; i < 16; ++i) {
        nimg.pixels_f32[3 * i + 0] = PBRT_F(0.8);
        nimg.pixels_f32[3 * i + 1] = PBRT_F(0.5);
        nimg.pixels_f32[3 * i + 2] = PBRT_F(0.9);
    }
    PbrtMIPMap nmm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&nmm, &nimg, pbrt_mipmap_options_default()));

    SurfaceInteraction si_nm = { 0 };
    si_nm.n = vec3(0, 0, 1);
    si_nm.uv = vec2(PBRT_F(0.5), PBRT_F(0.5));
    si_nm.shading.n = vec3(0, 0, 1);
    si_nm.shading.dpdu = vec3(1, 0, 0);
    si_nm.shading.dpdv = vec3(0, 1, 0);
    pbrt_normal_map(&nmm, &si_nm);
    EXPECT_NEAR_F32(si_nm.shading.n.x, PBRT_F(0.6), PBRT_F(1e-4));
    EXPECT_NEAR_F32(si_nm.shading.n.y, PBRT_F(0.0), PBRT_F(1e-4));
    EXPECT_NEAR_F32(si_nm.shading.n.z, PBRT_F(0.8), PBRT_F(1e-4));
    EXPECT_NEAR_F32(v3_dot(si_nm.shading.n, si_nm.shading.dpdu), PBRT_F(0.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(v3_dot(si_nm.shading.n, si_nm.shading.dpdv), PBRT_F(0.0), PBRT_F(1e-5));

    // NormalMap takes the given shading tangent, not a pre-projected one.
    si_nm.shading.n = si_nm.n;
    si_nm.shading.dpdu = vec3(3, 0, 4);
    si_nm.shading.dpdv = vec3(0, 2, 0);
    pbrt_normal_map(&nmm, &si_nm);
    Vec3f n_ref = v3_norm(v3_cross(si_nm.shading.dpdu, si_nm.shading.dpdv));
    EXPECT_TRUE(si_nm.shading.n.x == n_ref.x && si_nm.shading.n.z == n_ref.z);
    EXPECT_NEAR_F32(si_nm.shading.n.x, PBRT_F(0.981490592025699), PBRT_F(1e-6));

    pbrt_mipmap_destroy(&nmm);
    sys_free(nimg.pixels_f32);
    pbrt_tex_store_destroy(&store);
}

/* ============================================================================
 * 4. AnimatedTransform Tests
 * ============================================================================ */

/* Direct CPU v4 samples of the moving LookAt pair in the camera parity scenes. */
static void test_camera_trajectory(void) {
    Transform start = xf_invert(xf_look_at(vec3(0, PBRT_F(1.6), -5),
                                          vec3(0, PBRT_F(0.95), PBRT_F(0.5)), vec3(0, 1, 0)));
    Transform end = xf_invert(xf_look_at(vec3(-1, PBRT_F(2.1), PBRT_F(-4.3)),
                                        vec3(PBRT_F(0.1), PBRT_F(0.95), PBRT_F(0.6)), vec3(0, 1, 0)));
    PbrtAnimatedTransform world = pbrt_anim_xf_make(start, 1, end, 3);
    Transform mid = pbrt_anim_xf_interpolate(&world, 2);
    Transform frames[] = { xf_translate(xf_point(&mid, vec3(0, 0, 0))), xf_identity(), mid };
    const Float expected[3][2] = {
#ifdef PBRT_FLOAT_AS_DOUBLE
        { 0.10807253116945663, 4.8934050418925365e-17 },
        { 0.10807253116945663, -0.009933577963054963 },
        { 0.08123823374049227, 0.41867422907585006 },
#else
        { PBRT_F(0.10807252675294876), PBRT_F(1.770547042312387e-10) },
        { PBRT_F(0.10807252675294876), PBRT_F(-0.009933593682944775) },
        { PBRT_F(0.08123824000358582), PBRT_F(0.41867417097091675) },
#endif
    };
    for (int i = 0; i < 3; ++i) {
        Transform inv = xf_invert(frames[i]);
        PbrtAnimatedTransform camera = pbrt_anim_xf_make(scene_compose(inv, start), 1,
                                                         scene_compose(inv, end), 3);
        Transform xf = pbrt_anim_xf_interpolate(&camera, i == 2 ? PBRT_F(2.75) : PBRT_F(2.0));
        EXPECT_TRUE(xf.m.m[0][2] == expected[i][0]);
        EXPECT_TRUE(xf.m_inv.m[0][3] == expected[i][1]);
    }
}

static void test_extreme_camera_transform(void) {
    const Float large = cf_ldexp(PBRT_F(1.0), sizeof(Float) == 4 ? 100 : 700);
    const Float small = PBRT_F(1.0) / large;
    /* Scaling the columns first would round the entire second row to zero. */
    Mat4 a = {{{ large, large, 0, large }, { small, -small, 0, small },
               { 0, 0, large, 2 }, { 0, 0, 0, 1 }}};
    Mat4 inv;
    EXPECT_TRUE(mat4_inverse(a, &inv));
    EXPECT_TRUE(inv.m[0][0] == small / 2 && inv.m[0][1] == large / 2);
    EXPECT_TRUE(inv.m[1][0] == small / 2 && inv.m[1][1] == -large / 2);
    EXPECT_TRUE(inv.m[0][3] == -1 && inv.m[1][3] == 0 && inv.m[2][3] == -2 * small);
    for (int i = 0; i < 2; ++i) {
        Float scale = i ? large : small;
        Mat4 diagonal = xf_scale(scale, scale, scale).m;
        EXPECT_TRUE(mat4_inverse(diagonal, &diagonal));
        EXPECT_TRUE(diagonal.m[0][0] == 1 / scale && diagonal.m[2][2] == 1 / scale);
        diagonal.m[1][1] = 0;
        EXPECT_TRUE(!mat4_inverse(diagonal, &inv));
    }
}

static void test_animated_transform(void) {
    Transform xf0 = xf_translate(vec3(PBRT_F(1.0), PBRT_F(2.0), PBRT_F(3.0)));
    PbrtAnimatedTransform st = pbrt_anim_xf_make(xf0, PBRT_F(0.0), xf0, PBRT_F(1.0));
    EXPECT_TRUE(!st.is_animated);
    Vec3f ps = pbrt_anim_xf_point(&st, vec3(1, 0, 0), PBRT_F(0.5));
    EXPECT_NEAR_F32(ps.x, PBRT_F(2.0), PBRT_F(1e-6));

    /* Animated: translate (0,0,0)->(2,4,6), rotate Z 0->90 deg, scale (1,1,1)->(3,1,1) */
    Transform a0 = xf_identity();
    Transform a1 = xf_compose(xf_translate(vec3(PBRT_F(2.0), PBRT_F(4.0), PBRT_F(6.0))),
                              xf_compose(xf_rotate_z(PBRT_F(90.0)), xf_scale(PBRT_F(3.0), PBRT_F(1.0), PBRT_F(1.0))));
    PbrtAnimatedTransform at = pbrt_anim_xf_make(a0, PBRT_F(0.0), a1, PBRT_F(1.0));
    EXPECT_TRUE(at.is_animated);
    EXPECT_TRUE(at.has_rotation);

    /* Endpoints match exact keyframes */
    Vec3f p0 = pbrt_anim_xf_point(&at, vec3(1, 0, 0), PBRT_F(0.0));
    Vec3f p1 = pbrt_anim_xf_point(&at, vec3(1, 0, 0), PBRT_F(1.0));
    EXPECT_NEAR_F32(p0.x, PBRT_F(1.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(p1.x, PBRT_F(2.0), PBRT_F(1e-4));
    EXPECT_NEAR_F32(p1.y, PBRT_F(7.0), PBRT_F(1e-4)); /* scale x=3 -> rot90 -> (0,3,0) + (2,4,6) = (2,7,6) */
    EXPECT_NEAR_F32(p1.z, PBRT_F(6.0), PBRT_F(1e-4));

    /* Midpoint t=0.5: scale x=2 -> rot45 -> (sqrt2, sqrt2, 0) + (1, 2, 3) */
    Vec3f pm = pbrt_anim_xf_point(&at, vec3(1, 0, 0), PBRT_F(0.5));
    EXPECT_NEAR_F32(pm.x, PBRT_F(1.0) + PBRT_SQRT2, PBRT_F(1e-3));
    EXPECT_NEAR_F32(pm.y, PBRT_F(2.0) + PBRT_SQRT2, PBRT_F(1e-3));
    EXPECT_NEAR_F32(pm.z, PBRT_F(3.0), PBRT_F(1e-4));

    Bounds3f mb = pbrt_anim_xf_motion_bounds(&at, bounds3f_make(vec3(0, 0, 0), vec3(1, 1, 1)));
    EXPECT_TRUE(bounds3f_inside(pm, mb));
}

/* ============================================================================
 * 5. All 5 Pixel Filters & FilterSampler Monte Carlo Integral Check
 * ============================================================================ */

static void test_filters_and_sampler(void) {
    PbrtFilter filters[5];
    pbrt_filter_init_box(&filters[0], vec2(PBRT_F(0.5), PBRT_F(0.5)));
    pbrt_filter_init_triangle(&filters[1], vec2(PBRT_F(2.0), PBRT_F(2.0)));
    pbrt_filter_init_gaussian(&filters[2], vec2(PBRT_F(1.5), PBRT_F(1.5)), PBRT_F(0.5));
    pbrt_filter_init_mitchell(&filters[3], vec2(PBRT_F(2.0), PBRT_F(2.0)), PBRT_F(1.0) / PBRT_F(3.0), PBRT_F(1.0) / PBRT_F(3.0));
    pbrt_filter_init_lanczos(&filters[4], vec2(PBRT_F(4.0), PBRT_F(4.0)), PBRT_F(3.0));

#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[4]), PBRT_F(0x1.02e242p+0), PBRT_F(1e-5));
#else
    /* 64x64 MC integral uses 53-bit RNG draws in FP64 (exact integral ~1.02383). */
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[4]), 1.02383, 0.02);
#endif

    /* v4 Gaussian uses FastExp, both for the edge subtraction and for
     * each table cell. A libm exp here also moves SPPM grid boundaries. */
    Vec2f u_gauss = vec2(PBRT_F(32.5) / 256, PBRT_F(217.5) / 256);
    PbrtFilterSample gs = pbrt_filter_sample(&filters[2], u_gauss);
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[2], u_gauss), PBRT_F(0.137074342), PBRT_F(1e-7));
    EXPECT_NEAR_F32(gs.p.x, -PBRT_F(0.556321753), PBRT_F(4e-7));
    EXPECT_NEAR_F32(gs.p.y,  PBRT_F(0.505180094), PBRT_F(4e-7));
    EXPECT_NEAR_F32(gs.weight, PBRT_F(0.942309699), PBRT_F(4e-7));

    /* CPU v4: the grid and inverse CDF both use separately rounded products. */
    gs = pbrt_filter_sample(&filters[2], vec2(PBRT_F(75.5) / 256, PBRT_F(218.5) / 256));
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(gs.p.x == -0.26444871402216175);
    EXPECT_TRUE(gs.p.y == 0.51370370302134916);
    EXPECT_TRUE(gs.weight == 0.94230969887518512);
#else
    EXPECT_TRUE(gs.p.x == -0.264448643f);
    EXPECT_TRUE(gs.p.y == 0.513703585f);
    EXPECT_TRUE(gs.weight == 0.942309797f);
#endif

    /* Fusing the inverse CDF interpolation moves this sample in both precisions. */
    gs = pbrt_filter_sample(&filters[2], vec2(PBRT_F(194.5) / 256, PBRT_F(30.5) / 256));
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(gs.p.x == PBRT_F(0x1.624407d73730cp-2));
    EXPECT_TRUE(gs.p.y == -PBRT_F(0x1.266cac5cfd91p-1));
    EXPECT_TRUE(gs.weight == PBRT_F(0x1.e2766ab6bebbdp-1));
#else
    EXPECT_TRUE(gs.p.x == PBRT_F(0x1.6244p-2));
    EXPECT_TRUE(gs.p.y == -PBRT_F(0x1.266cbp-1));
    EXPECT_TRUE(gs.weight == PBRT_F(0x1.e2767p-1));
#endif

    /* v4 FilterSampler uses 32 samples per radius unit even for subpixel
     * or wide filters. Check the sign and magnitude of a negative lobe. */
    PbrtFilter wide, narrow;
    pbrt_filter_init_lanczos(&wide, vec2(PBRT_F(9.0), PBRT_F(2.0)), PBRT_F(3.0));
    EXPECT_EQ_I64(wide.sampler.nx, 288);
    PbrtFilterSample lobe = pbrt_filter_sample(&wide, vec2(PBRT_F(0.392578125), PBRT_F(0.001953125)));
    EXPECT_NEAR_F32(lobe.p.x, -PBRT_F(0.15372026), PBRT_F(2e-6));
    EXPECT_NEAR_F32(lobe.p.y, -PBRT_F(1.8553288), PBRT_F(2e-6));
    EXPECT_NEAR_F32(lobe.weight, -PBRT_F(1.8625923), PBRT_F(2e-6));
    pbrt_filter_destroy(&wide);
    /* v4 Mitchell samples above the former total-area and axis limits. */
    pbrt_filter_init_mitchell(&wide, vec2(33, 32), PBRT_F(1.) / 3, PBRT_F(1.) / 3);
    EXPECT_EQ_I64(wide.sampler.nx, 1056);
    EXPECT_EQ_I64(wide.sampler.ny, 1024);
    lobe = pbrt_filter_sample(&wide, vec2(PBRT_F(.125), PBRT_F(.75)));
    EXPECT_NEAR_F32(lobe.p.x, -PBRT_F(8.95789242), PBRT_F(2e-5));
    EXPECT_NEAR_F32(lobe.p.y, PBRT_F(5.16073608), PBRT_F(2e-5));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(lobe.weight, PBRT_F(302.236816406), PBRT_F(1e-4));
#else
    EXPECT_NEAR_F32(lobe.weight, 302.236902925, 1e-4);
#endif
    pbrt_filter_destroy(&wide);
    pbrt_filter_init_mitchell(&wide, vec2(129, 2), PBRT_F(1.) / 3, PBRT_F(1.) / 3);
    EXPECT_EQ_I64(wide.sampler.nx, 4128);
    EXPECT_EQ_I64(wide.sampler.ny, 64);
    lobe = pbrt_filter_sample(&wide, vec2(PBRT_F(.01), PBRT_F(.5)));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(lobe.p.x, -PBRT_F(91.549408), PBRT_F(2e-5));
#else
    EXPECT_NEAR_F32(lobe.p.x, -91.5495987, 1e-3);
#endif
    EXPECT_NEAR_F32(lobe.p.y, -PBRT_F(5.96046448e-08), PBRT_F(2e-5));
    EXPECT_NEAR_F32(lobe.weight, -PBRT_F(73.8430481), PBRT_F(1e-4));
    pbrt_filter_destroy(&wide);
    pbrt_filter_init_gaussian(&narrow, vec2(PBRT_F(0.5), PBRT_F(0.75)), PBRT_F(0.25));
    EXPECT_EQ_I64(narrow.sampler.nx, 16);
    EXPECT_EQ_I64(narrow.sampler.ny, 24);
    pbrt_filter_destroy(&narrow);

    /* Box & Triangle exact values */
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[0], vec2(PBRT_F(0.0), PBRT_F(0.0))), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[0], vec2(PBRT_F(0.6), PBRT_F(0.0))), PBRT_F(0.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[0]), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[1], vec2(PBRT_F(0.0), PBRT_F(0.0))), PBRT_F(4.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[1]), PBRT_F(16.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[3]), PBRT_F(1.0), PBRT_F(1e-6));

    /* Check symmetry, zero outside radius, and FilterSampler Monte Carlo mean/integral */
    PbrtRNG rng = pbrt_rng_make(1234, 5678);
    constexpr i32 N = 20000;
    for (i32 k = 0; k < 5; ++k) {
        const PbrtFilter *f = &filters[k];
        /* Symmetry & support check */
        EXPECT_NEAR_F32(pbrt_filter_eval(f, vec2(PBRT_F(0.3), PBRT_F(0.2))),
                        pbrt_filter_eval(f, vec2(-PBRT_F(0.3), -PBRT_F(0.2))), PBRT_F(1e-6));
        EXPECT_NEAR_F32(pbrt_filter_eval(f, vec2(f->radius.x + PBRT_F(0.1), PBRT_F(0.0))), PBRT_F(0.0), PBRT_F(1e-6));

        f64 sum_w = 0.0, sum_x = 0.0, sum_y = 0.0;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtFilterSample fs = pbrt_filter_sample(f, u);
            EXPECT_TRUE(cf_fabs(fs.p.x) <= f->radius.x + PBRT_F(1e-5));
            EXPECT_TRUE(cf_fabs(fs.p.y) <= f->radius.y + PBRT_F(1e-5));
            sum_w += (f64)fs.weight;
            sum_x += (f64)fs.p.x;
            sum_y += (f64)fs.p.y;
        }
        f64 mean_w = sum_w / (f64)N;
        EXPECT_NEAR_F64(sum_x / (f64)N, 0.0, 0.08);
        EXPECT_NEAR_F64(sum_y / (f64)N, 0.0, 0.08);
        if (k >= 2) {
            /* FilterSampler returns w = f[pi]/pdf -> E[w] == Integral() */
            f64 expected_int = (f64)pbrt_filter_integral(f);
            EXPECT_NEAR_F64(mean_w, expected_int, 0.03 * c_fabs(expected_int) + 0.02);
        } else {
            EXPECT_NEAR_F64(mean_w, 1.0, 1e-6);
        }
        pbrt_filter_destroy(&filters[k]);
    }
}

/* ============================================================================
 * 6. Film Tests (AddSample, Filter-Convolved AddSplat, nikon_d850 WB, EXR/PNG)
 * ============================================================================ */

/* A term 2^-28 as large as the first one disappears in a float sum. Check the
 * buffers directly and also exercise the final double splat + Float RGB add. */
static void test_film_double_accumulators(void) {
    EXPECT_EQ_I64(pbrt_spectral_index(PBRT_F(359.5)), 0);
    EXPECT_EQ_I64(pbrt_spectral_index(PBRT_F(500.49997)), 140);
    EXPECT_EQ_I64(pbrt_spectral_index(PBRT_F(500.5)), 141);
    EXPECT_EQ_I64(pbrt_spectral_index(PBRT_F(830.5)), -1);
    EXPECT_TRUE(pbrt_cie_xyz_eval(PBRT_F(500.5)).y == pbrt_cie_xyz_eval(501).y);
    const PbrtFilmKind kinds[] = { PBRT_FILM_RGB, PBRT_FILM_GBUFFER, PBRT_FILM_SPECTRAL };
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(PBRT_F(0.5), PBRT_F(0.5)));
    for (i32 k = 0; k < 3; ++k) {
        PbrtFilmConfig cfg = pbrt_film_config_default(1, 1);
        cfg.kind = kinds[k];
        PbrtFilm film;
        EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
        SampledWavelengths swl = pbrt_film_sample_wavelengths(&film, PBRT_F(0.42));
        const Float tiny = PBRT_F(0x1p-28);
        const Point2i p = pt2i(0, 0);
        const Vec2f center = vec2(PBRT_F(0.5), PBRT_F(0.5));
        pbrt_film_add_sample(&film, p, spec_splat(PBRT_F(1.0)), &swl, nullptr, PBRT_F(1.0));
        pbrt_film_add_sample(&film, p, spec_splat(PBRT_F(1.0)), &swl, nullptr, tiny);
        f64 w = film.rgb_pixels ? u64_to_f64(film.rgb_pixels->weight_sum) :
                film.gbuf_pixels ? film.gbuf_pixels->weight_sum : u64_to_f64(film.spec_pixels->rgb_weight_sum);
        EXPECT_TRUE(w == 1.0 + tiny);
        _Atomic u64 *splat = film.rgb_pixels ? film.rgb_pixels->splat_rgb :
                             film.gbuf_pixels ? film.gbuf_pixels->splat_rgb : film.spec_pixels->splat_rgb;
        pbrt_film_add_splat(&film, center, spec_splat(PBRT_F(1.0)), &swl);
        f64 first = u64_to_f64(splat[1]);
        EXPECT_TRUE(first > 0.0);
        f64 bucket = 0;
        if (film.bucket_splats)
            for (i32 b = 0; b < film.n_buckets; ++b) bucket += u64_to_f64(film.bucket_splats[b]);
        pbrt_film_add_splat(&film, center, spec_splat(tiny), &swl);
        EXPECT_TRUE(u64_to_f64(splat[1]) == first + tiny * first);
        if (film.bucket_splats) {
            f64 sum = 0;
            for (i32 b = 0; b < film.n_buckets; ++b) sum += u64_to_f64(film.bucket_splats[b]);
            EXPECT_TRUE(bucket > 0 && sum == bucket + tiny * bucket);
        }
        pbrt_film_reset(&film);
        EXPECT_TRUE(u64_to_f64(splat[1]) == 0.0);
        if (film.bucket_splats)
            for (i32 b = 0; b < film.n_buckets; ++b) EXPECT_TRUE(film.bucket_splats[b] == 0);
        if (film.rgb_pixels) {
            // A Float * Float product rounds before promotion to double.
            SampledSpectrum L = spec_splat(PBRT_F(0.7));
            Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film.sensor, L, &swl);
            pbrt_film_add_sample(&film, p, L, &swl, nullptr, PBRT_F(0.3));
            EXPECT_TRUE(u64_to_f64(film.rgb_pixels->rgb_sum[0]) == (f64)(rgb.x * PBRT_F(0.3)));
            pbrt_film_reset(&film);  // isolate the cancellation check from the sensor sample
            film.rgb_pixels->rgb_sum[0] = f64_to_u64(-1.0);
            film.rgb_pixels->weight_sum = f64_to_u64(1.0);
            splat[0] = f64_to_u64(1.0 + tiny);
            Vec3f expected = mat3_mul_vec(film.output_rgb_from_sensor_rgb, vec3(tiny, 0, 0));
            Vec3f actual = pbrt_film_get_pixel_rgb(&film, p, PBRT_F(1.0));
            EXPECT_TRUE(actual.x != 0 && actual.x == expected.x);
        }
        pbrt_film_destroy(&film);
    }
    pbrt_filter_destroy(&box);
}

static void test_film_rgb_splat_sensor_io(void) {
    PbrtFilter gauss;
    pbrt_filter_init_gaussian(&gauss, vec2(PBRT_F(1.5), PBRT_F(1.5)), PBRT_F(0.5));

    PbrtFilmConfig cfg = pbrt_film_config_default(16, 16);
    cfg.write_fp16 = false;
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &gauss));

    /* Constant D65 white spectrum -> sensor RGB -> output sRGB ~ (1, 1, 1) */
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.42));
    PbrtSpectrum d65_spec = pbrt_spec_rgb_illuminant(vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)), PBRT_CS_SRGB);
    SampledSpectrum L_white = pbrt_spectrum_eval(&d65_spec, &swl);

    /* Test filter-convolved AddSplat at center of pixel (8, 8) -> p_film = (8.5, 8.5) */
    pbrt_film_add_splat(&film, vec2(PBRT_F(8.5), PBRT_F(8.5)), L_white, &swl);

    Vec3f c_center = pbrt_film_get_pixel_rgb(&film, pt2i(8, 8), PBRT_F(1.0));
    Vec3f c_adj    = pbrt_film_get_pixel_rgb(&film, pt2i(9, 8), PBRT_F(1.0));
    Vec3f c_diag   = pbrt_film_get_pixel_rgb(&film, pt2i(9, 9), PBRT_F(1.0));
    Vec3f c_far    = pbrt_film_get_pixel_rgb(&film, pt2i(11, 8), PBRT_F(1.0));

    EXPECT_TRUE(c_center.y > c_adj.y && c_adj.y > c_diag.y && c_diag.y > PBRT_F(0.0));
    EXPECT_NEAR_F32(c_far.y, PBRT_F(0.0), PBRT_F(1e-6));

    /* Sum of splat energy across all pixels equals ~ToOutputRGB(L_white) */
    Vec3f ref_rgb = pbrt_film_to_output_rgb(&film, L_white, &swl);
    Vec3f sum_rgb = vec3(0, 0, 0);
    for (i32 y = 0; y < 16; ++y)
        for (i32 x = 0; x < 16; ++x)
            sum_rgb = v3_add(sum_rgb, pbrt_film_get_pixel_rgb(&film, pt2i(x, y), PBRT_F(1.0)));
    EXPECT_NEAR_F32(sum_rgb.x, ref_rgb.x, PBRT_F(0.05) * cf_fabs(ref_rgb.x) + PBRT_F(1e-3));
    EXPECT_NEAR_F32(sum_rgb.y, ref_rgb.y, PBRT_F(0.05) * cf_fabs(ref_rgb.y) + PBRT_F(1e-3));
    EXPECT_NEAR_F32(sum_rgb.z, ref_rgb.z, PBRT_F(0.05) * cf_fabs(ref_rgb.z) + PBRT_F(1e-3));

    /* AddSample across entire film & test EXR + PNG roundtrip */
    pbrt_film_reset(&film);
    for (i32 y = 0; y < 16; ++y) {
        for (i32 x = 0; x < 16; ++x) {
            PbrtSpectrum sp = pbrt_spec_rgb_illuminant(
                vec3((Float)x / PBRT_F(15.0), (Float)y / PBRT_F(15.0), PBRT_F(0.5)), PBRT_CS_SRGB);
            for (i32 s = 0; s < 32; ++s) {
                SampledWavelengths w = pbrt_film_sample_wavelengths(&film, ((Float)s + PBRT_F(0.5)) / PBRT_F(32.0));
                pbrt_film_add_sample(&film, pt2i(x, y), pbrt_spectrum_eval(&sp, &w), &w, nullptr, PBRT_F(1.0));
            }
        }
    }

    const char *exr_out = "build/test_tmp/test_tex_film_rgb.exr";
    const char *png_out = "build/test_tmp/test_tex_film_rgb.png";
    EXPECT_TRUE(pbrt_film_write_image(&film, exr_out, PBRT_F(1.0)));
    EXPECT_TRUE(pbrt_film_write_image(&film, png_out, PBRT_F(1.0)));

    CImage r_exr = { 0 }, r_png = { 0 };
    EXPECT_TRUE(c_image_read(exr_out, CIMG_ENC_LINEAR, PBRT_F(0.0), &r_exr));
    EXPECT_EQ_I64(r_exr.width, 16);
    EXPECT_EQ_I64(r_exr.height, 16);
    Vec3f px77 = pbrt_film_get_pixel_rgb(&film, pt2i(7, 7), PBRT_F(1.0));
    usize off77 = (7 * 16 + 7) * (usize)r_exr.n_channels;
    EXPECT_NEAR_F32(r_exr.pixels_f32[off77 + 0], px77.x, PBRT_F(1e-4));
    EXPECT_NEAR_F32(r_exr.pixels_f32[off77 + 1], px77.y, PBRT_F(1e-4));
    EXPECT_NEAR_F32(r_exr.pixels_f32[off77 + 2], px77.z, PBRT_F(1e-4));
    c_image_free(&r_exr);

    EXPECT_TRUE(c_image_read(png_out, CIMG_ENC_AUTO, PBRT_F(0.0), &r_png));
    EXPECT_EQ_I64(r_png.width, 16);
    EXPECT_EQ_I64(r_png.height, 16);
    c_image_free(&r_png);

    pbrt_film_destroy(&film);

    /* nikon_d850 camera sensor + white balance check (6500K vs 3200K) */
    PbrtFilmConfig cfg_6500 = pbrt_film_config_default(4, 4);
    cfg_6500.sensor_name = "nikon_d850";
    cfg_6500.whitebalance = PBRT_F(6500.0);
    PbrtFilmConfig cfg_3200 = cfg_6500;
    cfg_3200.whitebalance = PBRT_F(3200.0);

    PbrtFilm f65, f32k;
    EXPECT_TRUE(pbrt_film_init(&f65, &cfg_6500, &gauss));
    EXPECT_TRUE(pbrt_film_init(&f32k, &cfg_3200, &gauss));

    for (i32 s = 0; s < 64; ++s) {
        SampledWavelengths w = pbrt_swl_sample_visible(((Float)s + PBRT_F(0.5)) / PBRT_F(64.0));
        SampledSpectrum L = pbrt_spectrum_eval(&d65_spec, &w);
        pbrt_film_add_sample(&f65, pt2i(0, 0), L, &w, nullptr, PBRT_F(1.0));
        pbrt_film_add_sample(&f32k, pt2i(0, 0), L, &w, nullptr, PBRT_F(1.0));
    }
    Vec3f wb65 = pbrt_film_get_pixel_rgb(&f65, pt2i(0, 0), PBRT_F(1.0));
    Vec3f wb32 = pbrt_film_get_pixel_rgb(&f32k, pt2i(0, 0), PBRT_F(1.0));
    /* Under 6500K WB, D65 white is balanced (R ~= G ~= B); under 3200K WB, D65 shifts blue (B > R) */
    EXPECT_NEAR_F32(wb65.x / wb65.y, PBRT_F(1.0), PBRT_F(0.08));
    EXPECT_NEAR_F32(wb65.z / wb65.y, PBRT_F(1.0), PBRT_F(0.08));
    EXPECT_TRUE(wb32.z > wb32.x * PBRT_F(1.4));

    pbrt_film_destroy(&f65);
    pbrt_film_destroy(&f32k);

    /* GBufferFilm & SpectralFilm multi-channel EXR write/read check */
    // For samples 1 and 3, variance / mean is 1 (not variance / mean^2).
    PbrtVarianceEst ve = { .count = 2, .mean = PBRT_F(2.0), .s = PBRT_F(2.0) };
    EXPECT_TRUE(pbrt_variance(&ve) == PBRT_F(2.0) && pbrt_relative_variance(&ve) == PBRT_F(1.0));
    ve.mean = PBRT_F(0.0);
    EXPECT_TRUE(pbrt_relative_variance(&ve) == PBRT_F(0.0));
    PbrtFilmConfig gcfg = pbrt_film_config_default(8, 8);
    gcfg.kind = PBRT_FILM_GBUFFER;
    PbrtFilm gfilm;
    EXPECT_TRUE(pbrt_film_init(&gfilm, &gcfg, &gauss));
    SurfaceInteraction si = { 0 };
    si.p = vec3(1, 2, 3); si.n = vec3(0, 0, 1); si.shading.n = vec3(0, 0, 1);
    si.wo = vec3(0, 0, 1); si.uv = vec2(PBRT_F(0.5), PBRT_F(0.5));
    PbrtVisibleSurface vs = pbrt_visible_surface_from_si(&si, spec_splat(PBRT_F(0.5)));
    pbrt_film_add_sample(&gfilm, pt2i(2, 3), L_white, &swl, &vs, PBRT_F(1.0));
    EXPECT_TRUE(pbrt_film_write_image(&gfilm, "build/test_tmp/test_tex_film_gbuf.exr", PBRT_F(1.0)));
    CImage rg = { 0 };
    EXPECT_TRUE(c_image_read("build/test_tmp/test_tex_film_gbuf.exr", CIMG_ENC_LINEAR, PBRT_F(0.0), &rg));
    EXPECT_EQ_I64(rg.width, 8);
    EXPECT_EQ_I64(rg.height, 8);
    c_image_free(&rg);
    /* Also verify FLOAT (savefp16=false) multichannel EXR pixel & header fidelity in FP64 */
    gfilm.write_fp16 = false;
    gfilm.render_time_sec = PBRT_F(1.25);
    EXPECT_TRUE(pbrt_film_write_image(&gfilm, "build/test_tmp/test_tex_film_gbuf_f32.exr", PBRT_F(1.0)));
    CImage rg32 = { 0 };
    EXPECT_TRUE(c_image_read("build/test_tmp/test_tex_film_gbuf_f32.exr", CIMG_ENC_LINEAR, PBRT_F(0.0), &rg32));
    EXPECT_EQ_I64(rg32.width, 8);
    EXPECT_EQ_I64(rg32.height, 8);
    Vec3f gpx = pbrt_film_get_pixel_rgb(&gfilm, pt2i(2, 3), PBRT_F(1.0));
    usize goff = (3 * 8 + 2) * (usize)rg32.n_channels;
    EXPECT_NEAR_F32(rg32.pixels_f32[goff + 0], gpx.x, PBRT_F(1e-4));
    EXPECT_NEAR_F32(rg32.pixels_f32[goff + 1], gpx.y, PBRT_F(1e-4));
    EXPECT_NEAR_F32(rg32.pixels_f32[goff + 2], gpx.z, PBRT_F(1e-4));
    c_image_free(&rg32);
    pbrt_film_destroy(&gfilm);

    PbrtFilmConfig scfg = pbrt_film_config_default(8, 8);
    scfg.kind = PBRT_FILM_SPECTRAL;
    scfg.n_buckets = 16;
    scfg.write_fp16 = false;
    PbrtFilm sfilm;
    EXPECT_TRUE(pbrt_film_init(&sfilm, &scfg, &gauss));
    SampledWavelengths sw_u = pbrt_film_sample_wavelengths(&sfilm, PBRT_F(0.3));
    EXPECT_NEAR_F32(sw_u.pdf[0], PBRT_F(1.0) / (PBRT_F(830.0) - PBRT_F(360.0)), PBRT_F(1e-6));
    pbrt_film_add_sample(&sfilm, pt2i(1, 1), spec_splat(PBRT_F(0.5)), &sw_u, nullptr, PBRT_F(1.0));
    EXPECT_TRUE(pbrt_film_write_image(&sfilm, "build/test_tmp/test_tex_film_spec.exr", PBRT_F(1.0)));
    CImage rs = { 0 };
    EXPECT_TRUE(c_image_read("build/test_tmp/test_tex_film_spec.exr", CIMG_ENC_LINEAR, PBRT_F(0.0), &rs));
    EXPECT_EQ_I64(rs.width, 8);
    Vec3f spx = pbrt_film_get_pixel_rgb(&sfilm, pt2i(1, 1), PBRT_F(1.0));
    usize soff = (1 * 8 + 1) * (usize)rs.n_channels;
    EXPECT_NEAR_F32(rs.pixels_f32[soff + 0], spx.x, PBRT_F(1e-4));
    EXPECT_NEAR_F32(rs.pixels_f32[soff + 1], spx.y, PBRT_F(1e-4));
    EXPECT_NEAR_F32(rs.pixels_f32[soff + 2], spx.z, PBRT_F(1e-4));
    c_image_free(&rs);
    /* Verify 16-bucket spectral EXR channel names use IEEE round-half-to-even
     * (bucket 1 center = 404.0625 nm -> S0.404,062nm matching v4 & ll, not S0.404,063nm). */
    usize raw_sz = 0;
    u8 *raw_exr = sys_read_entire_file("build/test_tmp/test_tex_film_spec.exr", &raw_sz);
    EXPECT_TRUE(raw_exr != nullptr && raw_sz > 64);
    if (raw_exr) {
        const char *want = "S0.404,062nm";
        const char *bad  = "S0.404,063nm";
        usize wlen = strlen(want);
        bool found_want = false, found_bad = false;
        for (usize i = 0; i + wlen <= raw_sz; ++i) {
            if (memcmp(raw_exr + i, want, wlen) == 0) found_want = true;
            if (memcmp(raw_exr + i, bad,  wlen) == 0) found_bad  = true;
        }
        EXPECT_TRUE(found_want && !found_bad);
        sys_free(raw_exr);
    }
    (void)sys_unlink("build/test_tmp/test_tex_film_gbuf.exr");
    (void)sys_unlink("build/test_tmp/test_tex_film_gbuf_f32.exr");
    (void)sys_unlink("build/test_tmp/test_tex_film_spec.exr");
    pbrt_film_destroy(&sfilm);

    // Multiplying after division would round down to bucket 6 instead of 7.
    scfg.n_buckets = 9;
    EXPECT_TRUE(pbrt_film_init(&sfilm, &scfg, &gauss));
    sw_u.lambda = spec_splat(PBRT_F(725.5555419921875));
    pbrt_film_add_sample(&sfilm, pt2i(0, 0), spec_splat(PBRT_F(1.0)), &sw_u, nullptr, PBRT_F(1.0));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[7]) == 4.0);
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[6]) == 0.0);
#else
    /* 725.5555419921875 < 360 + 7*470/9 = 725.5555555555555 in exact FP64 -> bucket 6. */
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[6]) == 4.0);
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[7]) == 0.0);
    sw_u.lambda = spec_splat(360.0 + 7.0 * 470.0 / 9.0);
    pbrt_film_add_sample(&sfilm, pt2i(0, 0), spec_splat(1.0), &sw_u, nullptr, 1.0);
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[7]) == 4.0);
#endif
    pbrt_film_destroy(&sfilm);
    scfg.n_buckets = 0;
    EXPECT_TRUE(!pbrt_film_init(&sfilm, &scfg, &gauss));

    pbrt_filter_destroy(&gauss);
}

/* ============================================================================
 * 7. Camera Tests (Perspective We/PDF_We/SampleWi, Orthographic, Spherical, Realistic)
 * ============================================================================ */

static void test_differential_filter_disable(void) {
    SurfaceInteraction si = {};
    si.p = vec3(0, 0, 2);
    si.n = vec3(0, 0, 1);
    si.dpdu = vec3(1, 0, 0);
    si.dpdv = vec3(0, 1, 0);
    RayDiff rd = { .has_diffs = true, .rx_d = { 1, 2, 1 }, .ry_d = { 3, 4, 1 } };
    /* Projected and approximate photon footprints both disappear. */
    PbrtCamera cam = {};
    cam.render_from_camera = pbrt_anim_xf_static(xf_identity());
    cam.min_pos_diff_x = vec3(2, 4, 0);
    cam.min_pos_diff_y = vec3(6, 8, 0);
    for (i32 i = 0; i < 2; ++i) {
        const RayDiff *input = i ? nullptr : &rd;
        pbrt_si_compute_differentials(&si, input, &cam, 1, false);
        EXPECT_TRUE(si.dudx == 2 && si.dvdx == 4 && si.dudy == 6 && si.dvdy == 8);
        pbrt_si_compute_differentials(&si, input, &cam, 1, true);
        EXPECT_TRUE(v3_len_sq(si.dpdx) == 0 && v3_len_sq(si.dpdy) == 0);
        EXPECT_TRUE(si.dudx == 0 && si.dvdx == 0 && si.dudy == 0 && si.dvdy == 0);
        EXPECT_TRUE(si.n.z == 1);
    }
}

static void test_differential_plane(void) {
    /* v4 Dot(Normal3f, Vector3f) compensates the inner products. */
    SurfaceInteraction si = {};
    si.p = vec3(1.75f, 0.25f, 0);
    si.n = vec3(0.6f, 0.8f, 0);
    si.dpdu = vec3(-0.8f, 0.6f, 0);
    si.dpdv = vec3(0, 0, 1);
    RayDiff rd = { .has_diffs = true, .rx_d = { 0, 1, 0 }, .ry_d = { 0, 1, 0 } };
    pbrt_si_compute_differentials(&si, &rd, nullptr, 1, false);
    EXPECT_TRUE(cf_fabs(si.dpdx.y - 1.3125f) < 5e-8f);
    EXPECT_TRUE(si.dpdy.y == si.dpdx.y);
}

/* On this equal-area camera the 256-point diagonal misses the minimum.
   Keep the oracle separate from the sample count in the constructor. */
static void test_camera_minimum_differentials(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(PBRT_F(0.5), PBRT_F(0.5)));
    PbrtFilmConfig cfg = pbrt_film_config_default(517, 363);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    PbrtCamera cam;
    EXPECT_TRUE(pbrt_camera_init_spherical(&cam, &id, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                           PBRT_SPHERICAL_EQUAL_AREA));
    SampledWavelengths w = pbrt_swl_sample_visible(PBRT_F(0.5));
    Vec3f best_x = vec3(PBRT_INF, PBRT_INF, PBRT_INF), best_y = best_x;
    for (i32 i = 0; i < 512; ++i) {
        Float t = (Float)i / PBRT_F(511.0);
        PbrtCameraSample probe = { vec2(t * PBRT_F(517.0), t * PBRT_F(363.0)), vec2(PBRT_F(0.5), PBRT_F(0.5)), PBRT_F(0.5), PBRT_F(1.0) };
        RayDiff aux;
        EXPECT_TRUE(pbrt_camera_generate_ray_diff(&cam, probe, &w, &aux) > PBRT_F(0.0) && aux.has_diffs);
        Vec3f d = v3_norm(aux.ray.d);
        Frame frame = frame_from_z(d);
        Vec3f base = frame_to_local(frame, d);
        Vec3f dx = v3_sub(v3_norm(frame_to_local(frame, v3_norm(aux.rx_d))), base);
        Vec3f dy = v3_sub(v3_norm(frame_to_local(frame, v3_norm(aux.ry_d))), base);
        if (v3_len(dx) < v3_len(best_x)) best_x = dx;
        if (v3_len(dy) < v3_len(best_y)) best_y = dy;
    }
    EXPECT_NEAR_F32(v3_len(v3_sub(cam.min_dir_diff_x, best_x)), PBRT_F(0.0), PBRT_F(1e-8));
    EXPECT_NEAR_F32(v3_len(v3_sub(cam.min_dir_diff_y, best_y)), PBRT_F(0.0), PBRT_F(1e-8));
    pbrt_camera_destroy(&cam);
    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_perspective_oblique_raster(void) {
    /* A recorded CPU v4 sample distinguishes component division by w from
     * multiplication by a rounded reciprocal in cameraFromRaster. */
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(PBRT_F(0.5), PBRT_F(0.5)));
    PbrtFilmConfig cfg = pbrt_film_config_default(24, 16);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    PbrtCamera cam;
    Bounds2f sw = pbrt_camera_default_screen_window(film.full_resolution, PBRT_F(0.0));
    EXPECT_TRUE(pbrt_camera_init_perspective(&cam, &id, &film, 0, 1, -1, 36, sw, 0, 10));
    PbrtCameraSample s = { vec2(PBRT_F(3.65653467), PBRT_F(9.34346581)), vec2(PBRT_F(0.5), PBRT_F(0.5)), PBRT_F(0.5), PBRT_F(1.0) };
    SampledWavelengths w = pbrt_swl_sample_visible(PBRT_F(0.5));
    Ray r;
    RayDiff d;
    EXPECT_TRUE(pbrt_camera_generate_ray(&cam, s, &w, &r) == PBRT_F(1.0));
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&cam, s, &w, &d) == PBRT_F(1.0) && d.has_diffs);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(r.d.x == -PBRT_F(0.32051512599) && r.d.y == -PBRT_F(0.0516093820333) && r.d.z == PBRT_F(0.945836365223));
    EXPECT_TRUE(d.ray.d.x == r.d.x && d.ray.d.y == r.d.y && d.ray.d.z == r.d.z);
    EXPECT_TRUE(d.rx_d.x == -PBRT_F(0.28542304039) && d.ry_d.y == -PBRT_F(0.0897805989));
#else
    /* v4 uses the promoted near-plane literal 1e-2f even in double mode. */
    PbrtCameraSample corner = s;
    corner.p_film = vec2(0, 0);
    Ray corner_ray;
    EXPECT_TRUE(pbrt_camera_generate_ray(&cam, corner, &w, &corner_ray) == 1);
    EXPECT_TRUE(corner_ray.d.z == 0x1.b9c9b9c4ff281p-1);
    EXPECT_NEAR_F32(r.d.x, -0.32051512599, 1e-6);
    EXPECT_NEAR_F32(r.d.y, -0.0516093820333, 1e-6);
    EXPECT_NEAR_F32(r.d.z, 0.945836365223, 1e-6);
    EXPECT_TRUE(d.ray.d.x == r.d.x && d.ray.d.y == r.d.y && d.ray.d.z == r.d.z);
    EXPECT_NEAR_F32(d.rx_d.x, -0.28542304039, 1e-6);
    EXPECT_NEAR_F32(d.ry_d.y, -0.0897805989, 1e-6);
#endif
    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_cameras_projective_and_spherical(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(PBRT_F(0.5), PBRT_F(0.5)));
    PbrtFilmConfig fcfg = pbrt_film_config_default(640, 480);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &fcfg, &box));

    Bounds2f sw = pbrt_camera_default_screen_window(film.full_resolution, PBRT_F(0.0));
    PbrtAnimatedTransform cam_xf = pbrt_anim_xf_static(xf_translate(vec3(PBRT_F(1.0), PBRT_F(2.0), -PBRT_F(5.0))));
    SampledWavelengths w = pbrt_swl_sample_visible(PBRT_F(0.5));

    /* Perspective pinhole */
    PbrtCamera pcam;
    EXPECT_TRUE(pbrt_camera_init_perspective(&pcam, &cam_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                             PBRT_F(90.0), sw, PBRT_F(0.0), PBRT_F(10.0)));

    PbrtCameraSample cs = { vec2(PBRT_F(320.0), PBRT_F(240.0)), vec2(PBRT_F(0.5), PBRT_F(0.5)), PBRT_F(0.5), PBRT_F(1.0) };
    Ray r;
    EXPECT_NEAR_F32(pbrt_camera_generate_ray(&pcam, cs, &w, &r), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(r.o.x, PBRT_F(1.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(r.o.y, PBRT_F(2.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(r.o.z, -PBRT_F(5.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(r.d.x, PBRT_F(0.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(r.d.y, PBRT_F(0.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(r.d.z, PBRT_F(1.0), PBRT_F(1e-5));

    /* Ray differential matches offset GenerateRay */
    RayDiff rd;
    EXPECT_NEAR_F32(pbrt_camera_generate_ray_diff(&pcam, cs, &w, &rd), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_TRUE(rd.has_diffs);
    PbrtCameraSample cs_x = cs; cs_x.p_film.x += PBRT_F(1.0);
    Ray rx;
    pbrt_camera_generate_ray(&pcam, cs_x, &w, &rx);
    EXPECT_NEAR_F32(rd.rx_d.x, rx.d.x, PBRT_F(1e-5));
    EXPECT_NEAR_F32(rd.rx_d.y, rx.d.y, PBRT_F(1e-5));
    EXPECT_NEAR_F32(rd.rx_d.z, rx.d.z, PBRT_F(1e-5));

    /* Perspective We / PDF_We / SampleWi consistency (pinhole & DOF) */
    for (i32 mode = 0; mode < 2; ++mode) {
        PbrtCamera cam_t;
        Float lr = (mode == 0) ? PBRT_F(0.0) : PBRT_F(0.08);
        EXPECT_TRUE(pbrt_camera_init_perspective(&cam_t, &cam_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                                 PBRT_F(60.0), sw, lr, PBRT_F(6.0)));

        /* Generate off-axis ray and check We / (pdf_pos * pdf_dir) == 1 / cos_theta */
        PbrtCameraSample s_off = { vec2(PBRT_F(420.0), PBRT_F(180.0)), vec2(PBRT_F(0.3), PBRT_F(0.7)), PBRT_F(0.2), PBRT_F(1.0) };
        Ray r_off;
        EXPECT_TRUE(pbrt_camera_generate_ray(&cam_t, s_off, &w, &r_off) > PBRT_F(0.0));

        Vec2f p_ras;
        SampledSpectrum We = pbrt_camera_we(&cam_t, r_off, &p_ras);
        Float pdf_pos = PBRT_F(0.0), pdf_dir = PBRT_F(0.0);
        pbrt_camera_pdf_we(&cam_t, r_off, &pdf_pos, &pdf_dir);
        EXPECT_TRUE(We[0] > PBRT_F(0.0) && pdf_pos > PBRT_F(0.0) && pdf_dir > PBRT_F(0.0));
        EXPECT_NEAR_F32(p_ras.x, PBRT_F(420.0), PBRT_F(1e-2));
        EXPECT_NEAR_F32(p_ras.y, PBRT_F(180.0), PBRT_F(1e-2));

        Vec3f fwd = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
        Float cos_t = v3_dot(r_off.d, fwd);
        EXPECT_NEAR_F32(We[0] / (pdf_pos * pdf_dir), PBRT_F(1.0) / cos_t, PBRT_F(1e-4));

        /* SampleWi from point on ray at t=6.0 (focal plane): recovers exact p_raster & We */
        Vec3f p_ref = ray_at(r_off, PBRT_F(6.0));
        PbrtCameraWiSample wi_s;
        EXPECT_TRUE(pbrt_camera_sample_wi(&cam_t, p_ref, vec3(0, 0, -1), PBRT_F(0.2),
                                          vec2(PBRT_F(0.3), PBRT_F(0.7)), &wi_s));
        EXPECT_NEAR_F32(wi_s.p_raster.x, PBRT_F(420.0), PBRT_F(1e-2));
        EXPECT_NEAR_F32(wi_s.p_raster.y, PBRT_F(180.0), PBRT_F(1e-2));
        EXPECT_NEAR_F32(wi_s.Wi[0], We[0], PBRT_F(1e-3) * We[0] + PBRT_F(1e-4));
        EXPECT_TRUE(wi_s.pdf > PBRT_F(0.0));

        pbrt_camera_destroy(&cam_t);
    }
    pbrt_camera_destroy(&pcam);

    /* Orthographic camera */
    PbrtCamera ocam;
    PbrtAnimatedTransform id_xf = pbrt_anim_xf_static(xf_identity());
    EXPECT_TRUE(pbrt_camera_init_orthographic(&ocam, &id_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                              sw, PBRT_F(0.0), PBRT_F(10.0)));
    Ray r0, r1;
    pbrt_camera_generate_ray(&ocam, (PbrtCameraSample){ vec2(100, 100), vec2(PBRT_F(0.5), PBRT_F(0.5)), 0, 1 }, &w, &r0);
    pbrt_camera_generate_ray(&ocam, (PbrtCameraSample){ vec2(500, 300), vec2(PBRT_F(0.5), PBRT_F(0.5)), 0, 1 }, &w, &r1);
    EXPECT_NEAR_F32(r0.d.z, PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(r1.d.z, PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_TRUE(r1.o.x > r0.o.x && r1.o.y < r0.o.y);
    pbrt_camera_destroy(&ocam);

    /* Spherical camera: EquiRectangular & EqualArea */
    PbrtCamera scam_eq, scam_ea;
    EXPECT_TRUE(pbrt_camera_init_spherical(&scam_eq, &id_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                           PBRT_SPHERICAL_EQUIRECTANGULAR));
    EXPECT_TRUE(pbrt_camera_init_spherical(&scam_ea, &id_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                           PBRT_SPHERICAL_EQUAL_AREA));
    Ray req, rea;
    RayDiff rdeq, rdea;
    EXPECT_NEAR_F32(pbrt_camera_generate_ray(&scam_eq, cs, &w, &req), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_camera_generate_ray(&scam_ea, cs, &w, &rea), PBRT_F(1.0), PBRT_F(1e-6));
    EXPECT_NEAR_F32(v3_len(req.d), PBRT_F(1.0), PBRT_F(1e-5));
    EXPECT_NEAR_F32(v3_len(rea.d), PBRT_F(1.0), PBRT_F(1e-5));
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&scam_eq, cs, &w, &rdeq) > PBRT_F(0.0) && rdeq.has_diffs);
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&scam_ea, cs, &w, &rdea) > PBRT_F(0.0) && rdea.has_diffs);
    pbrt_camera_destroy(&scam_eq);
    pbrt_camera_destroy(&scam_ea);

    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_normal_map_native_grid(void) {
    // v4 samples the original image even if normal maps and ordinary textures
    // share the same file. A 3x1 map exercises the non-power-of-two repeat seam.
    f32 pixels[] = {1,0,0, 0,1,0, 0,0,1};
    CImage img = { .width=3, .height=1, .n_channels=3, .fmt=CIMG_FMT_HALF, .pixels_f32=pixels };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_LINEAR;
    opt.normal_map = true;
    PbrtMIPMap mm;
    bool ok = pbrt_mipmap_init_from_image(&mm, &img, opt);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(mm.n_levels, 1);
    EXPECT_EQ_I64(mm.levels[0].width, 3);
    Vec3f middle = pbrt_mipmap_lookup_normal(&mm, vec2(0.5f, 0.5f));
    EXPECT_TRUE(middle.x == 0 && middle.y == 1 && middle.z == 0);
    Vec3f seam = pbrt_mipmap_lookup_normal(&mm, vec2(-1, 0.5f));
    EXPECT_TRUE(seam.x == 0.5f && seam.y == 0 && seam.z == 0.5f);
    pbrt_mipmap_destroy(&mm);
}

static void test_normal_map_linear_bytes(void) {
    u8 values[256 * 3];
    for (i32 i = 0; i < 256; ++i)
        values[3*i] = values[3*i + 1] = values[3*i + 2] = (u8)i;
    CImage img = { .width=16, .height=16, .n_channels=3, .fmt=CIMG_FMT_U8, .pixels_u8=values };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_LINEAR;
    PbrtMIPMap mm;
    bool ok = pbrt_mipmap_init_from_image(&mm, &img, opt);
    EXPECT_TRUE(ok);
    if (!ok) return;
    for (i32 i = 0; i < 256; ++i) {
        Vec2f st = vec2(((i % 16) + 0.5f) / 16, ((i / 16) + 0.5f) / 16);
        Vec3f n = pbrt_mipmap_lookup_normal(&mm, st);
        Float expected = (Float)i / PBRT_F(255.0);
        EXPECT_TRUE(n.x == expected && n.y == expected && n.z == expected);
    }
    pbrt_mipmap_destroy(&mm);
}

static void test_mipmap_source_channels(void) {
    // Opaque YA/RGBA select luminance/RGB. A single transparent texel
    // selects alpha across the whole image, even if the last mip is opaque.
    Vec2f zero = vec2(0, 0), center = vec2(0.25f, 0.25f);
    for (i32 nc = 2; nc <= 4; nc += 2) {
        u8 bytes[16];
        for (i32 i = 0; i < 4; ++i) {
            bytes[i * nc] = 26;
            if (nc == 4) {
                bytes[i * nc + 1] = 59;
                bytes[i * nc + 2] = 170;
            }
            bytes[i * nc + nc - 1] = 255;
        }
        CImage img = {.width=2, .height=2, .n_channels=nc, .fmt=CIMG_FMT_U8,
                      .has_alpha=true, .alpha_linear=true, .pixels_u8=bytes};
        PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
        opt.encoding = CIMG_ENC_LINEAR;
        for (i32 mode = 0; mode < 3; ++mode) {
            bytes[4 * nc - 1] = mode == 0 ? 255 : 254;
            opt.disable_image_textures = mode == 2;
            PbrtMIPMap mm;
            if (!pbrt_mipmap_init_from_image(&mm, &img, opt)) { EXPECT_TRUE(false); return; }
            Float y = 26 / PBRT_F(255.0);
            Float gray = nc == 2 ? y : (y + 59 / PBRT_F(255.0) + 170 / PBRT_F(255.0)) / 3;
            for (i32 f = PBRT_FILTER_EWA; f <= PBRT_FILTER_POINT; ++f) {
                mm.filter_mode = (PbrtFilterMode)f;
                EXPECT_TRUE(pbrt_mipmap_lookup_float(&mm, center, zero, zero) == (mode ? 1 : gray));
                EXPECT_TRUE(pbrt_mipmap_lookup_rgb(&mm, center, zero, zero).x == y);
                EXPECT_TRUE(pbrt_mipmap_lookup_channel(&mm, center, zero, zero, PBRT_TEX_CH_A) == 1);
                if (mode == 1)
                    EXPECT_TRUE(pbrt_mipmap_lookup_float(&mm, vec2(0.75f, 0.75f), zero, zero) == 254 / PBRT_F(255.0));
            }
            pbrt_mipmap_destroy(&mm);
        }
    }
}

static void test_mipmap_gamma_and_ewa(void) {
    // CPU reference for a non-axis-aligned footprint. EWA averages each
    // RGB tap, whereas trilinear averages the interpolated channels by level.
    u8 pixels[8 * 8 * 3];
    for (i32 y = 0; y < 8; ++y)
        for (i32 x = 0; x < 8; ++x)
            for (i32 c = 0; c < 3; ++c)
                pixels[(8*y+x)*3+c] = (u8)(10 + (13+53*x+87*y+43*c+19*y*x+17*y*c+29*x*c) % 244);
    CImage img = {.width=8, .height=8, .n_channels=3, .fmt=CIMG_FMT_U8, .pixels_u8=pixels};
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_GAMMA;
    opt.gamma = PBRT_F(2.2);
    PbrtMIPMap mm;
    if (!pbrt_mipmap_init_from_image(&mm, &img, opt)) { EXPECT_TRUE(false); return; }
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);
    i32 id = pbrt_tex_store_add_mipmap(&store, mm);
    i32 tex = pbrt_tex_add_float_imagemap(&store, pbrt_map2d_uv(1, 1, 0, 0), id,
                                          PBRT_TEX_CH_AUTO, 1, false);
    Vec2f st = vec2(PBRT_F(0.37), PBRT_F(0.13));
    Vec2f dx = vec2(PBRT_F(0.1), PBRT_F(0.4)), dy = vec2(PBRT_F(0.1), PBRT_F(0.005));
    PbrtTexEvalCtx ctx = {.uv=vec2(st.x, 1 - st.y), .dudx=dx.x, .dvdx=dx.y, .dudy=dy.x, .dvdy=dy.y};
    const PbrtFilterMode filters[] = {PBRT_FILTER_POINT, PBRT_FILTER_BILINEAR, PBRT_FILTER_TRILINEAR, PBRT_FILTER_EWA};
#ifdef PBRT_FLOAT_AS_DOUBLE
    const FloatBits scalar[] = {0x3fd2848c04d5fc89, 0x3fd3695ba9527b23, 0x3fd4834d674908d4, 0x3fd9018d55829516};
    const FloatBits green[] = {0x3fcf9727f969f345, 0x3fd20a70cb896768, 0x3fd31d5fbb145ccc, 0x3fdf1c4553f99e38};
#else
    const FloatBits scalar[] = {0x3e942461, 0x3e9b4ade, 0x3ea41a6c, 0x3ec80c6c};
    const FloatBits green[] = {0x3e7cb941, 0x3e905387, 0x3e98eafe, 0x3ef8e22a};
#endif
    for (i32 i = 0; i < 4; ++i) {
        PbrtMIPMap *map = &store.mipmaps[id];
        map->filter_mode = filters[i];
        EXPECT_TRUE(Float_to_bits(pbrt_tex_eval_float(&store, tex, &ctx)) == scalar[i]);
        EXPECT_TRUE(Float_to_bits(pbrt_mipmap_lookup_float(map, st, dx, dy)) == scalar[i]);
        EXPECT_TRUE(Float_to_bits(pbrt_mipmap_lookup_rgb(map, st, dx, dy).y) == green[i]);
    }
    pbrt_tex_store_destroy(&store);
}

static void test_rgb_image_scalar_and_scale(void) {
    u8 pixels[] = {11, 48, 85, 122, 159, 196, 233, 14, 51, 88, 125, 162};
    CImage img = {.width=2, .height=2, .n_channels=3, .fmt=CIMG_FMT_U8, .pixels_u8=pixels};
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_SRGB;
    opt.filter_mode = PBRT_FILTER_BILINEAR;
    PbrtMIPMap mm;
    bool ok = pbrt_mipmap_init_from_image(&mm, &img, opt);
    EXPECT_TRUE(ok);
    if (!ok) return;
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);
    i32 id = pbrt_tex_store_add_mipmap(&store, mm);
    i32 tex = pbrt_tex_add_float_imagemap(&store, pbrt_map2d_uv(1, 1, 0, 0), id,
                                          PBRT_TEX_CH_AUTO, 1, false);
    for (i32 i = 1; i < 16; ++i) {
        Float u = (Float)i / 16, v = PBRT_F(0.4375);
        Vec2f st = vec2((u + PBRT_F(0.5)) / 2, (v + PBRT_F(0.5)) / 2);
        PbrtTexEvalCtx ctx = {.uv = vec2(st.x, 1 - st.y), .dudx = PBRT_F(0.125),
                              .dvdy = PBRT_F(0.0625)};
        Float sum = 0;
        for (i32 c = 0; c < 3; ++c)
            sum += (1-u)*(1-v) * mm.u8_lut[pixels[c]] +
                   u*(1-v) * mm.u8_lut[pixels[3+c]] +
                   (1-u)*v * mm.u8_lut[pixels[6+c]] +
                   u*v * mm.u8_lut[pixels[9+c]];
        EXPECT_TRUE(pbrt_tex_eval_float(&store, tex, &ctx) == sum / 3);
    }

    // An outer scale acts after an image's own scale, inversion and
    // spectrum conversion. A constant and a bilerp with equal corners agree.
    PbrtTexEvalCtx point = {.uv = vec2(PBRT_F(0.25), PBRT_F(0.25))};
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.31));
    PbrtTexMapping2D uv = pbrt_map2d_uv(1, 1, 0, 0);
    i32 image = pbrt_tex_add_float_imagemap(&store, uv, id, PBRT_TEX_CH_AUTO, PBRT_F(1.5), true);
    Float scalar = pbrt_tex_eval_float(&store, image, &point);
    const Float factors[] = {0, 2, PBRT_F(-0.5)};
    const PbrtRGBSpecType types[] = {
        PBRT_RGB_SPEC_ALBEDO, PBRT_RGB_SPEC_UNBOUNDED, PBRT_RGB_SPEC_ILLUMINANT};
    for (i32 i = 0; i < 3; ++i) {
        Float k = factors[i];
        i32 fixed = pbrt_tex_add_float_constant(&store, k);
        i32 varying = pbrt_tex_add_float_bilerp(&store, uv, k, k, k, k);
        for (i32 j = 0; j < 2; ++j) {
            i32 factor = j == 0 ? fixed : varying;
            i32 left = pbrt_tex_add_float_scale(&store, factor, image);
            i32 right = pbrt_tex_add_float_scale(&store, image, factor);
            EXPECT_TRUE(pbrt_tex_eval_float(&store, left, &point) == scalar * k);
            EXPECT_TRUE(pbrt_tex_eval_float(&store, right, &point) == scalar * k);
        }
        for (i32 j = 0; j < 3; ++j) {
            i32 src = pbrt_tex_add_spec_imagemap(&store, uv, id, types[j], PBRT_F(1.5), j != 0);
            SampledSpectrum orig = pbrt_tex_eval_spectrum(&store, src, &point, &swl);
            i32 outer = pbrt_tex_add_spec_scale(&store, fixed, src);
            i32 dynamic = pbrt_tex_add_spec_scale(&store, varying, src);
            SampledSpectrum a = pbrt_tex_eval_spectrum(&store, outer, &point, &swl);
            SampledSpectrum b = pbrt_tex_eval_spectrum(&store, dynamic, &point, &swl);
            SampledSpectrum again = pbrt_tex_eval_spectrum(&store, src, &point, &swl);
            for (i32 c = 0; c < 4; ++c) {
                EXPECT_TRUE(a[c] == orig[c] * k);
                EXPECT_TRUE(b[c] == orig[c] * k);
                EXPECT_TRUE(again[c] == orig[c]);
            }
        }
    }
    pbrt_tex_store_destroy(&store);
}

static void test_camera_inverse_differentials(void) {
    const Float h = sizeof(Float) == 4 ? 0x1p-24f : 0x1p-53;
    Transform t = xf_identity();
    t.m_inv.m[0][2] = 1;
    t.m_inv.m[0][3] = -h;
    PbrtAnimatedTransform at = pbrt_anim_xf_static(t);
    EXPECT_TRUE(pbrt_anim_xf_inv_point(&at, vec3(1, 0, h), 0).x == 1);

    // The rotation builder normalizes the direction. An extra normalization
    // changes the residual at grazing angles, even for an identity camera.
    PbrtCamera cam = {};
    cam.render_from_camera = pbrt_anim_xf_static(xf_identity());
    cam.min_dir_diff_x = vec3(PBRT_F(0.0002), 0, 0);
    Vec3f n = vec3(0, 1, 0), axis = vec3(0, 0, 1);
    for (i32 i = 0; i < 16; ++i) {
        Vec3f p = vec3(363 + i, -157, -224);
        Transform down = pbrt_transform_rotate_from_to(p, axis);
        Vec3f pd = xf_point(&down, p), nd = xf_normal(&down, n);
        Vec3f d = v3_add(axis, cam.min_dir_diff_x);
        Float tx = nd.z * pd.z / v3_dot_normal(d, nd);
        Vec3f expected = xf_inv_vec(&down, v3_sub(v3_scale(d, tx), pd));
        Vec3f dx, dy;
        pbrt_camera_approximate_dp_dxy(&cam, p, n, 0, 1, &dx, &dy);
        EXPECT_TRUE(dx.x == expected.x && dx.y == expected.y && dx.z == expected.z);
    }
}

static void test_mipmap_srgb_bytes(void) {
    // The renderer's sRGB table and encoder place the 1x1 mip on the
    // same side of the byte boundary in both precisions.
    u8 values[] = {21, 141, 202, 106};
    CImage img = { .width=2, .height=2, .n_channels=1, .fmt=CIMG_FMT_U8, .pixels_u8=values };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_SRGB;
    opt.filter_mode = PBRT_FILTER_BILINEAR;
    PbrtMIPMap mm;
    bool ok = pbrt_mipmap_init_from_image(&mm, &img, opt);
    EXPECT_TRUE(ok);
    if (!ok) return;
    i32 mismatches = 0;
    for (i32 i = 0; i < 256; ++i)
        mismatches += mm.u8_lut[i] != pbrt_srgb8_to_linear((u8)i) || pbrt_linear_to_srgb8(mm.u8_lut[i]) != (u8)i;
    EXPECT_EQ_I64(mismatches, 0);
    Vec2f st = vec2(PBRT_F(0.5), PBRT_F(0.453125));
    Float v = pbrt_mipmap_lookup_float(&mm, st, vec2(0, 0), vec2(0, 0));
    Vec3f rgb = pbrt_mipmap_lookup_rgb(&mm, st, vec2(0, 0), vec2(0, 0));
    EXPECT_TRUE(rgb.x == v && rgb.y == v && rgb.z == v);
    mm.wrap_x = mm.wrap_y = PBRT_WRAP_CLAMP;
    rgb = pbrt_mipmap_lookup_rgb(&mm, st, vec2(0, 0), vec2(0, 0));
    EXPECT_TRUE(rgb.x == v && rgb.y == v && rgb.z == v);
    EXPECT_EQ_I64(mm.levels[1].data_u8[0], 138);
    EXPECT_TRUE(v == PBRT_F(0x1.d828981b3f4bap-3));  // v4 MIPMap::Filter<Float>
    pbrt_mipmap_destroy(&mm);
}

static void test_mipmap_unquantized_reductions(void) {
    u8 values[16] = { 1,1,0,0, 0,0,0,0, 1,1,0,0, 0,0,0,0 };
    CImage img = { .width=4, .height=4, .n_channels=1, .fmt=CIMG_FMT_U8, .pixels_u8=values };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_LINEAR;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
    EXPECT_EQ_I64(mm.levels[1].data_u8[0], 1);
    EXPECT_EQ_I64(mm.levels[2].data_u8[0], 0);  // Round 1/4, not round(round(1/2)/2).
    pbrt_mipmap_destroy(&mm);

    // Half-way ties in level 1 round down, but the true mean is above the tie.
    f32 half[16];
    for (i32 i = 0; i < 16; ++i)
        half[i] = 1.0f + ((i % 2 == 0 || i == 1) ? 0x1p-10f : 0.0f);
    img = (CImage){ .width=4, .height=4, .n_channels=1, .fmt=CIMG_FMT_HALF, .pixels_f32=half };
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
    EXPECT_EQ_I64(mm.levels[2].data_f16[0], f32_to_half(PBRT_F(1.0) + PBRT_F(0x1p-10)));
    pbrt_mipmap_destroy(&mm);

    // Large (>32 KiB mmap threshold) power-of-2 HALF image must keep its
    // promoted FP64 buffer alive until level 1 downsampling completes.
    constexpr i32 big_n = 128;
    usize big_cnt = (usize)big_n * (usize)big_n * 3u;
    f32 *big_half = (f32 *)sys_alloc(big_cnt * sizeof(f32));
    EXPECT_TRUE(big_half != nullptr);
    for (usize i = 0; i < (usize)big_n * (usize)big_n; ++i) {
        big_half[3 * i + 0] = 0.25f;
        big_half[3 * i + 1] = 0.50f;
        big_half[3 * i + 2] = 0.75f;
    }
    img = (CImage){ .width=big_n, .height=big_n, .n_channels=3, .fmt=CIMG_FMT_HALF, .pixels_f32=big_half };
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
    EXPECT_EQ_I64(mm.n_levels, 8);
    Vec3f big_top = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.5), PBRT_F(0.5)),
                                           vec2(PBRT_F(1.0), PBRT_F(0.0)), vec2(PBRT_F(0.0), PBRT_F(1.0)));
    EXPECT_NEAR_F32(big_top.x, PBRT_F(0.25), PBRT_F(1e-3));
    EXPECT_NEAR_F32(big_top.y, PBRT_F(0.50), PBRT_F(1e-3));
    EXPECT_NEAR_F32(big_top.z, PBRT_F(0.75), PBRT_F(1e-3));
    pbrt_mipmap_destroy(&mm);
    sys_free(big_half);
}

// Selected v4 RGBFromSensorRGB coefficients. Temperatures straddle
// the CCT branch points, and ACES uses D60 for the output swatches.
static void test_sensor_calibration(void) {
    static const struct {
        const char *sensor;
        PbrtColorSpaceId space;
        Float kelvin;
        i32 index;
    } cases[] = {
        { "cie1931", PBRT_CS_SRGB, 3200, 0 },
        { "cie1931", PBRT_CS_DCI_P3, 3998, 3 },
        { "cie1931", PBRT_CS_REC2020, 6997, 1 },
        { "cie1931", PBRT_CS_ACES2065_1, 6996, 8 },
        { "nikon_d850", PBRT_CS_SRGB, 0, 0 },
        { "nikon_d850", PBRT_CS_ACES2065_1, 3200, 2 },
        { "canon_eos_100d", PBRT_CS_REC2020, 8000, 1 },
        { "sony_ilce_9", PBRT_CS_DCI_P3, 3997, 7 },
    };
#ifdef PBRT_FLOAT_AS_DOUBLE
    static const Float expected[] = {
        0x1.791d3e6d8732cp+1,
        -0x1.bb2f664e2f0a9p-1,
        -0x1.641e2af9d9c32p-2,
        0x1.b7ae1c550ac8ep-1,
        0x1.04930b19070d6p+2,
        0x1.64a844173a9cfp-2,
        -0x1.ca9547fddb06p-3,
        -0x1.41cef68c2b6cbp-1,
    };
#else
    static const Float expected[] = {
        0x1.791d2cp+1f,
        -0x1.bb2f72p-1f,
        -0x1.641e2cp-2f,
        0x1.b7ae1p-1f,
        0x1.0492f4p+2f,
        0x1.64aap-2f,
        -0x1.ca9b0ap-3f,
        -0x1.41ce64p-1f,
    };
#endif
    static_assert(sizeof(cases) / sizeof(cases[0]) == sizeof(expected) / sizeof(expected[0]));
    PbrtFilter filter;
    pbrt_filter_init_box(&filter, vec2(.5f, .5f));
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        PbrtFilmConfig cfg = pbrt_film_config_default(1, 1);
        cfg.sensor_name = cases[i].sensor;
        cfg.colorspace_id = cases[i].space;
        cfg.whitebalance = cases[i].kelvin;
        PbrtFilm film;
        bool ok = pbrt_film_init(&film, &cfg, &filter);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        i32 k = cases[i].index;
        EXPECT_TRUE(film.output_rgb_from_sensor_rgb.m[k / 3][k % 3] == expected[i]);
        pbrt_film_destroy(&film);
    }
}

static void test_film_output_colorspace(void) {
    // v4 ConvertRGBColorSpace uses ordered FMAs even when cancellation
    // leaves a coefficient near zero (the P3 blue-to-red term).
    Mat3 to = pbrt_colorspace_get(PBRT_CS_SRGB)->rgb_from_xyz;
    Mat3 p3 = mat3_mul(to, pbrt_colorspace_get(PBRT_CS_DCI_P3)->xyz_from_rgb);
    Mat3 rec = mat3_mul(to, pbrt_colorspace_get(PBRT_CS_REC2020)->xyz_from_rgb);
    Mat3 aces = mat3_mul(to, pbrt_colorspace_get(PBRT_CS_ACES2065_1)->xyz_from_rgb);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(p3.m[0][2] == -0x1.bf52d13e21e10p-54);
    EXPECT_TRUE(rec.m[1][0] == -0x1.fe36a741198c6p-4);
    EXPECT_TRUE(aces.m[1][2] == -0x1.7eede544539c7p-4);
    EXPECT_TRUE(aces.m[2][0] == -0x1.1963c5fd74f96p-6);
#else
    EXPECT_TRUE(p3.m[0][2] == -0x1.81192ap-24f);
    EXPECT_TRUE(rec.m[1][0] == -0x1.fe36dep-4f);
    EXPECT_TRUE(aces.m[1][2] == -0x1.7eee0cp-4f);
    EXPECT_TRUE(aces.m[2][0] == -0x1.196408p-6f);
#endif

    PbrtFilter filter;
    pbrt_filter_init_box(&filter, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(1, 1);
    cfg.colorspace_id = PBRT_CS_ACES2065_1;
    PbrtFilm f;
    EXPECT_TRUE(pbrt_film_init(&f, &cfg, &filter));
    f.pixels_in_output_space = true;
    f.rgb_pixels[0].weight_sum = f64_to_u64(1);
    f.rgb_pixels[0].rgb_sum[0] = f64_to_u64(.875);
    f.rgb_pixels[0].rgb_sum[1] = f64_to_u64(.25);
    f.rgb_pixels[0].rgb_sum[2] = f64_to_u64(.0625);

    // v4 ConvertRGBColorSpace(ACES2065_1, sRGB) on the float image.
#ifdef PBRT_FLOAT_AS_DOUBLE
    const f32 expected[] = { 1.9338981f, .09242911f, .0154100675f };
#else
    const f32 expected[] = { 1.9338957f, .09242928f, .015410088f };
#endif
    const char *pfm = "build/test_tmp/test_aces.pfm";
    const char *exr = "build/test_tmp/test_aces.exr";
    EXPECT_TRUE(pbrt_film_write_image(&f, pfm, 1));
    CImage img = {};
    EXPECT_TRUE(c_image_read(pfm, CIMG_ENC_LINEAR, 0, &img));
    for (i32 j = 0; img.pixels_f32 && j < 3; ++j) EXPECT_TRUE(img.pixels_f32[j] == expected[j]);
    c_image_free(&img);
    EXPECT_TRUE(pbrt_film_write_float_rgb(&f, exr, 1));
    EXPECT_TRUE(c_image_read(exr, CIMG_ENC_LINEAR, 0, &img));
    EXPECT_TRUE(img.pixels_f32 && img.pixels_f32[0] == .875f && img.pixels_f32[1] == .25f &&
                img.pixels_f32[2] == .0625f);
    c_image_free(&img);
    pbrt_film_destroy(&f);
}

static void test_film_hdr_files(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(1, 1);
    PbrtFilm film;
    bool ok = pbrt_film_init(&film, &cfg, &box);
    EXPECT_TRUE(ok);
    if (!ok) return;
    film.pixels_in_output_space = true;
    film.rgb_pixels[0].weight_sum = f64_to_u64(1);
    film.rgb_pixels[0].rgb_sum[0] = f64_to_u64(131072);
    film.rgb_pixels[0].rgb_sum[1] = f64_to_u64(1);
    const struct {
        const char *name;
        CImgPixelFmt fmt;
        f32 red;
        bool force_float;
    } cases[] = {
        { "film-default.exr", CIMG_FMT_HALF, 65504, false },
        { "film-default.pfm", CIMG_FMT_FLOAT, 131072, false },
        { "film-sppm.exr", CIMG_FMT_FLOAT, 131072, true },
        { "film-preview.png", CIMG_FMT_U8, 1, false },
        { "film-preview.qoi", CIMG_FMT_U8, 1, false },
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        char path[128];
        test_tmp_path(path, sizeof(path), cases[i].name);
        bool wrote = cases[i].force_float ? pbrt_film_write_float_rgb(&film, path, 1)
                                          : pbrt_film_write_image(&film, path, 1);
        EXPECT_TRUE(wrote);
        if (!wrote) continue;
        CImage img = {};
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_LINEAR, 0, &img));
        EXPECT_TRUE(img.fmt == cases[i].fmt && img.n_channels >= 3 && img.pixels_f32);
        if (img.pixels_f32 && img.n_channels >= 3) {
            EXPECT_TRUE(img.pixels_f32[0] == cases[i].red);
            EXPECT_TRUE(img.pixels_f32[1] == 1 && img.pixels_f32[2] == 0);
        }
        c_image_free(&img);
        sys_unlink(path);
    }
    EXPECT_TRUE(film.rgb_pixels[0].rgb_sum[0] == f64_to_u64(131072));
    pbrt_film_destroy(&film);
}

static void test_film_transport(void) {
    PbrtFilter filter;
    pbrt_filter_init_box(&filter, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(8, 6);
    cfg.kind = PBRT_FILM_SPECTRAL;
    cfg.n_buckets = 1;
    cfg.lambda_min = 400;
    cfg.lambda_max = 700;
    cfg.max_component_value = 4;
    cfg.pixel_bounds = bounds2i_make(pt2i(3, 2), pt2i(6, 4));
    cfg.sensor_name = "nikon_d850";
    cfg.whitebalance = 3200;
    cfg.write_fp16 = false;
    PbrtFilm f, debug;
    EXPECT_TRUE(pbrt_film_init(&f, &cfg, &filter));
    EXPECT_TRUE(pbrt_film_init_matching_rgb(&debug, &f));
    EXPECT_TRUE(debug.kind == PBRT_FILM_RGB && debug.width == 3 && debug.height == 2);
    EXPECT_TRUE(!debug.write_fp16 && debug.filter.kind == PBRT_FILTER_BOX);
    EXPECT_TRUE(debug.max_component_value == 4 && debug.full_resolution.x == 8);
    Point2i p = pt2i(3, 2);
    SampledWavelengths w = pbrt_film_sample_wavelengths(&f, .25f);
    pbrt_swl_terminate_secondary(&w);
    for (i32 i = 0; i < 2; ++i) {
        // #315 Inactive components must not influence either clamping path.
        SampledSpectrum L = spec_splat(1024);
        L[0] = i ? 8 : 2;
        Float expected = i ? 4 : 2;
        pbrt_film_add_sample(&f, p, L, &w, nullptr, 1);
        pbrt_film_add_sample(&debug, p, L, &w, nullptr, 1);
        pbrt_film_add_splat(&f, vec2(3.5f, 2.5f), L, &w);
        pbrt_film_add_splat(&debug, vec2(3.5f, 2.5f), L, &w);
        EXPECT_TRUE(u64_to_f64(f.bucket_weights[0]) == 4);
        EXPECT_TRUE(u64_to_f64(f.bucket_sums[0]) == 4 * expected * PBRT_CIE_Y_INTEGRAL);
        EXPECT_NEAR_F64(u64_to_f64(f.bucket_splats[0]), expected * 300, 0.0002);
        Vec3f rgb = pbrt_film_get_pixel_rgb(&f, p, 1);
        Vec3f match = pbrt_film_get_pixel_rgb(&debug, p, 1);
        EXPECT_TRUE(rgb.x == match.x && rgb.y == match.y && rgb.z == match.z);
        pbrt_film_reset(&f);
        pbrt_film_reset(&debug);
    }
    w = pbrt_film_sample_wavelengths(&f, .25f);
    SampledSpectrum active = { 2, 8, 0, 0 };
    pbrt_film_add_sample(&f, p, active, &w, nullptr, 1);
    EXPECT_TRUE(u64_to_f64(f.bucket_sums[0]) == 5.0 * PBRT_CIE_Y_INTEGRAL);
    // An exact boundary belongs to the pixel on its right and below.
    pbrt_film_add_splat(&debug, vec2(4, 3), active, &w);
    for (i32 i = 0; i < 6; ++i)
        EXPECT_TRUE((u64_to_f64(debug.rgb_pixels[i].splat_rgb[1]) > 0) == (i == 4));
    debug.rgb_pixels[0].rgb_sum[1] = f64_to_u64(4);
    debug.rgb_pixels[0].weight_sum = f64_to_u64(2);
    debug.pixels_in_output_space = true;
    Vec3f rgb = pbrt_film_get_pixel_rgb(&debug, p, 1);
    EXPECT_TRUE(rgb.x == 0 && rgb.y == 2 && rgb.z == 0);
    pbrt_film_reset(&debug);
    EXPECT_TRUE(!debug.pixels_in_output_space);
    pbrt_film_destroy(&debug);
    pbrt_film_destroy(&f);

    // #324 Both paths give y + z + 1, but the inverse groups z with translation.
    Transform shear = xf_identity();
    shear.m.m[1][2] = shear.m.m[1][3] = 1;
    shear.m_inv.m[1][2] = shear.m_inv.m[1][3] = -1;
    Float far_z = sizeof(Float) == 4 ? 0x1p24 : 0x1p53;
    PbrtVisibleSurface hit = { .set = true, .p = vec3(0, -far_z, far_z) };
    cfg.kind = PBRT_FILM_GBUFFER;
    for (i32 i = 0; i < 2; ++i) {
        cfg.apply_inverse = i != 0;
        cfg.output_from_render = pbrt_anim_xf_static(i ? xf_invert(shear) : shear);
        EXPECT_TRUE(pbrt_film_init(&f, &cfg, &filter));
        pbrt_film_add_sample(&f, p, active, &w, &hit, 1);
        EXPECT_TRUE(f.gbuf_pixels[0].p_sum.y == (i ? 0 : 1));
        pbrt_film_destroy(&f);
    }
}

static const Float camera_tol = sizeof(Float) == 4 ? 0x1p-15 : 0x1p-44;

static void check_camera_rejection(const PbrtCamera *cam, Ray ray) {
    Float pos, dir;
    pbrt_camera_pdf_we(cam, ray, &pos, &dir);
    EXPECT_TRUE(pos == 0 && dir == 0 && pbrt_camera_we(cam, ray, nullptr)[0] == 0);
}

static void check_camera_round_trip(const PbrtCamera *cam, PbrtCameraSample s, Float pos,
                                    Float dir, Float we, Float scale) {
    SampledWavelengths w = pbrt_swl_sample_visible(.5f);
    Ray ray;
    EXPECT_TRUE(pbrt_camera_generate_ray(cam, s, &w, &ray) == 1);
    EXPECT_TRUE(ray.time == pbrt_camera_sample_time(cam, s.time));
    Float p, d;
    pbrt_camera_pdf_we(cam, ray, &p, &d);
    EXPECT_NEAR_F64(p, pos, camera_tol * pos);
    EXPECT_NEAR_F64(d, dir, camera_tol * dir);
    Vec2f raster;
    EXPECT_NEAR_F64(pbrt_camera_we(cam, ray, &raster)[0], we, camera_tol * we);
    EXPECT_TRUE(v2_len(v2_sub(raster, s.p_film)) < camera_tol * 80);
    for (i32 depth = 2; depth <= 11; depth += 9) {
        PbrtCameraWiSample wi = {};
        EXPECT_TRUE(pbrt_camera_sample_wi(cam, ray_at(ray, depth), vec3(0, 0, 0), ray.time, s.p_lens, &wi));
        EXPECT_TRUE(wi.time == ray.time && wi.medium_id == cam->medium_id);
        EXPECT_TRUE(v3_len(v3_add(wi.wi, ray.d)) < camera_tol);
        EXPECT_TRUE(v2_len(v2_sub(wi.p_raster, s.p_film)) < camera_tol * 80);
        EXPECT_NEAR_F64(wi.Wi[0], we, camera_tol * we);
        EXPECT_NEAR_F64(wi.pdf_dir, dir, camera_tol * dir);
        Float expected = scale == 0 ? 1 : scale * depth * depth;
        EXPECT_NEAR_F64(wi.pdf, expected, camera_tol * expected);
    }
}

static void test_shutter_camera_metadata(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(2, 1);
    Bounds2f screen = bounds2f_make(vec2(-1, -1), vec2(1, 1));
    Transform render_from_world = xf_translate(vec3(-2, 0, 4));
    PbrtAnimatedTransform motion = pbrt_anim_xf_make(xf_translate(vec3(-2, 0, 0)), 2,
                                                      xf_translate(vec3(2, 0, 0)), 6);
    // At shutter open (3), the camera is at x = -1 in the fixed render frame.
    const f32 view[16] = { 1, 0, 0, -1, 0, 1, 0, 0, 0, 0, 1, 4, 0, 0, 0, 1 };
    const f32 ndc[16] = { .5f, 0, 0, 0, 0, .5f, 0, .5f, 0, 0, .5f, 2.5f, 0, 0, 0, 1 };
    const char *path = "build/test_tmp/test_camera_metadata.exr";
    const PbrtFilmKind kinds[] = { PBRT_FILM_RGB, PBRT_FILM_GBUFFER, PBRT_FILM_SPECTRAL };
    for (usize k = 0; k < 3; ++k) {
        PbrtFilm film;
        cfg.kind = kinds[k];
        EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
        EXPECT_TRUE(!film.camera_metadata.has_view && !film.camera_metadata.has_projection);
        PbrtCamera cam;
        EXPECT_TRUE(pbrt_camera_init_orthographic(&cam, &motion, &film, 3, 5, -1, screen, 0, 4));
        film.camera_metadata = pbrt_camera_metadata(&cam, &render_from_world);
        EXPECT_TRUE(pbrt_film_write_image(&film, path, 1));
        CImage out = {0};
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_LINEAR, 0, &out));
        EXPECT_TRUE(out.camera_metadata.has_view && out.camera_metadata.has_projection);
        for (i32 i = 0; i < 16; ++i) {
            EXPECT_TRUE(out.camera_metadata.world_to_camera[i] == view[i]);
            EXPECT_TRUE(out.camera_metadata.world_to_ndc[i] == ndc[i]);
        }
        c_image_free(&out);
        EXPECT_TRUE(pbrt_camera_init_perspective(&cam, &motion, &film, 3, 5, -1, 90, screen, 0, 4));
        CImgCameraMetadata perspective = pbrt_camera_metadata(&cam, &render_from_world);
        EXPECT_TRUE(perspective.has_projection && perspective.world_to_ndc[14] == 1 &&
                    perspective.world_to_ndc[15] == 4);

        EXPECT_TRUE(pbrt_camera_init_spherical(&cam, &motion, &film, 3, 5, -1, PBRT_SPHERICAL_EQUAL_AREA));
        film.camera_metadata = pbrt_camera_metadata(&cam, &render_from_world);
        EXPECT_TRUE(pbrt_film_write_image(&film, path, 1));
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_LINEAR, 0, &out));
        EXPECT_TRUE(out.camera_metadata.has_view && !out.camera_metadata.has_projection);
        EXPECT_TRUE(out.camera_metadata.world_to_camera[3] == -1);
        c_image_free(&out);
        pbrt_film_destroy(&film);
    }
    (void)sys_unlink(path);
}

static void test_orthographic_origin_cancellation(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(80, 40);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    // Camera y = (world y + world z) + 0.6. The two coordinates cancel
    // exactly before the translation is added.
    Mat4 from_render = mat4_identity();
    from_render.m[1][2] = 1;
    from_render.m[1][3] = PBRT_F(0.6);
    from_render.m[2][3] = -4;
    PbrtAnimatedTransform xf = pbrt_anim_xf_static(xf_invert(xf_from_mat4(from_render)));
    Bounds2f screen = bounds2f_make(vec2(-1, -1), vec2(1, 1));
    PbrtCamera cam;
    EXPECT_TRUE(pbrt_camera_init_orthographic(&cam, &xf, &film, 0, 1, -1, screen, 0, 4));
    Ray ray = ray_make(vec3(0, -4, 4), vec3(0, -1, 1), 0, -1);
    Vec2f raster;
    EXPECT_TRUE(pbrt_camera_we(&cam, ray, &raster)[0] == PBRT_F(0.25));
    EXPECT_TRUE(raster.x == 40 && raster.y == 8);
    pbrt_camera_destroy(&cam);
    pbrt_film_destroy(&film);
}

static void test_reverse_projective_and_spherical(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(80, 40);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    Bounds2f screen = bounds2f_make(vec2(-1, -2), vec2(3, 1));
    SampledWavelengths w = pbrt_swl_sample_visible(.5f);
    PbrtCamera cam;
    Ray ray;
    PbrtCameraSample s = { vec2(76, 19), vec2(.125f, .5f), .25f, 1 };
    for (i32 lens = 0; lens < 2; ++lens) {
        Bounds2f off = bounds2f_make(vec2(lens ? -1 : 0, -1), vec2(lens ? 1 : 2, 1));
        EXPECT_TRUE(pbrt_camera_init_perspective(&cam, &id, &film, .125f, .625f, 7, lens ? 30 : 90, off, lens, 1));
        EXPECT_TRUE(pbrt_camera_generate_ray(&cam, s, &w, &ray) == 1);
        Float a = lens ? 4 * cf_sqr(cf_tan(pbrt_radians(15))) : 4;
        Float c = ray.d.z, p = lens ? PBRT_INV_PI : 1, d = 1 / (a * c * c * c);
        check_camera_round_trip(&cam, s, p, d, p * d / c, p / c);
        check_camera_rejection(&cam, ray_make(vec3(0, 0, 0), vec3(0, 0, -1), 0, -1));
        check_camera_rejection(&cam, ray_make(vec3(0, 0, 0), v3_norm(vec3(4, 0, 1)), 0, -1));
        pbrt_camera_destroy(&cam);
    }

    s = (PbrtCameraSample){ vec2(60, 20), vec2(.75f, .5f), .25f, 1 };
    EXPECT_TRUE(pbrt_camera_init_orthographic(&cam, &id, &film, .125f, .625f, 7, screen, 0, 4));
    check_camera_round_trip(&cam, s, 1.f / (Float)12, 1, 1.f / (Float)12, 0);
    check_camera_rejection(&cam, ray_make(vec3(0, 0, 0), v3_norm(vec3(.01f, 0, 1)), 0, -1));
    PbrtCameraWiSample wi;
    EXPECT_TRUE(!pbrt_camera_sample_wi(&cam, vec3(0, 0, -1), vec3(0, 0, 0), 0, s.p_lens, &wi));
    pbrt_camera_destroy(&cam);

    EXPECT_TRUE(pbrt_camera_init_orthographic(&cam, &id, &film, .125f, .625f, 7, screen, .25f, 4));
    Float c = v3_norm(vec3(2 - .125f, -.5f, 4)).z;
    Float pos = 16 * PBRT_INV_PI, dir = 16 / (12 * c * c * c);
    check_camera_round_trip(&cam, s, pos, dir, pos * dir / c, pos / c);
    RayDiff rd;
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&cam, s, &w, &rd) == 1 && rd.has_diffs);
    for (i32 i = 0; i < 2; ++i) {
        PbrtCameraSample neighbor = s;
        neighbor.p_film = v2_add(s.p_film, vec2(i == 0, i == 1));
        EXPECT_TRUE(pbrt_camera_generate_ray(&cam, neighbor, &w, &ray) == 1);
        EXPECT_TRUE(v3_len(v3_sub(i ? rd.ry_o : rd.rx_o, ray.o)) < camera_tol);
        EXPECT_TRUE(v3_len(v3_sub(i ? rd.ry_d : rd.rx_d, ray.d)) < camera_tol);
    }
    check_camera_rejection(&cam, ray_make(vec3(.5f, 0, 0), vec3(0, 0, 1), 0, -1));
    pbrt_camera_destroy(&cam);

    for (i32 equal = 0; equal < 2; ++equal) {
        EXPECT_TRUE(pbrt_camera_init_spherical(&cam, &id, &film, .125f, .625f, 7, (PbrtSphericalMapping)equal));
        const Vec2f samples[] = { { 7.25f, 13.75f }, { 50.125f, 33.25f }, { 15.5f, .0001f }, { 40, 20 } };
        for (usize i = 0; i < sizeof(samples) / sizeof(*samples); ++i) {
            s.p_film = samples[i];
            Float pdf = equal ? PBRT_INV_4PI : 1 / (2 * cf_sqr(PBRT_PI) * cf_sin(PBRT_PI * (s.p_film.y / 40)));
            check_camera_round_trip(&cam, s, 1, pdf, pdf, 1);
        }
        for (i32 y = -1; y <= 1; y += 2) {
            Ray pole = ray_make(vec3(0, 0, 0), vec3(0, y, 0), 0, -1);
            if (equal) EXPECT_TRUE(pbrt_camera_we(&cam, pole, nullptr)[0] == PBRT_INV_4PI);
            else check_camera_rejection(&cam, pole);
        }
        check_camera_rejection(&cam, ray_make(vec3(1, 0, 0), vec3(0, 0, 1), 0, -1));
        pbrt_camera_destroy(&cam);
    }
    pbrt_film_destroy(&film);
}

static void test_reverse_filter_support(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(2, 2));
    PbrtFilmConfig cfg = pbrt_film_config_default(1, 1);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    SampledWavelengths w = pbrt_swl_sample_visible(.5f);
    PbrtCamera cam;
    EXPECT_TRUE(pbrt_camera_init_spherical(&cam, &id, &film, .125f, .625f, 7, PBRT_SPHERICAL_EQUAL_AREA));
    PbrtCameraSample s = { vec2(-1.25f, -1.125f), vec2(.25f, .75f), .25f, 1 };
    Ray primary;
    EXPECT_TRUE(pbrt_camera_generate_ray(&cam, s, &w, &primary) == 1);
    // All sixteen distinct raster preimages are in this single wide footprint.
    EXPECT_TRUE(pbrt_camera_we(&cam, primary, nullptr)[0] == 16 * PBRT_INV_4PI);
    Vec2f seen[16];
    for (i32 i = 0; i < 16; ++i) {
        PbrtCameraWiSample wi = {};
        Vec2f u = vec2((i + .5f) / 16, 0);
        EXPECT_TRUE(pbrt_camera_sample_wi(&cam, ray_at(primary, 3), vec3(0, 0, 0), primary.time, u, &wi));
        for (i32 j = 0; j < i; ++j) EXPECT_TRUE(v2_len(v2_sub(seen[j], wi.p_raster)) > camera_tol);
        s.p_film = seen[i] = wi.p_raster;
        Ray other;
        EXPECT_TRUE(pbrt_camera_generate_ray(&cam, s, &w, &other) == 1);
        EXPECT_TRUE(v3_len(v3_sub(other.d, primary.d)) < camera_tol);
    }
    pbrt_camera_destroy(&cam);
    pbrt_film_destroy(&film);

    cfg = pbrt_film_config_default(80, 40);
    cfg.pixel_bounds = bounds2i_make(pt2i(20, 10), pt2i(60, 30));
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    PbrtAnimatedTransform moving = pbrt_anim_xf_make(
        xf_compose(xf_translate(vec3(-1, 2, 3)), xf_rotate_y(15)), 0,
        xf_compose(xf_translate(vec3(3, 1, -1)), xf_rotate_y(-35)), 1);
    Bounds2f screen = bounds2f_make(vec2(-1, -2), vec2(3, 1));
    PbrtCamera cams[5];
    EXPECT_TRUE(pbrt_camera_init_perspective(cams, &moving, &film, .125f, .625f, 7, 90, screen, .5f, 4));
    EXPECT_TRUE(pbrt_camera_init_orthographic(cams + 1, &moving, &film, .125f, .625f, 7, screen, 0, 4));
    EXPECT_TRUE(pbrt_camera_init_orthographic(cams + 2, &moving, &film, .125f, .625f, 7, screen, .5f, 4));
    EXPECT_TRUE(pbrt_camera_init_spherical(cams + 3, &moving, &film, .125f, .625f, 7, PBRT_SPHERICAL_EQUIRECTANGULAR));
    EXPECT_TRUE(pbrt_camera_init_spherical(cams + 4, &moving, &film, .125f, .625f, 7, PBRT_SPHERICAL_EQUAL_AREA));
    for (i32 i = 0; i < 5; ++i) {
        PbrtCameraWiSample wi = {};
        s.p_film = vec2(19, 9);
        EXPECT_TRUE(pbrt_camera_generate_ray(cams + i, s, &w, &primary) == 1);
        EXPECT_TRUE(primary.time == .25f);
        EXPECT_TRUE(pbrt_camera_sample_wi(cams + i, ray_at(primary, 5), vec3(0, 0, 0), primary.time, s.p_lens, &wi));
        EXPECT_TRUE(wi.time == primary.time && v2_len(v2_sub(wi.p_raster, s.p_film)) < camera_tol * 80);
        s.p_film = vec2(17, 7);
        EXPECT_TRUE(pbrt_camera_generate_ray(cams + i, s, &w, &primary) == 1);
        check_camera_rejection(cams + i, primary);
        EXPECT_TRUE(!pbrt_camera_sample_wi(cams + i, ray_at(primary, 5), vec3(0, 0, 0), primary.time, s.p_lens, &wi));
        pbrt_camera_destroy(cams + i);
    }
    pbrt_film_destroy(&film);
}

static void test_realistic_aperture_mask(void) {
    EXPECT_TRUE(pbrt_realistic_builtin_aperture("square"));
    EXPECT_TRUE(pbrt_realistic_builtin_aperture("gaussian"));
    EXPECT_TRUE(pbrt_realistic_builtin_aperture("pentagon"));
    EXPECT_TRUE(pbrt_realistic_builtin_aperture("star"));
    EXPECT_TRUE(!pbrt_realistic_builtin_aperture("star.exr"));

    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(8, 8);
    PbrtFilm film;
    bool ok = pbrt_film_init(&film, &cfg, &box);
    EXPECT_TRUE(ok);
    if (!ok) return;

    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    PbrtCamera cam = {};
    char path[128];
    test_tmp_path(path, sizeof(path), "pentagon_stop.dat");
    const char incomplete[] = "0 45 0\n";
    EXPECT_TRUE(sys_write_entire_file(path, incomplete, sizeof(incomplete) - 1));
    EXPECT_TRUE(!pbrt_camera_init_realistic_from_file(&cam, &id, &film, 0, 1, -1, path, 0, 16));
    const char stop[] = "0 45 0 16\n";
    EXPECT_TRUE(sys_write_entire_file(path, stop, sizeof(stop) - 1));
    ok = pbrt_camera_init_realistic_with_aperture(&cam, &id, &film, 0, 1, -1, path, 0, 16, "pentagon");
    sys_unlink(path);
    EXPECT_TRUE(ok);
    if (ok) {
        bool valid = cam.aperture_mask && cam.mask_width == 256 && cam.mask_height == 256;
        EXPECT_TRUE(valid);
        if (valid) {
            // At x near zero the tip reaches y=0.8 but the base stops at
            // -0.8 cos(36 degrees). The first scanline is the top.
            const f32 *mask = cam.aperture_mask;
            EXPECT_TRUE(mask[38 * 256 + 127] > 0 && mask[217 * 256 + 127] == 0);
            EXPECT_TRUE(mask[128 * 256 + 127] > 0 && mask[128 * 256 + 255] == 0);
            f64 sum = 0;
            for (i32 i = 0; i < 256 * 256; ++i) sum += mask[i];
            EXPECT_NEAR_F64(sum / (256 * 256), PBRT_PI / 4, 1e-6);
            EXPECT_TRUE(cam.mask_radius > .8f && cam.mask_radius < .82f);
        }
        pbrt_camera_destroy(&cam);
    }
    pbrt_film_destroy(&film);
}

static void test_minimum_aperture_differentials(void) {
    // One transparent texel admits a primary ray at a noncentral pupil sample.
    const char *lens = "50 5 1.5 20\n-50 2 1 20\n0 45 0 16\n";
    const char header[] = "Pf\n512 1\n-1\n";
    u8 pfm[sizeof(header) - 1 + 512 * 4] = {};
    memcpy(pfm, header, sizeof(header) - 1);
    memcpy(pfm + sizeof(header) - 1 + 257 * 4, "\0\0\x80\x3f", 4);
    char lens_path[128], mask_path[128];
    test_tmp_path(lens_path, sizeof(lens_path), "differentials.dat");
    test_tmp_path(mask_path, sizeof(mask_path), "differentials.pfm");
    EXPECT_TRUE(sys_write_entire_file(lens_path, lens, strlen(lens)));
    EXPECT_TRUE(sys_write_entire_file(mask_path, pfm, sizeof(pfm)));
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    const i32 sizes[][2] = {{1, 1}, {1, 128}, {16, 16}};
    for (int k = 0; k < 3; ++k) {
        i32 w = sizes[k][0], h = sizes[k][1];
        PbrtFilmConfig cfg = pbrt_film_config_default(w, h);
        PbrtFilm film;
        EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
        PbrtCamera cam;
        bool ok = pbrt_camera_init_realistic_with_aperture(&cam, &id, &film, 0, 1, -1,
                                                           lens_path, 2, 16, mask_path);
        EXPECT_TRUE(ok);
        if (ok) {
            SampledWavelengths swl = pbrt_swl_sample_visible(.5f);
            PbrtCameraSample sample = {vec2(0, 0), vec2(.5f, .5f), .5f, 1};
            RayDiff rd;
            int complete = 0, partial = 0;
            for (int i = 0; i < 512; ++i) {
                Float t = (Float)i / 511;
                sample.p_film = vec2(t * w, t * h);
                if (pbrt_camera_generate_ray_diff(&cam, sample, &swl, &rd) <= 0) continue;
                if (rd.has_diffs) ++complete;
                else ++partial;
            }
            Vec3f dx, dy;
            pbrt_camera_approximate_dp_dxy(&cam, vec3(0, 0, 2), vec3(0, 0, 1), .5f, 1, &dx, &dy);
            if (w == 1) {
                EXPECT_EQ_I64(complete, 0);
                EXPECT_EQ_I64(partial, h == 1 ? 16 : 0);
                sample.p_film = vec2(.5f, .5f * h);
                sample.p_lens = vec2(257.f / 512, .5f);
                EXPECT_TRUE(pbrt_camera_generate_ray_diff(&cam, sample, &swl, &rd) > 0 && !rd.has_diffs);
                EXPECT_TRUE(v3_len_sq(dx) == 0 && v3_len_sq(dy) == 0);
            } else {
                EXPECT_EQ_I64(complete, 15);
                EXPECT_EQ_I64(partial, 1);
                EXPECT_NEAR_F64(dx.x, .059255, 4e-6);
                EXPECT_NEAR_F64(dy.y, -.059237, 4e-6);
                EXPECT_TRUE(cf_isfinite(v3_len(dx)) && cf_isfinite(v3_len(dy)));
            }
            pbrt_camera_destroy(&cam);
        }
        pbrt_film_destroy(&film);
    }
    pbrt_filter_destroy(&box);
    (void)sys_unlink(lens_path);
    (void)sys_unlink(mask_path);
}

static void test_reverse_masked_lens(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(80, 40);
    cfg.pixel_bounds = bounds2i_make(pt2i(16, 8), pt2i(64, 32));
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    PbrtAnimatedTransform id = pbrt_anim_xf_static(xf_identity());
    SampledWavelengths w = pbrt_swl_sample_visible(.5f);
    PbrtCamera cam;
    char path[128];
    test_tmp_path(path, sizeof(path), "masked_lens.dat");
    const char *lens = "50 5 1.5 20\n-50 2 1 20\n0 45 0 16\n";
    EXPECT_TRUE(sys_write_entire_file(path, lens, strlen(lens)));
    bool ok = pbrt_camera_init_realistic_with_aperture(&cam, &id, &film, .125f, .625f, 7, path, 2, 16, "square");
    (void)sys_unlink(path);
    EXPECT_TRUE(ok);
    if (ok) {
        Vec3f dx, dy;
        pbrt_camera_approximate_dp_dxy(&cam, vec3(0, 0, 2), vec3(0, 0, 1), .25f, 1, &dx, &dy);
        EXPECT_TRUE(cf_isfinite(v3_len(dx)) && v3_len(dx) > 0);
        EXPECT_TRUE(cf_isfinite(v3_len(dy)) && v3_len(dy) > 0);
        Float r = PBRT_F(0.05), a = PBRT_F(0.01);
        Float area = 2 * PBRT_PI * r * (r - cf_sqrt(r * r - a * a));
        Float we = (Float)(f32)PBRT_PI / (cf_sqr(film.diagonal_m) * 2 / 5);
        PbrtCameraSample s = { vec2(53, 13), vec2(.52f, .68f), .75f, 1 };
        RayDiff rd;
        Float cached;
        // v4 retains .001f for the film diagonal and the paraxial ray height.
        PbrtCameraSample probe = s;
        probe.p_lens = vec2(0.5625, 0.625);
        Float wt = pbrt_camera_generate_ray_diff_pdf(&cam, probe, &w, &rd, &cached);
        EXPECT_TRUE(rd.ray.d.x == (sizeof(Float) == 4 ? 0x1.8b70e4p-4f : 0x1.8b719ecfd1a87p-4));
        EXPECT_TRUE(wt == (sizeof(Float) == 4 ? 0x1.62fb78p-3f : 0x1.62fcb724e26eep-3));
        EXPECT_TRUE(cached == (sizeof(Float) == 4 ? 0x1.750bbep+3f : 0x1.750a6de1d3cdbp+3));
        Float weight = pbrt_camera_generate_ray_diff_pdf(&cam, s, &w, &rd, &cached);
        EXPECT_TRUE(weight > 0 && cached > 0);
        Vec2f raster;
        EXPECT_NEAR_F64(pbrt_camera_we(&cam, rd.ray, &raster)[0], we, camera_tol * we);
        EXPECT_TRUE(v2_len(v2_sub(raster, s.p_film)) < camera_tol * 80);
        Float pos, dir;
        pbrt_camera_pdf_we(&cam, rd.ray, &pos, &dir);
        EXPECT_NEAR_F64(pos, 1 / area, camera_tol / area);
        EXPECT_NEAR_F64(dir, cached, camera_tol * cached);
        Vec3f n = v3_div(vec3(rd.ray.o.x, rd.ray.o.y, cf_sqrt(r * r - cf_sqr(rd.ray.o.x) - cf_sqr(rd.ray.o.y))), r);
        EXPECT_NEAR_F64(weight, we * v3_dot(n, rd.ray.d) / (pos * dir), camera_tol * weight);
        Ray reverse = rd.ray;
        reverse.d = v3_neg(reverse.d);
        check_camera_rejection(&cam, reverse);
        reverse = rd.ray;
        reverse.o = ray_at(reverse, 1);
        check_camera_rejection(&cam, reverse);
        PbrtCameraWiSample wi = {};
        Vec3f target = vec3(-.12f, -.12f, 2);
        EXPECT_TRUE(pbrt_camera_sample_wi(&cam, target, vec3(0, 0, 0), .25f, vec2(.75f, .75f), &wi));
        EXPECT_NEAR_F64(wi.Wi[0], we, camera_tol * we);
        EXPECT_TRUE(wi.pdf_dir > 0);
        EXPECT_TRUE(!pbrt_camera_sample_wi(&cam, target, vec3(0, 0, 0), .25f, vec2(.85f, .85f), &wi));
        pbrt_camera_destroy(&cam);
    }
    pbrt_film_destroy(&film);
}

static void test_realistic_camera(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(PBRT_F(0.5), PBRT_F(0.5)));
    PbrtFilmConfig fcfg = pbrt_film_config_default(320, 240);
    fcfg.diagonal_mm = PBRT_F(35.0);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &fcfg, &box));

    PbrtAnimatedTransform id_xf = pbrt_anim_xf_static(xf_identity());
    SampledWavelengths w = pbrt_swl_sample_visible(PBRT_F(0.5));

    /* 1. Synthetic 2-element biconvex lens (R1=+100mm, t1=10mm, n=1.5; R2=-100mm, t2=100mm, n=1.0)
     * Thin-lens formula: 1/f ~= (1.5 - 1)*(1/0.1 - 1/(-0.1)) = 10 -> f ~= 0.10m (100mm). */
    static const Float synth_lens[8] = {
         PBRT_F(100.0),  PBRT_F(10.0), PBRT_F(1.5), PBRT_F(40.0),
        -PBRT_F(100.0), PBRT_F(100.0), PBRT_F(1.0), PBRT_F(40.0)
    };
    PbrtCamera scam;
    EXPECT_TRUE(pbrt_camera_init_realistic_from_params(&scam, &id_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                                       synth_lens, 8, PBRT_F(5.0), PBRT_F(0.0)));
    EXPECT_NEAR_F32(scam.focal_length_approx, PBRT_F(0.1017), PBRT_F(0.01));

    PbrtCameraSample cs = { vec2(PBRT_F(160.0), PBRT_F(120.0)), vec2(PBRT_F(0.5), PBRT_F(0.5)), PBRT_F(0.5), PBRT_F(1.0) };
    Ray r;
    Float wt = pbrt_camera_generate_ray(&scam, cs, &w, &r);
    EXPECT_TRUE(wt > PBRT_F(0.0));
    EXPECT_NEAR_F32(v3_len(r.d), PBRT_F(1.0), PBRT_F(1e-5));
    EXPECT_TRUE(r.d.z > PBRT_F(0.99)); /* center ray points nearly straight along +Z */

    RayDiff rd;
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&scam, cs, &w, &rd) > PBRT_F(0.0) && rd.has_diffs);
    pbrt_camera_destroy(&scam);

    /* 2. Real lens .dat from pbrt-v4-scenes: dgauss.50mm.dat */
    char dgauss_path[512];
    if (test_scene_asset(dgauss_path, sizeof(dgauss_path), "lenses/dgauss.50mm.dat")) {
        PbrtCamera dcam;
        EXPECT_TRUE(pbrt_camera_init_realistic_from_file(&dcam, &id_xf, &film, PBRT_F(0.0), PBRT_F(1.0), -1,
                                                         dgauss_path, PBRT_F(5.0), PBRT_F(20.0)));
        EXPECT_EQ_I64(dcam.n_elements, 11);
        /* Double-Gauss 50mm effective focal length ~ 0.050m */
        EXPECT_NEAR_F32(dcam.focal_length_approx, PBRT_F(0.050), PBRT_F(0.005));

        i32 passed_rays = 0;
        PbrtRNG rng = pbrt_rng_make(99, 101);
        for (i32 i = 0; i < 64; ++i) {
            PbrtCameraSample s = {
                vec2(PBRT_F(160.0), PBRT_F(120.0)),
                vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)),
                PBRT_F(0.5), PBRT_F(1.0)
            };
            Ray dr;
            Float dwt = pbrt_camera_generate_ray(&dcam, s, &w, &dr);
            if (dwt > PBRT_F(0.0)) {
                ++passed_rays;
                EXPECT_NEAR_F32(v3_len(dr.d), PBRT_F(1.0), PBRT_F(1e-5));
                EXPECT_TRUE(dr.d.z > PBRT_F(0.8));
            }
        }
        EXPECT_TRUE(passed_rays >= 32);

        RayDiff drd;
        EXPECT_TRUE(pbrt_camera_generate_ray_diff(&dcam, cs, &w, &drd) > PBRT_F(0.0) && drd.has_diffs);
        pbrt_camera_destroy(&dcam);
    }

    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_disable_image_textures(void) {
    f32 pix[4 * 4 * 3];
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            Float v = ((x + y) & 1) ? PBRT_F(0.8) : PBRT_F(0.2);
            int idx = (y * 4 + x) * 3;
            pix[idx + 0] = v;
            pix[idx + 1] = v * PBRT_F(0.5);
            pix[idx + 2] = PBRT_F(1.0) - v;
        }
    }
    CImage img = {
        .width = 4, .height = 4, .n_channels = 3,
        .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB,
        .pixels_f32 = pix,
    };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_LINEAR;
    opt.disable_image_textures = true;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
    EXPECT_EQ_I64(mm.n_levels, 1);
    EXPECT_EQ_I64(mm.levels[0].width, 1);
    EXPECT_EQ_I64(mm.levels[0].height, 1);
    Vec3f a = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.125), PBRT_F(0.125)), vec2(PBRT_F(0.0), PBRT_F(0.0)), vec2(PBRT_F(0.0), PBRT_F(0.0)));
    Vec3f b = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.875), PBRT_F(0.875)), vec2(PBRT_F(0.0), PBRT_F(0.0)), vec2(PBRT_F(0.0), PBRT_F(0.0)));
    EXPECT_NEAR_F32(a.x, PBRT_F(0.5), PBRT_F(1e-4));
    EXPECT_NEAR_F32(a.y, PBRT_F(0.25), PBRT_F(1e-4));
    EXPECT_NEAR_F32(a.z, PBRT_F(0.5), PBRT_F(1e-4));
    EXPECT_NEAR_F32(a.x, b.x, PBRT_F(1e-6));
    EXPECT_NEAR_F32(a.y, b.y, PBRT_F(1e-6));
    EXPECT_NEAR_F32(a.z, b.z, PBRT_F(1e-6));
    pbrt_mipmap_destroy(&mm);
}

static void test_iss51_point_filter_and_motion_bounds(void) {
    /* 1. PBRT_FILTER_POINT rounds (st * res - 0.5) to nearest texel center */
    f32 pix[4 * 3];
    for (i32 x = 0; x < 4; ++x) {
        pix[x * 3 + 0] = (f32)(x + 1) * 0.2f;
        pix[x * 3 + 1] = 0.0f;
        pix[x * 3 + 2] = 0.0f;
    }
    CImage img = {
        .width = 4, .height = 1, .n_channels = 3,
        .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB,
        .pixels_f32 = pix,
    };
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_LINEAR;
    opt.filter_mode = PBRT_FILTER_POINT;
    opt.wrap_x = PBRT_WRAP_CLAMP;
    opt.wrap_y = PBRT_WRAP_CLAMP;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));
    /* Texel centers at u = 0.125, 0.375, 0.625, 0.875; boundaries at 0.25, 0.5, 0.75 */
    Vec3f c0 = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.24), PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    Vec3f c1 = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.26), PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    Vec3f c2 = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.49), PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    Vec3f c3 = pbrt_mipmap_lookup_rgb(&mm, vec2(PBRT_F(0.51), PBRT_F(0.5)), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(c0.x, PBRT_F(0.2), PBRT_F(1e-5));
    EXPECT_NEAR_F32(c1.x, PBRT_F(0.4), PBRT_F(1e-5));
    EXPECT_NEAR_F32(c2.x, PBRT_F(0.4), PBRT_F(1e-5));
    EXPECT_NEAR_F32(c3.x, PBRT_F(0.6), PBRT_F(1e-5));
    pbrt_mipmap_destroy(&mm);

    /* 2. Exact BoundPointMotion contains the analytical +X extremum of a rotating point */
    Transform r0 = xf_rotate_z(PBRT_F(-45.0));
    Transform r1 = xf_rotate_z(PBRT_F(135.0));
    PbrtAnimatedTransform at = pbrt_anim_xf_make(r0, PBRT_F(0.0), r1, PBRT_F(1.0));
    Bounds3f box = { vec3(PBRT_F(10.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(10.0), PBRT_F(0.0), PBRT_F(0.0)) };
    Bounds3f mb = pbrt_anim_xf_motion_bounds(&at, box);
    EXPECT_TRUE(mb.pmax.x >= PBRT_F(10.0) - PBRT_F(1e-4));
    EXPECT_TRUE(mb.pmax.y >= PBRT_F(10.0) - PBRT_F(1e-4));

    /* Check an odd angle sweep where the extremum falls strictly between 64-step grid points */
    Transform ra = xf_rotate_z(PBRT_F(-23.17));
    Transform rb = xf_rotate_z(PBRT_F(113.83));
    PbrtAnimatedTransform at2 = pbrt_anim_xf_make(ra, PBRT_F(0.0), rb, PBRT_F(1.0));
    Bounds3f mb2 = pbrt_anim_xf_motion_bounds(&at2, box);
    Float max_step_x = -PBRT_F(1e30);
    for (i32 i = 0; i <= 64; ++i) {
        Float t = (Float)i / PBRT_F(64.0);
        Vec3f pt = pbrt_anim_xf_point(&at2, vec3(PBRT_F(10.0), PBRT_F(0.0), PBRT_F(0.0)), t);
        if (pt.x > max_step_x) max_step_x = pt.x;
    }
    EXPECT_TRUE(mb2.pmax.x >= max_step_x);
    EXPECT_NEAR_F32(mb2.pmax.x, PBRT_F(10.0), PBRT_F(1e-4));
    EXPECT_NEAR_F32(mb2.pmax.y, PBRT_F(10.0), PBRT_F(1e-4));
}

static void test_iss49_trilinear_base_blend(void) {
    CImage cimg = { 0 };
    cimg.width = 4;
    cimg.height = 1;
    cimg.n_channels = 1;
    cimg.fmt = CIMG_FMT_FLOAT;
    cimg.colorspace = CIMG_CS_SRGB;
    cimg.pixels_f32 = (f32 *)sys_alloc(4 * sizeof(f32));
    for (i32 x = 0; x < 4; ++x)
        cimg.pixels_f32[x] = (f32)(x * x);

    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_TRILINEAR;
    opt.wrap_x = PBRT_WRAP_CLAMP;
    opt.wrap_y = PBRT_WRAP_CLAMP;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &cimg, opt));
    EXPECT_EQ_I64(mm.n_levels, 3);

    Vec2f st = vec2(PBRT_F(0.3), PBRT_F(0.5));
    /* Level 0 = [0,1,4,9] -> b0 = 0.7; level 1 = [0.5,6.5] -> b1 = 1.1; Lerp(0.5,b0,b1) = 0.9. */
    Float b0 = PBRT_F(0.7);
    Float b1 = PBRT_F(1.1);
    Vec2f d_half = vec2(cf_pow(PBRT_F(2.0), PBRT_F(0.5) - PBRT_F(2.0)) * PBRT_F(0.5), PBRT_F(0.0));
    Vec2f d_zero = vec2(cf_pow(PBRT_F(2.0), PBRT_F(0.0) - PBRT_F(2.0)) * PBRT_F(0.5), PBRT_F(0.0));
    Vec2f d_neg  = vec2(cf_pow(PBRT_F(2.0), -PBRT_F(0.5) - PBRT_F(2.0)) * PBRT_F(0.5), PBRT_F(0.0));
    EXPECT_NEAR_F32(pbrt_mipmap_lookup_float(&mm, st, d_half, d_half),
                    PBRT_F(0.5) * b0 + PBRT_F(0.5) * b1, PBRT_F(1e-5));
    EXPECT_NEAR_F32(pbrt_mipmap_lookup_float(&mm, st, d_zero, d_zero), b0, PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_mipmap_lookup_float(&mm, st, d_neg, d_neg), b0, PBRT_F(1e-6));

    pbrt_mipmap_destroy(&mm);
    sys_free(cimg.pixels_f32);
}

static void test_texture_store_png_and_ptex(void) {
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_POINT;
    EXPECT_TRUE(pbrt_tex_store_load_mipmap(&store, "../ll/tests/data/no-such-map.png", opt) < 0);
    i32 image = pbrt_tex_store_load_mipmap(&store, "../ll/tests/data/tex8.png", opt);
    const PbrtMIPMap *mm = pbrt_tex_store_get_mipmap(&store, image);
    EXPECT_TRUE(image == 0 && mm);
    if (mm) {
        EXPECT_TRUE(mm->orig_width == 256 && mm->orig_height == 256 && mm->n_levels == 9);
        Vec3f first = pbrt_mipmap_lookup_rgb(mm, vec2(1.0 / 512, 1.0 / 512), vec2(0, 0), vec2(0, 0));
        /* First source texel, before the scene's vertical UV flip. */
        EXPECT_NEAR_F64(first.x, pbrt_srgb8_to_linear(188), 1e-7);
        EXPECT_NEAR_F64(first.y, pbrt_srgb8_to_linear(249), 1e-7);
        EXPECT_NEAR_F64(first.z, pbrt_srgb8_to_linear(231), 1e-7);
    }

    EXPECT_TRUE(pbrt_tex_store_load_ptex(&store, "../ll/tests/data/no-such-face.ptx") < 0);
    i32 ptex = pbrt_tex_store_load_ptex(&store, "../ll/tests/data/test.ptx");
    EXPECT_TRUE(ptex == 0 && store.n_ptexs == 1);
    i32 scalar = pbrt_tex_add_float_ptex(&store, ptex, 2);
    i32 albedo = pbrt_tex_add_spec_ptex(&store, ptex, PBRT_RGB_SPEC_ALBEDO, PBRT_CS_SRGB, 0.5);
    /* Reference libPtex B-spline RGB samples at a texel center, a footprint and a face edge. */
    const struct { i32 face; Float uv, width; Vec3f rgb; } samples[] = {
        {0, 8.5 / 16, 0, {0.25f, 0.53333336f, 0.86410499f}},
        {0, 0.5, 0.25, {0.23437499f, 0.51250005f, 0.56160372f}},
        {3, 15.5 / 16, 0, {0.95295143f, 0.71504629f, 0.37316090f}},
    };
    SampledWavelengths swl = pbrt_swl_sample_visible(0.25);
    for (i32 i = 0; i < 3; ++i) {
        PbrtTexEvalCtx ctx = {.uv = {samples[i].uv, samples[i].uv}, .face_index = samples[i].face,
                              .dudx = samples[i].width, .dvdy = samples[i].width};
        Vec3f rgb = samples[i].rgb;
        EXPECT_NEAR_F64(pbrt_tex_eval_float(&store, scalar, &ctx), 2 * (rgb.x + rgb.y + rgb.z) / 3, 2e-5);
        SampledSpectrum ref = pbrt_rgb_albedo_sample(pbrt_colorspace_get(PBRT_CS_SRGB), v3_scale(rgb, 0.5), &swl);
        SampledSpectrum got = pbrt_tex_eval_spectrum(&store, albedo, &ctx, &swl);
        for (i32 lane = 0; lane < 4; ++lane) EXPECT_NEAR_F64(got[lane], ref[lane], 2e-5);
    }
    pbrt_tex_store_destroy(&store);
}

static void test_procedural_spectral_lanes(void) {
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);
    PbrtTexMapping3D map = pbrt_map3d_transform(xf_translate(vec3(1, 0, 0)));
    i32 a = pbrt_tex_add_spec_constant(&store, pbrt_spec_constant(0.25));
    i32 b = pbrt_tex_add_spec_constant(&store, pbrt_spec_constant(0.75));
    i32 checker = pbrt_tex_add_spec_checkerboard3d(&store, map, a, b);
    i32 scalar[] = {pbrt_tex_add_float_fbm(&store, map, 5, 0.625),
                    pbrt_tex_add_float_wrinkled(&store, map, 5, 0.625),
                    pbrt_tex_add_float_windy(&store, map)};
    i32 spectral[] = {pbrt_tex_add_spec_fbm(&store, map, 5, 0.625),
                      pbrt_tex_add_spec_wrinkled(&store, map, 5, 0.625),
                      pbrt_tex_add_spec_windy(&store, map)};
    SampledWavelengths swl = pbrt_swl_sample_visible(0.25);
    const Float x[] = {-0.75, 0.25, 0};
    const Float expected[] = {0.25, 0.75, 0.5};
    for (i32 i = 0; i < 3; ++i) {
        PbrtTexEvalCtx ctx = {.p = {x[i], 0.375, 0.625}, .dpdx = {0.0625, 0, 0}, .dpdy = {0, 0.125, 0}};
        SampledSpectrum check = pbrt_tex_eval_spectrum(&store, checker, &ctx, &swl);
        for (i32 lane = 0; lane < 4; ++lane) EXPECT_NEAR_F64(check[lane], expected[i], 1e-6);
        Vec3f p = v3_add(ctx.p, vec3(1, 0, 0));
        for (i32 k = 0; k < 3; ++k) {
            Float f = pbrt_tex_eval_float(&store, scalar[k], &ctx);
            if (k == 0) EXPECT_NEAR_F64(f, pbrt_fbm(p, ctx.dpdx, ctx.dpdy, 0.625, 5), 1e-7);
            if (k == 1) EXPECT_NEAR_F64(f, pbrt_turbulence(p, ctx.dpdx, ctx.dpdy, 0.625, 5), 1e-7);
            SampledSpectrum spec = pbrt_tex_eval_spectrum(&store, spectral[k], &ctx, &swl);
            for (i32 lane = 0; lane < 4; ++lane) EXPECT_NEAR_F64(spec[lane], f, 1e-7);
        }
    }
    pbrt_tex_store_destroy(&store);
}

static void test_rectangular_filters_and_negative_lobes(void) {
    PbrtFilter box, triangle, mitchell;
    const Vec2f radius = {2, 1};
    pbrt_filter_init_box(&box, radius);
    pbrt_filter_init_triangle(&triangle, radius);
    pbrt_filter_init_mitchell(&mitchell, radius, 0, 0.5);
    EXPECT_TRUE(pbrt_filter_integral(&box) == 8);
    EXPECT_TRUE(pbrt_filter_eval(&box, vec2(-2, 1)) == 1);
    EXPECT_TRUE(pbrt_filter_eval(&box, vec2(2, -1.125)) == 0);
    PbrtFilterSample sample = pbrt_filter_sample(&box, vec2(0.25, 0.75));
    EXPECT_TRUE(sample.p.x == -1 && sample.p.y == 0.5 && sample.weight == 1);
    EXPECT_TRUE(pbrt_filter_integral(&triangle) == 4);
    EXPECT_TRUE(pbrt_filter_eval(&triangle, vec2(-1, 0.5)) == 0.5);
    EXPECT_TRUE(pbrt_filter_eval(&triangle, vec2(2, 0)) == 0);
    sample = pbrt_filter_sample(&triangle, vec2(0.125, 0.875));
    EXPECT_TRUE(sample.p.x == -1 && sample.p.y == 0.5 && sample.weight == 1);
    /* B=0, C=1/2 is Catmull-Rom. At 3/4 radius its one-dimensional value is -1/16. */
    EXPECT_TRUE(pbrt_filter_integral(&mitchell) == 0.5);
    EXPECT_TRUE(pbrt_filter_eval(&mitchell, vec2(0, 0)) == 1);
    EXPECT_TRUE(pbrt_filter_eval(&mitchell, vec2(-1.5, 0)) == -0.0625);
    EXPECT_TRUE(pbrt_filter_eval(&mitchell, vec2(1.5, -0.75)) == 1.0 / 256);
    EXPECT_TRUE(pbrt_filter_eval(&mitchell, vec2(2, 0)) == 0);
    pbrt_filter_destroy(&mitchell);
    pbrt_filter_destroy(&triangle);
    pbrt_filter_destroy(&box);
}

static void test_animated_ray_inverse(void) {
    Transform id = pbrt_transform_from_quat(pbrt_quat_identity());
    Transform start = xf_compose(id, xf_translate(vec3(-2, 2, 0)));
    Transform end = xf_translate(vec3(6, -2, 0));
    PbrtAnimatedTransform at = pbrt_anim_xf_make(start, 1, end, 3);
    const Float times[] = {-1, 1, 1.5, 2, 3, 4};
    const Float x[] = {-1, -1, 1, 3, 7, 7}, y[] = {4, 4, 3, 2, 0, 0};
    for (i32 i = 0; i < 6; ++i) {
        Ray input = {.o = {1, 2, 0}, .d = {0, 0, 2}, .time = times[i], .medium_id = 17};
        Ray world = pbrt_anim_xf_ray(&at, input);
        EXPECT_TRUE(world.o.x == x[i] && world.o.y == y[i] && world.o.z == 0);
        EXPECT_TRUE(world.d.x == 0 && world.d.y == 0 && world.d.z == 2);
        Ray local = pbrt_anim_xf_inv_ray(&at, world);
        EXPECT_TRUE(local.o.x == 1 && local.o.y == 2 && local.o.z == 0);
        EXPECT_TRUE(local.d.x == 0 && local.d.y == 0 && local.d.z == 2);
        EXPECT_TRUE(local.time == times[i] && local.medium_id == 17);
    }
}

static void test_polar_mapping_finite_differences(void) {
    Transform xf = xf_compose(xf_translate(vec3(2, -1, 3)), xf_scale(-2, 3, 4));
    const PbrtTexMapping2D maps[] = {
        pbrt_map2d_spherical(xf), pbrt_map2d_cylindrical(xf),
        pbrt_map2d_spherical(xf_identity()), pbrt_map2d_cylindrical(xf_identity()),
    };
    const Float h = sizeof(Float) == 4 ? PBRT_F(0x1p-10) : PBRT_F(0x1p-16);
    const Float tol = sizeof(Float) == 4 ? PBRT_F(0.00015) : PBRT_F(1e-9);
    for (usize i = 0; i < 4; ++i) {
        PbrtTexEvalCtx ctx = {
            .p = i < 2 ? vec3(0.25, 1, 0.5) : vec3(i == 2 ? 1 : -1, 0, -0.5),
            .dpdx = vec3(1.5, -0.25, 2), .dpdy = vec3(0.5, 1, -0.75),
        };
        Vec2f st, d[2];
        pbrt_map2d_eval(&maps[i], &ctx, &st, &d[0], &d[1]);
        for (usize axis = 0; axis < 2; ++axis) {
            Vec3f delta = v3_scale(axis == 0 ? ctx.dpdx : ctx.dpdy, h);
            PbrtTexEvalCtx minus = ctx, plus = ctx;
            minus.p = v3_sub(ctx.p, delta);
            plus.p = v3_add(ctx.p, delta);
            Vec2f lo, hi, unused_x, unused_y;
            pbrt_map2d_eval(&maps[i], &minus, &lo, &unused_x, &unused_y);
            pbrt_map2d_eval(&maps[i], &plus, &hi, &unused_x, &unused_y);
            Vec2f diff = vec2(hi.x - lo.x, hi.y - lo.y);
            // Only the angular coordinate wraps at the seam.
            Float *angle = maps[i].kind == PBRT_MAP2D_SPHERICAL ? &diff.y : &diff.x;
            if (*angle > 0.5) *angle -= 1;
            if (*angle < -0.5) *angle += 1;
            EXPECT_NEAR_F64(d[axis].x, diff.x / (2 * h), tol);
            EXPECT_NEAR_F64(d[axis].y, diff.y / (2 * h), tol);
        }
    }
}

static void test_wide_rec2020_film_crop_and_weights(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(0.5, 0.5));
    PbrtFilmConfig cfg = pbrt_film_config_default(130, 130);
    cfg.pixel_bounds = (Bounds2i){pt2i(1, 1), pt2i(129, 129)};
    cfg.colorspace_id = PBRT_CS_REC2020;
    cfg.write_fp16 = false;
    PbrtFilm film;
    bool ok = pbrt_film_init(&film, &cfg, &box);
    EXPECT_TRUE(ok);
    if (!ok) return;
    film.spp = 16;
    const SampledWavelengths swl = { .lambda = {555, 555, 555, 555}, .pdf = {1, 1, 1, 1} };
    pbrt_film_add_sample(&film, pt2i(1, 1), spec_splat(1), &swl, nullptr, 2);
    pbrt_film_add_sample(&film, pt2i(128, 128), spec_splat(1), &swl, nullptr, 1);
    pbrt_film_add_sample(&film, pt2i(128, 128), spec_zero(), &swl, nullptr, 1);
    pbrt_film_add_sample(&film, pt2i(129, 1), spec_splat(10), &swl, nullptr, 1);

    // CIE XYZ at 555 nm, in linear Rec.2020 (EXR) and linear sRGB (PFM).
    const f32 expected[][3] = {{0.52189f, 1.27518f, -0.02832f}, {0.119292f, 1.37991f, -0.169417f}};
    for (int i = 0; i < 2; ++i) {
        char name[64], path[128];
        c_snprintf(name, sizeof(name), "crop-%llu.%s", (unsigned long long)sys_current_tid(), i ? "pfm" : "exr");
        test_tmp_path(path, sizeof(path), name);
        CImage img = {};
        bool read = pbrt_film_write_image(&film, path, 1) && c_image_read(path, CIMG_ENC_LINEAR, 0, &img);
        (void)sys_unlink(path);
        bool valid = read && img.width == 128 && img.height == 128 && img.n_channels == 3 && img.pixels_f32;
        EXPECT_TRUE(valid);
        if (valid) {
            EXPECT_TRUE(img.colorspace == (i ? CIMG_CS_SRGB : CIMG_CS_REC2020));
            if (i == 0) {
                EXPECT_TRUE(img.data_x0 == 1 && img.data_y0 == 1 && img.data_x1 == 129 && img.data_y1 == 129);
                EXPECT_TRUE(img.full_w == 130 && img.full_h == 130 && img.spp == 16);
            }
            const usize last = (128 * 128 - 1) * 3;
            for (int ch = 0; ch < 3; ++ch) {
                EXPECT_NEAR_F32(img.pixels_f32[ch], expected[i][ch], 1e-3f);
                EXPECT_NEAR_F32(img.pixels_f32[last + ch], 0.5f * expected[i][ch], 1e-3f);
            }
            bool black = true;
            for (usize j = 3; j < last; ++j) black &= img.pixels_f32[j] == 0;
            EXPECT_TRUE(black);
        }
        c_image_free(&img);
    }
    pbrt_film_destroy(&film);
}

static void test_perspective_missing_differentials(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(100, 100);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    Bounds2f screen = pbrt_camera_default_screen_window(film.full_resolution, 0);
    PbrtCamera cam;
    EXPECT_TRUE(pbrt_camera_init_perspective(&cam, nullptr, &film, 0, 1, -1, 10, screen, 0, 10));

    SurfaceInteraction hit = { .p = { 0, 0, 5 }, .n = { 0, 0, -1 }, .time = .5f,
                               .dpdu = { 1, 0, 0 }, .dpdv = { 0, 1, 0 } };
    Vec3f dx, dy;
    pbrt_camera_approximate_dp_dxy(&cam, hit.p, hit.n, hit.time, 1, &dx, &dy);
    /* The minimum over the film is slightly smaller than a pixel at the center. */
    Float size = 2 * cf_tan(pbrt_radians(5)) * hit.p.z / 100;
    EXPECT_TRUE(cf_fabs(v3_len(dx) - size) < PBRT_F(.03) * size);
    EXPECT_TRUE(cf_fabs(v3_len(dy) - size) < PBRT_F(.03) * size);
    const RayDiff missing = {};
    const RayDiff parallel = { .has_diffs = true, .rx_d = { 1, 0, 0 }, .ry_d = { 0, 1, 1 } };
    const i32 counts[] = { 1, 16, 64, 256 };
    for (i32 i = 0; i < 4; ++i) {
        Float scale = i == 0 ? 1 : i == 1 ? .25f : .125f;
        Vec3f x = v3_scale(dx, scale), y = v3_scale(dy, scale);
        for (i32 j = 0; j < 4; ++j) {
            SurfaceInteraction si = hit;
            if (j == 3)
                pbrt_si_approximate_differentials(&si, &cam, scale);
            else
                pbrt_si_compute_differentials(&si, j == 0 ? nullptr : j == 1 ? &missing : &parallel,
                                               &cam, counts[i], false);
            EXPECT_TRUE(si.dpdx.x == x.x && si.dpdx.y == x.y && si.dpdx.z == x.z);
            EXPECT_TRUE(si.dpdy.x == y.x && si.dpdy.y == y.y && si.dpdy.z == y.z);
            EXPECT_TRUE(si.dudx == x.x && si.dvdx == x.y && si.dudy == y.x && si.dvdy == y.y);
        }
    }
    pbrt_camera_destroy(&cam);
    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_orthographic_animated_screen_window(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(80, 40);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    /* CameraWorld uses the camera's midpoint (3, 3, 2) as its origin. */
    Transform world_from_render = xf_translate(vec3(3, 3, 2));
    Transform rotation = xf_rotate_y(90);
    PbrtAnimatedTransform moving = pbrt_anim_xf_make(
        xf_compose(xf_translate(vec3(-2, -1, 1)), rotation), 0,
        xf_compose(xf_translate(vec3(2, 1, -1)), rotation), 1);
    Bounds2f screen = bounds2f_make(vec2(-1, -2), vec2(3, 1));
    PbrtCamera cam;
    EXPECT_TRUE(pbrt_camera_init_orthographic(&cam, &moving, &film, 0, 1, -1, screen, 0, 10));
    const Float times[] = { 0, .25f, .5f, 1 };
    for (i32 i = 0; i < 4; ++i) {
        Float t = times[i];
        PbrtCameraSample s = { vec2(20, 30), vec2(.5f, .5f), t, 1 };
        RayDiff rd;
        EXPECT_TRUE(pbrt_camera_generate_ray_diff(&cam, s, nullptr, &rd) == 1 && rd.has_diffs);
        Vec3f world = vec3(1 + 4 * t, 2 + 2 * t - 1.25f, 3 - 2 * t);
        Vec3f origin = xf_inv_point(&world_from_render, world);
        EXPECT_TRUE(rd.ray.time == t);
        EXPECT_TRUE(v3_len(v3_sub(xf_point(&world_from_render, rd.ray.o), world)) < PBRT_F(1e-6));
        EXPECT_TRUE(v3_len(v3_sub(rd.ray.o, origin)) < PBRT_F(1e-6));
        EXPECT_TRUE(v3_len(v3_sub(rd.ray.d, vec3(1, 0, 0))) < PBRT_F(1e-6));
        Vec3f local = pbrt_anim_xf_inv_point(&moving, origin, t);
        EXPECT_TRUE(v3_len(v3_sub(local, vec3(0, -1.25f, 0))) < PBRT_F(1e-6));
        EXPECT_TRUE(v3_len(v3_sub(rd.rx_o, v3_add(origin, vec3(0, 0, -PBRT_F(.05))))) < PBRT_F(1e-6));
        EXPECT_TRUE(v3_len(v3_sub(rd.ry_o, v3_add(origin, vec3(0, -PBRT_F(.075), 0)))) < PBRT_F(1e-6));
    }
    pbrt_camera_destroy(&cam);
    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_spherical_mapping_and_shutter(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    PbrtFilmConfig cfg = pbrt_film_config_default(80, 40);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
    for (i32 latlong = 0; latlong < 2; ++latlong) {
        PbrtSphericalMapping mapping = latlong ? PBRT_SPHERICAL_EQUIRECTANGULAR : PBRT_SPHERICAL_EQUAL_AREA;
        PbrtCamera cam;
        EXPECT_TRUE(pbrt_camera_init_spherical(&cam, nullptr, &film, .75f, .25f, -1, mapping));
        EXPECT_TRUE(pbrt_camera_sample_time(&cam, 0) == .25f && pbrt_camera_sample_time(&cam, 1) == .75f);
        PbrtCameraSample s = { vec2(40, 20), vec2(.5f, .5f), .25f, 1 };
        Ray ray;
        EXPECT_TRUE(pbrt_camera_generate_ray(&cam, s, nullptr, &ray) == 1);
        Vec3f axis = latlong ? vec3(-1, 0, 0) : vec3(0, 1, 0);
        EXPECT_TRUE(v3_len(v3_sub(ray.d, axis)) < PBRT_F(1e-6));
        Vec3f sum = {};
        for (i32 y = 0; y < 16; ++y) {
            for (i32 x = 0; x < 32; ++x) {
                s.p_film = vec2(((Float)x + .5f) * 2.5f, ((Float)y + .5f) * 2.5f);
                RayDiff rd;
                EXPECT_TRUE(pbrt_camera_generate_ray(&cam, s, nullptr, &ray) == 1);
                EXPECT_TRUE(pbrt_camera_generate_ray_diff(&cam, s, nullptr, &rd) == 1 && rd.has_diffs);
                EXPECT_TRUE(ray.time == .375f && rd.ray.time == ray.time);
                EXPECT_TRUE(v3_len_sq(v3_sub(rd.ray.d, ray.d)) == 0);
                EXPECT_TRUE(cf_fabs(v3_len(ray.d) - 1) < PBRT_F(1e-5));
                if (latlong)
                    EXPECT_TRUE(cf_fabs(ray.d.y - cf_cos(PBRT_PI * ((Float)y + .5f) / 16)) < PBRT_F(1e-6));
                sum = v3_add(sum, ray.d);
            }
        }
        EXPECT_TRUE(v3_len(sum) / 512 < PBRT_F(1e-5));
        pbrt_camera_destroy(&cam);
    }
    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

static void test_film_output_open_failure_and_retry(void) {
    const struct { PbrtFilmKind kind; const char *ext; } cases[] = {
        {PBRT_FILM_RGB, "pfm"}, {PBRT_FILM_RGB, "exr"},
        {PBRT_FILM_GBUFFER, "exr"}, {PBRT_FILM_SPECTRAL, "exr"}
    };
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(.5f, .5f));
    const SampledWavelengths swl = {.lambda = {555, 555, 555, 555}, .pdf = {1, 1, 1, 1}};
    for (usize k = 0; k < ARRAY_LEN(cases); ++k) {
        PbrtFilmConfig cfg = pbrt_film_config_default(5, 4);
        cfg.kind = cases[k].kind;
        cfg.pixel_bounds = bounds2i_make(pt2i(2, 1), pt2i(4, 3));
        cfg.write_fp16 = false;
        PbrtFilm film;
        bool ok = pbrt_film_init(&film, &cfg, &box);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        film.spp = 7;
        f32 expected[12];
        for (i32 i = 0; i < 4; ++i) {
            Point2i p = pt2i(2 + i % 2, 1 + i / 2);
            pbrt_film_add_sample(&film, p, spec_splat((Float)(i + 1)), &swl, nullptr, 2);
            Vec3f rgb = pbrt_film_get_pixel_rgb(&film, p, 1);
            expected[3 * i] = (f32)rgb.x;
            expected[3 * i + 1] = (f32)rgb.y;
            expected[3 * i + 2] = (f32)rgb.z;
        }
        EXPECT_TRUE(expected[1] > 0 && expected[10] > expected[1]);

        char name[80], path[128];
        c_snprintf(name, sizeof(name), "film-retry-%llu-%d.%s",
                   (unsigned long long)sys_current_tid(), (int)k, cases[k].ext);
        test_tmp_path(path, sizeof(path), name);
        // An existing directory at the output path prevents opening the file.
        bool blocked = sys_mkdir(path) == 0;
        EXPECT_TRUE(blocked);
        if (!blocked) {
            pbrt_film_destroy(&film);
            continue;
        }
        EXPECT_TRUE(!pbrt_film_write_image(&film, path, 1));
#if defined(_WIN32)
        const char *expected_error = "Access denied";
#else
        const char *expected_error = "Is a directory";
#endif
        EXPECT_TRUE(c_streq(pbrt_film_write_error(&film, path, 1, false), expected_error));
        if (cfg.kind != PBRT_FILM_SPECTRAL)
            EXPECT_TRUE(c_streq(pbrt_film_write_error(&film, path, 1, true), expected_error));
        EXPECT_TRUE(sys_rmdir(path) == 0);
        CImage img = {};
        bool read = pbrt_film_write_image(&film, path, 1) && c_image_read(path, CIMG_ENC_LINEAR, 0, &img);
        EXPECT_TRUE(sys_unlink(path) == 0);
        i32 channels = cfg.kind == PBRT_FILM_GBUFFER ? 25 : cfg.kind == PBRT_FILM_SPECTRAL ? 3 + cfg.n_buckets : 3;
        bool valid = read && img.width == 2 && img.height == 2 && img.n_channels == channels && img.pixels_f32;
        EXPECT_TRUE(valid);
        if (valid) {
            for (i32 i = 0; i < 4; ++i)
                for (i32 c = 0; c < 3; ++c)
                    EXPECT_TRUE(img.pixels_f32[i * channels + c] == expected[3 * i + c]);
            if (c_streq(cases[k].ext, "exr")) {
                EXPECT_TRUE(img.full_w == 5 && img.full_h == 4 && img.spp == 7);
                EXPECT_TRUE(img.data_x0 == 2 && img.data_y0 == 1 && img.data_x1 == 4 && img.data_y1 == 3);
            }
        }
        c_image_free(&img);
        pbrt_film_destroy(&film);
    }
    pbrt_filter_destroy(&box);
}

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    (void)argc;
    (void)argv;
    c_printf("=== C23 Textures, MIPMap, Film & Cameras Test Suite ===\n");

    TEST_RUN(film_output_open_failure_and_retry);
    TEST_RUN(perspective_missing_differentials);
    TEST_RUN(orthographic_animated_screen_window);
    TEST_RUN(spherical_mapping_and_shutter);
    TEST_RUN(wide_rec2020_film_crop_and_weights);
    TEST_RUN(polar_mapping_finite_differences);
    TEST_RUN(rectangular_filters_and_negative_lobes);
    TEST_RUN(animated_ray_inverse);
    TEST_RUN(texture_store_png_and_ptex);
    TEST_RUN(procedural_spectral_lanes);
    TEST_RUN(spectrum_descriptor);
    TEST_RUN(mipmap_filters_and_wrap);
    TEST_RUN(ewa_fp32_reference);
    TEST_RUN(ewa_wide_footprint);
    TEST_RUN(normal_map_linear_bytes);
    TEST_RUN(normal_map_native_grid);
    TEST_RUN(mipmap_srgb_bytes);
    TEST_RUN(rgb_image_scalar_and_scale);
    TEST_RUN(mipmap_source_channels);
    TEST_RUN(mipmap_gamma_and_ewa);
    TEST_RUN(camera_inverse_differentials);
    TEST_RUN(mipmap_unquantized_reductions);
    TEST_RUN(mipmap_level0_normal_unblurred);
    TEST_RUN(disable_image_textures);
    TEST_RUN(iss51_point_filter_and_motion_bounds);
    TEST_RUN(mipmap_resize_one_axis);
    TEST_RUN(bilerp_cpu_rounding);
    TEST_RUN(image_mapping_derivatives);
    TEST_RUN(procedural_and_real_textures);
    TEST_RUN(bump_and_normal_map);
    TEST_RUN(camera_trajectory);
    TEST_RUN(extreme_camera_transform);
    TEST_RUN(animated_transform);
    TEST_RUN(filters_and_sampler);
    TEST_RUN(film_double_accumulators);
    TEST_RUN(film_rgb_splat_sensor_io);
    TEST_RUN(differential_plane);
    TEST_RUN(differential_filter_disable);
    TEST_RUN(camera_minimum_differentials);
    TEST_RUN(perspective_oblique_raster);
    TEST_RUN(cameras_projective_and_spherical);
    TEST_RUN(sensor_calibration);
    TEST_RUN(film_output_colorspace);
    TEST_RUN(film_hdr_files);
    TEST_RUN(film_transport);
    TEST_RUN(shutter_camera_metadata);
    TEST_RUN(orthographic_origin_cancellation);
    TEST_RUN(reverse_projective_and_spherical);
    TEST_RUN(reverse_filter_support);
    TEST_RUN(realistic_aperture_mask);
    TEST_RUN(reverse_masked_lens);
    TEST_RUN(minimum_aperture_differentials);
    TEST_RUN(realistic_camera);
    TEST_RUN(iss49_trilinear_base_blend);

    c_printf("Results: %d passed, %d failed\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
