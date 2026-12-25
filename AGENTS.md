# pbrt-ports project rules

## Accuracy-preserving optimizations only

Apply this rule to every port (`cs/`, `v4o/`, `v4z/`, `c/`, `ll/`), including build flags and dependency updates. **Never trade rendering accuracy for speed or lower memory use.** Use `v4/` (the `csjune/pbrt-v4` fork) as the reference for rendering semantics. When fixing upstream-origin (`v4`) precision or algorithm defects, apply the equivalent fix across all affected ports (`v4/`, `v4o/`, `v4z/`, `cs/`, `c/`, `ll/`) so all six stay consistent (confirm policy first if a change affects existing `.pbrt` scene or CLI compatibility). If accuracy preservation cannot be demonstrated, do not apply the optimization.

- Preserve scene geometry, intersections, shading, texture filtering and numerical precision. Do not replace curved surfaces with triangles, discard valid roots, or introduce lossy storage or lower-precision math for speed.
- Preserve the estimator and its sampling support. Keep sampling probabilities consistent with PDF/PMF evaluation and MIS weights. Do not truncate distribution tails or reduce sample count, path depth or resolution to claim a speedup.
- Add or extend a regression test for the affected path. Compare against the unoptimized implementation under identical settings and check representative renders for NaNs and infinities. For deterministic changes, check decoded pixels; if sampling changes, verify the distribution and convergence rather than relying on a single noisy render. A faster benchmark alone is not evidence of correctness.

For LLVM IR work, also follow [the LL authoring rules](ll/AGENTS.md).

## Verification (FP32 and FP64)

Test both FP32 and FP64 for affected ports (see `.github/workflows/ci.yml` for pinned LLVM 23 / `lml` bootstrap steps and `tools/check_*.py` CLI parity checks):

- **`v4/`**: Configure separate `v4/build` (FP32) and `v4/build-double` (`-DPBRT_FLOAT_AS_DOUBLE=ON`) directories with Ninja + Clang 23, and run `pbrt_test`. Note that upstream `v4` has two pre-existing FP64 test failures (`BVHLightSampling.PointVaryPower`, `SphericalTriangleArea.RandomSampling`).
- **`v4o/`**: Configure `v4o/build` (FP32) and `v4o/build-double` (`-DPBRT_FLOAT_AS_DOUBLE=ON -DPBRT_PGO_MODE=OFF`) with Ninja + Clang 23, and run `ctest --test-dir <dir> -R '^pbrt_unit_test$' --output-on-failure`.
- **`v4z/`**: Run `make -C v4z all` (FP32) and `make -C v4z FLOAT_AS_DOUBLE=1 all` (FP64) with Clang 23 (builds all 7 CLIs + `test_zstd` + `pbrt_test`, verifies Zero-CRT, and runs tests).
- **`cs/`**: Run `dotnet test cs/Pbrt.sln -c Release` for FP32. For FP64, always pass `-p:PbrtFloatAsDouble=true` (never `-p:DefineConstants=...`, so separate `obj-double`/`bin-double` directories and defines are used).
- **`c/`**: Run `make -C c apps test check-zero-crt` (FP32) and `make -C c FLOAT_AS_DOUBLE=1 apps test check-zero-crt` (FP64).
- **`ll/`**: Follow [ll/AGENTS.md](ll/AGENTS.md) (`lml lint`, `lml test`, `make`, `python3 tests/check_packages.py`, plus `make FLOAT_AS_DOUBLE=1` and `make FLOAT_AS_DOUBLE=1 test`).
