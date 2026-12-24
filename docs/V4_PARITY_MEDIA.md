# VolPath Media Paths: Surface, Homogeneous, Grid, and NanoVDB Verification

[Coating, spectral tables & night BDPT fixes](V4_PARITY_COATING.md) · [Test index](V4_PARITY_TESTS.md) · [Triangle area lights](V4_PARITY_TRIANGLES.md) · [Previous sampling & media check](V4_PARITY_SAMPLING.md) · [Scene generator & reference harness](../tools/check_path_parity.py)

> Follow-up: With the [coating, spectral table, and night BDPT fixes](V4_PARITY_COATING.md), the 7 coating cases unresolved below (`cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, `cc_flat`) now also pass on all four ports, reaching 48/48 on the self-generated path suite. The numbers below reflect revision `7138c14`.

**Result:** All five medium paths that previously failed on all four ports (`fog_surface`, `homogeneous`, `grid_point`, `grid`, and external `nanovdb`) now pass on all four ports. Upstream v4 `5345b61` was not modified. The previous revision `a09774e` and fixed revision `7138c14` (external package `lml-ext` `c80292a`) were compared under the same CPU FP32, non-PGO configuration. This is not an official performance benchmark or a full-resolution 19-scene check.

## Initial Divergences and Fixes

1. **Surface reflection and homogeneous room (`fog_surface`, `homogeneous`).** Adding a rough conductor surface (`fog_surface`, depth 2) to the point light and homogeneous fog exposed rounding-order differences against upstream CPU in `SurfaceInteraction` `wo` normalization, `Reflect`, and GGX `Sample_wm`. Flipping the last bit of the reflected direction splits the next medium collision point and shadow RNG sequence. All four ports now match the `y`-first FMA normalization of surface `wo` and normals, FMA `Reflect`, and the hemisphere stretching and FMA order in `Sample_wm`.
2. **Uniform grid and inverse-transformed rays (`grid_point`, `grid`).**
   - Matched `Point3fi` origin error and `y`-first FMA direction transformation in `Transform::ApplyInverse(Ray, Float *tMax)`. Introducing spurious error for a ray originating at exactly `(0, 0, 0)` shifts `tMax` and the first grid entry point.
   - Switched `DDAMajorantIterator` cell-boundary intersection distances from reciprocal multiplication to direct division, and matched upstream `SampleT_maj` by still consuming one exponential distance and RNG sample on zero-length boundary segments.
   - Unified `SampledGrid` trilinear interpolation to `(1 - t) * a + t * b`, and matched the LL parser's `RenderFromObject` matrix re-inversion and quadric `wo` normalization to upstream.
3. **NanoVDB, disk, environment map, and infinite lights (`nanovdb`, downscaled `bunny-cloud` 24×16, 128 spp, `maxdepth 8`).**
   - **NanoVDB trilinear interpolation and majorant grid:** Unified upstream NanoVDB's `Z → Y → X` FMA trilinear order (C# `SampleTrilinearExact`, C `nanovdb.c`, and removing `contract nsz` in `lml-ext` `c80292a`). Matched C and LL majorant-grid construction to upstream `NanoVDB::Map::applyInverseMapF(Vec3R)` (`double` subtraction and z-multiply followed by `float` FMA) and the `int(i0 - 1) .. int(i1 + 1)` range.
   - **Removed shortcuts:** Removed the achromatic (`FastExp`-skipping) and affine index-ray shortcuts in `NanoVDBMedium::SampleT_maj` across v4o, C#, C, and LL so every event evaluates `FastExp`, `renderFromMedium.ApplyInverse(ray(t))`, and `worldToIndexF` exactly as upstream does.
   - **Disk, EqualArea, vector transform, and triangle:** Matched `Disk::BasicIntersect` FMA hit point, `EqualAreaSquareToSphere` `FMA(-r, r, 1/2)` and `(cosPhi * r) * rad`, `Transform::Apply/ApplyInverse(Vector3f)` `y`-first FMA, and C# `Triangle::InteractionFromVertices` `y`-first normal and `wo` normalization.
   - **Infinite-light endpoint FMA:** Upstream GCC fuses `pLight = ctx.p() + wi * (2 * sceneRadius)` into `FMA(wi, 2 * sceneRadius, ctx.p())` in `SampleLi` for `DistantLight`, `UniformInfiniteLight`, `ImageInfiniteLight`, and `PortalImageInfiniteLight`. Unfused rounding in Clang, C#, C, and LL differed by 1 ULP, splitting the `VolPathIntegrator::SampleLd` shadow seed `RNG(Hash(lightRay.o), Hash(lightRay.d))`. All four ports now use explicit FMA.
   - **C/LL environment maps and C volume shadow / disk error:** Matched pixel averaging (`/ 3.0f`) and unnormalized `wi` in C and LL `ImageInfiniteLight`. In C, updated `volpath_sample_ld` to keep `SpawnRayTo`'s unnormalized direction and `1 - ShadowEpsilon` as upstream does instead of normalizing, added `Point3fi` outward rounding (`round_hit_bounds`) to `pbrt_disk_intersect` and `cylinder_si_from_hit`, and applied Arm `optimized-routines` (MIT) polynomials to `c_fast_sincosf` for `|x| <= 2*pi` to match glibc `sincosf` and LL bit-for-bit.

Key implementations: [v4o media](../v4o/src/pbrt/media.h) · [lights](../v4o/src/pbrt/lights.h) · [shapes](../v4o/src/pbrt/shapes.h) · [math](../v4o/src/pbrt/util/math.cpp) · [transforms](../v4o/src/pbrt/util/transform.h) · [scattering](../v4o/src/pbrt/util/scattering.h), [C# media](../cs/src/Pbrt/Media.cs) · [NanoVDB](../cs/src/Pbrt/Util/NanoVDB.cs) · [lights](../cs/src/Pbrt/Lights.cs) · [shapes](../cs/src/Pbrt/Shapes.cs) · [transforms](../cs/src/Pbrt/Util/Transform.cs) · [scattering](../cs/src/Pbrt/Util/Scattering.cs), [C media](../c/src/geo/media.c) · [NanoVDB](../c/src/codec/nanovdb.c) · [lights](../c/src/geo/lights.c) · [shapes](../c/src/geo/shapes.c) · [paths](../c/src/integrators/path.c) · [math](../c/src/sys/math.h), [LL media](../ll/lib/core/media.ll) · [lights](../ll/lib/core/lights.ll) · [VolPath](../ll/lib/integrators/volpath.ll) · [Wavefront](../ll/lib/integrators/wavefront.ll) · [linear algebra](../ll/lib/math/linalg_shims.ll), and `lml-ext` `c80292a`.

## Re-comparison with Identical Inputs

The reference configuration is 24×16, 1 thread, and linear RGB FP32 PFM decoded MAE. The existing diagnostic threshold `MAE ≤ 1e-5` is unchanged. `nanovdb` is the external downscaled `bunny-cloud` (24×16, 128 spp, `maxdepth 8`); the remaining self-generated scenes were measured at 32 spp (seed 0) and 128 spp (seeds 0–3).

### Seed 0 (self-generated scenes 32 spp, `nanovdb` 128 spp): previous (`a09774e`) → fixed (`7138c14`)

| Scene | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| `fog_surface` | 0.000337459 → 5.27992e-9 | 0.000359228 → 9.77444e-9 | 0.000364034 → 3.49408e-8 | 0.000367012 → 3.65601e-8 |
| `homogeneous` | 0.000909613 → 1.30211e-8 | 0.00250760 → 2.29427e-8 | 0.00187286 → 9.87218e-8 | 0.00208320 → 1.03568e-7 |
| `grid_point` | 0.00679008 → 2.48484e-9 | 0.00190615 → 4.14447e-9 | 0.00545379 → 1.50557e-8 | 0.00681895 → 1.57621e-8 |
| `grid` | 0.0362944 → 2.53591e-8 | 0.0137231 → 4.56251e-8 | 0.0413026 → 1.64825e-7 | 0.0431888 → 1.78293e-7 |
| `nanovdb` (128 spp) | 0.00792386 → 1.30255e-6 | 0.0100499 → 8.53803e-7 | 0.0167484 → 5.51317e-7 | 0.0151718 → 1.35043e-6 |
| `fog_point` control | 2.44907e-9 | 4.27766e-9 | 1.55078e-8 | 1.64726e-8 |
| `fog_area` control | 6.10008e-9 | 1.01031e-8 | 3.53717e-8 | 4.14046e-8 |

### 128 spp, seeds 0–3: MAE between 4-seed averaged images (max single-seed MAE in parentheses)

| Scene | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| `fog_surface` | 4.09657e-9 (5.77630e-9) | 9.01390e-9 (1.33950e-8) | 3.64778e-8 (4.67674e-8) | 3.90058e-8 (4.68863e-8) |
| `homogeneous` | 1.20207e-8 (2.39605e-8) | 2.03036e-8 (2.33704e-8) | 1.12650e-7 (1.60348e-7) | 1.25684e-7 (1.64786e-7) |
| `grid_point` | 1.59505e-9 (2.18845e-9) | 3.57224e-9 (4.16427e-9) | 1.47739e-8 (1.56732e-8) | 1.62806e-8 (1.65023e-8) |
| `grid` | 1.69821e-8 (2.23841e-8) | 3.75132e-8 (4.35587e-8) | 1.58666e-7 (1.69643e-7) | 1.79891e-7 (1.83231e-7) |
| `nanovdb` | 1.43121e-6 (1.64492e-6) | 9.87554e-7 (1.20145e-6) | 5.64089e-7 (6.05004e-7) | 1.35238e-6 (1.39036e-6) |
| `fog_point` | 1.54665e-9 (2.04576e-9) | 3.37796e-9 (3.96297e-9) | 1.43939e-8 (1.52055e-8) | 1.60043e-8 (1.61110e-8) |
| `fog_point_two` | 2.96657e-9 (4.84296e-9) | 7.54941e-9 (1.25017e-8) | 2.94673e-8 (4.31573e-8) | 2.95814e-8 (3.84251e-8) |
| `fog_point_six` | 4.32864e-9 (8.57593e-9) | 1.04131e-8 (1.62957e-8) | 4.00098e-8 (5.42924e-8) | 4.02136e-8 (5.20866e-8) |
| `fog_area` | 4.75807e-9 (5.98650e-9) | 8.35906e-9 (9.90015e-9) | 3.43551e-8 (3.65787e-8) | 4.23523e-8 (4.32022e-8) |
| `fog_tri_single` | 1.75876e-9 (2.13509e-9) | 3.51560e-9 (4.08788e-9) | 1.62900e-8 (2.11136e-8) | 1.88747e-8 (2.32463e-8) |
| `fog_tri_pair` | 3.01811e-9 (3.74388e-9) | 6.08917e-9 (7.27838e-9) | 2.97765e-8 (3.89425e-8) | 3.41889e-8 (4.22394e-8) |
| `fog_clear` | 1.10078e-8 (1.34549e-8) | 1.85806e-8 (2.21521e-8) | 7.48488e-8 (7.99312e-8) | 9.32179e-8 (9.48848e-8) |
| `fog_absorption` | 3.18475e-9 (4.35163e-9) | 7.37837e-9 (8.62003e-9) | 3.09925e-8 (3.29789e-8) | 3.10420e-8 (3.17738e-8) |

- 13 media/control scenes × 4 seeds × 5 binaries (including upstream) = **260 images (299,520 FP32 channel values)** with **0** NaNs or infinities. Per-seed port comparisons passed **208/208**, with an overall max single-seed MAE of `1.64492e-6`.
- Across all 48 [self-generated path cases](../tools/check_path_parity.py) (32 spp, seed 0), all four ports passed **41/48**. The remaining 7 were solely the separate coated-material paths (`cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, `cc_flat`).
- This does not mean final images are bit-identical to upstream or equivalent across all full-resolution, night BDPT, or coated scenes.

