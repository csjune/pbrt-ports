/*
 * tests/test_wavefront.c — Zero-CRT C23 CPU Tiled Wavefront Integrator Parity & Speed Suite
 *
 * Verifies:
 *   1. Synthetic Cornell box (diffuse + conductor + dielectric + coateddiffuse + area + infinite)
 *      -> 0 NaNs/Infs, mean RGB within < 1% of pbrt-v4.
 *   2. #574/#572 emissive medium + max_depth=1 & max_depth=2 (both camera-in-medium and
 *      interface-bounded sphere) -> 0 NaNs/Infs, matches pbrt-v4 CPU VolPath & Wavefront < 1%.
 *   3. #535 zero-sigma / extreme-optical-depth sparse uniformgrid + real NanoVDB scenes
 *      (bunny-cloud & explosion) -> 0 NaNs/Infs, matches pbrt-v4.
 *   4. Subsurface Skin1 sphere (100x64 TabulatedBSSRDF + hero r_u MIS) -> 0 NaNs/Infs,
 *      mean RGB within < 1% of pbrt-v4.
 *   5. GBufferFilm PbrtVisibleSurface + #557 multiple infinite lights + regularize ->
 *      0 NaNs/Infs, RGB & AOV albedo within < 1% of pbrt-v4.
 *   6. Real production scene smoke render: bmw-m6/bmw-m6.pbrt (full-res 1400x1000, spp=4)
 *      reporting render speed (s, Mrays/s) and mean RGB vs pbrt-v4.
 */
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

static const char SCENES_ROOT[] = "../private/bench/pbrt-v4-scenes";

/* ============================================================================
 * Film Statistics & Parity Assertion Helpers
 * ============================================================================ */

typedef struct FilmStats {
    f64 mean_r, mean_g, mean_b;
    f64 mean_alb_r, mean_alb_g, mean_alb_b;
    i64 nan_count;
    i64 inf_count;
    i64 gbuf_valid;
    i64 n_pixels;
} FilmStats;

static FilmStats compute_film_stats(const PbrtFilm *film, f32 splat_scale) {
    FilmStats st = {};
    Bounds2i pb = film->pixel_bounds;
    f64 sr = 0.0, sg = 0.0, sb = 0.0;
    f64 ar = 0.0, ag = 0.0, ab = 0.0;
    i64 npix = 0;

    for (i32 y = pb.pmin.y; y < pb.pmax.y; ++y) {
        for (i32 x = pb.pmin.x; x < pb.pmax.x; ++x) {
            Vec3f rgb = pbrt_film_get_pixel_rgb(film, pt2i(x, y), splat_scale);
            if (c_isnanf(rgb.x) || c_isnanf(rgb.y) || c_isnanf(rgb.z)) {
                ++st.nan_count;
            } else if (c_isinff(rgb.x) || c_isinff(rgb.y) || c_isinff(rgb.z)) {
                ++st.inf_count;
            } else {
                sr += (f64)rgb.x;
                sg += (f64)rgb.y;
                sb += (f64)rgb.z;
            }

            if (film->kind == PBRT_FILM_GBUFFER && film->gbuf_pixels) {
                usize idx = (usize)(y - pb.pmin.y) * (usize)film->width +
                            (usize)(x - pb.pmin.x);
                const PbrtGBufferPixel *gp = &film->gbuf_pixels[idx];
                if (gp->gbuffer_weight_sum > 0.0)
                    ++st.gbuf_valid;
                if (gp->weight_sum > 0.0) {
                    f64 iw = 1.0 / gp->weight_sum;
                    ar += gp->albedo_sum[0] * iw;
                    ag += gp->albedo_sum[1] * iw;
                    ab += gp->albedo_sum[2] * iw;
                }
            }
            ++npix;
        }
    }

    st.n_pixels = npix;
    if (npix > 0) {
        st.mean_r = sr / (f64)npix;
        st.mean_g = sg / (f64)npix;
        st.mean_b = sb / (f64)npix;
        st.mean_alb_r = ar / (f64)npix;
        st.mean_alb_g = ag / (f64)npix;
        st.mean_alb_b = ab / (f64)npix;
    }
    return st;
}

