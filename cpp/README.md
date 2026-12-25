# pbrt-cpp (Zero-CRT C++20)

Standalone Zero-CRT C++20 port of `pbrt-v4` based on [`v4o/`](../v4o/), compiled with Clang 23 (`-nostdlibinc -isystem src/zstd -nostdlib -nodefaultlibs -DNDEBUG -fno-exceptions -fno-rtti -ffp-contract=off -flto=full`).

- **No libc / libstdc++ / libc++ / UCRT / VCRUNTIME**: Linux static ELFs report `NeededLibraries: []` with no `PT_INTERP` or `PT_DYNAMIC`; Windows PEs import only `kernel32.dll` (plus `ws2_32.dll` for `pbrt`, `imgtool`, `plytool`, `pspec`, `pbrt_test`, and `test_zstd`, which pull in `DisconnectFromDisplayServer`); macOS Mach-Os link only `/usr/lib/libSystem.B.dylib`.
- **Default Full LTO + Automatic Release IR PGO**: Matches `v4o/`, `c/`, and `ll/` — Linux uses `-flto=full -Wl,--lto-O3,--icf=safe`, `BUILD_NATIVE ?= 1` on native builds, and automatic static IR PGO (`PGO ?= 1`, training via `tools/pgo.mk` + `tools/profile_writer.c` on `surface.pbrt` and `volume.pbrt`) for native Linux FP32 builds; Windows uses `-flto=full` with `lld-link /OPT:LLDLTO=3 /OPT:REF /OPT:ICF /INCLUDE:_tls_used`; macOS merges bitcode via `llvm-link` + `clang -O3` before linking against native `mem.o`/`os_macos.o` and `-lSystem`.
- **Full CLI & test scope**: All 7 CLIs (`pbrt`, `imgtool`, `plytool`, `pspec`, `nanovdb2pbrt`, `rgb2spec_opt`, `cyhair2pbrt`) plus `test_zstd` and `pbrt_test`.
- **Dual precision**: FP32 (default) and FP64 (`FLOAT_AS_DOUBLE=1` / `--float-as-double`).

## Accuracy-Preserving Optimizations (Beyond `v4o/`)

All optimizations preserve rendering semantics, PDFs, MIS weights, and `-ffp-contract=off` (`cpp` PGO builds match `cpp` non-PGO baselines bit for bit across all tested scenes):

- **Parallel OpenEXR codecs (`src/codec/img_exr.c`, `src/sys/thread.c`, `src/pbrt/util/parallel.cpp`)**: Hooks `sys_parallel_for` / `sys_parallel_nthreads` into `pbrt::ThreadPool` so all EXR ZIP read and write paths execute concurrently while assembling output chunks in deterministic order.
- **Inlined table-driven `f32` libm & `SampleExponential` (`src/sys/math.c`, `src/zstd/cmath`, `src/pbrt/util/sampling.h`)**: 128-entry division-free `f64`-kernel `logf`/`log2f`/`log10f`, 64-entry `expf`/`exp2f`/fast-path `powf`, split `|x| <= 2π` `sinf`/`cosf`, Estrin `atanf`, compiler-builtin elementary ops, plus inline 16-bin Arm `logf` in `SampleExponential`.
- **Zero-CRT allocator, string primitives & STL (`src/sys/mem.c`, `src/sys/tls.c`, `src/zstd/`, `src/pbrt/util/pstd.h`)**: Slab-backed `sys_alloc_aligned` (power-of-2 alignments `<= 4096`), Linux per-thread slab cache (`tcache`), word-wide SWAR `memcmp`/`strlen`/`memchr`, `-DNDEBUG` in Release, zero-copy exact Clinger decimal fast-path `std::from_chars` (single rounding, 0 ULP), `memcpy`/`memmove`/skip-dtor fast paths for trivially copyable `std::vector` and `pstd::vector`, single-lookup `std::unordered_map::operator[]`, Hoare-partition `std::sort`/`nth_element` (introselect), and merge-sort `std::stable_sort`.
- **Linux memory/IO fast paths (`src/pbrt/cpu/aggregates.cpp`, `src/pbrt/parser.cpp`)**: `MADV_HUGEPAGE` via `sys_madvise` on `>= 2 MiB` MBVH8 arrays and zero-copy `sys_mmap` for `>= 16 MiB` `.pbrt` files.
- **Cross-port optimizations ported from `c/`**:
  - `ZSobolSampler` 64-dimension pixel-digit prefix cache (`src/pbrt/samplers.h`).
  - Templated AVX2 16-candidate `FindIntervalSortedFloatLE` (`src/pbrt/util/sampling.h`, `src/pbrt/util/math.cpp`).
  - Parallel 3-coefficient compensated `IntersectBilinearPatch` with deferred `eps`/`t` evaluation (`src/pbrt/shapes.h`).
  - Hoisted `TabulatedBSSRDF` `rho` weights + branch-free 4×4 interior stencil preserving exact product order (`src/pbrt/bssrdf.h`).
  - Fused scalar achromatic `NanoVDBMedium` `RatioTrackAchromatic` & `DeltaTrackAchromatic` tracking (register-local 64³ DDA, zero `FastExp`, leaving `SampleT_majImpl` untouched; `src/pbrt/media.h/.cpp`, `src/pbrt/cpu/integrators.cpp`).

