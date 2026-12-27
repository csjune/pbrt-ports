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
  `pbrt_sincos`. This is **not** `pbrt_fast_sincosf`, a sampling-specific
  approximation. `math/trig_pair` covers 8,193 angles, signed zeros, quadrant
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
  18 spectral sum sites. Keep explicit FMA, e.g. the `FastExp` polynomial.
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
