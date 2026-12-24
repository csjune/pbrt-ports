# VolPath 매질 경로: 표면·균질·격자·NanoVDB 검산

[코팅·분광표·야간 BDPT 수정](V4_PARITY_COATING.md) · [검사 색인](V4_PARITY_TESTS.md) · [삼각형 면광원](V4_PARITY_TRIANGLES.md) · [직전 표본·매질 검산](V4_PARITY_SAMPLING.md) · [장면 생성·원본 대조](../tools/check_path_parity.py)

> 후속 검산: [코팅·분광표·야간 BDPT 수정](V4_PARITY_COATING.md)으로 아래 당시 미해결 코팅 7건(`cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, `cc_flat`)까지 네 포트 모두 통과해 자체 경로 대조 48/48을 달성했다. 아래 수치는 `7138c14` 판의 기록이다.

**결과:** 이전에 네 포트 모두 실패한 매질 경로 5건(`fog_surface`, `homogeneous`, `grid_point`, `grid`, 외부 `nanovdb`)이 네 포트 모두 통과했다. 원본 v4 `5345b61`은 수정하지 않았다. 직전판 `a09774e`와 수정판 `7138c14`(외부 패키지 `lml-ext` `c80292a`)를 같은 CPU FP32·비PGO 설정에서 비교했다. 공식 성능 측정이나 전체 해상도 19장면 검사가 아니다.

## 최초 분기와 수정

1. **표면 반사와 균질 방 (`fog_surface`, `homogeneous`).** 점광원·균질 안개에 거친 도체 표면(`fog_surface`, 깊이 2)을 더했을 때 `SurfaceInteraction`의 `wo` 정규화, `Reflect`, GGX `Sample_wm`의 반올림 순서가 원본 CPU와 달랐다. 반사 방향의 마지막 비트가 바뀌면 다음 매질 충돌점과 그림자 난수열이 갈라진다. 네 포트 모두 표면 `wo`·법선의 `y`-우선 FMA 정규화, `Reflect`의 FMA 반사식, `Sample_wm`의 반구 스트레칭·FMA 순서를 맞췄다.
2. **균일 격자와 역변환 광선 (`grid_point`, `grid`).**
   - `Transform::ApplyInverse(Ray, Float *tMax)`의 `Point3fi` 원점 오차와 `y`-우선 FMA 방향 변환을 맞췄다. 원점이 정확히 `(0, 0, 0)`인 광선에서 불필요한 오차가 끼어들면 `tMax`와 첫 격자 진입점이 밀린다.
   - `DDAMajorantIterator`의 셀 경계 교차 거리를 역수 곱 대신 직접 나눗셈으로 맞추고, 길이 0인 경계 세그먼트에서도 원본 `SampleT_maj`와 똑같이 지수 거리와 난수 1개를 소비하게 했다.
   - `SampledGrid` 삼선형 보간을 `(1 - t) * a + t * b` 순서로 통일하고, LL 파서의 `RenderFromObject` 행렬 재역변환과 이차곡면 `wo` 정규화를 원본과 맞췄다.
3. **NanoVDB·원판·환경맵·무한 광원 (`nanovdb`, 축소판 `bunny-cloud` 24×16, 128 spp, `maxdepth 8`).**
   - **NanoVDB 삼선형 보간과 majorant 격자:** 원본 NanoVDB의 `Z → Y → X` FMA 삼선형 보간 순서(C# `SampleTrilinearExact`, C `nanovdb.c`, `lml-ext` `c80292a`에서 `contract nsz` 제거)를 통일했다. C·LL의 majorant 격자 생성을 원본 `NanoVDB::Map::applyInverseMapF(Vec3R)`(double 뺄셈·z-곱 후 float FMA)와 `int(i0 - 1) .. int(i1 + 1)` 범위로 맞췄다.
   - **단축 경로 제거:** v4o·C#·C·LL에서 `NanoVDBMedium::SampleT_maj`의 무채색(`FastExp` 생략) 및 아핀 인덱스 광선 단축 경로를 제거해, 매 이벤트마다 원본처럼 `FastExp`, `renderFromMedium.ApplyInverse(ray(t))`, `worldToIndexF`를 정확히 평가하게 했다.
   - **원판·EqualArea·벡터 변환·삼각형:** `Disk::BasicIntersect` FMA 충돌점, `EqualAreaSquareToSphere`의 `FMA(-r, r, 1/2)`와 `(cosPhi * r) * rad`, `Transform::Apply/ApplyInverse(Vector3f)`의 `y`-우선 FMA, C# `Triangle::InteractionFromVertices`의 `y`-우선 법선·`wo` 정규화를 맞췄다.
   - **무한 광원 끝점 FMA:** 원본 GCC는 `DistantLight`·`UniformInfiniteLight`·`ImageInfiniteLight`·`PortalImageInfiniteLight`의 `SampleLi`에서 `pLight = ctx.p() + wi * (2 * sceneRadius)`를 `FMA(wi, 2 * sceneRadius, ctx.p())`로 융합한다. Clang·C#·C·LL은 비융합으로 반올림되어 1 ULP 차이로 `VolPathIntegrator::SampleLd`의 그림자 `RNG(Hash(lightRay.o), Hash(lightRay.d))` 시드가 갈라졌다. 네 포트 모두 명시적 FMA로 통일했다.
   - **C·LL 환경맵과 C 볼륨 그림자·디스크 오차:** C·LL `ImageInfiniteLight`의 픽셀 평균(`/ 3.0f`)과 비정규화 `wi`를 맞췄다. C에서는 `volpath_sample_ld`가 정규화된 방향 대신 원본처럼 `SpawnRayTo`의 비정규화 방향과 `1 - ShadowEpsilon`을 그대로 쓰도록 고쳤고, `pbrt_disk_intersect`·`cylinder_si_from_hit`에 `Point3fi` 외향 반올림(`round_hit_bounds`)을 추가했으며, `|x| <= 2*pi` 구간의 `c_fast_sincosf`에 Arm `optimized-routines`(MIT) 다항식을 적용해 glibc `sincosf` 및 LL과 비트 일치시켰다.

핵심 구현: [v4o 매질](../v4o/src/pbrt/media.h)·[광원](../v4o/src/pbrt/lights.h)·[도형](../v4o/src/pbrt/shapes.h)·[수학](../v4o/src/pbrt/util/math.cpp)·[변환](../v4o/src/pbrt/util/transform.h)·[산란](../v4o/src/pbrt/util/scattering.h), [C# 매질](../cs/src/Pbrt/Media.cs)·[NanoVDB](../cs/src/Pbrt/Util/NanoVDB.cs)·[광원](../cs/src/Pbrt/Lights.cs)·[도형](../cs/src/Pbrt/Shapes.cs)·[변환](../cs/src/Pbrt/Util/Transform.cs)·[산란](../cs/src/Pbrt/Util/Scattering.cs), [C 매질](../c/src/geo/media.c)·[NanoVDB](../c/src/codec/nanovdb.c)·[광원](../c/src/geo/lights.c)·[도형](../c/src/geo/shapes.c)·[경로](../c/src/integrators/path.c)·[수학](../c/src/sys/math.h), [LL 매질](../ll/lib/core/media.ll)·[광원](../ll/lib/core/lights.ll)·[VolPath](../ll/lib/integrators/volpath.ll)·[Wavefront](../ll/lib/integrators/wavefront.ll)·[선형대수](../ll/lib/math/linalg_shims.ll) 및 `lml-ext` `c80292a`.

## 같은 입력으로 다시 비교한 결과

기준 환경은 24×16, 1스레드, 선형 RGB FP32 PFM 디코딩 MAE다. 기존 진단 기준 `MAE ≤ 1e-5`는 유지했다. `nanovdb`는 외부 `bunny-cloud` 축소판(24×16, 128 spp, `maxdepth 8`), 나머지 자체 생성 장면은 32 spp(시드 0)와 128 spp(시드 0∼3)를 측정했다.

### 시드 0 (자체 장면 32 spp, `nanovdb` 128 spp): 이전판(`a09774e`) → 수정판(`7138c14`)

| 장면 | v4o | C# | C | LL |
|---|---:|---:|---:|---:|
| `fog_surface` | 0.000337459 → 5.27992e-9 | 0.000359228 → 9.77444e-9 | 0.000364034 → 3.49408e-8 | 0.000367012 → 3.65601e-8 |
| `homogeneous` | 0.000909613 → 1.30211e-8 | 0.00250760 → 2.29427e-8 | 0.00187286 → 9.87218e-8 | 0.00208320 → 1.03568e-7 |
| `grid_point` | 0.00679008 → 2.48484e-9 | 0.00190615 → 4.14447e-9 | 0.00545379 → 1.50557e-8 | 0.00681895 → 1.57621e-8 |
| `grid` | 0.0362944 → 2.53591e-8 | 0.0137231 → 4.56251e-8 | 0.0413026 → 1.64825e-7 | 0.0431888 → 1.78293e-7 |
| `nanovdb` (128 spp) | 0.00792386 → 1.30255e-6 | 0.0100499 → 8.53803e-7 | 0.0167484 → 5.51317e-7 | 0.0151718 → 1.35043e-6 |
| `fog_point` 대조군 | 2.44907e-9 | 4.27766e-9 | 1.55078e-8 | 1.64726e-8 |
| `fog_area` 대조군 | 6.10008e-9 | 1.01031e-8 | 3.53717e-8 | 4.14046e-8 |

### 128 spp, 시드 0∼3: 4시드 평균 영상 사이의 MAE (괄호는 단일 시드 최대 MAE)

| 장면 | v4o | C# | C | LL |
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

- 매질·대조군 13개 장면 × 4시드 × 5개 바이너리(원본 포함) = **260장(299,520개 FP32 채널값)** 에서 NaN·Inf **0개**. 포트별 개별 시드 대조 **208/208** 통과, 전체 단일 시드 최대 MAE `1.64492e-6`.
- [자체 생성 경로 대조](../tools/check_path_parity.py) 전체 48건(32 spp, 시드 0)은 네 포트 모두 **41/48 통과**. 남은 7건은 매질과 별개인 코팅 재질 경로(`cc`, `cd`, `ccmd`, `cdmd`, `cc_front`, `cc_direct`, `cc_flat`)뿐이다.
- 최종 영상이 원본과 비트 일치한다거나 모든 전체 해상도·야간 BDPT·코팅 장면까지 동등하다는 뜻은 아니다.

## 회귀 검사와 재현

| 실패를 확인한 테스트 커밋 | 후속 수정 커밋 | 검증 대상 |
|---|---|---|
| `cadcb6c` | `b644257` | 거친 도체 `Sample_wm`·`Reflect`·표면 `wo` 정규화 (`fog_surface`, `homogeneous`) |
| `848e2bc` | `2f5afdf` | `ApplyInverse(Ray, tMax)` 원점 오차·경계 DDA·삼선형 보간 (`grid_point`, `grid`) |
| `e535fce` (`lml-ext` `a604861`) | `7138c14` (`lml-ext` `c80292a`) | Disk FMA·EqualArea FMA·벡터 변환·`ImageInfiniteLight`·무한 광원 `pLight` FMA·NanoVDB 삼선형/majorant·C 볼륨 그림자/sincosf/원판 오차 (`nanovdb`) |

전체 단위·공용 회귀 집계(`7138c14` 기준, 비PGO):
- 단위 검사: v4o **503/503**, C# FP32 **601/601**, C# FP64 **535 통과·15 건너뜀**, C **153/153**, LL **179/179**(lint 75파일 0오류·패키지 검사·Zero-CRT `make PGO=0` 통과), `lml-ext` **114/114**(lint 45파일 0오류), Python 검사 도구 **8/8** 통과.
- [공용 CLI 검사](../tools/check_parity_cli.py): 네 포트 모두 **104/104** 통과.

검증에 사용한 비PGO 실행 파일 SHA-256:
- 원본 `v4` (`5345b61`): `a80ddcaa586bc1ad82c5af6b94d25919e083c4f986ff45d47384f2336f30badf`
- `v4o`: `18bc0c7b23c7499570d2d9256fb3e129ed0eec75b4c1c3741a75ad6f47d5a23e`
- `cs`: `Pbrt.Cmd` `a1bf1aa88587a146746b6240875758e1cea79f09448d7610b5fe1a08d1b4b04f`, `Pbrt.dll` `5dada7b68bc9461e0aec84f456d251b07c6ef3c296c5898fac36af3dfea8cd0d`
- `c`: `8eabad456ec4563658cb06d485f704753d30491ea8e936266ce7a0db6434381c`
- `ll`: `4e9719e10fc38d0fc5f3d0da4a4d8601c2e3b58156848dfa9488e30f284949e9`

```sh
# PORT: 해당 비PGO 포트 실행 파일. REF: 수정하지 않은 CPU v4 실행 파일.
# SCENES: 로컬 pbrt-v4-scenes 사본 경로.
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
