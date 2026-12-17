; lib/integrators/sppm.ll -- Stochastic Progressive Photon Mapping (SPPM) Integrator
; Exact port of pbrt-v4 SPPMIntegrator:
;   - Iterative camera visible-point pass with MIS direct lighting (SampleLd)
;   - Lock-free 3D spatial hash grid (per-thread bump arenas + atomic linked lists)
;   - Parallel Halton photon shooting pass with Importance-mode BSDF & Russian Roulette
;   - Progressive search radius shrinkage (gamma = 2/3) & flux (tau) accumulation

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtArena = type { ptr, ptr, i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32
}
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
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32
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
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float]
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32 }

; SPPMPixel (read-only during Pass 3 photon shooting; hot atomics split to SPPMPhotonAcc):
; 0:radius, 1:Ld, 2:tau, 3:n,
; 4:vp_valid, 5:vp_p, 6:vp_wo, 7:vp_ns, 8:vp_dpdu, 9:vp_uv, 10:vp_mat_id, 11:vp_beta,
; 12:weight_sum, 13:vp_tri_idx
%struct.SPPMPixel = type {
  float, %struct.Vec3f, %struct.Vec3f, float,
  i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32, <4 x float>,
  float, i32
}

; Separate hot atomic photon accumulator per pixel (16 bytes; eliminates false sharing with SPPMPixel)
; 0:Phi_i[3] (atomic f32), 1:m (atomic i32)
%struct.SPPMPhotonAcc = type { [3 x float], i32 }

; Padded 64-byte per-chunk bounds reduction slot (0:box, 1:max_r, 2:any_vp, 3:pad)
%struct.SPPMBoundsRed = type { %struct.Bounds3f, float, i32, [32 x i8] }

; 0:next, 1:pidx, 2:gx, 3:gy, 4:gz (24 bytes; exact cell match prevents hash-collision double counting, D3-M2)
%struct.SPPMGridNode = type { ptr, i32, i32, i32, i32 }

; Shared iteration context passed to workers:
; 0:sc, 1:pixels, 2:shoot_ls, 3:grid, 4:arenas, 5:n_arenas,
; 6:x0, 7:y0, 8:cw, 9:ch, 10:iter, 11:max_depth, 12:photons_per_iter,
; 13:hash_mask, 14:grid_bounds, 15:grid_res[3], 16:pass_swl, 17:seed, 18:has_iface,
; 19:accs, 20:b_red, 21:npix, 22:b_chunks, 23:rgb_mat[3],
; 24:x1, 25:full_w, 26:full_h, 27:max_comp, 28:film_pix
%struct.SPPMCtx = type {
  ptr, ptr, ptr, ptr, ptr, i32,
  i32, i32, i32, i32, i32, i32, i64,
  i32, %struct.Bounds3f, [3 x i32], %struct.SampledWavelengths, i32, i32,
  ptr, ptr, i64, i64, [3 x <4 x float>],
  i32, i32, i32, float, ptr
}

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.floor.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare i32 @llvm.ctlz.i32(i32, i1 immarg)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.prefetch.p0(ptr captures(none), i32 immarg, i32 immarg, i32 immarg)

declare i64 @lml_time_now_ns()
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_render_time(float)
declare void @lml_arena_init(ptr, i64)
declare ptr @lml_arena_alloc(ptr, i64, i64)
declare void @lml_arena_reset(ptr)
declare void @lml_arena_free(ptr)
declare i64 @lml_hash_u64(i64, i64) memory(none)
declare float @pbrt_radical_inverse(i32, i64) memory(read)
declare float @pbrt_tr_roughness_to_alpha(float) memory(none)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare %struct.Bounds3f @pbrt_bounds3_empty() memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) memory(none)

declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare i32 @pbrt_spec_is_black(<4 x float>)

declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

declare void @pbrt_apply_bump_map(ptr, i32, ptr, ptr)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare <4 x float> @pbrt_bsdf_f_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare float @pbrt_bsdf_pdf_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_sample_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)

declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare void @lml_img_free(ptr)

; Shared helpers from lib/integrators/bdpt.ll
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare i32 @pbrt_scene_has_interface(ptr)
declare i32 @pbrt_shadow_occluded_ex(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> undef, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal float @spec4_max(<4 x float> %s) nounwind memory(none) alwaysinline {
entry:
  %s0 = extractelement <4 x float> %s, i32 0
  %s1 = extractelement <4 x float> %s, i32 1
  %s2 = extractelement <4 x float> %s, i32 2
  %s3 = extractelement <4 x float> %s, i32 3
  %c01 = fcmp ogt float %s0, %s1
  %m01 = select i1 %c01, float %s0, float %s1
  %c23 = fcmp ogt float %s2, %s3
  %m23 = select i1 %c23, float %s2, float %s3
  %c = fcmp ogt float %m01, %m23
  %m = select i1 %c, float %m01, float %m23
  ret float %m
}

define internal float @sppm_dot4(<4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %p = fmul contract nsz <4 x float> %a, %b
  %p0 = extractelement <4 x float> %p, i32 0
  %p1 = extractelement <4 x float> %p, i32 1
  %p2 = extractelement <4 x float> %p, i32 2
  %p3 = extractelement <4 x float> %p, i32 3
  %s01 = fadd contract nsz float %p0, %p1
  %s23 = fadd contract nsz float %p2, %p3
  %s = fadd contract nsz float %s01, %s23
  ret float %s
}

define internal %struct.Vec3f @sppm_spec_to_rgb_mat(<4 x float> %L, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b) nounwind memory(none) alwaysinline {
entry:
  %r = call float @sppm_dot4(<4 x float> %L, <4 x float> %row_r)
  %g = call float @sppm_dot4(<4 x float> %L, <4 x float> %row_g)
  %b = call float @sppm_dot4(<4 x float> %L, <4 x float> %row_b)
  %v0 = insertvalue %struct.Vec3f undef, float %r, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %g, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %b, 2
  ret %struct.Vec3f %v2
}

define internal float @power_heuristic(float %f, float %g) nounwind memory(none) alwaysinline {
entry:
  %f2 = fmul contract nsz float %f, %f
  %g2 = fmul contract nsz float %g, %g
  %sum = fadd contract nsz float %f2, %g2
  %z = fcmp ole float %sum, 0.0
  %q = fdiv float %f2, %sum
  %r = select i1 %z, float 0.0, float %q
  ret float %r
}

define internal void @atomic_fadd(ptr captures(none) %addr, float %delta) nounwind alwaysinline {
entry:
  %is_z = fcmp oeq float %delta, 0.0
  br i1 %is_z, label %done, label %do_cas
do_cas:
  %init_i = load atomic i32, ptr %addr monotonic, align 4
  br label %cas
cas:
  %old_i = phi i32 [ %init_i, %do_cas ], [ %cur_i, %cas ]
  %old_f = bitcast i32 %old_i to float
  %new_f = fadd float %old_f, %delta
  %new_i = bitcast float %new_f to i32
  %res = cmpxchg ptr %addr, i32 %old_i, i32 %new_i monotonic monotonic, align 4
  %cur_i = extractvalue { i32, i1 } %res, 0
  %ok = extractvalue { i32, i1 } %res, 1
  br i1 %ok, label %done, label %cas
done:
  ret void
}

; Veach shading-normal non-symmetry correction factor for photon bounces (D3-M1)
define internal float @sppm_correct_shading_normal(%struct.Vec3f %ng, %struct.Vec3f %ns, %struct.Vec3f %wo, %struct.Vec3f %wi) nounwind memory(none) {
entry:
  %wo_ns = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wo, %struct.Vec3f %ns)
  %wi_ng = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wi, %struct.Vec3f %ng)
  %wo_ng = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wo, %struct.Vec3f %ng)
  %wi_ns = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wi, %struct.Vec3f %ns)
  %den = fmul float %wo_ng, %wi_ns
  %bad = fcmp ule float %den, 0x3BD0000000000000
  br i1 %bad, label %ret0, label %div_ok
div_ok:
  %num = fmul float %wo_ns, %wi_ng
  %q = fdiv float %num, %den
  %sq = fsub float %q, %q
  %fin = fcmp oeq float %sq, 0.0
  %r = select i1 %fin, float %q, float 0.0
  ret float %r
ret0:
  ret float 0.0
}

; NaN/Inf-safe clamped fptosi into [lo, hi] (D3-H17)
define internal i32 @sppm_safe_clamp_i32(float %v, i32 %lo, i32 %hi) nounwind memory(none) alwaysinline {
entry:
  %sv = fsub float %v, %v
  %fin = fcmp oeq float %sv, 0.0
  br i1 %fin, label %chk_lo, label %ret_lo
chk_lo:
  %lof = sitofp i32 %lo to float
  %lt_lo = fcmp ole float %v, %lof
  br i1 %lt_lo, label %ret_lo, label %chk_hi
chk_hi:
  %hif = sitofp i32 %hi to float
  %ge_hi = fcmp oge float %v, %hif
  br i1 %ge_hi, label %ret_hi, label %conv
conv:
  %iv = fptosi float %v to i32
  %c0 = icmp slt i32 %iv, %lo
  %iv1 = select i1 %c0, i32 %lo, i32 %iv
  %c1 = icmp sgt i32 %iv1, %hi
  %iv2 = select i1 %c1, i32 %hi, i32 %iv1
  ret i32 %iv2
ret_hi:
  ret i32 %hi
ret_lo:
  ret i32 %lo
}

; Classify material for SPPM visible point creation:
; 0 = pure delta specular (bounce through), 1 = glossy (VP at max_depth), 2 = diffuse (VP immediately)
define internal i32 @sppm_mat_class_rec(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %depth) nounwind memory(read) {
entry:
  %m_null = icmp eq ptr %mats, null
  %neg = icmp slt i32 %mat_id, 0
  %oob = icmp sge i32 %mat_id, %n_mats
  %deep = icmp sge i32 %depth, 8
  %s0 = or i1 %m_null, %neg
  %s1 = or i1 %oob, %deep
  %stop = or i1 %s0, %s1
  br i1 %stop, label %ret2, label %load_m
load_m:
  %m64 = sext i32 %mat_id to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64
  %kp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 0
  %rup = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rvp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %etap = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %rmp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %kind = load i32, ptr %kp, align 4
  switch i32 %kind, label %ret2 [
    i32 0, label %ret2 ; Diffuse
    i32 1, label %chk_r ; Conductor
    i32 2, label %chk_r ; Dielectric
    i32 3, label %ret2 ; DiffuseTransmission
    i32 4, label %ret2 ; CoatedDiffuse (has diffuse substrate)
    i32 5, label %ret1 ; CoatedConductor (glossy)
    i32 7, label %ret1 ; Hair (glossy)
    i32 8, label %ret0 ; ThinDielectric (pure delta)
    i32 9, label %do_mix ; Mix
    i32 10, label %ret2 ; Subsurface
    i32 11, label %ret1 ; Measured (glossy)
  ]
chk_r:
  %ru = load float, ptr %rup, align 4
  %rv_raw = load float, ptr %rvp, align 4
  %rv_neg = fcmp olt float %rv_raw, 0.0
  %rv = select i1 %rv_neg, float %ru, float %rv_raw
  %remap = load i32, ptr %rmp, align 4
  %rm_b = and i32 %remap, 1
  %do_rm = icmp ne i32 %rm_b, 0
  br i1 %do_rm, label %rm_al, label %cmp_al
rm_al:
  %au_rm = call float @pbrt_tr_roughness_to_alpha(float %ru)
  %av_rm = call float @pbrt_tr_roughness_to_alpha(float %rv)
  br label %cmp_al
cmp_al:
  %au = phi float [ %ru, %chk_r ], [ %au_rm, %rm_al ]
  %av = phi float [ %rv, %chk_r ], [ %av_rm, %rm_al ]
  %al_gt = fcmp ogt float %au, %av
  %alpha = select i1 %al_gt, float %au, float %av
  %sm = fcmp olt float %alpha, 0x3F50624DE0000000 ; 1e-3 matching bxdf.ll
  %is_e = icmp eq i32 %kind, 2
  br i1 %is_e, label %chk_e1, label %ret_cd
chk_e1:
  %eta = load float, ptr %etap, align 4
  %e1 = fcmp oeq float %eta, 1.0
  %is_de = or i1 %sm, %e1
  %re = select i1 %is_de, i32 0, i32 1
  ret i32 %re
ret_cd:
  %r = select i1 %sm, i32 0, i32 1
  ret i32 %r
do_mix:
  %f1 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %ma = load i32, ptr %f1, align 4
  %mb = load i32, ptr %f2, align 4
  %d1 = add i32 %depth, 1
  %va0 = icmp sge i32 %ma, 0
  %va1 = icmp slt i32 %ma, %n_mats
  %va2 = icmp ne i32 %ma, %mat_id
  %va01 = and i1 %va0, %va1
  %va = and i1 %va01, %va2
  br i1 %va, label %mx_a, label %mx_a0
mx_a:
  %ca_v = call i32 @sppm_mat_class_rec(ptr %mats, i32 %n_mats, i32 %ma, i32 %d1)
  br label %mx_cb
mx_a0:
  br label %mx_cb
mx_cb:
  %ca = phi i32 [ %ca_v, %mx_a ], [ 0, %mx_a0 ]
  %vb0 = icmp sge i32 %mb, 0
  %vb1 = icmp slt i32 %mb, %n_mats
  %vb2 = icmp ne i32 %mb, %mat_id
  %vb01 = and i1 %vb0, %vb1
  %vb = and i1 %vb01, %vb2
  br i1 %vb, label %mx_b, label %mx_b0
mx_b:
  %cb_v = call i32 @sppm_mat_class_rec(ptr %mats, i32 %n_mats, i32 %mb, i32 %d1)
  br label %mx_fin
mx_b0:
  br label %mx_fin
mx_fin:
  %cb = phi i32 [ %cb_v, %mx_b ], [ 0, %mx_b0 ]
  %gt = icmp sgt i32 %ca, %cb
  %mx = select i1 %gt, i32 %ca, i32 %cb
  ret i32 %mx
ret0:
  ret i32 0
ret1:
  ret i32 1
ret2:
  ret i32 2
}

