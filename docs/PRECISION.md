# Renderer Numerical Precision Audit — v4, v4o, C#, C, LL

**Numerical change baseline:** C `fe4d116` · LL `69eee76` · **Current external dependencies:** `lml` `cdcd4e6`, `lml-std` `131820a`, `lml-ext` `a4c5545` · **Upstream:** [v4 `5345b61`][ref] · Default CPU numeric configuration (`Float = FP32`).

Start with [Fix Results](#current), [Materials, Media, VolPath & MLT](#p1-materials), [P1 Follow-Up Parity](#p1-parity), [SPPM, MLT, Color Spaces & EXR](#transport-followup), [P2 Follow-Up](#p2-followup), [P3/P4 Follow-Up](#p3-p4-followup), and [Validation Scope](#validation). **Tables in Sections 1–11 record the pre-fix `bf494f5` source audit.** Their `base → patch` notation refers to intermediate patches from that audit and differs from the final implementation summarized below. Code links use relative paths in the current repository.

**Follow-up verification:** [Coating, strict FP32, `rgb2spec_opt`, BDPT](V4_PARITY_COATING.md) · [Media, NanoVDB, Disk, EqualArea, env lights](V4_PARITY_MEDIA.md) · [Triangle lights, media, microfacets](V4_PARITY_TRIANGLES.md) · [Sampling, media & open paths (`5033262`)](V4_PARITY_SAMPLING.md) · [Test index](V4_PARITY_TESTS.md) · [CPU surface paths, origins, checker, night (`790ad44`)](V4_PARITY_PATHS.md) · [Night BDPT, spectral, surface transport (`fa67789`)](V4_PARITY_FOLLOWUP.md) · [Restored results & remaining diffs across the four CPU ports](V4_PARITY_RESULTS.md) · [Pre-fix audit (`00d8d81`)](V4_PARITY_AUDIT.md). The sections below record each test as run at the time; for AliasTable/Power, SPPM, subsurface scattering, and EWA in particular, prefer the follow-up results.

<a id="current"></a>
## Fix Results

### Areas Aligned with Default v4 CPU Arithmetic

The reference is **upstream's operation order and rounding points**, not forcing every intermediate to FP32. Pre-change baseline is `b01c595`; v4, v4o, and C# sources were not modified. The table lists changes on the audited paths, not a bitwise-equivalence guarantee for the entire renderer.

| Path | Current C / LL behavior | Source & regression |
|---|---|---|
| Blackbody / beam diffusion | Planck's formula, `Pow<5>`, beam-diffusion tables, and the 100-term scattering sum run in FP32, using v4 `FastExp` instead of generic `exp`. Preserves the `FresnelMoment1` exception where `3.904945` promotes the partial sum on the `eta < 1` branch. | [C blackbody](../c/src/core/spectrum.c) · [C diffusion](../c/src/core/bssrdf.c) · [LL blackbody](../ll/lib/math/spectrum.ll) · [LL diffusion](../ll/lib/core/bssrdf.ll) |
| Transforms / sensor | 3×3 and 4×4 multiply/inverse use FP32 compensated dot products and differences of products; sensor projection and least squares run in FP32. Recovers 1 in the cancelling dot product `2⁶⁰ + 1 − 2⁶⁰`. | [C](../c/src/core/vecmath.h) · [LL](../ll/lib/math/linalg_shims.ll) · [Sensor](../ll/lib/core/film_camera.ll) |
| Intersections | C applies the same FP32 interval discriminant to regular, alpha, and medium-interface spheres. LL bilinear patches use FP32 compensated determinants and quadratics, retaining the second root for alpha testing. | [C sphere bounds](../c/tests/test_geo_bvh.c) · [LL two roots](../ll/tests/test_parity_fixes.ll) |
| Textures | Uses the 128 upstream weights, FP32 mip downsampling, EWA weighted sum, weight sum, and direct division. LL passes normalized UVs and derivatives into the new filter. | [C](../c/src/core/texture.c) · [C regression](../c/tests/test_tex_film.c) · [LL](../ll/lib/io/image.ll) |
| Sequences / distributions | LL regular and Owen radical inverses use integer digits and FP32 scaling. Both ports integrate piecewise-constant 1D functions as `(abs(f) × width) / n`. LL env maps use FP32 conditional/marginal CDFs even for small maps. C/LL Alias rounds the FP64 sum to FP32 before dividing. | [C](../c/src/core/sampling.c) · [C regression](../c/tests/test_core_optics.c) · [LL sequences](../ll/lib/math/sampling.ll) · [LL env lights](../ll/lib/core/lights.ll) |
| Integrators | MLT multiplies an FP32 ratio into the FP64 bootstrap sum and narrows to FP32. SPPM uses integer photon counts and FP32 reconstruction. Film RGB/weight/splat buffers and portal summed-area tables remain FP64. | [C MLT](../c/src/integrators/bdpt.c) · [LL MLT](../ll/lib/integrators/mlt.ll) · [C SPPM](../c/src/integrators/sppm.c) · [LL SPPM](../ll/lib/integrators/sppm.ll) |

**External packages:** LL and its 6 tools pin [lml-std `131820a`](https://github.com/lml-pkg/lml-std/tree/131820a3317ce89d5c52401544d43b63be4e8902); LL and 4 tools pin [lml-ext `a4c5545`](https://github.com/lml-pkg/lml-ext/blob/a4c5545affeda55ce819b4348e3a34300045d63e/docs/ABI.md#opt-in-fp32-arithmetic). `_f32` in `imgproc`, `_compensated` / `_f32` in `linalg`, and `_f32_sequential` / `_f32` in `sampling` are separate entry points. The 6 std and 8 ext functions are provided only under their new names, and the 7 earlier FP32 compatibility aliases were removed; callers upgrading from older pins must update declarations/calls and relink. Parameters, return types, shared structs, and HDR accumulation are unchanged. Portable FP32 FMA uses wider temporaries internally to reproduce single rounding — distinct from accumulating multiple terms in FP64. Using the FP64 APIs added in these revisions, `ll/` also supports `FLOAT_AS_DOUBLE=1` (`build-double/pbrt`, 197/197 unit tests, `check_parity_cli.py` 104/104 vs `v4o/build-double` and `c/build-double`), and matches v4 and C on `RealisticCamera` exit-pupil bounds sampling, `cos⁴θ / (pdf · rear_z²)` radiance weight, `weightSum` accumulation for vignetted rays, and last-wins duplicate-parameter precedence.

**Limitations:** Like v4, C/LL Alias divides by an FP32 denominator even if finite weights sum beyond FP32 range, which can zero individual PMFs. Adjacent entries in FP32 CDFs can round to the same value. Channel rounding, log implementations, FMA usage, and sample order are not guaranteed bitwise-identical across every platform and scene.

### Direct Comparison Against Upstream Functions

- C and LL check v4's returned bits for `FastExp(1)` and 550 nm blackbody (2700 / 6500 K). A separate LL check matched 8/8 Fresnel moments and 4/4 multiple-scattering values, with a max diff of 2 ULP on 4 single-scattering values (inputs: `σs=0.75, σa=0.25, g=0, η=1.5`, radii `1/32, 1/4, 1/2, 1`).
- Called v4 `MIPMap::Filter<RGB>` and external EWA with 2×2 FP32 RGB, centered UV, and per-axis derivative `d`, passing a 1×1 level reduced in upstream order to the external lookup. Under native FMA builds, **finite values and non-finite classifications** matched across all 6 inputs × 2 derivatives.

| 4 texels | Old external EWA | v4 & new external EWA, `d=0.25` | v4 & new external EWA, `d=0.5` |
|---|---:|---:|---:|
| `[1, 2, 3, 4]` | 2.5 | 2.5 | 2.5 |
| `[2²⁶, 1, −2²⁶, 0]` | 0.25 | 0 | 0 |
| All 65504 | 65504 | 65504.00390625 | 65504 |
| All `1×10³⁸`, `2×10³⁸`, or `3×10³⁸` | Original finite value | NaN | +Inf |

The last row is an **intentional overflow test**. The sum already hits Inf during 1×1 mip generation, affecting both weighted sums and level interpolation. The v4-compatible API is not safer for extreme HDR; these inputs are excluded from the normal-scene tests below.

### Matched-Settings Image Comparison at the Time of Precision Changes

- **296 normal-scene renders:** rendered 16 inputs at 8 spp, seed 0 across v4, C#, and C/LL before and after. Five of those (below, excluding C#) were expanded to 8/64/256 spp, seeds 0–2. All 296 unique EXRs had FLOAT R/G/B headers and strictly finite decoded RGBs. Normal scenes cover surfaces, volumes, Lanczos, Rec.2020, blackbody, sensor, EWA, bilinear patches, BSSRDF, SPPM, and MLT.
- Images below are 48×40. MAE is the mean absolute RGB component difference vs same-seed v4. Brightness delta is `100 × (port mean RGB / v4 mean RGB − 1)`. Both metrics are computed per seed and averaged across the three seeds. Because sample order can differ, neither visual match nor a single low-spp mean proves convergence.

| Scene | C MAE: 8 → 64 → 256 spp | LL MAE: 8 → 64 → 256 spp | 256 spp mean brightness delta C / LL |
|---|---:|---:|---:|
| 32² envmap | 0.056991 → 0.020165 → 0.010182 | 0.056104 → 0.019839 → 0.010138 | +0.0295% / −0.0093% |
| 128² envmap | 0.056916 → 0.020137 → 0.010183 | 0.055990 → 0.019804 → 0.010106 | +0.0319% / −0.0078% |
| Halton | 0.000226 → 0.000082 → 0.000040 | 0.054354 → 0.009842 → 0.003032 | −0.0003% / +0.0007% |
| Portal Path | 0.011815 → 0.004254 → 0.002142 | 0.011725 → 0.004368 → 0.002202 | +0.0035% / +0.0123% |
| Portal BDPT | 0.025844 → 0.009933 → 0.005720 | 0.025503 → 0.009972 → 0.005958 | −2.7824% / −3.0133% |

**Follow-up:** Portal BDPT's 256 spp brightness delta before the precision changes was already C −2.7824%, LL −3.0132%. Separate fixes below isolated the cause. Brightness and per-pixel error are distinct: on Halton at the time, LL's mean brightness matched closely yet its pixel MAE was far larger than C's. See [post-fix LL sampling comparison](#ll-path-parity) separately. Differences also remained in low-spp Lanczos, Rec.2020, SPPM, and MLT.

**Media and glass:** in the [C regression](../c/tests/test_bdpt.c), comparing BDPT vs MLT on seed 0 alone after unifying sphere boundary checks showed a 6.73% mean difference. Keeping the same scene and budget (16 spp, 32 mutations/pixel) per seed, it now checks finiteness and min brightness on each film for seeds 0–7 and applies the existing 4% threshold to the overall mean; the test's own relative delta was 0.47%. In a separate 256 spp / 512 mutations/pixel, 16-seed run, `100 × (MLT mean / BDPT mean − 1)` was v4 +0.68%, C +2.37% (+2.75% before unifying interval checks), and LL −1.52%. This compares two estimators within each implementation, not against v4 in the table above.

<a id="portal-bdpt"></a>
### Portal BDPT: Root-Cause Isolation and Post-Fix Comparison

Starting from `d2e95c7`, portal handling in C/LL (`872ee3e`) and perspective-camera bounds in LL (`eca6969`) were fixed separately without altering radiance scaling or precision.

1. **Primary cause — infinite-light MIS density (C/LL).** [v4 `InfiniteLightDensity`](../v4/src/pbrt/cpu/integrators.cpp#L2269) weights `PDF_Li(Interaction(), -w)` at the rendering-space origin by the light-selection PMF. The [portal](../v4/src/pbrt/lights.cpp#L1253) [window distribution](../v4/src/pbrt/util/sampling.h#L957) normalizes by the window integral, yet does not zero the numerator when a forward evaluation direction falls outside that window. Both ports had reused direct-light window clipping, skewing light-path MIS weights. Separated this density evaluation in [C](../c/src/geo/lights.c#L2355) and [LL](../ll/lib/core/lights.ll#L2884). Direct-light samples/PDFs and ray visibility remain restricted to the window; emission samples/PDFs still use the full map.
2. **Escaped-ray emission lookup (C/LL).** [v4's escaped vertex](../v4/src/pbrt/cpu/integrators.cpp#L1597) sits at `ray(1)`. [C](../c/src/integrators/bdpt.c#L467) and [LL](../ll/lib/integrators/bdpt.ll#L1960) now evaluate `Le` at that position instead of the previous vertex. On a control scene with a portal 0.5 units ahead of the camera, mean RGB dropped from C 0.9965 / LL 0.9947 to 0 in both ports (matching v4). A control at 2 units still admits light.
3. **Film bounds (LL).** Applied [v4 `FilmBase::SampleBounds`](../v4/src/pbrt/film.cpp#L178) to `We` and `PDF_We` in the [perspective camera](../ll/lib/integrators/bdpt.ll#L373), using `[cropMin − radius + 0.5, cropMax + radius − 0.5]` per axis instead of clamping to resolution. At 2,048 spp on the scene below, LL with only the shared fixes had a −0.2094% brightness delta; after this fix, only the outermost row differed and interior RGB stayed identical.

**Ablation:** on a single-bounce diffuse floor at 128 spp, seed 0, isolated the light→floor→camera strategy `(s=2,t=1)`. C's pre-MIS mean contribution stayed 0.102688 before/after, while post-MIS moved `0.030716 → 0.034031` (v4: 0.034001). LL's `(2,1)` contribution moved `0.029851 → 0.033306`. Camera-direct `(0,2)` env hits stayed unchanged in each port. On the 256 spp scene below, changing only emission position left C −2.8509% / LL −3.0794%; changing only origin density left C −0.0853% / LL −0.3399%.

**Re-validation on the existing scene:** 48×40, non-uniform 32² envmap, diffuse floor, Independent, max depth 4, FP32 EXR. Computed mean RGB delta (%) and RGB MAE vs same-seed v4, then averaged across seeds starting at 0. Pre-fix values below were re-rendered from `d2e95c7` under identical settings.

| spp × seeds | C brightness delta before → after | LL brightness delta before → after | C MAE before → after | LL MAE before → after |
|---|---:|---:|---:|---:|
| 8 × 3 | −1.9915 → +0.7546% | −3.1267 → −0.3264% | 0.025844 → 0.026661 | 0.025503 → 0.026076 |
| 64 × 3 | −2.5862 → +0.1115% | −3.1154 → −0.2653% | 0.009933 → 0.009839 | 0.009972 → 0.009645 |
| 256 × 3 | −2.7824 → −0.0933% | −3.0133 → −0.1492% | 0.005720 → 0.004812 | 0.005957 → 0.004883 |
| 2,048 × 4 | −2.6527 → +0.0387% | −2.8678 → −0.0130% | 0.003669 → 0.001753 | 0.003878 → 0.001748 |

Closer mean brightness does not guarantee per-sample parity; at 8 spp, pixel MAE rose slightly. Post-fix per-seed brightness deltas at 2,048 spp spanned C −0.0148% to +0.1449% and LL −0.0874% to +0.0380% (range of four seeds, not a confidence interval).

**Controls and regressions:** the small portal in the [shared CLI check](../tools/check_portal_bdpt.py) (20×16, 512 spp, 4 seeds) moved from C −12.14% / LL −13.51% to C −0.58% / LL −0.94%; extending to 8,192 spp gave +0.1076% and −0.0378%. Regular Path with a portal (512 spp) and box-filtered BDPT without a portal (256 spp) produced bitwise-identical decoded RGB before/after across 4 seeds in both ports. The wide-filter LL camera-bounds change also applies to non-portal BDPT and LightPath. [C light](../c/tests/test_media_lights.c), [LL light](../ll/tests/test_phase6.ll), and [LL camera](../ll/tests/test_phase7.ll) regressions cover inside/outside window, back side, normalization, asymmetric filters, and crops.

<a id="ll-path-parity"></a>
### LL Path / VolPath: Sample Sequences and Path Comparison

Compared LL `c10a355` (right after the portal fix) against `6b75bd0` (after sampling, camera, light, and spectral fixes). Unlike earlier tables, this uses **seeds 0–3** and excludes C. Sampler outputs and the paths consuming them were tested separately.

- **Sequences.** Passed identical resolution, pixel, seed, sample index, and starting dimension to [v4 samplers](../v4/src/pbrt/samplers.h) and [LL](../ll/lib/core/film_camera.ll#L3252). Halton computes base-2/3 strides from the full film rather than the crop (`64 × 81 = 5,184` at 48×40, replacing the fixed 31,104). Matched Independent's 12-byte pixel/seed key and PCG jump, Sobol's pixel interval index and 2D dimension boundaries, and ZSobol's Morton permutation and per-dimension hash. Across 20,480 call sequences × 33 FP32 returns (8 resolutions from 1×1 to 1600×850, seeds 0 and 7, 8 and 1,024 spp, dim 0/5 and table boundaries), **bitwise mismatches dropped 627,593 → 0** (168,960 checks per sampler type; does not cover every sampler or randomization option).
- **Path consumption.** [VolPath](../ll/lib/integrators/volpath.ll) also consumes a Russian-roulette random after the first valid surface bounce; a single-bounce diffuse regression ends at dim 8 for Path vs dim 9 for VolPath. [Medium randoms](../ll/lib/math/sampling.ll#L13) hash two FP32s as 4 bytes each, and shadow randoms hash ray origin and direction as 12 bytes each. Aligned medium distance, event probabilities, transmittance eval, and [Henyey–Greenstein](../ll/lib/math/scattering.ll#L477) orientation so the same `u` yields the same scatter direction (distribution checks alone cannot catch `u` vs `1−u` swaps).
- **Filters and camera.** [Gaussian, Mitchell, and Lanczos](../ll/lib/core/film_camera.ll#L1217) sample y marginal then x conditional from an |weight|-based 2D table, then apply signed weights. Raster coords add as `(pixel + offset) + 0.5`. [Perspective unprojection](../ll/lib/core/film_camera.ll#L2975) normalizes direction in camera space. At 48×48, 42°, Sobol, 1 spp, seed 0 with a fixed camera, all 2,304 film coords, weights, and primary ray directions for both Gaussian and Box matched v4 bitwise (does not guarantee all transforms or camera types).
- **Area lights.** Path, VolPath, and Wavefront reuse the conditional random left over from [light selection](../ll/lib/core/lights.ll#L4404) for area-weighted face selection. Unlike v4, LL keeps multiple triangles inside one light, reads no extra dimension, and includes the face-selection PMF exactly once in both [direct sampling and reverse PDF](../ll/lib/core/lights.ll#L2901). [Spherical triangles](../ll/lib/core/spherical_triangle.ll) switch like [upstream](../v4/src/pbrt/shapes.h#L1061) between solid-angle sampling inside `[0.0003, 6.22] sr` and area sampling outside, warping by the shading normal only on surfaces; emission sampling from lights is separate.
- **Visible wavelengths.** Like [v4](../v4/src/pbrt/util/spectrum.h#L331), [LL](../ll/lib/math/spectrum.ll#L919) subtracts 1 only when `u + i/4 > 1`; at exactly 1 this reference build yields 830.000061 nm with PDF 0. The inverse uses FP32 `log1p` and FMA, and the `cosh`-based PDF evaluates at the **actually returned wavelength** rather than an algebraically equivalent expression of `u`. Across 131,072 inputs × 4 lanes, max wavelength diff dropped `470.000061 nm → 1 ULP (0.00006104 nm)`, PDF zero-vs-nonzero mismatches dropped `3 → 0`, and post-fix max abs PDF diff was `2.10×10⁻⁹` (5,481 wavelengths still differ by 1 ULP). Isolated on its own, this step reduced RGB MAE in 106/184 earlier conditions — not on every seed.

**Render comparison.** 22 scene/option variants, 48 scene×spp combos, 4 seeds each. Averaged per-component linear RGB abs diff vs same-seed v4 across the 4 seeds. Brightness delta is `100 × (4-seed mean RGB / v4 4-seed mean RGB − 1)`. Read regular RGB and all 25 GBuffer channels as FP32. LL's RGB MAE decreased across **all 192 conditions**. C# is included as an external control at identical settings.

| Scene / integrator | spp | LL before MAE | LL after MAE | C# MAE | LL after brightness delta |
|---|---:|---:|---:|---:|---:|
| Envmap + diffuse floor Path, Halton | 8 | 0.0541854 | 6.109×10⁻⁷ | 2.491×10⁻⁷ | −0.000105% |
| Same scene, Halton | 256 | 0.00314874 | 6.081×10⁻⁷ | 2.419×10⁻⁷ | −0.000103% |
| Same scene, Independent | 8 | 0.0563333 | 6.152×10⁻⁷ | 3.569×10⁻⁷ | −0.000106% |
| Same scene, Sobol | 8 | 0.0396311 | 6.090×10⁻⁷ | 1.387×10⁻⁷ | −0.000106% |
| Same scene, ZSobol | 8 | 0.0387501 | 6.814×10⁻⁷ | 2.960×10⁻⁷ | −0.000110% |
| Area-light room Path, Sobol | 128 | 0.00789887 | 0.00001799 | 2.572×10⁻⁷ | −0.000186% |
| Same room VolPath (no media) | 128 | 0.0180499 | 0.00002106 | 3.001×10⁻⁷ | −0.000106% |
| Homogeneous medium + point + env VolPath, Sobol | 8 | 0.0657765 | 0.0123614 | 0.0119277 | +0.101642% |
| Same medium | 512 | 0.00735013 | 0.00179475 | 0.00177588 | +0.010418% |
| Instances + glass + conductor Path, Sobol | 8 | 0.134569 | 0.0246813 | 0.0176717 | −0.215424% |
| Same complex materials | 512 | 0.0152430 | 0.00532762 | 0.00471252 | +0.001055% |
| Lanczos, 192×128 Path | 64 | 0.104809 | 0.0204716 | 0.0170597 | +0.033183% |
| Portal BDPT, Independent | 256 | 0.00487441 | 0.00020757 | 9.425×10⁻⁷ | −0.005372% |

**Limitations and regressions.** Medium and complex-material scenes are 48×48 and 48×32 variants of [volume](../tools/pgo/volume.pbrt) and [surface](../tools/pgo/surface.pbrt). Even at 512 spp, variance persists across seeds (+0.0011% to +0.0170% for volume, −0.0976% to +0.1082% for surface). Matching means do not prove per-pixel parity or unbiasedness. GBuffer variance formulas were unchanged; 8 spp `RelativeVariance.G` MAE moved `0.287618 → 0.062470` (complex materials) and `0.051427 → 0.00003948` (area-light room). In a separate SPPM test, 1-thread repeats of the same binary matched, while 2-thread repeats showed up to `1.19×10⁻⁷` RGB diff; this is distinct from the nighttime BDPT repeats and was re-verified under the [photon-accumulation fix](#transport-followup) below.

[Path regressions](../ll/tests/test_core.ll) check sequences, dimensions, filters, perspective rays, 2:1 triangle area ratios, both angular transitions, and sample/PDF consistency. [Math regressions](../ll/tests/test_math.ll) check fixed phase-function coordinates/means and wavelength endpoints/PDF/XYZ conversion. The [mixed-material LightPath regression](../ll/tests/test_phase7.ll) renders 4 seeds (including existing seed 0) at 1,024 spp each to reduce single-outlier influence, checks finiteness, and applies the existing 12% threshold to the mean.

<a id="transport-followup"></a>
### Photon Tracing, MLT, Input Color Spaces, and Multi-Channel EXR

Baseline `4f86a10` → `dcc8f0b`. Linux x86-64, non-PGO, CPU. Table values are FP32 linear RGB rendered with identical settings against upstream v4: 1 thread, seeds 0–3; brightness delta is **(4-seed mean RGB ratio) − 1**, and MAE is the mean of same-seed absolute errors. These are not photometric luminance or global unbiasedness tests. C# was also compared on the same inputs as an external reference.

| Scene / port | spp or mutations/pixel | Mean RGB delta before → after | MAE before → after |
|---|---:|---:|---:|
| Portal SPPM / C | 8 | −5.98123% → −0.01818% | 0.201967 → 0.000259 |
| Portal SPPM / LL | 8 | −0.35000% → +0.00014% | 0.040715 → 0.00000125 |
| Area-light room SPPM / C | 256 | −0.35325% → −0.39907% | 0.006143 → 0.001391 |
| Area-light room SPPM / LL | 256 | −0.39392% → −0.39958% | 0.006263 → 0.001435 |
| Portal MLT / LL | 8,192 | −7.12893% → +0.26638% | 0.150906 → 0.081485 |
| Area-light room MLT / LL | 128 | −5.29414% → +0.13966% | 0.078155 → 0.080810 |
| Area-light room MLT / LL | 2,048 | −5.42638% → +0.01393% | 0.031599 → 0.024274 |
| Rec.2020 complex materials Path / LL | 256 | −4.15850% → −0.03195% | 0.026337 → 0.006901 |
| Same input, white balance 6500.04 K / LL | 256 | −4.15872% → −0.03195% | 0.026337 → 0.006901 |

Portal: 10×10, non-uniform 2×2 envmap, diffuse floor, Independent, depth 4. Room: 24×16 Sobol variant of the [surface scene](../tools/pgo/surface.pbrt). SPPM: 4,096 / 1,536 photons per iteration respectively, radius 1. MLT: 10,000 bootstrap samples, 50 chains, depth 4. Color-space scene: 48×32 Sobol, depth 6, instances/glass/copper/diffuse. Sample counts, resolution, filters, etc. match across before, after, and upstream in every row.

**SPPM determinism and upstream parity were tested separately.**

* Non-determinism in [C](../c/src/integrators/sppm.c) and [LL](../ll/lib/integrators/sppm.ll) came from the FP32 addition order of photons hitting the same visible point, and vanished in a control build that traced photons sequentially. Production code traces in parallel and sums each photon's individual contribution in index order — without collapsing into block subtotals or promoting to FP64. Reuses up to 128 blocks of 64 photons each. Blocks exceeding 4,096 deposits discard partial records and re-trace only that range; allocation failure falls back to direct accumulation. See [layout and limits](../ll/docs/ABI.md).
* At `3946aa8` (accumulation fix only), 2 ports × 2 scenes × 2 seeds × (2 runs at 1 thread, 4 runs each at 2 and 6 threads) = 80 runs all matched the pre-fix **single-threaded run of the same port and seed** bitwise. Sub-64 counts, partial blocks, batch boundaries, and dense scenes were checked separately. After subsequent sequence fixes, the same 80 runs matched the **new single-threaded baseline**. [Shared CLI regression](../tools/check_sppm.py) and [C test](../c/tests/test_sppm.c) compare FP32 pixels independent of thread count.
* Like [upstream SPPM](../v4/src/pbrt/cpu/integrators.cpp#L2936), wavelength (base 3) and time (base 5) are shared per iteration. LL defaults to **crop pixel count** instead of the previous 4,096-photon minimum. The filter applies only to sample position; direct lighting and visible-point throughput are not multiplied by signed weights. Photons use scrambled Halton from 0, consuming 2D direction → 1D lobe → 1D roulette at bounces — matching the **GCC 13.3** reference build's [argument evaluation order](../v4/src/pbrt/cpu/integrators.cpp#L3239) (unspecified across C++ builds in general). Sampler and photon permutation seeds inherit independently from the CLI seed. [C PCG](../c/src/core/sampling.c) also derives the initial offset from Independent/Stratified pixel keys. [Fixed-bit regression](../c/tests/test_core_optics.c) checks sample index, start dimension, and same-pixel restarts.
* **Remaining ~0.4% gap at the time:** At 256 iterations in the room scene, MAE dropped while |mean brightness delta| vs upstream rose slightly. [Upstream](../v4/src/pbrt/cpu/integrators.cpp#L3199) checks radius in spatial hash buckets without verifying cell coordinates; when one visible point maps into multiple cells colliding in the same bucket, a photon can deposit more than once. A diagnostic copy of upstream (without modifying the repo) requiring exact cell-coordinate match was also **−0.40259%** darker than upstream; against that diagnostic build, C was +0.00353% and LL +0.00302%. Cell checks were kept in C/LL at the time, but the [subsequent restoration](V4_PARITY_RESULTS.md#sppm) matched upstream's bucket count, hash, and duplicate visits. The table above uses unmodified v4, not the diagnostic build.

**[LL MLT](../ll/lib/integrators/mlt.ll).** Samples positions within filter-expanded `SampleBounds` and computes mutation count over the same area. Reads `chains` and `largestepprobability`, and replays the primary sample stream of the selected bootstrap index. The chain RNG drives initial index selection and accept/reject decisions. The [regression](../ll/tests/test_phase7.ll) checks upstream AliasTable selection, RNG order, and settings. On small images with spot/distant/projection lights, even upstream MLT differs from Path, so comparisons use **upstream MLT** with a 5% tolerance. Even at 8,192 mutations on the portal scene, per-seed relative delta SD is ~1.02%. At 128 mutations in the room scene, the mean moved closer while MAE increased — do not interpret a closer mean as per-pixel parity.

**[LL RGB input](../ll/lib/scene/parser.ll).** Preserves the declaration-time color space separately from the film's output color space for RGB-to-spectrum conversion. Avoids re-tagging default copper optical constants, already-converted spectra, or blackbody values with the current RGB space. Separates `eta`/`k` and medium absorption/scattering/emission per coefficient. [Scene regression](../ll/tests/data/rgb-spaces.pbrt) distinguishes attribute scopes, area lights declared before shapes, constant textures, and media. On a `[0.85,0.1,0.2]` infinite light with Rec.2020 film, mean R moved from 0.5744 → 0.8506 (upstream: 0.8506).

**[LL multi-channel EXR](../ll/lib/io/film_exr.ll).** Writes actual `samplesPerPixel` and lossless 16-scanline ZIP for GBuffer and spectral films; blocks that do not shrink under compression are stored raw. [Independent CLI reader test](../ll/tests/check_film.py) checks offsets, scanline ranges, raw blocks, predictor decoding, and byte interleaving. Independent OpenEXR decoding across GBuffer and 4/64/256-bucket spectral × HALF/FLOAT × full/crop/1-pixel (24 pairs) confirmed **2,415,068 channel values** matched bitwise; total sample size fell 7,324,978 → 3,256,564 bytes (not a general compression-ratio guarantee).

<a id="p1-parity"></a>
### P1 Follow-Up Parity: MLT, Light Distributions, Lanczos, and GBuffer

Baseline `60a8e1f` → patched `d316509`. Linux x86-64, C/LL non-PGO, 1 thread, seeds 0–3. Each row compares against **unmodified v4 CPU** with identical scene, camera, resolution, depth, filter, and sample count. Mean RGB delta is (4-seed mean linear RGB ratio) − 1; MAE is the mean per-pixel, per-channel absolute error at matching seeds. Brightness parity, path parity, and repeat determinism are distinct checks.

#### MLT and Bidirectional Connections

| Scene / integrator | Mutations/px or spp | C mean RGB delta before → after | C MAE before → after | LL mean RGB delta before → after | LL MAE before → after |
|---|---:|---:|---:|---:|---:|
| Portal MLT | 128 | +2.5294% → +0.1126% | 0.312056 → 0.040615 | +2.3401% → +0.00017% | 0.233704 → 0.00000164 |
| Portal MLT | 2,048 | +0.6767% → −0.1526% | 0.162213 → 0.029445 | +0.6810% → −0.0193% | 0.094414 → 0.003643 |
| Portal MLT | 8,192 | +0.2897% → −0.1791% | 0.149157 → 0.024748 | +0.2664% → −0.0197% | 0.081485 → 0.005678 |
| Area-light room MLT | 128 | +1.2180% → +0.1166% | 0.083947 → 0.021473 | +0.1397% → −0.0589% | 0.080810 → 0.021805 |
| Area-light room MLT | 2,048 | +0.8102% → +0.1018% | 0.031062 → 0.011333 | +0.0139% → +0.0182% | 0.024274 → 0.012348 |
| Portal BDPT | 128 | +0.0018% → +0.0018% | 0.000114 → 0.000114 | +0.0339% → +0.00014% | 0.003095 → 0.00000144 |
| Area-light room BDPT | 128 | −0.00021% → −0.00021% | 0.0000380 → 0.0000380 | −0.00002% → +0.00247% | 0.006453 → 0.0000236 |

Portal: 10×10, non-uniform 2×2 envmap, diffuse floor, Independent. Room: 24×16, double-sided two-triangle light, Sobol. Depth 4, MLT bootstrap 10,000, 50 chains. MAE fell on both scenes, though mean RGB delta did not decrease on every setting. A single accept/reject flip can cause subsequent chain paths to diverge.

- [C MLT](../c/src/integrators/bdpt.c): initializes bootstrap-selection and acceptance RNGs from the chain index. Replays the primary sample stream from the selected index and scene seed without re-seeding. Skipped dimensions back up state before mutation and mutate once with `sigma * sqrt(n)`; rejection restores both value and timestamp. Matches upstream `ErfInv` and [spectral Y](../c/src/core/spectrum.c) rounding order. `largestepprobability=0` is honored as an explicit value.
- Accumulating repeated current-state weights and splatting once changes film `maxcomponentvalue` clamping and order. Both current and proposed states are now processed each step as upstream. On the same two scenes with clamp 0.2 and 128 mutations, C's mean delta moved **−45.495% → −0.01935%** (portal) and **−43.684% → −0.03676%** (room). [Shared CLI check](../tools/check_portal_bdpt.py) verifies both default and clamped runs (full image and first four PFM rows) on a separate 20×16 white portal; prior C and LL both failed.
- [LL BDPT](../ll/lib/integrators/bdpt.ll) / [MLT](../ll/lib/integrators/mlt.ll): picks mesh faces using the conditional random from light selection. Emission paths consume 1D+2D+2D; direct connections consume 1D+2D. Direct connections use [solid-angle sampling](../ll/lib/core/lights.ll) and the actual endpoint normal, distinct from area sampling for emission positions. In seed-0 diagnostics, chains matching upstream's bootstrap index jumped **32 → 50/50** (portal) and **7 → 8 → 47/50** (room: baseline → RNG reuse → solid angle). Raster-interpolation rounding order was also aligned in both ports.
- In [C's 2-bounce test](../c/tests/test_bdpt.c), upstream itself differs by ~3.5% at seed 0 (BDPT 0.18901 vs MLT 0.19582). Checks finiteness across seeds 0–7, applies the existing **2%** threshold to the 8-seed mean ratio, and also checks **0.5%** vs the same-seed v4 MLT mean.

#### CDF, AliasTable, and PDF

[Upstream](../v4/src/pbrt/util/sampling.cpp) · [C](../c/src/core/sampling.c) · [LL alias dist](../ll/lib/math/sampling.ll) · [LL lights](../ll/lib/core/lights.ll)

- LL Power light selection and MLT share the alias table. Sums input weights in FP64, then normalizes by the FP32 sum. A fallback dividing by the FP64 sum when finite weights overflowed FP32 was removed in `2020311`. Selection and reverse lookup read the same PMF. Light-weight estimation and flooring changed in `bcb65d2`. For `[2²⁶, 1]`, the second light (lost in an FP32 CDF) is selectable at `u=0.5`. On 3 point lights (ratio 1:17:2, 24×20, 512 spp), LL MAE dropped `0.00018319 → 0.0000000222`.
- Sizes 4, 63, 64, 65, 128, 4096 × single bright bin / small term front & back / general dist × 65,540 inputs = **1,572,960 cases**. With identical weights, both ports had 0 bitwise mismatches vs upstream in alias index, PMF, and conditional random. Prior C differed on 8 cases with `u` just below 1. The rounded `u*n` result is reused for both index and residual.
- The environment-map CDF comparison below is separate from the light-selection AliasTable check above. Earlier C/LL clamping of sampled coordinates back into the chosen bin differed from upstream and was removed.

<a id="cdf-boundary"></a>
#### Environment-Map CDF Boundary: Chosen Bin vs Returned Coordinate

[v4 sample & PDF](../v4/src/pbrt/util/sampling.h#L771) · [v4 radiance lookup](../v4/src/pbrt/lights.h#L582) · [v4o](../v4o/src/pbrt/util/sampling.h) · [C#](../cs/src/Pbrt/Util/Sampling.Distributions.cs) · [C](../c/src/core/sampling.c) · [LL](../ll/lib/core/lights.ll)

- **Reference is each upstream return value.** For example, on 4×1 weights `[0, 1, 0, 0]`, `u = 1 − 2⁻²⁴` selects the second bin (index 1). `(1 + u) / 4` rounds to `0.5` in FP32. Sample map PDF is 4, yet `PDF(0.5, y)` reads 0 from the third bin (index 2). Returned coordinates are not pushed back to `0.49999997`. `SampleLi` and `SampleLe` also look up radiance with this UV; axes where UV equals 1 follow upstream's octahedral wrapping rules.
- **Operation order:** replaced pre-rounded reciprocal multiplies with direct division in v4o and C#. LL stores raw weights and per-row integrals: `Sample` multiplies chosen-column conditional density by row marginal density, and `PDF(uv)` divides the texel weight by the total integral. Last bits can still differ within the same bin. Direction PDF for a regular image infinite light is `mapPDF / (4π)`.
- **Direct verification:** unit-square FP32 distributions with positive integral — 24 single-row and 16 multi-row cases × 65,540 inputs = **2,621,600 cases per port**. Comparing `u`, `v`, sample PDF, and re-queried PDF bitwise against upstream gave 0 mismatches across all four ports. All 13 single-row cases (of 1,572,960) where the two PDFs *differed from each other* also matched upstream in all four ports. This does not imply full-render bitwise equality.
- **Upstream FP32 limitation:** in `[1, 2⁻²⁶, 0, …]`, small bins behind a large term vanish **during** accumulation — distinct from the post-selection coordinate rounding above. Rows and columns are accumulated sequentially in FP32 as upstream; environment maps are not replaced internally with FP64 CDFs or AliasTables.

Non-PGO image check before/after `bb9ae25`: 48×40, Independent, 8 and 128 spp, seeds 0–3. 4 Path scenes (32², 128², 7², and 65² envmap containing `1:2⁻²⁶` weights) and 2 BDPT scenes (7², 65²). Zero non-finite channel values across 432 FP32 EXRs (upstream + 4 ports before/after). Below are 128 spp mean linear RGB MAEs across 6 scenes × 4 seeds. Restoring upstream arithmetic does not guarantee every image's error drops.

| Port | Before | After |
|---|---:|---:|
| v4o | 1.92320×10⁻⁷ | 1.92199×10⁻⁷ |
| C# | 1.17213×10⁻⁷ | 1.17273×10⁻⁷ |
| C | 3.27025×10⁻⁷ | 3.27175×10⁻⁷ |
| LL | 4.16784×10⁻⁷ | 3.64969×10⁻⁷ |

#### Lanczos, GBuffer, and Re-Verification

- [C](../c/src/core/film_camera.c) and [LL](../ll/lib/core/film_camera.ll) filter grids use `int(32 * radius)` per axis. Removed C's 32-bin floor and the common 256-bin cap. Safety limit is 1–4,096 bins per axis; when the product exceeds 1,048,576 bins, both fall back to at most 256 bins per axis as before. LL had 0 weight-sign mismatches across 4 radius combos × 65,536 fixed inputs. Max horizontal error at radius (9, 2) dropped `0.007429 → 0.0000267` px; 64 spp diffuse-floor LL MAE dropped `0.0002990 → 0.000000630`.
- **Included a low-sample counterexample.** With the same wide filter at 8 spp Halton, LL MAE increased `271,853 → 382,405`. At seed 0, even v4 had 35 of 1,920 pixels with weight sum exactly 0 and 118 nonzero pixels below 10⁻⁵; the peak channel value 41,638,768 had denominator 2⁻²³. Both sets were empty at 64 spp. Small denominators were not clamped and outlier pixels were not excluded. LL MAE on the separate 192×128 complex-material scene at default radius (3, 3), 64 spp remained 0.020472; no similar small denominators appeared at seed 0 there.
- [LL GBuffer](../ll/lib/core/gbuffer.ll): injected **3,711,992 actual sensor samples** accumulated by upstream (4 scenes × 8 and 64 spp, seed 0) at matching pixels and order. Green `Variance` and `RelativeVariance` matched bitwise in FP32 at every step. [Permanent regression](../ll/tests/test_parity_fixes.ll) isolates negative filter weights, misses, sample counts, means, and M2 sums. On the 48×32 complex-material 8 spp scene (where actual paths differ), `RelativeVariance.G` MAE of 0.06514 remains; the accumulation formula was unchanged.
- Rec.2020, white balance, and sRGB (8/64/256 spp) and SPPM portal/room (8/64/256 iters) produced identical decoded values before/after in each port. Rec.2020 256 spp mean delta vs v4 was C −0.00088%, LL −0.03195%. SPPM room 256-iter delta vs the cell-check control was C +0.00353%, LL +0.00302%, retaining the duplicate guard from the [earlier spatial-hash experiment](#transport-followup).

<a id="p1-materials"></a>
### First Path Divergences in Complex Materials, Medium Boundaries, and MLT

`2014a33` → `8b11fa9`, C/LL non-PGO. Compared against upstream v4 and a C# control under matching scenes, budgets, and seeds 0–3. Table values are **linear RGB MAE against the same-seed v4 image** without subtracting mean images first. For MLT, the budget is mutations per pixel.

| Scene | Budget | C before → after | LL before → after |
|---|---:|---:|---:|
| Instances and diffuse floor | 64 | 0.00008225 → 0.000000359 | 0.00002540 → 0.000000567 |
| Rough glass, roughness 0.24 | 8 | 0.00024865 → 0.000000677 | 0.047111 → 0.000000795 |
| Default copper | 64 | 0.00009637 → 0.000000406 | 0.006242 → 0.000000622 |
| Named silver | 64 | 0.00010222 → 0.000000427 | 0.008138 → 0.000000643 |
| Coated silver | 64 | 0.009956 → 0.009907 | 0.009934 → 0.009605 |
| Smooth glass, η=1.5 | 512 | 0.002019 → 0.002005 | 0.002532 → 0.002558 |
| Instances/glass/copper Path | 512 | 0.002275 → 0.002267 | 0.005328 → 0.002858 |
| Tinted homogeneous medium + env | 64 | 0.00015334 → 0.000002499 | 0.00011804 → 0.000000322 |
| Neutral medium + point light, depth 1 | 64 | 0.002567 → 0.002528 | 0.002523 → 0.000649 |
| Tinted medium + point + env, depth 5 | 512 | 0.001797 → 0.001785 | 0.001795 → 0.001476 |
| Area-light room LightPath | 128 | 0.00005073 → 0.000003003 | 0.026932 → 0.000000336 |
| Area-light room BDPT | 128 | 0.00003804 → 0.000000702 | 0.00002362 → 0.000000482 |
| Area-light room MLT | 2,048 | 0.011333 → 0.000832 | 0.012348 → 0.000767 |
| Portal MLT | 2,048 | 0.029445 → 0.001202 | 0.003643 → 0.001249 |
| Portal MLT | 8,192 | 0.024748 → 0.003828 | 0.005678 → 0.005006 |

#### Root Causes and Regressions

- **Per-wavelength lookups.** Fixed lights, fixed medium absorption/scattering coefficients, and emissions matching v4's `DenselySampledSpectrum` sample at integer nm. RGB polynomials for image lights evaluate at continuous wavelengths; only the color-space illuminant spectrum reads at integer nm. RGB grids and temperature-based calculations are not rounded wholesale. Medium collisions, transmittance, and extinction majorants share the same bin. [C regression](../c/tests/test_media_lights.c) and [LL regression](../ll/tests/test_phase6.ll) distinguish half-nm boundaries and adjacent values.
- **[LL materials](../ll/lib/core/bxdf.ll).** [GGX visible normal](../ll/lib/math/scattering.ll) follows upstream's projected-disk mapping. Default copper and named conductor η/k read from upstream curves without RGB round-trips. Rough glass shares sample, eval, and reverse-PDF computation for the same microfacet. Smooth-glass transmission divides by `η²` only for radiance transport after `T / |cos θ|`. Path/VolPath surface updates follow `β *= (f * |wi·ns|) / pdf`. Distinguish [numeric regressions](../ll/tests/test_core.ll) from [dispersive IOR / wavelength-termination checks](../ll/tests/test_parity_fixes.ll).
- **Spheres and medium boundaries.** In [C](../c/src/geo/shapes.c) and [LL](../ll/lib/core/shapes.ll), `interface` spheres use the same FP32 interval intersection and normal calculation as regular spheres, restoring the midpoint and half-width of outward-rounded position intervals before and after transform. [C](../c/tests/test_geo_bvh.c) and [LL](../ll/tests/test_phase5.ll) regressions cover `tMax`, upstream sphere error widths, and the next ray origin. Even when all 4,608 camera directions match in a medium scene, a 1-ULP shift in the post-interface position changes the shadow-ray hash and random numbers.
- **Portal MLT.** At seed 0, light-selection randoms matched, but on proposal 2,089 of chain 49 a projected direction component in LL rounded to 1 instead of `1−2⁻²⁴`, making the Jacobian 0. Matched [angle and normalization operation order](../ll/lib/core/portal.ll) and pinned that random value in the [single-cell regression](../ll/tests/test_phase6.ll). No PDF floor was added.
- **Triangle emission.** LL computes the third barycentric weight as `(1−b0)−b1`. It passes the interval formed from `γ(6) Σ |bi pi|` in [triangles](../ll/lib/core/shapes.ll) to [emission sampling](../ll/lib/integrators/bdpt.ll). Applied to mesh emission across BDPT, MLT, LightPath, and SPPM, while keeping existing error widths for analytic area lights. LightPath also selects mesh faces using the conditional random from light selection. The [regression](../ll/tests/test_phase7.ll) checks the 8 spp overall green mean and two regions of the [two-triangle light](../ll/tests/data/lightpath-mesh.pbrt). Existing mixed-material tolerances were unchanged.

#### C VolPath: Integrator Substitution on Media-Free Scenes

[C's integrator](../c/src/integrators/path.c) had been replacing `volpath` requests with `path` whenever 0 media were registered. Even in vacuum, [upstream VolPath](../v4/src/pbrt/cpu/integrators.cpp#L1300) reserves a Russian-roulette random number after the first scattering event and uses balance-heuristic weighting for direct lighting, whereas Path reads the random conditionally and uses power-heuristic weighting. Empty medium segments may be skipped, but the integrator itself cannot be substituted.

- [24×16 area-light regression](../c/tests/test_path.c): appending one unused medium declaration caused all 384 pixels to differ in pre-fix C. After the fix, 8 and 128 spp across seeds 0–3 gave 0 differing pixels in C, LL, and v4, while all 384 pixels differed from explicit `path`. Without the unused medium at 8 spp, C MAE dropped `0.030764 → 0.000000849`. Region means at seed 0 are also checked against upstream so switching both cases to Path cannot pass.
- Rough BK7 VolPath 64 spp MAE dropped `0.063390 → 0.000000487` in C and `0.046435 → 0.000008334` in LL. Unlike fixed-IOR glass, BK7 also triggers secondary wavelength termination. GBuffer VolPath 192×128 8 spp `RelativeVariance.G` MAE dropped `0.225879 → 0.00000542` in C and `0.050555 → 0.00000551` in LL. The film variance formula was unchanged.
- **Caveat for earlier performance comparisons.** `pavilion-day` specifies no integrator, so [upstream](../v4/src/pbrt/scene.cpp#L95) and [LL](../ll/lib/scene/scene.ll#L273) default to VolPath. With no media in that scene, C previously ran Path due to the [old branch](../c/src/integrators/path.c). On crop `[850,978) × [500,628)` of 1600×850 at 4 spp, seed 0, FP32, default and explicit VolPath matched within every implementation; default vs explicit Path differed on 8,892 pixels in v4, 8,750 in C#, 7,520 / 7,462 in LL before/after, and **0 / 9,236** in C before/after. Earlier timing gaps cannot be attributed solely to language/compiler overhead or converted into a speedup figure for this fix.

#### Instrumentation and Remaining Differences

- Instrumented MLT on the same 10×10 portal (2,048 mutations) and 24×16 room (512 mutations), 4 seeds/scene, bootstrap 10,000, 50 chains, depth 4: 2,138,112 proposals per port across the filter-expanded sample bounds. Starting indices and all acceptance randoms matched upstream across all 400 chains. **Accept/reject outcomes** differed on 1,140 steps across 2 C chains and 2,013 steps across 4 LL chains. Proposals after the first divergence are not independent errors. For example, at room seed 1, chain 41, the shared random 0.322028 fell between upstream's probability 0.322130 and LL's 0.321979; conversely, at portal seed 1, chain 25, only v4 produced zero radiance at the same proposal position. Not all divergences are attributed to rounding. RGB matched across all 24 pairs of instrumented vs standard builds.
- In smooth-glass Path, tiny numeric shifts crossing `max(β × ηScale) < 1` shift subsequent sample dimensions. Under upstream CPU default coordinate space, seed 0, 2 spp, among 367 two-transmission path pairs, LL roulette/post-path divergences changed `60 → 67`. At 512 spp, LL's mean brightness delta moved `−0.02143% → +0.00053%`, while MAE ticked up slightly. Branch thresholds and PDFs were not arbitrarily adjusted. Do not generalize results across rough glass, coated silver, and point lights with medium interfaces.
- Re-ran the earlier 192×128 Lanczos(3, 3) scene identically: LL MAE dropped `0.052074 → 0.021157` at 8 spp and `0.020472 → 0.009721` at 64 spp. On the separate 48×32 variant at 8 spp (including upstream's huge outputs), MAE was C 865,808 and LL 811,376; at 64 spp, 0.008573 and 0.010598. Low-sample outliers were not dropped and negative filter lobes were not clamped.

### Film, Files, and Existing Fixes

| Item | C | LL | Verification method |
|---|---|---|---|
| Regular film | FP32 weighted mul → FP64 RGBW sum in [samples](../c/src/core/film_camera.c) and [tiles](../c/src/integrators/path.c) | Switched [shared accumulator](../ll/lib/core/film_camera.ll) and tiles to FP64 | Add a small term to a large value, cancel, and check residual |
| Splats | Atomic FP64 sum for RGB, GBuffer, and spectral buckets | Atomic FP64 sum for [BDPT](../ll/lib/integrators/bdpt.ll)/MLT RGB and [spectral](../ll/lib/core/film_aux.ll) splats | Sum before dividing by filter integral; repeat checks with FP32 EXR |
| Sensor / color space | [Wavelength rounding](../c/src/core/spectrum.h): `500.5 nm → 501`. Writes film's actual whitepoint to EXR | Preserves FP32 color temp and output color space in [film options](../ll/lib/scene/parser.ll); writes chromaticities, crop, and sample count to RGB EXR too | Check Rec.2020 primaries/whitepoint, absolute window coords, render time, and pixels |
| Lanczos | [64×64 stratified integral](../c/src/core/film_camera.c) | [Filter formula, radius, and 64×64 stratified integral](../ll/lib/core/film_camera.ll) | Reference integral from fixed PCG sequence; uses baseline GCC build's axis order because C++ arg eval order can vary |
| MIS | Keeps existing overflow handling | Uses [shared PowerHeuristic](../ll/lib/math/sampling.ll) across Path, SPPM, and materials | Numerator-priority rule when squared large finite PDF hits Inf; 0 if both terms are 0 |
| Geometry | Unified regular, alpha, and medium interval checks | [Sphere/cylinder](../ll/lib/core/shapes.ll) transform error, interval discriminant, root boundaries; face-order normal sum in [displaced meshes](../ll/lib/core/shapes_ext.ll) | Tangent, clipped first root, non-uniform transforms, large coords, `tMax`, bitwise serial/parallel normal check |
| Portal | [Separated window-conditional Li and BDPT origin density](../c/src/geo/lights.c#L2355) | [Projected image + FP64 summed-area table](../ll/lib/core/portal.ll); separates visible-window Li, full-window Le, and BDPT origin density | [Strategy breakdown, near portal, non-uniform env convergence](#portal-bdpt) |
| GBuffer | FP32 Welford state and `Variance / Mean` matching upstream normalization order | [25 channels including RGB](../ll/lib/core/gbuffer.ll) (pos, normal, UV, depth derivs, albedo, variance, etc.) captured at first valid surface in Path/VolPath/Wavefront | 64-bit sample count; relative variance 0 when mean is 0; camera/world coords; untextured curved-surface derivs |
| Spectral | Multiplies by bucket count before dividing at bucket edges; adds unit metadata | [Uniform wavelength/bucket sums](../ll/lib/core/film_aux.ll) and [multi-channel EXR](../ll/lib/io/film_exr.ll) | `3 + nbuckets` channels; 6/11 buckets, custom wavelength bounds, HALF/FLOAT, crops, finiteness |
| File format | [C writer](../c/src/core/film_camera.c) | [LL writer](../ll/lib/scene/scene.ll) | Default HALF on regular film, FLOAT with `savefp16=false`; clamps positive overflow to 65504 like upstream. SPPM writes directly reconstructed FLOAT RGB and rejects spectral film before rendering |

<a id="validation"></a>
### Validation Scope

- **After 4-port restoration:** [Precision, convergence, and thread-count comparison](V4_PARITY_RESULTS.md). LL's large-BVH partition-order difference was diagnosed separately from film accumulation. The new pavilion repeat test used a 160×85 downscale and is distinct from the 1600×850 result below.

- **Non-PGO after [materials, boundaries, VolPath, MLT](#p1-materials) (`8b11fa9`):** C 147/147, LL 146/146, LL imgtool 8/8, LL lint 74 files, IR verify 58 files, 7 packages, and film/mesh/portal/SPPM CLIs passed. 34 scene variants, 72 budget-distinct configs × 4 seeds × 6 builds = 1,728 EXRs (4,325,472 pixels, 42,172,704 channel values): 0 NaN/Inf. Per-config RGB MAE improved on 65/72 for C and 65/72 for LL, and increased on 7/72 each. These counts do not measure real-world frequency or statistical significance. The separate 18 daytime images and nighttime repeats are excluded from this tally.
- **Non-PGO after [P1 follow-up](#p1-parity):** C 146/146, LL 144/144, LL imgtool 8/8, LL lint 74 files, `opt` verify 58 files, 7 packages, and mesh/film/portal BDPT+MLT/SPPM CLIs passed. 56 scene/setting combos × 4 seeds × 6 builds (v4, C#, C before/after, LL before/after) plus 24 SPPM cell-check EXRs = 1,368 EXRs total (2,352,240 pixels, 13,950,288 channel values): 0 NaN/Inf. Earlier full-resolution nighttime repeat checks apply only to the historical commits noted below and are not part of this run.
- **Non-PGO after transport & color-space fixes (`dcc8f0b`):** C 145/145, LL 142/142, LL imgtool 8/8, 7 packages, and mesh/film/portal/SPPM CLIs passed. Thread-count parity is checked on decoded FP32 bytes, not tolerant float comparison.
- **`8b11fa9` nighttime re-verification:** `pavilion-night` 1600×850, BDPT + Halton, 16 spp, seed 0, `savefp16=false`, 6 threads on 6 physical P-cores, Vertex Drop enabled. Ran C and LL alternately 3 times each. All 3 pairs per port had 0 bitwise-differing decoded FP32 RGB pixels out of 1,360,000, and all values were finite. This does not mean the two ports produce identical images, nor does it guarantee FP64 atomic summation order. External CPU activity was observed, so timings were discarded.
- **Pavilion asset verification:** Verified that isolated directories for both scenes referenced the exact same files as upstream, including 54 references into `../landscape` (40 textures, 14 PLYs): day has 174 references / 154 unique files; night has 175 / 155. Discarded the first run that missed those paths and re-ran both day and night checks above.
- **Correction to earlier nighttime repeat note (`dcc8f0b`):** That isolated scene did not link `../landscape`. Although repeated renders matched each other, it is excluded as validation evidence covering all upstream assets.

- **Non-PGO regressions after LL path fixes (`6b75bd0`):** LL 140/140, imgtool 8/8, 74 LLVM IR files, 7 packages, and mesh/portal/film CLIs passed. 768 EXRs (192 each for upstream, C#, LL before, LL after; 3,600,384 pixels, 47,837,184 channel values): 0 NaN/Inf.
- **Non-PGO regressions after portal fix:** C 144/144, LL 132/132, 7 packages, and portal/film CLIs passed. Across 385 comparison EXRs (final, pre-fix, isolated causes, controls), all R/G/B channels were FLOAT with 0 non-finite pixels.
- **Non-PGO regressions at external-package update (`d2e95c7`):** C 144/144 (prior run; no C code change), LL 131/131, LL imgtool 8/8; rebuilt all 6 LL tools. [Shared CLI test](../tools/check_film_cli.py) and [LL channel test](../ll/tests/check_film.py) passed. SPPM + spectral film is unsupported.
- **External-package validation snapshot and current pin:** Checks LL and its 6 tools via `doc`/`decls` in [LML `cdcd4e6`](https://github.com/lml-pkg/lml/commit/cdcd4e6e83625ae24ea5ff6be344857692a24022). At that snapshot, [std](https://github.com/lml-pkg/lml-std/tree/017f2dcd2bfb98962cc7c19018fd5e683b131688/docs/api) 82/82, ext `02cdac4` 112/112, and compiler 57/57 passed both default and O2 regressions. Current `ll/lml.lock` pins [ext `c80292a`](https://github.com/lml-pkg/lml-ext/tree/c80292a38ca498faba8d990b56c808f7669db0f2/docs/api) (114/114).
- **Before/after package update:** Unified `PbrtSceneAux` declarations in parser, VolPath, and Wavefront to 8 fields matching the actual allocation (offsets of existing read fields unchanged). All 7 non-PGO executables matched `63db0bb` byte-for-byte. Compared the existing 56 images (186,312 pixels) plus 3 instanced-scene Path/VolPath/Wavefront renders (6,912 pixels): 0 decoded RGB diffs and 0 NaN/Inf.
- **Earlier external-library check (`63db0bb`):** `lml-std` 69/69 plus 18/18 net/math regressions; `lml-ext` 96/96 (83 static, 13 dynamic). 87 LLVM IR verifications and 598 cross-compiles passed. Both static and dynamic execution were tested on Linux x86-64; Linux ARM64 up to static link; Windows/macOS cross-compile only.
- **Public API sweep (`63db0bb`):** Renamed 49 [std](https://github.com/lml-pkg/lml-std/blob/161d0c127812f96ffb9562e4bc364aaf1644796b/docs/API.md) and 62 [ext](https://github.com/lml-pkg/lml-ext/blob/375cdd3cdfa3f9f4be34e9252774ba32146e40ee/docs/API.md) symbols and merged duplicate 4-lane log wrappers into `lml_log4f` with no aliases. Confirmed supported public symbols defined and old symbols removed across 158 objects on 5 targets. [LML compiler](https://github.com/lml-pkg/lml/commit/2217337d2f502cc3083d5fed075ebf7171aa5766) passed 55/55 default and 55/55 O2 regressions.
- **At rename (`63db0bb`):** Non-PGO LL executable and decoded RGB across 56 identically configured images (186,312 pixels) matched `ee55878` byte-for-byte, with 0 NaN/Inf and unchanged errors vs 56 v4 and 16 C# reference images. This does not imply cross-port image equality.
- **Previous API rename (`ee55878`):** Confirmed all 14 new public symbols defined and 14 old names + 7 compatibility aliases removed in Linux/Windows x86-64/ARM64 and macOS ARM64 objects. Non-PGO LL grew 32 B over `18cd04f`, yet decoded RGB across the same 56 images (186,312 pixels) matched bitwise with 0 NaN/Inf.
- **Repeatability at film-accumulation change:** Ran a **320×170 downscale** of `pavilion-night` 3 times per port (BDPT, `savefp16=false`, 16 spp, seed 0, 6 threads on 6 physical P-cores, Vertex Drop enabled). All 3 pairs per port had 0 bitwise-differing decoded RGB pixels and max abs diff 0. This is not cross-port equality and does not guarantee determinism at full resolution or on all scenes; FP64 atomic adds do not fix summation order either.
- **Earlier film-change validation (`cdb2635`):** 192×128 repeat renders of the [surface scene](../tools/pgo/surface.pbrt) switched to `bdpt` and downscaled nighttime repeats matched. On 11 separate inputs, EXR channel sets, types, and pixel counts matched across v4, C#, C, and LL with 0 NaN/Inf. LL GBuffer/spectral HALF matched independently rounded FP32, and crops matched corresponding coordinates in full renders.
- **Separate from benchmarking:** Verified accuracy only, without PGO retraining or re-running official benchmarks. Runs where external CPU activity was observed were compared on pixels only; no performance conclusions are drawn from the above.

```sh
# Assumes LLVM 23 and data tables are ready. Does not run PGO training.
make -C c PGO=0 build/pbrt test
(cd ll && lml lint && lml test && make PGO=0)
(cd ll/apps/imgtool && lml lint && lml test)
python3 tools/check_film_cli.py c/build/pbrt ll/build/pbrt
python3 ll/tests/check_film.py ll/build/pbrt
python3 tools/check_portal_bdpt.py c/build/pbrt ll/build/pbrt
python3 tools/check_sppm.py c/build/pbrt
python3 tools/check_sppm.py ll/build/pbrt
```

<a id="p2-followup"></a>
### P2 Numerical, Determinism, and Policy Follow-Up (`ISS-08`–`ISS-16`)

| Item | Target | Key evidence and conclusion |
|---|---|---|
| **`ISS-08`** `SampleVisibleWavelengths` FMA restoration | `v4o` | Fixed Clang Release LTO/PGO (`-ffp-contract=off`) rounding `SampleVisibleWavelengths(1.0f)` to `830.000000000`, which returned `VisibleWavelengthsPDF = 0.000228321238` (FP64: `830.000039247`, FMA FP32: `830.000061035` → PDF `0.0`). `PowerLightSampler` (`up = 1.0f` in lane 2 of `SampleVisible(0.5f)`) inflated 2500 K blackbody candle power ~8× against the blue night sky, biasing `pavilion-night` 160×85 128 spp by `+1.176229%` (16/16 positive; all-diffuse variant `+34.0%`). After restoring explicit `FMA` in [sampling.h](../v4o/src/pbrt/util/sampling.h) and adding `SampleVisibleWavelengthsUpperBound` in [sampling_test.cpp](../v4o/src/pbrt/util/sampling_test.cpp), the 16-seed mean RGB Δ dropped to **`-0.044610%`** (6/16 positive, seed mean `-0.042601%`, sd `0.526780pp`, range `-0.8795% to +0.8397%`, mean image MAE `0.00140629`), and `check_path_parity.py` passed for `bdpt` (`0.000000067`), `bdptreg` (`0.000000067`), `mlt` (`0.000000102`), and `mltreg` (`0.000000075`). Residual differences remain between Clang Release LTO `-ffp-contract=off` and GCC FMA on 8 synthetic glass/medium checks (`glasspath`, `glasspath_front`, `grid`, `homogeneous`, `fog_*`). |
| **`ISS-09`** `volpath` vs `volpathreg` 1-pixel boundary | `v4o`, `cs` | The 72 vs 73 pixel difference in `check_parity_cli.py --strict` is a ±1–2 ULP FP32 rounding boundary at PFM coordinate `(3, 4)` (top-down `(3, 11)`), `depth=4` (`v4o` flips at `spp=3, 6, 7`, `cs` at `spp=4`, `v4`/`c`/`ll` at `spp=8`). Not a `regularize` bug. |
| **`ISS-10`** `ll` `Image::Bilerp` FMA order | `ll`, `lml-ext` | Across 1,000,000 random `[0, 1)` inputs, `lml-ext` (`c80292a`) and `v4` `Bilerp` differed by ≤3 ULP on `23.97%` of inputs, with `max_abs = 0.0000001788` and `mean_abs = 0.000000010094`. Keeping the pinned external `lml-ext` as is. |
| **`ISS-11`** `c/Makefile` global `-ffp-contract=off` A/B | `c` | At the time (against GCC `v4`), enabling global `-ffp-contract=off` alone dropped `check_path_parity.py` from `48/48` to `26/48` (22 failures: `glasspath`, `cc*`, `cd*`, `grid`, `homogeneous`, `fog_*`) and `check_parity_cli.py --strict` pairs from `87/87` to `78/87` (9 regressions). Binary size grew `43,980,440` B → `43,983,672` B (`+3,232` B); 6P timings were `bmw-m6` `0.929s` → `0.930s` (`+0.14%`), `bunny-cloud` `12.229s` → `12.161s` (`-0.56%`). Later, in **`ISS-62`**, `v4` and `v4o` were unified on `-ffp-contract=off` under both GCC and Clang ≥14, and `c/` switched to global `-ffp-contract=off` after adding explicit `cf_fma`, `v3_dot_y_first`, and `v3_norm_y_first` to the remaining kernels (`c vs ll` and `c vs cs` `check_path_parity.py` each **`48/48`**, `c vs v4o` **`40/48`**, up from `38/48`; `pspec lhs` bitwise-equal across 5 ports in FP32 and 4 ports in FP64). |
| **`ISS-15`·`ISS-16`** `v4o`·`cs` SPPM determinism & `SpectralFilm` rejection | `v4o`, `cs` | Added chunked deposit replay (64 photons/block, 128 blocks/batch, 4,096 entries/block; re-traces the block on overflow) and pre-render rejection of SPPM + `Film "spectral"` (exit code 1) in [integrators.cpp](../v4o/src/pbrt/cpu/integrators.cpp) and [Integrators.Sppm.cs](../cs/src/Pbrt/Cpu/Integrators.Sppm.cs). All four ports pass [check_sppm.py](../tools/check_sppm.py) and [check_film_cli.py](../tools/check_film_cli.py). |

<a id="p3-p4-followup"></a>
### P3/P4 Follow-Up Verification (`ISS-19`, `ISS-20`, `ISS-22`)

| Item | Target | Key evidence and conclusion |
|---|---|---|
| **`ISS-19`** `c` parser/codec edge cases | `c` | Changed nested `ObjectInstance` inside `ObjectBegin` from a warning to a fatal error to match upstream `v4` (`src/pbrt/scene.cpp`) ([scene.c](../c/src/scene/scene.c)). Added regression tests for nesting rejection ([test_scene.c](../c/tests/test_scene.c)) and valid-FCHECK zlib `FDICT=1` rejection ([test_codec_img.c](../c/tests/test_codec_img.c)) (15 suites, 186 passing, Zero-CRT), and documented 3 unsupported constraints in [c/README.md](../c/README.md). |
| **`ISS-20`** MLT table overflow guard & `v4o` `Tri8` shear FMA unification | `v4o`, `cs`, CI | Added a 32-bit signed integer overflow check before allocating `bootstrapWeights` in `MLTIntegrator::Render()` ([integrators.cpp](../v4o/src/pbrt/cpu/integrators.cpp), [Integrators.Bdpt.cs](../cs/src/Pbrt/Cpu/Integrators.Bdpt.cs)). Also removed `#ifndef PBRT_CONSERVATIVE_FP` guards around the 5 AVX2+FMA `Tri8` shear sites in `v4o` [aggregates.cpp](../v4o/src/pbrt/cpu/aggregates.cpp) so explicit `_mm256_fmadd_ps` / `std::fma` are always used. Under `PBRT_CONSERVATIVE_FP=ON`, unfused mul/add had shifted barycentric coordinates on the 3D checkerboard boundary (`z = 6`) by 1 ULP, turning `check_transport_cli.py`'s `3D checker shift` from `0.06556829` into `0.06705844447585857`. All four ports (`v4o`, `v4o/build-ctrl`, `cs`, `c`, `ll`) now pass [check_transport_cli.py](../tools/check_transport_cli.py) (wired into CI jobs `build-and-test-cs` and `build-and-test-v4o`). |
| **`ISS-22`** Automated Release PGO full-frame re-verification | `c`, `ll`, `v4o` | [check_release_pgo.py](../tools/check_release_pgo.py) passed on all 3 ports, and 4 scenes (`bmw-m6` 8 spp, `bunny-cloud` 4 spp, `head` 16 spp, `villa` 4 spp; 6 physical P-cores `0,1,2,3,6,7`, 6 threads, seed 0, `--compact-meshes`) × 3 ports = 12 pairs all matched their same-FP non-PGO baselines bitwise in decoded RGB (16,829,520 pixel pairs, 0 diffs, 0 NaN/Inf). Binary sizes `c/build/pbrt-base` (43,987,696 B) and `ll/build/unprofiled/pbrt` (43,757,384 B) also match their respective READMEs. |
| **`ISS-25`** Shared embedded 64³ RGB2Spec LUT unification | All (`v4o`, `cs`, `c`, `ll`) | Committed the 4 colorspace 64³ binary tables generated by upstream `v4` `5345b61` `rgb2spec_opt` (`data/rgbspectrum/*.bin`, 9,437,444 B each, [SHA256SUMS](../data/rgbspectrum/SHA256SUMS)) so all four ports use them by default (`c` `#embed`, `ll` `.incbin`, `cs` `EmbeddedResource`, `v4o` [bin_to_rgbspectrum_cpp.py](../tools/bin_to_rgbspectrum_cpp.py)). Across 9,437,440 coefficients in 4 colorspaces, `v4`, `v4o`, `cs`, the generated `.cpp`, and the embedded `c`/`ll` tables are all **0 / 0 bitwise identical**, and all 7 binaries including standalone `c`/`ll` `rgb2spec_opt` remain Zero-CRT (`NeededLibraries: []`). |

---

## Pre-Fix Audit Record (`bf494f5`)

> **Key difference up front:** Upstream does not perform the whole path computation in FP64. The four wavelengths entering the sensor and their weighted products are FP32; pixel RGB, weights, and splats are FP64; output conversion returns to FP32. Default EXR output is separately FP16. Matching only the accumulation width in a port does not guarantee identical images if **multiplication timing, normalization, rounding, or sampling distributions** differ.

- [Priority items](#priorities) · [Scope & builds](#scope) · [Film & output](#film) · [Sensor / spectrum](#sensor)
- [Geometry / cameras](#geometry) · [Sampling / lights / MIS](#sampling) · [Integrators / materials / volumes](#transport) · [Textures / I/O](#io)
- [Parallel reproducibility & examples](#examples) · [Verification order](#checks) · [Source inventory](#inventory)

<a id="priorities"></a>
## 1. Priority Items at Audit Time

| Priority | Location | Observation | What to isolate or verify first |
|---|---|---|---|
| 1 | [LL Path][llpath] `power_heuristic` | Squaring large finite PDFs in FP32 can produce `Inf/Inf`; lacks upstream's numerator-square `IsInf` branch. | Boundary inputs such as `f=2^64, g=1`. **Does not imply this occurred in real scenes.** |
| 1 | [C sensor][cspec] `pbrt_pixel_sensor_to_sensor_rgb` | Upstream `lround` and `c_rintf` disagree at exact 0.5 ties. | `500.5 nm` maps to 501 upstream vs 500 in C's default round-to-nearest-even mode (adjacent LUT entry selection). |
| 1 | [C film][cfilm] / [LL film][llfilm] | Baseline commit accumulates splats in FP32 in both ports; LL regular RGBW is also FP32. Separate FP64 patch is noted below. | **Image, performance, and determinism validation of the patch was pending.** Atomic FP64 still does not fix addition order. |
| 1 | [LL film parser][llparse] → `pbrt_film_to_image` | Recognizes `gbuffer`/`spectral` kinds, yet the shared write path emits 3 RGB channels and references an sRGB output matrix. | Missing auxiliary channels and color-space differences cannot be explained by rounding. Check EXR channel lists and non-sRGB scenes first. |
| 2 | [LL portal light][lllights] | Directly samples the portal quad instead of upstream's window-conditional distribution. | A **sampling-distribution change**, not a numeric-width issue. Verify `SampleLi`/`PDF_Li` consistency, support, and convergence first. |
| 2 | [C camera sum][cpath], [LL filter][llfilm] | C promotes before multiplying. Lanczos integration differs from upstream in both C and LL. | Isolate precision vs quadrature effects. Do not blindly widen filters or light PDFs to FP64. |
| 2 | [LL sphere/cylinder][llshape] | Transforms to object space in FP32, then solves roots in FP64 — unlike upstream interval arithmetic. | Compare hit/miss and root selection at tangents, large coordinates, non-uniform transforms, and `tMax` boundaries. |
| 3 | [LL color temp][llfilm] / [C HALF][cfilm] | LL packs temperatures in 0.1 K steps. C also clamps negative values before HALF conversion. | Input/output boundaries differ from upstream; magnitude on typical scenes was unmeasured. |

Priority indicates **verification order**, not a verdict that every difference is a bug or the cause of existing scene error.

<a id="scope"></a>
## 2. Reading Guide and Build Conditions

`16/32/64` denote IEEE 754 binary floating-point bit widths. `A32` and `A64` denote FP32 and FP64 atomic accumulation, `32×4` four FP32 lanes, and `32→64` widening a **result** computed in FP32. `U8` is an unsigned 8-bit integer; `—` means no corresponding data in that shared path. Numbers denote operation widths, not error magnitude or accuracy rank.

- Baseline C and LL in these tables are `bf494f5`. **Base → patch** refers to that commit and a separate **uncommitted film patch** preserved at audit time; contrast with the final fixes in [Fix Results](#current). Patch-only symbols such as LL's shared accumulator name do not exist in the baseline commit.
- Scope covers CPU paths and CPU Wavefront. GPU shaders, drivers, system math library internals, and final JIT/linker instructions are out of scope. Identical types do not imply identical instructions or ULPs.
- `FP16/32/64` have 11/24/53 significand bits, with spacing just above `1` of `2⁻¹⁰`, `2⁻²³`, and `2⁻⁵²`. Precision already lost in FP32 cannot be recovered by storing the result in FP64.

| Implementation | Default type & options | Settings/representations affecting operation order |
|---|---|---|
| [v4][vbuild] | [`Float`][vtype] is `float`. `PBRT_FLOAT_AS_DOUBLE=ON` is optional. | `-ffp-contract=off` on GCC and Clang ≥14. Explicit `FMA`, compensated dot products, and interval math are separate. |
| [v4o][obuild] | Same alias and option. | Always `-ffp-contract=off` on GCC and Clang ≥14. Auto/generate/use PGO enables `PBRT_CONSERVATIVE_FP` to select conservative geometry, lighting, and 2D FLIP kernels. **Does not imply macro-selected algorithms are identical.** |
| [C#][sbuild] | `Float = System.Single`; `System.Double` when `PbrtFloatAsDouble=true`. | Default spectrum is `Vector128<float>`. Check whether `Vector256<double>` sits inside `#if PBRT_FLOAT_AS_DOUBLE`. [Explicit SIMD FMA][sspec] paths also exist. |
| [C][cbuild] | Default [`Float = f32`][ctypes]. `FLOAT_AS_DOUBLE=1` (`-DPBRT_FLOAT_AS_DOUBLE`) selects `Float = f64` (`build-double/`, Zero-CRT, `PGO=0` default). | Do not treat `-fno-math-errno` / `-fno-trapping-math` as `-ffast-math`. `ISS-62` enables global `-ffp-contract=off`, disabling implicit contraction and using only explicit `cf_fma`. FP64 mode passed 15/15 suites and 5 CLI checks (including `check_parity_cli.py` 104/104), matched `v4o/build-double/pbrt` to 4–8 digits on BDPT/MLT/AO, and confirmed 256 spp convergence on medium/glass/coated scenes (codec, EXR, NanoVDB, and embedded LUT boundaries remain fixed `f32`). |
| [LL][llabi] | Per-op LLVM `float`, `double`, `half`, `<4 x float>`, etc. | `contract` allows contraction; `nsz` allows ignoring zero sign. `llvm.fma` differs from `llvm.fmuladd` (optional contraction). A 16-hex-digit `float 0x…` literal is not evidence of FP64 arithmetic. |

<a id="film"></a>
## 3. Film: Sample → Accumulation → Normalization → File

### 3.1 Actual Pixel Storage Formats

| Stage | v4 | v4o | C# | C base → patch | LL base → patch |
|---|---|---|---|---|---|
| Sensor RGB, filter weight input | 32 | 32 | 32 | 32 | 32 |
| Regular RGB `weight × rgb` **product itself** | 32 | 32 | 32 | **64** | 32¹ |
| RGB sum / weight sum | 64 / 64 | 64 / 64 | 64 / 64 | A64 / A64² | **32 / 32 → 64 / 64** |
| RGB splat `wt × rgb` | 32 | 32 | 32 | 32 | 32¹ |
| RGB splat sum | A64 | A64 | A64 | **A32 → A64** | **A32 → A64** |
| GBuffer RGB, weight, surface weight, albedo sums | 64 | 64 | 64 | 64 | — No separate accum array confirmed |
| GBuffer position, normal, UV, depth-derivative sums | 32 | 32 | 32 | 32 | — |
| GBuffer variance mean & M2 state | 32 | 32 | 32 | **64** | — |
| GBuffer RGB splat | A64 | A64 | A64 | A32 → A64 | — |
| Spectral RGB sum/weight & wavelength-bucket sum/weight | 64 | 64 | 64 | A64 | — |
| Spectral RGB splat & bucket splat | A64 | A64 | A64 | A32 → A64 | — |
| Regular film output linear RGB | 32 | 32 | 32 | 32 | 32 |
| Default EXR / `"bool savefp16" false` | 16 / 32 | 16 / 32 | 16 / 32 | 16 / 32 | 16 / 32 |

¹ Baseline LL regular accumulation may use `llvm.fmuladd.v4f32`. Baseline splats pre-scale sensor values by the inverse filter integral. The patched regular accumulator multiplies in FP32, then uses `fpext` and `fadd double`.

² C stores FP64 bits in atomic `u64` fields for regular RGB pixels. Dedicated tiled fast paths in [Path][cpath] and [Wavefront][cwave] merge **local FP64 sums** into pixels. Having atomic pixel field types does not mean every sample performs an atomic add.

| Source | Symbols to inspect |
|---|---|
| [v4 film.h][vfilm], [film.cpp][vfilmc], [parallel.h][vpar] | `RGBFilm::AddSample`, `GetPixelRGB`, each `Pixel`, `AddSplat`, `AtomicDouble::Add`; distinguish GBuffer RGB sums from `VarianceEstimator<Float>`. |
| [v4o film.h][ofilm], [film.cpp][ofilmc], [parallel.h][opar] | Same storage widths. `AtomicDouble` performs adds in `double`. |
| [C# Film.cs][sfilm], [Parallel.cs][spar] | `Double3`, `AtomicDouble3`, `VarianceEstimator3`, `bucketSums`, `weightSums`, `bucketSplats`. `AtomicDouble.Add` bit-converts, adds, and calls `CompareExchange`. |
| [C film_camera.h][cfilmh], [film_camera.c][cfilm] | `PbrtRGBPixel`, `PbrtGBufferPixel`, `PbrtSpectralPixel`, `PbrtVarianceEst`, `pbrt_film_add_sample`, `pbrt_film_add_splat`, `pbrt_film_get_pixel_rgb`, `pbrt_film_write_image`. |
| [LL film_camera.ll][llfilm], [parser.ll][llparse], [scene.ll][llscene] | `PbrtFilm` field 9 is RGBW, field 10 is splat. `do_film` sets kind bits. `pbrt_film_to_image` creates 3-channel FP32 via `lml_img_init(..., 3, 2, 0)`. `pbrt_scene_write_film` invokes `pack_film_half` only when needed. |

### 3.2 Rounding Points vs Storage Width

Simplified single-channel formula for upstream's regular RGB film. `F` and `D` denote rounding to FP32 and FP64, respectively, assuming sensor conversion and `maxcomponentvalue` clamping have already completed.

```text
S = D(S + D(F(weight * rgb)))             W = D(W + D(weight))
P = D(P + D(F(filterWeight * splatRGB)))  # Atomic per-pixel, per-channel update
C = F(S)                                  w = F(W)
if w != 0: C = F(C / w)
C = F(D(C) + D(D(splatScale) * P) / D(filterIntegral))
# Followed by sensor -> output RGB matrix. HALF rounding happens after that.
```

| Item | `bf494f5` | Separate FP64 patch | Remaining difference |
|---|---|---|---|
| C regular sample | Accumulates `D(weight) × D(rgb)` in 64 | Same | Upstream widens `F(weight × rgb)`. C's extra precision does not imply bitwise parity with upstream. |
| C read | `F(S) × F(1 / W)`; splat factor/sum also 32 | `F(S) / F(W)`, splat summed in 64 then narrowed to 32 | Applies when `W != 0`. Auxiliary GBuffer channels have a separate normalization path. |
| LL regular sum | Tile registers and pixels both 32 | `pbrt_film_accum_sample`: 32 mul → 64 add. Tiles and pixels both 64 | Merging BDPT tile sums into existing pixels can differ from simple per-sample addition. |
| LL splat | Pre-multiplies each contribution by `1 / filterIntegral`, accumulates in 32 | `atomicrmw fadd double` in `film_add_splat_channel`; divides in 64 and adds to RGB in `film_to_img_rows` | [BDPT][llbdpt], [LightPath][llao], and [MLT][llmlt] call `pbrt_film_scale_splats` before output, so that path does not re-multiply during write. |
| LL regular film memory | 16 B RGBW/pixel + optional 12 B splat | 32 B + optional 24 B splat | Pixel-array element size only; not measured RSS or wall time. |

### 3.3 EXR, Other Outputs, and Edge Values

| Check | Upstream / v4o / C# | C | LL |
|---|---|---|---|
| When HALF happens | `GetImage` selects `Half` / `Float` image format from `writeFP16` | Regular RGB uses FP32 staging; EXR encoder converts to HALF | Packs staging RGB to HALF only when resolved format (including `--outfile`) is EXR |
| RGB HALF range | Clamps upper bound to `65504` in film | `clamp_fp16_if_needed` clamps to **±65504** | Clamps positive upper bound only via `fcmp ogt` |
| Negative `-70000` | Upper-bound clamp alone does not prevent negative HALF overflow | Clamped to `-65504` | Can overflow negatively |
| Non-EXR / tools | Film may already be HALF, so final extension alone cannot determine precision | Separates EXR-specific clamp from general image codecs | Film EXR option is not a global default for `imgtool` or general image I/O |

Sources: [v4 RGBFilm::GetImage][vfilmc] and [Image::SetChannel][vimageh], [v4 Half][vfloat], [v4o][ofilmc], [C#][sfilm], [C film][cfilm], [types][ctypes], and [EXR][cexr], [LL shared save][llscene] and [extensions/encoder][llimage]. Judge file format by **channel types and decoded pixels**, not metadata alone. Some write paths substitute NaNs, so files alone cannot prove all internal values were finite.

<a id="sensor"></a>
## 4. Sensor, Spectral Math, and Color Spaces

| Item | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Wavelength / PDF / radiance bundle | 32×4 | 32×4 | 32×4 | 32×4 | 32×4 |
| Positive wavelength to integer nm LUT | `lround` | `lround` or equivalent SIMD | `floor` and fractional part ≥0.5 | `c_rintf` (**current rounding mode**) | Sensor LUT uses `floor(F(λ+0.5))` |
| Sensor response | `SafeDiv` → 4-term mean → exposure | Upstream formula in conservative mode; optional SSE path | Two `Vector128<float>` pairs summed, then `imagingRatio/4` | 32 sequential sum, final `0.25f × imaging_ratio` | 32 SIMD `fmuladd` chain, `0.25` and exposure mul |
| Custom sensor calibration | `Float` color tables & least squares | Same family | `Float[,]` | Sample projection & normal equations in 64 | `film_compute_named_sensor_xyz_mat` 64 sum / matrix |
| Color temperature input | 32 K value | 32 | 32 | 32 | Packed into 23 bits at **0.1 K** steps, unpacked to 32 on read |
| Blackbody spectrum | `Float` with `FastExp` | `Float` family | `Float` with `FastExp` | Planck main terms & exp in 64 → 32 | `pbrt_blackbody`: 64 with `lml_exp` → 32 |
| Output color space | Sensor→output matrix for selected RGB space | Same structure | Same structure | `film->colorspace` | `film_compute_out_rgb_from_sensor` references `pbrt_colorspace_srgb()`; parity for arbitrary output spaces unverified |

Differences at `0.5 nm` boundaries change **which table row is picked**, not just the last bit of a sum. The comparison above applies to positive visible wavelengths. Testing `500.5` and `501.5` together exposes exact-tie differences.

Sources: [v4 spectrum.h][vspec] `NSpectrumSamples`, `Blackbody`, `DenselySampledSpectrum::Sample`, [v4 sensor][vfilm], [v4o spectrum][ospec] and [sensor][ofilm], [C# ComputeOffsets][sspec] and [ToSensorRGB][sfilm], [C `c_rintf`][cmath], [spectrum][cspec], and [whitebalance][cscene], [LL LUT & blackbody][llspec] and [film sensor setup][llfilm].

<a id="geometry"></a>
## 5. Transforms, Geometry, Accelerators, and Cameras

Interval arithmetic tracks error bounds with two endpoints; it is not the same method as solving roots in FP64. Likewise, error-compensated dot products track residual fractional parts separately and differ from plain FP32 summation.

| Target | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Ray origin/dir, point/normal/UV, default transform storage | 32 | 32 | 32 | 32 | 32 |
| 4×4 matrix multiply | Compensated 32 `InnerProduct` | Compensated 32 | `Float` dot | **64 intermediate sum → 32** | `lml_mat4_mul` 32 vector mul / `fmuladd` |
| 4×4 matrix inverse | 32 cofactors & compensated dot | Same family | Same family | 64 Gauss–Jordan → 32 | `mat_invert` 64 pivot/elimination → 32 |
| Triangle edges | 32 diff-of-products, 64 fallback if 0 | 32, separate path for singular lanes | 32, 64 if 0 | 32, 64 if 0 | 32, scalar/Tri8 64 fallback |
| Sphere | 32 interval arithmetic | Conservative: interval. Non-conservative: 64 fast path + interval recheck | 64 fast path + interval recheck even in default 32 build | 64 fast path + 32 interval recheck | Object space 32 → coeffs/roots 64 → result 32 |
| Cylinder | 32 interval | 32 interval | 32 interval | 32 interval | Object space 32 → coeffs/roots 64 → result 32 |
| Bilinear patch | `Float` quadratic | `Float` family | `Float` quadratic | `pbrt_quadratic_f32` | 64 intermediate in ray space, 32 result |
| BVH child bounds | 32 bounds on standard CPU nodes | 64 helper math in MBVH8, outward U8 quantization | Same purpose in MBVH8 | Same purpose in CWBVH8 | `quantize_axis` 64 helper math, U8 |
| Default format for lens/focus/ray differentials | `Float` | `Float` | `Float` | `f32` | `float` |
| Filter value / integral **return** | 32 | 32 | 32 | 32 | 32 |
| Lanczos integral **computation** | 64×64 stratified samples, 32 sum | Upstream family | 64×64 stratified samples, 32 sum | 4096 midpoints per axis, 32 eval / 64 sum | 64 midpoints on positive half-axis, 32 sum via symmetry |

- **Distinguish bound quantization from vertex storage.** Compressed BVHs widen bounds conservatively so candidates are not missed. U8 here does not mean vertex coordinates or intersection results are quantized to 8 bits, nor does it apply to every selectable accelerator.
- **Sphere example:** LL `sphere_basic_intersect` widens the transformed 32-bit origin and direction. C `sphere_basic_intersect_fast` widens the matrix entries and inputs so the transform itself is also computed in 64-bit. Calling both "FP64 sphere intersection" obscures this difference.
- **Filter example:** Lanczos integrates the same function over different sample points. Because the filter integral also normalizes splats, do not misclassify this difference as film-accumulation error.

| Source | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Dot / inverse | [math.h][vmath] | [math.h][omath] | [SquareMatrix][smatrix] | [vecmath.h][cmathvec] | [Shims][llmat] → [matrix.ll][xmat] |
| Geometry | [shapes.h][vshape] · [edges][vedge] | [sphere][oshape] · [edges][oedge] | [Shapes][sshape] | [shapes.c][cshape] | [Core][llshape] · [Patch][llextshape] · [Curves][llcurve] |
| BVH | [aggregates][vagg] | [MBVH8][oagg] | [MBVH8][sagg] | [bvh.c][cbvh] | [bvh.ll][llbvh] `tri8_dbl_cold` |
| Camera / filter | [lens][vcam] · [filter][vfilter] | [lens][ocam] · [filter][ofilter] | [lens][scam] · [filter][sfilter] | [film_camera.c][cfilm] | [Filter/ray][llfilm] · [Realistic lens][lllens] |

<a id="sampling"></a>
## 6. RNG, Distributions, Light Selection, and MIS

`PDF` is a continuous probability density, `PMF` a discrete probability mass, and `CDF` a cumulative distribution. Even if sums use a wider type, two adjacent CDF elements rounding to the same FP32 value can collapse that bin. Compare sample generation and PDF evaluation **against the same distribution**.

| Item | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Sobol direction numbers / sample return | 32-bit int → 32 | Same family | Same family | Same family | 32-bit int → 32, 8-wide parallel path available |
| Halton | Integer digits, 32 scale | 32 result | 32 result | `u64` reversed digits, 32 scale | Some general/Owen radical inverse helpers 64 → 32; `pbrt_sampler_get_1d` scrambled fast path uses 32 scale |
| PiecewiseConstant 1D | 32 accum / CDF | 32 | 32 | 32, precomputed intervals | `lml_pc1d_init`: 32, precomputed intervals |
| Environment map 2D | Conditional/marginal 1D CDF 32 | 32 family | 32 family | `pbrt_pc2d_init`: 32 family | `pc2d_cdf_rows`: 64 sum/norm → 32 CDF/PDF. Separate alias path also exists |
| General AliasTable normalization | 64 sum from `0.` → `Float sum` → 32 div | Same | 64 sum → 32 sum → 32 div | Divide by 64 sum, store 32 | `alias_build_from_prob` 2D working prob/scale in 64. Does not imply all light PMFs are 64 |
| Direct-light `PowerHeuristic` | 32, returns 1 if numerator² is Inf | Same | Same | Same + returns 0 if denominator ≤ 0 | Local 32 in Path and 64 → 32 material helper **differ** |
| BDPT strategy MIS | `Float ri, sumRi` | 32 | 32 | `f32 ri, sum_ri` | `bdpt_mis_weight`: 32 |
| MLT bootstrap | 32 weights → 64 sum → 32 `b` | Same | Same | Same width | Same width |
| Portal infinite light | Window-conditional dist, 64 summed-area table | Same family | Same family | `PbrtSummedAreaTable` 64, PDF 32 | Samples two portal-face coords directly and computes 32 PDF as `dist² / (area × cos)` |

**Numerically significant divergences**

1. The local `power_heuristic` in [general LL Path][llpath] performs `f²`, `g²`, sum, and divide all in 32-bit. Checking only `sum <= 0` can diverge from upstream when the numerator square overflows. By contrast, [some layered materials in LL][llbxdf] call the [pinned LML function][xsampling] via a [shared wrapper][llsample], which widens both PDFs to 64-bit, returns the ratio in 32-bit, and applies a separate rule if both squares are Inf. Do not conflate the two implementations.
2. `wf_stage_eval_miss` in [Wavefront][llwave] uses the mean of the weighted spectrum `r_u + r_l × pdf` as its denominator; Path's squared-PDF rule does not apply directly there. **BDPT** likewise accumulates forward/reverse PDF ratios across path vertices, separate from Path's quadratic heuristic.
3. For MLT, upstream computes `Float(maxDepth+1) / bootstrapWeights.size()` before multiplying into the 64-bit sum. [C][cbdpt] and [LL][llmlt] divide the sum by `nBootstrap` in 64-bit and narrow to 32-bit. Though algebraically identical, the rounding point differs.
4. [Upstream portal][vlight] and [LL portal][lllights] use different sampling distributions. Upstream's `distribution.Sample` / `distribution.PDF` and LL's `s_portal` / `p_portal` were checked as matched pairs. That alone does not imply bias; compare `SampleLi`/`PDF_Li` consistency and confidence intervals at sufficient sample counts.

| Source | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Sequences / samplers | [lowdiscrepancy][vseq] | [lowdiscrepancy][oseq] | [Samplers][ssampler] | [sampling.c][csample] | [Callers][llfilm] → [Sequences][xseq] |
| PDF / CDF / Alias | [sampling.h][vsample] · [cpp][vsamplec] | [Header][osample] · [cpp][osamplec] | [MIS][ssample] · [Distributions][sdist] | [MIS][csampleh] · [Distributions][csample] | [lights.ll][lllights] · [sampling.ll][xsampling] |
| Lights / portals | [lights.cpp][vlight] | [lights.cpp][olight] | [Lights][slight] | [lights.c][clight] | [lights.ll][lllights] |
| Path / BDPT / MLT | [integrators][vint] | [integrators][oint] | [Path][sint] · [BDPT/MLT][sbdpt] | [Path][cpath] · [BDPT/MLT][cbdpt] | [Path][llpath] · [BDPT][llbdpt] · [MLT][llmlt] |

<a id="transport"></a>
## 7. Integrators, Scattering, Volumes, and Photon Accumulation

| Target | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Path `beta`, `L`, BSDF values | 32×4 | 32×4 | 32×4 | 32×4 | 32×4 |
| Directions, roughness, IOR, scalar PDF | 32 | 32 | 32 | 32 | 32 |
| BSSRDF beam-diffusion table build | `Float` | `Float` | `Float` | Main single/multiple scattering sums 64, return 32 | `bss_beam_diffusion_*_fast` 64, table store 32 |
| Medium density, phase function, DDA step, majorant | 32 | 32 | 32 | 32 | 32 |
| SPPM per-iteration photon flux `Phi` | **A32** | **A32** | **A32** | **A32** | **A32** |
| SPPM `Ld`, `tau`, radius, effective photon count | 32 | 32 | 32 | 32 | 32 |
| SPPM final estimate | `RGB` 32 | 32 | 32 | 64 denom & `lr/lg/lb`, RGB output 32 | 64 denom, reciprocal narrowed to 32 for 32 estimate; 64 film store in patch follows |

- **Path / VolPath / AO / Wavefront:** Ray/path state is separate from the film. Wavefront in [upstream][vwf], [v4o][owf], and [C#][swf] routes through film `AddSample`. For C and LL, also inspect direct buffer writes in [C's dedicated sum][cwave] and [LL Path][llpath], [VolPath][llvol], [AO][llao], and [Wavefront][llwave].
- **SPPM:** Per-iteration `Phi` is **internal estimator state** feeding the next iteration's `tau`. Upstream also uses `AtomicFloat`. Do not equate it with `RGBFilm::rgbSplat` or classify it as a missed FP64 upgrade. Photon count `m` is an integer; effective photon count `n` is floating-point.
- **Media:** Valid sample range and exp/log implementations are distinct from bit width. For example, LL uses upper bound `1−2⁻²⁴` in [distance sampler][llsample] → `lml_sample_exponential_with_inv_rate`. Lowering that cap arbitrarily alters the distribution tail.

| Source | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Scattering / beam diffusion | [BxDF][vbxdf] · [Diffusion][vbss] | [BxDF][obxdf] · [Diffusion][obss] | [BxDF][sbxdf] · [Diffusion][sbss] | [BxDF][cbxdf] · [Diffusion][cbss] | [BxDF][llbxdf] · [Diffusion][llbss] |
| Media | [media.h][vmedia] | [media.h][omedia] | [Media.cs][smedia] | [media.h][cmedia] | [media.ll][llmedia] |
| SPPM | [SPPMPixel][vint] | [SPPMPixel][oint] | [Phi0/1/2][ssppm] | [SPPMPhotonAcc][csppm] | [SPPMPhotonAcc][llsppm] |

<a id="io"></a>
## 8. Textures, Images, and Input Data

| Item | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| General decimal numbers in scenes | Default `StringToFloat` | Fast path and `StringToFloat` | `Float` result of `StringToFloatUtf8` | `pbrt_lex_parse_f64` then cast to 32 | Both 64-bit parse → `fptrunc` and `lml_parse_f32` paths coexist |
| MIP pyramid downsampling | Linear 32 | Linear 32 | Linear 32 | Linear 32 | Linear 32 levels; 2×2 downsample sum is 64 → 32 |
| Stored levels | Source U8 / 16 / 32 | Source-matching | Source-matching | `PBRT_MIP_U8/F16/F32` | U8 re-encoded on completion; see path distinction below for HALF |
| EWA weighted sum & weight sum | 32 | 32 | 32 | 32 | 64-bit accumulation path, 32-bit result |
| Volume files | NanoVDB `grid<float>()` density | float grid | `NanoVDBFloatGrid` | Branch that reads double tree values and casts to 32 | External grid bounds `double` → 32, sample return 32 |
| Final EXR and textures | Independent of film format | Same | Same | Same | Same |

1. Seeing a `double` **return type** in the parser does not mean decimal inputs are always parsed in 64-bit. Under default settings, [v4][vparser] and [v4o][oparser] pick `StringToFloat` as the general converter for numbers with fractional parts. [C#][sparser] also has a path that goes through `Float`. [C][clex] and [LL][lllex] vary by token kind and fast path. Even when 64-bit coordinates in a file are parsed by [C PLY][cply] or [LL PLY][xply], the final vertex coordinates are not necessarily 64-bit.
2. Upstream `Image::GeneratePyramid` distinguishes the **stored level** (in the source format) from the linear FP32 data used for the next downsample step. [C][ctex] also feeds pre-quantized data to the next level. The [LL wrapper][llimage] passes flag 3 to mipmap initialization. In pinned [resize.ll][xresize], U8 and non-power-of-two resolutions go through a separate preparation and re-encoding path. HALF inputs whose width and height are already powers of two enter the linear 32-bit path in [mipmap.ll][xmip] directly. **Not every HALF texture is filtered in HALF.**
3. LL's `ewa_add` widens 32-bit samples to accumulate a 64-bit weighted sum. This does **not** mean the entire texture lookup is FP64. Derivatives, LOD, return format, and the full filter support must be inspected separately. Do not confuse sRGB decoding differences on U8 color textures with floating-point precision errors.

| Source | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Image / EWA | [Pyramid][vimage] · [EWA][vmip] | [Pyramid][oimage] · [EWA][omip] | [Image][simage] · [MIPMap][smip] | [texture.c][ctex] | [Wrapper][llimage] · [EWA][xmip] |
| Volume files | [media.cpp][vmediac] | [media.cpp][omediac] | [NanoVDB][snv] | [nanovdb.c][cnv] | [Shims][llnv] · [Impl][xnv] |

### 8.1 Comparison Tool Precision

Paths used when `imgtool diff` computes standard MAE, MSE, and MRSE. FLIP's color-space transforms and perceptual filters are separate computations, so this table does not apply to them.

| Item | [v4][vmae] | [v4o][omae] | [C#][smae] | [C][cmae] | [LL][llmae] · [Pinned lib][xmae] |
|---|---|---|---|---|---|
| Channel diff, square, sum | 64 | 64 | 64 | 64 | 64 |
| Returned mean | Per-channel 32 | Per-channel 32 | Per-channel 32 | `f64` mean | `float` mean |

Do not judge bitwise equality from printed decimal digits or matching MAE alone. For instance, oppositely signed zeros compare equal numerically but differ bitwise. Count **bitwise mismatches** and **numerical mismatches** on decoded channels separately, and tally non-finite values before computing any mean.

<a id="examples"></a>
## 9. Parallel Reproducibility and Numerical Examples

### 9.1 Places Where Ordering Can Vary at the Same Seed

| Stage | Shared state | Values to separate or record |
|---|---|---|
| Per-tile camera samples | Tiles usually own disjoint pixels; Wavefront and batched processing may group work differently. | Verify matching samples, order, and batch width. Separate regular RGBW from splats. |
| BDPT `t=1`, LightPath, MLT | Different paths contribute to the same film pixel. | Compare the multiset of `(pixel, added value bits)` per channel and the actual addition order. [v4][vint] · [C][cbdpt] · [LL][llbdpt] |
| SPPM | Multiple photons add `Phi` to the same visible point. | Compare photon count, flux sum, and the next iteration's `tau` separately. |
| Displaced vertex normals | Per-face sums in [v4][vmesh] and [C][cply] are serial. [C#][smesh] splits large meshes by vertex range. [v4o][omesh] uses atomic adds in non-conservative mode when triangles ≥16,384 and multithreaded. [LL][llextshape] requests parallel dispatch at ≥32,768 triangles and uses `atomicrmw fadd float` when work is actually split. | Separately compare pre-raytracing accumulated normals on shared vertices, normalized normals, and final displaced positions. Parallel normalization alone does not change summation order. |

Atomic updates prevent lost additions but do not fix summation order. Even though FP64 reduces rounding sensitivity, it does **not guarantee determinism**. Conversely, identical HALF output files do not prove the internal FP32/FP64 values matched.

### 9.2 Minimal Boundary Cases

The following numerical examples isolate individual operations under IEEE round-to-nearest-even. They are not measurements of actual compiler contraction, occurrence frequency in scenes, or rendered image error magnitude.

| Target | Input | Expected difference |
|---|---|---|
| Weighted product promotion | `S=−1`, `weight=1+2⁻²³`, `rgb=1−2⁻²³` | Widening the 32-bit product gives `0`. Promoting to 64-bit before multiplying gives `−2⁻⁴⁶`. |
| Tiny splat preservation | Add `2⁻²⁸` to `1`, then `−1` | FP32 accumulation yields `0`; FP64 yields `2⁻²⁸`. Narrowing before the last two terms cancel discards the residual. |
| FP64 sum ordering | `(1+2⁻⁵⁴)−1` vs `(1−1)+2⁻⁵⁴` | `0` vs `2⁻⁵⁴`. All inputs are exactly representable in FP32. |
| LUT tie | Positive `500.5`, `501.5` nm | Upstream: `501, 502`; C sensor default round-to-nearest-even: `500, 502`. |
| Color temperature storage | `6500.04 K` | Read as FP32 ≈ `6500.040039 K`; after LL's 0.1 K packing: `6500 K`. |
| Direct-light MIS | `nf=ng=1`, `f=2⁶⁴`, `g=1` | `f` is finite, yet `F(f²)` is Inf. Upstream returns `1`; LL Path's local formula can produce `Inf/Inf` = NaN. |
| Direct-light MIS singularity | `f=g=0` | Upstream formula is `0/0`. C and LL Path return `0`. Distinguish from paths that require positive PDFs before calling. |
| Storage quantization | `1`, `1+2⁻¹²` | Distinct in FP32, both round to `1` in HALF. |

<a id="checks"></a>
## 10. Verification Plan at Audit Time (see [Validation Scope](#validation) for executed results)

| Step | Item to isolate | Comparison conditions & criteria |
|---|---|---|
| 1 | Formula unit checks | On the boundary inputs above, isolate multiply, accumulate, normalize, matrix apply, and pre-/post-store steps. Flag any NaN/Inf on normal inputs immediately. |
| 2 | Film reproducibility | Test path tracing and BDPT separately, isolating single-threaded references from fixed multithreaded repeats. Keep seed, spp, resolution, filter, assets, and compile flags identical. Compare pre-rounding RGBW and splat buffers in addition to `savefp16=false` outputs. |
| 3 | Output semantics | Verify channel names, counts, and data types for `rgb`, `gbuffer`, and `spectral`, plus `savefp16` default/true/false. Isolate negative values, the 65504 boundary, PFM, and non-sRGB color spaces. |
| 4 | Geometry / textures | Check hit ID, distance, and normal at edges, tangents, shared vertices, large translations, and non-uniform transforms. Separate U8/HALF/FLOAT, power-of-two vs non-power-of-two, mip levels, and EWA weighted sums. |
| 5 | Probability / convergence | Verify CDF monotonicity, small positive bins, sample-to-PDF consistency, and portal/volume tails. Judge differing distributions using mean, variance, and confidence intervals across multiple seeds and increasing spp. |
| 6 | Cost | Only after correctness passes, measure wall time, render time, and peak RSS across matching configurations. Do not mix PGO/non-PGO or single-/multithreaded runs. |

<a id="inventory"></a>
## 11. Audit Scope and Limitations

| Static search target | File count | Primary areas directly compared |
|---|---:|---|
| `v4/src/pbrt` | 151 | Reference types, operation order, film, geometry, integrators, sampling, images |
| `v4o/src/pbrt` | 153 | Diffs vs upstream, conservative mode, SIMD, accelerators, film |
| `cs/src/Pbrt` | 106 | Aliases, conditional compilation, atomic accumulation, sensor, intersections, sampling, textures |
| `c/src` | 56 | Explicit promotions, atomic bit storage, tiled fast paths, color transforms, I/O |
| `ll/lib` | 42 | IR types, vectors, casts, summation order, external library calls |
| **Total** | **508** | **Type-search scope only; not proof of equivalence across all functions or build combinations.** |

- Searched `.c`, `.h`, `.cpp`, `.cs`, and `.ll` files in the tracked reference trees. The counts exclude tests and top-level `cmd/`, `apps/`, and `gpu/`, while including data tables and support code. Separately inspected build files, the `imgtool` CLI, and external dependencies are excluded from this total.
- Located candidates via `double`, `f64`, `Half`, `Atomic*`, `fpext`, `fptrunc`, etc., and traced major paths along **call site → operation → storage → reuse**. Type-name frequency was not used to judge accuracy or cost.
- LL's external implementation was checked against the `lml-ext` revision pinned in the [renderer lockfile][lock], not the latest branch. Code links point to the audited commits; descriptions of uncommitted patches are called out separately.
- This audit does not guarantee ULP bounds for all transcendentals, all file codecs/compression modes, machine-code-level contraction or denormal handling, GPU behavior, or determinism for arbitrary inputs. **Render times, RSS, and per-scene diffs were not re-measured in this document.**

<!-- Pinned sources -->

[ref]: https://github.com/csjune/pbrt-v4/tree/5345b6198f5a96432e00ef7a10296702a18725b5
[cbdpt]: ../c/src/integrators/bdpt.c
[cbss]: ../c/src/core/bssrdf.c
[cbuild]: ../c/Makefile
[cbvh]: ../c/src/geo/bvh.c
[cbxdf]: ../c/src/core/bxdf.c
[cexr]: ../c/src/codec/img_exr.c
[cfilm]: ../c/src/core/film_camera.c
[cfilmh]: ../c/src/core/film_camera.h
[clex]: ../c/src/scene/lexer.c
[clight]: ../c/src/geo/lights.c
[cmae]: ../c/src/apps/imgtool_main.c
[cmath]: ../c/src/sys/math.h
[cmathvec]: ../c/src/core/vecmath.h
[cmedia]: ../c/src/geo/media.h
[cnv]: ../c/src/codec/nanovdb.c
[cpath]: ../c/src/integrators/path.c
[cply]: ../c/src/codec/ply.c
[csample]: ../c/src/core/sampling.c
[csampleh]: ../c/src/core/sampling.h
[cscene]: ../c/src/scene/scene.c
[cshape]: ../c/src/geo/shapes.c
[cspec]: ../c/src/core/spectrum.c
[csppm]: ../c/src/integrators/sppm.c
[ctex]: ../c/src/core/texture.c
[ctypes]: ../c/src/sys/types.h
[cwave]: ../c/src/integrators/wavefront.c
[llabi]: ../ll/docs/ABI.md
[llao]: ../ll/lib/integrators/ao_simple.ll
[llbdpt]: ../ll/lib/integrators/bdpt.ll
[llbss]: ../ll/lib/core/bssrdf.ll
[llbvh]: ../ll/lib/core/bvh.ll
[llbxdf]: ../ll/lib/core/bxdf.ll
[llcurve]: ../ll/lib/core/curves.ll
[llextshape]: ../ll/lib/core/shapes_ext.ll
[llfilm]: ../ll/lib/core/film_camera.ll
[llimage]: ../ll/lib/io/image.ll
[lllens]: ../ll/lib/core/realistic_cam.ll
[lllex]: ../ll/lib/scene/lexer.ll
[lllights]: ../ll/lib/core/lights.ll
[llmae]: ../ll/apps/imgtool/img_ops.ll
[llmat]: ../ll/lib/math/linalg_shims.ll
[llmedia]: ../ll/lib/core/media.ll
[llmlt]: ../ll/lib/integrators/mlt.ll
[llnv]: ../ll/lib/io/nanovdb.ll
[llparse]: ../ll/lib/scene/parser.ll
[llpath]: ../ll/lib/integrators/path.ll
[llsample]: ../ll/lib/math/sampling.ll
[llscene]: ../ll/lib/scene/scene.ll
[llshape]: ../ll/lib/core/shapes.ll
[llspec]: ../ll/lib/math/spectrum.ll
[llsppm]: ../ll/lib/integrators/sppm.ll
[llvol]: ../ll/lib/integrators/volpath.ll
[llwave]: ../ll/lib/integrators/wavefront.ll
[lock]: ../ll/lml.lock
[oagg]: ../v4o/src/pbrt/cpu/aggregates.cpp
[obss]: ../v4o/src/pbrt/bssrdf.cpp
[obuild]: ../v4o/CMakeLists.txt
[obxdf]: ../v4o/src/pbrt/bxdfs.h
[ocam]: ../v4o/src/pbrt/cameras.cpp
[oedge]: ../v4o/src/pbrt/shapes.cpp
[ofilm]: ../v4o/src/pbrt/film.h
[ofilmc]: ../v4o/src/pbrt/film.cpp
[ofilter]: ../v4o/src/pbrt/filters.cpp
[oimage]: ../v4o/src/pbrt/util/image.cpp
[oint]: ../v4o/src/pbrt/cpu/integrators.cpp
[olight]: ../v4o/src/pbrt/lights.cpp
[omae]: ../v4o/src/pbrt/util/image.cpp
[omath]: ../v4o/src/pbrt/util/math.h
[omedia]: ../v4o/src/pbrt/media.h
[omediac]: ../v4o/src/pbrt/media.cpp
[omesh]: ../v4o/src/pbrt/util/mesh.cpp
[omip]: ../v4o/src/pbrt/util/mipmap.cpp
[opar]: ../v4o/src/pbrt/util/parallel.h
[oparser]: ../v4o/src/pbrt/parser.cpp
[osample]: ../v4o/src/pbrt/util/sampling.h
[osamplec]: ../v4o/src/pbrt/util/sampling.cpp
[oseq]: ../v4o/src/pbrt/util/lowdiscrepancy.h
[oshape]: ../v4o/src/pbrt/shapes.h
[ospec]: ../v4o/src/pbrt/util/spectrum.h
[owf]: ../v4o/src/pbrt/wavefront/film.cpp
[sagg]: ../cs/src/Pbrt/Cpu/MBVH8.cs
[sbdpt]: ../cs/src/Pbrt/Cpu/Integrators.Bdpt.cs
[sbss]: ../cs/src/Pbrt/Bssrdf.cs
[sbuild]: ../cs/Directory.Build.props
[sbxdf]: ../cs/src/Pbrt/Bxdfs.cs
[scam]: ../cs/src/Pbrt/Cameras.cs
[sdist]: ../cs/src/Pbrt/Util/Sampling.Distributions.cs
[sfilm]: ../cs/src/Pbrt/Film.cs
[sfilter]: ../cs/src/Pbrt/Filters.cs
[simage]: ../cs/src/Pbrt/Util/Image.cs
[sint]: ../cs/src/Pbrt/Cpu/Integrators.cs
[slight]: ../cs/src/Pbrt/Lights.cs
[smae]: ../cs/src/Pbrt/Util/Image.cs
[smatrix]: ../cs/src/Pbrt/Util/SquareMatrix.cs
[smedia]: ../cs/src/Pbrt/Media.cs
[smesh]: ../cs/src/Pbrt/Util/Mesh.cs
[smip]: ../cs/src/Pbrt/Util/MIPMap.cs
[snv]: ../cs/src/Pbrt/Util/NanoVDB.cs
[spar]: ../cs/src/Pbrt/Util/Parallel.cs
[sparser]: ../cs/src/Pbrt/Parser.cs
[ssample]: ../cs/src/Pbrt/Util/Sampling.cs
[ssampler]: ../cs/src/Pbrt/Util/LowDiscrepancy.cs
[sshape]: ../cs/src/Pbrt/Shapes.cs
[sspec]: ../cs/src/Pbrt/Util/Spectrum.cs
[ssppm]: ../cs/src/Pbrt/Cpu/Integrators.Sppm.cs
[swf]: ../cs/src/Pbrt/Wavefront/CpuTiled.cs
[vagg]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/aggregates.cpp
[vbss]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bssrdf.cpp
[vbuild]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/CMakeLists.txt#L148
[vbxdf]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bxdfs.h
[vcam]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cameras.cpp
[vedge]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/shapes.cpp
[vfilm]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/film.h#L258
[vfilmc]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/film.cpp#L533
[vfilter]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/filters.cpp#L66
[vfloat]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/float.h#L412
[vimage]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.cpp#L313
[vimageh]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.h#L437
[vint]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/integrators.cpp
[vlight]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lights.cpp#L1227
[vmae]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.cpp#L553
[vmath]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/math.h
[vmedia]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/media.h
[vmediac]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/media.cpp
[vmesh]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/mesh.cpp#L477
[vmip]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/mipmap.cpp
[vpar]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/parallel.h#L180
[vparser]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/parser.cpp#L390
[vsample]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/sampling.h#L72
[vsamplec]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/sampling.cpp#L563
[vseq]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/lowdiscrepancy.h
[vshape]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/shapes.h
[vspec]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/spectrum.h#L44
[vtype]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/pbrt.h#L97
[vwf]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/wavefront/film.cpp#L34
[xmae]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/imgproc/img_ops.ll#L940
[xmat]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/linalg/matrix.ll#L116
[xmip]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/imgproc/mipmap.ll#L2743
[xnv]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/nanovdb/nanovdb.ll
[xply]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/ply/ply.ll
[xresize]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/imgproc/resize.ll#L411
[xsampling]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/sampling/sampling.ll#L86
[xseq]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/sampling/sequences.ll
