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
#include "sys/test_harness.h"

#define BENCH_SCENES_DIR "../private/bench/pbrt-v4-scenes"

/* ============================================================================
 * 1. PbrtSpectrum Tests
 * ============================================================================ */

static void test_spectrum_descriptor(void) {
    SampledWavelengths swl = pbrt_swl_sample_visible(0.37f);

    PbrtSpectrum sc = pbrt_spec_constant(0.75f);
    SampledSpectrum v = pbrt_spectrum_eval(&sc, &swl);
    EXPECT_NEAR_F32(v[0], 0.75f, 1e-6f);
    EXPECT_NEAR_F32(v[3], 0.75f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_spectrum_max_value(&sc), 0.75f, 1e-6f);

    PbrtSpectrum sa = pbrt_spec_rgb_albedo(vec3(0.8f, 0.2f, 0.1f), PBRT_CS_SRGB);
    SampledSpectrum va = pbrt_spectrum_eval(&sa, &swl);
    EXPECT_TRUE(spec_min_comp(va) >= 0.0f && spec_max_comp(va) <= 1.0f);
    EXPECT_TRUE(pbrt_spectrum_max_value(&sa) >= spec_max_comp(va) - 1e-4f);

    PbrtSpectrum su = pbrt_spec_rgb_unbounded(vec3(2.5f, 0.5f, 0.2f), PBRT_CS_SRGB);
    SampledSpectrum vu = pbrt_spectrum_eval(&su, &swl);
    EXPECT_TRUE(spec_max_comp(vu) > 0.0f);
    EXPECT_TRUE(pbrt_spectrum_max_value(&su) >= spec_max_comp(vu) - 1e-3f);

    PbrtSpectrum si = pbrt_spec_rgb_illuminant(vec3(1.0f, 1.0f, 1.0f), PBRT_CS_SRGB);
    SampledSpectrum vi = pbrt_spectrum_eval(&si, &swl);
    EXPECT_TRUE(spec_min_comp(vi) > 0.0f);
    EXPECT_TRUE(pbrt_spectrum_max_value(&si) > 0.0f);

    PbrtSpectrum bb = pbrt_spec_blackbody(6500.0f, true);
    SampledSpectrum vbb = pbrt_spectrum_eval(&bb, &swl);
    EXPECT_TRUE(spec_min_comp(vbb) > 0.0f && spec_max_comp(vbb) <= 1.0001f);
    EXPECT_NEAR_F32(pbrt_spectrum_max_value(&bb), 1.0f, 1e-5f);

    PbrtSpectrum nm = pbrt_spec_named_by_name("stdillum-D65");
    EXPECT_TRUE(nm.named.id >= 0);
    SampledSpectrum vnm = pbrt_spectrum_eval(&nm, &swl);
    EXPECT_TRUE(spec_min_comp(vnm) > 0.0f);

    static const f32 pairs[6] = { 400.0f, 0.2f, 550.0f, 0.8f, 700.0f, 0.4f };
    PbrtSpectrum pwl = pbrt_spec_pwl(pairs, 6, 2.0f, true);
    EXPECT_NEAR_F32(pbrt_spectrum_eval_lambda(&pwl, 350.0f), 0.4f, 1e-5f);
    EXPECT_NEAR_F32(pbrt_spectrum_eval_lambda(&pwl, 550.0f), 1.6f, 1e-5f);
    EXPECT_NEAR_F32(pbrt_spectrum_eval_lambda(&pwl, 750.0f), 0.8f, 1e-5f);
    EXPECT_NEAR_F32(pbrt_spectrum_max_value(&pwl), 1.6f, 1e-5f);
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
        cimg.pixels_f32[4 * i + 0] = 0.25f;
        cimg.pixels_f32[4 * i + 1] = 0.50f;
        cimg.pixels_f32[4 * i + 2] = 0.75f;
        cimg.pixels_f32[4 * i + 3] = 0.30f; /* linear alpha */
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

    f32 rgba[4];
    pbrt_mipmap_lookup_rgba(&mm, vec2(0.37f, 0.61f), vec2(0.05f, 0.01f), vec2(0.01f, 0.04f), rgba);
    EXPECT_NEAR_F32(rgba[0], 0.25f, 1e-3f);
    EXPECT_NEAR_F32(rgba[1], 0.50f, 1e-3f);
    EXPECT_NEAR_F32(rgba[2], 0.75f, 1e-3f);
    EXPECT_NEAR_F32(rgba[3], 0.30f, 1e-3f);
    EXPECT_NEAR_F32(pbrt_mipmap_lookup_alpha(&mm, vec2(0.5f, 0.5f)), 0.30f, 1e-3f);

    /* Wrap BLACK outside [0, 1] */
    mm.wrap_x = PBRT_WRAP_BLACK;
    mm.wrap_y = PBRT_WRAP_BLACK;
    mm.filter_mode = PBRT_FILTER_POINT;
    Vec3f blk = pbrt_mipmap_lookup_rgb(&mm, vec2(1.5f, 0.5f), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(blk.x, 0.0f, 1e-6f);
    EXPECT_NEAR_F32(blk.y, 0.0f, 1e-6f);

    /* Wrap CLAMP outside [0, 1] */
    mm.wrap_x = PBRT_WRAP_CLAMP;
    mm.wrap_y = PBRT_WRAP_CLAMP;
    Vec3f clp = pbrt_mipmap_lookup_rgb(&mm, vec2(2.5f, -0.5f), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(clp.x, 0.25f, 1e-3f);
    EXPECT_NEAR_F32(clp.z, 0.75f, 1e-3f);

    /* Scale + invert */
    mm.scale = 2.0f;
    mm.invert = true;
    Vec3f inv = pbrt_mipmap_lookup_rgb(&mm, vec2(0.5f, 0.5f), vec2(0, 0), vec2(0, 0));
    EXPECT_NEAR_F32(inv.x, 0.5f, 1e-3f);  /* 1 - 2 * 0.25 */
    EXPECT_NEAR_F32(inv.y, 0.0f, 1e-3f);  /* 1 - 2 * 0.50 */
    EXPECT_NEAR_F32(inv.z, 0.0f, 1e-3f);  /* max(0, 1 - 2 * 0.75) */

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
    Vec3f rgb = pbrt_mipmap_lookup_rgb(&mm, vec2(0.5f, 0.5f), vec2(0.25f, 0), vec2(0, 0.25f));
    EXPECT_TRUE(rgb.x == 0.0f);
    EXPECT_TRUE(rgb.y == 2.5f);
    EXPECT_TRUE(rgb.z == 0x1.ffc002p+15f);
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
            f32 r = ((x + y) & 1) ? 0.9f : 0.1f;
            img.pixels_f32[off + 0] = r;
            img.pixels_f32[off + 1] = 0.5f;
            img.pixels_f32[off + 2] = 0.9f;
        }
    }

    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.filter_mode = PBRT_FILTER_TRILINEAR;
    PbrtMIPMap mm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &img, opt));

    /* Center of texel (0, 0) is st = (0.5/16, 0.5/16) -> exact value 0.1 */
    Vec2f st = vec2(0.5f / 16.0f, 0.5f / 16.0f);
    /* Huge footprint blurs Trilinear/EWA completely to average 0.5 */
    Vec3f blurred_tri = pbrt_mipmap_lookup_rgb(&mm, st, vec2(0.5f, 0.0f), vec2(0.0f, 0.5f));
    EXPECT_NEAR_F32(blurred_tri.x, 0.5f, 1e-4f);

    mm.filter_mode = PBRT_FILTER_EWA;
    Vec3f blurred_ewa = pbrt_mipmap_lookup_rgb(&mm, st, vec2(0.5f, 0.0f), vec2(0.0f, 0.5f));
    EXPECT_NEAR_F32(blurred_ewa.x, 0.5f, 1e-2f);

    /* Level-0 normal lookup MUST stay razor sharp (0.1 at even texel, 0.9 at odd texel)! */
    Vec3f sharp0 = pbrt_mipmap_lookup_normal(&mm, st);
    Vec3f sharp1 = pbrt_mipmap_lookup_normal(&mm, vec2(1.5f / 16.0f, 0.5f / 16.0f));
    EXPECT_NEAR_F32(sharp0.x, 0.1f, 1e-5f);
    EXPECT_NEAR_F32(sharp1.x, 0.9f, 1e-5f);

    pbrt_mipmap_destroy(&mm);
    sys_free(img.pixels_f32);
}

