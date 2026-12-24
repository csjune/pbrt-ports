// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/base/medium.h
//
// pbrt's TaggedPointer-based interfaces become abstract classes with the
// same name; concrete types derive from them. A null reference plays the
// role of pbrt's null TaggedPointer.
//
// RayMajorantIterator is an abstract class too; SampleRay() allocates the
// medium's iterator where pbrt uses a ScratchBuffer.

namespace Pbrt;

// PhaseFunctionSample Definition
public struct PhaseFunctionSample
{
    public Float p;
    public Vector3f wi;
    public Float pdf;

    public PhaseFunctionSample(Float p, Vector3f wi, Float pdf)
    {
        this.p = p;
        this.wi = wi;
        this.pdf = pdf;
    }
}

// PhaseFunction Definition
public abstract class PhaseFunction
{
    // PhaseFunction Interface
    public abstract Float p(Vector3f wo, Vector3f wi);

    public abstract PhaseFunctionSample? Sample_p(Vector3f wo, Point2f u);

    public abstract Float PDF(Vector3f wo, Vector3f wi);
}

// RayMajorantSegment Definition
public readonly struct RayMajorantSegment(Float tMin, Float tMax, SampledSpectrum sigma_maj)
{
    public readonly Float tMin = tMin, tMax = tMax;
    public readonly SampledSpectrum sigma_maj = sigma_maj;

    public override string ToString() =>
        $"[ RayMajorantSegment tMin: {FloatToString(tMin)} tMax: {FloatToString(tMax)} sigma_maj: {sigma_maj} ]";
}

// RayMajorantIterator Definition
//
// Two-variant tagged struct (pbrt's TaggedPointer<HomogeneousMajorantIterator,
// DDAMajorantIterator>) so Medium.SampleRay() never allocates on the heap and
// Next() avoids virtual dispatch.
public struct RayMajorantIterator
{
    private readonly bool isDDA;
    private HomogeneousMajorantIterator homogeneous;
    private DDAMajorantIterator dda;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RayMajorantIterator(in HomogeneousMajorantIterator homogeneous)
    {
        isDDA = false;
        this.homogeneous = homogeneous;
        dda = default;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RayMajorantIterator(in DDAMajorantIterator dda)
    {
        isDDA = true;
        homogeneous = default;
        this.dda = dda;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static implicit operator RayMajorantIterator(in HomogeneousMajorantIterator h) => new(in h);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static implicit operator RayMajorantIterator(in DDAMajorantIterator d) => new(in d);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RayMajorantSegment? Next() => isDDA ? dda.Next() : homogeneous.Next();

    public override readonly string ToString() => isDDA ? dda.ToString() : homogeneous.ToString();
}

// Medium Definition
public abstract partial class Medium
{
    // Medium Interface
    public abstract bool IsEmissive();

    public abstract MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda);

    // Medium Public Methods
    public abstract RayMajorantIterator SampleRay(Ray ray, Float tMax, in SampledWavelengths lambda);
}

// MediumInterface Definition
public readonly struct MediumInterface
{
    // MediumInterface Public Members
    public readonly Medium? inside, outside;

    // MediumInterface Public Methods
    public MediumInterface(Medium? medium)
    {
        inside = outside = medium;
    }

    public MediumInterface(Medium? inside, Medium? outside)
    {
        this.inside = inside;
        this.outside = outside;
    }

    public bool IsMediumTransition() => inside != outside;

    public override string ToString() =>
        $"[ MediumInterface inside: {inside?.ToString() ?? "(nullptr)"} outside: {outside?.ToString() ?? "(nullptr)"} ]";
}
