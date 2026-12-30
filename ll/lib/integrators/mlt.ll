; lib/integrators/mlt.ll -- Kelemen Primary Sample Space Metropolis Light Transport (MLT)
; Exact port of pbrt-v4 MLTIntegrator & MLTSampler:
;   - Lazy-evaluated Primary Sample Space with 3 independent streams (camera, light, connection)
;   - Normal-distributed small-step mutations (via erfinv) + uniform large-step mutations
;   - Parallel bootstrap sampling + luminance normalization b + alias-table seeding
;   - Parallel Markov chains splatting weighted proposed & current samples onto Film

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.MLTBootstrap = type { ptr, ptr, i32 } ; q, alias, bin count
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtScene = type {
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, float,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, float,
  i32, i32, i32, i32, i32, i32
}
%struct.VertexDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.BDPTVertex = type {
  i32, i32, float, float, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f,
  i32, i32, i32, i32, i32, i32, %struct.VertexDiffs,
  i32, i32, float
}

; MLT Primary Sample (32 bytes): 0:value, 1:last_mod, 2:value_backup, 3:mod_backup
%struct.MLTPrimarySample = type { float, i64, float, i64 }

; MLTSampler:
; 0:rng, 1:sigma, 2:large_step_prob, 3:stream_count,
; 4:X_ptr, 5:X_len, 6:X_cap,
; 7:current_iter, 8:large_step, 9:last_large_step_iter,
; 10:stream_idx, 11:sample_idx
%struct.MLTSampler = type {
  %struct.PbrtRNG, float, float, i32,
  ptr, i32, i32,
  i64, i32, i64,
  i32, i32
}

; Bootstrap context: 0:sc, 1:power_ls, 2:weights_ptr, 3:max_depth, 4:sigma, 5:large_prob, 6:seed, 7:has_iface
%struct.MLTBootCtx = type { ptr, ptr, ptr, i32, float, float, i32, i32, ptr, float, float }

; Chain context: 0:sc, 1:power_ls, 2:boot_dist, 3:max_depth, 4:n_chains, 5:n_total_mut, 6:sigma, 7:large_prob, 8:seed, 9:has_iface
%struct.MLTChainCtx = type { ptr, ptr, ptr, i32, i64, i64, float, float, i32, i32, ptr, float, float }

declare { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr, i32)
@mlt_no_paths = private unnamed_addr constant [97 x i8] c"No light carrying paths found during bootstrap sampling! Are you trying to render a black image?\00"
@mlt_size_error = private unnamed_addr constant [53 x i8] c"MLT table or sample index exceeds the available size\00"
declare void @pbrt_error_exit(ptr) noreturn
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare float @llvm.sqrt.f32(float)
declare float @llvm.floor.f32(float)
declare i1 @llvm.expect.i1(i1, i1)

declare i64 @lml_time_monotonic_ns()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @pbrt_exr_set_default_render_time_sec(float)
declare float @pbrt_cpu_logf(float) memory(none)
declare float @llvm.fma.f32(float, float, float)
declare float @llvm.maxnum.f32(float, float)
declare float @pbrt_clampf(float, float, float) memory(none)
declare i64 @lml_mix_bits(i64) memory(none)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @pbrt_rng_uniform_f32(ptr)

declare float @llvm.minnum.f32(float, float)

declare i1 @pbrt_scene_jitter_disabled(ptr captures(none), i32) memory(argmem: read)
declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
@g_spec_CIE_Y = external constant [471 x float]
declare <4 x float> @pbrt_densely_sampled_eval4(ptr, <4 x float>) memory(read)
declare <4 x float> @pbrt_spec_safe_div(<4 x float>, <4 x float>) memory(none)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare %struct.Ray @pbrt_camera_generate_ray_pdf(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr, ptr)
declare float @pbrt_camera_sample_time(ptr, float)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare <4 x float> @pbrt_film_sample_bounds(ptr captures(none)) nounwind memory(argmem: read)
declare double @llvm.ceil.f64(double) nounwind memory(none)
declare void @pbrt_film_alloc_splats(ptr)
declare void @pbrt_film_add_splat_f(ptr, %struct.Vec2f, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)

; BDPT subpath & connection engine from lib/integrators/bdpt.ll
declare i32 @pbrt_scene_has_interface(ptr)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare ptr @pbrt_bdpt_camera_diffs(ptr, %struct.Ray, %struct.Vec2f, %struct.Vec2f, float, float, ptr)
declare i32 @pbrt_bdpt_gen_camera_subpath(ptr, %struct.Ray, <4 x float>, ptr, ptr, ptr, i32, ptr, ptr, float, ptr, float)
declare i32 @pbrt_bdpt_gen_light_subpath(ptr, ptr, <4 x float>, ptr, ptr, ptr, i32, ptr, ptr, float, float)
declare <4 x float> @pbrt_bdpt_connect_ex(ptr, ptr, <4 x float>, ptr, ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, i32)
declare void @pbrt_film_scale_splats(ptr, float)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

; ============================================================================
; 1. MLTSampler (Primary Sample Space with Lazy Mutations & Backup/Restore)
; ============================================================================

define dso_local void @pbrt_mlt_sampler_init(ptr %ms, i64 %seq_idx, i32 %seed, float %sigma, float %large_prob, i32 %stream_count) nounwind {
entry:
  %szp = getelementptr %struct.MLTSampler, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  call void @llvm.memset.p0.i64(ptr %ms, i8 0, i64 %sz, i1 false)

  %h0 = call i64 @lml_mix_bits(i64 %seq_idx)
  %s64 = sext i32 %seed to i64
  %h1 = call i64 @lml_mix_bits(i64 %s64)
  %hx = xor i64 %h0, %h1
  %rng_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 0
  %offset = call i64 @lml_mix_bits(i64 %hx)
  call void @lml_rng_set_sequence(ptr %rng_p, i64 %hx, i64 %offset)

  %f1 = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 1
  %f2 = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 2
  %f3 = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 3
  %f8 = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 8
  store float %sigma, ptr %f1, align 4
  store float %large_prob, ptr %f2, align 4
  store i32 %stream_count, ptr %f3, align 4
  store i32 1, ptr %f8, align 4 ; large_step = true initially (for bootstrap)
  ret void
}

define dso_local void @pbrt_mlt_sampler_free(ptr %ms) nounwind {
entry:
  %xp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 4
  %x = load ptr, ptr %xp, align 8
  call void @lml_free(ptr %x)
  store ptr null, ptr %xp, align 8
  ret void
}

