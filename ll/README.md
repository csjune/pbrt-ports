# pbrt-ll (Zero-CRT LLVM IR Port)

A pure **Zero-CRT / Zero-libc LLVM IR** port of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools, built with [`lml`](https://github.com/lml-pkg/lml).

Every executable links directly against raw Linux syscalls (`_start` + `clone`/`futex`/`mmap`/`openat`/`read`/`write`/`clock_gettime`) with **zero shared library dependencies** (`NeededLibraries: []` — no `libc`, `libm`, `libstdc++`, `libpthread`, `libz`, or `libOpenEXR`).

## Feature Set

See [CPU sample streams, camera and transport comparisons](../docs/PRECISION.md#ll-path-parity) for the tested scope. Path, VolPath and Wavefront sample mesh emitters with a spherical-triangle proposal and matching hit PDF, with uniform-area sampling outside the stable solid-angle range.

- **Zero-CRT OS & Runtime (`lml-std` + `lib/os/`, `lib/runtime/`)**: Built directly on [`lml-std`](https://github.com/lml-pkg/lml-std) (`lml/core`, `lml/fs`, `lml/math`, `lml/thread`, `lml/compress`, `lml/cli`, `lml/net`) for direct Linux x86-64 syscalls, futex work-stealing thread pool (`ParallelFor` / `ParallelFor2D`), bump `LmlArena`, PCG32 `LmlRng`, MurmurHash64A, bounded formatting/parsing, pure-IR IEEE-754 `libm` (Payne-Hanek `sin`/`cos`/`tan`, double-double `pow`, `<= 1 ULP` native f32 + branchless NaN/Inf-safe `FastExp`/`FastExp4`/`ErfInv`), and RFC 1951/1952/1950 DEFLATE/zlib/gzip, paired with minimal PBRT-specific `_start`/`mmap` shims, atomic stats, and CLI logging.
- **Spectral Math & Sampling (`lib/math/`, `lib/data/`)**: `Vec2f`/`Vec3f`/`Frame`/`Bounds3f`/`Transform`/`Interval`, 4-wavelength SIMD `<4 x float>` `SampledSpectrum` (stratified visible wavelengths with the PDF evaluated at the sampled wavelength, SIMD `pbrt_swl_to_xyz`, SIMD square root and division for `RGBSigmoidPoly`, pre-baked `{c0, c1, c2, scale}` spectral coefficients), embedded CIE 1931 / illuminant / metal / glass spectra, Jakob-Hanika 3D `RGBToSpectrumTable` (sRGB, DCI-P3, Rec.2020, ACES2065-1) with SIMD trilinear lookup, resolution-aware Halton/Sobol/ZSobol, PMJ02BN, Stratified and Independent samplers, Trowbridge-Reitz GGX VNDF & Henyey-Greenstein scattering, Perlin/fBm/Turbulence noise.
- **Zero-CRT Image & Geometry Codecs (`lml-ext` + `lib/io/`)**: [`lml-ext/img`](https://github.com/lml-pkg/lml-ext) for PNG, PFM, QOI, Radiance RGBE HDR, and `LmlImage` pixel/wrapping primitives, extended with multi-threaded OpenEXR scanline chunk decoding (NONE, RLE, ZIPS, ZIP, PIZ, PXR24, DWAA, DWAB, tiled, multipart, half/float/uint), fast `MIPMap` (4-tap windowed sinc for non-power-of-two images, 128-entry `EWA` LUT + pow2 fast paths), PLY (binary/ASCII; non-displaced quads stay bilinear), Ptex (face/quad/corner-valence), NanoVDB (raw/ZIP grids + `ReadAccessor`), and 2-pass fused planar AVX2 `<8 x float>` FMA separable `FLIP` in `imgtool`.
- **Shapes & Accelerators (`lib/core/`)**: `TriangleMesh`, `Sphere`, `Disk`, `Cylinder`, `Curve` (Flat/Cylinder/Ribbon cubic Bézier with parse-time sub-segment blossoming & zero-sqrt narrow-axis rejection), `BilinearPatch`, `LoopSubdiv`; 8-wide AVX2 **MBVH8** (64B-aligned 256B nodes, `vdivps`, SSA `tmax`, branchless 64-bit register sorting networks, inline 384B SoA `Tri8Block` leaves, deferred `SurfaceInteraction`), HLBVH, and KdTree; plus Clinger fast ASCII float/int lexer and O(1) FNV-1a scene/mip/prototype tables.
- **Materials & Textures (`lib/core/`)**: `Diffuse` (world-space fast path), `Conductor` (`<4 x float>` `FrComplex`), `Dielectric`, `ThinDielectric`, `DiffuseTransmission`, `CoatedDiffuse`, `CoatedConductor` (stochastic `LayeredBxDF`), `Hair` (`<4 x float>` 4-lobe SIMD Marschner/Chiang + unified single-pass eval/sample), `Mix`, `Subsurface` (outlined random-walk BSSRDF), `Measured` (Fourier/Merl) with pre-baked constant spectra/alphas and fused NEE `f_and_pdf`; `Constant`, `ImageMap`, `Bilerp`, `Checkerboard`, `Scale`, `Mix`, `Fbm`, `Wrinkled`, `Windy`, `Marble`, `Dots`, `DirectionMix`, and `Ptex` textures.
- **Media, Lights, Cameras & Film (`lib/core/`)**: `Homogeneous`, `UniformGrid`, `RGBGrid` (with pre-baked per-voxel spectral poly4 grids and v4-style FP32 FastExp/Planck evaluation), `Cloud`, and `NanoVDB` media with 16³ grid and 64³ NanoVDB DDA majorants; `Point`, `Spot`, `Distant`, `DiffuseArea`, `UniformInfinite`, `ImageInfinite`, `Projection`, `Goniometric`, and `PortalImageInfinite` lights (analytic quadric and bilinear area emitters, FP32 environment RGB and PDFs, pre-baked constant spectra and compact `LightBVHNode`); `Perspective`, `Orthographic`, `Spherical` (`equalarea`/`equirectangular`), and `Realistic` (thick-lens raytracing + autofocus) cameras; `RGB`, `GBuffer`, and `Spectral` films with Box/Triangle/Gaussian/Mitchell/Lanczos filters + `tev` TCP DisplayServer & `--format`/`--toply`/`--upgrade`.
- **Integrators (`lib/integrators/`)** include ten rendering integrators, a sampler diagnostic and CPU wavefront rendering.
  - `path`, `volpath`, `simplepath`, `simplevolpath`
  - `ambientocclusion` (`ao`), `lightpath`, `randomwalk`
  - `bdpt` (Bidirectional Path Tracing with Veach MIS & film splatting)
  - `mlt` (Kelemen Primary Sample Space Metropolis Light Transport)
  - `sppm` (Stochastic Progressive Photon Mapping with lock-free spatial hash grid)
  - `function` (mean squared error by sample count for six test functions)
  - `--wavefront` (persistent-worker 8×8 L1D-resident tiled CPU Wavefront volumetric path tracer)

## Shared packages and renderer policy

[`lml-std`](https://github.com/lml-pkg/lml-std) provides outward-rounded interval math, zeroed dense buffers and the IPv4/TCP transport used by the tev display. [`lml-ext`](https://github.com/lml-pkg/lml-ext) provides color matrices, sampling primitives, image processing, EXR metadata, PLY, mesh subdivision and displacement, Ptex and NanoVDB. These are LLVM IR source dependencies, not shared objects. The renderer and each tool pin their dependencies in separate `lml.lock` files.

The renderer retains the spectral white point calculation, large lookup tables, sample dimension assignments, scene texture evaluation and render algorithms. It opts into the [FP32 arithmetic APIs](https://github.com/lml-pkg/lml-ext/blob/9693cf700e377892d58fc938245196de87c96b46/docs/ABI.md#opt-in-fp32-arithmetic) for normalized-UV mip filtering, compensated matrices, vector math and sampling. Use the pinned [standard](https://github.com/lml-pkg/lml-std/blob/d08ad580fcc987d5ce336219b68bfdd5bc202198/docs/api/README.md) and [extension](https://github.com/lml-pkg/lml-ext/blob/9693cf700e377892d58fc938245196de87c96b46/docs/api/README.md) packages together. The renamed APIs have no compatibility aliases; update declarations and rebuild callers when upgrading. See [the package and ownership rules](docs/ABI.md#package-hierarchy-linux-x86_64).

## Zero-CRT Binaries (7 Executables)

Sizes below are for the unprofiled native build on an i9-12900K (LLVM 23.1.7). They vary with CPU and toolchain.

All 7 binaries build with LLVM/Clang 23 `-O3 -flto` (`-mcpu=native`) and pass `llvm-readobj --needed-libs` with **`NeededLibraries: []`**:

| Binary | Size | `NeededLibraries` | Description |
|---|---:|---|---|
| `build/pbrt` | 43.75 MB (43,753,112 B) | `[]` | Main renderer (includes 39.5 MB embedded 4-gamut RGB2Spec + Sobol/PMJ02BN/BlueNoise/CIE tables) |
| `apps/imgtool/build/imgtool` | 700 KB (699,608 B) | `[]` | Image inspection, conversion, diff (`MAE`/`MSE`/`MRSE`/`FLIP` w/ 2-pass AVX2), parallel EXR (incl. PIZ/PXR24/DWAA/DWAB/tiled/multipart), sky models, `assemble`/`splitn`/`noisybit` |
| `apps/plytool/build/plytool` | 200 KB (200,152 B) | `[]` | PLY mesh inspection and processing (`info`, `cat`, `displace`, `split`) with full `pbrt/io` + `lml-ext/img` support |
| `apps/pspec/build/pspec` | 4.26 MB (4,258,224 B) | `[]` | 2D Fourier power spectrum analyzer for sample point sets (`halton`, `sobol`, `pmj02bn`, `stratified`, `lhs`, etc.) |
| `apps/nanovdb2pbrt/build/nanovdb2pbrt` | 43 KB (43,472 B) | `[]` | NanoVDB `.nvdb` to `.pbrt` medium converter |
| `apps/rgb2spec_opt/build/rgb2spec_opt` | 21 KB (20,936 B) | `[]` | Jakob-Hanika RGB-to-spectrum 3D table optimizer (`--cpu x86-64-v3`) |
| `apps/cyhair2pbrt/build/cyhair2pbrt` | 24 KB (23,824 B) | `[]` | Cem Yuksel `.hair` to `.pbrt` curve converter |

## Build & Test (5 targets: Linux x64/arm64, Windows x64/arm64, macOS arm64)

See the [LLVM 23 toolchain and precision checks](../docs/LLVM23.md) for host version pins and the FP64 literal policy.

Requires LLVM/Clang 23+ with `lld` / `lld-link` and `opt`. CI uses [LML `94aae3c`](https://github.com/lml-pkg/lml/tree/94aae3cd33bc1f68384312a3b374066dcecd0959); use that revision to reproduce the package checks. All 7 manifests support `linux-x64`, `linux-arm64`, `windows-x64`, `windows-arm64`, and `macos-arm64` via OS-specific `lib/os/os_*.ll` and `.incbin` table files (`lib/data/*_{linux,win,macos}.ll`). Linux builds are static zero-libc ELFs (`NeededLibraries: []`), Windows builds are `/NODEFAULTLIB` PEs (`kernel32.dll` + optional `ws2_32.dll` only), and macOS builds are `-nostdlib -lSystem` Mach-Os (`/usr/lib/libSystem.B.dylib` only). The [Release PGO](../tools/README.md#automatic-release-pgo) wrapper on native Linux also needs GNU Make, Python 3, `opt`, `llvm-nm`, `llvm-readobj`, `llvm-profdata` and the matching compiler-rt profile library. Run from `ll/`:

```sh
# 1. Generate gitignored binary LUTs (PMJ02/BlueNoise from v4/).
#    The 4× 64^3 RGB2Spec tables are committed in ../data/rgbspectrum/ and embedded via .incbin
#    (`./tools/gen_rgb2spec.sh` remains optional for standalone Zero-CRT regeneration).
python3 tools/gen_tables.py

# 2. Main renderer & library
lml lint
python3 tests/check_packages.py
lml test
make                         # Full LTO + PGO → build/pbrt

# Double-precision renderer (Float = double, single-source IR transform → build-double/pbrt)
make FLOAT_AS_DOUBLE=1
make FLOAT_AS_DOUBLE=1 test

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

### FP64 Build (`FLOAT_AS_DOUBLE=1`)

Passing `FLOAT_AS_DOUBLE=1` runs the single-source build-time IR transformer (`tools/gen_fp64.py`) into `build-double/project/` and builds a Full LTO Zero-CRT double-precision renderer at `build-double/pbrt` (`NeededLibraries: []`). It promotes `Float` to `double`, `SampledSpectrum` to `<4 x double>`, `SquareMatrix4` rows to `<4 x double>`, `MBVH8`/`Tri8Block` to 8-wide AVX2 FP64, and `@pbrt_rng_uniform_f32` to exact v4 `RNG::Uniform<double>()`, while keeping fixed-width `f32` LUT, codec, EXR, NanoVDB, and `PbrtMIPMap` ABI boundaries intact. It links against the FP64 APIs in `lml-std` (`d08ad58`) and `lml-ext` (`9693cf7`, including native FP64 `mesh/loop_f64.ll` and `imgproc/mipmap_f64.ll`). The generated IR passes `opt -passes=verify` and `lml lint`, the Zero-CRT unit tests (including dedicated FP64 checks for constants, parser precision, high-offset triangles/LoopSubdiv/MBVH8, v4 RNG parity, spectrum/RGB2Spec, 64-bit radical inverse, camera normalization tolerance, NanoVDB fused ratio tracking, PLY non-mutating write, high-UV MIPMap wrap, Clarberg EqualArea, RGL `tensor_file` promotion, and `UniformGrid`/`RGBGrid` parsing), `check_mesh_cli.py`, `check_film_cli.py`, `check_sppm.py`, `check_cli_flags.py --port ll`, `tests/check_film.py`, and `check_parity_cli.py` (104/104 against `v4o/build-double/pbrt` and `c/build-double/pbrt`).

### Inspecting package APIs

From `ll/` or any `ll/apps/<tool>/`, run `lml doc --dev --target linux-x64`
to inspect the resolved dependency signatures and their `; API:` comments.
Use `lml decls` for LLVM declarations instead. The [package regression](tests/check_packages.py)
checks consistent library revisions, LLVM declarations and LML contracts for
all seven projects; it also catches conflicting layouts in the local packages.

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
  (default: 16, `lambdamin` = 360, `lambdamax` = 830 nm).
- Both named films require a seekable `.exr` file. The writer emits
  `samplesPerPixel` and streams lossless ZIP blocks of up to 16 rows. As in
  OpenEXR, chunks that do not shrink are stored verbatim.
- SPPM writes its own FLOAT RGB reconstruction, including for GBuffer input.
  Like v4, SPPM does not support a spectral film. The CLI rejects this combination
  before rendering instead of producing a misleading RGB-only file.

Run `python3 tests/check_film.py build/pbrt`,
`python3 ../tools/check_film_cli.py build/pbrt`, and
`python3 ../tools/check_cli_flags.py --port ll build/pbrt` from `ll/` to check film output and CLI flags (`--disable-pixel-jitter`, `--disable-wavelength-jitter`, `--disable-texture-filtering`, `--disable-image-textures`, `--force-diffuse`, `--quick`, `--displacement-edge-scale`, `--pixel x,y`, CSV `--pixelbounds`/`--cropwindow`, `--display-server`, and unknown-flag rejection).

Check the six sampler error curves with `python3 ../tools/check_function.py build/pbrt`
and `python3 ../tools/check_function.py --double build-double/pbrt` from `ll/`.

## Render-time mesh compaction

The renderer CLI enables `--compact-meshes` by default. Use
`--no-compact-meshes` to keep original positions. After scene finalization,
the CLI releases non-emissive mesh positions only in MBVH8 trees that packed
**all** their triangles. The top level and each shared object prototype qualify separately.
Shading reads the winning opaque or alpha-tested lane's original FP32 vertices;
indices, normals and UVs remain available. Generic triangle leaves, binary
BVHs and KdTrees retain their indexed positions.

## Documentation

- [Automatic Release PGO and manual LLVM profiles](../tools/README.md#automatic-release-pgo)
- **ABI & Internal Layout**: [docs/ABI.md](docs/ABI.md)
- [Numerical precision & parity policy](../docs/PRECISION.md) and [regression test index](../docs/V4_PARITY_TESTS.md)
- [Texture filtering, shading normals and specular differentials](../docs/OPTIMIZATIONS.md#ll-image-accuracy)

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
