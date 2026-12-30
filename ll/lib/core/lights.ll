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
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }

; PiecewiseConstant2D (internal layout, dynamically sized via GEP):
; 0:nu, 1:nv, 2:inv_nu, 3:inv_nv,
; 4:marg_ptr   ([nv+1 x float]* marginal CDF)
; 5:cond_ptr   ([nv*(nu+1) x float]* conditional CDFs)
; 6:weights    ([nv*nu x float]*, freed & nulled when packed_pix is attached)
; 7:integral,
; 8:flags      (bit0=cdf_mode, bit1=has_packed, bit2=reserved, bit3=has_marg_guide, bit4=has_cond_guide)
; 9:marg_guide ([129 x i16]* when bit3 set; null otherwise)
; 10:cond_guide ([nv*129 x i16]* when bit4 set; null otherwise)
; 11:packed_pix ([nv*nu x <4 x float>]*),
; 12:row_integrals ([nv x float]*, also used to build the marginal CDF)
%struct.PiecewiseConstant2D = type {
  i32, i32, float, float,
  ptr, ptr, ptr,
  float, i32,
  ptr, ptr,
  ptr, ptr
}

%struct.PortalSample = type { %struct.Vec3f, float, %struct.Vec3f }
declare ptr @pbrt_portal_init(ptr, ptr, ptr)
declare %struct.PortalSample @pbrt_portal_query(ptr, ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, i1, i1, i1) memory(read)

; Light kinds:
;   0=Point, 1=Spot, 2=Distant, 3=DiffuseArea, 4=UniformInfinite,
;   5=ImageInfinite, 6=Projection, 7=Goniometric, 8=PortalImageInfinite
; 0:kind, 1:render_from_light, 2:rgb, 3:scale (already divided by SpectrumToPhotometric),
; 4:pos_or_dir, 5:dir, 6:p0 (cosTotal/area/radius), 7:p1 (cosFalloff, projection aspect or i32 triangle index),
; 8:mesh_id or ~shape_id, 9:two_sided | (invisible << 1), 10:med_id,
; 11:aux_ptr (PbrtImage* for ImageInfinite/Projection),
; 12:pc2d_full or borrowed area textures, 13:pc2d_comp or borrowed area shape,
; For kind 8, field 12 owns a portal map and field 13 owns the four vertices.
; 14:scene_center, 15:photometric proxy (not the PowerLightSampler PMF)
; 16:RGB polynomial, 17:0=RGB/1=baked/2=dense, 18:borrowed RGB space or emission table
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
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

; 0:kind (0=Uniform,1=Power,2=BVH,3=Exhaustive), 1:n_lights, 2:lights_ptr,
; 3:power alias (one allocation: PMF, thresholds, indices; FP64 sum),
; 4:bvh_data (LightBVHData*), 5:n_bvh_pairs (or n_bounded),
; 6:inf_indices (i32*), 7:n_inf,
; 8:bit_trails (i64* per light_id) or bounded LBPrim[], 9:trail_depths (i32* per light_id),
; 10:is_inf_flag (i32* per light_id; 0=BVH, 1=infinite, 2=zero-power/absent)
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}

%struct.Pc2dPackCtx = type { ptr, ptr, ptr, ptr, i64, i64, i32 }
%struct.Pc2dCdfRowCtx = type { ptr, ptr, ptr, ptr, ptr, i32, i32, float }
%struct.EnvPrepCtx = type { ptr, ptr, ptr, ptr, ptr, i64, i64, i32 }
%struct.EnvCompCtx = type { ptr, ptr, i64, float }

declare ptr @lml_alloc(i64)
declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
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
declare float @llvm.fma.f32(float, float, float)
declare float @llvm.copysign.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare <2 x float> @llvm.minnum.v2f32(<2 x float>, <2 x float>)
declare <2 x float> @llvm.maxnum.v2f32(<2 x float>, <2 x float>)
declare <4 x float> @llvm.minnum.v4f32(<4 x float>, <4 x float>)
declare <4 x float> @llvm.maxnum.v4f32(<4 x float>, <4 x float>)
declare float @llvm.floor.f32(float)
declare float @llvm.ceil.f32(float)
declare float @pbrt_decode_light_coordinate(float, float, i1) nounwind memory(none)
declare i32 @pbrt_octahedral_encode(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_octahedral_decode(i32) nounwind memory(none)

declare { float, float } @pbrt_fast_sincosf(float) nounwind memory(none)
declare float @pbrt_clampf(float, float, float) nounwind memory(none)
declare { float, float } @pbrt_sincos(float) nounwind memory(none)
declare float @lml_safe_sqrtf(float) nounwind memory(none)
declare float @pbrt_safe_acosf(float) nounwind memory(none)
declare float @pbrt_cpu_cosf(float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)

declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_shading_dot(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_geometry_scale(float)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_empty()
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare float @pbrt_bounds3_surface_area(%struct.Bounds3f)
declare i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr, %struct.Vec3f)

declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f)
declare i1 @pbrt_alias_build(ptr, ptr, i32, double, ptr)
declare i32 @pbrt_alias_sample(ptr, ptr, i32, float, ptr)
declare i32 @pbrt_pc1d_init(ptr, ptr, i32, float, float)
declare void @pbrt_pc1d_free(ptr)
declare float @pbrt_pc1d_sample(ptr, float, ptr, ptr)

declare i32 @pbrt_spec_is_black(<4 x float>)
declare float @pbrt_image_get_channel(ptr captures(none), i32, i32, i32, i32) nounwind memory(read)
declare %struct.Vec3f @pbrt_image_bilerp_rgb(ptr noalias captures(none), float, float, i32) nounwind memory(read)
declare float @pbrt_tri_area(ptr captures(none), i32) nounwind memory(read)
declare %struct.Bounds3f @pbrt_tri_bounds(ptr, i32)
declare float @pbrt_tri_sample_area(ptr, i32, %struct.Vec2f, ptr, ptr)
declare i32 @pbrt_tri_face_index(ptr readonly captures(none), i32) nounwind memory(read)
declare float @pbrt_tri_point_uv(ptr captures(none), i32, %struct.Vec3f, ptr captures(none), ptr captures(none), ptr captures(none), ptr captures(none)) nounwind memory(read, argmem: readwrite)
declare { %struct.Vec3f, %struct.Vec2f, float } @pbrt_patch_incident(ptr captures(none), %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, i1) nounwind memory(read)
declare { %struct.Vec3f, float } @pbrt_tri_spherical(ptr captures(none), i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, i1) nounwind memory(read)
declare %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f) nounwind memory(none)
declare float @pbrt_eval_texture_float_full(ptr, i32, float, %struct.Vec3f, i32, %struct.Vec2f, %struct.Vec3f)
declare ptr @pbrt_rgb_source_space(ptr captures(none)) nounwind memory(argmem: read)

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
  %u = fmul float %u_f, f0x33800000
  ret float %u
}
declare <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr, %struct.Vec3f) nounwind memory(read)
declare <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr, <4 x float>, <4 x float>) nounwind memory(read)

; LightBase::LookupSpectrum tabulates fixed light emission (including the
; sigmoid polynomial) at integer nm. Image texels use pbrt_image_illuminant
; and retain the fractional wavelength for the polynomial.
%struct.PbrtEmission = type { ptr, float, float, float, [471 x float] }
declare <4 x float> @pbrt_densely_sampled_eval4(ptr, <4 x float>) nounwind memory(read)
declare <4 x float> @pbrt_tabulated_nm(<4 x float>) memory(none)

define dso_local <4 x float> @pbrt_light_eval_illum4(ptr captures(none) %light, %struct.Vec3f %rgb, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %rgb_slot = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 18
  %f17 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 17
  %bk = load i32, ptr %f17, align 4
  %dense = icmp eq i32 %bk, 2
  br i1 %dense, label %tabulated, label %from_rgb
tabulated:
  %table = load ptr, ptr %rgb_slot, align 8
  %values = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 4
  %spectrum = call <4 x float> @pbrt_densely_sampled_eval4(ptr %values, <4 x float> %lams)
  ret <4 x float> %spectrum
from_rgb:
  %bins = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %rgb_space = call ptr @pbrt_rgb_source_space(ptr %rgb_slot)
  %is_bk = icmp ne i32 %bk, 0
  br i1 %is_bk, label %use_bk, label %use_dyn
use_bk:
  %f16 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 16
  %poly4 = load <4 x float>, ptr %f16, align 4
  %sb = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %rgb_space, <4 x float> %poly4, <4 x float> %bins)
  ret <4 x float> %sb
use_dyn:
  %sd = call <4 x float> @pbrt_illuminant_in_space(ptr %rgb_space, %struct.Vec3f %rgb, <4 x float> %bins)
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
  %u.mul = fmul float 2.0, %px
  %u = fadd float -1.0, %u.mul
  %v.mul = fmul float 2.0, %py
  %v = fadd float -1.0, %v.mul
  %up = call float @llvm.fabs.f32(float %u)
  %vp = call float @llvm.fabs.f32(float %v)
  %upvp = fadd float %up, %vp
  %sd = fsub float 1.0, %upvp
  %d = call float @llvm.fabs.f32(float %sd)
  %r = fsub float 1.0, %d
  %rz = fcmp oeq float %r, 0.0
  %vmu = fsub float %vp, %up
  %q = fdiv float %vmu, %r
  %qp1 = fadd float %q, 1.0
  %pbase = select i1 %rz, float 1.0, float %qp1
  %phi = fmul float %pbase, f0x3F490FDB ; pi/4
  %r2 = fmul float %r, %r
  %zmag = fsub float 1.0, %r2
  %z = call float @llvm.copysign.f32(float %zmag, float %sd)
  %sc = call { float, float } @pbrt_fast_sincosf(float %phi)
  %sphi0 = extractvalue { float, float } %sc, 0
  %cphi0 = extractvalue { float, float } %sc, 1
  %cphi = call float @llvm.copysign.f32(float %cphi0, float %u)
  %sphi = call float @llvm.copysign.f32(float %sphi0, float %v)
  %t2mr2 = fsub float 2.0, %r2
  %sq = call float @lml_safe_sqrtf(float %t2mr2)
  %cr = fmul float %cphi, %r
  %sr = fmul float %sphi, %r
  %x = fmul float %cr, %sq
  %y = fmul float %sr, %sq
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
  %p6 = call float @llvm.fma.f32(float %b, float f0xBCCDF082, float f0x3D2BA368)
  %p5 = call float @llvm.fma.f32(float %b, float %p6, float f0x3DB4962E)
  %p4 = call float @llvm.fma.f32(float %b, float %p5, float f0xBE7D450E)
  %p3 = call float @llvm.fma.f32(float %b, float %p4, float f0x3BC9C25A)
  %p2 = call float @llvm.fma.f32(float %b, float %p3, float f0x3F22DFBE)
  %phi0 = call float @llvm.fma.f32(float %b, float %p2, float f0x36887C4B)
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
  %tb = fmul float %bf, f0x3C000000 ; 1/128 = 0.0078125 exact power-of-2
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
; Return the selected cell and the FP32 residual, which can round to 1.
define internal i32 @cdf_sample_1d_rem(ptr %cdf, i32 %n, ptr %guide, float %u, ptr %out_rem) nounwind memory(read, argmem: readwrite) alwaysinline {
entry:
  %has_g = icmp ne ptr %guide, null
  br i1 %has_g, label %use_guide, label %full_range

use_guide:
  %u128 = fmul float %u, 128.0
  %b = call i32 @safe_fptosi_clamped(float %u128, i32 127)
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
  %rem = select i1 %dc_pos, float %rem_raw, float %du
  store float %rem, ptr %out_rem, align 4
  ret i32 %base
}

; v4 returns (offset + du) / n on [0,1]. Do not move a rounded UV
; back into its cell: Sample uses the offset, PDF and ImageLe use the UV.
define internal float @pc2d_cell_pos(i32 %idx, float %rem, i32 %n) nounwind memory(none) alwaysinline {
entry:
  %idxf = sitofp i32 %idx to float
  %nf = sitofp i32 %n to float
  %offset = fadd float %idxf, %rem
  %p = fdiv float %offset, %nf
  ret float %p
}

; Keep the unnormalized FP32 weight alongside each RGB texel.
define internal <4 x float> @pc2d_read_packed(ptr captures(none) %packed, i64 %cidx) nounwind memory(read) alwaysinline {
entry:
  %fp = getelementptr inbounds <4 x float>, ptr %packed, i64 %cidx
  %fv32 = load <4 x float>, ptr %fp, align 16
  ret <4 x float> %fv32
}

define internal void @pc2d_store_packed_px(ptr noalias captures(none) %packed, ptr noalias captures(none) %weights, i64 %idx, float %r0, float %g0, float %b0) nounwind alwaysinline {
entry:
  %r_ok0 = fcmp ogt float %r0, 0.0
  %r_ok1 = fcmp olt float %r0, f0x7F800000
  %r_ok = and i1 %r_ok0, %r_ok1
  %r = select i1 %r_ok, float %r0, float 0.0
  %g_ok0 = fcmp ogt float %g0, 0.0
  %g_ok1 = fcmp olt float %g0, f0x7F800000
  %g_ok = and i1 %g_ok0, %g_ok1
  %g = select i1 %g_ok, float %g0, float 0.0
  %b_ok0 = fcmp ogt float %b0, 0.0
  %b_ok1 = fcmp olt float %b0, f0x7F800000
  %b_ok = and i1 %b_ok0, %b_ok1
  %b = select i1 %b_ok, float %b0, float 0.0
  %weight_p = getelementptr inbounds float, ptr %weights, i64 %idx
  %weight = load float, ptr %weight_p, align 4
  %v0 = insertelement <4 x float> poison, float %r, i32 0
  %v1 = insertelement <4 x float> %v0, float %g, i32 1
  %v2 = insertelement <4 x float> %v1, float %b, i32 2
  %v4 = insertelement <4 x float> %v2, float %weight, i32 3
  %dst_f = getelementptr inbounds <4 x float>, ptr %packed, i64 %idx
  store <4 x float> %v4, ptr %dst_f, align 16
  ret void
}

define internal void @pc2d_pack_rows(ptr noalias captures(none) %packed, ptr noalias captures(none) %weights, ptr noalias captures(none) %ipix, ptr captures(none) %img, i64 %nu64, i64 %ich64, i32 %mode, i64 %y0, i64 %y1) nounwind {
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
  call void @pc2d_store_packed_px(ptr %packed, ptr %weights, i64 %idx32, float %cr32, float %cg32, float %cb32)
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
  call void @pc2d_store_packed_px(ptr %packed, ptr %weights, i64 %idx16, float %cr16, float %cg16, float %cb16)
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
  %crs = call float @pbrt_image_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 0, i32 3)
  %cgs = call float @pbrt_image_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 1, i32 3)
  %cbs = call float @pbrt_image_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 2, i32 3)
  call void @pc2d_store_packed_px(ptr %packed, ptr %weights, i64 %idxs, float %crs, float %cgs, float %cbs)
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
  %weights = load ptr, ptr %c1, align 8
  %ipix = load ptr, ptr %c2, align 8
  %img = load ptr, ptr %c3, align 8
  %nu64 = load i64, ptr %c4, align 8
  %ich64 = load i64, ptr %c5, align 8
  %mode = load i32, ptr %c6, align 4
  call void @pc2d_pack_rows(ptr %packed, ptr %weights, ptr %ipix, ptr %img, i64 %nu64, i64 %ich64, i32 %mode, i64 %y0, i64 %y1)
  ret void
}

; Pack RGB and the raw weight, then release the separate weight grid.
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
  %nu = load i32, ptr %f0, align 4
  %nv = load i32, ptr %f1, align 4
  %weights = load ptr, ptr %f6, align 8
  %flags = load i32, ptr %f8, align 4
  %nu_b = icmp sle i32 %nu, 0
  %nv_b = icmp sle i32 %nv, 0
  %weight_n = icmp eq ptr %weights, null
  %b01 = or i1 %nu_b, %nv_b
  %bad1 = or i1 %b01, %weight_n
  br i1 %bad1, label %done, label %alloc_pack

alloc_pack:
  %nu64 = sext i32 %nu to i64
  %nv64 = sext i32 %nv to i64
  %npix = mul nsw i64 %nu64, %nv64
  %bytes = mul i64 %npix, ptrtoint (ptr getelementptr (<4 x float>, ptr null, i32 1) to i64)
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
  store ptr %weights, ptr %k1, align 8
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
  call void @pc2d_pack_rows(ptr %packed, ptr %weights, ptr %ipix, ptr %img, i64 %nu64, i64 %ich64, i32 %mode, i64 0, i64 %nv64)
  br label %commit

commit:
  call void @lml_free(ptr %weights)
  store ptr null, ptr %f6, align 8
  store ptr %packed, ptr %f11, align 8
  %new_flags = or i32 %flags, 2
  store i32 %new_flags, ptr %f8, align 4
  br label %done

done:
  ret void
}

; v4 PiecewiseConstant1D over [0,1]: divide before adding each term,
; then divide the rounded prefix sums by the rounded integral. The same
; routine builds every conditional CDF and the marginal over row integrals.
define internal float @pc2d_build_cdf(ptr captures(none) %src, ptr captures(none) %weight, ptr noalias captures(none) %cdf, i32 %n, float %span) nounwind memory(argmem: readwrite) {
entry:
  %count = zext i32 %n to i64
  %nf = sitofp i32 %n to float
  store float 0.0, ptr %cdf, align 4
  br label %sum
sum:
  %i = phi i64 [ 0, %entry ], [ %next, %sum ]
  %acc = phi float [ 0.0, %entry ], [ %total, %sum ]
  %sp = getelementptr inbounds float, ptr %src, i64 %i
  %raw = load float, ptr %sp, align 4
  %av = call float @llvm.fabs.f32(float %raw)
  %finite = fcmp olt float %av, f0x7F800000
  %val = select i1 %finite, float %av, float 0.0
  %fp = getelementptr inbounds float, ptr %weight, i64 %i
  store float %val, ptr %fp, align 4
  %weighted = fmul float %val, %span
  %area = fdiv float %weighted, %nf
  %total = fadd float %acc, %area
  %next = add nuw nsw i64 %i, 1
  %pc = getelementptr inbounds float, ptr %cdf, i64 %next
  store float %total, ptr %pc, align 4
  %more = icmp ult i64 %next, %count
  br i1 %more, label %sum, label %prepare
prepare:
  %pos = fcmp ogt float %total, 0.0
  %ok = fcmp olt float %total, f0x7F800000
  %usable = and i1 %pos, %ok
  %den = select i1 %usable, float %total, float %nf
  br label %normalize
normalize:
  %j = phi i64 [ 1, %prepare ], [ %j1, %normalize ]
  %ptr = getelementptr inbounds float, ptr %cdf, i64 %j
  %prefix = load float, ptr %ptr, align 4
  %jf = uitofp i64 %j to float
  %num = select i1 %usable, float %prefix, float %jf
  %v = fdiv float %num, %den
  store float %v, ptr %ptr, align 4
  %j1 = add nuw nsw i64 %j, 1
  %again = icmp ult i64 %j, %count
  br i1 %again, label %normalize, label %done
done:
  %integral = select i1 %usable, float %total, float 0.0
  ret float %integral
}

define internal void @pc2d_cdf_rows(ptr noalias captures(none) %values, ptr noalias captures(none) %c_weights, ptr noalias captures(none) %c_ccdf, ptr noalias captures(none) %c_marg_w, ptr captures(none) %c_cg, i32 %nu, i1 %use_cg, float %span_x, i64 %v0, i64 %v1) nounwind {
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
  %src = getelementptr inbounds float, ptr %values, i64 %c_row_px
  %dst = getelementptr inbounds float, ptr %c_weights, i64 %c_row_px
  %integral = call float @pc2d_build_cdf(ptr %src, ptr %dst, ptr %c_row_cdf, i32 %nu, float %span_x)
  br i1 %use_cg, label %do_cg, label %v_next

do_cg:
  %cg_off = mul nuw nsw i64 %cv64, 129
  %cg_row = getelementptr inbounds i16, ptr %c_cg, i64 %cg_off
  call void @cdf_build_guide(ptr %c_row_cdf, i32 %nu, ptr %cg_row)
  br label %v_next

v_next:
  %cmw_p = getelementptr inbounds float, ptr %c_marg_w, i64 %cv64
  store float %integral, ptr %cmw_p, align 4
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
  %c7 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 7
  %span_x = load float, ptr %c7, align 4
  %c6 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %ctx, i64 0, i32 6
  %values = load ptr, ptr %c0, align 8
  %c_weights = load ptr, ptr %c1, align 8
  %c_ccdf = load ptr, ptr %c2, align 8
  %c_marg_w = load ptr, ptr %c3, align 8
  %c_cg = load ptr, ptr %c4, align 8
  %nu = load i32, ptr %c5, align 4
  %ucg_i = load i32, ptr %c6, align 4
  %use_cg = icmp ne i32 %ucg_i, 0
  call void @pc2d_cdf_rows(ptr %values, ptr %c_weights, ptr %c_ccdf, ptr %c_marg_w, ptr %c_cg, i32 %nu, i1 %use_cg, float %span_x, i64 %v0, i64 %v1)
  ret void
}

define dso_local i32 @pbrt_pc2d_init(ptr noalias captures(none) %pc2, ptr noalias captures(none) %values, i32 %nu, i32 %nv) nounwind {
entry:
  %built = call i32 @pc2d_init_domain(ptr %pc2, ptr %values, i32 %nu, i32 %nv, float 1.0, float 1.0)
  ret i32 %built
}

