# pbrt-v4z (Zero-CRT C++20)

Standalone Zero-CRT C++20 port of `pbrt-v4` based on [`v4o/`](../v4o/), compiled with Clang 23 (`-nostdlibinc -isystem src/zstd -nostdlib -nodefaultlibs -fno-exceptions -fno-rtti -ffp-contract=off`).

- **No libc / libstdc++ / libc++ / UCRT / VCRUNTIME**: Linux static ELFs report `NeededLibraries: []` with no `PT_INTERP` or `PT_DYNAMIC`; Windows PEs import only `kernel32.dll` (plus `ws2_32.dll` for `pbrt`, `pbrt_test`, and `test_zstd`); macOS Mach-Os link only `/usr/lib/libSystem.B.dylib`.
- **Full CLI & test scope**: All 7 CLIs (`pbrt`, `imgtool`, `plytool`, `pspec`, `nanovdb2pbrt`, `rgb2spec_opt`, `cyhair2pbrt`) plus `test_zstd` and `pbrt_test`.
- **Dual precision**: FP32 (default) and FP64 (`FLOAT_AS_DOUBLE=1` / `--float-as-double`).

## Architecture

| Layer | Directory | Responsibility |
|---|---|---|
| **1. Runtime & OS/ABI** | `src/sys/` | Custom entrypoints (`start_x86_64.S`, `start_aarch64.S`, `chkstk_win_{x64,arm64}.S`), `PT_TLS`/`CLONE_SETTLS` and OS thread/display backends (`syscall.h`, `tls.c`, `thread.c`, `display.c`, `os_win.c`, `os_macos.c`), allocator (`mem.c`), formatting (`io_fmt.c`), freestanding `f32`/`f64` libm (`math.c`/`math.h`), `libc_compat.c` (incl. Linux ARM64 IEEE-754 binary128 helpers), Itanium/ARM64/MSVC C++ ABI (`cxx_abi.cpp`, `iostream_globals.cpp`). |
| **2. Freestanding std** | `src/zstd/` | Minimal C and C++20 standard library headers replacing host libc/STL headers, plus minimal `gtest/` harness. |
| **3. Codecs & vendored ext** | `src/codec/`, `src/ext/` | Zero-CRT deflate/zlib/gzip (`deflate.c`), OpenEXR reader/writer with metadata (`img_exr.c`, `v4z_exr.h`), Ptex reader/filter (`img_ptex.c`), plus vendored `double-conversion`, `filesystem`, `flip`, `lodepng`, `openvdb/nanovdb`, `qoi`, `rply`, `skymodel`, `stb`, `utf8proc`. |
| **4. Renderer & tools** | `src/pbrt/`, `tools/build.py`, `Makefile`, `tests/test_zstd.cpp` | `v4o`-derived rendering engine, generated SOA headers, shared `#embed` 64³ RGB-to-spectrum LUTs, and 5-target Python builder/Zero-CRT verifier. |

## Quick Build & Test

```sh
# Linux x64 host (Clang 23 + lld + ThinLTO default)
make -C v4z all                    # FP32: 7 CLIs + test_zstd + pbrt_test + Zero-CRT check
make -C v4z FLOAT_AS_DOUBLE=1 all  # FP64

# Individual steps
make -C v4z apps
make -C v4z test
make -C v4z check-zero-crt
make -C v4z clean

# Direct builder (supports --target, --float-as-double, --mode, --only, --lto {thin,full,none},
# --native, --conservative-fp, --test, --check-zero-crt, --compile-only, --llvm-bin, --out-dir, --jobs)
python3 v4z/tools/build.py --target linux-arm64 --lto none --check-zero-crt
python3 v4z/tools/build.py --target windows-x64 --compile-only
python3 v4z/tools/build.py --target macos-arm64 --compile-only
```

