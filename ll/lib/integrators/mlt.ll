; lib/integrators/mlt.ll -- Kelemen Primary Sample Space Metropolis Light Transport (MLT)
; Exact port of pbrt-v4 MLTIntegrator & MLTSampler:
;   - Lazy-evaluated Primary Sample Space with 3 independent streams (camera, light, connection)
;   - Normal-distributed small-step mutations (via erfinv) + uniform large-step mutations
;   - Parallel bootstrap sampling + exact luminance normalization b + PC1D importance seeding
;   - Parallel Markov chains splatting weighted proposed & current samples onto Film

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter
}
%struct.PbrtCamera = type {
  i32, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32
}
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PiecewiseConstant1D,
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
  ptr, i32, i32, ptr
}
%struct.BDPTVertex = type {
  i32, i32, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f,
  i32, i32, i32, i32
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
%struct.MLTBootCtx = type { ptr, ptr, ptr, i32, float, float, i32, i32 }

; Chain context: 0:sc, 1:power_ls, 2:boot_dist, 3:max_depth, 4:n_chains, 5:n_total_mut, 6:sigma, 7:large_prob, 8:seed, 9:has_iface
%struct.MLTChainCtx = type { ptr, ptr, ptr, i32, i64, i64, float, float, i32, i32 }

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare float @llvm.sqrt.f32(float)
declare float @llvm.floor.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare i1 @llvm.expect.i1(i1, i1)

declare i64 @lml_time_now_ns()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @pbrt_exr_set_render_time(float)
declare float @lml_erfinvf(float) memory(none)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_lerpf(float, float, float) memory(none)
declare i64 @lml_mix_bits(i64) memory(none)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @lml_rng_uniform_f32(ptr)

declare i32 @pbrt_pc1d_init(ptr, ptr, i32, float, float)
declare void @pbrt_pc1d_free(ptr)
declare float @pbrt_pc1d_sample(ptr, float, ptr, ptr)

declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare %struct.Vec3f @pbrt_swl_to_xyz(<4 x float>, %struct.SampledWavelengths)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare void @pbrt_film_alloc_splats(ptr)
declare void @pbrt_film_add_splat_f(ptr, %struct.Vec2f, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare void @lml_img_free(ptr)

; BDPT subpath & connection engine from lib/integrators/bdpt.ll
declare i32 @pbrt_scene_has_interface(ptr)
declare i32 @pbrt_bdpt_gen_camera_subpath(ptr, %struct.Ray, <4 x float>, ptr, ptr, ptr, i32, ptr)
declare i32 @pbrt_bdpt_gen_light_subpath(ptr, ptr, <4 x float>, ptr, ptr, ptr, i32, ptr)
declare <4 x float> @pbrt_bdpt_connect_ex(ptr, ptr, <4 x float>, ptr, ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, i32)
declare void @pbrt_film_scale_splats(ptr, float)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> undef, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> undef, <4 x i32> zeroinitializer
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
  %s64 = zext i32 %seed to i64
  %h1 = call i64 @lml_mix_bits(i64 %s64)
  %hx = xor i64 %h0, %h1
  %rng_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 0
  call void @lml_rng_set_sequence(ptr %rng_p, i64 %hx, i64 1)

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
  %u = call float @lml_rng_uniform_f32(ptr %rng_p)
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

define internal float @mlt_small_step(ptr captures(none) %rng_p, float %v_in, float %eff_sig) nounwind alwaysinline {
entry:
  %us = call float @lml_rng_uniform_f32(ptr %rng_p)
  %e0 = call float @llvm.fmuladd.f32(float 2.0, float %us, float -1.0)
  %e_cl = call float @pbrt_clampf(float %e0, float 0xBFEFFFFDE0000000, float 0x3FEFFFFDE0000000) ; [-0.999999, 0.999999]
  %ei = call float @lml_erfinvf(float %e_cl)
  %d0 = fmul contract nsz float 0x3FF6A09E60000000, %eff_sig ; sqrt(2) * eff_sig
  %delta = fmul contract nsz float %d0, %ei
  %v1 = fadd float %v_in, %delta
  %fl1 = call float @llvm.floor.f32(float %v1)
  %v2 = fsub float %v1, %fl1
  %sv = fsub float %v2, %v2
  %fin = fcmp oeq float %sv, 0.0
  %v_safe = select i1 %fin, float %v2, float %v_in
  %v3 = call float @pbrt_clampf(float %v_safe, float 0.0, float 0x3FEFFFFFE0000000)
  ret float %v3
}

define internal void @mlt_ensure_ready(ptr captures(none) %ms, i32 %index) nounwind {
entry:
  %idx_bad0 = icmp slt i32 %index, 0
  %idx_bad1 = icmp sgt i32 %index, 1048576
  %idx_bad = or i1 %idx_bad0, %idx_bad1
  br i1 %idx_bad, label %ret_early, label %go

ret_early:
  ret void

go:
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
  %dbl = shl i32 %cap, 1
  %min_c = add i32 %index, 64
  %gt = icmp sgt i32 %dbl, %min_c
  %ncap = select i1 %gt, i32 %dbl, i32 %min_c
  %ncap64 = sext i32 %ncap to i64
  %szp = getelementptr %struct.MLTPrimarySample, ptr null, i64 1
  %esz = ptrtoint ptr %szp to i64
  %nbytes = mul i64 %ncap64, %esz
  %nx = call ptr @lml_alloc_zero(i64 %nbytes)
  %nx_null = icmp eq ptr %nx, null
  br i1 %nx_null, label %ret_early, label %grow_ok
grow_ok:
  %ox = load ptr, ptr %xp, align 8
  %olen = load i32, ptr %len_p, align 4
  %has_old = icmp ne ptr %ox, null
  %has_len = icmp sgt i32 %olen, 0
  %do_cp = and i1 %has_old, %has_len
  br i1 %do_cp, label %cp_old, label %init_new_hdr
cp_old:
  %ol64 = sext i32 %olen to i64
  %obytes = mul i64 %ol64, %esz
  call void @llvm.memcpy.p0.p0.i64(ptr %nx, ptr %ox, i64 %obytes, i1 false)
  br label %init_new_hdr
init_new_hdr:
  br label %init_new
init_new:
  %gi = phi i32 [ %olen, %init_new_hdr ], [ %gi1, %init_new_step ]
  %gdone = icmp sge i32 %gi, %ncap
  br i1 %gdone, label %st_nx, label %init_new_step
init_new_step:
  %gi64 = sext i32 %gi to i64
  %gps = getelementptr %struct.MLTPrimarySample, ptr %nx, i64 %gi64
  %glm_p = getelementptr %struct.MLTPrimarySample, ptr %gps, i64 0, i32 1
  %gmb_p = getelementptr %struct.MLTPrimarySample, ptr %gps, i64 0, i32 3
  store i64 -1, ptr %glm_p, align 8
  store i64 -1, ptr %gmb_p, align 8
  %gi1 = add i32 %gi, 1
  br label %init_new
st_nx:
  call void @lml_free(ptr %ox)
  store ptr %nx, ptr %xp, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %chk_len

chk_len:
  %x = load ptr, ptr %xp, align 8
  %x_null = icmp eq ptr %x, null
  br i1 %x_null, label %ret_early, label %do_ready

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
  %ur = call float @lml_rng_uniform_f32(ptr %rng_p)
  store float %ur, ptr %v_p, align 4
  store i64 %ll, ptr %lm_p, align 8
  br label %after_reset

after_reset:
  %ci = load i64, ptr %ci_p, align 8
  %ls = load i32, ptr %ls_p, align 4
  %is_l = icmp ne i32 %ls, 0
  br i1 %is_l, label %mut_large, label %mut_small

mut_large:
  %vl_cur = load float, ptr %v_p, align 4
  %lml_cur = load i64, ptr %lm_p, align 8
  store float %vl_cur, ptr %vb_p, align 4
  store i64 %lml_cur, ptr %mb_p, align 8
  %ul = call float @lml_rng_uniform_f32(ptr %rng_p)
  store float %ul, ptr %v_p, align 4
  store i64 %ci, ptr %lm_p, align 8
  ret void

mut_small:
  ; D3-H16: Advance (nSmall - 1) skipped small steps & set lm = ci - 1 BEFORE backup,
  ; then apply 1 small step AFTER backup (exact pbrt-v4 detailed balance!)
  %vs_0 = load float, ptr %v_p, align 4
  %lms_0 = load i64, ptr %lm_p, align 8
  %sigma = load float, ptr %sig_p, align 4
  %ns_raw = sub i64 %ci, %lms_0
  %has_skip = icmp sgt i64 %ns_raw, 1
  br i1 %has_skip, label %catch_up, label %do_backup

catch_up:
  %ns_m1 = sub i64 %ns_raw, 1
  %ns_m1f = sitofp i64 %ns_m1 to float
  %sq_ns = call float @llvm.sqrt.f32(float %ns_m1f)
  %eff_sig = fmul float %sigma, %sq_ns
  %v_cat = call float @mlt_small_step(ptr %rng_p, float %vs_0, float %eff_sig)
  %cim1 = sub i64 %ci, 1
  store float %v_cat, ptr %v_p, align 4
  store i64 %cim1, ptr %lm_p, align 8
  br label %do_backup

do_backup:
  %v_pre = phi float [ %vs_0, %mut_small ], [ %v_cat, %catch_up ]
  %lm_pre = phi i64 [ %lms_0, %mut_small ], [ %cim1, %catch_up ]
  store float %v_pre, ptr %vb_p, align 4
  store i64 %lm_pre, ptr %mb_p, align 8
  %v_fin = call float @mlt_small_step(ptr %rng_p, float %v_pre, float %sigma)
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
  %sa1 = add i32 %sa, 1
  store i32 %sa1, ptr %sa_p, align 4
  %m = mul i32 %sc, %sa
  %idx = add i32 %st, %m
  call void @mlt_ensure_ready(ptr %ms, i32 %idx)
  %xp = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 4
  %cap_p = getelementptr %struct.MLTSampler, ptr %ms, i64 0, i32 6
  %x = load ptr, ptr %xp, align 8
  %cap = load i32, ptr %cap_p, align 4
  %ok0 = icmp ne ptr %x, null
  %ok1 = icmp sge i32 %idx, 0
  %ok2 = icmp slt i32 %idx, %cap
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok2
  br i1 %ok, label %load_v, label %ret0
load_v:
  %idx64 = sext i32 %idx to i64
  %vp = getelementptr %struct.MLTPrimarySample, ptr %x, i64 %idx64, i32 0
  %val = load float, ptr %vp, align 4
  ret float %val
ret0:
  ret float 0.0
}

define dso_local %struct.Vec2f @pbrt_mlt_sampler_get_2d(ptr %ms) nounwind {
entry:
  %u0 = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %u1 = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %r0 = insertvalue %struct.Vec2f undef, float %u0, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %u1, 1
  ret %struct.Vec2f %r1
}

; ============================================================================
; 2. MLT Path Evaluation L(depth) & Scalar Contribution c(L)
; ============================================================================

define internal float @mlt_scalar_c(<4 x float> %L, %struct.SampledWavelengths %swl) nounwind memory(read) alwaysinline {
entry:
  %xyz = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> %L, %struct.SampledWavelengths %swl)
  %y = extractvalue %struct.Vec3f %xyz, 1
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
  %ws = fdiv float %w, %c
  %vw = call <4 x float> @splat4(float %ws)
  %Lw = fmul contract nsz <4 x float> %L, %vw
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %p, <4 x float> %Lw, %struct.SampledWavelengths %swl)
  br label %done
done:
  ret void
}

