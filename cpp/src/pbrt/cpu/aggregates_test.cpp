// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/cpu/aggregates.h>
#include <pbrt/cpu/bvh_internal.h>
#include <pbrt/paramdict.h>
#include <pbrt/shapes.h>
#include <pbrt/textures.h>
#include <pbrt/util/buffercache.h>

using namespace pbrt;

TEST(BVHAggregate, PackedNodeLimits) {
    EXPECT_EQ(0x0ffffffeu, bvh::CheckedNodeIndex(0x0ffffffeu));
    EXPECT_EQ(0x0fffffffu, bvh::CheckedLeafCount(0x0fffffffu));
    EXPECT_DEATH_IF_SUPPORTED(bvh::CheckedNodeIndex(0x0fffffffu), "Check failed");
    EXPECT_DEATH_IF_SUPPORTED(bvh::CheckedLeafCount(0x10000000u), "Check failed");
    EXPECT_DEATH_IF_SUPPORTED(bvh::CheckedLeafCount(0), "Check failed");
}

TEST(BVHAggregate, WideTraversalStackSpill) {
    bvh::TraversalStack<int> stack;
    int *local = &stack[0];
    int sp = 0;
    for (; sp < 248; ++sp)
        stack[sp] = sp;
    stack.ReserveChildren(sp);
    EXPECT_EQ(local, &stack[0]);
    stack[sp] = sp;
    ++sp;
    stack.ReserveChildren(sp);
    EXPECT_NE(local, &stack[0]);

    // Descend through eight overlapping children at each level. Keep seven
    // siblings pending and force a second growth from the heap.
    for (int depth = 0; depth < 80; ++depth) {
        stack.ReserveChildren(sp);
        for (int i = 0; i < 8; ++i) {
            stack[sp] = sp;
            ++sp;
        }
        --sp;
    }
    while (sp > 0) {
        --sp;
        EXPECT_EQ(sp, stack[sp]);
    }
}

TEST(BVHAggregate, MaterializedDirectCurves) {
    Transform id;
    auto batch = [&](int depth) {
        DirectCurveBatch curves;
        DirectCurveState state;
        state.renderFromObject = state.objectFromRender = &id;
        Point3f cp[] = {{-1, 0, 0}, {-0.5, 0, 0}, {0.5, 0, 0}, {1, 0, 0}};
        curves.PushParent(cp, 0.1f, 0.1f, curves.InternState(state), depth, 0);
        return curves;
    };

    // The sphere shares the curve centroid, forcing a mixed generic leaf.
    // The ray misses the sphere and must hit the materialized curve.
    Sphere sphere(&id, &id, false, 0.1f, -0.1f, 0.1f, 360);
    SimplePrimitive other(&sphere, nullptr);
    Ray ray(Point3f(0.4f, 0, -1), Vector3f(0, 0, 1));
    BVHAggregate bvh({&other}, 1, BVHAggregate::SplitMethod::SAH, batch(0), {nullptr});
    EXPECT_EQ(2u, bvh.Primitives().size());
    EXPECT_TRUE(bvh.IntersectP(ray, Infinity));
    EXPECT_TRUE(bool(bvh.Intersect(ray, Infinity)));

    std::unique_ptr<KdTreeAggregate> kd(
        KdTreeAggregate::Create({}, ParameterDictionary(), batch(2), {nullptr}));
    EXPECT_EQ(4u, kd->Primitives().size());
    EXPECT_TRUE(kd->IntersectP(ray, Infinity));
    EXPECT_TRUE(bool(kd->Intersect(ray, Infinity)));
}

