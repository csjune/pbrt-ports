# CPU call chains without changing benchmark releases

[Native builds #247](https://github.com/csjune/pbrt-ports/issues/247) ·
[Checks #248](https://github.com/csjune/pbrt-ports/issues/248) ·
[Managed stacks #249](https://github.com/csjune/pbrt-ports/issues/249) ·
[LML helper #8](https://github.com/lml-pkg/lml/issues/8)

These are opt-in diagnostic builds, **not** timing binaries. Use a fresh,
separate build tree. No PGO training, PGO use, BOLT, reduced precision,
fast-math changes, forced native frame pointers or renderer changes are
required. A call chain in a synthetic scene does not establish a bottleneck.

## Build (Linux x86-64)

Use the usual [prerequisites](../README.md#quick-build--test), Python 3.11+,
LLVM 23, Zig 0.17.1 and a bootstrapped checkout of
[LML b03bf74](https://github.com/lml-pkg/lml/tree/b03bf7430b67d57e29c82222604d1b9287dfa5de).
Put the matching tools on PATH. For LL, install the full LLVM development
package including `llvm-config` and the static libraries' dependencies. The
CI slim bundle is not sufficient for this optional tool. Set `LML_UNWIND`
to the absolute path of the checkout's `tools/unwind.py` if `lml` is not
in that checkout's `build/`. Generate the usual LL/Zig input tables first.

From the repository root, FP32:

```sh
make -C c PGO=0 UNWIND=1 apps
python3 cpp/tools/build.py --native --mode apps --only pbrt --unwind --check-zero-crt
make -C ll PGO=0 unwind
(cd zig && zig build -Drelease -Dcpu=native -Dunwind --prefix build)
cmake -S v4o -B v4o/build-diag -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
  -DPBRT_PGO_MODE=OFF -DPBRT_UNWIND=ON
cmake --build v4o/build-diag --target pbrt_exe
```

| Port | FP32 renderer | FP64 changes |
|---|---|---|
| C | `c/build/unwind/pbrt` | add `FLOAT_AS_DOUBLE=1`; use `build-double` |
| cpp | `cpp/build/unwind/pbrt` | add `--float-as-double`; use `build-double` |
| LL | `ll/build/control/unwind/pbrt` | add `FLOAT_AS_DOUBLE=1`; replace `ll/build` with `ll/build-double/project/build` |
| Zig | `zig/build/unwind/bin/pbrt` | add `-Dfloat_as_double=true`; change `--prefix` to `build-double` |
| v4o | `v4o/build-diag/unwind/pbrt` | add `-DPBRT_FLOAT_AS_DOUBLE=ON`; use a second tree such as `build-diag-double` |
| v4 | unchanged `v4/build/pbrt` | unchanged `v4/build-double/pbrt` |

C and cpp enable asynchronous unwind tables. LL copies **ordered** IR inputs
from a freshly built `build/control/pbrt` link, sets async `uwtable` on
non-naked definitions via LLVM, and performs Full LTO without stripping.
The ordinary executable and link stamp are not replaced. Zig retains symbols
and emits async tables. v4o already had adequate tables. On this host,
LLD `-z separate-code` (Zig: page-aligned `.text` via an insertion script)
kept RX pages separate from R data and avoided poor perf/libdw unwinds,
including overlapping-module diagnostics. This is not a general claim about
all ELF consumers. Startup assembly and stack switches can still terminate
chains. No need to make read-only data executable.

## Native smoke test

```sh
python3 -m unittest discover -s tools -p test_unwind.py
python3 tools/check_unwind.py ll/build/control/unwind/pbrt
# Optional comparison with a separately built, matching unprofiled control:
python3 tools/check_path_parity.py ll/build/control/unwind/pbrt \
    ll/build/control/pbrt --exact --seeds 2
```

The first command uses synthetic records, no perf access. The second is a
local, non-timing render of [a 160×112 scene](../tools/unwind.pbrt) using the
verified six physical P-core mask, `cpu_core/cycles/u`, 499 Hz, 2 MiB buffers,
`--user-callchains --call-graph dwarf,32768`. Requires Linux perf with libdw,
GNU readelf and permission for user sampling (`perf_event_paranoid=2` here).
Use `--stack 4096` or `--stack 16384` to investigate truncation. No data or
image is kept. Do not publish raw profiles, stack bytes or JIT maps.

The denominator is nonzero sampled IPs in the renderer, not shared libraries.
Pair `perf script -G` and unwound records by thread, timestamp and IP. Keep
empty unwinds at depth one. Require `.symtab`, ≥95% `.text` FDE coverage
(union, not sum), ≥30 renderer samples, ≥90% with a named leaf and immediate
caller and median depth ≥3. Reject reported lost chunks. A named caller is
not proof that every frame is correct or that inlined calls were recovered.

## Managed smoke test (.NET 11)

Use existing Release apphosts, not a native DWARF build. Set the environment
variable **only** for the recorded process. From the repository root on the
validated host, use an empty private output directory and obtain the map
from the same run. Replace `bin` with `bin-double` for FP64.

```sh
out=$(mktemp -d)
taskset -c 0,1,2,3,6,7 perf record --no-buildid-cache -m 2M -F 499 \
  -e cpu_core/cycles/u --user-callchains --call-graph fp -o "$out/perf.data" -- \
  env DOTNET_PerfMapEnabled=3 cs/src/Pbrt.Cmd/bin/Release/net11.0/Pbrt.Cmd \
  --quiet --nthreads 6 --outfile "$out/out.exr" tools/unwind.pbrt
pid=$(perf script -G -i "$out/perf.data" -F pid | awk 'NR==1 {print $1}')
mv "/tmp/perf-$pid.map" "$out/"
python3 tools/check_unwind.py "$out/perf.data" --jit-map "$out/perf-$pid.map"
```

The offline reader resolves PBRT managed code using `[Pbrt] Pbrt.*` address
ranges even when perf reports `/memfd:doublemapper (deleted)` as unknown.
It rejects a mismatched PID or overlapping managed method ranges. It does
not decode time-dependent address reuse, inline frames or all runtime code.
Only managed PBRT leaves enter this denominator; a hit requires the immediate
caller to resolve to a PBRT method too. Keep the recording and map together
and delete the private directory once finished.

## Validation snapshot (not a benchmark)

Linux x86-64, perf 7.0.14, LLVM 23.1.8. Named callers / eligible samples;
median recorded depth includes the leaf. No reported loss in the final runs.

| Executable | FP32 | FP64 | Median depth 32 / 64 | FDE coverage % 32 / 64 |
|---|---:|---:|---:|---:|
| C | 182/182 | 250/250 | 5 / 5 | 99.70 / 99.71 |
| cpp | 261/261 | 348/348 | 8 / 8 | 99.71 / 99.71 |
| LL | 118/118 | 488/488 | 5 / 6 | 99.71 / 99.71 |
| Zig | 176/176 | 232/232 | 5 / 4 | 99.66 / 99.67 |
| v4o | 170/170 | 191/191 | 13 / 9 | 99.69 / 99.69 |
| v4 reference | 205/205 | 263/263 | 12 / 12 | 99.04 / 99.06 |
| C# FP + map | 465/465 | 654/654 | 19 / 20 | n/a |
| C# DWARF 16 KiB + map | 0/471 | 0/628 | 1 / 1 | n/a |

Zig at 16 KiB initially yielded 222/330 and 271/442. The FP32
`DigitPermTable.build` prologue alone reserves `0x6618` (26,136) bytes plus
saved registers. **32 KiB** was sufficient here. Larger stacks at 997 Hz
could lose chunks; do not assume more stack bytes always help.

### Machine code and correctness

Compared with matched non-PGO controls using `.text` SHA-256 and ordered
`llvm-objdump -d -j .text` mnemonics (not operands). All ten `.text` hashes
differed. These are static counts, **not** retired instructions or timing.

| Port | `.text` byte delta FP32 / FP64 | Mnemonic count delta FP32 / FP64 |
|---|---:|---:|
| C | 0 / 0 | identical sequence / identical sequence |
| cpp | −16 / −16 | −5 / −5 |
| LL | −16 / −16 | −1 / −12 |
| Zig | +287440 / +287968 | +65283 / +65402 |
| v4o | 0 / 0 | identical sequence / identical sequence |

Zig's extra code is also present with `-Dstrip=false` alone: the unstripped
non-unwind controls had the same ordered mnemonics as the diagnostics in
both precisions. Do not substitute these files for benchmark releases.

All five ports passed 51 path checks per precision (510 cases, two seeds,
single-threaded finite FP32 PFM RGB, exact bit comparison against the same
port and precision). This checks **output** precision, not internal FP64
bit identity or cross-port equality. Includes BDPT, MLT and SPPM. C tests (counts ordered FP32, FP64)
passed (216, 220), cpp passed (539, 498 plus 16 codec tests per precision), LL
passed (212, 231; lint and seven packages × five targets), Zig ReleaseFast
tests and v4o `pbrt_unit_test` passed at both precisions. The v4o change
is renderer-link-only. All twelve existing native renderer hashes were
unchanged. The common tool suite passed 55 tests after rebuilding an outdated
local `v4o/build/rgb2spec_opt` from current sources. No change to its algorithm.
