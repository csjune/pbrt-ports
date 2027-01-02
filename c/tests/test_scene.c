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
#include "nanovdb_fixture.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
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

// A unit triangle splits on equality. Extreme scales exercise the scaled
// norm, and the translated midpoint rounds to an endpoint in render space.
static void test_ply_extreme_edges(void) {
    const char ply[] =
        "ply\n"
        "format ascii 1.0\n"
        "element vertex 3\n"
        "property float x\n"
        "property float y\n"
        "property float z\n"
        "property float nx\n"
        "property float ny\n"
        "property float nz\n"
        "property float u\n"
        "property float v\n"
        "element face 1\n"
        "property list uchar int vertex_indices\n"
        "property int face_indices\n"
        "end_header\n"
        "0 0 0 0 0 1 0 0\n"
        "1 0 0 0 0 1 1 0\n"
        "0 1 0 0 0 1 0 1\n"
        "3 0 1 2 17\n";
    const char *path = "build/test_tmp/p7_edge.pbrt";
    const char *mesh_path = "build/test_tmp/p7_edge.ply";
    EXPECT_TRUE(sys_write_entire_file(mesh_path, ply, sizeof(ply) - 1));
#define PLY_CASE(transform, edge) \
    "Option \"displacementedgescale\" 1\n" \
    "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n" \
    "WorldBegin\n" \
    "Texture \"flat\" \"float\" \"constant\" \"float value\" 0\n" transform \
    "\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" " edge "\n"
    const struct {
        const char *text;
        i32 triangles, vertices;
    } cases[] = {
        { PLY_CASE("Scale 1 1 1", "1"), 4, 6 },
#ifdef PBRT_FLOAT_AS_DOUBLE
        { PLY_CASE("Scale 1e+170 1e+170 1e+170", "1e+170"), 4, 6 },
        { PLY_CASE("Scale 1e-170 1e-170 1e-170", "1e-170"), 4, 6 },
        { PLY_CASE("Scale 1e+170 1e+170 1e+170", "2e+170"), 1, 3 },
        { PLY_CASE("Translate 4503599627370496 0 0\nScale 1 1e-9 1", "1"), 1, 3 },
        { PLY_CASE("Scale 1.17e18 3e16 1", "1.1703845521878697e18"), 1, 3 },
#else
        { PLY_CASE("Scale 1e+024 1e+024 1e+024", "1e+024"), 4, 6 },
        { PLY_CASE("Scale 1e-024 1e-024 1e-024", "1e-024"), 4, 6 },
        { PLY_CASE("Scale 1e+024 1e+024 1e+024", "2e+024"), 1, 3 },
        { PLY_CASE("Translate 8388608.00000000 0 0\nScale 1 1e-9 1", "1"), 1, 3 },
        { PLY_CASE("Scale 1.01e18 2e16 1", "1.0101979546543718e18"), 1, 3 },
#endif
    };
#undef PLY_CASE
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const char *text = cases[i].text;
        EXPECT_TRUE(sys_write_entire_file(path, text, strlen(text)));
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        bool loaded = pbrt_scene_build_file(path, &opts, &scene, &err);
        EXPECT_TRUE(loaded);
        if (!loaded) { c_eprintf("%s\n", err.message); continue; }
        EXPECT_EQ_I64(scene.n_tri_meshes, 1);
        if (scene.n_tri_meshes == 1) {
            const PbrtTriangleMesh *mesh = scene.tri_meshes[0];
            if (mesh->n_tris != cases[i].triangles || mesh->n_verts != cases[i].vertices)
                c_eprintf("Unexpected refinement for %s\n", text);
            EXPECT_EQ_I64(mesh->n_tris, cases[i].triangles);
            EXPECT_EQ_I64(mesh->n_verts, cases[i].vertices);
            EXPECT_TRUE(mesh->face_indices != nullptr);
            if (mesh->face_indices)
                for (i32 j = 0; j < mesh->n_tris; ++j)
                    EXPECT_EQ_I64(mesh->face_indices[j], 17);
        }
        pbrt_scene_destroy(&scene);
    }
    sys_unlink(path);
    sys_unlink(mesh_path);
}

static void test_prototype_bvh_order(void) {
    // These three overlapping triangles fit one SAH leaf in the world
    // accelerator. Instance and animated-shape BVHs split them along x.
    const char *prefix[] = {
        "",
        "ObjectBegin \"item\"\n",
        "ActiveTransform EndTime Translate 1 0 0 ActiveTransform All\n",
    };
    for (int i = 0; i < 3; ++i) {
        char src[768];
        c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
            "Accelerator \"bvh\" \"string splitmethod\" \"sah\" \"integer maxnodeprims\" 255\n"
            "WorldBegin\n%sShape \"trianglemesh\" "
            "\"point3 P\" [-4.25 -4 4 3.75 -4 4 -0.25 4 4 "
            "-4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] "
            "\"integer indices\" [0 1 2 3 4 5 6 7 8] "
            "\"integer faceIndices\" [31 41 51]\n%s",
            prefix[i], i == 1 ? "ObjectEnd\nObjectInstance \"item\"\n" : "");
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        bool built = pbrt_scene_build_string(src, strlen(src), "prototype.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(built);
        if (!built) continue;
        SurfaceInteraction si = {};
        Float t = 0;
        Ray ray = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
        EXPECT_TRUE(pbrt_scene_intersect(&scene, ray, 4, 0, &si, &t));
        EXPECT_EQ_I64(si.face_index, i == 0 ? 51 : 31);
        EXPECT_TRUE(t == 4);
        pbrt_scene_destroy(&scene);
    }
}

static void test_hlbvh_morton_order(void) {
    // The far triangle puts both visible centroids in the same Morton cell.
    // SAH sorts them by x, whereas HLBVH must preserve their input order.
    const char *cell =
        "\"point3 P\" [-1 -1 4 1 -1 4 0 1 4 "
        "-0.75 -1 4 1.25 -1 4 0.25 1 4 "
        "2047 -1 4 2049 -1 4 2048 1 4] "
        "\"integer indices\" [0 1 2 3 4 5 6 7 8] "
        "\"integer faceIndices\" [31 41 51]";
    // Distinct treelets are ordered by the upper SAH split (x), not by
    // the highest differing Morton bit (y), regardless of the leaf limit.
    const char *upper =
        "\"point3 P\" [-2 -1 4 1 -1 4 -0.5 1.5 4 "
        "-1 -1.5 4 2 -1.5 4 0.5 1 4] "
        "\"integer indices\" [0 1 2 3 4 5] "
        "\"integer faceIndices\" [31 41]";
    for (i32 i = 0; i < 4; ++i) {
        char src[768];
        c_snprintf(src, sizeof(src),
            "Accelerator \"bvh\" \"string splitmethod\" \"%s\" \"integer maxnodeprims\" %d\n"
            "WorldBegin\nShape \"trianglemesh\" %s\n",
            i == 1 ? "sah" : "hlbvh", i == 3 ? 255 : 1, i < 2 ? cell : upper);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        bool built = pbrt_scene_build_string(src, strlen(src), "morton.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(built);
        if (!built) continue;
        SurfaceInteraction si = {};
        Float t = 0;
        Ray ray = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
        EXPECT_TRUE(pbrt_scene_intersect(&scene, ray, PBRT_INF, 0, &si, &t));
        EXPECT_EQ_I64(si.face_index, i == 0 ? 41 : 31);
        EXPECT_TRUE(t == 4);
        pbrt_scene_destroy(&scene);
    }
}

static void test_accelerator_choice(void) {
    const char *options[] = {
        "\"bvh\" \"string splitmethod\" \"equal\" \"integer maxnodeprims\" 1",
        "\"bvh\" \"string splitmethod\" \"middle\"",
        "\"kdtree\" \"integer maxprims\" 1 \"integer maxdepth\" 1",
        "\"kdtree\" \"integer maxprims\" 4",
    };
    for (i32 i = 0; i < 4; ++i) {
        char src[1024];
        c_snprintf(src, sizeof(src),
            "Accelerator %s\nWorldBegin\n"
            "Shape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4]\n"
            "Shape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 1 4 -1 1 4]\n"
            "Translate 4 0 0\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4]\n"
            "Translate 1 0 0\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4]\n",
            options[i]);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        opts.compact_meshes = true;
        bool built = pbrt_scene_build_string(src, strlen(src), "accelerator.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(built);
        if (!built) continue;
        EXPECT_TRUE((scene.bvh->kd_nodes != nullptr) == (i >= 2));
        if (i == 2) EXPECT_EQ_I64(scene.bvh->kd_depth, 1);
        if (i == 3) EXPECT_EQ_I64(scene.bvh->kd_depth, 0);
        const Ray r = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
        SurfaceInteraction si = {};
        Float t = 0;
        EXPECT_TRUE(pbrt_scene_intersect(&scene, r, PBRT_INF, 0, &si, &t));
        EXPECT_TRUE(t == 4);
        EXPECT_TRUE(!pbrt_scene_intersect_p(&scene, r, 3, 0));
        EXPECT_TRUE(pbrt_scene_intersect_p(&scene, r, PBRT_INF, 0));
        pbrt_scene_destroy(&scene);
    }
}

static void test_inline_normal_weights(void) {
    // As for PLY meshes, use the inverse transpose before interpolation,
    // but only normalize the interpolated normal. Halfway between (0,0,2)
    // and (0.5,0,0) the z:x ratio is four, not one.
    const char src[] =
        "WorldBegin\nScale 2 1 1\n"
        "Shape \"trianglemesh\" \"point3 P\" [0 0 0  1 0 0  0 1 0] "
        "\"normal N\" [0 0 2  1 0 0  1 0 0] \"integer indices\" [0 1 2]\n"
        "Translate 2 0 0\n"
        "Shape \"bilinearmesh\" \"point3 P\" [0 0 0  1 0 0  0 1 0  1 1 0] "
        "\"normal N\" [0 0 2  1 0 0  0 0 2  1 0 0] \"integer indices\" [0 1 2 3]\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool built = pbrt_scene_build_string(src, strlen(src), "normals.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(built);
    if (!built) return;
    for (int i = 0; i < 2; ++i) {
        Float x = i ? PBRT_F(5.0) : PBRT_F(0.5);
        Ray ray = ray_make(vec3(x, PBRT_F(0.25), 1), vec3(0, 0, -1), 0, -1);
        SurfaceInteraction si = {};
        Float t = 0;
        EXPECT_TRUE(pbrt_scene_intersect(&scene, ray, PBRT_INF, PBRT_F(0.5), &si, &t));
        EXPECT_TRUE(si.shading.n.x > 0 && si.shading.n.z == 4 * si.shading.n.x);
        EXPECT_TRUE(si.shading.dndu.x == PBRT_F(0.5) && si.shading.dndu.z == -2);
        EXPECT_TRUE(v3_len_sq(si.shading.dndv) == 0);
    }
    pbrt_scene_destroy(&scene);
}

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
            Ray r = ray_make(vec3((Float)x + (edge ? PBRT_F(0.) : PBRT_F(0.5)), 0, 0), vec3(0, 0, 1), 0, -1);
            SurfaceInteraction a = {}, b = {};
            Float ta = 0, tb = 0;
            EXPECT_TRUE(pbrt_scene_intersect(&scenes[0], r, PBRT_INF, PBRT_F(0.25), &a, &ta));
            EXPECT_TRUE(pbrt_scene_intersect(&scenes[1], r, PBRT_INF, PBRT_F(0.25), &b, &tb));
            EXPECT_TRUE(ta == tb && memcmp(&a, &b, sizeof(a)) == 0);
            EXPECT_TRUE(pbrt_scene_intersect_p(&scenes[1], r, PBRT_INF, PBRT_F(0.25)));
            if (x == -4) EXPECT_TRUE(!pbrt_scene_intersect_p(&scenes[1], r, PBRT_INF, PBRT_F(0.75)));
        }
    }
done:
    pbrt_scene_destroy(&scenes[0]);
    pbrt_scene_destroy(&scenes[1]);
}

static void test_camera_matrix_order(void) {
    /* v4 transposes a Transform, including its already-computed inverse. */
    const char *src =
        "Transform [ -0.999887 0.00390257 0.0145262 0 0 0.965755 -0.259457 0 "
        "0.0150413 0.259428 0.965645 0 0.146624 -9.36998 28.765 1 ]\n"
        "Camera \"perspective\"\nWorldBegin\nShape \"sphere\"\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "matrix.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    Float x = xf_point(&scene.render_from_world, vec3(0, 0, 0)).x;
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR_F32(x, 0x1.e09bb55673a7fp-3, 1e-14);
#else
    EXPECT_TRUE(x == 0x1.e09bb4p-3f);
#endif
    pbrt_scene_destroy(&scene);
}

static void test_concat_transform_rounding(void) {
    /* The inverse shear accumulates the three camera translations in order. */
    const char *src =
        "Translate -0.2 -0.5 0.6\n"
        "ConcatTransform [ 1 0 0 0 -1 1 0 0 -1 0 1 0 0 0 0 1 ]\n"
        "Camera \"perspective\"\nWorldBegin\nShape \"sphere\"\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "concat.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(scene.render_from_world.m.m[0][3] == -0x1.9999999999998p-4);
#else
    EXPECT_TRUE(scene.render_from_world.m.m[0][3] == -0x1.99999p-4f);
#endif
    pbrt_scene_destroy(&scene);
}