define internal <4 x float> @mlt_eval_L(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, ptr noalias captures(none) %ms, i32 %depth, i32 %has_iface, ptr noalias writeonly captures(none) %out_praster, ptr noalias writeonly captures(none) %out_swl, ptr noalias captures(none) %cam_verts, ptr noalias captures(none) %light_verts) nounwind {
entry:
  %pr_new = alloca %struct.Vec2f, align 4
  %has_new = alloca i32, align 4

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

  %u_lam = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u_lam)
  store %struct.SampledWavelengths %swl, ptr %out_swl, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %x0f = sitofp i32 %x0 to float
  %y0f = sitofp i32 %y0 to float
  %x1f = sitofp i32 %x1 to float
  %y1f = sitofp i32 %y1 to float

  %u_pix = call %struct.Vec2f @pbrt_mlt_sampler_get_2d(ptr %ms)
  %upx = extractvalue %struct.Vec2f %u_pix, 0
  %upy = extractvalue %struct.Vec2f %u_pix, 1
  %px = call float @lml_lerpf(float %upx, float %x0f, float %x1f)
  %py = call float @lml_lerpf(float %upy, float %y0f, float %y1f)
  %pr0 = insertvalue %struct.Vec2f undef, float %px, 0
  %pr = insertvalue %struct.Vec2f %pr0, float %py, 1
  store %struct.Vec2f %pr, ptr %out_praster, align 4

  %u_time = call float @pbrt_mlt_sampler_get_1d(ptr %ms)
  %u_lens = call %struct.Vec2f @pbrt_mlt_sampler_get_2d(ptr %ms)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pr, %struct.Vec2f %u_lens, float %u_time)

  %n_cam = call i32 @pbrt_bdpt_gen_camera_subpath(ptr %sc, %struct.Ray %ray, <4 x float> %lams, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, ptr @pbrt_mlt_sampler_get_2d, i32 %t, ptr %cam_verts)
  %cam_ok = icmp eq i32 %n_cam, %t
  br i1 %cam_ok, label %gen_light, label %ret_zero

