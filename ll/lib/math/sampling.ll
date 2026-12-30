; Stable PBRT sampler ABI. The scene-specific direction/point tables and
; lazy per-dimension Sobol cache remain renderer-owned.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }

declare i64 @lml_murmur_hash64a(ptr captures(none), i64, i64) nounwind memory(read)
declare i64 @lml_hash_f32(float, i64) nounwind memory(none)
declare void @lml_rng_set_sequence(ptr captures(none), i64, i64) nounwind memory(argmem: write)

; VolPath seeds the segment PCG with two distinct Float keys. Both
; inputs are [0,1) samples (including +0), not widened integers or seeds.
define dso_local void @pbrt_seed_medium_rng(ptr captures(none) %rng, float %u0, float %u1) nounwind memory(argmem: write) alwaysinline {
entry:
  %seq = call i64 @lml_hash_f32(float %u0, i64 0)
  %offset = call i64 @lml_hash_f32(float %u1, i64 0)
  call void @lml_rng_set_sequence(ptr %rng, i64 %seq, i64 %offset)
  ret void
}

; Hash the signed pixel, sample, depth and seed as five packed i32s.
; The original direction, including signed zero, is part of both streams.
define internal i64 @wavefront_offset(%struct.Vec3f %d, i32 %x, i32 %y, i32 %sample, i32 %depth, i32 %seed) nounwind memory(none) alwaysinline {
entry:
  %key = alloca %struct.Vec3f, align 8
  %path = alloca [5 x i32], align 8
  %k0 = insertvalue [5 x i32] poison, i32 %x, 0
  %k1 = insertvalue [5 x i32] %k0, i32 %y, 1
  %k2 = insertvalue [5 x i32] %k1, i32 %sample, 2
  %k3 = insertvalue [5 x i32] %k2, i32 %depth, 3
  %k4 = insertvalue [5 x i32] %k3, i32 %seed, 4
  store [5 x i32] %k4, ptr %path, align 8
  %mix = call i64 @lml_murmur_hash64a(ptr %path, i64 20, i64 0)
  store %struct.Vec3f %d, ptr %key, align 8
  %direction = call i64 @lml_murmur_hash64a(ptr %key, i64 ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i64 1) to i64), i64 0)
  %offset = xor i64 %direction, %mix
  ret i64 %offset
}

define dso_local void @pbrt_seed_shadow_rng(ptr captures(none) %rng, %struct.Vec3f %o, %struct.Vec3f %d, i32 %x, i32 %y, i32 %sample, i32 %depth, i32 %seed) nounwind memory(argmem: write) alwaysinline {
entry:
  %key = alloca %struct.Vec3f, align 8
  store %struct.Vec3f %o, ptr %key, align 8
  %seq = call i64 @lml_murmur_hash64a(ptr %key, i64 ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i64 1) to i64), i64 0)
  %offset = call i64 @wavefront_offset(%struct.Vec3f %d, i32 %x, i32 %y, i32 %sample, i32 %depth, i32 %seed)
  call void @lml_rng_set_sequence(ptr %rng, i64 %seq, i64 %offset)
  ret void
}

; Free-flight distances use Hash(o, tMax) before normalizing the ray.
; Keep the hit distance contiguous with the origin in both precisions.
define dso_local void @pbrt_seed_wavefront_medium_rng(ptr captures(none) %rng, %struct.Vec3f %o, %struct.Vec3f %d, float %tmax, i32 %x, i32 %y, i32 %sample, i32 %depth, i32 %seed) nounwind memory(argmem: write) alwaysinline {
entry:
  %key = alloca [4 x float], align 8
  store %struct.Vec3f %o, ptr %key, align 8
  %t = getelementptr inbounds [4 x float], ptr %key, i64 0, i64 3
  store float %tmax, ptr %t, align 4
  %seq = call i64 @lml_murmur_hash64a(ptr %key, i64 ptrtoint (ptr getelementptr ([4 x float], ptr null, i64 1) to i64), i64 0)
  %offset = call i64 @wavefront_offset(%struct.Vec3f %d, i32 %x, i32 %y, i32 %sample, i32 %depth, i32 %seed)
  call void @lml_rng_set_sequence(ptr %rng, i64 %seq, i64 %offset)
  ret void
}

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
  %inf = fcmp oeq float %f2, f0x7F800000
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

