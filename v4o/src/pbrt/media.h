// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_MEDIA_H
#define PBRT_MEDIA_H

#include <pbrt/pbrt.h>

#include <pbrt/base/medium.h>
#include <pbrt/interaction.h>
#include <pbrt/paramdict.h>
#include <pbrt/textures.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/cpumath.h>
#include <pbrt/util/error.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/scattering.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/transform.h>

// NanoVDB calls unqualified fma/fmaf in its index transformations.
// Keep the software fallback identical on targets without an FMA.
#if !defined(__CUDACC__) && !defined(__FMA__) && !defined(__aarch64__) && !defined(__ARM_FEATURE_FMA)
namespace nanovdb {
using pbrt::math::fma;
inline float fmaf(float a, float b, float c) { return pbrt::math::fma(a, b, c); }
}  // namespace nanovdb
#endif
#include <nanovdb/NanoVDB.h>
#include <nanovdb/util/GridHandle.h>
#include <nanovdb/util/SampleFromVoxels.h>
#if defined(PBRT_BUILD_GPU_RENDERER) && defined(__NVCC__)
#include <nanovdb/util/CudaDeviceBuffer.h>
#endif  // PBRT_BUILD_GPU_RENDERER

#include <algorithm>
#include <limits>
#include <memory>
#include <vector>

namespace pbrt {

// Media Function Declarations
bool GetMediumScatteringProperties(const std::string &name, Spectrum *sigma_a,
                                   Spectrum *sigma_s, Allocator alloc);

// A one-bit change in the collision point can reseed the shadow ray.
// Match the CPU SampleT_maj reduction for the direction and the interval.
PBRT_CPU_GPU inline void NormalizeMajorantRay(Ray &ray, Float &tMax) {
    Float len2 = LengthSquared(ray.d);
    // A finite direction can lose its length when squared. Rescale only
    // in that range and preserve the original physical segment length.
    if (len2 < std::numeric_limits<Float>::min() || IsInf(len2)) {
        Float scale = MaxComponentValue(Abs(ray.d));
        if (scale == 0) {
            tMax = 0;
            return;
        }
        ray.d = ray.d / scale;
        tMax *= scale;
        len2 = LengthSquared(ray.d);
    }
    Float length = std::sqrt(len2);
    tMax *= length;
    ray.d = ray.d / length;
}

// HGPhaseFunction Definition
class HGPhaseFunction {
  public:
    // HGPhaseFunction Public Methods
    HGPhaseFunction() = default;
    PBRT_CPU_GPU
    HGPhaseFunction(Float g) : g(g) {}

    PBRT_CPU_GPU
    Float p(Vector3f wo, Vector3f wi) const { return HenyeyGreenstein(Dot(wo, wi), g); }

    PBRT_CPU_GPU
    pstd::optional<PhaseFunctionSample> Sample_p(Vector3f wo, Point2f u) const {
        Float pdf;
        Vector3f wi = SampleHenyeyGreenstein(wo, g, u, &pdf);
        return PhaseFunctionSample{pdf, wi, pdf};
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi) const { return p(wo, wi); }

    static const char *Name() { return "Henyey-Greenstein"; }

    std::string ToString() const;

  private:
    // HGPhaseFunction Private Members
    Float g;
};

// MediumProperties Definition
struct MediumProperties {
    SampledSpectrum sigma_a, sigma_s;
    PhaseFunction phase;
    SampledSpectrum Le;
};

// HomogeneousMajorantIterator Definition
class HomogeneousMajorantIterator {
  public:
    // HomogeneousMajorantIterator Public Methods
    PBRT_CPU_GPU
    HomogeneousMajorantIterator() : called(true) {}
    PBRT_CPU_GPU
    HomogeneousMajorantIterator(Float tMin, Float tMax, SampledSpectrum sigma_maj)
        : seg{tMin, tMax, sigma_maj}, called(false) {}

    PBRT_CPU_GPU
    pstd::optional<RayMajorantSegment> Next() {
        if (called)
            return {};
        called = true;
        return seg;
    }

    std::string ToString() const;

  private:
    RayMajorantSegment seg;
    bool called;
};

// MajorantGrid Definition
struct MajorantGrid {
    // MajorantGrid Public Methods
    MajorantGrid() = default;
    MajorantGrid(Bounds3f bounds, Point3i res, Allocator alloc)
        : bounds(bounds), voxels(res.x * res.y * res.z, alloc), res(res) {}

    PBRT_CPU_GPU
    Float Lookup(int x, int y, int z) const {
        DCHECK(x >= 0 && x < res.x && y >= 0 && y < res.y && z >= 0 && z < res.z);
        return voxels[x + res.x * (y + res.y * z)];
    }
    PBRT_CPU_GPU
    void Set(int x, int y, int z, Float v) {
        DCHECK(x >= 0 && x < res.x && y >= 0 && y < res.y && z >= 0 && z < res.z);
        voxels[x + res.x * (y + res.y * z)] = v;
    }

    PBRT_CPU_GPU
    Bounds3f VoxelBounds(int x, int y, int z) const {
        Point3f p0(Float(x) / res.x, Float(y) / res.y, Float(z) / res.z);
        Point3f p1(Float(x + 1) / res.x, Float(y + 1) / res.y, Float(z + 1) / res.z);
        return Bounds3f(p0, p1);
    }

    // MajorantGrid Public Members
    Bounds3f bounds;
    pstd::vector<Float> voxels;
    Point3i res;
};

// DDAMajorantIterator Definition
class DDAMajorantIterator {
  public:
    // DDAMajorantIterator Public Methods
    DDAMajorantIterator() = default;
    PBRT_CPU_GPU
    DDAMajorantIterator(Ray ray, Float tMin, Float tMax, const MajorantGrid *grid,
                        SampledSpectrum sigma_t)
        : tMin(tMin), tMax(tMax), grid(grid), sigma_t(sigma_t) {
        // Set up 3D DDA for ray through the majorant grid
        Vector3f diag = grid->bounds.Diagonal();
        Ray rayGrid(Point3f(grid->bounds.Offset(ray.o)),
                    Vector3f(ray.d.x / diag.x, ray.d.y / diag.y, ray.d.z / diag.z));
        Point3f gridIntersect = rayGrid(tMin);
        for (int axis = 0; axis < 3; ++axis) {
            // Initialize ray stepping parameters for _axis_
            // Compute current voxel for axis and handle negative zero direction
            voxel[axis] =
                Clamp(gridIntersect[axis] * grid->res[axis], 0, grid->res[axis] - 1);
            deltaT[axis] = 1 / (std::abs(rayGrid.d[axis]) * grid->res[axis]);
            if (rayGrid.d[axis] == -0.f)
                rayGrid.d[axis] = 0.f;

            if (rayGrid.d[axis] >= 0) {
                // Handle ray with positive direction for voxel stepping
                Float nextVoxelPos = Float(voxel[axis] + 1) / grid->res[axis];
                nextCrossingT[axis] =
                    tMin + (nextVoxelPos - gridIntersect[axis]) / rayGrid.d[axis];
                step[axis] = 1;
                voxelLimit[axis] = grid->res[axis];

            } else {
                // Handle ray with negative direction for voxel stepping
                Float nextVoxelPos = Float(voxel[axis]) / grid->res[axis];
                nextCrossingT[axis] =
                    tMin + (nextVoxelPos - gridIntersect[axis]) / rayGrid.d[axis];
                step[axis] = -1;
                voxelLimit[axis] = -1;
            }
        }
    }