gen_light:
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 1)
  %n_light = call i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, ptr @pbrt_mlt_sampler_get_2d, i32 %s, ptr %light_verts)
  %light_ok = icmp eq i32 %n_light, %s
  br i1 %light_ok, label %do_connect, label %ret_zero

do_connect:
  call void @pbrt_mlt_sampler_start_stream(ptr %ms, i32 2)
  %L0 = call <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %ms, ptr @pbrt_mlt_sampler_get_1d, ptr @pbrt_mlt_sampler_get_2d, ptr %pr_new, ptr %has_new, i32 %has_iface)
  %hn = load i32, ptr %has_new, align 4
  %got_new = icmp ne i32 %hn, 0
  br i1 %got_new, label %ov_pr, label %scale_l
ov_pr:
  %prn = load %struct.Vec2f, ptr %pr_new, align 4
  %prnx = extractvalue %struct.Vec2f %prn, 0
  %prny = extractvalue %struct.Vec2f %prn, 1
  %in_x0 = fcmp oge float %prnx, %x0f
  %in_x1 = fcmp olt float %prnx, %x1f
  %in_y0 = fcmp oge float %prny, %y0f
  %in_y1 = fcmp olt float %prny, %y1f
  %in_x = and i1 %in_x0, %in_x1
  %in_y = and i1 %in_y0, %in_y1
  %in_crop = and i1 %in_x, %in_y
  br i1 %in_crop, label %ov_ok, label %ret_zero