/* ============================================================================
 * 3. Procedural Textures, Real Bench Assets, Alpha, BumpMap & NormalMap
 * ============================================================================ */

static void test_procedural_and_real_textures(void) {
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);

    PbrtTexMapping2D uv_map = pbrt_map2d_uv(1.0f, 1.0f, 0.0f, 0.0f);
    PbrtTexMapping3D id_map = pbrt_map3d_identity();
    SampledWavelengths swl = pbrt_swl_sample_visible(0.25f);

    i32 fc0 = pbrt_tex_add_float_constant(&store, 0.2f);
    i32 fc1 = pbrt_tex_add_float_constant(&store, 0.8f);
    i32 famt = pbrt_tex_add_float_constant(&store, 0.25f);
    i32 fmix = pbrt_tex_add_float_mix(&store, fc0, fc1, famt);
    i32 fsc = pbrt_tex_add_float_scale(&store, fmix, fc1);
    i32 fdmix = pbrt_tex_add_float_directionmix(&store, fc1, fc0, vec3(0, 0, 1));
    i32 fbilerp = pbrt_tex_add_float_bilerp(&store, uv_map, 0.0f, 1.0f, 2.0f, 3.0f);
    i32 fchk_pt = pbrt_tex_add_float_checkerboard2d(&store, pbrt_map2d_uv(2.0f, 2.0f, 0, 0),
                                                    fc0, fc1, PBRT_CHECKER_AA_NONE);
    i32 fchk_aa = pbrt_tex_add_float_checkerboard2d(&store, pbrt_map2d_uv(2.0f, 2.0f, 0, 0),
                                                    fc0, fc1, PBRT_CHECKER_AA_CLOSED_FORM);
    i32 fchk_3d = pbrt_tex_add_float_checkerboard3d(&store, id_map, fc0, fc1);
    i32 fdots = pbrt_tex_add_float_dots(&store, pbrt_map2d_uv(4.0f, 4.0f, 0, 0), fc1, fc0);
    i32 ffbm = pbrt_tex_add_float_fbm(&store, id_map, 6, 0.5f);
    i32 fwrink = pbrt_tex_add_float_wrinkled(&store, id_map, 6, 0.5f);
    i32 fwind = pbrt_tex_add_float_windy(&store, id_map);
    i32 fmarb = pbrt_tex_add_float_marble(&store, id_map, 6, 0.5f, 1.0f, 0.2f);

    PbrtTexEvalCtx ctx = {
        .p = vec3(0.3f, 0.7f, 1.2f),
        .dpdx = vec3(0.01f, 0.0f, 0.0f),
        .dpdy = vec3(0.0f, 0.01f, 0.0f),
        .n = vec3(0.0f, 0.0f, 1.0f),
        .uv = vec2(0.25f, 0.25f),
        .dudx = 0.01f, .dvdx = 0.0f,
        .dudy = 0.0f,  .dvdy = 0.01f,
        .face_index = 0
    };

    /* Mix: (1 - 0.25)*0.2 + 0.25*0.8 = 0.35 */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fmix, &ctx), 0.35f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fsc, &ctx), 0.28f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fdmix, &ctx), 0.8f, 1e-6f);
    /* Bilerp at (0.25, 0.25): 0.75*0.75*0 + 0.75*0.25*1 + 0.25*0.75*2 + 0.25*0.25*3 = 0.75 */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fbilerp, &ctx), 0.75f, 1e-6f);

    /* Checkerboard 2D parity: st=(0.5, 0.5) -> floor(0.5)+floor(0.5)=0 -> tex1 (0.2) */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_pt, &ctx), 0.2f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_aa, &ctx), 0.2f, 1e-3f);
    ctx.uv = vec2(0.75f, 0.25f); /* st=(1.5, 0.5) -> parity 1 -> tex2 (0.8) */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_pt, &ctx), 0.8f, 1e-6f);
    /* Huge filter width AA converges to average 0.5 */
    PbrtTexEvalCtx blur_ctx = ctx;
    blur_ctx.dudx = 4.0f; blur_ctx.dvdy = 4.0f;
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_aa, &blur_ctx), 0.5f, 0.05f);

    /* Checkerboard 3D at (0.3, 0.7, 1.2) -> (0+0+1)&1 = 1 -> tex2 (0.8) */
    EXPECT_NEAR_F32(pbrt_tex_eval_float(&store, fchk_3d, &ctx), 0.8f, 0.05f);

    /* Procedural noise textures produce finite reasonable values */
    f32 v_dots = pbrt_tex_eval_float(&store, fdots, &ctx);
    EXPECT_TRUE(v_dots == 0.2f || v_dots == 0.8f);
    EXPECT_TRUE(c_isfinitef(pbrt_tex_eval_float(&store, ffbm, &ctx)));
    EXPECT_TRUE(pbrt_tex_eval_float(&store, fwrink, &ctx) >= 0.0f);
    EXPECT_TRUE(c_isfinitef(pbrt_tex_eval_float(&store, fwind, &ctx)));
    f32 v_marb = pbrt_tex_eval_float(&store, fmarb, &ctx);
    EXPECT_TRUE(v_marb > 0.2f && v_marb < 1.2f);

    /* Spectrum Marble + Checkerboard */
    i32 smarb = pbrt_tex_add_spec_marble(&store, id_map, 6, 0.5f, 1.0f, 0.2f);
    SampledSpectrum smv = pbrt_tex_eval_spectrum(&store, smarb, &ctx, &swl);
    EXPECT_TRUE(spec_min_comp(smv) > 0.0f && spec_max_comp(smv) <= 1.0f);

    /* Alpha callback contract PbrtAlphaEvalFn */
    PbrtAlphaEvalFn alpha_fn = pbrt_tex_eval_alpha;
    EXPECT_NEAR_F32(alpha_fn(&store, fc1, vec2(0.5f, 0.5f), 0), 0.8f, 1e-6f);

    /* Real EXR & PNG textures from pbrt-v4-scenes if present on disk */
    const char *exr_path = BENCH_SCENES_DIR "/barcelona-pavilion/textures/sky.exr";
    const char *png_path = BENCH_SCENES_DIR "/barcelona-pavilion/textures/Mies-BCN_M01.png";
    if (sys_file_exists(exr_path)) {
        PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
        opt.encoding = CIMG_ENC_LINEAR;
        i32 mm_exr = pbrt_tex_store_load_mipmap(&store, exr_path, opt);
        EXPECT_TRUE(mm_exr >= 0);
        i32 stex = pbrt_tex_add_spec_imagemap(&store, uv_map, mm_exr,
                                              PBRT_RGB_SPEC_ILLUMINANT, 1.0f, false);
        SampledSpectrum sky = pbrt_tex_eval_spectrum(&store, stex, &ctx, &swl);
        EXPECT_TRUE(!spec_has_nan(sky) && spec_max_comp(sky) > 0.0f);
    }
    if (sys_file_exists(png_path)) {
        PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
        opt.encoding = CIMG_ENC_AUTO;
        i32 mm_png = pbrt_tex_store_load_mipmap(&store, png_path, opt);
        EXPECT_TRUE(mm_png >= 0);
        i32 ftex = pbrt_tex_add_float_imagemap(&store, uv_map, mm_png, PBRT_TEX_CH_Y, 1.0f, false);
        i32 stex = pbrt_tex_add_spec_imagemap(&store, uv_map, mm_png,
                                              PBRT_RGB_SPEC_ALBEDO, 1.0f, false);
        f32 fv = pbrt_tex_eval_float(&store, ftex, &ctx);
        SampledSpectrum sv = pbrt_tex_eval_spectrum(&store, stex, &ctx, &swl);
        EXPECT_TRUE(fv >= 0.0f && fv <= 1.01f);
        EXPECT_TRUE(!spec_has_nan(sv) && spec_min_comp(sv) >= 0.0f);
    }

    pbrt_tex_store_destroy(&store);
}

