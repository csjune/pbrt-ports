# Regression Tests by CPU Port Defect

[CPU comparisons](CPU_PARITY.md) · [CPU reference selection](V4_REFERENCE.md) · [Numerical precision & parity policy](PRECISION.md) · [Cross-port optimization matrix](OPTIMIZATIONS.md)

Unit tests feed identical inputs directly into individual functions. Defects that cannot be isolated in a single function—parser configuration, RNG consumption order, medium boundaries, repeatability—are covered by passing small scenes to the real executables. This does not automatically imply identical results across different CPU compilers and math libraries.

## How to Reproduce

Run from the repository root with Python 3.10+ and non-PGO CPU executables. `PORT` and `REF` must be distinct executables, with `REF` built from the unmodified, pinned `v4/` submodule in the same precision. Shared checks require no personal measurement data or network access beyond the explicitly specified external scenes.

```sh
python3 tools/check_parity_cli.py "$PORT" -v
python3 tools/check_parity_cli.py "$PORT" --reference "$REF" --strict -v
python3 tools/check_path_parity.py "$PORT" "$REF"
python3 tools/check_path_parity.py "$PORT" "$REF" --case glasspath --case glassvolpath --spp 1024 --seeds 4
python3 tools/check_path_parity.py "$PORT" "$REF" --case fog_point --case fog_point_two --case fog_point_six
python3 tools/check_path_parity.py "$PORT" "$REF" --case fog_surface --case fog_area --case grid_point
python3 tools/check_path_parity.py "$PORT" "$REF" --case fog_tri_single --case fog_tri_pair --case fog_area --case fog_point
python3 tools/check_rgb_tables.py "$REF_TABLE_CPP" "$PORT_TABLE_CPP_OR_BIN"
python3 -m unittest discover -s tools -p test_parity.py
python3 tools/check_path_parity.py "$PORT" "$REF" --scenes "$SCENES" --case night --case night_repeat --case nanovdb
```

- [157-input generator](../tools/parity_cases.py) and [shared CLI check](../tools/check_parity_cli.py): the default 104 checks cover 87 setting-delta pairs, 16 standalone inputs, and a clip-plane black-image check. All decode FP32 PFM outputs and verify dimensions and finite values. Black images are allowed only for the two specified clip-plane renders. `--strict` also compares changed-pixel counts against upstream and separately checks exact RGB numerical agreement on all 157 images; matching whether a pair changes does not guarantee numerical agreement.
- [Path comparison](../tools/check_path_parity.py): 49 generated candidate/reference pairs (50 with `--compare-mix`, which adds `mix`) and two same-binary repeats, plus 3 external cases when `--scenes` is given. Defaults to seed 0 and 1 thread. In the default and energy modes, `--seeds N` compares images averaged across seeds `0` through `N−1`. Surface cases default to 32 spp; SPPM uses fixed per-grid budgets; MLT uses a separate mutation budget; external night (160×85) and cloud (24×16) cases use 128 spp. `--case` can be repeated.
- For a reference rebuild use `--exact`: compare the FP32 RGB payload **per seed**, including signed zero, rather than the PFM header or an average. `--max-rel-mean PCT` instead checks the mean RGB change in percent. These options are mutually exclusive. With neither option, MAE `1e-5` is a diagnostic threshold for spotting sample-path divergence, not a test for statistical energy bias.
- `*_repeat` runs the **same port** twice in fresh processes (seed 0 normally; every selected seed with `--exact`). The separate `mix` case compares the candidate directly with the pinned fork under `--compare-mix --exact`.
- Comparisons report `FAIL` (value mismatch) or `ERROR` (execution, file or format error) without an expected-failure list. The default 104 port CLI checks need no upstream executable. See the [reference policy](V4_REFERENCE.md) for the separate CI comparisons against C and v4.

The spectral table comparison command takes upstream `rgb2spec_opt` C++ output and a port's C++ or little-endian binary output for the **same colorspace**. Differences in table generation are separate from lookup formulas; any single mismatch exits with code 1.

## CPU math

The [v4 implementation](../v4/src/pbrt/util/portable) also ships as a
[standalone mirror](../data/math/cpu) for v4o and cpp. Their builds work
without the v4 checkout. The [mirror check](../tools/check_cpu_math.py)
compares every source and shared test fixture, then regenerates the five
coefficient tables using Python's standard library. With Linux executables
it also checks for imports of system math functions. GLFW's display gamma
and window geometry use `powf` and `round`, which are excluded from this check.

```sh
git submodule update --init v4
python3 tools/check_cpu_math.py
python3 tools/check_cpu_math.py --binary v4/build/pbrt --binary v4o/build/pbrt
for port in v4 v4o cpp; do
    "$port/build/pbrt_test" --test-filter 'CPUMath.*:FastExp.*:Sampling.CosineRimSupport'
done
```