ov_ok:
  store %struct.Vec2f %prn, ptr %out_praster, align 4
  br label %scale_l
scale_l:
  %nstrat_f = sitofp i32 %n_strat to float
  %vns = call <4 x float> @splat4(float %nstrat_f)
  %L_out = fmul <4 x float> %L0, %vns
  ret <4 x float> %L_out

ret_zero:
  ret <4 x float> zeroinitializer
}

; ============================================================================
; 3. Parallel Bootstrap & Markov Chain Workers
; ============================================================================

define internal void @mlt_boot_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  ; Hoist 18 KiB BDPTVertex subpath arrays ONCE per bootstrap worker
  %cam_verts = alloca [64 x %struct.BDPTVertex], align 16
  %light_verts = alloca [64 x %struct.BDPTVertex], align 16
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
  %hi_p = getelementptr inbounds %struct.MLTBootCtx, ptr %vctx, i64 0, i32 7

  %sc = load ptr, ptr %sc_p, align 8
  %pls = load ptr, ptr %pls_p, align 8
  %weights = load ptr, ptr %w_p, align 8
  %max_depth = load i32, ptr %md_p, align 4
  %sigma = load float, ptr %sig_p, align 4
  %large_prob = load float, ptr %lp_p, align 4
  %seed = load i32, ptr %sd_p, align 4
  %has_iface = load i32, ptr %hi_p, align 4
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
  %L = call <4 x float> @mlt_eval_L(ptr %sc, ptr %pls, ptr %ms, i32 %d, i32 %has_iface, ptr %pr, ptr %swl, ptr %cam_verts, ptr %light_verts)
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
  ret void
}

