# pbrt-cs (C# / .NET 11 Port)

An aggressively optimized C# (.NET 11 / C# 15) port of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools, matching upstream `pbrt-v4`'s sample draw order (`|avg Δ| ≤ 0.57%` across all 19 heavy production scenes) while beating upstream C++ `pbrt-v4` (`g++ -O3`) on 18/19 scenes end-to-end and 19/19 scenes in Stage 4 ray tracing. Originally ported by Claude Opus 5.5 and subsequently optimized for .NET 11 SIMD/JIT.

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

```sh
# Float = float (default)
dotnet build Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release

# Float = double (PBRT_FLOAT_AS_DOUBLE)
dotnet build Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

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
