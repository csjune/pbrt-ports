// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/colorspace.h>
#include <pbrt/cpu/aggregates.h>
#include <pbrt/cpu/bvh_internal.h>
#include <pbrt/materials.h>
#include <pbrt/paramdict.h>
#include <pbrt/samplers.h>
#include <pbrt/scene.h>
#include <pbrt/shapes.h>
#include <pbrt/textures.h>
#include <pbrt/util/buffercache.h>

using namespace pbrt;

// The positive quadrant only intersects face 17. All other triangles have
// identical x/y bounds but cover the other half of the square.
static void CheckDeepTraversal(bool kd) {
    constexpr int count = 80;
    std::vector<Point3f> points;
    std::vector<int> indices, faces;
    Float z = 1;
    for (int i = 0; i < count; ++i) {
        points.push_back(i == 0 ? Point3f(1, 1, z) : Point3f(-1, -1, z));
        points.push_back({1, -1, z});
        points.push_back({-1, 1, z});
        for (int j = 0; j < 3; ++j)
            indices.push_back(3 * i + j);
        faces.push_back(17 + i);
        // Middle splits isolate a single high-z triangle at each level.
        z = kd ? Float(i + 2) : z * Float(0.4375);
    }
    TriangleMesh mesh(Transform(), false, indices, points, {}, {}, {}, faces, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    std::vector<SimplePrimitive> storage;
    std::vector<Primitive> primitives;
    storage.reserve(tris.size());
    for (Shape s : tris) {
        storage.emplace_back(s, nullptr);
        primitives.push_back(&storage.back());
    }
    auto check = [&](const auto &tree) {
        Ray ray({0.5f, 0.5f, kd ? Float(count + 1) : Float(0)},
                {0, 0, kd ? Float(-1) : Float(1)});
        Float t = kd ? count : 1;
        // The root's deferred sibling is the only hit. A lost entry would
        // turn both queries into misses when we unwind the deep branch.
        EXPECT_FALSE(tree.IntersectP(ray, t * Float(0.875)));
        EXPECT_FALSE(bool(tree.Intersect(ray, t * Float(0.875))));
        EXPECT_TRUE(tree.IntersectP(ray, t + 1));
        auto hit = tree.Intersect(ray, t + 1);
        ASSERT_TRUE(bool(hit));
        EXPECT_EQ(t, hit->tHit);
        EXPECT_EQ(17, hit->intr.faceIndex);

        // Reversing the quadrant admits every nearer triangle instead.
        ray.o.x = ray.o.y = -0.5f;
        auto nearHit = tree.Intersect(ray, t + 1);
        ASSERT_TRUE(bool(nearHit));
        EXPECT_EQ(17 + count - 1, nearHit->intr.faceIndex);
        EXPECT_EQ(kd ? 1 : points.back().z, nearHit->tHit);
    };
    if (kd) {
        // Equal split costs select the first interior z plane. Walking
        // down from +z puts one more child on the stack at each split.
        for (int depth : {64, 65, 75})
            check(KdTreeAggregate(primitives, 0, 0, .5f, 1, depth));
    } else
        check(BVHAggregate(primitives, 1, BVHAggregate::SplitMethod::Middle));
}

TEST(BVHAggregate, DeepMiddlePendingHit) {
    CheckDeepTraversal(false);
}

TEST(KdTreeAggregate, DeepPendingHit) {
    CheckDeepTraversal(true);
}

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
            EXPECT_FALSE(bvh.IntersectP(ray, NextFloatDown(hit->tHit)));
            EXPECT_TRUE(bvh.IntersectP(ray, hit->tHit));
            EXPECT_TRUE(bool(bvh.Intersect(ray, hit->tHit)));
            if (i == 0) {
#ifdef PBRT_FLOAT_AS_DOUBLE
                EXPECT_EQ(hit->tHit, 0x1.56c1a2881f44dp+0);
                EXPECT_EQ(hit->intr.dpdu.x, 0x1.0c1ea3ed7dbcap+1);
#else
                EXPECT_EQ(hit->tHit, 0x1.56c1a2p+0f);
                EXPECT_EQ(hit->intr.dpdu.x, 0x1.0c1ea4p+1f);
#endif
            }
        }
    }
}

TEST(BVHAggregate, ExactGeometryRayAxes) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float large = 0x1p52, high = 0x1.8p1023;
#else
    constexpr Float large = 0x1p23f, high = 0x1.8p127f;
#endif
    for (Float sign : {Float(-1), Float(1)}) {
        Transform tr = Translate({0, 0, sign * large});
        for (Float distance : {Float(.5), Float(.75), NextFloatDown(Float(1)), Float(1)}) {
            Ray r({0, 0, sign * distance}, {0, 0, sign});
            Float limit = 8, offset;
            Ray q = TransformGeometryRay(tr.GetMatrix(), r, &limit, &offset);
            Float refLimit = 8;
            Ray ref = tr(r, &refLimit);
            EXPECT_LT(refLimit, 8);
            if (distance == 1) {
                EXPECT_EQ(q.o.z, sign * (large + 1));
                EXPECT_EQ(limit, 8);
                EXPECT_EQ(offset, 0);
            } else {
                EXPECT_EQ(q.o, ref.o);
                EXPECT_EQ(limit, refLimit);
                EXPECT_GT(offset, 0);
                Float parent = RestoreRayParameter(1, offset);
                EXPECT_GE(parent - offset, 1);
                EXPECT_LT(NextFloatDown(parent) - offset, 1);
            }
        }
        // Both operands are finite, even when doubling either would overflow.
        Ray far({sign * high, 0, 0}, {1, 0, 0});
        Float limit = 8;
        Transform id, undo = Translate({-sign * high, 0, 0});
        EXPECT_EQ(TransformGeometryRay(id.GetMatrix(), far, &limit).o.x, far.o.x);
        EXPECT_EQ(TransformGeometryRay(undo.GetMatrix(), far, &limit).o.x, 0);
        EXPECT_EQ(limit, 8);
    }
    // A scale on x does not add uncertainty to an exactly translated z.
    Transform mixed = Translate({0, 0, large}) * Scale(2, 1, 1);
    Ray r({1, 0, 1}, {0, 0, 1});
    Float limit = 8;
    EXPECT_EQ(TransformGeometryRay(mixed.GetMatrix(), r, &limit).o.z, large + 1);
    EXPECT_EQ(limit, 8);
    r.d = {1, 0, 0};
    TransformGeometryRay(mixed.GetMatrix(), r, &limit);
    EXPECT_LT(limit, 8);
}

TEST(BVHAggregate, NearTranslatedCurve) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float large = 0x1p52;
#else
    constexpr Float large = 0x1p23f;