static void test_bump_and_normal_map(void) {
    PbrtTextureStore store;
    pbrt_tex_store_init(&store);

    /* Analytical linear height ramp: h(u, v) = 0.5*u + 0.25*v via Bilerp(0, 0.25, 0.5, 0.75) */
    i32 bump_id = pbrt_tex_add_float_bilerp(&store, pbrt_map2d_uv(1, 1, 0, 0),
                                            0.0f, 0.25f, 0.5f, 0.75f);

    SurfaceInteraction si = { 0 };
    si.p = vec3(0.5f, 0.5f, 0.0f);
    si.n = vec3(0.0f, 0.0f, 1.0f);
    si.uv = vec2(0.5f, 0.5f);
    si.dpdu = vec3(1.0f, 0.0f, 0.0f);
    si.dpdv = vec3(0.0f, 1.0f, 0.0f);
    si.shading.n = vec3(0.0f, 0.0f, 1.0f);
    si.shading.dpdu = vec3(1.0f, 0.0f, 0.0f);
    si.shading.dpdv = vec3(0.0f, 1.0f, 0.0f);
    si.dudx = 0.02f;
    si.dvdy = 0.02f;

    pbrt_bump_map(&store, bump_id, &si);
    /* Expected normal: norm((-0.5, -0.25, 1.0)) */
    Vec3f exp_n = v3_norm(vec3(-0.5f, -0.25f, 1.0f));
    EXPECT_NEAR_F32(si.shading.n.x, exp_n.x, 1e-4f);
    EXPECT_NEAR_F32(si.shading.n.y, exp_n.y, 1e-4f);
    EXPECT_NEAR_F32(si.shading.n.z, exp_n.z, 1e-4f);

    /* Flat bump MUST preserve tilted smooth shading normal! */
    i32 flat_id = pbrt_tex_add_float_constant(&store, 0.5f);
    SurfaceInteraction si_smooth = { 0 };
    si_smooth.n = vec3(0.0f, 0.0f, 1.0f);
    si_smooth.shading.n = v3_norm(vec3(0.2f, -0.1f, 1.0f));
    si_smooth.shading.dpdu = vec3(1.0f, 0.0f, 0.0f);
    si_smooth.shading.dpdv = vec3(0.0f, 1.0f, 0.0f);
    Vec3f saved_ns = si_smooth.shading.n;
    pbrt_bump_map(&store, flat_id, &si_smooth);
    EXPECT_NEAR_F32(si_smooth.shading.n.x, saved_ns.x, 1e-5f);
    EXPECT_NEAR_F32(si_smooth.shading.n.y, saved_ns.y, 1e-5f);
    EXPECT_NEAR_F32(si_smooth.shading.n.z, saved_ns.z, 1e-5f);

    /* NormalMap test: uniform tilted tangent normal (0.6, 0.0, 0.8) -> encoded (0.8, 0.5, 0.9) */
    CImage nimg = { 0 };
    nimg.width = 4; nimg.height = 4; nimg.n_channels = 3; nimg.fmt = CIMG_FMT_FLOAT;
    nimg.pixels_f32 = (f32 *)sys_alloc(4 * 4 * 3 * sizeof(f32));
    for (i32 i = 0; i < 16; ++i) {
        nimg.pixels_f32[3 * i + 0] = 0.8f;
        nimg.pixels_f32[3 * i + 1] = 0.5f;
        nimg.pixels_f32[3 * i + 2] = 0.9f;
    }
    PbrtMIPMap nmm;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&nmm, &nimg, pbrt_mipmap_options_default()));

    SurfaceInteraction si_nm = { 0 };
    si_nm.n = vec3(0, 0, 1);
    si_nm.uv = vec2(0.5f, 0.5f);
    si_nm.shading.n = vec3(0, 0, 1);
    si_nm.shading.dpdu = vec3(1, 0, 0);
    si_nm.shading.dpdv = vec3(0, 1, 0);
    pbrt_normal_map(&nmm, &si_nm);
    EXPECT_NEAR_F32(si_nm.shading.n.x, 0.6f, 1e-4f);
    EXPECT_NEAR_F32(si_nm.shading.n.y, 0.0f, 1e-4f);
    EXPECT_NEAR_F32(si_nm.shading.n.z, 0.8f, 1e-4f);
    EXPECT_NEAR_F32(v3_dot(si_nm.shading.n, si_nm.shading.dpdu), 0.0f, 1e-5f);
    EXPECT_NEAR_F32(v3_dot(si_nm.shading.n, si_nm.shading.dpdv), 0.0f, 1e-5f);

    pbrt_mipmap_destroy(&nmm);
    sys_free(nimg.pixels_f32);
    pbrt_tex_store_destroy(&store);
}

