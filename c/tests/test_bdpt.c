/*
 * tests/test_bdpt.c — Zero-CRT C23 BDPT, LightPath & MLT Parity Test Suite
 *
 * Tests:
 *   1. Synthetic Cornell box: BDPT vs LightPath vs MLT mean RGB parity (< 2%), 0 NaNs/Infs.
 *   2. #552 / #347 test: glossy/diffuse scene with heavy t==1 splat contribution:
 *        2a. BDPT spp=16 vs spp=64 mean RGB invariance (< 2%).
 *        2b. BDPT full-frame vs 4x crop-window [0.25..0.75]^2 mean RGB invariance (< 2%).
 *   3. #385 Veach CorrectShadingNormal regression tests (exact pbrt-v4 ShadingNormalAdjoint):
 *        3a. 1-bounce tilted shading-normal floor lit by area light (BDPT vs LightPath vs MLT).
 *        3b. 2-bounce indirect lighting via tilted shading-normal reflector wall onto flat floor
 *            (tests RandomWalk Importance bounce + ConnectBDPT s>=2,t>=2 + LightPath bounce).
 *   4. Participating media + transparent "interface" + infinite light + dispersive glass + regularize:
 *      0 NaNs/Infs, positive finite radiance across BDPT and MLT.
 */
#include "integrators/bdpt_internal.h"
#include "integrators/integrator.h"
#include "scene/scene.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

typedef struct FilmStats {
    f64 mean_r;
    f64 mean_g;
    f64 mean_b;
    f64 mean_rgb;
    i64 bad_count;
    i64 n_pixels;
} FilmStats;

static FilmStats compute_film_stats(const PbrtFilm *film, Bounds2i rect, f32 splat_scale) {
    FilmStats st = {};
    Bounds2i r = bounds2i_intersect(rect, film->pixel_bounds);
    for (i32 y = r.pmin.y; y < r.pmax.y; ++y) {
        for (i32 x = r.pmin.x; x < r.pmax.x; ++x) {
            Vec3f c = pbrt_film_get_pixel_rgb(film, pt2i(x, y), splat_scale);
            if (!c_isfinitef(c.x) || !c_isfinitef(c.y) || !c_isfinitef(c.z)) {
                ++st.bad_count;
                continue;
            }
            st.mean_r += (f64)c.x;
            st.mean_g += (f64)c.y;
            st.mean_b += (f64)c.z;
            ++st.n_pixels;
        }
    }
    if (st.n_pixels > 0) {
        st.mean_r /= (f64)st.n_pixels;
        st.mean_g /= (f64)st.n_pixels;
        st.mean_b /= (f64)st.n_pixels;
        st.mean_rgb = (st.mean_r + st.mean_g + st.mean_b) / 3.0;
    }
    return st;
}

static f64 rel_diff(f64 a, f64 b) {
    f64 denom = f64_max(c_fabs(a), c_fabs(b));
    if (denom < 1e-12) return 0.0;
    return c_fabs(a - b) / denom;
}

/* ============================================================================
 * 1. Synthetic Cornell Box: BDPT vs LightPath vs MLT Parity
 * ============================================================================ */

static const char CORNELL_BOX_PBRT[] =
    "Integrator \"bdpt\" \"integer maxdepth\" 5\n"
    "Sampler \"independent\" \"integer pixelsamples\" 64\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 48 \"integer yresolution\" 48 \"string filename\" \"cornell.exr\"\n"
    "LookAt 0 1 -3.4   0 1 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 42\n"
    "\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"white\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n"
    "MakeNamedMaterial \"red\"   \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.65 0.08 0.08 ]\n"
    "MakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.12 0.52 0.15 ]\n"
    "MakeNamedMaterial \"boxm\"  \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.60 0.55 0.45 ]\n"
    "MakeNamedMaterial \"lmat\"  \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.0 0.0 0.0 ]\n"
    "\n"
    "# Floor (y = 0, n = +y)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 0 -1  1 0 -1  1 0 1  -1 0 1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Ceiling (y = 2, n = -y)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 2 -1  1 2 -1  1 2 1  -1 2 1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# Back wall (z = 1, n = -z)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 0 1  1 0 1  1 2 1  -1 2 1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Left wall (x = -1, n = +x) - red\n"
    "AttributeBegin\n"
    "  NamedMaterial \"red\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 0 -1  -1 0 1  -1 2 1  -1 2 -1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Right wall (x = +1, n = -x) - green\n"
    "AttributeBegin\n"
    "  NamedMaterial \"green\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ 1 0 -1  1 0 1  1 2 1  1 2 -1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# Inner sphere\n"
    "AttributeBegin\n"
    "  Translate -0.25 0.42 0.15\n"
    "  NamedMaterial \"boxm\"\n"
    "  Shape \"sphere\" \"float radius\" 0.42\n"
    "AttributeEnd\n"
    "# Ceiling area light (y = 1.98, emitting -y)\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 18 16 12 ]\n"
    "  NamedMaterial \"lmat\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -0.35 1.98 -0.35  0.35 1.98 -0.35  0.35 1.98 0.35  -0.35 1.98 0.35 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n";

/* Compare the ratios against independently normalized path densities. The path
 * is E-X-C or E-X-Y-C, where X receives light from the environment. */
