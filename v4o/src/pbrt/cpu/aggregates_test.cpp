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