/* ============================================================================
 * 4. AnimatedTransform Tests
 * ============================================================================ */

static void test_animated_transform(void) {
    Transform xf0 = xf_translate(vec3(1.0f, 2.0f, 3.0f));
    PbrtAnimatedTransform st = pbrt_anim_xf_make(xf0, 0.0f, xf0, 1.0f);
    EXPECT_TRUE(!st.is_animated);
    Vec3f ps = pbrt_anim_xf_point(&st, vec3(1, 0, 0), 0.5f);
    EXPECT_NEAR_F32(ps.x, 2.0f, 1e-6f);

    /* Animated: translate (0,0,0)->(2,4,6), rotate Z 0->90 deg, scale (1,1,1)->(3,1,1) */
    Transform a0 = xf_identity();
    Transform a1 = xf_compose(xf_translate(vec3(2.0f, 4.0f, 6.0f)),
                              xf_compose(xf_rotate_z(90.0f), xf_scale(3.0f, 1.0f, 1.0f)));
    PbrtAnimatedTransform at = pbrt_anim_xf_make(a0, 0.0f, a1, 1.0f);
    EXPECT_TRUE(at.is_animated);
    EXPECT_TRUE(at.has_rotation);

    /* Endpoints match exact keyframes */
    Vec3f p0 = pbrt_anim_xf_point(&at, vec3(1, 0, 0), 0.0f);
    Vec3f p1 = pbrt_anim_xf_point(&at, vec3(1, 0, 0), 1.0f);
    EXPECT_NEAR_F32(p0.x, 1.0f, 1e-5f);
    EXPECT_NEAR_F32(p1.x, 2.0f, 1e-4f);
    EXPECT_NEAR_F32(p1.y, 7.0f, 1e-4f); /* scale x=3 -> rot90 -> (0,3,0) + (2,4,6) = (2,7,6) */
    EXPECT_NEAR_F32(p1.z, 6.0f, 1e-4f);

    /* Midpoint t=0.5: scale x=2 -> rot45 -> (sqrt2, sqrt2, 0) + (1, 2, 3) */
    Vec3f pm = pbrt_anim_xf_point(&at, vec3(1, 0, 0), 0.5f);
    EXPECT_NEAR_F32(pm.x, 1.0f + PBRT_SQRT2, 1e-3f);
    EXPECT_NEAR_F32(pm.y, 2.0f + PBRT_SQRT2, 1e-3f);
    EXPECT_NEAR_F32(pm.z, 3.0f, 1e-4f);

    Bounds3f mb = pbrt_anim_xf_motion_bounds(&at, bounds3f_make(vec3(0, 0, 0), vec3(1, 1, 1)));
    EXPECT_TRUE(bounds3f_inside(pm, mb));
}

/* ============================================================================
 * 5. All 5 Pixel Filters & FilterSampler Monte Carlo Integral Check
 * ============================================================================ */

