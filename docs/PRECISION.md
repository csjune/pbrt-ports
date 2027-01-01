# Numerical Precision & Parity Policy

The [CPU reference](V4_REFERENCE.md) is the `v4/` submodule pinned by the parent commit. All eight implementations support FP32 and FP64. See [CPU comparisons](CPU_PARITY.md) for the current CI matrix and earlier measurements. For resolved LL dependency revisions see [ll/lml.lock](../ll/lml.lock).

[Regression test index](V4_PARITY_TESTS.md) · [Optimization matrix](OPTIMIZATIONS.md) · [Project rules](../AGENTS.md)

**Sections:** [Floating-point policy](#current) · [Pipeline precision](#core-rendering-pipeline-precision) · [Sample streams & area lights](#ll-path-parity) · [Materials, media & VolPath](#p1-materials) · [Portals, BDPT & MLT](#portal-bdpt) · [AliasTable & env-map CDFs](#cdf-boundary) · [SPPM determinism](#transport-followup) · [Milestones & residual limits](#p2-followup) · [Verification](#validation)

<a id="current"></a>
## Floating-Point Policy & Dual-Precision Builds

The pinned `v4/` fork defines rendering semantics and rounding points. Every port (`v4o/`, `cpp/`, `cs/`, `c/`, `ll/`, `zig/`, `minst/`) follows the accuracy-preserving policy in [AGENTS.md](../AGENTS.md): preserve geometry, intersections, shading, texture filtering, numerical precision, sampling support, PDF/PMF consistency, and MIS weights. Upstream-origin precision or algorithm defects fixed in `v4/` are propagated to all affected ports.

| Implementation | Default FP32 / FP64 switch | Contraction & FMA policy | Fixed-width boundaries |
|---|---|---|---|
| `v4/` (`pbrt-v4`) | `Float = float` / `-DPBRT_FLOAT_AS_DOUBLE=ON` | `-ffp-contract=off` on GCC and Clang ≥ 14; explicit `FMA`, compensated dots, and interval math | EXR HALF/FLOAT, textures, NanoVDB `float` grids |
| [`v4o/`](../v4o/CMakeLists.txt) | `Float = float` / `-DPBRT_FLOAT_AS_DOUBLE=ON` | Always `-ffp-contract=off` on GCC and Clang ≥ 14; `PBRT_CONSERVATIVE_FP` defaults to `OFF` even with PGO; separate `Tri8` shear multiplies and adds | Outward U8 BVH child bounds (vertices stay full precision), EXR, codecs |
| [`cpp/`](../cpp/tools/build.py) | C++20 `Float` / `FLOAT_AS_DOUBLE=1` | `-ffp-contract=off`; explicit FMA, SIMD and the [shared CPU kernels](../data/math/cpu/scalar.h) behind the Zero-CRT entry points. | EXR, codecs, table nodes & data, FP32 MBVH8 path |
| [`cs/`](../cs/Directory.Build.props) | `Float = System.Single` / `-p:PbrtFloatAsDouble=true` | Explicit SIMD FMA (`Vector128<float>` / `Vector256<double>`); separate `obj-double`/`bin-double` outputs | Outward U8 MBVH8 child bounds, EXR, codecs, embedded LUTs |
| [`c/`](../c/Makefile) | `Float = f32` / `FLOAT_AS_DOUBLE=1` (`build-double/`) | Global `-ffp-contract=off` with explicit `cf_fma` at required rounding points (Zero-CRT; `-fno-math-errno`/`-fno-trapping-math`, not `-ffast-math`) | Codecs, EXR, NanoVDB, CWBVH8 U8 child bounds, embedded LUTs |
| [`ll/`](../ll/docs/ABI.md) | `float` (`<4 x float>`) / `FLOAT_AS_DOUBLE=1` (`build-double/`) | Explicit `llvm.fma` where single rounding is required; distinct from `llvm.fmuladd` (`contract`) and from FP64 multi-term sums | Codecs, EXR, NanoVDB, MBVH8 U8 child bounds, embedded LUTs |
| [`zig/`](../zig/Makefile) | `Float = f32` / `FLOAT_AS_DOUBLE=1` (`f64`) | Strict arithmetic with explicit `@mulAdd`; `ReleaseFast` is not permission to reassociate expressions | EXR, codecs, table data, NanoVDB; [CWBVH8](../zig/src/geo/bvh.zig) uses outward U8 bounds in FP32, unquantized bounds in FP64 |
| [`minst/`](../minst/README.md) | `src/single/` / `FLOAT_AS_DOUBLE=1` (`src/double/`) | Explicit FMA and [Minst CPU kernels](../minst/src/common/) | EXR, codecs, NanoVDB and embedded FP32 RGB tables |

- **LL rounding audit:** [paired trigonometry, spectrum, uniform sampling and remaining contraction sites](LL_MATH.md).
- **External `ll/` packages:** [ll/lml.lock](../ll/lml.lock) pins `lml-std` and `lml-ext`. Opt-in FP32 (`_f32`, `_compensated`, `_f32_sequential`) and FP64 APIs are separate entry points so `ll/` builds cleanly in both FP32 and `FLOAT_AS_DOUBLE=1` modes with Zero-CRT linking. Portable FP32 FMA uses wider temporaries internally to reproduce single rounding without promoting surrounding multi-term sums.
- The v4, v4o, cpp and [C](../c/src/sys/math.c) CPU renderers share [elementary function kernels](../data/math/cpu). [LL](../ll/tools/gen_cpu_math.py) generates IR from these kernels. [C#](../cs/src/Pbrt/Util/CpuMath), [Zig](../zig/src/sys/math) and [Minst](../minst/src/common) implement the same algorithms in their own languages. Both precisions use round-to-nearest with gradual underflow. Explicit FMA operations have one rounding even on CPUs without a hardware FMA. The [regression checks](V4_PARITY_TESTS.md#cpu-math) cover rounding boundaries, sampling and the linked renderers. [Earlier seven-way measurements](CPU_PARITY.md) refer to the revisions named there.
- **Binary64 sampling:** [FP64 checks and limits](CPU_PARITY.md#binary64-sampling-and-the-single-child-traversal-key) cover table-reduced phases, half-chords and exponential distances. LL follows the two explicit FMAs for sums as well as differences of products. LL keeps eight FP64 traversal distances separate from the 64-bit child-mask queue. Even a single hit initializes the entire queue.
- **LL triangle frames:** preserve separate rounding in geometric-normal lengths and v4's distinct edge orders for the normal and degenerate UV frame. In [generated FP64](../ll/tools/gen_fp64.py), PBRT differences of products and crosses use v4's two explicit FMA roundings, not the general-purpose double-double reduction. See [the ganesha comparisons](CPU_PARITY.md#ll-ganesha-secondary-rays-and-fp64-tangents).
- **No lossy geometry storage:** Quantized U8 bounds in `MBVH8`/`CWBVH8` widen conservatively so traversal candidates are never missed; vertex coordinates, shading frames, and intersection outputs retain full `Float` precision.

## Core Rendering Pipeline Precision

### Film Accumulation & Output Formats

In the default FP32 build, upstream's regular RGB film rounds the weighted sample product in FP32, accumulates sums, weights, and splats in FP64, divides in FP32, adds scaled splats in FP64, and only then applies the sensor-to-output RGB matrix and optional FP16 conversion:

```text
S = D(S + D(F(weight * rgb)))             W = D(W + D(weight))
P = D(P + D(F(filterWeight * splatRGB)))  # atomic FP64 per-pixel, per-channel update
C = F(S)                                  w = F(W)
if w != 0: C = F(C / w)
C = F(D(C) + D(D(splatScale) * P) / D(filterIntegral))
```

| Film / format | Precision & contract across ports | Key sources |
|---|---|---|
| `RGBFilm` | FP32 `weight * rgb` → FP64 RGBW sums and tiles; atomic FP64 splats divided in FP64 by the promoted `Float` filter integral; default `savefp16=true` writes HALF EXR with positive overflow clamped to `65504`, `savefp16=false` writes FLOAT EXR | [v4 film](../v4/src/pbrt/film.cpp) · [cpp](../cpp/src/pbrt/film.h) · [Zig](../zig/src/core/film_camera.zig) · [C film](../c/src/core/film_camera.c) · [LL film](../ll/lib/core/film_camera.ll) |
| `GBufferFilm` | 25 channels including RGB (position, normal, UV, depth derivatives, albedo, variance); FP32 Welford mean/M2 (`Variance`, `RelativeVariance = 0` when mean is `0`); 64-bit sample count | [LL gbuffer](../ll/lib/core/gbuffer.ll) · [LL EXR](../ll/lib/io/film_exr.ll) |
| `SpectralFilm` | `3 + nbuckets` channels with uniform wavelength/bucket sums, unit metadata, actual `samplesPerPixel`, and lossless 16-scanline ZIP EXR (raw fallback when incompressible). SPPM rejects `SpectralFilm` pre-render on all ports | [LL film_aux](../ll/lib/core/film_aux.ll) · [LL EXR](../ll/lib/io/film_exr.ll) · [check_film_cli.py](../tools/check_film_cli.py) |
| Output metadata | Writes film chromaticities, actual whitepoint, crop window, and sample count; PFM always preserves FP32 without intermediate half rounding or clipping, including when `--outfile` overrides the film filename | [C film](../c/src/core/film_camera.c) · [LL parser](../ll/lib/scene/parser.ll) |

### Sensor, Spectral Math & Embedded LUTs

- **Wavelengths & LUT indexing:** `SampledSpectrum` tracks 4 wavelengths in FP32 (`<4 x float>` / `Vector128<float>`) or FP64 under `FLOAT_AS_DOUBLE`. `DenselySampledSpectrum` samples integer wavelengths with half-away-from-zero rounding (`lround`, e.g., `500.5 nm → 501`) rather than round-to-nearest-even.
- **Visible wavelength sampling:** The [pinned v4 inverse](../v4/src/pbrt/util/sampling.h) uses two separate multiply/subtract pairs around `atanh`. Both modes use binary32 literals. The `u=1` lane in the fixed power packet is 830 nm (positive PDF) in FP32 but just above 830 (zero PDF) in FP64. Do not clamp it, force a fused inverse, or wrap exactly 1. See the [controlled sweep](CPU_PREFLIGHT.md#rounding-audit). Compare both the returned wavelength and its `cosh`-based PDF, including upper-bound cases. The spectral sample wraps only when `u + i/4 > 1`.
- **Measured materials in v4 and v4o.** The input tables and CDFs store FP32 values. Compute the interval width in `Float` before rounding the interpolation weights to FP32. The sampling, inversion and evaluation paths use the same weights. Keep spectral interpolation results in `Float` for both scalar and four-wavelength lookups. See the [measured regression cases](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork).
- **Blackbody & beam diffusion:** All eight CPU renderers evaluate `FastExp` in `Float`, including in double mode. The short polynomial in earlier revisions accumulated error over consecutive medium segments. Beam-diffusion tables and the 100-term scattering sum use `Float`, preserving the `FresnelMoment1` `eta < 1` promotion of `3.904945`. Sources: [C spectrum](../c/src/core/spectrum.c), [C bssrdf](../c/src/core/bssrdf.c), [LL spectrum](../ll/lib/math/spectrum.ll), [LL bssrdf](../ll/lib/core/bssrdf.ll).
- **Color spaces & temperatures:** Declaration-time RGB input color spaces are tracked separately from the film output color space so attribute scopes, lights declared before shapes, constant textures, media, named conductor `eta`/`k` curves, and blackbody values are never re-tagged. Color temperatures preserve full FP32 precision.
- **Shared 64³ RGB2Spec LUTs:** All seven ports consume the [same four FP32 tables](../data/rgbspectrum/README.md) as the pinned CPU build in both modes. Verify the complete bytes, not just a few lookups. The standalone [fitters](../tools/test_parity.py) now agree across both runtime families for 16³ sRGB and [all four 64³ tables](CPU_PARITY.md#numerical-contracts-and-tests).
- **Lookup and evaluation:** [v4](../v4/src/pbrt/util/color.cpp) stores `x`, `y`, `z` and the Z-node differences in `float` even in double mode; `dx`, `dy`, `dz` and the interpolation are `Float`. Evaluate the two polynomial multiply-adds with explicit FMA. Round `x*x` before adding one in the sigmoid. The distinction is observable at a roulette threshold.

### Transforms, Geometry, Cameras & Textures

- **Transforms & intersections:** 3×3 and 4×4 multiplies and inverses use compensated dot products and differences of products (`Float` precision). Regular, alpha, and medium-interface spheres and cylinders use interval arithmetic in the selected precision and outward-rounded transform error bounds. Bilinear patches use compensated determinants/quadratics and retain the second root for alpha testing. Sources: [C vecmath](../c/src/core/vecmath.h), [C shapes](../c/src/geo/shapes.c), [LL linalg](../ll/lib/math/linalg_shims.ll), [LL shapes](../ll/lib/core/shapes.ll).
- **Watertight BVHs:** Separate the multiply and add in triangle shear, including [v4o `Tri8`](../v4o/src/pbrt/cpu/aggregates.cpp). Keep compensated edge products and conservative slab bounds. A matching shear alone does not guarantee identical primitive selection on shared edges.
- **Final camera transform.** All eight renderers validate both saved endpoints of the last `Camera`. Each endpoint needs a finite, invertible camera-from-world transform, a finite stored inverse and a finite world-space camera origin. Motion also requires successful decomposition. A later valid camera may replace an invalid one. An invalid final transform reports the original camera location after the shutter check and before lens loading. See [camera regressions](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork).
- **Orthographic and spherical cameras.** The v4 and v4o CPU implementations use unit directional mass for parallel rays. With a finite aperture, rays share a sampled lens point and aim at adjacent points on the same focal plane. The projected screen area determines the directional PDF. Both spherical mappings sum the densities of all raster positions represented by a direction inside the filter-expanded bounds. Each equal-area position contributes `1/(4π)`, and each equirectangular position contributes `1/(2π² sin θ)` away from the poles.
- **Realistic cameras.** Forward rays use the exit pupil and the `cos⁴θ / (pdf · rear_z²)` radiance weight. Vignetted samples still contribute to `weightSum`. For reverse connections, [v4](../v4/src/pbrt/cameras.cpp) and [v4o](../v4o/src/pbrt/cameras.cpp) sample the front spherical cap or planar stop by area, trace through the lens system and account for aperture transmission. The importance uses the full physical film area. Neighboring exit-pupil bounds widen toward their union at radial bin edges. Generated rays and connections retain the directional PDF computed in camera space so MIS needs no second pass through a stop after a coordinate transform.
- **Textures & filters:** MIP downsampling runs in linear FP32, feeding a 128-entry EWA weight LUT with direct division ([C texture](../c/src/core/texture.c), [LL image](../ll/lib/io/image.ll)). Filter sampling tables use `int(32 * radius)` bins per axis (clamped to `1..4,096` per axis, falling back to `≤ 256` per axis when the 2D table exceeds `1,048,576` bins). Lanczos uses the 64×64 stratified integral in upstream axis order.

## Sampling, Lighting & Transport Parity

<a id="ll-path-parity"></a>
### Sample Streams, Filters, Camera & Area Lights

The FP32 notes below describe the targeted algorithms, not per-pixel equality. See [path comparisons and residuals](CPU_PARITY.md#path-comparisons) for the measured scope.

- **Sampler sequences:** [LL film_camera.ll](../ll/lib/core/film_camera.ll) and the other ports match [v4 samplers](../v4/src/pbrt/util/sampling.h) on Halton full-film base-2/3 strides (not crop bounds), Independent 12-byte pixel/seed keys and PCG jumps, Sobol pixel interval indices and 2D dimension boundaries, and ZSobol Morton permutations and per-dimension hashes. Radical inverses use integer digits with FP32 scaling.
- **Filter sampling & perspective rays:** Gaussian, Mitchell, and Lanczos sample the `|weight|` 2D table (`y` marginal then `x` conditional) and apply signed weights; raster coordinates evaluate as `(pixel + offset) + 0.5`. Evaluate `(i + 0.5f) / n` at the CPU filter-table precision. Perspective unprojection normalizes direction in camera space; the near-plane constant is a promoted `1e-2f`, not an exact double literal.
- **Area lights:** Mesh emitters use [spherical-triangle solid-angle sampling](../ll/lib/core/spherical_triangle.ll) inside `[0.0003, 6.22] sr` and fall back to uniform-area sampling outside, matching [v4 shapes.h](../v4/src/pbrt/shapes.h). Path, VolPath, and Wavefront reuse the conditional random left over from light selection for face selection (no extra dimension), counting the face-selection PMF once in both direct sampling and reverse PDFs ([LL lights](../ll/lib/core/lights.ll)). Form the incoming direction using separate products and sums as in the current CPU build. The textured-emitter implementation in `ll/` includes a matching reverse PDF.
- **Triangle emission:** Emission paths compute the third barycentric coordinate as `(1 - b0) - b1` and propagate the `γ(6) Σ |bi pi|` position error interval into BDPT, MLT, LightPath, and SPPM.

<a id="p1-materials"></a>
### Materials, Media & VolPath Fidelity

- **C VolPath historical fix:** Earlier revisions of [C path.c](../c/src/integrators/path.c) substituted `path` for `volpath` whenever zero media were registered. Because upstream [VolPath](../v4/src/pbrt/cpu/integrators.cpp) reserves a Russian-roulette random number after the first scattering event and uses balance-heuristic direct lighting even in vacuum (whereas `path` reads that random conditionally and uses the power heuristic), scenes without media such as `pavilion-day` (which defaults to `volpath` per [v4 scene.cpp](../v4/src/pbrt/scene.cpp)) diverged across every pixel. Empty medium segments are now skipped without substituting the integrator.
- **Materials & BxDFs:** GGX VNDF follows upstream's projected-disk mapping ([LL scattering](../ll/lib/math/scattering.ll)); default copper and named conductor `eta`/`k` curves read directly without RGB round-trips; rough glass shares sample, eval, and reverse-PDF computation for the same microfacet; smooth-glass transmission divides by `η²` only for radiance transport after `T / |cos θ|`; coated materials match `Frame::FromLocal`, consistent local coordinates for BSDF and PDF, and the normal-specific `Refract` dot product ([LL bxdf](../ll/lib/core/bxdf.ll)).
- **MIS `PowerHeuristic`:** Matches upstream overflow handling — returns `1` when numerator² hits `Inf`, and `0` when both PDFs are `0` ([C sampling](../c/src/core/sampling.c), [LL sampling](../ll/lib/math/sampling.ll)).
- **Media & phase function:** Fixed medium absorption/scattering/emission matching `DenselySampledSpectrum` sample at integer nm, while RGB polynomials evaluate at continuous wavelengths. Medium randoms hash two FP32 values (4 bytes each); shadow randoms hash ray origin and direction (12 bytes each). `ApplyInverse(Ray)` error bounds, DDA stepping, NanoVDB trilinear/majorant evaluation, [VolPath](../ll/lib/integrators/volpath.ll) roulette ordering, and Henyey–Greenstein scatter orientation match `v4`.

<a id="portal-bdpt"></a>
### Portals, BDPT & MLT

- **Portal sampling.** [Direct lighting](../v4/src/pbrt/lights.cpp) samples the window visible from the receiver. Its density is zero outside that window. Emission samples the full map. [BDPT and MLT](../v4/src/pbrt/cpu/integrators.cpp) sum the light-selection PMF times each directional density. Only the strategy with one light vertex uses the receiver-conditioned sum. Continuing the MIS recurrence past it requires the full emission density.
- **Window boundaries.** [The sampler](../v4/src/pbrt/util/sampling.h) bisects the CDF at texel boundaries, skips zero-mass intervals and keeps the interpolated point in the selected texel. A boundary stored as `Float(k) / n` maps to grid line `k`. Adjacent representable inputs can still include a fractional texel. Conditional sampling subtracts the two column prefixes before interpolating in the other coordinate.
- **Escaped vertices & film bounds:** Escaped rays evaluate `Le` at `ray(1)` ([C bdpt](../c/src/integrators/bdpt.c), [LL bdpt](../ll/lib/integrators/bdpt.ll)). Perspective `We`/`PDF_We` and MLT mutations use filter-expanded `FilmBase::SampleBounds` (`[cropMin - radius + 0.5, cropMax + radius - 0.5]`, matching [v4 film.cpp](../v4/src/pbrt/film.cpp)). Portal projections use FP64 summed-area tables ([LL portal](../ll/lib/core/portal.ll)).
- **Camera connections.** Perspective rays are checked against the projected film bounds, including shifted windows and wide lenses. A rejected camera ray leaves the independently sampled lens connection available to BDPT and MLT. A rejected emission sample leaves the independent direct-light strategy available. Light tracing accounts for the full film and the crop, samples visible environment radiance, and uses the position PDF for direct area emission. Emitters hidden with constant zero alpha can still illuminate other surfaces.
- **MLT budgets.** With filter-expanded sample area `S` and mutation density `m`, the render uses `ceil(S × m)` mutations and normalizes by the actual count per unit area. This covers fractional borders and subpixel crops. The scene loader accepts `maxdepth = 0` and reports the integrator location for a negative depth or nonpositive `chains`, `bootstrapsamples` or `mutationsperpixel`. It checks scene values before applying quick rendering or an explicit sample override. When no bootstrap path contributes light, MLT reports an error before saving an image.
- **MLT:** Chains initialize bootstrap-selection and acceptance RNGs from the chain index, replay the primary sample stream without re-seeding, back up and mutate skipped dimensions once with `sigma * sqrt(n)`, restore value and timestamp on reject, honor explicit `largestepprobability=0`, and splat both current and proposed states per step so `maxcomponentvalue` clamping matches upstream ([C bdpt](../c/src/integrators/bdpt.c), [LL mlt](../ll/lib/integrators/mlt.ll)). `MLTIntegrator::Render()` guards `bootstrapWeights` allocation against 32-bit signed integer overflow ([v4o integrators](../v4o/src/pbrt/cpu/integrators.cpp), [C# BDPT](../cs/src/Pbrt/Cpu/Integrators.Bdpt.cs)).

<a id="cdf-boundary"></a>
<a id="p1-parity"></a>
### AliasTable & Environment-Map CDF Boundaries

- **AliasTable (FP32):** Weights accumulate in FP64 from `0.0`, round to an FP32 sum, and divide by that FP32 denominator — matching upstream even when finite weights sum beyond FP32 range. Selection and reverse lookup share the same PMF, and the rounded `u * n` product is reused for both index and residual ([C sampling](../c/src/core/sampling.c), [LL sampling](../ll/lib/math/sampling.ll)).
- **Environment-map 2D CDFs (FP32):** Rows and columns accumulate sequentially in FP32 and divide directly rather than multiplying by pre-rounded reciprocals ([v4o sampling](../v4o/src/pbrt/util/sampling.h), [C# distributions](../cs/src/Pbrt/Util/Sampling.Distributions.cs), [C sampling](../c/src/core/sampling.c), [LL lights](../ll/lib/core/lights.ll)). Sampled coordinates `(i + u) / n` are **not** clamped back into the chosen bin when rounding lands on the next bin edge (e.g., `[0, 1, 0, 0]` at `u = 1 - 2⁻²⁴` returns `0.5` with sample PDF `4` while `PDF(0.5, y)` reads bin `2` and returns `0`), matching upstream return values and octahedral wrapping rules.

<a id="transport-followup"></a>
### SPPM Determinism & Thread-Count Invariance

- **Ordered deposits.** All eight CPU renderers trace 64 photons per block, up to 128 blocks per batch. Replay adds each contribution in photon order at the configured `Float` precision. If a block exceeds 4,096 deposits, the renderer discards its partial log and retraces the whole block in order. It accumulates directly if the buffer is unavailable. See the [v4 implementation](../v4/src/pbrt/cpu/integrators.cpp) and [repeatability checks](../tools/check_sppm.py).
- **Material samples.** In these implementations, `--force-diffuse` estimates photon reflectance with a separate stream keyed by the photon seed, photon index and pass. This preserves the samples when workers change or a block is retraced. Earlier builds could use the last camera sample on the worker, so existing forced-diffuse SPPM images can change even at one thread.
- **Search radius.** All eight renderers require a finite, positive SPPM `radius`. Zero and negative values now produce a scene error before rendering. Omitting `radius` still selects 1.
- **Grid arithmetic.** In these implementations, an SPPM pass without a visible point retains its camera contribution and iteration number. Grid indices stay in range even for very distant photons. The grid resolution can saturate without changing the physical search radius. When squaring the radius or scaling the flux would overflow or underflow, the renderer rescales the calculation. The `photon-grid/*` scenes include independent camera-light controls.
- **Photon deposits.** In these implementations, a visible point can cover multiple grid cells in the same hash bucket. Each list entry stores its integer cell coordinates. Only the matching cell reaches the distance test, so a photon intersection contributes at most once to each visible point. A later bounce can contribute again. The grid includes its upper face and accounts for rounding in coordinate subtraction. The distance test and radiance calculation use the original search radius. See [#290](https://github.com/csjune/pbrt-ports/issues/290).
- **Photon paths.** Share the wavelength (base 3) and time (base 5) per pass. The default photon budget is the cropped pixel count. Each bounce samples the lobe, then the 2D direction, then roulette. All eight CLIs reject SPPM with `Film "spectral"` before rendering, including scenes without contributing light. The v4 diagnostic identifies the integrator declaration.

<a id="p2-followup"></a>
<a id="p3-p4-followup"></a>
## Key Parity Milestones & Known Residual Limits

| Milestone | Scope | Summary |
|---|---|---|
| `ISS-08` | `v4o` | Historical GCC contracted endpoint (830.000061035 nm, zero PDF). **Superseded** by `febff7e` matching the uncontracted [pinned CPU inverse](../v4/src/pbrt/util/sampling.h). |
| `ISS-15`·`16` | `v4o`, `cs` | Added deterministic chunked SPPM deposit replay and pre-render `SpectralFilm` rejection (matching `c` and `ll`) |
| `ISS-19` | `c` | Made nested `ObjectInstance` inside `ObjectBegin` fatal ([scene.c](../c/src/scene/scene.c)), added zlib `FDICT=1` rejection regression, and documented unsupported constraints in [c/README.md](../c/README.md) |
| `ISS-20` | `v4o`, `cs`, CI | Added 32-bit overflow guard on MLT `bootstrapWeights`; the historical `Tri8` FMA shear was **superseded** by `511378b` |
| `ISS-22` | `v4o`, `c`, `ll` | Automated Release PGO vs non-PGO parity verification ([check_release_pgo.py](../tools/check_release_pgo.py)): 12 full-frame renders across 4 scenes matched bitwise (16,829,520 pixel pairs, 0 diffs, 0 NaN/Inf) |
| `ISS-25` | `v4o`, `cs`, `c`, `ll` | Unified all ports on shared embedded 64³ RGB2Spec LUTs (`data/rgbspectrum/*.bin`) with bitwise table parity |
| `ISS-62` | `v4`, `v4o`, `c` | Unified `-ffp-contract=off` on GCC and Clang ≥ 14 and switched `c/` to global `-ffp-contract=off` with explicit `cf_fma`, `v3_dot_y_first`, and `v3_norm_y_first` |
| `ISS-34`–`65` | Original five | Added FP64 (`FLOAT_AS_DOUBLE`) modes across `c/` and `ll/`, propagated upstream precision/algorithm fixes across all ports (including `ll/` textured area lights), and enforced strict CLI parity checks |

### Known Residual Differences & Reproducibility Limits

- **Rounding and path divergence.** A last-bit change near a roulette or MLT acceptance threshold can alter later samples. The [CPU math checks](V4_PARITY_TESTS.md#cpu-math) cover the current kernels. CI checks the final pixels of each MLT seed. A [separate trace](https://github.com/csjune/pbrt-ports/issues/218) compares individual acceptance decisions. Earlier Clang and GCC comparisons reported 1–2 ULP differences on some synthetic scenes. In an earlier `lml-ext` bilinear interpolation comparison, about 24% of random inputs in `[0, 1)` differed from v4 by up to 3 ULP (maximum absolute error `1.79e-7`).
- **Upstream FP32 limits intentionally preserved:** EWA filtering overflows on extreme `~10³⁸` HDR texels during 1×1 mip reduction; low-spp wide Lanczos filters can produce tiny weight sums (`~2⁻²³`) and large spikes (never clamped or dropped); AliasTable weights summing beyond FP32 max can zero individual PMFs; adjacent FP32 CDF entries can round to the same value.
- **Parallel atomic accumulation:** Film splats and parallel displaced-vertex normal sums use atomic operations (FP64 for film splats) to prevent lost updates and lower rounding sensitivity, but do not guarantee cross-thread summation order on arbitrary scenes.
- **Reference FP64 tests:** `25a92cf` failed [15 of 475 tests](CPU_PREFLIGHT.md#reference-unit-tests) in two Clang 23 builds, including the two historically reported cases. Reference [test-only fixes](CPU_PARITY.md#reference-tests) at `00e1cdb` brought the full FP64 suite to 475/475.
- **Image comparison hygiene:** `imgtool diff` accumulates differences and squares in FP64. Always tally NaN/Inf before computing means, and distinguish bitwise equality from numerical equality (e.g., `+0.0` vs `-0.0` or printed decimal rounding) rather than judging parity from a single low-spp mean or MAE.

<a id="validation"></a>
## Verification Scope & Commands

See [V4_PARITY_TESTS.md](V4_PARITY_TESTS.md) for the complete defect-to-test index and `check_path_parity.py` reproduction flags. Use separate non-PGO directories for both modes (configure v4o with `-DPBRT_PGO_MODE=OFF`). [Release PGO verification](../tools/check_release_pgo.py) is a separate operation. Run both reference suites even if one fails:

```sh
# 1. Unit tests — FP32 and FP64
v4/build/pbrt_test
v4/build-double/pbrt_test
ctest --test-dir v4o/build -R '^pbrt_unit_test$' --output-on-failure
ctest --test-dir v4o/build-double -R '^pbrt_unit_test$' --output-on-failure
dotnet test cs/Pbrt.sln -c Release
dotnet test cs/Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
make -C cpp PGO=0 all
make -C cpp PGO=0 FLOAT_AS_DOUBLE=1 all
make -C zig test
make -C zig FLOAT_AS_DOUBLE=1 test
make -C c PGO=0 apps test check-zero-crt
make -C c PGO=0 FLOAT_AS_DOUBLE=1 apps test check-zero-crt
(cd ll && python3 tools/gen_tables.py && lml lint && lml test && make PGO=0 && python3 tests/check_packages.py)
(cd ll && lml lint && make PGO=0 FLOAT_AS_DOUBLE=1 && make PGO=0 FLOAT_AS_DOUBLE=1 test)
make -C minst all
python3 tools/check_minst_cli.py --check-libraries minst/build
make -C minst FLOAT_AS_DOUBLE=1 all
python3 tools/check_minst_cli.py --check-libraries --fp64 minst/build-double

# 2. Shared CLI & parity checks (set PORT and REF to distinct CPU builds of the same precision)
python3 tools/check_parity_cli.py "$PORT" -v
python3 tools/check_parity_cli.py "$PORT" --reference "$REF" --strict -v
python3 tools/check_path_parity.py "$PORT" "$REF"
python3 tools/check_path_parity.py "$PORT" "$REF" --exact --compare-mix --compare-functions --seeds 2 --spp 32
python3 tools/check_film_cli.py --check-camera-errors c/build/pbrt ll/build/pbrt
python3 ll/tests/check_film.py ll/build/pbrt
python3 tools/check_portal_bdpt.py c/build/pbrt ll/build/pbrt
python3 tools/check_sppm.py "$REF"
python3 tools/check_sppm.py v4o/build/pbrt
python3 tools/check_sppm.py "$PORT"
python3 tools/check_transport_cli.py "$PORT"
python3 tools/check_function.py "$PORT"  # add --double for an FP64 renderer
python3 tools/check_surface_cli.py "$PORT"
python3 tools/check_mesh_cli.py "$PORT"
python3 tools/check_rgb_tables.py "$REF_TABLE_CPP" "$PORT_TABLE_CPP_OR_BIN"
```

These checks verify unit behavior, CLI contracts, finiteness, determinism, and first-divergence regressions. They do not prove bitwise equivalence across arbitrary compilers, CPU instruction sets, math libraries, or full production scenes.
