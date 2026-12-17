# Cross-Port Optimization Matrix

Feature-by-feature comparison of CPU performance and memory optimizations across the four optimized ports in this repository (`cs/`, `v4o/`, `c/`, `ll/`), compared against upstream [`mmp/pbrt-v4`](https://github.com/mmp/pbrt-v4) (`v4/`).

**Scope:** CPU implementations at `90b7a5d`. A checkmark means a port implements the technique, not that it uses identical code, sampling distributions, or storage. See [precision-sensitive paths](#precision-sensitive-paths) for the differences that affect comparisons.

**Legend:** `✅` Implemented · `⚠️` Partial / alternative implementation · `❌` Not implemented · `➖` Not applicable

> The [19-scene benchmark](README.md#5-way-benchmark) at `90b7a5d` includes bilinear PLY intersections and FP32 mipmap reductions. The [higher-spp checks](README.md#higher-spp-spot-checks) distinguish crop-level luminance differences from whole-image averages.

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
      <td>Post-BVH original <code>mesh-&gt;p</code> vertex array drop <em>(future)</em></td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td>Requires proving that no shading, sampling, or fallback path still reads the original positions.</td>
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
      <td>CPU Path/VolPath ray-differential skip + <code>!hasMedia</code> fast path + const spectrum pre-bake</td>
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
      <td>Primary-ray 4/8-wide Ray Packet traversal <em>(future)</em></td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td>Coherent camera-ray packet traversal not yet implemented in any port</td>
    </tr>
    <tr>
      <td rowspan="5"><strong>Textures &amp; Media</strong></td>
      <td>Compact U8/Half MIPMap storage and parallel pyramid construction</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">⚠️</td>
      <td><code>c/</code> filters in FP32 before encoding each stored level. <code>ll/</code> builds a linear FP32 pyramid first, then re-encodes U8 levels; Half and Float inputs retain FP32 levels.</td>
    </tr>
    <tr>
      <td>Image environment sampling without Half PDF quantization</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>v4o/</code> keeps the compensated PDF in <code>Float</code> even for Half images. <code>ll/</code> packs linear RGB and map density in one 16-byte FP32 texel.</td>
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
      <td>Release builds use Clang 23 ThinLTO in <code>v4o/</code> and <code>c/</code>, and LLVM 23 Full LTO in <code>ll/</code>.</td>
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
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td><code>cs/</code> uses .NET 11 Dynamic PGO. The native builds do not use static training profiles or BOLT.</td>
    </tr>
  </tbody>
</table>

## Precision-sensitive paths

### Geometry and light sampling

- **PLY quads.** The [LLVM scene loader](ll/lib/scene/parser.ll) uses the mixed triangle/quad reader for ordinary and emissive PLYs. Geometric displacement still operates on triangles, as in upstream PBRT. For a warped patch with `z = u × v`, a center ray hits `z = 0.25`; either diagonal split would give `0` or `0.5`.
- **Area emitters.** In `ll/`, spheres, disks, cylinders and bilinear patches use their intersection geometry for light sampling. A quadric samples object area and accounts for the transform. A patch samples uniform `(u,v)`, so its area PDF is `1 / |∂P/∂u × ∂P/∂v|`. The 3×3 patch area estimate is for light selection, **not** the PDF at a hit. [Direct lighting](ll/lib/core/lights.ll) and [bidirectional transport](ll/lib/integrators/bdpt.ll) share this [local area calculation](ll/lib/core/shapes.ll).
- **Environment maps.** Compact source images do not justify rounding a computed PDF to Half. The [C++ regression](v4o/src/pbrt/lights_test.cpp) compares `SampleLi` and `PDF_Li` for a Half environment. The [LLVM regressions](ll/tests/test_parity_fixes.ll) also check direct visibility against a nonuniform map, area PDFs away from the patch center, and sampled light probabilities against the PMF.

### Sampling, shading and filtering

- **Interval search.** [C sampling](c/src/core/sampling.c) narrows sorted lookups to 16 candidates, then compares two in-bounds vectors. Selecting the last entry `≤ x` skips zero-mass CDF runs. [Tests](c/tests/test_core_optics.c) cover ties, ZSobol cache boundaries and BSSRDF interpolation order.
- **Measured materials and subsurface scattering.** `c/` shares angular lookups across wavelengths and defers BSSRDF construction until transmission. The interior 4×4 spline path preserves the order of profile and PDF products. Probe intersections use reservoir sampling rather than a fixed hit cap.
- **MIPMap generation.** The [C pyramid builder](c/src/core/texture.c) and [LL U8 path](ll/lib/io/image.ll) use unquantized linear FP32 reductions, trading temporary memory for correct coarse levels. Feeding rounded U8 or Half results back into the next reduction changes the average. [LL rounding and alpha tests](ll/tests/test_io.ll), [C pyramid tests](c/tests/test_tex_film.c) and [deep texture tests](c/tests/test_path.c) cover both filtering and its eligibility checks.
- **Volumes.** The [LLVM distance sampler](ll/lib/math/sampling.ll) accepts uniforms through `OneMinusEpsilon` (`1 − 2⁻²⁴`), not `0.9999`. This preserves the exponential tail in VolPath, Wavefront and specialized NanoVDB tracking. `c/` and `ll/` use double precision for the normalized Planck calculation before returning FP32 spectra.

## Measurement scope

The following **C-only** A/B isolates `28bfa5e` against `27d8eda`, before the later precision changes. Times are median render seconds from three alternating runs per binary at 16 threads. Decoded pixels matched the baseline in these comparisons.

| Scene | SPP | `27d8eda` | `28bfa5e` | Render time reduction |
|---|---:|---:|---:|---:|
| `explosion` | 32 | 12.967 | 11.546 | 10.96% |
| `head` | 128 | 13.165 | 12.346 | 6.22% |
| `sportscar` | 32 | 14.840 | 14.218 | 4.19% |

At `90b7a5d`, the 19-scene geometric mean wall-time ratios to upstream were 0.645 for C#, 0.410 for C++, 0.378 for C and 0.416 for LL. For `bistro`, the median time outside rendering was 1.59 s in C and 6.52 s in LL. This residual includes scene setup and output; it is not a direct measurement of BVH construction.

## Unimplemented Future Candidates

- **Post-BVH `mesh->p` vertex drop**: Release original triangle vertex buffers on non-emissive meshes only when all remaining consumers can use packed data. Measure the RSS change separately.
- **Static PGO / BOLT**: Add optional profile-guided build targets for Clang 23 / LLVM 23 (`v4o/`, `c/`, `ll/`).
- **Primary-ray packets**: Coherent 4/8-wide camera-ray packet traversal for CPU cache efficiency.
