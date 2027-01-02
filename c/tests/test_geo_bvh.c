/*
 * tests/test_geo_bvh.c — Zero-CRT C23 unit, parity & speed tests for geo/shapes & geo/bvh.
 */
#include "codec/codec.h"
#include "core/bssrdf.h"
#include "core/sampling.h"
#include "core/transform.h"
#include "core/vecmath.h"
#include "geo/bvh.h"
#include "geo/primitive_order.h"
#include "geo/shapes.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/test_harness.h"
#include "sys/thread.h"
#include "sys/syscall.h"
#include "sys/types.h"

/* ============================================================================
 * 0. Compile-Time Layout & Alignment Invariants
 * ============================================================================ */

#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(PbrtCWBVH8Node) == 128, "PbrtCWBVH8Node must be 128 bytes");
static_assert(alignof(PbrtCWBVH8Node) == 64, "PbrtCWBVH8Node must be 64-byte aligned");
static_assert(sizeof(PbrtTri8) == 288, "PbrtTri8 must be 288 bytes");
static_assert(sizeof(PbrtHotCurve) == 64, "PbrtHotCurve must be 64 bytes");
static_assert(sizeof(PbrtHotBLP) == 64, "PbrtHotBLP must be 64 bytes");
#else
static_assert(sizeof(Float) == 8, "Float must be 8 bytes in FP64 mode");
static_assert(sizeof(Vec3f) == 24, "Vec3f must be 24 bytes in FP64 mode");
static_assert(sizeof(SampledSpectrum) == 32, "SampledSpectrum must be 32 bytes in FP64 mode");
static_assert(alignof(PbrtCWBVH8Node) == 64, "PbrtCWBVH8Node must be 64-byte aligned");
#endif

/* Isolate fatal paths before worker creation. Raw Linux syscalls. */
static void test_bvh_allocation_guards(void) {
    /* Seven pending children per level force both traversal stacks past
     * 4096 entries. Even the smaller stack then needs a fresh mapping,
     * independent of the allocator's 32 KiB cache and earlier tests. */
    constexpr i32 depth = 600;
    static PbrtCWBVH8Node nodes[depth + 1];
    for (i32 i = 0; i < depth; ++i) {
        nodes[i].valid_mask = nodes[i].imask = 0xff;
#ifdef PBRT_FLOAT_AS_DOUBLE
        for (i32 j = 0; j < 8; ++j) {
            nodes[i].bmax_x[j] = nodes[i].bmax_y[j] = nodes[i].bmax_z[j] = 2.0;
            nodes[i].leaf_kind[j] = PBRT_LEAF_INTERIOR;
            nodes[i].leaf_idx[j] = j ? depth : i + 1;
        }
#else
        nodes[i].e[0] = nodes[i].e[1] = nodes[i].e[2] = 127;
        for (i32 j = 0; j < 8; ++j) {
            nodes[i].qmax_x[j] = nodes[i].qmax_y[j] = nodes[i].qmax_z[j] = 2;
            nodes[i].leaf_kind[j] = PBRT_LEAF_INTERIOR;
            nodes[i].leaf_idx[j] = j ? depth : i + 1;
        }
#endif
    }
    PbrtBVH deep = { .nodes = nodes, .n_nodes = depth + 1 };
    Ray ray = ray_make(vec3(-1, -1, -1), vec3(1, 1, 1), 0, -1);
#if defined(__linux__)
    enum { RLIMIT_AS = 9 };
#if defined(__x86_64__)
    enum { FORK = 57, WAIT4 = 61, SETRLIMIT = 160 };
#elif defined(__aarch64__)
    enum { WAIT4 = 260, PRLIMIT64 = 261, SIGCHLD = 17 };
#endif
    for (i32 kind = 0; kind < 6; ++kind) {
#if defined(__x86_64__)
        i64 pid = sys_call0(FORK);
#elif defined(__aarch64__)
        i64 pid = sys_call5(SYS_CLONE, SIGCHLD, 0, 0, 0, 0);
#endif
        if (pid == 0) {
            PbrtBVHBuilder b;
            pbrt_bvh_builder_init(&b);
            PbrtTriangleMesh mesh = { .n_tris = 1 };
            if (kind == 0) {
                b.n_prims = UINT32_MAX;
                pbrt_bvh_builder_add_trimesh(&b, &mesh, 0, -1, -1, -1, -1);
            } else if (kind == 1) {
                b.n_curves = (1u << 26) - 127;
                PbrtCurve curve = { .split_depth = 7 };
                pbrt_bvh_builder_add_curves(&b, &curve, 1, 0, -1, -1, -1, -1);
            } else {
                pbrt_bvh_builder_add_trimesh(&b, &mesh, 0, -1, -1, -1, -1);
                u64 limits[2] = {0, 0};
#if defined(__x86_64__)
                if (sys_call2(SETRLIMIT, RLIMIT_AS, (i64)(uintptr_t)limits)) sys_exit_group(2);
#elif defined(__aarch64__)
                if (sys_call4(PRLIMIT64, 0, RLIMIT_AS, (i64)(uintptr_t)limits, 0)) sys_exit_group(2);
#endif
                if (kind == 2) {
                    mesh.n_tris = 1000000;
                    pbrt_bvh_builder_add_trimesh(&b, &mesh, 0, -1, -1, -1, -1);
                } else if (kind == 3) {
                    b.n_prims = 1000000;
                    PbrtBVH bvh;
                    pbrt_bvh_build(&b, &bvh);
                } else if (kind == 4) {
                    pbrt_bvh_intersect(&deep, ray, 10, nullptr, nullptr, 0, nullptr, nullptr);
                } else {
                    pbrt_bvh_intersect_p(&deep, ray, 10, nullptr, nullptr, 0);
                }
            }
            sys_exit_group(0);
        }
        EXPECT_TRUE(pid > 0);
        if (pid <= 0) return;
        i32 status = 0;
        EXPECT_EQ_I64(sys_call4(WAIT4, pid, (i64)(uintptr_t)&status, 0, 0), pid);
        EXPECT_EQ_I64(status, 1 << 8);
    }
#endif // __linux__
    EXPECT_TRUE(!pbrt_bvh_intersect(&deep, ray, 10, nullptr, nullptr, 0, nullptr, nullptr));
    EXPECT_TRUE(!pbrt_bvh_intersect_p(&deep, ray, 10, nullptr, nullptr, 0));
}

static void test_static_layouts(void) {
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ_I64(sizeof(PbrtCWBVH8Node), 128);
    EXPECT_EQ_I64(alignof(PbrtCWBVH8Node), 64);
    EXPECT_EQ_I64(sizeof(PbrtTri8), 288);
    EXPECT_EQ_I64(sizeof(PbrtHotCurve), 64);
    EXPECT_EQ_I64(sizeof(PbrtHotBLP), 64);
#else
    EXPECT_EQ_I64(sizeof(Float), 8);
    EXPECT_EQ_I64(sizeof(Vec3f), 24);
    EXPECT_EQ_I64(alignof(PbrtCWBVH8Node), 64);
    EXPECT_TRUE(PBRT_MACHINE_EPS == DBL_EPSILON * 0.5);
    EXPECT_TRUE(PBRT_ONE_MINUS_EPS == 0x1.fffffffffffffp-1);
    EXPECT_TRUE(pbrt_next_float_up(1.0) - 1.0 == DBL_EPSILON);
    EXPECT_TRUE(pbrt_next_float_down(1.0) < 1.0);
    EXPECT_TRUE(1.0 - pbrt_next_float_down(1.0) == DBL_EPSILON * 0.5);
#endif
}

/* ============================================================================
 * Helper: Build Unit Cube / Tetrahedron / Grid Triangle Meshes
 * ============================================================================ */

static void make_grid_trimesh(i32 nx, i32 ny, Float x0, Float y0, Float x1, Float y1, Float z,
                              PbrtTriangleMesh *out) {
    memset(out, 0, sizeof(*out));
    i32 nv = (nx + 1) * (ny + 1);
    i32 nt = nx * ny * 2;
    out->n_verts      = nv;
    out->n_tris       = nt;
    out->p            = (Vec3f *)sys_alloc((usize)nv * sizeof(Vec3f));
    out->n            = (Vec3f *)sys_alloc((usize)nv * sizeof(Vec3f));
    out->uv           = (Vec2f *)sys_alloc((usize)nv * sizeof(Vec2f));
    out->indices      = (i32 *)sys_alloc((usize)(3 * nt) * sizeof(i32));
    out->face_indices = (i32 *)sys_alloc((usize)nt * sizeof(i32));

    for (i32 iy = 0; iy <= ny; ++iy) {
        Float v = (Float)iy / (Float)ny;
        for (i32 ix = 0; ix <= nx; ++ix) {
            Float u = (Float)ix / (Float)nx;
            i32 idx = iy * (nx + 1) + ix;
            out->p[idx]  = vec3(cf_lerp(u, x0, x1), cf_lerp(v, y0, y1), z);
            out->n[idx]  = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
            out->uv[idx] = vec2(u, v);
        }
    }
    i32 t = 0;
    for (i32 iy = 0; iy < ny; ++iy) {
        for (i32 ix = 0; ix < nx; ++ix) {
            i32 v00 = iy * (nx + 1) + ix;
            i32 v10 = v00 + 1;
            i32 v01 = v00 + (nx + 1);
            i32 v11 = v01 + 1;
            out->indices[3 * t + 0] = v00;
            out->indices[3 * t + 1] = v10;
            out->indices[3 * t + 2] = v11;
            out->face_indices[t]    = t;
            ++t;
            out->indices[3 * t + 0] = v00;
            out->indices[3 * t + 1] = v11;
            out->indices[3 * t + 2] = v01;
            out->face_indices[t]    = t;
            ++t;
        }
    }
}

static void make_box_trimesh(Vec3f bmin, Vec3f bmax, PbrtTriangleMesh *out) {
    memset(out, 0, sizeof(*out));
    Vec3f verts[8] = {
        { bmin.x, bmin.y, bmin.z },
        { bmax.x, bmin.y, bmin.z },
        { bmax.x, bmax.y, bmin.z },
        { bmin.x, bmax.y, bmin.z },
        { bmin.x, bmin.y, bmax.z },
        { bmax.x, bmin.y, bmax.z },
        { bmax.x, bmax.y, bmax.z },
        { bmin.x, bmax.y, bmax.z },
    };
    /* Outward CCW faces */
    i32 tris[36] = {
        /* -z */ 0, 2, 1,  0, 3, 2,
        /* +z */ 4, 5, 6,  4, 6, 7,
        /* -y */ 0, 1, 5,  0, 5, 4,
        /* +y */ 3, 7, 6,  3, 6, 2,
        /* -x */ 0, 4, 7,  0, 7, 3,
        /* +x */ 1, 2, 6,  1, 6, 5,
    };
    out->n_verts = 8;
    out->n_tris  = 12;
    out->p       = (Vec3f *)sys_alloc(sizeof(verts));
    out->indices = (i32 *)sys_alloc(sizeof(tris));
    memcpy(out->p, verts, sizeof(verts));
    memcpy(out->indices, tris, sizeof(tris));
}

static void make_octa_sphere_trimesh(Vec3f center, Float radius, i32 levels,
                                     PbrtTriangleMesh *out) {
    /* Closed outward-oriented octahedron, Loop-subdivided and projected onto sphere */
    Vec3f base_p[6] = {
        {  1,  0,  0 }, { -1,  0,  0 },
        {  0,  1,  0 }, {  0, -1,  0 },
        {  0,  0,  1 }, {  0,  0, -1 },
    };
    i32 base_idx[24] = {
        0, 2, 4,   2, 1, 4,   1, 3, 4,   3, 0, 4,
        2, 0, 5,   1, 2, 5,   3, 1, 5,   0, 3, 5,
    };
    Transform id = xf_identity();
    bool ok = pbrt_loop_subdiv(&id, false, levels, base_idx, 24, base_p, 6, out);
    EXPECT_TRUE(ok);
    if (!ok) return;
    for (i32 i = 0; i < out->n_verts; ++i) {
        Vec3f dir = v3_norm(out->p[i]);
        out->p[i] = v3_add(center, v3_scale(dir, radius));
        if (out->n) out->n[i] = dir;
    }
}

/* ============================================================================
 * 1. Watertight Shared-Edge Triangle Test + Spherical Triangle Sampling
 * ============================================================================ */

static void check_triangle_tangents(Float width, Float z, Float expected) {
    Vec3f p[] = {{0, 0, 0}, {width, 0, z}, {0, 1, 0}};
    Vec3f n[] = {{0, 0, 1}, {0, 0, 1}, {0, 0, 1}};
    i32 indices[] = {0, 1, 2};
    PbrtTriangleMesh mesh = {.p = p, .n = n, .indices = indices, .n_verts = 3, .n_tris = 1};
    PbrtTriHit hit = {PBRT_F(0.5), PBRT_F(0.25), PBRT_F(0.25), 1};
    SurfaceInteraction si;
    pbrt_triangle_interaction_from_hit(&mesh, 0, hit, 0, vec3(0, 0, 1), &si);
    EXPECT_TRUE(si.dpdu.x == width && si.dpdu.z == z);
    EXPECT_TRUE(si.shading.dpdu.x == expected && si.shading.dpdv.y == expected);
}

static void test_triangle_shading_tangents(void) {
    /* v4 Triangle::InteractionFromIntersection. A tiny Z component must
     * not change the length of the two shading tangents. */
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float tiny = 0x1p-600;
    check_triangle_tangents(100000001, 0, 100000001); /* Below sqrt(1e16f). */
    check_triangle_tangents(100002128, 0, 0x1.00016504e7706p+0);
    check_triangle_tangents(0x1p600, 0, 0x1.442e4fb67195fp+15);
#else
    const Float tiny = 0x1p-100f;
    check_triangle_tangents(100000000, 0, 100000000);
    check_triangle_tangents(100002128, 0, 0x1.000166p+0f);
    check_triangle_tangents(0x1p100f, 0, 0x1.357c2ap+20f);
#endif
    check_triangle_tangents(7, tiny, 7);
    check_triangle_tangents(tiny, 0, 1); /* Squared bitangent length underflows. */
}

static void test_triangle_collapsed_uv_normal_derivatives(void) {
    Vec3f p[] = {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}};
    Vec3f n[] = {{0, 0, 1}, {0, 1, 0}, {1, 0, 0}};
    Vec2f uv[3] = {};
    i32 indices[] = {0, 1, 2};
    PbrtTriangleMesh mesh = {.p = p, .n = n, .uv = uv, .indices = indices, .n_verts = 3, .n_tris = 1};
    PbrtTriHit hit = {PBRT_F(0.5), PBRT_F(0.25), PBRT_F(0.25), PBRT_F(1.0)};
    SurfaceInteraction si;
    pbrt_triangle_interaction_from_hit(&mesh, 0, hit, 0, vec3(0, 0, 1), &si);
    Vec3f du = si.shading.dndu, dv = si.shading.dndv;
    EXPECT_TRUE(du.x == PBRT_F(0.5) && du.y == -PBRT_F(0.5) && du.z == -1);
    EXPECT_TRUE(dv.x == -PBRT_F(0.5) && dv.y == PBRT_F(0.5) && dv.z == -1);
}

static void test_triangle_watertight_and_sampling(void) {
    /* 1a. Shared-edge watertightness across 4x4 grid (32 triangles) */
    PbrtTriangleMesh grid = {};
    make_grid_trimesh(4, 4, -PBRT_F(2.0), -PBRT_F(2.0), PBRT_F(2.0), PBRT_F(2.0), PBRT_F(3.0), &grid);

    /* At z=3 the nominal gamma(7)*3 spans 5.25 ulps. Point3fi
     * rounds both endpoints outwards, so Error().z spans 6 ulps. */
    SurfaceInteraction floor_si;
    pbrt_triangle_interaction_from_hit(&grid, 0, (PbrtTriHit){PBRT_F(0.25), PBRT_F(0.5), PBRT_F(0.25), PBRT_F(3.0)},
                                       PBRT_F(0.0), vec3(0, 0, -1), &floor_si);
    EXPECT_TRUE(floor_si.p.z == PBRT_F(3.0));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_TRUE(floor_si.p_err.z == PBRT_F(0x1.8p-20));
    Vec3f offset = pbrt_offset_ray_origin(floor_si.p, floor_si.p_err, floor_si.n, vec3(0, 0, 1));
    EXPECT_TRUE(offset.z == PBRT_F(3.0) + 7 * PBRT_F(0x1p-22));
#else
    EXPECT_TRUE(floor_si.p_err.z > 0.0 && floor_si.p_err.z < 1e-12);
    Vec3f offset = pbrt_offset_ray_origin(floor_si.p, floor_si.p_err, floor_si.n, vec3(0, 0, 1));
    EXPECT_TRUE(offset.z > 3.0 && offset.z < 3.0 + 1e-12);
#endif

    PbrtRNG rng = pbrt_rng_make(101, 42);
    i32 edge_rays = 0;
    i32 edge_hits = 0;

    /* Shoot rays directly on internal horizontal, vertical, and diagonal shared edges */
    for (i32 i = 1; i < 4; ++i) {
        Float coord = -PBRT_F(2.0) + (Float)i; /* exact shared edge line x=coord or y=coord */
        for (i32 s = 0; s < 100; ++s) {
            Float t_along = cf_lerp(((Float)s + PBRT_F(0.5)) / PBRT_F(100.0), -PBRT_F(1.95), PBRT_F(1.95));
            Vec3f targets[3] = {
                vec3(coord, t_along, PBRT_F(3.0)),              /* vertical shared edge */
                vec3(t_along, coord, PBRT_F(3.0)),              /* horizontal shared edge */
                vec3(t_along, t_along + (Float)(i - 2), PBRT_F(3.0)), /* diagonal shared edge */
            };
            for (i32 k = 0; k < 3; ++k) {
                if (targets[k].x <= -PBRT_F(1.99) || targets[k].x >= PBRT_F(1.99) ||
                    targets[k].y <= -PBRT_F(1.99) || targets[k].y >= PBRT_F(1.99))
                    continue;
                Vec3f orig = vec3(
                    cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(1.5), PBRT_F(1.5)),
                    cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(1.5), PBRT_F(1.5)),
                    cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(2.0), PBRT_F(0.5)));
                Vec3f dir = v3_norm(v3_sub(targets[k], orig));
                Ray ray = ray_make(orig, dir, PBRT_F(0.0), -1);

                bool hit_any = false;
                Float best_t = PBRT_INF;
                for (i32 ti = 0; ti < grid.n_tris; ++ti) {
                    SurfaceInteraction si;
                    Float th = PBRT_F(0.0);
                    if (pbrt_triangle_intersect(&grid, ti, ray, best_t, &si, &th)) {
                        hit_any = true;
                        best_t  = th;
                    }
                }
                ++edge_rays;
                if (hit_any) {
                    ++edge_hits;
                    Float exp_t = (PBRT_F(3.0) - orig.z) / dir.z;
                    EXPECT_NEAR_F32(best_t, exp_t, PBRT_F(1e-4));
                }
            }
        }
    }
    /* Shared vertices too */
    for (i32 ix = 1; ix < 4; ++ix) {
        for (i32 iy = 1; iy < 4; ++iy) {
            Vec3f vtx = vec3(-PBRT_F(2.0) + (Float)ix, -PBRT_F(2.0) + (Float)iy, PBRT_F(3.0));
            for (i32 s = 0; s < 20; ++s) {
                Vec3f orig = vec3(
                    cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(2.0), PBRT_F(2.0)),
                    cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(2.0), PBRT_F(2.0)),
                    -PBRT_F(1.0));
                Ray ray = ray_make(orig, v3_norm(v3_sub(vtx, orig)), PBRT_F(0.0), -1);
                bool hit_any = false;
                for (i32 ti = 0; ti < grid.n_tris; ++ti) {
                    if (pbrt_triangle_intersect_p(&grid, ti, ray, PBRT_INF)) {
                        hit_any = true;
                        break;
                    }
                }
                ++edge_rays;
                if (hit_any) ++edge_hits;
            }
        }
    }
    EXPECT_TRUE(edge_rays > 800);
    EXPECT_EQ_I64(edge_hits, edge_rays);

    /* 1b. Triangle Area, Uniform Sample & Solid-Angle Spherical Triangle Sample/PDF */
    EXPECT_NEAR_F32(pbrt_triangle_area(&grid, 0), PBRT_F(0.5), PBRT_F(1e-6));
    EXPECT_NEAR_F32(pbrt_triangle_pdf(&grid, 0), PBRT_F(2.0), PBRT_F(1e-6));

    PbrtShapeSampleContext ctx = {};
    ctx.p  = vec3(-PBRT_F(1.3), -PBRT_F(1.2), PBRT_F(1.0));
    ctx.n  = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
    ctx.ns = ctx.n;

    Float exact_sa = pbrt_triangle_solid_angle(&grid, 0, ctx.p);
    EXPECT_TRUE(exact_sa > PBRT_F(0.05) && exact_sa < PBRT_F(1.0));

    f64 sum_inv_pdf = 0.0;
    constexpr i32 N_SAMPLES = 2048;
    for (i32 i = 0; i < N_SAMPLES; ++i) {
        Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        PbrtShapeSample ss = pbrt_triangle_sample_from_ctx(&grid, 0, &ctx, u);
        EXPECT_TRUE(ss.valid && ss.pdf > PBRT_F(0.0));
        Vec3f wi = v3_norm(v3_sub(ss.p, ctx.p));
        Float pdf_eval = pbrt_triangle_pdf_from_ctx(&grid, 0, &ctx, wi);
        EXPECT_NEAR_F32(ss.pdf, pdf_eval, PBRT_F(1e-3) * ss.pdf + PBRT_F(1e-4));
        sum_inv_pdf += 1.0 / (f64)ss.pdf;
    }
    f64 est_sa = sum_inv_pdf / (f64)N_SAMPLES;
    EXPECT_NEAR_F64(est_sa, (f64)exact_sa, 0.02 * (f64)exact_sa);

    pbrt_trimesh_destroy(&grid);
}

/* ============================================================================
 * 2. Analytic Shapes (Sphere, Cylinder, Disk) & BilinearPatchMesh
 * ============================================================================ */

static Float alpha_const_eval(void *ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index) {
    (void)uv; (void)face_index;
    const Float *vals = (const Float *)ctx;
    return vals[alpha_tex_id];
}

static Float alpha_second_root(void *ctx, i32 id, Vec2f uv, i32 face) {
    (void)ctx; (void)id; (void)face;
    return uv.x > PBRT_F(0.5) ? PBRT_F(1.0) : PBRT_F(0.0);
}

static void test_oblique_instance_rays(void) {
    // The local ray and blocker represent the same world-space hit at t=.5
    // after scaling a whole instance or just its depth axis.
    i32 exponent = sizeof(Float) == 4 ? 80 : 560;
    for (i32 k = -1; k <= 1; ++k) {
        Float z = cf_ldexp(1, k * exponent);
        for (i32 uniform = 0; uniform <= 1; ++uniform) {
            Float s = uniform ? z : 1;
            Vec3f p[] = { vec3(-.25f * s, .75f * s, 2 * z), vec3(.25f * s, .75f * s, 2 * z),
                          vec3(0, 1.25f * s, 2 * z) };
            i32 idx[] = { 0, 1, 2 };
            PbrtTriangleMesh mesh = { .p = p, .indices = idx, .n_verts = 3, .n_tris = 1 };
            PbrtBVHBuilder bb;
            pbrt_bvh_builder_init(&bb);
            pbrt_bvh_builder_add_trimesh(&bb, &mesh, 7, -1, -1, -1, -1);
            PbrtBVH bvh;
            EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
            Ray r = ray_make(vec3(0, 0, 4 * z), vec3(0, 2 * s, -4 * z), 0, -1);
            PbrtTriHit th = {};
            EXPECT_TRUE(pbrt_intersect_triangle_raw(r, 1, p[0], p[1], p[2], &th));
            EXPECT_TRUE(th.t == .5f);
            SurfaceInteraction si = {};
            Float t = 0;
            EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, 1, nullptr, nullptr, 0, &si, &t));
            EXPECT_TRUE(t == .5f);
            EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, r, 1, nullptr, nullptr, 0));
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, r, .49f, nullptr, nullptr, 0));
            pbrt_bvh_destroy(&bvh);
            pbrt_bvh_builder_destroy(&bb);
        }
    }
}

static void test_projected_triangle_scales(void) {
    const i32 power = sizeof(Float) == 4 ? 40 : 280;
    for (i32 sign = -1; sign <= 1; sign += 2) {
        Float s = cf_ldexp(1, power * sign);
        Vec3f vertices[] = { vec3(-s, -s, 2), vec3(s, -s, 2), vec3(0, s, 2) };
        i32 indices[] = { 0, 1, 2 };
        PbrtTriangleMesh mesh = { .p = vertices, .indices = indices, .n_verts = 3, .n_tris = 1 };
        Float area = cf_ldexp(2, 2 * power * sign);
        EXPECT_TRUE(pbrt_triangle_area(&mesh, 0) == area);
        PbrtShapeSample sample = pbrt_triangle_sample(&mesh, 0, vec2(.25, .5));
        EXPECT_TRUE(sample.valid && sample.pdf == 1 / area && sample.n.z == 1);

        PbrtBVHBuilder builder;
        pbrt_bvh_builder_init(&builder);
        pbrt_bvh_builder_add_trimesh(&builder, &mesh, 7, -1, -1, -1, -1);
        PbrtBVH bvh;
        EXPECT_TRUE(pbrt_bvh_build(&builder, &bvh));
        // The second ray loses all x residuals during the initial shear.
        for (i32 offset = 0; offset <= 1; ++offset) {
            Ray r = ray_make(vec3(-offset, 0, 0), vec3(offset * PBRT_F(0.5), 0, 1), 0, -1);
            SurfaceInteraction si = {};
            Float t = 0;
            EXPECT_TRUE(pbrt_triangle_intersect(&mesh, 0, r, 2, &si, &t));
            EXPECT_TRUE(t == 2 && si.n.z == 1);
            EXPECT_TRUE(!pbrt_triangle_intersect_p(&mesh, 0, r, 1));
            EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, 3, nullptr, nullptr, 0, &si, &t));
            EXPECT_TRUE(t == 2 && si.n.z == 1 && si.material_id == 7);
            EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, r, 3, nullptr, nullptr, 0));
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, r, 1, nullptr, nullptr, 0));
        }
        pbrt_bvh_destroy(&bvh);
        pbrt_bvh_builder_destroy(&builder);
    }
}