define internal i32 @sppm_mat_class_fast(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, i32 %mk) nounwind memory(read) alwaysinline {
entry:
  switch i32 %mk, label %ret2 [
    i32 0, label %ret2
    i32 1, label %slow
    i32 2, label %slow
    i32 3, label %ret2
    i32 4, label %ret2
    i32 5, label %ret1
    i32 7, label %ret1
    i32 8, label %ret0
    i32 9, label %slow
    i32 10, label %ret2
    i32 11, label %ret1
  ]
slow:
  %r = call i32 @sppm_mat_class_rec(ptr %mats, i32 %n_mats, i32 %mat_id, i32 0)
  ret i32 %r
ret0:
  ret i32 0
ret1:
  ret i32 1
ret2:
  ret i32 2
}

define internal void @add_rgb_weighted(ptr captures(none) %dst_rgb, <4 x float> %L, float %w, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b) nounwind alwaysinline {
entry:
  %blk = call i32 @pbrt_spec_is_black(<4 x float> %L)
  %is_blk = icmp ne i32 %blk, 0
  %wz = fcmp oeq float %w, 0.0
  %skip = or i1 %is_blk, %wz
  br i1 %skip, label %done, label %conv
conv:
  %rgb0 = call %struct.Vec3f @sppm_spec_to_rgb_mat(<4 x float> %L, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b)
  %r0 = extractvalue %struct.Vec3f %rgb0, 0
  %g0 = extractvalue %struct.Vec3f %rgb0, 1
  %b0 = extractvalue %struct.Vec3f %rgb0, 2
  %r = fmul contract nsz float %r0, %w
  %g = fmul contract nsz float %g0, %w
  %b = fmul contract nsz float %b0, %w
  %sr = fsub float %r, %r
  %sg = fsub float %g, %g
  %sb = fsub float %b, %b
  %o0 = fcmp oeq float %sr, 0.0
  %o1 = fcmp oeq float %sg, 0.0
  %o2 = fcmp oeq float %sb, 0.0
  %o01 = and i1 %o0, %o1
  %ok = and i1 %o01, %o2
  br i1 %ok, label %accum, label %done
accum:
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %cur = load %struct.Vec3f, ptr %dst_rgb, align 4
  %nr = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %cur, %struct.Vec3f %rgb)
  store %struct.Vec3f %nr, ptr %dst_rgb, align 4
  br label %done
done:
  ret void
}

; NaN/Inf-safe 1D grid coordinate mapping with exact in-range flag (D3-H17)
define internal i32 @sppm_safe_grid_coord(float %rel, float %diag, i32 %res, ptr writeonly captures(none) %out_ok) nounwind alwaysinline {
entry:
  %res_ok = icmp sgt i32 %res, 0
  %d_ok = fcmp ogt float %diag, 0.0
  %ok0 = and i1 %res_ok, %d_ok
  br i1 %ok0, label %comp, label %bad
comp:
  %resf = sitofp i32 %res to float
  %o0 = fdiv float %rel, %diag
  %s0 = fmul contract nsz float %o0, %resf
  %fl = call float @llvm.floor.f32(float %s0)
  %sfl = fsub float %fl, %fl
  %fin = fcmp oeq float %sfl, 0.0
  br i1 %fin, label %chk_rng, label %bad
chk_rng:
  %rm1 = sub nsw i32 %res, 1
  %lt0 = fcmp olt float %fl, 0.0
  br i1 %lt0, label %ret_lo, label %chk_hi
chk_hi:
  %ge_r = fcmp oge float %fl, %resf
  br i1 %ge_r, label %ret_hi, label %conv
conv:
  %iv = fptosi float %fl to i32
  %c0 = icmp slt i32 %iv, 0
  %iv1 = select i1 %c0, i32 0, i32 %iv
  %c1 = icmp sgt i32 %iv1, %rm1
  %iv2 = select i1 %c1, i32 %rm1, i32 %iv1
  store i32 1, ptr %out_ok, align 4
  ret i32 %iv2
ret_lo:
  store i32 0, ptr %out_ok, align 4
  ret i32 0
ret_hi:
  store i32 0, ptr %out_ok, align 4
  ret i32 %rm1
bad:
  store i32 0, ptr %out_ok, align 4
  ret i32 0
}

define internal i32 @sppm_to_grid(%struct.Vec3f %p, %struct.Bounds3f %bounds, ptr readonly captures(none) %grid_res, ptr writeonly captures(none) %out_ix, ptr writeonly captures(none) %out_iy, ptr writeonly captures(none) %out_iz) nounwind alwaysinline {
entry:
  %okx_a = alloca i32, align 4
  %oky_a = alloca i32, align 4
  %okz_a = alloca i32, align 4
  %mn = extractvalue %struct.Bounds3f %bounds, 0
  %mx = extractvalue %struct.Bounds3f %bounds, 1
  %diag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx, %struct.Vec3f %mn)
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p, %struct.Vec3f %mn)

  %rx = extractvalue %struct.Vec3f %rel, 0
  %ry = extractvalue %struct.Vec3f %rel, 1
  %rz = extractvalue %struct.Vec3f %rel, 2
  %dx = extractvalue %struct.Vec3f %diag, 0
  %dy = extractvalue %struct.Vec3f %diag, 1
  %dz = extractvalue %struct.Vec3f %diag, 2

  %gr0 = load i32, ptr %grid_res, align 4
  %gr1p = getelementptr inbounds i32, ptr %grid_res, i64 1
  %gr2p = getelementptr inbounds i32, ptr %grid_res, i64 2
  %gr1 = load i32, ptr %gr1p, align 4
  %gr2 = load i32, ptr %gr2p, align 4

  %ix = call i32 @sppm_safe_grid_coord(float %rx, float %dx, i32 %gr0, ptr %okx_a)
  %iy = call i32 @sppm_safe_grid_coord(float %ry, float %dy, i32 %gr1, ptr %oky_a)
  %iz = call i32 @sppm_safe_grid_coord(float %rz, float %dz, i32 %gr2, ptr %okz_a)
  %okx = load i32, ptr %okx_a, align 4
  %oky = load i32, ptr %oky_a, align 4
  %okz = load i32, ptr %okz_a, align 4

  store i32 %ix, ptr %out_ix, align 4
  store i32 %iy, ptr %out_iy, align 4
  store i32 %iz, ptr %out_iz, align 4
  %ok01 = and i32 %okx, %oky
  %r = and i32 %ok01, %okz
  ret i32 %r
}

define internal i32 @sppm_grid_hash(i32 %ix, i32 %iy, i32 %iz, i32 %hash_mask) nounwind memory(none) alwaysinline {
entry:
  %hx = mul i32 %ix, 73856093
  %hy = mul i32 %iy, 19349663
  %hz = mul i32 %iz, 83492791
  %h0 = xor i32 %hx, %hy
  %h1 = xor i32 %h0, %hz
  %h1s = lshr i32 %h1, 16
  %h2 = xor i32 %h1, %h1s
  %r = and i32 %h2, %hash_mask
  ret i32 %r
}

; Power-of-2 hash table size in [1024, 134217728] (replaces prime urem with single and mask)
define internal i32 @next_pow2(i32 %n_in) nounwind memory(none) alwaysinline {
entry:
  %lt = icmp slt i32 %n_in, 1024
  %n0 = select i1 %lt, i32 1024, i32 %n_in
  %gt = icmp sgt i32 %n0, 134217728
  %n1 = select i1 %gt, i32 134217728, i32 %n0
  %nm1 = sub nuw nsw i32 %n1, 1
  %lz = call i32 @llvm.ctlz.i32(i32 %nm1, i1 true)
  %sh = sub nuw nsw i32 32, %lz
  %p2 = shl i32 1, %sh
  ret i32 %p2
}

; Shifted Halton sample in [0, 1) for SPPM photon shooting (1000 primes, D3-H1)
define internal float @sppm_halton_sample(i32 %dim, i64 %idx, i32 %seed) nounwind memory(read) alwaysinline {
entry:
  %b = urem i32 %dim, 1000
  %ri = call float @pbrt_radical_inverse(i32 %b, i64 %idx)
  %d64 = zext i32 %dim to i64
  %s64 = zext i32 %seed to i64
  %h = call i64 @lml_hash_u64(i64 %d64, i64 %s64)
  %h24 = and i64 %h, 16777215
  %hf = uitofp i64 %h24 to float
  %sh = fmul contract nsz float %hf, 0x3E70000000000000 ; 2^-24
  %v0 = fadd contract nsz float %ri, %sh
  %ge1 = fcmp oge float %v0, 1.0
  %v1 = fsub contract nsz float %v0, 1.0
  %v2 = select i1 %ge1, float %v1, float %v0
  %lt_m = fcmp olt float %v2, 0x3FEFFFFFE0000000
  %v3 = select i1 %lt_m, float %v2, float 0x3FEFFFFFE0000000
  ret float %v3
}

; ============================================================================
; 1. SPPM Camera Pass: Direct Lighting (SampleLd) + Visible Point Generation
; ============================================================================

define internal <4 x float> @sppm_sample_ld(ptr noalias readonly captures(none) %sc, ptr noalias readonly captures(none) %si, <4 x float> %lams, ptr noalias captures(none) %samp, i32 %has_iface) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %stmax_a = alloca float, align 4
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22

  %n_lights = load i32, ptr %nlights_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %nol0 = icmp sle i32 %n_lights, 0
  %nol1 = icmp eq ptr %lights, null
  %nol = or i1 %nol0, %nol1
  br i1 %nol, label %ret0, label %samp_l
ret0:
  ret <4 x float> zeroinitializer

samp_l:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id = load i32, ptr %si_mat_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %mok0 = icmp sge i32 %mat_id, 0
  %mok1 = icmp slt i32 %mat_id, %n_mats
  %mok2 = icmp ne ptr %mats, null
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %samp_l_go, label %ret0

samp_l_go:
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %lsamp, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, float %u_ls, ptr %p_l_a)
  %p_l = load float, ptr %p_l_a, align 4
  %ok0 = icmp sge i32 %lid, 0
  %ok0b = icmp slt i32 %lid, %n_lights
  %ok1 = fcmp ogt float %p_l, 0.0
  %ok0a = and i1 %ok0, %ok0b
  %ok_ls = and i1 %ok0a, %ok1
  br i1 %ok_ls, label %eval_li, label %ret0

eval_li:
  %meshes = load ptr, ptr %meshes_p, align 8
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %lt_k = load i32, ptr %lt, align 4
  %lt_is_a = icmp eq i32 %lt_k, 3
  br i1 %lt_is_a, label %eval_li_ult, label %eval_li_go
eval_li_ult:
  %u_lt_a = call float @pbrt_sampler_get_1d(ptr %samp)
  br label %eval_li_go
eval_li_go:
  %u_lt = phi float [ 0.0, %eval_li ], [ %u_lt_a, %eval_li_ult ]
  %ls = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, i32 1)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_delta = extractvalue %struct.LightLiSample %ls, 4
  %ls_v = extractvalue %struct.LightLiSample %ls, 5
  %v_ok = icmp ne i32 %ls_v, 0
  %p_ok = fcmp ogt float %ls_pdf, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %nlblk = icmp eq i32 %lblk, 0
  %g0 = and i1 %v_ok, %p_ok
  %good = and i1 %g0, %nlblk
  br i1 %good, label %eval_f, label %ret0

eval_f:
  %textures = load ptr, ptr %texs_p, align 8
  %f = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0)
  %cos_n = call float @pbrt_vec3_abs_dot(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcos = call <4 x float> @splat4(float %cos_n)
  %fcos = fmul <4 x float> %f, %vcos
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %nfblk = icmp eq i32 %fblk, 0
  br i1 %nfblk, label %chk_vis, label %ret0

chk_vis:
  %sray = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %ls_pl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %no_if = icmp eq i32 %has_iface, 0
  br i1 %no_if, label %chk_vis_bvh, label %chk_vis_if
chk_vis_bvh:
  %occ_b = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax)
  br label %chk_vis_join
chk_vis_if:
  %occ_i = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, i32 %has_iface)
  br label %chk_vis_join
chk_vis_join:
  %occ = phi i32 [ %occ_b, %chk_vis_bvh ], [ %occ_i, %chk_vis_if ]
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %accum, label %ret0

