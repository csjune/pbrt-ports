# Optional LLVM profiles (Linux x86-64, LLVM 23)

Use the same LLVM installation for the compiler, linker, `opt`, `llvm-profdata`
and `llvm-readobj` / `llvm-nm`. Run from the repository root after generating the normal
[C](../c/README.md) or [LL](../ll/README.md) lookup tables. The ordinary
`pbrt` executable is never replaced. Train on representative scenes, then
check **different** scenes against the ordinary build with identical render
settings. See the [measured limitations](../OPTIMIZATIONS.md#profile-guided-builds).

## IR instrumentation: C and LL

```bash
# Prepare the port(s) you want. Use a fresh build directory for C (Full LTO by default).
make -C c BUILD=build/profile -j build/profile/pbrt build/profile/pbrt.objects
(cd ll && lml lint && lml build)

# Choose one pair:
port=c;  dir=c/build/profile
# port=ll; dir=ll/build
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
normal build or the published five-way benchmark.
