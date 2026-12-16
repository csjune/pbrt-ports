# Cross-Port Optimization Matrix

Feature-by-feature comparison of CPU performance and memory optimizations across the four optimized ports in this repository (`cs/`, `v4o/`, `c/`, `ll/`), compared against upstream [`mmp/pbrt-v4`](https://github.com/mmp/pbrt-v4) (`v4/`).

**Legend:** `✅` Implemented · `⚠️` Partial / alternative trade-off · `❌` Not implemented · `➖` N/A for runtime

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
      <td rowspan="10"><strong>BVH &amp; Geometry</strong></td>
      <td>8-wide quantized BVH (<code>CWBVH8</code> / <code>MBVH8</code>) + AVX2 watertight <code>Tri8</code></td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>128B 2-cache-line nodes + 288B SoA <code>Tri8</code> vertex blocks; compact outlined traversal + stackless leaf-only root</td>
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
      <td>Pre-blossomed control points + quantized <code>u</code> range; parent-indexed batches avoid expanded curve arrays</td>
    </tr>
    <tr>
      <td>64B 1-cache-line inline <code>HotBLP</code> / <code>HotQuad</code> leaf</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Inline 64B bilinear patch leaves with alpha-test &amp; deferred SI across all 4 ports</td>
    </tr>
    <tr>
      <td>2-level TLAS/BLAS instancing + inline <code>HotInstance</code></td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Direct ray transform into shared prototype BLAS with compact raw-hit BLAS traversal</td>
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
      <td align="center">⚠️</td>
      <td align="center">✅</td>
      <td align="center">⚠️</td>
      <td align="center">✅</td>
      <td><code>v4o/</code> &amp; <code>ll/</code> partition in-place; <code>cs/</code> &amp; <code>c/</code> use a ping-pong buffer (<code>c/</code> frees it before <code>BVH2</code> page-faulting)</td>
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
      <td><code>Tri8</code> already embeds vertex positions; dropping <code>mesh-&gt;p</code> on non-emissive meshes saves ~1.7 GiB steady RSS on <code>kroken</code></td>
    </tr>
    <tr>
      <td rowspan="4"><strong>Shading &amp; Math</strong></td>
      <td>Full-importance <code>LightBVH</code> 2-wide SIMD with precomputed sibling constants</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Exact upstream directional/normal cone importance in <code>Sample</code> &amp; <code>PMF</code> with decoded sibling-pair constants</td>
    </tr>
    <tr>
      <td>4-wide SIMD <code>SampledSpectrum</code> + vectorized <code>FastExp4</code></td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>Vector128&lt;float&gt;</code> / <code>__m128</code> / <code>&lt;4 x float&gt;</code> / <code>f32x4</code> hero-wavelength math</td>
    </tr>
    <tr>
      <td>4-lobe SIMD <code>HairBxDF</code> + pre-baked melanin attenuation</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Vectorized longitudinal/azimuthal lobes (<code>R</code>, <code>TT</code>, <code>TRT</code>, <code>TRRT+</code>)</td>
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
      <td>Skips differentials when no filtered textures exist; bypasses media dispatch in vacuum scenes</td>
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
      <td>Bit-exact 8-wide transposed direction-matrix Sobol + <code>FastOwen8</code> + per-pixel Morton/Halton metadata cache</td>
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
      <td rowspan="4"><strong>Textures &amp; Media</strong></td>
      <td>Compact <code>u8</code>/<code>f16</code> MIPMap + parallel pyramid + SIMD EWA/Bilerp + <code>IsPow2</code> wrap</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Zero-copy/pooled PNG→level-0 ingest, single-channel scalar filtering, up to 4x–5x texture RSS savings</td>
    </tr>
    <tr>
      <td>NanoVDB <code>ReadAccessor</code> reuse + 2-leaf boundary fast path + achromatic tracking</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Persistent cached accessor, single-axis 2-leaf trilinear, specialized non-emissive delta/ratio tracking</td>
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
      <td>Non-blocking parallel asset, texture, and PLY loading + streaming parser</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td>Bounded worker pools, SIMD PNG/Adler-32, streaming UTF-8 parser (<code>cs/</code>), parallel PLY/MIPMap</td>
    </tr>
    <tr>
      <td rowspan="4"><strong>Runtime &amp; Build</strong></td>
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
      <td>LTO / aggressive inlining / Zero-CRT (<code>NeededLibraries: []</code>)</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td align="center">✅</td>
      <td><code>.NET 11</code> Dynamic Tiered PGO (<code>cs/</code>), Clang 23 ThinLTO (<code>v4o/</code>, <code>c/</code>), LLVM 23 Full LTO (<code>ll/</code>); <code>c/</code> &amp; <code>ll/</code> are Zero-CRT</td>
    </tr>
    <tr>
      <td>Profile-Guided Optimization (PGO) / BOLT <em>(future)</em></td>
      <td align="center">✅</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td align="center">❌</td>
      <td><code>.NET 11</code> enables Dynamic PGO by default; static PGO/BOLT not yet wired for <code>v4o/</code>, <code>c/</code>, <code>ll/</code></td>
    </tr>
  </tbody>
</table>

## Remaining Cross-Port Trade-offs

All portable runtime and micro-architectural optimizations are now aligned across `cs/`, `v4o/`, `c/`, and `ll/`. Only two structural trade-offs differ by design:

1. **O(1)-scratch in-place parallel Hoare BVH partition** — [`v4o/src/pbrt/cpu/aggregates.cpp`](v4o/src/pbrt/cpu/aggregates.cpp) and [`ll/lib/core/bvh.ll`](ll/lib/core/bvh.ll) partition in-place; [`cs/src/Pbrt/Cpu/MBVH8.cs`](cs/src/Pbrt/Cpu/MBVH8.cs) and [`c/src/geo/bvh.c`](c/src/geo/bvh.c) use a streaming ping-pong buffer (`c/` frees it prior to `BVH2` page-faulting so Peak RSS is unaffected).
2. **Dynamic vs. Static PGO** — `.NET 11` (`cs/`) enables Dynamic PGO automatically at runtime, whereas AOT native builds (`v4o/`, `c/`, `ll/`) intentionally omit scene-specific static PGO/BOLT profiles to keep cross-scene benchmarks fair.

## Unimplemented Future Candidates

- **Post-BVH `mesh->p` vertex drop**: Release original triangle vertex buffers on non-emissive meshes once `Tri8` blocks are packed (saves ~1.7 GiB steady-state RSS on `kroken`).
- **Static PGO / BOLT**: Add optional profile-guided build targets for Clang 23 / LLVM 23 (`v4o/`, `c/`, `ll/`).
- **Primary-ray packets**: Coherent 4/8-wide camera-ray packet traversal for CPU cache efficiency.
