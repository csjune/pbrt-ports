# pbrt-cs (C# / .NET 11 Port)

An aggressively optimized C# (.NET 11 / C# 15) port of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools, optimized for .NET 11 SIMD/JIT. See [the 5-way benchmark](../README.md#5-way-benchmark) for cross-port timing and image comparisons.

## Key Optimizations

- **8-Wide MBVH8 & SoA `Tri8Block` / `HotCurve` (`Pbrt/Accelerators/`)**:
  - Collapses the SAH BVH into 8-wide **MBVH8** nodes with AVX2 `Vector256<float>` 8-wide slab tests, front-to-back `tMin`-pruned traversal, and `HotInstance` TLAS→BLAS dispatch.
  - Packs triangle leaves into SoA **`Tri8Block`** batches (AVX2 watertight Woop-Benthin-Wald intersection with deferred `SurfaceInteraction` and any-hit `IntersectP`), plus compact SoA **`HotCurve`** Bezier leaves and native parallel displacement (`Displace`).
- **SIMD Spectral Math, Shading & Sampling (`Pbrt/Util/`, `Pbrt/BxDFs/`, `Pbrt/Media/`)**:
  - `Vector128<float>` `SampledSpectrum` / `SampledWavelengths` / `RGBSigmoidPolynomial` / `PixelSensor` interleaved LUTs, hardware `Half` conversion, zero-allocation `InlineBxDF` struct dispatch, precomputed `HairBxDF` constants, and `TrowbridgeReitz` algebraic simplification.
  - Zero-allocation `NanoVDB` `ReadAccessor` + achromatic register-DDA ratio tracking, lock-free thread-local scratch & `Ptex` LRU cache, and fast `MIPMap::EWA` / `ImageInfiniteLight` packed texels.
- **L2-Resident CPU Tiled `--wavefront` & AVX2 `FLIP` (`Pbrt/Wavefront/`, `Pbrt.ImgTool/`)**:
  - Runs offline CPU `--wavefront` in 8×8 L2-resident tiles with zero global queue barriers and fixes participating-media boundary depth accounting.
  - Separable 1D+1D AVX2 FMA `FLIP` in `Pbrt.ImgTool`, plus zero-allocation `Span<byte>` lexer / binary PLY / `utf8` array parsing in scene loading.

## Build & Test

Tested across Linux (`x64`, `arm64`), Windows (`x64`, `arm64`), and macOS (`arm64`). All x86 SIMD paths (`Avx2`/`Fma`/`Sse`/`Sse2`/`Ssse3`/`Sse41`) and Linux `/proc` probes are runtime-guarded, falling back cleanly on ARM64, Windows, and macOS.

```sh
# Float = float (default): 605 passed, 0 failed, 0 skipped
dotnet build Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release

# Float = double (PBRT_FLOAT_AS_DOUBLE): 535 passed, 0 failed, 15 skipped
dotnet build Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

Default builds embed the canonical shared 64³ RGB-to-spectrum tables from [`data/rgbspectrum/`](../data/rgbspectrum/README.md) (bit-exact with upstream `v4` `5345b61`). Pass `-p:PbrtRegenerateRgbTables=true` to regenerate them via `Pbrt.Rgb2SpecOpt`.

### FP64 Skipped Tests (15)

All 15 skips under `PbrtFloatAsDouble=true` reflect upstream `pbrt-v4` double-mode test assumptions (0 `cs` port bugs):

| Category | Count | Tests | Reason |
|---|---:|---|---|
| `DoubleMode.NeedsHigherPrecision` | 3 | `MathTests.DifferenceOfProducts`, `SumOfProducts`, `InnerProduct` | Tests compare `Float` against `double`; no higher precision is available when `Float == double`. |
| `DoubleMode.PbrtFails` (Interval casts) | 5 | `IntervalTests.{Add,Sub,Mul,Div,FMA}` | Upstream reference expressions cast results to `(float)`. |
| `DoubleMode.PbrtFails` (FP32 tolerances) | 2 | `PiecewiseConstant1DTests.Range`, `SamplingTests.Bilinear` | Upstream FP32 literals and tolerances in test expectations. |
| `DoubleMode.PbrtFails` (Upstream seeds/ref) | 3 | `VectorTests.AngleBetween`, `SphericalTriangleAreaTests.RandomSampling`, `LightSamplersTests.BVHLightSampling_PointVaryPower` | `double` reference precision / fixed upstream seed (`53251`). |
| `DoubleMode.PbrtFails` (Storage/roundtrip) | 2 | `ImageTests.ExrMetadata`, `FloatingPointTests.AtomicFloat` | 32-bit EXR `M44f` header precision and `float`↔`double` roundtrip exact equality. |

## SPPM Determinism & Spectral Film

`SPPMIntegrator.Render()` uses deterministic chunked deposit replay (64 photons/block, 128 blocks/batch, 4,096 deposits/block, overflow re-trace) so multi-threaded FP32 photon accumulation matches single-threaded output (`tools/check_sppm.py`). Combining SPPM with `Film "spectral"` is rejected before rendering with exit code 1 (`tools/check_film_cli.py`). `MLTIntegrator.Render()` guards bootstrap table size against 32-bit overflow (`tools/check_transport_cli.py`).

## Render-time mesh compaction

The renderer CLI enables `--compact-meshes` by default. Use
`--no-compact-meshes` to keep original positions. For library callers,
`PBRTOptions.compactMeshes` still defaults to `false`.

In the FP32 AVX2/FMA scene builder,
the CPU MBVH8 keeps a position-free view of each eligible triangle batch and
reads the exact three vertices from the winning opaque or alpha-tested lane.
Area-light and mixed-leaf batches keep their positions. The original mesh is
never mutated: the GC can reclaim its position array only after the build cache
and all other owners let go. Double-precision and scalar builds are unchanged.

## Benchmarks

See the [five-way benchmark](../README.md#5-way-benchmark) for timing, memory and image comparisons with `v4`, `v4o`, `c` and `ll`.

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for a few files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
