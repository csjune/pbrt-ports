# Regression Tests by CPU Port Defect

[Seven-way non-PGO results](CPU_PARITY.md) · [CPU reference selection](V4_REFERENCE.md) · [Numerical precision & parity policy](PRECISION.md) · [Cross-port optimization matrix](OPTIMIZATIONS.md)

Unit tests feed identical inputs directly into individual functions. Defects that cannot be isolated in a single function—parser configuration, RNG consumption order, medium boundaries, repeatability—are covered by passing small scenes to the real executables. This does not automatically imply identical results across different CPU compilers and math libraries.

## How to Reproduce

Run from the repository root with Python 3.10+ and non-PGO CPU executables. `PORT` and `REF` must be distinct executables, with `REF` built from the unmodified, pinned `v4/` submodule in the same precision. Shared checks require no personal measurement data or network access beyond the explicitly specified external scenes.

```sh
python3 tools/check_parity_cli.py "$PORT" -v
python3 tools/check_parity_cli.py "$PORT" --reference "$REF" --strict -v
python3 tools/check_path_parity.py "$PORT" "$REF"
python3 tools/check_path_parity.py "$PORT" "$REF" --case glasspath --case glassvolpath --spp 1024 --seeds 4
python3 tools/check_path_parity.py "$PORT" "$REF" --case fog_point --case fog_point_two --case fog_point_six
python3 tools/check_path_parity.py "$PORT" "$REF" --case fog_surface --case fog_area --case grid_point
python3 tools/check_path_parity.py "$PORT" "$REF" --case fog_tri_single --case fog_tri_pair --case fog_area --case fog_point
python3 tools/check_rgb_tables.py "$REF_TABLE_CPP" "$PORT_TABLE_CPP_OR_BIN"
python3 -m unittest discover -s tools -p test_parity.py
python3 tools/check_path_parity.py "$PORT" "$REF" --scenes "$SCENES" --case night --case night_repeat --case nanovdb
```

- [157-input generator](../tools/parity_cases.py) and [shared CLI check](../tools/check_parity_cli.py): the default 104 checks cover 87 setting-delta pairs, 16 standalone inputs, and a clip-plane black-image check. All decode FP32 PFM outputs and verify dimensions and finite values. Black images are allowed only for the two specified clip-plane renders. `--strict` also compares changed-pixel counts against upstream and separately checks exact RGB numerical agreement on all 157 images; matching whether a pair changes does not guarantee numerical agreement.
- [Path comparison](../tools/check_path_parity.py): 49 generated candidate/reference pairs and two same-binary repeats, plus 3 external cases when `--scenes` is given. Defaults to seed 0 and 1 thread. In the default and energy modes, `--seeds N` compares images averaged across seeds `0` through `N−1`. Surface cases default to 32 spp; SPPM uses fixed per-grid budgets; MLT uses a separate mutation budget; external night (160×85) and cloud (24×16) cases use 128 spp. `--case` can be repeated.
- For a reference rebuild use `--exact`: compare the FP32 RGB payload **per seed**, including signed zero, rather than the PFM header or an average. `--max-rel-mean PCT` instead checks the mean RGB change in percent. These options are mutually exclusive. With neither option, MAE `1e-5` is a diagnostic threshold for spotting sample-path divergence, not a test for statistical energy bias.
- `*_repeat` runs the **same port** twice in fresh processes (seed 0 normally; every selected seed with `--exact`). Upstream's mixed-material key includes object addresses, so those scenes are tested for repeatability only.
- Comparisons report `FAIL` (value mismatch) or `ERROR` (execution, file or format error) without an expected-failure list. The default 104 port CLI checks need no upstream executable. See the [reference policy](V4_REFERENCE.md) for the separate CI comparisons against C and v4.

The spectral table comparison command takes upstream `rgb2spec_opt` C++ output and a port's C++ or little-endian binary output for the **same colorspace**. Differences in table generation are separate from lookup formulas; any single mismatch exits with code 1.

## Branch Checks for Sampling and Media