static void check_portal_mis(PbrtLight *lights, i32 count, Vec3f wi, bool two, bool transmit) {
    i32 indices[] = {0, 1};
    PbrtScene scene = {.lights = lights, .n_lights = count,
                       .infinite_lights = indices, .n_infinite_lights = count};
    PbrtLightSampler sampler;
    pbrt_light_sampler_init(&sampler, transmit ? PBRT_LSAMPLER_POWER : PBRT_LSAMPLER_UNIFORM,
                            lights, count);
    Vec3f z = vec3(0, 0, 1), wo = transmit ? v3_neg(z) : z;
    Vec3f err = transmit ? vec3(0, 0, .5f) : vec3(0, 0, 0);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(vec3(0, 0, 0), err, z, z, 0);
    pbrt_light_ctx_offset(&ctx, z);
    Float d = 0, e = 0;
    for (i32 i = 0; i < count; ++i) {
        Float pmf = pbrt_light_sampler_pmf_no_ctx(&sampler, i);
        d += pbrt_light_pdf_li(&lights[i], ctx, wi, false) * pmf;
        e += pbrt_light_infinite_origin_pdf(&lights[i], ctx.p, wi) * pmf;
    }
    Float b = wi.z * PBRT_INV_PI, h = wi.z / (PBRT_PI * (lights[0].scene_radius * lights[0].scene_radius));
    Float yy = two ? PBRT_INV_PI : 1, k = two ? .25f : 1;
    Float p[] = {b * yy, d * yy, e * h, two ? e * h * PBRT_INV_PI / k : 0};
    Float total = p[0] + p[1] + p[2] + p[3];
    PbrtBDPTVertex camera = {.kind = BDPT_VERTEX_CAMERA, .p = v3_scale(wo, two ? .5f : 1)};
    PbrtBDPTVertex x = {.kind = BDPT_VERTEX_SURFACE, .ng = z, .ns = z, .p_err = err,
                        .wo = wo, .pdf_fwd = yy, .pdf_rev = yy};
    PbrtBxDF lambert = pbrt_bxdf_diffuse(spec_splat(1));
    x.bsdf = pbrt_bsdf_init(frame_identity(), transmit
        ? pbrt_bxdf_diffuse_trans(spec_zero(), spec_splat(1), 1) : lambert);
    PbrtBDPTVertex y = {.kind = BDPT_VERTEX_SURFACE, .p = wo, .ng = v3_neg(wo),
                        .ns = v3_neg(wo), .pdf_fwd = 1, .pdf_rev = PBRT_INV_PI};
    y.bsdf = pbrt_bsdf_init(frame_from_xz(vec3(1, 0, 0), y.ns), lambert);
    PbrtBDPTVertex env = {.kind = BDPT_VERTEX_LIGHT, .is_infinite_light = true,
                          .p = wi, .light_idx = count - 1, .pdf_fwd = e, .pdf_rev = b};
    PbrtBDPTVertex cam[] = {camera, two ? y : x, x, env};
    i32 n = two ? 4 : 3;
    cam[n - 1] = env;
    cam[n - 1].light_idx = -1;
    cam[n - 1].ng = v3_neg(wi);
    cam[n - 1].pdf_fwd = b;
    PbrtBDPTVertex light[] = {env, x, y};
    light[1].pdf_fwd = h;
    light[1].wo = wi;
    light[2].pdf_fwd = PBRT_INV_PI;
    PbrtBDPTDirectSample direct = {ctx, wi, pbrt_light_pdf_li(&lights[count - 1], ctx, wi, false)};
    for (i32 s = 0; s < n; ++s) {
        PbrtBDPTVertex sampled = s == 1 ? env : camera;
        Float actual = pbrt_bdpt_mis_weight(&scene, &sampler, light, cam, &sampled, &direct,
                                          two ? .25f : 1, s, n - s, k);
        // Products of path densities and the ratio recurrence round separately.
        EXPECT_NEAR_F64(actual, p[s] / total, pbrt_gamma(16) * (p[s] / total));
    }
    if (count == 2) {
        // A distinguishable sample PDF catches accidental reevaluation of
        // the selected sky. The other light must still evaluate its window.
        direct.pdf *= 2;
        Float extra = direct.pdf / 2 * pbrt_light_sampler_pmf_no_ctx(&sampler, count - 1) * yy;
        Float expected = (p[1] + extra) / (total + extra);
        Float actual = pbrt_bdpt_mis_weight(&scene, &sampler, light, cam, &env, &direct,
                                          0, 1, n - 1, k);
        EXPECT_NEAR_F64(actual, expected, pbrt_gamma(16) * expected);
    }
    if (!two && count == 2) {
        // Adding a portal to the list must leave delta and finite endpoints unchanged.
        PbrtLight controls[2] = {lights[0]};
        scene.lights = controls;
        PbrtLightShape tri = pbrt_lshape_triangle(vec3(-1, -1, 1), vec3(0, 1, 1), vec3(1, -1, 1),
                                                 nullptr, nullptr, 0, false);
        direct.wi = z;
        for (i32 i = 0; i < 2; ++i) {
            if (i == 0)
                pbrt_light_init_distant(&controls[1], xf_identity(), pbrt_spec_param_const(1), 1);
            else
                pbrt_light_init_diffuse_area(&controls[1], xf_identity(), tri, pbrt_spec_param_const(1),
                                             nullptr, false, nullptr, 1, false, -1, false, -1);
            PbrtBDPTVertex endpoint = {.kind = BDPT_VERTEX_LIGHT, .is_infinite_light = i == 0,
                                       .p = z, .light_idx = 1, .pdf_fwd = 1};
            if (i == 1) endpoint.ng = endpoint.ns = v3_neg(z);
            scene.n_infinite_lights = 0;
            Float baseline = pbrt_bdpt_mis_weight(&scene, &sampler, light, cam, &endpoint,
                                                  &direct, 0, 1, 2, 1);
            scene.n_infinite_lights = 1;
            Float actual = pbrt_bdpt_mis_weight(&scene, &sampler, light, cam, &endpoint,
                                                &direct, 0, 1, 2, 1);
            EXPECT_TRUE(actual == baseline && baseline > 0 && baseline < 1);
            pbrt_light_destroy(&controls[1]);
        }
    }
    pbrt_light_sampler_destroy(&sampler);
}

static void test_camera_endpoint_area_alpha(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "Translate 1.625 0.375 2\n"
        "AreaLightSource \"diffuse\" \"rgb L\" [4 4 4]\n"
        "Shape \"disk\" \"float radius\" 0.5 \"float alpha\" 0.5\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.n_threads = 1;
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "endpoint.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    SampledWavelengths swl = pbrt_swl_sample_visible(.5f);
    // Both ray hashes pass. Only the first position hash passes in FP32 and FP64.
    const Float x[] = {1.375f, 1.6875f};
    for (i32 i = 0; i < 2; ++i) {
        Ray ray = ray_make(vec3(x[i], .25f, 3), vec3(0, 0, -1), 0, -1);
        SurfaceInteraction si;
        Float t;
        bool hit = pbrt_scene_intersect(&scene, ray, 2, PBRT_ALPHA_U_HASH, &si, &t);
        EXPECT_TRUE(hit && si.area_light_id == 0);
        if (!hit || si.area_light_id != 0) continue;
        PbrtBDPTVertex prev = {.kind = BDPT_VERTEX_SURFACE, .p = ray.o};
        PbrtBDPTVertex v = {.kind = BDPT_VERTEX_SURFACE, .p = si.p, .ng = si.n,
                            .uv = si.uv, .area_light_id = si.area_light_id};
        SampledSpectrum unmasked = pbrt_light_l_area(&scene.lights[0], si.p, si.n, si.uv,
                                                     si.wo, &swl, nullptr, nullptr);
        EXPECT_TRUE(unmasked[0] > 0);
        SampledSpectrum le = pbrt_bdpt_vertex_le(&scene, &v, &prev, &swl);
        EXPECT_TRUE(i == 0 ? spec_is_zero(le - unmasked) : spec_is_zero(le));
    }
    pbrt_scene_destroy(&scene);
}

