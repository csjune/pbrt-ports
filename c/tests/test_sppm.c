/*
 * tests/test_sppm.c — Zero-CRT C23 SPPM Integrator Verification & Parity Test Suite
 *
 * Tests:
 *   1. Cornell Box: 0 NaNs/Infs, strict monotonic radius shrinkage, color bleeding,
 *      and < 2% mean RGB parity against an independent unbiased MIS path tracer.
 *   2. Glass Sphere Caustic: smooth dielectric sphere (eta=1.5) focusing light onto
 *      diffuse floor inside its shadow — verifies sharp caustic peak > shadow ring,
 *      plus dispersive glass-BK7 (secondary wavelength termination) safety.
 *   3. Transparent "interface" boundary skipping, mirror reflection, and infinite/distant lights.
 *   4. Determinism, crop window, spp_override, and max_depth=0/1 edge cases.
 */
#include "integrators/integrator.h"
#include "scene/scene.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

extern void pbrt_sppm_get_last_radius_history(Float *out_mean, Float *out_max, i32 max_n, i32 *out_n);

/* ============================================================================
 * Synthetic Scenes
 * ============================================================================ */

/* Classic Cornell Box (camera at z = -3.4 looking toward +z, box in [-1, 1]^3) */
static const char CORNELL_BOX_PBRT[] =
    "Integrator \"sppm\" \"integer maxdepth\" 5 \"integer photonsperiteration\" 32768 \"float radius\" 0.25\n"
    "Sampler \"halton\" \"integer pixelsamples\" 32\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"cornell_sppm.exr\"\n"
    "LookAt 0 0 -3.4   0 0 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 42\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"white\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n"
    "MakeNamedMaterial \"red\"   \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.75 0.12 0.12 ]\n"
    "MakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.12 0.75 0.12 ]\n"
    "# Floor (y = -1, normal +y)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 -1 -1  1 -1 -1  1 -1 1  -1 -1 1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Ceiling (y = +1, normal -y)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 1 -1  1 1 -1  1 1 1  -1 1 1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# Back wall (z = +1, normal -z)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 -1 1  1 -1 1  1 1 1  -1 1 1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Left wall (x = -1, red, normal +x)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"red\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 -1 -1  -1 -1 1  -1 1 1  -1 1 -1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Right wall (x = +1, green, normal -x)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"green\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ 1 -1 -1  1 -1 1  1 1 1  1 1 -1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "# Inner diffuse sphere on floor\n"
    "AttributeBegin\n"
    "  Translate 0.0 -0.65 0.15\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"sphere\" \"float radius\" 0.35\n"
    "AttributeEnd\n"
    "# Ceiling area light (y = 0.99, facing -y into the box)\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"rgb L\" [ 16 15 13 ] \"bool twosided\" false\n"
    "  NamedMaterial \"white\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -0.35 0.99 -0.35  0.35 0.99 -0.35  0.35 0.99 0.35  -0.35 0.99 0.35 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n";

/* Glass Sphere Caustic Scene: small point light directly above a refractive glass sphere
 * sitting on a diffuse white floor inside a dark-walled box -> strong focused caustic right
 * beneath the sphere inside its opaque direct-shadow disk! */
static const char CAUSTIC_SCENE_PBRT[] =
    "Integrator \"sppm\" \"integer maxdepth\" 5 \"integer photonsperiteration\" 65536 \"float radius\" 0.18\n"
    "Sampler \"halton\" \"integer pixelsamples\" 24\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 64 \"integer yresolution\" 64 \"string filename\" \"caustic_sppm.exr\"\n"
    "LookAt 0 1.3 -2.2   0 -0.95 0.0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"floor\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n"
    "MakeNamedMaterial \"wall\"  \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.08 0.08 0.08 ]\n"
    "MakeNamedMaterial \"glass\" \"string type\" \"dielectric\" \"float eta\" 1.5 \"float roughness\" 0.0\n"
    "# Point light directly above the glass sphere at (0, 2.0, 0)\n"
    "LightSource \"point\" \"point3 from\" [ 0 2.0 0 ] \"rgb I\" [ 20 20 20 ]\n"
    "# Large diffuse floor at y = -1.0\n"
    "AttributeBegin\n"
    "  NamedMaterial \"floor\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -3 -1 -3  3 -1 -3  3 -1 3  -3 -1 3 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Back wall\n"
    "AttributeBegin\n"
    "  NamedMaterial \"wall\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -3 -1 3  3 -1 3  3 3 3  -3 3 3 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Refractive glass sphere hovering slightly above the floor so focal spot lands on floor!\n"
    "# Sphere center at (0, -0.35, 0), radius 0.45 -> bottom at y = -0.80, floor at y = -1.0\n"
    "# Paraxial focal distance for n=1.5 sphere of radius R=0.45 from source at d=2.35 is ~0.27 below bottom!\n"
    "AttributeBegin\n"
    "  Translate 0.0 -0.35 0.0\n"
    "  NamedMaterial \"glass\"\n"
    "  Shape \"sphere\" \"float radius\" 0.45\n"
    "AttributeEnd\n";

