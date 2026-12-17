; lib/core/lights.ll -- Clarberg Equal-Area Octahedral mapping, PiecewiseConstant2D,
; Lights (Point, Spot, Distant, DiffuseArea, UniformInfinite, ImageInfinite,
; Projection, Goniometric), and LightSamplers (Uniform, Power, LightBVH).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtShape = type {
  i32, %struct.Transform, float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32 }

; Vose O(1) Alias Table bin (8 bytes, used for small <4096 distributions): 0:prob in [0,1], 1:alias bin index
%struct.AliasBin = type { float, i32 }

; PiecewiseConstant2D (internal layout, dynamically sized via GEP):
; 0:nu, 1:nv, 2:inv_nu, 3:inv_nv,
; 4:marg_ptr   (flat alias: [nv x AliasBin]*;    CDF mode: [nv+1 x float]* marginal CDF)
; 5:cond_ptr   (flat alias: [nv*nu x AliasBin]*; CDF mode: [nv*(nu+1) x float]* conditional CDFs)
; 6:pdf_grid   ([nv*nu x float]*, freed & nulled when packed_pix is attached)
; 7:integral,
; 8:flags      (bit0=cdf_mode, bit1=has_packed, bit2=reserved, bit3=has_marg_guide, bit4=has_cond_guide)
; 9:marg_guide ([129 x i16]* when bit3 set; null otherwise)
; 10:cond_guide ([nv*129 x i16]* when bit4 set; null otherwise)
; 11:packed_pix ([nv*nu x <4 x float>]*),
; 12:max_pdf
%struct.PiecewiseConstant2D = type {
  i32, i32, float, float,
  ptr, ptr, ptr,
  float, i32,
  ptr, ptr,
  ptr, float
}

; Light kinds:
;   0=Point, 1=Spot, 2=Distant, 3=DiffuseArea, 4=UniformInfinite,
;   5=ImageInfinite, 6=Projection, 7=Goniometric, 8=PortalImageInfinite
; 0:kind, 1:render_from_light, 2:rgb, 3:scale (already divided by SpectrumToPhotometric),
; 4:pos_or_dir, 5:dir, 6:p0 (cosTotal/area/radius), 7:p1 (cosFalloff),
; 8:mesh_id or ~shape_id, 9:two_sided | (invisible << 1), 10:med_id,
; 11:aux_ptr (PC1D* for area tris OR PbrtImage* for ImageInfinite/Projection),
; 12:pc2d_full or borrowed area textures, 13:pc2d_comp or borrowed area shape,
; 14:scene_center, 15:power
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32
}

; 0:L, 1:wi, 2:pdf, 3:p_light, 4:is_delta, 5:valid
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }

; Precomputed 2-wide SIMD LightBVH sibling pair (128 bytes exact = 2 cache lines, 64B aligned):
; Cache Line 0 (64B): geometry + normalized emission cone axis for child 0 (lane 0) & child 1 (lane 1)
;   0:cx, 1:cy, 2:cz, 3:rad2, 4:radius, 5:wx, 6:wy, 7:wz
; Cache Line 1 (64B): cone cosines, power, two-sided flag, and child refs
;   8:cos_o, 9:sin_o, 10:cos_e, 11:phi, 12:two_sided,
;   13:c0_child (< 0 => leaf ~light_id, >= 0 => child pair idx),
;   14:c1_child (< 0 => leaf ~light_id, >= 0 => child pair idx),
;   15:pad ([4 x i32])
%struct.LightSiblingPair = type {
  <2 x float>, <2 x float>, <2 x float>, <2 x float>,
  <2 x float>, <2 x float>, <2 x float>, <2 x float>,
  <2 x float>, <2 x float>, <2 x float>, <2 x float>,
  <2 x float>, i32, i32, [4 x i32]
}

; Heap-allocated LightBVH payload stored behind PbrtLightSampler field 4 (preserves PbrtLightSampler ABI):
; 0:pairs (64B-aligned LightSiblingPair*), 1:pairs_raw (for lml_free), 2:n_pairs, 3:single_light_id (>=0 if 1-leaf tree else -1)
%struct.LightBVHData = type { ptr, ptr, i32, i32 }

; Exact upstream DirectionCone & LightBounds (build-time)
%struct.DirectionCone = type { %struct.Vec3f, float }
%struct.LightBounds = type { %struct.Bounds3f, %struct.Vec3f, float, float, float, i32 }

; 0:kind (0=Uniform,1=Power,2=BVH), 1:n_lights, 2:lights_ptr,
; 3:power_dist (%struct.PiecewiseConstant1D),
; 4:bvh_data (LightBVHData*), 5:n_bvh_pairs,
; 6:inf_indices (i32*), 7:n_inf,
; 8:bit_trails (i64* per light_id), 9:trail_depths (i32* per light_id),
; 10:is_inf_flag (i32* per light_id; 0=BVH, 1=infinite, 2=zero-power/absent)
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PiecewiseConstant1D,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}

%struct.Pc2dPackCtx = type { ptr, ptr, ptr, ptr, i64, i64, i32 }
%struct.Pc2dCdfRowCtx = type { ptr, ptr, ptr, ptr, ptr, i32, i32, double }
%struct.Pc2dNormCtx = type { ptr, ptr, i64, double }
%struct.EnvPrepCtx = type { ptr, ptr, ptr, ptr, ptr, i64, i64, i32 }
%struct.EnvCompCtx = type { ptr, ptr, i64, float }

declare ptr @lml_alloc(i64)
declare ptr @pbrt_alloc_dense(i64)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare i32 @lml_parallel_num_threads()
declare i1 @llvm.expect.i1(i1, i1)
declare float @llvm.fabs.f32(float)
declare <2 x float> @llvm.fabs.v2f32(<2 x float>)
declare float @llvm.sqrt.f32(float)
declare <2 x float> @llvm.sqrt.v2f32(<2 x float>)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare float @llvm.fmuladd.f32(float, float, float)
declare <2 x float> @llvm.fmuladd.v2f32(<2 x float>, <2 x float>, <2 x float>)
declare float @llvm.copysign.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare <2 x float> @llvm.minnum.v2f32(<2 x float>, <2 x float>)
declare <2 x float> @llvm.maxnum.v2f32(<2 x float>, <2 x float>)
declare <4 x float> @llvm.minnum.v4f32(<4 x float>, <4 x float>)
declare <4 x float> @llvm.maxnum.v4f32(<4 x float>, <4 x float>)
declare float @llvm.floor.f32(float)

declare { float, float } @pbrt_fast_sincosf(float) nounwind memory(none)
declare float @pbrt_clampf(float, float, float) nounwind memory(none)
declare float @lml_safe_sqrtf(float) nounwind memory(none)
declare float @pbrt_safe_acosf(float) nounwind memory(none)
declare float @lml_cosf(float) nounwind memory(none)
declare float @lml_sinf(float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_angle_between(%struct.Vec3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_empty()
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare float @pbrt_bounds3_surface_area(%struct.Bounds3f)
declare i32 @pbrt_bounds3_max_dim(%struct.Bounds3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)

declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f)
declare i32 @pbrt_pc1d_init(ptr, ptr, i32, float, float)
declare void @pbrt_pc1d_free(ptr)
declare float @pbrt_pc1d_sample(ptr, float, ptr, ptr)

declare float @lml_img_get_channel(ptr captures(none), i32, i32, i32, i32) nounwind memory(read)
declare float @pbrt_tri_area(ptr, i32)
declare %struct.Bounds3f @pbrt_tri_bounds(ptr, i32)
declare float @pbrt_tri_sample_area(ptr, i32, %struct.Vec2f, ptr, ptr)
declare float @pbrt_tri_sample_area_uv(ptr, i32, %struct.Vec2f, ptr, ptr, ptr)
declare float @pbrt_eval_texture_float_full(ptr, i32, float, %struct.Vec3f, i32, %struct.Vec2f, %struct.Vec3f)
declare <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f, <4 x float>)

define internal float @light_hash_pt(%struct.Vec3f %p) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractvalue %struct.Vec3f %p, 0
  %y0 = extractvalue %struct.Vec3f %p, 1
  %z0 = extractvalue %struct.Vec3f %p, 2
  %x = fadd float %x0, 0.0
  %y = fadd float %y0, 0.0
  %z = fadd float %z0, 0.0
  %b0 = bitcast float %x to i32
  %b1 = bitcast float %y to i32
  %b2 = bitcast float %z to i32
  %z0_64 = zext i32 %b0 to i64
  %z1_64 = zext i32 %b1 to i64
  %z2_64 = zext i32 %b2 to i64
  %s1 = shl i64 %z1_64, 32
  %w0 = or i64 %z0_64, %s1
  %h0 = add i64 %w0, -7046029254386353131
  %h0a = lshr i64 %h0, 30
  %h0b = xor i64 %h0, %h0a
  %h0c = mul i64 %h0b, -4658895280553007687
  %h1 = xor i64 %h0c, %z2_64
  %h1a = lshr i64 %h1, 27
  %h1b = xor i64 %h1, %h1a
  %h1c = mul i64 %h1b, -7723592293110705685
  %h2a = lshr i64 %h1c, 31
  %h2 = xor i64 %h1c, %h2a
  %top24 = lshr i64 %h2, 40
  %u_f = uitofp i64 %top24 to float
  %u = fmul float %u_f, 0x3E70000000000000
  ret float %u
}
declare <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f)
declare <4 x float> @pbrt_rgb_poly4_illum_eval(<4 x float>, <4 x float>)

define internal <4 x float> @light_eval_illum4(ptr captures(none) %light, %struct.Vec3f %rgb, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %f17 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 17
  %bk = load i32, ptr %f17, align 4
  %is_bk = icmp ne i32 %bk, 0
  br i1 %is_bk, label %use_bk, label %use_dyn
use_bk:
  %f16 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 16
  %poly4 = load <4 x float>, ptr %f16, align 4
  %sb = call <4 x float> @pbrt_rgb_poly4_illum_eval(<4 x float> %poly4, <4 x float> %lams)
  ret <4 x float> %sb
use_dyn:
  %sd = call <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f %rgb, <4 x float> %lams)
  ret <4 x float> %sd
}

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> undef, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

; Zero-CRT branchless float max (lowers directly to vmaxss, never emits libm fmaxf)
define internal float @fmax_z(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %gt = fcmp ogt float %a, %b
  %r = select i1 %gt, float %a, float %b
  ret float %r
}

; ============================================================================
; Clarberg Equal-Area Octahedral Square <-> Sphere Mapping (exact pbrt-v4)
; ============================================================================

define dso_local %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %p) nounwind memory(none) {
entry:
  %px = extractvalue %struct.Vec2f %p, 0
  %py = extractvalue %struct.Vec2f %p, 1
  %u = call float @llvm.fmuladd.f32(float 2.0, float %px, float -1.0)
  %v = call float @llvm.fmuladd.f32(float 2.0, float %py, float -1.0)
  %up = call float @llvm.fabs.f32(float %u)
  %vp = call float @llvm.fabs.f32(float %v)
  %upvp = fadd contract nsz float %up, %vp
  %sd = fsub contract nsz float 1.0, %upvp
  %d = call float @llvm.fabs.f32(float %sd)
  %r = fsub contract nsz float 1.0, %d
  %rz = fcmp oeq float %r, 0.0
  %vmu = fsub contract nsz float %vp, %up
  %q = fdiv contract nsz float %vmu, %r
  %qp1 = fadd contract nsz float %q, 1.0
  %pbase = select i1 %rz, float 1.0, float %qp1
  %phi = fmul contract nsz float %pbase, 0x3FE921FB60000000 ; pi/4
  %r2 = fmul contract nsz float %r, %r
  %zmag = fsub contract nsz float 1.0, %r2
  %z = call float @llvm.copysign.f32(float %zmag, float %sd)
  %sc = call { float, float } @pbrt_fast_sincosf(float %phi)
  %sphi0 = extractvalue { float, float } %sc, 0
  %cphi0 = extractvalue { float, float } %sc, 1
  %cphi = call float @llvm.copysign.f32(float %cphi0, float %u)
  %sphi = call float @llvm.copysign.f32(float %sphi0, float %v)
  %t2mr2 = fsub contract nsz float 2.0, %r2
  %sq = call float @lml_safe_sqrtf(float %t2mr2)
  %rsq = fmul contract nsz float %r, %sq
  %x = fmul contract nsz float %cphi, %rsq
  %y = fmul contract nsz float %sphi, %rsq
  %res = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %res
}

define dso_local %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %d) nounwind memory(none) {
entry:
  %dx = extractvalue %struct.Vec3f %d, 0
  %dy = extractvalue %struct.Vec3f %d, 1
  %dz = extractvalue %struct.Vec3f %d, 2
  %x = call float @llvm.fabs.f32(float %dx)
  %y = call float @llvm.fabs.f32(float %dy)
  %z = call float @llvm.fabs.f32(float %dz)
  %omz = fsub float 1.0, %z
  %r = call float @lml_safe_sqrtf(float %omz)
  %a = call float @llvm.maxnum.f32(float %x, float %y)
  %b0 = call float @llvm.minnum.f32(float %x, float %y)
  %az = fcmp oeq float %a, 0.0
  %bdiv = fdiv float %b0, %a
  %b = select i1 %az, float 0.0, float %bdiv
  ; Horner evaluation of 6th-degree Clarberg minimax polynomial for atan(b)*2/pi
  %p6 = call float @llvm.fmuladd.f32(float %b, float 0xBF99BE1040000000, float 0x3FA5746D00000000)
  %p5 = call float @llvm.fmuladd.f32(float %b, float %p6, float 0x3FB692C5C0000000)
  %p4 = call float @llvm.fmuladd.f32(float %b, float %p5, float 0xBFCFA8A1C0000000)
  %p3 = call float @llvm.fmuladd.f32(float %b, float %p4, float 0x3F79384B40000000)
  %p2 = call float @llvm.fmuladd.f32(float %b, float %p3, float 0x3FE45BF7C0000000)
  %phi0 = call float @llvm.fmuladd.f32(float %b, float %p2, float 0x3ED10F8960000000)
  %xlty = fcmp olt float %x, %y
  %omphi = fsub float 1.0, %phi0
  %phi = select i1 %xlty, float %omphi, float %phi0
  %v0 = fmul float %phi, %r
  %u0 = fsub float %r, %v0
  %south = fcmp olt float %dz, 0.0
  %u_s = fsub float 1.0, %v0
  %v_s = fsub float 1.0, %u0
  %u1 = select i1 %south, float %u_s, float %u0
  %v1 = select i1 %south, float %v_s, float %v0
  %u2 = call float @llvm.copysign.f32(float %u1, float %dx)
  %v2 = call float @llvm.copysign.f32(float %v1, float %dy)
  %uf0 = fadd float %u2, 1.0
  %vf0 = fadd float %v2, 1.0
  %uf = fmul float 0.5, %uf0
  %vf = fmul float 0.5, %vf0
  %r0 = insertvalue %struct.Vec2f undef, float %uf, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %vf, 1
  ret %struct.Vec2f %r1
}

; ============================================================================
; PiecewiseConstant2D (for ImageInfiniteLight importance sampling)
; ============================================================================

define internal i32 @safe_fptosi_clamped(float %v, i32 %hi_i) nounwind memory(none) alwaysinline {
entry:
  %hi_f = sitofp i32 %hi_i to float
  %ge0 = fcmp oge float %v, 0.0
  %v0 = select i1 %ge0, float %v, float 0.0
  %le_hi = fcmp ole float %v0, %hi_f
  %v1 = select i1 %le_hi, float %v0, float %hi_f
  %iv = fptosi float %v1 to i32
  %lt0 = icmp slt i32 %iv, 0
  %iv1 = select i1 %lt0, i32 0, i32 %iv
  %gt_hi = icmp sgt i32 %iv1, %hi_i
  %res = select i1 %gt_hi, i32 %hi_i, i32 %iv1
  ret i32 %res
}

; Build a 1D Vose O(1) Alias Table in double precision from non-negative weights in work_prob[0..n-1].
; Uses FIFO small queue + LIFO large stack and redirects any leftover zero-weight bin to last_pos
; so zero-weight bins can NEVER be sampled when sum > 0.
define internal void @alias_build_from_prob(i32 %n, double %sum, i32 %last_pos, ptr %out_bins, ptr %work_prob, ptr %work_small, ptr %work_large) nounwind {
entry:
  %n64 = sext i32 %n to i64
  %is_zero = fcmp ule double %sum, 0.0
  br i1 %is_zero, label %fill_unif, label %part_init

fill_unif:
  %ui = phi i32 [ 0, %entry ], [ %ui1, %fill_unif ]
  %ui64 = sext i32 %ui to i64
  %ubp = getelementptr %struct.AliasBin, ptr %out_bins, i64 %ui64
  %up_p = getelementptr %struct.AliasBin, ptr %ubp, i64 0, i32 0
  %ua_p = getelementptr %struct.AliasBin, ptr %ubp, i64 0, i32 1
  store float 1.0, ptr %up_p, align 4
  store i32 %ui, ptr %ua_p, align 4
  %ui1 = add i32 %ui, 1
  %umore = icmp slt i32 %ui1, %n
  br i1 %umore, label %fill_unif, label %done

part_init:
  %nd = sitofp i32 %n to double
  %scale = fdiv double %nd, %sum
  br label %part_loop

part_loop:
  %pi = phi i32 [ 0, %part_init ], [ %pi1, %part_next ]
  %st = phi i32 [ 0, %part_init ], [ %st_n, %part_next ]
  %lt = phi i32 [ 0, %part_init ], [ %lt_n, %part_next ]
  %pdone = icmp sge i32 %pi, %n
  br i1 %pdone, label %pair_loop, label %part_body

part_body:
  %pi64 = sext i32 %pi to i64
  %wp = getelementptr double, ptr %work_prob, i64 %pi64
  %w0 = load double, ptr %wp, align 8
  %p = fmul double %w0, %scale
  store double %p, ptr %wp, align 8
  %is_sm = fcmp olt double %p, 1.0
  br i1 %is_sm, label %push_sm, label %push_lg

push_sm:
  %st64 = sext i32 %st to i64
  %sp_p = getelementptr i32, ptr %work_small, i64 %st64
  store i32 %pi, ptr %sp_p, align 4
  %st1 = add i32 %st, 1
  br label %part_next

push_lg:
  %lt64 = sext i32 %lt to i64
  %lp_p = getelementptr i32, ptr %work_large, i64 %lt64
  store i32 %pi, ptr %lp_p, align 4
  %lt1 = add i32 %lt, 1
  br label %part_next

part_next:
  %st_n = phi i32 [ %st1, %push_sm ], [ %st, %push_lg ]
  %lt_n = phi i32 [ %lt, %push_sm ], [ %lt1, %push_lg ]
  %pi1 = add i32 %pi, 1
  br label %part_loop

pair_loop:
  %sh = phi i32 [ 0, %part_loop ], [ %sh1, %pair_next ]
  %st_p = phi i32 [ %st, %part_loop ], [ %st_p_n, %pair_next ]
  %lt_p = phi i32 [ %lt, %part_loop ], [ %lt_p_n, %pair_next ]
  %has_s = icmp slt i32 %sh, %st_p
  %has_l = icmp sgt i32 %lt_p, 0
  %both = and i1 %has_s, %has_l
  br i1 %both, label %pair_step, label %drain_lg

pair_step:
  %sh64 = sext i32 %sh to i64
  %s_ptr = getelementptr i32, ptr %work_small, i64 %sh64
  %s_idx = load i32, ptr %s_ptr, align 4
  %sh1 = add i32 %sh, 1
  %lt_dec = sub i32 %lt_p, 1
  %lt_d64 = sext i32 %lt_dec to i64
  %l_ptr = getelementptr i32, ptr %work_large, i64 %lt_d64
  %l_idx = load i32, ptr %l_ptr, align 4
  %s64 = sext i32 %s_idx to i64
  %l64 = sext i32 %l_idx to i64
  %ps_ptr = getelementptr double, ptr %work_prob, i64 %s64
  %pl_ptr = getelementptr double, ptr %work_prob, i64 %l64
  %ps = load double, ptr %ps_ptr, align 8
  %pl = load double, ptr %pl_ptr, align 8
  %ps_f0 = fptrunc double %ps to float
  %ps_ge0 = fcmp oge float %ps_f0, 0.0
  %ps_c0 = select i1 %ps_ge0, float %ps_f0, float 0.0
  %ps_le1 = fcmp ole float %ps_c0, 1.0
  %ps_f = select i1 %ps_le1, float %ps_c0, float 1.0
  %ob_s = getelementptr %struct.AliasBin, ptr %out_bins, i64 %s64
  %ob_sp = getelementptr %struct.AliasBin, ptr %ob_s, i64 0, i32 0
  %ob_sa = getelementptr %struct.AliasBin, ptr %ob_s, i64 0, i32 1
  store float %ps_f, ptr %ob_sp, align 4
  store i32 %l_idx, ptr %ob_sa, align 4
  %pl_sum = fadd double %pl, %ps
  %pl_new = fsub double %pl_sum, 1.0
  store double %pl_new, ptr %pl_ptr, align 8
  %rem_sm = fcmp olt double %pl_new, 1.0
  br i1 %rem_sm, label %repush_sm, label %repush_lg

repush_sm:
  %stp64 = sext i32 %st_p to i64
  %rs_p = getelementptr i32, ptr %work_small, i64 %stp64
  store i32 %l_idx, ptr %rs_p, align 4
  %st_p1 = add i32 %st_p, 1
  br label %pair_next

repush_lg:
  store i32 %l_idx, ptr %l_ptr, align 4
  br label %pair_next

pair_next:
  %st_p_n = phi i32 [ %st_p1, %repush_sm ], [ %st_p, %repush_lg ]
  %lt_p_n = phi i32 [ %lt_dec, %repush_sm ], [ %lt_p, %repush_lg ]
  br label %pair_loop

drain_lg:
  %dl = phi i32 [ %lt_p, %pair_loop ], [ %dl1, %drain_lg_step ]
  %dl_ok = icmp sgt i32 %dl, 0
  br i1 %dl_ok, label %drain_lg_step, label %drain_sm

drain_lg_step:
  %dl1 = sub i32 %dl, 1
  %dl64 = sext i32 %dl1 to i64
  %dlp = getelementptr i32, ptr %work_large, i64 %dl64
  %g_idx = load i32, ptr %dlp, align 4
  %g64 = sext i32 %g_idx to i64
  %ob_g = getelementptr %struct.AliasBin, ptr %out_bins, i64 %g64
  %ob_gp = getelementptr %struct.AliasBin, ptr %ob_g, i64 0, i32 0
  %ob_ga = getelementptr %struct.AliasBin, ptr %ob_g, i64 0, i32 1
  store float 1.0, ptr %ob_gp, align 4
  store i32 %g_idx, ptr %ob_ga, align 4
  br label %drain_lg

drain_sm:
  %ds = phi i32 [ %sh, %drain_lg ], [ %ds1, %drain_sm_step ]
  %ds_ok = icmp slt i32 %ds, %st_p
  br i1 %ds_ok, label %drain_sm_step, label %done

drain_sm_step:
  %ds64 = sext i32 %ds to i64
  %dsp = getelementptr i32, ptr %work_small, i64 %ds64
  %sm_idx = load i32, ptr %dsp, align 4
  %sm64 = sext i32 %sm_idx to i64
  %smp_p = getelementptr double, ptr %work_prob, i64 %sm64
  %smp = load double, ptr %smp_p, align 8
  %sm_z = fcmp ule double %smp, 0.0
  %fin_q = select i1 %sm_z, float 0.0, float 1.0
  %fin_a = select i1 %sm_z, i32 %last_pos, i32 %sm_idx
  %ob_sm = getelementptr %struct.AliasBin, ptr %out_bins, i64 %sm64
  %ob_smp = getelementptr %struct.AliasBin, ptr %ob_sm, i64 0, i32 0
  %ob_sma = getelementptr %struct.AliasBin, ptr %ob_sm, i64 0, i32 1
  store float %fin_q, ptr %ob_smp, align 4
  store i32 %fin_a, ptr %ob_sma, align 4
  %ds1 = add i32 %ds, 1
  br label %drain_sm

done:
  ret void
}

; Build 128-entry uint16_t inverse-CDF guide table (129 entries: guide[0..128])
; Exact v4o bracket invariant: for any u in [0, 1) with b = clamp(int(u * 128), 0, 127),
;   guide[b] <= o* <= guide[b+1] AND cdf[guide[b]] <= u
; where o* = max { i in [0, n-1] : cdf[i] <= u }.
define internal void @cdf_build_guide(ptr %cdf, i32 %n, ptr %out_guide) nounwind {
entry:
  store i16 0, ptr %out_guide, align 2
  %nm1 = sub i32 %n, 1
  br label %b_loop

b_loop:
  %b = phi i32 [ 1, %entry ], [ %b1, %b_store ]
  %k = phi i32 [ 0, %entry ], [ %k_cur, %b_store ]
  %bf = sitofp i32 %b to float
  %tb = fmul float %bf, 0x3F80000000000000 ; 1/128 = 0.0078125 exact power-of-2
  br label %k_loop

k_loop:
  %k_cur = phi i32 [ %k, %b_loop ], [ %k1, %k_adv ]
  %k1 = add i32 %k_cur, 1
  %k_in = icmp slt i32 %k1, %n
  br i1 %k_in, label %k_chk, label %b_store

k_chk:
  %k1_64 = sext i32 %k1 to i64
  %cp = getelementptr float, ptr %cdf, i64 %k1_64
  %cv = load float, ptr %cp, align 4
  %le = fcmp ole float %cv, %tb
  br i1 %le, label %k_adv, label %b_store

k_adv:
  br label %k_loop

b_store:
  %b64 = sext i32 %b to i64
  %gp = getelementptr i16, ptr %out_guide, i64 %b64
  %k16 = trunc i32 %k_cur to i16
  store i16 %k16, ptr %gp, align 2
  %b1 = add i32 %b, 1
  %more = icmp slt i32 %b1, 128
  br i1 %more, label %b_loop, label %finish

finish:
  %glp = getelementptr i16, ptr %out_guide, i64 128
  %nm1_16 = trunc i32 %nm1 to i16
  store i16 %nm1_16, ptr %glp, align 2
  ret void
}

; Guide-accelerated branchless cmov inverse-CDF 1D sampler (matches v4o FindIntervalBranchlessRange)
; Returns o in [0, n-1] with cdf[o] <= u < cdf[o+1] and exact remapped residual in [0, 1) via *out_rem.
define internal i32 @cdf_sample_1d_rem(ptr %cdf, i32 %n, ptr %guide, float %u_in, ptr %out_rem) nounwind memory(read, argmem: readwrite) alwaysinline {
entry:
  %u_ge0 = fcmp oge float %u_in, 0.0
  %u0 = select i1 %u_ge0, float %u_in, float 0.0
  %u_le = fcmp ole float %u0, 0x3FEFFFFFE0000000
  %u = select i1 %u_le, float %u0, float 0x3FEFFFFFE0000000
  %has_g = icmp ne ptr %guide, null
  br i1 %has_g, label %use_guide, label %full_range

use_guide:
  %u128 = fmul float %u, 128.0
  %b0 = fptosi float %u128 to i32
  %b_lt0 = icmp slt i32 %b0, 0
  %b1 = select i1 %b_lt0, i32 0, i32 %b0
  %b_gt = icmp sgt i32 %b1, 127
  %b = select i1 %b_gt, i32 127, i32 %b1
  %b64 = zext i32 %b to i64
  %b1_64 = add i64 %b64, 1
  %glp = getelementptr i16, ptr %guide, i64 %b64
  %ghp = getelementptr i16, ptr %guide, i64 %b1_64
  %lo16 = load i16, ptr %glp, align 2
  %hi16 = load i16, ptr %ghp, align 2
  %lo_g = zext i16 %lo16 to i32
  %hi_g = zext i16 %hi16 to i32
  %diff_g = sub i32 %hi_g, %lo_g
  %len_g = add i32 %diff_g, 1
  br label %bs_loop

full_range:
  br label %bs_loop

bs_loop:
  %base = phi i32 [ %lo_g, %use_guide ], [ 0, %full_range ], [ %base_n, %bs_step ]
  %len = phi i32 [ %len_g, %use_guide ], [ %n, %full_range ], [ %len_n, %bs_step ]
  %more = icmp sgt i32 %len, 1
  br i1 %more, label %bs_step, label %bs_done

bs_step:
  %half = lshr i32 %len, 1
  %mid = add i32 %base, %half
  %mid64 = zext i32 %mid to i64
  %mp = getelementptr float, ptr %cdf, i64 %mid64
  %mv = load float, ptr %mp, align 4
  %le = fcmp ole float %mv, %u
  %base_n = select i1 %le, i32 %mid, i32 %base, !unpredictable !0
  %len_n = sub i32 %len, %half
  br label %bs_loop

bs_done:
  %o64 = zext i32 %base to i64
  %o1_64 = add i64 %o64, 1
  %c0p = getelementptr float, ptr %cdf, i64 %o64
  %c1p = getelementptr float, ptr %cdf, i64 %o1_64
  %c0 = load float, ptr %c0p, align 4
  %c1 = load float, ptr %c1p, align 4
  %du = fsub float %u, %c0
  %dcdf = fsub float %c1, %c0
  %dc_pos = fcmp ogt float %dcdf, 0.0
  %rem_raw = fdiv float %du, %dcdf
  %rem0 = select i1 %dc_pos, float %rem_raw, float 0.0
  %r_ge0 = fcmp oge float %rem0, 0.0
  %r1 = select i1 %r_ge0, float %rem0, float 0.0
  %r_le = fcmp ole float %r1, 0x3FEFFFFFE0000000
  %rem = select i1 %r_le, float %r1, float 0x3FEFFFFFE0000000
  store float %rem, ptr %out_rem, align 4
  ret i32 %base
}

; Branchless O(1) 1D Alias Table sample returning index and exact remapped residual in [0, 1)
define internal i32 @alias_sample_1d_rem(ptr %bins, i32 %n, float %u_in, ptr %out_rem) nounwind memory(read, argmem: readwrite) alwaysinline {
entry:
  %u_ge0 = fcmp oge float %u_in, 0.0
  %u0 = select i1 %u_ge0, float %u_in, float 0.0
  %u_le = fcmp ole float %u0, 0x3FEFFFFFE0000000
  %u = select i1 %u_le, float %u0, float 0x3FEFFFFFE0000000
  %nf = sitofp i32 %n to float
  %un = fmul float %u, %nf
  %nm1 = sub i32 %n, 1
  %offset = call i32 @safe_fptosi_clamped(float %un, i32 %nm1)
  %off_f = sitofp i32 %offset to float
  %up0 = fsub float %un, %off_f
  %up_ge0 = fcmp oge float %up0, 0.0
  %up1 = select i1 %up_ge0, float %up0, float 0.0
  %up_le = fcmp ole float %up1, 0x3FEFFFFFE0000000
  %up = select i1 %up_le, float %up1, float 0x3FEFFFFFE0000000
  %off64 = sext i32 %offset to i64
  %bp = getelementptr %struct.AliasBin, ptr %bins, i64 %off64
  %qp = getelementptr %struct.AliasBin, ptr %bp, i64 0, i32 0
  %ap = getelementptr %struct.AliasBin, ptr %bp, i64 0, i32 1
  %q = load float, ptr %qp, align 4
  %alias = load i32, ptr %ap, align 4
  %take_self = fcmp olt float %up, %q
  %up_mq = fsub float %up, %q
  %omq = fsub float 1.0, %q
  %num = select i1 %take_self, float %up, float %up_mq
  %den0 = select i1 %take_self, float %q, float %omq
  %den = call float @llvm.maxnum.f32(float %den0, float 0x39B0000000000000) ; >= ~1e-30
  %rem0 = fdiv float %num, %den
  %r_ge0 = fcmp oge float %rem0, 0.0
  %r1 = select i1 %r_ge0, float %rem0, float 0.0
  %r_le = fcmp ole float %r1, 0x3FEFFFFFE0000000
  %rem = select i1 %r_le, float %r1, float 0x3FEFFFFFE0000000
  %idx = select i1 %take_self, i32 %offset, i32 %alias
  store float %rem, ptr %out_rem, align 4
  ret i32 %idx
}

; Compute continuous coordinate in [idx/n, (idx+1)/n) such that floor(pos*n) == idx ALWAYS (zero ULP spill!).
define internal float @pc2d_cell_pos(i32 %idx, float %rem, i32 %n, float %inv_n) nounwind memory(none) alwaysinline {
entry:
  %idxf = sitofp i32 %idx to float
  %nf = sitofp i32 %n to float
  %p0 = fadd float %idxf, %rem
  %p1 = fmul float %p0, %inv_n
  %ge0 = fcmp oge float %p1, 0.0
  %p2 = select i1 %ge0, float %p1, float 0.0
  %le1 = fcmp ole float %p2, 0x3FEFFFFFE0000000
  %p3 = select i1 %le1, float %p2, float 0x3FEFFFFFE0000000
  %chk_lo = fmul float %p3, %nf
  %is_lo = fcmp olt float %chk_lo, %idxf
  %b3 = bitcast float %p3 to i32
  %b3_up = add i32 %b3, 1
  %p3_up = bitcast i32 %b3_up to float
  %p4 = select i1 %is_lo, float %p3_up, float %p3
  %idx1 = add i32 %idx, 1
  %idx1f = sitofp i32 %idx1 to float
  %not_last = icmp slt i32 %idx1, %n
  %chk_hi1 = fmul float %p4, %nf
  %is_hi1a = fcmp oge float %chk_hi1, %idx1f
  %is_hi1 = and i1 %not_last, %is_hi1a
  %b4 = bitcast float %p4 to i32
  %b4_dn = sub i32 %b4, 1
  %p4_dn = bitcast i32 %b4_dn to float
  %p5 = select i1 %is_hi1, float %p4_dn, float %p4
  %chk_hi2 = fmul float %p5, %nf
  %is_hi2a = fcmp oge float %chk_hi2, %idx1f
  %is_hi2 = and i1 %not_last, %is_hi2a
  %b5 = bitcast float %p5 to i32
  %b5_dn = sub i32 %b5, 1
  %p5_dn = bitcast i32 %b5_dn to float
  %res = select i1 %is_hi2, float %p5_dn, float %p5
  ret float %res
}