static void test_direct_area_support(void) {
    PbrtLight light;
    PbrtLightShape disk = pbrt_lshape_disk(xf_identity(), 0, 1, 0, 360, false);
    pbrt_light_init_diffuse_area(&light, xf_identity(), disk, pbrt_spec_param_const(1),
                                 nullptr, false, nullptr, 1, false, -1, false, -1);
    // The surface interval straddles the disk. SampleLi sees its front.
    Vec3f n = vec3(0, 0, 1), p = vec3(0, 0, -0x1p-10f);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(p, vec3(0, 0, 0x1p-9f), n, n, 0);
    pbrt_light_ctx_offset(&ctx, n);
    SampledWavelengths swl = pbrt_swl_sample_visible(.5f);
    PbrtLightLiSample ls = pbrt_light_sample_li(&light, ctx, vec2(.25f, .5f), &swl,
                                                false, nullptr, nullptr);
    EXPECT_TRUE(ctx.p.z > 0 && ls.valid && ls.pdf > 0 && ls.L[0] > 0);
    EXPECT_TRUE(pbrt_bdpt_area_backface(&light, p, &ls));
    EXPECT_TRUE(!pbrt_bdpt_area_backface(&light, ctx.p, &ls));
    EXPECT_TRUE(!pbrt_bdpt_area_backface(&light, vec3(0, 0, 0), &ls));
    light.two_sided = true;
    EXPECT_TRUE(!pbrt_bdpt_area_backface(&light, p, &ls));
    pbrt_light_destroy(&light);
    PbrtLight point = {.kind = PBRT_LIGHT_POINT};
    EXPECT_TRUE(!pbrt_bdpt_area_backface(&point, p, &ls));
}

static void test_portal_mis(void) {
    f32 texel[] = {1, 1, 1};
    CImage image = {.width = 1, .height = 1, .n_channels = 3,
                    .fmt = CIMG_FMT_FLOAT, .colorspace = CIMG_CS_SRGB, .pixels_f32 = texel};
    Vec3f corners[] = {{-2, -2, 2}, {-2, 2, 2}, {2, 2, 2}, {2, -2, 2}};
    PbrtLight lights[2];
    bool ready = pbrt_light_init_portal_infinite(&lights[0], xf_identity(), &image,
                                                pbrt_colorspace_get(PBRT_CS_SRGB), 1, corners);
    EXPECT_TRUE(ready);
    if (!ready) return;
    pbrt_light_init_uniform_infinite(&lights[1], xf_identity(), pbrt_spec_param_const(1), 1);
    for (i32 i = 0; i < 2; ++i)
        pbrt_light_preprocess(&lights[i], (Bounds3f){vec3(-1, -1, 0), vec3(1, 1, 0)});
    Vec3f axis = vec3(0, 0, 1), outside = v3_norm(vec3(2, 0, 1));
    check_portal_mis(lights + 1, 1, axis, false, false);
    check_portal_mis(lights, 1, axis, false, false);
    check_portal_mis(lights, 1, outside, false, false);
    check_portal_mis(lights, 1, axis, true, false);
    check_portal_mis(lights, 2, outside, false, false);
    check_portal_mis(lights, 2, axis, true, true);
    pbrt_light_destroy(&lights[1]);
    pbrt_light_destroy(&lights[0]);
}

static Float portal_center_1d(void *ctx) {
    *(i32 *)ctx += 1;
    return .5f;
}

static Vec2f portal_center_2d(void *ctx) {
    *(i32 *)ctx += 2;
    return vec2(.5f, .5f);
}

static void test_portal_first_scatter(void) {
    // Follow one axial light ray, stopping at its first real vertex. The
    // interface at z=2 is outside the z=1 window and inside the z=3 window.
    const char *fog = "Material \"interface\" MediumInterface \"fog\" \"\"";
    const struct {
        const char *top;
        i32 portal_z;
        i32 vertices;
        PbrtBDPTVertexKind kind;
    } cases[] = {
        {"Material \"diffuse\"", 1, 1, BDPT_VERTEX_LIGHT},
        {"Material \"interface\"", 1, 2, BDPT_VERTEX_SURFACE},
        {fog, 1, 1, BDPT_VERTEX_LIGHT},
        {fog, 3, 2, BDPT_VERTEX_MEDIUM},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char src[1024];
        i32 z = cases[i].portal_z;
        i32 len = c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
            "WorldBegin\n"
            "MakeNamedMedium \"fog\" \"string type\" \"homogeneous\" "
            "\"rgb sigma_a\" [0 0 0] \"rgb sigma_s\" [4 4 4]\n"
            "LightSource \"infinite\" \"rgb L\" [1 1 1] "
            "\"point3 portal\" [-1 -1 %d  -1 1 %d  1 1 %d  1 -1 %d]\n"
            "AttributeBegin\n%s\nShape \"disk\" \"float height\" 2 \"float radius\" 4\nAttributeEnd\n"
            "Material \"diffuse\"\nShape \"disk\" \"float radius\" 4\n",
            z, z, z, z, cases[i].top);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.n_threads = 1;
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, (usize)len, "portal.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (!ok) return;
        PbrtLightSampler sampler;
        pbrt_light_sampler_init(&sampler, PBRT_LSAMPLER_UNIFORM, scene.lights, scene.n_lights);
        i32 dimensions = 0;
        BDPTGenericSampler fixed = {.ctx = &dimensions, .get_1d = portal_center_1d,
                                    .get_2d = portal_center_2d, .spp = 1};
        SampledWavelengths swl = pbrt_swl_sample_visible(.5f);
        PbrtBDPTVertex path[2] = {};
        i32 n = pbrt_bdpt_gen_light_subpath(&scene, &sampler, &swl, &fixed, 2, 0, path, false, nullptr);
        EXPECT_TRUE(n == cases[i].vertices);
        EXPECT_TRUE(n > 0 && path[n - 1].kind == cases[i].kind);
        if (n == 2) EXPECT_TRUE(path[1].p.z < z);
        if (cases[i].top != fog) {
            // GetBSDF samples a diffuse override even at a rejected surface.
            // The independent s=1 connection must see the same next dimension.
            EXPECT_TRUE(dimensions == 5);
            scene.force_diffuse = true;
            dimensions = 0;
            n = pbrt_bdpt_gen_light_subpath(&scene, &sampler, &swl, &fixed, 2, 0, path, false, nullptr);
            EXPECT_TRUE(n == cases[i].vertices);
            EXPECT_TRUE(dimensions == 8);
        }
        pbrt_light_sampler_destroy(&sampler);
        pbrt_scene_destroy(&scene);
    }
}