define dso_local void @pbrt_mlt_sampler_start_iteration(ptr %ms) nounwind {
entry:
  %rng_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 0
  %lp_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 2
  %ci_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 7
  %ls_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 8
  %ci = load i64, ptr %ci_p, align 8
  %ci1 = add i64 %ci, 1
  store i64 %ci1, ptr %ci_p, align 8
  %lp = load float, ptr %lp_p, align 4
  %u = call float @pbrt_rng_uniform_f32(ptr %rng_p)
  %is_l = fcmp olt float %u, %lp
  %ls = zext i1 %is_l to i32
  store i32 %ls, ptr %ls_p, align 4
  ret void
}

define dso_local void @pbrt_mlt_sampler_accept(ptr %ms) nounwind {
entry:
  %ci_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 7
  %ls_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 8
  %ll_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 9
  %ls = load i32, ptr %ls_p, align 4
  %is_l = icmp ne i32 %ls, 0
  br i1 %is_l, label %upd, label %done
upd:
  %ci = load i64, ptr %ci_p, align 8
  store i64 %ci, ptr %ll_p, align 8
  br label %done
done:
  ret void
}

define dso_local void @pbrt_mlt_sampler_reject(ptr %ms) nounwind {
entry:
  %xp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 4
  %lp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 5
  %ci_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 7
  %x = load ptr, ptr %xp, align 8
  %len = load i32, ptr %lp, align 4
  %ci = load i64, ptr %ci_p, align 8
  %x_null = icmp eq ptr %x, null
  br i1 %x_null, label %dec_iter, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i32 %i, %len
  br i1 %done, label %dec_iter, label %step
step:
  %i64 = sext i32 %i to i64
  %ps = getelementptr %struct.MLTPrimarySample, ptr %x, i64 %i64
  %lm_p = getelementptr %struct.MLTPrimarySample, ptr %ps, i64 0, i32 1
  %lm = load i64, ptr %lm_p, align 8
  %mod = icmp eq i64 %lm, %ci
  br i1 %mod, label %restore, label %next
restore:
  %v_p = getelementptr %struct.MLTPrimarySample, ptr %ps, i64 0, i32 0
  %vb_p = getelementptr %struct.MLTPrimarySample, ptr %ps, i64 0, i32 2
  %mb_p = getelementptr %struct.MLTPrimarySample, ptr %ps, i64 0, i32 3
  %vb = load float, ptr %vb_p, align 4
  %mb = load i64, ptr %mb_p, align 8
  store float %vb, ptr %v_p, align 4
  store i64 %mb, ptr %lm_p, align 8
  br label %next
next:
  %i1 = add i32 %i, 1
  br label %loop
dec_iter:
  %cim1 = sub i64 %ci, 1
  store i64 %cim1, ptr %ci_p, align 8
  ret void
}

define dso_local void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 %stream_idx) nounwind {
entry:
  %st_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 10
  %sa_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 11
  store i32 %stream_idx, ptr %st_p, align 4
  store i32 0, ptr %sa_p, align 4
  ret void
}