#endif
    for (Float z : {large, 2 * large}) {
        Float h = z + 4;
        Transform id, move = Translate({0, 0, -z});
        Point3f cp[] = {{0, -1.5f, h}, {0, -.5f, h}, {0, .5f, h}, {0, 1.5f, h}};
        CurveCommon common({cp, 4}, .5f, .5f, CurveType::Flat, {}, &id, &id, false);
        Curve curve(&common, 0, 1);
        SimplePrimitive part(&curve, nullptr);
        BVHAggregate blas({&part});
        TransformedPrimitive instance(&blas, &move);
        BVHAggregate tree({&instance});
        AnimatedTransform motion(Translate({-1, 0, -z}), 0, Translate({1, 0, -z}), 1);
        AnimatedPrimitive animated(&blas, motion);
        Ray ray({0, 0, 0}, {0, 0, 1}, .5f);
        for (Primitive p : {Primitive(&instance), Primitive(&tree), Primitive(&animated)}) {
            auto h = p.Intersect(ray, 4);
            ASSERT_TRUE(bool(h));
            EXPECT_EQ(4, h->tHit);
            EXPECT_TRUE(p.IntersectP(ray, 4));
            EXPECT_FALSE(p.IntersectP(ray, NextFloatDown(Float(4))));
            EXPECT_FALSE(bool(p.Intersect(ray, NextFloatDown(Float(4)))));
            EXPECT_FALSE(p.IntersectP(h->intr.SpawnRay(-ray.d), Infinity));
        }
    }
}

TEST(BVHAggregate, InstanceLeafDistanceLimit) {
    // The wider patch rounds its intersection below z. When the two centroids
    // differ, the first hit at z closes the second leaf in the binary BVH.
    const Float z = Float(1.9);
    Ray ray({0, 0, 0}, {0, 0, 1});
    Transform id;
    for (int count : {2, 17}) {
        for (Float x : {Float(1), Float(3)}) {
            BilinearPatchMesh mesh(
                id, false, {0, 1, 2, 3, 4, 5, 6, 7},
                {{-1, -1, z}, {1, -1, z}, {-1, 1, z}, {1, 1, z},
                 {-1, -3, z}, {x, -3, z}, {-1, 3, z}, {x, 3, z}},
                {}, {}, {13, 19}, nullptr, Allocator());
            auto patches = BilinearPatch::CreatePatches(&mesh, Allocator());
            SimplePrimitive a(patches[0], nullptr), b(patches[1], nullptr);
            BVHAggregate first({&a}), second({&b});
            TransformedPrimitive left(&first, &id), right(&second, &id);
            std::vector<Primitive> instances(count, &right);
            instances.front() = &left;
            // An off-axis instance gives the parent box a nonzero z range.
            Transform move = Translate({-7, 0, -1});
            TransformedPrimitive offAxis(&first, &move);
            instances.push_back(&offAxis);
            BVHAggregate bvh(std::move(instances), 1);
            auto hit = bvh.Intersect(ray, Infinity);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(x == 1 ? 19 : 13, hit->intr.faceIndex);

            // With no previous hit, the initial endpoint remains accessible.
            auto atLimit = bvh.Intersect(ray, z);
            ASSERT_TRUE(atLimit.has_value());
            EXPECT_EQ(19, atLimit->intr.faceIndex);
            EXPECT_LT(atLimit->tHit, z);
            EXPECT_TRUE(bvh.IntersectP(ray, z));
        }
    }
}

TEST(BVHAggregate, InstanceParentParameter) {
    // The translated face at t=5 is behind the face at t=4.
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float z = 0x1p52;
#else
    constexpr Float z = 0x1p23f;
#endif
    Transform id, xf = Translate({0, 0, -z});
    TriangleMesh mesh(id, false, {0, 1, 2, 3, 4, 5},
                      {{-2, -2, z}, {2, -2, z}, {0, 2, z},
                       {-2, -2, 1}, {2, -2, 1}, {0, 2, 1}},
                      {}, {}, {}, {17, 31}, Allocator());
    auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive farFace(triangles[0], nullptr), nearFace(triangles[1], nullptr);
    BVHAggregate blas({&farFace});
    TransformedPrimitive instance(&blas, &xf);
    BVHAggregate tlas({&instance});
    AnimatedTransform motion(Translate({-1, 0, -z}), 0, Translate({1, 0, -z}), 1);
    AnimatedPrimitive moving(&blas, motion);
    Ray ray({0, 0, 5}, {0, 0, -1}, .5f);
    for (Primitive prim : {Primitive(&instance), Primitive(&tlas), Primitive(&moving)}) {
        auto hit = prim.Intersect(ray, Infinity);
        ASSERT_TRUE(bool(hit));
        EXPECT_EQ(5, hit->tHit);
        EXPECT_EQ(0, hit->intr.p().z);
        EXPECT_TRUE(prim.IntersectP(ray, hit->tHit));
        EXPECT_TRUE(bool(prim.Intersect(ray, hit->tHit)));
        EXPECT_FALSE(prim.IntersectP(ray, NextFloatDown(hit->tHit)));
        EXPECT_FALSE(bool(prim.Intersect(ray, NextFloatDown(hit->tHit))));
        BVHAggregate scene({prim, &nearFace});
        hit = scene.Intersect(ray, Infinity);
        ASSERT_TRUE(bool(hit));
        EXPECT_EQ(4, hit->tHit);
        EXPECT_EQ(31, hit->intr.faceIndex);
    }

    // At either endpoint the central ray touches an edge. Its zero x
    // displacement must leave the original interval unchanged.
    for (Float time : {Float(0), Float(1)}) {
        Ray edgeRay({0, 0, 5}, {0, 0, -1}, time);
        EXPECT_TRUE(moving.IntersectP(edgeRay, 5));
        auto hit = moving.Intersect(edgeRay, 5);
        ASSERT_TRUE(bool(hit));
        EXPECT_EQ(5, hit->tHit);
    }

    // Non-unit scale shifts both origins. Both shifts must be restored.
    for (Float s : {Float(1), Float(2)}) {
        Transform scale = Scale(1, 1, s);
        TransformedPrimitive inner(&nearFace, &scale);
        BVHAggregate middle({&inner});
        TransformedPrimitive outer(&middle, &scale);
        BVHAggregate nested({&outer});
        Ray shortRay({0, 0, 2 * s * s}, {0, 0, -s * s});
        Float first, second, limit = 1;
        Ray local = TransformGeometryRay(scale.GetInverseMatrix(), shortRay, &limit, &first);
        TransformGeometryRay(scale.GetInverseMatrix(), local, &limit, &second);
        EXPECT_EQ(s != 1, first > 0 && second > 0);
        auto hit = nested.Intersect(shortRay, Infinity);
        ASSERT_TRUE(bool(hit));
        EXPECT_EQ(1, hit->tHit);
        EXPECT_TRUE(nested.IntersectP(shortRay, hit->tHit));
        EXPECT_TRUE(bool(nested.Intersect(shortRay, hit->tHit)));
        Float before = NextFloatDown(hit->tHit);
        EXPECT_FALSE(nested.IntersectP(shortRay, before));
        EXPECT_FALSE(bool(nested.Intersect(shortRay, before)));
    }
}

