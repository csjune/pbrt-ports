# `pbrt-ll` Agent & Authoring Rules

## Toolchain & Build Commands
- LLVM toolchain: **LLVM/Clang 23+** exclusively (`ld.lld` and `llvm-readobj` on `PATH`, e.g. `export PATH="$HOME/.local/llvm-23/bin:$PATH"`). Do **not** restrict IR to LLVM 18 backward compatibility — author modern LLVM 23 IR directly (`memory(read)` / `memory(none)` / `captures(none)`, etc.; never legacy `readonly` / `readnone` / `nocapture`).
- `lml` binary: `lml` on `PATH` (or `LML=/path/to/lml`). In a fresh/cloud environment without `lml`, bootstrap the pinned `lml-pkg/lml` commit listed in `../.github/workflows/ci.yml` (`sh ./bootstrap.sh`) and generate `lib/data/bin/*.bin` via `python3 tools/gen_tables.py` if missing.
- Lint (mandatory before every test/commit): `lml lint`
- Test: `lml test`
- Package cross-target check: `python3 tests/check_packages.py`
- Release renderer (O3 + native + Full LTO + PGO, Zero-CRT): `make` in `ll/`. Use `make PGO=0` for the unprofiled control.
- FP64 build & test: `make FLOAT_AS_DOUBLE=1` and `make FLOAT_AS_DOUBLE=1 test`
- Raw LML verification: `lml build` or `lml build --rebuild`. This does not apply PGO; run `make` last to leave `build/pbrt` in Release mode.

## Strict LLVM IR Rules (`lml lint` + Zero-CRT + LLVM 23)
1. **No `target datalayout` or `target triple`** in portable `.ll` files (`lml` injects `-target`).
2. **Exact `float` literals only**: Use exact dyadic decimals or LLVM 23 native IEEE bit literals (`float f0x3F800000`, `double f0x3FF0000000000000`). Use signed specials for infinity/NaNs or native bits for exact payloads. Do not emit deprecated double-encoded `0x` literals.
3. **All `alloca` in `entry:` block only**.
4. **Zero-CRT / Zero-libc**: Never call `sinf`, `cosf`, `expf`, `logf`, `powf`, `printf`, `malloc`, `pthread_*`, or LLVM intrinsics that lower to libm (`@llvm.sin.*`, `@llvm.cos.*`, `@llvm.exp.*`, `@llvm.log.*`, `@llvm.pow.*`). Use `@lml_sinf`, `@lml_cosf`, `@lml_expf`, `@lml_logf`, `@lml_powf`, etc. from `lml/math` (`lml-std`), and hardware-lowered intrinsics (`@llvm.sqrt.*`, `@llvm.fabs.*`, `@llvm.fma.*`, `@llvm.fmuladd.*`, `@llvm.floor.*`, `@llvm.ceil.*`, `@llvm.trunc.*`, `@llvm.minnum.*`, `@llvm.maxnum.*`, `@llvm.ctlz.*`, `@llvm.cttz.*`, `@llvm.ctpop.*`, `@llvm.bitreverse.*`, `@llvm.umul.with.overflow.*`).
5. **Performance attributes & `poison` (LLVM 23)**: Do NOT put `minsize optsize` on renderer/math/runtime hot functions — only put `nounwind` (plus `alwaysinline` / `memory(none)` / `memory(read)` / `captures(none)` where appropriate; never deprecated `readonly` / `readnone` / `nocapture`) so `-O3 -flto` vectorizes and inlines aggressively. Use `poison` instead of `undef` in new/edited LLVM 23 IR.
6. **ABI consistency**: All shared `%struct.*` types and tags MUST match `docs/ABI.md` (and `lml-std` / `lml-ext` ABIs).
7. **FP64 test anchor**: `tools/gen_fp64.py` matches `  call void @test_parser_lexer_iss47()\n  ret void` in `tests/test_parity_fixes.ll` to inject FP64-only tests; always insert new test calls before `@test_parser_lexer_iss47()` (or update the anchor in `tools/gen_fp64.py`).
8. **Verification**: Every milestone must pass `lml lint`, `lml test`, `lml build` (Zero-CRT OK), `make FLOAT_AS_DOUBLE=1`, `make FLOAT_AS_DOUBLE=1 test`, `python3 tests/check_packages.py`, and numeric/image parity checks against `pbrt-v4` & `pbrt-cs`.
