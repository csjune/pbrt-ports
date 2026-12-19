# 렌더러 수치 정밀도 조사 — v4, v4o, C#, C, LL

**수치 변경 기준:** C `fe4d116` · LL `69eee76` · **현재 외부 의존성:** `lml-std` `161d0c1`, `lml-ext` `375cdd3` · **원본:** [v4 `5345b61`][ref] · 기본 CPU 수치 설정(`Float = FP32`).

[수정 결과](#current)와 [검증 범위](#validation)를 먼저 읽는다. **1–11절의 표는 수정 전 `bf494f5`의 소스 감사 기록**이다. 그 표의 `기준→변경안`은 감사 당시의 중간 패치를 구별하는 표기이며, 아래에 정리한 최종 구현과 다르다. 과거 코드 링크는 당시 리비전에 고정했다.

<a id="current"></a>
## 수정 결과

### v4 기본 CPU 연산과 맞춘 부분

기준은 **원본의 연산 순서와 반올림 위치**다. 모든 중간값을 FP32로 바꾸지 않는다. 변경 전 비교판은 `b01c595`이고, v4·v4o·C# 소스는 수정하지 않았다. 아래는 조사한 경로의 변경 내역이지 두 렌더러 전체의 비트 동등성 보장이 아니다.

| 경로 | C·LL의 현재 동작 | 근거·회귀 |
|---|---|---|
| 흑체·빔 확산 | Planck 식, `Pow<5>`, 빔 확산 표와 100회 산란합을 FP32로 계산한다. 일반 `exp` 대신 v4 `FastExp`를 사용한다. `FresnelMoment1`의 `eta < 1` 분기에서 `3.904945`가 부분합을 승격하는 예외도 유지한다. | [C 흑체](c/src/core/spectrum.c) · [C 확산](c/src/core/bssrdf.c) · [LL 흑체](ll/lib/math/spectrum.ll) · [LL 확산](ll/lib/core/bssrdf.ll) |
| 변환·센서 | 3×3·4×4 곱과 역행렬은 FP32 보상 내적·곱차, 센서 투영·최소제곱은 FP32다. 큰 항이 상쇄되는 `2⁶⁰ + 1 − 2⁶⁰` 내적에서 1을 복원한다. | [C](c/src/core/vecmath.h) · [LL](ll/lib/math/linalg_shims.ll) · [센서](ll/lib/core/film_camera.ll) |
| 교차 | C는 일반·알파·매질 경계 구에 같은 FP32 구간 판별식을 적용한다. LL 쌍선형 패치는 FP32 보상 행렬식과 이차식을 사용하고, 알파 검사용 두 번째 근을 남긴다. | [C 구 경계](c/tests/test_geo_bvh.c) · [LL 두 근](ll/tests/test_parity_fixes.ll) |
| 텍스처 | 128개 원본 가중치, FP32 밉 축소·EWA 가중합·가중치 합·직접 나눗셈을 사용한다. LL은 정규화된 UV와 미분을 새 필터에 전달한다. | [C](c/src/core/texture.c) · [C 회귀](c/tests/test_tex_film.c) · [LL](ll/lib/io/image.ll) |
| 수열·분포 | LL 일반·Owen 역근수는 정수 자릿수와 FP32 스케일을 쓴다. 두 포트의 구간 상수 1D 적분은 `(abs(f) × 폭) / n` 순서다. LL 환경광은 소형 맵도 FP32 조건부·주변 CDF를 사용한다. C Alias는 FP64 합을 FP32로 반올림한 뒤 나눈다. | [C](c/src/core/sampling.c) · [C 회귀](c/tests/test_core_optics.c) · [LL 수열](ll/lib/math/sampling.ll) · [LL 환경광](ll/lib/core/lights.ll) |
| 적분기 | MLT는 FP32 비율을 FP64 부트스트랩 합에 곱하고 FP32로 줄인다. SPPM은 정수 광자 수와 FP32 재구성을 사용한다. 필름 RGB·가중치·splat과 포털 누적 면적표는 FP64를 유지한다. | [C MLT](c/src/integrators/bdpt.c) · [LL MLT](ll/lib/integrators/mlt.ll) · [C SPPM](c/src/integrators/sppm.c) · [LL SPPM](ll/lib/integrators/sppm.ll) |

**외부 패키지:** LL 본체와 도구 6개가 [lml-std `161d0c1`](https://github.com/lml-pkg/lml-std/tree/161d0c127812f96ffb9562e4bc364aaf1644796b)를, 본체와 도구 4개가 [lml-ext `375cdd3`](https://github.com/lml-pkg/lml-ext/blob/375cdd3cdfa3f9f4be34e9252774ba32146e40ee/docs/ABI.md#opt-in-fp32-arithmetic)를 고정한다. `imgproc`의 `_f32`, `linalg`의 `_compensated`·`_f32`, `sampling`의 `_f32_sequential`·`_f32`는 별도 함수다. 표준 6개·확장 8개 함수는 새 이름으로만 제공하며, 앞서 남겨 둔 FP32 호환 별칭 7개도 제거했다. 이전 버전에서 옮길 때는 선언과 호출을 갱신하고 다시 링크해야 한다. 매개변수·반환형·공유 구조체·HDR 누적 방식은 그대로다. 이식 가능한 FP32 FMA 구현은 단일 반올림을 재현하기 위해 내부에서 더 넓은 임시값을 쓴다. 이는 여러 항을 FP64로 누적하는 것과 다르다.

**한계:** C Alias는 유한한 가중치의 합만 FP32 범위를 넘으면 FP64 정규화로 복구한다. FP32 CDF는 인접 항이 같은 값으로 반올림될 수 있다. 채널 반올림, 로그 구현, FMA 사용 여부와 표본 순서까지 모든 플랫폼·장면에서 비트 일치한다는 의미는 아니다.

### 원본 함수와 직접 비교

- C·LL에서 `FastExp(1)` 및 550 nm 흑체(2700·6500 K)의 v4 반환 비트를 검사한다. LL 별도 대조에서 프레넬 모멘트 8개, 다중 산란 4개가 일치했고 단일 산란 4개의 최대 차이는 2 ULP였다. 산란 입력은 `σs=0.75, σa=0.25, g=0, η=1.5`, 반경 `1/32, 1/4, 1/2, 1`이다.
- 2×2 FP32 RGB, 중심 UV, 축별 미분 `d`로 v4 `MIPMap::Filter<RGB>`와 외부 EWA를 호출했다. 외부 조회에는 원본 순서로 축소한 1×1 레벨을 전달했다. 네이티브 FMA 빌드에서 6개 입력 × 미분 2종의 **유한한 값과 비유한 분류**가 일치했다.

| 텍셀 4개 | 기존 외부 EWA | v4와 새 외부 EWA, `d=0.25` | v4와 새 외부 EWA, `d=0.5` |
|---|---:|---:|---:|
| `[1, 2, 3, 4]` | 2.5 | 2.5 | 2.5 |
| `[2²⁶, 1, −2²⁶, 0]` | 0.25 | 0 | 0 |
| 모두 65504 | 65504 | 65504.00390625 | 65504 |
| 모두 `1×10³⁸`, `2×10³⁸` 또는 `3×10³⁸` | 각각 원래 유한값 | NaN | +Inf |

마지막 행은 **의도적인 범위 초과 시험**이다. 1×1 밉 생성에서 합이 이미 Inf가 되며 가중합과 레벨 보간도 영향을 받는다. v4 호환 API가 극단적 HDR에 더 안전한 것은 아니다. 아래의 정상 장면 검증에는 이 입력을 포함하지 않았다.

### 동일 조건 이미지 비교

- **일반 장면 296장:** 16가지 입력을 8 spp·시드 0으로 v4·C#·변경 전후 C·LL에서 렌더했다. 그중 아래 5개는 C#을 제외하고 8·64·256 spp, 시드 0–2로 확장했다. 중복을 뺀 296장 모두 EXR 헤더의 R·G·B가 FLOAT였고 디코딩한 모든 RGB가 유한했다. 일반 장면에는 표면·볼륨·Lanczos·Rec.2020·흑체·센서·EWA·쌍선형 패치·BSSRDF·SPPM·MLT가 포함된다.
- 아래는 48×40 영상이다. MAE는 같은 시드 v4 대비 RGB 성분 절대차의 평균이다. 밝기 차이는 `100 × (포트 평균 RGB / v4 평균 RGB − 1)`이다. 두 지표 모두 각 시드에서 구한 다음 세 결과를 평균했다. 표본 순서가 달라질 수 있어 이미지 일치율이나 단일 저표본 평균으로 수렴을 판정하지 않는다.

| 장면 | C MAE: 8 → 64 → 256 spp | LL MAE: 8 → 64 → 256 spp | 256 spp 평균 밝기 차이 C / LL |
|---|---:|---:|---:|
| 32² 환경맵 | 0.056991 → 0.020165 → 0.010182 | 0.056104 → 0.019839 → 0.010138 | +0.0295% / −0.0093% |
| 128² 환경맵 | 0.056916 → 0.020137 → 0.010183 | 0.055990 → 0.019804 → 0.010106 | +0.0319% / −0.0078% |
| Halton | 0.000226 → 0.000082 → 0.000040 | 0.054354 → 0.009842 → 0.003032 | −0.0003% / +0.0007% |
| 포털 Path | 0.011815 → 0.004254 → 0.002142 | 0.011725 → 0.004368 → 0.002202 | +0.0035% / +0.0123% |
| 포털 BDPT | 0.025844 → 0.009933 → 0.005720 | 0.025503 → 0.009972 → 0.005958 | −2.7824% / −3.0133% |

**잔여 차이:** 포털 BDPT의 변경 전 256 spp 평균 밝기 차이도 C −2.7824%, LL −3.0132%였다. 정밀도 변경으로 해결되지 않았다. 표본 순서와 BDPT 전략·PDF는 별도 검증 대상이다. 밝기 차이와 픽셀 차이는 구분해야 한다. 예를 들어 Halton은 평균 밝기가 가까워도 LL의 픽셀 MAE가 C보다 크다. 저표본 Lanczos·Rec.2020·SPPM·MLT에도 차이가 남아 있다.

**매질·유리:** [C 회귀](c/tests/test_bdpt.c)에서 구의 경계 판정 변경 후 시드 0 하나로 비교한 BDPT와 MLT의 평균 차이가 6.73%였다. 같은 장면·예산(16 spp, 32 mutations/pixel)을 각 시드에 유지하고, 시드 0–7의 필름마다 유한성과 최소 밝기를 검사한 뒤 전체 평균에 기존 4% 조건을 적용했다. 시험 자체의 상대차는 0.47%였다. 별도 256 spp·512 mutations/pixel, 16시드에서 `100 × (MLT 평균 / BDPT 평균 − 1)`은 v4 +0.68%, C +2.37%(구간 판정 통일 전 +2.75%), LL −1.52%였다. 이는 동일 구현 안의 두 추정기 비교이며 위 표의 v4 대비 차이가 아니다.

### 필름·파일 및 기존 수정 사항

| 항목 | C | LL | 확인 방법 |
|---|---|---|---|
| 일반 필름 | [표본](c/src/core/film_camera.c)과 [타일](c/src/integrators/path.c)에서 FP32 가중 곱 → FP64 RGBW 합 | [공통 누적기](ll/lib/core/film_camera.ll)와 타일을 FP64로 변경 | 큰 수에 작은 항을 더하고 상쇄한 뒤 잔차 확인 |
| 광원 기여분 | RGB·GBuffer·분광 버킷을 원자적 FP64로 합산 | [BDPT](ll/lib/integrators/bdpt.ll)·MLT의 RGB 및 [분광](ll/lib/core/film_aux.ll) splat을 원자적 FP64로 합산 | 필터 적분값으로 나누기 전에 합산. FP32 EXR로 반복 비교 |
| 센서·색공간 | [파장 선택](c/src/core/spectrum.h)은 `500.5 nm → 501`. EXR에 필름의 실제 백색점 사용 | [필름 옵션](ll/lib/scene/parser.ll)에 FP32 색온도와 출력 색공간 보존. RGB EXR에도 색도·크롭·표본 수 전달 | Rec.2020 기본색·백색점, 절대 창 좌표, 렌더 시간 및 픽셀 확인 |
| Lanczos | [64×64 층화 적분](c/src/core/film_camera.c) | [필터 식·반경·64×64 층화 적분](ll/lib/core/film_camera.ll) | 고정 PCG 수열의 참조 적분값. C++ 인자 평가 순서가 달라질 수 있어 기준 GCC 빌드의 축 순서를 사용 |
| MIS | 기존 오버플로 처리 유지 | [공통 PowerHeuristic](ll/lib/math/sampling.ll)을 Path·SPPM·재질에서 사용 | 큰 유한 PDF의 제곱이 Inf이면 분자 우선 규칙 적용. 두 항이 0이면 0 |
| 기하 | 일반·알파·매질 구간 판정 통일 | [구·원통](ll/lib/core/shapes.ll)의 변환 오차·구간 판별식·근 경계 처리, [변위 메시](ll/lib/core/shapes_ext.ll)의 면 순서 합산 | 접선·절단된 첫 근·비균일 변환·큰 좌표·`tMax`, 직렬/병렬 법선 비트 비교 |
| 포털 | 기존 창 조건부 표본화 유지 | [사영 영상과 FP64 누적 면적표](ll/lib/core/portal.ll), 가시 창의 입사 분포와 전체 창의 방출 분포를 구분. BDPT의 무한광 MIS는 카메라 위치에서 입사 PDF 사용 | 비중심 표본과 별도 PDF 평가, 뒷면·창 밖, 비균일 환경맵 수렴 |
| GBuffer | FP32 Welford 상태와 `Variance / Mean`, 원본의 정규화 순서 적용 | [가시 표면](ll/lib/core/gbuffer.ll)에서 위치·법선·UV·깊이 미분·알베도·분산 등 RGB 포함 25채널. Path·VolPath·Wavefront에서 첫 유효 표면 수집 | 64비트 표본 수, 평균이 0이면 상대 분산 0. 카메라·월드 좌표, 텍스처 없는 곡면 미분 |
| 분광 | 버킷 경계에서 나누기 전에 버킷 수를 곱함. 단위 메타데이터 추가 | [균일 파장·버킷 합](ll/lib/core/film_aux.ll)과 [다중 채널 EXR](ll/lib/io/film_exr.ll) 구현 | `3 + nbuckets` 채널. 6·11버킷, 사용자 파장 범위, HALF·FLOAT, 크롭, 유한값 확인 |
| 파일 형식 | [C 저장기](c/src/core/film_camera.c) | [LL 저장기](ll/lib/scene/scene.ll) | 일반 필름은 기본 HALF, `savefp16=false`이면 FLOAT. 원본처럼 양의 초과값을 65504로 제한. SPPM은 직접 재구성한 FLOAT RGB를 기록하고 분광 필름은 렌더 전 거부 |

<a id="validation"></a>
### 검증 범위

- **비PGO 회귀:** C 144/144(기존 검증, C 코드 변경 없음), LL 131/131, LL imgtool 8/8. LL 도구 6개를 모두 다시 빌드했다. [공통 CLI 시험](tools/check_film_cli.py)과 [LL 채널 시험](ll/tests/check_film.py)도 통과했다. SPPM과 분광 필름의 조합은 지원 대상이 아니다.
- **외부 라이브러리:** `lml-std` 69/69 및 네트워크·수학 등 추가 회귀 18/18, `lml-ext` 96/96(정적 83개, 동적 13개). LLVM IR 87개 검증과 대상별 교차 컴파일 598건 통과. Linux x86-64에서는 정적·동적 실행을 모두 검사했다. Linux ARM64는 정적 링크까지, Windows·macOS는 교차 컴파일까지만 검사했다.
- **공개 API 전수 검토 반영:** [표준판](https://github.com/lml-pkg/lml-std/blob/161d0c127812f96ffb9562e4bc364aaf1644796b/docs/API.md) 49개와 [확장판](https://github.com/lml-pkg/lml-ext/blob/375cdd3cdfa3f9f4be34e9252774ba32146e40ee/docs/API.md) 62개를 개명하고, 중복된 4레인 로그 래퍼는 `lml_log4f`로 통합했다. 별칭은 없다. 5개 타깃의 오브젝트 158개에서 지원 대상별 공개 심볼과 옛 심볼 제거를 확인했다. [LML 컴파일러](https://github.com/lml-pkg/lml/commit/2217337d2f502cc3083d5fed075ebf7171aa5766)는 기본 및 O2 회귀 각각 55/55를 통과했다.
- **이름 변경 전후:** `ee55878` 대비 비PGO LL 실행 파일과 같은 설정의 56장(186,312픽셀) 디코딩 RGB가 각각 바이트 단위로 일치했다. NaN·Inf는 없었고 기존 v4 56장·C# 16장 대비 오차도 변하지 않았다. 포트 간 이미지가 서로 같다는 뜻은 아니다.
- **직전 API 이름 변경(`ee55878`):** Linux·Windows의 x86-64와 ARM64, macOS ARM64 오브젝트에서 새 공개 심볼 14개가 모두 정의되고 옛 이름 14개와 호환 별칭 7개가 사라졌음을 확인했다. `18cd04f` 대비 비PGO LL 실행 파일은 32바이트 커졌지만, 위와 같은 56장(186,312픽셀)의 디코딩 RGB는 모두 비트 일치했고 NaN·Inf는 없었다.
- **필름 누적 변경 당시의 반복성:** `pavilion-night` **320×170 축소판**을 BDPT, `savefp16=false`, 16 spp, 시드 0, 물리 P코어 6개·스레드 6개, Vertex Drop 활성 상태로 포트별 세 번 실행했다. C와 LL 각각 세 쌍 모두 디코딩 RGB의 비트 차이 0픽셀, 최대 절대차 0이었다. 서로 다른 포트 사이의 일치가 아니며, 전체 해상도·모든 장면의 결정성을 보장하지 않는다. FP64 원자 덧셈도 합산 순서를 고정하지 않는다.
- **이전 필름 변경 검증(`cdb2635`):** [표면 장면](tools/pgo/surface.pbrt)의 적분기를 `bdpt`로 바꾼 192×128 반복과 축소 야간 반복이 일치했다. 별도 11개 입력에서 v4·C#·C·LL의 EXR 채널 집합·형식·픽셀 수가 일치했고 NaN·Inf가 없었다. LL GBuffer·분광 HALF와 독립적으로 반올림한 FP32, 크롭과 원영상의 동일 좌표도 일치했다.
- **성능 측정과 분리:** PGO 재학습이나 공식 벤치마크 재개 없이 정확도만 검증했다. 반복 검사 중 외부 CPU 활동이 관측된 실행도 픽셀만 비교했다. 위 결과에서 성능 변화는 추론하지 않는다.

```sh
# LLVM 23 및 자료 테이블이 준비된 상태. PGO 학습은 실행하지 않는다.
make -C c PGO=0 build/pbrt test
(cd ll && lml lint && lml test && make PGO=0)
(cd ll/apps/imgtool && lml lint && lml test)
python3 tools/check_film_cli.py c/build/pbrt ll/build/pbrt
python3 ll/tests/check_film.py ll/build/pbrt
```

---

## 수정 전 조사 기록 (`bf494f5`)

> **먼저 볼 차이:** 원본은 경로 계산 전체를 FP64로 수행하지 않는다. 센서에 들어오는 네 파장의 값과 가중 곱은 FP32, 픽셀의 RGB·가중치·광원 기여분은 FP64, 출력 변환은 다시 FP32다. 기본 EXR은 이와 별도로 FP16이다. 포트의 합산 폭만 맞춰도 **곱셈 시점, 정규화, 반올림, 표본 분포**가 다르면 같은 이미지가 보장되지 않는다.

- [우선 확인할 항목](#priorities) · [범위와 빌드](#scope) · [필름과 출력](#film) · [센서·스펙트럼](#sensor)
- [기하·카메라](#geometry) · [표본·광원·MIS](#sampling) · [적분기·재질·볼륨](#transport) · [텍스처·입출력](#io)
- [병렬 재현성과 수치 예](#examples) · [검증 순서](#checks) · [소스 조사 범위](#inventory)

<a id="priorities"></a>
## 1. 감사 당시 우선 확인할 항목

| 우선 | 위치 | 확인한 사실 | 먼저 구별하거나 검증할 것 |
|---|---|---|---|
| 1 | [LL Path][llpath] `power_heuristic` | 큰 유한 PDF를 FP32로 제곱하면 `Inf/Inf`가 가능하다. 원본의 분자 제곱 `IsInf` 분기가 없다. | `f=2^64, g=1` 등 경계 입력. **실제 장면에서 발생했다는 뜻은 아니다.** |
| 1 | [C 센서][cspec] `pbrt_pixel_sensor_to_sensor_rgb` | 원본 `lround`와 `c_rintf`의 정확히 0.5인 경우가 다르다. | `500.5 nm`가 원본 501, C는 기본 최근접 짝수 모드에서 500. 인접 LUT 항목의 선택 문제다. |
| 1 | [C 필름][cfilm] / [LL 필름][llfilm] | 기준 커밋은 광원 누적이 두 판 모두 FP32다. LL 일반 RGBW도 FP32다. 별도 FP64 변경안을 아래에 구분했다. | **변경안의 이미지·성능·결정성 검증은 미완료.** 원자적 FP64도 합산 순서를 고정하지 않는다. |
| 1 | [LL 필름 파서][llparse] → `pbrt_film_to_image` | `gbuffer` / `spectral` 종류를 인식하지만 공통 저장 경로는 RGB 3채널을 만든다. 출력 행렬도 sRGB를 참조한다. | 부가 채널의 누락과 색공간 차이는 반올림으로 설명할 수 없다. EXR 채널 목록과 비-sRGB 장면부터 확인. |
| 2 | [LL 포털 조명][lllights] | 원본의 창 영역 조건부 분포 대신 포털 면을 직접 표본화한다. | 숫자 폭보다는 **표본 분포 변경**이다. `SampleLi`와 `PDF_Li`의 일치·지지집합·수렴 확인이 먼저다. |
| 2 | [C 카메라 합산][cpath], [LL 필터][llfilm] | C는 곱하기 전에 승격한다. Lanczos 적분 방법은 C와 LL 모두 원본과 다르다. | 정밀도와 적분법의 영향을 별도로 비교. 필터나 광원 PDF를 일괄 FP64화하지 않는다. |
| 2 | [LL 구·원통][llshape] | FP32로 물체 공간에 옮긴 뒤 FP64로 근을 푼다. 원본의 구간 산술과는 다르다. | 접선·큰 좌표·비균일 변환·`tMax` 경계에서 hit/miss와 근 선택 비교. |
| 3 | [LL 색온도][llfilm] / [C HALF][cfilm] | LL은 0.1 K 단위로 저장한다. C는 HALF 변환 전 음수 쪽도 제한한다. | 원본과 다른 입력·출력 경계다. 일반 장면의 영향 크기는 미측정. |

우선순위는 **다음에 검증할 순서**다. 차이가 모두 결함이라는 판정도, 기존 장면 오차의 원인이라는 판정도 아니다.

<a id="scope"></a>
## 2. 읽는 법과 빌드 조건

`16/32/64`는 IEEE 754 이진 부동소수점의 비트 수다. `A32`·`A64`는 각각 FP32·FP64 원자 누적, `32×4`는 FP32 네 개, `32→64`는 FP32로 계산한 **결과**를 넓힌다는 뜻이다. `U8`은 부호 없는 8비트 정수, `—`는 해당 공통 경로에 대응 자료가 없다는 뜻이다. 숫자는 연산의 폭이며 오차의 크기나 정확도 순위가 아니다.

- 표의 C·LL 기본값은 `bf494f5`다. **기준→변경안**은 이 커밋과 조사 시점에 별도로 보존된 **미커밋 필름 변경안**을 뜻한다. 최종 수정 내역은 [수정 결과](#current)와 구별해 읽는다. `LL`의 공통 누적기 이름 등 변경안 전용 기호는 기준 커밋에는 없다.
- 비교 대상은 CPU 경로 및 CPU Wavefront다. GPU 셰이더, 드라이버, 시스템 수학 라이브러리의 내부 구현, JIT·링커가 만든 최종 명령어는 비교 대상이 아니다. 형식이 같아도 명령어와 마지막 비트가 같다는 뜻은 아니다.
- `FP16/32/64`의 유효 비트 수는 각각 11/24/53이다. `1` 바로 위 간격은 각각 `2⁻¹⁰`, `2⁻²³`, `2⁻⁵²`다. 이미 FP32에서 잃은 유효 비트는 결과를 FP64로 저장해도 복구되지 않는다.

| 구현 | 기본 자료형과 선택지 | 연산 순서에 영향을 주는 설정·표현 |
|---|---|---|
| [v4][vbuild] | [`Float`][vtype]는 `float`. `PBRT_FLOAT_AS_DOUBLE=ON`은 선택 사항 | Clang ≥14에서 `-ffp-contract=off`. 명시적 `FMA`, 보상 내적, 구간 연산은 별개다. |
| [v4o][obuild] | 같은 별칭과 옵션 | 자동/생성/사용 PGO에서 `PBRT_CONSERVATIVE_FP`를 켠다. Clang ≥14의 보수 모드 및 LTO Release에서는 암묵적 축약을 끈다. **매크로로 선택되는 알고리즘까지 같다는 의미는 아니다.** |
| [C#][sbuild] | `Float = System.Single`. `PbrtFloatAsDouble=true`면 `System.Double` | 기본 스펙트럼은 `Vector128<float>`. `Vector256<double>`가 보여도 `#if PBRT_FLOAT_AS_DOUBLE` 내부인지 확인해야 한다. [명시적 SIMD FMA][sspec]의 경로도 있다. |
| [C][cbuild] | [`f32`, `f64`][ctypes] 및 명시적 벡터 형식. 전역 `Float` 전환과 다르다. | `-fno-math-errno`, `-fno-trapping-math`를 일괄 `-ffast-math`로 해석하면 안 된다. C++ 기준과 같은 전역 `-ffp-contract=off`는 명시하지 않는다. |
| [LL][llabi] | LLVM `float`, `double`, `half` 및 `<4 x float>` 등을 연산별로 지정 | `contract`는 축약 허용, `nsz`는 0의 부호 무시 허용이다. `llvm.fma`와 축약 선택이 가능한 `llvm.fmuladd`는 다르다. `float 0x…`의 16자리 표기는 FP64 연산의 증거가 아니다. |

<a id="film"></a>
## 3. 필름: 표본 → 누적 → 정규화 → 파일

### 3.1 픽셀의 실제 저장 형식

| 단계 | v4 | v4o | C# | C 기준→변경안 | LL 기준→변경안 |
|---|---|---|---|---|---|
| 센서 RGB, 필터 가중치 입력 | 32 | 32 | 32 | 32 | 32 |
| 일반 RGB의 `weight × rgb` **곱 자체** | 32 | 32 | 32 | **64** | 32¹ |
| RGB 합 / 가중치 합 | 64 / 64 | 64 / 64 | 64 / 64 | A64 / A64² | **32 / 32 → 64 / 64** |
| RGB splat의 `wt × rgb` | 32 | 32 | 32 | 32 | 32¹ |
| RGB splat 합 | A64 | A64 | A64 | **A32 → A64** | **A32 → A64** |
| GBuffer RGB·가중치·표면 가중치·알베도 합 | 64 | 64 | 64 | 64 | — 별도 누적 배열 미확인 |
| GBuffer 위치·법선·UV·깊이 미분 합 | 32 | 32 | 32 | 32 | — |
| GBuffer 분산의 평균·제곱편차 상태 | 32 | 32 | 32 | **64** | — |
| GBuffer RGB splat | A64 | A64 | A64 | A32 → A64 | — |
| Spectral RGB 합·가중치 및 파장 버킷 합·가중치 | 64 | 64 | 64 | A64 | — |
| Spectral RGB splat 및 버킷 splat | A64 | A64 | A64 | A32 → A64 | — |
| 일반 필름의 출력 선형 RGB | 32 | 32 | 32 | 32 | 32 |
| 기본 EXR / `"bool savefp16" false` | 16 / 32 | 16 / 32 | 16 / 32 | 16 / 32 | 16 / 32 |

¹ 기존 LL의 일반 누적은 `llvm.fmuladd.v4f32`를 사용할 수 있다. 기존 splat은 센서 값을 필터 적분값으로 먼저 보정한다. 변경안의 일반 누적은 FP32로 곱한 뒤 `fpext`와 `fadd double`을 사용한다.

² C의 일반 RGB 픽셀은 원자적 `u64`에 FP64 비트를 저장한다. [Path][cpath]와 [Wavefront][cwave]의 전용 타일 경로는 **지역 FP64 합**을 픽셀에 병합한다. 픽셀의 필드 형식이 모든 샘플마다 원자 덧셈을 한다는 뜻은 아니다.

| 근거 | 읽어야 할 기호 |
|---|---|
| [v4 film.h][vfilm], [film.cpp][vfilmc], [parallel.h][vpar] | `RGBFilm::AddSample`, `GetPixelRGB`, 각 `Pixel`, `AddSplat`, `AtomicDouble::Add`; GBuffer의 RGB 합과 `VarianceEstimator<Float>`를 구별한다. |
| [v4o film.h][ofilm], [film.cpp][ofilmc], [parallel.h][opar] | 동일한 저장 폭. `AtomicDouble`의 실제 덧셈은 `double`이다. |
| [C# Film.cs][sfilm], [Parallel.cs][spar] | `Double3`, `AtomicDouble3`, `VarianceEstimator3`, `bucketSums`, `weightSums`, `bucketSplats`. `AtomicDouble.Add`는 비트를 변환해 덧셈 후 `CompareExchange`한다. |
| [C film_camera.h][cfilmh], [film_camera.c][cfilm] | `PbrtRGBPixel`, `PbrtGBufferPixel`, `PbrtSpectralPixel`, `PbrtVarianceEst`, `pbrt_film_add_sample`, `pbrt_film_add_splat`, `pbrt_film_get_pixel_rgb`, `pbrt_film_write_image`. |
| [LL film_camera.ll][llfilm], [parser.ll][llparse], [scene.ll][llscene] | `PbrtFilm` 필드 9는 RGBW, 10은 splat. `do_film`은 종류 비트를 설정한다. `pbrt_film_to_image`는 `lml_img_init(..., 3, 2, 0)`으로 3채널 FP32를 만든다. `pbrt_scene_write_film`은 필요할 때만 `pack_film_half`를 호출한다. |

### 3.2 저장 폭과 다른 문제: 반올림 지점

원본의 일반 RGB 필름 한 채널을 단순화한 식이다. `F`와 `D`는 각각 FP32, FP64로의 반올림이다. 센서 변환과 `maxcomponentvalue` 처리는 이미 끝났다고 가정한다.

```text
S = D(S + D(F(weight * rgb)))             W = D(W + D(weight))
P = D(P + D(F(filterWeight * splatRGB)))  # 픽셀·채널별 원자 갱신
C = F(S)                                  w = F(W)
if w != 0: C = F(C / w)
C = F(D(C) + D(D(splatScale) * P) / D(filterIntegral))
# 이후 센서 → 출력 RGB 행렬. HALF 반올림은 그 뒤다.
```

| 항목 | `bf494f5` | 별도 FP64 변경안 | 남는 차이 |
|---|---|---|---|
| C 일반 표본 | `D(weight) × D(rgb)`를 64로 누적 | 동일 | 원본은 `F(weight × rgb)`를 넓힌다. C의 추가 정밀도가 원본과의 비트 일치를 뜻하지 않는다. |
| C 읽기 | `F(S) × F(1 / W)`; splat 계수·합산도 32 | `F(S) / F(W)`, splat은 64로 더한 뒤 32 | `W`가 0이 아닐 때의 식이다. GBuffer 보조 채널에는 별도 정규화 경로가 있다. |
| LL 일반 합산 | 타일 레지스터·픽셀 모두 32 | `pbrt_film_accum_sample`에서 32 곱 → 64 합. 타일과 픽셀도 64 | BDPT의 타일 합을 기존 픽셀에 병합하는 순서는 단순 샘플별 덧셈과 다를 수 있다. |
| LL splat | 각 기여에 `1 / filterIntegral`을 먼저 적용, 32로 누적 | `film_add_splat_channel`에서 `atomicrmw fadd double`. `film_to_img_rows`에서 64로 나눈 뒤 RGB에 더한다. | [BDPT][llbdpt]·[LightPath][llao]·[MLT][llmlt]는 출력 전 `pbrt_film_scale_splats`로 버퍼를 스케일한다. 이 경로는 쓰기 단계에서 다시 같은 계수를 곱하지 않는다. |
| LL 일반 필름 메모리 | 픽셀당 RGBW 16 B, 선택적 splat 12 B | 32 B, 선택적 splat 24 B | 픽셀 배열 원소 크기만 계산했다. RSS나 전체 렌더 시간의 측정값이 아니다. |

### 3.3 EXR, 다른 출력과 예외값

| 확인 대상 | 원본 / v4o / C# | C | LL |
|---|---|---|---|
| HALF가 되는 시점 | `GetImage`가 `writeFP16`으로 이미지 자체의 `Half` / `Float` 형식을 선택 | 일반 RGB는 FP32 임시 배열, EXR 인코더가 HALF 변환 | `--outfile`까지 해석한 실제 형식이 EXR일 때만 임시 RGB를 HALF로 패킹 |
| RGB HALF 범위 | 필름에서 양의 상한 `65504` 처리 | `clamp_fp16_if_needed`가 **±65504**로 제한 | `fcmp ogt`로 양의 상한만 처리 |
| 음수 `-70000` | 양의 상한 처리만으로는 HALF 음의 오버플로를 막지 못함 | `-65504`로 제한 | 음의 오버플로 가능 |
| 비EXR·도구 | 필름 단계에서 이미 HALF일 수 있어 최종 확장자만으로 정밀도를 판정할 수 없음 | EXR 전용 클램프와 일반 이미지 코덱을 구별 | 필름 EXR 옵션은 `imgtool`과 일반 이미지 I/O의 전역 기본값이 아님 |

근거: [v4 RGBFilm::GetImage][vfilmc]와 [Image::SetChannel][vimageh], [v4 Half][vfloat], [v4o][ofilmc], [C#][sfilm], [C 필름][cfilm]·[변환기][ctypes]·[EXR][cexr], [LL 공통 저장][llscene]·[확장자와 인코더][llimage]. 파일 형식 비교는 메타데이터가 아니라 **채널 형식과 디코딩한 픽셀**로 해야 한다. NaN을 치환하는 쓰기 경로가 있으므로 파일만으로 모든 내부 값의 유한성을 입증할 수 없다.

<a id="sensor"></a>
## 4. 센서, 분광 계산과 색공간

| 항목 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 파장·PDF·방사량 묶음 | 32×4 | 32×4 | 32×4 | 32×4 | 32×4 |
| 양의 파장을 정수 nm LUT로 변환 | `lround` | `lround` 또는 동등한 SIMD | `floor`와 잔차 ≥0.5 | `c_rintf` **현재 반올림 모드** | 센서 LUT는 `floor(F(λ+0.5))` |
| 센서 응답 | `SafeDiv` → 네 항 평균 → 노출 | 보수 모드에서 원본 식, 선택적 SSE 경로 | `Vector128<float>` 두 쌍을 합한 뒤 `imagingRatio/4` | 32 순차 합, 마지막 `0.25f × imaging_ratio` | 32 SIMD `fmuladd` 연쇄, `0.25`와 노출 곱 |
| 사용자 센서 보정 | `Float` 색표·최소제곱 | 같은 계열 | `Float[,]` | 표본 투영·정규방정식 64 | `film_compute_named_sensor_xyz_mat`의 64 합·행렬 |
| 색온도 입력 | 32 K 값 | 32 | 32 | 32 | **0.1 K** 간격으로 23비트에 패킹, 읽을 때 32로 복원 |
| 흑체 스펙트럼 | `Float`와 `FastExp` | `Float` 계열 | `Float`와 `FastExp` | Planck 식의 주요 항·지수 64 → 32 | `pbrt_blackbody`에서 64와 `lml_exp` → 32 |
| 출력 색공간 | 선택된 RGB 공간의 센서→출력 행렬 | 동일 구조 | 동일 구조 | `film->colorspace` | `film_compute_out_rgb_from_sensor`에서 `pbrt_colorspace_srgb()` 참조. 임의 출력 색공간과의 동등성은 미확인 |

`0.5 nm` 경계의 차이는 **더한 값의 마지막 비트가 아니라 선택하는 표의 행**을 바꾼다. 위 비교는 양의 가시광선 파장에 관한 것이다. `500.5`와 `501.5`를 함께 검사하면 정확한 동점에서만 드러나는 차이를 찾을 수 있다.

근거: [v4 spectrum.h][vspec] `NSpectrumSamples`, `Blackbody`, `DenselySampledSpectrum::Sample`, [v4 센서][vfilm], [v4o 스펙트럼][ospec]과 [센서][ofilm], [C# ComputeOffsets][sspec]·[ToSensorRGB][sfilm], [C `c_rintf`][cmath]·[스펙트럼][cspec]·[whitebalance][cscene], [LL LUT와 흑체][llspec]·[필름 센서 설정][llfilm].

<a id="geometry"></a>
## 5. 변환, 기하, 가속 구조와 카메라

구간 산술은 두 끝점으로 오차 범위를 추적한다. FP64로 근을 구하는 것과 같은 방법이 아니다. 마찬가지로, 오차 보상 내적은 소수부를 별도로 추적하며 단순한 FP32 합과 다르다.

| 대상 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 광선 원점·방향, 점·법선·UV, 기본 변환 저장 | 32 | 32 | 32 | 32 | 32 |
| 4×4 행렬 곱 | `InnerProduct` 보상 32 | 보상 32 | `Float` 내적 | **64 중간합 → 32** | `lml_mat4_mul`의 32 벡터 곱·`fmuladd` |
| 4×4 역행렬 | 32 소행렬식·보상 내적 | 같은 계열 | 같은 계열 | 64 Gauss–Jordan → 32 | `mat_invert`의 64 피벗·소거 → 32 |
| 삼각형 에지 | 32 곱차, 0이면 64로 재계산 | 32, 특이 레인 별도 경로 | 32, 0일 때 64 | 32, 0일 때 64 | 32, 스칼라·Tri8의 64 재계산 |
| 구 | 32 구간 산술 | 보수 모드: 구간. 비보수 모드: 64 빠른 경로와 구간 재검사 | 기본 32 빌드에도 64 빠른 경로와 구간 재검사 | 64 빠른 경로와 32 구간 재검사 | 물체 좌표 32 → 계수·근 64 → 결과 32 |
| 원통 | 32 구간 | 32 구간 | 32 구간 | 32 구간 | 물체 좌표 32 → 계수·근 64 → 결과 32 |
| 쌍선형 패치 | `Float` 이차식 | `Float` 계열 | `Float` 이차식 | `pbrt_quadratic_f32` | 광선 좌표계에서 64 중간식, 32 결과 |
| BVH 자식 경계 | 일반 CPU 노드의 32 경계 | MBVH8에서 64 보조 계산, 바깥쪽 U8 양자화 | MBVH8 동일 목적 | CWBVH8 동일 목적 | `quantize_axis`의 64 보조 계산, U8 |
| 렌즈·초점·광선 미분의 기본값 형식 | `Float` | `Float` | `Float` | `f32` | `float` |
| 필터 값·적분값의 **반환** | 32 | 32 | 32 | 32 | 32 |
| Lanczos 적분 **계산** | 64×64 층화 표본, 32 합 | 원본 계열 | 64×64 층화 표본, 32 합 | 축마다 중점 4096개, 32 평가·64 합 | 축의 양의 절반에서 중점 64개, 32 합·대칭 이용 |

- **경계 양자화와 꼭짓점 저장을 구분한다.** 압축 BVH는 후보를 놓치지 않도록 보수적으로 경계를 넓힌다. 여기의 U8은 꼭짓점 좌표나 교차 결과를 8비트로 바꿨다는 뜻이 아니다. 선택 가능한 다른 가속 구조 전체에 적용되는 값도 아니다.
- **구의 예:** LL `sphere_basic_intersect`는 변환 후의 32비트 원점과 방향을 넓힌다. C의 `sphere_basic_intersect_fast`는 행렬 성분과 입력을 넓혀 변환 자체도 64로 계산한다. 두 경로를 모두 “FP64 구 교차”라고 부르면 이 차이를 놓친다.
- **필터의 예:** Lanczos는 적분 대상은 같아도 표본점이 다르다. 필터 적분값은 splat 정규화에도 쓰이므로 이 차이를 필름 합산 오차로 분류하지 않는다.

| 소스 근거 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 내적·역행렬 | [math.h][vmath] | [math.h][omath] | [SquareMatrix][smatrix] | [vecmath.h][cmathvec] | [위임부][llmat] → [matrix.ll][xmat] |
| 기하 | [shapes.h][vshape] · [에지][vedge] | [구][oshape] · [에지][oedge] | [Shapes][sshape] | [shapes.c][cshape] | [기본][llshape] · [패치][llextshape] · [곡선][llcurve] |
| BVH | [aggregates][vagg] | [MBVH8][oagg] | [MBVH8][sagg] | [bvh.c][cbvh] | [bvh.ll][llbvh] `tri8_dbl_cold` |
| 카메라·필터 | [렌즈][vcam] · [필터][vfilter] | [렌즈][ocam] · [필터][ofilter] | [렌즈][scam] · [필터][sfilter] | [film_camera.c][cfilm] | [필터·광선][llfilm] · [실렌즈][lllens] |

<a id="sampling"></a>
## 6. 난수, 분포, 광원 선택과 MIS

`PDF`는 연속 확률 밀도, `PMF`는 이산 확률 질량, `CDF`는 누적 분포다. 넓은 형식으로 합했더라도 CDF의 인접 두 원소가 FP32에서 같은 값으로 반올림되면 해당 구간은 사라질 수 있다. 표본 생성과 PDF 평가를 **같은 분포로** 비교해야 한다.

| 항목 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| Sobol 방향 수·샘플 반환 | 32비트 정수 → 32 | 동일 계열 | 동일 계열 | 동일 계열 | 32비트 정수 → 32, 8개씩 병렬 계산 가능 |
| Halton | 정수 자릿수·32 스케일 | 32 결과 | 32 결과 | `u64` 역순 자릿수·32 스케일 | 일반·Owen 역근수 함수 일부는 64 → 32, `pbrt_sampler_get_1d`의 scrambled fast 경로는 32 스케일 |
| 구간 상수 1D | 32 누적·CDF | 32 | 32 | 32, 간격 선계산 | `lml_pc1d_init`: 32, 간격 선계산 |
| 환경광 2D | 조건부·주변 1D CDF 32 | 32 계열 | 32 계열 | `pbrt_pc2d_init`: 32 계열 | `pc2d_cdf_rows`: 64 합·정규화 → 32 CDF·PDF. 별도 alias 경로도 존재 |
| 일반 AliasTable 정규화 | `0.`로 64 합 → `Float sum` → 32 나눗셈 | 동일 | 64 합 → 32 합 → 32 나눗셈 | 64 합으로 나눈 뒤 32 저장 | `alias_build_from_prob`의 2D 작업 확률·스케일은 64. 모든 광원 PMF가 64라는 뜻은 아님 |
| 직접광 `PowerHeuristic` | 32, 분자 제곱이 Inf면 1 | 동일 | 동일 | 동일 + 분모가 양수가 아니면 0 | Path 로컬 32와 재질용 64 → 32 구현이 **서로 다름** |
| BDPT 전략 MIS | `Float ri, sumRi` | 32 | 32 | `f32 ri, sum_ri` | `bdpt_mis_weight`: 32 |
| MLT 부트스트랩 | 32 가중치 → 64 합 → 32 `b` | 동일 | 동일 | 동일 폭 | 동일 폭 |
| 포털 무한광 | 창 조건부 분포, 누적 면적표 64 | 같은 계열 | 같은 계열 | `PbrtSummedAreaTable` 64, PDF 32 | 포털 면의 두 좌표를 직접 뽑고 `거리² / (면적 × cos)`로 32 PDF 계산 |

**수치상 중요한 분기**

1. [일반 LL Path][llpath]의 내부 `power_heuristic`은 `f²`, `g²`, 합과 나눗셈 모두 32다. `sum <= 0`만 검사하므로 분자 제곱이 넘칠 때 원본과 달라질 수 있다. 반면 [LL의 일부 층상 재질][llbxdf]은 [공용 래퍼][llsample]를 통해 [고정 LML 함수][xsampling]를 호출한다. 이 함수는 두 PDF를 먼저 64로 넓히고 비율을 32로 반환하며, 두 제곱 모두 Inf이면 별도 규칙을 적용한다. 두 구현을 혼동하지 않는다.
2. [Wavefront][llwave]의 `wf_stage_eval_miss`는 가중 스펙트럼 `r_u + r_l × pdf`의 평균을 분모로 사용한다. 이 경로에 위 Path의 제곱식 판정을 그대로 적용할 수 없다. **BDPT** 역시 경로 정점의 전·역 PDF 비를 누적하므로 제곱식을 쓰는 일반 Path와 별도다.
3. MLT의 경우 원본은 `Float(maxDepth+1) / bootstrapWeights.size()`를 계산한 뒤 64 합에 곱한다. [C][cbdpt]와 [LL][llmlt]은 합을 `nBootstrap`으로 64비트 나눗셈한 뒤 32로 줄인다. 수학적으로 같은 식이라도 반올림 지점이 다르다.
4. [원본 포털][vlight]과 [LL 포털][lllights]은 표본 분포가 다르다. 원본의 `distribution.Sample` 및 `distribution.PDF`와 LL의 `s_portal` / `p_portal`을 짝지어 확인했다. 이것만으로 편향이 생긴다고 결론 내릴 수 없다. `SampleLi`와 `PDF_Li`의 대응 및 충분한 표본에서의 신뢰구간을 비교해야 한다.

| 소스 근거 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 수열·샘플러 | [lowdiscrepancy][vseq] | [lowdiscrepancy][oseq] | [Samplers][ssampler] | [sampling.c][csample] | [호출부][llfilm] → [시퀀스][xseq] |
| PDF·CDF·Alias | [sampling.h][vsample] · [cpp][vsamplec] | [헤더][osample] · [cpp][osamplec] | [MIS][ssample] · [분포][sdist] | [MIS][csampleh] · [분포][csample] | [lights.ll][lllights] · [sampling.ll][xsampling] |
| 광원·포털 | [lights.cpp][vlight] | [lights.cpp][olight] | [Lights][slight] | [lights.c][clight] | [lights.ll][lllights] |
| 경로·BDPT·MLT | [integrators][vint] | [integrators][oint] | [경로][sint] · [BDPT·MLT][sbdpt] | [경로][cpath] · [BDPT·MLT][cbdpt] | [경로][llpath] · [BDPT][llbdpt] · [MLT][llmlt] |

<a id="transport"></a>
## 7. 적분기, 산란, 볼륨과 광자 누적

| 대상 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 경로의 `beta`, `L`, BSDF 값 | 32×4 | 32×4 | 32×4 | 32×4 | 32×4 |
| 방향·거칠기·굴절률·단일 PDF | 32 | 32 | 32 | 32 | 32 |
| BSSRDF 빔 확산 표 생성 | `Float` | `Float` | `Float` | 주요 단일·다중 산란합 64, 반환 32 | `bss_beam_diffusion_*_fast` 64, 표 저장 32 |
| 매질 밀도·위상함수·DDA 구간·majorant | 32 | 32 | 32 | 32 | 32 |
| SPPM 반복별 광자 플럭스 `Phi` | **A32** | **A32** | **A32** | **A32** | **A32** |
| SPPM `Ld`, `tau`, 반경, 유효 광자 수 | 32 | 32 | 32 | 32 | 32 |
| SPPM 최종 추정 | `RGB` 32 | 32 | 32 | 64 분모 및 `lr/lg/lb`, RGB 출력 32 | 64 분모, 역수를 32로 줄여 32 추정. 변경안의 64 필름 저장은 그 뒤 |

- **Path·VolPath·AO·Wavefront:** 광선·경로 상태와 필름은 별개다. [원본][vwf], [v4o][owf], [C#][swf]의 Wavefront는 필름 `AddSample`로 넘어간다. C와 LL은 [C 전용 합산][cwave], [LL Path][llpath]·[VolPath][llvol]·[AO][llao]·[Wavefront][llwave]의 직접 버퍼 쓰기도 점검해야 한다.
- **SPPM:** 반복 안의 `Phi`는 다음 반복의 `tau`를 만드는 **추정기 내부 상태**다. 원본도 `AtomicFloat`이다. 이를 `RGBFilm::rgbSplat`로 보고 FP64 변경의 누락이라고 분류하면 안 된다. 광자 수 `m`은 정수, 유효 광자 수 `n`은 부동소수점이다.
- **매질:** 샘플의 유효 범위와 지수·로그 구현은 비트 폭과 별개다. 예를 들어 LL은 [거리 샘플러][llsample] → `lml_sample_exponential_with_inv_rate`에서 상한 `1−2⁻²⁴`를 사용한다. 상한을 임의로 내리면 분포 꼬리를 바꾼다.

| 소스 근거 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 산란·빔 확산 | [BxDF][vbxdf] · [확산][vbss] | [BxDF][obxdf] · [확산][obss] | [BxDF][sbxdf] · [확산][sbss] | [BxDF][cbxdf] · [확산][cbss] | [BxDF][llbxdf] · [확산][llbss] |
| 매질 | [media.h][vmedia] | [media.h][omedia] | [Media.cs][smedia] | [media.h][cmedia] | [media.ll][llmedia] |
| SPPM | [SPPMPixel][vint] | [SPPMPixel][oint] | [Phi0/1/2][ssppm] | [SPPMPhotonAcc][csppm] | [SPPMPhotonAcc][llsppm] |

<a id="io"></a>
## 8. 텍스처, 이미지와 입력 자료

| 대상 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 장면의 일반 십진 실수 | 기본 `StringToFloat` | 빠른 경로와 `StringToFloat` | `StringToFloatUtf8`의 `Float` 결과 | `pbrt_lex_parse_f64` 후 32 변환 경로 | 64 변환 후 `fptrunc` 및 `lml_parse_f32` 경로 공존 |
| MIP 피라미드 축소 | 선형 32 | 선형 32 | 선형 32 | 선형 32 | 선형 32 레벨, 2×2 축소 합은 64 → 32 |
| 저장한 레벨 | 원본 U8 / 16 / 32 | 원본 계열 | 원본 계열 | `PBRT_MIP_U8/F16/F32` | U8은 완성 후 재인코딩. HALF는 아래의 경로 구분 참고 |
| EWA의 가중합·가중치 합 | 32 | 32 | 32 | 32 | 64 누적 경로, 결과 32 |
| 볼륨 파일 | NanoVDB `grid<float>()`의 밀도 | float 그리드 | `NanoVDBFloatGrid` | double 트리 값도 읽어 32로 변환하는 분기 | 외부 격자 경계 `double` → 32, 샘플 반환 32 |
| 최종 EXR과 텍스처 | 필름 형식과 별개 | 동일 | 동일 | 동일 | 동일 |

1. 파서의 **반환형**이 `double`인 것만 보고 십진 입력이 항상 64로 해석된다고 할 수 없다. [v4][vparser]와 [v4o][oparser]는 기본 설정에서 소수부가 있는 숫자의 일반 변환기로 `StringToFloat`를 선택한다. [C#][sparser]도 `Float`를 거치는 경로가 있다. [C][clex]·[LL][lllex]은 토큰 종류와 빠른 경로에 따라 다르다. 파일의 64비트 좌표가 [C PLY][cply]나 [LL PLY][xply]에서 해석돼도 최종 정점 좌표가 64라는 뜻은 아니다.
2. 원본 `Image::GeneratePyramid`는 원본 형식으로 **저장할 레벨**과 다음 축소에 사용할 선형 FP32 자료를 구별한다. [C][ctex]도 다음 단계에 양자화 전 자료를 쓴다. [LL 래퍼][llimage]는 밉맵 초기화에 플래그 3을 전달한다. 고정된 [resize.ll][xresize]에서 U8과 비-2의 거듭제곱 해상도는 별도 준비·재인코딩 경로를 거친다. 이미 가로·세로 모두 2의 거듭제곱인 HALF 입력은 [mipmap.ll][xmip]의 선형 32 경로로 직접 들어간다. **모든 HALF 텍스처가 HALF 상태로 필터링되는 것은 아니다.**
3. LL의 `ewa_add`는 32 샘플을 넓혀 64 가중합을 만든다. 이것은 **전체 텍스처 조회가 FP64**라는 뜻이 아니다. 미분·LOD·반환 형식과 필터 전체 표본 영역도 따로 봐야 한다. U8 색 텍스처의 sRGB 디코딩 차이를 부동소수점 정밀도 오차와 혼동하지 않는다.

| 근거 | v4 | v4o | C# | C | LL |
|---|---|---|---|---|---|
| 이미지·EWA | [피라미드][vimage] · [EWA][vmip] | [피라미드][oimage] · [EWA][omip] | [Image][simage] · [MIPMap][smip] | [texture.c][ctex] | [래퍼][llimage] · [EWA][xmip] |
| 볼륨 파일 | [media.cpp][vmediac] | [media.cpp][omediac] | [NanoVDB][snv] | [nanovdb.c][cnv] | [위임부][llnv] · [구현][xnv] |

### 8.1 비교 도구의 정밀도

`imgtool diff`에서 표준 MAE·MSE·MRSE를 계산할 때의 경로다. FLIP의 색공간 변환과 지각 필터는 다른 계산이므로 이 표를 적용하지 않는다.

| 항목 | [v4][vmae] | [v4o][omae] | [C#][smae] | [C][cmae] | [LL][llmae]·[고정 라이브러리][xmae] |
|---|---|---|---|---|---|
| 채널 차, 제곱, 합 | 64 | 64 | 64 | 64 | 64 |
| 평균 반환 | 채널별 32 | 채널별 32 | 채널별 32 | `f64` 평균 | `float` 평균 |

도구가 표시한 소수점 아래 숫자나 같은 MAE만으로 비트 일치를 판정하지 않는다. 예를 들어 반대 부호의 0은 수치 비교에서는 같지만 비트는 다르다. 디코딩한 채널의 **비트 불일치**와 **수치 불일치**를 각각 집계한다. 비유한값은 평균에 넣기 전에 따로 센다.

<a id="examples"></a>
## 9. 병렬 재현성과 수치 예

### 9.1 같은 시드에서도 순서가 달라질 수 있는 곳

| 단계 | 공유되는 상태 | 구분하거나 기록할 값 |
|---|---|---|
| 타일별 일반 카메라 표본 | 대개 타일이 픽셀을 독점한다. Wavefront와 배치 처리는 그룹화가 다를 수 있다. | 같은 표본·순서·배치 폭인지 확인. 일반 RGBW를 splat과 분리한다. |
| BDPT의 `t=1`, LightPath, MLT | 서로 다른 경로가 같은 필름 픽셀에 기여한다. | 채널별 `(픽셀, 더한 값의 비트)`의 중복 포함 목록과 실제 덧셈 순서를 비교한다. [v4][vint] · [C][cbdpt] · [LL][llbdpt] |
| SPPM | 같은 가시점에 여러 광자가 `Phi`를 더한다. | 광자 수와 플럭스 합, 다음 반복의 `tau`를 각각 비교한다. |
| 변위 후 정점 법선 | [v4][vmesh]와 [C][cply]의 면별 합은 직렬이다. [C#][smesh]은 큰 메시에서 정점 구간별로 나눈다. [v4o][omesh]는 비보수 모드·삼각형 ≥16,384·다중 스레드에서 원자 합산을 쓴다. [LL][llextshape]은 ≥32,768개에서 병렬 분배를 요청하고 작업이 실제 분할되면 `atomicrmw fadd float`를 사용한다. | 광선 추적 전 공유 정점의 누적 법선, 정규화 뒤의 법선, 최종 변위 위치를 별도로 비교한다. 단순히 병렬 정규화만 했다고 합산 순서가 달라지는 것은 아니다. |

원자적 갱신은 덧셈의 유실을 막지만 순서를 정하지 않는다. FP64는 반올림에 민감한 경우를 줄여도 **결정성 보장**은 아니다. 반대로 동일한 HALF 파일이 나와도 내부 FP32/FP64 값이 같다는 근거가 되지 않는다.

### 9.2 최소 경계 사례

아래는 IEEE 최근접 짝수 반올림에서 연산 단계를 분리한 수치 예다. 컴파일러의 실제 축약, 장면에서의 발생 빈도, 이미지 오차의 크기를 측정한 결과는 아니다.

| 검증 대상 | 입력 | 예상 차이 |
|---|---|---|
| 가중 곱 승격 | `S=−1`, `weight=1+2⁻²³`, `rgb=1−2⁻²³` | 32 곱을 넓혀 더하면 `0`. 먼저 64로 올려 곱하면 `−2⁻⁴⁶`. |
| 미세 splat 보존 | `1`에 `2⁻²⁸`을 더한 뒤 `−1` | FP32 누적은 `0`, FP64는 `2⁻²⁸`. 마지막 두 항이 상쇄되기 전에 내리면 잔차가 사라진다. |
| FP64 합의 순서 | `(1+2⁻⁵⁴)−1` 대 `(1−1)+2⁻⁵⁴` | 각각 `0`, `2⁻⁵⁴`. 입력은 모두 FP32로도 정확히 표현할 수 있다. |
| LUT의 동점 | 양의 `500.5`, `501.5` nm | 원본: `501, 502`; C 센서의 기본 최근접 짝수: `500, 502`. |
| 색온도 보관 | `6500.04 K` | FP32로 읽으면 약 `6500.040039 K`, LL의 0.1 K 패킹 후 `6500 K`. |
| 직접광 MIS | `nf=ng=1`, `f=2⁶⁴`, `g=1` | `f`는 유한하지만 `F(f²)`는 Inf. 원본은 `1`; LL Path의 로컬 식은 `Inf/Inf`로 NaN 가능. |
| 직접광 MIS 특이점 | `f=g=0` | 원본 식은 `0/0`. C·LL Path는 `0` 선택. 호출 전 양의 PDF를 요구하는 경로와 구분한다. |
| 저장 양자화 | `1`, `1+2⁻¹²` | FP32에서 서로 다르지만 둘 다 HALF로 `1`. |

<a id="checks"></a>
## 10. 감사 당시 검증 계획 (실행 결과는 [검증 범위](#validation) 참조)

| 순서 | 격리할 항목 | 비교 조건·판정 |
|---|---|---|
| 1 | 수식 단위 | 위 경계 입력에 대해 곱·누적·정규화·행렬 적용·저장 전후를 분리한다. 정상 입력의 NaN·Inf는 즉시 기록한다. |
| 2 | 필름 재현성 | 경로 추적과 BDPT를 따로, 단일 스레드 대조와 고정 다중 스레드 반복을 분리한다. 같은 seed·spp·해상도·필터·자산·컴파일 설정을 사용한다. `savefp16=false` 결과 외에 반올림 전 RGBW와 splat 버퍼를 비교한다. |
| 3 | 출력 의미 | `rgb`, `gbuffer`, `spectral`별 채널 이름·수·자료형과 `savefp16`의 기본·true·false를 확인한다. 음수와 65504 경계, PFM, 비-sRGB 공간도 분리한다. |
| 4 | 기하·텍스처 | 에지와 접선, 공유 정점, 큰 평행이동 및 비균일 변환에서 hit ID·거리·법선을 확인한다. U8·HALF·FLOAT, 2의 거듭제곱 여부, 밉 단계와 EWA 가중합을 분리한다. |
| 5 | 확률·수렴 | CDF 단조성과 작은 양의 빈, 표본과 PDF 대응, 포털 및 볼륨 꼬리까지 확인한다. 다른 분포의 비교는 여러 시드와 spp 증가에 따른 평균·분산·신뢰구간으로 판단한다. |
| 6 | 비용 | 정확성 확인 뒤에만 같은 구성끼리 전체 시간·순수 렌더 시간·최대 RSS를 측정한다. PGO/비PGO와 단일/다중 스레드를 섞지 않는다. |

<a id="inventory"></a>
## 11. 조사 범위와 한계

| 정적 검색 대상 | 파일 수 | 직접 대조한 주요 영역 |
|---|---:|---|
| `v4/src/pbrt` | 151 | 기준 자료형·연산 순서·필름·기하·적분기·샘플링·이미지 |
| `v4o/src/pbrt` | 153 | 원본과의 차이, 보수 모드·SIMD·가속 구조·필름 |
| `cs/src/Pbrt` | 106 | 별칭·조건부 컴파일·원자 누적·센서·교차·표본·텍스처 |
| `c/src` | 56 | 명시적 승격·원자 비트 저장·전용 타일 경로·색변환·입출력 |
| `ll/lib` | 42 | IR의 자료형·벡터·캐스트·합산 순서·외부 라이브러리 호출 |
| **합계** | **508** | **타입 검색 범위다. 모든 함수나 빌드 조합의 동등성을 입증한 수치가 아니다.** |

- 기준 트리의 추적 소스에서 `.c`, `.h`, `.cpp`, `.cs`, `.ll`을 조사했다. 위 개수는 테스트·최상위 `cmd/`, `apps/`, `gpu/`를 뺀 것으로, 자료표와 지원 코드도 포함한다. 별도 확인한 빌드 파일, `imgtool` CLI와 외부 의존성은 이 합계에 넣지 않았다.
- `double`, `f64`, `Half`, `Atomic*`, `fpext`, `fptrunc` 등으로 후보를 찾고 주요 경로는 **호출부 → 연산 → 저장 → 재사용**을 따라갔다. 타입 이름의 출현 횟수로 정확도나 비용을 판단하지 않았다.
- LL의 외부 구현은 최신 브랜치가 아니라 [렌더러 잠금 파일][lock]에 고정된 `lml-ext`를 기준으로 확인했다. 코드 링크는 조사 대상 커밋을 가리키며, 미커밋 변경안의 설명은 별도다.
- 이 감사는 모든 초월함수의 ULP 상한, 모든 파일 코덱·압축 모드, 기계어 수준의 축약·비정규수 처리, GPU나 임의의 입력에서의 결정성을 보증하지 않는다. **렌더 시간·RSS·장면별 차이 수치는 이 문서에서 새로 측정하지 않았다.**

<!-- Pinned sources -->

[ref]: https://github.com/csjune/pbrt-v4/tree/5345b6198f5a96432e00ef7a10296702a18725b5
[cbdpt]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/integrators/bdpt.c
[cbss]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/bssrdf.c
[cbuild]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/Makefile#L25
[cbvh]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/geo/bvh.c
[cbxdf]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/bxdf.c
[cexr]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/codec/img_exr.c
[cfilm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/film_camera.c#L758
[cfilmh]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/film_camera.h#L157
[clex]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/scene/lexer.c#L504
[clight]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/geo/lights.c#L137
[cmae]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/apps/imgtool_main.c#L8336
[cmath]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/sys/math.h#L19
[cmathvec]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/vecmath.h
[cmedia]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/geo/media.h
[cnv]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/codec/nanovdb.c
[cpath]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/integrators/path.c#L596
[cply]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/codec/ply.c#L1359
[csample]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/sampling.c
[csampleh]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/sampling.h#L75
[cscene]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/scene/scene.c#L3221
[cshape]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/geo/shapes.c
[cspec]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/spectrum.c#L816
[csppm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/integrators/sppm.c
[ctex]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/core/texture.c
[ctypes]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/sys/types.h#L24
[cwave]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/c/src/integrators/wavefront.c#L2189
[llabi]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/docs/ABI.md
[llao]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/ao_simple.ll
[llbdpt]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/bdpt.ll#L3005
[llbss]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/bssrdf.ll#L1266
[llbvh]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/bvh.ll#L3869
[llbxdf]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/bxdf.ll#L2457
[llcurve]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/curves.ll
[llextshape]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/shapes_ext.ll
[llfilm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/film_camera.ll#L2329
[llimage]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/io/image.ll
[lllens]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/realistic_cam.ll
[lllex]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/scene/lexer.ll
[lllights]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/lights.ll#L3155
[llmae]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/apps/imgtool/img_ops.ll#L763
[llmat]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/math/linalg_shims.ll
[llmedia]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/media.ll
[llmlt]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/mlt.ll#L965
[llnv]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/io/nanovdb.ll
[llparse]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/scene/parser.ll#L7535
[llpath]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/path.ll#L156
[llsample]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/math/sampling.ll#L29
[llscene]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/scene/scene.ll#L351
[llshape]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/core/shapes.ll#L1182
[llspec]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/math/spectrum.ll#L943
[llsppm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/sppm.ll
[llvol]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/volpath.ll
[llwave]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lib/integrators/wavefront.ll
[lock]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/ll/lml.lock
[oagg]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/cpu/aggregates.cpp
[obss]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/bssrdf.cpp
[obuild]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/CMakeLists.txt#L27
[obxdf]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/bxdfs.h
[ocam]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/cameras.cpp
[oedge]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/shapes.cpp
[ofilm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/film.h#L299
[ofilmc]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/film.cpp#L533
[ofilter]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/filters.cpp#L66
[oimage]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/image.cpp#L320
[oint]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/cpu/integrators.cpp
[olight]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/lights.cpp#L1271
[omae]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/image.cpp#L907
[omath]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/math.h
[omedia]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/media.h
[omediac]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/media.cpp
[omesh]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/mesh.cpp#L1020
[omip]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/mipmap.cpp
[opar]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/parallel.h#L167
[oparser]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/parser.cpp#L607
[osample]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/sampling.h#L108
[osamplec]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/sampling.cpp#L557
[oseq]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/lowdiscrepancy.h
[oshape]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/shapes.h
[ospec]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/util/spectrum.h#L139
[owf]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/v4o/src/pbrt/wavefront/film.cpp#L34
[sagg]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Cpu/MBVH8.cs#L3473
[sbdpt]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Cpu/Integrators.Bdpt.cs
[sbss]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Bssrdf.cs
[sbuild]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/Directory.Build.props#L26
[sbxdf]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Bxdfs.cs
[scam]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Cameras.cs
[sdist]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Sampling.Distributions.cs#L396
[sfilm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Film.cs#L517
[sfilter]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Filters.cs#L190
[simage]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Image.cs#L1118
[sint]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Cpu/Integrators.cs#L779
[slight]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Lights.cs#L1558
[smae]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Image.cs#L1812
[smatrix]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/SquareMatrix.cs
[smedia]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Media.cs
[smesh]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Mesh.cs#L1547
[smip]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/MIPMap.cs
[snv]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/NanoVDB.cs
[spar]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Parallel.cs#L140
[sparser]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Parser.cs#L682
[ssample]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Sampling.cs#L24
[ssampler]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/LowDiscrepancy.cs#L239
[sshape]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Shapes.cs
[sspec]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Util/Spectrum.cs#L837
[ssppm]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Cpu/Integrators.Sppm.cs
[swf]: https://github.com/csjune/pbrt-ports/blob/bf494f50e359c60ead360598c3f4a29024ba5a6c/cs/src/Pbrt/Wavefront/CpuTiled.cs#L1403
[vagg]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/aggregates.cpp
[vbss]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bssrdf.cpp
[vbuild]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/CMakeLists.txt#L148
[vbxdf]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bxdfs.h
[vcam]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cameras.cpp
[vedge]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/shapes.cpp
[vfilm]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/film.h#L258
[vfilmc]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/film.cpp#L533
[vfilter]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/filters.cpp#L66
[vfloat]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/float.h#L412
[vimage]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.cpp#L313
[vimageh]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.h#L437
[vint]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/integrators.cpp
[vlight]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lights.cpp#L1227
[vmae]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/image.cpp#L553
[vmath]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/math.h
[vmedia]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/media.h
[vmediac]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/media.cpp
[vmesh]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/mesh.cpp#L477
[vmip]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/mipmap.cpp
[vpar]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/parallel.h#L180
[vparser]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/parser.cpp#L390
[vsample]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/sampling.h#L72
[vsamplec]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/sampling.cpp#L563
[vseq]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/lowdiscrepancy.h
[vshape]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/shapes.h
[vspec]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/spectrum.h#L44
[vtype]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/pbrt.h#L97
[vwf]: https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/wavefront/film.cpp#L34
[xmae]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/imgproc/img_ops.ll#L940
[xmat]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/linalg/matrix.ll#L116
[xmip]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/imgproc/mipmap.ll#L2743
[xnv]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/nanovdb/nanovdb.ll
[xply]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/ply/ply.ll
[xresize]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/imgproc/resize.ll#L411
[xsampling]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/sampling/sampling.ll#L86
[xseq]: https://github.com/lml-pkg/lml-ext/blob/ff9e321b56765b8cd789004435cb024355f71a29/sampling/sequences.ll
