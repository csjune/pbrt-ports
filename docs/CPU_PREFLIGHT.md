# Seven CPU renderers: correctness checks before timing

**Historical baseline.** For the test-only reference update, new regressions and remaining pixel differences see the [CPU correctness follow-up](CPU_PARITY.md). The numbers below refer to the original builds.

**Scope:** Linux x86-64, CPU `v4` at `25a92cf`, port changes through `f9f599f`. This is a correctness report, **not a benchmark or a PGO result**. No previous performance samples count toward this run. See the [build policy](V4_REFERENCE.md), [precision boundaries](PRECISION.md), [feature matrix](OPTIMIZATIONS.md), and [tests and commands](V4_PARITY_TESTS.md#seven-way-checks-against-25a92cf).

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

### Zig ZSobol dimension width

The [reference sampler](../v4/src/pbrt/samplers.h) multiplies `0x55555555u` and the dimension as unsigned **32-bit** integers, then widens the result for the XOR with the higher Morton digits. [Zig](../zig/src/core/sampling.zig) used a 64-bit product. The first overflow is at dimension 4, where the product should be `0x55555554`, not `0x155555554`. At pixel (137, 517) on a 1920×1080 film, 1 spp, sample 0, dimension 4, the previous index was 3,911,080 instead of 1,589,851 in both precisions. `92c7e95` reproduced the failure before `f9f599f` changed the product width. The test checks the 15 CPU indices for dimensions 3, 4, 5, 63, 64 and `(spp, sample)` pairs `(1, 0)`, `(8, 5)`, `(16, 5)` with and without prefix reuse.

The ordinary synthetic checks missed this difference. For a separate control, set the `Sampler` in `glasspath`, `fog_area`, `cc_direct` and `bdpt` from [controls()](../tools/check_path_parity.py) to `zsobol` instead of `sobol`, using 1, 8, 16 spp, 24×16, seed 0 and one thread, in both precisions. All 192 outputs (four binaries × two samplers × 24 cases) were finite. With ZSobol the Zig MAE against `v4` decreased in **24/24** cases and the decoded outputs matched C in **24/24**, up from 0. With ordinary Sobol all 24 Zig outputs were unchanged. The 16-spp ZSobol results below are **Zig vs v4**, not Zig vs C.

| Scene | FP32 MAE, before → after | FP64 MAE, before → after |
|---|---:|---:|
| `glasspath` | 0.083701 → 0.008439 | 0.084766 → 0.0086297 |
| `fog_area` | 0.042639 → 0.032452 | 0.042241 → 0.031857 |
| `cc_direct` | 0.028764 → 0.0043336 | 0.030044 → 0.0037253 |
| `bdpt` | 0.069214 → 3.6051e-07 | 0.081455 → 2.1019e-10 |

In the [16×16 Wavefront fog test](../zig/src/integrators/wavefront.zig), the correct FP32 stream gives 255 positive pixels at 4 spp, not 256. `v4` also has 255 but its black pixel is at (6, 11) rather than (8, 5) in C and Zig. FP64 has 256. At 8 spp all three have 256 positive pixels in either precision. The test checks exact counts at both budgets, completed sample counts and finite channels. The four C/Zig PFM pairs matched byte for byte.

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

The source index covers tracked rendering source under `src/pbrt` (the three C++ trees), `c/src`, `zig/src`, `ll/lib`, `cs/src/Pbrt`. It scans arithmetic types and casts, FMA and intrinsics, limits/clamps and fast-math markers. Dedicated test/data paths and comment-only lines are filtered. Inline tests in production files (notably Zig) can still match. **Counts are source lines matched, not instruction counts, performance measurements or confirmed bugs.** The scan is not a proof about all branches, generated code, build flags or dependencies.

| Tree | Files | Fused | Narrow type/cast | Wide type/cast | Limit/guard | FP mode |
|---|---:|---:|---:|---:|---:|---:|
| v4 | 173 | 73 | 440 | 296 | 483 | 10 |
| v4o | 175 | 296 | 927 | 323 | 646 | 22 |
| cpp | 162 | 296 | 895 | 318 | 643 | 22 |
| C# | 106 | 543 | 2,686 | 655 | 681 | 4 |
| C | 64 | 496 | 1,322 | 1,048 | 596 | 14 |
| LL | 46 | 855 | 24,810 | 767 | 365 | 14 |
| Zig | 46 | 500 | 1,277 | 735 | 1,078 | 12 |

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

## Full-resolution scene checks, not timing

The [19-scene suite](../tools/bench.py) used the same `30cf4a0` assets, FP32, six threads pinned to physical P-cores, seed 0, `--compact-meshes` on the six ports, and **one sample per pixel**. This exercises original scene loading, explicit crops, RGB output and reproducibility without running the timing protocol. It does **not** establish convergence, full-spp determinism or PGO equivalence. No timings are reported. For `head` and `sanmiguel`, use the scene crop rather than the entire film.

147 EXRs verified; 19/19 scenes complete across seven binaries. The final checksum audit covered 3,521 payloads (3,332 synthetic RGB + 42 reduced external RGB + 147 EXRs); this excludes the separate ZSobol experiment. The 14 fresh-process repeats of `pavilion-day` and `pavilion-night` matched decoded RGB in all seven implementations. Checks included scene and binary identities, image hashes, dimensions, timing-header readability and finite RGB. Only unchanged CPU reference inputs were reused from the previous stage. The six ports were rerendered. Thermal and swap rejections are excluded; there was no relaxation of the safety limits.

Each cell is **mean absolute error in linear RGB / signed percentage change of mean RGB**, against `v4` for that scene. At 1 spp a single rare path can dominate a comparison. The ±4% check for *synthetic four-seed* means is not applied to this table.

| Scene | Output | v4o | cpp | C# | C | LL | Zig |
|---|---|---:|---:|---:|---:|---:|---:|
| `pavilion-day` | 1600×850 | 0.02866 / -0.069% | 0.02866 / -0.070% | 0.02867 / -0.059% | 0.02871 / -0.043% | 0.02871 / -0.151% | 0.02871 / -0.073% |
| `pavilion-night` | 1600×850 | 0.01402 / -1.681% | 0.01404 / -1.647% | 0.01395 / -2.046% | 0.01374 / -1.557% | 0.01373 / -2.386% | 0.0137 / -1.712% |
| `bistro` | 1920×1080 | 0.09038 / -0.046% | 0.09038 / -0.046% | 0.09074 / +0.009% | 0.09095 / -0.001% | 0.09093 / -0.053% | 0.09095 / -0.001% |
| `bmw-m6` | 1400×1000 | 0.06084 / +0.205% | 0.06084 / +0.205% | 0.06037 / -0.225% | 0.06042 / -0.231% | 0.06028 / -0.402% | 0.06042 / -0.231% |
| `bunny-cloud` | 1920×1080 | 0.09877 / -0.042% | 0.09877 / -0.042% | 0.09937 / -0.015% | 0.1445 / -0.032% | 0.09939 / -0.012% | 0.1445 / -0.032% |
| `bunny-fur` | 1200×900 | 0.1126 / +0.101% | 0.1129 / +0.278% | 0.1134 / +0.450% | 0.1167 / +0.161% | 0.1139 / +0.718% | 0.1167 / +0.161% |
| `disney-cloud` | 1280×720 | 0.03502 / -0.288% | 0.03502 / -0.288% | 0.03606 / -0.253% | 0.1064 / +0.109% | 0.03607 / -0.703% | 0.1064 / +0.109% |
| `explosion` | 1300×1800 | 0.02441 / +0.038% | 0.02669 / +0.054% | 0.0248 / +0.085% | 0.5589 / -1.613% | 0.02686 / +0.067% | 0.5589 / -1.613% |
| `ganesha` | 1440×1440 | 0.00866 / +0.005% | 0.00866 / +0.005% | 0.008661 / +0.005% | 0.008675 / +0.006% | 0.008664 / +0.005% | 0.008675 / +0.006% |
| `hair` | 1024×1024 | 0.2633 / -1.064% | 0.2642 / -0.916% | 0.2665 / -0.383% | 0.2653 / -0.714% | 0.2644 / -0.824% | 0.2641 / -1.147% |
| `head` | 960×594 | 6.992e-05 / +0.003% | 6.998e-05 / +0.003% | 6.996e-05 / +0.003% | 4.379e-05 / +0.001% | 0.005092 / -0.028% | 4.248e-05 / +0.001% |
| `kroken` | 1500×1500 | 0.123 / +0.043% | 0.1233 / +0.045% | 0.1238 / +0.029% | 0.1392 / +0.221% | 0.1576 / +0.327% | 0.1422 / +0.216% |
| `landscape` | 3840×2160 | 0.006 / -0.019% | 0.006 / -0.019% | 0.006056 / -0.018% | 0.007403 / -0.058% | 0.006683 / -0.024% | 0.007406 / -0.057% |
| `sanmiguel` | 1580×986 | 0.003187 / -0.028% | 0.003331 / -0.025% | 0.003216 / -0.023% | 0.003468 / +0.005% | 0.007533 / +0.027% | 0.003319 / -0.006% |
| `sportscar` | 1920×1080 | 0.0002987 / +0.001% | 0.0002973 / +0.000% | 0.0003002 / +0.001% | 0.0002813 / -0.001% | 0.0004262 / +0.029% | 0.0002813 / -0.001% |
| `sssdragon` | 1366×1024 | 0.3411 / +0.098% | 0.3411 / +0.099% | 0.3423 / +0.091% | 0.3413 / +0.100% | 0.3432 / +0.110% | 0.3481 / -0.109% |
| `transparent-machines` | 1920×840 | 0.03066 / -0.009% | 0.03067 / -0.008% | 0.03127 / -0.005% | 0.03104 / -0.018% | 0.03137 / -0.002% | 0.03104 / -0.018% |
| `villa` | 1800×870 | 0.1183 / -0.080% | 0.1183 / -0.080% | 0.1208 / +0.265% | 0.1208 / +0.127% | 0.1326 / +0.737% | 0.121 / +0.157% |
| `zero-day` | 1920×840 | 0.1095 / +0.956% | 0.1267 / +1.080% | 0.1101 / +1.082% | 0.1113 / +0.915% | 0.1184 / +1.423% | 0.1197 / +0.451% |

Of 114 port-to-reference comparisons the largest absolute mean change was -2.386% (`pavilion-night`, LL). The largest MAE was 0.55892 (`explosion`, C and Zig). C and Zig had identical decoded image bytes on 7/19 comparable full-resolution scenes. Do not generalize their exact synthetic matches to all scenes.

### Effect of the Zig index correction on real scenes

The 19 main Zig frames and both pavilion repeats were run again with `f9f599f`. The other six binaries and their results were unchanged. Three main Zig frames changed, all with lower MAE against `v4`. The absolute change in mean RGB grew for `explosion`, despite the lower MAE. This is the **same one-sample, one-seed** comparison as above. The ordinary 48 synthetic fixtures and the reduced Halton controls had byte-identical RGB before and after the correction.

| Changed frame | Previous MAE | Final MAE | Previous mean change | Final mean change |
|---|---:|---:|---:|---:|
| `bistro` | 0.36948 | 0.0909472 | -0.2694% | -0.0005% |
| `explosion` | 0.645677 | 0.558915 | -0.0976% | -1.6131% |
| `kroken` | 0.460336 | 0.142223 | +0.2858% | +0.2157% |

### Is the error concentrated in a few pixels?

Rank each pixel by the arithmetic mean of its three absolute RGB differences against `v4`, without clamping. The share column sums the largest 1% of those errors (round the number of pixels up); the last column is the smallest number of pixels accounting for half of all absolute error. These figures describe **where error accumulates**, not the cause or the sign of a bias.

| Scene | Port | MAE | Share from top 1% | Pixels for 50% of error |
|---|---|---:|---:|---:|
| `explosion` | v4o | 0.024414 | 37.84% | 62,998 (2.692%) |
| `explosion` | C | 0.55892 | 90.91% | 2,985 (0.128%) |
| `explosion` | Zig | 0.55892 | 90.91% | 2,985 (0.128%) |
| `bistro` | C | 0.090947 | 28.99% | 69,180 (3.336%) |
| `bistro` | Zig | 0.090947 | 28.99% | 69,180 (3.336%) |
| `kroken` | C | 0.13919 | 25.77% | 79,050 (3.513%) |
| `kroken` | Zig | 0.14222 | 25.50% | 80,472 (3.577%) |
| `head` | C | 4.3786e-05 | 83.34% | 242 (0.042%) |
| `head` | LL | 0.0050922 | 47.58% | 6,824 (1.197%) |
| `pavilion-night` | LL | 0.01373 | 88.95% | 689 (0.051%) |

The corrected Zig and C outputs for `explosion` match each other byte for byte, **not** the reference. Check the shared NanoVDB volume path separately. The LL `head` residual also deserves a separate check. Single-sample differences cannot distinguish a shifted random stream from systematic error.

As a check of the actual [runner's metric reader](../tools/bench.py), the pinned `imgtool` decoded all seven night images. The six reported MAEs agreed with the independent double-precision calculation to within `1e-5`. This read existing EXRs only.

| `pavilion-night` | MAE | FLIP |
|---|---:|---:|
| v4o | 0.0140248 | 0.0361861 |
| cpp | 0.0140357 | 0.0362105 |
| C# | 0.0139532 | 0.0359420 |
| C | 0.0137425 | 0.0358526 |
| LL | 0.0137299 | 0.0360149 |
| Zig | 0.0137021 | 0.0360125 |

## Timing readiness

The [guarded runner](../tools/README.md#guarded-seven-way-benchmark) requires all seven inputs. A dry run with `execute=false` resolved 19 scenes and 7 binaries at six threads with the expected flags. Its 133 warmups and 665–931 measured renders for one mesh condition are planned counts only. Python 3.12 and 3.15 each passed the 30 runner/cooling tests and the 15 parity-tool tests, with all seven spectral fitters required. These do not time the renderers. There is no timing result and no automatic launch. Do not resume a five-way checkpoint.

Before any official run, decide how to handle the open reference discrepancies above. Build separately authorized release binaries, recheck the resulting images, freeze binaries and the exact reference revision, and use a **new** output directory. Do not treat these non-PGO correctness builds, a single-sample frame, or earlier five-way measurements as timed inputs or results of a new official run.