static void test_mlt_bootstrap_sum(void) {
    const Float dark[] = {0, -0.0f, 0};
    const Float tiny[] = {0, 0x1p-100f, 0};
    const Float mixed[] = {0x1p24f, 0, 1};
    EXPECT_TRUE(pbrt_mlt_bootstrap_sum(dark, 3) == 0.0);
    EXPECT_TRUE(pbrt_mlt_bootstrap_sum(tiny, 3) == 0x1p-100);
    EXPECT_TRUE(pbrt_mlt_bootstrap_sum(mixed, 3) == 16777217.0);
}

static void test_mlt_raster_and_budget(void) {
    // Lerp, not a fused second product. Both terms round to +/-0.25.
    Float e = sizeof(Float) == 4 ? 0x1p-14 : 0x1p-29;
    Float u = PBRT_F(0.5) + e;
    Bounds2f bounds = bounds2f_make(vec2(-u, -u), vec2(1 - u, 1 - u));
    Vec2f raster = pbrt_mlt_raster(bounds, vec2(u, u));
    EXPECT_TRUE(raster.x == 0 && raster.y == 0);

    Float density;
    EXPECT_EQ_I64(pbrt_mlt_mutation_budget(PBRT_F(0.375), 1, &density), 1);
    EXPECT_TRUE(density == 1 / PBRT_F(0.375));
    EXPECT_EQ_I64(pbrt_mlt_mutation_budget(PBRT_F(1.875), 1, &density), 2);
    EXPECT_TRUE(density == 2 / PBRT_F(1.875));
    EXPECT_EQ_I64(pbrt_mlt_mutation_budget(PBRT_F(1.875), 8, &density), 15);
    EXPECT_TRUE(density == 8);
    const Float invalid[] = { 0, -1, PBRT_INF, PBRT_NAN, PBRT_F(0x1p63) };
    for (usize i = 0; i < sizeof(invalid) / sizeof(*invalid); ++i)
        EXPECT_EQ_I64(pbrt_mlt_mutation_budget(invalid[i], 1, &density), 0);
    EXPECT_EQ_I64(pbrt_mlt_mutation_budget(1, 0, &density), 0);

    // Reference floor((i+1) * total / chains) - floor(i * total / chains)
    // computed with wide integers. The products may not fit in i64.
    const i64 total = 9223372036854771712LL, chains = 2147483647;
    EXPECT_EQ_I64(pbrt_mlt_chain_mutations(total, 1, 0), total);
    EXPECT_EQ_I64(pbrt_mlt_chain_mutations(total, chains, 0), 4294967297LL);
    EXPECT_EQ_I64(pbrt_mlt_chain_mutations(total, chains, chains / 2), 4294967297LL);
    EXPECT_EQ_I64(pbrt_mlt_chain_mutations(total, chains, chains - 1), 4294967298LL);
    for (i64 i = 0; i < 7; ++i) {
        EXPECT_EQ_I64(pbrt_mlt_chain_mutations(2, 7, i), i == 3 || i == 6);
        EXPECT_EQ_I64(pbrt_mlt_chain_mutations(15, 7, i), i == 6 ? 3 : 2);
    }
}

static void test_cornell_bdpt_lightpath_mlt_parity(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};

    bool ok = pbrt_scene_build_string(CORNELL_BOX_PBRT, strlen(CORNELL_BOX_PBRT),
                                      "cornell.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    cornell build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    Bounds2i full = scene.film.pixel_bounds;

    /* 1. BDPT (64 spp) */
    PbrtRenderStats st_bdpt = {};
    PbrtSceneOptions o_bdpt = pbrt_scene_options_default();
    o_bdpt.spp_override = 64;
    EXPECT_TRUE(pbrt_integrate_bdpt(&scene, &o_bdpt, &st_bdpt));
    FilmStats f_bdpt = compute_film_stats(&scene.film, full, st_bdpt.splat_scale);

    /* 2. LightPath (128 spp for tight variance on splats) */
    pbrt_film_reset(&scene.film);
    PbrtRenderStats st_lp = {};
    PbrtSceneOptions o_lp = pbrt_scene_options_default();
    o_lp.spp_override = 128;
    pbrt_integrate_lightpath(&scene, &o_lp, &st_lp);
    FilmStats f_lp = compute_film_stats(&scene.film, full, st_lp.splat_scale);

    /* 3. MLT (64 mutations/pixel, 30000 bootstrap samples, 256 chains) */
    pbrt_film_reset(&scene.film);
    scene.integrator.bootstrap_samples   = 30000;
    scene.integrator.chains              = 256;
    scene.integrator.mutations_per_pixel = 64;
    scene.integrator.sigma               = 0.01f;
    scene.integrator.large_step_prob     = 0.3f;
    PbrtRenderStats st_mlt = {};
    PbrtSceneOptions o_mlt = pbrt_scene_options_default();
    pbrt_integrate_mlt(&scene, &o_mlt, &st_mlt);
    FilmStats f_mlt = compute_film_stats(&scene.film, full, st_mlt.splat_scale);

    c_printf("    Cornell BDPT      RGB=(%.4f, %.4f, %.4f) mean=%.4f rays=%lld t=%.3fs\n",
             f_bdpt.mean_r, f_bdpt.mean_g, f_bdpt.mean_b, f_bdpt.mean_rgb,
             (long long)st_bdpt.total_rays, st_bdpt.render_time_sec);
    c_printf("    Cornell LightPath RGB=(%.4f, %.4f, %.4f) mean=%.4f rays=%lld t=%.3fs\n",
             f_lp.mean_r, f_lp.mean_g, f_lp.mean_b, f_lp.mean_rgb,
             (long long)st_lp.total_rays, st_lp.render_time_sec);
    c_printf("    Cornell MLT       RGB=(%.4f, %.4f, %.4f) mean=%.4f rays=%lld t=%.3fs\n",
             f_mlt.mean_r, f_mlt.mean_g, f_mlt.mean_b, f_mlt.mean_rgb,
             (long long)st_mlt.total_rays, st_mlt.render_time_sec);

    EXPECT_EQ_I64(f_bdpt.bad_count, 0);
    EXPECT_EQ_I64(f_lp.bad_count, 0);
    EXPECT_EQ_I64(f_mlt.bad_count, 0);
    EXPECT_TRUE(f_bdpt.mean_rgb > 0.1);

    f64 d_bdpt_lp  = rel_diff(f_bdpt.mean_rgb, f_lp.mean_rgb);
    f64 d_bdpt_mlt = rel_diff(f_bdpt.mean_rgb, f_mlt.mean_rgb);
    f64 d_lp_mlt   = rel_diff(f_lp.mean_rgb, f_mlt.mean_rgb);
    c_printf("    RelDiff: BDPT-LP=%.2f%% BDPT-MLT=%.2f%% LP-MLT=%.2f%%\n",
             d_bdpt_lp * 100.0, d_bdpt_mlt * 100.0, d_lp_mlt * 100.0);

    EXPECT_TRUE(d_bdpt_lp < 0.02);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(d_bdpt_mlt < 0.02);
    EXPECT_TRUE(d_lp_mlt < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_r, f_lp.mean_r) < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_g, f_lp.mean_g) < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_b, f_lp.mean_b) < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_r, f_mlt.mean_r) < 0.025);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_g, f_mlt.mean_g) < 0.025);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_b, f_mlt.mean_b) < 0.025);
