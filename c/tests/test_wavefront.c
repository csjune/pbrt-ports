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
#include "integrators/wavefront_medium.h"
#include "integrators/wavefront_rng.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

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
        if (!test_scene_path(path, sizeof(path), "bunny-cloud/bunny-cloud.pbrt") ||
            !sys_file_exists(path)) {
            c_printf("    [SKIP] missing bunny-cloud/bunny-cloud.pbrt\n");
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
        if (!test_scene_path(path, sizeof(path), "explosion/explosion.pbrt") ||
            !sys_file_exists(path)) {
            c_printf("    [SKIP] missing explosion/explosion.pbrt\n");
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
    if (!test_scene_path(path, sizeof(path), "bmw-m6/bmw-m6.pbrt") ||
        !sys_file_exists(path)) {
        c_printf("    [SKIP] missing bmw-m6/bmw-m6.pbrt\n");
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

// v4 Wavefront, 4 spp. With per-sample free flight, seed 0 leaves no
// dark pixels. Check an exact location in each precision to catch shifts.
static void test_wavefront_medium_position(void) {
    static const char src[] =
        "LookAt 0 0 -5  0 0 0  0 1 0\n"
        "Camera \"perspective\" \"float fov\" [ 45 ]\n"
        "Film \"rgb\" \"integer xresolution\" [ 16 ] \"integer yresolution\" [ 16 ]\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" [ 4 ]\n"
        "Integrator \"volpath\" \"integer maxdepth\" [ 5 ]\n"
        "WorldBegin\n"
        "    MakeNamedMedium \"fog\" \"string type\" \"homogeneous\"\n"
        "        \"rgb sigma_a\" [ 0.05 0.08 0.1 ]\n"
        "        \"rgb sigma_s\" [ 0.4 0.4 0.4 ]\n"
        "        \"float scale\" [ 1.0 ]\n"
        "        \"float g\" [ 0.3 ]\n"
        "    LightSource \"infinite\" \"rgb L\" [ 0.5 0.5 0.6 ]\n"
        "    LightSource \"point\" \"point3 from\" [ 0 3 -2 ] \"rgb I\" [ 25 25 25 ]\n"
        "    AttributeBegin\n"
        "        Material \"interface\"\n"
        "        MediumInterface \"fog\" \"\"\n"
        "        Shape \"sphere\" \"float radius\" [ 2.2 ]\n"
        "    AttributeEnd\n"
        "    AttributeBegin\n"
        "        Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.3 0.2 ]\n"
        "        Shape \"sphere\" \"float radius\" [ 0.8 ]\n"
        "    AttributeEnd";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.use_wavefront = true;
    opts.seed = sizeof(Float) == 4 ? 13 : 1;
    PbrtScene scene = {};
    PbrtParseError err = {};
    if (!pbrt_scene_build_string(src, sizeof(src) - 1, "wf_medium.pbrt", &opts, &scene, &err)) {
        EXPECT_TRUE(false);
        return;
    }
    PbrtRenderStats rs = {};
    pbrt_integrate_wavefront(&scene, &opts, &rs);
    for (i32 y = 0; y < 16; ++y) {
        for (i32 x = 0; x < 16; ++x) {
            Vec3f rgb = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), rs.splat_scale);
            bool expected_dark = sizeof(Float) == 4 ? (x == 15 && y == 5)
                                                     : (x == 11 && y == 10);
            EXPECT_TRUE(expected_dark ? (rgb.x == 0 && rgb.y == 0 && rgb.z == 0)
                                      : (rgb.x + rgb.y + rgb.z > 0));
        }
    }
    pbrt_scene_destroy(&scene);
}

static void test_wavefront_medium_weights(void) {
    // Two infinite lights and one bounded branch give a choice PMF of 1/3.
    Float third = PBRT_F(1.0) / 3;
    Float density = wf_escaped_density(spec_zero(), spec_splat(7), third, 0.75);
    EXPECT_TRUE(density == (7 * third) * PBRT_F(0.75));
    EXPECT_TRUE(density != PBRT_F(1.75));

    /* The CPU literal is binary32 before subtracting it from Float(1).
       A blocker in the narrow interval above 0.9999 is visible in FP64. */
    const Float limit = PBRT_F(1.0) - PBRT_SHADOW_EPS;
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(limit == 0x1.fff2e48e9p-1);
    EXPECT_TRUE(0.999900000001 < limit);
#else
    EXPECT_TRUE(limit == 0x1.fff2e4p-1f);
#endif
    // A second normalization of -ray.d changes the reverse PDF by one ULP.
    {
        PbrtDisk disk = pbrt_disk_make(xf_identity(), false, 4, 2, 0, 360);
        Ray in = ray_make(vec3(0, 0, 0), v3_norm(vec3(1, 1, 42)), 0, 7);
        PbrtShapeSampleContext ctx = {};
        SurfaceInteraction hit = {};
        Float t;
        EXPECT_TRUE(pbrt_disk_intersect(&disk, in, PBRT_INF, nullptr, nullptr, -1, 0, &hit, &t));
        Vec3f wo = hit.wo;
        wf_prepare_surface_hit(&hit, ray_make(in.o, in.d, 0, -1));
        EXPECT_TRUE(hit.wo.z == wo.z);
        wf_prepare_surface_hit(&hit, in);
        EXPECT_TRUE(hit.medium_inside == 7 && hit.medium_outside == 7);
        Float pdf = pbrt_disk_pdf_from_ctx(&disk, &ctx, v3_neg(hit.wo));
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(pdf == 0x1.4680fa180ece5p+0);
#else
        EXPECT_TRUE(pdf == 0x1.4680fap+0f);
#endif
    }

    // The squared lengths underflow or overflow at the extremes.
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float distances[] = {0x1p-600, 8, 0x1p600};
    const Float maj = 6;
#else
    const Float distances[] = {0x1p-80f, 8, 0x1p80f};
    const Float maj = 25;
#endif
    const Vec3f o = vec3(0, 0, 0);
    for (i32 i = 0; i < 3; ++i) {
        Vec3f d = vec3(0, distances[i], 0);
        EXPECT_TRUE(wf_shadow_boundary_parameter(o, d, v3_scale(d, 0.5)) == 0.5);
        EXPECT_TRUE(wf_shadow_boundary_parameter(o, d, o) == 0);
        EXPECT_TRUE(wf_shadow_boundary_parameter(o, o, d) == 0);
    }
    SurfaceInteraction si = {
        .p = vec3(1, 2, 3), .p_err = vec3(0, 0, PBRT_F(0.125)), .n = vec3(0, 0, 1),
        .medium_inside = 4, .medium_outside = 4,
    };
    Vec3f target = vec3(2, 2, PBRT_F(3.0625));
    Ray ray = wf_shadow_continue(&si, target, PBRT_F(0.5), 7);
    EXPECT_TRUE(ray.o.z > target.z && ray.d.z == PBRT_F(0.0625));
    EXPECT_TRUE(ray.time == PBRT_F(0.5) && ray.medium_id == 7);
    si.medium_inside = 3;
    EXPECT_TRUE(wf_shadow_continue(&si, target, 0, 7).medium_id == 4);
    EXPECT_TRUE(wf_shadow_continue(&si, o, 0, 7).medium_id == 3);
    // Direct division is one ulp above multiplication by 1/maj.
    Float u = PBRT_F(5.0) * (PBRT_F(1.0) / maj);
    EXPECT_TRUE(wf_sample_medium_mode(5, 0, maj, u) == 0);
    EXPECT_TRUE(wf_sample_medium_mode(0, 5, maj, u) == 1);
    EXPECT_TRUE(wf_sample_medium_mode(1, 3, 4, 1) == 1);
    SampledSpectrum tiny = spec_splat(PBRT_MIN_NORMAL);
    SampledSpectrum weight = pbrt_medium_weight(tiny, spec_splat(1), PBRT_MIN_NORMAL);
    SampledSpectrum beta = tiny * weight;
    for (i32 i = 0; i < 4; ++i) EXPECT_TRUE(beta[i] == PBRT_MIN_NORMAL);
}

static void test_subsurface_dimensions(void) {
    EXPECT_TRUE(wf_sample_dim_base(2, false) == 20);
    EXPECT_TRUE(wf_sample_dim_base(2, true) == 26);
    PbrtSamplerKind kinds[] = {PBRT_SAMPLER_SOBOL, PBRT_SAMPLER_INDEPENDENT};
    for (usize i = 0; i < sizeof(kinds) / sizeof(kinds[0]); ++i) {
        PbrtSampler sampler;
        pbrt_sampler_init(&sampler, kinds[i], 8, pt2i(16, 16), PBRT_RAND_FAST_OWEN, 7);
        Point2i pixel = pt2i(5, 9);
        WfSssSamples ss = wf_gen_sss_samples(&sampler, pixel, 3, 2);
        Float next = pbrt_sampler_get_1d(&sampler);
        pbrt_sampler_start_pixel(&sampler, pixel, 3, 26);
        EXPECT_TRUE(ss.bounce.direct_uc == pbrt_sampler_get_1d(&sampler));
        Vec2f direct = pbrt_sampler_get_2d(&sampler);
        EXPECT_TRUE(ss.bounce.direct_u.x == direct.x && ss.bounce.direct_u.y == direct.y);
        EXPECT_TRUE(ss.bounce.indirect_uc == pbrt_sampler_get_1d(&sampler));
        Vec2f indirect = pbrt_sampler_get_2d(&sampler);
        EXPECT_TRUE(ss.bounce.indirect_u.x == indirect.x && ss.bounce.indirect_u.y == indirect.y);
        EXPECT_TRUE(ss.bounce.indirect_rr == pbrt_sampler_get_1d(&sampler));
        EXPECT_TRUE(ss.probe_uc == pbrt_sampler_get_1d(&sampler));
        Vec2f probe = pbrt_sampler_get_2d(&sampler);
        EXPECT_TRUE(ss.probe_u.x == probe.x && ss.probe_u.y == probe.y);
        pbrt_sampler_start_pixel(&sampler, pixel, 3, wf_sample_dim_base(3, true));
        EXPECT_TRUE(next == pbrt_sampler_get_1d(&sampler));
        pbrt_sampler_destroy(&sampler);
    }
}

static void test_signed_filter_batch(void) {
    PbrtRGBPixel dst = {};
    PbrtFilmTilePixel pixel = pbrt_tile_pixel_load(&dst);
    pbrt_tile_pixel_add(&pixel, vec3(2, 1, 4), 1, PBRT_INF);
    pbrt_tile_pixel_add(&pixel, vec3(1, 2, 1), -1, PBRT_INF);
    pbrt_tile_pixel_store_exclusive(&dst, &pixel);
    pixel = pbrt_tile_pixel_load(&dst);
    EXPECT_TRUE(pixel.weight_sum == 0 && pixel.rgb_sum[0] == 1);
    EXPECT_TRUE(pixel.rgb_sum[1] == -1 && pixel.rgb_sum[2] == 3);

    // Grouping this pair separately would preserve the first red sample.
    Vec3f bright = vec3(0x1p54f, 0, 0);
    pbrt_tile_pixel_add(&pixel, bright, 1, PBRT_INF);
    pbrt_tile_pixel_add(&pixel, bright, -1, PBRT_INF);
    pbrt_tile_pixel_store_exclusive(&dst, &pixel);
    pixel = pbrt_tile_pixel_load(&dst);
    EXPECT_TRUE(pixel.rgb_sum[0] == 0 && pixel.rgb_sum[1] == -1 && pixel.rgb_sum[2] == 3);
}

static void test_wavefront_mix_footprint(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "Camera \"orthographic\"\n"
        "WorldBegin\n"
        "Texture \"mask\" \"float\" \"checkerboard\" \"float tex1\" 0 \"float tex2\" 4\n"
        "MakeNamedMaterial \"empty\" \"string type\" \"interface\"\n"
        "MakeNamedMaterial \"solid\" \"string type\" \"diffuse\"\n"
        "MakeNamedMaterial \"inner\" \"string type\" \"mix\" \"string materials\" [\"empty\" \"solid\"] \"texture amount\" \"mask\"\n"
        "Material \"mix\" \"string materials\" [\"empty\" \"inner\"] \"float amount\" 1\n"
        "Shape \"disk\"\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    bool parsed = pbrt_scene_build_string(src, sizeof(src) - 1, "mix.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(parsed);
    if (!parsed) return;

    /* Point sampling selects the interface; the filtered checker selects
     * diffuse. Neither the outer constant nor the shading frame sets the footprint. */
    i32 outer = scene.materials.n_materials - 1;
    SurfaceInteraction si = {};
    si.p = vec3(0, 0, 2);
    si.wo = vec3(0, 0, -1);
    si.n = vec3(0, 0, 1);
    si.dpdu = vec3(.0625f, 0, 0);
    si.dpdv = vec3(0, .0625f, 0);
    si.uv = vec2(.25f, .25f);
    si.shading.n = vec3(1, 0, 0);
    si.shading.dpdu = vec3(0, 128, 0);
    si.shading.dpdv = vec3(0, 0, 128);
    for (int force = 0; force < 2; ++force) {
        scene.force_diffuse = force != 0;
        si.material_id = outer;
        EXPECT_EQ_I64(wf_resolve_material(&scene, &si, .5f), PBRT_MAT_DIFFUSE);
        EXPECT_TRUE(si.dudx == 2 && si.dvdy == -2);
        si.material_id = outer;
        EXPECT_EQ_I64(wf_resolve_material(&scene, &si, 0), PBRT_MAT_NONE);
        EXPECT_TRUE(si.dudx == 0 && si.dvdy == 0);
    }
    pbrt_scene_destroy(&scene);
}

static void test_wavefront_camera_footprint(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 24 \"integer yresolution\" 16\n"
        "LookAt 0 1.6 -5 0 0.95 0.5 0 1 0\nCamera \"perspective\" \"float fov\" 36\nWorldBegin\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    bool parsed = pbrt_scene_build_string(src, sizeof(src) - 1, "footprint.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(parsed);
    if (!parsed) return;

    // v4 CameraBase::Approximate_dp_dxy at four samples per pixel.
    SurfaceInteraction si = {};
    si.p = vec3(-210.625f, -157, -305);
    si.n = vec3(.125f, -.5f, 1);
    si.dpdu = vec3(1, 0, 0);
    si.dpdv = vec3(0, 1, 0);
    si.time = 0.5f;
    pbrt_si_approximate_differentials(&si, &scene.camera, 0.5f);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(si.dpdx.x == -8.353792184900572 && si.dpdy.y == -8.463990137591065);
#else
    EXPECT_TRUE(si.dpdx.x == -8.353791236877441f && si.dpdy.y == -8.46401596069336f);
#endif
    EXPECT_TRUE(si.dudx == si.dpdx.x && si.dvdy == si.dpdy.y);
    Float dx = si.dudx, dy = si.dvdy;
    pbrt_si_approximate_differentials(&si, &scene.camera, 1);
    EXPECT_TRUE(si.dudx == 2 * dx && si.dvdy == 2 * dy);
    scene.camera.render_from_camera = pbrt_anim_xf_static(xf_identity());
    si.p = vec3(0, 0, 0);
    pbrt_si_approximate_differentials(&si, &scene.camera, 1);
    EXPECT_TRUE(v3_len_sq(si.dpdx) == 0 && v3_len_sq(si.dpdy) == 0);
    pbrt_scene_destroy(&scene);
}

static void test_wavefront_camera_sample(void) {
    PbrtFilter filter = {};
    pbrt_filter_init_gaussian(&filter, vec2(1.5, 1.5), PBRT_F(0.5));
    PbrtSampler sampler;
    pbrt_sampler_init(&sampler, PBRT_SAMPLER_SOBOL, 32, pt2i(24, 16), PBRT_RAND_FAST_OWEN, 11);
    /* media/scatter, first sample whose rounded ray changes the medium seed. */
    Point2i pixel = pt2i(4, 0);
    i32 index = sizeof(Float) == 4 ? 7 : 29;
    pbrt_sampler_start_pixel(&sampler, pixel, index, 0);
    (void)pbrt_sampler_get_1d(&sampler);
    PbrtFilterSample fs = pbrt_filter_sample(&filter, pbrt_sampler_get_pixel_2d(&sampler));
    Float time = pbrt_sampler_get_1d(&sampler);
    Vec2f lens = pbrt_sampler_get_2d(&sampler);
    Float next = pbrt_sampler_get_1d(&sampler);
    Float px = (PBRT_F(4.0) + fs.p.x) + PBRT_F(0.5);
    EXPECT_TRUE(px != PBRT_F(4.5) + fs.p.x);
    for (i32 off = 0; off < 2; ++off) {
        pbrt_sampler_start_pixel(&sampler, pixel, index, 0);
        (void)pbrt_sampler_get_1d(&sampler);
        PbrtCameraSample cs = pbrt_get_camera_sample(&filter, &sampler, pixel, off != 0);
        EXPECT_TRUE(cs.p_film.x == (off ? PBRT_F(4.5) : px));
        EXPECT_TRUE(cs.p_film.y == (off ? PBRT_F(0.5) : fs.p.y + PBRT_F(0.5)));
        EXPECT_TRUE(cs.time == (off ? PBRT_F(0.5) : time));
        EXPECT_TRUE(cs.p_lens.x == (off ? PBRT_F(0.5) : lens.x));
        EXPECT_TRUE(cs.p_lens.y == (off ? PBRT_F(0.5) : lens.y));
        EXPECT_TRUE(cs.filter_weight == (off ? PBRT_F(1.0) : fs.weight));
        EXPECT_TRUE(pbrt_sampler_get_1d(&sampler) == next);
    }
    pbrt_sampler_destroy(&sampler);
    pbrt_filter_destroy(&filter);
}

static void test_wavefront_seeds(void) {
    Point2i pixel = {5, 7};
    u64 path = wf_medium_path_seed(pixel, 3, 1, 11);
    EXPECT_TRUE(wf_medium_path_seed((Point2i){-17, 9}, 117, 3, -7) ==
                10615658774624131495ULL);
    EXPECT_TRUE(path == wf_medium_path_seed(pixel, 3, 1, 11));
    EXPECT_TRUE(path != wf_medium_path_seed((Point2i){6, 7}, 3, 1, 11));
    EXPECT_TRUE(path != wf_medium_path_seed(pixel, 4, 1, 11));
    EXPECT_TRUE(path != wf_medium_path_seed(pixel, 3, 2, 11));
    EXPECT_TRUE(path != wf_medium_path_seed(pixel, 3, 1, 12));
    // v4 Hash(o, tMax), Hash(o) and Hash(d). Signed zero is part of the ray.
    Vec3f o = {1.25, -0.0, -3.5}, d = {-0.75, 0.5, 0.25};
    u64 medium = wf_hash_ray_seed(o, 9.125);
    u64 shadow = wf_hash_vec_seed(o);
    u64 direction = wf_hash_vec_seed(d);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(medium == 0x31f392ebab40b227ULL);
    EXPECT_TRUE(shadow == 0x7c26e92feb2ee593ULL);
    EXPECT_TRUE(direction == 0xae3142605a676da3ULL);
#else
    EXPECT_TRUE(medium == 0xda322d0622415610ULL);
    EXPECT_TRUE(shadow == 0x6111707d18ca8fe3ULL);
    EXPECT_TRUE(direction == 0xd3ae0236adeafd1fULL);
#endif
    // Five free-flight draws for a non-unit direction, signed zero and
    // a finite hit distance. The first two are the distance and mode.
    path = wf_medium_path_seed((Point2i){10, 31}, 19, 2, -7);
    PbrtRNG rng = pbrt_rng_make(wf_hash_ray_seed(vec3(1, -2, 0.5), 4),
                                wf_hash_vec_seed(vec3(0.5, -0.0, -1)) ^ path);
#ifdef PBRT_FLOAT_AS_DOUBLE
    const FloatBits expected[] = {4601642712434184122ULL, 4606142951142690959ULL,
                                  4606798747549317419ULL, 4598361951928325813ULL,
                                  4606446741632240495ULL};
#else
    const FloatBits expected[] = {1062331104, 1026828124, 1060687156, 1043908202, 1064977629};
#endif
    for (i32 i = 0; i < 5; ++i) EXPECT_TRUE(Float_to_bits(pbrt_rng_float(&rng)) == expected[i]);
}

static void test_rng_dimension_restart(void) {
    static const i32 dimensions[] = {1, 5, 6, 13, 16, 20, 26};
    const Point2i pixel = pt2i(13, 9);
    const i32 seed = 37;
    for (int mode = 0; mode < 3; ++mode) {
        PbrtSampler sampler;
        if (mode == 0)
            pbrt_sampler_init(&sampler, PBRT_SAMPLER_INDEPENDENT, 16, pt2i(32, 32), PBRT_RAND_NONE, seed);
        else
            pbrt_sampler_init_stratified(&sampler, 4, 4, mode == 1, seed);
        for (i32 index = 0; index < 16; index += 5) {
            if (mode == 0) {
                u64 seq = pbrt_hash_i32_3(pixel.x, pixel.y, seed);
                PbrtRNG rng;
                pbrt_rng_set_sequence(&rng, seq, pbrt_mix_bits(seq));
                pbrt_rng_advance(&rng, (i64)index * 65536LL);
                pbrt_sampler_start_pixel(&sampler, pixel, index, 0);
                EXPECT_TRUE(pbrt_sampler_get_1d(&sampler) == pbrt_rng_float(&rng));
            }
            for (usize i = 0; i < ARRAY_LEN(dimensions); ++i) {
                const i32 dim = dimensions[i];
                pbrt_sampler_start_pixel(&sampler, pixel, index, 0);
                for (i32 j = 0; j < dim; ++j)
                    (void)pbrt_sampler_get_1d(&sampler);
                Float uc = pbrt_sampler_get_1d(&sampler);
                Vec2f u = pbrt_sampler_get_2d(&sampler);
                pbrt_sampler_start_pixel(&sampler, pixel, index, dim);
                EXPECT_TRUE(pbrt_sampler_get_1d(&sampler) == uc);
                Vec2f actual = pbrt_sampler_get_2d(&sampler);
                EXPECT_TRUE(actual.x == u.x && actual.y == u.y);
            }
        }
        pbrt_sampler_destroy(&sampler);
    }
}

static void test_sobol_medium_wavefront_parity(void) {
    /* 1. Deterministic bit-exact Sobol init/clone/wf_sampler_seek_cached check */
    static const PbrtRandomizeStrategy k_rands[] = {
        PBRT_RAND_FAST_OWEN, PBRT_RAND_NONE, PBRT_RAND_OWEN
    };
    static const i32 k_seeds[] = { 0, 7 };
    static const Point2i k_pts[] = { {0, 0}, {13, 29}, {63, 41}, {7, 5} };
    static const i32 k_dims[] = { 2, 7, 8, 9, 15, 16, 23, 24, 32 };
    Point2i res = { 64, 64 };

    for (usize ri = 0; ri < ARRAY_LEN(k_rands); ++ri) {
        for (usize si = 0; si < ARRAY_LEN(k_seeds); ++si) {
            PbrtSampler uncloned = {}, base = {}, cloned = {}, ref = {};
            pbrt_sampler_init(&uncloned, PBRT_SAMPLER_SOBOL, 16, res, k_rands[ri], k_seeds[si]);
            EXPECT_EQ_I64(uncloned.sobol_index, -1);
            EXPECT_EQ_I64(uncloned.sobol_block, -1);

            pbrt_sampler_init(&base, PBRT_SAMPLER_SOBOL, 16, res, k_rands[ri], k_seeds[si]);
            EXPECT_EQ_I64(base.sobol_index, -1);
            EXPECT_EQ_I64(base.sobol_block, -1);
            pbrt_sampler_start_pixel(&base, pt2i(13, 29), 7, 2);
            (void)pbrt_sampler_get_1d(&base);
            pbrt_sampler_clone(&cloned, &base);
            EXPECT_EQ_I64(cloned.sobol_index, -1);
            EXPECT_EQ_I64(cloned.sobol_block, -1);

            pbrt_sampler_init(&ref, PBRT_SAMPLER_SOBOL, 16, res, k_rands[ri], k_seeds[si]);

            for (usize pi = 0; pi < ARRAY_LEN(k_pts); ++pi) {
                for (i32 s = 0; s < 16; s += 5) {
                    pbrt_sampler_start_pixel(&ref, k_pts[pi], s, 2);
                    u64 saved = (u64)ref.sobol_index;
                    for (usize di = 0; di < ARRAY_LEN(k_dims); ++di) {
                        i32 d = k_dims[di];
                        pbrt_sampler_start_pixel(&ref, k_pts[pi], s, d);
                        pbrt_wf_sampler_seek_cached(&uncloned, k_pts[pi], s, saved, d);
                        pbrt_wf_sampler_seek_cached(&cloned, k_pts[pi], s, saved, d);

                        Float r1 = pbrt_sampler_get_1d(&ref);
                        Float u1 = pbrt_sampler_get_1d(&uncloned);
                        Float c1 = pbrt_sampler_get_1d(&cloned);
                        EXPECT_TRUE(memcmp(&u1, &r1, sizeof(Float)) == 0);
                        EXPECT_TRUE(memcmp(&c1, &r1, sizeof(Float)) == 0);

                        Vec2f r2 = pbrt_sampler_get_2d(&ref);
                        Vec2f u2 = pbrt_sampler_get_2d(&uncloned);
                        Vec2f c2 = pbrt_sampler_get_2d(&cloned);
                        EXPECT_TRUE(memcmp(&u2, &r2, sizeof(Vec2f)) == 0);
                        EXPECT_TRUE(memcmp(&c2, &r2, sizeof(Vec2f)) == 0);
                    }
                }
            }
            pbrt_sampler_destroy(&ref);
            pbrt_sampler_destroy(&cloned);
            pbrt_sampler_destroy(&base);
            pbrt_sampler_destroy(&uncloned);
        }
    }

    /* 2. Low-variance multi-bounce volumetric Sobol parity (CPU volpath vs wavefront) */
    static const char *const k_scene =
        "LookAt 0 0 6  0 0 0  0 1 0\n"
        "Camera \"perspective\" \"float fov\" 30\n"
        "Sampler \"sobol\" \"integer pixelsamples\" 64\n"
        "Integrator \"volpath\" \"integer maxdepth\" 10\n"
        "Film \"rgb\" \"integer xresolution\" 48 \"integer yresolution\" 36\n"
        "WorldBegin\n"
        "LightSource \"infinite\" \"rgb L\" [ 0.15 0.18 0.25 ]\n"
        "LightSource \"distant\" \"point3 to\" [ -0.5 -0.7 -0.3 ] \"rgb L\" [ 2.0 1.9 1.8 ]\n"
        "MakeNamedMedium \"cloud\" \"string type\" \"homogeneous\"\n"
        "  \"rgb sigma_a\" [ 0.02 0.02 0.02 ] \"rgb sigma_s\" [ 1.8 1.8 1.8 ] \"float g\" 0.65\n"
        "AttributeBegin\n"
        "  Material \"interface\"\n"
        "  MediumInterface \"cloud\" \"\"\n"
        "  Shape \"sphere\" \"float radius\" 2.2\n"
        "AttributeEnd\n";

    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene sc_cpu = {}, sc_wf = {};
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_scene_build_string(k_scene, strlen(k_scene), "sobol_med_cpu.pbrt", &opts, &sc_cpu, &err));
    EXPECT_TRUE(pbrt_scene_build_string(k_scene, strlen(k_scene), "sobol_med_wf.pbrt", &opts, &sc_wf, &err));

    PbrtRenderStats rs_cpu = {}, rs_wf = {};
    pbrt_integrate_volpath(&sc_cpu, &opts, &rs_cpu);
    pbrt_integrate_wavefront(&sc_wf, &opts, &rs_wf);

    FilmStats fc = compute_film_stats(&sc_cpu.film, rs_cpu.splat_scale);
    FilmStats fw = compute_film_stats(&sc_wf.film, rs_wf.splat_scale);
    f64 rel = max_rel_err_rgb(fw.mean_r, fw.mean_g, fw.mean_b, fc.mean_r, fc.mean_g, fc.mean_b);
    c_printf("    sobol medium (48x36 spp=64 md=10) | cpu=(%.5f, %.5f, %.5f) wf=(%.5f, %.5f, %.5f) rel=%.3f%%\n",
             fc.mean_r, fc.mean_g, fc.mean_b, fw.mean_r, fw.mean_g, fw.mean_b, rel * 100.0);

    EXPECT_EQ_I64(fc.nan_count, 0);
    EXPECT_EQ_I64(fc.inf_count, 0);
    EXPECT_EQ_I64(fw.nan_count, 0);
    EXPECT_EQ_I64(fw.inf_count, 0);
    EXPECT_TRUE(rel < 0.025);

    pbrt_scene_destroy(&sc_cpu);
    pbrt_scene_destroy(&sc_wf);
}

