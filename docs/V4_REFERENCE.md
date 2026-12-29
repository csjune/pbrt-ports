# CPU reference policy and reproducible comparisons

## Which build is the reference?

Use the **`v4` gitlink in the pbrt-ports commit under test**, not the latest branch of either fork, a port that happens to agree with another port, or an old executable named `pbrt`. The reference is the project's [v4 fork](https://github.com/csjune/pbrt-v4), not unmodified `mmp/pbrt-v4`. At `b7157b6` the pin was `25a92cf`. Parent `1ba4ea6` advanced it to `00e1cdb` ([test sources only](CPU_PARITY.md#reference-tests)). The earlier `5345b61` GCC images are historical controls, not targets for new fixes.

- For CPU correctness use Release, Clang 23, `-ffp-contract=off`, explicit source FMAs, no fast-math and no PGO. Preserve the reference's actual precision and rounding points. Do not turn on implicit contraction to recover a historical image.
- Compare **like precision with like precision**. FP32 is the default. FP64 is an independent reference, not a more accurate replacement for the FP32 sample stream. The PFM output is FP32 RGB in either mode.
- Use `PBRT_BUILD_NATIVE_EXECUTABLE=OFF` for the portable CI baseline. Keep native host builds (`ON`), compiler versions, CPU targets and precision modes separately identified even if a sample of their outputs matches. Do not mix old timing samples or resume checkpoints into a new configuration.
- Record the parent and submodule commits, compiler version and actual flags, platform, executable and table hashes, scene and asset hashes, settings, seeds, threads and decoded outputs with each reference. A changed input requires a new baseline; keep the previous one for diagnosis. An executable hash identifies the artifact but does not by itself prove which source built it.

### Build in clean directories

Use a clean recursive checkout with the toolchain on `PATH`. The example checks the pin rather than changing a local checkout. Use fresh directories for a new toolchain or target. Verify external submodules too (`git -C v4 submodule status --recursive`).

```sh
set -eu
pin=$(git rev-parse HEAD:v4)
test "$pin" = "$(git -C v4 rev-parse HEAD)"
test -z "$(git -C v4 status --porcelain --ignore-submodules=none)"
git rev-parse HEAD
clang++ --version
for precision in OFF ON; do
    build="build/reference/$pin/clang23-generic-$precision"
    cmake -S v4 -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
        -DPBRT_BUILD_NATIVE_EXECUTABLE=OFF -DPBRT_FLOAT_AS_DOUBLE="$precision" \
        -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
    cmake --build "$build" --target pbrt pbrt_test
    sha256sum "$build/pbrt" "$build"/rgbspectrum_*.cpp
    "$build/pbrt_test" --nthreads 1 \
        --gtest_filter='Sampler.FP64SobolHashAndBSSRDFPrecision:Transform.ApplyInverseExactPointTranslationError:DielectricBxDF.UnitEtaFlagsAndEtapPrecision:LayeredBxDF.CoatedDiffuseMISConsistency:RNG.OneMinusEpsilonBounds:Sampling.SphericalTriangle:Sampling.SphericalTriangleInverse'
done
```

Inspect the actual renderer commands in `compile_commands.json`. The focused tests above do not replace the full [project verification](../AGENTS.md).

## What each check establishes

| Question | Check | Interpretation |
|---|---|---|
| Did a reference rebuild preserve these outputs? | `--exact` | Compare each seed's decoded FP32 RGB bytes including signed zero. Do not average seeds or compare file headers. A failure reports the first differing seed per case. |
| Did sample paths change materially in a small scene? | Default [path comparison](../tools/check_path_parity.py) | Linear RGB MAE ≤ `1e-5` on the mean images. This can pass even when individual samples or pixels differ. |
| Is a large mean brightness shift visible? | `--max-rel-mean 4.0` | Same mean images, compare absolute relative mean RGB change in percent **instead of** MAE. Passing is not proof of identical paths or an unbiased estimator. |

In [CI](../.github/workflows/ci.yml), the FP32 C baseline is an additional sample-stream control for LL, Zig and C#. The FP32 C++ pair (`cpp` vs `v4o`) also has an MAE gate. The C/Zig pair has an exact per-seed check in both modes. The [direct FP32 checks](V4_PARITY_TESTS.md#current-seven-way-checks) compare all six ports with v4. See the [seven-way results](CPU_PARITY.md). No port-to-port control replaces `v4` as the rendering reference for any of the six ports. Compare deterministic paths with `--exact` only where identity is expected. For `*_repeat`, both processes run the candidate, not the reference.