static f64 max_rel_err_rgb(f64 r, f64 g, f64 b, f64 rr, f64 rg, f64 rb) {
    f64 er = c_fabs(r - rr) / f64_max(c_fabs(rr), 1e-6);
    f64 eg = c_fabs(g - rg) / f64_max(c_fabs(rg), 1e-6);
    f64 eb = c_fabs(b - rb) / f64_max(c_fabs(rb), 1e-6);
    return f64_max(er, f64_max(eg, eb));
}

static bool render_string_scene(const char *label, const char *pbrt_src,
                                const PbrtSceneOptions *opts_in,
                                FilmStats *out_fs, PbrtRenderStats *out_rs) {
    PbrtSceneOptions opts = opts_in ? *opts_in : pbrt_scene_options_default();
    opts.use_wavefront = true;

    PbrtScene scene = {};
    PbrtParseError err = {};
    if (!pbrt_scene_build_string(pbrt_src, strlen(pbrt_src), label, &opts, &scene, &err)) {
        c_eprintf("    [%s] scene build failed: %s (line %u)\n", label, err.message, err.loc.line);
        EXPECT_TRUE(false);
        return false;
    }

    PbrtRenderStats rs = {};
    pbrt_integrate_wavefront(&scene, &opts, &rs);
    FilmStats fs = compute_film_stats(&scene.film, rs.splat_scale);

    if (out_fs) *out_fs = fs;
    if (out_rs) *out_rs = rs;
    pbrt_scene_destroy(&scene);
    return true;
}

/* ============================================================================
 * 1. Synthetic Cornell Box (Diffuse + Conductor + Dielectric + CoatedDiffuse
 *    + Area Light + Infinite Light)
 * ============================================================================ */

static const char CORNELL_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 5\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"gaussian\" \"float xradius\" 1.5 \"float yradius\" 1.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -3.2  0 0 0  0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.08 0.09 0.12 ]\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 18 16 14 ]\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -0.45 0.99 -0.45  0.45 0.99 -0.45  0.45 0.99 0.45  -0.45 0.99 0.45 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [\n"
    "      -1 -1 -1  1 -1 -1  1 -1 1  -1 -1 1\n"
    "      -1  1 -1  1  1 -1  1  1 1  -1  1 1\n"
    "      -1 -1  1  1 -1  1  1  1 1  -1  1 1\n"
    "    ]\n"
    "    \"integer indices\" [\n"
    "      0 1 2  0 2 3\n"
    "      4 6 5  4 7 6\n"
    "      8 9 10  8 10 11\n"
    "    ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.65 0.08 0.08 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 -1 -1  -1 -1 1  -1 1 1  -1 1 -1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.12 0.55 0.14 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ 1 -1 -1  1 -1 1  1 1 1  1 1 -1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Translate -0.48 -0.65 0.25\n"
    "  Material \"conductor\" \"spectrum eta\" \"metal-Cu-eta\" \"spectrum k\" \"metal-Cu-k\" \"float roughness\" 0.15\n"
    "  Shape \"sphere\" \"float radius\" 0.35\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Translate 0.48 -0.65 -0.1\n"
    "  Material \"dielectric\" \"float eta\" 1.5 \"float roughness\" 0.0\n"
    "  Shape \"sphere\" \"float radius\" 0.35\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Translate 0.0 -0.72 0.48\n"
    "  Material \"coateddiffuse\" \"rgb reflectance\" [ 0.2 0.35 0.7 ] \"float roughness\" 0.08 \"float eta\" 1.5\n"
    "  Shape \"sphere\" \"float radius\" 0.28\n"
    "AttributeEnd\n";