accum:
  %p_light = fmul float %p_l, %ls_pdf
  %is_dl = icmp ne i32 %ls_delta, 0
  br i1 %is_dl, label %fin, label %mis
mis:
  %bpdf = call float @pbrt_bsdf_pdf_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams)
  %w_m = call float @power_heuristic(float %p_light, float %bpdf)
  br label %fin
fin:
  %w = phi float [ 1.0, %accum ], [ %w_m, %mis ]
  %sc_f = fdiv float %w, %p_light
  %vsc = call <4 x float> @splat4(float %sc_f)
  %t0 = fmul <4 x float> %fcos, %ls_L
  %res = fmul <4 x float> %t0, %vsc
  ret <4 x float> %res
}

define internal void @sppm_camera_worker(i32 %tx0, i32 %ty0, i32 %tx1, i32 %ty1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %fw_a = alloca float, align 4

  %sc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 0
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %bx0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 6
  %by0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 7
  %cw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 8
  %it_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 10
  %md_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 11
  %swl_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 16
  %hi_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 18
  %rr_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23, i64 0
  %rg_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23, i64 1
  %rb_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23, i64 2

  %sc = load ptr, ptr %sc_p, align 8
  %pixels = load ptr, ptr %pix_p, align 8
  %bx0 = load i32, ptr %bx0_p, align 4
  %by0 = load i32, ptr %by0_p, align 4
  %cw = load i32, ptr %cw_p, align 4
  %iter = load i32, ptr %it_p, align 4
  %max_depth = load i32, ptr %md_p, align 4
  %pass_swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %has_iface = load i32, ptr %hi_p, align 4
  %row_r = load <4 x float>, ptr %rr_p, align 16
  %row_g = load <4 x float>, ptr %rg_p, align 16
  %row_b = load <4 x float>, ptr %rb_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %pass_swl, 0

  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %texs_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %inf_ids_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4

  call void @pbrt_sampler_init(ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  %cw64 = sext i32 %cw to i64
  br label %y_loop

y_loop:
  %py = phi i32 [ %ty0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %ty1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  %fy0 = fadd contract nsz float %pyf, 0.5
  %ly = sub nsw i32 %py, %by0
  %ly64 = sext i32 %ly to i64
  %row = mul nsw i64 %ly64, %cw64
  br label %x_loop

x_loop:
  %px = phi i32 [ %tx0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %tx1
  br i1 %xdone, label %y_next, label %pix_start

pix_start:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %iter, i32 0)
  %u_flt = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %foff = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_flt, ptr %fw_a)
  %fw = load float, ptr %fw_a, align 4
  %pxf = sitofp i32 %px to float
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd contract nsz float %pxf, 0.5
  %fx = fadd contract nsz float %fx0, %ox
  %fy = fadd contract nsz float %fy0, %oy
  %pf0 = insertvalue %struct.Vec2f undef, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray0 = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time)
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %beta0 = call <4 x float> @splat4(float 1.0)

  %lx = sub nsw i32 %px, %bx0
  %lx64 = sext i32 %lx to i64
  %pidx = add nsw i64 %row, %lx64
  %pix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %pidx
  %pix_ld = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 1
  %pix_ws = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 12
  %ws_old = load float, ptr %pix_ws, align 4
  %ws_new = fadd float %ws_old, %fw
  store float %ws_new, ptr %pix_ws, align 4
  %rd0_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd0_z = fcmp ule float %rd0_lsq, 0.0
  br i1 %rd0_z, label %x_next, label %bounce

bounce:
  %depth = phi i32 [ 0, %pix_start ], [ %depth_next, %next_b ], [ %depth, %iface_pass ]
  %null_cnt = phi i32 [ 0, %pix_start ], [ 0, %next_b ], [ %null_cnt1, %iface_pass ]
  %beta = phi <4 x float> [ %beta0, %pix_start ], [ %beta_next, %next_b ], [ %beta, %iface_pass ]
  %eta_sc = phi float [ 1.0, %pix_start ], [ %eta_sc_next, %next_b ], [ %eta_sc, %iface_pass ]
  %spec_b = phi i32 [ 1, %pix_start ], [ %spec_b_next, %next_b ], [ %spec_b, %iface_pass ]
  %have_vp = phi i32 [ 0, %pix_start ], [ %have_vp_next, %next_b ], [ %have_vp, %iface_pass ]
  %prev_pdf = phi float [ 0.0, %pix_start ], [ %prev_pdf_next, %next_b ], [ %prev_pdf, %iface_pass ]
  %prev_p = phi %struct.Vec3f [ %ro0, %pix_start ], [ %si_p, %next_b ], [ %prev_p, %iface_pass ]
  %prev_n = phi %struct.Vec3f [ zeroinitializer, %pix_start ], [ %si_ns, %next_b ], [ %prev_n, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %pix_start ], [ %nro, %next_b ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %pix_start ], [ %nrd, %next_b ], [ %rd, %iface_pass ]

  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %hi0 = icmp sgt i32 %n_inf, 0
  %hi1 = icmp ne ptr %inf_ids, null
  %hi2 = icmp ne ptr %lights, null
  %hi01 = and i1 %hi0, %hi1
  %has_inf = and i1 %hi01, %hi2
  br i1 %has_inf, label %inf_loop, label %x_next
inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ zeroinitializer, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %inf_done, label %inf_step
inf_step:
  %ii64 = sext i32 %ii to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ok0 = icmp sge i32 %ilid, 0
  %il_ok1 = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ok0, %il_ok1
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %il64 = sext i32 %ilid to i64
  %ilt = getelementptr %struct.PbrtLight, ptr %lights, i64 %il64
  %Le_i = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %iblk = call i32 @pbrt_spec_is_black(<4 x float> %Le_i)
  %is_iblk = icmp ne i32 %iblk, 0
  br i1 %is_iblk, label %inf_next, label %inf_w
inf_w:
  %d0_i = icmp eq i32 %depth, 0
  %sp_i = icmp ne i32 %spec_b, 0
  %no_mis_i = or i1 %d0_i, %sp_i
  br i1 %no_mis_i, label %inf_add, label %inf_mis
inf_mis:
  %pl_i = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %ilid)
  %lpdf_i = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1)
  %pdfl_i = fmul float %pl_i, %lpdf_i
  %w_i = call float @power_heuristic(float %prev_pdf, float %pdfl_i)
  br label %inf_add
inf_add:
  %wi_f = phi float [ 1.0, %inf_w ], [ %w_i, %inf_mis ]
  %vwi = call <4 x float> @splat4(float %wi_f)
  %ci0 = fmul <4 x float> %beta, %Le_i
  %ci = fmul <4 x float> %ci0, %vwi
  %L_ia = fadd <4 x float> %L_inf, %ci
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf, %inf_eval ], [ %L_ia, %inf_add ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop
inf_done:
  call void @add_rgb_weighted(ptr %pix_ld, <4 x float> %L_inf, float %fw, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b)
  br label %x_next

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %al_id = load i32, ptr %si_al_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  ; D3-H8: Bounds-check mat_id before indexing mats
  %cm_ok0 = icmp sge i32 %mat_id0, 0
  %cm_ok1 = icmp slt i32 %mat_id0, %n_mats
  %cm_ok2 = icmp ne ptr %mats, null
  %cm_ok01 = and i1 %cm_ok0, %cm_ok1
  %cm_ok_init = and i1 %cm_ok01, %cm_ok2
  br i1 %cm_ok_init, label %chk_iface, label %eval_emit

chk_iface:
  ; Resolve MixMaterial (kind == 9) & skip Interface material
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix_c = icmp eq i32 %mk0, 9
  br i1 %is_mix_c, label %cam_res_mix, label %cam_after_mix
cam_res_mix:
  %mid_crm = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si)
  %crm_ok0 = icmp sge i32 %mid_crm, 0
  %crm_ok1 = icmp slt i32 %mid_crm, %n_mats
  %crm_ok = and i1 %crm_ok0, %crm_ok1
  br i1 %crm_ok, label %cam_res_mix_ok, label %eval_emit
cam_res_mix_ok:
  %m64_crm = sext i32 %mid_crm to i64
  %mp_crm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_crm
  %mk_crm = load i32, ptr %mp_crm, align 4
  br label %cam_after_mix
cam_after_mix:
  %mat_id_c = phi i32 [ %mat_id0, %chk_iface ], [ %mid_crm, %cam_res_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_iface ], [ %mk_crm, %cam_res_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  %can_null = icmp slt i32 %null_cnt, 64
  %do_iface = and i1 %is_iface, %can_null
  br i1 %do_iface, label %iface_pass, label %eval_emit

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add i32 %null_cnt, 1
  br label %bounce

eval_emit:
  %mat_id = phi i32 [ %mat_id0, %on_hit ], [ %mid_crm, %cam_res_mix ], [ %mat_id_c, %cam_after_mix ]
  %cm_ok = phi i1 [ false, %on_hit ], [ false, %cam_res_mix ], [ true, %cam_after_mix ]
  %hal0 = icmp sge i32 %al_id, 0
  %hal1 = icmp slt i32 %al_id, %n_lights
  %hal2 = icmp ne ptr %lights, null
  %hal01 = and i1 %hal0, %hal1
  %has_al = and i1 %hal01, %hal2
  br i1 %has_al, label %emit_al, label %chk_term
emit_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_a = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ablk = call i32 @pbrt_spec_is_black(<4 x float> %Le_a)
  %is_ablk = icmp ne i32 %ablk, 0
  br i1 %is_ablk, label %chk_term, label %al_w
al_w:
  %d0_a = icmp eq i32 %depth, 0
  %sp_a = icmp ne i32 %spec_b, 0
  %no_mis_a = or i1 %d0_a, %sp_a
  br i1 %no_mis_a, label %al_add, label %al_mis
al_mis:
  %pl_a = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %al_id)
  %lpdf_a = call float @pbrt_light_pdf_li(ptr %alt, %struct.Vec3f %prev_p, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, i32 1)
  %pdfl_a = fmul float %pl_a, %lpdf_a
  %w_a = call float @power_heuristic(float %prev_pdf, float %pdfl_a)
  br label %al_add
al_add:
  %wa_f = phi float [ 1.0, %al_w ], [ %w_a, %al_mis ]
  %vwa = call <4 x float> @splat4(float %wa_f)
  %ca0 = fmul <4 x float> %beta, %Le_a
  %ca = fmul <4 x float> %ca0, %vwa
  call void @add_rgb_weighted(ptr %pix_ld, <4 x float> %ca, float %fw, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b)
  br label %chk_term

chk_term:
  %hit_max = icmp sge i32 %depth, %max_depth
  %got_vp = icmp ne i32 %have_vp, 0
  %cm_bad = xor i1 %cm_ok, true
  %stop0 = or i1 %hit_max, %got_vp
  %stop = or i1 %stop0, %cm_bad
  br i1 %stop, label %x_next, label %do_direct

do_direct:
  ; Inline bump-map guard + material classification fast path
  %m64_d = sext i32 %mat_id to i64
  %mp_d = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64_d
  %mk_d = load i32, ptr %mp_d, align 4
  %f17_dp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_d, i64 0, i32 17
  %f17_d = load i32, ptr %f17_dp, align 4
  %hb_dm = and i32 %f17_d, -16
  %hb_d0 = icmp ne i32 %hb_dm, 0
  %hb_d = call i1 @llvm.expect.i1(i1 %hb_d0, i1 false)
  br i1 %hb_d, label %do_cam_bump, label %after_cam_bump
do_cam_bump:
  call void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si)
  br label %after_cam_bump
after_cam_bump:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %depth_next = add nsw i32 %depth, 1
  %mcls = call i32 @sppm_mat_class_fast(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %mk_d)
  %not_delta = icmp ne i32 %mcls, 0
  br i1 %not_delta, label %eval_ld, label %chk_vp

eval_ld:
  %Ld = call <4 x float> @sppm_sample_ld(ptr %sc, ptr %si, <4 x float> %lams, ptr %samp, i32 %has_iface)
  %bLd = fmul contract nsz <4 x float> %beta, %Ld
  call void @add_rgb_weighted(ptr %pix_ld, <4 x float> %bLd, float %fw, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b)
  br label %chk_vp

chk_vp:
  %is_diff = icmp eq i32 %mcls, 2
  %is_gl = icmp eq i32 %mcls, 1
  %at_max = icmp eq i32 %depth_next, %max_depth
  %gl_end = and i1 %is_gl, %at_max
  %make_vp = or i1 %is_diff, %gl_end
  br i1 %make_vp, label %set_vp, label %sample_bsdf

set_vp:
  %vp4 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 4
  %vp5 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 5
  %vp6 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 6
  %vp7 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 7
  %vp8 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 8
  %vp9 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 9
  %vp10 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 10
  %vp11 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 11
  %vp13 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 13
  store i32 1, ptr %vp4, align 4
  store %struct.Vec3f %si_p, ptr %vp5, align 4
  store %struct.Vec3f %si_wo, ptr %vp6, align 4
  store %struct.Vec3f %si_ns, ptr %vp7, align 4
  store %struct.Vec3f %si_dp, ptr %vp8, align 4
  store %struct.Vec2f %si_uv, ptr %vp9, align 4
  store i32 %mat_id, ptr %vp10, align 4
  store i32 %si_tri, ptr %vp13, align 4
  %vfw = call <4 x float> @splat4(float %fw)
  %beta_vp = fmul contract nsz <4 x float> %beta, %vfw
  store <4 x float> %beta_vp, ptr %vp11, align 16
  br label %sample_bsdf