; v4 util/math.h ErfInv (https://stackoverflow.com/a/49743348). The standard
; library variant clamps the tails, which changes small steps near u = 0 or 1.
define dso_local float @pbrt_mlt_erf_inv(float %a) nounwind memory(none) {
entry:
  %neg = fneg float %a
  %r = call float @llvm.fma.f32(float %a, float %neg, float 1.0)
  %arg = call float @llvm.maxnum.f32(float %r, float f0x00800000)
  %t = call float @pbrt_cpu_logf(float %arg)
  %outer = fcmp olt float %t, -6.125
  br i1 %outer, label %tail, label %middle

tail:
  %tail0 = call float @llvm.fma.f32(float f0x2FA6F5A2, float %t, float f0x32FBE4D7)
  %tail1 = call float @llvm.fma.f32(float %tail0, float %t, float f0x35A3F289)
  %tail2 = call float @llvm.fma.f32(float %tail1, float %t, float f0x37EE53EF)
  %tail3 = call float @llvm.fma.f32(float %tail2, float %t, float f0x39CE55C9)
  %tail4 = call float @llvm.fma.f32(float %tail3, float %t, float f0x3B46606F)
  %tail5 = call float @llvm.fma.f32(float %tail4, float %t, float f0x3B9E5490)
  %tail6 = call float @llvm.fma.f32(float %tail5, float %t, float f0xBE877FB3)
  %tail7 = call float @llvm.fma.f32(float %tail6, float %t, float f0x3F570B52)
  %tail_result = fmul float %a, %tail7
  ret float %tail_result

middle:
  %middle0 = call float @llvm.fma.f32(float f0x31BAE000, float %t, float f0x3419DA2C)
  %middle1 = call float @llvm.fma.f32(float %middle0, float %t, float f0x35A4C94E)
  %middle2 = call float @llvm.fma.f32(float %middle1, float %t, float f0x33F295DD)
  %middle3 = call float @llvm.fma.f32(float %middle2, float %t, float f0xB86B8609)
  %middle4 = call float @llvm.fma.f32(float %middle3, float %t, float f0xB91ADF4D)
  %middle5 = call float @llvm.fma.f32(float %middle4, float %t, float f0x3B17B201)
  %middle6 = call float @llvm.fma.f32(float %middle5, float %t, float f0x3C3D0F26)
  %middle7 = call float @llvm.fma.f32(float %middle6, float %t, float f0xBE6D9577)
  %middle8 = call float @llvm.fma.f32(float %middle7, float %t, float f0x3F62DFC4)
  %middle_result = fmul float %a, %middle8
  ret float %middle_result
}

define internal float @mlt_small_step(ptr captures(none) %rng_p, float %v_in, float %eff_sig) nounwind alwaysinline {
entry:
  %us = call float @pbrt_rng_uniform_f32(ptr %rng_p)
  %e0.mul = fmul float 2.0, %us
  %e0 = fadd float -1.0, %e0.mul
  %ei = call float @pbrt_mlt_erf_inv(float %e0)
  %d0 = fmul float f0x3FB504F3, %eff_sig ; sqrt(2) * eff_sig
  %delta = fmul float %d0, %ei
  %v1 = fadd float %v_in, %delta
  %fl1 = call float @llvm.floor.f32(float %v1)
  %v2 = fsub float %v1, %fl1
  %sv = fsub float %v2, %v2
  %fin = fcmp oeq float %sv, 0.0
  %v_safe = select i1 %fin, float %v2, float %v_in
  %v3 = call float @pbrt_clampf(float %v_safe, float 0.0, float f0x3F7FFFFF)
  ret float %v3
}

define internal void @mlt_ensure_ready(ptr captures(none) %ms, i32 %index) nounwind {
entry:
  ; The caller checked index+1 in wide arithmetic.
  %rng_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 0
  %sig_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 1
  %xp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 4
  %len_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 5
  %cap_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 6
  %ci_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 7
  %ls_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 8
  %ll_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 9

  %cap = load i32, ptr %cap_p, align 4
  %need_grow = icmp sge i32 %index, %cap
  br i1 %need_grow, label %grow, label %chk_len

grow:
  %cap64 = zext i32 %cap to i64
  %index64 = zext i32 %index to i64
  %dbl = shl nuw i64 %cap64, 1
  %min_c = add nuw i64 %index64, 64
  %gt = icmp ugt i64 %dbl, %min_c
  %grow_to = select i1 %gt, i64 %dbl, i64 %min_c
  %large = icmp ugt i64 %grow_to, 2147483647
  %ncap64 = select i1 %large, i64 2147483647, i64 %grow_to
  %ncap = trunc i64 %ncap64 to i32
  %szp = getelementptr %struct.MLTPrimarySample, ptr null, i64 1
  %esz = ptrtoint ptr %szp to i64
  %nbytes = mul i64 %ncap64, %esz
  %nx = call ptr @lml_alloc_zero(i64 %nbytes)
  %nx_null = icmp eq ptr %nx, null
  br i1 %nx_null, label %size_error, label %grow_ok
size_error:
  call void @pbrt_error_exit(ptr @mlt_size_error)
  unreachable
grow_ok:
  %ox = load ptr, ptr %xp, align 8
  %olen = load i32, ptr %len_p, align 4
  %has_old = icmp ne ptr %ox, null
  %has_len = icmp sgt i32 %olen, 0
  %do_cp = and i1 %has_old, %has_len
  ; PrimarySample starts at iteration 0. A -1 sentinel would trigger a
  ; spurious stale-sample refresh on every first bootstrap dimension.
  br i1 %do_cp, label %cp_old, label %st_nx
cp_old:
  %ol64 = sext i32 %olen to i64
  %obytes = mul i64 %ol64, %esz
  call void @llvm.memcpy.p0.p0.i64(ptr %nx, ptr %ox, i64 %obytes, i1 false)
  br label %st_nx
st_nx:
  call void @lml_free(ptr %ox)
  store ptr %nx, ptr %xp, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %chk_len

chk_len:
  %x = load ptr, ptr %xp, align 8
  %x_null = icmp eq ptr %x, null
  br i1 %x_null, label %size_error, label %do_ready

do_ready:
  %len = load i32, ptr %len_p, align 4
  %upd_len = icmp sge i32 %index, %len
  %nlen = add i32 %index, 1
  %fl = select i1 %upd_len, i32 %nlen, i32 %len
  store i32 %fl, ptr %len_p, align 4

  %idx64 = sext i32 %index to i64
  %xi = getelementptr %struct.MLTPrimarySample, ptr %x, i64 %idx64
  %v_p = getelementptr %struct.MLTPrimarySample, ptr %xi, i64 0, i32 0
  %lm_p = getelementptr %struct.MLTPrimarySample, ptr %xi, i64 0, i32 1
  %vb_p = getelementptr %struct.MLTPrimarySample, ptr %xi, i64 0, i32 2
  %mb_p = getelementptr %struct.MLTPrimarySample, ptr %xi, i64 0, i32 3

  %lm0 = load i64, ptr %lm_p, align 8
  %ll = load i64, ptr %ll_p, align 8
  %stale = icmp slt i64 %lm0, %ll
  br i1 %stale, label %reset_xi, label %after_reset

reset_xi:
  %ur = call float @pbrt_rng_uniform_f32(ptr %rng_p)
  store float %ur, ptr %v_p, align 4
  store i64 %ll, ptr %lm_p, align 8
  br label %after_reset

after_reset:
  %ci = load i64, ptr %ci_p, align 8
  %ls = load i32, ptr %ls_p, align 4
  ; Back up before the *entire* proposal, including any skipped iterations.
  %v = load float, ptr %v_p, align 4
  %lm = load i64, ptr %lm_p, align 8
  store float %v, ptr %vb_p, align 4
  store i64 %lm, ptr %mb_p, align 8
  %is_l = icmp ne i32 %ls, 0
  br i1 %is_l, label %mut_large, label %mut_small

mut_large:
  %ul = call float @pbrt_rng_uniform_f32(ptr %rng_p)
  br label %save

mut_small:
  %sigma = load float, ptr %sig_p, align 4
  %ns = sub i64 %ci, %lm
  %nsf = sitofp i64 %ns to float
  %sq_ns = call float @llvm.sqrt.f32(float %nsf)
  %eff_sig = fmul float %sigma, %sq_ns
  %us = call float @mlt_small_step(ptr %rng_p, float %v, float %eff_sig)
  br label %save

save:
  %v_fin = phi float [ %ul, %mut_large ], [ %us, %mut_small ]
  store float %v_fin, ptr %v_p, align 4
  store i64 %ci, ptr %lm_p, align 8
  ret void
}

define dso_local float @pbrt_mlt_sampler_get_1d(ptr %ms) nounwind {
entry:
  %sc_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 3
  %st_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 10
  %sa_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 11
  %sc = load i32, ptr %sc_p, align 4
  %st = load i32, ptr %st_p, align 4
  %sa = load i32, ptr %sa_p, align 4
  %streams = sext i32 %sc to i64
  %sample = sext i32 %sa to i64
  %stream = sext i32 %st to i64
  %offset = mul nsw i64 %streams, %sample
  %idx64 = add nsw i64 %stream, %offset
  %fits = icmp ult i64 %idx64, 2147483647
  br i1 %fits, label %read, label %size_error
size_error:
  call void @pbrt_error_exit(ptr @mlt_size_error)
  unreachable
read:
  %sa1 = add i32 %sa, 1
  store i32 %sa1, ptr %sa_p, align 4
  %idx = trunc i64 %idx64 to i32
  call void @mlt_ensure_ready(ptr %ms, i32 %idx)
  %xp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 4
  %x = load ptr, ptr %xp, align 8
  %vp = getelementptr %struct.MLTPrimarySample, ptr %x, i64 %idx64, i32 0
  %val = load float, ptr %vp, align 4
  ret float %val
}

define dso_local %struct.Vec2f @pbrt_mlt_sampler_get_2d(ptr %ms) nounwind {
entry:
  %u0 = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %u1 = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %r0 = insertvalue %struct.Vec2f poison, float %u0, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %u1, 1
  ret %struct.Vec2f %r1
}

; ============================================================================
; 2. MLT Path Evaluation L(depth) & Scalar Contribution c(L)
; ============================================================================

define internal float @mlt_scalar_c(<4 x float> %L, %struct.SampledWavelengths %swl) nounwind memory(read) alwaysinline {
entry:
  ; SampledSpectrum::y multiplies by the CIE response before SafeDiv.
  %lambda = extractvalue %struct.SampledWavelengths %swl, 0
  %pdf = extractvalue %struct.SampledWavelengths %swl, 1
  %Y = call <4 x float> @pbrt_densely_sampled_eval4(ptr @g_spec_CIE_Y, <4 x float> %lambda)
  %weighted = fmul <4 x float> %Y, %L
  %terms = call <4 x float> @pbrt_spec_safe_div(<4 x float> %weighted, <4 x float> %pdf)
  %a = extractelement <4 x float> %terms, i32 0
  %b = extractelement <4 x float> %terms, i32 1
  %c = extractelement <4 x float> %terms, i32 2
  %d = extractelement <4 x float> %terms, i32 3
  %ab = fadd float %a, %b
  %abc = fadd float %ab, %c
  %sum = fadd float %abc, %d
  %avg = fmul float %sum, 0.25
  %y = fdiv float %avg, f0x42D5B6BB
  %sy = fsub float %y, %y
  %fin = fcmp oeq float %sy, 0.0
  %pos = fcmp ogt float %y, 0.0
  %ok = and i1 %fin, %pos
  %r = select i1 %ok, float %y, float 0.0
  ret float %r
}

define internal void @mlt_splat_state(ptr captures(none) %film, <4 x float> %L, float %w, float %c, %struct.Vec2f %p, %struct.SampledWavelengths %swl) nounwind alwaysinline {
entry:
  %w_pos = fcmp ogt float %w, 0.0
  %c_pos = fcmp ogt float %c, 0.0
  %do_sp = and i1 %w_pos, %c_pos
  br i1 %do_sp, label %splat, label %done
splat:
  %vw = call <4 x float> @splat4(float %w)
  %vc = call <4 x float> @splat4(float %c)
  %weighted = fmul <4 x float> %L, %vw
  %Lw = fdiv <4 x float> %weighted, %vc
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %p, <4 x float> %Lw, %struct.SampledWavelengths %swl)
  br label %done
done:
  ret void
}