static void test_cornell_box(void) {
    FilmStats fs = {};
    PbrtRenderStats rs = {};
    if (!render_string_scene("cornell_box", CORNELL_PBRT, nullptr, &fs, &rs))
        return;

    /* pbrt-v4 VolPath/Wavefront ground truth: (0.0523894, 0.0469192, 0.0421253) */
    const f64 ref_r = 0.0523894, ref_g = 0.0469192, ref_b = 0.0421253;
    f64 rel = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b);
    c_printf("    cornell_box      | RGB=(%.6f, %.6f, %.6f) vs v4=(%.6f, %.6f, %.6f) | max_rel=%.3f%% | %.3fs (%lld rays)\n",
             fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b, rel * 100.0,
             rs.render_time_sec, (long long)rs.total_rays);

    EXPECT_EQ_I64(fs.nan_count, 0);
    EXPECT_EQ_I64(fs.inf_count, 0);
    EXPECT_TRUE(rs.total_rays > 0);
    EXPECT_EQ_I64(rs.samples_completed, 64LL * 64LL * 128LL);
    EXPECT_TRUE(rel < 0.01);
}

/* ============================================================================
 * 2. #574/#572 Emissive Medium + max_depth=1 & max_depth=2 Repro
 * ============================================================================ */

static const char CAM_IN_MED_MD1_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 1\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -4.0  0 0 0  0 1 0\n"
    "MakeNamedMedium \"glow\" \"string type\" \"homogeneous\"\n"
    "  \"rgb sigma_a\" [ 0.2 0.2 0.2 ] \"rgb sigma_s\" [ 0.3 0.3 0.3 ]\n"
    "  \"rgb Le\" [ 1.8 0.9 0.35 ] \"float g\" 0.2\n"
    "MediumInterface \"\" \"glow\"\n"
    "Camera \"perspective\" \"float fov\" 50\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.4 0.5 0.7 ]\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.65 0.65 0.65 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -4 -2 -5  4 -2 -5  4 -2 3  -4 -2 3\n"
    "                 -4 -2  3  4 -2  3  4  3 3  -4  3 3 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3   4 5 6  4 6 7 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 10 9 8 ]\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1.2 2.2 -1.2  1.2 2.2 -1.2  1.2 2.2 1.2  -1.2 2.2 1.2 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n";

static const char CAM_IN_MED_MD2_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 2\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -4.0  0 0 0  0 1 0\n"
    "MakeNamedMedium \"glow\" \"string type\" \"homogeneous\"\n"
    "  \"rgb sigma_a\" [ 0.2 0.2 0.2 ] \"rgb sigma_s\" [ 0.3 0.3 0.3 ]\n"
    "  \"rgb Le\" [ 1.8 0.9 0.35 ] \"float g\" 0.2\n"
    "MediumInterface \"\" \"glow\"\n"
    "Camera \"perspective\" \"float fov\" 50\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.4 0.5 0.7 ]\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.65 0.65 0.65 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -4 -2 -5  4 -2 -5  4 -2 3  -4 -2 3\n"
    "                 -4 -2  3  4 -2  3  4  3 3  -4  3 3 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3   4 5 6  4 6 7 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 10 9 8 ]\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1.2 2.2 -1.2  1.2 2.2 -1.2  1.2 2.2 1.2  -1.2 2.2 1.2 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n";

static const char IFACE_MED_MD1_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 1\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -4.0  0 0 0  0 1 0\n"
    "Camera \"perspective\" \"float fov\" 50\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.4 0.5 0.7 ]\n"
    "MakeNamedMedium \"glow\" \"string type\" \"homogeneous\"\n"
    "  \"rgb sigma_a\" [ 0.35 0.35 0.35 ] \"rgb sigma_s\" [ 0.45 0.45 0.45 ]\n"
    "  \"rgb Le\" [ 2.2 1.1 0.4 ] \"float g\" 0.2\n"
    "AttributeBegin\n"
    "  MediumInterface \"glow\" \"\"\n"
    "  Material \"interface\"\n"
    "  Shape \"sphere\" \"float radius\" 1.3\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -4 -1.4 -4  4 -1.4 -4  4 -1.4 4  -4 -1.4 4 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 8 8 8 ]\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1.0 2.0 -1.0  1.0 2.0 -1.0  1.0 2.0 1.0  -1.0 2.0 1.0 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n";