sample_bsdf:
  %have_vp_next = phi i32 [ %have_vp, %chk_vp ], [ 1, %set_vp ]
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %bs_eta = extractvalue %struct.BSDFSample %bs, 4
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf
  br i1 %bs_g, label %upd_cam, label %x_next

upd_cam:
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %fac = fdiv float %cos_b, %bs_pdf
  %vfac = call <4 x float> @splat4(float %fac)
  %b0 = fmul <4 x float> %beta, %bs_f
  %beta_up = fmul <4 x float> %b0, %vfac

  %sp_bit = and i32 %bs_fl, 4
  %is_sp = icmp ne i32 %sp_bit, 0
  %spec_b_next = zext i1 %is_sp to i32

  %tr_bit = and i32 %bs_fl, 2
  %is_tr = icmp ne i32 %tr_bit, 0
  %e2 = fmul float %bs_eta, %bs_eta
  %es_tr = fmul float %eta_sc, %e2
  %eta_sc_next = select i1 %is_tr, float %es_tr, float %eta_sc

  %prop_bit = and i32 %bs_fl, 8
  %is_prop = icmp ne i32 %prop_bit, 0
  br i1 %is_prop, label %recomp_p, label %after_p
recomp_p:
  %pp_c = call float @pbrt_bsdf_pdf_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams)
  br label %after_p
after_p:
  %prev_pdf_next = phi float [ %bs_pdf, %upd_cam ], [ %pp_c, %recomp_p ]

  ; Russian Roulette
  %ves = call <4 x float> @splat4(float %eta_sc_next)
  %rrb = fmul <4 x float> %beta_up, %ves
  %mrr = call float @spec4_max(<4 x float> %rrb)
  %do_rr = fcmp olt float %mrr, 1.0
  br i1 %do_rr, label %rr_step, label %next_b
rr_step:
  %q0 = fsub contract nsz float 1.0, %mrr
  %q_gt = fcmp ogt float %q0, 0x3FA99999A0000000
  %q = select i1 %q_gt, float %q0, float 0x3FA99999A0000000 ; max(0.05, 1 - mrr)
  %urr = call float @pbrt_sampler_get_1d(ptr %samp)
  %kill = fcmp ult float %urr, %q
  br i1 %kill, label %x_next, label %rr_surv
rr_surv:
  %omq = fsub float 1.0, %q
  %omq_b = fcmp ule float %omq, 0.0
  br i1 %omq_b, label %x_next, label %rr_surv_ok
rr_surv_ok:
  %iomq = fdiv float 1.0, %omq
  %viomq = call <4 x float> @splat4(float %iomq)
  %beta_rr = fmul <4 x float> %beta_up, %viomq
  br label %next_b

next_b:
  %beta_next = phi <4 x float> [ %beta_up, %after_p ], [ %beta_rr, %rr_surv_ok ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  br label %bounce

x_next:
  %px1 = add i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add i32 %py, 1
  br label %y_loop
done:
  ret void
}

; ============================================================================
; 2. Spatial Hash Grid Insertion Worker (Lock-free Atomic Lists + Thread Arenas)
; ============================================================================

define internal void @sppm_grid_insert_worker(i32 %tx0, i32 %ty0, i32 %tx1, i32 %ty1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %min_x = alloca i32, align 4
  %min_y = alloca i32, align 4
  %min_z = alloca i32, align 4
  %max_x = alloca i32, align 4
  %max_y = alloca i32, align 4
  %max_z = alloca i32, align 4

  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %grid_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 3
  %ar_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 4
  %na_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 5
  %bx0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 6
  %by0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 7
  %cw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 8
  %hm_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 13
  %gb_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 14
  %gr_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 15

  %pixels = load ptr, ptr %pix_p, align 8
  %grid = load ptr, ptr %grid_p, align 8
  %arenas = load ptr, ptr %ar_p, align 8
  %n_ar = load i32, ptr %na_p, align 4
  %bx0 = load i32, ptr %bx0_p, align 4
  %by0 = load i32, ptr %by0_p, align 4
  %cw = load i32, ptr %cw_p, align 4
  %hash_mask = load i32, ptr %hm_p, align 4
  %gbounds = load %struct.Bounds3f, ptr %gb_p, align 4

  %tid_ok = icmp sge i32 %tid, 0
  %tid_lt = icmp slt i32 %tid, %n_ar
  %t_in = and i1 %tid_ok, %tid_lt
  %t_eff = select i1 %t_in, i32 %tid, i32 0
  %t64 = sext i32 %t_eff to i64
  %my_arena = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %t64
  %cw64 = sext i32 %cw to i64
  br label %y_loop

y_loop:
  %py = phi i32 [ %ty0, %entry ], [ %py1, %y_next ]
  %yd = icmp sge i32 %py, %ty1
  br i1 %yd, label %done, label %y_prep

y_prep:
  %ly = sub nsw i32 %py, %by0
  %ly64 = sext i32 %ly to i64
  %row = mul nsw i64 %ly64, %cw64
  br label %x_loop

x_loop:
  %px = phi i32 [ %tx0, %y_prep ], [ %px1, %x_next ]
  %xd = icmp sge i32 %px, %tx1
  br i1 %xd, label %y_next, label %p_chk

p_chk:
  %lx = sub nsw i32 %px, %bx0
  %lx64 = sext i32 %lx to i64
  %pidx = add nsw i64 %row, %lx64
  %pidx32 = trunc i64 %pidx to i32
  %pix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %pidx
  %vp_vp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 4
  %vp_v = load i32, ptr %vp_vp, align 4
  %has_vp = icmp ne i32 %vp_v, 0
  br i1 %has_vp, label %insert_vp, label %x_next

insert_vp:
  %rp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 0
  %pp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 5
  %r = load float, ptr %rp, align 4
  %vp_p = load %struct.Vec3f, ptr %pp, align 4
  %rv = call %struct.Vec3f @pbrt_vec3_make(float %r, float %r, float %r)
  %pmin_w = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %vp_p, %struct.Vec3f %rv)
  %pmax_w = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vp_p, %struct.Vec3f %rv)
  %ok_mn = call i32 @sppm_to_grid(%struct.Vec3f %pmin_w, %struct.Bounds3f %gbounds, ptr %gr_p, ptr %min_x, ptr %min_y, ptr %min_z)
  %ok_mx = call i32 @sppm_to_grid(%struct.Vec3f %pmax_w, %struct.Bounds3f %gbounds, ptr %gr_p, ptr %max_x, ptr %max_y, ptr %max_z)
  %xlo = load i32, ptr %min_x, align 4
  %ylo = load i32, ptr %min_y, align 4
  %zlo = load i32, ptr %min_z, align 4
  %xhi = load i32, ptr %max_x, align 4
  %yhi = load i32, ptr %max_y, align 4
  %zhi = load i32, ptr %max_z, align 4
  br label %gz_loop

gz_loop:
  %gz = phi i32 [ %zlo, %insert_vp ], [ %gz1, %gz_next ]
  %gzd = icmp sgt i32 %gz, %zhi
  br i1 %gzd, label %x_next, label %gy_loop
gy_loop:
  %gy = phi i32 [ %ylo, %gz_loop ], [ %gy1, %gy_next ]
  %gyd = icmp sgt i32 %gy, %yhi
  br i1 %gyd, label %gz_next, label %gx_loop
gx_loop:
  %gx = phi i32 [ %xlo, %gy_loop ], [ %gx1, %gx_step_done ]
  %gxd = icmp sgt i32 %gx, %xhi
  br i1 %gxd, label %gy_next, label %gx_step
gx_step:
  %h = call i32 @sppm_grid_hash(i32 %gx, i32 %gy, i32 %gz, i32 %hash_mask)
  %h64 = zext i32 %h to i64
  %head_p = getelementptr inbounds ptr, ptr %grid, i64 %h64
  %node = call ptr @lml_arena_alloc(ptr %my_arena, i64 24, i64 8)
  %n_null = icmp eq ptr %node, null
  br i1 %n_null, label %gx_step_done, label %gx_link
gx_link:
  %n0 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 0
  %n1 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 1
  %n2 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 2
  %n3 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 3
  %n4 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 4
  store i32 %pidx32, ptr %n1, align 4
  store i32 %gx, ptr %n2, align 4
  store i32 %gy, ptr %n3, align 4
  store i32 %gz, ptr %n4, align 4
  %old0 = load atomic ptr, ptr %head_p monotonic, align 8
  br label %cas_loop
cas_loop:
  %old = phi ptr [ %old0, %gx_link ], [ %cur, %cas_loop ]
  store ptr %old, ptr %n0, align 8
  %cr = cmpxchg ptr %head_p, ptr %old, ptr %node release monotonic, align 8
  %cur = extractvalue { ptr, i1 } %cr, 0
  %ok_c = extractvalue { ptr, i1 } %cr, 1
  br i1 %ok_c, label %gx_step_done, label %cas_loop
gx_step_done:
  %gx1 = add nsw i32 %gx, 1
  br label %gx_loop
gy_next:
  %gy1 = add nsw i32 %gy, 1
  br label %gy_loop
gz_next:
  %gz1 = add nsw i32 %gz, 1
  br label %gz_loop

x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop
done:
  ret void
}

; ============================================================================
; 3. SPPM Parallel Photon Shooting Pass
; ============================================================================

define internal void @sppm_photon_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %les = alloca %struct.LightLeSample, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  %gx_a = alloca i32, align 4
  %gy_a = alloca i32, align 4
  %gz_a = alloca i32, align 4

  %sc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 0
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %sls_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 2
  %grid_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 3
  %it_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 10
  %md_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 11
  %ppi_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 12
  %hm_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 13
  %gb_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 14
  %gr_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 15
  %swl_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 16
  %sd_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 17
  %acc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 19
  %rr_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23, i64 0
  %rg_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23, i64 1
  %rb_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23, i64 2

  %sc = load ptr, ptr %sc_p, align 8
  %pixels = load ptr, ptr %pix_p, align 8
  %shoot_ls = load ptr, ptr %sls_p, align 8
  %grid = load ptr, ptr %grid_p, align 8
  %iter = load i32, ptr %it_p, align 4
  %max_depth = load i32, ptr %md_p, align 4
  %ppi = load i64, ptr %ppi_p, align 8
  %hash_mask = load i32, ptr %hm_p, align 4
  %gbounds = load %struct.Bounds3f, ptr %gb_p, align 4
  %pass_swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %seed = load i32, ptr %sd_p, align 4
  %accs = load ptr, ptr %acc_p, align 8
  %row_r = load <4 x float>, ptr %rr_p, align 16
  %row_g = load <4 x float>, ptr %rg_p, align 16
  %row_b = load <4 x float>, ptr %rb_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %pass_swl, 0

  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4
  %it64 = sext i32 %iter to i64
  %hbase = mul i64 %it64, %ppi
  %l_null = icmp eq ptr %lights, null
  br i1 %l_null, label %done, label %ph_loop

ph_loop:
  %pi = phi i64 [ %start, %entry ], [ %pi1, %ph_next ]
  %pdone = icmp sge i64 %pi, %end
  br i1 %pdone, label %done, label %ph_start

ph_start:
  %hidx0 = add i64 %hbase, %pi
  %hidx = add i64 %hidx0, 1
  %ul = call float @sppm_halton_sample(i32 0, i64 %hidx, i32 %seed)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %shoot_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %ul, ptr %p_l_a)
  %p_l = load float, ptr %p_l_a, align 4
  %lok0 = icmp sge i32 %lid, 0
  %lok0b = icmp slt i32 %lid, %n_lights
  %lok1 = fcmp ogt float %p_l, 0.0
  %lok0a = and i1 %lok0, %lok0b
  %lok = and i1 %lok0a, %lok1
  br i1 %lok, label %ph_le, label %ph_next

ph_le:
  %u0x = call float @sppm_halton_sample(i32 1, i64 %hidx, i32 %seed)
  %u0y = call float @sppm_halton_sample(i32 2, i64 %hidx, i32 %seed)
  %u1x = call float @sppm_halton_sample(i32 3, i64 %hidx, i32 %seed)
  %u1y = call float @sppm_halton_sample(i32 4, i64 %hidx, i32 %seed)
  %utri = call float @sppm_halton_sample(i32 5, i64 %hidx, i32 %seed)
  %ul0_0 = insertvalue %struct.Vec2f undef, float %u0x, 0
  %ul0 = insertvalue %struct.Vec2f %ul0_0, float %u0y, 1
  %ul1_0 = insertvalue %struct.Vec2f undef, float %u1x, 0
  %ul1 = insertvalue %struct.Vec2f %ul1_0, float %u1y, 1

  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ok_le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f %ul0, %struct.Vec2f %ul1, float %utri, <4 x float> %lams, ptr %les)
  %leb = icmp ne i32 %ok_le, 0
  br i1 %leb, label %ph_init_ray, label %ph_next

