; Stable PBRT sampler ABI. The scene-specific direction/point tables and
; lazy per-dimension Sobol cache remain renderer-owned.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }

declare void @lml_thread_yield()
declare void @lml_sobol_prepare8(ptr, ptr, ptr) nounwind

; Lazily-initialized transposed & bit-reversed 8-wide SIMD Sobol table (128 blocks x 52 bits x <8 x i32> = 208 KiB, 32B aligned)
@g_sobol_rev_state = internal global i32 0, align 4
@g_sobol_matrices32_rev = internal global [128 x [52 x <8 x i32>]] zeroinitializer, align 32
@g_sobol_dim_seed0 = internal global [128 x <8 x i32>] zeroinitializer, align 32

@g_sobol_matrices32 = external constant [212992 x i8]
@g_pmj02_samples = external constant [2621440 x i8]
@g_bluenoise_textures = external constant [1572864 x i8]

declare float @lml_balance_heuristic(i32, float, i32, float) nounwind

define dso_local float @pbrt_balance_heuristic(i32 %nf, float %fpdf, i32 %ng, float %gpdf) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_balance_heuristic(i32 %nf, float %fpdf, i32 %ng, float %gpdf)
  ret float %result
}

; PBRT uses Float here (including the square) and tests the numerator
; before dividing. Keep the empty-distribution guard used by all callers.
define dso_local float @pbrt_power_heuristic(i32 %nf, float %fpdf, i32 %ng, float %gpdf) nounwind memory(none) alwaysinline {
entry:
  %a = sitofp i32 %nf to float
  %b = sitofp i32 %ng to float
  %f = fmul float %a, %fpdf
  %g = fmul float %b, %gpdf
  %f2 = fmul float %f, %f
  %inf = fcmp oeq float %f2, 0x7FF0000000000000
  br i1 %inf, label %full, label %ratio
full:
  ret float 1.0
ratio:
  %g2 = fmul float %g, %g
  %sum = fadd float %f2, %g2
  %empty = fcmp oeq float %sum, 0.0
  %den = select i1 %empty, float 1.0, float %sum
  %result = fdiv float %f2, %den
  ret float %result
}

declare %struct.Vec2f @lml_sample_uniform_disk_polar(%struct.Vec2f) nounwind

define dso_local %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec2f @lml_sample_uniform_disk_polar(%struct.Vec2f %u)
  ret %struct.Vec2f %result
}

declare %struct.Vec2f @lml_sample_uniform_disk_concentric(%struct.Vec2f) nounwind

define dso_local %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec2f @lml_sample_uniform_disk_concentric(%struct.Vec2f %u)
  ret %struct.Vec2f %result
}

declare %struct.Vec3f @lml_sample_cosine_hemisphere(%struct.Vec2f) nounwind

define dso_local %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_sample_cosine_hemisphere(%struct.Vec2f %u)
  ret %struct.Vec3f %result
}

declare float @lml_cosine_hemisphere_pdf(float) nounwind

define dso_local float @pbrt_cosine_hemisphere_pdf(float %cos_theta) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_cosine_hemisphere_pdf(float %cos_theta)
  ret float %result
}

declare %struct.Vec3f @lml_sample_uniform_hemisphere(%struct.Vec2f) nounwind

define dso_local %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_sample_uniform_hemisphere(%struct.Vec2f %u)
  ret %struct.Vec3f %result
}

declare %struct.Vec3f @lml_sample_uniform_sphere(%struct.Vec2f) nounwind

define dso_local %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_sample_uniform_sphere(%struct.Vec2f %u)
  ret %struct.Vec3f %result
}

declare %struct.Vec3f @lml_sample_uniform_cone(%struct.Vec2f, float) nounwind

define dso_local %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f %u, float %cos_theta_max) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_sample_uniform_cone(%struct.Vec2f %u, float %cos_theta_max)
  ret %struct.Vec3f %result
}

declare float @lml_uniform_cone_pdf(float) nounwind

define dso_local float @pbrt_uniform_cone_pdf(float %cos_theta_max) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_uniform_cone_pdf(float %cos_theta_max)
  ret float %result
}

declare %struct.Vec3f @lml_sample_uniform_triangle_barycentric(%struct.Vec2f) nounwind

define dso_local %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_sample_uniform_triangle_barycentric(%struct.Vec2f %u)
  ret %struct.Vec3f %result
}

declare float @lml_sample_exponential_with_inv_rate(float, float) nounwind

define dso_local float @pbrt_sample_exponential_with_inv_rate(float %u_in, float %inv_sigma) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_sample_exponential_with_inv_rate(float %u_in, float %inv_sigma)
  ret float %result
}

declare float @lml_sample_exponential(float, float) nounwind

define dso_local float @pbrt_sample_exponential(float %u, float %a) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_sample_exponential(float %u, float %a)
  ret float %result
}

declare float @lml_linear_pdf(float, float, float) nounwind

