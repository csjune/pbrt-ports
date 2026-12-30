// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/cpu/primitive.h and primitive.cpp
//
// pbrt's Primitive TaggedPointer is an abstract class that the primitives
// and the aggregates derive from.

namespace Pbrt;

// Primitive Definition
public abstract class Primitive
{
    internal static readonly StatMemoryCounter primitiveMemory = new("Memory/Primitives");

    // Primitive Interface
    public abstract Bounds3f Bounds();
    public abstract ShapeIntersection? Intersect(in Ray r, Float tMax = Infinity);
    public abstract bool IntersectP(in Ray r, Float tMax = Infinity);

    public virtual bool TryIntersect(in Ray r, Float tMax, out ShapeIntersection si)
    {
        ShapeIntersection? osi = Intersect(r, tMax);
        if (osi.HasValue) { si = osi.Value; return true; }
        si = default;
        return false;
    }
}

// GeometricPrimitive Definition
public sealed class GeometricPrimitive : Primitive
{
    // GeometricPrimitive Private Members
    private readonly Shape shape;
    private readonly Material? material;
    private readonly Light? areaLight;
    private readonly MediumInterface mediumInterface;
    private readonly FloatTexture? alpha;
    private readonly Sphere? interfaceSphere;
    private readonly bool isMediumTransition;

    internal Shape Shape => shape;
    internal Material? Material => material;
    internal Light? AreaLight => areaLight;
    internal MediumInterface MediumInterface => mediumInterface;
    internal FloatTexture? Alpha => alpha;

    // GeometricPrimitive Method Definitions
    public GeometricPrimitive(Shape shape, Material? material, Light? areaLight,
                              in MediumInterface mediumInterface, FloatTexture? alpha)
    {
        this.shape = shape;
        this.material = material;
        this.areaLight = areaLight;
        this.mediumInterface = mediumInterface;
        this.alpha = alpha;
        isMediumTransition = mediumInterface.IsMediumTransition();
        interfaceSphere = (material == null && alpha == null && areaLight == null && shape is Sphere s) ? s : null;
        // (sizeof(GeometricPrimitive) in pbrt)
        primitiveMemory.Add(48);
    }

    public override Bounds3f Bounds() => shape.Bounds();

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool TryIntersect(in Ray r, Float tMax, out ShapeIntersection si)
    {
        if (interfaceSphere != null)
        {
            if (!interfaceSphere.TryIntersectInterface(r, tMax, out si))
                return false;
            CHECK_LT((double)si.tHit, 1.001 * tMax);
            if (isMediumTransition)
                si.intr.mediumInterface = mediumInterface;
            else
                si.intr.medium = r.medium;
            return true;
        }

        if (!shape.TryIntersect(in r, tMax, out si))
            return false;
        CHECK_LT((double)si.tHit, 1.001 * tMax);
        // Test intersection against alpha texture, if present
        if (alpha != null)
        {
            Float a = alpha.Evaluate(si.intr);
            if (a < 1)
            {
                // Possibly ignore intersection based on stochastic alpha test
                Float u = (a <= 0) ? 1f : HashFloat(r.o, r.d, si.tHit);
                if (u > a)
                {
                    // Ignore this intersection and trace a new ray
                    Float tFirst = si.tHit;
                    Ray rNext = si.intr.SpawnRay(r.d);
                    if (TryIntersect(in rNext, tMax - tFirst, out si))
                    {
                        si.tHit += tFirst;
                        return true;
                    }
                    si = default;
                    return false;
                }
            }
        }

        // Initialize _SurfaceInteraction_ after _Shape_ intersection
        si.intr.SetIntersectionProperties(material, areaLight, mediumInterface, r.medium);
        return true;
    }

    public override ShapeIntersection? Intersect(in Ray r, Float tMax = Infinity) =>
        TryIntersect(in r, tMax, out ShapeIntersection si) ? si : null;

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool IntersectP(in Ray r, Float tMax = Infinity)
    {
        if (interfaceSphere != null)
            return interfaceSphere.IntersectP(r, tMax);
        if (alpha != null)
            return TryIntersect(in r, tMax, out _);
        else
            return shape.IntersectP(r, tMax);
    }
}

// SimplePrimitive Definition
public sealed class SimplePrimitive : Primitive
{
    // SimplePrimitive Private Members
    private readonly Shape shape;
    private readonly Material? material;

    internal Shape Shape => shape;
    internal Material? Material => material;

    // SimplePrimitive Method Definitions
    public SimplePrimitive(Shape shape, Material? material)
    {
        this.shape = shape;
        this.material = material;
        // (sizeof(SimplePrimitive) in pbrt)
        primitiveMemory.Add(16);
    }

    public override Bounds3f Bounds() => shape.Bounds();

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool IntersectP(in Ray r, Float tMax = Infinity) => shape.IntersectP(r, tMax);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool TryIntersect(in Ray r, Float tMax, out ShapeIntersection si)
    {
        if (!shape.TryIntersect(in r, tMax, out si))
            return false;

        si.intr.SetIntersectionProperties(material, null, null, r.medium);
        return true;
    }

    public override ShapeIntersection? Intersect(in Ray r, Float tMax = Infinity) =>
        TryIntersect(in r, tMax, out ShapeIntersection si) ? si : null;
}

// TransformedPrimitive Definition
public sealed class TransformedPrimitive : Primitive
{
    // TransformedPrimitive Private Members
    private readonly Primitive primitive;
    private readonly Transform renderFromPrimitive;