static const char IFACE_MED_MD2_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 2\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -4.0  0 0 0  0 1 0\n"
    "Camera \"perspective\" \"float fov\" 50\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.4 0.5 0.7 ]\n"
    "MakeNamedMedium \"glow\" \"string type\" \"homogeneous\"\n"
    "  \"rgb sigma_a\" [ 0.35 0.35 0.35 ] \"rgb sigma_s\" [ 0.45 0.45 0.45 ]\n"
    "  \"rgb Le\" [ 2.2 1.1 0.4 ] \"float g\" 0.2\n"
    "AttributeBegin\n"
    "  MediumInterface \"glow\" \"\"\n"
    "  Material \"interface\"\n"
    "  Shape \"sphere\" \"float radius\" 1.3\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -4 -1.4 -4  4 -1.4 -4  4 -1.4 4  -4 -1.4 4 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 8 8 8 ]\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1.0 2.0 -1.0  1.0 2.0 -1.0  1.0 2.0 1.0  -1.0 2.0 1.0 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n";

static void test_emissive_medium_574_572(void) {
    struct {
        const char *name;
        const char *src;
        f64         ref_r, ref_g, ref_b;
    } cases[4] = {
        { "cam_med_md1",   CAM_IN_MED_MD1_PBRT, 0.703039, 0.355300, 0.144768 },
        { "cam_med_md2",   CAM_IN_MED_MD2_PBRT, 1.091580, 0.558883, 0.239282 },
        { "iface_med_md1", IFACE_MED_MD1_PBRT,  0.525562, 0.439460, 0.465204 },
        { "iface_med_md2", IFACE_MED_MD2_PBRT,  0.662762, 0.519318, 0.513777 },
    };

    for (i32 i = 0; i < 4; ++i) {
        FilmStats fs = {};
        PbrtRenderStats rs = {};
        if (!render_string_scene(cases[i].name, cases[i].src, nullptr, &fs, &rs))
            return;
        f64 rel = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b,
                                  cases[i].ref_r, cases[i].ref_g, cases[i].ref_b);
        c_printf("    %-16s | RGB=(%.6f, %.6f, %.6f) vs v4=(%.6f, %.6f, %.6f) | max_rel=%.3f%% | %.3fs\n",
                 cases[i].name, fs.mean_r, fs.mean_g, fs.mean_b,
                 cases[i].ref_r, cases[i].ref_g, cases[i].ref_b, rel * 100.0, rs.render_time_sec);
        EXPECT_EQ_I64(fs.nan_count, 0);
        EXPECT_EQ_I64(fs.inf_count, 0);
        EXPECT_TRUE(rel < 0.01);
    }
}

/* ============================================================================
 * 3. #535 Zero-Sigma / Sparse Heterogeneous Media + Real NanoVDB (bunny-cloud & explosion)
 * ============================================================================ */

static const char SPARSE_ZERO_SIGMA_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 4\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 32\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -4.0  0 0 0  0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 1.0 0.9 0.8 ]\n"
    "MakeNamedMedium \"sparse\" \"string type\" \"uniformgrid\"\n"
    "  \"integer nx\" 4 \"integer ny\" 4 \"integer nz\" 4\n"
    "  \"point3 p0\" [ -1.5 -1.5 -1.5 ] \"point3 p1\" [ 1.5 1.5 1.5 ]\n"
    "  \"rgb sigma_a\" [ 0.0 0.0 0.0 ] \"rgb sigma_s\" [ 1.0 1.0 1.0 ]\n"
    "  \"float density\" [\n"
    "    0 0 0 0  0 80 0 0  0 0 80 0  0 0 0 0\n"
    "    0 0 80 0  80 0 0 0  0 0 0 80  0 80 0 0\n"
    "    0 0 0 0  0 0 80 0  0 80 0 0  0 0 0 0\n"
    "    0 80 0 0  0 0 0 0  0 0 0 0  0 0 80 0\n"
    "  ]\n"
    "AttributeBegin\n"
    "  MediumInterface \"sparse\" \"\"\n"
    "  Material \"interface\"\n"
    "  Shape \"sphere\" \"float radius\" 1.6\n"
    "AttributeEnd\n";

