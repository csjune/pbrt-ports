// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/media.h and media.cpp
//
// The majorant iterators are classes that SampleRay() allocates. pbrt's
// templated SampleT_maj() calls the medium through the Medium interface;
// its callback gets the RNG as a ref parameter since C# lambdas can't
// capture the caller's ref RNG.
// NanoVDBMedium uses the NanoVDB port in Util/NanoVDB.cs.

using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;

namespace Pbrt;

// Result of fused achromatic NanoVDB delta tracking (matches VolPathIntegrator).
public enum MediumTrackingResult : int
{
    Escaped = 0,
    Scattered = 1,
    Absorbed = 2,
}

// HGPhaseFunction Definition
public sealed class HGPhaseFunction : PhaseFunction
{
    // HGPhaseFunction Private Members
    private readonly Float g;

    // HGPhaseFunction Public Methods
    public HGPhaseFunction(Float g) => this.g = g;

    public Float G => g;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override Float p(Vector3f wo, Vector3f wi) => HenyeyGreenstein(Dot(wo, wi), g);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override PhaseFunctionSample? Sample_p(Vector3f wo, Point2f u)
    {
        Vector3f wi = SampleHenyeyGreensteinFast(wo, g, u, out Float pdf);
        return new PhaseFunctionSample(pdf, wi, pdf);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override Float PDF(Vector3f wo, Vector3f wi) => p(wo, wi);

    public static string Name() => "Henyey-Greenstein";

    public override string ToString() => $"[ HGPhaseFunction g: {FloatToString(g)} ]";
}

// MediumProperties Definition
public struct MediumProperties(SampledSpectrum sigma_a, SampledSpectrum sigma_s, PhaseFunction phase,
                               SampledSpectrum Le)
{
    public SampledSpectrum sigma_a = sigma_a, sigma_s = sigma_s;
    public PhaseFunction phase = phase;
    public SampledSpectrum Le = Le;
}

// HomogeneousMajorantIterator Definition
public struct HomogeneousMajorantIterator
{
    private readonly RayMajorantSegment seg;
    private bool active;

    // HomogeneousMajorantIterator Public Methods
    public HomogeneousMajorantIterator() => active = false;

    public HomogeneousMajorantIterator(Float tMin, Float tMax, SampledSpectrum sigma_maj)
    {
        seg = new RayMajorantSegment(tMin, tMax, sigma_maj);
        active = true;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public RayMajorantSegment? Next()
    {
        if (!active)
            return null;
        active = false;
        return seg;
    }

    public override readonly string ToString() =>
        $"[ HomogeneousMajorantIterator seg: {seg} called: {(!active ? "true" : "false")} ]";
}

// MajorantGrid Definition
public sealed class MajorantGrid
{
    // MajorantGrid Public Members
    public Bounds3f bounds;
    public readonly Float[] voxels;
    public readonly Point3i res;

    // MajorantGrid Public Methods
    public MajorantGrid(Bounds3f bounds, Point3i res)
    {
        this.bounds = bounds;
        voxels = new Float[res.x * res.y * res.z];
        this.res = res;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float Lookup(int x, int y, int z)
    {
        DCHECK(x >= 0 && x < res.x && y >= 0 && y < res.y && z >= 0 && z < res.z);
        return Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(voxels), x + res.x * (y + res.y * z));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public void Set(int x, int y, int z, Float v)
    {
        DCHECK(x >= 0 && x < res.x && y >= 0 && y < res.y && z >= 0 && z < res.z);
        voxels[x + res.x * (y + res.y * z)] = v;
    }

    public Bounds3f VoxelBounds(int x, int y, int z)
    {
        Point3f p0 = new((Float)x / res.x, (Float)y / res.y, (Float)z / res.z);
        Point3f p1 = new((Float)(x + 1) / res.x, (Float)(y + 1) / res.y, (Float)(z + 1) / res.z);
        return new Bounds3f(p0, p1);
    }
}

// DDAMajorantIterator Definition
public struct DDAMajorantIterator
{
    // DDAMajorantIterator Private Members
    private readonly SampledSpectrum sigma_t;
    private Float tMin, tMax;
    private readonly Float[]? voxels;
    private readonly int resX, resY;
    private Float nextX, nextY, nextZ;
    private readonly Float deltaX, deltaY, deltaZ;
    private readonly int stepX, stepY, stepZ;
    private readonly int limitX, limitY, limitZ;
    private int voxX, voxY, voxZ;

    // Unrolled slab intersection matching Bounds3f.IntersectP without indexer switches.
    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal static bool IntersectBoundsFast(in Bounds3f b, Point3f o, Vector3f d, Float tMax,
                                             out Float hitt0, out Float hitt1)
    {
        Float t0 = 0, t1 = tMax;
        Float robust = 1 + 2 * Gamma(3);

        if (!ClipAxis(b.pMin.x, b.pMax.x, o.x, d.x, robust, ref t0, ref t1) ||
            !ClipAxis(b.pMin.y, b.pMax.y, o.y, d.y, robust, ref t0, ref t1) ||
            !ClipAxis(b.pMin.z, b.pMax.z, o.z, d.z, robust, ref t0, ref t1))
        {
            hitt0 = hitt1 = 0;
            return false;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        static bool ClipAxis(Float min, Float max, Float origin, Float direction, Float pad,
                             ref Float near, ref Float far)
        {
            if (direction == 0)
                return origin >= min && origin <= max;
            Float inv = 1 / direction;
            Float a = (min - origin) * inv, b = (max - origin) * inv;
            if (a > b) (a, b) = (b, a);
            b *= pad;
            near = a > near ? a : near;
            far = b < far ? b : far;
            return near <= far;
        }

        hitt0 = t0;
        hitt1 = t1;
        return true;
    }

    // DDAMajorantIterator Public Methods
    public DDAMajorantIterator()
    {
        tMin = Infinity;
        tMax = -Infinity;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public DDAMajorantIterator(Ray ray, Float tMin, Float tMax, MajorantGrid grid, SampledSpectrum sigma_t)
    {
        this.tMin = tMin;
        this.tMax = tMax;
        this.sigma_t = sigma_t;
        voxels = grid.voxels;
        int rx = grid.res.x, ry = grid.res.y, rz = grid.res.z;
        resX = rx;
        resY = ry;

        // Set up 3D DDA for ray through the majorant grid
        Bounds3f b = grid.bounds;
        Float diagX = b.pMax.x - b.pMin.x;
        Float diagY = b.pMax.y - b.pMin.y;
        Float diagZ = b.pMax.z - b.pMin.z;

        Float roX = b.pMax.x > b.pMin.x ? (ray.o.x - b.pMin.x) / diagX : (ray.o.x - b.pMin.x);
        Float roY = b.pMax.y > b.pMin.y ? (ray.o.y - b.pMin.y) / diagY : (ray.o.y - b.pMin.y);
        Float roZ = b.pMax.z > b.pMin.z ? (ray.o.z - b.pMin.z) / diagZ : (ray.o.z - b.pMin.z);

        Float rdX = ray.d.x / diagX;
        Float rdY = ray.d.y / diagY;
        Float rdZ = ray.d.z / diagZ;

        Float giX = FMA(tMin, rdX, roX);
        Float giY = FMA(tMin, rdY, roY);
        Float giZ = FMA(tMin, rdZ, roZ);

        // X axis
        voxX = (int)Clamp(giX * rx, (Float)0, (Float)(rx - 1));
        if (rdX > 0)
        {
            deltaX = 1 / (rdX * rx);
            nextX = tMin + ((Float)(voxX + 1) / rx - giX) / rdX;
            stepX = 1;
            limitX = rx;
        }
        else if (rdX < 0)
        {
            deltaX = 1 / (-rdX * rx);
            nextX = tMin + ((Float)voxX / rx - giX) / rdX;
            stepX = -1;
            limitX = -1;
        }
        else
        {
            deltaX = Infinity;
            nextX = Infinity;
            stepX = 1;
            limitX = rx;
        }

        // Y axis
        voxY = (int)Clamp(giY * ry, (Float)0, (Float)(ry - 1));
        if (rdY > 0)
        {
            deltaY = 1 / (rdY * ry);
            nextY = tMin + ((Float)(voxY + 1) / ry - giY) / rdY;
            stepY = 1;
            limitY = ry;
        }
        else if (rdY < 0)
        {
            deltaY = 1 / (-rdY * ry);
            nextY = tMin + ((Float)voxY / ry - giY) / rdY;
            stepY = -1;
            limitY = -1;
        }
        else
        {
            deltaY = Infinity;
            nextY = Infinity;
            stepY = 1;
            limitY = ry;
        }

        // Z axis
        voxZ = (int)Clamp(giZ * rz, (Float)0, (Float)(rz - 1));
        if (rdZ > 0)
        {
            deltaZ = 1 / (rdZ * rz);
            nextZ = tMin + ((Float)(voxZ + 1) / rz - giZ) / rdZ;
            stepZ = 1;
            limitZ = rz;
        }
        else if (rdZ < 0)
        {
            deltaZ = 1 / (-rdZ * rz);
            nextZ = tMin + ((Float)voxZ / rz - giZ) / rdZ;
            stepZ = -1;
            limitZ = -1;
        }
        else
        {
            deltaZ = Infinity;
            nextZ = Infinity;
            stepZ = 1;
            limitZ = rz;
        }
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public RayMajorantSegment? Next()
    {
        if (tMin >= tMax)
            return null;

        Float curTMin = tMin;
        Float majDensity = Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(voxels!),
                                      voxX + resX * (voxY + resY * voxZ));
        Float tVoxelExit;

        // Exact tie-breaking equivalent to pbrt's cmpToAxis[bits].
        if (nextX < nextY)
        {
            if (nextX < nextZ)
            {
                tVoxelExit = FMath.Min(tMax, nextX);
                tMin = nextX > tMax ? tMax : tVoxelExit;
                voxX += stepX;
                if (voxX == limitX)
                    tMin = tMax;
                nextX += deltaX;
            }
            else
            {
                tVoxelExit = FMath.Min(tMax, nextZ);
                tMin = nextZ > tMax ? tMax : tVoxelExit;
                voxZ += stepZ;
                if (voxZ == limitZ)
                    tMin = tMax;
                nextZ += deltaZ;
            }
        }
        else
        {
            if (nextY < nextZ)
            {
                tVoxelExit = FMath.Min(tMax, nextY);
                tMin = nextY > tMax ? tMax : tVoxelExit;
                voxY += stepY;
                if (voxY == limitY)
                    tMin = tMax;
                nextY += deltaY;
            }
            else
            {
                tVoxelExit = FMath.Min(tMax, nextZ);
                tMin = nextZ > tMax ? tMax : tVoxelExit;
                voxZ += stepZ;
                if (voxZ == limitZ)
                    tMin = tMax;
                nextZ += deltaZ;
            }
        }

        return new RayMajorantSegment(curTMin, tVoxelExit, sigma_t * majDensity);
    }

    public override readonly string ToString() =>
        $"[ DDAMajorantIterator tMin: {FloatToString(tMin)} tMax: {FloatToString(tMax)} sigma_t: {sigma_t} " +
        $"nextCrossingT: [ {FloatToString(nextX)} {FloatToString(nextY)} {FloatToString(nextZ)} ] " +
        $"deltaT: [ {FloatToString(deltaX)} {FloatToString(deltaY)} {FloatToString(deltaZ)} ] " +
        $"step: [ {stepX} {stepY} {stepZ} ] " +
        $"voxelLimit: [ {limitX} {limitY} {limitZ} ] voxel: [ {voxX} {voxY} {voxZ} ] ]";
}

// HomogeneousMedium Definition
public sealed class HomogeneousMedium : Medium
{
    // HomogeneousMedium Private Data
    private readonly DenselySampledSpectrum sigma_a_spec, sigma_s_spec, Le_spec;
    private readonly HGPhaseFunction phase;

    // HomogeneousMedium Public Methods
    public HomogeneousMedium(Spectrum sigma_a, Spectrum sigma_s, Float sigmaScale, Spectrum Le, Float LeScale,
                             Float g)
    {
        sigma_a_spec = new DenselySampledSpectrum(sigma_a);
        sigma_s_spec = new DenselySampledSpectrum(sigma_s);
        Le_spec = new DenselySampledSpectrum(Le);
        phase = new HGPhaseFunction(g);
        sigma_a_spec.Scale(sigmaScale);
        sigma_s_spec.Scale(sigmaScale);
        Le_spec.Scale(LeScale);
    }

    // HomogeneousMedium Method Definitions
    public static HomogeneousMedium Create(ParameterDictionary parameters, FileLoc? loc)
    {
        Spectrum? sig_a = null, sig_s = null;
        string preset = parameters.GetOneString("preset", "");
        if (preset.Length > 0)
        {
            if (!GetMediumScatteringProperties(preset, out sig_a, out sig_s))
                Warning(loc, $"Material preset \"{preset}\" not found.");
        }
        if (sig_a == null)
            sig_a = parameters.GetOneSpectrum("sigma_a", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);
        if (sig_s == null)
            sig_s = parameters.GetOneSpectrum("sigma_s", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);

        Spectrum? Le = parameters.GetOneSpectrum("Le", null, SpectrumType.Illuminant);
        Float LeScale = parameters.GetOneFloat("Lescale", 1f);
        if (Le == null || Le.MaxValue() == 0)
            Le = new ConstantSpectrum(0f);
        else
            LeScale /= SpectrumToPhotometric(Le);

        Float sigmaScale = parameters.GetOneFloat("scale", 1f);
        Float g = parameters.GetOneFloat("g", 0.0f);

        return new HomogeneousMedium(sig_a, sig_s, sigmaScale, Le, LeScale, g);
    }

    public override bool IsEmissive() => Le_spec.MaxValue() > 0;

    public override MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda)
    {
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);
        SampledSpectrum Le = Le_spec.Sample(lambda);
        return new MediumProperties(sigma_a, sigma_s, phase, Le);
    }