ph_init_ray:
  %le_L = load <4 x float>, ptr %les, align 16
  %le_p_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 1
  %le_d_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 2
  %le_n_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 3
  %le_pp_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  %le_pd_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 5
  %le_hn_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 6
  %le_p = load %struct.Vec3f, ptr %le_p_p, align 4
  %le_d = load %struct.Vec3f, ptr %le_d_p, align 4
  %le_n = load %struct.Vec3f, ptr %le_n_p, align 4
  %le_pp = load float, ptr %le_pp_p, align 4
  %le_pd = load float, ptr %le_pd_p, align 4
  %le_hn = load i32, ptr %le_hn_p, align 4

  %pp_pos = fcmp ogt float %le_pp, 0.0
  %pd_pos = fcmp ogt float %le_pd, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %le_L)
  %nlblk = icmp eq i32 %lblk, 0
  %g0 = and i1 %pp_pos, %pd_pos
  %good = and i1 %g0, %nlblk
  br i1 %good, label %ph_prep, label %ph_next

ph_prep:
  %has_n = icmp ne i32 %le_hn, 0
  br i1 %has_n, label %ph_area_o, label %ph_std_o
ph_area_o:
  %acos_a = call float @pbrt_vec3_abs_dot(%struct.Vec3f %le_n, %struct.Vec3f %le_d)
  %px = extractvalue %struct.Vec3f %le_p, 0
  %py = extractvalue %struct.Vec3f %le_p, 1
  %pz = extractvalue %struct.Vec3f %le_p, 2
  %ax = call float @llvm.fabs.f32(float %px)
  %ay = call float @llvm.fabs.f32(float %py)
  %az = call float @llvm.fabs.f32(float %pz)
  %ex0 = fadd float %ax, 1.0
  %ey0 = fadd float %ay, 1.0
  %ez0 = fadd float %az, 1.0
  %ex = fmul float %ex0, 0x3F1A36E2E0000000
  %ey = fmul float %ey0, 0x3F1A36E2E0000000
  %ez = fmul float %ez0, 0x3F1A36E2E0000000
  %pe = call %struct.Vec3f @pbrt_vec3_make(float %ex, float %ey, float %ez)
  %ro_a = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %pe, %struct.Vec3f %le_n, %struct.Vec3f %le_d)
  br label %ph_beta
ph_std_o:
  br label %ph_beta
ph_beta:
  %acos = phi float [ %acos_a, %ph_area_o ], [ 1.0, %ph_std_o ]
  %ro0 = phi %struct.Vec3f [ %ro_a, %ph_area_o ], [ %le_p, %ph_std_o ]
  %den0 = fmul float %p_l, %le_pp
  %den = fmul float %den0, %le_pd
  %bsc = fdiv float %acos, %den
  %vbsc = call <4 x float> @splat4(float %bsc)
  %beta0 = fmul <4 x float> %le_L, %vbsc
  br label %b_loop

b_loop:
  %depth = phi i32 [ 0, %ph_beta ], [ %depth1, %b_step ], [ %depth, %iface_pass ]
  %hdim = phi i32 [ 6, %ph_beta ], [ %hdim_next, %b_step ], [ %hdim, %iface_pass ]
  %null_cnt = phi i32 [ 0, %ph_beta ], [ 0, %b_step ], [ %null_cnt1, %iface_pass ]
  %beta = phi <4 x float> [ %beta0, %ph_beta ], [ %beta_next, %b_step ], [ %beta, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %ph_beta ], [ %nro, %b_step ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %le_d, %ph_beta ], [ %nrd, %b_step ], [ %rd, %iface_pass ]

  %bdone = icmp sge i32 %depth, %max_depth
  br i1 %bdone, label %ph_next, label %b_trace

b_trace:
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %b_hit, label %ph_next

b_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  ; D3-H8: Bounds-check mat_id before indexing mats
  %pm_ok0 = icmp sge i32 %mat_id0, 0
  %pm_ok1 = icmp slt i32 %mat_id0, %n_mats
  %pm_ok2 = icmp ne ptr %mats, null
  %pm_ok01 = and i1 %pm_ok0, %pm_ok1
  %pm_ok = and i1 %pm_ok01, %pm_ok2
  br i1 %pm_ok, label %ph_chk_iface, label %ph_next

ph_chk_iface:
  ; Resolve MixMaterial (kind == 9) & skip Interface material
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix_p = icmp eq i32 %mk0, 9
  br i1 %is_mix_p, label %ph_res_mix, label %ph_after_mix
ph_res_mix:
  %mid_prm = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si)
  %prm_ok0 = icmp sge i32 %mid_prm, 0
  %prm_ok1 = icmp slt i32 %mid_prm, %n_mats
  %prm_ok = and i1 %prm_ok0, %prm_ok1
  br i1 %prm_ok, label %ph_res_mix_ok, label %ph_next
ph_res_mix_ok:
  %m64_prm = sext i32 %mid_prm to i64
  %mp_prm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_prm
  %mk_prm = load i32, ptr %mp_prm, align 4
  br label %ph_after_mix
ph_after_mix:
  %mat_id = phi i32 [ %mat_id0, %ph_chk_iface ], [ %mid_prm, %ph_res_mix_ok ]
  %mp = phi ptr [ %mp0, %ph_chk_iface ], [ %mp_prm, %ph_res_mix_ok ]
  %mk = phi i32 [ %mk0, %ph_chk_iface ], [ %mk_prm, %ph_res_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  %can_null = icmp slt i32 %null_cnt, 64
  %do_iface = and i1 %is_iface, %can_null
  br i1 %do_iface, label %iface_pass, label %chk_deposit

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add i32 %null_cnt, 1
  br label %b_loop

; Deposit indirect photons (depth > 0) to nearby visible points in hash grid
chk_deposit:
  %gt0 = icmp sgt i32 %depth, 0
  br i1 %gt0, label %lookup_grid, label %bounce_photon

lookup_grid:
  %in_g = call i32 @sppm_to_grid(%struct.Vec3f %si_p, %struct.Bounds3f %gbounds, ptr %gr_p, ptr %gx_a, ptr %gy_a, ptr %gz_a)
  %in_b = icmp ne i32 %in_g, 0
  br i1 %in_b, label %walk_cell, label %bounce_photon

walk_cell:
  %gx = load i32, ptr %gx_a, align 4
  %gy = load i32, ptr %gy_a, align 4
  %gz = load i32, ptr %gz_a, align 4
  %h = call i32 @sppm_grid_hash(i32 %gx, i32 %gy, i32 %gz, i32 %hash_mask)
  %h64 = zext i32 %h to i64
  %head_p = getelementptr inbounds ptr, ptr %grid, i64 %h64
  ; Grid is immutable during Pass 3 (synchronized by Pass 2 barrier) -> plain load
  %head = load ptr, ptr %head_p, align 8
  %wi_ph = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  br label %node_loop

node_loop:
  %node = phi ptr [ %head, %walk_cell ], [ %next_node, %node_next ]
  %is_null = icmp eq ptr %node, null
  br i1 %is_null, label %bounce_photon, label %node_chk

node_chk:
  %n_nxt_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 0
  %n_pid_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 1
  %n_gx_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 2
  %n_gy_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 3
  %n_gz_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 4
  %next_node = load ptr, ptr %n_nxt_p, align 8
  call void @llvm.prefetch.p0(ptr %next_node, i32 0, i32 3, i32 1)
  ; D3-M2: Verify exact integer grid cell (gx, gy, gz) so hash collisions never double-count photons!
  %ngx = load i32, ptr %n_gx_p, align 4
  %ngy = load i32, ptr %n_gy_p, align 4
  %ngz = load i32, ptr %n_gz_p, align 4
  %cx_eq = icmp eq i32 %ngx, %gx
  %cy_eq = icmp eq i32 %ngy, %gy
  %cz_eq = icmp eq i32 %ngz, %gz
  %cxy_eq = and i1 %cx_eq, %cy_eq
  %cell_eq = and i1 %cxy_eq, %cz_eq
  br i1 %cell_eq, label %node_dist, label %node_next

node_dist:
  %pidx32 = load i32, ptr %n_pid_p, align 4
  %pidx64 = zext i32 %pidx32 to i64
  %pix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %pidx64
  %rp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 0
  %vp_pp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 5
  %rad = load float, ptr %rp, align 4
  %vp_p = load %struct.Vec3f, ptr %vp_pp, align 4
  %diff = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %vp_p, %struct.Vec3f %si_p)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %diff)
  %r2 = fmul contract nsz float %rad, %rad
  %in_r = fcmp ole float %d2, %r2
  br i1 %in_r, label %node_accum, label %node_next

node_accum:
  %vp_wop = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 6
  %vp_nsp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 7
  %vp_dpp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 8
  %vp_uvp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 9
  %vp_mp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 10
  %vp_bp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 11
  %vp_tp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 13
  %vp_wo = load %struct.Vec3f, ptr %vp_wop, align 4
  %vp_ns = load %struct.Vec3f, ptr %vp_nsp, align 4
  %vp_dp = load %struct.Vec3f, ptr %vp_dpp, align 4
  %vp_uv = load %struct.Vec2f, ptr %vp_uvp, align 4
  %vp_mid = load i32, ptr %vp_mp, align 4
  %vp_beta = load <4 x float>, ptr %vp_bp, align 16
  %vp_tri = load i32, ptr %vp_tp, align 4

  %vpm_ok0 = icmp sge i32 %vp_mid, 0
  %vpm_ok1 = icmp slt i32 %vp_mid, %n_mats
  %vpm_ok = and i1 %vpm_ok0, %vpm_ok1
  br i1 %vpm_ok, label %node_eval_f, label %node_inc_m

node_eval_f:
  ; D3-M1: Evaluate visible-point BSDF in TransportMode::Importance (mode=1) with 3D pos & faceIndex!
  %f_vp = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %vp_mid, ptr %textures, %struct.Vec3f %vp_p, i32 %vp_tri, %struct.Vec3f %vp_ns, %struct.Vec3f %vp_dp, %struct.Vec2f %vp_uv, %struct.Vec3f %vp_wo, %struct.Vec3f %wi_ph, <4 x float> %lams, i32 1)
  %phi0 = fmul contract nsz <4 x float> %beta, %f_vp
  %pblk = call i32 @pbrt_spec_is_black(<4 x float> %phi0)
  %p_nb = icmp eq i32 %pblk, 0
  br i1 %p_nb, label %node_splat, label %node_inc_m

node_splat:
  %phi = fmul contract nsz <4 x float> %vp_beta, %phi0
  ; Precomputed [3 x <4 x float>] spectrum -> sensorRGB matrix (3 dot products, 0 table lookups!)
  %rgb = call %struct.Vec3f @sppm_spec_to_rgb_mat(<4 x float> %phi, <4 x float> %row_r, <4 x float> %row_g, <4 x float> %row_b)
  %cr = extractvalue %struct.Vec3f %rgb, 0
  %cg = extractvalue %struct.Vec3f %rgb, 1
  %cb = extractvalue %struct.Vec3f %rgb, 2
  %sr = fsub float %cr, %cr
  %sg = fsub float %cg, %cg
  %sb = fsub float %cb, %cb
  %o0 = fcmp oeq float %sr, 0.0
  %o1 = fcmp oeq float %sg, 0.0
  %o2 = fcmp oeq float %sb, 0.0
  %o01 = and i1 %o0, %o1
  %ok_rgb = and i1 %o01, %o2
  br i1 %ok_rgb, label %node_add_phi, label %node_inc_m

node_add_phi:
  %acc_a = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %accs, i64 %pidx64
  %phi_p0 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %acc_a, i64 0, i32 0, i64 0
  %phi_p1 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %acc_a, i64 0, i32 0, i64 1
  %phi_p2 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %acc_a, i64 0, i32 0, i64 2
  call void @atomic_fadd(ptr %phi_p0, float %cr)
  call void @atomic_fadd(ptr %phi_p1, float %cg)
  call void @atomic_fadd(ptr %phi_p2, float %cb)
  br label %node_inc_m

node_inc_m:
  %acc_m = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %accs, i64 %pidx64
  %mp_cnt = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %acc_m, i64 0, i32 1
  %old_m = atomicrmw add ptr %mp_cnt, i32 1 monotonic, align 4
  br label %node_next

node_next:
  br label %node_loop

bounce_photon:
  ; Inline bump-map guard (mp from ph_chk_iface dominates bounce_photon)
  %f17_pp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17_p = load i32, ptr %f17_pp, align 4
  %hb_pm = and i32 %f17_p, -16
  %hb_p0 = icmp ne i32 %hb_pm, 0
  %hb_p = call i1 @llvm.expect.i1(i1 %hb_p0, i1 false)
  br i1 %hb_p, label %do_ph_bump, label %after_ph_bump
do_ph_bump:
  call void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si)
  br label %after_ph_bump