/* Dispersive glass-BK7 caustic scene (exercises secondary wavelength termination in SPPM!) */
static const char DISPERSIVE_CAUSTIC_PBRT[] =
    "Integrator \"sppm\" \"integer maxdepth\" 5 \"integer photonsperiteration\" 16384 \"float radius\" 0.2\n"
    "Sampler \"halton\" \"integer pixelsamples\" 12\n"
    "PixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32\n"
    "LookAt 0 1.3 -2.2   0 -0.95 0.0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 45\n"
    "WorldBegin\n"
    "MakeNamedMaterial \"floor\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n"
    "MakeNamedMaterial \"bk7\"   \"string type\" \"dielectric\" \"spectrum eta\" \"glass-BK7\" \"float roughness\" 0.0\n"
    "LightSource \"point\" \"point3 from\" [ 0 2.0 0 ] \"rgb I\" [ 20 20 20 ]\n"
    "AttributeBegin\n"
    "  NamedMaterial \"floor\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -3 -1 -3  3 -1 -3  3 -1 3  -3 -1 3 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Translate 0.0 -0.35 0.0\n"
    "  NamedMaterial \"bk7\"\n"
    "  Shape \"sphere\" \"float radius\" 0.45\n"
    "AttributeEnd\n";

/* Transparent interface + mirror + infinite/distant light scene */
static const char INTERFACE_MIRROR_PBRT[] =
    "Integrator \"sppm\" \"integer maxdepth\" 5 \"integer photonsperiteration\" 8192 \"float radius\" 0.3\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 8\n"
    "PixelFilter \"gaussian\" \"float xradius\" 1.5 \"float yradius\" 1.5 \"float sigma\" 0.5\n"
    "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32\n"
    "LookAt 0 0 -3.0   0 0 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 50\n"
    "WorldBegin\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.35 0.4 0.5 ]\n"
    "LightSource \"distant\" \"point3 from\" [ 2 4 -2 ] \"point3 to\" [ 0 0 0 ] \"rgb L\" [ 2.0 1.9 1.8 ]\n"
    "MakeNamedMaterial \"iface\" \"string type\" \"interface\"\n"
    "MakeNamedMaterial \"diff\"  \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.7 0.5 0.3 ]\n"
    "MakeNamedMaterial \"mirror\" \"string type\" \"conductor\" \"rgb reflectance\" [ 0.9 0.9 0.9 ] \"float roughness\" 0.0\n"
    "# Transparent interface sphere right in front of the diffuse wall & mirror\n"
    "AttributeBegin\n"
    "  Translate 0 0 -1.0\n"
    "  NamedMaterial \"iface\"\n"
    "  Shape \"sphere\" \"float radius\" 0.6\n"
    "AttributeEnd\n"
    "# Floor\n"
    "AttributeBegin\n"
    "  NamedMaterial \"diff\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -2 -1 -2  2 -1 -2  2 -1 2  -2 -1 2 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n"
    "# Mirror back wall\n"
    "AttributeBegin\n"
    "  NamedMaterial \"mirror\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -1 -1 1  1 -1 1  1 1 1  -1 1 1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2 ]\n"
    "AttributeEnd\n";

/* ============================================================================
 * Independent Unbiased Reference Path Tracer (for < 2% Cornell Box Parity)
 * ============================================================================ */

typedef struct RefPTCtx {
    const PbrtScene *scene;
    i32              spp;
    i32              max_depth;
    Vec3f           *out_rgb;
} RefPTCtx;