; Keep radiance and density at source precision. The CDF is built from FP32 weights.
define internal <4 x float> @pc2d_read_packed(ptr captures(none) %packed, i64 %cidx) nounwind memory(read) alwaysinline {
entry:
  %fp = getelementptr inbounds <4 x float>, ptr %packed, i64 %cidx
  %fv32 = load <4 x float>, ptr %fp, align 16
  ret <4 x float> %fv32
}

define internal void @pc2d_store_packed_px(ptr noalias captures(none) %packed, ptr noalias captures(none) %pdfs, i64 %idx, float %r0, float %g0, float %b0) nounwind alwaysinline {
entry:
  %r_ok0 = fcmp ogt float %r0, 0.0
  %r_ok1 = fcmp olt float %r0, 0x7FF0000000000000
  %r_ok = and i1 %r_ok0, %r_ok1
  %r = select i1 %r_ok, float %r0, float 0.0
  %g_ok0 = fcmp ogt float %g0, 0.0
  %g_ok1 = fcmp olt float %g0, 0x7FF0000000000000
  %g_ok = and i1 %g_ok0, %g_ok1
  %g = select i1 %g_ok, float %g0, float 0.0
  %b_ok0 = fcmp ogt float %b0, 0.0
  %b_ok1 = fcmp olt float %b0, 0x7FF0000000000000
  %b_ok = and i1 %b_ok0, %b_ok1
  %b = select i1 %b_ok, float %b0, float 0.0
  %pdf_p = getelementptr inbounds float, ptr %pdfs, i64 %idx
  %pdf = load float, ptr %pdf_p, align 4
  %v0 = insertelement <4 x float> undef, float %r, i32 0
  %v1 = insertelement <4 x float> %v0, float %g, i32 1
  %v2 = insertelement <4 x float> %v1, float %b, i32 2
  %v4 = insertelement <4 x float> %v2, float %pdf, i32 3
  %dst_f = getelementptr inbounds <4 x float>, ptr %packed, i64 %idx
  store <4 x float> %v4, ptr %dst_f, align 16
  ret void
}

define internal void @pc2d_pack_rows(ptr noalias captures(none) %packed, ptr noalias captures(none) %pdfs, ptr noalias captures(none) %ipix, ptr captures(none) %img, i64 %nu64, i64 %ich64, i32 %mode, i64 %y0, i64 %y1) nounwind {
entry:
  %empty = icmp sge i64 %y0, %y1
  br i1 %empty, label %done, label %disp
disp:
  switch i32 %mode, label %slow_y [
    i32 2, label %f32_y
    i32 1, label %f16_y
  ]

f32_y:
  %iy32 = phi i64 [ %y0, %disp ], [ %iy32_n, %f32_ynext ]
  %ro32 = mul nuw nsw i64 %iy32, %nu64
  br label %f32_x
f32_x:
  %ix32 = phi i64 [ 0, %f32_y ], [ %ix32_n, %f32_x ]
  %idx32 = add nuw nsw i64 %ro32, %ix32
  %off32 = mul nuw nsw i64 %idx32, %ich64
  %fp0 = getelementptr inbounds float, ptr %ipix, i64 %off32
  %fp1 = getelementptr inbounds float, ptr %fp0, i64 1
  %fp2 = getelementptr inbounds float, ptr %fp0, i64 2
  %cr32 = load float, ptr %fp0, align 4
  %cg32 = load float, ptr %fp1, align 4
  %cb32 = load float, ptr %fp2, align 4
  call void @pc2d_store_packed_px(ptr %packed, ptr %pdfs, i64 %idx32, float %cr32, float %cg32, float %cb32)
  %ix32_n = add nuw nsw i64 %ix32, 1
  %x32_more = icmp slt i64 %ix32_n, %nu64
  br i1 %x32_more, label %f32_x, label %f32_ynext
f32_ynext:
  %iy32_n = add nuw nsw i64 %iy32, 1
  %y32_more = icmp slt i64 %iy32_n, %y1
  br i1 %y32_more, label %f32_y, label %done

f16_y:
  %iy16 = phi i64 [ %y0, %disp ], [ %iy16_n, %f16_ynext ]
  %ro16 = mul nuw nsw i64 %iy16, %nu64
  br label %f16_x
f16_x:
  %ix16 = phi i64 [ 0, %f16_y ], [ %ix16_n, %f16_x ]
  %idx16 = add nuw nsw i64 %ro16, %ix16
  %off16 = mul nuw nsw i64 %idx16, %ich64
  %hp0 = getelementptr inbounds half, ptr %ipix, i64 %off16
  %hp1 = getelementptr inbounds half, ptr %hp0, i64 1
  %hp2 = getelementptr inbounds half, ptr %hp0, i64 2
  %hr0 = load half, ptr %hp0, align 2
  %hg0 = load half, ptr %hp1, align 2
  %hb0 = load half, ptr %hp2, align 2
  %cr16 = fpext half %hr0 to float
  %cg16 = fpext half %hg0 to float
  %cb16 = fpext half %hb0 to float
  call void @pc2d_store_packed_px(ptr %packed, ptr %pdfs, i64 %idx16, float %cr16, float %cg16, float %cb16)
  %ix16_n = add nuw nsw i64 %ix16, 1
  %x16_more = icmp slt i64 %ix16_n, %nu64
  br i1 %x16_more, label %f16_x, label %f16_ynext
f16_ynext:
  %iy16_n = add nuw nsw i64 %iy16, 1
  %y16_more = icmp slt i64 %iy16_n, %y1
  br i1 %y16_more, label %f16_y, label %done

slow_y:
  %iys = phi i64 [ %y0, %disp ], [ %iys_n, %slow_ynext ]
  %ros = mul nuw nsw i64 %iys, %nu64
  %iys32 = trunc i64 %iys to i32
  br label %slow_x
slow_x:
  %ixs = phi i64 [ 0, %slow_y ], [ %ixs_n, %slow_x ]
  %idxs = add nuw nsw i64 %ros, %ixs
  %ixs32 = trunc i64 %ixs to i32
  %crs = call float @lml_img_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 0, i32 3)
  %cgs = call float @lml_img_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 1, i32 3)
  %cbs = call float @lml_img_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 2, i32 3)
  call void @pc2d_store_packed_px(ptr %packed, ptr %pdfs, i64 %idxs, float %crs, float %cgs, float %cbs)
  %ixs_n = add nuw nsw i64 %ixs, 1
  %xs_more = icmp slt i64 %ixs_n, %nu64
  br i1 %xs_more, label %slow_x, label %slow_ynext
slow_ynext:
  %iys_n = add nuw nsw i64 %iys, 1
  %ys_more = icmp slt i64 %iys_n, %y1
  br i1 %ys_more, label %slow_y, label %done

done:
  ret void
}

define internal void @pc2d_pack_worker(i64 %y0, i64 %y1, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %c0 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %ctx, i64 0, i32 6
  %packed = load ptr, ptr %c0, align 8
  %pdfs = load ptr, ptr %c1, align 8
  %ipix = load ptr, ptr %c2, align 8
  %img = load ptr, ptr %c3, align 8
  %nu64 = load i64, ptr %c4, align 8
  %ich64 = load i64, ptr %c5, align 8
  %mode = load i32, ptr %c6, align 4
  call void @pc2d_pack_rows(ptr %packed, ptr %pdfs, ptr %ipix, ptr %img, i64 %nu64, i64 %ich64, i32 %mode, i64 %y0, i64 %y1)
  ret void
}

; Co-locate envmap {r, g, b, pdf} into ONE cache-line-friendly pixel array and free pdf_grid.
define internal void @pc2d_attach_rgb_pack(ptr noalias captures(none) %pc2, ptr noalias captures(none) %img) nounwind {
entry:
  %pctx = alloca %struct.Pc2dPackCtx, align 8
  %p_null = icmp eq ptr %pc2, null
  %i_null = icmp eq ptr %img, null
  %bad0 = or i1 %p_null, %i_null
  br i1 %bad0, label %done, label %ld_hdr

ld_hdr:
  %f0 = getelementptr inbounds %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f6 = getelementptr inbounds %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 6
  %f8 = getelementptr inbounds %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 8
  %f11 = getelementptr inbounds %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 11
  %f12 = getelementptr inbounds %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 12
  %nu = load i32, ptr %f0, align 4
  %nv = load i32, ptr %f1, align 4
  %pdfs = load ptr, ptr %f6, align 8
  %flags = load i32, ptr %f8, align 4
  %nu_b = icmp sle i32 %nu, 0
  %nv_b = icmp sle i32 %nv, 0
  %pdf_n = icmp eq ptr %pdfs, null
  %b01 = or i1 %nu_b, %nv_b
  %bad1 = or i1 %b01, %pdf_n
  br i1 %bad1, label %done, label %alloc_pack

alloc_pack:
  %nu64 = sext i32 %nu to i64
  %nv64 = sext i32 %nv to i64
  %npix = mul nsw i64 %nu64, %nv64
  %bytes = shl i64 %npix, 4
  %packed = call ptr @lml_alloc(i64 %bytes)
  %pk_null = icmp eq ptr %packed, null
  br i1 %pk_null, label %done, label %img_meta

img_meta:
  %ich_p = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 2
  %ifmt_p = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 3
  %ipix_p = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 6
  %ich = load i32, ptr %ich_p, align 4
  %ifmt = load i32, ptr %ifmt_p, align 4
  %ipix = load ptr, ptr %ipix_p, align 8
  %ich_ok = icmp sge i32 %ich, 3
  %ipix_ok = icmp ne ptr %ipix, null
  %idirect = and i1 %ich_ok, %ipix_ok
  %ich64 = sext i32 %ich to i64
  %is_if32 = icmp eq i32 %ifmt, 2
  %is_if16 = icmp eq i32 %ifmt, 1
  %fast_if32 = and i1 %idirect, %is_if32
  %fast_if16 = and i1 %idirect, %is_if16
  %m1 = select i1 %fast_if16, i32 1, i32 0
  %mode = select i1 %fast_if32, i32 2, i32 %m1
  %nthr = call i32 @lml_parallel_num_threads()
  %p0 = icmp sge i64 %npix, 16384
  %p1 = icmp sgt i32 %nv, 1
  %p2 = icmp sgt i32 %nthr, 1
  %p01 = and i1 %p0, %p1
  %do_par = and i1 %p01, %p2
  br i1 %do_par, label %pack_par, label %pack_ser

pack_par:
  %k0 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 0
  %k1 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 1
  %k2 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 2
  %k3 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 3
  %k4 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 4
  %k5 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 5
  %k6 = getelementptr inbounds %struct.Pc2dPackCtx, ptr %pctx, i64 0, i32 6
  store ptr %packed, ptr %k0, align 8
  store ptr %pdfs, ptr %k1, align 8
  store ptr %ipix, ptr %k2, align 8
  store ptr %img, ptr %k3, align 8
  store i64 %nu64, ptr %k4, align 8
  store i64 %ich64, ptr %k5, align 8
  store i32 %mode, ptr %k6, align 4
  %nthr64 = sext i32 %nthr to i64
  %t4 = shl nuw nsw i64 %nthr64, 2
  %ch0 = sdiv i64 %nv64, %t4
  %ch_lt1 = icmp slt i64 %ch0, 1
  %chunk = select i1 %ch_lt1, i64 1, i64 %ch0
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 %chunk, ptr @pc2d_pack_worker, ptr %pctx)
  br label %commit

pack_ser:
  call void @pc2d_pack_rows(ptr %packed, ptr %pdfs, ptr %ipix, ptr %img, i64 %nu64, i64 %ich64, i32 %mode, i64 0, i64 %nv64)
  br label %commit

commit:
  call void @lml_free(ptr %pdfs)
  store ptr null, ptr %f6, align 8
  store ptr %packed, ptr %f11, align 8
  %new_flags = or i32 %flags, 2
  store i32 %new_flags, ptr %f8, align 4
  br label %done

done:
  ret void
}

define internal void @pc2d_cdf_rows(ptr noalias captures(none) %values, ptr noalias captures(none) %c_pdfs, ptr noalias captures(none) %c_ccdf, ptr noalias captures(none) %c_marg_w, ptr captures(none) %c_cg, i32 %nu, i1 %use_cg, double %inv_nu_d, i64 %v0, i64 %v1) nounwind {
entry:
  %nu64 = sext i32 %nu to i64
  %nu_p1 = add nuw nsw i64 %nu64, 1
  br label %v_loop

v_loop:
  %cv64 = phi i64 [ %v0, %entry ], [ %cv64_n, %v_next ]
  %vd = icmp sge i64 %cv64, %v1
  br i1 %vd, label %done, label %v_init

v_init:
  %c_row_px = mul nuw nsw i64 %cv64, %nu64
  %c_row_cdf_off = mul nuw nsw i64 %cv64, %nu_p1
  %c_row_cdf = getelementptr inbounds float, ptr %c_ccdf, i64 %c_row_cdf_off
  br label %u_sum

u_sum:
  %cu = phi i32 [ 0, %v_init ], [ %cu1, %u_sum ]
  %crsum = phi double [ 0.0, %v_init ], [ %crsum1, %u_sum ]
  %crlast = phi i32 [ 0, %v_init ], [ %crlast1, %u_sum ]
  %cu64 = zext i32 %cu to i64
  %cgidx = add nuw nsw i64 %c_row_px, %cu64
  %cvp = getelementptr inbounds float, ptr %values, i64 %cgidx
  %craw = load float, ptr %cvp, align 4
  %cav = call float @llvm.fabs.f32(float %craw)
  %cfin = fcmp olt float %cav, 0x7FF0000000000000
  %ccl = select i1 %cfin, float %cav, float 0.0
  %cpp = getelementptr inbounds float, ptr %c_pdfs, i64 %cgidx
  store float %ccl, ptr %cpp, align 4
  %ccd = fpext float %ccl to double
  %crsum1 = fadd double %crsum, %ccd
  %cu_pos = fcmp ogt float %ccl, 0.0
  %crlast1 = select i1 %cu_pos, i32 %cu, i32 %crlast
  %cu1 = add nuw nsw i32 %cu, 1
  %cu_more = icmp slt i32 %cu1, %nu
  br i1 %cu_more, label %u_sum, label %u_build

u_build:
  store float 0.0, ptr %c_row_cdf, align 4
  %cr_pos = fcmp ogt double %crsum1, 0.0
  br i1 %cr_pos, label %u_pos_init, label %u_unif

u_pos_init:
  %inv_rsum = fdiv double 1.0, %crsum1
  br label %u_pos

u_pos:
  %cu2 = phi i32 [ 0, %u_pos_init ], [ %cu2_n, %u_pos ]
  %cacc = phi double [ 0.0, %u_pos_init ], [ %cacc1, %u_pos ]
  %cu2_64 = zext i32 %cu2 to i64
  %cgidx2 = add nuw nsw i64 %c_row_px, %cu2_64
  %cpp2 = getelementptr inbounds float, ptr %c_pdfs, i64 %cgidx2
  %cpv2 = load float, ptr %cpp2, align 4
  %cpvd2 = fpext float %cpv2 to double
  %cacc1 = fadd double %cacc, %cpvd2
  %c_at_end = icmp sge i32 %cu2, %crlast1
  %c_rat = fmul double %cacc1, %inv_rsum
  %c_f0 = fptrunc double %c_rat to float
  %c_le1 = fcmp ole float %c_f0, 1.0
  %c_f1 = select i1 %c_le1, float %c_f0, float 1.0
  %c_val = select i1 %c_at_end, float 1.0, float %c_f1
  %cu2_p1 = add nuw nsw i64 %cu2_64, 1
  %cdst = getelementptr inbounds float, ptr %c_row_cdf, i64 %cu2_p1
  store float %c_val, ptr %cdst, align 4
  %cu2_n = add nuw nsw i32 %cu2, 1
  %cu2_more = icmp slt i32 %cu2_n, %nu
  br i1 %cu2_more, label %u_pos, label %u_guide_chk

u_unif:
  %cu3 = phi i32 [ 0, %u_build ], [ %cu3_n, %u_unif ]
  %cu3_n = add nuw nsw i32 %cu3, 1
  %cu3_n64 = zext i32 %cu3_n to i64
  %cu3_last = icmp eq i32 %cu3_n, %nu
  %cu3_d = sitofp i32 %cu3_n to double
  %cu3_r = fmul double %cu3_d, %inv_nu_d
  %cu3_f = fptrunc double %cu3_r to float
  %cu3_v = select i1 %cu3_last, float 1.0, float %cu3_f
  %cu3_dst = getelementptr inbounds float, ptr %c_row_cdf, i64 %cu3_n64
  store float %cu3_v, ptr %cu3_dst, align 4
  %cu3_more = icmp slt i32 %cu3_n, %nu
  br i1 %cu3_more, label %u_unif, label %u_guide_chk

u_guide_chk:
  br i1 %use_cg, label %do_cg, label %v_next

do_cg:
  %cg_off = mul nuw nsw i64 %cv64, 129
  %cg_row = getelementptr inbounds i16, ptr %c_cg, i64 %cg_off
  call void @cdf_build_guide(ptr %c_row_cdf, i32 %nu, ptr %cg_row)
  br label %v_next

v_next:
  %cmw_p = getelementptr inbounds double, ptr %c_marg_w, i64 %cv64
  store double %crsum1, ptr %cmw_p, align 8
  %cv64_n = add nuw nsw i64 %cv64, 1
  br label %v_loop

done:
  ret void
}

define internal void @pc2d_cdf_rows_worker(i64 %v0, i64 %v1, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %c0 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 7
  %values = load ptr, ptr %c0, align 8
  %c_pdfs = load ptr, ptr %c1, align 8
  %c_ccdf = load ptr, ptr %c2, align 8
  %c_marg_w = load ptr, ptr %c3, align 8
  %c_cg = load ptr, ptr %c4, align 8
  %nu = load i32, ptr %c5, align 4
  %ucg_i = load i32, ptr %c6, align 4
  %inv_nu_d = load double, ptr %c7, align 8
  %use_cg = icmp ne i32 %ucg_i, 0
  call void @pc2d_cdf_rows(ptr %values, ptr %c_pdfs, ptr %c_ccdf, ptr %c_marg_w, ptr %c_cg, i32 %nu, i1 %use_cg, double %inv_nu_d, i64 %v0, i64 %v1)
  ret void
}

define internal void @pc2d_norm_rows(ptr noalias captures(none) %c_pdfs, ptr noalias captures(none) %row_max_d, i64 %nu64, double %cscale_pdf, i64 %v0, i64 %v1) nounwind {
entry:
  br label %v_loop
v_loop:
  %cv = phi i64 [ %v0, %entry ], [ %cv_n, %v_next ]
  %vd = icmp sge i64 %cv, %v1
  br i1 %vd, label %done, label %u_init
u_init:
  %base = mul nuw nsw i64 %cv, %nu64
  br label %u_loop
u_loop:
  %cu = phi i64 [ 0, %u_init ], [ %cu_n, %u_loop ]
  %rmax = phi float [ 0.0, %u_init ], [ %rmax1, %u_loop ]
  %idx = add nuw nsw i64 %base, %cu
  %ckp = getelementptr inbounds float, ptr %c_pdfs, i64 %idx
  %ckv = load float, ptr %ckp, align 4
  %ckd = fpext float %ckv to double
  %ckpdf_d = fmul double %ckd, %cscale_pdf
  %ckpdf = fptrunc double %ckpdf_d to float
  store float %ckpdf, ptr %ckp, align 4
  %rmax1 = call float @fmax_z(float %rmax, float %ckpdf)
  %cu_n = add nuw nsw i64 %cu, 1
  %umore = icmp slt i64 %cu_n, %nu64
  br i1 %umore, label %u_loop, label %v_next
v_next:
  %rm_d = fpext float %rmax1 to double
  %rmp = getelementptr inbounds double, ptr %row_max_d, i64 %cv
  store double %rm_d, ptr %rmp, align 8
  %cv_n = add nuw nsw i64 %cv, 1
  br label %v_loop
done:
  ret void
}

define internal void @pc2d_norm_worker(i64 %v0, i64 %v1, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %c0 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %ctx, i64 0, i32 3
  %c_pdfs = load ptr, ptr %c0, align 8
  %row_max_d = load ptr, ptr %c1, align 8
  %nu64 = load i64, ptr %c2, align 8
  %cscale_pdf = load double, ptr %c3, align 8
  call void @pc2d_norm_rows(ptr %c_pdfs, ptr %row_max_d, i64 %nu64, double %cscale_pdf, i64 %v0, i64 %v1)
  ret void
}

define dso_local i32 @pbrt_pc2d_init(ptr noalias captures(none) %pc2, ptr noalias captures(none) %values, i32 %nu, i32 %nv) nounwind {
entry:
  %rctx = alloca %struct.Pc2dCdfRowCtx, align 8
  %nctx = alloca %struct.Pc2dNormCtx, align 8
  %pc_null = icmp eq ptr %pc2, null
  br i1 %pc_null, label %ret_fail, label %zero_init

zero_init:
  %f0 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f2 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 2
  %f3 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 3
  %f4 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 4
  %f5 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 5
  %f6 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 6
  %f7 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 7
  %f8 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 8
  %f9 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 9
  %f10 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 10
  %f11 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 11
  %f12 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 12
  store i32 0, ptr %f0, align 4
  store i32 0, ptr %f1, align 4
  store float 0.0, ptr %f2, align 4
  store float 0.0, ptr %f3, align 4
  store ptr null, ptr %f4, align 8
  store ptr null, ptr %f5, align 8
  store ptr null, ptr %f6, align 8
  store float 0.0, ptr %f7, align 4
  store i32 0, ptr %f8, align 4
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8
  store ptr null, ptr %f11, align 8
  store float 0.0, ptr %f12, align 4
  %nu_bad = icmp sle i32 %nu, 0
  %nv_bad = icmp sle i32 %nv, 0
  %vp_bad = icmp eq ptr %values, null
  %b01 = or i1 %nu_bad, %nv_bad
  %in_bad = or i1 %b01, %vp_bad
  br i1 %in_bad, label %ret_fail, label %chk_size

chk_size:
  %nu64 = sext i32 %nu to i64
  %nv64 = sext i32 %nv to i64
  %npix = mul i64 %nu64, %nv64
  %np_lo = icmp sle i64 %npix, 0
  %np_hi = icmp sgt i64 %npix, 268435456
  %np_bad = or i1 %np_lo, %np_hi
  br i1 %np_bad, label %ret_fail, label %dispatch

dispatch:
  %use_cdf = icmp sge i64 %npix, 4096
  br i1 %use_cdf, label %cdf_alloc, label %flat_alloc

ret_fail:
  ret i32 0

; ---- Small distributions (< 4096 px): flat Vose 2D alias table ----
flat_alloc:
  %marg_bytes = shl i64 %nv64, 3
  %cond_bytes = shl i64 %npix, 3
  %pdf_bytes = shl i64 %npix, 2
  %nu_gt = icmp sgt i64 %nu64, %nv64
  %max_n = select i1 %nu_gt, i64 %nu64, i64 %nv64
  %wp_bytes = shl i64 %max_n, 3
  %wi_bytes = shl i64 %max_n, 2
  %marg_alias = call ptr @pbrt_alloc_dense(i64 %marg_bytes)
  %cond_alias = call ptr @pbrt_alloc_dense(i64 %cond_bytes)
  %pdf_grid = call ptr @pbrt_alloc_dense(i64 %pdf_bytes)
  %work_prob = call ptr @pbrt_alloc_dense(i64 %wp_bytes)
  %work_small = call ptr @pbrt_alloc_dense(i64 %wi_bytes)
  %work_large = call ptr @pbrt_alloc_dense(i64 %wi_bytes)
  %marg_w = call ptr @pbrt_alloc_dense(i64 %marg_bytes)
  %n0 = icmp eq ptr %marg_alias, null
  %n1 = icmp eq ptr %cond_alias, null
  %n2 = icmp eq ptr %pdf_grid, null
  %n3 = icmp eq ptr %work_prob, null
  %n4 = icmp eq ptr %work_small, null
  %n5 = icmp eq ptr %work_large, null
  %n6 = icmp eq ptr %marg_w, null
  %o01 = or i1 %n0, %n1
  %o23 = or i1 %n2, %n3
  %o45 = or i1 %n4, %n5
  %o03 = or i1 %o01, %o23
  %o46 = or i1 %o45, %n6
  %any_oom = or i1 %o03, %o46
  br i1 %any_oom, label %fail_flat, label %row_loop

fail_flat:
  call void @lml_free(ptr %marg_alias)
  call void @lml_free(ptr %cond_alias)
  call void @lml_free(ptr %pdf_grid)
  call void @lml_free(ptr %work_prob)
  call void @lml_free(ptr %work_small)
  call void @lml_free(ptr %work_large)
  call void @lml_free(ptr %marg_w)
  ret i32 0

row_loop:
  %v = phi i32 [ 0, %flat_alloc ], [ %v1, %row_finish ]
  %tot_sum = phi double [ 0.0, %flat_alloc ], [ %tot_sum1, %row_finish ]
  %m_last = phi i32 [ 0, %flat_alloc ], [ %m_last1, %row_finish ]
  %vdone = icmp sge i32 %v, %nv
  br i1 %vdone, label %build_marg, label %row_init

row_init:
  %v64 = sext i32 %v to i64
  %row_off = mul i64 %v64, %nu64
  br label %u_loop

u_loop:
  %u = phi i32 [ 0, %row_init ], [ %u1, %u_loop ]
  %rsum = phi double [ 0.0, %row_init ], [ %rsum1, %u_loop ]
  %rlast = phi i32 [ 0, %row_init ], [ %rlast1, %u_loop ]
  %u64 = sext i32 %u to i64
  %gidx = add i64 %row_off, %u64
  %vp = getelementptr float, ptr %values, i64 %gidx
  %raw = load float, ptr %vp, align 4
  %av = call float @llvm.fabs.f32(float %raw)
  %is_fin = fcmp olt float %av, 0x7FF0000000000000
  %clean = select i1 %is_fin, float %av, float 0.0
  %pp = getelementptr float, ptr %pdf_grid, i64 %gidx
  store float %clean, ptr %pp, align 4
  %cd = fpext float %clean to double
  %wp_u = getelementptr double, ptr %work_prob, i64 %u64
  store double %cd, ptr %wp_u, align 8
  %rsum1 = fadd double %rsum, %cd
  %u_pos = fcmp ogt float %clean, 0.0
  %rlast1 = select i1 %u_pos, i32 %u, i32 %rlast
  %u1 = add i32 %u, 1
  %umore = icmp slt i32 %u1, %nu
  br i1 %umore, label %u_loop, label %row_finish

row_finish:
  %cond_row = getelementptr %struct.AliasBin, ptr %cond_alias, i64 %row_off
  call void @alias_build_from_prob(i32 %nu, double %rsum1, i32 %rlast1, ptr %cond_row, ptr %work_prob, ptr %work_small, ptr %work_large)
  %mw_p = getelementptr double, ptr %marg_w, i64 %v64
  store double %rsum1, ptr %mw_p, align 8
  %tot_sum1 = fadd double %tot_sum, %rsum1
  %r_pos = fcmp ogt double %rsum1, 0.0
  %m_last1 = select i1 %r_pos, i32 %v, i32 %m_last
  %v1 = add i32 %v, 1
  br label %row_loop

build_marg:
  call void @alias_build_from_prob(i32 %nv, double %tot_sum, i32 %m_last, ptr %marg_alias, ptr %marg_w, ptr %work_small, ptr %work_large)
  call void @lml_free(ptr %work_prob)
  call void @lml_free(ptr %work_small)
  call void @lml_free(ptr %work_large)
  call void @lml_free(ptr %marg_w)
  %tot_pos = fcmp ogt double %tot_sum, 0.0
  br i1 %tot_pos, label %norm_pdf_init, label %finish_zero

norm_pdf_init:
  %npix_d = sitofp i64 %npix to double
  %int_d = fdiv double %tot_sum, %npix_d
  %int_f = fptrunc double %int_d to float
  %scale_pdf = fdiv double %npix_d, %tot_sum
  br label %norm_pdf_loop

norm_pdf_loop:
  %ki = phi i64 [ 0, %norm_pdf_init ], [ %ki1, %norm_pdf_loop ]
  %f_mpdf = phi float [ 0.0, %norm_pdf_init ], [ %f_mpdf1, %norm_pdf_loop ]
  %kp = getelementptr float, ptr %pdf_grid, i64 %ki
  %kv = load float, ptr %kp, align 4
  %kd = fpext float %kv to double
  %kpdf_d = fmul double %kd, %scale_pdf
  %kpdf = fptrunc double %kpdf_d to float
  store float %kpdf, ptr %kp, align 4
  %f_mpdf1 = call float @llvm.maxnum.f32(float %f_mpdf, float %kpdf)
  %ki1 = add i64 %ki, 1
  %kmore = icmp slt i64 %ki1, %npix
  br i1 %kmore, label %norm_pdf_loop, label %finish_flat

finish_zero:
  br label %finish_flat

finish_flat:
  %int_fin = phi float [ %int_f, %norm_pdf_loop ], [ 0.0, %finish_zero ]
  %mpdf_fin = phi float [ %f_mpdf1, %norm_pdf_loop ], [ 0.0, %finish_zero ]
  %nuf = sitofp i32 %nu to float
  %nvf = sitofp i32 %nv to float
  %inv_nu = fdiv float 1.0, %nuf
  %inv_nv = fdiv float 1.0, %nvf
  store i32 %nu, ptr %f0, align 4
  store i32 %nv, ptr %f1, align 4
  store float %inv_nu, ptr %f2, align 4
  store float %inv_nv, ptr %f3, align 4
  store ptr %marg_alias, ptr %f4, align 8
  store ptr %cond_alias, ptr %f5, align 8
  store ptr %pdf_grid, ptr %f6, align 8
  store float %int_fin, ptr %f7, align 4
  store i32 0, ptr %f8, align 4
  store float %mpdf_fin, ptr %f12, align 4
  ret i32 1

; ---- Large distributions (>= 4096 px): v4o-style contiguous CDF + 128-entry uint16_t guide tables ----
; Only touches bright sky pixels during sampling (L2/L3 resident!), halves table RAM vs alias, preserves 2D QMC stratification!
cdf_alloc:
  %nu_p1 = add i64 %nu64, 1
  %nv_p1 = add i64 %nv64, 1
  %mcdf_bytes = shl i64 %nv_p1, 2
  %ccdf_cnt = mul i64 %nv64, %nu_p1
  %ccdf_bytes = shl i64 %ccdf_cnt, 2
  %cpdf_bytes = shl i64 %npix, 2
  %cmw_bytes = shl i64 %nv64, 3

  %mg_lo = icmp sgt i32 %nv, 16
  %mg_hi = icmp sle i32 %nv, 65535
  %use_mg = and i1 %mg_lo, %mg_hi
  %cg_lo = icmp sgt i32 %nu, 16
  %cg_hi = icmp sle i32 %nu, 65535
  %use_cg = and i1 %cg_lo, %cg_hi

  %c_mcdf = call ptr @pbrt_alloc_dense(i64 %mcdf_bytes)
  %c_ccdf = call ptr @pbrt_alloc_dense(i64 %ccdf_bytes)
  %c_pdfs = call ptr @pbrt_alloc_dense(i64 %cpdf_bytes)
  %c_marg_w = call ptr @pbrt_alloc_dense(i64 %cmw_bytes)
  br i1 %use_mg, label %alloc_mg, label %skip_mg
alloc_mg:
  %mg_alloc = call ptr @lml_alloc_zero(i64 258) ; 129 * 2B
  br label %chk_cg_alloc
skip_mg:
  br label %chk_cg_alloc
chk_cg_alloc:
  %c_mg = phi ptr [ %mg_alloc, %alloc_mg ], [ null, %skip_mg ]
  br i1 %use_cg, label %alloc_cg, label %skip_cg
alloc_cg:
  %cg_bytes = mul i64 %nv64, 258 ; nv * 129 * 2B
  %cg_alloc = call ptr @pbrt_alloc_dense(i64 %cg_bytes)
  br label %chk_cdf_oom
skip_cg:
  br label %chk_cdf_oom
chk_cdf_oom:
  %c_cg = phi ptr [ %cg_alloc, %alloc_cg ], [ null, %skip_cg ]
  %co0 = icmp eq ptr %c_mcdf, null
  %co1 = icmp eq ptr %c_ccdf, null
  %co2 = icmp eq ptr %c_pdfs, null
  %co3 = icmp eq ptr %c_marg_w, null
  %mg_null = icmp eq ptr %c_mg, null
  %mg_fail = and i1 %use_mg, %mg_null
  %cg_null = icmp eq ptr %c_cg, null
  %cg_fail = and i1 %use_cg, %cg_null
  %co01 = or i1 %co0, %co1
  %co23 = or i1 %co2, %co3
  %co45 = or i1 %mg_fail, %cg_fail
  %co03 = or i1 %co01, %co23
  %c_oom = or i1 %co03, %co45
  br i1 %c_oom, label %fail_cdf, label %cdf_row_prep

fail_cdf:
  call void @lml_free(ptr %c_mcdf)
  call void @lml_free(ptr %c_ccdf)
  call void @lml_free(ptr %c_pdfs)
  call void @lml_free(ptr %c_marg_w)
  call void @lml_free(ptr %c_mg)
  call void @lml_free(ptr %c_cg)
  ret i32 0

cdf_row_prep:
  %nu_d = sitofp i32 %nu to double
  %inv_nu_d = fdiv double 1.0, %nu_d
  %nv_d = sitofp i32 %nv to double
  %inv_nv_d = fdiv double 1.0, %nv_d
  %cdf_thr = call i32 @lml_parallel_num_threads()
  %cp0 = icmp sge i64 %npix, 16384
  %cp1 = icmp sgt i32 %nv, 1
  %cp2 = icmp sgt i32 %cdf_thr, 1
  %cp01 = and i1 %cp0, %cp1
  %cdf_par = and i1 %cp01, %cp2
  br i1 %cdf_par, label %cdf_rows_par, label %cdf_rows_ser

cdf_rows_par:
  %ucg_i = zext i1 %use_cg to i32
  %rc0 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 0
  %rc1 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 1
  %rc2 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 2
  %rc3 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 3
  %rc4 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 4
  %rc5 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 5
  %rc6 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 6
  %rc7 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 7
  store ptr %values, ptr %rc0, align 8
  store ptr %c_pdfs, ptr %rc1, align 8
  store ptr %c_ccdf, ptr %rc2, align 8
  store ptr %c_marg_w, ptr %rc3, align 8
  store ptr %c_cg, ptr %rc4, align 8
  store i32 %nu, ptr %rc5, align 4
  store i32 %ucg_i, ptr %rc6, align 4
  store double %inv_nu_d, ptr %rc7, align 8
  %cthr64 = sext i32 %cdf_thr to i64
  %ct4 = shl nuw nsw i64 %cthr64, 2
  %cch0 = sdiv i64 %nv64, %ct4
  %cch_lt1 = icmp slt i64 %cch0, 1
  %cchunk = select i1 %cch_lt1, i64 1, i64 %cch0
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 %cchunk, ptr @pc2d_cdf_rows_worker, ptr %rctx)
  br label %cdf_v_reduce

