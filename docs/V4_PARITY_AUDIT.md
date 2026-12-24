# v4 Parity Audit Across the CPU Ports — Numeric Guards, Approximations, and Work Limits

> **Post-fix results:** [Restoration details, regression results, and remaining differences across the four ports](V4_PARITY_RESULTS.md). A/B/C IDs in this document reflect the pre-fix assessment. Line-number links into earlier source are pinned to that revision.

Baseline: `pbrt-ports 00d8d81`, [upstream v4 `5345b61`](https://github.com/csjune/pbrt-v4/tree/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt), Linux x86-64, default FP32 CPU. This is a snapshot at the time of investigation, **not a changelog of fixes**. Excludes the immediately preceding [image environment-map CDF comparison](PRECISION.md#cdf-boundary). Power weights **inter-light** selection and filter tables shape **film-sample** distribution, so both are included.

**Even given the same scene, seed, and spp, the four ports do not all perform the exact same computation as v4.** In particular, ignored input options, path/recursion caps, filter fallbacks, widened geometry tolerances, and altered light distributions must be distinguished from last-bit rounding differences. Conversely, SIMD or parallelism alone does not imply error. Here v4 is the benchmark reference, not physical ground truth.

- [Scope and Methodology](#scope) · [Reproduced Semantic Differences](#paired) · [Direct Numeric Comparisons](#numeric)
- [Conditional Residual Differences](#static) · [Other Optimizations and Shared Guards](#engineering) · [19-Scene Coverage](#scenes) · [Recommended Order](#order)

<a id="scope"></a>
## 1. Scope and Methodology

| Target | Core source files | Physical lines¹ | Indexed lines² | Comparison method |
|---|---:|---:|---:|---|
| v4 | 167 | 293,470 | 4,772 | Reference source, executable, and direct function calls |
| v4o | 169 | 311,174 | 7,131 | 96 identical paths byte-for-byte, 71 modified, 2 added³ |
| C# | 107 | 100,869 | 9,539 | `Pbrt`, `Pbrt.Cmd`, default `Float = float` |
| C | 58 | 62,371 | 6,378 | `c/src` core, including custom math, codecs, and runtime |
| LL | 48 | 89,410 | 13,417 | `ll/lib`, `ll/src`, including decoded hex FP constants |
| LL dependencies | 42 | 51,515 | 6,704 | Per [lock file](../ll/lml.lock) for Linux: 22 from `lml-std 017f2dc`, 20 from `lml-ext 02cdac4` |

¹ Combined core across the four ports: **382 files, 563,824 lines**. Includes generated sources, tables, comments, and blank lines; excludes tests, build probes, and standalone tools. Shared headers and Wavefront code under `src/pbrt` were also searched. Tools and build files were classified separately. Under C++ `src/ext`, 2,806 matching relative paths were identical, 4 differed (FLIP, gtest, and two lodepng files), and 444 existed only in v4. This is a byte comparison of external trees, not a numeric audit of every codec.

² Across all tracked sources, indexed upper/lower clamps, non-finite handling, small epsilons, fallback/cap/skip branches, RNG/PMF/MIS, approximations/LUTs, FP widths, and optimization attributes. Lines matching multiple rules are counted once. Counts are not bug counts or execution coverage. v4o was also diffed at the file level; other languages were compared against upstream by equivalent behavior. This is a **full-text scan with targeted dynamic verification**, not an equivalence proof over all branches or inputs. GPUs, all build combinations, JIT/libm internals, and every element of binary tables were outside dynamic verification.

³ [BVH internals](../v4o/src/pbrt/cpu/bvh_internal.h) and [CPU tiled Wavefront](../v4o/src/pbrt/wavefront/cpu_tiled.cpp). The [existing optimization matrix](OPTIMIZATIONS.md) catalogs features at earlier commits and does not replace this audit.

**Key finding index** (the same code may overlap across rows; do not sum IDs as independent bug counts):

| Port | Key input or computation divergences | Arithmetic / boundary checks |
|---|---|---|
| v4o | Non-conservative-mode BSSRDF radius and inversion (B03) | Sphere, hair, EWA (B02, B04–05); light, mix key, displaced normals (C01, C14–15) |
| C# | BSSRDF radius and inversion (B03) | Sphere, hair, EWA (B02, B04–05); light, mix key (C01, C14) |
| C | Clipped sphere, SSS in Path, coated seed, mix, default spp, light selection (A01–02, A04, A07–08, A13); FTZ/DAZ, EWA, filter table, SPPM (B01–02, B06–07) | Distance, curved surfaces, transparent boundaries, SSS, Alias, media, coating, hair, measured materials (C01, C04, C06–09, C11–14) |
| LL | SSS in Path, coating, recursion, sampler, options, light selection (A02–14); filter table and SPPM (B06–07) | Mesh lights, position error, path caps, subsurface scattering, camera, math, FP attributes (C01–08, C10–12, C14, C16) |

**Evidence labels:** `image` denotes differences between two renders varying one option; `function` denotes numeric comparison of the actual function or path; `static` denotes confirmed in source with unmeasured full-image impact under that condition; `prior` denotes a separate earlier experiment. None of these are **timing measurements**. No PGO rebuilds or official benchmarks were used.

<a id="paired"></a>
## 2. Semantic Differences Reproduced in Images

5 non-PGO comparison builds, `--nthreads 1`, FP32 EXR, 24×16. 157 input entries (156 unique by file content and seed, with 1 reused reference scene), **785 images, 904,320 RGB values, 0 NaNs/Infs**. 87 paired within-port comparisons. Main tests used 8 spp, seed 0, Sobol, depth 6, diffuse floor/walls with area and infinite lights, varying a sphere's material or one option. Separate tests by sample count, integrator, and light appear below. Preliminary inputs rejected by upstream were fixed and rerun, excluded from counts.

Counts show **how many of the 384 pixels changed in at least one RGB channel between before and after within the same implementation**, not pixels differing from v4. For example, if v4 responds when a material option changes while a port reports 0, check whether that option is actually applied. Matching counts do not imply matching images. `→` separates input A and input B.

| ID | Input A → B | v4 | v4o | C# | C | LL |
|---|---|---:|---:|---:|---:|---:|
| A01 | Emissive sphere `phimax` 360 → 359.9997° | 384 | 384 | 384 | **0** | 384 |
| A02 | Path, `subsurface` `scale` 1 → 15 | 0 | 0 | 0 | **98** | **95** |
| A03 | Coated silver, `g` 0 → 0.8 | 89 | 85 | 84 | 86 | **0** |
| A03 | Coated silver, `nsamples` 1 → 4 | 50 | 50 | 52 | 50 | **0** |
| A03 | Coated silver, internal `maxdepth` 10 → 1 | 84 | 76 | 81 | 84 | **0** |
| A03 | Coated diffuse, each of the three changes above | 87 / 50 / 81 | 83 / 50 / 88 | 82 / 51 / 78 | 82 / 50 / 81 | **0 / 0 / 0** |
| A04 | Coated silver / diffuse, fixed sampler `seed=11`, global seed 0 → 7 | 105 / 99 | 105 / 102 | 109 / 104 | **0 / 0** | **0 / 0** |
| A05 | Coated silver / diffuse, `thickness=0.6` → equal constant texture, Path | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | **102 / 100** |
| A05 | Same as above, VolPath | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | **93 / 89** |
| A06 | Equivalent nested `mix` / `scale` textures, depth 1 → 9 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | **104 / 133** |
| A07 | Nested `mix` materials with `amount=0`, depth 1 → 9 / 33 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / **148** | **37 / 104** |
| A08 | Independent samples omitted → explicit 4 spp | 0 | 0 | 0 | **384** | **384** |
| A09 | Stratified `2×2` → `4×4` / jitter off at `4×4` | 384 / 384 | 384 / 384 | 384 / 384 | 384 / 384 | **0 / 0** |
| A10 | Halton, Sobol, ZSobol, PaddedSobol: default randomization → `none` | 384 each | 384 each | 384 each | 384 each | **0 each** |
| A11 | `Option "disablepixeljitter" true` / `disablewavelengthjitter`, Path | 384 / 384 | 384 / 384 | 384 / 384 | 384 / 384 | **0 / 0** |
| A11 | Same as above, VolPath | 383 / 383 | 383 / 383 | 383 / 383 | 383 / 383 | **0 / 0** |
| A12 | Rough conductor `regularize` off → on, BDPT / MLT | 269 / 384 | 228 / 384 | 247 / 384 | 269 / 384 | **0 / 0** |
| A13 | `lightsampler` BVH → Exhaustive, Path / VolPath | 384 / 384 | 384 / 384 | 384 / 384 | **0 / 0** | **0 / 0** |
| A14 | Power, weak point light + zero-power point light, 16 spp, seeds 1–4 | 0 each | 0 each | 0 each | 0 each | **384 each** |

### Geometry and Integrators

- **A01** [C sphere](../c/src/geo/shapes.c) treats `phiMax ≥ 2π − 1e-5` as a full sphere and skips the [angle check](../c/src/geo/shapes.c). [Upstream](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/shapes.h#L147) tests the clipped domain. Radius 1, one-sided emission, depth 0, 4 spp, `LookAt 3 -0.000002 0  0 -0.000002 0  0 0 1`, FOV 0.00002° zoomed into the seam. At 359.9997°, v4, v4o, C#, and LL averaged 0, **C averaged 1.00002235**. The 359.9° control was black in all five. Extreme, but valid input. A similar check in [C disk](../c/src/geo/shapes.c) is a separate static candidate.
- **A02** Upstream plain Path warns that subsurface scattering is unsupported and does not trace internal scattering like VolPath. [C Path](../c/src/integrators/path.c) and [LL Path](../ll/lib/integrators/path.ll) execute the BSSRDF branch after transmission. `reflectance=[.6,.5,.4]`, `mfp=[.7,.32,.15]`. Across seeds 0–3, v4 always changed 0 pixels, C changed 96–99, and LL changed 95–101. **Switching to VolPath makes all five respond to `scale`.** This extra capability in C and LL alters work-done comparisons between plain Path runs.

### Materials and Textures

- **A03–05** [v4 materials](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/materials.cpp#L317) use scalar/texture thickness, `g`, internal depth, and sample count. The [LL parser](../ll/lib/scene/parser.ll) reads coated thickness only as a scalar, and its [eval](../ll/lib/core/bxdf.ll)/[sample](../ll/lib/core/bxdf.ll) loops cap depth at 10. A texture-thickness input matched the default 0.01 image bit-for-bit rather than the equal scalar 0.6—not mere sampling noise.
- [v4 coated RNG](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bxdfs.h#L510) hashes the global seed and direction. [C](../c/src/core/bxdf.c) sets `seed=0` at creation, while [LL](../ll/lib/core/bxdf.ll) uses a fixed salt and different hash. The **uncoated diffuse control** with fixed sampler seed returned **0 in all five implementations**. Even at global seed 0, LL's hash implementation is not guaranteed to match.
- **A06–07** Configured with the existing texture/material in the first slot of `mix`, `amount=0`, and `scale=1` so semantics stay unchanged. [LL child textures](../ll/lib/core/textures_proc.ll), [BSDF textures](../ll/lib/core/bxdf.ll), and [MixMaterial](../ll/lib/core/bxdf.ll) cap depth at 8. [C material resolution](../c/src/scene/material.c) caps at 32. Textures and materials are separate graphs. This occurs on valid acyclic inputs and does not imply removing actual cycle guards.

### Sample Counts, Light Selection, and Options

- **A08–10** [v4 Independent](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/samplers.cpp#L242) defaults to 4; [C](../c/src/scene/scene.c) and [LL](../ll/lib/scene/parser.ll) default to 16. Confirmed via both EXR `samplesPerPixel` and explicit 4/16 controls. The same LL parser also omits `xsamples`, `ysamples`, `jitter`, and explicit randomization mode, recording 16 spp even for `2×2`. **Omitting the sampler declaration entirely** is separate: all five matched explicit ZSobol 16 spp.
- **A11–12** [LL Option handling](../ll/lib/scene/parser.ll) skips to `skip_str_pl`. Distinguish in-scene jitter options from CLI flags. Even though LL [reads `regularize`](../ll/lib/scene/parser.ll), shared paths in [BDPT](../ll/lib/integrators/bdpt.ll) and [MLT](../ll/lib/integrators/mlt.ll) lack the regularization applied in plain [Path](../ll/lib/integrators/path.ll). Conductor roughness 0.004; MLT 8 chains, 512 bootstrap, 48 mutations/pixel. Across seeds 0–3 in BDPT, v4 changed 245–281 pixels while LL always changed 0. LL does respond in Path and VolPath. MLT's EXR sample-count tag differed: omitted in v4, 8 in C, and 48 in LL; this tag alone was not used to judge actual mutation count.
- **A13** [v4](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lightsamplers.cpp#L49) supports `exhaustive`. [C](../c/src/scene/scene.c) and [LL](../ll/lib/scene/parser.ll) route anything other than uniform/power to BVH. Verified with 3 distinct point lights plus an emissive mesh. LL **does distinguish Uniform from BVH**; a single-infinite + single-mesh test where the two agreed was not misclassified as ignored.
- **A14** [Upstream](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lightsamplers.cpp#L86) computes `SafeDiv(Phi, PDF).Average()` at `SampleVisible(.5)` and sets all weights to 1 only when the total sum is 0. [LL](../ll/lib/core/lights.ll) clamps each light-power proxy via `max(power, 1e-4)` **before building the AliasTable**. Adding a zero-power light to a `[1e-6,1e-6,1e-6]` point light shifted LL's seed-1 mean `7.84443e-9 → 7.89481e-9`. This indicates a distribution/sampling change, not proof of brightness bias. Because a black proxy can still contain non-black texels, **removing only the floor is insufficient**; upstream power calculation, sampling, and reverse PMF must be checked together. [BDPT](../ll/lib/integrators/bdpt.ll) and [MLT](../ll/lib/integrators/mlt.ll) also construct Power samplers.

<a id="numeric"></a>
## 3. Function and Numeric Boundary Comparisons

### B01. C: Flushes Subnormal Inputs and Outputs to Zero

[Thread initialization](../c/src/sys/thread.c) called by the [C entry point](../c/src/apps/pbrt_main.c) sets `MXCSR |= 0x8040` (FTZ + DAZ) even with 1 thread. [Worker threads](../c/src/sys/thread.c) do the same. Upstream's CPU renderer does not force this. Confirmed before and after C's actual `sys_parallel_init(1)` with `volatile` FP32 inputs; it was not enabled by the environment by default.

| Operation | Before init | After init |
|---|---:|---:|
| `2⁻¹²⁶ × 0.5` (subnormal result) | `2⁻¹²⁷` | 0 |
| `2⁻¹²⁷ × 2` (subnormal input only) | `2⁻¹²⁶` | 0 |

The difference in rounding mode itself is confirmed, though not translated into performance or brightness impact on typical scenes.

### B02. C: Falls Back to Bilinear on Valid Large EWA Search Regions

[Upstream EWA](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/mipmap.cpp#L303) has no such area cap. [C](../c/src/core/texture.c) falls back to bilinear interpolation when the ellipse **bounding box** exceeds 4,096 integer texels, independent of valid taps inside the ellipse or LOD selection via `maxanisotropy`.

Real 256² FP32 RGB texture with a single column `x=128` set to 1 and the rest 0. `st=(128.5,128.5)/256`, differentials `(d,d)/256` and `(0,1)/256`, repeat, `maxanisotropy=128` ([C scene default](../c/src/scene/scene.c) is 8). LL called [`lml_mipmap_lookup_ewa_f32` from the pinned package](https://github.com/lml-pkg/lml-ext/blob/02cdac40af1ff9572916bd2598efc7d7126488bd/imgproc/mipmap.ll#L4465). This is not a separate orthogonal-derivative test.

| d | v4 | v4o | C# | C | LL |
|---:|---:|---:|---:|---:|---:|
| 24 | 0.041117713 | 0.041117713 | 0.041117713 | 0.041117713 | 0.041117713 |
| 40 | 0.024687104 | 0.024687104 | 0.024687104 | **0.99999994** | 0.024687104 |
| 60 | 0.016479373 | 0.016477667 | 0.016477667 | **0.99999994** | 0.016479373 |
| Mismatches vs. v4 across 19 differentials | — | 3 | 7 | **13** | 1 |

Small differences across [v4o's row-wise bounds and vector reduction](../v4o/src/pbrt/util/mipmap.cpp), [C#'s filter](../cs/src/Pbrt/Util/MIPMap.cs), and LL's ellipse math/rounding were not isolated step by step. All 13 C mismatches occurred at `d≥32`, essentially returning the center white column. This does not imply official scenes use this configuration.

### B03. v4o · C#: BSSRDF Search Radius and Effective Albedo Inversion

[Upstream](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bssrdf.h#L222) evaluates `SampleSr(0.999f)` directly to filter candidates and size the probe segment. When accelerated tables are built, [v4o](../v4o/src/pbrt/bssrdf.h) and [C#](../cs/src/Pbrt/Bssrdf.cs) substitute `EvalRMax(rho)/sigma_t`, entering the path's **search domain** rather than merely guiding lookup into the original interval. [v4o's inversion](../v4o/src/pbrt/bssrdf.h) and [C#'s inversion](../cs/src/Pbrt/Bssrdf.cs) likewise use separate fast paths.

`ComputeBeamDiffusionBSSRDF(g=0, eta=1.33)`, 100×64 table, `i/65536`, `i=1…65535`. Compared direct `SampleCatmullRom2D(..., rho, .999f)` against `EvalRMax` on the **same table** generated by each port. For inversion, passed the same inputs as `rhoEff` comparing `InvertCatmullRom` vs. `InvertRhoEffFast`. Optical-distance units.

| Implementation | Radius mismatch / 65,535 | Max rel. radius diff | Radius mismatch vs. direct v4 | Same-table inversion mismatch | Max abs. inversion diff |
|---|---:|---:|---:|---:|---:|
| v4o | 61,813 | 4.21697% | 61,812 | 19,132 | 1.2130×10⁻⁵ |
| C# | 62,803 | 4.21530% | 62,823 | 19,013 | 1.2129×10⁻⁵ |

Example: at `rho=4870/65536`, direct evaluation gives 3.674434, v4o 3.829384, C# 3.829322. **This does not mean 4.22% image brightness error.** The [v4o build](../v4o/CMakeLists.txt) enables `PBRT_CONSERVATIVE_FP` in PGO builds, reverting `SampleSp`'s radius to direct evaluation. These tests used non-PGO builds with that flag off. [C](../c/src/core/bssrdf.c) also evaluates the radius directly.

### B04 · B05. Sphere Intersection and Hair I₀

- [v4o sphere](../v4o/src/pbrt/shapes.h) and [C# sphere](../cs/src/Pbrt/Shapes.cs) use a fast FP64 test and fall back to intervals near boundaries; v4 defaults to FP32 interval arithmetic. Origin-centered unit sphere, identity transform, `o=((i−128)/128,(j−128)/128,−3)`, `d=(0,0,1)`, `tMax=10`, `i,j=0…255` calling `BasicIntersect`. v4 hit 51,429 rays. Both ports had 0 hit/miss mismatches, **18,729** distance mismatches each (max `1.91×10⁻⁶`), and `pObj.z` mismatches of 35,036 (v4o) and 35,280 (C#). This tests distance accuracy on a full sphere, distinct from A01's clipped-sphere test.
- [v4o](../v4o/src/pbrt/util/math.h) and [C#](../cs/src/Pbrt/Util/Math.cs) evaluate [v4 I₀](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/math.h#L793) using Horner's scheme instead of term-by-term summation. At `x=12i/65536`, `i=0…65535`, both scalar outputs mismatched on 37,776 inputs (max abs diff `0.005859375`). This does not measure final Hair BSDF error or full SIMD paths.

### B06 · B07. Filter Tables and SPPM

- [v4 filter](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/filters.cpp#L135) uses `int(32×radius)` per axis. [C](../c/src/core/film_camera.c) and [LL](../ll/lib/core/film_camera.ll) clamp axes to 1–4,096 and shrink both axes to at most 256 if total entries exceed 1,048,576: 1,024² at radius (32,32), but 256² instead of 1,056² at (33,33). With Gaussian σ=3 at 8 spp, MAE vs. upstream shifted `3.69e-6 → 4.58e-5` (C) and `6.94e-7 → 4.34e-5` (LL), including non-filter port differences. Separately, low-spp cancellation from negative weights also exists in v4.
- [v4 SPPM](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/integrators.cpp#L3199), [v4o](../v4o/src/pbrt/cpu/integrators.cpp), and [C#](../cs/src/Pbrt/Cpu/Integrators.Sppm.cs) check distance inside `NextPrime(nPixels)` hash buckets. Besides using a different hash layout, [C](../c/src/integrators/sppm.c) and [LL](../ll/lib/integrators/sppm.ll) only accept nodes with **matching grid coordinates**, preventing duplicate accumulation on collisions and diverging from upstream. Multithreaded runs also replay FP32 contributions in photon order. In this single-thread area-light room (64 iterations, seeds 0–3), mean RGB ratio vs. v4 was v4o −0.06190%, C# −0.00161%, C −0.46075%, LL −0.46083%. Not all of this can be attributed to hashing. In a [prior isolated check](PRECISION.md#p1-parity), the cell-match guard alone shifted an isolated upstream build by approx. −0.40%. **Removing only the cell guard still differs from upstream hashes**; reproducing upstream requires matching table size, hash, insertion, and traversal order together.

<a id="static"></a>
## 4. Static Audit: Additional Guards, Caps, and Formula/Data-Structure Differences

Execution conditions below were confirmed in source. Several relate to A/B above; **do not count each row as an independent new bug**. Do not read unmeasured call paths, input ranges, or controls as proven image impact.

### Selection Probabilities, Path Survival, and Sample Ranges

| ID | Target and reference | Behavior differing from upstream / boundary to check |
|---|---|---|
| C01 | [v4o](../v4o/src/pbrt/lightsamplers.h), [C#](../cs/src/Pbrt/LightSamplers.cs), [C](../c/src/geo/lights.c), [LL](../ll/lib/core/lights.ll) | Extra guard after `max(distance², diagonal/2)` in [v4 light importance](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lightsamplers.h#L150). v4o, C#, and [C scalar](../c/src/geo/lights.c) substitute `1e-12` at zero etc.; dual-child evaluation in C and LL clamps **small positive values** to `≥1e-12`. Distinguish minimum distance from exact-coincidence tests. |
| C02 | [LL emissive mesh](../ll/lib/scene/parser.ll), [sampling](../ll/lib/core/lights.ll), [conditional reuse](../ll/lib/core/lights.ll) | Instead of v4 and [C](../c/src/scene/scene.c)'s per-triangle lights, LL picks triangles within a mesh light proportional to area. Even matching solid-angle surface sampling can differ in BVH leaves, selection ranges, light counts, reverse PMF, and cost. |
| C03 | [LL analytic curved emission](../ll/lib/integrators/bdpt.ll), [direct connection](../ll/lib/integrators/bdpt.ll) | Triangle emission propagates position error, but some paths retain `make_pos_err=(abs(p)+1)×1e-4`, replacing `Point3fi` and per-shape error propagation. Check subsequent rays and valid intervals per path. |
| C04 | [C curved lights](../c/src/geo/lights.c), [LL curved lights](../ll/lib/core/lights.ll) | `2π−1e-4` also appears in C's sphere/disk light paths, separate from A01's geometry boundary. For LL patch area distributions etc., see [prior implementation notes](OPTIMIZATIONS.md#geometry-and-light-sampling). Matching geometry does not guarantee matching upstream directional importance sampling. |
| C05 | [LL BDPT](../ll/lib/integrators/bdpt.ll), [MLT](../ll/lib/integrators/mlt.ll), [primary sample index](../ll/lib/integrators/mlt.ll) | Caps `maxdepth` at 60 and 30 respectively, and MLT caps index at 1,048,576—distinct from v4's depth-5 limit in BDPT visualize mode. These 60/30 caps do not apply to plain VolPath. |
| C06 | [C Path family](../c/src/integrators/path.c), [BDPT](../c/src/integrators/bdpt.c), [LL Wavefront](../ll/lib/integrators/wavefront.ll) | Some C boundary-crossing loops guard at 1,024 iterations; LL tiled Wavefront caps iterations at `max_depth+128`. Check for premature termination in scenes with consecutive empty media boundaries, which v4 separates from scattering depth. |
| C07 | [LL SSS](../ll/lib/core/bssrdf.ll), [C SSS](../c/src/geo/bvh.c) | [v4](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/integrators.cpp#L1238) runs weighted reservoir sampling until no further intersections exist. LL caps at 64 steps with remaining length `>1e-6` and `1e-7` margin. C batch-collects small candidate sets and switches to reservoir sampling on overflow, advancing by `1e-5×segment length` if stalled; do not mistake C's batch capacity for a hard total-candidate cap. |
| C08 | [C Alias](../c/src/core/sampling.c), [LL Alias](../ll/lib/math/sampling.ll) | Fallback branch retains an FP64 sum when the sum does not fit in FP32. Alias parity on normal inputs differs from parity on extreme inputs, and is separate from A14's per-light weight floor. |
| C09 | [C media](../c/src/geo/media.c), [early exit](../c/src/geo/media.c) | Guards non-positive/non-finite `dt`/coefficients and zero/NaN first-wavelength `T_maj[0]`, differing in timing from [v4's tracking loop](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/media.h#L760) and caller probability checks. Compare callbacks and RNG consumption on underflow. |
| C10 | [LL perspective camera](../ll/lib/integrators/bdpt.ll) | Pre-checks `cos_t ≤ 1e-6`, differing in order from v4's `cosTotalWidth` and film `SampleBounds` checks. For most views this may be redundant with downstream out-of-bounds checks. |

### Math, Spectra, Materials, and Precision

| ID | Target and reference | Behavior differing from upstream / boundary to check |
|---|---|---|
| C11 | [C coating](../c/src/core/bxdf.c), [LL coating](../ll/lib/core/bxdf.ll) | [v4 `Tr`](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bxdfs.h#L888), [v4o](../v4o/src/pbrt/bxdfs.h), and [C#](../cs/src/Pbrt/Bxdfs.cs) use `FastExp`; C and LL use `c_expf` and `lml_expf`. LL also handles `abs(wz) ≤ FLT_MIN`. Checking very thin `dz` first also exists upstream. |
| C12 | [C hair](../c/src/core/bxdf.c), [LL hair](../ll/lib/core/bxdf.ll), [v4o](../v4o/src/pbrt/bxdfs.h), [C#](../cs/src/Pbrt/Bxdfs.cs) | Batched/precomputed 4-lobe longitudinal terms. Unlike v4's `FastExp`, C and LL use `c_exp4f` and `lml_exp4f`. [C](../c/src/core/bxdf.c) floors widths `v` and `s` at `1e-6`; [LL](../ll/lib/core/bxdf.ll) adds extra guards such as `[1e-5,100]` on positive `v`. B05's scalar check alone cannot clear vector paths. |
| C13 | [C Fresnel](../c/src/core/bxdf.c), [measured BRDF](../c/src/core/bxdf.c) | `1e-30` floor on complex-division squared denominators and some measured-BRDF denominators. Distinguish `4σcosθ` guards from v4's own `1e-6` floor on the `u` Jacobian. |
| C14 | [v4o](../v4o/src/pbrt/materials.h), [C#](../cs/src/Pbrt/Materials.cs), [C](../c/src/scene/material.c), [LL](../ll/lib/core/bxdf.ll) | Uses pair keys/material IDs instead of [v4](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/materials.h#L292)'s hash including both material pointers. Even with the same blend ratio, which material is chosen on a given surface can differ. Upstream's own run-to-run stability should be measured first due to address dependence. |
| C15 | [v4o displaced mesh](../v4o/src/pbrt/util/mesh.cpp), [C#](../cs/src/Pbrt/Util/Mesh.cs) | In v4o non-conservative mode, atomic normal-sum order can vary on large meshes. C# also partitions per vertex; do not assume non-determinism where per-vertex addition order is fixed. |
| C16 | [LL IR](../ll/lib/math/scattering.ll), [BVH](../ll/lib/core/bvh.ll), [media](../ll/lib/core/media.ll) | Core explicit FP ops/calls contain 1,197 `contract`, 1,199 `nsz`, and 4 `nnan` flags (may overlap on a single instruction): allows multiply-add contraction, ignores signed zeros, and assumes no NaNs. Excludes SSA names such as `%ninf`. Not a count of actual fusions or wrong outputs. |
| C17 | [C build](../c/Makefile), [v4o build](../v4o/CMakeLists.txt), [C# build](../cs/Directory.Build.props), [LL build](../ll/lml.json) | C's `-fno-math-errno` and `-fno-trapping-math` differ from global fast-math. v4o's contraction and kernel selection vary with compiler, LTO, PGO, and conservative mode. C#'s JIT/SIMD and C/LL's standalone math libraries also affect last bits. Pin compiler and active modes before comparing. |

<a id="engineering"></a>
## 5. Candidates to Retain vs. False Positives

| Area | Optimization differing from v4 | Classification / invariants to check |
|---|---|---|
| Acceleration structures | Wide nodes, compressed bounds, SIMD triangle packets, dedicated curve/alpha paths in [v4o](../v4o/src/pbrt/cpu/aggregates.cpp), [C#](../cs/src/Pbrt/Cpu/MBVH8.cs), [C](../c/src/geo/bvh.c), [LL](../ll/lib/core/bvh.ll) | May be pure data-structure differences. Separately verify outward bound rounding, no missed hits, equal-distance priority, and alpha RNG. Coverage differs by port. |
| Mesh memory | Vertex Drop, SoA, triangle-only data, releasing original vertices | All aim to drop source vertices once unneeded. Ensure no vertex loss for displacement, emitters, instances, or auxiliary outputs. [Prior comparison](OPTIMIZATIONS.md#render-time-mesh-compaction). |
| Media | Achromatic/empty-cell/NanoVDB paths and specialized DDAs in [v4o](../v4o/src/pbrt/media.h), [C#](../cs/src/Pbrt/Media.cs), [C](../c/src/geo/media.c), [LL](../ll/lib/core/media.ll) | `T_maj/T_maj[0]` cancellation, accessor caching, and vectorization require conditional checks: zero/underflow, simultaneous grid-corner crossings, RNG call count. NanoVDB 64³ itself also exists in v4. |
| Surface & vacuum | [C# medium-free VolPath](../cs/src/Pbrt/Cpu/Integrators.cs), C vacuum skipping, LL prepared BSDFs | Acceptance requires **keeping VolPath** and preserving MIS, Russian roulette, and weights. C's earlier full-Path substitution was already removed. Do not generalize LL's `regularize` gap here to all of VolPath. |
| Textures, tables, codecs | C/LL raw-image sharing, downsampled-level cache, guide indices, [v4o PNG](../v4o/src/ext/lodepng/lodepng.cpp) SIMD, EXR ZIP | Search guides that narrow candidates differ from B03, which interpolates values. Compare codecs, compression, and packing by decoded values and channel formats. |
| Scheduling | Tiles, work queues, parallel parse/load, buffers/allocators, optional packets, static/dynamic PGO | Distinguish schedule, memory, and runtime optimizations from formula changes. Atomic accumulation order and PGO switching to separate numeric kernels warrant extra checks. |

**Examples also present in upstream:** FP16 max-positive 65,504 clamp ([C](../c/src/core/film_camera.c), [LL](../ll/lib/scene/scene.ll), [C#](../cs/src/Pbrt/Film.cs)), degenerate UV/sphere-pole handling, GGX `cos⁴θ < 1e-16`, minimum roughness, `.9999` cap on unit reflectance inputs, triangle area/solid-angle switching, `OneMinusEpsilon`, FP64 film/light-contribution accumulation, and negative Lanczos weights were not classified as port-specific guards. Blindly stripping input bounds checks, integer overflow checks, allocation-failure handling, or infinite-loop guards is not the way to achieve upstream parity.

<a id="scenes"></a>
## 6. Static Pre-Check of the Official 19 Inputs

Walked 68 occurrences (66 unique files) of scene-description files from the [runner list](../tools/bench.py), following `Include`, `Import`, and gzip and ignoring comments. No scene-file references were missing. **Official renders were not run**, and this does not validate texture/PLY/volume payloads or count runtime path visits. Declarations include unused names; e.g. `kroken`'s `Metal - Mokaxx` with a thickness texture differs from `Metal - Moka` used by actual meshes.

Global [seed 0](../tools/bench.py) and [explicit spp](../tools/bench.py). `V` = VolPath, `B` = BDPT, `*` = [default](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/scene.cpp#L93). `H` = Halton, `Z` = ZSobol, `S` = Sobol. Coating count sums `coateddiffuse` + `coatedconductor` declarations, not object count or screen coverage.

| Scene | Integrator | Sampler · spp | Coatings | Priority paths to check before comparing |
|---|---|---|---:|---|
| pavilion-day | V* | H 32 | 27 | Coated, measured, per-path RNG |
| pavilion-night | B | H 16 | 27 | Coated, 3 declared area lights, Power/MIS and emission positions |
| bistro | V* | Z 8 | 126 | Coated, 102 declared area lights, textures |
| bmw-m6 | V | H 64 | 13 | Mix hash, coated, `regularize=true` (differs from A12's BDPT/MLT) |
| bunny-cloud | V | H 16 | 1 | NanoVDB, coated |
| bunny-fur | V | H 8 | 0 | Hair, curves |
| disney-cloud | V | S 8 | 0 | NanoVDB, distant/infinite lights, VolPath depth 100 |
| explosion | V | Z* 32 | 1 | NanoVDB, emission, coated |
| ganesha | V* | H 64 | 1 | Area light, anisotropic coated, Gaussian |
| hair | V | H 2 | 0 | Hair, curves, depth 50 |
| head | V | H 128 | 0 | SSS radius, inversion, probe candidates |
| kroken | V | Z* 4 | 42 | Homogeneous medium, mix material, coated, area lights |
| landscape | V* | H 2 | 328 | Coated, image textures |
| sanmiguel | V | H 16 | 22 | Coated, area lights, textures |
| sportscar | V* | H 32 | 20 | Measured, coated, area lights |
| sssdragon | V* | H 16 | 1 | SSS radius, inversion, probe candidates, coated |
| transparent-machines | V | H 16 | 0 | Glass, Russian roulette, VolPath depth 256 (not hit by C05 cap) |
| villa | V | H 32 | 44 | Coated, procedural textures, mix textures |
| zero-day | V* | H 16 | 123 | 283 declared area lights, coated |

- 18 VolPath, 1 BDPT; 14 scenes declare coatings, 2 subsurface scattering, 2 Hair, 3 NanoVDB. Do not estimate performance impact from declaration counts.
- Both subsurface scenes use **VolPath**, so A02's plain-Path difference does not directly apply; check B03 and C07 instead. No explicit overrides of `g`, `maxdepth`, or `nsamples` were observed on coated declarations. Even without those options, default RNG, attenuation, and sampling remain separate checks.
- Independent/Stratified, explicit randomization overrides, `Option` jitter tests, SPPM, MLT, plain Path, Exhaustive, and Wavefront modes are not specified by these 19 default runs. Maximum observed named-texture chaining depth was 3. C's subnormal mode is enabled regardless of scene, though whether subnormals actually occur is separate.
- A01's narrow seam, B02's high anisotropy/large differentials, and B06's wide radius are intentional stress tests. They cannot be claimed to explain errors in official inputs or a percentage of prior benchmark numbers.

<a id="order"></a>
## 7. Recommended Order Before Benchmarking

1. **Fix deterministically testable mismatches first:** Confirm requested options, spp, and depth match effective values. Lock down clear discrepancies like A01–02, A05–13, B01–02, and B06 with regression tests. Explicitly rejecting unsupported inputs is safer for comparisons than silently substituting them.
2. **Hot paths in real inputs:** Compare intermediate values on identical inputs in order: coated hash/attenuation/scattering samples, area-light units and upstream Power weights/PMF, direct SSS evaluation and candidate selection, then Hair and NanoVDB. v4o's conservative mode alone does not align all four ports.
3. **When upstream quirks themselves matter:** Where upstream permits duplicate contributions (as in SPPM), explicitly distinguish reference behavior from intentional defensive implementations. Do not report a differing output as matched simply because it is arguably better.
4. **Separate performance-only optimizations:** On matched non-PGO builds, verify intermediates for fixed rays/RNG, full images, finiteness across all channels, repeatability, and multi-seed convergence. Only then proceed to separately approved performance benchmarking. This audit made no changes to renderers, tests, build options, dependencies, or official benchmark records.