static void ref_pt_worker(i32 tx0, i32 ty0, i32 tx1, i32 ty1, i32 tid, void *raw) {
    (void)tid;
    const RefPTCtx *ctx = (const RefPTCtx *)raw;
    const PbrtScene *scene = ctx->scene;
    Bounds2i pb = scene->film.pixel_bounds;
    i32 w = pb.pmax.x - pb.pmin.x;

    for (i32 py = ty0; py < ty1; ++py) {
        for (i32 px = tx0; px < tx1; ++px) {
            PbrtRNG rng = pbrt_rng_make(pbrt_hash_i32_3(px, py, 1337), 42ULL);
            f64 sum_r = 0.0, sum_g = 0.0, sum_b = 0.0;

            for (i32 s = 0; s < ctx->spp; ++s) {
                PbrtCameraSample cs = {
                    .p_film = vec2((Float)px + pbrt_rng_f32(&rng), (Float)py + pbrt_rng_f32(&rng)),
                    .p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5)),
                    .time   = PBRT_F(0.5),
                    .filter_weight = PBRT_F(1.0),
                };
                SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene->film, pbrt_rng_f32(&rng));
                Ray ray = {};
                Float cw = pbrt_camera_generate_ray(&scene->camera, cs, &swl, &ray);
                if (!(cw > PBRT_F(0.0))) continue;

                SampledSpectrum L = spec_zero();
                SampledSpectrum beta = spec_splat(cw);
                bool spec_bounce = true;
                Float p_b = PBRT_F(0.0);
                PbrtLightSampleCtx prev_ctx = {};

                for (i32 depth = 0; ; ++depth) {
                    SurfaceInteraction si;
                    Float t_hit = PBRT_INF;
                    if (!pbrt_scene_intersect(scene, ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit)) {
                        for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                            i32 ilid = scene->infinite_lights[i];
                            SampledSpectrum Le = pbrt_light_le(&scene->lights[ilid], ray, &swl);
                            if (depth == 0 || spec_bounce) {
                                L = L + beta * Le;
                            } else {
                                Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_ctx, ilid) *
                                          pbrt_light_pdf_li(&scene->lights[ilid], prev_ctx, ray.d, true);
                                L = L + beta * (pbrt_power_heuristic(1, p_b, 1, p_l) * Le);
                            }
                        }
                        break;
                    }

                    PbrtBSDF bsdf;
                    if (!pbrt_scene_eval_bsdf(scene, &si, &swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
                        ray = pbrt_spawn_ray(si.p, si.p_err, si.n, ray.time, ray.d, -1);
                        --depth;
                        continue;
                    }

                    Vec3f wo = v3_neg(ray.d);
                    if (si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
                        const PbrtLight *alt = &scene->lights[si.area_light_id];
                        SampledSpectrum Le = pbrt_light_l_area(alt, si.p, si.n, si.uv, wo, &swl,
                                                               nullptr, nullptr);
                        if (spec_any_nonzero(Le)) {
                            if (depth == 0 || spec_bounce) {
                                L = L + beta * Le;
                            } else {
                                Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_ctx,
                                                                 si.area_light_id) *
                                          pbrt_light_pdf_li(alt, prev_ctx, ray.d, true);
                                L = L + beta * (pbrt_power_heuristic(1, p_b, 1, p_l) * Le);
                            }
                        }
                    }

                    if (depth >= ctx->max_depth)
                        break;

                    /* Direct lighting (NEE + MIS) */
                    u32 flags = pbrt_bsdf_flags(&bsdf);
                    if (bxdf_is_non_specular(flags) && scene->n_lights > 0) {
                        PbrtLightSampleCtx lctx = pbrt_light_ctx_from_si(&si);
                        lctx.p = pbrt_offset_ray_origin(si.p, si.p_err, si.n, si.wo);
                        lctx.p_err = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
                        i32 lid = -1;
                        Float pmf = PBRT_F(0.0);
                        if (pbrt_light_sampler_sample(&scene->light_sampler, lctx,
                                                      pbrt_rng_f32(&rng), &lid, &pmf) &&
                            lid >= 0 && pmf > PBRT_F(0.0)) {
                            PbrtLightLiSample ls = pbrt_light_sample_li(
                                &scene->lights[lid], lctx,
                                vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)), &swl, true,
                                nullptr, nullptr);
                            if (ls.valid && ls.pdf > PBRT_F(0.0) && spec_any_nonzero(ls.L)) {
                                SampledSpectrum f =
                                    pbrt_bsdf_f(&bsdf, wo, ls.wi, PBRT_TRANSPORT_RADIANCE) *
                                    v3_abs_dot(ls.wi, si.shading.n);
                                if (spec_any_nonzero(f)) {
                                    Vec3f pf = pbrt_offset_ray_origin(si.p, si.p_err, si.n,
                                                                      v3_sub(ls.p_light, si.p));
                                    Vec3f pt = pbrt_offset_ray_origin(
                                        ls.p_light, ls.p_light_err, ls.n_light,
                                        v3_sub(pf, ls.p_light));
                                    Vec3f seg = v3_sub(pt, pf);
                                    Float dist = v3_len(seg);
                                    bool occ = (dist > PBRT_F(0.0)) && pbrt_scene_intersect_p(
                                        scene, ray_make(pf, v3_scale(seg, PBRT_F(1.0) / dist), ray.time, -1),
                                        dist * (PBRT_F(1.0) - PBRT_F(1e-4)), PBRT_ALPHA_U_HASH);
                                    if (!occ) {
                                        Float p_l = pmf * ls.pdf;
                                        Float w_l = ls.is_delta
                                                      ? PBRT_F(1.0)
                                                      : pbrt_power_heuristic(
                                                            1, p_l, 1,
                                                            pbrt_bsdf_pdf(&bsdf, wo, ls.wi,
                                                                          PBRT_TRANSPORT_RADIANCE,
                                                                          PBRT_RT_ALL));
                                        L = L + beta * ls.L * f * (w_l / p_l);
                                    }
                                }
                            }
                        }
                    }

                    /* Indirect bounce */
                    BSDFSample bs = pbrt_bsdf_sample_f(
                        &bsdf, wo, pbrt_rng_f32(&rng),
                        vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)),
                        PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
                    if (!bs.valid || !(bs.pdf > PBRT_F(0.0)) || !spec_any_nonzero(bs.f))
                        break;

                    spec_bounce = bxdf_is_specular(bs.flags);
                    beta = beta * bs.f * (v3_abs_dot(bs.wi, si.shading.n) / bs.pdf);
                    p_b = bs.pdf_is_proportional
                              ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
                              : bs.pdf;
                    ray = pbrt_spawn_ray(si.p, si.p_err, si.n, ray.time, bs.wi, -1);
                    prev_ctx = pbrt_light_ctx_from_si(&si);
                }

                Vec3f rgb = pbrt_film_to_output_rgb(&scene->film, L, &swl);
                if (cf_isfinite(rgb.x) && cf_isfinite(rgb.y) && cf_isfinite(rgb.z)) {
                    sum_r += (f64)rgb.x;
                    sum_g += (f64)rgb.y;
                    sum_b += (f64)rgb.z;
                }
            }

            f64 inv = 1.0 / (f64)ctx->spp;
            usize idx = (usize)(py - pb.pmin.y) * (usize)w + (usize)(px - pb.pmin.x);
            ctx->out_rgb[idx] = vec3((Float)(sum_r * inv), (Float)(sum_g * inv), (Float)(sum_b * inv));
        }
    }
}