define dso_local float @pbrt_linear_pdf(float %x, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_linear_pdf(float %x, float %a, float %b)
  ret float %result
}

declare float @lml_sample_linear(float, float, float) nounwind

define dso_local float @pbrt_sample_linear(float %u, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_sample_linear(float %u, float %a, float %b)
  ret float %result
}

declare float @lml_invert_linear_sample(float, float, float) nounwind

define dso_local float @pbrt_invert_linear_sample(float %x, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_invert_linear_sample(float %x, float %a, float %b)
  ret float %result
}

declare float @lml_bilinear_pdf(%struct.Vec2f, ptr) nounwind

define dso_local float @pbrt_bilinear_pdf(%struct.Vec2f %p, ptr captures(none) %w) nounwind memory(read) alwaysinline {
entry:
  %result = call float @lml_bilinear_pdf(%struct.Vec2f %p, ptr %w)
  ret float %result
}

declare %struct.Vec2f @lml_sample_bilinear(%struct.Vec2f, ptr) nounwind

define dso_local %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u, ptr captures(none) %w) nounwind memory(read) alwaysinline {
entry:
  %result = call %struct.Vec2f @lml_sample_bilinear(%struct.Vec2f %u, ptr %w)
  ret %struct.Vec2f %result
}

declare %struct.Vec2f @lml_invert_bilinear_sample(%struct.Vec2f, ptr) nounwind

define dso_local %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %p, ptr captures(none) %w) nounwind memory(read) alwaysinline {
entry:
  %result = call %struct.Vec2f @lml_invert_bilinear_sample(%struct.Vec2f %p, ptr %w)
  ret %struct.Vec2f %result
}

declare i32 @lml_pc1d_init_f32_sequential(ptr, ptr, i32, float, float) nounwind

define dso_local i32 @pbrt_pc1d_init(ptr noalias captures(address_is_null) %pc, ptr noalias captures(address_is_null) %values, i32 %n, float %min_v, float %max_v) nounwind alwaysinline {
entry:
  %result = call i32 @lml_pc1d_init_f32_sequential(ptr %pc, ptr %values, i32 %n, float %min_v, float %max_v)
  ret i32 %result
}

declare void @lml_pc1d_free(ptr) nounwind

define dso_local void @pbrt_pc1d_free(ptr captures(none) %pc) nounwind alwaysinline {
entry:
  call void @lml_pc1d_free(ptr %pc)
  ret void
}

declare float @lml_pc1d_sample(ptr, float, ptr, ptr) nounwind

define dso_local float @pbrt_pc1d_sample(ptr noalias captures(none) %pc, float %u, ptr noalias captures(address_is_null) %out_pdf, ptr noalias captures(address_is_null) %out_off) nounwind memory(read, argmem: readwrite) alwaysinline {
entry:
  %result = call float @lml_pc1d_sample(ptr %pc, float %u, ptr %out_pdf, ptr %out_off)
  ret float %result
}

declare float @lml_radical_inverse_indexed_f32(i32, i64) nounwind

define dso_local float @pbrt_radical_inverse_indexed(i32 %base_idx, i64 %a_in) nounwind memory(read) alwaysinline {
entry:
  %result = call float @lml_radical_inverse_indexed_f32(i32 %base_idx, i64 %a_in)
  ret float %result
}

declare float @lml_owen_scrambled_radical_inverse_indexed_f32(i32, i64, i32) nounwind

define dso_local float @pbrt_owen_scrambled_radical_inverse_indexed(i32 %base_idx, i64 %a_in, i32 %hash) nounwind memory(read) alwaysinline {
entry:
  %result = call float @lml_owen_scrambled_radical_inverse_indexed_f32(i32 %base_idx, i64 %a_in, i32 %hash)
  ret float %result
}

declare void @lml_halton_lut_init() nounwind

define dso_local void @pbrt_halton_lut_init() nounwind alwaysinline {
entry:
  call void @lml_halton_lut_init()
  ret void
}

declare float @lml_halton_scrambled_radical_inverse_preinitialized(i32, i64, i32) nounwind

define dso_local float @pbrt_halton_scrambled_radical_inverse_preinitialized(i32 %base_idx, i64 %a_in, i32 %seed) nounwind alwaysinline {
entry:
  %result = call float @lml_halton_scrambled_radical_inverse_preinitialized(i32 %base_idx, i64 %a_in, i32 %seed)
  ret float %result
}

declare float @lml_halton_scrambled_radical_inverse(i32, i64, i32) nounwind

define dso_local float @pbrt_halton_scrambled_radical_inverse(i32 %base_idx, i64 %a_in, i32 %seed) nounwind alwaysinline {
entry:
  %result = call float @lml_halton_scrambled_radical_inverse(i32 %base_idx, i64 %a_in, i32 %seed)
  ret float %result
}

declare i32 @lml_fast_owen_scramble(i32, i32) nounwind

