// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/shapes.h>

#include <pbrt/textures.h>
#ifdef PBRT_BUILD_GPU_RENDERER
#include <pbrt/gpu/util.h>
#endif  // PBRT_BUILD_GPU_RENDERER
#include <pbrt/interaction.h>
#include <pbrt/options.h>
#include <pbrt/paramdict.h>
#include <pbrt/util/check.h>
#include <pbrt/util/error.h>
#include <pbrt/util/file.h>
#include <pbrt/util/float.h>
#include <pbrt/util/image.h>
#include <pbrt/util/loopsubdiv.h>
#include <pbrt/util/lowdiscrepancy.h>
#include <pbrt/util/math.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/print.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/splines.h>
#include <pbrt/util/stats.h>

#include <algorithm>

namespace pbrt {

// Sphere Method Definitions
PBRT_CPU_GPU Bounds3f Sphere::Bounds() const {
    return (*renderFromObject)(
        Bounds3f(Point3f(-radius, -radius, zMin), Point3f(radius, radius, zMax)));
}

PBRT_CPU_GPU pstd::optional<ShapeSample> Sphere::Sample(Point2f u) const {
    Point3f pObj = Point3f(0, 0, 0) + radius * SampleUniformSphere(u);
    // Reproject _pObj_ to sphere surface and compute _pObjError_
    pObj *= radius / Distance(pObj, Point3f(0, 0, 0));
    Vector3f pObjError = gamma(5) * Abs((Vector3f)pObj);

    // Compute surface normal for sphere sample and return _ShapeSample_
    Normal3f nObj(pObj.x, pObj.y, pObj.z);
    Normal3f n = Normalize((*renderFromObject)(nObj));
    if (reverseOrientation)
        n *= -1;
    // Compute $(u, v)$ coordinates for sphere sample
    Float theta = SafeACos(pObj.z / radius);
    Float phi = std::atan2(pObj.y, pObj.x);
    if (phi < 0)
        phi += 2 * Pi;
    Point2f uv(phi / phiMax, (theta - thetaZMin) / (thetaZMax - thetaZMin));

    Point3fi pi = (*renderFromObject)(Point3fi(pObj, pObjError));
    return ShapeSample{Interaction(pi, n, uv), 1 / Area()};
}

std::string Sphere::ToString() const {
    return StringPrintf("[ Sphere renderFromObject: %s "
                        "objectFromRender: %s reverseOrientation: %s "
                        "transformSwapsHandedness: %s radius: %f zMin: %f "
                        "zMax: %f thetaMin: %f "
                        "thetaMax: %f phiMax: %f ]",
                        *renderFromObject, *objectFromRender, reverseOrientation,
                        transformSwapsHandedness, radius, zMin, zMax, thetaZMin,
                        thetaZMax, phiMax);
}

Sphere *Sphere::Create(const Transform *renderFromObject,
                       const Transform *objectFromRender, bool reverseOrientation,
                       const ParameterDictionary &parameters, const FileLoc *loc,
                       Allocator alloc) {
    Float radius = parameters.GetOneFloat("radius", 1.f);
    Float zmin = parameters.GetOneFloat("zmin", -radius);
    Float zmax = parameters.GetOneFloat("zmax", radius);
    Float phimax = parameters.GetOneFloat("phimax", 360.f);
    return alloc.new_object<Sphere>(renderFromObject, objectFromRender,
                                    reverseOrientation, radius, zmin, zmax, phimax);
}

// Disk Method Definitions
PBRT_CPU_GPU Bounds3f Disk::Bounds() const {
    return (*renderFromObject)(
        Bounds3f(Point3f(-radius, -radius, height), Point3f(radius, radius, height)));
}

PBRT_CPU_GPU DirectionCone Disk::NormalBounds() const {
    Normal3f n = (*renderFromObject)(Normal3f(0, 0, 1));
    if (reverseOrientation)
        n = -n;
    return DirectionCone(Vector3f(n));
}

std::string Disk::ToString() const {
    return StringPrintf(
        "[ Disk renderFromObject: %s objectFromRender: %s "
        "reverseOrientation: %s "
        "transformSwapsHandedness: %s height: %f radius: %f innerRadius: %f "
        "phiMax: %f ]",
        *renderFromObject, *objectFromRender, reverseOrientation,
        transformSwapsHandedness, height, radius, innerRadius, phiMax);
}

Disk *Disk::Create(const Transform *renderFromObject, const Transform *objectFromRender,
                   bool reverseOrientation, const ParameterDictionary &parameters,
                   const FileLoc *loc, Allocator alloc) {
    Float height = parameters.GetOneFloat("height", 0.);
    Float radius = parameters.GetOneFloat("radius", 1);
    Float innerRadius = parameters.GetOneFloat("innerradius", 0);
    Float phimax = parameters.GetOneFloat("phimax", 360);
    return alloc.new_object<Disk>(renderFromObject, objectFromRender, reverseOrientation,
                                  height, radius, innerRadius, phimax);
}

// Cylinder Method Definitions
PBRT_CPU_GPU Bounds3f Cylinder::Bounds() const {
    return (*renderFromObject)(
        Bounds3f({-radius, -radius, zMin}, {radius, radius, zMax}));
}

std::string Cylinder::ToString() const {
    return StringPrintf("[ Cylinder renderFromObject: %s objectFromRender: %s "
                        "reverseOrientation: %s "
                        "transformSwapsHandedness: %s radius: %f zMin: %f zMax: %f "
                        "phiMax: %f ]",
                        *renderFromObject, *objectFromRender, reverseOrientation,
                        transformSwapsHandedness, radius, zMin, zMax, phiMax);
}

Cylinder *Cylinder::Create(const Transform *renderFromObject,
                           const Transform *objectFromRender, bool reverseOrientation,
                           const ParameterDictionary &parameters, const FileLoc *loc,
                           Allocator alloc) {
    Float radius = parameters.GetOneFloat("radius", 1);
    Float zmin = parameters.GetOneFloat("zmin", -1);
    Float zmax = parameters.GetOneFloat("zmax", 1);
    Float phimax = parameters.GetOneFloat("phimax", 360);
    return alloc.new_object<Cylinder>(renderFromObject, objectFromRender,
                                      reverseOrientation, radius, zmin, zmax, phimax);
}

STAT_PIXEL_RATIO("Intersections/Ray-Triangle intersection tests", nTriHits, nTriTests);

std::string TriangleIntersection::ToString() const {
    return StringPrintf("[ TriangleIntersection b0: %f b1: %f b2: %f t: %f ]", b0, b1, b2,
                        t);
}

pstd::vector<const TriangleMesh *> *Triangle::allMeshes;
#if defined(PBRT_BUILD_GPU_RENDERER)
PBRT_GPU pstd::vector<const TriangleMesh *> *allTriangleMeshesGPU;
#endif

void Triangle::Init(Allocator alloc) {
    allMeshes = alloc.new_object<pstd::vector<const TriangleMesh *>>(alloc);
#if defined(PBRT_BUILD_GPU_RENDERER)
    if (Options->useGPU)
        CUDA_CHECK(cudaMemcpyToSymbol((const void *)&allTriangleMeshesGPU,
                                     (const void *)&allMeshes, sizeof(allMeshes)));
#endif
}

STAT_MEMORY_COUNTER("Memory/Triangles", triangleBytes);

// Triangle Functions
PBRT_CPU_GPU pstd::optional<TriangleIntersection> IntersectTriangle(const Ray &ray, Float tMax,
                                                       Point3f p0, Point3f p1,
                                                       Point3f p2) {
#if defined(__clang__) && !defined(PBRT_IS_GPU_CODE)
#pragma clang fp contract(off)
#endif
    // Return no intersection if triangle is degenerate
    if (LengthSquared(Cross(p2 - p0, p1 - p0)) == 0)
        return {};

    // Transform triangle vertices to ray coordinate space
    // Translate vertices based on ray origin
    Point3f p0t = p0 - Vector3f(ray.o);
    Point3f p1t = p1 - Vector3f(ray.o);
    Point3f p2t = p2 - Vector3f(ray.o);

    // Permute components of triangle vertices and ray direction
    int kz = MaxComponentIndex(Abs(ray.d));
    int kx = kz + 1;
    if (kx == 3)
        kx = 0;
    int ky = kx + 1;
    if (ky == 3)
        ky = 0;
    Vector3f d = Permute(ray.d, {kx, ky, kz});
    p0t = Permute(p0t, {kx, ky, kz});
    p1t = Permute(p1t, {kx, ky, kz});
    p2t = Permute(p2t, {kx, ky, kz});

    // Apply shear transformation to translated vertex positions
    Float Sx = -d.x / d.z;
    Float Sy = -d.y / d.z;
    Float Sz = 1 / d.z;
    p0t.x += Sx * p0t.z;
    p0t.y += Sy * p0t.z;
    p1t.x += Sx * p1t.z;
    p1t.y += Sy * p1t.z;
    p2t.x += Sx * p2t.z;
    p2t.y += Sy * p2t.z;

    // Compute edge function coefficients _e0_, _e1_, and _e2_
    Float e0 = DifferenceOfProducts(p1t.x, p2t.y, p1t.y, p2t.x);
    Float e1 = DifferenceOfProducts(p2t.x, p0t.y, p2t.y, p0t.x);
    Float e2 = DifferenceOfProducts(p0t.x, p1t.y, p0t.y, p1t.x);

    // Fall back to double-precision test at triangle edges
    if (sizeof(Float) == sizeof(float) && (e0 == 0.0f || e1 == 0.0f || e2 == 0.0f)) {
        double p2txp1ty = (double)p2t.x * (double)p1t.y;
        double p2typ1tx = (double)p2t.y * (double)p1t.x;
        e0 = (float)(p2typ1tx - p2txp1ty);
        double p0txp2ty = (double)p0t.x * (double)p2t.y;
        double p0typ2tx = (double)p0t.y * (double)p2t.x;
        e1 = (float)(p0typ2tx - p0txp2ty);
        double p1txp0ty = (double)p1t.x * (double)p0t.y;
        double p1typ0tx = (double)p1t.y * (double)p0t.x;
        e2 = (float)(p1typ0tx - p1txp0ty);
    }

    // Perform triangle edge and determinant tests
    if ((e0 < 0 || e1 < 0 || e2 < 0) && (e0 > 0 || e1 > 0 || e2 > 0))
        return {};
    Float det = e0 + e1 + e2;
    if (det == 0)
        return {};

    // Compute scaled hit distance to triangle and test against ray $t$ range
    p0t.z *= Sz;
    p1t.z *= Sz;
    p2t.z *= Sz;
    Float tScaled = e0 * p0t.z + e1 * p1t.z + e2 * p2t.z;
    if (det < 0 && (tScaled >= 0 || tScaled < tMax * det))
        return {};
    else if (det > 0 && (tScaled <= 0 || tScaled > tMax * det))
        return {};

    // Compute barycentric coordinates and $t$ value for triangle intersection
    Float invDet = 1 / det;
    Float b0 = e0 * invDet, b1 = e1 * invDet, b2 = e2 * invDet;
    Float t = tScaled * invDet;
    DCHECK(!IsNaN(t));

    // Ensure that computed triangle $t$ is conservatively greater than zero
    // Compute $\delta_z$ term for triangle $t$ error bounds
    Float maxZt = MaxComponentValue(Abs(Vector3f(p0t.z, p1t.z, p2t.z)));
    Float deltaZ = gamma(3) * maxZt;

    // Compute $\delta_x$ and $\delta_y$ terms for triangle $t$ error bounds
    Float maxXt = MaxComponentValue(Abs(Vector3f(p0t.x, p1t.x, p2t.x)));
    Float maxYt = MaxComponentValue(Abs(Vector3f(p0t.y, p1t.y, p2t.y)));
    Float deltaX = gamma(5) * (maxXt + maxZt);
    Float deltaY = gamma(5) * (maxYt + maxZt);

    // Compute $\delta_e$ term for triangle $t$ error bounds
    Float deltaE = 2 * (gamma(2) * maxXt * maxYt + deltaY * maxXt + deltaX * maxYt);

    // Compute $\delta_t$ term for triangle $t$ error bounds and check _t_
    Float maxE = MaxComponentValue(Abs(Vector3f(e0, e1, e2)));
    Float deltaT =
        3 * (gamma(3) * maxE * maxZt + deltaE * maxZt + deltaZ * maxE) * std::abs(invDet);
    if (t <= deltaT)
        return {};

    // Return _TriangleIntersection_ for intersection
    return TriangleIntersection{b0, b1, b2, t};
}

// Triangle Method Definitions
pstd::vector<Shape> Triangle::CreateTriangles(const TriangleMesh *mesh, Allocator alloc) {
    static std::mutex allMeshesLock;
    allMeshesLock.lock();
    CHECK_LT(allMeshes->size(), 1 << 31);
    int meshIndex = int(allMeshes->size());
    allMeshes->push_back(mesh);
    allMeshesLock.unlock();

    pstd::vector<Shape> tris(mesh->nTriangles, alloc);
    Triangle *t = alloc.allocate_object<Triangle>(mesh->nTriangles);
    if (mesh->nTriangles >= 65536) {
        ParallelFor(0, int64_t(mesh->nTriangles),
                    [t, trisData = tris.data(), meshIndex](int64_t start, int64_t end) {
                        for (int64_t i = start; i < end; ++i) {
                            ::new (static_cast<void *>(&t[i])) Triangle(meshIndex, int(i));
                            trisData[i] = &t[i];
                        }
                    });
    } else {
        for (int i = 0; i < mesh->nTriangles; ++i) {
            alloc.construct(&t[i], meshIndex, i);
            tris[i] = &t[i];
        }
    }
    triangleBytes += mesh->nTriangles * sizeof(Triangle);
    return tris;
}

PBRT_CPU_GPU Bounds3f Triangle::Bounds() const {
    // Get triangle vertices in _p0_, _p1_, and _p2_
    const TriangleMesh *mesh = GetMesh();
    const int *v = &mesh->vertexIndices[3 * triIndex];
    Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];

