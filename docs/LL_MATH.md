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

Count direct `call` sites to the intrinsics in `ll/{lib,src}` and the
corresponding generated FP64 project, excluding dependencies and tests.

| Intrinsic | FP32 | FP64 |
|---|---:|---:|
| `llvm.fma` | 76 | 55 |
| `llvm.fmuladd` | 534 | 532 |

Remaining optional sites span 16 files, notably `bvh.ll` and `bssrdf.ll`
(98 each), `bxdf.ll` (58), and `media.ll` (58/56). These are not necessarily
executed, fused or incorrect. Next compare alpha intersections, slab tests,
measured-material sampling and volume tracking against their corresponding
v4 expressions before changing individual sites. Do not bulk substitute FMA
or turn on fast math. The audit is **not** a proof of all-path bit parity.

The dependency pins in `ll/lml.lock` are unchanged. In particular the
[standalone packed math work](https://github.com/lml-pkg/lml-std/issues/16)
is not part of these renderer comparisons. A separate pin update must pass
its own validation; standalone throughput is not a PBRT speed measurement.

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