The [C# implementation](../cs/src/Pbrt/Util/CpuMath) uses the same coefficient tables.
Run `python3 cs/tools/gen-cpu-math.py --check` to detect stale C# constants.
[MPFR digests](../cs/tests/Pbrt.Tests/Util/LibmTests.cs) check reproducible scalar results.

Repeat with `build-double` for FP64. The [shared fixtures](../data/math/cpu/cpu_math_tests.inc)
use MPFR-rounded values and exact checks for ties, subnormals, signed zeros,
large angles and integer bounds. The accumulated transmittance test allows
roundoff from 16 successive products. EWA and Mitchell filter tests exercise
the selected precision. Dense spectra check both scalar and packet lookups
before narrowing wavelengths to integer indices.

The FP32 3D checkerboard test places a wall on a cell boundary. The last
bit of a camera ray can select a different cell. The transport check uses
the shared CPU reference for every port. It checks inside-cell colors and
requires exact camera translation invariance.

For a cross-runtime comparison on Linux, run the **same** executable through
each runtime's loader with a matching library path. Use the resulting wrapper
as `--reference` to `check_camera_cli.py` and `check_render_parity.py`. The
comparisons use decoded RGB values, excluding container metadata. GPU
device functions follow CUDA's math implementation.

## Live comparisons with the v4 fork

[The scene generator](../tools/render_cases.py) writes complete, small inputs and local
PNG, PFM, PLY, measured BRDF and import fixtures. [The runner](../tools/check_render_parity.py)
executes both renderers in fresh processes. No scene downloads or saved reference
images are needed. Use the same precision and CPU target for both executables.

Check the spectral fit first. Different host cube-root implementations used to
change low-intensity coefficients before rendering began. Both fitters now use
the same uncontracted Lab calculation. The first test checks each 16³ sRGB fit
against a fixed digest of the decoded values. The second compares all four
64³ tables generated by v4 with the [data used by v4o](../data/rgbspectrum/README.md).
The explicit paths make missing executables or tables a test failure.

```sh
PBRT_V4_RGB2SPEC_OPT=v4/build/rgb2spec_opt \
PBRT_V4O_RGB2SPEC_OPT=v4o/build/rgb2spec_opt \
PBRT_V4_TABLE_DIR=v4/build \
python3 -m unittest discover -s tools -p test_parity.py -k test_cpu_fitter_rounding -k test_tables_against_cpu_reference

python3 -m unittest discover -s tools -p test_camera_cli.py
python3 tools/check_camera_cli.py v4o/build/pbrt --reference v4/build/pbrt
python3 tools/check_camera_cli.py v4o/build-double/pbrt --reference v4/build-double/pbrt
python3 tools/check_render_parity.py v4o/build/pbrt --reference v4/build/pbrt --jobs 2
python3 tools/check_render_parity.py v4o/build-double/pbrt --reference v4/build-double/pbrt --fp64 --jobs 2
python3 tools/check_path_parity.py v4o/build/pbrt v4/build/pbrt --exact --compare-mix --compare-functions --seeds 2
python3 tools/check_render_parity.py --list --case 'oblique/*' --case 'texture/encoding/*'
python3 -m unittest discover -s tools -p test_render_parity.py
```

The default comparison checks every decoded FP32 RGB bit for each seed, even
with a double-precision renderer. It rejects missing, stale, malformed,
non-finite and unexpectedly black frames. A difference includes the scene,
seed, pixel coordinates, channel, values and bit patterns. Replayed scenes also
compare each executable's single-thread output against its four-thread output.
The v4o CI job runs the complete comparison against the pinned v4 fork in
both precisions. The [Linux cpp job](../cpp/README.md#linux-x64-ci-checks)
uses the matching v4o renderer for the same scenes, camera checks, strict
CLI controls and exact two-seed path comparisons. On Linux x64, C, Zig,
LLVM, [C#](../cs/README.md#compare-cpu-renderers) and Minst use the
[same comparisons against cpp](../.github/actions/compare-cpp/action.yml)
in FP32 and FP64. The Minst workflow builds and tests all seven standalone
tools before it runs the comparison. Even for
identical RGB, each renderer must reproduce its own material choices, tie
winners and texture controls. The four transport fixtures also have expected
seed groups. Two renderers ignoring the seed fail these checks together.

The [CLI flag checks](../tools/check_cli_flags.py) also compare jittered and
centered samples. A bare `--disable-pixel-jitter` enables the switch, and a
later `--DisablePIXEL_Jitter=FaLse` restores the default pixels. Only the
first equals sign separates the option from its value. A second equals
sign in a filename survives unchanged, while `--quiet=true=ignored` and
empty boolean values must fail before writing an image.

For each pair and precision, the suite runs 1,861 cases with 2,389 per-seed
RGB comparisons. Each executable repeats 533 runs with four threads.
The cases cover medium boundaries, shadow transmittance,
light sampling, film filters, camera motion, samplers, texture filtering, named
materials, imported objects, displacement and closest-hit traversal. The
`integrator/*` group adds random walks, light tracing, photon mapping, ambient
occlusion, simple path tracing with independent light and BSDF sampling switches,
and simple volume paths through scattering and emitting media. All 46 inputs
must produce positive radiance. Multi-seed cases must respond to a seed change.
With `--force-diffuse`, ambient occlusion draws reflectance samples before
the hemisphere sample. The image must change. The dispersion case
compares glass with an equivalent mixed material and checks that using a
constant index of refraction changes the result.
ACES cases also exercise D60 normalization and conversion to sRGB for PFM output.

The [coverage workload](../tools/coverage/README.md) separates the original
1,816 cases from 28 feature tests, six production variants and 17 transport
regressions. The [coverage report](CPU_COVERAGE.md) gives the measured
change at each stage and the remaining gaps for all eight renderers.

A one-step Loop mesh must match a projected
octagon and differ from the input square. The star aperture must match its
stop-limited control and differ from a circular pupil. The Ptex cases check
explicit, missing, short and long face maps and mixed triangle/quad PLY files
with and without displacement. Each PNG row predictor and both flat and RLE
RGBE data are checked at texel centers against a separate encoding.

The [mesh CLI check](../tools/check_mesh_cli.py) requires a missing PLY
or unreadable header to stop rendering, identify the file even under
`--quiet` and leave no output. It also exercises area lights, included
shapes and two shapes sharing a mesh. The `--format`, `--toply` and
`--upgrade` modes must preserve the external reference without opening it.
Both an empty face list and a file containing only a pentagon must fail
at scene creation. In a file with usable faces, a foreground pentagon
must leave the triangle and quad pixels unchanged, including their Ptex
face IDs before and after displacement. Swapping just the two retained
IDs must change the pixels.

The `patch-map/*` inputs distinguish an area light's radiance image from
its bilinear mesh sampling map. Changing the sampling map alone must
change the samples, while a byte-identical copy preserves every pixel.
The mesh CLI check rejects missing and damaged sampling maps and verifies
that an explicit UV mapping bypasses the file lookup. The
`wavelength-walk/*` cases compare two dispersive glasses at a terminal
vertex and require a different result from a constant refractive index.
The BDPT light-side control puts the glass behind the camera.

The [observatory](../scenes/observatory/README.md) runs at smaller resolutions
with four camera types. Replacing the print or mist scale with 1 must preserve
every pixel. A zero scale must change at least one pixel in a thousand beyond
roundoff. Wavefront previews of the observatory, a scattering grid and a
moving subsurface scene must reproduce both the saved file and the original
single-threaded render over a loopback display connection.

The `mlt-chain/*` and `lanczos/*` cases reproduce the inputs from
[#218](https://github.com/csjune/pbrt-ports/issues/218) with seeds 0 through 3.
Each seed is compared separately. The MLT cases use 50 chains per seed,
10,000 bootstrap samples and a depth limit of four. The CLI overrides the
scene's mutation budget with 512 for the room and 2,048 for the portal.
This exercises 400 chains per renderer and precision. CI compares the final
pixels. In a separate trace at [24659816](https://github.com/csjune/pbrt-ports/commit/2465981605ab400306e7693471691cb5bd3b392c),
v4, C and LL agreed on all 2,138,112 accept or reject decisions in each
precision. The trace recorded one byte per proposal immediately after the
sampler accepted or rejected it. Each resulting frame matched its original
uninstrumented run.

The [C filter test](../c/tests/test_tex_film.c) checks Gaussian inverse-CDF
coordinates and signed weights against v4 before generating a ray.
At `(194.5, 30.5) / 256`, fusing the interpolation changes the result in
both precisions.

The Lanczos cases apply a radius-three sinc filter to the
[surface scene](../tools/pgo/surface.pbrt) at 48×32 and 192×128.
Signed weights can nearly cancel at eight samples per pixel. The comparison
retains large finite values and checks 64 samples per pixel independently.
Run just these cases with `--case 'mlt-chain/*' --case 'lanczos/*'`.

The `cloud/*` cases use transformed procedural clouds with default, smooth and
spectral coefficients. Simple volume, volume, wavefront, BDPT and MLT paths
must agree for both orderings of the opposite corners. Removing
the medium from the camera must change the image.

The `spectrum/*` cases compare thirteen wavelength/value pairs supplied inline
and in a file. Truncating the tail or extending the endpoint values outside the
table must change the result. The `conductor/*` cases compare an RGB literal
with a named constant on plain and coated metals. The `invert/*` cases compare
a scaled, inverted image to a constant computed after inversion and clamping.
The `outer-scale/*` cases compare a constant multiplier with a mix of identical
endpoints after inversion or RGB conversion, including zero and swapped operands.
The `mix/filtered/*` cases compare a minified mask with its coarsest mip texel
and unminified checks. Wavefront coverage includes nested mixtures, a camera
inside a medium and an orthographic camera.
Each check also requires a distinct result from its contrast scene.
The seven `filtering/*` cases use nested UV and 3D checkerboards on facing disks.
The CLI switch and an explicit `true` must agree. An explicit `false` must
restore the default filtered result and change the image. This covers path,
volume path, wavefront, BDPT, MLT, light tracing and SPPM.

The `terminal/*` cases illuminate the camera with an emissive glass surface
at depth zero. BK7 and F11 both select a single wavelength. A constant index
of refraction retains all four. Path and volume tracing must preserve that
difference even when they cannot extend the path.

The two `nanovdb/*` cases read a one-leaf density ramp in volume path tracing
and CPU wavefront mode. A scene translation cancels the file's grid offset,
which falls between adjacent single-precision values in the FP64 case.
Each renderer must reproduce its own grid at the origin and give a different
image when the camera medium is removed.

Two `displacement/*` cases scale a PLY triangle and its edge limit by
2^±80 in FP32 or 2^±560 in FP64. An inverse instance transform keeps the
projected size fixed. Only the new midpoint of the diagonal moves far enough
to block the center ray. Each renderer must match its own unit-scale image
and leave all three rays unblocked when the edge limit prevents subdivision.

Eight `shadow/quad/*` inputs vary the length of a point-light shadow ray
without changing its center direction. A bilinear patch must keep the center
pixel dark and both neighboring pixels lit. Each renderer also has to match a
pair of triangles covering the same square in path and CPU wavefront tracing.

The two `boundary-time/*` inputs follow a camera ray from a homogeneous
medium through a transparent interface. The animated sphere is already out
of view while the shutter is open. A reset to time zero brings it back into
view and blocks the entire environment. Both volume and wavefront tracing
must match their own lit final-pose control and black initial-pose control.

Six `subsurface/*` inputs check ray time inside and after a scattering object
in both CPU volume tracing and wavefront mode. A moving sphere reaches the
same final pose before the shutter opens in two animations. A moving panel
tests the shadow ray and the continuation toward a lit wall separately.
Each renderer must match its own lit control and reproduce a black frame
when the sphere is out of view, the panel blocks the light, or the path
cannot reach the wall at the requested depth. These controls detect shared
errors even when the v4 and v4o images match each other.

The `camera/*` group includes moving orthographic and spherical cameras with
BDPT. A separate [camera check](../tools/check_camera_cli.py) compares 53
frames bit for bit in each precision. It exercises `lightpath`, `bdpt` and
`mlt` with parallel and finite-aperture orthographic cameras, both spherical
mappings and a refractive lens. Each renderer must also match projected
energy ratios within 1% of geometric or independently integrated values.
For the fixed samples, differences from forward path tracing must stay
within 2% for total energy and 8% for normalized image L1 error. The MLT
limits are 5% and 20%. Uniform one-pixel emitters have a relative energy
limit of `1e-5`. The checks include filter borders, cropped films, visible
environments, hidden emitters, rejected light samples and invalid MLT budgets.

The [film check](../tools/check_film_cli.py) verifies that an invalid final
`Camera` reports its location in an included file and leaves the output
untouched. A later valid camera can replace an invalid one. Use
`--transforms-only` for just the camera tests. Add `--check-camera-errors`
for C, Zig, LL and Minst to check one-based columns and the shutter and lens
diagnostics. The [Minst motion checks](../tools/check_minst_motion.py) also
test shutter timing, wavefront rendering and the EXR projection matrices.

The [shared film check](../tools/check_film_cli.py) exercises BDPT strategy
images on all eight CPU implementations. It reads the EXR pixels independently
of the renderer, using a separate directory for each set of diagnostic files.
It covers the same cases as `BDPT.VisualizationMatchesFilm` in the reference
fork, [v4o](../v4o/src/pbrt/cpu/integrators_test.cpp) and
[cpp](../cpp/src/pbrt/cpu/integrators_test.cpp), as well as the
[C# tests](../cs/tests/Pbrt.Tests/BdptVisualizationTests.cs).

At depth zero, the only contributing strategy must reproduce the cropped
main image in both `visualizeweights` and
`visualizestrategies` mode. A partially covered emitter checks that misses
still count toward the filter weight. A point light and diffuse receiver
exercise the two strategies at depth one. Their weighted images must sum
to the main image with the same crop, reconstruction filter and RGB space.

The [portal check](../tools/check_portal_bdpt.py) averages four seeds using
512 samples per pixel for BDPT and 128 mutations per pixel for MLT. It checks
the full MLT frame and a four-row band with and without per-state clamping.
Path, BDPT and LightPath must keep a floor dark when the opening lies below
it or faces away, and illuminate the same floor through an upper opening.
Near and far portals separately check the escaped camera endpoint.
The [transport check](../tools/check_transport_cli.py)
also tests an interface between the receiver and the camera. LightPath
connections must be blocked. BDPT and MLT must transmit light through it.

All 15 `integrator/sppm/*` inputs compare each renderer at one and four threads.
Twelve fix the camera sampler seed while varying the photon seed. They cover
the 64-photon block and 8,192-photon batch boundaries. The rough conductor,
dielectric and coated diffuse fixtures also compare against a run without
`--force-diffuse`. The dense 60×40 fixtures exercise retracing when a block
would exceed its 4,096-deposit capacity.

The first nine `photon-grid/*` inputs cover empty sky and glossy passes, small grid
cells, far-away photon coordinates and extreme search radii. Seven compare
each renderer with its own depth-one result. The diffuse room keeps the
same direct light at depth one. None of the sampled photons reach the tiny
search radii, and the largest radii dilute their flux below output precision.
These controls catch shared failures such as zeroing camera light when the
squared radius underflows. Use the matching `--fp64` setting for a double
build. Run this group with the integrator instrumented for undefined behavior
to catch out-of-range cell conversions even when the saved pixels agree.

Three more `photon-grid/upper-*` inputs place a reflected photon on or just
beyond the upper grid face. A single pass with radius 1 must collect the
same photons as radius 2 at four times the indirect radiance. Radius 0.9999
isolates the camera term. Moving the patch by a quarter ULP still gives a
rounded distance of 1. Moving it by a full ULP must leave only direct light.

The [SPPM check](../tools/check_sppm.py) requires a scene diagnostic and no
output image for zero, negative zero and negative radii. It compares a pixel
in the full image with a one-pixel crop at the same explicit photon budget.
Hash collisions must leave its RGB unchanged. A second scene uses two mirrors to check that
two separate bounces of one photon both contribute. All CPU ports use
the same grid regression values.

Four `preview/sppm/*` cases receive the display updates over loopback during
the four-thread replay. For the full frame, two room crops and a sky crop,
the final RGB values must match the saved PFM pixel for pixel. Each saved
image must also match the one-thread render with the display disabled.

The 64 `image-light/*` scenes isolate one emitter at a time. Each exercises
scale and either total power or illuminance. Projectors, goniometric lights
with RGB or grayscale maps, textured area lights, skies and portals run
through path tracing, CPU wavefront, BDPT and light tracing. The sky inputs
cover floating-point PFM, sRGB PNG and linear QOI maps. Decoding either
8-bit format can produce values that need more than 24 significant bits
when sampling radiance and integrating power in FP64. Area-light power
normalization accumulates each channel in order. A per-texel sum can
round differently even with identical decoded pixels.

The 25 `measured/*` scenes use five generated tensor files. They cover
singleton axes, widely spaced and nearly uniform angular knots, different
wavelength grids and anisotropy. Scalar and four-wavelength interpolation
must preserve the spectral result in the active precision. The same angular
weights must be used to sample, invert and evaluate a distribution. The
unit tests also check an intermediate value between adjacent FP32 samples.

The separate path suite runs 58 checks with `--compare-mix --compare-functions`.
The `function` integrator reports mean squared errors as text. For each of
its six functions the suite validates the sample counts, checks that errors
are finite and nonnegative, and compares every value at one and four threads
for each seed. It also checks the known errors for a stratified step function.

A match on this finite set is evidence for those inputs. It cannot establish equality for
arbitrary scenes, builds or math libraries.

### Checking another port

Use `PORT` for a renderer executable or a built `Pbrt.Cmd.dll`. Add `--fp64`
for a double build. The following checks each isolate one decision that can
differ even when aggregate image error is small. They supplement the default
RGB check. They do not certify RGB equality.

```sh
python3 tools/check_render_parity.py "$PORT" --reference "$REF" --material-choices
python3 tools/check_render_parity.py "$PORT" --reference "$REF" --tie-choices
python3 tools/check_render_parity.py "$PORT" --reference "$REF" --texel-controls
python3 tools/check_render_parity.py "$PORT" --reference "$REF" --hit-masks
python3 tools/check_render_parity.py "$PORT" --reference "$REF" --seed-behavior
```

| Check | Cases | Independent evidence |
|---|---:|---|
| `--material-choices` | 24 | Each of 6,144 pixels must match one of the renderer's pure-material controls. The chosen child must agree with v4 at every pixel. Counts are checked against the expected proportions, including nested mixtures and endpoints. |
| `--tie-choices` | 133 | Repaint both surfaces all red, then all green. The original image must identify a unique winning color for each renderer. Compare the winners across renderers and check replays. |
| `--texel-controls` | 434 | Check colors, scalar channels, spectra, wavelength selection and material choices within each renderer. Require the contrast input to change the output. |
| `--hit-masks` | 412 | Compare the lit pixels with v4, fixed masks where specified and independent controls where available. Includes parallel rays, subnormal directions, shared edges, nested acceleration, finite segments, emitter scales, curves, PLY displacement and instanced blockers. |
| `--seed-behavior` | 36 | Compare scene and command-line seed controls within each renderer. Across renderers, compare which images change together when the sampler or global seed changes. |

Use `--case` repeatedly to restrict a run to supported paths. Quote patterns so
the shell leaves the wildcard intact. Unknown patterns and empty selections fail.
Report any selection explicitly when sharing results.

### Boundaries covered by the tests

- A triangle may accept a hit at the initial segment limit. After a hit, the
  next BVH node must enter strictly before the current limit. Primitives in
  the same original leaf still receive the primitive limit. Retain the binary
  split order and leaf membership when packing nodes for SIMD traversal.
  `tie/parallel/*` inspects both children after a parallel partition of 65,536
  triangles. `tie/leaf/*` targets a single unsplit leaf with 65,535, 65,536
  or 65,537 coincident faces. Only the final triangle is green.
  `tie/edge/*` aims at the shared diagonal of two adjacent triangles with
  distinct emitters. Off-axis geometry forces equal-count BVH selection or
  kd-tree edge sorting. Both declaration orders run on CPU and wavefront.
  `tie/hlbvh/upper/*` checks the surface-area split above the Morton treelets
  when following the Morton order alone would select a different emitter.
- Small projected triangles can have a positive lower bound on depth even when
  a conservative bound based on the projected edges is inconclusive. Tests also
  check rejected self hits, misses and the representable distance just below a hit.
- `texture/encoding/*` covers linear, gamma 1.8 and gamma 2.2 byte maps.
  `texture/alpha*` checks normalization before downsampling, including the
  second-level quantization boundary in scalar roughness and displacement maps.
  `texture/odd.png/*/black` tests a 13×7 source with out-of-range filter taps.
  `texture/normal/*` exercises RGB and RGBA normals with diffuse, coated and
  dielectric materials in the path, volume and wavefront integrators. Dropping
  the low bits of a linear sample can reseed a coated material's random walk.
- `texel/*` isolates the center, edges, corners and out-of-bounds taps under
  black, clamp and repeat wrapping. For black wrap a source of (255, 197, 113)
  gives (227, 176, 101) at all four corner texels. These checks use a zero
  footprint to select the base level. The separate `texture/*` scenes exercise
  nonzero footprints, including elliptical filtering.
- `decode/*` scales a known linear or custom-gamma grayscale or RGB code to a
  mixing probability of 0.375. Compare every material choice with a constant
  probability and use 0.25 as a negative control. The darkest inputs magnify
  any byte loss during the construction of the first mip level.
- `scalar/*` compares a roughness map with a separate single-channel image.
  Use Y for grayscale and the mean of the linear channels for RGB. If any
  source alpha is non-opaque, use alpha for the whole image, even where
  individual texels or mip levels round to opaque. The decision precedes
  conversion to half precision. Cases include 1-, 8- and 16-bit PNG data,
  color keys, palette transparency, point and bilinear samples, the last
  mip and weighted EWA taps. A different map must change the image.
- `color/*` checks that spectrum textures retain their original color or
  luminance when the source also supplies alpha.
- `alpha/*` uses a varying 13×7 field as roughness, displacement and shape
  opacity. Compare PNG, TGA and QOI files against a linear single-channel
  control. PNG also covers black, clamp and repeat wrapping. Tests with
  `--disable-image-textures` check the terminal mip independently.
- `pattern/*` covers procedural textures and transformed planar, spherical,
  cylindrical and UV mappings. Scalar lookups feed displacement or roughness.
  Spectrum lookups feed diffuse reflectance.
- `motion/*` moves a mesh or sphere, its enclosing instance, or both. These
  tests exercise all three rendering coordinate systems, including the
  interaction of the two animated transforms with the ray time.
- `mix/*` includes ordered names, ambiguous concatenations, UTF-8 and nested
  choices. The pinned fork hashes the hit point, outgoing direction and two
  independent name keys. Process addresses cannot enter that draw.

## Branch Checks for Sampling and Media

| Divergence point | Inputs and controls | Direct tests / scenes |
|---|---|---|
| Spectral table coordinates and density | Channel ties, grid points, emissive color normalization, cached vs. on-the-fly evaluation, 365, 410, 608, 710 nm | [v4o](../v4o/src/pbrt/util/color_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/ColorTests.cs), [C](../c/tests/test_media_lights.c), [LL](../ll/tests/test_math.ll), [table file](../tools/check_rgb_tables.py) |
| Wavelength and distance sampling | Visible wavelength/PDF rounding, exponential distance at `u=1`, survival-probability tails | [C optics](../c/tests/test_core_optics.c), [C media](../c/tests/test_media_lights.c), [LL](../ll/tests/test_math.ll), and `lml-ext/tests/test_sample_geometry.ll` |
| Phase function | Tilted frames, isotropic/anisotropic/clamp boundaries, sampled direction and PDF | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll) |
| Medium tracking | First and second collisions, no-medium surface and absorption-only controls | [v4o](../v4o/src/pbrt/media_test.cpp), [C#](../cs/tests/Pbrt.Tests/MediaTests.cs), [C](../c/tests/test_media_lights.c), [LL](../ll/tests/test_parity_fixes.ll), `fog_point*`, `fog_neutral*`, `fog_clear`, `fog_absorption` |
| Triangle area lights | Spherical coordinates, cosine weights, normals, position error, shadow seed, area fallback | [v4o sampling](../v4o/src/pbrt/util/sampling_test.cpp) · [shapes](../v4o/src/pbrt/shapes_test.cpp) · [lights](../v4o/src/pbrt/lights_test.cpp), [C# sampling](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs) · [shapes](../cs/tests/Pbrt.Tests/ShapesTests.cs), [C](../c/tests/test_media_lights.c), [LL sampling](../ll/tests/test_core.ll) · [VolPath](../ll/tests/test_phase5.ll), `fog_tri_single`, `fog_tri_pair`, `fog_area`, `fog_point` |
| Surface, grid & NanoVDB media | Rough conductor reflection & surface `wo`, `ApplyInverse(Ray)` error & boundary DDA, disk/EqualArea/infinite-light `pLight` FMA, NanoVDB trilinear/majorant | [v4o BSDF](../v4o/src/pbrt/bsdfs_test.cpp) · [media](../v4o/src/pbrt/media_test.cpp), [C# BSDF](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [media](../cs/tests/Pbrt.Tests/MediaTests.cs), [C optics](../c/tests/test_core_optics.c) · [media](../c/tests/test_media_lights.c), [LL math](../ll/tests/test_math.ll) · [VolPath](../ll/tests/test_phase5.ll), and `lml-ext/tests/test_nanovdb.ll`, `fog_surface`, `homogeneous`, `grid_point`, `grid`, `nanovdb` |
| Coating, dielectric, conductor & AreaLight | Local BSDF frames, rough dielectric `Sample_f`, `TrowbridgeReitz`/`Conductor` PDF, `Refract` normal dot, `DiffuseAreaLight::SampleLi` normalization | [v4o](../v4o/src/pbrt/bsdfs_test.cpp) · [C# BSDF](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [C# lights](../cs/tests/Pbrt.Tests/LightsTests.cs) · [C optics](../c/tests/test_core_optics.c) · [LL core](../ll/tests/test_core.ll) · [LL math](../ll/tests/test_math.ll), `cc*`, `cd*` |
| Spectral table generation (`rgb2spec_opt`) | Uncontracted Lab fit, fixed 16³ digest, cross-port comparison and all four 64³ tables | [test_parity.py](../tools/test_parity.py) `test_cpu_fitter_rounding`, `test_rgb2spec_opt_res16_parity`, [check_rgb_tables.py](../tools/check_rgb_tables.py) |

### Current seven-way checks

The optional `v4-synthetic-parity` job in [CI](../.github/workflows/ci.yml) checks v4o, cpp, C#, C, LL and Zig directly against v4. The first command reproduces its 15 **FP32** checks with non-PGO builds. The complete default suite has 49 different-renderer checks and two same-renderer repeats. The second command applies the `1e-5` MAE limit to the four-seed mean image in either precision. The ±4% energy check runs separately. See the [measured failures](CPU_PARITY.md#limits-and-diagnostics).

```sh
python3 tools/check_path_parity.py --case fog_flat_point --case fog_flat_area \
    --case grid_two --case grid --case grid_point --case fog_surface --case fog_area \
    --case homogeneous --case cc --case cd --case ccmd --case cdmd --case cc_front \
    --case cc_direct --case cc_flat "$PORT" "$REF"
python3 tools/check_path_parity.py "$PORT" "$REF" --spp 128 --seeds 4
```

| Regression | Repro → change | Entry point |
|---|---|---|
| Mixed temperature/density extents; empty event draw | `df57180` → `4d6d76c`, `49e56b9` → `179567e` | [C](../c/tests/test_media_lights.c), [Zig](../zig/src/geo/media.zig), `explosion` |
| Subsurface entry footprint | `42e80f6` → `a5751ca` | [LL scene](../ll/tests/test_phase5.ll), `head` |
| Disk/hemisphere and filter table | `0c78cef` → `dfaab72`, `7976ff2` → `922b61f` | [C camera](../c/tests/test_tex_film.c), [C# filters](../cs/tests/Pbrt.Tests/FiltersTests.cs), [LL math](../ll/tests/test_math.ll), [v4o sampling](../v4o/src/pbrt/util/sampling_test.cpp) |
| Emitter and phase | `e7c8f3a` → `d6c7c6e`, `b5c913e` → `df39bf6` | `fog_tri_single`, `fog_tri_pair`, `fog_point_two`, `fog_point_six` |
| Triangle receivers and sphere | `3b87068` → `511378b`, `8fd2a9b` → `0cd6d9a` | `fog_flat_point`, `fog_flat_area`, `fog_area`, [C](../c/tests/test_geo_bvh.c), [C#](../cs/tests/Pbrt.Tests/ShapesTests.cs) |
| LL smooth triangle normal | `ab1d92b` → `6120a87` | [parity/triangle_shading_normal](../ll/tests/test_parity_fixes.ll), [coated panel and real-scene comparisons](CPU_PARITY.md#ll-smooth-triangles) |
| LL geometric normal on triangle hits | `247013c` → `a32ce8c` | [parity/tri_emitter_normal and parity/tri_normal_edges](../ll/tests/test_parity_fixes.ll), [secondary rays](CPU_PARITY.md#ll-ganesha-secondary-rays-and-fp64-tangents) |
| LL double tangent and product rounding | `bf67713` → `048702d` | [fp64/difference_of_products and fp64/cross_product_rounding](../ll/tools/gen_fp64.py) |
| Frames, Fresnel, BSDF and PDF | `5856c11`, `5b3febf` → `40b7a36` | `cc*`, `cd*`, [cpp](../cpp/src/pbrt/bsdfs_test.cpp), [LL](../ll/tests/test_core.ll) |
| Grid entry, LL light sampling | `10bc25c` → `0f39a0c`, `c394d48` → `672ae5b` | `grid_two`, `grid`, `homogeneous`, [LL](../ll/tests/test_core.ll) |
| Double near plane and secondary shadow | `04c7628` → `20beb72`, `lml-ext` `e0dabc2` → `db2f7a2`, pin `ff49b6b` | [LL double camera](../ll/tools/gen_fp64.py), [LL shadow](../ll/tests/test_phase5.ll), [Zig](../zig/src/core/film_camera.zig), [C](../c/tests/test_tex_film.c) |
| Coefficient generation, not just shipped tables | `eab8407` → `fcdfb87` | `test_rgb2spec_opt_res16_parity` with `PBRT_REQUIRE_RGB2SPEC_PARITY=all` |

The original checks below remain useful. `00e1cdb` fixed [15 CPU test oracles](CPU_PARITY.md#reference-tests) without changing the renderer in `25a92cf`.

### Seven-way checks against `25a92cf`

Use [these builds](V4_REFERENCE.md) and disable native training in the ports. See the [CI matrix](../.github/workflows/ci.yml) for executable locations and prerequisites. Run from the repository root, with the matching `v4` build and all six ports available:

```sh
PBRT_V4_TABLE_DIR=v4/build python3 -m unittest discover -s tools -p test_parity.py -k tables_against_cpu_reference
PBRT_REQUIRE_RGB2SPEC_PARITY=all python3 -m unittest discover -s tools -p test_parity.py -k rgb2spec_opt_res16_parity
python3 tools/check_path_parity.py "$ZIG" "$C" --exact
python3 tools/check_path_parity.py "$CPP" "$V4O"  # FP32, normal non-conservative kernels
python3 tools/check_path_parity.py "$PORT" "$REF" --spp 128 --seeds 4 --max-rel-mean 4.0
python3 tools/check_parity_cli.py "$PORT" --reference "$REF"
```

| Change | Test first → implementation | Evidence and limits |
|---|---|---|
| Binary64 phase, chord, distance and disk support | `6848441` → `8477bbd`, `ce6ee03`; lml-ext `0443af3` → `00ce79c` | [Sampling and validation](CPU_PARITY.md#binary64-sampling-and-the-single-child-traversal-key) |
| LL double sum of products and full-width MBVH8 single-hit mask and distances | `874293e` → `37fbc3b`, `228deeb` → `181c02c` | [Width check](../ll/tests/check_fp64_keys.py), `tabvolpatha`, `tabvolpathb` |
| Wavefront medium and shadow seeds, raw incoming direction | `1fb31db` → `4f67776`, `a715681` → `28e75f5` | [C](../c/tests/test_wavefront.c), [Zig](../zig/src/integrators/wavefront.zig); coverage count alone missed a displaced dark pixel |
| FP32 spherical triangle | `6c013b8` → `b5bcf28` | [cpp `TriangleHalfChordRounding`](../cpp/src/pbrt/util/sampling_test.cpp) tests PDF and barycentrics. [LL](../ll/tests/test_phase5.ll) has a separate one-sample shadow endpoint check. The 32-spp port control is not upstream bit identity. |
| Medium position at a second scatter | `57ce897` → `2911fb0` | [C](../c/tests/test_media_lights.c), [C#](../cs/tests/Pbrt.Tests/MediaTests.cs), [LL](../ll/tests/test_math.ll), [Zig](../zig/src/geo/media.zig). Displacement rounds before addition. Test separate from shape-specific arithmetic. |
| Coefficients and floor reflectance | `c5a2b9c`, `58ddd9a` → `4f2488e` | [cpp](../cpp/src/pbrt/util/color_test.cpp), [v4o](../v4o/src/pbrt/util/color_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/ColorTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll), [Zig](../zig/src/core/spectrum.zig). Include actual wavelengths near the glass-path roulette split. |
| Tables, fitters, tool selection | `33da09d` → `462403e`; `851ca09` → `a709d45`, `678f6da` | [Fitter and data checks](../tools/test_parity.py) require all seven programs in the full job. A missing generator is not a successful comparison. |
| Visible inverse and power packet | `7f47cb9` → `febff7e` | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [cpp](../cpp/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SpectrumTests.cs), [C](../c/tests/test_core_optics.c), [Zig](../zig/src/root.zig), [LL wavelengths](../ll/tests/test_math.ll) and [alias boundary](../ll/tests/test_core.ll). The 830 nm lane is supported only in the FP32 packet. |
| ZSobol dimension overflow | `92c7e95` → `f9f599f` | [Zig sample indices](../zig/src/core/sampling.zig) at dimensions 3, 4, 5, 63 and 64; [Wavefront medium control](../zig/src/integrators/wavefront.zig) at 4 and 8 spp. [Explicit ZSobol comparison](CPU_PREFLIGHT.md#zig-zsobol-dimension-width) |
| Seven-engine runner | `d760a09` → `52fd6a4` | [Plan and checkpoint tests](../tools/test_bench.py), not performance samples. Old five-engine checkpoints must not be resumed as seven-engine runs. |

The optional job also runs FP32 control comparisons with C for LL, Zig and C#. The extra C++ comparison uses v4o as the reference for cpp. The two-precision `--exact` Zig/C check covers synthetic scenes only. No threshold above establishes full-scene equivalence.

## Historical Defect → Test Index

| Audit / path | Input or decision point | Tests |
|---|---|---|
| A01, B01 | Angle 359.9997° and full sphere, worker FTZ/DAZ and real subnormal I/O | `phifull/phiwide/phicut`, [sys_thread_pool](../c/tests/test_main.c) |
| A02 | BSSRDF scale 1/15 in Path and VolPath | `tabpatha/b`, `tabvolpatha/b`, and repeat seeds |
| A03–05, C11 | Coating thickness, texture, seed, g, sample count, depth; coated-conductor internal reject/accept and independent MIS density | `cc*`, `cd*`, [C](../c/tests/test_core_optics.c) · [LL](../ll/tests/test_core.ll) · [C#](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [v4o](../v4o/src/pbrt/bsdfs_test.cpp) |
| A06–07 | 8/9-level textures, 32/33-level materials, cyclic references | `mat*`, `mix*`, `scale*`, [transport check](../tools/check_transport_cli.py) |
| A08–10 | Default spp, stratified grids and jitter, four randomization modes | `ind*`, `strat*`, `sam*`, `*none`, [LL](../ll/tests/test_core.ll) |
| A11–12 | Scene jitter options, BDPT/MLT normalization | `pathpixel`, `pathwave`, `volpathpixel`, `volpathwave`, `*reg` |
| A13–14, C01–02, C08 | Light selection, distance, Power floor, black lights, spectral, mesh units, AliasTable | `ex*`, `weak*`, `two*`, [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll), [lights & transport](../tools/check_transport_cli.py) |
| B02, B06 | Large EWA footprints, ellipse equations, filter grids 1,056×1,024 and 4,128×64 | [C film](../c/tests/test_tex_film.c), [v4o Image](../v4o/src/pbrt/util/image_test.cpp), `wide32/33`, `core/v4_filter_sampler` |
| B03–04, C07 | BSSRDF radius, inversion, candidates, exit tangent; sphere interval arithmetic and surface coordinates | [v4o](../v4o/src/pbrt/shapes_test.cpp), [C](../c/tests/test_geo_bvh.c), [LL](../ll/tests/test_parity_fixes.ll), `tabvolpath*` |
| B05, C12–13 | Hair width, I₀, attenuation; conductor Fresnel and measured BRDF | [C optics](../c/tests/test_core_optics.c), [LL Phase 5](../ll/tests/test_phase5.ll), [v4o BSDF](../v4o/src/pbrt/bsdfs_test.cpp) |
| B07 | One deposit per hit and receiver, repeated bounces, closed grid bounds, normal weighting, photon dimensions and replay | [SPPM](../tools/check_sppm.py), `sppm_*` (8 cases), `photon-grid/*` (12 cases), [SPPM.PhotonBounceDimensions](../v4o/src/pbrt/cpu/integrators_test.cpp) |
| C03–04, C10 | Sphere/disk/curved-surface emission points, projected PDF, perspective connection, rectangular incident samples | [LL shapes](../ll/tests/test_phase5.ll), [LL `core/patch_incident`](../ll/tests/test_core.ll), `patch`, `patch_depth1/2`, `patch_volume`, `patch_warped`, [portals](../tools/check_portal_bdpt.py) |
| C05–06 | Long paths, empty bounds, sample budgets | [check_deep_paths](../tools/check_transport_cli.py), [portals & MLT](../tools/check_portal_bdpt.py) |
| C09 | Homogeneous and grid media, declaration-time transforms, NanoVDB | [check_medium_space](../tools/check_transport_cli.py), `homogeneous`, `grid`, `nanovdb` |
| C14–17 | Mixed-material repeatability, mesh normal summation, float attributes/binding | `mix_repeat`, [meshes](../tools/check_mesh_cli.py), [LL packages](../ll/tests/check_packages.py), port sampling unit tests |
| HDR environment maps, portals, BDPT | CDF knots, zero cells, film/splat accumulation, portal transport & repeatability | [C optics](../c/tests/test_core_optics.c), [LL math](../ll/tests/test_math.ll), [portals](../tools/check_portal_bdpt.py), [film](../tools/check_film_cli.py), `bdpt_repeat`, `night`, `night_repeat` |
| Camera, ray differentials, triangles, curved surfaces, checker, normals | Filter inputs and shear formulas, transformed vertex normals, UV vs. shading differential separation, post-refraction patterns | [general transport](../tools/check_surface_cli.py), [coordinates & filters](../tools/check_transport_cli.py), [C#](../cs/tests/Pbrt.Tests/AggregatesTests.cs), [LL](../ll/tests/test_parity_fixes.ll) |
| Coating & glass follow-up paths | Plain silver, plane/sphere, front/oblique views, direct/multi-bounce, Path/VolPath, critical angle and medium selection | `ag`, `cc*`, `cd*`, `glass*`, [C optics](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll) |
| Diffuse reflection | Four samples on floor in front of glass, three disk-edge sample directions and zero PDF | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll), and `lml-ext/tests/test_sample_geometry.ll` |

This index maps defect classes to reproduction points. It does not claim that every port has independent unit tests for every item, or that every branch and official scene is proven equivalent. Differences that appear only in full scenes retain reference comparisons; once the first diverging function is identified, that input is also pinned as a unit test.
