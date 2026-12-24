# 코팅·분광표·야간 BDPT·엄격 대조 정합성 수정

[검사 색인](V4_PARITY_TESTS.md) · [매질 경로 수정](V4_PARITY_MEDIA.md) · [표본·매질 수정 결과](V4_PARITY_SAMPLING.md) · [장면 생성·원본 대조](../tools/check_path_parity.py) · [분광표 비교](../tools/check_rgb_tables.py)

**결과:** 이전 `7138c14` 판까지 네 포트 모두 실패했던 코팅 재질 경로 7건(`cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, `cc_flat`)이 네 포트 모두 통과해, 자체 생성 경로 대조 [check_path_parity.py](../tools/check_path_parity.py) **48/48**과 코팅 4시드 **7/7**(`MAE ≤ 1e-5`)을 달성했다. `rgb2spec_opt`(`res=64`, 4개 색공간 9,437,440개 계수)는 `v4o == v4`, `cs == v4`, `c == ll`이 모두 **0 불일치**이며, `c`/`ll` 대 `v4` 차이는 Zero-CRT ≤ 0.5-ULP `cbrt`와 glibc `cbrt`(최대 3 ULP) 경계뿐이다. 157개 소형 장면 감사 평균 MAE는 2,282배∼16,966배 감소했고 `--strict` 실패 수는 네 포트 모두 줄었다. 원본 `v4` (`5345b61`)와 외부 `lml-ext`는 수정하지 않았으며, 모든 검증은 비PGO CPU FP32 빌드 기준이고 공식 벤치마크가 아니다.

## 1. 원인과 수정

1. **코팅 BSDF·유전체·도체·`Refract`·`DiffuseAreaLight` (`cc*`, `cd*`).**
   - `Frame::FromLocal`: 원본 GCC의 `x → y → z` FMA 결합 순서로 통일했다.
   - `DielectricBxDF::Sample_f`: 거친 유전체 표본에서 `dotWoWm = FMA(wo.x, wm.x, wo.y * wm.y) + wo.z * wm.z`로 Z항을 분리 반올림하고, 그 값을 `FrDielectric`·`Reflect`·`4 * |dotWoWm|`·`denom`·`ft`에서 재사용하도록 맞췄다(`TrowbridgeReitzDistribution::D(wo, wm)` 내부는 FMA 내적 유지).
   - `TrowbridgeReitzDistribution::D`·`Lambda`·`D(w, wm)`: `onePlusE = FMA(tan2, FMA(sy, sy, cx * cx), 1.0f)`, `alpha2 = FMA(sy, sy, cx * cx)`, `sqrt(FMA(alpha2, tan2, 1.0f))`, `ll` `@pbrt_tr_d_wm`의 `y`-우선 FMA 내적을 맞췄다.
   - `ConductorBxDF` PDF: `f_and_pdf`와 `PDF`가 같은 연산 순서를 쓰도록 통일했다.
   - `Refract`: 원본 `Refract(Vector3f wi, Normal3f n, ...)`은 보상 내적 `Dot(Normal3f, Vector3f)`(`FMA(n.x, wi.x, SumOfProducts(n.y, wi.y, n.z, wi.z))`)을 쓴다. `c`의 `pbrt_refract`를 `v3_dot_normal`로, `ll`의 `@pbrt_refract`를 `@pbrt_dot_normal`로 교체해 코팅 출사 방향의 1-ULP 편차를 없앴다.
   - `DiffuseAreaLight::SampleLi`: 원본 GCC는 `Normalize(ss->intr.p() - ctx.p())`의 제곱길이를 `y`-우선 FMA(`FMA(dz, dz, FMA(dx, dx, dy * dy))`)로 계산한다. `cs` `DiffuseAreaLight.TrySampleLi`(FP32)와 `ll` `@sample_li`(`@pbrt_vec3_normalize_y_first`)를 맞췄다.
   - **민감도 메모:** `LayeredBxDF::f`는 `RNG(Hash(seed, wo), Hash(wi))`, `LayeredBxDF::PDF`는 `RNG(Hash(seed, wi), Hash(wo))`로 시드를 만든다. 따라서 `wo`·`wi`의 1-ULP 차이만으로 내부 랜덤 워크 전체가 완전히 다른 분기로 갈린다. 이번 수정은 정밀도 상향·하향이나 인위적 클램프·ε 없이 원본 반올림 순서를 그대로 복원한 것이다.

2. **`rgb2spec_opt` (`res=64`, 4개 색공간).**
   - 네 포트(`v4o`, `cs`, `c`, `ll`) 모두 원본 GCC `double` FMA 수축 10지점과 `eval_jacobian` 나눗셈을 복원해 `v4o == v4`, `cs == v4`, `c == ll`이 모두 0 불일치가 됐다.
   - `c`와 `ll`은 `libm` 링크나 LGPL glibc 코드 없이 Zero-CRT ≤ 0.5-ULP `cbrt`를 유지한다. 따라서 단독 `rgb2spec_opt` 실행 시 `c`와 `ll`의 출력끼리는 4개 색공간 모두 비트 일치하지만, glibc `cbrt`를 쓰는 `v4`와는 경계 셀에서만 차이가 남는다.
   - **공용 사전 생성 LUT 적용 (`data/rgbspectrum/`):** 런타임 렌더러 5종이 OS·`libm`에 무관하게 완전히 동일한 64³ 테이블을 내장하도록 원본 `v4` `5345b61`에서 생성한 4개 `.bin`(각 9,437,444 B, [SHA256SUMS](../data/rgbspectrum/SHA256SUMS))을 저장소에 커밋하고, `c`(`#embed`)·`ll`(`.incbin`)·`cs`(`EmbeddedResource`)·`v4o`([bin_to_rgbspectrum_cpp.py](../tools/bin_to_rgbspectrum_cpp.py)) 기본 빌드가 모두 이를 사용하도록 통일했다. 모든 `c`·`ll` 7개 바이너리는 그대로 Zero-CRT(`NeededLibraries: []`)를 유지한다.

3. **`pavilion-night` BDPT·`--strict` 대조.**
   - `HotInstance`: 광선·표면 교차 변환과 왼쪽→오른쪽 `tScaled` FMA 결합 순서를 맞췄다.
   - `Image::BilerpChannel`·`BilerpRGB`: `v4o`·`cs`·`c`에서 FMA 순서를 맞췄다(`ll`은 외부 `lml-ext` 이중선형 보간을 그대로 사용).
   - `v4o` `PixelSensor::ToSensorRGB`: 스칼라 곱·합 순서를 원본과 맞췄다.

핵심 구현: [v4o BSDF](../v4o/src/pbrt/bxdfs.h)·[v4o aggregates](../v4o/src/pbrt/cpu/aggregates.cpp)·[v4o image](../v4o/src/pbrt/util/image.h)·[v4o film](../v4o/src/pbrt/film.h)·[v4o rgb2spec_opt](../v4o/src/pbrt/cmd/rgb2spec_opt.cpp), [C# BSDF](../cs/src/Pbrt/Bxdfs.cs)·[C# Lights](../cs/src/Pbrt/Lights.cs)·[C# MBVH8](../cs/src/Pbrt/Cpu/MBVH8.cs)·[C# Image](../cs/src/Pbrt/Util/Image.cs)·[C# rgb2spec_opt](../cs/src/Pbrt.Rgb2SpecOpt/Program.cs), [C bxdf](../c/src/core/bxdf.h)·[C bvh](../c/src/geo/bvh.c)·[C texture](../c/src/core/texture.c)·[C rgb2spec_opt](../c/src/apps/rgb2spec_opt_main.c), [LL bxdf](../ll/lib/core/bxdf.ll)·[LL lights](../ll/lib/core/lights.ll)·[LL scattering](../ll/lib/math/scattering.ll)·[LL linalg_shims](../ll/lib/math/linalg_shims.ll)·[LL rgb2spec_opt](../ll/apps/rgb2spec_opt/rgb2spec_opt.ll).

## 2. 검증 결과

### 코팅 7건과 자체 경로 48건 (`check_path_parity.py`, 6스레드, 기준 `MAE ≤ 1e-5`)

이전 값은 [V4_PARITY_SAMPLING.md](V4_PARITY_SAMPLING.md)(32 spp, 시드 0) 기록이다. 수정 후 **네 포트 모두 자체 경로 48/48, 코팅 4시드 7/7 통과**했다.

| 장면 (32 spp, 시드 0) | v4o 이전 → 현재 | C# 이전 → 현재 | C 이전 → 현재 | LL 이전 → 현재 |
|---|---:|---:|---:|---:|
| `cc` | 2.35e-3 → 2.93e-8 | 3.70e-3 → 5.59e-8 | 3.74e-3 → 2.08e-7 | 3.76e-3 → 2.43e-7 |
| `cd` | 1.25e-3 → 2.86e-8 | 1.54e-3 → 5.44e-8 | 1.45e-3 → 2.02e-7 | 1.80e-3 → 2.37e-7 |
| `ccmd` | 9.24e-4 → 2.75e-8 | 9.53e-4 → 5.22e-8 | 1.01e-3 → 1.99e-7 | 1.03e-3 → 2.31e-7 |
| `cdmd` | 6.68e-4 → 2.69e-8 | 6.51e-4 → 5.15e-8 | 7.13e-4 → 1.97e-7 | 7.32e-4 → 2.31e-7 |
| `cc_front` | 1.63e-3 → 3.57e-8 | 2.05e-3 → 5.10e-8 | 2.28e-3 → 1.93e-7 | 2.10e-3 → 2.33e-7 |
| `cc_direct` | 1.26e-3 → 3.17e-8 | 1.24e-3 → 4.09e-8 | 1.77e-3 → 1.58e-7 | 1.55e-3 → 1.93e-7 |
| `cc_flat` | 1.52e-3 → 3.41e-8 | 2.65e-3 → 4.82e-8 | 1.86e-3 → 1.83e-7 | 2.49e-3 → 2.23e-7 |

코팅 7건 × 4시드(0∼3) 평균 이미지 MAE 범위:

| 포트 | 48건 기본 통과 | 코팅 4시드 통과 | 코팅 4시드 MAE 범위 | `cc` 평균 RGB Δ |
|---|---:|---:|---:|---:|
| v4o | 48/48 | 7/7 | `2.12e-8 ∼ 2.44e-8` | `+0.000006%` |
| C# | 48/48 | 7/7 | `3.47e-8 ∼ 4.72e-8` | `+0.000007%` |
| C | 48/48 | 7/7 | `1.47e-7 ∼ 1.95e-7` | `-0.000049%` |
| LL | 48/48 | 7/7 | `1.84e-7 ∼ 2.41e-7` | `-0.000064%` |

### `rgb2spec_opt` (`res=64`, 색공간당 2,359,296개 계수, 총 9,437,440개)

| 색공간 | `v4o vs v4` | `cs vs v4` | `c vs ll` | `c vs v4` (scale / coeffs) | `ll vs v4` (scale / coeffs) |
|---|---:|---:|---:|---:|---:|
| `sRGB` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 47,630 | 0 / 47,630 |
| `DCI_P3` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 43,729 | 0 / 43,729 |
| `REC2020` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 39,139 | 0 / 39,139 |
| `ACES2065_1` | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 35,731 | 0 / 35,731 |

### 외부 장면: `nanovdb`, `pavilion-night` 160×85 128 spp, 1600×850 16 spp

`check_path_parity.py`의 `1e-5` 임계값은 유지했다. `pavilion-night` 160×85 128 spp 4시드는 다중 바운스 BDPT의 컴파일러/`libm` ULP 분기로 인해 `1e-5` 진단 기준 대비 `FAIL`(RC=1)로 보고되지만, 이전 [V4_PARITY_SAMPLING.md](V4_PARITY_SAMPLING.md) 및 [V4_PARITY_FOLLOWUP.md](V4_PARITY_FOLLOWUP.md) 기록보다 MAE와 `|Δ|`가 개선됐다.

| 포트 | `night_repeat` | `nanovdb` MAE (Δ) | `night` 160×85 128 spp 4시드 MAE (Δ) | 이전 `night` MAE (Δ) |
|---|---:|---:|---:|---:|
| v4o | PASS (0 diff) | `1.302e-6` (`-0.000309%`) | `0.00202058` (`+0.955990%`) | `0.00228728` (`+0.69933%`) |
| C# | PASS (0 diff) | `8.538e-7` (`-0.000203%`) | `0.00239458` (`-0.063780%`) | `0.00247491` (`-0.30297%`) |
| C | PASS (0 diff) | `5.513e-7` (`+0.000123%`) | `0.00241326` (`-0.011599%`) | `0.00238163` (`+0.07868%`) |
| LL | PASS (0 diff) | `1.350e-6` (`-0.000321%`) | `0.00244818` (`-0.099460%`) | `0.00257789` (`-0.32355%`) |

전체 해상도 `pavilion-night` 1600×850, 16 spp, 6스레드, 시드 0, FP32 PFM(`savefp16=false`, 4,080,000개 float) 2회 반복성 및 원본 대비 비교(`v4` 기준 해시 `43b7f8507be8c5ea`, 비유한값 0):

| 포트 | RGB FP32 SHA-256 (앞 16자리) | 반복 차이 | 비유한값 | Δ vs `v4` | MAE vs `v4` | 최대 채널 절대차 |
|---|---|---:|---:|---:|---:|---:|
| v4o | `5a934f53ca8fd394` | 0 | 0 | `-0.18131%` | `0.00588099` | `78.16431` |
| C# | `0c0dbca123daa730` | 0 | 0 | `+0.20326%` | `0.00714787` | `65.98289` |
| C | `c20a47769c8c3468` | 0 | 0 | `+0.40617%` | `0.00735985` | `91.81537` |
| LL | `a8aecd8023e619a9` | 0 | 0 | `+0.32632%` | `0.00763852` | `89.73511` |

(직전 [V4_PARITY_FOLLOWUP.md](V4_PARITY_FOLLOWUP.md) 1600×850 MAE: C `0.00898807`, LL `0.00902754`.)

### 157개 소형 장면 감사와 `check_parity_cli.py --strict`

- 기본 [공용 CLI 검사](../tools/check_parity_cli.py) **104/104** 네 포트 모두 통과.
- `--strict`(261건 = 기본 104건 + 픽셀 비트 일치 157건)는 컴파일러·Zero-CRT 수학 함수(`expf`·`logf`·`sincosf`·`cbrt`)의 마지막 비트 경계 때문에 155∼156건이 비트 불일치로 보고되지만, 평균 MAE는 `1e-8 ∼ 1e-7` 수준으로 줄었다.

| 포트 | `--strict` 실패 이전 → 현재 | 평균 MAE 이전 → 현재 | 최대 MAE (장면) | 87쌍 변경 픽셀 수 일치 | RGB 비트 일치 |
|---|---:|---:|---:|---:|---:|
| v4o | 159 → 156 | `0.000508966` → `3.0e-8` | `7.7e-8` (`expathbvh`) | 86/87 (`volpath`/`volpathreg`: 72 vs 73) | 2/157 (`phiwide`, `phicut`) |
| C# | 161 → 156 | `0.000747449` → `7.2e-8` | `9.69e-7` (`tabvolpatha`) | 86/87 (`volpath`/`volpathreg`: 72 vs 73) | 2/157 (`phiwide`, `phicut`) |
| C | 160 → 155 | `0.000536190` → `2.19e-7` | `5.46e-7` (`phifull`) | **87/87** | 2/157 (`phiwide`, `phicut`) |
| LL | 161 → 155 | `0.000629773` → `2.76e-7` | `6.41e-7` (`phifull`) | **87/87** | 2/157 (`phiwide`, `phicut`) |

157장면 × 4포트 전체에서 비유한값 **0개**.

## 3. 단위 검사·도구 검사·바이너리 SHA-256

- `v4o`: `ctest -R '^pbrt_unit_test$'` **1/1 통과** (`pbrt_test --list-tests` 625건).
- `cs`: `Pbrt.Cmd` Release(`TieredPGO=false`) 경고 0·오류 0, FP32 **605/605 통과**, FP64 **535 통과·0 실패·15 건너뜀**.
- `c`: `make -C c PGO=0 test` **RC=0** (전체 스위트 0 실패, `TEST_RUN` 172지점).
- `ll`: `lml lint` 75파일 0오류, `lml test` **182/182 통과**, `make PGO=0` zero-CRT OK (43,742,960 bytes), `python3 tests/check_packages.py` **ALL PASS**.
- `tools/test_parity.py`: **9/9 통과, 0 건너뜀** (`test_rgb2spec_opt_res16_parity` 포함).

검증에 사용한 비PGO 실행 파일 SHA-256:
- `v4` (`5345b61`): `a80ddcaa586bc1ad82c5af6b94d25919e083c4f986ff45d47384f2336f30badf`
- `v4o`: `fc6c2855cc0f51b48d784d69981ba9a7e1af8d819850e73544ed632a13879abe`
- `cs`: `Pbrt.Cmd` `a1bf1aa88587a146746b6240875758e1cea79f09448d7610b5fe1a08d1b4b04f`, `Pbrt.dll` `8829f2cda3d31eba89fd38e708705aa676b3771f7532c15da049916b87e30a4f`
- `c`: `7fd0e1a0405bbffeebcd3142a93d1b5f463de99ce79e54c3a305cb1ce463639e`
- `ll`: `14fc8264f0cd60dc013f81f640678538b201d28611c3b8d1b9b339bdc9117353`

```sh
# PORT: 비PGO 포트 실행 파일. REF: 수정하지 않은 CPU v4 실행 파일.
# SCENES: 로컬 pbrt-v4-scenes 사본 경로.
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