```sh
# REF and CANDIDATE are distinct executables of the same precision.
python3 tools/check_path_parity.py "$CANDIDATE" "$REF" --threads 1 --exact \
    --spp 32 --seeds 1 --case fog_point --case fog_tri_single --case fog_tri_pair \
    --case fog_area --case cc_direct --case grid_point
# Repeat with --spp 128 --seeds 4. For a changed reference also record MAE
# and mean RGB change by running without --exact. Do not silently rebase failures.
```

## Comparing a new implementation

Start with the [live scene suite](V4_PARITY_TESTS.md#live-comparisons-with-the-v4-fork).
The default compares decoded RGB per seed. Separate modes check material
selection, surface selection at equal depth, hit masks and seed precedence
when a port still has differences in color or math routines. Keep the
precision flag, case filters and CPU features with the results.

The fork uses the ordered names of both children of a mixed material. The
`mix` path case checks the fork against another executable under `--exact --compare-mix`.
The `mix_repeat` case independently checks that two processes running the
same binary produce the same image.

## Why the archived images changed

Controlled Linux x86-64 diagnostic builds used GCC 13.3 or Clang 23.1.7, `-O3 -march=native`, one thread, 24×16 Sobol scenes and the same external libraries and generated RGB table objects within each precision. We rebuilt the renderer sources from both pins. Source substitutions below were separate diagnostic binaries, **not** changes to either reference. At 32 spp, seed 0:

| Comparison | Observed difference | Isolation |
|---|---|---|
| FP32 `5345b61`, GCC `-ffp-contract=fast` vs `off` | `fog_point` MAE 0.00908722; `fog_tri_single` 0.0104277; `fog_tri_pair` 0.0176226; `fog_area` 0.0230119 | `fast` reproduced the four archived images. With `off` all four matched current Clang bitwise. `fast` here is the GCC contraction option, **not** `-ffast-math`. |
| FP32 old vs current, Clang `off` | Only `grid_point` differed, MAE 0.00789584 | Including the three inverse translation terms in the exact point's [error bound](../v4/src/pbrt/util/transform.cpp) (`80296c2`) restored all six outputs. This changes the ray offset, not the grid density. |
| FP32 old GCC vs old Clang, both `off` | Only `cc_direct` differed, 62/384 pixels | Applying just the `a604bba` [layered BSDF](../v4/src/pbrt/bxdfs.h) draw ordering to old GCC removed that difference. Explicit x then y removes argument evaluation order dependence. |
| FP64 old vs current, Clang `off` | All six differed | Changing only [SobolSample](../v4/src/pbrt/util/lowdiscrepancy.h) (`4450d3e`) to scale in `Float` rather than rounding via FP32 restored the four fog controls. Adding the inverse translation terms restored `grid_point`. Using `Float` rather than `float` for both dielectric [`etap` locals](../v4/src/pbrt/bxdfs.cpp) (`80296c2`) restored the last 8 pixels in `cc_direct` (MAE `1.14798e-10`). |

In `fog_point` the two GCC modes on the **old** source had identical light draws for 7,220 matched events. They already differed in 4,010 incident directions and 6,007 first scattering positions. The same 6,007 events had different shadow RNG seeds: [VolPath](../v4/src/pbrt/cpu/integrators.cpp) hashes the actual shadow ray origin and direction. No triangle is needed for this divergence. The instrumented images matched the uninstrumented ones. The new source with forced GCC contraction did **not** reproduce the old images: the single-factor attribution above is specific to the stated controls.

At 128 spp, seeds 0–3, the matching controls above still agreed per seed. Current GCC and Clang with contraction off matched on all six FP32 scenes, as did Clang with `-march=native` omitted for the renderer.
The clean generic CMake builds above also regenerated the four RGB table sources byte-for-byte relative to each corresponding native build. The seven selected unit tests passed in each mode. Generic vs native Clang output matched in **60/60** comparisons (six scenes × two precisions × one 32 spp seed plus four 128 spp seeds per scene and precision). This is not a general guarantee of compiler, platform, FP64-internal or full-scene equivalence.