/* ============================================================================
 * Film Inspection Helpers
 * ============================================================================ */

typedef struct FilmSummary {
    f64 mean_r, mean_g, mean_b;
    Float max_val;
    i64 nan_or_inf_count;
    i64 neg_count;
} FilmSummary;

static FilmSummary summarize_film(const PbrtFilm *film, Float splat_scale) {
    FilmSummary s = {};
    Bounds2i pb = film->pixel_bounds;
    i64 n = 0;
    for (i32 y = pb.pmin.y; y < pb.pmax.y; ++y) {
        for (i32 x = pb.pmin.x; x < pb.pmax.x; ++x) {
            Vec3f c = pbrt_film_get_pixel_rgb(film, pt2i(x, y), splat_scale);
            if (!cf_isfinite(c.x) || !cf_isfinite(c.y) || !cf_isfinite(c.z)) {
                ++s.nan_or_inf_count;
                continue;
            }
            if (c.x < -PBRT_F(1e-3) || c.y < -PBRT_F(1e-3) || c.z < -PBRT_F(1e-3))
                ++s.neg_count;
            s.mean_r += (f64)c.x;
            s.mean_g += (f64)c.y;
            s.mean_b += (f64)c.z;
            Float m = cf_max(c.x, cf_max(c.y, c.z));
            if (m > s.max_val) s.max_val = m;
            ++n;
        }
    }
    if (n > 0) {
        s.mean_r /= (f64)n;
        s.mean_g /= (f64)n;
        s.mean_b /= (f64)n;
    }
    return s;
}

