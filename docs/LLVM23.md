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
| Module assembly features | No demonstrated LTO feature mismatch in the portable IR and OS-specific startup code. |
| Compiler-managed bitcode libcalls | Already in use: the LML runtime supplies the standard memory symbols as bitcode. LLVM 23 automatically handles supported LTO links; no new switch is required. Retain existing protections and the Zero-CRT contract. See the follow-up below. |

**Decision:** adopt the supported syntax and patch release, not speculative optimization flags. A future speed claim needs matched builds, profile controls, and a separately authorized measurement.

## Memory libcalls and inline lowering

[PBRT #231](https://github.com/csjune/pbrt-ports/issues/231) · [LML link checks](https://github.com/lml-pkg/lml/blob/7e874ea/tools/test_libcalls.py) · [Runtime safeguards](https://github.com/lml-pkg/lml-std/blob/b9a4cfc/core/README.md#llvm-23-memory-libcalls) · [Extension audit](https://github.com/lml-pkg/lml-ext/blob/de08e33/docs/MEMORY.md)

The normal Linux build links `lml/core` bitcode defining `memcpy`, `memmove`
and `memset`. These are not dependencies on a host libc. [LLVM's LTO
change](https://github.com/llvm/llvm-project/pull/164916) protects recognized
library functions during optimization and handles bitcode archive references
on supported paths. It does not make every intrinsic an inline instruction.
`llvm.compiler.used` and `"no-builtins"` serve different purposes. The
separate Mach-O path and distributed ThinLTO cannot be assumed to have the
same guarantees. The related LML changes were tests, CI and documentation;
this audit uses the unchanged production dependency pins from `36c33cd`.

### Source inventory

At `ce76c68`, count static copy, move and fill calls by how the length is
written. A size derived from IR types is not a literal. Other operands include
SSA values that may become constant during optimization. The FP64 project is
generated separately and excludes the six tools. None of these counts is an
execution frequency.

| IR scope | Integer literal | `ptrtoint` size expression | Other |
|---|---:|---:|---:|
| `ll/lib` + `ll/src` | 9 | 35 | 84 |
| `ll/apps` (including tool tests) | 30 | 0 | 9 |
| `ll/tests` | 26 | 1 | 51 |
| Generated FP64 renderer | 9 | 35 | 80 |
| Generated FP64 tests | 27 | 1 | 51 |

### Final code experiment

Linux x64 Clang/LLD 23.1.8, native non-PGO Full LTO. For each precision take
all 107 actual renderer bitcode inputs, including dependencies, in link order
from the **unprofiled** link record (`build/unprofiled/pbrt.link.stamp` or
`build-double/project/build/pbrt.link.stamp`). Restore the project working
directory so assembly table inclusions resolve. Relink with the original flags
including `--lto-O3 -plugin-opt=mcpu=native --gc-sections --icf=safe`.
Both the original inputs and the unmodified disassemble/reassemble controls
matched the respective release executable byte for byte.

In diagnostic copies of the pre-link optimized bitcode, replace only
nonvolatile, literal `i64` length `llvm.memcpy.p0.p0.i64` and
`llvm.memset.p0.i64` calls with their `.inline` counterparts. Keep operands,
alignment and volatility intact. Leave direct library calls, moves and
unknown sizes alone. The all-size variant covered 131 copies and 210 fills in
FP32, 131 copies and 234 fills in FP64. This stage also includes operations
introduced by the compiler. Use `llvm-objcopy` for `.text` and match direct
calls and tail jumps in `llvm-objdump -d` to the three addresses in the LLD map.

| Precision | Variant | Modified sites | `.text` bytes | Direct sites: copy / fill / move |
|---|---|---:|---:|---:|
| FP32 | Ordinary | 0 | 1,543,937 | 184 / 41 / 36 |
| FP32 | Inline ≤64 B | 187 | 1,543,489 | 184 / 41 / 36 |
| FP32 | Inline all eligible | 341 | 1,563,665 | 176 / 30 / 36 |
| FP64 | Ordinary | 0 | 1,565,986 | 186 / 47 / 36 |
| FP64 | Inline ≤64 B | 190 | 1,565,106 | 186 / 47 / 36 |
| FP64 | Inline all eligible | 365 | 1,598,146 | 172 / 33 / 36 |

- **BVH:** [level copy and traversal](../ll/lib/core/bvh.ll) include variable
  byte counts. The optimized input also contains a 168/312-byte copy and four
  32/48-byte fills. Calls from `mbvh8_stack_grow` and `pbrt_bvh_build_ex`
  remain in both modes. The all-size variant removes one FP64 cold leaf copy.
- **Film:** [film_camera](../ll/lib/core/film_camera.ll) contributes five
  eligible fills of 16–40 bytes in FP32 and seven of 16–56 bytes in FP64.
  No direct memory call sites disappear in the ≤64-byte variant.
- **Shading:** [bxdf](../ll/lib/core/bxdf.ll) has no eligible pre-link sites.
  The measured BSDF loader loses one fill under the all-size variant in each
  precision. FP64 also loses a copy in `volpath_sss_step`. Many other removed
  sites belong to parsing, initialization and scene construction. Inlining
  during LTO means caller names need not identify the original IR module.

**Decision:** no forced-inline production rewrite. The small variant removes
no direct memory calls. The broad variant removes 19/28 static sites but adds
19,728/32,160 bytes of code. Neither result measures runtime benefit. Both
variants in both precisions passed the 51-case `--exact --seeds 2` check above:
392 finite, bit-identical cross-build RGB pairs plus 16 repeat pairs. No PGO,
benchmark, precision, rendering or memory-aliasing policy change was made.

## Native memory runtime audit

Follow-up to #231, tracked in #232–#246. LLVM/LLD 23.1.8, Linux x64,
non-PGO unless marked otherwise. These are correctness tests and code
inspections, **not** timing results. No change to the renderer's numerical
policy, sampling, LTO defaults or the reference implementation.

### Regression coverage and fixes

- **C mapping sizes (#245).** Before the fix, ordinary, zeroed and aligned
  allocations and a mapped resize could report success for unrepresentable
  sizes. The small-block header check alone did not cover the mapping's
  alignment, header and page rounding. Check each addition before `mmap`
  or `mremap`. An unsuccessful resize must leave the old bytes usable.
- **C and cpp arenas (#246).** Both failed tests on fresh and populated
  arenas. An unchecked end address could appear to fit and change the cursor.
  Check padding against remaining space, validate alignment after applying
  the existing minimum, and reject overflowing chunk sizes before mapping.
  The next valid allocation must still start at the previous cursor plus padding.
  Both defects reproduced without LTO; neither is evidence of an LLVM bug.
- **Native ABI (#232–#233).** [Shared cases](../tools/memory_cases.h) use
  volatile function pointers, 32 lengths (0 through 4097, selected boundaries),
  all 32 × 32 source/destination offsets for copies, 32 fill offsets, and
  ten move distances in both directions. Check the return pointer, low-byte
  fill and surrounding bytes against a separate snapshot. These are byte
  guards, not inaccessible pages. [cpp allocation tests](../cpp/tests/test_zstd.cpp)
  call the standard wrappers, including zero-size policy, overflowing products,
  alignment errors, failure preserving the live allocation and the POSIX output
  pointer. Native runtime suites passed without LTO, with local ThinLTO, and
  with Full LTO in both precisions (C 15, cpp 16 per configuration).
- **Links (#234–#236).** Run [the two CI probes](../tools/README.md#llvm-memory-link-checks-no-pgo)
  on a Linux host. Inspect `-O2` and `-O3` objects for direct edges among
  five primitives. Allow `memmove` → `memcpy` and `bcmp` → `memcmp`; four
  synthetic failures exercise recursion, relocations and a cycle. This is
  not a proof about arbitrary indirect calls. Extract the five definitions
  to omit unrelated OS services; compile the builtin-only caller and the
  extracted module for each LTO mode. No initial undefined memory names;
  all three must fail to resolve with the runtime absent. Link both directly
  and via an ordinary archive, check maps and reject imports/dependencies.
  All 16 combinations (two ports × ELF/COFF × x64/ARM64 × Full/Thin) passed
  on **each** of LLVM 23.1.7 and 23.1.8. Cross-link probes are not executed.
- **Zig (#242).** With Zig 0.17.1 the Linux build keeps libc disabled. For
  each precision, rebuild with `zig build -Drelease -Dstrip=false -Dcpu=native`
  (add `-Dfloat_as_double=true` for FP64). `llvm-nm` and `llvm-addr2line`
  locate all three local definitions in Zig's `compiler_rt`, not LML or a
  host CRT. The new dynamic-length copy, overlap and guard test ran in both
  native suites (122/122 each); all 14 CLI Zero-CRT checks passed.

### Retention and Windows (#237–#238)

`mem.c` in each port supplies nine retained names. At `-O3` for Linux
x86-64-v3 and AArch64, dropping only `-fno-builtin` while retaining
`-ffreestanding` left the same `"no-builtins"` IR and identical bitcode.
Removing `used` removes the explicit retention list. The four combinations
of the two switches gave identical object `.text` within each port/target.
The isolated link matrix also passed without `used`. This does not prove
that all standard names, other targets or later code generators are safe
without protection. Keep both safeguards and the native Mach-O exception.

For Windows FP32 cross-links, use the normal build script's object order and
`/NODEFAULTLIB`, switching only `mem.o` from native to Full LTO. Resolve the
OS imports with local import libraries, check PE imports (kernel32/ws2_32
allowlist) and the three names in both maps. Renderer and runtime test links
succeeded in both modes. **PE file bytes**, after the allocation fixes:

| Port | Target | Native `mem.o` | Bitcode `mem.o` | Change |
|---|---|---:|---:|---:|
| C | x64 | 43,865,088 | 43,922,944 | +57,856 |
| C | ARM64 | 43,445,248 | 43,524,096 | +78,848 |
| cpp | x64 | 48,369,152 | 48,392,192 | +23,040 |
| cpp | ARM64 | 46,632,448 | 46,660,608 | +28,160 |

These are Linux-hosted link checks, not Windows execution or a native SDK
qualification. No speed evidence and larger binaries: retain native `mem.o`.

### Source and final Full LTO (#239–#240)

At `395bc55` count lexical calls to the three primitives and their explicit
builtins under each `src/`, excluding declarations, comments and strings.
Literal / contains `sizeof` / other: C **181 / 262 / 105**, cpp **129 / 116 /
97**. This includes conditional branches and tools; a size expression can
be dynamic. Instead of guessing from spelling, inspect the optimized bitcode
inputs of the renderer. Counts below include direct calls and intrinsics and
can include repeated template instantiations. The inline candidates are only
nonvolatile fixed-length copy/fill intrinsics, not moves or direct libcalls.

| Port | Fixed | Variable | Candidates ≤64 B | All candidates |
|---|---:|---:|---:|---:|
| C FP32 | 2,230 | 243 | 1,106 | 1,563 |
| C FP64 | 2,595 | 239 | 1,021 | 1,850 |
| cpp FP32 | 23,013 | 3,834 | 20,664 | 22,785 |
| cpp FP64 | 27,449 | 3,734 | 23,345 | 27,087 |

Use the same IR substitution as the LL experiment above. Replay C's actual
link command; for cpp use `pbrt.objects` and reconstruct `libpbrt.a` with
the entry point and RGB tables outside the archive, followed by startup and
runtime objects as in `cpp/tools/build.py`. Reuse identical inputs, not
separately compiled `__TIME__` banners. Original and ordinary reassembled
controls each matched all four executables byte for byte. Count direct
calls and tail jumps (including `addr32` prefixes) by matching addresses to
LLD maps. Each cell is **`.text` bytes / static sites**, not execution counts.

| Port | Ordinary | Inline ≤64 B | Broader variant |
|---|---:|---:|---:|
| C FP32 | 1,703,992 / 277 | 1,705,240 / 277 | 1,739,816 / 225 |
| C FP64 | 1,767,384 / 356 | 1,768,792 / 356 | 1,812,504 / 228 |
| cpp FP32 | 6,155,326 / 1,809 | 6,163,310 / 1,809 | 6,207,934 / 1,698 |
| cpp FP64 | 6,000,270 / 1,788 | 6,004,350 / 1,794 | 6,043,566 / 1,642 |
| LL FP32 (#231) | 1,543,937 / 261 | 1,543,489 / 261 | 1,563,665 / 242 |
| LL FP64 (#231) | 1,565,986 / 269 | 1,565,106 / 269 | 1,598,146 / 241 |

The broader variant uses all eligible C and LL operations. For cpp stop at
4096 bytes (22,773 / 27,075 candidates); the unrestricted FP32 link was
stopped after encountering sizes up to 4 MiB. It is not a result. In C FP32,
eight `bvh_build_impl` fills disappear but stack growth copies remain. In
cpp the `FilmBase` constructor and BVH build code contribute multiple sites;
counts in construction paths do not measure per-ray costs. Small operations
alone did not reduce the total in any configuration. No forced inlining.

### Standalone SIMD inspection (#241)

Compile each `src/sys/mem.c` with Clang `-O3 -std=c23 -ffreestanding
-fno-builtin` and LML `core/core.ll` with `-O3`, using Linux triples and
`-march=x86-64-v3` on x64. `llvm-nm -S` function bytes in **copy / move /
fill** order, before LTO (not the native-CPU renderer sizes above):

| Target | C and cpp (each) | LL |
|---|---:|---:|
| x64 | 612 / 2,462 / 574 | 280 / 750 / 230 |
| ARM64 | 236 / 976 / 188 | 300 / 444 / 252 |

`llvm-objdump -dr` shows YMM/XMM transfers on x64 and NEON on ARM64.
C/cpp bulk copies use four 32-byte or four 16-byte vectors respectively,
with a final in-range vector and smaller tails. Overlapping moves require
ordered traversal; the disjoint delegation is intentional. LL's portable
vectors are also lowered to target-specific instructions. Smaller code does
not establish better throughput. Dynamic cost (#243) and profiled builds
(#244) are separate from this static comparison.

### Native verification

Linux x64 non-PGO Full LTO, including the new tests: C **216/216** FP32,
**220/220** FP64; cpp **555/555** FP32, **514/514** FP64 including the 16
runtime tests. Zero-CRT checks passed for 44 C and 18 cpp outputs across
the two precisions. The Zig counts above are separate.

Run `python3 tools/check_path_parity.py BEFORE AFTER --exact --seeds 2`
for each pair. Each suite compares 49 synthetic scenes per seed plus two
repeat cases per seed, checks dimensions and finite RGB, and compares the
**decoded FP32 PFM payload** byte for byte, including for FP64 renderers.
This does not assert identity of all intermediate FP64 values.

| Paired C/cpp suites | Exact finite RGB comparisons | Repeat comparisons |
|---|---:|---:|
| Final allocation fixes vs pre-fix build (4) | 392/392 | 16/16 |
| Two diagnostic inline variants vs their own controls (8) | 784/784 | 32/32 |
| Prior non-PGO executable vs rebuilt pre-fix control (4) | 392/392 | 16/16 |

The prior-executable row is a build reproducibility control, not additional
scene coverage. No PGO training or official benchmark was used for this audit.
