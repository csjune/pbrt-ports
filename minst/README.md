# PBRT for Minst

This CPU port implements the renderer, six companion tools and two test programs in Minst.
The scene parser, acceleration structures, integrators, materials and sampling logic live
in `src/`. The implementation follows the CPU behavior of [pbrt-v4](../v4) and the
numerical and data layout conventions of this repository's [low-level port](../ll).
It runs independently of the other renderers.

## Build and render

Install Python 3.9 or later, LLVM 23 with Clang and LLD, the Minst compiler and the
lml CLI. The native compiler and linker tools for the host platform must be available.
On Windows use the Windows SDK. On macOS use the Xcode command line tools.
The tested toolchain uses these revisions.

| Component | Revision |
| --- | --- |
| [Minst](https://github.com/csjune/minst-lang) | [ed69f06c](https://github.com/csjune/minst-lang/commit/ed69f06c97a51af0e04741d3f7ace5ee68a998ee) |
| [lml](https://github.com/lml-pkg/lml) | [b8042189](https://github.com/lml-pkg/lml/commit/b80421895b54516a555aee2a9b5a700ea1ec96a1) |
| [lml-std](https://github.com/lml-pkg/lml-std) | [e9efa434](https://github.com/lml-pkg/lml-std/commit/e9efa434e38137e115a2a729243a45779a7d7d72) |
| [lml-ext](https://github.com/lml-pkg/lml-ext) | [76f4d8fa](https://github.com/lml-pkg/lml-ext/commit/76f4d8fa402b994ffd51c6225b00de19634825fa) |

Run these commands from the repository root. The first build uses Git to resolve the
packages pinned in [lml.lock](lml.lock).

```sh
git submodule update --init v4
make -C minst all
make -C minst FLOAT_AS_DOUBLE=1 all
minst/build/pbrt --nthreads 1 --spp 2 --seed 13 --outfile example.exr ll/tests/data/blackbody-lights.pbrt
minst/build/imgtool info example.exr
```

The Python build driver also works without Make, including in a Windows developer shell.
Windows executables have an additional `.exe` suffix.

```sh
python minst/tools/build.py all
python minst/tools/build.py all --double
```

Put `minst`, `lml` and the LLVM tools on PATH or set `MINST`, `LML` and `LLVM_BIN`.
The first two point to executables and the last to the LLVM binary directory.
The Python options `--minst` and `--lml` take precedence over these variables.
The compiler runs the table tests with the same lml executable and locked packages.
Linux x86-64 defaults to `x86-64-v3`. Select `CPU=generic` with Make or
`--cpu generic` with Python for a baseline x86-64 host. The Windows x86-64
default is baseline x86-64. AArch64 uses the generic Arm CPU.
Use `OPT=O0` or `--opt O0` for unoptimized builds.

## Programs

The output directories are `minst/build/` and `minst/build-double/`.
The double build uses the FP64 renderer and renderer tests. The companion tools
and image tests use the same format-specific numeric types in both directories.

| Executable | Purpose |
| --- | --- |
| `pbrt` | Render a PBRT scene or process it with the scene formatting and upgrade options. |
| `imgtool` | Inspect, convert and compare images and generate sky maps. |
| `cyhair2pbrt` | Convert a CyHair file into PBRT curves. |
| `nanovdb2pbrt` | Extract a grid from a NanoVDB file. |
| `plytool` | Inspect and transform PLY meshes. |
| `pspec` | Estimate the power spectrum of point samples. |
| `rgb2spec_opt` | Optimize RGB-to-spectrum tables. |
| `pbrt_test` | Exercise rendering, geometry, sampling, numeric, I/O and scene regression cases. |
| `imgtool_test` | Exercise the image tools, including image comparisons and encoding. |

## CPU renderer options

Use `pbrt --help` for the supported flags. The scene's integrator and
`--wavefront` both run on the CPU.

One invocation renders one scene. You can split its directives across multiple
input files. The renderer processes them in command-line order and keeps camera,
material and graphics state between files. Each top-level file has its own
base directory for relative paths. A missing input stops the render.

```sh
minst/build/pbrt --outfile frame.exr camera.pbrt world.pbrt geometry.pbrt
minst/build/pbrt --format camera.pbrt world.pbrt geometry.pbrt > combined.pbrt
```

`--format`, `--upgrade` and `--toply` produce one output stream for the full
input list. For multiple inputs, `--toply` puts generated `mesh_N.ply` files
beside the first scene file and skips existing names. Write the converted
scene there too, so its relative mesh paths resolve.

With no scene files, the renderer prints its version and worker count.
Reading a scene from standard input with `-` is unsupported.

Choose the rendering frame with `--render-coord-sys camera`,
`--render-coord-sys cameraworld` or `--render-coord-sys world`. The
`--render-coord-sys=world` form also works. Values are case-sensitive.

| Value | Origin | Axes |
| --- | --- | --- |
| `camera` | Camera position | Camera |
| `cameraworld` (default) | Camera position | World |
| `world` | World origin | World |

The last command-line value sets the initial frame. An explicit scene directive
such as `Option "rendercoordsys" "world"` overrides it for subsequent `Camera`
declarations. Each camera keeps the frame selected at its declaration. A medium
also keeps the transform in use when it was declared. The flag leaves the output
of `--format`, `--upgrade` and `--toply` unchanged.

### Sampling and material options

The final scene options take precedence over command-line defaults for
pixel and wavelength jitter, texture filtering, displacement edge scale and
seed. Explicit seeds on the selected sampler and SPPM integrator take
precedence over the global seed, even when the seed is zero.

`--disable-texture-filtering` and `Option "disabletexturefiltering" true`
set surface position and texture coordinate differentials to zero. Image
textures keep their selected filter. This also applies to procedural
textures such as checkerboards.

For the regular CPU integrators, `--force-diffuse` and
`Option "forcediffuse" true` replace each surface BSDF with a diffuse
estimate of its reflectance in the incident direction. Each estimate
uses a one-dimensional sample and a two-dimensional sample at the hit.
BDPT, MLT and SPPM retain that spectrum for subsequent connections.
The original scene materials remain available for other rays.
Wavefront rendering rejects forced diffuse shading with exit status 1.
The check uses the final option value after parsing all input files, so
`Option "forcediffuse" false` can clear the command-line default.

### Camera projection

The last `Camera` declaration selects the view. Perspective and orthographic
cameras use the film aspect ratio unless `"float frameaspectratio"` supplies
one. A four-value `"float screenwindow"` takes precedence in either parameter
order. For example, a ratio of `0.5` gives the window `[-1 1 -2 2]`.
An incorrectly sized window produces a diagnostic and falls back to the
aspect ratio. Minst rejects a zero aspect ratio or a non-finite derived window.

Spherical cameras support `equalarea` (the default) and `equirectangular`
mapping. A realistic camera requires a readable `"string lensfile"`. Relative
lens paths resolve against the file containing the camera declaration, even
when a later file starts the world.

### Camera motion blur

Set the start and end transforms before declaring the camera. This camera
moves from x = 0 to x = 2 over one second and exposes the middle half of the
motion. The scene directives specify the inverse view transform.

```text
TransformTimes 0 1
ActiveTransform StartTime
Identity
ActiveTransform EndTime
Translate -2 0 0
ActiveTransform All
Camera "perspective" "float shutteropen" 0.25 "float shutterclose" 0.75
```

The shutter must close after it opens. Minst checks the saved transforms of
the final camera before loading its lens. A transform error reports the file
and position of that `Camera`, even in an included file. A valid replacement
clears an earlier transform error.

Each ray carries an absolute shutter time. Outside the transform interval
the camera stays at the nearest endpoint.
Within the interval the renderer interpolates translation, rotation along
the shortest quaternion arc, and scale and shear. The `camera` and
`cameraworld` frames use the midpoint of `TransformTimes` and remain fixed
throughout the exposure. Named coordinate systems preserve both transforms.

Ray differentials, camera importance sampling and camera-space G-buffer
channels use the same sample time as the path. World-space G-buffer channels
use the fixed render-to-world transform. EXR film output records
`worldToCamera` at shutter open. Perspective and orthographic cameras also
write `worldToNDC`. As in v4, both matrices use the EXR `m44f` type even
when rendering in double precision.

Ray time also controls moving shapes and nested instances.
A shape can move independently of its enclosing instance. Animated light
transforms remain unsupported.

`imgtool info` prints each available matrix. `imgtool convert` keeps them
when writing another EXR. Reprojecting with `imgtool makeequiarea` retains
the camera frame and drops the original NDC mapping.

### CPU integrators

`simplevolpath` uses single-wavelength delta tracking, with absorption,
scattering and null collisions sampled from each medium majorant. Like v4,
it accepts area and infinite lights, passes through interface materials,
and fails if a surface BSDF returns a scattering sample. Use `volpath` for
scenes with delta lights or scattering surfaces.

The `function` integrator measures sampler error over the film's pixel bounds.
Each row gives the sample count and mean squared error. The available functions
are `step` (default), `diagonal`, `disk`, `checkerboard`, `rotatedcheckerboard`
and `gaussian`.

```pbrt
Film "rgb" "integer xresolution" 64 "integer yresolution" 64
Sampler "paddedsobol" "integer pixelsamples" 64
Integrator "function" "string function" "disk"
    "string filename" "disk-mse.txt" "string imagefilename" "disk.exr"
WorldBegin
```

- Report names follow the integrator's `filename`, then `--outfile`, then
  `<function>-mse.txt`. The optional `imagefilename` writes a grayscale preview
  at 256 samples per pixel. The Minst CLI returns exit status 1 if either
  requested output cannot be written.
- With the default `"bool skipbad" true`, stratified sampling evaluates square
  counts, padded Sobol reports powers of two and Halton reports powers of six.
  Set it to `false` for a row at each count. Use `paddedsobol` instead of
  `sobol` for this integrator, as in v4.
- The regular CPU renderer selects the last `Integrator` declaration and
  rejects an unknown name. `ao` remains a Minst alias for `ambientocclusion`.
  `--wavefront` selects its own integration path.
- ZSobol uses the greatest power of two at or below the requested count.
  PMJ02BN uses v4's tile ordering and supports the full 65,536-sample table.
  In quick renders the independent sampler retains its normal sample count.
  Other samplers use one sample, and MLT reduces bootstrap and mutation counts
  by a factor of 16 with a minimum of one.

### Other CLI limits

The Minst renderer rejects the following v4 options.

- GPU and interactive rendering use `--gpu`, `--gpu-device`, `--interactive` and `--fullscreen`.
- Pixel diagnostics and debugging use `--pixelmaterial`, `--pixelstats` and `--debugstart`.
- Logging controls include `--log-file`, `--log-level` and `--log-utilization`.
- Progressive output and error tracking use `--write-partial-images`,
  `--mse-reference-image` and `--mse-reference-out`.

## Verification

Both `all` and `test` build the programs, run the lml Zero-CRT link checks and
execute the two native test suites. The driver copies shared fixtures from
`ll/tests/data/` and four EXR files from `cs/tests/Pbrt.Tests/Data/` to a fresh
temporary directory for each test program. It removes the temporary output afterward.
Use `apps` to skip the tests, or use one executable name as a target.

```sh
make -C minst check
make -C minst FLOAT_AS_DOUBLE=1 check
make -C minst tables
make -C minst pbrt
make -C minst TARGET=linux-aarch64 check-zero-crt
```

The `check` target checks formatting, tests the table reader and lints each program.
The `check-zero-crt` target builds all nine programs without executing the target
binaries. Explicit target builds write to a subdirectory named for the target.
Cross-linking depends on lml and the host SDK. Use a native Windows or macOS host for
those target families. Run the [CLI regression checks](../tools/check_minst_cli.py)
after a complete build.

```sh
python tools/check_minst_cli.py --check-libraries minst/build
python tools/check_minst_cli.py --check-libraries --fp64 minst/build-double
```

## Source and data layout

- `src/single/` and `src/double/` contain the explicit precision variants.
  Both start at `pbrt.ms`. The companion programs share `src/single/tools/`.
- `scene/`, `render/`, `integrators/` and `numeric/` implement scene loading,
  geometry, light transport, filtering and spectral math. `formats/` and `runtime/`
  provide image, mesh, command-line and runtime integration.
- `abi/` describes value records, native buffer offsets, unaligned field access and
  calls to lml packages and compiler intrinsics. `std.native` provides raw memory
  operations, statics, callbacks and compile-time asset embedding.
- [tools/tables.ms](tools/tables.ms) reads the integer arrays in
  `v4/src/pbrt/util/{pmj02tables,bluenoise,sobolmatrices}.cpp` as numeric data.
  It expands the implicit zero padding on each van der Corput row. These files
  are never compiled. The other constants, including spectra, sky model coefficients
  and test inputs, are exact hexadecimal words in [tables/](tables/).
- `make -C minst tables` rebuilds the little-endian input files and verifies them
  against [tables/SHA256SUMS](tables/SHA256SUMS). The four shared
  [RGB-to-spectrum tables](../data/rgbspectrum/) are also verified before embedding.
  Generated files stay under the selected build directory.
- [tools/build.py](tools/build.py) stages the Minst sources and the compiler's stock
  startup files. It passes the output of `minst emit` unchanged to lml. The final
  executable contains the data it needs, including all four RGB tables in the renderer.

See [NOTICE.txt](NOTICE.txt) for source credits and third-party notices and the
[repository license](../LICENSE.txt) for the Apache License 2.0.
