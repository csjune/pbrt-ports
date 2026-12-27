# CPU profiling and benchmark tools

For isolated Linux call-chain builds, perf regression checks and .NET JIT maps, see [CPU call chains](../docs/UNWIND.md).

For the timing protocol and dry run, see [Guarded seven-way benchmark](#guarded-seven-way-benchmark).

## LLVM memory link checks (no PGO)

With LLVM 23 and LLD on PATH, from the repository root:

```sh
python3 tools/check_memory_libcalls.py c
python3 tools/check_memory_libcalls.py cpp
```

These Linux-hosted tests cross-compile the freestanding memory primitives
for x64 and ARM64 ELF and COFF. They check optimized call edges and run
implicit-libcall links with a missing runtime, an object and an ordinary
bitcode archive under Full and local ThinLTO. The probes have no OS startup
code and must not be executed. Run each port's native unit tests separately
for byte, return-pointer and allocator checks. See the [runtime audit](../docs/LLVM23.md#native-memory-runtime-audit).

## CPU memory checks (no PGO)

From the repository root, with Clang 23, its ASan runtime and `llvm-extract`:

```sh
python3 tools/check_strlen.py c
python3 tools/check_strlen.py cpp
```

On Linux, run each **unprofiled** precision of C, cpp, LL and Zig separately:

```sh
python3 tools/check_memcheck.py "$CHECKED_PBRT" --regular "$REGULAR_PBRT"
```

`CHECKED_PBRT` must retain symbols and use instructions supported by your
Valgrind. `--valgrind` accepts an absolute path to a separate installation.
Use [diagnostic unwind builds](../docs/UNWIND.md) with a compatible CPU
baseline. For example, C on x64 can use `PGO=0 UNWIND=1 BUILD_NATIVE=0`.
With Valgrind 3.22, some LLVM 23 native instructions and even VEX `vmovq`
forms in optimized FP64 builds were not decoded. Use a separate **diagnostic**
compile (x86-64-v3, `-O1 -fno-vectorize -fno-slp-vectorize`, no LTO) in
that case; do not disable explicit FMA, relax FP semantics or change release
settings. A SIGILL is not a clean Memcheck run.

The tool checks one and multiple triangle candidates, a larger 544-triangle
BVH, tabulated subsurface scattering, a homogeneous medium, and Wavefront
separately. Each 8×8 control uses one worker, seed 0, 2 spp and a relative
input filename. Require normal exit, zero Memcheck errors, finite RGB and
bit-identical PFM pixels with and without Memcheck. The optional regular
build is compared separately and any channel differences are reported.
This is not leak or race detection; custom arenas do not expose per-object
redzones to Memcheck, and the BVH input does not assert a maximum stack depth.

## Automatic Release PGO

Profile-guided optimization (PGO) uses execution counts to guide compiler
decisions such as inlining and branch layout. After the usual table generation
steps in the port READMEs, these builds train `pbrt` **by default**:

| Renderer | Release build | Unprofiled control |
|---|---|---|
| [C](../c/README.md) | `make -C c -j apps` | `make -C c PGO=0 build/pbrt` |
| [C++ (Zero-CRT)](../cpp/README.md) | `make -C cpp all` | `make -C cpp PGO=0 all` |
| [LL](../ll/README.md) | `make -C ll` | `make -C ll PGO=0` |
| [v4o](../v4o/README.md) | Native Linux Clang 18+ single-config Release, `PBRT_PGO_MODE=AUTO` | `-DPBRT_PGO_MODE=OFF` |

Use Python 3 and matching Clang, `llvm-profdata` and compiler-rt profile
library. C and LL also use `opt`, `llvm-nm`, `llvm-readobj` and `ld.lld`
from LLVM 23. LL requires the `lml-link-v2` stamp; plain `lml build` skips
PGO. For a new compiler, architecture or build configuration use a fresh
directory. C's `LTO=0` disables PGO; its Full and ThinLTO builds support it.

1. Build a separate training renderer with atomic LLVM IR counters.
2. [Train locally](train_pgo.py) on [surface](pgo/surface.pbrt) and
   [volume](pgo/volume.pbrt) at 4 spp, one thread, seed 0. Each scene gets a
   separate raw file in a fresh temporary directory. No downloads, benchmarks or host profile changes.
3. Merge the two raw files into `build/pgo/train.profdata`. Reuse it until
   training inputs change. An unsuccessful training step fails the build.
4. Build the final `build/pbrt` **without counters**. It does not read a
   profile at runtime, collect user data or run BOLT. Only distribute the final
   renderer, not the trainer, profiles or build directory. Profiles may contain
   local source paths. See [validation and limitations](../docs/OPTIMIZATIONS.md#profile-guided-builds).

## Optional LLVM profiles (Linux x86-64, LLVM 23)

Use the same LLVM installation for the compiler, linker, `opt`, `llvm-profdata`
and `llvm-readobj` / `llvm-nm`. Run from the repository root after generating the normal
[C](../c/README.md) or [LL](../ll/README.md) lookup tables. The ordinary
`pbrt` executable is never replaced. Train on representative scenes, then
check **different** scenes against the ordinary build with identical render
settings. See the [measured limitations](../docs/OPTIMIZATIONS.md#profile-guided-builds).

## IR instrumentation: C and LL

```bash
# Prepare the port(s) you want. Use a fresh build directory for C (Full LTO by default).
make -C c BUILD=build/profile PGO=0 -j build/profile/pbrt build/profile/pbrt.objects
(cd ll && lml lint && mkdir -p build/profile && lml build --lto full -o build/profile/pbrt)

# Choose one pair:
port=c;  dir=c/build/profile
# port=ll; dir=ll/build/profile
python3 tools/profile.py "$port" --build "$dir" --generate

# Supply your own scenes. Use a distinct profile for every process.
"$dir/pbrt-gen" --spp 4 --outfile "$dir/train1.exr" scene1.pbrt 9>"$dir/train1.profraw"
"$dir/pbrt-gen" --spp 4 --outfile "$dir/train2.exr" scene2.pbrt 9>"$dir/train2.profraw"
llvm-profdata merge "$dir/train1.profraw" "$dir/train2.profraw" -o "$dir/train.profdata"
python3 tools/profile.py "$port" --build "$dir" --use "$dir/train.profdata"
"$dir/pbrt-pgo" --outfile "$dir/check.exr" held-out.pbrt
```

`--generate` instruments pre-link bitcode with atomic edge counters. Training
alone links the buffer API from Clang's `libclang_rt.profile.a`. The
[writer](profile_writer.c) sends the raw profile to **file descriptor 9**
before `_start` exits. A missing descriptor, write error or profile larger
than 16 MiB fails the training run. `--use` starts again from the original
objects; neither the writer nor the profiling runtime is linked. All modes
reject shared library dependencies and check that the writer and counter
symbols are present only during training.

The C object list comes from the renderer target, not a scan of the build
cache. The relinker reads the C build's LTO mode; for ThinLTO, add `LTO=thin`
to the `make` command. Regenerate `pbrt.objects` after changing modes.
LL expects the pinned CLI's `lml-link-v2` stamp and native Full LTO.
LML's `--profile` takes a **sample** profile, not this instrumentation data.
Do not mix profiles across ports or reuse them after changing code, toolchain
or build settings. For C++, use the [CMake hooks](../v4o/README.md#optional-pgo-build-example-clang).

## BOLT: separate layout experiment

BOLT (Binary Optimization and Layout Tool) rewrites machine-code layout after linking. It is **not** part of the default build.

Prepare **one** input, with relocations and symbols. C and LL use static
linking here. Compare the rewrite against **that exact input** with the same
profile and link mode; a PIE or a different PGO build is not a control.

```bash
# C or LL with port and dir set as above:
python3 tools/profile.py "$port" --build "$dir" --relocs
base="$PWD/$dir/pbrt-relocs"

# Or combine PGO and BOLT: start with the merged profile from above.
python3 tools/profile.py "$port" --build "$dir" --use "$dir/train.profdata" --relocs
base="$PWD/$dir/pbrt-pgo-relocs"
```

For v4o, use a **separate** Release build with `-DPBRT_BOLT_RELOCS=ON` and
`PBRT_PGO_MODE=OFF` or [USE](../v4o/README.md#optional-pgo-build-example-clang).
Set `base` to the absolute path of its `pbrt`. The option applies only to
that executable. Neither `--generate --relocs` nor `GENERATE` with
`PBRT_BOLT_RELOCS` is supported. Never run BOLT on a PGO training binary.
The BOLT profile must be collected **after** the PGO link, not reused from
an ordinary build. `python3 tools/test_profile.py` checks the C/LL link modes
with synthetic counts on LLVM 23; it does not train or render.

The following Bash example uses BOLT instrumentation instead of `perf`.
The freestanding programs have no CRT finalizer, so use periodic cumulative
snapshots. Allow time for the last snapshot and check the profile before
rewriting. Repeat with separate profile names and use `merge-fdata` to train
on multiple scenes.

```bash
set -e
work=$(mktemp -d "$(dirname "$base")/bolt.XXXXXXXX")
rt=$(dirname "$(command -v llvm-bolt)")/../lib/libbolt_rt_instr.a
opts=()
if ! llvm-readelf -l "$base" | grep -q INTERP; then
    opts=(--instrumentation-sleep-time=1 --instrumentation-no-counters-clear)
fi
llvm-bolt "$base" --instrument -o "$work/train" "${opts[@]}" \
    --runtime-instrumentation-lib="$rt" --instrumentation-binpath="$work/train" \
    --instrumentation-file="$work/train.fdata"
"$work/train" --spp 4 --outfile "$work/train.exr" scene1.pbrt
sleep 2
test -s "$work/train.fdata"
llvm-bolt "$base" --data="$work/train.fdata" -o "$work/pbrt-bolt" \
    --reorder-blocks=ext-tsp --reorder-functions=cdsort --split-functions --split-all-cold
llvm-readobj --needed-libs "$work/pbrt-bolt"
```

The measurements used `--reorder-functions=hfsort+`; LLVM 23 recommends
`cdsort` instead of that deprecated spelling. Use the **same** `base` for instrumentation and rewriting. Only time the
uninstrumented binaries. No profile or rewritten binary is part of the
normal build or the guarded seven-way benchmark.

## Guarded seven-way benchmark

[`bench.py`](bench.py) runs the 19-scene `pbrt-v4-scenes` suite with fixed sample counts.
**Planning is the default.** The following example only prints the plan. Use
fresh, uninstrumented Release builds. Pass paths to the binaries you actually
want to compare, including a separately built upstream `v4` with its `imgtool`.

```bash
python3 tools/bench.py --scenes /path/to/pbrt-v4-scenes \
  --v4 /path/to/upstream-build/pbrt --v4o v4o/build/pbrt \
  --cs cs/src/Pbrt.Cmd/bin/Release/net11.0/Pbrt.Cmd.dll \
  --c c/build/pbrt --ll ll/build/pbrt --cpp cpp/build/pbrt \
  --zig zig/build/pbrt --out /path/to/new-results
```

- The plan requires all seven binaries. For one mesh mode the default is
  19 × 7 = 133 warmups in a continuous run, then 665–931 measured renders.
  Seven rounds cover every starting position; five rounds cover five positions.
  A five-renderer checkpoint is **not** compatible: use a new output directory.
- Add `--execute` **only on an otherwise idle machine**. No builds, training
  or BOLT rewriting are performed. The runner uses the supplied binaries as
  built; the native Release instructions above already include PGO. The .NET
  runtime's Dynamic PGO remains a separate mechanism.
- Vertex Drop is **on by default**. The runner passes `--compact-meshes` to
  all six ports, never to upstream `v4`. For the other condition, pass
  `--no-compact-meshes` and use a new output directory. Both modes are explicit
  in the recorded commands; use matching binaries and flags when resuming.
- Requires Linux, Python 3.11+, `pidfd_open`, `powerprofilesctl`,
  `systemd-inhibit` (logind), `/bin/cat`, readable
  `/proc`, CPU temperature, frequency and hardware throttle counters in
  `/sys`. This targets the Intel benchmark host. Missing telemetry or failure
  to enter `performance` stops the run.
- **Official default: six threads on six physical P-cores** (CPUs
  `0,1,2,3,6,7` on the reference i9-12900K). The same affinity and `--nthreads 6`
  apply to warmups and timed runs for all seven renderers. The runner checks
  Linux's Intel P-core mask (`/sys/bus/event_source/devices/cpu_core/cpus`),
  the allowed affinity and distinct package/core IDs. Missing cores, duplicate
  SMT siblings or unverifiable topology stop the run; it never substitutes
  other CPUs or silently changes the thread count.
- For **separate experiments** on a different mask, pass an explicit
  comma-separated `--cpus` list of available P-core CPU IDs. The renderer
  thread count follows the list length. Always use a fresh output directory
  when the CPU set changes; do not resume or pool measurements across masks.
- Before changing power or cooling, require a temporary `idle:sleep` block
  inhibitor. Keep it through rollback and refuse unprotected execution if the
  helper fails. This does not edit desktop power settings. A forced suspend
  can bypass inhibition; a jump over 100 ms in `CLOCK_BOOTTIME` relative to
  `CLOCK_MONOTONIC` resets the idle window or rejects the affected attempt.
- The runner checks the profile before and after each process
  and restores the original profile and affinity on normal exit, errors,
  Ctrl+C, SIGHUP or SIGTERM. SIGKILL and power loss cannot be caught.
- Before **each scene** and after a rejected attempt, require 60 consecutive
  seconds of at least 95% host idle time (five-minute timeout). During renders,
  sample about once a second and at exit. Reject on swap traffic, a throttle
  counter increment, or external work above half a logical CPU. The guard
  compares visible task CPU deltas with host busy time minus renderer CPU
  time, allowing a 0.25 s minimum accounting window and 0.1 CPU-seconds of
  skew on the host estimate. Retry twice at most. A dropped attempt never
  enters the summary. This is interference detection, not CPU isolation;
  brief bursts, memory contention and changes between samples can go unnoticed.
- One 1-spp warmup per program and scene, then at least five measured rounds
  (`--runs`, default 5). Rotate first position each round. If any wall or
  render sample CV exceeds 3%, extend the whole scene to at least seven
  rounds. Keep all valid samples, even when the final spread remains high.
  Renderers are launched serially with seed 0. Every accepted timed EXR is
  retained under `accepted/`; the final copy per scene/engine is checked
  for finite RGB. Upstream `imgtool`
  compares RGB with `v4` outside the timed interval. Missing metadata or failed
  comparisons stop the run rather than silently reporting zero error.
- `results.json` is checkpointed per completed scene. It contains per-run wall
  and EXR render seconds, medians, sample standard deviations and CVs (fractions),
  peak RSS in KiB, and signed mean differences (percent), MAE and FLIP.
  `samples.jsonl` includes warmups, rejected attempts, CPU and memory samples,
  clocks, temperatures and rejection reasons. **Keep these files local**:
  they can include absolute paths, process IDs and scene details.
- Stop with Ctrl+C or SIGTERM. Restart with the same command plus `--resume`.
  Each `accepted/<scene>.json` is atomically updated after a successful timed
  render and includes the EXR hash. An interrupted render never counts. A
  partial scene rechecks saved EXRs, waits for idle and repeats warmups before
  the first missing render in the original rotation. Completed scenes are
  skipped. Allow disk space for up to seven images per scene and engine plus
  the final copy. A mismatch in Git revision, commands, CPU mask,
  run count, binary hashes or top-level scene files prevents resumption. Keep
  the host, runtime, environment and referenced assets unchanged; the manifest
  does not hash every external texture or shared library.

### Optional OpenLinkHub cooling

The runner does not discover or change cooling devices by default. To opt in,
create `~/.config/pbrt-ports/openlinkhub.json` **on the benchmark host only**.
Use the controller ID and the individual speed-channel numbers from the local
OpenLinkHub API. For example, for a pump on 0 and fans on 1 and 2:

```json
{"deviceId": "REPLACEWITHCONTROLLERID", "channelIds": [0, 1, 2]}
```

Create a `Benchmark` speed profile in OpenLinkHub first: a single fixed
100% fan and pump range with Zero RPM disabled. The runner uses the local
OpenLinkHub 0.9.7 API at `127.0.0.1:27003`. It never edits profile definitions.
Planning, completed runs and validation-only steps do not contact the controller.
With `--execute`, before the first idle wait the runner saves each selected
channel's current profile, assigns `Benchmark` if needed and checks the active
profiles. It checks again before and after every warmup and timed render, outside
the timed interval. A missing or invalid profile, unavailable controller or
unexpected assignment stops the run. The manifest records the cooling condition;
do not mix samples taken with and without it.

Normal exit, step boundaries, errors and handled signals restore the previous
profiles, not a hard-coded default. A channel already changed to another profile
(e.g. an emergency override) is not overwritten. If OpenLinkHub or individual
channels are still reappearing after resume, recovery retries with backoff for
about a minute, checking the assignments after each pass. When using a systemd
service, allow time for recovery (e.g. `TimeoutStopSec=120s`) and use the
`--restore` command below as `ExecStopPost` for another chance after a crash.
After a hard kill or failed restore, keep the configuration and the local snapshot in
`~/.local/state/pbrt-ports/restore-cooling.json`. With OpenLinkHub available,
run `python3 tools/bench_cooling.py --restore` to retry without rendering.
The next measurement also retries pending recovery before taking a new snapshot.

### Short benchmark steps

Append `--step` to the example above to preview the **next round only**.
Use these suffixes with the same paths, CPU list, sample settings and mesh mode:

| Suffix | Action |
|---|---|
| `--step --execute` | Create a new run and measure at most the first round. |
| `--step --resume` | Preview the next round in an existing run without executing it. |
| `--step --resume --execute` | Finish at most that round, restore cooling and power profiles, then exit. |
| `--step 5 --resume --execute` | Same, with a five-minute soft budget instead of ten. |

One round is one timed render per engine for a single scene. A partially saved
round finishes only its missing engines, in rotation order. Each invocation
that needs renders repeats the idle check and all seven warmups. This adds
setup time compared with continuous mode; it does **not** reduce spp, alter
repetitions or skip CV extensions. At the default five rounds, one mesh mode
needs 95–133 rounds, not counting retries or interruptions. The plan's
`min_runs` is for the entire mode; `next_step.remaining` lists only this
step's timed engines. An empty list means validation only; `next_step: null`
means all scenes are validated.

The optional budget is in whole minutes (minimum two), including idle checks,
warmups and retries. Once it expires, no new render starts. An in-flight
render or final validation may finish later; a slow valid sample is never
dropped to meet the budget. If warmups alone exhaust the budget, use a
longer step. Keep `--step` on **every** invocation: `--resume --execute`
without it continues through all remaining scenes. No step starts the next
scene automatically, even when it finishes validation early.

Run `python3 -m unittest discover -s tools -v` for the guard, parser, scheduler,
checkpoint and profile tests. These tests do not change the power profile or
render scenes. The synthetic profile links require the full LLVM 23 toolchain.