cdf_rows_ser:
  call void @pc2d_cdf_rows(ptr %values, ptr %c_pdfs, ptr %c_ccdf, ptr %c_marg_w, ptr %c_cg, i32 %nu, i1 %use_cg, double %inv_nu_d, i64 0, i64 %nv64)
  br label %cdf_v_reduce

cdf_v_reduce:
  %cv = phi i32 [ 0, %cdf_rows_par ], [ 0, %cdf_rows_ser ], [ %cv1, %cdf_v_reduce ]
  %c_tot_sum_p = phi double [ 0.0, %cdf_rows_par ], [ 0.0, %cdf_rows_ser ], [ %c_tot_sum, %cdf_v_reduce ]
  %cm_last_p = phi i32 [ 0, %cdf_rows_par ], [ 0, %cdf_rows_ser ], [ %cm_last, %cdf_v_reduce ]
  %cv64 = zext i32 %cv to i64
  %cmw_rp = getelementptr inbounds double, ptr %c_marg_w, i64 %cv64
  %crsum_v = load double, ptr %cmw_rp, align 8
  %c_tot_sum = fadd double %c_tot_sum_p, %crsum_v
  %cr_pos_r = fcmp ogt double %crsum_v, 0.0
  %cm_last = select i1 %cr_pos_r, i32 %cv, i32 %cm_last_p
  %cv1 = add nuw nsw i32 %cv, 1
  %cv_more = icmp slt i32 %cv1, %nv
  br i1 %cv_more, label %cdf_v_reduce, label %cdf_build_marg

cdf_build_marg:
  store float 0.0, ptr %c_mcdf, align 4
  %c_tot_pos = fcmp ogt double %c_tot_sum, 0.0
  br i1 %c_tot_pos, label %cdf_m_pos_init, label %cdf_m_unif

cdf_m_pos_init:
  %inv_tot_sum = fdiv double 1.0, %c_tot_sum
  br label %cdf_m_pos

cdf_m_pos:
  %cm = phi i32 [ 0, %cdf_m_pos_init ], [ %cm_n, %cdf_m_pos ]
  %cmacc = phi double [ 0.0, %cdf_m_pos_init ], [ %cmacc1, %cdf_m_pos ]
  %cm64 = zext i32 %cm to i64
  %cmwp = getelementptr inbounds double, ptr %c_marg_w, i64 %cm64
  %cmw = load double, ptr %cmwp, align 8
  %cmacc1 = fadd double %cmacc, %cmw
  %cm_end = icmp sge i32 %cm, %cm_last
  %cm_rat = fmul double %cmacc1, %inv_tot_sum
  %cm_f0 = fptrunc double %cm_rat to float
  %cm_le1 = fcmp ole float %cm_f0, 1.0
  %cm_f1 = select i1 %cm_le1, float %cm_f0, float 1.0
  %cm_val = select i1 %cm_end, float 1.0, float %cm_f1
  %cm_p1 = add nuw nsw i64 %cm64, 1
  %cmdst = getelementptr inbounds float, ptr %c_mcdf, i64 %cm_p1
  store float %cm_val, ptr %cmdst, align 4
  %cm_n = add nuw nsw i32 %cm, 1
  %cm_more = icmp slt i32 %cm_n, %nv
  br i1 %cm_more, label %cdf_m_pos, label %cdf_m_done

cdf_m_unif:
  %cm2 = phi i32 [ 0, %cdf_build_marg ], [ %cm2_n, %cdf_m_unif ]
  %cm2_n = add nuw nsw i32 %cm2, 1
  %cm2_n64 = zext i32 %cm2_n to i64
  %cm2_last = icmp eq i32 %cm2_n, %nv
  %cm2_d = sitofp i32 %cm2_n to double
  %cm2_r = fmul double %cm2_d, %inv_nv_d
  %cm2_f = fptrunc double %cm2_r to float
  %cm2_v = select i1 %cm2_last, float 1.0, float %cm2_f
  %cm2_dst = getelementptr inbounds float, ptr %c_mcdf, i64 %cm2_n64
  store float %cm2_v, ptr %cm2_dst, align 4
  %cm2_more = icmp slt i32 %cm2_n, %nv
  br i1 %cm2_more, label %cdf_m_unif, label %cdf_m_done

cdf_m_done:
  br i1 %use_mg, label %cdf_do_mg, label %cdf_norm_chk

cdf_do_mg:
  call void @cdf_build_guide(ptr %c_mcdf, i32 %nv, ptr %c_mg)
  br label %cdf_norm_chk

cdf_norm_chk:
  br i1 %c_tot_pos, label %cdf_norm_init, label %cdf_zero_fin

cdf_norm_init:
  %cnpix_d = sitofp i64 %npix to double
  %cint_d = fdiv double %c_tot_sum, %cnpix_d
  %cint_f = fptrunc double %cint_d to float
  %cscale_pdf = fdiv double %cnpix_d, %c_tot_sum
  br i1 %cdf_par, label %cdf_norm_par, label %cdf_norm_ser

cdf_norm_par:
  %nc0 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %nctx, i64 0, i32 0
  %nc1 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %nctx, i64 0, i32 1
  %nc2 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %nctx, i64 0, i32 2
  %nc3 = getelementptr inbounds %struct.Pc2dNormCtx, ptr %nctx, i64 0, i32 3
  store ptr %c_pdfs, ptr %nc0, align 8
  store ptr %c_marg_w, ptr %nc1, align 8
  store i64 %nu64, ptr %nc2, align 8
  store double %cscale_pdf, ptr %nc3, align 8
  %nt64 = sext i32 %cdf_thr to i64
  %nt4 = shl nuw nsw i64 %nt64, 2
  %nch0 = sdiv i64 %nv64, %nt4
  %nch_lt1 = icmp slt i64 %nch0, 1
  %nchunk = select i1 %nch_lt1, i64 1, i64 %nch0
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 %nchunk, ptr @pc2d_norm_worker, ptr %nctx)
  br label %cdf_norm_red

cdf_norm_ser:
  call void @pc2d_norm_rows(ptr %c_pdfs, ptr %c_marg_w, i64 %nu64, double %cscale_pdf, i64 0, i64 %nv64)
  br label %cdf_norm_red

cdf_norm_red:
  %rvi = phi i64 [ 0, %cdf_norm_par ], [ 0, %cdf_norm_ser ], [ %rvi_n, %cdf_norm_red ]
  %c_mpdf = phi float [ 0.0, %cdf_norm_par ], [ 0.0, %cdf_norm_ser ], [ %c_mpdf1, %cdf_norm_red ]
  %rm_p = getelementptr inbounds double, ptr %c_marg_w, i64 %rvi
  %rm_v = load double, ptr %rm_p, align 8
  %rm_f = fptrunc double %rm_v to float
  %c_mpdf1 = call float @fmax_z(float %c_mpdf, float %rm_f)
  %rvi_n = add nuw nsw i64 %rvi, 1
  %rv_more = icmp slt i64 %rvi_n, %nv64
  br i1 %rv_more, label %cdf_norm_red, label %cdf_norm_done

cdf_norm_done:
  call void @lml_free(ptr %c_marg_w)
  br label %finish_cdf

cdf_zero_fin:
  call void @lml_free(ptr %c_marg_w)
  br label %finish_cdf

finish_cdf:
  %cint_fin = phi float [ %cint_f, %cdf_norm_done ], [ 0.0, %cdf_zero_fin ]
  %cmpdf_fin = phi float [ %c_mpdf1, %cdf_norm_done ], [ 0.0, %cdf_zero_fin ]
  %nuf_c = sitofp i32 %nu to float
  %nvf_c = sitofp i32 %nv to float
  %inv_nu_c = fdiv float 1.0, %nuf_c
  %inv_nv_c = fdiv float 1.0, %nvf_c
  %fl_mg = select i1 %use_mg, i32 8, i32 0
  %fl_cg = select i1 %use_cg, i32 16, i32 0
  %fl_0 = or i32 1, %fl_mg ; bit0 = cdf_mode
  %fl_c = or i32 %fl_0, %fl_cg
  store i32 %nu, ptr %f0, align 4
  store i32 %nv, ptr %f1, align 4
  store float %inv_nu_c, ptr %f2, align 4
  store float %inv_nv_c, ptr %f3, align 4
  store ptr %c_mcdf, ptr %f4, align 8
  store ptr %c_ccdf, ptr %f5, align 8
  store ptr %c_pdfs, ptr %f6, align 8
  store float %cint_fin, ptr %f7, align 4
  store i32 %fl_c, ptr %f8, align 4
  store ptr %c_mg, ptr %f9, align 8
  store ptr %c_cg, ptr %f10, align 8
  store ptr null, ptr %f11, align 8
  store float %cmpdf_fin, ptr %f12, align 4
  ret i32 1
}

define dso_local void @pbrt_pc2d_free(ptr %pc2) nounwind {
entry:
  %is_null = icmp eq ptr %pc2, null
  br i1 %is_null, label %done, label %do_free
do_free:
  %f0 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f4 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 4
  %f5 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 5
  %f6 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 6
  %f8 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 8
  %f9 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 9
  %f10 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 10
  %f11 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 11
  %p4 = load ptr, ptr %f4, align 8
  %p5 = load ptr, ptr %f5, align 8
  %p6 = load ptr, ptr %f6, align 8
  %p9 = load ptr, ptr %f9, align 8
  %p10 = load ptr, ptr %f10, align 8
  %p11 = load ptr, ptr %f11, align 8
  call void @lml_free(ptr %p4)
  call void @lml_free(ptr %p5)
  call void @lml_free(ptr %p6)
  call void @lml_free(ptr %p9)
  call void @lml_free(ptr %p10)
  call void @lml_free(ptr %p11)
  store i32 0, ptr %f0, align 4
  store i32 0, ptr %f1, align 4
  store ptr null, ptr %f4, align 8
  store ptr null, ptr %f5, align 8
  store ptr null, ptr %f6, align 8
  store i32 0, ptr %f8, align 4
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8
  store ptr null, ptr %f11, align 8
  br label %done
done:
  ret void
}

; Core PC2D sampler supporting both CDF+guide (large) and flat alias (small) modes + co-located {r,g,b,pdf} fetch.
; If out_rgb != null and packed_pix is not attached, stores sentinel r = -1.0 into out_rgb.
define internal %struct.Vec2f @pc2d_sample_core(ptr %pc2, %struct.Vec2f %u, ptr %out_pdf, ptr %out_rgb) nounwind {
entry:
  %rem_x_a = alloca float, align 4
  %rem_y_a = alloca float, align 4
  %pc_n = icmp eq ptr %pc2, null
  br i1 %pc_n, label %ret0, label %load_meta

load_meta:
  %f0 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f2 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 2
  %f3 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 3
  %f4 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 4
  %f5 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 5
  %f6 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 6
  %f8 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 8
  %f11 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 11
  %nu = load i32, ptr %f0, align 4
  %nv = load i32, ptr %f1, align 4
  %marg = load ptr, ptr %f4, align 8
  %cond = load ptr, ptr %f5, align 8
  %pdfs = load ptr, ptr %f6, align 8
  %flags = load i32, ptr %f8, align 4
  %packed = load ptr, ptr %f11, align 8

  %has_pk_b = and i32 %flags, 2
  %has_pk0 = icmp ne i32 %has_pk_b, 0
  %has_pk1 = icmp ne ptr %packed, null
  %has_packed = and i1 %has_pk0, %has_pk1

  %nu_b = icmp sle i32 %nu, 0
  %nv_b = icmp sle i32 %nv, 0
  %m_n = icmp eq ptr %marg, null
  %c_n = icmp eq ptr %cond, null
  %p_n = icmp eq ptr %pdfs, null
  %no_pk = xor i1 %has_packed, true
  %no_pdf_src = and i1 %p_n, %no_pk
  %b01 = or i1 %nu_b, %nv_b
  %b23 = or i1 %m_n, %c_n
  %b03 = or i1 %b01, %b23
  %bad = or i1 %b03, %no_pdf_src
  br i1 %bad, label %ret0, label %go

ret0:
  %hp0 = icmp ne ptr %out_pdf, null
  br i1 %hp0, label %st_z, label %ret_z
st_z:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret_z
ret_z:
  ret %struct.Vec2f zeroinitializer

go:
  %inv_nu = load float, ptr %f2, align 4
  %inv_nv = load float, ptr %f3, align 4
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %nu64 = sext i32 %nu to i64
  %is_cdf_b = and i32 %flags, 1
  %is_cdf = icmp ne i32 %is_cdf_b, 0
  br i1 %is_cdf, label %sample_cdf, label %sample_flat

sample_cdf:
  %f9 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 9
  %f10 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 10
  %mguide = load ptr, ptr %f9, align 8
  %cguide = load ptr, ptr %f10, align 8
  ; Step 1: Sample row v from marginal CDF + 128-entry guide table (L1 resident)
  %v_idx_c = call i32 @cdf_sample_1d_rem(ptr %marg, i32 %nv, ptr %mguide, float %uy, ptr %rem_y_a)
  %v64_c = sext i32 %v_idx_c to i64
  %nu_p1_c = add i64 %nu64, 1
  %cdf_row_off = mul i64 %v64_c, %nu_p1_c
  %row_cdf = getelementptr float, ptr %cond, i64 %cdf_row_off
  %has_cg = icmp ne ptr %cguide, null
  %cg_off_c = mul i64 %v64_c, 129
  %cg_row_ptr = getelementptr i16, ptr %cguide, i64 %cg_off_c
  %row_guide = select i1 %has_cg, ptr %cg_row_ptr, ptr null
  ; Step 2: Sample col u from conditional CDF + 128-entry guide table (only touches bright sky pixels!)
  %u_idx_c = call i32 @cdf_sample_1d_rem(ptr %row_cdf, i32 %nu, ptr %row_guide, float %ux, ptr %rem_x_a)
  %rx_c = load float, ptr %rem_x_a, align 4
  %ry_c = load float, ptr %rem_y_a, align 4
  %px_c = call float @pc2d_cell_pos(i32 %u_idx_c, float %rx_c, i32 %nu, float %inv_nu)
  %py_c = call float @pc2d_cell_pos(i32 %v_idx_c, float %ry_c, i32 %nv, float %inv_nv)
  %u64_c = sext i32 %u_idx_c to i64
  %ro_c = mul i64 %v64_c, %nu64
  %cidx_c = add i64 %ro_c, %u64_c
  br label %emit_sample

sample_flat:
  %v_idx_f = call i32 @alias_sample_1d_rem(ptr %marg, i32 %nv, float %uy, ptr %rem_y_a)
  %v64_f = sext i32 %v_idx_f to i64
  %row_off_f = mul i64 %v64_f, %nu64
  %cond_row_f = getelementptr %struct.AliasBin, ptr %cond, i64 %row_off_f
  %u_idx_f = call i32 @alias_sample_1d_rem(ptr %cond_row_f, i32 %nu, float %ux, ptr %rem_x_a)
  %u64_f = sext i32 %u_idx_f to i64
  %cidx_f = add i64 %row_off_f, %u64_f
  %rx_f = load float, ptr %rem_x_a, align 4
  %ry_f = load float, ptr %rem_y_a, align 4
  %px_f = call float @pc2d_cell_pos(i32 %u_idx_f, float %rx_f, i32 %nu, float %inv_nu)
  %py_f = call float @pc2d_cell_pos(i32 %v_idx_f, float %ry_f, i32 %nv, float %inv_nv)
  br label %emit_sample

emit_sample:
  %cidx = phi i64 [ %cidx_c, %sample_cdf ], [ %cidx_f, %sample_flat ]
  %pos_x = phi float [ %px_c, %sample_cdf ], [ %px_f, %sample_flat ]
  %pos_y = phi float [ %py_c, %sample_cdf ], [ %py_f, %sample_flat ]
  %has_pdf = icmp ne ptr %out_pdf, null
  %has_rgb = icmp ne ptr %out_rgb, null
  %need_read = or i1 %has_pdf, %has_rgb
  br i1 %need_read, label %do_read, label %ret_uv

do_read:
  br i1 %has_packed, label %read_pk, label %read_unpk

read_pk:
  %v4 = call <4 x float> @pc2d_read_packed(ptr %packed, i64 %cidx)
  br i1 %has_pdf, label %pk_st_pdf, label %pk_chk_rgb
pk_st_pdf:
  %pk_pdf = extractelement <4 x float> %v4, i32 3
  store float %pk_pdf, ptr %out_pdf, align 4
  br label %pk_chk_rgb
pk_chk_rgb:
  br i1 %has_rgb, label %pk_st_rgb, label %ret_uv
pk_st_rgb:
  %pk_r = extractelement <4 x float> %v4, i32 0
  %pk_g = extractelement <4 x float> %v4, i32 1
  %pk_b = extractelement <4 x float> %v4, i32 2
  %pk_v = call %struct.Vec3f @pbrt_vec3_make(float %pk_r, float %pk_g, float %pk_b)
  store %struct.Vec3f %pk_v, ptr %out_rgb, align 4
  br label %ret_uv

read_unpk:
  br i1 %has_pdf, label %unpk_st_pdf, label %unpk_chk_rgb
unpk_st_pdf:
  %pdf_p = getelementptr float, ptr %pdfs, i64 %cidx
  %pdf_u = load float, ptr %pdf_p, align 4
  store float %pdf_u, ptr %out_pdf, align 4
  br label %unpk_chk_rgb
unpk_chk_rgb:
  br i1 %has_rgb, label %unpk_sent, label %ret_uv
unpk_sent:
  %sent = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float 0.0)
  store %struct.Vec3f %sent, ptr %out_rgb, align 4
  br label %ret_uv

ret_uv:
  %r0 = insertvalue %struct.Vec2f undef, float %pos_x, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %pos_y, 1
  ret %struct.Vec2f %r1
}

define dso_local %struct.Vec2f @pbrt_pc2d_sample(ptr %pc2, %struct.Vec2f %u, ptr %out_pdf) nounwind {
entry:
  %uv = call %struct.Vec2f @pc2d_sample_core(ptr %pc2, %struct.Vec2f %u, ptr %out_pdf, ptr null)
  ret %struct.Vec2f %uv
}

define dso_local float @pbrt_pc2d_pdf(ptr %pc2, %struct.Vec2f %uv) nounwind memory(read) {
entry:
  %pc_n = icmp eq ptr %pc2, null
  br i1 %pc_n, label %ret0, label %load_meta
load_meta:
  %f0 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f6 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 6
  %f8 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 8
  %f11 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 11
  %nu = load i32, ptr %f0, align 4
  %nv = load i32, ptr %f1, align 4
  %pdfs = load ptr, ptr %f6, align 8
  %flags = load i32, ptr %f8, align 4
  %packed = load ptr, ptr %f11, align 8
  %has_pk_b = and i32 %flags, 2
  %has_pk0 = icmp ne i32 %has_pk_b, 0
  %has_pk1 = icmp ne ptr %packed, null
  %has_packed = and i1 %has_pk0, %has_pk1
  %p_n = icmp eq ptr %pdfs, null
  %no_pk = xor i1 %has_packed, true
  %no_src = and i1 %p_n, %no_pk
  %nu_b = icmp sle i32 %nu, 0
  %nv_b = icmp sle i32 %nv, 0
  %b0 = or i1 %nu_b, %nv_b
  %bad = or i1 %b0, %no_src
  br i1 %bad, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %nuf = sitofp i32 %nu to float
  %nvf = sitofp i32 %nv to float
  %uf = fmul float %u, %nuf
  %vf = fmul float %v, %nvf
  %num1 = sub i32 %nu, 1
  %nvm1 = sub i32 %nv, 1
  %iu = call i32 @safe_fptosi_clamped(float %uf, i32 %num1)
  %iv = call i32 @safe_fptosi_clamped(float %vf, i32 %nvm1)
  %iv64 = sext i32 %iv to i64
  %nu64 = sext i32 %nu to i64
  %iu64 = sext i32 %iu to i64
  %row_off = mul i64 %iv64, %nu64
  %cidx = add i64 %row_off, %iu64
  br i1 %has_packed, label %ld_pk, label %ld_raw
ld_pk:
  %v4 = call <4 x float> @pc2d_read_packed(ptr %packed, i64 %cidx)
  %pdf_pk = extractelement <4 x float> %v4, i32 3
  ret float %pdf_pk
ld_raw:
  %val_p = getelementptr float, ptr %pdfs, i64 %cidx
  %pdf = load float, ptr %val_p, align 4
  ret float %pdf
}

; ============================================================================
; Light Preprocess & Cleanup
; ============================================================================

define internal float @rgb_lum(%struct.Vec3f %rgb) nounwind memory(none) alwaysinline {
entry:
  %r = extractvalue %struct.Vec3f %rgb, 0
  %g = extractvalue %struct.Vec3f %rgb, 1
  %b = extractvalue %struct.Vec3f %rgb, 2
  ; Approximate Y luminance (0.2126 R + 0.7152 G + 0.0722 B) * 106.856895
  %a0 = fmul float %r, 0x3FCB367A00000000 ; 0.2126
  %a1 = call float @llvm.fmuladd.f32(float %g, float 0x3FE6E2EB20000000, float %a0) ; 0.7152
  %lum = call float @llvm.fmuladd.f32(float %b, float 0x3FB27BB300000000, float %a1) ; 0.0722
  ret float %lum
}

define internal void @env_prep_rows(ptr noalias captures(none) %darr, ptr noalias captures(none) %ipix, ptr captures(none) %img, ptr noalias captures(none) %row_sums, ptr noalias captures(none) %row_maxs, i64 %w64, i64 %ich64, i32 %mode, i64 %y0, i64 %y1) nounwind {
entry:
  %empty = icmp sge i64 %y0, %y1
  br i1 %empty, label %done, label %disp
disp:
  switch i32 %mode, label %slow_y [
    i32 2, label %f32_y
    i32 1, label %f16_y
  ]

f32_y:
  %iy32 = phi i64 [ %y0, %disp ], [ %iy32_n, %f32_ynext ]
  %ro32 = mul nuw nsw i64 %iy32, %w64
  br label %f32_x
f32_x:
  %ix32 = phi i64 [ 0, %f32_y ], [ %ix32_n, %f32_x ]
  %rs32 = phi double [ 0.0, %f32_y ], [ %rs32_n, %f32_x ]
  %rm32 = phi float [ 0.0, %f32_y ], [ %rm32_n, %f32_x ]
  %idx32 = add nuw nsw i64 %ro32, %ix32
  %off32 = mul nuw nsw i64 %idx32, %ich64
  %ifp0 = getelementptr inbounds float, ptr %ipix, i64 %off32
  %ifp1 = getelementptr inbounds float, ptr %ifp0, i64 1
  %ifp2 = getelementptr inbounds float, ptr %ifp0, i64 2
  %cr32 = load float, ptr %ifp0, align 4
  %cg32 = load float, ptr %ifp1, align 4
  %cb32 = load float, ptr %ifp2, align 4
  %crp32 = call float @fmax_z(float %cr32, float 0.0)
  %cgp32 = call float @fmax_z(float %cg32, float 0.0)
  %cbp32 = call float @fmax_z(float %cb32, float 0.0)
  %m0_32 = call float @fmax_z(float %crp32, float %cgp32)
  %m1_32 = call float @fmax_z(float %m0_32, float %cbp32)
  %rm32_n = call float @fmax_z(float %rm32, float %m1_32)
  %srg32 = fadd contract nsz float %crp32, %cgp32
  %srgb32 = fadd contract nsz float %srg32, %cbp32
  %val32 = fmul contract nsz float %srgb32, 0x3FD5555560000000
  %dp32 = getelementptr inbounds float, ptr %darr, i64 %idx32
  store float %val32, ptr %dp32, align 4
  %vd32 = fpext float %val32 to double
  %rs32_n = fadd double %rs32, %vd32
  %ix32_n = add nuw nsw i64 %ix32, 1
  %x32_m = icmp slt i64 %ix32_n, %w64
  br i1 %x32_m, label %f32_x, label %f32_ynext
f32_ynext:
  %rsp32 = getelementptr inbounds double, ptr %row_sums, i64 %iy32
  %rmp32 = getelementptr inbounds float, ptr %row_maxs, i64 %iy32
  store double %rs32_n, ptr %rsp32, align 8
  store float %rm32_n, ptr %rmp32, align 4
  %iy32_n = add nuw nsw i64 %iy32, 1
  %y32_m = icmp slt i64 %iy32_n, %y1
  br i1 %y32_m, label %f32_y, label %done

f16_y:
  %iy16 = phi i64 [ %y0, %disp ], [ %iy16_n, %f16_ynext ]
  %ro16 = mul nuw nsw i64 %iy16, %w64
  br label %f16_x
f16_x:
  %ix16 = phi i64 [ 0, %f16_y ], [ %ix16_n, %f16_x ]
  %rs16 = phi double [ 0.0, %f16_y ], [ %rs16_n, %f16_x ]
  %rm16 = phi float [ 0.0, %f16_y ], [ %rm16_n, %f16_x ]
  %idx16 = add nuw nsw i64 %ro16, %ix16
  %off16 = mul nuw nsw i64 %idx16, %ich64
  %ihp0 = getelementptr inbounds half, ptr %ipix, i64 %off16
  %ihp1 = getelementptr inbounds half, ptr %ihp0, i64 1
  %ihp2 = getelementptr inbounds half, ptr %ihp0, i64 2
  %hr0 = load half, ptr %ihp0, align 2
  %hg0 = load half, ptr %ihp1, align 2
  %hb0 = load half, ptr %ihp2, align 2
  %cr16 = fpext half %hr0 to float
  %cg16 = fpext half %hg0 to float
  %cb16 = fpext half %hb0 to float
  %crp16 = call float @fmax_z(float %cr16, float 0.0)
  %cgp16 = call float @fmax_z(float %cg16, float 0.0)
  %cbp16 = call float @fmax_z(float %cb16, float 0.0)
  %m0_16 = call float @fmax_z(float %crp16, float %cgp16)
  %m1_16 = call float @fmax_z(float %m0_16, float %cbp16)
  %rm16_n = call float @fmax_z(float %rm16, float %m1_16)
  %srg16 = fadd contract nsz float %crp16, %cgp16
  %srgb16 = fadd contract nsz float %srg16, %cbp16
  %val16 = fmul contract nsz float %srgb16, 0x3FD5555560000000
  %dp16 = getelementptr inbounds float, ptr %darr, i64 %idx16
  store float %val16, ptr %dp16, align 4
  %vd16 = fpext float %val16 to double
  %rs16_n = fadd double %rs16, %vd16
  %ix16_n = add nuw nsw i64 %ix16, 1
  %x16_m = icmp slt i64 %ix16_n, %w64
  br i1 %x16_m, label %f16_x, label %f16_ynext
f16_ynext:
  %rsp16 = getelementptr inbounds double, ptr %row_sums, i64 %iy16
  %rmp16 = getelementptr inbounds float, ptr %row_maxs, i64 %iy16
  store double %rs16_n, ptr %rsp16, align 8
  store float %rm16_n, ptr %rmp16, align 4
  %iy16_n = add nuw nsw i64 %iy16, 1
  %y16_m = icmp slt i64 %iy16_n, %y1
  br i1 %y16_m, label %f16_y, label %done

slow_y:
  %iys = phi i64 [ %y0, %disp ], [ %iys_n, %slow_ynext ]
  %ros = mul nuw nsw i64 %iys, %w64
  %iys32 = trunc i64 %iys to i32
  br label %slow_x
slow_x:
  %ixs = phi i64 [ 0, %slow_y ], [ %ixs_n, %slow_x ]
  %rss = phi double [ 0.0, %slow_y ], [ %rss_n, %slow_x ]
  %rms = phi float [ 0.0, %slow_y ], [ %rms_n, %slow_x ]
  %idxs = add nuw nsw i64 %ros, %ixs
  %ixs32 = trunc i64 %ixs to i32
  %crs = call float @lml_img_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 0, i32 3)
  %cgs = call float @lml_img_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 1, i32 3)
  %cbs = call float @lml_img_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 2, i32 3)
  %crps = call float @fmax_z(float %crs, float 0.0)
  %cgps = call float @fmax_z(float %cgs, float 0.0)
  %cbps = call float @fmax_z(float %cbs, float 0.0)
  %m0_s = call float @fmax_z(float %crps, float %cgps)
  %m1_s = call float @fmax_z(float %m0_s, float %cbps)
  %rms_n = call float @fmax_z(float %rms, float %m1_s)
  %srgs = fadd contract nsz float %crps, %cgps
  %srgbs = fadd contract nsz float %srgs, %cbps
  %vals = fmul contract nsz float %srgbs, 0x3FD5555560000000
  %dps = getelementptr inbounds float, ptr %darr, i64 %idxs
  store float %vals, ptr %dps, align 4
  %vds = fpext float %vals to double
  %rss_n = fadd double %rss, %vds
  %ixs_n = add nuw nsw i64 %ixs, 1
  %xs_m = icmp slt i64 %ixs_n, %w64
  br i1 %xs_m, label %slow_x, label %slow_ynext
slow_ynext:
  %rsps = getelementptr inbounds double, ptr %row_sums, i64 %iys
  %rmps = getelementptr inbounds float, ptr %row_maxs, i64 %iys
  store double %rss_n, ptr %rsps, align 8
  store float %rms_n, ptr %rmps, align 4
  %iys_n = add nuw nsw i64 %iys, 1
  %ys_m = icmp slt i64 %iys_n, %y1
  br i1 %ys_m, label %slow_y, label %done

done:
  ret void
}

define internal void @env_prep_worker(i64 %y0, i64 %y1, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %c0 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ctx, i64 0, i32 7
  %darr = load ptr, ptr %c0, align 8
  %ipix = load ptr, ptr %c1, align 8
  %img = load ptr, ptr %c2, align 8
  %row_sums = load ptr, ptr %c3, align 8
  %row_maxs = load ptr, ptr %c4, align 8
  %w64 = load i64, ptr %c5, align 8
  %ich64 = load i64, ptr %c6, align 8
  %mode = load i32, ptr %c7, align 4
  call void @env_prep_rows(ptr %darr, ptr %ipix, ptr %img, ptr %row_sums, ptr %row_maxs, i64 %w64, i64 %ich64, i32 %mode, i64 %y0, i64 %y1)
  ret void
}

define internal void @env_comp_rows(ptr noalias captures(none) %darr, ptr noalias captures(none) %row_any, i64 %w64, float %avg, i64 %y0, i64 %y1) nounwind {
entry:
  br label %y_loop
y_loop:
  %iy = phi i64 [ %y0, %entry ], [ %iy_n, %y_next ]
  %yd = icmp sge i64 %iy, %y1
  br i1 %yd, label %done, label %x_init
x_init:
  %base = mul nuw nsw i64 %iy, %w64
  br label %x_loop
x_loop:
  %ix = phi i64 [ 0, %x_init ], [ %ix_n, %x_loop ]
  %ap = phi i32 [ 0, %x_init ], [ %ap1, %x_loop ]
  %idx = add nuw nsw i64 %base, %ix
  %cdp = getelementptr inbounds float, ptr %darr, i64 %idx
  %cv = load float, ptr %cdp, align 4
  %cm = fsub contract nsz float %cv, %avg
  %ccl = call float @fmax_z(float %cm, float 0.0)
  store float %ccl, ptr %cdp, align 4
  %pos = fcmp ogt float %ccl, 0.0
  %pos_i = zext i1 %pos to i32
  %ap1 = or i32 %ap, %pos_i
  %ix_n = add nuw nsw i64 %ix, 1
  %xm = icmp slt i64 %ix_n, %w64
  br i1 %xm, label %x_loop, label %y_next
y_next:
  %rap = getelementptr inbounds i32, ptr %row_any, i64 %iy
  store i32 %ap1, ptr %rap, align 4
  %iy_n = add nuw nsw i64 %iy, 1
  br label %y_loop
done:
  ret void
}

define internal void @env_comp_worker(i64 %y0, i64 %y1, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %c0 = getelementptr inbounds %struct.EnvCompCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.EnvCompCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.EnvCompCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.EnvCompCtx, ptr %ctx, i64 0, i32 3
  %darr = load ptr, ptr %c0, align 8
  %row_any = load ptr, ptr %c1, align 8
  %w64 = load i64, ptr %c2, align 8
  %avg = load float, ptr %c3, align 4
  call void @env_comp_rows(ptr %darr, ptr %row_any, i64 %w64, float %avg, i64 %y0, i64 %y1)
  ret void
}

