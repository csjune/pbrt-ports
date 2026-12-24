# CPU 포트의 v4 비교 감사 — 수치 보정·근사·작업량

> **수정 후 결과:** [네 포트의 복원 내역·회귀 결과와 남은 차이](V4_PARITY_RESULTS.md). 이 문서의 A/B/C 번호는 수정 전 판정이다. 이전 소스의 행 번호 링크는 해당 리비전에 고정했다.

기준: `pbrt-ports 00d8d81`, [원본 v4 `5345b61`](https://github.com/csjune/pbrt-v4/tree/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt), Linux x86-64, 기본 FP32 CPU. 조사 시점의 스냅샷이며 **수정 내역이 아니다**. 직전 [이미지 환경광 CDF 대조](PRECISION.md#cdf-boundary)는 제외했다. Power는 **광원 사이**의 선택, 필터 표는 **필름 표본**의 분포라서 포함한다.

**동일한 장면·시드·spp를 줘도 네 포트가 모두 v4와 같은 계산을 하지는 않는다.** 특히 입력 옵션 무시, 경로/재귀 상한, 필터 대체, 기하 범위 확대와 광원 분포 변경은 단순히 마지막 비트가 다른 경우와 구분해야 한다. 반대로 SIMD나 병렬화가 있다는 사실만으로 오차라고 할 수 없다. 이 문서에서 v4는 물리적 정답이 아니라 벤치마크의 비교 기준이다.

- [검사 범위와 읽는 법](#scope) · [재현한 의미 차이](#paired) · [직접 수치 대조](#numeric)
- [실행 조건이 있는 잔여 차이](#static) · [기타 최적화·공통 방어식](#engineering) · [19장면 적용 범위](#scenes) · [권장 순서](#order)

<a id="scope"></a>
## 1. 검사 범위와 읽는 법

| 대상 | 본체 소스 파일 | 물리 행¹ | 색인에 잡힌 행² | 비교 방식 |
|---|---:|---:|---:|---|
| v4 | 167 | 293,470 | 4,772 | 기준 소스·실행 파일·직접 함수 |
| v4o | 169 | 311,174 | 7,131 | 같은 경로 96개 바이트 동일, 71개 변경, 2개 추가³ |
| C# | 107 | 100,869 | 9,539 | `Pbrt`, `Pbrt.Cmd`, 기본 `Float = float` |
| C | 58 | 62,371 | 6,378 | `c/src` 본체, 자체 수학·코덱·런타임 포함 |
| LL | 48 | 89,410 | 13,417 | `ll/lib`, `ll/src`, FP 상수의 16진 표현도 해석 |
| LL 의존성 | 42 | 51,515 | 6,704 | [잠금 파일](../ll/lml.lock) 기준 Linux 대상 `lml-std 017f2dc` 22개, `lml-ext 02cdac4` 20개 |

¹ 네 포트 본체 합계 **382개, 563,824행**. 생성 소스·표·주석·빈 줄 포함, 테스트·빌드 탐침·독립 도구 제외. `src/pbrt`의 공용 헤더와 Wavefront 코드도 검색했다. 도구·빌드 파일은 별도 분류했다. C++의 `src/ext`는 같은 상대 경로 2,806개 동일, 4개 변경(FLIP, gtest, lodepng 두 파일), v4 쪽에만 444개가 있었다. 이는 외부 트리의 바이트 비교이지 모든 코덱의 수치 검증은 아니다.

² 추적 소스 전체에서 상·하한, 비유한값, 작은 상수, 대체/상한/건너뛰기 분기, 난수·PMF·MIS, 근사·보간표, 부동소수점 폭과 최적화 속성 등을 색인했다. 여러 규칙과 일치해도 한 행으로 센다. 표의 숫자는 버그 수나 실행 커버리지가 아니다. v4o는 파일 차이도 비교하고 타 언어는 동등한 동작 단위로 원본을 대조했다. **전수 검색과 선별 동적 검증**이지 모든 분기나 가능한 입력에 대한 동등성 증명은 아니다. GPU, 모든 빌드 조합, JIT/시스템 수학 함수 내부, 바이너리 표의 모든 원소는 동적 검증 대상이 아니다.

³ [BVH 내부 구현](../v4o/src/pbrt/cpu/bvh_internal.h)과 [CPU 타일 Wavefront](../v4o/src/pbrt/wavefront/cpu_tiled.cpp). [기존 최적화 표](OPTIMIZATIONS.md)는 과거 커밋의 기능 목록이라 이번 판정을 대신하지 않는다.

**주요 판정 색인** (행 사이에 같은 코드가 겹치므로 ID를 더해 독립 오류 수로 해석하지 않는다):

| 포트 | 입력 또는 계산 방식이 달라진 주요 사례 | 연산·경계 확인 대상 |
|---|---|---|
| v4o | 비보수 모드의 BSSRDF 반경·역변환(B03) | 구체·헤어·EWA(B02, B04–05), 광원·혼합 키·변위 법선(C01, C14–15) |
| C# | BSSRDF 반경·역변환(B03) | 구체·헤어·EWA(B02, B04–05), 광원·혼합 키(C01, C14) |
| C | 잘린 구체·Path의 SSS·코팅 시드·mix·기본 spp·광원 선택(A01–02, A04, A07–08, A13), FTZ/DAZ·EWA·필터 격자·SPPM(B01–02, B06–07) | 거리·곡면·투명 경계·SSS·Alias·매질·코팅·헤어·측정 재질(C01, C04, C06–09, C11–14) |
| LL | Path의 SSS·코팅·재귀·표본·옵션·광원 선택(A02–14), 필터 격자와 SPPM(B06–07) | 메시 광원·위치 오차·경로 상한·표면하 산란·카메라·수학·FP 속성(C01–08, C10–12, C14, C16) |

**증거 구분**: `이미지`는 옵션 하나를 바꾼 두 이미지 사이의 변화, `함수`는 실제 함수 또는 해당 경로의 수치 대조, `정적`은 코드상 확인했으나 해당 조건에서의 전체 이미지 영향은 미측정, `이전`은 별도 실험이다. 전부 **시간 측정이 아니다**. PGO 재빌드·공식 벤치마크를 사용하지 않았다.

<a id="paired"></a>
## 2. 이미지로 재현한 의미 차이

비PGO 비교판 5종, `--nthreads 1`, FP32 EXR, 24×16. 157개 입력 항목(파일 내용·시드 기준 156가지, 동일 기준 장면 1개 재사용), **785장, RGB 904,320개, NaN·Inf 0개**. 87쌍의 포트 내부 비교. 주 시험은 8 spp, 시드 0, Sobol, 깊이 6, 확산 바닥·벽과 면광원·무한광, 구체의 재질 또는 한 옵션을 변경했다. 표본 수·적분기·광원별 별도 시험은 아래와 같다. 원본이 거부한 예비 입력은 수정하여 재실행했고 집계에 섞지 않았다.

표의 수는 **동일 구현의 변경 전후 384픽셀 중 RGB가 하나라도 달라진 픽셀 수**다. v4 대비 다른 픽셀 수가 아니다. 예를 들어 재질 옵션을 바꿨을 때 v4가 반응하는데 포트만 0이면 그 옵션이 실제로 적용됐는지 점검해야 한다. 두 수가 같아도 이미지 자체의 일치를 뜻하지 않는다. →는 입력 A와 B를 표시한다.

| ID | 입력 A → B | v4 | v4o | C# | C | LL |
|---|---|---:|---:|---:|---:|---:|
| A01 | 발광 구체 `phimax` 360 → 359.9997° | 384 | 384 | 384 | **0** | 384 |
| A02 | Path, `subsurface`의 `scale` 1 → 15 | 0 | 0 | 0 | **98** | **95** |
| A03 | 코팅 은, `g` 0 → 0.8 | 89 | 85 | 84 | 86 | **0** |
| A03 | 코팅 은, `nsamples` 1 → 4 | 50 | 50 | 52 | 50 | **0** |
| A03 | 코팅 은, 내부 `maxdepth` 10 → 1 | 84 | 76 | 81 | 84 | **0** |
| A03 | 코팅 확산, 위 세 가지를 각각 변경 | 87 / 50 / 81 | 83 / 50 / 88 | 82 / 51 / 78 | 82 / 50 / 81 | **0 / 0 / 0** |
| A04 | 코팅 은 / 확산, 샘플러 `seed=11` 고정, 전역 시드 0 → 7 | 105 / 99 | 105 / 102 | 109 / 104 | **0 / 0** | **0 / 0** |
| A05 | 코팅 은 / 확산, `thickness=0.6` → 같은 값의 상수 텍스처, Path | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | **102 / 100** |
| A05 | 위와 동일, VolPath | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | **93 / 89** |
| A06 | 의미가 같은 중첩 `mix` / `scale` 텍스처 1 → 9단 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | **104 / 133** |
| A07 | `amount=0` 중첩 `mix` 재질 1 → 9단 / 33단 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / **148** | **37 / 104** |
| A08 | Independent 표본 수 생략 → 명시적 4 spp | 0 | 0 | 0 | **384** | **384** |
| A09 | Stratified `2×2` → `4×4` / `4×4`에서 jitter 끔 | 384 / 384 | 384 / 384 | 384 / 384 | 384 / 384 | **0 / 0** |
| A10 | Halton·Sobol·ZSobol·PaddedSobol 각각 기본 난수화 → `none` | 각 384 | 각 384 | 각 384 | 각 384 | **각 0** |
| A11 | `Option "disablepixeljitter" true` / `disablewavelengthjitter`, Path | 384 / 384 | 384 / 384 | 384 / 384 | 384 / 384 | **0 / 0** |
| A11 | 위와 동일, VolPath | 383 / 383 | 383 / 383 | 383 / 383 | 383 / 383 | **0 / 0** |
| A12 | 거친 도체 `regularize` 끔 → 켬, BDPT / MLT | 269 / 384 | 228 / 384 | 247 / 384 | 269 / 384 | **0 / 0** |
| A13 | `lightsampler` BVH → Exhaustive, Path / VolPath | 384 / 384 | 384 / 384 | 384 / 384 | **0 / 0** | **0 / 0** |
| A14 | Power, 약한 점광원에 광량 0인 점광원 추가, 16 spp·시드 1–4 | 각 0 | 각 0 | 각 0 | 각 0 | **각 384** |

### 기하와 적분기

- **A01** [C 구체](../c/src/geo/shapes.c)는 `phiMax ≥ 2π − 1e-5`이면 전체 구체로 간주하여 [각도 검사](../c/src/geo/shapes.c)를 생략한다. [원본](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/shapes.h#L147)은 잘린 영역을 검사한다. 반지름 1, 단면 발광, 깊이 0, 4 spp, `LookAt 3 -0.000002 0  0 -0.000002 0  0 0 1`, 시야각 0.00002°로 틈을 확대했다. 359.9997°에서 v4·v4o·C#·LL 평균 0, **C 1.00002235**. 359.9° 대조군은 다섯 구현 모두 검정. 극단적이지만 유효한 입력이다. [C 디스크](../c/src/geo/shapes.c)의 유사한 판정은 별도 정적 후보이다.
- **A02** v4 일반 Path는 표면하 산란 미지원 경고를 내며 VolPath처럼 내부 산란을 추적하지 않는다. [C Path](../c/src/integrators/path.c)와 [LL Path](../ll/lib/integrators/path.ll)는 투과 뒤에도 BSSRDF 분기를 실행한다. `reflectance=[.6,.5,.4]`, `mfp=[.7,.32,.15]`. 시드 0–3에서 v4는 항상 0, C는 96–99, LL은 95–101픽셀 변화. **VolPath로 바꾸면 다섯 구현 모두 `scale`에 반응**한다. C·LL의 추가 기능이 일반 Path끼리의 작업량 비교에는 차이가 된다.

### 재질과 텍스처

- **A03–05** [v4 재질](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/materials.cpp#L317)은 스칼라/텍스처 두께, `g`, 내부 깊이·표본 수를 사용한다. [LL 파서](../ll/lib/scene/parser.ll)는 코팅에서 두께를 스칼라로 읽고 [평가](../ll/lib/core/bxdf.ll)·[표본](../ll/lib/core/bxdf.ll) 루프 깊이는 10이다. 두께 텍스처 입력은 동일한 스칼라 0.6이 아니라 기본값 0.01 이미지와 비트 일치했다. 단순 표본 오차가 아니다.
- [v4 코팅 RNG](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bxdfs.h#L510)는 전역 시드와 방향을 해시한다. [C](../c/src/core/bxdf.c)는 생성 시 `seed=0`, [LL](../ll/lib/core/bxdf.ll)은 고정 salt와 별도 해시를 쓴다. 샘플러 시드만 고정한 **비코팅 확산 대조군은 다섯 구현 모두 0**이다. 전역 시드가 0인 실행도 LL의 해시 구현까지 같다는 뜻은 아니다.
- **A06–07** `mix`의 첫 입력에 기존 텍스처를 두고 `amount=0`, `scale=1`로 결과가 바뀌지 않도록 구성했다. [LL 자식 텍스처](../ll/lib/core/textures_proc.ll)·[BSDF 텍스처](../ll/lib/core/bxdf.ll)·[MixMaterial](../ll/lib/core/bxdf.ll)에 깊이 8 제한이 있다. [C의 재질 해석](../c/src/scene/material.c)은 32회 제한이다. 텍스처와 재질은 별도 그래프이다. 순환이 없는 유효 입력에서 발생하며, 실제 순환을 막는 보호까지 없애야 한다는 뜻은 아니다.

### 표본 수·광원 선택·옵션

- **A08–10** [v4 Independent](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/samplers.cpp#L242)의 기본은 4, [C](../c/src/scene/scene.c)와 [LL](../ll/lib/scene/parser.ll)은 16이다. EXR `samplesPerPixel` 및 명시적 4·16 대조군 모두 확인했다. LL은 `xsamples`, `ysamples`, `jitter`, 명시적 난수화 방식도 같은 파서에서 전달하지 않는다. `2×2`인데 16 spp로 기록됐다. **샘플러 선언 자체를 생략한 경우**는 별개다. 이 경우 다섯 구현 모두 명시적 ZSobol 16 spp와 일치했다.
- **A11–12** [LL Option 처리](../ll/lib/scene/parser.ll)는 `skip_str_pl`로 이동한다. 장면 내 지터 옵션과 CLI는 구별해야 한다. LL이 [regularize를 읽어도](../ll/lib/scene/parser.ll) [BDPT](../ll/lib/integrators/bdpt.ll)·[MLT](../ll/lib/integrators/mlt.ll)의 공용 경로에 일반 [Path](../ll/lib/integrators/path.ll)와 같은 적용이 없다. 도체 roughness 0.004, MLT 8체인·부트스트랩 512·픽셀당 변이 48. 시드 0–3의 BDPT에서 v4는 245–281픽셀이 바뀌고 LL은 항상 0이다. Path·VolPath에서는 LL도 반응한다. MLT의 EXR 표본 수 태그는 v4 미기록, 이 시험의 C 8, LL 48로 달랐다. 이 태그만 보고 실제 변이 횟수를 판정하지 않았다.
- **A13** [v4](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lightsamplers.cpp#L49)는 `exhaustive`를 지원한다. [C](../c/src/scene/scene.c)·[LL](../ll/lib/scene/parser.ll)은 uniform·power 외에는 BVH로 보낸다. 서로 다른 점광원 3개와 발광 메시로 검증했다. LL도 **Uniform과 BVH 자체는 구분**한다. 두 방식이 같았던 무한광 하나+발광 메시 하나의 결과만 보고 무시로 분류하지 않았다.
- **A14** [원본](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lightsamplers.cpp#L86)은 `SampleVisible(.5)`에서 `SafeDiv(Phi, PDF).Average()`를 구하고 합이 0일 때만 전부 1로 둔다. [LL](../ll/lib/core/lights.ll)은 **AliasTable을 만들기 전** 광량 대용값 각각에 `max(power, 1e-4)`를 적용한다. `[1e-6,1e-6,1e-6]` 점광원과 0광원 시험에서 시드 1의 LL 평균은 `7.84443e-9 → 7.89481e-9`였다. 이 차이는 분포·표본의 변화이며 밝기 편향의 증명이 아니다. 검은 대용값이 비검은 텍셀을 가질 수도 있어 **하한만 제거하면 안 된다**. 원본의 실제 광량 산출·표본·역방향 PMF를 함께 대조해야 한다. [BDPT](../ll/lib/integrators/bdpt.ll)·[MLT](../ll/lib/integrators/mlt.ll)도 Power를 만든다.

<a id="numeric"></a>
## 3. 함수와 수치 경계 대조

### B01. C: 비정규수 입력·출력을 0으로 처리

[C 진입점](../c/src/apps/pbrt_main.c)이 호출하는 [스레드 초기화](../c/src/sys/thread.c)는 스레드 수가 1이어도 `MXCSR |= 0x8040`(FTZ + DAZ)을 설정한다. [작업 스레드](../c/src/sys/thread.c)도 같다. 원본 CPU 렌더러에는 이 강제가 없다. C의 실제 `sys_parallel_init(1)` 전후, `volatile` FP32 입력으로 확인했다. 환경에서 기본으로 켜져 있던 기능이 아니다.

| 연산 | 초기화 전 | 초기화 후 |
|---|---:|---:|
| `2⁻¹²⁶ × 0.5` (결과가 비정규수) | `2⁻¹²⁷` | 0 |
| `2⁻¹²⁷ × 2` (입력만 비정규수) | `2⁻¹²⁶` | 0 |

계산 모드 자체의 차이는 확정이지만 일반 장면의 성능 또는 밝기 영향으로 환산하지 않는다.

### B02. C: 유효한 큰 EWA 탐색 영역도 쌍선형 보간으로 대체

[원본 EWA](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/mipmap.cpp#L303)에는 이 면적 제한이 없다. [C](../c/src/core/texture.c)는 타원 **외접 사각형**의 정수 칸 수가 4,096을 초과하면 쌍선형 보간으로 복귀한다. 타원 내부 유효 탭 수나 `maxanisotropy`에 따른 원래 LOD 선택과 별개다.

실제 256² FP32 RGB 텍스처, x=128인 한 열만 1, 나머지 0. `st=(128.5,128.5)/256`, 두 미분 `(d,d)/256`, `(0,1)/256`, repeat, `maxanisotropy=128`([C 장면 인자](../c/src/scene/scene.c)의 기본은 8). LL은 [고정 패키지의 `lml_mipmap_lookup_ewa_f32`](https://github.com/lml-pkg/lml-ext/blob/02cdac40af1ff9572916bd2598efc7d7126488bd/imgproc/mipmap.ll#L4465)를 호출했다. 수평·수직 미분을 직교시킨 별개 시험이 아니다.

| d | v4 | v4o | C# | C | LL |
|---:|---:|---:|---:|---:|---:|
| 24 | 0.041117713 | 0.041117713 | 0.041117713 | 0.041117713 | 0.041117713 |
| 40 | 0.024687104 | 0.024687104 | 0.024687104 | **0.99999994** | 0.024687104 |
| 60 | 0.016479373 | 0.016477667 | 0.016477667 | **0.99999994** | 0.016479373 |
| 19개 미분 중 v4와 반환값 불일치 | — | 3 | 7 | **13** | 1 |

작은 차이는 [v4o의 행별 범위·벡터 합산](../v4o/src/pbrt/util/mipmap.cpp), [C# 필터](../cs/src/Pbrt/Util/MIPMap.cs), LL의 타원식·반올림을 한 단계씩 분리하지 않았다. C의 13개는 d=32 이상인 시험으로, 결과가 모두 사실상 중앙 흰색이었다. 이 설정이 공식 장면에 사용된다는 의미는 아니다.

### B03. v4o·C#: BSSRDF 탐색 반경·유효 반사율 역변환

[원본](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bssrdf.h#L222)은 `SampleSr(0.999f)`를 직접 구해 후보를 거르고 탐색 선분 길이를 계산한다. [v4o](../v4o/src/pbrt/bssrdf.h)와 [C#](../cs/src/Pbrt/Bssrdf.cs)은 가속 표를 만들었으면 `EvalRMax(rho)/sigma_t`를 쓴다. 이 값은 경로의 **탐색 범위**에 들어가며, 원래 구간을 찾기만 하는 가이드와 다르다. [v4o 역변환](../v4o/src/pbrt/bssrdf.h)·[C# 역변환](../cs/src/Pbrt/Bssrdf.cs)도 별도 가속 경로다.

`ComputeBeamDiffusionBSSRDF(g=0, eta=1.33)`, 100×64 표, `i/65536`, `i=1…65535`. 같은 포트가 생성한 **동일한 표**에서 직접 `SampleCatmullRom2D(..., rho, .999f)`와 `EvalRMax`를 비교했다. 역변환은 동일 입력을 `rhoEff`로 사용하여 `InvertCatmullRom`과 `InvertRhoEffFast`를 비교했다. 광학 거리 기준이다.

| 구현 | 반경 불일치 / 65,535 | 최대 반경 상대차 | v4의 직접 평가와 반경 불일치 | 같은 표 역변환 불일치 | 최대 역변환 절대차 |
|---|---:|---:|---:|---:|---:|
| v4o | 61,813 | 4.21697% | 61,812 | 19,132 | 1.2130×10⁻⁵ |
| C# | 62,803 | 4.21530% | 62,823 | 19,013 | 1.2129×10⁻⁵ |

예: `rho=4870/65536`에서 직접 평가 3.674434, v4o 3.829384, C# 3.829322. **이는 이미지 밝기 오차가 4.22%라는 뜻이 아니다.** [v4o 빌드](../v4o/CMakeLists.txt)는 PGO 경로에서 `PBRT_CONSERVATIVE_FP`를 켠다. 그때 `SampleSp`의 반경은 직접 평가로 돌아간다. 이 시험은 해당 플래그가 꺼진 비PGO 빌드다. [C](../c/src/core/bssrdf.c)도 반경은 직접 평가한다.

### B04·B05. 구체 교차와 헤어 I₀

- [v4o 구체](../v4o/src/pbrt/shapes.h)와 [C# 구체](../cs/src/Pbrt/Shapes.cs)는 FP64 빠른 판정 뒤 경계에서 구간법으로 복귀한다. v4는 FP32 구간 연산이 기본이다. 원점 중심 단위구, 변환 없음, `o=((i−128)/128,(j−128)/128,−3)`, `d=(0,0,1)`, `tMax=10`, `i,j=0…255`로 `BasicIntersect`를 호출했다. v4 적중 51,429개. 두 포트 모두 적중/실패 차이는 0이지만 거리 차이는 각각 **18,729개**, 최대 `1.91×10⁻⁶`. `pObj.z` 차이는 v4o 35,036개, C# 35,280개. 이 시험은 일반구의 거리 오차이며 A01의 잘린 구 판정과 별개이다.
- [v4 I₀](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/util/math.h#L793)의 항별 합산을 [v4o](../v4o/src/pbrt/util/math.h)·[C#](../cs/src/Pbrt/Util/Math.cs)은 Horner 방식으로 계산한다. `x=12i/65536`, `i=0…65535`의 스칼라 결과에서 둘 다 37,776개 불일치, 최대 절대차 `0.005859375`. 최종 Hair BSDF 오차나 SIMD 전체 경로를 측정한 값은 아니다.

### B06·B07. 필터 표와 SPPM

- [v4 필터](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/filters.cpp#L135)는 축마다 `int(32×radius)`를 사용한다. [C](../c/src/core/film_camera.c)·[LL](../ll/lib/core/film_camera.ll)은 축별 1–4,096, 총 1,048,576칸 초과 시 양축 각각 최대 256이다. 반경 (32,32)에서는 1,024², (33,33)에서는 원본 1,056² 대신 256². Gaussian σ=3, 8 spp의 원본 대비 MAE는 C `3.69e-6 → 4.58e-5`, LL `6.94e-7 → 4.34e-5`였다. 이 수치에는 필터 이외의 포트 차이도 포함된다. 별도로 음수 가중치의 저표본 상쇄 자체는 v4에도 있다.
- [v4 SPPM](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/integrators.cpp#L3199), [v4o](../v4o/src/pbrt/cpu/integrators.cpp), [C#](../cs/src/Pbrt/Cpu/Integrators.Sppm.cs)은 `NextPrime(nPixels)` 크기 해시 버킷에서 거리 검사를 한다. [C](../c/src/integrators/sppm.c)·[LL](../ll/lib/integrators/sppm.ll)은 다른 해시 구조 외에도 **격자 좌표가 같은 노드만** 허용한다. 충돌 시 중복 누적을 막아 원본 결과와 달라질 수 있다. 또 다중 스레드에서는 광자 순서대로 FP32 기여를 재생한다. 이번 1스레드 면광원 방, 64회·시드 0–3의 평균 RGB 비율은 v4 대비 v4o −0.06190%, C# −0.00161%, C −0.46075%, LL −0.46083%. 이 수치 전체를 해시 탓으로 돌릴 수는 없다. [이전 별도 대조](PRECISION.md#p1-parity)에서는 원본 격리판의 셀 일치 조건 하나로 약 −0.40%가 변했다. **셀 조건만 삭제해도 원본과 해시가 달라** 원본을 재현하려면 표 크기·해시·삽입·방문 순서도 함께 맞춰야 한다.

<a id="static"></a>
## 4. 정적 감사: 추가 보정, 제한, 수식·자료구조 차이

아래는 소스에서 실행 조건을 확인한 항목이다. 위의 A/B와 연결되는 경우도 있지만 **각 행을 독립적인 새 버그로 집계하지 않는다**. 호출 여부·입력 범위·대조군이 다른 경우까지 이미지 영향이 입증된 것으로 읽지 않는다.

### 선택 확률·경로 생존·표본 범위

| ID | 대상과 근거 | 원본과 다른 동작 / 확인할 경계 |
|---|---|---|
| C01 | [v4o](../v4o/src/pbrt/lightsamplers.h), [C#](../cs/src/Pbrt/LightSamplers.cs), [C](../c/src/geo/lights.c), [LL](../ll/lib/core/lights.ll) | [v4 광원 중요도](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/lightsamplers.h#L150)의 `max(거리², 대각선 길이/2)` 다음에 별도 보호. v4o·C#·[C 스칼라](../c/src/geo/lights.c)는 0인 경우 등에 `1e-12` 대입. C·LL 두 자식 동시 평가에서는 **작은 양수도** `1e-12` 이상으로 올림. 최소 거리와 일치점 시험을 구별할 것. |
| C02 | [LL 발광 메시](../ll/lib/scene/parser.ll), [표본](../ll/lib/core/lights.ll), [조건부 재사용](../ll/lib/core/lights.ll) | v4와 [C](../c/src/scene/scene.c)의 삼각형별 광원 대신, LL은 메시 광원 안에서 면적 비례로 삼각형을 고른다. 표면의 입체각 표본을 맞춰도 BVH 잎·선택 구간·광원 수·역방향 PMF와 비용은 다를 수 있다. |
| C03 | [LL 분석 곡면 방출](../ll/lib/integrators/bdpt.ll), [직접 연결](../ll/lib/integrators/bdpt.ll) | 삼각형 방출은 위치 오차를 전달하지만 일부 경로에는 `make_pos_err=(abs(p)+1)×1e-4`가 남아 있다. `Point3fi`와 형상별 오차 전파를 대신한다. 각 경로의 후속 광선과 유효 구간을 확인해야 한다. |
| C04 | [C 곡면 광원](../c/src/geo/lights.c), [LL 곡면 광원](../ll/lib/core/lights.ll) | C의 구·디스크 광원 경로에도 `2π−1e-4`가 등장한다. A01의 기하 경계와 별도이다. LL의 패치 면적 분포 등은 [기존 구현 메모](OPTIMIZATIONS.md#geometry-and-light-sampling) 참조. 동일 기하라도 원본의 방향별 중요도 표본과 같다는 보장은 없다. |
| C05 | [LL BDPT](../ll/lib/integrators/bdpt.ll), [MLT](../ll/lib/integrators/mlt.ll), [기본 표본 인덱스](../ll/lib/integrators/mlt.ll) | `maxdepth`를 각각 60, 30으로 제한하고 MLT에는 인덱스 상한 1,048,576이 있다. v4의 BDPT 시각화 모드만의 깊이 5 제한과 별개다. 일반 VolPath에 이 60/30 상한을 적용한 것은 아니다. |
| C06 | [C Path 계열](../c/src/integrators/path.c), [BDPT](../c/src/integrators/bdpt.c), [LL Wavefront](../ll/lib/integrators/wavefront.ll) | C의 일부 경계 통과 루프는 1,024회 보호, LL의 타일 Wavefront는 `max_depth+128` 반복 예산이다. v4가 산란 깊이와 구분하는 빈 경계가 연속된 장면에서 조기 종료 여부를 확인할 것. |
| C07 | [LL SSS](../ll/lib/core/bssrdf.ll), [C SSS](../c/src/geo/bvh.c) | [v4](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/cpu/integrators.cpp#L1238)는 다음 교차가 없어질 때까지 가중 저장소 표본화. LL은 64회, 잔여 길이 `>1e-6` 및 `1e-7` 여유 적용. C는 소량 후보를 일괄 선택하고 넘치면 저장소 방식으로 전환한다. 진행이 멎으면 `1e-5×선분 길이`만큼 이동한다. C의 일괄 저장 용량을 전체 후보 상한으로 오해하지 말 것. |
| C08 | [C Alias](../c/src/core/sampling.c), [LL Alias](../ll/lib/math/sampling.ll) | 합을 FP32에 담을 수 없을 때 FP64 합을 유지하는 보호 분기. 정상 입력에서 Alias 결과 일치와 극단 입력 일치는 별개이다. A14의 개별 광원 가중치 하한과도 다르다. |
| C09 | [C 매질](../c/src/geo/media.c), [중도 종료](../c/src/geo/media.c) | `dt`·계수의 비양수/비유한값과 첫 파장 `T_maj[0]`의 0·NaN을 처리한다. [v4의 추적 루프](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/media.h#L760) 및 호출측 확률 검사와 시점이 다르다. 언더플로 시 콜백·난수 소비를 비교해야 한다. |
| C10 | [LL 원근 카메라](../ll/lib/integrators/bdpt.ll) | `cos_t ≤ 1e-6` 선검사. v4 카메라의 `cosTotalWidth` 및 필름 `SampleBounds` 적용과 판정 순서가 다르다. 대부분의 시야에서는 후속 화면 밖 검사와 중복될 수 있다. |

### 수학·분광·재질·정밀도

| ID | 대상과 근거 | 원본과 다른 동작 / 확인할 경계 |
|---|---|---|
| C11 | [C 코팅](../c/src/core/bxdf.c), [LL 코팅](../ll/lib/core/bxdf.ll) | [v4 `Tr`](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/bxdfs.h#L888), [v4o](../v4o/src/pbrt/bxdfs.h), [C#](../cs/src/Pbrt/Bxdfs.cs)는 `FastExp`, C·LL은 `c_expf`·`lml_expf`. LL에는 `abs(wz) ≤ FLT_MIN` 처리도 있다. 아주 얇은 `dz`를 먼저 검사하는 것은 원본에도 있다. |
| C12 | [C 헤어](../c/src/core/bxdf.c), [LL 헤어](../ll/lib/core/bxdf.ll), [v4o](../v4o/src/pbrt/bxdfs.h), [C#](../cs/src/Pbrt/Bxdfs.cs) | 종방향 4로브의 묶음·계수 사전 계산. v4의 `FastExp`와 달리 C·LL은 `c_exp4f`·`lml_exp4f`. [C](../c/src/core/bxdf.c)는 폭 `v`·`s` 하한 `1e-6`, [LL](../ll/lib/core/bxdf.ll)은 양수 `v`에 `[1e-5,100]` 등 추가 보호. B05의 스칼라 검산만으로 벡터 경로를 승인할 수 없다. |
| C13 | [C Fresnel](../c/src/core/bxdf.c), [측정 BRDF](../c/src/core/bxdf.c) | 복소 나눗셈의 제곱 분모와 측정 BRDF 일부 분모에 `1e-30` 하한. `4σcosθ` 보호와 v4 자체의 `u` 야코비안 `1e-6` 하한을 구별한다. |
| C14 | [v4o](../v4o/src/pbrt/materials.h), [C#](../cs/src/Pbrt/Materials.cs), [C](../c/src/scene/material.c), [LL](../ll/lib/core/bxdf.ll) | [v4](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/materials.h#L292)의 두 재질 객체를 포함한 해시 대신 쌍 키·재질 ID 등을 쓴다. 혼합비가 같아도 어느 표면에서 어떤 재질이 선택되는지는 다를 수 있다. 주소 의존성 때문에 원본의 반복 안정성도 먼저 측정해야 한다. |
| C15 | [v4o 변위 메시](../v4o/src/pbrt/util/mesh.cpp), [C#](../cs/src/Pbrt/Util/Mesh.cs) | v4o 비보수 모드의 대형 메시에서 원자적 법선 합산 순서가 바뀔 수 있다. C#은 정점별 분할도 사용한다. 정점별 덧셈 순서가 같은 경우까지 비결정적이라고 단정하지 않는다. |
| C16 | [LL IR](../ll/lib/math/scattering.ll), [BVH](../ll/lib/core/bvh.ll), [매질](../ll/lib/core/media.ll) | 본체의 명시적 FP 연산/호출에서 `contract` 1,197회, `nsz` 1,199회, `nnan` 4회가 검색됐다(한 명령에 중복 가능). 곱·합 결합 허용, 부호 있는 영 무시, NaN 없음 가정이다. `%ninf` 같은 SSA 이름은 제외. 실제 결합 수나 잘못된 결과 수가 아니다. |
| C17 | [C 빌드](../c/Makefile), [v4o 빌드](../v4o/CMakeLists.txt), [C# 빌드](../cs/Directory.Build.props), [LL 빌드](../ll/lml.json) | C의 `-fno-math-errno`, `-fno-trapping-math`는 전역 fast-math와 다르다. v4o는 컴파일러·LTO·PGO·보수 모드에 따라 contraction과 커널 선택이 바뀐다. C#의 JIT·SIMD, C·LL의 독립 수학 라이브러리도 마지막 비트에 영향을 준다. 비교 전 컴파일러와 실제 활성 모드를 고정할 것. |

<a id="engineering"></a>
## 5. 유지 후보와 오탐 구별

| 계열 | v4와 다른 최적화 | 분류 / 보존 확인사항 |
|---|---|---|
| 가속 구조 | [v4o](../v4o/src/pbrt/cpu/aggregates.cpp)·[C#](../cs/src/Pbrt/Cpu/MBVH8.cs)·[C](../c/src/geo/bvh.c)·[LL](../ll/lib/core/bvh.ll)의 넓은 노드·압축 경계, SIMD 삼각형 묶음, 전용 곡선·알파 경로 | 단순한 자료구조 차이일 수도 있다. 경계가 바깥으로 반올림되는지, 누락·동거리 우선순위·알파 난수가 유지되는지 분리 검증한다. 포트별 적용 범위는 다르다. |
| 메시 메모리 | Vertex Drop, SoA, 삼각형 전용 자료, 정점 원본 해제 | 모두 원본 정점이 필요 없는 시점의 소유권 최적화가 목표. 변위·발광·인스턴스·보조 출력에서 정점 손실이 없어야 한다. [기존 비교](OPTIMIZATIONS.md#render-time-mesh-compaction). |
| 매질 | [v4o](../v4o/src/pbrt/media.h)·[C#](../cs/src/Pbrt/Media.cs)·[C](../c/src/geo/media.c)·[LL](../ll/lib/core/media.ll)의 무채색·빈 셀·NanoVDB 경로, 전용 DDA | `T_maj/T_maj[0]` 소거, 접근자 캐시, 벡터화는 조건부 검증 대상. 0·언더플로·격자 모서리 동시 통과·난수 횟수. NanoVDB 64³ 자체는 v4에도 있다. |
| 표면·진공 | [C# 매질 없는 VolPath](../cs/src/Pbrt/Cpu/Integrators.cs), C의 진공 구간 생략, LL 준비된 BSDF | 검증 조건은 **VolPath 유지**, MIS·룰렛·가중치 보존이다. 과거 C의 전체 Path 대체는 이미 제거됐다. 이번 입력의 LL `regularize` 차이를 VolPath 전부로 확장하지 않는다. |
| 텍스처·표·코덱 | C·LL의 원시 이미지 공유, 축소 레벨 캐시, 가이드 인덱스, [v4o PNG](../v4o/src/ext/lodepng/lodepng.cpp) SIMD, EXR ZIP | 검색 후보만 줄이는 가이드와 값을 보간하는 B03은 다르다. 코덱·압축·패킹은 디코딩한 값과 채널 형식을 대조한다. |
| 작업 배치 | 타일, 작업 큐, 병렬 파싱/로드, 버퍼·할당기, 선택적 패킷, 정적/동적 PGO | 스케줄·메모리·실행 비용 최적화와 수식 변경을 구별한다. 원자 누적 순서와 PGO의 별도 수치 커널 전환은 추가 검사 대상이다. |

**원본에도 있는 예:** FP16 양의 최대값 65,504 클램프([C](../c/src/core/film_camera.c), [LL](../ll/lib/scene/scene.ll), [C#](../cs/src/Pbrt/Film.cs)), 퇴화 UV·구체 극점 처리, GGX의 `cos⁴θ < 1e-16`, 최소 거칠기, 완전 반사율 입력의 `.9999` 제한, 삼각형의 면적/입체각 전환, `OneMinusEpsilon`, 필름·광원 기여분 FP64 누적, Lanczos의 음수 가중치 자체는 포트 전용 보정으로 분류하지 않았다. 입력 범위 검사·정수 오버플로·할당 실패·무한 루프 방지까지 통째로 제거하는 것은 원본 호환성 확보 방법이 아니다.

<a id="scenes"></a>
## 6. 공식 19개 입력의 정적 사전 점검

[실행기 목록](../tools/bench.py)의 장면 언어 파일 68회(고유 66개)를 `Include`·`Import`·gzip까지 따라가 주석을 제외한 선언을 읽었다. 장면 언어 참조 누락은 없었다. **공식 렌더링을 돌리지 않았으며** 텍스처·PLY·볼륨 파일 본문의 검증이나 실제 경로 방문 횟수 집계는 아니다. 선언에는 사용하지 않는 이름도 포함된다. 예를 들어 `kroken`의 두께 텍스처가 있는 `Metal - Mokaxx`와 실제 메시의 `Metal - Moka`는 다르다.

전역 [시드 0](../tools/bench.py), [명시적 spp](../tools/bench.py) 조건. `V`는 VolPath, `B`는 BDPT, `*`는 [기본값](https://github.com/csjune/pbrt-v4/blob/5345b6198f5a96432e00ef7a10296702a18725b5/src/pbrt/scene.cpp#L93). `H`=Halton, `Z`=ZSobol, `S`=Sobol. 코팅 수는 `coateddiffuse` + `coatedconductor` 선언 수로, 물체 수나 화면 점유율이 아니다.

| 장면 | 적분기 | 샘플러·spp | 코팅 수 | 비교 전 우선 확인할 경로 |
|---|---|---|---:|---|
| pavilion-day | V* | H 32 | 27 | 코팅, measured, 경로별 난수 |
| pavilion-night | B | H 16 | 27 | 코팅, 면광원 3개 선언, Power·MIS와 방출 위치 |
| bistro | V* | Z 8 | 126 | 코팅, 면광원 102개 선언, 텍스처 |
| bmw-m6 | V | H 64 | 13 | 혼합 해시, 코팅, `regularize=true` (A12의 BDPT/MLT와 다름) |
| bunny-cloud | V | H 16 | 1 | NanoVDB·코팅 |
| bunny-fur | V | H 8 | 0 | Hair·곡선 |
| disney-cloud | V | S 8 | 0 | NanoVDB·방향광·무한광, VolPath 깊이 100 |
| explosion | V | Z* 32 | 1 | NanoVDB·발광·코팅 |
| ganesha | V* | H 64 | 1 | 면광원·비등방 코팅·Gaussian |
| hair | V | H 2 | 0 | Hair·곡선, 깊이 50 |
| head | V | H 128 | 0 | SSS 반경·역변환·탐색 후보 |
| kroken | V | Z* 4 | 42 | 균질 매질·혼합 재질·코팅·면광원 |
| landscape | V* | H 2 | 328 | 코팅·이미지 텍스처 |
| sanmiguel | V | H 16 | 22 | 코팅·면광원·텍스처 |
| sportscar | V* | H 32 | 20 | measured·코팅·면광원 |
| sssdragon | V* | H 16 | 1 | SSS 반경·역변환·탐색 후보·코팅 |
| transparent-machines | V | H 16 | 0 | 유리·룰렛, VolPath 깊이 256 (C05 상한 아님) |
| villa | V | H 32 | 44 | 코팅·절차 텍스처·혼합 텍스처 |
| zero-day | V* | H 16 | 123 | 면광원 283개 선언·코팅 |

- VolPath 18개, BDPT 1개. 코팅 선언 14개 장면, 표면하 산란 2개, Hair 2개, NanoVDB 3개. 누적 노출 횟수로 성능 기여도를 추정하지 않는다.
- 표면하 산란이 선언된 두 장면은 **VolPath**라 A02의 일반 Path 차이를 직접 적용할 수 없다. 대신 B03·C07을 검사한다. 코팅 선언에서 `g`, `maxdepth`, `nsamples`의 명시적 재설정은 관찰되지 않았다. 그 옵션이 빠져도 구현의 기본 난수·감쇠·표본화는 별도다.
- Independent/Stratified, 명시적 난수화 변경, `Option` 지터 시험, SPPM, MLT, 일반 Path, Exhaustive, Wavefront 모드는 이 19개 기본 실행에 지정되지 않는다. 이름 있는 텍스처 연결의 관찰 최대 깊이는 3이었다. C의 비정규수 모드는 장면과 무관하게 설정되나 실제로 해당 수가 출현했는지는 별개다.
- A01의 좁은 틈, B02의 높은 이방성·큰 미분, B06의 넓은 반경은 의도적 스트레스 시험이다. 공식 입력의 오차나 과거 측정치의 몇 %를 설명한다고 주장할 수 없다.

<a id="order"></a>
## 7. 벤치마크 전에 권장하는 순서

1. **재현 가능하게 맞출 수 있는 것부터**: 요청한 옵션·spp·깊이가 실제 값과 같은지 확인한다. A01–02, A05–13, B01–02, B06처럼 판별 기준이 분명한 차이를 회귀로 고정한다. 지원하지 못하는 입력은 몰래 대체하지 말고 명시적으로 거부하는 편이 비교에 안전하다.
2. **실제 입력이 많이 지나는 경로**: 코팅 해시·감쇠·산란 표본, 면광원 단위와 Power의 원본 가중치·PMF, SSS 직접 평가와 후보 선택, Hair·NanoVDB 순으로 같은 입력의 중간값을 대조한다. v4o의 보수 모드만으로 네 포트가 동일해지는 것은 아니다.
3. **원본의 특성까지 필요한 경우**: SPPM처럼 원본 자체에 중복 기여 가능성이 있는 경우에는 기준판 동작과 의도적 방어 구현을 명시적으로 구분한다. 원본과 다른 결과를 더 낫다는 이유로 동일 조건이라고 보고하지 않는다.
4. **성능 전용 최적화는 분리**: 같은 조건의 비PGO 판에서 고정 광선·난수별 중간값, 전체 이미지와 모든 채널의 유한성, 반복 및 다중 시드 수렴을 검증한다. 그 뒤에만 별도 승인된 성능 절차로 넘어간다. 이 감사에서는 렌더러·테스트·빌드 옵션·의존성·공식 측정 기록을 변경하지 않았다.