> **Note:** On macOS, `tools/build.py` forces `--lto none` and links with `-nostdlib -Wl,-dead_strip -lSystem`. On Windows, `tools/build.py` links with `lld-link /NODEFAULTLIB` against `kernel32.lib` and `ws2_32.lib`.

## Supported Targets & Verification Status

| Target | Local Status | Allowed Runtime Imports | CI Coverage |
|---|---|---|---|
| `linux-x64` | Linked, tested & Zero-CRT OK (FP32 & FP64, ThinLTO) | `NeededLibraries: []` | `build-and-test-v4z`, `v4-synthetic-parity` |
| `linux-arm64` | Cross-linked & Zero-CRT OK (FP32 & FP64, 9/9 each, `--lto none`) | `NeededLibraries: []` | `cross-platform-v4z` |
| `windows-x64` | Compile-only OK (136 units + 1 asm) & `llvm-nm` audit: 50/50 imports (`non_imp=0`) | `kernel32.dll` (+ `ws2_32.dll` for `pbrt`/`pbrt_test`/`test_zstd`) | `cross-platform-v4z` (link + test) |
| `windows-arm64` | Compile-only OK (136 units + 1 asm) & `llvm-nm` audit: 50/50 imports (`non_imp=0`) | `kernel32.dll` (+ `ws2_32.dll` for `pbrt`/`pbrt_test`/`test_zstd`) | `cross-platform-v4z` (link + test) |
| `macos-arm64` | Compile-only OK (136 units) & `llvm-nm` audit: 39/39 `libSystem.B.dylib` | `/usr/lib/libSystem.B.dylib` | `cross-platform-macos` (`mac-v4z`) |

## Binary Sizes

| Binary | Linux x64 FP32 (ThinLTO) | Linux x64 FP64 (ThinLTO) | Linux arm64 FP32 (`--lto none`) | Linux arm64 FP64 (`--lto none`) |
|---|---:|---:|---:|---:|
| `pbrt` | 49,349,072 B | 48,954,128 B | 47,848,608 B | 48,023,808 B |
| `imgtool` | 41,032,152 B | 41,093,864 B | 40,984,536 B | 41,043,568 B |
| `plytool` | 40,397,544 B | 40,447,256 B | 40,384,536 B | 40,434,728 B |
| `pspec` | 42,833,360 B | 42,883,136 B | 42,880,040 B | 42,930,904 B |
| `nanovdb2pbrt` | 93,448 B | 92,664 B | 95,312 B | 95,440 B |
| `cyhair2pbrt` | 51,848 B | 51,784 B | 43,896 B | 43,832 B |
| `rgb2spec_opt` | 52,984 B | 52,928 B | 56,416 B | 56,352 B |
| `test_zstd` | 79,656 B | 79,600 B | 80,352 B | 80,352 B |
| `pbrt_test` | 51,555,544 B | 50,952,976 B | 49,663,512 B | 49,666,440 B |

## Verification Summary

### Unit Tests & Parity Suites

| Suite | FP32 | FP64 | Notes |
|---|---|---|---|
| `test_zstd` | 6/6 PASS | 6/6 PASS | Freestanding runtime/STL smoke tests |
| `pbrt_test` | 530/530 PASS | 488/488 PASS | Built-in minimal gtest runner |
| `check_sppm.py` (30-run 4-thread stress) | 0/30 failures | PASS | Post-fix for Itanium `__cxa_guard_acquire` race |
| `check_parity_cli.py` | 104/104 PASS (vs `v4` & `v4o/build-base`) | 104/104 PASS | Synthetic CLI parity |
| `check_film_cli.py`, `check_mesh_cli.py` | PASS | PASS | Film & mesh CLI parity |
| `check_portal_bdpt.py`, `check_transport_cli.py`, `check_surface_cli.py` | PASS | — | Verified FP32 |
| `check_path_parity.py` | 29/48 vs `v4o/build-base` (27/48 vs `v4o/build`) | `fog_point` MAE `1.19e-5` (`+0.019%`) | See libm note below |
| `rgb2spec_opt 64` vs `v4o/build-base` | `scales` 64/64 exact | — | Optimizer convergence variance on `data` (47,630/2,359,296 diffs, max `1362.78`); runtime `pbrt` uses `#embed` `data/rgbspectrum/*.bin` |