static void test_extreme_surface_frames(void) {
    const i32 limit = sizeof(Float) == 4 ? 62 : 510;
    for (i32 sign = -1; sign <= 1; sign += 2) {
        Float r = cf_ldexp(1, limit * sign);
        PbrtSphere s = pbrt_sphere_make(xf_identity(), false, r, -r, r, 360);
        Vec3f dirs[] = {vec3(1, 0, 0), vec3(PBRT_F(.6), PBRT_F(.8), 0), vec3(0, 0, 1)};
        for (usize i = 0; i < ARRAY_LEN(dirs); ++i) {
            Ray ray = ray_make(vec3(0, 0, 0), dirs[i], 0, -1);
            SurfaceInteraction si = {}, boundary = {};
            Float t = 0, tb = 0;
            EXPECT_TRUE(pbrt_sphere_intersect(&s, ray, PBRT_INF, nullptr, nullptr, -1, 0, &si, &t));
            EXPECT_TRUE(v3_len(v3_sub(si.n, dirs[i])) < pbrt_gamma(32));
            EXPECT_TRUE(cf_fabs(v3_len(si.dndv) - PBRT_PI) < 4 * pbrt_gamma(32));
            EXPECT_TRUE(pbrt_sphere_intersect_interface(&s, ray, PBRT_INF, &boundary, &tb));
            EXPECT_TRUE(t == tb && v3_dist_sq(si.n, boundary.n) == 0);
        }
    }
}

static void test_bilinear_area_density(void) {
    // P(u,v) = ((2-v)u, v, 0). The Jacobian is 2-v and the area is 3/2.
    Vec3f points[] = {{0, 0, 0}, {2, 0, 0}, {0, 1, 0}, {1, 1, 0}};
    Vec2f st[] = {{0, 0}, {1, 0}, {0, 1}, {0.5, 0.75}};
    i32 indices[] = {0, 1, 2, 3};
    PbrtBilinearPatchMesh mesh = {
        .p = points, .uv = st, .indices = indices, .n_verts = 4, .n_patches = 1,
    };
    const Float eps = sizeof(Float) == 4 ? 2e-6f : 1e-12;
    PbrtShapeSample s = pbrt_blp_sample(&mesh, 0, vec2(0.25, 0.5));
    EXPECT_TRUE(s.valid && s.n.z == 1);
    // Inverting the marginal CDF gives (4v - v^2) / 3 = 1/2.
    EXPECT_NEAR_F64(s.p.y, 2 - c_sqrt(2.5), eps);
    EXPECT_NEAR_F64(s.p.x, 0.25 * (2 - s.p.y), eps);
    EXPECT_NEAR_F64(s.pdf, 2.0 / 3.0, eps);
    EXPECT_NEAR_F64(pbrt_blp_pdf(&mesh, 0, s.uv), 2.0 / 3.0, eps);

    // Only the right half emits. Its nonlinear texture coordinates can
    // still land in the left half, so evaluating the PDF must invert them.
    Float weights[] = {0, 1};
    PiecewiseConstant2D dist;
    pbrt_pc2d_init(&dist, weights, 2, 1, bounds2f_make(vec2(0, 0), vec2(1, 1)));
    mesh.image_dist = &dist;
    mesh.reverse_orientation = true;
    s = pbrt_blp_sample(&mesh, 0, vec2(0.25, 0.75));
    EXPECT_TRUE(s.valid && s.n.z == -1);
    EXPECT_NEAR_F64(s.p.x, 0.78125, eps);
    EXPECT_NEAR_F64(s.p.y, 0.75, eps);
    EXPECT_NEAR_F64(s.uv.x, 0.390625, eps);
    EXPECT_NEAR_F64(s.uv.y, 0.6328125, eps);
    EXPECT_NEAR_F64(s.pdf, 2.0 / 1.25, eps);
    EXPECT_NEAR_F64(pbrt_blp_pdf(&mesh, 0, s.uv), 2.0 / 1.25, eps);
    EXPECT_TRUE(pbrt_blp_pdf(&mesh, 0, vec2(0.125, 0)) == 0);
    pbrt_pc2d_destroy(&dist);

    mesh.image_dist = nullptr;
    points[2] = points[0];
    points[3] = points[1];
    EXPECT_TRUE(!pbrt_blp_sample(&mesh, 0, vec2(0.5, 0.5)).valid);
    EXPECT_TRUE(pbrt_blp_pdf(&mesh, 0, vec2(0, 0)) == 0);
}

static void test_bilinear_shadow_scale(void) {
    const i32 limit = sizeof(Float) == 4 ? 80 : 560;
    const Float scales[] = {cf_ldexp(1, -limit), 1, 512, 1024, cf_ldexp(1, limit)};
    for (usize i = 0; i < ARRAY_LEN(scales); ++i) {
        for (int mode = 0; mode < 3; ++mode) {
            Float size = mode == 0 ? 1 : scales[i];
            Float speed = mode == 1 ? 1 : scales[i];
            Vec3f a = v3_scale(vec3(.5, -.5, 3), size), b = v3_scale(vec3(1.5, -.5, 3), size);
            Vec3f c = v3_scale(vec3(.5, .5, 3), size), d = v3_scale(vec3(1.5, .5, 3), size);
            Ray r = ray_make(vec3(0, 0, 4 * size), vec3(speed, 0, -speed), 0, -1);
            Float t = size / speed;
            PbrtBLPHit hit = {};
            EXPECT_TRUE(!pbrt_intersect_blp_raw(r, t, a, b, c, d, nullptr));
            EXPECT_TRUE(pbrt_intersect_blp_raw(r, pbrt_next_float_up(t), a, b, c, d, &hit));
            EXPECT_TRUE(hit.t == t && hit.uv.x == .5 && hit.uv.y == .5);
        }
        // Dropping the first root as a self-hit must not drop the second.
        Float speed = scales[i];
        Ray r = ray_make(vec3(.25, .25, .0625), vec3_splat(speed), 0, -1);
        PbrtBLPHit hits[2] = {};
        EXPECT_EQ_I64(pbrt_intersect_blp_raw_all(r, 1 / speed, vec3(0, 0, 0), vec3(1, 0, 0),
                                                  vec3(0, 1, 0), vec3(1, 1, 1), hits), 1);
        EXPECT_TRUE(hits[0].t * speed == .5 && hits[0].uv.x == .75);
    }
}

