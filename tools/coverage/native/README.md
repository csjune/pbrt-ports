# Coverage for the C, C++ and Zig CPU renderers

Use Linux x86-64 with x86-64-v3 instructions, Python 3.10+, LLVM 23 and
Zig 0.17.1 for the Zig port. Put the matching `clang`, `clang++`, `ld.lld`,
`llvm-ar`, `llvm-readobj`, `llvm-dis`, `llvm-profdata` and `llvm-cov` on
`PATH`. The C and C++ builds use the Clang profiling archive and headers
from that same distribution. The [CI workflow](../../../.github/workflows/ci.yml)
lists the pinned toolchains.

## Build and check

Run from the repository root. On a fresh checkout, first create the usual
lookup tables for C or Zig with `python3 c/tools/gen_tables.py v4o/src/pbrt/util`
or `python3 zig/tools/gen_tables.py v4o/src/pbrt/util`. Use a new or empty
build directory for each port (`c`, `cpp` or `zig`) and precision (`32` or `64`).

```bash
work=$(mktemp -d)
port=zig
bits=32
build="$work/$port$bits"
python3 -B tools/coverage/native/build.py "$port" "$bits" "$build" --jobs 4
python3 -B tools/coverage/native/check.py "$build"
```

Add `--reference /path/to/ordinary/pbrt` to `check.py` to compare every
decoded RGB byte against an ordinary build of **the same port and precision**.
The check exercises SPPM, path tracing and CPU wavefront rendering. It verifies
finite nonblack images, concurrent writes, merging independent profiles and
rejection of incompatible data. It keeps its profiles outside the measurement.

## Measure

`PBRT_COVERAGE` names a writable profile file. Use an absolute path, since the
[shared runner](../run.py) changes the working directory. Each process updates
that file directly. An unset variable or an incompatible file stops the
instrumented binary with exit status 125. Use fresh paths for independent runs.
Discard the profile after a failed run because early exits also record hits.

```bash
extra=()
if [[ $bits == 64 ]]; then extra=(--fp64); fi
PBRT_COVERAGE="$work/base.raw" python3 -B tools/coverage/run.py "$build/pbrt" \
    --suite baseline --manifest "$work/manifest.json" --jobs 2 "${extra[@]}"
python3 -B tools/coverage/native/report.py "$build" "$work/base.raw" \
    -o "$work/coverage.json" --gaps "$work/gaps.json"
```

Keep the same build for all stages. Set `SCENES` to the
[verified assets](../PRODUCTION.md) and collect the additional tests,
external variants and transport cases separately. The default `--suite all`
combines the three in-tree suites.

```bash
PBRT_COVERAGE="$work/extra.raw" python3 -B tools/coverage/run.py "$build/pbrt" \
    --suite additional --diagnostics --manifest "$work/extra.json" --jobs 2 "${extra[@]}"
PBRT_COVERAGE="$work/production.raw" python3 -B tools/coverage/production.py "$build/pbrt" \
    --scenes "$SCENES" --manifest "$work/production.json" --timeout 2400 "${extra[@]}"
PBRT_COVERAGE="$work/transport.raw" python3 -B tools/coverage/run.py "$build/pbrt" \
    --suite transport --manifest "$work/transport.json" --jobs 2 "${extra[@]}"
python3 -B tools/coverage/native/report.py "$build" "$work/base.raw" "$work/extra.raw" \
    "$work/production.raw" "$work/transport.raw" -o "$work/combined.json" \
    --gaps "$work/combined-gaps.json"
```

Use `--case 'camera/*'` on `run.py` for a smaller workload. To investigate
an individual scene, collect a new profile and report its union with the baseline.

```bash
PBRT_COVERAGE="$work/scene.raw" "$build/pbrt" --nthreads 1 --seed 0 \
    --outfile "$work/scene.pfm" /path/to/scene.pbrt
python3 -B tools/coverage/native/report.py "$build" "$work/base.raw" "$work/scene.raw" \
    -o "$work/scene.json" --gaps "$work/scene-gaps.json"
```

Keep `pbrt`, `build.json` and the Zig `map.json` together. The report validates
the file hashes and the build identity embedded in the profiles. The output
includes totals and file summaries with repository-relative paths. The optional
gap list identifies uncalled functions and partly covered branch sites. A
location can represent several template instantiations or macro expansions.

## What the counts mean

- **C and C++** use Clang source coverage, atomic counters and runtime counter
  relocation. The port builders retain their Linux x64 optimization and math
  settings with LTO disabled. The report includes the renderer under `c/src`
  or `cpp/src/{pbrt,codec,sys}` and the mapped `data/math/cpu` headers.
  `src/sys/mem.c` stays uninstrumented because the profile writer relies on
  its memory primitives during startup. The raw files are standard LLVM
  profiles. Use `llvm-profdata merge -sparse` and `llvm-cov show` with
  `-path-equivalence=/pbrt-ports,"$PWD"` for annotated source.
- **Zig** uses the ReleaseFast frontend with debug locations. LLVM 23 reads
  the pre-optimization bitcode and compiles the instrumented IR at `-O3`.
  Zig links the resulting object and its compiler runtime. Each function
  instance defined in `zig/src`, each emitted basic block and each outcome of
  `br i1` and `switch` (including the default) has an atomic hit marker. The
  entry block also indicates a function hit. The denominator includes emitted
  unreachable blocks and compiler-generated error paths. Inlined operations
  belong to their containing function. `debug_lines` counts distinct
  source rows attached to instructions in visited blocks of the same file.
  This supplemental measure can differ from source-based line coverage.
  The Zig profile contains the 32-byte build identifier followed by one byte
  per block or outcome, with the slot order recorded in `map.json`.
- Both collectors keep the original renderer entry point and use a Linux
  shared mapping established before startup. Each build runs the port's
  Zero-CRT check. Only the renderer executable is measured. Test drivers,
  companion tools, external packages and the collector are excluded.
  Different frontends emit different units, so compare changes within
  the same build and precision.