#else
    /* Upstream v4o/build-double matches RGB=(0.7042, 0.5900, 0.3853) mean=0.5598
     * at these seed-0/30k-bootstrap settings (~3.2% below BDPT). */
    EXPECT_TRUE(d_bdpt_mlt < 0.04);
    EXPECT_TRUE(d_lp_mlt < 0.04);
    EXPECT_TRUE(rel_diff(f_mlt.mean_rgb, 0.5598) < 0.005);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_r, f_lp.mean_r) < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_g, f_lp.mean_g) < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_b, f_lp.mean_b) < 0.02);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_r, f_mlt.mean_r) < 0.04);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_g, f_mlt.mean_g) < 0.04);
    EXPECT_TRUE(rel_diff(f_bdpt.mean_b, f_mlt.mean_b) < 0.05);
#endif

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * 2. #552 / #347 Test: Glossy/Diffuse t==1 Splat Weighting (spp & crop invariance)
 * ============================================================================ */

static const char GLOSSY_SPLAT_SCENE_PBRT[] =
    "Integrator \"bdpt\" \"integer maxdepth\" 4\n"
    "Sampler \"independent\" \"integer pixelsamples\" 16\n"
    "PixelFilter \"gaussian\" \"float xradius\" 1.5 \"float yradius\" 1.5 \"float sigma\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"glossy.exr\"\n"
    "LookAt 0 0.8 -2.8   0 0.45 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"floor\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n"
    "MakeNamedMaterial \"gloss\" \"string type\" \"coateddiffuse\" \"rgb reflectance\" [ 0.6 0.5 0.4 ] \"float roughness\" 0.08 \"float eta\" 1.5\n"
    "MakeNamedMaterial \"glass\" \"string type\" \"dielectric\" \"float eta\" 1.5 \"float roughness\" 0.0\n"
    "\n"
    "# Bright point light (strong t==1 caustic/light-tracing MIS weight via glass & glossy)\n"
    "LightSource \"point\" \"point3 from\" [ 0.3 1.7 -0.2 ] \"rgb I\" [ 18 16 14 ]\n"
    "\n"
    "# Diffuse floor & back wall\n"
    "AttributeBegin\n"
    "  NamedMaterial \"floor\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -2 0 -2  2 0 -2  2 0 2  -2 0 2 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  NamedMaterial \"floor\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -2 0 1.5  2 0 1.5  2 2.5 1.5  -2 2.5 1.5 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Glossy sphere\n"
    "AttributeBegin\n"
    "  Translate -0.5 0.45 0.0\n"
    "  NamedMaterial \"gloss\"\n"
    "  Shape \"sphere\" \"float radius\" 0.45\n"
    "AttributeEnd\n"
    "# Glass sphere (creates strong caustic on floor -> t==1 path strategy dominates!)\n"
    "AttributeBegin\n"
    "  Translate 0.45 0.45 -0.1\n"
    "  NamedMaterial \"glass\"\n"
    "  Shape \"sphere\" \"float radius\" 0.45\n"
    "AttributeEnd\n";

