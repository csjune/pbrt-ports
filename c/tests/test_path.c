/*
 * tests/test_path.c — P5-A Path, VolPath, SimplePath, SimpleVolPath, AO & RandomWalk Tests
 *
 * Tests:
 *   1. Synthetic Cornell box cross-integrator parity:
 *      Path == VolPath == SimplePath == RandomWalk mean RGB within < 1.5%,
 *      SimpleVolPath & AO finite/accurate (cos_sample=true vs false),
 *      GBufferFilm VisibleSurface population, 0 NaNs/Infs.
 *   2. #557 multi-infinite-light (2 ImageInfiniteLights with non-zero compensated PDF)
 *      + participating medium test: verifies VolPath light transport linearity
 *      (L1 + L2 == L1_only + L2_only within < 1.5%) and writes scene/EXR for external v4o check.
 *   3. #535 zero-sigma homogeneous, sparse UniformGrid + emissive medium (VolPath == SimpleVolPath),
 *      and optional real NanoVDB sparse volume (explosion / bunny-cloud) -> 0 NaNs/Infs.
 *   4. Subsurface Skin1 sphere test: BSSRDF in VolPath only, warm reddish scatter (R > G > B > 0).
 *   5. Real production scene smoke render: barcelona-pavilion/pavilion-day.pbrt & bmw-m6/bmw-m6.pbrt
 *      (128x128 crop, spp=4) with 0 NaNs/Infs and EXR output for imgtool diff vs v4o/ll.
 */
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

/* ============================================================================
 * Film Evaluation & Diagnostics Helpers
 * ============================================================================ */

typedef struct FilmSummary {
    Vec3f mean_rgb;
    Vec3f max_rgb;
    i64   nan_count;
    i64   inf_count;
    i64   neg_count;
    i64   n_pixels;
} FilmSummary;

static FilmSummary summarize_film(const PbrtFilm *film, f32 splat_scale) {
    FilmSummary s = {};
    Bounds2i pb = film->pixel_bounds;
    f64 sum_r = 0.0, sum_g = 0.0, sum_b = 0.0;
    f32 max_r = 0.0f, max_g = 0.0f, max_b = 0.0f;

    for (i32 y = pb.pmin.y; y < pb.pmax.y; ++y) {
        for (i32 x = pb.pmin.x; x < pb.pmax.x; ++x) {
            Vec3f rgb = pbrt_film_get_pixel_rgb(film, pt2i(x, y), splat_scale);
            ++s.n_pixels;
            bool has_nan = c_isnanf(rgb.x) || c_isnanf(rgb.y) || c_isnanf(rgb.z);
            bool has_inf = c_isinff(rgb.x) || c_isinff(rgb.y) || c_isinff(rgb.z);
            if (has_nan) { ++s.nan_count; continue; }
            if (has_inf) { ++s.inf_count; continue; }
            if (rgb.x < -1e-4f || rgb.y < -1e-4f || rgb.z < -1e-4f) ++s.neg_count;
            sum_r += (f64)rgb.x;
            sum_g += (f64)rgb.y;
            sum_b += (f64)rgb.z;
            if (rgb.x > max_r) max_r = rgb.x;
            if (rgb.y > max_g) max_g = rgb.y;
            if (rgb.z > max_b) max_b = rgb.z;
        }
    }
    if (s.n_pixels > 0) {
        f64 inv = 1.0 / (f64)s.n_pixels;
        s.mean_rgb = vec3((f32)(sum_r * inv), (f32)(sum_g * inv), (f32)(sum_b * inv));
    }
    s.max_rgb = vec3(max_r, max_g, max_b);
    return s;
}

static f32 rel_diff_rgb(Vec3f a, Vec3f b) {
    f32 mr = c_fabsf(a.x - b.x) / f32_max(1e-5f, 0.5f * (c_fabsf(a.x) + c_fabsf(b.x)));
    f32 mg = c_fabsf(a.y - b.y) / f32_max(1e-5f, 0.5f * (c_fabsf(a.y) + c_fabsf(b.y)));
    f32 mb = c_fabsf(a.z - b.z) / f32_max(1e-5f, 0.5f * (c_fabsf(a.z) + c_fabsf(b.z)));
    return f32_max(mr, f32_max(mg, mb));
}

/* VolPath consumes a roulette sample even after the first bounce and uses
 * balance MIS in vacuum. Declaring an unreferenced medium cannot change it. */
static void test_volpath_vacuum_stream(void) {
    static const char room[] =
        "Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 24 \"integer yresolution\" 16\n"
        "LookAt 0 1.6 -5  0 0.95 0.5  0 1 0\n"
        "Camera \"perspective\" \"float fov\" 36\n"
        "Sampler \"sobol\" \"integer pixelsamples\" 8\n"
        "Integrator \"volpath\" \"integer maxdepth\" 4\n"
        "WorldBegin\n"
        "AttributeBegin\n"
        "  AreaLightSource \"diffuse\" \"rgb L\" [12 10 8] \"bool twosided\" true\n"
        "  Shape \"trianglemesh\" \"point3 P\" [-2 4 -1  1 4 -1  1 4 1  -2 4 1] \"integer indices\" [0 1 2  0 2 3]\n"
        "AttributeEnd\n"
        "Material \"diffuse\" \"rgb reflectance\" [0.6 0.65 0.7]\n"
        "Shape \"trianglemesh\" \"point3 P\" [-7 0 -4  7 0 -4  7 0 4  -7 0 4  -7 6 4  7 6 4]\n"
        "  \"integer indices\" [0 2 1  0 3 2  3 4 5  3 5 2]\n";
    static const char unused[] = "MakeNamedMedium \"unused\" \"string type\" \"homogeneous\"\n";
    char src[sizeof(room) - 1 + sizeof(unused)];
    memcpy(src, room, sizeof(room));
    Vec3f vacuum[16][24];
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    for (i32 pass = 0; pass < 2; ++pass) {
        if (pass) memcpy(src + sizeof(room) - 1, unused, sizeof(unused));
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "vacuum.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (!ok) return;
        EXPECT_EQ_I64(scene.media.count, pass);
        PbrtRenderStats st = {};
        pbrt_integrate_volpath(&scene, &opts, &st);
        i32 changed = 0;
        f64 left = 0, right = 0;
        for (i32 y = 0; y < 16; ++y) {
            for (i32 x = 0; x < 24; ++x) {
                Vec3f p = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), st.splat_scale);
                if (!pass) vacuum[y][x] = p;
                else if (memcmp(&vacuum[y][x], &p, sizeof(p)) != 0) ++changed;
                if (y >= 5 && y < 11) {
                    if (x >= 1 && x < 4) left += p.y;
                    if (x >= 12 && x < 15) right += p.y;
                }
            }
        }
        EXPECT_EQ_I64(changed, 0);
        /* v4 CPU VolPath, Sobol, seed 0. Also catches routing BOTH to Path. */
        EXPECT_NEAR_F64(left / 18, 0.2191422002, 0.0001);
        EXPECT_NEAR_F64(right / 18, 0.3205311274, 0.0001);
        pbrt_scene_destroy(&scene);
    }
}

/* ============================================================================
 * Test 1: Synthetic Cornell Box — Cross-Integrator Parity + GBuffer VisibleSurface
 * ============================================================================ */