    public override RayMajorantIterator SampleRay(Ray ray, Float tMax, in SampledWavelengths lambda)
    {
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);
        return new HomogeneousMajorantIterator(0, tMax, sigma_a + sigma_s);
    }

    public override string ToString() =>
        $"[ Homogeneous medium sigma_a_spec: {sigma_a_spec} sigma_s_spec: {sigma_s_spec} Le_spec: {Le_spec} " +
        $"phase: {phase} ]";
}

// GridMedium Definition
public sealed class GridMedium : Medium
{
    internal static readonly StatMemoryCounter volumeGridBytes = new("Memory/Volume grids");

    // GridMedium Private Members
    private readonly Bounds3f bounds;
    private readonly Transform renderFromMedium;
    private readonly DenselySampledSpectrum sigma_a_spec, sigma_s_spec;
    private readonly SampledGrid<Float> densityGrid;
    private readonly HGPhaseFunction phase;
    private readonly SampledGrid<Float>? temperatureGrid;
    private readonly DenselySampledSpectrum Le_spec;
    private readonly SampledGrid<Float> LeScale;
    private readonly bool isEmissive;
    private readonly Float temperatureScale, temperatureOffset;
    private readonly MajorantGrid majorantGrid;

    // GridMedium Method Definitions
    public GridMedium(Bounds3f bounds, Transform renderFromMedium, Spectrum sigma_a, Spectrum sigma_s,
                      Float sigmaScale, Float g, SampledGrid<Float> d, SampledGrid<Float>? temperature,
                      Float temperatureScale, Float temperatureOffset, Spectrum Le, SampledGrid<Float> LeGrid)
    {
        this.bounds = bounds;
        this.renderFromMedium = renderFromMedium;
        sigma_a_spec = new DenselySampledSpectrum(sigma_a);
        sigma_s_spec = new DenselySampledSpectrum(sigma_s);
        densityGrid = d;
        phase = new HGPhaseFunction(g);
        temperatureGrid = temperature;
        this.temperatureScale = temperatureScale;
        this.temperatureOffset = temperatureOffset;
        Le_spec = new DenselySampledSpectrum(Le);
        LeScale = LeGrid;
        majorantGrid = new MajorantGrid(bounds, new Point3i(16, 16, 16));
        sigma_a_spec.Scale(sigmaScale);
        sigma_s_spec.Scale(sigmaScale);

        // (sizeof(Float) values)
        volumeGridBytes.Add(LeScale.Values.Length * sizeof(Float));
        volumeGridBytes.Add(densityGrid.Values.Length * sizeof(Float));
        if (temperatureGrid != null)
            volumeGridBytes.Add(temperatureGrid.Values.Length * sizeof(Float));

        isEmissive = temperatureGrid != null || Le_spec.MaxValue() > 0;

        // Initialize _majorantGrid_ for _GridMedium_
        for (int z = 0; z < majorantGrid.res.z; ++z)
            for (int y = 0; y < majorantGrid.res.y; ++y)
                for (int x = 0; x < majorantGrid.res.x; ++x)
                {
                    Bounds3f vb = majorantGrid.VoxelBounds(x, y, z);
                    majorantGrid.Set(x, y, z, densityGrid.MaxValue(vb, v => v));
                }
    }

    public static GridMedium Create(ParameterDictionary parameters, Transform renderFromMedium, FileLoc? loc)
    {
        List<Float> density = parameters.GetFloatArray("density");
        List<Float> temperature = parameters.GetFloatArray("temperature");

        if (density.Count == 0)
            ErrorExit(loc, "No \"density\" value provided for grid medium.");
        int nDensity = density.Count;

        if (temperature.Count > 0)
            if (nDensity != temperature.Count)
                ErrorExit(loc, $"Different number of samples ({nDensity} vs {temperature.Count}) provided for " +
                               "\"density\" and \"temperature\".");

        int nx = parameters.GetOneInt("nx", 1);
        int ny = parameters.GetOneInt("ny", 1);
        int nz = parameters.GetOneInt("nz", 1);
        if (nDensity != nx * ny * nz)
            ErrorExit(loc, $"Grid medium has {nDensity} density values; expected nx*ny*nz = {nx * ny * nz}");

        // Create Density Grid
        SampledGrid<Float> densityGrid = new(density.ToArray(), nx, ny, nz);

        SampledGrid<Float>? temperatureGrid = null;
        if (temperature.Count > 0)
            temperatureGrid = new SampledGrid<Float>(temperature.ToArray(), nx, ny, nz);

        Spectrum? Le = parameters.GetOneSpectrum("Le", null, SpectrumType.Illuminant);

        if (Le != null && temperature.Count > 0)
            ErrorExit(loc, "Both \"Le\" and \"temperature\" values were provided.");

        Float LeNorm = 1;
        if (Le == null || Le.MaxValue() == 0)
            Le = new ConstantSpectrum(0f);
        else
            LeNorm = 1 / SpectrumToPhotometric(Le);

        SampledGrid<Float> LeGrid;
        List<Float> LeScale = parameters.GetFloatArray("Lescale");

        if (LeScale.Count == 0)
            LeGrid = new SampledGrid<Float>([LeNorm], 1, 1, 1);
        else
        {
            if (LeScale.Count != nx * ny * nz)
                ErrorExit($"Expected {nx} x {ny} {nz} = {nx * ny * nz} values for \"Lescale\" but were " +
                          $"given {LeScale.Count}.");
            for (int i = 0; i < nx * ny * nz; ++i)
                LeScale[i] *= LeNorm;
            LeGrid = new SampledGrid<Float>(LeScale.ToArray(), nx, ny, nz);
        }

        Point3f p0 = parameters.GetOnePoint3f("p0", new Point3f(0f, 0f, 0f));
        Point3f p1 = parameters.GetOnePoint3f("p1", new Point3f(1f, 1f, 1f));

        Float g = parameters.GetOneFloat("g", 0f);
        Spectrum sigma_a = parameters.GetOneSpectrum("sigma_a", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);
        Spectrum sigma_s = parameters.GetOneSpectrum("sigma_s", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);
        Float sigmaScale = parameters.GetOneFloat("scale", 1f);

        Float temperatureOffset = parameters.GetOneFloat("temperatureoffset",
                                                         parameters.GetOneFloat("temperaturecutoff", 0f));
        Float temperatureScale = parameters.GetOneFloat("temperaturescale", 1f);

        return new GridMedium(new Bounds3f(p0, p1), renderFromMedium, sigma_a, sigma_s, sigmaScale, g, densityGrid,
                              temperatureGrid, temperatureScale, temperatureOffset, Le, LeGrid);
    }

    public override string ToString() =>
        $"[ GridMedium bounds: {bounds} renderFromMedium: {renderFromMedium} phase: {phase} " +
        $"LeScale: {LeScale} (grids elided) ]";

    public override bool IsEmissive() => isEmissive;

    public override MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda)
    {
        // Sample spectra for grid medium $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);

        // Scale scattering coefficients by medium density at _p_
        p = renderFromMedium.ApplyInverse(p);
        p = new Point3f(bounds.Offset(p));
        Float d = densityGrid.Lookup(p);
        sigma_a *= d;
        sigma_s *= d;

        // Compute grid emission _Le_ at _p_
        SampledSpectrum Le = new(0f);
        if (isEmissive)
        {
            Float scale = LeScale.Lookup(p);
            if (scale > 0)
            {
                // Compute emitted radiance using _temperatureGrid_ or _Le_spec_
                if (temperatureGrid != null)
                {
                    Float temp = temperatureGrid.Lookup(p);
                    // Added after book publication: optionally offset and scale
                    // temperature based on user-supplied parameters. (Match
                    // NanoVDBMedium functionality.)
                    temp = (temp - temperatureOffset) * temperatureScale;
                    if (temp > 100f)
                        Le = scale * BlackbodySpectrum.Sample(temp, lambda);
                }
                else
                    Le = scale * Le_spec.Sample(lambda);
            }
        }

        return new MediumProperties(sigma_a, sigma_s, phase, Le);
    }

    public override RayMajorantIterator SampleRay(Ray ray, Float raytMax, in SampledWavelengths lambda)
    {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, ref raytMax);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, ray.o, ray.d, raytMax, out Float tMin, out Float tMax))
            return new DDAMajorantIterator();
        DCHECK_LE(tMax, raytMax);

        // Sample spectra for grid medium $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);

        SampledSpectrum sigma_t = sigma_a + sigma_s;
        return new DDAMajorantIterator(ray, tMin, tMax, majorantGrid, sigma_t);
    }
}

// RGBGridMedium Definition
public sealed class RGBGridMedium : Medium
{
    // RGBGridMedium Private Members
    private readonly Bounds3f bounds;
    private readonly Transform renderFromMedium;
    private readonly SampledGrid<RGBIlluminantSpectrum>? LeGrid;
    private readonly Float LeScale;
    private readonly HGPhaseFunction phase;
    private readonly SampledGrid<RGBUnboundedSpectrum>? sigma_aGrid, sigma_sGrid;
    private readonly Float sigmaScale;
    private readonly MajorantGrid majorantGrid;

    // RGBGridMedium Method Definitions
    public RGBGridMedium(Bounds3f bounds, Transform renderFromMedium, Float g,
                         SampledGrid<RGBUnboundedSpectrum>? rgbA, SampledGrid<RGBUnboundedSpectrum>? rgbS,
                         Float sigmaScale, SampledGrid<RGBIlluminantSpectrum>? rgbLe, Float LeScale)
    {
        this.bounds = bounds;
        this.renderFromMedium = renderFromMedium;
        phase = new HGPhaseFunction(g);
        sigma_aGrid = rgbA;
        sigma_sGrid = rgbS;
        this.sigmaScale = sigmaScale;
        majorantGrid = new MajorantGrid(bounds, new Point3i(16, 16, 16));
        LeGrid = rgbLe;
        this.LeScale = LeScale;
        if (LeGrid != null)
            CHECK(sigma_aGrid != null);
        // (sizeof(RGBUnboundedSpectrum) and sizeof(RGBIlluminantSpectrum) are
        // 16 and 24 in pbrt, 32 and 40 with Float = double.)
        if (sigma_aGrid != null)
            GridMedium.volumeGridBytes.Add(sigma_aGrid.Values.Length * (sizeof(Float) == sizeof(float) ? 16 : 32));
        if (sigma_sGrid != null)
            GridMedium.volumeGridBytes.Add(sigma_sGrid.Values.Length * (sizeof(Float) == sizeof(float) ? 16 : 32));
        if (LeGrid != null)
            GridMedium.volumeGridBytes.Add(LeGrid.Values.Length * (sizeof(Float) == sizeof(float) ? 24 : 40));

        // Initialize _majorantGrid_ for _RGBGridMedium_
        for (int z = 0; z < majorantGrid.res.z; ++z)
            for (int y = 0; y < majorantGrid.res.y; ++y)
                for (int x = 0; x < majorantGrid.res.x; ++x)
                {
                    Bounds3f vb = majorantGrid.VoxelBounds(x, y, z);
                    // Initialize _majorantGrid_ voxel for RGB $\sigmaa$ and $\sigmas$
                    Float maxSigma_t = (sigma_aGrid != null ? sigma_aGrid.MaxValue(vb, s => s.MaxValue()) : 1) +
                                       (sigma_sGrid != null ? sigma_sGrid.MaxValue(vb, s => s.MaxValue()) : 1);
                    majorantGrid.Set(x, y, z, sigmaScale * maxSigma_t);
                }
    }

