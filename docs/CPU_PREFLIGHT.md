# Seven CPU renderers: correctness checks before timing

**Scope:** Linux x86-64, CPU `v4` at `25a92cf`, port changes through `febff7e`. This is a correctness report, **not a benchmark or a PGO result**. No previous performance samples count toward this run. See the [build policy](V4_REFERENCE.md), [precision boundaries](PRECISION.md), [feature matrix](OPTIMIZATIONS.md), and [tests and commands](V4_PARITY_TESTS.md#seven-way-checks-against-25a92cf).

The comparisons answer three different questions:

1. Does a targeted fix reproduce the specified CPU operation on the **same input**?
2. Do two ports follow similar **pixel paths**? In particular, can a discrepancy be isolated to the Zero-CRT implementation?
3. How close is a port's **mean linear RGB** to the reference? The 4% CI check is not a pixel equivalence test or proof of convergence.

## Build and dependency controls

- Pinned CPU reference: Clang 23.1.7 Release, `-ffp-contract=off`, no fast math or source edits. FP32 and FP64 have distinct reference executables. Use no offline PGO in any comparison here. For `v4o` use **both** `PBRT_PGO_MODE=OFF` and `PBRT_CONSERVATIVE_FP=OFF`. For `cpp`, C and LL use `PGO=0`; Zig uses ReleaseFast. C# is .NET 11 Release with normal runtime tiering, not native static PGO.
- `278fe72`: toolchain `lml` `d238650`, `lml-std` `4db5be1`, `lml-ext` `941fc92`. See the [main lock](../ll/lml.lock) and the six tool locks. Refreshing locks alone exposed two uses of a removed image decoder; the [callers](../ll/lib/io/image.ll) now use its renamed flags API. Before the rendering changes, the dependency-only comparison matched decoded RGB on six controls in each precision.
- All numerical comparisons decode linear RGB, not a compressed file or timestamp. FP64 describes the internal mode, not the PFM output (FP32), nor the storage chosen by a scene for EXR. Exact equality here is about **output bytes**, not all intermediates.

## Isolated changes

### Triangle area lights

For the same 7,220 recorded FP32 inputs the fields compared were the three barycentric coordinates and the PDF. Against the `v4o`-style calculation, switching to the old `cpp` asin changed 714 tuples (558 PDFs); switching just sine/cosine changed none. The [local half-chord reduction](../cpp/src/pbrt/util/sampling.cpp) removed those 714 differences without changing generic trigonometric functions. Two [unit inputs](../cpp/src/pbrt/util/sampling_test.cpp) were also checked directly against the pinned reference.

**Different comparison:** replaying the entire set against `v4` still gave **7,184 / 7,220** unequal tuples after the change. `cpp` vs `v4o` on `fog_area` went from MAE 0.00330163 to 5.16e-9 in the isolated 32-spp experiment, but `cpp` vs `v4` was still 0.0230119. The isolated experiment predates the table, medium, lookup and wavelength changes below. Do not equate clearing the port-specific error with matching the CPU reference.

### Media and spectral calculations

- **Second scatter.** `2911fb0` separates world-space displacement from addition to the origin in C, C#, LL and Zig. A zero origin cannot expose this difference. In the staged `fog_point_two` comparison C vs `v4o` went from 0.00579949 to about 3e-8. This does not resolve all earlier camera, shadow-seed or grid differences. The change does not replace shape-specific ray evaluation.
- **Fitting vs rendering.** Across four 64³ RGB tables 166,946 stored coefficients differed from the pinned CPU build before `462403e`. The [checked-in tables](../data/rgbspectrum/README.md) were regenerated. The fitters now use uncontracted integration and fitting steps. On 16³ sRGB, `v4`, `v4o` and C# produce identical coefficients within their group; C, LL, `cpp` and Zig do likewise within the Zero-CRT group. The groups differ on **1,025** coefficients. Substituting just C's cube root in a private CPU generator reproduced the C/LL table. Do not substitute either 16³ result for the shared 64³ data.
- **RGB lookup and evaluation.** Three glass paths diverged when the roulette input reached `1` vs `0.99999994`. The glass directions and PDFs were the same. A non-default conservative `v4o` build was not a matched control. Trace the first floor reflectance, not just the final glass hit. `4f2488e` keeps float table coordinates and Z-node differences, `Float` interpolation, two explicit polynomial FMAs and a separately rounded square in the sigmoid. Tests cover the coefficient and real wavelength inputs in both modes.
- **Shadow endpoint test.** The single-sample red channel at (9,6) was 0.22217296 in `v4`, 0.22217292 in LL and zero in an LL control without the endpoint offset. The [LL test](../ll/tests/test_phase5.ll) checks that case separately from the 32-spp port control. No image tolerance was widened.

## Rounding audit

### Visible inverse and power selection

The [reference](../v4/src/pbrt/util/sampling.h) uses `538 - 138.888889f * atanh(0.85691062f - 1.82750197f * u)`, with **separate** products and float literals in either precision. In a controlled CPU replay, compare that function to the same constants with both operations fused. Enumerate `i / 2^24` for `0 ≤ i ≤ 2^24`, compute the PDF at each returned wavelength, and compare the zero/nonzero branch separately. These are counts for two formulas, **not** counts of errors per renderer.

| Mode | Inputs | Changed wavelength | Changed PDF | Changed support |
|---|---:|---:|---:|---:|
| FP32 | 16,777,217 | 2,469,230 | 2,260,896 | 1 |
| FP64 | 16,777,217 | 1,334,994 | 1,240,864 | 0 |

`SampleVisible(0.5)` reaches `u=1` in its third lane. The wrap is `> 1`, not `>= 1`. With the former FP32 FMA inverse, this returned 830.000061035 nm and a zero PDF. All six ports failed the new FP32 check before `febff7e`. The reference values below are intentionally **different** across precisions; no extra clamp or tail cutoff was added.

| CPU mode | `u=0`: wavelength, PDF | `u=1`: wavelength, PDF | First PMF for white RGB point lights of scale 1:3 | Light selected at 0.25 (zero-based) |
|---|---|---|---:|---:|
| FP32 | 360, 0.0010468224 | 830, 0.00022832124 | 0.2500000298023224 | 0 |
| FP64 | 359.999993634, 0 | 830.000039247, 0 | 0.25 | 1 |

The PMF check uses white **RGB** emitters, not a flat constant spectrum. In FP32 the constant-spectrum control instead has first PMF exactly 0.25. [LL](../ll/tests/test_core.ll) tests the measured edge and its predecessor; [its double-mode generator](../ll/tools/gen_fp64.py) retains the original literal widths for the inverse and PDF. The value at the edge, remapped sample, and PMF must agree.

### Remaining precision-sensitive paths

The source index covers tracked rendering source under `src/pbrt` (the three C++ trees), `c/src`, `zig/src`, `ll/lib`, `cs/src/Pbrt`. It scans arithmetic types and casts, FMA and intrinsics, limits/clamps and fast-math markers. Test/data paths and comment-only lines are filtered. **Counts are source lines matched, not instruction counts, performance measurements or confirmed bugs.** The scan is not a proof about all branches, generated code, build flags or dependencies.

| Tree | Files | Fused | Narrow type/cast | Wide type/cast | Limit/guard | FP mode |
|---|---:|---:|---:|---:|---:|---:|
| v4 | 173 | 73 | 440 | 296 | 483 | 10 |
| v4o | 175 | 296 | 927 | 323 | 646 | 22 |
| cpp | 162 | 296 | 895 | 318 | 643 | 22 |
| C# | 106 | 543 | 2,686 | 655 | 681 | 4 |
| C | 64 | 496 | 1,322 | 1,048 | 596 | 14 |
| LL | 46 | 855 | 24,810 | 767 | 365 | 14 |
| Zig | 46 | 500 | 1,276 | 735 | 1,078 | 12 |

One open difference is the disk azimuth and cosine hemisphere height. Compare [CPU](../v4/src/pbrt/util/sampling.h) to [v4o](../v4o/src/pbrt/util/sampling.h), [cpp](../cpp/src/pbrt/util/sampling.h), [C#](../cs/src/Pbrt/Util/Sampling.cs), [C](../c/src/core/sampling.h), [Zig](../zig/src/core/sampling.zig), and [LL's external calls](../ll/lib/math/sampling.ll). In a CPU formula-only control over `(i/512, j/512)` including both edges, fusing the second azimuth branch and both height subtractions changed 11,114 disk coordinates and 70,634 heights in FP32; **462 / 263,169** inputs changed the zero-height branch. FP64 counts were 10,506, 71,080 and **478**. This grid includes the rim and is not a random hit-rate estimate. These operations were not changed in this series. They warrant separate sampling and downstream checks, including the external implementation, before claiming reference equivalence. Do not globally remove FMA: compensated products, explicit polynomial evaluation and intersection error handling have different contracts.

## Reference unit tests

The pinned `v4` passed **478/478** FP32 tests. Its FP64 suite passed **460/475**: the same 15 names failed in native and clean generic Clang 23 builds. The two previously recorded cases are included, not in addition to these 15. No skip list was introduced.

| Group | Failing CPU FP64 tests |
|---|---|
| Sampling and geometry | `BVHLightSampling.PointVaryPower`, `Sampling.Bilinear`, `PiecewiseConstant1D.Range`, `Vector.AngleBetween`, `SphericalTriangleArea.RandomSampling` |
| Interval arithmetic | `FloatInterval.Add`, `.Sub`, `.Mul`, `.Div`, `.FMA` |
| Files, images and text | `File.Success`, `Image.CopyRectOut`, `Image.ExrMetadata`, `Image.QoiRgbaIO`, `StringPrintf.Precision` |

The interval tests store a comparison value in `float` even for a double interval. This is a possible test-side explanation, **not** a finding of 15 renderer bugs or permission to suppress them. The submodule and pass criteria are unchanged.

| Port | FP32 | FP64 | Additional scope |
|---|---:|---:|---|
| v4o | 533 passed | 491 passed | `pbrt_unit_test` |
| cpp | 539 passed | 496 passed | 13 Zstd checks per mode, Zero-CRT |
| C# | 628 passed | 560 passed | 14 FP64 skips not counted |
| C | 211 passed | 214 passed | 15 Zero-CRT test executables per mode, real assets enabled |
| LL | 208 passed | 223 passed | Lint, package checks: seven tools × five targets |
| Zig | Passed | Passed | ReleaseFast test target and Zero-CRT; no inferred test count |

For C, set `PBRT_SCENES_DIR` to the absolute path of `pbrt-v4-scenes` (`30cf4a0`). Without it the [harness](../c/src/sys/test_harness.h) can print `[SKIP]` inside a test and still report `[PASS]`. The initial run printed 21 such messages per precision, not necessarily 21 separate tests. The counts above are from a rerun with the assets and **no skips**. Each mode used the 14 other executables once and [test_scene](../c/tests/test_scene.c) split into `synth` and the ten real-scene labels (one invocation per label). Counts were checked against individual pass lines and the unsplit suite totals.

## Path comparisons

[Generator and comparisons](../tools/check_path_parity.py) with 1 thread, a fresh process per image and linear FP32 RGB from PFM. Of 48 synthetic cases, **46 compare the renderer to the reference**, and **2 compare the same binary to itself** (`mix_repeat`, `bdpt_repeat`). The two settings below are the `--spp` argument and seed count: the general controls use 32 spp with seed 0, then 128 spp with seeds 0–3. SPPM pass/photon counts and MLT budgets come from the fixtures. Use the mean image across seeds for MAE and relative mean. For bit identity, compare each seed separately before averaging.

The independent replay covered **3,332 images**: seven implementations × two precisions × `(46 + 4 + 46 × 4 + 4)`; the two repeats use seed 0 twice per setting. All had finite channels; the six ports passed both same-binary comparisons in both modes at both settings. The replay repeats BDPT at the selected sample count; the stock CLI repeat uses the fixture count. Do not require the reference's address-dependent `mix` to be stable across processes. The separate [CLI contrast and validation suite](../tools/check_parity_cli.py) passed **104 × 6 × 2 = 1,248** checks. The four shipped 64³ tables matched CPU data, and their entire coefficient arrays were found in **56/56** renderer/mode/table combinations (including the managed assembly).

### Against the pinned CPU reference

Counts per 46, given as **MAE ≤ 1e-5 / exact RGB**. Last two columns give the largest absolute relative mean RGB difference for the four-seed condition; all **552/552** four-seed comparisons were within ±4%. This does not imply that individual pixels, individual seeds, or paths match.

| Port | FP32 32×1 | FP32 128×4 | FP64 32×1 | FP64 128×4 | FP32 max | FP64 max |
|---|---:|---:|---:|---:|---:|---:|
| v4o | 21 / 0 | 17 / 0 | 20 / 20 | 18 / 17 | 1.5962% | 0.6779% |
| cpp | 21 / 0 | 17 / 0 | 20 / 20 | 18 / 17 | 1.5962% | 0.9430% |
| C# | 21 / 0 | 17 / 0 | 20 / 20 | 18 / 17 | 1.5962% | 1.1932% |
| C | 21 / 0 | 17 / 0 | 17 / 1 | 16 / 0 | 1.5962% | 2.5283% |
| LL | 21 / 0 | 17 / 0 | 18 / 0 | 15 / 0 | 1.5962% | 2.4843% |
| Zig | 21 / 0 | 17 / 0 | 17 / 1 | 16 / 0 | 1.5962% | 2.5283% |

At 32×1, `fog_absorption` exceeded ±4% in FP32 for all six ports (about +4.13%). In FP64 `homogeneous` did so for `v4o` and C#, and `fog_neutral` for LL. A mean over only one seed is not the CI energy comparison. A lower count under a fixed MAE threshold at higher spp is possible when a rare path divergence appears in a larger sample set.

### Between ports, same inputs

The same MAE / exact notation applies. These controls help isolate implementation differences; none serves as an alternative rendering reference.

| Pair | FP32 32×1 | FP32 128×4 | FP64 32×1 | FP64 128×4 |
|---|---:|---:|---:|---:|
| C vs Zig | 46 / 46 | 46 / 46 | 46 / 46 | 46 / 46 |
| C vs LL | 46 / 0 | 45 / 0 | 18 / 0 | 15 / 0 |
| C vs C# | 46 / 0 | 46 / 0 | 19 / 2 | 17 / 0 |
| v4o vs cpp | 46 / 0 | 46 / 0 | 27 / 26 | 26 / 25 |
| C vs v4o | 45 / 0 | 45 / 0 | 18 / 1 | 17 / 0 |
| C vs cpp | 45 / 0 | 45 / 0 | 18 / 1 | 17 / 0 |

C and Zig matched on **every synthetic seed**. In FP32 `cpp` vs `v4o` had maximum MAE 4.74e-8 (32×1) and 5.86e-6 (128×4); FP64 did not show the same agreement. LL vs C had one FP32 four-seed miss, `homogeneous` (1.88e-5). The extra FP32 C++ comparison is **between the two C++ ports**, not against C. The [workflow](../.github/workflows/ci.yml) checks both precisions for Zig vs C byte equality, all six ports vs reference mean RGB and CLI, and the shipped tables. FP32 also checks LL, Zig and C# vs C and `cpp` vs `v4o` under the existing MAE limit, plus the seven standalone fitters. The local evidence here is not a hosted CI status.

### Historical residuals reclassified

All seven coating and five medium cases in the original list exceed MAE `1e-5` **against this reference**, for all six ports and all four settings. This includes `fog_area`, previously matched against a contracted GCC build. These are **not 12 proven estimator biases**. A miss in `fog_point` without triangles or receivers shows why the remaining medium difference cannot be attributed solely to triangle lights. The last rows are controls. Each cell is the min–max of the six MAEs (one number when equal to the precision shown).

| Case | FP32 32×1 | FP32 128×4 | FP64 32×1 | FP64 128×4 |
|---|---:|---:|---:|---:|
| `cc` | 0.01154 | 0.003739 | 0.009682–0.01048 | 0.003429–0.003757 |
| `cd` | 0.006985 | 0.002651 | 0.006473–0.007267 | 0.0027–0.003082 |
| `ccmd` | 0.001251 | 0.0004371 | 0.001133–0.001448 | 0.0003973–0.0004535 |
| `cdmd` | 0.0006262–0.0006263 | 0.0002065 | 0.000621–0.0007112 | 0.0002214–0.0002496 |
| `cc_front` | 0.01026 | 0.003698 | 0.009187–0.01016 | 0.003117–0.003414 |
| `cc_direct` | 0.003482 | 0.001345 | 0.002838–0.00405 | 0.0008856–0.0009862 |
| `cc_flat` | 0.007656 | 0.002742 | 0.008311–0.01208 | 0.002345–0.003935 |
| `fog_surface` | 0.01234 | 0.004736 | 0.007027–0.01538 | 0.002678–0.005339 |
| `fog_area` | 0.02326 | 0.005665 | 0.02338–0.02469 | 0.005754–0.006068 |
| `grid_point` | 0.004853 | 0.001342 | 0.001253–0.006874 | 0.0004963–0.001639 |
| `homogeneous` | 0.04463 | 0.01192–0.01193 | 0.04381–0.04591 | 0.01183–0.01234 |
| `grid` | 0.03393–0.03396 | 0.009207–0.009252 | 0.03322–0.03486 | 0.009022–0.009576 |
| `fog_point` | 0.006693 | 0.001801 | 0.002102–0.009511 | 0.0006959–0.002495 |
| `fog_point_two` | 0.009274 | 0.002654 | 0.004825–0.01256 | 0.001718–0.003738 |
| `fog_point_six` | 0.01325 | 0.003703 | 0.009072–0.01837 | 0.003311–0.00536 |
| `bdpt` | 1.746e-07–5.175e-07 | 7.751e-08–4.854e-07 | 0–1.404e-06 | 0–6.992e-07 |

## External asset controls

`pbrt-v4-scenes` at `30cf4a0`, Halton, 128 spp, **one seed (0)**, six physical P-cores. Independently decoded 42 finite FP32 RGB payloads. All 14 night repeats (7 implementations × 2 internal precisions) matched byte for byte. Each table cell is **MAE / signed change in mean RGB** relative to the `v4` build of that precision. These are reduced-resolution checks, not full-frame averages or multi-seed estimates.

| Port | BDPT `pavilion-night` 160×85 FP32 | BDPT FP64 | NanoVDB `bunny-cloud` 24×16 FP32 | NanoVDB FP64 |
|---|---:|---:|---:|---:|
| v4o | 0.0041196 / +0.4483% | 0.0040971 / -1.5409% | 0.012748 / +0.0667% | 0.011613 / -0.0532% |
| cpp | 0.0041173 / +0.4428% | 0.0041387 / -1.5721% | 0.012748 / +0.0667% | 0.011642 / -0.0431% |
| C# | 0.0040901 / +0.7921% | 0.0045135 / -0.4790% | 0.012956 / +0.1038% | 0.012213 / +0.0294% |
| C | 0.0040261 / +0.7363% | 0.0046598 / -1.3929% | 0.017432 / -0.2103% | 0.016451 / -0.0031% |
| LL | 0.0038533 / -0.2485% | 0.0045668 / -0.9871% | 0.0128 / +0.1063% | 0.012726 / -0.1924% |
| Zig | 0.0040125 / +0.7496% | 0.004649 / -0.6209% | 0.017432 / -0.2103% | 0.016451 / -0.0031% |

The night scene and NanoVDB still exceed the pixel MAE threshold for all six ports in both modes. Stable repeats do not establish agreement with the reference. Equally, agreement of synthetic C/Zig payloads is not a general guarantee for production assets.
