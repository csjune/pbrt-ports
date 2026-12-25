# pbrt-v4z (Zero-CRT C++20)

Standalone Zero-CRT C++20 port of `pbrt-v4` based on [`v4o/`](../v4o/), compiled with Clang 23 (`-nostdlibinc -isystem src/zstd -nostdlib -nodefaultlibs -fno-exceptions -fno-rtti -ffp-contract=off -flto=full`).

- **No libc / libstdc++ / libc++ / UCRT / VCRUNTIME**: Linux static ELFs report `NeededLibraries: []` with no `PT_INTERP` or `PT_DYNAMIC`; Windows PEs import only `kernel32.dll` (plus `ws2_32.dll` for `pbrt`, `pbrt_test`, and `test_zstd`); macOS Mach-Os link only `/usr/lib/libSystem.B.dylib`.
- **Default Full LTO**: Matches `v4o/`, `c/`, and `ll/` — Linux uses `-flto=full -Wl,--lto-O3,--icf=safe`, Windows uses `-flto=full` with `lld-link /OPT:LLDLTO=3 /OPT:REF /OPT:ICF /INCLUDE:_tls_used`, and macOS merges bitcode via `llvm-link` + `clang -O3` before linking against native `mem.o`/`os_macos.o` and `-lSystem`.
- **Full CLI & test scope**: All 7 CLIs (`pbrt`, `imgtool`, `plytool`, `pspec`, `nanovdb2pbrt`, `rgb2spec_opt`, `cyhair2pbrt`) plus `test_zstd` and `pbrt_test`.
- **Dual precision**: FP32 (default) and FP64 (`FLOAT_AS_DOUBLE=1` / `--float-as-double`).

## Architecture

| Layer | Directory | Responsibility |
|---|---|---|
| **1. Runtime & OS/ABI** | `src/sys/` | Custom entrypoints (`start_x86_64.S`, `start_aarch64.S`, `chkstk_win_{x64,arm64}.S`), `PT_TLS`/`CLONE_SETTLS` and OS thread/display backends (`syscall.h`, `tls.c`, `thread.c`, `display.c`, `os_win.c` with PE `__dyn_tls_init` callback, `os_macos.c`), allocator (`mem.c`), formatting (`io_fmt.c`), freestanding `f32`/`f64` libm (`math.c`/`math.h`), `libc_compat.c` (incl. Linux ARM64 IEEE-754 binary128 helpers), Itanium/ARM64/MSVC C++ ABI (`cxx_abi.cpp` incl. MSVC `_Init_thread_*` epoch protocol, `iostream_globals.cpp`). |
| **2. Freestanding std** | `src/zstd/` | Minimal C and C++20 standard library headers replacing host libc/STL headers, plus minimal `gtest/` harness. |
| **3. Codecs & vendored ext** | `src/codec/`, `src/ext/` | Zero-CRT deflate/zlib/gzip (`deflate.c`), OpenEXR reader/writer with metadata (`img_exr.c`, `v4z_exr.h`), Ptex reader/filter (`img_ptex.c`), plus vendored `double-conversion`, `filesystem`, `flip`, `lodepng`, `openvdb/nanovdb`, `qoi`, `rply`, `skymodel`, `stb`, `utf8proc`. |
| **4. Renderer & tools** | `src/pbrt/`, `tools/build.py`, `Makefile`, `tests/test_zstd.cpp` | `v4o`-derived rendering engine, generated SOA headers, shared `#embed` 64³ RGB-to-spectrum LUTs, and 5-target Python builder/Zero-CRT verifier (`pbrt_test` runs with `cwd=out_dir`). |

## Quick Build & Test

```sh
# Linux x64 host (Clang 23 + lld + Full LTO default)
make -C v4z all                    # FP32: 7 CLIs + test_zstd + pbrt_test + Zero-CRT check
make -C v4z FLOAT_AS_DOUBLE=1 all  # FP64

# Individual steps
make -C v4z apps
make -C v4z test
make -C v4z check-zero-crt
make -C v4z clean

# Direct builder (supports --target, --float-as-double, --mode, --only, --lto {full,thin,none},
# --native, --conservative-fp, --test, --check-zero-crt, --compile-only, --llvm-bin, --out-dir, --jobs)
python3 v4z/tools/build.py --target linux-arm64 --lto full --check-zero-crt
python3 v4z/tools/build.py --target windows-x64 --lto full --compile-only
python3 v4z/tools/build.py --target macos-arm64 --lto full --compile-only
```

> **Note:** On Windows and macOS, `src/sys/mem.c` and the OS backend (`os_win.c` / `os_macos.c`) are always compiled as native objects (not bitcode) so PE `.CRT$*`/`.tls$*`/`.rdata$T` metadata and custom entrypoints are never internalized by LTO.