TEST(Curve, NonUnitRayEndpoint) {
    Transform id;
    Point3f cp[] = {{-1, 0, 0}, {-.4f, .35f, .3f}, {.4f, -.2f, -.1f}, {1, 0, .2f}};
    CurveCommon common({cp, 4}, .25f, .08f, CurveType::Cylinder, {}, &id, &id, false);
    Curve segment(&common, .25f, .5f);
    Ray ray({-.37f, .14f, -1.5f}, {.17f, -.08f, 1.2f});
    auto hit = segment.Intersect(ray, Infinity);
    ASSERT_TRUE(bool(hit));
    EXPECT_TRUE(segment.IntersectP(ray, hit->tHit));
    EXPECT_TRUE(bool(segment.Intersect(ray, hit->tHit)));
    EXPECT_FALSE(segment.IntersectP(ray, NextFloatDown(hit->tHit)));
}

TEST(Curve, ScaledRayEndpoint) {
    Transform id;
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float large = 0x1p560;
#else
    constexpr Float large = 0x1p80f;
#endif
    for (Float y : {Float(1), Float(1.015625), Float(1.21875)}) {
        Point3f cp[] = {{-3, y, 0}, {-1, y, 0}, {1, y, 0}, {3, y, 0}};
        CurveCommon common({cp, 4}, .25f, .25f, CurveType::Flat, {}, &id, &id, false);
        Curve curve(&common, 0, 1);
        for (Float d : {1.0625f * large, 2.3125f * large, 1 / (1.625f * large)}) {
            Ray ray({0, 0, 0}, {0, d, 0});
            auto hit = curve.Intersect(ray, Infinity);
            ASSERT_TRUE(bool(hit));
            EXPECT_EQ(y / d, hit->tHit);
            EXPECT_TRUE(curve.IntersectP(ray, hit->tHit));
            EXPECT_TRUE(bool(curve.Intersect(ray, hit->tHit)));
            EXPECT_FALSE(curve.IntersectP(ray, NextFloatDown(hit->tHit)));
        }
    }
}