define internal <4 x float> @mlt_eval_L(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, ptr noalias captures(none) %ms, i32 %depth, i32 %has_iface, ptr noalias writeonly captures(none) %out_praster, ptr noalias writeonly captures(none) %out_swl, ptr noalias captures(none) %cam_verts, ptr noalias captures(none) %light_verts, ptr %cam_md, float %scale, float %fallback) nounwind {
entry:
  %rd_storage = alloca %struct.PbrtRayDiff, align 4
  %pr_new = alloca %struct.Vec2f, align 4
  %has_new = alloca i32, align 4
  %cached = alloca float, align 4
  %w_cam_a = alloca float, align 4

  %nlights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n_lights = load i32, ptr %nlights_p, align 4
  %nol = icmp sle i32 %n_lights, 0
  br i1 %nol, label %ret_zero, label %start_cam

start_cam:
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 0)
  %d0 = icmp eq i32 %depth, 0
  br i1 %d0, label %strat_d0, label %strat_dn

strat_d0:
  br label %have_st

strat_dn:
  %ns_n = add i32 %depth, 2
  %u_s = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %nsf = sitofp i32 %ns_n to float
  %sf0 = fmul float %u_s, %nsf
  %sf_ok0 = fcmp oge float %sf0, 0.0
  %sf_ok1 = fcmp ole float %sf0, %nsf
  %sf_ok = and i1 %sf_ok0, %sf_ok1
  %sf = select i1 %sf_ok, float %sf0, float 0.0
  %s0 = fptosi float %sf to i32
  %nsm1 = sub i32 %ns_n, 1
  %s_lt = icmp slt i32 %s0, 0
  %s_gt = icmp sgt i32 %s0, %nsm1
  %s1 = select i1 %s_lt, i32 0, i32 %s0
  %s_n = select i1 %s_gt, i32 %nsm1, i32 %s1
  %t_n = sub i32 %ns_n, %s_n
  br label %have_st

have_st:
  %n_strat = phi i32 [ 1, %strat_d0 ], [ %ns_n, %strat_dn ]
  %s = phi i32 [ 0, %strat_d0 ], [ %s_n, %strat_dn ]
  %t = phi i32 [ 2, %strat_d0 ], [ %t_n, %strat_dn ]

  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  ; MLT does not allocate a primary sample for a fixed wavelength.
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  br i1 %fixed_wave, label %have_lambda, label %sample_lambda
sample_lambda:
  %sampled_lam = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  br label %have_lambda
have_lambda:
  %u_lam = phi float [ 0.5, %have_st ], [ %sampled_lam, %sample_lambda ]
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  store %struct.SampledWavelengths %swl, ptr %out_swl, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %bounds = call <4 x float> @pbrt_film_sample_bounds(ptr %film)
  %x0f = extractelement <4 x float> %bounds, i32 0
  %y0f = extractelement <4 x float> %bounds, i32 1
  %x1f = extractelement <4 x float> %bounds, i32 2
  %y1f = extractelement <4 x float> %bounds, i32 3
  %u_pix = call %struct.Vec2f @pbrt_mlt_sampler_get_2d(ptr %ms)
  %upx = extractvalue %struct.Vec2f %u_pix, 0
  %upy = extractvalue %struct.Vec2f %u_pix, 1
  %uxc = fsub float 1.0, %upx
  %uyc = fsub float 1.0, %upy
  ; Bounds2::Lerp delegates to (1 - t) * a + t * b; round both terms.
  %px1 = fmul float %uxc, %x0f
  %py1 = fmul float %uyc, %y0f
  %px2 = fmul float %upx, %x1f
  %px = fadd float %px1, %px2
  %py2 = fmul float %upy, %y1f
  %py = fadd float %py1, %py2
  %pr0 = insertvalue %struct.Vec2f poison, float %px, 0
  %pr = insertvalue %struct.Vec2f %pr0, float %py, 1
  store %struct.Vec2f %pr, ptr %out_praster, align 4

  %u_time = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %u_lens = call %struct.Vec2f @pbrt_mlt_sampler_get_2d(ptr %ms)
  ; t == 1 samples the camera from the light subpath, independently
  ; of whether the primary lens sample would have passed the stop.
  %independent_camera = icmp eq i32 %t, 1
  br i1 %independent_camera, label %gen_light, label %gen_camera

