// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/cpu/aggregates.h>
#include <pbrt/testparams.h>
#include <pbrt/pbrt.h>

#include <pbrt/bssrdf.h>
#include <pbrt/interaction.h>
#include <pbrt/lights.h>
#include <pbrt/shapes.h>
#include <pbrt/util/loopsubdiv.h>
#include <pbrt/util/lowdiscrepancy.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/mesh.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>

#include <cmath>
#include <functional>

using namespace pbrt;

static Float pExp(RNG &rng, Float exp = 8.) {
    Float logu = Lerp(rng.Uniform<Float>(), -exp, exp);
    return std::pow(10, logu);
}

static Float pUnif(RNG &rng, Float range = 10.) {
    return Lerp(rng.Uniform<Float>(), -range, range);
}

// Above the old 16K parallel threshold, every face contributes to v0.
// Compare the ordered sum, not just the length of the resulting normal.
TEST(TriQuadMesh, OrderedNormalsAtSharedVertex) {
    TriQuadMesh mesh;
    mesh.p.emplace_back(0, 0, 0);
    mesh.p.emplace_back(1, 0, 0);
    Normal3f sum(0, 0, 0);
    for (int i = 0; i < 20003; ++i) {
        int v = int(mesh.p.size());
        mesh.p.emplace_back(0, 1 + i % 13, (i * 37) % 97 - 48);
        mesh.triIndices.insert(mesh.triIndices.end(), {0, 1, v});
        Vector3f a = mesh.p[1] - mesh.p[0], b = mesh.p[v] - mesh.p[1];
        sum += Normalize(Normal3f(Cross(a, b)));
    }
    Normal3f expected = Normalize(sum);
    for (int repeat = 0; repeat < 3; ++repeat) {
        mesh.ComputeNormals();
        EXPECT_EQ(expected, mesh.n[0]);
        EXPECT_EQ(expected, mesh.n[1]);
    }
}

TEST(TriQuadMesh, DisplaceExtremeEdgeLengthGuards) {
    // Tiny edgeLength where maxDist^2 underflows to 0 in FP32.
    {
        TriQuadMesh mesh;
        Float s = Float(1e-26);
        mesh.p = {Point3f(0, 0, 0), Point3f(s, 0, 0), Point3f(0, s, 0)};
        mesh.uv = {Point2f(0, 0), Point2f(1, 0), Point2f(0, 1)};
        mesh.triIndices = {0, 1, 2};
        auto noop = [](Point3f *, const Normal3f *, const Point2f *, int) {};
        TriQuadMesh out = mesh.DisplaceSq(
            [](Point3f a, Point3f b) { return DistanceSquared(a, b); }, Float(1e-25), noop);
        EXPECT_EQ(out.triIndices.size(), size_t(3));
        for (const Point3f &pt : out.p)
            EXPECT_TRUE(std::isfinite(pt.x) && std::isfinite(pt.y) && std::isfinite(pt.z));
    }

    // Huge edgeLength where maxDist^2 overflows to +Inf in FP32.
    {
        TriQuadMesh mesh;
        Float s = Float(3e25);
        mesh.p = {Point3f(0, 0, 0), Point3f(s, 0, 0), Point3f(0, s, 0)};
        mesh.uv = {Point2f(0, 0), Point2f(1, 0), Point2f(0, 1)};
        mesh.triIndices = {0, 1, 2};
        auto safeLen = [](Point3f a, Point3f b) -> Float {
            Vector3f d = b - a;
            Float m = std::max(std::abs(d.x), std::max(std::abs(d.y), std::abs(d.z)));
            if (m == 0 || !std::isfinite(m))
                return m;
            Float sx = d.x / m, sy = d.y / m, sz = d.z / m;
            return m * std::sqrt(sx * sx + sy * sy + sz * sz);
        };
        auto noop = [](Point3f *, const Normal3f *, const Point2f *, int) {};
        TriQuadMesh out = mesh.Displace(safeLen, Float(1e25), noop);
        EXPECT_GT(out.triIndices.size(), size_t(3));
        for (const Point3f &pt : out.p)
            EXPECT_TRUE(std::isfinite(pt.x) && std::isfinite(pt.y) && std::isfinite(pt.z));
        for (size_t i = 0; i < out.triIndices.size(); i += 3) {
            Point3f a = out.p[out.triIndices[i]];
            Point3f b = out.p[out.triIndices[i + 1]];
            Point3f c = out.p[out.triIndices[i + 2]];
            EXPECT_LT(safeLen(a, b), Float(1e25));
            EXPECT_LT(safeLen(b, c), Float(1e25));
            EXPECT_LT(safeLen(c, a), Float(1e25));
        }
    }
}

TEST(TriQuadMesh, ParallelDisplacementKeepsFaceOrder) {
    // Identical independent patches force both refinement paths. Adjacent
    // faces finish at different depths, so level order changes the normals.
    auto displace = [](int count) {
        TriQuadMesh m;
        for (int i = 0; i < count; ++i) {
            int base = int(m.p.size());
            m.p.insert(m.p.end(), {{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, .2f, .1f}});
            m.uv.insert(m.uv.end(), {{0, 0}, {1, 0}, {1, 1}, {0, 1}});
            for (int k : {0, 1, 2, 0, 2, 3})
                m.triIndices.push_back(base + k);
            m.triFaceIndices.push_back(2 * i);
            m.triFaceIndices.push_back(2 * i + 1);
        }
        return m.DisplaceInRenderSpace(
            Transform(), .55f,
            [](Point3f *p, const Normal3f *, const Point2f *uv, int n) {
                for (int i = 0; i < n; ++i)
                    p[i].z += uv[i].x * uv[i].y + uv[i].x * uv[i].x;
            });
    };
    constexpr int count = 2304;
    TriQuadMesh patch = displace(1), many = displace(count);
    // Growing the parallel edge map must preserve the old split points.
    // Vertex numbers may differ, but adjacent faces must reuse the same index.
    ASSERT_EQ(14u, patch.p.size());
    ASSERT_EQ(17u * 3, patch.triIndices.size());
    ASSERT_EQ(17u, patch.triFaceIndices.size());
    ASSERT_EQ(patch.p.size(), patch.n.size());
    ASSERT_EQ(patch.p.size(), patch.uv.size());
    ASSERT_EQ(patch.p.size() * count, many.p.size());
    ASSERT_EQ(patch.triIndices.size() * count, many.triIndices.size());
    ASSERT_EQ(many.triIndices.size(), 3 * many.triFaceIndices.size());
    ASSERT_EQ(many.p.size(), many.n.size());
    ASSERT_EQ(many.p.size(), many.uv.size());
    std::vector<int> remap(many.p.size(), -1);
    for (size_t i = 0; i < many.triIndices.size(); ++i) {
        size_t copy = i / patch.triIndices.size(), k = i % patch.triIndices.size();
        int a = patch.triIndices[k], b = many.triIndices[i];
        ASSERT_LT(size_t(a), patch.p.size());
        ASSERT_LT(size_t(b), many.p.size());
        int &index = remap[copy * patch.p.size() + a];
        if (index == -1)
            index = b;
        ASSERT_EQ(index, b);
        ASSERT_EQ(many.triFaceIndices[i / 3], int(2 * copy) + patch.triFaceIndices[k / 3]);
        ASSERT_EQ(many.p[b], patch.p[a]);
        ASSERT_EQ(many.n[b], patch.n[a]);
        ASSERT_EQ(many.uv[b], patch.uv[a]);
    }
}

TEST(TriQuadMesh, DeepRefinementSharesEveryDiagonalVertex) {
    TriQuadMesh mesh;
    mesh.p = {{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}};
    mesh.uv = {{0, 0}, {1, 0}, {1, 1}, {0, 1}};
    mesh.triIndices = {0, 1, 2, 0, 2, 3};
    mesh.triFaceIndices = {17, 29};
    // Edges equal to the threshold split once more. Refining the second
    // half must reuse the diagonal vertices even after the edge table grows.
    auto refined = mesh.DisplaceInRenderSpace(
        Transform(), Float(1) / 32, [](Point3f *p, const Normal3f *, const Point2f *uv,
                                       int count) {
            for (int i = 0; i < count; ++i)
                p[i].z = uv[i].x + uv[i].y;
        });
    ASSERT_EQ(65u * 65, refined.p.size());
    ASSERT_EQ(refined.p.size(), refined.uv.size());
    ASSERT_EQ(2u * 64 * 64, refined.triFaceIndices.size());
    ASSERT_EQ(3 * refined.triFaceIndices.size(), refined.triIndices.size());
    int diagonal[65] = {};
    for (size_t i = 0; i < refined.triIndices.size(); ++i) {
        int index = refined.triIndices[i];
        ASSERT_LT(size_t(index), refined.p.size());
        Point2f uv = refined.uv[index];
        ASSERT_EQ(Point3f(uv.x, uv.y, uv.x + uv.y), refined.p[index]);
        int face = refined.triFaceIndices[i / 3];
        ASSERT_EQ(i / 3 < 64 * 64 ? 17 : 29, face);
        if (uv.x == uv.y) {
            int k = int(64 * uv.x);
            ASSERT_GE(k, 0);
            ASSERT_LE(k, 64);
            ASSERT_EQ(k, 64 * uv.x);
            if (diagonal[k] == 0)
                diagonal[k] = index + 1;
            ASSERT_EQ(diagonal[k], index + 1);
        } else
            ASSERT_EQ(uv.x > uv.y ? 17 : 29, face);
    }
    for (int index : diagonal)
        EXPECT_GT(index, 0);
}

TEST(TriQuadMesh, RenderSpaceDisplacement) {
    TriQuadMesh mesh;
    Float limit = Float(1) / 10;
    mesh.p = {Point3f(0, 0, 0), Point3f(NextFloatDown(limit), 0, 0),
              Point3f(limit / 2, limit / 4, 0)};
    mesh.uv = {Point2f(0, 0), Point2f(1, 0), Point2f(0, 1)};
    mesh.triIndices = {0, 1, 2};
    auto noop = [](Point3f *, const Normal3f *, const Point2f *, int) {};
    auto split = mesh.DisplaceInRenderSpace(Translate(Vector3f(256, 0, 0)), limit, noop);
    EXPECT_EQ(4u, split.p.size());
    EXPECT_EQ(6u, split.triIndices.size());

    mesh.p = {Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(0, 7, 1)};
    auto flat = mesh.DisplaceInRenderSpace(Transform(), Float(10), noop);
    Normal3f face = Normalize(Normal3f(0, -1, 7));
    ASSERT_EQ(3u, flat.n.size());
    EXPECT_EQ(Normalize(face), flat.n[0]);
}