define internal void @mlt_chain_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  ; Hoist 18 KiB BDPTVertex subpath arrays ONCE per chain worker
  %cam_verts = alloca [64 x %struct.BDPTVertex], align 16
  %light_verts = alloca [64 x %struct.BDPTVertex], align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %ms = alloca %struct.MLTSampler, align 8
  %boot_pdf = alloca float, align 4
  %boot_idx_a = alloca i32, align 4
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
  %hi_p = getelementptr inbounds %struct.MLTChainCtx, ptr %vctx, i64 0, i32 9

  %sc = load ptr, ptr %sc_p, align 8
  %pls = load ptr, ptr %pls_p, align 8
  %bdist = load ptr, ptr %bd_p, align 8
  %max_depth = load i32, ptr %md_p, align 4
  %n_chains = load i64, ptr %nc_p, align 8
  %n_tot_mut = load i64, ptr %ntm_p, align 8
  %sigma = load float, ptr %sig_p, align 4
  %large_prob = load float, ptr %lp_p, align 4
  %seed = load i32, ptr %sd_p, align 4
  %has_iface = load i32, ptr %hi_p, align 4
  %nd = add nuw nsw i32 %max_depth, 1
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  br label %c_loop

c_loop:
  %ci = phi i64 [ %start, %entry ], [ %ci1, %c_next ]
  %cdone = icmp sge i64 %ci, %end
  br i1 %cdone, label %done, label %c_init

c_init:
  %cip1 = add nuw nsw i64 %ci, 1
  %m1 = mul nsw i64 %cip1, %n_tot_mut
  %e_mut0 = sdiv i64 %m1, %n_chains
  %gt_t = icmp sgt i64 %e_mut0, %n_tot_mut
  %e_mut = select i1 %gt_t, i64 %n_tot_mut, i64 %e_mut0
  %m0 = mul nsw i64 %ci, %n_tot_mut
  %s_mut = sdiv i64 %m0, %n_chains
  %n_mut = sub nsw i64 %e_mut, %s_mut
  %has_m = icmp sgt i64 %n_mut, 0
  br i1 %has_m, label %c_seed, label %c_next