declare float @llvm.sqrt.f32(float)
declare float @llvm.fabs.f32(float)
declare float @lml_safe_sqrtf(float) nounwind memory(none)
declare { float, float } @pbrt_cpu_sincos_pairf(float) nounwind memory(none)

define internal %struct.Vec2f @disk_point(float %radius, float %theta) nounwind memory(none) alwaysinline {
entry:
  %sc = call { float, float } @pbrt_cpu_sincos_pairf(float %theta)
  %sin = extractvalue { float, float } %sc, 0
  %cos = extractvalue { float, float } %sc, 1
  %x = fmul float %radius, %cos
  %y = fmul float %radius, %sin
  %v0 = insertvalue %struct.Vec2f poison, float %x, 0
  %v1 = insertvalue %struct.Vec2f %v0, float %y, 1
  ret %struct.Vec2f %v1
}

define dso_local %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %radius = call float @llvm.sqrt.f32(float %u0)
  %theta = fmul float f0x40C90FDB, %u1
  %result = call %struct.Vec2f @disk_point(float %radius, float %theta)
  ret %struct.Vec2f %result
}

define dso_local %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %twice_x = fmul float 2.0, %u0
  %twice_y = fmul float 2.0, %u1
  %x = fsub float %twice_x, 1.0
  %y = fsub float %twice_y, 1.0
  %zx = fcmp oeq float %x, 0.0
  %zy = fcmp oeq float %y, 0.0
  %central = and i1 %zx, %zy
  br i1 %central, label %center, label %map
center:
  ret %struct.Vec2f zeroinitializer
map:
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %horizontal = fcmp ogt float %ax, %ay
  %radius = select i1 %horizontal, float %x, float %y
  %minor = select i1 %horizontal, float %y, float %x
  %ratio = fdiv float %minor, %radius
  %angle = fmul float f0x3F490FDB, %ratio
  %complement = fsub float f0x3FC90FDB, %angle
  %theta = select i1 %horizontal, float %angle, float %complement
  %result = call %struct.Vec2f @disk_point(float %radius, float %theta)
  ret %struct.Vec2f %result
}

define dso_local %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %disk = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u)
  %x = extractvalue %struct.Vec2f %disk, 0
  %y = extractvalue %struct.Vec2f %disk, 1
  ; The order of the two subtractions decides whether a rim sample has zero PDF.
  %xx = fmul float %x, %x
  %yy = fmul float %y, %y
  %rest = fsub float 1.0, %xx
  %zz = fsub float %rest, %yy
  %z = call float @lml_safe_sqrtf(float %zz)
  %v0 = insertvalue %struct.Vec3f poison, float %x, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %y, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %z, 2
  ret %struct.Vec3f %v2
}

declare float @lml_cosine_hemisphere_pdf(float) nounwind

define dso_local float @pbrt_cosine_hemisphere_pdf(float %cos_theta) nounwind memory(none) alwaysinline {
entry:
  %result = call float @lml_cosine_hemisphere_pdf(float %cos_theta)
  ret float %result
}

; Round z*z and u*cosThetaMax independently before subtracting or adding.
define dso_local %struct.Vec3f @pbrt_uniform_direction(float %z, float %u1) alwaysinline nounwind memory(none) {
entry:
  %square = fmul float %z, %z
  %rem = fsub float 1.0, %square
  %radius = call float @lml_safe_sqrtf(float %rem)
  %phi = fmul float f0x40C90FDB, %u1
  %sc = call { float, float } @pbrt_cpu_sincos_pairf(float %phi)
  %sin = extractvalue { float, float } %sc, 0
  %cos = extractvalue { float, float } %sc, 1
  %x = fmul float %radius, %cos
  %y = fmul float %radius, %sin
  %v0 = insertvalue %struct.Vec3f poison, float %x, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %y, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %z, 2
  ret %struct.Vec3f %v2
}

define dso_local %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %z = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %result = call %struct.Vec3f @pbrt_uniform_direction(float %z, float %u1)
  ret %struct.Vec3f %result
}