    PBRT_CPU_GPU
    pstd::optional<RayMajorantSegment> Next() {
        while (tMin < tMax) {
            // Find _stepAxis_ for stepping to next voxel and exit point _tVoxelExit_
            int bits = ((nextCrossingT[0] < nextCrossingT[1]) << 2) +
                       ((nextCrossingT[0] < nextCrossingT[2]) << 1) +
                       ((nextCrossingT[1] < nextCrossingT[2]));
            const int cmpToAxis[8] = {2, 1, 2, 1, 2, 2, 0, 0};
            int stepAxis = cmpToAxis[bits];
            Float tVoxelExit = std::min(tMax, nextCrossingT[stepAxis]);

            // Get _maxDensity_ for current voxel
            Float maxDensity = grid->Lookup(voxel[0], voxel[1], voxel[2]);
            Float segTMin = tMin;

            // Advance to next voxel in maximum density grid
            tMin = tVoxelExit;
            if (nextCrossingT[stepAxis] > tMax)
                tMin = tMax;
            voxel[stepAxis] += step[stepAxis];
            if (voxel[stepAxis] == voxelLimit[stepAxis])
                tMin = tMax;
            nextCrossingT[stepAxis] += deltaT[stepAxis];

            if (maxDensity == 0)
                continue;

            return RayMajorantSegment{segTMin, tVoxelExit, sigma_t * maxDensity};
        }
        return {};
    }

    std::string ToString() const;

  private:
    // DDAMajorantIterator Private Members
    SampledSpectrum sigma_t;
    Float tMin = Infinity, tMax = -Infinity;
    const MajorantGrid *grid;
    Float nextCrossingT[3], deltaT[3];
    int step[3], voxelLimit[3], voxel[3];
};

// HomogeneousMedium Definition
class HomogeneousMedium {
  public:
    // HomogeneousMedium Public Type Definitions
    using MajorantIterator = HomogeneousMajorantIterator;

    // HomogeneousMedium Public Methods
    HomogeneousMedium(Spectrum sigma_a, Spectrum sigma_s, Float sigmaScale, Spectrum Le,
                      Float LeScale, Float g, Allocator alloc)
        : sigma_a_spec(sigma_a, alloc),
          sigma_s_spec(sigma_s, alloc),
          Le_spec(Le, alloc),
          phase(g) {
        sigma_a_spec.Scale(sigmaScale);
        sigma_s_spec.Scale(sigmaScale);
        Le_spec.Scale(LeScale);
    }

    static HomogeneousMedium *Create(const ParameterDictionary &parameters,
                                     const FileLoc *loc, Allocator alloc);

    PBRT_CPU_GPU
    bool IsEmissive() const { return Le_spec.MaxValue() > 0; }

    template <bool EvalEmission = true>
    PBRT_CPU_GPU
    MediumProperties SamplePoint(Point3f p, const SampledWavelengths &lambda) const {
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);
        SampledSpectrum Le =
            EvalEmission ? Le_spec.Sample(lambda) : SampledSpectrum(0.f);
        return MediumProperties{sigma_a, sigma_s, &phase, Le};
    }

    PBRT_CPU_GPU
    HomogeneousMajorantIterator SampleRay(Ray ray, Float tMax,
                                          const SampledWavelengths &lambda) const {
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);
        return HomogeneousMajorantIterator(0, tMax, sigma_a + sigma_s);
    }

    std::string ToString() const;

  private:
    // HomogeneousMedium Private Data
    DenselySampledSpectrum sigma_a_spec, sigma_s_spec, Le_spec;
    HGPhaseFunction phase;
};

// GridMedium Definition
class GridMedium {
  public:
    // GridMedium Public Type Definitions
    using MajorantIterator = DDAMajorantIterator;

    // GridMedium Public Methods
    GridMedium(const Bounds3f &bounds, const Transform &renderFromMedium,
               Spectrum sigma_a, Spectrum sigma_s, Float sigmaScale, Float g,
               SampledGrid<Float> density, pstd::optional<SampledGrid<Float>> temperature,
               Float temperatureScale, Float temperatureOffset,
               Spectrum Le, SampledGrid<Float> LeScale, Allocator alloc);

    static GridMedium *Create(const ParameterDictionary &parameters,
                              const Transform &renderFromMedium, const FileLoc *loc,
                              Allocator alloc);

    std::string ToString() const;

    PBRT_CPU_GPU
    bool IsEmissive() const { return isEmissive; }

    template <bool EvalEmission = true>
    PBRT_CPU_GPU
    MediumProperties SamplePoint(Point3f p, const SampledWavelengths &lambda) const {
        // Sample spectra for grid medium $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);

        // Scale scattering coefficients by medium density at _p_
        p = renderFromMedium.ApplyInverse(p);
        p = Point3f(bounds.Offset(p));
        Float d = densityGrid.Lookup(p);
        sigma_a *= d;
        sigma_s *= d;

        // Compute grid emission _Le_ at _p_
        SampledSpectrum Le(0.f);
        if constexpr (EvalEmission) {
            if (isEmissive) {
                Float scale = LeScale.Lookup(p);
                if (scale > 0) {
                    // Compute emitted radiance using _temperatureGrid_ or _Le_spec_
                    if (temperatureGrid) {
                        Float temp = temperatureGrid->Lookup(p);
                        // Added after book publication: optionally offset and scale
                        // temperature based on user-supplied parameters. (Match
                        // NanoVDBMedium functionality.)
                        temp = (temp - temperatureOffset) * temperatureScale;
                        if (temp > 100.f)
                            Le = scale * BlackbodySpectrum::Sample(temp, lambda);
                    } else
                        Le = scale * Le_spec.Sample(lambda);
                }
            }
        }

        return MediumProperties{sigma_a, sigma_s, &phase, Le};
    }

    PBRT_CPU_GPU
    DDAMajorantIterator SampleRay(Ray ray, Float raytMax,
                                  const SampledWavelengths &lambda) const {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tMax;
        if (!bounds.IntersectP(ray.o, ray.d, raytMax, &tMin, &tMax))
            return {};
        DCHECK_LE(tMax, raytMax);

        // Sample spectra for grid medium $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);

        SampledSpectrum sigma_t = sigma_a + sigma_s;
        return DDAMajorantIterator(ray, tMin, tMax, &majorantGrid, sigma_t);
    }