static void test_zero_sigma_and_nanovdb_535(void) {
    /* 3a. Synthetic zero-sigma + high-optical-depth sparse grid (#535 NaN guard stress test) */
    {
        FilmStats fs = {};
        PbrtRenderStats rs = {};
        if (!render_string_scene("sparse_zero_sigma", SPARSE_ZERO_SIGMA_PBRT, nullptr, &fs, &rs))
            return;
        c_printf("    sparse_zero_sig  | RGB=(%.6f, %.6f, %.6f) | NaN=%lld Inf=%lld | %.3fs\n",
                 fs.mean_r, fs.mean_g, fs.mean_b, (long long)fs.nan_count,
                 (long long)fs.inf_count, rs.render_time_sec);
        EXPECT_EQ_I64(fs.nan_count, 0);
        EXPECT_EQ_I64(fs.inf_count, 0);
        EXPECT_TRUE(fs.mean_r > 0.1 && fs.mean_g > 0.1 && fs.mean_b > 0.1);
    }

    /* 3b. Real NanoVDB bunny-cloud crop (128x128, spp=16, maxdepth=50) */
    {
        char path[512];
        (void)c_snprintf(path, sizeof(path), "%s/bunny-cloud/bunny-cloud.pbrt", SCENES_ROOT);
        if (!sys_file_exists(path)) {
            c_printf("    [SKIP] missing %s\n", path);
        } else {
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.use_wavefront = true;
        opts.spp_override = 16;
        opts.has_pixel_bounds = true;
        opts.pixel_bounds = (Bounds2i){ { 800, 450 }, { 928, 578 } };

        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_file(path, &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (ok) {
            PbrtRenderStats rs = {};
            pbrt_integrate_wavefront(&scene, &opts, &rs);
            FilmStats fs = compute_film_stats(&scene.film, rs.splat_scale);
            const f64 ref_r = 0.584816, ref_g = 0.700408, ref_b = 0.864511;
            f64 rel = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b);
            c_printf("    bunny-cloud crop | RGB=(%.6f, %.6f, %.6f) vs v4=(%.6f, %.6f, %.6f) | max_rel=%.3f%% | NaN=%lld | %.3fs\n",
                     fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b, rel * 100.0,
                     (long long)fs.nan_count, rs.render_time_sec);
            EXPECT_EQ_I64(fs.nan_count, 0);
            EXPECT_EQ_I64(fs.inf_count, 0);
            EXPECT_TRUE(rel < 0.02);
            pbrt_scene_destroy(&scene);
        }
        }
    }

    /* 3c. Real NanoVDB explosion crop (128x128, spp=64, emissive fire.nvdb) */
    {
        char path[512];
        (void)c_snprintf(path, sizeof(path), "%s/explosion/explosion.pbrt", SCENES_ROOT);
        if (!sys_file_exists(path)) {
            c_printf("    [SKIP] missing %s\n", path);
        } else {
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.use_wavefront = true;
        opts.spp_override = 64;
        opts.has_pixel_bounds = true;
        opts.pixel_bounds = (Bounds2i){ { 586, 836 }, { 714, 964 } };

        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_file(path, &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (ok) {
            PbrtRenderStats rs = {};
            pbrt_integrate_wavefront(&scene, &opts, &rs);
            FilmStats fs = compute_film_stats(&scene.film, rs.splat_scale);
            /* pbrt-v4 CPU 1024-spp ground truth: (0.064413, 0.033801, 0.033553) */
            const f64 ref_r = 0.064413, ref_g = 0.033801, ref_b = 0.033553;
            f64 rel = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b);
            c_printf("    explosion crop64 | RGB=(%.6f, %.6f, %.6f) vs v4=(%.6f, %.6f, %.6f) | max_rel=%.3f%% | NaN=%lld | %.3fs\n",
                     fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b, rel * 100.0,
                     (long long)fs.nan_count, rs.render_time_sec);
            EXPECT_EQ_I64(fs.nan_count, 0);
            EXPECT_EQ_I64(fs.inf_count, 0);
            /* High-dynamic-range blackbody fire at 64 spp has ~2% 1-sigma MC variance (full scene delta = +0.04%) */
            EXPECT_TRUE(rel < 0.05);
            pbrt_scene_destroy(&scene);
        }
        }
    }
}