    return Union(Bounds3f(p0, p1), p2);
}

PBRT_CPU_GPU DirectionCone Triangle::NormalBounds() const {
    // Get triangle vertices in _p0_, _p1_, and _p2_
    const TriangleMesh *mesh = GetMesh();
    const int *v = &mesh->vertexIndices[3 * triIndex];
    Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];

    Normal3f n = Normalize(Normal3f(Cross(p1 - p0, p2 - p0)));
    // Ensure correct orientation of geometric normal for normal bounds
    if (mesh->n) {
        Normal3f ns(mesh->n[v[0]] + mesh->n[v[1]] + mesh->n[v[2]]);
        n = FaceForward(n, ns);
    } else if (mesh->reverseOrientation ^ mesh->transformSwapsHandedness)
        n *= -1;

    return DirectionCone(Vector3f(n));
}

PBRT_CPU_GPU pstd::optional<ShapeIntersection> Triangle::Intersect(const Ray &ray, Float tMax) const {
#ifndef PBRT_IS_GPU_CODE
    ++nTriTests;
#endif
    // Get triangle vertices in _p0_, _p1_, and _p2_
    const TriangleMesh *mesh = GetMesh();
    const int *v = &mesh->vertexIndices[3 * triIndex];
    Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];

    pstd::optional<TriangleIntersection> triIsect =
        IntersectTriangle(ray, tMax, p0, p1, p2);
    if (!triIsect)
        return {};
    SurfaceInteraction intr =
        InteractionFromIntersection(mesh, triIndex, *triIsect, ray.time, -ray.d);
#ifndef PBRT_IS_GPU_CODE
    ++nTriHits;
#endif
    return ShapeIntersection{intr, triIsect->t};
}

PBRT_CPU_GPU bool Triangle::IntersectP(const Ray &ray, Float tMax) const {
#ifndef PBRT_IS_GPU_CODE
    ++nTriTests;
#endif
    // Get triangle vertices in _p0_, _p1_, and _p2_
    const TriangleMesh *mesh = GetMesh();
    const int *v = &mesh->vertexIndices[3 * triIndex];
    Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];

    pstd::optional<TriangleIntersection> isect = IntersectTriangle(ray, tMax, p0, p1, p2);
    if (isect) {
#ifndef PBRT_IS_GPU_CODE
        ++nTriHits;
#endif
        return true;
    } else
        return false;
}

std::string Triangle::ToString() const {
    // Get triangle vertices in _p0_, _p1_, and _p2_
    auto mesh = GetMesh();
    const int *v = &mesh->vertexIndices[3 * triIndex];
    const Point3f &p0 = mesh->p[v[0]];
    const Point3f &p1 = mesh->p[v[1]];
    const Point3f &p2 = mesh->p[v[2]];

    return StringPrintf("[ Triangle meshIndex: %d triIndex: %d -> p [ %s %s %s ] ]",
                        meshIndex, triIndex, p0, p1, p2);
}

TriangleMesh *Triangle::CreateMesh(const Transform *renderFromObject,
                                   bool reverseOrientation,
                                   const ParameterDictionary &parameters,
                                   const FileLoc *loc, Allocator alloc) {
    std::vector<int> vi = parameters.GetIntArray("indices");
    std::vector<Point3f> P = parameters.GetPoint3fArray("P");
    std::vector<Point2f> uvs = parameters.GetPoint2fArray("uv");

    if (vi.empty()) {
        if (P.size() == 3)
            vi = {0, 1, 2};
        else {
            Error(loc, "Vertex indices \"indices\" must be provided with "
                       "triangle mesh.");
            return {};
        }
    } else if ((vi.size() % 3) != 0u) {
        Error(loc,
              "Number of vertex indices %d not a multiple of 3. Discarding %d "
              "excess.",
              int(vi.size()), int(vi.size() % 3));
        while ((vi.size() % 3) != 0u)
            vi.pop_back();
    }

    if (P.empty()) {
        Error(loc, "Vertex positions \"P\" must be provided with triangle mesh.");
        return {};
    }

    if (!uvs.empty() && uvs.size() != P.size()) {
        Error(loc, "Number of \"uv\"s for triangle mesh must match \"P\"s. "
                   "Discarding uvs.");
        uvs = {};
    }

    std::vector<Vector3f> S = parameters.GetVector3fArray("S");
    if (!S.empty() && S.size() != P.size()) {
        Error(loc, "Number of \"S\"s for triangle mesh must match \"P\"s. "
                   "Discarding \"S\"s.");
        S = {};
    }
    std::vector<Normal3f> N = parameters.GetNormal3fArray("N");
    if (!N.empty() && N.size() != P.size()) {
        Error(loc, "Number of \"N\"s for triangle mesh must match \"P\"s. "
                   "Discarding \"N\"s.");
        N = {};
    }

    for (size_t i = 0; i < vi.size(); ++i)
        if (vi[i] >= P.size()) {
            Error(loc,
                  "trianglemesh has out of-bounds vertex index %d (%d \"P\" "
                  "values were given. Discarding this mesh.",
                  vi[i], (int)P.size());
            return {};
        }

    std::vector<int> faceIndices = parameters.GetIntArray("faceIndices");
    if (!faceIndices.empty() && faceIndices.size() != vi.size() / 3) {
        Error(loc,
              "Number of face indices %d does not match number of triangles %d. "
              "Discarding face indices.",
              int(faceIndices.size()), int(vi.size() / 3));
        faceIndices = {};
    }

    return alloc.new_object<TriangleMesh>(
        *renderFromObject, reverseOrientation, std::move(vi), std::move(P), std::move(S),
        std::move(N), std::move(uvs), std::move(faceIndices), alloc);
}