    template <bool EvalEmission = true, typename F>
    PBRT_CPU_GPU SampledSpectrum SampleT_majImpl(Ray ray, Float tMax, Float u, RNG &rng,
                                                 const SampledWavelengths &lambda,
                                                 F callback) const {
        NormalizeMajorantRay(ray, tMax);

        Float raytMax = tMax;
        Ray rayMed = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tBoundsMax;
        if (!bounds.IntersectP(rayMed.o, rayMed.d, raytMax, &tMin, &tBoundsMax))
            return SampledSpectrum(1.f);
        DCHECK_LE(tBoundsMax, raytMax);

        SampledSpectrum sigma_a_base = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s_base = sigma_s_spec.Sample(lambda);
        SampledSpectrum sigma_t = sigma_a_base + sigma_s_base;

        SampledSpectrum Le_base(0.f);
        if constexpr (EvalEmission) {
            if (isEmissive && !temperatureGrid)
                Le_base = Le_spec.Sample(lambda);
        }

        DDAMajorantIterator iter(rayMed, tMin, tBoundsMax, &majorantGrid, sigma_t);
        SampledSpectrum T_maj(1.f);
        bool done = false;
        while (!done) {
            pstd::optional<RayMajorantSegment> seg = iter.Next();
            if (!seg)
                return T_maj;
            if (seg->sigma_maj[0] == 0) {
                Float dt = seg->tMax - seg->tMin;
                if (IsInf(dt))
                    dt = std::numeric_limits<Float>::max();
                T_maj *= FastExp(-dt * seg->sigma_maj);
                continue;
            }
            Float segTMin = seg->tMin;
            while (true) {
                Float t = segTMin + SampleExponential(u, seg->sigma_maj[0]);
                u = rng.Uniform<Float>();
                if (t < seg->tMax) {
                    T_maj *= FastExp(-(t - segTMin) * seg->sigma_maj);
                    Point3f pWorld = ray(t);
                    Point3f pGrid =
                        Point3f(bounds.Offset(renderFromMedium.ApplyInverse(pWorld)));
                    Float d = densityGrid.Lookup(pGrid);
                    SampledSpectrum le(0.f);
                    if constexpr (EvalEmission) {
                        if (isEmissive) {
                            Float scale = LeScale.Lookup(pGrid);
                            if (scale > 0) {
                                if (temperatureGrid) {
                                    Float temp = temperatureGrid->Lookup(pGrid);
                                    temp = (temp - temperatureOffset) * temperatureScale;
                                    if (temp > 100.f)
                                        le = scale *
                                             BlackbodySpectrum::Sample(temp, lambda);
                                } else {
                                    le = scale * Le_base;
                                }
                            }
                        }
                    }
                    MediumProperties mp{sigma_a_base * d, sigma_s_base * d, &phase, le};
                    if (!callback(pWorld, mp, seg->sigma_maj, T_maj)) {
                        done = true;
                        break;
                    }
                    T_maj = SampledSpectrum(1.f);
                    segTMin = t;
                } else {
                    Float dt = seg->tMax - segTMin;
                    if (IsInf(dt))
                        dt = std::numeric_limits<Float>::max();
                    T_maj *= FastExp(-dt * seg->sigma_maj);
                    break;
                }
            }
        }
        return SampledSpectrum(1.f);
    }

  private:
    // GridMedium Private Members
    Bounds3f bounds;
    Transform renderFromMedium;
    DenselySampledSpectrum sigma_a_spec, sigma_s_spec;
    SampledGrid<Float> densityGrid;
    HGPhaseFunction phase;
    pstd::optional<SampledGrid<Float>> temperatureGrid;
    DenselySampledSpectrum Le_spec;
    SampledGrid<Float> LeScale;
    bool isEmissive;
    Float temperatureScale, temperatureOffset;
    MajorantGrid majorantGrid;
};

// RGBGridMedium Definition
class RGBGridMedium {
  public:
    // RGBGridMedium Public Type Definitions
    using MajorantIterator = DDAMajorantIterator;

    // RGBGridMedium Public Methods
    RGBGridMedium(const Bounds3f &bounds, const Transform &renderFromMedium, Float g,
                  pstd::optional<SampledGrid<RGBUnboundedSpectrum>> sigma_a,
                  pstd::optional<SampledGrid<RGBUnboundedSpectrum>> sigma_s,
                  Float sigmaScale, pstd::optional<SampledGrid<RGBIlluminantSpectrum>> Le,
                  Float LeScale, Allocator alloc);

    static RGBGridMedium *Create(const ParameterDictionary &parameters,
                                 const Transform &renderFromMedium, const FileLoc *loc,
                                 Allocator alloc);

    std::string ToString() const;

    PBRT_CPU_GPU
    bool IsEmissive() const { return LeGrid && LeScale > 0; }

    template <bool EvalEmission = true>
    PBRT_CPU_GPU
    MediumProperties SamplePoint(Point3f p, const SampledWavelengths &lambda) const {
        p = renderFromMedium.ApplyInverse(p);
        p = Point3f(bounds.Offset(p));
        // Compute $\sigmaa$ and $\sigmas$ for _RGBGridMedium_
        auto convert = [=] PBRT_CPU_GPU(RGBUnboundedSpectrum s) {
            return s.Sample(lambda);
        };
        SampledSpectrum sigma_a =
            sigmaScale *
            (sigma_aGrid ? sigma_aGrid->Lookup(p, convert) : SampledSpectrum(1.f));
        SampledSpectrum sigma_s =
            sigmaScale *
            (sigma_sGrid ? sigma_sGrid->Lookup(p, convert) : SampledSpectrum(1.f));

        // Find emitted radiance _Le_ for _RGBGridMedium_
        SampledSpectrum Le(0.f);
        if constexpr (EvalEmission) {
            if (LeGrid && LeScale > 0) {
                auto convert = [=] PBRT_CPU_GPU(RGBIlluminantSpectrum s) {
                    return s.Sample(lambda);
                };
                Le = LeScale * LeGrid->Lookup(p, convert);
            }
        }

        return MediumProperties{sigma_a, sigma_s, &phase, Le};
    }

    PBRT_CPU_GPU
    DDAMajorantIterator SampleRay(Ray ray, Float raytMax,
                                  const SampledWavelengths &lambda) const {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tMax;
        if (!bounds.IntersectP(ray.o, ray.d, raytMax, &tMin, &tMax))
            return {};
        DCHECK_LE(tMax, raytMax);

        SampledSpectrum sigma_t(1);
        return DDAMajorantIterator(ray, tMin, tMax, &majorantGrid, sigma_t);
    }

    template <bool EvalEmission = true, typename F>
    PBRT_CPU_GPU SampledSpectrum SampleT_majImpl(Ray ray, Float tMax, Float u, RNG &rng,
                                                 const SampledWavelengths &lambda,
                                                 F callback) const {
        NormalizeMajorantRay(ray, tMax);

        Float raytMax = tMax;
        Ray rayMed = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tBoundsMax;
        if (!bounds.IntersectP(rayMed.o, rayMed.d, raytMax, &tMin, &tBoundsMax))
            return SampledSpectrum(1.f);
        DCHECK_LE(tBoundsMax, raytMax);

        DDAMajorantIterator iter(rayMed, tMin, tBoundsMax, &majorantGrid,
                                 SampledSpectrum(1));
        SampledSpectrum T_maj(1.f);
        bool done = false;
        while (!done) {
            pstd::optional<RayMajorantSegment> seg = iter.Next();
            if (!seg)
                return T_maj;
            if (seg->sigma_maj[0] == 0) {
                Float dt = seg->tMax - seg->tMin;
                if (IsInf(dt))
                    dt = std::numeric_limits<Float>::max();
                T_maj *= FastExp(-dt * seg->sigma_maj);
                continue;
            }
            Float segTMin = seg->tMin;
            while (true) {
                Float t = segTMin + SampleExponential(u, seg->sigma_maj[0]);
                u = rng.Uniform<Float>();
                if (t < seg->tMax) {
                    T_maj *= FastExp(-(t - segTMin) * seg->sigma_maj);
                    Point3f pWorld = ray(t);
                    MediumProperties mp = SamplePoint<EvalEmission>(pWorld, lambda);
                    if (!callback(pWorld, mp, seg->sigma_maj, T_maj)) {
                        done = true;
                        break;
                    }
                    T_maj = SampledSpectrum(1.f);
                    segTMin = t;
                } else {
                    Float dt = seg->tMax - segTMin;
                    if (IsInf(dt))
                        dt = std::numeric_limits<Float>::max();
                    T_maj *= FastExp(-dt * seg->sigma_maj);
                    break;
                }
            }
        }
        return SampledSpectrum(1.f);
    }

  private:
    // RGBGridMedium Private Members
    Bounds3f bounds;
    Transform renderFromMedium;
    pstd::optional<SampledGrid<RGBIlluminantSpectrum>> LeGrid;
    Float LeScale;
    HGPhaseFunction phase;
    pstd::optional<SampledGrid<RGBUnboundedSpectrum>> sigma_aGrid, sigma_sGrid;
    Float sigmaScale;
    MajorantGrid majorantGrid;
};

