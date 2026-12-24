# Coating, RGB2Spec Tables, Night BDPT, and Strict Parity Fixes

[Test index](V4_PARITY_TESTS.md) · [Media path fixes](V4_PARITY_MEDIA.md) · [Sampling and media fix results](V4_PARITY_SAMPLING.md) · [Synthetic scene generation and reference comparison](../tools/check_path_parity.py) · [RGB table comparison](../tools/check_rgb_tables.py)

**Results:** All 7 coated material path cases (`cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, `cc_flat`) that failed across all four ports through `7138c14` now pass on all four ports, achieving **48/48** on the synthetic path parity suite [check_path_parity.py](../tools/check_path_parity.py) and **7/7** on 4-seed coating checks (`MAE ≤ 1e-5`). For `rgb2spec_opt` (`res=64`, 9,437,440 coefficients across 4 color spaces), `v4o == v4`, `cs == v4`, and `c == ll` all have **0 mismatches**; the remaining differences for `c`/`ll` vs. `v4` occur solely at boundary cells between Zero-CRT ≤ 0.5-ULP `cbrt` and glibc `cbrt` (up to 3 ULP). Mean MAE across the 157-scene small audit suite dropped by 2,282×–16,966×, and `--strict` failures decreased on all four ports. Upstream `v4` (`5345b61`) and external `lml-ext` were not modified; all verification used non-PGO CPU FP32 builds and is not an official benchmark.

## 1. Root Causes and Fixes

1. **Coated BSDFs, dielectrics, conductors, `Refract`, and `DiffuseAreaLight` (`cc*`, `cd*`).**
   - `Frame::FromLocal`: unified on upstream GCC's `x → y → z` FMA association order.
   - `DielectricBxDF::Sample_f`: for rough dielectric sampling, rounded the Z term separately via `dotWoWm = FMA(wo.x, wm.x, wo.y * wm.y) + wo.z * wm.z` and reused that value in `FrDielectric`, `Reflect`, `4 * |dotWoWm|`, `denom`, and `ft` (while keeping the FMA dot product inside `TrowbridgeReitzDistribution::D(wo, wm)`).
   - `TrowbridgeReitzDistribution::D`, `Lambda`, `D(w, wm)`: matched `onePlusE = FMA(tan2, FMA(sy, sy, cx * cx), 1.0f)`, `alpha2 = FMA(sy, sy, cx * cx)`, `sqrt(FMA(alpha2, tan2, 1.0f))`, and the `y`-first FMA dot product in `ll` `@pbrt_tr_d_wm`.
   - `ConductorBxDF` PDF: unified `f_and_pdf` and `PDF` to use the same operation order.
   - `Refract`: upstream `Refract(Vector3f wi, Normal3f n, ...)` uses the compensated dot product `Dot(Normal3f, Vector3f)` (`FMA(n.x, wi.x, SumOfProducts(n.y, wi.y, n.z, wi.z))`). Replaced `c` `pbrt_refract` with `v3_dot_normal` and `ll` `@pbrt_refract` with `@pbrt_dot_normal` to eliminate 1-ULP deviations in coated outgoing directions.
   - `DiffuseAreaLight::SampleLi`: upstream GCC computes the squared length in `Normalize(ss->intr.p() - ctx.p())` using `y`-first FMA (`FMA(dz, dz, FMA(dx, dx, dy * dy))`). Matched `cs` `DiffuseAreaLight.TrySampleLi` (FP32) and `ll` `@sample_li` (`@pbrt_vec3_normalize_y_first`).
   - **Sensitivity note:** `LayeredBxDF::f` seeds its RNG with `RNG(Hash(seed, wo), Hash(wi))`, while `LayeredBxDF::PDF` uses `RNG(Hash(seed, wi), Hash(wo))`. Even a 1-ULP difference in `wo` or `wi` therefore sends the entire internal random walk down a completely different branch. These fixes restore upstream rounding order directly, with no precision change, artificial clamp, or ε offset.

2. **`rgb2spec_opt` (`res=64`, 4 color spaces).**
   - All four ports (`v4o`, `cs`, `c`, `ll`) restored the 10 upstream GCC `double` FMA contraction sites and the `eval_jacobian` division, yielding 0 mismatches for `v4o == v4`, `cs == v4`, and `c == ll`.
   - `c` and `ll` keep their Zero-CRT ≤ 0.5-ULP `cbrt` without linking `libm` or LGPL glibc code. As a result, standalone `rgb2spec_opt` outputs from `c` and `ll` are bit-identical across all 4 color spaces, differing from glibc `cbrt`-based `v4` only at boundary cells.
   - **Shared pregenerated LUTs (`data/rgbspectrum/`):** To ensure all 5 runtime renderers embed identical 64³ tables regardless of OS or `libm`, four `.bin` files generated from upstream `v4` `5345b61` (9,437,444 B each, [SHA256SUMS](../data/rgbspectrum/SHA256SUMS)) are committed to the repository, and default builds of `c` (`#embed`), `ll` (`.incbin`), `cs` (`EmbeddedResource`), and `v4o` ([bin_to_rgbspectrum_cpp.py](../tools/bin_to_rgbspectrum_cpp.py)) all consume them. All 7 `c` and `ll` binaries remain Zero-CRT (`NeededLibraries: []`).

3. **`pavilion-night` BDPT and `--strict` parity.**
   - `HotInstance`: matched ray/surface intersection transforms and left-to-right `tScaled` FMA association order.
   - `Image::BilerpChannel` and `BilerpRGB`: matched FMA order in `v4o`, `cs`, and `c` (`ll` retains external `lml-ext` bilinear interpolation).
   - `v4o` `PixelSensor::ToSensorRGB`: matched scalar multiply/add order to upstream.

Key implementations: [v4o BSDF](../v4o/src/pbrt/bxdfs.h), [v4o aggregates](../v4o/src/pbrt/cpu/aggregates.cpp), [v4o image](../v4o/src/pbrt/util/image.h), [v4o film](../v4o/src/pbrt/film.h), [v4o rgb2spec_opt](../v4o/src/pbrt/cmd/rgb2spec_opt.cpp); [C# BSDF](../cs/src/Pbrt/Bxdfs.cs), [C# Lights](../cs/src/Pbrt/Lights.cs), [C# MBVH8](../cs/src/Pbrt/Cpu/MBVH8.cs), [C# Image](../cs/src/Pbrt/Util/Image.cs), [C# rgb2spec_opt](../cs/src/Pbrt.Rgb2SpecOpt/Program.cs); [C bxdf](../c/src/core/bxdf.h), [C bvh](../c/src/geo/bvh.c), [C texture](../c/src/core/texture.c), [C rgb2spec_opt](../c/src/apps/rgb2spec_opt_main.c); [LL bxdf](../ll/lib/core/bxdf.ll), [LL lights](../ll/lib/core/lights.ll), [LL scattering](../ll/lib/math/scattering.ll), [LL linalg_shims](../ll/lib/math/linalg_shims.ll), [LL rgb2spec_opt](../ll/apps/rgb2spec_opt/rgb2spec_opt.ll).

## 2. Verification Results

### 7 coating cases and 48 synthetic paths (`check_path_parity.py`, 6 threads, threshold `MAE ≤ 1e-5`)

Prior values are from [V4_PARITY_SAMPLING.md](V4_PARITY_SAMPLING.md) (32 spp, seed 0). After these fixes, **all four ports pass 48/48 synthetic paths and 7/7 4-seed coating cases**.

| Scene (32 spp, seed 0) | v4o prev → cur | C# prev → cur | C prev → cur | LL prev → cur |
|---|---:|---:|---:|---:|
| `cc` | 2.35e-3 → 2.93e-8 | 3.70e-3 → 5.59e-8 | 3.74e-3 → 2.08e-7 | 3.76e-3 → 2.43e-7 |
| `cd` | 1.25e-3 → 2.86e-8 | 1.54e-3 → 5.44e-8 | 1.45e-3 → 2.02e-7 | 1.80e-3 → 2.37e-7 |
| `ccmd` | 9.24e-4 → 2.75e-8 | 9.53e-4 → 5.22e-8 | 1.01e-3 → 1.99e-7 | 1.03e-3 → 2.31e-7 |
| `cdmd` | 6.68e-4 → 2.69e-8 | 6.51e-4 → 5.15e-8 | 7.13e-4 → 1.97e-7 | 7.32e-4 → 2.31e-7 |
| `cc_front` | 1.63e-3 → 3.57e-8 | 2.05e-3 → 5.10e-8 | 2.28e-3 → 1.93e-7 | 2.10e-3 → 2.33e-7 |
| `cc_direct` | 1.26e-3 → 3.17e-8 | 1.24e-3 → 4.09e-8 | 1.77e-3 → 1.58e-7 | 1.55e-3 → 1.93e-7 |
| `cc_flat` | 1.52e-3 → 3.41e-8 | 2.65e-3 → 4.82e-8 | 1.86e-3 → 1.83e-7 | 2.49e-3 → 2.23e-7 |

Mean image MAE ranges across 7 coating cases × 4 seeds (0–3):

| Port | 48-case baseline pass | 4-seed coating pass | 4-seed coating MAE range | `cc` mean RGB Δ |
|---|---:|---:|---:|---:|
| v4o | 48/48 | 7/7 | `2.12e-8 – 2.44e-8` | `+0.000006%` |
| C# | 48/48 | 7/7 | `3.47e-8 – 4.72e-8` | `+0.000007%` |
| C | 48/48 | 7/7 | `1.47e-7 – 1.95e-7` | `-0.000049%` |
| LL | 48/48 | 7/7 | `1.84e-7 – 2.41e-7` | `-0.000064%` |

### `rgb2spec_opt` (`res=64`, 2,359,296 coefficients per color space, 9,437,440 total)

| Color space | `v4o vs v4` | `cs vs v4` | `c vs ll` | `c vs v4` (scale / coeffs) | `ll vs v4` (scale / coeffs) |
|---|---:|---:|---:|---:|---:|
| `sRGB` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 47,630 | 0 / 47,630 |
| `DCI_P3` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 43,729 | 0 / 43,729 |
| `REC2020` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 39,139 | 0 / 39,139 |
| `ACES2065_1` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 35,731 | 0 / 35,731 |

### External scenes: `nanovdb`, `pavilion-night` 160×85 128 spp, and 1600×850 16 spp

The `1e-5` threshold in `check_path_parity.py` was kept unchanged. On `pavilion-night` 160×85 128 spp (4 seeds), compiler/`libm` ULP divergence in multi-bounce BDPT still reports `FAIL` (RC=1) against the `1e-5` diagnostic threshold, but both MAE and `|Δ|` improved relative to [V4_PARITY_SAMPLING.md](V4_PARITY_SAMPLING.md) and [V4_PARITY_FOLLOWUP.md](V4_PARITY_FOLLOWUP.md).

| Port | `night_repeat` | `nanovdb` MAE (Δ) | `night` 160×85 128 spp 4-seed MAE (Δ) | Previous `night` MAE (Δ) |
|---|---:|---:|---:|---:|
| v4o | PASS (0 diff) | `1.302e-6` (`-0.000309%`) | `0.00202058` (`+0.955990%`) | `0.00228728` (`+0.69933%`) |
| C# | PASS (0 diff) | `8.538e-7` (`-0.000203%`) | `0.00239458` (`-0.063780%`) | `0.00247491` (`-0.30297%`) |
| C | PASS (0 diff) | `5.513e-7` (`+0.000123%`) | `0.00241326` (`-0.011599%`) | `0.00238163` (`+0.07868%`) |
| LL | PASS (0 diff) | `1.350e-6` (`-0.000321%`) | `0.00244818` (`-0.099460%`) | `0.00257789` (`-0.32355%`) |

Full-resolution `pavilion-night` 1600×850, 16 spp, 6 threads, seed 0, FP32 PFM (`savefp16=false`, 4,080,000 floats), 2-run repeatability and comparison against upstream (`v4` reference hash `43b7f8507be8c5ea`, 0 non-finite values):

| Port | RGB FP32 SHA-256 (first 16 hex) | Repeat diff | Non-finite | Δ vs `v4` | MAE vs `v4` | Max channel abs diff |
|---|---|---:|---:|---:|---:|---:|
| v4o | `5a934f53ca8fd394` | 0 | 0 | `-0.18131%` | `0.00588099` | `78.16431` |
| C# | `0c0dbca123daa730` | 0 | 0 | `+0.20326%` | `0.00714787` | `65.98289` |
| C | `c20a47769c8c3468` | 0 | 0 | `+0.40617%` | `0.00735985` | `91.81537` |
| LL | `a8aecd8023e619a9` | 0 | 0 | `+0.32632%` | `0.00763852` | `89.73511` |

(Previous [V4_PARITY_FOLLOWUP.md](V4_PARITY_FOLLOWUP.md) 1600×850 MAE: C `0.00898807`, LL `0.00902754`.)

### 157-scene small audit and `check_parity_cli.py --strict`

- Baseline [shared CLI check](../tools/check_parity_cli.py): **104/104** passing on all four ports.
- `--strict` (261 checks = 104 baseline + 157 bit-exact pixel checks) still flags 155–156 bit mismatches due to last-bit boundaries in compiler and Zero-CRT math functions (`expf`, `logf`, `sincosf`, `cbrt`), but mean MAE fell to the `1e-8 – 1e-7` range.

| Port | `--strict` fails prev → cur | Mean MAE prev → cur | Max MAE (scene) | Changed-pixel count match (87 pairs) | RGB bit-exact |
|---|---:|---:|---:|---:|---:|
| v4o | 159 → 156 | `0.000508966` → `3.0e-8` | `7.7e-8` (`expathbvh`) | 86/87 (`volpath`/`volpathreg`: 72 vs 73) | 2/157 (`phiwide`, `phicut`) |
| C# | 161 → 156 | `0.000747449` → `7.2e-8` | `9.69e-7` (`tabvolpatha`) | 86/87 (`volpath`/`volpathreg`: 72 vs 73) | 2/157 (`phiwide`, `phicut`) |
| C | 160 → 155 | `0.000536190` → `2.19e-7` | `5.46e-7` (`phifull`) | **87/87** | 2/157 (`phiwide`, `phicut`) |
| LL | 161 → 155 | `0.000629773` → `2.76e-7` | `6.41e-7` (`phifull`) | **87/87** | 2/157 (`phiwide`, `phicut`) |

**0** non-finite values across all 157 scenes × 4 ports.

## 3. Unit Tests, Tool Checks, and Binary SHA-256

- `v4o`: `ctest -R '^pbrt_unit_test$'` **1/1 passed** (`pbrt_test --list-tests`: 625 cases).
- `cs`: `Pbrt.Cmd` Release (`TieredPGO=false`) 0 warnings / 0 errors; FP32 **605/605 passed**; FP64 **535 passed, 0 failed, 15 skipped**.
- `c`: `make -C c PGO=0 test` **RC=0** (0 failures across full suite, 172 `TEST_RUN` sites).
- `ll`: `lml lint` 75 files 0 errors, `lml test` **182/182 passed**, `make PGO=0` zero-CRT OK (43,742,960 bytes), `python3 tests/check_packages.py` **ALL PASS**.
- `tools/test_parity.py`: **9/9 passed, 0 skipped** (including `test_rgb2spec_opt_res16_parity`).

Non-PGO executable SHA-256 digests used for verification:
- `v4` (`5345b61`): `a80ddcaa586bc1ad82c5af6b94d25919e083c4f986ff45d47384f2336f30badf`
- `v4o`: `fc6c2855cc0f51b48d784d69981ba9a7e1af8d819850e73544ed632a13879abe`
- `cs`: `Pbrt.Cmd` `a1bf1aa88587a146746b6240875758e1cea79f09448d7610b5fe1a08d1b4b04f`, `Pbrt.dll` `8829f2cda3d31eba89fd38e708705aa676b3771f7532c15da049916b87e30a4f`
- `c`: `7fd0e1a0405bbffeebcd3142a93d1b5f463de99ce79e54c3a305cb1ce463639e`
- `ll`: `14fc8264f0cd60dc013f81f640678538b201d28611c3b8d1b9b339bdc9117353`

```sh
# PORT: non-PGO port executable. REF: unmodified CPU v4 executable.
# SCENES: path to a local pbrt-v4-scenes checkout.
python3 tools/check_path_parity.py --threads 6 "$PORT" "$REF"
python3 tools/check_path_parity.py --threads 6 --seeds 4 \
    --case cc --case cd --case ccmd --case cdmd \
    --case cc_front --case cc_direct --case cc_flat "$PORT" "$REF"
python3 tools/check_parity_cli.py --reference "$REF" "$PORT"
python3 tools/check_parity_cli.py --reference "$REF" --strict "$PORT"
python3 tools/check_path_parity.py --scenes "$SCENES" --threads 6 \
    --case night_repeat --case nanovdb "$PORT" "$REF"
python3 tools/check_path_parity.py --scenes "$SCENES" --threads 6 --seeds 4 \
    --case night "$PORT" "$REF"
python3 -m unittest discover -s tools -p test_parity.py -v
```