static void test_analytic_shapes_and_blp(void) {
    PbrtRNG rng = pbrt_rng_make(202, 7);

    /* A camera-space instance can cancel z against the translation.  The
     * inverse shear must evaluate y + (z - 4) before forming intervals. */
    {
        Mat4 m = mat4_identity();
        m.m[1][2] = -1;
        m.m[1][3] = -4;
        m.m[2][3] = 8;
        PbrtSphere s = pbrt_sphere_make(xf_from_mat4(m), false, 1, -1, 1, 360);
        Ray ray = ray_make(vec3(0, PBRT_F(0.6), 4), vec3(0, -1, 1), 0, -1);
        SurfaceInteraction si = {};
        Float t = 0;
        EXPECT_TRUE(pbrt_sphere_intersect(&s, ray, 10, nullptr, nullptr, -1, 0, &si, &t));
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(t == 0x1.999999999999ap+1 && si.n.y == 0x1.e5b9d136c6d96p-1);
#else
        EXPECT_TRUE(t == 0x1.99999cp+1f && si.n.y == 0x1.e5b9d6p-1f);
#endif
    }

    /* Inverting this affine scale rounds w to the predecessor of one.
     * Divide the transformed origin interval, including both endpoints. */
    {
        Transform xf = xf_from_mat4(xf_scale(107, 1, 1).m);
        EXPECT_TRUE(xf.m_inv.m[3][3] == pbrt_next_float_down(1));
        PbrtSphere sphere = pbrt_sphere_make(xf, false, 1, -1, 1, 360);
        PbrtCylinder cylinder = pbrt_cylinder_make(xf, false, 1, -1, 1, 360);
        PbrtDisk disk = pbrt_disk_make(xf, false, 0, 1, 0, 360);
        Ray ray = ray_make(vec3(0, PBRT_F(1.625), PBRT_F(0.5)), vec3(0, -1, 0), 0, -1);
        Ray axial = ray_make(vec3(0, PBRT_F(0.5), PBRT_F(1.625)), vec3(0, 0, -1), 0, -1);
        SurfaceInteraction si;
        Float t = 0;
        EXPECT_TRUE(pbrt_sphere_intersect(&sphere, ray, 2, nullptr, nullptr, -1, 0, &si, &t));
        EXPECT_TRUE(t == PBRT_F(1.625) - cf_sqrt(PBRT_F(0.75)));
        EXPECT_TRUE(pbrt_cylinder_intersect(&cylinder, ray, 2, nullptr, nullptr, -1, 0, &si, &t));
        EXPECT_TRUE(t == PBRT_F(0.625));
        EXPECT_TRUE(pbrt_disk_intersect(&disk, axial, 2, nullptr, nullptr, -1, 0, &si, &t));
        EXPECT_TRUE(t == PBRT_F(1.625));
    }

    /* 2a. Sphere: full transformed + clipped partial sphere + alpha test */
    {
        Transform xf = xf_compose(xf_translate(vec3(PBRT_F(1.0), -PBRT_F(2.0), PBRT_F(3.0))),
                                  xf_rotate_y(PBRT_F(30.0)));
        PbrtSphere sph = pbrt_sphere_make(xf, false, PBRT_F(1.5), -PBRT_F(1.5), PBRT_F(1.5), PBRT_F(360.0));
        EXPECT_NEAR_F32(pbrt_sphere_area(&sph), PBRT_F(4.0) * PBRT_PI * PBRT_F(1.5) * PBRT_F(1.5), PBRT_F(1e-3));

        Ray r = ray_make(vec3(PBRT_F(1.0), -PBRT_F(2.0), -PBRT_F(2.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_sphere_intersect(&sph, r, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(3.5), PBRT_F(1e-4));
        EXPECT_NEAR_F32(si.p.z, PBRT_F(1.5), PBRT_F(1e-4));
        EXPECT_NEAR_F32(v3_dot(si.n, vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(1.0))), PBRT_F(1.0), PBRT_F(1e-4));
        EXPECT_TRUE(pbrt_sphere_intersect_p(&sph, r, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5)));

        /* Alpha rejection passes through front face & misses when alpha == 0 */
        Float alpha_vals[2] = { PBRT_F(0.0), PBRT_F(1.0) };
        EXPECT_TRUE(!pbrt_sphere_intersect(&sph, r, PBRT_INF, alpha_const_eval, alpha_vals, 0, PBRT_F(0.5), &si, &th));
        EXPECT_TRUE(pbrt_sphere_intersect(&sph, r, PBRT_INF, alpha_const_eval, alpha_vals, 1, PBRT_F(0.5), &si, &th));

        /* v4 rejects a root straddling tMax and an uncertain discriminant
         * even when a point-valued double solve would report a hit. */
        PbrtSphere unit = pbrt_sphere_make(xf_identity(), false, PBRT_F(1.0), -PBRT_F(1.0), PBRT_F(1.0), PBRT_F(360.0));
        /* Oblique hit from the CPU reference. The interval t alone agrees
         * even with a differently rounded position (and thus a new BSDF seed). */
        PbrtSphere ball = pbrt_sphere_make(xf_translate(vec3(PBRT_F(.5), -PBRT_F(.8), PBRT_F(5.3))), false,
                                           PBRT_F(.8), -PBRT_F(.8), PBRT_F(.8), 360);
        Ray oblique = ray_make(vec3(0, 0, 0), vec3(PBRT_F(.023327226), -PBRT_F(.019546723), PBRT_F(.99953675)), 0, -1);
        EXPECT_TRUE(pbrt_sphere_intersect(&ball, oblique, 100, nullptr, nullptr, -1, 0, &si, &th));
        SurfaceInteraction ball_iface;
        Float th_iface = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_sphere_intersect_interface(&ball, oblique, 100, &ball_iface, &th_iface));
        EXPECT_TRUE(th_iface == th);
        EXPECT_TRUE(ball_iface.p.x == si.p.x && ball_iface.p.y == si.p.y && ball_iface.p.z == si.p.z);
        EXPECT_TRUE(ball_iface.p_err.x == si.p_err.x && ball_iface.p_err.y == si.p_err.y &&
                    ball_iface.p_err.z == si.p_err.z);
        EXPECT_NEAR_F32(ball_iface.n.x, si.n.x, PBRT_F(1e-5));
        EXPECT_NEAR_F32(ball_iface.n.y, si.n.y, PBRT_F(1e-5));
        EXPECT_NEAR_F32(ball_iface.n.z, si.n.z, PBRT_F(1e-5));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(th == PBRT_F(5.206593));
        EXPECT_TRUE(si.p.x == PBRT_F(.121455312) && si.p.y == -PBRT_F(.101771772));
        EXPECT_TRUE(si.shading.dpdu.x == -PBRT_F(4.3870974) && si.shading.dpdu.y == -PBRT_F(2.37846661));
        EXPECT_TRUE(si.shading.n.z == -PBRT_F(.119773768));
#else
        EXPECT_NEAR_F32(th, 5.206593, 1e-5);
        EXPECT_NEAR_F32(si.p.x, .12145537, 1e-5);
        EXPECT_NEAR_F32(si.p.y, -.10177183, 1e-5);
        EXPECT_NEAR_F32(si.shading.dpdu.x, -4.3870974, 1e-4);
        EXPECT_NEAR_F32(si.shading.dpdu.y, -2.3784661, 1e-4);
#endif
        /* Non-uniformly scaled disney-cloud sphere OffsetRayOrigin parity */
        PbrtSphere cloud = pbrt_sphere_make(
            xf_scale(PBRT_F(206.544), PBRT_F(140.4), PBRT_F(254.592)), false,
            PBRT_F(1.44224957031), -PBRT_F(1.44224957031), PBRT_F(1.44224957031), PBRT_F(360.0));
        Ray cloud_ray = ray_make(vec3(PBRT_F(10.0), -PBRT_F(25.0), -PBRT_F(800.0)),
                                 v3_norm(vec3(-PBRT_F(0.02), PBRT_F(0.05), PBRT_F(1.0))), 0, -1);
        SurfaceInteraction c_full, c_iface;
        Float ct_full = PBRT_F(0.0), ct_iface = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_sphere_intersect(&cloud, cloud_ray, 2000, nullptr, nullptr, -1, 0, &c_full, &ct_full));
        EXPECT_TRUE(pbrt_sphere_intersect_interface(&cloud, cloud_ray, 2000, &c_iface, &ct_iface));
        EXPECT_TRUE(ct_iface == ct_full);
        EXPECT_TRUE(c_iface.p.x == c_full.p.x && c_iface.p.y == c_full.p.y && c_iface.p.z == c_full.p.z);
        EXPECT_TRUE(c_iface.p_err.x == c_full.p_err.x && c_iface.p_err.y == c_full.p_err.y &&
                    c_iface.p_err.z == c_full.p_err.z);
        Vec3f co_full = pbrt_offset_ray_origin(c_full.p, c_full.p_err, c_full.n, cloud_ray.d);
        Vec3f co_iface = pbrt_offset_ray_origin(c_iface.p, c_iface.p_err, c_iface.n, cloud_ray.d);
        EXPECT_NEAR_F32(co_full.x, co_iface.x, PBRT_F(1e-5));
        EXPECT_NEAR_F32(co_full.y, co_iface.y, PBRT_F(1e-5));
        EXPECT_NEAR_F32(co_full.z, co_iface.z, PBRT_F(1e-5));

        /* Only the near root is on the missing sliver of this sphere. */
        PbrtSphere cut = pbrt_sphere_make(xf_identity(), false, 1, -1, 1, PBRT_F(359.9997));
        Ray slit = ray_make(vec3(3, -PBRT_F(2e-6), 0), vec3(-1, 0, 0), 0, -1);
        EXPECT_TRUE(pbrt_sphere_intersect_p(&unit, slit, 3, nullptr, nullptr, -1, 0));
        EXPECT_TRUE(!pbrt_sphere_intersect_p(&cut, slit, 3, nullptr, nullptr, -1, 0));
        EXPECT_TRUE(!pbrt_sphere_intersect_interface(&cut, slit, 3, nullptr, nullptr));
        EXPECT_TRUE(pbrt_sphere_intersect(&cut, slit, 5, nullptr, nullptr, -1, 0, &si, &th));
        EXPECT_NEAR_F32(th, 4, PBRT_F(1e-5));
        Ray edge = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(3.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        EXPECT_TRUE(!pbrt_sphere_intersect_p(&unit, edge, PBRT_F(2.0), nullptr, nullptr, -1, PBRT_F(0.0)));
        EXPECT_TRUE(!pbrt_sphere_intersect_p(&unit, edge, PBRT_F(2.0), alpha_const_eval, alpha_vals, 1, PBRT_F(0.0)));
        EXPECT_TRUE(!pbrt_sphere_intersect_interface(&unit, edge, PBRT_F(2.0), nullptr, nullptr));
        EXPECT_TRUE(pbrt_sphere_intersect(&unit, edge, PBRT_F(2.001), nullptr, nullptr, -1, PBRT_F(0.0), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(2.0), PBRT_F(1e-6));
        edge.o.x = pbrt_next_float_down(PBRT_F(1.0));
        EXPECT_TRUE(!pbrt_sphere_intersect_p(&unit, edge, PBRT_F(10.0), nullptr, nullptr, -1, PBRT_F(0.0)));
        edge.o.x = PBRT_F(0.5);
        EXPECT_TRUE(pbrt_sphere_intersect_interface(&unit, edge, PBRT_F(10.0), nullptr, &th));
        EXPECT_NEAR_F32(th, PBRT_F(0x1.112614p+1), PBRT_F(1e-6));

        /* Direct v4 Sphere::Intersect / SpawnRay at the pole. The interval
         * width grows at BOTH the object and render coordinate conversions. */
        PbrtSphere bounds = pbrt_sphere_make(xf_identity(), false, 2, -2, 2, 360);
        Ray axial = ray_make(vec3(0, 0, 5), vec3(0, 0, -1), 0, -1);
        SurfaceInteraction boundary;
        EXPECT_TRUE(pbrt_sphere_intersect_interface(&bounds, axial, 10, &boundary, &th));
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(boundary.p_err.z == PBRT_F(0x1.7p-20));
        Vec3f shifted = pbrt_offset_ray_origin(boundary.p, boundary.p_err, boundary.n, axial.d);
        EXPECT_TRUE(shifted.z == PBRT_F(0x1.ffffe6p+0));
#else
        EXPECT_TRUE(boundary.p_err.z > 0.0 && boundary.p_err.z < 1e-12);
        Vec3f shifted = pbrt_offset_ray_origin(boundary.p, boundary.p_err, boundary.n, axial.d);
        EXPECT_TRUE(shifted.z < 2.0 && shifted.z > 2.0 - 1e-12);
#endif
        axial.o.x = PBRT_F(0.5);
        EXPECT_TRUE(pbrt_sphere_intersect_interface(&bounds, axial, 10, &boundary, &th));
        EXPECT_TRUE(pbrt_sphere_intersect(&bounds, axial, 10, nullptr, nullptr, -1, 0, &si, nullptr));
        shifted = pbrt_offset_ray_origin(boundary.p, boundary.p_err, boundary.n, axial.d);
        Vec3f shaded = pbrt_offset_ray_origin(si.p, si.p_err, si.n, axial.d);
        EXPECT_TRUE(shifted.x == shaded.x && shifted.y == shaded.y && shifted.z == shaded.z);

        /* SampleFromCtx / PDFFromCtx consistency & solid-angle integral */
        PbrtShapeSampleContext ctx = {};
        ctx.p = vec3(PBRT_F(1.0), -PBRT_F(2.0), -PBRT_F(3.0)); /* distance d = 6, radius r = 1.5 */
        Float sin2_max = (PBRT_F(1.5) * PBRT_F(1.5)) / (PBRT_F(6.0) * PBRT_F(6.0));
        Float cos_max  = cf_sqrt(PBRT_F(1.0) - sin2_max);
        Float exact_sa = PBRT_F(2.0) * PBRT_PI * (PBRT_F(1.0) - cos_max);
        f64 sum_inv_pdf = 0.0;
        for (i32 i = 0; i < 1024; ++i) {
            PbrtShapeSample ss = pbrt_sphere_sample_from_ctx(&sph, &ctx,
                                                             vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
            EXPECT_TRUE(ss.valid && ss.pdf > PBRT_F(0.0));
            Vec3f wi = v3_norm(v3_sub(ss.p, ctx.p));
            Float pdf_c = pbrt_sphere_pdf_from_ctx(&sph, &ctx, wi);
            EXPECT_NEAR_F32(ss.pdf, pdf_c, PBRT_F(1e-3) * ss.pdf + PBRT_F(1e-4));
            sum_inv_pdf += 1.0 / (f64)ss.pdf;
        }
        EXPECT_NEAR_F64(sum_inv_pdf / 1024.0, (f64)exact_sa, 0.01 * (f64)exact_sa);

        /* Clipped partial sphere: ray passes through cut front cap and hits back wall */
        PbrtSphere partial = pbrt_sphere_make(xf_identity(), false, PBRT_F(1.0), -PBRT_F(0.5), PBRT_F(0.5), PBRT_F(180.0));
        EXPECT_NEAR_F32(pbrt_sphere_area(&partial), PBRT_PI * PBRT_F(1.0) * PBRT_F(1.0), PBRT_F(1e-4));
        Ray rp = ray_make(vec3(PBRT_F(0.0), -PBRT_F(2.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
        /* Front face is at y=-1 (phi = 270 deg > 180 deg -> clipped!), back face at y=+1 (phi=90 deg -> hit!) */
        EXPECT_TRUE(pbrt_sphere_intersect(&partial, rp, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(3.0), PBRT_F(1e-4));
    }

    /* 2b. Cylinder */
    {
        PbrtCylinder cyl = pbrt_cylinder_make(xf_translate(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))),
                                              false, PBRT_F(2.0), -PBRT_F(1.0), PBRT_F(3.0), PBRT_F(360.0));
        EXPECT_NEAR_F32(pbrt_cylinder_area(&cyl), PBRT_F(2.0) * PBRT_PI * PBRT_F(2.0) * PBRT_F(4.0), PBRT_F(1e-3));
        Ray rc = ray_make(vec3(-PBRT_F(5.0), PBRT_F(0.0), PBRT_F(2.0)), vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_cylinder_intersect(&cyl, rc, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(3.0), PBRT_F(1e-4));
        EXPECT_NEAR_F32(si.n.x, -PBRT_F(1.0), PBRT_F(1e-4));

        PbrtShapeSampleContext ctx = {};
        ctx.p = vec3(-PBRT_F(6.0), PBRT_F(0.0), PBRT_F(2.0));
        i32 valid_cnt = 0;
        for (i32 i = 0; i < 256; ++i) {
            PbrtShapeSample ss = pbrt_cylinder_sample_from_ctx(&cyl, &ctx,
                                                               vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
            if (ss.valid) {
                ++valid_cnt;
                Vec3f wi = v3_norm(v3_sub(ss.p, ctx.p));
                Float pdf_c = pbrt_cylinder_pdf_from_ctx(&cyl, &ctx, wi);
                EXPECT_TRUE(pdf_c > PBRT_F(0.0));
            }
        }
        EXPECT_TRUE(valid_cnt > 100);
    }

    /* 2c. Disk (annulus with inner_radius and phi_max = 180 deg) */
    {
        PbrtDisk d = pbrt_disk_make(xf_identity(), false, PBRT_F(2.0), PBRT_F(3.0), PBRT_F(1.0), PBRT_F(180.0));
        EXPECT_NEAR_F32(pbrt_disk_area(&d), PBRT_F(0.5) * PBRT_PI * (PBRT_F(9.0) - PBRT_F(1.0)), PBRT_F(1e-4));

        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        /* Miss inner hole */
        Ray r_hole = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.5), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        EXPECT_TRUE(!pbrt_disk_intersect(&d, r_hole, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
        /* Miss phi > 180 deg (y < 0) */
        Ray r_phi = ray_make(vec3(PBRT_F(0.0), -PBRT_F(2.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        EXPECT_TRUE(!pbrt_disk_intersect(&d, r_phi, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
        /* Valid hit at (0, 2, 2) */
        Ray r_hit = ray_make(vec3(PBRT_F(0.0), PBRT_F(2.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        EXPECT_TRUE(pbrt_disk_intersect(&d, r_hit, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(2.0), PBRT_F(1e-5));
        EXPECT_NEAR_F32(si.n.z, PBRT_F(1.0), PBRT_F(1e-5));

        PbrtShapeSampleContext ctx = {};
        ctx.p = vec3(PBRT_F(0.0), PBRT_F(2.0), -PBRT_F(2.0));
        /* At the center, the phi=0 frame stays finite even for a sector. */
        PbrtDisk sector = pbrt_disk_make(xf_identity(), false, 2, 2, 0, 90);
        Ray axis = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
        EXPECT_TRUE(pbrt_disk_intersect_p(&sector, axis, PBRT_INF, nullptr, nullptr, -1, 0));
        EXPECT_TRUE(pbrt_disk_intersect(&sector, axis, PBRT_INF, nullptr, nullptr, -1, 0, &si, &th));
        EXPECT_TRUE(si.uv.x == 0 && si.uv.y == 1);
        EXPECT_NEAR_F32(si.n.z, PBRT_F(1.0), PBRT_F(1e-6));
        EXPECT_NEAR_F32(si.dpdu.y, PBRT_PI, PBRT_F(1e-6));
        EXPECT_TRUE(si.dpdv.x == -2);

        PbrtDisk full = pbrt_disk_make(xf_identity(), false, 2, 3, 0, 360);
        PbrtShapeSample annulus = pbrt_disk_sample(&d, vec2(PBRT_F(.625), PBRT_F(.5)));
        EXPECT_TRUE(annulus.valid);
        EXPECT_NEAR_F32(annulus.p.x, 0, PBRT_F(1e-6));
        EXPECT_NEAR_F32(annulus.p.y, cf_sqrt(6), PBRT_F(1e-6));
        EXPECT_NEAR_F32(annulus.uv.y, (3 - cf_sqrt(6)) / 2, PBRT_F(1e-6));
        EXPECT_TRUE(pbrt_disk_pdf_from_ctx(&d, &ctx, v3_norm(vec3(0, -2, 4))) == 0);
        EXPECT_TRUE(pbrt_disk_pdf_from_ctx(&d, &ctx, v3_norm(vec3(0, -4, 4))) == 0);
        for (i32 i = 0; i < 128; ++i) {
            Vec2f u = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
            PbrtShapeSample ss = pbrt_disk_sample_from_ctx(&d, &ctx, u);
            PbrtShapeSample all = pbrt_disk_sample_from_ctx(&full, &ctx, u);
            EXPECT_TRUE(ss.valid && ss.pdf > PBRT_F(0.0) && all.valid && all.pdf > PBRT_F(0.0));
            Vec2f pd = pbrt_sample_uniform_disk_concentric(u);
            EXPECT_NEAR_F32(v3_dist(all.p, vec3(3 * pd.x, 3 * pd.y, 2)), 0, PBRT_F(1e-6));
            Vec3f full_wi = v3_norm(v3_sub(all.p, ctx.p));
            Float pdf_full = pbrt_disk_pdf_from_ctx(&full, &ctx, full_wi);
            EXPECT_NEAR_F32(all.pdf, pdf_full, PBRT_F(1e-3) * all.pdf + PBRT_F(1e-4));
            EXPECT_TRUE(ss.p.y >= 0 && ss.uv.y >= 0 && ss.uv.y <= 1);
            EXPECT_NEAR_F32(ss.uv.x, u.y, PBRT_F(1e-6));
            EXPECT_NEAR_F32(ss.p.x * ss.p.x + ss.p.y * ss.p.y, 1 + 8 * u.x, PBRT_F(4e-6));
            Vec3f wi = v3_norm(v3_sub(ss.p, ctx.p));
            Float pdf_c = pbrt_disk_pdf_from_ctx(&d, &ctx, wi);
            EXPECT_NEAR_F32(ss.pdf, pdf_c, PBRT_F(1e-3) * ss.pdf + PBRT_F(1e-4));
        }
    }

    /* 2d. BilinearPatchMesh: planar rectangle (spherical rect sampling!) + twisted saddle quad */
    {
        Vec3f pts[8] = {
            /* Patch 0 (planar 2x3 rectangle at z=4): p00, p10, p01, p11 */
            { -PBRT_F(1.0), -PBRT_F(1.5), PBRT_F(4.0) }, { PBRT_F(1.0), -PBRT_F(1.5), PBRT_F(4.0) },
            { -PBRT_F(1.0),  PBRT_F(1.5), PBRT_F(4.0) }, { PBRT_F(1.0),  PBRT_F(1.5), PBRT_F(4.0) },
            /* Patch 1 (twisted hyperbolic paraboloid saddle): p00, p10, p01, p11 */
            { -PBRT_F(1.0), -PBRT_F(1.0), PBRT_F(1.0) }, { PBRT_F(1.0), -PBRT_F(1.0), PBRT_F(3.0) },
            { -PBRT_F(1.0),  PBRT_F(1.0), PBRT_F(3.0) }, { PBRT_F(1.0),  PBRT_F(1.0), PBRT_F(1.0) },
        };
        i32 idx[8] = { 0, 1, 2, 3,  4, 5, 6, 7 };
        PbrtBilinearPatchMesh bm = {};
        bm.n_verts   = 8;
        bm.n_patches = 2;
        bm.p         = pts;
        bm.indices   = idx;

        EXPECT_TRUE(pbrt_blp_is_rectangle(&bm, 0));
        EXPECT_TRUE(!pbrt_blp_is_rectangle(&bm, 1));
        EXPECT_NEAR_F32(pbrt_blp_area(&bm, 0), PBRT_F(6.0), PBRT_F(1e-5));
        EXPECT_TRUE(pbrt_blp_area(&bm, 1) > PBRT_F(4.0));

        /* Spherical rectangle sampling exact solid-angle parity */
        PbrtShapeSampleContext ctx = {};
        ctx.p = vec3(PBRT_F(0.2), -PBRT_F(0.3), PBRT_F(1.0));
        Float exact_rect_sa = pbrt_spherical_quad_area(
            v3_norm(v3_sub(pts[0], ctx.p)), v3_norm(v3_sub(pts[1], ctx.p)),
            v3_norm(v3_sub(pts[3], ctx.p)), v3_norm(v3_sub(pts[2], ctx.p)));
        f64 sum_inv_pdf = 0.0;
        for (i32 i = 0; i < 1024; ++i) {
            PbrtShapeSample ss = pbrt_blp_sample_from_ctx(&bm, 0, &ctx,
                                                          vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
            EXPECT_TRUE(ss.valid && ss.pdf > PBRT_F(0.0));
            Vec3f wi = v3_norm(v3_sub(ss.p, ctx.p));
            Float pdf_c = pbrt_blp_pdf_from_ctx(&bm, 0, &ctx, wi);
            EXPECT_NEAR_F32(ss.pdf, pdf_c, PBRT_F(1e-3) * ss.pdf + PBRT_F(1e-4));
            sum_inv_pdf += 1.0 / (f64)ss.pdf;
        }
        EXPECT_NEAR_F64(sum_inv_pdf / 1024.0, (f64)exact_rect_sa, 0.015 * (f64)exact_rect_sa);

        /* Twisted saddle intersection: verify hit point matches bilinear P(u,v) & 2-hit grazing ray */
        Ray rs = ray_make(vec3(PBRT_F(0.25), -PBRT_F(0.35), -PBRT_F(1.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_blp_intersect(&bm, 1, rs, PBRT_INF, &si, &th));
        Float u = si.uv.x, v = si.uv.y;
        Vec3f p_eval = v3_add(
            v3_add(v3_scale(pts[4], (PBRT_F(1.0) - u) * (PBRT_F(1.0) - v)), v3_scale(pts[5], u * (PBRT_F(1.0) - v))),
            v3_add(v3_scale(pts[6], (PBRT_F(1.0) - u) * v),          v3_scale(pts[7], u * v)));
        EXPECT_NEAR_F32(v3_dist(p_eval, ray_at(rs, th)), PBRT_F(0.0), PBRT_F(1e-4));

        /* Grazing ray through twisted saddle hits TWICE (along u=v, z(u,u)=1+4u-4u^2 has peak 2.0) */
        Ray r2 = ray_make(vec3(-PBRT_F(2.0), -PBRT_F(2.0), PBRT_F(1.8)), v3_norm(vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(0.0))), PBRT_F(0.0), -1);
        PbrtBLPHit hits[2];
        i32 nh = pbrt_intersect_blp_raw_all(r2, PBRT_INF, pts[4], pts[5], pts[6], pts[7], hits);
        EXPECT_EQ_I64(nh, 2);
        if (nh == 2) {
            EXPECT_TRUE(hits[0].t > PBRT_F(0.0) && hits[0].t < hits[1].t);
            EXPECT_TRUE(pbrt_blp_intersect(&bm, 1, r2, PBRT_INF, &si, &th));
            EXPECT_NEAR_F32(th, hits[0].t, 0);
            EXPECT_TRUE(!pbrt_blp_intersect_p(&bm, 1, r2, hits[0].t));
            EXPECT_TRUE(pbrt_blp_intersect_p(&bm, 1, r2, hits[1].t));

            PbrtBVHBuilder builder;
            pbrt_bvh_builder_init(&builder);
            pbrt_bvh_builder_add_blpmesh(&builder, &bm, 7, -1, -1, -1, 0);
            PbrtBVH bvh;
            EXPECT_TRUE(pbrt_bvh_build(&builder, &bvh));
            EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r2, PBRT_INF, alpha_second_root, nullptr, PBRT_F(0.5), &si, &th));
            EXPECT_NEAR_F32(th, hits[1].t, 0);
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, r2, hits[1].t, alpha_second_root, nullptr, PBRT_F(0.5)));
            EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, r2, PBRT_INF, alpha_second_root, nullptr, PBRT_F(0.5)));
            pbrt_bvh_destroy(&bvh);
            pbrt_bvh_builder_destroy(&builder);
        }
    }
}

/* ============================================================================
 * 3. #568 Cylinder Curve Normal Sign + Flat / Ribbon / HotCurve in CWBVH8
 * ============================================================================ */

static void test_curve_extreme_scales(void) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float large = 0x1p560;
#else
    const Float large = 0x1p80f;
#endif
    const Float scales[] = {1 / large, 1, large};
    const Vec3f normals[2] = {{0, -1, 0}, {0, -1, 0}};
    const PbrtCurveType kinds[] = {PBRT_CURVE_FLAT, PBRT_CURVE_CYLINDER, PBRT_CURVE_RIBBON};
    for (int i = 0; i < 3; ++i) {
        Float d = scales[i];
        Ray ray = ray_make(vec3_splat(0), vec3(0, d, 0), 0, -1);
        for (int j = 0; j < 2; ++j) {
            // Vary the ray alone, then the transverse plane and width too.
            Float s = j ? d : 1;
            Vec3f cp[4] = {{-3*s, 2*d, 0}, {-s, 2*d, 0}, {s, 2*d, 0}, {3*s, 2*d, 0}};
            Ray miss = ray_make(vec3(0, 0, s / 4), ray.d, 0, -1);
            for (int kind = 0; kind < 3; ++kind) {
                PbrtCurve curve = pbrt_curve_make(cp, s / 4, s / 4, kinds[kind], normals,
                                                  0, 1, 0, false, false);
                EXPECT_TRUE(!pbrt_curve_intersect_p(&curve, ray, 1, nullptr, nullptr, -1, 0));
                EXPECT_TRUE(!pbrt_curve_intersect_p(&curve, miss, 3, nullptr, nullptr, -1, 0));
                EXPECT_TRUE(pbrt_curve_intersect_p(&curve, ray, 3, nullptr, nullptr, -1, 0));
                SurfaceInteraction hit;
                Float t = 0;
                bool found = pbrt_curve_intersect(&curve, ray, 3, nullptr, nullptr, -1, 0, &hit, &t);
                EXPECT_TRUE(found);
                if (!found) continue;
                EXPECT_TRUE(t == 2 && hit.uv.x == PBRT_F(0.5) && hit.uv.y == PBRT_F(0.5));
                EXPECT_TRUE(cf_fabs(hit.p.y - 2*d) <= hit.p_err.y);
                EXPECT_TRUE(hit.wo.x == 0 && hit.wo.y == -1 && hit.wo.z == 0);
                EXPECT_TRUE(cf_fabs(v3_len_sq(hit.n) - 1) < PBRT_F(1e-5));
                EXPECT_TRUE(cf_fabs(v3_len_sq(v3_div(hit.dpdv, s / 4)) - 1) < PBRT_F(1e-5));
            }
        }
    }
    // The product tMax * scale can round to either side of the endpoint.
    const Float ys[] = {1, 1.015625f, 1.21875f};
    const Float ds[] = {1.0625f * large, 2.3125f * large, 1 / (1.625f * large)};
    for (int j = 0; j < 3; ++j) {
        Float y = ys[j];
        Vec3f points[] = {{-3,y,0}, {-1,y,0}, {1,y,0}, {3,y,0}};
        PbrtCurve flat = pbrt_curve_make(points, .25f, .25f, PBRT_CURVE_FLAT,
                                          nullptr, 0, 1, 0, false, false);
        for (int k = 0; k < 3; ++k) {
            Ray r = ray_make(vec3(0,0,0), vec3(0,ds[k],0), 0, -1);
            Float distance = 0;
            EXPECT_TRUE(pbrt_curve_intersect(&flat, r, PBRT_INF, nullptr, nullptr, -1, 0, nullptr, &distance));
            EXPECT_TRUE(distance == y / ds[k]);
            EXPECT_TRUE(pbrt_curve_intersect_p(&flat, r, distance, nullptr, nullptr, -1, 0));
            EXPECT_TRUE(!pbrt_curve_intersect_p(&flat, r, pbrt_next_float_down(distance), nullptr, nullptr, -1, 0));
        }
    }
    // A unit direction can vanish entirely when added to the origin.
    Vec3f cp[4] = {{-3,0,0}, {-1,0,0}, {1,0,0}, {3,0,0}};
    PbrtCurve curve = pbrt_curve_make(cp, PBRT_F(0.25), PBRT_F(0.25), PBRT_CURVE_FLAT,
                                      nullptr, 0, 1, 0, false, false);
    Ray ray = ray_make(vec3(0, large, 0), vec3(0, -1, 0), 0, -1);
    EXPECT_TRUE(!pbrt_curve_intersect_p(&curve, ray, large / 2, nullptr, nullptr, -1, 0));
    Float t = 0;
    EXPECT_TRUE(pbrt_curve_intersect(&curve, ray, 2 * large, nullptr, nullptr, -1, 0, nullptr, &t));
    EXPECT_TRUE(cf_fabs(t / large - 1) < PBRT_F(1e-5));
}

static void test_curves_and_568_fix(void) {
    /* v4 Curve::Intersect, split parent, varying width and a non-unit ray. */
    for (int kind = 0; kind < 2; ++kind) {
        Vec3f parent[4] = {{-1,0,0},{-0.4f,0.35f,0.3f},{0.4f,-0.2f,-0.1f},{1,0,0.2f}};
        PbrtCurve c = pbrt_curve_make(parent, 0.25f, 0.08f,
            kind ? PBRT_CURVE_CYLINDER : PBRT_CURVE_FLAT, nullptr, 0, 1, 2, false, false);
        PbrtBVHBuilder builder;
        pbrt_bvh_builder_init(&builder);
        pbrt_bvh_builder_add_curves(&builder, &c, 1, 11, -1, -1, -1, -1);
        PbrtBVH packed = {};
        EXPECT_TRUE(pbrt_bvh_build(&builder, &packed));
        for (int i = 0; i < 8; ++i) {
            Ray r = ray_make(vec3(-0.37f, 0.14f + (f32)i * 0.025f, -1.5f), vec3(0.17f, -0.08f, 1.2f), 0, -1);
            SurfaceInteraction h;
            Float t = 0;
            bool ok = pbrt_bvh_intersect(&packed, r, 10, nullptr, nullptr, 0, &h, &t);
            EXPECT_TRUE(ok == (i < 6));
            EXPECT_TRUE(pbrt_bvh_intersect_p(&packed, r, 10, nullptr, nullptr, 0) == ok);
            if (!ok) continue;
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&packed, r, pbrt_next_float_down(t), nullptr, nullptr, 0));
            EXPECT_TRUE(pbrt_bvh_intersect_p(&packed, r, t, nullptr, nullptr, 0));
            EXPECT_TRUE(pbrt_bvh_intersect(&packed, r, t, nullptr, nullptr, 0, &h, &t));
            PbrtCurve part;
            pbrt_curve_extract_subseg(&c, 1, &part);
            Float direct_t = 0;
            EXPECT_TRUE(pbrt_curve_intersect(&part, r, 10, nullptr, nullptr, -1, 0, nullptr, &direct_t));
            EXPECT_TRUE(t == direct_t);
            if (i == 0) {
#ifdef PBRT_FLOAT_AS_DOUBLE
                EXPECT_TRUE(t == 0x1.56c1a2881f44dp+0);
                EXPECT_TRUE(h.dpdu.x == 0x1.0c1ea3ed7dbcap+1);
                EXPECT_TRUE(h.p_err.x == 0x1.691731e97d4dcp-3);
                EXPECT_TRUE(h.p_err.y == 0x1.691731e97d4d8p-3);
#else
                EXPECT_TRUE(t == 0x1.56c1a2p+0f);
                EXPECT_TRUE(h.dpdu.x == 0x1.0c1ea4p+1f);
                EXPECT_TRUE(h.p_err.x == 0x1.69174p-3f);
                EXPECT_TRUE(h.p_err.y == 0x1.69173ap-3f);
#endif
            }
        }
        pbrt_bvh_destroy(&packed);
        pbrt_bvh_builder_destroy(&builder);
    }
    /* Vertical cylinder curve along Y at z=5, width=1.0 (radius=0.5) */
    Vec3f cp[4] = {
        { PBRT_F(0.0), -PBRT_F(2.0), PBRT_F(5.0) },
        { PBRT_F(0.0), -PBRT_F(0.6666667), PBRT_F(5.0) },
        { PBRT_F(0.0),  PBRT_F(0.6666667), PBRT_F(5.0) },
        { PBRT_F(0.0),  PBRT_F(2.0), PBRT_F(5.0) },
    };
    PbrtCurve cyl_curve = pbrt_curve_make(cp, PBRT_F(1.0), PBRT_F(1.0), PBRT_CURVE_CYLINDER,
                                          nullptr, PBRT_F(0.0), PBRT_F(1.0), 2, false, false);

    /* Direct curve test AND split PbrtHotCurve inside CWBVH8 test! */
    PbrtCurve split_segs[4];
    i32 n_segs = pbrt_curve_split(&cyl_curve, split_segs);
    EXPECT_EQ_I64(n_segs, 4);

    PbrtBVHBuilder b;
    pbrt_bvh_builder_init(&b);
    pbrt_bvh_builder_add_curves(&b, split_segs, n_segs, 11, -1, -1, -1, -1);
    PbrtBVH bvh = {};
    EXPECT_TRUE(pbrt_bvh_build(&b, &bvh));
    EXPECT_TRUE(bvh.has_hot_curves && bvh.n_hot_curves == 4);

    Float xs[5] = { -PBRT_F(0.35), -PBRT_F(0.20), PBRT_F(0.0), PBRT_F(0.20), PBRT_F(0.35) };
    for (i32 i = 0; i < 5; ++i) {
        Ray ray = ray_make(vec3(xs[i], PBRT_F(0.1), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);

        SurfaceInteraction si_direct, si_bvh;
        Float t_direct = PBRT_F(0.0), t_bvh = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_curve_intersect(&cyl_curve, ray, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5),
                                         &si_direct, &t_direct));
        EXPECT_TRUE(pbrt_bvh_intersect(&bvh, ray, PBRT_INF, nullptr, nullptr, PBRT_F(0.5),
                                       &si_bvh, &t_bvh));
        EXPECT_NEAR_F32(t_direct, t_bvh, PBRT_F(1e-4));
        EXPECT_EQ_I64(si_bvh.material_id, 11);

        /*
         * CRITICAL #568 VERIFICATION:
         * Face-forward shading normal toward wo = -ray.d = (0, 0, -1).
         * On the left of the vertical cylinder axis (x < 0), outward normal must have n_out.x < 0!
         * On the right of the axis (x > 0), outward normal must have n_out.x > 0!
         * Quantitatively: theta = lerp(v, -pi/2, +pi/2) where v = 0.5 + x/width,
         * so n_out ≈ (sin(theta), 0, -cos(theta)).
         */
        Vec3f n_dir = v3_face_forward(si_direct.shading.n, si_direct.wo);
        Vec3f n_bvh = v3_face_forward(si_bvh.shading.n, si_bvh.wo);

        Float exp_theta = PBRT_PI * xs[i]; /* width = 1.0 => (v - 0.5) * pi = x * pi */
        Float exp_nx    = cf_sin(exp_theta);
        Float exp_nz    = -cf_cos(exp_theta);

        EXPECT_NEAR_F32(n_dir.x, exp_nx, PBRT_F(1e-3));
        EXPECT_NEAR_F32(n_dir.y, PBRT_F(0.0),   PBRT_F(1e-3));
        EXPECT_NEAR_F32(n_dir.z, exp_nz, PBRT_F(1e-3));

        EXPECT_NEAR_F32(n_bvh.x, exp_nx, PBRT_F(1e-3));
        EXPECT_NEAR_F32(n_bvh.y, PBRT_F(0.0),   PBRT_F(1e-3));
        EXPECT_NEAR_F32(n_bvh.z, exp_nz, PBRT_F(1e-3));

        if (xs[i] < PBRT_F(0.0)) EXPECT_TRUE(n_dir.x < -PBRT_F(0.5) && n_bvh.x < -PBRT_F(0.5));
        if (xs[i] > PBRT_F(0.0)) EXPECT_TRUE(n_dir.x >  PBRT_F(0.5) && n_bvh.x >  PBRT_F(0.5));
    }

    pbrt_bvh_destroy(&bvh);
    pbrt_bvh_builder_destroy(&b);

    /* Flat & Ribbon curves (including Ribbon side-table inside CWBVH8) */
    {
        PbrtCurve flat_c = pbrt_curve_make(cp, PBRT_F(0.8), PBRT_F(0.4), PBRT_CURVE_FLAT,
                                           nullptr, PBRT_F(0.0), PBRT_F(1.0), 1, false, false);
        Vec3f rib_n[2] = { v3_norm(vec3(PBRT_F(0.2), PBRT_F(0.0), -PBRT_F(1.0))), v3_norm(vec3(-PBRT_F(0.2), PBRT_F(0.0), -PBRT_F(1.0))) };
        Vec3f cp_rib[4] = {
            { PBRT_F(3.0), -PBRT_F(2.0), PBRT_F(5.0) }, { PBRT_F(3.0), -PBRT_F(0.6667), PBRT_F(5.0) },
            { PBRT_F(3.0),  PBRT_F(0.6667), PBRT_F(5.0) }, { PBRT_F(3.0),  PBRT_F(2.0), PBRT_F(5.0) },
        };
        PbrtCurve rib_c = pbrt_curve_make(cp_rib, PBRT_F(0.8), PBRT_F(0.8), PBRT_CURVE_RIBBON,
                                          rib_n, PBRT_F(0.0), PBRT_F(1.0), 1, false, false);
        PbrtCurve both[2] = { flat_c, rib_c };

        PbrtBVHBuilder br;
        pbrt_bvh_builder_init(&br);
        pbrt_bvh_builder_add_curves(&br, both, 2, 12, -1, -1, -1, -1);
        PbrtBVH bvh_r = {};
        EXPECT_TRUE(pbrt_bvh_build(&br, &bvh_r));
        /* split_depth=1 splits rib_c into 2 ribbon HotCurves */
        EXPECT_TRUE(bvh_r.curve_ribbons != nullptr && bvh_r.n_curve_ribbons == 2);

        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        /* Hit flat curve */
        Ray rf = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        EXPECT_TRUE(pbrt_bvh_intersect(&bvh_r, rf, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(5.0), PBRT_F(1e-3));
        EXPECT_TRUE(v3_abs_dot(si.shading.n, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))) > PBRT_F(0.99));

        /* Hit ribbon curve at midpoint (u = 0.5 -> interpolated normal ≈ (0, 0, -1)) */
        Ray rr = ray_make(vec3(PBRT_F(3.0), PBRT_F(0.0), PBRT_F(0.0)), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), -1);
        EXPECT_TRUE(pbrt_bvh_intersect(&bvh_r, rr, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &si, &th));
        EXPECT_NEAR_F32(th, PBRT_F(5.0), PBRT_F(1e-3));
        Vec3f n_rib = v3_face_forward(si.shading.n, si.wo);
        EXPECT_NEAR_F32(n_rib.x, PBRT_F(0.0), PBRT_F(1e-2));
        EXPECT_NEAR_F32(n_rib.z, -PBRT_F(1.0), PBRT_F(1e-2));

        pbrt_bvh_destroy(&bvh_r);
        pbrt_bvh_builder_destroy(&br);
    }

    /* Degree elevation & B-spline conversion sanity */
    {
        Vec3f q[3] = { {0, 0, 0}, {1, 2, 0}, {2, 0, 0} };
        Vec3f c[4];
        pbrt_curve_elevate_quad_to_cubic(q, c);
        EXPECT_NEAR_F32(c[0].x, PBRT_F(0.0), PBRT_F(1e-6));
        EXPECT_NEAR_F32(c[3].x, PBRT_F(2.0), PBRT_F(1e-6));
        /* Midpoint at t=0.5 of quadratic is (1, 1, 0) */
        Vec3f mid = v3_scale(v3_add(v3_add(c[0], c[3]), v3_scale(v3_add(c[1], c[2]), PBRT_F(3.0))), PBRT_F(0.125));
        EXPECT_NEAR_F32(mid.x, PBRT_F(1.0), PBRT_F(1e-5));
        EXPECT_NEAR_F32(mid.y, PBRT_F(1.0), PBRT_F(1e-5));
    }
}

/* ============================================================================
 * 4. LoopSubdiv on Closed Tetrahedron & Cube (Manifold, Normals, Volume)
 * ============================================================================ */

static void verify_closed_subdiv_mesh(const PbrtTriangleMesh *m, i32 exp_verts, i32 exp_tris) {
    EXPECT_EQ_I64(m->n_verts, exp_verts);
    EXPECT_EQ_I64(m->n_tris, exp_tris);
    EXPECT_TRUE(m->p != nullptr && m->n != nullptr && m->indices != nullptr);

    /* Check smooth unit outward normals */
    for (i32 i = 0; i < m->n_verts; ++i) {
        EXPECT_NEAR_F32(v3_len(m->n[i]), PBRT_F(1.0), PBRT_F(1e-4));
        EXPECT_TRUE(v3_dot(m->n[i], m->p[i]) > PBRT_F(0.0));
    }

    /* Check closed oriented manifold: every directed edge (a->b) has exact opposite (b->a) */
    i32 n_he = m->n_tris * 3;
    i32 matched_he = 0;
    for (i32 t = 0; t < m->n_tris; ++t) {
        i32 vi[3] = { m->indices[3 * t], m->indices[3 * t + 1], m->indices[3 * t + 2] };
        for (i32 k = 0; k < 3; ++k) {
            i32 a = vi[k], b = vi[(k + 1) % 3];
            i32 opp_count = 0;
            for (i32 t2 = 0; t2 < m->n_tris; ++t2) {
                i32 vj[3] = { m->indices[3 * t2], m->indices[3 * t2 + 1], m->indices[3 * t2 + 2] };
                for (i32 m2 = 0; m2 < 3; ++m2) {
                    if (vj[m2] == b && vj[(m2 + 1) % 3] == a) ++opp_count;
                }
            }
            if (opp_count == 1) ++matched_he;
        }
    }
    EXPECT_EQ_I64(matched_he, n_he);

    /* Compute signed volume: sum dot(v0, cross(v1, v2)) / 6 > 0 */
    f64 vol6 = 0.0;
    for (i32 t = 0; t < m->n_tris; ++t) {
        Vec3f v0 = m->p[m->indices[3 * t + 0]];
        Vec3f v1 = m->p[m->indices[3 * t + 1]];
        Vec3f v2 = m->p[m->indices[3 * t + 2]];
        vol6 += (f64)v3_dot(v0, v3_cross(v1, v2));
    }
    f64 vol = vol6 / 6.0;
    EXPECT_TRUE(vol > 0.01);
}

static void test_loop_subdiv(void) {
    Transform id = xf_identity();

    /* Asymmetric octahedron from the observatory. These v4 limit-surface values
     * distinguish regrouped edge weights and reciprocal normal scaling. */
    {
        Vec3f p[6] = {
            {0, -PBRT_F(0.24), 0}, {PBRT_F(0.16), 0, 0}, {0, 0, -PBRT_F(0.16)},
            {-PBRT_F(0.16), 0, 0}, {0, 0, PBRT_F(0.16)}, {0, PBRT_F(0.31), 0},
        };
        i32 idx[24] = {0, 2, 1, 0, 3, 2, 0, 4, 3, 0, 1, 4,
                       1, 2, 5, 2, 3, 5, 3, 4, 5, 4, 1, 5};
        PbrtTriangleMesh sub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 2, idx, 24, p, 6, &sub));
        EXPECT_EQ_I64(sub.n_verts, 66);
#ifdef PBRT_FLOAT_AS_DOUBLE
        EXPECT_TRUE(sub.p[2].y == 0x1.1eb851eb851eap-7);
        EXPECT_TRUE(sub.n[25].x == 0x1.b29af26279980p-1);
#else
        EXPECT_TRUE(sub.p[2].y == 0x1.1eb854p-7f);
        EXPECT_TRUE(sub.n[25].x == 0x1.b29aeep-1f);
#endif
        pbrt_trimesh_destroy(&sub);
    }

    /* 4a. Closed outward-oriented tetrahedron (V=4, F=4 -> level 2: F=64, V=34) */
    {
        Vec3f tp[4] = {
            {  1,  1,  1 },
            { -1, -1,  1 },
            { -1,  1, -1 },
            {  1, -1, -1 },
        };
        /* Verify outward CCW orientation: dot(v0, cross(v1-v0, v2-v0)) > 0 */
        i32 ti[12] = {
            0, 1, 3,
            0, 2, 1,
            0, 3, 2,
            1, 2, 3,
        };
        PbrtTriangleMesh sub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 2, ti, 12, tp, 4, &sub));
        verify_closed_subdiv_mesh(&sub, 34, 64);
        pbrt_trimesh_destroy(&sub);
    }

    /* 4b. Closed unit cube (V=8, F=12 -> level 2: F=192, V=98) */
    {
        PbrtTriangleMesh cube = {};
        make_box_trimesh(vec3(-PBRT_F(1.0), -PBRT_F(1.0), -PBRT_F(1.0)), vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)), &cube);
        PbrtTriangleMesh sub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 2, cube.indices, cube.n_tris * 3,
                                     cube.p, cube.n_verts, &sub));
        verify_closed_subdiv_mesh(&sub, 98, 192);
        pbrt_trimesh_destroy(&sub);
        pbrt_trimesh_destroy(&cube);
    }

    /* 4c. Open planar fan with boundary valence 5 (plus valences 2 and 3) */
    {
        Vec3f fp[6] = {
            {  PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) },
            {  PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0) },
            {  PBRT_F(0.7), PBRT_F(0.7), PBRT_F(0.0) },
            {  PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0) },
            { -PBRT_F(0.7), PBRT_F(0.7), PBRT_F(0.0) },
            { -PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0) },
        };
        i32 fi[12] = { 0, 1, 2,  0, 2, 3,  0, 3, 4,  0, 4, 5 };
        PbrtTriangleMesh sub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 0, fi, 12, fp, 6, &sub));
        for (i32 i = 0; i < sub.n_verts; ++i) {
            EXPECT_NEAR_F32(sub.n[i].x, PBRT_F(0.0), PBRT_F(1e-5));
            EXPECT_NEAR_F32(sub.n[i].y, PBRT_F(0.0), PBRT_F(1e-5));
            EXPECT_NEAR_F32(sub.n[i].z, PBRT_F(1.0), PBRT_F(1e-5));
        }
        pbrt_trimesh_destroy(&sub);
    }

    /* 4d. Open 3x3 planar grid (boundary valences 2, 3, 4 and interior valence 6) */
    {
        Vec3f gp[9] = {
            {0,0,0}, {1,0,0}, {2,0,0},
            {0,1,0}, {1,1,0}, {2,1,0},
            {0,2,0}, {1,2,0}, {2,2,0},
        };
        i32 gi[24] = { 0,1,4, 0,4,3, 1,2,4, 2,5,4, 3,4,6, 4,7,6, 4,5,8, 4,8,7 };
        PbrtTriangleMesh sub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 2, gi, 24, gp, 9, &sub));
        for (i32 i = 0; i < sub.n_verts; ++i) {
            EXPECT_NEAR_F32(sub.n[i].x, PBRT_F(0.0), PBRT_F(1e-5));
            EXPECT_NEAR_F32(sub.n[i].y, PBRT_F(0.0), PBRT_F(1e-5));
            EXPECT_NEAR_F32(sub.n[i].z, PBRT_F(1.0), PBRT_F(1e-5));
        }
        pbrt_trimesh_destroy(&sub);
    }