STAT_MEMORY_COUNTER("Memory/Curves", curveBytes);
STAT_PERCENT("Intersections/Ray-curve intersection tests", nCurveHits, nCurveTests);
STAT_COUNTER("Geometry/Curves", nCurves);
STAT_COUNTER("Geometry/Split curves", nSplitCurves);

std::string ToString(CurveType type) {
    switch (type) {
    case CurveType::Flat:
        return "Flat";
    case CurveType::Cylinder:
        return "Cylinder";
    case CurveType::Ribbon:
        return "Ribbon";
    default:
        LOG_FATAL("Unhandled case");
        return "";
    }
}

// CurveCommon Method Definitions
CurveCommon::CurveCommon(pstd::span<const Point3f> c, Float width0, Float width1,
                         CurveType type, pstd::span<const Normal3f> norm,
                         const Transform *renderFromObject,
                         const Transform *objectFromRender, bool reverseOrientation)
    : type(type),
      maxWidth(std::max(width0, width1)),
      renderFromObject(renderFromObject),
      objectFromRender(objectFromRender),
      reverseOrientation(reverseOrientation),
      transformSwapsHandedness(renderFromObject->SwapsHandedness()),
      isIdentityTransform(objectFromRender->IsIdentity() &&
                          renderFromObject->IsIdentity()) {
    width[0] = width0;
    width[1] = width1;
    CHECK_EQ(c.size(), 4);
    for (int i = 0; i < 4; ++i)
        cpObj[i] = c[i];
    if (norm.size() == 2) {
        n[0] = Normalize(norm[0]);
        n[1] = Normalize(norm[1]);
        normalAngle = AngleBetween(n[0], n[1]);
        invSinNormalAngle = 1 / std::sin(normalAngle);
    }
    ++nCurves;
}

std::string CurveCommon::ToString() const {
    return StringPrintf(
        "[ CurveCommon type: %s cpObj: %s width: %s n: %s normalAngle: %f "
        "invSinNormalAngle: %f renderFromObject: %s "
        "objectFromRender: %s "
        "reverseOrientation: %s transformSwapsHandedness: %s ]",
        type, pstd::MakeSpan(cpObj), pstd::MakeSpan(width), pstd::MakeSpan(n),
        normalAngle, invSinNormalAngle, *renderFromObject, *objectFromRender,
        reverseOrientation, transformSwapsHandedness);
}

pstd::vector<Shape> CreateCurve(const Transform *renderFromObject,
                                const Transform *objectFromRender,
                                bool reverseOrientation, pstd::span<const Point3f> c,
                                Float w0, Float w1, CurveType type,
                                pstd::span<const Normal3f> norm, int splitDepth,
                                Allocator alloc) {
    CurveCommon *common = alloc.new_object<CurveCommon>(
        c, w0, w1, type, norm, renderFromObject, objectFromRender, reverseOrientation);

    const int nSegments = 1 << splitDepth;
    pstd::vector<Shape> segments(nSegments, alloc);
    Curve *curves = alloc.allocate_object<Curve>(nSegments);
    for (int i = 0; i < nSegments; ++i) {
        Float uMin = i / (Float)nSegments;
        Float uMax = (i + 1) / (Float)nSegments;
        alloc.construct(&curves[i], common, uMin, uMax);
        segments[i] = &curves[i];
        ++nSplitCurves;
    }

    curveBytes += sizeof(CurveCommon) + nSegments * sizeof(Curve);
    return segments;
}

// Curve Method Definitions
Curve::Curve(const CurveCommon *common, Float uMin, Float uMax)
    : common(common), uMin(uMin), uMax(uMax) {}

PBRT_CPU_GPU Bounds3f Curve::Bounds() const {
    pstd::array<Point3f, 4> cpSeg =
        (uMin == 0 && uMax == 1)
            ? pstd::array<Point3f, 4>{common->cpObj[0], common->cpObj[1],
                                      common->cpObj[2], common->cpObj[3]}
            : CubicBezierControlPoints(pstd::span<const Point3f>(common->cpObj), uMin,
                                       uMax);
    Bounds3f objBounds = Union(Bounds3f(cpSeg[0], cpSeg[1]), Bounds3f(cpSeg[2], cpSeg[3]));
    Float w0 = Lerp(uMin, common->width[0], common->width[1]);
    Float w1 = Lerp(uMax, common->width[0], common->width[1]);
    objBounds = Expand(objBounds, std::max(w0, w1) * 0.5f);
    return (*common->renderFromObject)(objBounds);
}

PBRT_CPU_GPU Float Curve::Area() const {
    pstd::array<Point3f, 4> cpSeg =
        (uMin == 0 && uMax == 1)
            ? pstd::array<Point3f, 4>{common->cpObj[0], common->cpObj[1],
                                      common->cpObj[2], common->cpObj[3]}
            : CubicBezierControlPoints(pstd::span<const Point3f>(common->cpObj), uMin,
                                       uMax);
    Float width0 = Lerp(uMin, common->width[0], common->width[1]);
    Float width1 = Lerp(uMax, common->width[0], common->width[1]);
    Float avgWidth = (width0 + width1) * 0.5f;
    Float approxLength = 0.f;
    for (int i = 0; i < 3; ++i)
        approxLength += Distance(cpSeg[i], cpSeg[i + 1]);
    return approxLength * avgWidth;
}

pstd::optional<ShapeIntersection> Curve::Intersect(const Ray &ray, Float tMax) const {
    pstd::optional<ShapeIntersection> si;
    IntersectRay(ray, tMax, &si);
    return si;
}

bool Curve::IntersectP(const Ray &ray, Float tMax) const {
    return IntersectRay(ray, tMax, nullptr);
}