; CDF integration uses the physical axis lengths. Returned coordinates
; remain in [0,1] until the caller interpolates the screen bounds.
define internal i32 @pc2d_init_domain(ptr noalias captures(none) %pc2, ptr noalias captures(none) %values, i32 %nu, i32 %nv, float %span_x, float %span_y) nounwind {
entry:
  %rctx = alloca %struct.Pc2dCdfRowCtx, align 8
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
  store ptr null, ptr %f12, align 8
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
  br i1 %np_bad, label %ret_fail, label %cdf_alloc

ret_fail:
  ret i32 0

; Use v4's conditional/marginal decomposition for small maps as well.
cdf_alloc:
  %nu_p1 = add i64 %nu64, 1
  %nv_p1 = add i64 %nv64, 1
  %mcdf_bytes = mul i64 %nv_p1, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %ccdf_cnt = mul i64 %nv64, %nu_p1
  %ccdf_bytes = mul i64 %ccdf_cnt, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %cpdf_bytes = mul i64 %npix, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %cmw_bytes = mul i64 %nv64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)

  %mg_lo = icmp sgt i32 %nv, 16
  %mg_hi = icmp sle i32 %nv, 65535
  %use_mg = and i1 %mg_lo, %mg_hi
  %cg_lo = icmp sgt i32 %nu, 16
  %cg_hi = icmp sle i32 %nu, 65535
  %use_cg = and i1 %cg_lo, %cg_hi

  %c_mcdf = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %mcdf_bytes)
  %c_ccdf = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %ccdf_bytes)
  %c_weights = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %cpdf_bytes)
  %c_marg_w = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %cmw_bytes)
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
  %cg_alloc = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %cg_bytes)
  br label %chk_cdf_oom
skip_cg:
  br label %chk_cdf_oom
chk_cdf_oom:
  %c_cg = phi ptr [ %cg_alloc, %alloc_cg ], [ null, %skip_cg ]
  %co0 = icmp eq ptr %c_mcdf, null
  %co1 = icmp eq ptr %c_ccdf, null
  %co2 = icmp eq ptr %c_weights, null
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
  call void @lml_free(ptr %c_weights)
  call void @lml_free(ptr %c_marg_w)
  call void @lml_free(ptr %c_mg)
  call void @lml_free(ptr %c_cg)
  ret i32 0

cdf_row_prep:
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
  %rc7 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 7
  store float %span_x, ptr %rc7, align 4
  %rc6 = getelementptr inbounds %struct.Pc2dCdfRowCtx, ptr %rctx, i64 0, i32 6
  store ptr %values, ptr %rc0, align 8
  store ptr %c_weights, ptr %rc1, align 8
  store ptr %c_ccdf, ptr %rc2, align 8
  store ptr %c_marg_w, ptr %rc3, align 8
  store ptr %c_cg, ptr %rc4, align 8
  store i32 %nu, ptr %rc5, align 4
  store i32 %ucg_i, ptr %rc6, align 4
  %cthr64 = sext i32 %cdf_thr to i64
  %ct4 = shl nuw nsw i64 %cthr64, 2
  %cch0 = sdiv i64 %nv64, %ct4
  %cch_lt1 = icmp slt i64 %cch0, 1
  %cchunk = select i1 %cch_lt1, i64 1, i64 %cch0
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 %cchunk, ptr @pc2d_cdf_rows_worker, ptr %rctx)
  br label %cdf_v_reduce

cdf_rows_ser:
  call void @pc2d_cdf_rows(ptr %values, ptr %c_weights, ptr %c_ccdf, ptr %c_marg_w, ptr %c_cg, i32 %nu, i1 %use_cg, float %span_x, i64 0, i64 %nv64)
  br label %cdf_v_reduce

cdf_v_reduce:
  %integral = call float @pc2d_build_cdf(ptr %c_marg_w, ptr %c_marg_w, ptr %c_mcdf, i32 %nv, float %span_y)
  br i1 %use_mg, label %cdf_do_mg, label %finish_cdf

cdf_do_mg:
  call void @cdf_build_guide(ptr %c_mcdf, i32 %nv, ptr %c_mg)
  br label %finish_cdf

finish_cdf:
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
  store ptr %c_weights, ptr %f6, align 8
  store float %integral, ptr %f7, align 4
  store i32 %fl_c, ptr %f8, align 4
  store ptr %c_mg, ptr %f9, align 8
  store ptr %c_cg, ptr %f10, align 8
  store ptr null, ptr %f11, align 8
  store ptr %c_marg_w, ptr %f12, align 8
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
  %f12 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 12
  %p4 = load ptr, ptr %f4, align 8
  %p5 = load ptr, ptr %f5, align 8
  %p6 = load ptr, ptr %f6, align 8
  %p9 = load ptr, ptr %f9, align 8
  %p10 = load ptr, ptr %f10, align 8
  %p11 = load ptr, ptr %f11, align 8
  %p12 = load ptr, ptr %f12, align 8
  call void @lml_free(ptr %p4)
  call void @lml_free(ptr %p5)
  call void @lml_free(ptr %p6)
  call void @lml_free(ptr %p9)
  call void @lml_free(ptr %p10)
  call void @lml_free(ptr %p11)
  call void @lml_free(ptr %p12)
  store i32 0, ptr %f0, align 4
  store i32 0, ptr %f1, align 4
  store ptr null, ptr %f4, align 8
  store ptr null, ptr %f5, align 8
  store ptr null, ptr %f6, align 8
  store i32 0, ptr %f8, align 4
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8
  store ptr null, ptr %f11, align 8
  store ptr null, ptr %f12, align 8
  br label %done
done:
  ret void
}

; Both packed and plain maps retain v4's original per-cell weights.
define internal float @pc2d_weight(ptr captures(none) %pc2, i64 %idx) nounwind memory(read) alwaysinline {
entry:
  %pkp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 11
  %packed = load ptr, ptr %pkp, align 8
  %has_pk = icmp ne ptr %packed, null
  br i1 %has_pk, label %read_pk, label %read_grid
read_pk:
  %rgba = call <4 x float> @pc2d_read_packed(ptr %packed, i64 %idx)
  %w = extractelement <4 x float> %rgba, i32 3
  ret float %w
read_grid:
  %wp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 6
  %grid = load ptr, ptr %wp, align 8
  %p = getelementptr float, ptr %grid, i64 %idx
  %v = load float, ptr %p, align 4
  ret float %v
}

define dso_local %struct.Vec2f @pbrt_pc2d_sample(ptr %pc2, %struct.Vec2f %u, ptr %out_pdf) nounwind {
entry:
  %rem_x_a = alloca float, align 4
  %rem_y_a = alloca float, align 4
  %pc_n = icmp eq ptr %pc2, null
  br i1 %pc_n, label %ret0, label %load_meta

load_meta:
  %f0 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f4 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 4
  %f5 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 5
  %nu = load i32, ptr %f0, align 4
  %nv = load i32, ptr %f1, align 4
  %marg = load ptr, ptr %f4, align 8
  %cond = load ptr, ptr %f5, align 8
  %m_n = icmp eq ptr %marg, null
  %c_n = icmp eq ptr %cond, null
  %bad = or i1 %m_n, %c_n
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
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %nu64 = sext i32 %nu to i64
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
  %pos_x = call float @pc2d_cell_pos(i32 %u_idx_c, float %rx_c, i32 %nu)
  %pos_y = call float @pc2d_cell_pos(i32 %v_idx_c, float %ry_c, i32 %nv)
  %has_pdf = icmp ne ptr %out_pdf, null
  br i1 %has_pdf, label %sample_density, label %ret_uv

sample_density:
  ; The product of the rounded conditional and marginal PDFs is not
  ; necessarily equal to the single division used by PDF(uv).
  %ip = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 7
  %rp = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 12
  %rows = load ptr, ptr %rp, align 8
  %row = getelementptr float, ptr %rows, i64 %v64_c
  %row_int = load float, ptr %row, align 4
  %integral = load float, ptr %ip, align 4
  %row_pos = fcmp ogt float %row_int, 0.0
  %total_pos = fcmp ogt float %integral, 0.0
  %positive = and i1 %row_pos, %total_pos
  br i1 %positive, label %density, label %store_pdf
density:
  %u64_c = sext i32 %u_idx_c to i64
  %ro_c = mul i64 %v64_c, %nu64
  %idx = add i64 %ro_c, %u64_c
  %weight = call float @pc2d_weight(ptr %pc2, i64 %idx)
  %px = fdiv float %weight, %row_int
  %py = fdiv float %row_int, %integral
  %prod = fmul float %px, %py
  br label %store_pdf
store_pdf:
  %pdf = phi float [ %prod, %density ], [ 0.0, %sample_density ]
  store float %pdf, ptr %out_pdf, align 4
  br label %ret_uv
ret_uv:
  %r0 = insertvalue %struct.Vec2f poison, float %pos_x, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %pos_y, 1
  ret %struct.Vec2f %r1
}

define dso_local float @pbrt_pc2d_pdf(ptr %pc2, %struct.Vec2f %uv) nounwind memory(read) {
entry:
  %pc_n = icmp eq ptr %pc2, null
  br i1 %pc_n, label %ret0, label %load_meta
load_meta:
  %f0 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 0
  %f1 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 1
  %f7 = getelementptr %struct.PiecewiseConstant2D, ptr %pc2, i64 0, i32 7
  %nu = load i32, ptr %f0, align 4
  %nv = load i32, ptr %f1, align 4
  %nx = icmp sgt i32 %nu, 0
  %ny = icmp sgt i32 %nv, 0
  %valid = and i1 %nx, %ny
  br i1 %valid, label %eval, label %ret0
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
  %weight = call float @pc2d_weight(ptr %pc2, i64 %cidx)
  %integral = load float, ptr %f7, align 4
  %density = fdiv float %weight, %integral
  ret float %density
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
  %a0 = fmul float %r, f0x3E59B3D0 ; 0.2126
  %a1.mul = fmul float %g, f0x3F371759
  %a1 = fadd float %a0, %a1.mul
  %lum.mul = fmul float %b, f0x3D93DD98
  %lum = fadd float %a1, %lum.mul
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
  %srg32 = fadd float %crp32, %cgp32
  %srgb32 = fadd float %srg32, %cbp32
  %val32 = fdiv float %srgb32, 3.0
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
  %srg16 = fadd float %crp16, %cgp16
  %srgb16 = fadd float %srg16, %cbp16
  %val16 = fdiv float %srgb16, 3.0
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
  %crs = call float @pbrt_image_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 0, i32 3)
  %cgs = call float @pbrt_image_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 1, i32 3)
  %cbs = call float @pbrt_image_get_channel(ptr %img, i32 %ixs32, i32 %iys32, i32 2, i32 3)
  %crps = call float @fmax_z(float %crs, float 0.0)
  %cgps = call float @fmax_z(float %cgs, float 0.0)
  %cbps = call float @fmax_z(float %cbs, float 0.0)
  %m0_s = call float @fmax_z(float %crps, float %cgps)
  %m1_s = call float @fmax_z(float %m0_s, float %cbps)
  %rms_n = call float @fmax_z(float %rms, float %m1_s)
  %srgs = fadd float %crps, %cgps
  %srgbs = fadd float %srgs, %cbps
  %vals = fdiv float %srgbs, 3.0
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
  %cm = fsub float %cv, %avg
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

; A finite bounding sphere can have a non-representable squared radius.
define internal float @bounding_radius(%struct.Vec3f %diagonal) nounwind memory(none) {
entry:
  %r = call float @pbrt_vec3_len(%struct.Vec3f %diagonal)
  %normal = fcmp oge float %r, f0x20000000 ; sqrt(min normal)
  %finite = fcmp olt float %r, f0x7F800000
  %safe = and i1 %normal, %finite
  br i1 %safe, label %ordinary, label %rescale
ordinary:
  ret float %r
rescale:
  %x = extractvalue %struct.Vec3f %diagonal, 0
  %y = extractvalue %struct.Vec3f %diagonal, 1
  %z = extractvalue %struct.Vec3f %diagonal, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %xy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %maximum = call float @llvm.maxnum.f32(float %xy, float %az)
  %scale = call float @pbrt_geometry_scale(float %maximum)
  %dx = fdiv float %x, %scale
  %dy = fdiv float %y, %scale
  %dz = fdiv float %z, %scale
  %v0 = insertvalue %struct.Vec3f poison, float %dx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %dy, 1
  %v = insertvalue %struct.Vec3f %v1, float %dz, 2
  %rn = call float @pbrt_vec3_len(%struct.Vec3f %v)
  %radius = fmul float %rn, %scale
  ret float %radius
}

; Density lives in the screen rectangle, not in unit texture space.
define internal %struct.Vec2f @projection_extent(float %aspect) nounwind memory(none) {
entry:
  %wide = fcmp ogt float %aspect, 1.0
  %ia = fdiv float 1.0, %aspect
  %bx = select i1 %wide, float %aspect, float 1.0
  %by = select i1 %wide, float 1.0, float %ia
  %x = insertvalue %struct.Vec2f undef, float %bx, 0
  %b = insertvalue %struct.Vec2f %x, float %by, 1
  ret %struct.Vec2f %b
}

define dso_local %struct.Vec2f @pbrt_projection_screen(%struct.Vec2f %uv, float %aspect) nounwind memory(none) {
entry:
  %b = call %struct.Vec2f @projection_extent(float %aspect)
  %bx = extractvalue %struct.Vec2f %b, 0
  %by = extractvalue %struct.Vec2f %b, 1
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %um = fsub float 1.0, %u
  %vm = fsub float 1.0, %v
  %x0 = fmul float %um, %bx
  %x1 = fmul float %u, %bx
  %y0 = fmul float %vm, %by
  %y1 = fmul float %v, %by
  %xs = fsub float %x1, %x0
  %ys = fsub float %y1, %y0
  %x = insertvalue %struct.Vec2f undef, float %xs, 0
  %ps = insertvalue %struct.Vec2f %x, float %ys, 1
  ret %struct.Vec2f %ps
}

define dso_local %struct.Vec2f @pbrt_projection_offset(%struct.Vec2f %ps, float %aspect) nounwind memory(none) {
entry:
  %b = call %struct.Vec2f @projection_extent(float %aspect)
  %bx = extractvalue %struct.Vec2f %b, 0
  %by = extractvalue %struct.Vec2f %b, 1
  %xs = extractvalue %struct.Vec2f %ps, 0
  %ys = extractvalue %struct.Vec2f %ps, 1
  %tx = fadd float %xs, %bx
  %ty = fadd float %ys, %by
  %dx = fmul float 2.0, %bx
  %dy = fmul float 2.0, %by
  %u = fdiv float %tx, %dx
  %v = fdiv float %ty, %dy
  %x = insertvalue %struct.Vec2f undef, float %u, 0
  %uv = insertvalue %struct.Vec2f %x, float %v, 1
  ret %struct.Vec2f %uv
}

define dso_local %struct.Vec2f @pbrt_projection_uv(%struct.Vec3f %w, float %tangent, float %aspect) nounwind memory(none) {
entry:
  %wz = extractvalue %struct.Vec3f %w, 2
  %front = fcmp oge float %wz, f0x3A83126F
  %fov = fcmp ogt float %tangent, 0.0
  %positive = fcmp ogt float %aspect, 0.0
  %valid = and i1 %positive, %fov
  %go = and i1 %front, %valid
  br i1 %go, label %project, label %invalid
project:
  %wx = extractvalue %struct.Vec3f %w, 0
  %wy = extractvalue %struct.Vec3f %w, 1
  %k = fdiv float 1.0, %tangent
  %x0 = fmul float %k, %wx
  %y0 = fmul float %k, %wy
  %sx = fdiv float %x0, %wz
  %sy = fdiv float %y0, %wz
  %b = call %struct.Vec2f @projection_extent(float %aspect)
  %bx = extractvalue %struct.Vec2f %b, 0
  %by = extractvalue %struct.Vec2f %b, 1
  %ax = call float @llvm.fabs.f32(float %sx)
  %ay = call float @llvm.fabs.f32(float %sy)
  %inx = fcmp ole float %ax, %bx
  %iny = fcmp ole float %ay, %by
  %inside = and i1 %inx, %iny
  br i1 %inside, label %sample, label %invalid
sample:
  %px = insertvalue %struct.Vec2f undef, float %sx, 0
  %ps = insertvalue %struct.Vec2f %px, float %sy, 1
  %uv = call %struct.Vec2f @pbrt_projection_offset(%struct.Vec2f %ps, float %aspect)
  ret %struct.Vec2f %uv
invalid:
  ret %struct.Vec2f { float -1.0, float -1.0 }
}

; Keep the separate reciprocal and homogeneous division of Perspective().
define dso_local %struct.Vec3f @pbrt_projection_ray(%struct.Vec2f %ps, float %tangent) nounwind memory(none) {
entry:
  %inv = fdiv float 1.0, %tangent
  %k = fdiv float 1.0, %inv
  %wp = fdiv float 1.0, f0x3A83126F
  %sx = extractvalue %struct.Vec2f %ps, 0
  %sy = extractvalue %struct.Vec2f %ps, 1
  %px = fmul float %k, %sx
  %py = fmul float %k, %sy
  %wx = fdiv float %px, %wp
  %wy = fdiv float %py, %wp
  %wz = fdiv float 1.0, %wp
  %w0 = call %struct.Vec3f @pbrt_vec3_make(float %wx, float %wy, float %wz)
  %w = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %w0)
  ret %struct.Vec3f %w
}

define dso_local float @pbrt_projection_jacobian(i32 %x, i32 %y, i32 %width, i32 %height, float %tangent, float %aspect) nounwind memory(none) {
entry:
  %wf = sitofp i32 %width to float
  %hf = sitofp i32 %height to float
  %xf = sitofp i32 %x to float
  %yf = sitofp i32 %y to float
  %xc = fadd float %xf, 0.5
  %yc = fadd float %yf, 0.5
  %u = fdiv float %xc, %wf
  %v = fdiv float %yc, %hf
  %ux = insertvalue %struct.Vec2f undef, float %u, 0
  %uv = insertvalue %struct.Vec2f %ux, float %v, 1
  %ps = call %struct.Vec2f @pbrt_projection_screen(%struct.Vec2f %uv, float %aspect)
  %w = call %struct.Vec3f @pbrt_projection_ray(%struct.Vec2f %ps, float %tangent)
  %z = extractvalue %struct.Vec3f %w, 2
  %z2 = fmul float %z, %z
  %jac = fmul float %z2, %z
  ret float %jac
}

define dso_local float @pbrt_projection_pdf(float %density, float %z, float %tangent, float %aspect) nounwind memory(none) {
entry:
  %wide = fcmp ogt float %aspect, 1.0
  %ia = fdiv float 1.0, %aspect
  %extent = select i1 %wide, float %aspect, float %ia
  %screen_area = fmul float 4.0, %extent
  %t2 = fmul float %tangent, %tangent
  %a0 = fmul float 4.0, %t2
  %area = fmul float %a0, %extent
  %z2 = fmul float %z, %z
  %jac = fmul float %z2, %z
  %den = fmul float %area, %jac
  %num = fmul float %density, %screen_area
  %pdf = fdiv float %num, %den
  ret float %pdf
}

; Construct the sampling distribution once. The texture remains available
; for radiance queries and the usual light destructor owns the distribution.
define internal ptr @direction_distribution(ptr %img, i1 %project, float %tangent, float %aspect) nounwind {
entry:
  %empty = icmp eq ptr %img, null
  br i1 %empty, label %none, label %size
size:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %pw = icmp sgt i32 %w, 0
  %ph = icmp sgt i32 %h, 0
  %valid = and i1 %pw, %ph
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %count = mul i64 %w64, %h64
  %fits = icmp ule i64 %count, 268435456
  %ok = and i1 %valid, %fits
  br i1 %ok, label %allocate, label %none
allocate:
  %bytes = mul i64 %count, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %data = call ptr @lml_alloc(i64 %bytes)
  %oom = icmp eq ptr %data, null
  br i1 %oom, label %none, label %row
row:
  %y = phi i32 [ 0, %allocate ], [ %yn, %advance ]
  %yy = zext i32 %y to i64
  %base = mul i64 %yy, %w64
  br label %pixel
pixel:
  %x = phi i32 [ 0, %row ], [ %xn, %store ]
  %xx = zext i32 %x to i64
  %idx = add i64 %base, %xx
  %dest = getelementptr float, ptr %data, i64 %idx
  %value = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  br i1 %project, label %projection, label %store
projection:
  %g = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %b = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %rg = fadd float %value, %g
  %rgb = fadd float %rg, %b
  %mean = fdiv float %rgb, 3.0
  %jac = call float @pbrt_projection_jacobian(i32 %x, i32 %y, i32 %w, i32 %h, float %tangent, float %aspect)
  %weighted = fmul float %mean, %jac
  br label %store
store:
  %weight = phi float [ %value, %pixel ], [ %weighted, %projection ]
  store float %weight, ptr %dest, align 4
  %xn = add i32 %x, 1
  %more = icmp ult i32 %xn, %w
  br i1 %more, label %pixel, label %advance
advance:
  %yn = add i32 %y, 1
  %rows = icmp ult i32 %yn, %h
  br i1 %rows, label %row, label %build
build:
  %pc2 = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.PiecewiseConstant2D, ptr null, i32 1) to i64))
  %bounds = call %struct.Vec2f @projection_extent(float %aspect)
  %bx = extractvalue %struct.Vec2f %bounds, 0
  %by = extractvalue %struct.Vec2f %bounds, 1
  %dx = fmul float 2.0, %bx
  %dy = fmul float 2.0, %by
  %sx = select i1 %project, float %dx, float 1.0
  %sy = select i1 %project, float %dy, float 1.0
  %built = call i32 @pc2d_init_domain(ptr %pc2, ptr %data, i32 %w, i32 %h, float %sx, float %sy)
  call void @lml_free(ptr %data)
  %ready = icmp ne i32 %built, 0
  br i1 %ready, label %done, label %release
release:
  call void @lml_free(ptr %pc2)
  br label %none
none:
  ret ptr null
done:
  ret ptr %pc2
}