define dso_local void @pbrt_light_preprocess(ptr noalias captures(none) %light, ptr captures(none) %meshes, %struct.Bounds3f %world_bounds) nounwind {
entry:
  %ep_ctx = alloca %struct.EnvPrepCtx, align 8
  %ec_ctx = alloca %struct.EnvCompCtx, align 8
  %f0 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f8 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 14
  %f15 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 15

  ; Compute bounding sphere of world_bounds (guard empty/non-finite bounds -> ctr=(0,0,0), rad=1.0)
  %mn = extractvalue %struct.Bounds3f %world_bounds, 0
  %mx = extractvalue %struct.Bounds3f %world_bounds, 1
  %mnx = extractvalue %struct.Vec3f %mn, 0
  %mny = extractvalue %struct.Vec3f %mn, 1
  %mnz = extractvalue %struct.Vec3f %mn, 2
  %mxx = extractvalue %struct.Vec3f %mx, 0
  %mxy = extractvalue %struct.Vec3f %mx, 1
  %mxz = extractvalue %struct.Vec3f %mx, 2
  %wb_e0 = fcmp ugt float %mnx, %mxx
  %wb_e1 = fcmp ugt float %mny, %mxy
  %wb_e2 = fcmp ugt float %mnz, %mxz
  %wb_f0 = fsub float %mnx, %mnx
  %wb_f1 = fsub float %mxx, %mxx
  %wb_f2 = fsub float %mny, %mny
  %wb_f3 = fsub float %mxy, %mxy
  %wb_f4 = fsub float %mnz, %mnz
  %wb_f5 = fsub float %mxz, %mxz
  %nf0 = fcmp une float %wb_f0, 0.0
  %nf1 = fcmp une float %wb_f1, 0.0
  %nf2 = fcmp une float %wb_f2, 0.0
  %nf3 = fcmp une float %wb_f3, 0.0
  %nf4 = fcmp une float %wb_f4, 0.0
  %nf5 = fcmp une float %wb_f5, 0.0
  %we01 = or i1 %wb_e0, %wb_e1
  %we02 = or i1 %we01, %wb_e2
  %wn01 = or i1 %nf0, %nf1
  %wn23 = or i1 %nf2, %nf3
  %wn45 = or i1 %nf4, %nf5
  %wn03 = or i1 %wn01, %wn23
  %wn05 = or i1 %wn03, %wn45
  %wb_empty = or i1 %we02, %wn05
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mn, %struct.Vec3f %mx)
  %ctr0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum, float 0.5)
  %diag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx, %struct.Vec3f %ctr0)
  %rad0 = call float @pbrt_vec3_len(%struct.Vec3f %diag)
  %rad1 = call float @llvm.maxnum.f32(float %rad0, float 1.0)
  %frad = fsub float %rad1, %rad1
  %rad_bad = fcmp une float %frad, 0.0
  %use_def_wb = or i1 %wb_empty, %rad_bad
  %ctr = select i1 %use_def_wb, %struct.Vec3f zeroinitializer, %struct.Vec3f %ctr0
  %rad = select i1 %use_def_wb, float 1.0, float %rad1
  store %struct.Vec3f %ctr, ptr %f14, align 4

  %kind = load i32, ptr %f0, align 4
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %scale = load float, ptr %f3, align 4
  ; Pre-bake constant light RGB -> sigmoid poly4 once (ZERO 9.4 MiB LUT hits during rendering!)
  %baked_l = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb)
  %f16_l = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 16
  %f17_l = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 17
  store <4 x float> %baked_l, ptr %f16_l, align 4
  store i32 1, ptr %f17_l, align 4
  %lum0 = call float @rgb_lum(%struct.Vec3f %rgb)
  %lum1 = fmul float %lum0, %scale
  %lum = fmul float %lum1, 0x405AB6D760000000 ; back to photometric power units

  switch i32 %kind, label %done [
    i32 0, label %k_point
    i32 1, label %k_spot
    i32 2, label %k_distant
    i32 3, label %k_area
    i32 4, label %k_unif_inf
    i32 5, label %k_img_inf
    i32 6, label %k_proj
    i32 7, label %k_gonio
    i32 8, label %k_portal
  ]

k_proj:
  %pw_pr = fmul float %lum, 0x401921FB60000000
  store float %pw_pr, ptr %f15, align 4
  ret void

k_gonio:
  %pw_gn = fmul float %lum, 0x402921FB60000000
  store float %pw_gn, ptr %f15, align 4
  ret void

k_portal:
  store float %rad, ptr %f6, align 4
  %r2_pt = fmul float %rad, %rad
  %k_pt = fmul float 0x402921FB60000000, %r2_pt
  %pw_pt = fmul float %lum, %k_pt
  store float %pw_pt, ptr %f15, align 4
  ret void

k_point:
  %pw_p = fmul float %lum, 0x402921FB60000000 ; 4*pi
  store float %pw_p, ptr %f15, align 4
  ret void

k_spot:
  %pw_s = fmul float %lum, 0x401921FB60000000 ; ~2*pi
  store float %pw_s, ptr %f15, align 4
  ret void

k_distant:
  store float %rad, ptr %f6, align 4
  %r2_d = fmul float %rad, %rad
  %pr2_d = fmul float 0x400921FB60000000, %r2_d
  %pw_d = fmul float %lum, %pr2_d
  store float %pw_d, ptr %f15, align 4
  ret void

k_unif_inf:
  store float %rad, ptr %f6, align 4
  %r2_u = fmul float %rad, %rad
  %k_u = fmul float 0x4043BD3CC0000000, %r2_u ; 4*pi^2
  %pw_u = fmul float %lum, %k_u
  store float %pw_u, ptr %f15, align 4
  ret void

k_area:
  %sh = load ptr, ptr %f13, align 8
  %is_sh = icmp ne ptr %sh, null
  br i1 %is_sh, label %ka_shape, label %ka_tri
ka_shape:
  ; For quadrics, f6 is the object area. For patches this is a power
  ; estimate only, never a substitute for the local area Jacobian.
  %sh_area = call float @pbrt_shape_area(ptr %sh)
  store float %sh_area, ptr %f6, align 4
  store ptr null, ptr %f11, align 8
  br label %ka_power
ka_tri:
  %mid = load i32, ptr %f8, align 4
  %mid_bad = icmp slt i32 %mid, 0
  %m_null = icmp eq ptr %meshes, null
  %ka_bad = or i1 %mid_bad, %m_null
  br i1 %ka_bad, label %ka_empty, label %ka_load
ka_empty:
  store float 0.0, ptr %f6, align 4
  store ptr null, ptr %f11, align 8
  store float 0.0, ptr %f15, align 4
  ret void
ka_load:
  %mid64 = sext i32 %mid to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 1
  %nt = load i32, ptr %ntp, align 4
  %nt_bad = icmp sle i32 %nt, 0
  br i1 %nt_bad, label %ka_empty, label %ka_alloc
ka_alloc:
  %nt64 = sext i32 %nt to i64
  %ab = shl i64 %nt64, 2
  %areas = call ptr @pbrt_alloc_dense(i64 %ab)
  %ar_null = icmp eq ptr %areas, null
  br i1 %ar_null, label %ka_empty, label %area_loop
area_loop:
  %ti = phi i32 [ 0, %ka_alloc ], [ %ti1, %area_step ]
  %asum = phi float [ 0.0, %ka_alloc ], [ %asum1, %area_step ]
  %adone = icmp sge i32 %ti, %nt
  br i1 %adone, label %area_done, label %area_step
area_step:
  %a = call float @pbrt_tri_area(ptr %mp, i32 %ti)
  %ti64 = sext i32 %ti to i64
  %ap = getelementptr float, ptr %areas, i64 %ti64
  store float %a, ptr %ap, align 4
  %asum1 = fadd float %asum, %a
  %ti1 = add i32 %ti, 1
  br label %area_loop
area_done:
  store float %asum, ptr %f6, align 4
  %pc1 = call ptr @lml_alloc_zero(i64 32)
  %pc1_null = icmp eq ptr %pc1, null
  br i1 %pc1_null, label %ka_fail_pc, label %ka_init_pc
ka_fail_pc:
  call void @lml_free(ptr %areas)
  store float 0.0, ptr %f6, align 4
  store ptr null, ptr %f11, align 8
  store float 0.0, ptr %f15, align 4
  ret void
ka_init_pc:
  %ok_pc = call i32 @pbrt_pc1d_init(ptr %pc1, ptr %areas, i32 %nt, float 0.0, float 1.0)
  call void @lml_free(ptr %areas)
  %pc_fail = icmp eq i32 %ok_pc, 0
  br i1 %pc_fail, label %ka_fail_init, label %ka_ok
ka_fail_init:
  call void @lml_free(ptr %pc1)
  store float 0.0, ptr %f6, align 4
  store ptr null, ptr %f11, align 8
  store float 0.0, ptr %f15, align 4
  ret void
ka_ok:
  store ptr %pc1, ptr %f11, align 8
  br label %ka_power
ka_power:
  %measure = phi float [ %asum, %ka_ok ], [ %sh_area, %ka_shape ]
  %ts = load i32, ptr %f9, align 4
  %is_ts = icmp ne i32 %ts, 0
  %ts_m = select i1 %is_ts, float 2.0, float 1.0
  %p0_a = fmul float %lum, %measure
  %p1_a = fmul float %p0_a, 0x400921FB60000000
  %pw_a = fmul float %p1_a, %ts_m
  store float %pw_a, ptr %f15, align 4
  ret void

k_img_inf:
  store float %rad, ptr %f6, align 4
  %img = load ptr, ptr %f11, align 8
  %no_img = icmp eq ptr %img, null
  br i1 %no_img, label %done, label %build_img_dist
build_img_dist:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %w_bad = icmp sle i32 %w, 0
  %h_bad = icmp sle i32 %h, 0
  %wh_bad = or i1 %w_bad, %h_bad
  br i1 %wh_bad, label %done, label %img_alloc
img_alloc:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %npix_bad0 = icmp sle i64 %npix, 0
  %npix_bad1 = icmp sgt i64 %npix, 268435456
  %npix_bad = or i1 %npix_bad0, %npix_bad1
  br i1 %npix_bad, label %done, label %img_alloc_go
img_alloc_go:
  %db = shl i64 %npix, 2
  %darr = call ptr @lml_alloc(i64 %db)
  %rs_b = shl i64 %h64, 3
  %rm_b = shl i64 %h64, 2
  %row_sums = call ptr @lml_alloc(i64 %rs_b)
  %row_maxs = call ptr @lml_alloc(i64 %rm_b)
  %da_null = icmp eq ptr %darr, null
  %rs_null = icmp eq ptr %row_sums, null
  %rm_null = icmp eq ptr %row_maxs, null
  %a01 = or i1 %da_null, %rs_null
  %any_oom = or i1 %a01, %rm_null
  br i1 %any_oom, label %img_oom_pre, label %img_meta_ld
img_oom_pre:
  call void @lml_free(ptr %darr)
  call void @lml_free(ptr %row_sums)
  call void @lml_free(ptr %row_maxs)
  br label %done
img_meta_ld:
  %ich_p = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 2
  %ifmt_p = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 3
  %ipix_p = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 6
  %ich = load i32, ptr %ich_p, align 4
  %ifmt = load i32, ptr %ifmt_p, align 4
  %ipix = load ptr, ptr %ipix_p, align 8
  %ich_ok = icmp sge i32 %ich, 3
  %ipix_ok = icmp ne ptr %ipix, null
  %idirect = and i1 %ich_ok, %ipix_ok
  %ich64 = sext i32 %ich to i64
  %is_if32 = icmp eq i32 %ifmt, 2
  %is_if16 = icmp eq i32 %ifmt, 1
  %fast_if32 = and i1 %idirect, %is_if32
  %fast_if16 = and i1 %idirect, %is_if16
  %em1 = select i1 %fast_if16, i32 1, i32 0
  %emode = select i1 %fast_if32, i32 2, i32 %em1
  %ethr = call i32 @lml_parallel_num_threads()
  %ep0 = icmp sge i64 %npix, 16384
  %ep1 = icmp sgt i32 %h, 1
  %ep2 = icmp sgt i32 %ethr, 1
  %ep01 = and i1 %ep0, %ep1
  %epar = and i1 %ep01, %ep2
  br i1 %epar, label %img_prep_par, label %img_prep_ser
img_prep_par:
  %ek0 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 0
  %ek1 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 1
  %ek2 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 2
  %ek3 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 3
  %ek4 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 4
  %ek5 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 5
  %ek6 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 6
  %ek7 = getelementptr inbounds %struct.EnvPrepCtx, ptr %ep_ctx, i64 0, i32 7
  store ptr %darr, ptr %ek0, align 8
  store ptr %ipix, ptr %ek1, align 8
  store ptr %img, ptr %ek2, align 8
  store ptr %row_sums, ptr %ek3, align 8
  store ptr %row_maxs, ptr %ek4, align 8
  store i64 %w64, ptr %ek5, align 8
  store i64 %ich64, ptr %ek6, align 8
  store i32 %emode, ptr %ek7, align 4
  %ethr64 = sext i32 %ethr to i64
  %et4 = shl nuw nsw i64 %ethr64, 2
  %ech0 = sdiv i64 %h64, %et4
  %ech_lt1 = icmp slt i64 %ech0, 1
  %echunk = select i1 %ech_lt1, i64 1, i64 %ech0
  call void @lml_parallel_for(i64 0, i64 %h64, i64 %echunk, ptr @env_prep_worker, ptr %ep_ctx)
  br label %iy_reduce
img_prep_ser:
  call void @env_prep_rows(ptr %darr, ptr %ipix, ptr %img, ptr %row_sums, ptr %row_maxs, i64 %w64, i64 %ich64, i32 %emode, i64 0, i64 %h64)
  br label %iy_reduce
iy_reduce:
  %ry = phi i64 [ 0, %img_prep_par ], [ 0, %img_prep_ser ], [ %ry_n, %iy_reduce ]
  %dsum_d0 = phi double [ 0.0, %img_prep_par ], [ 0.0, %img_prep_ser ], [ %dsum_d, %iy_reduce ]
  %mrgb0 = phi float [ 0.0, %img_prep_par ], [ 0.0, %img_prep_ser ], [ %mrgb, %iy_reduce ]
  %rsp_r = getelementptr inbounds double, ptr %row_sums, i64 %ry
  %rmp_r = getelementptr inbounds float, ptr %row_maxs, i64 %ry
  %rsv = load double, ptr %rsp_r, align 8
  %rmv = load float, ptr %rmp_r, align 4
  %dsum_d = fadd double %dsum_d0, %rsv
  %mrgb = call float @fmax_z(float %mrgb0, float %rmv)
  %ry_n = add nuw nsw i64 %ry, 1
  %ry_m = icmp slt i64 %ry_n, %h64
  br i1 %ry_m, label %iy_reduce, label %iy_done
iy_done:
  call void @lml_free(ptr %row_sums)
  %dsum = fptrunc double %dsum_d to float
  %pc2_sz_p = getelementptr %struct.PiecewiseConstant2D, ptr null, i64 1
  %pc2_sz = ptrtoint ptr %pc2_sz_p to i64
  %pc2_full = call ptr @pbrt_alloc_dense(i64 %pc2_sz)
  %pf_null = icmp eq ptr %pc2_full, null
  br i1 %pf_null, label %img_fail_full, label %img_init_full
img_fail_full:
  call void @lml_free(ptr %row_maxs)
  call void @lml_free(ptr %darr)
  store ptr null, ptr %f12, align 8
  store ptr null, ptr %f13, align 8
  ret void
img_init_full:
  %ok_f = call i32 @pbrt_pc2d_init(ptr %pc2_full, ptr %darr, i32 %w, i32 %h)
  %ok_f_bad = icmp eq i32 %ok_f, 0
  br i1 %ok_f_bad, label %img_fail_finit, label %img_full_ok
img_fail_finit:
  call void @lml_free(ptr %row_maxs)
  call void @lml_free(ptr %pc2_full)
  call void @lml_free(ptr %darr)
  store ptr null, ptr %f12, align 8
  store ptr null, ptr %f13, align 8
  ret void
img_full_ok:
  call void @pc2d_attach_rgb_pack(ptr %pc2_full, ptr %img)
  store ptr %pc2_full, ptr %f12, align 8
  ; Compensated distribution: max(v - avg, 0) (parallelized by rows, reusing row_maxs as i32 row_any)
  %npix_f = sitofp i64 %npix to float
  %avg = fdiv float %dsum, %npix_f
  br i1 %epar, label %comp_par, label %comp_ser
comp_par:
  %ck0 = getelementptr inbounds %struct.EnvCompCtx, ptr %ec_ctx, i64 0, i32 0
  %ck1 = getelementptr inbounds %struct.EnvCompCtx, ptr %ec_ctx, i64 0, i32 1
  %ck2 = getelementptr inbounds %struct.EnvCompCtx, ptr %ec_ctx, i64 0, i32 2
  %ck3 = getelementptr inbounds %struct.EnvCompCtx, ptr %ec_ctx, i64 0, i32 3
  store ptr %darr, ptr %ck0, align 8
  store ptr %row_maxs, ptr %ck1, align 8
  store i64 %w64, ptr %ck2, align 8
  store float %avg, ptr %ck3, align 4
  %cthr64_c = sext i32 %ethr to i64
  %ct4_c = shl nuw nsw i64 %cthr64_c, 2
  %cch0_c = sdiv i64 %h64, %ct4_c
  %cch_lt1_c = icmp slt i64 %cch0_c, 1
  %cchunk_c = select i1 %cch_lt1_c, i64 1, i64 %cch0_c
  call void @lml_parallel_for(i64 0, i64 %h64, i64 %cchunk_c, ptr @env_comp_worker, ptr %ec_ctx)
  br label %comp_red
comp_ser:
  call void @env_comp_rows(ptr %darr, ptr %row_maxs, i64 %w64, float %avg, i64 0, i64 %h64)
  br label %comp_red
comp_red:
  %cy = phi i64 [ 0, %comp_par ], [ 0, %comp_ser ], [ %cy_n, %comp_red ]
  %any_pos0 = phi i32 [ 0, %comp_par ], [ 0, %comp_ser ], [ %any_pos, %comp_red ]
  %cap = getelementptr inbounds i32, ptr %row_maxs, i64 %cy
  %cav_i = load i32, ptr %cap, align 4
  %any_pos = or i32 %any_pos0, %cav_i
  %cy_n = add nuw nsw i64 %cy, 1
  %cy_m = icmp slt i64 %cy_n, %h64
  br i1 %cy_m, label %comp_red, label %comp_chk
comp_chk:
  call void @lml_free(ptr %row_maxs)
  %all_z = icmp eq i32 %any_pos, 0
  br i1 %all_z, label %fill_ones, label %build_comp
fill_ones:
  %oi = phi i64 [ 0, %comp_chk ], [ %oi1, %fill_ones ]
  %op = getelementptr float, ptr %darr, i64 %oi
  store float 1.0, ptr %op, align 4
  %oi1 = add i64 %oi, 1
  %omore = icmp slt i64 %oi1, %npix
  br i1 %omore, label %fill_ones, label %build_comp
build_comp:
  %pc2_comp = call ptr @pbrt_alloc_dense(i64 %pc2_sz)
  %pc_null = icmp eq ptr %pc2_comp, null
  br i1 %pc_null, label %img_fail_comp, label %img_init_comp
img_fail_comp:
  call void @lml_free(ptr %darr)
  store ptr null, ptr %f13, align 8
  br label %img_set_pow
img_init_comp:
  %ok_c = call i32 @pbrt_pc2d_init(ptr %pc2_comp, ptr %darr, i32 %w, i32 %h)
  %ok_c_bad = icmp eq i32 %ok_c, 0
  br i1 %ok_c_bad, label %img_fail_cinit, label %img_comp_ok
img_fail_cinit:
  call void @lml_free(ptr %pc2_comp)
  call void @lml_free(ptr %darr)
  store ptr null, ptr %f13, align 8
  br label %img_set_pow
img_comp_ok:
  call void @pc2d_attach_rgb_pack(ptr %pc2_comp, ptr %img)
  store ptr %pc2_comp, ptr %f13, align 8
  call void @lml_free(ptr %darr)
  ; Both pc2_full and pc2_comp now have packed_pix ({r,g,b,pdf}); free raw img->pix (saves 50-200 MB!)
  %pf_flp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_full, i64 0, i32 8
  %pf_pkp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_full, i64 0, i32 11
  %pc_flp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_comp, i64 0, i32 8
  %pc_pkp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_comp, i64 0, i32 11
  %pf_fl = load i32, ptr %pf_flp, align 4
  %pf_pk = load ptr, ptr %pf_pkp, align 8
  %pc_fl = load i32, ptr %pc_flp, align 4
  %pc_pk = load ptr, ptr %pc_pkp, align 8
  %pf_b2 = and i32 %pf_fl, 2
  %pc_b2 = and i32 %pc_fl, 2
  %pf_ok0 = icmp ne i32 %pf_b2, 0
  %pf_ok1 = icmp ne ptr %pf_pk, null
  %pc_ok0 = icmp ne i32 %pc_b2, 0
  %pc_ok1 = icmp ne ptr %pc_pk, null
  %pf_ok = and i1 %pf_ok0, %pf_ok1
  %pc_ok = and i1 %pc_ok0, %pc_ok1
  %both_pk = and i1 %pf_ok, %pc_ok
  br i1 %both_pk, label %free_raw_ipix, label %img_set_pow
free_raw_ipix:
  %raw_pix = load ptr, ptr %ipix_p, align 8
  %has_raw_pix = icmp ne ptr %raw_pix, null
  br i1 %has_raw_pix, label %do_free_ipix, label %img_set_pow
do_free_ipix:
  call void @lml_free(ptr %raw_pix)
  store ptr null, ptr %ipix_p, align 8
  br label %img_set_pow
img_set_pow:
  %r2_i = fmul float %rad, %rad
  %pw0 = fmul float %avg, %scale
  %pw1 = fmul float %pw0, 0x405AB6D760000000
  %pw2 = fmul float %pw1, 0x4043BD3CC0000000 ; 4*pi^2
  %pw_i = fmul float %pw2, %r2_i
  store float %pw_i, ptr %f15, align 4
  ret void

done:
  ret void
}

define dso_local void @pbrt_light_free(ptr %light) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %kind = load i32, ptr %f0, align 4
  %is_area = icmp eq i32 %kind, 3
  br i1 %is_area, label %free_area, label %chk_inf
free_area:
  %pc1 = load ptr, ptr %f11, align 8
  %h1 = icmp ne ptr %pc1, null
  br i1 %h1, label %fa_do, label %done
fa_do:
  call void @pbrt_pc1d_free(ptr %pc1)
  call void @lml_free(ptr %pc1)
  store ptr null, ptr %f11, align 8
  br label %done
chk_inf:
  %pc2a = load ptr, ptr %f12, align 8
  %ha = icmp ne ptr %pc2a, null
  br i1 %ha, label %fi_a, label %chk_inf2
fi_a:
  call void @pbrt_pc2d_free(ptr %pc2a)
  call void @lml_free(ptr %pc2a)
  store ptr null, ptr %f12, align 8
  br label %chk_inf2
chk_inf2:
  %pc2b = load ptr, ptr %f13, align 8
  %hb = icmp ne ptr %pc2b, null
  br i1 %hb, label %fi_b, label %done
fi_b:
  %is_ptl = icmp eq i32 %kind, 8
  br i1 %is_ptl, label %fi_ptl, label %fi_pc2b
fi_ptl:
  call void @lml_free(ptr %pc2b)
  store ptr null, ptr %f13, align 8
  br label %done
fi_pc2b:
  call void @pbrt_pc2d_free(ptr %pc2b)
  call void @lml_free(ptr %pc2b)
  store ptr null, ptr %f13, align 8
  br label %done
done:
  ret void
}

; ============================================================================
; Light Evaluation (Le for Infinite lights, L for Area lights)
; ============================================================================

declare ptr @pbrt_colorspace_for_image(i32) nounwind memory(none)
declare <4 x float> @pbrt_illuminant_in_space(ptr captures(none), %struct.Vec3f, <4 x float>) nounwind memory(read)

; Packed texels and the original image are in the same source gamut.
; Reconstruct there, not after an RGB matrix conversion to sRGB.
define dso_local <4 x float> @pbrt_image_illuminant(ptr captures(none) %img, %struct.Vec3f %rgb, <4 x float> %lams) nounwind memory(read) {
entry:
  %idp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 5
  %id = load i32, ptr %idp, align 4
  %cs = call ptr @pbrt_colorspace_for_image(i32 %id)
  %spec = call <4 x float> @pbrt_illuminant_in_space(ptr %cs, %struct.Vec3f %rgb, <4 x float> %lams)
  ret <4 x float> %spec
}

define internal <4 x float> @img_inf_le_uv(ptr captures(none) %img, float %scale, %struct.Vec2f %uv, <4 x float> %lams) nounwind memory(read) {
entry:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %wb = icmp sle i32 %w, 0
  %hb = icmp sle i32 %h, 0
  %whb = or i1 %wb, %hb
  br i1 %whb, label %ret0, label %go
ret0:
  ret <4 x float> zeroinitializer
go:
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %xf = fmul float %u, %wf
  %yf = fmul float %v, %hf
  %xf_fl = call float @llvm.floor.f32(float %xf)
  %yf_fl = call float @llvm.floor.f32(float %yf)
  %wm1 = sub i32 %w, 1
  %hm1 = sub i32 %h, 1
  %ix = call i32 @safe_fptosi_clamped(float %xf_fl, i32 %wm1)
  %iy = call i32 @safe_fptosi_clamped(float %yf_fl, i32 %hm1)
  ; Direct Float32 (fmt==2) & Half16 (fmt==1) RGB fast paths (skip 3x lml_img_get_channel!)
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %fmtp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 3
  %pixp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %ch = load i32, ptr %chp, align 4
  %fmt = load i32, ptr %fmtp, align 4
  %pix = load ptr, ptr %pixp, align 8
  %f_ok2 = icmp sge i32 %ch, 3
  %f_ok3 = icmp ne ptr %pix, null
  %can_fast = and i1 %f_ok2, %f_ok3
  br i1 %can_fast, label %fast_disp, label %slow_ld
fast_disp:
  %iy64 = zext i32 %iy to i64
  %w64 = zext i32 %w to i64
  %ix64 = zext i32 %ix to i64
  %ch64 = zext i32 %ch to i64
  %row = mul i64 %iy64, %w64
  %pidx = add i64 %row, %ix64
  %foff = mul i64 %pidx, %ch64
  %is_f16 = icmp eq i32 %fmt, 1
  br i1 %is_f16, label %fast_ld16, label %chk_f32
fast_ld16:
  %hp0 = getelementptr inbounds half, ptr %pix, i64 %foff
  %hp1 = getelementptr inbounds half, ptr %hp0, i64 1
  %hp2 = getelementptr inbounds half, ptr %hp0, i64 2
  %h0 = load half, ptr %hp0, align 2
  %h1 = load half, ptr %hp1, align 2
  %h2 = load half, ptr %hp2, align 2
  %rh = fpext half %h0 to float
  %gh = fpext half %h1 to float
  %bh = fpext half %h2 to float
  br label %got_rgb
chk_f32:
  %is_f32 = icmp eq i32 %fmt, 2
  br i1 %is_f32, label %fast_ld32, label %slow_ld
fast_ld32:
  %fp0 = getelementptr float, ptr %pix, i64 %foff
  %fp1 = getelementptr float, ptr %fp0, i64 1
  %fp2 = getelementptr float, ptr %fp0, i64 2
  %rf = load float, ptr %fp0, align 4
  %gf = load float, ptr %fp1, align 4
  %bf = load float, ptr %fp2, align 4
  br label %got_rgb
slow_ld:
  %rs = call float @lml_img_get_channel(ptr %img, i32 %ix, i32 %iy, i32 0, i32 3)
  %gs = call float @lml_img_get_channel(ptr %img, i32 %ix, i32 %iy, i32 1, i32 3)
  %bs = call float @lml_img_get_channel(ptr %img, i32 %ix, i32 %iy, i32 2, i32 3)
  br label %got_rgb
got_rgb:
  %r0 = phi float [ %rh, %fast_ld16 ], [ %rf, %fast_ld32 ], [ %rs, %slow_ld ]
  %g0 = phi float [ %gh, %fast_ld16 ], [ %gf, %fast_ld32 ], [ %gs, %slow_ld ]
  %b0 = phi float [ %bh, %fast_ld16 ], [ %bf, %fast_ld32 ], [ %bs, %slow_ld ]
  %r_ok0 = fcmp ogt float %r0, 0.0
  %r_ok1 = fcmp olt float %r0, 0x7FF0000000000000
  %r_ok = and i1 %r_ok0, %r_ok1
  %r = select i1 %r_ok, float %r0, float 0.0
  %g_ok0 = fcmp ogt float %g0, 0.0
  %g_ok1 = fcmp olt float %g0, 0x7FF0000000000000
  %g_ok = and i1 %g_ok0, %g_ok1
  %g = select i1 %g_ok, float %g0, float 0.0
  %b_ok0 = fcmp ogt float %b0, 0.0
  %b_ok1 = fcmp olt float %b0, 0x7FF0000000000000
  %b_ok = and i1 %b_ok0, %b_ok1
  %b = select i1 %b_ok, float %b0, float 0.0
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %spec = call <4 x float> @pbrt_image_illuminant(ptr %img, %struct.Vec3f %rgb, <4 x float> %lams)
  %vs = call <4 x float> @splat4(float %scale)
  %res = fmul <4 x float> %spec, %vs
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_light_le(ptr %light, %struct.Vec3f %ray_d, <4 x float> %lams) nounwind memory(read) {
entry:
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %ray_d)
  %rd_zero = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_zero, label %ret0, label %le_go
le_go:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %kind = load i32, ptr %f0, align 4
  %scale = load float, ptr %f3, align 4
  %is_unif = icmp eq i32 %kind, 4
  br i1 %is_unif, label %do_unif, label %chk_img
do_unif:
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %spec = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vs = call <4 x float> @splat4(float %scale)
  %res_u = fmul <4 x float> %spec, %vs
  ret <4 x float> %res_u
chk_img:
  %is_img5 = icmp eq i32 %kind, 5
  %is_img8 = icmp eq i32 %kind, 8
  %is_img = or i1 %is_img5, %is_img8
  br i1 %is_img, label %do_img, label %ret0
do_img:
  %img = load ptr, ptr %f11, align 8
  %null_i = icmp eq ptr %img, null
  br i1 %null_i, label %ret0, label %eval_img
eval_img:
  %minv = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %minv, %struct.Vec3f %ray_d)
  %wl = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl0)
  %uv = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl)
  ; For ImageInfinite (kind==5), read co-located packed_pix so the immediately following MIS PDF_Li hits L1!
  br i1 %is_img5, label %chk_pk_le, label %eval_img_raw
chk_pk_le:
  %f12_le = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13_le = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %pc2_c_le = load ptr, ptr %f13_le, align 8
  %pc2_f_le = load ptr, ptr %f12_le, align 8
  %has_c_le = icmp ne ptr %pc2_c_le, null
  %pc2_le = select i1 %has_c_le, ptr %pc2_c_le, ptr %pc2_f_le
  %has_p_le = icmp ne ptr %pc2_le, null
  br i1 %has_p_le, label %ld_pk_meta, label %eval_img_raw
ld_pk_meta:
  %pnu_p = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_le, i64 0, i32 0
  %pnv_p = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_le, i64 0, i32 1
  %pfl_p = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_le, i64 0, i32 8
  %ppk_p = getelementptr %struct.PiecewiseConstant2D, ptr %pc2_le, i64 0, i32 11
  %pnu = load i32, ptr %pnu_p, align 4
  %pnv = load i32, ptr %pnv_p, align 4
  %pfl = load i32, ptr %pfl_p, align 4
  %ppk = load ptr, ptr %ppk_p, align 8
  %pk_b = and i32 %pfl, 2
  %pk_ok0 = icmp ne i32 %pk_b, 0
  %pk_ok1 = icmp ne ptr %ppk, null
  %pk_ok2 = icmp sgt i32 %pnu, 0
  %pk_ok3 = icmp sgt i32 %pnv, 0
  %pk_a = and i1 %pk_ok0, %pk_ok1
  %pk_c = and i1 %pk_ok2, %pk_ok3
  %pk_ok = and i1 %pk_a, %pk_c
  br i1 %pk_ok, label %eval_pk_le, label %eval_img_raw
eval_pk_le:
  %u_le = extractvalue %struct.Vec2f %uv, 0
  %v_le = extractvalue %struct.Vec2f %uv, 1
  %pnuf = sitofp i32 %pnu to float
  %pnvf = sitofp i32 %pnv to float
  %uf_le = fmul float %u_le, %pnuf
  %vf_le = fmul float %v_le, %pnvf
  %pnum1 = sub i32 %pnu, 1
  %pnvm1 = sub i32 %pnv, 1
  %iu_le = call i32 @safe_fptosi_clamped(float %uf_le, i32 %pnum1)
  %iv_le = call i32 @safe_fptosi_clamped(float %vf_le, i32 %pnvm1)
  %iv64_le = sext i32 %iv_le to i64
  %nu64_le = sext i32 %pnu to i64
  %iu64_le = sext i32 %iu_le to i64
  %ro_le = mul i64 %iv64_le, %nu64_le
  %cidx_le = add i64 %ro_le, %iu64_le
  %v4_le = call <4 x float> @pc2d_read_packed(ptr %ppk, i64 %cidx_le)
  %r_le = extractelement <4 x float> %v4_le, i32 0
  %g_le = extractelement <4 x float> %v4_le, i32 1
  %b_le = extractelement <4 x float> %v4_le, i32 2
  %rgb_le = call %struct.Vec3f @pbrt_vec3_make(float %r_le, float %g_le, float %b_le)
  %spec_le = call <4 x float> @pbrt_image_illuminant(ptr %img, %struct.Vec3f %rgb_le, <4 x float> %lams)
  %vs_le = call <4 x float> @splat4(float %scale)
  %res_pk = fmul <4 x float> %spec_le, %vs_le
  ret <4 x float> %res_pk
eval_img_raw:
  %res_i = call <4 x float> @img_inf_le_uv(ptr %img, float %scale, %struct.Vec2f %uv, <4 x float> %lams)
  ret <4 x float> %res_i
ret0:
  ret <4 x float> zeroinitializer
}

; Ray-aware Le (required for PortalImageInfiniteLight: enforces one-sidedness & portal quad bounds)
define dso_local <4 x float> @pbrt_light_le_ray(ptr %light, %struct.Vec3f %ray_o, %struct.Vec3f %ray_d, <4 x float> %lams) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_ptl = icmp eq i32 %kind, 8
  br i1 %is_ptl, label %chk_ptl, label %std_le
chk_ptl:
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %ray_d)
  %rd_zero = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_zero, label %ret_z, label %ptl_ld
ptl_ld:
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %pv_p = load ptr, ptr %f13, align 8
  %bad_pv = icmp eq ptr %pv_p, null
  br i1 %bad_pv, label %ret_z, label %ptl_geom
ptl_geom:
  %wd = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ray_d)
  %q0 = load %struct.Vec3f, ptr %pv_p, align 4
  %q1p = getelementptr %struct.Vec3f, ptr %pv_p, i64 1
  %q3p = getelementptr %struct.Vec3f, ptr %pv_p, i64 3
  %q1 = load %struct.Vec3f, ptr %q1p, align 4
  %q3 = load %struct.Vec3f, ptr %q3p, align 4
  %pe1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q1, %struct.Vec3f %q0)
  %pe2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q3, %struct.Vec3f %q0)
  ; pbrt-v4 portalFrame = Frame::FromXY(p03, p01) => z = Normalize(Cross(p3 - p0, p1 - p0))
  %pcr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %pe2, %struct.Vec3f %pe1)
  %parea = call float @pbrt_vec3_len(%struct.Vec3f %pcr)
  %pza = fcmp ole float %parea, 0.0
  br i1 %pza, label %ret_z, label %ptl_side