after_ph_bump:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %hd1 = add nuw nsw i32 %hdim, 1
  %hd2 = add nuw nsw i32 %hdim, 2
  %hd3 = add nuw nsw i32 %hdim, 3
  %hdim_next = add nuw nsw i32 %hdim, 4
  %uc = call float @sppm_halton_sample(i32 %hdim, i64 %hidx, i32 %seed)
  %ux = call float @sppm_halton_sample(i32 %hd1, i64 %hidx, i32 %seed)
  %uy = call float @sppm_halton_sample(i32 %hd2, i64 %hidx, i32 %seed)
  %ub0 = insertvalue %struct.Vec2f undef, float %ux, 0
  %ub = insertvalue %struct.Vec2f %ub0, float %uy, 1

  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %ub, <4 x float> %lams, i32 1)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf
  br i1 %bs_g, label %ph_rr, label %ph_next

ph_rr:
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %csn_ph = call float @sppm_correct_shading_normal(%struct.Vec3f %si_n, %struct.Vec3f %si_ns, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi)
  %fac0 = fdiv float %cos_b, %bs_pdf
  %fac = fmul contract nsz float %fac0, %csn_ph
  %vfac = call <4 x float> @splat4(float %fac)
  %b0 = fmul contract nsz <4 x float> %beta, %bs_f
  %bnew = fmul contract nsz <4 x float> %b0, %vfac
  %mb_old = call float @spec4_max(<4 x float> %beta)
  %mb_new = call float @spec4_max(<4 x float> %bnew)
  %old_pos = fcmp ogt float %mb_old, 0.0
  %new_pos = fcmp ogt float %mb_new, 0.0
  %rr_ok = and i1 %old_pos, %new_pos
  br i1 %rr_ok, label %ph_rr_eval, label %ph_next
ph_rr_eval:
  %rat = fdiv float %mb_new, %mb_old
  %need_rr = fcmp olt float %rat, 1.0
  br i1 %need_rr, label %ph_rr_draw, label %b_step
ph_rr_draw:
  ; Deferred Halton draw: skipped whenever BSDF failed or q == 0 (stateless Halton -> bit-exact)
  %q = fsub contract nsz float 1.0, %rat
  %urr = call float @sppm_halton_sample(i32 %hd3, i64 %hidx, i32 %seed)
  %kill = fcmp ult float %urr, %q
  br i1 %kill, label %ph_next, label %b_step_chk
b_step_chk:
  %omq = fsub contract nsz float 1.0, %q
  %omq_b = fcmp ule float %omq, 0.0
  br i1 %omq_b, label %ph_next, label %b_step_sc
b_step_sc:
  %iomq = fdiv float 1.0, %omq
  %viomq = call <4 x float> @splat4(float %iomq)
  %bnew_rr = fmul contract nsz <4 x float> %bnew, %viomq
  br label %b_step

b_step:
  %beta_next = phi <4 x float> [ %bnew, %ph_rr_eval ], [ %bnew_rr, %b_step_sc ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  %depth1 = add nuw nsw i32 %depth, 1
  br label %b_loop

ph_next:
  %pi1 = add i64 %pi, 1
  br label %ph_loop

done:
  ret void
}

; ============================================================================
; 4. Parallel Reduction, Pixel Update & Film Write Workers
; ============================================================================

define internal void @sppm_bounds_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %br_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 20
  %np_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 21
  %bc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 22
  %pixels = load ptr, ptr %pix_p, align 8
  %b_red = load ptr, ptr %br_p, align 8
  %npix = load i64, ptr %np_p, align 8
  %b_chunks = load i64, ptr %bc_p, align 8
  %empty_b = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %c_loop

c_loop:
  %ci = phi i64 [ %start, %entry ], [ %ci1, %c_store ]
  %cdone = icmp sge i64 %ci, %end
  br i1 %cdone, label %done, label %c_start

c_start:
  %ci1 = add nuw nsw i64 %ci, 1
  %lo_num = mul nsw i64 %ci, %npix
  %lo = sdiv i64 %lo_num, %b_chunks
  %hi_num = mul nsw i64 %ci1, %npix
  %hi = sdiv i64 %hi_num, %b_chunks
  br label %b_scan

b_scan:
  %bi = phi i64 [ %lo, %c_start ], [ %bi1, %b_next ]
  %gbox = phi %struct.Bounds3f [ %empty_b, %c_start ], [ %gbox_n, %b_next ]
  %max_r = phi float [ 0.0, %c_start ], [ %max_r_n, %b_next ]
  %any_vp = phi i32 [ 0, %c_start ], [ %any_vp_n, %b_next ]
  %bdone = icmp sge i64 %bi, %hi
  br i1 %bdone, label %c_store, label %b_step

b_step:
  %bp = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %bi
  %bvp_p = getelementptr inbounds %struct.SPPMPixel, ptr %bp, i64 0, i32 4
  %bvp = load i32, ptr %bvp_p, align 4
  %has_b = icmp ne i32 %bvp, 0
  br i1 %has_b, label %b_add, label %b_next

b_add:
  %rad_p = getelementptr inbounds %struct.SPPMPixel, ptr %bp, i64 0, i32 0
  %bpp_p = getelementptr inbounds %struct.SPPMPixel, ptr %bp, i64 0, i32 5
  %br = load float, ptr %rad_p, align 4
  %bpp = load %struct.Vec3f, ptr %bpp_p, align 4
  %brv = call %struct.Vec3f @pbrt_vec3_make(float %br, float %br, float %br)
  %bmn = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %bpp, %struct.Vec3f %brv)
  %bmx = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bpp, %struct.Vec3f %brv)
  %gb1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gbox, %struct.Vec3f %bmn)
  %gb2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gb1, %struct.Vec3f %bmx)
  %mr_gt = fcmp ogt float %br, %max_r
  %mr1 = select i1 %mr_gt, float %br, float %max_r
  br label %b_next

b_next:
  %gbox_n = phi %struct.Bounds3f [ %gbox, %b_step ], [ %gb2, %b_add ]
  %max_r_n = phi float [ %max_r, %b_step ], [ %mr1, %b_add ]
  %any_vp_n = phi i32 [ %any_vp, %b_step ], [ 1, %b_add ]
  %bi1 = add nuw nsw i64 %bi, 1
  br label %b_scan

c_store:
  %slot = getelementptr inbounds %struct.SPPMBoundsRed, ptr %b_red, i64 %ci
  %s0 = getelementptr inbounds %struct.SPPMBoundsRed, ptr %slot, i64 0, i32 0
  %s1 = getelementptr inbounds %struct.SPPMBoundsRed, ptr %slot, i64 0, i32 1
  %s2 = getelementptr inbounds %struct.SPPMBoundsRed, ptr %slot, i64 0, i32 2
  store %struct.Bounds3f %gbox, ptr %s0, align 4
  store float %max_r, ptr %s1, align 4
  store i32 %any_vp, ptr %s2, align 4
  br label %c_loop

done:
  ret void
}

define internal void @sppm_upd_pixels_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %acc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 19
  %pixels = load ptr, ptr %pix_p, align 8
  %accs = load ptr, ptr %acc_p, align 8
  br label %up_loop

up_loop:
  %ui = phi i64 [ %start, %entry ], [ %ui1, %up_next ]
  %udone = icmp sge i64 %ui, %end
  br i1 %udone, label %done, label %up_step

up_step:
  %up = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %ui
  %ua = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %accs, i64 %ui
  %um_p = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 1
  %uvp_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 4
  %m = load i32, ptr %um_p, align 4
  %has_m = icmp sgt i32 %m, 0
  br i1 %has_m, label %up_shrink, label %up_clear_vp

up_shrink:
  %ur_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 0
  %ut_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 2
  %un_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 3
  %up0 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 0, i64 0
  %up1 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 0, i64 1
  %up2 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 0, i64 2

  %r_old = load float, ptr %ur_p, align 4
  %n_old = load float, ptr %un_p, align 4
  %tau_old = load %struct.Vec3f, ptr %ut_p, align 4
  %p0 = load float, ptr %up0, align 4
  %p1 = load float, ptr %up1, align 4
  %p2 = load float, ptr %up2, align 4
  %phi_v = call %struct.Vec3f @pbrt_vec3_make(float %p0, float %p1, float %p2)

  %mf = sitofp i32 %m to float
  %gm = fmul contract nsz float 0x3FE5555560000000, %mf ; gamma = 2/3
  %n_new = fadd contract nsz float %n_old, %gm
  %nm = fadd contract nsz float %n_old, %mf
  %ratio = fdiv float %n_new, %nm
  %sq_rat = call float @llvm.sqrt.f32(float %ratio)
  %r_new = fmul contract nsz float %r_old, %sq_rat

  %tau_sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %tau_old, %struct.Vec3f %phi_v)
  %tx0 = extractvalue %struct.Vec3f %tau_sum, 0
  %ty0 = extractvalue %struct.Vec3f %tau_sum, 1
  %tz0 = extractvalue %struct.Vec3f %tau_sum, 2
  %tx1 = fmul contract nsz float %tx0, %ratio
  %ty1 = fmul contract nsz float %ty0, %ratio
  %tz1 = fmul contract nsz float %tz0, %ratio
  %tau_new = call %struct.Vec3f @pbrt_vec3_make(float %tx1, float %ty1, float %tz1)

  store float %r_new, ptr %ur_p, align 4
  store float %n_new, ptr %un_p, align 4
  store %struct.Vec3f %tau_new, ptr %ut_p, align 4
  store i32 0, ptr %um_p, align 4
  store float 0.0, ptr %up0, align 4
  store float 0.0, ptr %up1, align 4
  store float 0.0, ptr %up2, align 4
  br label %up_clear_vp

up_clear_vp:
  store i32 0, ptr %uvp_p, align 4
  br label %up_next

up_next:
  %ui1 = add nuw nsw i64 %ui, 1
  br label %up_loop

done:
  ret void
}

define internal void @sppm_write_film_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %x0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 6
  %y0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 7
  %cw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 8
  %ppi_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 12
  %x1_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 24
  %fw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 25
  %fh_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 26
  %mc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 27
  %fp_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 28

  %pixels = load ptr, ptr %pix_p, align 8
  %x0 = load i32, ptr %x0_p, align 4
  %y0 = load i32, ptr %y0_p, align 4
  %cw = load i32, ptr %cw_p, align 4
  %ppi = load i64, ptr %ppi_p, align 8
  %x1 = load i32, ptr %x1_p, align 4
  %full_w = load i32, ptr %fw_p, align 4
  %full_h = load i32, ptr %fh_p, align 4
  %max_comp = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fp_p, align 8
  %n_mc = fneg float %max_comp
  %ppi_d = sitofp i64 %ppi to double
  %cw64 = sext i32 %cw to i64
  %fw64 = sext i32 %full_w to i64
  %y_start = trunc i64 %start to i32
  %y_end = trunc i64 %end to i32
  %p_ok = icmp ne ptr %film_pix, null
  br label %wy_loop

wy_loop:
  %wy = phi i32 [ %y_start, %entry ], [ %wy1, %wy_next ]
  %wyd = icmp sge i32 %wy, %y_end
  br i1 %wyd, label %done, label %wy_prep

wy_prep:
  %wly = sub nsw i32 %wy, %y0
  %wly64 = sext i32 %wly to i64
  %wrow = mul nsw i64 %wly64, %cw64
  %wy64 = sext i32 %wy to i64
  %frow = mul nsw i64 %wy64, %fw64
  %h_ok0 = icmp sge i32 %wy, 0
  %h_ok1 = icmp slt i32 %wy, %full_h
  %hy_ok = and i1 %h_ok0, %h_ok1
  %hp_ok = and i1 %hy_ok, %p_ok
  br label %wx_loop

wx_loop:
  %wx = phi i32 [ %x0, %wy_prep ], [ %wx1, %wx_next ]
  %wxd = icmp sge i32 %wx, %x1
  br i1 %wxd, label %wy_next, label %wx_step

