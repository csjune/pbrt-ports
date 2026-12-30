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
    public readonly Float CosTheta_o() => 2 * (QCosTheta_o / 32767f) - 1;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float CosTheta_e() => 2 * (QCosTheta_e / 32767f) - 1;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Bounds3f Bounds(in Bounds3f allb) =>
        new(new Point3f(Lerp(qb00 / 65535f, allb.pMin.x, allb.pMax.x),
                        Lerp(qb01 / 65535f, allb.pMin.y, allb.pMax.y),
                        Lerp(qb02 / 65535f, allb.pMin.z, allb.pMax.z)),
            new Point3f(Lerp(qb10 / 65535f, allb.pMin.x, allb.pMax.x),
                        Lerp(qb11 / 65535f, allb.pMin.y, allb.pMax.y),
                        Lerp(qb12 / 65535f, allb.pMin.z, allb.pMax.z)));

    internal readonly LightBounds.ImportanceData Decode(in Bounds3f allb) =>
        new(Bounds(allb), (Vector3f)w, phi, CosTheta_o(), CosTheta_e(), TwoSided());

    public readonly Float Importance(Point3f p, Normal3f n, in Bounds3f allb) =>
        Decode(allb).Importance(p, n, n != default);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static void Importance2(in LightBounds.ImportanceData a, in LightBounds.ImportanceData b,
                                     Point3f p, Normal3f n, bool hasNormal, out Float imp0, out Float imp1)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Vector128.IsHardwareAccelerated)
        {
            // Batch square roots without replacing division by a reciprocal.
            // The cone sines are derived from the rounded cosines just as in
            // BoundSubtendedDirections, even for very distant point lights.
            Vector3f d0 = p - a.center, d1 = p - b.center;
            Float d20 = LengthSquared(d0), d21 = LengthSquared(d1);
            var distances = Vector128.Sqrt(Vector128.Create(d20, d21, 1f, 1f));
            Vector3f wi0 = d20 > 0 ? d0 / distances[0] : default;
            Vector3f wi1 = d21 > 0 ? d1 / distances[1] : default;
            Float cosW0 = a.CosW(wi0), cosW1 = b.CosW(wi1);
            bool inside0 = d20 < a.radius2, inside1 = d21 < b.radius2;
            Float sin2Max0 = inside0 || d20 == 0 ? 0 : a.radius2 / d20;
            Float sin2Max1 = inside1 || d21 == 0 ? 0 : b.radius2 / d21;
            var roots = Vector128.Sqrt(Vector128.Max(Vector128<float>.Zero,
                Vector128.Create(1 - Sqr(cosW0), 1 - Sqr(cosW1), 1 - sin2Max0, 1 - sin2Max1)));
            Float cosB0 = inside0 ? -1 : roots[2], cosB1 = inside1 ? -1 : roots[3];
            Float cosI0 = hasNormal ? AbsDot(wi0, n) : 1, cosI1 = hasNormal ? AbsDot(wi1, n) : 1;
            var sines = Vector128.Sqrt(Vector128.Max(Vector128<float>.Zero,
                Vector128.Create(1 - Sqr(cosB0), 1 - Sqr(cosB1), 1 - Sqr(cosI0), 1 - Sqr(cosI1))));
            imp0 = a.Evaluate(d20, cosW0, roots[0], cosB0, sines[0], cosI0, sines[2]);
            imp1 = b.Evaluate(d21, cosW1, roots[1], cosB1, sines[1], cosI1, sines[3]);
            return;
        }