bool Curve::IntersectRay(const Ray &r, Float tMax,
                         pstd::optional<ShapeIntersection> *si) const {
#ifndef PBRT_IS_GPU_CODE
    ++nCurveTests;
#endif
    // Compute segment control points and half max width on the fly
    pstd::array<Point3f, 4> cpSeg =
        (uMin == 0 && uMax == 1)
            ? pstd::array<Point3f, 4>{common->cpObj[0], common->cpObj[1],
                                      common->cpObj[2], common->cpObj[3]}
            : CubicBezierControlPoints(pstd::span<const Point3f>(common->cpObj), uMin,
                                       uMax);
    Float w0Seg = Lerp(uMin, common->width[0], common->width[1]);
    Float w1Seg = Lerp(uMax, common->width[0], common->width[1]);
    Float segHalfMaxWidth = std::max(w0Seg, w1Seg) * 0.5f;

    // Transform _Ray_ to curve's object space
    Ray ray = common->isIdentityTransform ? r : (*common->objectFromRender)(r);

    // Build orthonormal ray coordinate basis (ex, ey, ez) directly — zero 4x4 matrix inverse!
    Float rayLength = Length(ray.d);
    Float invRayLength = 1 / rayLength;
    Vector3f ez = ray.d * invRayLength;
    Vector3f dx = Cross(ray.d, cpSeg[3] - cpSeg[0]);
    Vector3f exRaw = Cross(dx, ez);
    Float exLen2 = LengthSquared(exRaw);
    Vector3f ex;
    if (exLen2 > 0) {
        ex = exRaw / std::sqrt(exLen2);
    } else {
        Vector3f dy;
        CoordinateSystem(ez, &dx, &dy);
        ex = Cross(dx, ez);
    }
    Vector3f ey = Cross(ez, ex);

    // Project precomputed segment control points into ray space
    Point3f cp0[4];
    for (int i = 0; i < 4; ++i) {
        Vector3f v = cpSeg[i] - ray.o;
        cp0[i] = Point3f(Dot(ex, v), Dot(ey, v), Dot(ez, v));
    }

    // Fast scalar AABB reject against ray segment [0,0,0]..[0,0, zMax]
    Float zMax = rayLength * tMax;
    auto overlapsRay = [](const Point3f p[4], Float hw, Float zm) -> bool {
        Float minX = std::min(std::min(p[0].x, p[1].x), std::min(p[2].x, p[3].x));
        if (minX > hw)
            return false;
        Float maxX = std::max(std::max(p[0].x, p[1].x), std::max(p[2].x, p[3].x));
        if (maxX < -hw)
            return false;
        Float minY = std::min(std::min(p[0].y, p[1].y), std::min(p[2].y, p[3].y));
        if (minY > hw)
            return false;
        Float maxY = std::max(std::max(p[0].y, p[1].y), std::max(p[2].y, p[3].y));
        if (maxY < -hw)
            return false;
        Float minZ = std::min(std::min(p[0].z, p[1].z), std::min(p[2].z, p[3].z));
        if (minZ > zm + hw)
            return false;
        Float maxZ = std::max(std::max(p[0].z, p[1].z), std::max(p[2].z, p[3].z));
        return maxZ >= -hw;
    };

    if (!overlapsRay(cp0, segHalfMaxWidth, zMax))
        return false;

    // Compute refinement depth for curve, _maxDepth_
    Float L0 = 0;
    for (int i = 0; i < 2; ++i)
        L0 = std::max(
            L0, std::max(std::max(std::abs(cp0[i].x - 2 * cp0[i + 1].x + cp0[i + 2].x),
                                  std::abs(cp0[i].y - 2 * cp0[i + 1].y + cp0[i + 2].y)),
                         std::abs(cp0[i].z - 2 * cp0[i + 1].z + cp0[i + 2].z)));
    int maxDepth = 0;
    if (L0 > 0) {
        Float eps = common->maxWidth * .05f;  // width / 20
        int r0 = Log2Int(1.41421356237f * 6.f * L0 / (8.f * eps)) / 2;
        maxDepth = Clamp(r0, 0, 10);
    }

    // Iterative subdivision stack with zMax tightening and deferred SurfaceInteraction
    struct CurveStackItem {
        Point3f cp[4];
        Float u0, u1;
        int depth;
    };
    CurveStackItem stack[16];
    int sp = 0;
    for (int i = 0; i < 4; ++i)
        stack[0].cp[i] = cp0[i];
    stack[0].u0 = uMin;
    stack[0].u1 = uMax;
    stack[0].depth = maxDepth;
    sp = 1;

    bool hitAny = false;
    Float bestT = tMax;
    Float bestU = 0, bestHitWidth = 0, bestPtCurveDist2 = 0;
    Point3f bestPc;
    Vector3f bestDpcdw;
    Normal3f bestNHit;

    const Float w0Common = common->width[0];
    const Float w1Common = common->width[1];

    while (sp > 0) {
        CurveStackItem cur = stack[--sp];
        const Point3f *cp = cur.cp;

        if (cur.depth > 0) {
            // Subdivide cubic Bezier directly without span/array wrappers
            Point3f p01 = (cp[0] + cp[1]) * 0.5f;
            Point3f p12 = (cp[1] + cp[2]) * 0.5f;
            Point3f p23 = (cp[2] + cp[3]) * 0.5f;
            Point3f p012 = (p01 + p12) * 0.5f;
            Point3f p123 = (p12 + p23) * 0.5f;
            Point3f pMid = (p012 + p123) * 0.5f;

            Point3f sub[2][4] = {
                {cp[0], p01, p012, pMid},
                {pMid, p123, p23, cp[3]},
            };
            Float uMid = 0.5f * (cur.u0 + cur.u1);
            Float uEnds[3] = {cur.u0, uMid, cur.u1};
            Float wEnds[3] = {Lerp(uEnds[0], w0Common, w1Common),
                              Lerp(uEnds[1], w0Common, w1Common),
                              Lerp(uEnds[2], w0Common, w1Common)};

            bool ok[2];
            Float minZ[2];
            for (int seg = 0; seg < 2; ++seg) {
                Float hw = 0.5f * std::max(wEnds[seg], wEnds[seg + 1]);
                ok[seg] = overlapsRay(sub[seg], hw, zMax);
                if (ok[seg])
                    minZ[seg] = std::min(std::min(sub[seg][0].z, sub[seg][1].z),
                                         std::min(sub[seg][2].z, sub[seg][3].z));
            }
            // Push farther segment first so nearer segment is tested first
            int first = (ok[0] && ok[1] && minZ[0] > minZ[1]) ? 0 : 1;
            int second = 1 - first;
            int order[2] = {first, second};
            for (int k = 0; k < 2; ++k) {
                int seg = order[k];
                if (!ok[seg])
                    continue;
                CurveStackItem &dst = stack[sp++];
                for (int i = 0; i < 4; ++i)
                    dst.cp[i] = sub[seg][i];
                dst.u0 = uEnds[seg];
                dst.u1 = uEnds[seg + 1];
                dst.depth = cur.depth - 1;
            }
            continue;
        }

        // Leaf test: tangent perpendiculars at curve endpoints
        Float edge = (cp[1].y - cp[0].y) * -cp[0].y + cp[0].x * (cp[0].x - cp[1].x);
        if (edge < 0)
            continue;
        edge = (cp[2].y - cp[3].y) * -cp[3].y + cp[3].x * (cp[3].x - cp[2].x);
        if (edge < 0)
            continue;

        // Find parameter w along linearized segment
        Float segDx = cp[3].x - cp[0].x;
        Float segDy = cp[3].y - cp[0].y;
        Float denom = segDx * segDx + segDy * segDy;
        if (denom == 0)
            continue;
        Float w = (-cp[0].x * segDx - cp[0].y * segDy) / denom;

        // Compute u coordinate and width
        Float u = Clamp(Lerp(w, cur.u0, cur.u1), cur.u0, cur.u1);
        Float hitWidth = Lerp(u, w0Common, w1Common);
        Normal3f nHit;
        if (common->type == CurveType::Ribbon) {
            if (common->normalAngle == 0)
                nHit = common->n[0];
            else {
                Float sin0 =
                    std::sin((1 - u) * common->normalAngle) * common->invSinNormalAngle;
                Float sin1 =
                    std::sin(u * common->normalAngle) * common->invSinNormalAngle;
                nHit = sin0 * common->n[0] + sin1 * common->n[1];
            }
            hitWidth *= AbsDot(nHit, ez);
        }

        // Evaluate cubic Bezier point & tangent directly at wc = Clamp(w, 0, 1)
        Float wc = Clamp(w, Float(0), Float(1));
        Float w1 = 1 - wc;
        Point3f q0 = w1 * cp[0] + wc * cp[1];
        Point3f q1 = w1 * cp[1] + wc * cp[2];
        Point3f q2 = w1 * cp[2] + wc * cp[3];
        Point3f r0 = w1 * q0 + wc * q1;
        Point3f r1 = w1 * q1 + wc * q2;
        Point3f pc = w1 * r0 + wc * r1;

        Float ptCurveDist2 = Sqr(pc.x) + Sqr(pc.y);
        if (ptCurveDist2 > Sqr(hitWidth) * 0.25f)
            continue;
        if (pc.z < 0 || pc.z > zMax)
            continue;

#ifndef PBRT_IS_GPU_CODE
        ++nCurveHits;
#endif
        if (!si)
            return true;

        Float tHit = pc.z * invRayLength;
        if (hitAny && tHit >= bestT)
            continue;

        bestT = tHit;
        zMax = pc.z;
        bestU = u;
        bestHitWidth = hitWidth;
        bestPtCurveDist2 = ptCurveDist2;
        bestPc = pc;
        Vector3f dpcdw = 3 * (r1 - r0);
        if (LengthSquared(dpcdw) == 0)
            dpcdw = cp[3] - cp[0];
        bestDpcdw = dpcdw;
        bestNHit = nHit;
        hitAny = true;
    }

    if (!hitAny)
        return false;

    // Construct SurfaceInteraction ONCE for the winning closest hit
    Float ptCurveDist = std::sqrt(bestPtCurveDist2);
    Float edgeFunc = bestDpcdw.x * -bestPc.y + bestPc.x * bestDpcdw.y;
    Float v = (edgeFunc > 0) ? 0.5f + ptCurveDist / bestHitWidth
                             : 0.5f - ptCurveDist / bestHitWidth;

    Vector3f dpdu, dpdv;
    EvaluateCubicBezier(pstd::MakeConstSpan(common->cpObj), bestU, &dpdu);
    CHECK_NE(Vector3f(0, 0, 0), dpdu);
    if (common->type == CurveType::Ribbon) {
        dpdv = Normalize(Cross(bestNHit, dpdu)) * bestHitWidth;
    } else {
        // Transform dpdu to ray space: rayFromObject(dpdu)
        Vector3f dpduPlane(Dot(ex, dpdu), Dot(ey, dpdu), Dot(ez, dpdu));
        Vector3f dpdvPlane =
            Normalize(Vector3f(-dpduPlane.y, dpduPlane.x, 0)) * bestHitWidth;
        if (common->type == CurveType::Cylinder) {
            // Rodrigues rotation around axis = Normalize(dpduPlane) (orthogonal to dpdvPlane)
            Float rad = Radians(Lerp(v, Float(-90), Float(90)));
            Vector3f axis = Normalize(dpduPlane);
            dpdvPlane = dpdvPlane * std::cos(rad) + Cross(axis, dpdvPlane) * std::sin(rad);
        }
        // Transform dpdvPlane back to object space: objectFromRay(dpdvPlane)
        dpdv = ex * dpdvPlane.x + ey * dpdvPlane.y + ez * dpdvPlane.z;
    }

    Vector3f pError(bestHitWidth, bestHitWidth, bestHitWidth);
    bool flipNormal = common->reverseOrientation ^ common->transformSwapsHandedness;
    Point3fi pi(ray(bestT), pError);
    SurfaceInteraction intr(pi, {bestU, v}, -ez, dpdu, dpdv, Normal3f(), Normal3f(),
                            ray.time, flipNormal);
    if (!common->isIdentityTransform)
        intr = (*common->renderFromObject)(intr);

    *si = ShapeIntersection{intr, bestT};
    return true;
}