    public static RGBGridMedium Create(ParameterDictionary parameters, Transform renderFromMedium, FileLoc? loc)
    {
        List<RGB> sigma_a = parameters.GetRGBArray("sigma_a");
        List<RGB> sigma_s = parameters.GetRGBArray("sigma_s");
        List<RGB> Le = parameters.GetRGBArray("Le");

        if (sigma_a.Count == 0 && sigma_s.Count == 0)
            ErrorExit(loc, "RGB grid requires \"sigma_a\" and/or \"sigma_s\" parameter values.");

        int nDensity;
        if (sigma_a.Count > 0)
        {
            nDensity = sigma_a.Count;
            if (sigma_s.Count > 0 && nDensity != sigma_s.Count)
                ErrorExit(loc, $"Different number of samples ({nDensity} vs {sigma_s.Count}) provided for " +
                               "\"sigma_a\" and \"sigma_s\".");
        }
        else
            nDensity = sigma_s.Count;

        if (Le.Count > 0 && sigma_a.Count == 0)
            ErrorExit(loc, "RGB grid requires \"sigma_a\" if \"Le\" value provided.");

        if (Le.Count > 0 && nDensity != Le.Count)
            ErrorExit($"Expected {nDensity} values for \"Le\" parameter but were given {Le.Count}.");

        int nx = parameters.GetOneInt("nx", 1);
        int ny = parameters.GetOneInt("ny", 1);
        int nz = parameters.GetOneInt("nz", 1);
        if (nDensity != nx * ny * nz)
            ErrorExit(loc, $"RGB grid medium has {nDensity} density values; expected nx*ny*nz = {nx * ny * nz}");

        SampledGrid<RGBUnboundedSpectrum>? sigma_aGrid = null, sigma_sGrid = null;
        SampledGrid<RGBIlluminantSpectrum>? LeGrid = null;

        RGBColorSpace colorSpace = parameters.ColorSpace()!;
        if (sigma_a.Count > 0)
            sigma_aGrid = new SampledGrid<RGBUnboundedSpectrum>(
                sigma_a.Select(rgb => new RGBUnboundedSpectrum(colorSpace, rgb)).ToArray(), nx, ny, nz);
        if (sigma_s.Count > 0)
            sigma_sGrid = new SampledGrid<RGBUnboundedSpectrum>(
                sigma_s.Select(rgb => new RGBUnboundedSpectrum(colorSpace, rgb)).ToArray(), nx, ny, nz);
        if (Le.Count > 0)
            LeGrid = new SampledGrid<RGBIlluminantSpectrum>(
                Le.Select(rgb => new RGBIlluminantSpectrum(colorSpace, rgb)).ToArray(), nx, ny, nz);

        Point3f p0 = parameters.GetOnePoint3f("p0", new Point3f(0f, 0f, 0f));
        Point3f p1 = parameters.GetOnePoint3f("p1", new Point3f(1f, 1f, 1f));
        Float LeScale = parameters.GetOneFloat("Lescale", 1f);
        Float g = parameters.GetOneFloat("g", 0f);
        Float sigmaScale = parameters.GetOneFloat("scale", 1f);

        return new RGBGridMedium(new Bounds3f(p0, p1), renderFromMedium, g, sigma_aGrid, sigma_sGrid, sigmaScale,
                                 LeGrid, LeScale);
    }

    public override string ToString() =>
        $"[ RGBGridMedium bounds: {bounds} renderFromMedium: {renderFromMedium} phase: {phase} " +
        $"sigmaScale: {FloatToString(sigmaScale)} LeScale: {FloatToString(LeScale)} (grids elided) ]";

    public override bool IsEmissive() => LeGrid != null && LeScale > 0;

    private readonly struct UnboundedSampleConverter(in SampledWavelengths lambda)
        : ISampledGridConverter<RGBUnboundedSpectrum, SampledSpectrum>
    {
        private readonly SampledWavelengths lambda = lambda;
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public SampledSpectrum Convert(RGBUnboundedSpectrum s) => s.Sample(lambda);
    }

    private readonly struct IlluminantSampleConverter(in SampledWavelengths lambda)
        : ISampledGridConverter<RGBIlluminantSpectrum, SampledSpectrum>
    {
        private readonly SampledWavelengths lambda = lambda;
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public SampledSpectrum Convert(RGBIlluminantSpectrum s) => s.Sample(lambda);
    }

    public override MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda)
    {
        p = renderFromMedium.ApplyInverse(p);
        p = new Point3f(bounds.Offset(p));
        // Compute $\sigmaa$ and $\sigmas$ for _RGBGridMedium_
        UnboundedSampleConverter uConv = new(lambda);
        SampledSpectrum sigma_a = sigmaScale *
                                  (sigma_aGrid != null ? sigma_aGrid.Lookup(p, in uConv) : new SampledSpectrum(1f));
        SampledSpectrum sigma_s = sigmaScale *
                                  (sigma_sGrid != null ? sigma_sGrid.Lookup(p, in uConv) : new SampledSpectrum(1f));

        // Find emitted radiance _Le_ for _RGBGridMedium_
        SampledSpectrum Le = new(0f);
        if (LeGrid != null && LeScale > 0)
        {
            IlluminantSampleConverter iConv = new(lambda);
            Le = LeScale * LeGrid.Lookup(p, in iConv);
        }

        return new MediumProperties(sigma_a, sigma_s, phase, Le);
    }

    public override RayMajorantIterator SampleRay(Ray ray, Float raytMax, in SampledWavelengths lambda)
    {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, ref raytMax);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, ray.o, ray.d, raytMax, out Float tMin, out Float tMax))
            return new DDAMajorantIterator();
        DCHECK_LE(tMax, raytMax);

        SampledSpectrum sigma_t = new(1);
        return new DDAMajorantIterator(ray, tMin, tMax, majorantGrid, sigma_t);
    }
}

// CloudMedium Definition
public sealed class CloudMedium(Bounds3f bounds, Transform renderFromMedium, Spectrum sigma_a, Spectrum sigma_s,
                                Float g, Float density, Float wispiness, Float frequency) : Medium
{
    // CloudMedium Private Members
    private readonly HGPhaseFunction phase = new(g);
    private readonly DenselySampledSpectrum sigma_a_spec = new(sigma_a), sigma_s_spec = new(sigma_s);

    // CloudMedium Public Methods
    public static CloudMedium Create(ParameterDictionary parameters, Transform renderFromMedium, FileLoc? loc)
    {
        Float density = parameters.GetOneFloat("density", 1);
        Float g = parameters.GetOneFloat("g", 0f);
        Float wispiness = parameters.GetOneFloat("wispiness", 1);
        Float frequency = parameters.GetOneFloat("frequency", 5);
        Spectrum sigma_a = parameters.GetOneSpectrum("sigma_a", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);
        Spectrum sigma_s = parameters.GetOneSpectrum("sigma_s", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);

        Point3f p0 = parameters.GetOnePoint3f("p0", new Point3f(0f, 0f, 0f));
        Point3f p1 = parameters.GetOnePoint3f("p1", new Point3f(1f, 1f, 1f));

        return new CloudMedium(new Bounds3f(p0, p1), renderFromMedium, sigma_a, sigma_s, g, density, wispiness,
                               frequency);
    }

    public override string ToString() =>
        $"[ CloudMedium bounds: {bounds} renderFromMedium: {renderFromMedium} phase: {phase} " +
        $"sigma_a_spec: {sigma_a_spec} sigma_s_spec: {sigma_s_spec} density: {FloatToString(density)} " +
        $"wispiness: {FloatToString(wispiness)} frequency: {FloatToString(frequency)} ]";

    public override bool IsEmissive() => false;

    public override MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda)
    {
        // Compute sampled spectra for cloud $\sigmaa$ and $\sigmas$ at _p_
        Float d = Density(renderFromMedium.ApplyInverse(p));
        SampledSpectrum sigma_a = d * sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = d * sigma_s_spec.Sample(lambda);

        return new MediumProperties(sigma_a, sigma_s, phase, new SampledSpectrum(0f));
    }

    public override RayMajorantIterator SampleRay(Ray ray, Float raytMax, in SampledWavelengths lambda)
    {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, ref raytMax);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, ray.o, ray.d, raytMax, out Float tMin, out Float tMax))
            return new HomogeneousMajorantIterator();
        DCHECK_LE(tMax, raytMax);

        // Compute $\sigmat$ bound for cloud medium and initialize majorant iterator
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);
        SampledSpectrum sigma_t = sigma_a + sigma_s;
        return new HomogeneousMajorantIterator(tMin, tMax, sigma_t);
    }

    // CloudMedium Private Methods
    private Float Density(Point3f p)
    {
        Point3f pp = frequency * p;
        if (wispiness > 0)
        {
            // Perturb cloud lookup point _pp_ using noise
            Float vomega = 0.05f * wispiness, vlambda = 10f;
            for (int i = 0; i < 2; ++i)
            {
                pp += vomega * DNoise(vlambda * pp);
                vomega *= 0.5f;
                vlambda *= 1.99f;
            }
        }
        // Sum scales of noise to approximate cloud density
        Float d = 0;
        Float omega = 0.5f, lambda = 1f;
        for (int i = 0; i < 5; ++i)
        {
            d += omega * Noise(lambda * pp);
            omega *= 0.5f;
            lambda *= 1.99f;
        }

        // Model decrease in density with altitude and return final cloud density
        d = Clamp((1 - p.y) * 4.5f * density * d, 0, 1);
        d += 2 * FMath.Max(0, 0.5f - p.y);
        return Clamp(d, 0, 1);
    }
}

// NanoVDBMedium Definition
public sealed class NanoVDBMedium : Medium
{
    private const Float Inv64 = (Float)(1.0 / 64.0);

    // NanoVDBMedium Private Members
    private readonly Bounds3f bounds;
    private readonly Transform renderFromMedium;
    private readonly DenselySampledSpectrum sigma_a_spec, sigma_s_spec;
    private readonly HGPhaseFunction phase;
    private readonly MajorantGrid majorantGrid;
    private readonly Float[] majorantVoxels;
    private readonly NanoVDBFloatGrid densityFloatGrid;
    private readonly NanoVDBFloatGrid? temperatureFloatGrid;
    private readonly Float LeScale, temperatureOffset, temperatureScale;

    // Precomputed bounds, transform flags, and achromatic fast-path parameters.
    private readonly Float boundsMinX, boundsMinY, boundsMinZ;
    private readonly Float invDiagX, invDiagY, invDiagZ;
#if !PBRT_FLOAT_AS_DOUBLE
    private readonly Vector128<float> vBoundsMin, vInvDiag;
#endif
    private readonly bool validBoundsDiag;
    private readonly bool isIdentityTransform;
    private readonly bool isAffineTransform;
    private readonly bool isAchromatic;
    private readonly bool isAchromaticNonEmissive;
    private readonly Float achromSigmaA, achromSigmaS, achromSigmaT, achromInvSigmaT;
    private readonly Float achromPAbsorb, achromAlbedo;
    private readonly Float hgG;

    // Public accessors for Wave 2 integrator fast paths (VolPathIntegrator / Integrator.Tr).
    public bool IsAchromatic => isAchromatic;
    public bool IsAchromaticNonEmissive => isAchromaticNonEmissive;
    public Float G => hgG;
    public HGPhaseFunction Phase => phase;
    public NanoVDBFloatGrid DensityGrid => densityFloatGrid;

    private static bool TryGetConstantSpectrumValue(DenselySampledSpectrum spec, out Float value)
    {
        int minL = (int)Lambda_min;
        int maxL = (int)Lambda_max;
        Float v0 = spec.Evaluate(minL);
        if (!IsFinite(v0) || v0 < 0)
        {
            value = 0;
            return false;
        }
        for (int l = minL + 1; l <= maxL; ++l)
        {
            if (spec.Evaluate(l) != v0)
            {
                value = 0;
                return false;
            }
        }
        value = v0;
        return true;
    }

    // NanoVDBMedium Method Definitions
    private static NanoVDBGridHandle? ReadGrid(string filename, string gridName, FileLoc? loc)
    {
        NanoVDBGridHandle? grid = null;
        try
        {
            grid = NanoVDBIO.ReadGrid(filename, gridName);
        }
        catch (NanoVDBException e)
        {
            ErrorExit($"nanovdb: {filename}: {e.Message}");
        }

        if (grid != null)
        {
            if (!grid.IsFogVolume() && !grid.IsUnknown())
                ErrorExit(loc, $"{filename}: \"{gridName}\" isn't a FogVolume grid?");

            LOG_VERBOSE($"{filename}: found {grid.ActiveVoxelCount()} \"{gridName}\" voxels");
        }

        return grid;
    }