ptl_side:
  %pn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pcr)
  %pden = call float @pbrt_vec3_dot(%struct.Vec3f %wd, %struct.Vec3f %pn)
  %pden_bad = fcmp ole float %pden, 0x3EB0C6F7A0000000
  br i1 %pden_bad, label %ret_z, label %ptl_t
ptl_t:
  %q0mr = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q0, %struct.Vec3f %ray_o)
  %pnum = call float @pbrt_vec3_dot(%struct.Vec3f %q0mr, %struct.Vec3f %pn)
  %pnum_bad = fcmp ole float %pnum, 0.0
  br i1 %pnum_bad, label %ret_z, label %ptl_uv
ptl_uv:
  %pt = fdiv float %pnum, %pden
  %pstep = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wd, float %pt)
  %phit = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ray_o, %struct.Vec3f %pstep)
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %phit, %struct.Vec3f %q0)
  %e1l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pe1)
  %e2l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pe2)
  %el0 = fcmp ule float %e1l2, 0.0
  %el1 = fcmp ule float %e2l2, 0.0
  %el_bad = or i1 %el0, %el1
  br i1 %el_bad, label %ret_z, label %ptl_uv_ok
ptl_uv_ok:
  %ru_dot = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %pe1)
  %rv_dot = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %pe2)
  %pu = fdiv float %ru_dot, %e1l2
  %pv = fdiv float %rv_dot, %e2l2
  %u0 = fcmp oge float %pu, 0.0
  %u1 = fcmp ole float %pu, 1.0
  %v0 = fcmp oge float %pv, 0.0
  %v1 = fcmp ole float %pv, 1.0
  %uok = and i1 %u0, %u1
  %vok = and i1 %v0, %v1
  %in_q = and i1 %uok, %vok
  br i1 %in_q, label %std_le, label %ret_z
std_le:
  %r_std = tail call <4 x float> @pbrt_light_le(ptr %light, %struct.Vec3f %ray_d, <4 x float> %lams)
  ret <4 x float> %r_std
ret_z:
  ret <4 x float> zeroinitializer
}

; Line-based portal Le for BDPT/MLT/SPPM SampleLe (ray starts on sky bounding disk, travels -ray_d into scene)
define dso_local <4 x float> @pbrt_light_le_portal_line(ptr %light, %struct.Vec3f %ray_o, %struct.Vec3f %ray_d, <4 x float> %lams) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_ptl = icmp eq i32 %kind, 8
  br i1 %is_ptl, label %chk_ptl, label %std_le
chk_ptl:
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %ray_d)
  %rd_zero = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_zero, label %ret_z, label %ptl_ld
ptl_ld:
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %pv_p = load ptr, ptr %f13, align 8
  %bad_pv = icmp eq ptr %pv_p, null
  br i1 %bad_pv, label %ret_z, label %ptl_geom
ptl_geom:
  %wd = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ray_d)
  %q0 = load %struct.Vec3f, ptr %pv_p, align 4
  %q1p = getelementptr %struct.Vec3f, ptr %pv_p, i64 1
  %q3p = getelementptr %struct.Vec3f, ptr %pv_p, i64 3
  %q1 = load %struct.Vec3f, ptr %q1p, align 4
  %q3 = load %struct.Vec3f, ptr %q3p, align 4
  %pe1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q1, %struct.Vec3f %q0)
  %pe2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q3, %struct.Vec3f %q0)
  %pcr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %pe2, %struct.Vec3f %pe1)
  %parea = call float @pbrt_vec3_len(%struct.Vec3f %pcr)
  %pza = fcmp ole float %parea, 0.0
  br i1 %pza, label %ret_z, label %ptl_side
ptl_side:
  %pn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pcr)
  %pden = call float @pbrt_vec3_dot(%struct.Vec3f %wd, %struct.Vec3f %pn)
  %pden_bad = fcmp ole float %pden, 0x3EB0C6F7A0000000
  br i1 %pden_bad, label %ret_z, label %ptl_uv
ptl_uv:
  %q0mr = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q0, %struct.Vec3f %ray_o)
  %pnum = call float @pbrt_vec3_dot(%struct.Vec3f %q0mr, %struct.Vec3f %pn)
  %pt = fdiv float %pnum, %pden
  %pstep = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wd, float %pt)
  %phit = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ray_o, %struct.Vec3f %pstep)
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %phit, %struct.Vec3f %q0)
  %e1l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pe1)
  %e2l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pe2)
  %el0 = fcmp ule float %e1l2, 0.0
  %el1 = fcmp ule float %e2l2, 0.0
  %el_bad = or i1 %el0, %el1
  br i1 %el_bad, label %ret_z, label %ptl_uv_ok
ptl_uv_ok:
  %ru_dot = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %pe1)
  %rv_dot = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %pe2)
  %pu = fdiv float %ru_dot, %e1l2
  %pv = fdiv float %rv_dot, %e2l2
  %u0 = fcmp oge float %pu, 0.0
  %u1 = fcmp ole float %pu, 1.0
  %v0 = fcmp oge float %pv, 0.0
  %v1 = fcmp ole float %pv, 1.0
  %uok = and i1 %u0, %u1
  %vok = and i1 %v0, %v1
  %in_q = and i1 %uok, %vok
  br i1 %in_q, label %std_le, label %ret_z
std_le:
  %r_std = tail call <4 x float> @pbrt_light_le(ptr %light, %struct.Vec3f %ray_d, <4 x float> %lams)
  ret <4 x float> %r_std
ret_z:
  ret <4 x float> zeroinitializer
}

define dso_local <4 x float> @pbrt_light_area_l(ptr %light, %struct.Vec3f %n, %struct.Vec3f %w, <4 x float> %lams) nounwind memory(read) {
entry:
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %ts_raw = load i32, ptr %f9, align 4
  %ts = and i32 %ts_raw, 1
  %dn = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %w)
  %is_ts = icmp ne i32 %ts, 0
  %front = fcmp ogt float %dn, 0.0
  %ok = or i1 %is_ts, %front
  br i1 %ok, label %emit, label %ret0
emit:
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %scale = load float, ptr %f3, align 4
  %spec = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vs = call <4 x float> @splat4(float %scale)
  %res = fmul <4 x float> %spec, %vs
  ret <4 x float> %res
ret0:
  ret <4 x float> zeroinitializer
}

; ============================================================================
; Light::SampleLi & Light::PDF_Li
; ============================================================================

declare float @pbrt_shape_area(ptr) nounwind memory(read)
declare %struct.Bounds3f @pbrt_shape_bounds(ptr) nounwind memory(read)
declare float @pbrt_shape_emitter_measure(ptr, %struct.Vec3f, %struct.Vec3f, float) nounwind memory(read)
declare i32 @pbrt_shape_sample_emitter(ptr, %struct.Vec2f, ptr, ptr, ptr) nounwind

; Inverse area density, common to SampleLi / PDF_Li and SampleLe / PDF_Le.
define dso_local float @pbrt_area_measure(ptr %light, %struct.Vec3f %p, %struct.Vec3f %n) nounwind memory(read) {
entry:
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %area = load float, ptr %f6, align 4
  %sh = load ptr, ptr %f13, align 8
  %mesh = icmp eq ptr %sh, null
  br i1 %mesh, label %tri, label %shape
tri:
  ret float %area
shape:
  %j = call float @pbrt_shape_emitter_measure(ptr %sh, %struct.Vec3f %p, %struct.Vec3f %n, float %area)
  ret float %j
}

define dso_local float @pbrt_area_sample_position(ptr %light, ptr %meshes, %struct.Vec2f %u, float %u_tri, ptr %pt_a, ptr %pn_a) nounwind {
entry:
  %tri_pdf = alloca float, align 4
  %tri_idx = alloca i32, align 4
  %uv_a = alloca %struct.Vec2f, align 4
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f8 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %mid = load i32, ptr %f8, align 4
  %ts = load i32, ptr %f9, align 4
  %pc1 = load ptr, ptr %f11, align 8
  %tot_area = load float, ptr %f6, align 4
  %shape = load ptr, ptr %f13, align 8
  %shape_ok = icmp ne ptr %shape, null
  br i1 %shape_ok, label %sa_shape, label %sa_mesh
sa_shape:
  %face = call i32 @pbrt_shape_sample_emitter(ptr %shape, %struct.Vec2f %u, ptr %pt_a, ptr %pn_a, ptr %uv_a)
  %sflags = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  br label %sa_point
sa_mesh:
  %bad_a0 = fcmp ule float %tot_area, 0.0
  %bad_pc1 = icmp eq ptr %pc1, null
  %bad_a = or i1 %bad_a0, %bad_pc1
  br i1 %bad_a, label %fail, label %sa_pick
sa_pick:
  %dummy_x = call float @pbrt_pc1d_sample(ptr %pc1, float %u_tri, ptr %tri_pdf, ptr %tri_idx)
  %tri = load i32, ptr %tri_idx, align 4
  %mid64 = sext i32 %mid to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %mf8p_a = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 8
  %apdf = call float @pbrt_tri_sample_area_uv(ptr %mp, i32 %tri, %struct.Vec2f %u, ptr %pt_a, ptr %pn_a, ptr %uv_a)
  br label %sa_point
sa_point:
  %tidx = phi i32 [ %tri, %sa_pick ], [ %face, %sa_shape ]
  %flags = phi ptr [ %mf8p_a, %sa_pick ], [ %sflags, %sa_shape ]
  %mf8_a = load i32, ptr %flags, align 4
  %ab_a = lshr i32 %mf8_a, 1
  %inv_a = and i32 %ts, 2
  %texs_a = load ptr, ptr %f12, align 8
  %ha0_a = icmp ugt i32 %ab_a, 0
  %ha1_a = icmp eq i32 %inv_a, 0
  %ha2_a = icmp ne ptr %texs_a, null
  %ha01_a = and i1 %ha0_a, %ha1_a
  %do_alpha_a = and i1 %ha01_a, %ha2_a
  %pl_a = load %struct.Vec3f, ptr %pt_a, align 4
  %nl_a = load %struct.Vec3f, ptr %pn_a, align 4
  br i1 %do_alpha_a, label %sa_alpha, label %sa_dist
sa_alpha:
  %atid_a = sub i32 %ab_a, 1
  %uva_v = load %struct.Vec2f, ptr %uv_a, align 4
  %aval_a = call float @pbrt_eval_texture_float_full(ptr %texs_a, i32 %atid_a, float 1.0, %struct.Vec3f %pl_a, i32 %tidx, %struct.Vec2f %uva_v, %struct.Vec3f %nl_a)
  %a_ge1 = fcmp oge float %aval_a, 1.0
  br i1 %a_ge1, label %sa_dist, label %sa_alpha_lt1
sa_alpha_lt1:
  %a_le0 = fcmp ule float %aval_a, 0.0
  br i1 %a_le0, label %fail, label %sa_alpha_hash
sa_alpha_hash:
  %hu_a = call float @light_hash_pt(%struct.Vec3f %pl_a)
  %a_mask = fcmp ogt float %hu_a, %aval_a
  br i1 %a_mask, label %fail, label %sa_dist
sa_dist:
  %j = call float @pbrt_area_measure(ptr %light, %struct.Vec3f %pl_a, %struct.Vec3f %nl_a)
  ret float %j
fail:
  ret float 0.0
}

define dso_local %struct.LightLiSample @pbrt_light_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 %allow_inc) nounwind {
entry:
  %pt_a = alloca %struct.Vec3f, align 4
  %pn_a = alloca %struct.Vec3f, align 4
  %map_pdf = alloca float, align 4
  %rgb_a = alloca %struct.Vec3f, align 4

  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13

  %kind = load i32, ptr %f0, align 4
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %scale = load float, ptr %f3, align 4

  switch i32 %kind, label %fail [
    i32 0, label %s_point
    i32 1, label %s_spot
    i32 2, label %s_distant
    i32 3, label %s_area
    i32 4, label %s_unif_inf
    i32 5, label %s_img_inf
    i32 6, label %s_proj
    i32 7, label %s_gonio
    i32 8, label %s_portal
  ]

s_proj:
  %pos_pr = load %struct.Vec3f, ptr %f4, align 4
  %dv_pr = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pos_pr, %struct.Vec3f %ref_p)
  %d2_pr = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_pr)
  %z_pr = fcmp ole float %d2_pr, 0.0
  br i1 %z_pr, label %fail, label %spr_ok
spr_ok:
  %wi_pr = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_pr)
  %nwi_pr = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_pr)
  %mi_pr = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl_pr0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_pr, %struct.Vec3f %nwi_pr)
  %wl_pr = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl_pr0)
  %wlz = extractvalue %struct.Vec3f %wl_pr, 2
  %z_bad = fcmp ole float %wlz, 0x3F50624DE0000000
  br i1 %z_bad, label %fail, label %spr_proj
spr_proj:
  %thf = load float, ptr %f6, align 4
  %asp = load float, ptr %f7, align 4
  %wlx = extractvalue %struct.Vec3f %wl_pr, 0
  %wly = extractvalue %struct.Vec3f %wl_pr, 1
  %den_p = fmul float %wlz, %thf
  %dp_bad = fcmp ule float %den_p, 0.0
  %asp_bad = fcmp ule float %asp, 0.0
  %pr_bad = or i1 %dp_bad, %asp_bad
  br i1 %pr_bad, label %fail, label %spr_proj_ok
spr_proj_ok:
  %sx = fdiv float %wlx, %den_p
  %sy = fdiv float %wly, %den_p
  %ag1 = fcmp ogt float %asp, 1.0
  %iasp = fdiv float 1.0, %asp
  %bx = select i1 %ag1, float %asp, float 1.0
  %by = select i1 %ag1, float 1.0, float %iasp
  %asx = call float @llvm.fabs.f32(float %sx)
  %asy = call float @llvm.fabs.f32(float %sy)
  %ox = fcmp ogt float %asx, %bx
  %oy = fcmp ogt float %asy, %by
  %oob_p = or i1 %ox, %oy
  br i1 %oob_p, label %fail, label %spr_img
spr_img:
  %u_pr0 = fdiv float %sx, %bx
  %v_pr0 = fdiv float %sy, %by
  %u_pr1 = fadd float %u_pr0, 1.0
  %v_pr1 = fsub float 1.0, %v_pr0
  %u_pr = fmul float 0.5, %u_pr1
  %v_pr = fmul float 0.5, %v_pr1
  %uv_pr0 = insertvalue %struct.Vec2f undef, float %u_pr, 0
  %uv_pr = insertvalue %struct.Vec2f %uv_pr0, float %v_pr, 1
  %img_pr = load ptr, ptr %f11, align 8
  %no_ipr = icmp eq ptr %img_pr, null
  br i1 %no_ipr, label %fail, label %spr_emit
spr_emit:
  %sc_pr = fdiv float %scale, %d2_pr
  %L_pr = call <4 x float> @img_inf_le_uv(ptr %img_pr, float %sc_pr, %struct.Vec2f %uv_pr, <4 x float> %lams)
  %rpr0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_pr, 0
  %rpr1 = insertvalue %struct.LightLiSample %rpr0, %struct.Vec3f %wi_pr, 1
  %rpr2 = insertvalue %struct.LightLiSample %rpr1, float 1.0, 2
  %rpr3 = insertvalue %struct.LightLiSample %rpr2, %struct.Vec3f %pos_pr, 3
  %rpr4 = insertvalue %struct.LightLiSample %rpr3, i32 1, 4
  %rpr5 = insertvalue %struct.LightLiSample %rpr4, i32 1, 5
  ret %struct.LightLiSample %rpr5

s_gonio:
  %pos_gn = load %struct.Vec3f, ptr %f4, align 4
  %dv_gn = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pos_gn, %struct.Vec3f %ref_p)
  %d2_gn = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_gn)
  %z_gn = fcmp ole float %d2_gn, 0.0
  br i1 %z_gn, label %fail, label %sgn_ok
sgn_ok:
  %wi_gn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_gn)
  %img_gn = load ptr, ptr %f11, align 8
  %has_ign = icmp ne ptr %img_gn, null
  br i1 %has_ign, label %sgn_lu, label %sgn_const
sgn_lu:
  %nwi_gn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_gn)
  %mi_gn = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl_gn0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_gn, %struct.Vec3f %nwi_gn)
  %wl_gn1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl_gn0)
  ; pbrt-v4 GoniometricLight::Create multiplies renderFromLight by swapYZ (1,0,0; 0,0,1; 0,1,0)
  %gnx = extractvalue %struct.Vec3f %wl_gn1, 0
  %gny = extractvalue %struct.Vec3f %wl_gn1, 1
  %gnz = extractvalue %struct.Vec3f %wl_gn1, 2
  %wl_gn = call %struct.Vec3f @pbrt_vec3_make(float %gnx, float %gnz, float %gny)
  %uv_gn = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl_gn)
  %wgp = getelementptr %struct.PbrtImage, ptr %img_gn, i64 0, i32 0
  %hgp = getelementptr %struct.PbrtImage, ptr %img_gn, i64 0, i32 1
  %wg = load i32, ptr %wgp, align 4
  %hg = load i32, ptr %hgp, align 4
  %wgb = icmp sle i32 %wg, 0
  %hgb = icmp sle i32 %hg, 0
  %whgb = or i1 %wgb, %hgb
  br i1 %whgb, label %sgn_const, label %sgn_lu_ok
sgn_lu_ok:
  %ug = extractvalue %struct.Vec2f %uv_gn, 0
  %vg = extractvalue %struct.Vec2f %uv_gn, 1
  %wgf = sitofp i32 %wg to float
  %hgf = sitofp i32 %hg to float
  %xg0 = fmul float %ug, %wgf
  %yg0 = fmul float %vg, %hgf
  %xgf = call float @llvm.floor.f32(float %xg0)
  %ygf = call float @llvm.floor.f32(float %yg0)
  %wgm1 = sub i32 %wg, 1
  %hgm1 = sub i32 %hg, 1
  %ixg = call i32 @safe_fptosi_clamped(float %xgf, i32 %wgm1)
  %iyg = call i32 @safe_fptosi_clamped(float %ygf, i32 %hgm1)
  %cgp = getelementptr %struct.PbrtImage, ptr %img_gn, i64 0, i32 2
  %cg = load i32, ptr %cgp, align 4
  %gv0 = call float @lml_img_get_channel(ptr %img_gn, i32 %ixg, i32 %iyg, i32 0, i32 3)
  %gn_rgb = icmp sge i32 %cg, 3
  br i1 %gn_rgb, label %sgn_rgb, label %sgn_gray
sgn_rgb:
  %gv1 = call float @lml_img_get_channel(ptr %img_gn, i32 %ixg, i32 %iyg, i32 1, i32 3)
  %gv2 = call float @lml_img_get_channel(ptr %img_gn, i32 %ixg, i32 %iyg, i32 2, i32 3)
  %gvs0 = fadd float %gv0, %gv1
  %gvs1 = fadd float %gvs0, %gv2
  %gv_avg = fmul float %gvs1, 0x3FD5555560000000 ; / 3.0 matching pbrt-v4 RGB Average()
  %gv_r = call float @llvm.maxnum.f32(float %gv_avg, float 0.0)
  br label %sgn_emit
sgn_gray:
  %gv_g = call float @llvm.maxnum.f32(float %gv0, float 0.0)
  br label %sgn_emit
sgn_const:
  br label %sgn_emit
sgn_emit:
  %gmult = phi float [ %gv_r, %sgn_rgb ], [ %gv_g, %sgn_gray ], [ 1.0, %sgn_const ]
  %spec_gn = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %sc_gn0 = fmul float %scale, %gmult
  %sc_gn = fdiv float %sc_gn0, %d2_gn
  %vsc_gn = call <4 x float> @splat4(float %sc_gn)
  %L_gn = fmul <4 x float> %spec_gn, %vsc_gn
  %rgn0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_gn, 0
  %rgn1 = insertvalue %struct.LightLiSample %rgn0, %struct.Vec3f %wi_gn, 1
  %rgn2 = insertvalue %struct.LightLiSample %rgn1, float 1.0, 2
  %rgn3 = insertvalue %struct.LightLiSample %rgn2, %struct.Vec3f %pos_gn, 3
  %rgn4 = insertvalue %struct.LightLiSample %rgn3, i32 1, 4
  %rgn5 = insertvalue %struct.LightLiSample %rgn4, i32 1, 5
  ret %struct.LightLiSample %rgn5

s_portal:
  %img_pt = load ptr, ptr %f11, align 8
  %pv_ptr = load ptr, ptr %f13, align 8
  %bad_pt0 = icmp eq ptr %img_pt, null
  %bad_pt1 = icmp eq ptr %pv_ptr, null
  %bad_pt = or i1 %bad_pt0, %bad_pt1
  br i1 %bad_pt, label %fail, label %spt_eval
spt_eval:
  %pp0 = load %struct.Vec3f, ptr %pv_ptr, align 4
  %p1p = getelementptr %struct.Vec3f, ptr %pv_ptr, i64 1
  %p3p = getelementptr %struct.Vec3f, ptr %pv_ptr, i64 3
  %pp1 = load %struct.Vec3f, ptr %p1p, align 4
  %pp3 = load %struct.Vec3f, ptr %p3p, align 4
  %e1_pt = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pp1, %struct.Vec3f %pp0)
  %e2_pt = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pp3, %struct.Vec3f %pp0)
  ; pbrt-v4 portalFrame = Frame::FromXY(p03, p01) => z = Normalize(Cross(p3 - p0, p1 - p0))
  %cr_pt = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %e2_pt, %struct.Vec3f %e1_pt)
  %area_pt = call float @pbrt_vec3_len(%struct.Vec3f %cr_pt)
  %za_pt = fcmp ole float %area_pt, 0.0
  br i1 %za_pt, label %fail, label %spt_side
spt_side:
  %n_pt = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr_pt)
  %q0mr_pt = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pp0, %struct.Vec3f %ref_p)
  %zref_pt = call float @pbrt_vec3_dot(%struct.Vec3f %q0mr_pt, %struct.Vec3f %n_pt)
  %behind_pt = fcmp ole float %zref_pt, 0.0
  br i1 %behind_pt, label %fail, label %spt_samp
spt_samp:
  %u_pt = extractvalue %struct.Vec2f %u, 0
  %v_pt = extractvalue %struct.Vec2f %u, 1
  %s1_pt = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %e1_pt, float %u_pt)
  %s2_pt = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %e2_pt, float %v_pt)
  %q0_pt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pp0, %struct.Vec3f %s1_pt)
  %p_pt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %q0_pt, %struct.Vec3f %s2_pt)
  %dv_pt = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p_pt, %struct.Vec3f %ref_p)
  %d2_pt = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_pt)
  %zd_pt = fcmp ole float %d2_pt, 0.0
  br i1 %zd_pt, label %fail, label %spt_ok
spt_ok:
  %wi_pt = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_pt)
  %cos_pt = call float @pbrt_vec3_dot(%struct.Vec3f %n_pt, %struct.Vec3f %wi_pt)
  %zc_pt = fcmp ole float %cos_pt, 0x3EB0C6F7A0000000
  br i1 %zc_pt, label %fail, label %spt_emit
spt_emit:
  %den_pt = fmul float %area_pt, %cos_pt
  %pdf_pt = fdiv float %d2_pt, %den_pt
  %mi_pt = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl_pt0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_pt, %struct.Vec3f %wi_pt)
  %wl_pt = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl_pt0)
  %uv_pt = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl_pt)
  %L_pt = call <4 x float> @img_inf_le_uv(ptr %img_pt, float %scale, %struct.Vec2f %uv_pt, <4 x float> %lams)
  %rad_pt = load float, ptr %f6, align 4
  %dist_pt = fmul float 2.0, %rad_pt
  %step_pt = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi_pt, float %dist_pt)
  %pl_pt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ref_p, %struct.Vec3f %step_pt)
  %rpt0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_pt, 0
  %rpt1 = insertvalue %struct.LightLiSample %rpt0, %struct.Vec3f %wi_pt, 1
  %rpt2 = insertvalue %struct.LightLiSample %rpt1, float %pdf_pt, 2
  %rpt3 = insertvalue %struct.LightLiSample %rpt2, %struct.Vec3f %pl_pt, 3
  %rpt4 = insertvalue %struct.LightLiSample %rpt3, i32 0, 4
  %rpt5 = insertvalue %struct.LightLiSample %rpt4, i32 1, 5
  ret %struct.LightLiSample %rpt5

s_point:
  %pos_p = load %struct.Vec3f, ptr %f4, align 4
  %dv_p = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pos_p, %struct.Vec3f %ref_p)
  %d2_p = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_p)
  %z_p = fcmp ole float %d2_p, 0.0
  br i1 %z_p, label %fail, label %sp_ok
sp_ok:
  %wi_p = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_p)
  %spec_p = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %sc_p = fdiv float %scale, %d2_p
  %vsc_p = call <4 x float> @splat4(float %sc_p)
  %L_p = fmul <4 x float> %spec_p, %vsc_p
  %rp0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_p, 0
  %rp1 = insertvalue %struct.LightLiSample %rp0, %struct.Vec3f %wi_p, 1
  %rp2 = insertvalue %struct.LightLiSample %rp1, float 1.0, 2
  %rp3 = insertvalue %struct.LightLiSample %rp2, %struct.Vec3f %pos_p, 3
  %rp4 = insertvalue %struct.LightLiSample %rp3, i32 1, 4
  %rp5 = insertvalue %struct.LightLiSample %rp4, i32 1, 5
  ret %struct.LightLiSample %rp5

s_spot:
  %pos_s = load %struct.Vec3f, ptr %f4, align 4
  %ax_s = load %struct.Vec3f, ptr %f5, align 4
  %c_tot = load float, ptr %f6, align 4
  %c_fall = load float, ptr %f7, align 4
  %dv_s = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pos_s, %struct.Vec3f %ref_p)
  %d2_s = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_s)
  %z_s = fcmp ole float %d2_s, 0.0
  br i1 %z_s, label %fail, label %ss_chk
ss_chk:
  %wi_s = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_s)
  %nwi_s = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_s)
  %ct_s = call float @pbrt_vec3_dot(%struct.Vec3f %nwi_s, %struct.Vec3f %ax_s)
  %out_cone = fcmp olt float %ct_s, %c_tot
  br i1 %out_cone, label %fail, label %ss_fall
ss_fall:
  %in_core = fcmp oge float %ct_s, %c_fall
  %num_f = fsub float %ct_s, %c_tot
  %den_f = fsub float %c_fall, %c_tot
  %df_ok = fcmp ogt float %den_f, 0.0
  %d0_f_r = fdiv float %num_f, %den_f
  %d0_f = select i1 %df_ok, float %d0_f_r, float 1.0
  ; pbrt-v4 SmoothStep(x, a, b) = t * t * (3 - 2 * t)
  %d2_f = fmul float %d0_f, %d0_f
  %t2_f = fmul float 2.0, %d0_f
  %tm3_f = fsub float 3.0, %t2_f
  %sm_f = fmul float %d2_f, %tm3_f
  %fall = select i1 %in_core, float 1.0, float %sm_f
  %spec_s = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %sf0 = fmul float %scale, %fall
  %sf = fdiv float %sf0, %d2_s
  %vsf = call <4 x float> @splat4(float %sf)
  %L_s = fmul <4 x float> %spec_s, %vsf
  %rs0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_s, 0
  %rs1 = insertvalue %struct.LightLiSample %rs0, %struct.Vec3f %wi_s, 1
  %rs2 = insertvalue %struct.LightLiSample %rs1, float 1.0, 2
  %rs3 = insertvalue %struct.LightLiSample %rs2, %struct.Vec3f %pos_s, 3
  %rs4 = insertvalue %struct.LightLiSample %rs3, i32 1, 4
  %rs5 = insertvalue %struct.LightLiSample %rs4, i32 1, 5
  ret %struct.LightLiSample %rs5

s_distant:
  %wi_d = load %struct.Vec3f, ptr %f4, align 4
  %rad_d = load float, ptr %f6, align 4
  %dist_d = fmul float 2.0, %rad_d
  %step_d = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi_d, float %dist_d)
  %pl_d = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ref_p, %struct.Vec3f %step_d)
  %spec_d = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsd = call <4 x float> @splat4(float %scale)
  %L_d = fmul <4 x float> %spec_d, %vsd
  %rd0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_d, 0
  %rd1 = insertvalue %struct.LightLiSample %rd0, %struct.Vec3f %wi_d, 1
  %rd2 = insertvalue %struct.LightLiSample %rd1, float 1.0, 2
  %rd3 = insertvalue %struct.LightLiSample %rd2, %struct.Vec3f %pl_d, 3
  %rd4 = insertvalue %struct.LightLiSample %rd3, i32 1, 4
  %rd5 = insertvalue %struct.LightLiSample %rd4, i32 1, 5
  ret %struct.LightLiSample %rd5

s_area:
  %ts = load i32, ptr %f9, align 4
  %tot_area = call float @pbrt_area_sample_position(ptr %light, ptr %meshes, %struct.Vec2f %u, float %u_tri, ptr %pt_a, ptr %pn_a)
  %valid_a = fcmp ogt float %tot_area, 0.0
  br i1 %valid_a, label %sa_dist, label %fail
sa_dist:
  %pl_a = load %struct.Vec3f, ptr %pt_a, align 4
  %nl_a = load %struct.Vec3f, ptr %pn_a, align 4
  %dv_a = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pl_a, %struct.Vec3f %ref_p)
  %d2_a = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_a)
  %z_a = fcmp ole float %d2_a, 0.0
  br i1 %z_a, label %fail, label %sa_eval
sa_eval:
  %wi_a = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_a)
  %nwi_a = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_a)
  %cos_l = call float @pbrt_vec3_dot(%struct.Vec3f %nl_a, %struct.Vec3f %nwi_a)
  %ts_b0 = and i32 %ts, 1
  %is_ts = icmp ne i32 %ts_b0, 0
  %abs_cl = call float @llvm.fabs.f32(float %cos_l)
  %vis_a = select i1 %is_ts, float %abs_cl, float %cos_l
  %back_a = fcmp ole float %vis_a, 0.0
  br i1 %back_a, label %fail, label %sa_ok
sa_ok:
  ; Solid-angle PDF = d^2 / (local area measure * |cos_l|)
  %den_a = fmul float %tot_area, %abs_cl
  %pdf_a = fdiv float %d2_a, %den_a
  %spec_a = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsa = call <4 x float> @splat4(float %scale)
  %L_a = fmul <4 x float> %spec_a, %vsa
  %ra0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_a, 0
  %ra1 = insertvalue %struct.LightLiSample %ra0, %struct.Vec3f %wi_a, 1
  %ra2 = insertvalue %struct.LightLiSample %ra1, float %pdf_a, 2
  %ra3 = insertvalue %struct.LightLiSample %ra2, %struct.Vec3f %pl_a, 3
  %inv_sh = lshr i32 %ts, 1
  %is_inv_delta = and i32 %inv_sh, 1
  %ra4 = insertvalue %struct.LightLiSample %ra3, i32 %is_inv_delta, 4
  %ra5 = insertvalue %struct.LightLiSample %ra4, i32 1, 5
  ret %struct.LightLiSample %ra5

s_unif_inf:
  %inc_u = icmp ne i32 %allow_inc, 0
  br i1 %inc_u, label %fail, label %su_ok
su_ok:
  %wi_u = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u)
  %rad_u = load float, ptr %f6, align 4
  %dist_u = fmul float 2.0, %rad_u
  %step_u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi_u, float %dist_u)
  %pl_u = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ref_p, %struct.Vec3f %step_u)
  %spec_u = call <4 x float> @light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsu = call <4 x float> @splat4(float %scale)
  %L_u = fmul <4 x float> %spec_u, %vsu
  %ru0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_u, 0
  %ru1 = insertvalue %struct.LightLiSample %ru0, %struct.Vec3f %wi_u, 1
  %ru2 = insertvalue %struct.LightLiSample %ru1, float 0x3FB45F3060000000, 2 ; 1/(4*pi)
  %ru3 = insertvalue %struct.LightLiSample %ru2, %struct.Vec3f %pl_u, 3
  %ru4 = insertvalue %struct.LightLiSample %ru3, i32 0, 4
  %ru5 = insertvalue %struct.LightLiSample %ru4, i32 1, 5
  ret %struct.LightLiSample %ru5

s_img_inf:
  %img_i = load ptr, ptr %f11, align 8
  %pc2_f = load ptr, ptr %f12, align 8
  %pc2_c = load ptr, ptr %f13, align 8
  %use_c = icmp ne i32 %allow_inc, 0
  %pc2 = select i1 %use_c, ptr %pc2_c, ptr %pc2_f
  %bad_i = icmp eq ptr %pc2, null
  br i1 %bad_i, label %fail, label %si_eval
si_eval:
  %uv_i = call %struct.Vec2f @pc2d_sample_core(ptr %pc2, %struct.Vec2f %u, ptr %map_pdf, ptr %rgb_a)
  %mpdf = load float, ptr %map_pdf, align 4
  %zp = fcmp ole float %mpdf, 0.0
  br i1 %zp, label %fail, label %si_ok
si_ok:
  %wl_i = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_i)
  %m_i = getelementptr %struct.Transform, ptr %f1, i64 0, i32 0
  %wi_i0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_i, %struct.Vec3f %wl_i)
  %wi_i = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi_i0)
  %pdf_i = fmul float %mpdf, 0x3FB45F3060000000 ; mapPDF / (4*pi)
  %rgb_pk = load %struct.Vec3f, ptr %rgb_a, align 4
  %rx_pk = extractvalue %struct.Vec3f %rgb_pk, 0
  %has_rgb_pk = fcmp oge float %rx_pk, 0.0
  br i1 %has_rgb_pk, label %si_l_fast, label %si_l_slow
si_l_fast:
  %spec_if = call <4 x float> @pbrt_image_illuminant(ptr %img_i, %struct.Vec3f %rgb_pk, <4 x float> %lams)
  %vsc_if = call <4 x float> @splat4(float %scale)
  %L_if = fmul <4 x float> %spec_if, %vsc_if
  br label %si_emit
si_l_slow:
  %L_is = call <4 x float> @img_inf_le_uv(ptr %img_i, float %scale, %struct.Vec2f %uv_i, <4 x float> %lams)
  br label %si_emit
