# Four-Port CPU Follow-Up — Night BDPT, Light Selection, and Surface Transport

**[Next audit: first divergence on coated/glass paths, textures, intersections, coordinate frames, and night recheck (`790ad44`)](V4_PARITY_PATHS.md)**

Compared `61ffd8b` (recorded in [previous results](V4_PARITY_RESULTS.md)) through renderer revision `fa67789`. The reference is an unmodified Linux x86-64 CPU build of [v4 `5345b61`](https://github.com/csjune/pbrt-v4/tree/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt). Baseline comparisons use FP32, non-PGO, and EXR `savefp16=false`. **This is not an official 19-scene performance benchmark.**

- The LL night brightness gap was separate from the earlier film-accumulation repeatability error. After fixing BDPT surface texture differentials and blackbody light spectral representation, the mean RGB delta vs. upstream at 128 spp downscaled moved from **+4.09463% → +0.68097%**. Three full-resolution LL repeat renders were bit-identical.
- In C#, last-bit rounding of wavelengths consumed by `Power` altered light distributions. Mean MAE across the 8 BDPT scenes in the 157-input audit dropped from **0.05803177 → 0.000000313**. This does not imply an equivalent drop on the full pavilion scene.
- Mean MAE across the 157 images decreased on all four ports, though individual inputs increased. Claims that sampling matches upstream rely on direct function comparisons and multi-seed tests rather than a single image delta.

[Audit inputs](#audit) · [Night verification](#night) · [Root causes and fixes](#fixes) · [Convergence](#convergence) · [Remaining gaps](#remaining) · [Test scope](#tests)

<a id="audit"></a>
## 1. 157-Image Audit Suite

24×16, 1 thread, fixed seeds and scene files. Contains 156 unique input/seed combinations plus 1 duplicate baseline, matching the prior tally. MAE is the mean absolute difference across decoded linear RGB channels. Reduction percentages are computed from unrounded values. `Down / Up / Same` counts per-input changes in **MAE vs. upstream** relative to the previous revision.

| Implementation | Prev MAE | Updated MAE | Reduction | Down / Up / Same | Changed-pixel count match (87 pairs) |
|---|---:|---:|---:|---:|---:|
| v4o | 0.00644284 | 0.00289251 | 55.11% | 147 / 8 / 2 | 70 → 76 |
| C# | 0.01033608 | 0.00319661 | 69.07% | 123 / 32 / 2 | 68 → 78 |
| C | 0.00451092 | 0.00310323 | 31.21% | 88 / 67 / 2 | 75 → 76 |
| LL | 0.00633612 | 0.00319358 | 49.60% | 31 / 9 / 117 | 74 → 75 |

- **Setting sensitivity** (whether the changed pixel count is zero or non-zero) matched upstream 87/87 on all four ports both before and after. **Full RGB bit-exactness** holds for 2/157 images per port (`phiwide`, `phicut`). Matching pixel counts do not guarantee matching pixel locations or RGB values.
- Re-read **1,413 EXR images and 1,627,776 channel values** (one upstream set plus prior and updated sets for all four ports). Every channel was FLOAT and finite, and RGB hashes were re-verified. Because this suite consists heavily of small reproducer scenes, it should not be interpreted as a real-scene average.

<a id="night"></a>
## 2. `pavilion-night` — Separating Upstream Delta from Repeatability

### Comparing against upstream with identical scene and seeds

160×85, BDPT, 3 threads, seeds 0–3. Verified **72 images** across upstream, prior, and updated revisions with identical scene hashes and settings. Per-seed images are averaged first and compared against the upstream mean image at the same spp. Δ is `100 × (port mean RGB / upstream mean RGB − 1)` (not luminance Y or exposure-adjusted). `Seed range` shows the min and max Δ across individual seeds.

| 128 spp | Prev Δ | Updated Δ | MAE prev → updated | Updated seed range |
|---|---:|---:|---:|---:|
| v4o | +0.69949% | +0.50013% | 0.00319578 → 0.00260853 | −0.489% – +1.454% |
| C# | +1.40824% | +0.19428% | 0.00355788 → 0.00278141 | −1.043% – +1.159% |
| C | +0.04374% | +0.41673% | 0.00333660 → 0.00284730 | −0.564% – +1.649% |
| LL | +4.09463% | +0.68097% | 0.00399178 → 0.00299095 | −0.177% – +2.143% |

| 16 spp | Prev Δ | Updated Δ | MAE prev → updated |
|---|---:|---:|---:|
| v4o | −0.30072% | −1.78402% | 0.00573662 → 0.00476404 |
| C# | +0.10562% | −0.09844% | 0.00704934 → 0.00505670 |
| C | −1.27254% | −1.45727% | 0.00627201 → 0.00547703 |
| LL | +3.42045% | −1.03649% | 0.00657471 → 0.00503659 |

MAE decreased across every row in both tables. Conversely, C moved higher relative to upstream in mean RGB at 128 spp, and |Δ| grew for v4o and C at 16 spp. At 128 spp, updated Δ even **changes sign** across seeds. Four seeds alone do not establish consistent energy bias or unbiasedness.

### Full-resolution repeatability check

1600×850, 16 spp, seed 0, original scene with only EXR storage precision set to FLOAT. Compared against one 6-thread upstream render. Runs targeted 6 physical P-cores; LL's 3-thread run used 3 of them as a separate reproducibility check. SHA-256 hashes were computed over decoded **per-channel RGB FP32 arrays** rather than file bytes, excluding timing and metadata differences.

| Implementation | Threads × runs | Unique RGB hashes | Hash prefix (16 hex) | Δ | MAE | Max channel abs diff |
|---|---|---:|---|---:|---:|---:|
| C | 6 × 2 runs | 1 | `3a9ac0fb9fc1ed5d` | +0.24594% | 0.00898807 | 91.99438 |
| LL | 6 × 2 runs · 3 × 1 run | 1 | `8c714271a3b9932e` | +0.34838% | 0.00902754 | 103.26917 |

The last three columns measure **differences against upstream, not internal repeat variance**. Maximum internal repeat difference was 0 for each implementation. All 6 images (upstream, C, LL) were finite. Timings are omitted because external CPU activity warnings occurred during some runs. This does not test multiple upstream runs, all thread counts, seeds, or ports at full resolution. The earlier [FP32 splat accumulation order and per-thread geometry BVH split fixes](V4_PARITY_RESULTS.md#repeat) are separate from the light BVH and material fixes below.

<a id="fixes"></a>
## 3. Reproduced Root Causes and Fixes

### LL lantern filtering and spectrum

1. [BDPT](../ll/lib/integrators/bdpt.ll) and [MLT](../ll/lib/integrators/mlt.ll) omitted UV differentials on general image-textured materials. Camera differentials are now propagated across null boundaries, specular reflection, and refraction, with camera-based estimates applied when real differentials are absent. Sampling, connection, and reverse PDFs share the same surface differentials. On a heavily minified 64×64 checkerboard test, channels differing from the mean color dropped from **576/576 to 0** on both integrators. [Shared regression](../tools/check_transport_cli.py) also covers `SimplePath`.
2. Converting the wood PNG to linear FP32 or supplying mean RGB directly still left a residual; the gap shrank only when replacing the 2,500 K light with white RGB. The [LL parser](../ll/lib/scene/parser.ll) and [light evaluation](../ll/lib/core/lights.ll) now share upstream's dense wavelength table instead of converting blackbody emission to RGB and reconstructing a spectrum. Emission, power, and selection bounds all read the same table. Portal image conversion is handled separately.
3. All **1,413 values** across 2,500/6,500/10,000 K × 360–830 nm are bit-identical to the upstream function compiled without FMA contraction. Across 6 conditions for 2,500 K (area-light Path and BDPT; point, distant, spot, and infinite Path), the maximum channel-mean relative difference dropped from 3.77% to roughly 0.0005%.

In a **separate intermediate crop** retaining only the area around the lantern (160×85, 512 spp, 2 threads, seeds 0–3), LL Δ vs. upstream progressed as: initial +9.6372%, after differential propagation −2.1817%, after restoring camera differentials −2.1817%, and after blackbody tables +0.0009%. At this precision, restoring camera differentials alone produced no visible delta. This crop is not mixed with the full night scene results. Diagnostic runs missing external texture paths were discarded and rerun with a batch whose RGB hash matched the valid reference scene.

### Light selection and wavelength boundaries

- In [visible wavelength sampling](../cs/src/Pbrt/Util/Sampling.cs), fixed input `u=0.5` for `PowerLightSampler` uses `u=1` for the third wavelength. Upstream FMA yields `830.000061` nm with PDF 0. Previously, C# produced 830 nm with PDF ≈ 0.00022832, weighting the same area light at 2,215.89209 instead of 411.215698. **830 itself is not rejected.** The [regression test](../cs/tests/Pbrt.Tests/Util/SpectrumTests.cs) checks positive PDF at 830 and zero at the next representable FP32 value. Upstream itself shifts at the endpoint when FMA contraction is disabled.
- PDFs in v4o, C#, and C are now evaluated at the actual rounded wavelength. All four ports sum spectral averages in upstream order. Across 65,536 × 4 values, v4o and C# match upstream wavelengths and PDFs. After updating [C math functions](../c/src/sys/math.c), 2,756 wavelengths (max 6.104×10⁻⁵ nm) and 14,284 PDFs (max 2.096×10⁻⁹) still differ, but `PDF > 0` mismatches are 0.
- Fixed lights in [C](../c/src/geo/lights.c) and [LL](../ll/lib/core/lights.ll) compute selection bounds from the maximum of per-wavelength products, rather than RGB max or the product of individual spectral maxima. For co-located red and blue point lights, upstream selects red with probability ≈ 56.3432%. Image accumulation remains FP32.
- Fixed light-tree split-candidate start indices, swap order at both ends, and compressed bound reconstruction order. On a 6-light asymmetric test (1,024 spp, 4 seeds), MAE vs. upstream mean image dropped from C `1.566904 → 0.000485` and LL `1.566920 → 0.000365`. In symmetric layouts where axis costs differ by under 1 ULP, upstream child order also depends on FMA settings; no axis is hardcoded.

### Camera and surface transport

| Fix | Reproduction and verification |
|---|---|
| [C BDPT](../c/src/integrators/bdpt.c) camera dimensions | Separated time and lens RNG calls and still consumes dimensions when jitter is disabled. Aperture-scene differences between Path and BDPT fell from 489 channels to 0. |
| [C](../c/src/core/film_camera.c) and [LL](../ll/lib/core/film_camera.ll) differentials | Restored minimum-differential search counts from C 256 / LL 64 to upstream 512. LL also restored perspective one-pixel offsets, estimated differential rotation, and FP32 compensated arithmetic. |
| [C](../c/src/integrators/path.c) and [LL](../ll/lib/integrators/ao_simple.ll) `SimplePath` | Flips the single hemisphere in world space by geometric normal and uses the full sphere only when both reflection and transmission are allowed. Restored direct-light RNG dimensions, depth consumption at null boundaries, and LL triangle solid-angle sampling / environment-light PDF. |
| [Surface occlusion check](../tools/check_surface_cli.py) | In a point-light scene with a null boundary, direct connections are blocked for Path, SimplePath, LightPath, and SPPM; VolPath and Wavefront retain transmission; AO shows partial occlusion. Also checks light visibility without the boundary. Fixed v4o, C, and LL so continuation rays crossing the boundary can hit emitters again. |

### GGX, coating layers, and subsurface scattering

- [v4o](../v4o/src/pbrt/util/scattering.h) and [C#](../cs/src/Pbrt/Util/Scattering.cs) adopted upstream's disk projection for GGX visible normals and restored dielectric refraction/transmission operation order. Across 65,536 inputs, glass scattering accept/reject mismatches fell from **988 → 0** on both ports. Normal components are not bit-identical to default upstream across all inputs: at least one of the 3 components differed on 54,366 inputs for v4o and 44,614 for C#. Against the upstream reference function compiled without contraction, all 15 logged values in C# matched on every input.
- [v4o](../v4o/src/pbrt/bxdfs.h), [C](../c/src/core/bxdf.c), and [LL](../ll/lib/core/bxdf.ll) distinguish the RNG draw order of `Point2f(r(), r())` vs. `{r(), r()}` in coated layers. On this reference GCC build, the former evaluates `y` first and the latter `x` first. The independent RNG sequence for TRT PDF is also preserved. **This does not imply all C++ compilers guarantee the same evaluation order.** [C#](../cs/src/Pbrt/Bxdfs.cs) now invokes standalone BSDF and PDF implementations instead of a combined evaluation path that skipped RNG draws on smooth entrances.
- Coated diffuse was tested directly with fixed incoming/outgoing directions, 8 parameter configurations, and 8,192 2D scattering samples. Accept/reject mismatches dropped from **2,300 → 0** on v4o, C, and LL alike. Across the 4,485 cases accepted jointly with upstream, max directional component difference is below 4.5×10⁻⁶ on all four ports. C# standalone-vs-combined reflectance mismatches fell from 4,096 → 0. This test does not exhaustively cover coated conductors or arbitrary directions.
- [LL VolPath](../ll/lib/integrators/volpath.ll) separated the subsurface probing frame from the exit BSDF frame: probing stays normal-based, while exiting uses `FromXZ(Normalize(dpdus), ns)`, falling back to the normal frame only when no valid tangent exists. Removed the `0.0001` lower clamp on the normalization factor in the [exit function](../ll/lib/core/bssrdf.ll) and matched `((1−F)/(cπ))η²` and `β *= (f |cosθ|) / PDF` order. At `η ≈ 0.351866245`, upstream's positive factor is roughly 3.85×10⁻⁵, changing LL normal-incidence evaluation from 303.511719 to upstream 788.247925.

| LL subsurface · 1,024 spp MAE | Before exit fix | Tangent only | With normalization and path update |
|---|---:|---:|---:|
| scale 1 | 0.001402323 | 0.000001063 | 0.000001063 |
| scale 15 | 0.000624081 | 0.000000689 | 0.000000689 |

The tangent alone accounts for the large drop in both inputs; the final formula change was verified by a separate boundary test. Before vs. after this fix, only the 3 subsurface VolPath scenes changed across the 157-image audit; the remaining 154 images were bit-identical.

<a id="convergence"></a>
## 4. Multi-Seed Convergence

24×16, 1 thread, Sobol, depth 6, 8 → 128 → 1,024 spp, seeds 0–3. Fixed sampler seeds were stripped from the audit scenes so seeds vary. The reference is the **upstream 1,024 spp 4-seed mean image**. Values below show MAE after averaging 4 seeds for each updated port at 1,024 spp. MAE decreased monotonically across all three sample counts for all 4 ports × 6 inputs.

| Input | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| Coated silver · Path | 0.001205162 | 0.001360085 | 0.001388688 | 0.001268891 |
| Coated diffuse · Path | 0.000899397 | 0.001035990 | 0.001085783 | 0.001023843 |
| Glass · Path | 0.000855496 | 0.001073887 | 0.000898118 | 0.001020915 |
| Glass · VolPath | 0.000000174 | 0.000000061 | 0.000000372 | 0.000002555 |
| Subsurface · VolPath · scale 1 | 0.000000071 | 0.000004685 | 0.000000255 | 0.000001063 |
| Subsurface · VolPath · scale 15 | 0.000000053 | 0.000000477 | 0.000000222 | 0.000000689 |

Mean RGB delta Δ at the same maximum sample count:

| Input | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| Coated silver · Path | −0.03573% | −0.03478% | −0.05522% | −0.02989% |
| Coated diffuse · Path | −0.01972% | +0.00036% | −0.00507% | +0.00645% |
| Glass · Path | +0.00551% | +0.04183% | +0.01718% | +0.05359% |
| Glass · VolPath | +0.00004% | +0.00001% | −0.00007% | −0.00050% |
| Subsurface · VolPath · scale 1 | +0.00001% | −0.00037% | −0.00006% | −0.00005% |
| Subsurface · VolPath · scale 15 | +0.00001% | −0.00004% | −0.00006% | −0.00014% |

All 504 images—360 from upstream and the four updated ports plus 144 from intermediate LL builds (pre-exit-fix and tangent-only)—were finite. The high-spp upstream reference still carries sampling variance, and matching seeds does not prove estimator unbiasedness.

<a id="remaining"></a>
## 5. Remaining Gaps and Next Checks

1. **Coated conductors:** On all four ports, the top 5 MAE scenes out of 157 are coated conductor inputs. We need to trace the first divergence in incoming direction, frame, and RNG hash at each scattering event—distinct from the fixed-direction coated diffuse test that already passed.
2. **Glass Path and full night:** For the same glass scene, high-spp MAE is larger under Path than VolPath. Throughput just before Russian roulette, refracted directions, and intersections need comparison. Full-resolution night repeatability was only checked for single-seed C and LL runs; full-resolution v4o/C#, additional seeds, and per-strategy BDPT differences remain unverified.
3. **Other:** [Tiny-resolution SPPM, mix materials, media, singularities, and reproducibility exceptions from the prior report](V4_PARITY_RESULTS.md#remaining) remain separate items. Bit-exactness is not claimed across all builds or platforms, and this data is not used for official 19-scene performance or PGO comparisons.

<a id="tests"></a>
## 6. Test Scope

**1,364 primary non-PGO tests passed:** v4o 483, C# FP32 558, C 155, LL 160, LL imgtool 8. Build modes: v4o Release, LTO OFF, non-conservative; C# .NET 11 Release, `TieredPGO=false`; C and LL LLVM 23 Full LTO, `PGO=0`. LL also passed lint, package checks, and Zero-CRT build verification.

- Added the [shared surface transport check](../tools/check_surface_cli.py) to CI for all four ports. The [extra transport check](../tools/check_transport_cli.py) verifies cameras, subpath filtering, blackbody emission, etc. for C and LL. Both ports also passed [portal](../tools/check_portal_bdpt.py) and [SPPM](../tools/check_sppm.py) regressions.
- Function tests: [v4o](../v4o/src/pbrt/bsdfs_test.cpp), [C#](../cs/tests/Pbrt.Tests/BsdfsTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll). Also added [C light tests](../c/tests/test_media_lights.c) and [C camera tests](../c/tests/test_tex_film.c).
- Separate C# FP64 run: 534 passed, 15 skipped, 0 failed. Commit `955e5de` updated test data only. Because raw direction-vector bytes feed into the seed hash, changing precision changes sample sequences even for identical coordinates. Independently checking 4 coating conditions against upstream FP64 functions yielded max abs diffs of 1.77×10⁻⁹ for reflectance and 7.03×10⁻⁹ for PDF. Both precisions retain standalone-vs-combined consistency checks.
- Re-decoded and verified finiteness and stored hashes for 1,413 audit + 504 convergence + 72 downscaled night + 6 full night = **1,995 images**. Intermediate per-investigation artifacts are excluded from this total. Direct function numbers and controlled comparisons describe only the tested scopes above.
