# CPU correctness follow-up: shared paths and port-specific defects

The [eight-renderer scene comparison](#eight-renderer-scene-comparison) covers
the 19 production scenes in FP32 and FP64. For the earlier measurements,
see the [seven-renderer preflight](CPU_PREFLIGHT.md) and the
[seven-renderer accuracy report](CPU_ACCURACY_199.md). The original
follow-up used `28fdbfc` with CPU reference `00e1cdb` (test changes only
since `25a92cf`). See the [reference policy](V4_REFERENCE.md) and the
[parity test index](V4_PARITY_TESTS.md) for new checks.

## Reproducing current comparisons

Use the [live comparison instructions](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork)
and the `v4` submodule pinned in the checkout for new runs. Earlier tables
below describe the commits and sample budgets recorded with them. The fork
now uses ordered material names for mixture selection and distinguishes
camera dimensions from transport dimensions in the double-precision
wavefront sampler. A fixed seed can produce a different image from the
earlier revisions even when the scene file has not changed.

Linux x64 CI compares seven renderer pairs in FP32 and FP64. The full
matrix covers all eight implementations in 14 runs. It compares
v4o with the pinned v4, cpp with v4o, and C#, C, Zig, LL and Minst with cpp.
The [generated scenes](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork)
require exact RGB per seed. These checks are separate from the scene
measurements below and from the seven-renderer timing plan.

## Eight-renderer scene comparison

### Coverage follow-up

The [CPU coverage work](CPU_COVERAGE.md) also required **82 new renders**
of affected production inputs, covering 177,951,560 RGB pixels. Each matched
the existing v4 output at the same precision. The other 334 verified results
remain applicable, including all 52 reference images. This preserves the
two 26-frame hashes below. Profile hits and small test renders are tracked
separately from these 416 EXRs.

| Renderer | FP32 | FP64 | Rerendered | Reused |
|---|---:|---:|---:|---:|
| v4 | 26 refs | 26 refs | 0 | 52 |
| v4o | 26/26 | 26/26 | 10 | 42 |
| cpp | 26/26 | 26/26 | 10 | 42 |
| C# | 26/26 | 26/26 | 10 | 42 |
| C | 26/26 | 26/26 | 20 | 32 |
| Zig | 26/26 | 26/26 | 20 | 32 |
| LL | 26/26 | 26/26 | 6 | 46 |
| Minst | 26/26 | 26/26 | 6 | 46 |

The inputs below keep the original film and crop. Each precision has
19 primary inputs, three repeats at seed 0 and four alternate-seed runs.
A dash means all results for that scene were reused.

- **A** covers the [instance-leaf bounds fix](https://github.com/csjune/pbrt-ports/issues/386)
  in C and Zig at both precisions and the FP32 wide BVH in v4o, cpp and C#.
  Both pavilion scenes include a repeat.
- **B** covers the [face-index fix](https://github.com/csjune/pbrt-ports/issues/378)
  and [coordinate arithmetic](https://github.com/csjune/pbrt-ports/issues/380)
  in LL and Minst at both precisions. All 25 `kroken` channels were checked
  for each affected build.

| Input | Full film | Stored pixels | SPP | Seeds | Rerun group |
|---|---:|---:|---:|---|---|
| [bistro](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/bistro/bistro_vespa.pbrt) | 1920 × 1080 | 1920 × 1080 | 8 | 0 | — |
| [bmw-m6](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/bmw-m6/bmw-m6.pbrt) | 1400 × 1000 | 1400 × 1000 | 64 | 0 | — |
| [bunny-cloud](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/bunny-cloud/bunny-cloud.pbrt) | 1920 × 1080 | 1920 × 1080 | 16 | 0 | — |
| [bunny-fur](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/bunny-fur/bunny-fur.pbrt) | 1200 × 900 | 1200 × 900 | 8 | 0 | B |
| [disney-cloud](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/disney-cloud/disney-cloud.pbrt) | 1280 × 720 | 1280 × 720 | 8 | 0 | — |
| [explosion](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/explosion/explosion.pbrt) | 1300 × 1800 | 1300 × 1800 | 32 | 0, 1, 2 | — |
| [ganesha](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/ganesha/ganesha.pbrt) | 1440 × 1440 | 1440 × 1440 | 64 | 0, 1, 2 | — |
| [hair](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/hair/hair-blonde-50-bounces.pbrt) | 1024 × 1024 | 1024 × 1024 | 2 | 0 | — |
| [head](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/head/head.pbrt) | 1920 × 1080 | 960 × 594 | 128 | 0 twice | — |
| [kroken](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/kroken/camera-1.pbrt) | 1500 × 1500 | 1500 × 1500 | 4 | 0 | A, B |
| [landscape](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/landscape/view-0.pbrt) | 3840 × 2160 | 3840 × 2160 | 2 | 0 | A |
| [pavilion-day](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/barcelona-pavilion/pavilion-day.pbrt) | 1600 × 850 | 1600 × 850 | 32 | 0 twice | A |
| [pavilion-night](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/barcelona-pavilion/pavilion-night.pbrt) | 1600 × 850 | 1600 × 850 | 16 | 0 twice | A |
| [sanmiguel](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/sanmiguel/sanmiguel-courtyard-second.pbrt) | 1600 × 1100 | 1580 × 986 | 16 | 0 | A |
| [sportscar](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/sportscar/sportscar-sky.pbrt) | 1920 × 1080 | 1920 × 1080 | 32 | 0 | B |
| [sssdragon](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/sssdragon/dragon_10.pbrt) | 1366 × 1024 | 1366 × 1024 | 16 | 0 | — |
| [transparent-machines](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/transparent-machines/frame675.pbrt) | 1920 × 840 | 1920 × 840 | 16 | 0 | A |
| [villa](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/villa/villa-daylight.pbrt) | 1800 × 870 | 1800 × 870 | 32 | 0 | A |
| [zero-day](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572/zero-day/frame25.pbrt) | 1920 × 840 | 1920 × 840 | 16 | 0 | A |

The rerenders used the relevant code through
[a20f70fc](https://github.com/csjune/pbrt-ports/tree/a20f70fc0c545c4edd76cf443d4836ebe599029c).
All 19 original views use perspective cameras. The subsequent orthographic,
spherical and realistic lens corrections are checked by the small fixtures
and the [production variants](../tools/coverage/PRODUCTION.md). The PFM
precision change does not affect these EXRs.

The [PLY checks](V4_PARITY_TESTS.md) cover missing, empty and unsupported
faces separately. Among the 4,545 distinct PLY assets referenced by the
19 inputs, the face lists contain 91,371,459 triangles and 3,578,632
quads. No file is empty or uses any other polygon size. Each file matched
the pinned upstream blob. The pavilion reruns include the
[shared landscape assets](../tools/coverage/PRODUCTION.md).

### Earlier baseline

The Linux x86-64 CPU checks through [5a810b6b](https://github.com/csjune/pbrt-ports/commit/5a810b6b222555812f61ce4187707ab076671259)
used the [v4 fork](https://github.com/csjune/pbrt-v4/tree/417f2ddabf2d297f677d182f6a6e3d5180538930)
as the reference for each precision. **All 364 port outputs matched** across
682,988,880 compared RGB pixels. Each of the 416 images, including 52
references, had the expected EXR data window, display window and sample
count. All decoded RGB values were finite.

| Renderer | FP32 | FP64 | Rerendered | Reused |
|---|---:|---:|---:|---:|
| v4 | 26 refs | 26 refs | 10 | 42 |
| v4o | 26/26 | 26/26 | 10 | 42 |
| cpp | 26/26 | 26/26 | 10 | 42 |
| C# | 26/26 | 26/26 | 40 | 12 |
| C | 26/26 | 26/26 | 22 | 30 |
| Zig | 26/26 | 26/26 | 22 | 30 |
| LL | 26/26 | 26/26 | 32 | 20 |
| Minst | 26/26 | 26/26 | 10 | 42 |

The final set includes 156 new renders and 260 earlier results for unchanged
code paths and settings. All eight renderers reran both Barcelona Pavilion
scenes and `sportscar` after the measured BSDF fixes. Further checks covered
GGX sampling, instance traversal and bilinear intersections in the affected
ports. A separate comparison of the `kroken` G-buffer found exact agreement
in all 25 channels at both precisions.

### Reproducing the scene comparison

Use [pbrt-v4-scenes at 30cf4a03](https://github.com/mmp/pbrt-v4-scenes/tree/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572)
and the 19 paths and sample counts in [`SCENES`](https://github.com/csjune/pbrt-ports/blob/5a810b6b222555812f61ce4187707ab076671259/tools/bench.py#L28-L48).
Use the scene's own crop, including the nonzero origins in `head` and
`sanmiguel`. Run each command from the scene's directory with a distinct
EXR output. Set `PBRT` and `EXR` to absolute paths, `PORT` to the renderer
name, `SCENE` to the input basename, `SPP` to the listed sample count and
`SEED` to the value for this run.

```bash
mesh=()
if [[ "$PORT" != v4 ]]; then
    mesh=(--compact-meshes)
fi
"$PBRT" --quiet --nthreads 16 --seed "$SEED" "${mesh[@]}" \
    --spp "$SPP" --outfile "$EXR" "$SCENE"
```

For each precision, render every input at seed 0. Repeat `head`,
`pavilion-day` and `pavilion-night` at that seed. Also render `explosion` and
`ganesha` at seeds 1 and 2. Each repeat matched its first render. Every
alternate seed changed the image and matched v4 at that seed.

To check the complete set, decode each EXR as row-major interleaved RGB,
using little-endian binary32 components even for an FP64 render. Compute
SHA-256 over these bytes for each frame. Sort by relative scene path,
then numeric seed, with the repeat after the first render. Hash the
concatenation of the 26 raw 32-byte digests in this order with no separators.

| Precision | SHA-256 across 26 frames per renderer |
|---|---|
| FP32 | `48cd82d08e4dc309df1e3f678be73dd21d66f2e35464d488db9e6a5f81044c4c` |
| FP64 | `b02ef04ac5f23a84c8942fc96a95db7dc8cca80f6884524dbfe8a011fda34ad8` |

## Isolated real-scene comparisons

Full original crop, FP32 mode, 1 spp, seed 0, six physical P cores, decoded EXR RGB vs the same reference. Each row describes the *isolated* change, not a later combined build or a convergence claim. Δ is the signed mean linear RGB deviation in percent. FLIP is from CPU `imgtool`.

| Scene, renderer | MAE before → after | FLIP before → after | Δ before → after |
|---|---:|---:|---:|
| `explosion`, C and Zig | 0.55891522 → 0.02697372 | 0.14128987 → 0.07403900 | −1.61306 → +0.09040 |
| `head`, LL | 0.00509220 → 0.00006124 | 0.02733384 → 0.00107875 | −0.02829 → +0.00304 |

- **NanoVDB.** `df57180` → `4d6d76c`: the temperature and density trees need not have the same bounds. Computing maxima in one domain and remapping them to another missed filter footprints. Compute each cell directly on the final domain. A synthetic boundary with density 0.5 previously returned zero. This took the `explosion` error to 0.180124. `49e56b9` → `179567e`: a zero-density candidate under a positive majorant still consumes an event-mode variate in VolPath. Check the following RNG state as well as the event. The final top 1% of pixels accounted for 38.41% of the error, down from 90.91%. Matching C to Zig alone could not have diagnosed either common error.
- **Subsurface reflectance.** `42e80f6` → `a5751ca`: LL read a texture without its surface footprint. Retaining the BSSRDF but substituting a constant texture isolated the difference. Pass the entry differentials to the reflectance lookup. The 16×16 regression uses the actual receiver pixel, not a mean over a different resolution. It does not change normal-map sampling.

## Numerical contracts and tests

- **CPU tests** (`1ba4ea6`). The reference gitlink advances only test sources. Keep the high-precision interval oracle in `double`, compare buffers and EXR matrix metadata at their storage widths, use a stable angular reference and resolve the sparse statistical bins with more samples. Check the upper bounds of the linear density separately from its cell integrals; divide relative errors by the absolute reference, including negative coordinates. No renderer branch was changed, test skipped or failure marked expected. The reference passed 478/478 (FP32) and 475/475 (FP64), previously 460/475 for the latter.
- **RGB table generators** (`eab8407` → `fcdfb87`). The earlier 16³ split came from positive Lab cube roots in standalone fitters. Test all seven, not just pairs sharing the same math library. For each of sRGB, Rec.2020, DCI-P3 and ACES2065-1 we independently generated the 64³ tables and compared the scale and every coefficient to the CPU build. All 28 comparisons matched. No replacement of general-purpose math, runtime lookups or shipped data was needed.
- **Concentric disk / cosine hemisphere** (`0c78cef` → `dfaab72`; `lml-ext` `e36b8fb` → `ca5af45`). Round the azimuth operations separately and compute the height as `sqrt(max(0, (1 - x*x) - y*y))`. Check PDF support, not only a numeric distance. In the C vs CPU function replay, 513² boundary-inclusive grid points and 262,144 pseudorandom inputs matched direction and PDF exactly in FP32. In FP64, 112 grid points disagreed on zero vs positive PDF, but no pseudorandom inputs did. Changing just the diagnostic C sine/cosine to host math removed the differences. The production Zero-CRT binary has no host dependency; **FP64 boundary parity remains open**. A separate BK7 statistical test retains the 4% bound, now across 32 seeds (including the original eight); the observed discrepancy was 4.27% on eight and 1.20% on 32.
- **Filter, camera and medium** (`7976ff2` → `922b61f`). Filter coordinates differed before the camera ray on 2,321/12,288 matched film samples. The CPU filter's `(i + 0.5f) / n` is evaluated as float even in a double build. Preserve its conversion point and the float `FastExp` contract rather than substituting double `exp`. The fix also restores the ordering of camera transforms and medium lengths. The combination matched all 12,288 recorded camera rays in the FP32 C control.
- **Finite emitters** (`e7c8f3a` → `d6c7c6e`). Separate ordinary products from the following adds in spherical-triangle sampling, cosine warp, endpoint reconstruction and PDF evaluation. Retain the explicitly compensated operations. A first-vertex PDF in the old regression was 10.0406818 instead of the current CPU 10.0406332.
- **Phase function** (`b5c913e` → `df39bf6`). Restore direction, returned density and the promoted `1e-3f` branch threshold, distinct from decimal double 0.001. In a staged C control `fog_point_two` dropped from about 0.0031 to 2.89e-8 MAE. A separately instrumented CPU/C replay of this stage reproduced the uninstrumented output for all nine inputs on both renderers. The 11,766 paired `fog_point_two` shadow rays and 4,147 `grid_point` shadow rays agreed, but surface receivers still diverged.
- **Surface hits.** `3b87068` → `511378b`: two flat-receiver scenes isolate shear from sphere math. Round `s*x` before adding the translated position in scalar, SIMD, alpha and shadow triangle paths; do not remove the compensated edge products. The largest MAE of the 12 flat comparisons was 4.80e-8 or less. The C `fog_area` control with the sphere present still had MAE about 0.000398. `8fd2a9b` → `0cd6d9a`: check a sphere's hit position, tangent frame and transformed normal, not just distance. Reproject the hit and normalize surface vectors in the reference order. At this stage all 7,910 `fog_area` shadow rays in the instrumented FP32 C replay agreed with the CPU reference. This was **not** enough to fix coatings.
- **Coatings.** `5856c11`, `5b3febf` → `40b7a36`: a frame change alone left a four-ULP reflectance difference on a coated sample. Project directions consistently for BSDF value and PDF, and use the CPU operation order for Fresnel, reflection, refraction and visible normal sampling. Preserve the normal-specific inner product. The C diagnostic combining these changes brought all seven coating scenes below 3e-7 at 32 spp. In the C# FP64 wavefront comparison the reference itself reproduced the 0.0230 deviation; increasing the coated comparison to 256 spp brought it to 0.00346, with the original 0.02 limit. No render default changed.
- **Grid entry.** `10bc25c` → `0f39a0c`: the first volume segment matched. The second did not. Round each DDA entry displacement before adding the ray origin in C, C#, LL and Zig. The depth-six C control went from 19 pixels with large differences to none (MAE 1.97e-7). The new `grid_two` case uses the same grid at depth two, not a different light or camera.
- **LL emitter sampling.** `c394d48` → `672ae5b`: use separate rounding for the incoming direction. One remaining divergent shadow ray out of 11,727 on a two-scatter, surface-free control traced to a spherical angle of 6.542006 radians. The sum can exceed one turn. In `lml-ext`, `c7acf9d` → `955b2eb` extends the accurate reduction through 3π. All 11,727 rays agreed after the change. On the complete `homogeneous` control, MAE fell from 0.0002244 to 1.03e-7. The two diagnoses are independent.
- **Double perspective and spherical light sampling.** `04c7628` → `20beb72`: use the promoted binary32 `1e-2f` near plane, not decimal double 0.01, in C, LL and Zig. All 12,288 camera rays in the C FP64 replay then matched. In LL the now-correct camera exposed a 1-ULP sine error at 0.5772590022068281 radians: the light endpoint affected the shadow RNG, not the collision position. `lml-ext` `e0dabc2` → `db2f7a2`, pinned in `ff49b6b`, compensates double azimuth reduction and polynomial residuals in the sampling function. It restores the one-sample shadow check. It does **not** guarantee identical libm values for other inputs. The [lock file](../ll/lml.lock) retains the same `lml-std` revision.

## Reference tests

The [reference-only diff](https://github.com/csjune/pbrt-v4/compare/25a92cf...00e1cdb) touches seven `_test.cpp` files. None of the 15 failures was removed from the suite. These changes are test oracles and test budgets; they do not justify changing renderer defaults or lowering a parity threshold.

| Previously failing tests | Reason and fix |
|---|---|
| `BVHLightSampling.PointVaryPower`, `SphericalTriangleArea.RandomSampling` | Statistical resolution: 400,000 instead of 100,000 draws and 512² instead of 200² samples respectively in double mode. |
| `Sampling.Bilinear` | Resolve the maximum-per-bin approximation with a 2048² double-mode grid instead of 1024². |
| `PiecewiseConstant1D.Range` | Verify the actual maxima on 65,536 cells, then compare the linear density using exact cell means; the relative error divisor must be nonnegative. |
| `Vector.AngleBetween` | Avoid the ill-conditioned `acos` reference near antiparallel vectors with an independent `atan2` construction. |
| `FloatInterval.Add`, `.Sub`, `.Mul`, `.Div`, `.FMA` | Keep the sampled reference result in `double` instead of narrowing to binary32. |
| `File.Success`, `Image.QoiRgbaIO` | Compare against `Float(-.475)` and normalize by `Float(255)` respectively, not pre-rounded FP32 results. |
| `Image.CopyRectOut`, `Image.ExrMetadata`, `StringPrintf.Precision` | Compare a float output buffer, EXR `M44f` fields and a float round-trip at their actual storage widths. |

## Fixed CPU checks

Linux x86-64, Clang 23, no offline training. `v4` `00e1cdb`, six ports through `ff49b6b`. A separate frozen set covered 14 executables plus their dependencies. Unchanged results were reused only with matching binary and image hashes. The final three FP64 rebuilds (C, Zig, LL) were rerendered; their FP32 executables were byte-identical to the preceding validated set. The 56 embedded table checks (7 implementations × 2 modes × 4 color spaces) all matched independently of the generator checks.

| Implementation | FP32 | FP64 | Scope |
|---|---:|---:|---|
| v4 | 478 | 475 | Full reference suite |
| v4o | 533 | 492 | `pbrt_unit_test` |
| cpp | 539 | 497 | Also 13 Zstd cases per mode |
| C# | 628 | 561 | 14 further tests skipped in double mode |
| C | 211 | 214 | 15 test programs, scene assets available, no skips |
| LL | 209 | 224 | Also lint, package and dependency checks |
| Zig | pass | pass | Native `make test` and Zero-CRT checks |

All **1,248** CLI checks passed (104 × 6 × 2). These do not measure per-pixel parity. The [path comparison](../tools/check_path_parity.py) provides **49 reference cases** (including fixed-budget SPPM and MLT controls) and **two self-repeats**. We ran both precision modes, nominal 32 spp/seed 0 and 128 spp/seeds 0–3, one thread, 24×16 except the SPPM grids. The count of **3,542** decoded PFM files includes both renders of each repeat and the reference itself: `7 × 2 × ((49 + 4) + (49 × 4 + 4))`. All were finite. Binary32 RGB is the output format even in double mode.

The six ports matched themselves on all 48 seed-zero repeat pairs. For `v4`, `bdpt_repeat` matched but the two FP32 `mix_repeat` pairs differed; the mixture key in that revision depended on object addresses. Neither repeat is counted as a reference match.

### Path comparisons

Counts out of 49: MAE ≤ 1e-5 **after** seed averaging. Parentheses give the stricter count of cases with exactly equal RGB bytes on **every** seed. Reference and candidate always have the same precision. An MAE failure is not by itself evidence of a biased estimator.

| Port | FP32 32 | FP32 128 × 4 | FP64 32 | FP64 128 × 4 |
|---|---:|---:|---:|---:|
| v4o | 49 (25) | 48 (23) | 49 (49) | 49 (48) |
| cpp | 49 (0) | 46 (0) | 27 (26) | 26 (24) |
| C# | 49 (0) | 48 (0) | 49 (49) | 49 (48) |
| C | 49 (0) | 48 (0) | 27 (22) | 26 (19) |
| LL | 49 (0) | 47 (0) | 23 (17) | 23 (16) |
| Zig | 49 (0) | 48 (0) | 27 (22) | 26 (19) |

All 588 four-seed energy comparisons met the separate ±4% mean RGB criterion. C and Zig were byte-identical to each other on all 49 cases at both budgets and precisions. That does **not** establish agreement with v4.

### Previously failing paths

Worst MAE among all six ports for each of the original 12 cases, not the average over ports. The FP32 seed-zero results also passed the new direct CI checks for `fog_flat_point`, `fog_flat_area` and `grid_two` (90 checks including these 12 cases).

| Case | FP32 32 | FP32 128 × 4 | FP64 32 | FP64 128 × 4 |
|---|---:|---:|---:|---:|
| `cc` | 2.6886e-07 | 2.6621e-07 | 0.0035842 | 0.0014899 |
| `cd` | 2.6398e-07 | 2.6192e-07 | 0.00223 | 0.0012027 |
| `ccmd` | 2.5771e-07 | 2.5576e-07 | 0.0010082 | 0.00024051 |
| `cdmd` | 2.57e-07 | 2.5482e-07 | 0.00040511 | 0.00012677 |
| `cc_front` | 2.4741e-07 | 2.4743e-07 | 0.0028069 | 0.0013109 |
| `cc_direct` | 2.0286e-07 | 2.0152e-07 | 0.001395 | 0.00051991 |
| `cc_flat` | 2.3394e-07 | 2.3568e-05 | 0.0016157 | 0.00061998 |
| `fog_surface` | 4.0667e-08 | 4.4933e-08 | 0.0047533 | 0.0016973 |
| `fog_area` | 4.802e-08 | 4.7373e-08 | 0.01402 | 0.0037302 |
| `grid_point` | 1.7789e-08 | 1.8411e-08 | 0.00053261 | 0.00026209 |
| `homogeneous` | 1.0322e-07 | 1.0372e-07 | 0.02753 | 0.0072691 |
| `grid` | 2.0036e-07 | 1.9936e-07 | 0.019283 | 0.0057631 |

### Limits and diagnostics

- **FP32.** The 32-spp reference checks went from 21/46 on each port to 49/49, including the three new inputs. On the four-seed average, `cc_flat` still fails on all six ports. Large differences are confined to four pixels on a shared diagonal. A 128-spp seed-zero control with either triangle alone or with the plane moved by 0.001 passed. Changing only the accelerator to a k-d tree brought v4o to zero MAE and LL to 2.36e-7, but did not eliminate the C discrepancy. This isolates a traversal-sensitive case, not a proof of which hit is correct. Do not offset the scene or change accelerators to make the test pass. Additional four-seed failures: cpp `glasspath` 1.05e-5 and `glasspath_front` 1.50e-5; LL `mltreg` 3.24e-5. No case was dropped or given a looser threshold.
- **FP64.** v4o and C# meet the MAE target in all 49 cases including the 12 above. The four Zero-CRT ports do not. In a separate C diagnostic after fixing the near plane, the unmodified math reproduced the normal C images. Substituting host sine, cosine and arcsine in the diagnostic raised the 32-spp score from 1/12 to 8/12. With the full set of host math replacements it reached 12/12. This identifies a library-sensitive path in C; it does not prove every residual on every backend has that cause. The production binaries still have no host libm dependency. Do not infer that a different Monte Carlo path necessarily changes the converged mean.
- **Reproduction.** Use the [commands and regression index](V4_PARITY_TESTS.md#current-seven-way-checks). Inspect the actual MAE output, not only the exit status of the separate energy check. Real-scene measurements use EXR, not the PFM synthesis pipeline above. They are accuracy checks, not benchmark samples.

## Follow-up: LL smooth triangles and FP64 math

These are non-PGO accuracy checks, not timings. Keep the earlier seven-way results as a snapshot through `ff49b6b`. Only LL changed in this follow-up; the C variants below are **diagnostics**, not production math.

### LL smooth triangles

[Regression](../ll/tests/test_parity_fixes.ll) `ab1d92b` → [fix](../ll/lib/core/shapes.ll) `6120a87`. A coated two-triangle panel reproduces the problem without the large mesh. At 64², 8 spp, depth 1, seed 0, with UVs, the LL MAE against v4 was 0.00003751 without vertex normals but **0.0115741** with normals. After the fix these were 0.00003751 and **0.00003649**. Removing the UVs still reproduced it. On the 128² statue (4 spp, depth 3) changing the coating to a diffuse material yielded 7.81e-7 before the fix. Removing just the reflectance texture did not help (0.00746).

The general LL vector length can contract products and adds. For a triangle's interpolated vertex normal, use the existing shading normalization that rounds the squares and adds separately, as in v4. The test's FP32 normalized z is `0x1.f06aa8p-1`, not `0x1.f06aa6p-1`. A change to this frame changes local directions, which [layered materials hash](../ll/lib/core/bxdf.ll) to seed their sampler. The fix does not change the RNG, geometry, shared math library or general normalization. `parity/triangle_shading_normal` was the only new failing test before the fix. LL passed 210/210 FP32 and 225/225 FP64 afterwards, plus lint and seven packages on five targets. All 490 earlier LL path images (49 × 5 × 2, excluding self-repeats) were byte-identical to their respective pre-fix outputs. Those controls alone would not have caught this issue.

Original `ganesha` scene, same settings and precision as v4, decoded EXR RGB. Δ is signed mean linear RGB change. For the 128² cases we changed only the film dimensions and CLI sample/seed settings and compared **four-seed mean images**. MAE fell on all eight individual seed comparisons.

| Mode | Resolution, spp, seeds | LL MAE before → after | Δ before → after | C MAE |
|---|---|---:|---:|---:|
| FP32 | 1440², 64, 0 | 0.000851326 → 0.0000231321 | −0.000309% → −0.0000365% | 0.0000028363 |
| FP32 | 128², 16, 0–3 | 0.000801762 → 0.0000184283 | −0.003765% → −0.000194% | 0.0000030562 |
| FP64 | 128², 16, 0–3 | 0.00212446 → 0.00193090 | +0.002628% → +0.002957% | 0.000205230 |

For the subsequent fix, see [secondary rays and FP64 tangents](#ll-ganesha-secondary-rays-and-fp64-tangents).

The full-size FP32 check used six physical P cores with compact meshes, as in the earlier image check. FLIP dropped from 0.00459404 to 0.000146842. Both fresh LL renders matched each other bit for bit. The **remaining** error is concentrated: 1,397 pixels account for half of the absolute error. In a separate FP32 96² 8-spp seed-zero diagnostic, LL and C had MAE 2.35e-6 and 2.32e-6 at depth 1, but 6.40e-6 and 8.82e-7 at depth 2. This identifies a follow-up case, not the cause of every residual. The full-resolution sweep of the other 18 scenes was not repeated. FP64 is not resolved; its four-seed mean brightness deviation increased slightly despite lower MAE.

### Controlled C FP64 math experiment

Same 49 reference cases and seed averaging as [above](#path-comparisons), unchanged MAE threshold 1e-5. The standalone copy needs both the shared data and the five `c/data` files embedded by the C compiler. The unmodified diagnostic reproduced all 245 frozen C RGB outputs. The compensated candidate uses the existing range reduction with polynomial residuals for sine and cosine, plus a folded series for nonnegative arcsine arguments below 1. A static rebuild without a dynamic loader or libm reproduced the candidate's 245 outputs.

| C diagnostic | 32 spp passed (exact) | 128 spp × 4 passed (exact) |
|---|---:|---:|
| Unmodified | 27 (22) | 26 (19) |
| Compensated sine/cosine | 29 (24) | 28 (21) |
| Also compensated arcsine | 34 (24) | 31 (21) |
| Host sine/cosine, arcsine and log | 49 (39) | 49 (34) |

Isolating the three host replacements on just the original 12 cases gave the same counts at both budgets: none or any single group 1/12; sine/cosine + log 2/12; arcsine + log 1/12; sine/cosine + arcsine 8/12; all three 12/12. The host result is not bit equality or evidence that this is the only cause on other ports.

In a separate FP64 cosine-hemisphere check against the v4 function, the candidate reduced direction mismatches from 14,272 to 638 on a 513² inclusive grid and from 13,710 to 596 on 262,144 pseudorandom points. PDF zero/nonzero mismatches fell from 112 to 2 on the grid and remained zero on random points. The two boundary inputs `(433/512, 0)` and `(79/512, 1)` share the binary64 angle `0x1.0e91d5b72df58p+1`. Independent 85- and 160-digit sine/cosine series at that rounded angle agreed with the candidate, not the host's one-ULP-different cosine. The v4 height is zero; the candidate's separately rounded radicand is 2⁻⁵³. Higher mathematical accuracy at this angle is **not** the same as v4 parity. Neither substituting host libm nor special-casing these inputs is a production fix.

## LL ganesha: secondary rays and FP64 tangents

This follow-up starts at `8d5e5d0`, **after** the interpolated-normal fix above. Reference `00e1cdb`, scenes `30cf4a0`, no profile training or timing. The earlier tables are historical. These measurements replace only the LL `ganesha` comparisons, not the entire 19-scene sweep.

### Original scene results

1440×1440, 64 spp, seed 0, six physical P cores, original scene integrator (VolPath), compact meshes on the ports. Compare decoded linear EXR RGB to the same-precision CPU reference. FLIP uses the reference CPU image tool. Δ is the signed mean RGB deviation, **not** pixel MAE. FP32 before is `6120a87`; FP64 before is `a32ce8c` (geometry fix already applied), isolating the FP64 product change. Each final LL render was repeated in a fresh process and matched itself on all 2,073,600 pixels. Images were finite and the reference crop matched. This is output parity, not a claim of identical internal FP64 values.

| Mode | Renderer | MAE | FLIP | Δ | Max abs. channel error |
|---|---|---:|---:|---:|---:|
| FP32 | LL before | 2.3132134e-5 | 0.000146842 | −0.00003648% | 0.40625 |
| FP32 | LL after | 2.9355792e-6 | 0.000084750 | −0.00007618% | 0.0175781 |
| FP32 | C | 2.8362828e-6 | 0.000082132 | −0.00007158% | 0.0197754 |
| FP64 | LL before | 0.0019235504 | 0.008108686 | −0.00037318% | 0.7977295 |
| FP64 | LL after | 6.0747902e-5 | 0.000689220 | −0.000009467% | 0.1699219 |
| FP64 | C | 0.0002098151 | 0.001589464 | −0.00000017658% | 0.2888184 |

The FP32 pixel MAE dropped 87.31% to within 3.51% of C (Zig: 2.84154e-6), while the small absolute mean brightness difference **increased**. FP64 LL MAE dropped 96.84% and was below C. This does not establish exact equality to v4 or performance equivalence. At 128², 16 spp, seeds 0–3, MAE dropped individually on all eight comparisons. MAE of the seed-averaged images:

| Mode | LL before | LL after | C |
|---|---:|---:|---:|
| FP32 | 1.8428274e-5 | 3.0947073e-6 | 3.0561520e-6 |
| FP64 | 0.0019309005 | 5.7928472e-5 | 0.0002052304 |

### Isolating the divergence

A **separate Path diagnostic** used the same camera and geometry, 96², 8 spp, maximum depth 2, seed 0, one thread. Pair C and LL records by camera direction, bounce and event; use C for intermediate comparisons, not as the final image reference. First-hit positions agreed for all 59,949 paired direct-light events. Do not interpret this trace as an event count for the original VolPath render.

- **FP32** (`247013c` → `a32ce8c`). Every one of the 6,912 different first outgoing directions was at a flat-shaded hit with a different geometric normal. The tilted back emitter is itself a receiver. Its FP32 normal z was `0x1.f838bcp-1` instead of v4's `0x1.f838bep-1`. Using separate square and sum roundings fixed the outgoing directions. Using `Cross(p0-p2,p1-p2)` also removed the remaining geometric-normal differences. Keep the distinct `Cross(p2-p0,p1-p0)` for degenerate UV frames. The [hit code](../ll/lib/core/shapes.ll) does not change triangle selection or light sampling. The original texture and a constant-reflectance control both gave the following counts:

| First-hit change | Geometric normals different | Shading normals different | First outgoing directions different | Next hit positions different |
|---|---:|---:|---:|---:|
| Neither | 12,262 | 7,662 | 6,912 | 2,382 |
| Edge order only | 10,752 | 7,662 | 6,912 | 2,382 |
| Normalization only | 1,724 | 0 | 0 | 0 |
| Both | 0 | 0 | 0 | 0 |

With the original texture, all 51,666 paired first outgoing rays and 19,398 second direct-light hit positions agreed after the change. Against v4, this Path diagnostic went from 6.40013e-6 to 8.90017e-7 MAE (C: 8.82221e-7). Agreement in those fields is not equality of every PMF or PDF.

- **FP64** (`bf67713` → `048702d`). First positions and normals matched, but 16,075 first shading tangents differed. The generic double-double product difference compensates both products; v4 rounds `cd = c*d` and returns `fma(a,b,-cd) + fma(-c,d,cd)`. For `a=b=c=1/3`, `d=2/3` evaluated as binary64, the latter yields `-0x1.c71c71c71c71bp-4`, not `-0x1.c71c71c71c71cp-4`. The [FP64 generator](../ll/tools/gen_fp64.py) uses this same scalar contract for each component of a PBRT cross. The generic libraries, pins, FP32 code, and RNG are unchanged by the FP64 fix. In the original-texture diagnostic, changing the scalar call alone left all 16,075 mismatches; changing the cross eliminated them. The four-way test (neither / scalar only / cross only / both) at 128², 16 spp, seed 0 gave LL MAE 0.00279710 / 0.00279257 / 0.000106065 / 0.0000704905. **Residuals:** 2,518 paired FP64 first outgoing directions and 767 next positions still differed from C in the 96² Path diagnostic. C itself differs from v4; this is not proof of bias or a reason to force identical paths.

### Regression checks

The two [triangle tests](../ll/tests/test_parity_fixes.ll) failed first in FP32; the edge-origin test also failed in FP64. The two FP64 product tests each failed before their fix. Final counts: LL 212/212 FP32 and 229/229 FP64; lint, static Zero-CRT executables and seven packages on five targets verified. The geometry fix alone preserved all 490 prior decoded path outputs. The product fix preserved the FP32 executable byte-for-byte. At both 32 spp and 128 spp × 4 seeds the FP64 MAE pass count went from 23/49 to 25/49 (`glasspath` and `glasspath_front` newly pass, no lost passes). The remaining 24 cases do not meet the unchanged 1e-5 threshold. Do not extrapolate this scene's improvement to all paths.

## Binary64 sampling and the single-child traversal key

Baseline `ef6419c`, final renderer `181c02c`, pinned v4 `00e1cdb`, Linux x86-64,
Clang 23, no offline PGO. The following supersedes the earlier **four Zero-CRT
ports' synthetic path counts**, not the full-resolution or timing results.
C's old executable was rebuilt from the baseline because the existing local
binary did not reproduce the controls.

### Results against the matching v4 precision

[Path suite](../tools/check_path_parity.py), 41 small controls plus 8 SPPM grids
with their own iteration/photon counts. The two columns use seed 0 at 32 spp
and the mean of seeds 0–3 at 128 spp, respectively. Linear RGB MAE ≤ `1e-5`,
computed on decoded FP32 output, not an exact test or a mean-brightness test.
The independent repeat checks are not included in these 49.

| FP64 | 32 spp before → after | 128 spp before → after | Entire RGB identical to v4, per seed (32 / 128) |
|---|---:|---:|---:|
| C | 27 → 49 | 26 → 49 | 37 / 29 |
| cpp | 27 → 49 | 26 → 49 | 47 / 41 |
| Zig | 27 → 49 | 26 → 49 | 37 / 29 |
| LL | 25 → 49 | 25 → 49 | 35 / 27 |

209/392 → 392/392. Worst final MAE across the four ports: `7.92945e-6`
(`fog_area`, 32) and `9.50391e-6` (`grid`, 128). C and Zig matched each other
exactly for all 245 outputs per precision. All 980 FP32 controls matched each
port's own previous RGB bytes. At 32 spp all four passed 49/49. At 128 spp
C and Zig still miss `cc_flat`; LL also misses `mltreg`; cpp also misses
`glasspath` and `glasspath_front`. The separate Wavefront fixture **did** change.
No non-finite channels in these path comparisons. No claim of equality on
other libm versions, CPUs, full-size assets or every floating-point input.

### Sampling arithmetic

The following results describe the listed revisions. For the current v4, v4o
and cpp kernels, see [CPU math checks](V4_PARITY_TESTS.md#cpu-math).

- `6848441` → `8477bbd`, `ce6ee03`; lml-ext `0443af3` → `00ce79c`.
  At those revisions, [C and cpp](../data/math/kernels64.h) shared sampling-range double phase,
  half-chord and log kernels. [Zig](../zig/src/sys/math.zig) implements them
  locally. [Regenerate the tables](../tools/gen_sampling_f64.py) with
  `python3 tools/gen_sampling_f64.py`. The logarithm data and implementation
  use [Arm optimized-routines under MIT](../data/math/Arm-LICENSE.txt).
  LL uses pinned sampling functions, not a blanket replacement of general math.
  No renderer links the diagnostic host libm.
- Independently compiled C runtime vs the host on 1,000,000 deterministic
  inputs per function (phases in [0,3π), other arguments in [0,1)):
  sin 31,166 → 7 unequal, cos 31,080 → 3, asin 304,142 → 316, log 779 → 0.
  The final cpp runtime had the same counts. On the 513×513 hemisphere grid,
  C's differing directions / PDFs / support decisions fell from 14,272 / 6,532 /
  112 to 0 / 0 / 0. On 262,144 separate pseudorandom inputs: 13,710 / 6,575 / 0
  → 3 / 1 / 0. No input-specific patch or PDF threshold was used.
- `874293e` → `37fbc3b`: LL's spherical triangle denominator needs
  `cd = c*d; fma(a,b,cd) + fma(c,d,-cd)` in FP64. A double-double sum need
  not return the same low bit. This change alone took the intermediate LL
  output from 33 to 47 passing controls at both settings.

### A traversal defect exposed by a different stack layout

`228deeb` → `181c02c`. The two remaining failures, `tabvolpatha` and
`tabvolpathb`, were **regressions** relative to the prior LL binary. They did
not establish a defect in the diffusion table. Tracing or initializing unrelated
stack slots changed the output. On a matching x86-64-v3 build, Memcheck located
the conditional jump in `mbvh8_intersect_leaf_root_tri`. The FP64 generator
had widened the MBVH8 sort keys to i128 but not the single-hit store. Only the
lane number was written as i64. The visit loop shifted the whole i128 key by
three and interpreted the next 64 bits as a double. Stale bits could synthesize
a nonzero near distance and reject a valid child. This was a pre-existing
width mismatch, not a reason to revert the sampling kernels.

The initial fix zero-extended the lane to i128 and stored the full element.
The current traversal keeps eight FP64 near distances separate from a queue
of eight one-byte child masks. A single hit zero-extends its mask to the full
64-bit queue. The [generated IR check](../ll/tests/check_fp64_keys.py) runs in
`make -C ll FLOAT_AS_DOUBLE=1 test` and covers both root-leaf paths. CI
additionally checks both images against v4. At 32 spp the MAEs changed from
`0.004127812` and `0.000205500` to `2.46251e-9` and `6.85304e-10`. On the
same `tabvolpatha` repro, x86-64-v3 Memcheck errors went from 17,202 in two
contexts to zero, without suppressions. The native CPU uses instructions
unsupported by this Memcheck version. Its 245 final FP64 outputs matched the
checked x86-64-v3 build byte for byte.

### Wavefront medium regressions

`1fb31db` → `4f67776`, `a715681` → `28e75f5`. The FP64 math change exposed a
failure of C's existing NanoVDB crop check (5.291% vs its historical 5% limit).
C and Zig now seed the medium RNG from `Hash(ray.o,tMax), Hash(ray.d)` and the
shadow RNG from `Hash(ray.o), Hash(ray.d)`, preserving signed zero. Pixel,
sample and depth are not additional inputs. Pass `-ray.d` to phase sampling
without re-normalization. C's final 64 spp `explosion` crop worst channel
deviation from its stored high-spp reference was 2.910% FP32 and 1.343% FP64;
the original limit was not changed.

In the [16×16 interface test](../zig/src/integrators/wavefront.zig) the old
FP32 4 spp image had the right count but the wrong dark pixel: `(6,8)` instead
of `(6,11)`. With just the hash change no pixel was dark. Preserving the raw
direction fixed the position. MAE against same-spp v4 Wavefront for C and Zig:

| Precision | 4 spp before → after | 8 spp before → after |
|---|---:|---:|
| FP32 | 0.177514 → 0.009362 | 0.119031 → 0.005343 |
| FP64 | 0.177056 → 0.005723 | 0.111847 → 0.006960 |

These low-spp controls are not a claim of full Wavefront pixel identity.

### Reproduction and coverage

```sh
for port in c cpp ll zig; do
    python3 tools/check_path_parity.py "$port/build-double/pbrt" v4/build-double/pbrt --spp 32
    python3 tools/check_path_parity.py "$port/build-double/pbrt" v4/build-double/pbrt --spp 128 --seeds 4
done
```

C 213/217 tests (FP32/FP64, assets enabled, no skips); cpp 539/498 plus 13
Zstd checks each; LL 212/231, lint and seven tools × five targets; Zig both
native test runs and Zero-CRT checks passed. lml-ext 137 tests at each of
O0/O2 and 514 cross-compiles passed. No official benchmark or PGO training.

### C++ glass path first divergence (#202)

For `glasspath` and `glasspath_front` at 128 spp, seeds 0–3, non-PGO,
record the wavelength packet, ray, hit, direct radiance, BSDF value/PDF,
and roulette throughput. The v4o control was RGB identical to v4 on all
eight images. Both instrumented variants reproduced their corresponding
unmodified images. Of 393,216 camera samples, eight differed by more than
1e-4 in the logged final spectral components. All eight first differed at
wavelength sampling, not at the secondary refraction direction.

Example: zero-based sample 47034 of `glasspath`, seed 0, hits the diffuse
floor before entering the glass. Lane 2 at `u=0x1.64da4p-4f` sampled
418.167450 instead of 418.167419 nm. Both glass directions and PDFs agreed.
After exiting, max roulette throughput was 0.999999881 instead of 1, so only
C++ consumed a roulette draw. This shifts subsequent BSDF samples even if
roulette survives. Do not change the threshold or clamp throughput.

Isolating only the float atanh reduction used in the inverse distribution
reproduced the fix. At `u=i/2^24` including both endpoints, the C port's
binary32 log1p reduction gave 0 vs 176,354 differing wavelengths for the
old wide-log kernel against the host CPU `atanhf` reference (16,777,217
inputs). Keep this local to float visible sampling, not generic libm.
`Sampling.VisibleWavelengthRouletteBoundary` failed both assertions before
the change. Non-PGO four-seed MAE fell from 1.05027e-5 to 5.95982e-9 and
1.50432e-5 to 4.52726e-9. Both precision builds passed the two scenes,
Zero-CRT, and unit tests (540 float, 498 double, plus 16 zstd per mode).

### Cross-port rounding and repeat audit (#259, #198, #4)

C and Zig both fused the last product in MLT raster interpolation and the
infinite/distant light endpoint. Use the existing Bounds2 lerp and a rounded
vector displacement respectively. Cancellation inputs distinguish the two
orders in both precisions. The previous C light expectation assumed a fused
endpoint; the test now checks equality to the two operations. Both ports
failed the targeted tests before correction and passed the regular float and
double checks afterwards. See also the measured-table tests in LL_MATH.md.

Non-PGO CPU paths after #201, #202 and #259 (49 cases, decoded RGB MAE
limit 1e-5, one worker, matching precision, independent repeat controls):

| Ordinary surface budget | Precision | Each of C, Zig, LL, cpp, C#, v4o vs v4 |
|---|---|---|
| 32 spp, seed 0 | float / double | 49/49 each |
| 128 spp, seeds 0–3 | double | 49/49 each |
| 128 spp, seeds 0–3 | float | 48/49 each, `cc_flat` only (2.333e-5 to 2.357e-5) |

All decoded channels were finite. All six ports repeated Mix and BDPT exactly;
v4 repeated BDPT but not Mix. Recording `MixMaterial` on the same first hit
across six processes per precision gave six distinct pairs of address-based
keys, draws and images. Substituting fixed keys in that diagnostic binary only
produced one image in six processes per precision. That warning applies to the historical build. The current fork uses the
ordered material names and has a [direct comparison and replay](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork).

On `cc_flat`, pair the primary ray and wavelength packet, not the record
index: the tile order differs. For v4 vs v4o all eight traced images matched
their respective ordinary outputs. Across 196,608 samples, 64 primary rays
landed exactly on the receiver diagonal. Each had the same hit distance but a
different selected triangle. For example at t = 5.30083227 the v4 UV was
(0.46678853, 0) and dpdu (2, 2, 0); v4o had UV (0.46678853, 0.46678853)
and dpdu (0, 2, 0). All 41 unequal final spectral contributions first differed
at the UV/frame record on this edge. The two triangles are not shading
equivalent. This identifies a traversal-sensitive tie, not a license to
change the scene, introduce an epsilon or loosen the check.

### Exact-length strings (#261)

A relative scene name under Memcheck exposed a conditional on uninitialized
stack bytes in C `c_path_join`. The shared C/cpp `strlen` fetched aligned
words even at the end of a string without a known allocation size. ASan
confirmed an 8-byte load on a 1-byte allocation in **both** runtimes.
Scan through the first terminator only; `memchr` remains separately bounded.
`python3 tools/check_strlen.py c` and `python3 tools/check_strlen.py cpp`
extract the instrumented function under a private symbol and test lengths
0–64 at 16 offsets with exactly one trailing terminator. Both passed, as did
the LLVM 23 ELF/COFF libcall checks and both non-PGO precision suites.
Decoded RGB for 49 cases × two precisions × two ports was finite and bit
identical before and after (ordinary surfaces 32 spp, seed 0).

### Native memory checks (#200, #262)

The same relative scene filename exposed a Zig current-directory buffer
warning under Memcheck, absent with an absolute path. Zero-initializing the
scratch buffer before the standard library's terminator search removed the
warning without changing the resolved path. The relative-path control failed
before the fix; 49 images per precision matched the previous regular build
bitwise after the fix. See also #261 above for the separate C/cpp defect.

Linux x64 Valgrind 3.22, non-PGO, symbol-bearing diagnostic builds, no
suppression files added. Each cell covers the six [memory controls](../tools/README.md#cpu-memory-checks-no-pgo):
single hit, overlapping candidates, a 544-triangle tree, tabulated BSSRDF,
homogeneous medium, and a separate CPU Wavefront render.

| Port | FP32 | FP64 | Diagnostic code generation |
|---|---:|---:|---|
| C | 6/6 | 6/6 | v2 + FMA Full LTO / v3 O1 scalar, no LTO |
| cpp | 6/6 | 6/6 | v3 Full LTO / v3 O1 scalar, no LTO |
| LL | 6/6 | 6/6 | v3 Full LTO, unwind relink |
| Zig | 6/6 | 6/6 | v3 release with unwind |

All 48 checks completed with zero reported errors, finite RGB and no bit
differences between the instrumented run, standalone diagnostic and native
regular build. The diagnostics had no ELF shared library dependencies.
Earlier unsupported instruction aborts were excluded, not suppressed. This
is bounded control coverage, not an audit of every allocator lifetime, BVH
depth, platform or multithreaded interleaving. No PGO or official samples.

### Restore SAH ordering before Tri8 packing (#4)

The earlier `cc_flat` failure above came from a build shortcut, not an
intersection epsilon. CPU v4 partitions the four-candidate subtree into
pairs `[6,7]` and `[0,1]`. The old v4o builder skipped this step and emitted
`[1,0,7,6]`. Both implementations accepted the later hit at the same
distance. Reversing 6 and 7 therefore changed the tangent frame on the
shared diagonal. Disabling only the shortcut in an isolated v4o control
restored `[6,7]` and the original RGB bits for **each** of the four seeds.

Partition before packing, retaining the SAH cost test for small sets and
splitting distinct-centroid pairs by equal counts. Keep the SIMD leaf
representation: its capacity does not justify skipping the ordering step.
This is not a new global triangle-ID tie break. No edits to v4, ray tests,
sampling, scene geometry, tolerances or material code were needed.

`tools/check_path_parity.py --case cc_flat --spp 128 --seeds 4 PORT V4`
is now an explicit CI check, separate from the much looser mean brightness
check. Decoded linear RGB MAE of the mean image, matched precision, one
worker, 24×16, non-PGO:

| Port | Before FP32 | After FP32 | After FP64 |
|---|---:|---:|---:|
| v4o | 2.33335e-5 | 0 | 0 |
| cpp | 2.33380e-5 | 4.52080e-9 | 0 |
| C# | 2.33383e-5 | 4.83447e-9 | 0 |
| C | 2.35602e-5 | 2.28149e-7 | 4.36557e-11 |
| Zig | 2.35602e-5 | 2.28149e-7 | 4.36557e-11 |
| LL | 2.35627e-5 | 2.30740e-7 | 4.36557e-11 |

All six failed the existing 1e-5 MAE threshold before the correction.
This does not imply identical samples in all ports. Checking individual
RGB bit patterns, v4o matches v4 in both modes. In FP32 cpp differs at
65–70 pixels per seed, C# at 53–73, and C, Zig and LL at all 384. In FP64
cpp and C# match, and C, Zig and LL differ at 2–4 pixels per seed.