define dso_local float @pbrt_gonio_value(ptr %img, %struct.Vec3f %wl) nounwind memory(read) {
entry:
  %nullimg = icmp eq ptr %img, null
  br i1 %nullimg, label %unit, label %size
size:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %pw = icmp sgt i32 %w, 0
  %ph = icmp sgt i32 %h, 0
  %valid = and i1 %pw, %ph
  br i1 %valid, label %sample, label %unit
sample:
  %uv = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl)
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %xf = fmul float %u, %wf
  %yf = fmul float %v, %hf
  %xm = sub i32 %w, 1
  %ym = sub i32 %h, 1
  %x = call i32 @safe_fptosi_clamped(float %xf, i32 %xm)
  %y = call i32 @safe_fptosi_clamped(float %yf, i32 %ym)
  %result = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  ret float %result
unit:
  ret float 1.0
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
  %rad0 = call float @bounding_radius(%struct.Vec3f %diag)
  %valid_radius = fcmp ogt float %rad0, 0.0
  %rad1 = select i1 %valid_radius, float %rad0, float 1.0
  %frad = fsub float %rad1, %rad1
  %rad_bad = fcmp une float %frad, 0.0
  %use_def_wb = or i1 %wb_empty, %rad_bad
  %ctr = select i1 %use_def_wb, %struct.Vec3f zeroinitializer, %struct.Vec3f %ctr0
  %rad = select i1 %use_def_wb, float 1.0, float %rad1
  store %struct.Vec3f %ctr, ptr %f14, align 4

  %kind = load i32, ptr %f0, align 4
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %scale = load float, ptr %f3, align 4
  %f17_l = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 17
  %mode = load i32, ptr %f17_l, align 4
  %tabulated = icmp eq i32 %mode, 2
  br i1 %tabulated, label %use_table, label %bake_rgb
use_table:
  %table_slot = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 18
  %table = load ptr, ptr %table_slot, align 8
  %yp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 2
  %photometric = load float, ptr %yp, align 4
  %lum_dense = fmul float %photometric, %scale
  br label %dispatch
bake_rgb:
  ; Pre-bake constant light RGB -> sigmoid poly4 once (ZERO 9.4 MiB LUT hits during rendering!)
  %rgb_slot = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 18
  %rgb_space = call ptr @pbrt_rgb_source_space(ptr %rgb_slot)
  %baked_l = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %rgb_space, %struct.Vec3f %rgb)
  %f16_l = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 16
  store <4 x float> %baked_l, ptr %f16_l, align 4
  store i32 1, ptr %f17_l, align 4
  %lum0 = call float @rgb_lum(%struct.Vec3f %rgb)
  %lum1 = fmul float %lum0, %scale
  %lum_rgb = fmul float %lum1, f0x42D5B6BB ; back to photometric power units

  br label %dispatch
dispatch:
  %lum = phi float [ %lum_dense, %use_table ], [ %lum_rgb, %bake_rgb ]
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
  %old_pr = load ptr, ptr %f12, align 8
  call void @pbrt_pc2d_free(ptr %old_pr)
  call void @lml_free(ptr %old_pr)
  %img_pr = load ptr, ptr %f11, align 8
  %f7_pr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %tangent = load float, ptr %f6, align 4
  %aspect = load float, ptr %f7_pr, align 4
  %dist_pr = call ptr @direction_distribution(ptr %img_pr, i1 true, float %tangent, float %aspect)
  store ptr %dist_pr, ptr %f12, align 8
  %pw_pr = fmul float %lum, f0x40C90FDB
  store float %pw_pr, ptr %f15, align 4
  ret void

k_gonio:
  %old_gn = load ptr, ptr %f12, align 8
  call void @pbrt_pc2d_free(ptr %old_gn)
  call void @lml_free(ptr %old_gn)
  %img_gn = load ptr, ptr %f11, align 8
  %dist_gn = call ptr @direction_distribution(ptr %img_gn, i1 false, float 1.0, float 1.0)
  store ptr %dist_gn, ptr %f12, align 8
  %pw_gn = fmul float %lum, f0x41490FDB
  store float %pw_gn, ptr %f15, align 4
  ret void

k_portal:
  %pt_points = load ptr, ptr %f13, align 8
  %pt_image = load ptr, ptr %f11, align 8
  %pt_inv = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1, i32 1
  %old_pt = load ptr, ptr %f12, align 8
  call void @lml_free(ptr %old_pt)
  %pt = call ptr @pbrt_portal_init(ptr %pt_points, ptr %pt_image, ptr %pt_inv)
  store ptr %pt, ptr %f12, align 8
  store float %rad, ptr %f6, align 4
  %r2_pt = fmul float %rad, %rad
  %k_pt = fmul float f0x41490FDB, %r2_pt
  %pw_pt = fmul float %lum, %k_pt
  store float %pw_pt, ptr %f15, align 4
  ret void

k_point:
  %pw_p = fmul float %lum, f0x41490FDB ; 4*pi
  store float %pw_p, ptr %f15, align 4
  ret void

k_spot:
  %pw_s = fmul float %lum, f0x40C90FDB ; ~2*pi
  store float %pw_s, ptr %f15, align 4
  ret void

k_distant:
  store float %rad, ptr %f6, align 4
  %r2_d = fmul float %rad, %rad
  %pr2_d = fmul float f0x40490FDB, %r2_d
  %pw_d = fmul float %lum, %pr2_d
  store float %pw_d, ptr %f15, align 4
  ret void

k_unif_inf:
  store float %rad, ptr %f6, align 4
  %r2_u = fmul float %rad, %rad
  %k_u = fmul float f0x421DE9E6, %r2_u ; 4*pi^2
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
  %face_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %face = load i32, ptr %face_p, align 4
  %valid_face = icmp ult i32 %face, %nt
  br i1 %valid_face, label %ka_measure, label %ka_empty
ka_measure:
  %area = call float @pbrt_tri_area(ptr %mp, i32 %face)
  store float %area, ptr %f6, align 4
  br label %ka_power
ka_power:
  %measure = phi float [ %area, %ka_measure ], [ %sh_area, %ka_shape ]
  %ts = load i32, ptr %f9, align 4
  %ts_b = and i32 %ts, 1
  %is_ts = icmp ne i32 %ts_b, 0
  %ts_m = select i1 %is_ts, float 2.0, float 1.0
  %p0_a = fmul float %lum, %measure
  %p1_a = fmul float %p0_a, f0x40490FDB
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
  %db = mul i64 %npix, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %darr = call ptr @lml_alloc(i64 %db)
  %rs_b = shl i64 %h64, 3
  %rm_b = mul i64 %h64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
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
  %pc2_sz_p = getelementptr %struct.PiecewiseConstant2D, ptr null, i64 1
  %pc2_sz = ptrtoint ptr %pc2_sz_p to i64
  %pc2_full = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pc2_sz)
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
  %npix_d = sitofp i64 %npix to double
  %avg_d = fdiv double %dsum_d, %npix_d
  %avg = fptrunc double %avg_d to float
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
  %pc2_comp = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pc2_sz)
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
  ; Both pc2_full and pc2_comp now have packed_pix ({r,g,b,weight}); free raw img->pix (saves 50-200 MB!)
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
  %pw1 = fmul float %pw0, f0x42D5B6BB
  %pw2 = fmul float %pw1, f0x421DE9E6 ; 4*pi^2
  %pw_i = fmul float %pw2, %r2_i
  store float %pw_i, ptr %f15, align 4
  ret void

done:
  ret void
}

define dso_local void @pbrt_light_free(ptr %light) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %kind = load i32, ptr %f0, align 4
  %is_area = icmp eq i32 %kind, 3
  br i1 %is_area, label %done, label %chk_inf
chk_inf:
  %pc2a = load ptr, ptr %f12, align 8
  %ha = icmp ne ptr %pc2a, null
  br i1 %ha, label %fi_a, label %chk_inf2
fi_a:
  %flat = icmp eq i32 %kind, 8
  br i1 %flat, label %release, label %unpack
unpack:
  call void @pbrt_pc2d_free(ptr %pc2a)
  br label %release
release:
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

; v4 ImageLe samples the returned UV, not the CDF offset or the direction
; converted back to UV. The packed texels may be the only remaining copy.
define dso_local <4 x float> @pbrt_image_infinite_le_uv(ptr captures(none) %light, ptr captures(none) %map, %struct.Vec2f %uv, <4 x float> %lams) nounwind memory(read) {
entry:
  %ip = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %img = load ptr, ptr %ip, align 8
  %missing = icmp eq ptr %img, null
  br i1 %missing, label %black, label %check
black:
  ret <4 x float> zeroinitializer
check:
  %has_map = icmp ne ptr %map, null
  br i1 %has_map, label %lookup, label %eval
lookup:
  %slot = getelementptr %struct.PiecewiseConstant2D, ptr %map, i64 0, i32 11
  %pack = load ptr, ptr %slot, align 8
  br label %eval
eval:
  %packed = phi ptr [ %pack, %lookup ], [ null, %check ]
  %sp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %scale = load float, ptr %sp, align 4
  %L = call <4 x float> @pbrt_image_le_uv(ptr %img, ptr %packed, i1 true, float %scale, %struct.Vec2f %uv, <4 x float> %lams)
  ret <4 x float> %L
}

define dso_local <4 x float> @pbrt_image_le_uv(ptr captures(none) %img, ptr captures(none) %packed, i1 %oct, float %scale, %struct.Vec2f %uv, <4 x float> %lams) nounwind memory(read) {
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
  ; In [0,1] the upper endpoint can index exactly w or h. Mirror x
  ; first, then y as in v4 RemapPixelCoords (including the (1,1) corner).
  ; Projection lights use clamp, not octahedral wrap.
  %wm1 = sub i32 %w, 1
  %hm1 = sub i32 %h, 1
  %x0 = call i32 @safe_fptosi_clamped(float %xf, i32 %w)
  %y0 = call i32 @safe_fptosi_clamped(float %yf, i32 %h)
  %uend = icmp eq i32 %x0, %w
  %vend = icmp eq i32 %y0, %h
  %seam = or i1 %uend, %vend
  br i1 %seam, label %wrap, label %texel
wrap:
  %x1 = select i1 %uend, i32 %wm1, i32 %x0
  %y1 = select i1 %vend, i32 %hm1, i32 %y0
  %rev_x = sub i32 %wm1, %x1
  %rev_y = sub i32 %hm1, %y1
  %corner = and i1 %uend, %vend
  %tall = icmp sgt i32 %h, 1
  %corner_y = zext i1 %tall to i32
  %mirror_y = select i1 %corner, i32 %corner_y, i32 %rev_y
  %flip_x = and i1 %oct, %vend
  %flip_y = and i1 %oct, %uend
  %x2 = select i1 %flip_x, i32 %rev_x, i32 %x1
  %y2 = select i1 %flip_y, i32 %mirror_y, i32 %y1
  br label %texel
texel:
  %ix = phi i32 [ %x0, %go ], [ %x2, %wrap ]
  %iy = phi i32 [ %y0, %go ], [ %y2, %wrap ]
  %has_pack = icmp ne ptr %packed, null
  br i1 %has_pack, label %read_pack, label %read_image
read_pack:
  %xpk = zext i32 %ix to i64
  %ypk = zext i32 %iy to i64
  %wpk = zext i32 %w to i64
  %rowpk = mul i64 %ypk, %wpk
  %idxpk = add i64 %rowpk, %xpk
  %pixel = call <4 x float> @pc2d_read_packed(ptr %packed, i64 %idxpk)
  %rpk = extractelement <4 x float> %pixel, i32 0
  %gpk = extractelement <4 x float> %pixel, i32 1
  %bpk = extractelement <4 x float> %pixel, i32 2
  %rgbpk = call %struct.Vec3f @pbrt_vec3_make(float %rpk, float %gpk, float %bpk)
  br label %illuminate
read_image:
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
  %rs = call float @pbrt_image_get_channel(ptr %img, i32 %ix, i32 %iy, i32 0, i32 3)
  %gs = call float @pbrt_image_get_channel(ptr %img, i32 %ix, i32 %iy, i32 1, i32 3)
  %bs = call float @pbrt_image_get_channel(ptr %img, i32 %ix, i32 %iy, i32 2, i32 3)
  br label %got_rgb
got_rgb:
  %r0 = phi float [ %rh, %fast_ld16 ], [ %rf, %fast_ld32 ], [ %rs, %slow_ld ]
  %g0 = phi float [ %gh, %fast_ld16 ], [ %gf, %fast_ld32 ], [ %gs, %slow_ld ]
  %b0 = phi float [ %bh, %fast_ld16 ], [ %bf, %fast_ld32 ], [ %bs, %slow_ld ]
  %r_ok0 = fcmp ogt float %r0, 0.0
  %r_ok1 = fcmp olt float %r0, f0x7F800000
  %r_ok = and i1 %r_ok0, %r_ok1
  %r = select i1 %r_ok, float %r0, float 0.0
  %g_ok0 = fcmp ogt float %g0, 0.0
  %g_ok1 = fcmp olt float %g0, f0x7F800000
  %g_ok = and i1 %g_ok0, %g_ok1
  %g = select i1 %g_ok, float %g0, float 0.0
  %b_ok0 = fcmp ogt float %b0, 0.0
  %b_ok1 = fcmp olt float %b0, f0x7F800000
  %b_ok = and i1 %b_ok0, %b_ok1
  %b = select i1 %b_ok, float %b0, float 0.0
  %raw = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  br label %illuminate
illuminate:
  %rgb = phi %struct.Vec3f [ %raw, %got_rgb ], [ %rgbpk, %read_pack ]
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
  %kind = load i32, ptr %f0, align 4
  %scale = load float, ptr %f3, align 4
  %is_unif = icmp eq i32 %kind, 4
  br i1 %is_unif, label %do_unif, label %chk_img
do_unif:
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %spec = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vs = call <4 x float> @splat4(float %scale)
  %res_u = fmul <4 x float> %spec, %vs
  ret <4 x float> %res_u
chk_img:
  %is_img5 = icmp eq i32 %kind, 5
  %is_img8 = icmp eq i32 %kind, 8
  br i1 %is_img8, label %portal, label %other
portal:
  %sample = call %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f %ray_d, i1 false, i1 true, i1 false)
  %pl = call <4 x float> @portal_radiance(ptr %light, %struct.PortalSample %sample, <4 x float> %lams)
  ret <4 x float> %pl
other:
  br i1 %is_img5, label %do_img, label %ret0
do_img:
  %minv = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %minv, %struct.Vec3f %ray_d)
  %wl = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl0)
  %uv = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl)
  %f12_le = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13_le = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %pc2_c_le = load ptr, ptr %f13_le, align 8
  %pc2_f_le = load ptr, ptr %f12_le, align 8
  %has_c_le = icmp ne ptr %pc2_c_le, null
  %pc2_le = select i1 %has_c_le, ptr %pc2_c_le, ptr %pc2_f_le
  %res_i = call <4 x float> @pbrt_image_infinite_le_uv(ptr %light, ptr %pc2_le, %struct.Vec2f %uv, <4 x float> %lams)
  ret <4 x float> %res_i
ret0:
  ret <4 x float> zeroinitializer
}

define internal %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f %ref, %struct.Vec2f %u, %struct.Vec3f %w, i1 %draw, i1 %full, i1 %origin_pdf) nounwind memory(read) {
entry:
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %data = load ptr, ptr %f12, align 8
  %points = load ptr, ptr %f13, align 8
  %q = call %struct.PortalSample @pbrt_portal_query(ptr %data, ptr %points, %struct.Vec3f %ref, %struct.Vec2f %u, %struct.Vec3f %w, i1 %draw, i1 %full, i1 %origin_pdf)
  ret %struct.PortalSample %q
}

define internal <4 x float> @portal_radiance(ptr %light, %struct.PortalSample %q, <4 x float> %lams) nounwind memory(read) {
entry:
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %image = load ptr, ptr %f11, align 8
  %scale = load float, ptr %f3, align 4
  %color = extractvalue %struct.PortalSample %q, 2
  %spec = call <4 x float> @pbrt_image_illuminant(ptr %image, %struct.Vec3f %color, <4 x float> %lams)
  %v = call <4 x float> @splat4(float %scale)
  %res = fmul <4 x float> %spec, %v
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_light_le_ray(ptr %light, %struct.Vec3f %ray_o, %struct.Vec3f %ray_d, <4 x float> %lams) nounwind memory(read) {
entry:
  %kind = load i32, ptr %light, align 4
  %portal = icmp eq i32 %kind, 8
  br i1 %portal, label %window, label %std_le
window:
  %portal_dir = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ray_d)
  %sample = call %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f %ray_o, %struct.Vec2f zeroinitializer, %struct.Vec3f %portal_dir, i1 false, i1 false, i1 false)
  %l = call <4 x float> @portal_radiance(ptr %light, %struct.PortalSample %sample, <4 x float> %lams)
  ret <4 x float> %l
std_le:
  %r = tail call <4 x float> @pbrt_light_le(ptr %light, %struct.Vec3f %ray_d, <4 x float> %lams)
  ret <4 x float> %r
}

define dso_local float @pbrt_portal_emission_pdf(ptr %light, %struct.Vec3f %wi) nounwind memory(read) {
entry:
  %q = call %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f %wi, i1 false, i1 true, i1 false)
  %pdf = extractvalue %struct.PortalSample %q, 1
  ret float %pdf
}

; CPU v4: ctx.p() + wi * (2 * sceneRadius), with a rounded displacement.
define internal %struct.Vec3f @infinite_light_point(%struct.Vec3f %ref, %struct.Vec3f %wi, float %radius) nounwind memory(none) alwaysinline {
entry:
  %dist = fmul float 2.0, %radius
  %rx = extractvalue %struct.Vec3f %ref, 0
  %ry = extractvalue %struct.Vec3f %ref, 1
  %rz = extractvalue %struct.Vec3f %ref, 2
  %wx = extractvalue %struct.Vec3f %wi, 0
  %wy = extractvalue %struct.Vec3f %wi, 1
  %wz = extractvalue %struct.Vec3f %wi, 2
  %dx = fmul float %wx, %dist
  %px = fadd float %rx, %dx
  %dy = fmul float %wy, %dist
  %py = fadd float %ry, %dy
  %dz = fmul float %wz, %dist
  %pz = fadd float %rz, %dz
  %r = call %struct.Vec3f @pbrt_vec3_make(float %px, float %py, float %pz)
  ret %struct.Vec3f %r
}

define dso_local %struct.LightLiSample @pbrt_portal_sample(ptr %light, %struct.Vec3f %ref, %struct.Vec2f %u, <4 x float> %lams, i1 %full) nounwind memory(read) {
entry:
  %q = call %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f %ref, %struct.Vec2f %u, %struct.Vec3f zeroinitializer, i1 true, i1 %full, i1 false)
  %pdf = extractvalue %struct.PortalSample %q, 1
  %ok = fcmp ogt float %pdf, 0.0
  br i1 %ok, label %emit, label %fail
fail:
  ret %struct.LightLiSample zeroinitializer
emit:
  %wi = extractvalue %struct.PortalSample %q, 0
  %L = call <4 x float> @portal_radiance(ptr %light, %struct.PortalSample %q, <4 x float> %lams)
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %rad = load float, ptr %f6, align 4
  %p = call %struct.Vec3f @infinite_light_point(%struct.Vec3f %ref, %struct.Vec3f %wi, float %rad)
  %r0 = insertvalue %struct.LightLiSample zeroinitializer, <4 x float> %L, 0
  %r1 = insertvalue %struct.LightLiSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.LightLiSample %r1, float %pdf, 2
  %r3 = insertvalue %struct.LightLiSample %r2, %struct.Vec3f %p, 3
  %r = insertvalue %struct.LightLiSample %r3, i32 1, 5
  ret %struct.LightLiSample %r
}

; Evaluate diffuse area emission (textured RGBIlluminantSpectrum with v-flip and ClampZero, or constant/baked).
define internal <4 x float> @area_eval_emission(ptr captures(none) %light, %struct.Vec2f %uv, <4 x float> %lams) nounwind memory(read) {
entry:
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %scale = load float, ptr %f3, align 4
  %img = load ptr, ptr %f11, align 8
  %has_img = icmp ne ptr %img, null
  br i1 %has_img, label %textured, label %constant
textured:
  %u = extractvalue %struct.Vec2f %uv, 0
  %v0 = extractvalue %struct.Vec2f %uv, 1
  %v = fsub float 1.0, %v0
  %raw = call %struct.Vec3f @pbrt_image_bilerp_rgb(ptr %img, float %u, float %v, i32 1)
  %r0 = extractvalue %struct.Vec3f %raw, 0
  %g0 = extractvalue %struct.Vec3f %raw, 1
  %b0 = extractvalue %struct.Vec3f %raw, 2
  %r = call float @fmax_z(float %r0, float 0.0)
  %g = call float @fmax_z(float %g0, float 0.0)
  %b = call float @fmax_z(float %b0, float 0.0)
  %clamped = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %tspec = call <4 x float> @pbrt_image_illuminant(ptr %img, %struct.Vec3f %clamped, <4 x float> %lams)
  %tvs = call <4 x float> @splat4(float %scale)
  %tres = fmul <4 x float> %tspec, %tvs
  ret <4 x float> %tres
constant:
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %spec = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vs = call <4 x float> @splat4(float %scale)
  %res = fmul <4 x float> %spec, %vs
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_light_area_l(ptr %light, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.Vec3f %w, <4 x float> %lams) nounwind memory(read) {
entry:
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %ts_raw = load i32, ptr %f9, align 4
  %ts = and i32 %ts_raw, 1
  %dn = call float @pbrt_dot_normal(%struct.Vec3f %w, %struct.Vec3f %n)
  %is_ts = icmp ne i32 %ts, 0
  %front = fcmp oge float %dn, 0.0
  %ok = or i1 %is_ts, %front
  br i1 %ok, label %emit, label %ret0
emit:
  %res = tail call <4 x float> @area_eval_emission(ptr %light, %struct.Vec2f %uv, <4 x float> %lams)
  ret <4 x float> %res
ret0:
  ret <4 x float> zeroinitializer
}

; ============================================================================
; Light::SampleLi & Light::PDF_Li
; ============================================================================

declare float @pbrt_shape_area(ptr) nounwind memory(read)
declare %struct.Bounds3f @pbrt_shape_bounds(ptr) nounwind memory(read)
declare %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr) nounwind memory(read)
declare float @pbrt_shape_emitter_pdf(ptr, %struct.Vec2f, float) nounwind memory(read)
declare float @pbrt_sphere_cone(ptr captures(none), %struct.Vec3f, %struct.Vec2f, ptr captures(none), ptr captures(none), ptr captures(none), ptr captures(none)) nounwind memory(argmem: readwrite)
declare i32 @pbrt_shape_sample_emitter(ptr, %struct.Vec2f, ptr, ptr, ptr, ptr) nounwind
declare i32 @pbrt_shape_sample_emitter_pdf(ptr, %struct.Vec2f, ptr, ptr, ptr, ptr, ptr) nounwind