define dso_local %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u) nounwind memory(none) alwaysinline {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %twice = fmul float 2.0, %u0
  %z = fsub float 1.0, %twice
  %result = call %struct.Vec3f @pbrt_uniform_direction(float %z, float %u1)
  ret %struct.Vec3f %result
}

define dso_local %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f %u, float %cos_theta_max) nounwind memory(none) alwaysinline {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %left = fsub float 1.0, %u0
  %right = fmul float %u0, %cos_theta_max
  %z = fadd float %left, %right
  %result = call %struct.Vec3f @pbrt_uniform_direction(float %z, float %u1)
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
  ; SampleUniformTriangle subtracts in sequence, not 1 - (b0+b1).
  %b0 = extractvalue %struct.Vec3f %result, 0
  %b1 = extractvalue %struct.Vec3f %result, 1
  %rem = fsub float 1.0, %b0
  %b2 = fsub float %rem, %b1
  %b = insertvalue %struct.Vec3f %result, float %b2, 2
  ret %struct.Vec3f %b
}

; Preserve free flights even when subtracting the sample from one would
; lose every bit. Round log1p at the active precision before scaling.
declare float @pbrt_cpu_log1pf(float) nounwind memory(none)

define internal float @exponential_depth(float %u) nounwind memory(none) alwaysinline {
entry:
  %neg = fneg float %u
  %log = call float @pbrt_cpu_log1pf(float %neg)
  %depth = fneg float %log
  ret float %depth
}

define dso_local float @pbrt_sample_exponential_with_inv_rate(float %u_in, float %inv_sigma) nounwind memory(none) alwaysinline {
entry:
  %depth = call float @exponential_depth(float %u_in)
  %result = fmul float %depth, %inv_sigma
  ret float %result
}