## Architecture

| Layer | Directory | Responsibility |
|---|---|---|
| **1. Runtime & OS/ABI** | `src/sys/` | Custom entrypoints (`start_x86_64.S`, `start_aarch64.S`, `chkstk_win_{x64,arm64}.S`), `PT_TLS`/`CLONE_SETTLS` and OS thread/display backends (`syscall.h`, `tls.c`, `thread.c`, `display.c`, `os_win.c` with PE `__dyn_tls_init` callback, `os_macos.c`), allocator (`mem.c`), formatting (`io_fmt.c`), freestanding `f32`/`f64` libm (`math.c`/`math.h`), `libc_compat.c` (incl. Linux ARM64 IEEE-754 binary128 helpers), Itanium/ARM64/MSVC C++ ABI (`cxx_abi.cpp` incl. MSVC `_Init_thread_*` epoch protocol, `iostream_globals.cpp`). |
| **2. Freestanding std** | `src/zstd/` | Minimal C and C++20 standard library headers replacing host libc/STL headers, plus minimal `gtest/` harness. |
| **3. Codecs & vendored ext** | `src/codec/`, `src/ext/` | Zero-CRT deflate/zlib/gzip (`deflate.c`), OpenEXR reader/writer with metadata (`img_exr.c`, `cpp_exr.h`), Ptex reader/filter (`img_ptex.c`), plus vendored `double-conversion`, `filesystem`, `flip`, `lodepng`, `openvdb/nanovdb`, `qoi`, `rply`, `skymodel`, `stb`, `utf8proc`. |
| **4. Renderer & tools** | `src/pbrt/`, `tools/build.py`, `Makefile`, `tests/test_zstd.cpp` | `v4o`-derived rendering engine, generated SOA headers, shared `#embed` 64³ RGB-to-spectrum LUTs, and 5-target Python builder/Zero-CRT verifier (`pbrt_test` runs with `cwd=out_dir`). |

## Quick Build & Test

```sh
# Linux x64 host (Clang 23 + lld + Full LTO default)
make -C cpp all                    # FP32: 7 CLIs + test_zstd + pbrt_test + Zero-CRT check
make -C cpp FLOAT_AS_DOUBLE=1 all  # FP64

# Individual steps
make -C cpp apps
make -C cpp test
make -C cpp check-zero-crt
make -C cpp clean

# Direct builder (supports --target, --float-as-double, --mode, --only, --lto {full,thin,none},
# --native, --conservative-fp, --test, --check-zero-crt, --compile-only, --llvm-bin, --out-dir, --jobs)
python3 cpp/tools/build.py --target linux-arm64 --lto full --check-zero-crt
python3 cpp/tools/build.py --target windows-x64 --lto full --compile-only
python3 cpp/tools/build.py --target macos-arm64 --lto full --compile-only
```

> **Note:** On Windows and macOS, `src/sys/mem.c` and the OS backend (`os_win.c` / `os_macos.c`) are always compiled as native objects (not bitcode) so PE `.CRT$*`/`.tls$*`/`.rdata$T` metadata and custom entrypoints are never internalized by LTO.

## Supported Targets & Verification Status

