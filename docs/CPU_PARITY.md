# CPU correctness follow-up: shared paths and port-specific defects

This follows the [seven-renderer preflight](CPU_PREFLIGHT.md). It is **not** a timing run. The baseline is `28fdbfc`; the CPU reference is now `00e1cdb` (tests only since `25a92cf`). Native profile training and official measurements remain separate. Use the [reference policy](V4_REFERENCE.md) and the [parity test index](V4_PARITY_TESTS.md).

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

The six ports matched themselves on all 48 seed-zero repeat pairs. For `v4`, `bdpt_repeat` matched but the two FP32 `mix_repeat` pairs differed; its mixture key can depend on object addresses. Neither repeat is counted as a reference match.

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
