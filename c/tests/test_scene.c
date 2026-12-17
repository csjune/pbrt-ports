/*
 * tests/test_scene.c — Zero-CRT C23 Scene Builder, Asset Loader & Real-Scene Tests
 *
 * Tests:
 *   1. Synthetic comprehensive Cornell-style scene (all materials, procedural textures,
 *      lights, media, shapes, 2-level instancing, CameraWorld, intersect, intersect_p,
 *      intersect_tr, tr_visibility, eval_bsdf, force_diffuse, sample_bssrdf_sp).
 *   2. 10 real PBRT-v4 production scenes (build, 64x64 camera-ray trace, BSDF/BSSRDF/
 *      medium/Ptex/instancing verification, timings, clean destroy).
 */
#include "scene/scene.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Synthetic Comprehensive Scene Test
 * ============================================================================ */

static const char SYNTH_SCENE_PBRT[] =
    "Integrator \"volpath\" \"integer maxdepth\" 6 \"string lightsampler\" \"bvh\"\n"
    "Sampler \"zsobol\" \"integer pixelsamples\" 16\n"
    "PixelFilter \"mitchell\" \"float xradius\" 2 \"float yradius\" 2\n"
    "Film \"rgb\" \"integer xresolution\" 128 \"integer yresolution\" 128 \"string filename\" \"synth.exr\"\n"
    "LookAt 0 0 -10   0 0 0   0 1 0\n"
    "Camera \"perspective\" \"float fov\" 55\n"
    "\n"
    "WorldBegin\n"
    "\n"
    "# Media (homogeneous, uniformgrid, rgbgrid)\n"
    "MakeNamedMedium \"fog\" \"string type\" \"homogeneous\"\n"
    "    \"rgb sigma_a\" [ 0.4 0.4 0.4 ] \"rgb sigma_s\" [ 0.6 0.6 0.6 ] \"float g\" 0.0\n"
    "MakeNamedMedium \"ugrid\" \"string type\" \"uniformgrid\"\n"
    "    \"integer nx\" 2 \"integer ny\" 2 \"integer nz\" 2\n"
    "    \"float density\" [ 0.1 0.2 0.3 0.4 0.5 0.6 0.7 0.8 ]\n"
    "    \"point3 p0\" [ -1 -1 -1 ] \"point3 p1\" [ 1 1 1 ]\n"
    "MakeNamedMedium \"rgrid\" \"string type\" \"rgbgrid\"\n"
    "    \"integer nx\" 1 \"integer ny\" 1 \"integer nz\" 1\n"
    "    \"rgb sigma_a\" [ 0.2 0.1 0.05 ] \"rgb sigma_s\" [ 0.5 0.5 0.5 ]\n"
    "    \"point3 p0\" [ -1 -1 -1 ] \"point3 p1\" [ 1 1 1 ]\n"
    "\n"
    "# Procedural Float & Spectrum Textures\n"
    "Texture \"f_const\" \"float\" \"constant\" \"float value\" 0.25\n"
    "Texture \"f_scale\" \"float\" \"scale\" \"texture tex\" \"f_const\" \"float scale\" 0.5\n"
    "Texture \"f_mix\" \"float\" \"mix\" \"texture tex1\" \"f_const\" \"texture tex2\" \"f_scale\" \"float amount\" 0.5\n"
    "Texture \"f_dirmix\" \"float\" \"directionmix\" \"float tex1\" 0.1 \"float tex2\" 0.4 \"vector3 dir\" [ 0 1 0 ]\n"
    "Texture \"f_bilerp\" \"float\" \"bilerp\" \"float v00\" 0.05 \"float v01\" 0.15 \"float v10\" 0.25 \"float v11\" 0.35\n"
    "Texture \"f_check\" \"float\" \"checkerboard\" \"float tex1\" 0.1 \"float tex2\" 0.3 \"integer dimension\" 2\n"
    "Texture \"f_dots\" \"float\" \"dots\" \"float inside\" 0.2 \"float outside\" 0.05\n"
    "Texture \"f_fbm\" \"float\" \"fbm\" \"integer octaves\" 4 \"float roughness\" 0.5\n"
    "Texture \"f_wrink\" \"float\" \"wrinkled\" \"integer octaves\" 4\n"
    "Texture \"f_windy\" \"float\" \"windy\"\n"
    "Texture \"s_const\" \"spectrum\" \"constant\" \"rgb value\" [ 0.7 0.2 0.2 ]\n"
    "Texture \"s_scale\" \"spectrum\" \"scale\" \"texture tex\" \"s_const\" \"float scale\" 0.9\n"
    "Texture \"s_mix\" \"spectrum\" \"mix\" \"texture tex1\" \"s_const\" \"rgb tex2\" [ 0.2 0.7 0.2 ] \"float amount\" 0.5\n"
    "Texture \"s_dirmix\" \"spectrum\" \"directionmix\" \"rgb tex1\" [ 0.8 0.1 0.1 ] \"rgb tex2\" [ 0.1 0.1 0.8 ] \"vector3 dir\" [ 1 0 0 ]\n"
    "Texture \"s_bilerp\" \"spectrum\" \"bilerp\" \"rgb v00\" [ 0.8 0.2 0.2 ] \"rgb v01\" [ 0.2 0.8 0.2 ] \"rgb v10\" [ 0.2 0.2 0.8 ] \"rgb v11\" [ 0.8 0.8 0.2 ]\n"
    "Texture \"s_check\" \"spectrum\" \"checkerboard\" \"rgb tex1\" [ 0.8 0.8 0.8 ] \"rgb tex2\" [ 0.1 0.1 0.1 ] \"integer dimension\" 2\n"
    "Texture \"s_dots\" \"spectrum\" \"dots\" \"rgb inside\" [ 0.9 0.3 0.1 ] \"rgb outside\" [ 0.2 0.2 0.2 ]\n"
    "Texture \"s_marble\" \"spectrum\" \"marble\" \"integer octaves\" 4 \"float scale\" 1.0\n"
    "\n"
    "# Named Materials (covering all material kinds)\n"
    "MakeNamedMaterial \"m_diff\" \"string type\" \"diffuse\" \"texture reflectance\" \"s_check\"\n"
    "MakeNamedMaterial \"m_dtrans\" \"string type\" \"diffusetransmission\" \"rgb reflectance\" [ 0.3 0.3 0.3 ] \"rgb transmittance\" [ 0.2 0.2 0.2 ]\n"
    "MakeNamedMaterial \"m_cond\" \"string type\" \"conductor\" \"spectrum eta\" \"metal-Cu-eta\" \"spectrum k\" \"metal-Cu-k\" \"float roughness\" 0.15\n"
    "MakeNamedMaterial \"m_glass\" \"string type\" \"dielectric\" \"spectrum eta\" \"glass-BK7\" \"float roughness\" 0.0\n"
    "MakeNamedMaterial \"m_thin\" \"string type\" \"thindielectric\" \"float eta\" 1.5\n"
    "MakeNamedMaterial \"m_coatdiff\" \"string type\" \"coateddiffuse\" \"texture reflectance\" \"s_marble\" \"texture roughness\" \"f_bilerp\" \"float eta\" 1.5\n"
    "MakeNamedMaterial \"m_coatcond\" \"string type\" \"coatedconductor\" \"float interface.roughness\" 0.05 \"float conductor.roughness\" 0.2\n"
    "MakeNamedMaterial \"m_hair\" \"string type\" \"hair\" \"float eumelanin\" 1.2\n"
    "MakeNamedMaterial \"m_sss\" \"string type\" \"subsurface\" \"string name\" \"Skin1\" \"float scale\" 1.0 \"float roughness\" 0.1\n"
    "MakeNamedMaterial \"m_mix\" \"string type\" \"mix\" \"string materials\" [ \"m_diff\" \"m_cond\" ] \"float amount\" 0.5\n"
    "MakeNamedMaterial \"m_iface\" \"string type\" \"interface\"\n"
    "\n"
    "# Lights (infinite, distant, point, spot)\n"
    "LightSource \"infinite\" \"rgb L\" [ 0.2 0.2 0.25 ]\n"
    "LightSource \"distant\" \"point3 from\" [ 0 10 -5 ] \"point3 to\" [ 0 0 0 ] \"rgb L\" [ 1.0 0.95 0.9 ]\n"
    "LightSource \"point\" \"point3 from\" [ -4 4 -2 ] \"rgb I\" [ 10 10 10 ]\n"
    "LightSource \"spot\" \"point3 from\" [ 4 4 -2 ] \"point3 to\" [ 0 0 0 ] \"rgb I\" [ 15 12 10 ] \"float coneangle\" 35 \"float conedeltaangle\" 5\n"
    "\n"
    "# 1. Opaque diffuse back wall at world z = +4 (render z = +14)\n"
    "AttributeBegin\n"
    "  NamedMaterial \"m_diff\"\n"
    "  Shape \"trianglemesh\"\n"
    "    \"point3 P\" [ -8 -8 4  8 -8 4  8 8 4  -8 8 4 ]\n"
    "    \"point2 uv\" [ 0 0  1 0  1 1  0 1 ]\n"
    "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
    "AttributeEnd\n"
    "\n"
    "# 2. Transparent interface sphere at world (0, 0, 0) radius 1 enclosing homogeneous 'fog'\n"
    "AttributeBegin\n"
    "  MediumInterface \"fog\" \"\"\n"
    "  NamedMaterial \"m_iface\"\n"
    "  Shape \"sphere\" \"float radius\" 1.0\n"
    "AttributeEnd\n"
    "\n"
    "# 3. Dispersive glass-BK7 sphere at world (-3, 0, 0)\n"
    "AttributeBegin\n"
    "  Translate -3 0 0\n"
    "  NamedMaterial \"m_glass\"\n"
    "  Shape \"sphere\" \"float radius\" 0.9\n"
    "AttributeEnd\n"
    "\n"
    "# 4. Subsurface Skin1 sphere at world (+3, 0, 0)\n"
    "AttributeBegin\n"
    "  Translate 3 0 0\n"
    "  NamedMaterial \"m_sss\"\n"
    "  Shape \"sphere\" \"float radius\" 0.9\n"
    "AttributeEnd\n"
    "\n"
    "# 5. CoatedDiffuse with textured roughness sphere at world (-3, 2.5, 0)\n"
    "AttributeBegin\n"
    "  Translate -3 2.5 0\n"
    "  NamedMaterial \"m_coatdiff\"\n"
    "  Shape \"sphere\" \"float radius\" 0.7\n"
    "AttributeEnd\n"
    "\n"
    "# 6. MixMaterial sphere at world (0, 2.5, 0)\n"
    "AttributeBegin\n"
    "  Translate 0 2.5 0\n"
    "  NamedMaterial \"m_mix\"\n"
    "  Shape \"sphere\" \"float radius\" 0.7\n"
    "AttributeEnd\n"
    "\n"
    "# 7. BilinearMesh (4 vertices, no indices) + AreaLightSource ceiling light\n"
    "AttributeBegin\n"
    "  AreaLightSource \"diffuse\" \"blackbody L\" 5500 \"float power\" 100 \"bool twosided\" true\n"
    "  NamedMaterial \"m_diff\"\n"
    "  Shape \"bilinearmesh\"\n"
    "    \"point3 P\" [ -2 5 -1  2 5 -1  -2 5 2  2 5 2 ]\n"
    "AttributeEnd\n"
    "\n"
    "# 8. LoopSubdiv cube at world (+3, 2.5, 0) with CoatedConductor\n"
    "AttributeBegin\n"
    "  Translate 3 2.5 0\n"
    "  Scale 0.5 0.5 0.5\n"
    "  NamedMaterial \"m_coatcond\"\n"
    "  Shape \"loopsubdiv\" \"integer levels\" 1\n"
    "    \"point3 P\" [ -1 -1 -1  1 -1 -1  1 1 -1  -1 1 -1  -1 -1 1  1 -1 1  1 1 1  -1 1 1 ]\n"
    "    \"integer indices\" [ 0 2 1  0 3 2  4 5 6  4 6 7  0 1 5  0 5 4  2 3 7  2 7 6  0 4 7  0 7 3  1 2 6  1 6 5 ]\n"
    "AttributeEnd\n"
    "\n"
    "# 9. Cylinder + Disk + Curve (bspline hair)\n"
    "AttributeBegin\n"
    "  Translate -3 -2.5 0\n"
    "  NamedMaterial \"m_dtrans\"\n"
    "  Shape \"cylinder\" \"float radius\" 0.4 \"float zmin\" -0.5 \"float zmax\" 0.5\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Translate 0 -2.5 0\n"
    "  NamedMaterial \"m_thin\"\n"
    "  Shape \"disk\" \"float radius\" 0.6 \"float height\" 0.0\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  Translate 3 -2.5 0\n"
    "  NamedMaterial \"m_hair\"\n"
    "  Shape \"curve\" \"string type\" \"cylinder\" \"string basis\" \"bspline\" \"integer degree\" 3\n"
    "    \"point3 P\" [ -0.6 -0.4 0  -0.2 0.4 0  0.2 -0.4 0  0.6 0.4 0 ]\n"
    "    \"float width0\" 0.12 \"float width1\" 0.08\n"
    "AttributeEnd\n"
    "\n"
    "# 10. 2-Level Instancing (with CoordinateSystem/CoordSysTransform)\n"
    "ObjectBegin \"proto_pillar\"\n"
    "  NamedMaterial \"m_cond\"\n"
    "  Shape \"sphere\" \"float radius\" 0.45\n"
    "ObjectEnd\n"
    "\n"
    "AttributeBegin\n"
    "  Translate -5 -1 1\n"
    "  CoordinateSystem \"inst_base\"\n"
    "  ObjectInstance \"proto_pillar\"\n"
    "AttributeEnd\n"
    "AttributeBegin\n"
    "  CoordSysTransform \"inst_base\"\n"
    "  Translate 10 0 0\n"
    "  ObjectInstance \"proto_pillar\"\n"
    "AttributeEnd\n";