TEST(BVHAggregate, PackedCurveReference) {
    // Non-unit ray, varying width and a split parent. Reference values from v4
    // Curve::Intersect (the parent derivative is not the segment derivative).
    Transform id;
    Point3f cp[] = {{-1.f, 0.f, 0.f}, {-0.4f, 0.35f, 0.3f},
                    {0.4f, -0.2f, -0.1f}, {1.f, 0.f, 0.2f}};
    for (bool cylinder : {false, true}) {
        DirectCurveState state;
        state.renderFromObject = state.objectFromRender = &id;
        DirectCurveBatch batch;
        batch.PushParent(cp, 0.25f, 0.08f, batch.InternState(state), 2, cylinder);
        BVHAggregate bvh({}, 1, BVHAggregate::SplitMethod::SAH, std::move(batch),
                         {nullptr});
        CurveCommon parent({cp, 4}, 0.25f, 0.08f,
                           cylinder ? CurveType::Cylinder : CurveType::Flat, {}, &id,
                           &id, false);
        for (int i = 0; i != 8; ++i) {
            Ray ray({-0.37f, 0.14f + i * 0.025f, -1.5f}, {0.17f, -0.08f, 1.2f});
            auto hit = bvh.Intersect(ray, Infinity);
            EXPECT_EQ(bool(hit), i < 6);
            EXPECT_EQ(bvh.IntersectP(ray, Infinity), i < 6);
            if (!hit) continue;
            auto generic = Curve(&parent, 0.25f, 0.5f).Intersect(ray, Infinity);
            ASSERT_TRUE(bool(generic));
            EXPECT_EQ(hit->tHit, generic->tHit);
            EXPECT_EQ(hit->intr.uv, generic->intr.uv);
            EXPECT_EQ(hit->intr.dpdu, generic->intr.dpdu);
            EXPECT_EQ(hit->intr.dpdv, generic->intr.dpdv);
            EXPECT_FALSE(bvh.IntersectP(ray, hit->tHit - 0.00001f));
            EXPECT_TRUE(bvh.IntersectP(ray, hit->tHit + 0.00001f));
            if (i == 0) {
#ifdef PBRT_FLOAT_AS_DOUBLE
                EXPECT_EQ(hit->tHit, 0x1.56c1a2881f44ap+0);
                EXPECT_EQ(hit->intr.dpdu.x, 0x1.0c1ea3ed7dbcap+1);
#else
                EXPECT_EQ(hit->tHit, 0x1.56c1ap+0f);
                EXPECT_EQ(hit->intr.dpdu.x, 0x1.0c1ea4p+1f);
#endif
            }
        }
    }
}

TEST(BVHAggregate, IdentityInstancePropagatesPositionError) {
    Transform id;
    auto *mesh = new TriangleMesh(id, false, {0, 1, 2, 1, 3, 2},
                                  {{0, 0, 1}, {1, 0, 1}, {0, 1, 1}, {1, 1, 1}},
                                  {}, {}, {}, {}, Allocator());
    auto triangles = Triangle::CreateTriangles(mesh, Allocator());
    SimplePrimitive a(triangles[0], nullptr), b(triangles[1], nullptr);
    BVHAggregate blas({&a, &b});
    TransformedPrimitive instance(&blas, &id);
    BVHAggregate tlas({&instance});
    Ray ray({.25f, .25f, 2}, {0, 0, -1});
    auto hit = tlas.Intersect(ray, 8);
    ASSERT_TRUE(bool(hit));
    // v4 offsets even an identity ray and encloses the transformed hit again.
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float unit = 0x1p-50;
#else
    constexpr Float unit = 0x1p-21f;
#endif
    EXPECT_EQ(1 - unit, hit->tHit);
    EXPECT_EQ(1.6875f * unit, hit->intr.pi.Error().z);
    EXPECT_TRUE(tlas.IntersectP(ray, 8));
    EXPECT_FALSE(tlas.IntersectP(ray, .5f));
}

