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
#include <pbrt/util/error.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/scattering.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/transform.h>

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
                            Le = scale * BlackbodySpectrum(temp).Sample(lambda);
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
        tMax *= Length(ray.d);
        ray.d = Normalize(ray.d);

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

#ifndef PBRT_CONSERVATIVE_FP
        const SquareMatrix<4> &mInv = renderFromMedium.GetInverseMatrix();
        const bool isAffine = (mInv[3][0] == 0 && mInv[3][1] == 0 &&
                               mInv[3][2] == 0 && mInv[3][3] == 1);
        Vector3f diag = bounds.Diagonal();
        Point3f oGrid(0, 0, 0);
        Vector3f dGrid(0, 0, 0);
        if (isAffine) {
            oGrid = Point3f(bounds.Offset(rayMed.o));
            dGrid = Vector3f(rayMed.d.x / diag.x, rayMed.d.y / diag.y,
                             rayMed.d.z / diag.z);
        }

        const bool isAchromatic = (sigma_t[0] == sigma_t[1] && sigma_t[0] == sigma_t[2] &&
                                   sigma_t[0] == sigma_t[3]);
        if (isAchromatic) {
            const Float sigma_t0 = sigma_t[0];
            if (sigma_t0 == 0)
                return SampledSpectrum(1.f);

            const Float *gridVoxels = majorantGrid.voxels.data();
            const Point3i res = majorantGrid.res;
            Vector3f mDiag = majorantGrid.bounds.Diagonal();
            Ray rayGrid(Point3f(majorantGrid.bounds.Offset(rayMed.o)),
                        Vector3f(rayMed.d.x / mDiag.x, rayMed.d.y / mDiag.y,
                                 rayMed.d.z / mDiag.z));
            Point3f gridIntersect = rayGrid(tMin);
            int vx, vy, vz, stepX, stepY, stepZ, limitX, limitY, limitZ;
            Float nextTX, nextTY, nextTZ, deltaTX, deltaTY, deltaTZ;
            auto initAxis = [&](int axis, int &v, int &st, int &lim, Float &nextT,
                                Float &dt) {
                int r = res[axis];
                v = Clamp(gridIntersect[axis] * r, 0, r - 1);
                Float d = rayGrid.d[axis];
                dt = 1 / (std::abs(d) * r);
                if (d == -0.f)
                    d = 0.f;
                if (d >= 0) {
                    nextT = tMin + (Float(v + 1) / r - gridIntersect[axis]) / d;
                    st = 1;
                    lim = r;
                } else {
                    nextT = tMin + (Float(v) / r - gridIntersect[axis]) / d;
                    st = -1;
                    lim = -1;
                }
            };
            initAxis(0, vx, stepX, limitX, nextTX, deltaTX);
            initAxis(1, vy, stepY, limitY, nextTY, deltaTY);
            initAxis(2, vz, stepZ, limitZ, nextTZ, deltaTZ);

            const int strideX = stepX;
            const int strideY = stepY * res.x;
            const int strideZ = stepZ * res.x * res.y;
            int voxelIdx = vx + res.x * (vy + res.y * vz);
            const SampledSpectrum one(1.f);
            Float tCur = tMin;
            while (tCur < tBoundsMax) {
                Float maxDensity = gridVoxels[voxelIdx];
                Float segTMin = tCur;
                Float tVoxelExit;
                if (nextTX < nextTY) {
                    if (nextTX < nextTZ) {
                        tVoxelExit = std::min(tBoundsMax, nextTX);
                        tCur = (nextTX > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vx += stepX;
                        voxelIdx += strideX;
                        if (vx == limitX)
                            tCur = tBoundsMax;
                        nextTX += deltaTX;
                    } else {
                        tVoxelExit = std::min(tBoundsMax, nextTZ);
                        tCur = (nextTZ > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vz += stepZ;
                        voxelIdx += strideZ;
                        if (vz == limitZ)
                            tCur = tBoundsMax;
                        nextTZ += deltaTZ;
                    }
                } else {
                    if (nextTY < nextTZ) {
                        tVoxelExit = std::min(tBoundsMax, nextTY);
                        tCur = (nextTY > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vy += stepY;
                        voxelIdx += strideY;
                        if (vy == limitY)
                            tCur = tBoundsMax;
                        nextTY += deltaTY;
                    } else {
                        tVoxelExit = std::min(tBoundsMax, nextTZ);
                        tCur = (nextTZ > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vz += stepZ;
                        voxelIdx += strideZ;
                        if (vz == limitZ)
                            tCur = tBoundsMax;
                        nextTZ += deltaTZ;
                    }
                }

                if (maxDensity == 0)
                    continue;

                Float sigma_maj_s = sigma_t0 * maxDensity;
                Float invSigmaMaj = Float(1) / sigma_maj_s;
                SampledSpectrum sigma_maj(sigma_maj_s);
                while (true) {
                    Float t = segTMin - std::log(1 - u) * invSigmaMaj;
                    u = rng.Uniform<Float>();
                    if (t < tVoxelExit) {
                        Point3f pWorld = ray(t);
                        Point3f pGrid = isAffine
                                            ? (oGrid + t * dGrid)
                                            : Point3f(bounds.Offset(
                                                  renderFromMedium.ApplyInverse(pWorld)));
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
                                                 BlackbodySpectrum(temp).Sample(lambda);
                                    } else {
                                        le = scale * Le_base;
                                    }
                                }
                            }
                        }
                        MediumProperties mp{sigma_a_base * d, sigma_s_base * d, &phase, le};
                        if (!callback(pWorld, mp, sigma_maj, one))
                            return one;
                        segTMin = t;
                    } else {
                        break;
                    }
                }
            }
            return one;
        }
