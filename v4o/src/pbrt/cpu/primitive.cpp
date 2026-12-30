// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/cpu/primitive.h>

#include <pbrt/cpu/aggregates.h>
#include <pbrt/interaction.h>
#include <pbrt/materials.h>
#include <pbrt/shapes.h>
#include <pbrt/textures.h>
#include <pbrt/util/check.h>
#include <pbrt/util/log.h>
#include <pbrt/util/taggedptr.h>
#include <pbrt/util/vecmath.h>

#include <unordered_set>

namespace pbrt {

Bounds3f Primitive::Bounds() const {
    auto bounds = [&](auto ptr) { return ptr->Bounds(); };
    return DispatchCPU(bounds);
}

pstd::optional<ShapeIntersection> Primitive::Intersect(const Ray &r, Float tMax) const {
    auto isect = [&](auto ptr) { return ptr->Intersect(r, tMax); };
    return DispatchCPU(isect);
}

bool Primitive::IntersectP(const Ray &r, Float tMax) const {
    auto isectp = [&](auto ptr) { return ptr->IntersectP(r, tMax); };
    return DispatchCPU(isectp);
}

static bool HasNullMaterialImpl(Primitive p, std::unordered_set<const void *> &visited) {
    if (!p)
        return false;
    if (const SimplePrimitive *sp = p.CastOrNullptr<SimplePrimitive>())
        return !sp->GetMaterial();
    if (const GeometricPrimitive *gp = p.CastOrNullptr<GeometricPrimitive>())
        return !gp->GetMaterial();
    if (const TransformedPrimitive *tp = p.CastOrNullptr<TransformedPrimitive>())
        return HasNullMaterialImpl(tp->GetPrimitive(), visited);
    if (const AnimatedPrimitive *ap = p.CastOrNullptr<AnimatedPrimitive>())
        return HasNullMaterialImpl(ap->GetPrimitive(), visited);
    if (const BVHAggregate *bvh = p.CastOrNullptr<BVHAggregate>()) {
        if (!visited.insert(bvh).second)
            return false;
        if (bvh->HasCachedNullMaterial())
            return bvh->CachedNullMaterial();
        for (const Primitive &child : bvh->Primitives())
            if (HasNullMaterialImpl(child, visited))
                return true;
        return false;
    }
    if (const KdTreeAggregate *kd = p.CastOrNullptr<KdTreeAggregate>()) {
        if (!visited.insert(kd).second)
            return false;
        for (const Primitive &child : kd->Primitives())
            if (HasNullMaterialImpl(child, visited))
                return true;
        return false;
    }
    return true;
}

bool Primitive::HasNullMaterial() const {
    std::unordered_set<const void *> visited;
    return HasNullMaterialImpl(*this, visited);
}

// GeometricPrimitive Method Definitions
GeometricPrimitive::GeometricPrimitive(Shape shape, Material material, Light areaLight,
                                       const MediumInterface &mediumInterface,
                                       FloatTexture alpha)
    : shape(shape),
      material(material),
      areaLight(areaLight),
      mediumInterface(mediumInterface),
      alpha(alpha) {
    primitiveMemory += sizeof(*this);
}

Bounds3f GeometricPrimitive::Bounds() const {
    return shape.Bounds();
}

pstd::optional<ShapeIntersection> GeometricPrimitive::Intersect(const Ray &r,
                                                                Float tMax) const {
#ifndef PBRT_CONSERVATIVE_FP
    if (!material && !areaLight && !alpha) {
        if (const Sphere *sphere = shape.CastOrNullptr<Sphere>()) {
            pstd::optional<ShapeIntersection> si = sphere->IntersectBoundary(r, tMax);
            if (!si)
                return {};
            CHECK_LT(si->tHit, 1.001 * tMax);
            si->intr.SetIntersectionProperties(material, areaLight, &mediumInterface,
                                               r.medium);
            return si;
        }
    }
#endif
    pstd::optional<ShapeIntersection> si = shape.Intersect(r, tMax);
    if (!si)
        return {};
    CHECK_LT(si->tHit, 1.001 * tMax);
    // Test intersection against alpha texture, if present
    if (alpha) {
        if (Float a = alpha.Evaluate(si->intr); a < 1) {
            // Possibly ignore intersection based on stochastic alpha test
            Float u = (a <= 0) ? 1.f : HashFloat(r.o, r.d, si->tHit);
            if (u > a) {
                // Ignore this intersection and trace a new ray
                Ray rNext = si->intr.SpawnRay(r.d);
                pstd::optional<ShapeIntersection> siNext =
                    Intersect(rNext, tMax - si->tHit);
                if (siNext)
                    siNext->tHit += si->tHit;
                return siNext;
            }
        }
    }

    // Initialize _SurfaceInteraction_ after _Shape_ intersection
    si->intr.SetIntersectionProperties(material, areaLight, &mediumInterface, r.medium);

    return si;
}

bool GeometricPrimitive::IntersectP(const Ray &r, Float tMax) const {
    if (alpha)
        return Intersect(r, tMax).has_value();
    else
        return shape.IntersectP(r, tMax);
}

// SimplePrimitive Method Definitions
SimplePrimitive::SimplePrimitive(Shape shape, Material material)
    : shape(shape), material(material) {
    primitiveMemory += sizeof(*this);
}

Bounds3f SimplePrimitive::Bounds() const {
    return shape.Bounds();
}

bool SimplePrimitive::IntersectP(const Ray &r, Float tMax) const {
    return shape.IntersectP(r, tMax);
}

pstd::optional<ShapeIntersection> SimplePrimitive::Intersect(const Ray &r,
                                                             Float tMax) const {
    pstd::optional<ShapeIntersection> si = shape.Intersect(r, tMax);
    if (!si)
        return {};

    si->intr.SetIntersectionProperties(material, nullptr, nullptr, r.medium);

    return si;
}

// TransformedPrimitive Method Definitions
pstd::optional<ShapeIntersection> TransformedPrimitive::Intersect(const Ray &r,
                                                                  Float tMax) const {
    // Transform ray to primitive-space and intersect with primitive
    Float dt;
    Ray ray =
        TransformGeometryRay(renderFromPrimitive->GetInverseMatrix(), r, &tMax, &dt);
    pstd::optional<ShapeIntersection> si = primitive.Intersect(ray, tMax);
    if (!si)
        return {};
    CHECK_LT(si->tHit, 1.001 * tMax);

    // Return transformed instance's intersection information
    si->tHit = RestoreRayParameter(si->tHit, dt);
    si->intr = (*renderFromPrimitive)(si->intr);
    CHECK_GE(Dot(si->intr.n, si->intr.shading.n), 0);
    return si;
}

bool TransformedPrimitive::IntersectP(const Ray &r, Float tMax) const {
    Ray ray = TransformGeometryRay(renderFromPrimitive->GetInverseMatrix(), r, &tMax);
    return primitive.IntersectP(ray, tMax);
}

// AnimatedPrimitive Method Definitions
AnimatedPrimitive::AnimatedPrimitive(Primitive p,
                                     const AnimatedTransform &renderFromPrimitive)
    : primitive(p), renderFromPrimitive(renderFromPrimitive) {
    primitiveMemory += sizeof(*this);
    CHECK(renderFromPrimitive.IsAnimated());
}

pstd::optional<ShapeIntersection> AnimatedPrimitive::Intersect(const Ray &r,
                                                               Float tMax) const {
    // Compute _ray_ after transformation by _renderFromPrimitive_
    Transform interpRenderFromPrimitive = renderFromPrimitive.Interpolate(r.time);
    Float dt;
    Ray ray =
        TransformGeometryRay(interpRenderFromPrimitive.GetInverseMatrix(), r, &tMax, &dt);
    pstd::optional<ShapeIntersection> si = primitive.Intersect(ray, tMax);
    if (!si)
        return {};

    // Transform instance's intersection data to rendering space
    si->tHit = RestoreRayParameter(si->tHit, dt);
    si->intr = interpRenderFromPrimitive(si->intr);
    CHECK_GE(Dot(si->intr.n, si->intr.shading.n), 0);
    return si;
}

bool AnimatedPrimitive::IntersectP(const Ray &r, Float tMax) const {
    Transform interpRenderFromPrimitive = renderFromPrimitive.Interpolate(r.time);
    Ray ray = TransformGeometryRay(interpRenderFromPrimitive.GetInverseMatrix(), r, &tMax);
    return primitive.IntersectP(ray, tMax);
}

}  // namespace pbrt