static void test_compact_triangle_positions(void) {
    /* Two triangles share an edge. Exercise both SIMD and the exact-edge
     * fallback, with an alpha texture, a reused BLAS and an area light. */
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "Camera \"perspective\"\nWorldBegin\n"
        "Texture \"mask\" \"float\" \"constant\" \"float value\" 0.5\n"
        "ObjectBegin \"pair\"\n"
        "Shape \"trianglemesh\" \"point3 P\" [-1 -1 3  1 -1 3  1 1 3  -1 1 3] "
        "\"integer indices\" [0 1 2 0 2 3] \"point2 uv\" [0 0 1 0 1 1 0 1] "
        "\"normal N\" [0 0 1  0 1 1  0 0 1  0 1 1]\nObjectEnd\n"
        "ObjectInstance \"pair\"\nAttributeBegin\nTranslate 4 0 0\n"
        "ObjectInstance \"pair\"\nAttributeEnd\n"
        "Shape \"trianglemesh\" \"point3 P\" [-5 -1 3 -3 -1 3 -3 1 3 -5 1 3] "
        "\"integer indices\" [0 1 2 0 2 3] \"texture alpha\" \"mask\"\n"
        "AreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\n"
        "Shape \"trianglemesh\" \"point3 P\" [7 -1 3  9 -1 3  9 1 3] "
        "\"integer indices\" [0 1 2]\n";
    PbrtScene scenes[2] = {};
    for (int i = 0; i < 2; ++i) {
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.compact_meshes = i != 0;
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "compact.pbrt", &opts, &scenes[i], &err);
        EXPECT_TRUE(ok);
        if (!ok) { c_eprintf("%s\n", err.message); goto done; }
        EXPECT_EQ_I64(scenes[i].n_tri_meshes, 3);
        EXPECT_TRUE(scenes[i].bvh->n_alpha_blocks > 0);
        EXPECT_EQ_I64(scenes[i].n_blas, 1);
        int retained = 0;
        for (int m = 0; m < scenes[i].n_tri_meshes; ++m)
            retained += scenes[i].tri_meshes[m]->p != nullptr;
        EXPECT_EQ_I64(retained, i ? 1 : 3);
        for (u32 j = 0; j < scenes[i].bvh->n_groups; ++j) {
            const PbrtShapeGroup *g = &scenes[i].bvh->groups[j];
            if (g->shape_kind == PBRT_SHAPE_TRIANGLE && g->area_light_id >= 0)
                EXPECT_TRUE(scenes[i].bvh->trimeshes[g->shape_id]->p != nullptr);
        }
    }
    for (int x = -4; x <= 8; x += 4) {
        for (int edge = 0; edge < 2; ++edge) {
            Ray r = ray_make(vec3((f32)x + (edge ? 0.f : 0.5f), 0, 0), vec3(0, 0, 1), 0, -1);
            SurfaceInteraction a = {}, b = {};
            f32 ta = 0, tb = 0;
            EXPECT_TRUE(pbrt_scene_intersect(&scenes[0], r, PBRT_INF, 0.25f, &a, &ta));
            EXPECT_TRUE(pbrt_scene_intersect(&scenes[1], r, PBRT_INF, 0.25f, &b, &tb));
            EXPECT_TRUE(ta == tb && memcmp(&a, &b, sizeof(a)) == 0);
            EXPECT_TRUE(pbrt_scene_intersect_p(&scenes[1], r, PBRT_INF, 0.25f));
            if (x == -4) EXPECT_TRUE(!pbrt_scene_intersect_p(&scenes[1], r, PBRT_INF, 0.75f));
        }
    }
