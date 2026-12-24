# CPU Surface Path Comparison — Where Identical Rays First Diverge

Record of fixes from `2e9c532` through `790ad44`, continuing from the [previous comparison](V4_PARITY_FOLLOWUP.md). The reference is an unmodified CPU FP32 build of pbrt-v4 `5345b61`. These are **accuracy experiments** without PGO training or official benchmarks; do not rank performance from these inputs or sample counts.

[Summary](#audit) · [Coating](#coating) · [Glass](#glass) · [Filtering & intersection](#geometry) · [Coordinates](#coordinates) · [Convergence](#convergence) · [Night](#night) · [Verification & limits](#limits)

Recurring divergences originated at three distinct stages:

1. **Inputs differ before reaching the function.** Even when direct tests pass identical directions into a scattering function, a 1-bit difference from the camera, geometry, or frame changes the coated layer's RNG seed.
2. **Distinct operations were conflated.** Incident direction in `Path` vs. `VolPath`, geometric differentials vs. shading tangents, radiance vs. importance transport, and RGB vs. spectral interpolation are not interchangeable.
3. **Arithmetic rounding hits branch boundaries.** A 1-ULP difference does not cause large error everywhere; differences blew up at total internal reflection checks, normal-side tests, checkerboard cell boundaries, RNG hashes, and Russian roulette calls. No directions were quantized and no probabilities were clamped to force agreement.

<a id="audit"></a>
## 1. 157-Image Audit Suite

24×16, 1 thread, FP32 EXR. Same 156 unique input/seed combinations plus 1 duplicate baseline as before. Each image's MAE is the mean absolute difference across decoded linear RGB channels; the table reports the arithmetic mean across all 157 MAEs. This is not an average over the 19 official scenes.

| Implementation | Prev MAE | Updated MAE | Reduction | Down / Up / Same | Changed-pixel count match |
|---|---:|---:|---:|---:|---:|
| v4o | 0.00289251 | 0.00072305 | 75.00% | 151 / 4 / 2 | 76 → 83 |
| C# | 0.00319661 | 0.00094661 | 70.39% | 153 / 2 / 2 | 78 → 79 |
| C | 0.00310323 | 0.00055901 | 81.99% | 152 / 3 / 2 | 76 → 81 |
| LL | 0.00319358 | 0.00097750 | 69.39% | 144 / 10 / 3 | 75 → 76 |

Across 87 setting-contrast pairs, **whether anything changed** matched upstream 87/87 on all four ports. The final column tracks the stricter condition of matching the exact changed **pixel count**. 2/157 images per port are full RGB bit-exact with upstream. Individual regressions are documented [below](#limits).

<a id="coating"></a>
## 2. Coated Conductor — Isolating Stages Ahead of Scattering

Applied plain silver and coated silver to the same sphere. Direct coated-conductor tests with identical local directions and samples gave the same 3,844 accepts as upstream on all four ports. In an actual 24×16, 32 spp render, however, large first-bounce direction shifts occurred on coated silver but not on plain silver. Samples were paired by camera ray and wavelength rather than tile order. Diagnostic RGB outputs were verified against normal builds, and an early C diagnostic missing Sobol data was excluded.

### Values immediately before hashing

Compared 1,291 samples at the first surface where the coated layer generated a hash (a distinct subset from all 1,394 sphere hits). Checked the actual values and seeds fed to the hash, not separately recomputed local directions.

| v4o stage | Seed mismatch vs. upstream | Scattered dir component diff > 10⁻⁴ |
|---|---:|---:|
| Before fix | 872 | 441 |
| After sphere and BSDF local transform | 107 | 59 |
| After Gaussian film filter | 1 | 0 |
| After perspective camera direction | 0 | 0 |

Across the 419 cases with matching initial seeds, there were 0 large direction differences and 0 accept/reject mismatches; all 441 large differences occurred strictly within the 872 mismatched-seed cases. The remaining 107 mismatches diverged already at the camera ray. This test covers the **first bounce** only and does not prove matching seeds on later bounces, other materials, or all ports.

| Isolated input | Comparison against upstream |
|---|---|
| 12,288 identical rays against sphere | 1,394 hits. Roots and hit decisions already matched before fixes, but object-space coordinates differed on C 1,366, C# 1,370, LL 50, and v4o 37 hits. After aligning ray evaluation, radius reprojection, and normal normalization, all four ports had 0 distance, position, normal, and tangent mismatches on these inputs. |
| 6,256 identical surface + incident dir pairs | After matching normalization and dot-product order strictly inside the surface frame, all four ports had 0 local-direction component mismatches. Axes are not swapped simply because the tangent is small. |
| 196,608 filter inputs | Checked the Gaussian grid and inverse transform for C, C#, and v4o. After fixes, kernels, coordinates, and weights match. General environment-map distributions were not modified. |
| 12,288 identical film coordinates | Upstream's primary and differential base directions matched. Isolated C homogeneous division, perspective direction normalization, and C#/LL tilted-view rotation. Neighboring X/Y directions in LL dropped from 7,717 and 9,309 mismatches to 0 at the same differential scaling stage. |

Sphere interval root tests were not relaxed. C# computes surface position error bounds and normal normalization even for identity transforms, matching upstream. Matching FMA order reproduces the rounding of the reference CPU executable used here and is not a C++ semantic requirement across all compilers.

Related implementations: [v4o BSDF](../v4o/src/pbrt/bsdf.h), [C# BSDF](../cs/src/Pbrt/Bsdf.cs), [C BSDF](../c/src/core/bxdf.c), [LL frame](../ll/lib/math/linalg_shims.ll), [LL camera](../ll/lib/core/film_camera.ll). Key commits: `841fb45`, `a2bbf37`, `5380f37`, `ec6be6a`, `51f002f`, `b191336`, `ee53497`, `7408191`, `1a324f3`.

<a id="glass"></a>
## 3. Glass — IOR, Path Throughput, and RNG Consumption

Compared `Path` and `VolPath` on the same medium-free scene. Their outputs are not expected to match each other; each is compared against upstream's **same integrator**.

| Stage | Expected path | Diverging path and verification |
|---|---|---|
| Throughput weight | Form `(f × absCos) / pdf` first, then multiply into `beta` | C `Path` (and others) computed `f × (absCos / pdf)`. Reversing only this order in a C control build changed Russian roulette decisions on 57 of 1,239 double-refraction paths, altering all subsequent samples. |
| Dielectric | Test TIR using incident angle and η²; evaluate scattering with the actual refracted direction | C simplified by squaring the reciprocal first, wrongly transmitting or blocking rays near the critical angle. Also unified coated and plain dielectric sampling. Verified accept/reject, transmission PDF, and scattering values across 4,976 real incident angles and 231 near-critical angles on all four ports. |
| World dir and cosine | Vector–normal dot product compensates the sum of Y/Z products | Distinguished from C/LL generic vector dot products. Even after restoring world direction, Fresnel rounding differed and split the PDF; both conditions were restored together. |
| Scattering input | Upstream `Path` uses `isect.wo` for direct light and `-ray.d` for scattering and proportional PDF; `VolPath` scattering uses `isect.wo` | LL `Path` reused the renormalized direction from direct light. Now updates only the prepared BSDF's direction immediately before scattering. Both unchanged and updated directions are tested against uncached sampling/PDF. |
| Next ray origin | Store position and error into `Point3fi`, then reconstruct midpoint and half-width | C and LL triangles used the computed error directly. Fixing this step alone in C cut second-hit position mismatches from 3,638 → 54 (of 5,470) and third-bounce roulette branch mismatches from 132 → 7 (of 2,373). |

On C and v4o, roulette branch mismatches dropped to 0 on both 1,239 direct camera-to-sphere double-refraction paths and 1,249 paths from another viewpoint. This is distinct from residual differences on **paths that bounce off the floor before entering the glass**. Changing only the scattering input in LL moved 1,024 spp 4-seed `Path` MAE from 0.000859636 → 0.000338985 while leaving `VolPath` MAE unchanged at 0.000000663.

### Grazing directions and media

At a sample where upstream `Dot(w, n)` is `−9.9293338×10⁻⁹`, a plain dot product rounded to 0 or `+1.5072601×10⁻⁹`. Both C and LL placed the next ray origin on the wrong side of the surface. The signed normal dot product is now used for both origin offsetting and medium selection. `Point3fi(0, 2⁻¹⁰).Error()` is 1 ULP larger than `2⁻¹⁰` due to outward rounding. Tested all three origin components and interior/exterior medium IDs against upstream using this exact half-width and bidirectional rays—no epsilon nudge is added to force the sign.

Related implementations: [upstream Path and VolPath](../v4/src/pbrt/cpu/integrators.cpp), [upstream ray origin](../v4/src/pbrt/ray.h), [C](../c/src/integrators/path.c), [C normal dot](../c/src/core/vecmath.h), [LL](../ll/lib/integrators/path.ll), [LL prepared BSDF](../ll/lib/core/bxdf.ll), [LL ray](../ll/lib/core/ray_interaction.ll), [C tests](../c/tests/test_path.c), [LL tests](../ll/tests/test_core.ll). Key commits: `2b735c4`, `51b95cf`, `5090cfa`, `61cad37`, `f838e2d`, `cdf5ba7`, `ce54770`, `841c835`, `3f54989`, `790ad44`.

<a id="geometry"></a>
## 4. Same Material, Wrong Only When Textured

### Geometric differentials and shading tangents

- C's PLY path preserved the relative lengths of transformed vertex normals, whereas inline triangles and patches normalized each vertex first, altering interpolation weights under non-uniform scale. Matching normalization timing to upstream reduced MAE on tilted-normal and anisotropic-conductor tests from ≈ `0.00320 → 0.00000023`.
- LL separated geometric differentials for textures from BSDF tangents. On triangles, patches, and instances with vertex normals, only the shading frame is adjusted while geometric differentials are preserved. Doubling UV scale halves the corresponding position and normal differentials. UV-patch control MAE fell from ≈ `0.02058 → 0.00000023`.
- LL spheres and cylinders did not compute normal differentials, and even after restoring computation an intermediate mesh-only guard blocked propagation. Restoring propagation lowered MAE on a checkerboard behind a `VolPath` glass sphere from ≈ `0.00964 → 0.00000041`. Residual differences in solid-color `Path` tests are unrelated to these differentials.
- Unlike the correct `Path` path, C `BDPT` and `SPPM` used `1/η` and the opposite sign for refraction differentials. Unified front and back faces on the same formula. Pattern MAE behind a `BDPT` ellipsoid fell from ≈ `0.03405 → 0.00000062` while solid-color controls stayed unchanged.
- Computing GGX `sin²θ` as `x²+y²` instead of upstream's `max(0, 1−z²)` selects a different azimuth when FP32 rounds only `z` to 1. On a C boundary test, the old distribution evaluated to ≈ 282.94 vs. upstream 7,073.55. C and LL restored upstream's angle calculation.

Related commits: `9efe7ff`, `f0dfbb8`, `5063b7d`, `9936a27`, `addc44e`. [C shared differentials](../c/src/integrators/integrator.h) · [LL intersection](../ll/lib/core/shapes.ll) · [LL ray differentials](../ll/lib/core/ray_interaction.ll) · [shared curved-surface regression](../tools/check_surface_cli.py).

### Checkerboard cell interiors vs. boundaries

Same wall, 24×16, 8 spp, 1 thread, seed 0. Cell-interior runs shifted Z phase to remove boundary effects. Values below are **per-pixel RGB MAE vs. upstream**, not mean brightness delta or pattern shift delta.

| LL stage | Cell interior | Z boundary |
|---|---:|---:|
| Missing texture declaration transform | 0.06750650 | 0.05890683 |
| Preserve inverse transform at declaration | 0.01656626 | 0.03312344 |
| Restore screen differentials and triangle filter | 0.00257531 | 0.02354756 |
| Spectrally convert each child texture before mixing | 0.00000029 | 0.02298419 |
| Direct division for triangle shear only (above state) | — | 0.01825747 |
| Compensated edge difference-of-products only (with spectral mix) | — | 0.01149475 |
| Both shear and edge compensated | 0.00000028 | 0.00000024 |

`dpdx` and `dpdy` are propagated alongside UV differentials. `checkerboard`, `mix`, and `scale` combine wavelength samples evaluated per child without reapplying the parent transform to children. 2D checkerboards, nesting, `BDPT`, and `VolPath` were also tested. This does not imply every texture type or spectral input was validated.

C# already had direct division and compensated edge products, but rounded the shear addition separately in both scalar and 8-wide intersection. For vertices `(-5,-5,6)`, `(5,5,6)`, `(5,-5,6)`, origin `(0,0,0)`, and direction `(-4,-5,9)`, intersection Z must be `5.99999952`, not `6.00000048`—same triangle, opposite side of the cell boundary. After reproducing 3 failures (scalar, opaque, alpha regressions), only the shear addition was changed to FMA; boundary-scene MAE dropped `0.01118699 → 0.00000004`. No coordinates were truncated or given tolerances to match upstream's cell.

[LL textures](../ll/lib/core/textures_proc.ll) · [LL BVH](../ll/lib/core/bvh.ll) · [C# scalar](../cs/src/Pbrt/Shapes.cs) · [C# BVH](../cs/src/Pbrt/Cpu/MBVH8.cs) · [C# regression](../cs/tests/Pbrt.Tests/AggregatesTests.cs) · [shared image regression](../tools/check_transport_cli.py). Commits: `ddc7fcb`, `4d29580`.

<a id="coordinates"></a>
## 5. LL Render Coordinates and Photon Paths

The default `CameraWorld` in [upstream cameras](../v4/src/pbrt/cameras.cpp) preserves axis orientation and shifts only the origin to the camera position. LL previously traced in world space and shifted media declared before the camera afterward. The [updated parser](../ll/lib/scene/parser.ll) now composes render transforms at declaration time. Prototypes also live in render space, so instances use `renderFromWorld × CTM × worldFromRender`. Portal vertices only subtract the reference origin from world coordinates. [G-buffer](../ll/lib/core/gbuffer.ll) world outputs add the reference origin back to positions. Commit `aa10d56`.

- Across 4 standard geometry and checkerboard conditions, shifting both camera and scene by +65,536 along Z left updated LL bit-identical to the unshifted RGB. A separate instanced scene containing `Identity` is excluded because upstream itself is not translation-invariant there.
- For camera `(3,4,5)` viewing a world Z=11 plane across 384 pixels, G-buffer mean camera Z was 6 and mean world Z was 11. Max component residual of their difference minus the translation was ≈ `2.38×10⁻⁶` on both upstream and LL.
- For medium-free glass `Path`, seed 0, 1,024 spp, translating LL with the scene so the camera sits at the origin reduced LL self-comparison MAE from `0.001746304 → 0` (distinct from error vs. upstream).

**SPPM:** C and LL previously applied the shading-normal correction required by upstream `BDPT` importance transport to `SPPM` photons as well; `BDPT` retains the correction. With tilt parameter 0.8, 16 iterations, 4,096 photons per iteration, radius 0.75, and 4 seeds, upstream mean RGB is `0.160119289`. Removing only that correction in C moved it from ≈ `0.15131 → 0.16008`; final C is `0.160119229` and LL is `0.160119010`. This is from the [tilted-normal test](../tools/check_sppm.py) and does not address tiny-resolution hash collisions.

<a id="convergence"></a>
## 6. 4-Seed Convergence

24×16, 1 thread, Sobol, seeds 0–3. Averaged the 4 seeds per condition first and compared against upstream's 1,024 spp 4-seed mean. Across 8 → 128 → 1,024 spp, MAE decreased for all 4 ports × 6 conditions. Table shows 1,024 spp **prev → updated**.

| Input | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| Coated silver Path | 0.001205162 → 0.000372160 | 0.001360085 → 0.000678778 | 0.001388688 → 0.000475807 | 0.001268891 → 0.000735997 |
| Coated diffuse Path | 0.000899397 → 0.000230724 | 0.001035990 → 0.000467246 | 0.001085783 → 0.000275388 | 0.001023843 → 0.000563909 |
| Glass Path | 0.000855496 → 0.000000055 | 0.001073887 → 0.000194798 | 0.000898118 → 0.000036244 | 0.001020915 → 0.000338985 |
| Glass VolPath | 0.000000174 → 0.000000053 | 0.000000061 → 0.000000058 | 0.000000372 → 0.000000343 | 0.000002555 → 0.000000663 |
| Subsurface scale 1 | 0.000000071 → 0.000000065 | 0.000004685 → 0.000004624 | 0.000000255 → 0.000000229 | 0.000001063 → 0.000000506 |
| Subsurface scale 15 | 0.000000053 → 0.000000054 | 0.000000477 → 0.000000479 | 0.000000222 → 0.000000194 | 0.000000689 → 0.000000473 |

Even already tiny residuals such as `VolPath` glass and subsurface shifted slightly up or down. Changes were accepted only after verifying that the first divergence differed from upstream, never solely because a single input's MAE decreased.

<a id="night"></a>
## 7. `pavilion-night` Accuracy and Repeatability

160×85, BDPT, 128 spp, seeds 0–3, 3 threads, FP32 EXR. Input and executable hashes were verified. Early diagnostic renders pointing at stale binaries were discarded and re-rendered with the same binaries used for the audit. Upstream reruns matched the prior upstream renders across all 4 seeds. MAE compares seed-averaged images; brightness delta is the relative difference in overall mean linear RGB.

| Implementation | Brightness Δ: prev → updated | MAE: prev → updated | Updated per-seed brightness Δ range |
|---|---:|---:|---:|
| v4o | +0.50013% → +0.61023% | 0.00260853 → 0.00228883 | +0.258% – +1.079% |
| C# | +0.19428% → -0.16693% | 0.00278141 → 0.00252049 | -0.467% – +0.168% |
| C | +0.41673% → -0.01889% | 0.00284730 → 0.00238106 | -0.663% – +1.274% |
| LL | +0.68097% → -0.10839% | 0.00299095 → 0.00253051 | -0.831% – +0.152% |

Because v4o was positive across all four initial seeds, seeds 4–7 were checked separately with the same upstream build and settings: `−0.053%, +0.840%, −0.264%, +0.354%`. The additional 4-seed mean is `+0.21647%`, and the combined 8-seed mean is `+0.41337%` (MAE `0.00175590`). Although negative seeds appear in the extra batch, this is insufficient to confirm or rule out a fixed bias; the extra batch is excluded from the shared 4-port table.

Re-running seed 0 in a fresh process produced 0 changed pixels, max abs diff 0, and identical hashes across all 13,600 FP32 RGB pixels for each of the four ports. This checks intra-port repeatability, not equivalence to upstream. Full-resolution 1600×850 and multi-thread-count checks were not rerun on this revision.

<a id="limits"></a>
## 8. Remaining Gaps and Verification Scope

- Residuals remain after the first bounce on coated conductors, after floor reflection on smooth glass, and on tiny-resolution SPPM. Matching initial seeds does not guarantee identical intersections, RNG dimensions, or light selections on subsequent bounces.
- The three LL inputs whose low-spp error increased (`ccmd`, `cdmd`, `paddedsobolnone`) were retested across 108 extra renders (removing the fixed sampler seed 11 from the coating scenes across all three implementations for this extra check only). Comparing 4-seed mean images at 1,024 spp gave MAE changes of `0.00016380 → 0.00017377`, `0.00008910 → 0.00008167`, and `0.00000105 → 0.00000094`, respectively. The first condition remained higher even at 1,024 spp. This test neither proves nor rules out energy bias.
- [Existing exceptions](V4_PARITY_RESULTS.md#remaining) remain unchanged: stable mix-material IDs differing from upstream, deterministic SPPM accumulation order, and singular-input guards. Full equivalence across all media/NanoVDB, patch lights, minor branches, and math libraries was not checked.
- All 19 scenes, full-resolution multi-seed runs, and performance profiles were excluded from this experiment. PGO and official benchmarks remain deferred.

Baseline checks: **v4o 489, C# 569, C 165, LL 162, LL imgtool 8** (**1,393 total passed**). Separate C# FP64 run: 535 passed, 15 skipped, 0 failed. Also ran LL lint, LLVM verification, Zero-CRT, and package checks, plus C/LL film, surface, transport, portal, and SPPM checks.

Re-decoded FP32 EXRs across the three core suites: 1,413 audit (upstream + prior/updated 4 ports), 648 convergence (upstream + prior/updated 4 ports), and 40 night (including upstream rerun). **2,101 images total, 4,006,272 RGB channel values, 0 NaN/Inf.** Extra controls, repeatability runs, and intermediate diagnostics are excluded from this total.
