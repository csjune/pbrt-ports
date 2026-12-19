# pbrt-ports project rules

## Accuracy-preserving optimizations only

Apply this rule to every port (`cs/`, `v4o/`, `c/`, `ll/`), including build flags and dependency updates. **Never trade rendering accuracy for speed or lower memory use.** Use upstream `v4/` as the reference for rendering semantics. If accuracy preservation cannot be demonstrated, do not apply the optimization.

- Preserve scene geometry, intersections, shading, texture filtering and numerical precision. Do not replace curved surfaces with triangles, discard valid roots, or introduce lossy storage or lower-precision math for speed.
- Preserve the estimator and its sampling support. Keep sampling probabilities consistent with PDF/PMF evaluation and MIS weights. Do not truncate distribution tails or reduce sample count, path depth or resolution to claim a speedup.
- Add or extend a regression test for the affected path. Compare against the unoptimized implementation under identical settings and check representative renders for NaNs and infinities. For deterministic changes, check decoded pixels; if sampling changes, verify the distribution and convergence rather than relying on a single noisy render. A faster benchmark alone is not evidence of correctness.

For LLVM IR work, also follow [the LL authoring rules](ll/AGENTS.md).

## CPU benchmarks

For official five-way runs use **six threads on six physical P-cores**. The validated reference-host CPU IDs are `0,1,2,3,6,7`. If any is unavailable, not a P-core or shares a physical core with another selected CPU, stop rather than substituting CPUs. Other masks are for separate experiments only.

Use only verified performance cores (P-cores) for benchmark warmups and timed runs across all ports and upstream `v4`. Pin the same CPU set and match the render thread count to it. Do not guess CPU IDs or fall back to E-cores. Keep results and resume checkpoints separate when CPU sets change.