#ifdef PBRT_FLOAT_AS_DOUBLE
    /* 4e. FP64 precision of boundary weight (1/5) and interior valence-5 gamma (1/10) */
    {
        Vec3f tp[3] = { {0,0,0}, {1,0,0}, {0,1,0} };
        i32 ti[3] = { 0, 1, 2 };
        PbrtTriangleMesh sub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 0, ti, 3, tp, 3, &sub));
        EXPECT_TRUE(cf_fabs(sub.p[0].x - 0.2) < 1e-14);
        EXPECT_TRUE(cf_fabs(sub.p[0].y - 0.2) < 1e-14);
        pbrt_trimesh_destroy(&sub);

        Vec3f bp[7];
        bp[0] = vec3(0.0, 0.0, 1.0);
        bp[1] = vec3(0.0, 0.0, -1.0);
        for (i32 k = 0; k < 5; ++k) {
            double ang = 2.0 * 3.14159265358979323846 * (double)k / 5.0;
            bp[2 + k] = vec3(cf_cos(ang), cf_sin(ang), 0.0);
        }
        i32 bi[30];
        for (i32 k = 0; k < 5; ++k) {
            i32 a = 2 + k, b = 2 + ((k + 1) % 5);
            bi[6 * k + 0] = 0; bi[6 * k + 1] = a; bi[6 * k + 2] = b;
            bi[6 * k + 3] = 1; bi[6 * k + 4] = b; bi[6 * k + 5] = a;
        }
        PbrtTriangleMesh bsub = {};
        EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 0, bi, 30, bp, 7, &bsub));
        EXPECT_TRUE(cf_fabs(bsub.p[0].z - 0.5) < 1e-14);
        EXPECT_TRUE(bsub.n[0].z > 0.99);
        pbrt_trimesh_destroy(&bsub);
    }
#endif
}

/* ============================================================================
 * 5. CWBVH8 + Tri8 + AlphaTri8 + HotCurve + HotBLP + Analytic vs Brute-Force
 * ============================================================================ */

static Float mixed_alpha_eval(void *ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index) {
    (void)ctx; (void)face_index;
    switch (alpha_tex_id) {
    case 0: return PBRT_F(0.0); /* fully transparent */
    case 1: return PBRT_F(1.0); /* fully opaque */
    case 2: {            /* 4x4 checkerboard alpha */
        i32 cx = (i32)cf_floor(uv.x * PBRT_F(4.0));
        i32 cy = (i32)cf_floor(uv.y * PBRT_F(4.0));
        return ((cx + cy) & 1) ? PBRT_F(1.0) : PBRT_F(0.0);
    }
    case 3:              /* smooth gradient in [0, 1] */
        return cf_clamp(PBRT_F(0.5) * (uv.x + uv.y), PBRT_F(0.0), PBRT_F(1.0));
    default: return PBRT_F(1.0);
    }
}

typedef struct BruteForceScene {
    const PbrtTriangleMesh      *meshes[8];
    i32                          mesh_mat[8];
    i32                          mesh_alpha[8];
    i32                          n_meshes;

    const PbrtBilinearPatchMesh *blps[4];
    i32                          blp_mat[4];
    i32                          blp_alpha[4];
    i32                          n_blps;

    PbrtSphere                   spheres[4];
    i32                          sph_mat[4];
    i32                          sph_alpha[4];
    i32                          n_spheres;

    PbrtCylinder                 cyls[4];
    i32                          cyl_mat[4];
    i32                          cyl_alpha[4];
    i32                          n_cyls;

    PbrtDisk                     disks[4];
    i32                          disk_mat[4];
    i32                          disk_alpha[4];
    i32                          n_disks;

    const PbrtCurve             *curves;
    i32                          n_curves;
    i32                          curve_mat;
    i32                          curve_alpha;
} BruteForceScene;

static bool brute_force_intersect(const BruteForceScene *sc, Ray ray, Float t_max,
                                  PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
                                  SurfaceInteraction *out_si, Float *out_t,
                                  u32 *out_shape_id, u32 *out_prim_id) {
    bool hit = false;
    Float best_t = t_max;
    SurfaceInteraction best_si = {};
    u32 best_sid = 0, best_pid = 0;

    for (i32 mi = 0; mi < sc->n_meshes; ++mi) {
        const PbrtTriangleMesh *m = sc->meshes[mi];
        for (i32 ti = 0; ti < m->n_tris; ++ti) {
            i32 i0 = m->indices[3 * ti + 0];
            i32 i1 = m->indices[3 * ti + 1];
            i32 i2 = m->indices[3 * ti + 2];
            PbrtTriHit th;
            if (!pbrt_intersect_triangle_raw(ray, best_t, m->p[i0], m->p[i1], m->p[i2], &th))
                continue;
            Vec2f uv = m->uv
                ? vec2(th.b0 * m->uv[i0].x + th.b1 * m->uv[i1].x + th.b2 * m->uv[i2].x,
                       th.b0 * m->uv[i0].y + th.b1 * m->uv[i1].y + th.b2 * m->uv[i2].y)
                : vec2(th.b1, th.b2);
            i32 fi = m->face_indices ? m->face_indices[ti] : 0;
            if (!pbrt_alpha_test(alpha_fn, alpha_ctx, sc->mesh_alpha[mi], uv, fi, ray, th.t, alpha_u))
                continue;
            best_t = th.t;
            pbrt_triangle_interaction_from_hit(m, ti, th, ray.time, v3_norm(v3_neg(ray.d)), &best_si);
            best_si.material_id = sc->mesh_mat[mi];
            best_sid = (u32)mi;
            best_pid = (u32)ti;
            hit = true;
        }
    }

    for (i32 bi = 0; bi < sc->n_blps; ++bi) {
        const PbrtBilinearPatchMesh *bm = sc->blps[bi];
        for (i32 pi = 0; pi < bm->n_patches; ++pi) {
            i32 i00 = bm->indices[4 * pi + 0], i10 = bm->indices[4 * pi + 1];
            i32 i01 = bm->indices[4 * pi + 2], i11 = bm->indices[4 * pi + 3];
            PbrtBLPHit bh[2];
            i32 nh = pbrt_intersect_blp_raw_all(ray, best_t, bm->p[i00], bm->p[i10],
                                                bm->p[i01], bm->p[i11], bh);
            for (i32 h = 0; h < nh; ++h) {
                if (bh[h].t >= best_t) continue;
                Vec2f uv = bh[h].uv;
                if (bm->uv) {
                    Float u = bh[h].uv.x, v = bh[h].uv.y;
                    uv = v2_add(v2_add(v2_scale(bm->uv[i00], (1 - u) * (1 - v)),
                                       v2_scale(bm->uv[i10], u * (1 - v))),
                                v2_add(v2_scale(bm->uv[i01], (1 - u) * v),
                                       v2_scale(bm->uv[i11], u * v)));
                }
                i32 fi = bm->face_indices ? bm->face_indices[pi] : 0;
                if (!pbrt_alpha_test(alpha_fn, alpha_ctx, sc->blp_alpha[bi], uv, fi, ray, bh[h].t, alpha_u))
                    continue;
                best_t = bh[h].t;
                pbrt_blp_interaction_from_hit(bm, pi, bh[h].uv, ray.time, v3_norm(v3_neg(ray.d)), &best_si);
                best_si.material_id = sc->blp_mat[bi];
                best_sid = (u32)bi;
                best_pid = (u32)pi;
                hit = true;
                break;
            }
        }
    }

    for (i32 i = 0; i < sc->n_spheres; ++i) {
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        if (pbrt_sphere_intersect(&sc->spheres[i], ray, best_t, alpha_fn, alpha_ctx,
                                  sc->sph_alpha[i], alpha_u, &si, &th)) {
            best_t = th;
            best_si = si;
            best_si.material_id = sc->sph_mat[i];
            best_sid = (u32)i;
            best_pid = 0;
            hit = true;
        }
    }

    for (i32 i = 0; i < sc->n_cyls; ++i) {
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        if (pbrt_cylinder_intersect(&sc->cyls[i], ray, best_t, alpha_fn, alpha_ctx,
                                    sc->cyl_alpha[i], alpha_u, &si, &th)) {
            best_t = th;
            best_si = si;
            best_si.material_id = sc->cyl_mat[i];
            best_sid = (u32)i;
            best_pid = 0;
            hit = true;
        }
    }

    for (i32 i = 0; i < sc->n_disks; ++i) {
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        if (pbrt_disk_intersect(&sc->disks[i], ray, best_t, alpha_fn, alpha_ctx,
                                sc->disk_alpha[i], alpha_u, &si, &th)) {
            best_t = th;
            best_si = si;
            best_si.material_id = sc->disk_mat[i];
            best_sid = (u32)i;
            best_pid = 0;
            hit = true;
        }
    }

    for (i32 i = 0; i < sc->n_curves; ++i) {
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        if (pbrt_curve_intersect(&sc->curves[i], ray, best_t, alpha_fn, alpha_ctx,
                                 sc->curve_alpha, alpha_u, &si, &th)) {
            best_t = th;
            best_si = si;
            best_si.material_id = sc->curve_mat;
            best_sid = 0;
            best_pid = (u32)i;
            hit = true;
        }
    }

    if (hit) {
        if (out_si) *out_si = best_si;
        if (out_t) *out_t = best_t;
        if (out_shape_id) *out_shape_id = best_sid;
        if (out_prim_id) *out_prim_id = best_pid;
    }
    return hit;
}

static void test_cwbvh8_coplanar_patches(void) {
    // The second patch rounds t below z in both precisions. Its leaf can
    // be entered at the initial limit, but not after another hit at z.
    const Float z = PBRT_F(1.9);
    Ray ray = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
    // Equal centers keep both patches in one leaf. Repeating the second
    // patch 256 times exercises the stored bounds of a large leaf.
    const struct { Float x, first_z; i32 count, winner; } cases[] = {
        {1, z, 2, 2}, {3, z, 2, 1}, {3, z, 257, 1}, {3, 2, 257, 2},
    };
    for (usize k = 0; k < sizeof(cases) / sizeof(cases[0]); ++k) {
        Float x = cases[k].x, a = cases[k].first_z;
        Vec3f p[] = {vec3(-1, -1, a), vec3(1, -1, a), vec3(-1, 1, a), vec3(1, 1, a),
                     vec3(-1, -3, z), vec3(x, -3, z), vec3(-1, 3, z), vec3(x, 3, z)};
        i32 indices[4 * 257], faces[257];
        for (i32 i = 0; i < cases[k].count; ++i) {
            for (i32 j = 0; j < 4; ++j) indices[4 * i + j] = (i ? 4 : 0) + j;
            faces[i] = i ? 2 : 1;
        }
        PbrtBilinearPatchMesh mesh = {.p = p, .indices = indices, .face_indices = faces,
                                      .n_verts = 8, .n_patches = cases[k].count};
        PbrtBLPHit second = {};
        EXPECT_TRUE(pbrt_intersect_blp_raw(ray, z, p[4], p[5], p[6], p[7], &second));
        EXPECT_TRUE(second.t < z);
        for (i32 alpha = -1; alpha <= 0; ++alpha) {
            PbrtBVHBuilder bb;
            pbrt_bvh_builder_init(&bb);
            pbrt_bvh_builder_add_blpmesh(&bb, &mesh, 7, -1, -1, -1, alpha);
            PbrtBVH bvh = {};
            EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
            if (cases[k].count > 255) EXPECT_TRUE(bvh.n_multi_leaves == 1);
            SurfaceInteraction si = {};
            Float t = 0, opacity = 1;
            EXPECT_TRUE(pbrt_bvh_intersect(&bvh, ray, PBRT_INF, alpha_const_eval, &opacity, 0, &si, &t));
            EXPECT_TRUE(si.face_index == cases[k].winner);
            EXPECT_TRUE(t == (cases[k].winner == 1 ? z : second.t));
            EXPECT_TRUE(pbrt_bvh_intersect(&bvh, ray, z, alpha_const_eval, &opacity, 0, &si, &t));
            EXPECT_TRUE(si.face_index == 2 && t == second.t);
            EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, ray, z, alpha_const_eval, &opacity, 0));
            pbrt_bvh_destroy(&bvh);
            pbrt_bvh_builder_destroy(&bb);
        }

        // Put the same two surfaces in separate object definitions. A local
        // intersection must not bypass the parent leaf's distance limit.
        PbrtBilinearPatchMesh parts[2] = {mesh, mesh};
        PbrtBVH objects[2] = {}, tlas = {};
        PbrtBVHBuilder top;
        pbrt_bvh_builder_init(&top);
        for (i32 i = 0; i < 2; ++i) {
            parts[i].indices = indices + 4 * i;
            parts[i].face_indices = faces + i;
            parts[i].n_patches = 1;
            PbrtBVHBuilder bb;
            pbrt_bvh_builder_init(&bb);
            pbrt_bvh_builder_add_blpmesh(&bb, &parts[i], 7, -1, -1, -1, -1);
            EXPECT_TRUE(pbrt_bvh_build(&bb, &objects[i]));
            pbrt_bvh_builder_destroy(&bb);
            PbrtBVHInstance inst = {.blas = &objects[i], .render_from_obj = xf_identity(),
                                    .material_override = -1, .area_light_override = -1};
            for (i32 j = 0; j < (i ? cases[k].count - 1 : 1); ++j)
                pbrt_bvh_builder_add_instance(&top, &inst);
        }
        EXPECT_TRUE(pbrt_bvh_build(&top, &tlas));
        if (cases[k].count > 255) EXPECT_TRUE(tlas.n_multi_leaves == 1);
        SurfaceInteraction si = {};
        Float t = 0;
        EXPECT_TRUE(pbrt_bvh_intersect(&tlas, ray, PBRT_INF, nullptr, nullptr, 0, &si, &t));
        EXPECT_TRUE(si.face_index == cases[k].winner);
        EXPECT_TRUE(t == (cases[k].winner == 1 ? z : second.t));
        EXPECT_TRUE(pbrt_bvh_intersect(&tlas, ray, z, nullptr, nullptr, 0, &si, &t));
        EXPECT_TRUE(si.face_index == 2 && t == second.t);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tlas, ray, z, nullptr, nullptr, 0));
        pbrt_bvh_destroy(&tlas);
        pbrt_bvh_builder_destroy(&top);
        for (i32 i = 0; i < 2; ++i) pbrt_bvh_destroy(&objects[i]);
    }
}

static void test_cwbvh8_rounded_triangle_limit(void) {
    /* Scalar v4 accepts the first triangle at tMax, then tScaled *
     * (1 / det) rounds up one ULP. That admits the opposite winding,
     * which rounds up once more and must win in primitive order. */
    const Float z = PBRT_F(6.7);
    const Float t2 = pbrt_next_float_up(pbrt_next_float_up(z));
    Ray ray = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
    for (i32 sign = -1; sign <= 1; sign += 2) {
        Vec3f p[] = {vec3(-sign, -5, z), vec3(12 * sign, -5, z), vec3(-sign, 12, z)};
        i32 indices[] = {0, 1, 2, 0, 2, 1}, faces[] = {101, 102};
        PbrtTriangleMesh mesh = {.p = p, .indices = indices, .face_indices = faces, .n_verts = 3, .n_tris = 2};
        for (i32 alpha = -1; alpha <= 0; ++alpha) {
            PbrtBVHBuilder bb;
            pbrt_bvh_builder_init(&bb);
            pbrt_bvh_builder_add_trimesh(&bb, &mesh, 7, -1, -1, -1, alpha);
            PbrtBVH bvh;
            EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
            SurfaceInteraction si = {};
            Float t = 0, opacity = 1;
            EXPECT_TRUE(pbrt_bvh_intersect(&bvh, ray, z, alpha_const_eval, &opacity, PBRT_F(0.5), &si, &t));
            EXPECT_TRUE(t == t2 && si.face_index == 102 && si.n.z == -sign);
            EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, ray, z, alpha_const_eval, &opacity, PBRT_F(0.5)));
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, ray, pbrt_next_float_down(z),
                                               alpha_const_eval, &opacity, PBRT_F(0.5)));

            // Exercise both an instance-only leaf and a mixed leaf. The extra
            // triangle has the same bounds but sets the initial limit to z
            // exactly, even when the ray starts with an infinite limit.
            Vec3f q[] = {vec3(-sign, -5, z), vec3(12 * sign, -3, z), vec3(2 * sign, 12, z)};
            i32 first_face = 77;
            PbrtTriangleMesh first = {.p = q, .indices = indices, .face_indices = &first_face, .n_verts = 3, .n_tris = 1};
            PbrtBVHInstance inst = {.blas = &bvh, .render_from_obj = xf_identity(),
                                    .material_override = -1, .area_light_override = -1};
            for (int mixed = 0; mixed <= 1; ++mixed) {
                PbrtBVHBuilder tb;
                pbrt_bvh_builder_init(&tb);
                if (mixed) pbrt_bvh_builder_add_trimesh(&tb, &first, 8, -1, -1, -1, alpha);
                pbrt_bvh_builder_add_instance(&tb, &inst);
                PbrtBVH tlas = {};
                EXPECT_TRUE(pbrt_bvh_build(&tb, &tlas));
                pbrt_bvh_builder_destroy(&tb);
                EXPECT_TRUE((tlas.n_generic_prims != 0) == mixed);
                Float limit = mixed ? PBRT_INF : z;
                EXPECT_TRUE(pbrt_bvh_intersect_p(&tlas, ray, limit, alpha_const_eval, &opacity, PBRT_F(0.5)));
                EXPECT_TRUE(pbrt_bvh_intersect(&tlas, ray, limit, alpha_const_eval, &opacity, PBRT_F(0.5), &si, &t));
                EXPECT_TRUE(t == t2 && si.face_index == 102);
                EXPECT_TRUE(!pbrt_bvh_intersect(&tlas, ray, pbrt_next_float_down(z),
                                                alpha_const_eval, &opacity, PBRT_F(0.5), &si, &t));
                pbrt_bvh_destroy(&tlas);
            }
            if (alpha == 0) {
                opacity = 0;
                EXPECT_TRUE(!pbrt_bvh_intersect(&bvh, ray, z, alpha_const_eval, &opacity, PBRT_F(0.5), &si, &t));
                EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, ray, z, alpha_const_eval, &opacity, PBRT_F(0.5)));
            }
            pbrt_bvh_destroy(&bvh);
            pbrt_bvh_builder_destroy(&bb);
        }
    }
}

static void test_cwbvh8_coincident_order(void) {
    // These triangles meet the ray at t=4. A planar second leaf starts
    // exactly at tMax, but a sloping second leaf can still win the tie.
    for (i32 tilted = 0; tilted <= 1; ++tilted) {
        const Float s = tilted * PBRT_F(0.5);
        Vec3f p[] = { vec3(-3, -1, 4 - 3 * s), vec3(1, -1, 4 + s), vec3(0, 2, 4),
                      vec3(-1, -1, 4 - s), vec3(3, -1, 4 + 3 * s), vec3(0, 2, 4) };
        i32 index[] = { 0, 1, 2, 3, 4, 5 }, faces[] = { 1, 2 };
        PbrtTriangleMesh mesh = { .n_verts = 6, .n_tris = 2, .p = p, .indices = index, .face_indices = faces };
        for (i32 alpha = -1; alpha <= 0; ++alpha) {
            PbrtBVHBuilder bb;
            pbrt_bvh_builder_init(&bb);
            pbrt_bvh_builder_add_trimesh(&bb, &mesh, 7, -1, -1, -1, alpha);
            PbrtBVH bvh;
            EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
            for (i32 sign = -1; sign <= 1; sign += 2) {
                Ray r = ray_make(vec3(-sign, 0, 0), vec3(sign * PBRT_F(0.25), 0, 1), 0, -1);
                const i32 first = sign < 0 ? 2 : 1;
                const Float limits[] = { 4, PBRT_INF };
                for (i32 j = 0; j < 2; ++j) {
                    SurfaceInteraction si = {0};
                    Float t = 0;
                    EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, limits[j], nullptr, nullptr, 0, &si, &t));
                    EXPECT_TRUE(t == 4);
                    EXPECT_EQ_I64(si.face_index, tilted ? 3 - first : first);
                }
                EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, r, 4, nullptr, nullptr, 0));
                EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, r, pbrt_next_float_down(4), nullptr, nullptr, 0));
            }
            pbrt_bvh_destroy(&bvh);
            pbrt_bvh_builder_destroy(&bb);
        }
    }
}

static PbrtAccelOptions accel_options(PbrtAccelMethod method) {
    return (PbrtAccelOptions){ .method = method, .max_node_prims = method == PBRT_ACCEL_SAH ? 4 : 1,
        .isect_cost = 5, .traversal_cost = 1, .empty_bonus = PBRT_F(0.5), .max_depth = -1 };
}

// v4 CPU: HashFloat rejects both near surfaces. Varying y changes the
// stochastic decision for the new ray on the opposite side.
static void test_quadric_alpha_restart(void) {
    PbrtSphere sphere = pbrt_sphere_make(xf_identity(), false, 1, -1, 1, 360);
    PbrtCylinder cylinder = pbrt_cylinder_make(xf_identity(), false, 1, -1, 1, 360);
    Float half = PBRT_F(0.5);
    const i32 ys[] = { 27, -34, -104, -15 };
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float expected[] = { 0x1.ff493d86e816p+1, 0, 0x1.f4f626f85d819p+1, 0 };
#else
    const Float expected[] = { 0x1.ff4938p+1f, 0, 0x1.f4f62p+1f, 0 };
#endif
    for (i32 i = 0; i < 4; ++i) {
        Ray r = ray_make(vec3(-3, (Float)ys[i] / 256, 0), vec3(1, 0, 0), 0, -1);
        SurfaceInteraction si = {};
        Float t = 0;
        bool hit = i < 2 ? pbrt_sphere_intersect(&sphere, r, 5, alpha_const_eval, &half, 0,
                                                 PBRT_ALPHA_U_HASH, &si, &t)
                         : pbrt_cylinder_intersect(&cylinder, r, 5, alpha_const_eval, &half, 0,
                                                   PBRT_ALPHA_U_HASH, &si, &t);
        EXPECT_TRUE(hit == (expected[i] != 0));
        if (hit) EXPECT_TRUE(t == expected[i] && si.p.x > 0);
        for (i32 bound = 3; bound <= 5; bound += 2) {
            bool shadow = i < 2 ? pbrt_sphere_intersect_p(&sphere, r, bound, alpha_const_eval,
                                                          &half, 0, PBRT_ALPHA_U_HASH)
                                : pbrt_cylinder_intersect_p(&cylinder, r, bound, alpha_const_eval,
                                                            &half, 0, PBRT_ALPHA_U_HASH);
            EXPECT_TRUE(shadow == (expected[i] != 0 && bound == 5));
        }
    }
}