; Both PDF_Li and PDF_Le evaluate the density at the interaction's stored UV.
define dso_local float @pbrt_area_pdf(ptr %light, %struct.Vec2f %st) nounwind memory(read) {
entry:
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %area = load float, ptr %f6, align 4
  %sh = load ptr, ptr %f13, align 8
  %positive = fcmp ogt float %area, 0.0
  br i1 %positive, label %valid, label %empty
empty:
  ret float 0.0
valid:
  %mesh = icmp eq ptr %sh, null
  br i1 %mesh, label %tri, label %shape
tri:
  %inv = fdiv float 1.0, %area
  ret float %inv
shape:
  %pdf = call float @pbrt_shape_emitter_pdf(ptr %sh, %struct.Vec2f %st, float %area)
  ret float %pdf
}

define dso_local float @pbrt_sample_area_pdf(ptr %light, ptr %meshes, %struct.Vec2f %u, float %u_tri, ptr %pt_a, ptr %pn_a, ptr captures(none) %err, ptr captures(none) %out_uv) nounwind {
entry:
  %r = call { float, float } @area_position(ptr %light, ptr %meshes, %struct.Vec2f %u, float %u_tri, ptr %pt_a, ptr %pn_a, ptr %err, ptr %out_uv, i1 false, i1 false, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer)
  %density = extractvalue { float, float } %r, 0
  ret float %density
}

; Return {sampled area PDF, shape-conditioned directional PDF or zero}.
; Emitted rays and area-only estimators do not have a reference point.
define internal { float, float } @area_position(ptr %light, ptr %meshes, %struct.Vec2f %u, float %u_tri, ptr %pt_a, ptr %pn_a, ptr captures(none) %err, ptr captures(none) %out_uv, i1 %direct, i1 %incident, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n) nounwind {
entry:
  %uv_a = alloca %struct.Vec2f, align 4
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f8 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9

  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %mid = load i32, ptr %f8, align 4
  %ts = load i32, ptr %f9, align 4

  %pdf_ptr = alloca float, align 4
  %tot_area = load float, ptr %f6, align 4
  %positive = fcmp ogt float %tot_area, 0.0
  %den = select i1 %positive, float %tot_area, float 1.0
  %uniform = fdiv float 1.0, %den
  %initial = select i1 %positive, float %uniform, float 0.0
  store float %initial, ptr %pdf_ptr, align 4
  %shape = load ptr, ptr %f13, align 8
  %shape_ok = icmp ne ptr %shape, null
  br i1 %shape_ok, label %sa_shape, label %sa_mesh
sa_shape:
  br i1 %direct, label %sa_kind, label %sa_surface
sa_kind:
  %kind = load i32, ptr %shape, align 4
  %patch = icmp eq i32 %kind, 3
  %project_patch = and i1 %patch, %incident
  br i1 %project_patch, label %sa_rect, label %sa_cone
sa_rect:
  %extra = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %data = load ptr, ptr %extra, align 8
  %rect = call { %struct.Vec3f, %struct.Vec2f, float } @pbrt_patch_incident(ptr %data, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, %struct.Vec3f zeroinitializer, i1 true)
  %rect_pdf = extractvalue { %struct.Vec3f, %struct.Vec2f, float } %rect, 2
  %by_area = fcmp olt float %rect_pdf, 0.0
  br i1 %by_area, label %sa_surface, label %sa_density
sa_density:
  %rect_ok = fcmp ogt float %rect_pdf, 0.0
  br i1 %rect_ok, label %sa_rect_uv, label %fail
sa_rect_uv:
  ; Keep the projected point and the exact endpoint error from v4's
  ; Interaction(Point3f, ...). Interpolate ST and orientation at its UV.
  %rect_p = extractvalue { %struct.Vec3f, %struct.Vec2f, float } %rect, 0
  %rect_uv = extractvalue { %struct.Vec3f, %struct.Vec2f, float } %rect, 1
  %rect_face = call i32 @pbrt_shape_sample_emitter(ptr %shape, %struct.Vec2f %rect_uv, ptr %pt_a, ptr %pn_a, ptr %uv_a, ptr %err)
  store %struct.Vec3f %rect_p, ptr %pt_a, align 4
  store %struct.Vec3f zeroinitializer, ptr %err, align 4
  br label %sa_shading
sa_cone:
  %cone = call float @pbrt_sphere_cone(ptr %shape, %struct.Vec3f %ref_p, %struct.Vec2f %u, ptr %pt_a, ptr %pn_a, ptr %uv_a, ptr %err)
  %outside = fcmp ogt float %cone, 0.0
  br i1 %outside, label %sa_shading, label %sa_surface
sa_surface:
  %sample_face = call i32 @pbrt_shape_sample_emitter_pdf(ptr %shape, %struct.Vec2f %u, ptr %pt_a, ptr %pn_a, ptr %uv_a, ptr %err, ptr %pdf_ptr)
  br label %sa_shading
sa_shading:
  %face = phi i32 [ 0, %sa_cone ], [ %sample_face, %sa_surface ], [ %rect_face, %sa_rect_uv ]
  %shape_pdf = phi float [ %cone, %sa_cone ], [ 0.0, %sa_surface ], [ %rect_pdf, %sa_rect_uv ]
  %sflags = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  br label %sa_point
sa_mesh:
  %bad_a0 = fcmp ule float %tot_area, 0.0
  br i1 %bad_a0, label %fail, label %sa_pick
sa_pick:
  %face_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %tri = load i32, ptr %face_p, align 4
  %mid64 = sext i32 %mid to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %mf8p_a = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 8
  br i1 %incident, label %sa_spherical, label %sa_uniform
sa_spherical:
  %projected = call { %struct.Vec3f, float } @pbrt_tri_spherical(ptr %mp, i32 %tri, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, %struct.Vec3f zeroinitializer, i1 true)
  %coords = extractvalue { %struct.Vec3f, float } %projected, 0
  %conditional = extractvalue { %struct.Vec3f, float } %projected, 1
  %stable = fcmp ogt float %conditional, 0.0
  br i1 %stable, label %sa_interp, label %sa_uniform
sa_uniform:
  %flat = call %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f %u)
  br label %sa_interp
sa_interp:
  %bary = phi %struct.Vec3f [ %coords, %sa_spherical ], [ %flat, %sa_uniform ]
  %cond_pdf = phi float [ %conditional, %sa_spherical ], [ 0.0, %sa_uniform ]
  %tex_face = call i32 @pbrt_tri_face_index(ptr %mp, i32 %tri)
  %face_area = call float @pbrt_tri_point_uv(ptr %mp, i32 %tri, %struct.Vec3f %bary, ptr %pt_a, ptr %pn_a, ptr %uv_a, ptr %err)
  br label %sa_point
sa_point:
  %tidx = phi i32 [ %tex_face, %sa_interp ], [ %face, %sa_shading ]
  %flags = phi ptr [ %mf8p_a, %sa_interp ], [ %sflags, %sa_shading ]
  %direction_pdf = phi float [ %cond_pdf, %sa_interp ], [ %shape_pdf, %sa_shading ]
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
  %save_uv = icmp ne ptr %out_uv, null
  br i1 %save_uv, label %sa_store_uv, label %sa_ret
sa_store_uv:
  %uv_out = load %struct.Vec2f, ptr %uv_a, align 4
  store %struct.Vec2f %uv_out, ptr %out_uv, align 4
  br label %sa_ret
sa_ret:
  %j = load float, ptr %pdf_ptr, align 4
  %r0 = insertvalue { float, float } poison, float %j, 0
  %r = insertvalue { float, float } %r0, float %direction_pdf, 1
  ret { float, float } %r
fail:
  ret { float, float } zeroinitializer
}

; Path pairs the projected triangle with pbrt_path_area_pdf at continuation
; hits. BDPT uses the same incident proposal but the full infinite-light PDF
; and carries the sampled endpoint normal into its reverse path densities.
define dso_local float @pbrt_spot_falloff(float %ct, float %a, float %b) nounwind memory(none) {
entry:
  %below = fcmp ult float %ct, %a
  %above = fcmp oge float %ct, %b
  %outside = or i1 %below, %above
  br i1 %outside, label %endpoint, label %penumbra
endpoint:
  %bound = select i1 %below, float 0.0, float 1.0
  ret float %bound
penumbra:
  %offset = fsub float %ct, %a
  %width = fsub float %b, %a
  %t = fdiv float %offset, %width
  %t2 = fmul float %t, %t
  %twice = fmul float 2.0, %t
  %factor = fsub float 3.0, %twice
  %result = fmul float %t2, %factor
  ret float %result
}

define dso_local %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams) nounwind {
entry:
  %r = tail call %struct.LightLiSample @sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 1, i1 true, ptr null, ptr null)
  ret %struct.LightLiSample %r
}

define dso_local %struct.LightLiSample @pbrt_light_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 %allow_inc) nounwind {
entry:
  %r = tail call %struct.LightLiSample @sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 %allow_inc, i1 false, ptr null, ptr null)
  ret %struct.LightLiSample %r
}

; VolPath needs the same incident distribution as Path (allow incomplete
; PDFs), but also the interaction at the sampled light, as in BDPT.
define dso_local %struct.LightLiSample @pbrt_volpath_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, ptr captures(none) %out_n, ptr captures(none) %out_err) nounwind {
entry:
  store %struct.Vec3f zeroinitializer, ptr %out_err, align 4
  store %struct.Vec3f zeroinitializer, ptr %out_n, align 4
  %r = tail call %struct.LightLiSample @sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 1, i1 true, ptr %out_n, ptr %out_err)
  ret %struct.LightLiSample %r
}

define dso_local %struct.LightLiSample @pbrt_bdpt_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, ptr captures(none) %out_n, ptr captures(none) %out_err) nounwind {
entry:
  store %struct.Vec3f zeroinitializer, ptr %out_err, align 4
  store %struct.Vec3f zeroinitializer, ptr %out_n, align 4
  %r = tail call %struct.LightLiSample @sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 0, i1 true, ptr %out_n, ptr %out_err)
  ret %struct.LightLiSample %r
}

define internal %struct.LightLiSample @sample_li(ptr %light, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f %u, float %u_tri, <4 x float> %lams, i32 %allow_inc, i1 %incident, ptr captures(none) %out_n, ptr captures(none) %out_err) nounwind {
entry:
  %pt_a = alloca %struct.Vec3f, align 4
  %pn_a = alloca %struct.Vec3f, align 4
  %err_a = alloca %struct.Vec3f, align 4
  %uv_a = alloca %struct.Vec2f, align 4
  %map_pdf = alloca float, align 4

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
  %thf = load float, ptr %f6, align 4
  %asp = load float, ptr %f7, align 4
  %uv_pr = call %struct.Vec2f @pbrt_projection_uv(%struct.Vec3f %wl_pr0, float %thf, float %asp)
  %u_pr = extractvalue %struct.Vec2f %uv_pr, 0
  %inside_pr = fcmp oge float %u_pr, 0.0
  br i1 %inside_pr, label %spr_img, label %fail
spr_img:
  %img_pr = load ptr, ptr %f11, align 8
  %no_ipr = icmp eq ptr %img_pr, null
  br i1 %no_ipr, label %fail, label %spr_emit
spr_emit:
  %I_pr = call <4 x float> @pbrt_image_le_uv(ptr %img_pr, ptr null, i1 false, float %scale, %struct.Vec2f %uv_pr, <4 x float> %lams)
  %vd2_pr = call <4 x float> @splat4(float %d2_pr)
  %L_pr = fdiv <4 x float> %I_pr, %vd2_pr
  %black_pr = call i32 @pbrt_spec_is_black(<4 x float> %L_pr)
  %dark_pr = icmp ne i32 %black_pr, 0
  br i1 %dark_pr, label %fail, label %spr_return
spr_return:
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
  %nwi_gn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_gn)
  %mi_gn = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl_gn = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_gn, %struct.Vec3f %nwi_gn)
  %gmult = call float @pbrt_gonio_value(ptr %img_gn, %struct.Vec3f %wl_gn)
  %spec_gn = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsc_gn = call <4 x float> @splat4(float %scale)
  %vg_gn = call <4 x float> @splat4(float %gmult)
  %base_gn = fmul <4 x float> %vsc_gn, %spec_gn
  %I_gn = fmul <4 x float> %base_gn, %vg_gn
  %vd2_gn = call <4 x float> @splat4(float %d2_gn)
  %L_gn = fdiv <4 x float> %I_gn, %vd2_gn
  %rgn0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_gn, 0
  %rgn1 = insertvalue %struct.LightLiSample %rgn0, %struct.Vec3f %wi_gn, 1
  %rgn2 = insertvalue %struct.LightLiSample %rgn1, float 1.0, 2
  %rgn3 = insertvalue %struct.LightLiSample %rgn2, %struct.Vec3f %pos_gn, 3
  %rgn4 = insertvalue %struct.LightLiSample %rgn3, i32 1, 4
  %rgn5 = insertvalue %struct.LightLiSample %rgn4, i32 1, 5
  ret %struct.LightLiSample %rgn5

s_portal:
  %ptl_sample = call %struct.LightLiSample @pbrt_portal_sample(ptr %light, %struct.Vec3f %ref_p, %struct.Vec2f %u, <4 x float> %lams, i1 false)
  ret %struct.LightLiSample %ptl_sample

s_point:
  %pos_p = load %struct.Vec3f, ptr %f4, align 4
  %dv_p = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pos_p, %struct.Vec3f %ref_p)
  %d2_p = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_p)
  %z_p = fcmp ole float %d2_p, 0.0
  br i1 %z_p, label %fail, label %sp_ok
sp_ok:
  %wi_p = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_p)
  %spec_p = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  ; CPU v4 rounds emitted intensity before inverse-square attenuation.
  %vsc_p = call <4 x float> @splat4(float %scale)
  %I_p = fmul <4 x float> %vsc_p, %spec_p
  %vd2_p = call <4 x float> @splat4(float %d2_p)
  %L_p = fdiv <4 x float> %I_p, %vd2_p
  %rp0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_p, 0
  %rp1 = insertvalue %struct.LightLiSample %rp0, %struct.Vec3f %wi_p, 1
  %rp2 = insertvalue %struct.LightLiSample %rp1, float 1.0, 2
  %rp3 = insertvalue %struct.LightLiSample %rp2, %struct.Vec3f %pos_p, 3
  %rp4 = insertvalue %struct.LightLiSample %rp3, i32 1, 4
  %rp5 = insertvalue %struct.LightLiSample %rp4, i32 1, 5
  ret %struct.LightLiSample %rp5

s_spot:
  %pos_s = load %struct.Vec3f, ptr %f4, align 4
  %c_tot = load float, ptr %f6, align 4
  %c_fall = load float, ptr %f7, align 4
  %dv_s = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pos_s, %struct.Vec3f %ref_p)
  %d2_s = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv_s)
  %z_s = fcmp ole float %d2_s, 0.0
  br i1 %z_s, label %fail, label %ss_chk
ss_chk:
  %wi_s = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv_s)
  %nwi_s = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_s)
  %mi_sp = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl_sp0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_sp, %struct.Vec3f %nwi_s)
  %wl_sp = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl_sp0)
  %ct_s = extractvalue %struct.Vec3f %wl_sp, 2
  %fall = call float @pbrt_spot_falloff(float %ct_s, float %c_tot, float %c_fall)
  %lit = fcmp ogt float %fall, 0.0
  br i1 %lit, label %ss_fall, label %fail
ss_fall:
  %spec_s = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %sf0 = fmul float %scale, %fall
  %vsf = call <4 x float> @splat4(float %sf0)
  %I_s = fmul <4 x float> %vsf, %spec_s
  %vd2_s = call <4 x float> @splat4(float %d2_s)
  %L_s = fdiv <4 x float> %I_s, %vd2_s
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
  %pl_d = call %struct.Vec3f @infinite_light_point(%struct.Vec3f %ref_p, %struct.Vec3f %wi_d, float %rad_d)
  %spec_d = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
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
  %ap = call { float, float } @area_position(ptr %light, ptr %meshes, %struct.Vec2f %u, float %u_tri, ptr %pt_a, ptr %pn_a, ptr %err_a, ptr %uv_a, i1 true, i1 %incident, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n)
  %pos_pdf = extractvalue { float, float } %ap, 0
  %dir_pdf = extractvalue { float, float } %ap, 1
  %valid_a = fcmp ogt float %pos_pdf, 0.0
  br i1 %valid_a, label %sa_dist, label %fail
sa_dist:
  %pl_a = load %struct.Vec3f, ptr %pt_a, align 4
  %nl_a = load %struct.Vec3f, ptr %pn_a, align 4
  %dv_a = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pl_a, %struct.Vec3f %ref_p)
  %d2_a = call float @pbrt_shading_dot(%struct.Vec3f %dv_a, %struct.Vec3f %dv_a)
  %z_a = fcmp ole float %d2_a, 0.0
  br i1 %z_a, label %fail, label %sa_eval
sa_eval:
  %wi_a = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %dv_a)
  %nwi_a = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_a)
  %cos_l = call float @pbrt_dot_normal(%struct.Vec3f %nwi_a, %struct.Vec3f %nl_a)
  %ts_b0 = and i32 %ts, 1
  %is_ts = icmp ne i32 %ts_b0, 0
  %abs_cl = call float @llvm.fabs.f32(float %cos_l)
  %vis_a = select i1 %is_ts, float %abs_cl, float %cos_l
  %back_a = fcmp ole float %vis_a, 0.0
  br i1 %back_a, label %fail, label %sa_ok
sa_ok:
  %save_normal = icmp ne ptr %out_n, null
  br i1 %save_normal, label %sa_normal, label %sa_density
sa_normal:
  %pe_a = load %struct.Vec3f, ptr %err_a, align 4
  store %struct.Vec3f %pe_a, ptr %out_err, align 4
  store %struct.Vec3f %nl_a, ptr %out_n, align 4
  br label %sa_density
sa_density:
  ; Convert only the fallback area sample; the projected PDF is already per sr.
  %jacobian_a = fdiv float %abs_cl, %d2_a
  %area_pdf = fdiv float %pos_pdf, %jacobian_a
  %projected = fcmp ogt float %dir_pdf, 0.0
  %pdf_a = select i1 %projected, float %dir_pdf, float %area_pdf
  %pdf_pos_a = fcmp ogt float %pdf_a, 0.0
  %pdf_fin_a = fcmp olt float %pdf_a, f0x7F800000
  %pdf_ok_a = and i1 %pdf_pos_a, %pdf_fin_a
  br i1 %pdf_ok_a, label %area_radiance, label %fail
area_radiance:
  %uv_val_a = load %struct.Vec2f, ptr %uv_a, align 4
  %L_a = call <4 x float> @area_eval_emission(ptr %light, %struct.Vec2f %uv_val_a, <4 x float> %lams)
  %la0 = extractelement <4 x float> %L_a, i32 0
  %la1 = extractelement <4 x float> %L_a, i32 1
  %la2 = extractelement <4 x float> %L_a, i32 2
  %la3 = extractelement <4 x float> %L_a, i32 3
  %nz0 = fcmp one float %la0, 0.0
  %nz1 = fcmp one float %la1, 0.0
  %nz2 = fcmp one float %la2, 0.0
  %nz3 = fcmp one float %la3, 0.0
  %nz01 = or i1 %nz0, %nz1
  %nz23 = or i1 %nz2, %nz3
  %la_nz = or i1 %nz01, %nz23
  br i1 %la_nz, label %sa_emit, label %fail
sa_emit:
  %ra0 = insertvalue %struct.LightLiSample poison, <4 x float> %L_a, 0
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
  %pl_u = call %struct.Vec3f @infinite_light_point(%struct.Vec3f %ref_p, %struct.Vec3f %wi_u, float %rad_u)
  %spec_u = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsu = call <4 x float> @splat4(float %scale)
  %L_u = fmul <4 x float> %spec_u, %vsu
  %ru0 = insertvalue %struct.LightLiSample undef, <4 x float> %L_u, 0
  %ru1 = insertvalue %struct.LightLiSample %ru0, %struct.Vec3f %wi_u, 1
  %ru2 = insertvalue %struct.LightLiSample %ru1, float f0x3DA2F983, 2 ; 1/(4*pi)
  %ru3 = insertvalue %struct.LightLiSample %ru2, %struct.Vec3f %pl_u, 3
  %ru4 = insertvalue %struct.LightLiSample %ru3, i32 0, 4
  %ru5 = insertvalue %struct.LightLiSample %ru4, i32 1, 5
  ret %struct.LightLiSample %ru5

s_img_inf:
  %pc2_f = load ptr, ptr %f12, align 8
  %pc2_c = load ptr, ptr %f13, align 8
  %use_c = icmp ne i32 %allow_inc, 0
  %pc2 = select i1 %use_c, ptr %pc2_c, ptr %pc2_f
  %bad_i = icmp eq ptr %pc2, null
  br i1 %bad_i, label %fail, label %si_eval
