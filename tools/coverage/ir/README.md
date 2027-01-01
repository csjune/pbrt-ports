# Coverage of LL and Minst renderer IR

This Linux x86-64 diagnostic runs the normal CPU renderer with a shared hit
bitmap. It leaves the checkout, release binaries and project build flags
untouched. Only the staged build contains instrumentation.

## Build and check

Start at the repository root with the v4 submodule initialized. Use the
renderer toolchains from the project build instructions, including LLVM 23
(`opt`, `clang`, `ld.lld` and `llvm-readobj`), Python 3.10+, `lml` and, for
Minst, `minst`. Put tools on PATH or set `LML` and `MINST` to absolute paths.
The host must support x86-64-v3. Each build directory must be new or empty.

```sh
tool=tools/coverage/ir
work=$(mktemp -d)
for port in ll minst; do
    for bits in 32 64; do
        build="$work/$port$bits"
        python3 -B "$tool/build.py" --port "$port" --precision "$bits" --out "$build" -j 4
        python3 -B "$tool/check.py" "$build"
    done
done
```

The build first produces an uninstrumented `control`, then checks the map
against LLVM's own reachable block and instruction counts, verifies the
instrumented IR, and links the diagnostic binary with Zero-CRT checks.
`check.py` exercises separate outcomes sharing a destination, PHIs, dead
blocks and early exit. For each supplied build it checks finite, byte-exact
PFM pixels against its control in path and wavefront modes, then compares
parallel profile collection with a union of separate profiles. These checks
use temporary directories and do not add hits to measured workloads.

## Collect and report

Run the generated `pbrt` launcher with the same arguments and working
directory as the control. Use an absolute `IR_COVERAGE_DIR` when a harness
changes directory. Keep the launcher, `profile` and `instrumented` together.
Keep `map.json` for reporting. The staging tree is no longer needed after
the build.

```sh
build="$work/ll32"
IR_COVERAGE_DIR="$work/base" python3 -B tools/coverage/run.py "$build/pbrt" \
    --suite baseline --manifest "$work/base-images.json" --reference "$build/control"
IR_COVERAGE_DIR="$work/extra" python3 -B tools/coverage/run.py "$build/pbrt" \
    --suite additional --diagnostics --manifest "$work/extra-images.json" --reference "$build/control"
python3 -B "$tool/report.py" "$build" "$work/base" -o "$work/base.json"
python3 -B "$tool/report.py" "$build" "$work/base" "$work/extra" -o "$work/extended.json"
IR_COVERAGE_DIR="$work/production" python3 -B tools/coverage/production.py "$build/pbrt" \
    --scenes "$SCENES" --manifest "$work/production-images.json" --timeout 2400 \
    --reference "$build/control"
IR_COVERAGE_DIR="$work/transport" python3 -B tools/coverage/run.py "$build/pbrt" \
    --suite transport --manifest "$work/transport-images.json" --reference "$build/control"
python3 -B "$tool/report.py" "$build" "$work/base" "$work/extra" \
    "$work/production" "$work/transport" --details -o "$work/combined.json"
```

Set `SCENES` to the [verified assets](../PRODUCTION.md). For FP64, select
the double build and pass `--fp64` to each invocation of `run.py` and
`production.py`. Use fresh profile directories for each precision. The
default `--suite all` combines baseline, additional and transport cases.
To restrict the baseline to a subset,
add a filter such as `--case 'shadow/quad/path/bvh/*'`.

Each launch adds hits to a file keyed by port, precision, input IR, lockfile
and map. Start with a new directory for an independent measurement. Linux
`MAP_SHARED` via lml/core and atomic byte stores allow simultaneous workers
and retain hits on error paths. The launcher reserves descriptor 198.
Wait for all processes to finish before reporting. Check command exit
statuses separately. A failed or interrupted command can leave partial hits.
The reporter requires a valid matching file in every supplied directory
and merges the selected maps with logical OR.

## Scope

- Only production modules in the Linux x86-64 renderer target are measured.
  The denominator includes functions never called by the selected workload.
  External lml packages, other tools and test entry points are excluded.
- LL uses the local lml package graph. FP32 measures authored IR. FP64
  measures generated IR under `ll/build-double/project`. Paths are grouped
  by the corresponding module under `ll/`.
- Minst measures the emitted `src/app.ll` before optimization. Symbol names
  resolve to function declarations in `minst/src`. Compiler helpers and
  startup code are excluded. The compiler does not supply a mapping from
  IR instructions to individual Minst source lines.
- `functions` counts entered functions, `blocks` counts entered basic blocks,
  and `branches` counts distinct `br i1` outcomes plus each `switch` case
  and its default. `full_decisions` counts decisions with every arm taken.
  Unconditional jumps and `select` instructions are excluded from branches.
  A function's statically unreachable blocks do not contribute.
- `ir_instructions_in_blocks` weights reached blocks by their instruction
  count. An early-exiting call can skip later instructions within that block.
  This metric does not measure individual statement execution.
- `--details` adds per-function gaps. Block and branch positions refer to
  pre-instrumentation IR. For Minst, `declaration` points to the original
  source function. For LL, it points to that precision's IR definition.

Compare results for the same port, precision and build. The representations
and their denominators differ across languages and precisions.
