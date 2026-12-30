# pbrt-zig — Zero-CRT Pure-Zig Port of pbrt-v4

Standalone pure-Zig (`0.17.1`) port of [pbrt-v4](https://github.com/mmp/pbrt-v4) with zero C/C++ runtime, zero libc (Linux/Windows), zero external libraries, dual FP32/FP64 precision, and full 7-CLI + 5-target parity.

## Key Properties

- **Strict Zero-CRT across all 5 targets** (cross-compilable from a single host with zero external SDKs):
  - `linux-x64` / `linux-arm64`: static ELF (`NeededLibraries: []`, no `PT_INTERP`, no `PT_DYNAMIC`)
  - `windows-x64` / `windows-arm64`: PE importing only OS DLLs (`KERNEL32.dll`, `ntdll.dll`, optional `ws2_32.dll`; zero UCRT / VCRUNTIME)
  - `macos-arm64`: Mach-O linking only `/usr/lib/libSystem.B.dylib`
- **All 7 CLIs**: `pbrt`, `imgtool`, `plytool`, `pspec`, `nanovdb2pbrt`, `rgb2spec_opt`, `cyhair2pbrt`
- **Dual precision**: default FP32 (`Float = f32`) and FP64 (`-Dfloat_as_double=true` / `FLOAT_AS_DOUBLE=1`, `Float = f64`)
- **The ten rendering integrators** include `volpath` (default), `path`, `simplepath`, `simplevolpath`, `ao`, `randomwalk`, `bdpt`, `lightpath`, `mlt`, and deterministic chunked `sppm`. The `--wavefront` mode uses 8×8 tiles and structure-of-arrays queues.
- **Full feature coverage**: all 13 materials, 13 float + 13 spectrum textures, U8/F16/F32 EWA `MIPMap`, Ptex, OpenEXR (NONE/RLE/ZIPS/ZIP/PIZ/PXR24/B44/DWAA/DWAB, scanline/tiled/multipart, 25-ch GBuffer & Spectral films), PNG/PFM/QOI/TGA/HDR, ASCII/binary/gzip PLY + parallel BFS displacement, NanoVDB + fused achromatic tracking, CWBVH8 + SIMD8 `Tri8`/`AlphaTri8` + `HotCurve` + `HotBLP` + 2-level TLAS/BLAS `HotInstance` + `KdTree` + Vertex Drop (`--compact-meshes`), 2-wide SIMD `LightBVH`, FP64 SAT Portal lights, `TabulatedBSSRDF`, `--format`/`--upgrade`/`--toply`, and `--display-server` (`tev`).
- **Strict accuracy preservation**: Zig strict IEEE-754 float semantics (no implicit FMA contraction), explicit `@mulAdd`, unquantized FP64 CWBVH8 bounds in double mode, and [per-seed RGB comparisons](../docs/V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork) against `cpp/` in both precisions. The earlier 48-case path comparison against `c/` reported bit-for-bit agreement (`MAE = 0`).

The `function` integrator reports mean squared error by sample count for six
test functions. Check the double-precision build with
`python3 tools/check_function.py --double zig/build-double/pbrt` from the repository root.

## Build & Test

Requires Zig `0.17.1` (and Python 3 on first run to generate gitignored `zig/data/*.bin` LUTs from `v4o/src/pbrt/util`).

```sh
# Build all 7 CLIs (FP32 ReleaseFast), verify Zero-CRT, and run full unit tests
make -C zig test

# Build & test FP64 (PBRT_FLOAT_AS_DOUBLE)
make -C zig FLOAT_AS_DOUBLE=1 test

# Debug safety tests (overflow/bounds/leak checks)
make -C zig test-debug
make -C zig FLOAT_AS_DOUBLE=1 test-debug

# Cross-compile & verify Zero-CRT for all 5 targets (35 binaries)
make -C zig check-all-targets

# Direct Zig invocation (after zig/data/*.bin exists)
cd zig
zig build -Drelease -Dcpu=native
zig build test
zig build test -Dfloat_as_double=true
```

## CLI Parity Verification

```sh
python3 tools/check_mesh_cli.py zig/build/pbrt
python3 tools/check_film_cli.py --check-camera-errors zig/build/pbrt
python3 tools/check_portal_bdpt.py zig/build/pbrt
python3 tools/check_sppm.py zig/build/pbrt
python3 tools/check_transport_cli.py zig/build/pbrt
python3 tools/check_function.py zig/build/pbrt
python3 tools/check_surface_cli.py zig/build/pbrt
python3 tools/check_cli_flags.py --port zig zig/build/pbrt
python3 tools/check_parity_cli.py zig/build/pbrt
```