/* ============================================================================
 * Test 1: Cornell Box SPPM vs Unbiased Reference Path Tracer + Radius Shrinkage
 * ============================================================================ */

static void test_sppm_roulette_floor(void) {
    EXPECT_TRUE(pbrt_sppm_roulette_probability(PBRT_F(0.96875)) == (Float)0x1.99999ap-5);
    EXPECT_TRUE(pbrt_sppm_roulette_probability(PBRT_F(0.875)) == PBRT_F(0.125));
}

static void test_cornell_box_sppm_parity(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};

    bool ok = pbrt_scene_build_string(CORNELL_BOX_PBRT, strlen(CORNELL_BOX_PBRT),
                                      "cornell_sppm.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    cornell build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    EXPECT_EQ_I64(scene.integrator.kind, PBRT_INTEGRATOR_SPPM);
    EXPECT_EQ_I64(scene.integrator.max_depth, 5);
    EXPECT_EQ_I64(scene.integrator.photons_per_iter, 32768);
    EXPECT_NEAR_F32(scene.integrator.radius, PBRT_F(0.25), PBRT_F(1e-6));

    PbrtRenderStats stats = {};
    pbrt_integrate_sppm(&scene, &opts, &stats);

    EXPECT_TRUE(stats.render_time_sec > 0.0);
    EXPECT_TRUE(stats.total_rays > 0);
    EXPECT_EQ_I64(stats.samples_completed, 64LL * 64LL * 32LL);
    EXPECT_NEAR_F32(stats.splat_scale, PBRT_F(1.0), PBRT_F(1e-6));

    /* Verify strict monotonic radius shrinkage across all 32 iterations */
    Float mean_r[64] = {}, max_r[64] = {};
    i32 hist_n = 0;
    pbrt_sppm_get_last_radius_history(mean_r, max_r, 64, &hist_n);
    EXPECT_EQ_I64(hist_n, 32);
    EXPECT_TRUE(mean_r[0] < PBRT_F(0.25));
    bool mono = true;
    for (i32 i = 1; i < hist_n; ++i) {
        if (!(mean_r[i] < mean_r[i - 1])) {
            mono = false;
            c_eprintf("    radius not shrinking at iter %d: %g >= %g\n",
                      i, (f64)mean_r[i], (f64)mean_r[i - 1]);
            break;
        }
    }
    EXPECT_TRUE(mono);
    EXPECT_TRUE(mean_r[hist_n - 1] < PBRT_F(0.70) * PBRT_F(0.25));

    FilmSummary sppm_sum = summarize_film(&scene.film, stats.splat_scale);
    EXPECT_EQ_I64(sppm_sum.nan_or_inf_count, 0);
    EXPECT_TRUE(sppm_sum.mean_r > 0.1 && sppm_sum.mean_g > 0.1 && sppm_sum.mean_b > 0.1);

    /* Check left-vs-right color bleeding: left half of image should be redder, right greener */
    f64 left_r = 0.0, left_g = 0.0, right_r = 0.0, right_g = 0.0;
    for (i32 y = 16; y < 48; ++y) {
        for (i32 x = 4; x < 24; ++x) {
            Vec3f c = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), stats.splat_scale);
            left_r += c.x; left_g += c.y;
        }
        for (i32 x = 40; x < 60; ++x) {
            Vec3f c = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), stats.splat_scale);
            right_r += c.x; right_g += c.y;
        }
    }
    EXPECT_TRUE(left_r > left_g * 1.4);
    EXPECT_TRUE(right_g > right_r * 1.4);

    /* Independent unbiased Path Tracer reference (128 spp, same max_depth=5) */
    usize npix = (usize)scene.film.width * (usize)scene.film.height;
    Vec3f *ref_buf = (Vec3f *)sys_alloc_zero(npix * sizeof(Vec3f));
    EXPECT_TRUE(ref_buf != nullptr);
    RefPTCtx pt_ctx = { .scene = &scene, .spp = 128, .max_depth = 5, .out_rgb = ref_buf };
    Bounds2i pb = scene.film.pixel_bounds;
    sys_parallel_for_2d(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y, 16, 16, ref_pt_worker, &pt_ctx);

    f64 ref_r = 0.0, ref_g = 0.0, ref_b = 0.0;
    for (usize i = 0; i < npix; ++i) {
        ref_r += (f64)ref_buf[i].x;
        ref_g += (f64)ref_buf[i].y;
        ref_b += (f64)ref_buf[i].z;
    }
    ref_r /= (f64)npix;
    ref_g /= (f64)npix;
    ref_b /= (f64)npix;
    sys_free(ref_buf);

    f64 rel_r = c_fabs(sppm_sum.mean_r - ref_r) / f64_max(ref_r, 1e-6);
    f64 rel_g = c_fabs(sppm_sum.mean_g - ref_g) / f64_max(ref_g, 1e-6);
    f64 rel_b = c_fabs(sppm_sum.mean_b - ref_b) / f64_max(ref_b, 1e-6);

    c_printf("    cornell SPPM mean=(%.4f, %.4f, %.4f) vs RefPT=(%.4f, %.4f, %.4f) "
             "rel_err=(%.2f%%, %.2f%%, %.2f%%) r=%.4f->%.4f (%.3fs, %lld rays)\n",
             sppm_sum.mean_r, sppm_sum.mean_g, sppm_sum.mean_b,
             ref_r, ref_g, ref_b,
             rel_r * 100.0, rel_g * 100.0, rel_b * 100.0,
             (f64)mean_r[0], (f64)mean_r[hist_n - 1],
             stats.render_time_sec, (long long)stats.total_rays);

    EXPECT_TRUE(rel_r < 0.02);
    EXPECT_TRUE(rel_g < 0.02);
    EXPECT_TRUE(rel_b < 0.02);

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * Test 2: Glass Sphere Caustic Formation (+ Dispersive Glass-BK7)
 * ============================================================================ */

