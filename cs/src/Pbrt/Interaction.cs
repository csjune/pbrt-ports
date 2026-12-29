// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/interaction.h and interaction.cpp
//
// The interactions are structs, as in pbrt, so they can't inherit from
// Interaction: MediumInteraction and SurfaceInteraction repeat its members
// and convert implicitly to it (as pbrt slices them), like RayDifferential
// and Ray. pbrt's AsSurface()/AsMedium() casts aren't possible; the code
// that uses them keeps the derived type. The const MediumInterface pointer
// is a nullable MediumInterface.

namespace Pbrt;

// Interaction Definition
public struct Interaction
{
    // Interaction Public Members
    public Point3fi pi;
    public Float time = 0;
    public Vector3f wo;
    public Normal3f n;
    public Point2f uv;
    public MediumInterface? mediumInterface = null;
    public Medium? medium = null;

    // Interaction Public Methods
    public Interaction() { }

    public Interaction(Point3fi pi, Normal3f n, Point2f uv, Vector3f wo, Float time)
    {
        this.pi = pi;
        this.n = n;
        this.uv = uv;
        this.wo = SurfaceInteraction.NormalizeSurfaceVector(wo);
        this.time = time;
    }

    // used by medium ctor
    public Interaction(Point3f p, Vector3f wo, Float time, Medium? medium)
    {
        pi = p;
        this.time = time;
        this.wo = wo;
        this.medium = medium;
    }

    public Interaction(Point3f p, Normal3f n, Float time, Medium? medium)
    {
        pi = p;
        this.n = n;
        this.time = time;
        this.medium = medium;
    }

    public Interaction(Point3f p, Point2f uv)
    {
        pi = p;
        this.uv = uv;
    }

    public Interaction(Point3fi pi, Normal3f n, Float time = 0, Point2f uv = default)
    {
        this.pi = pi;
        this.n = n;
        this.uv = uv;
        this.time = time;
    }

    public Interaction(Point3fi pi, Normal3f n, Point2f uv)
    {
        this.pi = pi;
        this.n = n;
        this.uv = uv;
    }

    public Interaction(Point3f p, Float time, Medium? medium)
    {
        pi = p;
        this.time = time;
        this.medium = medium;
    }

    public Interaction(Point3f p, MediumInterface? mediumInterface)
    {
        pi = p;
        this.mediumInterface = mediumInterface;
    }

    public Interaction(Point3f p, Float time, MediumInterface? mediumInterface)
    {
        pi = p;
        this.time = time;
        this.mediumInterface = mediumInterface;
    }

    public readonly Point3f p() => new(pi);