static void test_iss39_null_and_difftrans(void) {
    /* 1. 70 null interface planes + diffuse wall (maxdepth 2) */
    char *p70 = (char *)sys_alloc(16384);
    usize off = 0;
    off += (usize)c_snprintf(
        p70 + off, 16384 - off,
        "LookAt 0 0 -80  0 0 0  0 1 0\n"
        "Camera \"perspective\" \"float fov\" 20\n"
        "Sampler \"independent\" \"integer pixelsamples\" 16\n"
        "Integrator \"volpath\" \"integer maxdepth\" 2\n"
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
        "WorldBegin\n"
        "LightSource \"infinite\" \"spectrum L\" [300 1 800 1]\n"
        "Material \"interface\"\n");
    for (i32 i = 0; i < 70; ++i) {
        f64 z = -71.0 + (f64)i;
        off += (usize)c_snprintf(
            p70 + off, 16384 - off,
            "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] "
            "\"point3 P\" [-50 -50 %.1f  50 -50 %.1f  50 50 %.1f  -50 50 %.1f]\n",
            z, z, z, z);
    }
    off += (usize)c_snprintf(
        p70 + off, 16384 - off,
        "Material \"diffuse\" \"spectrum reflectance\" [300 0.8 800 0.8]\n"
        "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] "
        "\"point3 P\" [-50 -50 0  50 -50 0  50 50 0  -50 50 0]\n");

    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene sc_cpu = {}, sc_wf = {};
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_scene_build_string(p70, off, "iss39_p70_cpu.pbrt", &opts, &sc_cpu, &err));
    EXPECT_TRUE(pbrt_scene_build_string(p70, off, "iss39_p70_wf.pbrt", &opts, &sc_wf, &err));
    PbrtRenderStats rs_cpu = {}, rs_wf = {};
    pbrt_integrate_volpath(&sc_cpu, &opts, &rs_cpu);
    pbrt_integrate_wavefront(&sc_wf, &opts, &rs_wf);
    FilmStats fc = compute_film_stats(&sc_cpu.film, rs_cpu.splat_scale);
    FilmStats fw = compute_film_stats(&sc_wf.film, rs_wf.splat_scale);
    f64 r_cpu = (fc.mean_r + fc.mean_g + fc.mean_b) / 3.0;
    f64 r_wf = (fw.mean_r + fw.mean_g + fw.mean_b) / 3.0;
    EXPECT_EQ_I64(fc.nan_count + fc.inf_count + fw.nan_count + fw.inf_count, 0);
    EXPECT_TRUE(r_cpu > 0.1);
    EXPECT_TRUE(c_fabs(r_wf / r_cpu - 1.0) < 0.05);
    pbrt_scene_destroy(&sc_cpu);
    pbrt_scene_destroy(&sc_wf);
    sys_free(p70);

    /* 2. 64 null planes + scattering medium sphere + pure red light (maxdepth 1) */
    char *p64 = (char *)sys_alloc(16384);
    for (i32 spp = 1; spp <= 2; ++spp) {
        off = 0;
        off += (usize)c_snprintf(
            p64 + off, 16384 - off,
            "LookAt 0 0 -75  0 0 0  0 1 0\n"
            "Camera \"perspective\" \"float fov\" 1.5\n"
            "Sampler \"independent\" \"integer pixelsamples\" %d\n"
            "Integrator \"volpath\" \"integer maxdepth\" 1\n"
            "Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\n"
            "WorldBegin\n"
            "LightSource \"point\" \"point3 from\" [0 0 -2] \"rgb I\" [50 0 0]\n"
            "Material \"interface\"\n",
            spp);
        for (i32 i = 0; i < 64; ++i) {
            f64 z = -66.0 + (f64)i;
            off += (usize)c_snprintf(
                p64 + off, 16384 - off,
                "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] "
                "\"point3 P\" [-50 -50 %.1f  50 -50 %.1f  50 50 %.1f  -50 50 %.1f]\n",
                z, z, z, z);
        }
        off += (usize)c_snprintf(
            p64 + off, 16384 - off,
            "MakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] \"spectrum sigma_s\" [300 0.5 800 0.5]\n"
            "MediumInterface \"m\" \"\"\n"
            "Shape \"sphere\" \"float radius\" 1.5\n");
        sc_cpu = (PbrtScene){};
        sc_wf = (PbrtScene){};
        EXPECT_TRUE(pbrt_scene_build_string(p64, off, "iss39_m64_cpu.pbrt", &opts, &sc_cpu, &err));
        EXPECT_TRUE(pbrt_scene_build_string(p64, off, "iss39_m64_wf.pbrt", &opts, &sc_wf, &err));
        rs_cpu = (PbrtRenderStats){};
        rs_wf = (PbrtRenderStats){};
        pbrt_integrate_volpath(&sc_cpu, &opts, &rs_cpu);
        pbrt_integrate_wavefront(&sc_wf, &opts, &rs_wf);
        fc = compute_film_stats(&sc_cpu.film, rs_cpu.splat_scale);
        fw = compute_film_stats(&sc_wf.film, rs_wf.splat_scale);
        EXPECT_EQ_I64(fc.nan_count + fc.inf_count + fw.nan_count + fw.inf_count, 0);
        EXPECT_TRUE(fc.mean_r > 0.3);
        EXPECT_TRUE(fw.mean_r > 0.3);
        EXPECT_TRUE(c_fabs(fw.mean_g) < 0.05 * fw.mean_r && c_fabs(fw.mean_b) < 0.05 * fw.mean_r);
        pbrt_scene_destroy(&sc_cpu);
        pbrt_scene_destroy(&sc_wf);
    }
    sys_free(p64);

    /* 3. High-coordinate DiffuseTransmission offset-sign discriminator (z_render == 100, maxdepth 1) */
    const Float d = pbrt_gamma(7) * PBRT_F(100.0);
    const Float z_light = PBRT_F(100.0) + PBRT_F(0.5) * d;
    const Float emit_i = PBRT_F(2.0) / d;
    char dt_buf[2048];
    const char *cases[2][2] = { {"0", "0.8"}, {"0.05", "0.8"} };
    for (i32 ci = 0; ci < 2; ++ci) {
        usize n = (usize)c_snprintf(
            dt_buf, sizeof(dt_buf),
            "LookAt 0 0 0  0 0 100  0 1 0\n"
            "Camera \"perspective\" \"float fov\" 0.2\n"
            "Sampler \"independent\" \"integer pixelsamples\" 16\n"
            "Integrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\n"
            "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
            "PixelFilter \"box\"\n"
            "WorldBegin\n"
            "LightSource \"point\" \"point3 from\" [0.5 0 %.17g] \"spectrum I\" [300 1 800 1] \"float scale\" %.17g\n"
            "Material \"diffusetransmission\" \"spectrum reflectance\" [300 %s 800 %s] \"spectrum transmittance\" [300 %s 800 %s]\n"
            "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3]\n"
            "  \"point3 P\" [-0.2 -0.2 100  0.2 -0.2 100  0.2 0.2 100  -0.2 0.2 100]\n",
            (f64)z_light, (f64)emit_i,
            cases[ci][0], cases[ci][0], cases[ci][1], cases[ci][1]);
        sc_cpu = (PbrtScene){};
        sc_wf = (PbrtScene){};
        EXPECT_TRUE(pbrt_scene_build_string(dt_buf, n, "iss39_dt_cpu.pbrt", &opts, &sc_cpu, &err));
        EXPECT_TRUE(pbrt_scene_build_string(dt_buf, n, "iss39_dt_wf.pbrt", &opts, &sc_wf, &err));
        EXPECT_TRUE(sc_cpu.n_lights > 0 && sc_wf.n_lights > 0);
        sc_cpu.lights[0].render_from_light = xf_translate((Vec3f){ PBRT_F(0.5), PBRT_F(0.0), z_light });
        sc_wf.lights[0].render_from_light  = xf_translate((Vec3f){ PBRT_F(0.5), PBRT_F(0.0), z_light });
        rs_cpu = (PbrtRenderStats){};
        rs_wf = (PbrtRenderStats){};
        pbrt_integrate_volpath(&sc_cpu, &opts, &rs_cpu);
        pbrt_integrate_wavefront(&sc_wf, &opts, &rs_wf);
        fc = compute_film_stats(&sc_cpu.film, rs_cpu.splat_scale);
        fw = compute_film_stats(&sc_wf.film, rs_wf.splat_scale);
        f64 mc = (fc.mean_r + fc.mean_g + fc.mean_b) / 3.0;
        f64 mw = (fw.mean_r + fw.mean_g + fw.mean_b) / 3.0;
        EXPECT_EQ_I64(fc.nan_count + fc.inf_count + fw.nan_count + fw.inf_count, 0);
        if (ci == 0) {
            EXPECT_TRUE(mc < 1e-6);
            EXPECT_TRUE(mw < 1e-6);
        } else {
            EXPECT_TRUE(mc > 0.2);
            EXPECT_TRUE(c_fabs(mw / mc - 1.0) < 0.05);
        }
        pbrt_scene_destroy(&sc_cpu);
        pbrt_scene_destroy(&sc_wf);
    }
}

