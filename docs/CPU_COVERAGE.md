# CPU renderer coverage

The additional tests exercised new code in **all eight renderers at both
precisions**. On v4 FP32, line coverage rose from 64.85% to 72.81% and
branch coverage from 52.17% to 59.81%. The combined workload still
left 11,169 mapped lines and 6,183 branch outcomes unvisited in that build.

The [19-scene EXR comparison](CPU_PARITY.md#eight-renderer-scene-comparison)
measures agreement on production inputs. The profiles below measure a separate
workload with **2,395 primary frames per build**. Three of the 19 worlds
appear here with six different camera and sampling configurations. The profiles
exclude the full-size EXR runs and unit-test binaries.

## Workload

| Stage | Cases | Primary frames | What ran |
|---|---:|---:|---|
| Baseline | 1,816 | 2,344 | Original CPU fixtures, including per-seed variants |
| Features | 28 | 28 | Lens stops, Loop subdivision, observatory views, Ptex, image decoders, wavefront display and diagnostics |
| Production | 6 | 6 | [Six configurations](../tools/coverage/PRODUCTION.md) of ganesha, bunny-cloud and pavilion-day |
| Transport | 17 | 17 | Bilinear light emission and sampling maps, dispersive camera and light paths |
| Total | 1,867 | 2,395 | 38,320 primary images across 16 builds |

Feature checks include 22 pairs of matching and contrasting controls and
three four-thread display replays. Each transport case has another pair of
controls. Diagnostics cover PFM precision, spectral SPPM rejection, six
function-integrator error curves, EXR channels and readback, decompression,
scene formatting, material upgrades and a 200-triangle PLY export. These
checks contribute hits but do not enter the primary frame counts or hashes.

[The Winter Transit](../scenes/observatory/README.md) combines a moving
orrery, telescope, image emitters, a heterogeneous crystal, books, a hair
quill and patterned materials in one world. It needs no external files beyond
its directory. The default beauty render uses a 1280 × 800 perspective film,
64 samples per pixel and `volpath`. Six small views exercise different
cameras, integrators and filters. The full-size image is separate.

## Cumulative hits

Each `+` column counts units first reached at that stage. The last column
is the gain in percentage points from the baseline, computed before rounding.
Compare rows only within the same renderer, precision and build.

| Renderer | FP | Unit | Baseline | Features | Production | Transport | Final / total | Coverage | Gain (pp) |
|---|---:|---|---:|---:|---:|---:|---:|---:|---:|
| v4 | 32 | lines | 26,644 | +3,147 | +110 | +15 | 29,916/41,085 | 64.85% → 72.81% | +7.96 |
| v4 | 64 | lines | 26,758 | +3,001 | +116 | +15 | 29,890/41,124 | 65.07% → 72.68% | +7.62 |
| v4o | 32 | lines | 34,932 | +5,897 | +524 | +25 | 41,378/56,775 | 61.53% → 72.88% | +11.35 |
| v4o | 64 | lines | 30,826 | +5,769 | +340 | +15 | 36,950/52,746 | 58.44% → 70.05% | +11.61 |
| cpp | 32 | lines | 36,776 | +8,394 | +541 | +25 | 45,736/67,076 | 54.83% → 68.19% | +13.36 |
| cpp | 64 | lines | 32,610 | +8,273 | +357 | +15 | 41,255/63,071 | 51.70% → 65.41% | +13.71 |
| C# | 32 | lines | 36,555 | +4,681 | +379 | +29 | 41,644/58,123 | 62.89% → 71.65% | +8.76 |
| C# | 64 | lines | 34,716 | +4,499 | +369 | +21 | 39,605/54,216 | 64.03% → 73.05% | +9.02 |
| C | 32 | lines | 30,131 | +5,372 | +581 | +59 | 36,143/49,879 | 60.41% → 72.46% | +12.05 |
| C | 64 | lines | 30,181 | +5,259 | +553 | +59 | 36,052/49,818 | 60.58% → 72.37% | +11.78 |
| Zig | 32 | blocks | 74,585 | +8,337 | +2,187 | +94 | 85,203/136,373 | 54.69% → 62.48% | +7.79 |
| Zig | 64 | blocks | 74,867 | +8,140 | +2,133 | +94 | 85,234/136,023 | 55.04% → 62.66% | +7.62 |
| LL | 32 | blocks | 7,960 | +878 | +128 | +18 | 8,984/12,299 | 64.72% → 73.05% | +8.33 |
| LL | 64 | blocks | 8,013 | +825 | +130 | +18 | 8,986/12,372 | 64.77% → 72.63% | +7.86 |
| Minst | 32 | blocks | 19,418 | +2,133 | +291 | +32 | 21,874/32,786 | 59.23% → 66.72% | +7.49 |
| Minst | 64 | blocks | 19,479 | +2,058 | +302 | +32 | 21,871/32,946 | 59.12% → 66.38% | +7.26 |

### Branches and functions

Counts show baseline hits → combined hits / available units.

| Renderer | FP | Branch outcomes | Coverage | Functions | Coverage |
|---|---:|---:|---:|---:|---:|
| v4 | 32 | 8,026 → 9,200 / 15,383 | 52.17% → 59.81% | 2,821 → 3,060 / 4,130 | 68.31% → 74.09% |
| v4 | 64 | 8,051 → 9,181 / 15,391 | 52.31% → 59.65% | 2,837 → 3,058 / 4,130 | 68.69% → 74.04% |
| v4o | 32 | 10,422 → 12,335 / 20,890 | 49.89% → 59.05% | 3,075 → 3,446 / 4,664 | 65.93% → 73.89% |
| v4o | 64 | 9,298 → 11,060 / 19,541 | 47.58% → 56.60% | 2,956 → 3,308 / 4,567 | 64.73% → 72.43% |
| cpp | 32 | 11,261 → 13,974 / 26,642 | 42.27% → 52.45% | 3,248 → 3,830 / 5,462 | 59.47% → 70.12% |
| cpp | 64 | 10,145 → 12,710 / 25,330 | 40.05% → 50.18% | 3,123 → 3,681 / 5,365 | 58.21% → 68.61% |
| C# | 32 | 10,283 → 12,682 / 23,388 | 43.97% → 54.22% | 3,064 → 3,491 / 5,630 | 54.42% → 62.01% |
| C# | 64 | 9,065 → 11,328 / 21,230 | 42.70% → 53.36% | 2,892 → 3,306 / 5,455 | 53.02% → 60.60% |
| C | 32 | 13,196 → 16,235 / 29,455 | 44.80% → 55.12% | 1,805 → 2,094 / 2,629 | 68.66% → 79.65% |
| C | 64 | 13,227 → 16,216 / 29,435 | 44.94% → 55.09% | 1,805 → 2,076 / 2,629 | 68.66% → 78.97% |
| Zig | 32 | 26,022 → 30,292 / 60,812 | 42.79% → 49.81% | 1,335 → 1,562 / 2,113 | 63.18% → 73.92% |
| Zig | 64 | 26,022 → 30,179 / 60,570 | 42.96% → 49.82% | 1,345 → 1,562 / 2,103 | 63.96% → 74.27% |
| LL | 32 | 6,147 → 7,062 / 11,550 | 53.22% → 61.14% | 1,538 → 1,678 / 2,088 | 73.66% → 80.36% |
| LL | 64 | 6,196 → 7,084 / 11,624 | 53.30% → 60.94% | 1,547 → 1,671 / 2,094 | 73.88% → 79.80% |
| Minst | 32 | 12,991 → 14,759 / 25,346 | 51.25% → 58.23% | 2,059 → 2,237 / 2,928 | 70.32% → 76.40% |
| Minst | 64 | 13,047 → 14,770 / 25,466 | 51.23% → 58.00% | 2,060 → 2,230 / 2,942 | 70.02% → 75.80% |

### File-level evidence

One example per FP32 renderer, selected by the largest absolute gain and
the largest remaining gap in the measured unit. Ties appear together.

| Renderer | Unit | Newly exercised | Still unvisited |
|---|---|---|---|
| v4 | lines | [`v4/src/pbrt/cameras.cpp`](https://github.com/csjune/pbrt-v4/blob/02cab7f438659e3f564e9bb3722959f0763d382c/src/pbrt/cameras.cpp) (+362), [`v4/src/pbrt/film.cpp`](https://github.com/csjune/pbrt-v4/blob/02cab7f438659e3f564e9bb3722959f0763d382c/src/pbrt/film.cpp) (+362) | [`v4/src/pbrt/parser.cpp`](https://github.com/csjune/pbrt-v4/blob/02cab7f438659e3f564e9bb3722959f0763d382c/src/pbrt/parser.cpp) (845) |
| v4o | lines | [`v4o/src/pbrt/wavefront/media.cpp`](../v4o/src/pbrt/wavefront/media.cpp) (+626) | [`v4o/src/pbrt/util/image.cpp`](../v4o/src/pbrt/util/image.cpp) (1,249) |
| cpp | lines | [`cpp/src/codec/img_exr.c`](../cpp/src/codec/img_exr.c) (+633) | [`cpp/src/codec/img_exr.c`](../cpp/src/codec/img_exr.c) (2,244) |
| C# | lines | [`cs/src/Pbrt/Util/Exr.cs`](../cs/src/Pbrt/Util/Exr.cs) (+525) | [`cs/src/Pbrt/Ptex/PtexFilters.cs`](../cs/src/Pbrt/Ptex/PtexFilters.cs) (1,150) |
| C | lines | [`c/src/core/film_camera.c`](../c/src/core/film_camera.c) (+864) | [`c/src/codec/img_exr.c`](../c/src/codec/img_exr.c) (1,529) |
| Zig | blocks | [`zig/src/core/film_camera.zig`](../zig/src/core/film_camera.zig) (+1,505) | [`zig/src/geo/shapes.zig`](../zig/src/geo/shapes.zig) (4,785) |
| LL | blocks | [`ll/lib/scene/parser.ll`](../ll/lib/scene/parser.ll) (+177) | [`ll/lib/core/bvh.ll`](../ll/lib/core/bvh.ll) (351) |
| Minst | blocks | [`minst/src/single/scene/parser.ms`](../minst/src/single/scene/parser.ms) (+354) | [`minst/src/single/scene/parser.ms`](../minst/src/single/scene/parser.ms) (1,089) |

File counts include conditional code, error paths and specializations.
A gap can also be unreachable in a given build. It does not by itself
identify a defect. The tests give no coverage estimate for CUDA, external
dependencies, companion CLIs or other operating systems.

## Image checks and defects

For each stage and precision all seven ports matched the corresponding
v4 digest. This covers 33,530 candidate frames plus 4,790 references.
Each digest includes case names, seeds, dimensions and the individual
SHA-256 hashes of finite, decoded little-endian RGB float data. Compare
like precisions. The two precision-specific results are intentionally distinct.

| Stage | FP | RGB manifest SHA-256 |
|---|---:|---|
| Baseline | 32 | `8ad8055ac42df9215e28684410bdb374011817ced6d6085384568baed5361c25` |
| Baseline | 64 | `9b858213ee9917059a947c0e478e7c810f2318b528046c62dcb948ced6b54168` |
| Features | 32 | `fa2d7e366e1ed9763f8d1d40e21a93c99257fbce09775ec117cf8bf8a666aa2a` |
| Features | 64 | `2178debfafbdef331663bb8545e2407fad62ddc24e9a9fb6024bc64e13468ff1` |
| Production | 32 | `c569e004710cf2fe0cea493d48283d4b9bbdeac642575feb6b7e4f8890043b29` |
| Production | 64 | `6481be55ac1ac14b34c94795175a1d52a644085c8861a36dc723fac50d416b0e` |
| Transport | 32 | `33967b0db22e2d9035125a20e42ce045a56ce1b877a9de7f7bd0d0c6efef6c84` |
| Transport | 64 | `47d6e9053efed9af671497bc968bfb5af231554f44415e7c23f9c990e7402ad1` |

The checks exposed these independently tested paths.

- Film output and setup — high-range PFM values ([#377](https://github.com/csjune/pbrt-ports/issues/377)) and spectral SPPM rejection ([#379](https://github.com/csjune/pbrt-ports/issues/379)).
- Geometry and traversal — PLY face indices ([#378](https://github.com/csjune/pbrt-ports/issues/378)), Loop subdivision arithmetic ([#384](https://github.com/csjune/pbrt-ports/issues/384)) and exact bounds for instance leaves ([#386](https://github.com/csjune/pbrt-ports/issues/386)).
- Camera and display — ray differentials and observatory parity ([#380](https://github.com/csjune/pbrt-ports/issues/380)) and display receiver timeouts ([#385](https://github.com/csjune/pbrt-ports/issues/385)).
- Light transport — separate radiance and sampling maps ([#381](https://github.com/csjune/pbrt-ports/issues/381)), wavelengths in BDPT and MLT ([#382](https://github.com/csjune/pbrt-ports/issues/382)) and light-tree power estimates ([#383](https://github.com/csjune/pbrt-ports/issues/383)).
- Mesh inputs — failed PLY loads ([#388](https://github.com/csjune/pbrt-ports/issues/388)), empty shapes ([#389](https://github.com/csjune/pbrt-ports/issues/389)) and unsupported faces ([#390](https://github.com/csjune/pbrt-ports/issues/390)). The [mesh CLI checks](../tools/check_mesh_cli.py) cover missing assets and filtered faces separately from the four profiled stages.

Separate camera tests cover a narrow aperture outside the configurations above.
Only complete lens probes contribute to the minimum ray differentials.
If all 512 probes are blocked or incomplete, the camera uses zero for both axes.
The tests also check that a mix of complete and incomplete probes retains a
finite, nonzero footprint. See [#387](https://github.com/csjune/pbrt-ports/issues/387).

## Reproduction and scope

See [the collectors and commands](../tools/coverage/README.md) for Linux
x86-64. Use separate FP32 and FP64 builds, a fresh profile for each stage
and the same executable throughout one row. Merge raw hits cumulatively in
the order shown above. [Compare the reports](../tools/coverage/README.md#find-remaining-gaps)
and check the manifests with [verify.py](../tools/coverage/verify.py).
The [live parity suite](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork)
provides per-pixel diagnostics for differences.

- **v4 and v4o** use Clang 23 source-based coverage for linked renderer code. v4o includes the shared CPU math headers.
- **cpp and C** use [Clang counter relocation](../tools/coverage/native/README.md) with atomic updates. The startup memory primitives are excluded.
- **C#** uses .NET 11 and Coverlet 10.1.1. Lines are sequence-point lines per method. A partial method or constructor reported in multiple source files counts once per assembly, type and signature.
- **Zig** counts basic blocks and conditional outcomes in pre-optimization IR for `zig/src`. This includes emitted unreachable blocks and compiler-generated error paths.
- **LL and Minst** use [pre-optimization IR](../tools/coverage/ir/README.md) for the local modules. Statically unreachable blocks, external packages and runtime helpers are excluded. LL FP64 uses generated IR. Minst identifies source functions without assigning fabricated line numbers.
- IR branch counts include both arms of a conditional branch and all switch outcomes, including the default. Unconditional jumps and `select` instructions are excluded. Clang, Coverlet and the IR collectors define different units.

The [renderer revision](https://github.com/csjune/pbrt-ports/tree/0049c3ebab7b16a3c8320bbe7f5c198629376abd)
uses [this v4 reference](https://github.com/csjune/pbrt-v4/tree/02cab7f438659e3f564e9bb3722959f0763d382c).
The [instance fix](https://github.com/csjune/pbrt-ports/commit/a20f70fc0c545c4edd76cf443d4836ebe599029c)
changed FP32 traversal in v4o and cpp. The matching
[C# change](https://github.com/csjune/pbrt-ports/commit/ecb8ab2882740cf66dc771efea10f0356dc31d25)
also applies to FP32. Those three FP32 rows were remeasured, retaining
the FP64 results because those builds exclude the affected traversal.
C, Zig, LL and Minst were measured again after the PLY fixes. All stages
within each row used a single build. The public scene inputs are pinned to
[30cf4a03](https://github.com/mmp/pbrt-v4-scenes/tree/30cf4a0346ae5a80a2d7a530a3ef7d0fa4f70572).
See [#376](https://github.com/csjune/pbrt-ports/issues/376) for the checks and corrections.