### Freestanding `libm` (`src/sys/math.c`) vs glibc

`v4z` intentionally keeps its own double-precision-backed `f32` math implementations (`c_logf`, `c_expf`, `c_exp2f`, `c_atanf`, `c_tanf`, `c_expm1`, `c_log1p`, `c_erfc`, `c_cbrt`) rather than matching glibc's 1-ULP `f32` rounding quirks (consistent with [`docs/PRECISION.md`](../docs/PRECISION.md)).

- Example: for `x = 0.9867724180221558f` (`0x3f7c9d1e`), glibc `logf(x)` returns `0xbc5a2ab5`, whereas glibc `(float)log(x)`, Python `math.log(x)`, and `v4z` `c_logf(x)` all return `0xbc5a2ab4`.
- This 1-ULP difference accounts for the expected `check_path_parity.py` deltas on coated BSDF (`cc`/`cd`/`ccmd`/`cdmd`, MAE `9.6e-5∼3.9e-4`) and participating media (`fog_*`/`grid`/`homogeneous`, MAE `5.2e-5∼6.5e-3`); 4-seed FP32 mean RGB deltas stay within `−0.055%∼+0.292%`.
- Fuzz vs glibc (2,000 random samples): `f32` `powf` 0/2000 diffs, `expf` 1/2000 (1 ULP), `logf` 2/2000 (1 ULP), `erfcf` max 2 ULP; `f64` `log` 0/2000 diffs, `expm1` 1/2000 (1 ULP), `erfc` max 33 ULP, `cbrt` max 3 ULP.

### Real-Scene Spot Checks (`v4z` ThinLTO non-PGO vs `v4o/build-base` Full LTO non-PGO)

All four EXRs decoded cleanly in both `v4o/build-base/imgtool info` and `v4z/build/imgtool info` with **0 NaN / 0 Inf** on every channel.

| Scene | spp | Wall (`v4o` / `v4z`) | Render (`v4o` / `v4z`) | Max RSS (`v4o` / `v4z`) | MAE | RMSE | MRSE | Avg Δ |
|---|---:|---|---|---|---|---|---|---|
| `bmw-m6` | 16 | 7.45s / 7.62s (`+2.3%`) | 6.82s / 6.71s (`-1.6%`) | 428 MB / 413 MB (`-3.6%`) | `4.20e-9` | `1.45e-6` | `1.48e-11` | `0%` |
| `head` (3-trial med)* | 16 | 2.36s / 2.71s (`+14.8%`) | 2.04s / 2.36s (`+15.7%`) | 345 MB / 324 MB (`-6.0%`) | `1.91e-7` | `4.65e-5` | `1.52e-8` | `-0.00001%` |
| `bunny-cloud` | 16 | 21.16s / 23.93s (`+13.1%`) | 20.33s / 23.04s (`+13.3%`) | 548 MB / 606 MB (`+10.6%`) | `8.00e-6` | `3.98e-4` | `6.64e-7` | `+0.00004%` |
| `pavilion-night` | 4 | 7.99s / 7.22s (`-9.6%`) | 5.11s / 5.02s (`-1.8%`) | 1,726 MB / 1,635 MB (`-5.3%`) | `2.11e-5` | `4.75e-3` | `2.52e-2` | `+0.021%` |

\*Initial single `head` run recorded 2.71s / 3.14s wall (`+15.9%`), 2.43s / 2.61s render (`+7.4%`); 3-trial alternating runs yielded medians 2.36s / 2.71s wall (`+14.8%`) and 2.04s / 2.36s render (`+15.7%`, mean 2.06s / 2.34s `+13.7%`).