gen_camera:
  %ray = call %struct.Ray @pbrt_camera_generate_ray_pdf(ptr %cam, %struct.Vec2f %pr, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a, ptr %cached)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  br i1 %w_cam_ok, label %cam_w_ok, label %ret_zero

cam_w_ok:
  ; MLT always scales primary rays by mutations per pixel. Only the
  ; fallback approximation checks the disabled pixel jitter flag.
  %ray_diff = call ptr @pbrt_bdpt_camera_diffs(ptr %sc, %struct.Ray %ray, %struct.Vec2f %pr, %struct.Vec2f %u_lens, float %u_time, float %scale, ptr %rd_storage)
  %cached_pdf = load float, ptr %cached, align 4
  %n_cam = call i32 @pbrt_bdpt_gen_camera_subpath(ptr %sc, %struct.Ray %ray, <4 x float> %lams, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, ptr @pbrt_mlt_sampler_get_2d, i32 %t, ptr %cam_verts, ptr %cam_md, float %fallback, ptr %ray_diff, float %cached_pdf)
  %cam_ok = icmp eq i32 %n_cam, %t
  br i1 %cam_ok, label %gen_light, label %ret_zero

gen_light:
  %camera_weight = phi float [ 1.0, %have_lambda ], [ %w_cam, %cam_w_ok ]
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 1)
  %path_time = call float @pbrt_camera_sample_time(ptr %cam, float %u_time)
  %n_light = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, ptr @pbrt_mlt_sampler_get_2d, i32 %s, ptr %light_verts, ptr %cam_md, float %fallback, float %path_time)
  ; s == 1 obtains its own sample from the camera subpath.
  %independent_light = icmp eq i32 %s, 1
  %complete_light = icmp eq i32 %n_light, %s
  %light_ok = or i1 %independent_light, %complete_light
  br i1 %light_ok, label %do_connect, label %ret_zero

do_connect:
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 2)
  %L0 = call <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, ptr @pbrt_mlt_sampler_get_2d, ptr %pr_new, ptr %has_new, i32 %has_iface)
  %hn = load i32, ptr %has_new, align 4
  %got_new = icmp ne i32 %hn, 0
  br i1 %got_new, label %ov_pr, label %scale_l
ov_pr:
  %prn = load %struct.Vec2f, ptr %pr_new, align 4
  ; Camera importance already checks SampleBounds, not just the pixel crop.
  store %struct.Vec2f %prn, ptr %out_praster, align 4
  br label %scale_l
scale_l:
  %nstrat_f = sitofp i32 %n_strat to float
  %vns = call <4 x float> @splat4(float %nstrat_f)
  %L_s = fmul <4 x float> %L0, %vns
  %vw_cam = call <4 x float> @splat4(float %camera_weight)
  %L_out = fmul <4 x float> %L_s, %vw_cam
  ret <4 x float> %L_out

ret_zero:
  ret <4 x float> zeroinitializer
}

; ============================================================================
; 3. Parallel Bootstrap & Markov Chain Workers
; ============================================================================

; MLT only needs an index: omit the optional PMF and conditional draw.
declare i1 @pbrt_alias_build(ptr, ptr, i32, double, ptr)
declare i32 @pbrt_alias_sample(ptr, ptr, i32, float, ptr)

define internal void @mlt_boot_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %local_paths = alloca [128 x %struct.BDPTVertex], align 16
  %ms = alloca %struct.MLTSampler, align 8
  %pr = alloca %struct.Vec2f, align 4
  %swl = alloca %struct.SampledWavelengths, align 16

  %sc_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 0
  %pls_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 1
  %w_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 2
  %md_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 3
  %sig_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 4
  %lp_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 5
  %sd_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 6
  %md_ptr = getelementptr %struct.MLTBootCtx, ptr %vctx, i64 0, i32 8
  %scale_ptr = getelementptr %struct.MLTBootCtx, ptr %vctx, i64 0, i32 9
  %fallback_ptr = getelementptr %struct.MLTBootCtx, ptr %vctx, i64 0, i32 10
  %cam_md = load ptr, ptr %md_ptr, align 8
  %scale = load float, ptr %scale_ptr, align 4
  %fallback = load float, ptr %fallback_ptr, align 4
  %hi_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 7

  %sc = load ptr, ptr %sc_p, align 8
  %pls = load ptr, ptr %pls_p, align 8
  %weights = load ptr, ptr %w_p, align 8
  %max_depth = load i32, ptr %md_p, align 4
  %sigma = load float, ptr %sig_p, align 4
  %large_prob = load float, ptr %lp_p, align 4
  %seed = load i32, ptr %sd_p, align 4
  %has_iface = load i32, ptr %hi_p, align 4
  %paths = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local_paths, i32 %max_depth)
  %cam_verts = extractvalue { ptr, ptr, ptr } %paths, 0
  %light_verts = extractvalue { ptr, ptr, ptr } %paths, 1
  %heap = extractvalue { ptr, ptr, ptr } %paths, 2
  %nd = add nuw nsw i32 %max_depth, 1
  %nd64 = sext i32 %nd to i64
  br label %i_loop

i_loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %i_next ]
  %idone = icmp sge i64 %i, %end
  br i1 %idone, label %done, label %d_loop

d_loop:
  %d = phi i32 [ 0, %i_loop ], [ %d1, %d_step ]
  %ddone = icmp sgt i32 %d, %max_depth
  br i1 %ddone, label %i_next, label %d_step

d_step:
  %d64 = sext i32 %d to i64
  %base = mul nsw i64 %i, %nd64
  %ridx = add nsw i64 %base, %d64
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 %ridx, i32 %seed, float %sigma, float %large_prob, i32 3)
  %L = call <4 x float> @mlt_eval_L(ptr %sc, ptr %pls, ptr %ms, i32 %d, i32 %has_iface, ptr %pr, ptr %swl, ptr %cam_verts, ptr %light_verts, ptr %cam_md, float %scale, float %fallback)
  %swlv = load %struct.SampledWavelengths, ptr %swl, align 16
  %cv = call float @mlt_scalar_c(<4 x float> %L, %struct.SampledWavelengths %swlv)
  %wp = getelementptr inbounds float, ptr %weights, i64 %ridx
  store float %cv, ptr %wp, align 4
  call void @pbrt_mlt_sampler_free(ptr %ms)
  %d1 = add nuw nsw i32 %d, 1
  br label %d_loop