// CloudMedium Definition
class CloudMedium {
  public:
    // CloudMedium Public Type Definitions
    using MajorantIterator = HomogeneousMajorantIterator;

    // CloudMedium Public Methods
    static CloudMedium *Create(const ParameterDictionary &parameters,
                               const Transform &renderFromMedium, const FileLoc *loc,
                               Allocator alloc);

    std::string ToString() const {
        return StringPrintf("[ CloudMedium bounds: %s renderFromMedium: %s phase: %s "
                            "sigma_a_spec: %s sigma_s_spec: %s density: %f wispiness: %f "
                            "frequency: %f ]",
                            bounds, renderFromMedium, phase, sigma_a_spec, sigma_s_spec,
                            density, wispiness, frequency);
    }

    CloudMedium(const Bounds3f &bounds, const Transform &renderFromMedium,
                Spectrum sigma_a, Spectrum sigma_s, Float g, Float density,
                Float wispiness, Float frequency, Allocator alloc)
        : bounds(bounds),
          renderFromMedium(renderFromMedium),
          sigma_a_spec(sigma_a, alloc),
          sigma_s_spec(sigma_s, alloc),
          phase(g),
          density(density),
          wispiness(wispiness),
          frequency(frequency) {}

    PBRT_CPU_GPU
    bool IsEmissive() const { return false; }

    template <bool EvalEmission = true>
    PBRT_CPU_GPU
    MediumProperties SamplePoint(Point3f p, const SampledWavelengths &lambda) const {
        // Compute sampled spectra for cloud $\sigmaa$ and $\sigmas$ at _p_
        Float density = Density(renderFromMedium.ApplyInverse(p));
        SampledSpectrum sigma_a = density * sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = density * sigma_s_spec.Sample(lambda);

        return MediumProperties{sigma_a, sigma_s, &phase, SampledSpectrum(0.f)};
    }

    PBRT_CPU_GPU
    HomogeneousMajorantIterator SampleRay(Ray ray, Float raytMax,
                                          const SampledWavelengths &lambda) const {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tMax;
        if (!bounds.IntersectP(ray.o, ray.d, raytMax, &tMin, &tMax))
            return {};
        DCHECK_LE(tMax, raytMax);

        // Compute $\sigmat$ bound for cloud medium and initialize majorant iterator
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);
        SampledSpectrum sigma_t = sigma_a + sigma_s;
        return HomogeneousMajorantIterator(tMin, tMax, sigma_t);
    }

  private:
    // CloudMedium Private Methods
    PBRT_CPU_GPU
    Float Density(Point3f p) const {
        Point3f pp = frequency * p;
        if (wispiness > 0) {
            // Perturb cloud lookup point _pp_ using noise
            Float vomega = 0.05f * wispiness, vlambda = 10.f;
            for (int i = 0; i < 2; ++i) {
                pp += vomega * DNoise(vlambda * pp);
                vomega *= 0.5f;
                vlambda *= 1.99f;
            }
        }
        // Sum scales of noise to approximate cloud density
        Float d = 0;
        Float omega = 0.5f, lambda = 1.f;
        for (int i = 0; i < 5; ++i) {
            d += omega * Noise(lambda * pp);
            omega *= 0.5f;
            lambda *= 1.99f;
        }

        // Model decrease in density with altitude and return final cloud density
        d = Clamp((1 - p.y) * 4.5f * density * d, 0, 1);
        d += 2 * std::max<Float>(0, 0.5f - p.y);
        return Clamp(d, 0, 1);
    }

    // CloudMedium Private Members
    Bounds3f bounds;
    Transform renderFromMedium;
    HGPhaseFunction phase;
    DenselySampledSpectrum sigma_a_spec, sigma_s_spec;
    Float density, wispiness, frequency;
};

// NanoVDBMedium Definition
// NanoVDBBuffer Definition
class NanoVDBBuffer {
  public:
    static inline void ptrAssert(void *ptr, const char *msg, const char *file, int line,
                                 bool abort = true) {
        if (abort)
            LOG_FATAL("%p: %s (%s:%d)", ptr, msg, file, line);
        else
            LOG_ERROR("%p: %s (%s:%d)", ptr, msg, file, line);
    }

    NanoVDBBuffer() = default;
    NanoVDBBuffer(Allocator alloc) : alloc(alloc) {}
    NanoVDBBuffer(size_t size, Allocator alloc = {}) : alloc(alloc) { init(size); }
    NanoVDBBuffer(const NanoVDBBuffer &) = delete;
    NanoVDBBuffer(NanoVDBBuffer &&other) noexcept
        : alloc(std::move(other.alloc)),
          bytesAllocated(other.bytesAllocated),
          ptr(other.ptr) {
        other.bytesAllocated = 0;
        other.ptr = nullptr;
    }
    NanoVDBBuffer &operator=(const NanoVDBBuffer &) = delete;
    NanoVDBBuffer &operator=(NanoVDBBuffer &&other) noexcept {
        // Note, this isn't how std containers work, but it's expedient for
        // our purposes here...
        clear();
        // operator= was deleted? Fine.
        new (&alloc) Allocator(other.alloc.resource());
        bytesAllocated = other.bytesAllocated;
        ptr = other.ptr;
        other.bytesAllocated = 0;
        other.ptr = nullptr;
        return *this;
    }
    ~NanoVDBBuffer() { clear(); }

    void init(uint64_t size) {
        if (size == bytesAllocated)
            return;
        if (bytesAllocated > 0)
            clear();
        if (size == 0)
            return;
        bytesAllocated = size;
        ptr = (uint8_t *)alloc.allocate_bytes(bytesAllocated, 128);
    }

    const uint8_t *data() const { return ptr; }
    uint8_t *data() { return ptr; }
    uint64_t size() const { return bytesAllocated; }
    bool empty() const { return size() == 0; }

    void clear() {
        alloc.deallocate_bytes(ptr, bytesAllocated, 128);
        bytesAllocated = 0;
        ptr = nullptr;
    }

    static NanoVDBBuffer create(uint64_t size, const NanoVDBBuffer *context = nullptr) {
        return NanoVDBBuffer(size, context ? context->GetAllocator() : Allocator());
    }

    Allocator GetAllocator() const { return alloc; }

  private:
    Allocator alloc;
    size_t bytesAllocated = 0;
    uint8_t *ptr = nullptr;
};

namespace detail {

// Keep the majorant's double corner coordinates even when using the float
// map. For double builds the translation and inverse matrix are double too.
template <typename T>
PBRT_CPU_GPU inline nanovdb::Vec3<T> NanoVDBWorldToIndex(
    const nanovdb::FloatGrid *grid, T x, T y, T z) {
    nanovdb::Vec3<T> p(x, y, z);
#ifdef PBRT_FLOAT_AS_DOUBLE
    return grid->worldToIndex(p);
#else
    return grid->worldToIndexF(p);
#endif
}

// The NanoVDB sampler uses the value type of its accessor for all lerps,
// even if the coordinates are doubles. Promote on read, keeping float storage.
template <typename Source>
struct NanoVDBValues {
    using ValueType = Float;
    using CoordType = nanovdb::Coord;
    const Source &src;