PBRT_CPU_GPU pstd::optional<ShapeSample> Curve::Sample(Point2f u) const {
    LOG_FATAL("Curve::Sample not implemented.");
    return {};
}

PBRT_CPU_GPU Float Curve::PDF(const Interaction &) const {
    LOG_FATAL("Curve::PDF not implemented.");
    return {};
}

PBRT_CPU_GPU pstd::optional<ShapeSample> Curve::Sample(const ShapeSampleContext &ctx,
                                          Point2f u) const {
    LOG_FATAL("Curve::Sample not implemented.");
    return {};
}

PBRT_CPU_GPU Float Curve::PDF(const ShapeSampleContext &ctx, Vector3f wi) const {
    LOG_FATAL("Curve::PDF not implemented.");
    return {};
}

std::string Curve::ToString() const {
    return StringPrintf("[ Curve common: %s uMin: %f uMax: %f ]", *common, uMin, uMax);
}

pstd::vector<Shape> Curve::Create(const Transform *renderFromObject,
                                  const Transform *objectFromRender,
                                  bool reverseOrientation,
                                  const ParameterDictionary &parameters,
                                  const FileLoc *loc, Allocator alloc) {
    Float width = parameters.GetOneFloat("width", 1.f);
    Float width0 = parameters.GetOneFloat("width0", width);
    Float width1 = parameters.GetOneFloat("width1", width);

    int degree = parameters.GetOneInt("degree", 3);
    if (degree != 2 && degree != 3) {
        Error(loc, "Invalid degree %d: only degree 2 and 3 curves are supported.",
              degree);
        return {};
    }

    std::string basis = parameters.GetOneString("basis", "bezier");
    if (basis != "bezier" && basis != "bspline") {
        Error(loc,
              "Invalid basis \"%s\": only \"bezier\" and \"bspline\" are "
              "supported.",
              basis);
        return {};
    }

    int nSegments;
    std::vector<Point3f> cp = parameters.GetPoint3fArray("P");
    if (basis == "bezier") {
        // After the first segment, which uses degree+1 control points,
        // subsequent segments reuse the last control point of the previous
        // one and then use degree more control points.
        if (((cp.size() - 1 - degree) % degree) != 0) {
            Error(loc,
                  "Invalid number of control points %d: for the degree %d "
                  "Bezier basis %d + n * %d are required, for n >= 0.",
                  (int)cp.size(), degree, degree + 1, degree);
            return {};
        }
        nSegments = (cp.size() - 1) / degree;
    } else {
        if (cp.size() < degree + 1) {
            Error(loc,
                  "Invalid number of control points %d: for the degree %d "
                  "b-spline basis, must have >= %d.",
                  int(cp.size()), degree, degree + 1);
            return {};
        }
        nSegments = cp.size() - degree;
    }

    CurveType type;
    std::string curveType = parameters.GetOneString("type", "flat");
    if (curveType == "flat")
        type = CurveType::Flat;
    else if (curveType == "ribbon")
        type = CurveType::Ribbon;
    else if (curveType == "cylinder")
        type = CurveType::Cylinder;
    else {
        Error(loc, R"(Unknown curve type "%s".  Using "cylinder".)", curveType);
        type = CurveType::Cylinder;
    }

    std::vector<Normal3f> n = parameters.GetNormal3fArray("N");
    if (!n.empty()) {
        if (type != CurveType::Ribbon) {
            Warning("Curve normals are only used with \"ribbon\" type curves.");
            n = {};
        } else if (n.size() != nSegments + 1) {
            Error(loc,
                  "Invalid number of normals %d: must provide %d normals for "
                  "ribbon "
                  "curves with %d segments.",
                  int(n.size()), nSegments + 1, nSegments);
            return {};
        }
    } else if (type == CurveType::Ribbon) {
        Error(loc, "Must provide normals \"N\" at curve endpoints with ribbon "
                   "curves.");
        return {};
    }

    // This is kind of a hack, but since we dice curves on the GPU we
    // really don't want to have them split here.
    int sd = Options->useGPU ? 0 : parameters.GetOneInt("splitdepth", 3);

    if (type == CurveType::Ribbon && n.empty()) {
        Error(loc, "Must provide normals \"N\" at curve endpoints with ribbon "
                   "curves.");
        return {};
    }

    const int nSub = 1 << sd;
    const size_t totalCurves = size_t(nSegments) * size_t(nSub);
    const bool isBezier = (basis == "bezier");

    CurveCommon *commons = alloc.allocate_object<CurveCommon>(nSegments);
    Curve *curveSlab = alloc.allocate_object<Curve>(totalCurves);
    pstd::vector<Shape> curves(totalCurves, alloc);

    auto initRange = [&](int64_t start, int64_t end) {
        for (int64_t seg = start; seg < end; ++seg) {
            pstd::array<Point3f, 4> segCpBezier;
            int cpOffset = isBezier ? int(seg) * degree : int(seg);
            if (isBezier) {
                if (degree == 2) {
                    segCpBezier = ElevateQuadraticBezierToCubic(
                        pstd::MakeConstSpan(cp).subspan(cpOffset, 3));
                } else {
                    for (int i = 0; i < 4; ++i)
                        segCpBezier[i] = cp[cpOffset + i];
                }
            } else {
                if (degree == 2) {
                    pstd::array<Point3f, 3> bezCp = QuadraticBSplineToBezier(
                        pstd::MakeConstSpan(cp).subspan(cpOffset, 3));
                    segCpBezier =
                        ElevateQuadraticBezierToCubic(pstd::MakeConstSpan(bezCp));
                } else {
                    segCpBezier =
                        CubicBSplineToBezier(pstd::MakeConstSpan(cp).subspan(cpOffset, 4));
                }
            }

            pstd::span<const Normal3f> nspan;
            if (!n.empty())
                nspan = pstd::MakeSpan(&n[seg], 2);

            ::new (static_cast<void *>(&commons[seg])) CurveCommon(
                segCpBezier, Lerp(Float(seg) / Float(nSegments), width0, width1),
                Lerp(Float(seg + 1) / Float(nSegments), width0, width1), type, nspan,
                renderFromObject, objectFromRender, reverseOrientation);

            size_t baseIdx = size_t(seg) * size_t(nSub);
            for (int i = 0; i < nSub; ++i) {
                Float uMin = i / (Float)nSub;
                Float uMax = (i + 1) / (Float)nSub;
                ::new (static_cast<void *>(&curveSlab[baseIdx + i]))
                    Curve(&commons[seg], uMin, uMax);
                curves[baseIdx + i] = &curveSlab[baseIdx + i];
            }
        }
    };

    if (nSegments >= 256 || totalCurves >= 4096)
        ParallelFor(0, int64_t(nSegments), initRange);
    else
        initRange(0, int64_t(nSegments));

    nSplitCurves += totalCurves;
    curveBytes += size_t(nSegments) * sizeof(CurveCommon) + totalCurves * sizeof(Curve);
    return curves;
}

STAT_PIXEL_RATIO("Intersections/Ray-bilinear patch intersection tests", nBLPHits,
                 nBLPTests);

// BilinearPatch Method Definitions
std::string BilinearIntersection::ToString() const {
    return StringPrintf("[ BilinearIntersection uv: %s t: %f", uv, t);
}

BilinearPatchMesh *BilinearPatch::CreateMesh(const Transform *renderFromObject,
                                             bool reverseOrientation,
                                             const ParameterDictionary &parameters,
                                             const FileLoc *loc, Allocator alloc) {
    std::vector<int> vertexIndices = parameters.GetIntArray("indices");
    std::vector<Point3f> P = parameters.GetPoint3fArray("P");
    std::vector<Point2f> uv = parameters.GetPoint2fArray("uv");

    if (vertexIndices.empty()) {
        if (P.size() == 4)
            // single patch
            vertexIndices = {0, 1, 2, 3};
        else {
            Error(loc, "Vertex indices \"indices\" must be provided with "
                       "bilinear patch mesh shape.");
            return {};
        }
    } else if ((vertexIndices.size() % 4) != 0u) {
        Error(loc,
              "Number of vertex indices %d not a multiple of 4. Discarding %d "
              "excess.",
              int(vertexIndices.size()), int(vertexIndices.size() % 4));
        while ((vertexIndices.size() % 4) != 0u)
            vertexIndices.pop_back();
    }

    if (P.empty()) {
        Error(loc, "Vertex positions \"P\" must be provided with bilinear "
                   "patch mesh shape.");
        return {};
    }

    if (!uv.empty() && uv.size() != P.size()) {
        Error(loc, "Number of \"uv\"s for bilinear patch mesh must match \"P\"s. "
                   "Discarding uvs.");
        uv = {};
    }

    std::vector<Normal3f> N = parameters.GetNormal3fArray("N");
    if (!N.empty() && N.size() != P.size()) {
        Error(loc, "Number of \"N\"s for bilinear patch mesh must match \"P\"s. "
                   "Discarding \"N\"s.");
        N = {};
    }

    for (size_t i = 0; i < vertexIndices.size(); ++i)
        if (vertexIndices[i] >= P.size()) {
            Error(loc,
                  "Bilinear patch mesh has out of-bounds vertex index %d (%d "
                  "\"P\" "
                  "values were given. Discarding this mesh.",
                  vertexIndices[i], (int)P.size());
            return {};
        }

    std::vector<int> faceIndices = parameters.GetIntArray("faceIndices");
    if (!faceIndices.empty() && faceIndices.size() != vertexIndices.size() / 4) {
        Error(loc,
              "Number of face indices %d does not match number of bilinear "
              "patches %d. "
              "Discarding face indices.",
              int(faceIndices.size()), int(vertexIndices.size() / 4));
        faceIndices = {};
    }

    // Grab this before the vertexIndices are std::moved...
    size_t nBlps = vertexIndices.size() / 4;

    std::string filename =
        ResolveFilename(parameters.GetOneString("emissionfilename", ""));
    PiecewiseConstant2D *imageDist = nullptr;
    if (!filename.empty()) {
        if (!uv.empty())
            Error(loc, "\"emissionfilename\" is currently ignored for bilinear patches "
                       "if \"uv\" coordinates have been provided--sorry!");
        else {
            ImageAndMetadata im = Image::Read(filename, alloc);
            // Account for v inversion in DiffuseAreaLight lookup, which in turn is there
            // to match ImageTexture...
            im.image.FlipY();
            Bounds2f domain = Bounds2f(Point2f(0, 0), Point2f(1, 1));
            Array2D<Float> d = im.image.GetSamplingDistribution();
            imageDist = alloc.new_object<PiecewiseConstant2D>(d, domain, alloc);
        }
    }

    return alloc.new_object<BilinearPatchMesh>(
        *renderFromObject, reverseOrientation, std::move(vertexIndices), std::move(P),
        std::move(N), std::move(uv), std::move(faceIndices), imageDist, alloc);
}