i_next:
  %i1 = add nuw nsw i64 %i, 1
  br label %i_loop

done:
  call void @lml_free(ptr %heap)
  ret void
}

define dso_local i64 @pbrt_mlt_chain_mutations(i64 %n_tot_mut, i64 %n_chains, i64 %ci) nounwind memory(none) alwaysinline {
entry:
  ; The remainder and the chain index are both smaller than 2^31.
  %base = udiv i64 %n_tot_mut, %n_chains
  %rem = urem i64 %n_tot_mut, %n_chains
  %offset = mul nuw i64 %ci, %rem
  %phase = urem i64 %offset, %n_chains
  %next = add nuw i64 %phase, %rem
  %carry = icmp uge i64 %next, %n_chains
  %extra = zext i1 %carry to i64
  %n_mut = add nuw i64 %base, %extra
  ret i64 %n_mut
}

; Round the continuous sample area only after multiplying by mutations per
; pixel. Return zero for a non-positive, non-finite or unrepresentable budget.
define dso_local i64 @pbrt_mlt_mutation_budget(float %area, i32 %mpp, ptr captures(none) %density) nounwind alwaysinline {
entry:
  %ad = fpext float %area to double
  %md = sitofp i32 %mpp to double
  %product = fmul double %ad, %md
  %budget = call double @llvm.ceil.f64(double %product)
  %positive = fcmp ogt double %budget, 0.0
  %fits = fcmp olt double %budget, 9223372036854775808.0
  %ok = and i1 %positive, %fits
  br i1 %ok, label %valid, label %invalid
valid:
  %total = fptosi double %budget to i64
  %ratio = fdiv double %budget, %ad
  %d = fptrunc double %ratio to float
  store float %d, ptr %density, align 4
  ret i64 %total
invalid:
  ret i64 0
}

define internal void @mlt_chain_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %local_paths = alloca [128 x %struct.BDPTVertex], align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %ms = alloca %struct.MLTSampler, align 8
  %p_cur_a = alloca %struct.Vec2f, align 4
  %swl_cur_a = alloca %struct.SampledWavelengths, align 16
  %p_prop_a = alloca %struct.Vec2f, align 4
  %swl_prop_a = alloca %struct.SampledWavelengths, align 16

  %sc_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 0
  %pls_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 1
  %bd_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 2
  %md_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 3
  %nc_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 4
  %ntm_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 5
  %sig_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 6
  %lp_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 7
  %sd_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 8
  %md_ptr = getelementptr %struct.MLTChainCtx, ptr %vctx, i64 0, i32 10
  %scale_ptr = getelementptr %struct.MLTChainCtx, ptr %vctx, i64 0, i32 11
  %fallback_ptr = getelementptr %struct.MLTChainCtx, ptr %vctx, i64 0, i32 12
  %cam_md = load ptr, ptr %md_ptr, align 8
  %scale = load float, ptr %scale_ptr, align 4
  %fallback = load float, ptr %fallback_ptr, align 4
  %hi_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 9

  %sc = load ptr, ptr %sc_p, align 8
  %pls = load ptr, ptr %pls_p, align 8
  %bdist = load ptr, ptr %bd_p, align 8
  %btable = load %struct.MLTBootstrap, ptr %bdist, align 8
  %thresholds = extractvalue %struct.MLTBootstrap %btable, 0
  %aliases = extractvalue %struct.MLTBootstrap %btable, 1
  %bins = extractvalue %struct.MLTBootstrap %btable, 2
  %max_depth = load i32, ptr %md_p, align 4
  %n_chains = load i64, ptr %nc_p, align 8
  %n_tot_mut = load i64, ptr %ntm_p, align 8
  %sigma = load float, ptr %sig_p, align 4
  %large_prob = load float, ptr %lp_p, align 4
  %seed = load i32, ptr %sd_p, align 4
  %has_iface = load i32, ptr %hi_p, align 4
  %paths = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local_paths, i32 %max_depth)
  %cam_verts = extractvalue { ptr, ptr, ptr } %paths, 0
  %light_verts = extractvalue { ptr, ptr, ptr } %paths, 1
  %heap = extractvalue { ptr, ptr, ptr } %paths, 2
  %nd = add nuw nsw i32 %max_depth, 1
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  br label %c_loop

c_loop:
  %ci = phi i64 [ %start, %entry ], [ %ci1, %c_next ]
  %cdone = icmp sge i64 %ci, %end
  br i1 %cdone, label %done, label %c_init

c_init:
  ; floor((i+1)*N/K) - floor(i*N/K), without overflowing the products.
  %n_mut = call i64 @pbrt_mlt_chain_mutations(i64 %n_tot_mut, i64 %n_chains, i64 %ci)
  %has_m = icmp sgt i64 %n_mut, 0
  br i1 %has_m, label %c_seed, label %c_next

c_seed:
  ; Only the primary sampler depends on the scene seed. Chain selection
  ; and acceptance use RNG(chainIndex) as in MLTIntegrator::Render.
  %rh = call i64 @lml_mix_bits(i64 %ci)
  call void @lml_rng_set_sequence(ptr %rng, i64 %ci, i64 %rh)
  %ub = call float @pbrt_rng_uniform_f32(ptr %rng)
  %bidx = call i32 @pbrt_alias_sample(ptr %thresholds, ptr %aliases, i32 %bins, float %ub, ptr null)
  %depth = srem i32 %bidx, %nd
  %bidx64 = sext i32 %bidx to i64
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 %bidx64, i32 %seed, float %sigma, float %large_prob, i32 3)

  %L_init = call <4 x float> @mlt_eval_L(ptr %sc, ptr %pls, ptr %ms, i32 %depth, i32 %has_iface, ptr %p_cur_a, ptr %swl_cur_a, ptr %cam_verts, ptr %light_verts, ptr %cam_md, float %scale, float %fallback)
  ; Continue the primary sampler at the state reached by the bootstrap path.
  %p_init = load %struct.Vec2f, ptr %p_cur_a, align 4
  %swl_init = load %struct.SampledWavelengths, ptr %swl_cur_a, align 16
  %c_init_v = call float @mlt_scalar_c(<4 x float> %L_init, %struct.SampledWavelengths %swl_init)
  br label %m_loop