    PBRT_CPU_GPU Float getValue(const CoordType &ijk) const { return src.getValue(ijk); }
};

PBRT_CPU_GPU inline bool ValidNanoVDBStencil(nanovdb::Vec3<Float> p) {
    // Floor and the positive neighbor must both fit in a Coord.
    for (int i = 0; i < 3; ++i)
        if (!(p[i] >= Float(std::numeric_limits<int32_t>::min()) &&
              p[i] < Float(std::numeric_limits<int32_t>::max())))
            return false;
    return true;
}

template <typename Source>
PBRT_CPU_GPU inline Float SampleNanoVDB(const Source &src, nanovdb::Vec3<Float> p) {
    if (!ValidNanoVDBStencil(p))
        return src.root().background();
    NanoVDBValues<Source> values{src};
    return nanovdb::SampleFromVoxels<decltype(values), 1, false>(values)(p);
}

}  // namespace detail

class NanoVDBMedium {
  public:
    using MajorantIterator = DDAMajorantIterator;
    // NanoVDBMedium Public Methods
    static NanoVDBMedium *Create(const ParameterDictionary &parameters,
                                 const Transform &renderFromMedium, const FileLoc *loc,
                                 Allocator alloc);

    std::string ToString() const;

    NanoVDBMedium(const Transform &renderFromMedium, Spectrum sigma_a, Spectrum sigma_s,
                  Float sigmaScale, Float g, nanovdb::GridHandle<NanoVDBBuffer> dg,
                  nanovdb::GridHandle<NanoVDBBuffer> tg, Float LeScale,
                  Float temperatureOffset, Float temperatureScale, Allocator alloc);

    PBRT_CPU_GPU
    bool IsEmissive() const { return temperatureFloatGrid && LeScale > 0; }

#ifndef PBRT_IS_GPU_CODE
// Use the normal calling convention. Clang can emit vzeroupper after
// restoring YMM registers in a preserve_all function, clearing the upper
// two lanes of a double-precision spectrum held by the caller.
#if defined(__GNUC__) || defined(__clang__)
#define PBRT_NVDB_COLD __attribute__((noinline, cold))
#else
#define PBRT_NVDB_COLD
#endif

    struct FastNanoVDBAccessor {
        nanovdb::DefaultReadAccessor<float> acc;
        int32_t leafKx = std::numeric_limits<int32_t>::max();
        int32_t leafKy = 0;
        int32_t leafKz = 0;
        const float *leafVals = nullptr;

        explicit FastNanoVDBAccessor(const nanovdb::FloatGrid::TreeType &tree)
            : acc(tree.root()) {}
    };

    PBRT_NVDB_COLD static Float SampleNanoVDBTrilinearSlow(
        const FastNanoVDBAccessor &facc, nanovdb::Vec3<Float> pIndex) {
        return detail::SampleNanoVDB(facc.acc, pIndex);
    }

    PBRT_NVDB_COLD static const float *ProbeNanoVDBLeafSlow(
        FastNanoVDBAccessor &facc, int32_t ix, int32_t iy, int32_t iz,
        int32_t lkx, int32_t lky, int32_t lkz, float *outConstVal) {
        nanovdb::Coord ijk(ix, iy, iz);
        if (const auto *leaf = facc.acc.probeLeaf(ijk)) {
            const float *vals = leaf->data()->mValues;
            facc.leafKx = lkx;
            facc.leafKy = lky;
            facc.leafKz = lkz;
            facc.leafVals = vals;
            return vals;
        }
        *outConstVal = facc.acc.getValue(ijk);
        return nullptr;
    }

    // A single face crossing touches four samples in each leaf. Keep the
    // stencil in NanoVDB's z/y/x interpolation order, including inactive
    // voxels. A missing leaf is a tile (possibly background), never a zero.
    PBRT_NVDB_COLD static Float SampleNanoVDBFace(
        FastNanoVDBAccessor &facc, nanovdb::Vec3<Float> p, int ix, int iy, int iz) {
        int x = ix & 7, y = iy & 7, z = iz & 7;
        bool dx = x == 7, dy = y == 7, dz = z == 7;
        if (dx + dy + dz != 1)
            return SampleNanoVDBTrilinearSlow(facc, p);
        const auto *a = facc.acc.probeLeaf(nanovdb::Coord(ix, iy, iz));
        if (!a)
            return SampleNanoVDBTrilinearSlow(facc, p);
        const auto *b = facc.acc.probeLeaf(nanovdb::Coord(ix + dx, iy + dy, iz + dz));
        if (!b)
            return SampleNanoVDBTrilinearSlow(facc, p);
        int offset = 64 * x + 8 * y + z;
        const float *lo = a->data()->mValues + offset;
        const float *hi = b->data()->mValues + (offset - 7 * (64 * dx + 8 * dy + dz));
        Float wx = p[0] - ix, wy = p[1] - iy, wz = p[2] - iz;
        auto lerpZ = [wz](const float *v) { return v[0] + wz * (Float(v[1]) - v[0]); };
        auto crossZ = [=](int i) { return lo[i] + wz * (Float(hi[i]) - lo[i]); };
        Float c00 = dz ? crossZ(0) : lerpZ(lo);
        Float c01 = dz ? crossZ(8) : lerpZ(dy ? hi : lo + 8);
        Float c10 = dz ? crossZ(64) : lerpZ(dx ? hi : lo + 64);
        Float c11 = dz ? crossZ(72) : lerpZ(hi + (dx ? 8 : 64));
        Float c0 = c00 + wy * (c01 - c00);
        Float c1 = c10 + wy * (c11 - c10);
        return c0 + wx * (c1 - c0);
    }

    static inline Float SampleNanoVDBTrilinear(
        FastNanoVDBAccessor &facc, nanovdb::Vec3<Float> pIndex) {
        if (!detail::ValidNanoVDBStencil(pIndex))
            return facc.acc.root().background();
        Float fx = std::floor(pIndex[0]);
        Float fy = std::floor(pIndex[1]);
        Float fz = std::floor(pIndex[2]);
        int32_t ix = int32_t(fx);
        int32_t iy = int32_t(fy);
        int32_t iz = int32_t(fz);
        if (((ix & 7) < 7) && ((iy & 7) < 7) && ((iz & 7) < 7)) {
            int32_t lkx = ix & ~7;
            int32_t lky = iy & ~7;
            int32_t lkz = iz & ~7;
            const float *vals = facc.leafVals;
            if (((lkx ^ facc.leafKx) | (lky ^ facc.leafKy) | (lkz ^ facc.leafKz)) != 0) {
                float constVal = 0.f;
                vals = ProbeNanoVDBLeafSlow(facc, ix, iy, iz, lkx, lky, lkz, &constVal);
                if (!vals)
                    return constVal;
            }
            uint32_t off = ((uint32_t(ix) & 7u) << 6) | ((uint32_t(iy) & 7u) << 3) |
                           (uint32_t(iz) & 7u);
            const float *v = vals + off;
            Float wx = pIndex[0] - fx;
            Float wy = pIndex[1] - fy;
            Float wz = pIndex[2] - fz;
            Float c00 = v[0] + wz * (Float(v[1]) - v[0]);
            Float c01 = v[8] + wz * (Float(v[9]) - v[8]);
            Float c10 = v[64] + wz * (Float(v[65]) - v[64]);
            Float c11 = v[72] + wz * (Float(v[73]) - v[72]);
            Float c0 = c00 + wy * (c01 - c00);
            Float c1 = c10 + wy * (c11 - c10);
            return c0 + wx * (c1 - c0);
        }
        return SampleNanoVDBFace(facc, pIndex, ix, iy, iz);
    }
#undef PBRT_NVDB_COLD