static void test_filters_and_sampler(void) {
    PbrtFilter filters[5];
    pbrt_filter_init_box(&filters[0], vec2(0.5f, 0.5f));
    pbrt_filter_init_triangle(&filters[1], vec2(2.0f, 2.0f));
    pbrt_filter_init_gaussian(&filters[2], vec2(1.5f, 1.5f), 0.5f);
    pbrt_filter_init_mitchell(&filters[3], vec2(2.0f, 2.0f), 1.0f / 3.0f, 1.0f / 3.0f);
    pbrt_filter_init_lanczos(&filters[4], vec2(4.0f, 4.0f), 3.0f);

    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[4]), 0x1.056acp+0f, 1e-5f);

    /* Box & Triangle exact values */
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[0], vec2(0.0f, 0.0f)), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[0], vec2(0.6f, 0.0f)), 0.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[0]), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_filter_eval(&filters[1], vec2(0.0f, 0.0f)), 4.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[1]), 16.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_filter_integral(&filters[3]), 1.0f, 1e-6f);

    /* Check symmetry, zero outside radius, and FilterSampler Monte Carlo mean/integral */
    PbrtRNG rng = pbrt_rng_make(1234, 5678);
    constexpr i32 N = 20000;
    for (i32 k = 0; k < 5; ++k) {
        const PbrtFilter *f = &filters[k];
        /* Symmetry & support check */
        EXPECT_NEAR_F32(pbrt_filter_eval(f, vec2(0.3f, 0.2f)),
                        pbrt_filter_eval(f, vec2(-0.3f, -0.2f)), 1e-6f);
        EXPECT_NEAR_F32(pbrt_filter_eval(f, vec2(f->radius.x + 0.1f, 0.0f)), 0.0f, 1e-6f);

        f64 sum_w = 0.0, sum_x = 0.0, sum_y = 0.0;
        for (i32 i = 0; i < N; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtFilterSample fs = pbrt_filter_sample(f, u);
            EXPECT_TRUE(c_fabsf(fs.p.x) <= f->radius.x + 1e-5f);
            EXPECT_TRUE(c_fabsf(fs.p.y) <= f->radius.y + 1e-5f);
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
    EXPECT_EQ_I64(pbrt_spectral_index(359.5f), 0);
    EXPECT_EQ_I64(pbrt_spectral_index(500.49997f), 140);
    EXPECT_EQ_I64(pbrt_spectral_index(500.5f), 141);
    EXPECT_EQ_I64(pbrt_spectral_index(830.5f), -1);
    EXPECT_TRUE(pbrt_cie_xyz_eval(500.5f).y == pbrt_cie_xyz_eval(501).y);
    const PbrtFilmKind kinds[] = { PBRT_FILM_RGB, PBRT_FILM_GBUFFER, PBRT_FILM_SPECTRAL };
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(0.5f, 0.5f));
    for (i32 k = 0; k < 3; ++k) {
        PbrtFilmConfig cfg = pbrt_film_config_default(1, 1);
        cfg.kind = kinds[k];
        PbrtFilm film;
        EXPECT_TRUE(pbrt_film_init(&film, &cfg, &box));
        SampledWavelengths swl = pbrt_film_sample_wavelengths(&film, 0.42f);
        const f32 tiny = 0x1p-28f;
        const Point2i p = pt2i(0, 0);
        const Vec2f center = vec2(0.5f, 0.5f);
        pbrt_film_add_sample(&film, p, spec_splat(1.0f), &swl, nullptr, 1.0f);
        pbrt_film_add_sample(&film, p, spec_splat(1.0f), &swl, nullptr, tiny);
        f64 w = film.rgb_pixels ? u64_to_f64(film.rgb_pixels->weight_sum) :
                film.gbuf_pixels ? film.gbuf_pixels->weight_sum : u64_to_f64(film.spec_pixels->rgb_weight_sum);
        EXPECT_TRUE(w == 1.0 + tiny);
        _Atomic u64 *splat = film.rgb_pixels ? film.rgb_pixels->splat_rgb :
                             film.gbuf_pixels ? film.gbuf_pixels->splat_rgb : film.spec_pixels->splat_rgb;
        pbrt_film_add_splat(&film, center, spec_splat(1.0f), &swl);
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
            SampledSpectrum L = spec_splat(0.7f);
            Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film.sensor, L, &swl);
            pbrt_film_add_sample(&film, p, L, &swl, nullptr, 0.3f);
            EXPECT_TRUE(u64_to_f64(film.rgb_pixels->rgb_sum[0]) == (f64)(rgb.x * 0.3f));
            pbrt_film_reset(&film);  // isolate the cancellation check from the sensor sample
            film.rgb_pixels->rgb_sum[0] = f64_to_u64(-1.0);
            film.rgb_pixels->weight_sum = f64_to_u64(1.0);
            splat[0] = f64_to_u64(1.0 + tiny);
            Vec3f expected = mat3_mul_vec(film.output_rgb_from_sensor_rgb, vec3(tiny, 0, 0));
            Vec3f actual = pbrt_film_get_pixel_rgb(&film, p, 1.0f);
            EXPECT_TRUE(actual.x != 0 && actual.x == expected.x);
        }
        pbrt_film_destroy(&film);
    }
    pbrt_filter_destroy(&box);
}