    // (pbrt's grid<float>() is null for a grid of another type, which it
    // then dereferences; here that's an error.)
    private static NanoVDBFloatGrid FloatGrid(NanoVDBGridHandle grid, string filename)
    {
        NanoVDBFloatGrid? fg = grid.FloatGrid();
        if (fg == null)
            ErrorExit($"nanovdb: {filename}: grid isn't a float grid.");
        return fg!;
    }

    public NanoVDBMedium(Transform renderFromMedium, Spectrum sigma_a, Spectrum sigma_s, Float sigmaScale, Float g,
                         NanoVDBGridHandle dg, NanoVDBGridHandle? tg, Float LeScale, Float temperatureOffset,
                         Float temperatureScale, string filename = "")
    {
        this.renderFromMedium = renderFromMedium;
        sigma_a_spec = new DenselySampledSpectrum(sigma_a);
        sigma_s_spec = new DenselySampledSpectrum(sigma_s);
        phase = new HGPhaseFunction(g);
        hgG = g;
        majorantGrid = new MajorantGrid(new Bounds3f(), new Point3i(64, 64, 64));
        majorantVoxels = majorantGrid.voxels;
        this.LeScale = LeScale;
        this.temperatureOffset = temperatureOffset;
        this.temperatureScale = temperatureScale;
        densityFloatGrid = FloatGrid(dg, filename);

        sigma_a_spec.Scale(sigmaScale);
        sigma_s_spec.Scale(sigmaScale);

        isIdentityTransform = renderFromMedium.IsIdentity();
        ref readonly SquareMatrix4 mInv = ref renderFromMedium.GetInverseMatrix();
        isAffineTransform = mInv[3, 0] == 0 && mInv[3, 1] == 0 && mInv[3, 2] == 0 && mInv[3, 3] == 1;

        var (bmin, bmax) = (densityFloatGrid.WorldBBoxMin(), densityFloatGrid.WorldBBoxMax());
        bounds = new Bounds3f(new Point3f((Float)bmin.x, (Float)bmin.y, (Float)bmin.z),
                              new Point3f((Float)bmax.x, (Float)bmax.y, (Float)bmax.z));

        if (tg != null)
        {
            temperatureFloatGrid = FloatGrid(tg, filename);
            temperatureFloatGrid.Extrema(out _, out float maxTemperature);
            LOG_VERBOSE($"Max temperature: {FloatToString(maxTemperature)}");

            var (tmin, tmax) = (temperatureFloatGrid.WorldBBoxMin(), temperatureFloatGrid.WorldBBoxMax());
            bounds = Union(bounds, new Bounds3f(new Point3f((Float)tmin.x, (Float)tmin.y, (Float)tmin.z),
                                                new Point3f((Float)tmax.x, (Float)tmax.y, (Float)tmax.z)));
        }

        majorantGrid.bounds = bounds;
        boundsMinX = bounds.pMin.x;
        boundsMinY = bounds.pMin.y;
        boundsMinZ = bounds.pMin.z;
        Float diagX = bounds.pMax.x - bounds.pMin.x;
        Float diagY = bounds.pMax.y - bounds.pMin.y;
        Float diagZ = bounds.pMax.z - bounds.pMin.z;
        validBoundsDiag = diagX > 0 && diagY > 0 && diagZ > 0 &&
                          IsFinite(diagX) && IsFinite(diagY) && IsFinite(diagZ);
        if (validBoundsDiag)
        {
            invDiagX = 1 / diagX;
            invDiagY = 1 / diagY;
            invDiagZ = 1 / diagZ;
        }
#if !PBRT_FLOAT_AS_DOUBLE
        vBoundsMin = Vector128.Create(boundsMinX, boundsMinY, boundsMinZ, 0f);
        vInvDiag = Vector128.Create(invDiagX, invDiagY, invDiagZ, 0f);
#endif

        if (isAffineTransform &&
            TryGetConstantSpectrumValue(sigma_a_spec, out Float constSa) &&
            TryGetConstantSpectrumValue(sigma_s_spec, out Float constSs))
        {
            isAchromatic = true;
            achromSigmaA = constSa;
            achromSigmaS = constSs;
            achromSigmaT = constSa + constSs;
            if (achromSigmaT > 0)
            {
                achromInvSigmaT = 1 / achromSigmaT;
                achromPAbsorb = constSa * achromInvSigmaT;
                achromAlbedo = constSs * achromInvSigmaT;
            }
            isAchromaticNonEmissive = temperatureFloatGrid == null || LeScale == 0;
        }

        // Initialize majorantGrid using hierarchical subtree-skipping BBoxMax.
        LOG_VERBOSE($"Starting nanovdb grid GetMaxDensityGrid()");

        int gridSize = majorantGrid.res.x * majorantGrid.res.y * majorantGrid.res.z;
        Bounds3f b = bounds;
        var (bboxMin, bboxMax) = densityFloatGrid.IndexBBox();
        ParallelFor(0, gridSize, (long index) =>
        {
            // Indices into majorantGrid
            int x = (int)(index % majorantGrid.res.x);
            int y = (int)((index / majorantGrid.res.x) % majorantGrid.res.y);
            int z = (int)(index / (majorantGrid.res.x * majorantGrid.res.y));
            CHECK_EQ(index, x + majorantGrid.res.x * (y + majorantGrid.res.y * z));

            // World (aka medium) space bounds of this max grid cell
            Bounds3f wb = new(b.Lerp(new Point3f((Float)x / majorantGrid.res.x, (Float)y / majorantGrid.res.y,
                                                 (Float)z / majorantGrid.res.z)),
                              b.Lerp(new Point3f((Float)(x + 1) / majorantGrid.res.x,
                                                 (Float)(y + 1) / majorantGrid.res.y,
                                                 (Float)(z + 1) / majorantGrid.res.z)));

            // Compute corresponding NanoVDB index-space bounds in floating-point
            // by transforming all 8 world-space cell corners.
            double wx0 = wb.pMin.x, wx1 = wb.pMax.x;
            double wy0 = wb.pMin.y, wy1 = wb.pMax.y;
            double wz0 = wb.pMin.z, wz1 = wb.pMax.z;
            double minX = double.PositiveInfinity, minY = double.PositiveInfinity, minZ = double.PositiveInfinity;
            double maxX = double.NegativeInfinity, maxY = double.NegativeInfinity, maxZ = double.NegativeInfinity;
            for (int corner = 0; corner < 8; ++corner)
            {
                var ic = densityFloatGrid.WorldToIndexF(
                    (corner & 1) != 0 ? wx1 : wx0,
                    (corner & 2) != 0 ? wy1 : wy0,
                    (corner & 4) != 0 ? wz1 : wz0);
                minX = Math.Min(minX, ic.x);
                maxX = Math.Max(maxX, ic.x);
                minY = Math.Min(minY, ic.y);
                maxY = Math.Max(maxY, ic.y);
                minZ = Math.Min(minZ, ic.z);
                maxZ = Math.Max(maxZ, ic.z);
            }

            static int SafeFloorToInt(double v)
            {
                double f = Math.Floor(v);
                if (!(f > int.MinValue)) return int.MinValue;
                if (!(f < int.MaxValue)) return int.MaxValue;
                return (int)f;
            }
            static int SafeCeilToInt(double v)
            {
                double c = Math.Ceiling(v);
                if (!(c > int.MinValue)) return int.MinValue;
                if (!(c < int.MaxValue)) return int.MaxValue;
                return (int)c;
            }

            // Now find integer index-space bounds, accounting for both
            // filtering and the overall index bounding box.
            const double delta = 1.0; // Filter slop
            int nx0 = Math.Max(SafeFloorToInt(minX - delta), bboxMin.x);
            int nx1 = Math.Min(SafeCeilToInt(maxX + delta), bboxMax.x);
            int ny0 = Math.Max(SafeFloorToInt(minY - delta), bboxMin.y);
            int ny1 = Math.Min(SafeCeilToInt(maxY + delta), bboxMax.y);
            int nz0 = Math.Max(SafeFloorToInt(minZ - delta), bboxMin.z);
            int nz1 = Math.Min(SafeCeilToInt(maxZ + delta), bboxMax.z);

            float maxValue = densityFloatGrid.BBoxMax(nx0, ny0, nz0, nx1, ny1, nz1);
            majorantGrid.Set(x, y, z, maxValue);
        });

        LOG_VERBOSE($"Finished nanovdb grid GetMaxDensityGrid()");
    }

    public override string ToString() =>
        $"[ NanoVDBMedium bounds: {bounds} LeScale: {FloatToString(LeScale)} " +
        $"temperatureOffset: {FloatToString(temperatureOffset)} " +
        $"temperatureScale: {FloatToString(temperatureScale)} (grids elided) ]";

    public static NanoVDBMedium Create(ParameterDictionary parameters, Transform renderFromMedium, FileLoc? loc)
    {
        string filename = ResolveFilename(parameters.GetOneString("filename", ""));
        if (filename.Length == 0)
            ErrorExit(loc, "Must supply \"filename\" to \"nanovdb\" medium.");

        string gridname = parameters.GetOneString("gridname", "density");
        NanoVDBGridHandle? densityGrid = ReadGrid(filename, gridname, loc);
        if (densityGrid == null)
            ErrorExit(loc, $"{filename}: didn't find \"density\" grid.");

        string temperaturename = parameters.GetOneString("temperaturename", "temperature");
        NanoVDBGridHandle? temperatureGrid = ReadGrid(filename, temperaturename, loc);

        Float LeScale = parameters.GetOneFloat("Lescale", 1f);
        Float temperatureOffset = parameters.GetOneFloat("temperatureoffset",
                                                         parameters.GetOneFloat("temperaturecutoff", 0f));
        Float temperatureScale = parameters.GetOneFloat("temperaturescale", 1f);

        Float g = parameters.GetOneFloat("g", 0f);
        Spectrum sigma_a = parameters.GetOneSpectrum("sigma_a", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);
        Spectrum sigma_s = parameters.GetOneSpectrum("sigma_s", null, SpectrumType.Unbounded) ?? new ConstantSpectrum(1f);
        Float sigmaScale = parameters.GetOneFloat("scale", 1f);

        return new NanoVDBMedium(renderFromMedium, sigma_a, sigma_s, sigmaScale, g, densityGrid!, temperatureGrid,
                                 LeScale, temperatureOffset, temperatureScale, filename);
    }

    public override bool IsEmissive() => temperatureFloatGrid != null && LeScale > 0;