    static inline FastNanoVDBAccessor &GetDensityAccessor(
        const nanovdb::FloatGrid *grid) {
        thread_local const nanovdb::FloatGrid::TreeType *cachedTree = nullptr;
        thread_local pstd::optional<FastNanoVDBAccessor> cachedAcc;
        const auto *tree = &grid->tree();
        if (cachedTree != tree) {
            cachedTree = tree;
            cachedAcc = FastNanoVDBAccessor(*tree);
        }
        return *cachedAcc;
    }

    static inline FastNanoVDBAccessor &GetTempAccessor(
        const nanovdb::FloatGrid *grid) {
        thread_local const nanovdb::FloatGrid::TreeType *cachedTree = nullptr;
        thread_local pstd::optional<FastNanoVDBAccessor> cachedAcc;
        const auto *tree = &grid->tree();
        if (cachedTree != tree) {
            cachedTree = tree;
            cachedAcc = FastNanoVDBAccessor(*tree);
        }
        return *cachedAcc;
    }
#endif

    template <bool EvalEmission = true>
    PBRT_CPU_GPU
    MediumProperties SamplePoint(Point3f p, const SampledWavelengths &lambda) const {
        // Sample spectra for grid $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);

        // Scale scattering coefficients by medium density at _p_
        p = renderFromMedium.ApplyInverse(p);

        auto pIndex = detail::NanoVDBWorldToIndex(densityFloatGrid, p.x, p.y, p.z);
#ifdef PBRT_IS_GPU_CODE
        Float d = detail::SampleNanoVDB(densityFloatGrid->tree(), pIndex);
#else
        Float d = SampleNanoVDBTrilinear(GetDensityAccessor(densityFloatGrid), pIndex);
#endif

        SampledSpectrum le = EvalEmission ? Le(p, lambda) : SampledSpectrum(0.f);
        return MediumProperties{sigma_a * d, sigma_s * d, &phase, le};
    }

    template <bool EvalEmission = true, typename F>
    PBRT_CPU_GPU SampledSpectrum SampleT_majImpl(Ray ray, Float tMax, Float u, RNG &rng,
                                                 const SampledWavelengths &lambda,
                                                 F callback) const {
        NormalizeMajorantRay(ray, tMax);

        // Transform ray to medium space and compute bounds overlap
        Float raytMax = tMax;
        Ray rayMed = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tBoundsMax;
        if (!bounds.IntersectP(rayMed.o, rayMed.d, raytMax, &tMin, &tBoundsMax))
            return SampledSpectrum(1.f);
        DCHECK_LE(tBoundsMax, raytMax);

        // Hoist spectral lookups once per ray
        SampledSpectrum sigma_a_base = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s_base = sigma_s_spec.Sample(lambda);
        SampledSpectrum sigma_t = sigma_a_base + sigma_s_base;

        const bool hasEmission = EvalEmission && temperatureFloatGrid && LeScale != 0;
#ifndef PBRT_IS_GPU_CODE
        FastNanoVDBAccessor &densityAcc = GetDensityAccessor(densityFloatGrid);
        FastNanoVDBAccessor *tempAcc = nullptr;
        if constexpr (EvalEmission) {
            if (hasEmission)
                tempAcc = &GetTempAccessor(temperatureFloatGrid);
        }
#endif

        DDAMajorantIterator iter(rayMed, tMin, tBoundsMax, &majorantGrid, sigma_t);

        // Generate ray majorant samples until termination
        SampledSpectrum T_maj(1.f);
        bool done = false;
        while (!done) {
            pstd::optional<RayMajorantSegment> seg = iter.Next();
            if (!seg)
                return T_maj;
            if (seg->sigma_maj[0] == 0) {
                Float dt = seg->tMax - seg->tMin;
                if (IsInf(dt))
                    dt = std::numeric_limits<Float>::max();
                T_maj *= FastExp(-dt * seg->sigma_maj);
                continue;
            }

            Float segTMin = seg->tMin;
            while (true) {
                Float t = segTMin + SampleExponential(u, seg->sigma_maj[0]);
                PBRT_DBG("Sampled t = %f from tMin %f u %f sigma_maj[0] %f\n", t, segTMin,
                         u, seg->sigma_maj[0]);
                u = rng.Uniform<Float>();
                if (t < seg->tMax) {
                    PBRT_DBG("t < seg->tMax\n");
                    T_maj *= FastExp(-(t - segTMin) * seg->sigma_maj);

                    Point3f pWorld = ray(t);
                    Point3f pMed = renderFromMedium.ApplyInverse(pWorld);
                    auto pDensIdx = detail::NanoVDBWorldToIndex(
                        densityFloatGrid, pMed.x, pMed.y, pMed.z);

#ifdef PBRT_IS_GPU_CODE
                    Float d = detail::SampleNanoVDB(densityFloatGrid->tree(), pDensIdx);
#else
                    Float d = SampleNanoVDBTrilinear(densityAcc, pDensIdx);
#endif

                    SampledSpectrum le(0.f);
                    if constexpr (EvalEmission) {
                        if (hasEmission) {
                            auto pTempIdx = detail::NanoVDBWorldToIndex(
                                temperatureFloatGrid, pMed.x, pMed.y, pMed.z);
#ifdef PBRT_IS_GPU_CODE
                            Float temp = detail::SampleNanoVDB(
                                temperatureFloatGrid->tree(), pTempIdx);
#else
                            Float temp = SampleNanoVDBTrilinear(*tempAcc, pTempIdx);
#endif
                            temp = (temp - temperatureOffset) * temperatureScale;
                            if (temp > 100.f)
                                le = LeScale * BlackbodySpectrum::Sample(temp, lambda);
                        }
                    }

                    MediumProperties mp{sigma_a_base * d, sigma_s_base * d, &phase, le};
                    if (!callback(pWorld, mp, seg->sigma_maj, T_maj)) {
                        done = true;
                        break;
                    }
                    T_maj = SampledSpectrum(1.f);
                    segTMin = t;
                } else {
                    Float dt = seg->tMax - segTMin;
                    if (IsInf(dt))
                        dt = std::numeric_limits<Float>::max();
                    T_maj *= FastExp(-dt * seg->sigma_maj);
                    PBRT_DBG("Past end, added dt %f * maj[0] %f\n", dt,
                             seg->sigma_maj[0]);
                    break;
                }
            }
        }
        return SampledSpectrum(1.f);
    }

    PBRT_CPU_GPU
    DDAMajorantIterator SampleRay(Ray ray, Float raytMax,
                                  const SampledWavelengths &lambda) const {
        // Transform ray to medium's space and compute bounds overlap
        ray = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tMax;
        if (!bounds.IntersectP(ray.o, ray.d, raytMax, &tMin, &tMax))
            return {};
        DCHECK_LE(tMax, raytMax);

        // Sample spectra for grid $\sigmaa$ and $\sigmas$
        SampledSpectrum sigma_a = sigma_a_spec.Sample(lambda);
        SampledSpectrum sigma_s = sigma_s_spec.Sample(lambda);

        SampledSpectrum sigma_t = sigma_a + sigma_s;
        return DDAMajorantIterator(ray, tMin, tMax, &majorantGrid, sigma_t);
    }

  private:
    // NanoVDBMedium Private Methods
    PBRT_CPU_GPU
    SampledSpectrum Le(Point3f p, const SampledWavelengths &lambda) const {
        if (!temperatureFloatGrid || LeScale == 0)
            return SampledSpectrum(0.f);
        auto pIndex = detail::NanoVDBWorldToIndex(temperatureFloatGrid, p.x, p.y, p.z);
#ifdef PBRT_IS_GPU_CODE
        Float temp = detail::SampleNanoVDB(temperatureFloatGrid->tree(), pIndex);
#else
        Float temp = SampleNanoVDBTrilinear(GetTempAccessor(temperatureFloatGrid), pIndex);
#endif
        temp = (temp - temperatureOffset) * temperatureScale;
        if (temp <= 100.f)
            return SampledSpectrum(0.f);
        return LeScale * BlackbodySpectrum::Sample(temp, lambda);
    }