c_seed:
  %sd64 = zext i32 %seed to i64
  %rh = xor i64 %ci, %sd64
  call void @lml_rng_set_sequence(ptr %rng, i64 %rh, i64 7)
  %ub = call float @lml_rng_uniform_f32(ptr %rng)
  %dummy_x = call float @pbrt_pc1d_sample(ptr %bdist, float %ub, ptr %boot_pdf, ptr %boot_idx_a)
  %bidx = load i32, ptr %boot_idx_a, align 4
  %depth = srem i32 %bidx, %nd
  %bidx64 = sext i32 %bidx to i64
  call void @pbrt_mlt_sampler_init(ptr %ms, i64 %bidx64, i32 %seed, float %sigma, float %large_prob, i32 3)

  %L_init = call <4 x float> @mlt_eval_L(ptr %sc, ptr %pls, ptr %ms, i32 %depth, i32 %has_iface, ptr %p_cur_a, ptr %swl_cur_a, ptr %cam_verts, ptr %light_verts)
  ; D3-H16: Reseed ms->rng uniquely per chain ci AFTER reproducing bootstrap path
  ; so multiple chains starting from the same bootstrap index diverge independently!
  %ms_rng_p = getelementptr inbounds %struct.MLTSampler, ptr %ms, i64 0, i32 0
  %h_ci = call i64 @lml_mix_bits(i64 %ci)
  %h_sd = call i64 @lml_mix_bits(i64 %sd64)
  %h_c0 = xor i64 %h_ci, %h_sd
  %h_c1 = xor i64 %h_c0, -7046029254386353131
  %h_seq = call i64 @lml_mix_bits(i64 %h_c1)
  call void @lml_rng_set_sequence(ptr %ms_rng_p, i64 %h_seq, i64 13)
  %p_init = load %struct.Vec2f, ptr %p_cur_a, align 4
  %swl_init = load %struct.SampledWavelengths, ptr %swl_cur_a, align 16
  %c_init_v = call float @mlt_scalar_c(<4 x float> %L_init, %struct.SampledWavelengths %swl_init)
  br label %m_loop

; Deferred current-state splat weight %w_cur_acc:
; Accumulates weight across consecutive rejections in a register and flushes ONCE on
; state transition (accept) or chain end, slashing atomic film splats & RGB conversions!
m_loop:
  %j = phi i64 [ 0, %c_seed ], [ %j1, %m_next ]
  %L_cur = phi <4 x float> [ %L_init, %c_seed ], [ %L_cur_n, %m_next ]
  %p_cur = phi %struct.Vec2f [ %p_init, %c_seed ], [ %p_cur_n, %m_next ]
  %swl_cur = phi %struct.SampledWavelengths [ %swl_init, %c_seed ], [ %swl_cur_n, %m_next ]
  %c_cur = phi float [ %c_init_v, %c_seed ], [ %c_cur_n, %m_next ]
  %w_cur_acc = phi float [ 0.0, %c_seed ], [ %w_cur_acc_n, %m_next ]

  %mdone = icmp sge i64 %j, %n_mut
  br i1 %mdone, label %c_finish, label %m_step

m_step:
  call void @pbrt_mlt_sampler_start_iteration(ptr %ms)
  %L_prop = call <4 x float> @mlt_eval_L(ptr %sc, ptr %pls, ptr %ms, i32 %depth, i32 %has_iface, ptr %p_prop_a, ptr %swl_prop_a, ptr %cam_verts, ptr %light_verts)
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

  %oma = fsub contract nsz float 1.0, %accept
  %w_cur_next = fadd contract nsz float %w_cur_acc, %oma

  %u_acc = call float @lml_rng_uniform_f32(ptr %rng)
  %do_acc = fcmp olt float %u_acc, %accept
  br i1 %do_acc, label %on_accept, label %on_reject

on_accept:
  ; Flush accumulated weight for outgoing current state once; carry %accept for new current state
  call void @mlt_splat_state(ptr %film, <4 x float> %L_cur, float %w_cur_next, float %c_cur, %struct.Vec2f %p_cur, %struct.SampledWavelengths %swl_cur)
  call void @pbrt_mlt_sampler_accept(ptr %ms)
  br label %m_next