static void test_film_rgb_splat_sensor_io(void) {
    PbrtFilter gauss;
    pbrt_filter_init_gaussian(&gauss, vec2(1.5f, 1.5f), 0.5f);

    PbrtFilmConfig cfg = pbrt_film_config_default(16, 16);
    cfg.write_fp16 = false;
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &cfg, &gauss));

    /* Constant D65 white spectrum -> sensor RGB -> output sRGB ~ (1, 1, 1) */
    SampledWavelengths swl = pbrt_swl_sample_visible(0.42f);
    PbrtSpectrum d65_spec = pbrt_spec_rgb_illuminant(vec3(1.0f, 1.0f, 1.0f), PBRT_CS_SRGB);
    SampledSpectrum L_white = pbrt_spectrum_eval(&d65_spec, &swl);

    /* Test filter-convolved AddSplat at center of pixel (8, 8) -> p_film = (8.5, 8.5) */
    pbrt_film_add_splat(&film, vec2(8.5f, 8.5f), L_white, &swl);

    Vec3f c_center = pbrt_film_get_pixel_rgb(&film, pt2i(8, 8), 1.0f);
    Vec3f c_adj    = pbrt_film_get_pixel_rgb(&film, pt2i(9, 8), 1.0f);
    Vec3f c_diag   = pbrt_film_get_pixel_rgb(&film, pt2i(9, 9), 1.0f);
    Vec3f c_far    = pbrt_film_get_pixel_rgb(&film, pt2i(11, 8), 1.0f);

    EXPECT_TRUE(c_center.y > c_adj.y && c_adj.y > c_diag.y && c_diag.y > 0.0f);
    EXPECT_NEAR_F32(c_far.y, 0.0f, 1e-6f);

    /* Sum of splat energy across all pixels equals ~ToOutputRGB(L_white) */
    Vec3f ref_rgb = pbrt_film_to_output_rgb(&film, L_white, &swl);
    Vec3f sum_rgb = vec3(0, 0, 0);
    for (i32 y = 0; y < 16; ++y)
        for (i32 x = 0; x < 16; ++x)
            sum_rgb = v3_add(sum_rgb, pbrt_film_get_pixel_rgb(&film, pt2i(x, y), 1.0f));
    EXPECT_NEAR_F32(sum_rgb.x, ref_rgb.x, 0.05f * c_fabsf(ref_rgb.x) + 1e-3f);
    EXPECT_NEAR_F32(sum_rgb.y, ref_rgb.y, 0.05f * c_fabsf(ref_rgb.y) + 1e-3f);
    EXPECT_NEAR_F32(sum_rgb.z, ref_rgb.z, 0.05f * c_fabsf(ref_rgb.z) + 1e-3f);

    /* AddSample across entire film & test EXR + PNG roundtrip */
    pbrt_film_reset(&film);
    for (i32 y = 0; y < 16; ++y) {
        for (i32 x = 0; x < 16; ++x) {
            PbrtSpectrum sp = pbrt_spec_rgb_illuminant(
                vec3((f32)x / 15.0f, (f32)y / 15.0f, 0.5f), PBRT_CS_SRGB);
            for (i32 s = 0; s < 32; ++s) {
                SampledWavelengths w = pbrt_film_sample_wavelengths(&film, ((f32)s + 0.5f) / 32.0f);
                pbrt_film_add_sample(&film, pt2i(x, y), pbrt_spectrum_eval(&sp, &w), &w, nullptr, 1.0f);
            }
        }
    }

    const char *exr_out = "/tmp/test_tex_film_rgb.exr";
    const char *png_out = "/tmp/test_tex_film_rgb.png";
    EXPECT_TRUE(pbrt_film_write_image(&film, exr_out, 1.0f));
    EXPECT_TRUE(pbrt_film_write_image(&film, png_out, 1.0f));

    CImage r_exr = { 0 }, r_png = { 0 };
    EXPECT_TRUE(c_image_read(exr_out, CIMG_ENC_LINEAR, 0.0f, &r_exr));
    EXPECT_EQ_I64(r_exr.width, 16);
    EXPECT_EQ_I64(r_exr.height, 16);
    Vec3f px77 = pbrt_film_get_pixel_rgb(&film, pt2i(7, 7), 1.0f);
    usize off77 = (7 * 16 + 7) * (usize)r_exr.n_channels;
    EXPECT_NEAR_F32(r_exr.pixels_f32[off77 + 0], px77.x, 1e-4f);
    EXPECT_NEAR_F32(r_exr.pixels_f32[off77 + 1], px77.y, 1e-4f);
    EXPECT_NEAR_F32(r_exr.pixels_f32[off77 + 2], px77.z, 1e-4f);
    c_image_free(&r_exr);

    EXPECT_TRUE(c_image_read(png_out, CIMG_ENC_AUTO, 0.0f, &r_png));
    EXPECT_EQ_I64(r_png.width, 16);
    EXPECT_EQ_I64(r_png.height, 16);
    c_image_free(&r_png);

    pbrt_film_destroy(&film);

    /* nikon_d850 camera sensor + white balance check (6500K vs 3200K) */
    PbrtFilmConfig cfg_6500 = pbrt_film_config_default(4, 4);
    cfg_6500.sensor_name = "nikon_d850";
    cfg_6500.whitebalance = 6500.0f;
    PbrtFilmConfig cfg_3200 = cfg_6500;
    cfg_3200.whitebalance = 3200.0f;

    PbrtFilm f65, f32k;
    EXPECT_TRUE(pbrt_film_init(&f65, &cfg_6500, &gauss));
    EXPECT_TRUE(pbrt_film_init(&f32k, &cfg_3200, &gauss));

    for (i32 s = 0; s < 64; ++s) {
        SampledWavelengths w = pbrt_swl_sample_visible(((f32)s + 0.5f) / 64.0f);
        SampledSpectrum L = pbrt_spectrum_eval(&d65_spec, &w);
        pbrt_film_add_sample(&f65, pt2i(0, 0), L, &w, nullptr, 1.0f);
        pbrt_film_add_sample(&f32k, pt2i(0, 0), L, &w, nullptr, 1.0f);
    }
    Vec3f wb65 = pbrt_film_get_pixel_rgb(&f65, pt2i(0, 0), 1.0f);
    Vec3f wb32 = pbrt_film_get_pixel_rgb(&f32k, pt2i(0, 0), 1.0f);
    /* Under 6500K WB, D65 white is balanced (R ~= G ~= B); under 3200K WB, D65 shifts blue (B > R) */
    EXPECT_NEAR_F32(wb65.x / wb65.y, 1.0f, 0.08f);
    EXPECT_NEAR_F32(wb65.z / wb65.y, 1.0f, 0.08f);
    EXPECT_TRUE(wb32.z > wb32.x * 1.4f);

    pbrt_film_destroy(&f65);
    pbrt_film_destroy(&f32k);

    /* GBufferFilm & SpectralFilm multi-channel EXR write/read check */
    // For samples 1 and 3, variance / mean is 1 (not variance / mean^2).
    PbrtVarianceEst ve = { .count = 2, .mean = 2.0f, .s = 2.0f };
    EXPECT_TRUE(pbrt_variance(&ve) == 2.0f && pbrt_relative_variance(&ve) == 1.0f);
    ve.mean = 0.0f;
    EXPECT_TRUE(pbrt_relative_variance(&ve) == 0.0f);
    PbrtFilmConfig gcfg = pbrt_film_config_default(8, 8);
    gcfg.kind = PBRT_FILM_GBUFFER;
    PbrtFilm gfilm;
    EXPECT_TRUE(pbrt_film_init(&gfilm, &gcfg, &gauss));
    SurfaceInteraction si = { 0 };
    si.p = vec3(1, 2, 3); si.n = vec3(0, 0, 1); si.shading.n = vec3(0, 0, 1);
    si.wo = vec3(0, 0, 1); si.uv = vec2(0.5f, 0.5f);
    PbrtVisibleSurface vs = pbrt_visible_surface_from_si(&si, spec_splat(0.5f));
    pbrt_film_add_sample(&gfilm, pt2i(2, 3), L_white, &swl, &vs, 1.0f);
    EXPECT_TRUE(pbrt_film_write_image(&gfilm, "/tmp/test_tex_film_gbuf.exr", 1.0f));
    CImage rg = { 0 };
    EXPECT_TRUE(c_image_read("/tmp/test_tex_film_gbuf.exr", CIMG_ENC_LINEAR, 0.0f, &rg));
    EXPECT_EQ_I64(rg.width, 8);
    EXPECT_EQ_I64(rg.height, 8);
    c_image_free(&rg);
    pbrt_film_destroy(&gfilm);

    PbrtFilmConfig scfg = pbrt_film_config_default(8, 8);
    scfg.kind = PBRT_FILM_SPECTRAL;
    scfg.n_buckets = 8;
    PbrtFilm sfilm;
    EXPECT_TRUE(pbrt_film_init(&sfilm, &scfg, &gauss));
    SampledWavelengths sw_u = pbrt_film_sample_wavelengths(&sfilm, 0.3f);
    EXPECT_NEAR_F32(sw_u.pdf[0], 1.0f / (830.0f - 360.0f), 1e-6f);
    pbrt_film_add_sample(&sfilm, pt2i(1, 1), spec_splat(0.5f), &sw_u, nullptr, 1.0f);
    EXPECT_TRUE(pbrt_film_write_image(&sfilm, "/tmp/test_tex_film_spec.exr", 1.0f));
    CImage rs = { 0 };
    EXPECT_TRUE(c_image_read("/tmp/test_tex_film_spec.exr", CIMG_ENC_LINEAR, 0.0f, &rs));
    EXPECT_EQ_I64(rs.width, 8);
    c_image_free(&rs);
    pbrt_film_destroy(&sfilm);

    // Multiplying after division would round down to bucket 6 instead of 7.
    scfg.n_buckets = 9;
    EXPECT_TRUE(pbrt_film_init(&sfilm, &scfg, &gauss));
    sw_u.lambda = spec_splat(725.5555419921875f);
    pbrt_film_add_sample(&sfilm, pt2i(0, 0), spec_splat(1.0f), &sw_u, nullptr, 1.0f);
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[7]) == 4.0);
    EXPECT_TRUE(u64_to_f64(sfilm.bucket_weights[6]) == 0.0);
    pbrt_film_destroy(&sfilm);
    scfg.n_buckets = 0;
    EXPECT_TRUE(!pbrt_film_init(&sfilm, &scfg, &gauss));

    pbrt_filter_destroy(&gauss);
}