pstd::vector<Shape> BilinearPatch::CreatePatches(const BilinearPatchMesh *mesh,
                                                 Allocator alloc) {
    static std::mutex allMeshesLock;
    allMeshesLock.lock();
    CHECK_LT(allMeshes->size(), 1 << 31);
    int meshIndex = int(allMeshes->size());
    allMeshes->push_back(mesh);
    allMeshesLock.unlock();

    pstd::vector<Shape> blps(mesh->nPatches, alloc);
    BilinearPatch *patches = alloc.allocate_object<BilinearPatch>(mesh->nPatches);
    if (mesh->nPatches >= 16384) {
        ParallelFor(0, int64_t(mesh->nPatches),
                    [patches, blpsData = blps.data(), mesh, meshIndex](int64_t start,
                                                                       int64_t end) {
                        for (int64_t i = start; i < end; ++i) {
                            ::new (static_cast<void *>(&patches[i]))
                                BilinearPatch(mesh, meshIndex, int(i));
                            blpsData[i] = &patches[i];
                        }
                    });
    } else {
        for (int i = 0; i < mesh->nPatches; ++i) {
            alloc.construct(&patches[i], mesh, meshIndex, i);
            blps[i] = &patches[i];
        }
    }

    return blps;
}

pstd::vector<const BilinearPatchMesh *> *BilinearPatch::allMeshes;
#if defined(PBRT_BUILD_GPU_RENDERER)
PBRT_GPU pstd::vector<const BilinearPatchMesh *> *allBilinearMeshesGPU;
#endif

void BilinearPatch::Init(Allocator alloc) {
    allMeshes = alloc.new_object<pstd::vector<const BilinearPatchMesh *>>(alloc);
#if defined(PBRT_BUILD_GPU_RENDERER)
    if (Options->useGPU)
        CUDA_CHECK(cudaMemcpyToSymbol((const void *)&allBilinearMeshesGPU,
                                     (const void *)&allMeshes,
                                     sizeof(allMeshes)));
#endif
}

STAT_MEMORY_COUNTER("Memory/Bilinear patches", blpBytes);

// BilinearPatch Method Definitions
BilinearPatch::BilinearPatch(const BilinearPatchMesh *mesh, int meshIndex, int blpIndex)
    : meshIndex(meshIndex), blpIndex(blpIndex) {
    blpBytes += sizeof(*this);
    // Store area of bilinear patch in _area_
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    if (IsRectangle(mesh))
        area = Distance(p00, p01) * Distance(p00, p10);
    else {
        // Compute approximate area of bilinear patch
        // FIXME: it would be good to skip this for flat patches, or to
        // be adaptive based on curvature in some manner
        constexpr int na = 3;
        Point3f p[na + 1][na + 1];
        for (int i = 0; i <= na; ++i) {
            Float u = Float(i) / Float(na);
            for (int j = 0; j <= na; ++j) {
                Float v = Float(j) / Float(na);
                p[i][j] = Lerp(u, Lerp(v, p00, p01), Lerp(v, p10, p11));
            }
        }
        area = 0;
        for (int i = 0; i < na; ++i)
            for (int j = 0; j < na; ++j)
                area += 0.5f * Length(Cross(p[i + 1][j + 1] - p[i][j],
                                            p[i + 1][j] - p[i][j + 1]));
    }
}

PBRT_CPU_GPU Bounds3f BilinearPatch::Bounds() const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    return Union(Bounds3f(p00, p01), Bounds3f(p10, p11));
}

PBRT_CPU_GPU DirectionCone BilinearPatch::NormalBounds() const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    // If patch is a triangle, return bounds for single surface normal
    if (p00 == p10 || p10 == p11 || p11 == p01 || p01 == p00) {
        Vector3f dpdu = Lerp(0.5f, p10, p11) - Lerp(0.5f, p00, p01);
        Vector3f dpdv = Lerp(0.5f, p01, p11) - Lerp(0.5f, p00, p10);
        Vector3f n = Normalize(Cross(dpdu, dpdv));
        if (mesh->n) {
            Normal3f ns =
                (mesh->n[v[0]] + mesh->n[v[1]] + mesh->n[v[2]] + mesh->n[v[3]]) / 4;
            n = FaceForward(n, ns);
        } else if (mesh->reverseOrientation ^ mesh->transformSwapsHandedness)
            n = -n;
        return DirectionCone(n);
    }

    // Compute bilinear patch normal _n00_ at $(0,0)$
    Vector3f n00 = Normalize(Cross(p10 - p00, p01 - p00));
    if (mesh->n)
        n00 = FaceForward(n00, mesh->n[v[0]]);
    else if (mesh->reverseOrientation ^ mesh->transformSwapsHandedness)
        n00 = -n00;

    // Compute bilinear patch normals _n10_, _n01_, and _n11_
    Vector3f n10 = Normalize(Cross(p11 - p10, p00 - p10));
    Vector3f n01 = Normalize(Cross(p00 - p01, p11 - p01));
    Vector3f n11 = Normalize(Cross(p01 - p11, p10 - p11));
    if (mesh->n) {
        n10 = FaceForward(n10, mesh->n[v[1]]);
        n01 = FaceForward(n01, mesh->n[v[2]]);
        n11 = FaceForward(n11, mesh->n[v[3]]);
    } else if (mesh->reverseOrientation ^ mesh->transformSwapsHandedness) {
        n10 = -n10;
        n01 = -n01;
        n11 = -n11;
    }

    // Compute average normal and return normal bounds for patch
    Vector3f n = Normalize(n00 + n10 + n01 + n11);
    Float cosTheta = std::min(std::min(Dot(n, n00), Dot(n, n01)), std::min(Dot(n, n10), Dot(n, n11)));
    return DirectionCone(n, Clamp(cosTheta, -1, 1));
}

PBRT_CPU_GPU pstd::optional<ShapeIntersection> BilinearPatch::Intersect(const Ray &ray,
                                                           Float tMax) const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    pstd::optional<BilinearIntersection> blpIsect =
        IntersectBilinearPatch(ray, tMax, p00, p10, p01, p11);
    if (!blpIsect)
        return {};
    SurfaceInteraction intr =
        InteractionFromIntersection(mesh, blpIndex, blpIsect->uv, ray.time, -ray.d);
    return ShapeIntersection{intr, blpIsect->t};
}

PBRT_CPU_GPU bool BilinearPatch::IntersectP(const Ray &ray, Float tMax) const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    return IntersectBilinearPatch(ray, tMax, p00, p10, p01, p11).has_value();
}

PBRT_CPU_GPU pstd::optional<ShapeSample> BilinearPatch::Sample(Point2f u) const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    // Sample bilinear patch parametric $(u,v)$ coordinates
    Float pdf = 1;
    Point2f uv;
    if (mesh->imageDistribution)
        uv = mesh->imageDistribution->Sample(u, &pdf);
    else if (!IsRectangle(mesh)) {
        // Sample patch $(u,v)$ with approximate uniform area sampling
        // Initialize _w_ array with differential area at bilinear patch corners
        pstd::array<Float, 4> w = {
            Length(Cross(p10 - p00, p01 - p00)), Length(Cross(p10 - p00, p11 - p10)),
            Length(Cross(p01 - p00, p11 - p01)), Length(Cross(p11 - p10, p11 - p01))};

        uv = SampleBilinear(u, w);
        pdf = BilinearPDF(uv, w);

    } else
        uv = u;

    // Compute bilinear patch geometric quantities at sampled $(u,v)$
    // Compute $\pt{}$, $\dpdu$, and $\dpdv$ for sampled $(u,v)$
    Point3f pu0 = Lerp(uv[1], p00, p01), pu1 = Lerp(uv[1], p10, p11);
    Point3f p = Lerp(uv[0], pu0, pu1);
    Vector3f dpdu = pu1 - pu0;
    Vector3f dpdv = Lerp(uv[0], p01, p11) - Lerp(uv[0], p00, p10);
    if (LengthSquared(dpdu) == 0 || LengthSquared(dpdv) == 0)
        return {};

    Point2f st = uv;
    if (mesh->uv) {
        // Compute texture coordinates for bilinear patch intersection point
        Point2f uv00 = mesh->uv[v[0]], uv10 = mesh->uv[v[1]];
        Point2f uv01 = mesh->uv[v[2]], uv11 = mesh->uv[v[3]];
        st = Lerp(uv[0], Lerp(uv[1], uv00, uv01), Lerp(uv[1], uv10, uv11));
    }
    // Compute surface normal for sampled bilinear patch $(u,v)$
    Normal3f n = Normal3f(Normalize(Cross(dpdu, dpdv)));
    // Flip normal at sampled $(u,v)$ if necessary
    if (mesh->n) {
        Normal3f n00 = mesh->n[v[0]], n10 = mesh->n[v[1]];
        Normal3f n01 = mesh->n[v[2]], n11 = mesh->n[v[3]];
        Normal3f ns = Lerp(uv[0], Lerp(uv[1], n00, n01), Lerp(uv[1], n10, n11));
        n = FaceForward(n, ns);
    } else if (mesh->reverseOrientation ^ mesh->transformSwapsHandedness)
        n = -n;

    // Compute _pError_ for sampled bilinear patch $(u,v)$
    Point3f pAbsSum = Abs(p00) + Abs(p01) + Abs(p10) + Abs(p11);
    Vector3f pError = gamma(6) * Vector3f(pAbsSum);

    // Return _ShapeSample_ for sampled bilinear patch point
    return ShapeSample{Interaction(Point3fi(p, pError), n, st),
                       pdf / Length(Cross(dpdu, dpdv))};
}

