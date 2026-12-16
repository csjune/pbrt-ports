// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/lightsamplers.h and lightsamplers.cpp
//
// pbrt's HashMap<Light, ...> hashes the light pointers; here the lights are
// compared by reference. CompactLightBounds keeps its bit fields in
// separate fields.

using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// UniformLightSampler Definition
public sealed class UniformLightSampler : LightSampler
{
    // UniformLightSampler Private Members
    private readonly Light[] lights;

    // UniformLightSampler Public Methods
    public UniformLightSampler(ReadOnlySpan<Light> lights) => this.lights = lights.ToArray();

    public override bool TrySample(Float u, out SampledLight sampled)
    {
        if (lights.Length == 0)
        {
            sampled = default;
            return false;
        }
        int lightIndex = Math.Min((int)(u * lights.Length), lights.Length - 1);
        sampled = new SampledLight(lights[lightIndex], 1f / lights.Length);
        return true;
    }

    public override bool TrySample(in LightSampleContext ctx, Float u, out SampledLight sampled) =>
        TrySample(u, out sampled);

    public override SampledLight? Sample(Float u) =>
        TrySample(u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(Light light)
    {
        if (lights.Length == 0)
            return 0;
        return 1f / lights.Length;
    }

    public override SampledLight? Sample(in LightSampleContext ctx, Float u) =>
        TrySample(u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(in LightSampleContext ctx, Light light) => PMF(light);

    public override string ToString() => "UniformLightSampler";
}

// PowerLightSampler Definition
public sealed class PowerLightSampler : LightSampler
{
    // PowerLightSampler Private Members
    private readonly Light[] lights;
    private readonly int minUid;
    private readonly int[]? indexById;
    private readonly Dictionary<Light, int>? lightToIndexFallback;
    private readonly AliasTable? aliasTable;

    // PowerLightSampler Method Definitions
    public PowerLightSampler(ReadOnlySpan<Light> lights)
    {
        this.lights = lights.ToArray();
        if (lights.Length == 0)
            return;
        // Initialize O(1) dense lookup table indexed by light.samplerUid (with dictionary fallback)
        int minId = int.MaxValue, maxId = int.MinValue;
        for (int i = 0; i < lights.Length; ++i)
        {
            int id = lights[i].samplerUid;
            if (id < minId) minId = id;
            if (id > maxId) maxId = id;
        }
        long span = (long)maxId - minId + 1;
        if (span > 0 && span <= Math.Max((long)lights.Length * 8, 65536))
        {
            minUid = minId;
            indexById = new int[(int)span];
            Array.Fill(indexById, -1);
            for (int i = 0; i < lights.Length; ++i)
                indexById[lights[i].samplerUid - minId] = i;
        }
        else
        {
            lightToIndexFallback = new Dictionary<Light, int>(lights.Length, ReferenceEqualityComparer.Instance);
            for (int i = 0; i < lights.Length; ++i)
                lightToIndexFallback[lights[i]] = i;
        }

        // Compute lights' power and initialize alias table
        Float[] lightPower = new Float[lights.Length];
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
        for (int i = 0; i < lights.Length; ++i)
        {
            SampledSpectrum phi = SafeDiv(lights[i].Phi(lambda), lambda.PDF());
            lightPower[i] = phi.Average();
        }
        // (std::accumulate() with a float initial value sums in float.)
        float sum = 0f;
        foreach (Float p in lightPower)
            sum = (float)(sum + p);
        if (sum == 0f)
            Array.Fill(lightPower, 1f);
        aliasTable = new AliasTable(lightPower);
    }

    public override bool TrySample(Float u, out SampledLight sampled)
    {
        if (aliasTable == null || aliasTable.Size() == 0)
        {
            sampled = default;
            return false;
        }
        int lightIndex = aliasTable.Sample(u, out Float pmf, out _);
        sampled = new SampledLight(lights[lightIndex], pmf);
        return true;
    }

    public override bool TrySample(in LightSampleContext ctx, Float u, out SampledLight sampled) =>
        TrySample(u, out sampled);

    public override SampledLight? Sample(Float u) =>
        TrySample(u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(Light light)
    {
        if (aliasTable == null || aliasTable.Size() == 0)
            return 0;
        int idx;
        if (indexById is not null)
        {
            uint off = (uint)(light.samplerUid - minUid);
            if (off >= (uint)indexById.Length)
                return 0;
            idx = Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(indexById), (int)off);
            if (idx < 0)
                return 0;
        }
        else if (lightToIndexFallback is null || !lightToIndexFallback.TryGetValue(light, out idx))
            return 0;
        return aliasTable.PMF(idx);
    }

    public override SampledLight? Sample(in LightSampleContext ctx, Float u) =>
        TrySample(u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(in LightSampleContext ctx, Light light) => PMF(light);

    public override string ToString() => $"[ PowerLightSampler aliasTable: {aliasTable} ]";
}

// CompactLightBounds Definition
public struct CompactLightBounds
{
    // CompactLightBounds Private Members
    private OctahedralVector w;
    private Float phi = 0;
    // Bit-packed qCosTheta_o (bits 0..14), qCosTheta_e (bits 15..29), twoSided (bit 30).
    private uint packed;
    private ushort qb00, qb01, qb02, qb10, qb11, qb12;

    private readonly uint QCosTheta_o
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        get => packed & 0x7FFFu;
    }
    private readonly uint QCosTheta_e
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        get => (packed >> 15) & 0x7FFFu;
    }

    // CompactLightBounds Public Methods
    public CompactLightBounds() { }

    public CompactLightBounds(in LightBounds lb, in Bounds3f allb)
    {
        w = new OctahedralVector(Normalize(lb.w));
        phi = lb.phi;
        uint qCosTheta_o = QuantizeCos(lb.cosTheta_o);
        uint qCosTheta_e = QuantizeCos(lb.cosTheta_e);
        packed = (qCosTheta_o & 0x7FFFu) | ((qCosTheta_e & 0x7FFFu) << 15) | (lb.twoSided ? (1u << 30) : 0u);
        // Quantize bounding box into _qb_
        qb00 = (ushort)FMath.Floor(QuantizeBounds(lb.bounds.pMin.x, allb.pMin.x, allb.pMax.x));
        qb01 = (ushort)FMath.Floor(QuantizeBounds(lb.bounds.pMin.y, allb.pMin.y, allb.pMax.y));
        qb02 = (ushort)FMath.Floor(QuantizeBounds(lb.bounds.pMin.z, allb.pMin.z, allb.pMax.z));
        qb10 = (ushort)FMath.Ceiling(QuantizeBounds(lb.bounds.pMax.x, allb.pMin.x, allb.pMax.x));
        qb11 = (ushort)FMath.Ceiling(QuantizeBounds(lb.bounds.pMax.y, allb.pMin.y, allb.pMax.y));
        qb12 = (ushort)FMath.Ceiling(QuantizeBounds(lb.bounds.pMax.z, allb.pMin.z, allb.pMax.z));
    }

    public override readonly string ToString() =>
        $"[ CompactLightBounds qb: [ [ {qb00} {qb01} {qb02} ] [ {qb10} {qb11} {qb12} ] ] w: {w} " +
        $"({(Vector3f)w}) phi: {FloatToString(phi)} qCosTheta_o: {QCosTheta_o} ({FloatToString(CosTheta_o())}) " +
        $"qCosTheta_e: {QCosTheta_e} ({FloatToString(CosTheta_e())}) twoSided: {(TwoSided() ? 1 : 0)} ]";

    public readonly string ToString(in Bounds3f allBounds) =>
        $"[ CompactLightBounds b: {Bounds(allBounds)} qb: [ [ {qb00} {qb01} {qb02} ] [ {qb10} {qb11} {qb12} ] ] " +
        $"w: {w} ({(Vector3f)w}) phi: {FloatToString(phi)} qCosTheta_o: {QCosTheta_o} " +
        $"({FloatToString(CosTheta_o())}) qCosTheta_e: {QCosTheta_e} ({FloatToString(CosTheta_e())}) " +
        $"twoSided: {(TwoSided() ? 1 : 0)} ]";

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TwoSided() => (packed & (1u << 30)) != 0;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float CosTheta_o() => 2 * (QCosTheta_o / (Float)32767) - 1;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float CosTheta_e() => 2 * (QCosTheta_e / (Float)32767) - 1;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Bounds3f Bounds(in Bounds3f allb) =>
        new(new Point3f(Lerp(qb00 / (Float)65535, allb.pMin.x, allb.pMax.x),
                        Lerp(qb01 / (Float)65535, allb.pMin.y, allb.pMax.y),
                        Lerp(qb02 / (Float)65535, allb.pMin.z, allb.pMax.z)),
            new Point3f(Lerp(qb10 / (Float)65535, allb.pMin.x, allb.pMax.x),
                        Lerp(qb11 / (Float)65535, allb.pMin.y, allb.pMax.y),
                        Lerp(qb12 / (Float)65535, allb.pMin.z, allb.pMax.z)));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float FastRsqrtNR(Float x)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Sse.IsSupported)
        {
            Vector128<float> vx = Vector128.CreateScalarUnsafe(x);
            Vector128<float> r = Sse.ReciprocalSqrtScalar(vx);
            Vector128<float> halfx = Sse.MultiplyScalar(Vector128.CreateScalarUnsafe(0.5f), vx);
            Vector128<float> nr = Sse.MultiplyScalar(
                r, Sse.SubtractScalar(Vector128.CreateScalarUnsafe(1.5f),
                                      Sse.MultiplyScalar(halfx, Sse.MultiplyScalar(r, r))));
            return nr.ToScalar();
        }
#endif
        return (Float)1 / FMath.Sqrt(x);
    }

    public readonly Float Importance(Point3f p, Normal3f n, in Bounds3f allb)
    {
        Vector3f pRel = p - allb.pMin;
        Vector3f halfDiagScale = (allb.pMax - allb.pMin) * ((Float)0.5 / (Float)65535);
        return Importance(pRel, halfDiagScale, n, n != new Normal3f(0, 0, 0));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal readonly Float Importance(Vector3f pRel, Vector3f halfDiagScale, Normal3f n, bool hasNormal)
    {
        Vector3f diff = new(
            pRel.x - (Float)(qb00 + qb10) * halfDiagScale.x,
            pRel.y - (Float)(qb01 + qb11) * halfDiagScale.y,
            pRel.z - (Float)(qb02 + qb12) * halfDiagScale.z);
        Vector3f halfDiag = new(
            (Float)(qb10 - qb00) * halfDiagScale.x,
            (Float)(qb11 - qb01) * halfDiagScale.y,
            (Float)(qb12 - qb02) * halfDiagScale.z);
        Float rawD2 = LengthSquared(diff);
        Float radius2 = LengthSquared(halfDiag);
        Float radius = FMath.Sqrt(radius2);
        Float d2 = FMath.Max(rawD2, radius);
        if (d2 == 0) d2 = (Float)1e-12;

        const Float kCosScale = (Float)2 / (Float)32767;
        Float cosTheta_o = (Float)QCosTheta_o * kCosScale - 1;
        Float cosTheta_e = (Float)QCosTheta_e * kCosScale - 1;

        Float invD = rawD2 > 0 ? FastRsqrtNR(rawD2) : 0;
        Vector3f wi = diff * invD;
        Float cosTheta_w = Dot((Vector3f)w, wi);
        if (TwoSided())
            cosTheta_w = FMath.Abs(cosTheta_w);
        Float sinTheta_w = SafeSqrt(1 - cosTheta_w * cosTheta_w);

        bool inside = rawD2 < radius2;
        Float sin2ThetaMax = inside ? 0 : FMath.Min((Float)1, radius2 * (invD * invD));
        Float cosTheta_b = inside ? -1 : FMath.Sqrt(FMath.Max((Float)0, 1 - sin2ThetaMax));
        Float sinTheta_b = inside ? 0 : FMath.Min((Float)1, radius * invD);

        Float sinTheta_o = SafeSqrt(1 - cosTheta_o * cosTheta_o);
        Float cosTheta_x = cosTheta_w > cosTheta_o ? 1 : (cosTheta_w * cosTheta_o + sinTheta_w * sinTheta_o);
        Float sinTheta_x = cosTheta_w > cosTheta_o ? 0 : (sinTheta_w * cosTheta_o - cosTheta_w * sinTheta_o);
        Float cosThetap = cosTheta_x > cosTheta_b ? 1 : (cosTheta_x * cosTheta_b + sinTheta_x * sinTheta_b);
        if (cosThetap <= cosTheta_e)
            return 0;

        Float importance = FMath.Min(phi * cosThetap / d2, Float.MaxValue);
        DCHECK_GE(importance, -(Float)1e-3);
        if (hasNormal)
        {
            Float cosTheta_i = AbsDot(wi, n);
            Float sinTheta_i = SafeSqrt(1 - cosTheta_i * cosTheta_i);
            Float cosThetap_i = cosTheta_i > cosTheta_b ? 1 : (cosTheta_i * cosTheta_b + sinTheta_i * sinTheta_b);
            importance *= cosThetap_i;
        }
        return FMath.Max(importance, 0);
    }

    // Evaluate importance for a sibling pair of CompactLightBounds simultaneously
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static void Importance2(in CompactLightBounds b0, in CompactLightBounds b1,
                                     Vector3f pRel, Vector3f halfDiagScale, Normal3f n,
                                     bool hasNormal, out Float imp0, out Float imp1)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Sse.IsSupported)
        {
            Vector3f diff0 = new(
                pRel.x - (float)(b0.qb00 + b0.qb10) * halfDiagScale.x,
                pRel.y - (float)(b0.qb01 + b0.qb11) * halfDiagScale.y,
                pRel.z - (float)(b0.qb02 + b0.qb12) * halfDiagScale.z);
            Vector3f half0 = new(
                (float)(b0.qb10 - b0.qb00) * halfDiagScale.x,
                (float)(b0.qb11 - b0.qb01) * halfDiagScale.y,
                (float)(b0.qb12 - b0.qb02) * halfDiagScale.z);
            Vector3f diff1 = new(
                pRel.x - (float)(b1.qb00 + b1.qb10) * halfDiagScale.x,
                pRel.y - (float)(b1.qb01 + b1.qb11) * halfDiagScale.y,
                pRel.z - (float)(b1.qb02 + b1.qb12) * halfDiagScale.z);
            Vector3f half1 = new(
                (float)(b1.qb10 - b1.qb00) * halfDiagScale.x,
                (float)(b1.qb11 - b1.qb01) * halfDiagScale.y,
                (float)(b1.qb12 - b1.qb02) * halfDiagScale.z);

            float rawD2_0 = LengthSquared(diff0), rawD2_1 = LengthSquared(diff1);
            float rad2_0 = LengthSquared(half0), rad2_1 = LengthSquared(half1);

            const float kCosScale = 2f / 32767f;
            float cosO0 = (float)b0.QCosTheta_o * kCosScale - 1f;
            float cosO1 = (float)b1.QCosTheta_o * kCosScale - 1f;
            float cosE0 = (float)b0.QCosTheta_e * kCosScale - 1f;
            float cosE1 = (float)b1.QCosTheta_e * kCosScale - 1f;

            // 4-wide sqrt #1: [radius0, radius1, sinTheta_o0, sinTheta_o1]
            Vector128<float> zero = Vector128<float>.Zero;
            Vector128<float> rt1 = Sse.Sqrt(Sse.Max(
                Vector128.Create(rad2_0, rad2_1, 1f - cosO0 * cosO0, 1f - cosO1 * cosO1), zero));
            float rad0 = rt1.GetElement(0), rad1 = rt1.GetElement(1);
            float sinO0 = rt1.GetElement(2), sinO1 = rt1.GetElement(3);

            // Decode octahedral axes without scalar Sqrt/div; pack [rawD2_0, rawD2_1, w0Len2, w1Len2]
            // into a single 4-wide rsqrt + 1 NR step to compute [invD0, invD1, invW0, invW1].
            Vector3f w0Raw = b0.w.DecodeUnnormalized();
            Vector3f w1Raw = b1.w.DecodeUnnormalized();
            float w0Len2 = LengthSquared(w0Raw), w1Len2 = LengthSquared(w1Raw);

            Vector128<float> vRawD2 = Vector128.Create(rawD2_0, rawD2_1, w0Len2, w1Len2);
            Vector128<float> vSafeD2 = Sse.Max(vRawD2, Vector128.Create(1e-30f));
            Vector128<float> r = Sse.ReciprocalSqrt(vSafeD2);
            r *= Vector128.Create(1.5f) - (Vector128.Create(0.5f) * vSafeD2) * (r * r);
            r = Sse.And(Sse.CompareGreaterThan(vRawD2, zero), r);
            float invD0 = r.GetElement(0), invD1 = r.GetElement(1);
            float invW0 = r.GetElement(2), invW1 = r.GetElement(3);

            Vector3f wi0 = diff0 * invD0;
            Vector3f wi1 = diff1 * invD1;

            float cosW0 = Dot(w0Raw, wi0) * invW0;
            if (b0.TwoSided())
                cosW0 = MathF.Abs(cosW0);
            float cosW1 = Dot(w1Raw, wi1) * invW1;
            if (b1.TwoSided())
                cosW1 = MathF.Abs(cosW1);

            bool in0 = rawD2_0 < rad2_0;
            bool in1 = rawD2_1 < rad2_1;
            float sin2Max0 = in0 ? 0f : MathF.Min(1f, rad2_0 * invD0 * invD0);
            float sin2Max1 = in1 ? 0f : MathF.Min(1f, rad2_1 * invD1 * invD1);

            // 4-wide sqrt #2: [sinTheta_w0, sinTheta_w1, cosTheta_b0, cosTheta_b1]
            Vector128<float> rt2 = Sse.Sqrt(Sse.Max(
                Vector128.Create(1f - cosW0 * cosW0, 1f - cosW1 * cosW1, 1f - sin2Max0, 1f - sin2Max1), zero));
            float sinW0 = rt2.GetElement(0), sinW1 = rt2.GetElement(1);
            float cosB0 = in0 ? -1f : rt2.GetElement(2);
            float cosB1 = in1 ? -1f : rt2.GetElement(3);
            float sinB0 = in0 ? 0f : MathF.Min(1f, rad0 * invD0);
            float sinB1 = in1 ? 0f : MathF.Min(1f, rad1 * invD1);

            float cosX0 = cosW0 > cosO0 ? 1f : (cosW0 * cosO0 + sinW0 * sinO0);
            float sinX0 = cosW0 > cosO0 ? 0f : (sinW0 * cosO0 - cosW0 * sinO0);
            float cosP0 = cosX0 > cosB0 ? 1f : (cosX0 * cosB0 + sinX0 * sinB0);

            float cosX1 = cosW1 > cosO1 ? 1f : (cosW1 * cosO1 + sinW1 * sinO1);
            float sinX1 = cosW1 > cosO1 ? 0f : (sinW1 * cosO1 - cosW1 * sinO1);
            float cosP1 = cosX1 > cosB1 ? 1f : (cosX1 * cosB1 + sinX1 * sinB1);

            float cosPi0 = 1f, cosPi1 = 1f;
            if (hasNormal)
            {
                float cosI0 = AbsDot(wi0, n);
                float cosI1 = AbsDot(wi1, n);
                Vector128<float> rt3 = Sse.Sqrt(Sse.Max(
                    Vector128.Create(1f - cosI0 * cosI0, 1f - cosI1 * cosI1, 0f, 0f), zero));
                cosPi0 = cosI0 > cosB0 ? 1f : (cosI0 * cosB0 + rt3.GetElement(0) * sinB0);
                cosPi1 = cosI1 > cosB1 ? 1f : (cosI1 * cosB1 + rt3.GetElement(1) * sinB1);
            }

            float num0 = (cosP0 > cosE0 && cosP0 > 0f) ? (b0.phi * cosP0 * cosPi0) : 0f;
            float num1 = (cosP1 > cosE1 && cosP1 > 0f) ? (b1.phi * cosP1 * cosPi1) : 0f;
            float d2_0 = MathF.Max(rawD2_0, rad0);
            float d2_1 = MathF.Max(rawD2_1, rad1);
            Vector128<float> vImp = Sse.Divide(
                Vector128.Create(num0, num1, 0f, 0f),
                Vector128.Create(d2_0 > 0 ? d2_0 : 1e-12f, d2_1 > 0 ? d2_1 : 1e-12f, 1f, 1f));
            vImp = Sse.Min(Sse.Max(vImp, zero), Vector128.Create(float.MaxValue));
            imp0 = vImp.GetElement(0);
            imp1 = vImp.GetElement(1);
            return;
        }