si_emit:
  %L_i = phi <4 x float> [ %L_if, %si_l_fast ], [ %L_is, %si_l_slow ]
  %rad_i = load float, ptr %f6, align 4
  %dist_i = fmul float 2.0, %rad_i
  %step_i = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi_i, float %dist_i)
  %pl_i = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ref_p, %struct.Vec3f %step_i)
  %ri0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_i, 0
  %ri1 = insertvalue %struct.LightLiSample %ri0, %struct.Vec3f %wi_i, 1
  %ri2 = insertvalue %struct.LightLiSample %ri1, float %pdf_i, 2
  %ri3 = insertvalue %struct.LightLiSample %ri2, %struct.Vec3f %pl_i, 3
  %ri4 = insertvalue %struct.LightLiSample %ri3, i32 0, 4
  %ri5 = insertvalue %struct.LightLiSample %ri4, i32 1, 5
  ret %struct.LightLiSample %ri5

fail:
  ret %struct.LightLiSample zeroinitializer
}

define dso_local float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %ref_p, %struct.Vec3f %hit_p, %struct.Vec3f %hit_n, %struct.Vec3f %wi, i32 %allow_inc) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %kind = load i32, ptr %f0, align 4
  switch i32 %kind, label %ret0 [
    i32 3, label %p_area
    i32 4, label %p_unif
    i32 5, label %p_img
    i32 8, label %p_portal
  ]
p_portal:
  %pv_p = load ptr, ptr %f13, align 8
  %bad_pp = icmp eq ptr %pv_p, null
  br i1 %bad_pp, label %ret0, label %pp_eval
pp_eval:
  %q0 = load %struct.Vec3f, ptr %pv_p, align 4
  %q1p = getelementptr %struct.Vec3f, ptr %pv_p, i64 1
  %q3p = getelementptr %struct.Vec3f, ptr %pv_p, i64 3
  %q1 = load %struct.Vec3f, ptr %q1p, align 4
  %q3 = load %struct.Vec3f, ptr %q3p, align 4
  %pe1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q1, %struct.Vec3f %q0)
  %pe2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q3, %struct.Vec3f %q0)
  ; pbrt-v4 portalFrame = Frame::FromXY(p03, p01) => z = Normalize(Cross(p3 - p0, p1 - p0))
  %pcr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %pe2, %struct.Vec3f %pe1)
  %parea = call float @pbrt_vec3_len(%struct.Vec3f %pcr)
  %pza = fcmp ole float %parea, 0.0
  br i1 %pza, label %ret0, label %pp_ray
pp_ray:
  %pn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pcr)
  %pden = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %pn)
  %pzd = fcmp ole float %pden, 0x3EB0C6F7A0000000
  br i1 %pzd, label %ret0, label %pp_t
pp_t:
  %q0mr = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q0, %struct.Vec3f %ref_p)
  %pnum = call float @pbrt_vec3_dot(%struct.Vec3f %q0mr, %struct.Vec3f %pn)
  %pnum_ok = fcmp ogt float %pnum, 0.0
  br i1 %pnum_ok, label %pp_uv0, label %ret0
pp_uv0:
  %pt = fdiv float %pnum, %pden
  br label %pp_uv
pp_uv:
  %pstep = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi, float %pt)
  %phit = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ref_p, %struct.Vec3f %pstep)
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %phit, %struct.Vec3f %q0)
  %e1l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pe1)
  %e2l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pe2)
  %el_b0 = fcmp ule float %e1l2, 0.0
  %el_b1 = fcmp ule float %e2l2, 0.0
  %el_bad = or i1 %el_b0, %el_b1
  br i1 %el_bad, label %ret0, label %pp_uv_ok
pp_uv_ok:
  %ru_dot = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %pe1)
  %rv_dot = call float @pbrt_vec3_dot(%struct.Vec3f %rel, %struct.Vec3f %pe2)
  %pu = fdiv float %ru_dot, %e1l2
  %pv = fdiv float %rv_dot, %e2l2
  %u0_ok = fcmp oge float %pu, 0.0
  %u1_ok = fcmp ole float %pu, 1.0
  %v0_ok = fcmp oge float %pv, 0.0
  %v1_ok = fcmp ole float %pv, 1.0
  %uok = and i1 %u0_ok, %u1_ok
  %vok = and i1 %v0_ok, %v1_ok
  %in_q = and i1 %uok, %vok
  br i1 %in_q, label %pp_fin, label %ret0
pp_fin:
  %pt2 = fmul float %pt, %pt
  %pp_den = fmul float %parea, %pden
  %pp_pdf = fdiv float %pt2, %pp_den
  ret float %pp_pdf
p_area:
  %tot_a = call float @pbrt_area_measure(ptr %light, %struct.Vec3f %hit_p, %struct.Vec3f %hit_n)
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %hit_p, %struct.Vec3f %ref_p)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv)
  %nwi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi)
  %ac = call float @pbrt_vec3_abs_dot(%struct.Vec3f %hit_n, %struct.Vec3f %nwi)
  %den = fmul float %tot_a, %ac
  %z = fcmp ole float %den, 0.0
  %p_a = fdiv float %d2, %den
  %r_a = select i1 %z, float 0.0, float %p_a
  ret float %r_a
p_unif:
  %inc_u = icmp ne i32 %allow_inc, 0
  %r_u = select i1 %inc_u, float 0.0, float 0x3FB45F3060000000
  ret float %r_u
p_img:
  %pc2_f = load ptr, ptr %f12, align 8
  %pc2_c = load ptr, ptr %f13, align 8
  %use_c = icmp ne i32 %allow_inc, 0
  %pc2 = select i1 %use_c, ptr %pc2_c, ptr %pc2_f
  %bad = icmp eq ptr %pc2, null
  br i1 %bad, label %ret0, label %pi_eval
pi_eval:
  %minv = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %minv, %struct.Vec3f %wi)
  %wl = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl0)
  %uv = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl)
  %mp = call float @pbrt_pc2d_pdf(ptr %pc2, %struct.Vec2f %uv)
  %res = fmul float %mp, 0x3FB45F3060000000
  ret float %res
ret0:
  ret float 0.0
}

; ============================================================================
; LightSampler (Uniform, Power, and Exact Full-Importance LightBVH)
; ============================================================================

%struct.LBPrim = type { i32, %struct.LightBounds }

define internal float @lb_axis(%struct.Vec3f %v, i32 %ax) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %i0 = icmp eq i32 %ax, 0
  %i1 = icmp eq i32 %ax, 1
  %r0 = select i1 %i1, float %y, float %z
  %r = select i1 %i0, float %x, float %r0
  ret float %r
}

define internal %struct.Vec3f @lb_load_v3(ptr noalias readonly captures(none) %arr, i32 %vi) nounwind memory(argmem: read) alwaysinline {
entry:
  %v64 = sext i32 %vi to i64
  %o0 = mul nsw i64 %v64, 3
  %o1 = add nsw i64 %o0, 1
  %o2 = add nsw i64 %o0, 2
  %p0 = getelementptr inbounds float, ptr %arr, i64 %o0
  %p1 = getelementptr inbounds float, ptr %arr, i64 %o1
  %p2 = getelementptr inbounds float, ptr %arr, i64 %o2
  %x = load float, ptr %p0, align 4
  %y = load float, ptr %p1, align 4
  %z = load float, ptr %p2, align 4
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define internal %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %v)
  %ok = fcmp ogt float %l2, 0.0
  %l2_s = select i1 %ok, float %l2, float 1.0
  %len = call float @llvm.sqrt.f32(float %l2_s)
  %inv = fdiv float 1.0, %len
  %vn = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v, float %inv)
  %z1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %res = select i1 %ok, %struct.Vec3f %vn, %struct.Vec3f %z1
  ret %struct.Vec3f %res
}

define internal float @lb_rgb_max(%struct.Vec3f %rgb) nounwind memory(none) alwaysinline {
entry:
  %r0 = extractvalue %struct.Vec3f %rgb, 0
  %g0 = extractvalue %struct.Vec3f %rgb, 1
  %b0 = extractvalue %struct.Vec3f %rgb, 2
  %r = call float @fmax_z(float %r0, float 0.0)
  %g = call float @fmax_z(float %g0, float 0.0)
  %b = call float @fmax_z(float %b0, float 0.0)
  %m0 = call float @fmax_z(float %r, float %g)
  %m = call float @fmax_z(float %m0, float %b)
  ret float %m
}

; Exact pbrt-v4 DirectionCone::Union
define internal %struct.DirectionCone @lb_dir_cone_union(%struct.DirectionCone %a, %struct.DirectionCone %b) nounwind memory(none) {
entry:
  %ca = extractvalue %struct.DirectionCone %a, 1
  %cb = extractvalue %struct.DirectionCone %b, 1
  %a_emp = fcmp oeq float %ca, 0x7FF0000000000000
  br i1 %a_emp, label %ret_b, label %chk_b
chk_b:
  %b_emp = fcmp oeq float %cb, 0x7FF0000000000000
  br i1 %b_emp, label %ret_a, label %merge
ret_a:
  ret %struct.DirectionCone %a
ret_b:
  ret %struct.DirectionCone %b
merge:
  %wa = extractvalue %struct.DirectionCone %a, 0
  %wb = extractvalue %struct.DirectionCone %b, 0
  %ta = call float @pbrt_safe_acosf(float %ca)
  %tb = call float @pbrt_safe_acosf(float %cb)
  %td = call float @pbrt_angle_between(%struct.Vec3f %wa, %struct.Vec3f %wb)
  %td_b = fadd float %td, %tb
  %mb = call float @llvm.minnum.f32(float %td_b, float 0x400921FB60000000) ; pi
  %in_a = fcmp ole float %mb, %ta
  br i1 %in_a, label %ret_a, label %chk_in_b
chk_in_b:
  %td_a = fadd float %td, %ta
  %ma = call float @llvm.minnum.f32(float %td_a, float 0x400921FB60000000) ; pi
  %in_b = fcmp ole float %ma, %tb
  br i1 %in_b, label %ret_b, label %calc_cone
calc_cone:
  %ts0 = fadd float %ta, %td
  %ts1 = fadd float %ts0, %tb
  %to = fmul float %ts1, 0.5
  %full = fcmp oge float %to, 0x400921FB60000000 ; >= pi
  br i1 %full, label %ret_sphere, label %rot_axis
rot_axis:
  %wr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %wa, %struct.Vec3f %wb)
  %wrl2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %wr)
  %wr_z = fcmp ule float %wrl2, 0.0
  br i1 %wr_z, label %ret_sphere, label %do_rot
do_rot:
  ; Rodrigues rotation of unit vector wa around unit axis u = normalize(wa x wb) by theta_r = to - ta
  ; Since dot(u, wa) == 0: w = wa * cos(theta_r) + (u x wa) * sin(theta_r)
  %tr = fsub float %to, %ta
  %wrl = call float @llvm.sqrt.f32(float %wrl2)
  %inv_wrl = fdiv float 1.0, %wrl
  %u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wr, float %inv_wrl)
  %vp = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %u, %struct.Vec3f %wa)
  %cr = call float @lml_cosf(float %tr)
  %sr = call float @lml_sinf(float %tr)
  %w0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wa, float %cr)
  %w1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %vp, float %sr)
  %w_raw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %w0, %struct.Vec3f %w1)
  %w_fin = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %w_raw)
  %co0 = call float @lml_cosf(float %to)
  %co = call float @pbrt_clampf(float %co0, float -1.0, float 1.0)
  %r0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %w_fin, 0
  %r1 = insertvalue %struct.DirectionCone %r0, float %co, 1
  ret %struct.DirectionCone %r1
ret_sphere:
  %z1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %s0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %z1, 0
  %s1 = insertvalue %struct.DirectionCone %s0, float -1.0, 1
  ret %struct.DirectionCone %s1
}

define internal %struct.LightBounds @lb_empty() nounwind memory(none) alwaysinline {
entry:
  %be = call %struct.Bounds3f @pbrt_bounds3_empty()
  %z1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %r0 = insertvalue %struct.LightBounds poison, %struct.Bounds3f %be, 0
  %r1 = insertvalue %struct.LightBounds %r0, %struct.Vec3f %z1, 1
  %r2 = insertvalue %struct.LightBounds %r1, float 0.0, 2
  %r3 = insertvalue %struct.LightBounds %r2, float 1.0, 3
  %r4 = insertvalue %struct.LightBounds %r3, float 0.0, 4
  %r5 = insertvalue %struct.LightBounds %r4, i32 0, 5
  ret %struct.LightBounds %r5
}

define internal %struct.LightBounds @lb_union(%struct.LightBounds %a, %struct.LightBounds %b) nounwind memory(none) {
entry:
  %pa = extractvalue %struct.LightBounds %a, 2
  %pb = extractvalue %struct.LightBounds %b, 2
  %az = fcmp ule float %pa, 0.0
  br i1 %az, label %ret_b, label %chk_b
chk_b:
  %bz = fcmp ule float %pb, 0.0
  br i1 %bz, label %ret_a, label %do_union
ret_a:
  ret %struct.LightBounds %a
ret_b:
  ret %struct.LightBounds %b
do_union:
  %ba = extractvalue %struct.LightBounds %a, 0
  %wa = extractvalue %struct.LightBounds %a, 1
  %coa = extractvalue %struct.LightBounds %a, 3
  %cea = extractvalue %struct.LightBounds %a, 4
  %tsa = extractvalue %struct.LightBounds %a, 5
  %bb = extractvalue %struct.LightBounds %b, 0
  %wb = extractvalue %struct.LightBounds %b, 1
  %cob = extractvalue %struct.LightBounds %b, 3
  %ceb = extractvalue %struct.LightBounds %b, 4
  %tsb = extractvalue %struct.LightBounds %b, 5
  %ca0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %wa, 0
  %ca = insertvalue %struct.DirectionCone %ca0, float %coa, 1
  %cb0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %wb, 0
  %cb = insertvalue %struct.DirectionCone %cb0, float %cob, 1
  %cone = call %struct.DirectionCone @lb_dir_cone_union(%struct.DirectionCone %ca, %struct.DirectionCone %cb)
  %cw = extractvalue %struct.DirectionCone %cone, 0
  %cco = extractvalue %struct.DirectionCone %cone, 1
  %bu = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %ba, %struct.Bounds3f %bb)
  %phi = fadd float %pa, %pb
  %ce = call float @llvm.minnum.f32(float %cea, float %ceb)
  %ts = or i32 %tsa, %tsb
  %r0 = insertvalue %struct.LightBounds poison, %struct.Bounds3f %bu, 0
  %r1 = insertvalue %struct.LightBounds %r0, %struct.Vec3f %cw, 1
  %r2 = insertvalue %struct.LightBounds %r1, float %phi, 2
  %r3 = insertvalue %struct.LightBounds %r2, float %cco, 3
  %r4 = insertvalue %struct.LightBounds %r3, float %ce, 4
  %r5 = insertvalue %struct.LightBounds %r4, i32 %ts, 5
  ret %struct.LightBounds %r5
}

define internal %struct.Vec3f @lb_centroid(%struct.Bounds3f %b) nounwind memory(none) alwaysinline {
entry:
  %mn = extractvalue %struct.Bounds3f %b, 0
  %mx = extractvalue %struct.Bounds3f %b, 1
  %s = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mn, %struct.Vec3f %mx)
  %c = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %s, float 0.5)
  ret %struct.Vec3f %c
}

; Exact upstream pbrt-v4 BVHLightSampler::EvaluateCost
define internal float @lb_eval_cost(%struct.LightBounds %b, %struct.Bounds3f %pbounds, i32 %dim) nounwind memory(none) {
entry:
  %phi = extractvalue %struct.LightBounds %b, 2
  %pz = fcmp ule float %phi, 0.0
  br i1 %pz, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %box = extractvalue %struct.LightBounds %b, 0
  %co = extractvalue %struct.LightBounds %b, 3
  %ce = extractvalue %struct.LightBounds %b, 4
  %to = call float @pbrt_safe_acosf(float %co)
  %te = call float @pbrt_safe_acosf(float %ce)
  %tote = fadd float %to, %te
  %tw = call float @llvm.minnum.f32(float %tote, float 0x400921FB60000000) ; pi
  %co2 = fmul float %co, %co
  %omco2 = fsub float 1.0, %co2
  %so = call float @lml_safe_sqrtf(float %omco2)
  %omco = fsub float 1.0, %co
  %m0 = fmul float 0x401921FB60000000, %omco ; 2*pi*(1 - cosTheta_o)
  %tw2 = fmul float 2.0, %tw
  %ang = fsub float %to, %tw2
  %c_ang = call float @lml_cosf(float %ang)
  %t1a = fmul float %tw2, %so
  %t1b = fsub float %t1a, %c_ang
  %to2 = fmul float 2.0, %to
  %t1c = fmul float %to2, %so
  %t1d = fsub float %t1b, %t1c
  %t1e = fadd float %t1d, %co
  %m1 = fmul float 0x3FF921FB60000000, %t1e ; (pi/2) * (...)
  %mw = fadd float %m0, %m1
  %pmn = extractvalue %struct.Bounds3f %pbounds, 0
  %pmx = extractvalue %struct.Bounds3f %pbounds, 1
  %diag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pmx, %struct.Vec3f %pmn)
  %dx = extractvalue %struct.Vec3f %diag, 0
  %dy = extractvalue %struct.Vec3f %diag, 1
  %dz = extractvalue %struct.Vec3f %diag, 2
  %md0 = call float @fmax_z(float %dx, float %dy)
  %md = call float @fmax_z(float %md0, float %dz)
  %dd = call float @lb_axis(%struct.Vec3f %diag, i32 %dim)
  %dd_pos = fcmp ogt float %dd, 0.0
  %kr_r = fdiv float %md, %dd
  %kr = select i1 %dd_pos, float %kr_r, float 1.0
  %sa = call float @pbrt_bounds3_surface_area(%struct.Bounds3f %box)
  %c0 = fmul float %phi, %mw
  %c1 = fmul float %c0, %kr
  %cost = fmul float %c1, %sa
  ret float %cost
}

; Populate one 128B 2-wide SIMD LightSiblingPair from exact child LightBounds (precomputed once at build time)
define internal void @lb_fill_sibling_pair(ptr noalias writeonly captures(none) %pair, %struct.LightBounds %lb0, %struct.LightBounds %lb1, i32 %c0, i32 %c1) nounwind {
entry:
  ; Decode child 0 (guard phi <= 0 -> zeroed safe constants)
  %p0_raw = extractvalue %struct.LightBounds %lb0, 2
  %ok0 = fcmp ogt float %p0_raw, 0.0
  %b0 = extractvalue %struct.LightBounds %lb0, 0
  %mn0 = extractvalue %struct.Bounds3f %b0, 0
  %mx0 = extractvalue %struct.Bounds3f %b0, 1
  %sum0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mn0, %struct.Vec3f %mx0)
  %ctr0_r = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum0, float 0.5)
  %dif0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx0, %struct.Vec3f %mn0)
  %hlf0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dif0, float 0.5)
  %r2_0r = call float @pbrt_vec3_len_sq(%struct.Vec3f %hlf0)
  %r2_0p = call float @fmax_z(float %r2_0r, float 0.0)
  %rad0_r = call float @llvm.sqrt.f32(float %r2_0p)
  %w0_in = extractvalue %struct.LightBounds %lb0, 1
  %w0_r = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %w0_in)
  %co0_in = extractvalue %struct.LightBounds %lb0, 3
  %co0_r = call float @pbrt_clampf(float %co0_in, float -1.0, float 1.0)
  %co0_sq = fmul float %co0_r, %co0_r
  %so0_a = fsub float 1.0, %co0_sq
  %so0_r = call float @lml_safe_sqrtf(float %so0_a)
  %ce0_in = extractvalue %struct.LightBounds %lb0, 4
  %ce0_r = call float @pbrt_clampf(float %ce0_in, float -1.0, float 1.0)
  %ts0_i = extractvalue %struct.LightBounds %lb0, 5
  %ts0_b = icmp ne i32 %ts0_i, 0
  %ts0_r = select i1 %ts0_b, float 1.0, float 0.0

  %z3 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %uz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %ctr0 = select i1 %ok0, %struct.Vec3f %ctr0_r, %struct.Vec3f %z3
  %r2_0 = select i1 %ok0, float %r2_0p, float 0.0
  %rad0 = select i1 %ok0, float %rad0_r, float 0.0
  %w0 = select i1 %ok0, %struct.Vec3f %w0_r, %struct.Vec3f %uz
  %co0 = select i1 %ok0, float %co0_r, float 1.0
  %so0 = select i1 %ok0, float %so0_r, float 0.0
  %ce0 = select i1 %ok0, float %ce0_r, float 0.0
  %phi0 = select i1 %ok0, float %p0_raw, float 0.0
  %ts0 = select i1 %ok0, float %ts0_r, float 0.0

  ; Decode child 1 (guard phi <= 0 -> zeroed safe constants)
  %p1_raw = extractvalue %struct.LightBounds %lb1, 2
  %ok1 = fcmp ogt float %p1_raw, 0.0
  %b1 = extractvalue %struct.LightBounds %lb1, 0
  %mn1 = extractvalue %struct.Bounds3f %b1, 0
  %mx1 = extractvalue %struct.Bounds3f %b1, 1
  %sum1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mn1, %struct.Vec3f %mx1)
  %ctr1_r = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum1, float 0.5)
  %dif1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx1, %struct.Vec3f %mn1)
  %hlf1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dif1, float 0.5)
  %r2_1r = call float @pbrt_vec3_len_sq(%struct.Vec3f %hlf1)
  %r2_1p = call float @fmax_z(float %r2_1r, float 0.0)
  %rad1_r = call float @llvm.sqrt.f32(float %r2_1p)
  %w1_in = extractvalue %struct.LightBounds %lb1, 1
  %w1_r = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %w1_in)
  %co1_in = extractvalue %struct.LightBounds %lb1, 3
  %co1_r = call float @pbrt_clampf(float %co1_in, float -1.0, float 1.0)
  %co1_sq = fmul float %co1_r, %co1_r
  %so1_a = fsub float 1.0, %co1_sq
  %so1_r = call float @lml_safe_sqrtf(float %so1_a)
  %ce1_in = extractvalue %struct.LightBounds %lb1, 4
  %ce1_r = call float @pbrt_clampf(float %ce1_in, float -1.0, float 1.0)
  %ts1_i = extractvalue %struct.LightBounds %lb1, 5
  %ts1_b = icmp ne i32 %ts1_i, 0
  %ts1_r = select i1 %ts1_b, float 1.0, float 0.0

  %ctr1 = select i1 %ok1, %struct.Vec3f %ctr1_r, %struct.Vec3f %z3
  %r2_1 = select i1 %ok1, float %r2_1p, float 0.0
  %rad1 = select i1 %ok1, float %rad1_r, float 0.0
  %w1 = select i1 %ok1, %struct.Vec3f %w1_r, %struct.Vec3f %uz
  %co1 = select i1 %ok1, float %co1_r, float 1.0
  %so1 = select i1 %ok1, float %so1_r, float 0.0
  %ce1 = select i1 %ok1, float %ce1_r, float 0.0
  %phi1 = select i1 %ok1, float %p1_raw, float 0.0
  %ts1 = select i1 %ok1, float %ts1_r, float 0.0

  ; Pack into 2-wide <2 x float> fields
  %cx0 = extractvalue %struct.Vec3f %ctr0, 0
  %cy0 = extractvalue %struct.Vec3f %ctr0, 1
  %cz0 = extractvalue %struct.Vec3f %ctr0, 2
  %cx1 = extractvalue %struct.Vec3f %ctr1, 0
  %cy1 = extractvalue %struct.Vec3f %ctr1, 1
  %cz1 = extractvalue %struct.Vec3f %ctr1, 2
  %wx0 = extractvalue %struct.Vec3f %w0, 0
  %wy0 = extractvalue %struct.Vec3f %w0, 1
  %wz0 = extractvalue %struct.Vec3f %w0, 2
  %wx1 = extractvalue %struct.Vec3f %w1, 0
  %wy1 = extractvalue %struct.Vec3f %w1, 1
  %wz1 = extractvalue %struct.Vec3f %w1, 2

  %vcx0 = insertelement <2 x float> poison, float %cx0, i32 0
  %vcx = insertelement <2 x float> %vcx0, float %cx1, i32 1
  %vcy0 = insertelement <2 x float> poison, float %cy0, i32 0
  %vcy = insertelement <2 x float> %vcy0, float %cy1, i32 1
  %vcz0 = insertelement <2 x float> poison, float %cz0, i32 0
  %vcz = insertelement <2 x float> %vcz0, float %cz1, i32 1
  %vr20 = insertelement <2 x float> poison, float %r2_0, i32 0
  %vr2 = insertelement <2 x float> %vr20, float %r2_1, i32 1
  %vrd0 = insertelement <2 x float> poison, float %rad0, i32 0
  %vrd = insertelement <2 x float> %vrd0, float %rad1, i32 1
  %vwx0 = insertelement <2 x float> poison, float %wx0, i32 0
  %vwx = insertelement <2 x float> %vwx0, float %wx1, i32 1
  %vwy0 = insertelement <2 x float> poison, float %wy0, i32 0
  %vwy = insertelement <2 x float> %vwy0, float %wy1, i32 1
  %vwz0 = insertelement <2 x float> poison, float %wz0, i32 0
  %vwz = insertelement <2 x float> %vwz0, float %wz1, i32 1
  %vco0 = insertelement <2 x float> poison, float %co0, i32 0
  %vco = insertelement <2 x float> %vco0, float %co1, i32 1
  %vso0 = insertelement <2 x float> poison, float %so0, i32 0
  %vso = insertelement <2 x float> %vso0, float %so1, i32 1
  %vce0 = insertelement <2 x float> poison, float %ce0, i32 0
  %vce = insertelement <2 x float> %vce0, float %ce1, i32 1
  %vph0 = insertelement <2 x float> poison, float %phi0, i32 0
  %vph = insertelement <2 x float> %vph0, float %phi1, i32 1
  %vts0 = insertelement <2 x float> poison, float %ts0, i32 0
  %vts = insertelement <2 x float> %vts0, float %ts1, i32 1

  %f0 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 5
  %f6 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 6
  %f7 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 7
  %f8 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 8
  %f9 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 9
  %f10 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 10
  %f11 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 11
  %f12 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 12
  %f13 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 13
  %f14 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 14
  %f15 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 15

  store <2 x float> %vcx, ptr %f0, align 8
  store <2 x float> %vcy, ptr %f1, align 8
  store <2 x float> %vcz, ptr %f2, align 8
  store <2 x float> %vr2, ptr %f3, align 8
  store <2 x float> %vrd, ptr %f4, align 8
  store <2 x float> %vwx, ptr %f5, align 8
  store <2 x float> %vwy, ptr %f6, align 8
  store <2 x float> %vwz, ptr %f7, align 8
  store <2 x float> %vco, ptr %f8, align 8
  store <2 x float> %vso, ptr %f9, align 8
  store <2 x float> %vce, ptr %f10, align 8
  store <2 x float> %vph, ptr %f11, align 8
  store <2 x float> %vts, ptr %f12, align 8
  store i32 %c0, ptr %f13, align 4
  store i32 %c1, ptr %f14, align 4
  store [4 x i32] zeroinitializer, ptr %f15, align 4
  ret void
}

; Compute exact upstream LightBounds for one PbrtLight.
; Returns: 0 = infinite/unbounded, 1 = finite with phi > 0 (written to *out_lb), 2 = finite with phi <= 0.
define internal i32 @lbvh_compute_light_bounds(ptr readonly captures(none) %light, ptr readonly captures(none) %meshes, ptr noalias writeonly captures(none) %out_lb) nounwind {
entry:
  %f0 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 5
  %f6 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f7 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 7
  %f8 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 8
  %f9 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f11 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f15 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 15

  %kind = load i32, ptr %f0, align 4
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %scale = load float, ptr %f3, align 4
  %rmax = call float @lb_rgb_max(%struct.Vec3f %rgb)
  %ms0 = fmul float %rmax, %scale
  %max_spec = fmul float %ms0, 0x405AB6D760000000 ; * CIE_Y_integral (106.856895)

  switch i32 %kind, label %ret_zero [
    i32 0, label %k_point
    i32 1, label %k_spot
    i32 2, label %ret_inf
    i32 3, label %k_area
    i32 4, label %ret_inf
    i32 5, label %ret_inf
    i32 6, label %k_proj
    i32 7, label %k_gonio
    i32 8, label %ret_inf
  ]

ret_inf:
  ret i32 0

ret_zero:
  ret i32 2

k_point:
  %pos_p = load %struct.Vec3f, ptr %f4, align 4
  %phi_p = fmul float %max_spec, 0x402921FB60000000 ; 4*pi
  %bp0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %pos_p, 0
  %bp = insertvalue %struct.Bounds3f %bp0, %struct.Vec3f %pos_p, 1
  %wp = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  br label %emit_lb

k_spot:
  %pos_s = load %struct.Vec3f, ptr %f4, align 4
  %dir_s0 = load %struct.Vec3f, ptr %f5, align 4
  %ws = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %dir_s0)
  %ctot_r = load float, ptr %f6, align 4
  %cfal_r = load float, ptr %f7, align 4
  %ctot = call float @pbrt_clampf(float %ctot_r, float -1.0, float 1.0)
  %cfal = call float @pbrt_clampf(float %cfal_r, float -1.0, float 1.0)
  %phi_s = fmul float %max_spec, 0x402921FB60000000 ; 4*pi (exact v4 SpotLight::Bounds)
  %t_tot = call float @pbrt_safe_acosf(float %ctot)
  %t_fal = call float @pbrt_safe_acosf(float %cfal)
  %dt_s0 = fsub float %t_tot, %t_fal
  %dt_s = call float @fmax_z(float %dt_s0, float 0.0)
  %ce_s0 = call float @lml_cosf(float %dt_s)
  %ce_ge1 = fcmp oge float %ce_s0, 1.0
  %ce_s = select i1 %ce_ge1, float 0x3FEFF7CEE0000000, float %ce_s0 ; 0.999 slop for round-off & sharp cone
  %bs0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %pos_s, 0
  %bs = insertvalue %struct.Bounds3f %bs0, %struct.Vec3f %pos_s, 1
  br label %emit_lb

k_proj:
  %pos_pr = load %struct.Vec3f, ptr %f4, align 4
  %mfwd_pr = getelementptr inbounds %struct.Transform, ptr %f1, i64 0, i32 0
  %z1_pr = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %w_pr0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mfwd_pr, %struct.Vec3f %z1_pr)
  %w_pr = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %w_pr0)
  %thf = load float, ptr %f6, align 4
  %asp = load float, ptr %f7, align 4
  %asp_g1 = fcmp ogt float %asp, 1.0
  %asp_cl = call float @fmax_z(float %asp, float 0x3EB0C6F7A0000000) ; 1e-6
  %iasp = fdiv float 1.0, %asp_cl
  %bx_pr = select i1 %asp_g1, float %asp, float 1.0
  %by_pr = select i1 %asp_g1, float 1.0, float %iasp
  %tx_pr = fmul float %bx_pr, %thf
  %ty_pr = fmul float %by_pr, %thf
  %tx2 = fmul float %tx_pr, %tx_pr
  %ty2 = fmul float %ty_pr, %ty_pr
  %t12 = fadd float %tx2, %ty2
  %tlen2 = fadd float %t12, 1.0
  %tlen = call float @llvm.sqrt.f32(float %tlen2)
  %ctw_pr = fdiv float 1.0, %tlen
  %img_pr = load ptr, ptr %f11, align 8
  %has_ipr = icmp ne ptr %img_pr, null
  br i1 %has_ipr, label %proj_img, label %proj_fb
proj_img:
  %pr_wp = getelementptr inbounds %struct.PbrtImage, ptr %img_pr, i64 0, i32 0
  %pr_hp = getelementptr inbounds %struct.PbrtImage, ptr %img_pr, i64 0, i32 1
  %pr_w = load i32, ptr %pr_wp, align 4
  %pr_h = load i32, ptr %pr_hp, align 4
  %pr_wb = icmp sle i32 %pr_w, 0
  %pr_hb = icmp sle i32 %pr_h, 0
  %pr_bad = or i1 %pr_wb, %pr_hb
  br i1 %pr_bad, label %proj_fb, label %proj_yloop
proj_yloop:
  %py = phi i32 [ 0, %proj_img ], [ %py1, %proj_ynext ]
  %psum_y = phi double [ 0.0, %proj_img ], [ %psum_x, %proj_ynext ]
  %pyd = icmp sge i32 %py, %pr_h
  br i1 %pyd, label %proj_img_done, label %proj_xloop
proj_xloop:
  %px = phi i32 [ 0, %proj_yloop ], [ %px1, %proj_xloop ]
  %psum_x0 = phi double [ %psum_y, %proj_yloop ], [ %psum_x, %proj_xloop ]
  %pr_r = call float @lml_img_get_channel(ptr %img_pr, i32 %px, i32 %py, i32 0, i32 0)
  %pr_g = call float @lml_img_get_channel(ptr %img_pr, i32 %px, i32 %py, i32 1, i32 0)
  %pr_b = call float @lml_img_get_channel(ptr %img_pr, i32 %px, i32 %py, i32 2, i32 0)
  %pm0 = call float @fmax_z(float %pr_r, float 0.0)
  %pm1 = call float @fmax_z(float %pm0, float %pr_g)
  %pm2 = call float @fmax_z(float %pm1, float %pr_b)
  %pm2d = fpext float %pm2 to double
  %psum_x = fadd double %psum_x0, %pm2d
  %px1 = add nuw nsw i32 %px, 1
  %pxm = icmp slt i32 %px1, %pr_w
  br i1 %pxm, label %proj_xloop, label %proj_ynext
proj_ynext:
  %py1 = add nuw nsw i32 %py, 1
  br label %proj_yloop
proj_img_done:
  %pr_w64 = sext i32 %pr_w to i64
  %pr_h64 = sext i32 %pr_h to i64
  %pr_np = mul nsw i64 %pr_w64, %pr_h64
  %pr_npd = sitofp i64 %pr_np to double
  %pr_avg = fdiv double %psum_y, %pr_npd
  %pr_sc_d = fpext float %scale to double
  %pr_p0 = fmul double %pr_avg, %pr_sc_d
  %pr_p1 = fmul double %pr_p0, 0x405AB6D760000000
  %phi_pr_i = fptrunc double %pr_p1 to float
  br label %proj_done