#endif
        imp0 = a.Importance(p, n, hasNormal);
        imp1 = b.Importance(p, n, hasNormal);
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

    // Decode both siblings once and keep their data contiguous for traversal.
    private struct PrecompSiblingPair
    {
        public LightBounds.ImportanceData child0, child1;
        public int Child0Target, Child1Target; // >= 0: next interiorPairs index; < 0: ~lightIndex

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly void Importance2(Point3f p, Normal3f n, bool hasNormal, out Float imp0, out Float imp1) =>
            CompactLightBounds.Importance2(child0, child1, p, n, hasNormal, out imp0, out imp1);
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
                pair.child0 = nodes[c0Idx].lightBounds.Decode(allLightBounds);
                pair.child1 = nodes[c1Idx].lightBounds.Decode(allLightBounds);
                pair.Child0Target = nodeToTarget[c0Idx];
                pair.Child1Target = nodeToTarget[c1Idx];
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
            bool hasNormal = n != new Normal3f(0, 0, 0);
            if (nodes.Length == 1)
            {
                if (nodes[0].lightBounds.Importance(p, n, allLightBounds) > 0)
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
                pair.Importance2(p, n, hasNormal, out Float c0, out Float c1);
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

    // A bounded light with zero power also has no bit trail. Only unbounded
    // lights receive a share of the infinite-light group.
    private Float MissingTrailProbability(Light light) =>
        light.Type() is LightType.Infinite or LightType.DeltaDirection ? infiniteLightPMF : 0;

    public override Float PMF(in LightSampleContext ctx, Light light)
    {
        // Handle infinite _light_ PMF computation via O(1) dense lookup table
        ulong bitTrail;
        if (bitTrailById is not null)
        {
            uint off = (uint)(light.samplerUid - minUid);
            if (off >= (uint)bitTrailById.Length || !hasTrail![off])
                return MissingTrailProbability(light);
            bitTrail = bitTrailById[off];
        }
        else if (lightToBitTrailFallback is null || !lightToBitTrailFallback.TryGetValue(light, out bitTrail))
            return MissingTrailProbability(light);

        if (nodes.Length == 1)
        {
            DCHECK(ReferenceEquals(light, lights[nodes[0].childOrLightIndex]));
            // A single leaf has no parent to reject a zero-importance sample.
            return nodes[0].lightBounds.Importance(ctx.p(), ctx.ns, allLightBounds) > 0
                ? oneMinusPInfinite : 0;
        }

        // Initialize local variables for BVH traversal for PMF computation
        Point3f p = ctx.p();
        Normal3f n = ctx.ns;
        bool hasNormal = n != new Normal3f(0, 0, 0);

        Float pmf = oneMinusPInfinite;
        int pairIndex = 0;

        // Compute light's PMF by walking down precomputed sibling pairs to the light
        ref PrecompSiblingPair pairsBase = ref MemoryMarshal.GetArrayDataReference(interiorPairs);
        while (true)
        {
            ref readonly PrecompSiblingPair pair = ref Unsafe.Add(ref pairsBase, pairIndex);
            pair.Importance2(p, n, hasNormal, out Float ci0, out Float ci1);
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

    public override string ToString() => $"[ BVHLightSampler nodes: [ {string.Join(", ", (IEnumerable<LightBVHNode>)nodes)} ] ]";

    // BVHLightSampler Private Methods
    private const int nBuckets = 12;

    private readonly struct BucketPredicate(Float minC, Float extent, int dim, int splitBucket)
        : IStdPredicate<(int, LightBounds)>
    {
        public bool Evaluate(in (int, LightBounds) l)
        {
            int b = (int)(nBuckets * ((l.Item2.Centroid()[dim] - minC) / extent));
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
        Float minCostMinC = 0, minCostExtent = 0;
        Span<LightBounds> bucketLightBounds = stackalloc LightBounds[nBuckets];
        for (int dim = 0; dim < 3; ++dim)
        {
            // Compute minimum cost bucket for splitting along dimension _dim_
            Float minC = centroidBounds.pMin[dim];
            Float extent = centroidBounds.pMax[dim] - minC;
            if (extent == 0)
                continue;

            // Compute _LightBounds_ for each bucket
            bucketLightBounds.Fill(new LightBounds());
            for (int i = start; i < end; ++i)
            {
                Point3f pc = bvhLights[i].Item2.Centroid();
                int b = (int)(nBuckets * ((pc[dim] - minC) / extent));
                if (b >= nBuckets)
                    b = nBuckets - 1;
                else if (b < 0)
                    b = 0;
                bucketLightBounds[b] = Union(bucketLightBounds[b], bvhLights[i].Item2);
            }

            // Cone union is order dependent. Grow both sides in increasing
            // bucket order, and skip the first split as in the reference.
            LightBounds below = bucketLightBounds[0];
            for (int i = 1; i < nBuckets - 1; ++i)
            {
                below = Union(below, bucketLightBounds[i]);
                LightBounds above = new();
                for (int j = i + 1; j < nBuckets; ++j)
                    above = Union(above, bucketLightBounds[j]);
                Float splitCost = EvaluateCost(below, bounds, dim) + EvaluateCost(above, bounds, dim);
                if (splitCost > 0 && splitCost < minCost)
                {
                    minCost = splitCost;
                    minCostSplitBucket = i;
                    minCostSplitDim = dim;
                    minCostMinC = minC;
                    minCostExtent = extent;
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
                                       new BucketPredicate(minCostMinC, minCostExtent, minCostSplitDim, minCostSplitBucket));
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
        int groups = infiniteLights.Count + (lightBounds.Count > 0 ? 1 : 0);
        if (groups == 0)
        {
            sampled = default;
            return false;
        }
        Float pInfinite = (Float)infiniteLights.Count / groups;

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
        int groups = infiniteLights.Count + (lightBounds.Count > 0 ? 1 : 0);
        if (groups == 0)
            return 0;
        Float pInfinite = (Float)infiniteLights.Count / groups;
        if (!lightToBoundedIndex.ContainsKey(light))
            return infiniteLights.Count > 0 ? pInfinite / infiniteLights.Count : 0;

        Float importanceSum = 0;
        Float lightImportance = 0;
        for (int i = 0; i < boundedLights.Count; ++i)
        {
            Float importance = lightBounds[i].Importance(ctx.p(), ctx.n);
            importanceSum += importance;
            if (ReferenceEquals(light, boundedLights[i]))
                lightImportance = importance;
        }
        // A zero-weight reservoir has no sample, even if the infinite group is active.
        if (!(importanceSum > 0))
            return 0;
        return (Float)(lightImportance / importanceSum * (1.0 - pInfinite));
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