## Supported Targets & Verification Status

| Target | Local Status (Full LTO) | Allowed Runtime Imports | CI Coverage |
|---|---|---|---|
| `linux-x64` | Linked, tested & Zero-CRT OK (FP32 & FP64, 9/9 each) | `NeededLibraries: []` | `build-and-test-v4z`, `v4-synthetic-parity` |
| `linux-arm64` | Cross-linked & Zero-CRT OK (FP32 & FP64, 9/9 each) | `NeededLibraries: []` | `cross-platform-v4z` |
| `windows-x64` | Compile-only OK (136 units + 1 asm), `llvm-nm` `50/50` (`non_imp=0`), 12/12 ABI/TLS defs & `/include:__dyn_tls_init` verified | `kernel32.dll` (+ `ws2_32.dll` for `pbrt`/`pbrt_test`/`test_zstd`) | `cross-platform-v4z` (link + test) |
| `windows-arm64` | Compile-only OK (136 units + 1 asm), `llvm-nm` `50/50` (`non_imp=0`), 12/12 ABI/TLS defs & `/include:__dyn_tls_init` verified | `kernel32.dll` (+ `ws2_32.dll` for `pbrt`/`pbrt_test`/`test_zstd`) | `cross-platform-v4z` (link + test) |
| `macos-arm64` | Compile-only OK (136 units) + local `llvm-link` & `clang -O3` codegen (`pbrt` 48.39s, `test_zstd` 0.69s), `undef` 38/38 `libSystem.B.dylib` | `/usr/lib/libSystem.B.dylib` | `cross-platform-macos` (`mac-v4z`) |

## Binary Sizes

### `v4z` Binaries (Full LTO)

| Binary | Linux x64 FP32 | Linux x64 FP64 | Linux arm64 FP32 | Linux arm64 FP64 |
|---|---:|---:|---:|---:|
| `pbrt` | 49,290,696 B | 49,172,904 B | 47,303,928 B | 47,485,776 B |
| `imgtool` | 41,010,920 B | 41,069,984 B | 40,751,136 B | 40,809,888 B |
| `plytool` | 40,350,392 B | 40,399,624 B | 40,185,040 B | 40,234,832 B |
| `pspec` | 42,790,536 B | 42,838,480 B | 42,718,264 B | 42,769,232 B |
| `nanovdb2pbrt` | 82,416 B | 81,968 B | 77,392 B | 77,520 B |
| `cyhair2pbrt` | 49,720 B | 49,656 B | 43,968 B | 43,904 B |
| `rgb2spec_opt` | 56,080 B | 55,824 B | 53,312 B | 53,248 B |
| `test_zstd` | 83,960 B | 83,896 B | 70,600 B | 70,600 B |
| `pbrt_test` | 51,514,872 B | 51,184,600 B | 49,052,912 B | 49,072,816 B |

### Cross-Port `pbrt` Comparison (Linux x64, unstripped)

Most of every `pbrt` binary (~42.3∼42.9 MB `.rodata`) consists of embedded data tables (`data/rgbspectrum/*.bin` 4 × 9.1 MB = 36.4 MB plus PMJ02/BlueNoise/Sobol LUTs). Likewise, `v4o` and `v4z` `imgtool`/`plytool`/`pspec` stay ~40∼43 MB because they link `libpbrt.a` (pulling in the 36.4 MB RGB-to-spectrum LUTs via `.rodata`), whereas `c` and `ll` link only minimal per-CLI modules (0.2∼4.5 MB).

| Port (FP32) | File Size | `.rodata` | `.text` | `.data` | Dynamic Libs |
|---|---:|---:|---:|---:|---|
| `v4` | 50,682,704 B | 42,879,729 B | 4,730,206 B | 269,536 B | 11 (glibc, libstdc++, OpenEXR, GLX, …) |
| `v4o` (Full LTO + PGO) | 50,416,448 B | 42,863,212 B | 5,605,202 B | 267,520 B | 11 |
| `v4o-base` (Full LTO) | 51,711,008 B | 42,874,396 B | 7,387,199 B | 267,520 B | 11 |
| **`v4z` (Full LTO)** | **49,290,696 B** | **42,701,336 B** | **6,115,870 B** | **1,080 B** | **0 (static Zero-CRT)** |
| `c` (Full LTO + PGO) | 44,194,336 B | 42,269,748 B | 1,861,190 B | 12 B | 0 (Zero-CRT) |
| `ll` (Full LTO + PGO) | 43,787,240 B | 42,289,580 B | 1,457,296 B | 8 B | 0 (static Zero-CRT) |
| `cs` (excl. `.pdb` & .NET) | 48,273,663 B | — | — | — | .NET 11 runtime (`Pbrt.dll` 44,085,760 B) |