define dso_local float @pbrt_sample_exponential(float %u, float %a) nounwind memory(none) alwaysinline {
entry:
  %depth = call float @exponential_depth(float %u)
  %result = fdiv float %depth, %a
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
  ; Match PBRT's left-to-right sums for finite patch weights. Keep the
  ; scaled implementation for degenerate or out-of-range inputs.
  %x = extractvalue %struct.Vec2f %p, 0
  %y = extractvalue %struct.Vec2f %p, 1
  %xlo = fcmp oge float %x, 0.0
  %xhi = fcmp ole float %x, 1.0
  %ylo = fcmp oge float %y, 0.0
  %yhi = fcmp ole float %y, 1.0
  %xok = and i1 %xlo, %xhi
  %yok = and i1 %ylo, %yhi
  %inside = and i1 %xok, %yok
  br i1 %inside, label %density, label %fallback

density:
  %p1 = getelementptr float, ptr %w, i64 1
  %p2 = getelementptr float, ptr %w, i64 2
  %p3 = getelementptr float, ptr %w, i64 3
  %w0 = load float, ptr %w, align 4
  %w1 = load float, ptr %p1, align 4
  %w2 = load float, ptr %p2, align 4
  %w3 = load float, ptr %p3, align 4
  %w01 = fadd float %w0, %w1
  %w012 = fadd float %w01, %w2
  %sum = fadd float %w012, %w3
  %mx = fsub float 1.0, %x
  %my = fsub float 1.0, %y
  %b0 = fmul float %mx, %my
  %b1 = fmul float %x, %my
  %b2 = fmul float %mx, %y
  %b3 = fmul float %x, %y
  %a0 = fmul float %b0, %w0
  %a1 = fmul float %b1, %w1
  %a2 = fmul float %b2, %w2
  %a3 = fmul float %b3, %w3
  %a01 = fadd float %a0, %a1
  %a012 = fadd float %a01, %a2
  %a = fadd float %a012, %a3
  %num = fmul float 4.0, %a
  %pos = fcmp ogt float %sum, 0.0
  %finite = fcmp olt float %sum, f0x7F800000
  %ok = and i1 %pos, %finite
  %numok = fcmp olt float %num, f0x7F800000
  %valid = and i1 %ok, %numok
  br i1 %valid, label %done, label %fallback
done:
  %pdf = fdiv float %num, %sum
  ret float %pdf
fallback:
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

@g_vdc_sobol_matrices = external constant [10400 x i8]
@g_vdc_sobol_matrices_inv = external constant [10816 x i8]
declare i64 @llvm.cttz.i64(i64, i1)

; XOR the columns selected by the low 52 bits of a frame or pixel code.
define internal i64 @sobol_columns(ptr captures(none) %row, i64 %bits) nounwind memory(argmem: read) alwaysinline {
entry:
  %masked = and i64 %bits, 4503599627370495
  br label %loop
loop:
  %b = phi i64 [ %masked, %entry ], [ %rest, %step ]
  %sum = phi i64 [ 0, %entry ], [ %next, %step ]
  %empty = icmp eq i64 %b, 0
  br i1 %empty, label %done, label %step
step:
  %col = call i64 @llvm.cttz.i64(i64 %b, i1 true)
  %p = getelementptr i64, ptr %row, i64 %col
  %v = load i64, ptr %p, align 8
  %next = xor i64 %sum, %v
  %dec = sub i64 %b, 1
  %rest = and i64 %b, %dec
  br label %loop
done:
  ret i64 %sum
}

; SobolIntervalToIndex: the pixel selects a dyadic interval in dimensions
; 0 and 1, not a per-pixel randomization of the sample number. The 26th
; inverse row consumes all 52 bits, so there is no corresponding frame row.
define dso_local i64 @pbrt_sobol_interval_to_index(i32 %m, i64 %frame, i32 %x, i32 %y) nounwind memory(read) {
entry:
  %row = sub i32 %m, 1
  %outside = icmp uge i32 %row, 26
  br i1 %outside, label %unit, label %setup
unit:
  ret i64 %frame
setup:
  %r = zext i32 %row to i64
  %offset = mul i64 %r, 52
  %last = icmp eq i32 %m, 26
  br i1 %last, label %pixel, label %shift
shift:
  %vdc = getelementptr i64, ptr @g_vdc_sobol_matrices, i64 %offset
  %delta = call i64 @sobol_columns(ptr %vdc, i64 %frame)
  br label %pixel
pixel:
  %flip = phi i64 [ 0, %setup ], [ %delta, %shift ]
  %m64 = zext i32 %m to i64
  %x64 = zext i32 %x to i64
  %y64 = zext i32 %y to i64
  %hi = shl i64 %x64, %m64
  %xy = or i64 %hi, %y64
  %code = xor i64 %xy, %flip
  %inv = getelementptr i64, ptr @g_vdc_sobol_matrices_inv, i64 %offset
  %low = call i64 @sobol_columns(ptr %inv, i64 %code)
  %m2 = shl i64 %m64, 1
  %base = shl i64 %frame, %m2
  %index = xor i64 %base, %low
  ret i64 %index
}

declare float @lml_sobol_sample(ptr, i64, i32, i32, i32) nounwind

define dso_local float @pbrt_sobol_sample_mode(i64 %index, i32 %dim, i32 %seed, i32 %mode) nounwind memory(read) alwaysinline {
entry:
  %result = call float @lml_sobol_sample(ptr @g_sobol_matrices32, i64 %index, i32 %dim, i32 %seed, i32 %mode)
  ret float %result
}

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

declare i16 @lml_bluenoise_texel_u16(ptr, i32, i32, i32) nounwind memory(read)

define dso_local float @pbrt_bluenoise_unorm_f32(i32 %tex_idx, i32 %px, i32 %py) nounwind memory(read) alwaysinline {
entry:
  ; The table stores [texture][x][y], while the generic lookup uses row-major
  ; [texture][y][x]. PBRT divides by 65535.f in binary32 in both builds.
  %texel = call i16 @lml_bluenoise_texel_u16(ptr @g_bluenoise_textures, i32 %tex_idx, i32 %py, i32 %px)
  %bn_value = uitofp i16 %texel to float
  %bn_result = fdiv float %bn_value, 65535.0
  ret float %bn_result
}

; PMJ02BN set zero is divided into a periodic tile of equal-sized bins.
; Store source indices in table order. Eight levels cover up to 16384 spp.
; Larger budgets use the original point order directly.
@pmj_order = internal global [8 x [65536 x i16]] zeroinitializer, align 64
@pmj_state = internal global [8 x i32] zeroinitializer, align 32
declare i32 @llvm.ctlz.i32(i32, i1 immarg)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)