    public override MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda)
    {
        // Scale scattering coefficients by medium density at _p_
        if (!isIdentityTransform)
            p = renderFromMedium.ApplyInverse(p);

#if PBRT_FLOAT_AS_DOUBLE
        Point3f pIndex = densityFloatGrid.WorldToIndexF(p);
        Float d = densityFloatGrid.SampleTrilinear(pIndex);
#else
        var pIndex = densityFloatGrid.WorldToIndexF(((float)p.x, (float)p.y, (float)p.z));
        Float d = densityFloatGrid.SampleTrilinear(pIndex);
#endif

        SampledSpectrum sigma_a, sigma_s;
        if (isAchromatic)
        {
            sigma_a = new SampledSpectrum(achromSigmaA * d);
            sigma_s = new SampledSpectrum(achromSigmaS * d);
        }
        else
        {
            sigma_a = sigma_a_spec.Sample(lambda) * d;
            sigma_s = sigma_s_spec.Sample(lambda) * d;
        }

        SampledSpectrum le = temperatureFloatGrid != null && LeScale != 0 ? Le(p, lambda) : new SampledSpectrum(0f);
        return new MediumProperties(sigma_a, sigma_s, phase, le);
    }

    public override RayMajorantIterator SampleRay(Ray ray, Float raytMax, in SampledWavelengths lambda)
    {
        // Transform ray to medium's space and compute bounds overlap
        if (!isIdentityTransform)
            ray = renderFromMedium.ApplyInverse(ray, ref raytMax);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, ray.o, ray.d, raytMax, out Float tMin, out Float tMax))
            return new DDAMajorantIterator();
        DCHECK_LE(tMax, raytMax);

        // Sample spectra for grid $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_t = isAchromatic
            ? new SampledSpectrum(achromSigmaT)
            : sigma_a_spec.Sample(lambda) + sigma_s_spec.Sample(lambda);
        return new DDAMajorantIterator(ray, tMin, tMax, majorantGrid, sigma_t);
    }

    // Fast specialized SampleT_maj for general NanoVDBMedium (including chromatic and emissive volumes):
    // hoists spectral lookups, pre-transforms the ray to NanoVDB index space once, and uses stack-local
    // NanoVDBFastAccessor with direct POH leaf pointers.
    internal SampledSpectrum SampleT_majImpl<TCallback>(Ray ray, Float tMax, Float u, ref RNG rng,
                                                        in SampledWavelengths lambda, ref TCallback callback)
        where TCallback : IMajorantCallback, allows ref struct
    {
        NanoVDBFastAccessor densityAcc = default;
        return SampleT_majImpl(ray, tMax, u, ref rng, lambda, ref callback, ref densityAcc);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal SampledSpectrum SampleT_majImpl<TCallback>(Ray ray, Float tMax, Float u, ref RNG rng,
                                                        in SampledWavelengths lambda, ref TCallback callback,
                                                        ref NanoVDBFastAccessor densityAcc)
        where TCallback : IMajorantCallback, allows ref struct
    {
        Float rayLength = FMath.Sqrt(MajorantLengthSquared(ray.d));
        tMax *= rayLength;
        ray.d /= rayLength;

        Float raytMax = tMax;
        Ray rayMed = isIdentityTransform ? ray : renderFromMedium.ApplyInverse(ray, ref raytMax);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, rayMed.o, rayMed.d, raytMax, out Float tMin, out Float tBoundsMax))
            return new SampledSpectrum(1f);
        DCHECK_LE(tBoundsMax, raytMax);

        SampledSpectrum sigma_a_base = isAchromatic ? new SampledSpectrum(achromSigmaA) : sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s_base = isAchromatic ? new SampledSpectrum(achromSigmaS) : sigma_s_spec.Sample(lambda);
        SampledSpectrum sigma_t = sigma_a_base + sigma_s_base;

        DDAMajorantIterator iter = new(rayMed, tMin, tBoundsMax, majorantGrid, sigma_t);

        bool hasEmission = temperatureFloatGrid != null && LeScale != 0;
        densityAcc.EnsureBound(densityFloatGrid);
        NanoVDBFastAccessor tempAcc = hasEmission ? new(temperatureFloatGrid!) : default;

        SampledSpectrum T_maj = new(1f);
        bool done = false;
        while (!done)
        {
            RayMajorantSegment? sego = iter.Next();
            if (sego is not RayMajorantSegment seg)
            {
                GC.KeepAlive(densityFloatGrid);
                if (hasEmission)
                    GC.KeepAlive(temperatureFloatGrid);
                return T_maj;
            }
            if (seg.sigma_maj[0] == 0)
            {
                if (!seg.sigma_maj)
                    continue;
                Float dt = seg.tMax - seg.tMin;
                if (IsInf(dt))
                    dt = Float.MaxValue;
                T_maj *= FastExp(-dt * seg.sigma_maj);
                continue;
            }

            Float segTMin = seg.tMin;
            while (true)
            {
                Float t = segTMin + SampleExponential(u, seg.sigma_maj[0]);
                u = rng.Uniform<Float>();
                if (t < seg.tMax)
                {
                    T_maj *= FastExp(-(t - segTMin) * seg.sigma_maj);
                    Point3f pWorld = MajorantPoint(ray.o, ray.d, t);

                    Point3f pMed = isIdentityTransform ? pWorld : renderFromMedium.ApplyInverse(pWorld);
#if PBRT_FLOAT_AS_DOUBLE
                    Point3f pIdx = densityFloatGrid.WorldToIndexF(pMed);
                    Float d = densityAcc.SampleTrilinearFastNoKeepAlive(pIdx.x, pIdx.y, pIdx.z);
                    SampledSpectrum le = new(0f);
                    if (hasEmission)
                    {
                        Point3f tIdx = temperatureFloatGrid!.WorldToIndexF(pMed);
                        Float temp = tempAcc.SampleTrilinearFastNoKeepAlive(tIdx.x, tIdx.y, tIdx.z);
                        temp = (temp - temperatureOffset) * temperatureScale;
                        if (temp > 100f)
                            le = LeScale * BlackbodySpectrum.Sample(temp, lambda);
                    }
#else
                    var pIdx = densityFloatGrid.WorldToIndexF(((float)pMed.x, (float)pMed.y, (float)pMed.z));
                    Float d = densityAcc.SampleTrilinearFastNoKeepAlive(pIdx.x, pIdx.y, pIdx.z);
                    SampledSpectrum le = new(0f);
                    if (hasEmission)
                    {
                        var tIdx = temperatureFloatGrid!.WorldToIndexF(((float)pMed.x, (float)pMed.y, (float)pMed.z));
                        Float temp = tempAcc.SampleTrilinearFastNoKeepAlive(tIdx.x, tIdx.y, tIdx.z);
                        temp = (temp - temperatureOffset) * temperatureScale;
                        if (temp > 100f)
                            le = LeScale * BlackbodySpectrum.Sample(temp, lambda);
                    }
#endif

                    MediumProperties mp = new(sigma_a_base * d, sigma_s_base * d, phase, le);
                    if (!callback.Invoke(pWorld, in mp, seg.sigma_maj, T_maj, ref rng))
                    {
                        done = true;
                        break;
                    }
                    T_maj = new SampledSpectrum(1f);
                    segTMin = t;
                }
                else
                {
                    Float dt = seg.tMax - segTMin;
                    if (IsInf(dt))
                        dt = Float.MaxValue;
                    T_maj *= FastExp(-dt * seg.sigma_maj);
                    break;
                }
            }
        }
        GC.KeepAlive(densityFloatGrid);
        if (hasEmission)
            GC.KeepAlive(temperatureFloatGrid);
        return new SampledSpectrum(1f);
    }

    // Compact 64^3 DDA setup (packed Vector128<float> XYZ in float builds; exact scalar in double builds).
    // Uses remaining-step counters and pre-shifted voxel strides to reduce live register/stack pressure.
    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining)]
    private void SetupDDA64(Point3f oMed, Vector3f dMed, Float t0,
                            out int voxelIdx, out int remX, out int remY, out int remZ,
                            out int strideX, out int strideY, out int strideZ,
                            out Float nextX, out Float nextY, out Float nextZ,
                            out Float deltaX, out Float deltaY, out Float deltaZ)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> vO = Vector128.Create(oMed.x, oMed.y, oMed.z, 0f);
        Vector128<float> vD = Vector128.Create(dMed.x, dMed.y, dMed.z, 0f);
        Vector128<float> vGo = (vO - vBoundsMin) * vInvDiag;
        Vector128<float> vGd = vD * vInvDiag;
        Vector128<float> vGi = Vector128.FusedMultiplyAdd(Vector128.Create(t0), vGd, vGo);
        Vector128<float> vZero = Vector128<float>.Zero;
        Vector128<int> vVox = Vector128.ConvertToInt32(
            Vector128.Floor(Vector128.Clamp(vGi * Vector128.Create(64f), vZero, Vector128.Create(63f))));

        Vector128<float> vInvGd = Vector128.Create(1f) / vGd;
        Vector128<float> vNegMask = Vector128.LessThan(vGd, vZero);
        Vector128<float> vZeroMask = Vector128.Equals(vGd, vZero);
        Vector128<int> vNextVox = Vector128.ConditionalSelect(vNegMask.AsInt32(), vVox, vVox + Vector128.Create(1));
        Vector128<float> vInf = Vector128.Create(float.PositiveInfinity);
        Vector128<float> vInv64 = Vector128.Create(Inv64);
        Vector128<float> vDelta = Vector128.ConditionalSelect(vZeroMask, vInf, Vector128.Abs(vInvGd) * vInv64);
        Vector128<float> vNext = Vector128.ConditionalSelect(
            vZeroMask, vInf, Vector128.Create(t0) + (Vector128.ConvertToSingle(vNextVox) * vInv64 - vGi) * vInvGd);

        int voxX = vVox.GetElement(0), voxY = vVox.GetElement(1), voxZ = vVox.GetElement(2);
        voxelIdx = (voxZ << 12) | (voxY << 6) | voxX;
        if (dMed.x < 0f) { strideX = -1; remX = voxX + 1; } else { strideX = 1; remX = 64 - voxX; }
        if (dMed.y < 0f) { strideY = -64; remY = voxY + 1; } else { strideY = 64; remY = 64 - voxY; }
        if (dMed.z < 0f) { strideZ = -4096; remZ = voxZ + 1; } else { strideZ = 4096; remZ = 64 - voxZ; }
        deltaX = vDelta.GetElement(0); deltaY = vDelta.GetElement(1); deltaZ = vDelta.GetElement(2);
        nextX = vNext.GetElement(0); nextY = vNext.GetElement(1); nextZ = vNext.GetElement(2);
#else
        Float goX = (oMed.x - boundsMinX) * invDiagX;
        Float goY = (oMed.y - boundsMinY) * invDiagY;
        Float goZ = (oMed.z - boundsMinZ) * invDiagZ;
        Float gdX = dMed.x * invDiagX;
        Float gdY = dMed.y * invDiagY;
        Float gdZ = dMed.z * invDiagZ;
        Float giX = FMA(t0, gdX, goX);
        Float giY = FMA(t0, gdY, goY);
        Float giZ = FMA(t0, gdZ, goZ);

        int voxX = (int)Clamp(giX * 64, (Float)0, (Float)63);
        int voxY = (int)Clamp(giY * 64, (Float)0, (Float)63);
        int voxZ = (int)Clamp(giZ * 64, (Float)0, (Float)63);
        voxelIdx = (voxZ << 12) | (voxY << 6) | voxX;

        if (gdX > 0) { Float inv = 1 / gdX; deltaX = inv * Inv64; nextX = t0 + ((Float)(voxX + 1) * Inv64 - giX) * inv; strideX = 1; remX = 64 - voxX; }
        else if (gdX < 0) { Float inv = 1 / gdX; deltaX = -inv * Inv64; nextX = t0 + ((Float)voxX * Inv64 - giX) * inv; strideX = -1; remX = voxX + 1; }
        else { deltaX = Infinity; nextX = Infinity; strideX = 1; remX = 64 - voxX; }

        if (gdY > 0) { Float inv = 1 / gdY; deltaY = inv * Inv64; nextY = t0 + ((Float)(voxY + 1) * Inv64 - giY) * inv; strideY = 64; remY = 64 - voxY; }
        else if (gdY < 0) { Float inv = 1 / gdY; deltaY = -inv * Inv64; nextY = t0 + ((Float)voxY * Inv64 - giY) * inv; strideY = -64; remY = voxY + 1; }
        else { deltaY = Infinity; nextY = Infinity; strideY = 64; remY = 64 - voxY; }

        if (gdZ > 0) { Float inv = 1 / gdZ; deltaZ = inv * Inv64; nextZ = t0 + ((Float)(voxZ + 1) * Inv64 - giZ) * inv; strideZ = 4096; remZ = 64 - voxZ; }
        else if (gdZ < 0) { Float inv = 1 / gdZ; deltaZ = -inv * Inv64; nextZ = t0 + ((Float)voxZ * Inv64 - giZ) * inv; strideZ = -4096; remZ = voxZ + 1; }
        else { deltaZ = Infinity; nextZ = Infinity; strideZ = 4096; remZ = 64 - voxZ; }
#endif
    }

    // Fused register-resident achromatic NanoVDB ratio tracking for scalar shadow transmittance
    // (matches Integrator.Tr: exact RNG draw order, zero FastExp, zero SampledSpectrum, zero callbacks).
    // Caller must check IsAchromatic before calling.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float RatioTrackAchromatic(in Ray ray, Float tMax, ref RNG rng, ref NanoVDBFastAccessor acc) =>
        RatioTrackAchromatic(ray.o, ray.d, tMax, ref rng, ref acc);

    [SkipLocalsInit]
    public Float RatioTrackAchromatic(Point3f rayO, Vector3f rayD, Float tMax, ref RNG rng, ref NanoVDBFastAccessor acc)
    {
        DCHECK(isAchromatic);
        Float u = rng.Uniform<Float>();
        if (achromSigmaT <= 0 || !validBoundsDiag || tMax <= 0)
            return 1f;

        Float dLen2 = MajorantLengthSquared(rayD);
        if (dLen2 <= 0)
            return 1f;
        Vector3f rd;
        if (dLen2 == (Float)1)
        {
            rd = rayD;
        }
        else
        {
            Float dLen = FMath.Sqrt(dLen2);
            tMax *= dLen;
            rd = rayD / dLen;
        }

        Point3f oMed = isIdentityTransform ? rayO : renderFromMedium.ApplyInverse(rayO);
        Vector3f dMed = isIdentityTransform ? rd : renderFromMedium.ApplyInverse(rd);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, oMed, dMed, tMax, out Float t0, out Float t1) || t0 >= t1)
            return 1f;

        SetupDDA64(oMed, dMed, t0,
                   out int voxelIdx, out int remX, out int remY, out int remZ,
                   out int strideX, out int strideY, out int strideZ,
                   out Float nextX, out Float nextY, out Float nextZ,
                   out Float deltaX, out Float deltaY, out Float deltaZ);