| Target | Local Status (Full LTO) | Allowed Runtime Imports | CI Coverage |
|---|---|---|---|
| `linux-x64` | Linked, tested & Zero-CRT OK (FP32 & FP64, 9/9 each) | `NeededLibraries: []` | `build-and-test-cpp`, `v4-synthetic-parity` |
| `linux-arm64` | Cross-linked & Zero-CRT OK (FP32 & FP64, 9/9 each) | `NeededLibraries: []` | `cross-platform-cpp` |
| `windows-x64` | Compile-only OK (136 units + 1 asm), `os_win.o` undef verified | `kernel32.dll` (+ `ws2_32.dll` for `pbrt`/`imgtool`/`plytool`/`pspec`/`pbrt_test`/`test_zstd`) | `cross-platform-cpp` (link + test) |
| `windows-arm64` | Compile-only OK (136 units + 1 asm), `os_win.o` undef verified | `kernel32.dll` (+ `ws2_32.dll` for `pbrt`/`imgtool`/`plytool`/`pspec`/`pbrt_test`/`test_zstd`) | `cross-platform-cpp` (link + test) |
| `macos-arm64` | Compile-only OK (136 units) + local `llvm-link` OK (`62,218,592 B`) | `/usr/lib/libSystem.B.dylib` | `cross-platform-macos` (`mac-cpp`) |

## Binary Sizes

### `cpp` Binaries (Linux x64, Full LTO + Native; FP32 `pbrt` with IR PGO)

| Binary | Linux x64 FP32 | Linux x64 FP64 |
|---|---:|---:|
| `pbrt` (PGO) | 47,734.6 KB (`48,880,264 B`) | 48,035.8 KB (`49,188,688 B`) |
| `pbrt-base` (non-PGO) | 48,148.4 KB (`49,304,000 B`) | — |
| `imgtool` | 40,065.4 KB (`41,026,992 B`) | 40,123.3 KB (`41,086,216 B`) |
| `plytool` | 39,392.7 KB (`40,338,144 B`) | 39,440.7 KB (`40,387,312 B`) |
| `pspec` | 41,793.3 KB (`42,796,336 B`) | 41,837.8 KB (`42,841,944 B`) |
| `nanovdb2pbrt` | 86.0 KB (`88,056 B`) | 85.9 KB (`87,992 B`) |
| `cyhair2pbrt` | 46.1 KB (`47,232 B`) | 46.0 KB (`47,104 B`) |
| `rgb2spec_opt` | 51.9 KB (`53,168 B`) | 51.8 KB (`53,040 B`) |
| `test_zstd` | 111.0 KB (`113,704 B`) | 110.9 KB (`113,512 B`) |
| `pbrt_test` | 50,237.3 KB (`51,442,960 B`) | 49,927.6 KB (`51,125,904 B`) |

### Cross-Port `pbrt` Comparison (Linux x64, FP32, unstripped)

Most of every `pbrt` binary (~42.3∼42.9 MB `.rodata`) consists of embedded data tables (`data/rgbspectrum/*.bin` 4 × 9.1 MB = 36.4 MB plus PMJ02/BlueNoise/Sobol LUTs). Likewise, `v4o` and `cpp` `imgtool`/`plytool`/`pspec` stay ~39∼42 MB because they link `libpbrt.a` (pulling in the 36.4 MB RGB-to-spectrum LUTs via `.rodata`), whereas `c` and `ll` link only minimal per-CLI modules.

| Port (FP32) | File Size (KB) | File Size (Bytes) | Dynamic Libs |
|---|---:|---:|---|
| `v4` | 49,463.9 KB | `50,651,064 B` | 11 (glibc, libstdc++, OpenEXR, GLX, …) |
| `v4o-base` (Full LTO) | 50,499.0 KB | `51,711,008 B` | 11 |
| `v4o` (Full LTO + PGO) | 49,234.8 KB | `50,416,448 B` | 11 |
| **`cpp` (Full LTO + PGO)** | **47,734.6 KB** | **`48,880,264 B`** | **0 (static Zero-CRT)** |
| `c` (Full LTO + PGO) | 43,158.5 KB | `44,194,336 B` | 0 (Zero-CRT) |
| `ll` (Full LTO + PGO) | 42,761.0 KB | `43,787,240 B` | 0 (static Zero-CRT) |

## Verification Summary

### Unit Tests & Parity Suites (Full LTO + Native + IR PGO)