#endif
        imp0 = b0.Importance(pRel, halfDiagScale, n, hasNormal);
        imp1 = b1.Importance(pRel, halfDiagScale, n, hasNormal);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal readonly void DecodePrecomp(Vector3f halfDiagScale,
                                         out Float cx, out Float cy, out Float cz,
                                         out Float rad2, out Float rad,
                                         out Float wx, out Float wy, out Float wz,
                                         out Float cosO, out Float sinO, out Float cosE,
                                         out Float phiOut, out bool twoSidedOut)
    {
        cx = (Float)(qb00 + qb10) * halfDiagScale.x;
        cy = (Float)(qb01 + qb11) * halfDiagScale.y;
        cz = (Float)(qb02 + qb12) * halfDiagScale.z;
        Float hx = (Float)(qb10 - qb00) * halfDiagScale.x;
        Float hy = (Float)(qb11 - qb01) * halfDiagScale.y;
        Float hz = (Float)(qb12 - qb02) * halfDiagScale.z;
        rad2 = hx * hx + hy * hy + hz * hz;
        rad = FMath.Sqrt(FMath.Max(rad2, (Float)0));
        Vector3f wn = (Vector3f)w;
        wx = wn.x;
        wy = wn.y;
        wz = wn.z;
        const Float kCosScale = (Float)2 / (Float)32767;
        cosO = (Float)QCosTheta_o * kCosScale - 1;
        sinO = SafeSqrt(1 - cosO * cosO);
        cosE = (Float)QCosTheta_e * kCosScale - 1;
        phiOut = phi;
        twoSidedOut = TwoSided();
    }

    // CompactLightBounds Private Methods
    // (The result is stored in a 15-bit field in pbrt.)
    private static uint QuantizeCos(Float c)
    {
        CHECK(c >= -1 && c <= 1);
        return (uint)FMath.Floor(32767f * ((c + 1) / 2)) & 0x7fff;
    }

    private static Float QuantizeBounds(Float c, Float min, Float max)
    {
        CHECK(c >= min && c <= max);
        if (min == max)
            return 0;
        return 65535f * Clamp((c - min) / (max - min), 0, 1);
    }
}