static void test_shared_edge_order(void) {
    Vec3f p[27];
    i32 index[27], faces[9];
    for (i32 i = 0; i < 9; ++i) {
        Float x = i < 2 ? 0 : (Float)(i + 2);
        p[3 * i] = vec3(x - 1, -1, 4);
        p[3 * i + 1] = vec3(x + 1, i == 1 ? 1 : -1, 4);
        p[3 * i + 2] = vec3(i == 0 ? 1 : i == 1 ? -1 : x, 1, 4);
        faces[i] = i;
        for (i32 j = 0; j < 3; ++j) index[3 * i + j] = 3 * i + j;
    }
    const Ray r = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0, -1);
    for (i32 n = 4; n <= 9; n += 5) {
        PbrtTriangleMesh mesh = { .n_verts = 3 * n, .n_tris = n, .p = p,
                                  .indices = index, .face_indices = faces };
        PbrtBVHBuilder bb;
        pbrt_bvh_builder_init(&bb);
        bb.options = accel_options(n == 4 ? PBRT_ACCEL_EQUAL : PBRT_ACCEL_KDTREE);
        pbrt_bvh_builder_add_trimesh(&bb, &mesh, 7, -1, -1, -1, -1);
        PbrtBVH tree;
        EXPECT_TRUE(pbrt_bvh_build(&bb, &tree));
        SurfaceInteraction si = {};
        Float t = 0;
        EXPECT_TRUE(pbrt_bvh_intersect(&tree, r, PBRT_INF, nullptr, nullptr, 0, &si, &t));
        EXPECT_EQ_I64(si.face_index, 0);
        EXPECT_TRUE(t == 4);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tree, r, PBRT_INF, nullptr, nullptr, 0));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&tree, r, 3, nullptr, nullptr, 0));
        pbrt_bvh_destroy(&tree);
        pbrt_bvh_builder_destroy(&bb);
    }
}

static void test_cwbvh8_partition_ties(void) {
    // Serial Hoare swaps the two misplaced triangles. Each coincident
    // centroid group is one leaf, even if its size exceeds 16 bits.
    const i32 n = 65539;
    Vec3f p[] = { vec3(-1, -1, 4), vec3(1, -1, 4), vec3(0, 1, 4),
                  vec3(9, -1, 4), vec3(11, -1, 4), vec3(10, 1, 4) };
    i32 *index = sys_alloc(3 * (usize)n * sizeof(i32));
    i32 *faces = sys_alloc((usize)n * sizeof(i32));
    for (i32 i = 0; i < n; ++i) {
        for (i32 j = 0; j < 3; ++j)
            index[3 * i + j] = (i == 1 || i == n - 1 ? 0 : 3) + j;
        faces[i] = i;
    }
    PbrtTriangleMesh mesh = { .n_verts = 6, .n_tris = n, .p = p, .indices = index, .face_indices = faces };
    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &mesh, 7, -1, -1, -1, -1);
    for (i32 j = 0; j < 2; ++j) {
        bb.options = accel_options(j ? PBRT_ACCEL_HLBVH : PBRT_ACCEL_SAH);
        for (i32 workers = 1; workers <= 4; workers += 3) {
            sys_parallel_init(workers);
            PbrtBVH bvh;
            EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
            for (i32 side = 0; side < 2; ++side) {
                Ray r = ray_make(vec3(10 * side, 0, 0), vec3(0, 0, 1), 0, -1);
                SurfaceInteraction si = {};
                Float t = 0;
                EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, PBRT_INF, nullptr, nullptr, 0, &si, &t));
                EXPECT_EQ_I64(si.face_index, j ? n - 1 - side : 1 - side);
            }
            pbrt_bvh_destroy(&bvh);
        }
    }
    sys_parallel_cleanup();
    pbrt_bvh_builder_destroy(&bb);
    sys_free(faces);
    sys_free(index);
}

static void test_cwbvh8_worker_order(void) {
    // More than 32768 primitives trigger the block partitioner. A different
    // order within a leaf changes the winning lane for exactly tied hits.
    PbrtTriangleMesh mesh = {};
    make_grid_trimesh(151, 139, -1, -1, 1, 1, 2, &mesh);
    PbrtBVHBuilder builder;
    pbrt_bvh_builder_init(&builder);
    pbrt_bvh_builder_add_trimesh(&builder, &mesh, 0, -1, -1, -1, -1);
    PbrtBVH a = {}, b = {};
    sys_parallel_init(1);
    EXPECT_TRUE(pbrt_bvh_build(&builder, &a));
    sys_parallel_init(4);
    EXPECT_TRUE(pbrt_bvh_build(&builder, &b));
    sys_parallel_cleanup();
    EXPECT_EQ_I64(a.n_nodes, b.n_nodes);
    EXPECT_TRUE(a.n_tri8_blocks && a.n_tri8_blocks == b.n_tri8_blocks &&
                memcmp(a.tri8_meta, b.tri8_meta, a.n_tri8_blocks * sizeof(PbrtTri8Meta)) == 0);
    pbrt_bvh_destroy(&a);
    pbrt_bvh_destroy(&b);
    pbrt_bvh_builder_destroy(&builder);
    pbrt_trimesh_destroy(&mesh);
}

static void check_cwbvh8_vs_bruteforce(PbrtAccelMethod method) {
    /* Build diverse mixed scene: opaque sphere mesh + 3 alpha grids + BLP + analytic + curves */
    PbrtTriangleMesh sph_mesh = {};
    make_octa_sphere_trimesh(vec3(-PBRT_F(2.5), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(1.4), 2, &sph_mesh); /* 128 tris */

    PbrtTriangleMesh alpha_grid_checker = {};
    make_grid_trimesh(4, 4, -PBRT_F(1.5), -PBRT_F(1.5), PBRT_F(1.5), PBRT_F(1.5), PBRT_F(1.2), &alpha_grid_checker); /* 32 tris, checker */

    PbrtTriangleMesh alpha_grid_grad = {};
    make_grid_trimesh(4, 4, -PBRT_F(1.5), -PBRT_F(1.5), PBRT_F(1.5), PBRT_F(1.5), -PBRT_F(0.8), &alpha_grid_grad); /* 32 tris, smooth alpha */

    PbrtTriangleMesh alpha_grid_zero = {};
    make_grid_trimesh(2, 2, -PBRT_F(2.0), -PBRT_F(2.0), PBRT_F(2.0), PBRT_F(2.0), PBRT_F(0.2), &alpha_grid_zero); /* 8 tris, alpha=0 */

    /* Bilinear patch mesh: 2 quads */
    Vec3f blp_pts[8] = {
        { PBRT_F(1.5), -PBRT_F(1.5), -PBRT_F(1.0) }, { PBRT_F(3.5), -PBRT_F(1.5), -PBRT_F(1.0) }, { PBRT_F(1.5), PBRT_F(1.5), -PBRT_F(1.0) }, { PBRT_F(3.5), PBRT_F(1.5), -PBRT_F(1.0) },
        { PBRT_F(1.5), -PBRT_F(1.5),  PBRT_F(0.5) }, { PBRT_F(3.5), -PBRT_F(1.5),  PBRT_F(1.8) }, { PBRT_F(1.5), PBRT_F(1.5),  PBRT_F(1.8) }, { PBRT_F(3.5), PBRT_F(1.5),  PBRT_F(0.5) },
    };
    i32 blp_idx[8] = { 0, 1, 2, 3,  4, 5, 6, 7 };
    PbrtBilinearPatchMesh blpm = {};
    blpm.n_verts = 8; blpm.n_patches = 2; blpm.p = blp_pts; blpm.indices = blp_idx;

    /* Analytic shapes */
    PbrtSphere   an_sph  = pbrt_sphere_make(xf_translate(vec3(PBRT_F(0.0), PBRT_F(2.4), PBRT_F(0.0))), false, PBRT_F(0.8), -PBRT_F(0.8), PBRT_F(0.8), PBRT_F(360.0));
    PbrtCylinder an_cyl  = pbrt_cylinder_make(xf_translate(vec3(PBRT_F(0.0), -PBRT_F(2.4), PBRT_F(0.0))), false, PBRT_F(0.6), -PBRT_F(1.0), PBRT_F(1.0), PBRT_F(360.0));
    PbrtDisk     an_disk = pbrt_disk_make(xf_translate(vec3(PBRT_F(2.5), PBRT_F(2.5), PBRT_F(0.0))), false, PBRT_F(0.0), PBRT_F(0.9), PBRT_F(0.25), PBRT_F(360.0));

    /* Curves (split into 8 pre-blossomed HotCurves) */
    Vec3f c_cp[4] = {
        { -PBRT_F(3.0), -PBRT_F(2.0), PBRT_F(2.0) }, { -PBRT_F(2.0), -PBRT_F(0.5), PBRT_F(2.4) },
        { -PBRT_F(1.0),  PBRT_F(0.8), PBRT_F(1.6) }, {  PBRT_F(0.0),  PBRT_F(2.0), PBRT_F(2.0) },
    };
    PbrtCurve base_curve = pbrt_curve_make(c_cp, PBRT_F(0.35), PBRT_F(0.15), PBRT_CURVE_CYLINDER,
                                           nullptr, PBRT_F(0.0), PBRT_F(1.0), 3, false, false);
    PbrtCurve segs[8];
    i32 n_segs = pbrt_curve_split(&base_curve, segs);
    EXPECT_EQ_I64(n_segs, 8);

    BruteForceScene bf = {};
    bf.meshes[0] = &sph_mesh;           bf.mesh_mat[0] = 10; bf.mesh_alpha[0] = -1;
    bf.meshes[1] = &alpha_grid_checker; bf.mesh_mat[1] = 11; bf.mesh_alpha[1] = 2;
    bf.meshes[2] = &alpha_grid_grad;    bf.mesh_mat[2] = 12; bf.mesh_alpha[2] = 3;
    bf.meshes[3] = &alpha_grid_zero;    bf.mesh_mat[3] = 13; bf.mesh_alpha[3] = 0;
    bf.n_meshes  = 4;

    bf.blps[0] = &blpm; bf.blp_mat[0] = 20; bf.blp_alpha[0] = -1; bf.n_blps = 1;
    bf.spheres[0] = an_sph;  bf.sph_mat[0] = 30; bf.sph_alpha[0] = -1; bf.n_spheres = 1;
    bf.cyls[0]    = an_cyl;  bf.cyl_mat[0] = 31; bf.cyl_alpha[0] = -1; bf.n_cyls    = 1;
    bf.disks[0]   = an_disk; bf.disk_mat[0] = 32; bf.disk_alpha[0] = -1; bf.n_disks  = 1;
    bf.curves     = segs; bf.n_curves = n_segs; bf.curve_mat = 40; bf.curve_alpha = -1;

    /* Build CWBVH8 */
    PbrtBVHBuilder b;
    pbrt_bvh_builder_init(&b);
    pbrt_bvh_builder_add_trimesh(&b, &sph_mesh,           10, -1, -1, -1, -1);
    pbrt_bvh_builder_add_trimesh(&b, &alpha_grid_checker, 11, -1, -1, -1, 2);
    pbrt_bvh_builder_add_trimesh(&b, &alpha_grid_grad,    12, -1, -1, -1, 3);
    pbrt_bvh_builder_add_trimesh(&b, &alpha_grid_zero,    13, -1, -1, -1, 0);
    pbrt_bvh_builder_add_blpmesh(&b, &blpm,               20, -1, -1, -1, -1);
    pbrt_bvh_builder_add_sphere(&b,  &an_sph,             30, -1, -1, -1, -1);
    pbrt_bvh_builder_add_cylinder(&b,&an_cyl,             31, -1, -1, -1, -1);
    pbrt_bvh_builder_add_disk(&b,    &an_disk,            32, -1, -1, -1, -1);
    pbrt_bvh_builder_add_curves(&b,  segs, n_segs,        40, -1, -1, -1, -1);

    b.options = accel_options(method);
    PbrtBVH bvh = {};
    EXPECT_TRUE(pbrt_bvh_build(&b, &bvh));
    EXPECT_TRUE(bvh.n_nodes > 0);
    EXPECT_TRUE(bvh.n_hot_curves == 8);
    if (method == PBRT_ACCEL_KDTREE) {
        EXPECT_TRUE(bvh.kd_nodes && bvh.kd_depth > 0);
        EXPECT_EQ_I64(bvh.n_generic_prims, b.n_prims);
    } else if (method == PBRT_ACCEL_SAH) {
        EXPECT_TRUE(bvh.n_tri8_blocks > 0);
        EXPECT_TRUE(bvh.n_alpha_blocks > 0);
        EXPECT_TRUE(bvh.n_hot_blps == 2);
    }

    /* Trace 2,000 rays (including 100 exact axis-aligned rays) with fixed alpha_u = 0.42f */
    PbrtRNG rng = pbrt_rng_make(555, 999);
    i32 mismatches = 0;
    i32 total_hits = 0;
    i32 hit_opaque_tri = 0, hit_alpha_tri = 0, hit_blp = 0, hit_analytic = 0, hit_curve = 0;

    for (i32 ri = 0; ri < 2500; ++ri) {
        Float alpha_u = (ri < 2000) ? PBRT_F(0.42) : PBRT_ALPHA_U_HASH;
        Ray ray;
        if (ri < 100) {
            /* Exact axis-aligned rays (testing IEEE-754 1/0 slab handling) */
            i32 axis = ri % 3;
            Float u1 = cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(3.5), PBRT_F(3.5));
            Float u2 = cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(3.5), PBRT_F(3.5));
            Vec3f o = (axis == 0) ? vec3(-PBRT_F(6.0), u1, u2) :
                      (axis == 1) ? vec3(u1, -PBRT_F(6.0), u2) : vec3(u1, u2, -PBRT_F(6.0));
            Vec3f d = (axis == 0) ? vec3(1, 0, 0) :
                      (axis == 1) ? vec3(0, 1, 0) : vec3(0, 0, 1);
            ray = ray_make(o, d, PBRT_F(0.0), -1);
        } else {
            Vec3f orig = vec3(
                cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(5.0), PBRT_F(5.0)),
                cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(5.0), PBRT_F(5.0)),
                cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(5.0), PBRT_F(5.0)));
            Vec3f tgt = vec3(
                cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(3.5), PBRT_F(3.5)),
                cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(3.0), PBRT_F(3.0)),
                cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(1.5), PBRT_F(2.5)));
            ray = ray_make(orig, v3_norm(v3_sub(tgt, orig)), PBRT_F(0.0), -1);
        }

        SurfaceInteraction si_bf = {}, si_bvh = {};
        Float t_bf = PBRT_F(0.0), t_bvh = PBRT_F(0.0);
        u32 sid_bf = 0, pid_bf = 0;

        bool h_bf  = brute_force_intersect(&bf, ray, PBRT_INF, mixed_alpha_eval, nullptr, alpha_u,
                                           &si_bf, &t_bf, &sid_bf, &pid_bf);
        bool h_bvh = pbrt_bvh_intersect(&bvh, ray, PBRT_INF, mixed_alpha_eval, nullptr, alpha_u,
                                        &si_bvh, &t_bvh);
        bool p_bvh = pbrt_bvh_intersect_p(&bvh, ray, PBRT_INF, mixed_alpha_eval, nullptr, alpha_u);

        if (h_bf != h_bvh || h_bf != p_bvh) {
            ++mismatches;
            if (mismatches <= 5) {
                c_eprintf("    ray %d mismatch: bf=%d bvh=%d p=%d t_bf=%g t_bvh=%g mat_bf=%d mat_bvh=%d\n",
                          ri, h_bf, h_bvh, p_bvh, (f64)t_bf, (f64)t_bvh,
                          si_bf.material_id, si_bvh.material_id);
            }
            continue;
        }
        if (h_bf) {
            ++total_hits;
            if (si_bvh.material_id == 10) ++hit_opaque_tri;
            else if (si_bvh.material_id == 11 || si_bvh.material_id == 12) ++hit_alpha_tri;
            else if (si_bvh.material_id == 20) ++hit_blp;
            else if (si_bvh.material_id >= 30 && si_bvh.material_id <= 32) ++hit_analytic;
            else if (si_bvh.material_id == 40) ++hit_curve;

            if (cf_fabs(t_bf - t_bvh) > PBRT_F(1e-4) * (PBRT_F(1.0) + cf_fabs(t_bf))) {
                ++mismatches;
                if (mismatches <= 5) {
                    c_eprintf("    ray %d t_hit mismatch: bf=%g bvh=%g mat_bf=%d mat_bvh=%d\n",
                              ri, (f64)t_bf, (f64)t_bvh, si_bf.material_id, si_bvh.material_id);
                }
            } else if (si_bf.material_id != si_bvh.material_id ||
                       (cf_fabs(t_bf - t_bvh) < PBRT_F(1e-6) &&
                        (sid_bf != si_bvh.shape_id || pid_bf != si_bvh.prim_id))) {
                /* Allow exact coplanar tie on shared edges if same mesh, otherwise flag mismatch */
                if (si_bf.material_id != si_bvh.material_id) {
                    ++mismatches;
                    if (mismatches <= 5) {
                        c_eprintf("    ray %d prim mismatch: bf=(m%d,s%u,p%u,t=%g) bvh=(m%d,s%u,p%u,t=%g)\n",
                                  ri, si_bf.material_id, sid_bf, pid_bf, (f64)t_bf,
                                  si_bvh.material_id, si_bvh.shape_id, si_bvh.prim_id, (f64)t_bvh);
                    }
                }
            }
            /* Also test truncated t_max shadow ray just before hit */
            if (t_bf > PBRT_F(1e-3)) {
                bool p_short = pbrt_bvh_intersect_p(&bvh, ray, t_bf * PBRT_F(0.99),
                                                    mixed_alpha_eval, nullptr, alpha_u);
                if (p_short) ++mismatches;
            }
        }
    }

    c_printf("    Accelerator %d vs BF (2500 rays): hits=%d (tri=%d alpha=%d blp=%d an=%d curve=%d) mismatches=%d\n",
             (int)method, total_hits, hit_opaque_tri, hit_alpha_tri, hit_blp, hit_analytic, hit_curve, mismatches);
    EXPECT_EQ_I64(mismatches, 0);
    EXPECT_TRUE(hit_opaque_tri > 200);
    EXPECT_TRUE(hit_alpha_tri > 100);
    EXPECT_TRUE(hit_blp > 100);
    EXPECT_TRUE(hit_analytic > 50);
    EXPECT_TRUE(hit_curve > 15);

    pbrt_bvh_destroy(&bvh);
    pbrt_bvh_builder_destroy(&b);
    pbrt_trimesh_destroy(&sph_mesh);
    pbrt_trimesh_destroy(&alpha_grid_checker);
    pbrt_trimesh_destroy(&alpha_grid_grad);
    pbrt_trimesh_destroy(&alpha_grid_zero);
}

static void test_cwbvh8_vs_bruteforce(void) {
    check_cwbvh8_vs_bruteforce(PBRT_ACCEL_SAH);
    check_cwbvh8_vs_bruteforce(PBRT_ACCEL_MIDDLE);
    check_cwbvh8_vs_bruteforce(PBRT_ACCEL_EQUAL);
    check_cwbvh8_vs_bruteforce(PBRT_ACCEL_HLBVH);
    check_cwbvh8_vs_bruteforce(PBRT_ACCEL_KDTREE);
}

/* ============================================================================
 * 6. 2-Level TLAS / BLAS Instancing Test (including negative-det handedness swap)
 * ============================================================================ */

static void test_geometry_ray_axes(void) {
    const Float large = cf_ldexp(1, sizeof(Float) == 4 ? 23 : 52);
    const Float high = cf_ldexp(PBRT_F(1.5), sizeof(Float) == 4 ? 127 : 1023);
    for (int sign = -1; sign <= 1; sign += 2) {
        Transform tr = xf_translate(vec3(0, 0, sign * large));
        Float distances[] = {0.5f, 0.75f, pbrt_next_float_down(1), 1};
        for (int i = 0; i < 4; ++i) {
            Ray r = ray_make(vec3(0, 0, sign * distances[i]), vec3(0, 0, sign), 0, -1);
            Float limit = 8, dt = 0, ref = 8;
            Ray q = mat4_apply_geometry_ray(&tr.m, r, &limit, &dt);
            Ray ordinary = mat4_apply_ray_tmax(&tr.m, r, &ref);
            EXPECT_TRUE(ref < 8);
            if (distances[i] == 1)
                EXPECT_TRUE(q.o.z == sign * (large + 1) && limit == 8 && dt == 0);
            else
                EXPECT_TRUE(q.o.z == ordinary.o.z && limit == ref && dt > 0);
        }
        Ray far = ray_make(vec3(sign * high, 0, 0), vec3(1, 0, 0), 0, -1);
        Transform id = xf_identity(), undo = xf_translate(vec3(-sign * high, 0, 0));
        Float limit = 8;
        EXPECT_TRUE(mat4_apply_geometry_ray(&id.m, far, &limit, nullptr).o.x == far.o.x);
        EXPECT_TRUE(mat4_apply_geometry_ray(&undo.m, far, &limit, nullptr).o.x == 0);
        EXPECT_TRUE(limit == 8);
    }
    Transform mixed = xf_compose(xf_translate(vec3(0, 0, large)), xf_scale(2, 1, 1));
    Ray r = ray_make(vec3(1, 0, 1), vec3(0, 0, 1), 0, -1);
    Float limit = 8;
    EXPECT_TRUE(mat4_apply_geometry_ray(&mixed.m, r, &limit, nullptr).o.z == large + 1);
    EXPECT_TRUE(limit == 8);
    r.d = vec3(1, 0, 0);
    mat4_apply_geometry_ray(&mixed.m, r, &limit, nullptr);
    EXPECT_TRUE(limit < 8);
}

static void test_near_curve_instance(void) {
    Float z = cf_ldexp(1, sizeof(Float) == 4 ? 23 : 52);
    for (int i = 0; i < 2; ++i, z *= 2) {
        Float h = z + 4;
        Vec3f cp[4] = {{0,-1.5f,h}, {0,-0.5f,h}, {0,0.5f,h}, {0,1.5f,h}};
        PbrtCurve curve = pbrt_curve_make(cp, 0.5f, 0.5f, PBRT_CURVE_FLAT, nullptr, 0, 1, 0, false, false);
        PbrtBVHBuilder bb;
        pbrt_bvh_builder_init(&bb);
        pbrt_bvh_builder_add_curves(&bb, &curve, 1, 17, -1, -1, -1, -1);
        PbrtBVH blas = {};
        EXPECT_TRUE(pbrt_bvh_build(&bb, &blas));
        pbrt_bvh_builder_destroy(&bb);
        PbrtBVHInstance inst = {
            .blas = &blas, .render_from_obj = xf_translate(vec3(0, 0, -z)),
            .anim_render_from_obj = pbrt_anim_xf_make(xf_translate(vec3(-1, 0, -z)), 0,
                                                       xf_translate(vec3(1, 0, -z)), 1),
            .material_override = -1, .area_light_override = -1,
        };
        for (int animated = 0; animated <= 1; ++animated) {
            inst.is_animated = animated != 0;
            pbrt_bvh_builder_init(&bb);
            pbrt_bvh_builder_add_instance(&bb, &inst);
            PbrtBVH tlas = {};
            EXPECT_TRUE(pbrt_bvh_build(&bb, &tlas));
            pbrt_bvh_builder_destroy(&bb);
            Ray r = ray_make(vec3(0,0,0), vec3(0,0,1), 0.5f, -1);
            Float t = 0, before = pbrt_next_float_down(4);
            SurfaceInteraction si = {};
            EXPECT_TRUE(pbrt_bvh_intersect(&tlas, r, 4, nullptr, nullptr, 0, &si, &t));
            EXPECT_TRUE(t == 4 && si.p.z == pbrt_next_float_up(4));
            EXPECT_TRUE(pbrt_bvh_intersect_p(&tlas, r, 4, nullptr, nullptr, 0));
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&tlas, r, before, nullptr, nullptr, 0));
            EXPECT_TRUE(!pbrt_bvh_intersect(&tlas, r, before, nullptr, nullptr, 0, &si, &t));
            pbrt_bvh_destroy(&tlas);
        }
        pbrt_bvh_destroy(&blas);
    }
}

static void test_instance_parent_parameter(void) {
    // The translated face at t=5 is behind the face at t=4.
    const Float z = cf_ldexp(1, sizeof(Float) == 4 ? 23 : 52);
    Vec3f far_p[] = {{-2,-2,z}, {2,-2,z}, {0,2,z}};
    Vec3f near_p[] = {{-2,-2,1}, {2,-2,1}, {0,2,1}};
    i32 idx[] = {0,1,2};
    PbrtTriangleMesh face = { .p = far_p, .indices = idx, .n_verts = 3, .n_tris = 1 };
    PbrtTriangleMesh front = { .p = near_p, .indices = idx, .n_verts = 3, .n_tris = 1 };
    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &face, 17, -1, -1, -1, -1);
    PbrtBVH blas = {};
    EXPECT_TRUE(pbrt_bvh_build(&bb, &blas));
    pbrt_bvh_builder_destroy(&bb);
    PbrtBVHInstance inst = {
        .blas = &blas, .render_from_obj = xf_translate(vec3(0,0,-z)),
        .anim_render_from_obj = pbrt_anim_xf_make(xf_translate(vec3(-1,0,-z)), 0,
                                                   xf_translate(vec3(1,0,-z)), 1),
        .material_override = -1, .area_light_override = -1,
    };
    for (int i = 0; i < 4; ++i) {
        inst.is_animated = (i & 1) != 0;
        pbrt_bvh_builder_init(&bb);
        pbrt_bvh_builder_add_instance(&bb, &inst);
        if (i >= 2) pbrt_bvh_builder_add_trimesh(&bb, &front, 31, -1, -1, -1, -1);
        PbrtBVH tlas = {};
        EXPECT_TRUE(pbrt_bvh_build(&bb, &tlas));
        pbrt_bvh_builder_destroy(&bb);
        for (int j = 0; j <= 2; ++j) {
            // At the shutter endpoints the ray touches a triangle edge.
            Ray r = ray_make(vec3(0,0,5), vec3(0,0,-1), j * PBRT_F(0.5), -1);
            SurfaceInteraction si = {};
            Float t = 0;
            EXPECT_TRUE(pbrt_bvh_intersect(&tlas, r, PBRT_INF, nullptr, nullptr, 0, &si, &t));
            EXPECT_TRUE(t == (i >= 2 ? 4 : 5));
            EXPECT_TRUE(si.material_id == (i >= 2 ? 31 : 17));
            EXPECT_TRUE(si.p.z == (i >= 2 ? 1 : 0));
            Float before = pbrt_next_float_down(t);
            EXPECT_TRUE(pbrt_bvh_intersect_p(&tlas, r, t, nullptr, nullptr, 0));
            EXPECT_TRUE(pbrt_bvh_intersect(&tlas, r, t, nullptr, nullptr, 0, &si, &t));
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&tlas, r, before, nullptr, nullptr, 0));
            EXPECT_TRUE(!pbrt_bvh_intersect(&tlas, r, before, nullptr, nullptr, 0, &si, &t));
        }
        pbrt_bvh_destroy(&tlas);
    }
    pbrt_bvh_destroy(&blas);
}