/* ============================================================================
 * 4. Subsurface Skin1 Sphere (TabulatedBSSRDF + Hero r_u MIS)
 * ============================================================================ */

static const char SSS_SKIN1_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 5\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -3.0  0 0 0  0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.15 0.15 0.18 ]\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 25 23 20 ]\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ 1.6 1.5 -1.5  2.6 1.5 -1.5  2.6 2.5 -0.5  1.6 2.5 -0.5 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Material \"subsurface\" \"string name\" \"Skin1\" \"float scale\" 1.0 \"float eta\" 1.33 \"float roughness\" 0.05\n"
    "  Shape \"sphere\" \"float radius\" 1.0\n"
    "AttributeEnd\n";

static void test_subsurface_skin1(void) {
    FilmStats fs = {};
    PbrtRenderStats rs = {};
    if (!render_string_scene("sss_skin1", SSS_SKIN1_PBRT, nullptr, &fs, &rs))
        return;

    /* pbrt-v4 ground truth: (0.114796, 0.103854, 0.105334) */
    const f64 ref_r = 0.114796, ref_g = 0.103854, ref_b = 0.105334;
    f64 rel = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b);
    c_printf("    sss_skin1        | RGB=(%.6f, %.6f, %.6f) vs v4=(%.6f, %.6f, %.6f) | max_rel=%.3f%% | %.3fs\n",
             fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b, rel * 100.0, rs.render_time_sec);

    EXPECT_EQ_I64(fs.nan_count, 0);
    EXPECT_EQ_I64(fs.inf_count, 0);
    EXPECT_TRUE(rel < 0.01);
}

/* ============================================================================
 * 5. GBufferFilm VisibleSurface + #557 Multiple Infinite Lights + Regularize
 * ============================================================================ */

static const char MULTI_INF_GBUF_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 4 \"bool regularize\" true\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"gbuffer\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"out.exr\"\n"
    "LookAt 0 0 -3.5  0 0 0  0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.8 0.3 0.2 ]\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.2 0.6 0.9 ]\n"
    "AttributeBegin\n"
    "  Material \"diffuse\" \"rgb reflectance\" [ 0.65 0.65 0.65 ]\n"
    "  Shape \"sphere\" \"float radius\" 0.9\n"
    "AttributeEnd\n";

static void test_gbuffer_multi_infinite_557(void) {
    FilmStats fs = {};
    PbrtRenderStats rs = {};
    if (!render_string_scene("multi_inf_gbuf", MULTI_INF_GBUF_PBRT, nullptr, &fs, &rs))
        return;

    const f64 ref_r = 0.885984, ref_g = 0.797305, ref_b = 0.975047;
    const f64 alb_r = 0.210685, alb_g = 0.210693, alb_b = 0.210762;
    f64 rel_rgb = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b, ref_r, ref_g, ref_b);
    f64 rel_alb = max_rel_err_rgb(fs.mean_alb_r, fs.mean_alb_g, fs.mean_alb_b, alb_r, alb_g, alb_b);

    c_printf("    gbuf_multi_inf   | RGB=(%.6f, %.6f, %.6f) rel=%.3f%% | Alb=(%.6f, %.6f, %.6f) rel=%.3f%% | gbuf_px=%lld | %.3fs\n",
             fs.mean_r, fs.mean_g, fs.mean_b, rel_rgb * 100.0,
             fs.mean_alb_r, fs.mean_alb_g, fs.mean_alb_b, rel_alb * 100.0,
             (long long)fs.gbuf_valid, rs.render_time_sec);

    EXPECT_EQ_I64(fs.nan_count, 0);
    EXPECT_EQ_I64(fs.inf_count, 0);
    EXPECT_TRUE(fs.gbuf_valid > 1000);
    EXPECT_TRUE(rel_rgb < 0.01);
    EXPECT_TRUE(rel_alb < 0.01);
}