define internal void @pmj_build_order(ptr %order, i32 %side, i32 %capacity) nounwind {
entry:
  %counts = alloca [16384 x i16], align 16
  %single = icmp eq i32 %capacity, 1
  %scale = uitofp i32 %side to float
  br i1 %single, label %loop, label %clear
clear:
  %cells = mul nuw nsw i32 %side, %side
  %bytes32 = shl nuw nsw i32 %cells, 1
  %bytes = zext i32 %bytes32 to i64
  call void @llvm.memset.p0.i64(ptr %counts, i8 0, i64 %bytes, i1 false)
  br label %loop
loop:
  %index = phi i32 [ 0, %entry ], [ 0, %clear ], [ %next, %store ]
  %p = call %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 0, i32 %index)
  %u = extractvalue %struct.Vec2f %p, 0
  %v = extractvalue %struct.Vec2f %p, 1
  %xf = fmul float %u, %scale
  %yf = fmul float %v, %scale
  %x = fptoui float %xf to i32
  %y = fptoui float %yf to i32
  %row = mul nuw nsw i32 %y, %side
  %cell = add nuw nsw i32 %row, %x
  br i1 %single, label %store, label %rank
rank:
  %countp = getelementptr i16, ptr %counts, i32 %cell
  %count = load i16, ptr %countp, align 2
  %inc = add nuw i16 %count, 1
  store i16 %inc, ptr %countp, align 2
  %pos = zext i16 %count to i32
  %base = mul nuw nsw i32 %cell, %capacity
  %ranked = add nuw nsw i32 %base, %pos
  br label %store
store:
  %slot = phi i32 [ %cell, %loop ], [ %ranked, %rank ]
  %addr = getelementptr i16, ptr %order, i32 %slot
  %source = trunc i32 %index to i16
  store i16 %source, ptr %addr, align 2
  %next = add nuw nsw i32 %index, 1
  %end = icmp eq i32 %next, 65536
  br i1 %end, label %done, label %loop
done:
  ret void
}

define dso_local %struct.Vec2f @pbrt_pmj_pixel(i32 %spp, i32 %x, i32 %y, i32 %index) nounwind {
entry:
  %large = icmp ugt i32 %spp, 16384
  br i1 %large, label %direct, label %prepare
direct:
  %point = call %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 0, i32 %index)
  ret %struct.Vec2f %point
prepare:
  %last = sub i32 %spp, 1
  %clz = call i32 @llvm.ctlz.i32(i32 %last, i1 false)
  %bits = sub nuw nsw i32 33, %clz
  %level = lshr i32 %bits, 1
  %side = lshr i32 256, %level
  %twice = shl i32 %level, 1
  %capacity = shl i32 1, %twice
  %state = getelementptr [8 x i32], ptr @pmj_state, i64 0, i32 %level
  %order = getelementptr [8 x [65536 x i16]], ptr @pmj_order, i64 0, i32 %level
  %st = load atomic i32, ptr %state acquire, align 4
  %ready = icmp eq i32 %st, 2
  br i1 %ready, label %lookup, label %claim
claim:
  %pair = cmpxchg ptr %state, i32 0, i32 1 acq_rel acquire
  %won = extractvalue { i32, i1 } %pair, 1
  br i1 %won, label %build, label %wait
build:
  call void @pmj_build_order(ptr %order, i32 %side, i32 %capacity)
  store atomic i32 2, ptr %state release, align 4
  br label %lookup
wait:
  call void @lml_thread_yield()
  %st2 = load atomic i32, ptr %state acquire, align 4
  %ready2 = icmp eq i32 %st2, 2
  br i1 %ready2, label %lookup, label %wait
