# CPU Port Regression Tests and Per-Path Verification

[Test index & reproduction](V4_PARITY_TESTS.md) · [Previous path check](V4_PARITY_PATHS.md) · [Initial audit](V4_PARITY_AUDIT.md)

> Follow-up: Subsequent fixes resolved `fog_area` via [triangle area lights](V4_PARITY_TRIANGLES.md); `fog_surface`, `homogeneous`, `grid_point`, `grid`, and `nanovdb` via [surface, homogeneous, grid, and NanoVDB media](V4_PARITY_MEDIA.md); and the remaining 7 coating cases plus `rgb2spec_opt` FMA parity via [coating, spectral tables, and night BDPT fixes](V4_PARITY_COATING.md) (48/48 self-generated paths, 7/7 coating 4-seed cases). The numbers and failure list below reflect that earlier revision.

- Comparison: upstream `v4` `5345b61`, previous ports `b89e339` (renderer `790ad44`), fixed revision `5033262`. CPU FP32, non-PGO. Not an official benchmark or full-resolution 19-scene check.
- Referenced against upstream CPU executable operation contraction and RNG consumption order. This does not lock down C++ argument evaluation order or last-bit math-library results on other CPUs or compilers.
- Linear RGB MAE is the mean absolute channel difference; mean RGB delta is `100 × (port mean / ref mean − 1)`. The `1e-5` MAE threshold used to flag unresolved paths is not a significance threshold for energy bias.

## 1. Items Failed First, Then Fixed

The initial 157 inputs and 87 delta pairs can be generated without personal data. Renderer changes were applied after the initial test commits `23d5274`, `2f68ef6`, and external package commit `3907804`. Additional paths discovered later also separated reproduction inputs from fix commits.

| Point compared | Input catching the failure | Test → fix |
|---|---|---|
| Diffuse reflection & glass | Zero PDF at disk edge and live floor RNG; separating direct incidence from floor bounce | `2f68ef6` → `45d5be9`, `c3adcc6` |
| v4o SPPM | Depths with zero and one indirect photon bounce | `2f68ef6` → `fd08546` |
| LL patch | Forward/inverse density of rectangles, area distribution of curved patches, resampling of hit emitters | `2f68ef6`, `dff33cc`, `d2bcf65` → `0c1ddb0` |
| RGB coefficient lookup | Coordinate division, tied axes, and interpolation order within the same table cell | `ffa147f` → `24b07a5` |
| Visible wavelength & PDF | In-range rounding and 830 nm boundary | `90f8cdc` → `493e3ae` |
| First scatter point & exponential distance | Ray length, small survival probability, `u=1` endpoint | `4b51011`, `8772f1e` → `6c0527d`, `24e14b8` |
| Absorption & scattering color | Dense coefficient table vs. on-the-fly evaluation, 365, 410, 608, 710 nm | `80d4879` → `df678a4` |
| Phase function | Tilted frame, `g=0.001` branch and positive/negative endpoints, two C# call paths | `759bafd` → `b4b0941` |
| Second scatter point | Ray position and next shadow RNG with non-zero origin | `69fadb4` → `5033262` |

In `lml-ext`, disk/hemisphere, exponential distance, and azimuth were fixed in `3907804` → `e286cc9`, `31042ea` → `e89396d`, and `fd35fc4` → `5cf61a8`, respectively. The same version was pinned across the LL renderer and its four tools. Package validation is counted separately.

### Why Paths Diverged Even With Identical Glass Functions

All 1,239 rays directly hitting glass matched even on C# and LL. In contrast, among 10,894 first diffuse bounce directions off the floor and walls, 208 differed in C, 3,343 in C#, and 4,603 in LL. The evaluation order of disk trigonometry and hemisphere height `1 − x² − y²` shifted the next intersection. Across a separate set of 77,455 samples, 10 cases had zero PDF on only one side between the previous C build and upstream. After the fix, all three direction components in C and LL matched upstream across this input set. This bug is not caught by comparing glass functions alone.

### SPPM and Patch Lights

- In v4o, the compiler changed the read order of photon component and direction random numbers; it was updated to read the two direction dimensions first, matching the reference. All 8 grids initially failed, and all four ports now pass. The `3×2` case below uses **16 iterations, 1,024 photons per iteration, radius 1, seed 0**, which differs from the earlier 4-seed luminance check.
- LL now samples directions as upstream does when a rectangle subtends sufficient solid angle, and accounts for corner area distortion on curved patches. Emission-point area distribution and incident-direction PDF are distinct: `(0.5, 0.5)` on the curved patch mapped to roughly `(0.532216, 0.532772)` in upstream.
- Even in an intermediate build that matched direct lighting, 16 cases at the second bounce had points on the emitting patch erroneously illuminating the same patch. Matching upstream, only the **light-sampling reference position** is adjusted based on whether reflection or transmission is possible—without excluding the light itself or imposing a PDF floor. `patch_depth2` MAE dropped from approx. `8.21e-4` in the intermediate build to `2.05e-7` in the fixed build.