static void test_inline_mesh_vertex_indices(void) {
    const struct {
        const char *kind, *points, *face, *prefix;
        i32 count;
    } cases[] = {
        { "trianglemesh", "0 0 2  2 0 2  0 2 2", "0 1 2", "0 1", 3 },
        { "bilinearmesh", "0 0 2  2 0 2  0 2 2  2 2 2", "0 1 2 3", "0 1 2", 4 },
    };
    char name[64], path[128], main[128], src[256], part[256];
    c_snprintf(main, sizeof(main), "build/test_tmp/main-%llu.pbrt", (unsigned long long)sys_current_tid());
    c_snprintf(name, sizeof(name), "mesh-%llu.pbrt", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene scene = {};
    PbrtParseError err = {};
    for (usize k = 0; k < ARRAY_LEN(cases); ++k) {
        for (i32 i = 0; i < 3; ++i) {
            i32 bad = i == 0 ? -1 : cases[k].count;
            // A complete, valid face precedes the invalid one. An incomplete
            // trailing face must instead be ignored, including its bad index.
            usize n = c_snprintf(part, sizeof(part),
                "# included mesh\n  Shape \"%s\" \"point3 P\" [%s] \"integer indices\" [%s %s %d]\n",
                cases[k].kind, cases[k].points, cases[k].face, i == 2 ? "" : cases[k].prefix, bad);
            EXPECT_TRUE(sys_write_entire_file(path, part, n));
            n = c_snprintf(src, sizeof(src),
                "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
                "WorldBegin\nInclude \"%s\"\n%s", name, i == 2 ? "" : "BadDirective\n");
            EXPECT_TRUE(sys_write_entire_file(main, src, n));
            bool ok = pbrt_scene_build_file(main, &opts, &scene, &err);
            EXPECT_TRUE(ok == (i == 2));
            if (ok) {
                EXPECT_EQ_I64(scene.n_shapes, 1);
                Ray ray = ray_make(vec3(.25f, .25f, 0), vec3(0, 0, 1), 0, -1);
                EXPECT_TRUE(pbrt_scene_intersect_p(&scene, ray, 3, PBRT_ALPHA_U_HASH));
                pbrt_scene_destroy(&scene);
            } else {
                char expected[128];
                c_snprintf(expected, sizeof(expected), "%s: vertex index %d out of bounds for %d vertices",
                           cases[k].kind, bad, cases[k].count);
                EXPECT_TRUE(err.has_error && err.loc.filename && c_strstr(err.loc.filename, name));
                EXPECT_EQ_I64(err.loc.line, 2);
                EXPECT_EQ_I64(err.loc.column, 3);
                EXPECT_TRUE(c_streq(err.message, expected));
            }
        }
    }
    EXPECT_TRUE(sys_unlink(path) == 0);
    EXPECT_TRUE(sys_unlink(main) == 0);
}

static void test_triangle_area_alpha_masks(void) {
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "Texture \"black\" \"float\" \"bilerp\" \"float v00\" 0 \"float v01\" 0 \"float v10\" 0 \"float v11\" 0\n"
        "AreaLightSource \"diffuse\"\n"
        "Shape \"trianglemesh\" \"point3 P\" [0 0 2  2 0 2  0 2 2] \"float alpha\" 0\n"
        "Shape \"trianglemesh\" \"point3 P\" [0 0 2  2 0 2  0 2 2] \"texture alpha\" \"black\"\n"
        "Shape \"trianglemesh\" \"point3 P\" [0 0 2  2 0 2  0 2 2] \"float alpha\" 0.5\n"
        "Shape \"trianglemesh\" \"point3 P\" [0 0 2  2 0 2  0 2 2] \"float alpha\" 1\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene s = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "alpha.pbrt", &opts, &s, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(s.n_lights, 4);
    SampledWavelengths swl = { .lambda = { 460, 550, 625, 730 } };
    const Vec2f u[] = { vec2(.375f, .375f), vec2(.5f, .875f) };
    const Vec3f p[] = { vec3(.375f, 1.25f, 2), vec3(1.25f, .25f, 2) };
    const Vec3f n = vec3(0, 0, 1);
    for (i32 i = 0; i < s.n_lights; ++i) {
        const PbrtLight *light = &s.lights[i];
        EXPECT_EQ_I64(light->type, i == 0 ? PBRT_LTYPE_DELTA_POSITION : PBRT_LTYPE_AREA);
        for (usize j = 0; j < ARRAY_LEN(u); ++j) {
            PbrtLightLeSample le = pbrt_light_sample_le(light, u[j], vec2(.5f, .5f), &swl, 0,
                                                        pbrt_tex_eval_alpha, &s.textures);
            EXPECT_TRUE(le.valid == (i == 0 || i == 3 || (i == 2 && j == 0)));
            if (le.valid) EXPECT_TRUE(le.L[0] > 0 && le.pdf_pos == .5 && le.pdf_dir == PBRT_INV_PI);
            Float pos, dir;
            pbrt_light_pdf_le_pos(light, p[j], n, vec2(0, 0), n, &pos, &dir);
            EXPECT_TRUE(pos == .5 && dir == PBRT_INV_PI);
        }
    }
    pbrt_scene_destroy(&s);
}

/* Only a constant zero removes the emitter's mask. The primitive stays masked. */
static void test_area_light_zero_alpha(void) {
    const char *path = "build/test_tmp/black.pfm";
    f32 black[3] = {};
    CImage img = { .width = 1, .height = 1, .n_channels = 3, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = black };
    EXPECT_TRUE(c_pfm_write(path, &img));
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "Texture \"zero\" \"float\" \"constant\" \"float value\" -0\n"
        "Texture \"negative\" \"float\" \"constant\" \"float value\" -0.5\n"
        "Texture \"pass\" \"float\" \"scale\" \"texture tex\" \"zero\" \"float scale\" 1\n"
        "Texture \"nested\" \"float\" \"scale\" \"float tex\" 1 \"texture scale\" \"pass\"\n"
        "Texture \"product\" \"float\" \"scale\" \"texture tex\" \"zero\" \"float scale\" 2\n"
        "Texture \"black\" \"float\" \"imagemap\" \"string filename\" \"black.pfm\"\n"
        "AreaLightSource \"diffuse\" \"bool twosided\" true\n"
        "Shape \"disk\" \"float alpha\" 0\n"
        "Translate 3 0 0 Shape \"disk\" \"texture alpha\" \"zero\"\n"
        "Translate 3 0 0 Shape \"disk\" \"texture alpha\" \"nested\"\n"
        "Translate 3 0 0 Shape \"disk\" \"float alpha\" -0.5\n"
        "Translate 3 0 0 Shape \"disk\" \"texture alpha\" \"negative\"\n"
        "Translate 3 0 0 Shape \"disk\" \"texture alpha\" \"product\"\n"
        "Translate 3 0 0 Shape \"disk\" \"texture alpha\" \"black\"\n"
        "Translate 3 0 0 Shape \"disk\" \"float alpha\" 1\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene s = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "build/test_tmp/alpha.pbrt", &opts, &s, &err);
    (void)sys_unlink(path);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(s.n_lights, 8);
    EXPECT_EQ_I64(s.textures.n_mipmaps, 1);
    SampledWavelengths swl = { .lambda = { 460, 550, 625, 730 } };
    for (i32 i = 0; i < s.n_lights; ++i) {
        const PbrtLight *light = &s.lights[i];
        bool invisible = i < 3, opaque = i == 7;
        EXPECT_EQ_I64(light->type, invisible ? PBRT_LTYPE_DELTA_POSITION : PBRT_LTYPE_AREA);
        EXPECT_TRUE((light->alpha_tex_id < 0) == (invisible || opaque));
        Vec3f from = vec3(3 * i + PBRT_F(0.25), 0, 2);
        Ray ray = ray_make(from, vec3(0, 0, -1), 0, -1);
        EXPECT_TRUE(pbrt_scene_intersect_p(&s, ray, 3, PBRT_F(0.5)) == opaque);
        PbrtLightLiSample li = pbrt_light_sample_li(light, pbrt_light_ctx_point(from, 0),
            vec2(PBRT_F(0.25), PBRT_F(0.75)), &swl, false, pbrt_tex_eval_alpha, &s.textures);
        EXPECT_TRUE(li.valid == (invisible || opaque));
        if (li.valid) EXPECT_TRUE(li.pdf > 0 && li.L[0] > 0);
    }
    pbrt_scene_destroy(&s);
}

static void test_bilinear_emission_distribution(void) {
    /* Emission varies left to right. The independent shape image has row
     * averages 3 and -1, so after FlipY the bottom gets 1/4 of the mass. */
    f32 radiance[] = {1, 1, 1, 3, 3, 3}, guide[] = {-3, 3, 9, -5, 1, 1};
    CImage img = { .width = 2, .height = 1, .n_channels = 3, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = radiance };
    EXPECT_TRUE(c_pfm_write("build/test_tmp/lamp.pfm", &img));
    img.width = 1;
    img.height = 2;
    img.pixels_f32 = guide;
    EXPECT_TRUE(c_pfm_write("build/test_tmp/guide.pfm", &img));
    const char *src =
        "WorldBegin\nReverseOrientation\n"
        "AreaLightSource \"diffuse\" \"string filename\" \"lamp.pfm\"\n"
        "Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2]\n"
        "Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2 4 0 2 4 2 2]\n"
        "  \"integer indices\" [0 1 2 3 1 4 3 5] \"string emissionfilename\" \"guide.pfm\"\n"
        "Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2]\n"
        "  \"point2 uv\" [1 0 0 0 1 1 0 1] \"string emissionfilename\" \"unused.pfm\"\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene s = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "build/test_tmp/lamp.pbrt", &opts, &s, &err);
    (void)sys_unlink("build/test_tmp/lamp.pfm");
    (void)sys_unlink("build/test_tmp/guide.pfm");
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(s.n_blp_meshes, 3);
    EXPECT_EQ_I64(s.n_lights, 4);
    if (s.n_blp_meshes != 3 || s.n_lights != 4) { pbrt_scene_destroy(&s); return; }

    const PiecewiseConstant2D *dist = s.blp_meshes[1]->image_dist;
    EXPECT_TRUE(dist != nullptr);
    SampledWavelengths swl = { .lambda = {460, 550, 625, 730} };
    for (i32 i = 0; i < 4; ++i) {
        const PbrtLight *l = &s.lights[i];
        bool guided = i == 1 || i == 2;
        EXPECT_TRUE(l->shape.blp.emission_distrib == (guided ? dist : nullptr));
        Vec2f u = vec2(PBRT_F(0.25), i == 2 ? PBRT_F(0.125) : PBRT_F(0.625));
        Float area_pdf = i == 1 ? PBRT_F(0.375) : i == 2 ? PBRT_F(0.125) : PBRT_F(0.25);
        PbrtLightLeSample le = pbrt_light_sample_le(l, u, vec2(.5f, .5f), &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid && le.L[0] > 0);
        EXPECT_TRUE(le.uv_light.x == (i == 3 ? PBRT_F(0.75) : u.x));
        EXPECT_TRUE(le.uv_light.y == (guided ? (i == 1 ? PBRT_F(0.75) : PBRT_F(0.25)) : u.y));
        EXPECT_TRUE(le.pdf_pos == area_pdf);
        Float pos, dir;
        pbrt_light_pdf_le_pos(l, le.p_light, le.n_light, le.uv_light, le.ray.d, &pos, &dir);
        EXPECT_TRUE(pos == area_pdf);

        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(i == 2 ? 3 : 1, 1, 0), 0);
        PbrtLightLiSample li = pbrt_light_sample_li(l, ctx, u, &swl, false, nullptr, nullptr);
        EXPECT_TRUE(li.valid && li.L[0] > 0);
        /* The guided samples have squared distance 4.5. Without a guide,
         * the density is the reciprocal solid angle of the square. */
        Float pdf = guided ? area_pdf * PBRT_F(4.5) * cf_sqrt(PBRT_F(4.5)) / 2
                           : 1 / (4 * cf_atan2(1, 2 * cf_sqrt(6)));
        EXPECT_NEAR_F32(li.pdf, pdf, 1e-5f);
        EXPECT_NEAR_F32(pbrt_light_pdf_li(l, ctx, li.wi, false), pdf, 1e-5f);
    }
    pbrt_scene_destroy(&s);
}

static void test_required_ply(void) {
    const char *main = "build/test_tmp/ply-main.pbrt";
    const char *part = "build/test_tmp/ply-part.pbrt";
    const char *valid = "build/test_tmp/valid.ply";
    const char *target = "build/test_tmp/required.ply";
    const char *ply =
        "ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\n"
        "element face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n0 1 0\n3 0 1 2\n";
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n"
        "Shape \"plymesh\" \"string filename\" \"valid.ply\"\nImport \"ply-part.pbrt\"\n"
        "Shape \"plymesh\" \"string filename\" \"required.ply\"\n";
    const char *light = "AreaLightSource \"diffuse\"\n  Shape \"plymesh\" \"string filename\" \"required.ply\"\n";
    EXPECT_TRUE(sys_write_entire_file(main, src, strlen(src)));
    EXPECT_TRUE(sys_write_entire_file(part, light, strlen(light)));
    EXPECT_TRUE(sys_write_entire_file(valid, ply, strlen(ply)));
    (void)sys_unlink(target);

    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene s = {};
    PbrtParseError err = {};
    // The imported light owns the first reference, even after its parser has closed.
    for (int i = 0; i < 2; ++i) {
        if (i) EXPECT_TRUE(sys_write_entire_file(target, "ply\n", 4));
        bool ok = pbrt_scene_build_file(main, &opts, &s, &err);
        EXPECT_TRUE(!ok);
        if (ok) pbrt_scene_destroy(&s);
        EXPECT_TRUE(err.has_error && err.loc.filename && c_strstr(err.loc.filename, "ply-part.pbrt"));
        EXPECT_EQ_I64(err.loc.line, 2);
        EXPECT_EQ_I64(err.loc.column, 3);
        EXPECT_TRUE(c_strstr(err.message, "PLY") && c_strstr(err.message, "required.ply"));
    }
    EXPECT_TRUE(sys_write_entire_file(target, ply, strlen(ply)));
    bool ok = pbrt_scene_build_file(main, &opts, &s, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        EXPECT_EQ_I64(s.n_shapes, 3);
        EXPECT_EQ_I64(s.n_lights, 1);
        pbrt_scene_destroy(&s);
    }
    const char *empty = "WorldBegin\n  Shape \"plymesh\" \"string filename\" \"\"\n";
    ok = pbrt_scene_build_string(empty, strlen(empty), main, &opts, &s, &err);
    EXPECT_TRUE(!ok);
    if (ok) pbrt_scene_destroy(&s);
    EXPECT_TRUE(err.has_error && err.loc.line == 2 && err.loc.column == 3 && c_strstr(err.message, "filename"));
    (void)sys_unlink(target);
    (void)sys_unlink(valid);
    (void)sys_unlink(part);
    (void)sys_unlink(main);
}

static void test_ply_supported_faces(void) {
    const char *file = "build/test_tmp/faces.pbrt";
    const char *path = "build/test_tmp/faces.ply";
    const struct {
        int count;
        const char *faces;
        bool usable;
    } cases[] = {
        {0, "", false},
        {1, "5 0 1 2 4 3\n", false},
        {2, "5 0 1 2 4 3\n3 0 1 3\n", true},
        {1, "4 0 1 2 3\n", true},
    };
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char ply[512];
        usize n = c_snprintf(ply, sizeof(ply),
            "ply\nformat ascii 1.0\nelement vertex 5\nproperty float x\nproperty float y\nproperty float z\n"
            "element face %d\nproperty list uchar int vertex_indices\nend_header\n"
            "0 0 0\n1 0 0\n1 1 0\n0 1 0\n0.5 1.5 0\n%s", cases[i].count, cases[i].faces);
        EXPECT_TRUE(sys_write_entire_file(path, ply, n));
        for (int light = 0; light <= 1; ++light) {
            char src[256];
            usize len = c_snprintf(src, sizeof(src),
                "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n%s\n"
                "  Shape \"plymesh\" \"string filename\" \"faces.ply\"\n",
                light ? "AreaLightSource \"diffuse\"" : "");
            PbrtScene s = {};
            PbrtParseError err = {};
            bool ok = pbrt_scene_build_string(src, len, file, &opts, &s, &err);
            EXPECT_TRUE(ok == cases[i].usable);
            if (ok) {
                Ray ray = ray_make(vec3(.25f, .25f, -1), vec3(0, 0, 1), 0, -1);
                EXPECT_TRUE(pbrt_scene_intersect_p(&s, ray, 5, .5f));
                EXPECT_EQ_I64(s.n_lights, light);
                pbrt_scene_destroy(&s);
            } else {
                EXPECT_TRUE(err.has_error && err.loc.filename && c_streq(err.loc.filename, file));
                EXPECT_EQ_I64(err.loc.line, 4);
                EXPECT_EQ_I64(err.loc.column, 3);
                EXPECT_TRUE(c_strstr(err.message, "faces.ply") && c_strstr(err.message, "no triangles or quads"));
            }
        }
    }
    (void)sys_unlink(path);
}

static void test_bilinear_emission_errors(void) {
    const char *name = "build/test_tmp/required.pbrt";
    const char *src =
        "WorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"broken-guide.pfm\"\n"
        "  Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2]\n"
        "    \"point2 uv\" [0 0 1 0] \"string emissionfilename\" \"broken-guide.pfm\"\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    const char *path = "build/test_tmp/broken-guide.pfm";
    (void)sys_unlink(path);
    for (int i = 0; i < 2; ++i) {
        if (i) EXPECT_TRUE(sys_write_entire_file(path, "PF\n", 3));
        PbrtScene s = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), name, &opts, &s, &err);
        EXPECT_TRUE(!ok);
        if (ok) pbrt_scene_destroy(&s);
        EXPECT_TRUE(err.has_error && err.loc.filename && c_streq(err.loc.filename, name));
        EXPECT_EQ_I64(err.loc.line, 3);
        EXPECT_EQ_I64(err.loc.column, 3);
        EXPECT_TRUE(c_strstr(err.message, "emissionfilename") && c_strstr(err.message, "broken-guide.pfm"));
    }
    (void)sys_unlink(path);
}

/* CPU Disk::Sample and PDF at an oblique point, with the same position
   used for a spot near its penumbra. The reverse PDF retraces a shape. */
static void test_oblique_disk_and_spot(void) {
    const char *src =
        "Camera \"perspective\"\n"
        "WorldBegin\n"
        "LightSource \"spot\" \"point3 from\" [-0.54878 2.25110 2.37222] \"point3 to\" [0 0 0]\n"
        "    \"rgb I\" [5.09842 16.48745 31.66482] \"float coneangle\" 20\n"
        "Translate -0.54878 2.25110 2.37222\n"
        "Rotate 63.58197 -0.54968 -0.94181 -0.76670\n"
        "AreaLightSource \"diffuse\" \"bool twosided\" true\n"
        "Shape \"disk\" \"float radius\" 0.03291\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "tilted.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.n_lights, 2);
    if (scene.n_lights == 2) {
        SampledWavelengths swl = {.lambda = {460, 550, 625, 730}};
        PbrtLightSampleCtx ctx = pbrt_light_ctx_point(vec3(-1.125, -0.875, -2.25), 0);
        Vec2f u = vec2(PBRT_F(235.5) / 257, PBRT_F(196.5) / 259);
        int spot_index = scene.lights[0].kind == PBRT_LIGHT_SPOT ? 0 : 1;
        PbrtLightLiSample spot = pbrt_light_sample_li(&scene.lights[spot_index], ctx, u, &swl, false, nullptr, nullptr);
        PbrtLightLiSample disk = pbrt_light_sample_li(&scene.lights[1 - spot_index], ctx, u, &swl, false, nullptr, nullptr);
        EXPECT_TRUE(spot.valid && disk.valid);
        Float reverse_pdf = pbrt_light_pdf_li(&scene.lights[1 - spot_index], ctx, disk.wi, false);
        /* Sample the penumbra. Evaluation uses the ray transformed back
           to light space and can differ from the sampled PDF by one ULP. */
        Vec2f pos = vec2(PBRT_F(62.5) / 257, PBRT_F(238.5) / 259);
        PbrtLightLeSample le = pbrt_light_sample_le(&scene.lights[spot_index], pos,
            vec2(PBRT_F(247.5) / 256, 0), &swl, 0, nullptr, nullptr);
        EXPECT_TRUE(le.valid);
        Float pdf_pos, pdf_dir;
        pbrt_light_pdf_le_inf(&scene.lights[spot_index], le.ray, &pdf_pos, &pdf_dir);
        EXPECT_TRUE(le.pdf_pos == 1 && pdf_pos == 0);
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(le.ray.d.x == 0x1.b45000ad02a7dp-2);
        EXPECT_TRUE(le.pdf_dir == 0x1.f265147efbf77p+0 && pdf_dir == 0x1.f265147efbf78p+0);
        EXPECT_TRUE(spot.L[0] == 0x1.025eb2003b43ep-8);
        EXPECT_TRUE(disk.p_light_err.x == 0x1.8p-52);
        EXPECT_TRUE(reverse_pdf == 0x1.6d69e4069b500p+13);
#else
        EXPECT_TRUE(le.ray.d.x == 0x1.b45p-2f);
        EXPECT_TRUE(le.pdf_dir == 0x1.f26532p+0f && pdf_dir == 0x1.f26534p+0f);
        EXPECT_TRUE(spot.L[0] == 0x1.025e9cp-8f);
        EXPECT_TRUE(disk.p_light_err.x == 0x1.8p-23f);
        EXPECT_TRUE(reverse_pdf == 0x1.6d69e4p+13f);
#endif
    }
    pbrt_scene_destroy(&scene);
}

typedef struct {
    i32 calls;
    PbrtRNG rng;
} TrackingSampler;

static Float tracking_next(void *ctx) {
    TrackingSampler *s = ctx;
    ++s->calls;
    return pbrt_rng_float(&s->rng);
}

/* With zero extinction at 400 nm there are no random collisions. The
   three other wavelengths expose any per-segment PDF normalization. */