si_eval:
  %uv_i = call %struct.Vec2f @pbrt_pc2d_sample(ptr %pc2, %struct.Vec2f %u, ptr %map_pdf)
  %mpdf = load float, ptr %map_pdf, align 4
  %zp = fcmp ole float %mpdf, 0.0
  br i1 %zp, label %fail, label %si_ok
si_ok:
  %wl_i = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_i)
  %m_i = getelementptr %struct.Transform, ptr %f1, i64 0, i32 0
  %wi_i = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_i, %struct.Vec3f %wl_i)
  %pdf_i = fdiv float %mpdf, f0x41490FDB ; mapPDF / (4*pi)
  %L_i = call <4 x float> @pbrt_image_infinite_le_uv(ptr %light, ptr %pc2, %struct.Vec2f %uv_i, <4 x float> %lams)
  %rad_i = load float, ptr %f6, align 4
  %pl_i = call %struct.Vec3f @infinite_light_point(%struct.Vec3f %ref_p, %struct.Vec3f %wi_i, float %rad_i)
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

; MIS only. A light subpath may have been emitted outside the origin's
; visible window. Keep the direct-light PDF and ray visibility clipped.
define dso_local float @pbrt_light_infinite_origin_pdf(ptr %light, %struct.Vec3f %origin, %struct.Vec3f %wi) nounwind memory(read) {
entry:
  %kind = load i32, ptr %light, align 4
  %portal = icmp eq i32 %kind, 8
  br i1 %portal, label %window, label %regular
window:
  %q = call %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f %origin, %struct.Vec2f zeroinitializer, %struct.Vec3f %wi, i1 false, i1 false, i1 true)
  %pdf = extractvalue %struct.PortalSample %q, 1
  ret float %pdf
regular:
  %r = tail call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi, i32 0, %struct.Vec2f zeroinitializer)
  ret float %r
}

; The emitter stores the triangle index. A Ptex face ID may span several triangles.
; A face is a light. Only the integrator multiplies by its light PMF.
define dso_local float @pbrt_path_area_pdf(ptr captures(none) %light, ptr captures(none) %meshes, i32 %face, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec3f %hit_p, %struct.Vec3f %hit_n, %struct.Vec3f %wi, %struct.Vec2f %hit_uv) nounwind memory(read) {
entry:
  %mp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 8
  %mid = load i32, ptr %mp, align 4
  ; Mirror area_position: quadrics and patches have a shape rather than
  ; a face distribution. They can be the only geometry in the scene.
  %shape_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %shape = load ptr, ptr %shape_p, align 8
  %no_shape = icmp eq ptr %shape, null
  %has_index = icmp sge i32 %mid, 0
  %has_meshes = icmp ne ptr %meshes, null
  %valid_id = and i1 %has_index, %has_meshes
  %is_mesh = and i1 %valid_id, %no_shape
  br i1 %is_mesh, label %project, label %check_shape
check_shape:
  br i1 %no_shape, label %area, label %check_patch
check_patch:
  %kind = load i32, ptr %shape, align 4
  %patch = icmp eq i32 %kind, 3
  br i1 %patch, label %rectangle, label %area
rectangle:
  %extra = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %data = load ptr, ptr %extra, align 8
  %rect = call { %struct.Vec3f, %struct.Vec2f, float } @pbrt_patch_incident(ptr %data, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f zeroinitializer, %struct.Vec3f %hit_p, i1 false)
  %rect_pdf = extractvalue { %struct.Vec3f, %struct.Vec2f, float } %rect, 2
  %by_area = fcmp olt float %rect_pdf, 0.0
  br i1 %by_area, label %area, label %projected
projected:
  ret float %rect_pdf
project:
  %idx = sext i32 %mid to i64
  %mesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %idx
  %face_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %selected = load i32, ptr %face_p, align 4
  %nt_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %nt = load i32, ptr %nt_p, align 4
  %valid_tri = icmp ult i32 %selected, %nt
  br i1 %valid_tri, label %check_face, label %miss
check_face:
  %id = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %selected)
  %match = icmp eq i32 %face, %id
  br i1 %match, label %evaluate, label %miss
miss:
  ret float 0.0
evaluate:
  %result = call { %struct.Vec3f, float } @pbrt_tri_spherical(ptr %mesh, i32 %selected, %struct.Vec3f %ref_p, %struct.Vec3f %ref_n, %struct.Vec2f zeroinitializer, %struct.Vec3f %wi, i1 false)
  %conditional = extractvalue { %struct.Vec3f, float } %result, 1
  %stable = fcmp ogt float %conditional, 0.0
  br i1 %stable, label %weighted, label %area
weighted:
  ret float %conditional
area:
  %fallback = tail call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %ref_p, %struct.Vec3f %hit_p, %struct.Vec3f %hit_n, %struct.Vec3f %wi, i32 1, %struct.Vec2f %hit_uv)
  ret float %fallback
}

define dso_local float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %ref_p, %struct.Vec3f %hit_p, %struct.Vec3f %hit_n, %struct.Vec3f %wi, i32 %allow_inc, %struct.Vec2f %hit_uv) nounwind memory(read) {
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
  %ptl_sample = call %struct.PortalSample @portal_get(ptr %light, %struct.Vec3f %ref_p, %struct.Vec2f zeroinitializer, %struct.Vec3f %wi, i1 false, i1 false, i1 false)
  %ptl_pdf = extractvalue %struct.PortalSample %ptl_sample, 1
  ret float %ptl_pdf
p_area:
  %shape = load ptr, ptr %f13, align 8
  %has_shape = icmp ne ptr %shape, null
  br i1 %has_shape, label %p_cone, label %p_surface
p_cone:
  %shape_kind = load i32, ptr %shape, align 4
  %is_patch = icmp eq i32 %shape_kind, 3
  %cone = call float @pbrt_sphere_cone(ptr %shape, %struct.Vec3f %ref_p, %struct.Vec2f zeroinitializer, ptr null, ptr null, ptr null, ptr null)
  %outside = fcmp ogt float %cone, 0.0
  br i1 %outside, label %p_outside, label %p_surface
p_outside:
  ret float %cone
p_surface:
  %patch = phi i1 [ false, %p_area ], [ %is_patch, %p_cone ]
  %inv_area = call float @pbrt_area_pdf(ptr %light, %struct.Vec2f %hit_uv)
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %hit_p, %struct.Vec3f %ref_p)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv)
  %ac = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %hit_n)
  %jacobian = fdiv float %ac, %d2
  %standard_pdf = fdiv float %inv_area, %jacobian
  ; BilinearPatch::PDF multiplies by the inverse Jacobian.
  %ratio = fdiv float %d2, %ac
  %patch_pdf = fmul float %inv_area, %ratio
  %p_a = select i1 %patch, float %patch_pdf, float %standard_pdf
  %pdf_positive = fcmp ogt float %p_a, 0.0
  %pdf_finite = fcmp olt float %p_a, f0x7F800000
  %pdf_ok = and i1 %pdf_positive, %pdf_finite
  %r_a = select i1 %pdf_ok, float %p_a, float 0.0
  ret float %r_a
p_unif:
  %inc_u = icmp ne i32 %allow_inc, 0
  %r_u = select i1 %inc_u, float 0.0, float f0x3DA2F983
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
  %res = fdiv float %mp, f0x41490FDB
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
  %vn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v)
  %z1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %res = select i1 %ok, %struct.Vec3f %vn, %struct.Vec3f %z1
  ret %struct.Vec3f %res
}

declare float @llvm.vector.reduce.fmax.v4f32(<4 x float>)

; LightBase::LookupSpectrum forms a DenselySampledSpectrum before Bounds().
; Evaluate the same integers as emission, not max(R,G,B) or the product of
; independent polynomial and illuminant maxima. Only used at sampler build.
define internal float @lb_emission_peak(ptr captures(none) %light) nounwind memory(read) {
entry:
  %modep = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 17
  %mode = load i32, ptr %modep, align 4
  %slot = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 18
  %dense = icmp eq i32 %mode, 2
  br i1 %dense, label %tabulated, label %rgb
tabulated:
  %table = load ptr, ptr %slot, align 8
  %mp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 3
  %peak = load float, ptr %mp, align 4
  ret float %peak
rgb:
  %space = call ptr @pbrt_rgb_source_space(ptr %slot)
  %baked = icmp eq i32 %mode, 1
  br i1 %baked, label %reuse, label %bake
reuse:
  %pp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 16
  %cached = load <4 x float>, ptr %pp, align 4
  br label %start
bake:
  %rp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %color = load %struct.Vec3f, ptr %rp, align 4
  %fresh = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %space, %struct.Vec3f %color)
  br label %start
start:
  %poly = phi <4 x float> [ %cached, %reuse ], [ %fresh, %bake ]
  br label %loop
loop:
  %nm = phi <4 x float> [ <float 360.0, float 361.0, float 362.0, float 363.0>, %start ], [ %next, %loop ]
  %max = phi <4 x float> [ zeroinitializer, %start ], [ %larger, %loop ]
  ; The final four lanes are 828, 829, 830, 830 (471 distinct samples).
  %bins = call <4 x float> @llvm.minnum.v4f32(<4 x float> %nm, <4 x float> splat (float 830.0))
  %s = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %space, <4 x float> %poly, <4 x float> %bins)
  %larger = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %max, <4 x float> %s)
  %next = fadd <4 x float> %nm, splat (float 4.0)
  %first = extractelement <4 x float> %next, i32 0
  %more = fcmp ole float %first, 830.0
  br i1 %more, label %loop, label %done
done:
  %result = call float @llvm.vector.reduce.fmax.v4f32(<4 x float> %larger)
  ret float %result
}

; Exact pbrt-v4 DirectionCone::Union
define internal %struct.DirectionCone @lb_dir_cone_union(%struct.DirectionCone %a, %struct.DirectionCone %b) nounwind memory(none) {
entry:
  %ca = extractvalue %struct.DirectionCone %a, 1
  %cb = extractvalue %struct.DirectionCone %b, 1
  %a_emp = fcmp oeq float %ca, f0x7F800000
  br i1 %a_emp, label %ret_b, label %chk_b
chk_b:
  %b_emp = fcmp oeq float %cb, f0x7F800000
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
  %td = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %wa, %struct.Vec3f %wb)
  %td_b = fadd float %td, %tb
  %mb = call float @llvm.minnum.f32(float %td_b, float f0x40490FDB) ; pi
  %in_a = fcmp ole float %mb, %ta
  br i1 %in_a, label %ret_a, label %chk_in_b
chk_in_b:
  %td_a = fadd float %td, %ta
  %ma = call float @llvm.minnum.f32(float %td_a, float f0x40490FDB) ; pi
  %in_b = fcmp ole float %ma, %tb
  br i1 %in_b, label %ret_b, label %calc_cone
calc_cone:
  %ts0 = fadd float %ta, %td
  %ts1 = fadd float %ts0, %tb
  %to = fmul float %ts1, 0.5
  %full = fcmp oge float %to, f0x40490FDB ; >= pi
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
  %tr_sc_pair = call { float, float } @pbrt_sincos(float %tr)
  %cr = extractvalue { float, float } %tr_sc_pair, 1
  %sr = extractvalue { float, float } %tr_sc_pair, 0
  %w0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wa, float %cr)
  %w1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %vp, float %sr)
  %w_raw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %w0, %struct.Vec3f %w1)
  %w_fin = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %w_raw)
  %co0 = call float @pbrt_cpu_cosf(float %to)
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
  %tw = call float @llvm.minnum.f32(float %tote, float f0x40490FDB) ; pi
  %co2 = fmul float %co, %co
  %omco2 = fsub float 1.0, %co2
  %so = call float @lml_safe_sqrtf(float %omco2)
  %omco = fsub float 1.0, %co
  %m0 = fmul float f0x40C90FDB, %omco ; 2*pi*(1 - cosTheta_o)
  %tw2 = fmul float 2.0, %tw
  %ang = fsub float %to, %tw2
  %c_ang = call float @pbrt_cpu_cosf(float %ang)
  %t1a = fmul float %tw2, %so
  %t1b = fsub float %t1a, %c_ang
  %to2 = fmul float 2.0, %to
  %t1c = fmul float %to2, %so
  %t1d = fsub float %t1b, %t1c
  %t1e = fadd float %t1d, %co
  %m1 = fmul float f0x3FC90FDB, %t1e ; (pi/2) * (...)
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

; BVH traversal uses CompactLightBounds, not the original LightBounds used
; during SAH construction and by Exhaustive. Decode once when caching siblings.
define internal float @lb_compact_coord(float %x, float %lo, float %hi, i1 %upper) nounwind memory(none) alwaysinline {
entry:
  %equal = fcmp oeq float %lo, %hi
  br i1 %equal, label %flat, label %grid
flat:
  ret float %lo
grid:
  %width = fsub float %hi, %lo
  %offset = fsub float %x, %lo
  %ratio = fdiv float %offset, %width
  %clamp = call float @pbrt_clampf(float %ratio, float 0.0, float 1.0)
  %scaled = fmul float %clamp, 65535.0
  %down = call float @llvm.floor.f32(float %scaled)
  %up = call float @llvm.ceil.f32(float %scaled)
  %q = select i1 %upper, float %up, float %down
  %t = call float @pbrt_decode_light_coordinate(float %q, float 65535.0, i1 false)
  %u = fsub float 1.0, %t
  %a = fmul float %u, %lo
  %b = fmul float %t, %hi
  %result = fadd float %a, %b
  ret float %result
}

define internal float @lb_compact_cos(float %cos) nounwind memory(none) alwaysinline {
entry:
  %v = call float @pbrt_clampf(float %cos, float -1.0, float 1.0)
  %shift = fadd float %v, 1.0
  %t = fmul float %shift, 0.5
  %scaled = fmul float %t, 32767.0
  %q = call float @llvm.floor.f32(float %scaled)
  %result = call float @pbrt_decode_light_coordinate(float %q, float 32767.0, i1 true)
  ret float %result
}

define internal %struct.LightBounds @lb_compact(%struct.LightBounds %lb, %struct.Bounds3f %all) nounwind memory(none) {
entry:
  %lo0 = extractvalue %struct.Bounds3f %all, 0, 0
  %hi0 = extractvalue %struct.Bounds3f %all, 1, 0
  %lo1 = extractvalue %struct.Bounds3f %all, 0, 1
  %hi1 = extractvalue %struct.Bounds3f %all, 1, 1
  %lo2 = extractvalue %struct.Bounds3f %all, 0, 2
  %hi2 = extractvalue %struct.Bounds3f %all, 1, 2
  %v0 = extractvalue %struct.LightBounds %lb, 0, 0, 0
  %q0 = call float @lb_compact_coord(float %v0, float %lo0, float %hi0, i1 false)
  %b0 = insertvalue %struct.LightBounds %lb, float %q0, 0, 0, 0
  %v1 = extractvalue %struct.LightBounds %lb, 0, 0, 1
  %q1 = call float @lb_compact_coord(float %v1, float %lo1, float %hi1, i1 false)
  %b1 = insertvalue %struct.LightBounds %b0, float %q1, 0, 0, 1
  %v2 = extractvalue %struct.LightBounds %lb, 0, 0, 2
  %q2 = call float @lb_compact_coord(float %v2, float %lo2, float %hi2, i1 false)
  %b2 = insertvalue %struct.LightBounds %b1, float %q2, 0, 0, 2
  %v3 = extractvalue %struct.LightBounds %lb, 0, 1, 0
  %q3 = call float @lb_compact_coord(float %v3, float %lo0, float %hi0, i1 true)
  %b3 = insertvalue %struct.LightBounds %b2, float %q3, 0, 1, 0
  %v4 = extractvalue %struct.LightBounds %lb, 0, 1, 1
  %q4 = call float @lb_compact_coord(float %v4, float %lo1, float %hi1, i1 true)
  %b4 = insertvalue %struct.LightBounds %b3, float %q4, 0, 1, 1
  %v5 = extractvalue %struct.LightBounds %lb, 0, 1, 2
  %q5 = call float @lb_compact_coord(float %v5, float %lo2, float %hi2, i1 true)
  %b5 = insertvalue %struct.LightBounds %b4, float %q5, 0, 1, 2
  %axis = extractvalue %struct.LightBounds %lb, 1
  %unit = call %struct.Vec3f @lb_norm_or_z(%struct.Vec3f %axis)
  %oct = call i32 @pbrt_octahedral_encode(%struct.Vec3f %unit)
  %w = call %struct.Vec3f @pbrt_octahedral_decode(i32 %oct)
  %co = extractvalue %struct.LightBounds %lb, 3
  %ce = extractvalue %struct.LightBounds %lb, 4
  %qo = call float @lb_compact_cos(float %co)
  %qe = call float @lb_compact_cos(float %ce)
  %wbound = insertvalue %struct.LightBounds %b5, %struct.Vec3f %w, 1
  %obound = insertvalue %struct.LightBounds %wbound, float %qo, 3
  %out = insertvalue %struct.LightBounds %obound, float %qe, 4
  ret %struct.LightBounds %out
}

; Cache two decoded bounds (or the original bounds for Exhaustive).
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
  ; Distance clamp uses half the diagonal; BoundingSphere uses |max-center|.
  %diag0 = call float @pbrt_vec3_len(%struct.Vec3f %dif0)
  %rad0_r = fmul float %diag0, 0.5
  %arm0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx0, %struct.Vec3f %ctr0_r)
  %sphere0 = call float @bounding_radius(%struct.Vec3f %arm0)
  %r2_0p = fmul float %sphere0, %sphere0
  %w0_r = extractvalue %struct.LightBounds %lb0, 1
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
  ; Distance clamp uses half the diagonal; BoundingSphere uses |max-center|.
  %diag1 = call float @pbrt_vec3_len(%struct.Vec3f %dif1)
  %rad1_r = fmul float %diag1, 0.5
  %arm1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx1, %struct.Vec3f %ctr1_r)
  %sphere1 = call float @bounding_radius(%struct.Vec3f %arm1)
  %r2_1p = fmul float %sphere1, %sphere1
  %w1_r = extractvalue %struct.LightBounds %lb1, 1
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
; Exact v4 DiffuseAreaLight::Bounds(): average image channel value across (y, x, c=0..2).
define internal float @area_image_avg_channel(ptr readonly captures(none) %img) nounwind memory(read) {
entry:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %w_bad = icmp sle i32 %w, 0
  %h_bad = icmp sle i32 %h, 0
  %wh_bad = or i1 %w_bad, %h_bad
  br i1 %wh_bad, label %ret0, label %y_loop
ret0:
  ret float 0.0
y_loop:
  %y = phi i32 [ 0, %entry ], [ %y1, %y_next ]
  %sum_y = phi float [ 0.0, %entry ], [ %sum_x, %y_next ]
  %y_done = icmp sge i32 %y, %h
  br i1 %y_done, label %done, label %x_loop
x_loop:
  %x = phi i32 [ 0, %y_loop ], [ %x1, %x_loop ]
  %sum_x0 = phi float [ %sum_y, %y_loop ], [ %sum_x, %x_loop ]
  %c0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %s0 = fadd float %sum_x0, %c0
  %c1 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %s1 = fadd float %s0, %c1
  %c2 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %sum_x = fadd float %s1, %c2
  %x1 = add i32 %x, 1
  %x_more = icmp slt i32 %x1, %w
  br i1 %x_more, label %x_loop, label %y_next
y_next:
  %y1 = add i32 %y, 1
  br label %y_loop
done:
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %denom = mul i64 %npix, 3
  %denom_f = uitofp i64 %denom to float
  %avg = fdiv float %sum_y, %denom_f
  ret float %avg
}

