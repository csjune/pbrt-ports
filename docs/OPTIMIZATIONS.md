# Cross-Port Optimization Matrix

See the [LLVM 23 toolchain, literal and code-generation audit](LLVM23.md) for the non-PGO patch comparison.

## Current CPU implementations

The reference is the parent repository’s [pinned `v4` fork](V4_REFERENCE.md), not a floating upstream branch. These are implementation choices, **not measured rankings**. All eight support FP32 and FP64. This table describes the usual Linux x64 CPU builds; specific paths depend on precision and hardware.

| Renderer | CPU geometry path | Render CLI Vertex Drop | Runtime | Release training / non-PGO control |
|---|---|---|---|---|
| [v4](../v4/src/pbrt/cpu/aggregates.cpp) | Reference CPU BVH | Not passed | C++17 + platform libraries | Reference Release, no training |
| [v4o](../v4o/README.md) | MBVH8, Tri8 | On | C++20 + platform libraries | LLVM static PGO / `-DPBRT_PGO_MODE=OFF` |
| [cpp](../cpp/README.md) | MBVH8, Tri8, independent allocator and math | On | Zero-CRT C++20 | LLVM static PGO / `PGO=0` |
| [C#](../cs/README.md) | MBVH8, SIMD | On | .NET 11 | Runtime tiering and Dynamic PGO, no offline training |
| [C](../c/README.md) | CWBVH8, Tri8 | On | Zero-CRT C23 | LLVM static PGO / `PGO=0` |
| [LL](../ll/README.md) | MBVH8, Tri8 | On | Zero-CRT LLVM IR | LLVM static PGO / `PGO=0` |
| [Zig](../zig/README.md) | CWBVH8, Tri8 / AlphaTri8 | On | Zero-CRT Zig | ReleaseFast, no offline training |
| [Minst](../minst/README.md) | MBVH8, Tri8 | On | Zero-CRT Minst | `OPT=O3`, no offline training |

- **Storage and precision:** Eight-way bounds are conservative; the table does not imply that FP64 uses FP32-packed nodes. For example, [Zig](../zig/src/geo/bvh.zig) uses unquantized FP64 bounds. A retained fallback or area emitter may require the original positions even when compaction is enabled.
- **Arithmetic:** Sharing an acceleration structure does not imply identical shading math. [cpp](../cpp/src/pbrt/util/sampling.cpp) uses a dedicated FP32 spherical-triangle half-chord reduction. The [seven ports](PRECISION.md) use common RGB table bytes and explicit polynomial FMA, not a fused visible-wavelength inverse. The [standalone Lab fitters](CPU_PARITY.md#numerical-contracts-and-tests) now agree across both runtime families.
- **Comparison:** The [earlier seven-renderer measurements](CPU_PARITY.md) used **no native PGO training**. C# still uses its normal Release runtime. A [seven-way plan](../tools/README.md) needs a new output directory; five-way timings and checkpoints are not inputs. The timing plan excludes Minst. No historical speedup below is extrapolated to `cpp`, `zig` or `minst`.

## Historical feature matrix

**Scope:** `1780485` and the four optimized CPU ports then available (`cs/`, `v4o/`, `c/`, `ll/`). The [follow-up experiments](#follow-up-experiments) are separate from the `90b7a5d` benchmark. The matrix records presence of each technique, not identical sampling or storage.

**Legend:** `✅` Implemented · `⚠️` Partial / alternative implementation · `❌` Not implemented · `➖` Not applicable

See [Numerical Precision & Parity Policy](PRECISION.md) for the current floating-point policy, film accumulation, rendering math, and cross-port parity fixes, and [Regression Tests by CPU Port Defect](V4_PARITY_TESTS.md) for the CLI parity harnesses and defect-to-test index. The optimization matrix below summarizes implementation features, not proof of numerical equivalence.

## Summary Table

<table>
  <thead>
    <tr>
      <th align="left">Category</th>
      <th align="left">Optimization</th>
      <th align="center"><code>cs/</code> (.NET 11)</th>
      <th align="center"><code>v4o/</code> (C++20)</th>
      <th align="center"><code>c/</code> (Zero-CRT C23)</th>
      <th align="center"><code>ll/</code> (LLVM 23 IR)</th>
      <th align="left">Notes</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td rowspan="11"><strong>BVH &amp; Geometry</strong></td>
      <td>8-wide quantized BVH (<code>CWBVH8</code> / <code>MBVH8</code>) + AVX2 watertight <code>Tri8</code></td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>128B 2-cache-line nodes + 288B SoA <code>Tri8</code> vertex blocks; compact outlined traversal + stackless leaf-only root</td>
    </tr>
    <tr>
      <td>Inline traversal stack with an overflow path</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Keep common rays on the stack. Grow storage for deep traversals rather than dropping pending nodes; <code>v4o/</code> starts with 256 entries and <code>ll/</code> with 128.</td>
    </tr>
    <tr>
      <td>Dedicated <code>AlphaTri8</code> SoA leaf (inline UV + alpha sidecar)</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Avoids generic primitive fallback on alpha-masked foliage/meshes</td>
    </tr>
    <tr>
      <td>64B 1-cache-line <code>HotCurve</code> + parent-indexed curve ingestion</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Pre-blossomed control points and parent-indexed batches. <code>v4o/</code> materializes curve segments for mixed generic leaves and owns them for the lifetime of the accelerator.</td>
    </tr>
    <tr>
      <td>64B 1-cache-line inline <code>HotBLP</code> / <code>HotQuad</code> leaf</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Non-displaced PLY quads remain bilinear. <code>c/</code> computes the three compensated intersection coefficients in parallel, keeps both roots and defers the error bound until a candidate survives.</td>
    </tr>
    <tr>
      <td>2-level TLAS/BLAS instancing + inline <code>HotInstance</code></td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Transform rays into a shared prototype BLAS. <code>cs/</code> specializes instances containing one to four alpha-tested triangles.</td>
    </tr>
    <tr>
      <td>Deferred <code>SurfaceInteraction</code> construction (closest hit only)</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Evaluates shading normals/partials at most once per ray; unmanaged raw winner in <code>cs/</code> (zero hot write barriers)</td>
    </tr>
    <tr>
      <td>Parallel SAH BVH2 + parallel CWBVH8 collapse + parallel displacement</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Multi-threaded top-frontier binning, 32B indexed build nodes (<code>v4o/</code>), LPT subtree scheduling, BFS displace</td>
    </tr>
    <tr>
      <td>O(1)-scratch in-place parallel Hoare BVH partitioning</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>2-pass chunk-local Hoare + parallel misplaced-range AVX2 swaps across all 4 ports (zero full-size scratch buffer)</td>
    </tr>
    <tr>
      <td>Low-RSS geometry &amp; BVH build cleanup</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Compact prim refs, destructive/consume builds, staged large BLAS builds, early temp frees</td>
    </tr>
    <tr>
      <td>Release redundant vertex positions after BVH construction</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Enabled by default in all four CPU render CLIs. Opt out with <a href="#render-time-mesh-compaction"><code>--no-compact-meshes</code></a>. Emitters and generic triangle references keep their positions.</td>
    </tr>
    <tr>
      <td rowspan="5"><strong>Shading &amp; Math</strong></td>
      <td>Full-importance <code>LightBVH</code> 2-wide SIMD with precomputed sibling constants</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>64-bit branch trails preserve deep light paths. Sampling and PMF evaluation share the same importance calculation, using square root and division for inverse lengths.</td>
    </tr>
    <tr>
      <td>4-wide SIMD <code>SampledSpectrum</code> arithmetic</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>Vector128&lt;float&gt;</code> / <code>__m128</code> / <code>&lt;4 x float&gt;</code> / <code>f32x4</code> hero-wavelength math</td>
    </tr>
    <tr>
      <td>RGB sigmoid spectrum evaluation</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Evaluate four wavelengths together with square root and division, not a hardware reciprocal-square-root estimate plus one Newton step.</td>
    </tr>
    <tr>
      <td>4-lobe SIMD <code>HairBxDF</code> + pre-baked melanin attenuation</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Vectorized lobes (<code>R</code>, <code>TT</code>, <code>TRT</code>, <code>TRRT+</code>). <code>c/</code> and <code>ll/</code> retain small exponential tails instead of cutting them off at −88.</td>
    </tr>
    <tr>
      <td><code>Diffuse</code> world-space fast path + deferred/compact <code>LayeredBxDF</code> + 4-wide <code>FrComplex</code></td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Skips frame transforms on diffuse, defers expensive layered PDF past visibility, prepared per-hit shading (<code>ll/</code>)</td>
    </tr>
    <tr>
      <td rowspan="5"><strong>Integrator &amp; Sampling</strong></td>
      <td>CPU Path/VolPath ray-differential skip + vacuum shadow tests + const spectrum pre-bake</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Skip differentials only when filtering is unnecessary. In <code>c/</code>, exceeding the analysis depth of 16 keeps differentials enabled.</td>
    </tr>
    <tr>
      <td>CPU tiled Wavefront integrator (<code>--wavefront</code>)</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Cache-resident SoA per-tile ray queues on CPU</td>
    </tr>
    <tr>
      <td>8-dimensional transposed SIMD Sobol + pixel/Morton sampler cache</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>c/</code> caches permuted ZSobol pixel digits for the first 64 dimensions, keyed by Morton prefix. The sample-dependent digits are still evaluated for every sample.</td>
    </tr>
    <tr>
      <td>Lock-free per-tile <code>RGBFilm</code> flush</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Eliminates per-sample atomic/mutex contention during film splatting</td>
    </tr>
    <tr>
      <td>Primary-ray packet traversal</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td>No shipped packet path. The <a href="#primary-ray-packets">four-ray C experiment</a> did not reduce render time.</td>
    </tr>
    <tr>
      <td rowspan="5"><strong>Textures &amp; Media</strong></td>
      <td>Compact U8/Half MIPMap storage and parallel pyramid construction</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">⚠️</td>
      <td><code>c/</code> filters in FP32 before encoding each stored level. <code>ll/</code> builds a linear FP32 pyramid first, then stores U8 levels (byte-copying an unchanged base); Half and Float inputs retain FP32 levels.</td>
    </tr>
    <tr>
      <td>Image environment sampling without Half PDF quantization</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>v4o/</code> keeps the compensated PDF in <code>Float</code> even for Half images. <code>ll/</code> packs linear RGB and the unnormalized map weight in one 16-byte FP32 texel, retaining row integrals for v4’s two-stage sample PDF.</td>
    </tr>
    <tr>
      <td>NanoVDB <code>ReadAccessor</code> reuse + 2-leaf boundary fast path + achromatic tracking</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Keep the 64³ NanoVDB majorant. <code>c/</code> checks the full spectrum for achromatic eligibility; <code>ll/</code> shares distance sampling with VolPath and Wavefront.</td>
    </tr>
    <tr>
      <td>Inline zero-alloc 3D DDA <code>RGBGridMedium</code> majorant iterator</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Stack-allocated SIMD-initialized 3D DDA empty-voxel skipping without heap or virtual overhead</td>
    </tr>
    <tr>
      <td>Parallel asset, texture and PLY loading</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>cs/</code> budgets 128 MiB for texture decoding. <code>ll/</code> reads ordinary PLYs in parallel and merges patches serially; emissive PLYs load synchronously to bind area lights.</td>
    </tr>
    <tr>
      <td rowspan="5"><strong>Runtime &amp; Build</strong></td>
      <td>Transparent Huge Pages (<code>madvise(MADV_HUGEPAGE)</code>) for large allocations</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Page-aligned <code>MADV_HUGEPAGE</code> on dense &ge; 2 MiB BVH/mesh/texture allocations on Linux across all 4 ports</td>
    </tr>
    <tr>
      <td><code>preserve_all</code> calling convention for hot NanoVDB probes</td>
      <td align="center">➖</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Cold NanoVDB leaf-miss/boundary probes preserve caller registers (<code>preserve_allcc</code> / <code>__attribute__((preserve_all))</code>)</td>
    </tr>
    <tr>
      <td>Native link-time optimization (LTO)</td>
      <td align="center">➖</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Clang/LLVM 23 Release builds default to Full LTO in all three native ports. ThinLTO is selectable with <code>LTO=thin</code> in C or <code>PBRT_USE_THIN_LTO=ON</code> in v4o.</td>
    </tr>
    <tr>
      <td>Zero-CRT / no shared library dependencies</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Check <code>NeededLibraries: []</code> for <code>c/</code> and <code>ll/</code>. The other ports use the .NET runtime or native shared libraries.</td>
    </tr>
    <tr>
      <td>Profile-guided optimization (PGO)</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>.NET 11 Dynamic PGO in C#. Native Linux Release builds train locally by default via Clang CMake (C++) or Make (C and LL). BOLT remains off. See <a href="#profile-guided-builds">image checks and limitations</a>.</td>
    </tr>
  </tbody>
</table>

## Precision-sensitive paths

### Geometry and light sampling

- **PLY quads.** The [LLVM scene loader](../ll/lib/scene/parser.ll) uses the mixed triangle/quad reader for ordinary and emissive PLYs. Geometric displacement still operates on triangles, as in upstream PBRT. For a warped patch with `z = u × v`, a center ray hits `z = 0.25`; either diagonal split would give `0` or `0.5`.
- **Area emitters.** LL uses the intersection geometry for quadric and patch emission. For [bilinear patches](../ll/lib/core/spherical_rectangle.ll), distinguish the area Jacobian, nonuniform parameter sampling and the rectangular solid-angle branch. The area estimate for light selection does not replace the conditional PDF.
- **Environment maps.** Compact source images do not justify rounding a computed PDF to Half. The [C++ regression](../v4o/src/pbrt/lights_test.cpp) compares `SampleLi` and `PDF_Li` for a Half environment. The [LLVM regressions](../ll/tests/test_parity_fixes.ll) also check direct visibility against a nonuniform map, area PDFs away from the patch center, and sampled light probabilities against the PMF.

### Sampling, shading and filtering

- **Interval search.** [C sampling](../c/src/core/sampling.c) narrows sorted lookups to 16 candidates, then compares two in-bounds vectors. Selecting the last entry `≤ x` skips zero-mass CDF runs. [Tests](../c/tests/test_core_optics.c) cover ties, ZSobol cache boundaries and BSSRDF interpolation order.
- **Measured materials and subsurface scattering.** `c/` shares angular lookups across wavelengths and defers BSSRDF construction until transmission. The interior 4×4 spline path preserves the order of profile and PDF products. Probe intersections use reservoir sampling rather than a fixed hit cap.
- **MIPMap generation.** The [C pyramid builder](../c/src/core/texture.c) and [LL U8 path](../ll/lib/io/image.ll) use unquantized linear FP32 reductions, trading temporary memory for correct coarse levels. Feeding rounded U8 or Half results back into the next reduction changes the average. [LL rounding and alpha tests](../ll/tests/test_io.ll), [C pyramid tests](../c/tests/test_tex_film.c) and [deep texture tests](../c/tests/test_path.c) cover both filtering and its eligibility checks.
- **Vacuum transport.** [C VolPath](../c/src/integrators/path.c) can skip medium work on a vacuum segment, but must not dispatch to Path when the medium store is empty. VolPath uses balance MIS and draws a roulette variate even after the first surface bounce. The [regression](../c/tests/test_path.c) checks v4 image regions and pixel identity with and without an unused medium declaration.
- **Volumes.** The [LLVM distance sampler](../ll/lib/math/sampling.ll) accepts uniforms through `OneMinusEpsilon` (`1 − 2⁻²⁴` in FP32). This preserves the exponential tail in VolPath, Wavefront and specialized NanoVDB tracking. [C](../c/src/core/spectrum.c) and [LL](../ll/lib/math/spectrum.ll) evaluate normalized Planck spectra in the selected precision.

### LL image accuracy

The fixes below address image-accuracy differences independently of timing.

- **Non-power-of-two images.** The [upstream resize](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.cpp#L208-L315) filters in linear light with four normalized windowed-sinc taps (radius and tau 2) on each axis. `4e08fbb` replaces the generic bilinear resize in [LL](../ll/lib/io/image.ll), preserving negative horizontal lobes until the vertical pass and applying the image wrap mode at the boundary. The [tests](../ll/tests/test_io.ll) distinguish the filter from bilinear interpolation, early clipping, and encoding alpha as sRGB. Power-of-two images do not go through this resize.
- **Where the difference showed up.** The two 422×900 textures on `Puerta 01` affect reflectance and bump mapping. In an isolated mesh check under the original sky (64 spp, seed 11), mean luminance Δ on a fixed door mask went from −1.286% to +0.176%. With the full scene at 2048 spp, the same 2,916 pixels out of 9,216 averaged +2.062% → +0.340% across five seeds. These are center-hit material labels, not a decomposition of all camera paths. On the glass mask, mean RGB RMSE was nearly unchanged (0.002613 → 0.002615).
- **Texture footprints.** The [LL lookup](../ll/lib/io/image.ll) measures the largest normalized UV derivative against the longer side of the mip pyramid for point, bilinear and trilinear filtering. Trilinear filtering stays on level zero below LOD 1. Using the short side for one axis selected overly detailed levels on rectangular leaf textures in `landscape`. EWA still receives the full Jacobian. [Rectangular texture tests](../ll/tests/test_io.ll) cover RGB and scalar lookups.
- **Image lights.** [Spectral reconstruction](../ll/lib/core/lights.ll) uses the source gamut and illuminant, including ACES2065-1 with D60, rather than converting the RGB values to sRGB first. The [environment tests](../ll/tests/test_parity_fixes.ll) cover direct and packed samples.
- **Bilinear patches.** The `sportscar` floor exposed self-intersections. Both [direct and BVH intersections](../ll/lib/core/shapes_ext.ll) use the original ray direction and the four corners for the near-hit bound. [Tests](../ll/tests/test_phase6.ll) check that rejecting a root within that bound does not discard a valid second root.
- **Vertex normals.** The [loader](../ll/lib/scene/parser.ll) preserves the length of each inverse-transpose normal. Normalizing before interpolation changed reflection directions on `sanmiguel` glass. The [geometry tests](../ll/tests/test_parity_fixes.ll) include unequal lengths and identity and nonuniform transforms.
- **Specular differentials.** [Path](../ll/lib/integrators/path.ll) and [VolPath](../ll/lib/integrators/volpath.ll) carry auxiliary camera rays through null interfaces and chains of specular triangle reflections and transmissions, even when the glass itself has no texture. Triangle normal derivatives also contribute to bump mapping. Non-triangle specular hits, scattering and invalid differentials end propagation; subsequent textured hits use the camera approximation when available. [Tests](../ll/tests/test_core.ll) check the projected footprint and outgoing ray directions.

## Measurement scope

The following **C-only** A/B isolates `28bfa5e` against `27d8eda`, before the later precision changes. Times are median render seconds from three alternating runs per binary at 16 threads. Decoded pixels matched the baseline in these comparisons.

| Scene | SPP | `27d8eda` | `28bfa5e` | Render time reduction |
|---|---:|---:|---:|---:|
| `explosion` | 32 | 12.967 | 11.546 | 10.96% |
| `head` | 128 | 13.165 | 12.346 | 6.22% |
| `sportscar` | 32 | 14.840 | 14.218 | 4.19% |

At `90b7a5d`, the 19-scene geometric mean wall-time ratios to upstream were 0.645 for C#, 0.410 for C++, 0.378 for C and 0.416 for LL. For `bistro`, the median time outside rendering was 1.59 s in C and 6.52 s in LL. This residual includes scene setup and output; it is not a direct measurement of BVH construction.

## Follow-up experiments

These are **within-port** comparisons, not a new five-way ranking. Timings use the same i9-12900K in performance mode, 16 threads, a 1-spp warmup and three timed runs per configuration with rotating order. Ratios are geometric means of per-scene median times divided by the corresponding baseline (lower is better). Image comparisons use finite, decoded linear RGB, not EXR file bytes. Small timing differences need not be repeatable.

### CPU profiles and LL texture setup

`SIGPROF` sampled the whole process, including scene setup. Each cell is the share of samples in a selected hot function, **not** the fraction of wall time a change would save. Profiling was separate from timing; inlining and unmapped addresses, especially in the JIT, affect attribution.

| Scene (spp) | C# | C++ | C | LL |
|---|---|---|---|---|
| `sportscar` (8) | SAH subtree build 22.6% | Bilinear intersection 15.2% | Bilinear intersection 22.3% | `angle_dd` 23.3% |
| `bistro` (4) | BVH traversal 6.7% | BVH traversal 13.7% | BVH traversal 16.1% | Image format conversion 47.3% |
| `explosion` (8) | NanoVDB sampling 10.2% | ZSobol index 9.3% | NanoVDB tracking 16.5% | VolPath tile worker 17.6% |

In `8599671`, LL skips re-encoding **only** an unchanged U8 base level. Width, height and channel count must all match; every reduction still uses linear FP32. Against `90b7a5d` at 4 spp, median wall time fell from **9.268 to 6.721 s** on `bistro`. `pavilion-day` (4.903 → 4.909 s) and `sanmiguel` (4.657 → 4.617 s) barely changed. All nine comparisons matched, as did a separate render at the published spp for each scene.

**Texture setup across ports.** [C#](../cs/src/Pbrt/Util/Image.cs), [v4o](../v4o/src/pbrt/util/image.cpp), [C](../c/src/core/texture.c) and [LL](../ll/lib/io/image.ll) all have a path that retains or copies eligible unchanged U8 base texels rather than re-encoding them. They also all have four-tap windowed-sinc enlargement, but format, ownership, unchanged-axis handling and scratch storage differ. This is not a guarantee of bitwise agreement across ports.

`1780485` uses a single coordinate remap per horizontal tap for LL RGB and RGBA, instead of three or four. It keeps the original FP32 multiply and add order **within** each channel. Other channel counts use the scalar path. The [lane test](../ll/tests/test_io.ll) compares each component with a separate scalar resize. Decoded RGB before and after the optimization matched exactly in five 96×96, 64-spp door checks (seed 11, two threads): diffuse with and without bump mapping and coated diffuse under a constant light, plus diffuse and coated diffuse with bump mapping under the original sky. No speedup was measured.

### C exponential and LTO

[Four-lane `c_exp4f`](../c/src/sys/math.h) in `8666c88` uses the scalar binary64 range reduction and FMA order, with scalar fallback for exceptional inputs. A sweep of all 2³² FP32 input patterns on x86-64-v3 matched `c_expf` bit for bit. This tests equivalence to the scalar implementation, not correct rounding against a mathematical oracle. [Unit tests](../c/tests/test_main.c) exercise boundary and mixed lanes.

Against scalar ThinLTO on `hair` (2 spp), `explosion` (8), `disney-cloud` (4), `sportscar` (8) and `ganesha` (8):

| Change in isolation | Wall | Render | Matching renders |
|---|---:|---:|---:|
| SIMD, ThinLTO (at the time) | 0.9883× | 0.9898× | 15/15 |
| Scalar, Full LTO | 0.9684× | 0.9711× | 15/15 |

The combined SIMD + Full LTO build also matched on all five scenes. The isolated speedups are not additive. C and v4o now default to Full LTO. With Clang 23, v4o disables implicit contraction in Release LTO builds (explicit FMA and SIMD remain enabled). The prior `-ffp-contract=fast` made pixels depend on the LTO mode. With the new settings, both C and v4o matched their respective ThinLTO builds on eight 176×176 crops at 8 spp, seed 31 (`bmw-m6`, `bunny-cloud`, `head`, `villa`, `sportscar`, `explosion`, `hair`, `ganesha`). This was an image check, not a timing run.

### Render-time mesh compaction

Vertex Drop (`--compact-meshes`) is **on by default** in all seven port CLIs. Use `--no-compact-meshes` to retain original positions. The last flag wins. `--stats` reports the selected option, not how many meshes qualified. Library defaults are unchanged.

After the CPU BVH is built, eligible meshes can release their indexed positions. Shading reads the original vertex coordinates from the winning opaque or alpha-tested lane. Keep the same flag setting across ports when comparing them. The upstream `v4` reference is unchanged.

| Port | When positions can be released |
|---|---|
| [C#](../cs/README.md#render-time-mesh-compaction) | An FP32 MBVH8 batch with no area lights or generic triangle references gets a position-free view. The GC can reclaim the array once no other owner or cache refers to it. |
| [v4o](../v4o/README.md#render-time-mesh-compaction) | A complete non-emissive triangle slab in a CPU MBVH8 without fallback triangle references releases its share of the position buffer. The last owner frees it. |
| [cpp](../cpp/src/pbrt/scene.cpp) | Only complete non-emissive CPU mesh slabs when an MBVH8 no longer retains simple or fallback triangles. |
| [Zig](../zig/src/geo/bvh.zig) | `canDropMeshPositions` checks area-light and generic references after Tri8/AlphaTri8 packing. [Scene construction](../zig/src/scene/scene.zig) applies this to root and instance BVHs. |
| [C](../c/README.md#render-time-mesh-compaction) | A scene-owned mesh with no area light or generic triangle references can release its positions. |
| [LL](../ll/README.md#render-time-mesh-compaction), [Minst](../minst/src/single/scene/scene.ms) | A finalized MBVH8 must have packed every triangle in that tree. Non-emissive meshes in the top level and each shared object prototype are considered separately. |

**Correctness check, not a benchmark.** The [CLI regression check](../tools/check_mesh_cli.py) verifies the default, both explicit settings and flag order on the same scene. With compaction enabled and disabled, decoded RGB matched bit for bit **within each port** and all channels were finite. The checks used 48×48 images, one worker and seed 31: the [opaque, alpha, emitter and instance scene](../ll/tests/data/compact-meshes.pbrt) in CPU and wavefront modes, a mixed triangle/sphere scene with BVH and KdTree, and a 100-triangle scene spanning multiple blocks. C#, v4o and LL each ran all five pairs; C# FP64 also ran the first four as fallback checks. The test does not imply pixel equality between ports.

### C mesh compaction

The following measurements are for **C only** (`c994e41`), not estimates for the other ports. [Regression tests](../c/tests/test_scene.c) cover shading, alpha, emitters and instances.

| Scene | After setup, MB (off → on) | Peak, MB (off → on) | Peak test spp |
|---|---:|---:|---:|
| `ganesha` | 516 → 487 | 892 → 892 | 4 |
| `bistro` | 4,321 → 4,226 | 4,558 → 4,558 | 2 |
| `sanmiguel` | 1,199 → 1,113 | 1,404 → 1,374 | 2 |
| `kroken` | 30,626 → 27,942 | 32,860 → 30,564 | 1 |

Setup RSS is one `/proc` reading at the scene-ready message at 1 spp. Peak is the maximum sampled RSS across three timed runs, in decimal MB. Releasing memory after construction cannot undo a peak already reached during the build.

The first three scenes matched in every run. Independent `kroken` runs differed even with compaction **off**. To isolate the change, a paired test rendered the same BVH at 1500×1500, 4 spp, released eligible positions, reset the film and rendered again. All 2,250,000 RGB pixels matched.

**Repeatability follow-up.** The original variation was independent of compaction. C now sums vertex normals in face order (`a378758`), uses the same refinement order for large displaced meshes on one or many workers (`1942ff0`), and fixes the BVH partition and emission boundaries independently of worker count (`feaf768`). See the [PLY](../c/tests/test_codec_geo.c) and [BVH](../c/tests/test_geo_bvh.c) regressions. Separate `kroken` runs at 1 spp, seed 0, matched on all 2,250,000 RGB pixels at 1, 8 and 16 threads.

## Profile-guided builds

**Original three-port default (`553ebb6`).** [Release builds](../tools/README.md#automatic-release-pgo) use static LLVM PGO in C, LL and v4o (native, single-config Linux Clang Release). They train on two self-contained surface and volume scenes and ship a renderer without counters. BOLT is a separate, disabled post-link experiment. On LLVM 23.1.7, the new defaults matched each port's non-PGO Full LTO baseline in all 12 full-frame RGB comparisons: `bmw-m6` (8 spp), `bunny-cloud` (4), `head` (16) and `villa` (4), seed 0, four P-cores, Vertex Drop on. No NaN or infinity was found. The v4o control used conservative FP. This is an accuracy check, **not** a timing result for the bundled training scenes.

**Re-verification (`ISS-22`).** After the P1–P3 parity, CLI and `v4o` `Tri8` shear FMA fixes, all three native Release PGO builds again passed [check_release_pgo.py](../tools/check_release_pgo.py) and matched their same-FP unprofiled baselines bit for bit in all 12 full-frame RGB comparisons (same four scenes and spp, seed 0, six physical P-cores `0,1,2,3,6,7`, `--nthreads 6`, `--compact-meshes`, 0 NaN/Inf; `v4o` control built with `PBRT_PGO_MODE=OFF` and `PBRT_CONSERVATIVE_FP=ON`).

**Separate Full LTO experiment.** Revision `a343ae8` used custom training (`ganesha`, `explosion`, `sportscar`), not the bundled workloads. We measured four builds per port on the four held-out scenes above, five runs each (240 valid renders). Each port's decoded RGB was identical across its four builds and all repeats. Time reductions below are geometric means of per-scene median ratios; positive is faster. The BOLT comparison uses the actual relocation-bearing PGO input as its control, not the ordinary PGO build.

| Port | PGO vs plain: render | PGO vs plain: wall | BOLT vs PGO input: render | BOLT vs PGO input: wall |
|---|---:|---:|---:|---:|
| C | 6.08% | 5.52% | 0.01% | 0.06% |
| LL | 4.40% | 4.55% | 0.21% | 0.08% |
| v4o | 3.25% | 3.71% | &lt;0.01% | 0.14% |

BOLT's additional effect was small relative to run-to-run variation (maximum time CV 0.756%). The historical five-way tables have not been remeasured with Release PGO.

### Earlier experiments

`67b02ef` supports emitting a relocation-bearing PGO input for all three native ports. This is not a combined performance result; the following experiments measured each technique separately. See [C and LL instructions](../tools/README.md) and the [C++ CMake example](../v4o/README.md#optional-pgo-build-example-clang). Training used 256×256 crops of `ganesha`, `explosion` and `sportscar` at 4 spp, 8 threads. Evaluation used full frames of **different** scenes: `bmw-m6` (8 spp), `bunny-cloud` (4), `head` (16) and `villa` (4), with the timing protocol above.

| Experiment | Paired baseline | Wall | Render | Matching renders |
|---|---|---:|---:|---:|
| C IR PGO | Ordinary ThinLTO | 0.9417× | 0.9431× | 12/12 |
| LL IR PGO | Ordinary Full LTO | 0.9675× | 0.9380× | 12/12 |
| C BOLT | Static input with relocations | 0.9854× | 0.9916× | 12/12 |
| LL BOLT | Static input with relocations | 1.0537× | 0.9738× | 12/12 |

C PGO uses the renderer's actual object order, not sorted filenames. The C and LL training binaries write profile data to descriptor 9; the optimized binaries have neither training instrumentation nor shared library dependencies. BOLT used `ext-tsp` and `hfsort+` with function splitting. Compare to the exact uninstrumented relocation-bearing input, **not** the ordinary build.

**C++ caveat.** The initial `v4o` PGO build failed three light-probability tests and none of its 12 images matched the first ordinary build render for each scene. BOLT matched the relocation input on three scenes, but `bmw-m6` varied between runs. These trials are not evidence for a production speedup.

`725eb22` keeps the [importance kernel](../v4o/src/pbrt/lightsamplers.h) out of line so sampling and PMF evaluation cannot independently contract different operations. The [tests](../v4o/src/pbrt/lightsamplers_test.cpp) now require exact probability agreement. All 470 tests passed with and without PGO, under both FP settings. This does not guarantee identical renders: in 176×176 crops at 8 spp, seed 31, default-FP PGO still differed on `bunny-cloud`, `head` and `villa` at one thread. With `PBRT_CONSERVATIVE_FP=ON` in both builds, those three matched at both one and eight threads. `bmw-m6` still varied: at one thread, 81 pixels differed between ordinary repeats and 75 between PGO and the first ordinary render. At eight threads those counts were 76 and 87.

**Follow-up.** `408d38f` replaced the process-specific material addresses in the mix sampler with an [ordered pair of scene-name hashes](../v4o/src/pbrt/bsdfs_test.cpp). The `bmw-m6` crop then matched across three one-thread and two 16-thread runs. As of `452642e`, both PGO modes enable conservative FP, and Clang tracks changes to the merged profile even when its filename is unchanged. With a new training run, all 471 tests passed and the same four crops matched the repeated conservative non-PGO renders at both one and eight threads, including `bmw-m6`. This comparison is not against the default FP build.

## Primary-ray packets

A C Wavefront prototype grouped four camera rays only while they followed one common interior child. It resumed ordinary traversal on divergence and retained scalar tails and the media path. Hit results matched for 10,000 test rays. Odd-sized 87×89 crops at 5 spp also matched with and without compaction.

At 4 spp on `ganesha`, `sportscar`, `bmw-m6` and `sanmiguel`, all 12 packet renders matched `--wavefront` in the same binary. The render-time ratio was **1.0003×** and wall time **1.0309×**. With no demonstrated benefit, this prototype is not shipped.
