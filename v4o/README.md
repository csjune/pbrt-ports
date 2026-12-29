# pbrt-v4o (Optimized Standalone C++ Port)

The v4o CPU renderer is a standalone C++ fork of [pbrt-v4](https://github.com/mmp/pbrt-v4).
It vendors the dependencies in `src/ext/` and builds both FP32 and FP64
renderers, the CPU wavefront integrator and the companion tools.
The [pinned fork](../docs/V4_REFERENCE.md) provides the reference for pixel comparisons.

## Key Optimizations

- **Build & Toolchain (`CMakeLists.txt`)**:
  - The renderer targets C++20. Linux Clang Release builds use full LTO and `ld.lld`. Portable x86 builds select AVX2 and FMA kernels at runtime.
  - GCC and Clang disable implicit contraction with `-ffp-contract=off`. In particular, the two steps in `SampleVisibleWavelengths` keep the FP32 endpoint at 830 nm with a nonzero density. Profile-guided builds use the same rounding policy.
  - `SPPMIntegrator` uses deterministic chunked deposit replay (64 photons/block, 128 blocks/batch, 4,096 deposits/block, overflow re-trace; verified by `tools/check_sppm.py`) and rejects SPPM + `Film "spectral"` before rendering with exit code 1 (`tools/check_film_cli.py`). `MLTIntegrator` guards bootstrap table size against 32-bit overflow (`tools/check_transport_cli.py`).
  - Automatic [Release PGO](../tools/README.md#automatic-release-pgo) for native Linux builds with Clang 18+; optional manual `GENERATE` / `USE` modes.
- **8-Wide MBVH8, Inline Triangle/Curve Blocks & Fast Scene Build (`cpu/aggregates.h/.cpp`, `util/mesh.cpp`, `parser.cpp`)**:
  - The eight-wide MBVH8 traversal retains the original binary split order and leaf boundaries. This preserves the reference surface at equal distance, including masked triangles and mixed-shape leaves.
  - Packs leaves into zero-spill SoA **`Tri8Block`** batches (AVX2 Woop-Benthin-Wald watertight intersection with outlined cold hit tails, deferred `SurfaceInteraction`, and any-hit `IntersectP`), 64B SoA **`HotCurve`** Bezier leaves, and **`HotInstance`** TLAS→BLAS dispatch, plus parallel `TriQuadMesh::Refine`, `std::from_chars` array parsing, and bulk little-endian binary PLY loading.
- **L2-Resident CPU Tiled `--wavefront` (`wavefront/cpu_tiled.cpp`, `media.cpp`, `integrator.cpp`)**:
  - Offline CPU `--wavefront` bypasses the ∼50 MB global wavefront queue allocations and runs 8×8 tile × 4-sample batches (≤256 rays, ∼350 KB L2-resident per worker) with zero global barriers, zero atomic queue pushes, lazy `GenerateRaySamples`, direct `Primitive` intersection, and material-batched evaluation.
  - The medium queues preserve path depth across interfaces and separate camera samples from transport samples. The [comparison suite](../docs/V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork) covers transmission, medium vertices and escaped or emitted radiance.
- **Separable 1D+1D AVX2 FMA `FLIP` (`src/ext/flip/flip.cpp`)**:
  - Replaces the 2D 51×51 spatial/feature convolutions with mathematically exact separable 1D+1D even/odd AVX2 FMA passes over planar float buffers, a persistent RAII thread pool, minimax `sRGB2Linear`, 8-wide AVX2 Halley `cbrt`, and fused `YCxCz -> Lab + Hunt + HyAB` evaluation (falls back to the exact 2D path when `PBRT_CONSERVATIVE_FP=ON`).
- **SIMD Spectral Math, Shading, Geometry & Sampling**:
  - Hardware F16C conversions and SIMD spectrum operations retain the rounding order of the reference for wavelength sampling, CIE lookup and sensor conversion.
  - 16-way flat `TaggedPointer::Dispatch`, fused `BSDF::f_and_PDF`, `Material::NeedsDifferentials` gating, algebraic `sin²θ` cancellation in `TrowbridgeReitzDistribution::D/Lambda` (`util/scattering.h`), precomputed `HairBxDF` constants + fused single-pass `HairBxDF::Sample_f` (`bxdfs.h/.cpp`).
  - The light sampler caches the rounded bounds of sibling nodes. Sampling and PMF evaluation share `CompactLightBounds::Importance2`. Grid and NanoVDB tracking follow the reference cell traversal order.
  - O(1) bit-twiddle `SobolSample` (dim 0/1) + `FastOwenScrambler::ApplyToReversed` + compact 24-byte `permPacked` (`util/lowdiscrepancy.h`, `samplers.h`).
  - Fast RGB reads preserve the interpolation order of the reference. Point, bilinear, trilinear and EWA filtering use the same scalar channel policy. Textures with non-opaque alpha use that channel. Other textures use luminance or the mean of the linear RGB channels.
  - Lock-free atomic fast-slot `ThreadLocal::Get()`, lock-free chunk dispatch in `ParallelFor`, and 64-byte-aligned block headers with exact address rounding in `pstd::pmr::monotonic_buffer_resource` (`util/parallel.h/.cpp`, `util/pstd.h/.cpp`).

## Build & Test

Supports Linux (`x86-64`, `arm64`), Windows (`x64`, `arm64` via MSVC), and macOS (`arm64` via AppleClang).
Use a C++20 compiler, CMake and Ninja. On Linux install the X11, Wayland
and OpenGL development headers. The reference checks use Clang 23 with
`ld.lld`. Automatic PGO also requires Python 3, a matching `llvm-profdata`
and the compiler-rt profile library.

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

### Compare rendered pixels

Build the matching [pinned v4 reference](../docs/V4_REFERENCE.md) with
the same CPU target and precision. Run the [shared scene suite](../docs/V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork)
from the repository root. Each seed is checked individually, including
the sign of zero. The runner reports the first differing pixel and channel.

```sh
python3 tools/check_render_parity.py v4o/build/pbrt --reference v4/build/pbrt --jobs 2
python3 tools/check_render_parity.py v4o/build-double/pbrt --reference v4/build-double/pbrt --fp64 --jobs 2
```

### Profile-guided builds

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
| `PBRT_PGO_MODE` / `PBRT_PGO_PROFILE` | `AUTO` / empty | Train and use a build-local profile, or choose `OFF`, `GENERATE`, or `USE` with an explicit profile. Training uses atomic counters and preserves default SIMD/MBVH8 kernels (`-ffp-contract=off` is always enforced). See [image comparisons](../docs/OPTIMIZATIONS.md#profile-guided-builds). |
| `PBRT_BOLT_RELOCS` | `OFF` | Linux Clang/GCC: keep relocations only in `pbrt`, for a [separate BOLT step](../tools/README.md#bolt-separate-layout-experiment). Use a dedicated build directory with PGO `OFF` or `USE`, never `GENERATE`. |
| `PBRT_REGENERATE_RGB_TO_SPECTRUM_TABLES` | `OFF` | By default CMake converts the shared canonical [`data/rgbspectrum/*.bin`](../data/rgbspectrum/README.md) tables via `tools/bin_to_rgbspectrum_cpp.py`. Set `ON` to run `rgb2spec_opt` instead. |

### Optional PGO Build Example (Clang)

For custom training, use separate directories. GCC and Clang ≥14 builds
unconditionally enforce `-ffp-contract=off` in both non-PGO and PGO builds, so
PGO keeps `PBRT_CONSERVATIVE_FP=OFF` by default (preserving AVX2 separable
`FLIP` and SIMD spectrum/BVH/light kernels). For an unprofiled comparison, set
`-DPBRT_PGO_MODE=OFF`. Pass `-DPBRT_CONSERVATIVE_FP=ON` only if you explicitly
want the conservative fallback kernels. Clang builds track the contents of the
merged profile, so replacing it at the same path rebuilds the affected objects.
See the [comparison](../docs/OPTIMIZATIONS.md#profile-guided-builds).

```sh
cmake -S v4o -B v4o/build-pgo-gen -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DPBRT_PGO_MODE=GENERATE
ninja -C v4o/build-pgo-gen pbrt imgtool
LLVM_PROFILE_FILE="v4o/build-pgo-gen/pgo_%p_%m.profraw" v4o/build-pgo-gen/pbrt --spp 16 scene.pbrt
llvm-profdata merge -output=v4o/build-pgo-gen/train.profdata v4o/build-pgo-gen/pgo_*.profraw

cmake -S v4o -B v4o/build-pgo-use -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
  -DPBRT_PGO_MODE=USE \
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

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