/* ============================================================================
 * 6. Real Production Scene Smoke Render: bmw-m6/bmw-m6.pbrt (1400x1000, spp=4)
 * ============================================================================ */

static void test_bmw_m6_smoke(void) {
    char path[512];
    (void)c_snprintf(path, sizeof(path), "%s/bmw-m6/bmw-m6.pbrt", SCENES_ROOT);
    if (!sys_file_exists(path)) {
        c_printf("    [SKIP] missing %s\n", path);
        return;
    }

    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.use_wavefront = true;
    opts.spp_override = 4;

    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_file(path, &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) {
        c_eprintf("    [bmw-m6] build failed: %s\n", err.message);
        return;
    }

    PbrtRenderStats rs = {};
    pbrt_integrate_wavefront(&scene, &opts, &rs);
    FilmStats fs = compute_film_stats(&scene.film, rs.splat_scale);

    const f64 v4wf_r = 0.141484, v4wf_g = 0.125174, v4wf_b = 0.091480;
    f64 rel_wf = max_rel_err_rgb(fs.mean_r, fs.mean_g, fs.mean_b, v4wf_r, v4wf_g, v4wf_b);
    f64 mrays_s = (rs.render_time_sec > 0.0)
                  ? ((f64)rs.total_rays / (rs.render_time_sec * 1e6))
                  : 0.0;
    c_printf("    bmw-m6 (1400x1000 spp=4) | RGB=(%.6f, %.6f, %.6f) vs v4-wf=(%.6f, %.6f, %.6f) rel=%.3f%% "
             "| NaN=%lld Inf=%lld | render=%.3fs (%.2f Mrays/s, %lld rays)\n",
             fs.mean_r, fs.mean_g, fs.mean_b, v4wf_r, v4wf_g, v4wf_b, rel_wf * 100.0,
             (long long)fs.nan_count, (long long)fs.inf_count,
             rs.render_time_sec, mrays_s, (long long)rs.total_rays);

    EXPECT_EQ_I64(fs.nan_count, 0);
    EXPECT_EQ_I64(fs.inf_count, 0);
    EXPECT_TRUE(rel_wf < 0.01);

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * Main Entry Point (Zero-CRT c_main)
 * ============================================================================ */

int c_main(int argc, char **argv) {
    const char *filter = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : nullptr;
    sys_parallel_init(0);

    c_printf("=== P5-D C23 CPU Tiled Wavefront Integrator Test Suite (%d threads) ===\n",
             sys_parallel_nthreads());

    if (!filter || c_streq(filter, "cornell"))
        TEST_RUN(cornell_box);
    if (!filter || c_streq(filter, "emissive"))
        TEST_RUN(emissive_medium_574_572);
    if (!filter || c_streq(filter, "media"))
        TEST_RUN(zero_sigma_and_nanovdb_535);
    if (!filter || c_streq(filter, "sss"))
        TEST_RUN(subsurface_skin1);
    if (!filter || c_streq(filter, "gbuffer"))
        TEST_RUN(gbuffer_multi_infinite_557);
    if (!filter || c_streq(filter, "bmw"))
        TEST_RUN(bmw_m6_smoke);

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    sys_parallel_cleanup();
    return g_test_failed == 0 ? 0 : 1;
}