static void test_glass_sphere_caustic(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};

    bool ok = pbrt_scene_build_string(CAUSTIC_SCENE_PBRT, strlen(CAUSTIC_SCENE_PBRT),
                                      "caustic_sppm.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    caustic build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    PbrtRenderStats stats = {};
    pbrt_integrate_sppm(&scene, &opts, &stats);

    FilmSummary sum = summarize_film(&scene.film, stats.splat_scale);
    EXPECT_EQ_I64(sum.nan_or_inf_count, 0);

    /* Verify monotonic radius shrinkage on caustic scene */
    Float mean_r[64] = {};
    i32 hist_n = 0;
    pbrt_sppm_get_last_radius_history(mean_r, nullptr, 64, &hist_n);
    EXPECT_EQ_I64(hist_n, 24);
    EXPECT_TRUE(mean_r[hist_n - 1] < mean_r[0]);

    /*
     * Camera looks at (0, -0.95, 0) from (0, 1.3, -2.2):
     *   - Center of image (x in [28..35], y in [28..35]) views the floor directly
     *     under the glass sphere where refracted photons focus into a bright caustic!
     *   - Mid-ring (radius 7..12 px from center on the floor) is in the sphere's direct
     *     shadow (point light blocked by sphere) with much lower luminance!
     *   - Also verify via direct-only SPPM (max_depth=1) that the center would be DARK
     *     without indirect caustic photons!
     */
    f64 caustic_core_max = 0.0, caustic_core_sum = 0.0;
    i32 caustic_core_n = 0;
    f64 shadow_ring_sum = 0.0;
    i32 shadow_ring_n = 0;
    for (i32 y = 16; y < 52; ++y) {
        for (i32 x = 16; x < 48; ++x) {
            Vec3f c = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), stats.splat_scale);
            f64 luma = 0.2126 * (f64)c.x + 0.7152 * (f64)c.y + 0.0722 * (f64)c.z;
            i32 dx = x - 32, dy = y - 34;
            i32 d2 = dx * dx + dy * dy;
            if (d2 <= 16) { /* within 4 px of caustic center under sphere */
                if (luma > caustic_core_max) caustic_core_max = luma;
                caustic_core_sum += luma;
                ++caustic_core_n;
            } else if (d2 >= 64 && d2 <= 121 && y >= 32) { /* shadow ring on floor */
                shadow_ring_sum += luma;
                ++shadow_ring_n;
            }
        }
    }
    f64 caustic_core_mean = caustic_core_sum / (f64)i32_max(caustic_core_n, 1);
    f64 shadow_ring_mean  = shadow_ring_sum  / (f64)i32_max(shadow_ring_n, 1);

    /* Render same caustic scene with max_depth=1 (no indirect photons!) to prove caustic comes from SPPM photons */
    scene.integrator.max_depth = 1;
    PbrtRenderStats stats_dir = {};
    pbrt_integrate_sppm(&scene, &opts, &stats_dir);
    f64 dir_core_sum = 0.0;
    for (i32 y = 30; y <= 38; ++y) {
        for (i32 x = 28; x <= 36; ++x) {
            i32 dx = x - 32, dy = y - 34;
            if (dx * dx + dy * dy <= 16) {
                Vec3f c = pbrt_film_get_pixel_rgb(&scene.film, pt2i(x, y), stats_dir.splat_scale);
                dir_core_sum += 0.2126 * (f64)c.x + 0.7152 * (f64)c.y + 0.0722 * (f64)c.z;
            }
        }
    }
    f64 dir_core_mean = dir_core_sum / (f64)i32_max(caustic_core_n, 1);

    c_printf("    caustic core: max=%.3f mean=%.3f | shadow_ring=%.3f | direct_only_core=%.3f "
             "| r=%.4f->%.4f (%.3fs)\n",
             caustic_core_max, caustic_core_mean, shadow_ring_mean, dir_core_mean,
             (f64)mean_r[0], (f64)mean_r[hist_n - 1], stats.render_time_sec);

    /* Caustic core MUST be dramatically brighter than both direct-only core and shadow ring! */
    EXPECT_TRUE(caustic_core_max > 2.0);
    EXPECT_TRUE(caustic_core_mean > 3.0 * f64_max(dir_core_mean, 0.05));
    EXPECT_TRUE(caustic_core_max > 2.5 * f64_max(shadow_ring_mean, 0.05));

    pbrt_scene_destroy(&scene);

    /* Dispersive glass-BK7 caustic check (secondary wavelength termination path) */
    PbrtScene dscene = {};
    ok = pbrt_scene_build_string(DISPERSIVE_CAUSTIC_PBRT, strlen(DISPERSIVE_CAUSTIC_PBRT),
                                 "disp_caustic.pbrt", &opts, &dscene, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        PbrtRenderStats dstats = {};
        pbrt_integrate_sppm(&dscene, &opts, &dstats);
        FilmSummary dsum = summarize_film(&dscene.film, dstats.splat_scale);
        EXPECT_EQ_I64(dsum.nan_or_inf_count, 0);
        EXPECT_TRUE(dsum.max_val > PBRT_F(1.0));
        pbrt_scene_destroy(&dscene);
    }
}

