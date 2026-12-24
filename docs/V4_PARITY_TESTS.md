# CPU 포트 오류별 회귀 검사

[코팅·분광표·야간 BDPT·엄격 대조 수정](V4_PARITY_COATING.md) · [매질 경로 수정](V4_PARITY_MEDIA.md) · [삼각형 면광원](V4_PARITY_TRIANGLES.md) · [표본·매질 수정 결과와 잔여 실패](V4_PARITY_SAMPLING.md) · [최초 감사](V4_PARITY_AUDIT.md) · [수정 이력](V4_PARITY_RESULTS.md) · [후속 수정](V4_PARITY_FOLLOWUP.md) · [경로 추적](V4_PARITY_PATHS.md)

단위 검사는 함수에 같은 입력을 직접 넣는다. 파서 설정, 난수 소비 순서, 매질 경계, 반복성 등 한 함수로 판정할 수 없는 오류는 작은 장면을 실제 실행 파일에 넘기는 테스트로 보완한다. 서로 다른 CPU 컴파일러와 수학 라이브러리의 결과까지 자동으로 같다는 뜻은 아니다.

## 재현 방법

저장소 루트에서 Python 3.10 이상과 비PGO CPU 실행 파일을 사용한다. `PORT`와 `REF`는 서로 다른 실행 파일이며 `REF`는 수정하지 않은 v4다. 공용 검사는 명시한 외부 장면 외에 개인 측정 데이터나 네트워크를 요구하지 않는다.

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

- [157개 입력 생성기](../tools/parity_cases.py)와 [공용 검사](../tools/check_parity_cli.py): 기본 104건은 87개 설정 대조, 독립 입력 16개, 절단면 검정 검증이다. 전부 FP32 PFM을 디코딩하고 크기와 유한값을 확인한다. 검은 영상은 명시한 절단면 두 장만 허용한다. `--strict`는 원본 대비 변경 픽셀 수까지 비교하고 157개 영상 각각의 RGB 수치 일치도 별도로 검사한다. 한 쌍의 변화 여부가 맞아도 수치 검사는 실패할 수 있다.
- [경로 대조](../tools/check_path_parity.py): 자체 생성 48건, 외부 3건은 `--scenes` 지정 시 추가. 기본 시드 0, 1스레드. `--seeds N`은 0에서 N−1까지의 평균 이미지끼리 비교한다. 표면 기본 32 spp, SPPM은 격자별 고정 예산, MLT는 별도 돌연변이 예산, 외부 야간 160×85·구름 24×16은 128 spp다. `--case`는 반복 지정 가능하다.
- 경로 대조 MAE `1e-5`는 표본 경로 차이를 찾는 진단 기준이다. 통계적 에너지 편향의 유무를 판정하는 기준이 아니다. `repeat`는 새 프로세스 간 **같은 포트**의 RGB를 비교한다. 원본의 혼합 재질 키는 객체 주소를 포함하므로 해당 장면은 반복 검사만 한다.
- 엄격 대조와 경로 대조는 **미해결 차이를 그대로 실패로 보고**한다. 실패를 `skip`·`xfail`로 숨기지 않는다. 일반 포트 CI에는 외부 원본 실행 파일이 필요 없는 104건만 연결한다. 실패가 발생하면 `FAIL`(검증값 불일치)과 `ERROR`(실행·파일·형식 오류)를 구분한다.

분광표 비교 명령은 **같은 색공간**의 원본 `rgb2spec_opt` C++ 출력과 포트의 C++ 또는 리틀엔디언 바이너리 출력을 사용한다. 표 생성 단계의 차이는 조회식과 별도이며 하나라도 다르면 종료 코드 1이다.

## 표본과 매질의 분기 검사