static void test_connection_transmittance(void) {
    const char *src =
        "MakeNamedMedium \"a\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [400 0 500 0.25 600 0.5 700 1] \"rgb sigma_s\" [0 0 0]\n"
        "MakeNamedMedium \"b\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [400 0 500 0.25 600 0.5 700 1] \"rgb sigma_s\" [0 0 0]\n"
        "WorldBegin\n"
        "Material \"interface\"\n"
        "MediumInterface \"a\" \"b\"\n"
        "Shape \"disk\" \"float height\" [1]\n"
        "MediumInterface \"\" \"\"\n"
        "Shape \"disk\" \"float height\" [2]\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "connection.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    Vec3f zero = vec3(0, 0, 0);
    SampledWavelengths swl = { .lambda = {400, 500, 600, 700}, .pdf = {1, 1, 1, 1} };
    TrackingSampler tracking = {0, pbrt_rng_make(13, 37)};
    SampledSpectrum tr = pbrt_scene_tr_visibility_sampled(
        &scene, zero, zero, zero, 0, vec3(0, 0, 2), zero, zero, 0, &swl,
        tracking_next, &tracking, PBRT_F(0.5));
    EXPECT_EQ_I64(tracking.calls, 2);
    SampledSpectrum sigma = {0, PBRT_F(0.25), PBRT_F(0.5), 1};
    SampledSpectrum ref = pbrt_fast_exp4(-sigma) *
                          pbrt_fast_exp4(sigma * spec_splat(PBRT_SHADOW_EPS - 1));
    ref /= spec_splat(spec_avg(ref));
    for (i32 i = 0; i < 4; ++i)
        EXPECT_NEAR_F32(tr[i], ref[i], PBRT_F(2e-6));
    /* The disk at z=2 is transparent and has no medium transition. */
    Vec3f from = vec3(0, 0, PBRT_F(1.5)), to = vec3(0, 0, PBRT_F(2.5));
    tr = pbrt_scene_tr_visibility_sampled(&scene, from, zero, zero, 1, to, zero, zero, 0,
                                           &swl, tracking_next, &tracking, PBRT_F(0.5));
    EXPECT_EQ_I64(tracking.calls, 4);
    EXPECT_NEAR_F32(tr[3] / tr[0], cf_exp(PBRT_F(-1.0) + PBRT_SHADOW_EPS / 2), PBRT_F(2e-6));
    Ray ray = ray_make(from, vec3(0, 0, 1), 0, 1);
    bool hit = pbrt_scene_intersect_tr(&scene, ray, 1, &swl, &tracking.rng, PBRT_F(0.5),
                                       nullptr, nullptr, &tr);
    EXPECT_TRUE(!hit);
    EXPECT_NEAR_F32(tr[3] / tr[0], cf_exp(PBRT_F(-1.0)), PBRT_F(2e-6));

    // The target starts above the interface. Offsetting either endpoint
    // reverses the normal component, placing the segment in medium b.
    Vec3f n = vec3(0, 0, 1), e = vec3(0, 0, PBRT_F(0.125));
    Vec3f near = vec3(1, 0, PBRT_F(0.0625));
    Float length = cf_sqrt(PBRT_F(1.0) + PBRT_F(0.0625) * PBRT_F(0.0625));
    for (i32 end = 0; end <= 1; ++end) {
        tr = pbrt_scene_tr_visibility_boundary(&scene, zero, end ? zero : e, n, 1, -1,
                                               near, end ? e : zero, n, 0, &swl,
                                               tracking_next, &tracking, PBRT_F(0.5));
        EXPECT_NEAR_F32(tr[3] / tr[0], cf_exp(length * (PBRT_SHADOW_EPS - 1)), PBRT_F(2e-6));
    }
    EXPECT_EQ_I64(tracking.calls, 8);
    tr = pbrt_scene_tr_visibility_boundary(&scene, zero, zero, n, 1, -1, near, zero, n, 0,
                                           &swl, tracking_next, &tracking, PBRT_F(0.5));
    EXPECT_TRUE(tr[3] == 1 && tracking.calls == 8);
    pbrt_scene_destroy(&scene);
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
    Vec3f cam_in_render = xf_point(&scene.render_from_world, vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(10.0)));
    EXPECT_NEAR_F32(cam_in_render.x, PBRT_F(0.0), PBRT_F(1e-4));
    EXPECT_NEAR_F32(cam_in_render.y, PBRT_F(0.0), PBRT_F(1e-4));
    EXPECT_NEAR_F32(cam_in_render.z, PBRT_F(0.0), PBRT_F(1e-4));

    /* Verify basic scene counts */
    EXPECT_EQ_I64(scene.film.full_resolution.x, 128);
    EXPECT_EQ_I64(scene.film.full_resolution.y, 128);
    EXPECT_EQ_I64(scene.integrator.kind, PBRT_INTEGRATOR_VOLPATH);
    EXPECT_EQ_I64(scene.integrator.max_depth, 6);
    EXPECT_TRUE(scene.bvh != nullptr);
    EXPECT_TRUE(scene.n_blas >= 1);
    EXPECT_EQ_I64(scene.n_instances, 2);
    /* The prototype already contains the camera translation (+10 Z).
       The instance transform should only translate by the declared +1. */
    EXPECT_TRUE(scene.bvh && scene.bvh->n_hot_instances == 2);
    if (scene.bvh && scene.bvh->n_hot_instances == 2) {
        for (i32 i = 0; i < 2; ++i)
            EXPECT_TRUE(scene.bvh->hot_instances[i].render_from_obj.m.m[2][3] == 1);
    }
    EXPECT_EQ_I64(scene.n_lights, 5); /* inf + dist + point + spot + ceiling BLP */
    EXPECT_EQ_I64(scene.n_infinite_lights, 1);
    EXPECT_EQ_I64(scene.media.count, 3);

    /* 1. Center ray (render origin (0,0,0) -> +Z):
     *    - pbrt_scene_intersect hits interface sphere front at render z = 9 (world z = -1)
     *    - pbrt_scene_intersect_tr skips interface sphere, traverses 2m of 'fog' (sigma_t=1),
     *      and hits diffuse back wall at render z = 14 (world z = +4)! */
    Ray center_ray = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    SurfaceInteraction si = {};
    Float t_hit = PBRT_F(0.0);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, center_ray, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    EXPECT_NEAR_F32(t_hit, PBRT_F(9.0), PBRT_F(1e-3));
    EXPECT_TRUE(pbrt_material_is_transparent(&scene.materials, si.material_id));
    EXPECT_TRUE(pbrt_scene_intersect_p(&scene, center_ray, PBRT_F(10.0), PBRT_F(0.5)));

    /* Verify interface material eval_bsdf returns false */
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.37));
    PbrtBSDF bsdf = {};
    bool has_bssrdf = false;
    EXPECT_TRUE(!pbrt_scene_eval_bsdf(&scene, &si, &swl, true, PBRT_F(0.5), &bsdf, nullptr, &has_bssrdf));

    /* Ratio-tracking transmittance across 128 RNG draws: E[Tr] = exp(-1.0 * 2.0) = 0.135335 */
    PbrtRNG rng = pbrt_rng_make(0x12345678ULL, 1ULL);
    f64 tr_sum = 0.0;
    const i32 N_TRIALS = 128;
    for (i32 i = 0; i < N_TRIALS; ++i) {
        SurfaceInteraction si_tr = {};
        Float t_tr = PBRT_F(0.0);
        SampledSpectrum tr = spec_zero();
        bool h = pbrt_scene_intersect_tr(&scene, center_ray, PBRT_INF, &swl, &rng, PBRT_F(0.5),
                                         &si_tr, &t_tr, &tr);
        EXPECT_TRUE(h);
        if (i == 0) {
            EXPECT_NEAR_F32(t_tr, PBRT_F(14.0), PBRT_F(1e-2));
            EXPECT_TRUE(!pbrt_material_is_transparent(&scene.materials, si_tr.material_id));
            EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si_tr, &swl, true, PBRT_F(0.5), &bsdf, nullptr, &has_bssrdf));
            EXPECT_TRUE(!has_bssrdf);
            SampledSpectrum f_val = pbrt_bsdf_f(&bsdf, vec3(0, 0, -1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
            EXPECT_TRUE(f_val[0] > PBRT_F(0.0) && !spec_has_nan(f_val));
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
            vec3(0, 0, PBRT_F(13.5)), vec3(0, 0, 0), vec3(0, 0, -1),
            PBRT_F(0.0), &swl, &rng, PBRT_F(0.5));
        vis_sum += (f64)v[0];
    }
    EXPECT_NEAR_F64(vis_sum / (f64)N_TRIALS, expected_tr, 0.06);

    SampledSpectrum v_occ = pbrt_scene_tr_visibility(
        &scene, vec3(-3, 0, 0), vec3(0, 0, 0), vec3(0, 0, 1), -1,
        vec3(-3, 0, PBRT_F(13.5)), vec3(0, 0, 0), vec3(0, 0, -1),
        PBRT_F(0.0), &swl, &rng, PBRT_F(0.5));
    EXPECT_TRUE(spec_is_zero(v_occ));

    // An opaque blocker or a vacuum-only segment consumes no MLT dimensions.
    // Entering fog after an interface consumes two, regardless of the number
    // of null collisions, and fixed endpoints still converge to exp(-2).
    TrackingSampler tracking = {0, pbrt_rng_make(13, 37)};
    Vec3f zero = vec3(0, 0, 0);
    SampledSpectrum blocked = pbrt_scene_tr_visibility_sampled(
        &scene, vec3(-3, 0, 0), zero, zero, 0, vec3(-3, 0, PBRT_F(13.5)), zero, zero,
        0, &swl, tracking_next, &tracking, PBRT_F(0.5));
    EXPECT_TRUE(spec_is_zero(blocked));
    SampledSpectrum clear = pbrt_scene_tr_visibility_sampled(
        &scene, zero, zero, zero, -1, vec3(0, 0, 1), zero, zero,
        0, &swl, tracking_next, &tracking, PBRT_F(0.5));
    EXPECT_TRUE(clear[0] == PBRT_F(1.0));
    EXPECT_EQ_I64(tracking.calls, 0);
    f64 sampled_sum = 0;
    for (i32 i = 0; i < 2048; ++i) {
        SampledSpectrum v = pbrt_scene_tr_visibility_sampled(
            &scene, zero, zero, zero, -1, vec3(0, 0, PBRT_F(13.5)), zero, zero,
            0, &swl, tracking_next, &tracking, PBRT_F(0.5));
        sampled_sum += v[0];
    }
    EXPECT_EQ_I64(tracking.calls, 4096);
    EXPECT_NEAR_F64(sampled_sum / 2048, expected_tr, 0.035);

    /* 3. Dispersive glass-BK7 sphere at render (-3, 0, 10) terminates secondary wavelengths */
    Ray glass_ray = ray_make(vec3(-PBRT_F(3.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, glass_ray, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    SampledWavelengths swl_disp = pbrt_swl_sample_visible(PBRT_F(0.41));
    EXPECT_TRUE(!swl_disp.secondary_terminated);
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_disp, true, PBRT_F(0.5), &bsdf, nullptr, &has_bssrdf));
    EXPECT_TRUE(swl_disp.secondary_terminated);
    EXPECT_TRUE(!has_bssrdf);

    /* 4. CoatedDiffuse with textured roughness at render (-3, 2.5, 10) */
    Ray coat_ray = ray_make(vec3(-PBRT_F(3.0), PBRT_F(2.5), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, coat_ray, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    SampledWavelengths swl_c = pbrt_swl_sample_visible(PBRT_F(0.5));
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_c, true, PBRT_F(0.5), &bsdf, nullptr, &has_bssrdf));

    /* 5. MixMaterial at render (0, 2.5, 10) */
    Ray mix_ray = ray_make(vec3(PBRT_F(0.0), PBRT_F(2.5), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, mix_ray, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_c, true, PBRT_F(0.2), &bsdf, nullptr, &has_bssrdf));
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_c, true, PBRT_F(0.8), &bsdf, nullptr, &has_bssrdf));

    /* 6. Subsurface Skin1 sphere at render (+3, 0, 10) + BSSRDF probe sampling */
    Ray sss_ray = ray_make(vec3(PBRT_F(3.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, sss_ray, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    TabulatedBSSRDF bssrdf = {};
    SampledWavelengths swl_sss = pbrt_swl_sample_visible(PBRT_F(0.55));
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl_sss, true, PBRT_F(0.5), &bsdf, &bssrdf, &has_bssrdf));
    EXPECT_TRUE(has_bssrdf);
    i32 sss_probe_ok = 0;
    for (i32 k = 0; k < 32; ++k) {
        BSSRDFSample bsp = {};
        Float u1 = pbrt_rng_f32(&rng);
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        if (pbrt_scene_sample_bssrdf_sp(&scene, si.material_id, &bssrdf, si.time, u1, u2, nullptr, &bsp)) {
            if (bsp.pdf[0] > PBRT_F(0.0) && !spec_has_nan(bsp.Sp)) ++sss_probe_ok;
        }
    }
    EXPECT_TRUE(sss_probe_ok > 0);

    /* 7. Instanced object hit at render (-5, -1, 11) and (+5, -1, 11) */
    Ray inst0 = ray_make(vec3(-PBRT_F(5.0), -PBRT_F(1.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    Ray inst1 = ray_make(vec3(PBRT_F(5.0), -PBRT_F(1.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, inst0, PBRT_F(12.0), PBRT_F(0.5), &si, &t_hit));
    EXPECT_NEAR_F32(t_hit, PBRT_F(10.55), PBRT_F(0.05));
    EXPECT_TRUE(pbrt_scene_intersect(&scene, inst1, PBRT_F(12.0), PBRT_F(0.5), &si, &t_hit));
    EXPECT_NEAR_F32(t_hit, PBRT_F(10.55), PBRT_F(0.05));

    /* 8. LoopSubdiv, BilinearMesh, Cylinder, Disk, Curve hits */
    Ray sub_ray = ray_make(vec3(PBRT_F(3.0), PBRT_F(2.5), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, sub_ray, PBRT_F(12.0), PBRT_F(0.5), &si, &t_hit));
    Ray blp_ray = ray_make(vec3(PBRT_F(0.0), PBRT_F(4.0), PBRT_F(10.5)), vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, blp_ray, PBRT_F(3.0), PBRT_F(0.5), &si, &t_hit));
    EXPECT_TRUE(si.area_light_id >= 0);
    Ray cyl_ray = ray_make(vec3(-PBRT_F(3.0), -PBRT_F(1.5), PBRT_F(10.0)), vec3(PBRT_F(0.0), -PBRT_F(1.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, cyl_ray, PBRT_F(3.0), PBRT_F(0.5), &si, &t_hit));
    Ray dsk_ray = ray_make(vec3(PBRT_F(0.0), -PBRT_F(2.5), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, dsk_ray, PBRT_F(12.0), PBRT_F(0.5), &si, &t_hit));
    Ray crv_ray = ray_make(vec3(PBRT_F(3.0), -PBRT_F(2.5), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, crv_ray, PBRT_F(12.0), PBRT_F(0.5), &si, &t_hit));

    /* 9. force_diffuse option check */
    scene.force_diffuse = true;
    EXPECT_TRUE(pbrt_scene_intersect(&scene, glass_ray, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    SampledWavelengths swl_fd = pbrt_swl_sample_visible(PBRT_F(0.5));
    PbrtSampler sampled;
    pbrt_sampler_clone(&sampled, &scene.sampler);
    pbrt_sampler_start_pixel(&sampled, pt2i(0, 0), 0, 0);
    EXPECT_TRUE(pbrt_scene_sampled_bsdf(&scene, &si, &swl_fd, &sampled, &bsdf, &has_bssrdf));
    EXPECT_TRUE(!has_bssrdf);
    EXPECT_TRUE(bsdf.bxdf.kind == PBRT_BXDF_KIND_DIFFUSE);

    pbrt_scene_destroy(&scene);
    EXPECT_TRUE(scene.bvh == nullptr);
}

// v4 texture evaluations at a fixed point with nonzero screen derivatives.
static void test_transformed_patterns(void) {
    static const char src[] =
        "WorldBegin\n"
        "AttributeBegin\n"
        "Translate 0.26 0.13 0.42\n"
        "Rotate 37 1 2 3\n"
        "Scale 0.85 0.42 1.3\n"
        "Texture \"direction-float\" \"float\" \"directionmix\" \"float tex1\" 0.07 \"float tex2\" 0.81 \"vector3 dir\" [0.24 0.95 0.19]\n"
        "Texture \"bilerp-planar-float\" \"float\" \"bilerp\" \"float v00\" 0.07 \"float v10\" 0.81 \"string mapping\" \"planar\" \"vector3 v1\" [0.94 0.77 -0.29] \"vector3 v2\" [0.1 0.28 0.85]\n"
        "Texture \"wrinkled\" \"float\" \"wrinkled\" \"integer octaves\" 5 \"float roughness\" 0.65\n"
        "Texture \"marble\" \"spectrum\" \"marble\" \"float scale\" 5 \"float variation\" 0.36\n"
        "AttributeEnd\n"
        "Shape \"sphere\"\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "patterns.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    const PbrtTexEvalCtx ctx = {
        .p = { -1.5, -0.875, -1.75 }, .n = { PBRT_F(0.6), 0, PBRT_F(0.8) },
        .uv = { 0.4375, -0.4375 },
        .dpdx = { 0.015625, 0.015625, -0.0078125 }, .dpdy = { 0.015625, -0.03125, 0.015625 },
    };
    const SampledWavelengths wl = { .lambda = { 420, 510, 610, 700 } };
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float expected[] = { 0x1.b9c84ef4784d2p-2, -0x1.b4d664bff6b16p+2, 0x1.f5f410540fa9dp-2, 0x1.ad7f7b3782945p-1 };
#else
    const Float expected[] = { 0x1.b9c84ep-2f, -0x1.b4d666p+2f, 0x1.f5f40ep-2f, 0x1.ad7f94p-1f };
#endif
    const PbrtTextureStore *store = &scene.textures;
    i32 count = 0;
    for (i32 i = 0; i < store->n_float; ++i) {
        if (store->float_texs[i].kind == PBRT_TEX_CONSTANT) continue;
        EXPECT_TRUE(count < 3 && pbrt_tex_eval_float(store, i, &ctx) == expected[count]);
        ++count;
    }
    EXPECT_EQ_I64(count, 3);
    EXPECT_TRUE(store->n_spec > 0 && pbrt_tex_eval_spectrum(store, 0, &ctx, &wl)[0] == expected[3]);
    pbrt_scene_destroy(&scene);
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

    Ray r = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
    SurfaceInteraction si = {};
    Float t_hit = PBRT_F(0.0);
    EXPECT_TRUE(pbrt_scene_intersect(&scene, r, PBRT_INF, PBRT_F(0.5), &si, &t_hit));
    SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.5));
    PbrtBSDF bsdf = {};
    EXPECT_TRUE(pbrt_scene_eval_bsdf(&scene, &si, &swl, true, PBRT_F(0.5), &bsdf, nullptr, nullptr));
    SampledSpectrum f_val = pbrt_bsdf_f(&bsdf, vec3(0, 0, -1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_TRUE(!spec_has_nan(f_val) && f_val[0] >= PBRT_F(0.0));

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
    if (!test_scene_path(path, sizeof(path), spec->rel_path) || !sys_file_exists(path)) {
        c_printf("    [SKIP] missing %s\n", spec->rel_path);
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
            Float px = (Float)pb.pmin.x + ((Float)gx + PBRT_F(0.5)) * (Float)pw / (Float)GRID;
            Float py = (Float)pb.pmin.y + ((Float)gy + PBRT_F(0.5)) * (Float)ph / (Float)GRID;
            PbrtCameraSample cs = {
                .p_film = vec2(px, py),
                .p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5)),
                .time   = PBRT_F(0.5),
                .filter_weight = PBRT_F(1.0),
            };
            SampledWavelengths swl = pbrt_swl_sample_visible(pbrt_rng_f32(&rng));
            Ray ray = {};
            Float rw = pbrt_camera_generate_ray(&scene.camera, cs, &swl, &ray);
            if (!(rw > PBRT_F(0.0))) continue;

            SurfaceInteraction si = {};
            Float t_hit = PBRT_INF;
            SampledSpectrum tr = spec_splat(PBRT_F(1.0));
            bool hit = pbrt_scene_intersect_tr(&scene, ray, PBRT_INF, &swl, &rng,
                                               pbrt_rng_f32(&rng), &si, &t_hit, &tr);
            if (spec_has_nan(tr)) ++nan_count;
            if (tr[0] < PBRT_F(0.999)) ++med_atten;

            if (hit) {
                ++hits;
                if (cf_isnan(si.p.x) || cf_isnan(si.n.x) || cf_isnan(si.shading.n.x))
                    ++nan_count;

                PbrtBSDF bsdf = {};
                TabulatedBSSRDF bssrdf = {};
                bool has_bssrdf = false;
                Float u_mix = pbrt_rng_f32(&rng);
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
                                    nullptr, &bsp) && bsp.pdf[0] > PBRT_F(0.0) && !spec_has_nan(bsp.Sp)) {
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

static void test_spectrum_table_lifetime(void) {
    // The root file takes precedence over the one next to the included material.
    // Retain all seven pairs after the parser and the file buffers are gone.
    static const char dir[] = "build/test_tmp/spectrum";
    static const char sub[] = "build/test_tmp/spectrum/sub";
    static const char entry[] = "build/test_tmp/spectrum/main.pbrt";
    static const char included[] = "build/test_tmp/spectrum/sub/glass.pbrt";
    static const char data[] = "build/test_tmp/spectrum/ior.spd";
    static const char local[] = "build/test_tmp/spectrum/sub/ior.spd";
    static const char bare[] = "build/test_tmp/spectrum/curve";
    static const char main_scene[] =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "WorldBegin\nInclude \"sub/glass.pbrt\"\n";
    static const char materials[] =
        "Material \"dielectric\" \"spectrum eta\" [450 1.25 475 1.75 500 1.375 "
        "525 1.5 550 1.875 625 1.3125 650 1.75]\nShape \"sphere\"\n"
        "Material \"dielectric\" \"spectrum eta\" \"ior.spd\"\nShape \"sphere\"\n"
        "Material \"dielectric\" \"spectrum eta\" \"curve\"\nShape \"sphere\"\n";
    static const char table[] =
        "# glass\n450 1.25\n475 1.75\n500 1.375\n525 1.5\n550 1.875\n625 1.3125\n650 1.75\n";
    static const char different[] = "450 1.875\n650 2\n";
    (void)sys_mkdir(dir);
    (void)sys_mkdir(sub);
    EXPECT_TRUE(sys_write_entire_file(entry, main_scene, sizeof(main_scene) - 1));
    EXPECT_TRUE(sys_write_entire_file(included, materials, sizeof(materials) - 1));
    EXPECT_TRUE(sys_write_entire_file(data, table, sizeof(table) - 1));
    EXPECT_TRUE(sys_write_entire_file(bare, table, sizeof(table) - 1));
    EXPECT_TRUE(sys_write_entire_file(local, different, sizeof(different) - 1));

    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_file(entry, &opts, &scene, &err);
    (void)sys_unlink(entry);
    (void)sys_unlink(included);
    (void)sys_unlink(data);
    (void)sys_unlink(bare);
    (void)sys_unlink(local);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.materials.n_materials, 4);
    SurfaceInteraction si = {};
    si.wo = si.n = si.shading.n = vec3(0, 0, 1);
    si.dpdu = si.shading.dpdu = vec3(1, 0, 0);
    si.dpdv = si.shading.dpdv = vec3(0, 1, 0);
    for (i32 i = 1; i < scene.materials.n_materials; ++i) {
        const PbrtMaterial *mat = pbrt_mat_store_get(&scene.materials, i);
        EXPECT_TRUE(mat && mat->kind == PBRT_MAT_DIELECTRIC);
        if (!mat || mat->kind != PBRT_MAT_DIELECTRIC) continue;
        const PbrtSpectrum *s = &mat->dielectric.eta_spec;
        const Float wavelengths[] = {PBRT_F(449.5), 450, 475, 550, 600, 650, PBRT_F(650.5)};
        const Float expected[] = {0, PBRT_F(1.25), PBRT_F(1.75), PBRT_F(1.875),
                                  PBRT_F(1.5), PBRT_F(1.75), 0};
        si.material_id = i;
        for (i32 j = 0; j < 7; ++j) {
            SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.4));
            swl.lambda[0] = wavelengths[j];
            EXPECT_TRUE(pbrt_spectrum_eval_lambda(s, wavelengths[j]) == expected[j]);
            PbrtBSDF bsdf = {};
            EXPECT_TRUE(pbrt_material_eval_bsdf(&scene.materials, &scene.textures, i, &si,
                                                &swl, true, PBRT_F(0.5), &bsdf, nullptr, nullptr));
            EXPECT_TRUE(swl.secondary_terminated);
            EXPECT_TRUE(bsdf.bxdf.dielectric.eta == (expected[j] == 0 ? 1 : expected[j]));
        }
    }
    pbrt_scene_destroy(&scene);
}

static void test_realistic_camera_file_loc_lifetime(void) {
    /* Regression: pbrt_scene_build_file frees parser fname_arena before Phase 2
     * resolve_asset_path(..., b->cam_loc, lfile). Ensure Included Camera "realistic"
     * resolves relative lensfile cleanly without UAF/SIGSEGV in both FP32 and FP64. */
    const char *dir     = "build/test_tmp/pbrt_c_realcam_loc_test";
    const char *ldir    = "build/test_tmp/pbrt_c_realcam_loc_test/lenses";
    const char *lpath   = "build/test_tmp/pbrt_c_realcam_loc_test/lenses/synth.dat";
    const char *subpath = "build/test_tmp/pbrt_c_realcam_loc_test/cam_sub.pbrt";
    const char *mpath   = "build/test_tmp/pbrt_c_realcam_loc_test/main.pbrt";
    static const char LENS_DAT[] =
        "# synthetic 2-element biconvex lens\n"
        "100.0  10.0  1.5  40.0\n"
        "-100.0 100.0 1.0  40.0\n";
    static const char SUB_PBRT[] =
        "LookAt 0 0 -5  0 0 0  0 1 0\n"
        "Camera \"realistic\" \"string lensfile\" \"lenses/synth.dat\" \"float focusdistance\" 5.0\n";
    static const char MAIN_PBRT[] =
        "Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\n"
        "Include \"cam_sub.pbrt\"\n"
        "WorldBegin\n"
        "LightSource \"infinite\" \"rgb L\" [ 1 1 1 ]\n"
        "Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n"
        "Shape \"sphere\" \"float radius\" 1.0\n";

    (void)sys_mkdir(dir);
    (void)sys_mkdir(ldir);
    EXPECT_TRUE(sys_write_entire_file(lpath, LENS_DAT, sizeof(LENS_DAT) - 1));
    EXPECT_TRUE(sys_write_entire_file(subpath, SUB_PBRT, sizeof(SUB_PBRT) - 1));
    EXPECT_TRUE(sys_write_entire_file(mpath, MAIN_PBRT, sizeof(MAIN_PBRT) - 1));

    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_file(mpath, &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        EXPECT_EQ_I64(scene.camera.kind, PBRT_CAM_REALISTIC);
        SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.5));
        PbrtCameraSample cs = { vec2(PBRT_F(8.0), PBRT_F(8.0)), vec2(PBRT_F(0.5), PBRT_F(0.5)), PBRT_F(0.5), PBRT_F(1.0) };
        Ray r;
        Float wt = pbrt_camera_generate_ray(&scene.camera, cs, &swl, &r);
        EXPECT_TRUE(wt > PBRT_F(0.0));
        EXPECT_NEAR_F32(v3_len(r.d), PBRT_F(1.0), PBRT_F(1e-5));
    }
    pbrt_scene_destroy(&scene);

    (void)sys_unlink(mpath);
    (void)sys_unlink(subpath);
    (void)sys_unlink(lpath);
    (void)sys_rmdir(ldir);
    (void)sys_rmdir(dir);
}

static void test_mix_name_keys(void) {
    /* CPU choices for 64 points. The first two pairs share the same
     * concatenation. Reversing declaration order must leave each mask intact. */
    static const struct { const char *a, *b; u64 mask32, mask64; } cases[] = {
        {"ab", "c", 0x36d7f7e5f4350a19ULL, 0x27f8c838cab2aeadULL},
        {"a", "bc", 0x41e077462de70e1cULL, 0x7fe22efe26abb169ULL},
        {"caf\xc3\xa9", "silver", 0xf8088b5507754aa8ULL, 0x50f14b02681b0785ULL}
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        for (int reverse = 0; reverse < 2; ++reverse) {
            char src[512];
            c_snprintf(src, sizeof(src),
                       "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\n"
                       "MakeNamedMaterial \"%s\" \"string type\" \"diffuse\"\n"
                       "MakeNamedMaterial \"%s\" \"string type\" \"diffuse\"\n"
                       "Material \"mix\" \"string materials\" [\"%s\" \"%s\"]\nShape \"disk\"\n",
                       reverse ? cases[i].b : cases[i].a, reverse ? cases[i].a : cases[i].b,
                       cases[i].a, cases[i].b);
            PbrtScene scene = {};
            PbrtParseError err = {};
            PbrtSceneOptions opts = pbrt_scene_options_default();
            bool ok = pbrt_scene_build_string(src, strlen(src), "mix.pbrt", &opts, &scene, &err);
            EXPECT_TRUE(ok);
            int found = 0;
            for (i32 j = 0; ok && j < scene.materials.n_materials; ++j) {
                const PbrtMaterial *m = pbrt_mat_store_get(&scene.materials, j);
                if (m->kind != PBRT_MAT_MIX) continue;
                ++found;
                u64 mask = 0;
                SurfaceInteraction si = { .wo = vec3(0, 0, 1) };
                for (int k = 0; k < 64; ++k) {
                    si.p = vec3((Float)k, 0, 0);
                    i32 id = pbrt_material_resolve_mix(&scene.materials, &scene.textures, j, &si, -1);
                    if (id == m->mix.mat_id[1]) mask |= 1ULL << k;
                }
                EXPECT_TRUE(mask == (sizeof(Float) == 4 ? cases[i].mask32 : cases[i].mask64));
            }
            EXPECT_EQ_I64(found, 1);
            pbrt_scene_destroy(&scene);
        }
    }
}

static void test_mipmap_cache_precision(void) {
    const char *path = "build/test_tmp/pbrt_c_cache.png";
    u8 rgb[] = {91, 143, 227};
    CImage img = {.width=1, .height=1, .n_channels=3, .fmt=CIMG_FMT_U8, .pixels_u8=rgb};
    EXPECT_TRUE(c_png_write(path, &img));
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "Camera \"perspective\"\nWorldBegin\n"
        "Texture \"a\" \"float\" \"imagemap\" \"string filename\" \"build/test_tmp/pbrt_c_cache.png\" \"string encoding\" \"gamma 2\"\n"
        "Texture \"b\" \"float\" \"imagemap\" \"string filename\" \"build/test_tmp/pbrt_c_cache.png\" \"string encoding\" \"gamma 2.0000001\"\n"
        "Texture \"c\" \"float\" \"imagemap\" \"string filename\" \"build/test_tmp/pbrt_c_cache.png\" \"string encoding\" \"gamma 2.0002\"\n"
        "Texture \"d\" \"float\" \"imagemap\" \"string filename\" \"build/test_tmp/pbrt_c_cache.png\" \"string encoding\" \"gamma 2\" \"float maxanisotropy\" 8.001\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError error = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "cache.pbrt", &opts, &scene, &error);
    EXPECT_TRUE(ok);
    if (ok) {
        EXPECT_EQ_I64(scene.textures.n_mipmaps, sizeof(Float) == 4 ? 3 : 4);
        pbrt_scene_destroy(&scene);
    }
    sys_unlink(path);
}

static void test_crop_precision_and_bounds(void) {
    static const char film[] =
        "\n  Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 8 \"float cropwindow\" [0 %s 0 1]\n"
        "WorldBegin\n";
    const char *above = sizeof(Float) == 4 ? "0.50000002980232238770" : "0.50000000000000005552";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene scene = {};
    PbrtParseError err = {};
    char src[256];
    c_snprintf(src, sizeof(src), film, above);
    bool ok = pbrt_scene_build_string(src, strlen(src), "crop.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (ok) EXPECT_EQ_I64(scene.film.pixel_bounds.pmax.x, 9);
    pbrt_scene_destroy(&scene);

    c_snprintf(src, sizeof(src), film, "1e-100000");
    ok = pbrt_scene_build_string(src, strlen(src), "crop.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(!ok && err.has_error);
    EXPECT_TRUE(err.loc.filename && c_streq(err.loc.filename, "crop.pbrt"));
    EXPECT_EQ_I64(err.loc.line, 2);
    EXPECT_EQ_I64(err.loc.column, 3);
    EXPECT_TRUE(c_strstr(err.message, "pixel bounds") != nullptr);
    pbrt_scene_destroy(&scene);

    c_snprintf(src, sizeof(src), film, above);
    opts.has_crop_window = true;
    opts.crop_window = (Bounds2f){ { 0, PBRT_F(0.25) }, { 1, PBRT_F(0.25) } };
    ok = pbrt_scene_build_string(src, strlen(src), "crop.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(!ok && err.has_error);
    EXPECT_TRUE(c_strstr(err.message, "pixel bounds") != nullptr);
    pbrt_scene_destroy(&scene);
}

static void test_medium_cloud_options(void) {
    const struct { const char *param, *unused; u32 line; } cases[] = {
        {"\"float scale\" 2", "scale", 4},
        {"\"rgb Le\" [1 2 3]", "Le", 4},
        {"\"float Lescale\" 2", "Lescale", 4},
        {"\"float densityy\" 1", "densityy", 4},
        {"\"integer density\" 1 \"float density\" 0.5", "density", 4},
        {"\"vector3 p1\" [1 1 1]", "p1", 4},
        {"\"float sigma_a\" 0.5", "sigma_a", 4},
        {"\"texture sigma_s\" \"paint\"", "sigma_s", 4},
        {"\"rgb sigma_s\" [1 1 1] \"spectrum sigma_s\" [400 1 700 2]", "sigma_s", 4},
        {"\"float scale\" 2\n    \"rgb Le\" [1 1 1]", "Le", 5},
    };
    PbrtSceneOptions opts = {.quiet = true};
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char src[512], expected[96];
        c_snprintf(src, sizeof(src),
                   "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
                   "WorldBegin\nMakeNamedMedium \"sky\" \"string type\" \"cloud\"\n"
                   "    %s\n", cases[i].param);
        c_snprintf(expected, sizeof(expected), "\"%s\": unused parameter.", cases[i].unused);
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "cloud-options.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(!ok);
        if (ok) { pbrt_scene_destroy(&scene); continue; }
        EXPECT_TRUE(err.has_error && err.loc.filename && c_streq(err.loc.filename, "cloud-options.pbrt"));
        EXPECT_EQ_I64(err.loc.line, cases[i].line);
        EXPECT_EQ_I64(err.loc.column, 5);
        EXPECT_TRUE(c_streq(err.message, expected));
    }

    /* Unused Attribute defaults are allowed. Only a used declaration with
     * the same type and name shadows a previous explicit parameter. */
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
        "WorldBegin\nAttribute \"medium\" \"float scale\" 7 \"float sigma_s\" 3\n"
        "MakeNamedMedium \"sky\" \"string type\" \"cloud\"\n"
        "    \"float g\" 0.1 \"float g\" 0.5 \"blackbody sigma_a\" 3500\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "cloud-attrs.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    const SampledWavelengths swl = {.lambda = {400, 500, 600, 700}};
    EXPECT_TRUE(scene.media.count == 1);
    if (scene.media.count == 1) {
        PbrtMediumProps mp = pbrt_medium_sample_point(&scene.media.items[0], vec3(0.5f, 0.5f, 0.5f), &swl);
        PbrtSpecParam blackbody = pbrt_spec_param_blackbody(3500);
        SampledSpectrum sa = pbrt_spec_param_sample_tabulated(&blackbody, &swl);
        EXPECT_TRUE(mp.g == 0.5f && mp.sigma_s[0] > 0 && mp.sigma_a[0] == mp.sigma_s[0] * sa[0]);
        pbrt_spec_param_destroy(&blackbody);
    }
    pbrt_scene_destroy(&scene);
}

static void test_medium_cloud(void) {
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
        "MakeNamedMedium \"sky\" \"string type\" \"cloud\"\n"
        "MediumInterface \"\" \"sky\"\n"
        "Camera \"perspective\"\n"
        "WorldBegin\n"
        "AttributeBegin\n"
        "    Translate -3 4 2\n"
        "    Scale 2 0.5 4\n"
        "    MakeNamedMedium \"bank\" \"string type\" \"cloud\"\n"
        "        \"point3 p0\" [2 2 2] \"point3 p1\" [-1 -1 -1]\n"
        "        \"float density\" 1.75 \"float wispiness\" 0.625 \"float frequency\" 3.25\n"
        "        \"spectrum sigma_a\" [400 0.125 500 0.5 600 1 700 1.25]\n"
        "        \"rgb sigma_s\" [0.25 0.75 1.5] \"float g\" -0.375\n"
        "AttributeEnd\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = {.quiet = true};
    bool ok = pbrt_scene_build_string(src, strlen(src), "cloud.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.camera.medium_id, 0);
    EXPECT_EQ_I64(scene.media.count, 2);
    if (scene.media.count != 2) {
        pbrt_scene_destroy(&scene);
        return;
    }
    const PbrtMedium *sky = &scene.media.items[0], *bank = &scene.media.items[1];
    EXPECT_TRUE(sky->kind == PBRT_MEDIUM_CLOUD && bank->kind == PBRT_MEDIUM_CLOUD);
    EXPECT_TRUE(sky->bounds.pmin.x == 0 && sky->bounds.pmax.z == 1);
    EXPECT_TRUE(bank->bounds.pmin.y == -1 && bank->bounds.pmax.y == 2);
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float d0 = 0x1.68c0e3aba6f27p-4, d1 = 0x1.3cb403489e4f8p-2;
#else
    const Float d0 = 0x1.68b8fep-4f, d1 = 0x1.3cb25p-2f;
#endif
    const SampledWavelengths swl = {.lambda = {400, 500, 600, 700}};
    PbrtMediumProps def = pbrt_medium_sample_point(sky, vec3(0.5f, 0.5f, 0.5f), &swl);
    EXPECT_TRUE(def.sigma_a[0] == d0 && def.sigma_s[0] == d0 && def.g == 0);

    /* Local (.375,.625,.125). The bounds clip rays without renormalizing
     * the density coordinates. */
    Vec3f p = vec3(-2.25f, 4.3125f, 2.5f);
    PbrtMediumProps mp = pbrt_medium_sample_point(bank, p, &swl);
    EXPECT_TRUE(mp.g == -0.375f && !pbrt_medium_is_emissive(bank));
    SampledSpectrum sa = {0.125f, 0.5f, 1, 1.25f};
    PbrtSpecParam rgb = pbrt_spec_param_rgb_unbounded(pbrt_colorspace_get(PBRT_CS_SRGB),
                                                       vec3(0.25f, 0.75f, 1.5f));
    SampledSpectrum ss = pbrt_spec_param_sample_tabulated(&rgb, &swl);
    Ray ray = {p, vec3(1, 0, 0), 0, 1};
    PbrtRayMajIter it;
    PbrtRayMajSeg seg = {};
    pbrt_medium_sample_ray(bank, ray, 1, &swl, &it);
    EXPECT_TRUE(pbrt_ray_maj_next(&it, &seg));
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(mp.sigma_a[i] == sa[i] * d1 && mp.sigma_s[i] == ss[i] * d1);
        EXPECT_TRUE(mp.Le[i] == 0 && seg.sigma_maj[i] == sa[i] + ss[i]);
    }
    pbrt_spec_param_destroy(&rgb);
    pbrt_scene_destroy(&scene);
}

static void test_medium_emission(void) {
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
        "WorldBegin\n"
        "MakeNamedMedium \"thermal\" \"string type\" \"uniformgrid\"\n"
        "    \"integer nx\" 2 \"integer ny\" 1 \"integer nz\" 1\n"
        "    \"float density\" [0.3125 0.9375] \"float temperature\" [2400 3600] \"float temperaturecutoff\" 100\n"
        "MakeNamedMedium \"thermal-scaled\" \"string type\" \"uniformgrid\"\n"
        "    \"integer nx\" 2 \"integer ny\" 1 \"integer nz\" 1\n"
        "    \"float density\" [0.3125 0.9375] \"float temperature\" [2400 3600] \"float temperatureoffset\" 100\n"
        "    \"float Lescale\" [2 6]\n"
        "MakeNamedMedium \"rgb\" \"string type\" \"rgbgrid\"\n"
        "    \"integer nx\" 2 \"integer ny\" 1 \"integer nz\" 1\n"
        "    \"rgb sigma_a\" [0.1875 0.25 0.3125 0.1875 0.25 0.3125]\n"
        "    \"rgb Le\" [0.875 0.3125 0.1875 0.125 0.5 0.9375] \"float Lescale\" 3\n"
        "MakeNamedMedium \"uniform-scaled\" \"string type\" \"uniformgrid\"\n"
        "    \"integer nx\" 2 \"integer ny\" 1 \"integer nz\" 1\n"
        "    \"float density\" [0.3125 0.9375] \"rgb sigma_a\" [0.1875 0.25 0.3125] \"float scale\" 1.8125\n"
        "    \"rgb Le\" [0.875 0.3125 0.1875] \"float Lescale\" [3 7]\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = {.quiet = true};
    EXPECT_TRUE(pbrt_scene_build_string(src, strlen(src), "emission.pbrt", &opts, &scene, &err));
    EXPECT_EQ_I64(scene.media.count, 4);

    /* v4 SamplePoint, including one-cell emission falloff, temperature cutoff,
     * per-voxel illuminant and normalization before filtering. */
    const SampledWavelengths swl = {.lambda = {477.5, 595, 712.5, 830}};
    const Float x[] = {0.25, 0.5, 0.40625, PBRT_F(3.0) / 129};
    const SampledSpectrum expected[] = {
#ifdef PBRT_FLOAT_AS_DOUBLE
        { 0.027901373614518395, 0.12344733980615044, 0.28391065032247048, 0.45884964432622044 },
        { 0.70215124337073087, 1.8193032563134437, 2.9246056690866169, 3.6593330565946816 },
        { 1.4063800848504449, 1.2936269483746097, 2.3351994128271327, 2.1777221678139496 },
        { 0.0039475855698687182, 0.0077956491185807398, 0.017002927438308675, 0.016089580571453231 },
#else
        { 0.0279014073, 0.123447344, 0.283910751, 0.45884943 },
        { 0.702151418, 1.81930315, 2.92460561, 3.65933132 },
        { 1.40638113, 1.29362833, 2.33520007, 2.17772245 },
        { 0.00394759234, 0.00779566215, 0.0170029402, 0.0160895903 },
#endif
    };
    for (i32 j = 0; j < 4 && j < scene.media.count; ++j) {
        Vec3f p = vec3(x[j], PBRT_F(0.5), PBRT_F(0.5));
        PbrtMediumProps mp = pbrt_medium_sample_point(&scene.media.items[j], p, &swl);
        for (i32 k = 0; k < 4; ++k) EXPECT_TRUE(mp.Le[k] == expected[j][k]);
    }
    pbrt_scene_destroy(&scene);
}

static void test_scene_seed_precedence(void) {
    const char *cases[] = {
        "Sampler \"independent\"\nWorldBegin\n",
        "Option \"seed\" 0\nSampler \"independent\" \"integer seed\" 719\nWorldBegin\n",
        "Sampler \"independent\" \"integer seed\" 0\nOption \"seed\" 311\nWorldBegin\n",
        "Sampler \"independent\"\nOption \"seed\" 0\nWorldBegin\n",
        "Sampler \"independent\" \"integer seed\" -1\nWorldBegin\n",
    };
    const i32 render[] = {91, 0, 311, 0, 91}, camera[] = {91, 719, 0, 0, -1};
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.seed = 91;
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(cases[i], strlen(cases[i]), "seed.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (ok) {
            EXPECT_TRUE(pbrt_scene_render_seed(&scene, &opts) == render[i]);
            EXPECT_TRUE(pbrt_scene_sampler_seed(&scene, &opts) == camera[i]);
            opts.seed = 37;
            EXPECT_TRUE(pbrt_scene_render_seed(&scene, &opts) == (i == 0 || i == 4 ? 37 : render[i]));
            EXPECT_TRUE(pbrt_scene_sampler_seed(&scene, &opts) == (i == 0 ? 37 : camera[i]));
        }
        pbrt_scene_destroy(&scene);
    }
}

static void test_mlt_float_defaults(void) {
    const char *cases[] = {
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nIntegrator \"mlt\"\nWorldBegin\n",
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nIntegrator \"mlt\" \"float sigma\" 0.01 \"float largestepprobability\" 0.3\nWorldBegin\n",
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(cases[i], strlen(cases[i]), "mlt.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (ok) {
            EXPECT_TRUE(scene.integrator.sigma == (i ? PBRT_F(0.01) : 0.01f));
            EXPECT_TRUE(scene.integrator.large_step_prob == (i ? PBRT_F(0.3) : 0.3f));
        }
        pbrt_scene_destroy(&scene);
    }
}

static void test_camera_render_frame(void) {
    static const struct { const char *directives; Float sx, tx; } cases[] = {
        { "Camera \"perspective\" Option \"rendercoordsys\" \"world\"", -1, 3 },
        { "Option \"rendercoordsys\" \"world\" Camera \"perspective\"", 1, 0 },
        { "Camera \"perspective\" Option \"rendercoordsys\" \"cameraworld\" "
          "Camera \"orthographic\" Option \"rendercoordsys\" \"world\"", 1, -3 },
        { "", 1, 0 },
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char src[512];
        c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
            "Translate 3 0 0 Scale -1 1 1\n%s\nWorldBegin\n", cases[i].directives);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.render_coord_sys = PBRT_RENDER_CS_CAMERA;
        PbrtParseError err = {};
        bool built = pbrt_scene_build_string(src, strlen(src), "frame.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(built);
        if (!built) continue;
        EXPECT_TRUE(scene.render_from_world.m.m[0][0] == cases[i].sx);
        EXPECT_TRUE(scene.render_from_world.m.m[0][3] == cases[i].tx);
        pbrt_scene_destroy(&scene);
    }
}

static void test_final_camera_validation(void) {
    static const struct { const char *transform, *params, *message; } cases[] = {
        { "", "\"perspective\" \"float shutteropen\" 2 \"float shutterclose\" 2", "shutterclose" },
        { "", "\"orthographic\" \"float shutterclose\" -1", "shutterclose" },
        { "", "\"realistic\"", "lensfile" },
        { "", "\"realistic\" \"string lensfile\" \"\"", "lensfile" },
        { "", "\"realistic\" \"string lensfile\" \"missing-lens.dat\"", "missing-lens.dat" },
        { "", "\"realistic\" \"string lensfile\" \"broken-lens.dat\"", "broken-lens.dat" },
        { "Rotate 32 0 0 0", "\"perspective\"", "transform" },
        { "ActiveTransform StartTime LookAt 0 0 0 0 0 1 0 0 1 ActiveTransform All", "\"perspective\"", "transform" },
        { "ConcatTransform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]", "\"perspective\"", "transform" },
        { "Rotate 35 2 4 5 Scale 0 1 1 Rotate 32 3 4 1", "\"perspective\"", "transform" },
        { "Scale 1 0 1", "\"perspective\"", "transform" },
        { "Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]", "\"spherical\"", "transform" },
        { "Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]", "\"orthographic\"", "transform" },
        { "ActiveTransform StartTime Scale 0 1 1 ActiveTransform All", "\"perspective\"", "transform" },
        { "ActiveTransform EndTime Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All", "\"orthographic\"", "transform" },
        { "LookAt 0 0 0 0 0 0 0 1 0", "\"perspective\"", "transform" },
        { "LookAt 0 0 0 0 0 1 0 0 0", "\"perspective\"", "transform" },
        { "LookAt 0 0 0 0 0 1 0 0 1", "\"perspective\"", "transform" },
        { "LookAt 0 0 0 1 2 3 3 6 9", "\"perspective\"", "transform" },
        { "Scale 1 0 1", "\"realistic\"", "transform" },
        { "Scale 1 0 1", "\"realistic\" \"float shutterclose\" 0", "shutterclose" },
        /* Finite inputs can overflow the matrix, its inverse, or the camera position. */
#ifdef PBRT_FLOAT_AS_DOUBLE
        { "Transform [1e200 0 0 0  0 1e200 0 0  0 0 1e200 0  1 0 0 1]", "\"perspective\"", "transform" },
        { "Scale 1e200 1 1 Scale 1e200 1 1", "\"perspective\"", "transform" },
        { "Scale 1e-200 1 1 Scale 1e-200 1 1", "\"perspective\"", "transform" },
        { "Transform [1e-200 0 0 0  0 1 0 0  0 0 1 0  -1e199 0 0 2e199]", "\"perspective\"", "transform" },
#else
        { "Transform [1e20 0 0 0  0 1e20 0 0  0 0 1e20 0  1 0 0 1]", "\"perspective\"", "transform" },
        { "Scale 1e20 1 1 Scale 1e20 1 1", "\"perspective\"", "transform" },
        { "Scale 1e-20 1 1 Scale 1e-20 1 1", "\"perspective\"", "transform" },
        { "Transform [1e-20 0 0 0  0 1 0 0  0 0 1 0  -1e19 0 0 2e19]", "\"perspective\"", "transform" },
#endif
        { "ActiveTransform EndTime Scale 1 0 1 ActiveTransform All", "\"perspective\"", "transform" },
        { "ActiveTransform EndTime Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1] ActiveTransform All", "\"perspective\"", "transform" },
        { "ActiveTransform StartTime Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All", "\"orthographic\"", "transform" },
    };
    const char *lens = "build/test_tmp/broken-lens.dat";
    const char *truncated = "50 5 1.5 30\n0 2 1.0\n";
    EXPECT_TRUE(sys_write_entire_file(lens, truncated, strlen(truncated)));
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene scene = {};
    PbrtParseError err = {};
    const char *name = "build/test_tmp/camera.pbrt";
    for (usize i = 0; i < sizeof(cases) / sizeof(*cases); ++i) {
        char src[512];
        c_snprintf(src, sizeof(src), "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
                   "%s\n  Camera %s\nWorldBegin\n", cases[i].transform, cases[i].params);
        bool ok = pbrt_scene_build_string(src, strlen(src), name, &opts, &scene, &err);
        EXPECT_TRUE(!ok && err.has_error);
        EXPECT_TRUE(err.loc.filename && c_streq(err.loc.filename, name));
        EXPECT_EQ_I64(err.loc.line, 3);
        EXPECT_EQ_I64(err.loc.column, 3);
        EXPECT_TRUE(c_strstr(err.message, cases[i].message) != nullptr);
        if (ok) pbrt_scene_destroy(&scene);
    }
    (void)sys_unlink(lens);
    const char *valid_xf[] = {
        sizeof(Float) == 4 ? "Scale 3.4028234663852886e38 1 1" : "Scale 1.7976931348623157e308 1 1",
        "Scale 1 -1 1",
        "ActiveTransform EndTime Scale 1 2 3 ActiveTransform All",
        "Transform [1 0 0 0.25  0 1 0 0  0 0 1 0  0 0 0 1]",
        "LookAt 0 0 -1 0 0 1 0 1 0",
    };
    for (usize i = 0; i < ARRAY_LEN(valid_xf); ++i) {
        char src[512];
        c_snprintf(src, sizeof(src), "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
                   "%s\nCamera \"perspective\"\nWorldBegin\nScale 0 1 1\n", valid_xf[i]);
        bool ok = pbrt_scene_build_string(src, strlen(src), name, &opts, &scene, &err);
        EXPECT_TRUE(ok && !err.has_error);
        if (ok) pbrt_scene_destroy(&scene);
    }
    const char *valid =
        "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
        "Camera \"realistic\" \"string lensfile\" \"missing-lens.dat\"\n"
        "Camera \"spherical\" \"float shutterclose\" 0\n"
        "Rotate 32 0 0 0\n"
        "Camera \"perspective\"\n"
        "Identity\n"
        "LookAt 0 0 0 0 0 1 0 0 1\n"
        "Camera \"perspective\"\n"
        "Identity\n"
        "Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]\n"
        "Camera \"perspective\"\n"
        "Identity\n"
        "ActiveTransform EndTime Scale 1 0 1 ActiveTransform All\n"
        "Camera \"perspective\"\n"
        "Identity\n"
        "Camera \"orthographic\"\n"
        "WorldBegin\n";
    bool ok = pbrt_scene_build_string(valid, strlen(valid), name, &opts, &scene, &err);
    EXPECT_TRUE(ok && !err.has_error && scene.camera.kind == PBRT_CAM_ORTHOGRAPHIC);
    if (ok) {
        Mat4 id = mat4_identity();
        for (i32 r = 0; r < 4; ++r) for (i32 c = 0; c < 4; ++c) {
            EXPECT_TRUE(scene.render_from_world.m.m[r][c] == id.m[r][c]);
            EXPECT_TRUE(scene.camera.render_from_camera.start_xf.m.m[r][c] == id.m[r][c]);
            EXPECT_TRUE(scene.camera.render_from_camera.end_xf.m.m[r][c] == id.m[r][c]);
        }
        pbrt_scene_destroy(&scene);
    }

    const char *bad[] = { "50 5 junk 1.5 30", "50 5 1.5 30x", "50 5 nan 30", "50 5 1.5 30 0" };
    for (usize i = 0; i < sizeof(bad) / sizeof(*bad); ++i) {
        Float *values = nullptr;
        i32 count = 0;
        EXPECT_TRUE(!pbrt_realistic_parse_lens_dat((const u8 *)bad[i], strlen(bad[i]), &values, &count));
        sys_free(values);
    }
}

static void test_integrator_error_locations(void) {
    static const struct { const char *params, *msg; } cases[] = {
        {"\"sppm\" \"float radius\" -0.0", "SPPM radius must be finite and positive"},
        {"\"sppm\" \"float radius\" -1", "SPPM radius must be finite and positive"},
        {"\"mlt\" \"integer chains\" 0", "MLT chains must be positive"},
        {"\"mlt\" \"integer mutationsperpixel\" -1", "MLT mutationsperpixel must be positive"},
        {"\"mlt\" \"integer bootstrapsamples\" 0", "MLT bootstrapsamples must be positive"},
        {"\"mlt\" \"integer maxdepth\" -1", "MLT maxdepth must be nonnegative"},
    };
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quick_render = true;
    opts.spp_override = 4;
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        char src[256];
        c_snprintf(src, sizeof(src), "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
                   "  Integrator %s\nWorldBegin\n", cases[i].params);
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "budget.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(!ok && err.has_error);
        EXPECT_TRUE(err.loc.filename && c_streq(err.loc.filename, "budget.pbrt"));
        EXPECT_EQ_I64(err.loc.line, 2);
        EXPECT_EQ_I64(err.loc.column, 3);
        EXPECT_TRUE(c_strstr(err.message, cases[i].msg) != nullptr);
        pbrt_scene_destroy(&scene);
    }
}

static void test_reject_nested_object_instance(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "Camera \"perspective\"\nWorldBegin\n"
        "ObjectBegin \"inner\"\n"
        "  Shape \"sphere\" \"float radius\" 1\n"
        "ObjectEnd\n"
        "ObjectBegin \"outer\"\n"
        "  ObjectInstance \"inner\"\n"
        "ObjectEnd\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "nested.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(!ok);
    EXPECT_TRUE(err.has_error && c_strstr(err.message, "ObjectInstance") != nullptr);
    pbrt_scene_destroy(&scene);
}

static void test_worldend_include_error_loc(void) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const char *dir = "build/test_tmp/c23_scene_iss33_f64";
    const char *sub_path = "build/test_tmp/c23_scene_iss33_f64/sub_worldend.pbrt";
    const char *main_path = "build/test_tmp/c23_scene_iss33_f64/main.pbrt";
    const char *imp_path = "build/test_tmp/c23_scene_iss33_f64/imp_main.pbrt";
#else
    const char *dir = "build/test_tmp/c23_scene_iss33_f32";
    const char *sub_path = "build/test_tmp/c23_scene_iss33_f32/sub_worldend.pbrt";
    const char *main_path = "build/test_tmp/c23_scene_iss33_f32/main.pbrt";
    const char *imp_path = "build/test_tmp/c23_scene_iss33_f32/imp_main.pbrt";
#endif
    (void)sys_mkdir(dir);
    const char *sub_txt = "Identity\nWorldEnd\n";
    const char *main_txt =
        "Camera \"perspective\" \"float fov\" 45\n"
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "WorldBegin\n"
        "Include \"sub_worldend.pbrt\"\n";
    const char *imp_txt =
        "Camera \"perspective\" \"float fov\" 45\n"
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "WorldBegin\n"
        "Import \"sub_worldend.pbrt\"\n";
    EXPECT_TRUE(sys_write_entire_file(sub_path, sub_txt, strlen(sub_txt)));
    EXPECT_TRUE(sys_write_entire_file(main_path, main_txt, strlen(main_txt)));
    EXPECT_TRUE(sys_write_entire_file(imp_path, imp_txt, strlen(imp_txt)));

    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_file(main_path, &opts, &scene, &err);
    EXPECT_TRUE(!ok);
    EXPECT_TRUE(err.has_error);
    EXPECT_TRUE(c_strstr(err.message, "Unknown directive: WorldEnd") != nullptr);
    EXPECT_TRUE(err.loc.filename != nullptr && c_strstr(err.loc.filename, "sub_worldend.pbrt") != nullptr);
    EXPECT_EQ_I64(err.loc.line, 2);

    char fmtbuf[1024];
    EXPECT_TRUE(c_snprintf(fmtbuf, sizeof(fmtbuf), "%s:%u:%u: %s",
                           err.loc.filename, err.loc.line, err.loc.column, err.message) > 0);
    EXPECT_TRUE(c_strstr(fmtbuf, "sub_worldend.pbrt:2:1: Unknown directive: WorldEnd") != nullptr);
    pbrt_scene_destroy(&scene);

    /* Import must also preserve sub_worldend.pbrt after build returns */
    memset(&scene, 0, sizeof(scene));
    memset(&err, 0, sizeof(err));
    ok = pbrt_scene_build_file(imp_path, &opts, &scene, &err);
    EXPECT_TRUE(!ok);
    EXPECT_TRUE(err.has_error);
    EXPECT_TRUE(c_strstr(err.message, "Unknown directive: WorldEnd") != nullptr);
    EXPECT_TRUE(err.loc.filename != nullptr && c_strstr(err.loc.filename, "sub_worldend.pbrt") != nullptr);
    EXPECT_EQ_I64(err.loc.line, 2);
    pbrt_scene_destroy(&scene);

    // The last imported directive sees the imported transform, while
    // the following parent directive sees the original transform.
    const char *isolated = "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
                           "WorldBegin\nImport \"sub_worldend.pbrt\"\nShape \"sphere\"\n";
    const char *moved = "Translate 4 0 0\nShape \"sphere\"\n";
    EXPECT_TRUE(sys_write_entire_file(imp_path, isolated, strlen(isolated)));
    EXPECT_TRUE(sys_write_entire_file(sub_path, moved, strlen(moved)));
    ok = pbrt_scene_build_file(imp_path, &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        for (int i = 0; i <= 1; ++i) {
            Ray r = ray_make(vec3(4 * i, 0, -3), vec3(0, 0, 1), 0, -1);
            EXPECT_TRUE(pbrt_scene_intersect_p(&scene, r, 5, PBRT_F(0.5)));
        }
    }
    pbrt_scene_destroy(&scene);

    const char *recursive = "Import \"imp_main.pbrt\"\n";
    EXPECT_TRUE(sys_write_entire_file(sub_path, recursive, strlen(recursive)));
    ok = pbrt_scene_build_file(imp_path, &opts, &scene, &err);
    EXPECT_TRUE(!ok && err.has_error && c_strstr(err.message, "recursive") != nullptr);
    pbrt_scene_destroy(&scene);

    (void)sys_unlink(imp_path);
    (void)sys_unlink(sub_path);
    (void)sys_unlink(main_path);
    (void)sys_rmdir(dir);
}