## Verification Summary

### Unit Tests & Parity Suites (Full LTO)

| Suite | FP32 | FP64 | Notes |
|---|---|---|---|
| `test_zstd` | 6/6 PASS | 6/6 PASS | Freestanding runtime/STL smoke tests |
| `pbrt_test` | 530/530 PASS | 488/488 PASS | Runs in `cwd=out_dir` (no stray files in `v4z/`) |
| `check_sppm.py` | PASS | PASS | Deterministic (also 0/30 stress fails pre-LTO switch) |
| `check_parity_cli.py` | 104/104 PASS | 104/104 PASS | Synthetic CLI parity |
| `check_film_cli.py`, `check_mesh_cli.py` | PASS | PASS | Film & mesh CLI parity |
| `check_portal_bdpt.py`, `check_transport_cli.py`, `check_surface_cli.py` | PASS | — | Verified FP32 |
| `check_path_parity.py` (pre-switch, identical `math.c`) | 29/48 vs `v4o/build-base` | `fog_point` MAE `1.19e-5` (`+0.019%`) | See libm note below |
| `rgb2spec_opt 64` vs `v4o/build-base` | `scales` 64/64 exact | — | Optimizer convergence variance on `data`; runtime `pbrt` uses `#embed` LUTs |

### Freestanding `libm` (`src/sys/math.c`) vs glibc

`v4z` intentionally keeps its own double-precision-backed `f32` math implementations (`c_logf`, `c_expf`, `c_exp2f`, `c_atanf`, `c_tanf`, `c_expm1`, `c_log1p`, `c_erfc`, `c_cbrt`) rather than matching glibc's 1-ULP `f32` rounding quirks (consistent with [`docs/PRECISION.md`](../docs/PRECISION.md)).

- Example: for `x = 0.9867724180221558f` (`0x3f7c9d1e`), glibc `logf(x)` returns `0xbc5a2ab5`, whereas glibc `(float)log(x)`, Python `math.log(x)`, and `v4z` `c_logf(x)` all return `0xbc5a2ab4`.
- This 1-ULP difference accounts for the expected `check_path_parity.py` deltas on coated BSDF (`cc`/`cd`/`ccmd`/`cdmd`, MAE `9.6e-5∼3.9e-4`) and participating media (`fog_*`/`grid`/`homogeneous`, MAE `5.2e-5∼6.5e-3`); 4-seed FP32 mean RGB deltas stay within `−0.055%∼+0.292%`.

### Real-Scene Spot Checks (`v4z` Full LTO non-PGO vs `v4o/build-base` Full LTO non-PGO)

All four EXRs decoded cleanly in both `v4o/build-base/imgtool info` and `v4z/build/imgtool info` with **0 NaN / 0 Inf** on every channel.

| Scene | spp | Wall (`v4o` / `v4z`) | Render (`v4o` / `v4z`) | Max RSS (`v4o` / `v4z`) | MAE | RMSE | MRSE | Avg Δ |
|---|---:|---|---|---|---|---|---|---|
| `bmw-m6` | 16 | 4.81s / 5.18s (`+7.7%`) | 4.25s / 4.38s (`+3.1%`) | 428 MB / 409 MB (`-4.5%`) | `4.20e-9` | `1.45e-6` | `1.48e-11` | `0%` |
| `head` (3-trial med) | 16 | 1.99s / 2.17s (`+9.0%`) | 1.75s / 1.81s (`+3.4%`) | 345 MB / 324 MB (`-6.2%`) | `1.91e-7` | `4.65e-5` | `1.52e-8` | `-0.00001%` |
| `bunny-cloud` | 16 | 17.17s / 18.51s (`+7.8%`) | 16.41s / 17.73s (`+8.0%`) | 548 MB / 586 MB (`+6.9%`) | `8.00e-6` | `3.98e-4` | `6.64e-7` | `+0.00004%` |
| `pavilion-night` | 4 | 5.23s / 5.46s (`+4.4%`) | 3.49s / 3.37s (`-3.4%`) | 1,700 MB / 1,634 MB (`-3.9%`) | `2.11e-5` | `4.75e-3` | `2.52e-2` | `+0.021%` |

Switching from ThinLTO to Full LTO reduced `head` render overhead from `+15.7%` to `+3.4%` and `bunny-cloud` render overhead from `+13.3%` to `+8.0%` against `v4o/build-base` (identical EXR pixel diffs).