TEST(Curve, ParentRayParameter) {
    Transform identity;
    Point3f cp[] = {{-3, 0, 1}, {-1, 0, 1}, {1, 0, 1}, {3, 0, 1}};
    CurveCommon common({cp, 4}, .25f, .25f, CurveType::Flat, {}, &identity, &identity,
                       false);
    Curve curve(&common, 0, 1);
    Ray ray({0, 0, 2}, {0, 0, -1});
    auto hit = curve.Intersect(ray, Infinity);
    ASSERT_TRUE(bool(hit));
    EXPECT_EQ(1, hit->tHit);
    EXPECT_TRUE(curve.IntersectP(ray, 1));
    EXPECT_FALSE(curve.IntersectP(ray, NextFloatDown(Float(1))));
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
    // The identity ray stays fixed but the transformed hit still carries position error.
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float unit = 0x1p-50;
#else
    constexpr Float unit = 0x1p-21f;
#endif
    EXPECT_EQ(1, hit->tHit);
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

TEST(BVHAggregate, GrazingShadowAtGenericLeaf) {
    // Quantizing this disk's zero-width Y slab admits the endpoint. The
    // uncompressed leaf rejects it even though the transformed ray hits.
    Transform diskToRender = Translate(Vector3f(0, 2.4f, 5)) * RotateX(-90);
    Transform renderToDisk = Inverse(diskToRender);
    Disk disk(&diskToRender, &renderToDisk, false, 0, 2, 0, 360);
    Transform center = Translate(Vector3f(0, -1.6f, 5));
    Transform toSphere = Inverse(center);
    Sphere sphere(&center, &toSphere, false, 1.5f, -1.5f, 1.5f, 360);
    SimplePrimitive receiver(&disk, nullptr), other(&sphere, nullptr);
    BVHAggregate bvh({&receiver, &other}, 1);

    Ray ray(Point3f(-3.21307278f, 2.39995337f, 0.159076929f),
            Vector3f(1.85490906f, 4.67300415e-5f, 4.53416443f));
    Float tMax = 1 - ShadowEpsilon;
    ASSERT_TRUE(disk.IntersectP(ray, tMax));
    ASSERT_FALSE(disk.Bounds().IntersectP(ray.o, ray.d, tMax));
    EXPECT_FALSE(bvh.IntersectP(ray, tMax));
    EXPECT_FALSE(bvh.Intersect(ray, tMax).has_value());
}

TEST(BVHAggregate, SplitAxisOrderAtMediumBoundary) {
    // The positive Y direction visits the disk first. Its distance bounds
    // the conservative sphere interval before the second leaf is tested.
    Transform diskToRender = Translate(Vector3f(0, -170, -50));
    Transform renderToDisk = Inverse(diskToRender);
    Disk disk(&diskToRender, &renderToDisk, false, 0, 1000, 0, 360);
    Transform sphereToRender = Translate(Vector3f(0, -120, -50));
    Transform renderToSphere = Inverse(sphereToRender);
    Sphere sphere(&sphereToRender, &renderToSphere, false, 45, -45, 45, 360);
    Ray ray(Point3f(.566702724f, -104.801994f, -37.4023094f),
            Vector3f(-.728201091f, .591733336f, -.34579578f));
    auto plane = disk.Intersect(ray);
    auto unbounded = sphere.Intersect(ray);
    ASSERT_TRUE(plane.has_value() && unbounded.has_value());
    ASSERT_LT(unbounded->tHit, plane->tHit);
    ASSERT_FALSE(sphere.IntersectP(ray, plane->tHit));

    SimplePrimitive surface(&disk, nullptr), boundary(&sphere, nullptr);
    BVHAggregate bvh({&boundary, &surface}, 1);
    auto hit = bvh.Intersect(ray, Infinity);
    ASSERT_TRUE(hit.has_value());
    EXPECT_EQ(plane->tHit, hit->tHit);
    EXPECT_EQ(plane->intr.n, hit->intr.n);
}
#endif

TEST(BVHAggregate, InitialTriangleEndpoint) {
    TriangleMesh mesh(Transform(), false, {0, 1, 2},
                      {{-1, -1, 4}, {1, -1, 4}, {0, 1, 4}}, {}, {}, {}, {}, Allocator());
    auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive face(triangles[0], nullptr);
    BVHAggregate bvh({&face}, 1);
    KdTreeAggregate tree({&face});
    for (Vector3f d : {Vector3f(0, 0, 1), Vector3f(.25f, .5f, 1)}) {
        Ray ray(Point3f(-4 * d.x, -4 * d.y, 0), d);
        for (Float limit : {NextFloatDown(Float(4)), Float(4), NextFloatUp(Float(4))}) {
            bool expected = limit >= 4;
            ASSERT_EQ(expected, face.IntersectP(ray, limit));
            EXPECT_EQ(expected, tree.IntersectP(ray, limit));
            EXPECT_EQ(expected, tree.Intersect(ray, limit).has_value());
            EXPECT_EQ(expected, bvh.IntersectP(ray, limit));
            EXPECT_EQ(expected, bvh.Intersect(ray, limit).has_value());
        }
    }
}

TEST(BVHAggregate, CoincidentTriangleOrder) {
    // Both triangles overlap the ray at t=4. For sloping faces both child
    // boxes survive and the last hit wins. For planar faces the second
    // child's near distance equals tMax, so its box rejects the ray.
    for (Float slope : {Float(.5), Float(0)}) {
        std::vector<Point3f> p = {
            {-3, -1, 4 - 3 * slope}, {1, -1, 4 + slope},     {0, 2, 4},
            {-1, -1, 4 - slope},     {3, -1, 4 + 3 * slope}, {0, 2, 4}};
        TriangleMesh mesh(Transform(), false, {0, 1, 2, 3, 4, 5}, p, {}, {}, {}, {1, 2},
                          Allocator());
        auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
        SimplePrimitive left(triangles[0], nullptr), right(triangles[1], nullptr);
        FloatConstantTexture alpha(1);
        GeometricPrimitive masked(triangles[0], nullptr, nullptr, {}, &alpha);
        for (Primitive firstPrimitive : {Primitive(&left), Primitive(&masked)}) {
            BVHAggregate bvh({firstPrimitive, &right}, 1);
            for (int sign : {-1, 1}) {
                Ray ray(Point3f(-sign, 0, 0), Vector3f(sign * .25f, 0, 1));
                auto hit = bvh.Intersect(ray, Infinity);
                ASSERT_TRUE(hit.has_value());
                // The initial bound must admit either primitive at the
                // endpoint. Ties after a hit still use the binary leaf order.
                EXPECT_TRUE(bvh.IntersectP(ray, 4));
                auto endpoint = bvh.Intersect(ray, 4);
                ASSERT_TRUE(endpoint.has_value());
                EXPECT_EQ(hit->intr.faceIndex, endpoint->intr.faceIndex);
                EXPECT_FALSE(bvh.IntersectP(ray, Float(3.99)));
                EXPECT_EQ(4, hit->tHit);
                int first = sign < 0 ? 2 : 1;
                EXPECT_EQ(slope ? 3 - first : first, hit->intr.faceIndex)
                    << "slope=" << slope << " sign=" << sign;
            }
        }
    }
}

TEST(BVHAggregate, LargeCoincidentLeaf) {
    // Neither identical centroids nor identical Morton codes can be split.
    // A count truncated to 16 bits loses the last face or creates an interior node.
    TriangleMesh mesh(Transform(), false, {0, 1, 2, 0, 1, 2},
                      {{-1, -1, 4}, {1, -1, 4}, {0, 2, 4}}, {}, {}, {}, {1, 2},
                      Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive a(tris[0], nullptr), b(tris[1], nullptr);
    for (int count : {65535, 65536, 65537}) {
        std::vector<Primitive> prims(count, &a);
        prims.back() = &b;
        BVHAggregate bvh(std::move(prims), 1);
        for (Float slope : {Float(0), Float(-.25)}) {
            Ray ray(Point3f(-4 * slope, 0, 0), Vector3f(slope, 0, 1));
            EXPECT_TRUE(bvh.IntersectP(ray, 4));
            EXPECT_FALSE(bvh.IntersectP(ray, NextFloatDown(Float(4))));
            auto hit = bvh.Intersect(ray, 4);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(2, hit->intr.faceIndex) << "count=" << count;
        }
    }
}

TEST(BVHAggregate, ParallelPartitionKeepsTieOrder) {
    // Two coincident faces are the only ones in the left child. A single
    // front/back swap moves the last face to index zero, ahead of face 1.
    TriangleMesh mesh(
        Transform(), false, {0, 1, 2, 0, 1, 2, 3, 4, 5},
        {{-1, -1, 4}, {1, -1, 4}, {0, 2, 4}, {9, -1, 4}, {11, -1, 4}, {10, 2, 4}}, {}, {},
        {}, {1, 2, 3}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive a(tris[0], nullptr), b(tris[1], nullptr), other(tris[2], nullptr);
    std::vector<Primitive> prims(65536, &other);
    prims[1] = &a;
    prims.back() = &b;
    BVHAggregate bvh(std::move(prims), 1);
    auto hit = bvh.Intersect(Ray(Point3f(0, 0, 0), Vector3f(0, 0, 1)), Infinity);
    ASSERT_TRUE(hit.has_value());
    EXPECT_EQ(1, hit->intr.faceIndex);
}

TEST(BVHAggregate, DegenerateSiblingContributesToLeafBounds) {
    // The line's centroid matches the triangle's. They share a leaf whose
    // near distance is 3 even though the non-degenerate face begins at 4.
    TriangleMesh mesh(
        Transform(), false, {0, 1, 2, 3, 4, 5},
        {{-1, -1, 4}, {1, -1, 4}, {0, 1, 4}, {0, 0, 3}, {0, 0, 4}, {0, 0, 5}}, {}, {}, {},
        {1, 2}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive face(tris[0], nullptr), line(tris[1], nullptr);
    BVHAggregate bvh({&face, &line}, 1);
    Ray ray(Point3f(.1f, 0, 0), Vector3f(0, 0, 1));
    EXPECT_TRUE(bvh.IntersectP(ray, 4));
    auto hit = bvh.Intersect(ray, 4);
    ASSERT_TRUE(hit.has_value());
    EXPECT_EQ(1, hit->intr.faceIndex);
}

TEST(BVHAggregate, SubnormalRayCrossesSlab) {
    // The ray reaches x=0 at t=1 and the first face at t=2. Its inverse
    // x direction overflows even though both distances are finite.
    Float dx = std::numeric_limits<Float>::min() / 16;
    Ray ray(Point3f(-dx, 0, 0), Vector3f(dx, 1, 0));
    // Exercise both the leaf-only root and a tree with interior nodes.
    for (int count : {1, 128}) {
        std::vector<Point3f> p;
        std::vector<int> indices;
        for (int i = 0; i < count; ++i) {
            Float y = 2 + 4 * i;
            p.push_back({0, y, -1});
            p.push_back({1, y, 0});
            p.push_back({0, y, 1});
            for (int j = 0; j < 3; ++j)
                indices.push_back(3 * i + j);
        }
        TriangleMesh mesh(Transform(), false, indices, p, {}, {}, {}, {}, Allocator());
        auto tris = Triangle::CreateTriangles(&mesh, Allocator());
        std::vector<SimplePrimitive> storage;
        std::vector<Primitive> prims;
        storage.reserve(count);
        for (Shape shape : tris) {
            storage.emplace_back(shape, nullptr);
            prims.push_back(&storage.back());
        }
        BVHAggregate bvh(std::move(prims), 1);
        EXPECT_TRUE(storage[0].IntersectP(ray, 4));
        EXPECT_FALSE(bvh.IntersectP(ray, 1));
        EXPECT_TRUE(bvh.IntersectP(ray, 4));
        auto hit = bvh.Intersect(ray, 4);
        EXPECT_TRUE(hit.has_value());
        if (hit)
            EXPECT_EQ(2, hit->tHit);
    }
}

TEST(KdTreeAggregate, CrossingAndParallelSplitPlane) {
    // The wide triangle forces the root split at x=0. Only the narrow
    // triangle can intersect at y=2. Mirror the scene to test both children.
    for (Float s : {Float(-1), Float(1)}) {
        TriangleMesh mesh(
            Transform(), false, {0, 1, 2, 3, 4, 5},
            {{-8 * s, 2, 2}, {0, 2, 2}, {0, 2, 3}, {0, 2, -1}, {s, 2, 0}, {0, 2, 1}}, {},
            {}, {}, {}, Allocator());
        auto tris = Triangle::CreateTriangles(&mesh, Allocator());
        SimplePrimitive wide(tris[0], nullptr), narrow(tris[1], nullptr);
        KdTreeAggregate tree({&wide, &narrow});
        for (Float dx :
             {Float(0), -Float(0), s * std::numeric_limits<Float>::min() / 16}) {
            // With nonzero dx the ray crosses x=0 at t=1 despite 1/dx
            // overflowing. With either signed zero it stays on the split.
            Ray ray(Point3f(-dx, 0, 0), Vector3f(dx, 1, 0));
            EXPECT_TRUE(narrow.IntersectP(ray, 4));
            EXPECT_FALSE(tree.IntersectP(ray, 1));
            EXPECT_TRUE(tree.IntersectP(ray, 4));
            auto hit = tree.Intersect(ray, 4);
            EXPECT_TRUE(hit.has_value());
            if (hit)
                EXPECT_EQ(2, hit->tHit);
        }
    }
}

TEST(KdTreeAggregate, CoplanarRayFindsCloserSibling) {
    // Below x=0 a hit at 3 precedes another split at 5. The other
    // root child shares the ray interval and contains a hit at 2.
    TriangleMesh mesh(Transform(), false, {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11},
                      {{0, 2, -1},
                       {1, 2, 0},
                       {0, 2, 1},
                       {0, 3, -1},
                       {-8, 3, 0},
                       {0, 3, 1},
                       {0, 5, -1},
                       {-8, 5, 0},
                       {0, 5, 1},
                       {0, 7, -1},
                       {-8, 7, 0},
                       {0, 7, 1}},
                      {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive a(tris[0], nullptr), b(tris[1], nullptr), c(tris[2], nullptr),
        d(tris[3], nullptr);
    KdTreeAggregate tree({&a, &b, &c, &d});
    for (Float dx : {Float(0), -Float(0)}) {
        Ray ray(Point3f(0, 0, 0), Vector3f(dx, 1, 0));
        auto hit = tree.Intersect(ray, 10);
        EXPECT_TRUE(hit.has_value());
        if (hit)
            EXPECT_EQ(2, hit->tHit);
    }
}

TEST(BVHAggregate, BilinearPatchTieOrder) {
    // A patch rejects an equal t, so the first of two overlapping patches wins.
    // Different centroids split on x. Identical centroids keep the input order.
    for (Float offset : {0.f, .5f}) {
        BilinearPatchMesh mesh(Transform(), false, {0, 1, 2, 3, 4, 5, 6, 7},
                               {{-1 - offset, -1, 0}, {1 - offset, -1, 0},
                                {-1 - offset, 1, 0}, {1 - offset, 1, 0},
                                {-1 + offset, -1, 0}, {1 + offset, -1, 0},
                                {-1 + offset, 1, 0}, {1 + offset, 1, 0}},
                               {}, {}, {13, 19}, nullptr, Allocator());
        auto patches = BilinearPatch::CreatePatches(&mesh, Allocator());
        SimplePrimitive left(patches[0], nullptr), right(patches[1], nullptr);
        BVHAggregate bvh({&left, &right});
        for (Float dx : {-.5f, .5f, 0.f, -0.f}) {
            Ray ray({-2 * dx, 0, -2}, {dx, 0, 1});
            auto hit = bvh.Intersect(ray, Infinity);
            ASSERT_TRUE(bool(hit));
            EXPECT_EQ(2, hit->tHit);
            EXPECT_EQ(offset > 0 && std::signbit(dx) ? 19 : 13, hit->intr.faceIndex);
        }
    }
}

TEST(BVHAggregate, CurveTieOrder) {
    // A curve accepts an equal t. Keep the two centerlines in the same
    // ray-normal plane so the second visited curve wins every time.
    Transform id;
    DiffuseMaterial left(nullptr, nullptr, nullptr), right(nullptr, nullptr, nullptr);
    for (Float offset : {0.f, .0625f}) {
        for (Float dx : {-.5f, .5f, 0.f, -0.f}) {
            DirectCurveBatch curves;
            DirectCurveState state;
            state.renderFromObject = state.objectFromRender = &id;
            for (int i = 0; i < 2; ++i) {
                Float x = i ? offset : -offset, z = -dx * x;
                Point3f cp[] = {{x, -1.5f, z}, {x, -.5f, z}, {x, .5f, z}, {x, 1.5f, z}};
                state.materialIndex = i;
                curves.PushParent(cp, .5f, .5f, curves.InternState(state), 0, 0);
            }
            BVHAggregate bvh({}, 1, BVHAggregate::SplitMethod::SAH, std::move(curves),
                             {&left, &right});
            Ray ray({-2 * dx, 0, -2}, Normalize(Vector3f(dx, 0, 1)));
            auto hit = bvh.Intersect(ray, Infinity);
            ASSERT_TRUE(bool(hit));
            Material expected = offset > 0 && std::signbit(dx) ? &left : &right;
            EXPECT_TRUE(hit->intr.material == expected);
        }
    }
}

TEST(BVHAggregate, MixedCurveTieOrder) {
    // Each mesh expands to two primitives. Their bounds and the flat curve
    // share a centroid, so the last declared shape wins the equal-t hit.
    const std::string header = R"(
Film "rgb" "integer xresolution" 1 "integer yresolution" 1
WorldBegin
MakeNamedMaterial "surface" "string type" "diffuse"
MakeNamedMaterial "strand" "string type" "diffuse"
)";
    const std::string mesh = R"(
NamedMaterial "surface"
Shape "trianglemesh" "integer indices" [0 1 2 0 2 1]
    "point3 P" [-1 -1 2  1 -1 2  0 1 2]
)";
    const std::string curve = R"(
NamedMaterial "strand"
Shape "curve" "string type" "flat" "float width" .5 "integer splitdepth" 0
    "point3 P" [0 -1.5 2  0 -.5 2  0 .5 2  0 1.5 2]
)";
    for (bool curveLast : {false, true}) {
        BasicScene scene;
        BasicSceneBuilder builder(&scene);
        ParseString(&builder, header + (curveLast ? mesh + curve : curve + mesh));
        scene.GetCamera();
        scene.GetSampler();
        NamedTextures textures = scene.CreateTextures();
        std::map<std::string, Material> named;
        std::vector<Material> materials;
        scene.CreateMaterials(textures, &named, &materials);
        Primitive aggregate = scene.CreateAggregate(textures, {}, {}, named, materials);
        auto hit = aggregate.Intersect(Ray({0, 0, 0}, {0, 0, 1}), Infinity);
        ASSERT_TRUE(bool(hit));
        EXPECT_EQ(2, hit->tHit);
        EXPECT_TRUE(hit->intr.material == named.at(curveLast ? "strand" : "surface"));
    }
}

TEST(BVHAggregate, CurveStateAcrossObjectDefinitions) {
    // Successive definitions can occupy the same builder allocation, but
    // each owns its own interned material and transform indices.
    BasicScene scene;
    BasicSceneBuilder builder(&scene);
    const std::string curve = R"(
Shape "curve" "integer splitdepth" 0 "point3 P" [0 -1.5 2  0 -.5 2  0 .5 2  0 1.5 2]
)";
    ParseString(&builder, R"(
Film "rgb" "integer xresolution" 1 "integer yresolution" 1
WorldBegin
ObjectBegin "first"
)" + curve + R"(
ObjectEnd
ObjectBegin "second"
)" + curve + "ObjectEnd\n");
    scene.GetCamera();
    scene.GetSampler();
    ASSERT_EQ(2u, scene.instanceDefinitions.size());
    for (const auto &entry : scene.instanceDefinitions) {
        const auto &definition = *entry.second;
        const auto &batch = definition.directCurves;
        ASSERT_EQ(1u, definition.shapes.size() + batch.Size());
        if (!batch.Empty())
            EXPECT_LT(batch[0].stateIdx, batch.states.size());
    }
}

TEST(KdTreeAggregate, MaterializedImportedCurveOrder) {
    // Three imported batches, each with a two-segment curve, an ordinary
    // shape, then a single-segment curve. Adjacent batches share a boundary.
    Transform id;
    Point3f cp[] = {{-1, 0, 0}, {-.5f, 0, 0}, {.5f, 0, 0}, {1, 0, 0}};
    DirectCurveBatch all;
    for (int i = 0; i < 3; ++i) {
        DirectCurveBatch imported;
        DirectCurveState state;
        state.renderFromObject = state.objectFromRender = &id;
        state.materialIndex = i % 2;
        uint32_t index = imported.InternState(state);
        imported.PushParent(cp, .1f, .1f, index, 1, 0);
        imported.BeginRun(1);
        imported.PushParent(cp, .1f, .1f, index, 0, 0);
        all.AppendMove(std::move(imported), i);
    }

    Sphere sphere(&id, &id, false, 1, -1, 1, 360);
    SimplePrimitive ordinary(&sphere, nullptr);
    DiffuseMaterial a(nullptr, nullptr, nullptr), b(nullptr, nullptr, nullptr);
    std::unique_ptr<KdTreeAggregate> tree(KdTreeAggregate::Create(
        {&ordinary, &ordinary, &ordinary}, ParameterDictionary(), std::move(all), {&a, &b}));
    const auto &prims = tree->Primitives();
    ASSERT_EQ(12u, prims.size());
    for (int i = 0; i < 3; ++i) {
        EXPECT_TRUE(prims[4 * i + 2] == Primitive(&ordinary));
        for (int slot : {0, 1, 3}) {
            auto *p = prims[4 * i + slot].Cast<SimplePrimitive>();
            EXPECT_TRUE(p->GetShape().Is<Curve>());
            EXPECT_TRUE(p->GetMaterial() == Material(i % 2 ? &b : &a));
        }
    }
}

TEST(BVHAggregate, SmallAdjacentTriangles) {
    // At unit distance the coarse axial error can exceed the projected
    // width, even though an axial ray has exactly zero transverse shear.
    const Float h = sizeof(Float) == 4 ? Float(0x1p-21) : Float(0x1p-51);
    TriangleMesh mesh(Transform(), false, {0, 1, 2, 0, 2, 3},
                      {{-h, -h, 1}, {h, -h, 1}, {h, h, 1}, {-h, h, 1}},
                      {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive a(tris[0], nullptr), b(tris[1], nullptr);
    FloatConstantTexture mask(1);
    GeometricPrimitive ma(tris[0], nullptr, nullptr, {}, &mask);
    GeometricPrimitive mb(tris[1], nullptr, nullptr, {}, &mask);
    BVHAggregate plain({&a, &b}), alpha({&ma, &mb});
    for (Float x : {-h / 2, Float(0), h / 2}) {
        Ray ray({x, 0, 0}, {0, 0, 1});
        EXPECT_EQ(x >= 0, a.IntersectP(ray, 2));
        EXPECT_EQ(x <= 0, b.IntersectP(ray, 2));
        for (const BVHAggregate *bvh : {&plain, &alpha}) {
            EXPECT_TRUE(bvh->IntersectP(ray, 2));
            EXPECT_FALSE(bvh->IntersectP(ray, .5f));
            auto hit = bvh->Intersect(ray, 2);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(1, hit->tHit);
            for (Float z : {Float(-1), Float(1)}) {
                Vector3f d(0, 0, z);
                EXPECT_FALSE(bvh->IntersectP(Ray({x, 0, 1}, d), 2));
                EXPECT_FALSE(bvh->IntersectP(hit->intr.SpawnRay(d), 2));
            }
        }
    }
}

TEST(BVHAggregate, LargeCoincidentLeafKeepsLastFace) {
    // The root swaps the first and last elements. All 65534 faces
    // in the right child then have one centroid and must stay one leaf.
    TriangleMesh mesh(
        Transform(), false, {0, 1, 2, 3, 4, 5, 3, 4, 5},
        {{-1, -1, 4}, {1, -1, 4}, {0, 2, 4}, {9, -1, 4}, {11, -1, 4}, {10, 2, 4}}, {}, {},
        {}, {1, 2, 3}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive left(tris[0], nullptr), right(tris[1], nullptr), last(tris[2], nullptr);
    std::vector<Primitive> prims(65536, &right);
    prims[0] = &last;
    prims[1] = prims.back() = &left;
    BVHAggregate bvh(std::move(prims), 1);
    for (int sign : {-1, 1}) {
        Ray ray(Point3f(10 - sign, 0, 0), Vector3f(sign * .25f, 0, 1));
        auto hit = bvh.Intersect(ray, 4);
        ASSERT_TRUE(hit.has_value());
        EXPECT_EQ(3, hit->intr.faceIndex);
    }
}

TEST(BVHAggregate, OverflowingSplitCosts) {
    // Distinct, finite bounds with unrepresentable surface areas. Building
    // the hierarchy must still terminate and retain the ordinary marker.
    const Float s = sizeof(Float) == 4 ? Float(0x1p80) : Float(0x1p560);
    TriangleMesh mesh(Transform(), false, {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11},
                      {{-1, -1, 2}, {1, -1, 2}, {0, 1, 2},
                       {s, 0, 2}, {2 * s, 0, 2}, {s, s, 2},
                       {3 * s, 0, 2}, {4 * s, 0, 2}, {3 * s, s, 2},
                       {5 * s, 0, 2}, {6 * s, 0, 2}, {5 * s, s, 2}},
                      {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive a(tris[0], nullptr), b(tris[1], nullptr);
    SimplePrimitive c(tris[2], nullptr), d(tris[3], nullptr);
    Ray ray({0, 0, 0}, {0, 0, 1});
    for (auto method : {BVHAggregate::SplitMethod::SAH, BVHAggregate::SplitMethod::HLBVH}) {
        BVHAggregate bvh({&a, &b, &c, &d}, 1, method);
        auto hit = bvh.Intersect(ray, 3);
        EXPECT_TRUE(bool(hit));
        if (hit)
            EXPECT_EQ(2, hit->tHit);
        EXPECT_TRUE(bvh.IntersectP(ray, 3));
        EXPECT_FALSE(bvh.IntersectP(ray, 1));
    }
}

TEST(BVHAggregate, ExtremeTriangleCoordinates) {
    Float large = sizeof(Float) == 4 ? Float(0x1p80) : Float(0x1p560);
    for (Float s : {Float(1), large, 1 / large}) {
        // Vary the transverse scales together and independently.
        for (Float z : {Float(1), s}) {
            TriangleMesh mesh(Transform(), false, {0, 1, 2},
                              {{-s, 2 * s, -z}, {s, 2 * s, -z}, {0, 2 * s, z}},
                              {}, {}, {}, {}, Allocator());
            auto tris = Triangle::CreateTriangles(&mesh, Allocator());
            SimplePrimitive tri(tris[0], nullptr);
            BVHAggregate bvh({&tri});
            FloatConstantTexture mask(1);
            GeometricPrimitive masked(tris[0], nullptr, nullptr, {}, &mask);
            BVHAggregate alpha({&masked});
            Ray ray({0, 0, 0}, {0, s, 0});
            for (Primitive prim : {Primitive(&tri), Primitive(&bvh), Primitive(&alpha)}) {
                EXPECT_FALSE(prim.IntersectP(ray, 1));
                EXPECT_FALSE(prim.IntersectP(Ray({2 * s, 0, 0}, ray.d), 3));
                EXPECT_TRUE(prim.IntersectP(ray, 3));
                auto hit = prim.Intersect(ray, 3);
                ASSERT_TRUE(hit.has_value());
                EXPECT_EQ(2, hit->tHit);
                EXPECT_EQ(Normal3f(0, -1, 0), hit->intr.n);
                EXPECT_EQ(hit->intr.n, hit->intr.shading.n);
            }
        }
    }
}

TEST(BVHAggregate, TinyObliqueTarget) {
    // Translation erases the transverse width at the two smaller scales.
    int power = sizeof(Float) == 4 ? 22 : 51;
    for (int extra : {0, 4, 32}) {
        Float h = std::ldexp(Float(1), -power - extra);
        Point3f a(-h, -h, 2), b(h, -h, 2), c(0, h, 2);
        Ray ray({0, -1, 0}, {0, 1, 2});
        auto hit = IntersectTriangle(ray, 1, a, b, c);
        ASSERT_TRUE(hit.has_value());
        EXPECT_EQ(1, hit->t);
        EXPECT_EQ(.5f, hit->b2);
        EXPECT_FALSE(IntersectTriangle(ray, 2, Point3f(-h, h, 2), Point3f(h, h, 2),
                                       Point3f(0, 2 * h, 2)));
        TriangleMesh mesh(Transform(), false, {0, 1, 2}, {a, b, c}, {}, {}, {}, {}, Allocator());
        auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
        SimplePrimitive plain(triangles[0], nullptr);
        FloatConstantTexture mask(1);
        GeometricPrimitive alpha(triangles[0], nullptr, nullptr, {}, &mask);
        for (Primitive prim : {Primitive(&plain), Primitive(&alpha)}) {
            BVHAggregate bvh({prim});
            EXPECT_TRUE(bvh.IntersectP(ray, 1));
            EXPECT_FALSE(bvh.IntersectP(ray, NextFloatDown(Float(1))));
            EXPECT_FALSE(bvh.IntersectP(Ray({h, -1, 0}, ray.d), 1));
            auto si = bvh.Intersect(ray, 1);
            ASSERT_TRUE(si.has_value());
            EXPECT_EQ(1, si->tHit);
        }
    }
}

TEST(BVHAggregate, SharedEdgeSplitOrder) {
    // The first two faces share only a diagonal. Off-axis faces force the
    // equal-count split and the kd-tree edge sort past their small ranges.
    std::vector<Point3f> points = {{-1, -1, 4}, {1, -1, 4}, {1, 1, 4}, {-1, 1, 4}};
    std::vector<int> indices = {0, 1, 2, 0, 2, 3};
    for (int x = 4; x <= 10; ++x) {
        for (int d = -1; d <= 1; ++d) {
            indices.push_back(int(points.size()));
            points.emplace_back(x + d, d == 0 ? 1 : -1, 4);
        }
    }
    TriangleMesh mesh(Transform(), false, indices, points, {}, {}, {},
                      {1, 2, 3, 4, 5, 6, 7, 8, 9}, Allocator());
    auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
    std::vector<SimplePrimitive> storage;
    for (Shape s : triangles) storage.emplace_back(s, nullptr);
    std::vector<Primitive> prims;
    for (auto &p : storage) prims.push_back(&p);
    // Both faces intersect the diagonal at t = 4. Equal centroids and
    // equal start edges have no prescribed order in nth_element and sort.
    // Exchanging just these faces leaves all split keys unchanged, so the
    // selected input slot must stay the same and its face ID must change.
    int bvhFace = 0, kdFace = 0;
    for (bool reverse : {false, true}) {
        if (reverse)
            std::swap(prims[0], prims[1]);
        BVHAggregate bvh({prims[0], prims[1], prims[2], prims[3]}, 1,
                         BVHAggregate::SplitMethod::EqualCounts);
        KdTreeAggregate kd(prims);
        auto check = [&](Primitive tree, int &diagonal) {
            for (Float x : {-.25f, 0.f, .25f}) {
                Ray ray({x, 0, 0}, {0, 0, 1});
                EXPECT_FALSE(tree.IntersectP(ray, NextFloatDown(Float(4))));
                EXPECT_TRUE(tree.IntersectP(ray, 4));
                auto hit = tree.Intersect(ray, Infinity);
                ASSERT_TRUE(hit.has_value());
                EXPECT_EQ(4, hit->tHit);
                int face = hit->intr.faceIndex;
                if (x != 0)
                    EXPECT_EQ(x < 0 ? 2 : 1, face);
                else if (reverse)
                    EXPECT_EQ(3 - diagonal, face);
                else {
                    ASSERT_TRUE(face == 1 || face == 2);
                    diagonal = face;
                }
            }
        };
        check(&bvh, bvhFace);
        check(&kd, kdFace);
    }
}

TEST(BVHAggregate, HLBVHUpperSplitOrdersTwoTreelets) {
    // The highest differing Morton bit orders these triangles by y. The
    // treelet centroids span more in x, so the upper SAH must split by x.
    TriangleMesh mesh(Transform(), false, {0, 1, 2, 3, 4, 5},
                      {{-2, -1, 4}, {1, -1, 4}, {-.5f, 1.5f, 4},
                       {-1, -1.5f, 4}, {2, -1.5f, 4}, {.5f, 1, 4}},
                      {}, {}, {}, {31, 41}, Allocator());
    auto faces = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive left(faces[0], nullptr), right(faces[1], nullptr);
    for (int limit : {1, 255})
        for (bool reverse : {false, true}) {
            std::vector<Primitive> prims = {&left, &right};
            if (reverse)
                std::swap(prims[0], prims[1]);
            BVHAggregate tree(prims, limit, BVHAggregate::SplitMethod::HLBVH);
            for (Float dx : {0.f, 1.f, -1.f}) {
                Ray ray({-dx, 0, 0}, {.25f * dx, 0, 1});
                auto hit = tree.Intersect(ray, Infinity);
                ASSERT_TRUE(hit.has_value());
                EXPECT_EQ(4, hit->tHit);
                EXPECT_EQ(dx < 0 ? 41 : 31, hit->intr.faceIndex);
                EXPECT_FALSE(tree.IntersectP(ray, NextFloatDown(Float(4))));
            }
        }
}

TEST(BVHAggregate, HLBVHUpperSplitComparesNormalizedCosts) {
    // The two raw costs differ by one binary32 ULP. Normalization ties
    // them in binary32 (the first split wins) but keeps them apart in binary64.
    TriangleMesh mesh(Transform(), false, {0, 1, 2, 3, 4, 5, 6, 7, 8},
                      {{-2.375f, -2, 4}, {1.625f, -2, 4}, {-.375f, 2, 4},
                       {-2, -2.625f, 4}, {2, -2.625f, 4}, {0, 1.375f, 4},
                       {-1.625f, -2, 4}, {2.3750005f, -2, 4}, {.375f, 2, 4}},
                      {}, {}, {}, {31, 41, 51}, Allocator());
    auto faces = Triangle::CreateTriangles(&mesh, Allocator());
    SimplePrimitive a(faces[0], nullptr), b(faces[1], nullptr), c(faces[2], nullptr);
    BVHAggregate tree({&a, &b, &c}, 1, BVHAggregate::SplitMethod::HLBVH);
    auto hit = tree.Intersect(Ray({0, 0, 0}, {0, 0, 1}), Infinity);
    ASSERT_TRUE(hit.has_value());
    EXPECT_EQ(4, hit->tHit);
    EXPECT_EQ(sizeof(Float) == 4 ? 31 : 41, hit->intr.faceIndex);
}

TEST(BVHAggregate, LargeShuffledGridPreservesEveryFace) {
    // A permutation of the grid crosses both Morton treelet boundaries
    // and the quantized cells of the lower treelets.
    constexpr int width = 128, count = width * 64;
    std::vector<Point3f> points;
    std::vector<int> indices, faces;
    for (int i = 0; i < count; ++i) {
        int cell = (i * 4051 + 17) % count;
        Float x = cell % width, y = cell / width;
        points.emplace_back(x, y, 4);
        points.emplace_back(x + .5f, y, 4);
        points.emplace_back(x, y + .5f, 4);
        for (int j = 0; j < 3; ++j)
            indices.push_back(3 * i + j);
        faces.push_back(cell + 1);
    }
    TriangleMesh mesh(Transform(), false, indices, points, {}, {}, {}, faces, Allocator());
    auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
    std::vector<SimplePrimitive> storage;
    for (Shape s : triangles)
        storage.emplace_back(s, nullptr);
    std::vector<Primitive> prims;
    for (auto &p : storage)
        prims.push_back(&p);
    for (auto method : {BVHAggregate::SplitMethod::SAH, BVHAggregate::SplitMethod::HLBVH}) {
        BVHAggregate tree(prims, 4, method);
        EXPECT_EQ(Bounds3f({0, 0, 4}, {127.5f, 63.5f, 4}), tree.Bounds());
        for (int i = 0; i < count; ++i) {
            Ray ray({i % width + .125f, i / width + .125f, 0}, {0, 0, 1});
            auto hit = tree.Intersect(ray, 4);
            ASSERT_TRUE(hit.has_value()) << i;
            ASSERT_EQ(i + 1, hit->intr.faceIndex);
            ASSERT_EQ(4, hit->tHit);
            ASSERT_FALSE(tree.IntersectP(ray, NextFloatDown(Float(4))));
        }
    }
}

TEST(Accelerator, FactoriesMatchBruteForce) {
    // Three depths overlap in projection. Vary both the split method and
    // the direction of traversal through the overlapping bounding boxes.
    std::vector<Transform> forward, inverse;
    for (Float z : {7.f, 3.f, 11.f})
        for (Float x : {-4.f, 4.f, 0.f}) {
            forward.push_back(Translate({x, 0, z}));
            inverse.push_back(Inverse(forward.back()));
        }
    std::vector<Sphere> spheres;
    for (size_t i = 0; i < forward.size(); ++i)
        spheres.emplace_back(&forward[i], &inverse[i], false, 1, -1, 1, 360);
    std::vector<SimplePrimitive> storage;
    for (Sphere &s : spheres)
        storage.emplace_back(&s, nullptr);
    std::vector<Primitive> prims;
    for (auto &p : storage)
        prims.push_back(&p);
    for (std::string method : {"sah", "hlbvh", "middle", "equal", "kdtree"}) {
        bool kd = method == "kdtree";
        ParsedParameter split(FileLoc{}), limit(FileLoc{});
        split.type = "string";
        split.name = "splitmethod";
        split.AddString(method);
        limit.type = "integer";
        limit.name = kd ? "maxprims" : "maxnodeprims";
        limit.AddInt(1);
        ParsedParameterVector params;
        if (!kd)
            params.push_back(&split);
        params.push_back(&limit);
        ParameterDictionary dict(params, RGBColorSpace::sRGB);
        Primitive tree = CreateAccelerator(kd ? "kdtree" : "bvh", prims, dict);
        EXPECT_EQ(kd, tree.Is<KdTreeAggregate>());
        EXPECT_EQ(!kd, tree.Is<BVHAggregate>());
        EXPECT_TRUE(limit.lookedUp);
        EXPECT_EQ(!kd, split.lookedUp);
        EXPECT_EQ(Bounds3f({-5, -1, 2}, {5, 1, 12}), tree.Bounds());
        for (Float z : {0.f, 5.f, 14.f})
            for (Float dz : {1.f, -1.f})
                for (int i = -11; i <= 11; ++i) {
                    Ray ray({i * .5f, .25f, z}, {0, 0, dz});
                    Float nearest = Infinity;
                    for (Primitive p : prims)
                        if (auto hit = p.Intersect(ray, Infinity))
                            nearest = std::min(nearest, hit->tHit);
                    for (Float tMax : {Float(1), Float(4), Infinity}) {
                        bool expected = nearest != Infinity && nearest <= tMax;
                        EXPECT_EQ(expected, tree.IntersectP(ray, tMax)) << method;
                        auto hit = tree.Intersect(ray, tMax);
                        EXPECT_EQ(expected, hit.has_value()) << method;
                        if (hit)
                            EXPECT_EQ(nearest, hit->tHit) << method;
                    }
                }
        if (kd)
            delete tree.Cast<KdTreeAggregate>();
        else
            delete tree.Cast<BVHAggregate>();
    }
}