static void test_552_spp_and_crop_splat_invariance(void) {
    /* 2a. Full frame: spp=16 vs spp=64 invariance */
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene_full = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(GLOSSY_SPLAT_SCENE_PBRT, strlen(GLOSSY_SPLAT_SCENE_PBRT),
                                      "glossy.pbrt", &opts, &scene_full, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;

    Bounds2i full = scene_full.film.pixel_bounds;
    Bounds2i crop_rect = { pt2i(16, 16), pt2i(48, 48) };

    PbrtRenderStats st16 = {};
    PbrtSceneOptions o16 = pbrt_scene_options_default();
    o16.spp_override = 16;
    EXPECT_TRUE(pbrt_integrate_bdpt(&scene_full, &o16, &st16));
    FilmStats f16 = compute_film_stats(&scene_full.film, full, st16.splat_scale);

    pbrt_film_reset(&scene_full.film);
    PbrtRenderStats st64 = {};
    PbrtSceneOptions o64 = pbrt_scene_options_default();
    o64.spp_override = 64;
    EXPECT_TRUE(pbrt_integrate_bdpt(&scene_full, &o64, &st64));
    FilmStats f64_full = compute_film_stats(&scene_full.film, full, st64.splat_scale);
    FilmStats f64_sub  = compute_film_stats(&scene_full.film, crop_rect, st64.splat_scale);

    /* 2b. 4x Crop Window [0.25..0.75]^2 (crop_splat_scale = 4.0) at spp=64 */
    PbrtSceneOptions opts_crop = pbrt_scene_options_default();
    opts_crop.has_crop_window = true;
    opts_crop.crop_window = (Bounds2f){ vec2(0.25f, 0.25f), vec2(0.75f, 0.75f) };
    opts_crop.spp_override = 64;

    PbrtScene scene_crop = {};
    bool ok_crop = pbrt_scene_build_string(GLOSSY_SPLAT_SCENE_PBRT, strlen(GLOSSY_SPLAT_SCENE_PBRT),
                                           "glossy_crop.pbrt", &opts_crop, &scene_crop, &err);
    EXPECT_TRUE(ok_crop);
    if (!ok_crop) {
        pbrt_scene_destroy(&scene_full);
        return;
    }

    PbrtRenderStats st_crop = {};
    EXPECT_TRUE(pbrt_integrate_bdpt(&scene_crop, &opts_crop, &st_crop));
    FilmStats f64_crop = compute_film_stats(&scene_crop.film, crop_rect, st_crop.splat_scale);

    f64 d_spp  = rel_diff(f16.mean_rgb, f64_full.mean_rgb);
    f64 d_crop = rel_diff(f64_sub.mean_rgb, f64_crop.mean_rgb);

    c_printf("    #552 spp=16  full mean=%.4f vs spp=64 full mean=%.4f (diff=%.2f%%)\n",
             f16.mean_rgb, f64_full.mean_rgb, d_spp * 100.0);
    c_printf("    #552 full-sub mean=%.4f vs 4x-crop mean=%.4f (diff=%.2f%%)\n",
             f64_sub.mean_rgb, f64_crop.mean_rgb, d_crop * 100.0);

    EXPECT_EQ_I64(f16.bad_count, 0);
    EXPECT_EQ_I64(f64_full.bad_count, 0);
    EXPECT_EQ_I64(f64_crop.bad_count, 0);
    EXPECT_TRUE(f64_full.mean_rgb > 0.05);
    EXPECT_TRUE(d_spp < 0.025);
    EXPECT_TRUE(d_crop < 0.025);

    pbrt_scene_destroy(&scene_crop);
    pbrt_scene_destroy(&scene_full);
}

/* ============================================================================
 * 3. #385 Veach CorrectShadingNormal Regression Tests (1-Bounce & 2-Bounce)
 * ============================================================================ */

/* 3a: 1-bounce grazing tilted shading-normal floor (ng=(0,1,0), ns tilted 60 deg toward camera;
 *     exact geometry from pbrt-v4 commit 5345b61 ShadingNormalAdjoint 1-bounce test!) */
static const char SHADING_NORMAL_1B_PBRT[] =
    "Integrator \"bdpt\" \"integer maxdepth\" 2\n"
    "Sampler \"independent\" \"integer pixelsamples\" 256\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32 \"string filename\" \"sn1b.exr\"\n"
    "LookAt 0 0.5 -3   0 0 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 35\n"
    "\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"diff\"  \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n"
    "\n"
    "# Tilted-normal floor: ng=(0,1,0), ns=(0, 0.5, -0.8660254) (60 deg tilt toward camera)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"diff\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -4 0 -4  -4 0 4  4 0 4  4 0 -4 ]\n"
    "    \"normal N\" [ 0 0.5 -0.8660254  0 0.5 -0.8660254  0 0.5 -0.8660254  0 0.5 -0.8660254 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# Area light overhead at (0, 3.5, 0.5) emitting -y\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 25 25 25 ]\n"
    "  MakeNamedMaterial \"black\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.0 0.0 0.0 ]\n"
    "  NamedMaterial \"black\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -0.6 3.5 -0.1  0.6 3.5 -0.1  0.6 3.5 1.1  -0.6 3.5 1.1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n";

/* 3b: Pure 2-bounce indirect lighting via tilted-normal reflector wall onto flat floor
 *     (exact geometry from pbrt-v4 commit 5345b61 ShadingNormalAdjoint 2-bounce test) */
static const char SHADING_NORMAL_2B_PBRT[] =
    "Integrator \"bdpt\" \"integer maxdepth\" 2\n"
    "Sampler \"independent\" \"integer pixelsamples\" 128\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32 \"string filename\" \"sn2b.exr\"\n"
    "LookAt 0 1.6 -2.2   0 0 -0.8   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 35\n"
    "\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"diff\"  \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n"
    "MakeNamedMaterial \"black\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.0 0.0 0.0 ]\n"
    "\n"
    "# Flat diffuse floor at z < 0 behind the one-sided light (zero direct illumination)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"diff\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1.5 0 -1.5  -1.5 0 -0.05  1.5 0 -0.05  1.5 0 -1.5 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# Tilted-normal reflector wall at z = 1 (ng=(0,0,-1), ns tilted 40 deg +x)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"diff\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1.5 0 1  -1.5 2.5 1  2.5 2.5 1  2.5 0 1 ]\n"
    "    \"normal N\" [ 0.642788 0 -0.766044  0.642788 0 -0.766044  0.642788 0 -0.766044  0.642788 0 -0.766044 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# One-sided area light at z = 0 emitting strictly into +z (toward tilted wall)\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 20 20 20 ]\n"
    "  NamedMaterial \"black\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ 0.5 0.5 0  2.0 0.5 0  2.0 2.0 0  0.5 2.0 0 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n";

static void run_shading_normal_case(const char *label, const char *pbrt_src, i32 spp_bdpt,
                                    i32 spp_lp, i32 mpp_mlt, f64 reference_mlt) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(pbrt_src, strlen(pbrt_src), label, &opts, &scene, &err);
    if (!ok) c_eprintf("    %s build error: %s\n", label, err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    Bounds2i full = scene.film.pixel_bounds;

    /* v4 seed 0 alone differs by 3.5% between BDPT and MLT on the second
     * scene. Use a fixed ensemble, keep the 2% cross-estimator gate and
     * check the MLT mean against the same v4 CPU runs independently. */
    constexpr i32 n_seeds = 8;
    f64 bdpt = 0, lp = 0, mlt = 0;
    scene.integrator.bootstrap_samples = 40000;
    scene.integrator.chains = 256;
    scene.integrator.mutations_per_pixel = mpp_mlt;
    for (i32 seed = 0; seed < n_seeds; ++seed) {
        opts.seed = seed;
        PbrtRenderStats st_b = {}, st_l = {}, st_m = {};
        pbrt_film_reset(&scene.film);
        opts.spp_override = spp_bdpt;
        EXPECT_TRUE(pbrt_integrate_bdpt(&scene, &opts, &st_b));
        FilmStats b = compute_film_stats(&scene.film, full, st_b.splat_scale);
        pbrt_film_reset(&scene.film);
        opts.spp_override = spp_lp;
        pbrt_integrate_lightpath(&scene, &opts, &st_l);
        FilmStats l = compute_film_stats(&scene.film, full, st_l.splat_scale);
        pbrt_film_reset(&scene.film);
        opts.spp_override = mpp_mlt;
        pbrt_integrate_mlt(&scene, &opts, &st_m);
        FilmStats m = compute_film_stats(&scene.film, full, st_m.splat_scale);
        EXPECT_EQ_I64(b.bad_count, 0);
        EXPECT_EQ_I64(l.bad_count, 0);
        EXPECT_EQ_I64(m.bad_count, 0);
        EXPECT_TRUE(b.mean_rgb > 0.01 && l.mean_rgb > 0.01 && m.mean_rgb > 0.01);
        bdpt += b.mean_rgb / n_seeds;
        lp += l.mean_rgb / n_seeds;
        mlt += m.mean_rgb / n_seeds;
    }
    f64 d_bl = rel_diff(bdpt, lp), d_bm = rel_diff(bdpt, mlt);
    c_printf("    #385 %s (%d seeds): BDPT=%.5f LP=%.5f MLT=%.5f (BDPT-LP=%.2f%% BDPT-MLT=%.2f%%)\n",
             label, n_seeds, bdpt, lp, mlt, d_bl * 100.0, d_bm * 100.0);
    EXPECT_TRUE(rel_diff(mlt, reference_mlt) < 0.005);
    EXPECT_TRUE(d_bl < 0.02);
    EXPECT_TRUE(d_bm < 0.02);

    pbrt_scene_destroy(&scene);
}