; Returns: 0 = infinite/unbounded, 1 = finite with phi > 0 (written to *out_lb), 2 = finite with phi <= 0.
define internal i32 @lbvh_compute_light_bounds(ptr readonly captures(none) %light, ptr readonly captures(none) %meshes, ptr noalias writeonly captures(none) %out_lb, ptr captures(none) %cache_img, ptr captures(none) %cache_avg) nounwind {
entry:
  %f0 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtLight, ptr %light, i64 0, i32 1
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
  %scale = load float, ptr %f3, align 4
  %cos_hemi = call float @pbrt_cpu_cosf(float f0x3FC90FDB)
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
  %peak_p = call float @lb_emission_peak(ptr %light)
  %k_p = fmul float %scale, f0x41490FDB ; 4*pi
  %phi_p = fmul float %k_p, %peak_p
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
  %peak_s = call float @lb_emission_peak(ptr %light)
  %max_s = fmul float %scale, %peak_s
  %phi_s = fmul float %max_s, f0x41490FDB ; 4*pi (exact v4 SpotLight::Bounds)
  %t_tot = call float @pbrt_safe_acosf(float %ctot)
  %t_fal = call float @pbrt_safe_acosf(float %cfal)
  %dt_s0 = fsub float %t_tot, %t_fal
  %dt_s = call float @fmax_z(float %dt_s0, float 0.0)
  %ce_s0 = call float @pbrt_cpu_cosf(float %dt_s)
  %at_one = fcmp oeq float %ce_s0, 1.0
  %falloff = fcmp one float %ctot, %cfal
  %ce_ge1 = and i1 %at_one, %falloff
  %ce_s = select i1 %ce_ge1, float f0x3F7FBE77, float %ce_s0 ; 0.999 only for rounded falloff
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
  %asp_cl = call float @fmax_z(float %asp, float f0x358637BD) ; 1e-6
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
  %psum_y = phi float [ 0.0, %proj_img ], [ %psum_x, %proj_ynext ]
  %pyd = icmp sge i32 %py, %pr_h
  br i1 %pyd, label %proj_img_done, label %proj_xloop
proj_xloop:
  %px = phi i32 [ 0, %proj_yloop ], [ %px1, %proj_xloop ]
  %psum_x0 = phi float [ %psum_y, %proj_yloop ], [ %psum_x, %proj_xloop ]
  %pr_r = call float @pbrt_image_get_channel(ptr %img_pr, i32 %px, i32 %py, i32 0, i32 0)
  %pr_g = call float @pbrt_image_get_channel(ptr %img_pr, i32 %px, i32 %py, i32 1, i32 0)
  %pr_b = call float @pbrt_image_get_channel(ptr %img_pr, i32 %px, i32 %py, i32 2, i32 0)
  %gb = call float @fmax_z(float %pr_g, float %pr_b)
  %pr_max = call float @fmax_z(float %pr_r, float %gb)
  %psum_x = fadd float %psum_x0, %pr_max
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
  %pr_npf = sitofp i64 %pr_np to float
  %pr_sum = fmul float %scale, %psum_y
  %phi_pr_i = fdiv float %pr_sum, %pr_npf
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
  %peak_gn = call float @lb_emission_peak(ptr %light)
  %gn_scaled = fmul float %scale, %peak_gn
  %gn_phi = fmul float %gn_scaled, f0x41490FDB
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
  %gsum_y = phi float [ 0.0, %gonio_img ], [ %gsum_x, %gonio_ynext ]
  %gyd = icmp sge i32 %gy, %gn_h
  br i1 %gyd, label %gonio_img_done, label %gonio_xloop
gonio_xloop:
  %gx = phi i32 [ 0, %gonio_yloop ], [ %gx1, %gonio_xloop ]
  %gsum_x0 = phi float [ %gsum_y, %gonio_yloop ], [ %gsum_x, %gonio_xloop ]
  %gv = call float @pbrt_image_get_channel(ptr %img_gn, i32 %gx, i32 %gy, i32 0, i32 0)
  %gsum_x = fadd float %gsum_x0, %gv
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
  %gn_npf = sitofp i64 %gn_np to float
  %gn_total = fmul float %gn_phi, %gsum_y
  %phi_gn_i = fdiv float %gn_total, %gn_npf
  br label %gonio_done
gonio_fb:
  br label %gonio_done
gonio_done:
  %phi_gn = phi float [ %phi_gn_i, %gonio_img_done ], [ %gn_phi, %gonio_fb ]
  %bgn0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %pos_gn, 0
  %bgn = insertvalue %struct.Bounds3f %bgn0, %struct.Vec3f %pos_gn, 1
  %wgn = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  br label %emit_lb

k_area:
  %img_a = load ptr, ptr %f11, align 8
  %has_img_a = icmp ne ptr %img_a, null
  br i1 %has_img_a, label %ka_img_chk, label %ka_const_peak
ka_img_chk:
  %c_img_a = load ptr, ptr %cache_img, align 8
  %hit_a = icmp eq ptr %img_a, %c_img_a
  br i1 %hit_a, label %ka_img_hit, label %ka_img_miss
ka_img_hit:
  %avg_hit = load float, ptr %cache_avg, align 4
  br label %ka_peak_done
ka_img_miss:
  %avg_miss = call float @area_image_avg_channel(ptr %img_a)
  store ptr %img_a, ptr %cache_img, align 8
  store float %avg_miss, ptr %cache_avg, align 4
  br label %ka_peak_done
ka_const_peak:
  %peak_c = call float @lb_emission_peak(ptr %light)
  br label %ka_peak_done
ka_peak_done:
  %peak_a = phi float [ %avg_hit, %ka_img_hit ], [ %avg_miss, %ka_img_miss ], [ %peak_c, %ka_const_peak ]
  %sh_ptr = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %sh = load ptr, ptr %sh_ptr, align 8
  %is_sh = icmp ne ptr %sh, null
  br i1 %is_sh, label %shape_lb, label %mesh_lb
shape_lb:
  %sb = call %struct.Bounds3f @pbrt_shape_bounds(ptr %sh)
  %axis_z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %shape_kind = load i32, ptr %sh, align 4
  switch i32 %shape_kind, label %shape_cone [
    i32 1, label %disk_normal
    i32 3, label %patch_normal
  ]
patch_normal:
  %pc = call %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr %sh)
  %pw0 = extractvalue %struct.DirectionCone %pc, 0
  %pco = extractvalue %struct.DirectionCone %pc, 1
  %pw = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pw0)
  br label %shape_cone
disk_normal:
  ; DirectionCone and LightBounds each normalize the oriented disk normal.
  %xf = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 1
  %rvp = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 11
  %rv = load i32, ptr %rvp, align 4
  %reverse = trunc i32 %rv to i1
  %normal = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf, %struct.Vec3f %axis_z)
  %flipped = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %normal)
  %oriented = select i1 %reverse, %struct.Vec3f %flipped, %struct.Vec3f %normal
  %cone_axis = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %oriented)
  %lb_axis = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cone_axis)
  br label %shape_cone
shape_cone:
  %sw = phi %struct.Vec3f [ %axis_z, %shape_lb ], [ %lb_axis, %disk_normal ], [ %pw, %patch_normal ]
  %sco = phi float [ -1.0, %shape_lb ], [ 1.0, %disk_normal ], [ %pco, %patch_normal ]
  %sa_sh = load float, ptr %f6, align 4
  %sa_scale = fmul float %scale, %sa_sh
  %sa_flux = fmul float %sa_scale, f0x40490FDB
  %sp = fmul float %peak_a, %sa_flux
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
  %ti_a = load i32, ptr %f7, align 4
  %nt_bad = icmp uge i32 %ti_a, %nt_a
  %P_null = icmp eq ptr %P_a, null
  %idx_null = icmp eq ptr %idx_a, null
  %ma_b0 = or i1 %nt_bad, %P_null
  %ma_bad = or i1 %ma_b0, %idx_null
  br i1 %ma_bad, label %ret_zero, label %fa_init
fa_init:
  %ba = call %struct.Bounds3f @pbrt_bounds3_empty()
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
  br i1 %cr_pos, label %fa_cone, label %ret_zero
fa_cone:
  %cr_len = call float @llvm.sqrt.f32(float %cr_l2)
  %gn0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr)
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
  ; Triangle::NormalBounds constructs a DirectionCone. LightBounds then
  ; normalizes that cone axis again before computing split costs.
  %gn_cone = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %gn_f)
  %gn_axis = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %gn_cone)
  %area_a = fmul float 0.5, %cr_len
  ; Exact v4 DiffuseAreaLight::Bounds(): phi = Lemit->MaxValue() * scale * area * Pi (no *2 for twoSided)
  %scale_a = fmul float %scale, %area_a
  %factor_a = fmul float %scale_a, f0x40490FDB
  %phi_a = fmul float %peak_a, %factor_a
  %ts_raw = load i32, ptr %f9, align 4
  %ts_a = and i32 %ts_raw, 1
  br label %emit_lb

emit_lb:
  %eb = phi %struct.Bounds3f [ %bp, %k_point ], [ %bs, %k_spot ], [ %bpr, %proj_done ], [ %bgn, %gonio_done ], [ %ba3, %fa_merge_cone ], [ %sb, %shape_cone ]
  %ew = phi %struct.Vec3f [ %wp, %k_point ], [ %ws, %k_spot ], [ %w_pr, %proj_done ], [ %wgn, %gonio_done ], [ %gn_axis, %fa_merge_cone ], [ %sw, %shape_cone ]
  %ephi = phi float [ %phi_p, %k_point ], [ %phi_s, %k_spot ], [ %phi_pr, %proj_done ], [ %phi_gn, %gonio_done ], [ %phi_a, %fa_merge_cone ], [ %sp, %shape_cone ]
  %eco = phi float [ -1.0, %k_point ], [ %cfal, %k_spot ], [ 1.0, %proj_done ], [ -1.0, %gonio_done ], [ 1.0, %fa_merge_cone ], [ %sco, %shape_cone ]
  %ece = phi float [ %cos_hemi, %k_point ], [ %ce_s, %k_spot ], [ %ctw_pr, %proj_done ], [ %cos_hemi, %gonio_done ], [ %cos_hemi, %fa_merge_cone ], [ %cos_hemi, %shape_cone ]
  %ets = phi i32 [ 0, %k_point ], [ 0, %k_spot ], [ 0, %proj_done ], [ 0, %gonio_done ], [ %ts_a, %fa_merge_cone ], [ %sts, %shape_cone ]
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

; The Float division precedes multiplication in Bounds3f::Offset. Use the
; identical expression for binning and both partition scans.
define internal i32 @lb_bucket(%struct.LightBounds %lb, i32 %dim, float %lo, float %extent) nounwind memory(none) alwaysinline {
entry:
  %b = extractvalue %struct.LightBounds %lb, 0
  %p = call %struct.Vec3f @lb_centroid(%struct.Bounds3f %b)
  %v = call float @lb_axis(%struct.Vec3f %p, i32 %dim)
  %rel = fsub float %v, %lo
  %offset = fdiv float %rel, %extent
  %pos = fmul float %offset, 12.0
  %idx = call i32 @safe_fptosi_clamped(float %pos, i32 11)
  ret i32 %idx
}

; Recursive 12-bucket modified-SAH LightBVH builder producing precomputed LightSiblingPair[].
; Returns: < 0 => leaf (~light_idx), >= 0 => interior pair index in pairs[].
define internal i32 @lbvh_build_rec(ptr %prims, i32 %s, i32 %e, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 %trail, i32 %depth, ptr %out_lb, %struct.Bounds3f %all) nounwind {
entry:
  %buckets = alloca [12 x %struct.LightBounds], align 4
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
  %min_cost = phi float [ f0x7F800000, %sah_init ], [ %mc_n, %dim_next ]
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
  br i1 %cmore, label %bkt_clr, label %bkt_fill

bkt_fill:
  %fi = phi i32 [ %s, %bkt_clr ], [ %fi1, %bkt_fill ]
  %fi64 = sext i32 %fi to i64
  %fp = getelementptr inbounds %struct.LBPrim, ptr %prims, i64 %fi64
  %flb_p = getelementptr inbounds %struct.LBPrim, ptr %fp, i64 0, i32 1
  %flb = load %struct.LightBounds, ptr %flb_p, align 4
  %fb = call i32 @lb_bucket(%struct.LightBounds %flb, i32 %dim, float %clo, float %cext)
  %fb64 = sext i32 %fb to i64
  %bfp = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i64 0, i64 %fb64
  %bcur = load %struct.LightBounds, ptr %bfp, align 4
  %bnew = call %struct.LightBounds @lb_union(%struct.LightBounds %bcur, %struct.LightBounds %flb)
  store %struct.LightBounds %bnew, ptr %bfp, align 4
  %fi1 = add i32 %fi, 1
  %fmore = icmp slt i32 %fi1, %e
  br i1 %fmore, label %bkt_fill, label %eval_init

eval_init:
  ; Bucket zero contributes to the prefix, but v4 tests splits 1..10.
  %first = load %struct.LightBounds, ptr %buckets, align 4
  br label %eval_loop

eval_loop:
  %ej = phi i32 [ 1, %eval_init ], [ %ej1, %cost ]
  %pacc = phi %struct.LightBounds [ %first, %eval_init ], [ %pacc1, %cost ]
  %mc_e = phi float [ %min_cost, %eval_init ], [ %mc_e1, %cost ]
  %mb_e = phi i32 [ %min_bkt, %eval_init ], [ %mb_e1, %cost ]
  %md_e = phi i32 [ %min_dim, %eval_init ], [ %md_e1, %cost ]
  %ebp = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i32 0, i32 %ej
  %ebv = load %struct.LightBounds, ptr %ebp, align 4
  %pacc1 = call %struct.LightBounds @lb_union(%struct.LightBounds %pacc, %struct.LightBounds %ebv)
  %ej1 = add nuw nsw i32 %ej, 1
  br label %right_bounds

right_bounds:
  ; DirectionCone union is not associative. Fold the right side from low
  ; to high for each split, rather than combining a reversed suffix.
  %j = phi i32 [ %ej1, %eval_loop ], [ %jn, %right_bounds ]
  %right = phi %struct.LightBounds [ %lbe, %eval_loop ], [ %esv, %right_bounds ]
  %bp_right = getelementptr inbounds [12 x %struct.LightBounds], ptr %buckets, i32 0, i32 %j
  %bv_right = load %struct.LightBounds, ptr %bp_right, align 4
  %esv = call %struct.LightBounds @lb_union(%struct.LightBounds %right, %struct.LightBounds %bv_right)
  %jn = add nuw nsw i32 %j, 1
  %right_done = icmp eq i32 %jn, 12
  br i1 %right_done, label %cost, label %right_bounds

cost:
  %cl_e = call float @lb_eval_cost(%struct.LightBounds %pacc1, %struct.Bounds3f %box1, i32 %dim)
  %cr_e = call float @lb_eval_cost(%struct.LightBounds %esv, %struct.Bounds3f %box1, i32 %dim)
  %ctot_e = fadd float %cl_e, %cr_e
  %c_pos = fcmp ogt float %ctot_e, 0.0
  %c_lt = fcmp olt float %ctot_e, %mc_e
  %c_bet = and i1 %c_pos, %c_lt
  %mc_e1 = select i1 %c_bet, float %ctot_e, float %mc_e
  %mb_e1 = select i1 %c_bet, i32 %ej, i32 %mb_e
  %md_e1 = select i1 %c_bet, i32 %dim, i32 %md_e
  %emore = icmp slt i32 %ej1, 11
  br i1 %emore, label %eval_loop, label %dim_next

dim_next:
  %mc_n = phi float [ %min_cost, %dim_chk ], [ %mc_e1, %cost ]
  %mb_n = phi i32 [ %min_bkt, %dim_chk ], [ %mb_e1, %cost ]
  %md_n = phi i32 [ %min_dim, %dim_chk ], [ %md_e1, %cost ]
  %dim1 = add nuw nsw i32 %dim, 1
  br label %dim_loop

sah_done:
  %no_split = icmp slt i32 %min_dim, 0
  br i1 %no_split, label %eq_split, label %part_init

part_init:
  %plo = call float @lb_axis(%struct.Vec3f %cmin_v, i32 %min_dim)
  %phi_v = call float @lb_axis(%struct.Vec3f %cmax_v, i32 %min_dim)
  %pext = fsub float %phi_v, %plo
  br label %part_left

; Match the two-ended partition used by the reference CPU build. Swapping
; already partitioned elements changes the sequence of equal-count splits.
part_left:
  %mi = phi i32 [ %s, %part_init ], [ %mi_next, %part_advance ]
  %hi = phi i32 [ %e, %part_init ], [ %hi_next, %part_advance ]
  %met = icmp eq i32 %mi, %hi
  br i1 %met, label %part_done, label %left_body
left_body:
  %left_p = getelementptr inbounds %struct.LBPrim, ptr %prims, i32 %mi
  %left_item = load %struct.LBPrim, ptr %left_p, align 4
  %left_lb = extractvalue %struct.LBPrim %left_item, 1
  %left_i = call i32 @lb_bucket(%struct.LightBounds %left_lb, i32 %min_dim, float %plo, float %pext)
  %left_ok = icmp sle i32 %left_i, %min_bkt
  br i1 %left_ok, label %part_advance, label %part_right
part_right:
  %end_i = phi i32 [ %hi, %left_body ], [ %ri, %right_body ]
  %ri = sub i32 %end_i, 1
  %meet = icmp eq i32 %mi, %ri
  br i1 %meet, label %part_done, label %right_body
right_body:
  %right_p = getelementptr inbounds %struct.LBPrim, ptr %prims, i32 %ri
  %right_item = load %struct.LBPrim, ptr %right_p, align 4
  %right_lb = extractvalue %struct.LBPrim %right_item, 1
  %right_i = call i32 @lb_bucket(%struct.LightBounds %right_lb, i32 %min_dim, float %plo, float %pext)
  %right_ok = icmp sgt i32 %right_i, %min_bkt
  br i1 %right_ok, label %part_right, label %part_swap
part_swap:
  store %struct.LBPrim %left_item, ptr %right_p, align 4
  store %struct.LBPrim %right_item, ptr %left_p, align 4
  br label %part_advance
part_advance:
  %hi_next = phi i32 [ %hi, %left_body ], [ %ri, %part_swap ]
  %mi_next = add i32 %mi, 1
  br label %part_left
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
  %c0_ref = call i32 @lbvh_build_rec(ptr %prims, i32 %s, i32 %mid_f, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 %trail, i32 %d1, ptr %c0_lb_a, %struct.Bounds3f %all)
  %c1_ref = call i32 @lbvh_build_rec(ptr %prims, i32 %mid_f, i32 %e, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 %trail_r, i32 %d1, ptr %c1_lb_a, %struct.Bounds3f %all)
  %c0_lb = load %struct.LightBounds, ptr %c0_lb_a, align 4
  %c1_lb = load %struct.LightBounds, ptr %c1_lb_a, align 4
  %cached0 = call %struct.LightBounds @lb_compact(%struct.LightBounds %c0_lb, %struct.Bounds3f %all)
  %cached1 = call %struct.LightBounds @lb_compact(%struct.LightBounds %c1_lb, %struct.Bounds3f %all)
  %my64 = sext i32 %my to i64
  %pair_p = getelementptr inbounds %struct.LightSiblingPair, ptr %pairs, i64 %my64
  call void @lb_fill_sibling_pair(ptr %pair_p, %struct.LightBounds %cached0, %struct.LightBounds %cached1, i32 %c0_ref, i32 %c1_ref)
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
  %dx = fsub <2 x float> %px2, %cx
  %dy = fsub <2 x float> %py2, %cy
  %dz = fsub <2 x float> %pz2, %cz
  %dx2 = fmul <2 x float> %dx, %dx
  %dxy2.mul = fmul <2 x float> %dy, %dy
  %dxy2 = fadd <2 x float> %dx2, %dxy2.mul
  %d2.mul = fmul <2 x float> %dz, %dz
  %d2 = fadd <2 x float> %dxy2, %d2.mul

  ; Preserve the zero-distance guard without clamping finite distances.
  %d2_pos = fcmp ogt <2 x float> %d2, zeroinitializer
  %d2_safe = select <2 x i1> %d2_pos, <2 x float> %d2, <2 x float> <float 1.0, float 1.0>
  %dist = call <2 x float> @llvm.sqrt.v2f32(<2 x float> %d2_safe)
  ; wi = Normalize(p - pc)
  %wix = fdiv <2 x float> %dx, %dist
  %wiy = fdiv <2 x float> %dy, %dist
  %wiz = fdiv <2 x float> %dz, %dist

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
  %cw0 = fmul <2 x float> %wx, %wix
  %cw1.mul = fmul <2 x float> %wy, %wiy
  %cw1 = fadd <2 x float> %cw0, %cw1.mul
  %cw_raw.mul = fmul <2 x float> %wz, %wiz
  %cw_raw = fadd <2 x float> %cw1, %cw_raw.mul
  %acw = call <2 x float> @llvm.fabs.v2f32(<2 x float> %cw_raw)
  %is_ts = fcmp ogt <2 x float> %two_s, zeroinitializer
  %cw_ts = select <2 x i1> %is_ts, <2 x float> %acw, <2 x float> %cw_raw
  %cw_c0 = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %cw_ts, <2 x float> <float -1.0, float -1.0>)
  %cw = call <2 x float> @llvm.minnum.v2f32(<2 x float> %cw_c0, <2 x float> <float 1.0, float 1.0>)

  ; Compute sinTheta_w and cosTheta_b in a SINGLE 4-wide vsqrtps!
  %sin2_b = fdiv <2 x float> %rad2, %d2_safe
  %cb2 = fsub <2 x float> <float 1.0, float 1.0>, %sin2_b
  %cw2 = fmul <2 x float> %cw, %cw
  %sw2 = fsub <2 x float> <float 1.0, float 1.0>, %cw2
  %sq4_0 = shufflevector <2 x float> %sw2, <2 x float> %cb2, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %sq4_p = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %sq4_0, <4 x float> zeroinitializer)
  %rt4 = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %sq4_p)
  %sw = shufflevector <4 x float> %rt4, <4 x float> poison, <2 x i32> <i32 0, i32 1>
  %cb_out = shufflevector <4 x float> %rt4, <4 x float> poison, <2 x i32> <i32 2, i32 3>

  ; Reconstruct the sine from the rounded cone cosine as in v4.
  %in_sph = fcmp olt <2 x float> %d2, %rad2
  %cb = select <2 x i1> %in_sph, <2 x float> <float -1.0, float -1.0>, <2 x float> %cb_out
  %cb_sq = fmul <2 x float> %cb, %cb
  %sb_sq = fsub <2 x float> splat (float 1.0), %cb_sq
  %sb = call <2 x float> @llvm.sqrt.v2f32(<2 x float> %sb_sq)

  ; theta_x = max(0, theta_w - theta_o)
  %gt_o = fcmp ogt <2 x float> %cw, %cos_o
  %cxc0 = fmul <2 x float> %cw, %cos_o
  %cx_sub.mul = fmul <2 x float> %sw, %sin_o
  %cx_sub = fadd <2 x float> %cxc0, %cx_sub.mul
  %sxc0 = fmul <2 x float> %sw, %cos_o
  %sxc1 = fmul <2 x float> %cw, %sin_o
  %sx_sub = fsub <2 x float> %sxc0, %sxc1
  %cos_x = select <2 x i1> %gt_o, <2 x float> <float 1.0, float 1.0>, <2 x float> %cx_sub
  %sin_x = select <2 x i1> %gt_o, <2 x float> zeroinitializer, <2 x float> %sx_sub

  ; theta' = max(0, theta_x - theta_b)
  %gt_b = fcmp ogt <2 x float> %cos_x, %cb
  %cpc0 = fmul <2 x float> %cos_x, %cb
  %cp_sub.mul = fmul <2 x float> %sin_x, %sb
  %cp_sub = fadd <2 x float> %cpc0, %cp_sub.mul
  %cp = select <2 x i1> %gt_b, <2 x float> <float 1.0, float 1.0>, <2 x float> %cp_sub

  ; Account for cos(max(0, theta_i - theta_b)) at surfaces (|n| > 0)
  br i1 %has_n, label %do_norm, label %after_norm