### Initial Medium Divergences

1. Differences in distance sampling and ray normalization shift the scatter point; changing a single bit of the first point alters the shadow-ray RNG sequence. Achromatic and chromatic cases were tested separately.
2. For chromatic media, multiplying by the reciprocal first when normalizing `[0.15, 0.10, 0.05]` changed 395 of 471 integer wavelengths. C and LL now divide each component directly, and C# FP32 matches upstream rounding of `1 + x²` in the sigmoid.
3. Henyey–Greenstein direction and PDF were compared across 8 values of `g` × 8,192 samples each for both axis-aligned and tilted inputs. After the fix, all four ports matched upstream on all three direction components and PDF across all 131,072 inputs. Reconstructing the sampled angle later via a dot product can alter the density.
4. When the camera origin is 0, the final addition in `o + t × d` hides the issue. Out of 4,402 live second scatter points, 2,449 differed with unfused operations and 0 differed with single rounding. `fog_point_two` MAE dropped from approx. `0.00579949` in both C and C# to `2.56e-8` and `6.64e-9`, respectively. General ray evaluation helpers were not changed globally.

## 2. Audit and Convergence

Per-image MAE was averaged with equal weight across 157 small scenes. Whether each of the 87 pairs responded to the setting change matched upstream on all 87 pairs; pixel counts and exact RGB agreement are separate.

| Port | Before | After | MAE drop | Down / up / same | Changed-pixel count match | RGB match |
|---|---:|---:|---:|---:|---:|---:|
| v4o | 0.000723054 | 0.000508966 | 29.61% | 131 / 12 / 14 | 83/87 | 2/157 |
| C# | 0.000946612 | 0.000747449 | 21.04% | 131 / 20 / 6 | 81/87 | 2/157 |
| C | 0.000559007 | 0.000536190 | 4.08% | 111 / 44 / 2 | 82/87 | 2/157 |
| LL | 0.000977497 | 0.000629773 | 35.57% | 151 / 4 / 2 | 81/87 | 2/157 |

Compared 8, 128, and 1,024 spp with 24×16 Sobol, seeds 0–3. The table below reports MAE between **each 1,024 spp averaged image**. Across all 24 fixed-build conditions, MAE against the upstream 1,024 spp average decreased as sample count increased. This does not mean every sample count improved over the previous build (for example, v4o coated diffuse increased slightly).

| Port | Glass Path before | Glass Path now | Glass VolPath | Coated silver | Coated diffuse | BSSRDF 1 | BSSRDF 15 |
|---|---:|---:|---:|---:|---:|---:|---:|
| v4o | 0.000000055 | 0.000000034 | 0.000000033 | 0.000358663 | 0.000236567 | 0.000000046 | 0.000000036 |
| C# | 0.000194798 | 0.000000058 | 0.000000058 | 0.000463474 | 0.000278234 | 0.000004622 | 0.000000479 |
| C | 0.000036244 | 0.000000220 | 0.000000221 | 0.000421005 | 0.000252333 | 0.000000227 | 0.000000193 |
| LL | 0.000338985 | 0.000000271 | 0.000000272 | 0.000463768 | 0.000279706 | 0.000000266 | 0.000000236 |

## 3. Paths That Still Differ

The [self-generated path comparison](../tools/check_path_parity.py) passed **34 of 46 cases, with the same 12 failing**, on all four ports. Commit `19f3a0f` added control cases separating grids from light types. `FAIL` entries were not skipped or treated as passing. Values below are MAE at seed 0: 32 spp for surface/fog cases, specified budgets for SPPM, and 128 spp at 24×16 on external downscaled `bunny-cloud` for NanoVDB.