    // NanoVDBMedium Private Members
    Bounds3f bounds;
    Transform renderFromMedium;
    DenselySampledSpectrum sigma_a_spec, sigma_s_spec;
    HGPhaseFunction phase;
    MajorantGrid majorantGrid;
    nanovdb::GridHandle<NanoVDBBuffer> densityGrid;
    nanovdb::GridHandle<NanoVDBBuffer> temperatureGrid;
    const nanovdb::FloatGrid *densityFloatGrid = nullptr;
    const nanovdb::FloatGrid *temperatureFloatGrid = nullptr;
    Float LeScale, temperatureOffset, temperatureScale;
    bool isAchromatic = false;
    Float achromSigmaA = 0, achromSigmaS = 0, achromSigmaT = 0;

  public:
#ifndef PBRT_IS_GPU_CODE
    PBRT_CPU_GPU bool IsAchromatic() const { return isAchromatic; }

    struct AchromDDA {
        Float t0, t1;
        int32_t vox[3], step[3], lim[3];
        Float nextT[3], deltaT[3];
        intptr_t stride[3], index;
    };

    inline bool InitAchromaticDDA(Ray &ray, Float tMax, AchromDDA &dda) const {
        NormalizeMajorantRay(ray, tMax);
        Ray rayMed = renderFromMedium.ApplyInverse(ray, &tMax);
        if (!bounds.IntersectP(rayMed.o, rayMed.d, tMax, &dda.t0, &dda.t1))
            return false;

        // Match DDAMajorantIterator's divisions and separate rounding at entry.
        // Retain the linear voxel offset and per-axis strides during traversal.
        Vector3f diag = bounds.Diagonal();
        Ray grid(Point3f(bounds.Offset(rayMed.o)),
                 Vector3f(rayMed.d.x / diag.x, rayMed.d.y / diag.y, rayMed.d.z / diag.z));
        Point3f start = grid(dda.t0);
        dda.index = 0;
        intptr_t stride = 1;
        for (int a = 0; a < 3; ++a) {
            int res = majorantGrid.res[a];
            int vi = Clamp(start[a] * res, 0, res - 1);
            Float d = grid.d[a] == 0 ? 0 : grid.d[a];
            bool positive = d >= 0;
            Float edge = Float(vi + int(positive)) / res;
            dda.vox[a] = vi;
            dda.step[a] = positive ? 1 : -1;
            dda.lim[a] = positive ? res : -1;
            dda.nextT[a] = dda.t0 + (edge - start[a]) / d;
            dda.deltaT[a] = 1 / (std::abs(d) * res);
            dda.index += vi * stride;
            dda.stride[a] = dda.step[a] * stride;
            stride *= res;
        }
        return true;
    }

    inline bool AdvanceAchromaticDDA(AchromDDA &it, Float *exitT) const {
        const Float *t = it.nextT;
        int axis = t[0] < t[1] ? (t[0] < t[2] ? 0 : 2) : (t[1] < t[2] ? 1 : 2);
        Float nt = t[axis];
        *exitT = std::min(it.t1, nt);
        it.vox[axis] += it.step[axis];
        it.index += it.stride[axis];
        it.nextT[axis] += it.deltaT[axis];
        return nt >= it.t1 || it.vox[axis] == it.lim[axis];
    }

    // Scalar majorants and a cached leaf suffice for wavelength-independent
    // extinction. Preserve per-segment transmission and the RNG draw even for
    // a zero-length segment at a simultaneous grid crossing.
    template <typename F>
    Float TrackAchromatic(Ray ray, Float tMax, Float u, RNG &rng, F event) const {
        AchromDDA dda;
        if (!InitAchromaticDDA(ray, tMax, dda))
            return 1;
        FastNanoVDBAccessor &acc = GetDensityAccessor(densityFloatGrid);
        const Float *voxels = majorantGrid.voxels.data();
        Float tMin = dda.t0, tr = 1;
        while (tMin < dda.t1) {
            Float maj = achromSigmaT * voxels[dda.index];
            Float tExit;
            bool stop = AdvanceAchromaticDDA(dda, &tExit);
            if (maj != 0) {
                for (;;) {
                    Float t = tMin + SampleExponential(u, maj);
                    u = rng.Uniform<Float>();
                    if (!(t < tExit)) {
                        tr *= FastExp(-(tExit - tMin) * maj);
                        break;
                    }
                    tr *= FastExp(-(t - tMin) * maj);
                    // Transform the sampled point rather than interpolating a
                    // transformed ray, which shifts the trilinear stencil.
                    Point3f p = ray(t);
                    Point3f pm = renderFromMedium.ApplyInverse(p);
                    auto coord = detail::NanoVDBWorldToIndex(
                        densityFloatGrid, pm.x, pm.y, pm.z);
                    Float density = SampleNanoVDBTrilinear(acc, coord);
                    if (!event(p, pm, achromSigmaA * density, achromSigmaS * density,
                               maj, tr))
                        return 1;
                    tr = 1;
                    tMin = t;
                }
            }
            if (stop)
                break;
            tMin = tExit;
        }
        return tr;
    }

    PBRT_NOINLINE void RatioTrackAchromatic(Ray ray, Float tMax, RNG &rng,
                                            SampledSpectrum &T_ray,
                                            const SampledSpectrum &r_l,
                                            SampledSpectrum &r_u) const {
        Float tail = TrackAchromatic(
            ray, tMax, rng.Uniform<Float>(), rng,
            [&](Point3f, Point3f, Float sa, Float ss, Float maj, Float tr) {
                Float pdf = tr * maj;
                if (pdf == 0) {
                    T_ray = SampledSpectrum(0.f);
                    return false;
                }
                Float ratio = tr * std::max<Float>(0, maj - sa - ss) / pdf;
                T_ray *= ratio;
                r_u *= ratio;
                SampledSpectrum Tr = T_ray / (r_l + r_u).Average();
                if (Tr.MaxComponentValue() < 0.05f) {
                    Float q = 0.75f;
                    if (rng.Uniform<Float>() < q)
                        T_ray = SampledSpectrum(0.f);
                    else
                        T_ray /= 1 - q;
                }
                return bool(T_ray);
            });
        if (tail == 0)
            T_ray = SampledSpectrum(0.f);
    }