wx_step:
  %wlx = sub nsw i32 %wx, %x0
  %wlx64 = sext i32 %wlx to i64
  %wpidx = add nsw i64 %wrow, %wlx64
  %wpix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %wpidx
  %wr_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 0
  %wld_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 1
  %wtau_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 2
  %wws_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 12
  %wrad = load float, ptr %wr_p, align 4
  %wld = load %struct.Vec3f, ptr %wld_p, align 4
  %wtau = load %struct.Vec3f, ptr %wtau_p, align 4
  %wsum = load float, ptr %wws_p, align 4
  %ws_pos = fcmp ogt float %wsum, 0x3EB0C6F7A0000000 ; 1e-6
  %inv_ws0 = fdiv float 1.0, %wsum
  %inv_ws = select i1 %ws_pos, float %inv_ws0, float 0.0

  %ldr = extractvalue %struct.Vec3f %wld, 0
  %ldg = extractvalue %struct.Vec3f %wld, 1
  %ldb = extractvalue %struct.Vec3f %wld, 2
  %r_dir = fmul contract nsz float %ldr, %inv_ws
  %g_dir = fmul contract nsz float %ldg, %inv_ws
  %b_dir = fmul contract nsz float %ldb, %inv_ws

  %wsum_d = fpext float %wsum to double
  %eff_ph_d = fmul double %wsum_d, %ppi_d
  %rad_d = fpext float %wrad to double
  %r2_d = fmul double %rad_d, %rad_d
  %pr2_d = fmul double 0x400921FB54442D18, %r2_d ; exact double pi
  %den_d = fmul double %eff_ph_d, %pr2_d
  %den_pos = fcmp ogt double %den_d, 0.0
  %inv_den_d = fdiv double 1.0, %den_d
  %inv_den = fptrunc double %inv_den_d to float
  %tau_sc = select i1 %den_pos, float %inv_den, float 0.0

  %tr = extractvalue %struct.Vec3f %wtau, 0
  %tg = extractvalue %struct.Vec3f %wtau, 1
  %tb = extractvalue %struct.Vec3f %wtau, 2
  %r_ind = fmul contract nsz float %tr, %tau_sc
  %g_ind = fmul contract nsz float %tg, %tau_sc
  %b_ind = fmul contract nsz float %tb, %tau_sc

  %r0 = fadd contract nsz float %r_dir, %r_ind
  %g0 = fadd contract nsz float %g_dir, %g_ind
  %b0 = fadd contract nsz float %b_dir, %b_ind
  %r1_c = fcmp olt float %r0, %max_comp
  %r1 = select i1 %r1_c, float %r0, float %max_comp
  %g1_c = fcmp olt float %g0, %max_comp
  %g1 = select i1 %g1_c, float %g0, float %max_comp
  %b1_c = fcmp olt float %b0, %max_comp
  %b1 = select i1 %b1_c, float %b0, float %max_comp
  %rf_c = fcmp ogt float %r1, %n_mc
  %rf = select i1 %rf_c, float %r1, float %n_mc
  %gf_c = fcmp ogt float %g1, %n_mc
  %gf = select i1 %gf_c, float %g1, float %n_mc
  %bf_c = fcmp ogt float %b1, %n_mc
  %bf = select i1 %bf_c, float %b1, float %n_mc

  %w_ok0 = icmp sge i32 %wx, 0
  %w_ok1 = icmp slt i32 %wx, %full_w
  %wx_ok = and i1 %w_ok0, %w_ok1
  %wf_ok = and i1 %wx_ok, %hp_ok
  br i1 %wf_ok, label %wx_store, label %wx_next

wx_store:
  %wx64 = sext i32 %wx to i64
  %fidx = add nsw i64 %frow, %wx64
  %foff = shl nsw i64 %fidx, 2
  %fp0 = getelementptr inbounds float, ptr %film_pix, i64 %foff
  %v0 = insertelement <4 x float> undef, float %rf, i32 0
  %v1 = insertelement <4 x float> %v0, float %gf, i32 1
  %v2 = insertelement <4 x float> %v1, float %bf, i32 2
  %v3 = insertelement <4 x float> %v2, float 1.0, i32 3
  store <4 x float> %v3, ptr %fp0, align 4
  br label %wx_next

wx_next:
  %wx1 = add nsw i32 %wx, 1
  br label %wx_loop

wy_next:
  %wy1 = add nsw i32 %wy, 1
  br label %wy_loop

done:
  ret void
}

; ============================================================================
; 5. SPPM Render Entrypoints
; ============================================================================

define dso_local float @pbrt_render_sppm_film(ptr %sc) nounwind {
entry:
  %shoot_ls = alloca %struct.PbrtLightSampler, align 8
  %ctx = alloca %struct.SPPMCtx, align 16

  %t0 = call i64 @lml_time_now_ns()
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fw_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %x0_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %mc_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fpix_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9

  %full_w = load i32, ptr %fw_p, align 4
  %full_h = load i32, ptr %fh_p, align 4
  %x0_r = load i32, ptr %x0_p, align 4
  %y0_r = load i32, ptr %y0_p, align 4
  %x1_r = load i32, ptr %x1_p, align 4
  %y1_r = load i32, ptr %y1_p, align 4
  %max_comp = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8

  ; D3-C4: Validate full_w, full_h, film_pix != null, and clamp crop bounds inside [0,full_w]x[0,full_h]
  %fwb = icmp sle i32 %full_w, 0
  %fhb = icmp sle i32 %full_h, 0
  %fpn = icmp eq ptr %film_pix, null
  %fb0 = or i1 %fwb, %fhb
  %fbad = or i1 %fb0, %fpn
  br i1 %fbad, label %done_empty, label %clamp_film

clamp_film:
  %x0_l = icmp slt i32 %x0_r, 0
  %x0_a = select i1 %x0_l, i32 0, i32 %x0_r
  %x0_g = icmp sgt i32 %x0_a, %full_w
  %x0 = select i1 %x0_g, i32 %full_w, i32 %x0_a
  %x1_l = icmp slt i32 %x1_r, 0
  %x1_a = select i1 %x1_l, i32 0, i32 %x1_r
  %x1_g = icmp sgt i32 %x1_a, %full_w
  %x1 = select i1 %x1_g, i32 %full_w, i32 %x1_a
  %y0_l = icmp slt i32 %y0_r, 0
  %y0_a = select i1 %y0_l, i32 0, i32 %y0_r
  %y0_g = icmp sgt i32 %y0_a, %full_h
  %y0 = select i1 %y0_g, i32 %full_h, i32 %y0_a
  %y1_l = icmp slt i32 %y1_r, 0
  %y1_a = select i1 %y1_l, i32 0, i32 %y1_r
  %y1_g = icmp sgt i32 %y1_a, %full_h
  %y1 = select i1 %y1_g, i32 %full_h, i32 %y1_a

  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %cw_b = icmp sle i32 %cw, 0
  %ch_b = icmp sle i32 %ch, 0
  %c_bad = or i1 %cw_b, %ch_b
  br i1 %c_bad, label %done_empty, label %chk_npix

chk_npix:
  %cw64 = sext i32 %cw to i64
  %ch64 = sext i32 %ch to i64
  %npix = mul i64 %cw64, %ch64
  %np_b0 = icmp sle i64 %npix, 0
  %np_b1 = icmp sgt i64 %npix, 268435456
  %empty_f = or i1 %np_b0, %np_b1
  br i1 %empty_f, label %done_empty, label %setup

done_empty:
  %te = call i64 @lml_time_now_ns()
  %dte = sub i64 %te, %t0
  %dte_d = sitofp i64 %dte to double
  %sece_d = fdiv double %dte_d, 1.0e9
  %sece = fptrunc double %sece_d to float
  call void @pbrt_exr_set_render_time(float %sece)
  ret float %sece

setup:
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh_bp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21, i32 6
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35

  %spp_r = load i32, ptr %spp_p, align 4
  %md_r = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %wb = load %struct.Bounds3f, ptr %bvh_bp, align 4
  %seed = load i32, ptr %seed_p, align 4
  %ei = load i32, ptr %ei_p, align 4
  %ef = load float, ptr %ef_p, align 4

  %spp_ok = icmp sgt i32 %spp_r, 0
  %n_iters = select i1 %spp_ok, i32 %spp_r, i32 1
  %md_ok = icmp sgt i32 %md_r, 0
  %max_depth = select i1 %md_ok, i32 %md_r, i32 0

  ; Initial search radius: extra_float if > 0, else 0.025 * max(world_diag, 0.1) (NaN/empty safe)
  %wmn = extractvalue %struct.Bounds3f %wb, 0
  %wmx = extractvalue %struct.Bounds3f %wb, 1
  %wmnx = extractvalue %struct.Vec3f %wmn, 0
  %wmxx = extractvalue %struct.Vec3f %wmx, 0
  %wb_emp = fcmp ugt float %wmnx, %wmxx
  %wdiag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %wmx, %struct.Vec3f %wmn)
  %wdlen0 = call float @pbrt_vec3_len(%struct.Vec3f %wdiag)
  %swd = fsub float %wdlen0, %wdlen0
  %wd_bad = fcmp une float %swd, 0.0
  %wd_def = or i1 %wb_emp, %wd_bad
  %wdlen1 = select i1 %wd_def, float 1.0, float %wdlen0
  %wd_gt = fcmp ogt float %wdlen1, 0x3FB99999A0000000 ; 0.1
  %wdlen = select i1 %wd_gt, float %wdlen1, float 0x3FB99999A0000000
  %r_auto = fmul float %wdlen, 0x3F999999A0000000 ; 0.025
  %has_r = fcmp ogt float %ef, 0.0
  %init_rad = select i1 %has_r, float %ef, float %r_auto

  ; Photons per iteration: extra_int if > 0, else max(npix, 4096)
  %has_ppi = icmp sgt i32 %ei, 0
  %np_lt = icmp slt i64 %npix, 4096
  %ppi_auto = select i1 %np_lt, i64 4096, i64 %npix
  %ei64 = sext i32 %ei to i64
  %ppi = select i1 %has_ppi, i64 %ei64, i64 %ppi_auto

  ; Allocate SPPMPixel array & separate SPPMPhotonAcc array (eliminates false sharing!)
  %psz_p = getelementptr %struct.SPPMPixel, ptr null, i64 1
  %psz = ptrtoint ptr %psz_p to i64
  %pbytes = mul i64 %npix, %psz
  %pixels = call ptr @lml_alloc_zero(i64 %pbytes)
  %pix_null = icmp eq ptr %pixels, null
  br i1 %pix_null, label %done_empty, label %alloc_accs

alloc_accs:
  %accsz_p = getelementptr %struct.SPPMPhotonAcc, ptr null, i64 1
  %accsz = ptrtoint ptr %accsz_p to i64
  %accbytes = mul i64 %npix, %accsz
  %accs = call ptr @lml_alloc_zero(i64 %accbytes)
  %acc_null = icmp eq ptr %accs, null
  br i1 %acc_null, label %fail_accs, label %init_pix

fail_accs:
  call void @lml_free(ptr %pixels)
  br label %done_empty

init_pix:
  %ip = phi i64 [ 0, %alloc_accs ], [ %ip1, %init_pix ]
  %pp_i = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %ip, i32 0
  store float %init_rad, ptr %pp_i, align 4
  %ip1 = add nuw nsw i64 %ip, 1
  %imore = icmp slt i64 %ip1, %npix
  br i1 %imore, label %init_pix, label %alloc_grid

alloc_grid:
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %shoot_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_light_sampler_init(ptr %shoot_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)
  %npix32 = trunc i64 %npix to i32
  %hash_size = call i32 @next_pow2(i32 %npix32)
  %hash_mask = sub nuw nsw i32 %hash_size, 1
  %hs64 = zext i32 %hash_size to i64
  %gbytes = shl i64 %hs64, 3
  %grid = call ptr @lml_alloc_zero(i64 %gbytes)
  %grid_null = icmp eq ptr %grid, null
  br i1 %grid_null, label %fail_grid, label %alloc_arenas

fail_grid:
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)
  br label %done_empty

alloc_arenas:
  %nt0 = call i32 @lml_parallel_num_threads()
  %nt_ok = icmp sgt i32 %nt0, 0
  %nt = select i1 %nt_ok, i32 %nt0, i32 1
  %nt64 = sext i32 %nt to i64
  %asz_p = getelementptr %struct.PbrtArena, ptr null, i64 1
  %asz = ptrtoint ptr %asz_p to i64
  %abytes = mul i64 %nt64, %asz
  %arenas = call ptr @lml_alloc_zero(i64 %abytes)
  %ar_null = icmp eq ptr %arenas, null
  br i1 %ar_null, label %fail_arenas, label %alloc_bred

fail_arenas:
  call void @lml_free(ptr %grid)
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)
  br label %done_empty

alloc_bred:
  %brsz_p = getelementptr %struct.SPPMBoundsRed, ptr null, i64 1
  %brsz = ptrtoint ptr %brsz_p to i64
  %brbytes = mul i64 %nt64, %brsz
  %b_red = call ptr @lml_alloc_zero(i64 %brbytes)
  %br_null = icmp eq ptr %b_red, null
  br i1 %br_null, label %fail_bred, label %init_ar

fail_bred:
  call void @lml_free(ptr %arenas)
  call void @lml_free(ptr %grid)
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)
  br label %done_empty

init_ar:
  %ia = phi i32 [ 0, %alloc_bred ], [ %ia1, %init_ar ]
  %ia64 = sext i32 %ia to i64
  %ap = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %ia64
  call void @lml_arena_init(ptr %ap, i64 65536)
  %ia1 = add nuw nsw i32 %ia, 1
  %amore = icmp slt i32 %ia1, %nt
  br i1 %amore, label %init_ar, label %fill_ctx