| Path | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| `ag` | 8.99373e-08 | 1.79014e-07 | 2.47855e-07 | 3.83039e-07 |
| `glasspath` | 8.79453e-08 | 1.69022e-07 | 2.47344e-07 | 3.17387e-07 |
| `sppm_3x2` | 8.9407e-08 | 1.18381e-07 | 2.27657e-07 | 4.88427e-07 |
| `patch_depth2` | 5.75447e-08 | 6.7356e-08 | 1.76693e-07 | 2.05169e-07 |
| `fog_point` | 2.44907e-09 | 4.27766e-09 | 1.55444e-08 | 1.64726e-08 |
| `fog_point_two` | 3.82311e-09 | 6.63567e-09 | 2.5635e-08 | 2.63123e-08 |
| `fog_point_six` | 4.93734e-09 | 9.57238e-09 | 3.65948e-08 | 3.64956e-08 |
| `cc` | 0.00234992 | 0.00369597 | 0.00374019 | 0.00376462 |
| `cd` | 0.00124662 | 0.00153907 | 0.00144729 | 0.00179878 |
| `ccmd` | 0.000923583 | 0.000953496 | 0.00100683 | 0.00102803 |
| `cdmd` | 0.000667598 | 0.000650838 | 0.000713355 | 0.000731579 |
| `cc_front` | 0.00163447 | 0.00205305 | 0.00228112 | 0.00209823 |
| `cc_direct` | 0.00126384 | 0.00123973 | 0.00177003 | 0.00155424 |
| `cc_flat` | 0.00151717 | 0.00265232 | 0.00186451 | 0.00248597 |
| `fog_surface` | 0.000337459 | 0.000359228 | 0.000364034 | 0.000367012 |
| `fog_area` | 0.0173339 | 0.0222784 | 0.0229423 | 0.0233236 |
| `grid_point` | 0.00679008 | 0.00190615 | 0.00545379 | 0.00681895 |
| `homogeneous` | 0.0347983 | 0.045424 | 0.0426652 | 0.0444535 |
| `grid` | 0.0416602 | 0.0340941 | 0.049853 | 0.0516197 |
| `nanovdb` | 0.00792386 | 0.0100499 | 0.0167484 | 0.0151718 |

- **7 coating cases:** Direct checks on accept/reject and scattering/MIS densities at internal depths 1 and 10 passed. However, `cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, and `cc_flat` all still differ. In an intermediate v4o build of `cc_direct` with only a point light, all 249 first direct-lighting contribution differences (max absolute difference across the three recorded components `>1e-4`) already differed in the BSDF local direction. At other viewpoints, differences remained even with identical directions, so this alone does not explain all residuals.
- **5 media cases:** With only a point light and homogeneous fog, MAE stays below `4e-8` even at depth 6. Adding a surface to the same fog diverges at depth 2 (`fog_surface`); switching to a triangle area light diverges at depth 1 (`fog_area`). Grid media diverge from the first scatter even with only a point light (`grid_point`). The original room scenes `homogeneous` and `grid` also fail. This narrows the scope for follow-up investigation rather than confirming every root cause. External NanoVDB is a separate failure.
- **Generated tables:** In the [RGB coefficient comparator](../tools/check_rgb_tables.py), sRGB and all 64 grid coordinates matched the reference, but out of 2,359,296 coefficients, 47,643 differed in v4o and C# and 47,662 in C and LL, mostly concentrated in three dark grid cells. This separates matching the lookup formula on the same table from differences in the generator itself. Generator outputs from other compilers were not assumed to match automatically.

## 4. Night BDPT and Repeatability

Isolated from official benchmarks: `pavilion-night` 160×85, 128 spp, 3 P-cores, seeds 0–3, FP32 EXR. **The magnitude of the luminance delta increased on all four ports.** Pixel MAE also increased in C and LL. These numbers alone cannot distinguish sampling variance from fixed bias.

| Port | Previous mean RGB delta | Current mean RGB delta | Previous MAE | Current MAE | Seed 0 repeat diff |
|---|---:|---:|---:|---:|---:|
| v4o | +0.61023% | +0.69933% | 0.002288832 | 0.002287278 | 0/13,600 |
| C# | -0.16693% | -0.30297% | 0.002520492 | 0.002474914 | 0/13,600 |
| C | -0.01889% | +0.07868% | 0.002381060 | 0.002381629 | 0/13,600 |
| LL | -0.10839% | -0.32355% | 0.002530513 | 0.002577885 | 0/13,600 |

Seed 0 was re-rendered once per port in a fresh process and decoded RGB bytes were compared. Downscaled repeatability does not guarantee identical results at full resolution or other thread counts, nor equality with upstream.

## 5. Verification Coverage

- Base FP32 tests: v4o 497, C# 595, C 175, LL 173, LL imgtool 8 = **1,448 passed**. C# FP64 separately passed 535 with 15 skipped. `lml-ext` passed 113 tests, 376 cross-compiles, and LL lint, Zero-CRT, and package checks.
- [Shared CLI check](../tools/check_parity_cli.py): all 104 checks passed on every port. [Harness tests](../tools/test_parity.py) passed 7 tests on both Python 3.12 and 3.15. By contrast, `--strict` against upstream fails because at least one channel differs in 155 images and some changed-pixel counts differ too. Failure counts across the 261 strict checks: v4o 159, C# 161, C 160, LL 161. No execution errors.
- Re-decoded 1,413 audit, 648 convergence, and 40 night EXR files (including reference copies), totaling **2,101 EXR files**; 0 NaNs or infinities across 4,006,272 RGB values. Separate repeat runs and direct function checks are excluded from this count.
- `v4` was not modified. PGO builds and official benchmarks were not resumed.