    template <bool Wavefront = false>
    PBRT_NOINLINE int DeltaTrackAchromatic(Ray ray, Float tMax, Float uDist, RNG &rng,
                                           const SampledWavelengths &lambda,
                                           int &depth, int maxDepth,
                                           SampledSpectrum &L, SampledSpectrum &beta,
                                           const SampledSpectrum &r_u,
                                           SampledSpectrum &r_l, Point3f *outScatterP,
                                           PhaseFunction *outPhase,
                                           int64_t *outInteractions) const {
        int result = 0;
        int64_t interactions = 0;
        // The wavefront integrator prefetches the first event variate before
        // tracing, while volpath samples it at the collision.
        Float uMode = Wavefront ? rng.Uniform<Float>() : 0;
        Float tail = TrackAchromatic(
            ray, tMax, uDist, rng,
            [&](Point3f p, Point3f pm, Float sa, Float ss, Float maj, Float tr) {
                if (!beta) {
                    result = 2;
                    return false;
                }
                ++interactions;
                if (depth < maxDepth && temperatureFloatGrid && LeScale != 0) {
                    Float pdf = maj * tr;
                    SampledSpectrum le = Le(pm, lambda);
                    if (pdf > 0 && le) {
                        SampledSpectrum r_e = r_u * maj * tr / pdf;
                        if (r_e) {
                            if constexpr (Wavefront)
                                L += beta * sa * tr * le / (pdf * r_e.Average());
                            else
                                L += (beta * tr / pdf) * sa * le / r_e.Average();
                        }
                    }
                }

                Float pAbsorb = sa / maj, pScatter = ss / maj;
                Float pNull = std::max<Float>(0, 1 - pAbsorb - pScatter);
                if constexpr (!Wavefront)
                    uMode = rng.Uniform<Float>();
                int mode = SampleDiscrete({pAbsorb, pScatter, pNull}, uMode);
                if (mode == 0) {
                    result = 2;
                    return false;
                }
                if (mode == 1) {
                    if (depth++ >= maxDepth || tr * ss == 0 || !r_u) {
                        result = 2;
                        return false;
                    }
                    *outScatterP = p;
                    *outPhase = &phase;
                    result = 1;
                    return false;
                }

                // The achromatic beta and r_u ratios are exactly one whenever
                // the sampled interaction has a nonzero PDF.
                Float pdf = tr * std::max<Float>(0, maj - sa - ss);
                if (pdf == 0) {
                    beta = SampledSpectrum(0.f);
                    return false;
                }
                r_l *= tr * maj / pdf;
                if constexpr (Wavefront)
                    uMode = rng.Uniform<Float>();
                return bool(r_u);
            });
        if (tail == 0)
            beta = SampledSpectrum(0.f);
        *outInteractions = interactions;
        return result;
    }
#endif
};

PBRT_CPU_GPU inline Float PhaseFunction::p(Vector3f wo, Vector3f wi) const {
    auto p = [&](auto ptr) { return ptr->p(wo, wi); };
    return Dispatch(p);
}

PBRT_CPU_GPU inline pstd::optional<PhaseFunctionSample> PhaseFunction::Sample_p(Vector3f wo,
                                                                   Point2f u) const {
    auto sample = [&](auto ptr) { return ptr->Sample_p(wo, u); };
    return Dispatch(sample);
}

PBRT_CPU_GPU inline Float PhaseFunction::PDF(Vector3f wo, Vector3f wi) const {
    auto pdf = [&](auto ptr) { return ptr->PDF(wo, wi); };
    return Dispatch(pdf);
}

PBRT_CPU_GPU inline pstd::optional<RayMajorantSegment> RayMajorantIterator::Next() {
    auto next = [](auto ptr) { return ptr->Next(); };
    return Dispatch(next);
}

PBRT_CPU_GPU inline MediumProperties Medium::SamplePoint(Point3f p,
                                            const SampledWavelengths &lambda) const {
    auto sample = [&](auto ptr) { return ptr->SamplePoint(p, lambda); };
    return Dispatch(sample);
}

// Medium Sampling Function Definitions
inline RayMajorantIterator Medium::SampleRay(Ray ray, Float tMax,
                                             const SampledWavelengths &lambda,
                                             ScratchBuffer &buf) const {
    // Explicit capture to work around MSVC weirdness; it doesn't see |buf| otherwise...
    auto sample = [ray, tMax, lambda, &buf](auto medium) {
        // Return _RayMajorantIterator_ for medium's majorant iterator
        using ConcreteMedium = typename std::remove_reference_t<decltype(*medium)>;
        using Iter = typename ConcreteMedium::MajorantIterator;
        Iter *iter = (Iter *)buf.Alloc(sizeof(Iter), alignof(Iter));
        *iter = medium->SampleRay(ray, tMax, lambda);
        return RayMajorantIterator(iter);
    };
    return DispatchCPU(sample);
}

template <bool EvalEmission = true, typename F>
PBRT_CPU_GPU SampledSpectrum SampleT_maj(Ray ray, Float tMax, Float u, RNG &rng,
                                         const SampledWavelengths &lambda, F callback) {
    auto sample = [&](auto medium) {
        using M = typename std::remove_reference_t<decltype(*medium)>;
        return SampleT_maj<M, EvalEmission>(ray, tMax, u, rng, lambda, callback);
    };
    return ray.medium.Dispatch(sample);
}

template <typename ConcreteMedium, bool EvalEmission = true, typename F>
PBRT_CPU_GPU SampledSpectrum SampleT_maj(Ray ray, Float tMax, Float u, RNG &rng,
                                         const SampledWavelengths &lambda, F callback) {
    ConcreteMedium *medium = ray.medium.Cast<ConcreteMedium>();
    if constexpr (std::is_same_v<ConcreteMedium, NanoVDBMedium> ||
                  std::is_same_v<ConcreteMedium, GridMedium> ||
                  std::is_same_v<ConcreteMedium, RGBGridMedium>) {
        return medium->template SampleT_majImpl<EvalEmission>(ray, tMax, u, rng, lambda,
                                                              callback);
    } else {
        NormalizeMajorantRay(ray, tMax);

        // Initialize _MajorantIterator_ for ray majorant sampling
        typename ConcreteMedium::MajorantIterator iter =
            medium->SampleRay(ray, tMax, lambda);

        // Generate ray majorant samples until termination
        SampledSpectrum T_maj(1.f);
        bool done = false;
        while (!done) {
            // Get next majorant segment from iterator and sample it
            pstd::optional<RayMajorantSegment> seg = iter.Next();
            if (!seg)
                return T_maj;
            // Handle zero-valued majorant for current segment
            if (seg->sigma_maj[0] == 0) {
                Float dt = seg->tMax - seg->tMin;
                // Handle infinite _dt_ for ray majorant segment
                if (IsInf(dt))
                    dt = std::numeric_limits<Float>::max();

                T_maj *= FastExp(-dt * seg->sigma_maj);
                continue;
            }

            // Generate samples along current majorant segment
            Float tMin = seg->tMin;
            while (true) {
                // Try to generate sample along current majorant segment
                Float t = tMin + SampleExponential(u, seg->sigma_maj[0]);
                PBRT_DBG("Sampled t = %f from tMin %f u %f sigma_maj[0] %f\n", t, tMin, u,
                         seg->sigma_maj[0]);
                u = rng.Uniform<Float>();
                if (t < seg->tMax) {
                    // Call callback function for sample within segment
                    PBRT_DBG("t < seg->tMax\n");
                    T_maj *= FastExp(-(t - tMin) * seg->sigma_maj);
                    MediumProperties mp =
                        medium->template SamplePoint<EvalEmission>(ray(t), lambda);
                    if (!callback(ray(t), mp, seg->sigma_maj, T_maj)) {
                        // Returning out of doubly-nested while loop is not as good perf.
                        // wise on the GPU vs using "done" here.
                        done = true;
                        break;
                    }
                    T_maj = SampledSpectrum(1.f);
                    tMin = t;

                } else {
                    // Handle sample past end of majorant segment
                    Float dt = seg->tMax - tMin;
                    // Handle infinite _dt_ for ray majorant segment
                    if (IsInf(dt))
                        dt = std::numeric_limits<Float>::max();

                    T_maj *= FastExp(-dt * seg->sigma_maj);
                    PBRT_DBG("Past end, added dt %f * maj[0] %f\n", dt, seg->sigma_maj[0]);
                    break;
                }
            }
        }
        return SampledSpectrum(1.f);
    }
}

}  // namespace pbrt

#endif  // PBRT_MEDIA_H