on_reject:
  ; Splat rejected proposal if accept > 0; defer current state weight in %w_cur_next
  call void @mlt_splat_state(ptr %film, <4 x float> %L_prop, float %accept, float %c_prop, %struct.Vec2f %p_prop, %struct.SampledWavelengths %swl_prop)
  call void @pbrt_mlt_sampler_reject(ptr %ms)
  br label %m_next

m_next:
  %L_cur_n = phi <4 x float> [ %L_prop, %on_accept ], [ %L_cur, %on_reject ]
  %p_cur_n = phi %struct.Vec2f [ %p_prop, %on_accept ], [ %p_cur, %on_reject ]
  %swl_cur_n = phi %struct.SampledWavelengths [ %swl_prop, %on_accept ], [ %swl_cur, %on_reject ]
  %c_cur_n = phi float [ %c_prop, %on_accept ], [ %c_cur, %on_reject ]
  %w_cur_acc_n = phi float [ %accept, %on_accept ], [ %w_cur_next, %on_reject ]
  %j1 = add nuw nsw i64 %j, 1
  br label %m_loop

c_finish:
  ; Flush final accumulated current-state weight at chain end
  call void @mlt_splat_state(ptr %film, <4 x float> %L_cur, float %w_cur_acc, float %c_cur, %struct.Vec2f %p_cur, %struct.SampledWavelengths %swl_cur)
  call void @pbrt_mlt_sampler_free(ptr %ms)
  br label %c_next

c_next:
  %ci1 = add nuw nsw i64 %ci, 1
  br label %c_loop

done:
  ret void
}

; ============================================================================
; 4. MLTIntegrator Render Entrypoints
; ============================================================================