define dso_local i32 @pbrt_fast_owen_scramble(i32 %v_in, i32 %seed) nounwind memory(none) alwaysinline {
entry:
  %result = call i32 @lml_fast_owen_scramble(i32 %v_in, i32 %seed)
  ret i32 %result
}

declare float @lml_sobol_sample(ptr, i64, i32, i32, i32) nounwind

define dso_local float @pbrt_sobol_sample(i64 %a_in, i32 %dim, i32 %seed, i32 %do_scramble) nounwind memory(read) alwaysinline {
entry:
  %scramble = icmp ne i32 %do_scramble, 0
  %mode = select i1 %scramble, i32 2, i32 0
  %result = call float @lml_sobol_sample(ptr @g_sobol_matrices32, i64 %a_in, i32 %dim, i32 %seed, i32 %mode)
  ret float %result
}

define internal void @sobol_rev_ensure_init() nounwind noinline cold {
entry:
  br label %check
check:
  %r = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %done = icmp eq i32 %r, 2
  br i1 %done, label %ret_ok, label %chk_busy
chk_busy:
  %busy = icmp eq i32 %r, 1
  br i1 %busy, label %wait_yield, label %try_claim
wait_yield:
  call void @lml_thread_yield()
  br label %check
try_claim:
  %cx = cmpxchg ptr @g_sobol_rev_state, i32 0, i32 1 acq_rel acquire, align 4
  %won = extractvalue { i32, i1 } %cx, 1
  br i1 %won, label %build, label %check
build:
  call void @lml_sobol_prepare8(ptr @g_sobol_matrices32, ptr @g_sobol_matrices32_rev, ptr @g_sobol_dim_seed0)
  store atomic i32 2, ptr @g_sobol_rev_state release, align 4
  br label %ret_ok
ret_ok:
  ret void
}

define dso_local void @pbrt_sobol_simd_init() nounwind {
entry:
  %r = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %ok = icmp eq i32 %r, 2
  br i1 %ok, label %done, label %init
init:
  call void @sobol_rev_ensure_init()
  br label %done
done:
  ret void
}

declare <8 x float> @lml_sobol_sample_prepared_block8(ptr, i64, i32, <8 x i32>, i32) nounwind

define dso_local <8 x float> @pbrt_sobol_sample_prepared_block8(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble) nounwind memory(read) alwaysinline {
entry:
  %result = call <8 x float> @lml_sobol_sample_prepared_block8(ptr @g_sobol_matrices32_rev, i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble)
  ret <8 x float> %result
}

define dso_local <8 x float> @pbrt_sobol_sample_block8(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble) nounwind {
entry:
  %ready = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %ok = icmp eq i32 %ready, 2
  br i1 %ok, label %go, label %init
init:
  call void @sobol_rev_ensure_init()
  br label %go
go:
  %r = tail call <8 x float> @pbrt_sobol_sample_prepared_block8(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble)
  ret <8 x float> %r
}

define dso_local <8 x float> @pbrt_sobol_sample_block8_seed0(i64 %a_in, i32 %dim_block) nounwind {
entry:
  %ready = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %ok = icmp eq i32 %ready, 2
  br i1 %ok, label %go, label %init
init:
  call void @sobol_rev_ensure_init()
  br label %go
go:
  %blk = and i32 %dim_block, 127
  %blk64 = zext nneg i32 %blk to i64
  %sp = getelementptr inbounds [128 x <8 x i32>], ptr @g_sobol_dim_seed0, i64 0, i64 %blk64
  %seeds = load <8 x i32>, ptr %sp, align 32
  %r = tail call <8 x float> @pbrt_sobol_sample_prepared_block8(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 1)
  ret <8 x float> %r
}

declare %struct.Vec2f @lml_get_pmj02bn_sample(ptr, i32, i32) nounwind

define dso_local %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 %set_idx, i32 %sample_idx) nounwind memory(read) alwaysinline {
entry:
  %result = call %struct.Vec2f @lml_get_pmj02bn_sample(ptr @g_pmj02_samples, i32 %set_idx, i32 %sample_idx)
  ret %struct.Vec2f %result
}

declare float @lml_bluenoise_unorm_f32(ptr, i32, i32, i32) nounwind

define dso_local float @pbrt_bluenoise_unorm_f32(i32 %tex_idx, i32 %px, i32 %py) nounwind memory(read) alwaysinline {
entry:
  %result = call float @lml_bluenoise_unorm_f32(ptr @g_bluenoise_textures, i32 %tex_idx, i32 %px, i32 %py)
  ret float %result
}

declare i64 @lml_encode_morton2(i32, i32) nounwind

define dso_local i64 @pbrt_encode_morton2(i32 %x, i32 %y) nounwind memory(none) alwaysinline {
entry:
  %result = call i64 @lml_encode_morton2(i32 %x, i32 %y)
  ret i64 %result
}