#endif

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
#ifndef PBRT_CONSERVATIVE_FP
                    Point3f pGrid = isAffine
                                        ? (oGrid + t * dGrid)
                                        : Point3f(bounds.Offset(
                                              renderFromMedium.ApplyInverse(pWorld)));
#else
                    Point3f pGrid =
                        Point3f(bounds.Offset(renderFromMedium.ApplyInverse(pWorld)));
#endif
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
                                             BlackbodySpectrum(temp).Sample(lambda);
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
        tMax *= Length(ray.d);
        ray.d = Normalize(ray.d);

        Float raytMax = tMax;
        Ray rayMed = renderFromMedium.ApplyInverse(ray, &raytMax);
        Float tMin, tBoundsMax;
        if (!bounds.IntersectP(rayMed.o, rayMed.d, raytMax, &tMin, &tBoundsMax))
            return SampledSpectrum(1.f);
        DCHECK_LE(tBoundsMax, raytMax);

#ifndef PBRT_CONSERVATIVE_FP
        auto convertUnbounded = [=] PBRT_CPU_GPU(RGBUnboundedSpectrum s) {
            return s.Sample(lambda);
        };
        auto convertIlluminant = [=] PBRT_CPU_GPU(RGBIlluminantSpectrum s) {
            return s.Sample(lambda);
        };
        const SquareMatrix<4> &mInv = renderFromMedium.GetInverseMatrix();
        const bool isAffine = (mInv[3][0] == 0 && mInv[3][1] == 0 &&
                               mInv[3][2] == 0 && mInv[3][3] == 1);
        Vector3f diag = bounds.Diagonal();
        Point3f oGrid(0, 0, 0);
        Vector3f dGrid(0, 0, 0);
        if (isAffine) {
            oGrid = Point3f(bounds.Offset(rayMed.o));
            dGrid = Vector3f(rayMed.d.x / diag.x, rayMed.d.y / diag.y,
                             rayMed.d.z / diag.z);
        }

        // RGBGridMedium always uses achromatic majorant sigma_t = 1, so T_maj is
        // spectrally uniform and cancels in ratio/delta tracking!
        const Float *gridVoxels = majorantGrid.voxels.data();
        const Point3i res = majorantGrid.res;
        Vector3f mDiag = majorantGrid.bounds.Diagonal();
        Ray rayGrid(Point3f(majorantGrid.bounds.Offset(rayMed.o)),
                    Vector3f(rayMed.d.x / mDiag.x, rayMed.d.y / mDiag.y,
                             rayMed.d.z / mDiag.z));
        Point3f gridIntersect = rayGrid(tMin);
        int vx, vy, vz, stepX, stepY, stepZ, limitX, limitY, limitZ;
        Float nextTX, nextTY, nextTZ, deltaTX, deltaTY, deltaTZ;
        auto initAxis = [&](int axis, int &v, int &st, int &lim, Float &nextT,
                            Float &dt) {
            int r = res[axis];
            v = Clamp(gridIntersect[axis] * r, 0, r - 1);
            Float d = rayGrid.d[axis];
            dt = 1 / (std::abs(d) * r);
            if (d == -0.f)
                d = 0.f;
            if (d >= 0) {
                nextT = tMin + (Float(v + 1) / r - gridIntersect[axis]) / d;
                st = 1;
                lim = r;
            } else {
                nextT = tMin + (Float(v) / r - gridIntersect[axis]) / d;
                st = -1;
                lim = -1;
            }
        };
        initAxis(0, vx, stepX, limitX, nextTX, deltaTX);
        initAxis(1, vy, stepY, limitY, nextTY, deltaTY);
        initAxis(2, vz, stepZ, limitZ, nextTZ, deltaTZ);

        const int strideX = stepX;
        const int strideY = stepY * res.x;
        const int strideZ = stepZ * res.x * res.y;
        int voxelIdx = vx + res.x * (vy + res.y * vz);
        const SampledSpectrum one(1.f);
        Float tCur = tMin;
        while (tCur < tBoundsMax) {
            Float majVal = gridVoxels[voxelIdx];
            Float segTMin = tCur;
            Float tVoxelExit;
            if (nextTX < nextTY) {
                if (nextTX < nextTZ) {
                    tVoxelExit = std::min(tBoundsMax, nextTX);
                    tCur = (nextTX > tBoundsMax) ? tBoundsMax : tVoxelExit;
                    vx += stepX;
                    voxelIdx += strideX;
                    if (vx == limitX)
                        tCur = tBoundsMax;
                    nextTX += deltaTX;
                } else {
                    tVoxelExit = std::min(tBoundsMax, nextTZ);
                    tCur = (nextTZ > tBoundsMax) ? tBoundsMax : tVoxelExit;
                    vz += stepZ;
                    voxelIdx += strideZ;
                    if (vz == limitZ)
                        tCur = tBoundsMax;
                    nextTZ += deltaTZ;
                }
            } else {
                if (nextTY < nextTZ) {
                    tVoxelExit = std::min(tBoundsMax, nextTY);
                    tCur = (nextTY > tBoundsMax) ? tBoundsMax : tVoxelExit;
                    vy += stepY;
                    voxelIdx += strideY;
                    if (vy == limitY)
                        tCur = tBoundsMax;
                    nextTY += deltaTY;
                } else {
                    tVoxelExit = std::min(tBoundsMax, nextTZ);
                    tCur = (nextTZ > tBoundsMax) ? tBoundsMax : tVoxelExit;
                    vz += stepZ;
                    voxelIdx += strideZ;
                    if (vz == limitZ)
                        tCur = tBoundsMax;
                    nextTZ += deltaTZ;
                }
            }

            if (majVal == 0)
                continue;
            Float invMaj = Float(1) / majVal;
            SampledSpectrum sigma_maj(majVal);
            while (true) {
                Float t = segTMin - std::log(1 - u) * invMaj;
                u = rng.Uniform<Float>();
                if (t < tVoxelExit) {
                    Point3f pWorld = ray(t);
                    Point3f pGrid =
                        isAffine ? Point3f(oGrid.x + t * dGrid.x, oGrid.y + t * dGrid.y,
                                           oGrid.z + t * dGrid.z)
                                 : Point3f(bounds.Offset(renderFromMedium.ApplyInverse(pWorld)));
                    SampledSpectrum sa =
                        sigmaScale * (sigma_aGrid ? sigma_aGrid->Lookup(pGrid, convertUnbounded)
                                                  : one);
                    SampledSpectrum ss =
                        sigmaScale * (sigma_sGrid ? sigma_sGrid->Lookup(pGrid, convertUnbounded)
                                                  : one);
                    SampledSpectrum le(0.f);
                    if constexpr (EvalEmission) {
                        if (LeGrid && LeScale > 0)
                            le = LeScale * LeGrid->Lookup(pGrid, convertIlluminant);
                    }
                    MediumProperties mp{sa, ss, &phase, le};
                    if (!callback(pWorld, mp, sigma_maj, one))
                        return one;
                    segTMin = t;
                } else {
                    break;
                }
            }
        }
        return one;