fill_ctx:
  %has_iface = call i32 @pbrt_scene_has_interface(ptr %sc)
  %np_div = sdiv i64 %npix, 4096
  %bc0_pos = icmp sgt i64 %np_div, 0
  %bc0 = select i1 %bc0_pos, i64 %np_div, i64 1
  %bc_lt = icmp slt i64 %bc0, %nt64
  %b_chunks = select i1 %bc_lt, i64 %bc0, i64 %nt64

  %c0 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 9
  %c10 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 10
  %c11 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 11
  %c12 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 12
  %c13 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 13
  %c14 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 14
  %c15_0 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 15, i64 0
  %c15_1 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 15, i64 1
  %c15_2 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 15, i64 2
  %c16 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 16
  %c17 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 17
  %c18 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 18
  %c19 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 19
  %c20 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 20
  %c21 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 21
  %c22 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 22
  %c23_0 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 23, i64 0
  %c23_1 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 23, i64 1
  %c23_2 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 23, i64 2
  %c24 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 24
  %c25 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 25
  %c26 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 26
  %c27 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 27
  %c28 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 28

  store ptr %sc, ptr %c0, align 8
  store ptr %pixels, ptr %c1, align 8
  store ptr %shoot_ls, ptr %c2, align 8
  store ptr %grid, ptr %c3, align 8
  store ptr %arenas, ptr %c4, align 8
  store i32 %nt, ptr %c5, align 4
  store i32 %x0, ptr %c6, align 4
  store i32 %y0, ptr %c7, align 4
  store i32 %cw, ptr %c8, align 4
  store i32 %ch, ptr %c9, align 4
  store i32 %max_depth, ptr %c11, align 4
  store i64 %ppi, ptr %c12, align 8
  store i32 %hash_mask, ptr %c13, align 4
  store i32 %seed, ptr %c17, align 4
  store i32 %has_iface, ptr %c18, align 4
  store ptr %accs, ptr %c19, align 8
  store ptr %b_red, ptr %c20, align 8
  store i64 %npix, ptr %c21, align 8
  store i64 %b_chunks, ptr %c22, align 8
  store i32 %x1, ptr %c24, align 4
  store i32 %full_w, ptr %c25, align 4
  store i32 %full_h, ptr %c26, align 4
  store float %max_comp, ptr %c27, align 4
  store ptr %film_pix, ptr %c28, align 8
  br label %iter_loop

; --- Main Progressive Iterations Loop ---
iter_loop:
  %iter = phi i32 [ 0, %fill_ctx ], [ %iter1, %iter_next ]
  %idone = icmp sge i32 %iter, %n_iters
  br i1 %idone, label %write_film, label %iter_cam

iter_cam:
  store i32 %iter, ptr %c10, align 4
  %it64_l = zext i32 %iter to i64
  %ri0 = call float @pbrt_radical_inverse(i32 0, i64 %it64_l)
  %nit_f = sitofp i32 %n_iters to float
  %h_step = fdiv float 0.5, %nit_f
  %ri1 = fadd float %ri0, %h_step
  %ri_ge1 = fcmp oge float %ri1, 1.0
  %ri_sub = fsub float %ri1, 1.0
  %ri_w = select i1 %ri_ge1, float %ri_sub, float %ri1
  ; Stratify within [0, 0.25) so 4 hero-stratified wavelengths never collide across iterations,
  ; and cycle hero quarter (iter & 3) so dispersive/hero-terminated paths remain balanced.
  %q_idx = and i32 %iter, 3
  %q_f = sitofp i32 %q_idx to float
  %u_in_q = fmul float 0.25, %ri_w
  %u_lam = call float @llvm.fmuladd.f32(float 0.25, float %q_f, float %u_in_q)
  %pass_swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u_lam)
  store %struct.SampledWavelengths %pass_swl, ptr %c16, align 16

  ; Precompute exact [3 x <4 x float>] spectrum -> sensorRGB matrix ONCE per iteration
  %rgb_e0 = call %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> <float 1.0, float 0.0, float 0.0, float 0.0>, %struct.SampledWavelengths %pass_swl)
  %rgb_e1 = call %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>, %struct.SampledWavelengths %pass_swl)
  %rgb_e2 = call %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>, %struct.SampledWavelengths %pass_swl)
  %rgb_e3 = call %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, %struct.SampledWavelengths %pass_swl)
  %m_r0 = extractvalue %struct.Vec3f %rgb_e0, 0
  %m_g0 = extractvalue %struct.Vec3f %rgb_e0, 1
  %m_b0 = extractvalue %struct.Vec3f %rgb_e0, 2
  %m_r1 = extractvalue %struct.Vec3f %rgb_e1, 0
  %m_g1 = extractvalue %struct.Vec3f %rgb_e1, 1
  %m_b1 = extractvalue %struct.Vec3f %rgb_e1, 2
  %m_r2 = extractvalue %struct.Vec3f %rgb_e2, 0
  %m_g2 = extractvalue %struct.Vec3f %rgb_e2, 1
  %m_b2 = extractvalue %struct.Vec3f %rgb_e2, 2
  %m_r3 = extractvalue %struct.Vec3f %rgb_e3, 0
  %m_g3 = extractvalue %struct.Vec3f %rgb_e3, 1
  %m_b3 = extractvalue %struct.Vec3f %rgb_e3, 2
  %rr_0 = insertelement <4 x float> undef, float %m_r0, i32 0
  %rr_1 = insertelement <4 x float> %rr_0, float %m_r1, i32 1
  %rr_2 = insertelement <4 x float> %rr_1, float %m_r2, i32 2
  %rr_3 = insertelement <4 x float> %rr_2, float %m_r3, i32 3
  %rg_0 = insertelement <4 x float> undef, float %m_g0, i32 0
  %rg_1 = insertelement <4 x float> %rg_0, float %m_g1, i32 1
  %rg_2 = insertelement <4 x float> %rg_1, float %m_g2, i32 2
  %rg_3 = insertelement <4 x float> %rg_2, float %m_g3, i32 3
  %rb_0 = insertelement <4 x float> undef, float %m_b0, i32 0
  %rb_1 = insertelement <4 x float> %rb_0, float %m_b1, i32 1
  %rb_2 = insertelement <4 x float> %rb_1, float %m_b2, i32 2
  %rb_3 = insertelement <4 x float> %rb_2, float %m_b3, i32 3
  store <4 x float> %rr_3, ptr %c23_0, align 16
  store <4 x float> %rg_3, ptr %c23_1, align 16
  store <4 x float> %rb_3, ptr %c23_2, align 16

  ; Pass 1: Camera visible points + direct lighting
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @sppm_camera_worker, ptr %ctx)

  ; Parallel visible-point bounding box & max radius reduction
  call void @lml_parallel_for(i64 0, i64 %b_chunks, i64 1, ptr @sppm_bounds_worker, ptr %ctx)
  %empty_b = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %b_red_loop
b_red_loop:
  %ci = phi i64 [ 0, %iter_cam ], [ %ci1, %b_red_next ]
  %gbox = phi %struct.Bounds3f [ %empty_b, %iter_cam ], [ %gbox_n, %b_red_next ]
  %max_r = phi float [ 0.0, %iter_cam ], [ %max_r_n, %b_red_next ]
  %any_vp = phi i32 [ 0, %iter_cam ], [ %any_vp_n, %b_red_next ]
  %bdone = icmp sge i64 %ci, %b_chunks
  br i1 %bdone, label %b_done, label %b_red_step
b_red_step:
  %rslot = getelementptr inbounds %struct.SPPMBoundsRed, ptr %b_red, i64 %ci
  %rany_p = getelementptr inbounds %struct.SPPMBoundsRed, ptr %rslot, i64 0, i32 2
  %rany = load i32, ptr %rany_p, align 4
  %rhas = icmp ne i32 %rany, 0
  br i1 %rhas, label %b_red_merge, label %b_red_next
b_red_merge:
  %rbox_p = getelementptr inbounds %struct.SPPMBoundsRed, ptr %rslot, i64 0, i32 0
  %rmr_p = getelementptr inbounds %struct.SPPMBoundsRed, ptr %rslot, i64 0, i32 1
  %rbox = load %struct.Bounds3f, ptr %rbox_p, align 4
  %rmr = load float, ptr %rmr_p, align 4
  %rmn = extractvalue %struct.Bounds3f %rbox, 0
  %rmx = extractvalue %struct.Bounds3f %rbox, 1
  %gb1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gbox, %struct.Vec3f %rmn)
  %gb2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gb1, %struct.Vec3f %rmx)
  %mr_gt = fcmp ogt float %rmr, %max_r
  %mr1 = select i1 %mr_gt, float %rmr, float %max_r
  br label %b_red_next
b_red_next:
  %gbox_n = phi %struct.Bounds3f [ %gbox, %b_red_step ], [ %gb2, %b_red_merge ]
  %max_r_n = phi float [ %max_r, %b_red_step ], [ %mr1, %b_red_merge ]
  %any_vp_n = phi i32 [ %any_vp, %b_red_step ], [ 1, %b_red_merge ]
  %ci1 = add nuw nsw i64 %ci, 1
  br label %b_red_loop

b_done:
  %has_any = icmp ne i32 %any_vp, 0
  %has_lt = icmp sgt i32 %n_lights, 0
  %mr_pos = fcmp ogt float %max_r, 0.0
  %do_ph0 = and i1 %has_any, %has_lt
  %do_ph = and i1 %do_ph0, %mr_pos
  br i1 %do_ph, label %build_grid, label %upd_pixels

build_grid:
  call void @llvm.memset.p0.i64(ptr %grid, i8 0, i64 %gbytes, i1 false)
  store %struct.Bounds3f %gbox, ptr %c14, align 4
  %gmn = extractvalue %struct.Bounds3f %gbox, 0
  %gmx = extractvalue %struct.Bounds3f %gbox, 1
  %gdi = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %gmx, %struct.Vec3f %gmn)
  %gx_d = extractvalue %struct.Vec3f %gdi, 0
  %gy_d = extractvalue %struct.Vec3f %gdi, 1
  %gz_d = extractvalue %struct.Vec3f %gdi, 2
  %md01_c = fcmp ogt float %gx_d, %gy_d
  %md01 = select i1 %md01_c, float %gx_d, float %gy_d
  %md_c = fcmp ogt float %md01, %gz_d
  %max_d = select i1 %md_c, float %md01, float %gz_d
  %maxd_ok = fcmp ogt float %max_d, 0.0
  br i1 %maxd_ok, label %bg_res, label %bg_def
bg_res:
  %bgr0 = fdiv float %max_d, %max_r
  %bgr = call i32 @sppm_safe_clamp_i32(float %bgr0, i32 1, i32 128)
  %bgrf = sitofp i32 %bgr to float
  %rx0 = fmul float %bgrf, %gx_d
  %ry0 = fmul float %bgrf, %gy_d
  %rz0 = fmul float %bgrf, %gz_d
  %rx1 = fdiv float %rx0, %max_d
  %ry1 = fdiv float %ry0, %max_d
  %rz1 = fdiv float %rz0, %max_d
  %rxi_c = call i32 @sppm_safe_clamp_i32(float %rx1, i32 1, i32 128)
  %ryi_c = call i32 @sppm_safe_clamp_i32(float %ry1, i32 1, i32 128)
  %rzi_c = call i32 @sppm_safe_clamp_i32(float %rz1, i32 1, i32 128)
  br label %bg_store
bg_def:
  br label %bg_store
bg_store:
  %rxi = phi i32 [ %rxi_c, %bg_res ], [ 1, %bg_def ]
  %ryi = phi i32 [ %ryi_c, %bg_res ], [ 1, %bg_def ]
  %rzi = phi i32 [ %rzi_c, %bg_res ], [ 1, %bg_def ]

  store i32 %rxi, ptr %c15_0, align 4
  store i32 %ryi, ptr %c15_1, align 4
  store i32 %rzi, ptr %c15_2, align 4

  ; Pass 2: Insert visible points into spatial hash grid
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @sppm_grid_insert_worker, ptr %ctx)

  ; Pass 3: Trace photons in parallel
  call void @lml_parallel_for(i64 0, i64 %ppi, i64 256, ptr @sppm_photon_worker, ptr %ctx)

  ; Reset per-thread arenas for next iteration
  br label %rst_ar
rst_ar:
  %ra = phi i32 [ 0, %bg_store ], [ %ra1, %rst_ar ]
  %ra64 = sext i32 %ra to i64
  %rap = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %ra64
  call void @lml_arena_reset(ptr %rap)
  %ra1 = add nuw nsw i32 %ra, 1
  %ramore = icmp slt i32 %ra1, %nt
  br i1 %ramore, label %rst_ar, label %upd_pixels

; Pass 4: Parallel progressive radius shrinkage & tau update
upd_pixels:
  call void @lml_parallel_for(i64 0, i64 %npix, i64 4096, ptr @sppm_upd_pixels_worker, ptr %ctx)
  br label %iter_next

iter_next:
  %iter1 = add nuw nsw i32 %iter, 1
  br label %iter_loop

; --- Parallel Final Radiance Write into Film ---
write_film:
  %y0_64 = sext i32 %y0 to i64
  %y1_64 = sext i32 %y1 to i64
  call void @lml_parallel_for(i64 %y0_64, i64 %y1_64, i64 16, ptr @sppm_write_film_worker, ptr %ctx)
  br label %cleanup

cleanup:
  br label %free_ar
free_ar:
  %fa = phi i32 [ 0, %cleanup ], [ %fa1, %free_ar ]
  %fa64 = sext i32 %fa to i64
  %fap = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %fa64
  call void @lml_arena_free(ptr %fap)
  %fa1 = add nuw nsw i32 %fa, 1
  %famore = icmp slt i32 %fa1, %nt
  br i1 %famore, label %free_ar, label %free_all

free_all:
  call void @lml_free(ptr %b_red)
  call void @lml_free(ptr %arenas)
  call void @lml_free(ptr %grid)
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)

  %t1 = call i64 @lml_time_now_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_sppm(ptr %sc, ptr %out_override) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %sec = call float @pbrt_render_sppm_film(ptr %sc)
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