## Regression Tests and Reproduction

| Test commit confirming failure | Follow-up fix commit | What it verifies |
|---|---|---|
| `cadcb6c` | `b644257` | Rough conductor `Sample_wm`, `Reflect`, and surface `wo` normalization (`fog_surface`, `homogeneous`) |
| `848e2bc` | `2f5afdf` | `ApplyInverse(Ray, tMax)` origin error, boundary DDA, and trilinear interpolation (`grid_point`, `grid`) |
| `e535fce` (`lml-ext` `a604861`) | `7138c14` (`lml-ext` `c80292a`) | Disk FMA, EqualArea FMA, vector transforms, `ImageInfiniteLight`, infinite-light `pLight` FMA, NanoVDB trilinear/majorant, C volume shadow/sincosf/disk error (`nanovdb`) |

Full unit and shared regression totals (at `7138c14`, non-PGO):
- Unit tests: v4o **503/503**, C# FP32 **601/601**, C# FP64 **535 passed, 15 skipped**, C **153/153**, LL **179/179** (lint 75 files 0 errors, package checks, Zero-CRT `make PGO=0` passed), `lml-ext` **114/114** (lint 45 files 0 errors), Python harness tests **8/8** passed.
- [Shared CLI check](../tools/check_parity_cli.py): **104/104** passed on all four ports.