#else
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
#endif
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
#if defined(__clang__) && defined(__x86_64__) && !defined(_WIN32)
#define PBRT_NVDB_PRESERVE_ALL __attribute__((noinline, cold, preserve_all))
#elif defined(__GNUC__) || defined(__clang__)
#define PBRT_NVDB_PRESERVE_ALL __attribute__((noinline, cold))
#else
#define PBRT_NVDB_PRESERVE_ALL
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

    PBRT_NVDB_PRESERVE_ALL static float SampleNanoVDBTrilinearSlow(
        const FastNanoVDBAccessor &facc, nanovdb::Vec3<float> pIndex) {
        return nanovdb::SampleFromVoxels<nanovdb::DefaultReadAccessor<float>, 1, false>(
            facc.acc)(pIndex);
    }

    PBRT_NVDB_PRESERVE_ALL static const float *ProbeNanoVDBLeafSlow(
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
    PBRT_NVDB_PRESERVE_ALL static float SampleNanoVDBFace(
        FastNanoVDBAccessor &facc, nanovdb::Vec3<float> p, int ix, int iy, int iz) {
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
        float wx = p[0] - ix, wy = p[1] - iy, wz = p[2] - iz;
        auto lerpZ = [wz](const float *v) { return v[0] + wz * (v[1] - v[0]); };
        auto crossZ = [=](int i) { return lo[i] + wz * (hi[i] - lo[i]); };
        float c00 = dz ? crossZ(0) : lerpZ(lo);
        float c01 = dz ? crossZ(8) : lerpZ(dy ? hi : lo + 8);
        float c10 = dz ? crossZ(64) : lerpZ(dx ? hi : lo + 64);
        float c11 = dz ? crossZ(72) : lerpZ(hi + (dx ? 8 : 64));
        float c0 = c00 + wy * (c01 - c00);
        float c1 = c10 + wy * (c11 - c10);
        return c0 + wx * (c1 - c0);
    }

    static inline float SampleNanoVDBTrilinear(
        FastNanoVDBAccessor &facc, nanovdb::Vec3<float> pIndex) {
        float fx = std::floor(pIndex[0]);
        float fy = std::floor(pIndex[1]);
        float fz = std::floor(pIndex[2]);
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
            float wx = pIndex[0] - fx;
            float wy = pIndex[1] - fy;
            float wz = pIndex[2] - fz;
            float c00 = v[0] + wz * (v[1] - v[0]);
            float c01 = v[8] + wz * (v[9] - v[8]);
            float c10 = v[64] + wz * (v[65] - v[64]);
            float c11 = v[72] + wz * (v[73] - v[72]);
            float c0 = c00 + wy * (c01 - c00);
            float c1 = c10 + wy * (c11 - c10);
            return c0 + wx * (c1 - c0);
        }
        return SampleNanoVDBFace(facc, pIndex, ix, iy, iz);
    }