#if PBRT_FLOAT_AS_DOUBLE
        densityFloatGrid.WorldToIndexPointAndDirDouble(oMed, dMed,
                                                        out double irox, out double iroy, out double iroz,
                                                        out double irdx, out double irdy, out double irdz);
#else
        densityFloatGrid.WorldToIndexPointAndDirVec(oMed, dMed, out Vector128<float> vIro, out Vector128<float> vIrd);
#endif
        acc.EnsureBound(densityFloatGrid);

        ref Float voxelsRef = ref MemoryMarshal.GetArrayDataReference(majorantVoxels);
        Float invSigmaT = achromInvSigmaT;
        Float tr = 1f;
        Float curTMin = t0;

        while (curTMin < t1)
        {
            Float majD = Unsafe.Add(ref voxelsRef, voxelIdx);
            Float tVoxelExit, nextTMin;
            if (nextX < nextY)
            {
                if (nextX < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextX);
                    nextTMin = nextX > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideX;
                    if (--remX == 0) nextTMin = t1;
                    nextX += deltaX;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }
            else
            {
                if (nextY < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextY);
                    nextTMin = nextY > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideY;
                    if (--remY == 0) nextTMin = t1;
                    nextY += deltaY;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }

            if (majD > 0 && curTMin < tVoxelExit)
            {
                Float invMajD = 1 / majD;
                Float invSigmaMaj = invSigmaT * invMajD;
                Float segT = curTMin;
                while (true)
                {
                    Float t = segT - FMath.Log(1 - u) * invSigmaMaj;
                    u = rng.Uniform<Float>();
                    if (t >= tVoxelExit)
                        break;
#if PBRT_FLOAT_AS_DOUBLE
                    double d = acc.SampleTrilinearFastNoKeepAlive(
                        Math.FusedMultiplyAdd(t, irdx, irox),
                        Math.FusedMultiplyAdd(t, irdy, iroy),
                        Math.FusedMultiplyAdd(t, irdz, iroz));
                    if (d != 0.0)
                    {
                        Float sn = majD - d;
#else
                    float d = acc.SampleTrilinearFastNoKeepAlive(
                        Vector128.FusedMultiplyAdd(Vector128.Create((float)t), vIrd, vIro));
                    if (d != 0f)
                    {
                        Float sn = majD - (Float)d;
#endif
                        if (sn <= 0)
                        {
                            GC.KeepAlive(densityFloatGrid);
                            return 0f;
                        }
                        tr *= sn * invMajD;
                        if (tr <= 0)
                        {
                            GC.KeepAlive(densityFloatGrid);
                            return 0f;
                        }
                    }
                    segT = t;
                }
            }

            curTMin = nextTMin;
        }

        GC.KeepAlive(densityFloatGrid);
        return tr;
    }

    // Fused register-resident achromatic NanoVDB ratio tracking for VolPathIntegrator.SampleLd:
    // matches SampleLdTrCallback 100% (updates T_ray and r_u, leaves r_l unchanged, applies
    // exact Russian roulette at Tr.MaxComponentValue() < 0.05 with q = 0.75).
    // Caller must check IsAchromatic before calling.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public void RatioTrackAchromaticLd(in Ray ray, Float tMax, ref RNG rng, ref NanoVDBFastAccessor acc,
                                       ref SampledSpectrum T_ray, ref SampledSpectrum r_l, ref SampledSpectrum r_u) =>
        RatioTrackAchromaticLd(ray.o, ray.d, tMax, ref rng, ref acc, ref T_ray, ref r_l, ref r_u);

    [SkipLocalsInit]
    public void RatioTrackAchromaticLd(Point3f rayO, Vector3f rayD, Float tMax, ref RNG rng, ref NanoVDBFastAccessor acc,
                                       ref SampledSpectrum T_ray, ref SampledSpectrum r_l, ref SampledSpectrum r_u)
    {
        DCHECK(isAchromatic);
        Float u = rng.Uniform<Float>();
        if (achromSigmaT <= 0 || !validBoundsDiag || tMax <= 0)
            return;

        Float trMax0 = T_ray.MaxComponentValue();
        if (trMax0 <= 0)
            return;

        Float dLen2 = MajorantLengthSquared(rayD);
        if (dLen2 <= 0)
            return;
        Vector3f rd;
        if (dLen2 == (Float)1)
        {
            rd = rayD;
        }
        else
        {
            Float dLen = FMath.Sqrt(dLen2);
            tMax *= dLen;
            rd = rayD / dLen;
        }

        Point3f oMed = isIdentityTransform ? rayO : renderFromMedium.ApplyInverse(rayO);
        Vector3f dMed = isIdentityTransform ? rd : renderFromMedium.ApplyInverse(rd);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, oMed, dMed, tMax, out Float t0, out Float t1) || t0 >= t1)
            return;

        SetupDDA64(oMed, dMed, t0,
                   out int voxelIdx, out int remX, out int remY, out int remZ,
                   out int strideX, out int strideY, out int strideZ,
                   out Float nextX, out Float nextY, out Float nextZ,
                   out Float deltaX, out Float deltaY, out Float deltaZ);

#if PBRT_FLOAT_AS_DOUBLE
        densityFloatGrid.WorldToIndexPointAndDirDouble(oMed, dMed,
                                                        out double irox, out double iroy, out double iroz,
                                                        out double irdx, out double irdy, out double irdz);
#else
        densityFloatGrid.WorldToIndexPointAndDirVec(oMed, dMed, out Vector128<float> vIro, out Vector128<float> vIrd);
#endif
        acc.EnsureBound(densityFloatGrid);

        ref Float voxelsRef = ref MemoryMarshal.GetArrayDataReference(majorantVoxels);
        Float invSigmaT = achromInvSigmaT;
        Float rrA = (Float)0.05f * r_l.Average();
        Float rrB = (Float)0.05f * r_u.Average();
        Float scaleTr = 1f;
        Float scaleRu = 1f;
        Float curTMin = t0;

        while (curTMin < t1)
        {
            Float majD = Unsafe.Add(ref voxelsRef, voxelIdx);
            Float tVoxelExit, nextTMin;
            if (nextX < nextY)
            {
                if (nextX < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextX);
                    nextTMin = nextX > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideX;
                    if (--remX == 0) nextTMin = t1;
                    nextX += deltaX;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }
            else
            {
                if (nextY < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextY);
                    nextTMin = nextY > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideY;
                    if (--remY == 0) nextTMin = t1;
                    nextY += deltaY;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }

            if (majD > 0 && curTMin < tVoxelExit)
            {
                Float invMajD = 1 / majD;
                Float invSigmaMaj = invSigmaT * invMajD;
                Float segT = curTMin;
                while (true)
                {
                    Float t = segT - FMath.Log(1 - u) * invSigmaMaj;
                    u = rng.Uniform<Float>();
                    if (t >= tVoxelExit)
                        break;
#if PBRT_FLOAT_AS_DOUBLE
                    double d = acc.SampleTrilinearFastNoKeepAlive(
                        Math.FusedMultiplyAdd(t, irdx, irox),
                        Math.FusedMultiplyAdd(t, irdy, iroy),
                        Math.FusedMultiplyAdd(t, irdz, iroz));
                    if (d != 0.0)
                    {
                        Float sn = majD - d;
#else
                    float d = acc.SampleTrilinearFastNoKeepAlive(
                        Vector128.FusedMultiplyAdd(Vector128.Create((float)t), vIrd, vIro));
                    if (d != 0f)
                    {
                        Float sn = majD - (Float)d;
#endif
                        if (sn <= 0)
                        {
                            T_ray = new SampledSpectrum(0f);
                            r_u = new SampledSpectrum(0f);
                            GC.KeepAlive(densityFloatGrid);
                            return;
                        }
                        Float ratio = sn * invMajD;
                        scaleTr *= ratio;
                        scaleRu *= ratio;
                    }

                    // Russian roulette matching VolPathIntegrator.SampleLdTrCallback
                    if (trMax0 * scaleTr < FMA(rrB, scaleRu, rrA))
                    {
                        if (rng.Uniform<Float>() < (Float)0.75f)
                        {
                            T_ray = new SampledSpectrum(0f);
                            r_u *= scaleRu;
                            GC.KeepAlive(densityFloatGrid);
                            return;
                        }
                        scaleTr *= 4f;
                        if (scaleTr <= 0)
                        {
                            T_ray = new SampledSpectrum(0f);
                            r_u *= scaleRu;
                            GC.KeepAlive(densityFloatGrid);
                            return;
                        }
                    }
                    segT = t;
                }
            }

            curTMin = nextTMin;
        }

        GC.KeepAlive(densityFloatGrid);
        T_ray *= scaleTr;
        r_u *= scaleRu;
    }

    // Fused register-resident achromatic non-emissive NanoVDB delta tracking for VolPathIntegrator.Li:
    // matches VolPathMediumCallback 100% mathematically (beta and r_u are invariant across null/real
    // scattering for achromatic media; r_l scales by rlScale on escape; zero FastExp / callbacks).
    // Caller must check IsAchromaticNonEmissive before calling.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public MediumTrackingResult DeltaTrackAchromatic(in Ray ray, Float tMax, Float uInit, ref RNG rng,
                                                     ref NanoVDBFastAccessor acc, out Float tScatter,
                                                     out Point3f pScatter, out Float rlScale, out Float g) =>
        DeltaTrackAchromatic(ray.o, ray.d, tMax, uInit, ref rng, ref acc, out tScatter, out pScatter, out rlScale, out g);

    [SkipLocalsInit]
    public MediumTrackingResult DeltaTrackAchromatic(Point3f rayO, Vector3f rayD, Float tMax, Float uInit, ref RNG rng,
                                                     ref NanoVDBFastAccessor acc, out Float tScatter,
                                                     out Point3f pScatter, out Float rlScale, out Float g)
    {
        DCHECK(isAchromatic);
        g = hgG;
        tScatter = 0;
        pScatter = default;
        rlScale = 1f;

        if (achromSigmaT <= 0 || !validBoundsDiag || tMax <= 0)
            return MediumTrackingResult.Escaped;

        Float dLen2 = MajorantLengthSquared(rayD);
        if (dLen2 <= 0)
            return MediumTrackingResult.Escaped;
        Vector3f rd;
        if (dLen2 == (Float)1)
        {
            rd = rayD;
        }
        else
        {
            Float dLen = FMath.Sqrt(dLen2);
            tMax *= dLen;
            rd = rayD / dLen;
        }

        Point3f oMed = isIdentityTransform ? rayO : renderFromMedium.ApplyInverse(rayO);
        Vector3f dMed = isIdentityTransform ? rd : renderFromMedium.ApplyInverse(rd);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, oMed, dMed, tMax, out Float t0, out Float t1) || t0 >= t1)
            return MediumTrackingResult.Escaped;

        SetupDDA64(oMed, dMed, t0,
                   out int voxelIdx, out int remX, out int remY, out int remZ,
                   out int strideX, out int strideY, out int strideZ,
                   out Float nextX, out Float nextY, out Float nextZ,
                   out Float deltaX, out Float deltaY, out Float deltaZ);

#if PBRT_FLOAT_AS_DOUBLE
        densityFloatGrid.WorldToIndexPointAndDirDouble(oMed, dMed,
                                                        out double irox, out double iroy, out double iroz,
                                                        out double irdx, out double irdy, out double irdz);
#else
        densityFloatGrid.WorldToIndexPointAndDirVec(oMed, dMed, out Vector128<float> vIro, out Vector128<float> vIrd);