do_norm:
  ; Each child uses the compensated Normal3 dot, including its residual.
  %nx_0 = extractelement <2 x float> %nx2, i32 0
  %ny_0 = extractelement <2 x float> %ny2, i32 0
  %nz_0 = extractelement <2 x float> %nz2, i32 0
  %n_0 = call %struct.Vec3f @pbrt_vec3_make(float %nx_0, float %ny_0, float %nz_0)
  %wix_0 = extractelement <2 x float> %wix, i32 0
  %wiy_0 = extractelement <2 x float> %wiy, i32 0
  %wiz_0 = extractelement <2 x float> %wiz, i32 0
  %wi_0 = call %struct.Vec3f @pbrt_vec3_make(float %wix_0, float %wiy_0, float %wiz_0)
  %abs_0 = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi_0, %struct.Vec3f %n_0)
  %wix_1 = extractelement <2 x float> %wix, i32 1
  %wiy_1 = extractelement <2 x float> %wiy, i32 1
  %wiz_1 = extractelement <2 x float> %wiz, i32 1
  %wi_1 = call %struct.Vec3f @pbrt_vec3_make(float %wix_1, float %wiy_1, float %wiz_1)
  %abs_1 = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi_1, %struct.Vec3f %n_0)
  %abs_low = insertelement <2 x float> poison, float %abs_0, i32 0
  %ci_abs = insertelement <2 x float> %abs_low, float %abs_1, i32 1
  %ci = call <2 x float> @llvm.minnum.v2f32(<2 x float> %ci_abs, <2 x float> <float 1.0, float 1.0>)
  %ci2 = fmul <2 x float> %ci, %ci
  %si2 = fsub <2 x float> <float 1.0, float 1.0>, %ci2
  %si2_p = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %si2, <2 x float> zeroinitializer)
  %si = call <2 x float> @llvm.sqrt.v2f32(<2 x float> %si2_p)
  %gt_i = fcmp ogt <2 x float> %ci, %cb
  %cic0 = fmul <2 x float> %ci, %cb
  %cpi_sub.mul = fmul <2 x float> %si, %sb
  %cpi_sub = fadd <2 x float> %cic0, %cpi_sub.mul
  %cpi_n = select <2 x i1> %gt_i, <2 x float> <float 1.0, float 1.0>, <2 x float> %cpi_sub
  br label %after_norm

after_norm:
  %cpi = phi <2 x float> [ <float 1.0, float 1.0>, %entry ], [ %cpi_n, %do_norm ]
  %ok_phi = fcmp ogt <2 x float> %phi, zeroinitializer
  %ok_ce = fcmp ogt <2 x float> %cp, %cos_e
  %ok_cp = fcmp ogt <2 x float> %cp, zeroinitializer
  %ok01 = and <2 x i1> %ok_phi, %ok_ce
  %ok = and <2 x i1> %ok01, %ok_cp
  %num0 = fmul <2 x float> %phi, %cp
  %num = select <2 x i1> %ok, <2 x float> %num0, <2 x float> zeroinitializer
  ; Exact upstream d2 clamp: max(d2, Length(Diagonal()) / 2) with 1e-12 zero-distance guard
  %den0 = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %d2, <2 x float> %radius)
  %positive_den = fcmp ogt <2 x float> %den0, zeroinitializer
  %den = select <2 x i1> %positive_den, <2 x float> %den0, <2 x float> <float f0x2B8CBCCC, float f0x2B8CBCCC>
  %quotient0 = fdiv <2 x float> %num, %den
  %quotient = call <2 x float> @llvm.minnum.v2f32(<2 x float> %quotient0, <2 x float> <float f0x7F7FFFFF, float f0x7F7FFFFF>)
  %imp0 = fmul <2 x float> %quotient, %cpi
  %imp_pos = fcmp ogt <2 x float> %imp0, zeroinitializer
  %imp = select <2 x i1> %imp_pos, <2 x float> %imp0, <2 x float> zeroinitializer
  ret <2 x float> %imp
}

declare i64 @lml_mix_bits(i64) nounwind memory(none)
declare void @lml_rng_set_sequence(ptr captures(none), i64, i64) nounwind memory(argmem: readwrite)
declare float @pbrt_rng_uniform_f32(ptr captures(none)) nounwind memory(argmem: readwrite)

; v4 ExhaustiveLightSampler uses ctx.n; BVHLightSampler uses ctx.ns.
define dso_local %struct.Vec3f @pbrt_light_context_normal(ptr captures(none) %ls, %struct.Vec3f %ng, %struct.Vec3f %ns) nounwind memory(argmem: read) alwaysinline {
entry:
  %kind = load i32, ptr %ls, align 4
  %ex = icmp eq i32 %kind, 3
  %n = select i1 %ex, %struct.Vec3f %ng, %struct.Vec3f %ns
  ret %struct.Vec3f %n
}

; ExhaustiveLightSampler uses full, unsorted LightBounds and one PCG draw per
; bounded light (including black lights). Sample and PMF sum in the same order.
; A null RNG asks for the conditional PMF of a specified light ID instead.
define internal { i32, float } @exhaustive_bounded(ptr readonly captures(none) %prims, i32 %count, %struct.Vec3f %p, %struct.Vec3f %n, ptr captures(none) %rng, i32 %query) nounwind memory(argmem: readwrite) alwaysinline {
entry:
  %pair = alloca %struct.LightSiblingPair, align 64
  %sample = icmp ne ptr %rng, null
  %n2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %has_n = fcmp ogt float %n2, 0.0
  %px = extractvalue %struct.Vec3f %p, 0
  %px_i = insertelement <2 x float> poison, float %px, i32 0
  %px2 = shufflevector <2 x float> %px_i, <2 x float> poison, <2 x i32> zeroinitializer
  %py = extractvalue %struct.Vec3f %p, 1
  %py_i = insertelement <2 x float> poison, float %py, i32 0
  %py2 = shufflevector <2 x float> %py_i, <2 x float> poison, <2 x i32> zeroinitializer
  %pz = extractvalue %struct.Vec3f %p, 2
  %pz_i = insertelement <2 x float> poison, float %pz, i32 0
  %pz2 = shufflevector <2 x float> %pz_i, <2 x float> poison, <2 x i32> zeroinitializer
  %nx = extractvalue %struct.Vec3f %n, 0
  %nx_i = insertelement <2 x float> poison, float %nx, i32 0
  %nx2 = shufflevector <2 x float> %nx_i, <2 x float> poison, <2 x i32> zeroinitializer
  %ny = extractvalue %struct.Vec3f %n, 1
  %ny_i = insertelement <2 x float> poison, float %ny, i32 0
  %ny2 = shufflevector <2 x float> %ny_i, <2 x float> poison, <2 x i32> zeroinitializer
  %nz = extractvalue %struct.Vec3f %n, 2
  %nz_i = insertelement <2 x float> poison, float %nz, i32 0
  %nz2 = shufflevector <2 x float> %nz_i, <2 x float> poison, <2 x i32> zeroinitializer
  br label %next

next:
  %i = phi i32 [ 0, %entry ], [ %i1, %add ]
  %sum = phi float [ 0.0, %entry ], [ %sum1, %add ]
  %id = phi i32 [ -1, %entry ], [ %id1, %add ]
  %w = phi float [ 0.0, %entry ], [ %w1, %add ]
  %prim = getelementptr inbounds %struct.LBPrim, ptr %prims, i32 %i
  %light = load i32, ptr %prim, align 4
  %lbp = getelementptr inbounds %struct.LBPrim, ptr %prim, i64 0, i32 1
  %lb = load %struct.LightBounds, ptr %lbp, align 4
  call void @lb_fill_sibling_pair(ptr %pair, %struct.LightBounds %lb, %struct.LightBounds zeroinitializer, i32 0, i32 0)
  %imp = call <2 x float> @lbvh_pair_imp2(ptr %pair, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %weight = extractelement <2 x float> %imp, i32 0
  %sum1 = fadd float %sum, %weight
  %hit = icmp eq i32 %light, %query
  br i1 %sample, label %draw, label %add

draw:
  %u = call float @pbrt_rng_uniform_f32(ptr %rng)
  %positive = fcmp ogt float %sum1, 0.0
  %den = select i1 %positive, float %sum1, float 1.0
  %q = fdiv float %weight, %den
  %take = fcmp olt float %u, %q
  br label %add

add:
  %accept = phi i1 [ %take, %draw ], [ %hit, %next ]
  %id1 = select i1 %accept, i32 %light, i32 %id
  %w1 = select i1 %accept, float %weight, float %w
  %i1 = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %i1, %count
  br i1 %more, label %next, label %done

done:
  %nonzero = fcmp ogt float %sum1, 0.0
  %total = select i1 %nonzero, float %sum1, float 1.0
  %prob = fdiv float %w1, %total
  %r0 = insertvalue { i32, float } poison, i32 %id1, 0
  %r = insertvalue { i32, float } %r0, float %prob, 1
  ret { i32, float } %r
}

; PowerLightSampler evaluates actual Phi at four fixed wavelengths. The
; luminance and maximum emission used for light bounds are not substitutes.
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float) nounwind memory(none)
declare <4 x float> @pbrt_spec_safe_div(<4 x float>, <4 x float>) nounwind memory(none)
declare <4 x float> @pbrt_portal_phi(ptr, ptr, ptr, float, <4 x float>) nounwind memory(read)

; ImageInfinite stores full-resolution linear RGB in the distribution after
; releasing the image allocation. A projection retains its original image.
; Each pixel is reconstructed spectrally before summing, in scan order.
define internal <4 x float> @image_phi(ptr captures(none) %img, ptr captures(none) %packed, <4 x float> %lambda, float %scale, float %p0, float %p1, i1 %project) nounwind memory(read) {
entry:
  %missing = icmp eq ptr %img, null
  br i1 %missing, label %black, label %size
size:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %width = icmp sgt i32 %w, 0
  %height = icmp sgt i32 %h, 0
  %valid = and i1 %width, %height
  br i1 %valid, label %start, label %black
black:
  ret <4 x float> zeroinitializer
start:
  %has_pack = icmp ne ptr %packed, null
  %p02 = fmul float %p0, %p0
  %aspect = select i1 %project, float %p1, float 1.0
  %ia = fdiv float 1.0, %aspect
  %wide = fcmp ogt float %aspect, 1.0
  %extent = select i1 %wide, float %aspect, float %ia
  %a0 = fmul float 4.0, %p02
  %A = fmul float %a0, %extent
  %proj_scale = fmul float %scale, %A
  %fourpi2 = fmul float f0x41490FDB, f0x40490FDB
  %disk = fmul float %fourpi2, %p02
  %inf_scale = fmul float %disk, %scale
  %factor = select i1 %project, float %proj_scale, float %inf_scale
  br label %pixel
pixel:
  %x = phi i32 [ 0, %start ], [ %xnext, %add ]
  %y = phi i32 [ 0, %start ], [ %ynext, %add ]
  %i = phi i64 [ 0, %start ], [ %inc, %add ]
  %acc = phi <4 x float> [ zeroinitializer, %start ], [ %sum, %add ]
  br i1 %has_pack, label %pack, label %raw
pack:
  %addr = getelementptr <4 x float>, ptr %packed, i64 %i
  %texel = load <4 x float>, ptr %addr, align 4
  %rp = extractelement <4 x float> %texel, i32 0
  %gp = extractelement <4 x float> %texel, i32 1
  %bp = extractelement <4 x float> %texel, i32 2
  br label %spectrum
raw:
  %rr = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 0)
  %gr = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 0)
  %br = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 0)
  br label %spectrum
spectrum:
  %r0 = phi float [ %rp, %pack ], [ %rr, %raw ]
  %g0 = phi float [ %gp, %pack ], [ %gr, %raw ]
  %b0 = phi float [ %bp, %pack ], [ %br, %raw ]
  %r = call float @llvm.maxnum.f32(float %r0, float 0.0)
  %g = call float @llvm.maxnum.f32(float %g0, float 0.0)
  %b = call float @llvm.maxnum.f32(float %b0, float 0.0)
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %L = call <4 x float> @pbrt_image_illuminant(ptr %img, %struct.Vec3f %rgb, <4 x float> %lambda)
  br i1 %project, label %screen, label %add
screen:
  %jac = call float @pbrt_projection_jacobian(i32 %x, i32 %y, i32 %w, i32 %h, float %p0, float %p1)
  %jac4 = call <4 x float> @splat4(float %jac)
  %proj = fmul <4 x float> %L, %jac4
  br label %add
add:
  %value = phi <4 x float> [ %L, %spectrum ], [ %proj, %screen ]
  %sum = fadd <4 x float> %acc, %value
  %inc = add nuw i64 %i, 1
  %xn = add nuw nsw i32 %x, 1
  %endrow = icmp eq i32 %xn, %w
  %xnext = select i1 %endrow, i32 0, i32 %xn
  %step = zext i1 %endrow to i32
  %ynext = add nuw nsw i32 %y, %step
  %more = icmp ult i32 %ynext, %h
  br i1 %more, label %pixel, label %finish
finish:
  %count = uitofp i64 %inc to float
  %divisor = call <4 x float> @splat4(float %count)
  %scale4 = call <4 x float> @splat4(float %factor)
  %scaled = fmul <4 x float> %scale4, %sum
  %phi = fdiv <4 x float> %scaled, %divisor
  ret <4 x float> %phi
}

; The first channel of a goniometric map modulates the emitter spectrum.
define internal <4 x float> @gonio_phi(ptr captures(none) %img, <4 x float> %I) nounwind memory(read) {
entry:
  %i4 = call <4 x float> @splat4(float 4.0)
  %pi = call <4 x float> @splat4(float f0x40490FDB)
  %t = fmul <4 x float> %I, %i4
  %base = fmul <4 x float> %t, %pi
  %missing = icmp eq ptr %img, null
  br i1 %missing, label %constant, label %size
size:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %width = icmp sgt i32 %w, 0
  %height = icmp sgt i32 %h, 0
  %valid = and i1 %width, %height
  br i1 %valid, label %pixel, label %constant
constant:
  ret <4 x float> %base
pixel:
  %x = phi i32 [ 0, %size ], [ %xnext, %pixel ]
  %y = phi i32 [ 0, %size ], [ %ynext, %pixel ]
  %acc = phi float [ 0.0, %size ], [ %sum, %pixel ]
  %g = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 0)
  %sum = fadd float %acc, %g
  %xn = add nuw nsw i32 %x, 1
  %endrow = icmp eq i32 %xn, %w
  %xnext = select i1 %endrow, i32 0, i32 %xn
  %step = zext i1 %endrow to i32
  %ynext = add nuw nsw i32 %y, %step
  %more = icmp ult i32 %ynext, %h
  br i1 %more, label %pixel, label %finish
finish:
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %n = mul nuw i64 %w64, %h64
  %count = uitofp i64 %n to float
  %d = call <4 x float> @splat4(float %count)
  %s = call <4 x float> @splat4(float %sum)
  %scaled = fmul <4 x float> %base, %s
  %phi = fdiv <4 x float> %scaled, %d
  ret <4 x float> %phi
}

; Exact v4 DiffuseAreaLight::Phi(): sum ClampZero(rgb) illuminant spectra in (y, x) scan order.
define internal <4 x float> @area_image_phi_sum(ptr captures(none) %img, <4 x float> %lambda) nounwind memory(read) {
entry:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %bw = icmp sle i32 %w, 0
  %bh = icmp sle i32 %h, 0
  %bad = or i1 %bw, %bh
  br i1 %bad, label %ret0, label %y_loop
ret0:
  ret <4 x float> zeroinitializer
y_loop:
  %y = phi i32 [ 0, %entry ], [ %y1, %y_next ]
  %sum_y = phi <4 x float> [ zeroinitializer, %entry ], [ %sum_x, %y_next ]
  %yd = icmp sge i32 %y, %h
  br i1 %yd, label %done, label %x_loop
x_loop:
  %x = phi i32 [ 0, %y_loop ], [ %x1, %x_loop ]
  %sum_x0 = phi <4 x float> [ %sum_y, %y_loop ], [ %sum_x, %x_loop ]
  %r0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %g0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %b0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %r = call float @fmax_z(float %r0, float 0.0)
  %g = call float @fmax_z(float %g0, float 0.0)
  %b = call float @fmax_z(float %b0, float 0.0)
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %s = call <4 x float> @pbrt_image_illuminant(ptr %img, %struct.Vec3f %rgb, <4 x float> %lambda)
  %sum_x = fadd <4 x float> %sum_x0, %s
  %x1 = add i32 %x, 1
  %xm = icmp slt i32 %x1, %w
  br i1 %xm, label %x_loop, label %y_next
y_next:
  %y1 = add i32 %y, 1
  br label %y_loop
done:
  ret <4 x float> %sum_y
}

define internal <4 x float> @area_image_phi_from_sum(ptr captures(none) %light, ptr captures(none) %img, <4 x float> %sum) nounwind memory(read) {
entry:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %bw = icmp sle i32 %w, 0
  %bh = icmp sle i32 %h, 0
  %bad = or i1 %bw, %bh
  br i1 %bad, label %ret0, label %calc
ret0:
  ret <4 x float> zeroinitializer
calc:
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %scale = load float, ptr %f3, align 4
  %area = load float, ptr %f6, align 4
  %flags = load i32, ptr %f9, align 4
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %npix_f = uitofp i64 %npix to float
  %sc_per = fdiv float %scale, %npix_f
  %vsc = call <4 x float> @splat4(float %sc_per)
  %L = fmul <4 x float> %sum, %vsc
  %sides = and i32 %flags, 1
  %two = icmp ne i32 %sides, 0
  %k = select i1 %two, float f0x40C90FDB, float f0x40490FDB
  %measure = fmul float %k, %area
  %m = call <4 x float> @splat4(float %measure)
  %phi = fmul <4 x float> %L, %m
  ret <4 x float> %phi
}

define dso_local <4 x float> @pbrt_light_phi(ptr captures(none) %light, <4 x float> %lambda) nounwind memory(read) {
entry:
  %kind = load i32, ptr %light, align 4
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %scale = load float, ptr %f3, align 4
  %p0 = load float, ptr %f6, align 4
  %p1 = load float, ptr %f7, align 4
  %image = load ptr, ptr %f11, align 8
  %data = load ptr, ptr %f12, align 8
  switch i32 %kind, label %constant [
    i32 3, label %area_chk
    i32 5, label %env
    i32 6, label %proj
    i32 8, label %portal
  ]
area_chk:
  %has_aimg = icmp ne ptr %image, null
  br i1 %has_aimg, label %area_img, label %constant
area_img:
  %asum = call <4 x float> @area_image_phi_sum(ptr %image, <4 x float> %lambda)
  %aphi = call <4 x float> @area_image_phi_from_sum(ptr %light, ptr %image, <4 x float> %asum)
  ret <4 x float> %aphi
portal:
  %points = load ptr, ptr %f13, align 8
  %pt = call <4 x float> @pbrt_portal_phi(ptr %data, ptr %points, ptr %image, float %scale, <4 x float> %lambda)
  ret <4 x float> %pt
proj:
  %projection = call <4 x float> @image_phi(ptr %image, ptr null, <4 x float> %lambda, float %scale, float %p0, float %p1, i1 true)
  ret <4 x float> %projection
env:
  %has_map = icmp ne ptr %data, null
  br i1 %has_map, label %lookup, label %evaluate
lookup:
  %pp = getelementptr %struct.PiecewiseConstant2D, ptr %data, i64 0, i32 11
  %pack = load ptr, ptr %pp, align 8
  br label %evaluate
evaluate:
  %packed = phi ptr [ %pack, %lookup ], [ null, %env ]
  %inf = call <4 x float> @image_phi(ptr %image, ptr %packed, <4 x float> %lambda, float %scale, float %p0, float 1.0, i1 false)
  ret <4 x float> %inf
constant:
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %S = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lambda)
  %sf = call <4 x float> @splat4(float %scale)
  %I = fmul <4 x float> %S, %sf
  %pi = call <4 x float> @splat4(float f0x40490FDB)
  %r2 = fmul float %p0, %p0
  switch i32 %kind, label %point [
    i32 1, label %spot
    i32 2, label %distant
    i32 3, label %area
    i32 4, label %uniform
    i32 7, label %gonio
  ]
point:
  %f = fmul float f0x41490FDB, %scale
  %fp = call <4 x float> @splat4(float %f)
  %pt_phi = fmul <4 x float> %fp, %S
  ret <4 x float> %pt_phi
spot:
  %inner = fsub float 1.0, %p1
  %diff = fsub float %p1, %p0
  %ring = fmul float %diff, 0.5
  %cone = fadd float %inner, %ring
  %cone4 = call <4 x float> @splat4(float %cone)
  %twice = fadd <4 x float> %I, %I
  %hemi = fmul <4 x float> %twice, %pi
  %spot_phi = fmul <4 x float> %hemi, %cone4
  ret <4 x float> %spot_phi
distant:
  %radiance = fmul <4 x float> %I, %pi
  %r4 = call <4 x float> @splat4(float %r2)
  %sun = fmul <4 x float> %radiance, %r4
  ret <4 x float> %sun
area:
  %flags = load i32, ptr %f9, align 4
  %sides = and i32 %flags, 1
  %two = icmp ne i32 %sides, 0
  %k = select i1 %two, float f0x40C90FDB, float f0x40490FDB
  %measure = fmul float %k, %p0
  %m = call <4 x float> @splat4(float %measure)
  %area_phi = fmul <4 x float> %I, %m
  ret <4 x float> %area_phi
uniform:
  %fourpi2 = fmul float f0x41490FDB, f0x40490FDB
  %sphere = fmul float %fourpi2, %r2
  %su = fmul float %sphere, %scale
  %u = call <4 x float> @splat4(float %su)
  %uniform_phi = fmul <4 x float> %u, %S
  ret <4 x float> %uniform_phi
gonio:
  %gn = call <4 x float> @gonio_phi(ptr %image, <4 x float> %I)
  ret <4 x float> %gn
}