PBRT_CPU_GPU Float BilinearPatch::PDF(const Interaction &intr) const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    // Compute parametric $(u,v)$ of point on bilinear patch
    Point2f uv = intr.uv;
    if (mesh->uv) {
        Point2f uv00 = mesh->uv[v[0]], uv10 = mesh->uv[v[1]];
        Point2f uv01 = mesh->uv[v[2]], uv11 = mesh->uv[v[3]];
        uv = InvertBilinear(uv, {uv00, uv10, uv01, uv11});
    }

    // Compute PDF for sampling the $(u,v)$ coordinates given by _intr.uv_
    Float pdf;
    if (mesh->imageDistribution)
        pdf = mesh->imageDistribution->PDF(uv);
    else if (!IsRectangle(mesh)) {
        // Initialize _w_ array with differential area at bilinear patch corners
        pstd::array<Float, 4> w = {
            Length(Cross(p10 - p00, p01 - p00)), Length(Cross(p10 - p00, p11 - p10)),
            Length(Cross(p01 - p00, p11 - p01)), Length(Cross(p11 - p10, p11 - p01))};

        pdf = BilinearPDF(uv, w);
    } else
        pdf = 1;

    // Find $\dpdu$ and $\dpdv$ at bilinear patch $(u,v)$
    Point3f pu0 = Lerp(uv[1], p00, p01), pu1 = Lerp(uv[1], p10, p11);
    Vector3f dpdu = pu1 - pu0;
    Vector3f dpdv = Lerp(uv[0], p01, p11) - Lerp(uv[0], p00, p10);

    // Return final bilinear patch area sampling PDF
    return pdf / Length(Cross(dpdu, dpdv));
}

PBRT_CPU_GPU pstd::optional<ShapeSample> BilinearPatch::Sample(const ShapeSampleContext &ctx,
                                                  Point2f u) const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    // Sample bilinear patch with respect to solid angle from reference point
    Vector3f v00 = Normalize(p00 - ctx.p()), v10 = Normalize(p10 - ctx.p());
    Vector3f v01 = Normalize(p01 - ctx.p()), v11 = Normalize(p11 - ctx.p());
    if (!IsRectangle(mesh) || mesh->imageDistribution ||
        SphericalQuadArea(v00, v10, v11, v01) <= MinSphericalSampleArea) {
        // Sample shape by area and compute incident direction _wi_
        pstd::optional<ShapeSample> ss = Sample(u);
        DCHECK(ss.has_value());
        ss->intr.time = ctx.time;
        Vector3f wi = ss->intr.p() - ctx.p();
        if (LengthSquared(wi) == 0)
            return {};
        wi = Normalize(wi);

        // Convert area sampling PDF in _ss_ to solid angle measure
        ss->pdf /= AbsDot(ss->intr.n, -wi) / DistanceSquared(ctx.p(), ss->intr.p());
        if (IsInf(ss->pdf))
            return {};

        return ss;
    }
    // Sample direction to rectangular bilinear patch
    Float pdf = 1;
    // Warp uniform sample _u_ to account for incident $\cos\theta$ factor
    if (ctx.ns != Normal3f(0, 0, 0)) {
        // Compute $\cos\theta$ weights for rectangle seen from reference point
        pstd::array<Float, 4> w =
            pstd::array<Float, 4>{std::max<Float>(0.01, AbsDot(v00, ctx.ns)),
                                  std::max<Float>(0.01, AbsDot(v10, ctx.ns)),
                                  std::max<Float>(0.01, AbsDot(v01, ctx.ns)),
                                  std::max<Float>(0.01, AbsDot(v11, ctx.ns))};

        u = SampleBilinear(u, w);
        pdf *= BilinearPDF(u, w);
    }

    // Sample spherical rectangle at reference point
    Vector3f eu = p10 - p00, ev = p01 - p00;
    Float quadPDF;
    Point3f p = SampleSphericalRectangle(ctx.p(), p00, eu, ev, u, &quadPDF);
    pdf *= quadPDF;

    // Compute $(u,v)$ and surface normal for sampled point on rectangle
    Point2f uv(Dot(p - p00, eu) / DistanceSquared(p10, p00),
               Dot(p - p00, ev) / DistanceSquared(p01, p00));
    Normal3f n = Normal3f(Normalize(Cross(eu, ev)));
    // Flip normal at sampled $(u,v)$ if necessary
    if (mesh->n) {
        Normal3f n00 = mesh->n[v[0]], n10 = mesh->n[v[1]];
        Normal3f n01 = mesh->n[v[2]], n11 = mesh->n[v[3]];
        Normal3f ns = Lerp(uv[0], Lerp(uv[1], n00, n01), Lerp(uv[1], n10, n11));
        n = FaceForward(n, ns);
    } else if (mesh->reverseOrientation ^ mesh->transformSwapsHandedness)
        n = -n;

    // Compute $(s,t)$ texture coordinates for sampled $(u,v)$
    Point2f st = uv;
    if (mesh->uv) {
        // Compute texture coordinates for bilinear patch intersection point
        Point2f uv00 = mesh->uv[v[0]], uv10 = mesh->uv[v[1]];
        Point2f uv01 = mesh->uv[v[2]], uv11 = mesh->uv[v[3]];
        st = Lerp(uv[0], Lerp(uv[1], uv00, uv01), Lerp(uv[1], uv10, uv11));
    }

    return ShapeSample{Interaction(p, n, ctx.time, st), pdf};
}

PBRT_CPU_GPU Float BilinearPatch::PDF(const ShapeSampleContext &ctx, Vector3f wi) const {
    const BilinearPatchMesh *mesh = GetMesh();
    // Get bilinear patch vertices in _p00_, _p01_, _p10_, and _p11_
    const int *v = &mesh->vertexIndices[4 * blpIndex];
    Point3f p00 = mesh->p[v[0]], p10 = mesh->p[v[1]];
    Point3f p01 = mesh->p[v[2]], p11 = mesh->p[v[3]];

    // Compute solid angle PDF for sampling bilinear patch from _ctx_
    // Intersect sample ray with shape geometry
    Ray ray = ctx.SpawnRay(wi);
    pstd::optional<ShapeIntersection> isect = Intersect(ray);
    if (!isect)
        return 0;

    Vector3f v00 = Normalize(p00 - ctx.p()), v10 = Normalize(p10 - ctx.p());
    Vector3f v01 = Normalize(p01 - ctx.p()), v11 = Normalize(p11 - ctx.p());
    if (!IsRectangle(mesh) || mesh->imageDistribution ||
        SphericalQuadArea(v00, v10, v11, v01) <= MinSphericalSampleArea) {
        // Return solid angle PDF for area-sampled bilinear patch
        Float pdf = PDF(isect->intr) * (DistanceSquared(ctx.p(), isect->intr.p()) /
                                        AbsDot(isect->intr.n, -wi));
        return IsInf(pdf) ? 0 : pdf;

    } else {
        // Return PDF for sample in spherical rectangle
        Float pdf = 1 / SphericalQuadArea(v00, v10, v11, v01);
        if (ctx.ns != Normal3f(0, 0, 0)) {
            // Compute $\cos\theta$ weights for rectangle seen from reference point
            pstd::array<Float, 4> w =
                pstd::array<Float, 4>{std::max<Float>(0.01, AbsDot(v00, ctx.ns)),
                                      std::max<Float>(0.01, AbsDot(v10, ctx.ns)),
                                      std::max<Float>(0.01, AbsDot(v01, ctx.ns)),
                                      std::max<Float>(0.01, AbsDot(v11, ctx.ns))};

            Point2f u = InvertSphericalRectangleSample(ctx.p(), p00, p10 - p00, p01 - p00,
                                                       isect->intr.p());
            return BilinearPDF(u, w) * pdf;
        } else
            return pdf;
    }
}

std::string BilinearPatch::ToString() const {
    return StringPrintf("[ BilinearPatch meshIndex: %d blpIndex: %d area: %f ]",
                        meshIndex, blpIndex, area);
}