m_loop:
  %j = phi i64 [ 0, %c_seed ], [ %j1, %m_next ]
  %L_cur = phi <4 x float> [ %L_init, %c_seed ], [ %L_cur_n, %m_next ]
  %p_cur = phi %struct.Vec2f [ %p_init, %c_seed ], [ %p_cur_n, %m_next ]
  %swl_cur = phi %struct.SampledWavelengths [ %swl_init, %c_seed ], [ %swl_cur_n, %m_next ]
  %c_cur = phi float [ %c_init_v, %c_seed ], [ %c_cur_n, %m_next ]

  %mdone = icmp sge i64 %j, %n_mut
  br i1 %mdone, label %c_finish, label %m_step

m_step:
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  %L_prop = call <4 x float> @mlt_eval_L(ptr %sc, ptr %pls, ptr %ms, i32 %depth, i32 %has_iface, ptr %p_prop_a, ptr %swl_prop_a, ptr %cam_verts, ptr %light_verts, ptr %cam_md, float %scale, float %fallback)
  %p_prop = load %struct.Vec2f, ptr %p_prop_a, align 4
  %swl_prop = load %struct.SampledWavelengths, ptr %swl_prop_a, align 16
  %c_prop = call float @mlt_scalar_c(<4 x float> %L_prop, %struct.SampledWavelengths %swl_prop)

  %cur_pos = fcmp ogt float %c_cur, 0.0
  %prop_pos = fcmp ogt float %c_prop, 0.0
  %rat = fdiv float %c_prop, %c_cur
  %rat_lt1 = fcmp olt float %rat, 1.0
  %acc_norm = select i1 %rat_lt1, float %rat, float 1.0
  %acc_zero_cur = select i1 %prop_pos, float 1.0, float 0.0
  %accept = select i1 %cur_pos, float %acc_norm, float %acc_zero_cur

  %oma = fsub float 1.0, %accept
  ; Splat both states per mutation, with no FP32 aggregation across rejections.
  call void @mlt_splat_state(ptr %film, <4 x float> %L_prop, float %accept, float %c_prop, %struct.Vec2f %p_prop, %struct.SampledWavelengths %swl_prop)
  call void @mlt_splat_state(ptr %film, <4 x float> %L_cur, float %oma, float %c_cur, %struct.Vec2f %p_cur, %struct.SampledWavelengths %swl_cur)

  %u_acc = call float @pbrt_rng_uniform_f32(ptr %rng)
  %do_acc = fcmp olt float %u_acc, %accept
  br i1 %do_acc, label %on_accept, label %on_reject

on_accept:
  call void @pbrt_mlt_sampler_accept(ptr %ms)
  br label %m_next

on_reject:
  call void @pbrt_mlt_sampler_reject(ptr %ms)
  br label %m_next

m_next:
  %L_cur_n = phi <4 x float> [ %L_prop, %on_accept ], [ %L_cur, %on_reject ]
  %p_cur_n = phi %struct.Vec2f [ %p_prop, %on_accept ], [ %p_cur, %on_reject ]
  %swl_cur_n = phi %struct.SampledWavelengths [ %swl_prop, %on_accept ], [ %swl_cur, %on_reject ]
  %c_cur_n = phi float [ %c_prop, %on_accept ], [ %c_cur, %on_reject ]
  %j1 = add nuw nsw i64 %j, 1
  br label %m_loop

c_finish:
  call void @pbrt_mlt_sampler_free(ptr %ms)
  br label %c_next

c_next:
  %ci1 = add nuw nsw i64 %ci, 1
  br label %c_loop

done:
  call void @lml_free(ptr %heap)
  ret void
}

; ============================================================================
; 4. MLTIntegrator Render Entrypoints
; ============================================================================

; Decide whether bootstrap found a path before normalizing and rounding.
define dso_local double @pbrt_mlt_bootstrap_sum(ptr readonly captures(none) %weights, i64 %n_bsamp) nounwind memory(argmem: read) {
entry:
  br label %sum_loop
sum_loop:
  %si = phi i64 [ 0, %entry ], [ %si1, %sum_step ]
  %sum_d = phi double [ 0.0, %entry ], [ %sum_d1, %sum_step ]
  %sdone = icmp sge i64 %si, %n_bsamp
  br i1 %sdone, label %sum_done, label %sum_step
sum_step:
  %wp = getelementptr float, ptr %weights, i64 %si
  %wv = load float, ptr %wp, align 4
  %wd = fpext float %wv to double
  %sum_d1 = fadd double %sum_d, %wd
  %si1 = add i64 %si, 1
  br label %sum_loop

sum_done:
  ret double %sum_d
}

