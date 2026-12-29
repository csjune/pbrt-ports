# pbrt-cs

The C# port targets .NET 11 and C# 15. It implements the conventional CPU
renderer, the tiled CPU wavefront renderer and the companion command-line
tools. The pinned [pbrt-v4 fork](../v4) defines the reference behavior.

## Rendering and precision

- The FP32 AVX2 accelerator packs triangle, curve, quad and instance leaves
  into an eight-wide BVH. Its child ordering follows the binary tree, including
  when two surfaces have the same hit distance. Scalar and FP64 traversal
  use the same hit and shadow-ray rules.
- The renderer evaluates CPU transcendental functions in
  [managed code](src/Pbrt/Util/CpuMath) using the shared
  [coefficient tables](../data/math/cpu). Square root and fused multiply-add
  use .NET intrinsics. Run `python3 cs/tools/gen-cpu-math.py --check`
  from the repository root to check the generated tables.
- Spectral samples use four lanes. The sensor divides each sample by its
  wavelength density and sums in wavelength order. A terminated wavelength
  contributes zero and does not limit other wavelengths in a spectral film.
- `--wavefront` runs the CPU integrator in 8×8 tiles. Rays crossing a medium
  interface retain the incident shutter time.

## Build and test

Run these commands in `cs/`. The configurations use separate output directories.

```sh
dotnet test Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

Both configurations run the 165 analytic scene combinations in
[AnalyticTestScenes.cs](tests/Pbrt.Tests/AnalyticTestScenes.cs).
The FP64 suite uses precision-specific references for the former double-mode
skips. Some cases exercise a single format or the FP32 accelerator.

Default builds embed the four 64³ RGB-to-spectrum tables from
[data/rgbspectrum](../data/rgbspectrum/README.md).
Set `-p:PbrtRegenerateRgbTables=true` to regenerate them with the standalone
fitter. Its tests compare the complete 16³ tables for all four color spaces.

## Compare CPU renderers

Linux CI compares the C# renderer with a standalone `cpp` renderer of the
same precision. Other jobs compare `cpp` with `v4o` and `v4o` with `v4`.
To check against the pinned fork directly, run the following from the repository
root after building both implementations.

```sh
renderer=cs/src/Pbrt.Cmd/bin/Release/net11.0/Pbrt.Cmd
reference=v4/build/pbrt
python3 tools/check_cli_flags.py --port cs "$renderer"
python3 tools/check_camera_cli.py "$renderer" --reference "$reference"
python3 tools/check_parity_cli.py "$renderer" --strict --reference "$reference"
python3 tools/check_path_parity.py "$renderer" "$reference" --exact --compare-mix --compare-functions --spp 32 --seeds 2
python3 tools/check_render_parity.py "$renderer" --reference "$reference" --jobs 4
```

For FP64, use `bin-double` and `v4/build-double` and pass `--fp64` to
`check_cli_flags.py` and `check_render_parity.py`.
See the [shared regression guide](../docs/V4_PARITY_TESTS.md).

## Camera and integrator behavior

Perspective, orthographic, spherical and realistic cameras support reverse
sampling for bidirectional path tracing, light tracing and Metropolis light
transport. MLT requires positive `chains`, `bootstrapsamples` and
`mutationsperpixel`, and nonnegative `maxdepth`. The loader reports invalid
values with the scene location.

SPPM requires a positive `radius` and rejects spectral film. Its spatial hash
checks the full cell coordinates so a collision cannot deposit one photon
bounce multiple times at the same visible point. Separate bounces still
contribute. The renderer replays deposits in photon order in batches of 128
blocks of 64 photons. When a block exceeds 4,096 deposits, it retraces that
block in order.

## Render-time mesh compaction

The renderer CLI enables `--compact-meshes` by default. Use
`--no-compact-meshes` to keep original positions. For library callers,
`PBRTOptions.compactMeshes` still defaults to `false`.

In the FP32 AVX2/FMA scene builder,
the CPU MBVH8 keeps a position-free view of each eligible triangle batch and
reads the exact three vertices from the winning opaque or alpha-tested lane.
Area-light and mixed-leaf batches keep their positions. The original mesh is
kept intact. The GC can reclaim its positions after the build cache and all
other owners release them.

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for a few files derived from third-party code (see [LICENSE.txt](../LICENSE.txt) and [THIRD_PARTY_LICENSES.md](../THIRD_PARTY_LICENSES.md)).