lookup:
  %mask = sub i32 %side, 1
  %px = and i32 %x, %mask
  %py = and i32 %y, %mask
  %yoff = mul i32 %py, %side
  %bin = add i32 %yoff, %px
  %base = mul i32 %bin, %capacity
  %imask = sub i32 %capacity, 1
  %rank = and i32 %index, %imask
  %slot = add i32 %base, %rank
  %addr = getelementptr i16, ptr %order, i32 %slot
  %source = load i16, ptr %addr, align 2
  %idx = zext i16 %source to i32
  %p = call %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 0, i32 %idx)
  %u = extractvalue %struct.Vec2f %p, 0
  %v = extractvalue %struct.Vec2f %p, 1
  %scale = uitofp i32 %side to float
  %xf = uitofp i32 %px to float
  %yf = uitofp i32 %py to float
  %sx = fmul float %u, %scale
  %sy = fmul float %v, %scale
  %rx = fsub float %sx, %xf
  %ry = fsub float %sy, %yf
  %out0 = insertvalue %struct.Vec2f poison, float %rx, 0
  %out = insertvalue %struct.Vec2f %out0, float %ry, 1
  ret %struct.Vec2f %out
}

define dso_local float @pbrt_pmj_rotate(float %v, i32 %dim, i32 %x, i32 %y) nounwind memory(read) {
entry:
  %offset = call float @pbrt_bluenoise_unorm_f32(i32 %dim, i32 %x, i32 %y)
  %sum = fadd float %v, %offset
  %wrap = fcmp oge float %sum, 1.0
  %minus = fsub float %sum, 1.0
  %value = select i1 %wrap, float %minus, float %sum
  %out = call float @llvm.minnum.f32(float %value, float f0x3F7FFFFF)
  ret float %out
}

declare i64 @lml_encode_morton2(i32, i32) nounwind

define dso_local i64 @pbrt_encode_morton2(i32 %x, i32 %y) nounwind memory(none) alwaysinline {
entry:
  %result = call i64 @lml_encode_morton2(i32 %x, i32 %y)
  ret i64 %result
}

; v4 AliasTable. Reuse the input weights as thresholds; the two LIFO
; stacks share a scratch allocation. A null PMF or residual saves that
; output for the MLT bootstrap. Power light selection needs both.
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare float @llvm.minnum.f32(float, float)