TEST(TriQuadMesh, DisplaceDeterministicNormals) {
    TriQuadMesh mesh;
    mesh.p = {Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(1, 1, 0), Point3f(0, 1, 0)};
    mesh.uv = {Point2f(0, 0), Point2f(1, 0), Point2f(1, 1), Point2f(0, 1)};
    mesh.triIndices = {0, 1, 2, 0, 2, 3};
    auto dispFn = [](Point3f *p, const Normal3f *n, const Point2f *uv, int nv) {
        for (int i = 0; i < nv; ++i) {
            Float d = Float(0.05) * std::sin(Float(17) * uv[i].x) *
                      std::cos(Float(13) * uv[i].y);
            p[i] += Vector3f(d * n[i]);
        }
    };
    auto distFn = [](Point3f a, Point3f b) { return Distance(a, b); };
    TriQuadMesh out0 = mesh.Displace(distFn, Float(0.01), dispFn);
    ASSERT_GE(out0.triIndices.size() / 3, size_t(16384));
    TriQuadMesh out1 = mesh.Displace(distFn, Float(0.01), dispFn);
    ASSERT_EQ(out0.n.size(), out1.n.size());
    for (size_t i = 0; i < out0.n.size(); ++i) {
        EXPECT_EQ(out0.n[i], out1.n[i]);
    }
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Triangle, CosineWarpShadowEndpoint) {
    Transform identity;
    std::vector<int> indices = {0, 1, 2};
    std::vector<Point3f> vertices = {{-2, 2.4f, 4}, {1, 2.4f, 4}, {1, 2.4f, 6}};
    TriangleMesh mesh(identity, false, indices, vertices, {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    Point3f p(.621968746f, -1.59999919f, 3.87044764f);
    Normal3f n(0, 1, 0);
    auto ss = tris[0].Sample(ShapeSampleContext(p, n, n, 0), {.684673131f, .934282303f});
    ASSERT_TRUE(ss.has_value());
    EXPECT_EQ(ss->intr.p(), Point3f(0.0994434953f, 2.4000001f, 5.31996727f));
    EXPECT_EQ(ss->pdf, 5.83415937f);
}
#endif

TEST(TriQuadMesh, SharedSplitPoint) {
    TriQuadMesh mesh;
    mesh.p = {{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}};
    mesh.uv = {{0, 0}, {1, 0}, {1, 1}, {0, 1}};
    mesh.triIndices = {0, 1, 2, 0, 2, 3};
    mesh.triFaceIndices = {11, 29};
    // Only the shared diagonal is longer than the subdivision threshold.
    auto result = mesh.Displace(
        [](Point3f a, Point3f b) { return Distance(a, b); }, Float(1.25),
        [](Point3f *p, const Normal3f *, const Point2f *uv, int n) {
            for (int i = 0; i < n; ++i)
                p[i].z = uv[i].x * uv[i].y;
        });
    ASSERT_EQ(5u, result.p.size());
    ASSERT_EQ(5u, result.uv.size());
    EXPECT_EQ(Point3f(.5, .5, .25), result.p[4]);
    EXPECT_EQ(Point2f(.5, .5), result.uv[4]);
    ASSERT_EQ(12u, result.triIndices.size());
    ASSERT_EQ(4u, result.triFaceIndices.size());
    for (int i = 0; i < 4; ++i) {
        EXPECT_EQ(i < 2 ? 11 : 29, result.triFaceIndices[i]);
        int uses = 0;
        for (int j = 0; j < 3; ++j)
            uses += result.triIndices[3 * i + j] == 4;
        EXPECT_EQ(1, uses);
    }
}

TEST(Triangle, SharedEdgeCoverage) {
    // Rays on the shared diagonal (including its endpoints) must hit both
    // triangles. One representable value to either side selects just one.
    for (int k = 0; k < 3; ++k) {
        auto point = [k](Float x, Float y, Float z = 0) {
            return Permute(Point3f(x, y, z), {k, (k + 1) % 3, (k + 2) % 3});
        };
        Point3f a = point(0, 0), b = point(1, 0), c = point(1, 1), d = point(0, 1);
        for (int side : {-1, 1}) {
            for (Float y : {Float(0), NextFloatDown(Float(.5)), Float(.5),
                            NextFloatUp(Float(.5)), Float(1)}) {
                Float x = y == 0 || y == 1 ? y : Float(.5);
                Ray ray(point(x, y, side), Vector3f(point(0, 0, -side)));
                auto check = [&](Point3f p, Point3f q, Point3f r, bool expected) {
                    auto hit = IntersectTriangle(ray, 1, p, q, r);
                    EXPECT_EQ(expected, hit.has_value());
                    if (hit)
                        EXPECT_EQ(1, hit->t);
                    EXPECT_FALSE(IntersectTriangle(ray, NextFloatDown(Float(1)), p, q, r));
                };
                check(a, b, c, y <= x);
                check(c, b, a, y <= x);
                check(a, c, d, y >= x);
                check(d, c, a, y >= x);
            }
        }
    }
}

#if 0
// This fails on github's ubuntu-latest servers for reasons unknown :-(
TEST(Triangle, Watertight) {
    RNG rng(12111);
    int nTheta = 16, nPhi = 16;
    ASSERT_GE(nTheta, 3);
    ASSERT_GE(nPhi, 4);

    // Make a triangle mesh representing a triangulated sphere (with
    // vertices randomly offset along their normal), centered at the
    // origin.
    int nVertices = nTheta * nPhi;
    std::vector<Point3f> vertices;
    for (int t = 0; t < nTheta; ++t) {
        Float theta = Pi * (Float)t / (Float)(nTheta - 1);
        Float cosTheta = std::cos(theta);
        Float sinTheta = std::sin(theta);
        for (int p = 0; p < nPhi; ++p) {
            Float phi = 2 * Pi * (Float)p / (Float)(nPhi - 1);
            Float radius = 1;
            // Make sure all of the top and bottom vertices are coincident.
            if (t == 0)
                vertices.push_back(Point3f(0, 0, radius));
            else if (t == nTheta - 1)
                vertices.push_back(Point3f(0, 0, -radius));
            else if (p == nPhi - 1)
                // Close it up exactly at the end
                vertices.push_back(vertices[vertices.size() - (nPhi - 1)]);
            else {
                radius += 5 * rng.Uniform<Float>();
                vertices.push_back(Point3f(0, 0, 0) +
                                   radius * SphericalDirection(sinTheta, cosTheta, phi));
            }
        }
    }
    EXPECT_EQ(nVertices, vertices.size());

    std::vector<int> indices;
    // fan at top
    auto offset = [nPhi](int t, int p) { return t * nPhi + p; };
    for (int p = 0; p < nPhi - 1; ++p) {
        indices.push_back(offset(0, 0));
        indices.push_back(offset(1, p));
        indices.push_back(offset(1, p + 1));
    }

    // quads in the middle rows
    for (int t = 1; t < nTheta - 2; ++t) {
        for (int p = 0; p < nPhi - 1; ++p) {
            indices.push_back(offset(t, p));
            indices.push_back(offset(t + 1, p));
            indices.push_back(offset(t + 1, p + 1));

            indices.push_back(offset(t, p));
            indices.push_back(offset(t + 1, p + 1));
            indices.push_back(offset(t, p + 1));
        }
    }

    // fan at bottom
    for (int p = 0; p < nPhi - 1; ++p) {
        indices.push_back(offset(nTheta - 1, 0));
        indices.push_back(offset(nTheta - 2, p));
        indices.push_back(offset(nTheta - 2, p + 1));
    }

    Transform identity;
    TriangleMesh mesh(identity, false, indices, vertices, {}, {}, {}, {});
    pstd::vector<Shape> tris = Triangle::CreateTriangles(&mesh, Allocator());

    for (int i = 0; i < 100000; ++i) {
        RNG rng(i);
        // Choose a random point in sphere of radius 0.5 around the origin.
        Point2f u;
        u[0] = rng.Uniform<Float>();
        u[1] = rng.Uniform<Float>();
        Point3f p = Point3f(0, 0, 0) + Float(0.5) * SampleUniformSphere(u);

        // Choose a random direction.
        u[0] = rng.Uniform<Float>();
        u[1] = rng.Uniform<Float>();
        Ray r(p, SampleUniformSphere(u));
        int nHits = 0;
        for (const auto &tri : tris) {
            if (tri.Intersect(r))
                ++nHits;
        }
        EXPECT_GE(nHits, 1);

        // Now tougher: shoot directly at a vertex.
        Point3f pVertex = vertices[rng.Uniform<uint32_t>(vertices.size())];
        r.d = pVertex - r.o;
        nHits = 0;
        for (const auto &tri : tris) {
            if (tri.Intersect(r).has_value())
                ++nHits;
        }
        EXPECT_GE(nHits, 1) << pVertex;
    }
}
#endif

Triangle *GetRandomTriangle(std::function<Float()> value) {
    // Triangle vertices
    Point3f v[3];
    for (int j = 0; j < 3; ++j)
        for (int k = 0; k < 3; ++k)
            v[j][k] = value();

    if (LengthSquared(Cross(v[1] - v[0], v[2] - v[0])) < 1e-20)
        // Don't into trouble with ~degenerate triangles.
        return nullptr;

    // Create the corresponding Triangle.
    static Transform identity;
    int indices[3] = {0, 1, 2};
    // Leaks...
    TriangleMesh *mesh = new TriangleMesh(identity, false, {indices, indices + 3},
                                          {v, v + 3}, {}, {}, {}, {},
                                          Allocator());
    pstd::vector<Shape> triVec = Triangle::CreateTriangles(mesh, Allocator());
    EXPECT_EQ(1, triVec.size());
    return triVec[0].CastOrNullptr<Triangle>();
}

TEST(Triangle, ScaledLightAreaAndPDF) {
    // The cross product and its length are representable, but squaring
    // the cross product can underflow or overflow.
    int power = sizeof(Float) == 4 ? 40 : 280;
    for (int e : {-power, power}) {
        Float s = std::ldexp(Float(1), e);
        Float area = 2 * s * s;
        TriangleMesh mesh(Transform(), false, {0, 1, 2},
                          {{-s, -s, 2}, {s, -s, 2}, {0, s, 2}},
                          {}, {}, {}, {}, Allocator());
        auto triangles = Triangle::CreateTriangles(&mesh, Allocator());
        const Triangle *tri = triangles[0].Cast<Triangle>();
        ASSERT_EQ(area, tri->Area()) << e;
        EXPECT_EQ(1, tri->NormalBounds().w.z);
        auto sample = tri->Sample(Point2f(.3f, .4f));
        ASSERT_TRUE(sample.has_value());
        EXPECT_EQ(1 / area, sample->pdf);
        EXPECT_EQ(1 / area, tri->PDF(sample->intr));
        EXPECT_EQ(1, sample->intr.n.z);
        Ray ray(Point3f(0, 0, 0), Vector3f(0, 0, 1));
        auto hit = tri->Intersect(ray, 3);
        ASSERT_TRUE(hit.has_value());
        EXPECT_EQ(2, hit->tHit);
        EXPECT_EQ(1, hit->intr.n.z);
        if (e < 0) {
            ShapeSampleContext ctx(ray.o, Normal3f(), Normal3f(), 0);
            EXPECT_EQ(4 / area, tri->PDF(ctx, ray.d));
            auto direct = tri->Sample(ctx, Point2f(.3f, .4f));
            ASSERT_TRUE(direct.has_value());
            EXPECT_EQ(4 / area, direct->pdf);
        }
    }
}

TEST(Triangle, TinyObliqueTarget) {
    // All inputs are exact. With the smaller widths the y coordinates
    // round to the same number when the ray origin is subtracted.
    int power = sizeof(Float) == 4 ? 22 : 51;
    for (int extra : {0, 4, 32}) {
        Float h = std::ldexp(Float(1), -power - extra);
        Point3f a(-h, -h, 2), b(h, -h, 2), c(0, h, 2);
        Ray ray(Point3f(0, -1, 0), Vector3f(0, 1, 2));
        auto hit = IntersectTriangle(ray, 1, a, b, c);
        ASSERT_TRUE(hit.has_value()) << extra;
        EXPECT_EQ(1, hit->t);
        EXPECT_EQ(.5f, hit->b2);
        EXPECT_FALSE(IntersectTriangle(ray, NextFloatDown(Float(1)), a, b, c));
        EXPECT_FALSE(IntersectTriangle(Ray(Point3f(h, -1, 0), ray.d), 1, a, b, c));
        EXPECT_FALSE(IntersectTriangle(ray, 2, Point3f(-h, h, 2), Point3f(h, h, 2),
                                      Point3f(0, 2 * h, 2)));
    }
}

TEST(Triangle, TransverseShearBound) {
    // Exercise both ordinary and exponent-scaled projections. An axial
    // ray has no transverse shear even when the hit is many widths away.
    int limit = sizeof(Float) == 4 ? 120 : 950;
    int near = sizeof(Float) == 4 ? 20 : 48;
    for (int power : {-limit, -near - 3, -near, 0, near, limit}) {
        Float h = std::ldexp(Float(1), power);
        for (int axis = 0; axis < 3; ++axis) {
            int x = (axis + 1) % 3, y = (axis + 2) % 3;
            auto point = [=](Float u, Float v, Float w) {
                Point3f p;
                p[x] = u;
                p[y] = v;
                p[axis] = w;
                return p;
            };
            Point3f a = point(-h, -h, 2), b = point(h, -h, 2), c = point(0, h, 2);
            Vector3f d(point(0, 0, 1));
            Ray ray(Point3f(0, 0, 0), d);
            auto hit = IntersectTriangle(ray, 2, a, b, c);
            ASSERT_TRUE(hit.has_value()) << power << " axis " << axis;
            EXPECT_EQ(2, hit->t);
            EXPECT_EQ(.25f, hit->b0);
            EXPECT_EQ(.25f, hit->b1);
            EXPECT_EQ(.5f, hit->b2);
            EXPECT_FALSE(IntersectTriangle(ray, NextFloatDown(Float(2)), a, b, c));
            EXPECT_FALSE(IntersectTriangle(Ray(point(h, 0, 0), d), 3, a, b, c));
            for (Vector3f out : {d, -d})
                EXPECT_FALSE(IntersectTriangle(Ray(point(0, 0, 2), out), 3, a, b, c));
        }
    }
}

TEST(Triangle, Reintersect) {
    for (int i = 0; i < 1000; ++i) {
        RNG rng(i);
        Shape tri = GetRandomTriangle([&]() { return pExp(rng); });
        if (!tri)
            continue;

        // Sample a point on the triangle surface to shoot the ray toward.
        Point2f u;
        u[0] = rng.Uniform<Float>();
        u[1] = rng.Uniform<Float>();
        auto ts = tri.Sample(u);
        ASSERT_TRUE(ts.has_value());

        // Choose a ray origin.
        Point3f o;
        for (int j = 0; j < 3; ++j)
            o[j] = pExp(rng);

        // Intersect the ray with the triangle.
        Ray r(o, ts->intr.p() - o);
        auto si = tri.Intersect(r);
        if (!si)
            // We should almost always find an intersection, but rarely
            // miss, due to round-off error. Just do another go-around in
            // this case.
            continue;
        SurfaceInteraction &isect = si->intr;

        // Now trace a bunch of rays leaving the intersection point.
        for (int j = 0; j < 1000; ++j) {
            // Random direction leaving the intersection point.
            Point2f u;
            u[0] = rng.Uniform<Float>();
            u[1] = rng.Uniform<Float>();
            Vector3f w = SampleUniformSphere(u);
            Ray rOut = isect.SpawnRay(w);
            EXPECT_FALSE(tri.IntersectP(rOut));
            EXPECT_FALSE(tri.Intersect(rOut).has_value());

            // Choose a random point to trace rays to.
            Point3f p2;
            for (int k = 0; k < 3; ++k)
                p2[k] = pExp(rng);
            rOut = isect.SpawnRayTo(p2);

            EXPECT_FALSE(tri.IntersectP(rOut, 1));
            EXPECT_FALSE(tri.Intersect(rOut, 1).has_value());
        }
    }
}

// Checks the closed-form solid angle computation for triangles against a
// Monte Carlo estimate of it.
TEST(Triangle, SolidAngle) {
    for (int i = 0; i < 50; ++i) {
        const Float range = 10;
        RNG rng(100 + i);  // Use different triangles than the Triangle/Sample test.
        Triangle *tri = GetRandomTriangle([&]() { return pUnif(rng, range); });
        if (!tri)
            continue;

        // Ensure that the reference point isn't too close to the
        // triangle's surface (which makes the Monte Carlo stuff have more
        // variance, thus requiring more samples).
        Point3f pc{pUnif(rng, range), pUnif(rng, range), pUnif(rng, range)};
        pc[rng.Uniform<uint32_t>() % 3] =
            rng.Uniform<Float>() > .5 ? (-range - 3) : (range + 3);

        // Compute a reference value using Triangle::Sample()
        const int count = 64 * 1024;
        ShapeSampleContext ctx(pc, Normal3f(), Normal3f(), 0);
        double triSampleEstimate = 0;
        for (int j = 0; j < count; ++j) {
            Point2f u{RadicalInverse(0, j), RadicalInverse(1, j)};
            auto ss = tri->Sample(ctx, u);
            ASSERT_TRUE(ss.has_value());
            EXPECT_GT(ss->pdf, 0);
            triSampleEstimate += 1. / (count * ss->pdf);
        }

        auto error = [](Float a, Float b) {
            if (std::abs(a) < 1e-4 || std::abs(b) < 1e-4)
                return std::abs(a - b);
            return std::abs((a - b) / b);
        };

        // Now compute the subtended solid angle of the triangle in closed
        // form.
        Float sphericalArea = tri->SolidAngle(pc);

        EXPECT_LT(error(sphericalArea, triSampleEstimate), .015)
            << "spherical area: " << sphericalArea
            << ", tri sampling: " << triSampleEstimate << ", pc = " << pc
            << ", tri index " << i;
    }
}

// Check for incorrect self-intersection: assumes that the shape is convex,
// such that if the dot product of an outgoing ray and the surface normal
// at a point is positive, then a ray leaving that point in that direction
// should never intersect the shape.
static int TestReintersectConvex(Shape shape, RNG &rng) {
    // Ray origin
    Point3f o;
    for (int c = 0; c < 3; ++c)
        o[c] = pExp(rng);

    // Destination: a random point in the shape's bounding box.
    Bounds3f bbox = shape.Bounds();
    Point3f t;
    for (int c = 0; c < 3; ++c)
        t[c] = rng.Uniform<Float>();
    Point3f p2 = bbox.Lerp(t);

    // Ray to intersect with the shape.
    Ray r(o, p2 - o);
    if (rng.Uniform<Float>() < .5)
        r.d = Normalize(r.d);

    // We should usually (but not always) find an intersection.
    auto si = shape.Intersect(r);
    if (!si)
        return 0;
    SurfaceInteraction &isect = si->intr;

    // Now trace a bunch of rays leaving the intersection point.
    int n = 0;
    for (int j = 0; j < 1000; ++j) {
        // Random direction leaving the intersection point.
        Point2f u;
        u[0] = rng.Uniform<Float>();
        u[1] = rng.Uniform<Float>();
        Vector3f w = SampleUniformSphere(u);
        // Make sure it's in the same hemisphere as the surface normal.
        w = FaceForward(w, isect.n);
        Ray rOut = isect.SpawnRay(w);

        if (shape.IntersectP(rOut))
            ++n;
        if (shape.Intersect(rOut).has_value())
            ++n;

        // Choose a random point to trace rays to.
        Point3f p2;
        for (int c = 0; c < 3; ++c)
            p2[c] = pExp(rng);
        // Make sure that the point we're tracing rays toward is in the
        // hemisphere about the intersection point's surface normal.
        w = p2 - isect.p();
        w = FaceForward(w, isect.n);
        p2 = isect.p() + w;
        rOut = isect.SpawnRayTo(p2);

        if (shape.IntersectP(rOut, 1))
            ++n;
        if (shape.Intersect(rOut, 1).has_value())
            ++n;
    }

    return n;
}

static Transform randomTransform(RNG &rng) {
    Transform t;
    auto rr = [&rng]() { return -10. + 20. * rng.Uniform<Float>(); };
    auto rt = [&rng]() {
        Float f = pExp(rng);
        return rng.Uniform<Float>() > .5 ? f : -f;
    };

    for (int i = 0; i < 1; ++i) {
        const Float s[3] = {pExp(rng, 4), pExp(rng, 4), pExp(rng, 4)};
        t = t * Scale(s[0], s[1], s[2]);
        t = t * Translate(Vector3f{rt(), rt(), rt()});
        Point2f u{rng.Uniform<Float>(), rng.Uniform<Float>()};
        t = t * Rotate(rr() * 20., SampleUniformSphere(u));
    }
    return t;
}

TEST(FullSphere, ExtremeRadiusNormals) {
    // The hit is representable even when the fourth power of the radius
    // or the cross product of the tangents is out of range.
    constexpr int large = sizeof(Float) == 4 ? 62 : 510;
    constexpr int quarter = sizeof(Float) == 4 ? 32 : 256;
    for (int exponent : {-large, -quarter - 3, quarter, large}) {
        Float r = std::ldexp(Float(1), exponent);
        for (Transform toRender : {Transform(), Scale(-2, .5f, 4)}) {
            Transform toObject = Inverse(toRender);
            for (bool reverse : {false, true}) {
                Sphere sphere(&toRender, &toObject, reverse, r, -r, r, 360);
                for (Vector3f d : {Vector3f(1, 0, 0), Vector3f(.6, .8, 0)}) {
                    Vector3f outward = toRender(d);
                    Ray ray(Point3f(0, 0, 0), outward);
                    auto hit = sphere.Intersect(ray);
                    ASSERT_TRUE(hit.has_value());
                    const SurfaceInteraction &si = hit->intr;
                    Normal3f n = Normalize(toRender(Normal3f(d)));
                    if (reverse ^ toRender.SwapsHandedness())
                        n = -n;
                    EXPECT_LT(Length(si.n - n), gamma(32));
                    Normal3f du = toRender(2 * Pi * Normal3f(-d.y, d.x, 0));
                    Normal3f dv = toRender(Normal3f(0, 0, Pi));
                    EXPECT_LT(Length(si.dndu - du), gamma(32) * Length(du));
                    EXPECT_LT(Length(si.dndv - dv), gamma(32) * Length(dv));
                    EXPECT_FALSE(sphere.IntersectP(si.SpawnRay(outward)));
                    auto far = sphere.Intersect(si.SpawnRay(-outward));
                    ASSERT_TRUE(far.has_value());
                    EXPECT_GT(far->tHit, r);

                    auto boundary = sphere.IntersectBoundary(ray);
                    ASSERT_TRUE(boundary.has_value());
                    EXPECT_EQ(hit->tHit, boundary->tHit);
                    EXPECT_EQ(si.n, boundary->intr.n);
                    EXPECT_EQ(si.SpawnRay(ray.d).o, boundary->intr.SpawnRay(ray.d).o);
                }
            }
        }
    }

    // At the pole even the squared azimuthal offset can underflow.
    Transform id;
    Float r = std::ldexp(Float(1), -large);
    Sphere sphere(&id, &id, false, r, -r, r, 360);
    auto pole = sphere.Intersect(Ray(Point3f(0, 0, 0), Vector3f(0, 0, 1)));
    ASSERT_TRUE(pole.has_value());
    EXPECT_EQ(pole->intr.n, Normal3f(0, 0, 1));
    EXPECT_NEAR(Length(pole->intr.dndv), Pi, gamma(16));
}

const int nReintersect = 1000;

TEST(FullSphere, Reintersect) {
    ParallelFor(0, nReintersect, [](int64_t i) {
        RNG rng(i);
        Transform identity;
        Float radius = pExp(rng, 4);
        Float zMin = -radius;
        Float zMax = radius;
        Float phiMax = 360;
        Sphere sphere(&identity, &identity, false, radius, zMin, zMax, phiMax);
        EXPECT_EQ(0, TestReintersectConvex(&sphere, rng)) << i;

        Transform tr = randomTransform(rng);
        Transform ti = Inverse(tr);
        Sphere tsphere(&tr, &ti, false, radius, zMin, zMax, phiMax);
        EXPECT_EQ(0, TestReintersectConvex(&tsphere, rng)) << i << ", tr " << tr;
    });
}

TEST(ParialSphere, Normal) {
    for (int i = 0; i < 100; ++i) {
        RNG rng(i);
        Transform identity;
        Float radius = pExp(rng, 4);
        Float zMin = rng.Uniform<Float>() < 0.5
                         ? -radius
                         : Lerp(rng.Uniform<Float>(), -radius, radius);
        Float zMax = rng.Uniform<Float>() < 0.5
                         ? radius
                         : Lerp(rng.Uniform<Float>(), -radius, radius);
        Float phiMax = rng.Uniform<Float>() < 0.5 ? 360. : rng.Uniform<Float>() * 360.;
        Sphere sphere(&identity, &identity, false, radius, zMin, zMax, phiMax);

        // Ray origin
        Point3f o;
        for (int c = 0; c < 3; ++c)
            o[c] = pExp(rng);

        // Destination: a random point in the shape's bounding box.
        Bounds3f bbox = sphere.Bounds();
        Point3f t;
        for (int c = 0; c < 3; ++c)
            t[c] = rng.Uniform<Float>();
        Point3f p2 = bbox.Lerp(t);

        // Ray to intersect with the shape.
        Ray r(o, p2 - o);
        if (rng.Uniform<Float>() < .5)
            r.d = Normalize(r.d);

        // We should usually (but not always) find an intersection.
        auto si = sphere.Intersect(r, Infinity);
        if (!si)
            continue;

        Float dot = Dot(Normalize(si->intr.n), Normalize(Vector3f(si->intr.p())));
        EXPECT_FLOAT_EQ(1., dot);
    }
}

TEST(PartialSphere, Reintersect) {
    ParallelFor(0, nReintersect, [](int64_t i) {
        RNG rng(i);
        Transform identity;
        Float radius = pExp(rng, 4);
        Float zMin = rng.Uniform<Float>() < 0.5
                         ? -radius
                         : Lerp(rng.Uniform<Float>(), -radius, radius);
        Float zMax = rng.Uniform<Float>() < 0.5
                         ? radius
                         : Lerp(rng.Uniform<Float>(), -radius, radius);
        Float phiMax = rng.Uniform<Float>() < 0.5 ? 360. : rng.Uniform<Float>() * 360.;
        Sphere sphere(&identity, &identity, false, radius, zMin, zMax, phiMax);

        EXPECT_EQ(0, TestReintersectConvex(&sphere, rng)) << i;
    });
}

TEST(Cylinder, Reintersect) {
    ParallelFor(0, nReintersect, [](int64_t i) {
        RNG rng(i);
        Transform identity;
        Float radius = pExp(rng, 4);
        Float zMin = pExp(rng, 4) * (rng.Uniform<Float>() < 0.5 ? -1 : 1);
        Float zMax = pExp(rng, 4) * (rng.Uniform<Float>() < 0.5 ? -1 : 1);
        Float phiMax = rng.Uniform<Float>() < 0.5 ? 360. : rng.Uniform<Float>() * 360.;
        Cylinder cyl(&identity, &identity, false, radius, zMin, zMax, phiMax);

        EXPECT_EQ(0, TestReintersectConvex(&cyl, rng)) << i;

        Transform tr = randomTransform(rng);
        Transform ti = Inverse(tr);
        Cylinder tcyl(&tr, &ti, false, radius, zMin, zMax, phiMax);
        EXPECT_EQ(0, TestReintersectConvex(&tcyl, rng)) << i;
    });
}

TEST(Triangle, BadCases) {
    Transform identity;
    std::vector<int> indices{0, 1, 2};
    std::vector<Point3f> p{Point3f(-1113.45459, -79.049614, -56.2431908),
                           Point3f(-1113.45459, -87.0922699, -56.2431908),
                           Point3f(-1113.45459, -79.2090149, -56.2431908)};
    TriangleMesh mesh(identity, false, indices, p, {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    ASSERT_EQ(1, tris.size());

    Ray ray(Point3f(-1081.47925, 99.9999542, 87.7701111),
            Vector3f(-32.1072998, -183.355865, -144.607635), 0.9999);

    EXPECT_FALSE(tris[0].Intersect(ray).has_value());
}

TEST(BilinearPatch, ShadowRayScale) {
    // A quad one unit from the receiver occludes an oblique point light.
    // Scaling the scene or parameterizing the ray by the light distance
    // must not change the hit or turn the open tMax endpoint into a hit.
    auto check = [](Float size, Float speed) {
        Point3f p00(.5f, -.5f, 3), p10(1.5f, -.5f, 3);
        Point3f p01(.5f, .5f, 3), p11(1.5f, .5f, 3);
        Ray ray(Point3f(0, 0, 4 * size), Vector3f(speed, 0, -speed));
        auto hit = [&](Float tMax) {
            return IntersectBilinearPatch(ray, tMax, size * p00, size * p10, size * p01,
                                          size * p11);
        };
        Float t = size / speed;
        EXPECT_FALSE(hit(t).has_value());
        auto h = hit(NextFloatUp(t));
        ASSERT_TRUE(h.has_value());
        EXPECT_EQ(t, h->t);
        EXPECT_EQ(.5f, h->uv.x);
        EXPECT_EQ(.5f, h->uv.y);
    };
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float step = 0x1p-560;
#else
    const Float step = 0x1p-80f;
#endif
    for (Float d : {step, Float(1), Float(1024), 1 / step}) {
        check(1, d);
        check(d, 1);
        check(d, d);

        Point3f p00(0, 0, 1), p10(1, 0, 1), p01(0, 1, 1), p11(1, 1, 1);
        Ray ray(Point3f(.5f, .5f, 2), Vector3f(0, 0, -d));
        auto h = IntersectBilinearPatch(ray, Infinity, p00, p10, p01, p11);
        ASSERT_TRUE(h.has_value());
        EXPECT_EQ(1 / d, h->t);

        // Starting one ulp above the surface is within its error bound,
        // even if a very short direction makes the ray parameter large.
        ray.o.z = NextFloatUp(Float(1));
        EXPECT_FALSE(IntersectBilinearPatch(ray, Infinity, p00, p10, p01, p11).has_value());
    }
}

TEST(BilinearPatch, TwoRootShadowRay) {
    // The line x = y, z = x - 3/16 meets z = xy at x = 1/4 and 3/4.
    // Reverse the ray to make each root the nearer one in turn.
    Point3f p00(0, 0, 0), p10(1, 0, 0), p01(0, 1, 0), p11(1, 1, 1);
    for (Float speed : {Float(1), Float(0x1p26f), Float(0x1p-26f)})
        for (Float sign : {Float(-1), Float(1)}) {
            Float x = sign > 0 ? 0 : 1, d = speed * sign;
            Ray ray(Point3f(x, x, x - 3.f / 16), Vector3f(d, d, d));
            auto hit = IntersectBilinearPatch(ray, 1 / speed, p00, p10, p01, p11);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(.25f, hit->t * speed);
            EXPECT_EQ(x + sign * .25f, hit->uv.x);
            // Ignore the starting point but keep the other intersection.
            ray.o = ray(hit->t);
            hit = IntersectBilinearPatch(ray, 1 / speed, p00, p10, p01, p11);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(.5f, hit->t * speed);
            EXPECT_EQ(x + sign * .75f, hit->uv.x);
        }
}

TEST(BilinearPatch, RayLeavingPlane) {
    // The origin is already below this almost folded patch and travels
    // downward. Roundoff in the root used to produce a small positive t.
    Float x0 = -378.592316f, x1 = -93.4702454f, y = -22.5966492f;
    Point3f p00(x0, y, -157.57663f), p10(x1, y, -157.57663f);
    Point3f p01(x0, y, x1), p11(x1, y, -229.491196f);
    Ray ray(Point3f(-244.832916f, -22.5966835f, -157.500732f),
            Vector3f(-248.19342f, -42.0647964f, -138.130966f));
    EXPECT_FALSE(IntersectBilinearPatch(ray, Infinity, p00, p10, p01, p11).has_value());
}

TEST(BilinearPatch, NearOriginRoots) {
    // The line x = y, z = x - a(1-a) meets z = xy at a and 1-a.
    // Keep the nearer hit from either direction, including a tangent at 1/2.
    Float step = sizeof(Float) == 4 ? 0x1p-10f : 0x1p-26f;
    Float tiny = sizeof(Float) == 4 ? 0x1p-80f : 0x1p-560;
    for (Float scale : {Float(1), tiny})
        for (Float sign : {Float(-1), Float(1)})
            for (Float a : {Float(.25f), Float(.5f)}) {
                Float x = (sign > 0 ? a : 1 - a) - sign * step, d = scale * sign;
                Ray ray(scale * Point3f(x, x, x - a * (1 - a)), Vector3f(d, d, d));
                Point3f p00(0, 0, 0), p10(scale, 0, 0), p01(0, scale, 0);
                Point3f p11(scale, scale, scale);
                auto h = IntersectBilinearPatch(ray, Infinity, p00, p10, p01, p11);
                ASSERT_TRUE(h.has_value());
                EXPECT_EQ(step, h->t);
            }
}

TEST(BilinearPatch, Offset) {
    RNG rng;
    for (int i = 0; i < 100; ++i) {
        Float height = -400 + 800 * rng.Uniform<Float>();
        Float x0 = -400 + 800 * rng.Uniform<Float>();
        Float x1 = x0 + 400  * rng.Uniform<Float>();
        Float z0 = -400 + 800 * rng.Uniform<Float>();
        Float z1 = x0 + 400  * rng.Uniform<Float>();
        std::vector<Point3f> p{ Point3f(x0, height, z0), Point3f(x1, height, z0),
                                Point3f(x0, height, x1), Point3f(x1, height, z1) };
        std::vector<int> indices{ 0, 1, 2, 3 };

        BilinearPatchMesh mesh(Transform(), false, indices, p,
                               std::vector<Normal3f>(), std::vector<Point2f>(),
                               std::vector<int>(), nullptr, Allocator());
        for (int j = 0; j < 100; ++j) {
            Point3f o(-20 + 40 * rng.Uniform<Float>(),
                      -20 + 40 * rng.Uniform<Float>(),
                      -20 + 40 * rng.Uniform<Float>());

            Point2f uv(rng.Uniform<Float>(), rng.Uniform<Float>());
            Point3f pPatch = ((1-uv[0]) * (1-uv[1]) * p[0] +
                              uv[0] * (1-uv[1]) * p[1] +
                              (1-uv[0]) * uv[1] * p[2] +
                              uv[0] * uv[1] * p[3]);
            Ray r(o, pPatch - o);
            auto isect = IntersectBilinearPatch(r, Infinity, p[0], p[1], p[2], p[3]);
            if (!isect)
                // Hmm...
                continue;

            SurfaceInteraction intr =
                BilinearPatch::InteractionFromIntersection(&mesh, 0, isect->uv,
                                                           0.f, -r.d);

            Ray spawned = intr.SpawnRay(r.d);
            auto spawnedIsect = IntersectBilinearPatch(spawned, Infinity,
                                                       p[0], p[1], p[2], p[3]);
            EXPECT_FALSE(spawnedIsect.has_value());
        }
    }
}

TEST(Curve, ExtremeRayDirections) {
    Transform identity;
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float step = 0x1p-560;
#else
    const Float step = 0x1p-80f;
#endif
    for (Float d : {step, Float(1), 1 / step}) {
        Point3f cp[4] = {Point3f(-3, 2 * d, 0), Point3f(-1, 2 * d, 0),
                         Point3f(1, 2 * d, 0), Point3f(3, 2 * d, 0)};
        Ray ray(Point3f(0, 0, 0), Vector3f(0, d, 0));
        for (CurveType type : {CurveType::Flat, CurveType::Cylinder}) {
            CurveCommon common({cp, 4}, .25f, .25f, type, {}, &identity, &identity, false);
            Curve curve(&common, 0.f, 1.f);
            EXPECT_FALSE(curve.IntersectP(ray, 1));
            EXPECT_TRUE(curve.IntersectP(ray, 3));
            auto hit = curve.Intersect(ray, 3);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(2, hit->tHit);
            EXPECT_TRUE(InRange(2 * d, hit->intr.pi.y));
            EXPECT_TRUE(hit->intr.wo == Vector3f(0, -1, 0));
        }
    }

    // At a distant origin, adding the direction rounds back to the origin.
    Point3f cp[4] = {Point3f(-3, 0, 0), Point3f(-1, 0, 0),
                     Point3f(1, 0, 0), Point3f(3, 0, 0)};
    CurveCommon common({cp, 4}, .25f, .25f, CurveType::Flat, {}, &identity, &identity, false);
    Curve curve(&common, 0.f, 1.f);
    Ray ray(Point3f(0, 1 / step, 0), Vector3f(0, -1, 0));
    EXPECT_FALSE(curve.IntersectP(ray, .5f / step));
    auto hit = curve.Intersect(ray, 2 / step);
    ASSERT_TRUE(hit.has_value());
    EXPECT_NEAR(1, hit->tHit * step, 1e-5f);
}

TEST(Curve, CylinderNormalOrientation) {
    Transform identity;
    Point3f cp[4] = {Point3f(-10, 0, 0), Point3f(-3, 0, 0), Point3f(3, 0, 0),
                     Point3f(10, 0, 0)};
    CurveCommon common({cp, 4}, 2.f, 2.f, CurveType::Cylinder, {}, &identity, &identity,
                       false);
    Curve curve(&common, 0.f, 1.f);

    // Hit upper half (y = +0.5) from +z: normal facing camera must tilt toward +y.
    Ray rTop(Point3f(0, 0.5f, 10), Vector3f(0, 0, -1));
    auto siTop = curve.Intersect(rTop, Infinity);
    ASSERT_TRUE(siTop.has_value());
    Normal3f nTop = FaceForward(siTop->intr.shading.n, -rTop.d);
    EXPECT_GT(nTop.y, 0.25f);
    EXPECT_GT(nTop.z, 0.f);

    // Hit lower half (y = -0.5) from +z: normal facing camera must tilt toward -y.
    Ray rBot(Point3f(0, -0.5f, 10), Vector3f(0, 0, -1));
    auto siBot = curve.Intersect(rBot, Infinity);
    ASSERT_TRUE(siBot.has_value());
    Normal3f nBot = FaceForward(siBot->intr.shading.n, -rBot.d);
    EXPECT_LT(nBot.y, -0.25f);
    EXPECT_GT(nBot.z, 0.f);
}

TEST(LoopSubdivide, OutwardUnitLimitNormalsAndBoundaryValences) {
    Transform identity;
    Allocator alloc;

    // Closed outward-wound tetrahedron (levels 0..3)
    {
        std::vector<Point3f> p = {Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(0, 1, 0),
                                  Point3f(0, 0, 1)};
        std::vector<int> idx = {0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3};
        Point3f c(0.25, 0.25, 0.25);
        for (int level = 0; level < 4; ++level) {
            TriangleMesh *mesh = LoopSubdivide(&identity, false, level, idx, p, alloc);
            ASSERT_NE(mesh, nullptr);
            ASSERT_NE(mesh->n, nullptr);
            for (int i = 0; i < mesh->nVertices; ++i) {
                EXPECT_NEAR(Length(mesh->n[i]), 1.f, 1e-4f);
                EXPECT_GT(Dot(mesh->n[i], mesh->p[i] - c), 0);
            }
            auto tris = Triangle::CreateTriangles(mesh, alloc);
            for (const Shape &s : tris) {
                auto ss = s.Sample(Point2f(0.3, 0.3));
                ASSERT_TRUE(ss.has_value());
                Vector3f dir = ss->intr.p() - c;
                Ray r(ss->intr.p() + dir * 2, -dir);
                auto si = s.Intersect(r, Infinity);
                if (si)
                    EXPECT_GT(Dot(si->intr.shading.n, dir), 0);
            }
        }
    }

    // Open planar fan with boundary vertex 0 of valence 5 (plus valences 2 and 3)
    {
        std::vector<Point3f> p = {Point3f(0, 0, 0),    Point3f(1, 0, 0),
                                  Point3f(0.7, 0.7, 0), Point3f(0, 1, 0),
                                  Point3f(-0.7, 0.7, 0), Point3f(-1, 0, 0)};
        std::vector<int> idx = {0, 1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 5};
        TriangleMesh *mesh = LoopSubdivide(&identity, false, 0, idx, p, alloc);
        ASSERT_NE(mesh, nullptr);
        ASSERT_NE(mesh->n, nullptr);
        for (int i = 0; i < mesh->nVertices; ++i) {
            EXPECT_NEAR(mesh->n[i].x, 0, 1e-5);
            EXPECT_NEAR(mesh->n[i].y, 0, 1e-5);
            EXPECT_NEAR(mesh->n[i].z, 1, 1e-5);
        }
    }

    // Open 3x3 planar grid (boundary valences 2, 3, 4 and interior valence 6)
    {
        std::vector<Point3f> p = {Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(2, 0, 0),
                                  Point3f(0, 1, 0), Point3f(1, 1, 0), Point3f(2, 1, 0),
                                  Point3f(0, 2, 0), Point3f(1, 2, 0), Point3f(2, 2, 0)};
        std::vector<int> idx = {0, 1, 4, 0, 4, 3, 1, 2, 4, 2, 5, 4,
                                3, 4, 6, 4, 7, 6, 4, 5, 8, 4, 8, 7};
        TriangleMesh *mesh = LoopSubdivide(&identity, false, 2, idx, p, alloc);
        ASSERT_NE(mesh, nullptr);
        for (int i = 0; i < mesh->nVertices; ++i) {
            EXPECT_NEAR(mesh->n[i].x, 0, 1e-5);
            EXPECT_NEAR(mesh->n[i].y, 0, 1e-5);
            EXPECT_NEAR(mesh->n[i].z, 1, 1e-5);
        }
    }

#ifdef PBRT_FLOAT_AS_DOUBLE
    // Verify FP64 precision of boundary weight (1/5) and valence-5 gamma (1/10)
    {
        std::vector<Point3f> tp = {Point3f(0, 0, 0), Point3f(1, 0, 0), Point3f(0, 1, 0)};
        std::vector<int> ti = {0, 1, 2};
        TriangleMesh *tri = LoopSubdivide(&identity, false, 0, ti, tp, alloc);
        EXPECT_LT(std::abs(tri->p[0].x - 0.2), 1e-14);
        EXPECT_LT(std::abs(tri->p[0].y - 0.2), 1e-14);

        std::vector<Point3f> bp = {Point3f(0, 0, 1), Point3f(0, 0, -1)};
        for (int k = 0; k < 5; ++k) {
            double ang = 2.0 * Pi * k / 5.0;
            bp.push_back(Point3f(std::cos(ang), std::sin(ang), 0));
        }
        std::vector<int> bi;
        for (int k = 0; k < 5; ++k) {
            int a = 2 + k, b = 2 + ((k + 1) % 5);
            bi.insert(bi.end(), {0, a, b, 1, b, a});
        }
        TriangleMesh *bsub = LoopSubdivide(&identity, false, 0, bi, bp, alloc);
        EXPECT_LT(std::abs(bsub->p[0].z - 0.5), 1e-14);
        EXPECT_GT(bsub->n[0].z, 0.99);
    }
#endif

    // Single-sided DiffuseAreaLight on outward-wound LoopSubdivide quad emits toward +z
    {
        std::vector<Point3f> qp = {Point3f(-1, -1, 0), Point3f(1, -1, 0),
                                   Point3f(1, 1, 0), Point3f(-1, 1, 0)};
        std::vector<int> qi = {0, 1, 2, 0, 2, 3};
        TriangleMesh *qmesh = LoopSubdivide(&identity, false, 2, qi, qp, alloc);
        auto tris = Triangle::CreateTriangles(qmesh, alloc);
        ASSERT_FALSE(tris.empty());
        static ConstantSpectrum Le(1.f);
        SampledWavelengths lambda = SampledWavelengths::SampleVisible(0.5f);
        for (const Shape &s : tris) {
            DiffuseAreaLight areaLight(identity, MediumInterface(), &Le, 5.f, s, nullptr,
                                       Image(), nullptr, false);
            auto ss = s.Sample(Point2f(0.3, 0.3));
            ASSERT_TRUE(ss.has_value());
            SampledSpectrum L =
                areaLight.L(ss->intr.p(), ss->intr.n, ss->intr.uv, Vector3f(0, 0, 1),
                            lambda);
            EXPECT_GT(L[0], 0);
        }
    }
}


TEST(Sphere, IntervalRootsAndClipping) {
    Transform t;
    Sphere unit(&t, &t, false, 1, -1, 1, 360);
    Ray ray(Point3f(.28125f, -.390625f, -3), Vector3f(0, 0, 1));
    auto hit = unit.BasicIntersect(ray, 10);
    ASSERT_TRUE(bool(hit));
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(hit->tHit, 2.12346649169921875f);
#endif
    Ray edge(Point3f(0, 0, -3), Vector3f(0, 0, 1));
    EXPECT_FALSE(unit.IntersectP(edge, 2));
    EXPECT_FALSE(unit.IntersectBoundary(edge, 2));
    Sphere cut(&t, &t, false, 1, -1, 1, 359.9997f);
    EXPECT_FALSE(cut.IntersectP(Ray(Point3f(3, -2e-6f, 0), Vector3f(-1, 0, 0)), 3));
    EXPECT_FALSE(cut.IntersectBoundary(Ray(Point3f(3, -2e-6f, 0), Vector3f(-1, 0, 0)), 3));

    // Full sphere, pole hit, oblique hit, and non-uniformly scaled sphere parity.
    auto checkBoundaryParity = [](const Sphere &s, const Ray &r, Float tMax) {
        auto full = s.Intersect(r, tMax);
        auto bnd = s.IntersectBoundary(r, tMax);
        ASSERT_EQ(bool(full), bool(bnd));
        EXPECT_EQ(bool(full), s.IntersectP(r, tMax));
        if (full) {
            EXPECT_EQ(full->tHit, bnd->tHit);
            EXPECT_EQ(full->intr.p(), bnd->intr.p());
            EXPECT_EQ(full->intr.pi.Error(), bnd->intr.pi.Error());
            EXPECT_LT(Length(Vector3f(full->intr.n - bnd->intr.n)), 2e-5f);
            EXPECT_GT(Dot(full->intr.n, bnd->intr.n), 0.999999f);
            EXPECT_LE(Distance(full->intr.OffsetRayOrigin(r.d),
                               bnd->intr.OffsetRayOrigin(r.d)), 1e-5f);
        }
    };
    Sphere r2(&t, &t, false, 2, -2, 2, 360);
    checkBoundaryParity(r2, Ray(Point3f(0, 0, 5), Vector3f(0, 0, -1)), 10);
    checkBoundaryParity(r2, Ray(Point3f(0.5f, 0, 5), Vector3f(0, 0, -1)), 10);
    Transform st = Translate(Vector3f(-9.984f, 73.008f, -42.64f)) *
                   Scale(206.544f, 140.4f, 254.592f);
    Transform stInv = Inverse(st);
    Sphere cloud(&st, &stInv, false, 1.44224957031f, -1.44224957031f, 1.44224957031f, 360);
    checkBoundaryParity(cloud, Ray(Point3f(648.064f, -82.473f, -63.856f),
                                   Normalize(Vector3f(-642.043f, 182.516f, 20.177f))),
                        Infinity);
    // Clipped z-range sphere (phiMax == 360) and clipped phiMax sphere.
    Sphere zcut(&t, &t, false, 1, -0.5f, 0.5f, 360);
    checkBoundaryParity(zcut, Ray(Point3f(0, 0, 3), Vector3f(0, 0, -1)), 10);
    checkBoundaryParity(zcut, Ray(Point3f(0.2f, 0.1f, 3), Vector3f(0, 0, -1)), 10);
    checkBoundaryParity(zcut, Ray(Point3f(2.f, 0.f, 0.f), Vector3f(-1, 0, 0)), 10);
    checkBoundaryParity(cut, Ray(Point3f(3, -2e-6f, 0), Vector3f(-1, 0, 0)), 5);
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Sphere, RefinesObliqueHitAtReferencePrecision) {
    Transform t = Translate(Vector3f(.5f, -.8f, 5.3f)), inv = Inverse(t);
    Sphere sphere(&t, &inv, false, .8f, -.8f, .8f, 360);
    Ray ray(Point3f(0, 0, 0), Vector3f(.023327226f, -.019546723f, .99953675f));
    auto hit = sphere.BasicIntersect(ray, 100);
    ASSERT_TRUE(bool(hit));
    EXPECT_EQ(hit->tHit, 5.206593f);
    EXPECT_EQ(hit->pObj, Point3f(-.378544688f, .69822824f, -.0958190113f));
    auto si = sphere.InteractionFromIntersection(*hit, -ray.d, 0);
    // The shared CPU acos rounds the lower pole angle to binary32 pi.
    EXPECT_EQ(math::acos(-1.f), Pi);
    EXPECT_EQ(si.shading.n, Normal3f(-.47318089f, .87278527f, -.119773768f));
}
#endif

TEST(TabulatedBSSRDF, DirectRadiusAndReflectance) {
    BSSRDFTable table(100, 64, Allocator());
    ComputeBeamDiffusionBSSRDF(0, 1.33f, &table);
    Float rho = 4870.f / 65536;
    TabulatedBSSRDF b(Point3f(0, 0, 0), Normal3f(0, 0, 1), Vector3f(0, 0, 1), 1.33f,
                      SampledSpectrum(1 - rho), SampledSpectrum(rho), &table);
    auto probe = b.SampleSp(.75f, Point2f(.25f, 0));
    ASSERT_TRUE(bool(probe));
    Float r = *b.SampleSr(.25f), rMax = *b.SampleSr(.999f);
    EXPECT_NEAR(probe->p1.z - probe->p0.z, 2 * std::sqrt(Sqr(rMax) - Sqr(r)), 1e-5f);
    for (int i = 1; i < 256; ++i) {
        Float u = Float(i) / 256;
        SampledSpectrum a, s;
        SubsurfaceFromDiffuse(table, SampledSpectrum(u), SampledSpectrum(1), &a, &s);
        EXPECT_EQ(s[0], InvertCatmullRom(table.rhoSamples, table.rhoEff, u));
    }
}

TEST(Disk, CenterHasFiniteFrame) {
    Transform id;
    Ray axis(Point3f(0, 0, 1), Vector3f(0, 0, -1));
    for (bool reverse : {false, true}) {
        Disk disk(&id, &id, reverse, 0, 2, 0, 90);
        auto hit = disk.Intersect(axis);
        ASSERT_TRUE(bool(hit));
        const SurfaceInteraction &si = hit->intr;
        EXPECT_EQ(hit->tHit, 1);
        EXPECT_EQ(si.p(), Point3f(0, 0, 0));
        EXPECT_EQ(si.uv, Point2f(0, 1));
        EXPECT_EQ(si.dpdu, Vector3f(0, 2 * Radians(90), 0));
        EXPECT_EQ(si.dpdv, Vector3f(-2, 0, 0));
        EXPECT_NEAR(si.n.z, reverse ? -1 : 1, 1e-6);
        EXPECT_EQ(si.shading.n, si.n);
    }
    Disk annulus(&id, &id, false, 0, 2, 1, 90);
    EXPECT_FALSE(annulus.IntersectP(axis));
}

TEST(Disk, NaNRayRejected) {
    Transform id;
    Disk disk(&id, &id, false, 0.f, 1.f, 0.f, 360.f);
    Float qnan = std::numeric_limits<Float>::quiet_NaN();
    Ray r1(Point3f(qnan, 0.f, 1.f), Vector3f(0.f, 0.f, -1.f));
    EXPECT_FALSE(disk.Intersect(r1).has_value());
    EXPECT_FALSE(disk.IntersectP(r1));
    Ray r2(Point3f(0.f, 0.f, 1.f), Vector3f(0.f, 0.f, qnan));
    EXPECT_FALSE(disk.Intersect(r2).has_value());
    EXPECT_FALSE(disk.IntersectP(r2));
    Ray r3(Point3f(0.f, 0.f, 1.f), Vector3f(0.f, 0.f, -1.f));
    EXPECT_TRUE(disk.Intersect(r3).has_value());
    EXPECT_TRUE(disk.IntersectP(r3));
}

TEST(Sphere, BoundaryMatchesFullInteraction) {
    for (Float sx : {Float(1.5), Float(-1.5)}) {
        Transform toRender =
            Translate(Vector3f(3, -2, 7)) * RotateX(17) * Scale(sx, 2, .7f);
        Transform toObject = Inverse(toRender);
        for (bool reverse : {false, true}) {
            Sphere sphere(&toRender, &toObject, reverse, 1, -1, 1, 360);
            Ray ray(toRender(Point3f(.27f, -.31f, -3)),
                    toRender(Vector3f(.13f, .29f, 2)));
            auto full = sphere.Intersect(ray);
            auto boundary = sphere.IntersectBoundary(ray);
            ASSERT_TRUE(full.has_value() && boundary.has_value());
            EXPECT_EQ(full->tHit, boundary->tHit);
            EXPECT_EQ(full->intr.wo, boundary->intr.wo);
            EXPECT_EQ(full->intr.n, boundary->intr.n);
            EXPECT_EQ(full->intr.shading.n, boundary->intr.shading.n);
            // The next medium RNG hashes all components of this origin.
            EXPECT_EQ(full->intr.SpawnRay(ray.d).o, boundary->intr.SpawnRay(ray.d).o);
        }
    }
}

TEST(BilinearPatch, ParallelCoefficientsAndDeferredEps) {
    // Warped saddle patch: z = u * v
    Point3f p00(0, 0, 0), p10(1, 0, 0), p01(0, 1, 0), p11(1, 1, 1);
    auto h = IntersectBilinearPatch(Ray(Point3f(0.5f, 0.5f, 2.f), Vector3f(0, 0, -1)),
                                    10.f, p00, p10, p01, p11);
    ASSERT_TRUE(bool(h));
    EXPECT_NEAR(h->t, 1.75f, 1e-5f);
    EXPECT_NEAR(h->uv.x, 0.5f, 1e-5f);
    EXPECT_NEAR(h->uv.y, 0.5f, 1e-5f);

    // Self-intersection rejection (origin on patch)
    auto hSelf = IntersectBilinearPatch(
        Ray(Point3f(0.5f, 0.5f, 0.25f), Vector3f(0, 0, -1)), 10.f, p00, p10, p01, p11);
    EXPECT_FALSE(hSelf.has_value());

    // Two-root grazing ray crossing both sheets of a warped patch
    Point3f q00(0, 0, 0), q10(1, 0, 1), q01(0, 1, 1), q11(1, 1, 0);
    Ray twoRootRay(Point3f(-0.2f, 0.5f, 0.3f), Normalize(Vector3f(1.f, 0.1f, 0.05f)));
    auto h2 = IntersectBilinearPatch(twoRootRay, 10.f, q00, q10, q01, q11);
    if (h2) {
        EXPECT_GT(h2->t, 0.f);
        EXPECT_GE(h2->uv.x, 0.f);
        EXPECT_LE(h2->uv.x, 1.f);
        EXPECT_GE(h2->uv.y, 0.f);
        EXPECT_LE(h2->uv.y, 1.f);
        Point3f pHit = (1 - h2->uv.x) * (1 - h2->uv.y) * q00 +
                       h2->uv.x * (1 - h2->uv.y) * q10 +
                       (1 - h2->uv.x) * h2->uv.y * q01 + h2->uv.x * h2->uv.y * q11;
        EXPECT_NEAR(Distance(pHit, twoRootRay(h2->t)), 0.f, 1e-4f);
    }
}

TEST(Curve, ExtremeControlPoints) {
    Transform identity;
    Float large = sizeof(Float) == 4 ? Float(0x1p80) : Float(0x1p560);
    for (Float s : {Float(1), large, 1 / large}) {
        Point3f cp[] = {{-3 * s, 2 * s, 0}, {-s, 2 * s, 0},
                        {s, 2 * s, 0}, {3 * s, 2 * s, 0}};
        Normal3f normals[] = {{0, -1, 0}, {0, -1, 0}};
        Ray ray({0, 0, 0}, {0, s, 0});
        for (CurveType type : {CurveType::Flat, CurveType::Cylinder, CurveType::Ribbon}) {
            CurveCommon common({cp, 4}, s / 4, s / 4, type, {normals, 2}, &identity,
                               &identity, false);
            Curve curve(&common, 0, 1);
            EXPECT_FALSE(curve.IntersectP(ray, 1));
            EXPECT_FALSE(curve.IntersectP(Ray({0, 0, s / 4}, ray.d), 3));
            EXPECT_TRUE(curve.IntersectP(ray, 3));
            auto hit = curve.Intersect(ray, 3);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(2, hit->tHit);
            EXPECT_EQ(Point2f(.5f, .5f), hit->intr.uv);
            EXPECT_NEAR(1, LengthSquared(hit->intr.n), 1e-5f);
            EXPECT_NEAR(1, LengthSquared(hit->intr.dpdv / (s / 4)), 1e-5f);
        }
    }
}

TEST(SurfaceInteraction, ExtremeTangentAspectRatio) {
    // A shared scale for either entire vector or each coordinate alone
    // would erase a component needed to compute the unit normal.
    Float a = sizeof(Float) == 4 ? Float(0x1p80) : Float(0x1p560);
    Float b = sizeof(Float) == 4 ? Float(0x1p40) : Float(0x1p280);
    auto check = [](Vector3f x, Vector3f y, Vector3f expected) {
        SurfaceInteraction si(Point3fi(Point3f(0, 0, 0)), {}, {0, 1, 0}, x, y, {}, {}, 0, false);
        EXPECT_NEAR(0, Length(Vector3f(si.n) - Normalize(expected)), 1e-5f);
        EXPECT_EQ(si.n, si.shading.n);
    };
    check({a, a, 1 / a}, {a, a, 2 / a}, {1, -1, 0});
    Float q = (1 / a) / b;
    check({b, b, 0}, {q, 0, q}, {1, -1, -1});
    // The ordinary cross rounds to zero even with moderate per-axis maxima.
    Float m = 0x1p-20f;
    check({m, m, m}, {0, std::numeric_limits<Float>::denorm_min(), 0}, {-1, 0, 1});
    EXPECT_EQ(Vector3f(0, 0, 0), CrossForDirection({a, a, q}, {2 * a, 2 * a, 2 * q}));
    EXPECT_EQ(Vector3f(0, 0, 0), CrossForDirection({0, 0, 0}, {a, q, 0}));
}

TEST(SurfaceInteraction, InverseTransformRestoresPositionAndFrame) {
    Point3f p(1, 2, 3);
    SurfaceInteraction surface(Point3fi(p, {.125, .0625, .25}), {.25, .5}, {0, 0, 1},
                               {1, 0, 0}, {0, 1, 0}, {}, {}, .375, false);
    surface.faceIndex = 17;
    surface.dpdx = {2, 1, 0};
    surface.dpdy = {0, 1, 2};
    Transform t = Translate({1, -3, 2}) * Scale(2, .5, 4);
    auto moved = t(surface);
    EXPECT_EQ(Point3f(3, -2, 14), moved.p());
    auto restored = t.ApplyInverse(moved);
    EXPECT_EQ(p, restored.p());
    // Position uncertainty must travel through the same inverse transform
    // as the point, including the nonuniform scale.
    auto point = Inverse(t)(moved.pi);
    EXPECT_EQ(point.Error(), restored.pi.Error());
    EXPECT_EQ(surface.dpdu, restored.dpdu);
    EXPECT_EQ(surface.dpdv, restored.dpdv);
    EXPECT_EQ(surface.dpdx, restored.dpdx);
    EXPECT_EQ(surface.dpdy, restored.dpdy);
    EXPECT_EQ(surface.uv, restored.uv);
    EXPECT_EQ(surface.faceIndex, restored.faceIndex);
    EXPECT_EQ(surface.n, restored.n);
    EXPECT_EQ(surface.shading.n, restored.shading.n);
    EXPECT_EQ(surface.time, restored.time);
}

TEST(SurfaceInteraction, AnimatedInverseUsesTheShutterTime) {
    AnimatedTransform moving(Translate({1, -3, 2}), 2, Translate({9, 1, -2}), 6);
    Point3f p(1, 2, 3);
    for (Float time : {1, 2, 3, 4, 5, 6, 7}) {
        Float dt = Clamp(time, Float(2), Float(6)) - 2;
        Vector3f offset(1 + 2 * dt, -3 + dt, 2 - dt);
        SurfaceInteraction surface(Point3fi(p), {.25, .5}, {0, 0, 1}, {1, 0, 0},
                                   {0, 1, 0}, {}, {}, time, false);
        auto transformed = moving(surface);
        EXPECT_EQ(p + offset, transformed.p());
        EXPECT_EQ(surface.shading.n, transformed.shading.n);
        auto original = moving.ApplyInverse(transformed);
        EXPECT_EQ(p, original.p());
        EXPECT_EQ(surface.dpdu, original.dpdu);
        EXPECT_EQ(surface.dpdv, original.dpdv);
        EXPECT_EQ(time, original.time);
    }
}

TEST(Disk, AnnularSectorSampling) {
    Transform identity;
    Disk disk(&identity, &identity, true, 2, 3, 1, 180);
    ShapeSampleContext ctx(Point3f(0, 0, -2), {}, {}, .25f);
    EXPECT_NEAR(disk.Area(), 4 * Pi, 1e-6);
    EXPECT_EQ(disk.NormalBounds().w, Vector3f(0, 0, -1));
    EXPECT_EQ(disk.NormalBounds().cosTheta, 1);
    for (int y = 0; y < 8; ++y)
        for (int x = 0; x < 8; ++x) {
            Point2f u((x + .5f) / 8, (y + .5f) / 8);
            auto area = disk.Sample(u), solid = disk.Sample(ctx, u);
            ASSERT_TRUE(area && solid);
            Float r2 = 1 + u.x * 8, r = std::sqrt(r2);
            Point3f p = area->intr.p();
            EXPECT_NEAR(p.x, r * std::cos(Pi * u.y), 2e-6);
            EXPECT_NEAR(p.y, r * std::sin(Pi * u.y), 2e-6);
            EXPECT_EQ(p.z, 2);
            EXPECT_EQ(solid->intr.p(), p);
            EXPECT_EQ(solid->intr.time, ctx.time);
            EXPECT_EQ(area->intr.n, Normal3f(0, 0, -1));
            EXPECT_NEAR(area->intr.uv.x, u.y, 1e-6);
            EXPECT_NEAR(area->intr.uv.y, (3 - r) / 2, 1e-6);
            EXPECT_NEAR(area->pdf, 1 / (4 * Pi), 1e-7);
            EXPECT_EQ(area->pdf, disk.PDF(area->intr));
            Float pdf = (16 + r2) * std::sqrt(16 + r2) / (16 * Pi);
            Vector3f wi = Normalize(p - ctx.p());
            EXPECT_NEAR(solid->pdf, pdf, 5e-6);
            EXPECT_NEAR(disk.PDF(ctx, wi), pdf, 5e-6);
        }

    EXPECT_EQ(disk.PDF(ctx, Vector3f(0, 0, 1)), 0);
    EXPECT_EQ(disk.PDF(ctx, Normalize(Vector3f(0, -2, 4))), 0);
    Disk ring(&identity, &identity, false, 0, 3, 1, 360);
    Disk quarter(&identity, &identity, false, 0, 3, 0, 90);
    auto inner = ring.Sample({0, 0}), outer = ring.Sample({1, 0});
    auto center = quarter.Sample({0, .75f}), rim = quarter.Sample({1, 1});
    ASSERT_TRUE(inner && outer && center && rim);
    EXPECT_EQ(inner->intr.p(), Point3f(1, 0, 0));
    EXPECT_EQ(outer->intr.p(), Point3f(3, 0, 0));
    EXPECT_EQ(center->intr.p(), Point3f(0, 0, 0));
    EXPECT_EQ(center->intr.uv, Point2f(0, 1));
    EXPECT_EQ(rim->intr.uv, Point2f(1, 0));
    EXPECT_NEAR(rim->intr.p().y, 3, 1e-6);
}

TEST(Sphere, ClippedAreaAndInteriorDensity) {
    Transform identity;
    Sphere sphere(&identity, &identity, true, 2, -1, .5f, 180);
    ShapeSampleContext ctx(Point3f(0, 0, 0), {}, {}, .75f);
    EXPECT_NEAR(sphere.Area(), 3 * Pi, 1e-6);
    for (int y = 0; y < 8; ++y)
        for (int x = 0; x < 8; ++x) {
            Point2f u((x + .5f) / 8, (y + .5f) / 8);
            auto area = sphere.Sample(u), solid = sphere.Sample(ctx, u);
            ASSERT_TRUE(area && solid);
            Float z = .5f - 1.5f * u.x, r = std::sqrt(4 - z * z);
            Point3f p = area->intr.p();
            EXPECT_NEAR(p.x, r * std::cos(Pi * u.y), 2e-6);
            EXPECT_NEAR(p.y, r * std::sin(Pi * u.y), 2e-6);
            EXPECT_NEAR(p.z, z, 1e-6);
            EXPECT_EQ(solid->intr.p(), p);
            EXPECT_EQ(solid->intr.time, ctx.time);
            Vector3f wi = Normalize(p - ctx.p());
            EXPECT_NEAR(Dot(solid->intr.n, wi), -1, 1e-6);
            EXPECT_NEAR(area->intr.uv.x, u.y, 1e-6);
            Float v = (std::acos(z / 2) - std::acos(Float(-.5))) /
                      (std::acos(Float(.25)) - std::acos(Float(-.5)));
            EXPECT_NEAR(area->intr.uv.y, v, 2e-6);
            EXPECT_NEAR(area->pdf, 1 / (3 * Pi), 1e-7);
            EXPECT_EQ(area->pdf, sphere.PDF(area->intr));
            EXPECT_NEAR(solid->pdf, 4 / (3 * Pi), 1e-6);
            EXPECT_NEAR(sphere.PDF(ctx, wi), 4 / (3 * Pi), 1e-6);
        }
    EXPECT_EQ(sphere.PDF(ctx, Vector3f(0, -1, 0)), 0);
    EXPECT_EQ(sphere.PDF(ctx, Vector3f(0, 0, 1)), 0);
    auto top = sphere.Sample({0, 1}), bottom = sphere.Sample({1, 0});
    ASSERT_TRUE(top && bottom);
    EXPECT_EQ(top->intr.p().z, .5f);
    EXPECT_EQ(bottom->intr.p().z, -1);
    EXPECT_NEAR(top->intr.uv.y, 1, 1e-6);
    EXPECT_NEAR(bottom->intr.uv.y, 0, 1e-6);
    Sphere cap(&identity, &identity, false, 2, 0, 2, 90);
    auto pole = cap.Sample({0, .75f});
    ASSERT_TRUE(pole.has_value());
    EXPECT_EQ(pole->intr.p(), Point3f(0, 0, 2));
    EXPECT_EQ(pole->intr.uv, Point2f(0, 1));
}

TEST(Sphere, ClippedSurfaceAndOffsetOrigins) {
    Transform identity;
    Sphere sphere(&identity, &identity, false, 1, -.5f, .5f, 180);
    ShapeSampleContext surface(Point3f(1, 0, 0), {}, {}, .5f);
    EXPECT_FALSE(sphere.Sample(surface, {.5f, 0}));
    EXPECT_EQ(sphere.PDF(surface, Vector3f(1, 0, 0)), 0);
    auto across = sphere.Sample(surface, {.5f, .5f});
    ASSERT_TRUE(across.has_value());
    Vector3f wi = Normalize(Vector3f(-1, 1, 0));
    EXPECT_NEAR(across->pdf, 2 * std::sqrt(Float(2)) / Pi, 1e-6);
    EXPECT_NEAR(sphere.PDF(surface, wi), across->pdf, 2e-6);

    // A displaced origin changes which point is hit, even for an axial proposal.
    ShapeSampleContext displaced(Point3fi(Point3f(0, -3, 0), Vector3f(.125f, 0, 0)),
                                 Normal3f(1, 0, 0), {}, .375f);
    auto sample = sphere.Sample(displaced, {0, .25f});
    ASSERT_TRUE(sample.has_value());
    EXPECT_NEAR(sample->intr.p().x, .125f, 2e-6);
    EXPECT_NEAR(sample->intr.p().y, std::sqrt(Float(1 - .125 * .125)), 2e-6);
    EXPECT_NEAR(sample->pdf, sphere.PDF(displaced, Vector3f(0, 1, 0)), 2e-6);
    EXPECT_EQ(sample->intr.time, displaced.time);
}

TEST(Sphere, ClippedConeKeepsTheFirstSurvivingRoot) {
    Transform shift = Translate(Vector3f(2, -3, 4)), inv = Inverse(shift);
    Sphere band(&shift, &inv, true, 1, -.5f, .5f, 180);
    Sphere full(&shift, &inv, true, 1, -1, 1, 360);
    ShapeSampleContext fromBelow(Point3f(2, -6, 4), {}, {}, .625f);
    auto far = band.Sample(fromBelow, {0, .125f});
    ASSERT_TRUE(far.has_value());
    EXPECT_NEAR(Distance(far->intr.p(), Point3f(2, -2, 4)), 0, 3e-6);
    EXPECT_NEAR(far->intr.n.y, -1, 1e-6);
    EXPECT_NEAR(far->intr.uv.x, .5f, 1e-6);
    EXPECT_NEAR(far->intr.uv.y, .5f, 1e-6);
    EXPECT_NEAR(far->pdf, 1 / (2 * Pi * (1 - std::sqrt(Float(8) / 9))), 4e-6);
    ShapeSampleContext fromPole(Point3f(2, -3, 7), {}, {}, .625f);
    EXPECT_FALSE(band.Sample(fromPole, {0, .75f}));
    EXPECT_EQ(band.PDF(fromPole, Vector3f(0, 0, -1)), 0);

    int accepted = 0, rejected = 0;
    for (int y = 0; y < 16; ++y)
        for (int x = 0; x < 16; ++x) {
            Point2f u((x + .5f) / 16, (y + .5f) / 16);
            auto proposal = full.Sample(fromBelow, u), sample = band.Sample(fromBelow, u);
            ASSERT_TRUE(proposal.has_value());
            Vector3f wi = Normalize(proposal->intr.p() - fromBelow.p());
            auto hit = band.Intersect(fromBelow.SpawnRay(wi));
            ASSERT_EQ(sample.has_value(), hit.has_value());
            if (hit) {
                ++accepted;
                EXPECT_NEAR(Distance(sample->intr.p(), hit->intr.p()), 0, 2e-5);
                EXPECT_EQ(sample->intr.time, fromBelow.time);
                EXPECT_EQ(sample->pdf, proposal->pdf);
                EXPECT_NEAR(band.PDF(fromBelow, wi), sample->pdf, 5e-6);
            } else {
                ++rejected;
                EXPECT_EQ(band.PDF(fromBelow, wi), 0);
            }
        }
    EXPECT_GT(accepted, 0);
    EXPECT_GT(rejected, 0);
}

TEST(Shape, EmptyQuadricsHaveNoSamplingDensity) {
    Transform identity;
    Disk ring(&identity, &identity, false, 0, 2, 2, 180);
    Disk line(&identity, &identity, false, 0, 2, 1, 0);
    Sphere equator(&identity, &identity, false, 1, 0, 0, 360);
    Sphere meridian(&identity, &identity, false, 1, -1, 1, 0);
    ConstantSpectrum one(1);
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    Interaction intr(Point3fi(Point3f(1, 0, 0)), Normal3f(1, 0, 0));
    Point2f u(.5f, .5f);
    for (Shape s : {Shape(&ring), Shape(&line), Shape(&equator), Shape(&meridian)}) {
        EXPECT_EQ(s.Area(), 0);
        EXPECT_FALSE(s.Sample(u));
        EXPECT_EQ(s.PDF(intr), 0);
        DiffuseAreaLight light(identity, {}, &one, 1, s, nullptr, {}, nullptr, false);
        EXPECT_FALSE(light.SampleLe(u, u, lambda, 0));
        Float pos, dir;
        light.PDF_Le(intr, {1, 0, 0}, &pos, &dir);
        EXPECT_EQ(pos, 0);
        for (Float z : {0.f, 3.f}) {
            ShapeSampleContext ctx(Point3f(0, 0, z), {}, {}, 0);
            EXPECT_FALSE(s.Sample(ctx, u));
            EXPECT_EQ(s.PDF(ctx, Vector3f(0, 0, -1)), 0);
            LightSampleContext receiver(ctx.pi, {}, {});
            EXPECT_FALSE(light.SampleLi(receiver, u, lambda, false));
            EXPECT_EQ(light.PDF_Li(receiver, {0, 0, -1}, false), 0);
        }
    }
}

TEST(Shape, CompleteQuadricsKeepTheirSampleSequence) {
    Transform identity;
    Disk disk(&identity, &identity, false, 1, 3, 0, 360);
    Sphere sphere(&identity, &identity, false, 3, -3, 3, 360);
    for (Point2f u : {Point2f(0, 0), Point2f(.25f, .75f), Point2f(.5f, .5f),
                      Point2f(.625f, .5f), Point2f(.75f, .875f)}) {
        auto d = disk.Sample(u), s = sphere.Sample(u);
        ASSERT_TRUE(d && s);
        Point2f pd = SampleUniformDiskConcentric(u);
        EXPECT_EQ(d->intr.p(), Point3f(3 * pd.x, 3 * pd.y, 1));
        Point3f ps = Point3f(0, 0, 0) + 3 * SampleUniformSphere(u);
        ps *= 3 / Distance(ps, Point3f(0, 0, 0));
        Point3fi pi = identity(Point3fi(ps, gamma(5) * Abs(Vector3f(ps))));
        EXPECT_EQ(s->intr.p(), Point3f(pi));
        EXPECT_EQ(s->intr.pi.Error(), pi.Error());
        EXPECT_EQ(s->intr.n, Normalize(Normal3f(ps.x, ps.y, ps.z)));
        EXPECT_EQ(d->pdf, 1 / (9 * Pi));
        EXPECT_EQ(s->pdf, 1 / (36 * Pi));
    }
}

TEST(DiffuseAreaLight, ClippedQuadricsEmitOnlyFromTheirSurface) {
    Transform identity;
    Disk disk(&identity, &identity, false, 0, 3, 1, 180);
    Sphere band(&identity, &identity, true, 1, -.5f, .5f, 180);
    ConstantSpectrum one(1);
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    for (Shape s : {Shape(&disk), Shape(&band)}) {
        DiffuseAreaLight light(identity, {}, &one, 2, s, nullptr, {}, nullptr, false);
        for (Point2f u : {Point2f(.125f, .875f), Point2f(.5f, .5f)}) {
            auto le = light.SampleLe(u, {.5f, .5f}, lambda, .625f);
            ASSERT_TRUE(le && le->intr);
            Point3f p = le->intr->p();
            EXPECT_GT(p.y, 0);
            EXPECT_NEAR(le->intr->uv.x, u.y, 1e-6);
            if (s.Is<Disk>()) {
                EXPECT_EQ(p.z, 0);
                EXPECT_NEAR(p.x * p.x + p.y * p.y, 1 + 8 * u.x, 2e-6);
            } else {
                EXPECT_NEAR(p.z, .5f - u.x, 1e-6);
                EXPECT_NEAR(Distance(p, Point3f(0, 0, 0)), 1, 1e-6);
            }
            EXPECT_EQ(le->ray.time, .625f);
            EXPECT_NEAR(Dot(le->intr->n, le->ray.d), 1, 1e-6);
            EXPECT_EQ(le->pdfPos, 1 / s.Area());
            EXPECT_NEAR(le->pdfDir, InvPi, 1e-6);
            Float pos, dir;
            light.PDF_Le(*le->intr, le->ray.d, &pos, &dir);
            EXPECT_EQ(pos, le->pdfPos);
            EXPECT_NEAR(dir, le->pdfDir, 1e-6);
            EXPECT_EQ(le->L[0], 2);
        }

        bool isDisk = s.Is<Disk>();
        LightSampleContext ctx(isDisk ? Point3f(0, 0, 3) : Point3f(0, -3, 0), {}, {});
        auto li = light.SampleLi(ctx, isDisk ? Point2f(.5f, .5f) : Point2f(0, .25f),
                                 lambda, false);
        ASSERT_TRUE(li.has_value());
        EXPECT_NEAR(li->pLight.p().y, isDisk ? std::sqrt(Float(5)) : 1, 2e-6);
        EXPECT_EQ(li->L[0], 2);
        EXPECT_NEAR(light.PDF_Li(ctx, li->wi, false), li->pdf, 5e-6);
        LightSampleContext above(Point3f(0, 0, 3), {}, {});
        EXPECT_EQ(light.PDF_Li(above, {0, 0, -1}, false), 0);
        if (!isDisk)
            EXPECT_FALSE(light.SampleLi(above, {0, .25f}, lambda, false));
    }
}

TEST(ShapeSampleContext, SurfaceAndMediumOrigins) {
    Point3f p(1, 2, 3);
    SurfaceInteraction si(Point3fi(p, Vector3f(.125f, .25f, .5f)), {}, {0, 0, 1},
                          {1, 0, 0}, {0, 1, 0}, {}, {}, .625f, false);
    si.shading.n = Normalize(Normal3f(1, 0, 1));
    ShapeSampleContext surface(si);
    EXPECT_EQ(surface.p(), p);
    EXPECT_EQ(surface.n, Normal3f(0, 0, 1));
    EXPECT_EQ(surface.ns, si.shading.n);
    EXPECT_EQ(surface.pi.Error(), si.pi.Error());
    MediumInteraction mi(p, {0, 0, 1}, .25f, nullptr, nullptr);
    ShapeSampleContext medium(mi);
    EXPECT_EQ(medium.n, Normal3f(0, 0, 0));
    EXPECT_EQ(medium.ns, Normal3f(0, 0, 0));
    for (Float sign : {-1.f, 1.f}) {
        Vector3f w(1, 0, sign);
        Ray a = surface.SpawnRay(w), b = medium.SpawnRay(w);
        EXPECT_EQ(a.d, w);
        EXPECT_EQ(a.time, si.time);
        EXPECT_EQ(a.o, surface.OffsetRayOrigin(p + w));
        EXPECT_EQ(a.o.x, p.x);
        EXPECT_EQ(a.o.y, p.y);
        EXPECT_GT(sign * (a.o.z - p.z), .5f);
        EXPECT_EQ(b.d, w);
        EXPECT_EQ(b.time, mi.time);
        EXPECT_EQ(b.o, p);
    }
}

TEST(Cylinder, ClippedFactoryAndSampling) {
    Transform t = Translate({2, -1, 3}), inv = Inverse(t);
    pstd::pmr::monotonic_buffer_resource arena;
    for (bool reverse : {false, true}) {
        SceneParameters p;
        p.Floats("float", "radius", {2});
        p.Floats("float", "zmin", {3});
        p.Floats("float", "zmax", {-1});
        p.Floats("float", "phimax", {180});
        auto shapes = Shape::Create("cylinder", &t, &inv, reverse, p.Dict(), {},
                                    nullptr, Allocator(&arena));
        ASSERT_EQ(shapes.size(), 1u);
        Shape cylinder = shapes[0];
        ASSERT_TRUE(cylinder.Is<Cylinder>());
        EXPECT_EQ(cylinder.Area(), 8 * Pi);
        EXPECT_EQ(cylinder.NormalBounds().cosTheta, -1);
        ShapeSampleContext ctx(Point3f(2, -1, 3), {}, {}, .375f);
        Point2f u(.25f, .5f);
        auto area = cylinder.Sample(u), solid = cylinder.Sample(ctx, u);
        ASSERT_TRUE(area && solid);
        EXPECT_NEAR(Distance(area->intr.p(), Point3f(2, 1, 3)), 0, 1e-6);
        EXPECT_EQ(area->intr.uv, Point2f(.5f, .25f));
        EXPECT_NEAR(area->intr.n.y, reverse ? -1 : 1, 1e-6);
        EXPECT_EQ(area->pdf, 1 / (8 * Pi));
        EXPECT_EQ(cylinder.PDF(area->intr), area->pdf);
        EXPECT_EQ(solid->intr.time, ctx.time);
        EXPECT_NEAR(solid->pdf, 1 / (2 * Pi), 1e-6);
        EXPECT_NEAR(cylinder.PDF(ctx, {0, 1, 0}), solid->pdf, 1e-6);
        EXPECT_EQ(cylinder.PDF(ctx, {0, -1, 0}), 0);
        EXPECT_EQ(cylinder.PDF(ctx, Normalize(Vector3f(0, 1, 2))), 0);
        Ray ray({2, -5, 3}, {0, 2, 0});
        EXPECT_FALSE(cylinder.IntersectP(ray, 2));
        auto hit = cylinder.Intersect(ray, 4);
        ASSERT_TRUE(hit.has_value());
        EXPECT_NEAR(hit->tHit, 3, 1e-6);
        EXPECT_NEAR(hit->intr.n.y, reverse ? -1 : 1, 1e-6);
    }
}

TEST(Sphere, InverseShearCancellation) {
    SquareMatrix<4> m;
    m[1][2] = -1;
    m[1][3] = -4;
    m[2][3] = 8;
    Transform t(m), inv = Inverse(t);
    Sphere sphere(&t, &inv, false, 1, -1, 1, 360);
    Ray ray({0, Float(.6), 4}, {0, -1, 1});
    auto hit = sphere.Intersect(ray, 10);
    ASSERT_TRUE(hit.has_value());
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(hit->tHit, 0x1.999999999999ap+1);
    EXPECT_EQ(hit->intr.n.y, 0x1.e5b9d136c6d96p-1);
#else
    EXPECT_EQ(hit->tHit, 0x1.99999cp+1f);
    EXPECT_EQ(hit->intr.n.y, 0x1.e5b9d6p-1f);
#endif
}

TEST(Shape, ProjectedOriginWhenInverseWRoundsDown) {
    Transform t(Scale(107, 1, 1).GetMatrix()), inv = Inverse(t);
    ASSERT_EQ(inv.GetMatrix()[3][3], NextFloatDown(Float(1)));
    Sphere sphere(&t, &inv, false, 1, -1, 1, 360);
    Cylinder cylinder(&t, &inv, false, 1, -1, 1, 360);
    Disk disk(&t, &inv, false, 0, 1, 0, 360);
    Ray ray({0, 1.625f, .5f}, {0, -1, 0}), axial({0, .5f, 1.625f}, {0, 0, -1});
    auto ball = sphere.Intersect(ray, 2), side = cylinder.Intersect(ray, 2);
    auto face = disk.Intersect(axial, 2);
    ASSERT_TRUE(ball && side && face);
    EXPECT_EQ(ball->tHit, Float(1.625) - std::sqrt(Float(.75)));
    EXPECT_EQ(side->tHit, .625f);
    EXPECT_EQ(face->tHit, 1.625f);
}

TEST(Curve, SplitBvhKeepsParentFrameAndShadowThreshold) {
    Transform id;
    Point3f cp[] = {{-1, 0, 0}, {-.4f, .35f, .3f}, {.4f, -.2f, -.1f}, {1, 0, .2f}};
    for (CurveType type : {CurveType::Flat, CurveType::Cylinder}) {
        CurveCommon common({cp, 4}, .25f, .08f, type, {}, &id, &id, false);
        Curve curves[] = {{&common, 0, .25f}, {&common, .25f, .5f},
                          {&common, .5f, .75f}, {&common, .75f, 1}};
        SimplePrimitive a(&curves[0], nullptr), b(&curves[1], nullptr),
            c(&curves[2], nullptr), d(&curves[3], nullptr);
        BVHAggregate tree({&a, &b, &c, &d});
        for (int i = 0; i < 8; ++i) {
            Ray ray({-.37f, .14f + i * .025f, -1.5f}, {.17f, -.08f, 1.2f});
            auto hit = tree.Intersect(ray, 10);
            ASSERT_EQ(hit.has_value(), i < 6);
            EXPECT_EQ(tree.IntersectP(ray, 10), i < 6);
            if (!hit)
                continue;
            auto direct = curves[1].Intersect(ray, 10);
            ASSERT_TRUE(direct.has_value());
            EXPECT_EQ(hit->tHit, direct->tHit);
            EXPECT_EQ(hit->intr.uv, direct->intr.uv);
            EXPECT_EQ(hit->intr.dpdu, direct->intr.dpdu);
            EXPECT_EQ(hit->intr.dpdv, direct->intr.dpdv);
            EXPECT_FALSE(tree.IntersectP(ray, direct->tHit - 1e-5f));
            EXPECT_TRUE(tree.IntersectP(ray, direct->tHit + 1e-5f));
        }
    }
}

TEST(Shape, ParallelMeshFactoriesKeepFaceIdentity) {
    Transform id;
    for (bool patch : {false, true}) {
        // One element past the parallel threshold leaves a partial final chunk.
        int count = patch ? 16385 : 65537;
        SceneParameters p;
        p.Floats("point3", "P", {0, 0, 2, 1, 0, 2, 0, 1, 2, 1, 1, 2});
        auto &indices = p.Add("integer", "indices");
        for (int i = 0; i < count; ++i)
            for (int v = 0; v < (patch ? 4 : 3); ++v)
                indices.AddInt(v);
        auto &faces = p.Add("integer", "faceIndices");
        for (int i = 0; i < count; ++i)
            faces.AddInt(count - i);

        auto shapes = Shape::Create(patch ? "bilinearmesh" : "trianglemesh", &id, &id,
                                    false, p.Dict(), {}, nullptr, {});
        ASSERT_EQ(size_t(count), shapes.size());
        for (int i = 0; i < count; ++i) {
            if (patch)
                ASSERT_EQ(i, shapes[i].Cast<BilinearPatch>()->BlpIndex());
            else {
                auto tri = shapes[i].Cast<Triangle>();
                ASSERT_EQ(i, tri->TriIndex());
                ASSERT_EQ(tri->GetMesh(), Triangle::GetMeshByIndex(tri->MeshIndex()));
            }
        }
        for (int i : {0, count / 2, count - 2, count - 1}) {
            Ray ray({.125f, .25f, 0}, {0, 0, 1});
            auto hit = shapes[i].Intersect(ray);
            ASSERT_TRUE(hit.has_value());
            EXPECT_EQ(count - i, hit->intr.faceIndex);
            EXPECT_EQ(2, hit->tHit);
            EXPECT_EQ(patch ? 1 : .5f, shapes[i].Area());
        }
    }
}

TEST(Shape, InvalidMeshInputsDoNotProduceFaces) {
    Transform id;
    for (bool patch : {false, true}) {
        int count = patch ? 4 : 3;
        for (int badIndex : {-1, count}) {
            SceneParameters p;
            if (patch)
                p.Floats("point3", "P", {0, 0, 1, 1, 0, 1, 0, 1, 1, 1, 1, 1});
            else
                p.Floats("point3", "P", {0, 0, 1, 1, 0, 1, 0, 1, 1});
            auto &indices = p.Add("integer", "indices");
            for (int i = 0; i < count - 1; ++i)
                indices.AddInt(i);
            indices.AddInt(badIndex);
#if GTEST_HAS_DEATH_TEST && !defined(PBRT_IS_WINDOWS)
            // Scene loading requires a mesh, even when diagnostics are suppressed.
            FileLoc loc("invalid.pbrt");
            loc.line = 7;
            loc.column = 4;
            const char *name = patch ? "bilinearmesh" : "trianglemesh";
            EXPECT_EXIT(Shape::Create(name, &id, &id, false, p.Dict(), {}, &loc, {}),
                        ::testing::ExitedWithCode(1),
                        StringPrintf("invalid[.]pbrt:7:4: %s: vertex index %d out of "
                                     "bounds for %d vertices", name, badIndex, count));
#endif
            if (patch) {
                auto mesh = BilinearPatch::CreateMesh(&id, false, p.Dict(), nullptr, {});
                ASSERT_EQ(nullptr, mesh);
                EXPECT_TRUE(BilinearPatch::CreatePatches(mesh, {}).empty());
            } else {
                auto mesh = Triangle::CreateMesh(&id, false, p.Dict(), nullptr, {});
                ASSERT_EQ(nullptr, mesh);
                EXPECT_TRUE(Triangle::CreateTriangles(mesh, {}).empty());
            }
        }
    }
}

TEST(Shape, IncompleteAttributesKeepTheValidFace) {
    Transform id;
    for (bool patch : {false, true}) {
        SceneParameters p;
        if (patch)
            p.Floats("point3", "P", {0, 0, 2, 1, 0, 2, 0, 1, 2, 1, 1, 2});
        else {
            p.Floats("point3", "P", {0, 0, 2, 1, 0, 2, 0, 1, 2});
            p.Floats("vector3", "S", {0, 0, 1});
        }
        p.Floats("normal", "N", {1, 0, 0});
        p.Floats("point2", "uv", {8, 9});
        auto &faces = p.Add("integer", "faceIndices");
        faces.AddInt(12);
        faces.AddInt(34);
        auto &indices = p.Add("integer", "indices");
        for (int i = 0; i < (patch ? 4 : 3); ++i)
            indices.AddInt(i);
        // A partial trailing face is discarded before checking vertex indices.
        indices.AddInt(99);
        auto shapes = Shape::Create(patch ? "bilinearmesh" : "trianglemesh", &id, &id,
                                    false, p.Dict(), {}, nullptr, {});
        ASSERT_EQ(1u, shapes.size());
        EXPECT_EQ(patch ? 1 : .5f, shapes[0].Area());
        Ray ray({.25f, .125f, 0}, {0, 0, 1});
        auto hit = shapes[0].Intersect(ray);
        ASSERT_TRUE(hit.has_value());
        EXPECT_EQ(2, hit->tHit);
        EXPECT_EQ(Normal3f(0, 0, 1), hit->intr.shading.n);
        EXPECT_EQ(0, hit->intr.faceIndex);
        // Default triangle UVs are (0,0), (1,0), (1,1). Patch UVs are (u,v).
        EXPECT_EQ(Point2f(patch ? .25f : .375f, .125f), hit->intr.uv);
    }
}

TEST(Curve, RejectsInconsistentControlPointsAndRibbonNormals) {
    Transform id;
    auto create = [&](int degree, const char *basis, int points, int normals) {
        SceneParameters p;
        p.Add("integer", "degree").AddInt(degree);
        p.Add("integer", "splitdepth").AddInt(0);
        p.Add("string", "basis").AddString(basis);
        p.Add("string", "type").AddString("ribbon");
        auto &cp = p.Add("point3", "P");
        for (int i = 0; i < points; ++i)
            for (int value : {i, 0, 0})
                cp.AddFloat(value);
        if (normals) {
            auto &n = p.Add("normal", "N");
            for (int i = 0; i < normals; ++i)
                for (int value : {0, i, 1})
                    n.AddFloat(value);
        }
        return Curve::Create(&id, &id, false, p.Dict(), nullptr, {});
    };
    EXPECT_TRUE(create(1, "bezier", 4, 2).empty());
    EXPECT_TRUE(create(3, "unknown", 4, 2).empty());
    EXPECT_TRUE(create(3, "bezier", 5, 2).empty());
    EXPECT_TRUE(create(3, "bspline", 3, 2).empty());
    EXPECT_TRUE(create(3, "bezier", 7, 0).empty());
    EXPECT_TRUE(create(3, "bezier", 7, 2).empty());
    auto curves = create(3, "bezier", 7, 3);
    ASSERT_EQ(2u, curves.size());
    for (int i = 0; i < 2; ++i) {
        Float x = 1.5f + 3 * i;
        auto hit = curves[i].Intersect(Ray({x, 0, -1}, {0, 0, 1}));
        ASSERT_TRUE(hit.has_value());
        EXPECT_NEAR(.5f, hit->intr.uv.x, 1e-6);
        EXPECT_NEAR(1, hit->tHit, 1e-6);
    }
}

TEST(Curve, FactorySplitsBezierAndBSplineBases) {
    Transform id;
    pstd::pmr::monotonic_buffer_resource arena;
    for (bool bezier : {false, true})
        for (int degree : {2, 3})
            for (const char *type : {"flat", "cylinder", "ribbon"}) {
                SceneParameters p;
                p.Add("integer", "degree").AddInt(degree);
                p.Add("integer", "splitdepth").AddInt(2);
                p.Add("string", "basis").AddString(bezier ? "bezier" : "bspline");
                p.Add("string", "type").AddString(type);
                p.Floats("float", "width0", {.25f});
                p.Floats("float", "width1", {.75f});
                if (degree == 2)
                    p.Floats("point3", "P", {0, 0, 0, 1, 0, 0, 2, 0, 0});
                else
                    p.Floats("point3", "P", {0, 0, 0, 1, 0, 0, 2, 0, 0, 3, 0, 0});
                if (type[0] == 'r')
                    p.Floats("normal", "N", {0, -.5f, 1, 0, .5f, 1});
                auto curves = Shape::Create("curve", &id, &id, false, p.Dict(), {},
                                            nullptr, Allocator(&arena));
                ASSERT_EQ(curves.size(), 4u);
                Float length = bezier ? Float(degree) : 1;
                Float x0 = bezier ? 0 : (degree - 1) * .5f;
                for (int i = 0; i < 4; ++i) {
                    Shape piece = curves[i];
                    ASSERT_TRUE(piece.Is<Curve>());
                    EXPECT_EQ(i * .25f, piece.Cast<Curve>()->UMin());
                    EXPECT_EQ((i + 1) * .25f, piece.Cast<Curve>()->UMax());
                    Float u = (i + .5f) * .25f, x = x0 + u * length;
                    EXPECT_NEAR(piece.Area(), length * (.25f + .5f * u) * .25f, 1e-6);
                    EXPECT_EQ(piece.NormalBounds().cosTheta, -1);
                    Ray ray({x, 0, -2}, {0, 0, 1});
                    auto hit = piece.Intersect(ray, 3);
                    ASSERT_TRUE(hit.has_value());
                    EXPECT_NEAR(hit->tHit, 2, 1e-6);
                    EXPECT_NEAR(hit->intr.uv.x, u, 1e-6);
                    EXPECT_NEAR(hit->intr.uv.y, .5f, 1e-6);
                    EXPECT_NEAR(hit->intr.dpdu.x, length, 2e-6);
                    EXPECT_FALSE(piece.IntersectP(ray, 1));
                }
            }
}

TEST(Shape, DiagnosticsUseEffectiveClipAndOrientation) {
    Transform reflected = Scale(-1, 1, 1);
    Sphere sphere(&reflected, &reflected, false, 2, -4, .75f, 90);
    Disk disk(&reflected, &reflected, true, .5f, 3, 1.25f, 180);
    Cylinder cylinder(&reflected, &reflected, false, 2, 3, -1, 90);
    std::string cap = Shape(&sphere).ToString();
    EXPECT_NE(cap.find("radius: 2 zMin: -2 zMax: 0.75"), std::string::npos);
    EXPECT_NE(cap.find("phiMax: 1.570"), std::string::npos);
    EXPECT_NE(cap.find("reverseOrientation: false"), std::string::npos);
    EXPECT_NE(cap.find("transformSwapsHandedness: true"), std::string::npos);
    std::string annulus = Shape(&disk).ToString();
    EXPECT_NE(annulus.find("height: 0.5 radius: 3 innerRadius: 1.25"), std::string::npos);
    EXPECT_NE(annulus.find("reverseOrientation: true"), std::string::npos);
    EXPECT_NE(annulus.find("phiMax: 3.141"), std::string::npos);
    EXPECT_NE(Shape(&cylinder).ToString().find("radius: 2 zMin: -1 zMax: 3"),
              std::string::npos);
}