define dso_local float @pbrt_render_mlt_film(ptr %sc) nounwind {
entry:
  %power_ls = alloca %struct.PbrtLightSampler, align 8
  %bdist = alloca %struct.MLTBootstrap, align 8
  %cam_md = alloca %struct.PbrtCamMinDiff, align 4
  %bctx = alloca %struct.MLTBootCtx, align 8
  %density = alloca float, align 4
  %cctx = alloca %struct.MLTChainCtx, align 8

  %t0 = call i64 @lml_time_monotonic_ns()
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_film_alloc_splats(ptr %film)

  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %nol = icmp sle i32 %n_lights, 0
  br i1 %nol, label %no_paths, label %setup

no_paths:
  call void @pbrt_error_exit(ptr @mlt_no_paths)
  unreachable

setup:
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %power_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_light_sampler_init(ptr %power_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)

  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 50
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  %spp_r = load i32, ptr %spp_p, align 4
  %md_r = load i32, ptr %md_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %ei = load i32, ptr %ei_p, align 4
  %ef = load float, ptr %ef_p, align 4

  %spp_ok = icmp sgt i32 %spp_r, 0
  %mut_pp = select i1 %spp_ok, i32 %spp_r, i32 1
  %md_lt = icmp slt i32 %md_r, 0
  %max_depth = select i1 %md_lt, i32 0, i32 %md_r
  %nd = add i32 %max_depth, 1

  ; MLT samples the continuous filter support of the cropped film.
  %bounds = call <4 x float> @pbrt_film_sample_bounds(ptr %film)
  %xmin = extractelement <4 x float> %bounds, i32 0
  %ymin = extractelement <4 x float> %bounds, i32 1
  %xmax = extractelement <4 x float> %bounds, i32 2
  %ymax = extractelement <4 x float> %bounds, i32 3
  %width = fsub float %xmax, %xmin
  %height = fsub float %ymax, %ymin
  %area = fmul float %width, %height
  %valid_w = fcmp ogt float %width, 0.0
  %valid_h = fcmp ogt float %height, 0.0
  %both = and i1 %valid_w, %valid_h
  %n_tot_mut = call i64 @pbrt_mlt_mutation_budget(float %area, i32 %mut_pp, ptr %density)
  %fits = icmp sgt i64 %n_tot_mut, 0
  %valid = and i1 %both, %fits
  br i1 %valid, label %parameters, label %size_error

parameters:
  %has_iface = call i32 @pbrt_scene_has_interface(ptr %sc)

  ; Reject unrepresentable tables; never reduce the requested samples.
  %nd64 = zext i32 %nd to i64
  %has_ov_b = icmp sgt i32 %ei, 0
  %ei64 = zext i32 %ei to i64
  %n_boot = select i1 %has_ov_b, i64 %ei64, i64 100000
  %n_bsamp = mul nuw i64 %n_boot, %nd64
  %too_many = icmp ugt i64 %n_bsamp, 2147483647
  %too_deep = icmp sgt i32 %max_depth, 2147483644
  %too_large = or i1 %too_many, %too_deep
  br i1 %too_large, label %size_error, label %setup_chains
size_error:
  call void @pbrt_error_exit(ptr @mlt_size_error)
  unreachable
setup_chains:
  %nc_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %lp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 44
  %nc_raw = load i32, ptr %nc_p, align 4
  %valid_nc = icmp sgt i32 %nc_raw, 0
  %nc = select i1 %valid_nc, i32 %nc_raw, i32 1000
  %n_chains = zext i32 %nc to i64
  %large_prob = load float, ptr %lp_p, align 4
  %has_sig = fcmp ogt float %ef, 0.0
  %sigma = select i1 %has_sig, float %ef, float f0x3C23D70A ; 0.01

  %w_bytes = mul i64 %n_bsamp, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %weights = call ptr @lml_alloc_zero(i64 %w_bytes)
  %w_null = icmp eq ptr %weights, null
  br i1 %w_null, label %size_error, label %run_boot

run_boot:
  %camera = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  call void @pbrt_camera_find_min_diffs(ptr %camera, ptr %cam_md)
  %scale = call float @pbrt_camera_diff_scale(i32 %mut_pp)
  %fixed_px = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %fallback = select i1 %fixed_px, float 1.0, float %scale
  %b_md = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 8
  %b_scale = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 9
  %b_fallback = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 10
  store ptr %cam_md, ptr %b_md, align 8
  store float %scale, ptr %b_scale, align 4
  store float %fallback, ptr %b_fallback, align 4
  %b0 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 0
  %b1 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 1
  %b2 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 2
  %b3 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 3
  %b4 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 4
  %b5 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 5
  %b6 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 6
  %b7 = getelementptr %struct.MLTBootCtx, ptr %bctx, i64 0, i32 7
  store ptr %sc, ptr %b0, align 8
  store ptr %power_ls, ptr %b1, align 8
  store ptr %weights, ptr %b2, align 8
  store i32 %max_depth, ptr %b3, align 4
  store float %sigma, ptr %b4, align 4
  store float %large_prob, ptr %b5, align 4
  store i32 %seed, ptr %b6, align 4
  store i32 %has_iface, ptr %b7, align 4

  call void @lml_parallel_for(i64 0, i64 %n_boot, i64 32, ptr @mlt_boot_worker, ptr %bctx)

  %sum_d = call double @pbrt_mlt_bootstrap_sum(ptr %weights, i64 %n_bsamp)
  %black = fcmp oeq double %sum_d, 0.0
  br i1 %black, label %no_paths, label %normalize

normalize:
  ; v4 multiplies the double sum by a Float ratio.
  %n_depths_f = sitofp i64 %nd64 to float
  %bsamp_f = sitofp i64 %n_bsamp to float
  %boot_ratio = fdiv float %n_depths_f, %bsamp_f
  %boot_scale = fpext float %boot_ratio to double
  %b_d = fmul double %sum_d, %boot_scale
  %b = fptrunc double %b_d to float
  %b_pos = fcmp ogt float %b, 0.0
  br i1 %b_pos, label %run_chains, label %cleanup_bootstrap

run_chains:
  %n_bsamp32 = trunc i64 %n_bsamp to i32
  %aliases = call ptr @lml_alloc_zero(i64 %w_bytes)
  %got_aliases = icmp ne ptr %aliases, null
  br i1 %got_aliases, label %init_alias, label %size_error
init_alias:
  %table_ok = call i1 @pbrt_alias_build(ptr %weights, ptr %aliases, i32 %n_bsamp32, double %sum_d, ptr null)
  br i1 %table_ok, label %run_chains_go, label %size_error
run_chains_go:
  %tab0 = insertvalue %struct.MLTBootstrap poison, ptr %weights, 0
  %tab1 = insertvalue %struct.MLTBootstrap %tab0, ptr %aliases, 1
  %table = insertvalue %struct.MLTBootstrap %tab1, i32 %n_bsamp32, 2
  store %struct.MLTBootstrap %table, ptr %bdist, align 8
  %c_md = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 10
  %c_scale = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 11
  %c_fallback = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 12
  store ptr %cam_md, ptr %c_md, align 8
  store float %scale, ptr %c_scale, align 4
  store float %fallback, ptr %c_fallback, align 4
  %c0 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 0
  %c1 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 1
  %c2 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 2
  %c3 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 3
  %c4 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 4
  %c5 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 5
  %c6 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 6
  %c7 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 7
  %c8 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 8
  %c9 = getelementptr %struct.MLTChainCtx, ptr %cctx, i64 0, i32 9
  store ptr %sc, ptr %c0, align 8
  store ptr %power_ls, ptr %c1, align 8
  store ptr %bdist, ptr %c2, align 8
  store i32 %max_depth, ptr %c3, align 4
  store i64 %n_chains, ptr %c4, align 8
  store i64 %n_tot_mut, ptr %c5, align 8
  store float %sigma, ptr %c6, align 4
  store float %large_prob, ptr %c7, align 4
  store i32 %seed, ptr %c8, align 4
  store i32 %has_iface, ptr %c9, align 4

  call void @lml_parallel_for(i64 0, i64 %n_chains, i64 1, ptr @mlt_chain_worker, ptr %cctx)

  %mppf = load float, ptr %density, align 4
  %splat_sc = fdiv float %b, %mppf
  call void @pbrt_film_scale_splats(ptr %film, float %splat_sc)
  br label %free_alias

free_alias:
  call void @lml_free(ptr %aliases)
  br label %cleanup_bootstrap

cleanup_bootstrap:
  call void @lml_free(ptr %weights)
  call void @pbrt_light_sampler_free(ptr %power_ls)
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_mlt(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_mlt_film(ptr %sc)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %wok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %wok
}