/* ============================================================================
 * Test 3: Transparent "interface", Mirror & Infinite/Distant Lights
 * ============================================================================ */

static void test_interface_mirror_and_infinite_lights(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};

    bool ok = pbrt_scene_build_string(INTERFACE_MIRROR_PBRT, strlen(INTERFACE_MIRROR_PBRT),
                                      "iface_mirror.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    iface_mirror build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    if (!ok) return;

    PbrtRenderStats stats = {};
    pbrt_integrate_sppm(&scene, &opts, &stats);

    FilmSummary sum = summarize_film(&scene.film, stats.splat_scale);
    EXPECT_EQ_I64(sum.nan_or_inf_count, 0);
    EXPECT_TRUE(sum.mean_r > 0.1 && sum.mean_g > 0.1 && sum.mean_b > 0.1);

    /* Center pixel looks straight through the transparent interface sphere at the mirror wall!
     * It must NOT be black (must skip interface and reflect sky/floor). */
    Vec3f center = pbrt_film_get_pixel_rgb(&scene.film, pt2i(16, 16), stats.splat_scale);
    EXPECT_TRUE(cf_isfinite(center.x) && cf_isfinite(center.y) && cf_isfinite(center.z));
    EXPECT_TRUE(center.x + center.y + center.z > PBRT_F(0.2));

    c_printf("    iface+mirror mean=(%.4f, %.4f, %.4f) center=(%.4f, %.4f, %.4f) (%.3fs)\n",
             sum.mean_r, sum.mean_g, sum.mean_b,
             (f64)center.x, (f64)center.y, (f64)center.z, stats.render_time_sec);

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * Test 4: Determinism, Crop Window, spp_override & max_depth=0/1 Edge Cases
 * ============================================================================ */

static void test_determinism_and_edge_cases(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.spp_override = 8;
    opts.has_pixel_bounds = true;
    opts.pixel_bounds = (Bounds2i){ pt2i(16, 16), pt2i(48, 48) };

    PbrtScene scene1 = {}, scene2 = {};
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_scene_build_string(CORNELL_BOX_PBRT, strlen(CORNELL_BOX_PBRT),
                                        "det1.pbrt", &opts, &scene1, &err));
    EXPECT_TRUE(pbrt_scene_build_string(CORNELL_BOX_PBRT, strlen(CORNELL_BOX_PBRT),
                                        "det2.pbrt", &opts, &scene2, &err));

    PbrtRenderStats s1 = {}, s2 = {};
    pbrt_integrate_sppm(&scene1, &opts, &s1);
    pbrt_integrate_sppm(&scene2, &opts, &s2);

    EXPECT_EQ_I64(s1.samples_completed, 32LL * 32LL * 8LL);
    FilmSummary f1 = summarize_film(&scene1.film, s1.splat_scale);
    FilmSummary f2 = summarize_film(&scene2.film, s2.splat_scale);
    EXPECT_EQ_I64(f1.nan_or_inf_count, 0);
    EXPECT_EQ_I64(f2.nan_or_inf_count, 0);
    EXPECT_EQ_I64(s1.total_rays, s2.total_rays);
    for (i32 y = 16; y < 48; ++y) {
        for (i32 x = 16; x < 48; ++x) {
            Vec3f a = pbrt_film_get_pixel_rgb(&scene1.film, pt2i(x, y), s1.splat_scale);
            Vec3f b = pbrt_film_get_pixel_rgb(&scene2.film, pt2i(x, y), s2.splat_scale);
            EXPECT_EQ_I64(Float_to_bits(a.x), Float_to_bits(b.x));
            EXPECT_EQ_I64(Float_to_bits(a.y), Float_to_bits(b.y));
            EXPECT_EQ_I64(Float_to_bits(a.z), Float_to_bits(b.z));
        }
    }

    /* max_depth = 0: only directly visible emissive surfaces, 0 NaNs */
    scene1.integrator.max_depth = 0;
    opts.spp_override = 4;
    pbrt_integrate_sppm(&scene1, &opts, &s1);
    FilmSummary f0 = summarize_film(&scene1.film, s1.splat_scale);
    EXPECT_EQ_I64(f0.nan_or_inf_count, 0);
    EXPECT_TRUE(f0.mean_r < f1.mean_r);

    pbrt_scene_destroy(&scene1);
    pbrt_scene_destroy(&scene2);
}

