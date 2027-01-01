# pbrt-ports

Ports and optimized implementations of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s spectral CPU & Wavefront renderer and companion CLI tools.

## Ports & Upstream Reference

| Directory | Language / Runtime | Summary | Docs |
|---|---|---|---|
| [`v4/`](v4/) | **C++ (`mmp/pbrt-v4`)** | Upstream reference submodule (`csjune/pbrt-v4`) | [pbrt-v4](https://github.com/mmp/pbrt-v4) |
| [`cs/`](cs/) | **C# (.NET 11 / C# 15)** | C# CPU & Wavefront port | [cs/README.md](cs/README.md) |
| [`v4o/`](v4o/) | **C++20 (Clang Full LTO)** | Optimized standalone C++20 fork | [v4o/README.md](v4o/README.md) |
| [`cpp/`](cpp/) | **Zero-CRT C++20 (Clang 23 Full LTO + PGO)** | Zero-dependency (`NeededLibraries: []`) standalone C++20 port based on `v4o/` | [cpp/README.md](cpp/README.md) |
| [`c/`](c/) | **Zero-CRT C23 (Clang 23 Full LTO)** | Zero-dependency (`NeededLibraries: []`) standalone C23 port | [c/README.md](c/README.md) |
| [`ll/`](ll/) | **Pure Zero-CRT LLVM IR (`lml`)** | Zero-dependency (`NeededLibraries: []`) LLVM IR port | [ll/README.md](ll/README.md) |
| [`zig/`](zig/) | **Zero-CRT Zig (`0.17.1`)** | Zero-dependency (`NeededLibraries: []`) pure-Zig port | [zig/README.md](zig/README.md) |
| [`minst/`](minst/) | **Zero-CRT [Minst](https://github.com/csjune/minst-lang)** | CPU renderer and six command-line tools in Minst, with the compiler runtime and [lml packages](https://github.com/lml-pkg) | [minst/README.md](minst/README.md) |

- **Dual precision:** All eight implementations support both default FP32 and FP64 (`PBRT_FLOAT_AS_DOUBLE` / `FLOAT_AS_DOUBLE=1`).
- **Mesh compaction:** All seven ports enable [Vertex Drop](docs/OPTIMIZATIONS.md#render-time-mesh-compaction) (`--compact-meshes`) by default for eligible CPU meshes; pass `--no-compact-meshes` to retain indexed positions (not applicable to `v4/`).

## Supported Targets

[CI](.github/workflows/ci.yml) and [Minst](.github/workflows/minst.yml) check Linux
and Windows on x64 and ARM64. They select affected ports on pushes to `master`
and pull requests. Both also support manual runs.
To check all seven ports on Apple silicon, open
[macOS](https://github.com/csjune/pbrt-ports/actions/workflows/macos.yml)
in GitHub Actions and select **Run workflow**. This workflow runs only on request.

| Target | `c` (Zero-CRT C23) | `ll` and `minst` (Zero-CRT LLVM 23) | `cpp` (Zero-CRT C++20) | `zig` (Zero-CRT Zig) | `v4o` (C++20) | `cs` (.NET 11) |
|---|---|---|---|---|---|---|
| `linux-x64` | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | Clang 23 Full LTO + PGO | .NET 11 |
| `linux-arm64` | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | Static zero-libc ELF (`NeededLibraries: []`) | CMake + Ninja | .NET 11 |
| `windows-x64` | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | Zero-CRT PE (`kernel32.dll` / `ntdll.dll` / optional `ws2_32.dll`) | MSVC + Ninja | .NET 11 |
| `windows-arm64` | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | `/NODEFAULTLIB` PE (`kernel32.dll` + optional `ws2_32.dll`) | Zero-CRT PE (`kernel32.dll` / `ntdll.dll` / optional `ws2_32.dll`) | MSVC + Ninja | .NET 11 |
| `macos-arm64` | `-nostdlib -lSystem` Mach-O (`libSystem.B.dylib` only) | `-nostdlib -lSystem` Mach-O (`libSystem.B.dylib` only) | `-nostdlib -lSystem` Mach-O (`libSystem.B.dylib` only) | Mach-O (`libSystem.B.dylib` only) | AppleClang + Ninja | .NET 11 |

## Quick Build & Test

For call-chain analysis without training, see [isolated profiling builds and verification](docs/UNWIND.md).

Native Linux Release builds of `v4o/`, `cpp/`, `c/`, and `ll/` use Full LTO + [automatic PGO](tools/README.md#automatic-release-pgo) (LLVM 23 toolchain with `llvm-profdata` and the compiler-rt profile library; BOLT stays off). `cs/` uses .NET Dynamic PGO; `v4/` is the upstream reference.

### C# (.NET 11)
```sh
cd cs
dotnet test Pbrt.sln -c Release
dotnet test Pbrt.sln -c Release -p:PbrtFloatAsDouble=true
```

### Optimized C++20 (`v4o/`)
```sh
cmake -S v4o -B v4o/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
ninja -C v4o/build pbrt imgtool pbrt_test
ctest --test-dir v4o/build -R '^pbrt_unit_test$' --output-on-failure
```

### Zero-CRT C++20 (`cpp/`, Clang 23+)
```sh
make -C cpp all                                           # FP32 (7 CLIs + tests + Zero-CRT)
make -C cpp FLOAT_AS_DOUBLE=1 all                         # FP64
```

### Zero-CRT C23 (`c/`, Clang 23+)
```sh
cd c
python3 tools/gen_tables.py ../v4o/src/pbrt/util          # gitignored PMJ02/BlueNoise/Sobol LUTs
make -j apps test check-zero-crt                          # FP32 (add FLOAT_AS_DOUBLE=1 for FP64)
python3 tools/build.py --mode all --test --check-zero-crt # all 5 targets (incl. Windows)
```

### Zero-CRT LLVM IR (`ll/`, LLVM 23+ & [`lml`](https://github.com/lml-pkg/lml))
```sh
cd ll
python3 tools/gen_tables.py  # gitignored PMJ02/BlueNoise LUTs from v4/
lml lint && lml test
make                         # Linux Full LTO + IR PGO (add FLOAT_AS_DOUBLE=1 for FP64)
```

### Zero-CRT Zig (`zig/`, Zig 0.17.1)
```sh
make -C zig test                   # FP32 (7 CLIs + Zero-CRT + unit tests; auto-generates LUTs)
make -C zig FLOAT_AS_DOUBLE=1 test # FP64
make -C zig check-all-targets      # cross-compile & verify Zero-CRT across all 5 targets
```

### Zero-CRT Minst (`minst/`, LLVM 23)

Use the [pinned Minst and lml toolchains](minst/README.md) on your path. The build reads the sample tables from the `v4` submodule. It compiles all PBRT code from Minst sources.

```sh
git submodule update --init v4
python3 minst/tools/build.py all
python3 tools/check_minst_cli.py --check-libraries minst/build
python3 minst/tools/build.py all --double
python3 tools/check_minst_cli.py --check-libraries --fp64 minst/build-double
```

## Documentation & Tools

- [docs/CPU_PARITY.md](docs/CPU_PARITY.md) — Current CPU regression results, test-only reference fixes and remaining differences
- [docs/CPU_COVERAGE.md](docs/CPU_COVERAGE.md) — Measured CPU coverage in both precisions, remaining gaps and the [observatory scene](scenes/observatory/README.md)
- [docs/CPU_PREFLIGHT.md](docs/CPU_PREFLIGHT.md) — Previous seven-way correctness checks (no timing)
- [docs/PRECISION.md](docs/PRECISION.md) — Numerical precision & parity policy (FP32 & FP64)
- [docs/OPTIMIZATIONS.md](docs/OPTIMIZATIONS.md) — Cross-port optimization matrix
- [docs/V4_PARITY_TESTS.md](docs/V4_PARITY_TESTS.md) — CLI parity harnesses and defect-to-test index
- [tools/README.md](tools/README.md) — Automatic Release PGO, manual LLVM profiles, and the [guarded 7-way benchmark runner](tools/README.md#guarded-seven-way-benchmark)
- [data/rgbspectrum/README.md](data/rgbspectrum/README.md) — Shared embedded 64³ RGB-to-spectrum LUTs

## License

Licensed under the Apache License 2.0, the same as `pbrt-v4`, except for files derived from third-party code (see [LICENSE.txt](LICENSE.txt) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)).