define dso_local void @pbrt_light_sampler_init(ptr %ls, i32 %kind, ptr %lights, i32 %n_lights, ptr %meshes) nounwind {
entry:
  %pcnt = alloca i32, align 4
  %tmp_lb = alloca %struct.LightBounds, align 4
  %root_lb = alloca %struct.LightBounds, align 4
  %phi_cache_img = alloca ptr, align 8
  %phi_cache_sum = alloca <4 x float>, align 16
  %lb_cache_img = alloca ptr, align 8
  %lb_cache_avg = alloca float, align 4
  store ptr null, ptr %phi_cache_img, align 8
  store <4 x float> zeroinitializer, ptr %phi_cache_sum, align 16
  store ptr null, ptr %lb_cache_img, align 8
  store float 0.0, ptr %lb_cache_avg, align 4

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

  store %struct.PowerAlias zeroinitializer, ptr %f3, align 8
  %empty = icmp sle i32 %n_lights, 0
  br i1 %empty, label %done, label %dispatch

dispatch:
  %n64 = zext i32 %n_lights to i64
  %pb = mul i64 %n64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %power = icmp eq i32 %kind, 1
  br i1 %power, label %init_pow, label %chk_bvh

init_pow:
  %wavelengths = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lambda = extractvalue %struct.SampledWavelengths %wavelengths, 0
  %pdf = extractvalue %struct.SampledWavelengths %wavelengths, 1
  %bytes = mul nuw i64 %pb, 3
  %pmf = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes)
  %thresholds = getelementptr float, ptr %pmf, i64 %n64
  %aliases = getelementptr float, ptr %thresholds, i64 %n64
  %oom = icmp eq ptr %pmf, null
  br i1 %oom, label %uniform, label %ploop
ploop:
  %pi = phi i64 [ 0, %init_pow ], [ %pi1, %ploop_next ]
  %acc = phi double [ 0.0, %init_pow ], [ %sum, %ploop_next ]
  %light = getelementptr %struct.PbrtLight, ptr %lights, i64 %pi
  %pl_k = load i32, ptr %light, align 4
  %pl_is_a = icmp eq i32 %pl_k, 3
  br i1 %pl_is_a, label %pl_chk_img, label %pl_std_phi
pl_chk_img:
  %pl_ip = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %pl_img = load ptr, ptr %pl_ip, align 8
  %pl_hi = icmp ne ptr %pl_img, null
  br i1 %pl_hi, label %pl_img_chk, label %pl_std_phi
pl_img_chk:
  %pc_img = load ptr, ptr %phi_cache_img, align 8
  %pc_hit = icmp eq ptr %pl_img, %pc_img
  br i1 %pc_hit, label %pl_img_hit, label %pl_img_miss
pl_img_hit:
  %pc_sum = load <4 x float>, ptr %phi_cache_sum, align 16
  br label %pl_img_eval
pl_img_miss:
  %new_sum = call <4 x float> @area_image_phi_sum(ptr %pl_img, <4 x float> %lambda)
  store ptr %pl_img, ptr %phi_cache_img, align 8
  store <4 x float> %new_sum, ptr %phi_cache_sum, align 16
  br label %pl_img_eval
pl_img_eval:
  %use_sum = phi <4 x float> [ %pc_sum, %pl_img_hit ], [ %new_sum, %pl_img_miss ]
  %flux_img = call <4 x float> @area_image_phi_from_sum(ptr %light, ptr %pl_img, <4 x float> %use_sum)
  br label %ploop_next
pl_std_phi:
  %flux_std = call <4 x float> @pbrt_light_phi(ptr %light, <4 x float> %lambda)
  br label %ploop_next
ploop_next:
  %flux = phi <4 x float> [ %flux_img, %pl_img_eval ], [ %flux_std, %pl_std_phi ]
  %corrected = call <4 x float> @pbrt_spec_safe_div(<4 x float> %flux, <4 x float> %pdf)
  ; SampledSpectrum::Average accumulates in order, not by pairs.
  %a = extractelement <4 x float> %corrected, i32 0
  %b = extractelement <4 x float> %corrected, i32 1
  %c = extractelement <4 x float> %corrected, i32 2
  %d = extractelement <4 x float> %corrected, i32 3
  %ab = fadd float %a, %b
  %abc = fadd float %ab, %c
  %abcd = fadd float %abc, %d
  %pw = fmul float %abcd, 0.25
  %dp = getelementptr float, ptr %thresholds, i64 %pi
  store float %pw, ptr %dp, align 4
  %wd = fpext float %pw to double
  %sum = fadd double %acc, %wd
  %pi1 = add nuw i64 %pi, 1
  %last = icmp eq i64 %pi1, %n64
  br i1 %last, label %check_sum, label %ploop
check_sum:
  %finite = fcmp olt double %sum, f0x7FF0000000000000
  ; Each black emitter retains zero weight. If all are black v4 builds
  ; a uniform AliasTable (same intervals and remapping as Uniform).
  %positive = fcmp ogt double %sum, 0.0
  %use_alias = and i1 %finite, %positive
  br i1 %use_alias, label %pbuild, label %discard
pbuild:
  %built = call i1 @pbrt_alias_build(ptr %thresholds, ptr %aliases, i32 %n_lights, double %sum, ptr %pmf)
  br i1 %built, label %publish, label %discard
publish:
  %power_desc0 = insertvalue %struct.PowerAlias poison, ptr %pmf, 0
  %power_desc1 = insertvalue %struct.PowerAlias %power_desc0, ptr %thresholds, 1
  %power_desc2 = insertvalue %struct.PowerAlias %power_desc1, ptr %aliases, 2
  %dist = insertvalue %struct.PowerAlias %power_desc2, double %sum, 3
  store %struct.PowerAlias %dist, ptr %f3, align 8
  br label %done
discard:
  call void @lml_free(ptr %pmf)
  br label %uniform
uniform:
  store i32 0, ptr %f0, align 4
  br label %done

chk_bvh:
  %is_bvh = icmp eq i32 %kind, 2
  %is_ex = icmp eq i32 %kind, 3
  %spatial = or i1 %is_ex, %is_bvh
  br i1 %spatial, label %init_bvh, label %done

init_bvh:
  %pb64 = shl i64 %n64, 3 ; i64 trails per light
  %inf_arr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pb)
  %trails = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pb64)
  %depths = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pb)
  %is_inf = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pb)
  %lbp_sz_p = getelementptr %struct.LBPrim, ptr null, i64 1
  %lbp_sz = ptrtoint ptr %lbp_sz_p to i64
  %lpb = mul i64 %n64, %lbp_sz
  %lbprims = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %lpb)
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
  %cat = call i32 @lbvh_compute_light_bounds(ptr %clp, ptr %meshes, ptr %tmp_lb, ptr %lb_cache_img, ptr %lb_cache_avg)
  ; The BVH drops zero power lights. The reservoir must visit their slots.
  %zero = icmp eq i32 %cat, 2
  %retain = and i1 %is_ex, %zero
  br i1 %retain, label %black, label %categorize
black:
  store %struct.LightBounds zeroinitializer, ptr %tmp_lb, align 4
  br label %add_fin
categorize:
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
  br i1 %is_ex, label %store_exhaustive, label %bvh_ready

store_exhaustive:
  ; Kind 3 owns LBPrim[] in field 8 instead of BVH bit trails.
  call void @lml_free(ptr %trails)
  call void @lml_free(ptr %depths)
  store ptr null, ptr %f9, align 8
  store ptr %lbprims, ptr %f8, align 8
  store i32 %n_fin, ptr %f5, align 4
  br label %done

bvh_ready:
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
  %pairs_raw = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pbytes)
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
  %sl_box = extractvalue %struct.LightBounds %sl_lb, 0
  %sl_compact = call %struct.LightBounds @lb_compact(%struct.LightBounds %sl_lb, %struct.Bounds3f %sl_box)
  %sl_emp = call %struct.LightBounds @lb_empty()
  %sl_ref = xor i32 %sl_id, -1
  call void @lb_fill_sibling_pair(ptr %pairs, %struct.LightBounds %sl_compact, %struct.LightBounds %sl_emp, i32 %sl_ref, i32 0)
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
  ; Only positive-power finite sources set the global quantization range.
  %empty_global = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %all_bounds
all_bounds:
  %ai = phi i32 [ 0, %build_multi ], [ %next_ai, %all_bounds ]
  %box = phi %struct.Bounds3f [ %empty_global, %build_multi ], [ %all, %all_bounds ]
  %ap = getelementptr inbounds %struct.LBPrim, ptr %lbprims, i32 %ai, i32 1, i32 0
  %finite_box = load %struct.Bounds3f, ptr %ap, align 4
  %all = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %box, %struct.Bounds3f %finite_box)
  %next_ai = add i32 %ai, 1
  %complete = icmp eq i32 %next_ai, %n_fin
  br i1 %complete, label %build_root, label %all_bounds
build_root:
  store i32 0, ptr %pcnt, align 4
  %root = call i32 @lbvh_build_rec(ptr %lbprims, i32 0, i32 %n_fin, ptr %pairs, ptr %pcnt, ptr %trails, ptr %depths, i64 0, i32 0, ptr %root_lb, %struct.Bounds3f %all)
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
  %pmf = load ptr, ptr %f3, align 8
  call void @lml_free(ptr %pmf)
  store %struct.PowerAlias zeroinitializer, ptr %f3, align 8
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

; UniformLightSampler and the infinite-light PMF use a binary32 numerator.
define dso_local float @pbrt_uniform_light_pmf(i32 %count) alwaysinline nounwind memory(none) {
entry:
  %uniform_count = sitofp i32 %count to float
  %uniform_share = fdiv float 1.0, %uniform_count
  ret float %uniform_share
}

; Sample one light index given receiving position p and shading normal n ((0,0,0) for media);
; writes PMF into *out_pmf; returns -1 if no light has nonzero importance.
define dso_local i32 @pbrt_light_sampler_sample(ptr noalias captures(none) %ls, %struct.Vec3f %p, %struct.Vec3f %n, float %u_in, ptr noalias captures(none) %out_pmf) nounwind {
entry:
  %pick = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, float %u_in, ptr %out_pmf)
  %id = extractvalue { i32, float } %pick, 0
  ret i32 %id
}

; Conditional on picking light i in [a,b), (u-a)/(b-a) is uniform.
; Each triangle is already a light, so its sample requires no extra dimension.
define dso_local { i32, float } @pbrt_light_sampler_sample_remapped(ptr noalias captures(none) %ls, %struct.Vec3f %p, %struct.Vec3f %n, float %u_in, ptr noalias captures(none) %out_pmf) nounwind {
entry:
  %ex_rng = alloca [2 x i64], align 8
  %fraction_p = alloca float, align 4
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
  ret { i32, float } { i32 -1, float 0.0 }

disp:
  switch i32 %kind, label %k_unif [
    i32 0, label %k_unif
    i32 1, label %k_pow
    i32 2, label %k_bvh
    i32 3, label %k_bvh
  ]

k_unif:
  %nlf = sitofp i32 %nl to float
  %uf = fmul float %u_in, %nlf
  %nlm1 = sub i32 %nl, 1
  %idx = call i32 @safe_fptosi_clamped(float %uf, i32 %nlm1)
  %pmf_u = call float @pbrt_uniform_light_pmf(i32 %nl)
  store float %pmf_u, ptr %out_pmf, align 4
  %ui = sitofp i32 %idx to float
  %rem_u = fsub float %uf, %ui
  br label %selected

k_pow:
  %dist = load %struct.PowerAlias, ptr %f3, align 8
  %pmfs = extractvalue %struct.PowerAlias %dist, 0
  %q = extractvalue %struct.PowerAlias %dist, 1
  %aliases = extractvalue %struct.PowerAlias %dist, 2
  %u_pw = call float @pbrt_clampf(float %u_in, float 0.0, float f0x3F7FFFFF)
  %idx_pw = call i32 @pbrt_alias_sample(ptr %q, ptr %aliases, i32 %nl, float %u_pw, ptr %fraction_p)
  %pp = getelementptr float, ptr %pmfs, i32 %idx_pw
  %pmf_pw = load float, ptr %pp, align 4
  store float %pmf_pw, ptr %out_pmf, align 4
  %rem_p = load float, ptr %fraction_p, align 4
  br label %selected

k_bvh:
  %bdata = load ptr, ptr %f4, align 8
  %np = load i32, ptr %f5, align 4
  %n_inf = load i32, ptr %f7, align 4
  %has_bd = icmp ne ptr %bdata, null
  %np_pos = icmp sgt i32 %np, 0
  %is_ex = icmp eq i32 %kind, 3
  %spatial_data = or i1 %is_ex, %has_bd
  %has_bvh = and i1 %spatial_data, %np_pos
  %b_one = zext i1 %has_bvh to i32
  %tot_top = add i32 %n_inf, %b_one
  %tot_zero = icmp sle i32 %tot_top, 0
  br i1 %tot_zero, label %ret_none, label %k_bvh_go

k_bvh_go:
  %u_cl = call float @pbrt_clampf(float %u_in, float 0.0, float f0x3F7FFFFF)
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
  %u_inf = call float @llvm.minnum.f32(float %u_inf0, float f0x3F7FFFFF)
  %ii_f = fmul float %u_inf, %n_inf_f
  %nim1 = sub i32 %n_inf, 1
  %ii = call i32 @safe_fptosi_clamped(float %ii_f, i32 %nim1)
  %ii64 = sext i32 %ii to i64
  %lp_i = getelementptr inbounds i32, ptr %inf_arr, i64 %ii64
  %lid_i = load i32, ptr %lp_i, align 4
  %pmf_i = fdiv float %p_inf, %n_inf_f
  store float %pmf_i, ptr %out_pmf, align 4
  %inf_idx = sitofp i32 %ii to float
  %rem_inf = fsub float %ii_f, %inf_idx
  br label %selected

bvh_tree:
  %p_tree = fsub float 1.0, %p_inf
  %pt_ok = fcmp ogt float %p_tree, 0.0
  br i1 %pt_ok, label %bvh_tree_go, label %ret_none

bvh_tree_go:
  %u0 = fsub float %u_cl, %p_inf
  %u_t0 = fdiv float %u0, %p_tree
  %u_t = call float @pbrt_clampf(float %u_t0, float 0.0, float f0x3F7FFFFF)

  br i1 %is_ex, label %ex_sample, label %bvh_walk

ex_sample:
  %f8 = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 8
  %prims = load ptr, ptr %f8, align 8
  %ub = bitcast float %u_t to i32
  %ub64 = zext i32 %ub to i64
  %seq = call i64 @lml_mix_bits(i64 %ub64)
  %offset = call i64 @lml_mix_bits(i64 %seq)
  call void @lml_rng_set_sequence(ptr %ex_rng, i64 %seq, i64 %offset)
  %ex = call { i32, float } @exhaustive_bounded(ptr %prims, i32 %np, %struct.Vec3f %p, %struct.Vec3f %n, ptr %ex_rng, i32 -1)
  %eid = extractvalue { i32, float } %ex, 0
  %eprob = extractvalue { i32, float } %ex, 1
  %epmf = fmul float %p_tree, %eprob
  store float %epmf, ptr %out_pmf, align 4
  ; No selection interval exists here. A mesh uses a fresh draw from the
  ; reservoir's private PCG, never the u which determined its light ID.
  %face = call float @pbrt_rng_uniform_f32(ptr %ex_rng)
  %ex_ok = icmp sge i32 %eid, 0
  br i1 %ex_ok, label %selected, label %ret_none

bvh_walk:
  %pairs_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 0
  %sli_p = getelementptr inbounds %struct.LightBVHData, ptr %bdata, i64 0, i32 3
  %pairs = load ptr, ptr %pairs_p, align 8
  %sli = load i32, ptr %sli_p, align 4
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
  %nx2 = phi <2 x float> [ zeroinitializer, %bvh_walk ], [ %nx2_v, %norm_n ]
  %ny2 = phi <2 x float> [ zeroinitializer, %bvh_walk ], [ %ny2_v, %norm_n ]
  %nz2 = phi <2 x float> [ zeroinitializer, %bvh_walk ], [ %nz2_v, %norm_n ]

  %is_single = icmp sge i32 %sli, 0
  br i1 %is_single, label %single_leaf, label %descend

single_leaf:
  %vimp_s = call <2 x float> @lbvh_pair_imp2(ptr %pairs, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %imp_s0 = extractelement <2 x float> %vimp_s, i32 0
  %s_ok = fcmp ogt float %imp_s0, 0.0
  br i1 %s_ok, label %single_hit, label %ret_none
single_hit:
  store float %p_tree, ptr %out_pmf, align 4
  br label %selected

descend:
  %cur = phi i32 [ 0, %after_n ], [ %next_ref, %desc_cont ]
  %u_cur = phi float [ %u_t, %after_n ], [ %u_next, %desc_cont ]
  %pmf_cur = phi float [ %p_tree, %after_n ], [ %pmf_next, %desc_cont ]
  %cur64 = sext i32 %cur to i64
  %pair = getelementptr inbounds %struct.LightSiblingPair, ptr %pairs, i64 %cur64
  %vimp = call <2 x float> @lbvh_pair_imp2(ptr %pair, <2 x float> %px2, <2 x float> %py2, <2 x float> %pz2, <2 x float> %nx2, <2 x float> %ny2, <2 x float> %nz2, i1 %has_n)
  %ci0_raw = extractelement <2 x float> %vimp, i32 0
  %ci1_raw = extractelement <2 x float> %vimp, i32 1
  %sum_raw = fadd float %ci0_raw, %ci1_raw
  %sum_inf = fcmp oeq float %sum_raw, f0x7F800000
  %ci0_h = fmul float %ci0_raw, 0.5
  %ci1_h = fmul float %ci1_raw, 0.5
  %sum_h = fadd float %ci0_h, %ci1_h
  %ci0 = select i1 %sum_inf, float %ci0_h, float %ci0_raw
  %ci1 = select i1 %sum_inf, float %ci1_h, float %ci1_raw
  %sum_w = select i1 %sum_inf, float %sum_h, float %sum_raw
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
  %u_next = call float @pbrt_clampf(float %u_n0, float 0.0, float f0x3F7FFFFF)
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
  br label %selected

selected:
  %id = phi i32 [ %eid, %ex_sample ], [ %idx, %k_unif ], [ %idx_pw, %k_pow ], [ %lid_i, %bvh_inf_ok ], [ %sli, %single_hit ], [ %lid_leaf, %bvh_leaf ]
  %fraction = phi float [ %face, %ex_sample ], [ %rem_u, %k_unif ], [ %rem_p, %k_pow ], [ %rem_inf, %bvh_inf_ok ], [ %u_t, %single_hit ], [ %u_next, %bvh_leaf ]
  %u_face = call float @pbrt_clampf(float %fraction, float 0.0, float f0x3F7FFFFF)
  %r0 = insertvalue { i32, float } poison, i32 %id, 0
  %r = insertvalue { i32, float } %r0, float %u_face, 1
  ret { i32, float } %r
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
    i32 3, label %p_bvh
  ]

p_unif:
  %ru = call float @pbrt_uniform_light_pmf(i32 %nl)
  ret float %ru

p_pow:
  %pmfs = load ptr, ptr %f3, align 8
  %pp = getelementptr float, ptr %pmfs, i32 %light_id
  %pmf_lookup = load float, ptr %pp, align 4
  ret float %pmf_lookup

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
  %is_ex = icmp eq i32 %kind, 3
  %spatial_data = or i1 %is_ex, %has_bd
  %has_bvh = and i1 %spatial_data, %np_pos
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
  %pmf_i = call float @pbrt_uniform_light_pmf(i32 %tot_top)
  ret float %pmf_i

pb_tree:
  %trails = load ptr, ptr %f8, align 8
  %tr_n = icmp eq ptr %trails, null
  %no_tr = xor i1 %has_bvh, true
  %tb_bad = or i1 %tr_n, %no_tr
  br i1 %tb_bad, label %ret0, label %pb_tree_ok

pb_tree_ok:
  br i1 %is_ex, label %ex_lookup, label %tree_lookup

ex_lookup:
  %ex = call { i32, float } @exhaustive_bounded(ptr %trails, i32 %np, %struct.Vec3f %p, %struct.Vec3f %n, ptr null, i32 %light_id)
  %q = extractvalue { i32, float } %ex, 1
  %ex_ni = sitofp i32 %n_inf to float
  %ex_pi = fdiv float %ex_ni, %tot_top_f
  %ex_pi_d = fpext float %ex_pi to double
  %ex_share = fsub double 1.0, %ex_pi_d
  %qd = fpext float %q to double
  %pd = fmul double %qd, %ex_share
  %ex_pmf = fptrunc double %pd to float
  ret float %ex_pmf

tree_lookup:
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
  %nx2 = phi <2 x float> [ zeroinitializer, %tree_lookup ], [ %nx2_v, %p_norm_n ]
  %ny2 = phi <2 x float> [ zeroinitializer, %tree_lookup ], [ %ny2_v, %p_norm_n ]
  %nz2 = phi <2 x float> [ zeroinitializer, %tree_lookup ], [ %nz2_v, %p_norm_n ]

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
  %ci0_raw = extractelement <2 x float> %vimp, i32 0
  %ci1_raw = extractelement <2 x float> %vimp, i32 1
  %sum_raw = fadd float %ci0_raw, %ci1_raw
  %sum_inf = fcmp oeq float %sum_raw, f0x7F800000
  %ci0_h = fmul float %ci0_raw, 0.5
  %ci1_h = fmul float %ci1_raw, 0.5
  %sum_h = fadd float %ci0_h, %ci1_h
  %ci0 = select i1 %sum_inf, float %ci0_h, float %ci0_raw
  %ci1 = select i1 %sum_inf, float %ci1_h, float %ci1_raw
  %sum_w = select i1 %sum_inf, float %sum_h, float %sum_raw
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