STAT_COUNTER("Geometry/Spheres", nSpheres);
STAT_COUNTER("Geometry/Cylinders", nCylinders);
STAT_COUNTER("Geometry/Disks", nDisks);
STAT_COUNTER("Geometry/Triangles added from displacement mapping", displacedTrisDelta);

pstd::vector<Shape> Shape::Create(
    const std::string &name, const Transform *renderFromObject,
    const Transform *objectFromRender, bool reverseOrientation,
    const ParameterDictionary &parameters,
    const std::map<std::string, FloatTexture> &floatTextures, const FileLoc *loc,
    Allocator alloc) {
    pstd::vector<Shape> shapes(alloc);
    if (name == "sphere") {
        shapes = {Sphere::Create(renderFromObject, objectFromRender, reverseOrientation,
                                 parameters, loc, alloc)};
        ++nSpheres;
    }
    // Create remaining single _Shape_ types
    else if (name == "cylinder") {
        shapes = {Cylinder::Create(renderFromObject, objectFromRender, reverseOrientation,
                                   parameters, loc, alloc)};
        ++nCylinders;
    } else if (name == "disk") {
        shapes = {Disk::Create(renderFromObject, objectFromRender, reverseOrientation,
                               parameters, loc, alloc)};
        ++nDisks;
    } else if (name == "bilinearmesh") {
        BilinearPatchMesh *mesh = BilinearPatch::CreateMesh(
            renderFromObject, reverseOrientation, parameters, loc, alloc);
        shapes = BilinearPatch::CreatePatches(mesh, alloc);
    }
    // Create multiple-_Shape_ types
    else if (name == "curve")
        shapes = Curve::Create(renderFromObject, objectFromRender, reverseOrientation,
                               parameters, loc, alloc);
    else if (name == "trianglemesh") {
        TriangleMesh *mesh = Triangle::CreateMesh(renderFromObject, reverseOrientation,
                                                  parameters, loc, alloc);
        shapes = Triangle::CreateTriangles(mesh, alloc);
    } else if (name == "plymesh") {
        std::string filename = ResolveFilename(parameters.GetOneString("filename", ""));
        TriQuadMesh plyMesh = TriQuadMesh::ReadPLY(filename);

        Float edgeLength = parameters.GetOneFloat("edgelength", 1.f);
        edgeLength *= Options->displacementEdgeScale;

        std::string displacementTexName = parameters.GetTexture("displacement");
        if (!displacementTexName.empty()) {
            auto iter = floatTextures.find(displacementTexName);
            if (iter == floatTextures.end())
                ErrorExit(loc, "%s: no such texture defined.", displacementTexName);
            FloatTexture displacement = iter->second;

            LOG_VERBOSE("Starting to displace mesh \"%s\" with \"%s\"", filename,
                        displacementTexName);

            int origTriCount = plyMesh.triIndices.size() / 3;
            auto displaceFn = [&](Point3f *p, const Normal3f *n, const Point2f *uv,
                                  int nVertices) {
                ParallelFor(0, nVertices, [=](int i) {
                    TextureEvalContext ctx;
                    ctx.p = p[i];
                    ctx.uv = uv[i];
                    Float d = UniversalTextureEvaluator()(displacement, ctx);
                    p[i] += Vector3f(d * n[i]);
                });
            };
#ifndef PBRT_CONSERVATIVE_FP
            auto safeLength = [](Vector3f d) -> Float {
                Float ax = std::abs(d.x), ay = std::abs(d.y), az = std::abs(d.z);
                Float m = std::max(ax, std::max(ay, az));
                if (m == 0 || !std::isfinite(m))
                    return m;
                constexpr Float lo = sizeof(Float) == sizeof(double) ? Float(1e-150) : Float(1e-18);
                constexpr Float hi = sizeof(Float) == sizeof(double) ? Float(1e150) : Float(1e18);
                if (m >= lo && m <= hi)
                    return std::sqrt(d.x * d.x + d.y * d.y + d.z * d.z);
                Float sx = d.x / m, sy = d.y / m, sz = d.z / m;
                return m * std::sqrt(sx * sx + sy * sy + sz * sz);
            };
            const SquareMatrix<4> &m = renderFromObject->GetMatrix();
            if (m[3][0] == 0 && m[3][1] == 0 && m[3][2] == 0 && m[3][3] == 1) {
                Vector3f c0(m[0][0], m[1][0], m[2][0]);
                Vector3f c1(m[0][1], m[1][1], m[2][1]);
                Vector3f c2(m[0][2], m[1][2], m[2][2]);
                Float s0 = LengthSquared(c0);
                Float s1 = LengthSquared(c1);
                Float s2 = LengthSquared(c2);
                constexpr Float relTol =
                    sizeof(Float) == sizeof(double) ? Float(1e-12) : Float(1e-5);
                Float tol = relTol * s0;
                if (s0 > 0 && std::isfinite(s0) && std::isfinite(s1) && std::isfinite(s2) &&
                    std::abs(s0 - s1) <= tol && std::abs(s0 - s2) <= tol &&
                    std::abs(Dot(c0, c1)) <= tol && std::abs(Dot(c0, c2)) <= tol &&
                    std::abs(Dot(c1, c2)) <= tol) {
                    plyMesh = plyMesh.Displace(
                        [safeLength](Point3f v0, Point3f v1) { return safeLength(v1 - v0); },
                        edgeLength / std::sqrt(s0), displaceFn, loc);
                } else {
                    plyMesh = plyMesh.Displace(
                        [c0, c1, c2, safeLength](Point3f v0, Point3f v1) {
                            Vector3f d = v1 - v0;
                            Vector3f td = c0 * d.x + c1 * d.y + c2 * d.z;
                            return safeLength(td);
                        },
                        edgeLength, displaceFn, loc);
                }
            } else
#endif
            {
                plyMesh = plyMesh.Displace(
                    [&](Point3f v0, Point3f v1) {
                        v0 = (*renderFromObject)(v0);
                        v1 = (*renderFromObject)(v1);
                        return Distance(v0, v1);
                    },
                    edgeLength, displaceFn, loc);
            }

            LOG_VERBOSE("Finished displacing mesh \"%s\" with \"%s\" -> %d tris",
                        filename, displacementTexName, plyMesh.triIndices.size() / 3);

            displacedTrisDelta += plyMesh.triIndices.size() / 3 - origTriCount;
        }

        if (!plyMesh.triIndices.empty()) {
            TriangleMesh *mesh;
            if (plyMesh.quadIndices.empty())
                mesh = alloc.new_object<TriangleMesh>(
                    *renderFromObject, reverseOrientation,
                    std::move(plyMesh.triIndices), std::move(plyMesh.p),
                    std::vector<Vector3f>(), std::move(plyMesh.n),
                    std::move(plyMesh.uv), std::move(plyMesh.triFaceIndices), alloc);
            else
                mesh = alloc.new_object<TriangleMesh>(
                    *renderFromObject, reverseOrientation,
                    std::move(plyMesh.triIndices), plyMesh.p,
                    std::vector<Vector3f>(), plyMesh.n, plyMesh.uv,
                    std::move(plyMesh.triFaceIndices), alloc);
            shapes = Triangle::CreateTriangles(mesh, alloc);
        }

        if (!plyMesh.quadIndices.empty()) {
            BilinearPatchMesh *mesh = alloc.new_object<BilinearPatchMesh>(
                *renderFromObject, reverseOrientation, std::move(plyMesh.quadIndices),
                std::move(plyMesh.p), std::move(plyMesh.n), std::move(plyMesh.uv),
                std::move(plyMesh.quadFaceIndices), nullptr /* image dist */, alloc);
            pstd::vector<Shape> quadMesh = BilinearPatch::CreatePatches(mesh, alloc);
            shapes.insert(shapes.end(), quadMesh.begin(), quadMesh.end());
        }
    } else if (name == "loopsubdiv") {
        int nLevels = parameters.GetOneInt("levels", 3);
        std::vector<int> vertexIndices = parameters.GetIntArray("indices");
        if (vertexIndices.empty())
            ErrorExit(loc, "Vertex indices \"indices\" not provided for "
                           "LoopSubdiv shape.");

        std::vector<Point3f> P = parameters.GetPoint3fArray("P");
        if (P.empty())
            ErrorExit(loc, "Vertex positions \"P\" not provided for LoopSubdiv shape.");

        // don't actually use this for now...
        std::string scheme = parameters.GetOneString("scheme", "loop");

        TriangleMesh *mesh = LoopSubdivide(renderFromObject, reverseOrientation, nLevels,
                                           vertexIndices, P, alloc);

        shapes = Triangle::CreateTriangles(mesh, alloc);
    } else
        ErrorExit(loc, "%s: shape type unknown.", name);

    if (shapes.empty())
        ErrorExit(loc, "%s: unable to create shape.", name);

    return shapes;
}

std::string Shape::ToString() const {
    if (!ptr())
        return "(nullptr)";

    auto tostr = [&](auto ptr) { return ptr->ToString(); };
    return DispatchCPU(tostr);
}

// Shape Method Definitions
std::string ShapeSample::ToString() const {
    return StringPrintf("[ ShapeSample intr: %s pdf: %f ]", intr, pdf);
}

std::string ShapeIntersection::ToString() const {
    return StringPrintf("[ ShapeIntersection intr: %s tHit: %f ]", intr, tHit);
}

}  // namespace pbrt
