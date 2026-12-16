# Cross-Port Optimization Matrix

Feature-by-feature comparison of CPU performance and memory optimizations across the four optimized ports in this repository (`cs/`, `v4o/`, `c/`, `ll/`), compared against upstream [`mmp/pbrt-v4`](https://github.com/mmp/pbrt-v4) (`v4/`).

**Legend:** `✅` Implemented · `⚠️` Partial / alternative trade-off · `❌` Not implemented · `➖` N/A for runtime

## Summary Table

| Category | Optimization | `cs/` (.NET 11) | `v4o/` (C++20) | `c/` (Zero-CRT C23) | `ll/` (LLVM 23 IR) | Notes |
|---|---|:---:|:---:|:---:|:---:|---|
| **BVH & Geometry** | 8-wide quantized BVH (`CWBVH8` / `MBVH8`) + AVX2 watertight `Tri8` | ✅ | ✅ | ✅ | ✅ | 128B 2-cache-line nodes + 288B SoA `Tri8` vertex blocks; compact outlined traversal + stackless leaf-only root |
| **BVH & Geometry** | Dedicated `AlphaTri8` SoA leaf (inline UV + alpha sidecar) | ✅ | ✅ | ✅ | ✅ | Avoids generic primitive fallback on alpha-masked foliage/meshes |
| **BVH & Geometry** | 64B 1-cache-line `HotCurve` + parent-indexed curve ingestion | ✅ | ✅ | ✅ | ✅ | Pre-blossomed control points + quantized `u` range; parent-indexed batches avoid expanded curve arrays |
| **BVH & Geometry** | 64B 1-cache-line inline `HotBLP` / `HotQuad` leaf | ✅ | ✅ | ✅ | ✅ | Inline 64B bilinear patch leaves with alpha-test & deferred SI across all 4 ports |
| **BVH & Geometry** | 2-level TLAS/BLAS instancing + inline `HotInstance` | ✅ | ✅ | ✅ | ✅ | Direct ray transform into shared prototype BLAS with compact raw-hit BLAS traversal |
| **BVH & Geometry** | Deferred `SurfaceInteraction` construction (closest hit only) | ✅ | ✅ | ✅ | ✅ | Evaluates shading normals/partials at most once per ray; unmanaged raw winner in `cs/` (zero hot write barriers) |
| **BVH & Geometry** | Parallel SAH BVH2 + parallel CWBVH8 collapse + parallel displacement | ✅ | ✅ | ✅ | ✅ | Multi-threaded top-frontier binning, 32B indexed build nodes (`v4o/`), LPT subtree scheduling, BFS displace |
| **BVH & Geometry** | O(1)-scratch in-place parallel Hoare BVH partitioning | ⚠️ | ✅ | ⚠️ | ✅ | `v4o/` & `ll/` partition in-place; `cs/` & `c/` use a ping-pong buffer (`c/` frees it before `BVH2` page-faulting) |
| **BVH & Geometry** | Low-RSS geometry & BVH build cleanup | ✅ | ✅ | ✅ | ✅ | Compact prim refs, destructive/consume builds, staged large BLAS builds, early temp frees |
| **BVH & Geometry** | Post-BVH original `mesh->p` vertex array drop *(future)* | ❌ | ❌ | ❌ | ❌ | `Tri8` already embeds vertex positions; dropping `mesh->p` on non-emissive meshes saves ~1.7 GiB steady RSS on `kroken` |
| **Shading & Math** | Full-importance `LightBVH` 2-wide SIMD with precomputed sibling constants | ✅ | ✅ | ✅ | ✅ | Exact upstream directional/normal cone importance in `Sample` & `PMF` with decoded sibling-pair constants |
| **Shading & Math** | 4-wide SIMD `SampledSpectrum` + vectorized `FastExp4` | ✅ | ✅ | ✅ | ✅ | `Vector128<float>` / `__m128` / `<4 x float>` / `f32x4` hero-wavelength math |
| **Shading & Math** | 4-lobe SIMD `HairBxDF` + pre-baked melanin attenuation | ✅ | ✅ | ✅ | ✅ | Vectorized longitudinal/azimuthal lobes (`R`, `TT`, `TRT`, `TRRT+`) |
| **Shading & Math** | `Diffuse` world-space fast path + deferred/compact `LayeredBxDF` + 4-wide `FrComplex` | ✅ | ✅ | ✅ | ✅ | Skips frame transforms on diffuse, defers expensive layered PDF past visibility, prepared per-hit shading (`ll/`) |
| **Integrator & Sampling** | CPU Path/VolPath ray-differential skip + `!hasMedia` fast path + const spectrum pre-bake | ✅ | ✅ | ✅ | ✅ | Skips differentials when no filtered textures exist; bypasses media dispatch in vacuum scenes |
| **Integrator & Sampling** | CPU tiled Wavefront integrator (`--wavefront`) | ✅ | ✅ | ✅ | ✅ | Cache-resident SoA per-tile ray queues on CPU |
| **Integrator & Sampling** | 8-dimensional transposed SIMD Sobol + pixel/Morton sampler cache | ✅ | ✅ | ✅ | ✅ | Bit-exact 8-wide transposed direction-matrix Sobol + `FastOwen8` + per-pixel Morton/Halton metadata cache |
| **Integrator & Sampling** | Lock-free per-tile `RGBFilm` flush | ✅ | ✅ | ✅ | ✅ | Eliminates per-sample atomic/mutex contention during film splatting |
| **Integrator & Sampling** | Primary-ray 4/8-wide Ray Packet traversal *(future)* | ❌ | ❌ | ❌ | ❌ | Coherent camera-ray packet traversal not yet implemented in any port |
| **Textures & Media** | Compact `u8`/`f16` MIPMap + parallel pyramid + SIMD EWA/Bilerp + `IsPow2` wrap | ✅ | ✅ | ✅ | ✅ | Zero-copy/pooled PNG→level-0 ingest, single-channel scalar filtering, up to 4x–5x texture RSS savings |
| **Textures & Media** | NanoVDB `ReadAccessor` reuse + 2-leaf boundary fast path + achromatic tracking | ✅ | ✅ | ✅ | ✅ | Persistent cached accessor, single-axis 2-leaf trilinear, specialized non-emissive delta/ratio tracking |
| **Textures & Media** | Inline zero-alloc 3D DDA `RGBGridMedium` majorant iterator | ✅ | ✅ | ✅ | ✅ | Stack-allocated SIMD-initialized 3D DDA empty-voxel skipping without heap or virtual overhead |
| **Textures & Media** | Non-blocking parallel asset, texture, and PLY loading + streaming parser | ✅ | ✅ | ✅ | ✅ | Bounded worker pools, SIMD PNG/Adler-32, streaming UTF-8 parser (`cs/`), parallel PLY/MIPMap |
| **Runtime & Build** | Transparent Huge Pages (`madvise(MADV_HUGEPAGE)`) for large allocations | ✅ | ✅ | ✅ | ✅ | Page-aligned `MADV_HUGEPAGE` on dense `>= 2 MiB` BVH/mesh/texture allocations on Linux across all 4 ports |
| **Runtime & Build** | `preserve_all` calling convention for hot NanoVDB probes | ➖ | ✅ | ✅ | ✅ | Cold NanoVDB leaf-miss/boundary probes preserve caller registers (`preserve_allcc` / `__attribute__((preserve_all))`) |
| **Runtime & Build** | LTO / aggressive inlining / Zero-CRT (`NeededLibraries: []`) | ✅ | ✅ | ✅ | ✅ | `.NET 11` Dynamic Tiered PGO (`cs/`), Clang 23 ThinLTO (`v4o/`, `c/`), LLVM 23 Full LTO (`ll/`); `c/` & `ll/` are Zero-CRT |
| **Runtime & Build** | Profile-Guided Optimization (PGO) / BOLT *(future)* | ✅ | ❌ | ❌ | ❌ | `.NET 11` enables Dynamic PGO by default; static PGO/BOLT not yet wired for `v4o/`, `c/`, `ll/` |

## Remaining Cross-Port Trade-offs

All portable runtime and micro-architectural optimizations are now aligned across `cs/`, `v4o/`, `c/`, and `ll/`. Only two structural trade-offs differ by design:

1. **O(1)-scratch in-place parallel Hoare BVH partition** — [`v4o/src/pbrt/cpu/aggregates.cpp`](v4o/src/pbrt/cpu/aggregates.cpp) and [`ll/lib/core/bvh.ll`](ll/lib/core/bvh.ll) partition in-place; [`cs/src/Pbrt/Cpu/MBVH8.cs`](cs/src/Pbrt/Cpu/MBVH8.cs) and [`c/src/geo/bvh.c`](c/src/geo/bvh.c) use a streaming ping-pong buffer (`c/` frees it prior to `BVH2` page-faulting so Peak RSS is unaffected).
2. **Dynamic vs. Static PGO** — `.NET 11` (`cs/`) enables Dynamic PGO automatically at runtime, whereas AOT native builds (`v4o/`, `c/`, `ll/`) intentionally omit scene-specific static PGO/BOLT profiles to keep cross-scene benchmarks fair.

## Unimplemented Future Candidates

- **Post-BVH `mesh->p` vertex drop**: Release original triangle vertex buffers on non-emissive meshes once `Tri8` blocks are packed (saves ~1.7 GiB steady-state RSS on `kroken`).
- **Static PGO / BOLT**: Add optional profile-guided build targets for Clang 23 / LLVM 23 (`v4o/`, `c/`, `ll/`).
- **Primary-ray packets**: Coherent 4/8-wide camera-ray packet traversal for CPU cache efficiency.
