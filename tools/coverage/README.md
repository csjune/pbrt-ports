# CPU renderer coverage

See the [measured results](../../docs/CPU_COVERAGE.md) for all eight
renderers in FP32 and FP64, the file-level gaps and the RGB digests.
The [full-size scene comparison](../../docs/CPU_PARITY.md#eight-renderer-scene-comparison)
records which original inputs were rerun and which results were reused.

Use a separate Linux x86-64 build for each renderer and precision. Profiles
are for the renderer CLI, including the CPU wavefront implementation. They
do not measure CUDA, companion tools, or the unit-test binaries. Coverage
shows which paths ran. Use the [parity checks](../../docs/V4_PARITY_TESTS.md)
to test correctness, including their extra controls, replays, and seed checks.

- [Freestanding C, C++ and Zig](native/README.md) use dedicated builds.
- [LL and Minst](ir/README.md) collect hits in the pre-optimization IR.
- [Public scene variants](PRODUCTION.md) exercise six additional camera,
  estimator and sampler combinations with a pinned set of external assets.

## Shared workload

[run.py](run.py) invokes the renderer once per primary case and seed in
[render_cases.py](../render_cases.py), with one render thread per process.
It checks the data window, payload length, finite values, expected masks and
nonblack output for every primary frame.
The manifest records a SHA-256 digest of the decoded little-endian RGB
payload of each PFM, preserving signed zeros. Matching `rgb_sha256` values
for the same precision check case names, seeds, dimensions and all RGB
digests independently of execution order. Never compare different
precisions as if they shared a reference.

Pass `--fp64` for double precision, including for the public scene driver.
Before rendering, both drivers check the candidate and optional reference
against available build metadata (the CMake cache, the native build record,
the IR profile key or Roslyn's defines in adjacent portable PDBs). Keep
these files with their corresponding binaries. For standalone binaries
without recognized metadata the caller must still supply the correct mode.

Use `--suite baseline` for the initial 1,816 cases and 2,344 frames. The
`additional` suite has 28 primary frames, 22 pairs of positive and negative
controls, and three four-thread wavefront display replays. The separate
`transport` suite contains 17 follow-up frames and 17 pairs of controls
for bilinear emitter sampling and bidirectional dispersion. Only the primary
frames enter the digest. The default `--suite all` includes all three suites.
Use `--case 'camera/*'` to narrow a run, repeat the option for multiple
patterns, or omit it to include all cases. Use `--reference PATH` for a
per-frame comparison with a separate uninstrumented reference. The driver
does not set up instrumentation on its own. Use it within the appropriate
collector.

```sh
python3 tools/coverage/run.py "$RENDERER" --suite baseline --manifest images.json --jobs 2
python3 tools/coverage/run.py "$DOUBLE_RENDERER" --suite baseline --manifest double.json --fp64
```

To compare saved manifests from the same scene and test revisions, put
the v4 reference first. All subsequent files must have the same precision,
case names, seeds, dimensions, pixel hashes and diagnostic results. The
comparison recomputes the sorted-row digest and reports the first changed
case and seed. The manifests hold hashes, so pixel coordinates still
require a live `--reference` comparison.

```sh
python3 tools/coverage/verify.py --suite baseline v4.json cpp.json cs.json
python3 tools/coverage/verify.py --suite production v4-scenes.json cpp-scenes.json
```

Use `--suite` to require the full inventory for `baseline`, `additional`,
`production`, `transport` or `all` (the three in-tree suites). Omit it for
subsets selected with `--case`. A shared digest alone cannot distinguish
two identical but incomplete selections. Run the same diagnostics on both
sides when comparing them. Primary frame hashes exclude diagnostic data.
When present, diagnostics are checked separately for the full set of EXR
formats and channels, both texture readbacks, all six numerical curves
and the conversion results before comparing them with the reference.

Both workload drivers record file SHA-256 values in `builds.renderer` and,
when supplied, `builds.reference`. These identify the executable and any
separate renderer payloads, including the .NET assemblies or an instrumented
IR binary. The drivers recheck the hashes before replacing a manifest.
Keep the source revision and build settings with each run. A file hash
identifies a binary but does not recover its compiler options. Earlier
manifests remain readable. Build hashes are independent of the pixel digest
so that different renderers can agree on an identical set of frames.

Add `--diagnostics` to exercise the following paths once per invocation.
The results appear in the manifest separately from the primary frame count.

- Check PFM precision at normal and high radiance and reject spectral SPPM
  with or without illumination.
- Validate a grid with an exact 400-pixel mask through compressed input,
  formatting, v3 material upgrade, and export of 200 triangles to PLY.
- Decode RGB, G-buffer and spectral EXR files in half and float formats.
  Check the channel layout, finite values and independent texture readback.
- Compare the six function integrators' numerical error curves.

## Clang source profiles for v4 and v4o

Use the dependencies from the [CI workflow](../../.github/workflows/ci.yml),
including Clang 23, the Clang profile runtime, llvm-profdata and llvm-cov
from the same distribution. Initialize the v4 submodules for v4. From the
repository root, choose a fresh output directory, `port=v4` or `port=v4o`,
and `bits=32` or `bits=64`. The following examples use Bash.

```bash
work=$(mktemp -d)
port=v4
bits=32
extra=()
if [[ $port == v4o ]]; then extra=(-DPBRT_PGO_MODE=OFF -DPBRT_ENABLE_LTO=OFF); fi
cmake -S "$port" -B "$work/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
    -DPBRT_BUILD_NATIVE_EXECUTABLE=OFF -DPBRT_USE_PREGENERATED_RGB_TO_SPECTRUM_TABLES=OFF \
    -DPBRT_FLOAT_AS_DOUBLE=$([[ $bits == 64 ]] && echo ON || echo OFF) \
    -DCMAKE_PROJECT_INCLUDE="$PWD/tools/coverage/clang.cmake" "${extra[@]}"
ninja -C "$work/build" -j4 pbrt
python3 tools/coverage/host.py "$port" "$bits" "$work/build/pbrt" "$work/base" --jobs 2 --suite baseline
llvm-cov show "$work/build/pbrt" -instr-profile "$work/base/merged.profdata" \
    -show-branches=count -sources "$PWD/$port/src/pbrt/cpu/integrators.cpp"
```

[clang.cmake](clang.cmake) adds source mapping and atomic updates only to
the renderer library and executable. The runtime merges the processes
using the `%m` filename pattern. The report includes linked code under
`src/pbrt` plus the corresponding shared CPU math headers for v4o.
Generated build files, external libraries and system headers are excluded.

## C# with Coverlet

Use .NET SDK 11 and a dedicated copy of the Release output. Coverlet
temporarily instruments the assemblies in place. Do not run concurrent
collectors on the same copy.

```bash
work=$(mktemp -d)
bits=32
dotnet tool install --tool-path "$work/tools" coverlet.console --version 10.1.1
export PATH="$work/tools:$PATH"
dotnet build cs/src/Pbrt.Cmd/Pbrt.Cmd.csproj -c Release -o "$work/build" \
    -p:PbrtFloatAsDouble=$([[ $bits == 64 ]] && echo true || echo false)
python3 tools/coverage/host.py cs "$bits" "$work/build/Pbrt.Cmd" "$work/base" --jobs 2 --suite baseline
```

The report includes only `Pbrt.dll` and `Pbrt.Cmd.dll`. File summaries
preserve Coverlet's release PDB counts. A method with sequence points in
multiple files, such as a partial type's static constructor, contributes to
each file. The overall `functions` metric counts each assembly, type and
method signature once. A hit on any of its lines in any file covers it.
Methods without lines contribute only their recorded branches. Lines and
branches retain their source document and method identity. For example,
separate lambdas can have identical IL offsets in different files.

To recount saved C# profiles, run this command from the original checkout.
Pass cumulative stages of one build in order, each containing the original
`coverlet.json` and `coverage.json`. A single stage also works.

```sh
python3 -B tools/coverage/host.py recount-cs "$work/base" "$work/extended" "$work/combined"
```

The command writes a JSON array of corrected totals to standard output
and leaves all files intact. It checks the build, precision and per-file
summaries. Both this command and `--merge` accept older per-file method
totals and require every cumulative stage to retain the same sequence
points and branch paths and all earlier hits. Keep the original
`coverlet.json` files for this check.

## Combined reports

Both collectors write `coverage.json` with file-level counts and
`manifest.json` with the images rendered in that invocation. To add
selected cases, use a new output directory with `--merge "$work/base"`
and the additional `--case` patterns. The driver verifies the build hashes
before merging and rejects changes in the denominator. Keep the original
source tree and executable intact until all measurements are done.

For the paired measurement, use the same executable and precision throughout.
To include the public variants, prepare `SCENES` using [PRODUCTION.md](PRODUCTION.md).

```sh
python3 tools/coverage/host.py "$port" "$bits" "$RENDERER" "$work/extended" \
    --merge "$work/base" --suite additional --diagnostics --jobs 2
python3 tools/coverage/host.py "$port" "$bits" "$RENDERER" "$work/production" \
    --merge "$work/extended" --suite production --scenes "$SCENES" --timeout 2400
python3 tools/coverage/host.py "$port" "$bits" "$RENDERER" "$work/combined" \
    --merge "$work/production" --suite transport --jobs 2
```

Each report includes the preceding stages. Each manifest describes only
the current stage. Compare the four digests separately at each precision.
The external variants require their own invocation even with `--suite all`.

## Find remaining gaps

Compare two cumulative reports from the same build. For the example above,
run the following command to print a Markdown table and the eight files
with the most newly covered and unexecuted lines or blocks.

```sh
python3 tools/coverage/compare.py "$work/base/coverage.json" "$work/combined/coverage.json"
```

The native collectors use `"$work/coverage.json" "$work/combined.json"`.
The LL and Minst collectors use `"$work/base.json" "$work/combined.json"`.
Pass `--limit 0` to print only totals. The comparison checks the build
identity, source inventory, denominators and per-file counts. For C#,
keep `coverlet.json` next to each report and run in the original checkout.
The command recounts methods and checks individual line and branch hits.
For the other collectors, counts alone cannot show which individual hits
were retained. Merge the original profiles as described above and compare
the image manifests separately.
