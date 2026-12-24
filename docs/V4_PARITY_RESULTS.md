# v4 Parity Across the Four CPU Ports — Fixes and Revalidation

[Pre-fix audit](V4_PARITY_AUDIT.md) `00d8d81` → fixed revision `ce90100`. Baseline is the default FP32 CPU renderer of [v4 `5345b61`](https://github.com/csjune/pbrt-v4/tree/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt). Upstream was not modified. This document reports a **non-PGO accuracy experiment**, not an official 19-scene performance run or new ranking.

**[Follow-up experiment `fa67789` — full-resolution night repeatability, 4-seed brightness, wavelength boundaries, coated materials, and subsurface scattering](V4_PARITY_FOLLOWUP.md)**. Tables and remaining items in this document reflect `ce90100`.

**Summary:** All four ports matched upstream on whether configuration changes affected output across all 87 tested pairs. Conversely, only 2 of 157 inputs per port matched upstream across all RGB bytes. Missing options, algorithmic differences, floating-point rounding, and repeatability are evaluated separately.

- [Config and Images](#images) · [Actions by Audit ID](#fixes) · [Boundaries and Numerics](#numeric)
- [Multi-Seed Convergence](#convergence) · [SPPM](#sppm) · [Pavilion Repeatability](#repeat) · [Remaining Differences](#remaining) · [Regression Checks](#tests)

<a id="images"></a>
## 1. Config Propagation vs. Pixel Parity

Linux x86-64, 24×16, single thread, `savefp16=false`. Scene files and upstream/prior RGB hashes were verified across 157 audit inputs (156 unique by input content and seed, including 1 reused reference). All **785 re-decoded images (904,320 channel values)** across the upstream reference and four fixed ports were finite. The default output format was left unchanged; only the comparison EXRs were forced to FLOAT.

| Port | Response mismatch / 87 pairs (before → after) | Changed-pixel-count match / 87 pairs (before → after) | Bit-exact RGB / 157 images (after) | Mean RGB MAE (before → after) | MAE decreased / increased / unchanged |
|---|---:|---:|---:|---:|---:|
| v4o | 0 → 0 | 72 → 70 | 2 | 0.00645323 → 0.00644284 | 116 / 34 / 7 |
| C# | 0 → 0 | 67 → 68 | 2 | 0.01021288 → 0.01033608 | 62 / 88 / 7 |
| C | 13 → 0 | 65 → 75 | 2 | 0.01669339 → 0.00451092 | 128 / 27 / 2 |
| LL | 58 → 0 | 24 → 74 | 2 | 0.03546436 → 0.00633612 | 99 / 47 / 11 |

- **Response** checks whether comparing configs A and B within the same port yields 0 vs. ≥1 pixels with changed RGB. Upstream has 32 unchanged pairs and 55 changed pairs. Matching the **changed-pixel count** does not imply identical pixel locations or RGB values.
- **Bit-exact** compares all decoded RGB bytes between upstream and each port for the same config. The two matching inputs are the black clipped-view controls `phicut` and `phiwide`. EXR headers are not compared.
- **MAE** averages the mean absolute linear-RGB channel difference against same-seed upstream equally across the 157 inputs. Small inputs sensitive to configuration changes are heavily represented. In particular, C#'s mean increased and v4o matched changed-pixel counts on fewer pairs. Do not interpret this as uniform accuracy improvement across every input or average error on real scenes.

<a id="fixes"></a>
## 2. Actions by Audit ID

IDs below correspond to [paired images A](V4_PARITY_AUDIT.md#paired), [numeric checks B](V4_PARITY_AUDIT.md#numeric), and [static candidates C](V4_PARITY_AUDIT.md#static). The same code may appear in multiple rows. "Restored" applies only to the stated path and check.

| ID | Port | Changed Behavior and Test Scope |
|---|---|---|
| A01 · B01 | C | [Thread initialization](../c/src/sys/thread.c) no longer forces FTZ/DAZ and inherits the caller environment. [Shape intersection](../c/src/geo/shapes.c) removes the angular tolerance that treated nearly closed spheres as full spheres. The cut opening of a 359.9997° emissive sphere is now black like upstream. |
| A02 | C · LL | Removed the separate BSSRDF search from [C Path](../c/src/integrators/path.c) and [LL Path](../ll/lib/integrators/path.ll). Changing `scale` alters 0 pixels across four seeds, while VolPath continues to respond. |
| A03–05 · C11 | C · LL | Restored the coated-layer global seed and `FastExp` attenuation in [C](../c/src/core/bxdf.c) and [LL](../ll/lib/core/bxdf.ll), plus LL's thickness/`g` textures, `maxdepth`/`nsamples`, and RNG consumption for evaluation and PDF. Separated tests that vary only the global seed under a fixed sampler seed from constant-vs-texture equal-thickness tests. |
| A06–07 | C · LL | Updated LL's 8-level texture/mix-material limit and C's 32-level mix-material limit to accommodate valid graphs. Distinguishes 9- and 33-level images from 64-level mix materials and protection against invalid references. |
| A08–10 | C · LL | Independent defaults to 4 spp. LL uses [actual strata and randomization](../ll/lib/core/film_camera.ll). Across multiple resolutions, seeds, and modes of Halton, Sobol, ZSobol, PaddedSobol, and Stratified, all 1,203,840 directly compared return values matched upstream. |
| A11–12 | LL | Applied pixel/wavelength jitter from [scene options](../ll/lib/scene/parser.ll), shared camera dimension consumption, and per-path `regularize` after non-specular bounces in [BDPT](../ll/lib/integrators/bdpt.ll) and MLT. Changed-pixel counts match upstream: default BDPT 0 → 269, MLT 0 → 384. This does not imply all `Option` directives are implemented. |
| A13 · C01 | C · LL | Implemented Exhaustive's sequential weighted selection and geometric-normal PMF in [C](../c/src/geo/lights.c) and [LL](../ll/lib/core/lights.ll), distinct from the shading normal used by triangle directional PDFs. Removed the **positive** squared-distance floor for nearby lights; exact zero singularity remains guarded. |
| A14 · C02 · C08 | C · LL | Sums image emission sequentially in FP32. LL computes Power weights from spectral power and removes the per-light `0.0001` floor; adding a black point light changed 384 → 0 pixels across each of 4 seeds. LL wires per-triangle light ID, area, bounds, and reverse PMF for displaced meshes. AliasTable in both ports rounds the FP64 sum to FP32 as the denominator. |
| B02 | All 4 | Removed the >4,096-texel bilinear fallback in [C](../c/src/core/texture.c) and restricted contraction only inside EWA. [v4o](../v4o/src/pbrt/util/mipmap.cpp) and [C#](../cs/src/Pbrt/Util/MIPMap.cs) use upstream's ellipse equation and per-texel weighted sum instead of row-wise search reduction/reordering. [LL](../ll/lib/io/image.ll) verified the existing external FP32 function. |
| B03–04 | v4o · C# | Replaced approximate search radius/inversion and fast FP64 sphere intersection in [v4o](../v4o/src/pbrt/bssrdf.h) and [C#](../cs/src/Pbrt/Bssrdf.cs) with upstream direct evaluation and FP32 interval arithmetic. C# also retains coordinate error intervals under the identity transform. |
| B05 · C12 | All 4 | Sums the 10 terms of hair I₀ in upstream order. C and LL distinguish longitudinal `FastExp` from standard `exp` in the azimuthal logistic function. Removed extra clamps such as LL's variance ceiling while retaining upstream material floors on `beta_m` and `beta_n`. |
| B06 | C · LL | [C](../c/src/core/film_camera.c) and [LL](../ll/lib/core/film_camera.ll) no longer shrink filter tables to 4,096 entries per axis or 256². Verified 1,056×1,024 and 4,128×64 tables respectively. Address and allocation-size checks remain. |
| B07 | C · LL | Replaced the extra cell-coordinate check in [SPPM](#sppm) with upstream hash-collision traversal. Also fixed C's camera sample, Gaussian table, and radius update order. |
| C03–04 | C · LL | Partial spheres and disks sample area over the full shape and use pre-transform area like upstream; reverse PDF checks actual intersection. LL separates sphere cone sampling from its reverse formula and propagates emission position error across shapes and transforms for spheres, disks, and cylinders. Sample distributions for every patch type were not verified. |
| C05–06 | C · LL | Replaced LL's BDPT 60 and MLT 30 caps with storage sized to the requested depth. Both ports preserve MLT's primary sample index and bootstrap budget, rejecting unrepresentable tables. Empty media boundaries are separated from scattering depth. Tested 66 dielectric layers, 1,027 empty boundaries, and sample index 1,048,578. |
| C07 | C · LL | [C](../c/src/geo/bvh.c) and [LL](../ll/lib/core/bssrdf.ll) process valid segment intersections in upstream order instead of capping at 64 or batch-selecting candidates. Distinguishes CPU VolPath's separate RNG from Wavefront's segment hash. Confirmed hit locations and 1/300 probability across 16 seeds with 300 layers. |
| C09 | C · LL | Removed C's forced 1-ULP step and early exit on the first-wavelength transmittance, and applied `FastExp`. NanoVDB step divides `−log(1−u)/σ`. Separately restored declaration-time transform on `MakeNamedMedium`, fixing duplicate camera transform application to grids. |
| C10 | LL | Applied the view cone and film area derived from filter corners instead of a fixed `cosθ` floor in [perspective camera connection](../ll/lib/integrators/bdpt.ll). Tested asymmetric film planes. |
| C13 | All 4 | Restored per-wavelength complex arithmetic for conductor Fresnel. Removed the positive-denominator boost in C's measured BRDF while retaining v4's Jacobian floor. |
| C14 | All 4 | Uses original position/direction bits and two ordered 64-bit keys. **Does not reproduce material pointer addresses themselves.** See [exceptions below](#remaining). |
| C15 | v4o | Restored face-order accumulation instead of parallel atomic summation for [displaced normals](../v4o/src/pbrt/util/mesh.cpp). Tested shared vertices, 20,003 triangles, and 1/2 threads. There is no evidence C# exhibited the same issue. |
| C16–17 | LL · All | Removed `nnan`, `nsz`, and `contract` from LL core modules and added a [regression guard](../ll/tests/check_packages.py). Explicit FMA, external libraries, and C/C++ compiler/JIT differences are separate. Math libraries and every rounding step across the four builds were not unified. |

<a id="numeric"></a>
## 3. Function and Numeric Boundary Checks

**EWA.** 256×256 FP32, single white column at `x=128`, Repeat, `maxAnisotropy=128`. `st=(128.5,128.5)/256`, `dx=(d,d)/256`, `dy=(0,1)/256`. Compared direct return values across 19 values of `d`. Upstream with FMA contraction disabled is a separate diagnostic condition and does not replace default upstream values.

| d | Default v4 | v4 (no contraction) | Fixed v4o · C# · C · LL |
|---:|---:|---:|---:|
| 40 | 0.024687104 | 0.024687104 | 0.024687104 |
| 60 | 0.016479373 | 0.016479373 | 0.016479373 |
| 64 | 0.015472172 | 0.015472172 | 0.015472172 |
| 80 | 0.012357058 | 0.012358066 | 0.012358066 |

Mismatches vs. default v4: v4o 3→1, C# 7→1, C 13→1, LL 1→1. All four matched contraction-disabled upstream 19/19. At `d=60`, C returned 0.016477667 even after removing the search cap; restricting multiply-add contraction inside that function isolated the weight-table indexing shift. [C test](../c/tests/test_tex_film.c) · [v4o test](../v4o/src/pbrt/util/image_test.cpp) · [C# test](../cs/tests/Pbrt.Tests/Util/MIPMapTests.cs).

| Independent check | Result and limits |
|---|---|
| Sphere 65,536 rays | v4o and C# have 0 hit/distance mismatches. Reprojected Z mismatches: v4o 0, C# 3,292 (max 1.1921×10⁻⁷); C# matches contraction-disabled upstream with 0 mismatches. |
| BSSRDF radius & inversion | v4o and C# each have 0 mismatches against direct evaluation of the same table across 65,535 inputs. Does not test bit-exact diffusion tables across platforms. |
| Hair & conductor | 65,536 I₀ inputs; 5 C/LL hair BSDF/PDF conditions. Conductor reflectance in all four ports' checked routines matched contraction-disabled upstream across all 65,536 inputs. Differences remain under default contraction. |
| Exhaustive & nearby lights | In C and LL, the first 64 selections and 49,230 third-light picks out of 65,536 matched upstream. Two identical lights at distances 10⁻⁷ and 2×10⁻⁷ select 0.8:0.2 instead of 0.5:0.5. |
| HDR weights | When the sum of three finite terms overflows FP32, upstream, C, and LL all yield zero PMF across all three terms. This reproduces upstream boundary behavior rather than a normalized distribution. Separate from the [envmap internal CDF](PRECISION.md#cdf-boundary). |
| C Gaussian | 196,608 kernel evaluations matched upstream. Table-based inverse coordinates and weights retain up to approx. 2.15×10⁻⁶ difference. |
| LL math flags | Removing only `nsz` and `nnan` kept all 157 images identical to the previous build. Also removing `contract` changed 120 images, shifting mean MAE 0.00633401 → 0.00633612. The criterion is the specified operation order, not whichever build happens to score lower MAE. |

<a id="convergence"></a>
## 4. Multi-Seed Convergence and Remaining Brightness Differences

24×16, seeds 0–3. Per-seed images for each scene were averaged first. The MAE reference below is the **upstream 4-seed average at the highest spp**, not physical ground truth. Δ in the last column averages per-seed `(port mean RGB / upstream mean RGB − 1) × 100` at the highest spp. Upstream mixed materials vary by per-process hash. Standard inputs use 8 → 128 → 1,024 spp; NanoVDB uses 4 → 32 → 128 spp.

| Input | C MAE (low → mid → high) | LL MAE (low → mid → high) | Δ C / LL |
|---|---|---|---:|
| Coated silver | 0.0248008 → 0.0050494 → 0.0014080 | 0.0253741 → 0.0050591 → 0.0013645 | +0.02626% / −0.04034% |
| Coated diffuse | 0.0250215 → 0.0045680 → 0.0010463 | 0.0250944 → 0.0045251 → 0.0010240 | −0.01844% / −0.01096% |
| Exhaustive Path | 0.0757499 → 0.0175542 → 0.0022632 | 0.0698951 → 0.0161623 → 0.0021340 | +0.03456% / +0.03056% |
| Exhaustive VolPath | 0.0900899 → 0.0178957 → 0.0020033 | 0.0841268 → 0.0164822 → 0.0018029 | −0.01270% / +0.03659% |
| Subsurface VolPath | 0.0336056 → 0.0072409 → 0.0000004 | 0.0343115 → 0.0075050 → 0.0006848 | −0.00009% / +0.00987% |
| Grid medium | 0.0691028 → 0.0193711 → 0.0051785 | 0.0671214 → 0.0191367 → 0.0052098 | −0.14923% / +0.02916% |
| Homogeneous medium | 0.0646554 → 0.0167736 → 0.0042474 | 0.0649627 → 0.0172002 → 0.0041087 | +0.09713% / −0.06330% |
| NanoVDB | 0.0647727 → 0.0193957 → 0.0093854 | 0.0658555 → 0.0203675 → 0.0084473 | −0.08608% / −0.13212% |
| Mix material | 0.0960257 → 0.0263180 → 0.0100999 | 0.1041565 → 0.0259346 → 0.0097046 | −0.15680% / −0.07125% |

- Upstream, C, and LL each checked **22 inputs × 3 levels × 4 seeds = 264 images** plus 4 repeated mix-material images (268 each). MAE decreased across all three levels for every input above. Across the 6 sphere/disk/cylinder × Path/BDPT conditions, max |Δ| at highest spp was 0.00044% (C) and 0.00501% (LL). Small mean differences do not prove pixel parity or unbiasedness.
- v4o and C# separately checked 24 coated images (2 inputs) and 16 mix-material images each. At 1,024 spp, coated silver Δ was v4o +0.02019%, C# +0.05005%; coated diffuse was v4o +0.02671%, C# +0.03231%. Coated MAE decreased across all three levels for both ports. This does not offset C#'s higher MAE on the 157-image low-spp set.
- Grid placement errors before vs. after camera declaration did not show up in the homogeneous medium control. The [shared check](../tools/check_transport_cli.py) compares two inputs declaring the medium before and after `LookAt` against upstream means 0.36192 and 0.26721 respectively.

<a id="sppm"></a>
### SPPM: Collision Accumulation Count and Summation Order

[C](../c/src/integrators/sppm.c) and [LL](../ll/lib/integrators/sppm.ll) use prime-sized hash buckets based on pixel count and `Hash(Point3i)`, matching v4. When the same visible point appears multiple times in a colliding bucket, each contribution is added multiple times; no new cell-match guard is inserted. However, after parallel photon tracing, **per-photon FP32 summation in photon-index order** is retained rather than reproducing upstream's arbitrary thread arrival order.

| Size · iterations · radius | Upstream mean RGB | C rel. diff | LL rel. diff |
|---|---:|---:|---:|
| 24×16 · 64 · 1 | 0.333323345 | −0.00114% | +0.00391% |
| 8×5 · 16 · 0.04 | 0.325596299 | −0.00006% | −0.00013% |
| 2×2 · 16 · 1 | 0.456888941 | −0.18987% | −0.20581% |
| 3×2 · 16 · 1 | 0.380882019 | +0.53436% | +0.51130% |

Across 8 conditions × 4 seeds, ratios compare the **4-seed averages of mean RGB**. Rechecking the saved inputs shows 1,536 photons/pass at 24×16, 2,048 at 8×5, and **1,024** each at 2×2 and 3×2. See [reproduction config](../tools/check_path_parity.py). On pass 7 of 8×5 seed 3, C's Gaussian table difference shrank grid X size from 228 to 227, applying photon 1,502 three times to the same visible point. After the fix, it matched upstream's 228 cells and 1 hit in bucket 17. Remaining differences at tiny resolutions are separate. [Regression check](../tools/check_sppm.py).

<a id="repeat"></a>
## 5. Pavilion: Two Distinct Repeatability Issues

**Prior LL run-to-run drift at 6 threads.** In the preserved full-resolution BDPT diagnostic at `ce25e57`, camera RGBW matched. Atomic additions of light contributions totaled 12,591,360 per run; sorting by `(pixel, channel, operand bits)` matched across runs. Re-summing in actual arrival order in FP32 reproduced each run's light buffer verbatim, yet the two runs differed on 470 pixels. Re-summing both orders in FP64 and rounding to FP32 eliminated the difference—the basis for the [film fix and full-resolution validation](PRECISION.md#validation). This was not hidden by HALF output; atomic FP64 adds also do not guarantee addition order.

**Current LL thread-count sensitivity.** Tested non-PGO `1987c98` at 160×85, 16 spp, seed 0, FP32 EXR. Seven 6-thread night runs matched each other, but vs. 1 thread, one pixel differed in night (`(143,28)`, max 9.5442×10⁻⁶) and one in day (`(137,43)`, max 0.00261217). This time the night pixel's light RGB sum matched across all four conditions, while its **camera RGB sum differed**.

| Diagnostic condition | Render threads | Top-level split for large BVH | Night RGB hash (first 14 hex chars) |
|---|---:|---|---|
| Baseline | 1 | Recursive | `9d365aae438345` |
| Baseline | 6 | Block split | `c27a1217ecf022` |
| Swap split strategy only | 1 | Block split | `c27a1217ecf022` |
| Swap split strategy only | 6 | Recursive | `9d365aae438345` |

The same crossover swapped the two day hashes as well. [LL BVH](../ll/lib/core/bvh.ll) now uses the same top-level split and 64-subtree target regardless of worker count when primitive count ≥ 32,768, distributing only execution across workers. The [65,536-overlapping-triangle test](../ll/tests/test_core.ll) verifies that 1 and 2 threads pick the same triangle ID for the same ray; only this test failed before the fix and passed afterward. The exact triangle that diverged in the real scene was not identified.

Final inputs scaled `pavilion-day` (default VolPath) and `pavilion-night` (BDPT) to 160×85 with **16 spp and seed 0 on both scenes**. Preliminary attempts missing relative texture/PLY references in sibling scene directories were excluded. Single-thread results vs. upstream:

| Port | Day mean RGB diff | Day MAE | Night mean RGB diff | Night MAE |
|---|---:|---:|---:|---:|
| v4o | −0.16548% | 0.020488 | −0.57685% | 0.008286 |
| C# | −0.02677% | 0.020443 | +2.07429% | 0.010511 |
| C | −0.27498% | 0.016500 | +0.79011% | 0.008337 |
| LL | −0.13050% | 0.016516 | +2.57597% | 0.007955 |

- LL night ran 1 thread ×3, 2/3/4 threads ×1 each, and 6 threads ×7 (13 images); LL day ran 1/2/3/4 threads ×1 each and 6 threads ×2 (6 images). **All RGB bytes matched within each scene.** C likewise matched across 1 thread ×1 and 6 threads ×2 per scene. Upstream, v4o, and C# were each compared once per scene.
- LL's +2.57597% on night is the **difference vs. upstream** at the same seed—not within-port repeatability drift—and a single low-spp run cannot establish bias or root cause. It is also not a 1600×850 result for this revision.

<a id="remaining"></a>
## 6. Remaining Differences and Next Verification Steps

1. **Real-scene error:** Night BDPT brightness and C# low-spp MAE require scaled multi-seed, high-spp comparisons and per-strategy contribution checks. Keep mean RGB, same-seed MAE, and high-spp-reference MAE distinct. Residuals also remain in SPPM 3×2, media, and mix materials.
2. **Differences kept for repeatability:** Upstream mix materials include object addresses, producing 5 distinct hashes across 5 processes at 8 spp, seed 0. Each port produced 1 hash using stable identifiers. Hash-sequence tests given identical keys do not prove the keys themselves equal upstream addresses. SPPM likewise sums photons in fixed order instead of arrival order.
3. **Finiteness and support scope:** Keeps guards where a point light exactly coincides with the shading point (producing NaN importance in upstream) and rejects invalid graphs or unallocatable sizes. Does not arbitrarily alter upstream's clipped-shape sampling vs. reverse PDF mismatch. Full parity across patch lights, all texture formats/scene options, and arbitrary invalid inputs was not verified.
4. **Builds:** Default compiler contraction vs. explicit FMA, system math, JIT, and standalone math libraries differ. Record active build modes before comparing. Next steps are pinned upstream plus full-resolution repeatability and convergence checks under matched settings. PGO, official benchmarks, and performance attribution are excluded from these results.

<a id="tests"></a>
## 7. Test Scope and Reproduction

| Implementation | Passed | Configuration |
|---|---:|---|
| v4o | 479 | Release, `PBRT_PGO_MODE=OFF`, `PBRT_ENABLE_LTO=OFF`, `PBRT_CONSERVATIVE_FP=OFF` |
| C# | 549 | .NET 11, Release FP32, `TieredPGO=false` |
| C | 151 | Clang 23, Full LTO, `PGO=0` |
| LL | 153 | LLVM 23, Full LTO comparison build `PGO=0`, plus separate `lml lint`, `lml test`, `lml build`, and package checks |
| LL imgtool | 8 | Separate lint, test, and Zero-CRT build |

The per-port test suites total **1,340 checks** (not identical test sets across ports). The following CLI checks were run separately on C and LL; pass the port's **non-PGO renderer executable** as the final argument. `check_transport_cli.py` is also registered in [two CI jobs](../.github/workflows/ci.yml).

```sh
python3 tools/check_transport_cli.py "$renderer"
python3 tools/check_portal_bdpt.py "$renderer"
python3 tools/check_sppm.py "$renderer"
python3 tools/check_mesh_cli.py "$renderer"
python3 tools/check_film_cli.py "$renderer"
```

Small regression scenes are generated by the test scripts. External scene assets, experiment binaries, bulk EXRs, and host-specific checksums used in the audit are not committed to the public repository. These tests do not guarantee full branch equivalence, performance, or validity of new official benchmarks.
