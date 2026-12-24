# pbrt-ports

Ports and optimized implementations of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools.

## Ports & Upstream Reference

| Directory | Language / Runtime | Summary | Docs |
|---|---|---|---|
| [`v4/`](v4/) | **C++ (`mmp/pbrt-v4`)** | Upstream reference implementation (`git submodule`, pinned commit) | [v4/README.md](https://github.com/mmp/pbrt-v4) |
| [`cs/`](cs/) | **C# (.NET 11 / C# 15)** | C# CPU & Wavefront port | [cs/README.md](cs/README.md) |
| [`v4o/`](v4o/) | **C++17 (Clang Full LTO)** | Optimized standalone C++17 fork | [v4o/README.md](v4o/README.md) |
| [`c/`](c/) | **Zero-CRT C23 (Clang 23 Full LTO)** | Zero-dependency (`NeededLibraries: []`) standalone C23 port | [c/README.md](c/README.md) |
| [`ll/`](ll/) | **Pure Zero-CRT LLVM IR (`lml`)** | Zero-dependency (`NeededLibraries: []`) LLVM IR port | [ll/README.md](ll/README.md) |

The four ports enable [Vertex Drop](docs/OPTIMIZATIONS.md#render-time-mesh-compaction) by default for eligible CPU meshes. Use `--no-compact-meshes` to retain original positions or `--compact-meshes` to enable it explicitly. Neither flag applies to upstream `v4`.

See the [precision fixes, validation and five-way numerical audit](docs/PRECISION.md) (한국어) for film accumulation, rendering math, output formats and reproducibility limits.

## Supported Targets

All four ports (`cs`, `v4o`, `c`, `ll`) build and run across **5 targets**:

| Target | `c` (Zero-CRT C23) | `ll` (Zero-CRT LLVM 23) | `v4o` (C++17) | `cs` (.NET 11) |
|---|---|---|---|---|
| `linux-x64` | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | Clang 23 Full LTO + PGO | .NET 11 |
| `linux-arm64` | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | CMake + Ninja | .NET 11 |
| `windows-x64` | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | MSVC + Ninja | .NET 11 |
| `windows-arm64` | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | MSVC + Ninja | .NET 11 |
| `macos-arm64` | `-nostdlib -lSystem` Mach-O (`libSystem.B.dylib` only) | `-nostdlib -lSystem` Mach-O (`libSystem.B.dylib` only) | AppleClang + Ninja | .NET 11 |

## Quick Build & Test

The following native Linux builds use **Full LTO + [automatic PGO](tools/README.md#automatic-release-pgo)** for `pbrt`. They train locally on two small bundled scenes, not your projects. Use a matching LLVM toolchain including `llvm-profdata` and the compiler-rt profile library (LLVM 23 in CI). BOLT stays off. C# uses .NET Dynamic PGO; upstream `v4` is unchanged.

### C# (.NET 11)
```sh
cd cs
dotnet test Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

### Optimized C++17 (`v4o/`)
```sh
cmake -S v4o -B v4o/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
ninja -C v4o/build pbrt imgtool pbrt_test
ctest --test-dir v4o/build -R pbrt_unit_test --output-on-failure
```

### Zero-CRT C23 (5 targets, Clang 23+)
```sh
cd c
python3 tools/gen_tables.py ../v4o/src/pbrt/util  # generates gitignored #embed LUTs
make -j gen-rgb2spec                              # generates 4x 64^3 RGB2Spec tables
make -j apps test check-zero-crt                  # Linux/macOS (supports TARGET=...)
python3 tools/build.py --mode all --test --check-zero-crt  # All 5 targets (incl. Windows)
```

### Zero-CRT LLVM IR (5 targets, LLVM 23+ & [`lml`](https://github.com/lml-pkg/lml))
```sh
cd ll
python3 tools/gen_tables.py  # generates gitignored PMJ02/BlueNoise bins from v4/
./tools/gen_rgb2spec.sh      # generates gitignored 64^3 RGB2Spec LUTs (~9s)
lml lint
lml test
make                         # Linux Full LTO + IR PGO; plain lml build works on all 5 targets
```

## 5-Way Benchmark

Revision `90b7a5d`, upstream `5345b61`, [pbrt-v4-scenes at `30cf4a0`](https://github.com/mmp/pbrt-v4-scenes/tree/30cf4a0). Linux x86-64, i9-12900K, `performance` mode, 16 CPU threads. Each scene/engine pair had a 1-spp warmup followed by three runs at the listed spp (285 timed renders). The results include the bilinear PLY and linear-light mipmap fixes.

For changes **after** this baseline, see the [LL accuracy recheck](#ll-accuracy-recheck) and [targeted optimization comparisons](docs/OPTIMIZATIONS.md#follow-up-experiments). C and v4o used ThinLTO for these measurements, not the current Full LTO default. The original timing tables do not include the later accuracy fixes, faster LL texture setup, C SIMD exponential, mesh compaction or native profile-guided builds.

**Historical integrator mismatch:** On scenes without registered media, this C revision substituted Path for VolPath. For example, `pavilion-day` uses the upstream default, VolPath. The two integrators use different MIS weights and sample dimensions even in vacuum. This [has been corrected](docs/PRECISION.md#p1-materials); the historical tables below are unchanged and do not isolate implementation costs for those scenes.

For future official measurements, the [guarded runner](tools/README.md#guarded-five-way-benchmark) uses the same 19 inputs with **six threads on six physical P-cores** (reference host: CPUs `0,1,2,3,6,7`). It does not reproduce the original three-run procedure. The original measurements did not continuously monitor host contention or thermal throttling; small timing differences need independent confirmation.

### Binary Size & Dependencies

Decimal MB. Native sizes are the executables on disk; C# counts the top-level DLLs in each Release output, excluding the runtime. Dependencies are direct `DT_NEEDED` entries for the native renderers.

| Engine | `pbrt` | `imgtool` | Dependencies |
|---|---:|---:|---|
| `v4` (reference) | 51.11 MB | 50.80 MB | 11 shared libraries |
| `cs` (.NET 11) | 48.25 MB | 48.62 MB | .NET 11 runtime |
| `v4o` (Clang 23 ThinLTO) | 52.00 MB | 42.08 MB | 11 shared libraries |
| `c` (Clang 23 ThinLTO) | 44.08 MB | 0.79 MB | **0** (Zero-CRT) |
| `ll` (LLVM 23) | 43.49 MB | 0.70 MB | **0** (Zero-CRT) |

### Scene Results

**C had the shortest wall time in 11 of 19 scenes.** LL had the lowest peak RSS in 10. Ratios below are geometric means of per-scene ratios to `v4` (lower is better). Wins count the lowest value across all five engines, before rounding for display.

| Engine | Wall | Render | Other | Peak RSS | Wins: wall / render / RSS |
|---|---:|---:|---:|---:|---:|
| `v4` | 1.000× | 1.000× | 1.000× | 1.000× | 0 / 0 / 0 |
| `cs` | 0.645× | 0.551× | 1.484× | 0.874× | 0 / 0 / 1 |
| `v4o` | 0.410× | 0.382× | 0.714× | 0.818× | 3 / 2 / 2 |
| `c` | 0.378× | 0.365× | 0.575× | 0.687× | 11 / 11 / 6 |
| `ll` | 0.416× | 0.379× | 0.817× | 0.707× | 5 / 6 / 10 |

Wall and render are medians. Render is each engine’s EXR `renderTimeSeconds`; **other** is the median of each run’s wall minus render time. It includes startup, scene loading, acceleration structure construction and output, not just BVH build time. Peak RSS is the largest of the three runs, in decimal MB.

Each cell lists **wall seconds / render seconds / peak RSS**. Bold indicates the fastest wall time. Scene links point to the exact input files.

| Scene | Output | spp | `v4` | `cs` | `v4o` | `c` | `ll` |
|---|---:|---:|---:|---:|---:|---:|---:|
| [pavilion-day](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/barcelona-pavilion/pavilion-day.pbrt) | 1600×850 | 32 | 24.36 / 21.80 / 2,146 | 18.35 / 15.27 / 2,011 | 11.30 / 9.61 / 1,754 | **10.51** / 9.18 / 1,450 | 14.61 / 11.02 / 1,349 |
| [pavilion-night](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/barcelona-pavilion/pavilion-night.pbrt) | 1600×850 | 16 | 34.42 / 31.73 / 2,156 | 26.99 / 23.39 / 1,825 | **15.06** / 13.28 / 1,762 | 15.44 / 14.16 / 1,452 | 17.54 / 14.13 / 1,353 |
| [bistro](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/bistro/bistro_vespa.pbrt) | 1920×1080 | 8 | 19.08 / 14.39 / 4,774 | 18.08 / 8.02 / 5,005 | 7.54 / 5.64 / 4,252 | **6.58** / 4.99 / 4,558 | 11.84 / 5.35 / 4,924 |
| [bmw-m6](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/bmw-m6/bmw-m6.pbrt) | 1400×1000 | 64 | 30.78 / 30.31 / 452 | 27.10 / 26.19 / 476 | 15.32 / 14.86 / 440 | **14.85** / 14.41 / 320 | 15.13 / 14.82 / 332 |
| [bunny-cloud](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/bunny-cloud/bunny-cloud.pbrt) | 1920×1080 | 16 | 28.22 / 27.64 / 494 | 17.11 / 16.19 / 600 | 11.74 / 11.05 / 594 | **10.45** / 9.67 / 431 | 10.85 / 10.20 / 403 |
| [bunny-fur](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/bunny-fur/bunny-fur.pbrt) | 1200×900 | 8 | 64.14 / 56.48 / 4,978 | 15.97 / 10.93 / 2,840 | 12.34 / 9.36 / 2,568 | **11.78** / 9.20 / 2,458 | 13.24 / 10.76 / 2,343 |
| [disney-cloud](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/disney-cloud/disney-cloud.pbrt) | 1280×720 | 8 | 23.63 / 23.27 / 203 | 9.22 / 8.57 / 299 | 7.86 / 7.45 / 204 | 6.56 / 6.26 / 157 | **5.65** / 5.41 / 141 |
| [explosion](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/explosion/explosion.pbrt) | 1300×1800 | 32 | 36.02 / 35.71 / 396 | 19.15 / 18.52 / 498 | 12.57 / 12.23 / 465 | 12.00 / 11.62 / 328 | **11.50** / 11.04 / 320 |
| [ganesha](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/ganesha/ganesha.pbrt) | 1440×1440 | 64 | 39.53 / 36.80 / 1,326 | 28.83 / 26.52 / 919 | 18.84 / 16.89 / 920 | **17.45** / 16.29 / 892 | 17.82 / 15.20 / 645 |
| [hair](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/hair/hair-blonde-50-bounces.pbrt) | 1024×1024 | 2 | 35.27 / 16.80 / 11,584 | 12.59 / 3.60 / 5,196 | 8.30 / 3.24 / 4,317 | 7.39 / 3.04 / 4,909 | **6.73** / 3.11 / 5,049 |
| [head](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/head/head.pbrt) | 960×594 | 128 | 25.77 / 25.49 / 340 | 18.93 / 18.31 / 452 | **11.83** / 11.54 / 355 | 12.92 / 12.58 / 206 | 12.27 / 11.46 / 273 |
| [kroken](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/kroken/camera-1.pbrt) | 1500×1500 | 4 | 73.36 / 16.08 / 67,855 | 45.48 / 8.21 / 30,534 | 35.16 / 6.31 / 34,060 | 28.52 / 5.90 / 32,865 | **25.45** / 5.33 / 31,456 |
| [landscape](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/landscape/view-0.pbrt) | 3840×2160 | 2 | 38.23 / 31.80 / 7,560 | 26.47 / 13.76 / 6,072 | 16.34 / 10.99 / 6,153 | **14.11** / 10.69 / 5,777 | 17.10 / 11.53 / 5,241 |
| [sanmiguel](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/sanmiguel/sanmiguel-courtyard-second.pbrt) | 1580×986 | 16 | 23.38 / 21.96 / 1,791 | 16.22 / 12.67 / 2,148 | **9.96** / 8.72 / 1,496 | 10.09 / 8.98 / 1,404 | 12.48 / 10.27 / 1,363 |
| [sportscar](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/sportscar/sportscar-sky.pbrt) | 1920×1080 | 32 | 26.75 / 25.37 / 1,295 | 27.17 / 22.82 / 942 | 15.53 / 14.49 / 1,218 | **14.75** / 14.03 / 879 | 20.64 / 19.52 / 2,339 |
| [sssdragon](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/sssdragon/dragon_10.pbrt) | 1366×1024 | 16 | 20.69 / 17.36 / 2,040 | 14.51 / 10.78 / 1,079 | 9.41 / 7.10 / 1,229 | 8.01 / 6.84 / 1,220 | **7.71** / 6.68 / 929 |
| [transparent-machines](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/transparent-machines/frame675.pbrt) | 1920×840 | 16 | 22.98 / 22.18 / 623 | 14.45 / 13.08 / 555 | 10.14 / 9.47 / 618 | **9.03** / 8.62 / 425 | 9.20 / 8.86 / 436 |
| [villa](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/villa/villa-daylight.pbrt) | 1800×870 | 32 | 25.56 / 24.09 / 1,052 | 19.65 / 17.16 / 1,074 | 12.13 / 11.09 / 1,048 | **11.65** / 10.65 / 754 | 13.97 / 11.85 / 890 |
| [zero-day](https://github.com/mmp/pbrt-v4-scenes/blob/30cf4a0/zero-day/frame25.pbrt) | 1920×840 | 16 | 23.87 / 21.85 / 1,641 | 19.02 / 14.73 / 1,803 | 11.30 / 9.77 / 1,665 | **10.31** / 9.11 / 1,545 | 11.29 / 9.45 / 1,711 |

### Full-frame image differences

The 95 final EXRs had no NaN or infinite RGB values. Each cell shows **signed mean Δ (%) / MAE / FLIP** from upstream `imgtool diff` against the corresponding final `v4` render (RGB only for the `kroken` G-buffer). Δ compares the image averages, not per-pixel luminance. A small average difference can hide local errors. The largest absolute mean shifts were `ll` on `landscape` (+3.13%) and `sportscar` (−1.31%).

| Scene | `cs` | `v4o` | `c` | `ll` |
|---|---:|---:|---:|---:|
| pavilion-day | +0.023 / 0.0155 / 0.0344 | +0.017 / 0.0154 / 0.0341 | +0.035 / 0.0176 / 0.0371 | -0.019 / 0.0192 / 0.0398 |
| pavilion-night | +0.247 / 0.0134 / 0.0480 | -0.246 / 0.0102 / 0.0382 | -0.213 / 0.0102 / 0.0376 | -0.156 / 0.0199 / 0.0665 |
| bistro | -0.060 / 0.0836 / 0.1989 | -0.008 / 0.0834 / 0.1983 | -0.022 / 0.0632 / 0.1526 | +0.028 / 0.1488 / 0.2441 |
| bmw-m6 | -0.041 / 0.0165 / 0.0404 | -0.011 / 0.0161 / 0.0399 | +0.028 / 0.0153 / 0.0391 | -0.003 / 0.0173 / 0.0417 |
| bunny-cloud | -0.003 / 0.0347 / 0.0897 | +0.003 / 0.0330 / 0.0869 | -0.001 / 0.0529 / 0.1137 | -0.081 / 0.0576 / 0.1182 |
| bunny-fur | +0.069 / 0.0744 / 0.1278 | -0.105 / 0.0740 / 0.1272 | +0.089 / 0.0872 / 0.1470 | -0.041 / 0.0843 / 0.1438 |
| disney-cloud | +0.027 / 0.0294 / 0.0636 | +0.018 / 0.0293 / 0.0635 | +0.135 / 0.0827 / 0.1206 | -0.162 / 0.1262 / 0.1526 |
| explosion | -0.113 / 0.0512 / 0.0629 | -0.121 / 0.0510 / 0.0627 | -0.100 / 0.2581 / 0.1030 | -0.170 / 0.2745 / 0.1102 |
| ganesha | -0.000 / 0.0041 / 0.0152 | +0.001 / 0.0040 / 0.0151 | -0.004 / 0.0160 / 0.0391 | +0.001 / 0.0258 / 0.0482 |
| hair | -0.176 / 0.2499 / 0.2207 | -0.294 / 0.2500 / 0.2209 | +0.005 / 0.2901 / 0.2378 | -0.407 / 0.2877 / 0.2369 |
| head | -0.001 / 0.0029 / 0.0109 | -0.001 / 0.0029 / 0.0108 | +0.001 / 0.0198 / 0.0424 | +0.016 / 0.0160 / 0.0390 |
| kroken | -0.030 / 0.1215 / 0.2363 | +0.051 / 0.1189 / 0.2333 | +0.084 / 0.1174 / 0.2320 | +0.727 / 0.3180 / 0.3431 |
| landscape | -0.014 / 0.0069 / 0.0463 | -0.020 / 0.0069 / 0.0460 | -0.036 / 0.0086 / 0.0545 | +3.130 / 0.0188 / 0.0961 |
| sanmiguel | +0.002 / 0.0040 / 0.0257 | +0.016 / 0.0036 / 0.0232 | +0.016 / 0.0209 / 0.0753 | -0.022 / 0.0300 / 0.0865 |
| sportscar | +0.000 / 0.0003 / 0.0022 | +0.000 / 0.0003 / 0.0021 | -0.002 / 0.0187 / 0.0475 | -1.314 / 0.0237 / 0.0748 |
| sssdragon | +0.011 / 0.1214 / 0.1903 | -0.014 / 0.1199 / 0.1882 | -0.029 / 0.1639 / 0.2449 | +0.021 / 0.1639 / 0.2431 |
| transparent-machines | -0.001 / 0.0222 / 0.0556 | -0.002 / 0.0207 / 0.0530 | +0.020 / 0.0700 / 0.1091 | -0.012 / 0.0710 / 0.1100 |
| villa | +0.086 / 0.1328 / 0.2876 | +0.058 / 0.1344 / 0.2890 | +0.013 / 0.1229 / 0.2784 | +0.021 / 0.1492 / 0.3070 |
| zero-day | -0.233 / 0.0998 / 0.2057 | -0.002 / 0.1030 / 0.2103 | -0.047 / 0.1023 / 0.2004 | +0.186 / 0.1193 / 0.2217 |

### Higher-spp spot checks

A separate set of 270 renders used 96×96 pixel bounds, 16 and 256 spp, 6 threads, and seeds 11, 31 and 53. Each port is compared with `v4` at the **same** seed, spp, thread count and bounds (unprofiled `v4o`/`c`/`ll` builds and Release `cs`). Each metric is averaged over the 27 scene/seed pairs at each spp. MAE and RMSE use decoded linear RGB; FLIP uses upstream `imgtool`. All 270 crops were finite.

| Engine | MAE (16 → 256) | RMSE (16 → 256) | FLIP (16 → 256) |
|---|---:|---:|---:|
| `cs` | 0.04152 → 0.01710 | 0.10795 → 0.02752 | 0.06229 → 0.03900 |
| `v4o` | 0.05238 → 0.02175 | 0.13449 → 0.03580 | 0.08953 → 0.05208 |
| `c` | 0.04481 → 0.01891 | 0.15215 → 0.03700 | 0.06978 → 0.04656 |
| `ll` | 0.05625 → 0.02290 | 0.16518 → 0.03669 | 0.08966 → 0.05320 |

Overall mean MAE, RMSE and FLIP decreased from 16 to 256 spp for all four ports. Per-crop three-seed mean RMSE decreased on 9/9 crops for `ll`, 8/9 for `cs` (`disney-cloud`: 0.000018 → 0.000148, MAE 0.000002), 8/9 for `v4o` (`explosion`: 0.005396 → 0.015815, MAE 0.001200, FLIP 0.006594) and 7/9 for `c` (`disney-cloud`: 0.000011 → 0.000012 and `head`: 0.000003 → 0.000003, both MAE 0.000000). This does **not** establish unbiased convergence. At 256 spp, `ll` showed mean relative luminance differences of +0.003% on `sportscar` and −0.677% on a dark region of `sanmiguel` (average of three per-seed percentages, using linear RGB weights 0.2126, 0.7152, 0.0722). These local figures are not full-frame estimates.

Crop centers `(x,y)`, with bounds `[x−48,x+48) × [y−48,y+48)`:
`sportscar` (960,590), `ganesha` (720,720), `explosion` (650,900), `hair` (512,512), `bunny-cloud` (960,540), `disney-cloud` (640,360), `head` (480,297), `sssdragon` (683,512), `sanmiguel` (362,596).

### LL accuracy recheck

After the [LL filtering, lighting and geometry fixes](docs/OPTIMIZATIONS.md#ll-image-accuracy), we rerendered three full frames at `4380d4c` using the original settings and `v4` references. This is an image comparison, not a new timing run. The columns show `90b7a5d` → `4380d4c`. All three images were finite.

| Full frame | SPP | Mean RGB Δ (%) | MAE | FLIP |
|---|---:|---:|---:|---:|
| `landscape` | 2 | +3.130 → −0.027 | 0.0188 → 0.0090 | 0.0961 → 0.0581 |
| `sportscar` | 32 | −1.314 → +0.028 | 0.0237 → 0.0181 | 0.0748 → 0.0472 |
| `sanmiguel` | 16 | −0.022 → +0.157 | 0.0300 → 0.0252 | 0.0865 → 0.0801 |

On `sanmiguel`, MAE and FLIP improved even though the absolute difference in whole-image means grew. The dark crop below measures **luminance**, not the full-frame RGB average.

All 54 LL rerenders of the [nine crops](#higher-spp-spot-checks) (6 threads, current unprofiled build including the BSSRDF probe stepping fix) were finite. Across the 27 scene/seed pairs at each sample count, mean RGB RMSE fell from 0.16518 at 16 spp to 0.03669 at 256 spp. Each crop's three-seed mean RMSE decreased with increasing spp.

| 96×96 crop, 256 spp | Mean luminance Δ (%) | RGB RMSE | FLIP |
|---|---:|---:|---:|
| `sportscar` | +0.003 | 0.00030 | 0.00087 |
| `sanmiguel` | −0.677 | 0.00338 | 0.00498 |

**Dark `sanmiguel` crop, 2048 spp.** Using the same 96×96 bounds and seeds 11, 31, 53, 73 and 97, we rerendered all five engines at 6 threads against `v4` (`v4o` −0.117%, `cs` −0.056%, `c` −0.149%, `ll` +0.131% mean signed luminance Δ; all 25 images finite). The table below summarizes `ll` against the earlier `4380d4c` and four-tap-resize measurements:

| Same 96×96 bounds, seeds 11, 31, 53, 73, 97 | `4380d4c` | With four-tap resize | Current (6 threads) |
|---|---:|---:|---:|
| Mean signed luminance Δ | +0.771% | +0.077% | +0.131% |
| Range of per-seed Δ | +0.092% to +1.876% | −0.735% to +1.090% | −0.287% to +0.881% |
| Mean of absolute per-seed Δ | 0.771% | 0.708% | 0.349% |
| Mean RGB RMSE | 0.002640 | 0.002604 | 0.001196 |

All five current `ll` crops were finite, with a per-seed sample standard deviation of 0.473 percentage points and mean FLIP of 0.00268. The smaller signed mean partly reflects cancellation and does **not** establish unbiased convergence or a full-frame improvement. No timing table was updated.

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](LICENSE.txt) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)).
