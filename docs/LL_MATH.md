# LL arithmetic and library boundaries

[Arithmetic audit #250](https://github.com/csjune/pbrt-ports/issues/250) ·
[Paired trigonometry #251](https://github.com/csjune/pbrt-ports/issues/251)

Use the pinned CPU v4 implementation as the numerical reference, not a
particular CPU instruction count. LML's general-purpose routines optimize
within their own contracts. Matching the reference's estimator, rounding
order and sampling decisions is the renderer's responsibility. In particular,
`llvm.fma` specifies a fused result, `llvm.fmuladd` permits contraction, and
plain `fmul` followed by `fadd` without contraction rounds separately. The
same source expression in C++ can have different semantics under different
compile flags; CPU v4 here uses `-ffp-contract=off`.

## Tested paths

- **Full-range sine/cosine:** Eight same-argument pairs across camera rays,
  sphere sampling, light bounds, rectangular sampling and subdivision use
  `pbrt_sincos`. At the time of this experiment, `pbrt_fast_sincosf` was a
  sampling approximation. Both [entry points](../ll/lib/math/scattering.ll)
  now use the same CPU kernel. `math/trig_pair` covers 8,193 angles, signed zeros, quadrant
  boundaries, tiny/large angles, infinity and NaN (by class). On its own the
  change passed `check_path_parity.py --exact --seeds 2` in both precisions
  (51/51 each) against pre-change LL. No time claim for a full render.
- **Sensor:** `PixelSensor::ToSensorRGB` (`v4/src/pbrt/film.h`) computes
  `curve * SafeDiv(L, pdf)`. Average the four separately rounded products in
  wavelength order. Do not fuse the last three terms into the sum.
- **XYZ:** `SampledSpectrum::ToXYZ` (`v4/src/pbrt/util/spectrum.cpp`) instead
  computes `SafeDiv(curve * L, pdf)`. Divide the average by `CIE_Y_integral`;
  do not combine reciprocal normalization with averaging. This also applies
  to G-buffer albedo, not just a sensor preview.
- **Inner products:** `InnerProduct` (`v4/src/pbrt/util/spectrum.h`) sums
  rounded products in increasing wavelength order. Remove optional fusion in
  18 spectral sum sites. Preserve explicit FMA operations.
  `math/lut_order`, `math/xyz_order` and `math/y_order` failed before and
  passed after in both modes. The first two use a scalar X reference at all
  471 wavelengths and a zero-PDF lane. The third checks 32 distinct curves.
  The FP64 test generator must use the unsuffixed constant `106.856895`,
  not a widened binary32 encoding.
- **Uniform hemisphere, sphere and cone:** follow `v4/src/pbrt/util/sampling.h`
  for the radius and cone cosine. The general samplers allow contraction
  in `1-z*z` and `(1-u)+u*cosThetaMax`. The LL implementation rounds each
  product first, retaining the shared bounded azimuth kernel. `math/sample_round`
  compares 9,999 variable inputs with a noinline oracle at zero azimuth.
  At `-O3` on x86-64-v3 the old FP32 code failed only this test. Inlining the
  oracle or testing constants alone obscured the difference.

## Static inventory, not a mismatch count

Direct `call` sites in `ll/{lib,src}` and the generated project, excluding
libraries and tests. The first pair is the #250 baseline; the second pair
includes #252.

| Intrinsic | FP32 before | FP64 before | FP32 after | FP64 after |
|---|---:|---:|---:|---:|
| `llvm.fma` | 76 | 55 | 111 | 90 |
| `llvm.fmuladd` | 534 | 532 | 30 | 30 |

The 30 optional sites per precision are compressed slab decoding (21),
Burley (4), the measured-table uniformity check (1), packed hair kernels
(3) and the patch Jacobian (1). `ll/tests/check_packages.py` rejects
optional calls outside those functions and checks required fused results.
The audit concerns the **optional** inventory, not every pre-existing
`llvm.fma` or every expression in the renderer. It does not establish
all-path bit parity. The #250 and #252 arithmetic comparisons used the
same pre-update standard-library revision `788348e`.

## Non-PGO validation

LLVM 23.1.8, Linux x86-64, native Full LTO, CPU v4 `00e1cdb`.
Compare LL before the series (`fbf8226`) and after against the same v4
binary per precision. Use the 49 non-repeat cases from
`tools/check_path_parity.py` (no optional assets), one thread, seeds 0 and
1, default 32 spp where applicable. For each case and seed compute mean
absolute RGB channel error **before** averaging cases, giving each image
equal weight. This differs from the script's default error on seed-averaged
images. All comparisons use finite decoded binary32 PFM values.

| Reference | Mode | Images | Mean MAE before | Mean MAE after |
|---|---|---:|---:|---:|
| v4 | FP32 | 98 | 1.59525732e-6 | 1.59532611e-6 |
| v4 | FP64 | 98 | 9.34724890e-7 | 9.34724890e-7 |
| C# | FP32 | 8 | 3.50428309e-7 | 3.51022714e-7 |
| C# | FP64 | 8 | 5.87331467e-8 | 5.87331467e-8 |

C# controls: `glasspath`, `glassvolpath`, `cc`, `bdpt`. Against v4, FP32
MAE decreased in 54 samples, increased in 43 and was unchanged in one.
The largest absolute change in a sample's MAE was 1.49e-8. The slight
increase in the mean is **not** an accuracy improvement. These changes fix
specific evaluation orders established by independent reference tests;
they are not intended to tune a scene metric. FP64 outputs were numerically
unchanged at PFM precision, not necessarily internally bit-identical.

Both Mix and BDPT repeat checks passed per mode. LL unit tests: 217/217
FP32 (also `--opt O3 --cpu x86-64-v3`) and 236/236 FP64. Both links have
empty `NeededLibraries`; seven package graphs verified on five targets.
No PGO training or official performance measurements. Remaining expression
classification is tracked in [#252](https://github.com/csjune/pbrt-ports/issues/252).

## Follow-up: intersection rounding (#252)

`IntersectTriangle` (`shapes.cpp`) multiplies by gamma first in the error
bound and sums three separately rounded products for scaled distance. Match
that order in scalar and packed candidates (closest and any hit). Keep the
compensated `DifferenceOfProducts` edge FMA. `Triangle` in `shapes.h` also
uses separate products for position, UV and normal interpolation, including
alpha evaluation. `core/uv_order` failed before and passed after at O3 on
x86-64-v3 for 256 weights. Box surface area, propagated instance error,
ray lengths, analytic shape hits and sphere sampling follow the same
non-contraction policy. Use `(1-t)*a+t*b` for patch interpolation.

Compressed MBVH8 slabs are not a v4 expression. Keep the 21 optional decode
sites, but require the three fused checks in `quantize_axis` alongside the
separate and wider checks. The independent patch emitter Jacobian is also
outside the direct translation. `check_packages.py` guards these boundaries.
FP32 / FP64 tests: 218 / 237 passed; same 98 controls per precision as above,
FP32 mean MAE against v4 1.59531506e-6, FP64 unchanged (identical channels).

### Splines and measured materials

`InvertCatmullRom` in `util/math.cpp` evaluates two derivative products,
not their factored equivalent. For `SampleCatmullRom2D` (`util/sampling.cpp`)
`1.f/3.f` is binary32 even when `Float` is double; add `f1` before subtracting
`f0`. Evaluate the two Horner polynomials with required FMA and match
`NewtonBisection` endpoint and tolerance semantics. Its last evaluation before
either early return is at one. In `util/sampling.h`, `PiecewiseLinear2D`
requires FMA in recursive lookup, evaluation, the two sample columns and the
inverse PDF, but **not** in conditional CDF blending or the final sample PDF.
The uniformity detector and independent Burley profile are not v4 kernels.

`core/spline_order` failed on the original x86-64-v3 build. Using the test's
nodes, values and v4 CDF, compare `u=i/256` for `i=1..255` against CPU v4:

| Precision | Inverse differences | Sample x | Sample f | Sample PDF |
|---|---:|---:|---:|---:|
| FP32 before → after | 69 → 0 | 40 → 0 | 25 → 0 | 25 → 0 |
| FP64 before → after | 71 → 0 | 255 → 0 | 254 → 0 | 254 → 0 |

219 / 238 tests passed. Cumulative 98-control FP32 MAE vs v4 was
1.59583600e-6 (a small increase, not a quality gain); FP64 unchanged.

### BxDF and media

`HairBxDF` (`bxdfs.cpp`) evaluates `Pow<20>` and `Pow<22>` by recursive
squaring. Match this order and share a separately rounded sum of powers for
`SigmaAFromReflectance`. Cache the denominator, not its reciprocal, and divide
in both the gray and spectral paths. The extended `prepared_bsdf_bitexact`
test distinguishes the old cache value from the CPU expression. Keep the
independent packed longitudinal and azimuthal approximations separate from
v4's ordinary dot products, rotations, sample reconstruction and mixture PDFs.

Match separate products in UV and normal mapping, scalar and packed density
interpolation, grid coordinates, majorant bounds, cloud density, ray positions,
DDA steps and the three achromatic tracking paths. This is not a change to
sampling probabilities or to the separate NanoVDB library implementation.
FP32 / FP64: 219 / 238 tests passed. 98 controls each: FP32 mean MAE vs v4
1.59582941e-6, FP64 unchanged; no non-finite channels, Mix and BDPT repeat.

### Remaining families and cumulative checks

- `util/math.cpp`: use rounded `r*r` for both forward equal-area radicands,
  but required FMA in the inverse `EvaluatePolynomial`. The extended
  `math/sample_round` failed before. The old phase 5 fixture itself expected
  fused z. Calling CPU v4 on the same inputs gives FP32 `BE62C3D0`,
  `3F7C1584`; FP64 `BFCC587A3E000000`, `3FEF82B0902099E0`. Require exact z
  in both modes, not a broader tolerance.
- `shapes.cpp`, `cameras.cpp`, `util/mesh.cpp` and `util/transform.h`:
  weighted Lerp for curves and pupil bounds, separate lens and ray products,
  compensated Cross for displacement normals, translation last for ordinary
  PLY and displaced points (not the interval-point overload).
- `util/math.h::Mul`, `util/sampling.cpp`, `util/spectrum.cpp` and renderer
  call sites: separate matrix-vector, spectrum and filter accumulations,
  procedural texture evaluation, spherical rectangles, paired light bounds,
  projection coordinates, light sums, BDPT and MLT mappings. Preserve the
  FP32 image storage boundary in generated FP64.

Full LTO without PGO, 219 FP32 and 238 FP64 unit tests, 7 packages × 5
resolution targets, both Zero-CRT links and both repeat controls passed.
For the same 49 small cases × two seeds in each precision (no non-finite
channels), the FP32 MAE vs v4 changed from 1.59532611e-6 to 1.59585180e-6
(20 lower, 13 higher, 65 tied; largest increase 4.09e-8 on `tabvolpatha`,
seed 1). FP64 was unchanged at PFM precision (9.34724890e-7). The four
C# controls × two seeds had unchanged mean MAE in both modes.

External smoke checks, not performance measurements or convergence claims:
`bunny-cloud` (24×16, depth 8, 8 spp, seed 0) MAE vs v4 went from
0.025090 to 0.014996 (FP32), 0.026278 to 0.018214 (FP64). For
`pavilion-night` at 80×42, 4 spp, average the images for seeds 0–3 before
computing error. Six threads, decoded finite PFM RGB in each case.

| Precision | MAE before → after | Signed mean RGB difference vs v4 |
|---|---:|---:|
| FP32 | 0.0049271 → 0.0034126 | -0.4585% → +0.5594% |
| FP64 | 0.0052077 → 0.0054280 | -3.1671% → -3.8269% |

Seed-level errors move in both directions. These low-spp observations do
not establish a brightness correction or a uniform reduction in error.

## Isolated standard library update (#253)

With `23b2c7be` renderer sources held fixed, update only `lml-std` from
`788348e` to `d332fe7` in all seven lockfiles (45 entries); `lml-ext` stays
at `bf94820`. This includes the [packed binary64 math change](https://github.com/lml-pkg/lml-std/issues/16).
Generated FP64 calls `lml_exp4` four times and `lml_log4` twice statically.
Full non-PGO rebuild: the FP32 executable was byte-identical; FP64 code
changed. Both Zero-CRT links, default and x86-64-v3 O3 Full LTO unit suites
(219/219 and 238/238), imgtool (9/9), literals (6/6), generated traversal
keys and both contraction checks passed. All 7 package graphs verified on
5 targets (not execution tests on other platforms).

`tools/check_path_parity.py NEW OLD --exact --seeds 2` passed 51/51 per
precision: 49 old-vs-new cases × two seeds, plus two repeat controls.
Seed 0 of the two reduced external scenes above also matched in each mode.
Thus 200 paired finite PFM RGB payloads were byte-identical, not a claim
of internal FP64 equality or of faster rendering. The earlier low-spp
night variation is tracked separately in [#254](https://github.com/csjune/pbrt-ports/issues/254).

## Night BDPT path divergence (#254)

Using the same non-PGO 80×42 FP64 setup as #252, the four-seed 4 spp
pooled MAE vs CPU v4 was 0.0052077 before the series, 0.0053761 after
geometry, 0.0053880 after splines, unchanged after media, and 0.0054280
at `23b2c7be`. These are successive results, not independent effects.

In seed 0, replacing only `pbrt_tri_fill_si_lane` in the old generated
renderer changed 4,233/10,080 RGB channels, versus 4,254 for the geometry
commit. Changing only sampled-point UV, alpha or the tested BVH build
routines changed none; the triangle distance group changed 27. Groups
can interact. The surface change is the separate products and left-to-right
sum in `Triangle::InteractionFromIntersection` (`v4/src/pbrt/shapes.h`).
`core/uv_order` now checks **both** sampled and intersected triangles over
256 inputs. Reinstating just the old hit function fails that test on O3
x86-64-v3; the corrected FP32 suite passes 219/219.

Single-thread traces of the isolated hit change reproduced both six-thread
PFM payloads exactly. Of 13,440 paired pixel samples, 8,082 first differed
at recorded surface UV (sometimes also the shading normal). The first
observed discrete difference was BSDF flags/acceptance in 1,371, material
or triangle in 289 and hit/miss in 180. These counters cover the recorded
random walks, not all connection strategies. Example: pixel (0,7), sample
0, mode 1, vertex 4, triangle 1990, material 14. Identical incident ray,
position and three sampling variates; U and V each move one binary64 ULP,
the shading normal changes and the BSDF goes from PDF 7.343607 to rejection.
Do not restore contraction to fit a particular path.

At **16 spp**, seeds 0–7, the pooled RGB MAE was 0.0039303 → 0.0040127;
signed mean difference vs v4 was +1.709% → +1.736% (versus −3.167% →
−3.827% at 4 spp). Separately, the mean of paired per-seed brightness
changes, `100 * (sum(new) - sum(old)) / sum(v4)`, was +0.016 percentage
points (approximate 95% Student t interval, 7 df: −2.541 to +2.573).
This is consistent with sampling variation, not proof of zero bias. The
interval assumes independent seed replicates and is not a bound on MAE.

## Required FMA audit and optional-kernel experiments (#255)

Counts are static direct calls, not machine instructions. Of 111 FP32 / 90
FP64 required sites at `1e7e56e6`, **82 / 59 remain** in this revision.
`tests/check_packages.py` checks function and SSA result names for both
required and optional intrinsics; `make FLOAT_AS_DOUBLE=1 test` also checks
the generated IR. This does not cover contractions inside dependencies.

| Keep fused | FP32 | FP64 | Basis |
|---|---:|---:|---|
| Catmull-Rom and measured lookup | 28 | 28 | `SampleCatmullRom2D`, `PiecewiseLinear2D` |
| Equal-area inverse, FastExp and RGB sigmoid | 16 | 16 | `EvaluatePolynomial` |
| Triangle edges, bilinear determinant/edges, normal dot | 8 | 8 | compensated products, `Determinant`, `Dot(Normal3,Vector3)` |
| Sum/difference helpers in generated code | 0 | 4 | compensated `util/math.h` operations |
| MLT inverse erf | 18 | 0 | `ErfInv` FP32; generated double delegates to the library |
| NanoVDB inverse map | 6 | 0 | upstream `fmaf` in the single-precision map |
| MBVH8 quantizer | 3 | 3 | independent conservative checks for **both** decode orders |
| `visible_cosh` | 3 | 0 | internal argument-reduction approximation, not a v4 FMA |

The removed 29 / 31 were ordinary arithmetic: Fresnel moments (21 / 23),
`ctx.p() + wi * (2 * sceneRadius)` (3), MLT `Bounds2::Lerp` (2), NanoVDB
`Bounds3::Lerp` (1), and the legacy traversal normalization (2). Reuse
separately rounded normalization and density interpolation, not a generic
library policy change. Preserve the mixed `3.904945` literal in the first
moment. Direct CPU v4 archive vs extracted LL, `eta = i / 256`, i=1..1024:
**4,096/4,096** matching moment results across the two precisions. The old
FP32 endpoint and moment tests failed with the new oracle. Re-extracting
`NormalizedFresnelBxDF` and `BeamDiffusionMS` also corrected two stale FP32
expectations without increasing any tolerance.

### Forced contraction versus split products

Force just the 30 optional sites in #252 to `llvm.fma` or separate products
and sums in private builds. Both variants passed 219/219 and 238/238 O3
x86-64-v3 tests and 51/51 image checks per precision (49 controls × two
seeds plus two repeats). This does **not** establish equal intermediates:

- MBVH8: extract the real `quantize_axis` and decode 100,000 random groups
  of eight intervals per precision. Fused vs split changed 251,701 / 249,604
  endpoints but neither excluded an original endpoint. Not a proof for all rays.
- Burley: 32,768 inputs per routine; max absolute changes in scale, evaluation,
  sampled radius were 4.77e-7, 9.32e-10, 1.91e-6 (FP32) and 8.89e-16,
  1.74e-18, 1.78e-15 (FP64). All finite and nonnegative.
- Hair coefficients 0.5, 2 and 0/1/2, and patch coefficient 4, scale by
  exact powers of two or zero in the normal finite range. This observation
  excludes overflow and subnormal rounding and does not test the entire kernel.
- Measured materials: no classification changes on 32,768 uniform 11-knot
  grids per mode. Moving knot 7 by the tolerance (0.001) produced 3,037 /
  2,618 classification changes on those synthetic boundary cases. See #256.

### Non-PGO controls against CPU v4

Default and O3 units passed (219/219 and 238/238), as did imgtool (9),
literal tests (6), traversal keys, Zero-CRT, repeat controls, and package
checks (7 × 5). For the 98 paired inputs per precision used above, FP64 RGB
was unchanged. FP32 mean per-frame MAE rose from 1.596e-6 to 3.222e-4.
`mlt` seed 1 dominates: 2.90e-7 → 0.03155; changing **only** the raster
interpolation reproduces this magnitude. Do not tune v4 arithmetic to hide
a divergent Markov chain. Across 32 seeds the median `mlt` MAE changed
5.22e-7 → 5.45e-7, with 0 → 1 samples above 0.001. `mltreg` had one such
sample in each build. This trace did not isolate the later divergence.
The [#218 regressions](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork)
compare final pixels per seed.
For the eight C# controls per precision, mean MAE was 3.510e-7 → 3.510e-7
and 5.873e-8 → 5.873e-8. No performance inference.

Same reduced assets as #252: pooled MAE for `pavilion-night` was
0.0034126 → 0.0034428 (FP32), 0.0054280 → 0.0054327 (FP64); for
`bunny-cloud` 0.014996 → 0.013756 and 0.018214 → 0.019284. All ten
individual forced-fusion vs forced-split PFM RGB comparisons were byte
identical. These are different comparisons, not a claim of v4 bit parity.

## Measured-material parameter grids (#256)

The former LL `pl2d_check_uniform` tolerance of 0.001 could replace the
actual knots with an ideal grid, moving **both** the cell and its weights.
For `[0, 1.00048828125, 2]` at 1, CPU v4 selects cell 0 with right weight
`float(2048/2049)`, not cell 1 with right weight 0. This is independent
of whether the optional multiply-add in that check happened to fuse.

Use `FindInterval` on the stored phi, theta and wavelength values, then
interpolate the actual adjacent knots. Match `PiecewiseLinear2D` in
`v4/src/pbrt/util/sampling.h`: Sample subtracts `Float` endpoints;
Evaluate and Invert subtract `float` endpoints. All three store the right
weight in binary32 **before** forming the binary32 complement. In a
sampled BSDF the spectral lookup still uses Evaluate weights. The old
cache fields remain reserved for layout stability. Removing the test
leaves **29 optional sites** per precision, not 30.

`core/measured_knots` failed alone in both old suites. It covers singleton,
clamped, interior and exact knot cases and a width that distinguishes the
FP64 sampling and evaluation rules. For nine distinct parameter arrays
from local RGL assets and two synthetic arrays, compare the extracted LL
routine to v4 `FindInterval` and the corresponding weight expressions.
Test each knot and its immediate neighbors plus 8,193 evenly spaced inputs,
in both lookup modes: **181,788/181,788** matching indices and weight pairs
per precision. This isolates the parameter lookup, not every subsequent
BRDF operation or the precision of the entire measured-material pipeline.

Final non-PGO checks passed: FP32 220/220 and FP64 239/239 at both
default and O3 x86-64-v3 Full LTO, imgtool 9/9, literals 6/6, Zero-CRT,
traversal keys, both contraction checks, 7 package graphs × 5 targets,
Mix/BDPT repeats and finite PFM output. The small-control and C# means
are unchanged from #255 (including the MLT outlier). Relative to #255,
all six FP32/FP64 bunny and FP32 night paired frames matched byte for
byte. All four FP64 night frames changed: 4 spp pooled MAE vs CPU v4
0.0054327 → 0.0055124; signed mean difference −3.801% → −3.690%.

At 16 spp on the same eight seeds as #254, the final FP64 night pooled
MAE was 0.0040361 and the signed mean difference was +1.486%. Relative
to `23b2c7be` (before the pin, required-FMA and grid changes), mean
paired brightness shift was −0.262 percentage points (approximate 95%
t interval −0.890 to +0.366). Neither the seed-dependent sign nor this
interval establishes a systematic brightness improvement or regression.

### MLT acceptance and the BDPT light context (#201, #260)

With `tools/check_path_parity.py`'s `mlt` scene, FP32 seed 1, chain 1,
proposal 1555, the two renderers select bootstrap 3404 and the same raster
position. At draw 0.97893250 the old LL ratio (0.97893840) accepted while
CPU v4 (0.97888106) rejected. A separate primary dimension 5 discrepancy
came from the float log in ErfInv. Rounding `lml_log` to float *before* the
float polynomial reduces inverse-erf differences on the 24-bit grid, but
alone still left 621 different decisions. No change to LML or FP64 ErfInv.

The decisive difference was `ConnectBDPT(s=1)`: only the light-sampling
context moves toward `wo` for reflection alone or `-wo` for transmission
alone. Use resolved materials and evaluated lobes as in the path integrator;
keep the original vertex for scattering, visibility and MIS. With the offset,
the ratio matches v4. Sorting records by chain and iteration, all 179,712
bootstrap-index / draw / decision comparisons matched across `mlt` and
`mltreg`, seeds 0–3. Instrumented and ordinary PFM pixels matched. This is
not a bit identity guarantee for arbitrary chains or splat order.

Non-PGO CPU validation, RGB MAE of averaged images (unchanged MLT budget):

| Case | FP32 32 seeds before | FP32 32 seeds after | FP32 seeds 0–3 | FP64 seeds 0–3 |
|---|---:|---:|---:|---:|
| mlt | 9.85954e-4 | 3.20567e-7 | 3.02677e-7 | 4.59107e-9 |
| mltreg | 2.27012e-3 | 3.16816e-7 | 3.27089e-7 | 5.99440e-9 |

Repeat with `--case mlt --case mltreg --case bdpt --case bdptreg` at both
`--spp 32 --seeds 1` and `--spp 128 --seeds 4` against matching CPU v4.

### Measured tables (#257, #259)

`PiecewiseLinear2D` is mixed precision. Even in double builds, CPU v4
computes patch reciprocals as `1.f / (size - 1)`, integrates in double but
stores each prefix in float, and normalizes the float tables using a float
reciprocal. Preserve binary32 rounding at those boundaries, at Sample's
marginal and conditional fetches, and at Evaluate's return. The recursive
lookup itself uses `Float` FMA (phi, then theta, then wavelength). Raw
spectral and NDF data also get scaled by the reciprocal patch count before
interpolation and multiplied back afterwards. Cancellation is not bit exact.

`python3 tests/check_measured.py build-double/project` from `ll/` exercises
the actual internal IR using a 4×3 two-slice fixture against CPU v4; C and
Zig check the same normalized fixture. C and Zig also distinguish Sample
from Evaluate/Invert parameter widths. Zig now uses one spectral evaluator.

Isolated non-PGO path check: sphere, 24×16, Sobol 32 spp, depth 4, seed 1,
point + infinite illumination. All pixels finite. Decoded RGB MAE against
matching v4, before → after the table changes:

| Material | LL float | C and Zig float | LL double | C and Zig double |
|---|---:|---:|---:|---:|
| cm_white_spec | 1.344e-7 → 1.315e-7 | 1.075e-7 unchanged | 5.187e-9 → 0 | 5.239e-9 → 0 |
| acrylic_felt_white_spec | 1.083e-7 → 1.054e-7 | 1.033e-7 unchanged | 5.342e-9 → 0 | 5.384e-9 → 0 |

### Library calls and CPU operation order (#258)

The 13 scalar lerps (spectrum, procedural textures, film/camera, trimmed
logistic sampling) now use CPU `Lerp` in both precisions. For binary32
`t = a = 0.1f, b = 0.9f`, the weighted sum gives `0x3e3851eb`; the wider
monotone LML routine gives `0x3e3851ec`. Generic vector dots permit
contraction, including via length and normalization. Route ordinary vector
operations through the PBRT shading dot and normalization helpers, retaining
the distinct compensated normal dot and cross. `math/vec3_frame_octahedr`
checks the lerp and cancellation of separately rounded products. The IR gate
rejects reintroduction of those generic calls, including generated FP64.

Do not infer that every LML call should be replaced. Construction, vector
add/subtract/scale and negation have no such intermediate product sum.
Transcendental kernels, compensated operations and image filters need their
own contracts; these tests do not certify every library function as bit
identical to the host libm. No LML changes or fast-math flags.

After the table changes, non-PGO checks on the same 49 small inputs × two
seeds (32 spp for ordinary surfaces) gave mean per-image MAE versus v4 of
2.57057e-7 → 2.52579e-7 (float) and 9.34725e-7 → 9.34733e-7 (double).
The four-seed FP32 MLT/MLTReg MAEs remain 2.98e-7 and 3.13e-7. Neither
these checks nor the measured fixtures are official benchmark results.