static void test_curve_parent_parameter(void) {
    Vec3f cp[4] = {{-3,0,1}, {-1,0,1}, {1,0,1}, {3,0,1}};
    PbrtCurve curve = pbrt_curve_make(cp, PBRT_F(0.25), PBRT_F(0.25), PBRT_CURVE_FLAT,
                                      nullptr, 0, 1, 0, false, false);
    Ray r = ray_make(vec3(0,0,2), vec3(0,0,-1), 0, -1);
    SurfaceInteraction si = {};
    Float t = 0;
    EXPECT_TRUE(pbrt_curve_intersect(&curve, r, PBRT_INF, nullptr, nullptr, -1, 0, &si, &t));
    EXPECT_TRUE(t == 1 && si.p.z == 1);
    EXPECT_TRUE(pbrt_curve_intersect_p(&curve, r, t, nullptr, nullptr, -1, 0));
    EXPECT_TRUE(!pbrt_curve_intersect_p(&curve, r, pbrt_next_float_down(t), nullptr, nullptr, -1, 0));
}

static void test_instance_point_bounds(void) {
    Vec3f p[] = {vec3(0,0,1), vec3(1,0,1), vec3(0,1,1), vec3(1,1,1)};
    i32 idx[] = {0,1,2, 1,3,2};
    PbrtTriangleMesh mesh = { .p = p, .indices = idx, .n_verts = 4, .n_tris = 2 };
    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &mesh, 10, -1, -1, -1, -1);
    PbrtBVH blas = {};
    EXPECT_TRUE(pbrt_bvh_build(&bb, &blas));
    pbrt_bvh_builder_destroy(&bb);
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float unit = 0x1p-50;
#else
    const Float unit = 0x1p-21f;
#endif
    // The exact inverse translation preserves the ray. The hit still carries position error.
    for (i32 i = 0; i <= 2; ++i) {
        Float s = i == 2 ? 2 : 1;
        Transform xf = i == 2 ? xf_scale(1,1,s) : xf_translate(vec3(0,0,i));
        PbrtBVHInstance inst = { .blas = &blas, .render_from_obj = xf,
                                 .material_override = -1, .area_light_override = -1 };
        pbrt_bvh_builder_init(&bb);
        pbrt_bvh_builder_add_instance(&bb, &inst);
        PbrtBVH tlas = {};
        EXPECT_TRUE(pbrt_bvh_build(&bb, &tlas));
        pbrt_bvh_builder_destroy(&bb);
        Ray r = ray_make(vec3(.25f, .25f, 2*s + (i == 1)), vec3(0,0,-s), 0, -1);
        SurfaceInteraction si = {};
        Float t = 0;
        EXPECT_TRUE(pbrt_bvh_intersect(&tlas, r, 8, nullptr, nullptr, 0, &si, &t));
        EXPECT_TRUE(t == 1);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tlas, r, t, nullptr, nullptr, 0));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&tlas, r, pbrt_next_float_down(t), nullptr, nullptr, 0));
        EXPECT_TRUE(si.p_err.z == (i == 1 ? 2.375f : 1.6875f) * s * unit);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tlas, r, 8, nullptr, nullptr, 0));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&tlas, r, .5f, nullptr, nullptr, 0));
        // Non-unit scale shifts both origins. Both shifts must be restored.
        inst.blas = &tlas;
        inst.render_from_obj = xf_scale(1,1,s);
        r.o.z *= s;
        r.d.z *= s;
        pbrt_bvh_builder_init(&bb);
        pbrt_bvh_builder_add_instance(&bb, &inst);
        PbrtBVH nested = {};
        EXPECT_TRUE(pbrt_bvh_build(&bb, &nested));
        pbrt_bvh_builder_destroy(&bb);
        EXPECT_TRUE(pbrt_bvh_intersect(&nested, r, 8, nullptr, nullptr, 0, &si, &t));
        EXPECT_TRUE(t == 1);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&nested, r, t, nullptr, nullptr, 0));
        Float before = pbrt_next_float_down(t);
        EXPECT_TRUE(pbrt_bvh_intersect(&nested, r, t, nullptr, nullptr, 0, &si, &t));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&nested, r, before, nullptr, nullptr, 0));
        EXPECT_TRUE(!pbrt_bvh_intersect(&nested, r, before, nullptr, nullptr, 0, &si, &t));
        pbrt_bvh_destroy(&nested);
        pbrt_bvh_destroy(&tlas);
    }
    pbrt_bvh_destroy(&blas);
}

static void check_tlas_blas_instancing(PbrtAccelMethod method) {
    /* 1 BLAS: Loop-subdivided unit cube (48 tris) */
    PbrtTriangleMesh cube = {};
    make_box_trimesh(vec3(-PBRT_F(0.5), -PBRT_F(0.5), -PBRT_F(0.5)), vec3(PBRT_F(0.5), PBRT_F(0.5), PBRT_F(0.5)), &cube);
    PbrtTriangleMesh blas_mesh = {};
    Transform id = xf_identity();
    EXPECT_TRUE(pbrt_loop_subdiv(&id, false, 1, cube.indices, cube.n_tris * 3,
                                 cube.p, cube.n_verts, &blas_mesh));
    pbrt_trimesh_destroy(&cube);

    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &blas_mesh, 10, -1, 1, 2, -1);
    PbrtBVH blas = {};
    EXPECT_TRUE(pbrt_bvh_build(&bb, &blas));
    pbrt_bvh_builder_destroy(&bb);

    /* 5 diverse instances in TLAS */
    PbrtBVHInstance insts[5] = {
        { .blas = &blas, .render_from_obj = xf_identity(),
          .material_override = -1, .area_light_override = -1,
          .medium_inside = 0, .medium_outside = 0, .has_medium_override = false },
        { .blas = &blas, .render_from_obj = xf_compose(xf_translate(vec3(PBRT_F(3.0), PBRT_F(0.0), PBRT_F(0.0))), xf_rotate_y(PBRT_F(45.0))),
          .material_override = 21, .area_light_override = 5,
          .medium_inside = 0, .medium_outside = 0, .has_medium_override = false },
        { .blas = &blas, .render_from_obj = xf_compose(xf_translate(vec3(-PBRT_F(3.0), PBRT_F(0.5), PBRT_F(0.0))), xf_scale(PBRT_F(2.0), PBRT_F(0.5), PBRT_F(1.5))),
          .material_override = 22, .area_light_override = -1,
          .medium_inside = 0, .medium_outside = 0, .has_medium_override = false },
        /* Handedness-swapping negative scale + medium override! */
        { .blas = &blas, .render_from_obj = xf_compose(xf_translate(vec3(PBRT_F(0.0), PBRT_F(3.0), PBRT_F(0.0))), xf_scale(-PBRT_F(1.2), PBRT_F(1.0), PBRT_F(1.0))),
          .material_override = 23, .area_light_override = -1,
          .medium_inside = 7, .medium_outside = 8, .has_medium_override = true },
        { .blas = &blas, .render_from_obj = xf_compose(xf_translate(vec3(PBRT_F(0.0), -PBRT_F(3.0), PBRT_F(1.0))),
                                                        xf_compose(xf_rotate_x(PBRT_F(35.0)), xf_scale(PBRT_F(1.3), PBRT_F(1.3), PBRT_F(0.8)))),
          .material_override = 24, .area_light_override = 9,
          .medium_inside = 0, .medium_outside = 0, .has_medium_override = false },
    };

    PbrtBVHBuilder tb;
    pbrt_bvh_builder_init(&tb);
    for (i32 i = 0; i < 5; ++i)
        pbrt_bvh_builder_add_instance(&tb, &insts[i]);
    tb.options = accel_options(method);
    PbrtBVH tlas = {};
    EXPECT_TRUE(pbrt_bvh_build(&tb, &tlas));
    EXPECT_EQ_I64(tlas.n_hot_instances, 5);
    pbrt_bvh_builder_destroy(&tb);

    PbrtRNG rng = pbrt_rng_make(777, 13);
    i32 mismatches = 0;
    i32 inst_hits[5] = {};

    for (i32 ri = 0; ri < 1000; ++ri) {
        i32 target_inst = ri % 5;
        Vec3f icenter = xf_point(&insts[target_inst].render_from_obj, vec3(0, 0, 0));
        Vec3f tgt = v3_add(icenter, vec3(
            cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(0.45), PBRT_F(0.45)),
            cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(0.45), PBRT_F(0.45)),
            cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(0.45), PBRT_F(0.45))));
        Vec3f orig = vec3(
            cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(7.0), PBRT_F(7.0)),
            cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(7.0), PBRT_F(7.0)),
            cf_lerp(pbrt_rng_f32(&rng), -PBRT_F(7.0), PBRT_F(7.0)));
        Ray ray = ray_make(orig, v3_norm(v3_sub(tgt, orig)), PBRT_F(0.0), -1);

        /* Brute-force across the 5 instances */
        bool h_bf = false;
        Float t_bf = PBRT_INF;
        SurfaceInteraction si_bf = {};
        i32 best_inst = -1;
        for (i32 k = 0; k < 5; ++k) {
            Ray oray = xf_inv_ray(&insts[k].render_from_obj, ray);
            SurfaceInteraction osi = {};
            Float ot = PBRT_F(0.0);
            if (pbrt_bvh_intersect(&blas, oray, t_bf, nullptr, nullptr, PBRT_F(0.5), &osi, &ot)) {
                t_bf = ot;
                si_bf = xf_surface_interaction(&insts[k].render_from_obj, &osi);
                if (insts[k].material_override >= 0) si_bf.material_id = insts[k].material_override;
                if (insts[k].area_light_override >= 0) si_bf.area_light_id = insts[k].area_light_override;
                if (insts[k].has_medium_override) {
                    si_bf.medium_inside  = insts[k].medium_inside;
                    si_bf.medium_outside = insts[k].medium_outside;
                }
                best_inst = k;
                h_bf = true;
            }
        }

        SurfaceInteraction si_tlas = {};
        Float t_tlas = PBRT_F(0.0);
        bool h_tlas = pbrt_bvh_intersect(&tlas, ray, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &si_tlas, &t_tlas);
        bool p_tlas = pbrt_bvh_intersect_p(&tlas, ray, PBRT_INF, nullptr, nullptr, PBRT_F(0.5));

        if (h_bf != h_tlas || h_bf != p_tlas) {
            ++mismatches;
            continue;
        }
        if (h_bf) {
            ++inst_hits[best_inst];
            if (cf_fabs(t_bf - t_tlas) > PBRT_F(1e-4) * (PBRT_F(1.0) + cf_fabs(t_bf)) ||
                si_bf.material_id != si_tlas.material_id ||
                si_bf.area_light_id != si_tlas.area_light_id ||
                si_bf.medium_inside != si_tlas.medium_inside ||
                si_bf.medium_outside != si_tlas.medium_outside ||
                v3_dist(si_bf.p, si_tlas.p) > PBRT_F(2e-4) ||
                v3_dot(si_bf.n, si_tlas.n) < PBRT_F(0.999)) {
                ++mismatches;
            }
            /* Verify outward normal on negative-scale instance (points away from center!) */
            if (best_inst == 3) {
                Vec3f from_c = v3_sub(si_tlas.p, vec3(PBRT_F(0.0), PBRT_F(3.0), PBRT_F(0.0)));
                EXPECT_TRUE(v3_dot(si_tlas.n, from_c) > PBRT_F(0.0));
                EXPECT_EQ_I64(si_tlas.medium_inside, 7);
                EXPECT_EQ_I64(si_tlas.medium_outside, 8);
            }
        }
    }

    EXPECT_EQ_I64(mismatches, 0);
    c_printf("    TLAS/BLAS (1000 rays): inst_hits=[%d, %d, %d, %d, %d] mismatches=%d\n",
             inst_hits[0], inst_hits[1], inst_hits[2], inst_hits[3], inst_hits[4], mismatches);
    for (i32 k = 0; k < 5; ++k) EXPECT_TRUE(inst_hits[k] > 50);

    pbrt_bvh_destroy(&tlas);
    pbrt_bvh_destroy(&blas);
    pbrt_trimesh_destroy(&blas_mesh);

    /* Edge cases: empty BVH, single-primitive root leaf, and >8 coincident-centroid MultiLeaf */
    {
        PbrtBVHBuilder eb;
        pbrt_bvh_builder_init(&eb);
        PbrtBVH empty_bvh = {};
        EXPECT_TRUE(pbrt_bvh_build(&eb, &empty_bvh));
        EXPECT_EQ_I64(empty_bvh.n_nodes, 0);
        Ray r0 = ray_make(vec3(0, 0, -5), vec3(0, 0, 1), PBRT_F(0.0), -1);
        EXPECT_TRUE(!pbrt_bvh_intersect(&empty_bvh, r0, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), nullptr, nullptr));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&empty_bvh, r0, PBRT_INF, nullptr, nullptr, PBRT_F(0.5)));
        pbrt_bvh_destroy(&empty_bvh);
        pbrt_bvh_builder_destroy(&eb);

        /* Single-triangle root-is-leaf */
        Vec3f p1[3] = { {-1, -1, 2}, {1, -1, 2}, {0, 1, 2} };
        i32 i1[3] = { 0, 1, 2 };
        PbrtTriangleMesh m1 = { .p = p1, .indices = i1, .n_verts = 3, .n_tris = 1 };
        PbrtBVHBuilder sb;
        pbrt_bvh_builder_init(&sb);
        pbrt_bvh_builder_add_trimesh(&sb, &m1, 5, -1, -1, -1, -1);
        PbrtBVH b1 = {};
        EXPECT_TRUE(pbrt_bvh_build(&sb, &b1));
        EXPECT_EQ_I64(b1.n_nodes, 1);
        Float th = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_bvh_intersect(&b1, r0, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), nullptr, &th));
        EXPECT_NEAR_F32(th, PBRT_F(7.0), PBRT_F(1e-5));
        EXPECT_TRUE(pbrt_bvh_intersect_p(&b1, r0, PBRT_INF, nullptr, nullptr, PBRT_F(0.5)));
        pbrt_bvh_destroy(&b1);
        pbrt_bvh_builder_destroy(&sb);

        /* 12 identical-centroid overlapping triangles -> forces TRI8_MULTI leaf */
        Vec3f pm[36];
        i32 im[36];
        for (i32 k = 0; k < 12; ++k) {
            Float s = PBRT_F(0.5) + PBRT_F(0.05) * (Float)k;
            pm[3 * k + 0] = vec3(-s, -s, PBRT_F(2.0));
            pm[3 * k + 1] = vec3( s, -s, PBRT_F(2.0));
            pm[3 * k + 2] = vec3( 0,  s, PBRT_F(2.0));
            im[3 * k + 0] = 3 * k + 0;
            im[3 * k + 1] = 3 * k + 1;
            im[3 * k + 2] = 3 * k + 2;
        }
        PbrtTriangleMesh mm = { .p = pm, .indices = im, .n_verts = 36, .n_tris = 12 };
        PbrtBVHBuilder mb;
        pbrt_bvh_builder_init(&mb);
        pbrt_bvh_builder_add_trimesh(&mb, &mm, 6, -1, -1, -1, -1);
        PbrtBVH bm = {};
        EXPECT_TRUE(pbrt_bvh_build(&mb, &bm));
        EXPECT_TRUE(bm.n_multi_leaves >= 1 && bm.n_tri8_blocks >= 2);
        SurfaceInteraction sim = {};
        EXPECT_TRUE(pbrt_bvh_intersect(&bm, r0, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &sim, &th));
        EXPECT_NEAR_F32(th, PBRT_F(7.0), PBRT_F(1e-5));
        EXPECT_EQ_I64(sim.material_id, 6);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&bm, r0, PBRT_INF, nullptr, nullptr, PBRT_F(0.5)));
        pbrt_bvh_destroy(&bm);
        pbrt_bvh_builder_destroy(&mb);
    }
}

static void test_tlas_blas_instancing(void) {
    check_tlas_blas_instancing(PBRT_ACCEL_HLBVH);
    check_tlas_blas_instancing(PBRT_ACCEL_SAH);
    check_tlas_blas_instancing(PBRT_ACCEL_KDTREE);
}

/* ============================================================================
 * 7. pbrt_bvh_probe_bssrdf (Multi-Layer Concentric Shells + BSSRDF Integration)
 * ============================================================================ */

static void check_shell_probe(PbrtBVHBSSRDFProbeCtx *ctx, Float y, Float z) {
    const Float expected[] = { -2, -1, 1, 2 };
    u32 seen = 0;
    for (i32 i = 0; i < 64; ++i) {
        BSSRDFProbeHit h = {};
        EXPECT_EQ_I64(pbrt_bvh_probe_bssrdf(ctx, vec3(-3, y, z), vec3(3, y, z),
                                           &h, pbrt_mix_bits(f32_to_u32((i + PBRT_F(0.5)) / 64))), 4);
        EXPECT_NEAR_F32(v3_len(h.n), 1, PBRT_F(1e-4));
        EXPECT_NEAR_F32(h.t, (h.p.x + 3) / 6, PBRT_F(1e-4));
        for (i32 j = 0; j < 4; ++j)
            if (cf_fabs(h.p.x - expected[j]) < PBRT_F(1e-4)) seen |= 1u << j;
    }
    EXPECT_EQ_I64(seen, 15);
}

static void test_bvh_probe_reservoir(void) {
    constexpr i32 N = 300;
    PbrtTriangleMesh layers[N];
    PbrtBVHBuilder builder;
    pbrt_bvh_builder_init(&builder);
    for (i32 i = 0; i < N; ++i) {
        make_grid_trimesh(1, 1, -10, -10, 10, 10, (i - 150) * PBRT_F(0.001), &layers[i]);
        pbrt_bvh_builder_add_trimesh(&builder, &layers[i], 7, -1, -1, -1, -1);
    }
    PbrtBVH bvh;
    EXPECT_TRUE(pbrt_bvh_build(&builder, &bvh));
    pbrt_bvh_builder_destroy(&builder);
    PbrtBVHBSSRDFProbeCtx ctx = { &bvh, 7, PBRT_F(0.75), nullptr, nullptr, PBRT_F(0.5) };
    TabulatedBSSRDF b;
    pbrt_bssrdf_init(&b, vec3(0, 0, 0), vec3(0, 0, 1), vec3(0, 0, 1), PBRT_F(1.3),
                     spec_splat(PBRT_F(0.15)), spec_splat(2), pbrt_bssrdf_table_get(0, PBRT_F(1.3)));
    // v4 WeightedReservoirSampler, seed = MixBits(FloatToBits(u)).
    // Every eligible surface consumes a draw, including the first one.
    const i32 expected[16] = {12, 264, 126, 207, 12, 292, 102, 299,
                              136, 24, 65, 296, 259, 109, 0, 239};
    for (i32 i = 0; i < 16; ++i) {
        BSSRDFProbeHit h;
        EXPECT_EQ_I64(pbrt_bvh_probe_bssrdf(&ctx, vec3(PBRT_F(0.25), 0, -1), vec3(PBRT_F(0.25), 0, 1),
                                            &h, pbrt_mix_bits(f32_to_u32((i + PBRT_F(0.5)) / 16))), N);
#ifndef PBRT_FLOAT_AS_DOUBLE
        EXPECT_NEAR_F32(h.p.z, (expected[i] - 150) * PBRT_F(0.001), PBRT_F(1e-5));
#else
        (void)expected;
        EXPECT_TRUE(h.p.z >= -0.1501 && h.p.z <= 0.1491);
#endif
    }
    PbrtSampler sampler;
    pbrt_sampler_init(&sampler, PBRT_SAMPLER_INDEPENDENT, 512, pt2i(1, 1), PBRT_RAND_FAST_OWEN, 42);
    pbrt_sampler_start_pixel(&sampler, (Point2i){0, 0}, 0, 0);
    i32 early = 0, late = 0;
    for (i32 i = 0; i < 512; ++i) {
        BSSRDFSample bs;
        EXPECT_TRUE(pbrt_bssrdf_sample_sp(&b, PBRT_F(0.5) + (i + PBRT_F(0.5)) / 1024, vec2(PBRT_F(0.3), PBRT_F(0.1)),
                                          &sampler, pbrt_bvh_probe_bssrdf, &ctx, &bs));
        if (!bs.valid) continue;
        if (bs.hit.p.z < -PBRT_F(0.1185)) ++early;
        if (bs.hit.p.z > PBRT_F(0.1055)) ++late;
        SampledSpectrum pdf = pbrt_bssrdf_pdf_sp(&b, bs.hit.p, bs.hit.n);
        EXPECT_TRUE(pdf[0] > 0);
        EXPECT_TRUE(bs.reservoir_pdf == PBRT_F(1.0) / N);
        for (i32 j = 0; j < 4; ++j)
            EXPECT_TRUE(bs.pdf[j] == pdf[j]);
    }
    /* The first 32 and final 44 surfaces have masses 32/300 and 44/300. */
    EXPECT_TRUE(early > 20 && early < 90);
    EXPECT_TRUE(late > 35 && late < 115);
    pbrt_bvh_destroy(&bvh);

    /* Regression: p1 lying on the hit plane within p_err must keep cur_d.z == 0
     * instead of reversing toward the plane and looping forever (sssdragon). */
    PbrtTriangleMesh plane;
    make_grid_trimesh(1, 1, -PBRT_F(10.0), -PBRT_F(10.0), PBRT_F(10.0), PBRT_F(10.0), -PBRT_F(3.2667014598846436), &plane);
    PbrtBVHBuilder pbuilder;
    pbrt_bvh_builder_init(&pbuilder);
    pbrt_bvh_builder_add_trimesh(&pbuilder, &plane, 7, -1, -1, -1, -1);
    PbrtBVH pbvh;
    EXPECT_TRUE(pbrt_bvh_build(&pbuilder, &pbvh));
    pbrt_bvh_builder_destroy(&pbuilder);
    PbrtBVHBSSRDFProbeCtx pctx = { &pbvh, 7, PBRT_F(0.0), nullptr, nullptr, PBRT_F(0.5) };
    BSSRDFProbeHit ph = {};
    Vec3f hp0 = vec3(-PBRT_F(3.2594363689422607), PBRT_F(3.2383816242218018), -PBRT_F(4.0));
    Vec3f hp1 = vec3(-PBRT_F(3.2594361305236816), PBRT_F(3.2383813858032227), -PBRT_F(3.2667014598846436));
    EXPECT_EQ_I64(pbrt_bvh_probe_bssrdf(&pctx, hp0, hp1, &ph, 12345), 1);
    pbrt_bvh_destroy(&pbvh);
    pbrt_trimesh_destroy(&plane);
    for (i32 i = 0; i < N; ++i) pbrt_trimesh_destroy(&layers[i]);
}

