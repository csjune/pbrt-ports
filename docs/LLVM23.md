# LLVM 23.1.8: toolchain, literal migration and code generation

[Toolchain #228](https://github.com/csjune/pbrt-ports/issues/228) · [LL literals #229](https://github.com/csjune/pbrt-ports/issues/229) · [optimization review #230](https://github.com/csjune/pbrt-ports/issues/230)

## Scope and pins

`36c33cd` updates the [CI workflow](../.github/workflows/ci.yml) and the seven LL package locks. The build used [LLVM 23.1.8](https://github.com/llvm/llvm-project/releases/tag/llvmorg-23.1.8) (`8bd1f7f0`), checked against the published SHA-256, with Clang, LLD, opt and llvm-profdata from the same installation. No PGO training or official benchmark was run. Historical results still refer to their original toolchains. This is a correctness check, not a timing comparison.

| CI host | LLVM | Reason |
|---|---|---|
| Linux x64 and arm64 | 23.1.8 | Published host archives |
| Windows arm64 (PBRT) | 23.1.8 | Published AArch64 MSVC archive |
| Windows x64 | 23.1.7 | The 23.1.8 release does not list an x64 MSVC archive; the URL returned HTTP 404. Keep the published 23.1.7 archive and its cache key. |
| macOS | Homebrew LLVM | Existing package-manager installation, not an exact patch pin |

The **host** determines the tool archive, not the compilation target. LML's Windows jobs using the x64 host tools can still target ARM64. The Windows exception does not relax the LLVM 23 minimum. The five edited workflows passed actionlint; this is not the same as running every CI job. PBRT's regular push workflow trains profiles and was not run for this update.

## Exact IR migration

The [LLVM 23 IR changes](https://github.com/llvm/llvm-project/blob/llvmorg-23.1.8/llvm/docs/ReleaseNotes.md#changes-to-the-llvm-ir) deprecate double-encoded `0x` floating-point bits. Only count IR tokens, not comments, string data or deliberate malformed lint inputs. A file may contain many occurrences of the same constant.

| Source | Files converted | Occurrences | Remaining legacy IR tokens |
|---|---:|---:|---:|
| PBRT-LL | 59 | 51,396 | 0 |
| [lml-std `788348e`](https://github.com/lml-pkg/lml-std/issues/12) | 12 | 1,054 | 0 |
| [lml-ext `bf94820`](https://github.com/lml-pkg/lml-ext/issues/18) | 37 | 5,476 | 0 |
| [lml CLI `a02b259`](https://github.com/lml-pkg/lml/issues/5) | 0 | 0 | 0 |
| **Total** | **108** | **57,926** | **0** |

Both LLVM 23.1.7 and 23.1.8 verified **313/313** final IR modules with `opt -passes=verify -disable-output`: 87 PBRT-LL, 69 generated FP64, 16 CLI, 76 standard library and 65 extension files. These checks use Linux host tools and do not imply native execution on every target.

The CLI's positive test strings were updated separately; the negative cases still check diagnostics. Later LML CI/documentation commits do not change the pinned libraries' code. Both the renderer and tools pull these sources by commit, not by a moving branch alone.

- FP32 `0x3FB99999A0000000` is now `f0x3DCCCCCD`. The [FP64 generator](../ll/tools/gen_fp64.py) first widens that bit pattern to `f0x3FB99999A0000000`. Where the original library override applies, it instead emits `f0x3FB999999999999A` (double 0.1). Test inputs that only widen retain the rounded binary32 value. This is not a global change to decimal precision.
- [Literal helpers](../ll/tools/fhex.py) carry the sign and payload of NaNs without quieting signaling NaNs during widening. [Regression tests](../ll/tests/test_literals.py) cover raw widths, precision overrides, signed zero, subnormals, infinity, NaNs, names resembling constants, strings, comments and legacy-token detection.
- During the isolated syntax change, each of the 108 old/new pairs assembled to identical bitcode using the same `llvm-as - -o -` on stdin (same module name). This comparison precedes intentional additions to library tests. The complete generated FP64 project also matched **69/69** old/new modules. The final non-PGO LL ELF `.text` and `.rodata` sections matched in both precisions. The entire ELF files differ, including linker version metadata.

## Local verification (Linux x86-64)

| Renderer | FP32 | FP64 |
|---|---:|---:|
| C | 213 passed | 217 passed |
| cpp | 539 + 13 zstd | 498 + 13 zstd |
| v4o | 533 passed | 492 passed |
| LL | 212 passed | 231 passed |

LL also passed six Python literal tests, nine imgtool tests, lint, the FP64 traversal key check and both film channel checks. `check_packages.py` verified seven packages for five targets each, not 35 native runtime executions. Zero-CRT checks passed. LML: 58 CLI tests, 20 Python tests, 91 standard library tests, 137 extension tests, 1,193 verifier/target compilation checks and zero MPFR tolerance violations.

Run [the image check](../tools/check_path_parity.py) on **separate** non-PGO executables, one thread, unchanged default scene settings. `--exact` checks finite decoded FP32 PFM RGB **per seed**, including the sign of zero. FP64 refers to internal precision, not PFM storage. `mix_repeat` and `bdpt_repeat` compare the new binary to itself; they are not extra old/new comparisons.

```sh
python3 tools/check_path_parity.py "$new" "$before" --threads 1 --exact --seeds 2
python3 tools/check_path_parity.py "$ll" "$reference" --threads 1 \
    --case cc_direct --case glasspath_direct --case fog_clear --case patch_depth1 \
    --case bdpt --case grid --case mlt
```

For the first command, C, cpp, LL and v4o passed **51/51 cases in each precision**: 49 cross-build cases × 2 seeds × 4 renderers × 2 precisions = **784 bit-identical image pairs**, plus **32** repeat pairs. All decoded channels were finite. The 23.1.7 controls for C, cpp and LL were saved binaries. For v4o, a stale FP32 build predating the recent rendering fixes differed in all 49 cross-build cases. Rebuilding **the same v4o sources** with both compilers, native Release and `PBRT_PGO_MODE=OFF`, `PBRT_CONSERVATIVE_FP=OFF` removed those differences. The stale comparison is excluded, not attributed to the compiler. This does not establish which individual historical change caused each discrepancy.

For the second command use `v4` and C# separately in each precision. All 28 LL comparisons met the unmodified MAE limit of `1e-5`. Maximum MAE was `5.01236e-7` against v4 and `5.02284e-7` against C# in FP32; both FP64 maxima were `2.15317e-7`. This is not a claim of bit equality between ports or a full-scene convergence test.

## LLVM 23 optimization review

To isolate backend behavior from literal spelling, use the **same migrated input** for both Clang 23.1.7 and 23.1.8. Compile each module separately with `-x ir -O3 -march=x86-64-v3 -ffp-contract=off -Wno-override-module -Rpass='loop-vectorize|slp-vectorizer' -c`. Compare `llvm-objcopy --dump-section .text=...` bytes. Inspect optimized IR with `-S -emit-llvm` instead of `-c`. These are module-level checks, not LTO profiles or speed measurements.

Inputs: `core/{bvh,film_camera,bxdf,lights,shapes}`, `math/{sampling,spectrum}`, `integrators/{path,volpath,bdpt}` under `ll/lib` and the corresponding generated FP64 tree.

| Mode | Identical object code sections | Loop / SLP success remarks (23.1.8) | Optimized integer-to-FP casts | Explicit `llvm.fma` calls |
|---|---:|---:|---:|---:|
| FP32 | 10/10 | 42 / 353 | 287 | 75 |
| FP64 | 10/10 | 42 / 347 | 258 | 57 |

Eight additional LML modules had identical `.text`: CLI lint and manifest locking, both libm precisions, both sampling and sequence precisions. The result does not establish that every C/C++ object or every architecture generates identical instructions.

| Candidate | Evidence and decision |
|---|---|
| Fast-math flags on `sitofp` / `uitofp` | New in LLVM 23, but not a guarantee of faster or exact arithmetic. BVH bucket counts feed split costs, and sample conversions influence path selection. Keep strict operations and existing explicit FMA sites. |
| Inlining and target features | `alwaysinline` now respects feature compatibility. The renderer already vectorizes in the tested baseline. Do not force unsupported ISA features in portable IR. |
| `dereferenceable` | LLVM 23 narrows the guarantee to the definition point. No explicit occurrences in renderer `lib`/`src` in either precision. Optimized BVH IR already infers it for some memory intrinsics. No blanket pointer guarantees without lifetime, size and nullability proofs. |
| `noipa`, `!callgraph` | The former disables interprocedural reasoning; the latter describes a call graph section, not measured edge frequencies. Neither substitutes for profiling or justifies changing Full LTO. |
| Module assembly features and bitcode libcalls | Target annotations can solve an actual LTO mismatch, but the portable IR and OS-specific startup code have no demonstrated need here. Compiler-managed bitcode libcalls still have platform limitations, notably Mach-O; retain the Zero-CRT boundary. |

**Decision:** adopt the supported syntax and patch release, not speculative optimization flags. A future speed claim needs matched builds, profile controls, and a separately authorized measurement.