/* ============================================================================
 * 7. Camera Tests (Perspective We/PDF_We/SampleWi, Orthographic, Spherical, Realistic)
 * ============================================================================ */

static void test_cameras_projective_and_spherical(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(0.5f, 0.5f));
    PbrtFilmConfig fcfg = pbrt_film_config_default(640, 480);
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &fcfg, &box));

    Bounds2f sw = pbrt_camera_default_screen_window(film.full_resolution, 0.0f);
    PbrtAnimatedTransform cam_xf = pbrt_anim_xf_static(xf_translate(vec3(1.0f, 2.0f, -5.0f)));
    SampledWavelengths w = pbrt_swl_sample_visible(0.5f);

    /* Perspective pinhole */
    PbrtCamera pcam;
    EXPECT_TRUE(pbrt_camera_init_perspective(&pcam, &cam_xf, &film, 0.0f, 1.0f, -1,
                                             90.0f, sw, 0.0f, 10.0f));

    PbrtCameraSample cs = { vec2(320.0f, 240.0f), vec2(0.5f, 0.5f), 0.5f, 1.0f };
    Ray r;
    EXPECT_NEAR_F32(pbrt_camera_generate_ray(&pcam, cs, &w, &r), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(r.o.x, 1.0f, 1e-5f);
    EXPECT_NEAR_F32(r.o.y, 2.0f, 1e-5f);
    EXPECT_NEAR_F32(r.o.z, -5.0f, 1e-5f);
    EXPECT_NEAR_F32(r.d.x, 0.0f, 1e-5f);
    EXPECT_NEAR_F32(r.d.y, 0.0f, 1e-5f);
    EXPECT_NEAR_F32(r.d.z, 1.0f, 1e-5f);

    /* Ray differential matches offset GenerateRay */
    RayDiff rd;
    EXPECT_NEAR_F32(pbrt_camera_generate_ray_diff(&pcam, cs, &w, &rd), 1.0f, 1e-6f);
    EXPECT_TRUE(rd.has_diffs);
    PbrtCameraSample cs_x = cs; cs_x.p_film.x += 1.0f;
    Ray rx;
    pbrt_camera_generate_ray(&pcam, cs_x, &w, &rx);
    EXPECT_NEAR_F32(rd.rx_d.x, rx.d.x, 1e-5f);
    EXPECT_NEAR_F32(rd.rx_d.y, rx.d.y, 1e-5f);
    EXPECT_NEAR_F32(rd.rx_d.z, rx.d.z, 1e-5f);

    /* Perspective We / PDF_We / SampleWi consistency (pinhole & DOF) */
    for (i32 mode = 0; mode < 2; ++mode) {
        PbrtCamera cam_t;
        f32 lr = (mode == 0) ? 0.0f : 0.08f;
        EXPECT_TRUE(pbrt_camera_init_perspective(&cam_t, &cam_xf, &film, 0.0f, 1.0f, -1,
                                                 60.0f, sw, lr, 6.0f));

        /* Generate off-axis ray and check We / (pdf_pos * pdf_dir) == 1 / cos_theta */
        PbrtCameraSample s_off = { vec2(420.0f, 180.0f), vec2(0.3f, 0.7f), 0.2f, 1.0f };
        Ray r_off;
        EXPECT_TRUE(pbrt_camera_generate_ray(&cam_t, s_off, &w, &r_off) > 0.0f);

        Vec2f p_ras;
        SampledSpectrum We = pbrt_camera_we(&cam_t, r_off, &p_ras);
        f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
        pbrt_camera_pdf_we(&cam_t, r_off, &pdf_pos, &pdf_dir);
        EXPECT_TRUE(We[0] > 0.0f && pdf_pos > 0.0f && pdf_dir > 0.0f);
        EXPECT_NEAR_F32(p_ras.x, 420.0f, 1e-2f);
        EXPECT_NEAR_F32(p_ras.y, 180.0f, 1e-2f);

        Vec3f fwd = vec3(0.0f, 0.0f, 1.0f);
        f32 cos_t = v3_dot(r_off.d, fwd);
        EXPECT_NEAR_F32(We[0] / (pdf_pos * pdf_dir), 1.0f / cos_t, 1e-4f);

        /* SampleWi from point on ray at t=6.0 (focal plane): recovers exact p_raster & We */
        Vec3f p_ref = ray_at(r_off, 6.0f);
        PbrtCameraWiSample wi_s;
        EXPECT_TRUE(pbrt_camera_sample_wi(&cam_t, p_ref, vec3(0, 0, -1), 0.2f,
                                          vec2(0.3f, 0.7f), &wi_s));
        EXPECT_NEAR_F32(wi_s.p_raster.x, 420.0f, 1e-2f);
        EXPECT_NEAR_F32(wi_s.p_raster.y, 180.0f, 1e-2f);
        EXPECT_NEAR_F32(wi_s.Wi[0], We[0], 1e-3f * We[0] + 1e-4f);
        EXPECT_TRUE(wi_s.pdf > 0.0f);

        pbrt_camera_destroy(&cam_t);
    }
    pbrt_camera_destroy(&pcam);

    /* Orthographic camera */
    PbrtCamera ocam;
    PbrtAnimatedTransform id_xf = pbrt_anim_xf_static(xf_identity());
    EXPECT_TRUE(pbrt_camera_init_orthographic(&ocam, &id_xf, &film, 0.0f, 1.0f, -1,
                                              sw, 0.0f, 10.0f));
    Ray r0, r1;
    pbrt_camera_generate_ray(&ocam, (PbrtCameraSample){ vec2(100, 100), vec2(0.5f, 0.5f), 0, 1 }, &w, &r0);
    pbrt_camera_generate_ray(&ocam, (PbrtCameraSample){ vec2(500, 300), vec2(0.5f, 0.5f), 0, 1 }, &w, &r1);
    EXPECT_NEAR_F32(r0.d.z, 1.0f, 1e-6f);
    EXPECT_NEAR_F32(r1.d.z, 1.0f, 1e-6f);
    EXPECT_TRUE(r1.o.x > r0.o.x && r1.o.y < r0.o.y);
    pbrt_camera_destroy(&ocam);

    /* Spherical camera: EquiRectangular & EqualArea */
    PbrtCamera scam_eq, scam_ea;
    EXPECT_TRUE(pbrt_camera_init_spherical(&scam_eq, &id_xf, &film, 0.0f, 1.0f, -1,
                                           PBRT_SPHERICAL_EQUIRECTANGULAR));
    EXPECT_TRUE(pbrt_camera_init_spherical(&scam_ea, &id_xf, &film, 0.0f, 1.0f, -1,
                                           PBRT_SPHERICAL_EQUAL_AREA));
    Ray req, rea;
    RayDiff rdeq, rdea;
    EXPECT_NEAR_F32(pbrt_camera_generate_ray(&scam_eq, cs, &w, &req), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(pbrt_camera_generate_ray(&scam_ea, cs, &w, &rea), 1.0f, 1e-6f);
    EXPECT_NEAR_F32(v3_len(req.d), 1.0f, 1e-5f);
    EXPECT_NEAR_F32(v3_len(rea.d), 1.0f, 1e-5f);
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&scam_eq, cs, &w, &rdeq) > 0.0f && rdeq.has_diffs);
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&scam_ea, cs, &w, &rdea) > 0.0f && rdea.has_diffs);
    pbrt_camera_destroy(&scam_eq);
    pbrt_camera_destroy(&scam_ea);

    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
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
    EXPECT_EQ_I64(mm.levels[2].data_f16[0], f32_to_half(1.0f + 0x1p-10f));
    pbrt_mipmap_destroy(&mm);
}