/* ============================================================================
 * Zero-CRT Entry Point (c_main)
 * ============================================================================ */

int c_main(int argc, char **argv) {
    if (argc > 1 && c_streq(argv[1], "dump_cornell")) {
        /* Optional mode: render Cornell box to EXR & print exact mean RGB for external parity check */
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtScene scene = {};
        PbrtParseError err = {};
        if (!pbrt_scene_build_string(CORNELL_BOX_PBRT, strlen(CORNELL_BOX_PBRT),
                                     "cornell_sppm.pbrt", &opts, &scene, &err)) {
            c_eprintf("build failed: %s\n", err.message);
            return 1;
        }
        PbrtRenderStats stats = {};
        pbrt_integrate_sppm(&scene, &opts, &stats);
        FilmSummary sum = summarize_film(&scene.film, stats.splat_scale);
        c_printf("SPPM_CORNELL mean=(%.6f, %.6f, %.6f) nans=%lld time=%.4fs\n",
                 sum.mean_r, sum.mean_g, sum.mean_b, (long long)sum.nan_or_inf_count,
                 stats.render_time_sec);
        if (argc > 2 && argv[2] && argv[2][0]) {
            (void)pbrt_film_write_image(&scene.film, argv[2], stats.splat_scale);
        }
        pbrt_scene_destroy(&scene);
        return 0;
    }

    c_printf("=== P5-C C23 SPPM Integrator Verification & Parity Suite ===\n");
    TEST_RUN(sppm_roulette_floor);
    TEST_RUN(cornell_box_sppm_parity);
    TEST_RUN(glass_sphere_caustic);
    TEST_RUN(interface_mirror_and_infinite_lights);
    TEST_RUN(determinism_and_edge_cases);
    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
