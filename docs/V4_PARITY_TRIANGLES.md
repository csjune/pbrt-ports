# VolPath Triangle Area Lights: First Direct Lighting and Shadow Ray Verification

[Test index](V4_PARITY_TESTS.md) · [Previous check](V4_PARITY_SAMPLING.md) · [Scene generator & reference harness](../tools/check_path_parity.py)

**Result:** `fog_area`, which previously failed on all four ports, now passes on all four ports. Upstream v4 `5345b61` was not modified. The previous revision `b4d18d9` and fixed revision `7f8b970` were compared under the same CPU FP32, non-PGO configuration. This is not an official benchmark or a large-scene result.

## Initial Divergences and Fixes

1. **Medium → triangle.** Stripped the floor, walls, and sphere from `fog_area` to create `fog_tri_pair`, and added `fog_tri_single` with a single triangle to isolate light selection as well. On the single triangle, comparing upstream and the previous v4o across 7,220 identical medium position and sample inputs produced 4,605 differing light positions, 999 differing PDFs, and 4,536 differing shadow directions; all normals matched. Upstream `VolPathIntegrator::SampleLd` hashes the offset ray origin and **unnormalized** direction to seed transmittance random numbers, so even tiny position differences diverge into different RNG sequences.
2. **Light position and interval.** Matched the upstream CPU FP32 rounding order for spherical triangle dot products, normalization, angles, and tangents. The position adds the final term via FMA to the weighted sum of the first two vertices. The third weight for position error is `(1-b0)-b1`, not the returned `b2`. Excluding the 12 of 7,220 single-triangle samples that fell back to area sampling, replaying the remaining 7,208 spherical samples produced 1,115 Z-coordinate mismatches when the final term was rounded separately, and 0 when FMA was applied.
3. **Separate propagation bug in LL.** Even after passing function-level tests, LL VolPath discarded the sampled normal and position error and used the unoffset endpoint. As in `SpawnRayTo`, it now offsets the origin first and then offsets the light endpoint toward that position. This applies to medium starts, surface starts, and restarts after crossing a medium boundary. Incomplete-PDF handling remains the same as Path. Single-triangle MAE dropped from `0.00996687` (sample fix only) to `1.83441e-8` (after the propagation fix).
4. **Surface → triangle.** An intermediate build that matched only medium sampling still failed on the existing `fog_area`. All 5,916 medium shadow directions in v4o matched, but 54 of 1,788 floor/wall samples differed. Matched the rounding order for surface-only cosine weights `{b,b,a,c}`: normal dot product, linear distribution inversion, interpolation between the two rows, and bilinear PDF. Both forward triangle sampling and inverse PDF evaluation use the same weight calculation. The existing `0.01` floor and area-sampling fallback condition are unchanged. Shared vector and bilinear sampling helpers were not modified.
5. **Shading direction and area sampling.** Even with identical shadow directions, the shading unit vector `wi` is computed separately. In the intermediate v4o build, `wi` differed in 152 cases on the single triangle and 1 case on the area-sampled PDF; on two triangles, 175 and 3 cases, respectively. Matched the dot-product order for the triangle incident direction and the squared distance used in the area PDF.

Key implementations: [v4o sampling](../v4o/src/pbrt/util/sampling.cpp) · [lights](../v4o/src/pbrt/lights.cpp), [C# sampling](../cs/src/Pbrt/Util/Sampling.cs) · [shapes](../cs/src/Pbrt/Shapes.cs), [C shapes](../c/src/geo/shapes.c) · [lights](../c/src/geo/lights.c), [LL spherical sampling](../ll/lib/core/spherical_triangle.ll) · [lights](../ll/lib/core/lights.ll) · [rays](../ll/lib/core/ray_interaction.ll) · [VolPath](../ll/lib/integrators/volpath.ll).

## Re-comparison with Identical Inputs

The reference configuration is 24×16, Sobol, VolPath max depth 1, 1 thread. Linear RGB FP32 PFM outputs were decoded and compared by mean absolute channel difference (MAE). The existing diagnostic threshold `MAE ≤ 1e-5` is unchanged.

### 32 spp, seed 0: previous → fixed

| Scene | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| `fog_tri_single` | 0.00797873 → 2.26232e-9 | 0.00939330 → 4.05241e-9 | 0.0102979 → 1.66374e-8 | 0.0106546 → 1.83441e-8 |
| `fog_tri_pair` | 0.0140574 → 4.32040e-9 | 0.0177202 → 7.48757e-9 | 0.0178766 → 2.95923e-8 | 0.0183582 → 3.26525e-8 |
| `fog_area` | 0.0173339 → 6.02247e-9 | 0.0222784 → 1.00319e-8 | 0.0229423 → 3.54246e-8 | 0.0233236 → 4.15534e-8 |
| `fog_point` control (MAE unchanged) | 2.44907e-9 | 4.27766e-9 | 1.55444e-8 | 1.64726e-8 |

### 128 spp, seeds 0–3: MAE between seed-averaged images

| Scene | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| `fog_tri_single` | 1.75876e-9 | 3.51560e-9 | 1.62529e-8 | 1.88747e-8 |
| `fog_tri_pair` | 3.01811e-9 | 6.08917e-9 | 2.96746e-8 | 3.41889e-8 |
| `fog_area` | 4.75969e-9 | 8.38049e-9 | 3.44670e-8 | 4.23127e-8 |
| `fog_point` | 1.54665e-9 | 3.37796e-9 | 1.44072e-8 | 1.60043e-8 |

- Checked that differences were not canceled by averaging: individual image checks passed **80/80** across both configurations, with max MAE `4.31505e-8`. Zero NaNs or infinities across all **100 images** (20 reference, 80 port).
- Paired actual 32 spp samples **only between upstream and v4o** using a separate diagnostic build. After the same valid-contribution check, there were 0 mismatches in light position, error, normal, PDF, or `wi` across 7,220 single-triangle, 7,220 two-triangle, and 7,910 surface-included samples (5,916 medium, 1,994 surface). Shadow origin and direction bit mismatches were also **0/22,350**. This exhaustive trace was not run on the other three ports.
- This does not mean final images are bit-identical to upstream or unbiased across all scenes. This scope covers only the four scenes above. The other 11 failing cases from the previous report, night BDPT, NanoVDB, and full-resolution renders were not re-evaluated here.

## Regression Tests and Reproduction

| Test confirming failure before fix | Follow-up fix | What it verifies |
|---|---|---|
| `5c4b72e`, `fe64bd3` | `e3eced3`, `a3fde1b`, `e373748` | Spherical triangle sampling, light position, and position error |
| `c4c4754` | `e611983` | LL live VolPath pixel `(16,4)` red: `0.02253997` → near upstream `0.02718697` |
| `719c420` | `62693ab`, `0a551c6` | Surface cosine weights, PDF, and tilted normals |
| `84c577f` | `7f8b970` | v4o live area-light unit direction and area-fallback PDF |

Targeted triangle/light checks passed: 9 in v4o, 22 in C# FP32, 23 in C media/lights, all 175 base tests in LL, and 8 Python harness tests. LL lint and the non-PGO Zero-CRT build also passed. This is not a rerun of the full test suite on all four ports.

```sh
# PORT: corresponding non-PGO port executable. REF: unmodified CPU v4 executable.
for args in '--spp 32 --seeds 1' '--spp 128 --seeds 4'; do
    python3 tools/check_path_parity.py "$PORT" "$REF" --threads 1 $args \
        --case fog_tri_single --case fog_tri_pair --case fog_area --case fog_point
done
python3 -m unittest discover -s tools -p test_parity.py
```