| Suite | FP32 | FP64 | Notes |
|---|---|---|---|
| `test_zstd` | 8/8 PASS | 8/8 PASS | Includes aligned alloc/`tcache`, SWAR string ops, Clinger `from_chars`, containers, sort/select |
| `pbrt_test` | 534/534 PASS | 492/492 PASS | Includes `ZSobolSampler`, `FindIntervalSortedFloatLE`/`SampleExponential`, `BilinearPatch`, `NanoVDBMedium` achromatic tracking |
| `tools/check_release_pgo.py` | PASS | — | Verifies profile data and PGO binary vs `pbrt-base` |
| `check_sppm.py` | PASS | PASS | Deterministic |
| `check_parity_cli.py` | 104/104 PASS | 104/104 PASS | Synthetic CLI parity |
| `check_film_cli.py`, `check_mesh_cli.py` | PASS | PASS | Film & mesh CLI parity |
| `check_portal_bdpt.py`, `check_transport_cli.py`, `check_surface_cli.py` | PASS | — | Verified FP32 |
| `rgb2spec_opt 64` vs `v4o/build-base` | `scales` 64/64 exact | — | Optimizer convergence variance on `data`; runtime `pbrt` uses `#embed` LUTs |

### Freestanding `libm` (`src/sys/math.c`) vs glibc

`cpp` intentionally keeps its own double-precision-backed `f32` math implementations (`c_logf`, `c_expf`, `c_exp2f`, `c_atanf`, `c_tanf`, `c_expm1`, `c_log1p`, `c_erfc`, `c_cbrt`) rather than matching glibc's 1-ULP `f32` rounding quirks (consistent with [`docs/PRECISION.md`](../docs/PRECISION.md)).

- Example: for `x = 0.9867724180221558f` (`0x3f7c9d1e`), glibc `logf(x)` returns `0xbc5a2ab5`, whereas glibc `(float)log(x)`, Python `math.log(x)`, and `cpp` `c_logf(x)` all return `0xbc5a2ab4`.
- All hot `f32` transcendentals (`c_logf`, `c_expf`, `c_sinf`, `c_cosf`, `c_atanf`, `c_atan2f`) compile to 0 external calls (100% inlined) under Full LTO + PGO.

### 3-Trial Alternating A/B Benchmarks (16 threads, seed 0)

Every `cpp-pgo` EXR passed **0 NaN / 0 Inf** and matched `cpp-base` (non-PGO) **bit for bit (`EXACT (0)`)** on all 6 scenes.

| Scene | spp | `v4o-base` | `v4o-pgo` | `cpp-base` | **`cpp-pgo`** | `c-pgo` | `ll-pgo` | `cpp-pgo` vs `v4o-base` (RSS / MAE / FLIP / Avg Δ) |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `bmw-m6` | 16 | 5.63s (4.60s) | 5.65s (4.60s) | 5.54s (4.60s) | **5.14s (4.30s)** | 4.91s | 5.28s | 401.4 vs 419.0 MB · `4.20e-9` · `6.05e-7` · `0%` |
| `head` | 16 | 2.38s (1.80s) | 2.42s (2.00s) | 2.06s (1.60s) | **2.02s (1.70s)** | 2.01s | 2.04s | 316.7 vs 337.1 MB · `1.81e-7` · `1.79e-5` · `-0.00001%` |
| `bunny-cloud` | 16 | 17.77s (16.80s) | 19.69s (18.70s) | 16.66s (15.80s) | **15.65s (14.80s)** | 17.47s | 17.65s | 528.7 vs 535.2 MB · `5.18e-3` · `1.86e-2` · `+0.0025%` |
| `pavilion-night` | 4 | 5.86s (3.70s) | 5.93s (3.70s) | 5.80s (3.60s) | **5.74s (3.60s)** | 5.56s | 8.35s | 1,597.6 vs 1,662.7 MB · `2.11e-5` · `1.75e-4` · `+0.0213%` |
| `sportscar` | 8 | 5.17s (3.90s) | 5.73s (4.10s) | 5.04s (3.90s) | **5.08s (3.90s)** | 4.52s | 6.35s | 1,020.5 vs 1,119.5 MB · `1.11e-5` · `2.16e-4` · `+0.0002%` |
| `explosion` | 8 | 5.33s (5.00s) | 5.92s (5.40s) | 5.37s (4.70s) | **4.81s (4.40s)** | 5.93s | 5.23s | 431.6 vs 442.8 MB · `1.62e-2` · `4.18e-2` · `-0.0270%` |

*(Parentheses show pbrt's reported render phase seconds; `c-pgo` and `ll-pgo` wall times are shown for cross-port reference.)*
