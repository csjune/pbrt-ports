# pbrt-v4o (Optimized Standalone C++ Port)

An aggressively optimized, standalone C++17 fork of [pbrt-v4](https://github.com/mmp/pbrt-v4) inside `pbrt-ports`. All third-party dependencies (`src/ext/`, including `flip`, `skymodel`, and `openvdb/nanovdb`) are vendored directly without nested submodules so the entire CPU rendering and image-diff pipeline can be optimized end-to-end while keeping full `pbrt-v4` feature parity (all integrators, `--wavefront`, `PBRT_FLOAT_AS_DOUBLE`, and all companion CLI tools).

## Key Optimizations

- **Build & Toolchain (`CMakeLists.txt`)**:
  - C++17, Clang 23 Full LTO + `ld.lld` (`--icf=safe`, `--lto-O3`), hidden visibility, `-fno-math-errno -fno-trapping-math -fno-plt -fomit-frame-pointer`, Release builds without `-rdynamic`, runtime AVX2+FMA multi-versioning (`[[gnu::target("avx2,fma")]]`) for portable builds, and unified optimization flags across `pbrt_lib`, `flip_lib`, `sky_lib`, and `pspec`.
  - GCC and Clang ≥14 builds unconditionally disable implicit FP contraction (`-ffp-contract=off`) to keep rounding independent of compiler defaults and cross-file inlining. Explicit FMA remains available (`SampleVisibleWavelengths` uses explicit `FMA` so `u = 1` stays above `Lambda_max` with zero PDF, matching upstream FMA builds). PGO additionally enables conservative geometry, lighting and FLIP kernels.
  - `SPPMIntegrator` uses deterministic chunked deposit replay (64 photons/block, 128 blocks/batch, 4,096 deposits/block, overflow re-trace; verified by `tools/check_sppm.py`) and rejects SPPM + `Film "spectral"` before rendering with exit code 1 (`tools/check_film_cli.py`). `MLTIntegrator` guards bootstrap table size against 32-bit overflow (`tools/check_transport_cli.py`).
  - Automatic [Release PGO](../tools/README.md#automatic-release-pgo) for native Linux builds with Clang 18+; optional manual `GENERATE` / `USE` modes.
- **8-Wide MBVH8, Inline Triangle/Curve Blocks & Fast Scene Build (`cpu/aggregates.h/.cpp`, `util/mesh.cpp`, `parser.cpp`)**:
  - Collapses the SAH binary BVH (built with 32B SIMD bounds + ping-pong parallel top-splits + LPT scheduling) into 64-byte-aligned 8-wide **MBVH8** nodes (256 B = 4 cache lines) with AVX2 8-wide slab tests (6-FMA fast path guarded against axis-aligned `0 * Inf` NaNs) and front-to-back `tMin`-pruned traversal.
  - Packs leaves into zero-spill SoA **`Tri8Block`** batches (AVX2 Woop-Benthin-Wald watertight intersection with outlined cold hit tails, deferred `SurfaceInteraction`, and any-hit `IntersectP`), 64B SoA **`HotCurve`** Bezier leaves, and **`HotInstance`** TLAS→BLAS dispatch, plus parallel `TriQuadMesh::Refine`, `std::from_chars` array parsing, and bulk little-endian binary PLY loading.
- **L2-Resident CPU Tiled `--wavefront` (`wavefront/cpu_tiled.cpp`, `media.cpp`, `integrator.cpp`)**:
  - Offline CPU `--wavefront` bypasses the ∼50 MB global wavefront queue allocations and runs 8×8 tile × 4-sample batches (≤256 rays, ∼350 KB L2-resident per worker) with zero global barriers, zero atomic queue pushes, lazy `GenerateRaySamples`, direct `Primitive` intersection, and material-batched evaluation.
  - Fixes two upstream `--wavefront` participating-media bugs (`media.cpp` early return at `w.depth == maxDepth` before emitting escaped/area-light radiance and medium interfaces consuming `wavefrontDepth` budget, plus missing `depth` assignment in `MediumSampleQueue::Push(RayWorkItem, Float)`), eliminating the upstream `-2.52%` brightness bias on volumetric scenes.
- **Separable 1D+1D AVX2 FMA `FLIP` (`src/ext/flip/flip.cpp`)**:
  - Replaces the 2D 51×51 spatial/feature convolutions with mathematically exact separable 1D+1D even/odd AVX2 FMA passes over planar float buffers, a persistent RAII thread pool, minimax `sRGB2Linear`, 8-wide AVX2 Halley `cbrt`, and fused `YCxCz -> Lab + Hunt + HyAB` evaluation (falls back to the exact 2D path when `PBRT_CONSERVATIVE_FP=ON`).
- **SIMD Spectral Math, Shading, Geometry & Sampling**:
  - Hardware F16C `Half <-> float` (`util/float.h`), SSE2/AVX2 `SampledSpectrum` / `DenselySampledSpectrum` / `FastExp4` / Cody-Waite `Exp4` / `EvaluateRGBSigmoid4` / `FrComplex` / `RGBToSpectrumTable` trilinear lookup + interleaved `CIE_XYZ` & `PixelSensor` SIMD LUTs (`util/math.h`, `util/color.cpp`, `util/spectrum.h`, `film.h`), and `SampleVisible` `1 - t²` identity.
  - 16-way flat `TaggedPointer::Dispatch`, fused `BSDF::f_and_PDF`, `Material::NeedsDifferentials` gating, algebraic `sin²θ` cancellation in `TrowbridgeReitzDistribution::D/Lambda` (`util/scattering.h`), precomputed `HairBxDF` constants + fused single-pass `HairBxDF::Sample_f` (`bxdfs.h/.cpp`).
  - Shared out-of-line `CompactLightBounds::Importance2` for light selection and PMF evaluation (`lightsamplers.h`), co-located `ImageInfiniteLight` texels + parallel `PiecewiseConstant2D`, and achromatic register-DDA NanoVDB/Grid tracking with active-leaf `majorantGrid`.
  - O(1) bit-twiddle `SobolSample` (dim 0/1) + `FastOwenScrambler::ApplyToReversed` + compact 24-byte `permPacked` (`util/lowdiscrepancy.h`, `samplers.h`).
  - Fast RGB `Image::GetRGB` / `BilerpRGB` / `LookupNearestRGB` + power-of-2 repeat bitmask + `MIPMap::Filter` early exit & EWA row chords + thread-local Ptex LRU cache (`util/image.h`, `util/mipmap.cpp`, `textures.cpp`).
  - Lock-free atomic fast-slot `ThreadLocal::Get()`, lock-free chunk dispatch in `ParallelFor`, and 64-byte-aligned block headers with exact address rounding in `pstd::pmr::monotonic_buffer_resource` (`util/parallel.h/.cpp`, `util/pstd.h/.cpp`).

## Build & Test

Supports Linux (`x86-64`, `arm64`), Windows (`x64`, `arm64` via MSVC), and macOS (`arm64` via AppleClang). Requires a C++17 compiler (Clang 23+ with `ld.lld` recommended on Linux; Clang 18+, GCC, MSVC, and AppleClang also work), CMake, Ninja, and on Linux standard X11/Wayland/OpenGL development headers. ELF linker flags (`-fuse-ld=lld`, `--icf=safe`, `--lto-O3`, `-fno-semantic-interposition`) are guarded to Linux only. Automatic PGO requires Python 3, a matching `llvm-profdata` and the compiler-rt profile library:

```sh
# Standard optimized Release build (Full LTO + automatic PGO + -march=native)
cmake -S v4o -B v4o/build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang \
  -DCMAKE_CXX_COMPILER=clang++
ninja -C v4o/build pbrt imgtool pbrt_test

# Run full unit test suite
ctest --test-dir v4o/build -R pbrt_unit_test --output-on-failure
```

New single-configuration Linux Clang Release directories default to `AUTO`.
To opt in from an existing `OFF` cache, reconfigure once with
`cmake -S v4o -B v4o/build -DPBRT_PGO_MODE=AUTO` and rebuild. Use `OFF` to
skip training. Debug, other compilers, cross builds and multi-config generators
stay unprofiled in `AUTO` mode. No external scenes or downloaded profiles are needed.

### Build Options

| CMake Option | Default | Description |
|---|---|---|
| `PBRT_CONSERVATIVE_FP` | `OFF` | Set `ON` for conservative geometry, lighting and 2D FLIP paths. (`-ffp-contract=off` is always enabled on GCC and Clang ≥14.) This does not ensure identical renders across builds. |
| `PBRT_ENABLE_LTO` | `ON` | Enables Clang Full LTO (plus `ld.lld --icf=safe` when available) or GCC `-flto=auto` in Release builds. |
| `PBRT_USE_THIN_LTO` | `OFF` | Use ThinLTO instead of Full LTO when Clang Release LTO is enabled. |
| `PBRT_BUILD_NATIVE_EXECUTABLE` | `ON` | Passes `-march=native`; set `OFF` for portable CI/distribution binaries. |
| `PBRT_FLOAT_AS_DOUBLE` | `OFF` | Builds with 64-bit `double` `Float` across the renderer. |
| `PBRT_PGO_MODE` / `PBRT_PGO_PROFILE` | `AUTO` / empty | Train and use a build-local profile, or choose `OFF`, `GENERATE`, or `USE` with an explicit profile. Active PGO enables `PBRT_CONSERVATIVE_FP`; training uses atomic counters. See [image comparisons](../docs/OPTIMIZATIONS.md#profile-guided-builds). |
| `PBRT_BOLT_RELOCS` | `OFF` | Linux Clang/GCC: keep relocations only in `pbrt`, for a [separate BOLT step](../tools/README.md#bolt-separate-layout-experiment). Use a dedicated build directory with PGO `OFF` or `USE`, never `GENERATE`. |
| `PBRT_REGENERATE_RGB_TO_SPECTRUM_TABLES` | `OFF` | By default CMake converts the shared canonical [`data/rgbspectrum/*.bin`](../data/rgbspectrum/README.md) tables via `tools/bin_to_rgbspectrum_cpp.py`. Set `ON` to run `rgb2spec_opt` instead. |

### Optional PGO Build Example (Clang)

For custom training, use separate directories. `AUTO` (when active),
`GENERATE` and `USE` enable `PBRT_CONSERVATIVE_FP` even when its cache entry
is `OFF`. For an unprofiled comparison, set `-DPBRT_PGO_MODE=OFF` and
`-DPBRT_CONSERVATIVE_FP=ON`. GCC and Clang ≥14 builds unconditionally enforce
`-ffp-contract=off` in both non-PGO and PGO builds; keeping
`PBRT_CONSERVATIVE_FP=OFF` for non-PGO preserves the AVX2 separable `FLIP` and
SIMD spectrum/BVH/light kernels, while PGO keeps `PBRT_CONSERVATIVE_FP=ON` for
conservative kernel parity until a full PGO repeatability matrix validates
lifting it. With the former `-ffp-contract=fast` setting, PGO
changed decoded pixels even in scenes with repeatable non-PGO renders. The
conservative setting also selects different geometry and lighting kernels;
it does not guarantee deterministic renders. Clang builds track the contents
of the merged profile, so replacing it at the same path rebuilds the affected
objects. See the [comparison](../docs/OPTIMIZATIONS.md#profile-guided-builds).

```sh
cmake -S v4o -B v4o/build-pgo-gen -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DPBRT_CONSERVATIVE_FP=ON -DPBRT_PGO_MODE=GENERATE
ninja -C v4o/build-pgo-gen pbrt imgtool
LLVM_PROFILE_FILE="v4o/build-pgo-gen/pgo_%p_%m.profraw" v4o/build-pgo-gen/pbrt --spp 16 scene.pbrt
llvm-profdata merge -output=v4o/build-pgo-gen/train.profdata v4o/build-pgo-gen/pgo_*.profraw

cmake -S v4o -B v4o/build-pgo-use -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
  -DPBRT_CONSERVATIVE_FP=ON -DPBRT_PGO_MODE=USE \
  -DPBRT_PGO_PROFILE="$PWD/v4o/build-pgo-gen/train.profdata"
ninja -C v4o/build-pgo-use pbrt imgtool pbrt_test
ctest --test-dir v4o/build-pgo-use -R pbrt_unit_test --output-on-failure
```

## Render-time mesh compaction

The renderer CLI enables `--compact-meshes` by default. Use
`--no-compact-meshes` to keep original positions. For library callers,
`PBRTOptions::compactMeshes` still defaults to `false`.

Only complete, non-emissive CPU MBVH8 triangle slabs without
fallback triangle references qualify. Shading reads the same FP32 positions
from the winning opaque or alpha-tested lane. Shared buffers stay live until
the last owner releases them. GPU, scalar and double-precision paths retain
indexed positions.

## Benchmarks

For full apples-to-apples **5-Way Benchmarks**, see the [root README](../README.md#5-way-benchmark).

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