; Preconditions: 0 < n <= INT_MAX, finite nonnegative weights and positive sum.
define dso_local i1 @pbrt_alias_build(ptr noalias captures(none) %weights, ptr noalias captures(none) %aliases, i32 %n, double %sum, ptr noalias captures(address_is_null) %pmf) nounwind {
entry:
  %keep = icmp ne ptr %pmf, null
  %count = zext i32 %n to i64
  %bytes = shl i64 %count, 2
  %stack = call ptr @lml_alloc_zero(i64 %bytes)
  %oom = icmp eq ptr %stack, null
  %nf = uitofp i32 %n to float
  %sf = fptrunc double %sum to float
  br i1 %oom, label %failed, label %normalize
failed:
  ret i1 false

normalize:
  %i = phi i64 [ 0, %entry ], [ %inc, %scale ]
  %lo = phi i64 [ 0, %entry ], [ %nextLo, %scale ]
  %hi = phi i64 [ %count, %entry ], [ %nextHi, %scale ]
  %wp = getelementptr float, ptr %weights, i64 %i
  %w = load float, ptr %wp, align 4
  ; v4 divides by the Float sum even if the conversion overflowed.
  %p = fdiv float %w, %sf
  br i1 %keep, label %save_p, label %scale
save_p:
  %pp = getelementptr float, ptr %pmf, i64 %i
  store float %p, ptr %pp, align 4
  br label %scale
scale:
  %q = fmul float %p, %nf
  store float %q, ptr %wp, align 4
  %small = fcmp olt float %q, 1.0
  %decHi = sub nuw i64 %hi, 1
  %incLo = add nuw i64 %lo, 1
  %slot = select i1 %small, i64 %lo, i64 %decHi
  %dst = getelementptr i32, ptr %stack, i64 %slot
  %ix = trunc i64 %i to i32
  store i32 %ix, ptr %dst, align 4
  %nextLo = select i1 %small, i64 %incLo, i64 %lo
  %nextHi = select i1 %small, i64 %hi, i64 %decHi
  %inc = add nuw i64 %i, 1
  %more = icmp ult i64 %inc, %count
  br i1 %more, label %normalize, label %balance

balance:
  %under = phi i64 [ %nextLo, %scale ], [ %lower, %pair ]
  %over = phi i64 [ %nextHi, %scale ], [ %upper, %pair ]
  %nonemptyU = icmp ne i64 %under, 0
  %nonemptyO = icmp ne i64 %over, %count
  %both = and i1 %nonemptyU, %nonemptyO
  br i1 %both, label %pair, label %finish
pair:
  %un = sub nuw i64 %under, 1
  %ov = add nuw i64 %over, 1
  %pu = getelementptr i32, ptr %stack, i64 %un
  %po = getelementptr i32, ptr %stack, i64 %over
  %u = load i32, ptr %pu, align 4
  %o = load i32, ptr %po, align 4
  %a = getelementptr i32, ptr %aliases, i32 %u
  store i32 %o, ptr %a, align 4
  %up = getelementptr float, ptr %weights, i32 %u
  %op = getelementptr float, ptr %weights, i32 %o
  %uq = load float, ptr %up, align 4
  %oq = load float, ptr %op, align 4
  %total = fadd float %uq, %oq
  %excess = fsub float %total, 1.0
  store float %excess, ptr %op, align 4
  %below = fcmp olt float %excess, 1.0
  %dest = select i1 %below, ptr %pu, ptr %po
  store i32 %o, ptr %dest, align 4
  %lower = select i1 %below, i64 %under, i64 %un
  %upper = select i1 %below, i64 %ov, i64 %over
  br label %balance

finish:
  ; Whichever stack is still nonempty is contiguous. Leftovers choose self.
  %first = select i1 %nonemptyU, i64 0, i64 %over
  %last = select i1 %nonemptyU, i64 %under, i64 %count
  br label %rest
rest:
  %k = phi i64 [ %first, %finish ], [ %k1, %self ]
  %done = icmp eq i64 %k, %last
  br i1 %done, label %free, label %self
self:
  %kp = getelementptr i32, ptr %stack, i64 %k
  %index = load i32, ptr %kp, align 4
  %lastQ = getelementptr float, ptr %weights, i32 %index
  %lastA = getelementptr i32, ptr %aliases, i32 %index
  store float 1.0, ptr %lastQ, align 4
  store i32 %index, ptr %lastA, align 4
  %k1 = add nuw i64 %k, 1
  br label %rest
free:
  call void @lml_free(ptr %stack)
  ret i1 true
}

; As in AliasTable::Sample, clamp the rounded offset and the residual.
define dso_local i32 @pbrt_alias_sample(ptr captures(none) %q, ptr captures(none) %aliases, i32 %n, float %u, ptr noalias captures(address_is_null) %rem) nounwind memory(argmem: readwrite) {
entry:
  %nf = uitofp i32 %n to float
  %scaled = fmul float %u, %nf
  %trunc = fptoui float %scaled to i32
  %inside = icmp ult i32 %trunc, %n
  %last = sub nuw i32 %n, 1
  %i = select i1 %inside, i32 %trunc, i32 %last
  %fi = uitofp i32 %i to float
  %raw = fsub float %scaled, %fi
  %up = call float @llvm.minnum.f32(float %raw, float f0x3F7FFFFF)
  %qp = getelementptr float, ptr %q, i32 %i
  %ap = getelementptr i32, ptr %aliases, i32 %i
  %threshold = load float, ptr %qp, align 4
  %other = load i32, ptr %ap, align 4
  %own = fcmp olt float %up, %threshold
  %out = select i1 %own, i32 %i, i32 %other
  %need = icmp ne ptr %rem, null
  br i1 %need, label %fraction, label %done
fraction:
  ; Conditional on either subinterval, rescaling its local coordinate
  ; gives a uniform draw. No division by zero at q=0 or q=1.
  %tail = fsub float 1.0, %threshold
  %width = select i1 %own, float %threshold, float %tail
  %delta = fsub float %up, %threshold
  %offset = select i1 %own, float %up, float %delta
  %t = fdiv float %offset, %width
  %v = call float @llvm.minnum.f32(float %t, float f0x3F7FFFFF)
  store float %v, ptr %rem, align 4
  br label %done
done:
  ret i32 %out
}
