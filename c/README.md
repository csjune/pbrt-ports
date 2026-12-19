# pbrt-c (Zero-CRT / Zero-libc C23 Port)

A standalone **Zero-CRT, Zero-libc C23** port of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and all 6 companion CLI tools, built with Clang 23 (`-std=c23 -ffreestanding -nostdlib -nodefaultlibs -flto=full`) and `ld.lld`.

Every executable starts from a custom x86-64 `_start` trampoline and talks directly to the Linux kernel via raw syscalls (`clone`/`futex`/`mmap`/`openat`/`read`/`write`/`clock_gettime`/`socket`) with **zero shared library dependencies** (`NeededLibraries: []` — no `libc`, `libm`, `libstdc++`, `libpthread`, `libz`, or `libOpenEXR`). Static lookup tables (~39.5 MB) are embedded directly via C23 `#embed`.

## Feature Set

- **Zero-CRT OS & Runtime (`src/sys/`)**: Direct Linux x86-64 syscalls (`syscall.h`, `_start.S`), 64B-aligned bump/page allocator + `mmap` slab allocator (`mem.c`), futex work-stealing thread pool (`ParallelFor` / `ParallelFor2D`, `thread.c`), bounded formatting/parsing (`io_fmt.c`), freestanding IEEE-754 `libm` (Payne-Hanek `sin`/`cos`/`tan`, double-double `pow`, `expf` with subnormal support, `erfinv`, `math.c`), PCG32 RNG & MurmurHash64A.
- **Zero-CRT Image & Geometry Codecs (`src/codec/`)**: RFC 1951/1950/1952 DEFLATE/zlib/gzip (`deflate.c`), PNG (`png.c`), PFM/QOI/TGA/Radiance HDR (`image.c`), multi-threaded OpenEXR (NONE, RLE, ZIPS, ZIP, PIZ, PXR24, DWAA, DWAB, tiled, multipart, half/float/uint, `exr.c`), Ptex (`ptex.c`), binary/ASCII/gzip PLY with parallel BFS topological displacement (`ply.c`), and NanoVDB grids + 64³ DDA majorant grids (`nanovdb.c`).
- **Spectral Math, Optics, Textures & Cameras (`src/core/`)**: C23 `ext_vector_type(4)` SIMD `SampledSpectrum`, `#embed`-baked CIE 1931 / illuminant / metal / glass / 17 camera sensor / ColorChecker spectra and 4-gamut 64³ Jakob-Hanika `RGBToSpectrumTable` (sRGB, DCI-P3, Rec.2020, ACES2065-1), Halton/Sobol/ZSobol/PMJ02BN/Stratified/Independent samplers, GGX VNDF & Henyey-Greenstein scattering, all BxDFs (including stochastic `LayeredBxDF`, Marschner/Chiang `HairBxDF`, dispersive `DielectricBxDF`, RGL `MeasuredBxDF`), 100×64 `TabulatedBSSRDF` with 47 presets, `MIPMap` (EWA/Trilinear/Bilinear/Point + FP32 pyramid reductions before U8/Half storage), 13 float + 13 spectrum textures + Ptex, `RGB`/`GBuffer`/`Spectral` films, 5 pixel filters, and `Perspective`/`Orthographic`/`Spherical`/`Realistic` cameras.
- **Shapes, Accelerators, Media & Lights (`src/geo/`)**: `TriangleMesh`, `BilinearPatch`, `Sphere`, `Cylinder`, `Disk`, `Curve` (Flat/Cylinder/Ribbon cubic Bézier + `HotCurve`), `LoopSubdiv`; 128B **CWBVH8** with AVX2 `Tri8` / `AlphaTri8` leaves, `HotCurve`, TLAS/BLAS instancing, and BSSRDF probe queries; `Homogeneous`, `UniformGrid`, `NanoVDB`, and `RGBGrid` participating media; all 9 light types (`Point`, `Spot`, `Distant`, `DiffuseArea`, `UniformInfinite`, `ImageInfinite`, `Projection`, `Goniometric`, `PortalImageInfinite`) + compact `LightBVH`.
- **Scene Parser, Materials & Builder (`src/scene/`)**: Fast `.pbrt`/`.pbrt.gz` lexer & recursive parser (`--format`, `--upgrade`, `--toply`), all 13 PBRT-v4 materials (`Diffuse`, `DiffuseTransmission`, `Conductor`, `Dielectric`, `ThinDielectric`, `CoatedDiffuse`, `CoatedConductor`, `Hair`, `Subsurface`, `Measured`, `Mix`, `Interface`, bump/normal/displacement), 2-phase `CameraWorld` scene builder with parallel deduplicated asset loading and parallel BFS displacement.
- **Integrators (`src/integrators/`)**: All 10 CPU integrators + L2-hot per-tile SoA Wavefront path tracer:
  - `path`, `volpath`, `simplepath`, `simplevolpath`
  - `ambientocclusion` (`ao`), `lightpath`, `randomwalk`
  - `bdpt` (Bidirectional Path Tracing with Veach MIS & film splatting)
  - `mlt` (Kelemen Primary Sample Space Metropolis Light Transport)
  - `sppm` (Stochastic Progressive Photon Mapping with lock-free spatial hash grid)
  - `--wavefront` (single-slab 64B-aligned 8×8 tiled CPU Wavefront volumetric path tracer with material bucketing, participating media, and `SubsurfaceScatterQueue`)

## Zero-CRT Binaries (7 Executables)

Sizes below are for the earlier unprofiled native ThinLTO build at `feaf768` on an i9-12900K (LLVM 23.1.7). They vary with CPU and toolchain.