// LightBVHNode Definition
public struct LightBVHNode
{
    // LightBVHNode Public Methods
    public static LightBVHNode MakeLeaf(uint lightIndex, in CompactLightBounds cb) =>
        new() { lightBounds = cb, childOrLightIndex = lightIndex, isLeaf = true };

    public static LightBVHNode MakeInterior(uint child1Index, in CompactLightBounds cb) =>
        new() { lightBounds = cb, childOrLightIndex = child1Index, isLeaf = false };

    public override readonly string ToString() =>
        $"[ LightBVHNode lightBounds: {lightBounds} childOrLightIndex: {childOrLightIndex} isLeaf: {(isLeaf ? 1 : 0)} ]";

    // LightBVHNode Public Members
    public CompactLightBounds lightBounds;
    public uint childOrLightIndex;
    public bool isLeaf;
}

// BVHLightSampler Definition
public sealed class BVHLightSampler : LightSampler
{
    private static readonly StatMemoryCounter lightBVHBytes = new("Memory/Light BVH");

    // Compact precomputed sibling-pair constants for full-importance LightBVH traversal
    // (single contiguous fetch per level; eliminates per-ray box/octahedral decoding and rad/sinO sqrt).
    [StructLayout(LayoutKind.Sequential)]
    private struct PrecompSiblingPair
    {
        public Float C0x, C0y, C0z, Rad2_0;
        public Float W0x, W0y, W0z, Rad0;
        public Float C1x, C1y, C1z, Rad2_1;
        public Float W1x, W1y, W1z, Rad1;
        public Float CosO0, CosO1, SinO0, SinO1;
        public Float CosE0, CosE1, Phi0, Phi1;
        public int Child0Target; // >= 0: next interiorPairs index; < 0: ~lightIndex
        public int Child1Target;
        public uint Flags;       // bit 0: child0 twoSided, bit 1: child1 twoSided
        private uint _pad;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly void Importance2(Vector3f pRel, Normal3f n, bool hasNormal, out Float imp0, out Float imp1)
        {
#if !PBRT_FLOAT_AS_DOUBLE
            if (Sse.IsSupported)
            {
                float dx0 = pRel.x - C0x, dy0 = pRel.y - C0y, dz0 = pRel.z - C0z;
                float dx1 = pRel.x - C1x, dy1 = pRel.y - C1y, dz1 = pRel.z - C1z;
                float rawD2_0 = dx0 * dx0 + dy0 * dy0 + dz0 * dz0;
                float rawD2_1 = dx1 * dx1 + dy1 * dy1 + dz1 * dz1;

                Vector128<float> zero = Vector128<float>.Zero;
                Vector128<float> vRawD2 = Vector128.Create(rawD2_0, rawD2_1, 1f, 1f);
                Vector128<float> vSafeD2 = Sse.Max(vRawD2, Vector128.Create(1e-30f));
                Vector128<float> r = Sse.ReciprocalSqrt(vSafeD2);
                r *= Vector128.Create(1.5f) - (Vector128.Create(0.5f) * vSafeD2) * (r * r);
                r = Sse.And(Sse.CompareGreaterThan(vRawD2, zero), r);
                float invD0 = r.GetElement(0), invD1 = r.GetElement(1);

                float wix0 = dx0 * invD0, wiy0 = dy0 * invD0, wiz0 = dz0 * invD0;
                float wix1 = dx1 * invD1, wiy1 = dy1 * invD1, wiz1 = dz1 * invD1;

                float cosW0 = W0x * wix0 + W0y * wiy0 + W0z * wiz0;
                if ((Flags & 1u) != 0)
                    cosW0 = MathF.Abs(cosW0);
                float cosW1 = W1x * wix1 + W1y * wiy1 + W1z * wiz1;
                if ((Flags & 2u) != 0)
                    cosW1 = MathF.Abs(cosW1);

                bool in0 = rawD2_0 < Rad2_0;
                bool in1 = rawD2_1 < Rad2_1;
                float sin2Max0 = in0 ? 0f : MathF.Min(1f, Rad2_0 * invD0 * invD0);
                float sin2Max1 = in1 ? 0f : MathF.Min(1f, Rad2_1 * invD1 * invD1);

                // 4-wide sqrt: [sinTheta_w0, sinTheta_w1, cosTheta_b0, cosTheta_b1]
                Vector128<float> rt2 = Sse.Sqrt(Sse.Max(
                    Vector128.Create(1f - cosW0 * cosW0, 1f - cosW1 * cosW1, 1f - sin2Max0, 1f - sin2Max1), zero));
                float sinW0 = rt2.GetElement(0), sinW1 = rt2.GetElement(1);
                float cosB0 = in0 ? -1f : rt2.GetElement(2);
                float cosB1 = in1 ? -1f : rt2.GetElement(3);
                float sinB0 = in0 ? 0f : MathF.Min(1f, Rad0 * invD0);
                float sinB1 = in1 ? 0f : MathF.Min(1f, Rad1 * invD1);

                float cosX0 = cosW0 > CosO0 ? 1f : (cosW0 * CosO0 + sinW0 * SinO0);
                float sinX0 = cosW0 > CosO0 ? 0f : (sinW0 * CosO0 - cosW0 * SinO0);
                float cosP0 = cosX0 > cosB0 ? 1f : (cosX0 * cosB0 + sinX0 * sinB0);

                float cosX1 = cosW1 > CosO1 ? 1f : (cosW1 * CosO1 + sinW1 * SinO1);
                float sinX1 = cosW1 > CosO1 ? 0f : (sinW1 * CosO1 - cosW1 * SinO1);
                float cosP1 = cosX1 > cosB1 ? 1f : (cosX1 * cosB1 + sinX1 * sinB1);

                bool live0 = cosP0 > CosE0 && cosP0 > 0f;
                bool live1 = cosP1 > CosE1 && cosP1 > 0f;
                if (!live0 && !live1)
                {
                    imp0 = 0f;
                    imp1 = 0f;
                    return;
                }

                float cosPi0 = 1f, cosPi1 = 1f;
                if (hasNormal)
                {
                    float cosI0 = MathF.Abs(wix0 * n.x + wiy0 * n.y + wiz0 * n.z);
                    float cosI1 = MathF.Abs(wix1 * n.x + wiy1 * n.y + wiz1 * n.z);
                    if (cosI0 <= cosB0 || cosI1 <= cosB1)
                    {
                        Vector128<float> rt3 = Sse.Sqrt(Sse.Max(
                            Vector128.Create(1f - cosI0 * cosI0, 1f - cosI1 * cosI1, 0f, 0f), zero));
                        cosPi0 = cosI0 > cosB0 ? 1f : (cosI0 * cosB0 + rt3.GetElement(0) * sinB0);
                        cosPi1 = cosI1 > cosB1 ? 1f : (cosI1 * cosB1 + rt3.GetElement(1) * sinB1);
                    }
                }

                float num0 = live0 ? (Phi0 * cosP0 * cosPi0) : 0f;
                float num1 = live1 ? (Phi1 * cosP1 * cosPi1) : 0f;
                float d2_0 = MathF.Max(rawD2_0, Rad0);
                float d2_1 = MathF.Max(rawD2_1, Rad1);
                Vector128<float> vImp = Sse.Divide(
                    Vector128.Create(num0, num1, 0f, 0f),
                    Vector128.Create(d2_0 > 0 ? d2_0 : 1e-12f, d2_1 > 0 ? d2_1 : 1e-12f, 1f, 1f));
                vImp = Sse.Min(Sse.Max(vImp, zero), Vector128.Create(float.MaxValue));
                imp0 = vImp.GetElement(0);
                imp1 = vImp.GetElement(1);
                return;
            }
#endif
            imp0 = ImportanceOne(C0x, C0y, C0z, Rad2_0, Rad0, W0x, W0y, W0z, CosO0, SinO0, CosE0, Phi0,
                                 (Flags & 1u) != 0, pRel, n, hasNormal);
            imp1 = ImportanceOne(C1x, C1y, C1z, Rad2_1, Rad1, W1x, W1y, W1z, CosO1, SinO1, CosE1, Phi1,
                                 (Flags & 2u) != 0, pRel, n, hasNormal);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private static Float ImportanceOne(Float cx, Float cy, Float cz, Float rad2, Float rad,
                                           Float wx, Float wy, Float wz, Float cosO, Float sinO, Float cosE,
                                           Float phi, bool twoSided, Vector3f pRel, Normal3f n, bool hasNormal)
        {
            Float dx = pRel.x - cx, dy = pRel.y - cy, dz = pRel.z - cz;
            Float rawD2 = dx * dx + dy * dy + dz * dz;
            Float d2 = FMath.Max(rawD2, rad);
            if (d2 == 0) d2 = (Float)1e-12;
            Float invD = rawD2 > 0 ? (Float)1 / FMath.Sqrt(rawD2) : 0;
            Float wix = dx * invD, wiy = dy * invD, wiz = dz * invD;
            Float cosW = wx * wix + wy * wiy + wz * wiz;
            if (twoSided)
                cosW = FMath.Abs(cosW);
            Float sinW = SafeSqrt(1 - cosW * cosW);

            bool inside = rawD2 < rad2;
            Float sin2Max = inside ? 0 : FMath.Min((Float)1, rad2 * (invD * invD));
            Float cosB = inside ? -1 : FMath.Sqrt(FMath.Max((Float)0, 1 - sin2Max));
            Float sinB = inside ? 0 : FMath.Min((Float)1, rad * invD);

            Float cosX = cosW > cosO ? 1 : (cosW * cosO + sinW * sinO);
            Float sinX = cosW > cosO ? 0 : (sinW * cosO - cosW * sinO);
            Float cosP = cosX > cosB ? 1 : (cosX * cosB + sinX * sinB);
            if (cosP <= cosE)
                return 0;

            Float importance = FMath.Min(phi * cosP / d2, Float.MaxValue);
            if (hasNormal)
            {
                Float cosI = FMath.Abs(wix * n.x + wiy * n.y + wiz * n.z);
                Float sinI = SafeSqrt(1 - cosI * cosI);
                Float cosPi = cosI > cosB ? 1 : (cosI * cosB + sinI * sinB);
                importance *= cosPi;
            }
            return FMath.Max(importance, 0);
        }
    }