/* Object motion and primitive motion must be interpolated separately.
   Halfway through [2,4], x = 2 * 1 = 2, not (0 + 6) / 2 = 3. */
static void test_nested_animated_shape(void) {
    const char *src =
        "Option \"rendercoordsys\" \"world\"\n"
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "TransformTimes 2 4\n"
        "Camera \"perspective\"\n"
        "WorldBegin\n"
        "ObjectBegin \"carrier\"\n"
        "AttributeBegin\n"
        "Translate -2 0 0\n"
        "Shape \"sphere\" \"float radius\" 0.125\n"
        "AttributeEnd\n"
        "ActiveTransform EndTime\n"
        "Translate 2 0 0\n"
        "ActiveTransform All\n"
        "Shape \"sphere\" \"float radius\" 0.125\n"
        "ObjectEnd\n"
        "AttributeBegin\n"
        "ActiveTransform EndTime\n"
        "Translate 0 2 0\n"
        "Scale 3 1 1\n"
        "ActiveTransform All\n"
        "ObjectInstance \"carrier\"\n"
        "AttributeEnd\n"
        "Translate 0 -5 0\n"
        "ObjectInstance \"carrier\"\n"
        "Identity\n"
        "ObjectBegin \"swing\"\n"
        "Translate 2 0 0\n"
        "Shape \"sphere\" \"float radius\" 0.125\n"
        "ObjectEnd\n"
        "Translate 0 8 0\n"
        "ActiveTransform StartTime\n"
        "Rotate -80 0 0 1\n"
        "ActiveTransform EndTime\n"
        "Rotate 80 0 0 1\n"
        "ActiveTransform All\n"
        "ObjectInstance \"swing\"\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    EXPECT_TRUE(pbrt_scene_build_string(src, strlen(src), "nested.pbrt", &opts, &scene, &err));
    const struct { Float x, y, time; bool hit; } probes[] = {
        { 0, 0, 0, true },
        { 2, 1, 3, true },
        { 3, 1, 3, false },
        { 0, 1, 3, false },
        { 6, 2, 5, true },
        { -4, 1, 3, true },
        { 1, -5, 3, true },
        { 0, -5, 3, false },
        // The swinging instance reaches x=2 only between its endpoints.
        { 2, 8, 2, false },
        { 2, 8, 3, true },
        { 2, 8, 4, false },
    };
    for (usize i = 0; i < sizeof(probes) / sizeof(probes[0]); ++i) {
        Ray ray = { vec3(probes[i].x, probes[i].y, -5), vec3(0, 0, 1), probes[i].time, -1 };
        SurfaceInteraction si;
        Float th = 0;
        EXPECT_TRUE(pbrt_scene_intersect(&scene, ray, 10, 0, &si, &th) == probes[i].hit);
        EXPECT_TRUE(pbrt_scene_intersect_p(&scene, ray, 10, 0) == probes[i].hit);
        EXPECT_TRUE(!pbrt_scene_intersect_p(&scene, ray, 4, 0));
    }
    pbrt_scene_destroy(&scene);
}