static const char CORNELL_BOX_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 5\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 256\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32 \"string filename\" \"cornell.exr\"\n"
    "LookAt 0 0 -3.2   0 0 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 42\n"
    "WorldBegin\n"
    "  # Floor (y = -1)\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ]\n"
    "      \"point3 P\" [ -1 -1 -1   1 -1 -1   1 -1 1   -1 -1 1 ]\n"
    "  AttributeEnd\n"
    "  # Ceiling (y = 1)\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 2 1 0 3 2 ]\n"
    "      \"point3 P\" [ -1 1 -1   1 1 -1   1 1 1   -1 1 1 ]\n"
    "  AttributeEnd\n"
    "  # Back wall (z = 1)\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ]\n"
    "      \"point3 P\" [ -1 -1 1   1 -1 1   1 1 1   -1 1 1 ]\n"
    "  AttributeEnd\n"
    "  # Left wall (x = -1, red)\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.65 0.08 0.06 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ]\n"
    "      \"point3 P\" [ -1 -1 -1   -1 -1 1   -1 1 1   -1 1 -1 ]\n"
    "  AttributeEnd\n"
    "  # Right wall (x = 1, green)\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.12 0.55 0.14 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 2 1 0 3 2 ]\n"
    "      \"point3 P\" [ 1 -1 -1   1 -1 1   1 1 1   1 1 -1 ]\n"
    "  AttributeEnd\n"
    "  # Front wall behind camera (z = -4) so interior is well-enclosed\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.4 0.4 0.4 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 2 1 0 3 2 ]\n"
    "      \"point3 P\" [ -2 -2 -4   2 -2 -4   2 2 -4   -2 2 -4 ]\n"
    "  AttributeEnd\n"
    "  # Diffuse white sphere in center\n"
    "  AttributeBegin\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.75 0.75 0.75 ]\n"
    "    Translate 0 -0.45 0.15\n"
    "    Shape \"sphere\" \"float radius\" 0.42\n"
    "  AttributeEnd\n"
    "  # Generous overhead ceiling area light (y = 0.99, downward -Y normal)\n"
    "  AttributeBegin\n"
    "    AreaLightSource \"diffuse\" \"rgb L\" [ 4.5 4.2 3.8 ]\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0.0 0.0 0.0 ]\n"
    "    Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ]\n"
    "      \"point3 P\" [ -0.55 0.99 -0.55   0.55 0.99 -0.55   0.55 0.99 0.55   -0.55 0.99 0.55 ]\n"
    "  AttributeEnd\n";