    // BVHLightSampler Private Members
    private readonly Light[] lights;
    private readonly Light[] infiniteLights;
    private Bounds3f allLightBounds = new();
    private readonly LightBVHNode[] nodes;
    private readonly PrecompSiblingPair[] interiorPairs;
    private readonly int minUid;
    private readonly ulong[]? bitTrailById;
    private readonly bool[]? hasTrail;
    internal int MaxDepth { get; private set; }
    private readonly Dictionary<Light, ulong>? lightToBitTrailFallback;
    private readonly Float pInfinite;
    private readonly Float oneMinusPInfinite;
    private readonly Float infiniteLightPMF;
    private readonly Float infinitePMFReturn;
    private readonly Vector3f halfDiagScale;

    // BVHLightSampler Method Definitions
    public BVHLightSampler(ReadOnlySpan<Light> lights)
    {
        this.lights = lights.ToArray();
        // Initialize _infiniteLights_ array and light BVH
        List<Light> infLights = [];
        List<(int, LightBounds)> bvhLights = [];
        int minId = int.MaxValue, maxId = int.MinValue;
        for (int i = 0; i < lights.Length; ++i)
        {
            // Store $i$th light in either _infiniteLights_ or _bvhLights_
            Light light = lights[i];
            LightBounds? lightBounds = light.Bounds();
            if (lightBounds is not LightBounds lb)
                infLights.Add(light);
            else if (lb.phi > 0)
            {
                bvhLights.Add((i, lb));
                allLightBounds = Union(allLightBounds, lb.bounds);
                int id = light.samplerUid;
                if (id < minId) minId = id;
                if (id > maxId) maxId = id;
            }
        }
        List<LightBVHNode> buildNodes = [];
        if (bvhLights.Count > 0)
        {
            long span = (long)maxId - minId + 1;
            if (span > 0 && span <= Math.Max((long)bvhLights.Count * 8, 65536))
            {
                minUid = minId;
                bitTrailById = new ulong[(int)span];
                hasTrail = new bool[(int)span];
            }
            else
                lightToBitTrailFallback = new Dictionary<Light, ulong>(bvhLights.Count, ReferenceEqualityComparer.Instance);
            buildBVH(buildNodes, CollectionsMarshal.AsSpan(bvhLights), 0, bvhLights.Count, 0, 0);
        }
        infiniteLights = [.. infLights];
        nodes = [.. buildNodes];

        int nInf = infiniteLights.Length;
        int totalGroups = nInf + (nodes.Length == 0 ? 0 : 1);
        pInfinite = totalGroups > 0 ? (Float)nInf / (Float)totalGroups : 0;
        oneMinusPInfinite = 1 - pInfinite;
        infiniteLightPMF = nInf > 0 ? pInfinite / nInf : 0;
        infinitePMFReturn = totalGroups > 0 ? (Float)1 / totalGroups : 0;
        halfDiagScale = (allLightBounds.pMax - allLightBounds.pMin) * ((Float)0.5 / (Float)65535);

        // Precompute decoded sibling constants for all interior nodes (exact upstream importance).
        if (nodes.Length > 1)
        {
            int[] nodeToTarget = new int[nodes.Length];
            int nInterior = 0;
            for (int i = 0; i < nodes.Length; ++i)
                nodeToTarget[i] = nodes[i].isLeaf ? ~(int)nodes[i].childOrLightIndex : nInterior++;

            PrecompSiblingPair[] pairs = new PrecompSiblingPair[nInterior];
            int pi = 0;
            for (int i = 0; i < nodes.Length; ++i)
            {
                if (nodes[i].isLeaf)
                    continue;
                int c0Idx = i + 1;
                int c1Idx = (int)nodes[i].childOrLightIndex;
                ref PrecompSiblingPair pair = ref pairs[pi++];
                nodes[c0Idx].lightBounds.DecodePrecomp(
                    halfDiagScale,
                    out pair.C0x, out pair.C0y, out pair.C0z, out pair.Rad2_0, out pair.Rad0,
                    out pair.W0x, out pair.W0y, out pair.W0z, out pair.CosO0, out pair.SinO0, out pair.CosE0,
                    out pair.Phi0, out bool ts0);
                nodes[c1Idx].lightBounds.DecodePrecomp(
                    halfDiagScale,
                    out pair.C1x, out pair.C1y, out pair.C1z, out pair.Rad2_1, out pair.Rad1,
                    out pair.W1x, out pair.W1y, out pair.W1z, out pair.CosO1, out pair.SinO1, out pair.CosE1,
                    out pair.Phi1, out bool ts1);
                pair.Child0Target = nodeToTarget[c0Idx];
                pair.Child1Target = nodeToTarget[c1Idx];
                pair.Flags = (ts0 ? 1u : 0u) | (ts1 ? 2u : 0u);
            }
            interiorPairs = pairs;
        }
        else
        {
            interiorPairs = [];
        }

        long trailBytes = bitTrailById != null ? bitTrailById.LongLength * (sizeof(ulong) + sizeof(bool))
            : (long)(lightToBitTrailFallback?.EnsureCapacity(0) ?? 0) * (IntPtr.Size + sizeof(ulong) + 3 * sizeof(int));
        lightBVHBytes.Add(nodes.LongLength * Unsafe.SizeOf<LightBVHNode>() +
                          interiorPairs.LongLength * Unsafe.SizeOf<PrecompSiblingPair>() + trailBytes +
                          (this.lights.LongLength + infiniteLights.LongLength) * IntPtr.Size);
    }