static void test_bvh_probe_bssrdf(void) {
    /* 7a. Concentric triangle-mesh boxes (mat=7) + interleaved occluder box (mat=99) */
    PbrtTriangleMesh outer_box = {}, mid_occluder = {}, inner_box = {};
    make_box_trimesh(vec3(-PBRT_F(2.0), -PBRT_F(2.0), -PBRT_F(2.0)), vec3(PBRT_F(2.0), PBRT_F(2.0), PBRT_F(2.0)), &outer_box);
    make_box_trimesh(vec3(-PBRT_F(1.5), -PBRT_F(1.5), -PBRT_F(1.5)), vec3(PBRT_F(1.5), PBRT_F(1.5), PBRT_F(1.5)), &mid_occluder);
    make_box_trimesh(vec3(-PBRT_F(1.0), -PBRT_F(1.0), -PBRT_F(1.0)), vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)), &inner_box);

    PbrtBVHBuilder b;
    pbrt_bvh_builder_init(&b);
    pbrt_bvh_builder_add_trimesh(&b, &outer_box,    7, -1, -1, -1, -1);
    pbrt_bvh_builder_add_trimesh(&b, &mid_occluder, 99, -1, -1, -1, -1);
    pbrt_bvh_builder_add_trimesh(&b, &inner_box,    7, -1, -1, -1, -1);

    PbrtBVH bvh = {};
    EXPECT_TRUE(pbrt_bvh_build(&b, &bvh));
    pbrt_bvh_builder_destroy(&b);

    PbrtBVHBSSRDFProbeCtx pctx = {
        .bvh                = &bvh,
        .target_material_id = 7,
        .time               = PBRT_F(0.0),
        .alpha_fn           = nullptr,
        .alpha_ctx          = nullptr,
        .alpha_u            = PBRT_F(0.5),
    };

    /* Probe straight across X from -3 to +3 (segment length 6) */
    check_shell_probe(&pctx, PBRT_F(0.1), PBRT_F(0.05));

    /* 7b. End-to-end TabulatedBSSRDF sample_sp integration using pbrt_bvh_probe_bssrdf! */
    const BSSRDFTable *tbl = pbrt_bssrdf_table_get(PBRT_F(0.0), PBRT_F(1.3));
    EXPECT_TRUE(tbl != nullptr);
    TabulatedBSSRDF bssrdf;
    SampledSpectrum sigma_a = spec_splat(PBRT_F(0.15));
    SampledSpectrum sigma_s = spec_splat(PBRT_F(2.0));
    pbrt_bssrdf_init(&bssrdf, vec3(PBRT_F(2.0), PBRT_F(0.1), PBRT_F(0.05)), vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)),
                     vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)), PBRT_F(1.3), sigma_a, sigma_s, tbl);

    PbrtRNG rng = pbrt_rng_make(808, 17);
    i32 valid_sp = 0;
    for (i32 i = 0; i < 64; ++i) {
        BSSRDFSample bs = {};
        Float u1 = pbrt_rng_f32(&rng);
        Vec2f u2 = vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng));
        if (pbrt_bssrdf_sample_sp(&bssrdf, u1, u2, nullptr, pbrt_bvh_probe_bssrdf, &pctx, &bs) && bs.valid) {
            EXPECT_TRUE(bs.pdf[0] > PBRT_F(0.0) && cf_isfinite(bs.pdf[0]));
            EXPECT_TRUE(bs.Sp[0] >= PBRT_F(0.0) && cf_isfinite(bs.Sp[0]));
            ++valid_sp;
        }
    }
    EXPECT_TRUE(valid_sp > 20);

    pbrt_bvh_destroy(&bvh);
    pbrt_trimesh_destroy(&outer_box);
    pbrt_trimesh_destroy(&mid_occluder);
    pbrt_trimesh_destroy(&inner_box);

    /* 7c. Multi-layer analytic concentric spheres (mat=7) + occluder sphere (mat=99) */
    {
        PbrtSphere s_out = pbrt_sphere_make(xf_identity(), false, PBRT_F(2.0), -PBRT_F(2.0), PBRT_F(2.0), PBRT_F(360.0));
        PbrtSphere s_mid = pbrt_sphere_make(xf_identity(), false, PBRT_F(1.5), -PBRT_F(1.5), PBRT_F(1.5), PBRT_F(360.0));
        PbrtSphere s_in  = pbrt_sphere_make(xf_identity(), false, PBRT_F(1.0), -PBRT_F(1.0), PBRT_F(1.0), PBRT_F(360.0));

        PbrtBVHBuilder bs;
        pbrt_bvh_builder_init(&bs);
        pbrt_bvh_builder_add_sphere(&bs, &s_out, 7, -1, -1, -1, -1);
        pbrt_bvh_builder_add_sphere(&bs, &s_mid, 99, -1, -1, -1, -1);
        pbrt_bvh_builder_add_sphere(&bs, &s_in,  7, -1, -1, -1, -1);
        PbrtBVH bvh_s = {};
        EXPECT_TRUE(pbrt_bvh_build(&bs, &bvh_s));
        pbrt_bvh_builder_destroy(&bs);

        PbrtBVHBSSRDFProbeCtx sctx = { &bvh_s, 7, PBRT_F(0.0), nullptr, nullptr, PBRT_F(0.5) };
        check_shell_probe(&sctx, PBRT_F(0.0), PBRT_F(0.0));

    pbrt_bvh_destroy(&bvh_s);
    }
}

/* ============================================================================
 * 8. Real Production Mesh Smoke + Parity + Speed Test (bistro & ganesha)
 * ============================================================================ */

static void bench_real_ply_mesh(const char *label, const char *path,
                                i32 n_verify_rays, i32 n_bench_rays) {
    f64 t0 = sys_time_sec();
    CTriQuadMesh tq = {};
    EXPECT_TRUE(c_ply_read(path, &tq));
    c_triquad_convert_to_only_triangles(&tq);
    Transform id = xf_identity();
    PbrtTriangleMesh mesh = {};
    EXPECT_TRUE(pbrt_trimesh_from_triquad(&tq, &id, false, &mesh));
    c_triquad_free(&tq);
    f64 t_load = sys_time_sec() - t0;

    PbrtBVHBuilder b;
    pbrt_bvh_builder_init(&b);
    pbrt_bvh_builder_add_trimesh(&b, &mesh, 1, -1, -1, -1, -1);

    f64 tb0 = sys_time_sec();
    PbrtBVH bvh = {};
    EXPECT_TRUE(pbrt_bvh_build(&b, &bvh));
    f64 t_build = sys_time_sec() - tb0;
    pbrt_bvh_builder_destroy(&b);

    Bounds3f wb = pbrt_bvh_bounds(&bvh);
    Vec3f center = v3_scale(v3_add(wb.pmin, wb.pmax), PBRT_F(0.5));
    Vec3f diag   = v3_sub(wb.pmax, wb.pmin);
    Float   rad    = PBRT_F(0.5) * v3_len(diag);
    EXPECT_TRUE(rad > PBRT_F(0.0) && cf_isfinite(rad));

    /* Parity check vs brute-force on random rays */
    PbrtRNG rng = pbrt_rng_make(909, 12345);
    i32 mismatches = 0;
    for (i32 ri = 0; ri < n_verify_rays; ++ri) {
        Vec3f dir_o = pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
        Vec3f orig  = v3_add(center, v3_scale(dir_o, rad * PBRT_F(1.8)));
        Vec3f tgt   = vec3(
            cf_lerp(pbrt_rng_f32(&rng), wb.pmin.x, wb.pmax.x),
            cf_lerp(pbrt_rng_f32(&rng), wb.pmin.y, wb.pmax.y),
            cf_lerp(pbrt_rng_f32(&rng), wb.pmin.z, wb.pmax.z));
        Ray ray = ray_make(orig, v3_norm(v3_sub(tgt, orig)), PBRT_F(0.0), -1);

        Float t_bf = PBRT_INF;
        bool h_bf = false;
        for (i32 ti = 0; ti < mesh.n_tris; ++ti) {
            PbrtTriHit th;
            i32 i0 = mesh.indices[3 * ti + 0];
            i32 i1 = mesh.indices[3 * ti + 1];
            i32 i2 = mesh.indices[3 * ti + 2];
            if (pbrt_intersect_triangle_raw(ray, t_bf, mesh.p[i0], mesh.p[i1], mesh.p[i2], &th)) {
                t_bf = th.t;
                h_bf = true;
            }
        }
        SurfaceInteraction si = {};
        Float t_bvh = PBRT_F(0.0);
        bool h_bvh = pbrt_bvh_intersect(&bvh, ray, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &si, &t_bvh);
        if (h_bf != h_bvh || (h_bf && cf_fabs(t_bf - t_bvh) > PBRT_F(1e-4) * (PBRT_F(1.0) + cf_fabs(t_bf)))) {
            ++mismatches;
        }
    }
    EXPECT_EQ_I64(mismatches, 0);

    /* Generate benchmark ray batch aimed at bounding box */
    Ray *rays = (Ray *)sys_alloc((usize)n_bench_rays * sizeof(Ray));
    for (i32 ri = 0; ri < n_bench_rays; ++ri) {
        Vec3f dir_o = pbrt_sample_uniform_sphere(vec2(pbrt_rng_f32(&rng), pbrt_rng_f32(&rng)));
        Vec3f orig  = v3_add(center, v3_scale(dir_o, rad * PBRT_F(1.8)));
        Vec3f tgt   = vec3(
            cf_lerp(pbrt_rng_f32(&rng), wb.pmin.x, wb.pmax.x),
            cf_lerp(pbrt_rng_f32(&rng), wb.pmin.y, wb.pmax.y),
            cf_lerp(pbrt_rng_f32(&rng), wb.pmin.z, wb.pmax.z));
        rays[ri] = ray_make(orig, v3_norm(v3_sub(tgt, orig)), PBRT_F(0.0), -1);
    }

    f64 tr0 = sys_time_sec();
    i32 hits = 0;
    Float t_sum = PBRT_F(0.0);
    for (i32 ri = 0; ri < n_bench_rays; ++ri) {
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        if (pbrt_bvh_intersect(&bvh, rays[ri], PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &si, &th)) {
            ++hits;
            t_sum += th;
        }
    }
    f64 t_trace = sys_time_sec() - tr0;
    f64 mrays_s = ((f64)n_bench_rays * 1e-6) / (t_trace > 1e-9 ? t_trace : 1e-9);
    EXPECT_TRUE(hits > 0 && cf_isfinite(t_sum));

    /* Also benchmark coherent 256x256 primary camera rays */
    constexpr i32 CW = 256, CH = 256;
    Vec3f cam_o = v3_add(center, vec3(PBRT_F(0.0), PBRT_F(0.0), -rad * PBRT_F(2.2)));
    f64 tc0 = sys_time_sec();
    i32 chits = 0;
    Float ct_sum = PBRT_F(0.0);
    for (i32 y = 0; y < CH; ++y) {
        Float fy = ((Float)y + PBRT_F(0.5)) / (Float)CH * PBRT_F(2.0) - PBRT_F(1.0);
        for (i32 x = 0; x < CW; ++x) {
            Float fx = ((Float)x + PBRT_F(0.5)) / (Float)CW * PBRT_F(2.0) - PBRT_F(1.0);
            Vec3f tgt = v3_add(center, vec3(fx * rad, fy * rad, PBRT_F(0.0)));
            Ray cr = ray_make(cam_o, v3_norm(v3_sub(tgt, cam_o)), PBRT_F(0.0), -1);
            SurfaceInteraction si;
            Float th = PBRT_F(0.0);
            if (pbrt_bvh_intersect(&bvh, cr, PBRT_INF, nullptr, nullptr, PBRT_F(0.5), &si, &th)) {
                ++chits;
                ct_sum += th;
            }
        }
    }
    f64 t_coh = sys_time_sec() - tc0;
    f64 coh_mrays = ((f64)(CW * CH) * 1e-6) / (t_coh > 1e-9 ? t_coh : 1e-9);
    EXPECT_TRUE(chits > 0 && cf_isfinite(ct_sum));

    c_printf("    %s: tris=%d nodes=%u tri8=%u (load=%.3fs build=%.3fs) rand=%dk %.2f MRays/s | coh=65k %.2f MRays/s (1T)\n",
             label, mesh.n_tris, bvh.n_nodes, bvh.n_tri8_blocks,
             t_load, t_build, n_bench_rays / 1000, mrays_s, coh_mrays);

    sys_free(rays);
    pbrt_bvh_destroy(&bvh);
    pbrt_trimesh_destroy(&mesh);
}

static void test_real_mesh_smoke_and_speed(void) {
    char bistro_path[512], ganesha_path[512];
    bool has_bistro  = test_scene_asset(bistro_path, sizeof(bistro_path),
                                       "bistro/geometry/mesh_00010.ply");
    bool has_ganesha = test_scene_asset(ganesha_path, sizeof(ganesha_path),
                                       "ganesha/geometry/ganesha.ply.gz");
    if (!has_bistro && !has_ganesha)
        return;
    sys_parallel_init(4);
    if (has_bistro)
        bench_real_ply_mesh("bistro/mesh_00010.ply", bistro_path, 200, 100000);
    if (has_ganesha)
        bench_real_ply_mesh("ganesha.ply.gz", ganesha_path, 30, 100000);
    sys_parallel_cleanup();
}

/* ============================================================================
 * Entry Point
 * ============================================================================ */

#ifdef PBRT_FLOAT_AS_DOUBLE
static void test_fp64_high_offset_precision(void) {
    /* Coordinates around 1e7 + 1e-4 lose the 1e-4 offset completely in FP32. */
    const Float base = 1.0e7;
    const Float off  = 1.0e-4;
    Vec3f pts[3] = {
        vec3(base - 1.0, base - 1.0, base + off),
        vec3(base + 2.0, base - 1.0, base + off),
        vec3(base - 1.0, base + 2.0, base + off),
    };
    i32 idx[3] = { 0, 1, 2 };
    PbrtTriangleMesh mesh = { .n_verts = 3, .n_tris = 1, .p = pts, .indices = idx };
    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &mesh, 0, -1, -1, -1, -1);
    PbrtBVH bvh;
    EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
    Ray r = ray_make(vec3(base, base, base - 1.0), vec3(0.0, 0.0, 1.0), 0.0, -1);
    SurfaceInteraction si;
    Float thit = 0.0;
    EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, 10.0, nullptr, nullptr, 0.0, &si, &thit));
    EXPECT_TRUE(c_fabs((thit - 1.0) - off) < 1e-8);
    EXPECT_TRUE(c_fabs((si.p.z - base) - off) < 1e-8);
    pbrt_bvh_destroy(&bvh);
    pbrt_bvh_builder_destroy(&bb);

    PbrtSphere sp = pbrt_sphere_make(xf_translate(vec3(base + off, base, base)), false, 0.5, -0.5, 0.5, 360.0);
    /* Shift slightly off the Z pole so Sphere::BasicIntersect does not nudge ph.x. */
    Ray rs = ray_make(vec3(base + off + 0.1, base + 0.05, base - 2.0), vec3(0.0, 0.0, 1.0), 0.0, -1);
    Float st = 0.0;
    SurfaceInteraction ssi;
    EXPECT_TRUE(pbrt_sphere_intersect(&sp, rs, 10.0, nullptr, nullptr, -1, 0.0, &ssi, &st));
    EXPECT_TRUE(c_fabs(st - (2.0 - c_sqrt(0.25 - 0.01 - 0.0025))) < 1e-8);
    EXPECT_TRUE(c_fabs((ssi.p.x - base) - (off + 0.1)) < 1e-8);
    EXPECT_TRUE(c_fabs((ssi.p.y - base) - 0.05) < 1e-8);
}
#endif

static void check_cwbvh8_subnormal_slabs(PbrtAccelMethod method) {
    // A nonzero direction whose reciprocal overflows crosses x=0 at t=1.
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float delta = 0x1p-1026;
#else
    const Float delta = 0x1p-130f;
#endif
    Vec3f points[] = { vec3(0, 2, -1), vec3(1, 2, 0), vec3(0, 2, 1) };
    i32 indices[] = { 0, 1, 2 };
    PbrtTriangleMesh mesh = { .n_verts = 3, .n_tris = 1, .p = points, .indices = indices };
    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &mesh, 7, -1, -1, -1, -1);
    bb.options = accel_options(method);
    PbrtBVH bvh;
    EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
    const struct { i32 origin, direction; bool hits; } cases[] = {
        { -1, 1, true }, { 1, -1, false }, { 3, -1, true },
        { 0, 1, true }, { 0, -1, false }, { 0, 0, true }, { -1, 0, false }
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        Ray r = ray_make(vec3(cases[i].origin * delta, 0, 0),
                         vec3(cases[i].direction * delta, 1, 0), 0, -1);
        Float t = 0;
        EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, r, 2, nullptr, nullptr, 0) == cases[i].hits);
        EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, 2, nullptr, nullptr, 0, nullptr, &t) == cases[i].hits);
        if (cases[i].hits) EXPECT_TRUE(t == 2);
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&bvh, r, 1, nullptr, nullptr, 0));
    }
    pbrt_bvh_destroy(&bvh);
    pbrt_bvh_builder_destroy(&bb);
}

static void test_cwbvh8_subnormal_slabs(void) {
    check_cwbvh8_subnormal_slabs(PBRT_ACCEL_SAH);
    check_cwbvh8_subnormal_slabs(PBRT_ACCEL_KDTREE);
}

static void test_cwbvh8_slab_cancellation(void) {
    /* 10 triangles spanning [-10000, 0] in X with a target quad at y = 0, x in [-1, 0].
     * Rays starting just inside bmax.x with dx > 0 must never be dropped by slab cancellation. */
    Vec3f pts[30];
    i32 idx[30];
    i32 nv = 0;
    pts[nv++] = vec3(-PBRT_F(1.0), PBRT_F(0.0), -PBRT_F(1.0));
    pts[nv++] = vec3( PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(1.0));
    pts[nv++] = vec3( PBRT_F(0.0), PBRT_F(0.0),  PBRT_F(1.0));
    pts[nv++] = vec3(-PBRT_F(1.0), PBRT_F(0.0), -PBRT_F(1.0));
    pts[nv++] = vec3( PBRT_F(0.0), PBRT_F(0.0),  PBRT_F(1.0));
    pts[nv++] = vec3(-PBRT_F(1.0), PBRT_F(0.0),  PBRT_F(1.0));
    for (i32 i = 0; i < 8; ++i) {
        Float y = (Float)(i * 4);
        pts[nv++] = vec3(-PBRT_F(10000.0), y, -PBRT_F(1.0));
        pts[nv++] = vec3(-PBRT_F(9999.0),  y, -PBRT_F(1.0));
        pts[nv++] = vec3(-PBRT_F(10000.0), y + PBRT_F(1.0), PBRT_F(1.0));
    }
    for (i32 i = 0; i < 30; ++i)
        idx[i] = i;
    PbrtTriangleMesh mesh = { .n_verts = 30, .n_tris = 10, .p = pts, .indices = idx };
    PbrtBVHBuilder bb;
    pbrt_bvh_builder_init(&bb);
    pbrt_bvh_builder_add_trimesh(&bb, &mesh, 0, -1, -1, -1, -1);
    PbrtBVH bvh;
    EXPECT_TRUE(pbrt_bvh_build(&bb, &bvh));
    const Float dxs[] = { PBRT_F(1e-7), PBRT_F(1e-6), PBRT_F(1e-5), PBRT_F(1e-4), PBRT_F(1e-3) };
    for (i32 i = 0; i < 5; ++i) {
        Float dx = dxs[i];
        Ray r = ray_make(vec3(-PBRT_F(2.5) * dx, -PBRT_F(2.0), PBRT_F(0.25)),
                         vec3(dx, PBRT_F(1.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
        SurfaceInteraction si;
        Float th = PBRT_F(0.0);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, r, PBRT_INF, nullptr, nullptr, PBRT_F(0.0)));
        EXPECT_TRUE(pbrt_bvh_intersect(&bvh, r, PBRT_INF, nullptr, nullptr, PBRT_F(0.0), &si, &th));
    }
    Ray axial = ray_make(vec3(PBRT_F(0.0), -PBRT_F(2.0), PBRT_F(0.25)),
                         vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)), PBRT_F(0.0), -1);
    SurfaceInteraction si;
    Float th = PBRT_F(0.0);
    EXPECT_TRUE(pbrt_bvh_intersect_p(&bvh, axial, PBRT_INF, nullptr, nullptr, PBRT_F(0.0)));
    EXPECT_TRUE(pbrt_bvh_intersect(&bvh, axial, PBRT_INF, nullptr, nullptr, PBRT_F(0.0), &si, &th));
    pbrt_bvh_destroy(&bvh);
    pbrt_bvh_builder_destroy(&bb);
}

static void test_iss49_disk_and_transform(void) {
    /* 1. Disk NaN ray rejected */
    PbrtDisk d = pbrt_disk_make(xf_identity(), false, PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0), PBRT_F(360.0));
    Float qnan = PBRT_F(0.0) / PBRT_F(0.0);
    SurfaceInteraction si;
    Float th = PBRT_F(0.0);
    Ray r1 = ray_make(vec3(qnan, 0, 1), vec3(0, 0, -1), 0, -1);
    EXPECT_TRUE(!pbrt_disk_intersect(&d, r1, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
    Ray r2 = ray_make(vec3(0, 0, 1), vec3(0, 0, qnan), 0, -1);
    EXPECT_TRUE(!pbrt_disk_intersect(&d, r2, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));
    Ray r3 = ray_make(vec3(0, 0, 1), vec3(0, 0, -1), 0, -1);
    EXPECT_TRUE(pbrt_disk_intersect(&d, r3, PBRT_INF, nullptr, nullptr, -1, PBRT_F(0.5), &si, &th));

    /* 2. xf_inv_ray_tmax includes |mInv[i][3]| in exact origin error bound */
    Transform t = xf_translate(vec3(PBRT_F(1e6), -PBRT_F(2e6), PBRT_F(3e6)));
    Ray r_orig = ray_make(vec3(PBRT_F(1.0), PBRT_F(2.0), PBRT_F(3.0)), vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)), 0, -1);
    Float tmax = PBRT_F(100.0);
    (void)xf_inv_ray_tmax(&t, r_orig, &tmax);
    /* Without |m[i][3]|, ex would be gamma(3) * |1.0| ~ 1.8e-7; with it, dt includes gamma(3) * 1e6. */
    EXPECT_TRUE(tmax < PBRT_F(100.0) - pbrt_gamma(3) * PBRT_F(1e5));
}

static void test_quadric_area_density_limits(void) {
    Transform xf = xf_translate(vec3(1, -2, 3));
    PbrtSphere sphere = pbrt_sphere_make(xf, false, 2, 1, -3, 180);
    PbrtCylinder cylinder = pbrt_cylinder_make(xf, true, 3, 2, -2, 90);
    PbrtDisk disk = pbrt_disk_make(xf, true, 1, 3, 1, 180);
    Vec2f u = vec2(0.5, 0.25);
    PbrtShapeSample s = pbrt_sphere_sample(&sphere, u);
    PbrtShapeSample c = pbrt_cylinder_sample(&cylinder, u);
    PbrtShapeSample d = pbrt_disk_sample(&disk, vec2(0.75, 0.5));
    EXPECT_TRUE(s.valid && c.valid && d.valid);
    EXPECT_TRUE(s.pdf == pbrt_sphere_pdf(&sphere));
    EXPECT_TRUE(c.pdf == pbrt_cylinder_pdf(&cylinder));
    EXPECT_TRUE(d.pdf == pbrt_disk_pdf(&disk));
    EXPECT_NEAR_F64(s.pdf * 6 * PBRT_PI, 1, 1e-6);
    EXPECT_NEAR_F64(c.pdf * 6 * PBRT_PI, 1, 1e-6);
    EXPECT_NEAR_F64(d.pdf * 4 * PBRT_PI, 1, 1e-6);
    const Float xy = cf_sqrt(PBRT_F(15.0) / 8);
    EXPECT_NEAR_F64(v3_dist(s.p, vec3(1 + xy, -2 + xy, 2.5)), 0, 1e-6);
    EXPECT_NEAR_F64(s.uv.x, 0.25, 1e-6);
    EXPECT_NEAR_F64(s.uv.y, 0.6293540651172504, 1e-6);
    EXPECT_NEAR_F64(v3_dot(c.n, v3_sub(c.p, vec3(1, -2, 3))), -3, 1e-6);
    EXPECT_TRUE(c.uv.x == 0.25 && c.uv.y == 0.5);
    EXPECT_NEAR_F64(v3_dist(d.p, vec3(1, -2 + cf_sqrt(7), 4)), 0, 1e-6);
    EXPECT_TRUE(d.n.z == -1 && d.uv.x == 0.5);
    EXPECT_NEAR_F64(d.uv.y, (3 - cf_sqrt(7)) / 2, 1e-6);

    sphere = pbrt_sphere_make(xf, false, 1, -1, 1, -10);
    cylinder = pbrt_cylinder_make(xf, false, 1, 2, 2, 360);
    disk = pbrt_disk_make(xf, false, 0, 1, 1, 360);
    EXPECT_TRUE(pbrt_sphere_pdf(&sphere) == 0 && !pbrt_sphere_sample(&sphere, u).valid);
    EXPECT_TRUE(pbrt_cylinder_pdf(&cylinder) == 0 && !pbrt_cylinder_sample(&cylinder, u).valid);
    EXPECT_TRUE(pbrt_disk_pdf(&disk) == 0 && !pbrt_disk_sample(&disk, u).valid);
}

static void test_surface_sampling_context_and_rotation(void) {
    SurfaceInteraction si = {
        .p = vec3(1, 2, 3), .p_err = vec3(0, 0, 0.125), .time = 0.75,
        .n = vec3(0, 0, 1), .shading.n = vec3(0, 1, 0),
    };
    PbrtShapeSampleContext ctx = pbrt_ssc_from_si(&si);
    EXPECT_TRUE(ctx.n.z == 1 && ctx.ns.y == 1 && ctx.p_err.z == 0.125);
    for (i32 side = -1; side <= 1; side += 2) {
        Ray r = pbrt_ssc_spawn_ray(&ctx, vec3(0, 0, (Float)side));
        EXPECT_TRUE(r.o.x == 1 && r.o.y == 2 && (r.o.z - 3) * (Float)side > 0.125);
        EXPECT_TRUE(r.d.z == (Float)side && r.time == 0.75 && r.medium_id == -1);
    }

    Vec3f x = vec3(1, 0, 0), y = vec3(0, 1, 0), z = vec3(0, 0, 1);
    const Vec3f from[] = {x, x, y, z, v3_norm(vec3(2, -1, 3))};
    const Vec3f to[] = {x, y, z, v3_neg(z), v3_norm(vec3(-3, 1, 2))};
    for (usize i = 0; i < sizeof(from) / sizeof(from[0]); ++i) {
        Transform rot = pbrt_xf_rotate_from_to(from[i], to[i]);
        EXPECT_NEAR_F64(v3_dist(xf_vec(&rot, from[i]), to[i]), 0, 1e-6);
        EXPECT_NEAR_F64(v3_dist(xf_inv_vec(&rot, to[i]), from[i]), 0, 1e-6);
        Vec3f cross = v3_cross(xf_vec(&rot, x), xf_vec(&rot, y));
        EXPECT_NEAR_F64(v3_dist(cross, xf_vec(&rot, z)), 0, 1e-6);
    }
}

static void test_curve_area_and_subdivision(void) {
    Vec3f line[4] = {{0, 0, 0}, {1, 0, 0}, {2, 0, 0}, {3, 0, 0}};
    PbrtCurve parent = pbrt_curve_make(line, 0.25, 0.75, PBRT_CURVE_FLAT, nullptr, 0, 1, 2, false, false);
    EXPECT_TRUE(pbrt_curve_area(&parent) == 1.5);
    Float sum = 0;
    for (u32 i = 0; i < 4; ++i) {
        PbrtCurve part;
        pbrt_curve_extract_subseg(&parent, i, &part);
        Float area = pbrt_curve_area(&part);
        EXPECT_TRUE(area == (Float)(15 + 6 * i) / 64);
        sum += area;
    }
    EXPECT_TRUE(sum == pbrt_curve_area(&parent));

    // The midpoint of this arch is (0, 1.5, 2), far from the unsplit chord.
    Vec3f arch[4] = {{-3, 0, 2}, {-1, 2, 2}, {1, 2, 2}, {3, 0, 2}};
    PbrtCurve bent = pbrt_curve_make(arch, 0.125, 0.125, PBRT_CURVE_FLAT, nullptr, 0, 1, 0, false, false);
    Ray ray = ray_make(vec3(0, 1.5, 0), vec3(0, 0, 1), 0, -1);
    SurfaceInteraction hit = {};
    Float distance = 0;
    EXPECT_TRUE(pbrt_curve_intersect(&bent, ray, 3, nullptr, nullptr, -1, 0, &hit, &distance));
    EXPECT_NEAR_F64(distance, 2, 1e-6);
    EXPECT_NEAR_F64(hit.uv.x, 0.5, 1e-6);
    EXPECT_NEAR_F64(hit.dpdu.x, 6, 1e-6);
    ray.o.y = 0;
    EXPECT_TRUE(!pbrt_curve_intersect_p(&bent, ray, 3, nullptr, nullptr, -1, 0));
}