static void test_cornell_cross_integrator_parity(void) {
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;

    bool ok = pbrt_scene_build_string(CORNELL_BOX_PBRT, strlen(CORNELL_BOX_PBRT),
                                      "cornell.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    cornell build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    PbrtRenderStats st_vp = {}, st_pt = {}, st_sp = {}, st_rw = {}, st_svp = {}, st_ao1 = {}, st_ao2 = {};

    /* 1. VolPath */
    pbrt_film_reset(&scene.film);
    pbrt_integrate_volpath(&scene, &opts, &st_vp);
    FilmSummary s_vp = summarize_film(&scene.film, st_vp.splat_scale);

    /* 2. Path */
    pbrt_film_reset(&scene.film);
    pbrt_integrate_path(&scene, &opts, &st_pt);
    FilmSummary s_pt = summarize_film(&scene.film, st_pt.splat_scale);

    /* 3. SimplePath */
    pbrt_film_reset(&scene.film);
    pbrt_integrate_simple_path(&scene, &opts, &st_sp);
    FilmSummary s_sp = summarize_film(&scene.film, st_sp.splat_scale);

    /* 4. RandomWalk (higher spp for low MC variance without NEE) */
    PbrtSceneOptions opts_rw = opts;
    opts_rw.spp_override = 1024;
    pbrt_film_reset(&scene.film);
    pbrt_integrate_random_walk(&scene, &opts_rw, &st_rw);
    FilmSummary s_rw = summarize_film(&scene.film, st_rw.splat_scale);

    /* 5. SimpleVolPath (sees direct ceiling emission, 0 NaNs/Infs) */
    PbrtSceneOptions opts_fast = opts;
    opts_fast.spp_override = 32;
    pbrt_film_reset(&scene.film);
    pbrt_integrate_simple_volpath(&scene, &opts_fast, &st_svp);
    FilmSummary s_svp = summarize_film(&scene.film, st_svp.splat_scale);

    /* 6. AO (cos_sample=true vs cos_sample=false) */
    scene.integrator.cos_sample = true;
    scene.integrator.max_distance = 0.8f;
    pbrt_film_reset(&scene.film);
    pbrt_integrate_ao(&scene, &opts, &st_ao1);
    FilmSummary s_ao1 = summarize_film(&scene.film, st_ao1.splat_scale);

    scene.integrator.cos_sample = false;
    pbrt_film_reset(&scene.film);
    pbrt_integrate_ao(&scene, &opts, &st_ao2);
    FilmSummary s_ao2 = summarize_film(&scene.film, st_ao2.splat_scale);

    f32 d_pt_vp = rel_diff_rgb(s_pt.mean_rgb, s_vp.mean_rgb);
    f32 d_sp_vp = rel_diff_rgb(s_sp.mean_rgb, s_vp.mean_rgb);
    f32 d_rw_vp = rel_diff_rgb(s_rw.mean_rgb, s_vp.mean_rgb);
    f32 d_ao    = rel_diff_rgb(s_ao1.mean_rgb, s_ao2.mean_rgb);

    c_printf("    Cornell VolPath    mean=(%.4f, %.4f, %.4f) rays=%lld (%.3fs)\n",
             (f64)s_vp.mean_rgb.x, (f64)s_vp.mean_rgb.y, (f64)s_vp.mean_rgb.z,
             (long long)st_vp.total_rays, st_vp.render_time_sec);
    c_printf("    Cornell Path       mean=(%.4f, %.4f, %.4f) diff_vs_vp=%.3f%% (%.3fs)\n",
             (f64)s_pt.mean_rgb.x, (f64)s_pt.mean_rgb.y, (f64)s_pt.mean_rgb.z,
             (f64)(d_pt_vp * 100.0f), st_pt.render_time_sec);
    c_printf("    Cornell SimplePath mean=(%.4f, %.4f, %.4f) diff_vs_vp=%.3f%% (%.3fs)\n",
             (f64)s_sp.mean_rgb.x, (f64)s_sp.mean_rgb.y, (f64)s_sp.mean_rgb.z,
             (f64)(d_sp_vp * 100.0f), st_sp.render_time_sec);
    c_printf("    Cornell RandomWalk mean=(%.4f, %.4f, %.4f) diff_vs_vp=%.3f%% (%.3fs)\n",
             (f64)s_rw.mean_rgb.x, (f64)s_rw.mean_rgb.y, (f64)s_rw.mean_rgb.z,
             (f64)(d_rw_vp * 100.0f), st_rw.render_time_sec);
    c_printf("    Cornell SimpleVP   mean=(%.4f, %.4f, %.4f) max=(%.3f, %.3f, %.3f)\n",
             (f64)s_svp.mean_rgb.x, (f64)s_svp.mean_rgb.y, (f64)s_svp.mean_rgb.z,
             (f64)s_svp.max_rgb.x, (f64)s_svp.max_rgb.y, (f64)s_svp.max_rgb.z);
    c_printf("    Cornell AO cos/uni mean1=(%.4f, %.4f, %.4f) mean2=(%.4f, %.4f, %.4f) diff=%.3f%%\n",
             (f64)s_ao1.mean_rgb.x, (f64)s_ao1.mean_rgb.y, (f64)s_ao1.mean_rgb.z,
             (f64)s_ao2.mean_rgb.x, (f64)s_ao2.mean_rgb.y, (f64)s_ao2.mean_rgb.z,
             (f64)(d_ao * 100.0f));

    EXPECT_EQ_I64(s_vp.nan_count + s_vp.inf_count, 0);
    EXPECT_EQ_I64(s_pt.nan_count + s_pt.inf_count, 0);
    EXPECT_EQ_I64(s_sp.nan_count + s_sp.inf_count, 0);
    EXPECT_EQ_I64(s_rw.nan_count + s_rw.inf_count, 0);
    EXPECT_EQ_I64(s_svp.nan_count + s_svp.inf_count, 0);
    EXPECT_EQ_I64(s_ao1.nan_count + s_ao1.inf_count, 0);
    EXPECT_EQ_I64(s_ao2.nan_count + s_ao2.inf_count, 0);

    EXPECT_TRUE(s_vp.mean_rgb.x > 0.2f && s_vp.mean_rgb.y > 0.2f && s_vp.mean_rgb.z > 0.2f);
    EXPECT_TRUE(d_pt_vp < 0.015f);
    EXPECT_TRUE(d_sp_vp < 0.015f);
    EXPECT_TRUE(d_rw_vp < 0.015f);
    EXPECT_TRUE(s_svp.max_rgb.x > 1.0f);
    EXPECT_TRUE(s_ao1.mean_rgb.x > 0.1f && s_ao1.mean_rgb.x < 1.0f);
    EXPECT_TRUE(d_ao < 0.015f);
    EXPECT_TRUE(st_vp.total_rays > 0 && st_vp.samples_completed == 32 * 32 * 256);

    pbrt_scene_destroy(&scene);

    /* GBufferFilm VisibleSurface verification */
    static const char GBUF_PBRT[] =
        "Integrator \"volpath\" \"integer maxdepth\" 3\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" 8\n"
        "Film \"gbuffer\" \"integer xresolution\" 16 \"integer yresolution\" 16 \"string filename\" \"gbuf.exr\"\n"
        "LookAt 0 0 -3.2   0 0 0   0 1 0\n"
        "Camera \"perspective\" \"float fov\" 42\n"
        "WorldBegin\n"
        "  LightSource \"infinite\" \"rgb L\" [ 1 1 1 ]\n"
        "  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.2 0.1 ]\n"
        "  Shape \"sphere\" \"float radius\" 1.0\n";

    PbrtScene gscene = {};
    ok = pbrt_scene_build_string(GBUF_PBRT, strlen(GBUF_PBRT), "gbuf.pbrt", &opts, &gscene, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        PbrtRenderStats gst = {};
        pbrt_integrate_volpath(&gscene, &opts, &gst);
        EXPECT_TRUE(gscene.film.kind == PBRT_FILM_GBUFFER);
        const PbrtGBufferPixel *center = &gscene.film.gbuf_pixels[8 * 16 + 8];
        EXPECT_TRUE(center->gbuffer_weight_sum > 0.0);
        f64 inv_w = 1.0 / center->gbuffer_weight_sum;
        f64 alb_r = center->albedo_sum[0] * inv_w;
        f64 alb_g = center->albedo_sum[1] * inv_w;
        f64 alb_b = center->albedo_sum[2] * inv_w;
        c_printf("    GBuffer center albedo=(%.3f, %.3f, %.3f) w=%.2f\n",
                 alb_r, alb_g, alb_b, center->gbuffer_weight_sum);
        EXPECT_TRUE(alb_r > 0.65 && alb_r < 0.95);
        EXPECT_TRUE(alb_g > 0.10 && alb_g < 0.30);
        EXPECT_TRUE(alb_b > 0.03 && alb_b < 0.20);
        pbrt_scene_destroy(&gscene);
    }
}

/* ============================================================================
 * Test 2: #557 Multi-Infinite-Light + Participating Medium Linearity Test
 * ============================================================================ */

static bool write_test_env_exr(const char *path, Vec3f bg_rgb, Vec3f spot_rgb,
                               i32 spot_x0, i32 spot_x1, i32 spot_y0, i32 spot_y1) {
    constexpr i32 W = 32, H = 32;
    f32 *pix = (f32 *)sys_alloc((usize)W * (usize)H * 3u * sizeof(f32));
    if (!pix) return false;
    for (i32 y = 0; y < H; ++y) {
        for (i32 x = 0; x < W; ++x) {
            bool in_spot = (x >= spot_x0 && x < spot_x1 && y >= spot_y0 && y < spot_y1);
            Vec3f c = in_spot ? spot_rgb : bg_rgb;
            usize idx = ((usize)y * (usize)W + (usize)x) * 3u;
            pix[idx + 0] = c.x;
            pix[idx + 1] = c.y;
            pix[idx + 2] = c.z;
        }
    }
    CImage img = {
        .width = W,
        .height = H,
        .n_channels = 3,
        .fmt = CIMG_FMT_FLOAT,
        .colorspace = CIMG_CS_SRGB,
        .pixels_f32 = pix,
    };
    bool ok = c_exr_write(path, &img, false);
    sys_free(pix);
    return ok;
}

static bool render_557_variant(bool use_l1, bool use_l2, Vec3f *out_mean,
                               const char *opt_write_scene, const char *opt_write_exr) {
    char buf[4096];
    usize len = c_snprintf(
        buf, sizeof(buf),
        "Integrator \"volpath\" \"integer maxdepth\" 5\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
        "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
        "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32 \"string filename\" \"test557.exr\"\n"
        "LookAt 0 0 -4.5   0 0 0   0 1 0\n"
        "Camera \"perspective\" \"float fov\" 40\n"
        "WorldBegin\n"
        "  MakeNamedMedium \"fog\" \"string type\" \"homogeneous\"\n"
        "    \"rgb sigma_a\" [ 0.08 0.14 0.22 ]\n"
        "    \"rgb sigma_s\" [ 0.55 0.45 0.35 ]\n"
        "    \"float g\" 0.35\n"
        "%s"
        "%s"
        "  # Enclosing participating medium sphere with interface boundary\n"
        "  AttributeBegin\n"
        "    Material \"interface\"\n"
        "    MediumInterface \"fog\" \"\"\n"
        "    Shape \"sphere\" \"float radius\" 1.5\n"
        "  AttributeEnd\n"
        "  # Inner diffuse sphere inside the fog so both surface & volume bounces hit infinite lights\n"
        "  AttributeBegin\n"
        "    Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n"
        "    MediumInterface \"fog\" \"fog\"\n"
        "    Shape \"sphere\" \"float radius\" 0.55\n"
        "  AttributeEnd\n",
        use_l1 ? "  LightSource \"infinite\" \"string filename\" \"build/test_tmp/pbrt_test_557_env1.exr\" \"float scale\" 1.5\n" : "",
        use_l2 ? "  LightSource \"infinite\" \"string filename\" \"build/test_tmp/pbrt_test_557_env2.exr\" \"float scale\" 1.5\n" : "");

    if (opt_write_scene)
        (void)sys_write_entire_file(opt_write_scene, buf, len);

    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    if (!pbrt_scene_build_string(buf, len, "build/test_tmp/pbrt_test_557.pbrt", &opts, &scene, &err)) {
        c_eprintf("    #557 build error: %s\n", err.message);
        return false;
    }

    PbrtRenderStats st = {};
    pbrt_integrate_volpath(&scene, &opts, &st);
    FilmSummary s = summarize_film(&scene.film, st.splat_scale);
    EXPECT_EQ_I64(s.nan_count + s.inf_count, 0);
    if (opt_write_exr)
        (void)pbrt_film_write_image(&scene.film, opt_write_exr, st.splat_scale);
    *out_mean = s.mean_rgb;
    pbrt_scene_destroy(&scene);
    return true;
}

static void test_557_multi_infinite_medium(void) {
    /* Non-uniform env maps so compensated_distrib has strong non-zero PDF_Li on BOTH infinite lights! */
    bool w1 = write_test_env_exr("build/test_tmp/pbrt_test_557_env1.exr",
                                 vec3(0.05f, 0.02f, 0.02f), vec3(14.0f, 2.0f, 0.5f),
                                 4, 14, 4, 14);
    bool w2 = write_test_env_exr("build/test_tmp/pbrt_test_557_env2.exr",
                                 vec3(0.02f, 0.03f, 0.06f), vec3(0.6f, 3.0f, 15.0f),
                                 18, 28, 18, 28);
    EXPECT_TRUE(w1 && w2);
    if (!w1 || !w2) return;

    Vec3f m1 = {}, m2 = {}, m12 = {};
    EXPECT_TRUE(render_557_variant(true, false, &m1, nullptr, nullptr));
    EXPECT_TRUE(render_557_variant(false, true, &m2, nullptr, nullptr));
    EXPECT_TRUE(render_557_variant(true, true, &m12,
                                   "build/test_tmp/pbrt_test_557_scene.pbrt",
                                   "build/test_tmp/pbrt_test_557_c.exr"));

    Vec3f sum12 = v3_add(m1, m2);
    f32 lin_diff = rel_diff_rgb(m12, sum12);

    c_printf("    #557 L1_only=(%.4f, %.4f, %.4f) L2_only=(%.4f, %.4f, %.4f)\n",
             (f64)m1.x, (f64)m1.y, (f64)m1.z, (f64)m2.x, (f64)m2.y, (f64)m2.z);
    c_printf("    #557 L1+L2  =(%.4f, %.4f, %.4f) sum=(%.4f, %.4f, %.4f) rel_diff=%.3f%%\n",
             (f64)m12.x, (f64)m12.y, (f64)m12.z,
             (f64)sum12.x, (f64)sum12.y, (f64)sum12.z, (f64)(lin_diff * 100.0f));

    /* If #557 bug (mutating r_l in infinite light loop) were present, linearity would fail by >20%! */
    EXPECT_TRUE(m12.x > 0.2f && m12.z > 0.2f);
    EXPECT_TRUE(lin_diff < 0.015f);
}

/* ============================================================================
 * Test 3: #535 Zero-Sigma / Sparse Grid / Emissive Medium & NanoVDB 0-NaN Test
 * ============================================================================ */

static void test_535_zero_sigma_and_sparse_media(void) {
    /* 3a: Zero-sigma homogeneous medium must equal vacuum with 0 NaNs */
    static const char ZERO_SIGMA_PBRT[] =
        "Integrator \"volpath\" \"integer maxdepth\" 4\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" 16\n"
        "Film \"rgb\" \"integer xresolution\" 24 \"integer yresolution\" 24 \"string filename\" \"zero_sig.exr\"\n"
        "LookAt 0 0 -4   0 0 0   0 1 0\n"
        "Camera \"perspective\" \"float fov\" 45\n"
        "WorldBegin\n"
        "  LightSource \"infinite\" \"rgb L\" [ 1.0 0.8 0.6 ]\n"
        "  MakeNamedMedium \"vac\" \"string type\" \"homogeneous\"\n"
        "    \"rgb sigma_a\" [ 0 0 0 ] \"rgb sigma_s\" [ 0 0 0 ]\n"
        "  AttributeBegin\n"
        "    Material \"interface\"\n"
        "    MediumInterface \"vac\" \"\"\n"
        "    Shape \"sphere\" \"float radius\" 1.8\n"
        "  AttributeEnd\n"
        "  AttributeBegin\n"
        "    Material \"diffuse\" \"rgb reflectance\" [ 0.6 0.6 0.6 ]\n"
        "    Shape \"sphere\" \"float radius\" 0.7\n"
        "  AttributeEnd\n";

    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene sc = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(ZERO_SIGMA_PBRT, strlen(ZERO_SIGMA_PBRT),
                                      "zero_sig.pbrt", &opts, &sc, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        PbrtRenderStats st = {};
        pbrt_integrate_volpath(&sc, &opts, &st);
        FilmSummary s = summarize_film(&sc.film, st.splat_scale);
        c_printf("    #535 zero-sigma mean=(%.4f, %.4f, %.4f) nans=%lld infs=%lld\n",
                 (f64)s.mean_rgb.x, (f64)s.mean_rgb.y, (f64)s.mean_rgb.z,
                 (long long)s.nan_count, (long long)s.inf_count);
        EXPECT_EQ_I64(s.nan_count + s.inf_count, 0);
        EXPECT_TRUE(s.mean_rgb.x > 0.3f && s.mean_rgb.y > 0.2f);
        pbrt_scene_destroy(&sc);
    }

    /* 3b: Sparse 4x4x4 UniformGridMedium with mostly-zero voxels + emissive core:
     * compare VolPath vs SimpleVolPath (pure medium + infinite light, no opaque surfaces)! */
    static const char SPARSE_GRID_PBRT[] =
        "Integrator \"volpath\" \"integer maxdepth\" 5\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
        "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
        "Film \"rgb\" \"integer xresolution\" 24 \"integer yresolution\" 24 \"string filename\" \"sparse.exr\"\n"
        "LookAt 0 0 -3.5   0 0 0   0 1 0\n"
        "Camera \"perspective\" \"float fov\" 45\n"
        "WorldBegin\n"
        "  LightSource \"infinite\" \"rgb L\" [ 0.5 0.6 0.8 ]\n"
        "  MakeNamedMedium \"sparse_emissive\" \"string type\" \"uniformgrid\"\n"
        "    \"integer nx\" 4 \"integer ny\" 4 \"integer nz\" 4\n"
        "    \"point3 p0\" [ -1 -1 -1 ] \"point3 p1\" [ 1 1 1 ]\n"
        "    \"rgb sigma_a\" [ 0.6 0.3 0.1 ]\n"
        "    \"rgb sigma_s\" [ 0.8 0.9 1.0 ]\n"
        "    \"rgb Le\" [ 4.0 1.8 0.4 ]\n"
        "    \"float lescale\" 1.0\n"
        "    \"float g\" 0.2\n"
        "    \"float density\" [\n"
        "      0 0 0 0  0 0 0 0  0 0 0 0  0 0 0 0\n"
        "      0 0 0 0  0 1.5 1.2 0  0 0.8 0 0  0 0 0 0\n"
        "      0 0 0 0  0 0.9 2.0 0  0 1.1 0.6 0  0 0 0 0\n"
        "      0 0 0 0  0 0 0 0  0 0 0 0  0 0 0 0\n"
        "    ]\n"
        "  AttributeBegin\n"
        "    Material \"interface\"\n"
        "    MediumInterface \"sparse_emissive\" \"\"\n"
        "    Shape \"trianglemesh\"\n"
        "      \"point3 P\" [ -1 -1 -1  1 -1 -1  1 1 -1  -1 1 -1  -1 -1 1  1 -1 1  1 1 1  -1 1 1 ]\n"
        "      \"integer indices\" [\n"
        "        0 2 1  0 3 2   4 5 6  4 6 7\n"
        "        0 1 5  0 5 4   2 3 7  2 7 6\n"
        "        0 4 7  0 7 3   1 2 6  1 6 5\n"
        "      ]\n"
        "  AttributeEnd\n";

    ok = pbrt_scene_build_string(SPARSE_GRID_PBRT, strlen(SPARSE_GRID_PBRT),
                                 "sparse.pbrt", &opts, &sc, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        PbrtRenderStats st_vp = {}, st_svp = {};
        pbrt_film_reset(&sc.film);
        pbrt_integrate_volpath(&sc, &opts, &st_vp);
        FilmSummary s_vp = summarize_film(&sc.film, st_vp.splat_scale);

        PbrtSceneOptions opts_svp = opts;
        opts_svp.spp_override = 256;
        pbrt_film_reset(&sc.film);
        pbrt_integrate_simple_volpath(&sc, &opts_svp, &st_svp);
        FilmSummary s_svp = summarize_film(&sc.film, st_svp.splat_scale);

        f32 d_vs = rel_diff_rgb(s_vp.mean_rgb, s_svp.mean_rgb);
        c_printf("    #535 sparse+emissive VolPath=(%.4f, %.4f, %.4f) SimpleVP=(%.4f, %.4f, %.4f) diff=%.2f%%\n",
                 (f64)s_vp.mean_rgb.x, (f64)s_vp.mean_rgb.y, (f64)s_vp.mean_rgb.z,
                 (f64)s_svp.mean_rgb.x, (f64)s_svp.mean_rgb.y, (f64)s_svp.mean_rgb.z,
                 (f64)(d_vs * 100.0f));
        EXPECT_EQ_I64(s_vp.nan_count + s_vp.inf_count, 0);
        EXPECT_EQ_I64(s_svp.nan_count + s_svp.inf_count, 0);
        EXPECT_TRUE(s_vp.mean_rgb.x > 0.5f && s_vp.mean_rgb.y > 0.4f);
        EXPECT_TRUE(d_vs < 0.03f);
        pbrt_scene_destroy(&sc);
    }

    /* 3c: Real NanoVDB sparse volume (bunny-cloud) crop smoke test -> 0 NaNs */
    char nvdb_scene[512];
    if (test_scene_path(nvdb_scene, sizeof(nvdb_scene), "bunny-cloud/bunny-cloud.pbrt") &&
        sys_file_exists(nvdb_scene)) {
        PbrtSceneOptions nopts = pbrt_scene_options_default();
        nopts.quiet = true;
        nopts.spp_override = 2;
        nopts.has_crop_window = true;
        nopts.crop_window = (Bounds2f){ { 0.42f, 0.42f }, { 0.58f, 0.58f } };
        PbrtScene nsc = {};
        if (pbrt_scene_build_file(nvdb_scene, &nopts, &nsc, &err)) {
            PbrtRenderStats nst = {};
            pbrt_integrate_volpath(&nsc, &nopts, &nst);
            FilmSummary ns = summarize_film(&nsc.film, nst.splat_scale);
            c_printf("    #535 NanoVDB bunny-cloud crop mean=(%.4f, %.4f, %.4f) nans=%lld infs=%lld (%.3fs)\n",
                     (f64)ns.mean_rgb.x, (f64)ns.mean_rgb.y, (f64)ns.mean_rgb.z,
                     (long long)ns.nan_count, (long long)ns.inf_count, nst.render_time_sec);
            EXPECT_EQ_I64(ns.nan_count + ns.inf_count, 0);
            EXPECT_TRUE(ns.mean_rgb.x > 0.01f);
            pbrt_scene_destroy(&nsc);
        }
    }
}

/* ============================================================================
 * Test 4: Subsurface Skin1 Sphere — BSSRDF in VolPath only
 * ============================================================================ */

static const char SKIN1_SPHERE_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 5\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 40 \"integer yresolution\" 40 \"string filename\" \"skin1.exr\"\n"
    "LookAt 0 0 -3.2   0 0 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 42\n"
    "WorldBegin\n"
    "  # Strong grazing/side + back area light to maximize warm subsurface scatter\n"
    "  AttributeBegin\n"
    "    AreaLightSource \"diffuse\" \"rgb L\" [ 18 18 18 ] \"bool twosided\" true\n"
    "    Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "    Translate 2.2 1.2 1.0\n"
    "    Shape \"sphere\" \"float radius\" 0.6\n"
    "  AttributeEnd\n"
    "  LightSource \"distant\" \"point3 from\" [ -2 1 -1 ] \"point3 to\" [ 0 0 0 ] \"rgb L\" [ 1.6 1.6 1.6 ]\n"
    "  # Skin1 subsurface sphere (scale=10 -> realistic translucent human skin glow)\n"
    "  AttributeBegin\n"
    "    Material \"subsurface\" \"string name\" \"Skin1\" \"float scale\" 10 \"float eta\" 1.33 \"float roughness\" 0.05\n"
    "    Shape \"sphere\" \"float radius\" 1.0\n"
    "  AttributeEnd\n";

static void test_subsurface_skin1_volpath_only(void) {
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;

    bool ok = pbrt_scene_build_string(SKIN1_SPHERE_PBRT, strlen(SKIN1_SPHERE_PBRT),
                                      "skin1.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;

    PbrtRenderStats st_vp = {}, st_pt = {};

    pbrt_film_reset(&scene.film);
    pbrt_integrate_volpath(&scene, &opts, &st_vp);
    FilmSummary s_vp = summarize_film(&scene.film, st_vp.splat_scale);

    pbrt_film_reset(&scene.film);
    pbrt_integrate_path(&scene, &opts, &st_pt);
    FilmSummary s_pt = summarize_film(&scene.film, st_pt.splat_scale);

    f32 diff = rel_diff_rgb(s_pt.mean_rgb, s_vp.mean_rgb);
    c_printf("    Skin1 VolPath=(%.4f, %.4f, %.4f) Path=(%.4f, %.4f, %.4f) rel_diff=%.3f%%\n",
             (f64)s_vp.mean_rgb.x, (f64)s_vp.mean_rgb.y, (f64)s_vp.mean_rgb.z,
             (f64)s_pt.mean_rgb.x, (f64)s_pt.mean_rgb.y, (f64)s_pt.mean_rgb.z,
             (f64)(diff * 100.0f));

    EXPECT_EQ_I64(s_vp.nan_count + s_vp.inf_count, 0);
    EXPECT_EQ_I64(s_pt.nan_count + s_pt.inf_count, 0);
    /* Warm reddish subsurface scatter: R > G > B > 0 */
    EXPECT_TRUE(s_vp.mean_rgb.x > s_vp.mean_rgb.y);
    EXPECT_TRUE(s_vp.mean_rgb.y > s_vp.mean_rgb.z);
    EXPECT_TRUE(s_vp.mean_rgb.z > 0.01f);
    /* Changing the medium scale must not affect the dielectric surface. */
    for (i32 i = 0; i < scene.materials.n_materials; ++i) {
        PbrtMaterial *m = &scene.materials.materials[i];
        if (m->kind == PBRT_MAT_SUBSURFACE) m->subsurface.scale = 1;
    }
    pbrt_film_reset(&scene.film);
    pbrt_integrate_path(&scene, &opts, &st_pt);
    FilmSummary surface = summarize_film(&scene.film, st_pt.splat_scale);
    EXPECT_EQ_I64(surface.nan_count + surface.inf_count, 0);
    EXPECT_TRUE(surface.mean_rgb.x == s_pt.mean_rgb.x && surface.mean_rgb.y == s_pt.mean_rgb.y &&
                surface.mean_rgb.z == s_pt.mean_rgb.z);
    pbrt_film_reset(&scene.film);
    pbrt_integrate_volpath(&scene, &opts, &st_vp);
    FilmSummary scatter = summarize_film(&scene.film, st_vp.splat_scale);
    EXPECT_EQ_I64(scatter.nan_count + scatter.inf_count, 0);
    EXPECT_TRUE(rel_diff_rgb(scatter.mean_rgb, s_vp.mean_rgb) > 0.01f);

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * Test 5: Real Production Scene Smoke Render (barcelona-pavilion & bmw-m6)
 * ============================================================================ */

static void run_prod_smoke(const char *label, const char *path,
                           Bounds2i pixel_bounds, i32 spp, const char *out_exr) {
    if (!sys_file_exists(path)) {
        c_printf("    [SKIP] %s not found at %s\n", label, path);
        return;
    }

    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    opts.spp_override = spp;
    opts.has_pixel_bounds = true;
    opts.pixel_bounds = pixel_bounds;

    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_file(path, &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) {
        c_eprintf("    [%s] build failed: %s\n", label, err.message);
        return;
    }

    PbrtRenderStats st = {};
    pbrt_integrate_volpath(&scene, &opts, &st);
    FilmSummary s = summarize_film(&scene.film, st.splat_scale);

    c_printf("    %-18s (%dx%d @ %dspp) mean=(%.4f, %.4f, %.4f) nans=%lld infs=%lld rays=%lld render=%.3fs\n",
             label,
             pixel_bounds.pmax.x - pixel_bounds.pmin.x,
             pixel_bounds.pmax.y - pixel_bounds.pmin.y,
             spp,
             (f64)s.mean_rgb.x, (f64)s.mean_rgb.y, (f64)s.mean_rgb.z,
             (long long)s.nan_count, (long long)s.inf_count,
             (long long)st.total_rays, st.render_time_sec);

    EXPECT_EQ_I64(s.nan_count + s.inf_count, 0);
    EXPECT_TRUE(s.mean_rgb.x > 0.01f && s.mean_rgb.y > 0.01f && s.mean_rgb.z > 0.01f);
    EXPECT_TRUE(st.total_rays > 0);

    if (out_exr) {
        bool wrote = pbrt_film_write_image(&scene.film, out_exr, st.splat_scale);
        EXPECT_TRUE(wrote);
    }

    pbrt_scene_destroy(&scene);
}

static void test_deep_diff_analysis(void) {
    PbrtSpecTex tx[18] = { 0 };
    tx[0].kind = PBRT_TEX_IMAGEMAP;
    PbrtFloatTex one = { .kind=PBRT_TEX_CONSTANT, .constant=1.0f };
    PbrtTextureStore ts = { .float_texs=&one, .n_float=1, .spec_texs=tx, .n_spec=18 };
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_DIFFUSE);
    PbrtMaterialStore ms = { .materials=&m, .n_materials=1 };
    for (i32 i = 1; i < 18; ++i) {
        tx[i].kind = PBRT_TEX_SCALE;
        tx[i].scale.spec_tex_id = i - 1;
        tx[i].scale.scale_float_id = 0;
        m.diffuse.reflectance_tex = i;
        EXPECT_TRUE(pbrt_path_material_diff_flags(&ms, &ts, 0) & 1);
    }
    m.diffuse.reflectance_tex = 1;
    tx[0].kind = PBRT_TEX_CONSTANT;
    EXPECT_EQ_I64(pbrt_path_material_diff_flags(&ms, &ts, 0), 0);
}

static void test_production_scenes_smoke(void) {
    char path[512];
    /* barcelona-pavilion/pavilion-day.pbrt: 1600x850 -> architecture/pool 128x128 crop [850..978) x [500..628) */
    if (test_scene_path(path, sizeof(path), "barcelona-pavilion/pavilion-day.pbrt"))
        run_prod_smoke("pavilion-day", path,
                       (Bounds2i){ { 850, 500 }, { 978, 628 } },
                       4, "build/test_tmp/pbrt_c_pavilion_smoke.exr");
    else
        c_printf("    [SKIP] missing barcelona-pavilion/pavilion-day.pbrt\n");

    /* bmw-m6/bmw-m6.pbrt: 1400x1000 -> central 128x128 crop [576..704) x [296..424) */
    if (test_scene_path(path, sizeof(path), "bmw-m6/bmw-m6.pbrt"))
        run_prod_smoke("bmw-m6", path,
                       (Bounds2i){ { 576, 296 }, { 704, 424 } },
                       4, "build/test_tmp/pbrt_c_bmwm6_smoke.exr");
    else
        c_printf("    [SKIP] missing bmw-m6/bmw-m6.pbrt\n");

    /* sssdragon/dragon_10.pbrt: 800x800 -> central 128x128 crop [336..464) x [336..464) */
    if (test_scene_path(path, sizeof(path), "sssdragon/dragon_10.pbrt"))
        run_prod_smoke("sssdragon-10", path,
                       (Bounds2i){ { 336, 336 }, { 464, 464 } },
                       4, "build/test_tmp/pbrt_c_sssdragon_smoke.exr");
    else
        c_printf("    [SKIP] missing sssdragon/dragon_10.pbrt\n");
}

/* v4 Dot(w,n) = -9.929334e-9. A plain vector dot rounds to zero or
 * positive, sending this near-tangent ray to the wrong side. */
static void test_glass_grazing_origin(void) {
    SurfaceInteraction si = {0};
    si.n = vec3(-0.505044997f, -0.482299566f, 0.715763092f);
    /* Point3fi(0, 2^-10).Error() after outward interval rounding. */
    f32 e = pbrt_next_float_up(0x1p-10f);
    si.p_err = vec3(e, e, e);
    si.medium_inside = 12;
    si.medium_outside = 17;
    Vec3f w = vec3(-0.737784684f, -0.189104646f, -0.648007095f);
    RayDiff incident = {0};
    Ray a = pbrt_si_spawn_ray_diff(&si, &incident, w, 0, 1.0f).ray;
    Ray b = pbrt_si_spawn_ray_diff(&si, &incident, v3_neg(w), 0, 1.0f).ray;
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(a.o.x == 0.000839986489f && a.o.y == 0.000802156457f &&
                a.o.z == -0.00119045097f);
#else
    EXPECT_NEAR_F32(a.o.x, 0.000839986489, 1e-6);
    EXPECT_NEAR_F32(a.o.y, 0.000802156457, 1e-6);
    EXPECT_NEAR_F32(a.o.z, -0.00119045097, 1e-6);
#endif
    EXPECT_TRUE(b.o.x == -a.o.x && b.o.y == -a.o.y && b.o.z == -a.o.z);
    EXPECT_TRUE(a.medium_id == 12 && b.medium_id == 17);
}

/* Same exact partials as the LL specular differential fixture. */
static void test_glass_differentials(void) {
    SurfaceInteraction si = {};
    si.wo = si.n = si.shading.n = vec3(0, 0, 1);
    si.shading.dndu = vec3(1, 0, 0);
    si.shading.dndv = vec3(0, -1, 0);
    si.dudx = 0.125f;
    si.dvdy = 0.25f;
    si.dpdx = vec3(si.dudx, 0, 0);
    si.dpdy = vec3(0, si.dvdy, 0);
    RayDiff rd = { .has_diffs = true, .rx_d = vec3(0.125f, 0, -0.875f),
                   .ry_d = vec3(0, 0.25f, -1) };
    Vec3f wi = vec3(0, 0, -1);
    RayDiff t = pbrt_si_spawn_ray_diff(&si, &rd, wi, PBRT_BXDF_SPECULAR_TRANS, 2);
    EXPECT_TRUE(t.has_diffs && t.rx_o.x == 0.125f && t.ry_o.y == 0.25f);
    EXPECT_TRUE(t.rx_d.x == 0.1875f && t.ry_d.y == 0.625f && t.rx_d.z == -0.78125f);
    rd.rx_d.z = -1;
    RayDiff r = pbrt_si_spawn_ray_diff(&si, &rd, si.n, PBRT_BXDF_SPECULAR_REFL, 1);
    EXPECT_TRUE(r.has_diffs && r.rx_d.x == 0.375f && r.ry_d.y == -0.25f);
    si.shading.n = wi;
    t = pbrt_si_spawn_ray_diff(&si, &rd, wi, PBRT_BXDF_SPECULAR_TRANS, 0.5f);
    EXPECT_TRUE(t.has_diffs && t.rx_d.x == -0.0625f && t.ry_d.y == 0.375f);
    EXPECT_TRUE(!pbrt_si_spawn_ray_diff(&si, &rd, wi, PBRT_BXDF_GLOSSY_TRANS, 1).has_diffs);
    /* v4 bounds each squared length separately, not their sum. */
    si.p = vec3(80000000, 0, 0);
    EXPECT_TRUE(pbrt_si_spawn_ray_diff(&si, &rd, wi, PBRT_BXDF_SPECULAR_TRANS, 1).has_diffs);
    si.p.x = 110000000;
    EXPECT_TRUE(!pbrt_si_spawn_ray_diff(&si, &rd, wi, PBRT_BXDF_SPECULAR_TRANS, 1).has_diffs);
    /* v4 uses a binary32 squared-length limit even in a double build. */
    si.p.x = PBRT_F(100000001.0);
    EXPECT_TRUE(pbrt_si_spawn_ray_diff(&si, &rd, wi, PBRT_BXDF_SPECULAR_TRANS, 1).has_diffs);

    /* At normal incidence the rotating normal still changes the auxiliary rays.
     * Dot(Vector3f, Normal3f) rounds differently from a vector-only dot. */
    si.p = vec3(0, 0, 0);
    si.wo = si.n = si.shading.n = vec3(PBRT_F(0.36), PBRT_F(0.48), PBRT_F(0.8));
    si.shading.dndu = vec3(PBRT_F(0.8), -PBRT_F(0.6), 0);
    si.shading.dndv = vec3(PBRT_F(0.48), PBRT_F(0.64), -PBRT_F(0.6));
    si.dudy = -0.125f;
    si.dvdy = 0.3125f;
    rd.ry_d = vec3(-0.34375f, -0.5625f, -0.78515625f);
    t = pbrt_si_spawn_ray_diff(&si, &rd, v3_neg(si.n), PBRT_BXDF_SPECULAR_TRANS, 1.5f);
    r = pbrt_si_spawn_ray_diff(&si, &rd, si.n, PBRT_BXDF_SPECULAR_REFL, 1);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(t.has_diffs && t.ry_d.z == -0x1.6c3579be02468p-1);
    EXPECT_TRUE(r.has_diffs && r.ry_d.z == 0x1.e63d70a3d70a5p-2);
#else
    EXPECT_TRUE(t.has_diffs && t.ry_d.z == -0x1.6c357ap-1f);
    EXPECT_TRUE(r.has_diffs && r.ry_d.z == 0x1.e63d70p-2f);
#endif
}

/* Both a very long and a very short finite shadow segment cross z=0. */
static void test_extreme_shadow_segments(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "Shape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-1 -1 0 1 -1 0 0 1 0]\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "shadow.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float far = 0x1p560;
#else
    const Float far = 0x1p80f;
#endif
    const Vec3f zero = vec3(0, 0, 0);
    i64 rays = 0;
    for (int i = 0; i < 2; ++i) {
        Float d = i ? PBRT_F(1.0) / far : far;
        EXPECT_TRUE(!pbrt_surface_unoccluded(&scene, vec3(0, 0, -d), zero, zero,
                                             vec3(0, 0, d), zero, zero, 0, &rays));
        EXPECT_TRUE(pbrt_surface_unoccluded(&scene, vec3(2, 0, -d), zero, zero,
                                            vec3(2, 0, d), zero, zero, 0, &rays));
    }
    EXPECT_TRUE(pbrt_surface_unoccluded(&scene, zero, zero, zero, zero, zero, zero, 0, &rays));
    EXPECT_TRUE(rays == 4);
    pbrt_scene_destroy(&scene);
}

/* Rounding the MIS ratio first or regrouping emitted light changes
 * these results in both FP32 and FP64. Delta lights use weight one. */
static void test_path_mis_order(void) {
    Float third = PBRT_F(1.0) / 3;
    SampledSpectrum seven = spec_splat(7);
    EXPECT_TRUE(pbrt_mis_direct(0.875, spec_splat(9), spec_splat(0.375), 3)[0] == 0.984375);
    EXPECT_TRUE(pbrt_mis_direct(1, seven, spec_splat(1), 3)[0] == PBRT_F(7.0) / 3);
    EXPECT_TRUE(pbrt_mis_emission(spec_splat(third), 0.75, seven)[0] == 1.75);
    EXPECT_TRUE(pbrt_mis_emission(spec_splat(0.75), third, seven)[0] == 1.75);
}

/* Forward throughput gives the float below 11.5 in both precisions. */
static void test_random_walk_unwind(void) {
    Float pdf = pbrt_uniform_sphere_pdf();
    PbrtRandomWalkStep steps[] = {
        {spec_splat(0.125), spec_splat(13 * pdf)},
        {spec_splat(0.375), spec_splat(0.5 * pdf)}
    };
    SampledSpectrum tail = spec_splat(1);
    EXPECT_TRUE(pbrt_random_walk_unwind(steps, 0, tail)[0] == 1);
    EXPECT_TRUE(pbrt_random_walk_unwind(steps, 2, tail)[0] == 11.5);
}

/* 7 * ((1 / 3) * 0.75) is exact. The left-associated product differs
 * by one ulp in both precisions. Delta lights have no scatter term. */
static void test_volpath_mis_density(void) {
    SampledSpectrum third = spec_splat(PBRT_F(1.0) / 3);
    SampledSpectrum seven = spec_splat(7);
    EXPECT_TRUE(pbrt_volpath_mis_density(seven, seven, third, 0.75, 1, true) == 1.75);
    EXPECT_TRUE(pbrt_volpath_mis_density(spec_zero(), seven, third, 1, 0.75, false) == 1.75);
    EXPECT_TRUE(pbrt_volpath_mis_density(seven, seven, third, 0.75, 0.75, false) == 3.5);
}

/* A pair of specular transmissions through an eta=1.33 sphere. v4's
 * (f * absCos) / pdf consumes a roulette dimension on exit. Moving the
 * division before the product rounds the second beta to exactly one. */
static void test_glass_surface_weight(void) {
    SampledSpectrum enter = pbrt_surface_weight(spec_splat(0x1.50971ap-1f),
                                                0x1.6146ep-1f, 0x1.9ad19p-1f);
    SampledSpectrum exit = pbrt_surface_weight(spec_splat(0x1.4f9bcep+2f),
                                               0x1.15291p-2f, 0x1.9ad1c6p-1f);
    SampledSpectrum beta = enter * exit;
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(spec_max_comp(beta) == 0x1.fffffep-1f);
#else
    EXPECT_NEAR_F32(spec_max_comp(beta), 1.0, 1e-6);
#endif
}

static void test_iss40_transparent_area_light_mis(void) {
    /* ISS-40: Transparent emitting sphere around a diffuse disk, with a bright
     * opaque sphere light behind it. With the in-place `r_l *= p_l` bug,
     * evaluating the transparent emitter corrupts `r_l` for the second light
     * and inflates the disk radiance from ~1.00x to ~1.61x of the reference. */
    for (i32 wm = 0; wm < 2; ++wm) {
        const char *med_def = wm
            ? "MakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] \"spectrum sigma_s\" [300 0.05 800 0.05]\nMediumInterface \"\" \"m\"\n"
            : "";
        const char *med_disk = wm ? "MediumInterface \"m\" \"m\"\n" : "";
        const char *med_outer = wm ? "MediumInterface \"m\" \"\"\n" : "";
        f64 mean_vals[2] = { 0.0, 0.0 };
        for (i32 trans = 0; trans < 2; ++trans) {
            const char *outer_def = trans
                ? "Material \"interface\"\n"
                  "Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n"
                  "AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 0.01 \"bool twosided\" true\n"
                : "Material \"interface\"\n";
            char buf[2048];
            usize n = (usize)c_snprintf(
                buf, sizeof(buf),
                "LookAt 0 0 0  0 0 1  0 1 0\n%s"
                "Camera \"perspective\" \"float fov\" 40\n"
                "Sampler \"independent\" \"integer pixelsamples\" 64\n"
                "Integrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 2\n"
                "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
                "PixelFilter \"box\"\n"
                "WorldBegin\n"
                "AttributeBegin\n"
                "  ReverseOrientation\n"
                "  %s"
                "  Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]\n"
                "  Shape \"disk\" \"float height\" 0.5 \"float radius\" 0.5\n"
                "AttributeEnd\n"
                "AttributeBegin\n"
                "  Translate 0 0 0.5\n"
                "  %s"
                "  %s"
                "  Shape \"sphere\" \"float radius\" 2\n"
                "AttributeEnd\n"
                "AttributeBegin\n"
                "  Translate 0 0 -2.3\n"
                "  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n"
                "  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 100 \"bool twosided\" true\n"
                "  Shape \"sphere\" \"float radius\" 0.6\n"
                "AttributeEnd\n",
                med_def, med_disk, med_outer, outer_def);
            PbrtSceneOptions opts = pbrt_scene_options_default();
            opts.quiet = true;
            PbrtScene sc = {};
            PbrtParseError err = {};
            EXPECT_TRUE(pbrt_scene_build_string(buf, n, "iss40_mis.pbrt", &opts, &sc, &err));
            if (trans && sc.bvh) {
                i32 patched = 0;
                for (u32 gi = 0; gi < sc.bvh->n_groups; ++gi) {
                    PbrtShapeGroup *g = &sc.bvh->groups[gi];
                    if (g->shape_kind == PBRT_SHAPE_SPHERE && g->area_light_id >= 0 &&
                        g->shape_id < sc.bvh->n_spheres &&
                        sc.bvh->spheres[g->shape_id].radius > PBRT_F(1.0)) {
                        g->material_id = -1;
                        ++patched;
                    }
                }
                EXPECT_EQ_I64(patched, 1);
            }
            PbrtRenderStats st = {};
            pbrt_integrate_volpath(&sc, &opts, &st);
            f64 sum = 0.0;
            i32 cnt = 0;
            for (i32 y = 0; y < 4; ++y) {
                for (i32 x = 0; x < 4; ++x) {
                    Vec3f c = pbrt_film_get_pixel_rgb(&sc.film, pt2i(x, y), st.splat_scale);
                    EXPECT_TRUE(!c_isnanf(c.x) && !c_isinff(c.x));
                    EXPECT_TRUE(!c_isnanf(c.y) && !c_isinff(c.y));
                    EXPECT_TRUE(!c_isnanf(c.z) && !c_isinff(c.z));
                    sum += ((f64)c.x + (f64)c.y + (f64)c.z) / 3.0;
                    ++cnt;
                }
            }
            mean_vals[trans] = sum / (f64)cnt;
            pbrt_scene_destroy(&sc);
        }
        EXPECT_TRUE(mean_vals[0] > 0.5);
        f64 ratio = mean_vals[1] / mean_vals[0];
        EXPECT_TRUE(ratio > 0.92 && ratio < 1.08);
    }
}

/* ============================================================================
 * Zero-CRT Entry Point
 * ============================================================================ */

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    const char *filter = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : nullptr;
    c_printf("=== P5-A C23 Path / VolPath / SimplePath / SimpleVolPath / AO / RandomWalk Test Suite ===\n");

    if (!filter || c_streq(filter, "glass")) {
        TEST_RUN(extreme_shadow_segments);
        TEST_RUN(path_mis_order);
        TEST_RUN(random_walk_unwind);
        TEST_RUN(volpath_mis_density);
        TEST_RUN(glass_surface_weight);
        TEST_RUN(glass_differentials);
        TEST_RUN(glass_grazing_origin);
    }
    if (!filter || c_streq(filter, "diffs"))
        TEST_RUN(deep_diff_analysis);
    if (!filter || c_streq(filter, "vacuum"))
        TEST_RUN(volpath_vacuum_stream);
    if (!filter || c_streq(filter, "cornell"))
        TEST_RUN(cornell_cross_integrator_parity);
    if (!filter || c_streq(filter, "557"))
        TEST_RUN(557_multi_infinite_medium);
    if (!filter || c_streq(filter, "535"))
        TEST_RUN(535_zero_sigma_and_sparse_media);
    if (!filter || c_streq(filter, "skin1"))
        TEST_RUN(subsurface_skin1_volpath_only);
    if (!filter || c_streq(filter, "iss40"))
        TEST_RUN(iss40_transparent_area_light_mis);
    if (!filter || c_streq(filter, "prod"))
        TEST_RUN(production_scenes_smoke);

    sys_parallel_cleanup();
    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