    // Scale both weights together if their sum overflows. Both traversal
    // directions must use exactly the same discrete distribution.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float WeightSum(ref Float a, ref Float b)
    {
        Float sum = a + b;
        if (Float.IsFinite(sum))
            return sum;
        a = FMath.Min(a, Float.MaxValue) * (Float)0.5;
        b = FMath.Min(b, Float.MaxValue) * (Float)0.5;
        return a + b;
    }

    public override bool TrySample(in LightSampleContext ctx, Float u, out SampledLight sampled)
    {
        if (u < pInfinite)
        {
            // Sample infinite lights with uniform probability
            u /= pInfinite;
            int index = Math.Min((int)(u * infiniteLights.Length), infiniteLights.Length - 1);
            sampled = new SampledLight(infiniteLights[index], infiniteLightPMF);
            return true;
        }
        else
        {
            // Traverse light BVH to sample light
            if (nodes.Length == 0)
            {
                sampled = default;
                return false;
            }
            // Declare common variables for light BVH traversal
            Point3f p = ctx.p();
            Normal3f n = ctx.ns;
            Vector3f pRel = p - allLightBounds.pMin;
            bool hasNormal = n != new Normal3f(0, 0, 0);
            if (nodes.Length == 1)
            {
                if (nodes[0].lightBounds.Importance(pRel, halfDiagScale, n, hasNormal) > 0)
                {
                    sampled = new SampledLight(lights[nodes[0].childOrLightIndex], oneMinusPInfinite);
                    return true;
                }
                sampled = default;
                return false;
            }
            u = FMath.Min((u - pInfinite) / oneMinusPInfinite, OneMinusEpsilon);
            int pairIndex = 0;
            Float pmf = oneMinusPInfinite;

            ref PrecompSiblingPair pairsBase = ref MemoryMarshal.GetArrayDataReference(interiorPairs);
            ref Light lightsBase = ref MemoryMarshal.GetArrayDataReference(lights);
            while (true)
            {
                ref readonly PrecompSiblingPair pair = ref Unsafe.Add(ref pairsBase, pairIndex);
                pair.Importance2(pRel, n, hasNormal, out Float c0, out Float c1);
                Float sum = WeightSum(ref c0, ref c1);
                if (!(sum > 0))
                {
                    sampled = default;
                    return false;
                }

                // Inline 2-way discrete sample matching SampleDiscrete([c0, c1], u)
                Float up = u * sum;
                if (up == sum)
                    up = NextFloatDown(up);
                int target;
                if (up < c0)
                {
                    pmf *= c0 / sum;
                    u = FMath.Min(up / c0, OneMinusEpsilon);
                    target = pair.Child0Target;
                }
                else
                {
                    pmf *= c1 / sum;
                    u = FMath.Min((up - c0) / c1, OneMinusEpsilon);
                    target = pair.Child1Target;
                }
                if (target < 0)
                {
                    sampled = new SampledLight(Unsafe.Add(ref lightsBase, ~target), pmf);
                    return true;
                }
                pairIndex = target;
            }
        }
    }