define dso_local float @pbrt_render_mlt_film(ptr %sc) nounwind {
entry:
  %power_ls = alloca %struct.PbrtLightSampler, align 8
  %bdist = alloca %struct.PiecewiseConstant1D, align 8
  %bctx = alloca %struct.MLTBootCtx, align 8
  %cctx = alloca %struct.MLTChainCtx, align 8

  %t0 = call i64 @lml_time_now_ns()
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_film_alloc_splats(ptr %film)

  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %nol = icmp sle i32 %n_lights, 0
  br i1 %nol, label %done_empty, label %setup

done_empty:
  %t_e = call i64 @lml_time_now_ns()
  %dte = sub i64 %t_e, %t0
  %dte_d = sitofp i64 %dte to double
  %sece_d = fdiv double %dte_d, 1.0e9
  %sece = fptrunc double %sece_d to float
  call void @pbrt_exr_set_render_time(float %sece)
  ret float %sece

setup:
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %power_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_light_sampler_init(ptr %power_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)

  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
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
  %md_gt = icmp sgt i32 %md_r, 30
  %md0 = select i1 %md_lt, i32 0, i32 %md_r
  %max_depth = select i1 %md_gt, i32 30, i32 %md0
  %nd = add i32 %max_depth, 1

  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %cw_b = icmp sle i32 %cw, 0
  %ch_b = icmp sle i32 %ch, 0
  %c_bad = or i1 %cw_b, %ch_b
  br i1 %c_bad, label %fail_early, label %setup_dims

fail_early:
  call void @pbrt_light_sampler_free(ptr %power_ls)
  br label %done_empty

setup_dims:
  %cw64 = sext i32 %cw to i64
  %ch64 = sext i32 %ch to i64
  %npix = mul i64 %cw64, %ch64
  %mpp64 = sext i32 %mut_pp to i64
  %n_tot_mut = mul i64 %npix, %mpp64
  %has_iface = call i32 @pbrt_scene_has_interface(ptr %sc)

  ; Adaptive nBootstrap (override via extra_int, capped so n_boot * nd <= 67108864 for D3-L3)
  %nd64 = sext i32 %nd to i64
  %max_boot = sdiv i64 67108864, %nd64
  %has_ov_b = icmp sgt i32 %ei, 0
  %nb_auto0 = sdiv i64 %n_tot_mut, 4
  %nb_lt = icmp slt i64 %nb_auto0, 256
  %nb_gt = icmp sgt i64 %nb_auto0, 100000
  %nb_a1 = select i1 %nb_lt, i64 256, i64 %nb_auto0
  %nb_auto = select i1 %nb_gt, i64 100000, i64 %nb_a1
  %ei64 = sext i32 %ei to i64
  %n_boot0 = select i1 %has_ov_b, i64 %ei64, i64 %nb_auto
  %nb_cap = icmp sgt i64 %n_boot0, %max_boot
  %n_boot = select i1 %nb_cap, i64 %max_boot, i64 %n_boot0

  ; Adaptive nChains: clamp(n_tot_mut/32, 16, 1000)
  %nc0 = sdiv i64 %n_tot_mut, 32
  %nc_lt = icmp slt i64 %nc0, 16
  %nc_gt = icmp sgt i64 %nc0, 1000
  %nc1 = select i1 %nc_lt, i64 16, i64 %nc0
  %n_chains = select i1 %nc_gt, i64 1000, i64 %nc1

  %has_sig = fcmp ogt float %ef, 0.0
  %sigma = select i1 %has_sig, float %ef, float 0x3F847AE140000000 ; 0.01
  %large_prob = select i1 true, float 0x3FD3333340000000, float 0x3FD3333340000000 ; 0.3

  %n_bsamp = mul i64 %n_boot, %nd64
  %w_bytes = shl i64 %n_bsamp, 2
  %weights = call ptr @lml_alloc_zero(i64 %w_bytes)
  %w_null = icmp eq ptr %weights, null
  br i1 %w_null, label %fail_early, label %run_boot

run_boot:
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

  ; Sum bootstrap weights in double precision
  br label %sum_loop
sum_loop:
  %si = phi i64 [ 0, %run_boot ], [ %si1, %sum_step ]
  %sum_d = phi double [ 0.0, %run_boot ], [ %sum_d1, %sum_step ]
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
  %nb_d = sitofp i64 %n_boot to double
  %b_d = fdiv double %sum_d, %nb_d
  %b = fptrunc double %b_d to float
  %b_pos = fcmp ogt float %b, 0.0
  br i1 %b_pos, label %run_chains, label %cleanup_zero

run_chains:
  %n_bsamp32 = trunc i64 %n_bsamp to i32
  %ok_pc = call i32 @pbrt_pc1d_init(ptr %bdist, ptr %weights, i32 %n_bsamp32, float 0.0, float 1.0)
  %pc_ok = icmp ne i32 %ok_pc, 0
  br i1 %pc_ok, label %run_chains_go, label %cleanup_zero

run_chains_go:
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
  call void @pbrt_pc1d_free(ptr %bdist)

  %mppf = sitofp i32 %mut_pp to float
  %splat_sc = fdiv float %b, %mppf
  call void @pbrt_film_scale_splats(ptr %film, float %splat_sc)
  br label %cleanup_zero

cleanup_zero:
  call void @lml_free(ptr %weights)
  call void @pbrt_light_sampler_free(ptr %power_ls)
  %t1 = call i64 @lml_time_now_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_mlt(ptr %sc, ptr %out_override) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %sec = call float @pbrt_render_mlt_film(ptr %sc)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %iok = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %ok_im = icmp ne i32 %iok, 0
  br i1 %ok_im, label %write_out, label %fail
write_out:
  %has_ov = icmp ne ptr %out_override, null
  %sc_ofp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %sc_of = load ptr, ptr %sc_ofp, align 8
  %out_p = select i1 %has_ov, ptr %out_override, ptr %sc_of
  %wok = call i32 @pbrt_image_write(ptr %out_p, ptr %img)
  call void @lml_img_free(ptr %img)
  ret i32 %wok
fail:
  ret i32 0
}
