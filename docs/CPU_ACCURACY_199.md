# CPU accuracy on 19 scenes before PGO (#199)

This report records the earlier seven-renderer FP32 study. For the later
FP32 and FP64 results, see the [eight-renderer scene comparison](CPU_PARITY.md#eight-renderer-scene-comparison).

The largest **shared** pixel errors are in `hair`, while the largest **port-specific** outlier against the other ports on `sssdragon` is Zig. The largest absolute scene mean shift is LL on `villa`. These are different problems: a small signed mean can hide large differences of opposite sign. See [controlled comparisons](#controlled-comparisons) below.

## Scope and checks

- FP32 CPU only, Linux x86-64, six physical P-cores, compact meshes in the ports. Native builds without PGO training; C# Release runtime. No Wavefront or performance data. This is a fresh set, not a comparison with the historical one-sample [preflight](CPU_PREFLIGHT.md).
- 19 default scene windows and the SPP below, 7 implementations, seed 0: **133 images, 114 comparisons**. All 182 saved EXRs including repeats and controls passed channel, finite RGB, window, SPP, seed and file checks. Sixteen interrupted attempts were discarded and successfully retried. External load was permitted for accuracy; thermal and memory stops remained active. Cooling was increased on resumption. No times are used.
- **21/21** separate repeats of `pavilion-day`, `pavilion-night` and `head` matched decoded RGB bit for bit within each implementation. This does not assert determinism for other scenes. Seeds 1 and 2 on `ganesha` and `explosion` produced **28/28** distinct outputs; they are not additional weights for these scenes.
- Each comparison uses the same seed and scene in v4. MAE is absolute error per linear RGB component. FLIP is the CPU `imgtool` perceptual metric. Δ% is 100 × (port mean RGB / reference mean RGB − 1), not luminance. MAE is scale-dependent. Reported means weight each scene equally, **not** each pixel. No pass threshold from the small synthetic path tests is applied to noisy real scenes.

## Per-port summary

| Port | Mean MAE | Median MAE | Mean FLIP | Median FLIP | Mean abs Δ% | Median abs Δ% | Worst abs Δ% (scene) |
|---|---:|---:|---:|---:|---:|---:|---:|
| v4o | 0.027738 | 0.005877 | 0.052424 | 0.023858 | 0.046871 | 0.006289 | 0.34025 (pavilion-night) |
| C++ | 0.029662 | 0.008497 | 0.057086 | 0.031367 | 0.040196 | 0.006563 | 0.34283 (pavilion-night) |
| C# | 0.032389 | 0.014546 | 0.060937 | 0.049741 | 0.047924 | 0.007965 | 0.35844 (pavilion-night) |
| C | 0.036257 | 0.012190 | 0.068940 | 0.044121 | 0.031645 | 0.009641 | 0.19137 (pavilion-night) |
| Zig | 0.043374 | 0.020735 | 0.079350 | 0.055423 | 0.037670 | 0.009655 | 0.20712 (pavilion-night) |
| LL | 0.034712 | 0.009737 | 0.064963 | 0.041137 | 0.076210 | 0.009649 | 0.55083 (villa) |

v4o has the lowest mean and median MAE and FLIP; C has the lowest mean absolute scene shift. LL has the largest mean absolute shift, but its median is below 0.01%. These are descriptive statistics, not estimates of an underlying bias.

## Scene summary

Mean across the six ports, ordered by mean FLIP. The last column retains the sign of the largest absolute mean RGB difference. The next three tables give all individual values.

| Scene | Mean MAE | Mean FLIP | Largest shift |
|---|---:|---:|---:|
| hair | 0.24956 | 0.22081 | -0.17895% (C#) |
| kroken | 0.087224 | 0.19717 | +0.12174% (LL) |
| bunny-fur | 0.075206 | 0.12789 | -0.16256% (v4o) |
| bistro | 0.043863 | 0.11392 | -0.049611% (C#) |
| villa | 0.039835 | 0.11043 | +0.55083% (LL) |
| zero-day | 0.033053 | 0.089216 | +0.15295% (Zig) |
| disney-cloud | 0.028525 | 0.062404 | +0.12274% (v4o) |
| bunny-cloud | 0.018028 | 0.05507 | -0.010995% (v4o) |
| sssdragon | 0.02166 | 0.053063 | +0.0091397% (Zig) |
| transparent-machines | 0.014757 | 0.037778 | +0.003537% (C#) |
| explosion | 0.0098046 | 0.03439 | -0.017527% (C++) |
| landscape | 0.0045438 | 0.031396 | -0.035081% (Zig) |
| pavilion-night | 0.0059318 | 0.024421 | +0.35844% (C#) |
| pavilion-day | 0.0076799 | 0.021512 | -0.011341% (Zig) |
| sanmiguel | 0.0030696 | 0.019897 | +0.0063481% (Zig) |
| bmw-m6 | 0.003489 | 0.013336 | -0.038926% (v4o) |
| sportscar | 0.00017583 | 0.0017716 | +0.028772% (LL) |
| head | 1.5352e-05 | 0.00050501 | -0.00022772% (LL) |
| ganesha | 2.0504e-06 | 6.5332e-05 | -7.3216e-05% (LL) |

## Linear RGB MAE

| Scene | SPP | v4o | C++ | C# | C | Zig | LL |
|---|---:|---:|---:|---:|---:|---:|---:|
| pavilion-day | 32 | 0.0068187 | 0.00682137 | 0.00615986 | 0.00888564 | 0.00917069 | 0.00822308 |
| pavilion-night | 16 | 0.00587661 | 0.00587803 | 0.00523513 | 0.00652064 | 0.00663445 | 0.00544583 |
| bistro | 8 | 0.0433019 | 0.0433027 | 0.0497944 | 0.0551734 | 0.0551734 | 0.0164312 |
| bmw-m6 | 64 | 0.00398094 | 0.00398094 | 0.00402573 | 0.00402574 | 0.00402574 | 0.00089485 |
| bunny-cloud | 16 | 0.018108 | 0.018108 | 0.020747 | 0.020735 | 0.020735 | 0.00973732 |
| bunny-fur | 8 | 0.0745095 | 0.0746731 | 0.074547 | 0.0763344 | 0.0763344 | 0.0748379 |
| disney-cloud | 8 | 0.02645 | 0.02645 | 0.0296347 | 0.0295843 | 0.0295843 | 0.0294454 |
| explosion | 32 | 0.0048417 | 0.0119271 | 0.0055961 | 0.0121896 | 0.0121896 | 0.0120837 |
| ganesha | 64 | 1.83085e-06 | 1.86135e-06 | 1.84863e-06 | 2.83941e-06 | 2.84467e-06 | 1.07744e-06 |
| hair | 2 | 0.249908 | 0.249002 | 0.248795 | 0.250164 | 0.250133 | 0.249329 |
| head | 128 | 8.59874e-06 | 8.6008e-06 | 8.61236e-06 | 1.65616e-05 | 1.72934e-05 | 3.24457e-05 |
| kroken | 4 | 0.0660519 | 0.0672822 | 0.0665022 | 0.0960755 | 0.114376 | 0.113054 |
| landscape | 2 | 0.00191614 | 0.00191615 | 0.00266905 | 0.00710558 | 0.00710778 | 0.00654819 |
| sanmiguel | 16 | 0.00117962 | 0.00320027 | 0.00105006 | 0.00345923 | 0.002801 | 0.00672739 |
| sportscar | 32 | 0.000170126 | 0.000172486 | 0.000182148 | 0.000120932 | 0.000120932 | 0.000288341 |
| sssdragon | 16 | 0.00849718 | 0.00849718 | 0.0145658 | 0.00919174 | 0.0872601 | 0.00194926 |
| transparent-machines | 16 | 0.000219325 | 0.000219338 | 0.0217192 | 0.0221277 | 0.0221277 | 0.0221298 |
| villa | 32 | 0.0108541 | 0.0108541 | 0.0496033 | 0.0512311 | 0.0525806 | 0.0638886 |
| zero-day | 16 | 0.00432927 | 0.0312837 | 0.0145462 | 0.0359488 | 0.0737264 | 0.038484 |

## FLIP

| Scene | SPP | v4o | C++ | C# | C | Zig | LL |
|---|---:|---:|---:|---:|---:|---:|---:|
| pavilion-day | 32 | 0.020089 | 0.0200854 | 0.0187057 | 0.0235993 | 0.024133 | 0.0224571 |
| pavilion-night | 16 | 0.0238585 | 0.0238613 | 0.0219465 | 0.0264708 | 0.0266092 | 0.0237772 |
| bistro | 8 | 0.115896 | 0.115896 | 0.125565 | 0.131783 | 0.131783 | 0.0625767 |
| bmw-m6 | 64 | 0.0150252 | 0.0150252 | 0.0151899 | 0.01519 | 0.01519 | 0.00439826 |
| bunny-cloud | 16 | 0.0572896 | 0.0572896 | 0.0624228 | 0.0623996 | 0.0623996 | 0.0286214 |
| bunny-fur | 8 | 0.127118 | 0.127402 | 0.127729 | 0.128672 | 0.128672 | 0.12775 |
| disney-cloud | 8 | 0.0594737 | 0.0594739 | 0.0637653 | 0.0639826 | 0.0639826 | 0.0637446 |
| explosion | 32 | 0.0196807 | 0.0408967 | 0.0216756 | 0.0414757 | 0.0414757 | 0.0411367 |
| ganesha | 64 | 6.88487e-05 | 6.91379e-05 | 6.91311e-05 | 8.21742e-05 | 8.22328e-05 | 2.04684e-05 |
| hair | 2 | 0.220951 | 0.220845 | 0.220872 | 0.220803 | 0.22072 | 0.220691 |
| head | 128 | 0.000354707 | 0.000354923 | 0.000357098 | 0.000551324 | 0.000570107 | 0.000841879 |
| kroken | 4 | 0.174092 | 0.175677 | 0.174239 | 0.2093 | 0.228625 | 0.221095 |
| landscape | 2 | 0.0177906 | 0.0177908 | 0.022334 | 0.0441212 | 0.044203 | 0.0421379 |
| sanmiguel | 16 | 0.0101035 | 0.0221357 | 0.00901208 | 0.0233829 | 0.0192626 | 0.0354881 |
| sportscar | 32 | 0.00164625 | 0.00166736 | 0.00172488 | 0.00149965 | 0.00149965 | 0.00259188 |
| sssdragon | 16 | 0.0313665 | 0.0313665 | 0.0531149 | 0.0360334 | 0.150364 | 0.0161351 |
| transparent-machines | 16 | 0.00269782 | 0.00269925 | 0.0549508 | 0.0554234 | 0.0554234 | 0.0554721 |
| villa | 32 | 0.0730972 | 0.0730972 | 0.114391 | 0.120118 | 0.124734 | 0.157157 |
| zero-day | 16 | 0.0254619 | 0.0789963 | 0.0497414 | 0.104972 | 0.167926 | 0.1082 |

## Signed mean RGB difference (%)

| Scene | SPP | v4o | C++ | C# | C | Zig | LL |
|---|---:|---:|---:|---:|---:|---:|---:|
| pavilion-day | 32 | -0.00552537 | -0.00588939 | -0.00656785 | -0.0039013 | -0.0113406 | -0.0066815 |
| pavilion-night | 16 | +0.340246 | +0.34283 | +0.358442 | +0.191374 | +0.207123 | +0.323923 |
| bistro | 8 | -0.0357296 | -0.0357384 | -0.0496107 | +0.00615681 | +0.00614895 | +0.00964918 |
| bmw-m6 | 64 | -0.0389264 | -0.0389263 | -0.00957788 | -0.00965527 | -0.00965527 | -0.00995542 |
| bunny-cloud | 16 | -0.0109954 | -0.0109952 | -0.00796482 | -0.00964071 | -0.00964071 | -0.00612926 |
| bunny-fur | 8 | -0.162561 | -0.0789462 | -0.096569 | -0.0662874 | -0.0662874 | -0.0734335 |
| disney-cloud | 8 | +0.122743 | +0.122743 | +0.0614711 | +0.0143453 | +0.0143453 | +0.0942453 |
| explosion | 32 | -0.0130444 | -0.0175269 | +0.00569165 | -0.00778593 | -0.00778593 | -0.00116954 |
| ganesha | 64 | -6.17552e-07 | -3.87196e-07 | -7.13528e-08 | -7.17943e-05 | -7.16539e-05 | -7.32158e-05 |
| hair | 2 | +0.125476 | -0.0596744 | -0.178946 | +0.108502 | -0.133744 | +0.10889 |
| head | 128 | +0.000109658 | +0.000109889 | +0.000107812 | +0.000165203 | +5.62161e-05 | -0.000227721 |
| kroken | 4 | +0.00628865 | +0.00656345 | +0.0283128 | +0.0639298 | +0.0303027 | +0.121744 |
| landscape | 2 | -0.00179719 | -0.00179724 | +0.000114802 | -0.0343367 | -0.035081 | +0.00647274 |
| sanmiguel | 16 | -0.00165532 | +0.00384875 | -0.000728957 | +0.00021233 | +0.00634806 | -0.00345169 |
| sportscar | 32 | +0.000157607 | +0.000266819 | +0.000249309 | -2.06101e-05 | -2.06101e-05 | +0.0287716 |
| sssdragon | 16 | -0.00251432 | -0.0025143 | -0.00633277 | -0.00287301 | +0.00913967 | -0.00127917 |
| transparent-machines | 16 | -0.000357375 | -0.000357657 | +0.003537 | +0.00314229 | +0.00314229 | -0.00326727 |
| villa | 32 | +0.00481815 | +0.00481781 | -0.0533448 | -0.0187656 | -0.0125431 | +0.55083 |
| zero-day | 16 | -0.017597 | +0.0301754 | +0.0429926 | -0.0600953 | +0.152953 | -0.0977939 |

## Additional seeds

Range of same-seed port–v4 MAE over seeds 0, 1 and 2. For scale only, comparing v4 with **itself at different seeds** (0 vs 1, 0 vs 2) gives 0.04290 and 0.04692 for `ganesha`, 0.27547 and 0.27552 for `explosion`. Those are not tolerances or error bars. A small same-seed distance does not show convergence.

| Port | ganesha MAE | explosion MAE |
|---|---:|---:|
| v4o | 1.8309e-06 – 1.8317e-06 | 0.0048417 – 0.0048775 |
| C++ | 1.8485e-06 – 1.8613e-06 | 0.011895 – 0.011946 |
| C# | 1.8464e-06 – 1.8498e-06 | 0.0055961 – 0.0056504 |
| C | 2.7747e-06 – 2.8394e-06 | 0.01219 – 0.012296 |
| Zig | 2.776e-06 – 2.8447e-06 | 0.01219 – 0.012296 |
| LL | 1.0263e-06 – 1.0774e-06 | 0.012076 – 0.012124 |

## Controlled comparisons

These **diagnostic** FP32 runs are outside the 182-image set. Rectangles use source-image `(x,y,width,height)`, without resizing. Compare each port against v4 with the same input, camera, seed 0 and SPP unless specified. Scene edits affect **both** sides; executable substitutions affect only the indicated port. Removing a material or truncating a path changes the transport problem, so these are localization tests, not candidate optimizations. We selected high-error regions; their MAEs are not estimates of the full image. “Top 1%” ranks pixels by the mean of the three absolute channel errors, not intensity.

### Curves: hair and bunny-fur

`hair` alone contributes 30.4–47.4% of the sum of 19 MAEs depending on port. The 1% most discrepant pixels account for 46.9–47.2% of its absolute error. All six ports have similar full-image errors (0.2488–0.2502), but the implementation experiment below is **v4o only**. Do not assume the same cause in every CPU kernel.

| v4o vs v4: regional MAE | hair (192,320,64,64), 2 spp | bunny-fur (768,128,64,64), 8 spp |
|---|---:|---:|
| Pinned baseline | 1.233404 | 0.378160 |
| Generic curve path instead of MBVH8 direct/hot curve path | 1.314805 | 0.374241 |
| Generic + original ray-space projection | 0.681411 | 0.348477 |
| Generic + original intersection and recursion | 0.146370 | 0.235429 |
| Remove curve geometry | 0 | 0 |
| Substitute diffuse for hair material | 0.246715 | 0.002211 |
| Limit depth to 1 | 0.037944 | 0.002380 |
| Limit depth to 3 | 0.653360 | 0.048633 |
| Unmodified scene at 32 spp | 0.600486 | 0.215705 |
| v4 seed 0 vs v4 seed 1 at original SPP | 1.717026 | 0.424706 |

Merely bypassing the specialized path is not a fix. With the same generic traversal, substituting v4's `LookAt` projection for direct dot products in `Curve::IntersectRay` lowers the `hair` error substantially; substituting the original recursive code too lowers it further. See `v4o/src/pbrt/cpu/aggregates.cpp` (direct and generic hot curves) and `v4o/src/pbrt/shapes.cpp`. Editing `shapes.cpp` *without* bypassing the specialized path did not reproduce this improvement. The remaining differences, particularly on `bunny-fur`, are not explained by projection alone. Both long scattering paths and low sample counts amplify divergence. This does not prove unbiasedness or identify a single erroneous hit.

### Camera rounding and stochastic coatings

At `sssdragon` (16,269), instrumented C and Zig matched their own uninstrumented RGB. The first logged world direction differed by one ULP on each axis, the normal and three BSDF samples matched, and the local `wo` differed by 2/1/1 ULP. This matters: v4 `LayeredBxDF` seeds its internal walks from floating-point directions (`v4/src/pbrt/bxdfs.h`, `f`, `Sample_f`, `PDF`). The same primary sampler seed does not couple these walks once those bits differ.

In `zig/src/core/transform.zig`, `Transform.perspective` uses `cfTan`; the FP32 path in `zig/src/sys/math.zig` divides separately rounded FP32 sine and cosine. v4 `Perspective` calls `std::tan` on the half angle. A **diagnostic** Zig executable changed just that camera tangent to an FP64 evaluation rounded to FP32 **before** the reciprocal. This is a sensitivity test, not a claim that promoting arithmetic is a universal implementation of `tanf`.

| Zig vs v4: regional MAE | Baseline | Camera change only | Coated diffuse → diffuse only |
|---|---:|---:|---:|
| sssdragon (0,256,96,96) | 0.149479 | 0.012583 | 0.00001176 |
| sssdragon (576,320,96,96) | 0.090045 | 0.010224 | — |
| zero-day (1024,320,128,128) | 0.135223 | 0.071335 | 0.000378 |
| kroken (512,704,96,96) | 0.308744 | 0.235427 | 0.141710 |

Removing the dragon left the first region at **0.148663**. The discrepancy there is not primarily subsurface transport. The camera change brings both regions to C's MAE. The full-image Zig baseline has 74.5% of pixels over 0.01 RGB MAE; its top 1% contribute only 5.4%. On `zero-day`, setting the lens radius to zero left the error at 0.136925; the aperture is not the main explanation for this crop.

**Full 1366×1024 confirmation** (16 spp): the isolated camera change reduced Zig MAE from **0.08726013 to 0.009191737** (−89.47%), FLIP from **0.150364 to 0.036033** (−76.04%), and Δ from +0.009140% to −0.002873%. Decoded RGB matched the pinned C image bit for bit, **not** the v4 reference.
At five actual FOVs, a standalone call into the pinned Zig math code gave these FP32 camera scale bits (`1 / tan(fovRadians / 2)`). The alternate matched the local platform `tanf` reciprocal in all five tests. At 28.841503° the tangent itself changed from `3e83a82c` to `3e83a82d`; the reciprocal differed by two ULP. At 45° the tangent difference vanished on reciprocation.

| Scene | FOV (°) | Zig scale | Diagnostic / platform scale |
|---|---:|---|---|
| sssdragon | 28.841503 | `4078e3aa` | `4078e3a8` |
| kroken | 17 | `40d61df5` | `40d61df4` |
| zero-day | 22.275333 | `40a28a29` | `40a28a28` |
| bistro | 45 | `401a8279` | `401a8279` |
| villa | 48 | `400fbf11` | `400fbf11` |

### kroken: visibility versus shading

The largest full-image FLIP is Zig `kroken` (0.228625, 4 spp). Full-frame G-buffer checks show **99.82%** exact stored position matches for Zig, yet RGB MAE on those pixels is still **0.1143** (all pixels 0.1144). Even where all stored position, geometric and shading normal components agree within 0.001, MAE is **0.1111** on 78.4% of pixels. This points away from gross first-surface displacement as the main explanation; stored, filtered channels cannot exclude per-sample hit or shading differences. A cropped reference rerender differed from the corresponding full frame in 12 of 27,648 RGB components; the matched crop reference, not the full frame, was used in the experiment.

In the same `kroken` crop, simultaneously replacing coated diffuse and changing the tangent reduced Zig MAE to 0.135021, not zero. Depth 1 alone gave 0.051672 (0.017189 with the tangent substitution), with a much darker reference. Neither test identifies all residuals.

### bistro: coated paths vs aperture

In (1408,640,64,64) at 8 spp the v4o / LL MAEs were 0.233016 / 0.060091. With a pinhole camera they were 0.235428 / 0.049705; replacing coated diffuse with diffuse gave 0.004646 / 0.001029 instead. The reference mean changed from 0.75717 to 1.17077 with the material replacement. This isolates the dominant path family in the crop, not a proven bug in the coating math.

### villa: largest signed mean change

LL is **+0.550830%** over the full scene. It is not a uniform exposure shift: 29.16% of pixels differ, and positive and negative errors offset each other. The largest average absolute error in a complete 64×64 tile starts at (512,704), the largest absolute signed mean at (1728,768). A different region on the left at (64,320,128,128) shows a large positive shift. There the original means are 0.174277 (v4) and 0.212403 (LL).

| 32 spp, same left region | LL vs v4 MAE |
|---|---:|
| Original | 0.177966 |
| Compact meshes disabled | 0.177966 |
| Path instead of volpath | 0.183704 |
| Uniform environment in place of sky texture | 0.229860 |
| Limit depth to 1 | 0.005190 |
| Coated diffuse replaced with diffuse | 0.004147 |

**Root cause of the positive shift:** `villa/materials.pbrt:535` sets `FrontCol` roughness to **2**. The v4 Trowbridge–Reitz constructor (`v4/src/pbrt/util/scattering.h:114–123,197`) maps this to α = √2, applying a lower bound when not smooth. LL `make_tr_aniso` (`ll/lib/core/bxdf.ll:1239–1245`) also caps both axes at **1**, twice. Changing only the material from 2 to 1 changed the reference mean in this region from 0.174277 to 0.211826 but left LL unchanged. Defaulting unspecified roughness to zero made no difference.

As a separate test, **keep the original scene** and disable only those upper limits in an isolated LL executable. At seed 0 the other five ports were within −0.161% to +0.583% of the reference in this region, while LL was +21.88%.

| Seed | Reference mean | LL mean | LL without cap | Original MAE | Without cap MAE |
|---:|---:|---:|---:|---:|---:|
| 0 | 0.174277 | 0.212403 | 0.174595 | 0.177966 | 0.004464 |
| 1 | 0.177212 | 0.214523 | 0.176672 | 0.179068 | 0.004143 |
| 2 | 0.178264 | 0.213383 | 0.178295 | 0.185464 | 0.004655 |

**Full 1800×870 confirmation** (32 spp, seed 0): LL Δ fell from **+0.550830% to +0.017369%**. MAE fell from 0.063889 to 0.051783 and FLIP from 0.157157 to 0.117881. This accounts for most of the mean shift, not all pixel disagreement. Neither diagnostic binary contributes to the baseline tables.

### transparent-machines: deep glass paths

v4o and C++ have full-frame MAE near 0.00022, whereas C#, C, Zig and LL are around 0.022. At (768,704,128,128) the LL MAE is **0.128809**. Replacing BK7 with scalar eta 1.5 reduces it to **0.066672**; disabling wavelength jitter alone leaves **0.107830**. Reducing the scene's depth from 256 to 3 gives **8.8e-8**, but also darkens the reference mean from 0.298899 to 0.002554. Long paths and dispersion are implicated; this is not a valid fix or proof of a specific refraction bug.

### Interpretation and next checks

- For `pavilion-night`, the mean shifts are all positive (0.191–0.358%) at this seed, even though all same-seed repeats matched. The most discrepant 1% contribute 63.9–71.1% of absolute error. Repeating a seed tests determinism, not bias. Additional independent seeds are needed before inferring bias.
- Implementation and regression work is separate from this verification: [LL roughness](https://github.com/csjune/pbrt-ports/issues/263), [Zig perspective](https://github.com/csjune/pbrt-ports/issues/264), [curve hits](https://github.com/csjune/pbrt-ports/issues/265) and [coating / glass path replay](https://github.com/csjune/pbrt-ports/issues/266). No production renderers, baseline images or original scenes were replaced.

## Reproduction identifiers

- `head`: `4bf460d3dfff5392d51d9474726a5891f20c7c2b`
- `source_tree`: `e3a2f9d1aa5340b1390598bbd288cdc683f1e4b5`
- `v4`: `00e1cdb07e3d6fbb43ff39619a3c78c5c068b6fb`
- `scenes_revision`: `30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572`
- `assets`: `6360dadbfdc213f24d1f77167b4b9eabd2225fb6c9f824396910c0121fd0904e`

SHA-256 of the files used for this snapshot. The asset manifest includes local file metadata. The per-file manifest, RGB and EXR hashes, checks, rejected attempts and raw probes are retained privately.

| Input | SHA-256 |
|---|---:|
| c0 | `318237a39a16a7d070cd4d80eb7dd7ce56b3148c0b7260c0d7bf3f5ae02f4feb` |
| cpp0 | `a7edf480cfc7cf655849e22fcaf8b5176f1189d4744c007cb71e55c818e27f4d` |
| zig0 | `ce90a536a055b2d96cd2434923f9d1575d9b6e50fdc574c303c0da958e13df59` |
| ll0 | `c04d0c1103439dbd26a740e5a2abfe4d7d8559b66e37760cf3f03f4f3ea89edc` |
| v4o0 | `db849c48eadd2409dbfaaae7c0cbf6bbcc2669dacc575d2672d5e8d4e0971b79` |
| pbrt | `7cee63616002038941aac2ddb831958f0fc3ef03d27870a4b8feec6d9068c9e8` |
| Pbrt.Cmd.dll | `ce288fcbbcfbde20eaa47e06702e827d44c32f7dcad66ada0aad48bf5b92f328` |
| imgtool | `7e8520771b4337bc8aece2c707b4d928e4cfff5bc3eb6707e1c61a9167c68059` |
| px | `8d38c135e9f398da9e288871d69937181e05bbc43ab817fea45a8023798c888d` |
| Pbrt.dll | `0b189964b572d3c61572ee1eb624e500e1fe373557f771232356746eb8e8bb9a` |
| verify19.py | `c50caf14073b9855bdef3485ea4dca6f5cee8bc93aa64393511ffbe7ddb54c6d` |
| bench.py | `b12a1aa392050cb746859fb687231e8b291c9a6d39d54df69102ba8e7e33d645` |
| bench_guard.py | `23f551c215fd61f6c468c7ae0f1039ae31361a2e12694d591b98fd1d62dfcfe2` |
| bench_cooling.py | `33424045ca4633bbc88f46741a6e4d37290885966f12b6daad62092eb60451d5` |
| build-v4o.log | `fc4df8cbc196506aa6d7f5772914fc5fbdaf2a937ab0ba1294fced3c38e12f27` |
| build-c.log | `641105bd5f51127e11a721ce25629eb52a4aa2aa3bc9e984877e1ef0f7934e78` |
| build-cpp.log | `668c68076ba64c9c6168a089f55c00f2bd6ab30f9c672a0352c82278d3714d99` |
| build-zig.log | `704d8179224cb28d616d8e4dc65e73326ef1b0299ee5d3d8aa69681cb349fd05` |
| build-ll.log | `2ca48d42e3a8d3f74660f9f2af3725df0559f39f0a120ccb783ee0f5f8c013ba` |
| build-cs.log | `209f703ec1f2c678aa09c3d756917f31d934387755feb866107c966a4b1c55d7` |

| Scene file | SHA-256 |
|---|---:|
| barcelona-pavilion/pavilion-day.pbrt | `94f863e7885c12a0a65bfc5af9b9a726a99000f882de2e0565fd1f191e7193c1` |
| barcelona-pavilion/pavilion-night.pbrt | `ef24f82116858679ca1cd1ca5729121762469b82b023bf3dbdb6cfd215901373` |
| bistro/bistro_vespa.pbrt | `964910888413901bdc6d83ae41be2a374cdf544a1e5532e068ec010f3a439bf5` |
| bmw-m6/bmw-m6.pbrt | `aa3a76499c528e6e83a5597dffa7d41a5659183c344e9df73548d141809654d1` |
| bunny-cloud/bunny-cloud.pbrt | `756dfd03579ecdd7efb23312346128d3d26072b4915af91445330c1e81a564a2` |
| bunny-fur/bunny-fur.pbrt | `c8de073aee0632f24b81c50426c24344d5a46b0f40819cc56662d30b30d68db7` |
| disney-cloud/disney-cloud.pbrt | `869dc220452271fef60893d437112d1ca9eede54ceba70d7483a1115ab6be7af` |
| explosion/explosion.pbrt | `67a653dccee0ee2b755058fd4d6735c7f2ee6e3e1d0e2e27bc282ba7cb4698c7` |
| ganesha/ganesha.pbrt | `daaf17819122906025e6cc82ffd87c7d72330dfea5648f967b1c4f508f484e26` |
| hair/hair-blonde-50-bounces.pbrt | `699c2e0351a3bf261bbeb1cadbb65e9c8e97b8fc87a32edf55c2408cf41c403e` |
| head/head.pbrt | `3f078e775310415fb8c7495dd39601f7f39e7cb9eac94ad63155e641b391d954` |
| kroken/camera-1.pbrt | `12e133570c49129e9f437677264d328931033c8e0370e7e4006d008cfd928bf0` |
| landscape/view-0.pbrt | `beb6395ba68054022a86df38852714468c0f2021fd821c163951e4a6c86d4883` |
| sanmiguel/sanmiguel-courtyard-second.pbrt | `7b600632b9140833ed9d0300aec18980c1ebb03972499dd63a7ca411b0ba65a3` |
| sportscar/sportscar-sky.pbrt | `fc09ff77dab0eabff702d825af47baffd4c634bf640c8082da919bbe143c33e5` |
| sssdragon/dragon_10.pbrt | `7c8270f25e0cce43c3b1db3f92b193735ba8e8002ece03ec843c2b88a4ac61fa` |
| transparent-machines/frame675.pbrt | `3008a4a606c37058936c5c44b8e2757ce9488c1bf371ded4018d3fde733e9525` |
| villa/villa-daylight.pbrt | `7945ab3af309cabf69e1dce4250453dcf2b7755c10a7712bab9c4d227ee58f5e` |
| zero-day/frame25.pbrt | `c56fc342bd9fa911ed1eac3c4d1d453587e773805d18ecb43137c056edef324f` |

## Follow-up: LL roughness (#263)

The original tables above remain the #199 baseline. LL now preserves anisotropic
slope scales above one with and without remapping. The rough-lobe floor and
smooth case remain distinct. Before the fix the prepared-BSDF regression failed.
The corrected preparation and a v4 sample, D and visible-normal PDF for axes
(2, 0.5) pass in FP32 and FP64, both default and optimized. All 49 controls at
both budgets and precisions passed; Mix and BDPT repeats matched within LL.

With the original non-PGO `villa` input (1800×870, 32 spp), mean RGB delta
fell from +0.55083% to +0.01737%, MAE from 0.063889 to 0.051783 and FLIP
from 0.157157 to 0.117881. In (64,320,128,128), seeds 0–2 gave MAEs of
0.004464, 0.004143 and 0.004655. The remaining error is not explained by
this clamp alone; see #266.

## Follow-up: Zig perspective (#264)

Round the tangent once before the reciprocal, keeping the half-angle and
matrix in the renderer's precision. This is not a general change to Zig math
or a claim of correctly rounded `tanf` for every input. The regression checks
the v4 CPU projection and inverse-transformed vector at the five FOVs above,
plus the double-precision 90° case. The former failed before the fix.
Both precision suites, Zero-CRT, the two repeat checks and 49 controls at
both precisions and budgets passed. Full non-PGO seed-0 comparisons used the
same inputs as #199; all decoded RGB values were finite.

| Scene | SPP | New mean RGB delta | New MAE | New FLIP |
|---|---:|---:|---:|---:|
| sssdragon | 16 | −0.002873% | 0.009192 | 0.036033 |
| zero-day | 16 | −0.075727% | 0.036922 | 0.107358 |
| kroken | 4 | +0.100897% | 0.096838 | 0.209838 |

### Packed curve intersection (#265)

C++ and v4o retain MBVH8 segment references, but now store the parent and
parameter interval for both direct and generic inputs. Both regular and shadow
queries use the same object-space projection and recursive curve tests as v4.
The hit uses the derivative of the original parent, not a rescaled derivative
of a rounded subcurve. The packed/generic regression covers flat and cylinder
curves, varying width, a non-unit ray and shadow cutoffs on either side of the
reference distance. It failed before the change. No performance claim is made.

Same full-resolution 64×64 windows, linear RGB MAE vs v4, before → after:

| Scene, origin, spp | Seed | v4o | C++ |
|---|---:|---:|---:|
| hair (192,320), 2 | 0 | 1.233404 → 0.146370 | 1.235980 → 0.336254 |
| hair (192,320), 2 | 1 | 1.299695 → 0.142624 | 1.289438 → 0.304239 |
| bunny-fur (768,128), 8 | 0 | 0.378160 → 0.235429 | 0.377842 → 0.299409 |
| bunny-fur (768,128), 8 | 1 | 0.374771 → 0.234636 | 0.380507 → 0.299061 |

Both precisions passed unit tests and the two 49-scene budgets (392 comparisons
across these ports); all outputs were finite. On a separate 48×32 diffuse,
16 spp, split-depth-2 flat/cylinder probe rotated 12 degrees, both now match
v4 pixel-for-pixel in both precisions. Before, FP32 MAE was 0.00016009, also
observed in C# (FP64 exact). C and Zig measured ~0.00019474, LL ~0.00016030
in both precisions. These are separate implementations; image differences alone
do not identify which operation diverges. The real hair windows still differ.

#### Parent-space follow-up: C, Zig and C# (#265)

The new split-parent tests failed on the previous implementations. C and Zig
now retain parent control points and endpoint widths, share the object transform
per batch and use the v4 ray frame, subdivision, widths and parent derivative.
C# compact leaves borrow the parent and use the same kernel as ordinary curves.
This includes the interval origin adjustment even with the identity transform.
The rotation probe now measures 3.77420e-6 / 3.77795e-6 (C and Zig FP32 / FP64)
and zero in both C# builds. With `Scale 1 1.5 0.7` before the rotation, the
largest of the six errors is 5.46e-6; C# differs in one FP32 channel and zero
FP64 channels. These are MAEs, not claims of complete path identity.

Same 64×64 windows as above; linear RGB MAE vs matching v4, not full images.
C# has no matching frozen pre-change crop in this comparison.

| Scene | Seed | C before | Zig before | C and Zig after | C# after |
|---|---:|---:|---:|---:|---:|
| hair | 0 | 1.300715 | 1.314888 | 0.826210 | 0.315549 |
| hair | 1 | 1.313261 | 1.269011 | 0.891274 | 0.318046 |
| bunny-fur | 0 | 0.386322 | 0.386322 | 0.356624 | 0.300917 |
| bunny-fur | 1 | 0.382844 | 0.382844 | 0.357465 | 0.293828 |

All three passed both precision suites (C# 629 / 562 passed, 14 FP64 skips),
588 finite scene comparisons at the two existing budgets and 24 matching
port repeat pairs. The original v4 mix repeat differences remain as in #198.

#### Parent-space follow-up: LL (#265)

The packed leaf now contains segment IDs. A parent retains the original
object-space points, widths, optional ribbon frame and a store-owned transform
shared between consecutive equal matrices. Generic and packed tests share the
same projection, subdivision and shadow predicates. Reconstruct derivatives
from the parent only for the winning hit.

The non-unit split-ray regression still differed by one FP32 ULP after
restoring the geometry. The first 21 scalar inputs (adjusted origin, direction,
sub-curve and up vector) agreed with the C control, but the LookAt matrix did
not: LML's generic lengths allow multiply-add contraction. The PBRT shim now
normalizes the axes using separate products without changing LML. The 65
captured FP32 components through projected control points then matched, as did
v4 distance and parent tangent in both precisions. The rotation probe measured
3.77417e-6 / 3.77795e-6; the nonuniform case measured 5.44498e-6 / 5.45970e-6.

| 64×64 window | Seed | #199 LL MAE | Corrected LL MAE |
|---|---:|---:|---:|
| hair | 0 | 1.208069 | 0.850337 |
| hair | 1 | 1.308540 | 0.850109 |
| bunny-fur | 0 | 0.383846 | 0.356394 |
| bunny-fur | 1 | 0.382602 | 0.353918 |

These are end-to-end comparisons, not an ablation of the frame change alone.
All 196 LL scene comparisons passed, including finite output and separate
repeat checks. Default and optimized tests passed 220/220 and 239/239, with
lint and all seven packages on five targets. This closes the shared curve
investigation, not all differences along later hair-scattering paths.

### Coating and glass path controls (#266)

These are non-PGO **8×8 per-sample trace windows**, not new full-image scores.
Use the #199 scene files, resolution and sampler, seeds 0 and 1, and the pixel
origins below. The original v4 was not changed. For the first comparison,
instrumented single-thread v4 and C produced the same decoded RGB as their
respective uninstrumented controls. We paired paths by the four initial
wavelengths and checked the camera ray, surface, external BSDF variates,
world-space sample, PDF, eta, MIS state and roulette. Counts of first hits
and first BSDF samples are different denominators; later roulette decisions
are not evidence of an error in roulette if the paths have already diverged.

| Scene | Origin | SPP | First differences and isolation |
|---|---:|---:|---|
| transparent-machines | 800,730 | 16 | Per seed, all 1,024 camera rays match; 955 positions differ, the remaining 69 first differ at the normal. |
| bistro | 1430,667 | 8 | All 1,024 initial origins differed across two seeds. Correcting the ray offset removes every origin difference and all 19 first-position differences. |
| zero-day | 1040,355 | 16 | The same fix removes 2,048/2,048 origin differences. 241 directions per seed still differ. |
| villa | 122,380 | 32 | All 4,096 initial rays, first shading normals and external variates agree. The 1,901 paired first BSDF samples agree on direction, first spectral component, PDF, eta and logged MIS state. Some later paths diverge. |
| kroken | 550,734 | 4 | All 512 first positions agree; all 512 first shading normals differ before the map corrections. |

#### Isolating the spectrum and ray corrections

* C and Zig were re-interpolating rounded 1 nm samples. Cache original
  interval indices instead, except for integer-bin illuminant sampling. Scale
  the endpoints before interpolation for normalized sources. Test every D65
  bin against the scalar lookup. LL used `a + (b-a)*t` rather than the two
  products in v4 `Lerp`; fix both the generated table and its generator.
  The four fractional BK7 wavelengths in the tests are actual path inputs,
  with independent v4 FP32 and FP64 reference values.
* Use the point error interval for transformed lens origins, including
  off-center samples at identity. Share the forward and inverse transform
  math in C and Zig, and the camera and medium transform math in LL.
* C, transparent-machines: at the first BSDF, eta mismatches fell from
  375/1,024 and 395/1,024 to zero. PDF mismatches fell from 182 and 179
  to 92 and 107. Differences in the logged MIS state fell from 117 and
  103 to 65 and 64. The ray-only control left both RGB images unchanged;
  spectrum-only and both changes gave identical RGB. **This does not fix
  geometry**: first UV differs on all 2,048 samples and the pre-map normal
  differs on 2,046. The direction in the BSDF frame differs on 2,046 too.
* Corresponding C RGB MAEs were 0.183117 → 0.196311 and 0.192777 → 0.191804.
  LL was 0.195492 → 0.197138 and 0.201419 → 0.190788. A closer index of
  refraction is not a guarantee of smaller error for every sample path.

#### Separating mapping from the coating sampler

A second trace recorded pre-material UV, shading normal, tangent, texture
coordinate derivatives, post-material normal and local outgoing direction.
The layered sampler uses `Hash(seed, wo)` and `Hash(uc, u)`: identical
external sampler values alone are insufficient. With ray and spectrum fixes
but before map changes, bistro had identical UV, input normal and tangent on
1,024/1,024 pairs. Output normals differed on 1,018 and local directions on
931. Among 93 matching local-direction and variate inputs, the accept/reject
decision always agreed and all 60 paired sample PDFs matched. Of the other
931 inputs, 373 had different accept/reject decisions. This does not prove
bitwise BSDF equivalence: the world-space frames and later bounces can differ.

For normal maps, use the level-zero `Image::BilerpChannel` sum, the supplied
normalized tangent and the original frame-to-render evaluation order. Rebuild
the normal from the new derivatives, orienting only the result. For bump maps
use the supplied derivatives without an extra projection. The regressions
cover a skew tangent, a flat displacement and a tilted orthogonal frame.
The ordinary MIP filter, transport estimator and sample counts are unchanged.

| C window | Seed | #199 C | Ray + knots | Final C |
|---|---:|---:|---:|---:|
| bistro | 0 | 0.067300 | 0.067307 | 0.059108 |
| bistro | 1 | 0.064787 | 0.064007 | 0.044202 |
| kroken | 0 | 0.391169 | 0.380784 | 0.297104 |
| zero-day | 0 | 0.128631 | 0.128631 | 0.128631 |
| zero-day | 1 | 0.171019 | 0.171019 | 0.171017 |
| villa | 0 | 0.008150 | 0.008150 | 0.008150 |
| villa | 1 | 0.001265 | 0.001265 | 0.001265 |

The last column includes the normalized illuminant cache correction. With only
that and the normal-map changes on top of the ray and knot control, bistro was
already at the final values; kroken was 0.297389. In bistro, post-map normals
now differ on 749/1,024 inputs and local directions on 699/1,024. In kroken
seed 0, UV, derivatives, input normal and tangent match for all 256 pairs,
but all final normals and local directions still differ. Do not extrapolate
that single final kroken window to the full image or a systematic bias.
Zig and C match each other exactly for both bistro and transparent-machines
windows and seeds, not for zero-day (21 and 36 different channels).

The five changed ports passed both 49-scene budgets in FP32 and FP64 (980
comparisons, maximum MAE 9.504e−6). Mix and BDPT repeats agreed within each
port. All decoded controls and diagnostic windows were finite. LL also passed
220/220 and 239/239 in both default and optimized configurations, lint and
seven packages on five targets. These checks do not replace the #199 full
matrix. Follow-up traces should compare texel decoding and displacement at
identical material inputs, and the instance transforms and hit coordinates
before the first glass refraction. No PGO training or performance run.

#### Linear byte decoding and final trace comparison (#266)

`LinearColorEncoding::ToLinear` in v4 divides a byte by `255.f`, even
when the output is double. C and Zig had multiplied by a rounded reciprocal
in the output precision. This differed for 126 of 256 codes in C FP32;
Zig first failed at byte 3. Both ports now perform the FP32 division before
widening. New tests read all 256 texel centers of a 16×16 linear RGB image
through the normal-map lookup, in both precisions. This is not a change to
sRGB, gamma, alpha, filtering, sample counts or the coating estimator.

The same bistro 8×8 trace window at 8 spp gave these results. The before
column uses C with the preceding normal-frame fixes, not the #199 release.

| Seed | Before MAE | C / Zig after MAE | C normal mismatches | C local direction mismatches |
|---|---:|---:|---:|---:|
| 0 | 0.059108336 | 0.000090204 | 373 → 0 | 343 → 0 |
| 1 | 0.044201944 | 0.000837723 | 376 → 0 | 356 → 0 |

Replaying the same seed, two-sided local direction and external variates
through the original and C coating RNG initializers gave bit-identical first
16 draws for all 7,424 input tuples (118,784 draws). This checks the stream
that *would* be used, not whether the top interface transmitted. Using each
renderer’s own inputs instead, bistro stream mismatches fell from 699 to 0;
zero-day still had 1,572, kroken 256 and villa none. No RNG was replaced.

The instrumented original and final C builds each matched their own normal
RGB in all nine windows. Pair by four initial wavelengths and compare the
first sampled BSDF at depth 1. Counts after the accepted-pair column are
mismatches **within those pairs**; `f` and MIS refer only to the first logged
spectral component and the logged path/volume MIS state respectively.

| Scene | Paths | Accept/reject differs | Both accepted | Direction | f | PDF | eta | MIS |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| bistro | 1,024 | 0 | 690 | 0 | 135 | 0 | 0 | 0 |
| zero-day | 2,048 | 273 | 1,686 | 1,295 | 1,170 | 1,171 | 0 | 1,209 |
| villa | 4,096 | 0 | 1,901 | 0 | 0 | 0 | 0 | 0 |
| transparent-machines | 2,048 | 0 | 2,048 | 2,031 | 1,537 | 199 | 0 | 129 |
| kroken (seed 0 only) | 256 | 0 | 256 | 256 | 0 | 0 | 0 | 0 |

Of 4,613 aligned roulette events, 265 decisions differed. **None** differed
among the 1,193 with equal logged histories up to that event or the 2,069
with equal probability and random input. Those are overlapping subsets.
The traces do not implicate roulette. Remaining discrepancies include 482
initial rays in zero-day, post-material normals in kroken even though the
pre-map frame agrees, and glass hit geometry before refraction. These small
windows do not establish full-image convergence or systematic bias. The
investigation closes the isolation task, not strict parity (#217).

C and Zig each passed 196 finite small-scene comparisons across both
precisions and sample budgets (maximum MAE 9.504e−6), eight exact Mix/BDPT
repeat pairs, unit suites and Zero-CRT checks. No PGO or timing run.

## High-error CPU scenes and the LML update (#268, #270)

The comparison below uses the retained FP32 CPU images from `63e5d92e`, after
the preceding fixes. Both sets use the same `v4` reference (`00e1cdb0`).
An individual path can diverge after a one-ulp change. The checks below
therefore include the first differing inputs, material samples and image
metrics. A smaller image error alone does not establish unbiased sampling.

Across the six ports and 19 scenes, mean MAE fell from 0.0244041
to 0.0082874 (66.0%) and mean FLIP from 0.0553201 to 0.0233695
(57.8%). Of the 82 rerendered main images, 73 had lower MAE, seven
had unchanged MAE and two had slightly higher MAE. The changes cover
[the LML refresh](https://github.com/csjune/pbrt-ports/commit/a048b83ed539b328e2537f135ae891e132795c17),
[the C, Zig and LL corrections](https://github.com/csjune/pbrt-ports/commit/d3c6cd8f9676d7114c82d0f135b5d0be1e9a5402),
and [the v4o, C++ and C# corrections](https://github.com/csjune/pbrt-ports/commit/442931c236c0674c06152e0244800ebb4fc5fa3d).

### Matched image comparisons

All 19 scenes have equal weight in the averages below. RGB MAE is
computed on the decoded linear channels. The same FLIP configuration
and reference EXRs are used on both sides. Counts in the second column
cover the primary images for each implementation.

For v4o and C++ we selected the ten scenes with affected image
footprints and the two hair scenes. The C#, C and Zig selections each
covered 13 scenes with relevant shading, geometry or transform changes.
The updated LL packages affect shared sampling, intersection and
matrix operations across all 19 scenes. We reused the unaffected
reference and port results after checking the inputs and settings.

| Port | Rerendered / 19 | MAE before | MAE after | FLIP before | FLIP after |
|---|---:|---:|---:|---:|---:|
| v4o | 12 | 0.0150043 | 0.0039969 | 0.0434749 | 0.0141726 |
| C++ | 12 | 0.0194198 | 0.0100634 | 0.0506807 | 0.0274677 |
| C# | 13 | 0.0219103 | 0.0042755 | 0.0541407 | 0.0142915 |
| C | 13 | 0.0297815 | 0.0105670 | 0.0611524 | 0.0289224 |
| Zig | 13 | 0.0299680 | 0.0107513 | 0.0616135 | 0.0294966 |
| LL | 19 | 0.0303410 | 0.0100705 | 0.0608587 | 0.0258665 |

Selected seed-0 scene MAEs follow. An arrow marks a new render with
the same scene, seed, sample budget, precision and mesh policy. A
single number is the previously verified image for an unaffected pair.

| Scene | SPP | v4o | C++ | C# | C | Zig | LL |
|---|---:|---:|---:|---:|---:|---:|---:|
| kroken | 4 | 0.066052 → 0.002143 | 0.067282 → 0.004374 | 0.066502 → 0.000794 | 0.095805 → 0.006710 | 0.096630 → 0.010212 | 0.112890 → 0.014613 |
| hair | 2 | 0.040811 → 0.000054 | 0.074531 → 0.055403 | 0.072893 → 0.000054 | 0.186075 → 0.055395 | 0.186075 → 0.055395 | 0.185670 → 0.062282 |
| sanmiguel | 16 | 0.001180 → 0.000410 | 0.003200 → 0.003139 | 0.001050 → 0.000410 | 0.003458 → 0.003120 | 0.003460 → 0.003120 | 0.006727 → 0.003614 |
| bistro | 8 | 0.043302 → 0.004341 | 0.043303 → 0.004341 | 0.049794 → 0.004345 | 0.004320 → 0.004320 | 0.004320 → 0.004320 | 0.015572 → 0.000508 |
| zero-day | 16 | 0.004329 → 0.000035 | 0.031284 → 0.000035 | 0.014546 → 0.000039 | 0.035830 → 0.000048 | 0.036810 → 0.000048 | 0.038434 → 0.000105 |
| villa | 32 | 0.010854 → 0.001059 | 0.010854 → 0.001059 | 0.049603 → 0.001060 | 0.051139 → 0.001027 | 0.052487 → 0.001027 | 0.051783 → 0.000146 |
| bunny-fur | 8 | 0.041665 → 0.000015 | 0.054540 → 0.047858 | 0.051361 → 0.000015 | 0.068725 → 0.047856 | 0.068725 → 0.047856 | 0.068805 → 0.048956 |
| transparent-machines | 16 | 0.000219 | 0.000219 | 0.021719 → 0.000218 | 0.022137 → 0.000250 | 0.022137 → 0.000250 | 0.022134 → 0.000146 |

The affected set covered 82 main renders, 17 repeats and 12 independent
seed controls. The other 71 records include all 26 reference outputs.
We checked scene and asset digests, matching EXR windows and finite
decoded RGB. Each repeat matched its main image exactly, and the seed
controls were distinct. The retained runs used 6 or 16 threads. All new
images requested 16 threads. The accuracy run did not include timing.

Two LL scenes had small increases in MAE relative to 63e5d92e.
For bunny-cloud it rose by 3.94e−7 and FLIP rose by 2.23e−5. For
explosion it rose by less than 2.8e−7 for each of three seeds, while
FLIP decreased for all three. In pavilion-night, C and Zig reduced
both MAE and FLIP, although their mean RGB was 0.291% above v4,
compared with 0.174% and 0.217% before. Signed differences from
one seed do not establish estimator bias.

### Surface shading and geometry

- **kroken and bistro.** A normal map is sampled on its original pixel grid
  with repeat wrapping. C, Zig and LL now keep this grid separate from the
  image-texture pyramid. In a kroken 8×8 window at (550, 734), all 256 first
  C hits now match the reference shading frame and local direction. The
  optimized C++ and C# paths preserve the order of the bilinear weights and
  the tangent-frame transform. In bistro, 479 of 535 aligned C# triangle
  intersections in a separate window at (1464, 656) initially had different
  input vertices. Adding translation last in the forward point transform
  aligned the vertices of all 1,041 common intersections in the new trace.
- **Displacement.** All ten displaced PLY inputs in this set occur in
  kroken. Refinement compares the distance between the two transformed
  endpoints. With an x translation of 256, a length just below 0.1 in
  object space becomes 0.1000061 in FP32 render space. Using the linear
  transform of the difference missed the split. The tests also check
  componentwise division when normalizing and the order of normalization
  relative to the inverse transpose.
- **Displacement textures.** An isolated test of the kroken carpet
  compared the 1,024 × 1,024 resized map and 65,536 fractional UVs.
  In C, computing the sRGB decode table by division reduced the number
  of unequal texel centers from 400,317 to 11. Matching the FP32
  LinearToSRGB8 conversion eliminated those 11 differences. Grayscale
  U8 interpolation in reference order then eliminated the remaining
  16,300 fractional differences. C and Zig matched all 1,114,112 probes
  independently. The FP64 versions of these two ports evaluate the
  transfer function in double precision. With the 2×2 input [21, 141, 202, 106] the reference
  quantizes the 1×1 level to 138 in both builds. The analytic value is
  137.4999775076812 in byte units, so FP64 C and Zig keep 137. These
  counts refer to texture samples.
- **villa.** The procedural bump on the couch uses the noise polynomial
  and partial-octave weights. After aligning noise evaluation, 612 of
  2,048 C shading normals still differed in the window at (552, 744).
  The same 612 hits had different normal derivatives. C and Zig now use
  the magnitude of the original normal difference for degenerate UVs.
- **zero-day and transparent-machines.** The raw matrix inputs agreed in
  C, but 4,207 of 8,540 and 1,888 of 2,003 composed transforms differed,
  respectively. Accumulating the products in reference order aligned
  both streams. Prototypes and instances must use the same render space,
  including the change of basis on both animation endpoints.
- **Emitter sampling.** In two zero-day windows, C++ matched all 2,048
  primary intersections. Among 946 aligned direct-light samples, 689
  chose a different point. The order in which lights with tied bounds
  are partitioned changes which emitter receives each variate. The C++
  light BVH now follows the reference two-ended partition. In LL,
  preserving the separate normalizations for triangle cones and bounds
  aligned the encoded axes of 31,733 emitters in four light trees.
- **Layered materials.** In kroken, LL assigned a constant roughness
  to the textured coating of Metal - Dark. The two layers now resolve
  their own U and V textures and remapping at the shading point.
  Bare conductor roughness also uses its actual image footprint. The
  scalar filter shares the U8 conversion and bilinear weight order
  across roughness, opacity, bump and displacement. With the refreshed
  package the 256 Metal lookups at (208, 1072) went from 244 different
  values to zero. A broader check on three maps found 346 remaining
  differences in 98,304 lookups, including mip-level quantization.
  A 2×2 RGB texture also exposed a difference between material maps
  and geometry lookups in C and Zig. A separate 4×4 test at level one
  exposed the corresponding issue in v4o, C++ and C#. The six ports
  now interpolate each scalar texture channel before averaging in the
  same order as v4. Explicit RGB lookups keep their existing FMA tests.

### Hair and sampling

The curve changes preserve the compensated projection and both
`Point3fi` interval round trips. A hair sample evaluates the mixture
density at the sampled azimuth and evaluates the BSDF at the resulting
direction. These two angles need not round identically. Reconstructing
the longitudinal sine for lobe selection also matters near the last
CDF interval. For 16,384 fixed inputs plus one residual-lobe case, the
v4o sampled directions, first spectral component and PDFs matched v4
in both precisions.

For bunny-fur's gray reflectance and roughness of 0.5, the reference
absorption coefficient is `0x1.0358dp-6f`. The rounded reciprocal gave
`0x1.0358ccp-6f`. Comparing two constant materials, one with reflectance
and the other with the corresponding absorption, isolates the conversion.
The v4o check went from 29 differing samples in 100 cases to zero in FP32.
In LL, the sampled logarithm and angles use wider intermediate arithmetic
before rounding to the selected precision.

### LML compatibility

The measured build used LML `2d50a78`, lml-std `b64e3d8` and
lml-ext `22b618b`. Updating the CLI to `94aae3c` and lml-std to
`d08ad58` produced byte-identical FP32 and FP64 accuracy binaries.
The updated HTTP code is outside the renderer's package graph.

The subsequent lml-ext update to `9693cf7` changed the sampling code.
The renderer uses its bilinear sampling and density functions for patch
emitters. None of the 19 scenes contained one. The patch in bunny-fur
is non-emissive, and the 94 PLY files used by area lights contained only
triangles. The scene comparisons above were therefore reused.

Five patch emitter fixtures, including a warped patch and a volume
integrator, passed the v4 comparison in both precisions. At 128 spp
with four seeds, every decoded RGB value matched the previous LL build
for the same seed. A separate regression exercises a nonzero row that
vanishes when scaled by the largest corner weight. Sampling and inverting
that row failed on the old dependency and passed with `9693cf7` in
both precisions.

The bridge preserves the rounded survival
probability in the exponential samplers. It also selects texture
footprints in normalized UV space. In a separate rectangular EWA test,
32,768 finite samples were within 1.2e−7 of v4 in FP32.

A translated, scaled sign in zero-day triggered the new absolute
inverse residual check. The fallback identity changed 1,007 of 1,024
first hits in one window. Power-of-two row scaling restored the valid
inverse. Render-space transforms use the translation magnitude across
all spatial rows to keep the basis stable when changing the origin.
Replaying 388,945 distinct records from 19 scene setups preserved the
set of valid inputs and rejected all 91 singular records. The last
object-transform change affected nine scenes. The final scalar-image
change covered eight scenes including both pavilion scenes. C and
Zig reused villa because its 15 single-channel maps already used
the same interpolation order.

The LL checkpoint immediately before the LML update already included
some of the scene corrections. Relative to that checkpoint, the final
19-image mean MAE fell from 0.0104954 to 0.0100705 and FLIP from
0.0279590 to 0.0258665. Eight images matched the earlier decoded RGB
exactly. Nine had lower MAE and two increased by less than 5e−7.
This comparison includes later renderer fixes as well as the LML update.

### Sample count and seed checks for hair

An additional 64×64 window for each hair material compares two seeds
at (192, 320) for hair and (768, 128) for bunny-fur. The final column is
MAE **after** averaging each implementation's two images and comparing
it to the two-seed reference average. These local controls check seed
sensitivity. They cannot establish convergence of the full image.

| Scene | Port | Seed 0 | Seed 1 | Two-seed image mean |
|---|---|---:|---:|---:|
| hair | v4o | 0.146370 → 0.000012 | 0.142624 → 0.000001 | 0.142856 → 0.000006 |
| hair | C++ | 0.336254 → 0.259223 | 0.304239 → 0.221387 | 0.311386 → 0.233366 |
| hair | C# | 0.315549 → 0.000012 | 0.318046 → 0.000002 | 0.307339 → 0.000007 |
| hair | C | 0.826211 → 0.259211 | 0.891274 → 0.221387 | 0.801850 → 0.233360 |
| hair | Zig | 0.826211 → 0.259211 | 0.891274 → 0.221387 | 0.801850 → 0.233360 |
| hair | LL | 0.850337 → 0.276557 | 0.850109 → 0.235791 | 0.799632 → 0.248680 |
| bunny-fur | v4o | 0.235429 → 0.000021 | 0.234636 → 0.000054 | 0.190832 → 0.000037 |
| bunny-fur | C++ | 0.299409 → 0.268116 | 0.299061 → 0.273084 | 0.236134 → 0.216833 |
| bunny-fur | C# | 0.300917 → 0.000021 | 0.293828 → 0.000054 | 0.233947 → 0.000037 |
| bunny-fur | C | 0.356624 → 0.268165 | 0.357465 → 0.273082 | 0.273913 → 0.216861 |
| bunny-fur | Zig | 0.356624 → 0.268165 | 0.357465 → 0.273082 | 0.273913 → 0.216861 |
| bunny-fur | LL | 0.356394 → 0.274818 | 0.353918 → 0.277942 | 0.273434 → 0.222794 |

In the same windows, we checked the four ports with the largest
remaining hair differences at 32 samples per pixel. The comparisons
reuse the two matching v4 images at 32 spp. Both columns compare
the corrected port with v4 at the indicated sample count, seed 0.
All eight local MAEs decreased as the sample count increased.

| Scene | Port | Original spp | MAE at original spp | MAE at 32 spp |
|---|---|---:|---:|---:|
| bunny-fur | C++ | 8 | 0.268116 | 0.165294 |
| bunny-fur | C | 8 | 0.268165 | 0.165270 |
| bunny-fur | Zig | 8 | 0.268165 | 0.165270 |
| bunny-fur | LL | 8 | 0.274818 | 0.168282 |
| hair | C++ | 2 | 0.259223 | 0.176241 |
| hair | C | 2 | 0.259211 | 0.176236 |
| hair | Zig | 2 | 0.259211 | 0.176236 |
| hair | LL | 2 | 0.276557 | 0.188500 |

### Remaining numerical differences

For sanmiguel the camera scale depends on how the tangent of the half
field of view rounds. Changing just this projection in a diagnostic
build aligned the first rays of two 8×8 windows (2,048 samples). The
existing C and Zig tangent is closer to the mathematical value on that
input. It is retained. Similarly, the C hair angles agreed with the
extended-precision `atan2` and `asin` results rounded to FP32 on all
16,384 inputs, while the platform math library differed on 2,641 and
1,241 inputs. Later bounces can amplify either difference.