#endif
        acc.EnsureBound(densityFloatGrid);

        ref Float voxelsRef = ref MemoryMarshal.GetArrayDataReference(majorantVoxels);
        Float invSigmaT = achromInvSigmaT;
        Float pAbsFac = achromPAbsorb;
        Float albedo = achromAlbedo;
        Float u = uInit;
        Float rl = 1f;
        Float curTMin = t0;

        while (curTMin < t1)
        {
            Float majD = Unsafe.Add(ref voxelsRef, voxelIdx);
            Float tVoxelExit, nextTMin;
            if (nextX < nextY)
            {
                if (nextX < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextX);
                    nextTMin = nextX > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideX;
                    if (--remX == 0) nextTMin = t1;
                    nextX += deltaX;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }
            else
            {
                if (nextY < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextY);
                    nextTMin = nextY > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideY;
                    if (--remY == 0) nextTMin = t1;
                    nextY += deltaY;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }

            if (majD > 0 && curTMin < tVoxelExit)
            {
                Float invMajD = 1 / majD;
                Float invSigmaMaj = invSigmaT * invMajD;
                Float segT = curTMin;
                while (true)
                {
                    Float t = segT - FMath.Log(1 - u) * invSigmaMaj;
                    u = rng.Uniform<Float>();
                    if (t >= tVoxelExit)
                        break;

#if PBRT_FLOAT_AS_DOUBLE
                    double d = acc.SampleTrilinearFastNoKeepAlive(
                        Math.FusedMultiplyAdd(t, irdx, irox),
                        Math.FusedMultiplyAdd(t, irdy, iroy),
                        Math.FusedMultiplyAdd(t, irdz, iroz));
                    Float um = rng.Uniform<Float>();

                    if (d > 0.0)
                    {
                        Float dNorm = d * invMajD;
#else
                    float d = acc.SampleTrilinearFastNoKeepAlive(
                        Vector128.FusedMultiplyAdd(Vector128.Create((float)t), vIrd, vIro));
                    Float um = rng.Uniform<Float>();

                    if (d > 0f)
                    {
                        Float dNorm = (Float)d * invMajD;
#endif
                        Float sn = majD - (Float)d;
                        Float pAbsorb = pAbsFac * dNorm;
                        Float pScat = albedo * dNorm;
                        Float pAS = pAbsorb + pScat;
                        Float pNull = sn > 0 ? FMath.Max(0, 1 - pAS) : 0;
                        Float sumW = pAS + pNull;
                        Float up = um * sumW;
                        if (up == sumW)
                            up = NextFloatDown(up);

                        if (up < pAbsorb)
                        {
                            GC.KeepAlive(densityFloatGrid);
                            return MediumTrackingResult.Absorbed;
                        }

                        if (up < pAS)
                        {
                            if (!(pScat > 0))
                            {
                                GC.KeepAlive(densityFloatGrid);
                                return MediumTrackingResult.Absorbed;
                            }
                            tScatter = t;
                            pScatter = MajorantPoint(rayO, rd, t);
                            rlScale = rl;
                            GC.KeepAlive(densityFloatGrid);
                            return MediumTrackingResult.Scattered;
                        }

                        // Null scattering: beta and r_u are unchanged; r_l *= majD / (majD - d).
                        if (sn <= 0)
                        {
                            GC.KeepAlive(densityFloatGrid);
                            return MediumTrackingResult.Absorbed;
                        }
                        rl *= majD / sn;
                        if (!Float.IsFinite(rl))
                        {
                            GC.KeepAlive(densityFloatGrid);
                            return MediumTrackingResult.Absorbed;
                        }
                    }
                    else if (d < 0f)
                    {
                        Float sn = majD - (Float)d;
                        rl *= majD / sn;
                    }

                    segT = t;
                }
            }

            curTMin = nextTMin;
        }

        GC.KeepAlive(densityFloatGrid);
        rlScale = rl;
        return MediumTrackingResult.Escaped;
    }

    // Fused achromatic NanoVDB delta tracking supporting both non-emissive clouds and
    // emissive blackbody temperature volumes (matches VolPathMediumCallback & Wavefront).
    [SkipLocalsInit]
    public MediumTrackingResult DeltaTrackAchromatic(in Ray ray, Float tMax, Float uInit, ref RNG rng,
                                                     ref NanoVDBFastAccessor acc, in SampledWavelengths lambda,
                                                     bool allowEmit, in SampledSpectrum beta, Float invRuAvg,
                                                     ref SampledSpectrum L, out Float tScatter,
                                                     out Point3f pScatter, out Float rlScale,
                                                     out HGPhaseFunction scatterPhase)
    {
        DCHECK(isAchromatic);
        scatterPhase = phase;
        if (!allowEmit || temperatureFloatGrid == null || LeScale == 0 || achromSigmaA <= 0 ||
            !(invRuAvg > 0) || !IsFinite(invRuAvg) || !beta.IsNonZero())
        {
            return DeltaTrackAchromatic(ray.o, ray.d, tMax, uInit, ref rng, ref acc,
                                        out tScatter, out pScatter, out rlScale, out _);
        }

        tScatter = 0;
        pScatter = default;
        rlScale = 1f;
        if (achromSigmaT <= 0 || !validBoundsDiag || tMax <= 0)
            return MediumTrackingResult.Escaped;

        Point3f rayO = ray.o;
        Vector3f rayD = ray.d;
        Float dLen2 = MajorantLengthSquared(rayD);
        if (dLen2 <= 0)
            return MediumTrackingResult.Escaped;
        Vector3f rd;
        if (dLen2 == (Float)1)
        {
            rd = rayD;
        }
        else
        {
            Float dLen = FMath.Sqrt(dLen2);
            tMax *= dLen;
            rd = rayD / dLen;
        }

        Point3f oMed = isIdentityTransform ? rayO : renderFromMedium.ApplyInverse(rayO);
        Vector3f dMed = isIdentityTransform ? rd : renderFromMedium.ApplyInverse(rd);
        if (!DDAMajorantIterator.IntersectBoundsFast(in bounds, oMed, dMed, tMax, out Float t0, out Float t1) || t0 >= t1)
            return MediumTrackingResult.Escaped;

        SetupDDA64(oMed, dMed, t0,
                   out int voxelIdx, out int remX, out int remY, out int remZ,
                   out int strideX, out int strideY, out int strideZ,
                   out Float nextX, out Float nextY, out Float nextZ,
                   out Float deltaX, out Float deltaY, out Float deltaZ);

#if PBRT_FLOAT_AS_DOUBLE
        densityFloatGrid.WorldToIndexPointAndDirDouble(oMed, dMed,
                                                        out double irox, out double iroy, out double iroz,
                                                        out double irdx, out double irdy, out double irdz);
        temperatureFloatGrid.WorldToIndexPointAndDirDouble(oMed, dMed,
                                                            out double trox, out double troy, out double troz,
                                                            out double trdx, out double trdy, out double trdz);
#else
        densityFloatGrid.WorldToIndexPointAndDirVec(oMed, dMed, out Vector128<float> vIro, out Vector128<float> vIrd);
        temperatureFloatGrid.WorldToIndexPointAndDirVec(oMed, dMed, out Vector128<float> vTro, out Vector128<float> vTrd);
#endif
        acc.EnsureBound(densityFloatGrid);
        NanoVDBFastAccessor tempAcc = new(temperatureFloatGrid);

        ref Float voxelsRef = ref MemoryMarshal.GetArrayDataReference(majorantVoxels);
        Float invSigmaT = achromInvSigmaT;
        Float pAbsFac = achromPAbsorb;
        Float albedo = achromAlbedo;
        Float emitBase = LeScale * invRuAvg;
        Float u = uInit;
        Float rl = 1f;
        Float curTMin = t0;

        while (curTMin < t1)
        {
            Float majD = Unsafe.Add(ref voxelsRef, voxelIdx);
            Float tVoxelExit, nextTMin;
            if (nextX < nextY)
            {
                if (nextX < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextX);
                    nextTMin = nextX > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideX;
                    if (--remX == 0) nextTMin = t1;
                    nextX += deltaX;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }
            else
            {
                if (nextY < nextZ)
                {
                    tVoxelExit = FMath.Min(t1, nextY);
                    nextTMin = nextY > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideY;
                    if (--remY == 0) nextTMin = t1;
                    nextY += deltaY;
                }
                else
                {
                    tVoxelExit = FMath.Min(t1, nextZ);
                    nextTMin = nextZ > t1 ? t1 : tVoxelExit;
                    voxelIdx += strideZ;
                    if (--remZ == 0) nextTMin = t1;
                    nextZ += deltaZ;
                }
            }

            if (majD > 0 && curTMin < tVoxelExit)
            {
                Float invMajD = 1 / majD;
                Float invSigmaMaj = invSigmaT * invMajD;
                Float segT = curTMin;
                while (true)
                {
                    Float t = segT - FMath.Log(1 - u) * invSigmaMaj;
                    u = rng.Uniform<Float>();
                    if (t >= tVoxelExit)
                        break;

#if PBRT_FLOAT_AS_DOUBLE
                    double d = acc.SampleTrilinearFastNoKeepAlive(
                        Math.FusedMultiplyAdd(t, irdx, irox),
                        Math.FusedMultiplyAdd(t, irdy, iroy),
                        Math.FusedMultiplyAdd(t, irdz, iroz));
                    Float um = rng.Uniform<Float>();

                    if (d > 0.0)
                    {
                        Float dNorm = d * invMajD;
#else
                    float d = acc.SampleTrilinearFastNoKeepAlive(
                        Vector128.FusedMultiplyAdd(Vector128.Create((float)t), vIrd, vIro));
                    Float um = rng.Uniform<Float>();

                    if (d > 0f)
                    {
                        Float dNorm = (Float)d * invMajD;
#endif
                        Float pAbsorb = pAbsFac * dNorm;
                        if (pAbsorb > 0)
                        {
#if PBRT_FLOAT_AS_DOUBLE
                            Float temp = tempAcc.SampleTrilinearFastNoKeepAlive(
                                Math.FusedMultiplyAdd(t, trdx, trox),
                                Math.FusedMultiplyAdd(t, trdy, troy),
                                Math.FusedMultiplyAdd(t, trdz, troz));
#else
                            Float temp = tempAcc.SampleTrilinearFastNoKeepAlive(
                                Vector128.FusedMultiplyAdd(Vector128.Create((float)t), vTrd, vTro));
#endif
                            temp = (temp - temperatureOffset) * temperatureScale;
                            if (temp > 100f)
                                L += beta * (pAbsorb * emitBase) * BlackbodySpectrum.Sample(temp, lambda);
                        }

                        Float sn = majD - (Float)d;
                        Float pScat = albedo * dNorm;
                        Float pAS = pAbsorb + pScat;
                        Float pNull = sn > 0 ? FMath.Max(0, 1 - pAS) : 0;
                        Float sumW = pAS + pNull;
                        Float up = um * sumW;
                        if (up == sumW)
                            up = NextFloatDown(up);

                        if (up < pAbsorb)
                        {
                            GC.KeepAlive(densityFloatGrid);
                            GC.KeepAlive(temperatureFloatGrid);
                            return MediumTrackingResult.Absorbed;
                        }

                        if (up < pAS)
                        {
                            if (!(pScat > 0))
                            {
                                GC.KeepAlive(densityFloatGrid);
                                GC.KeepAlive(temperatureFloatGrid);
                                return MediumTrackingResult.Absorbed;
                            }
                            tScatter = t;
                            pScatter = MajorantPoint(rayO, rd, t);
                            rlScale = rl;
                            GC.KeepAlive(densityFloatGrid);
                            GC.KeepAlive(temperatureFloatGrid);
                            return MediumTrackingResult.Scattered;
                        }

                        if (sn <= 0)
                        {
                            GC.KeepAlive(densityFloatGrid);
                            GC.KeepAlive(temperatureFloatGrid);
                            return MediumTrackingResult.Absorbed;
                        }
                        rl *= majD / sn;
                        if (!Float.IsFinite(rl))
                        {
                            GC.KeepAlive(densityFloatGrid);
                            GC.KeepAlive(temperatureFloatGrid);
                            return MediumTrackingResult.Absorbed;
                        }
                    }
                    else if (d < 0f)
                    {
                        Float sn = majD - (Float)d;
                        rl *= majD / sn;
                    }

                    segT = t;
                }
            }

            curTMin = nextTMin;
        }

        GC.KeepAlive(densityFloatGrid);
        GC.KeepAlive(temperatureFloatGrid);
        rlScale = rl;
        return MediumTrackingResult.Escaped;
    }

    // NanoVDBMedium Private Methods
    private SampledSpectrum Le(Point3f p, in SampledWavelengths lambda)
    {
        if (temperatureFloatGrid == null)
            return new SampledSpectrum(0f);
#if PBRT_FLOAT_AS_DOUBLE
        Point3f pIndex = temperatureFloatGrid.WorldToIndexF(p);
        Float temp = temperatureFloatGrid.SampleTrilinear(pIndex);
#else
        var pIndex = temperatureFloatGrid.WorldToIndexF(((float)p.x, (float)p.y, (float)p.z));
        Float temp = temperatureFloatGrid.SampleTrilinear(pIndex);
#endif
        temp = (temp - temperatureOffset) * temperatureScale;
        if (temp <= 100f)
            return new SampledSpectrum(0f);
        return LeScale * BlackbodySpectrum.Sample(temp, lambda);
    }
}