static void test_realistic_camera(void) {
    PbrtFilter box;
    pbrt_filter_init_box(&box, vec2(0.5f, 0.5f));
    PbrtFilmConfig fcfg = pbrt_film_config_default(320, 240);
    fcfg.diagonal_mm = 35.0f;
    PbrtFilm film;
    EXPECT_TRUE(pbrt_film_init(&film, &fcfg, &box));

    PbrtAnimatedTransform id_xf = pbrt_anim_xf_static(xf_identity());
    SampledWavelengths w = pbrt_swl_sample_visible(0.5f);

    /* 1. Synthetic 2-element biconvex lens (R1=+100mm, t1=10mm, n=1.5; R2=-100mm, t2=100mm, n=1.0)
     * Thin-lens formula: 1/f ~= (1.5 - 1)*(1/0.1 - 1/(-0.1)) = 10 -> f ~= 0.10m (100mm). */
    static const f32 synth_lens[8] = {
         100.0f,  10.0f, 1.5f, 40.0f,
        -100.0f, 100.0f, 1.0f, 40.0f
    };
    PbrtCamera scam;
    EXPECT_TRUE(pbrt_camera_init_realistic_from_params(&scam, &id_xf, &film, 0.0f, 1.0f, -1,
                                                       synth_lens, 8, 5.0f, 0.0f));
    EXPECT_NEAR_F32(scam.focal_length_approx, 0.1017f, 0.01f);

    PbrtCameraSample cs = { vec2(160.0f, 120.0f), vec2(0.5f, 0.5f), 0.5f, 1.0f };
    Ray r;
    f32 wt = pbrt_camera_generate_ray(&scam, cs, &w, &r);
    EXPECT_TRUE(wt > 0.0f);
    EXPECT_NEAR_F32(v3_len(r.d), 1.0f, 1e-5f);
    EXPECT_TRUE(r.d.z > 0.99f); /* center ray points nearly straight along +Z */

    RayDiff rd;
    EXPECT_TRUE(pbrt_camera_generate_ray_diff(&scam, cs, &w, &rd) > 0.0f && rd.has_diffs);
    pbrt_camera_destroy(&scam);

    /* 2. Real lens .dat from pbrt-v4-scenes: dgauss.50mm.dat */
    const char *dgauss_path = BENCH_SCENES_DIR "/lenses/dgauss.50mm.dat";
    if (sys_file_exists(dgauss_path)) {
        PbrtCamera dcam;
        EXPECT_TRUE(pbrt_camera_init_realistic_from_file(&dcam, &id_xf, &film, 0.0f, 1.0f, -1,
                                                         dgauss_path, 5.0f, 20.0f));
        EXPECT_EQ_I64(dcam.n_elements, 11);
        /* Double-Gauss 50mm effective focal length ~ 0.050m */
        EXPECT_NEAR_F32(dcam.focal_length_approx, 0.050f, 0.005f);

        i32 passed_rays = 0;
        PbrtRNG rng = pbrt_rng_make(99, 101);
        for (i32 i = 0; i < 64; ++i) {
            PbrtCameraSample s = {
                vec2(160.0f, 120.0f),
                vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)),
                0.5f, 1.0f
            };
            Ray dr;
            f32 dwt = pbrt_camera_generate_ray(&dcam, s, &w, &dr);
            if (dwt > 0.0f) {
                ++passed_rays;
                EXPECT_NEAR_F32(v3_len(dr.d), 1.0f, 1e-5f);
                EXPECT_TRUE(dr.d.z > 0.8f);
            }
        }
        EXPECT_TRUE(passed_rays >= 32);

        RayDiff drd;
        EXPECT_TRUE(pbrt_camera_generate_ray_diff(&dcam, cs, &w, &drd) > 0.0f && drd.has_diffs);
        pbrt_camera_destroy(&dcam);
    }

    pbrt_film_destroy(&film);
    pbrt_filter_destroy(&box);
}

int c_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    c_printf("=== C23 Textures, MIPMap, Film & Cameras Test Suite ===\n");

    TEST_RUN(spectrum_descriptor);
    TEST_RUN(mipmap_filters_and_wrap);
    TEST_RUN(ewa_fp32_reference);
    TEST_RUN(mipmap_unquantized_reductions);
    TEST_RUN(mipmap_level0_normal_unblurred);
    TEST_RUN(procedural_and_real_textures);
    TEST_RUN(bump_and_normal_map);
    TEST_RUN(animated_transform);
    TEST_RUN(filters_and_sampler);
    TEST_RUN(film_double_accumulators);
    TEST_RUN(film_rgb_splat_sensor_io);
    TEST_RUN(cameras_projective_and_spherical);
    TEST_RUN(realistic_camera);

    c_printf("Results: %d passed, %d failed\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