    public readonly bool IsSurfaceInteraction() => n != new Normal3f(0, 0, 0);
    public readonly bool IsMediumInteraction() => !IsSurfaceInteraction();

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Point3f OffsetRayOrigin(Vector3f w) => Util.OffsetRayOrigin(in pi, n, w);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Point3f OffsetRayOrigin(Point3f pt) => Util.OffsetRayOrigin(in pi, n, pt - p());

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly RayDifferential SpawnRay(Vector3f d) => new(OffsetRayOrigin(d), d, time, GetMedium(d));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Ray SpawnRayTo(Point3f p2)
    {
        Ray r = Util.SpawnRayTo(in pi, n, time, p2);
        r.medium = GetMedium(r.d);
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Ray SpawnRayTo(in Interaction it)
    {
        Ray r = Util.SpawnRayTo(in pi, n, time, in it.pi, it.n);
        r.medium = GetMedium(r.d);
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Medium? GetMedium(Vector3f w)
    {
        if (mediumInterface.HasValue)
            return Dot(w, n) > 0 ? mediumInterface.Value.outside : mediumInterface.Value.inside;
        return medium;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Medium? GetMedium()
    {
        if (mediumInterface.HasValue)
            DCHECK(mediumInterface.Value.inside == mediumInterface.Value.outside);
        return mediumInterface.HasValue ? mediumInterface.Value.inside : medium;
    }

    public override readonly string ToString() =>
        $"[ Interaction pi: {pi} n: {n} uv: {uv} wo: {wo} time: {FloatToString(time)} " +
        $"medium: {medium?.ToString() ?? "(nullptr)"} mediumInterface: {mediumInterface?.ToString() ?? "(nullptr)"} ]";
}

// MediumInteraction Definition
public struct MediumInteraction
{
    // (Interaction's members)
    public Point3fi pi;
    public Float time = 0;
    public Vector3f wo;
    public Normal3f n;
    public Point2f uv;
    public MediumInterface? mediumInterface = null;
    public Medium? medium = null;

    // MediumInteraction Public Members
    public PhaseFunction? phase = null;

    // MediumInteraction Public Methods
    public MediumInteraction() { }

    public MediumInteraction(Point3f p, Vector3f wo, Float time, Medium? medium, PhaseFunction? phase)
    {
        pi = p;
        this.time = time;
        this.wo = wo;
        this.medium = medium;
        this.phase = phase;
    }

    public static implicit operator Interaction(in MediumInteraction mi) => new()
    {
        pi = mi.pi, time = mi.time, wo = mi.wo, n = mi.n, uv = mi.uv, mediumInterface = mi.mediumInterface,
        medium = mi.medium
    };

    public readonly Point3f p() => new(pi);

    public override readonly string ToString() =>
        $"[ MediumInteraction pi: {pi} n: {n} uv: {uv} wo: {wo} time: {FloatToString(time)} " +
        $"medium: {medium?.ToString() ?? "(nullptr)"} mediumInterface: {mediumInterface?.ToString() ?? "(nullptr)"} " +
        $"phase: {phase?.ToString() ?? "(nullptr)"} ]";
}

// SurfaceInteraction Definition
public struct SurfaceInteraction
{
    // (Interaction's members)
    public Point3fi pi;
    public Float time = 0;
    public Vector3f wo;
    public Normal3f n;
    public Point2f uv;
    public MediumInterface? mediumInterface = null;
    public Medium? medium = null;

    // SurfaceInteraction Public Members
    public Vector3f dpdu, dpdv;
    public Normal3f dndu, dndv;

    public struct ShadingGeometry
    {
        public Normal3f n;
        public Vector3f dpdu, dpdv;
        public Normal3f dndu, dndv;
    }

    public ShadingGeometry shading;
    public int faceIndex = 0;
    public Material? material = null;
    public Light? areaLight = null;
    public Vector3f dpdx, dpdy;
    public Float dudx = 0, dvdx = 0, dudy = 0, dvdy = 0;

    // Match the CPU reference's separate rounding before and after the
    // surface transform. A one-ulp difference can reseed layered materials.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Normal3f NormalizeSurfaceNormal(Normal3f n) => new(NormalizeSurfaceVector(new Vector3f(n)));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector3f NormalizeSurfaceVector(Vector3f v)
    {
        Float len2 = LengthSquared(v);
        if (len2 < FloatMin || IsInf(len2))
        {
            Float scale = MaxComponentValue(Abs(v));
            if (scale == 0)
                return v;
            v /= scale;
            len2 = LengthSquared(v);
        }
        return v / FMath.Sqrt(len2);
    }

    // SurfaceInteraction Public Methods
    public SurfaceInteraction() { }

    public SurfaceInteraction(Point3fi pi, Point2f uv, Vector3f wo, Vector3f dpdu, Vector3f dpdv, Normal3f dndu,
                              Normal3f dndv, Float time, bool flipNormal)
    {
        this.pi = pi;
        n = NormalizeSurfaceNormal(new Normal3f(CrossForDirection(dpdu, dpdv)));
        this.uv = uv;
        this.wo = NormalizeSurfaceVector(wo);
        this.time = time;
        this.dpdu = dpdu;
        this.dpdv = dpdv;
        this.dndu = dndu;
        this.dndv = dndv;
        // Initialize shading geometry from true geometry
        shading.n = n;
        shading.dpdu = dpdu;
        shading.dpdv = dpdv;
        shading.dndu = dndu;
        shading.dndv = dndv;

        // Adjust normal based on orientation and handedness
        if (flipNormal)
        {
            n *= -1;
            shading.n *= -1;
        }
    }

    public SurfaceInteraction(Point3fi pi, Point2f uv, Vector3f wo, Vector3f dpdu, Vector3f dpdv, Normal3f dndu,
                              Normal3f dndv, Float time, bool flipNormal, int faceIndex)
        : this(pi, uv, wo, dpdu, dpdv, dndu, dndv, time, flipNormal)
    {
        this.faceIndex = faceIndex;
    }

    public static implicit operator Interaction(in SurfaceInteraction si) => new()
    {
        pi = si.pi, time = si.time, wo = si.wo, n = si.n, uv = si.uv, mediumInterface = si.mediumInterface,
        medium = si.medium
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Point3f p() => new(pi);
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool IsSurfaceInteraction() => n != new Normal3f(0, 0, 0);
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Point3f OffsetRayOrigin(Vector3f w) => Util.OffsetRayOrigin(in pi, n, w);
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Point3f OffsetRayOrigin(Point3f pt) => Util.OffsetRayOrigin(in pi, n, pt - p());
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly RayDifferential SpawnRay(Vector3f d) =>
        new(Util.OffsetRayOrigin(in pi, n, d), d, time, GetMedium(d));
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Ray SpawnRayTo(Point3f p2)
    {
        Ray r = Util.SpawnRayTo(in pi, n, time, p2);
        r.medium = GetMedium(r.d);
        return r;
    }
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Ray SpawnRayTo(in Interaction it)
    {
        Ray r = Util.SpawnRayTo(in pi, n, time, in it.pi, it.n);
        r.medium = GetMedium(r.d);
        return r;
    }
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Medium? GetMedium(Vector3f w)
    {
        if (mediumInterface.HasValue)
            return Dot(w, n) > 0 ? mediumInterface.Value.outside : mediumInterface.Value.inside;
        return medium;
    }
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Medium? GetMedium()
    {
        if (mediumInterface.HasValue)
            DCHECK(mediumInterface.Value.inside == mediumInterface.Value.outside);
        return mediumInterface.HasValue ? mediumInterface.Value.inside : medium;
    }

    public void SetShadingGeometry(Normal3f ns, Vector3f dpdus, Vector3f dpdvs, Normal3f dndus, Normal3f dndvs,
                                   bool orientationIsAuthoritative)
    {
        // Compute _shading.n_ for _SurfaceInteraction_
        shading.n = ns;
        DCHECK(shading.n != new Normal3f(0, 0, 0));
        if (orientationIsAuthoritative)
            n = FaceForward(n, shading.n);
        else
            shading.n = FaceForward(shading.n, n);

        // Initialize _shading_ partial derivative values
        shading.dpdu = dpdus;
        shading.dpdv = dpdvs;
        shading.dndu = dndus;
        shading.dndv = dndvs;
        while (LengthSquared(shading.dpdu) > 1e16f || LengthSquared(shading.dpdv) > 1e16f)
        {
            shading.dpdu /= 1e8f;
            shading.dpdv /= 1e8f;
        }
    }

    public void ComputeDifferentials(in RayDifferential ray, Camera camera, int samplesPerPixel)
    {
        if (GetOptions().disableTextureFiltering)
        {
            dudx = dudy = dvdx = dvdy = 0;
            dpdx = dpdy = new Vector3f(0, 0, 0);
            return;
        }
        if (ray.hasDifferentials && Dot(n, ray.rxDirection) != 0 && Dot(n, ray.ryDirection) != 0)
        {
            // Estimate screen-space change in $\pt{}$ using ray differentials
            // Compute auxiliary intersection points with plane, _px_ and _py_
            Float d = -Dot(n, new Vector3f(p()));
            Float tx = (-Dot(n, new Vector3f(ray.rxOrigin)) - d) / Dot(n, ray.rxDirection);
            DCHECK(!IsInf(tx) && !IsNaN(tx));
            Point3f px = ray.rxOrigin + tx * ray.rxDirection;
            Float ty = (-Dot(n, new Vector3f(ray.ryOrigin)) - d) / Dot(n, ray.ryDirection);
            DCHECK(!IsInf(ty) && !IsNaN(ty));
            Point3f py = ray.ryOrigin + ty * ray.ryDirection;
            dpdx = px - p();
            dpdy = py - p();
        }
        else
        {
            // Approximate screen-space change in $\pt{}$ based on camera projection
            camera.Approximate_dp_dxy(p(), n, time, samplesPerPixel, out dpdx, out dpdy);
        }

        ComputeUVDifferentials();
    }

    private void ComputeUVDifferentials()
    {
        // Estimate screen-space change in $(u,v)$
        // Compute $\transpose{\XFORM{A}} \XFORM{A}$ and its determinant
        Float ata00 = Dot(dpdu, dpdu), ata01 = Dot(dpdu, dpdv);
        Float ata11 = Dot(dpdv, dpdv);
        Float invDet = 1 / DifferenceOfProducts(ata00, ata11, ata01, ata01);
        invDet = IsFinite(invDet) ? invDet : 0f;

        // Compute $\transpose{\XFORM{A}} \VEC{b}$ for $x$ and $y$
        Float atb0x = Dot(dpdu, dpdx), atb1x = Dot(dpdv, dpdx);
        Float atb0y = Dot(dpdu, dpdy), atb1y = Dot(dpdv, dpdy);

        // Compute $u$ and $v$ derivatives with respect to $x$ and $y$
        dudx = DifferenceOfProducts(ata11, atb0x, ata01, atb1x) * invDet;
        dvdx = DifferenceOfProducts(ata00, atb1x, ata01, atb0x) * invDet;
        dudy = DifferenceOfProducts(ata11, atb0y, ata01, atb1y) * invDet;
        dvdy = DifferenceOfProducts(ata00, atb1y, ata01, atb0y) * invDet;

        // Clamp derivatives of $u$ and $v$ to reasonable values
        dudx = IsFinite(dudx) ? Clamp(dudx, -1e8f, 1e8f) : 0f;
        dvdx = IsFinite(dvdx) ? Clamp(dvdx, -1e8f, 1e8f) : 0f;
        dudy = IsFinite(dudy) ? Clamp(dudy, -1e8f, 1e8f) : 0f;
        dvdy = IsFinite(dvdy) ? Clamp(dvdy, -1e8f, 1e8f) : 0f;
    }

    public void SetIntersectionProperties(Material? mtl, Light? area, in MediumInterface? primMediumInterface,
                                          Medium? rayMedium)
    {
        material = mtl;
        areaLight = area;
        CHECK_GE(Dot(n, shading.n), 0f);
        // Set medium properties at surface intersection
        if (primMediumInterface is { } mi && mi.IsMediumTransition())
            mediumInterface = mi;
        else
            medium = rayMedium;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly void SkipIntersection(ref RayDifferential ray, Float t)
    {
        ray.o = Util.OffsetRayOrigin(in pi, n, ray.d);
        ray.time = time;
        ray.medium = GetMedium(ray.d);
        if (ray.hasDifferentials)
        {
            ray.rxOrigin = ray.rxOrigin + t * ray.rxDirection;
            ray.ryOrigin = ray.ryOrigin + t * ray.ryDirection;
        }
    }

    public readonly RayDifferential SpawnRay(in RayDifferential rayi, in BSDF bsdf, Vector3f wi, BxDFFlags flags,
                                             Float eta)
    {
        RayDifferential rd = SpawnRay(wi);
        if (rayi.hasDifferentials &&
            (flags == BxDFFlags.SpecularReflection || flags == BxDFFlags.SpecularTransmission))
        {
            // Compute ray differentials for specular reflection or transmission
            // Compute common factors for specular ray differentials
            Normal3f n = shading.n;
            Normal3f dndx = shading.dndu * dudx + shading.dndv * dvdx;
            Normal3f dndy = shading.dndu * dudy + shading.dndv * dvdy;
            Vector3f dwodx = -rayi.rxDirection - wo, dwody = -rayi.ryDirection - wo;

            if (flags == BxDFFlags.SpecularReflection)
            {
                // Initialize origins of specular differential rays
                rd.hasDifferentials = true;
                rd.rxOrigin = p() + dpdx;
                rd.ryOrigin = p() + dpdy;

                // Compute differential reflected directions
                Float dwoDotn_dx = Dot(dwodx, n) + Dot(wo, dndx);
                Float dwoDotn_dy = Dot(dwody, n) + Dot(wo, dndy);
                rd.rxDirection = wi - dwodx + 2 * new Vector3f(Dot(wo, n) * dndx + dwoDotn_dx * n);
                rd.ryDirection = wi - dwody + 2 * new Vector3f(Dot(wo, n) * dndy + dwoDotn_dy * n);
            }
            else
            {
                // Initialize origins of specular differential rays
                rd.hasDifferentials = true;
                rd.rxOrigin = p() + dpdx;
                rd.ryOrigin = p() + dpdy;

                // Compute differential transmitted directions
                // Find oriented surface normal for transmission
                if (Dot(wo, n) < 0)
                {
                    n = -n;
                    dndx = -dndx;
                    dndy = -dndy;
                }

                // Compute partial derivatives of $\mu$
                Float dwoDotn_dx = Dot(dwodx, n) + Dot(wo, dndx);
                Float dwoDotn_dy = Dot(dwody, n) + Dot(wo, dndy);
                Float mu = Dot(wo, n) / eta - AbsDot(wi, n);
                Float dmudx = dwoDotn_dx * (1 / eta + 1 / Sqr(eta) * Dot(wo, n) / Dot(wi, n));
                Float dmudy = dwoDotn_dy * (1 / eta + 1 / Sqr(eta) * Dot(wo, n) / Dot(wi, n));

                rd.rxDirection = wi - eta * dwodx + new Vector3f(mu * dndx + dmudx * n);
                rd.ryDirection = wi - eta * dwody + new Vector3f(mu * dndy + dmudy * n);
            }

            // Squash potentially troublesome differentials
            if (LengthSquared(rd.rxDirection) > 1e16f || LengthSquared(rd.ryDirection) > 1e16f ||
                LengthSquared(new Vector3f(rd.rxOrigin)) > 1e16f || LengthSquared(new Vector3f(rd.ryOrigin)) > 1e16f)
                rd.hasDifferentials = false;
        }

        return rd;
    }

    public readonly SampledSpectrum Le(Vector3f w, in SampledWavelengths lambda) =>
        areaLight != null ? areaLight.L(p(), n, uv, w, lambda) : new SampledSpectrum(0f);

    public BSDF GetBSDF(in RayDifferential ray, ref SampledWavelengths lambda, Camera? camera, Sampler sampler) =>
        GetBSDF(in ray, ref lambda, camera, sampler, forceDifferentials: true, out _);

    internal BSDF GetBSDF(in RayDifferential ray, ref SampledWavelengths lambda, Camera? camera, Sampler sampler,
                          bool forceDifferentials) =>
        GetBSDF(in ray, ref lambda, camera, sampler, forceDifferentials, out _);

    internal BSDF GetBSDF(in RayDifferential ray, ref SampledWavelengths lambda, Camera? camera, Sampler sampler,
                          bool forceDifferentials, out bool diffsComputed)
    {
        diffsComputed = false;
        if (material == null)
            return new BSDF();

        // Resolve _MixMaterial_ if necessary
        while (material is MixMaterial mix)
        {
            if (mix.HasConstAmount)
                material = mix.ChooseMaterialConst(p(), wo);
            else
            {
                if (!diffsComputed)
                {
                    ComputeDifferentials(ray, camera!, sampler.SamplesPerPixel());
                    diffsComputed = true;
                }
                material = mix.ChooseMaterial(new UniversalTextureEvaluator(), this);
            }
        }

        // Return unset _BSDF_ if surface has a null material
        if (material == null)
            return new BSDF();

        if (!diffsComputed && (forceDifferentials || material.NeedsDifferentials))
        {
            ComputeDifferentials(ray, camera!, sampler.SamplesPerPixel());
            diffsComputed = true;
        }

        // Evaluate normal or bump map, if present
        FloatTexture? displacement = material.GetDisplacement();
        Image? normalMap = material.GetNormalMap();
        if (displacement != null || normalMap != null)
        {
            // Get shading $\dpdu$ and $\dpdv$ using normal or bump map
            Vector3f dpdu, dpdv;
            if (normalMap != null)
                NormalMap(normalMap, this, out dpdu, out dpdv);
            else
                BumpMap(new UniversalTextureEvaluator(), displacement!, this, out dpdu, out dpdv);

            Normal3f ns = new(Normalize(Cross(dpdu, dpdv)));
            SetShadingGeometry(ns, dpdu, dpdv, shading.dndu, shading.dndv, false);
        }

        // Return zero-allocation stack BSDF for surface interaction
        MaterialEvalContext ctx;
        if (material.NeedsTextureEvalContext)
            ctx = new MaterialEvalContext(in this);
        else
        {
            ctx = default;
            ctx.tex.uv = uv;
            ctx.wo = wo;
            ctx.ns = shading.n;
            ctx.dpdus = shading.dpdu;
        }

        BSDF bsdf = material.TryGetInlineBxDF(new UniversalTextureEvaluator(), in ctx, ref lambda, out InlineBxDF inlineBxdf)
            ? new BSDF(shading.n, shading.dpdu, in inlineBxdf)
            : new BSDF();

        if (!!bsdf && GetOptions().forceDiffuse)
        {
            // Override _bsdf_ with diffuse equivalent
            // Sequence Get1D before Get2D explicitly (left-to-right).
            Float uc = sampler.Get1D();
            Point2f u2 = sampler.Get2D();
            SampledSpectrum r = bsdf.rho(wo, [uc], [u2]);
            InlineBxDF diff = InlineBxDF.CreateDiffuse(in r);
            bsdf = new BSDF(shading.n, shading.dpdu, in diff);
        }
        return bsdf;
    }

    internal bool TryGetInlineBSSRDF(in RayDifferential ray, ref SampledWavelengths lambda, Camera? camera,
                                     out TabulatedBSSRDFCore bssrdf)
    {
        while (material is MixMaterial mix)
        {
            if (mix.HasConstAmount)
                material = mix.ChooseMaterialConst(p(), wo);
            else
                material = mix.ChooseMaterial(new UniversalTextureEvaluator(), this);
        }

        if (material == null)
        {
            bssrdf = default;
            return false;
        }

        MaterialEvalContext ctx;
        if (material is SubsurfaceMaterial ssm && ssm.HasConstBssrdfTextures)
        {
            ctx = default;
            ctx.tex.p = p();
            ctx.wo = wo;
            ctx.ns = shading.n;
            ctx.dpdus = shading.dpdu;
        }
        else
            ctx = new MaterialEvalContext(in this);

        return material.TryGetInlineBSSRDF(new UniversalTextureEvaluator(), in ctx, ref lambda, out bssrdf);
    }

    public BSSRDF? GetBSSRDF(in RayDifferential ray, ref SampledWavelengths lambda, Camera? camera)
    {
        // Resolve _MixMaterial_ if necessary
        while (material is MixMaterial mix)
            material = mix.ChooseMaterial(new UniversalTextureEvaluator(), this);

        return material!.GetBSSRDF(new UniversalTextureEvaluator(), this, ref lambda);
    }

    public override readonly string ToString() =>
        $"[ SurfaceInteraction pi: {pi} n: {n} uv: {uv} wo: {wo} time: {FloatToString(time)} " +
        $"medium: {medium?.ToString() ?? "(nullptr)"} mediumInterface: {mediumInterface?.ToString() ?? "(nullptr)"} " +
        $"dpdu: {dpdu} dpdv: {dpdv} dndu: {dndu} dndv: {dndv} shading.n: {shading.n} shading.dpdu: {shading.dpdu} " +
        $"shading.dpdv: {shading.dpdv} shading.dndu: {shading.dndu} shading.dndv: {shading.dndv} " +
        $"material: {material?.ToString() ?? "(nullptr)"} areaLight: {areaLight?.ToString() ?? "(nullptr)"} dpdx: {dpdx} dpdy: {dpdy} dudx: {FloatToString(dudx)} " +
        $"dvdx: {FloatToString(dvdx)} dudy: {FloatToString(dudy)} dvdy: {FloatToString(dvdy)} faceIndex: {faceIndex} ]";
}

public sealed partial class Transform
{
    public Interaction Apply(in Interaction @in)
    {
        Interaction ret = new() { pi = Apply(@in.pi), n = SurfaceInteraction.NormalizeSurfaceNormal(Apply(@in.n)) };
        ret.uv = @in.uv;
        ret.wo = SurfaceInteraction.NormalizeSurfaceVector(Apply(@in.wo));
        ret.time = @in.time;
        ret.mediumInterface = @in.mediumInterface;
        return ret;
    }

    public Interaction ApplyInverse(in Interaction @in)
    {
        Interaction ret = new() { pi = ApplyInverseAsForward(@in.pi),
                                  n = SurfaceInteraction.NormalizeSurfaceNormal(ApplyInverse(@in.n)) };
        ret.uv = @in.uv;
        ret.wo = SurfaceInteraction.NormalizeSurfaceVector(ApplyInverse(@in.wo));
        ret.time = @in.time;
        ret.mediumInterface = @in.mediumInterface;
        return ret;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public SurfaceInteraction Apply(in SurfaceInteraction si)
    {
        // Even the identity propagates point error and normalizes the frame.
        Normal3f n = SurfaceInteraction.NormalizeSurfaceNormal(Apply(si.n));
        Vector3f dpdu = Apply(si.dpdu);
        Vector3f dpdv = Apply(si.dpdv);
        Normal3f dndu = (si.dndu.x != 0 || si.dndu.y != 0 || si.dndu.z != 0) ? Apply(si.dndu) : default;
        Normal3f dndv = (si.dndv.x != 0 || si.dndv.y != 0 || si.dndv.z != 0) ? Apply(si.dndv) : default;
        SurfaceInteraction ret = new()
        {
            pi = Apply(si.pi),
            // Transform remaining members of _SurfaceInteraction_
            n = n,
            wo = SurfaceInteraction.NormalizeSurfaceVector(Apply(si.wo)),
            time = si.time,
            mediumInterface = si.mediumInterface,
            uv = si.uv,
            dpdu = dpdu,
            dpdv = dpdv,
            dndu = dndu,
            dndv = dndv,
        };
        ret.shading.n = (si.shading.n == si.n) ? n : FaceForward(SurfaceInteraction.NormalizeSurfaceNormal(Apply(si.shading.n)), n);
        ret.shading.dpdu = (si.shading.dpdu == si.dpdu) ? dpdu : Apply(si.shading.dpdu);
        ret.shading.dpdv = (si.shading.dpdv == si.dpdv) ? dpdv : Apply(si.shading.dpdv);
        ret.shading.dndu = (si.shading.dndu == si.dndu)
            ? dndu
            : ((si.shading.dndu.x != 0 || si.shading.dndu.y != 0 || si.shading.dndu.z != 0)
                ? Apply(si.shading.dndu) : default);
        ret.shading.dndv = (si.shading.dndv == si.dndv)
            ? dndv
            : ((si.shading.dndv.x != 0 || si.shading.dndv.y != 0 || si.shading.dndv.z != 0)
                ? Apply(si.shading.dndv) : default);
        ret.dudx = si.dudx;
        ret.dvdx = si.dvdx;
        ret.dudy = si.dudy;
        ret.dvdy = si.dvdy;
        ret.dpdx = (si.dpdx.x != 0 || si.dpdx.y != 0 || si.dpdx.z != 0) ? Apply(si.dpdx) : default;
        ret.dpdy = (si.dpdy.x != 0 || si.dpdy.y != 0 || si.dpdy.z != 0) ? Apply(si.dpdy) : default;
        ret.material = si.material;
        ret.areaLight = si.areaLight;
        ret.faceIndex = si.faceIndex;

        return ret;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static SurfaceInteraction ApplySurfaceInteractionMatrices(in SquareMatrix4 m, in SquareMatrix4 mInv,
                                                                       in SurfaceInteraction si)
    {
        SquareMatrix4 mT = Transpose(in m);
        Normal3f n = SurfaceInteraction.NormalizeSurfaceNormal(ApplyMatrixNormal(in mInv, si.n));
        Vector3f dpdu = ApplyMatrixVector(in m, si.dpdu);
        Vector3f dpdv = ApplyMatrixVector(in m, si.dpdv);
        Normal3f dndu = (si.dndu.x != 0 || si.dndu.y != 0 || si.dndu.z != 0) ? ApplyMatrixNormal(in mInv, si.dndu) : default;
        Normal3f dndv = (si.dndv.x != 0 || si.dndv.y != 0 || si.dndv.z != 0) ? ApplyMatrixNormal(in mInv, si.dndv) : default;
        SurfaceInteraction ret = new()
        {
            pi = ApplyPoint3fiCols(in mT, si.pi),
            n = n,
            wo = SurfaceInteraction.NormalizeSurfaceVector(ApplyMatrixVector(in m, si.wo)),
            time = si.time,
            mediumInterface = si.mediumInterface,
            uv = si.uv,
            dpdu = dpdu,
            dpdv = dpdv,
            dndu = dndu,
            dndv = dndv,
        };
        ret.shading.n = (si.shading.n == si.n) ? n : FaceForward(SurfaceInteraction.NormalizeSurfaceNormal(ApplyMatrixNormal(in mInv, si.shading.n)), n);
        ret.shading.dpdu = (si.shading.dpdu == si.dpdu) ? dpdu : ApplyMatrixVector(in m, si.shading.dpdu);
        ret.shading.dpdv = (si.shading.dpdv == si.dpdv) ? dpdv : ApplyMatrixVector(in m, si.shading.dpdv);
        ret.shading.dndu = (si.shading.dndu == si.dndu)
            ? dndu
            : ((si.shading.dndu.x != 0 || si.shading.dndu.y != 0 || si.shading.dndu.z != 0)
                ? ApplyMatrixNormal(in mInv, si.shading.dndu) : default);
        ret.shading.dndv = (si.shading.dndv == si.dndv)
            ? dndv
            : ((si.shading.dndv.x != 0 || si.shading.dndv.y != 0 || si.shading.dndv.z != 0)
                ? ApplyMatrixNormal(in mInv, si.shading.dndv) : default);
        ret.dudx = si.dudx;
        ret.dvdx = si.dvdx;
        ret.dudy = si.dudy;
        ret.dvdy = si.dvdy;
        ret.dpdx = (si.dpdx.x != 0 || si.dpdx.y != 0 || si.dpdx.z != 0) ? ApplyMatrixVector(in m, si.dpdx) : default;
        ret.dpdy = (si.dpdy.x != 0 || si.dpdy.y != 0 || si.dpdy.z != 0) ? ApplyMatrixVector(in m, si.dpdy) : default;
        ret.material = si.material;
        ret.areaLight = si.areaLight;
        ret.faceIndex = si.faceIndex;

        return ret;
    }

    // (pbrt's ApplyInverse(SurfaceInteraction) transforms _pi_ with this
    // transformation, not its inverse.)
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public SurfaceInteraction ApplyInverse(in SurfaceInteraction si)
    {
        // Even the identity propagates point error and normalizes the frame.
        SurfaceInteraction ret = new()
        {
            pi = Apply(si.pi),
            // Transform remaining members of _SurfaceInteraction_
            n = SurfaceInteraction.NormalizeSurfaceNormal(ApplyInverse(si.n)),
            wo = SurfaceInteraction.NormalizeSurfaceVector(ApplyInverse(si.wo)),
            time = si.time,
            mediumInterface = si.mediumInterface,
            uv = si.uv,
            dpdu = ApplyInverse(si.dpdu),
            dpdv = ApplyInverse(si.dpdv),
            dndu = ApplyInverse(si.dndu),
            dndv = ApplyInverse(si.dndv),
        };
        ret.shading.n = SurfaceInteraction.NormalizeSurfaceNormal(ApplyInverse(si.shading.n));
        ret.shading.dpdu = ApplyInverse(si.shading.dpdu);
        ret.shading.dpdv = ApplyInverse(si.shading.dpdv);
        ret.shading.dndu = ApplyInverse(si.shading.dndu);
        ret.shading.dndv = ApplyInverse(si.shading.dndv);
        ret.dudx = si.dudx;
        ret.dvdx = si.dvdx;
        ret.dudy = si.dudy;
        ret.dvdy = si.dvdy;
        ret.dpdx = ApplyInverse(si.dpdx);
        ret.dpdy = ApplyInverse(si.dpdy);
        //    ret.n = FaceForward(ret.n, ret.shading.n);
        ret.shading.n = FaceForward(ret.shading.n, ret.n);
        ret.material = si.material;
        ret.areaLight = si.areaLight;
        ret.faceIndex = si.faceIndex;

        return ret;
    }
}

public sealed partial class AnimatedTransform
{
    public Interaction Apply(in Interaction it) =>
        !IsAnimated() ? startTransform.Apply(it) : Interpolate(it.time).Apply(it);

    public Interaction ApplyInverse(in Interaction it) =>
        !IsAnimated() ? startTransform.ApplyInverse(it) : Interpolate(it.time).ApplyInverse(it);

    public SurfaceInteraction Apply(in SurfaceInteraction it)
    {
        if (!IsAnimated() || it.time <= startTime)
            return startTransform.Apply(it);
        if (it.time >= endTime)
            return endTransform.Apply(it);
        InterpolateMatrix(it.time, out SquareMatrix4 m, out SquareMatrix4 mInv);
        return Transform.ApplySurfaceInteractionMatrices(in m, in mInv, in it);
    }

    public SurfaceInteraction ApplyInverse(in SurfaceInteraction it) =>
        !IsAnimated() ? startTransform.ApplyInverse(it) : Interpolate(it.time).ApplyInverse(it);
}