proj_fb:
  %phi_pr_f = load float, ptr %f15, align 4
  br label %proj_done
proj_done:
  %phi_pr = phi float [ %phi_pr_i, %proj_img_done ], [ %phi_pr_f, %proj_fb ]
  %bpr0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %pos_pr, 0
  %bpr = insertvalue %struct.Bounds3f %bpr0, %struct.Vec3f %pos_pr, 1
  br label %emit_lb

k_gonio:
  %pos_gn = load %struct.Vec3f, ptr %f4, align 4
  %img_gn = load ptr, ptr %f11, align 8
  %has_ign = icmp ne ptr %img_gn, null
  br i1 %has_ign, label %gonio_img, label %gonio_fb
gonio_img:
  %gn_wp = getelementptr inbounds %struct.PbrtImage, ptr %img_gn, i64 0, i32 0
  %gn_hp = getelementptr inbounds %struct.PbrtImage, ptr %img_gn, i64 0, i32 1
  %gn_w = load i32, ptr %gn_wp, align 4
  %gn_h = load i32, ptr %gn_hp, align 4
  %gn_wb = icmp sle i32 %gn_w, 0
  %gn_hb = icmp sle i32 %gn_h, 0
  %gn_bad = or i1 %gn_wb, %gn_hb
  br i1 %gn_bad, label %gonio_fb, label %gonio_yloop
gonio_yloop:
  %gy = phi i32 [ 0, %gonio_img ], [ %gy1, %gonio_ynext ]
  %gsum_y = phi double [ 0.0, %gonio_img ], [ %gsum_x, %gonio_ynext ]
  %gyd = icmp sge i32 %gy, %gn_h
  br i1 %gyd, label %gonio_img_done, label %gonio_xloop
gonio_xloop:
  %gx = phi i32 [ 0, %gonio_yloop ], [ %gx1, %gonio_xloop ]
  %gsum_x0 = phi double [ %gsum_y, %gonio_yloop ], [ %gsum_x, %gonio_xloop ]
  %gv = call float @lml_img_get_channel(ptr %img_gn, i32 %gx, i32 %gy, i32 0, i32 0)
  %gvp = call float @fmax_z(float %gv, float 0.0)
  %gvpd = fpext float %gvp to double
  %gsum_x = fadd double %gsum_x0, %gvpd
  %gx1 = add nuw nsw i32 %gx, 1
  %gxm = icmp slt i32 %gx1, %gn_w
  br i1 %gxm, label %gonio_xloop, label %gonio_ynext
gonio_ynext:
  %gy1 = add nuw nsw i32 %gy, 1
  br label %gonio_yloop
gonio_img_done:
  %gn_w64 = sext i32 %gn_w to i64
  %gn_h64 = sext i32 %gn_h to i64
  %gn_np = mul nsw i64 %gn_w64, %gn_h64
  %gn_npd = sitofp i64 %gn_np to double
  %gn_avg = fdiv double %gsum_y, %gn_npd
  %gn_ms_d = fpext float %max_spec to double
  %gn_p0 = fmul double %gn_avg, %gn_ms_d
  %gn_p1 = fmul double %gn_p0, 0x402921FB60000000 ; 4*pi
  %phi_gn_i = fptrunc double %gn_p1 to float
  br label %gonio_done
gonio_fb:
  %phi_gn_f = fmul float %max_spec, 0x402921FB60000000
  br label %gonio_done
gonio_done:
  %phi_gn = phi float [ %phi_gn_i, %gonio_img_done ], [ %phi_gn_f, %gonio_fb ]
  %bgn0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %pos_gn, 0
  %bgn = insertvalue %struct.Bounds3f %bgn0, %struct.Vec3f %pos_gn, 1
  %wgn = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  br label %emit_lb

k_area:
  %sh_ptr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %sh = load ptr, ptr %sh_ptr, align 8
  %is_sh = icmp ne ptr %sh, null
  br i1 %is_sh, label %shape_lb, label %mesh_lb
shape_lb:
  ; A full cone conservatively includes every normal on clipped and curved emitters.
  %sb = call %struct.Bounds3f @pbrt_shape_bounds(ptr %sh)
  %sw = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %sa_sh = load float, ptr %f6, align 4
  %flux = fmul float %max_spec, %sa_sh
  %sp = fmul float %flux, 0x400921FB60000000
  %sts0 = load i32, ptr %f9, align 4
  %sts = and i32 %sts0, 1
  br label %emit_lb
mesh_lb:
  %mid_a = load i32, ptr %f8, align 4
  %mid_bad = icmp slt i32 %mid_a, 0
  %m_null = icmp eq ptr %meshes, null
  %ka_bad = or i1 %mid_bad, %m_null
  br i1 %ka_bad, label %ret_zero, label %ka_mesh
ka_mesh:
  %mid64_a = sext i32 %mid_a to i64
  %mesh_a = getelementptr inbounds %struct.PbrtTriMesh, ptr %meshes, i64 %mid64_a
  %nt_ap = getelementptr inbounds %struct.PbrtTriMesh, ptr %mesh_a, i64 0, i32 1
  %P_ap = getelementptr inbounds %struct.PbrtTriMesh, ptr %mesh_a, i64 0, i32 2
  %N_ap = getelementptr inbounds %struct.PbrtTriMesh, ptr %mesh_a, i64 0, i32 3
  %idx_ap = getelementptr inbounds %struct.PbrtTriMesh, ptr %mesh_a, i64 0, i32 5
  %rev_ap = getelementptr inbounds %struct.PbrtTriMesh, ptr %mesh_a, i64 0, i32 8
  %nt_a = load i32, ptr %nt_ap, align 4
  %P_a = load ptr, ptr %P_ap, align 8
  %N_a = load ptr, ptr %N_ap, align 8
  %idx_a = load ptr, ptr %idx_ap, align 8
  %rev_a_raw = load i32, ptr %rev_ap, align 4
  %rev_a_b = and i32 %rev_a_raw, 1
  %is_rev_a = icmp ne i32 %rev_a_b, 0
  %has_N_a = icmp ne ptr %N_a, null
  %nt_bad = icmp sle i32 %nt_a, 0
  %P_null = icmp eq ptr %P_a, null
  %idx_null = icmp eq ptr %idx_a, null
  %ma_b0 = or i1 %nt_bad, %P_null
  %ma_bad = or i1 %ma_b0, %idx_null
  br i1 %ma_bad, label %ret_zero, label %fa_init
fa_init:
  %be_a = call %struct.Bounds3f @pbrt_bounds3_empty()
  %z1_a = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %ce_a0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %z1_a, 0
  %cone_emp = insertvalue %struct.DirectionCone %ce_a0, float 0x7FF0000000000000, 1
  br label %fa_loop
fa_loop:
  %ti_a = phi i32 [ 0, %fa_init ], [ %ti_a1, %fa_next ]
  %ba = phi %struct.Bounds3f [ %be_a, %fa_init ], [ %ba3, %fa_next ]
  %ncone = phi %struct.DirectionCone [ %cone_emp, %fa_init ], [ %ncone_n, %fa_next ]
  %asum_a = phi float [ 0.0, %fa_init ], [ %asum_n, %fa_next ]
  %fad = icmp sge i32 %ti_a, %nt_a
  br i1 %fad, label %fa_done, label %fa_step
fa_step:
  %t64 = sext i32 %ti_a to i64
  %to0 = mul nsw i64 %t64, 3
  %to1 = add nsw i64 %to0, 1
  %to2 = add nsw i64 %to0, 2
  %i0p = getelementptr inbounds i32, ptr %idx_a, i64 %to0
  %i1p = getelementptr inbounds i32, ptr %idx_a, i64 %to1
  %i2p = getelementptr inbounds i32, ptr %idx_a, i64 %to2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @lb_load_v3(ptr %P_a, i32 %i0)
  %v1 = call %struct.Vec3f @lb_load_v3(ptr %P_a, i32 %i1)
  %v2 = call %struct.Vec3f @lb_load_v3(ptr %P_a, i32 %i2)
  %ba1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %ba, %struct.Vec3f %v0)
  %ba2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %ba1, %struct.Vec3f %v1)
  %ba3 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %ba2, %struct.Vec3f %v2)
  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v0)
  %e2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %v0)
  %cr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %e1, %struct.Vec3f %e2)
  %cr_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %cr)
  %cr_pos = fcmp ogt float %cr_l2, 0.0
  br i1 %cr_pos, label %fa_tri_ok, label %fa_next
fa_tri_ok:
  %cr_len = call float @llvm.sqrt.f32(float %cr_l2)
  %ta_v = fmul float 0.5, %cr_len
  %asum_t = fadd float %asum_a, %ta_v
  ; Fast short-circuit: once normal cone covers entire sphere (cosTheta <= -1.0), skip further cone unions!
  %nc_cos = extractvalue %struct.DirectionCone %ncone, 1
  %already_full = fcmp ole float %nc_cos, -1.0
  br i1 %already_full, label %fa_next, label %fa_cone
fa_cone:
  %inv_cl = fdiv float 1.0, %cr_len
  %gn0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %cr, float %inv_cl)
  %gn_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %gn0)
  %gn_base = select i1 %is_rev_a, %struct.Vec3f %gn_neg, %struct.Vec3f %gn0
  br i1 %has_N_a, label %fa_vn, label %fa_merge_cone
fa_vn:
  %vn0 = call %struct.Vec3f @lb_load_v3(ptr %N_a, i32 %i0)
  %vn1 = call %struct.Vec3f @lb_load_v3(ptr %N_a, i32 %i1)
  %vn2 = call %struct.Vec3f @lb_load_v3(ptr %N_a, i32 %i2)
  %vns0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vn0, %struct.Vec3f %vn1)
  %vns = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vns0, %struct.Vec3f %vn2)
  %vns_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %vns)
  %vns_ok = fcmp ogt float %vns_l2, 0.0
  %gn_ff = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %gn_base, %struct.Vec3f %vns)
  %gn_v = select i1 %vns_ok, %struct.Vec3f %gn_ff, %struct.Vec3f %gn_base
  br label %fa_merge_cone
fa_merge_cone:
  %gn_f = phi %struct.Vec3f [ %gn_base, %fa_cone ], [ %gn_v, %fa_vn ]
  %tc0 = insertvalue %struct.DirectionCone poison, %struct.Vec3f %gn_f, 0
  %tcone = insertvalue %struct.DirectionCone %tc0, float 1.0, 1
  %ncone_u = call %struct.DirectionCone @lb_dir_cone_union(%struct.DirectionCone %ncone, %struct.DirectionCone %tcone)
  br label %fa_next
fa_next:
  %ncone_n = phi %struct.DirectionCone [ %ncone, %fa_step ], [ %ncone, %fa_tri_ok ], [ %ncone_u, %fa_merge_cone ]
  %asum_n = phi float [ %asum_a, %fa_step ], [ %asum_t, %fa_tri_ok ], [ %asum_t, %fa_merge_cone ]
  %ti_a1 = add nuw nsw i32 %ti_a, 1
  br label %fa_loop
fa_done:
  %area_st = load float, ptr %f6, align 4
  %has_ast = fcmp ogt float %area_st, 0.0
  %area_a = select i1 %has_ast, float %area_st, float %asum_a
  %a_ok = fcmp ogt float %area_a, 0.0
  br i1 %a_ok, label %fa_finish, label %ret_zero
fa_finish:
  %nc_w0 = extractvalue %struct.DirectionCone %ncone, 0
  %nc_c0 = extractvalue %struct.DirectionCone %ncone, 1
  %nc_emp = fcmp oeq float %nc_c0, 0x7FF0000000000000
  %w_a = select i1 %nc_emp, %struct.Vec3f %z1_a, %struct.Vec3f %nc_w0
  %co_a = select i1 %nc_emp, float -1.0, float %nc_c0
  ; Exact v4 DiffuseAreaLight::Bounds(): phi = Lemit->MaxValue() * scale * area * Pi (no *2 for twoSided)
  %phi_a0 = fmul float %max_spec, %area_a
  %phi_a = fmul float %phi_a0, 0x400921FB60000000
  %ts_raw = load i32, ptr %f9, align 4
  %ts_a = and i32 %ts_raw, 1
  br label %emit_lb

emit_lb:
  %eb = phi %struct.Bounds3f [ %bp, %k_point ], [ %bs, %k_spot ], [ %bpr, %proj_done ], [ %bgn, %gonio_done ], [ %ba, %fa_finish ], [ %sb, %shape_lb ]
  %ew = phi %struct.Vec3f [ %wp, %k_point ], [ %ws, %k_spot ], [ %w_pr, %proj_done ], [ %wgn, %gonio_done ], [ %w_a, %fa_finish ], [ %sw, %shape_lb ]
  %ephi = phi float [ %phi_p, %k_point ], [ %phi_s, %k_spot ], [ %phi_pr, %proj_done ], [ %phi_gn, %gonio_done ], [ %phi_a, %fa_finish ], [ %sp, %shape_lb ]
  %eco = phi float [ -1.0, %k_point ], [ %cfal, %k_spot ], [ 1.0, %proj_done ], [ -1.0, %gonio_done ], [ %co_a, %fa_finish ], [ -1.0, %shape_lb ]
  %ece = phi float [ 0.0, %k_point ], [ %ce_s, %k_spot ], [ %ctw_pr, %proj_done ], [ 0.0, %gonio_done ], [ 0.0, %fa_finish ], [ 0.0, %shape_lb ]
  %ets = phi i32 [ 0, %k_point ], [ 0, %k_spot ], [ 0, %proj_done ], [ 0, %gonio_done ], [ %ts_a, %fa_finish ], [ %sts, %shape_lb ]
  %phi_pos = fcmp ogt float %ephi, 0.0
  br i1 %phi_pos, label %store_lb, label %ret_zero
store_lb:
  %lb0 = insertvalue %struct.LightBounds poison, %struct.Bounds3f %eb, 0
  %lb1 = insertvalue %struct.LightBounds %lb0, %struct.Vec3f %ew, 1
  %lb2 = insertvalue %struct.LightBounds %lb1, float %ephi, 2
  %lb3 = insertvalue %struct.LightBounds %lb2, float %eco, 3
  %lb4 = insertvalue %struct.LightBounds %lb3, float %ece, 4
  %lb5 = insertvalue %struct.LightBounds %lb4, i32 %ets, 5
  store %struct.LightBounds %lb5, ptr %out_lb, align 4
  ret i32 1
}

; Recursive 12-bucket modified-SAH LightBVH builder producing precomputed LightSiblingPair[].
; Returns: < 0 => leaf (~light_idx), >= 0 => interior pair index in pairs[].
define internal i32 @lbvh_build_rec(ptr %prims, i32 %s, i32 %e, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 %trail, i32 %depth, ptr %out_lb) nounwind {
entry:
  %buckets = alloca [12 x %struct.LightBounds], align 4
  %suffix = alloca [11 x %struct.LightBounds], align 4
  %c0_lb_a = alloca %struct.LightBounds, align 4
  %c1_lb_a = alloca %struct.LightBounds, align 4

  %cnt = sub i32 %e, %s
  %is_leaf = icmp sle i32 %cnt, 1
  br i1 %is_leaf, label %leaf, label %interior

leaf:
  %s64 = sext i32 %s to i64
  %pp = getelementptr inbounds %struct.LBPrim, ptr %prims, i64 %s64
  %lidx_p = getelementptr inbounds %struct.LBPrim, ptr %pp, i64 0, i32 0
  %lb_p = getelementptr inbounds %struct.LBPrim, ptr %pp, i64 0, i32 1
  %lidx = load i32, ptr %lidx_p, align 4
  %lb = load %struct.LightBounds, ptr %lb_p, align 4
  store %struct.LightBounds %lb, ptr %out_lb, align 4
  %li64 = sext i32 %lidx to i64
  %tp = getelementptr inbounds i64, ptr %trails, i64 %li64
  %dp = getelementptr inbounds i32, ptr %depths, i64 %li64
  store i64 %trail, ptr %tp, align 8
  store i32 %depth, ptr %dp, align 4
  %leaf_ref = xor i32 %lidx, -1
  ret i32 %leaf_ref

interior:
  %be = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %bloop
bloop:
  %bi = phi i32 [ %s, %interior ], [ %bi1, %bloop ]
  %box = phi %struct.Bounds3f [ %be, %interior ], [ %box1, %bloop ]
  %cbox = phi %struct.Bounds3f [ %be, %interior ], [ %cbox1, %bloop ]
  %bi64 = sext i32 %bi to i64
  %bp = getelementptr inbounds %struct.LBPrim, ptr %prims, i64 %bi64
  %bbp = getelementptr inbounds %struct.LBPrim, ptr %bp, i64 0, i32 1, i32 0
  %bb = load %struct.Bounds3f, ptr %bbp, align 4
  %bc = call %struct.Vec3f @lb_centroid(%struct.Bounds3f %bb)
  %box1 = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %box, %struct.Bounds3f %bb)
  %cbox1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %cbox, %struct.Vec3f %bc)
  %bi1 = add i32 %bi, 1
  %bmore = icmp slt i32 %bi1, %e
  br i1 %bmore, label %bloop, label %split

split:
  ; Guard 64-bit trail width: force balanced split once depth >= 30 (max depth <= 61 < 64)
  %force_bal = icmp sge i32 %depth, 30
  br i1 %force_bal, label %eq_split, label %sah_init

eq_split:
  %hcnt = ashr i32 %cnt, 1
  %mid_eq = add i32 %s, %hcnt
  br label %do_children

sah_init:
  %cmin_v = extractvalue %struct.Bounds3f %cbox1, 0
  %cmax_v = extractvalue %struct.Bounds3f %cbox1, 1
  %lbe = call %struct.LightBounds @lb_empty()
  br label %dim_loop

dim_loop:
  %dim = phi i32 [ 0, %sah_init ], [ %dim1, %dim_next ]
  %min_cost = phi float [ 0x7FF0000000000000, %sah_init ], [ %mc_n, %dim_next ]
  %min_bkt = phi i32 [ -1, %sah_init ], [ %mb_n, %dim_next ]
  %min_dim = phi i32 [ -1, %sah_init ], [ %md_n, %dim_next ]
  %d_done = icmp sge i32 %dim, 3
  br i1 %d_done, label %sah_done, label %dim_chk

dim_chk:
  %clo = call float @lb_axis(%struct.Vec3f %cmin_v, i32 %dim)
  %chi = call float @lb_axis(%struct.Vec3f %cmax_v, i32 %dim)
  %cext = fsub float %chi, %clo
  %d_deg = fcmp ule float %cext, 0.0
  br i1 %d_deg, label %dim_next, label %bkt_clr

bkt_clr:
  %ci_c = phi i32 [ 0, %dim_chk ], [ %ci_c1, %bkt_clr ]
  %ci_c64 = zext i32 %ci_c to i64
  %bcp = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i64 0, i64 %ci_c64
  store %struct.LightBounds %lbe, ptr %bcp, align 4
  %ci_c1 = add nuw nsw i32 %ci_c, 1
  %cmore = icmp slt i32 %ci_c1, 12
  br i1 %cmore, label %bkt_clr, label %bkt_fill_init

bkt_fill_init:
  %inv_cext = fdiv float 12.0, %cext
  br label %bkt_fill

bkt_fill:
  %fi = phi i32 [ %s, %bkt_fill_init ], [ %fi1, %bkt_fill ]
  %fi64 = sext i32 %fi to i64
  %fp = getelementptr inbounds %struct.LBPrim, ptr %prims, i64 %fi64
  %flb_p = getelementptr inbounds %struct.LBPrim, ptr %fp, i64 0, i32 1
  %flb = load %struct.LightBounds, ptr %flb_p, align 4
  %fbb = extractvalue %struct.LightBounds %flb, 0
  %fc = call %struct.Vec3f @lb_centroid(%struct.Bounds3f %fbb)
  %fcv = call float @lb_axis(%struct.Vec3f %fc, i32 %dim)
  %frel = fsub float %fcv, %clo
  %fpos = fmul float %frel, %inv_cext
  %fb = call i32 @safe_fptosi_clamped(float %fpos, i32 11)
  %fb64 = sext i32 %fb to i64
  %bfp = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i64 0, i64 %fb64
  %bcur = load %struct.LightBounds, ptr %bfp, align 4
  %bnew = call %struct.LightBounds @lb_union(%struct.LightBounds %bcur, %struct.LightBounds %flb)
  store %struct.LightBounds %bnew, ptr %bfp, align 4
  %fi1 = add i32 %fi, 1
  %fmore = icmp slt i32 %fi1, %e
  br i1 %fmore, label %bkt_fill, label %suf_init

suf_init:
  %b11p = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i64 0, i64 11
  %b11 = load %struct.LightBounds, ptr %b11p, align 4
  %s10p = getelementptr inbounds [11 x %struct.LightBounds], ptr %suffix, i64 0, i64 10
  store %struct.LightBounds %b11, ptr %s10p, align 4
  br label %suf_loop

suf_loop:
  %sj = phi i32 [ 9, %suf_init ], [ %sj1, %suf_loop ]
  %sacc = phi %struct.LightBounds [ %b11, %suf_init ], [ %sacc1, %suf_loop ]
  %sj_p1 = add nuw nsw i32 %sj, 1
  %sj_p1_64 = zext i32 %sj_p1 to i64
  %sbp = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i64 0, i64 %sj_p1_64
  %sbv = load %struct.LightBounds, ptr %sbp, align 4
  %sacc1 = call %struct.LightBounds @lb_union(%struct.LightBounds %sacc, %struct.LightBounds %sbv)
  %sj64 = zext i32 %sj to i64
  %ssp = getelementptr inbounds [11 x %struct.LightBounds], ptr %suffix, i64 0, i64 %sj64
  store %struct.LightBounds %sacc1, ptr %ssp, align 4
  %sj1 = sub nsw i32 %sj, 1
  %smore = icmp sge i32 %sj1, 0
  br i1 %smore, label %suf_loop, label %eval_loop

eval_loop:
  %ej = phi i32 [ 0, %suf_loop ], [ %ej1, %eval_loop ]
  %pacc = phi %struct.LightBounds [ %lbe, %suf_loop ], [ %pacc1, %eval_loop ]
  %mc_e = phi float [ %min_cost, %suf_loop ], [ %mc_e1, %eval_loop ]
  %mb_e = phi i32 [ %min_bkt, %suf_loop ], [ %mb_e1, %eval_loop ]
  %md_e = phi i32 [ %min_dim, %suf_loop ], [ %md_e1, %eval_loop ]
  %ej64 = zext i32 %ej to i64
  %ebp = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i64 0, i64 %ej64
  %ebv = load %struct.LightBounds, ptr %ebp, align 4
  %pacc1 = call %struct.LightBounds @lb_union(%struct.LightBounds %pacc, %struct.LightBounds %ebv)
  %esp = getelementptr inbounds [11 x %struct.LightBounds], ptr %suffix, i64 0, i64 %ej64
  %esv = load %struct.LightBounds, ptr %esp, align 4
  %cl_e = call float @lb_eval_cost(%struct.LightBounds %pacc1, %struct.Bounds3f %box1, i32 %dim)
  %cr_e = call float @lb_eval_cost(%struct.LightBounds %esv, %struct.Bounds3f %box1, i32 %dim)
  %ctot_e = fadd float %cl_e, %cr_e
  %c_pos = fcmp ogt float %ctot_e, 0.0
  %c_lt = fcmp olt float %ctot_e, %mc_e
  %c_bet = and i1 %c_pos, %c_lt
  %mc_e1 = select i1 %c_bet, float %ctot_e, float %mc_e
  %mb_e1 = select i1 %c_bet, i32 %ej, i32 %mb_e
  %md_e1 = select i1 %c_bet, i32 %dim, i32 %md_e
  %ej1 = add nuw nsw i32 %ej, 1
  %emore = icmp slt i32 %ej1, 11
  br i1 %emore, label %eval_loop, label %dim_next

dim_next:
  %mc_n = phi float [ %min_cost, %dim_chk ], [ %mc_e1, %eval_loop ]
  %mb_n = phi i32 [ %min_bkt, %dim_chk ], [ %mb_e1, %eval_loop ]
  %md_n = phi i32 [ %min_dim, %dim_chk ], [ %md_e1, %eval_loop ]
  %dim1 = add nuw nsw i32 %dim, 1
  br label %dim_loop

sah_done:
  %no_split = icmp slt i32 %min_dim, 0
  br i1 %no_split, label %eq_split, label %part_init

part_init:
  %plo = call float @lb_axis(%struct.Vec3f %cmin_v, i32 %min_dim)
  %phi_v = call float @lb_axis(%struct.Vec3f %cmax_v, i32 %min_dim)
  %pext = fsub float %phi_v, %plo
  %pinv = fdiv float 12.0, %pext
  br label %part_loop

part_loop:
  %pi = phi i32 [ %s, %part_init ], [ %pi1, %part_next ]
  %mi = phi i32 [ %s, %part_init ], [ %mi_n, %part_next ]
  %pd = icmp sge i32 %pi, %e
  br i1 %pd, label %part_done, label %part_body
part_body:
  %pi64 = sext i32 %pi to i64
  %pp_i = getelementptr inbounds %struct.LBPrim, ptr %prims, i64 %pi64
  %pbb_p = getelementptr inbounds %struct.LBPrim, ptr %pp_i, i64 0, i32 1, i32 0
  %pbb = load %struct.Bounds3f, ptr %pbb_p, align 4
  %pc_v = call %struct.Vec3f @lb_centroid(%struct.Bounds3f %pbb)
  %cv = call float @lb_axis(%struct.Vec3f %pc_v, i32 %min_dim)
  %prel = fsub float %cv, %plo
  %ppos = fmul float %prel, %pinv
  %pb_i = call i32 @safe_fptosi_clamped(float %ppos, i32 11)
  %go_l = icmp sle i32 %pb_i, %min_bkt
  br i1 %go_l, label %pswap, label %part_next
pswap:
  %mi64 = sext i32 %mi to i64
  %pm = getelementptr inbounds %struct.LBPrim, ptr %prims, i64 %mi64
  %v1 = load %struct.LBPrim, ptr %pp_i, align 4
  %v2 = load %struct.LBPrim, ptr %pm, align 4
  store %struct.LBPrim %v2, ptr %pp_i, align 4
  store %struct.LBPrim %v1, ptr %pm, align 4
  %mi1 = add i32 %mi, 1
  br label %part_next
part_next:
  %mi_n = phi i32 [ %mi, %part_body ], [ %mi1, %pswap ]
  %pi1 = add i32 %pi, 1
  br label %part_loop
part_done:
  %bl = icmp eq i32 %mi, %s
  %br_c = icmp eq i32 %mi, %e
  %bad = or i1 %bl, %br_c
  %hcnt2 = ashr i32 %cnt, 1
  %hm = add i32 %s, %hcnt2
  %mid_sp = select i1 %bad, i32 %hm, i32 %mi
  br label %do_children

do_children:
  %mid_f = phi i32 [ %mid_eq, %eq_split ], [ %mid_sp, %part_done ]
  %my = load i32, ptr %pcnt, align 4
  %my1 = add i32 %my, 1
  store i32 %my1, ptr %pcnt, align 4
  %d1 = add i32 %depth, 1
  %d64 = zext i32 %depth to i64
  %bit_r = shl i64 1, %d64
  %trail_r = or i64 %trail, %bit_r
  %c0_ref = call i32 @lbvh_build_rec(ptr %prims, i32 %s, i32 %mid_f, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 %trail, i32 %d1, ptr %c0_lb_a)
  %c1_ref = call i32 @lbvh_build_rec(ptr %prims, i32 %mid_f, i32 %e, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 %trail_r, i32 %d1, ptr %c1_lb_a)
  %c0_lb = load %struct.LightBounds, ptr %c0_lb_a, align 4
  %c1_lb = load %struct.LightBounds, ptr %c1_lb_a, align 4
  %my64 = sext i32 %my to i64
  %pair_p = getelementptr inbounds %struct.LightSiblingPair, ptr %pairs, i64 %my64
  call void @lb_fill_sibling_pair(ptr %pair_p, %struct.LightBounds %c0_lb, %struct.LightBounds %c1_lb, i32 %c0_ref, i32 %c1_ref)
  %merged_lb = call %struct.LightBounds @lb_union(%struct.LightBounds %c0_lb, %struct.LightBounds %c1_lb)
  store %struct.LightBounds %merged_lb, ptr %out_lb, align 4
  ret i32 %my
}

; 2-wide SIMD exact upstream pbrt-v4 LightBounds::Importance evaluated simultaneously for both siblings.
; Shared identically by pbrt_light_sampler_sample and pbrt_light_sampler_pmf!
; Computes: bounds distance clamp max(d^2, half_diag), BoundSubtendedDirections (with inside-sphere fallback),
; directional emission cone cos(max(0, theta_w - theta_o - theta_b)) tested against cosTheta_e,
; twoSided handling, and receiving surface normal cos(max(0, theta_i - theta_b)) when |n| > 0.
define internal <2 x float> @lbvh_pair_imp2(ptr readonly captures(none) %pair, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n) nounwind memory(read) alwaysinline {
entry:
  ; Cache Line 0: cx, cy, cz, rad2, radius, wx, wy, wz
  %p0 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 0
  %p1 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 1
  %p2 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 2
  %p3 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 3
  %p4 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 4
  %p5 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 5
  %p6 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 6
  %p7 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 7
  %cx = load <2 x float>, ptr %p0, align 8
  %cy = load <2 x float>, ptr %p1, align 8
  %cz = load <2 x float>, ptr %p2, align 8
  %rad2 = load <2 x float>, ptr %p3, align 8
  %radius = load <2 x float>, ptr %p4, align 8
  %wx = load <2 x float>, ptr %p5, align 8
  %wy = load <2 x float>, ptr %p6, align 8
  %wz = load <2 x float>, ptr %p7, align 8

  ; dx = p - c, d2 = |p - c|^2
  %dx = fsub contract nsz <2 x float> %px2, %cx
  %dy = fsub contract nsz <2 x float> %py2, %cy
  %dz = fsub contract nsz <2 x float> %pz2, %cz
  %dx2 = fmul contract nsz <2 x float> %dx, %dx
  %dxy2 = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %dy, <2 x float> %dy, <2 x float> %dx2)
  %d2 = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %dz, <2 x float> %dz, <2 x float> %dxy2)

  ; Preserve the zero-distance guard without clamping finite distances.
  %d2_pos = fcmp ogt <2 x float> %d2, zeroinitializer
  %d2_safe = select <2 x i1> %d2_pos, <2 x float> %d2, <2 x float> <float 1.0, float 1.0>
  %dist = call <2 x float> @llvm.sqrt.v2f32(<2 x float> %d2_safe)
  %r1 = fdiv <2 x float> <float 1.0, float 1.0>, %dist
  %inv = select <2 x i1> %d2_pos, <2 x float> %r1, <2 x float> zeroinitializer

  ; wi = Normalize(p - pc)
  %wix = fmul contract nsz <2 x float> %dx, %inv
  %wiy = fmul contract nsz <2 x float> %dy, %inv
  %wiz = fmul contract nsz <2 x float> %dz, %inv

  ; Cache Line 1: cos_o, sin_o, cos_e, phi, two_sided
  %p8 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 8
  %p9 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 9
  %p10 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 10
  %p11 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 11
  %p12 = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 12
  %cos_o = load <2 x float>, ptr %p8, align 8
  %sin_o = load <2 x float>, ptr %p9, align 8
  %cos_e = load <2 x float>, ptr %p10, align 8
  %phi = load <2 x float>, ptr %p11, align 8
  %two_s = load <2 x float>, ptr %p12, align 8

  ; cosTheta_w = Dot(w, wi); if (twoSided) cosTheta_w = |cosTheta_w|; clamp [-1, 1]
  %cw0 = fmul contract nsz <2 x float> %wx, %wix
  %cw1 = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %wy, <2 x float> %wiy, <2 x float> %cw0)
  %cw_raw = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %wz, <2 x float> %wiz, <2 x float> %cw1)
  %acw = call <2 x float> @llvm.fabs.v2f32(<2 x float> %cw_raw)
  %is_ts = fcmp ogt <2 x float> %two_s, zeroinitializer
  %cw_ts = select <2 x i1> %is_ts, <2 x float> %acw, <2 x float> %cw_raw
  %cw_c0 = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %cw_ts, <2 x float> <float -1.0, float -1.0>)
  %cw = call <2 x float> @llvm.minnum.v2f32(<2 x float> %cw_c0, <2 x float> <float 1.0, float 1.0>)

  ; Compute sinTheta_w and cosTheta_b in a SINGLE 4-wide vsqrtps!
  %inv2 = fmul contract nsz <2 x float> %inv, %inv
  %r2inv2 = fmul contract nsz <2 x float> %rad2, %inv2
  %sin2_b = call <2 x float> @llvm.minnum.v2f32(<2 x float> %r2inv2, <2 x float> <float 1.0, float 1.0>)
  %cb2 = fsub contract nsz <2 x float> <float 1.0, float 1.0>, %sin2_b
  %cw2 = fmul contract nsz <2 x float> %cw, %cw
  %sw2 = fsub contract nsz <2 x float> <float 1.0, float 1.0>, %cw2
  %sq4_0 = shufflevector <2 x float> %sw2, <2 x float> %cb2, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %sq4_p = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %sq4_0, <4 x float> zeroinitializer)
  %rt4 = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %sq4_p)
  %sw = shufflevector <4 x float> %rt4, <4 x float> poison, <2 x i32> <i32 0, i32 1>
  %cb_out = shufflevector <4 x float> %rt4, <4 x float> poison, <2 x i32> <i32 2, i32 3>

  ; BoundSubtendedDirections: if d2 < rad2 => EntireSphere (cb = -1, sb = 0), else sb = min(1, radius * inv)
  %in_sph = fcmp olt <2 x float> %d2, %rad2
  %sb_raw = fmul contract nsz <2 x float> %radius, %inv
  %sb_out = call <2 x float> @llvm.minnum.v2f32(<2 x float> %sb_raw, <2 x float> <float 1.0, float 1.0>)
  %cb = select <2 x i1> %in_sph, <2 x float> <float -1.0, float -1.0>, <2 x float> %cb_out
  %sb = select <2 x i1> %in_sph, <2 x float> zeroinitializer, <2 x float> %sb_out

  ; theta_x = max(0, theta_w - theta_o)
  %gt_o = fcmp ogt <2 x float> %cw, %cos_o
  %cxc0 = fmul contract nsz <2 x float> %cw, %cos_o
  %cx_sub = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %sw, <2 x float> %sin_o, <2 x float> %cxc0)
  %sxc0 = fmul contract nsz <2 x float> %sw, %cos_o
  %sxc1 = fmul contract nsz <2 x float> %cw, %sin_o
  %sx_sub = fsub contract nsz <2 x float> %sxc0, %sxc1
  %cos_x = select <2 x i1> %gt_o, <2 x float> <float 1.0, float 1.0>, <2 x float> %cx_sub
  %sin_x = select <2 x i1> %gt_o, <2 x float> zeroinitializer, <2 x float> %sx_sub

  ; theta' = max(0, theta_x - theta_b)
  %gt_b = fcmp ogt <2 x float> %cos_x, %cb
  %cpc0 = fmul contract nsz <2 x float> %cos_x, %cb
  %cp_sub = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %sin_x, <2 x float> %sb, <2 x float> %cpc0)
  %cp = select <2 x i1> %gt_b, <2 x float> <float 1.0, float 1.0>, <2 x float> %cp_sub

  ; Account for cos(max(0, theta_i - theta_b)) at surfaces (|n| > 0)
  br i1 %has_n, label %do_norm, label %after_norm
