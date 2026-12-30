# pbrt-ports project rules

## Accuracy-preserving optimizations only

Apply this rule to every port (`cs/`, `v4o/`, `cpp/`, `c/`, `ll/`, `zig/`, `minst/`), including build flags and dependency updates. **Never trade rendering accuracy for speed or lower memory use.** Use `v4/` (the `csjune/pbrt-v4` fork) as the reference for rendering semantics. When fixing upstream-origin (`v4`) precision or algorithm defects, apply the equivalent fix across all affected ports (`v4/`, `v4o/`, `cpp/`, `cs/`, `c/`, `ll/`, `zig/`, `minst/`) so all eight stay consistent (confirm policy first if a change affects existing `.pbrt` scene or CLI compatibility). If accuracy preservation cannot be demonstrated, do not apply the optimization.

- Preserve scene geometry, intersections, shading, texture filtering and numerical precision. Do not replace curved surfaces with triangles, discard valid roots, or introduce lossy storage or lower-precision math for speed.
- Preserve the estimator and its sampling support. Keep sampling probabilities consistent with PDF/PMF evaluation and MIS weights. Do not truncate distribution tails or reduce sample count, path depth or resolution to claim a speedup.
- Add or extend a regression test for the affected path. Compare against the unoptimized implementation under identical settings and check representative renders for NaNs and infinities. For deterministic changes, check decoded pixels; if sampling changes, verify the distribution and convergence rather than relying on a single noisy render. A faster benchmark alone is not evidence of correctness.

For LLVM IR work, also follow [the LL authoring rules](ll/AGENTS.md).

Keep every PBRT implementation module in `minst/` in Minst source (`.ms`). Only general-purpose lml packages and the Minst compiler runtime may supply external code. The build must work without compiling, linking or invoking another PBRT implementation. Use the other ports only for comparison and testing. Keep numerical reference data separate from executable code.

## Scope of accuracy renders

- Run validation renders in a cloud session whenever possible. Use local rendering only for cases the cloud session cannot run, and record the reason. Keep private inputs and credentials on the local machine. A benchmark explicitly comparing local and cloud hardware needs a run on each.
- For routine cloud builds, renders and result collection with fixed instructions, prefer a lightweight model with low reasoning effort. Set these explicitly when starting or resuming a session. Keep all render settings and checks intact. Use higher reasoning effort when needed to diagnose discrepancies.
- Reserve temperature and system load checks for performance benchmarks. Do not pause or throttle accuracy renders, builds or functional tests based on temperature or background CPU load.
- For each implementation, review all changes since its last verified baseline, including shared code, build flags and dependencies. Render only changed implementations and, for each one, only scenes that can exercise the affected paths. Include all scenes that could be affected if a change is broad. Skip rendering for documentation-only changes.
- Reuse verified results for unchanged pairs, including `v4/` references, when the relevant code, scene assets, precision, seed, SPP and other render settings still match. Generate missing or invalid references only for the selected comparisons. Keep applicable repeat and seed checks.
- Report which pairs were rerendered or reused and why. Require a full matrix only when every pair is affected or the user explicitly requests it. Apply this scope to accuracy renders only. Keep the regression and FP32/FP64 checks for affected ports.

## Verification (FP32 and FP64)

Test both FP32 and FP64 for affected ports (see `.github/workflows/ci.yml` for pinned LLVM 23 / `lml` bootstrap steps and `tools/check_*.py` CLI parity checks):

- **`v4/`**: Configure separate `v4/build` (FP32) and `v4/build-double` (`-DPBRT_FLOAT_AS_DOUBLE=ON`) directories with Ninja + Clang 23, and run `pbrt_test`. Note that upstream `v4` has two pre-existing FP64 test failures (`BVHLightSampling.PointVaryPower`, `SphericalTriangleArea.RandomSampling`).
- **`v4o/`**: Configure `v4o/build` (FP32) and `v4o/build-double` (`-DPBRT_FLOAT_AS_DOUBLE=ON -DPBRT_PGO_MODE=OFF`) with Ninja + Clang 23, and run `ctest --test-dir <dir> -R '^pbrt_unit_test$' --output-on-failure`.
- **`cpp/`**: Run `make -C cpp all` (FP32) and `make -C cpp FLOAT_AS_DOUBLE=1 all` (FP64) with Clang 23 (builds all 7 CLIs + `test_zstd` + `pbrt_test`, verifies Zero-CRT, and runs tests).
- **`cs/`**: Run `dotnet test cs/Pbrt.sln -c Release` for FP32. For FP64, always pass `-p:PbrtFloatAsDouble=true` (never `-p:DefineConstants=...`, so separate `obj-double`/`bin-double` directories and defines are used).
- **`c/`**: Run `make -C c apps test check-zero-crt` (FP32) and `make -C c FLOAT_AS_DOUBLE=1 apps test check-zero-crt` (FP64).
- **`ll/`**: Follow [ll/AGENTS.md](ll/AGENTS.md) (`lml lint`, `lml test`, `make`, `python3 tests/check_packages.py`, plus `make FLOAT_AS_DOUBLE=1` and `make FLOAT_AS_DOUBLE=1 test`).
- **`zig/`**: Run `make -C zig test` (FP32) and `make -C zig FLOAT_AS_DOUBLE=1 test` (FP64) with Zig 0.17.1 (builds all 7 CLIs, verifies Zero-CRT, and runs unit tests; `make -C zig check-all-targets` cross-builds & verifies Zero-CRT across all 5 targets).
- **`minst/`** — Run `make -C minst all` and `make -C minst FLOAT_AS_DOUBLE=1 all`. Run `python3 tools/check_minst_cli.py --check-libraries minst/build` and repeat with `--fp64 minst/build-double` to verify all seven CLIs and the dependencies of the nine binaries.