static void test_385_veach_correct_shading_normal(void) {
    run_shading_normal_case("1-bounce", SHADING_NORMAL_1B_PBRT, 128, 512, 128, 0.07815616);
    run_shading_normal_case("2-bounce", SHADING_NORMAL_2B_PBRT, 128, 256, 128, 0.19183007);
}

/* ============================================================================
 * 4. Participating Media + Transparent Interface + Infinite Light + Dispersive Glass
 * ============================================================================ */

static const char MEDIA_GLASS_ENV_PBRT[] =
    "Integrator \"bdpt\" \"integer maxdepth\" 5 \"bool regularize\" true\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 16\n"
    "PixelFilter \"mitchell\" \"float xradius\" 2 \"float yradius\" 2\n"
    "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32 \"string filename\" \"med.exr\"\n"
    "LookAt 0 0.6 -3.5   0 0.3 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "\n"
    "WorldBegin\n"
    "MakeNamedMedium \"fog\" \"string type\" \"homogeneous\"\n"
    "    \"rgb sigma_a\" [ 0.15 0.15 0.15 ] \"rgb sigma_s\" [ 0.45 0.45 0.45 ] \"float g\" 0.3\n"
    "MakeNamedMaterial \"iface\" \"string type\" \"interface\"\n"
    "MakeNamedMaterial \"floor\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.6 0.6 0.6 ]\n"
    "MakeNamedMaterial \"glass\" \"string type\" \"dielectric\" \"spectrum eta\" \"glass-BK7\" \"float roughness\" 0.0\n"
    "\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.6 0.65 0.75 ]\n"
    "LightSource \"distant\" \"point3 from\" [ 2 4 -2 ] \"point3 to\" [ 0 0 0 ] \"rgb L\" [ 2.0 1.9 1.7 ]\n"
    "\n"
    "# Ground plane\n"
    "AttributeBegin\n"
    "  NamedMaterial \"floor\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -4 0 -4  4 0 -4  4 0 4  -4 0 4 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Participating medium enclosed by transparent interface sphere\n"
    "AttributeBegin\n"
    "  Translate -0.7 0.7 0.0\n"
    "  MediumInterface \"fog\" \"\"\n"
    "  NamedMaterial \"iface\"\n"
    "  Shape \"sphere\" \"float radius\" 0.65\n"
    "AttributeEnd\n"
    "# Dispersive glass-BK7 sphere\n"
    "AttributeBegin\n"
    "  Translate 0.75 0.6 0.0\n"
    "  NamedMaterial \"glass\"\n"
    "  Shape \"sphere\" \"float radius\" 0.55\n"
    "AttributeEnd\n";