public abstract partial class Medium
{
    public static Medium Create(string name, ParameterDictionary parameters, Transform renderFromMedium,
                                FileLoc? loc)
    {
        Medium? m = null;
        if (name == "homogeneous")
            m = HomogeneousMedium.Create(parameters, loc);
        else if (name == "uniformgrid")
            m = GridMedium.Create(parameters, renderFromMedium, loc);
        else if (name == "rgbgrid")
            m = RGBGridMedium.Create(parameters, renderFromMedium, loc);
        else if (name == "cloud")
            m = CloudMedium.Create(parameters, renderFromMedium, loc);
        else if (name == "nanovdb")
            m = NanoVDBMedium.Create(parameters, renderFromMedium, loc);
        else
            ErrorExit(loc, $"{name}: medium unknown.");

        if (m == null)
            ErrorExit(loc, $"{name}: unable to create medium.");

        parameters.ReportUnused();
        return m!;
    }
}

// Callback for SampleT_maj(): pbrt's lambdas capture the RNG by reference;
// here it's passed to the callback.
public delegate bool MajorantCallback(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj,
                                      SampledSpectrum T_maj, ref RNG rng);

public interface IMajorantCallback
{
    bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj, ref RNG rng);
}

public static partial class Util
{
    // A one-bit change in the collision point can reseed the shadow ray.
    // Use the same reduction in the generic and NanoVDB tracking paths.
    internal static Float MajorantLengthSquared(Vector3f d) =>
#if PBRT_FLOAT_AS_DOUBLE
        LengthSquared(d);
#else
        FMA(d.z, d.z, FMA(d.x, d.x, d.y * d.y));
#endif

    // A nonzero origin first exposes this rounding at the second collision.
    // Use exactly the same point to evaluate the medium and to seed shadow rays.
    internal static Point3f MajorantPoint(Point3f o, Vector3f d, Float t) =>
#if PBRT_FLOAT_AS_DOUBLE
        o + d * t;
#else
        new(FMA(t, d.x, o.x), FMA(t, d.y, o.y), FMA(t, d.z, o.z));
#endif

    private readonly struct DelegateMajorantCallback(MajorantCallback callback) : IMajorantCallback
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng) =>
            callback(p, mp, sigma_maj, T_maj, ref rng);
    }

    public static SampledSpectrum SampleT_maj(Ray ray, Float tMax, Float u, ref RNG rng,
                                              in SampledWavelengths lambda, MajorantCallback callback)
    {
        DelegateMajorantCallback wrapper = new(callback);
        return SampleT_maj(ray, tMax, u, ref rng, lambda, ref wrapper);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public static SampledSpectrum SampleT_maj<TCallback>(Ray ray, Float tMax, Float u, ref RNG rng,
                                                         in SampledWavelengths lambda, ref TCallback callback,
                                                         ref NanoVDBFastAccessor nvdbAcc)
        where TCallback : IMajorantCallback, allows ref struct
    {
        if (ray.medium is NanoVDBMedium nvdb)
            return nvdb.SampleT_majImpl(ray, tMax, u, ref rng, lambda, ref callback, ref nvdbAcc);

        return SampleT_maj(ray, tMax, u, ref rng, lambda, ref callback);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public static SampledSpectrum SampleT_maj<TCallback>(Ray ray, Float tMax, Float u, ref RNG rng,
                                                         in SampledWavelengths lambda, ref TCallback callback)
        where TCallback : IMajorantCallback, allows ref struct
    {
        if (ray.medium is NanoVDBMedium nvdb)
            return nvdb.SampleT_majImpl(ray, tMax, u, ref rng, lambda, ref callback);

        Float rayLength = FMath.Sqrt(MajorantLengthSquared(ray.d));
        tMax *= rayLength;
        ray.d /= rayLength;

        // Initialize _MajorantIterator_ for ray majorant sampling
        Medium medium = ray.medium!;
        RayMajorantIterator iter = medium.SampleRay(ray, tMax, lambda);

        // Generate ray majorant samples until termination
        SampledSpectrum T_maj = new(1f);
        bool done = false;
        while (!done)
        {
            // Get next majorant segment from iterator and sample it
            RayMajorantSegment? sego = iter.Next();
            if (sego is not RayMajorantSegment seg)
                return T_maj;
            // Handle zero-valued majorant for current segment
            if (seg.sigma_maj[0] == 0)
            {
                if (!seg.sigma_maj)
                    continue;
                Float dt = seg.tMax - seg.tMin;
                // Handle infinite _dt_ for ray majorant segment
                if (IsInf(dt))
                    dt = Float.MaxValue;

                T_maj *= FastExp(-dt * seg.sigma_maj);
                continue;
            }

            // Generate samples along current majorant segment
            Float tMin = seg.tMin;
            while (true)
            {
                // Try to generate sample along current majorant segment
                Float t = tMin + SampleExponential(u, seg.sigma_maj[0]);
                u = rng.Uniform<Float>();
                if (t < seg.tMax)
                {
                    // Call callback function for sample within segment
                    T_maj *= FastExp(-(t - tMin) * seg.sigma_maj);
                    Point3f p = MajorantPoint(ray.o, ray.d, t);
                    MediumProperties mp = medium.SamplePoint(p, lambda);
                    if (!callback.Invoke(p, mp, seg.sigma_maj, T_maj, ref rng))
                    {
                        // Returning out of doubly-nested while loop is not as good perf. wise
                        // on the GPU vs using "done" here.
                        done = true;
                        break;
                    }
                    T_maj = new SampledSpectrum(1f);
                    tMin = t;
                }
                else
                {
                    // Handle sample past end of majorant segment
                    Float dt = seg.tMax - tMin;
                    // Handle infinite _dt_ for ray majorant segment
                    if (IsInf(dt))
                        dt = Float.MaxValue;

                    T_maj *= FastExp(-dt * seg.sigma_maj);
                    break;
                }
            }
        }
        return new SampledSpectrum(1f);
    }

    // (The values are doubles converted to Float, as in pbrt.)
    private static RGB R(double r, double g, double b) => new((Float)r, (Float)g, (Float)b);

    private readonly record struct MeasuredSS(string name, RGB sigma_prime_s, RGB sigma_a); // mm^-1

    private static readonly MeasuredSS[] SubsurfaceParameterTable =
    [
        // From "A Practical Model for Subsurface Light Transport"
        // Jensen, Marschner, Levoy, Hanrahan
        // Proc SIGGRAPH 2001
        new("Apple", R(2.29, 2.39, 1.97), R(0.0030, 0.0034, 0.046)),
        new("Chicken1", R(0.15, 0.21, 0.38), R(0.015, 0.077, 0.19)),
        new("Chicken2", R(0.19, 0.25, 0.32), R(0.018, 0.088, 0.20)),
        new("Cream", R(7.38, 5.47, 3.15), R(0.0002, 0.0028, 0.0163)),
        new("Ketchup", R(0.18, 0.07, 0.03), R(0.061, 0.97, 1.45)),
        new("Marble", R(2.19, 2.62, 3.00), R(0.0021, 0.0041, 0.0071)),
        new("Potato", R(0.68, 0.70, 0.55), R(0.0024, 0.0090, 0.12)),
        new("Skimmilk", R(0.70, 1.22, 1.90), R(0.0014, 0.0025, 0.0142)),
        new("Skin1", R(0.74, 0.88, 1.01), R(0.032, 0.17, 0.48)),
        new("Skin2", R(1.09, 1.59, 1.79), R(0.013, 0.070, 0.145)),
        new("Spectralon", R(11.6, 20.4, 14.9), R(0.00, 0.00, 0.00)),
        new("Wholemilk", R(2.55, 3.21, 3.77), R(0.0011, 0.0024, 0.014)),

        // From "Acquiring Scattering Properties of Participating Media by
        // Dilution",
        // Narasimhan, Gupta, Donner, Ramamoorthi, Nayar, Jensen
        // Proc SIGGRAPH 2006
        new("Lowfat Milk", R(0.89187, 1.5136, 2.532), R(0.002875, 0.00575, 0.0115)),
        new("Reduced Milk", R(2.4858, 3.1669, 4.5214), R(0.0025556, 0.0051111, 0.012778)),
        new("Regular Milk", R(4.5513, 5.8294, 7.136), R(0.0015333, 0.0046, 0.019933)),
        new("Espresso", R(0.72378, 0.84557, 1.0247), R(4.7984, 6.5751, 8.8493)),
        new("Mint Mocha Coffee", R(0.31602, 0.38538, 0.48131), R(3.772, 5.8228, 7.82)),
        new("Lowfat Soy Milk", R(0.30576, 0.34233, 0.61664), R(0.0014375, 0.0071875, 0.035937)),
        new("Regular Soy Milk", R(0.59223, 0.73866, 1.4693), R(0.0019167, 0.0095833, 0.065167)),
        new("Lowfat Chocolate Milk", R(0.64925, 0.83916, 1.1057), R(0.0115, 0.0368, 0.1564)),
        new("Regular Chocolate Milk", R(1.4585, 2.1289, 2.9527), R(0.010063, 0.043125, 0.14375)),
        new("Coke", R(8.9053e-05, 8.372e-05, 0), R(0.10014, 0.16503, 0.2468)),
        new("Pepsi", R(6.1697e-05, 4.2564e-05, 0), R(0.091641, 0.14158, 0.20729)),
        new("Sprite", R(6.0306e-06, 6.4139e-06, 6.5504e-06), R(0.001886, 0.0018308, 0.0020025)),
        new("Gatorade", R(0.0024574, 0.003007, 0.0037325), R(0.024794, 0.019289, 0.008878)),
        new("Chardonnay", R(1.7982e-05, 1.3758e-05, 1.2023e-05), R(0.010782, 0.011855, 0.023997)),
        new("White Zinfandel", R(1.7501e-05, 1.9069e-05, 1.288e-05), R(0.012072, 0.016184, 0.019843)),
        new("Merlot", R(2.1129e-05, 0, 0), R(0.11632, 0.25191, 0.29434)),
        new("Budweiser Beer", R(2.4356e-05, 2.4079e-05, 1.0564e-05), R(0.011492, 0.024911, 0.057786)),
        new("Coors Light Beer", R(5.0922e-05, 4.301e-05, 0), R(0.006164, 0.013984, 0.034983)),
        new("Clorox", R(0.0024035, 0.0031373, 0.003991), R(0.0033542, 0.014892, 0.026297)),
        new("Apple Juice", R(0.00013612, 0.00015836, 0.000227), R(0.012957, 0.023741, 0.052184)),
        new("Cranberry Juice", R(0.00010402, 0.00011646, 7.8139e-05), R(0.039437, 0.094223, 0.12426)),
        new("Grape Juice", R(5.382e-05, 0, 0), R(0.10404, 0.23958, 0.29325)),
        new("Ruby Grapefruit Juice", R(0.011002, 0.010927, 0.011036), R(0.085867, 0.18314, 0.25262)),
        new("White Grapefruit Juice", R(0.22826, 0.23998, 0.32748), R(0.0138, 0.018831, 0.056781)),
        new("Shampoo", R(0.0007176, 0.0008303, 0.0009016), R(0.014107, 0.045693, 0.061717)),
        new("Strawberry Shampoo", R(0.00015671, 0.00015947, 1.518e-05), R(0.01449, 0.05796, 0.075823)),
        new("Head & Shoulders Shampoo", R(0.023805, 0.028804, 0.034306), R(0.084621, 0.15688, 0.20365)),
        new("Lemon Tea Powder", R(0.040224, 0.045264, 0.051081), R(2.4288, 4.5757, 7.2127)),
        new("Orange Powder", R(0.00015617, 0.00017482, 0.0001762), R(0.001449, 0.003441, 0.007863)),
        new("Pink Lemonade Powder", R(0.00012103, 0.00013073, 0.00012528), R(0.001165, 0.002366, 0.003195)),
        new("Cappuccino Powder", R(1.8436, 2.5851, 2.1662), R(35.844, 49.547, 61.084)),
        new("Salt Powder", R(0.027333, 0.032451, 0.031979), R(0.28415, 0.3257, 0.34148)),
        new("Sugar Powder", R(0.00022272, 0.00025513, 0.000271), R(0.012638, 0.031051, 0.050124)),
        new("Suisse Mocha Powder", R(2.7979, 3.5452, 4.3365), R(17.502, 27.004, 35.433)),
        new("Pacific Ocean Surface Water", R(0.0001764, 0.00032095, 0.00019617), R(0.031845, 0.031324, 0.030147)),
    ];

    public static bool GetMediumScatteringProperties(string name, out Spectrum? sigma_a, out Spectrum? sigma_s)
    {
        foreach (MeasuredSS mss in SubsurfaceParameterTable)
        {
            if (name == mss.name)
            {
                sigma_a = new RGBUnboundedSpectrum(RGBColorSpace.sRGB, mss.sigma_a);
                sigma_s = new RGBUnboundedSpectrum(RGBColorSpace.sRGB, mss.sigma_prime_s);
                return true;
            }
        }
        sigma_a = sigma_s = null;
        return false;
    }
}