Non-PGO executable SHA-256 digests used for verification:
- Upstream `v4` (`5345b61`): `a80ddcaa586bc1ad82c5af6b94d25919e083c4f986ff45d47384f2336f30badf`
- `v4o`: `18bc0c7b23c7499570d2d9256fb3e129ed0eec75b4c1c3741a75ad6f47d5a23e`
- `cs`: `Pbrt.Cmd` `a1bf1aa88587a146746b6240875758e1cea79f09448d7610b5fe1a08d1b4b04f`, `Pbrt.dll` `5dada7b68bc9461e0aec84f456d251b07c6ef3c296c5898fac36af3dfea8cd0d`
- `c`: `8eabad456ec4563658cb06d485f704753d30491ea8e936266ce7a0db6434381c`
- `ll`: `4e9719e10fc38d0fc5f3d0da4a4d8601c2e3b58156848dfa9488e30f284949e9`

```sh
# PORT: corresponding non-PGO port executable. REF: unmodified CPU v4 executable.
# SCENES: path to local pbrt-v4-scenes checkout.
python3 tools/check_parity_cli.py "$PORT" -v
for args in '--spp 32 --seeds 1' '--spp 128 --seeds 4'; do
    python3 tools/check_path_parity.py "$PORT" "$REF" --threads 1 $args \
        --case fog_surface --case homogeneous --case grid_point --case grid \
        --case fog_point --case fog_area
done
python3 tools/check_path_parity.py "$PORT" "$REF" --threads 1 --seeds 4 \
    --scenes "$SCENES" --case nanovdb
python3 -m unittest discover -s tools -p test_parity.py
```