do_norm:
  %ci0 = fmul contract nsz <2 x float> %wix, %nx2
  %ci1 = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %wiy, <2 x float> %ny2, <2 x float> %ci0)
  %ci_raw = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %wiz, <2 x float> %nz2, <2 x float> %ci1)
  %ci_abs = call <2 x float> @llvm.fabs.v2f32(<2 x float> %ci_raw)
  %ci = call <2 x float> @llvm.minnum.v2f32(<2 x float> %ci_abs, <2 x float> <float 1.0, float 1.0>)
  %ci2 = fmul contract nsz <2 x float> %ci, %ci
  %si2 = fsub contract nsz <2 x float> <float 1.0, float 1.0>, %ci2
  %si2_p = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %si2, <2 x float> zeroinitializer)
  %si = call <2 x float> @llvm.sqrt.v2f32(<2 x float> %si2_p)
  %gt_i = fcmp ogt <2 x float> %ci, %cb
  %cic0 = fmul contract nsz <2 x float> %ci, %cb
  %cpi_sub = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %si, <2 x float> %sb, <2 x float> %cic0)
  %cpi_n = select <2 x i1> %gt_i, <2 x float> <float 1.0, float 1.0>, <2 x float> %cpi_sub
  br label %after_norm

after_norm:
  %cpi = phi <2 x float> [ <float 1.0, float 1.0>, %entry ], [ %cpi_n, %do_norm ]
  %ok_phi = fcmp ogt <2 x float> %phi, zeroinitializer
  %ok_ce = fcmp ogt <2 x float> %cp, %cos_e
  %ok_cp = fcmp ogt <2 x float> %cp, zeroinitializer
  %ok01 = and <2 x i1> %ok_phi, %ok_ce
  %ok = and <2 x i1> %ok01, %ok_cp
  %num0 = fmul contract nsz <2 x float> %phi, %cp
  %num1 = fmul contract nsz <2 x float> %num0, %cpi
  %num = select <2 x i1> %ok, <2 x float> %num1, <2 x float> zeroinitializer
  ; Exact upstream d2 clamp: max(d2, Length(Diagonal()) / 2) with 1e-12 zero-distance guard
  %den0 = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %d2, <2 x float> %radius)
  %den = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %den0, <2 x float> <float 0x3D71979980000000, float 0x3D71979980000000>)
  %imp0 = fdiv contract nsz <2 x float> %num, %den
  %imp_pos = fcmp ogt <2 x float> %imp0, zeroinitializer
  %imp = select <2 x i1> %imp_pos, <2 x float> %imp0, <2 x float> zeroinitializer
  ret <2 x float> %imp
}

define dso_local void @pbrt_light_sampler_init(ptr %ls, i32 %kind, ptr %lights, i32 %n_lights, ptr %meshes) nounwind {
entry:
  %pcnt = alloca i32, align 4
  %tmp_lb = alloca %struct.LightBounds, align 4
  %root_lb = alloca %struct.LightBounds, align 4

  %f0 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 10

  store i32 %kind, ptr %f0, align 4
  store i32 %n_lights, ptr %f1, align 4
  store ptr %lights, ptr %f2, align 8
  store ptr null, ptr %f4, align 8
  store i32 0, ptr %f5, align 4
  store ptr null, ptr %f6, align 8
  store i32 0, ptr %f7, align 4
  store ptr null, ptr %f8, align 8
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8

  %empty = icmp sle i32 %n_lights, 0
  br i1 %empty, label %done, label %init_pow

init_pow:
  ; Build power distribution (used by Power sampler, and fallback)
  %n64 = sext i32 %n_lights to i64
  %pb = shl i64 %n64, 2
  %pows = call ptr @pbrt_alloc_dense(i64 %pb)
  %pows_n = icmp eq ptr %pows, null
  br i1 %pows_n, label %pow_oom, label %ploop
pow_oom:
  store i32 0, ptr %f0, align 4
  br label %done
ploop:
  %pi = phi i32 [ 0, %init_pow ], [ %pi1, %pstep ]
  %pdone = icmp sge i32 %pi, %n_lights
  br i1 %pdone, label %pbuild, label %pstep
pstep:
  %pi64 = sext i32 %pi to i64
  %lp = getelementptr %struct.PbrtLight, ptr %lights, i64 %pi64
  %lpp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 15
  %pw0 = load float, ptr %lpp, align 4
  %pw = call float @llvm.maxnum.f32(float %pw0, float 0x3F1A36E2E0000000)
  %dp = getelementptr float, ptr %pows, i64 %pi64
  store float %pw, ptr %dp, align 4
  %pi1 = add i32 %pi, 1
  br label %ploop
pbuild:
  %ok_p = call i32 @pbrt_pc1d_init(ptr %f3, ptr %pows, i32 %n_lights, float 0.0, float 1.0)
  call void @lml_free(ptr %pows)
  %ok_p_bad = icmp eq i32 %ok_p, 0
  br i1 %ok_p_bad, label %pow_oom, label %chk_bvh

chk_bvh:
  %is_bvh = icmp eq i32 %kind, 2
  br i1 %is_bvh, label %init_bvh, label %done

init_bvh:
  %pb64 = shl i64 %n64, 3 ; i64 trails per light
  %inf_arr = call ptr @pbrt_alloc_dense(i64 %pb)
  %trails = call ptr @pbrt_alloc_dense(i64 %pb64)
  %depths = call ptr @pbrt_alloc_dense(i64 %pb)
  %is_inf = call ptr @pbrt_alloc_dense(i64 %pb)
  %lbp_sz_p = getelementptr %struct.LBPrim, ptr null, i64 1
  %lbp_sz = ptrtoint ptr %lbp_sz_p to i64
  %lpb = mul i64 %n64, %lbp_sz
  %lbprims = call ptr @pbrt_alloc_dense(i64 %lpb)
  %ia_n = icmp eq ptr %inf_arr, null
  %tr_n = icmp eq ptr %trails, null
  %dp_n = icmp eq ptr %depths, null
  %ii_n = icmp eq ptr %is_inf, null
  %lp_n = icmp eq ptr %lbprims, null
  %bn01 = or i1 %ia_n, %tr_n
  %bn23 = or i1 %dp_n, %ii_n
  %bn03 = or i1 %bn01, %bn23
  %bvh_oom = or i1 %bn03, %lp_n
  br i1 %bvh_oom, label %fail_bvh_alloc, label %bvh_store_ptrs

fail_bvh_alloc:
  call void @lml_free(ptr %inf_arr)
  call void @lml_free(ptr %trails)
  call void @lml_free(ptr %depths)
  call void @lml_free(ptr %is_inf)
  call void @lml_free(ptr %lbprims)
  store i32 0, ptr %f0, align 4
  br label %done

bvh_store_ptrs:
  store ptr %inf_arr, ptr %f6, align 8
  store ptr %trails, ptr %f8, align 8
  store ptr %depths, ptr %f9, align 8
  store ptr %is_inf, ptr %f10, align 8
  br label %cat_loop

cat_loop:
  %ci = phi i32 [ 0, %bvh_store_ptrs ], [ %ci1, %cat_next ]
  %n_inf = phi i32 [ 0, %bvh_store_ptrs ], [ %n_inf_n, %cat_next ]
  %n_fin = phi i32 [ 0, %bvh_store_ptrs ], [ %n_fin_n, %cat_next ]
  %cd = icmp sge i32 %ci, %n_lights
  br i1 %cd, label %cat_done, label %cat_body

cat_body:
  %ci64 = sext i32 %ci to i64
  %clp = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %ci64
  %cat = call i32 @lbvh_compute_light_bounds(ptr %clp, ptr %meshes, ptr %tmp_lb)
  switch i32 %cat, label %add_zero [
    i32 0, label %add_inf
    i32 1, label %add_fin
  ]

add_inf:
  %ni64 = sext i32 %n_inf to i64
  %iap = getelementptr inbounds i32, ptr %inf_arr, i64 %ni64
  store i32 %ci, ptr %iap, align 4
  %ifp = getelementptr inbounds i32, ptr %is_inf, i64 %ci64
  store i32 1, ptr %ifp, align 4
  %n_inf1 = add i32 %n_inf, 1
  br label %cat_next

add_zero:
  %izp = getelementptr inbounds i32, ptr %is_inf, i64 %ci64
  store i32 2, ptr %izp, align 4
  %dzp = getelementptr inbounds i32, ptr %depths, i64 %ci64
  store i32 -1, ptr %dzp, align 4
  br label %cat_next

add_fin:
  %nf64 = sext i32 %n_fin to i64
  %dst_p = getelementptr inbounds %struct.LBPrim, ptr %lbprims, i64 %nf64
  %d0 = getelementptr inbounds %struct.LBPrim, ptr %dst_p, i64 0, i32 0
  %d1 = getelementptr inbounds %struct.LBPrim, ptr %dst_p, i64 0, i32 1
  %lb_v = load %struct.LightBounds, ptr %tmp_lb, align 4
  store i32 %ci, ptr %d0, align 4
  store %struct.LightBounds %lb_v, ptr %d1, align 4
  %ifp_f = getelementptr inbounds i32, ptr %is_inf, i64 %ci64
  store i32 0, ptr %ifp_f, align 4
  %n_fin1 = add i32 %n_fin, 1
  br label %cat_next

cat_next:
  %n_inf_n = phi i32 [ %n_inf1, %add_inf ], [ %n_inf, %add_zero ], [ %n_inf, %add_fin ]
  %n_fin_n = phi i32 [ %n_fin, %add_inf ], [ %n_fin, %add_zero ], [ %n_fin1, %add_fin ]
  %ci1 = add i32 %ci, 1
  br label %cat_loop

cat_done:
  store i32 %n_inf, ptr %f7, align 4
  %has_fin = icmp sgt i32 %n_fin, 0
  br i1 %has_fin, label %build_tree, label %free_prims

build_tree:
  %is_single = icmp eq i32 %n_fin, 1
  %n_fin_m1 = sub i32 %n_fin, 1
  %np_i32 = select i1 %is_single, i32 1, i32 %n_fin_m1
  %np64 = sext i32 %np_i32 to i64
  %pair_sz_p = getelementptr %struct.LightSiblingPair, ptr null, i64 1
  %pair_sz = ptrtoint ptr %pair_sz_p to i64
  %pbytes0 = mul i64 %np64, %pair_sz
  %pbytes = add i64 %pbytes0, 64
  %bdata_sz_p = getelementptr %struct.LightBVHData, ptr null, i64 1
  %bdata_sz = ptrtoint ptr %bdata_sz_p to i64
  %bdata = call ptr @lml_alloc_zero(i64 %bdata_sz)
  %pairs_raw = call ptr @pbrt_alloc_dense(i64 %pbytes)
  %bd_n = icmp eq ptr %bdata, null
  %pr_n = icmp eq ptr %pairs_raw, null
  %bt_oom = or i1 %bd_n, %pr_n
  br i1 %bt_oom, label %fail_nodes, label %build_tree_ok

fail_nodes:
  call void @lml_free(ptr %bdata)
  call void @lml_free(ptr %pairs_raw)
  store i32 0, ptr %f0, align 4
  br label %free_prims

build_tree_ok:
  ; Align pairs pointer to 64B cache-line boundary
  %pr_i = ptrtoint ptr %pairs_raw to i64
  %pr_p63 = add i64 %pr_i, 63
  %pr_al = and i64 %pr_p63, -64
  %pairs = inttoptr i64 %pr_al to ptr
  %bd0 = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 0
  %bd1 = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 1
  %bd2 = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 2
  %bd3 = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 3
  store ptr %pairs, ptr %bd0, align 8
  store ptr %pairs_raw, ptr %bd1, align 8
  br i1 %is_single, label %build_single, label %build_multi

build_single:
  %sl_id_p = getelementptr inbounds %struct.LBPrim, ptr %lbprims, i64 0, i32 0
  %sl_lb_p = getelementptr inbounds %struct.LBPrim, ptr %lbprims, i64 0, i32 1
  %sl_id = load i32, ptr %sl_id_p, align 4
  %sl_lb = load %struct.LightBounds, ptr %sl_lb_p, align 4
  %sl_emp = call %struct.LightBounds @lb_empty()
  %sl_ref = xor i32 %sl_id, -1
  call void @lb_fill_sibling_pair(ptr %pairs, %struct.LightBounds %sl_lb, %struct.LightBounds %sl_emp, i32 %sl_ref, i32 0)
  %sl64 = sext i32 %sl_id to i64
  %sl_tp = getelementptr inbounds i64, ptr %trails, i64 %sl64
  %sl_dp = getelementptr inbounds i32, ptr %depths, i64 %sl64
  store i64 0, ptr %sl_tp, align 8
  store i32 0, ptr %sl_dp, align 4
  store i32 1, ptr %bd2, align 4
  store i32 %sl_id, ptr %bd3, align 4
  store ptr %bdata, ptr %f4, align 8
  store i32 1, ptr %f5, align 4
  br label %free_prims

build_multi:
  store i32 0, ptr %pcnt, align 4
  %root = call i32 @lbvh_build_rec(ptr %lbprims, i32 0, i32 %n_fin, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 0, i32 0, ptr %root_lb)
  %nc = load i32, ptr %pcnt, align 4
  store i32 %nc, ptr %bd2, align 4
  store i32 -1, ptr %bd3, align 4
  store ptr %bdata, ptr %f4, align 8
  store i32 %nc, ptr %f5, align 4
  br label %free_prims

free_prims:
  call void @lml_free(ptr %lbprims)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_light_sampler_free(ptr %ls) nounwind {
entry:
  %f3 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 10
  call void @pbrt_pc1d_free(ptr %f3)
  %bdata = load ptr, ptr %f4, align 8
  %has_bd = icmp ne ptr %bdata, null
  br i1 %has_bd, label %free_bd, label %free_rest
free_bd:
  %pr_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 1
  %pr = load ptr, ptr %pr_p, align 8
  call void @lml_free(ptr %pr)
  call void @lml_free(ptr %bdata)
  store ptr null, ptr %f4, align 8
  store i32 0, ptr %f5, align 4
  br label %free_rest
free_rest:
  %p6 = load ptr, ptr %f6, align 8
  %p8 = load ptr, ptr %f8, align 8
  %p9 = load ptr, ptr %f9, align 8
  %p10 = load ptr, ptr %f10, align 8
  call void @lml_free(ptr %p6)
  call void @lml_free(ptr %p8)
  call void @lml_free(ptr %p9)
  call void @lml_free(ptr %p10)
  store ptr null, ptr %f6, align 8
  store i32 0, ptr %f7, align 4
  store ptr null, ptr %f8, align 8
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8
  ret void
}

; Sample one light index given receiving position p and shading normal n ((0,0,0) for media);
; writes PMF into *out_pmf; returns -1 if no light has nonzero importance.
define dso_local i32 @pbrt_light_sampler_sample(ptr noalias captures(none) %ls, %struct.Vec3f %p, %struct.Vec3f %n, float %u_in, ptr noalias captures(none) %out_pmf) nounwind {
entry:
  %pdf_p = alloca float, align 4
  %idx_p = alloca i32, align 4
  %f0 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 7

  %kind = load i32, ptr %f0, align 4
  %nl = load i32, ptr %f1, align 4
  %empty = icmp sle i32 %nl, 0
  br i1 %empty, label %ret_none, label %disp
ret_none:
  store float 0.0, ptr %out_pmf, align 4
  ret i32 -1

disp:
  switch i32 %kind, label %k_unif [
    i32 0, label %k_unif
    i32 1, label %k_pow
    i32 2, label %k_bvh
  ]

k_unif:
  %nlf = sitofp i32 %nl to float
  %uf = fmul float %u_in, %nlf
  %nlm1 = sub i32 %nl, 1
  %idx = call i32 @safe_fptosi_clamped(float %uf, i32 %nlm1)
  %pmf_u = fdiv float 1.0, %nlf
  store float %pmf_u, ptr %out_pmf, align 4
  ret i32 %idx

k_pow:
  %dx = call float @pbrt_pc1d_sample(ptr %f3, float %u_in, ptr %pdf_p, ptr %idx_p)
  %idx_pw = load i32, ptr %idx_p, align 4
  %pdf_pw = load float, ptr %pdf_p, align 4
  %nlf_pw = sitofp i32 %nl to float
  %pmf_pw = fdiv float %pdf_pw, %nlf_pw
  store float %pmf_pw, ptr %out_pmf, align 4
  ret i32 %idx_pw

k_bvh:
  %bdata = load ptr, ptr %f4, align 8
  %np = load i32, ptr %f5, align 4
  %n_inf = load i32, ptr %f7, align 4
  %has_bd = icmp ne ptr %bdata, null
  %np_pos = icmp sgt i32 %np, 0
  %has_bvh = and i1 %has_bd, %np_pos
  %b_one = zext i1 %has_bvh to i32
  %tot_top = add i32 %n_inf, %b_one
  %tot_zero = icmp sle i32 %tot_top, 0
  br i1 %tot_zero, label %ret_none, label %k_bvh_go

k_bvh_go:
  %u_cl = call float @pbrt_clampf(float %u_in, float 0.0, float 0x3FEFFFFFE0000000)
  %n_inf_f = sitofp i32 %n_inf to float
  %tot_top_f = sitofp i32 %tot_top to float
  %p_inf = fdiv float %n_inf_f, %tot_top_f
  %no_bvh = xor i1 %has_bvh, true
  %lt_pinf = fcmp olt float %u_cl, %p_inf
  %pick_inf = or i1 %no_bvh, %lt_pinf
  br i1 %pick_inf, label %bvh_inf, label %bvh_tree

bvh_inf:
  %inf_arr = load ptr, ptr %f6, align 8
  %inf_bad0 = icmp eq ptr %inf_arr, null
  %inf_bad1 = icmp sle i32 %n_inf, 0
  %inf_bad = or i1 %inf_bad0, %inf_bad1
  br i1 %inf_bad, label %ret_none, label %bvh_inf_ok
bvh_inf_ok:
  %pinf_pos = fcmp ogt float %p_inf, 0.0
  %u_inf_r = fdiv float %u_cl, %p_inf
  %u_inf0 = select i1 %pinf_pos, float %u_inf_r, float 0.0
  %u_inf = call float @llvm.minnum.f32(float %u_inf0, float 0x3FEFFFFFE0000000)
  %ii_f = fmul float %u_inf, %n_inf_f
  %nim1 = sub i32 %n_inf, 1
  %ii = call i32 @safe_fptosi_clamped(float %ii_f, i32 %nim1)
  %ii64 = sext i32 %ii to i64
  %lp_i = getelementptr inbounds i32, ptr %inf_arr, i64 %ii64
  %lid_i = load i32, ptr %lp_i, align 4
  %pmf_i = fdiv float 1.0, %tot_top_f
  store float %pmf_i, ptr %out_pmf, align 4
  ret i32 %lid_i

bvh_tree:
  %p_tree = fsub float 1.0, %p_inf
  %pt_ok = fcmp ogt float %p_tree, 0.0
  br i1 %pt_ok, label %bvh_tree_go, label %ret_none

bvh_tree_go:
  %pairs_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 0
  %sli_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 3
  %pairs = load ptr, ptr %pairs_p, align 8
  %sli = load i32, ptr %sli_p, align 4
  %u0 = fsub float %u_cl, %p_inf
  %u_t0 = fdiv float %u0, %p_tree
  %u_t = call float @pbrt_clampf(float %u_t0, float 0.0, float 0x3FEFFFFFE0000000)

  ; Splat query point p into 2-wide vectors once
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %px_i = insertelement <2 x float> poison, float %px, i32 0
  %px2 = shufflevector <2 x float> %px_i, <2 x float> poison, <2 x i32> zeroinitializer
  %py_i = insertelement <2 x float> poison, float %py, i32 0
  %py2 = shufflevector <2 x float> %py_i, <2 x float> poison, <2 x i32> zeroinitializer
  %pz_i = insertelement <2 x float> poison, float %pz, i32 0
  %pz2 = shufflevector <2 x float> %pz_i, <2 x float> poison, <2 x i32> zeroinitializer

  ; Normalize receiving shading normal once (|n|^2 > 0 => surface, else media)
  %nl2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %has_n = fcmp ogt float %nl2, 0.0
  br i1 %has_n, label %norm_n, label %after_n
norm_n:
  %nlen = call float @llvm.sqrt.f32(float %nl2)
  %inv_nl = fdiv float 1.0, %nlen
  %nn = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n, float %inv_nl)
  %nx = extractvalue %struct.Vec3f %nn, 0
  %ny = extractvalue %struct.Vec3f %nn, 1
  %nz = extractvalue %struct.Vec3f %nn, 2
  %nx_i = insertelement <2 x float> poison, float %nx, i32 0
  %nx2_v = shufflevector <2 x float> %nx_i, <2 x float> poison, <2 x i32> zeroinitializer
  %ny_i = insertelement <2 x float> poison, float %ny, i32 0
  %ny2_v = shufflevector <2 x float> %ny_i, <2 x float> poison, <2 x i32> zeroinitializer
  %nz_i = insertelement <2 x float> poison, float %nz, i32 0
  %nz2_v = shufflevector <2 x float> %nz_i, <2 x float> poison, <2 x i32> zeroinitializer
  br label %after_n
after_n:
  %nx2 = phi <2 x float> [ zeroinitializer, %bvh_tree_go ], [ %nx2_v, %norm_n ]
  %ny2 = phi <2 x float> [ zeroinitializer, %bvh_tree_go ], [ %ny2_v, %norm_n ]
  %nz2 = phi <2 x float> [ zeroinitializer, %bvh_tree_go ], [ %nz2_v, %norm_n ]

  %is_single = icmp sge i32 %sli, 0
  br i1 %is_single, label %single_leaf, label %descend

single_leaf:
  %vimp_s = call <2 x float> @lbvh_pair_imp2(ptr %pairs, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %imp_s0 = extractelement <2 x float> %vimp_s, i32 0
  %s_ok = fcmp ogt float %imp_s0, 0.0
  br i1 %s_ok, label %single_hit, label %ret_none
single_hit:
  store float %p_tree, ptr %out_pmf, align 4
  ret i32 %sli

descend:
  %cur = phi i32 [ 0, %after_n ], [ %next_ref, %desc_cont ]
  %u_cur = phi float [ %u_t, %after_n ], [ %u_next, %desc_cont ]
  %pmf_cur = phi float [ %p_tree, %after_n ], [ %pmf_next, %desc_cont ]
  %cur64 = sext i32 %cur to i64
  %pair = getelementptr inbounds %struct.LightSiblingPair, ptr %pairs, i64 %cur64
  %vimp = call <2 x float> @lbvh_pair_imp2(ptr %pair, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %ci0 = extractelement <2 x float> %vimp, i32 0
  %ci1 = extractelement <2 x float> %vimp, i32 1
  %sum_w = fadd contract nsz float %ci0, %ci1
  %sum_ok = fcmp ogt float %sum_w, 0.0
  br i1 %sum_ok, label %desc_pick, label %ret_none

desc_pick:
  ; Exact upstream 2-element SampleDiscrete (matches v4 & c bit-for-bit)
  %up0 = fmul float %u_cur, %sum_w
  %up_eq = fcmp oeq float %up0, %sum_w
  br i1 %up_eq, label %up_fix, label %up_ready
up_fix:
  %up_dn = call float @lml_next_float_down(float %up0)
  br label %up_ready
up_ready:
  %up = phi float [ %up0, %desc_pick ], [ %up_dn, %up_fix ]
  %go_l = fcmp ogt float %ci0, %up
  %imp_sel = select i1 %go_l, float %ci0, float %ci1
  %up_r = fsub float %up, %ci0
  %u_num = select i1 %go_l, float %up, float %up_r
  %node_pmf = fdiv float %imp_sel, %sum_w
  %np_ok = fcmp ogt float %node_pmf, 0.0
  br i1 %np_ok, label %desc_step, label %ret_none

desc_step:
  %pmf_next = fmul float %pmf_cur, %node_pmf
  %u_n0 = fdiv float %u_num, %imp_sel
  %u_next = call float @pbrt_clampf(float %u_n0, float 0.0, float 0x3FEFFFFFE0000000)
  %c0_p = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 13
  %c1_p = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 14
  %c0_ref = load i32, ptr %c0_p, align 4
  %c1_ref = load i32, ptr %c1_p, align 4
  %next_ref = select i1 %go_l, i32 %c0_ref, i32 %c1_ref
  %is_leaf = icmp slt i32 %next_ref, 0
  br i1 %is_leaf, label %bvh_leaf, label %desc_cont

desc_cont:
  br label %descend

bvh_leaf:
  %lid_leaf = xor i32 %next_ref, -1
  store float %pmf_next, ptr %out_pmf, align 4
  ret i32 %lid_leaf
}

; Evaluate exact sampling PMF of light_id at receiving position p and shading normal n ((0,0,0) for media).
define dso_local float @pbrt_light_sampler_pmf(ptr captures(none) %ls, %struct.Vec3f %p, %struct.Vec3f %n, i32 %light_id) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 5
  %f7 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 8
  %f10 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 10

  %kind = load i32, ptr %f0, align 4
  %nl = load i32, ptr %f1, align 4
  %bad0 = icmp sle i32 %nl, 0
  %bad1 = icmp slt i32 %light_id, 0
  %bad2 = icmp sge i32 %light_id, %nl
  %b01 = or i1 %bad0, %bad1
  %bad = or i1 %b01, %bad2
  br i1 %bad, label %ret0, label %disp
ret0:
  ret float 0.0

disp:
  switch i32 %kind, label %p_unif [
    i32 0, label %p_unif
    i32 1, label %p_pow
    i32 2, label %p_bvh
  ]

p_unif:
  %nlf = sitofp i32 %nl to float
  %ru = fdiv float 1.0, %nlf
  ret float %ru

p_pow:
  %fp_p = getelementptr %struct.PiecewiseConstant1D, ptr %f3, i64 0, i32 0
  %fi_p = getelementptr %struct.PiecewiseConstant1D, ptr %f3, i64 0, i32 4
  %farr = load ptr, ptr %fp_p, align 8
  %farr_n = icmp eq ptr %farr, null
  br i1 %farr_n, label %ret0, label %p_pow_ok
p_pow_ok:
  %fint = load float, ptr %fi_p, align 4
  %l64 = sext i32 %light_id to i64
  %vp = getelementptr float, ptr %farr, i64 %l64
  %val = load float, ptr %vp, align 4
  %nlf_p = sitofp i32 %nl to float
  %den = fmul float %fint, %nlf_p
  %z = fcmp ule float %den, 0.0
  %rp = fdiv float %val, %den
  %res_p = select i1 %z, float 0.0, float %rp
  ret float %res_p

p_bvh:
  %bdata = load ptr, ptr %f4, align 8
  %np = load i32, ptr %f5, align 4
  %n_inf = load i32, ptr %f7, align 4
  %is_inf_arr = load ptr, ptr %f10, align 8
  %iia_n = icmp eq ptr %is_inf_arr, null
  br i1 %iia_n, label %ret0, label %p_bvh_go

p_bvh_go:
  %has_bd = icmp ne ptr %bdata, null
  %np_pos = icmp sgt i32 %np, 0
  %has_bvh = and i1 %has_bd, %np_pos
  %b_one = zext i1 %has_bvh to i32
  %tot_top = add i32 %n_inf, %b_one
  %tt_bad = icmp sle i32 %tot_top, 0
  br i1 %tt_bad, label %ret0, label %p_bvh_chk

p_bvh_chk:
  %tot_top_f = sitofp i32 %tot_top to float
  %lid64 = sext i32 %light_id to i64
  %iip = getelementptr inbounds i32, ptr %is_inf_arr, i64 %lid64
  %flag = load i32, ptr %iip, align 4
  switch i32 %flag, label %ret0 [
    i32 0, label %pb_tree
    i32 1, label %pb_inf
  ]

pb_inf:
  %pmf_i = fdiv float 1.0, %tot_top_f
  ret float %pmf_i

pb_tree:
  %trails = load ptr, ptr %f8, align 8
  %tr_n = icmp eq ptr %trails, null
  %no_tr = xor i1 %has_bvh, true
  %tb_bad = or i1 %tr_n, %no_tr
  br i1 %tb_bad, label %ret0, label %pb_tree_ok

pb_tree_ok:
  %pairs_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 0
  %sli_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 3
  %pairs = load ptr, ptr %pairs_p, align 8
  %sli = load i32, ptr %sli_p, align 4
  %n_inf_f = sitofp i32 %n_inf to float
  %p_inf = fdiv float %n_inf_f, %tot_top_f
  %p_tree = fsub float 1.0, %p_inf

  ; Splat query point p once
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %px_i = insertelement <2 x float> poison, float %px, i32 0
  %px2 = shufflevector <2 x float> %px_i, <2 x float> poison, <2 x i32> zeroinitializer
  %py_i = insertelement <2 x float> poison, float %py, i32 0
  %py2 = shufflevector <2 x float> %py_i, <2 x float> poison, <2 x i32> zeroinitializer
  %pz_i = insertelement <2 x float> poison, float %pz, i32 0
  %pz2 = shufflevector <2 x float> %pz_i, <2 x float> poison, <2 x i32> zeroinitializer

  ; Normalize receiving shading normal identically to Sample
  %nl2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %has_n = fcmp ogt float %nl2, 0.0
  br i1 %has_n, label %p_norm_n, label %p_after_n
p_norm_n:
  %nlen = call float @llvm.sqrt.f32(float %nl2)
  %inv_nl = fdiv float 1.0, %nlen
  %nn = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n, float %inv_nl)
  %nx = extractvalue %struct.Vec3f %nn, 0
  %ny = extractvalue %struct.Vec3f %nn, 1
  %nz = extractvalue %struct.Vec3f %nn, 2
  %nx_i = insertelement <2 x float> poison, float %nx, i32 0
  %nx2_v = shufflevector <2 x float> %nx_i, <2 x float> poison, <2 x i32> zeroinitializer
  %ny_i = insertelement <2 x float> poison, float %ny, i32 0
  %ny2_v = shufflevector <2 x float> %ny_i, <2 x float> poison, <2 x i32> zeroinitializer
  %nz_i = insertelement <2 x float> poison, float %nz, i32 0
  %nz2_v = shufflevector <2 x float> %nz_i, <2 x float> poison, <2 x i32> zeroinitializer
  br label %p_after_n
p_after_n:
  %nx2 = phi <2 x float> [ zeroinitializer, %pb_tree_ok ], [ %nx2_v, %p_norm_n ]
  %ny2 = phi <2 x float> [ zeroinitializer, %pb_tree_ok ], [ %ny2_v, %p_norm_n ]
  %nz2 = phi <2 x float> [ zeroinitializer, %pb_tree_ok ], [ %nz2_v, %p_norm_n ]

  %is_single = icmp sge i32 %sli, 0
  br i1 %is_single, label %p_single, label %p_walk_init

p_single:
  %vimp_s = call <2 x float> @lbvh_pair_imp2(ptr %pairs, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %imp_s0 = extractelement <2 x float> %vimp_s, i32 0
  %s_ok = fcmp ogt float %imp_s0, 0.0
  %s_res = select i1 %s_ok, float %p_tree, float 0.0
  ret float %s_res

p_walk_init:
  %tp = getelementptr inbounds i64, ptr %trails, i64 %lid64
  %trail = load i64, ptr %tp, align 8
  br label %walk

walk:
  %cur = phi i32 [ 0, %p_walk_init ], [ %next_ref, %w_cont ]
  %d = phi i32 [ 0, %p_walk_init ], [ %d1, %w_cont ]
  %pmf = phi float [ %p_tree, %p_walk_init ], [ %pmf_n, %w_cont ]
  %cur64 = sext i32 %cur to i64
  %pair = getelementptr inbounds %struct.LightSiblingPair, ptr %pairs, i64 %cur64
  %vimp = call <2 x float> @lbvh_pair_imp2(ptr %pair, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %ci0 = extractelement <2 x float> %vimp, i32 0
  %ci1 = extractelement <2 x float> %vimp, i32 1
  %sum_w = fadd contract nsz float %ci0, %ci1
  %d64 = zext i32 %d to i64
  %sh = lshr i64 %trail, %d64
  %bit = and i64 %sh, 1
  %go_r = icmp ne i64 %bit, 0
  %imp_sel = select i1 %go_r, float %ci1, float %ci0
  %ws_ok = fcmp ogt float %sum_w, 0.0
  %wi_ok = fcmp ogt float %imp_sel, 0.0
  %w_ok = and i1 %ws_ok, %wi_ok
  br i1 %w_ok, label %w_step, label %ret0

w_step:
  %psel = fdiv float %imp_sel, %sum_w
  %pmf_n = fmul float %pmf, %psel
  %c0_p = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 13
  %c1_p = getelementptr inbounds %struct.LightSiblingPair, ptr %pair, i64 0, i32 14
  %c0_ref = load i32, ptr %c0_p, align 4
  %c1_ref = load i32, ptr %c1_p, align 4
  %next_ref = select i1 %go_r, i32 %c1_ref, i32 %c0_ref
  %is_leaf = icmp slt i32 %next_ref, 0
  br i1 %is_leaf, label %wdone_lbl, label %w_cont

w_cont:
  %d1 = add nuw nsw i32 %d, 1
  br label %walk

wdone_lbl:
  ret float %pmf_n
}

!0 = !{}