static void test_iss51_anim_curves_and_point_filter(void) {
    /* 1. Animated world sphere: translates from (0,0,0) at t=0 to (2,0,0) at t=1 */
    const char *anim_src =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "LookAt 0 0 -10  0 0 0  0 1 0\n"
        "Camera \"perspective\" \"float fov\" 45\n"
        "WorldBegin\n"
        "TransformTimes 0 1\n"
        "AttributeBegin\n"
        "  ActiveTransform StartTime\n"
        "  Translate 0 0 0\n"
        "  ActiveTransform EndTime\n"
        "  Translate 2 0 0\n"
        "  ActiveTransform All\n"
        "  Shape \"sphere\" \"float radius\" 0.5\n"
        "AttributeEnd\n"
        "ObjectBegin \"box\"\n"
        "  Shape \"sphere\" \"float radius\" 0.5\n"
        "ObjectEnd\n"
        "AttributeBegin\n"
        "  ActiveTransform StartTime\n"
        "  Translate 0 4 0\n"
        "  ActiveTransform EndTime\n"
        "  Translate 2 4 0\n"
        "  ActiveTransform All\n"
        "  ObjectInstance \"box\"\n"
        "AttributeEnd\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    EXPECT_TRUE(pbrt_scene_build_string(anim_src, strlen(anim_src), "anim.pbrt", &opts, &scene, &err));
    /* Ray in render space: camera at world (0,0,-10) looking +Z -> render origin (0,0,0), dir (0,0,1) */
    SurfaceInteraction si;
    Float th = PBRT_F(0.0);
    Ray r0 = { vec3(0, 0, 0), vec3(0, 0, 1), PBRT_F(0.0), -1 };
    Ray r1 = { vec3(0, 0, 0), vec3(0, 0, 1), PBRT_F(1.0), -1 };
    Ray r1_hit = { vec3(2, 0, 0), vec3(0, 0, 1), PBRT_F(1.0), -1 };
    Ray rm_hit = { vec3(1, 0, 0), vec3(0, 0, 1), PBRT_F(0.5), -1 };
    EXPECT_TRUE(pbrt_scene_intersect(&scene, r0, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    EXPECT_TRUE(!pbrt_scene_intersect(&scene, r1, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    EXPECT_TRUE(pbrt_scene_intersect(&scene, r1_hit, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    EXPECT_TRUE(pbrt_scene_intersect(&scene, rm_hit, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    /* Animated ObjectInstance at y=4 */
    Ray ri0 = { vec3(0, 4, 0), vec3(0, 0, 1), PBRT_F(0.0), -1 };
    Ray ri1_miss = { vec3(0, 4, 0), vec3(0, 0, 1), PBRT_F(1.0), -1 };
    Ray rim_hit = { vec3(1, 4, 0), vec3(0, 0, 1), PBRT_F(0.5), -1 };
    EXPECT_TRUE(pbrt_scene_intersect(&scene, ri0, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    EXPECT_TRUE(!pbrt_scene_intersect(&scene, ri1_miss, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    EXPECT_TRUE(pbrt_scene_intersect(&scene, rim_hit, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    pbrt_scene_destroy(&scene);

    /* 2. Non-uniform Scale 10 1 1 curve along Y: X half-width = 0.5*10 = 5.0 (NOT cbrt(10)*0.5 = 1.077) */
    const char *curve_src =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "LookAt 0 0 -10  0 0 0  0 1 0\n"
        "Camera \"perspective\" \"float fov\" 45\n"
        "WorldBegin\n"
        "AttributeBegin\n"
        "  Scale 10 1 1\n"
        "  Shape \"curve\" \"string type\" \"cylinder\" \"float width\" 1.0\n"
        "    \"point3 P\" [ 0 -2 0  0 -0.66 0  0 0.66 0  0 2 0 ]\n"
        "AttributeEnd\n";
    memset(&scene, 0, sizeof(scene));
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_scene_build_string(curve_src, strlen(curve_src), "curve.pbrt", &opts, &scene, &err));
    Ray rc_hit = { vec3(3, 0, 0), vec3(0, 0, 1), PBRT_F(0.0), -1 };
    Ray rc_miss = { vec3(6, 0, 0), vec3(0, 0, 1), PBRT_F(0.0), -1 };
    EXPECT_TRUE(pbrt_scene_intersect(&scene, rc_hit, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    EXPECT_TRUE(!pbrt_scene_intersect(&scene, rc_miss, PBRT_F(100.0), PBRT_F(0.0), &si, &th));
    pbrt_scene_destroy(&scene);

    /* 3. Option "bool disabletexturefiltering" true must preserve "point" filter mode */
    const char *tex_path = "build/test_tmp/pbrt_c_iss51_pt.pfm";
    f32 pfm_pix[4 * 3];
    for (i32 i = 0; i < 4; ++i) {
        pfm_pix[i * 3 + 0] = (f32)(i + 1) * 0.2f;
        pfm_pix[i * 3 + 1] = 0.0f;
        pfm_pix[i * 3 + 2] = 0.0f;
    }
    CImage pfm_img = { .width = 4, .height = 1, .n_channels = 3, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = pfm_pix };
    EXPECT_TRUE(c_pfm_write(tex_path, &pfm_img));
    const char *pt_src =
        "Option \"bool disabletexturefiltering\" true\n"
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "Camera \"perspective\"\n"
        "WorldBegin\n"
        "Texture \"pt\" \"spectrum\" \"imagemap\" \"string filename\" \"build/test_tmp/pbrt_c_iss51_pt.pfm\" \"string filter\" \"point\"\n";
    memset(&scene, 0, sizeof(scene));
    memset(&err, 0, sizeof(err));
    EXPECT_TRUE(pbrt_scene_build_string(pt_src, strlen(pt_src), "pt.pbrt", &opts, &scene, &err));
    EXPECT_TRUE(scene.textures.n_mipmaps >= 1);
    EXPECT_EQ_I64((i64)scene.textures.mipmaps[0].filter_mode, (i64)PBRT_FILTER_POINT);
    pbrt_scene_destroy(&scene);
    (void)sys_unlink(tex_path);
}

static void test_iss37_illuminance_and_area_illuminant(void) {
    const char *p_unif = "build/test_tmp/iss37_c_unif.exr";
    const char *p_zero = "build/test_tmp/iss37_c_zero.exr";
    const char *p_aces = "build/test_tmp/iss37_c_aces.exr";

    const i32 W = 64, H = 64;
    f32 *pix_unif = (f32 *)sys_alloc((usize)(W * H * 3) * sizeof(f32));
    f32 *pix_zero = (f32 *)sys_alloc_zero((usize)(16 * 16 * 3) * sizeof(f32));
    f32 *pix_aces = (f32 *)sys_alloc((usize)(4 * 4 * 3) * sizeof(f32));
    for (i32 i = 0; i < W * H * 3; ++i) pix_unif[i] = 1.0f;
    for (i32 i = 0; i < 4 * 4 * 3; ++i) pix_aces[i] = 1.0f;

    CImage im_unif = { .width = W, .height = H, .n_channels = 3, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = pix_unif };
    CImage im_zero = { .width = 16, .height = 16, .n_channels = 3, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = pix_zero };
    CImage im_aces = { .width = 4, .height = 4, .n_channels = 3, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = pix_aces };
    static const f32 aces_xy[8] = {
        0.7347f, 0.2653f, 0.0f, 1.0f, 0.0001f, -0.077f, 0.32168f, 0.33767f
    };
    EXPECT_TRUE(c_exr_write(p_unif, &im_unif, false));
    EXPECT_TRUE(c_exr_write(p_zero, &im_zero, false));
    EXPECT_TRUE(c_exr_write_chromaticities(p_aces, &im_aces, false, aces_xy));
    sys_free(pix_unif); sys_free(pix_zero); sys_free(pix_aces);

    const char *src =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "Camera \"perspective\"\n"
        "WorldBegin\n"
        "LightSource \"infinite\" \"float illuminance\" 10\n"
        "LightSource \"infinite\" \"string filename\" \"build/test_tmp/iss37_c_unif.exr\" \"float illuminance\" 10\n"
        "LightSource \"infinite\" \"string filename\" \"build/test_tmp/iss37_c_zero.exr\" \"float illuminance\" 10\n"
        "AttributeBegin\n"
        "  AreaLightSource \"diffuse\" \"string filename\" \"build/test_tmp/iss37_c_aces.exr\"\n"
        "  Shape \"trianglemesh\" \"point3 P\" [ 0 0 0  1 0 0  0 1 0 ] \"integer indices\" [ 0 1 2 ]\n"
        "AttributeEnd\n";

    PbrtSceneOptions opts = {};
    PbrtScene scene = {};
    PbrtParseError err = {};
    EXPECT_TRUE(pbrt_scene_build_string(src, strlen(src), "iss37.pbrt", &opts, &scene, &err));
    EXPECT_TRUE(scene.n_lights >= 4);
    const PbrtLight *l_area = &scene.lights[0];
    const PbrtLight *l_ref  = &scene.lights[1];
    const PbrtLight *l_img  = &scene.lights[2];
    const PbrtLight *l_zero = &scene.lights[3];
    EXPECT_EQ_I64((i64)l_area->kind, (i64)PBRT_LIGHT_DIFFUSE_AREA);
    EXPECT_EQ_I64((i64)l_ref->kind,  (i64)PBRT_LIGHT_UNIFORM_INFINITE);
    EXPECT_EQ_I64((i64)l_img->kind,  (i64)PBRT_LIGHT_IMAGE_INFINITE);
    EXPECT_EQ_I64((i64)l_zero->kind, (i64)PBRT_LIGHT_IMAGE_INFINITE);

    SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene.film, PBRT_F(0.5));
    Ray up = { vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1 };
    SampledSpectrum le_ref = pbrt_light_le(l_ref, up, &swl);
    SampledSpectrum le_img = pbrt_light_le(l_img, up, &swl);
    SampledSpectrum le_zero = pbrt_light_le(l_zero, up, &swl);
    EXPECT_TRUE(le_ref[0] > PBRT_F(0.0) && cf_isfinite(le_img[0]));
    EXPECT_TRUE(cf_fabs(le_img[0] - le_ref[0]) < le_ref[0] * PBRT_F(0.01));
    EXPECT_TRUE(cf_isfinite(le_zero[0]) && le_zero[0] == PBRT_F(0.0));

    // Textured DiffuseAreaLight must normalize using ACES2065-1 illuminant (D60), not sRGB D65.
    const RGBColorSpace *aces_cs = pbrt_colorspace_get(PBRT_CS_ACES2065_1);
    PbrtSpecParam aces_ill = pbrt_spec_param_named(aces_cs->illuminant_id);
    Float expected_scale = PBRT_F(1.0) / pbrt_spec_param_to_photometric(&aces_ill);
    EXPECT_TRUE(cf_fabs(l_area->scale - expected_scale) < expected_scale * PBRT_F(1e-4));

    pbrt_scene_destroy(&scene);
    (void)sys_unlink(p_unif);
    (void)sys_unlink(p_zero);
    (void)sys_unlink(p_aces);
}

/* ============================================================================
 * Main Entry Point (Zero-CRT c_main)
 * ============================================================================ */

static void test_unknown_color_space_preserves_selection(void) {
    static const struct { const char *directives; PbrtColorSpaceId id; } cases[] = {
        { "ColorSpace \"no-such-space\"", PBRT_CS_SRGB },
        { "ColorSpace \"rec2020\"\nColorSpace \"no-such-space\"", PBRT_CS_REC2020 },
        { "ColorSpace \"DCI-P3\"\nColorSpace \"no-such-space\"", PBRT_CS_DCI_P3 },
        { "ColorSpace \"DCIP3\"\nColorSpace \"no-such-space\"", PBRT_CS_DCI_P3 },
        { "ColorSpace \"no-such-space\"\nColorSpace \"ACES2065-1\"", PBRT_CS_ACES2065_1 },
        { "ColorSpace \"Rec2020\"\nColorSpace \"no-such-space\"\nColorSpace \"sRGB\"", PBRT_CS_SRGB },
    };
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        char src[256];
        c_snprintf(src, sizeof(src),
            "%s\nFilm \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
            "ColorSpace \"srgb\"\nWorldBegin\n", cases[i].directives);
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "colors.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok && !err.has_error);
        if (!ok) continue;
        EXPECT_EQ_I64(scene.color_space->id, cases[i].id);
        pbrt_scene_destroy(&scene);
    }

    // A malformed directive is still a syntax error.
    const char bad[] = "ColorSpace \"rec2020\"\nColorSpace unquoted\nWorldBegin\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    EXPECT_TRUE(!pbrt_scene_build_string(bad, sizeof(bad) - 1, "bad.pbrt", &opts, &scene, &err));
    EXPECT_TRUE(err.has_error && c_strstr(err.message, "expected quoted string"));
    EXPECT_EQ_I64(err.loc.line, 2);
    pbrt_scene_destroy(&scene);
}

static void test_named_coordinate_system_scopes(void) {
    // Grow the name table, replace n1, then look up a name from before the rehash.
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "AttributeEnd\n"
        "Translate 2 0 0\n"
        "CoordinateSystem \"anchor\"\n"
        "CoordinateSystem \"n1\"\n"
        "CoordinateSystem \"n2\"\n"
        "CoordinateSystem \"n3\"\n"
        "CoordinateSystem \"n4\"\n"
        "CoordinateSystem \"n5\"\n"
        "CoordinateSystem \"n6\"\n"
        "CoordinateSystem \"n7\"\n"
        "CoordinateSystem \"n8\"\n"
        "Translate 3 0 0\n"
        "CoordinateSystem \"n1\"\n"
        "TransformBegin\n"
        "  CoordSysTransform \"anchor\"\n"
        "  CoordSysTransform \"missing\"\n"
        "  Shape \"sphere\" \"float radius\" 0.5\n"
        "TransformEnd\n"
        "Shape \"sphere\" \"float radius\" 0.25\n"
        "Identity\n"
        "CoordSysTransform \"n1\"\n"
        "Translate 0 3 0\n"
        "Shape \"sphere\" \"float radius\" 0.5\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "coords.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.n_shapes, 3);
    const struct { Float x, y, t; } probes[] = { {2, 0, 4.5}, {5, 0, 4.75}, {5, 3, 4.5} };
    for (usize i = 0; i < ARRAY_LEN(probes); ++i) {
        Ray ray = ray_make(vec3(probes[i].x, probes[i].y, -5), vec3(0, 0, 1), 0, -1);
        SurfaceInteraction si;
        Float t = 0;
        EXPECT_TRUE(pbrt_scene_intersect(&scene, ray, 10, 0, &si, &t));
        EXPECT_NEAR_F64(t, probes[i].t, 1e-6);
    }
    Ray miss = ray_make(vec3(2, 3, -5), vec3(0, 0, 1), 0, -1);
    EXPECT_TRUE(!pbrt_scene_intersect_p(&scene, miss, 10, 0));
    pbrt_scene_destroy(&scene);
}

static void test_curve_batches_preserve_materials(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "MakeNamedMaterial \"a\" \"string type\" \"diffuse\"\n"
        "MakeNamedMaterial \"b\" \"string type\" \"dielectric\"\n"
        "Scale 10 1 1\n"
        "NamedMaterial \"a\"\n"
        "Shape \"curve\" \"string type\" \"cylinder\" \"float width\" 1 \"point3 P\" [0 -2 0 0 -1 0 0 1 0 0 2 0]\n"
        "NamedMaterial \"a\"\n"
        "Shape \"curve\" \"string type\" \"cylinder\" \"float width\" 1 \"point3 P\" [2 -2 0 2 -1 0 2 1 0 2 2 0]\n"
        "NamedMaterial \"b\"\n"
        "Shape \"curve\" \"string type\" \"cylinder\" \"float width\" 1 \"point3 P\" [4 -2 0 4 -1 0 4 1 0 4 2 0]\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "curves.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.n_shapes, 2);
    for (int i = 0; i < 3; ++i) {
        Ray r = ray_make(vec3(20 * i + 3, 0, -5), vec3(0, 0, 1), 0, -1);
        SurfaceInteraction si;
        Float t;
        bool hit = pbrt_scene_intersect(&scene, r, 10, 0, &si, &t);
        EXPECT_TRUE(hit);
        if (hit) {
            const PbrtMaterial *mat = pbrt_mat_store_get(&scene.materials, si.material_id);
            EXPECT_TRUE(mat && mat->kind == (i < 2 ? PBRT_MAT_DIFFUSE : PBRT_MAT_DIELECTRIC));
        }
        r.o.x += 3;
        EXPECT_TRUE(!pbrt_scene_intersect_p(&scene, r, 10, 0));
    }
    pbrt_scene_destroy(&scene);
}

static void test_shared_texture_and_measured_assets(void) {
    const char src[] =
        "Option \"disabletexturefiltering\" true\n"
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
        "WorldBegin\n"
        "Texture \"a\" \"float\" \"ptex\" \"string filename\" \"../ll/tests/data/test.ptx\"\n"
        "Texture \"b\" \"spectrum\" \"ptex\" \"string filename\" \"../ll/tests/data/test.ptx\"\n"
        "Texture \"pt\" \"spectrum\" \"imagemap\" \"string filename\" \"../ll/tests/data/tex8.png\" \"string filter\" \"point\"\n"
        "Texture \"pt2\" \"float\" \"imagemap\" \"string filename\" \"../ll/tests/data/tex8.png\" \"string filter\" \"point\"\n"
        "Material \"measured\" \"string filename\" \"../ll/tests/data/measured.bsdf\"\n"
        "Shape \"sphere\"\n"
        "Translate 3 0 0\n"
        "Material \"measured\" \"string filename\" \"../ll/tests/data/measured.bsdf\"\n"
        "Shape \"sphere\"\n";
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "assets.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.textures.n_ptexs, 1);
    EXPECT_EQ_I64(scene.textures.n_mipmaps, 1);
    if (scene.textures.n_mipmaps == 1)
        EXPECT_EQ_I64(scene.textures.mipmaps[0].filter_mode, PBRT_FILTER_POINT);
    const MeasuredBxDFData *data = nullptr;
    i32 measured = 0, owners = 0;
    for (i32 i = 0; i < scene.materials.n_materials; ++i) {
        const PbrtMaterial *mat = &scene.materials.materials[i];
        if (mat->kind != PBRT_MAT_MEASURED) continue;
        if (measured == 0) data = mat->measured.data;
        EXPECT_TRUE(data && mat->measured.data == data);
        owners += mat->measured.owns_data;
        ++measured;
    }
    EXPECT_EQ_I64(measured, 2);
    EXPECT_EQ_I64(owners, 1);
    pbrt_scene_destroy(&scene);
}

static void test_shared_nanovdb_density(void) {
    const char *name = sizeof(Float) == 4 ? "scene-grid32.nvdb" : "scene-grid64.nvdb";
    char path[128], src[640];
    test_tmp_path(path, sizeof(path), name);
    usize size = 0;
    u8 *raw = make_synth_nvdb_grid(1, 0, 1, 6, 3, &size);
    memcpy(raw + 40, "density", 8);
    bool written = sys_write_entire_file(path, raw, size);
    sys_free(raw);
    EXPECT_TRUE(written);
    if (!written) return;
    c_snprintf(src, sizeof(src),
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\n"
        "MakeNamedMedium \"a\" \"string type\" \"nanovdb\" \"string filename\" \"%s\"\n"
        "MakeNamedMedium \"b\" \"string type\" \"nanovdb\" \"string filename\" \"%s\" \"float scale\" 2\n",
        path, path);
    PbrtScene scene = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, strlen(src), "grids.pbrt", &opts, &scene, &err);
    sys_unlink(path);
    EXPECT_TRUE(ok);
    if (!ok) return;
    EXPECT_EQ_I64(scene.n_owned_nvdb_grids, 1);
    EXPECT_EQ_I64(scene.media.count, 2);
    if (scene.n_owned_nvdb_grids == 1) {
        CNanoVdbAccessor acc;
        c_nanovdb_accessor_init(&acc, scene.owned_nvdb_grids[0]);
        const Float p[] = { 1.5, 3, 4.5 }; // Index (1,2,3) in the half-scale translated map.
        EXPECT_NEAR_F64(c_nanovdb_sample_world_acc(&acc, p), 6, 0);
        EXPECT_NEAR_F64(c_nanovdb_sample_world_acc(&acc, (Float[]){1.75, 3, 4.5}), 3, 0);
    }
    const SampledWavelengths swl = pbrt_swl_sample_visible(0.5);
    for (i32 i = 0; i < scene.media.count; ++i) {
        const PbrtMedium *medium = &scene.media.items[i];
        EXPECT_TRUE(!pbrt_medium_is_emissive(medium));
        PbrtMediumProps props = pbrt_medium_sample_point(medium, vec3(1.5, 3, 4.5), &swl);
        for (int j = 0; j < 4; ++j) {
            EXPECT_NEAR_F64(props.sigma_a[j], 6 * (i + 1), 1e-6);
            EXPECT_NEAR_F64(props.sigma_s[j], 6 * (i + 1), 1e-6);
        }
    }
    pbrt_scene_destroy(&scene);
}

static void test_function_integrator_diagnostics(void) {
    const struct { const char *sampler, *function, *message; } cases[] = {
        { "halton", "invalid-function", "invalid-function: function for FunctionIntegrator unknown" },
        { "sobol", "step", "paddedsobol" }
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        char src[320];
        c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nSampler \"%s\"\n"
            "  Integrator \"function\" \"string function\" \"%s\"\nWorldBegin\n",
            cases[i].sampler, cases[i].function);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        EXPECT_TRUE(!pbrt_scene_build_string(src, strlen(src), "func.pbrt", &opts, &scene, &err));
        EXPECT_TRUE(err.has_error && c_strstr(err.message, cases[i].message));
        EXPECT_TRUE(err.loc.filename && c_streq(err.loc.filename, "func.pbrt"));
        EXPECT_EQ_I64(err.loc.line, 3);
        EXPECT_EQ_I64(err.loc.column, 3);
        pbrt_scene_destroy(&scene);
    }
}

static void test_final_integrator_name_validation(void) {
    const char *unknown[] = {"missing-integrator", "Path", ""};
    for (usize i = 0; i < ARRAY_LEN(unknown); ++i) {
        char src[256], message[96];
        c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n"
            "Integrator \"path\"\n  Integrator \"%s\"\nWorldBegin\n", unknown[i]);
        c_snprintf(message, sizeof(message), "%s: integrator type unknown.", unknown[i]);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "integrator.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(!ok && err.has_error);
        EXPECT_TRUE(c_streq(err.message, message));
        EXPECT_TRUE(c_streq(err.loc.filename, "integrator.pbrt"));
        EXPECT_TRUE(err.loc.line == 3 && err.loc.column == 3);
        pbrt_scene_destroy(&scene);
    }
}

static void test_integrator_replacement_and_wavefront(void) {
    const struct { const char *options; bool cli_wavefront; PbrtIntegratorKind kind; } cases[] = {
        {"", false, PBRT_INTEGRATOR_VOLPATH},
        {"Integrator \"obsolete\"\nIntegrator \"path\"", false, PBRT_INTEGRATOR_PATH},
        {"Integrator \"ao\"", false, PBRT_INTEGRATOR_AO},
        {"Integrator \"ambientocclusion\"", false, PBRT_INTEGRATOR_AO},
        {"Integrator \"obsolete\"\nOption \"wavefront\" true", false, PBRT_INTEGRATOR_VOLPATH},
        {"Integrator \"obsolete\"", true, PBRT_INTEGRATOR_VOLPATH},
        {"Option \"wavefront\" false\nIntegrator \"obsolete\"", true, PBRT_INTEGRATOR_VOLPATH},
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        char src[256];
        c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\n%s\nWorldBegin\n",
            cases[i].options);
        PbrtScene scene = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.use_wavefront = cases[i].cli_wavefront;
        opts.quiet = true;
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "integrator.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok && !err.has_error);
        if (ok) {
            EXPECT_TRUE(scene.integrator.kind == cases[i].kind);
            EXPECT_TRUE((scene.use_wavefront || opts.use_wavefront) == (i >= 4));
        }
        pbrt_scene_destroy(&scene);
    }
}

static void test_zsobol_integer_sample_count(void) {
    const struct { i32 requested, actual; } cases[] = {
        {0, 1}, {1, 1}, {2, 2}, {3, 2}, {15, 8}, {16, 16}, {17, 16}, {31, 16},
        {32, 32}, {33, 32}, {16777215, 8388608}, {__INT_MAX__, 1 << 30},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        PbrtSampler s;
        pbrt_sampler_init(&s, PBRT_SAMPLER_ZSOBOL, cases[i].requested, pt2i(8, 8), PBRT_RAND_FAST_OWEN, 41);
        EXPECT_TRUE(s.spp == cases[i].actual);
        EXPECT_TRUE((1 << s.zsobol_log2_spp) == cases[i].actual);
        pbrt_sampler_destroy(&s);
    }
    PbrtSampler a, b;
    pbrt_sampler_init(&a, PBRT_SAMPLER_ZSOBOL, 17, pt2i(8, 8), PBRT_RAND_FAST_OWEN, 41);
    pbrt_sampler_init(&b, PBRT_SAMPLER_ZSOBOL, 16, pt2i(8, 8), PBRT_RAND_FAST_OWEN, 41);
    for (i32 i = 0; i < 16; ++i) {
        pbrt_sampler_start_pixel(&a, pt2i(1, 0), i, 0);
        pbrt_sampler_start_pixel(&b, pt2i(1, 0), i, 0);
        Vec2f pa = pbrt_sampler_get_pixel_2d(&a), pb = pbrt_sampler_get_pixel_2d(&b);
        EXPECT_TRUE(pa.x == pb.x && pa.y == pb.y);
        EXPECT_TRUE(pbrt_sampler_get_1d(&a) == pbrt_sampler_get_1d(&b));
    }
    pbrt_sampler_destroy(&a);
    pbrt_sampler_destroy(&b);
}

static void test_sampler_quick_override_order(void) {
    const struct { const char *sampler; PbrtSamplerKind kind; i32 scene, cli, quick, both; } cases[] = {
        {"\"independent\"", PBRT_SAMPLER_INDEPENDENT, 4, 33, 4, 33},
        {"\"independent\" \"integer pixelsamples\" 17", PBRT_SAMPLER_INDEPENDENT, 17, 33, 17, 33},
        {"\"random\" \"integer pixelsamples\" 17", PBRT_SAMPLER_INDEPENDENT, 17, 33, 17, 33},
        {"\"zsobol\" \"integer pixelsamples\" 17", PBRT_SAMPLER_ZSOBOL, 16, 32, 1, 1},
        {"\"halton\" \"integer pixelsamples\" 17", PBRT_SAMPLER_HALTON, 17, 33, 1, 1},
        {"\"sobol\" \"integer pixelsamples\" 17", PBRT_SAMPLER_SOBOL, 17, 33, 1, 1},
        {"\"paddedsobol\" \"integer pixelsamples\" 17", PBRT_SAMPLER_PADDED_SOBOL, 17, 33, 1, 1},
        {"\"pmj02bn\" \"integer pixelsamples\" 17", PBRT_SAMPLER_PMJ02BN, 17, 33, 1, 1},
        {"\"stratified\" \"integer xsamples\" 3 \"integer ysamples\" 5", PBRT_SAMPLER_STRATIFIED, 15, 33, 1, 1},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char src[256];
        c_snprintf(src, sizeof(src),
            "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nSampler %s\nWorldBegin\n",
            cases[i].sampler);
        const i32 counts[] = {cases[i].scene, cases[i].cli, cases[i].quick, cases[i].both};
        for (i32 j = 0; j < 4; ++j) {
            PbrtSceneOptions opts = pbrt_scene_options_default();
            opts.quiet = true;
            opts.quick_render = j >= 2;
            opts.spp_override = (j & 1) ? 33 : 0;
            PbrtScene scene = {};
            PbrtParseError err = {};
            bool ok = pbrt_scene_build_string(src, strlen(src), "spp.pbrt", &opts, &scene, &err);
            EXPECT_TRUE(ok && !err.has_error);
            if (ok) {
                EXPECT_TRUE(scene.sampler.kind == cases[i].kind);
                EXPECT_TRUE(scene.sampler.spp == counts[j]);
                EXPECT_TRUE(pbrt_scene_render_spp(&scene, &opts) == counts[j]);
                EXPECT_TRUE(scene.film.full_resolution.x == (opts.quick_render ? 2 : 8));
                opts.spp_override = 33;
                EXPECT_TRUE(pbrt_scene_render_spp(&scene, &opts) == counts[j | 1]);
            }
            pbrt_scene_destroy(&scene);
        }
    }
}

static void test_mlt_quick_mutation_count(void) {
    const char src[] =
        "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n"
        "Sampler \"zsobol\" \"integer pixelsamples\" 17\n"
        "Integrator \"mlt\" \"integer mutationsperpixel\" 81 \"integer bootstrapsamples\" 320\n"
        "WorldBegin\n";
    const struct { i32 override; bool quick; i32 mutations; } cases[] = {
        {0, false, 81}, {17, false, 17}, {0, true, 5}, {33, true, 2}, {3, true, 1},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        PbrtSceneOptions opts = pbrt_scene_options_default();
        opts.quiet = true;
        opts.quick_render = cases[i].quick;
        opts.spp_override = cases[i].override;
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "mlt.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok && !err.has_error);
        if (ok) {
            EXPECT_TRUE(scene.integrator.mutations_per_pixel == cases[i].mutations);
            EXPECT_TRUE(pbrt_scene_mlt_mutations(&scene, &opts) == cases[i].mutations);
            EXPECT_TRUE(scene.integrator.bootstrap_samples == (opts.quick_render ? 20 : 320));
        }
        pbrt_scene_destroy(&scene);
    }
}

static void test_portal_default_illuminant(void) {
    static const char src[] =
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
        "WorldBegin\n"
        "ColorSpace \"srgb\"\n"
        "LightSource \"infinite\" \"point3 portal\" [-1 -1 2 1 -1 2 1 1 2 -1 1 2]\n"
        "LightSource \"infinite\" \"point3 portal\" [-1 -1 2 1 -1 2 1 1 2 -1 1 2] \"spectrum L\" \"stdillum-D65\"\n"
        "ColorSpace \"aces2065-1\"\n"
        "LightSource \"infinite\" \"point3 portal\" [-1 -1 2 1 -1 2 1 1 2 -1 1 2]\n"
        "LightSource \"infinite\" \"point3 portal\" [-1 -1 2 1 -1 2 1 1 2 -1 1 2] \"spectrum L\" \"illum-acesD60\"\n";

    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "portal.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok && !err.has_error && scene.n_lights == 4 && scene.n_infinite_lights == 4);
    if (ok && scene.n_lights == 4) {
        const SampledWavelengths swl = { .lambda = {450, 520, 610, 700}, .pdf = {1, 1, 1, 1} };
        const Ray ray = { vec3(0, 0, 4), vec3(0, 0, -1), 0, -1 };
        for (int i = 0; i < 4; i += 2) {
            const PbrtLight *l = &scene.lights[i], *ref = &scene.lights[i + 1];
            bool valid = true;
            for (int j = i; j <= i + 1; ++j) {
                const PbrtLight *p = &scene.lights[j];
                valid &= p->kind == PBRT_LIGHT_PORTAL_IMAGE_INFINITE && p->image.width == 1 &&
                         p->image.height == 1 && p->image.n_channels == 3 && p->image.pixels_f32;
            }
            EXPECT_TRUE(valid);
            if (!valid) continue;
            EXPECT_TRUE(l->scale > 0 && l->scale == ref->scale);
            const f32 *rgb = l->image.pixels_f32;
            for (int ch = 0; ch < 3; ++ch) EXPECT_TRUE(rgb[ch] == ref->image.pixels_f32[ch]);
            if (i == 0) {
                for (int ch = 0; ch < 3; ++ch) EXPECT_NEAR_F32(rgb[ch], 1, 1e-5f);
            } else {
                EXPECT_TRUE(rgb[0] > 1 && rgb[2] < 1);
            }
            SampledSpectrum le = pbrt_light_le(l, ray, &swl);
            SampledSpectrum expected = pbrt_light_le(ref, ray, &swl);
            for (int ch = 0; ch < 4; ++ch) EXPECT_TRUE(le[ch] > 0 && le[ch] == expected[ch]);
        }
    }
    pbrt_scene_destroy(&scene);
}

static void test_curve_prototype_and_translated_instances(void) {
    static const char src[] =
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
        "WorldBegin\n"
        "Shape \"curve\" \"string type\" \"cylinder\" \"integer splitdepth\" 0 \"float width\" 0.25 \"point3 P\" [-0.75 0 2 -0.25 0 2 0.25 0 2 0.75 0 2]\n"
        "ObjectBegin \"strand\"\n"
        "Shape \"curve\" \"string type\" \"cylinder\" \"integer splitdepth\" 0 \"float width\" 0.25 \"point3 P\" [-0.75 0 2 -0.25 0 2 0.25 0 2 0.75 0 2]\n"
        "ObjectEnd\n"
        "AttributeBegin\n"
        "Translate 4 0 3\n"
        "ObjectInstance \"strand\"\n"
        "AttributeEnd\n"
        "Translate -4 0 1\n"
        "ObjectInstance \"strand\"\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "strand.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok && !err.has_error);
    if (!ok) return;
    EXPECT_TRUE(scene.n_blas == 1 && scene.n_instances == 2);
    const Vec3f centers[] = {{0, 0, 2}, {4, 0, 5}, {-4, 0, 3}};
    for (usize i = 0; i < ARRAY_LEN(centers); ++i) {
        Vec3f p = centers[i];
        Ray ray = ray_make(vec3(p.x, 0, 0), vec3(0, 0, 1), 0, -1);
        SurfaceInteraction si;
        Float t;
        EXPECT_TRUE(!pbrt_scene_intersect_p(&scene, ray, p.z - PBRT_F(0.25), 0));
        bool hit = pbrt_scene_intersect(&scene, ray, p.z + PBRT_F(0.25), 0, &si, &t);
        EXPECT_TRUE(hit);
        if (hit) {
            EXPECT_TRUE(t == p.z && si.p.x == p.x && si.p.y == p.y && si.p.z == p.z);
            EXPECT_TRUE(si.uv.x == PBRT_F(0.5) && si.uv.y == PBRT_F(0.5));
        }
        ray.o.y = PBRT_F(0.25);
        EXPECT_TRUE(!pbrt_scene_intersect_p(&scene, ray, 10, 0));
    }
    pbrt_scene_destroy(&scene);
}

static void test_infinite_emission_parameters(void) {
    static const char src[] =
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n"
        "WorldBegin\n"
        "LightSource \"infinite\"\n"
        "LightSource \"infinite\" \"spectrum L\" \"stdillum-D65\"\n"
        "LightSource \"infinite\" \"blackbody L\" 6500\n"
        "LightSource \"infinite\" \"blackbody L\" [6500 2]\n"
        "LightSource \"infinite\" \"blackbody L\" [6500 2] \"float scale\" 0.5\n"
        "LightSource \"infinite\" \"spectrum L\" [440 0 450 1 460 1 470 0]\n"
        "LightSource \"infinite\" \"rgb L\" [0.25 0.5 1]\n";
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    PbrtScene scene = {};
    PbrtParseError err = {};
    bool ok = pbrt_scene_build_string(src, sizeof(src) - 1, "emission.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok && !err.has_error && scene.n_lights == 7 && scene.n_infinite_lights == 7);
    if (ok && scene.n_lights == 7) {
        const SampledWavelengths swl = { .lambda = {440, 445, 455, 470}, .pdf = {1, 1, 1, 1} };
        const Ray ray = { vec3(0, 0, 0), vec3(0, 0, 1), 0, -1 };
        SampledSpectrum le[7];
        for (int i = 0; i < 7; ++i) {
            EXPECT_TRUE(scene.lights[i].kind == PBRT_LIGHT_UNIFORM_INFINITE && scene.lights[i].scale > 0);
            le[i] = pbrt_light_le(&scene.lights[i], ray, &swl);
        }
        const RGBColorSpace *cs = pbrt_colorspace_get(PBRT_CS_SRGB);
        const SampledSpectrum day = pbrt_illuminant_sample(cs, &swl) * spec_splat(scene.lights[0].scale);
        const SampledSpectrum bb = pbrt_blackbody_sample(6500, true, &swl) * spec_splat(scene.lights[2].scale);
        const SampledSpectrum rgb = pbrt_rgb_illuminant_sample(cs, vec3(0.25, 0.5, 1), &swl) *
                                    spec_splat(scene.lights[0].scale);
        for (int ch = 0; ch < 4; ++ch) {
            EXPECT_TRUE(le[0][ch] == le[1][ch] && le[0][ch] == day[ch]);
            EXPECT_TRUE(le[2][ch] == bb[ch] && le[3][ch] == 2 * le[2][ch] && le[4][ch] == le[2][ch]);
            EXPECT_TRUE(le[6][ch] == rgb[ch]);
        }
        EXPECT_TRUE(le[5][0] == 0 && le[5][3] == 0 && le[5][2] > 0 && 2 * le[5][1] == le[5][2]);
    }
    pbrt_scene_destroy(&scene);
}

static void test_film_white_balance_and_shutter_exposure(void) {
    static const struct {
        const char *mapping;
        const char *scale;
        PbrtSphericalMapping expected;
        Float gain;
    } cases[] = {
        { "", "", PBRT_SPHERICAL_EQUAL_AREA, 2 },
        { " \"string mapping\" \"equalarea\"", " \"float scale\" 0.5", PBRT_SPHERICAL_EQUAL_AREA, 1 },
        { " \"string mapping\" \"equirectangular\"", " \"float scale\" 2", PBRT_SPHERICAL_EQUIRECTANGULAR, 4 },
    };
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    PixelSensor reference;
    EXPECT_TRUE(pbrt_pixel_sensor_init(&reference, "cie1931", srgb, 0, 1));
    Vec3f src_white = pbrt_xy_to_xyz(pbrt_xyz_to_xy(pbrt_daylight_xyz(5000)), 1);
    Vec3f dst_white = pbrt_xy_to_xyz(srgb->w, 1);
    PbrtSceneOptions opts = pbrt_scene_options_default();
    opts.quiet = true;
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        char src[512];
        c_snprintf(src, sizeof(src),
                   "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 4 "
                   "\"float iso\" 400 \"float whitebalance\" 5000%s\n"
                   "Camera \"spherical\" \"float shutteropen\" 0.25 \"float shutterclose\" 0.75%s\n"
                   "WorldBegin\n", cases[i].scale, cases[i].mapping);
        PbrtScene scene = {};
        PbrtParseError err = {};
        bool ok = pbrt_scene_build_string(src, strlen(src), "exposure.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok && !err.has_error);
        if (ok) {
            EXPECT_TRUE(scene.camera.kind == PBRT_CAM_SPHERICAL);
            EXPECT_TRUE(scene.camera.spherical_mapping == cases[i].expected);
            const PixelSensor *sensor = &scene.film.sensor;
            Vec3f corrected = mat3_mul_vec(sensor->xyz_from_sensor_rgb, src_white);
            EXPECT_TRUE(v3_len(v3_sub(corrected, dst_white)) < PBRT_F(2e-6));
            const Float samples[] = { .125f, .25f, .375f, .75f };
            for (i32 j = 0; j < 4; ++j) {
                SampledWavelengths swl = pbrt_swl_sample_visible(samples[j]);
                SampledSpectrum L = pbrt_illuminant_sample(srgb, &swl);
                Vec3f normal = pbrt_pixel_sensor_to_sensor_rgb(&reference, L, &swl);
                Vec3f measured = pbrt_pixel_sensor_to_sensor_rgb(sensor, L, &swl);
                EXPECT_TRUE(normal.x > 0 && normal.y > 0 && normal.z > 0);
                EXPECT_TRUE(v3_len_sq(v3_sub(measured, v3_scale(normal, cases[i].gain))) == 0);
            }
        }
        pbrt_scene_destroy(&scene);
    }
}

static void test_padded_sobol_scene_samples(void) {
    // CPU v4, pixel (4, 9), sample 7, dimensions 3, 4-5 and 6. The
    // scrambled uint32 values are exactly representable before rounding.
    const struct { const char *mode; Float sample[4]; } cases[] = {
        {"none", {0x1.8p-3, 0x1p-4, 0x1.ep-1, 0x1.ep-1}},
        {"permutedigits", {PBRT_F(0x1.e7ddc714p-2), PBRT_F(0x1.7b319c58p-1),
                           PBRT_F(0x1.c8bd3062p-1), PBRT_F(0x1.ec121392p-1)}},
        {"fastowen", {PBRT_F(0x1.0e6918f6p-1), PBRT_F(0x1.85726a38p-3),
                      PBRT_F(0x1.753d85d8p-2), PBRT_F(0x1.91a695a8p-2)}},
        {"owen", {PBRT_F(0x1.4b60127ep-1), PBRT_F(0x1.77bbcd5p-2),
                  PBRT_F(0x1.14df2cdp-2), PBRT_F(0x1.80cc764p-6)}},
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        char src[256];
        c_snprintf(src, sizeof(src),
                   "Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\n"
                   "Sampler \"paddedsobol\" \"integer pixelsamples\" 16 \"integer seed\" 71 "
                   "\"string randomization\" \"%s\"\nWorldBegin\n", cases[i].mode);
        PbrtScene scene = {};
        PbrtParseError err = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        bool ok = pbrt_scene_build_string(src, strlen(src), "sobol.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        u32 strata = 0, cells = 0;
        for (i32 k = 0; k < 16; ++k) {
            pbrt_sampler_start_pixel(&scene.sampler, pt2i(4, 9), k, 3);
            Float a = pbrt_sampler_get_1d(&scene.sampler);
            Vec2f b = pbrt_sampler_get_2d(&scene.sampler);
            Float c = pbrt_sampler_get_1d(&scene.sampler);
            if (k == 7) {
                const Float *v = cases[i].sample;
                EXPECT_TRUE(a == v[0] && b.x == v[1] && b.y == v[2] && c == v[3]);
            }
            bool inside = a >= 0 && a < 1 && b.x >= 0 && b.x < 1 && b.y >= 0 && b.y < 1;
            EXPECT_TRUE(inside);
            if (!inside) continue;
            strata |= 1u << (u32)(16 * a);
            cells |= 1u << (4 * (u32)(4 * b.y) + (u32)(4 * b.x));
        }
        EXPECT_TRUE(strata == 0xffff && cells == 0xffff);
        pbrt_scene_destroy(&scene);
    }
}

static void test_textured_mix_surface_response(void) {
    const char *src =
        "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\n"
        "Texture \"ramp\" \"float\" \"bilerp\" \"float v00\" -1 \"float v01\" -1 \"float v10\" 2 \"float v11\" 2\n"
        "MakeNamedMaterial \"dark\" \"string type\" \"diffuse\" \"spectrum reflectance\" [360 .25 830 .25]\n"
        "MakeNamedMaterial \"light\" \"string type\" \"diffuse\" \"spectrum reflectance\" [360 .75 830 .75]\n"
        "Material \"mix\" \"string materials\" [\"dark\" \"light\"] \"texture amount\" \"ramp\"\n"
        "Shape \"trianglemesh\" \"point3 P\" [0 0 0  1 0 0  0 1 0] \"integer indices\" [0 1 2] "
        "\"point2 uv\" [0 0  1 0  0 1]\n";
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    bool ok = pbrt_scene_build_string(src, strlen(src), "ramp.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (!ok) return;
    // Amount is 3u - 1. At u = 1/2 an exact tie selects the second material.
    const struct { Float x, draw, rho; } cases[] = {
        {.25, 0, .25}, {.5, .5, .75}, {.5, pbrt_next_float_up(.5), .25}, {.75, 1, .75}
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        Ray ray = ray_make(vec3(cases[i].x, .125, 1), vec3(0, 0, -1), 0, -1);
        SurfaceInteraction si = {};
        bool hit = pbrt_scene_intersect(&scene, ray, 2, 0, &si, nullptr);
        EXPECT_TRUE(hit && si.uv.x == cases[i].x);
        if (!hit) continue;
        SampledWavelengths swl = pbrt_swl_sample_visible(.375);
        PbrtBSDF bsdf;
        if (cases[i].x != .5) {
            SampledSpectrum aov = pbrt_material_eval_albedo(&scene.materials, &scene.textures,
                                                           si.material_id, &si, &swl);
            for (int j = 0; j < 4; ++j) EXPECT_NEAR_F64(aov[j], cases[i].rho, pbrt_gamma(32));
        }
        bool valid = pbrt_scene_eval_bsdf(&scene, &si, &swl, true, cases[i].draw, &bsdf, nullptr, nullptr);
        EXPECT_TRUE(valid);
        if (!valid) continue;
        SampledSpectrum f = pbrt_bsdf_f(&bsdf, si.wo, si.n, PBRT_TRANSPORT_RADIANCE);
        for (int j = 0; j < 4; ++j) EXPECT_NEAR_F64(PBRT_PI * f[j], cases[i].rho, pbrt_gamma(8));
    }
    pbrt_scene_destroy(&scene);
}

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    const char *filter = (argc > 1 && argv[1] && argv[1][0]) ? argv[1] : nullptr;

    c_printf("=== P4-B C23 Scene Builder, Asset Loader & Real-Scene Test Suite ===\n");

    if (!filter || c_streq(filter, "synth")) {
        TEST_RUN(textured_mix_surface_response);
        TEST_RUN(padded_sobol_scene_samples);
        TEST_RUN(film_white_balance_and_shutter_exposure);
        TEST_RUN(infinite_emission_parameters);
        TEST_RUN(curve_prototype_and_translated_instances);
        TEST_RUN(portal_default_illuminant);
        TEST_RUN(zsobol_integer_sample_count);
        TEST_RUN(sampler_quick_override_order);
        TEST_RUN(mlt_quick_mutation_count);
        TEST_RUN(final_integrator_name_validation);
        TEST_RUN(integrator_replacement_and_wavefront);
        TEST_RUN(unknown_color_space_preserves_selection);
        TEST_RUN(named_coordinate_system_scopes);
        TEST_RUN(curve_batches_preserve_materials);
        TEST_RUN(shared_texture_and_measured_assets);
        TEST_RUN(shared_nanovdb_density);
        TEST_RUN(function_integrator_diagnostics);
        TEST_RUN(synthetic_cornell_and_queries);
        TEST_RUN(inline_mesh_vertex_indices);
        TEST_RUN(triangle_area_alpha_masks);
        TEST_RUN(area_light_zero_alpha);
        TEST_RUN(bilinear_emission_distribution);
        TEST_RUN(bilinear_emission_errors);
        TEST_RUN(oblique_disk_and_spot);
        TEST_RUN(connection_transmittance);
        TEST_RUN(camera_matrix_order);
        TEST_RUN(concat_transform_rounding);
        TEST_RUN(compact_triangle_positions);
        TEST_RUN(required_ply);
        TEST_RUN(ply_supported_faces);
        TEST_RUN(ply_extreme_edges);
        TEST_RUN(prototype_bvh_order);
        TEST_RUN(hlbvh_morton_order);
        TEST_RUN(accelerator_choice);
        TEST_RUN(inline_normal_weights);
        TEST_RUN(transformed_patterns);
        TEST_RUN(ptex_texture_scene);
        TEST_RUN(spectrum_table_lifetime);
        TEST_RUN(realistic_camera_file_loc_lifetime);
        TEST_RUN(reject_nested_object_instance);
        TEST_RUN(mix_name_keys);
        TEST_RUN(crop_precision_and_bounds);
        TEST_RUN(mipmap_cache_precision);
        TEST_RUN(medium_cloud_options);
        TEST_RUN(medium_cloud);
        TEST_RUN(medium_emission);
        TEST_RUN(scene_seed_precedence);
        TEST_RUN(mlt_float_defaults);
        TEST_RUN(camera_render_frame);
        TEST_RUN(final_camera_validation);
        TEST_RUN(integrator_error_locations);
        TEST_RUN(worldend_include_error_loc);
        TEST_RUN(nested_animated_shape);
        TEST_RUN(iss51_anim_curves_and_point_filter);
        TEST_RUN(iss37_illuminance_and_area_illuminant);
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