done:
    pbrt_scene_destroy(&scenes[0]);
    pbrt_scene_destroy(&scenes[1]);
}

static void test_synthetic_cornell_and_queries(void) {
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};

    bool ok = pbrt_scene_build_string(SYNTH_SCENE_PBRT, strlen(SYNTH_SCENE_PBRT),
                                      "synth.pbrt", &opts, &scene, &err);
    if (!ok) c_eprintf("    synth build error: %s\n", err.message);
    EXPECT_TRUE(ok);
    EXPECT_TRUE(!err.has_error);
    if (!ok) return;

    /* Verify CameraWorld transform: camera at world (0,0,-10) -> render (0,0,0) */
    Vec3f cam_in_render = xf_point(&scene.render_from_world, vec3(0.0f, 0.0f, -10.0f));
    EXPECT_NEAR_F32(cam_in_render.x, 0.0f, 1e-4f);
    EXPECT_NEAR_F32(cam_in_render.y, 0.0f, 1e-4f);
    EXPECT_NEAR_F32(cam_in_render.z, 0.0f, 1e-4f);

    /* Verify basic scene counts */
    EXPECT_EQ_I64(scene.film.full_resolution.x, 128);
    EXPECT_EQ_I64(scene.film.full_resolution.y, 128);
    EXPECT_EQ_I64(scene.integrator.kind, PBRT_INTEGRATOR_VOLPATH);
    EXPECT_EQ_I64(scene.integrator.max_depth, 6);
    EXPECT_TRUE(scene.bvh != nullptr);
    EXPECT_TRUE(scene.n_blas >= 1);
    EXPECT_EQ_I64(scene.n_instances, 2);
    EXPECT_EQ_I64(scene.n_lights, 5); /* inf + dist + point + spot + ceiling BLP */
    EXPECT_EQ_I64(scene.n_infinite_lights, 1);
    EXPECT_EQ_I64(scene.media.count, 3);

    /* 1. Center ray (render origin (0,0,0) -> +Z):
     *    - pbrt_scene_intersect hits interface sphere front at render z = 9 (world z = -1)
     *    - pbrt_scene_intersect_tr skips interface sphere, traverses 2m of 'fog' (sigma_t=1),
     *      and hits diffuse back wall at render z = 14 (world z = +4)! */
    Ray center_ray = ray_make(vec3(0.0f, 0.0f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    SurfaceInteraction si = {};
    f32 t_hit = 0.0f;
    EXPECT_TRUE(pbrt_scene_intersect(&scene, center_ray, PBRT_INF, 0.5f, &si, &t_hit));
    EXPECT_NEAR_F32(t_hit, 9.0f, 1e-3f);
    EXPECT_TRUE(pbrt_material_is_transparent(&scene.materials, si.material_id));
    EXPECT_TRUE(pbrt_scene_intersect_p(&scene, center_ray, 10.0f, 0.5f));

    /* Verify interface material eval_bsdf returns false */
    SampledWavelengths swl = pbrt_swl_sample_visible(0.37f);
    PbrtBSDF bsdf = {};
    bool has_bssrdf = false;
    EXPECT_TRUE(!pbrt_scene_eval_bsdf(&scene, &si, &swl, true, 0.5f, &bsdf, nullptr, &has_bssrdf));

    /* Ratio-tracking transmittance across 128 RNG draws: E[Tr] = exp(-1.0 * 2.0) = 0.135335 */
    PbrtRNG rng = pbrt_rng_make(0x12345678ULL, 1ULL);
    f64 tr_sum = 0.0;
    const i32 N_TRIALS = 128;
    for (i32 i = 0; i < N_TRIALS; ++i) {
        SurfaceInteraction si_tr = {};
        f32 t_tr = 0.0f;
        SampledSpectrum tr = spec_zero();
        bool h = pbrt_scene_intersect_tr(&scene, center_ray, PBRT_INF, &swl, &rng, 0.5f,
                                         &si_tr, &t_tr, &tr);
        EXPECT_TRUE(h);
        if (i == 0) {
            EXPECT_NEAR_F32(t_tr, 14.0f, 1e-2f);
            EXPECT_TRUE(!pbrt_material_is_transparent(&scene.materials, si_tr.material_id));
            EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si_tr, &swl, true, 0.5f, &bsdf, nullptr, &has_bssrdf));
            EXPECT_TRUE(!has_bssrdf);
            SampledSpectrum f_val = pbrt_bsdf_f(&bsdf, vec3(0, 0, -1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
            EXPECT_TRUE(f_val[0] > 0.0f && !spec_has_nan(f_val));
        }
        tr_sum += (f64)tr[0];
    }
    f64 mean_tr = tr_sum / (f64)N_TRIALS;
    f64 expected_tr = c_exp(-2.0);
    EXPECT_NEAR_F64(mean_tr, expected_tr, 0.06);

    /* 2. pbrt_scene_tr_visibility:
     *    (a) unoccluded through 'fog' sphere from render (0,0,0) to (0,0,13.5) -> ~exp(-2)
     *    (b) occluded by glass sphere at render (-3,0,10) -> exact 0! */
    f64 vis_sum = 0.0;
    for (i32 i = 0; i < N_TRIALS; ++i) {
        SampledSpectrum v = pbrt_scene_tr_visibility(
            &scene, vec3(0, 0, 0), vec3(0, 0, 0), vec3(0, 0, 1), -1,
            vec3(0, 0, 13.5f), vec3(0, 0, 0), vec3(0, 0, -1),
            0.0f, &swl, &rng, 0.5f);
        vis_sum += (f64)v[0];
    }
    EXPECT_NEAR_F64(vis_sum / (f64)N_TRIALS, expected_tr, 0.06);

    SampledSpectrum v_occ = pbrt_scene_tr_visibility(
        &scene, vec3(-3, 0, 0), vec3(0, 0, 0), vec3(0, 0, 1), -1,
        vec3(-3, 0, 13.5f), vec3(0, 0, 0), vec3(0, 0, -1),
        0.0f, &swl, &rng, 0.5f);
    EXPECT_TRUE(spec_is_zero(v_occ));

    /* 3. Dispersive glass-BK7 sphere at render (-3, 0, 10) terminates secondary wavelengths */
    Ray glass_ray = ray_make(vec3(-3.0f, 0.0f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, glass_ray, PBRT_INF, 0.5f, &si, &t_hit));
    SampledWavelengths swl_disp = pbrt_swl_sample_visible(0.41f);
    EXPECT_TRUE(!swl_disp.secondary_terminated);
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_disp, true, 0.5f, &bsdf, nullptr, &has_bssrdf));
    EXPECT_TRUE(swl_disp.secondary_terminated);
    EXPECT_TRUE(!has_bssrdf);

    /* 4. CoatedDiffuse with textured roughness at render (-3, 2.5, 10) */
    Ray coat_ray = ray_make(vec3(-3.0f, 2.5f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, coat_ray, PBRT_INF, 0.5f, &si, &t_hit));
    SampledWavelengths swl_c = pbrt_swl_sample_visible(0.5f);
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_c, true, 0.5f, &bsdf, nullptr, &has_bssrdf));

    /* 5. MixMaterial at render (0, 2.5, 10) */
    Ray mix_ray = ray_make(vec3(0.0f, 2.5f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, mix_ray, PBRT_INF, 0.5f, &si, &t_hit));
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_c, true, 0.2f, &bsdf, nullptr, &has_bssrdf));
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_c, true, 0.8f, &bsdf, nullptr, &has_bssrdf));

    /* 6. Subsurface Skin1 sphere at render (+3, 0, 10) + BSSRDF probe sampling */
    Ray sss_ray = ray_make(vec3(3.0f, 0.0f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, sss_ray, PBRT_INF, 0.5f, &si, &t_hit));
    TabulatedBSSRDF bssrdf = {};
    SampledWavelengths swl_sss = pbrt_swl_sample_visible(0.55f);
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_sss, true, 0.5f, &bsdf, &bssrdf, &has_bssrdf));
    EXPECT_TRUE(has_bssrdf);
    i32 sss_probe_ok = 0;
    for (i32 k = 0; k < 32; ++k) {
        BSSRDFSample bsp = {};
        f32 u1 = pbrt_rng_f32(&rng);
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        if (pbrt_scene_sample_bssrdf_sp(&scene, si.material_id, &bssrdf, si.time, u1, u2, &bsp)) {
            if (bsp.pdf[0] > 0.0f && !spec_has_nan(bsp.Sp)) ++sss_probe_ok;
        }
    }
    EXPECT_TRUE(sss_probe_ok > 0);

    /* 7. Instanced object hit at render (-5, -1, 11) and (+5, -1, 11) */
    Ray inst0 = ray_make(vec3(-5.0f, -1.0f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    Ray inst1 = ray_make(vec3(5.0f, -1.0f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, inst0, 12.0f, 0.5f, &si, &t_hit));
    EXPECT_NEAR_F32(t_hit, 10.55f, 0.05f);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, inst1, 12.0f, 0.5f, &si, &t_hit));
    EXPECT_NEAR_F32(t_hit, 10.55f, 0.05f);

    /* 8. LoopSubdiv, BilinearMesh, Cylinder, Disk, Curve hits */
    Ray sub_ray = ray_make(vec3(3.0f, 2.5f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, sub_ray, 12.0f, 0.5f, &si, &t_hit));
    Ray blp_ray = ray_make(vec3(0.0f, 4.0f, 10.5f), vec3(0.0f, 1.0f, 0.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, blp_ray, 3.0f, 0.5f, &si, &t_hit));
    EXPECT_TRUE(si.area_light_id >= 0);
    Ray cyl_ray = ray_make(vec3(-3.0f, -1.5f, 10.0f), vec3(0.0f, -1.0f, 0.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, cyl_ray, 3.0f, 0.5f, &si, &t_hit));
    Ray dsk_ray = ray_make(vec3(0.0f, -2.5f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, dsk_ray, 12.0f, 0.5f, &si, &t_hit));
    Ray crv_ray = ray_make(vec3(3.0f, -2.5f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, crv_ray, 12.0f, 0.5f, &si, &t_hit));

    /* 9. force_diffuse option check */
    scene.force_diffuse = true;
    EXPECT_TRUE(pbrt_scene_intersect(&scene, glass_ray, PBRT_INF, 0.5f, &si, &t_hit));
    SampledWavelengths swl_fd = pbrt_swl_sample_visible(0.5f);
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_fd, true, 0.5f, &bsdf, nullptr, &has_bssrdf));
    EXPECT_TRUE(!swl_fd.secondary_terminated);
    EXPECT_TRUE(bsdf.bxdf.kind == PBRT_BXDF_KIND_DIFFUSE);

    pbrt_scene_destroy(&scene);
    EXPECT_TRUE(scene.bvh == nullptr);
}