All 7 binaries in that build compiled without warnings (`Clang 23 -std=c23 -O3 -flto=thin -march=native`) and passed `llvm-readobj --needed-libs` with **`NeededLibraries: []`**:

| Binary | Size | `NeededLibraries` | Description |
|---|---:|---|---|
| `build/pbrt` | 44.08 MB (44,077,152 B) | `[]` | Main renderer (includes ~39.5 MB `#embed` RGB2Spec + Sobol/PMJ02BN/BlueNoise/CIE/BSSRDF tables) |
| `build/imgtool` | 787 KB (787,072 B) | `[]` | Image inspection, conversion, diff (`MAE`/`MSE`/`MRSE`/`RMSE`/`FLIP`), EXR/PNG/PFM/QOI/HDR, sky models, `assemble`/`average`/`bloom`/`falsecolor`/`pad`/`splitn`/`whitebalance`/`noisybit` |
| `build/plytool` | 269 KB (268,856 B) | `[]` | PLY mesh inspection & processing (`info`, `cat`, `displace`, `split`) |
| `build/pspec` | 4.55 MB (4,549,040 B) | `[]` | 2D Fourier power spectrum analyzer for sample point sets |
| `build/nanovdb2pbrt` | 63 KB (63,104 B) | `[]` | NanoVDB `.nvdb` to `.pbrt` medium converter |
| `build/rgb2spec_opt` | 47 KB (46,976 B) | `[]` | Jakob-Hanika 64³ RGB-to-spectrum 3D table optimizer |
| `build/cyhair2pbrt` | 38 KB (38,264 B) | `[]` | Cem Yuksel `.hair` to `.pbrt` curve converter |

## Build & Test (Linux x86-64)

Requires Clang 23+ (`-std=c23` with `#embed`), `ld.lld`, `llvm-readobj`, Python 3, and GNU Make. For the default [Release PGO](../tools/README.md#automatic-release-pgo) also install `opt`, `llvm-nm`, `llvm-profdata` and the compiler-rt profile library from the same LLVM toolchain:

```sh
cd c

# 1. Generate gitignored #embed binary LUTs (PMJ02/BlueNoise/Sobol from v4o/ + 4x 64^3 RGB2Spec)
python3 tools/gen_tables.py ../v4o/src/pbrt/util
make -j gen-rgb2spec

# 2. Build all 7 Zero-CRT CLIs, run all 15 unit test suites, and verify NeededLibraries: []
make -j apps test check-zero-crt

# Portable x86-64-v3 build (used in CI):
make BUILD=build/v3 BUILD_NATIVE=0 -j apps test check-zero-crt

# Default: LTO=full PGO=1. For a plain renderer use make PGO=0 build/pbrt.
# LTO=thin (or LTO=1) retains PGO; LTO=0 disables both.
make BUILD=build/thin LTO=thin -j build/thin/pbrt build/thin/c_test
./build/thin/c_test
```

Only `pbrt` trains. Switching `PGO=0` ↔ `PGO=1` in one build directory selects the corresponding renderer; changing LTO mode rebuilds the C objects. For other flag or toolchain changes, use a separate build directory. See [manual profile builds](../tools/README.md#ir-instrumentation-c-and-ll) for custom training and separate BOLT inputs.

## Render-time mesh compaction

The renderer CLI enables `--compact-meshes` by default. Use
`--no-compact-meshes` to keep original positions. After BVH construction, eligible
scene-owned triangle meshes can release their indexed positions. Shading reads
the same three FP32 vertices from the winning opaque or alpha-tested lane. Normals,
UVs, tangents and indices stay indexed. Meshes referenced by area lights or
generic leaves keep their positions. This can lower **resident memory during
rendering**, not necessarily the peak during BVH construction.

The C API still defaults to retaining positions. Set
`PbrtSceneOptions.compact_meshes` only for render-only scenes: `tri_meshes[i]->p` can be null, so direct indexed mesh
queries are no longer valid. Standalone BVH builds never free caller data.

## Film precision

The default EXR pixel type is HALF. Use `"bool savefp16" false` on the film
for FLOAT. Weighted samples are formed in FP32 and added to FP64 camera,
weight and atomic splat sums. GBuffer variance uses the same FP32 estimator
as v4 (`RelativeVariance = Variance / Mean` when the mean is nonzero).
SPPM reconstructs its own FLOAT RGB image, not a set of film channels;
`Film "spectral"` is not supported with SPPM. Verify these CLI cases with
`python3 ../tools/check_film_cli.py build/pbrt` from `c/`.

## Verification & Parity

- **142 tests in 15 Zero-CRT suites** (`make test`).
- **Repeatability:** on `kroken` (1500×1500, 1 spp, seed 0), the decoded RGB values matched across independent runs with 1, 8 and 16 threads. See [mesh and BVH ordering](../OPTIMIZATIONS.md#c-mesh-compaction).
- **19-scene CPU comparison** at `90b7a5d`: the largest absolute shift in mean RGB versus `v4` was 0.213% (`pavilion-night`), with no non-finite pixels. See [full-frame results](../README.md#full-frame-image-differences) and [follow-up experiments](../OPTIMIZATIONS.md#follow-up-experiments). This is not a bound on individual pixel errors.
- **8/8 `--wavefront` parity**: `bmw-m6`, `bunny-cloud`, `explosion`, `sssdragon`, `sanmiguel`, `bistro`, `pavilion-day`, and `zero-day` all match `pbrt-v4` within **`±0.13%`** (`0 NaN`, `0 Inf`).

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