    public override SampledLight? Sample(in LightSampleContext ctx, Float u) =>
        TrySample(ctx, u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(in LightSampleContext ctx, Light light)
    {
        // Handle infinite _light_ PMF computation via O(1) dense lookup table
        ulong bitTrail;
        if (bitTrailById is not null)
        {
            uint off = (uint)(light.samplerUid - minUid);
            if (off >= (uint)bitTrailById.Length || !hasTrail![off])
                return infinitePMFReturn;
            bitTrail = bitTrailById[off];
        }
        else if (lightToBitTrailFallback is null || !lightToBitTrailFallback.TryGetValue(light, out bitTrail))
            return infinitePMFReturn;

        if (nodes.Length == 1)
        {
            DCHECK(ReferenceEquals(light, lights[nodes[0].childOrLightIndex]));
            return oneMinusPInfinite;
        }

        // Initialize local variables for BVH traversal for PMF computation
        Point3f p = ctx.p();
        Normal3f n = ctx.ns;
        Vector3f pRel = p - allLightBounds.pMin;
        bool hasNormal = n != new Normal3f(0, 0, 0);

        Float pmf = oneMinusPInfinite;
        int pairIndex = 0;

        // Compute light's PMF by walking down precomputed sibling pairs to the light
        ref PrecompSiblingPair pairsBase = ref MemoryMarshal.GetArrayDataReference(interiorPairs);
        while (true)
        {
            ref readonly PrecompSiblingPair pair = ref Unsafe.Add(ref pairsBase, pairIndex);
            pair.Importance2(pRel, n, hasNormal, out Float ci0, out Float ci1);
            Float sum = WeightSum(ref ci0, ref ci1);
            if (!(sum > 0)) return 0;
            bool takeRight = (bitTrail & 1) != 0;
            Float cib = takeRight ? ci1 : ci0;
            if (!(cib > 0)) return 0;
            pmf *= cib / sum;

            int target = takeRight ? pair.Child1Target : pair.Child0Target;
            if (target < 0)
            {
                DCHECK(ReferenceEquals(light, lights[~target]));
                return pmf;
            }
            pairIndex = target;
            bitTrail >>= 1;
        }
    }

    public override bool TrySample(Float u, out SampledLight sampled)
    {
        if (lights.Length == 0)
        {
            sampled = default;
            return false;
        }
        int lightIndex = Math.Min((int)(u * lights.Length), lights.Length - 1);
        sampled = new SampledLight(lights[lightIndex], (Float)1 / lights.Length);
        return true;
    }

    public override SampledLight? Sample(Float u) =>
        TrySample(u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(Light light)
    {
        if (lights.Length == 0)
            return 0;
        return (Float)1 / lights.Length;
    }

    public override string ToString() => $"[ BVHLightSampler nodes: [ {string.Join(", ", (IEnumerable<LightBVHNode>)nodes)} ] ]";

    // BVHLightSampler Private Methods
    private const int nBuckets = 12;

    private readonly struct BucketPredicate(Float minC, Float invExtent, int dim, int splitBucket)
        : IStdPredicate<(int, LightBounds)>
    {
        public bool Evaluate(in (int, LightBounds) l)
        {
            int b = (int)((l.Item2.Centroid()[dim] - minC) * invExtent);
            if (b >= nBuckets)
                b = nBuckets - 1;
            else if (b < 0)
                b = 0;
            return b <= splitBucket;
        }
    }

    private (int, LightBounds) buildBVH(List<LightBVHNode> buildNodes, Span<(int, LightBounds)> bvhLights,
                                        int start, int end, ulong bitTrail, int depth)
    {
        DCHECK_LT(start, end);
        // Initialize leaf node if only a single light remains
        if (end - start == 1)
        {
            MaxDepth = Math.Max(MaxDepth, depth);
            int leafIndex = buildNodes.Count;
            CompactLightBounds leafBounds = new(bvhLights[start].Item2, allLightBounds);
            int lightIndex = bvhLights[start].Item1;
            buildNodes.Add(LightBVHNode.MakeLeaf((uint)lightIndex, leafBounds));
            Light leafLight = lights[lightIndex];
            if (bitTrailById is not null)
            {
                int offset = leafLight.samplerUid - minUid;
                bitTrailById[offset] = bitTrail;
                hasTrail![offset] = true;
            }
            else
                lightToBitTrailFallback![leafLight] = bitTrail;
            return (leafIndex, bvhLights[start].Item2);
        }

        // Choose split dimension and position using modified SAH
        // Compute bounds and centroid bounds for lights
        Bounds3f bounds = new(), centroidBounds = new();
        for (int i = start; i < end; ++i)
        {
            ref readonly LightBounds lb = ref bvhLights[i].Item2;
            bounds = Union(bounds, lb.bounds);
            centroidBounds = Union(centroidBounds, lb.Centroid());
        }

        Float minCost = Infinity;
        int minCostSplitBucket = -1, minCostSplitDim = -1;
        Float minCostMinC = 0, minCostInvExtent = 0;
        Span<LightBounds> bucketLightBounds = stackalloc LightBounds[nBuckets];
        Span<LightBounds> prefixBounds = stackalloc LightBounds[nBuckets - 1];
        Span<LightBounds> suffixBounds = stackalloc LightBounds[nBuckets - 1];
        for (int dim = 0; dim < 3; ++dim)
        {
            // Compute minimum cost bucket for splitting along dimension _dim_
            Float minC = centroidBounds.pMin[dim];
            Float extent = centroidBounds.pMax[dim] - minC;
            if (extent == 0)
                continue;
            Float invExtent = (Float)nBuckets / extent;

            // Compute _LightBounds_ for each bucket
            bucketLightBounds.Fill(new LightBounds());
            for (int i = start; i < end; ++i)
            {
                Point3f pc = bvhLights[i].Item2.Centroid();
                int b = (int)((pc[dim] - minC) * invExtent);
                if (b >= nBuckets)
                    b = nBuckets - 1;
                else if (b < 0)
                    b = 0;
                bucketLightBounds[b] = Union(bucketLightBounds[b], bvhLights[i].Item2);
            }

            // O(N) prefix and suffix LightBounds unions across buckets
            prefixBounds[0] = bucketLightBounds[0];
            for (int i = 1; i < nBuckets - 1; ++i)
                prefixBounds[i] = Union(prefixBounds[i - 1], bucketLightBounds[i]);

            suffixBounds[nBuckets - 2] = bucketLightBounds[nBuckets - 1];
            for (int i = nBuckets - 3; i >= 1; --i)
                suffixBounds[i] = Union(bucketLightBounds[i + 1], suffixBounds[i + 1]);

            // Find light split that minimizes SAH metric (preserve exact upstream i = 1 start)
            for (int i = 1; i < nBuckets - 1; ++i)
            {
                Float splitCost = EvaluateCost(prefixBounds[i], bounds, dim) +
                                  EvaluateCost(suffixBounds[i], bounds, dim);
                if (splitCost > 0 && splitCost < minCost)
                {
                    minCost = splitCost;
                    minCostSplitBucket = i;
                    minCostSplitDim = dim;
                    minCostMinC = minC;
                    minCostInvExtent = invExtent;
                }
            }
        }

        // Partition lights according to chosen split
        int mid;
        if (minCostSplitDim == -1)
            mid = (start + end) / 2;
        else
        {
            mid = start + StdPartition(bvhLights[start..end],
                                       new BucketPredicate(minCostMinC, minCostInvExtent, minCostSplitDim, minCostSplitBucket));
            if (mid == start || mid == end)
                mid = (start + end) / 2;
            DCHECK(mid > start && mid < end);
        }

        // Allocate interior _LightBVHNode_ and recursively initialize children
        int nodeIndex = buildNodes.Count;
        buildNodes.Add(new LightBVHNode());
        CHECK_LT(depth, 64);
        (int, LightBounds) child0 = buildBVH(buildNodes, bvhLights, start, mid, bitTrail, depth + 1);
        DCHECK_EQ(nodeIndex + 1, child0.Item1);
        (int, LightBounds) child1 = buildBVH(buildNodes, bvhLights, mid, end, bitTrail | (1UL << depth), depth + 1);

        // Initialize interior node and return node index and bounds
        LightBounds lbu = Union(child0.Item2, child1.Item2);
        CompactLightBounds cb = new(lbu, allLightBounds);
        buildNodes[nodeIndex] = LightBVHNode.MakeInterior((uint)child1.Item1, cb);
        return (nodeIndex, lbu);
    }

    private static Float EvaluateCost(in LightBounds b, in Bounds3f bounds, int dim)
    {
        // Evaluate direction bounds measure for _LightBounds_
        Float theta_o = FMath.Acos(b.cosTheta_o), theta_e = FMath.Acos(b.cosTheta_e);
        Float theta_w = FMath.Min(theta_o + theta_e, Pi);
        Float sinTheta_o = SafeSqrt(1 - Sqr(b.cosTheta_o));
        Float M_omega = 2 * Pi * (1 - b.cosTheta_o) +
                        Pi / 2 * (2 * theta_w * sinTheta_o - FMath.Cos(theta_o - 2 * theta_w) -
                                  2 * theta_o * sinTheta_o + b.cosTheta_o);

        // Return complete cost estimate for _LightBounds_
        Float Kr = MaxComponentValue(bounds.Diagonal()) / bounds.Diagonal()[dim];
        return b.phi * M_omega * Kr * b.bounds.SurfaceArea();
    }
}

// ExhaustiveLightSampler Definition
public sealed class ExhaustiveLightSampler : LightSampler
{
    private readonly Light[] lights;
    private readonly List<Light> boundedLights = [], infiniteLights = [];
    private readonly List<LightBounds> lightBounds = [];
    private readonly Dictionary<Light, int> lightToBoundedIndex = new(ReferenceEqualityComparer.Instance);

    // ExhaustiveLightSampler Method Definitions
    public ExhaustiveLightSampler(ReadOnlySpan<Light> lights)
    {
        this.lights = lights.ToArray();
        foreach (Light light in lights)
        {
            if (light.Bounds() is LightBounds lb)
            {
                lightToBoundedIndex[light] = boundedLights.Count;
                lightBounds.Add(lb);
                boundedLights.Add(light);
            }
            else
                infiniteLights.Add(light);
        }
    }

    public override bool TrySample(in LightSampleContext ctx, Float u, out SampledLight sampled)
    {
        Float pInfinite = (Float)infiniteLights.Count / (Float)(infiniteLights.Count + (lightBounds.Count > 0 ? 1 : 0));

        // Note: shared with BVH light sampler...
        if (u < pInfinite)
        {
            u /= pInfinite;
            int index = Math.Min((int)(u * infiniteLights.Count), infiniteLights.Count - 1);
            Float pdf = pInfinite * 1f / infiniteLights.Count;
            sampled = new SampledLight(infiniteLights[index], pdf);
            return true;
        }
        else
        {
            u = FMath.Min((u - pInfinite) / (1 - pInfinite), OneMinusEpsilon);

            ulong seed = MixBits(FloatToBits(u));
            WeightedReservoirSampler<Light> wrs = new(seed);

            for (int i = 0; i < boundedLights.Count; ++i)
                wrs.Add(boundedLights[i], lightBounds[i].Importance(ctx.p(), ctx.n));

            if (!wrs.HasSample())
            {
                sampled = default;
                return false;
            }

            Float pdf = (1f - pInfinite) * wrs.SampleProbability();
            sampled = new SampledLight(wrs.GetSample(), pdf);
            return true;
        }
    }

    public override SampledLight? Sample(in LightSampleContext ctx, Float u) =>
        TrySample(ctx, u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(in LightSampleContext ctx, Light light)
    {
        if (!lightToBoundedIndex.ContainsKey(light))
            return 1f / (infiniteLights.Count + (lightBounds.Count > 0 ? 1 : 0));

        Float importanceSum = 0;
        Float lightImportance = 0;
        for (int i = 0; i < boundedLights.Count; ++i)
        {
            Float importance = lightBounds[i].Importance(ctx.p(), ctx.n);
            importanceSum += importance;
            if (ReferenceEquals(light, boundedLights[i]))
                lightImportance = importance;
        }
        Float pInfinite = (Float)infiniteLights.Count / (Float)(infiniteLights.Count + (lightBounds.Count > 0 ? 1 : 0));
        // (pbrt computes this in double.)
        Float pdf = (Float)(lightImportance / importanceSum * (1.0 - pInfinite));
        return pdf;
    }

    public override bool TrySample(Float u, out SampledLight sampled)
    {
        if (lights.Length == 0)
        {
            sampled = default;
            return false;
        }

        int lightIndex = Math.Min((int)(u * lights.Length), lights.Length - 1);
        sampled = new SampledLight(lights[lightIndex], 1f / lights.Length);
        return true;
    }

    public override SampledLight? Sample(Float u) =>
        TrySample(u, out SampledLight sampled) ? sampled : null;

    public override Float PMF(Light light)
    {
        if (lights.Length == 0)
            return 0;
        return 1f / lights.Length;
    }

    public override string ToString() =>
        $"[ ExhaustiveLightSampler lightBounds: [ {string.Join(", ", lightBounds)} ]]";
}

public abstract partial class LightSampler
{
    public virtual bool TrySample(in LightSampleContext ctx, Float u, out SampledLight sampled)
    {
        SampledLight? s = Sample(ctx, u);
        if (s.HasValue)
        {
            sampled = s.GetValueOrDefault();
            return true;
        }
        sampled = default;
        return false;
    }

    public virtual bool TrySample(Float u, out SampledLight sampled)
    {
        SampledLight? s = Sample(u);
        if (s.HasValue)
        {
            sampled = s.GetValueOrDefault();
            return true;
        }
        sampled = default;
        return false;
    }

    public static LightSampler Create(string name, ReadOnlySpan<Light> lights)
    {
        if (name == "uniform")
            return new UniformLightSampler(lights);
        else if (name == "power")
            return new PowerLightSampler(lights);
        else if (name == "bvh")
            return new BVHLightSampler(lights);
        else if (name == "exhaustive")
            return new ExhaustiveLightSampler(lights);
        else
        {
            Error($"Light sample distribution type \"{name}\" unknown. Using \"bvh\".");
            return new BVHLightSampler(lights);
        }
    }
}
