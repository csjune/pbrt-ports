# pbrt-ll (Zero-CRT LLVM IR Port)

A pure **Zero-CRT / Zero-libc LLVM IR** port of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools, built with [`lml`](https://github.com/lml-pkg/lml).

Every executable links directly against raw Linux syscalls (`_start` + `clone`/`futex`/`mmap`/`openat`/`read`/`write`/`clock_gettime`) with **zero shared library dependencies** (`NeededLibraries: []` — no `libc`, `libm`, `libstdc++`, `libpthread`, `libz`, or `libOpenEXR`).

## Feature Set

- **Zero-CRT OS & Runtime (`lml-std` + `lib/os/`, `lib/runtime/`)**: Built directly on [`lml-std`](https://github.com/lml-pkg/lml-std) (`lml/core`, `lml/fs`, `lml/math`, `lml/thread`, `lml/compress`, `lml/cli`, `lml/net`) for direct Linux x86-64 syscalls, futex work-stealing thread pool (`ParallelFor` / `ParallelFor2D`), bump `LmlArena`, PCG32 `LmlRng`, MurmurHash64A, bounded formatting/parsing, pure-IR IEEE-754 `libm` (Payne-Hanek `sin`/`cos`/`tan`, double-double `pow`, `<= 1 ULP` native f32 + branchless NaN/Inf-safe `FastExp`/`FastExp4`/`ErfInv`), and RFC 1951/1952/1950 DEFLATE/zlib/gzip, paired with minimal PBRT-specific `_start`/`mmap` shims, atomic stats, and CLI logging.
- **Spectral Math & Sampling (`lib/math/`, `lib/data/`)**: `Vec2f`/`Vec3f`/`Frame`/`Bounds3f`/`Transform`/`Interval`, 4-wavelength SIMD `<4 x float>` `SampledSpectrum` (`1 - x^2` visible wavelength sampling, SIMD `pbrt_swl_to_xyz`, SIMD square root and division for `RGBSigmoidPoly`, pre-baked `{c0, c1, c2, scale}` spectral coefficients), embedded CIE 1931 / illuminant / metal / glass spectra, Jakob-Hanika 3D `RGBToSpectrumTable` (sRGB, DCI-P3, Rec.2020, ACES2065-1) with SIMD trilinear lookup, Halton/Sobol/ZSobol (O(1) dim 0/1 + `cttz` sparse loop + compact 24B perms)/PMJ02BN/Stratified/Independent samplers, Trowbridge-Reitz GGX VNDF & Henyey-Greenstein scattering, Perlin/fBm/Turbulence noise.
- **Zero-CRT Image & Geometry Codecs (`lml-ext` + `lib/io/`)**: [`lml-ext/img`](https://github.com/lml-pkg/lml-ext) for PNG, PFM, QOI, Radiance RGBE HDR, and `LmlImage` pixel/wrapping primitives, extended with multi-threaded OpenEXR scanline chunk decoding (NONE, RLE, ZIPS, ZIP, PIZ, PXR24, DWAA, DWAB, tiled, multipart, half/float/uint), fast `MIPMap` (4-tap windowed sinc for non-power-of-two images, 128-entry `EWA` LUT + pow2 fast paths), PLY (binary/ASCII; non-displaced quads stay bilinear), Ptex (face/quad/corner-valence), NanoVDB (raw/ZIP grids + `ReadAccessor`), and 2-pass fused planar AVX2 `<8 x float>` FMA separable `FLIP` in `imgtool`.
- **Shapes & Accelerators (`lib/core/`)**: `TriangleMesh`, `Sphere`, `Disk`, `Cylinder`, `Curve` (Flat/Cylinder/Ribbon cubic Bézier with parse-time sub-segment blossoming & zero-sqrt narrow-axis rejection), `BilinearPatch`, `LoopSubdiv`; 8-wide AVX2 **MBVH8** (64B-aligned 256B nodes, `vdivps`, SSA `tmax`, branchless 64-bit register sorting networks, inline 384B SoA `Tri8Block` leaves, deferred `SurfaceInteraction`), HLBVH, and KdTree; plus Clinger fast ASCII float/int lexer and O(1) FNV-1a scene/mip/prototype tables.
- **Materials & Textures (`lib/core/`)**: `Diffuse` (world-space fast path), `Conductor` (`<4 x float>` `FrComplex`), `Dielectric`, `ThinDielectric`, `DiffuseTransmission`, `CoatedDiffuse`, `CoatedConductor` (stochastic `LayeredBxDF`), `Hair` (`<4 x float>` 4-lobe SIMD Marschner/Chiang + unified single-pass eval/sample), `Mix`, `Subsurface` (outlined random-walk BSSRDF), `Measured` (Fourier/Merl) with pre-baked constant spectra/alphas and fused NEE `f_and_pdf`; `Constant`, `ImageMap`, `Bilerp`, `Checkerboard`, `Scale`, `Mix`, `Fbm`, `Wrinkled`, `Windy`, `Marble`, `Dots`, `DirectionMix`, and `Ptex` textures.
- **Media, Lights, Cameras & Film (`lib/core/`)**: `Homogeneous`, `UniformGrid`, `RGBGrid` (with pre-baked per-voxel spectral poly4 grids and v4-style FP32 FastExp/Planck evaluation), `Cloud`, and `NanoVDB` media with 16³ grid and 64³ NanoVDB DDA majorants; `Point`, `Spot`, `Distant`, `DiffuseArea`, `UniformInfinite`, `ImageInfinite`, `Projection`, `Goniometric`, and `PortalImageInfinite` lights (analytic quadric and bilinear area emitters, FP32 environment RGB and PDFs, pre-baked constant spectra and compact `LightBVHNode`); `Perspective`, `Orthographic`, `Spherical` (`equalarea`/`equirectangular`), and `Realistic` (thick-lens raytracing + autofocus) cameras; `RGB`, `GBuffer`, and `Spectral` films with Box/Triangle/Gaussian/Mitchell/Lanczos filters + `tev` TCP DisplayServer & `--format`/`--toply`/`--upgrade`.
- **Integrators (`lib/integrators/`)**: All 10 CPU integrators + zero-syscall L1D-tiled Wavefront path tracer:
  - `path`, `volpath`, `simplepath`, `simplevolpath`
  - `ambientocclusion` (`ao`), `lightpath`, `randomwalk`
  - `bdpt` (Bidirectional Path Tracing with Veach MIS & film splatting)
  - `mlt` (Kelemen Primary Sample Space Metropolis Light Transport)
  - `sppm` (Stochastic Progressive Photon Mapping with lock-free spatial hash grid)
  - `--wavefront` (persistent-worker 8×8 L1D-resident tiled CPU Wavefront volumetric path tracer)

## Shared packages and renderer policy

[`lml-std`](https://github.com/lml-pkg/lml-std) provides outward-rounded interval math, zeroed dense buffers and the IPv4/TCP transport used by the tev display. [`lml-ext`](https://github.com/lml-pkg/lml-ext) provides color matrices, sampling primitives, image processing, EXR metadata, PLY, mesh subdivision and displacement, Ptex and NanoVDB. These are LLVM IR source dependencies, not shared objects. The renderer and each tool pin their dependencies in separate `lml.lock` files.

The renderer retains the spectral white point calculation, large lookup tables, sample dimension assignments, scene texture evaluation and render algorithms. It opts into the [FP32 arithmetic APIs](https://github.com/lml-pkg/lml-ext/blob/375cdd3cdfa3f9f4be34e9252774ba32146e40ee/docs/ABI.md#opt-in-fp32-arithmetic) for normalized-UV mip filtering, compensated matrices, vector math and sampling. Use the pinned [standard](https://github.com/lml-pkg/lml-std/blob/161d0c127812f96ffb9562e4bc364aaf1644796b/docs/API.md) and [extension](https://github.com/lml-pkg/lml-ext/blob/375cdd3cdfa3f9f4be34e9252774ba32146e40ee/docs/API.md) packages together. The renamed APIs have no compatibility aliases; update declarations and rebuild callers when upgrading. See [the package and ownership rules](docs/ABI.md#package-hierarchy-linux-x86_64).

## Zero-CRT Binaries (7 Executables)

Sizes below are for the unprofiled native build at `4380d4c` on an i9-12900K (LLVM 23.1.7). They vary with CPU and toolchain.

All 7 binaries build with LLVM/Clang 23 `-O3 -flto` (`-mcpu=native`) and pass `llvm-readobj --needed-libs` with **`NeededLibraries: []`**:

| Binary | Size | `NeededLibraries` | Description |
|---|---:|---|---|
| `build/pbrt` | 43.50 MB (43,502,040 B) | `[]` | Main renderer (includes 39.5 MB embedded 4-gamut RGB2Spec + Sobol/PMJ02BN/BlueNoise/CIE tables) |
| `apps/imgtool/build/imgtool` | 704 KB (704,136 B) | `[]` | Image inspection, conversion, diff (`MAE`/`MSE`/`MRSE`/`FLIP` w/ 2-pass AVX2), parallel EXR (incl. PIZ/PXR24/DWAA/DWAB/tiled/multipart), sky models, `assemble`/`splitn`/`noisybit` |
| `apps/plytool/build/plytool` | 206 KB (206,336 B) | `[]` | PLY mesh inspection and processing (`info`, `cat`, `displace`, `split`) with full `pbrt/io` + `lml-ext/img` support |
| `apps/pspec/build/pspec` | 4.26 MB (4,258,304 B) | `[]` | 2D Fourier power spectrum analyzer for sample point sets (`halton`, `sobol`, `pmj02bn`, `stratified`, `lhs`, etc.) |
| `apps/nanovdb2pbrt/build/nanovdb2pbrt` | 44 KB (43,920 B) | `[]` | NanoVDB `.nvdb` to `.pbrt` medium converter |
| `apps/rgb2spec_opt/build/rgb2spec_opt` | 23 KB (23,336 B) | `[]` | Jakob-Hanika RGB-to-spectrum 3D table optimizer |
| `apps/cyhair2pbrt/build/cyhair2pbrt` | 24 KB (23,824 B) | `[]` | Cem Yuksel `.hair` to `.pbrt` curve converter |

## Build & Test (Linux x86-64)

Requires LLVM/Clang 23+ with `ld.lld` and [`lml`](https://github.com/lml-pkg/lml). The [Release PGO](../tools/README.md#automatic-release-pgo) wrapper also needs GNU Make, Python 3, `opt`, `llvm-nm`, `llvm-readobj`, `llvm-profdata` and the matching compiler-rt profile library. Run from `ll/`:

```sh
# 1. Generate gitignored binary LUTs (PMJ02/BlueNoise from v4/ + 4× 64^3 RGB2Spec tables)
python3 tools/gen_tables.py
./tools/gen_rgb2spec.sh

# 2. Main renderer & library (128 unit/E2E tests)
lml lint
lml test
make                         # Full LTO + PGO → build/pbrt

# 3. Companion CLI tools (apps/imgtool also includes 8 unit tests)
for app in rgb2spec_opt imgtool plytool cyhair2pbrt nanovdb2pbrt pspec; do
  (cd "apps/$app" && lml lint && lml build)
done
(cd apps/imgtool && lml test)
python3 apps/plytool/test_displace.py
```

`make` runs LML with a separate `build/unprofiled/pbrt` output, then uses
LLVM IR instrumentation and relinks `build/pbrt` without a profiling runtime.
Use `make PGO=0` to select the plain binary. Raw `lml build` is still a
non-PGO build; LML's `--profile` accepts samples, not instrumentation counts.
Run `make` again after a raw build to select the PGO renderer.

## EXR film output

Like pbrt-v4, the renderer writes HALF (16-bit floating point per channel)
by default. For FLOAT (32-bit) EXR output, set `savefp16` on the film:

```pbrt
Film "rgb" "bool savefp16" false
```

Only the final EXR is converted to HALF. Camera RGB and weight sums and
atomic splat sums are FP64; individual weighted contributions and the final
color conversion are FP32. FP64 reduces sensitivity to the order of parallel
additions, but does not guarantee bitwise reproducibility on every scene.

- `Film "gbuffer"` writes 25 channels, including geometric and shading normals,
  position, depth derivatives, UVs, albedo and variance. `coordinatesystem`
  defaults to `camera`; set it to `world` for world-space output. First-hit
  data is populated by Path, VolPath and Wavefront.
- `Film "spectral"` writes RGB plus `nbuckets` named spectral channels
  (default: 16, `lambdamin` = 360, `lambdamax` = 830 nm). The named-film
  writer streams uncompressed OpenEXR scanlines. Use `.exr` for these films.
- SPPM writes its own FLOAT RGB reconstruction, including for GBuffer input.
  Like v4, SPPM does not support a spectral film. The CLI rejects this combination
  before rendering instead of producing a misleading RGB-only file.

Run `python3 tests/check_film.py build/pbrt` and
`python3 ../tools/check_film_cli.py build/pbrt` from `ll/` to check the files.

## Render-time mesh compaction

The renderer CLI enables `--compact-meshes` by default. Use
`--no-compact-meshes` to keep original positions. After scene finalization,
the CLI releases non-emissive mesh positions only in MBVH8 trees that packed
**all** their triangles. The top level and each shared object prototype qualify separately.
Shading reads the winning opaque or alpha-tested lane's original FP32 vertices;
indices, normals and UVs remain available. Generic triangle leaves, binary
BVHs and KdTrees retain their indexed positions.

## Documentation & Benchmarks

- [Automatic Release PGO and manual LLVM profiles](../tools/README.md#automatic-release-pgo)
- **ABI & Internal Layout**: [docs/ABI.md](docs/ABI.md)
- [5-way benchmark](../README.md#5-way-benchmark) and [LL accuracy recheck](../README.md#ll-accuracy-recheck)
- [Texture filtering, shading normals and specular differentials](../OPTIMIZATIONS.md#ll-image-accuracy)

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