TEST(BVHAggregate, PackedMeshPositions) {
    // Two distinct owners (e.g. a render mesh and a sampleable shape) share
    // exactly one allocation. Dropping the former must not invalidate the latter.
    auto makeMesh = [] {
        return new TriangleMesh(Transform(), false, {0, 1, 2, 2, 1, 3},
                                {{1, 0, 3}, {3, 0, 3}, {1, 2, 3}, {3, 2, 3}}, {}, {},
                                {{0, 0}, {1, 0}, {0, 1}, {1, 1}}, {17, 29}, Allocator());
    };
    for (bool alpha : {false, true}) {
        size_t bytes = point3BufferCache->BytesUsed();
        TriangleMesh *mesh = makeMesh(), *other = makeMesh();
        ASSERT_EQ(mesh->p, other->p);
        auto triangles = Triangle::CreateTriangles(mesh, Allocator());
        SimplePrimitive first(triangles[0], nullptr), second(triangles[1], nullptr);
        FloatConstantTexture mask(1);
        GeometricPrimitive masked(triangles[1], nullptr, nullptr, {}, &mask);
        BVHAggregate bvh({&first, alpha ? Primitive(&masked) : Primitive(&second)});
        if (!bvh.HasMBVH8())
            return;
        ASSERT_FALSE(bvh.RetainsSimpleTriangles());
        // Both lanes and the watertight fallback at the shared edge.
        Ray rays[] = {Ray({1.25f, 0.5f, 0}, {0, 0, 1}), Ray({2.75f, 1.5f, 0}, {0, 0, 1}),
                      Ray({2, 1, 0}, {0, 0, 1})};
        std::vector<ShapeIntersection> expected;
        for (const Ray &ray : rays) {
            auto hit = bvh.Intersect(ray, Infinity);
            ASSERT_TRUE(bool(hit));
            expected.push_back(*hit);
        }
        mesh->ReleasePositions();
        ASSERT_EQ(mesh->p, nullptr);
        ASSERT_EQ(other->p[2], Point3f(1, 2, 3));
        other->ReleasePositions();
        EXPECT_EQ(bytes, point3BufferCache->BytesUsed());
        int i = 0;
        for (const Ray &ray : rays) {
            EXPECT_TRUE(bvh.IntersectP(ray, Infinity));
            auto hit = bvh.Intersect(ray, Infinity);
            ASSERT_TRUE(bool(hit));
            const auto &ref = expected[i++];
            EXPECT_EQ(ref.tHit, hit->tHit);
            EXPECT_EQ(ref.intr.p(), hit->intr.p());
            EXPECT_EQ(ref.intr.n, hit->intr.n);
            EXPECT_EQ(ref.intr.uv, hit->intr.uv);
            EXPECT_EQ(ref.intr.dpdu, hit->intr.dpdu);
            EXPECT_EQ(ref.intr.faceIndex, hit->intr.faceIndex);
        }
    }
}

#ifdef PBRT_BVH_MBVH8
TEST(BVHAggregate, MBVH8SlabCancellationWatertight) {
    // 10 triangles spanning a wide X range [-10000, 0] with a horizontal target quad
    // at y = 0, x in [-1, 0] so rays starting just inside bmax.x with dx > 0 stress
    // cancellation under the rearranged slab formula fma(q, scale * invD, (origin - rayO) * invD).
    std::vector<int> indices;
    std::vector<Point3f> positions;
    auto pushTri = [&](Point3f a, Point3f b, Point3f c) {
        int base = (int)positions.size();
        positions.push_back(a);
        positions.push_back(b);
        positions.push_back(c);
        indices.push_back(base);
        indices.push_back(base + 1);
        indices.push_back(base + 2);
    };
    // Target quad on y = 0 plane, x in [-1, 0], z in [-1, 1]
    pushTri({-1, 0, -1}, {0, 0, -1}, {0, 0, 1});
    pushTri({-1, 0, -1}, {0, 0, 1}, {-1, 0, 1});
    // Far-away filler triangles forcing large node->Origin distance from x = 0
    for (int i = 0; i < 8; ++i) {
        float y = float(i * 4);
        pushTri({-10000.f, y, -1.f}, {-9999.f, y, -1.f}, {-10000.f, y + 1.f, 1.f});
    }
    TriangleMesh *mesh = new TriangleMesh(Transform(), false, indices, positions, {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(mesh, Allocator());
    std::vector<Primitive> prims;
    std::vector<SimplePrimitive> storage;
    storage.reserve(tris.size());
    for (Shape s : tris) {
        storage.emplace_back(s, nullptr);
        prims.push_back(&storage.back());
    }
    BVHAggregate bvh(prims, 1, BVHAggregate::SplitMethod::SAH);
    if (!bvh.HasMBVH8())
        return;

    // At t = 2 (y = 0), x = -2.5 * dx + 2 * dx = -0.5 * dx is strictly inside [-1, 0].
    const float epsList[] = {1e-7f, 1e-6f, 1e-5f, 1e-4f, 1e-3f};
    for (float dx : epsList) {
        Ray ray(Point3f(-2.5f * dx, -2.f, 0.25f), Vector3f(dx, 1.f, 0.f));
        EXPECT_TRUE(bvh.IntersectP(ray, Infinity)) << "dx=" << dx;
        auto hit = bvh.Intersect(ray, Infinity);
        EXPECT_TRUE(bool(hit)) << "dx=" << dx;
    }
    // Exact axis-aligned hit from (0, -2, 0.25) -> (0, 1, 0) (slow/direct path check)
    Ray axial(Point3f(0.f, -2.f, 0.25f), Vector3f(0.f, 1.f, 0.f));
    EXPECT_TRUE(bvh.IntersectP(axial, Infinity));
    EXPECT_TRUE(bool(bvh.Intersect(axial, Infinity)));
}
#endif