| Divergence point | Inputs and controls | Direct tests / scenes |
|---|---|---|
| Spectral table coordinates and density | Channel ties, grid points, emissive color normalization, cached vs. on-the-fly evaluation, 365, 410, 608, 710 nm | [v4o](../v4o/src/pbrt/util/color_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/ColorTests.cs), [C](../c/tests/test_media_lights.c), [LL](../ll/tests/test_math.ll), [table file](../tools/check_rgb_tables.py) |
| Wavelength and distance sampling | Visible wavelength/PDF rounding, exponential distance at `u=1`, survival-probability tails | [C optics](../c/tests/test_core_optics.c), [C media](../c/tests/test_media_lights.c), [LL](../ll/tests/test_math.ll), and `lml-ext/tests/test_sample_geometry.ll` |
| Phase function | Tilted frames, isotropic/anisotropic/clamp boundaries, sampled direction and PDF | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll) |
| Medium tracking | First and second collisions, no-medium surface and absorption-only controls | [v4o](../v4o/src/pbrt/media_test.cpp), [C#](../cs/tests/Pbrt.Tests/MediaTests.cs), [C](../c/tests/test_media_lights.c), [LL](../ll/tests/test_parity_fixes.ll), `fog_point*`, `fog_neutral*`, `fog_clear`, `fog_absorption` |
| Triangle area lights | Spherical coordinates, cosine weights, normals, position error, shadow seed, area fallback | [v4o sampling](../v4o/src/pbrt/util/sampling_test.cpp) · [shapes](../v4o/src/pbrt/shapes_test.cpp) · [lights](../v4o/src/pbrt/lights_test.cpp), [C# sampling](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs) · [shapes](../cs/tests/Pbrt.Tests/ShapesTests.cs), [C](../c/tests/test_media_lights.c), [LL sampling](../ll/tests/test_core.ll) · [VolPath](../ll/tests/test_phase5.ll), `fog_tri_single`, `fog_tri_pair`, `fog_area`, `fog_point` |
| Surface, grid & NanoVDB media | Rough conductor reflection & surface `wo`, `ApplyInverse(Ray)` error & boundary DDA, disk/EqualArea/infinite-light `pLight` FMA, NanoVDB trilinear/majorant | [v4o BSDF](../v4o/src/pbrt/bsdfs_test.cpp) · [media](../v4o/src/pbrt/media_test.cpp), [C# BSDF](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [media](../cs/tests/Pbrt.Tests/MediaTests.cs), [C optics](../c/tests/test_core_optics.c) · [media](../c/tests/test_media_lights.c), [LL math](../ll/tests/test_math.ll) · [VolPath](../ll/tests/test_phase5.ll), and `lml-ext/tests/test_nanovdb.ll`, `fog_surface`, `homogeneous`, `grid_point`, `grid`, `nanovdb` |
| Coating, dielectric, conductor & AreaLight | Local BSDF frames, rough dielectric `Sample_f`, `TrowbridgeReitz`/`Conductor` PDF, `Refract` normal dot, `DiffuseAreaLight::SampleLi` normalization | [v4o](../v4o/src/pbrt/bsdfs_test.cpp) · [C# BSDF](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [C# lights](../cs/tests/Pbrt.Tests/LightsTests.cs) · [C optics](../c/tests/test_core_optics.c) · [LL core](../ll/tests/test_core.ll) · [LL math](../ll/tests/test_math.ll), `cc*`, `cd*` |
| Spectral table generation (`rgb2spec_opt`) | Uncontracted fit, host vs Zero-CRT `cbrt`, four complete shipped tables vs matching generated CPU sources | [test_parity.py](../tools/test_parity.py) `test_rgb2spec_opt_res16_parity`, [check_rgb_tables.py](../tools/check_rgb_tables.py) |

### Current seven-way checks

Run the following with **FP32** non-PGO builds, once per port, to reproduce the 15 direct CPU checks in [CI](../.github/workflows/ci.yml). The complete default suite has 49 different-renderer checks and two same-renderer repeats. The second command measures the strict four-seed residuals in either precision, **not** the separate ±4% energy gate. See the [measured failures](CPU_PARITY.md#limits-and-diagnostics).

```sh
python3 tools/check_path_parity.py --case fog_flat_point --case fog_flat_area \
    --case grid_two --case grid --case grid_point --case fog_surface --case fog_area \
    --case homogeneous --case cc --case cd --case ccmd --case cdmd --case cc_front \
    --case cc_direct --case cc_flat "$PORT" "$REF"
python3 tools/check_path_parity.py "$PORT" "$REF" --spp 128 --seeds 4
```

| Regression | Repro → change | Entry point |
|---|---|---|
| Mixed temperature/density extents; empty event draw | `df57180` → `4d6d76c`, `49e56b9` → `179567e` | [C](../c/tests/test_media_lights.c), [Zig](../zig/src/geo/media.zig), `explosion` |
| Subsurface entry footprint | `42e80f6` → `a5751ca` | [LL scene](../ll/tests/test_phase5.ll), `head` |
| Disk/hemisphere and filter table | `0c78cef` → `dfaab72`, `7976ff2` → `922b61f` | [C camera](../c/tests/test_tex_film.c), [C# filters](../cs/tests/Pbrt.Tests/FiltersTests.cs), [LL math](../ll/tests/test_math.ll), [v4o sampling](../v4o/src/pbrt/util/sampling_test.cpp) |
| Emitter and phase | `e7c8f3a` → `d6c7c6e`, `b5c913e` → `df39bf6` | `fog_tri_single`, `fog_tri_pair`, `fog_point_two`, `fog_point_six` |
| Triangle receivers and sphere | `3b87068` → `511378b`, `8fd2a9b` → `0cd6d9a` | `fog_flat_point`, `fog_flat_area`, `fog_area`, [C](../c/tests/test_geo_bvh.c), [C#](../cs/tests/Pbrt.Tests/ShapesTests.cs) |
| LL smooth triangle normal | `ab1d92b` → `6120a87` | [parity/triangle_shading_normal](../ll/tests/test_parity_fixes.ll), [coated panel and real-scene comparisons](CPU_PARITY.md#ll-smooth-triangles) |
| LL geometric normal on triangle hits | `247013c` → `a32ce8c` | [parity/tri_emitter_normal and parity/tri_normal_edges](../ll/tests/test_parity_fixes.ll), [secondary rays](CPU_PARITY.md#ll-ganesha-secondary-rays-and-fp64-tangents) |
| LL double tangent and product rounding | `bf67713` → `048702d` | [fp64/difference_of_products and fp64/cross_product_rounding](../ll/tools/gen_fp64.py) |
| Frames, Fresnel, BSDF and PDF | `5856c11`, `5b3febf` → `40b7a36` | `cc*`, `cd*`, [cpp](../cpp/src/pbrt/bsdfs_test.cpp), [LL](../ll/tests/test_core.ll) |
| Grid entry, LL light sampling | `10bc25c` → `0f39a0c`, `c394d48` → `672ae5b` | `grid_two`, `grid`, `homogeneous`, [LL](../ll/tests/test_core.ll) |
| Double near plane and secondary shadow | `04c7628` → `20beb72`, `lml-ext` `e0dabc2` → `db2f7a2`, pin `ff49b6b` | [LL double camera](../ll/tools/gen_fp64.py), [LL shadow](../ll/tests/test_phase5.ll), [Zig](../zig/src/core/film_camera.zig), [C](../c/tests/test_tex_film.c) |
| Coefficient generation, not just shipped tables | `eab8407` → `fcdfb87` | `test_rgb2spec_opt_res16_parity` with `PBRT_REQUIRE_RGB2SPEC_PARITY=all` |

The original checks below remain useful. `00e1cdb` fixed [15 CPU test oracles](CPU_PARITY.md#reference-tests) without changing the renderer in `25a92cf`.

### Seven-way checks against `25a92cf`

Use [these builds](V4_REFERENCE.md) and disable native training in the ports. See the [CI matrix](../.github/workflows/ci.yml) for executable locations and prerequisites. Run from the repository root, with the matching `v4` build and all six ports available:

```sh
PBRT_V4_TABLE_DIR=v4/build python3 -m unittest discover -s tools -p test_parity.py -k tables_against_cpu_reference
PBRT_REQUIRE_RGB2SPEC_PARITY=all python3 -m unittest discover -s tools -p test_parity.py -k rgb2spec_opt_res16_parity
python3 tools/check_path_parity.py "$ZIG" "$C" --exact
python3 tools/check_path_parity.py "$CPP" "$V4O"  # FP32, normal non-conservative kernels
python3 tools/check_path_parity.py "$PORT" "$REF" --spp 128 --seeds 4 --max-rel-mean 4.0
python3 tools/check_parity_cli.py "$PORT" --reference "$REF"
```

| Change | Test first → implementation | Evidence and limits |
|---|---|---|
| Binary64 phase, chord, distance and disk support | `6848441` → `8477bbd`, `ce6ee03`; lml-ext `0443af3` → `00ce79c` | [Sampling and validation](CPU_PARITY.md#binary64-sampling-and-the-single-child-traversal-key) |
| LL double sum of products and full-width MBVH8 single-hit key | `874293e` → `37fbc3b`, `228deeb` → `181c02c` | [Width check](../ll/tests/check_fp64_keys.py), `tabvolpatha`, `tabvolpathb` |
| Wavefront medium and shadow seeds, raw incoming direction | `1fb31db` → `4f67776`, `a715681` → `28e75f5` | [C](../c/tests/test_wavefront.c), [Zig](../zig/src/integrators/wavefront.zig); coverage count alone missed a displaced dark pixel |
| FP32 spherical triangle | `6c013b8` → `b5bcf28` | [cpp `TriangleHalfChordRounding`](../cpp/src/pbrt/util/sampling_test.cpp) tests PDF and barycentrics. [LL](../ll/tests/test_phase5.ll) has a separate one-sample shadow endpoint check. The 32-spp port control is not upstream bit identity. |
| Medium position at a second scatter | `57ce897` → `2911fb0` | [C](../c/tests/test_media_lights.c), [C#](../cs/tests/Pbrt.Tests/MediaTests.cs), [LL](../ll/tests/test_math.ll), [Zig](../zig/src/geo/media.zig). Displacement rounds before addition. Test separate from shape-specific arithmetic. |
| Coefficients and floor reflectance | `c5a2b9c`, `58ddd9a` → `4f2488e` | [cpp](../cpp/src/pbrt/util/color_test.cpp), [v4o](../v4o/src/pbrt/util/color_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/ColorTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll), [Zig](../zig/src/core/spectrum.zig). Include actual wavelengths near the glass-path roulette split. |
| Tables, fitters, tool selection | `33da09d` → `462403e`; `851ca09` → `a709d45`, `678f6da` | [Fitter and data checks](../tools/test_parity.py) require all seven programs in the full job. A missing generator is not a successful comparison. |
| Visible inverse and power packet | `7f47cb9` → `febff7e` | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [cpp](../cpp/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SpectrumTests.cs), [C](../c/tests/test_core_optics.c), [Zig](../zig/src/root.zig), [LL wavelengths](../ll/tests/test_math.ll) and [alias boundary](../ll/tests/test_core.ll). The 830 nm lane is supported only in the FP32 packet. |
| ZSobol dimension overflow | `92c7e95` → `f9f599f` | [Zig sample indices](../zig/src/core/sampling.zig) at dimensions 3, 4, 5, 63 and 64; [Wavefront medium control](../zig/src/integrators/wavefront.zig) at 4 and 8 spp. [Explicit ZSobol comparison](CPU_PREFLIGHT.md#zig-zsobol-dimension-width) |
| Seven-engine runner | `d760a09` → `52fd6a4` | [Plan and checkpoint tests](../tools/test_bench.py), not performance samples. Old five-engine checkpoints must not be resumed as seven-engine runs. |

The FP32 control comparisons with C for LL, Zig and C# remain enabled. The extra C++ pair is checked against one another, not C. The two-precision `--exact` Zig/C check covers synthetic scenes only. No threshold above establishes full-scene equivalence.

## Historical Defect → Test Index

| Audit / path | Input or decision point | Tests |
|---|---|---|
| A01, B01 | Angle 359.9997° and full sphere, worker FTZ/DAZ and real subnormal I/O | `phifull/phiwide/phicut`, [sys_thread_pool](../c/tests/test_main.c) |
| A02 | BSSRDF scale 1/15 in Path and VolPath | `tabpatha/b`, `tabvolpatha/b`, and repeat seeds |
| A03–05, C11 | Coating thickness, texture, seed, g, sample count, depth; coated-conductor internal reject/accept and independent MIS density | `cc*`, `cd*`, [C](../c/tests/test_core_optics.c) · [LL](../ll/tests/test_core.ll) · [C#](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [v4o](../v4o/src/pbrt/bsdfs_test.cpp) |
| A06–07 | 8/9-level textures, 32/33-level materials, cyclic references | `mat*`, `mix*`, `scale*`, [transport check](../tools/check_transport_cli.py) |
| A08–10 | Default spp, stratified grids and jitter, four randomization modes | `ind*`, `strat*`, `sam*`, `*none`, [LL](../ll/tests/test_core.ll) |
| A11–12 | Scene jitter options, BDPT/MLT normalization | `pathpixel`, `pathwave`, `volpathpixel`, `volpathwave`, `*reg` |
| A13–14, C01–02, C08 | Light selection, distance, Power floor, black lights, spectral, mesh units, AliasTable | `ex*`, `weak*`, `two*`, [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll), [lights & transport](../tools/check_transport_cli.py) |
| B02, B06 | Large EWA footprints, ellipse equations, filter grids 1,056×1,024 and 4,128×64 | [C film](../c/tests/test_tex_film.c), [v4o Image](../v4o/src/pbrt/util/image_test.cpp), `wide32/33`, `core/v4_filter_sampler` |
| B03–04, C07 | BSSRDF radius, inversion, candidates, exit tangent; sphere interval arithmetic and surface coordinates | [v4o](../v4o/src/pbrt/shapes_test.cpp), [C](../c/tests/test_geo_bvh.c), [LL](../ll/tests/test_parity_fixes.ll), `tabvolpath*` |
| B05, C12–13 | Hair width, I₀, attenuation; conductor Fresnel and measured BRDF | [C optics](../c/tests/test_core_optics.c), [LL Phase 5](../ll/tests/test_phase5.ll), [v4o BSDF](../v4o/src/pbrt/bsdfs_test.cpp) |
| B07 | Hash collisions, duplicate photons, normal weighting, photon dimensions, FP32 repeatability | [SPPM](../tools/check_sppm.py), `sppm_*` (8 cases), [SPPM.PhotonBounceDimensions](../v4o/src/pbrt/cpu/integrators_test.cpp) |
| C03–04, C10 | Sphere/disk/curved-surface emission points, projected PDF, perspective connection, rectangular incident samples | [LL shapes](../ll/tests/test_phase5.ll), [LL `core/patch_incident`](../ll/tests/test_core.ll), `patch`, `patch_depth1/2`, `patch_volume`, `patch_warped`, [portals](../tools/check_portal_bdpt.py) |
| C05–06 | Long paths, empty bounds, sample budgets | [check_deep_paths](../tools/check_transport_cli.py), [portals & MLT](../tools/check_portal_bdpt.py) |
| C09 | Homogeneous and grid media, declaration-time transforms, NanoVDB | [check_medium_space](../tools/check_transport_cli.py), `homogeneous`, `grid`, `nanovdb` |
| C14–17 | Mixed-material repeatability, mesh normal summation, float attributes/binding | `mix_repeat`, [meshes](../tools/check_mesh_cli.py), [LL packages](../ll/tests/check_packages.py), port sampling unit tests |
| HDR environment maps, portals, BDPT | CDF knots, zero cells, film/splat accumulation, portal transport & repeatability | [C optics](../c/tests/test_core_optics.c), [LL math](../ll/tests/test_math.ll), [portals](../tools/check_portal_bdpt.py), [film](../tools/check_film_cli.py), `bdpt_repeat`, `night`, `night_repeat` |
| Camera, ray differentials, triangles, curved surfaces, checker, normals | Filter inputs and shear formulas, transformed vertex normals, UV vs. shading differential separation, post-refraction patterns | [general transport](../tools/check_surface_cli.py), [coordinates & filters](../tools/check_transport_cli.py), [C#](../cs/tests/Pbrt.Tests/AggregatesTests.cs), [LL](../ll/tests/test_parity_fixes.ll) |
| Coating & glass follow-up paths | Plain silver, plane/sphere, front/oblique views, direct/multi-bounce, Path/VolPath, critical angle and medium selection | `ag`, `cc*`, `cd*`, `glass*`, [C optics](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll) |
| Diffuse reflection | Four samples on floor in front of glass, three disk-edge sample directions and zero PDF | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll), and `lml-ext/tests/test_sample_geometry.ll` |

This index maps defect classes to reproduction points. It does not claim that every port has independent unit tests for every item, or that every branch and official scene is proven equivalent. Differences that appear only in full scenes retain reference comparisons; once the first diverging function is identified, that input is also pinned as a unit test.