static void test_ptex_texture_scene(void) {
    static const char PTEX_SCENE[] =
        "Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 32\n"
        "LookAt 0 0 -3  0 0 0  0 1 0\n"
        "Camera \"perspective\" \"float fov\" 60\n"
        "WorldBegin\n"
        "LightSource \"infinite\" \"rgb L\" [ 1 1 1 ]\n"
        "Texture \"ptex_albedo\" \"spectrum\" \"ptex\"\n"
        "    \"string filename\" \"../ll/tests/data/test.ptx\"\n"
        "Material \"diffuse\" \"texture reflectance\" \"ptex_albedo\"\n"
        "Shape \"trianglemesh\"\n"
        "    \"point3 P\" [ -1 -1 0  1 -1 0  1 1 0  -1 1 0 ]\n"
        "    \"point2 uv\" [ 0 0  1 0  1 1  0 1 ]\n"
        "    \"integer indices\" [ 0 1 2  0 2 3 ]\n"
        "    \"integer faceIndices\" [ 0 0 ]\n";

    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(PTEX_SCENE, strlen(PTEX_SCENE), "ptex_test.pbrt",
                                      &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.textures.n_ptexs, 1);

    Ray r = ray_make(vec3(0.0f, 0.0f, 0.0f), vec3(0.0f, 0.0f, 1.0f), 0.0f, -1);
    SurfaceInteraction si = {};
    f32 t_hit = 0.0f;
    EXPECT_TRUE(pbrt_scene_intersect(&scene, r, PBRT_INF, 0.5f, &si, &t_hit));
    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    PbrtBSDF bsdf = {};
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    SampledSpectrum f_val = pbrt_bsdf_f(&bsdf, vec3(0, 0, -1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_TRUE(!spec_has_nan(f_val) && f_val[0] >= 0.0f);

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * 2. Real Production Scene Build & 64x64 Primary Ray Trace Harness
 * ============================================================================ */

typedef struct RealSceneSpec {
    const char *label;
    const char *rel_path;
    bool        expect_media;
    bool        expect_sss;
    i64         min_tris;
    i64         min_instances;
} RealSceneSpec;

static const char SCENES_ROOT[] = "../private/bench/pbrt-v4-scenes";

static const RealSceneSpec REAL_SCENES[] = {
    { "pavilion-day",   "barcelona-pavilion/pavilion-day.pbrt",   false, false, 5000000,   0 },
    { "pavilion-night", "barcelona-pavilion/pavilion-night.pbrt", false, false, 5000000,   0 },
    { "bmw-m6",         "bmw-m6/bmw-m6.pbrt",                     false, false, 700000,    0 },
    { "sssdragon",      "sssdragon/dragon_10.pbrt",               false, true,  7000000,   0 },
    { "bunny-cloud",    "bunny-cloud/bunny-cloud.pbrt",           true,  false, 0,         0 },
    { "explosion",      "explosion/explosion.pbrt",               true,  false, 0,         0 },
    { "kroken",         "kroken/camera-1.pbrt",                   false, false, 200000000, 10 },
    { "sanmiguel",      "sanmiguel/sanmiguel-courtyard.pbrt",     false, false, 2000000,   69040 },
    { "bistro",         "bistro/bistro_vespa.pbrt",               false, false, 2500000,   0 },
    { "landscape",      "landscape/view-0.pbrt",                  false, false, 25000000,  30000 },
};

static void run_real_scene_test(const RealSceneSpec *spec) {
    char path[512];
    (void)c_snprintf(path, sizeof(path), "%s/%s", SCENES_ROOT, spec->rel_path);
    if (!sys_file_exists(path)) {
        c_printf("    [SKIP] missing %s\n", path);
        return;
    }

    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};

    f64 t0 = sys_time_sec();
    bool ok = pbrt_scene_build_file(path, &opts, &scene, &err);
    f64 total_s = sys_time_sec() - t0;

    if (!ok) {
        c_eprintf("    [%s] build FAILED: %s (%s:%u)\n", spec->label, err.message,
                  err.loc.filename ? err.loc.filename : "", err.loc.line);
        EXPECT_TRUE(ok);
        return;
    }

    EXPECT_TRUE(!err.has_error);
    EXPECT_TRUE(scene.film.full_resolution.x > 0 && scene.film.full_resolution.y > 0);
    EXPECT_TRUE(scene.bvh != nullptr);
    EXPECT_TRUE(scene.n_lights > 0);
    if (spec->expect_media)     EXPECT_TRUE(scene.media.count > 0);
    if (spec->min_instances > 0) EXPECT_TRUE(scene.n_instances >= spec->min_instances);

    /* Trace 64x64 grid of primary camera rays across pixel_bounds */
    const i32 GRID = 64;
    Bounds2i pb = scene.film.pixel_bounds;
    i32 pw = pb.pmax.x - pb.pmin.x;
    i32 ph = pb.pmax.y - pb.pmin.y;
    if (pw < 1) pw = 1;
    if (ph < 1) ph = 1;

    PbrtRNG rng = pbrt_rng_make(0x9E3779B97F4A7C15ULL, 7ULL);
    i32 hits = 0, valid_bsdfs = 0, nan_count = 0;
    i32 med_atten = 0, sss_hits = 0, bssrdf_ok = 0;

    f64 tr0 = sys_time_sec();
    for (i32 gy = 0; gy < GRID; ++gy) {
        for (i32 gx = 0; gx < GRID; ++gx) {
            f32 px = (f32)pb.pmin.x + ((f32)gx + 0.5f) * (f32)pw / (f32)GRID;
            f32 py = (f32)pb.pmin.y + ((f32)gy + 0.5f) * (f32)ph / (f32)GRID;
            PbrtCameraSample cs = {
                .p_film = vec2(px, py),
                .p_lens = vec2(0.5f, 0.5f),
                .time   = 0.5f,
                .filter_weight = 1.0f,
            };
            SampledWavelengths swl = pbrt_swl_sample_visible(pbrt_rng_f32(&rng));
            Ray ray = {};
            f32 rw = pbrt_camera_generate_ray(&scene.camera, cs, &swl, &ray);
            if (!(rw > 0.0f)) continue;

            SurfaceInteraction si = {};
            f32 t_hit = PBRT_INF;
            SampledSpectrum tr = spec_splat(1.0f);
            bool hit = pbrt_scene_intersect_tr(&scene, ray, PBRT_INF, &swl, &rng,
                                               pbrt_rng_f32(&rng), &si, &t_hit, &tr);
            if (spec_has_nan(tr)) ++nan_count;
            if (tr[0] < 0.999f) ++med_atten;

            if (hit) {
                ++hits;
                if (c_isnanf(si.p.x) || c_isnanf(si.n.x) || c_isnanf(si.shading.n.x))
                    ++nan_count;

                PbrtBSDF bsdf = {};
                TabulatedBSSRDF bssrdf = {};
                bool has_bssrdf = false;
                f32 u_mix = pbrt_rng_f32(&rng);
                if (pbrt_scene_eval_bsdf(&scene, &si, &swl, true, u_mix,
                                         &bsdf, &bssrdf, &has_bssrdf)) {
                    ++valid_bsdfs;
                    if (has_bssrdf) {
                        ++sss_hits;
                        if (bssrdf_ok < 32) {
                            BSSRDFSample bsp = {};
                            if (pbrt_scene_sample_bssrdf_sp(
                                    &scene, si.material_id, &bssrdf, si.time,
                                    pbrt_rng_f32(&rng),
                                    vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)),
                                    &bsp) && bsp.pdf[0] > 0.0f && !spec_has_nan(bsp.Sp)) {
                                ++bssrdf_ok;
                            }
                        }
                    }
                }
            }
        }
    }
    f64 trace_ms = (sys_time_sec() - tr0) * 1000.0;

    i64 total_tris = 0;
    for (i32 i = 0; i < scene.n_tri_meshes; ++i)
        if (scene.tri_meshes[i]) total_tris += scene.tri_meshes[i]->n_tris;

    c_printf("    %-15s | parse %.2fs build %.2fs bvh %.2fs (tot %.2fs) | "
             "shapes=%lld tris=%lld inst=%lld blas=%d lights=%d mats=%d med=%d ptex=%d | "
             "64x64 hits=%d bsdf=%d atten=%d sss=%d/%d (%.1fms)\n",
             spec->label, scene.parse_time_sec, scene.build_time_sec, scene.bvh_time_sec, total_s,
             (long long)scene.n_shapes, (long long)total_tris, (long long)scene.n_instances,
             scene.n_blas, scene.n_lights, scene.materials.n_materials, scene.media.count,
             scene.textures.n_ptexs, hits, valid_bsdfs, med_atten, sss_hits, bssrdf_ok, trace_ms);

    if (spec->min_tris > 0) EXPECT_TRUE(total_tris >= spec->min_tris);
    EXPECT_EQ_I64(nan_count, 0);
    EXPECT_TRUE(hits > 0);
    EXPECT_TRUE(valid_bsdfs > 0);
    if (spec->expect_media) EXPECT_TRUE(med_atten > 0);
    if (spec->expect_sss)   { EXPECT_TRUE(sss_hits > 0); EXPECT_TRUE(bssrdf_ok > 0); }

    pbrt_scene_destroy(&scene);
}

/* ============================================================================
 * Main Entry Point (Zero-CRT c_main)
 * ============================================================================ */

int c_main(int argc, char **argv) {
    const char *filter = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : nullptr;

    c_printf("=== P4-B C23 Scene Builder, Asset Loader & Real-Scene Test Suite ===\n");

    if (!filter || c_streq(filter, "synth")) {
        TEST_RUN(synthetic_cornell_and_queries);
        TEST_RUN(compact_triangle_positions);
        TEST_RUN(ptex_texture_scene);
    }

    i32 n_real = (i32)(sizeof(REAL_SCENES) / sizeof(REAL_SCENES[0]));
    for (i32 i = 0; i < n_real; ++i) {
        if (filter && !c_streq(filter, REAL_SCENES[i].label) && !c_streq(filter, "real"))
            continue;
        g_cur_failed = false;
        run_real_scene_test(&REAL_SCENES[i]);
        if (!g_cur_failed) {
            ++g_test_passed;
            c_printf("  [PASS] real:%s\n", REAL_SCENES[i].label);
        } else {
            ++g_test_failed;
            c_printf("  [FAIL] real:%s\n", REAL_SCENES[i].label);
        }
    }

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