int c_main(int argc, char **argv) {
    const char *filter = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : nullptr;
    sys_parallel_init(0);

    c_printf("=== P5-D C23 CPU Tiled Wavefront Integrator Test Suite (%d threads) ===\n",
             sys_parallel_nthreads());

    if (!filter || c_streq(filter, "sss_dimensions"))
        TEST_RUN(subsurface_dimensions);
    if (!filter || c_streq(filter, "signed_batch"))
        TEST_RUN(signed_filter_batch);
    if (!filter || c_streq(filter, "mix_footprint"))
        TEST_RUN(wavefront_mix_footprint);
    if (!filter || c_streq(filter, "camera_sample")) {
        TEST_RUN(wavefront_camera_footprint);
        TEST_RUN(wavefront_camera_sample);
    }
    if (!filter || c_streq(filter, "seeds"))
        TEST_RUN(wavefront_seeds);
    if (!filter || c_streq(filter, "medium_weights"))
        TEST_RUN(wavefront_medium_weights);
    if (!filter || c_streq(filter, "medium_position"))
        TEST_RUN(wavefront_medium_position);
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
    if (!filter || c_streq(filter, "dimensions"))
        TEST_RUN(rng_dimension_restart);
    if (!filter || c_streq(filter, "sobolmed"))
        TEST_RUN(sobol_medium_wavefront_parity);
    if (!filter || c_streq(filter, "iss39"))
        TEST_RUN(iss39_null_and_difftrans);
    if (!filter || c_streq(filter, "bmw"))
        TEST_RUN(bmw_m6_smoke);

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    sys_parallel_cleanup();
    return g_test_failed == 0 ? 0 : 1;
}