    internal Primitive InnerPrimitive => primitive;
    internal Transform RenderFromPrimitive => renderFromPrimitive;

    // TransformedPrimitive Public Methods
    public TransformedPrimitive(Primitive primitive, Transform renderFromPrimitive)
    {
        this.primitive = primitive;
        this.renderFromPrimitive = renderFromPrimitive;
        // (sizeof(TransformedPrimitive) in pbrt)
        primitiveMemory.Add(16);
    }

    public override Bounds3f Bounds() => renderFromPrimitive.Apply(primitive.Bounds());

    // TransformedPrimitive Method Definitions
    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool TryIntersect(in Ray r, Float tMax, out ShapeIntersection si)
    {
        // Transform ray to primitive-space and intersect with primitive
        Ray ray = renderFromPrimitive.ApplyInverseGeometryRay(in r, ref tMax, out Float dt);
        if (!primitive.TryIntersect(in ray, tMax, out si))
            return false;
        CHECK_LT((double)si.tHit, 1.001 * tMax);

        // Return transformed instance's intersection information
        si.tHit = Transform.RestoreRayParameter(si.tHit, dt);
        si.intr = renderFromPrimitive.Apply(si.intr);
        CHECK_GE(Dot(si.intr.n, si.intr.shading.n), 0f);
        return true;
    }

    public override ShapeIntersection? Intersect(in Ray r, Float tMax = Infinity) =>
        TryIntersect(in r, tMax, out ShapeIntersection si) ? si : null;

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool IntersectP(in Ray r, Float tMax = Infinity)
    {
        Ray ray = renderFromPrimitive.ApplyInverseGeometryRay(in r, ref tMax, out _);
        return primitive.IntersectP(ray, tMax);
    }
}

// AnimatedPrimitive Definition
public sealed class AnimatedPrimitive : Primitive
{
    // AnimatedPrimitive Private Members
    private readonly Primitive primitive;
    private readonly AnimatedTransform renderFromPrimitive;

    // AnimatedPrimitive Public Methods
    public AnimatedPrimitive(Primitive p, AnimatedTransform renderFromPrimitive)
    {
        primitive = p;
        this.renderFromPrimitive = renderFromPrimitive;
        // (sizeof(AnimatedPrimitive) in pbrt)
        primitiveMemory.Add(sizeof(Float) == sizeof(float) ? 704 : 1400);
        CHECK(renderFromPrimitive.IsAnimated());
    }

    public override Bounds3f Bounds() => renderFromPrimitive.MotionBounds(primitive.Bounds());

    // AnimatedPrimitive Method Definitions
    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool TryIntersect(in Ray r, Float tMax, out ShapeIntersection si)
    {
        // Compute _ray_ after transformation by _renderFromPrimitive_ without heap Transform allocation
        if (r.time <= renderFromPrimitive.startTime)
        {
            Ray ray = renderFromPrimitive.startTransform.ApplyInverseGeometryRay(r, ref tMax, out Float startOffset);
            if (!primitive.TryIntersect(in ray, tMax, out si))
                return false;
            si.tHit = Transform.RestoreRayParameter(si.tHit, startOffset);
            si.intr = renderFromPrimitive.startTransform.Apply(si.intr);
            CHECK_GE(Dot(si.intr.n, si.intr.shading.n), 0f);
            return true;
        }
        if (r.time >= renderFromPrimitive.endTime)
        {
            Ray ray = renderFromPrimitive.endTransform.ApplyInverseGeometryRay(r, ref tMax, out Float endOffset);
            if (!primitive.TryIntersect(in ray, tMax, out si))
                return false;
            si.tHit = Transform.RestoreRayParameter(si.tHit, endOffset);
            si.intr = renderFromPrimitive.endTransform.Apply(si.intr);
            CHECK_GE(Dot(si.intr.n, si.intr.shading.n), 0f);
            return true;
        }
        renderFromPrimitive.InterpolateMatrix(r.time, out SquareMatrix4 m, out SquareMatrix4 mInv);
        SquareMatrix4 mInvT = Transpose(in mInv);
        Ray interpRay = Transform.ApplyGeometryRayCols(in mInvT, in r, ref tMax, out Float dt);
        if (!primitive.TryIntersect(in interpRay, tMax, out si))
            return false;

        // Transform instance's intersection data to rendering space
        si.tHit = Transform.RestoreRayParameter(si.tHit, dt);
        si.intr = Transform.ApplySurfaceInteractionMatrices(in m, in mInv, in si.intr);
        CHECK_GE(Dot(si.intr.n, si.intr.shading.n), 0f);
        return true;
    }

    public override ShapeIntersection? Intersect(in Ray r, Float tMax = Infinity) =>
        TryIntersect(in r, tMax, out ShapeIntersection si) ? si : null;

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public override bool IntersectP(in Ray r, Float tMax = Infinity)
    {
        Ray ray;
        if (r.time <= renderFromPrimitive.startTime)
            ray = renderFromPrimitive.startTransform.ApplyInverseGeometryRay(r, ref tMax, out _);
        else if (r.time >= renderFromPrimitive.endTime)
            ray = renderFromPrimitive.endTransform.ApplyInverseGeometryRay(r, ref tMax, out _);
        else
        {
            renderFromPrimitive.InterpolateMatrix(r.time, out _, out SquareMatrix4 mInv);
            SquareMatrix4 mInvT = Transpose(in mInv);
            ray = Transform.ApplyGeometryRayCols(in mInvT, in r, ref tMax, out _);
        }
        return primitive.IntersectP(ray, tMax);
    }
}