static void test_media_interface_infinite_dispersive(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(MEDIA_GLASS_ENV_PBRT, strlen(MEDIA_GLASS_ENV_PBRT),
                                      "media_env.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    media_env build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    Bounds2i full = scene.film.pixel_bounds;

    /* A single short chain ensemble can miss or overrepresent the BK7
     * caustic. Compare the mean over the same fixed seeds in both estimators;
     * keep the per-run sample budget and check every film independently. */
    constexpr i32 n_seeds = 32;
    f64 bdpt_sum = 0, mlt_sum = 0;
    scene.integrator.bootstrap_samples   = 20000;
    scene.integrator.chains              = 128;
    scene.integrator.mutations_per_pixel = 32;
    for (i32 seed = 0; seed < n_seeds; ++seed) {
        opts.seed = seed;
        PbrtRenderStats st_bdpt = {}, st_mlt = {};
        pbrt_film_reset(&scene.film);
        EXPECT_TRUE(pbrt_integrate_bdpt(&scene, &opts, &st_bdpt));
        FilmStats bdpt = compute_film_stats(&scene.film, full, st_bdpt.splat_scale);
        pbrt_film_reset(&scene.film);
        pbrt_integrate_mlt(&scene, &opts, &st_mlt);
        FilmStats mlt = compute_film_stats(&scene.film, full, st_mlt.splat_scale);
        EXPECT_EQ_I64(bdpt.bad_count, 0);
        EXPECT_EQ_I64(mlt.bad_count, 0);
        EXPECT_TRUE(bdpt.mean_rgb > 0.1);
        EXPECT_TRUE(mlt.mean_rgb > 0.1);
        bdpt_sum += bdpt.mean_rgb;
        mlt_sum += mlt.mean_rgb;
    }
    f64 d = rel_diff(bdpt_sum / n_seeds, mlt_sum / n_seeds);
    c_printf("    Media+Env+BK7 (%d seeds): BDPT=%.4f MLT=%.4f diff=%.2f%%\n",
             n_seeds, bdpt_sum / n_seeds, mlt_sum / n_seeds, d * 100.0);
    EXPECT_TRUE(d < 0.04);

    pbrt_scene_destroy(&scene);
}

/* No visible surface or background. With depth one, only a single scattering
 * event inside the sphere can connect the camera and the point light. */
static void test_bdpt_single_scatter(void) {
    for (i32 scatter = 0; scatter < 2; ++scatter) {
        char src[1024];
        i32 len = c_snprintf(src, sizeof(src),
            "LookAt 0 0 -3 0 0 0 0 1 0\n"
            "Camera \"perspective\" \"float fov\" 90\n"
            "Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16 "
            "\"bool savefp16\" false \"string sensor\" \"cie1931\"\n"
            "PixelFilter \"box\"\n"
            "Sampler \"independent\" \"integer pixelsamples\" 128\n"
            "Integrator \"bdpt\" \"integer maxdepth\" 1\n"
            "WorldBegin\n"
            "LightSource \"point\" \"point3 from\" [0 3 0] \"spectrum I\" [360 16 830 16]\n"
            "MakeNamedMedium \"fog\" \"string type\" \"homogeneous\" %s\n"
            "MediumInterface \"fog\" \"\"\n"
            "Material \"interface\"\n"
            "Shape \"sphere\" \"float radius\" 1\n",
            scatter ? "\"spectrum sigma_a\" [360 .2 830 .2] \"spectrum sigma_s\" [360 .8 830 .8]"
                    : "\"spectrum sigma_a\" [360 1 830 1] \"spectrum sigma_s\" [360 0 830 0]");
        EXPECT_TRUE(len > 0 && (usize)len < sizeof(src));
        if (len <= 0 || (usize)len >= sizeof(src)) return;
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.n_threads = 1;
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, (usize)len, "bdpt_fog.pbrt", &opts, &scene, &err);
        if (!ok) c_eprintf("    bdpt_fog build error: %s\n", err.message);
        EXPECT_TRUE(ok);
        if (!ok) return;
        PbrtRenderStats stats = {};
        EXPECT_TRUE(pbrt_integrate_bdpt(&scene, &opts, &stats));
        f64 center = 0, upper = 0, lower = 0;
        for (i32 y = 0; y < 16; ++y) {
            for (i32 x = 0; x < 16; ++x) {
                Vec3f rgb = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), stats.splat_scale);
                EXPECT_TRUE(c_isfinitef(rgb.x) && c_isfinitef(rgb.y) && c_isfinitef(rgb.z));
                if (!scatter || ((x == 0 || x == 15) && (y == 0 || y == 15)))
                    EXPECT_TRUE(rgb.x == 0 && rgb.y == 0 && rgb.z == 0);
                if (x >= 6 && x < 10 && y >= 6 && y < 10) center += rgb.y;
                if (x >= 5 && x < 11 && y >= 5 && y < 11) {
                    if (y < 8) upper += rgb.y;
                    else lower += rgb.y;
                }
            }
        }
        if (scatter) {
            EXPECT_TRUE(center > 0);
            EXPECT_TRUE(lower > 0);
            /* The light is above the sphere. Attenuation raises the ratio
             * of the two halves from about 1.6 to 3.8. */
            EXPECT_TRUE(upper > 2.2 * lower);
        }
        pbrt_scene_destroy(&scene);
    }
}

static void test_point_medium_mis(void) {
    PbrtLight point;
    pbrt_light_init_point(&point, xf_translate(vec3(0, 0, 2)), pbrt_spec_param_const(1), 1, -1);
    PbrtScene scene = {.lights = &point, .n_lights = 1};
    PbrtLightSampler sampler;
    pbrt_light_sampler_init(&sampler, PBRT_LSAMPLER_UNIFORM, &point, 1);

    // A camera cannot hit a point emitter. Only the two strategies that
    // connect through the medium compete, with no surface cosine factors.
    const Float pe = PBRT_INV_PI / 16;
    for (i32 parallel = 0; parallel < 2; ++parallel) {
        const Float pc = parallel ? PBRT_F(.25) : PBRT_F(.125);
        PbrtBDPTVertex light[] = {
            {.kind = BDPT_VERTEX_LIGHT, .light_idx = 0, .p = vec3(0, 0, 2), .pdf_fwd = 1, .pdf_rev = 3},
            {.kind = BDPT_VERTEX_MEDIUM, .delta = true, .pdf_fwd = pe, .pdf_rev = 5},
        };
        PbrtBDPTVertex cam[] = {
            {.kind = BDPT_VERTEX_CAMERA, .p = vec3(0, 0, -4), .ortho_area = parallel ? 8 : 0, .pdf_rev = 7},
            {.kind = BDPT_VERTEX_MEDIUM, .delta = true, .pdf_fwd = pc, .pdf_rev = 9},
        };
        for (Float crop = PBRT_F(.25); crop <= 1; crop *= 4) {
            Float total = crop * pc + pe, sum = 0;
            for (i32 s = 1; s <= 2; ++s) {
                PbrtBDPTVertex sampled = s == 1 ? light[0] : cam[0];
                sampled.delta = true;
                Float w = pbrt_bdpt_mis_weight(&scene, &sampler, light, cam, &sampled, nullptr,
                                               2, s, 3 - s, crop);
                Float expected = (s == 1 ? crop * pc : pe) / total;
                EXPECT_NEAR_F64(w, expected, pbrt_gamma(8) * expected);
                sum += w;
                EXPECT_TRUE(sampled.delta && sampled.pdf_rev == (s == 1 ? 3 : 7));
                EXPECT_TRUE(light[1].delta && light[0].pdf_rev == 3 && light[1].pdf_rev == 5);
                EXPECT_TRUE(cam[1].delta && cam[0].pdf_rev == 7 && cam[1].pdf_rev == 9);
            }
            EXPECT_NEAR_F64(sum, 1, pbrt_gamma(8));
        }
    }
    pbrt_light_sampler_destroy(&sampler);
    pbrt_light_destroy(&point);
}

/* ============================================================================
 * Main Entry Point (Zero-CRT c_main)
 * ============================================================================ */

int c_main(int argc, char **argv) {
    c_printf("=== P5-B C23 BDPT, LightPath & MLT Integrator Parity Test Suite ===\n");
    TEST_RUN(point_medium_mis);
    TEST_RUN(portal_mis);
    TEST_RUN(camera_endpoint_area_alpha);
    TEST_RUN(direct_area_support);
    TEST_RUN(portal_first_scatter);
    TEST_RUN(mlt_bootstrap_sum);
    TEST_RUN(mlt_raster_and_budget);
    if (argc < 2 || !c_streq(argv[1], "--unit")) {
        TEST_RUN(cornell_bdpt_lightpath_mlt_parity);
        TEST_RUN(552_spp_and_crop_splat_invariance);
        TEST_RUN(385_veach_correct_shading_normal);
        TEST_RUN(media_interface_infinite_dispersive);
        TEST_RUN(bdpt_single_scatter);
    }

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