| 재현 지점 | 입력과 대조군 | 직접 검사 / 장면 |
|---|---|---|
| 분광표 좌표와 밀도 | 채널 동률·격자점·방사 색 정규화, 캐시와 즉석 평가, 365·410·608·710 nm | [v4o](../v4o/src/pbrt/util/color_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/ColorTests.cs), [C](../c/tests/test_media_lights.c), [LL](../ll/tests/test_math.ll), [표 파일](../tools/check_rgb_tables.py) |
| 파장과 거리 표본 | 가시광 파장·PDF의 반올림, `u=1`의 지수 거리, 생존 확률 꼬리 | [C 광학](../c/tests/test_core_optics.c), [C 매질](../c/tests/test_media_lights.c), [LL](../ll/tests/test_math.ll) 및 `lml-ext/tests/test_sample_geometry.ll` |
| 위상 함수 | 기울어진 좌표계, 등방·비등방·클램프 경계, 표본 방향과 PDF | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll) |
| 매질 추적 | 첫 충돌과 두 번째 충돌, 매질 없는 표면과 흡수 전용 대조 | [v4o](../v4o/src/pbrt/media_test.cpp), [C#](../cs/tests/Pbrt.Tests/MediaTests.cs), [C](../c/tests/test_media_lights.c), [LL](../ll/tests/test_parity_fixes.ll), `fog_point*`, `fog_neutral*`, `fog_clear`, `fog_absorption` |
| [삼각형 면광원](V4_PARITY_TRIANGLES.md) | 구면 좌표·코사인 가중치·법선·위치 오차·그림자 시드·면적 전환 | [v4o 표본](../v4o/src/pbrt/util/sampling_test.cpp)·[도형](../v4o/src/pbrt/shapes_test.cpp)·[광원](../v4o/src/pbrt/lights_test.cpp), [C# 표본](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs)·[도형](../cs/tests/Pbrt.Tests/ShapesTests.cs), [C](../c/tests/test_media_lights.c), [LL 표본](../ll/tests/test_core.ll)·[VolPath](../ll/tests/test_phase5.ll), `fog_tri_single`, `fog_tri_pair`, `fog_area`, `fog_point` |
| [표면·격자·NanoVDB 매질](V4_PARITY_MEDIA.md) | 거친 도체 반사·표면 `wo`, `ApplyInverse(Ray)` 오차·경계 DDA, 원판·EqualArea·무한 광원 `pLight` FMA·NanoVDB 삼선형/majorant | [v4o BSDF](../v4o/src/pbrt/bsdfs_test.cpp)·[매질](../v4o/src/pbrt/media_test.cpp), [C# BSDF](../cs/tests/Pbrt.Tests/BsdfsTests.cs)·[매질](../cs/tests/Pbrt.Tests/MediaTests.cs), [C 광학](../c/tests/test_core_optics.c)·[매질](../c/tests/test_media_lights.c), [LL 수학](../ll/tests/test_math.ll)·[VolPath](../ll/tests/test_phase5.ll) 및 `lml-ext/tests/test_nanovdb.ll`, `fog_surface`, `homogeneous`, `grid_point`, `grid`, `nanovdb` |
| [코팅·유전체·도체·AreaLight](V4_PARITY_COATING.md) | `Frame::FromLocal`, 거친 유전체 `Sample_f` 분리 Z 내적, `TrowbridgeReitz`·`Conductor` PDF, `Refract` 보상 내적, `DiffuseAreaLight::SampleLi` `y`-우선 정규화 | [v4o](../v4o/src/pbrt/bsdfs_test.cpp)·[C# BSDF](../cs/tests/Pbrt.Tests/BsdfsTests.cs)·[C# 광원](../cs/tests/Pbrt.Tests/LightsTests.cs)·[C 광학](../c/tests/test_core_optics.c)·[LL 코어](../ll/tests/test_core.ll)·[LL 수학](../ll/tests/test_math.ll), `cc*`, `cd*` |
| [분광표 생성 (`rgb2spec_opt`)](V4_PARITY_COATING.md) | GCC `double` FMA 수축 10지점과 야코비안 나눗셈, Zero-CRT ≤ 0.5-ULP `cbrt` 경계 | [test_parity.py](../tools/test_parity.py) `test_rgb2spec_opt_res16_parity`, [check_rgb_tables.py](../tools/check_rgb_tables.py) |

## 과거 오류 → 검사 색인

| 감사·경로 | 입력 또는 판정 지점 | 검사 |
|---|---|---|
| A01, B01 | 각도 359.9997°와 완전 구체, 작업자 FTZ·DAZ 및 실제 비정규수 입출력 | `phifull/phiwide/phicut`, [sys_thread_pool](../c/tests/test_main.c) |
| A02 | 일반 Path와 VolPath에서 BSSRDF scale 1/15 | `tabpatha/b`, `tabvolpatha/b`와 반복 시드 |
| A03–05, C11 | 코팅층 두께·텍스처·시드·g·표본 수·깊이, 코팅 도체의 내부 거절/채택과 독립 MIS 밀도 | `cc*`, `cd*`, [C](../c/tests/test_core_optics.c) · [LL](../ll/tests/test_core.ll) · [C#](../cs/tests/Pbrt.Tests/BsdfsTests.cs) · [v4o](../v4o/src/pbrt/bsdfs_test.cpp) |
| A06–07 | 8·9단 텍스처와 32·33단 재질, 순환 참조 | `mat*`, `mix*`, `scale*`, [수송 검사](../tools/check_transport_cli.py) |
| A08–10 | 기본 spp, 층화 격자와 지터, 네 종류의 난수화 | `ind*`, `strat*`, `sam*`, `*none`, [LL](../ll/tests/test_core.ll) |
| A11–12 | 장면 지터 옵션, BDPT·MLT 정규화 | `pathpixel`, `pathwave`, `volpathpixel`, `volpathwave`, `*reg` |
| A13–14, C01–02, C08 | 광원 선택·거리·Power 최솟값·검은 광원·분광·메시 단위·AliasTable | `ex*`, `weak*`, `two*`, [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll), [광원·수송](../tools/check_transport_cli.py) |
| B02, B06 | 대형 EWA 풋프린트, 타원식, 필터 격자 1,056×1,024와 4,128×64 | [C 필름](../c/tests/test_tex_film.c), [v4o Image](../v4o/src/pbrt/util/image_test.cpp), `wide32/33`, `core/v4_filter_sampler` |
| B03–04, C07 | BSSRDF 반경·역변환·후보·출사 접선, 구체 구간 산술과 표면 좌표 | [v4o](../v4o/src/pbrt/shapes_test.cpp), [C](../c/tests/test_geo_bvh.c), [LL](../ll/tests/test_parity_fixes.ll), `tabvolpath*` |
| B05, C12–13 | 헤어 폭·I₀·감쇠, 도체 Fresnel·측정 BRDF | [C 광학](../c/tests/test_core_optics.c), [LL Phase 5](../ll/tests/test_phase5.ll), [v4o BSDF](../v4o/src/pbrt/bsdfs_test.cpp) |
| B07 | 해시 충돌·광자 중복·법선 가중치·광자 차원·FP32 반복성 | [SPPM](../tools/check_sppm.py), `sppm_*` 8가지, [SPPM.PhotonBounceDimensions](../v4o/src/pbrt/cpu/integrators_test.cpp) |
| C03–04, C10 | 구·원판·곡면의 방출점, 투영 PDF, 원근 연결, 직사각형 입사 표본 | [LL 형상](../ll/tests/test_phase5.ll), [LL `core/patch_incident`](../ll/tests/test_core.ll), `patch`, `patch_depth1/2`, `patch_volume`, `patch_warped`, [포털](../tools/check_portal_bdpt.py) |
| C05–06 | 긴 경로·빈 경계·표본 예산 | [check_deep_paths](../tools/check_transport_cli.py), [포털·MLT](../tools/check_portal_bdpt.py) |
| C09 | 균질·격자 매질, 선언 시점의 변환과 NanoVDB | [check_medium_space](../tools/check_transport_cli.py), `homogeneous`, `grid`, `nanovdb` |
| C14–17 | 혼합 재질 반복성, 메시 법선 합산, 부동소수점 속성·결합 | `mix_repeat`, [메시](../tools/check_mesh_cli.py), [LL 패키지](../ll/tests/check_packages.py), 각 포트 표본 단위 검사 |
| HDR 환경맵·포털·BDPT | CDF 매듭, 0인 셀, 필름·splat 누적, 포털 수송·반복성 | [C 광학](../c/tests/test_core_optics.c), [LL 수학](../ll/tests/test_math.ll), [포털](../tools/check_portal_bdpt.py), [필름](../tools/check_film_cli.py), `bdpt_repeat`, `night`, `night_repeat` |
| 카메라·광선 미분·삼각형·곡면·검사무늬·법선 | 필터 입력과 전단식, 변환된 정점 법선, UV와 셰이딩 미분 분리, 굴절 뒤 무늬 | [일반 수송](../tools/check_surface_cli.py), [좌표·필터](../tools/check_transport_cli.py), [C#](../cs/tests/Pbrt.Tests/AggregatesTests.cs), [LL](../ll/tests/test_parity_fixes.ll) |
| 코팅·유리 후속 경로 | 일반 은, 평면/구체, 정면/기울어진 시점, 직접광/다중 반사, Path/VolPath, 임계각과 매질 선택 | `ag`, `cc*`, `cd*`, `glass*`, [C 광학](../c/tests/test_core_optics.c), [LL](../ll/tests/test_core.ll) |
| 확산 반사 | 유리 앞 바닥에서 나온 네 표본, 원판 가장자리 세 표본의 방향·0 PDF | [v4o](../v4o/src/pbrt/util/sampling_test.cpp), [C#](../cs/tests/Pbrt.Tests/Util/SamplingTests.cs), [C](../c/tests/test_core_optics.c), [LL](../ll/tests/test_math.ll)와 `lml-ext/tests/test_sample_geometry.ll` |

색인은 오류 유형별 재현 지점이다. 모든 포트에 모든 항목의 독립 단위 검사가 있거나, 모든 분기와 공식 장면의 동등성을 증명했다는 의미는 아니다. 전체 장면에만 나타나는 차이는 원본 대조를 유지하고, 최초로 갈리는 함수가 확인되면 그 입력도 단위 검사로 고정한다.