#undef PBRT_NVDB_PRESERVE_ALL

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

        nanovdb::Vec3<float> pIndex =
            densityFloatGrid->worldToIndexF(nanovdb::Vec3<float>(p.x, p.y, p.z));
#ifdef PBRT_IS_GPU_CODE
        using Sampler = nanovdb::SampleFromVoxels<nanovdb::FloatGrid::TreeType, 1, false>;
        Float d = Sampler(densityFloatGrid->tree())(pIndex);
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
        // Normalize ray direction and update _tMax_ accordingly
        tMax *= Length(ray.d);
        ray.d = Normalize(ray.d);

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

#ifndef PBRT_CONSERVATIVE_FP
        const SquareMatrix<4> &mInv = renderFromMedium.GetInverseMatrix();
        const bool isAffine = (mInv[3][0] == 0 && mInv[3][1] == 0 &&
                               mInv[3][2] == 0 && mInv[3][3] == 1);
        nanovdb::Vec3<float> oDensIdx(0.f), dDensIdx(0.f);
        nanovdb::Vec3<float> oTempIdx(0.f), dTempIdx(0.f);
        if (isAffine) {
            Point3f oMed = renderFromMedium.ApplyInverse(ray.o);
            Vector3f dMed = renderFromMedium.ApplyInverse(ray.d);
            oDensIdx = densityFloatGrid->worldToIndexF(
                nanovdb::Vec3<float>(oMed.x, oMed.y, oMed.z));
            dDensIdx = densityFloatGrid->worldToIndexDirF(
                nanovdb::Vec3<float>(dMed.x, dMed.y, dMed.z));
            if constexpr (EvalEmission) {
                if (hasEmission) {
                    oTempIdx = temperatureFloatGrid->worldToIndexF(
                        nanovdb::Vec3<float>(oMed.x, oMed.y, oMed.z));
                    dTempIdx = temperatureFloatGrid->worldToIndexDirF(
                        nanovdb::Vec3<float>(dMed.x, dMed.y, dMed.z));
                }
            }
        }

        // Register-resident 64^3 DDA achromatic fast path: skips empty cells and
        // eliminates FastExp4 completely because T_maj / T_maj[0] == 1 identically.
        const bool isAchromatic = (sigma_t[0] == sigma_t[1] && sigma_t[0] == sigma_t[2] &&
                                   sigma_t[0] == sigma_t[3]);
        if (isAchromatic) {
            const Float sigma_t0 = sigma_t[0];
            if (sigma_t0 == 0)
                return SampledSpectrum(1.f);

            const Float *gridVoxels = majorantGrid.voxels.data();
            const Point3i res = majorantGrid.res;
            const bool is64 = (res.x == 64 && res.y == 64 && res.z == 64);

            Vector3f diag = majorantGrid.bounds.Diagonal();
            Ray rayGrid(Point3f(majorantGrid.bounds.Offset(rayMed.o)),
                        Vector3f(rayMed.d.x / diag.x, rayMed.d.y / diag.y,
                                 rayMed.d.z / diag.z));
            Point3f gridIntersect = rayGrid(tMin);
            int vx, vy, vz, stepX, stepY, stepZ, limitX, limitY, limitZ;
            Float nextTX, nextTY, nextTZ, deltaTX, deltaTY, deltaTZ;
            auto initAxis = [&](int axis, int &v, int &st, int &lim, Float &nextT,
                                Float &dt) {
                int r = res[axis];
                v = Clamp(gridIntersect[axis] * r, 0, r - 1);
                Float d = rayGrid.d[axis];
                dt = 1 / (std::abs(d) * r);
                if (d == -0.f)
                    d = 0.f;
                if (d >= 0) {
                    nextT = tMin + (Float(v + 1) / r - gridIntersect[axis]) / d;
                    st = 1;
                    lim = r;
                } else {
                    nextT = tMin + (Float(v) / r - gridIntersect[axis]) / d;
                    st = -1;
                    lim = -1;
                }
            };
            initAxis(0, vx, stepX, limitX, nextTX, deltaTX);
            initAxis(1, vy, stepY, limitY, nextTY, deltaTY);
            initAxis(2, vz, stepZ, limitZ, nextTZ, deltaTZ);

            const int strideX = stepX;
            const int strideY = is64 ? (stepY << 6) : (stepY * res.x);
            const int strideZ = is64 ? (stepZ << 12) : (stepZ * res.x * res.y);
            int voxelIdx = is64 ? (vx | (vy << 6) | (vz << 12))
                                : (vx + res.x * (vy + res.y * vz));
            const SampledSpectrum one(1.f);
            Float tCur = tMin;
            while (tCur < tBoundsMax) {
                Float maxDensity = gridVoxels[voxelIdx];
                Float segTMin = tCur;
                Float tVoxelExit;
                if (nextTX < nextTY) {
                    if (nextTX < nextTZ) {
                        tVoxelExit = std::min(tBoundsMax, nextTX);
                        tCur = (nextTX > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vx += stepX;
                        voxelIdx += strideX;
                        if (vx == limitX)
                            tCur = tBoundsMax;
                        nextTX += deltaTX;
                    } else {
                        tVoxelExit = std::min(tBoundsMax, nextTZ);
                        tCur = (nextTZ > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vz += stepZ;
                        voxelIdx += strideZ;
                        if (vz == limitZ)
                            tCur = tBoundsMax;
                        nextTZ += deltaTZ;
                    }
                } else {
                    if (nextTY < nextTZ) {
                        tVoxelExit = std::min(tBoundsMax, nextTY);
                        tCur = (nextTY > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vy += stepY;
                        voxelIdx += strideY;
                        if (vy == limitY)
                            tCur = tBoundsMax;
                        nextTY += deltaTY;
                    } else {
                        tVoxelExit = std::min(tBoundsMax, nextTZ);
                        tCur = (nextTZ > tBoundsMax) ? tBoundsMax : tVoxelExit;
                        vz += stepZ;
                        voxelIdx += strideZ;
                        if (vz == limitZ)
                            tCur = tBoundsMax;
                        nextTZ += deltaTZ;
                    }
                }

                if (maxDensity == 0)
                    continue;

                Float sigma_maj_s = sigma_t0 * maxDensity;
                Float invSigmaMaj = Float(1) / sigma_maj_s;
                SampledSpectrum sigma_maj(sigma_maj_s);
                while (true) {
                    Float t = segTMin - std::log(1 - u) * invSigmaMaj;
                    u = rng.Uniform<Float>();
                    if (t < tVoxelExit) {
                        Point3f pWorld = ray(t);
                        nanovdb::Vec3<float> pDensIdx;
                        Point3f pMed;
                        if (isAffine) {
                            float tf = float(t);
                            pDensIdx = nanovdb::Vec3<float>(
                                oDensIdx[0] + tf * dDensIdx[0],
                                oDensIdx[1] + tf * dDensIdx[1],
                                oDensIdx[2] + tf * dDensIdx[2]);
                        } else {
                            pMed = renderFromMedium.ApplyInverse(pWorld);
                            pDensIdx = densityFloatGrid->worldToIndexF(
                                nanovdb::Vec3<float>(pMed.x, pMed.y, pMed.z));
                        }
#ifdef PBRT_IS_GPU_CODE
                        using Sampler =
                            nanovdb::SampleFromVoxels<nanovdb::FloatGrid::TreeType, 1,
                                                      false>;
                        Float d = Sampler(densityFloatGrid->tree())(pDensIdx);
#else
                        Float d = SampleNanoVDBTrilinear(densityAcc, pDensIdx);
#endif
                        SampledSpectrum le(0.f);
                        if constexpr (EvalEmission) {
                            if (hasEmission) {
                                nanovdb::Vec3<float> pTempIdx;
                                if (isAffine) {
                                    float tf = float(t);
                                    pTempIdx = nanovdb::Vec3<float>(
                                        oTempIdx[0] + tf * dTempIdx[0],
                                        oTempIdx[1] + tf * dTempIdx[1],
                                        oTempIdx[2] + tf * dTempIdx[2]);
                                } else {
                                    pTempIdx = temperatureFloatGrid->worldToIndexF(
                                        nanovdb::Vec3<float>(pMed.x, pMed.y, pMed.z));
                                }
#ifdef PBRT_IS_GPU_CODE
                                Float temp =
                                    Sampler(temperatureFloatGrid->tree())(pTempIdx);
#else
                                Float temp = SampleNanoVDBTrilinear(*tempAcc, pTempIdx);
#endif
                                temp = (temp - temperatureOffset) * temperatureScale;
                                if (temp > 100.f)
                                    le = LeScale * BlackbodySpectrum(temp).Sample(lambda);
                            }
                        }

                        MediumProperties mp{sigma_a_base * d, sigma_s_base * d, &phase,
                                            le};
                        if (!callback(pWorld, mp, sigma_maj, one))
                            return one;
                        segTMin = t;
                    } else {
                        break;
                    }
                }
            }
            return one;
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
                    nanovdb::Vec3<float> pDensIdx;
#ifndef PBRT_CONSERVATIVE_FP
                    Point3f pMed;
                    if (isAffine) {
                        float tf = float(t);
                        pDensIdx = nanovdb::Vec3<float>(oDensIdx[0] + tf * dDensIdx[0],
                                                        oDensIdx[1] + tf * dDensIdx[1],
                                                        oDensIdx[2] + tf * dDensIdx[2]);
                    } else {
                        pMed = renderFromMedium.ApplyInverse(pWorld);
                        pDensIdx = densityFloatGrid->worldToIndexF(
                            nanovdb::Vec3<float>(pMed.x, pMed.y, pMed.z));
                    }
#else
                    Point3f pMed = renderFromMedium.ApplyInverse(pWorld);
                    pDensIdx = densityFloatGrid->worldToIndexF(
                        nanovdb::Vec3<float>(pMed.x, pMed.y, pMed.z));
#endif

#ifdef PBRT_IS_GPU_CODE
                    using Sampler =
                        nanovdb::SampleFromVoxels<nanovdb::FloatGrid::TreeType, 1, false>;
                    Float d = Sampler(densityFloatGrid->tree())(pDensIdx);
#else
                    Float d = SampleNanoVDBTrilinear(densityAcc, pDensIdx);
#endif

                    SampledSpectrum le(0.f);
                    if constexpr (EvalEmission) {
                        if (hasEmission) {
                            nanovdb::Vec3<float> pTempIdx;
#ifndef PBRT_CONSERVATIVE_FP
                            if (isAffine) {
                                float tf = float(t);
                                pTempIdx =
                                    nanovdb::Vec3<float>(oTempIdx[0] + tf * dTempIdx[0],
                                                         oTempIdx[1] + tf * dTempIdx[1],
                                                         oTempIdx[2] + tf * dTempIdx[2]);
                            } else {
                                pTempIdx = temperatureFloatGrid->worldToIndexF(
                                    nanovdb::Vec3<float>(pMed.x, pMed.y, pMed.z));
                            }
#else
                            pTempIdx = temperatureFloatGrid->worldToIndexF(
                                nanovdb::Vec3<float>(pMed.x, pMed.y, pMed.z));
#endif
#ifdef PBRT_IS_GPU_CODE
                            Float temp = Sampler(temperatureFloatGrid->tree())(pTempIdx);
#else
                            Float temp = SampleNanoVDBTrilinear(*tempAcc, pTempIdx);
#endif
                            temp = (temp - temperatureOffset) * temperatureScale;
                            if (temp > 100.f)
                                le = LeScale * BlackbodySpectrum(temp).Sample(lambda);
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
        nanovdb::Vec3<float> pIndex =
            temperatureFloatGrid->worldToIndexF(nanovdb::Vec3<float>(p.x, p.y, p.z));
#ifdef PBRT_IS_GPU_CODE
        using Sampler = nanovdb::SampleFromVoxels<nanovdb::FloatGrid::TreeType, 1, false>;
        Float temp = Sampler(temperatureFloatGrid->tree())(pIndex);
#else
        Float temp = SampleNanoVDBTrilinear(GetTempAccessor(temperatureFloatGrid), pIndex);
#endif
        temp = (temp - temperatureOffset) * temperatureScale;
        if (temp <= 100.f)
            return SampledSpectrum(0.f);
        return LeScale * BlackbodySpectrum(temp).Sample(lambda);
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
        // Normalize ray direction and update _tMax_ accordingly
        tMax *= Length(ray.d);
        ray.d = Normalize(ray.d);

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