static void test_degenerate_triangles_and_probe_callbacks(void) {
    // Both triangles have the same bounds. The first is a line passing through the ray.
    Vec3f points[] = {{-1,-1,1}, {0,0,1}, {1,1,1}, {-1,-1,1}, {1,-1,1}, {0,1,1}};
    i32 indices[] = {0, 1, 2, 3, 4, 5}, faces[] = {11, 22};
    PbrtTriangleMesh mesh = {
        .p = points, .indices = indices, .face_indices = faces, .n_verts = 6, .n_tris = 2,
    };
    const PbrtAccelMethod methods[] = {PBRT_ACCEL_SAH, PBRT_ACCEL_KDTREE};
    for (i32 i = 0; i < 2; ++i) {
        PbrtBVHBuilder builder;
        pbrt_bvh_builder_init(&builder);
        builder.options = accel_options(methods[i]);
        pbrt_bvh_builder_add_trimesh(&builder, &mesh, 7, -1, -1, -1, -1);
        PbrtBVH tree = {};
        EXPECT_TRUE(pbrt_bvh_build(&builder, &tree));

        Ray ray = ray_make(vec3(0, 0, 0), vec3(0, 0, 1), 0.5, -1);
        SurfaceInteraction si = {};
        Float distance = 0;
        EXPECT_TRUE(pbrt_bvh_intersect(&tree, ray, 2, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(si.face_index == 22 && si.material_id == 7 && distance == 1);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tree, ray, 2, nullptr, nullptr, 0));
        ray.o = vec3(0.75, 0.75, 0);
        EXPECT_TRUE(!pbrt_bvh_intersect(&tree, ray, 2, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&tree, ray, 2, nullptr, nullptr, 0));

        PbrtBVHBSSRDFProbeCtx ctx = { .bvh = &tree, .target_material_id = 7, .time = 0.5 };
        BSSRDFProbeHit hit = {};
        Vec3f start = vec3(0, 0, 0), end = vec3(0, 0, 4);
        EXPECT_TRUE(pbrt_bvh_probe_bssrdf(&ctx, start, end, &hit, 9) == 1);
        EXPECT_TRUE(hit.p.z == 1 && hit.n.z == 1 && hit.t == 0.25);
        EXPECT_TRUE(pbrt_bvh_probe_bssrdf(&ctx, end, start, &hit, 9) == 1);
        EXPECT_TRUE(hit.p.z == 1 && hit.t == 0.75);
        EXPECT_TRUE(pbrt_bvh_probe_bssrdf(&ctx, start, start, &hit, 9) == 0);
        ctx.target_material_id = 8;
        EXPECT_TRUE(pbrt_bvh_probe_bssrdf(&ctx, start, end, &hit, 9) == 0);
        pbrt_bvh_destroy(&tree);
        pbrt_bvh_builder_destroy(&builder);
    }
}

static void test_rotated_centroids_and_coincident_edges(void) {
    // Moving the smallest entry to the end exhausts the median-of-three depth
    // budget before the middle is reached. Exercise the heap fallback naturally.
    PrimitiveKey centroids[128], edges[128];
    for (u32 i = 0; i < 128; ++i) {
        u32 rank = (i + 1) % 128;
        centroids[i] = (PrimitiveKey){(Float)rank, i, false};
        edges[i] = (PrimitiveKey){(Float)(rank / 2), i, (rank & 1) != 0};
    }
    key_select(centroids, 128, 64);
    EXPECT_TRUE(centroids[64].value == 64 && centroids[64].index == 63);
    bool seen[128] = {};
    for (u32 i = 0; i < 128; ++i) {
        PrimitiveKey k = centroids[i];
        EXPECT_TRUE(k.index < 128 && !seen[k.index]);
        if (k.index >= 128) continue;
        seen[k.index] = true;
        EXPECT_TRUE(k.value == (Float)((k.index + 1) % 128));
        EXPECT_TRUE(i < 64 ? k.value < 64 : k.value >= 64);
    }
    key_sort(edges, 128);
    for (u32 i = 0; i < 128; ++i) {
        EXPECT_TRUE(edges[i].value == (Float)(i / 2));
        EXPECT_TRUE(edges[i].end == ((i & 1) != 0));
        EXPECT_TRUE(edges[i].index == (i + 127) % 128);
    }
}

static void test_bvh_pending_hit_survives_stack_growth(void) {
    Vec3f points[] = {{-1,-1,261}, {1,-1,261}, {0,1,261}};
    i32 indices[] = {0, 1, 2}, faces[] = {17};
    PbrtTriangleMesh mesh = {
        .p = points, .indices = indices, .face_indices = faces, .n_verts = 3, .n_tris = 1,
    };
    PbrtBVHBuilder builder;
    pbrt_bvh_builder_init(&builder);
    pbrt_bvh_builder_add_trimesh(&builder, &mesh, 7, -1, -1, -1, -1);
    PbrtBVH leaf = {};
    bool ok = pbrt_bvh_build(&builder, &leaf);
    EXPECT_TRUE(ok && leaf.n_nodes == 1 && leaf.root_leaf_only);
    // Visit overlapping empty subtrees first. The oldest pending sibling holds
    // the only triangle and must survive growth from 128 to 256 to 512 entries.
    constexpr u32 depth = 260;
    PbrtCWBVH8Node *nodes = sys_alloc_aligned((depth + 2) * sizeof(*nodes), 64);
    EXPECT_TRUE(nodes != nullptr);
    if (ok && leaf.n_nodes == 1 && nodes) {
        memset(nodes, 0, (depth + 2) * sizeof(*nodes));
        nodes[depth + 1] = leaf.nodes[0];
        for (u32 i = 0; i < depth; ++i) {
            PbrtCWBVH8Node *n = &nodes[i];
            n->valid_mask = n->imask = 3;
#ifndef PBRT_FLOAT_AS_DOUBLE
            n->p[0] = n->p[1] = -1;
            n->e[0] = n->e[1] = 127;
            n->e[2] = 128;
#endif
            for (int j = 0; j < 2; ++j) {
                n->leaf_kind[j] = PBRT_LEAF_INTERIOR;
#ifdef PBRT_FLOAT_AS_DOUBLE
                n->bmin_x[j] = n->bmin_y[j] = -1;
                n->bmax_x[j] = n->bmax_y[j] = 1;
                n->bmax_z[j] = 262;
#else
                n->qmax_x[j] = n->qmax_y[j] = 2;
                n->qmax_z[j] = 131;
#endif
            }
            n->leaf_idx[0] = i + 1;
            n->leaf_idx[1] = i == 0 ? depth + 1 : depth;
        }
        PbrtBVH deep = leaf;
        deep.nodes = nodes;
        deep.n_nodes = depth + 2;
        deep.root_leaf_only = false;
        deep.world_bounds = (Bounds3f){vec3(-1, -1, 0), vec3(1, 1, 262)};
        SurfaceInteraction si = {};
        Float distance = 0;
        Ray ray = ray_make(vec3(0, 0, -1), vec3(0, 0, 1), 0, -1);
        EXPECT_TRUE(pbrt_bvh_intersect(&deep, ray, 263, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(distance == 262 && si.material_id == 7 && si.face_index == 17);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&deep, ray, 263, nullptr, nullptr, 0));
        EXPECT_TRUE(!pbrt_bvh_intersect(&deep, ray, 261, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&deep, ray, 261, nullptr, nullptr, 0));
        ray.d = vec3(PBRT_F(0.001953125), PBRT_F(0.001953125), 1);
        EXPECT_TRUE(!pbrt_bvh_intersect(&deep, ray, 263, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&deep, ray, 263, nullptr, nullptr, 0));
    }
    sys_free(nodes);
    pbrt_bvh_destroy(&leaf);
    pbrt_bvh_builder_destroy(&builder);
}

static void test_clipped_quadric_samples_and_pdf(void) {
    const Vec3f center = vec3(2, -3, 4);
    const Transform xf = xf_translate(center);
    const Vec3f x = vec3(1, 0, 0), z = vec3(0, 0, 1);
    PbrtSphere band = pbrt_sphere_make(xf, true, 1, -0.5, 0.5, 90);
    PbrtDisk disk = pbrt_disk_make(xf, false, 0, 3, 1, 90);
    PbrtShapeSampleContext inside = { .p = center, .time = 0.25 };
    PbrtShapeSampleContext above = { .p = v3_add(center, v3_scale(z, 3)), .time = 0.5 };
    for (int i = 0; i < 8; ++i) {
        for (int j = 0; j < 8; ++j) {
            Vec2f u = vec2((i + PBRT_F(0.5)) / 8, (j + PBRT_F(0.5)) / 8);
            PbrtShapeSample s = pbrt_sphere_sample_from_ctx(&band, &inside, u);
            EXPECT_TRUE(s.valid && s.time == inside.time);
            Vec3f q = v3_sub(s.p, center);
            EXPECT_TRUE(q.x > 0 && q.y > 0);
            EXPECT_NEAR_F64(q.z, 0.5 - u.x, 1e-6);
            EXPECT_NEAR_F64(v3_dot(q, s.n), -1, 1e-6);
            EXPECT_NEAR_F64(s.uv.x, u.y, 1e-6);
            EXPECT_NEAR_F64(s.pdf, 2 / PBRT_PI, 2e-6);
            EXPECT_NEAR_F64(pbrt_sphere_pdf_from_ctx(&band, &inside, v3_norm(q)), s.pdf, 2e-6);
            PbrtShapeSample d = pbrt_disk_sample_from_ctx(&disk, &above, u);
            EXPECT_TRUE(d.valid && d.time == above.time);
            Vec3f p = v3_sub(d.p, center);
            EXPECT_TRUE(p.x > 0 && p.y > 0 && p.z == 0);
            EXPECT_NEAR_F64(v3_len_sq(p), 1 + 8 * u.x, 5e-6);
            EXPECT_NEAR_F64(d.uv.x, u.y, 1e-6);
            Vec3f wi = v3_norm(v3_sub(d.p, above.p));
            EXPECT_NEAR_F64(pbrt_disk_pdf_from_ctx(&disk, &above, wi), d.pdf, 1e-5);
        }
    }
    EXPECT_TRUE(pbrt_disk_pdf_from_ctx(&disk, &above, v3_neg(z)) == 0);
    EXPECT_TRUE(pbrt_sphere_pdf_from_ctx(&band, &inside, v3_neg(x)) == 0);

    // The axial proposal hits the far root on a quarter sphere, the
    // near root on a full turn, and neither root when seen from above.
    PbrtShapeSampleContext side = { .p = v3_sub(center, v3_scale(x, 3)), .time = 0.75 };
    const Vec2f axis = vec2(0, 0.375);
    const Float cone = 1 / (2 * PBRT_PI * (1 - cf_sqrt(PBRT_F(8.0) / 9)));
    PbrtShapeSample back = pbrt_sphere_sample_from_ctx(&band, &side, axis);
    EXPECT_TRUE(back.valid && back.time == side.time);
    EXPECT_NEAR_F64(v3_dist(back.p, v3_add(center, x)), 0, 1e-6);
    EXPECT_NEAR_F64(back.n.x, -1, 1e-6);
    EXPECT_NEAR_F64(back.uv.y, 0.5, 1e-6);
    EXPECT_NEAR_F64(back.pdf, cone, 1e-5);
    EXPECT_NEAR_F64(pbrt_sphere_pdf_from_ctx(&band, &side, x), back.pdf, 1e-5);
    EXPECT_TRUE(!pbrt_sphere_sample_from_ctx(&band, &above, axis).valid);
    EXPECT_TRUE(pbrt_sphere_pdf_from_ctx(&band, &above, v3_neg(z)) == 0);
    EXPECT_TRUE(pbrt_sphere_pdf_from_ctx(&band, &side, v3_neg(x)) == 0);
    PbrtSphere belt = pbrt_sphere_make(xf, false, 1, -0.5, 0.5, 360);
    PbrtShapeSample front = pbrt_sphere_sample_from_ctx(&belt, &side, axis);
    EXPECT_TRUE(front.valid);
    EXPECT_NEAR_F64(v3_dist(front.p, v3_sub(center, x)), 0, 1e-6);
    EXPECT_NEAR_F64(front.pdf, cone, 1e-5);

    PbrtSphere cap = pbrt_sphere_make(xf, false, 1, 0, 1, 90);
    PbrtDisk sector = pbrt_disk_make(xf, false, 0, 1, 0, 90);
    PbrtShapeSample pole = pbrt_sphere_sample(&cap, axis), origin = pbrt_disk_sample(&sector, axis);
    EXPECT_TRUE(pole.valid && pole.uv.x == 0 && pole.uv.y == 1);
    EXPECT_TRUE(origin.valid && origin.uv.x == 0 && origin.uv.y == 1);
    PbrtSphere empty = pbrt_sphere_make(xf, false, 1, 0, 0, 360);
    PbrtDisk ring = pbrt_disk_make(xf, false, 0, 1, 1, 360);
    EXPECT_TRUE(!pbrt_sphere_sample_from_ctx(&empty, &side, axis).valid);
    EXPECT_TRUE(pbrt_sphere_pdf_from_ctx(&empty, &side, x) == 0);
    EXPECT_TRUE(!pbrt_disk_sample_from_ctx(&ring, &above, axis).valid);
    EXPECT_TRUE(pbrt_disk_pdf_from_ctx(&ring, &above, v3_norm(vec3(1, 0, -3))) == 0);
}

static void test_clipped_sphere_surface_and_displaced_origins(void) {
    PbrtSphere band = pbrt_sphere_make(xf_identity(), false, 1, -0.5, 0.5, 180);
    PbrtShapeSampleContext surface = { .p = vec3(1, 0, 0), .time = 0.5 };
    EXPECT_TRUE(!pbrt_sphere_sample_from_ctx(&band, &surface, vec2(0.5, 0)).valid);
    EXPECT_TRUE(pbrt_sphere_pdf_from_ctx(&band, &surface, vec3(1, 0, 0)) == 0);
    PbrtShapeSample across = pbrt_sphere_sample_from_ctx(&band, &surface, vec2(0.5, 0.5));
    EXPECT_TRUE(across.valid);
    EXPECT_NEAR_F64(across.pdf, 2 * cf_sqrt(2) / PBRT_PI, 1e-6);
    EXPECT_NEAR_F64(pbrt_sphere_pdf_from_ctx(&band, &surface, v3_norm(vec3(-1, 1, 0))), across.pdf, 2e-6);

    PbrtShapeSampleContext ctx = { .p = vec3(0, -3, 0), .p_err = vec3(0.125, 0, 0),
                                   .n = vec3(1, 0, 0), .time = 0.375 };
    PbrtShapeSample shifted = pbrt_sphere_sample_from_ctx(&band, &ctx, vec2(0, 0.25));
    EXPECT_TRUE(shifted.valid && shifted.time == ctx.time);
    EXPECT_NEAR_F64(shifted.p.x, 0.125, 2e-6);
    EXPECT_NEAR_F64(shifted.p.y, cf_sqrt(1 - PBRT_F(0.125) * PBRT_F(0.125)), 2e-6);
    EXPECT_NEAR_F64(pbrt_sphere_pdf_from_ctx(&band, &ctx, vec3(0, 1, 0)), shifted.pdf, 2e-6);

    // Compare a grid of proposals with independent intersection queries.
    Transform xf = xf_translate(vec3(2, -3, 4));
    band = pbrt_sphere_make(xf, true, 1, -0.5, 0.5, 180);
    PbrtSphere full = pbrt_sphere_make(xf, true, 1, -1, 1, 360);
    ctx = (PbrtShapeSampleContext){ .p = vec3(2, -6, 4), .time = 0.625 };
    int accepted = 0;
    for (int i = 0; i < 256; ++i) {
        Vec2f u = vec2((i % 16 + PBRT_F(0.5)) / 16, (i / 16 + PBRT_F(0.5)) / 16);
        PbrtShapeSample proposal = pbrt_sphere_sample_from_ctx(&full, &ctx, u);
        PbrtShapeSample sample = pbrt_sphere_sample_from_ctx(&band, &ctx, u);
        EXPECT_TRUE(proposal.valid);
        Vec3f wi = v3_norm(v3_sub(proposal.p, ctx.p));
        SurfaceInteraction si;
        bool hit = pbrt_sphere_intersect(&band, pbrt_ssc_spawn_ray(&ctx, wi), PBRT_INF,
                                         nullptr, nullptr, -1, 0, &si, nullptr);
        Float pdf = pbrt_sphere_pdf_from_ctx(&band, &ctx, wi);
        EXPECT_TRUE(sample.valid == hit);
        if (!hit) {
            EXPECT_TRUE(pdf == 0);
            continue;
        }
        ++accepted;
        EXPECT_NEAR_F64(v3_dist(sample.p, si.p), 0, 2e-5);
        EXPECT_TRUE(sample.time == ctx.time && sample.pdf == proposal.pdf);
        EXPECT_NEAR_F64(pdf, sample.pdf, 5e-6);
    }
    EXPECT_TRUE(accepted > 0 && accepted < 256);
}

// Equal SAH costs select the first interior z edge at every split. From
// above, only the oldest deferred child can hit (the bottom triangle faces
// the other half of the square). Exercise both sides of the 64-visit limit.
static void test_kdtree_deep_pending_hit(void) {
    constexpr i32 n = 96;
    Vec3f points[3 * n];
    i32 indices[3 * n], faces[n];
    for (i32 i = 0; i < n; ++i) {
        Float z = (Float)(i + 1);
        points[3 * i] = i == 0 ? vec3(1, 1, z) : vec3(-1, -1, z);
        points[3 * i + 1] = vec3(1, -1, z);
        points[3 * i + 2] = vec3(-1, 1, z);
        for (i32 j = 0; j < 3; ++j) indices[3 * i + j] = 3 * i + j;
        faces[i] = 17 + i;
    }
    PbrtTriangleMesh mesh = {
        .p = points, .indices = indices, .face_indices = faces, .n_verts = 3 * n, .n_tris = n,
    };
    for (i32 depth = 64; depth <= 65; ++depth) {
        PbrtBVHBuilder builder;
        pbrt_bvh_builder_init(&builder);
        builder.options = accel_options(PBRT_ACCEL_KDTREE);
        builder.options.isect_cost = builder.options.traversal_cost = 0;
        builder.options.max_depth = depth;
        pbrt_bvh_builder_add_trimesh(&builder, &mesh, 7, -1, -1, -1, -1);
        PbrtBVH tree = {};
        EXPECT_TRUE(pbrt_bvh_build(&builder, &tree));
        EXPECT_EQ_I64(tree.kd_depth, depth);
        Ray ray = ray_make(vec3(0.5, 0.5, n + 1), vec3(0, 0, -1), 0, -1);
        SurfaceInteraction si = {};
        Float distance = 0;
        EXPECT_TRUE(pbrt_bvh_intersect(&tree, ray, n + 1, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(distance == n && si.material_id == 7 && si.face_index == 17);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tree, ray, n + 1, nullptr, nullptr, 0));
        EXPECT_TRUE(!pbrt_bvh_intersect(&tree, ray, n - 1, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(!pbrt_bvh_intersect_p(&tree, ray, n - 1, nullptr, nullptr, 0));
        ray.o.x = ray.o.y = -0.5;
        EXPECT_TRUE(pbrt_bvh_intersect(&tree, ray, n + 1, nullptr, nullptr, 0, &si, &distance));
        EXPECT_TRUE(distance == 1 && si.face_index == 17 + n - 1);
        EXPECT_TRUE(pbrt_bvh_intersect_p(&tree, ray, 2, nullptr, nullptr, 0));
        pbrt_bvh_destroy(&tree);
        pbrt_bvh_builder_destroy(&builder);
    }
}

static void test_reflected_quadrics_skip_clipped_root(void) {
    const PbrtAccelMethod methods[] = {PBRT_ACCEL_SAH, PBRT_ACCEL_KDTREE};
    const Float root3 = cf_sqrt(3), tol = pbrt_gamma(96);
    // In object space the ray starts at (-3, 1/2, 0). The near root is
    // outside the first quadrant. The far root is at azimuth pi/6.
    for (usize i = 0; i < ARRAY_LEN(methods); ++i) {
        PbrtBVHBuilder builder;
        pbrt_bvh_builder_init(&builder);
        builder.options = accel_options(methods[i]);
        Transform scale = xf_scale(-2, 4, PBRT_F(.5));
        Transform a = xf_compose(xf_translate(vec3(4, -1, 3)), scale);
        Transform b = xf_compose(xf_translate(vec3(4, -1, 5)), scale);
        PbrtCylinder cyl = pbrt_cylinder_make(a, true, 1, -1, 1, 90);
        PbrtSphere sph = pbrt_sphere_make(b, false, 1, -1, 1, 90);
        pbrt_bvh_builder_add_cylinder(&builder, &cyl, 7, -1, 1, 2, -1);
        pbrt_bvh_builder_add_sphere(&builder, &sph, 8, -1, 1, 2, -1);
        PbrtBVH tree = {};
        EXPECT_TRUE(pbrt_bvh_build(&builder, &tree));
        for (int k = 0; k < 2; ++k) {
            Float z = (Float)(3 + 2 * k);
            Ray ray = ray_make(vec3(10, 1, z), vec3(-2, 0, 0), PBRT_F(.375), -1);
            SurfaceInteraction si = {};
            Float t = 0;
            EXPECT_TRUE(!pbrt_bvh_intersect(&tree, ray, PBRT_F(3.5), nullptr, nullptr, 0, &si, &t));
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&tree, ray, PBRT_F(3.5), nullptr, nullptr, 0));
            EXPECT_TRUE(pbrt_bvh_intersect_p(&tree, ray, 4, nullptr, nullptr, 0));
            bool hit = pbrt_bvh_intersect(&tree, ray, 4, nullptr, nullptr, 0, &si, &t);
            EXPECT_TRUE(hit && si.material_id == 7 + k && si.time == ray.time);
            if (!hit) continue;
            EXPECT_NEAR_F64(t, 3 + root3 / 2, tol);
            EXPECT_NEAR_F64(v3_dist(si.p, vec3(4 - root3, 1, z)), 0, tol);
            EXPECT_NEAR_F64(si.uv.x, PBRT_F(1.0) / 3, tol);
            EXPECT_NEAR_F64(si.uv.y, PBRT_F(.5), tol);
            // The cylinder reverses orientation, cancelling the reflection.
            Vec3f n = v3_norm(vec3(-2 * root3, 1, 0));
            EXPECT_NEAR_F64(v3_dist(si.n, k == 0 ? n : v3_neg(n)), 0, tol);
            EXPECT_NEAR_F64(v3_dist(si.dpdu, vec3(PBRT_PI / 2, PBRT_PI * root3, 0)), 0, tol);
            EXPECT_NEAR_F64(v3_dot(si.n, si.dpdv), 0, tol);
            EXPECT_EQ_I64(pbrt_boundary_medium(si.n, ray.d, si.medium_inside, si.medium_outside), k ? 1 : 2);
            ray.o.y = -3;
            EXPECT_TRUE(!pbrt_bvh_intersect_p(&tree, ray, 5, nullptr, nullptr, 0));
            EXPECT_TRUE(!pbrt_bvh_intersect(&tree, ray, 5, nullptr, nullptr, 0, &si, &t));
        }
        pbrt_bvh_destroy(&tree);
        pbrt_bvh_builder_destroy(&builder);
    }
}

int c_main(int argc, char **argv) {
    (void)argc; (void)argv;
    c_printf("=== P3-A: C23 Geo Shapes & CWBVH8/Tri8/HotCurve Tests ===\n");
    TEST_RUN(reflected_quadrics_skip_clipped_root);
    TEST_RUN(kdtree_deep_pending_hit);
    TEST_RUN(clipped_sphere_surface_and_displaced_origins);
    TEST_RUN(clipped_quadric_samples_and_pdf);
    TEST_RUN(bvh_pending_hit_survives_stack_growth);
    TEST_RUN(rotated_centroids_and_coincident_edges);
    TEST_RUN(degenerate_triangles_and_probe_callbacks);
    TEST_RUN(quadric_area_density_limits);
    TEST_RUN(surface_sampling_context_and_rotation);
    TEST_RUN(curve_area_and_subdivision);
    TEST_RUN(static_layouts);
#ifdef PBRT_FLOAT_AS_DOUBLE
    TEST_RUN(fp64_high_offset_precision);
#endif
    TEST_RUN(bvh_allocation_guards);
    TEST_RUN(triangle_shading_tangents);
    TEST_RUN(triangle_collapsed_uv_normal_derivatives);
    TEST_RUN(triangle_watertight_and_sampling);
    TEST_RUN(analytic_shapes_and_blp);
    TEST_RUN(bilinear_area_density);
    TEST_RUN(bilinear_shadow_scale);
    TEST_RUN(oblique_instance_rays);
    TEST_RUN(projected_triangle_scales);
    TEST_RUN(extreme_surface_frames);
    TEST_RUN(curve_extreme_scales);
    TEST_RUN(curves_and_568_fix);
    TEST_RUN(loop_subdiv);
    TEST_RUN(cwbvh8_coplanar_patches);
    TEST_RUN(cwbvh8_rounded_triangle_limit);
    TEST_RUN(cwbvh8_coincident_order);
    TEST_RUN(shared_edge_order);
    TEST_RUN(quadric_alpha_restart);
    TEST_RUN(cwbvh8_partition_ties);
    TEST_RUN(cwbvh8_worker_order);
    TEST_RUN(cwbvh8_vs_bruteforce);
    TEST_RUN(cwbvh8_subnormal_slabs);
    TEST_RUN(cwbvh8_slab_cancellation);
    TEST_RUN(geometry_ray_axes);
    TEST_RUN(near_curve_instance);
    TEST_RUN(instance_parent_parameter);
    TEST_RUN(curve_parent_parameter);
    TEST_RUN(instance_point_bounds);
    TEST_RUN(tlas_blas_instancing);
    TEST_RUN(bvh_probe_bssrdf);
    TEST_RUN(bvh_probe_reservoir);
    TEST_RUN(real_mesh_smoke_and_speed);
    TEST_RUN(iss49_disk_and_transform);
    c_printf("Summary: %d passed, %d failed\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
