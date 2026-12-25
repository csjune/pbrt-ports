; lib/core/media.ll -- Participating Media (Homogeneous, UniformGrid, RGBGrid, Cloud, NanoVDB)
; + 16x16x16 (Grid/RGBGrid) & 64x64x64 (NanoVDB) MajorantGrid construction
; + exact pbrt-v4 3D DDA MajorantIterator with empty-voxel skipping.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
; Baked spectral + NanoVDB fast-path sidecar stored at f20 (192 bytes = 3 cache lines):
;   offset 0 for Homo/Cloud, offset 16384 for Grid/RGBGrid, offset 1048576 for NanoVDB (64^3):
;   0: magic (0x4D454442414B4531 = 5567905677702612273),
;   1: nv_flags (bit 0 = achromatic NanoVDB ratio-track ready, bit 1 = non-emissive delta-track ready),
;   2: sa_poly4, 3: ss_poly4, 4: le_poly4,
;   5: sa_grid_poly4 (<4 x float>*), 6: ss_grid_poly4, 7: le_grid_poly4,
;   8: nv_params ({st_sc, inv_st, p_abs_fac, 0}), 9: nv_inv_dg ({1/dgx, 1/dgy, 1/dgz, 0}),
;   10..12: nv_nc0..nv_nc2 (columns of NanoVDB inv_mat_f), 13: nv_nb (-N * tv)
%struct.MedBaked = type {
  i64, i64,
  <4 x float>, <4 x float>, <4 x float>,
  ptr, ptr, ptr,
  <4 x float>, <4 x float>,
  <4 x float>, <4 x float>, <4 x float>, <4 x float>
}

; %struct.PbrtMedium:
;   0: kind (0=Homogeneous, 1=UniformGrid, 2=RGBGrid, 3=Cloud, 4=NanoVDB)
;   1: renderFromMed (Transform: m=renderFromMed, mInv=medFromRender)
;   2: bounds (Bounds3f in medium space)
;   3: sigma_a_rgb, 4: sigma_s_rgb, 5: le_rgb
;   6: sigma_scale, 7: le_scale, 8: g
;   9: temp_offset, 10: temp_scale
;  11: nx, 12: ny, 13: nz
;  14: density_ptr (float*), 15: temp_ptr (float*), 16: lescale_ptr (float*)
;  17: rgb_sa_ptr (Vec3f*), 18: rgb_ss_ptr (Vec3f*), 19: rgb_le_ptr (Vec3f*)
;  20: maj_grid_ptr (float[16*16*16])
;  21: is_emissive (i32)
;  22: cloud_density, 23: cloud_wispiness, 24: cloud_freq
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr]
}

; Returned by @pbrt_medium_sample_point: sigma_a, sigma_s, Le, g
%struct.MediumProps = type { <4 x float>, <4 x float>, <4 x float>, float }

; Returned by @pbrt_medium_iter_next: tMin, tMax, sigma_maj, valid
%struct.MajorantSeg = type { float, float, <4 x float>, i32 }

; Stateful iterator (Homogeneous or 3D DDA over 16x16x16 / 64x64x64 MajorantGrid):
;  0:is_dda (0=homo, 1=16^3 DDA, 2=64^3 DDA), 1:called, 2:tMin, 3:tMax, 4:sigma_t, 5:grid_ptr,
;  6:next_t[3], 7:delta_t[3], 8:step[3], 9:limit[3], 10:voxel[3]
%struct.MajorantIter = type {
  i32, i32, float, float, <4 x float>, ptr,
  [3 x float], [3 x float], [3 x i32], [3 x i32], [3 x i32]
}
; Stack-allocated per-ray medium cache (shared only by media.ll & volpath.ll; zero ABI change!)
;  0:mode (0=fallback, 1=NanoVDB index-space + cached spectra), 1:em_mode (0=none, 1=temp_grid, 2=rgb_le),
;  2:g, 3:lscale, 4:sa_unit, 5:ss_unit, 6:st_unit, 7:le_unit,
;  8:idx_d_ro, 9:idx_d_rd, 10:idx_t_ro, 11:idx_t_rd, 12:toff, 13:tsc
%struct.MedRayCache = type {
  i32, i32, float, float,
  <4 x float>, <4 x float>, <4 x float>, <4 x float>,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float
}
%struct.PbrtNanoVDBGrid = type {
  ptr, i64,
  i64,
  i32, i32,
  i32, float,
  [9 x float],
  [3 x float],
  i64,
  ptr, i32, i32
}
%struct.PbrtNanoVDBAccessor = type {
  ptr,
  i32, i32, i32,
  i32, i32, i32,
  i32, i32, i32,
  i32,
  i64, i64, i64
}
; Parallel job context for 64x64x64 NanoVDB MajorantGrid Z-slice build
%struct.NvdbMajJob = type {
  ptr, ptr,
  float, float, float,
  float, float, float,
  i32, i32, i32,
  i32, i32, i32
}
%struct.LmlRng = type { i64, i64 }

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare float @llvm.fabs.f32(float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.floor.f32(float)
declare double @llvm.floor.f64(double)
declare double @llvm.ceil.f64(double)
declare double @llvm.minnum.f64(double, double)
declare double @llvm.maxnum.f64(double, double)
declare <4 x float> @llvm.floor.v4f32(<4 x float>)
declare float @llvm.fma.f32(float, float, float)
declare float @llvm.fmuladd.f32(float, float, float)
declare <2 x float> @llvm.fmuladd.v2f32(<2 x float>, <2 x float>, <2 x float>)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare i1 @llvm.expect.i1(i1, i1)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_lerpf(float, float, float) memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @pbrt_perlin_noise3(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr captures(none), %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr captures(none), %struct.Vec3f) memory(read)
declare <4 x float> @pbrt_unbounded_in_space(ptr, %struct.Vec3f, <4 x float>) memory(read)
declare <4 x float> @pbrt_illuminant_in_space(ptr, %struct.Vec3f, <4 x float>) memory(read)
declare ptr @pbrt_rgb_source_space(ptr captures(none)) nounwind memory(argmem: read)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr captures(none), <4 x float>) memory(read)
declare <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr, %struct.Vec3f) memory(read)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>) memory(none)
declare <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr, <4 x float>, <4 x float>) memory(read)
declare void @pbrt_nanovdb_free(ptr) nounwind
declare void @pbrt_nanovdb_extrema(ptr, ptr, ptr) nounwind
declare void @pbrt_nanovdb_index_bounds(ptr, ptr, ptr) nounwind
declare void @pbrt_nanovdb_accessor_init(ptr captures(address_is_null), ptr) nounwind memory(argmem: write)
declare float @pbrt_nanovdb_max_nonnegative_in_index_box(ptr, ptr, i32, i32, i32, i32, i32, i32) nounwind
declare float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr captures(address_is_null), %struct.Vec3f) nounwind
; The accessor keeps a leaf pointer into the third argument across samples.
declare float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr noalias captures(none), ptr captures(none), ptr, i64, <4 x float>) nounwind
declare float @pbrt_nanovdb_sample_trilinear_world(ptr, %struct.Vec3f) nounwind
declare %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr captures(address_is_null), %struct.Vec3f) nounwind memory(argmem: read)
declare %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr captures(address_is_null), %struct.Vec3f) nounwind memory(argmem: read)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal <4 x float> @lerp4(float %t, <4 x float> %a, <4 x float> %b) nounwind memory(none) alwaysinline {
entry:
  %vt = call <4 x float> @splat4(float %t)
  %omt = fsub float 1.0, %t
  %vomt = call <4 x float> @splat4(float %omt)
  %pa = fmul <4 x float> %vomt, %a
  %r = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vt, <4 x float> %b, <4 x float> %pa)
  ret <4 x float> %r
}

define internal float @lerp1(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %omt = fsub float 1.0, %t
  %pa = fmul float %omt, %a
  %r = call float @llvm.fmuladd.f32(float %t, float %b, float %pa)
  ret float %r
}

define internal ptr @med_get_baked(ptr %med, i32 %kind) nounwind memory(read) alwaysinline {
entry:
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %p20 = load ptr, ptr %f20, align 8
  %is_null = icmp eq ptr %p20, null
  br i1 %is_null, label %ret_null, label %chk_off
chk_off:
  %is0 = icmp eq i32 %kind, 0
  %is3 = icmp eq i32 %kind, 3
  %no_grid = or i1 %is0, %is3
  %is4 = icmp eq i32 %kind, 4
  %grid_off = select i1 %is4, i64 262144, i64 4096
  %off = select i1 %no_grid, i64 0, i64 %grid_off
  %bp = getelementptr float, ptr %p20, i64 %off
  %mag = load i64, ptr %bp, align 8
  %ok = icmp eq i64 %mag, 5567905677702612273
  br i1 %ok, label %ret_bp, label %ret_null
ret_bp:
  ret ptr %bp
ret_null:
  ret ptr null
}

; Bounds3f::Offset(p) = (p - pMin) / (pMax - pMin)
define internal %struct.Vec3f @bounds_offset(%struct.Bounds3f %b, %struct.Vec3f %p) nounwind memory(none) alwaysinline {
entry:
  %p0 = extractvalue %struct.Bounds3f %b, 0
  %p1 = extractvalue %struct.Bounds3f %b, 1
  %p0x = extractvalue %struct.Vec3f %p0, 0
  %p0y = extractvalue %struct.Vec3f %p0, 1
  %p0z = extractvalue %struct.Vec3f %p0, 2
  %p1x = extractvalue %struct.Vec3f %p1, 0
  %p1y = extractvalue %struct.Vec3f %p1, 1
  %p1z = extractvalue %struct.Vec3f %p1, 2
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %dx = fsub float %p1x, %p0x
  %dy = fsub float %p1y, %p0y
  %dz = fsub float %p1z, %p0z
  %ox = fsub float %px, %p0x
  %oy = fsub float %py, %p0y
  %oz = fsub float %pz, %p0z
  %dx_ok = fcmp one float %dx, 0.0
  %dy_ok = fcmp one float %dy, 0.0
  %dz_ok = fcmp one float %dz, 0.0
  %rx0 = fdiv float %ox, %dx
  %ry0 = fdiv float %oy, %dy
  %rz0 = fdiv float %oz, %dz
  %rx = select i1 %dx_ok, float %rx0, float 0.0
  %ry = select i1 %dy_ok, float %ry0, float 0.0
  %rz = select i1 %dz_ok, float %rz0, float 0.0
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

; Ray-AABB slab intersection returning [tMin, tMax] clipped to [0, ray_tmax]
; Branchless single-vdivps SIMD slab; rejects NaN/Inf/zero-dir rays and empty bounds; handles d_i == 0 without 0*Inf NaN.
define internal i32 @bounds_intersect_t(%struct.Bounds3f %b, %struct.Vec3f %ro, %struct.Vec3f %rd, float %ray_tmax, ptr %out_t0, ptr %out_t1) nounwind alwaysinline {
entry:
  %p0 = extractvalue %struct.Bounds3f %b, 0
  %p1 = extractvalue %struct.Bounds3f %b, 1
  %p0x = extractvalue %struct.Vec3f %p0, 0
  %p0y = extractvalue %struct.Vec3f %p0, 1
  %p0z = extractvalue %struct.Vec3f %p0, 2
  %p1x = extractvalue %struct.Vec3f %p1, 0
  %p1y = extractvalue %struct.Vec3f %p1, 1
  %p1z = extractvalue %struct.Vec3f %p1, 2
  %ox = extractvalue %struct.Vec3f %ro, 0
  %oy = extractvalue %struct.Vec3f %ro, 1
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %vp0_0 = insertelement <4 x float> zeroinitializer, float %p0x, i32 0
  %vp0_1 = insertelement <4 x float> %vp0_0, float %p0y, i32 1
  %vp0 = insertelement <4 x float> %vp0_1, float %p0z, i32 2
  %vp1_0 = insertelement <4 x float> zeroinitializer, float %p1x, i32 0
  %vp1_1 = insertelement <4 x float> %vp1_0, float %p1y, i32 1
  %vp1 = insertelement <4 x float> %vp1_1, float %p1z, i32 2
  %vo_0 = insertelement <4 x float> zeroinitializer, float %ox, i32 0
  %vo_1 = insertelement <4 x float> %vo_0, float %oy, i32 1
  %vo = insertelement <4 x float> %vo_1, float %oz, i32 2
  %vd_0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, float %dx, i32 0
  %vd_1 = insertelement <4 x float> %vd_0, float %dy, i32 1
  %vd = insertelement <4 x float> %vd_1, float %dz, i32 2

  %ao = call <4 x float> @llvm.fabs.v4f32(<4 x float> %vo)
  %ad = call <4 x float> @llvm.fabs.v4f32(<4 x float> %vd)
  %o_fin = fcmp olt <4 x float> %ao, <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>
  %d_fin = fcmp olt <4 x float> %ad, <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>
  %b_ord = fcmp ole <4 x float> %vp0, %vp1
  %vok0 = and <4 x i1> %o_fin, %d_fin
  %vok = and <4 x i1> %vok0, %b_ord
  %vok_b = bitcast <4 x i1> %vok to i4
  %vok_all = icmp eq i4 %vok_b, -1
  %tm_ok = fcmp ogt float %ray_tmax, 0.0
  %dx_nz = fcmp one float %dx, 0.0
  %dy_nz = fcmp one float %dy, 0.0
  %dz_nz = fcmp one float %dz, 0.0
  %d_nz0 = or i1 %dx_nz, %dy_nz
  %d_nz = or i1 %d_nz0, %dz_nz
  %ok0 = and i1 %vok_all, %tm_ok
  %ok = and i1 %ok0, %d_nz
  br i1 %ok, label %slab, label %miss

slab:
  %vinv = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %vd
  %va0 = fsub <4 x float> %vp0, %vo
  %va1 = fsub <4 x float> %vp1, %vo
  %vt0 = fmul <4 x float> %va0, %vinv
  %vt1 = fmul <4 x float> %va1, %vinv
  %vsw = fcmp ogt <4 x float> %vt0, %vt1
  %vlo0 = select <4 x i1> %vsw, <4 x float> %vt1, <4 x float> %vt0
  %vhi_raw = select <4 x i1> %vsw, <4 x float> %vt0, <4 x float> %vt1
  ; Match pbrt-v4 Bounds3::IntersectP robust slab bound: tFar *= 1 + 2 * gamma(3)
  %vhi0 = fmul <4 x float> %vhi_raw, <float 0x3FF0000060000000, float 0x3FF0000060000000, float 0x3FF0000060000000, float 0x3FF0000060000000>

  %vdz = fcmp oeq <4 x float> %vd, zeroinitializer
  %vge = fcmp oge <4 x float> %vo, %vp0
  %vle = fcmp ole <4 x float> %vo, %vp1
  %vin = and <4 x i1> %vge, %vle
  %vlo_z = select <4 x i1> %vin, <4 x float> <float 0xFFF0000000000000, float 0xFFF0000000000000, float 0xFFF0000000000000, float 0xFFF0000000000000>, <4 x float> <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>
  %vhi_z = select <4 x i1> %vin, <4 x float> <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>, <4 x float> <float 0xFFF0000000000000, float 0xFFF0000000000000, float 0xFFF0000000000000, float 0xFFF0000000000000>
  %vlo = select <4 x i1> %vdz, <4 x float> %vlo_z, <4 x float> %vlo0
  %vhi = select <4 x i1> %vdz, <4 x float> %vhi_z, <4 x float> %vhi0

  %vord = fcmp ord <4 x float> %vlo, %vhi
  %vord_b = bitcast <4 x i1> %vord to i4
  %all_ord = icmp eq i4 %vord_b, -1

  %tx0 = extractelement <4 x float> %vlo, i32 0
  %ty0 = extractelement <4 x float> %vlo, i32 1
  %tz0 = extractelement <4 x float> %vlo, i32 2
  %tx1 = extractelement <4 x float> %vhi, i32 0
  %ty1 = extractelement <4 x float> %vhi, i32 1
  %tz1 = extractelement <4 x float> %vhi, i32 2

  %m0 = call float @llvm.maxnum.f32(float 0.0, float %tx0)
  %m1 = call float @llvm.maxnum.f32(float %m0, float %ty0)
  %t0 = call float @llvm.maxnum.f32(float %m1, float %tz0)
  %n0 = call float @llvm.minnum.f32(float %ray_tmax, float %tx1)
  %n1 = call float @llvm.minnum.f32(float %n0, float %ty1)
  %t1 = call float @llvm.minnum.f32(float %n1, float %tz1)

  %t_ok0 = fcmp olt float %t0, %t1
  %t_ok1 = fcmp olt float %t0, 0x7FF0000000000000
  %t_ok2 = and i1 %t_ok0, %t_ok1
  %is_hit = and i1 %t_ok2, %all_ord
  br i1 %is_hit, label %hit, label %miss

hit:
  store float %t0, ptr %out_t0, align 4
  store float %t1, ptr %out_t1, align 4
  ret i32 1
miss:
  ret i32 0
}

; ============================================================================
; SampledGrid Trilinear Lookup (Float & RGBUnboundedSpectrum)
; ============================================================================

define internal i32 @safe_fptosi_range(float %v, float %lo, float %hi, float %nan_fb) nounwind memory(none) alwaysinline {
entry:
  %is_ord = fcmp ord float %v, %v
  %v0 = select i1 %is_ord, float %v, float %nan_fb
  %ge_lo = fcmp oge float %v0, %lo
  %v1 = select i1 %ge_lo, float %v0, float %lo
  %le_hi = fcmp ole float %v1, %hi
  %v2 = select i1 %le_hi, float %v1, float %hi
  %iv = fptosi float %v2 to i32
  ret i32 %iv
}

define internal float @grid_f32_at(ptr noalias captures(none) %vals, i32 %nx, i32 %ny, i32 %nz, i32 %x, i32 %y, i32 %z) nounwind memory(argmem: read) alwaysinline {
entry:
  %vn = icmp eq ptr %vals, null
  %lx = icmp slt i32 %x, 0
  %gx = icmp sge i32 %x, %nx
  %ly = icmp slt i32 %y, 0
  %gy = icmp sge i32 %y, %ny
  %lz = icmp slt i32 %z, 0
  %gz = icmp sge i32 %z, %nz
  %ox = or i1 %lx, %gx
  %oy = or i1 %ly, %gy
  %oz = or i1 %lz, %gz
  %o1 = or i1 %ox, %oy
  %o2 = or i1 %o1, %oz
  %oob = or i1 %o2, %vn
  br i1 %oob, label %ret0, label %ld
ret0:
  ret float 0.0
ld:
  %z64 = sext i32 %z to i64
  %y64 = sext i32 %y to i64
  %x64 = sext i32 %x to i64
  %ny64 = sext i32 %ny to i64
  %nx64 = sext i32 %nx to i64
  %zy = mul i64 %z64, %ny64
  %zyp = add i64 %zy, %y64
  %idx0 = mul i64 %zyp, %nx64
  %i64 = add i64 %idx0, %x64
  %p = getelementptr float, ptr %vals, i64 %i64
  %v = load float, ptr %p, align 4
  ret float %v
}

define internal float @grid_f32_lookup(ptr noalias captures(none) %vals, i32 %nx, i32 %ny, i32 %nz, %struct.Vec3f %p) nounwind memory(argmem: read) {
entry:
  %vn = icmp eq ptr %vals, null
  %bx = icmp sle i32 %nx, 0
  %by = icmp sle i32 %ny, 0
  %bz = icmp sle i32 %nz, 0
  %b0 = or i1 %vn, %bx
  %b1 = or i1 %by, %bz
  %bad = or i1 %b0, %b1
  br i1 %bad, label %ret0, label %go
ret0:
  ret float 0.0
go:
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %vp0 = insertelement <4 x float> zeroinitializer, float %px, i32 0
  %vp1 = insertelement <4 x float> %vp0, float %py, i32 1
  %vp = insertelement <4 x float> %vp1, float %pz, i32 2
  %vn0 = insertelement <4 x i32> zeroinitializer, i32 %nx, i32 0
  %vn1 = insertelement <4 x i32> %vn0, i32 %ny, i32 1
  %vn_i = insertelement <4 x i32> %vn1, i32 %nz, i32 2
  %vn_f = sitofp <4 x i32> %vn_i to <4 x float>
  %vs = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vp, <4 x float> %vn_f, <4 x float> <float -0.5, float -0.5, float -0.5, float 0.0>)
  %vf = call <4 x float> @llvm.floor.v4f32(<4 x float> %vs)
  %vd = fsub <4 x float> %vs, %vf
  %vh = fadd <4 x float> %vn_f, <float 1.0, float 1.0, float 1.0, float 1.0>
  %fx = extractelement <4 x float> %vf, i32 0
  %fy = extractelement <4 x float> %vf, i32 1
  %fz = extractelement <4 x float> %vf, i32 2
  %hx = extractelement <4 x float> %vh, i32 0
  %hy = extractelement <4 x float> %vh, i32 1
  %hz = extractelement <4 x float> %vh, i32 2
  %ix = call i32 @safe_fptosi_range(float %fx, float -2.0, float %hx, float -2.0)
  %iy = call i32 @safe_fptosi_range(float %fy, float -2.0, float %hy, float -2.0)
  %iz = call i32 @safe_fptosi_range(float %fz, float -2.0, float %hz, float -2.0)
  ; Interior fast path: (u32)ix < nx-1 && (u32)iy < ny-1 && (u32)iz < nz-1 => zero bounds checks
  %nxm1 = sub nsw i32 %nx, 1
  %nym1 = sub nsw i32 %ny, 1
  %nzm1 = sub nsw i32 %nz, 1
  %in_x = icmp ult i32 %ix, %nxm1
  %in_y = icmp ult i32 %iy, %nym1
  %in_z = icmp ult i32 %iz, %nzm1
  %in_xy = and i1 %in_x, %in_y
  %in_all0 = and i1 %in_xy, %in_z
  %in_all = call i1 @llvm.expect.i1(i1 %in_all0, i1 true)
  br i1 %in_all, label %fast_in, label %slow_bd

fast_in:
  %nx64 = zext nneg i32 %nx to i64
  %ny64 = zext nneg i32 %ny to i64
  %ix64 = zext nneg i32 %ix to i64
  %iy64 = zext nneg i32 %iy to i64
  %iz64 = zext nneg i32 %iz to i64
  %s_z = mul nuw nsw i64 %nx64, %ny64
  %row0 = mul nuw nsw i64 %iz64, %s_z
  %row1 = mul nuw nsw i64 %iy64, %nx64
  %b0_f = add nuw nsw i64 %row0, %row1
  %i000 = add nuw nsw i64 %b0_f, %ix64
  %i010 = add nuw nsw i64 %i000, %nx64
  %i001 = add nuw nsw i64 %i000, %s_z
  %i011 = add nuw nsw i64 %i010, %s_z
  %p000 = getelementptr inbounds float, ptr %vals, i64 %i000
  %p010 = getelementptr inbounds float, ptr %vals, i64 %i010
  %p001 = getelementptr inbounds float, ptr %vals, i64 %i001
  %p011 = getelementptr inbounds float, ptr %vals, i64 %i011
  ; 4 contiguous <2 x float> loads along X + SIMD X(4-wide)->Y(2-wide)->Z(scalar) trilinear FMA
  %q00 = load <2 x float>, ptr %p000, align 4
  %q10 = load <2 x float>, ptr %p010, align 4
  %q01 = load <2 x float>, ptr %p001, align 4
  %q11 = load <2 x float>, ptr %p011, align 4
  %va = shufflevector <2 x float> %q00, <2 x float> %q10, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %vb = shufflevector <2 x float> %q01, <2 x float> %q11, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %vx0 = shufflevector <4 x float> %va, <4 x float> %vb, <4 x i32> <i32 0, i32 2, i32 4, i32 6>
  %vx1 = shufflevector <4 x float> %va, <4 x float> %vb, <4 x i32> <i32 1, i32 3, i32 5, i32 7>
  %vdx = shufflevector <4 x float> %vd, <4 x float> poison, <4 x i32> zeroinitializer
  %om_dx = fsub <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %vdx
  %px0 = fmul <4 x float> %om_dx, %vx0
  %fx4 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdx, <4 x float> %vx1, <4 x float> %px0)
  %cy0 = shufflevector <4 x float> %fx4, <4 x float> poison, <2 x i32> <i32 0, i32 2>
  %cy1 = shufflevector <4 x float> %fx4, <4 x float> poison, <2 x i32> <i32 1, i32 3>
  %vdy = shufflevector <4 x float> %vd, <4 x float> poison, <2 x i32> <i32 1, i32 1>
  %om_dy = fsub <2 x float> <float 1.0, float 1.0>, %vdy
  %py0 = fmul <2 x float> %om_dy, %cy0
  %fy2 = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %vdy, <2 x float> %cy1, <2 x float> %py0)
  %dz_f = extractelement <4 x float> %vd, i32 2
  %cz0 = extractelement <2 x float> %fy2, i32 0
  %cz1 = extractelement <2 x float> %fy2, i32 1
  %om_dz = fsub float 1.0, %dz_f
  %pz0 = fmul float %om_dz, %cz0
  %fres = call float @llvm.fmuladd.f32(float %dz_f, float %cz1, float %pz0)
  ret float %fres

slow_bd:
  %dx = extractelement <4 x float> %vd, i32 0
  %dy = extractelement <4 x float> %vd, i32 1
  %dz = extractelement <4 x float> %vd, i32 2
  %ix1 = add nsw i32 %ix, 1
  %iy1 = add nsw i32 %iy, 1
  %iz1 = add nsw i32 %iz, 1
  %v000 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy, i32 %iz)
  %v100 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy, i32 %iz)
  %v010 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy1, i32 %iz)
  %v110 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy1, i32 %iz)
  %v001 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy, i32 %iz1)
  %v101 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy, i32 %iz1)
  %v011 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy1, i32 %iz1)
  %v111 = call float @grid_f32_at(ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy1, i32 %iz1)
  %d00 = call float @lerp1(float %dx, float %v000, float %v100)
  %d10 = call float @lerp1(float %dx, float %v010, float %v110)
  %d01 = call float @lerp1(float %dx, float %v001, float %v101)
  %d11 = call float @lerp1(float %dx, float %v011, float %v111)
  %d0 = call float @lerp1(float %dy, float %d00, float %d10)
  %d1 = call float @lerp1(float %dy, float %d01, float %d11)
  %res = call float @lerp1(float %dz, float %d0, float %d1)
  ret float %res
}

define internal <4 x float> @grid_rgb_spec_at(ptr captures(none) %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %x, i32 %y, i32 %z, <4 x float> %lams, i32 %is_illum) nounwind memory(read) alwaysinline {
entry:
  %vn = icmp eq ptr %vals, null
  %lx = icmp slt i32 %x, 0
  %gx = icmp sge i32 %x, %nx
  %ly = icmp slt i32 %y, 0
  %gy = icmp sge i32 %y, %ny
  %lz = icmp slt i32 %z, 0
  %gz = icmp sge i32 %z, %nz
  %ox = or i1 %lx, %gx
  %oy = or i1 %ly, %gy
  %oz = or i1 %lz, %gz
  %o1 = or i1 %ox, %oy
  %o2 = or i1 %o1, %oz
  %oob = or i1 %o2, %vn
  br i1 %oob, label %ret0, label %ld
ret0:
  ret <4 x float> zeroinitializer
ld:
  %z64 = sext i32 %z to i64
  %y64 = sext i32 %y to i64
  %x64 = sext i32 %x to i64
  %ny64 = sext i32 %ny to i64
  %nx64 = sext i32 %nx to i64
  %zy = mul i64 %z64, %ny64
  %zyp = add i64 %zy, %y64
  %idx0 = mul i64 %zyp, %nx64
  %i64 = add i64 %idx0, %x64
  %p = getelementptr %struct.Vec3f, ptr %vals, i64 %i64
  %rgb = load %struct.Vec3f, ptr %p, align 4
  %r = extractvalue %struct.Vec3f %rgb, 0
  %g = extractvalue %struct.Vec3f %rgb, 1
  %b = extractvalue %struct.Vec3f %rgb, 2
  %z0 = fcmp ole float %r, 0.0
  %z1 = fcmp ole float %g, 0.0
  %z2 = fcmp ole float %b, 0.0
  %z01 = and i1 %z0, %z1
  %allz = and i1 %z01, %z2
  br i1 %allz, label %ret0, label %lift
lift:
  %il = icmp ne i32 %is_illum, 0
  br i1 %il, label %do_il, label %do_unb
do_il:
  %si = call <4 x float> @pbrt_illuminant_in_space(ptr %rgb_space, %struct.Vec3f %rgb, <4 x float> %lams)
  ret <4 x float> %si
do_unb:
  %su = call <4 x float> @pbrt_unbounded_in_space(ptr %rgb_space, %struct.Vec3f %rgb, <4 x float> %lams)
  ret <4 x float> %su
}

define internal <4 x float> @grid_rgb_lookup_spec4(ptr captures(none) %rgb_space, ptr noalias captures(none) %vals, i32 %nx, i32 %ny, i32 %nz, %struct.Vec3f %p, <4 x float> %lams, i32 %is_illum) nounwind memory(read) {
entry:
  %vn = icmp eq ptr %vals, null
  %bx = icmp sle i32 %nx, 0
  %by = icmp sle i32 %ny, 0
  %bz = icmp sle i32 %nz, 0
  %b0 = or i1 %vn, %bx
  %b1 = or i1 %by, %bz
  %bad = or i1 %b0, %b1
  br i1 %bad, label %ret0, label %go
ret0:
  ret <4 x float> zeroinitializer
go:
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %nxf = sitofp i32 %nx to float
  %nyf = sitofp i32 %ny to float
  %nzf = sitofp i32 %nz to float
  %sx = call float @llvm.fmuladd.f32(float %px, float %nxf, float -0.5)
  %sy = call float @llvm.fmuladd.f32(float %py, float %nyf, float -0.5)
  %sz = call float @llvm.fmuladd.f32(float %pz, float %nzf, float -0.5)
  %fx = call float @llvm.floor.f32(float %sx)
  %fy = call float @llvm.floor.f32(float %sy)
  %fz = call float @llvm.floor.f32(float %sz)
  %hx = fadd float %nxf, 1.0
  %hy = fadd float %nyf, 1.0
  %hz = fadd float %nzf, 1.0
  %ix = call i32 @safe_fptosi_range(float %fx, float -2.0, float %hx, float -2.0)
  %iy = call i32 @safe_fptosi_range(float %fy, float -2.0, float %hy, float -2.0)
  %iz = call i32 @safe_fptosi_range(float %fz, float -2.0, float %hz, float -2.0)
  %dx = fsub float %sx, %fx
  %dy = fsub float %sy, %fy
  %dz = fsub float %sz, %fz
  %ix1 = add i32 %ix, 1
  %iy1 = add i32 %iy, 1
  %iz1 = add i32 %iz, 1
  %v000 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy, i32 %iz, <4 x float> %lams, i32 %is_illum)
  %v100 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy, i32 %iz, <4 x float> %lams, i32 %is_illum)
  %v010 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy1, i32 %iz, <4 x float> %lams, i32 %is_illum)
  %v110 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy1, i32 %iz, <4 x float> %lams, i32 %is_illum)
  %v001 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy, i32 %iz1, <4 x float> %lams, i32 %is_illum)
  %v101 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy, i32 %iz1, <4 x float> %lams, i32 %is_illum)
  %v011 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy1, i32 %iz1, <4 x float> %lams, i32 %is_illum)
  %v111 = call <4 x float> @grid_rgb_spec_at(ptr %rgb_space, ptr %vals, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy1, i32 %iz1, <4 x float> %lams, i32 %is_illum)
  %d00 = call <4 x float> @lerp4(float %dx, <4 x float> %v000, <4 x float> %v100)
  %d10 = call <4 x float> @lerp4(float %dx, <4 x float> %v010, <4 x float> %v110)
  %d01 = call <4 x float> @lerp4(float %dx, <4 x float> %v001, <4 x float> %v101)
  %d11 = call <4 x float> @lerp4(float %dx, <4 x float> %v011, <4 x float> %v111)
  %d0 = call <4 x float> @lerp4(float %dy, <4 x float> %d00, <4 x float> %d10)
  %d1 = call <4 x float> @lerp4(float %dy, <4 x float> %d01, <4 x float> %d11)
  %res = call <4 x float> @lerp4(float %dz, <4 x float> %d0, <4 x float> %d1)
  ret <4 x float> %res
}

; Fast trilinear lookup over pre-baked <4 x float> RGBUnbounded poly4 voxels (ZERO 9.4 MiB LUT access!)
define internal <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %x, i32 %y, i32 %z, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %lx = icmp slt i32 %x, 0
  %gx = icmp sge i32 %x, %nx
  %ly = icmp slt i32 %y, 0
  %gy = icmp sge i32 %y, %ny
  %lz = icmp slt i32 %z, 0
  %gz = icmp sge i32 %z, %nz
  %ox = or i1 %lx, %gx
  %oy = or i1 %ly, %gy
  %oz = or i1 %lz, %gz
  %o1 = or i1 %ox, %oy
  %oob = or i1 %o1, %oz
  br i1 %oob, label %ret0, label %ld
ret0:
  ret <4 x float> zeroinitializer
ld:
  %z64 = sext i32 %z to i64
  %y64 = sext i32 %y to i64
  %x64 = sext i32 %x to i64
  %ny64 = sext i32 %ny to i64
  %nx64 = sext i32 %nx to i64
  %zy = mul i64 %z64, %ny64
  %zyp = add i64 %zy, %y64
  %idx0 = mul i64 %zyp, %nx64
  %i64 = add i64 %idx0, %x64
  %p = getelementptr <4 x float>, ptr %polys, i64 %i64
  %poly = load <4 x float>, ptr %p, align 16
  %spec = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %lams)
  ret <4 x float> %spec
}

define internal <4 x float> @grid_poly4_lookup_spec4(ptr captures(none) %rgb_space, ptr noalias captures(none) %polys, i32 %nx, i32 %ny, i32 %nz, %struct.Vec3f %p, <4 x float> %lams, i32 %is_illum) nounwind memory(read) {
entry:
  %vn = icmp eq ptr %polys, null
  %bx = icmp sle i32 %nx, 0
  %by = icmp sle i32 %ny, 0
  %bz = icmp sle i32 %nz, 0
  %b0 = or i1 %vn, %bx
  %b1 = or i1 %by, %bz
  %bad = or i1 %b0, %b1
  br i1 %bad, label %ret0, label %go
ret0:
  ret <4 x float> zeroinitializer
go:
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %nxf = sitofp i32 %nx to float
  %nyf = sitofp i32 %ny to float
  %nzf = sitofp i32 %nz to float
  %sx = call float @llvm.fmuladd.f32(float %px, float %nxf, float -0.5)
  %sy = call float @llvm.fmuladd.f32(float %py, float %nyf, float -0.5)
  %sz = call float @llvm.fmuladd.f32(float %pz, float %nzf, float -0.5)
  %fx = call float @llvm.floor.f32(float %sx)
  %fy = call float @llvm.floor.f32(float %sy)
  %fz = call float @llvm.floor.f32(float %sz)
  %hx = fadd float %nxf, 1.0
  %hy = fadd float %nyf, 1.0
  %hz = fadd float %nzf, 1.0
  %ix = call i32 @safe_fptosi_range(float %fx, float -2.0, float %hx, float -2.0)
  %iy = call i32 @safe_fptosi_range(float %fy, float -2.0, float %hy, float -2.0)
  %iz = call i32 @safe_fptosi_range(float %fz, float -2.0, float %hz, float -2.0)
  %dx = fsub float %sx, %fx
  %dy = fsub float %sy, %fy
  %dz = fsub float %sz, %fz
  %nxm1 = sub i32 %nx, 1
  %nym1 = sub i32 %ny, 1
  %nzm1 = sub i32 %nz, 1
  %in_x = icmp ult i32 %ix, %nxm1
  %in_y = icmp ult i32 %iy, %nym1
  %in_z = icmp ult i32 %iz, %nzm1
  %in_xy = and i1 %in_x, %in_y
  %in_all = and i1 %in_xy, %in_z
  br i1 %in_all, label %fast_in, label %slow_bd

fast_in:
  %nx64 = zext i32 %nx to i64
  %ny64 = zext i32 %ny to i64
  %ix64 = zext i32 %ix to i64
  %iy64 = zext i32 %iy to i64
  %iz64 = zext i32 %iz to i64
  %s_z = mul i64 %nx64, %ny64
  %row0 = mul i64 %iz64, %s_z
  %row1 = mul i64 %iy64, %nx64
  %b0_i = add i64 %row0, %row1
  %i000 = add i64 %b0_i, %ix64
  %i100 = add i64 %i000, 1
  %i010 = add i64 %i000, %nx64
  %i110 = add i64 %i010, 1
  %i001 = add i64 %i000, %s_z
  %i101 = add i64 %i001, 1
  %i011 = add i64 %i010, %s_z
  %i111 = add i64 %i011, 1
  %p000 = getelementptr <4 x float>, ptr %polys, i64 %i000
  %p100 = getelementptr <4 x float>, ptr %polys, i64 %i100
  %p010 = getelementptr <4 x float>, ptr %polys, i64 %i010
  %p110 = getelementptr <4 x float>, ptr %polys, i64 %i110
  %p001 = getelementptr <4 x float>, ptr %polys, i64 %i001
  %p101 = getelementptr <4 x float>, ptr %polys, i64 %i101
  %p011 = getelementptr <4 x float>, ptr %polys, i64 %i011
  %p111 = getelementptr <4 x float>, ptr %polys, i64 %i111
  %q000 = load <4 x float>, ptr %p000, align 16
  %q100 = load <4 x float>, ptr %p100, align 16
  %q010 = load <4 x float>, ptr %p010, align 16
  %q110 = load <4 x float>, ptr %p110, align 16
  %q001 = load <4 x float>, ptr %p001, align 16
  %q101 = load <4 x float>, ptr %p101, align 16
  %q011 = load <4 x float>, ptr %p011, align 16
  %q111 = load <4 x float>, ptr %p111, align 16
  %f000 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q000, <4 x float> %lams)
  %f100 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q100, <4 x float> %lams)
  %f010 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q010, <4 x float> %lams)
  %f110 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q110, <4 x float> %lams)
  %f001 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q001, <4 x float> %lams)
  %f101 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q101, <4 x float> %lams)
  %f011 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q011, <4 x float> %lams)
  %f111 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %q111, <4 x float> %lams)
  %fd00 = call <4 x float> @lerp4(float %dx, <4 x float> %f000, <4 x float> %f100)
  %fd10 = call <4 x float> @lerp4(float %dx, <4 x float> %f010, <4 x float> %f110)
  %fd01 = call <4 x float> @lerp4(float %dx, <4 x float> %f001, <4 x float> %f101)
  %fd11 = call <4 x float> @lerp4(float %dx, <4 x float> %f011, <4 x float> %f111)
  %fd0 = call <4 x float> @lerp4(float %dy, <4 x float> %fd00, <4 x float> %fd10)
  %fd1 = call <4 x float> @lerp4(float %dy, <4 x float> %fd01, <4 x float> %fd11)
  %fres = call <4 x float> @lerp4(float %dz, <4 x float> %fd0, <4 x float> %fd1)
  br label %fin_illum

slow_bd:
  %ix1 = add i32 %ix, 1
  %iy1 = add i32 %iy, 1
  %iz1 = add i32 %iz, 1
  %v000 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy, i32 %iz, <4 x float> %lams)
  %v100 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy, i32 %iz, <4 x float> %lams)
  %v010 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy1, i32 %iz, <4 x float> %lams)
  %v110 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy1, i32 %iz, <4 x float> %lams)
  %v001 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy, i32 %iz1, <4 x float> %lams)
  %v101 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy, i32 %iz1, <4 x float> %lams)
  %v011 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix, i32 %iy1, i32 %iz1, <4 x float> %lams)
  %v111 = call <4 x float> @grid_poly4_at(ptr %polys, i32 %nx, i32 %ny, i32 %nz, i32 %ix1, i32 %iy1, i32 %iz1, <4 x float> %lams)
  %d00 = call <4 x float> @lerp4(float %dx, <4 x float> %v000, <4 x float> %v100)
  %d10 = call <4 x float> @lerp4(float %dx, <4 x float> %v010, <4 x float> %v110)
  %d01 = call <4 x float> @lerp4(float %dx, <4 x float> %v001, <4 x float> %v101)
  %d11 = call <4 x float> @lerp4(float %dx, <4 x float> %v011, <4 x float> %v111)
  %d0 = call <4 x float> @lerp4(float %dy, <4 x float> %d00, <4 x float> %d10)
  %d1 = call <4 x float> @lerp4(float %dy, <4 x float> %d01, <4 x float> %d11)
  %sres = call <4 x float> @lerp4(float %dz, <4 x float> %d0, <4 x float> %d1)
  br label %fin_illum

fin_illum:
  %base = phi <4 x float> [ %fres, %fast_in ], [ %sres, %slow_bd ]
  %do_il = icmp ne i32 %is_illum, 0
  br i1 %do_il, label %mul_il, label %ret_base
mul_il:
  %ilp = getelementptr %struct.RGBColorSpace, ptr %rgb_space, i64 0, i32 6
  %il = load ptr, ptr %ilp, align 8
  %vil = call <4 x float> @pbrt_densely_sampled_eval4(ptr %il, <4 x float> %lams)
  %ires = fmul <4 x float> %base, %vil
  ret <4 x float> %ires
ret_base:
  ret <4 x float> %base
}

; ============================================================================
; MajorantGrid Build (16^3 UniformGrid/RGBGrid, 64^3 parallel NanoVDB)
; ============================================================================

define internal i32 @clamp_i32(i32 %v, i32 %lo, i32 %hi) nounwind memory(none) alwaysinline {
entry:
  %lt = icmp slt i32 %v, %lo
  %a = select i1 %lt, i32 %lo, i32 %v
  %gt = icmp sgt i32 %a, %hi
  %b = select i1 %gt, i32 %hi, i32 %a
  ret i32 %b
}

define internal i32 @max_i32(i32 %a, i32 %b) nounwind memory(none) alwaysinline {
entry:
  %gt = icmp sgt i32 %a, %b
  %r = select i1 %gt, i32 %a, i32 %b
  ret i32 %r
}

define internal i32 @min_i32(i32 %a, i32 %b) nounwind memory(none) alwaysinline {
entry:
  %lt = icmp slt i32 %a, %b
  %r = select i1 %lt, i32 %a, i32 %b
  ret i32 %r
}

define internal i32 @safe_trunc_f64_to_i32(double %v) nounwind memory(none) alwaysinline {
entry:
  %gt_lo = fcmp ogt double %v, -2147483648.0
  br i1 %gt_lo, label %chk_hi, label %ret_min
chk_hi:
  %lt_hi = fcmp olt double %v, 2147483647.0
  br i1 %lt_hi, label %conv, label %ret_max
conv:
  %i = fptosi double %v to i32
  ret i32 %i
ret_min:
  ret i32 -2147483648
ret_max:
  ret i32 2147483647
}

; Match v4 Bounds3f::Lerp(t, a, b) = FMA(1 - t, a, t * b).
define internal float @nvdb_bounds_lerp(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %omt = fsub float 1.0, %t
  %tb = fmul float %t, %b
  %r = call float @llvm.fma.f32(float %omt, float %a, float %tb)
  ret float %r
}

; Match NanoVDB Map::applyInverseMapF(Vec3R): double subtraction & z-product
; narrowed to float for fmaf(), returned as {double, double, double}.
define internal { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %px, float %py, float %pz) nounwind memory(argmem: read) alwaysinline {
entry:
  %v0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 8, i64 0
  %v1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 8, i64 1
  %v2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 8, i64 2
  %vx = load float, ptr %v0p, align 4
  %vy = load float, ptr %v1p, align 4
  %vz = load float, ptr %v2p, align 4
  %pxd = fpext float %px to double
  %pyd = fpext float %py to double
  %pzd = fpext float %pz to double
  %vxd = fpext float %vx to double
  %vyd = fpext float %vy to double
  %vzd = fpext float %vz to double
  %dxd = fsub double %pxd, %vxd
  %dyd = fsub double %pyd, %vyd
  %dzd = fsub double %pzd, %vzd
  %dx = fptrunc double %dxd to float
  %dy = fptrunc double %dyd to float

  %m0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 0
  %m1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 1
  %m2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 2
  %m3p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 3
  %m4p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 4
  %m5p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 5
  %m6p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 6
  %m7p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 7
  %m8p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_d, i64 0, i32 7, i64 8
  %m0 = load float, ptr %m0p, align 4
  %m1 = load float, ptr %m1p, align 4
  %m2 = load float, ptr %m2p, align 4
  %m3 = load float, ptr %m3p, align 4
  %m4 = load float, ptr %m4p, align 4
  %m5 = load float, ptr %m5p, align 4
  %m6 = load float, ptr %m6p, align 4
  %m7 = load float, ptr %m7p, align 4
  %m8 = load float, ptr %m8p, align 4

  %m2d = fpext float %m2 to double
  %m5d = fpext float %m5 to double
  %m8d = fpext float %m8 to double
  %z2d = fmul double %dzd, %m2d
  %z5d = fmul double %dzd, %m5d
  %z8d = fmul double %dzd, %m8d
  %z2 = fptrunc double %z2d to float
  %z5 = fptrunc double %z5d to float
  %z8 = fptrunc double %z8d to float

  %rx0 = call float @llvm.fma.f32(float %dy, float %m1, float %z2)
  %rx = call float @llvm.fma.f32(float %dx, float %m0, float %rx0)
  %ry0 = call float @llvm.fma.f32(float %dy, float %m4, float %z5)
  %ry = call float @llvm.fma.f32(float %dx, float %m3, float %ry0)
  %rz0 = call float @llvm.fma.f32(float %dy, float %m7, float %z8)
  %rz = call float @llvm.fma.f32(float %dx, float %m6, float %rz0)

  %rxd = fpext float %rx to double
  %ryd = fpext float %ry to double
  %rzd = fpext float %rz to double
  %o0 = insertvalue { double, double, double } poison, double %rxd, 0
  %o1 = insertvalue { double, double, double } %o0, double %ryd, 1
  %o2 = insertvalue { double, double, double } %o1, double %rzd, 2
  ret { double, double, double } %o2
}

; Parallel Z-slice worker for 64x64x64 NanoVDB MajorantGrid construction
define internal void @nvdb_maj_z_worker(i64 %z_start, i64 %z_end, i32 %tid, ptr %job) nounwind {
entry:
  %nv_acc = alloca %struct.PbrtNanoVDBAccessor, align 8
  %jp0 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 0
  %jp1 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 1
  %jp2 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 2
  %jp3 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 3
  %jp4 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 4
  %jp5 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 5
  %jp6 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 6
  %jp7 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 7
  %jp8 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 8
  %jp9 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 9
  %jp10 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 10
  %jp11 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 11
  %jp12 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 12
  %jp13 = getelementptr %struct.NvdbMajJob, ptr %job, i64 0, i32 13
  %nv_d = load ptr, ptr %jp0, align 8
  %nv_grid = load ptr, ptr %jp1, align 8
  %wx0 = load float, ptr %jp2, align 4
  %wy0 = load float, ptr %jp3, align 4
  %wz0 = load float, ptr %jp4, align 4
  %wx1 = load float, ptr %jp5, align 4
  %wy1 = load float, ptr %jp6, align 4
  %wz1 = load float, ptr %jp7, align 4
  %bix0 = load i32, ptr %jp8, align 4
  %biy0 = load i32, ptr %jp9, align 4
  %biz0 = load i32, ptr %jp10, align 4
  %bix1 = load i32, ptr %jp11, align 4
  %biy1 = load i32, ptr %jp12, align 4
  %biz1 = load i32, ptr %jp13, align 4

  call void @pbrt_nanovdb_accessor_init(ptr %nv_acc, ptr %nv_d)
  %zs32 = trunc i64 %z_start to i32
  %ze32 = trunc i64 %z_end to i32
  br label %mz_loop

mz_loop:
  %nmz = phi i32 [ %zs32, %entry ], [ %nmz1, %mz_next ]
  %mz_d = icmp sge i32 %nmz, %ze32
  br i1 %mz_d, label %ret_v, label %my_init

my_init:
  %nmzf0 = sitofp i32 %nmz to float
  %nmzp1 = add i32 %nmz, 1
  %nmzf1 = sitofp i32 %nmzp1 to float
  %nz0u = fdiv float %nmzf0, 64.0
  %nz1u = fdiv float %nmzf1, 64.0
  %cw_z0 = call float @nvdb_bounds_lerp(float %nz0u, float %wz0, float %wz1)
  %cw_z1 = call float @nvdb_bounds_lerp(float %nz1u, float %wz0, float %wz1)
  %mz_sh = shl i32 %nmz, 12
  br label %my_loop

my_loop:
  %nmy = phi i32 [ 0, %my_init ], [ %nmy1, %my_next ]
  %my_d = icmp sge i32 %nmy, 64
  br i1 %my_d, label %mz_next, label %mx_init

mx_init:
  %nmyf0 = sitofp i32 %nmy to float
  %nmyp1 = add i32 %nmy, 1
  %nmyf1 = sitofp i32 %nmyp1 to float
  %ny0u = fdiv float %nmyf0, 64.0
  %ny1u = fdiv float %nmyf1, 64.0
  %cw_y0 = call float @nvdb_bounds_lerp(float %ny0u, float %wy0, float %wy1)
  %cw_y1 = call float @nvdb_bounds_lerp(float %ny1u, float %wy0, float %wy1)
  %my_sh = shl i32 %nmy, 6
  %mzy_base = or i32 %mz_sh, %my_sh
  br label %mx_loop

mx_loop:
  %nmx = phi i32 [ 0, %mx_init ], [ %nmx1, %mx_next ]
  %mx_d = icmp sge i32 %nmx, 64
  br i1 %mx_d, label %my_next, label %scan_init

scan_init:
  %nmxf0 = sitofp i32 %nmx to float
  %nmxp1 = add i32 %nmx, 1
  %nmxf1 = sitofp i32 %nmxp1 to float
  %nx0u = fdiv float %nmxf0, 64.0
  %nx1u = fdiv float %nmxf1, 64.0
  %cw_x0 = call float @nvdb_bounds_lerp(float %nx0u, float %wx0, float %wx1)
  %cw_x1 = call float @nvdb_bounds_lerp(float %nx1u, float %wx0, float %wx1)
  %wb_x0 = call float @llvm.minnum.f32(float %cw_x0, float %cw_x1)
  %wb_x1 = call float @llvm.maxnum.f32(float %cw_x0, float %cw_x1)
  %wb_y0 = call float @llvm.minnum.f32(float %cw_y0, float %cw_y1)
  %wb_y1 = call float @llvm.maxnum.f32(float %cw_y0, float %cw_y1)
  %wb_z0 = call float @llvm.minnum.f32(float %cw_z0, float %cw_z1)
  %wb_z1 = call float @llvm.maxnum.f32(float %cw_z0, float %cw_z1)

  ; Transform all 8 world-space cell corners to NanoVDB index space
  %ic0 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x0, float %wb_y0, float %wb_z0)
  %ic1 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x1, float %wb_y0, float %wb_z0)
  %ic2 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x0, float %wb_y1, float %wb_z0)
  %ic3 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x1, float %wb_y1, float %wb_z0)
  %ic4 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x0, float %wb_y0, float %wb_z1)
  %ic5 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x1, float %wb_y0, float %wb_z1)
  %ic6 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x0, float %wb_y1, float %wb_z1)
  %ic7 = call { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, float %wb_x1, float %wb_y1, float %wb_z1)

  %c0x = extractvalue { double, double, double } %ic0, 0
  %c0y = extractvalue { double, double, double } %ic0, 1
  %c0z = extractvalue { double, double, double } %ic0, 2
  %c1x = extractvalue { double, double, double } %ic1, 0
  %c1y = extractvalue { double, double, double } %ic1, 1
  %c1z = extractvalue { double, double, double } %ic1, 2
  %c2x = extractvalue { double, double, double } %ic2, 0
  %c2y = extractvalue { double, double, double } %ic2, 1
  %c2z = extractvalue { double, double, double } %ic2, 2
  %c3x = extractvalue { double, double, double } %ic3, 0
  %c3y = extractvalue { double, double, double } %ic3, 1
  %c3z = extractvalue { double, double, double } %ic3, 2
  %c4x = extractvalue { double, double, double } %ic4, 0
  %c4y = extractvalue { double, double, double } %ic4, 1
  %c4z = extractvalue { double, double, double } %ic4, 2
  %c5x = extractvalue { double, double, double } %ic5, 0
  %c5y = extractvalue { double, double, double } %ic5, 1
  %c5z = extractvalue { double, double, double } %ic5, 2
  %c6x = extractvalue { double, double, double } %ic6, 0
  %c6y = extractvalue { double, double, double } %ic6, 1
  %c6z = extractvalue { double, double, double } %ic6, 2
  %c7x = extractvalue { double, double, double } %ic7, 0
  %c7y = extractvalue { double, double, double } %ic7, 1
  %c7z = extractvalue { double, double, double } %ic7, 2

  %mnx01 = call double @llvm.minnum.f64(double %c0x, double %c1x)
  %mnx23 = call double @llvm.minnum.f64(double %c2x, double %c3x)
  %mnx45 = call double @llvm.minnum.f64(double %c4x, double %c5x)
  %mnx67 = call double @llvm.minnum.f64(double %c6x, double %c7x)
  %mnx03 = call double @llvm.minnum.f64(double %mnx01, double %mnx23)
  %mnx47 = call double @llvm.minnum.f64(double %mnx45, double %mnx67)
  %i0x = call double @llvm.minnum.f64(double %mnx03, double %mnx47)

  %mxx01 = call double @llvm.maxnum.f64(double %c0x, double %c1x)
  %mxx23 = call double @llvm.maxnum.f64(double %c2x, double %c3x)
  %mxx45 = call double @llvm.maxnum.f64(double %c4x, double %c5x)
  %mxx67 = call double @llvm.maxnum.f64(double %c6x, double %c7x)
  %mxx03 = call double @llvm.maxnum.f64(double %mxx01, double %mxx23)
  %mxx47 = call double @llvm.maxnum.f64(double %mxx45, double %mxx67)
  %i1x = call double @llvm.maxnum.f64(double %mxx03, double %mxx47)

  %mny01 = call double @llvm.minnum.f64(double %c0y, double %c1y)
  %mny23 = call double @llvm.minnum.f64(double %c2y, double %c3y)
  %mny45 = call double @llvm.minnum.f64(double %c4y, double %c5y)
  %mny67 = call double @llvm.minnum.f64(double %c6y, double %c7y)
  %mny03 = call double @llvm.minnum.f64(double %mny01, double %mny23)
  %mny47 = call double @llvm.minnum.f64(double %mny45, double %mny67)
  %i0y = call double @llvm.minnum.f64(double %mny03, double %mny47)

  %mxy01 = call double @llvm.maxnum.f64(double %c0y, double %c1y)
  %mxy23 = call double @llvm.maxnum.f64(double %c2y, double %c3y)
  %mxy45 = call double @llvm.maxnum.f64(double %c4y, double %c5y)
  %mxy67 = call double @llvm.maxnum.f64(double %c6y, double %c7y)
  %mxy03 = call double @llvm.maxnum.f64(double %mxy01, double %mxy23)
  %mxy47 = call double @llvm.maxnum.f64(double %mxy45, double %mxy67)
  %i1y = call double @llvm.maxnum.f64(double %mxy03, double %mxy47)

  %mnz01 = call double @llvm.minnum.f64(double %c0z, double %c1z)
  %mnz23 = call double @llvm.minnum.f64(double %c2z, double %c3z)
  %mnz45 = call double @llvm.minnum.f64(double %c4z, double %c5z)
  %mnz67 = call double @llvm.minnum.f64(double %c6z, double %c7z)
  %mnz03 = call double @llvm.minnum.f64(double %mnz01, double %mnz23)
  %mnz47 = call double @llvm.minnum.f64(double %mnz45, double %mnz67)
  %i0z = call double @llvm.minnum.f64(double %mnz03, double %mnz47)

  %mxz01 = call double @llvm.maxnum.f64(double %c0z, double %c1z)
  %mxz23 = call double @llvm.maxnum.f64(double %c2z, double %c3z)
  %mxz45 = call double @llvm.maxnum.f64(double %c4z, double %c5z)
  %mxz67 = call double @llvm.maxnum.f64(double %c6z, double %c7z)
  %mxz03 = call double @llvm.maxnum.f64(double %mxz01, double %mxz23)
  %mxz47 = call double @llvm.maxnum.f64(double %mxz45, double %mxz67)
  %i1z = call double @llvm.maxnum.f64(double %mxz03, double %mxz47)

  %dx0 = fsub double %i0x, 1.0
  %dx1 = fadd double %i1x, 1.0
  %dy0 = fsub double %i0y, 1.0
  %dy1 = fadd double %i1y, 1.0
  %dz0 = fsub double %i0z, 1.0
  %dz1 = fadd double %i1z, 1.0
  %dx0_fl = call double @llvm.floor.f64(double %dx0)
  %dx1_cl = call double @llvm.ceil.f64(double %dx1)
  %dy0_fl = call double @llvm.floor.f64(double %dy0)
  %dy1_cl = call double @llvm.ceil.f64(double %dy1)
  %dz0_fl = call double @llvm.floor.f64(double %dz0)
  %dz1_cl = call double @llvm.ceil.f64(double %dz1)
  %nxi0_b = call i32 @safe_trunc_f64_to_i32(double %dx0_fl)
  %nxi1_b = call i32 @safe_trunc_f64_to_i32(double %dx1_cl)
  %nyi0_b = call i32 @safe_trunc_f64_to_i32(double %dy0_fl)
  %nyi1_b = call i32 @safe_trunc_f64_to_i32(double %dy1_cl)
  %nzi0_b = call i32 @safe_trunc_f64_to_i32(double %dz0_fl)
  %nzi1_b = call i32 @safe_trunc_f64_to_i32(double %dz1_cl)
  ; Intersect with density indexBBox (matches pbrt-v4: cells outside density bbox get 0.0!)
  %nxi0 = call i32 @max_i32(i32 %nxi0_b, i32 %bix0)
  %nxi1 = call i32 @min_i32(i32 %nxi1_b, i32 %bix1)
  %nyi0 = call i32 @max_i32(i32 %nyi0_b, i32 %biy0)
  %nyi1 = call i32 @min_i32(i32 %nyi1_b, i32 %biy1)
  %nzi0 = call i32 @max_i32(i32 %nzi0_b, i32 %biz0)
  %nzi1 = call i32 @min_i32(i32 %nzi1_b, i32 %biz1)
  %ex_e = icmp sgt i32 %nxi0, %nxi1
  %ey_e = icmp sgt i32 %nyi0, %nyi1
  %ez_e = icmp sgt i32 %nzi0, %nzi1
  %exy_e = or i1 %ex_e, %ey_e
  %is_emp = or i1 %exy_e, %ez_e
  br i1 %is_emp, label %st_cell, label %do_bbox

do_bbox:
  %bmax = call float @pbrt_nanovdb_max_nonnegative_in_index_box(ptr %nv_d, ptr %nv_acc, i32 %nxi0, i32 %nyi0, i32 %nzi0, i32 %nxi1, i32 %nyi1, i32 %nzi1)
  br label %st_cell

st_cell:
  %cell_v = phi float [ 0.0, %scan_init ], [ %bmax, %do_bbox ]
  %cidx = or i32 %mzy_base, %nmx
  %c64 = zext i32 %cidx to i64
  %gp = getelementptr float, ptr %nv_grid, i64 %c64
  store float %cell_v, ptr %gp, align 4
  br label %mx_next

mx_next:
  %nmx1 = add i32 %nmx, 1
  br label %mx_loop

my_next:
  %nmy1 = add i32 %nmy, 1
  br label %my_loop

mz_next:
  %nmz1 = add i32 %nmz, 1
  br label %mz_loop

ret_v:
  ret void
}

define dso_local void @pbrt_medium_build_majorant(ptr %med) nounwind {
entry:
  %nv_imin = alloca [3 x i32], align 4
  %nv_imax = alloca [3 x i32], align 4
  %nv_gmin = alloca float, align 4
  %nv_gmax = alloca float, align 4
  %nv_job = alloca %struct.NvdbMajJob, align 8

  %kp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  %is_nv = icmp eq i32 %kind, 4
  br i1 %is_nv, label %build_nvdb, label %chk_ugrg

build_nvdb:
  %nv_f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %nv_f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %nv_d = load ptr, ptr %nv_f14, align 8
  %nv_dn = icmp eq ptr %nv_d, null
  br i1 %nv_dn, label %nv_empty, label %nv_alloc
nv_empty:
  store ptr null, ptr %nv_f20, align 8
  br label %done
nv_alloc:
  ; 64*64*64 * sizeof(float) + sizeof(MedBaked)
  %nv_grid_sz = add i64 ptrtoint (ptr getelementptr ([262144 x float], ptr null, i32 1) to i64), ptrtoint (ptr getelementptr (%struct.MedBaked, ptr null, i32 1) to i64)
  %nv_grid = call ptr @lml_alloc_zero(i64 %nv_grid_sz)
  store ptr %nv_grid, ptr %nv_f20, align 8
  %nv_gn = icmp eq ptr %nv_grid, null
  br i1 %nv_gn, label %done, label %nv_bounds

nv_bounds:
  %imin0 = getelementptr [3 x i32], ptr %nv_imin, i64 0, i64 0
  %imax0 = getelementptr [3 x i32], ptr %nv_imax, i64 0, i64 0
  call void @pbrt_nanovdb_index_bounds(ptr %nv_d, ptr %imin0, ptr %imax0)
  call void @pbrt_nanovdb_extrema(ptr %nv_d, ptr %nv_gmin, ptr %nv_gmax)
  %gmax_raw = load float, ptr %nv_gmax, align 4
  %gmax_pos = call float @llvm.maxnum.f32(float 0.0, float %gmax_raw)
  %ix0_p = getelementptr [3 x i32], ptr %nv_imin, i64 0, i64 0
  %iy0_p = getelementptr [3 x i32], ptr %nv_imin, i64 0, i64 1
  %iz0_p = getelementptr [3 x i32], ptr %nv_imin, i64 0, i64 2
  %ix1_p = getelementptr [3 x i32], ptr %nv_imax, i64 0, i64 0
  %iy1_p = getelementptr [3 x i32], ptr %nv_imax, i64 0, i64 1
  %iz1_p = getelementptr [3 x i32], ptr %nv_imax, i64 0, i64 2
  %bix0 = load i32, ptr %ix0_p, align 4
  %biy0 = load i32, ptr %iy0_p, align 4
  %biz0 = load i32, ptr %iz0_p, align 4
  %bix1 = load i32, ptr %ix1_p, align 4
  %biy1 = load i32, ptr %iy1_p, align 4
  %biz1 = load i32, ptr %iz1_p, align 4
  %ok_nx = icmp sle i32 %bix0, %bix1
  %ok_ny = icmp sle i32 %biy0, %biy1
  %ok_nz = icmp sle i32 %biz0, %biz1
  %ok_nxy = and i1 %ok_nx, %ok_ny
  %ok_nxyz = and i1 %ok_nxy, %ok_nz
  br i1 %ok_nxyz, label %nv_exact_init, label %nv_fill_const

nv_fill_const:
  br label %nv_fc_loop
nv_fc_loop:
  %fci = phi i32 [ 0, %nv_fill_const ], [ %fci1, %nv_fc_loop ]
  %fci64 = sext i32 %fci to i64
  %fcp = getelementptr float, ptr %nv_grid, i64 %fci64
  store float %gmax_pos, ptr %fcp, align 4
  %fci1 = add i32 %fci, 1
  %fcmore = icmp slt i32 %fci1, 262144
  br i1 %fcmore, label %nv_fc_loop, label %done

nv_exact_init:
  ; Validate medium world bounds before parallel 64x64x64 build
  %nv_f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %nv_bnd = load %struct.Bounds3f, ptr %nv_f2, align 4
  %nv_bp0 = extractvalue %struct.Bounds3f %nv_bnd, 0
  %nv_bp1 = extractvalue %struct.Bounds3f %nv_bnd, 1
  %nv_wx0 = extractvalue %struct.Vec3f %nv_bp0, 0
  %nv_wy0 = extractvalue %struct.Vec3f %nv_bp0, 1
  %nv_wz0 = extractvalue %struct.Vec3f %nv_bp0, 2
  %nv_wx1 = extractvalue %struct.Vec3f %nv_bp1, 0
  %nv_wy1 = extractvalue %struct.Vec3f %nv_bp1, 1
  %nv_wz1 = extractvalue %struct.Vec3f %nv_bp1, 2
  %nwb0 = fcmp ugt float %nv_wx0, %nv_wx1
  %nwb1 = fcmp ugt float %nv_wy0, %nv_wy1
  %nwb2 = fcmp ugt float %nv_wz0, %nv_wz1
  %nwb01 = or i1 %nwb0, %nwb1
  %nwb_bad = or i1 %nwb01, %nwb2
  br i1 %nwb_bad, label %nv_fill_const, label %nv_exact_go

nv_exact_go:
  %j0 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 0
  %j1 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 1
  %j2 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 2
  %j3 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 3
  %j4 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 4
  %j5 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 5
  %j6 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 6
  %j7 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 7
  %j8 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 8
  %j9 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 9
  %j10 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 10
  %j11 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 11
  %j12 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 12
  %j13 = getelementptr %struct.NvdbMajJob, ptr %nv_job, i64 0, i32 13
  store ptr %nv_d, ptr %j0, align 8
  store ptr %nv_grid, ptr %j1, align 8
  store float %nv_wx0, ptr %j2, align 4
  store float %nv_wy0, ptr %j3, align 4
  store float %nv_wz0, ptr %j4, align 4
  store float %nv_wx1, ptr %j5, align 4
  store float %nv_wy1, ptr %j6, align 4
  store float %nv_wz1, ptr %j7, align 4
  store i32 %bix0, ptr %j8, align 4
  store i32 %biy0, ptr %j9, align 4
  store i32 %biz0, ptr %j10, align 4
  store i32 %bix1, ptr %j11, align 4
  store i32 %biy1, ptr %j12, align 4
  store i32 %biz1, ptr %j13, align 4
  call void @lml_parallel_for(i64 0, i64 64, i64 1, ptr @nvdb_maj_z_worker, ptr %nv_job)
  br label %done

chk_ugrg:
  %is_ug = icmp eq i32 %kind, 1
  %is_rg = icmp eq i32 %kind, 2
  %need_grid = or i1 %is_ug, %is_rg
  br i1 %need_grid, label %chk_dims, label %done

chk_dims:
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %nxp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %nyp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %nzp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %nx = load i32, ptr %nxp, align 4
  %ny = load i32, ptr %nyp, align 4
  %nz = load i32, ptr %nzp, align 4
  %nx_bad = icmp sle i32 %nx, 0
  %ny_bad = icmp sle i32 %ny, 0
  %nz_bad = icmp sle i32 %nz, 0
  %dp_p = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %sap_p = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 17
  %ssp_p = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 18
  %scp_p = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %dens_ptr = load ptr, ptr %dp_p, align 8
  %sa_ptr = load ptr, ptr %sap_p, align 8
  %ss_ptr = load ptr, ptr %ssp_p, align 8
  %sscale = load float, ptr %scp_p, align 4
  %ug_null_d = icmp eq ptr %dens_ptr, null
  %ug_missing = and i1 %is_ug, %ug_null_d
  %db0 = or i1 %nx_bad, %ny_bad
  %db1 = or i1 %nz_bad, %ug_missing
  %dims_bad = or i1 %db0, %db1
  br i1 %dims_bad, label %ugrg_empty, label %alloc_grid

ugrg_empty:
  store ptr null, ptr %f20, align 8
  br label %done

alloc_grid:
  %grid_sz = add i64 ptrtoint (ptr getelementptr ([4096 x float], ptr null, i32 1) to i64), ptrtoint (ptr getelementptr (%struct.MedBaked, ptr null, i32 1) to i64)
  %grid = call ptr @lml_alloc_zero(i64 %grid_sz) ; 16*16*16 * sizeof(float) + sizeof(MedBaked)
  store ptr %grid, ptr %f20, align 8
  %grid_n = icmp eq ptr %grid, null
  br i1 %grid_n, label %done, label %dims_ok

dims_ok:
  %nxf = sitofp i32 %nx to float
  %nyf = sitofp i32 %ny to float
  %nzf = sitofp i32 %nz to float
  %nxm1 = sub i32 %nx, 1
  %nym1 = sub i32 %ny, 1
  %nzm1 = sub i32 %nz, 1
  %nx64_g = sext i32 %nx to i64
  %ny64_g = sext i32 %ny to i64
  br label %mz_loop

mz_loop:
  %mz = phi i32 [ 0, %dims_ok ], [ %mz1, %mz_next ]
  %mz_done = icmp sge i32 %mz, 16
  br i1 %mz_done, label %done, label %my_init
my_init:
  %mzf0 = sitofp i32 %mz to float
  %mzp1 = add i32 %mz, 1
  %mzf1 = sitofp i32 %mzp1 to float
  %z0u = fmul float %mzf0, 0.0625
  %z1u = fmul float %mzf1, 0.0625
  %zs0 = call float @llvm.fmuladd.f32(float %z0u, float %nzf, float -0.5)
  %zs1 = call float @llvm.fmuladd.f32(float %z1u, float %nzf, float -0.5)
  %zfl0 = call float @llvm.floor.f32(float %zs0)
  %zfl1 = call float @llvm.floor.f32(float %zs1)
  %zi0_r = call i32 @safe_fptosi_range(float %zfl0, float -1073741824.0, float 1073741824.0, float 0.0)
  %zi1_r0 = call i32 @safe_fptosi_range(float %zfl1, float -1073741824.0, float 1073741824.0, float 0.0)
  %zi1_r = add i32 %zi1_r0, 1
  %zi0 = call i32 @clamp_i32(i32 %zi0_r, i32 0, i32 %nzm1)
  %zi1 = call i32 @clamp_i32(i32 %zi1_r, i32 0, i32 %nzm1)
  br label %my_loop

my_loop:
  %my = phi i32 [ 0, %my_init ], [ %my1, %my_next ]
  %my_done = icmp sge i32 %my, 16
  br i1 %my_done, label %mz_next, label %mx_init
mx_init:
  %myf0 = sitofp i32 %my to float
  %myp1 = add i32 %my, 1
  %myf1 = sitofp i32 %myp1 to float
  %y0u = fmul float %myf0, 0.0625
  %y1u = fmul float %myf1, 0.0625
  %ys0 = call float @llvm.fmuladd.f32(float %y0u, float %nyf, float -0.5)
  %ys1 = call float @llvm.fmuladd.f32(float %y1u, float %nyf, float -0.5)
  %yfl0 = call float @llvm.floor.f32(float %ys0)
  %yfl1 = call float @llvm.floor.f32(float %ys1)
  %yi0_r = call i32 @safe_fptosi_range(float %yfl0, float -1073741824.0, float 1073741824.0, float 0.0)
  %yi1_r0 = call i32 @safe_fptosi_range(float %yfl1, float -1073741824.0, float 1073741824.0, float 0.0)
  %yi1_r = add i32 %yi1_r0, 1
  %yi0 = call i32 @clamp_i32(i32 %yi0_r, i32 0, i32 %nym1)
  %yi1 = call i32 @clamp_i32(i32 %yi1_r, i32 0, i32 %nym1)
  br label %mx_loop

mx_loop:
  %mx = phi i32 [ 0, %mx_init ], [ %mx1, %mx_next ]
  %mx_done = icmp sge i32 %mx, 16
  br i1 %mx_done, label %my_next, label %scan_init
scan_init:
  %mxf0 = sitofp i32 %mx to float
  %mxp1 = add i32 %mx, 1
  %mxf1 = sitofp i32 %mxp1 to float
  %x0u = fmul float %mxf0, 0.0625
  %x1u = fmul float %mxf1, 0.0625
  %xs0 = call float @llvm.fmuladd.f32(float %x0u, float %nxf, float -0.5)
  %xs1 = call float @llvm.fmuladd.f32(float %x1u, float %nxf, float -0.5)
  %xfl0 = call float @llvm.floor.f32(float %xs0)
  %xfl1 = call float @llvm.floor.f32(float %xs1)
  %xi0_r = call i32 @safe_fptosi_range(float %xfl0, float -1073741824.0, float 1073741824.0, float 0.0)
  %xi1_r0 = call i32 @safe_fptosi_range(float %xfl1, float -1073741824.0, float 1073741824.0, float 0.0)
  %xi1_r = add i32 %xi1_r0, 1
  %xi0 = call i32 @clamp_i32(i32 %xi0_r, i32 0, i32 %nxm1)
  %xi1 = call i32 @clamp_i32(i32 %xi1_r, i32 0, i32 %nxm1)
  br label %vz_loop

vz_loop:
  %vz = phi i32 [ %zi0, %scan_init ], [ %vz1, %vz_next ]
  %vmax_z = phi float [ 0.0, %scan_init ], [ %vmax_y, %vz_next ]
  %vz_done = icmp sgt i32 %vz, %zi1
  br i1 %vz_done, label %store_cell, label %vy_loop
vy_loop:
  %vy = phi i32 [ %yi0, %vz_loop ], [ %vy1, %vy_next ]
  %vmax_y = phi float [ %vmax_z, %vz_loop ], [ %vmax_x, %vy_next ]
  %vy_done = icmp sgt i32 %vy, %yi1
  br i1 %vy_done, label %vz_next, label %vx_loop
vx_loop:
  %vx = phi i32 [ %xi0, %vy_loop ], [ %vx1, %vx_next ]
  %vmax_x = phi float [ %vmax_y, %vy_loop ], [ %vmax_n, %vx_next ]
  %vx_done = icmp sgt i32 %vx, %xi1
  br i1 %vx_done, label %vy_next, label %vx_eval
vx_eval:
  %vz64 = sext i32 %vz to i64
  %vy64 = sext i32 %vy to i64
  %vx64 = sext i32 %vx to i64
  %vzy = mul i64 %vz64, %ny64_g
  %vzyp = add i64 %vzy, %vy64
  %vidx0 = mul i64 %vzyp, %nx64_g
  %v64 = add i64 %vidx0, %vx64
  br i1 %is_ug, label %eval_ug, label %eval_rg
eval_ug:
  %dp = getelementptr float, ptr %dens_ptr, i64 %v64
  %dv = load float, ptr %dp, align 4
  br label %vx_next
eval_rg:
  ; Conservative upper bound on RGBUnboundedSpectrum::MaxValue() <= 2 * max(r, g, b)
  %has_sa = icmp ne ptr %sa_ptr, null
  br i1 %has_sa, label %rg_sa, label %rg_sa_def
rg_sa:
  %sap = getelementptr %struct.Vec3f, ptr %sa_ptr, i64 %v64
  %sav = load %struct.Vec3f, ptr %sap, align 4
  %sar = extractvalue %struct.Vec3f %sav, 0
  %sag = extractvalue %struct.Vec3f %sav, 1
  %sab = extractvalue %struct.Vec3f %sav, 2
  %sam0 = call float @llvm.maxnum.f32(float %sar, float %sag)
  %sam1 = call float @llvm.maxnum.f32(float %sam0, float %sab)
  %sam2 = call float @llvm.maxnum.f32(float %sam1, float 0.0)
  %sa_hi = fmul float 2.0, %sam2
  br label %rg_ss_chk
rg_sa_def:
  br label %rg_ss_chk
rg_ss_chk:
  %sa_m = phi float [ %sa_hi, %rg_sa ], [ 1.0, %rg_sa_def ]
  %has_ss = icmp ne ptr %ss_ptr, null
  br i1 %has_ss, label %rg_ss, label %rg_ss_def
rg_ss:
  %ssp = getelementptr %struct.Vec3f, ptr %ss_ptr, i64 %v64
  %ssv = load %struct.Vec3f, ptr %ssp, align 4
  %ssr = extractvalue %struct.Vec3f %ssv, 0
  %ssg = extractvalue %struct.Vec3f %ssv, 1
  %ssb = extractvalue %struct.Vec3f %ssv, 2
  %ssm0 = call float @llvm.maxnum.f32(float %ssr, float %ssg)
  %ssm1 = call float @llvm.maxnum.f32(float %ssm0, float %ssb)
  %ssm2 = call float @llvm.maxnum.f32(float %ssm1, float 0.0)
  %ss_hi = fmul float 2.0, %ssm2
  br label %rg_comb
rg_ss_def:
  br label %rg_comb
rg_comb:
  %ss_m = phi float [ %ss_hi, %rg_ss ], [ 1.0, %rg_ss_def ]
  %st_m = fadd float %sa_m, %ss_m
  %rg_v = fmul float %sscale, %st_m
  br label %vx_next
vx_next:
  %cell_v = phi float [ %dv, %eval_ug ], [ %rg_v, %rg_comb ]
  %vmax_n = call float @llvm.maxnum.f32(float %vmax_x, float %cell_v)
  %vx1 = add i32 %vx, 1
  br label %vx_loop
vy_next:
  %vy1 = add i32 %vy, 1
  br label %vy_loop
vz_next:
  %vz1 = add i32 %vz, 1
  br label %vz_loop

store_cell:
  ; index = mx + 16 * (my + 16 * mz)
  %c0 = shl i32 %mz, 4
  %c1 = add i32 %c0, %my
  %c2 = shl i32 %c1, 4
  %cidx = add i32 %c2, %mx
  %c64 = sext i32 %cidx to i64
  %gp = getelementptr float, ptr %grid, i64 %c64
  store float %vmax_z, ptr %gp, align 4
  br label %mx_next
mx_next:
  %mx1 = add i32 %mx, 1
  br label %mx_loop
my_next:
  %my1 = add i32 %my, 1
  br label %my_loop
mz_next:
  %mz1 = add i32 %mz, 1
  br label %mz_loop

done:
  call void @pbrt_medium_bake(ptr %med)
  ret void
}

define internal ptr @bake_rgb_voxel_grid(ptr captures(none) %rgb_space, ptr %rgb_ptr, i64 %nvox) nounwind {
entry:
  %null_g = icmp eq ptr %rgb_ptr, null
  %bad_n0 = icmp sle i64 %nvox, 0
  %bad_n1 = icmp sgt i64 %nvox, 67108864
  %b0 = or i1 %null_g, %bad_n0
  %bad = or i1 %b0, %bad_n1
  br i1 %bad, label %ret_null, label %alloc
alloc:
  %bytes = mul i64 %nvox, ptrtoint (ptr getelementptr (<4 x float>, ptr null, i32 1) to i64) ; nvox * sizeof(<4 x float>)
  %dst = call ptr @lml_alloc_zero(i64 %bytes)
  %oom = icmp eq ptr %dst, null
  br i1 %oom, label %ret_null, label %loop
loop:
  %i = phi i64 [ 0, %alloc ], [ %i1, %loop ]
  %sp = getelementptr %struct.Vec3f, ptr %rgb_ptr, i64 %i
  %rgb = load %struct.Vec3f, ptr %sp, align 4
  %poly = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %rgb_space, %struct.Vec3f %rgb)
  %dp = getelementptr <4 x float>, ptr %dst, i64 %i
  store <4 x float> %poly, ptr %dp, align 16
  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, %nvox
  br i1 %more, label %loop, label %ret_dst
ret_dst:
  ret ptr %dst
ret_null:
  ret ptr null
}

; Pre-bake constant & RGBGrid spectra once at scene finalization (idempotent, zero ABI change)
define dso_local void @pbrt_medium_bake(ptr %med) nounwind {
entry:
  %null_m = icmp eq ptr %med, null
  br i1 %null_m, label %ret_end, label %go
go:
  %slot_sa = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %space_sa = call ptr @pbrt_rgb_source_space(ptr %slot_sa)
  %slot_ss = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %space_ss = call ptr @pbrt_rgb_source_space(ptr %slot_ss)
  %slot_le = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 2
  %space_le = call ptr @pbrt_rgb_source_space(ptr %slot_le)
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 5
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %kind = load i32, ptr %f0, align 4
  %p20_0 = load ptr, ptr %f20, align 8
  %is0 = icmp eq i32 %kind, 0
  %is3 = icmp eq i32 %kind, 3
  %no_grid = or i1 %is0, %is3
  br i1 %no_grid, label %no_grid_path, label %grid_path

no_grid_path:
  %need_alloc = icmp eq ptr %p20_0, null
  br i1 %need_alloc, label %alloc_small, label %have_bp
alloc_small:
  %sm = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.MedBaked, ptr null, i32 1) to i64))
  %sm_n = icmp eq ptr %sm, null
  br i1 %sm_n, label %ret_end, label %st_small
st_small:
  store ptr %sm, ptr %f20, align 8
  br label %have_bp

grid_path:
  %no_p20 = icmp eq ptr %p20_0, null
  br i1 %no_p20, label %ret_end, label %grid_bp
grid_bp:
  %is_nv_b = icmp eq i32 %kind, 4
  %goff_b = select i1 %is_nv_b, i64 262144, i64 4096
  %gbp = getelementptr float, ptr %p20_0, i64 %goff_b
  br label %have_bp

have_bp:
  %bp = phi ptr [ %p20_0, %no_grid_path ], [ %sm, %st_small ], [ %gbp, %grid_bp ]
  %cur_mag = load i64, ptr %bp, align 8
  %already = icmp eq i64 %cur_mag, 5567905677702612273
  br i1 %already, label %ret_end, label %do_bake

do_bake:
  %sa_rgb = load %struct.Vec3f, ptr %f3, align 4
  %ss_rgb = load %struct.Vec3f, ptr %f4, align 4
  %le_rgb = load %struct.Vec3f, ptr %f5, align 4
  %sa_p = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %space_sa, %struct.Vec3f %sa_rgb)
  %ss_p = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %space_ss, %struct.Vec3f %ss_rgb)
  %le_p = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %space_le, %struct.Vec3f %le_rgb)
  %bp2 = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 2
  %bp3 = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 3
  %bp4 = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 4
  store <4 x float> %sa_p, ptr %bp2, align 16
  store <4 x float> %ss_p, ptr %bp3, align 16
  store <4 x float> %le_p, ptr %bp4, align 16
  %is_rg = icmp eq i32 %kind, 2
  br i1 %is_rg, label %bake_rg, label %chk_bake_nv

chk_bake_nv:
  %is_nv_bk = icmp eq i32 %kind, 4
  br i1 %is_nv_bk, label %bake_nv, label %set_magic

bake_nv:
  ; Pre-bake achromatic NanoVDB scalar constants, 1/dg, and column-major index transform ONCE!
  %nv_f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %nv_f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %nv_f21 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %nv_f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %nv_ssc = load float, ptr %nv_f6, align 4
  %nv_dg = load ptr, ptr %nv_f14, align 8
  %nv_em = load i32, ptr %nv_f21, align 4
  %nv_sa_ach = call i1 @poly4_is_const_achrom(<4 x float> %sa_p)
  %nv_ss_ach = call i1 @poly4_is_const_achrom(<4 x float> %ss_p)
  %nv_ssc_ok = fcmp ogt float %nv_ssc, 0.0
  %nv_dg_ok = icmp ne ptr %nv_dg, null
  %nv_a0 = and i1 %nv_sa_ach, %nv_ss_ach
  %nv_a1 = and i1 %nv_ssc_ok, %nv_dg_ok
  %nv_a = and i1 %nv_a0, %nv_a1
  br i1 %nv_a, label %bake_nv_grid, label %set_magic

bake_nv_grid:
  %nv_dp = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 0
  %nv_gtp = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 3
  %nv_data = load ptr, ptr %nv_dp, align 8
  %nv_gt = load i32, ptr %nv_gtp, align 4
  %nv_d_ok = icmp ne ptr %nv_data, null
  %nv_gt_ok = icmp eq i32 %nv_gt, 1
  %nv_sa_r = extractelement <4 x float> %sa_p, i32 3
  %nv_ss_r = extractelement <4 x float> %ss_p, i32 3
  %nv_hssc = fmul float %nv_ssc, 0.5
  %nv_sa_sc = fmul float %nv_sa_r, %nv_hssc
  %nv_ss_sc = fmul float %nv_ss_r, %nv_hssc
  %nv_st_sc = fadd float %nv_sa_sc, %nv_ss_sc
  %nv_st_ok = fcmp ogt float %nv_st_sc, 0.0
  %nv_bnd = load %struct.Bounds3f, ptr %nv_f2, align 4
  %nv_b0 = extractvalue %struct.Bounds3f %nv_bnd, 0
  %nv_b1 = extractvalue %struct.Bounds3f %nv_bnd, 1
  %nv_b0x = extractvalue %struct.Vec3f %nv_b0, 0
  %nv_b0y = extractvalue %struct.Vec3f %nv_b0, 1
  %nv_b0z = extractvalue %struct.Vec3f %nv_b0, 2
  %nv_b1x = extractvalue %struct.Vec3f %nv_b1, 0
  %nv_b1y = extractvalue %struct.Vec3f %nv_b1, 1
  %nv_b1z = extractvalue %struct.Vec3f %nv_b1, 2
  %nv_dgx = fsub float %nv_b1x, %nv_b0x
  %nv_dgy = fsub float %nv_b1y, %nv_b0y
  %nv_dgz = fsub float %nv_b1z, %nv_b0z
  %nv_gxok = fcmp ogt float %nv_dgx, 0.0
  %nv_gyok = fcmp ogt float %nv_dgy, 0.0
  %nv_gzok = fcmp ogt float %nv_dgz, 0.0
  %nv_ok0 = and i1 %nv_d_ok, %nv_gt_ok
  %nv_ok1 = and i1 %nv_st_ok, %nv_gxok
  %nv_ok2 = and i1 %nv_gyok, %nv_gzok
  %nv_ok01 = and i1 %nv_ok0, %nv_ok1
  %nv_all_ok = and i1 %nv_ok01, %nv_ok2
  br i1 %nv_all_ok, label %bake_nv_store, label %set_magic

bake_nv_store:
  %nv_inv_st = fdiv float 1.0, %nv_st_sc
  %nv_pabs = fmul float %nv_sa_sc, %nv_inv_st
  %nv_par0 = insertelement <4 x float> zeroinitializer, float %nv_st_sc, i32 0
  %nv_par1 = insertelement <4 x float> %nv_par0, float %nv_inv_st, i32 1
  %nv_par = insertelement <4 x float> %nv_par1, float %nv_pabs, i32 2
  %nv_idgx = fdiv float 1.0, %nv_dgx
  %nv_idgy = fdiv float 1.0, %nv_dgy
  %nv_idgz = fdiv float 1.0, %nv_dgz
  %nv_idg0 = insertelement <4 x float> zeroinitializer, float %nv_idgx, i32 0
  %nv_idg1 = insertelement <4 x float> %nv_idg0, float %nv_idgy, i32 1
  %nv_idg = insertelement <4 x float> %nv_idg1, float %nv_idgz, i32 2
  ; Load NanoVDB inv_mat_f[0..8] and trans_f[0..2] -> column-major nc0, nc1, nc2 and nb = -N*tv
  %nvm0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 0
  %nvm1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 1
  %nvm2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 2
  %nvm3p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 3
  %nvm4p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 4
  %nvm5p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 5
  %nvm6p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 6
  %nvm7p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 7
  %nvm8p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 7, i64 8
  %nvtv0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 8, i64 0
  %nvtv1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 8, i64 1
  %nvtv2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %nv_dg, i64 0, i32 8, i64 2
  %nvm0 = load float, ptr %nvm0p, align 4
  %nvm1 = load float, ptr %nvm1p, align 4
  %nvm2 = load float, ptr %nvm2p, align 4
  %nvm3 = load float, ptr %nvm3p, align 4
  %nvm4 = load float, ptr %nvm4p, align 4
  %nvm5 = load float, ptr %nvm5p, align 4
  %nvm6 = load float, ptr %nvm6p, align 4
  %nvm7 = load float, ptr %nvm7p, align 4
  %nvm8 = load float, ptr %nvm8p, align 4
  %nvtvx = load float, ptr %nvtv0p, align 4
  %nvtvy = load float, ptr %nvtv1p, align 4
  %nvtvz = load float, ptr %nvtv2p, align 4
  %nc0_0 = insertelement <4 x float> zeroinitializer, float %nvm0, i32 0
  %nc0_1 = insertelement <4 x float> %nc0_0, float %nvm3, i32 1
  %nc0 = insertelement <4 x float> %nc0_1, float %nvm6, i32 2
  %nc1_0 = insertelement <4 x float> zeroinitializer, float %nvm1, i32 0
  %nc1_1 = insertelement <4 x float> %nc1_0, float %nvm4, i32 1
  %nc1 = insertelement <4 x float> %nc1_1, float %nvm7, i32 2
  %nc2_0 = insertelement <4 x float> zeroinitializer, float %nvm2, i32 0
  %nc2_1 = insertelement <4 x float> %nc2_0, float %nvm5, i32 1
  %nc2 = insertelement <4 x float> %nc2_1, float %nvm8, i32 2
  %vntx = call <4 x float> @splat4(float %nvtvx)
  %vnty = call <4 x float> @splat4(float %nvtvy)
  %vntz = call <4 x float> @splat4(float %nvtvz)
  %nb_t0 = fmul <4 x float> %vntz, %nc2
  %nb_t1 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vnty, <4 x float> %nc1, <4 x float> %nb_t0)
  %nb_pos = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vntx, <4 x float> %nc0, <4 x float> %nb_t1)
  %nb = fneg <4 x float> %nb_pos
  %bp1_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 1
  %bp8_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 8
  %bp9_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 9
  %bp10_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 10
  %bp11_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 11
  %bp12_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 12
  %bp13_nv = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 13
  store <4 x float> %nv_par, ptr %bp8_nv, align 16
  store <4 x float> %nv_idg, ptr %bp9_nv, align 16
  store <4 x float> %nc0, ptr %bp10_nv, align 16
  store <4 x float> %nc1, ptr %bp11_nv, align 16
  store <4 x float> %nc2, ptr %bp12_nv, align 16
  store <4 x float> %nb, ptr %bp13_nv, align 16
  %nv_noem = icmp eq i32 %nv_em, 0
  %nv_fl = select i1 %nv_noem, i64 3, i64 1
  store i64 %nv_fl, ptr %bp1_nv, align 8
  br label %set_magic

bake_rg:
  %nxp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %nyp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %nzp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %nx = load i32, ptr %nxp, align 4
  %ny = load i32, ptr %nyp, align 4
  %nz = load i32, ptr %nzp, align 4
  %okx = icmp sgt i32 %nx, 0
  %oky = icmp sgt i32 %ny, 0
  %okz = icmp sgt i32 %nz, 0
  %okxy = and i1 %okx, %oky
  %okxyz = and i1 %okxy, %okz
  br i1 %okxyz, label %bake_rg_go, label %set_magic
bake_rg_go:
  %nx64 = zext i32 %nx to i64
  %ny64 = zext i32 %ny to i64
  %nz64 = zext i32 %nz to i64
  %nxy = mul i64 %nx64, %ny64
  %nvox = mul i64 %nxy, %nz64
  %f17 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 17
  %f18 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 18
  %f19 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 19
  %gsa = load ptr, ptr %f17, align 8
  %gss = load ptr, ptr %f18, align 8
  %gle = load ptr, ptr %f19, align 8
  %bsa = call ptr @bake_rgb_voxel_grid(ptr %space_sa, ptr %gsa, i64 %nvox)
  %bss = call ptr @bake_rgb_voxel_grid(ptr %space_ss, ptr %gss, i64 %nvox)
  %ble = call ptr @bake_rgb_voxel_grid(ptr %space_le, ptr %gle, i64 %nvox)
  %bp5 = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 5
  %bp6 = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 6
  %bp7 = getelementptr %struct.MedBaked, ptr %bp, i64 0, i32 7
  store ptr %bsa, ptr %bp5, align 8
  store ptr %bss, ptr %bp6, align 8
  store ptr %ble, ptr %bp7, align 8
  br label %set_magic

set_magic:
  store i64 5567905677702612273, ptr %bp, align 8
  br label %ret_end

ret_end:
  ret void
}

define dso_local void @pbrt_medium_free(ptr %med) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %f15 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %f16 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 16
  %f17 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 17
  %f18 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 18
  %f19 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 19
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %kind = load i32, ptr %f0, align 4
  %p14 = load ptr, ptr %f14, align 8
  %p15 = load ptr, ptr %f15, align 8
  %p16 = load ptr, ptr %f16, align 8
  %p17 = load ptr, ptr %f17, align 8
  %p18 = load ptr, ptr %f18, align 8
  %p19 = load ptr, ptr %f19, align 8
  %p20 = load ptr, ptr %f20, align 8
  %is_nv = icmp eq i32 %kind, 4
  br i1 %is_nv, label %free_nv, label %free_ptrs
free_nv:
  %nv14_ok = icmp ne ptr %p14, null
  br i1 %nv14_ok, label %fnv14, label %chk_nv15
fnv14:
  call void @pbrt_nanovdb_free(ptr %p14)
  br label %chk_nv15
chk_nv15:
  %nv15_ok = icmp ne ptr %p15, null
  br i1 %nv15_ok, label %fnv15, label %free_ptrs
fnv15:
  call void @pbrt_nanovdb_free(ptr %p15)
  br label %free_ptrs
free_ptrs:
  %bp_f = call ptr @med_get_baked(ptr %med, i32 %kind)
  %has_bp = icmp ne ptr %bp_f, null
  br i1 %has_bp, label %free_baked, label %free_raw
free_baked:
  %bf5 = getelementptr %struct.MedBaked, ptr %bp_f, i64 0, i32 5
  %bf6 = getelementptr %struct.MedBaked, ptr %bp_f, i64 0, i32 6
  %bf7 = getelementptr %struct.MedBaked, ptr %bp_f, i64 0, i32 7
  %b5 = load ptr, ptr %bf5, align 8
  %b6 = load ptr, ptr %bf6, align 8
  %b7 = load ptr, ptr %bf7, align 8
  call void @lml_free(ptr %b5)
  call void @lml_free(ptr %b6)
  call void @lml_free(ptr %b7)
  br label %free_raw
free_raw:
  call void @lml_free(ptr %p14)
  call void @lml_free(ptr %p15)
  call void @lml_free(ptr %p16)
  call void @lml_free(ptr %p17)
  call void @lml_free(ptr %p18)
  call void @lml_free(ptr %p19)
  call void @lml_free(ptr %p20)
  ret void
}

; ============================================================================
; Only the fixed spectra of homogeneous, uniform, cloud and NanoVDB media
; use integer nm. Keep the continuous RGB-grid and temperature paths above
; and below independent of that lookup. Use the same bins for the majorant,
; point samples and transmittance, with or without a precomputed polynomial.
declare <4 x float> @pbrt_tabulated_nm(<4 x float>) memory(none)

define internal <4 x float> @medium_dense_poly(<4 x float> %poly, <4 x float> %lams) nounwind memory(none) {
entry:
  %nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %valid = fcmp ogt <4 x float> %nm, zeroinitializer
  %v = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %nm)
  %r = select <4 x i1> %valid, <4 x float> %v, <4 x float> zeroinitializer
  ret <4 x float> %r
}

define internal <4 x float> @medium_dense_rgb(ptr %space, %struct.Vec3f %rgb, <4 x float> %lams) nounwind memory(read) {
entry:
  %poly = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %space, %struct.Vec3f %rgb)
  %r = call <4 x float> @medium_dense_poly(<4 x float> %poly, <4 x float> %lams)
  ret <4 x float> %r
}

; SamplePoint: Evaluate (sigma_a, sigma_s, Le, g) at world point p
; ============================================================================

declare float @pbrt_blackbody_normalized(float, float) nounwind memory(none)
declare <4 x float> @pbrt_blackbody_normalized4(<4 x float>, float) nounwind memory(none)

; Use the same FP32 FastExp/Planck evaluation as non-volume emission (1x peak + 4-wide SIMD).
define dso_local <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float %temp) nounwind memory(none) {
entry:
  %v = call <4 x float> @pbrt_blackbody_normalized4(<4 x float> %lams, float %temp)
  ret <4 x float> %v
}

; Internal NanoVDB point sampler (shared by cached & uncached entrypoints)
; Skips baked/RGB lookup, temperature sampling, and blackbody when density <= 0.
define internal %struct.MediumProps @sample_nvdb_impl(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams, ptr %acc_d, ptr %acc_t) nounwind alwaysinline {
entry:
  %slot_sa = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %space_sa = call ptr @pbrt_rgb_source_space(ptr %slot_sa)
  %slot_ss = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %space_ss = call ptr @pbrt_rgb_source_space(ptr %slot_ss)
  %slot_le = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 2
  %space_le = call ptr @pbrt_rgb_source_space(ptr %slot_le)
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f8 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %dp_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %sscale = load float, ptr %f6, align 4
  %g = load float, ptr %f8, align 4
  %dgrid_nv = load ptr, ptr %dp_nv, align 8
  %has_dg = icmp ne ptr %dgrid_nv, null
  br i1 %has_dg, label %nv_ld_d, label %nv_zero_fast

nv_ld_d:
  %pm_nv = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %use_ad = icmp ne ptr %acc_d, null
  br i1 %use_ad, label %nv_d_cached, label %nv_d_cold

nv_d_cached:
  %idx_d = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %dgrid_nv, %struct.Vec3f %pm_nv)
  %dnv_c = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_d, %struct.Vec3f %idx_d)
  br label %nv_d_merge

nv_d_cold:
  %dnv_u = call float @pbrt_nanovdb_sample_trilinear_world(ptr %dgrid_nv, %struct.Vec3f %pm_nv)
  br label %nv_d_merge

nv_d_merge:
  %dnv0 = phi float [ %dnv_c, %nv_d_cached ], [ %dnv_u, %nv_d_cold ]
  %dnv = call float @llvm.maxnum.f32(float 0.0, float %dnv0)
  %dnv_sc = fmul float %dnv, %sscale
  %dnv_pos = fcmp ogt float %dnv_sc, 0.0
  br i1 %dnv_pos, label %nv_eval_s, label %nv_zero_fast

nv_zero_fast:
  ; Zero density -> sigma_a = sigma_s = 0 and emission (sigma_a * Le) = 0!
  %rz0 = insertvalue %struct.MediumProps zeroinitializer, float %g, 3
  ret %struct.MediumProps %rz0

nv_eval_s:
  %vdnv = call <4 x float> @splat4(float %dnv_sc)
  %bp_nv = call ptr @med_get_baked(ptr %med, i32 4)
  %hb_nv = icmp ne ptr %bp_nv, null
  br i1 %hb_nv, label %nv_s_baked, label %nv_s_dyn

nv_s_baked:
  %bn2 = getelementptr %struct.MedBaked, ptr %bp_nv, i64 0, i32 2
  %bn3 = getelementptr %struct.MedBaked, ptr %bp_nv, i64 0, i32 3
  %pn_sa = load <4 x float>, ptr %bn2, align 16
  %pn_ss = load <4 x float>, ptr %bn3, align 16
  %sa_nb = call <4 x float> @medium_dense_poly(<4 x float> %pn_sa, <4 x float> %lams)
  %ss_nb = call <4 x float> @medium_dense_poly(<4 x float> %pn_ss, <4 x float> %lams)
  %sa_nbs = fmul <4 x float> %sa_nb, %vdnv
  %ss_nbs = fmul <4 x float> %ss_nb, %vdnv
  br label %nv_got_s

nv_s_dyn:
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %sa_rgb = load %struct.Vec3f, ptr %f3, align 4
  %ss_rgb = load %struct.Vec3f, ptr %f4, align 4
  %sa_nv0 = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb, <4 x float> %lams)
  %ss_nv0 = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb, <4 x float> %lams)
  %sa_nds = fmul <4 x float> %sa_nv0, %vdnv
  %ss_nds = fmul <4 x float> %ss_nv0, %vdnv
  br label %nv_got_s

nv_got_s:
  %sa_nv = phi <4 x float> [ %sa_nbs, %nv_s_baked ], [ %sa_nds, %nv_s_dyn ]
  %ss_nv = phi <4 x float> [ %ss_nbs, %nv_s_baked ], [ %ss_nds, %nv_s_dyn ]

  %f21nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %em_nv = load i32, ptr %f21nv, align 4
  %is_em_nv = icmp ne i32 %em_nv, 0
  br i1 %is_em_nv, label %nv_chk_lsc, label %nv_fin

nv_chk_lsc:
  %f7 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %lscale = load float, ptr %f7, align 4
  %lsc_nv_pos = fcmp ogt float %lscale, 0.0
  br i1 %lsc_nv_pos, label %nv_chk_t, label %nv_fin

nv_chk_t:
  %tp_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %tgrid_nv = load ptr, ptr %tp_nv, align 8
  %has_tg = icmp ne ptr %tgrid_nv, null
  br i1 %has_tg, label %nv_temp, label %nv_le_rgb

nv_temp:
  %use_at = icmp ne ptr %acc_t, null
  br i1 %use_at, label %nv_t_cached, label %nv_t_cold

nv_t_cached:
  %idx_t = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %tgrid_nv, %struct.Vec3f %pm_nv)
  %tnv_c = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_t, %struct.Vec3f %idx_t)
  br label %nv_t_eval

nv_t_cold:
  %tnv_u = call float @pbrt_nanovdb_sample_trilinear_world(ptr %tgrid_nv, %struct.Vec3f %pm_nv)
  br label %nv_t_eval

nv_t_eval:
  %tnv_raw = phi float [ %tnv_c, %nv_t_cached ], [ %tnv_u, %nv_t_cold ]
  %f9nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 9
  %f10nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 10
  %toff_nv = load float, ptr %f9nv, align 4
  %tsc_nv = load float, ptr %f10nv, align 4
  %tnv0 = fsub float %tnv_raw, %toff_nv
  %tnv = fmul float %tnv0, %tsc_nv
  %hot_nv = fcmp ogt float %tnv, 100.0
  br i1 %hot_nv, label %nv_bb, label %nv_fin

nv_bb:
  %bb_nv = call <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float %tnv)
  %vlsc_nv = call <4 x float> @splat4(float %lscale)
  %le_nv_bb = fmul <4 x float> %bb_nv, %vlsc_nv
  br label %nv_fin

nv_le_rgb:
  br i1 %hb_nv, label %nv_le_b, label %nv_le_d
nv_le_b:
  %bn4 = getelementptr %struct.MedBaked, ptr %bp_nv, i64 0, i32 4
  %pn_le = load <4 x float>, ptr %bn4, align 16
  %ler_nb_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %ler_nb = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %space_le, <4 x float> %pn_le, <4 x float> %ler_nb_nm)
  br label %nv_le_sc
nv_le_d:
  %f5 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 5
  %le_rgb = load %struct.Vec3f, ptr %f5, align 4
  %ler_nd_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %ler_nd = call <4 x float> @pbrt_illuminant_in_space(ptr %space_le, %struct.Vec3f %le_rgb, <4 x float> %ler_nd_nm)
  br label %nv_le_sc
nv_le_sc:
  %ler_nv0 = phi <4 x float> [ %ler_nb, %nv_le_b ], [ %ler_nd, %nv_le_d ]
  %lsc_nvd = fmul float %lscale, %dnv
  %vlsc_nvd = call <4 x float> @splat4(float %lsc_nvd)
  %le_nv_sp = fmul <4 x float> %ler_nv0, %vlsc_nvd
  br label %nv_fin

nv_fin:
  %le_nv = phi <4 x float> [ zeroinitializer, %nv_got_s ], [ zeroinitializer, %nv_chk_lsc ], [ zeroinitializer, %nv_t_eval ], [ %le_nv_bb, %nv_bb ], [ %le_nv_sp, %nv_le_sc ]
  %rnv0 = insertvalue %struct.MediumProps poison, <4 x float> %sa_nv, 0
  %rnv1 = insertvalue %struct.MediumProps %rnv0, <4 x float> %ss_nv, 1
  %rnv2 = insertvalue %struct.MediumProps %rnv1, <4 x float> %le_nv, 2
  %rnv3 = insertvalue %struct.MediumProps %rnv2, float %g, 3
  ret %struct.MediumProps %rnv3
}

define dso_local void @pbrt_medium_nvdb_accs_init(ptr %med, ptr %acc_d, ptr %acc_t) nounwind {
entry:
  %mn = icmp eq ptr %med, null
  br i1 %mn, label %done, label %chk_kind
chk_kind:
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv = icmp eq i32 %kind, 4
  br i1 %is_nv, label %init_d, label %done
init_d:
  %has_ad = icmp ne ptr %acc_d, null
  br i1 %has_ad, label %do_ad, label %init_t
do_ad:
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %dgrid = load ptr, ptr %f14, align 8
  call void @pbrt_nanovdb_accessor_init(ptr %acc_d, ptr %dgrid)
  br label %init_t
init_t:
  %has_at = icmp ne ptr %acc_t, null
  br i1 %has_at, label %chk_tg, label %done
chk_tg:
  %f15 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %tgrid = load ptr, ptr %f15, align 8
  %has_tg = icmp ne ptr %tgrid, null
  br i1 %has_tg, label %do_at, label %null_at
do_at:
  call void @pbrt_nanovdb_accessor_init(ptr %acc_t, ptr %tgrid)
  br label %done
null_at:
  store ptr null, ptr %acc_t, align 8
  br label %done
done:
  ret void
}

; Procedural CloudMedium density helper (shared by full & sigma_t-only samplers)
define internal float @cloud_eval_density(ptr %med, %struct.Vec3f %pm_c) nounwind {
entry:
  %f22 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 22
  %f23 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 23
  %f24 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 24
  %cdens = load float, ptr %f22, align 4
  %cwisp = load float, ptr %f23, align 4
  %cfreq = load float, ptr %f24, align 4
  %pp0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %pm_c, float %cfreq)
  %has_wisp = fcmp ogt float %cwisp, 0.0
  br i1 %has_wisp, label %wisp_init, label %fbm_entry

wisp_init:
  %vomega0 = fmul float 0x3FA99999A0000000, %cwisp ; 0.05 * wispiness
  br label %wisp_loop
wisp_loop:
  %wi = phi i32 [ 0, %wisp_init ], [ %wi1, %wisp_loop ]
  %wpp = phi %struct.Vec3f [ %pp0, %wisp_init ], [ %wpp1, %wisp_loop ]
  %vom = phi float [ %vomega0, %wisp_init ], [ %vom1, %wisp_loop ]
  %vlam = phi float [ 10.0, %wisp_init ], [ %vlam1, %wisp_loop ]
  %wq = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wpp, float %vlam)
  %wqx = extractvalue %struct.Vec3f %wq, 0
  %wqy = extractvalue %struct.Vec3f %wq, 1
  %wqz = extractvalue %struct.Vec3f %wq, 2
  ; Central-difference DNoise(wq) with exact dyadic eps = 2^-10 (1/(2*eps) = 512.0)
  %wxp = fadd float %wqx, 0x3F50000000000000
  %wxm = fsub float %wqx, 0x3F50000000000000
  %wyp = fadd float %wqy, 0x3F50000000000000
  %wym = fsub float %wqy, 0x3F50000000000000
  %wzp = fadd float %wqz, 0x3F50000000000000
  %wzm = fsub float %wqz, 0x3F50000000000000
  %nxp_w = call float @pbrt_perlin_noise3(float %wxp, float %wqy, float %wqz)
  %nxm_w = call float @pbrt_perlin_noise3(float %wxm, float %wqy, float %wqz)
  %nyp_w = call float @pbrt_perlin_noise3(float %wqx, float %wyp, float %wqz)
  %nym_w = call float @pbrt_perlin_noise3(float %wqx, float %wym, float %wqz)
  %nzp_w = call float @pbrt_perlin_noise3(float %wqx, float %wqy, float %wzp)
  %nzm_w = call float @pbrt_perlin_noise3(float %wqx, float %wqy, float %wzm)
  %gnx0 = fsub float %nxp_w, %nxm_w
  %gny0 = fsub float %nyp_w, %nym_w
  %gnz0 = fsub float %nzp_w, %nzm_w
  %gsc = fmul float %vom, 512.0
  %gnx = fmul float %gnx0, %gsc
  %gny = fmul float %gny0, %gsc
  %gnz = fmul float %gnz0, %gsc
  %dvec = call %struct.Vec3f @pbrt_vec3_make(float %gnx, float %gny, float %gnz)
  %wpp1 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wpp, %struct.Vec3f %dvec)
  %vom1 = fmul float %vom, 0.5
  %vlam1 = fmul float %vlam, 0x3FFFD70A40000000 ; 1.99
  %wi1 = add i32 %wi, 1
  %wmore = icmp slt i32 %wi1, 2
  br i1 %wmore, label %wisp_loop, label %fbm_entry

fbm_entry:
  %pp = phi %struct.Vec3f [ %pp0, %entry ], [ %wpp1, %wisp_loop ]
  br label %fbm_loop
fbm_loop:
  %fi = phi i32 [ 0, %fbm_entry ], [ %fi1, %fbm_loop ]
  %d_acc = phi float [ 0.0, %fbm_entry ], [ %d_acc1, %fbm_loop ]
  %om = phi float [ 0.5, %fbm_entry ], [ %om1, %fbm_loop ]
  %lam = phi float [ 1.0, %fbm_entry ], [ %lam1, %fbm_loop ]
  %lp = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %pp, float %lam)
  %lpx = extractvalue %struct.Vec3f %lp, 0
  %lpy = extractvalue %struct.Vec3f %lp, 1
  %lpz = extractvalue %struct.Vec3f %lp, 2
  %nv = call float @pbrt_perlin_noise3(float %lpx, float %lpy, float %lpz)
  %d_acc1 = call float @llvm.fmuladd.f32(float %om, float %nv, float %d_acc)
  %om1 = fmul float %om, 0.5
  %lam1 = fmul float %lam, 0x3FFFD70A40000000 ; 1.99
  %fi1 = add i32 %fi, 1
  %fmore = icmp slt i32 %fi1, 5
  br i1 %fmore, label %fbm_loop, label %cloud_fin
cloud_fin:
  %py_c = extractvalue %struct.Vec3f %pm_c, 1
  %omy = fsub float 1.0, %py_c
  %c0 = fmul float %omy, 4.5
  %c1 = fmul float %c0, %cdens
  %c2 = fmul float %c1, %d_acc1
  %dc0 = call float @pbrt_clampf(float %c2, float 0.0, float 1.0)
  %alt0 = fsub float 0.5, %py_c
  %alt1 = call float @llvm.maxnum.f32(float 0.0, float %alt0)
  %dc1 = call float @llvm.fmuladd.f32(float 2.0, float %alt1, float %dc0)
  %dc = call float @pbrt_clampf(float %dc1, float 0.0, float 1.0)
  ret float %dc
}

; Fast sigma_t = sigma_a + sigma_s only point sampler (for ratio-tracking shadow rays).
; Identical to (sa + ss) from @pbrt_medium_sample_point_cached for all medium kinds,
; while completely bypassing temperature grid lookups, blackbody_spec4, and Le evaluation.
define dso_local <4 x float> @pbrt_medium_sample_sigma_t_cached(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams, ptr %acc_d) nounwind {
entry:
  %slot_sa = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %space_sa = call ptr @pbrt_rgb_source_space(ptr %slot_sa)
  %slot_ss = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %space_ss = call ptr @pbrt_rgb_source_space(ptr %slot_ss)
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv = icmp eq i32 %kind, 4
  br i1 %is_nv, label %do_nvdb, label %non_nvdb

do_nvdb:
  %f1_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi_nv = getelementptr %struct.Transform, ptr %f1_nv, i64 0, i32 1
  %f6_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %dp_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %sscale_nv = load float, ptr %f6_nv, align 4
  %dgrid_nv = load ptr, ptr %dp_nv, align 8
  %has_dg = icmp ne ptr %dgrid_nv, null
  br i1 %has_dg, label %nv_ld_d, label %ret_zero

nv_ld_d:
  %pm_nv = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi_nv, %struct.Vec3f %p_w)
  %use_ad = icmp ne ptr %acc_d, null
  br i1 %use_ad, label %nv_d_cached, label %nv_d_cold

nv_d_cached:
  %idx_d = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %dgrid_nv, %struct.Vec3f %pm_nv)
  %dnv_c = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_d, %struct.Vec3f %idx_d)
  br label %nv_d_merge

nv_d_cold:
  %dnv_u = call float @pbrt_nanovdb_sample_trilinear_world(ptr %dgrid_nv, %struct.Vec3f %pm_nv)
  br label %nv_d_merge

nv_d_merge:
  %dnv0 = phi float [ %dnv_c, %nv_d_cached ], [ %dnv_u, %nv_d_cold ]
  %dnv = call float @llvm.maxnum.f32(float 0.0, float %dnv0)
  %dnv_sc = fmul float %dnv, %sscale_nv
  %dnv_pos = fcmp ogt float %dnv_sc, 0.0
  br i1 %dnv_pos, label %nv_eval_s, label %ret_zero

nv_eval_s:
  %vdnv = call <4 x float> @splat4(float %dnv_sc)
  %bp_nv = call ptr @med_get_baked(ptr %med, i32 4)
  %hb_nv = icmp ne ptr %bp_nv, null
  br i1 %hb_nv, label %nv_s_baked, label %nv_s_dyn

nv_s_baked:
  %bn2 = getelementptr %struct.MedBaked, ptr %bp_nv, i64 0, i32 2
  %bn3 = getelementptr %struct.MedBaked, ptr %bp_nv, i64 0, i32 3
  %pn_sa = load <4 x float>, ptr %bn2, align 16
  %pn_ss = load <4 x float>, ptr %bn3, align 16
  %sa_nb = call <4 x float> @medium_dense_poly(<4 x float> %pn_sa, <4 x float> %lams)
  %ss_nb = call <4 x float> @medium_dense_poly(<4 x float> %pn_ss, <4 x float> %lams)
  %sa_nbs = fmul <4 x float> %sa_nb, %vdnv
  %ss_nbs = fmul <4 x float> %ss_nb, %vdnv
  %st_nb = fadd <4 x float> %sa_nbs, %ss_nbs
  ret <4 x float> %st_nb

nv_s_dyn:
  %f3_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %sa_rgb_nv = load %struct.Vec3f, ptr %f3_nv, align 4
  %ss_rgb_nv = load %struct.Vec3f, ptr %f4_nv, align 4
  %sa_nv0 = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_nv, <4 x float> %lams)
  %ss_nv0 = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_nv, <4 x float> %lams)
  %sa_nds = fmul <4 x float> %sa_nv0, %vdnv
  %ss_nds = fmul <4 x float> %ss_nv0, %vdnv
  %st_nd = fadd <4 x float> %sa_nds, %ss_nds
  ret <4 x float> %st_nd

non_nvdb:
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %sscale = load float, ptr %f6, align 4

  switch i32 %kind, label %do_homo [
    i32 0, label %do_homo
    i32 1, label %do_ug
    i32 2, label %do_rg
    i32 3, label %do_cloud
  ]

do_homo:
  %vs_h = call <4 x float> @splat4(float %sscale)
  %bp_h = call ptr @med_get_baked(ptr %med, i32 0)
  %hb_h = icmp ne ptr %bp_h, null
  br i1 %hb_h, label %homo_baked, label %homo_dyn
homo_baked:
  %bh2 = getelementptr %struct.MedBaked, ptr %bp_h, i64 0, i32 2
  %bh3 = getelementptr %struct.MedBaked, ptr %bp_h, i64 0, i32 3
  %ph_sa = load <4 x float>, ptr %bh2, align 16
  %ph_ss = load <4 x float>, ptr %bh3, align 16
  %sa_hb = call <4 x float> @medium_dense_poly(<4 x float> %ph_sa, <4 x float> %lams)
  %ss_hb = call <4 x float> @medium_dense_poly(<4 x float> %ph_ss, <4 x float> %lams)
  %sa_hbs = fmul <4 x float> %sa_hb, %vs_h
  %ss_hbs = fmul <4 x float> %ss_hb, %vs_h
  %st_hb = fadd <4 x float> %sa_hbs, %ss_hbs
  ret <4 x float> %st_hb
homo_dyn:
  %f3_h = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4_h = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %sa_rgb_h = load %struct.Vec3f, ptr %f3_h, align 4
  %ss_rgb_h = load %struct.Vec3f, ptr %f4_h, align 4
  %sa_hd = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_h, <4 x float> %lams)
  %ss_hd = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_h, <4 x float> %lams)
  %sa_hds = fmul <4 x float> %sa_hd, %vs_h
  %ss_hds = fmul <4 x float> %ss_hd, %vs_h
  %st_hd = fadd <4 x float> %sa_hds, %ss_hds
  ret <4 x float> %st_hd

do_ug:
  %bnd_u = load %struct.Bounds3f, ptr %f2, align 4
  %pm_u = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %po_u = call %struct.Vec3f @bounds_offset(%struct.Bounds3f %bnd_u, %struct.Vec3f %pm_u)
  %nxp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %nyp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %nzp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %dp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %nx_u = load i32, ptr %nxp_u, align 4
  %ny_u = load i32, ptr %nyp_u, align 4
  %nz_u = load i32, ptr %nzp_u, align 4
  %dptr_u = load ptr, ptr %dp_u, align 8
  %dens = call float @grid_f32_lookup(ptr %dptr_u, i32 %nx_u, i32 %ny_u, i32 %nz_u, %struct.Vec3f %po_u)
  %d_sc = fmul float %dens, %sscale
  %d_pos = fcmp ogt float %d_sc, 0.0
  br i1 %d_pos, label %ug_eval_s, label %ret_zero
ug_eval_s:
  %vd_sc = call <4 x float> @splat4(float %d_sc)
  %bp_u = call ptr @med_get_baked(ptr %med, i32 1)
  %hb_u = icmp ne ptr %bp_u, null
  br i1 %hb_u, label %ug_s_baked, label %ug_s_dyn
ug_s_baked:
  %bu2 = getelementptr %struct.MedBaked, ptr %bp_u, i64 0, i32 2
  %bu3 = getelementptr %struct.MedBaked, ptr %bp_u, i64 0, i32 3
  %pu_sa = load <4 x float>, ptr %bu2, align 16
  %pu_ss = load <4 x float>, ptr %bu3, align 16
  %sa_ub = call <4 x float> @medium_dense_poly(<4 x float> %pu_sa, <4 x float> %lams)
  %ss_ub = call <4 x float> @medium_dense_poly(<4 x float> %pu_ss, <4 x float> %lams)
  %sa_ubs = fmul <4 x float> %sa_ub, %vd_sc
  %ss_ubs = fmul <4 x float> %ss_ub, %vd_sc
  %st_ub = fadd <4 x float> %sa_ubs, %ss_ubs
  ret <4 x float> %st_ub
ug_s_dyn:
  %f3_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %sa_rgb_u = load %struct.Vec3f, ptr %f3_u, align 4
  %ss_rgb_u = load %struct.Vec3f, ptr %f4_u, align 4
  %sa_u0 = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_u, <4 x float> %lams)
  %ss_u0 = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_u, <4 x float> %lams)
  %sa_uds = fmul <4 x float> %sa_u0, %vd_sc
  %ss_uds = fmul <4 x float> %ss_u0, %vd_sc
  %st_ud = fadd <4 x float> %sa_uds, %ss_uds
  ret <4 x float> %st_ud

do_rg:
  %bnd_r = load %struct.Bounds3f, ptr %f2, align 4
  %pm_r = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %po_r = call %struct.Vec3f @bounds_offset(%struct.Bounds3f %bnd_r, %struct.Vec3f %pm_r)
  %nxp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %nyp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %nzp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %sap_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 17
  %ssp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 18
  %nx_r = load i32, ptr %nxp_r, align 4
  %ny_r = load i32, ptr %nyp_r, align 4
  %nz_r = load i32, ptr %nzp_r, align 4
  %sa_gp = load ptr, ptr %sap_r, align 8
  %ss_gp = load ptr, ptr %ssp_r, align 8
  %vs_r = call <4 x float> @splat4(float %sscale)
  %one4_r = call <4 x float> @splat4(float 1.0)
  %bp_r = call ptr @med_get_baked(ptr %med, i32 2)
  %hb_r = icmp ne ptr %bp_r, null

  %has_sag = icmp ne ptr %sa_gp, null
  br i1 %has_sag, label %rg_do_sa, label %rg_sa_1
rg_do_sa:
  br i1 %hb_r, label %rg_sa_chk_b, label %rg_sa_dyn
rg_sa_chk_b:
  %br5 = getelementptr %struct.MedBaked, ptr %bp_r, i64 0, i32 5
  %bsa_p = load ptr, ptr %br5, align 8
  %has_bsa = icmp ne ptr %bsa_p, null
  br i1 %has_bsa, label %rg_sa_baked, label %rg_sa_dyn
rg_sa_baked:
  %sa_gvb = call <4 x float> @grid_poly4_lookup_spec4(ptr %space_sa, ptr %bsa_p, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_chk_ss
rg_sa_dyn:
  %sa_gv = call <4 x float> @grid_rgb_lookup_spec4(ptr %space_sa, ptr %sa_gp, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_chk_ss
rg_sa_1:
  br label %rg_chk_ss
rg_chk_ss:
  %sa_r0 = phi <4 x float> [ %sa_gvb, %rg_sa_baked ], [ %sa_gv, %rg_sa_dyn ], [ %one4_r, %rg_sa_1 ]
  %sa_r = fmul <4 x float> %sa_r0, %vs_r
  %has_ssg = icmp ne ptr %ss_gp, null
  br i1 %has_ssg, label %rg_do_ss, label %rg_ss_1
rg_do_ss:
  br i1 %hb_r, label %rg_ss_chk_b, label %rg_ss_dyn
rg_ss_chk_b:
  %br6 = getelementptr %struct.MedBaked, ptr %bp_r, i64 0, i32 6
  %bss_p = load ptr, ptr %br6, align 8
  %has_bss = icmp ne ptr %bss_p, null
  br i1 %has_bss, label %rg_ss_baked, label %rg_ss_dyn
rg_ss_baked:
  %ss_gvb = call <4 x float> @grid_poly4_lookup_spec4(ptr %space_ss, ptr %bss_p, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_fin
rg_ss_dyn:
  %ss_gv = call <4 x float> @grid_rgb_lookup_spec4(ptr %space_ss, ptr %ss_gp, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_fin
rg_ss_1:
  br label %rg_fin
rg_fin:
  %ss_r0 = phi <4 x float> [ %ss_gvb, %rg_ss_baked ], [ %ss_gv, %rg_ss_dyn ], [ %one4_r, %rg_ss_1 ]
  %ss_r = fmul <4 x float> %ss_r0, %vs_r
  %st_r = fadd <4 x float> %sa_r, %ss_r
  ret <4 x float> %st_r

do_cloud:
  %pm_c = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %dc = call float @cloud_eval_density(ptr %med, %struct.Vec3f %pm_c)
  %dc_sc = fmul float %dc, %sscale
  %dc_pos = fcmp ogt float %dc_sc, 0.0
  br i1 %dc_pos, label %cloud_eval, label %ret_zero
cloud_eval:
  %vdc = call <4 x float> @splat4(float %dc_sc)
  %bp_c = call ptr @med_get_baked(ptr %med, i32 3)
  %hb_c = icmp ne ptr %bp_c, null
  br i1 %hb_c, label %cloud_baked, label %cloud_dyn
cloud_baked:
  %bc2 = getelementptr %struct.MedBaked, ptr %bp_c, i64 0, i32 2
  %bc3 = getelementptr %struct.MedBaked, ptr %bp_c, i64 0, i32 3
  %pc_sa = load <4 x float>, ptr %bc2, align 16
  %pc_ss = load <4 x float>, ptr %bc3, align 16
  %sa_cb = call <4 x float> @medium_dense_poly(<4 x float> %pc_sa, <4 x float> %lams)
  %ss_cb = call <4 x float> @medium_dense_poly(<4 x float> %pc_ss, <4 x float> %lams)
  %sa_cbs = fmul <4 x float> %sa_cb, %vdc
  %ss_cbs = fmul <4 x float> %ss_cb, %vdc
  %st_cb = fadd <4 x float> %sa_cbs, %ss_cbs
  ret <4 x float> %st_cb
cloud_dyn:
  %f3_c = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4_c = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %sa_rgb_c = load %struct.Vec3f, ptr %f3_c, align 4
  %ss_rgb_c = load %struct.Vec3f, ptr %f4_c, align 4
  %sa_c0 = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_c, <4 x float> %lams)
  %ss_c0 = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_c, <4 x float> %lams)
  %sa_cds = fmul <4 x float> %sa_c0, %vdc
  %ss_cds = fmul <4 x float> %ss_c0, %vdc
  %st_cd = fadd <4 x float> %sa_cds, %ss_cds
  ret <4 x float> %st_cd

ret_zero:
  ret <4 x float> zeroinitializer
}

define dso_local %struct.MediumProps @pbrt_medium_sample_point_cached(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams, ptr %acc_d, ptr %acc_t) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv = icmp eq i32 %kind, 4
  br i1 %is_nv, label %fast_nvdb, label %fallback
fast_nvdb:
  %rnv = call %struct.MediumProps @sample_nvdb_impl(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams, ptr %acc_d, ptr %acc_t)
  ret %struct.MediumProps %rnv
fallback:
  %rfb = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams)
  ret %struct.MediumProps %rfb
}

define dso_local %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams) nounwind {
entry:
  %slot_sa = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %space_sa = call ptr @pbrt_rgb_source_space(ptr %slot_sa)
  %slot_ss = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %space_ss = call ptr @pbrt_rgb_source_space(ptr %slot_ss)
  %slot_le = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 2
  %space_le = call ptr @pbrt_rgb_source_space(ptr %slot_le)
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv_fast = icmp eq i32 %kind, 4
  br i1 %is_nv_fast, label %do_nvdb, label %non_nvdb

do_nvdb:
  %rnv = call %struct.MediumProps @sample_nvdb_impl(ptr %med, %struct.Vec3f %p_w, <4 x float> %lams, ptr null, ptr null)
  ret %struct.MediumProps %rnv

non_nvdb:
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8

  %sa_rgb = load %struct.Vec3f, ptr %f3, align 4
  %ss_rgb = load %struct.Vec3f, ptr %f4, align 4
  %le_rgb = load %struct.Vec3f, ptr %f5, align 4
  %sscale = load float, ptr %f6, align 4
  %lscale = load float, ptr %f7, align 4
  %g = load float, ptr %f8, align 4

  switch i32 %kind, label %do_homo [
    i32 0, label %do_homo
    i32 1, label %do_ug
    i32 2, label %do_rg
    i32 3, label %do_cloud
  ]

do_homo:
  %vs_h = call <4 x float> @splat4(float %sscale)
  %bp_h = call ptr @med_get_baked(ptr %med, i32 0)
  %hb_h = icmp ne ptr %bp_h, null
  br i1 %hb_h, label %homo_baked, label %homo_dyn
homo_baked:
  %bh2 = getelementptr %struct.MedBaked, ptr %bp_h, i64 0, i32 2
  %bh3 = getelementptr %struct.MedBaked, ptr %bp_h, i64 0, i32 3
  %ph_sa = load <4 x float>, ptr %bh2, align 16
  %ph_ss = load <4 x float>, ptr %bh3, align 16
  %sa_hb = call <4 x float> @medium_dense_poly(<4 x float> %ph_sa, <4 x float> %lams)
  %ss_hb = call <4 x float> @medium_dense_poly(<4 x float> %ph_ss, <4 x float> %lams)
  br label %homo_got
homo_dyn:
  %sa_hd = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb, <4 x float> %lams)
  %ss_hd = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb, <4 x float> %lams)
  br label %homo_got
homo_got:
  %sa_h0 = phi <4 x float> [ %sa_hb, %homo_baked ], [ %sa_hd, %homo_dyn ]
  %ss_h0 = phi <4 x float> [ %ss_hb, %homo_baked ], [ %ss_hd, %homo_dyn ]
  %sa_h = fmul <4 x float> %sa_h0, %vs_h
  %ss_h = fmul <4 x float> %ss_h0, %vs_h
  %f21h = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %em_h = load i32, ptr %f21h, align 4
  %is_em_h = icmp ne i32 %em_h, 0
  br i1 %is_em_h, label %homo_le, label %homo_fin
homo_le:
  br i1 %hb_h, label %homo_le_b, label %homo_le_d
homo_le_b:
  %bh4 = getelementptr %struct.MedBaked, ptr %bp_h, i64 0, i32 4
  %ph_le = load <4 x float>, ptr %bh4, align 16
  %le_hb0_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %le_hb0 = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %space_le, <4 x float> %ph_le, <4 x float> %le_hb0_nm)
  br label %homo_le_sc
homo_le_d:
  %le_hd0_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %le_hd0 = call <4 x float> @pbrt_illuminant_in_space(ptr %space_le, %struct.Vec3f %le_rgb, <4 x float> %le_hd0_nm)
  br label %homo_le_sc
homo_le_sc:
  %le_h0 = phi <4 x float> [ %le_hb0, %homo_le_b ], [ %le_hd0, %homo_le_d ]
  %vl_h = call <4 x float> @splat4(float %lscale)
  %le_hv = fmul <4 x float> %le_h0, %vl_h
  br label %homo_fin
homo_fin:
  %le_h = phi <4 x float> [ zeroinitializer, %homo_got ], [ %le_hv, %homo_le_sc ]
  %rh0 = insertvalue %struct.MediumProps poison, <4 x float> %sa_h, 0
  %rh1 = insertvalue %struct.MediumProps %rh0, <4 x float> %ss_h, 1
  %rh2 = insertvalue %struct.MediumProps %rh1, <4 x float> %le_h, 2
  %rh3 = insertvalue %struct.MediumProps %rh2, float %g, 3
  ret %struct.MediumProps %rh3

do_ug:
  %bnd_u = load %struct.Bounds3f, ptr %f2, align 4
  %pm_u = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %po_u = call %struct.Vec3f @bounds_offset(%struct.Bounds3f %bnd_u, %struct.Vec3f %pm_u)
  %nxp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %nyp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %nzp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %dp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %tp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %lp_u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 16
  %nx_u = load i32, ptr %nxp_u, align 4
  %ny_u = load i32, ptr %nyp_u, align 4
  %nz_u = load i32, ptr %nzp_u, align 4
  %dptr_u = load ptr, ptr %dp_u, align 8
  %tptr_u = load ptr, ptr %tp_u, align 8
  %lptr_u = load ptr, ptr %lp_u, align 8
  %dens = call float @grid_f32_lookup(ptr %dptr_u, i32 %nx_u, i32 %ny_u, i32 %nz_u, %struct.Vec3f %po_u)
  %d_sc = fmul float %dens, %sscale
  %bp_u = call ptr @med_get_baked(ptr %med, i32 1)
  %hb_u = icmp ne ptr %bp_u, null
  %d_pos = fcmp ogt float %d_sc, 0.0
  br i1 %d_pos, label %ug_eval_s, label %ug_got_s
ug_eval_s:
  %vd_sc = call <4 x float> @splat4(float %d_sc)
  br i1 %hb_u, label %ug_s_baked, label %ug_s_dyn
ug_s_baked:
  %bu2 = getelementptr %struct.MedBaked, ptr %bp_u, i64 0, i32 2
  %bu3 = getelementptr %struct.MedBaked, ptr %bp_u, i64 0, i32 3
  %pu_sa = load <4 x float>, ptr %bu2, align 16
  %pu_ss = load <4 x float>, ptr %bu3, align 16
  %sa_ub = call <4 x float> @medium_dense_poly(<4 x float> %pu_sa, <4 x float> %lams)
  %ss_ub = call <4 x float> @medium_dense_poly(<4 x float> %pu_ss, <4 x float> %lams)
  %sa_ubs = fmul <4 x float> %sa_ub, %vd_sc
  %ss_ubs = fmul <4 x float> %ss_ub, %vd_sc
  br label %ug_got_s
ug_s_dyn:
  %sa_u0 = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb, <4 x float> %lams)
  %ss_u0 = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb, <4 x float> %lams)
  %sa_uds = fmul <4 x float> %sa_u0, %vd_sc
  %ss_uds = fmul <4 x float> %ss_u0, %vd_sc
  br label %ug_got_s
ug_got_s:
  %sa_u = phi <4 x float> [ zeroinitializer, %do_ug ], [ %sa_ubs, %ug_s_baked ], [ %sa_uds, %ug_s_dyn ]
  %ss_u = phi <4 x float> [ zeroinitializer, %do_ug ], [ %ss_ubs, %ug_s_baked ], [ %ss_uds, %ug_s_dyn ]

  %f21u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %em_u = load i32, ptr %f21u, align 4
  %is_em_u = icmp ne i32 %em_u, 0
  br i1 %is_em_u, label %ug_em, label %ug_fin
ug_em:
  %has_lg = icmp ne ptr %lptr_u, null
  br i1 %has_lg, label %ug_lsc_g, label %ug_lsc_c
ug_lsc_g:
  %lsc_gv = call float @grid_f32_lookup(ptr %lptr_u, i32 %nx_u, i32 %ny_u, i32 %nz_u, %struct.Vec3f %po_u)
  br label %ug_lsc_ok
ug_lsc_c:
  ; Match pbrt-v4 GridMedium default SampledGrid<Float>({LeNorm}, 1, 1, 1).Lookup(p)
  %ux_c = extractvalue %struct.Vec3f %po_u, 0
  %uy_c = extractvalue %struct.Vec3f %po_u, 1
  %uz_c = extractvalue %struct.Vec3f %po_u, 2
  %dx_c0 = fsub float %ux_c, 0.5
  %dy_c0 = fsub float %uy_c, 0.5
  %dz_c0 = fsub float %uz_c, 0.5
  %ax_c = call float @llvm.fabs.f32(float %dx_c0)
  %ay_c = call float @llvm.fabs.f32(float %dy_c0)
  %az_c = call float @llvm.fabs.f32(float %dz_c0)
  %wx_c0 = fsub float 1.0, %ax_c
  %wy_c0 = fsub float 1.0, %ay_c
  %wz_c0 = fsub float 1.0, %az_c
  %wx_c = call float @llvm.maxnum.f32(float 0.0, float %wx_c0)
  %wy_c = call float @llvm.maxnum.f32(float 0.0, float %wy_c0)
  %wz_c = call float @llvm.maxnum.f32(float 0.0, float %wz_c0)
  %wxy_c = fmul float %wx_c, %wy_c
  %wxyz_c = fmul float %wxy_c, %wz_c
  %lsc_cv = fmul float %lscale, %wxyz_c
  br label %ug_lsc_ok
ug_lsc_ok:
  %lsc_v = phi float [ %lsc_gv, %ug_lsc_g ], [ %lsc_cv, %ug_lsc_c ]
  %lsc_pos = fcmp ogt float %lsc_v, 0.0
  br i1 %lsc_pos, label %ug_chk_t, label %ug_fin
ug_chk_t:
  %has_t = icmp ne ptr %tptr_u, null
  br i1 %has_t, label %ug_temp, label %ug_le_spec
ug_temp:
  %t_raw = call float @grid_f32_lookup(ptr %tptr_u, i32 %nx_u, i32 %ny_u, i32 %nz_u, %struct.Vec3f %po_u)
  %f9u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 9
  %f10u = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 10
  %toff = load float, ptr %f9u, align 4
  %tsc = load float, ptr %f10u, align 4
  %t0 = fsub float %t_raw, %toff
  %temp = fmul float %t0, %tsc
  %hot = fcmp ogt float %temp, 100.0
  br i1 %hot, label %ug_bb, label %ug_fin
ug_bb:
  %bb = call <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float %temp)
  %vlsc_b = call <4 x float> @splat4(float %lsc_v)
  %le_bb = fmul <4 x float> %bb, %vlsc_b
  br label %ug_fin
ug_le_spec:
  br i1 %hb_u, label %ug_le_b, label %ug_le_d
ug_le_b:
  %bu4 = getelementptr %struct.MedBaked, ptr %bp_u, i64 0, i32 4
  %pu_le = load <4 x float>, ptr %bu4, align 16
  %les_b_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %les_b = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %space_le, <4 x float> %pu_le, <4 x float> %les_b_nm)
  br label %ug_le_sc
ug_le_d:
  %les_d_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %les_d = call <4 x float> @pbrt_illuminant_in_space(ptr %space_le, %struct.Vec3f %le_rgb, <4 x float> %les_d_nm)
  br label %ug_le_sc
ug_le_sc:
  %les0 = phi <4 x float> [ %les_b, %ug_le_b ], [ %les_d, %ug_le_d ]
  %vlsc_s = call <4 x float> @splat4(float %lsc_v)
  %le_sp = fmul <4 x float> %les0, %vlsc_s
  br label %ug_fin
ug_fin:
  %le_u = phi <4 x float> [ zeroinitializer, %ug_got_s ], [ zeroinitializer, %ug_lsc_ok ], [ zeroinitializer, %ug_temp ], [ %le_bb, %ug_bb ], [ %le_sp, %ug_le_sc ]
  %ru0 = insertvalue %struct.MediumProps poison, <4 x float> %sa_u, 0
  %ru1 = insertvalue %struct.MediumProps %ru0, <4 x float> %ss_u, 1
  %ru2 = insertvalue %struct.MediumProps %ru1, <4 x float> %le_u, 2
  %ru3 = insertvalue %struct.MediumProps %ru2, float %g, 3
  ret %struct.MediumProps %ru3

do_rg:
  %bnd_r = load %struct.Bounds3f, ptr %f2, align 4
  %pm_r = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %po_r = call %struct.Vec3f @bounds_offset(%struct.Bounds3f %bnd_r, %struct.Vec3f %pm_r)
  %nxp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %nyp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %nzp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %sap_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 17
  %ssp_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 18
  %lep_r = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 19
  %nx_r = load i32, ptr %nxp_r, align 4
  %ny_r = load i32, ptr %nyp_r, align 4
  %nz_r = load i32, ptr %nzp_r, align 4
  %sa_gp = load ptr, ptr %sap_r, align 8
  %ss_gp = load ptr, ptr %ssp_r, align 8
  %le_gp = load ptr, ptr %lep_r, align 8
  %vs_r = call <4 x float> @splat4(float %sscale)
  %one4_r = call <4 x float> @splat4(float 1.0)
  %bp_r = call ptr @med_get_baked(ptr %med, i32 2)
  %hb_r = icmp ne ptr %bp_r, null

  %has_sag = icmp ne ptr %sa_gp, null
  br i1 %has_sag, label %rg_do_sa, label %rg_sa_1
rg_do_sa:
  br i1 %hb_r, label %rg_sa_chk_b, label %rg_sa_dyn
rg_sa_chk_b:
  %br5 = getelementptr %struct.MedBaked, ptr %bp_r, i64 0, i32 5
  %bsa_p = load ptr, ptr %br5, align 8
  %has_bsa = icmp ne ptr %bsa_p, null
  br i1 %has_bsa, label %rg_sa_baked, label %rg_sa_dyn
rg_sa_baked:
  %sa_gvb = call <4 x float> @grid_poly4_lookup_spec4(ptr %space_sa, ptr %bsa_p, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_chk_ss
rg_sa_dyn:
  %sa_gv = call <4 x float> @grid_rgb_lookup_spec4(ptr %space_sa, ptr %sa_gp, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_chk_ss
rg_sa_1:
  br label %rg_chk_ss
rg_chk_ss:
  %sa_r0 = phi <4 x float> [ %sa_gvb, %rg_sa_baked ], [ %sa_gv, %rg_sa_dyn ], [ %one4_r, %rg_sa_1 ]
  %sa_r = fmul <4 x float> %sa_r0, %vs_r
  %has_ssg = icmp ne ptr %ss_gp, null
  br i1 %has_ssg, label %rg_do_ss, label %rg_ss_1
rg_do_ss:
  br i1 %hb_r, label %rg_ss_chk_b, label %rg_ss_dyn
rg_ss_chk_b:
  %br6 = getelementptr %struct.MedBaked, ptr %bp_r, i64 0, i32 6
  %bss_p = load ptr, ptr %br6, align 8
  %has_bss = icmp ne ptr %bss_p, null
  br i1 %has_bss, label %rg_ss_baked, label %rg_ss_dyn
rg_ss_baked:
  %ss_gvb = call <4 x float> @grid_poly4_lookup_spec4(ptr %space_ss, ptr %bss_p, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_chk_le
rg_ss_dyn:
  %ss_gv = call <4 x float> @grid_rgb_lookup_spec4(ptr %space_ss, ptr %ss_gp, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 0)
  br label %rg_chk_le
rg_ss_1:
  br label %rg_chk_le
rg_chk_le:
  %ss_r0 = phi <4 x float> [ %ss_gvb, %rg_ss_baked ], [ %ss_gv, %rg_ss_dyn ], [ %one4_r, %rg_ss_1 ]
  %ss_r = fmul <4 x float> %ss_r0, %vs_r
  %has_leg = icmp ne ptr %le_gp, null
  %lsc_p = fcmp ogt float %lscale, 0.0
  %do_leg = and i1 %has_leg, %lsc_p
  br i1 %do_leg, label %rg_do_le, label %rg_fin
rg_do_le:
  br i1 %hb_r, label %rg_le_chk_b, label %rg_le_dyn
rg_le_chk_b:
  %br7 = getelementptr %struct.MedBaked, ptr %bp_r, i64 0, i32 7
  %ble_p = load ptr, ptr %br7, align 8
  %has_ble = icmp ne ptr %ble_p, null
  br i1 %has_ble, label %rg_le_baked, label %rg_le_dyn
rg_le_baked:
  %le_gvb = call <4 x float> @grid_poly4_lookup_spec4(ptr %space_le, ptr %ble_p, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 1)
  br label %rg_le_sc
rg_le_dyn:
  %le_gv = call <4 x float> @grid_rgb_lookup_spec4(ptr %space_le, ptr %le_gp, i32 %nx_r, i32 %ny_r, i32 %nz_r, %struct.Vec3f %po_r, <4 x float> %lams, i32 1)
  br label %rg_le_sc
rg_le_sc:
  %le_gv_sel = phi <4 x float> [ %le_gvb, %rg_le_baked ], [ %le_gv, %rg_le_dyn ]
  %vl_r = call <4 x float> @splat4(float %lscale)
  %le_rv = fmul <4 x float> %le_gv_sel, %vl_r
  br label %rg_fin
rg_fin:
  %le_r = phi <4 x float> [ zeroinitializer, %rg_chk_le ], [ %le_rv, %rg_le_sc ]
  %rr0 = insertvalue %struct.MediumProps poison, <4 x float> %sa_r, 0
  %rr1 = insertvalue %struct.MediumProps %rr0, <4 x float> %ss_r, 1
  %rr2 = insertvalue %struct.MediumProps %rr1, <4 x float> %le_r, 2
  %rr3 = insertvalue %struct.MediumProps %rr2, float %g, 3
  ret %struct.MediumProps %rr3

do_cloud:
  %pm_c = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %p_w)
  %dc = call float @cloud_eval_density(ptr %med, %struct.Vec3f %pm_c)
  %dc_sc = fmul float %dc, %sscale
  %dc_pos = fcmp ogt float %dc_sc, 0.0
  br i1 %dc_pos, label %cloud_eval, label %cloud_ret
cloud_eval:
  %vdc = call <4 x float> @splat4(float %dc_sc)
  %bp_c = call ptr @med_get_baked(ptr %med, i32 3)
  %hb_c = icmp ne ptr %bp_c, null
  br i1 %hb_c, label %cloud_baked, label %cloud_dyn
cloud_baked:
  %bc2 = getelementptr %struct.MedBaked, ptr %bp_c, i64 0, i32 2
  %bc3 = getelementptr %struct.MedBaked, ptr %bp_c, i64 0, i32 3
  %pc_sa = load <4 x float>, ptr %bc2, align 16
  %pc_ss = load <4 x float>, ptr %bc3, align 16
  %sa_cb = call <4 x float> @medium_dense_poly(<4 x float> %pc_sa, <4 x float> %lams)
  %ss_cb = call <4 x float> @medium_dense_poly(<4 x float> %pc_ss, <4 x float> %lams)
  %sa_cbs = fmul <4 x float> %sa_cb, %vdc
  %ss_cbs = fmul <4 x float> %ss_cb, %vdc
  br label %cloud_ret
cloud_dyn:
  %sa_c0 = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb, <4 x float> %lams)
  %ss_c0 = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb, <4 x float> %lams)
  %sa_cds = fmul <4 x float> %sa_c0, %vdc
  %ss_cds = fmul <4 x float> %ss_c0, %vdc
  br label %cloud_ret
cloud_ret:
  %sa_c = phi <4 x float> [ zeroinitializer, %do_cloud ], [ %sa_cbs, %cloud_baked ], [ %sa_cds, %cloud_dyn ]
  %ss_c = phi <4 x float> [ zeroinitializer, %do_cloud ], [ %ss_cbs, %cloud_baked ], [ %ss_cds, %cloud_dyn ]
  %rc0 = insertvalue %struct.MediumProps poison, <4 x float> %sa_c, 0
  %rc1 = insertvalue %struct.MediumProps %rc0, <4 x float> %ss_c, 1
  %rc2 = insertvalue %struct.MediumProps %rc1, <4 x float> zeroinitializer, 2
  %rc3 = insertvalue %struct.MediumProps %rc2, float %g, 3
  ret %struct.MediumProps %rc3
}

; Fast ray-parameter sigma_t sampler using per-ray cached spectra & index-space NanoVDB stepping.
; Eliminates per-step mat4_apply_point, world_to_index, and 2x pbrt_rgb_poly4_eval!
define dso_local <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd_unit, float %t, <4 x float> %lams, ptr %acc_d, ptr %cache) nounwind {
entry:
  %has_c = icmp ne ptr %cache, null
  br i1 %has_c, label %chk_mode, label %fallback
chk_mode:
  %cm_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 0
  %mode = load i32, ptr %cm_p, align 4
  %is_nv = icmp eq i32 %mode, 1
  br i1 %is_nv, label %nv_fast, label %fallback
nv_fast:
  %nx = extractvalue %struct.Vec3f %ro, 0
  %ny = extractvalue %struct.Vec3f %ro, 1
  %nz = extractvalue %struct.Vec3f %ro, 2
  %ndx = extractvalue %struct.Vec3f %rd_unit, 0
  %ndy = extractvalue %struct.Vec3f %rd_unit, 1
  %ndz = extractvalue %struct.Vec3f %rd_unit, 2
  %npx = call float @llvm.fmuladd.f32(float %t, float %ndx, float %nx)
  %npy = call float @llvm.fmuladd.f32(float %t, float %ndy, float %ny)
  %npz = call float @llvm.fmuladd.f32(float %t, float %ndz, float %nz)
  %np0 = insertvalue %struct.Vec3f poison, float %npx, 0
  %np1 = insertvalue %struct.Vec3f %np0, float %npy, 1
  %npt = insertvalue %struct.Vec3f %np1, float %npz, 2
  %mi_st = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1, i32 1
  %pm_st = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi_st, %struct.Vec3f %npt)
  %dg_stp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %dg_st = load ptr, ptr %dg_stp, align 8
  %idx_d = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %dg_st, %struct.Vec3f %pm_st)
  %dnv0 = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_d, %struct.Vec3f %idx_d)
  %dnv_pos = fcmp ogt float %dnv0, 0.0
  br i1 %dnv_pos, label %nv_mul, label %ret_z
nv_mul:
  %st_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 6
  %st_u = load <4 x float>, ptr %st_p, align 16
  %vd = call <4 x float> @splat4(float %dnv0)
  %res = fmul <4 x float> %st_u, %vd
  ret <4 x float> %res
ret_z:
  ret <4 x float> zeroinitializer
fallback:
  %rx = extractvalue %struct.Vec3f %ro, 0
  %ry = extractvalue %struct.Vec3f %ro, 1
  %rz = extractvalue %struct.Vec3f %ro, 2
  %ux = extractvalue %struct.Vec3f %rd_unit, 0
  %uy = extractvalue %struct.Vec3f %rd_unit, 1
  %uz = extractvalue %struct.Vec3f %rd_unit, 2
  %px = call float @llvm.fmuladd.f32(float %t, float %ux, float %rx)
  %py = call float @llvm.fmuladd.f32(float %t, float %uy, float %ry)
  %pz = call float @llvm.fmuladd.f32(float %t, float %uz, float %rz)
  %wp0 = insertvalue %struct.Vec3f poison, float %px, 0
  %wp1 = insertvalue %struct.Vec3f %wp0, float %py, 1
  %pt = insertvalue %struct.Vec3f %wp1, float %pz, 2
  %fb = call <4 x float> @pbrt_medium_sample_sigma_t_cached(ptr %med, %struct.Vec3f %pt, <4 x float> %lams, ptr %acc_d)
  ret <4 x float> %fb
}

; Fast ray-parameter full MediumProps sampler using per-ray cached spectra & index-space NanoVDB stepping.
define dso_local %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd_unit, float %t, <4 x float> %lams, ptr %acc_d, ptr %acc_t, ptr %cache) nounwind {
entry:
  %has_c = icmp ne ptr %cache, null
  br i1 %has_c, label %chk_mode, label %fallback
chk_mode:
  %cm_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 0
  %mode = load i32, ptr %cm_p, align 4
  %is_nv = icmp eq i32 %mode, 1
  br i1 %is_nv, label %nv_fast, label %fallback
nv_fast:
  %g_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 2
  %g = load float, ptr %g_p, align 4
  %ox = extractvalue %struct.Vec3f %ro, 0
  %oy = extractvalue %struct.Vec3f %ro, 1
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd_unit, 0
  %dy = extractvalue %struct.Vec3f %rd_unit, 1
  %dz = extractvalue %struct.Vec3f %rd_unit, 2
  %ix = call float @llvm.fmuladd.f32(float %t, float %dx, float %ox)
  %iy = call float @llvm.fmuladd.f32(float %t, float %dy, float %oy)
  %iz = call float @llvm.fmuladd.f32(float %t, float %dz, float %oz)
  %p0 = insertvalue %struct.Vec3f poison, float %ix, 0
  %p1 = insertvalue %struct.Vec3f %p0, float %iy, 1
  %pt_nv = insertvalue %struct.Vec3f %p1, float %iz, 2
  %mi_nv = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1, i32 1
  %pm_nv = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi_nv, %struct.Vec3f %pt_nv)
  %dg_nvp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %dg_nv = load ptr, ptr %dg_nvp, align 8
  %idx_d = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %dg_nv, %struct.Vec3f %pm_nv)
  %dnv0 = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_d, %struct.Vec3f %idx_d)
  %sa_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 4
  %ss_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 5
  %em_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 1
  %sa_u = load <4 x float>, ptr %sa_p, align 16
  %ss_u = load <4 x float>, ptr %ss_p, align 16
  %em_m = load i32, ptr %em_p, align 4
  %vd = call <4 x float> @splat4(float %dnv0)
  %sa = fmul <4 x float> %sa_u, %vd
  %ss = fmul <4 x float> %ss_u, %vd
  switch i32 %em_m, label %nv_fin [
    i32 1, label %nv_em_temp
    i32 2, label %nv_em_rgb
  ]
nv_em_temp:
  %tg_nvp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %tg_nv = load ptr, ptr %tg_nvp, align 8
  %idx_t = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %tg_nv, %struct.Vec3f %pm_nv)
  %tnv_raw = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_t, %struct.Vec3f %idx_t)
  %toff_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 12
  %tsc_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 13
  %toff = load float, ptr %toff_p, align 4
  %tsc = load float, ptr %tsc_p, align 4
  %tnv0 = fsub float %tnv_raw, %toff
  %tnv = fmul float %tnv0, %tsc
  %hot = fcmp ogt float %tnv, 100.0
  br i1 %hot, label %nv_em_bb, label %nv_fin
nv_em_bb:
  %bb = call <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float %tnv)
  %lsc_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 3
  %lsc = load float, ptr %lsc_p, align 4
  %vlsc = call <4 x float> @splat4(float %lsc)
  %le_bb = fmul <4 x float> %bb, %vlsc
  br label %nv_fin
nv_em_rgb:
  %leu_p = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 7
  %leu = load <4 x float>, ptr %leu_p, align 16
  %le_rgb = fmul <4 x float> %leu, %vd
  br label %nv_fin
nv_fin:
  %le = phi <4 x float> [ zeroinitializer, %nv_fast ], [ zeroinitializer, %nv_em_temp ], [ %le_bb, %nv_em_bb ], [ %le_rgb, %nv_em_rgb ]
  %r0 = insertvalue %struct.MediumProps poison, <4 x float> %sa, 0
  %r1 = insertvalue %struct.MediumProps %r0, <4 x float> %ss, 1
  %r2 = insertvalue %struct.MediumProps %r1, <4 x float> %le, 2
  %r3 = insertvalue %struct.MediumProps %r2, float %g, 3
  ret %struct.MediumProps %r3
fallback:
  %rx = extractvalue %struct.Vec3f %ro, 0
  %ry = extractvalue %struct.Vec3f %ro, 1
  %rz = extractvalue %struct.Vec3f %ro, 2
  %ux = extractvalue %struct.Vec3f %rd_unit, 0
  %uy = extractvalue %struct.Vec3f %rd_unit, 1
  %uz = extractvalue %struct.Vec3f %rd_unit, 2
  %px = call float @llvm.fmuladd.f32(float %t, float %ux, float %rx)
  %py = call float @llvm.fmuladd.f32(float %t, float %uy, float %ry)
  %pz = call float @llvm.fmuladd.f32(float %t, float %uz, float %rz)
  %wp0 = insertvalue %struct.Vec3f poison, float %px, 0
  %wp1 = insertvalue %struct.Vec3f %wp0, float %py, 1
  %pt = insertvalue %struct.Vec3f %wp1, float %pz, 2
  %fb = call %struct.MediumProps @pbrt_medium_sample_point_cached(ptr %med, %struct.Vec3f %pt, <4 x float> %lams, ptr %acc_d, ptr %acc_t)
  ret %struct.MediumProps %fb
}

; ============================================================================
; MajorantIterator Init & Next (Homogeneous + exact pbrt-v4 3D DDA)
; Note: caller MUST pass normalized ray direction rd and world-distance tmax!
; ============================================================================

; Exact pbrt-v4 Transform::ApplyInverse(const Ray &, Float *tMax) with Point3fi origin error.
define internal void @xf_inv_ray_tmax(ptr noalias readonly captures(none) %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias captures(none) %out_ro, ptr noalias captures(none) %out_rd, ptr noalias captures(none) %out_tmax) nounwind memory(argmem: readwrite) {
entry:
  %x = extractvalue %struct.Vec3f %ro, 0
  %y = extractvalue %struct.Vec3f %ro, 1
  %z = extractvalue %struct.Vec3f %ro, 2
  %r0p = getelementptr inbounds %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 0
  %r1p = getelementptr inbounds %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 1
  %r2p = getelementptr inbounds %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 2
  %r3p = getelementptr inbounds %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 3
  %r0 = load <4 x float>, ptr %r0p, align 16
  %r1 = load <4 x float>, ptr %r1p, align 16
  %r2 = load <4 x float>, ptr %r2p, align 16
  %r3 = load <4 x float>, ptr %r3p, align 16

  %m00 = extractelement <4 x float> %r0, i32 0
  %m01 = extractelement <4 x float> %r0, i32 1
  %m02 = extractelement <4 x float> %r0, i32 2
  %m03 = extractelement <4 x float> %r0, i32 3
  %m10 = extractelement <4 x float> %r1, i32 0
  %m11 = extractelement <4 x float> %r1, i32 1
  %m12 = extractelement <4 x float> %r1, i32 2
  %m13 = extractelement <4 x float> %r1, i32 3
  %m20 = extractelement <4 x float> %r2, i32 0
  %m21 = extractelement <4 x float> %r2, i32 1
  %m22 = extractelement <4 x float> %r2, i32 2
  %m23 = extractelement <4 x float> %r2, i32 3
  %m30 = extractelement <4 x float> %r3, i32 0
  %m31 = extractelement <4 x float> %r3, i32 1
  %m32 = extractelement <4 x float> %r3, i32 2
  %m33 = extractelement <4 x float> %r3, i32 3

  %p00 = fmul float %m00, %x
  %p01 = fmul float %m01, %y
  %p02 = fmul float %m02, %z
  %x01 = fadd float %p00, %p01
  %x23 = fadd float %p02, %m03
  %xp = fadd float %x01, %x23

  %p10 = fmul float %m10, %x
  %p11 = fmul float %m11, %y
  %p12 = fmul float %m12, %z
  %y01 = fadd float %p10, %p11
  %y23 = fadd float %p12, %m13
  %yp = fadd float %y01, %y23

  %p20 = fmul float %m20, %x
  %p21 = fmul float %m21, %y
  %p22 = fmul float %m22, %z
  %z01 = fadd float %p20, %p21
  %z23 = fadd float %p22, %m23
  %zp = fadd float %z01, %z23

  %p30 = fmul float %m30, %x
  %p31 = fmul float %m31, %y
  %p32 = fmul float %m32, %z
  %w01 = fadd float %p30, %p31
  %w23 = fadd float %p32, %m33
  %wp = fadd float %w01, %w23

  ; Exact Point3fi error: gamma(3) * (|mInv[i][0]*x| + |mInv[i][1]*y| + |mInv[i][2]*z| + |mInv[i][3]|)
  %a00 = call float @llvm.fabs.f32(float %p00)
  %a01 = call float @llvm.fabs.f32(float %p01)
  %a02 = call float @llvm.fabs.f32(float %p02)
  %a03 = call float @llvm.fabs.f32(float %m03)
  %s00 = fadd float %a00, %a01
  %s01 = fadd float %s00, %a02
  %s0 = fadd float %s01, %a03
  %ex = fmul float 0x3E88000040000000, %s0

  %a10 = call float @llvm.fabs.f32(float %p10)
  %a11 = call float @llvm.fabs.f32(float %p11)
  %a12 = call float @llvm.fabs.f32(float %p12)
  %a13 = call float @llvm.fabs.f32(float %m13)
  %s10 = fadd float %a10, %a11
  %s11 = fadd float %s10, %a12
  %s1 = fadd float %s11, %a13
  %ey = fmul float 0x3E88000040000000, %s1

  %a20 = call float @llvm.fabs.f32(float %p20)
  %a21 = call float @llvm.fabs.f32(float %p21)
  %a22 = call float @llvm.fabs.f32(float %p22)
  %a23 = call float @llvm.fabs.f32(float %m23)
  %s20 = fadd float %a20, %a21
  %s21 = fadd float %s20, %a22
  %s2 = fadd float %s21, %a23
  %ez = fmul float 0x3E88000040000000, %s2

  %ex0 = fcmp oeq float %ex, 0.0
  %lx_s = fsub float %xp, %ex
  %hx_a = fadd float %xp, %ex
  %lx_d = call float @lml_next_float_down(float %lx_s)
  %hx_u = call float @lml_next_float_up(float %hx_a)
  %lx0 = select i1 %ex0, float %xp, float %lx_d
  %hx0 = select i1 %ex0, float %xp, float %hx_u

  %ey0 = fcmp oeq float %ey, 0.0
  %ly_s = fsub float %yp, %ey
  %hy_a = fadd float %yp, %ey
  %ly_d = call float @lml_next_float_down(float %ly_s)
  %hy_u = call float @lml_next_float_up(float %hy_a)
  %ly0 = select i1 %ey0, float %yp, float %ly_d
  %hy0 = select i1 %ey0, float %yp, float %hy_u

  %ez0 = fcmp oeq float %ez, 0.0
  %lz_s = fsub float %zp, %ez
  %hz_a = fadd float %zp, %ez
  %lz_d = call float @lml_next_float_down(float %lz_s)
  %hz_u = call float @lml_next_float_up(float %hz_a)
  %lz0 = select i1 %ez0, float %zp, float %lz_d
  %hz0 = select i1 %ez0, float %zp, float %hz_u

  %wp_is1 = fcmp oeq float %wp, 1.0
  br i1 %wp_is1, label %after_w, label %div_w

div_w:
  %xa0 = fdiv float %lx0, %wp
  %xa1 = fdiv float %hx0, %wp
  %xlt = fcmp olt float %xa0, %xa1
  %xmn = select i1 %xlt, float %xa0, float %xa1
  %xmx = select i1 %xlt, float %xa1, float %xa0
  %lx_w = call float @lml_next_float_down(float %xmn)
  %hx_w = call float @lml_next_float_up(float %xmx)

  %ya0 = fdiv float %ly0, %wp
  %ya1 = fdiv float %hy0, %wp
  %ylt = fcmp olt float %ya0, %ya1
  %ymn = select i1 %ylt, float %ya0, float %ya1
  %ymx = select i1 %ylt, float %ya1, float %ya0
  %ly_w = call float @lml_next_float_down(float %ymn)
  %hy_w = call float @lml_next_float_up(float %ymx)

  %za0 = fdiv float %lz0, %wp
  %za1 = fdiv float %hz0, %wp
  %zlt = fcmp olt float %za0, %za1
  %zmn = select i1 %zlt, float %za0, float %za1
  %zmx = select i1 %zlt, float %za1, float %za0
  %lz_w = call float @lml_next_float_down(float %zmn)
  %hz_w = call float @lml_next_float_up(float %zmx)
  br label %after_w

after_w:
  %lx1 = phi float [ %lx0, %entry ], [ %lx_w, %div_w ]
  %hx1 = phi float [ %hx0, %entry ], [ %hx_w, %div_w ]
  %ly1 = phi float [ %ly0, %entry ], [ %ly_w, %div_w ]
  %hy1 = phi float [ %hy0, %entry ], [ %hy_w, %div_w ]
  %lz1 = phi float [ %lz0, %entry ], [ %lz_w, %div_w ]
  %hz1 = phi float [ %hz0, %entry ], [ %hz_w, %div_w ]

  ; Match CPU v4 y-first FMA order for ApplyInverse(Vector3f), LengthSquared, and Dot
  %rx_d = extractvalue %struct.Vec3f %rd, 0
  %ry_d = extractvalue %struct.Vec3f %rd, 1
  %rz_d = extractvalue %struct.Vec3f %rd, 2
  %dx_y = fmul float %m01, %ry_d
  %dx_xy = call float @llvm.fmuladd.f32(float %m00, float %rx_d, float %dx_y)
  %dx = call float @llvm.fmuladd.f32(float %m02, float %rz_d, float %dx_xy)
  %dy_y = fmul float %m11, %ry_d
  %dy_xy = call float @llvm.fmuladd.f32(float %m10, float %rx_d, float %dy_y)
  %dy = call float @llvm.fmuladd.f32(float %m12, float %rz_d, float %dy_xy)
  %dz_y = fmul float %m21, %ry_d
  %dz_xy = call float @llvm.fmuladd.f32(float %m20, float %rx_d, float %dz_y)
  %dz = call float @llvm.fmuladd.f32(float %m22, float %rz_d, float %dz_xy)
  %rd_m = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dz)
  %dy2 = fmul float %dy, %dy
  %l01 = call float @llvm.fmuladd.f32(float %dx, float %dx, float %dy2)
  %l2 = call float @llvm.fmuladd.f32(float %dz, float %dz, float %l01)
  %l2_pos = fcmp ogt float %l2, 0.0
  br i1 %l2_pos, label %offset_o, label %done

offset_o:
  %wx = fsub float %hx1, %lx1
  %wy = fsub float %hy1, %ly1
  %wz = fsub float %hz1, %lz1
  %oxe = fmul float %wx, 0.5
  %oye = fmul float %wy, 0.5
  %oze = fmul float %wz, 0.5
  %adx = call float @llvm.fabs.f32(float %dx)
  %ady = call float @llvm.fabs.f32(float %dy)
  %adz = call float @llvm.fabs.f32(float %dz)
  %t1 = fmul float %ady, %oye
  %t01 = call float @llvm.fmuladd.f32(float %adx, float %oxe, float %t1)
  %num = call float @llvm.fmuladd.f32(float %adz, float %oze, float %t01)
  %dt = fdiv float %num, %l2

  %ddx = fmul float %dx, %dt
  %ddy = fmul float %dy, %dt
  %ddz = fmul float %dz, %dt
  %lx_p = fadd float %lx1, %ddx
  %hx_p = fadd float %hx1, %ddx
  %ly_p = fadd float %ly1, %ddy
  %hy_p = fadd float %hy1, %ddy
  %lz_p = fadd float %lz1, %ddz
  %hz_p = fadd float %hz1, %ddz
  %lx2 = call float @lml_next_float_down(float %lx_p)
  %hx2 = call float @lml_next_float_up(float %hx_p)
  %ly2 = call float @lml_next_float_down(float %ly_p)
  %hy2 = call float @lml_next_float_up(float %hy_p)
  %lz2 = call float @lml_next_float_down(float %lz_p)
  %hz2 = call float @lml_next_float_up(float %hz_p)
  %tm_new = fsub float %tmax, %dt
  br label %done

done:
  %lx_f = phi float [ %lx1, %after_w ], [ %lx2, %offset_o ]
  %hx_f = phi float [ %hx1, %after_w ], [ %hx2, %offset_o ]
  %ly_f = phi float [ %ly1, %after_w ], [ %ly2, %offset_o ]
  %hy_f = phi float [ %hy1, %after_w ], [ %hy2, %offset_o ]
  %lz_f = phi float [ %lz1, %after_w ], [ %lz2, %offset_o ]
  %hz_f = phi float [ %hz1, %after_w ], [ %hz2, %offset_o ]
  %tm_f = phi float [ %tmax, %after_w ], [ %tm_new, %offset_o ]

  %sx = fadd float %lx_f, %hx_f
  %sy = fadd float %ly_f, %hy_f
  %sz = fadd float %lz_f, %hz_f
  %ox = fmul float %sx, 0.5
  %oy = fmul float %sy, 0.5
  %oz = fmul float %sz, 0.5
  %ro_m = call %struct.Vec3f @pbrt_vec3_make(float %ox, float %oy, float %oz)
  store %struct.Vec3f %ro_m, ptr %out_ro, align 4
  store %struct.Vec3f %rd_m, ptr %out_rd, align 4
  store float %tm_f, ptr %out_tmax, align 4
  ret void
}

define internal void @medium_iter_init_impl(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, <4 x float> %lams, ptr %iter, ptr %cache, i32 %need_em) nounwind alwaysinline {
entry:
  %t0_a = alloca float, align 4
  %t1_a = alloca float, align 4
  %ro_m_a = alloca %struct.Vec3f, align 4
  %rd_m_a = alloca %struct.Vec3f, align 4
  %tmax_m_a = alloca float, align 4

  %has_cache = icmp ne ptr %cache, null
  br i1 %has_cache, label %init_cache0, label %load_med
init_cache0:
  %c_m0 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 0
  store i32 0, ptr %c_m0, align 4
  br label %load_med

load_med:
  %slot_sa = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %space_sa = call ptr @pbrt_rgb_source_space(ptr %slot_sa)
  %slot_ss = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %space_ss = call ptr @pbrt_rgb_source_space(ptr %slot_ss)
  %slot_le = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 2
  %space_le = call ptr @pbrt_rgb_source_space(ptr %slot_le)
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20

  %kind = load i32, ptr %f0, align 4
  %sscale = load float, ptr %f6, align 4

  %i0 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 0
  %i1 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 1
  %i2 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 2
  %i3 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 3
  %i4 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 4
  %i5 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 5

  %is_homo = icmp eq i32 %kind, 0
  br i1 %is_homo, label %init_homo, label %chk_bounds

init_homo:
  %bp_ih = call ptr @med_get_baked(ptr %med, i32 0)
  %hb_ih = icmp ne ptr %bp_ih, null
  br i1 %hb_ih, label %ih_baked, label %ih_dyn
ih_baked:
  %bih2 = getelementptr %struct.MedBaked, ptr %bp_ih, i64 0, i32 2
  %bih3 = getelementptr %struct.MedBaked, ptr %bp_ih, i64 0, i32 3
  %pih_sa = load <4 x float>, ptr %bih2, align 16
  %pih_ss = load <4 x float>, ptr %bih3, align 16
  %sa_ihb = call <4 x float> @medium_dense_poly(<4 x float> %pih_sa, <4 x float> %lams)
  %ss_ihb = call <4 x float> @medium_dense_poly(<4 x float> %pih_ss, <4 x float> %lams)
  br label %ih_got
ih_dyn:
  %sa_rgb_h = load %struct.Vec3f, ptr %f3, align 4
  %ss_rgb_h = load %struct.Vec3f, ptr %f4, align 4
  %sa_ihd = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_h, <4 x float> %lams)
  %ss_ihd = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_h, <4 x float> %lams)
  br label %ih_got
ih_got:
  %sa_h = phi <4 x float> [ %sa_ihb, %ih_baked ], [ %sa_ihd, %ih_dyn ]
  %ss_h = phi <4 x float> [ %ss_ihb, %ih_baked ], [ %ss_ihd, %ih_dyn ]
  %st_h0 = fadd <4 x float> %sa_h, %ss_h
  %vs_h = call <4 x float> @splat4(float %sscale)
  %st_h = fmul <4 x float> %st_h0, %vs_h
  store i32 0, ptr %i0, align 4
  store i32 0, ptr %i1, align 4
  store float 0.0, ptr %i2, align 4
  store float %tmax, ptr %i3, align 4
  store <4 x float> %st_h, ptr %i4, align 16
  store ptr null, ptr %i5, align 8
  ret void

chk_bounds:
  %bnd = load %struct.Bounds3f, ptr %f2, align 4
  call void @xf_inv_ray_tmax(ptr %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %ro_m_a, ptr %rd_m_a, ptr %tmax_m_a)
  %ro_m = load %struct.Vec3f, ptr %ro_m_a, align 4
  %rd_m = load %struct.Vec3f, ptr %rd_m_a, align 4
  %tmax_m = load float, ptr %tmax_m_a, align 4
  %hit = call i32 @bounds_intersect_t(%struct.Bounds3f %bnd, %struct.Vec3f %ro_m, %struct.Vec3f %rd_m, float %tmax_m, ptr %t0_a, ptr %t1_a)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %hit_bnd, label %set_empty

set_empty:
  store i32 0, ptr %i0, align 4
  store i32 1, ptr %i1, align 4 ; already finished
  store float 0.0, ptr %i2, align 4
  store float 0.0, ptr %i3, align 4
  ret void

hit_bnd:
  %t0 = load float, ptr %t0_a, align 4
  %t1 = load float, ptr %t1_a, align 4
  %is_cloud = icmp eq i32 %kind, 3
  br i1 %is_cloud, label %init_cloud, label %init_dda

init_cloud:
  %bp_ic = call ptr @med_get_baked(ptr %med, i32 3)
  %hb_ic = icmp ne ptr %bp_ic, null
  br i1 %hb_ic, label %ic_baked, label %ic_dyn
ic_baked:
  %bic2 = getelementptr %struct.MedBaked, ptr %bp_ic, i64 0, i32 2
  %bic3 = getelementptr %struct.MedBaked, ptr %bp_ic, i64 0, i32 3
  %pic_sa = load <4 x float>, ptr %bic2, align 16
  %pic_ss = load <4 x float>, ptr %bic3, align 16
  %sa_icb = call <4 x float> @medium_dense_poly(<4 x float> %pic_sa, <4 x float> %lams)
  %ss_icb = call <4 x float> @medium_dense_poly(<4 x float> %pic_ss, <4 x float> %lams)
  br label %ic_got
ic_dyn:
  %sa_rgb_c = load %struct.Vec3f, ptr %f3, align 4
  %ss_rgb_c = load %struct.Vec3f, ptr %f4, align 4
  %sa_icd = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_c, <4 x float> %lams)
  %ss_icd = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_c, <4 x float> %lams)
  br label %ic_got
ic_got:
  %sa_c = phi <4 x float> [ %sa_icb, %ic_baked ], [ %sa_icd, %ic_dyn ]
  %ss_c = phi <4 x float> [ %ss_icb, %ic_baked ], [ %ss_icd, %ic_dyn ]
  %st_c0 = fadd <4 x float> %sa_c, %ss_c
  %vs_c = call <4 x float> @splat4(float %sscale)
  %st_c = fmul <4 x float> %st_c0, %vs_c
  store i32 0, ptr %i0, align 4
  store i32 0, ptr %i1, align 4
  store float %t0, ptr %i2, align 4
  store float %t1, ptr %i3, align 4
  store <4 x float> %st_c, ptr %i4, align 16
  store ptr null, ptr %i5, align 8
  ret void

init_dda:
  %grid = load ptr, ptr %f20, align 8
  %grid_null = icmp eq ptr %grid, null
  br i1 %grid_null, label %set_empty, label %chk_dda_kind

chk_dda_kind:
  %is_ug = icmp eq i32 %kind, 1
  %is_nv_i = icmp eq i32 %kind, 4
  %use_ug_st = or i1 %is_ug, %is_nv_i
  br i1 %use_ug_st, label %st_ug, label %st_rg
st_ug:
  %bp_iu = call ptr @med_get_baked(ptr %med, i32 %kind)
  %hb_iu = icmp ne ptr %bp_iu, null
  br i1 %hb_iu, label %iu_baked, label %iu_dyn
iu_baked:
  %biu2 = getelementptr %struct.MedBaked, ptr %bp_iu, i64 0, i32 2
  %biu3 = getelementptr %struct.MedBaked, ptr %bp_iu, i64 0, i32 3
  %piu_sa = load <4 x float>, ptr %biu2, align 16
  %piu_ss = load <4 x float>, ptr %biu3, align 16
  %sa_iub = call <4 x float> @medium_dense_poly(<4 x float> %piu_sa, <4 x float> %lams)
  %ss_iub = call <4 x float> @medium_dense_poly(<4 x float> %piu_ss, <4 x float> %lams)
  br label %iu_got
iu_dyn:
  %sa_rgb_u = load %struct.Vec3f, ptr %f3, align 4
  %ss_rgb_u = load %struct.Vec3f, ptr %f4, align 4
  %sa_iud = call <4 x float> @medium_dense_rgb(ptr %space_sa, %struct.Vec3f %sa_rgb_u, <4 x float> %lams)
  %ss_iud = call <4 x float> @medium_dense_rgb(ptr %space_ss, %struct.Vec3f %ss_rgb_u, <4 x float> %lams)
  br label %iu_got
iu_got:
  %sa_u = phi <4 x float> [ %sa_iub, %iu_baked ], [ %sa_iud, %iu_dyn ]
  %ss_u = phi <4 x float> [ %ss_iub, %iu_baked ], [ %ss_iud, %iu_dyn ]
  %vs_u = call <4 x float> @splat4(float %sscale)
  %sa_us = fmul <4 x float> %sa_u, %vs_u
  %ss_us = fmul <4 x float> %ss_u, %vs_u
  %st_u = fadd <4 x float> %sa_us, %ss_us
  br label %setup_dda
st_rg:
  %st_r = call <4 x float> @splat4(float 1.0)
  br label %setup_dda

setup_dda:
  %st_dda = phi <4 x float> [ %st_u, %iu_got ], [ %st_r, %st_rg ]
  %sa_dda = phi <4 x float> [ %sa_us, %iu_got ], [ zeroinitializer, %st_rg ]
  %ss_dda = phi <4 x float> [ %ss_us, %iu_got ], [ zeroinitializer, %st_rg ]
  %bp_dda = phi ptr [ %bp_iu, %iu_got ], [ null, %st_rg ]
  ; Transform ray to unit [0, 1]^3 grid coordinates
  %bp0 = extractvalue %struct.Bounds3f %bnd, 0
  %bp1 = extractvalue %struct.Bounds3f %bnd, 1
  %diag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %bp1, %struct.Vec3f %bp0)
  %dgx = extractvalue %struct.Vec3f %diag, 0
  %dgy = extractvalue %struct.Vec3f %diag, 1
  %dgz = extractvalue %struct.Vec3f %diag, 2
  %bad_dg0 = fcmp ule float %dgx, 0.0
  %bad_dg1 = fcmp ule float %dgy, 0.0
  %bad_dg2 = fcmp ule float %dgz, 0.0
  %bad_dg01 = or i1 %bad_dg0, %bad_dg1
  %bad_dg = or i1 %bad_dg01, %bad_dg2
  br i1 %bad_dg, label %set_empty, label %setup_dda_ok

setup_dda_ok:
  %dda_mode = select i1 %is_nv_i, i32 2, i32 1
  %res_f = select i1 %is_nv_i, float 64.0, float 16.0
  %res_m1_f = select i1 %is_nv_i, float 63.0, float 15.0
  %inv_res_f = select i1 %is_nv_i, float 0.015625, float 0.0625
  %lim_pos = select i1 %is_nv_i, i32 64, i32 16

  store i32 %dda_mode, ptr %i0, align 4
  store i32 0, ptr %i1, align 4
  store float %t0, ptr %i2, align 4
  store float %t1, ptr %i3, align 4
  store <4 x float> %st_dda, ptr %i4, align 16
  store ptr %grid, ptr %i5, align 8

  %ox_m = extractvalue %struct.Vec3f %ro_m, 0
  %oy_m = extractvalue %struct.Vec3f %ro_m, 1
  %oz_m = extractvalue %struct.Vec3f %ro_m, 2
  %b0x = extractvalue %struct.Vec3f %bp0, 0
  %b0y = extractvalue %struct.Vec3f %bp0, 1
  %b0z = extractvalue %struct.Vec3f %bp0, 2
  %dx_m = extractvalue %struct.Vec3f %rd_m, 0
  %dy_m = extractvalue %struct.Vec3f %rd_m, 1
  %dz_m = extractvalue %struct.Vec3f %rd_m, 2
  %off0 = fsub float %ox_m, %b0x
  %off1 = fsub float %oy_m, %b0y
  %off2 = fsub float %oz_m, %b0z
  %go0 = fdiv float %off0, %dgx
  %go1 = fdiv float %off1, %dgy
  %go2 = fdiv float %off2, %dgz
  %gd0 = fdiv float %dx_m, %dgx
  %gd1 = fdiv float %dy_m, %dgy
  %gd2 = fdiv float %dz_m, %dgz
  %gi0 = call float @llvm.fmuladd.f32(float %t0, float %gd0, float %go0)
  %gi1 = call float @llvm.fmuladd.f32(float %t0, float %gd1, float %go1)
  %gi2 = call float @llvm.fmuladd.f32(float %t0, float %gd2, float %go2)

  br label %axis_loop

axis_loop:
  %ax = phi i32 [ 0, %setup_dda_ok ], [ %ax1, %axis_next ]
  %is0 = icmp eq i32 %ax, 0
  %is1 = icmp eq i32 %ax, 1
  %gi_12 = select i1 %is1, float %gi1, float %gi2
  %gi = select i1 %is0, float %gi0, float %gi_12
  %gd_12 = select i1 %is1, float %gd1, float %gd2
  %gd_raw = select i1 %is0, float %gd0, float %gd_12
  ; Canonicalize -0.0 -> +0.0 and guard gd == 0 / NaN (avoid 0/0 NaN in DDA)
  %is_z = fcmp ueq float %gd_raw, 0.0
  %gd = select i1 %is_z, float 0.0, float %gd_raw

  %gv_f = fmul float %gi, %res_f
  %gv_fl = call float @llvm.floor.f32(float %gv_f)
  %vox = call i32 @safe_fptosi_range(float %gv_fl, float 0.0, float %res_m1_f, float 0.0)
  %agd = call float @llvm.fabs.f32(float %gd)
  %agdr = fmul float %agd, %res_f
  %dt_raw = fdiv float 1.0, %agdr
  %dt = select i1 %is_z, float 0x7FF0000000000000, float %dt_raw

  %pos_d = fcmp oge float %gd, 0.0
  %voxp1 = add i32 %vox, 1
  %nv_i = select i1 %pos_d, i32 %voxp1, i32 %vox
  %nv_f = sitofp i32 %nv_i to float
  %nv_pos = fdiv float %nv_f, %res_f
  %dist_nv = fsub float %nv_pos, %gi
  %t_cross0 = fdiv float %dist_nv, %gd
  %t_cross_nz = fadd float %t0, %t_cross0
  %t_cross = select i1 %is_z, float 0x7FF0000000000000, float %t_cross_nz
  %step_v = select i1 %pos_d, i32 1, i32 -1
  %lim_v = select i1 %pos_d, i32 %lim_pos, i32 -1

  %ax64 = sext i32 %ax to i64
  %nt_p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 6, i64 %ax64
  %dt_p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 7, i64 %ax64
  %st_p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 8, i64 %ax64
  %lm_p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 9, i64 %ax64
  %vx_p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 10, i64 %ax64
  store float %t_cross, ptr %nt_p, align 4
  store float %dt, ptr %dt_p, align 4
  store i32 %step_v, ptr %st_p, align 4
  store i32 %lim_v, ptr %lm_p, align 4
  store i32 %vox, ptr %vx_p, align 4
  br label %axis_next

axis_next:
  %ax1 = add i32 %ax, 1
  %amore = icmp slt i32 %ax1, 3
  br i1 %amore, label %axis_loop, label %chk_nv_cache

chk_nv_cache:
  %ssc_pos = fcmp ogt float %sscale, 0.0
  %do_nc0 = and i1 %has_cache, %is_nv_i
  %do_nc = and i1 %do_nc0, %ssc_pos
  br i1 %do_nc, label %fill_nv_cache, label %ret_dda

fill_nv_cache:
  %f14_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %dgrid_nc = load ptr, ptr %f14_nc, align 8
  %has_dg_nc = icmp ne ptr %dgrid_nc, null
  br i1 %has_dg_nc, label %fill_nv_go, label %ret_dda

fill_nv_go:
  %f8_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %g_nc = load float, ptr %f8_nc, align 4
  %idx_dro = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %dgrid_nc, %struct.Vec3f %ro_m)
  %idx_drd = call %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr %dgrid_nc, %struct.Vec3f %rd_m)
  %nc0 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 0
  %nc1 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 1
  %nc2 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 2
  %nc4 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 4
  %nc5 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 5
  %nc6 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 6
  %nc8 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 8
  %nc9 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 9
  store i32 1, ptr %nc0, align 4
  store i32 0, ptr %nc1, align 4
  store float %g_nc, ptr %nc2, align 4
  store <4 x float> %sa_dda, ptr %nc4, align 16
  store <4 x float> %ss_dda, ptr %nc5, align 16
  store <4 x float> %st_dda, ptr %nc6, align 16
  store %struct.Vec3f %idx_dro, ptr %nc8, align 4
  store %struct.Vec3f %idx_drd, ptr %nc9, align 4

  %want_em = icmp ne i32 %need_em, 0
  br i1 %want_em, label %fill_nv_chk_em, label %ret_dda

fill_nv_chk_em:
  %f21_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %em_nc = load i32, ptr %f21_nc, align 4
  %is_em_nc = icmp ne i32 %em_nc, 0
  br i1 %is_em_nc, label %fill_nv_chk_lsc, label %ret_dda

fill_nv_chk_lsc:
  %f7_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %lsc_nc = load float, ptr %f7_nc, align 4
  %lsc_pos = fcmp ogt float %lsc_nc, 0.0
  br i1 %lsc_pos, label %fill_nv_chk_tg, label %ret_dda

fill_nv_chk_tg:
  %f15_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %tgrid_nc = load ptr, ptr %f15_nc, align 8
  %has_tg_nc = icmp ne ptr %tgrid_nc, null
  br i1 %has_tg_nc, label %fill_nv_temp, label %fill_nv_rgb

fill_nv_temp:
  %idx_tro = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %tgrid_nc, %struct.Vec3f %ro_m)
  %idx_trd = call %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr %tgrid_nc, %struct.Vec3f %rd_m)
  %f9_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 9
  %f10_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 10
  %toff_nc = load float, ptr %f9_nc, align 4
  %tsc_nc = load float, ptr %f10_nc, align 4
  %nc3 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 3
  %nc10 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 10
  %nc11 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 11
  %nc12 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 12
  %nc13 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 13
  store i32 1, ptr %nc1, align 4
  store float %lsc_nc, ptr %nc3, align 4
  store %struct.Vec3f %idx_tro, ptr %nc10, align 4
  store %struct.Vec3f %idx_trd, ptr %nc11, align 4
  store float %toff_nc, ptr %nc12, align 4
  store float %tsc_nc, ptr %nc13, align 4
  br label %ret_dda

fill_nv_rgb:
  %hb_nc = icmp ne ptr %bp_dda, null
  br i1 %hb_nc, label %fill_nv_rgb_b, label %fill_nv_rgb_d
fill_nv_rgb_b:
  %bn4_nc = getelementptr %struct.MedBaked, ptr %bp_dda, i64 0, i32 4
  %pn_le_nc = load <4 x float>, ptr %bn4_nc, align 16
  %le_nc_b_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %le_nc_b = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %space_le, <4 x float> %pn_le_nc, <4 x float> %le_nc_b_nm)
  br label %fill_nv_rgb_st
fill_nv_rgb_d:
  %f5_nc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 5
  %le_rgb_nc = load %struct.Vec3f, ptr %f5_nc, align 4
  %le_nc_d_nm = call <4 x float> @pbrt_tabulated_nm(<4 x float> %lams)
  %le_nc_d = call <4 x float> @pbrt_illuminant_in_space(ptr %space_le, %struct.Vec3f %le_rgb_nc, <4 x float> %le_nc_d_nm)
  br label %fill_nv_rgb_st
fill_nv_rgb_st:
  %le_nc0 = phi <4 x float> [ %le_nc_b, %fill_nv_rgb_b ], [ %le_nc_d, %fill_nv_rgb_d ]
  %vlsc_nc = call <4 x float> @splat4(float %lsc_nc)
  %le_u_nc = fmul <4 x float> %le_nc0, %vlsc_nc
  %nc7 = getelementptr %struct.MedRayCache, ptr %cache, i64 0, i32 7
  store i32 2, ptr %nc1, align 4
  store <4 x float> %le_u_nc, ptr %nc7, align 16
  br label %ret_dda

ret_dda:
  ret void
}

define dso_local void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, <4 x float> %lams, ptr %iter) nounwind {
entry:
  call void @medium_iter_init_impl(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, <4 x float> %lams, ptr %iter, ptr null, i32 0)
  ret void
}

define dso_local void @pbrt_medium_iter_init_cached(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, <4 x float> %lams, ptr %iter, ptr %cache, i32 %need_em) nounwind {
entry:
  call void @medium_iter_init_impl(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, <4 x float> %lams, ptr %iter, ptr %cache, i32 %need_em)
  ret void
}

define dso_local %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter) nounwind {
entry:
  %i0 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 0
  %i1 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 1
  %i2 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 2
  %i3 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 3
  %i4 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 4
  %is_dda = load i32, ptr %i0, align 4
  %dda_b = icmp ne i32 %is_dda, 0
  br i1 %dda_b, label %do_dda, label %do_homo

do_homo:
  %called = load i32, ptr %i1, align 4
  %done_h = icmp ne i32 %called, 0
  br i1 %done_h, label %ret_none, label %emit_homo
emit_homo:
  store i32 1, ptr %i1, align 4
  %ht0 = load float, ptr %i2, align 4
  %ht1 = load float, ptr %i3, align 4
  %h_bad = fcmp uge float %ht0, %ht1
  br i1 %h_bad, label %ret_none, label %emit_homo_ok
emit_homo_ok:
  %hst = load <4 x float>, ptr %i4, align 16
  %h0 = insertvalue %struct.MajorantSeg poison, float %ht0, 0
  %h1 = insertvalue %struct.MajorantSeg %h0, float %ht1, 1
  %h2 = insertvalue %struct.MajorantSeg %h1, <4 x float> %hst, 2
  %h3 = insertvalue %struct.MajorantSeg %h2, i32 1, 3
  ret %struct.MajorantSeg %h3

do_dda:
  %called_d = load i32, ptr %i1, align 4
  %exh_d = icmp ne i32 %called_d, 0
  %tmin0 = load float, ptr %i2, align 4
  %tmax = load float, ptr %i3, align 4
  %done_t = fcmp uge float %tmin0, %tmax
  %done_d = or i1 %exh_d, %done_t
  br i1 %done_d, label %ret_none, label %dda_load_state

dda_load_state:
  %i5 = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 5
  %grid = load ptr, ptr %i5, align 8
  %g_null = icmp eq ptr %grid, null
  br i1 %g_null, label %dda_exhaust, label %dda_init_regs

dda_init_regs:
  ; is_dda == 2 => 64x64x64 (shift 6, limit 64); is_dda == 1 => 16x16x16 (shift 4, limit 16)
  %is_64 = icmp eq i32 %is_dda, 2
  %res_i = select i1 %is_64, i32 64, i32 16
  %sh_i = select i1 %is_64, i32 6, i32 4

  %nt0p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 6, i64 0
  %nt1p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 6, i64 1
  %nt2p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 6, i64 2
  %dt0p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 7, i64 0
  %dt1p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 7, i64 1
  %dt2p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 7, i64 2
  %st0p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 8, i64 0
  %st1p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 8, i64 1
  %st2p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 8, i64 2
  %lm0p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 9, i64 0
  %lm1p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 9, i64 1
  %lm2p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 9, i64 2
  %vx0p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 10, i64 0
  %vx1p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 10, i64 1
  %vx2p = getelementptr %struct.MajorantIter, ptr %iter, i64 0, i32 10, i64 2

  %nt0_0 = load float, ptr %nt0p, align 4
  %nt1_0 = load float, ptr %nt1p, align 4
  %nt2_0 = load float, ptr %nt2p, align 4
  %dt0 = load float, ptr %dt0p, align 4
  %dt1 = load float, ptr %dt1p, align 4
  %dt2 = load float, ptr %dt2p, align 4
  %st0 = load i32, ptr %st0p, align 4
  %st1 = load i32, ptr %st1p, align 4
  %st2 = load i32, ptr %st2p, align 4
  %lm0 = load i32, ptr %lm0p, align 4
  %lm1 = load i32, ptr %lm1p, align 4
  %lm2 = load i32, ptr %lm2p, align 4
  %vx_0 = load i32, ptr %vx0p, align 4
  %vy_0 = load i32, ptr %vx1p, align 4
  %vz_0 = load i32, ptr %vx2p, align 4
  br label %dda_loop

dda_loop:
  %cur_tmin = phi float [ %tmin0, %dda_init_regs ], [ %tmin_n, %dda_skip_cont ]
  %vx = phi i32 [ %vx_0, %dda_init_regs ], [ %vx_n, %dda_skip_cont ]
  %vy = phi i32 [ %vy_0, %dda_init_regs ], [ %vy_n, %dda_skip_cont ]
  %vz = phi i32 [ %vz_0, %dda_init_regs ], [ %vz_n, %dda_skip_cont ]
  %nt0 = phi float [ %nt0_0, %dda_init_regs ], [ %nt0_n, %dda_skip_cont ]
  %nt1 = phi float [ %nt1_0, %dda_init_regs ], [ %nt1_n, %dda_skip_cont ]
  %nt2 = phi float [ %nt2_0, %dda_init_regs ], [ %nt2_n, %dda_skip_cont ]

  %vx_oob = icmp uge i32 %vx, %res_i
  %vy_oob = icmp uge i32 %vy, %res_i
  %vz_oob = icmp uge i32 %vz, %res_i
  %t_done = fcmp uge float %cur_tmin, %tmax
  %vo0 = or i1 %vx_oob, %vy_oob
  %vo1 = or i1 %vz_oob, %t_done
  %vo_oob = or i1 %vo0, %vo1
  br i1 %vo_oob, label %dda_exhaust, label %dda_step

dda_step:
  ; cmpToAxis: select minimum of (nt0, nt1, nt2)
  %c01 = fcmp olt float %nt0, %nt1
  %c02 = fcmp olt float %nt0, %nt2
  %c12 = fcmp olt float %nt1, %nt2
  %is_ax0 = and i1 %c01, %c02
  %not_c01 = xor i1 %c01, true
  %is_ax1 = and i1 %not_c01, %c12
  %is_ax01 = or i1 %is_ax0, %is_ax1
  %is_ax2 = xor i1 %is_ax01, true

  %nt_12 = select i1 %is_ax1, float %nt1, float %nt2
  %nt_sel = select i1 %is_ax0, float %nt0, float %nt_12
  %texit = call float @llvm.minnum.f32(float %tmax, float %nt_sel)

  ; Lookup majorant density in 16^3 or 64^3 grid
  %gidx0 = shl i32 %vz, %sh_i
  %gidx1 = add i32 %gidx0, %vy
  %gidx2 = shl i32 %gidx1, %sh_i
  %gidx = add i32 %gidx2, %vx
  %g64 = zext i32 %gidx to i64
  %gp = getelementptr float, ptr %grid, i64 %g64
  %maj_d = load float, ptr %gp, align 4

  ; Advance DDA state in registers (branchless)
  %vx_p = add i32 %vx, %st0
  %vy_p = add i32 %vy, %st1
  %vz_p = add i32 %vz, %st2
  %vx_n = select i1 %is_ax0, i32 %vx_p, i32 %vx
  %vy_n = select i1 %is_ax1, i32 %vy_p, i32 %vy
  %vz_n = select i1 %is_ax2, i32 %vz_p, i32 %vz

  %nt0_p = fadd float %nt0, %dt0
  %nt1_p = fadd float %nt1, %dt1
  %nt2_p = fadd float %nt2, %dt2
  %nt0_n = select i1 %is_ax0, float %nt0_p, float %nt0
  %nt1_n = select i1 %is_ax1, float %nt1_p, float %nt1
  %nt2_n = select i1 %is_ax2, float %nt2_p, float %nt2

  %hl0 = icmp eq i32 %vx_p, %lm0
  %hl1 = icmp eq i32 %vy_p, %lm1
  %hl2 = icmp eq i32 %vz_p, %lm2
  %hm0 = and i1 %is_ax0, %hl0
  %hm1 = and i1 %is_ax1, %hl1
  %hm2 = and i1 %is_ax2, %hl2
  %hm01 = or i1 %hm0, %hm1
  %hit_lim = or i1 %hm01, %hm2

  %past = fcmp uge float %nt_sel, %tmax
  %stop = or i1 %past, %hit_lim
  %tmin_n = select i1 %stop, float %tmax, float %texit

  ; Skip only empty (maj_d <= 0.0) cells; emit zero-length boundary segments
  ; when maj_d > 0.0 so SampleT_maj consumes the exact pbrt-v4 RNG draw.
  %has_maj = fcmp ogt float %maj_d, 0.0
  br i1 %has_maj, label %dda_emit, label %dda_skip

dda_skip:
  br i1 %stop, label %dda_exhaust, label %dda_skip_cont

dda_skip_cont:
  br label %dda_loop

dda_emit:
  store i32 %vx_n, ptr %vx0p, align 4
  store i32 %vy_n, ptr %vx1p, align 4
  store i32 %vz_n, ptr %vx2p, align 4
  store float %nt0_n, ptr %nt0p, align 4
  store float %nt1_n, ptr %nt1p, align 4
  store float %nt2_n, ptr %nt2p, align 4
  store float %tmin_n, ptr %i2, align 4
  %stop_i = zext i1 %stop to i32
  store i32 %stop_i, ptr %i1, align 4

  %vmaj = call <4 x float> @splat4(float %maj_d)
  %st_base = load <4 x float>, ptr %i4, align 16
  %sig_maj = fmul <4 x float> %st_base, %vmaj
  %s0 = insertvalue %struct.MajorantSeg poison, float %cur_tmin, 0
  %s1 = insertvalue %struct.MajorantSeg %s0, float %texit, 1
  %s2 = insertvalue %struct.MajorantSeg %s1, <4 x float> %sig_maj, 2
  %s3 = insertvalue %struct.MajorantSeg %s2, i32 1, 3
  ret %struct.MajorantSeg %s3

dda_exhaust:
  store i32 1, ptr %i1, align 4
  store float %tmax, ptr %i2, align 4
  ret %struct.MajorantSeg zeroinitializer

ret_none:
  ret %struct.MajorantSeg zeroinitializer
}

; ============================================================================
; Fused Register-Resident Achromatic NanoVDB Ratio & Delta Tracking
; Keeps 64^3 DDA state, index-space ray, and scalar transmittance/weights
; strictly in SSA registers and inlines @pbrt_nanovdb_sample_trilinear_prevalidated_f32.
; ============================================================================

declare float @pbrt_sample_exponential(float, float) nounwind memory(none)

; Bit-exact inline PCG32 step matching pbrt_rng_uniform_f32 (Zero-CRT leaf loop helper).
define internal { float, i64 } @pcg32_step_f32(i64 %old, i64 %inc) nounwind memory(none) alwaysinline {
entry:
  %mul = mul i64 %old, 6364136223846793005
  %nxt = add i64 %mul, %inc
  %s1 = lshr i64 %old, 18
  %x1 = xor i64 %s1, %old
  %s2 = lshr i64 %x1, 27
  %xsh = trunc i64 %s2 to i32
  %rot64 = lshr i64 %old, 59
  %rot = trunc i64 %rot64 to i32
  %r1 = lshr i32 %xsh, %rot
  %neg_rot = sub i32 0, %rot
  %r2_sh = and i32 %neg_rot, 31
  %r2 = shl i32 %xsh, %r2_sh
  %u = or i32 %r1, %r2
  %f = uitofp i32 %u to float
  %v = fmul float %f, 0x3DF0000000000000
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  %p0 = insertvalue { float, i64 } poison, float %res, 0
  %p1 = insertvalue { float, i64 } %p0, i64 %nxt, 1
  ret { float, i64 } %p1
}

define internal i1 @poly4_is_const_achrom(<4 x float> %p) nounwind memory(none) alwaysinline {
entry:
  %c0 = extractelement <4 x float> %p, i32 0
  %c1 = extractelement <4 x float> %p, i32 1
  %c2 = extractelement <4 x float> %p, i32 2
  %sc = extractelement <4 x float> %p, i32 3
  %z0 = fcmp oeq float %c0, 0.0
  %z1 = fcmp oeq float %c1, 0.0
  %z2 = fcmp oeq float %c2, 0.0
  %sc_ok = fcmp oge float %sc, 0.0
  %a01 = and i1 %z0, %z1
  %a2s = and i1 %z2, %sc_ok
  %ok = and i1 %a01, %a2s
  ret i1 %ok
}

; Fused achromatic NanoVDB ratio-tracking shadow transmittance.
; Uses pre-baked MedBaked constants & column-major index transform + XMM-packed DDA/index state (zero register spills!).
; Returns 1 if handled (writing *out_Tr, *out_rl, *out_ru), 0 if caller must fall back to general path.
define dso_local i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr captures(none) %med, %struct.Vec3f %ro, %struct.Vec3f %rd_unit, float %tmax, ptr noalias captures(none) %acc_d, ptr noalias captures(none) %rng, float %Tr_in, float %rl_in, float %ru_in, ptr writeonly captures(none) %out_Tr, ptr writeonly captures(none) %out_rl, ptr writeonly captures(none) %out_ru) nounwind {
entry:
  %t0_a = alloca float, align 4
  %t1_a = alloca float, align 4

  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv = icmp eq i32 %kind, 4
  %has_acc = icmp ne ptr %acc_d, null
  %ok0 = and i1 %is_nv, %has_acc
  br i1 %ok0, label %chk_baked, label %ret_fallback

chk_baked:
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %dgrid = load ptr, ptr %f14, align 8
  %maj_grid = load ptr, ptr %f20, align 8
  %has_mg = icmp ne ptr %maj_grid, null
  %has_dg = icmp ne ptr %dgrid, null
  %gok = and i1 %has_mg, %has_dg
  br i1 %gok, label %chk_flags, label %ret_fallback

chk_flags:
  %bp = getelementptr inbounds float, ptr %maj_grid, i64 262144
  %mag = load i64, ptr %bp, align 8
  %bp1 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 1
  %fl = load i64, ptr %bp1, align 8
  %acc_gp = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc_d, i64 0, i32 0
  %acc_g = load ptr, ptr %acc_gp, align 8
  %mag_ok = icmp eq i64 %mag, 5567905677702612273
  %fl_bit = and i64 %fl, 1
  %fl_ok = icmp ne i64 %fl_bit, 0
  %acc_ok = icmp eq ptr %acc_g, %dgrid
  %ok_a = and i1 %mag_ok, %fl_ok
  %ok_b = and i1 %ok_a, %acc_ok
  br i1 %ok_b, label %xform_ray, label %ret_fallback

ret_fallback:
  ret i32 0

xform_ray:
  %f1 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr inbounds %struct.Transform, ptr %f1, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %bnd = load %struct.Bounds3f, ptr %f2, align 4
  %ro_m = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %ro)
  %rd_m = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi, %struct.Vec3f %rd_unit)
  %hit = call i32 @bounds_intersect_t(%struct.Bounds3f %bnd, %struct.Vec3f %ro_m, %struct.Vec3f %rd_m, float %tmax, ptr %t0_a, ptr %t1_a)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %setup_regs, label %ret_unchanged

ret_unchanged:
  store float %Tr_in, ptr %out_Tr, align 4
  store float %rl_in, ptr %out_rl, align 4
  store float %ru_in, ptr %out_ru, align 4
  ret i32 1

setup_regs:
  %t0 = load float, ptr %t0_a, align 4
  %t1 = load float, ptr %t1_a, align 4
  %gdp = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %dgrid, i64 0, i32 0
  %gdsp = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %dgrid, i64 0, i32 1
  %data = load ptr, ptr %gdp, align 8
  %dsz = load i64, ptr %gdsp, align 8

  %bp8 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 8
  %bp9 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 9
  %bp10 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 10
  %bp11 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 11
  %bp12 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 12
  %bp13 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 13
  %nv_par = load <4 x float>, ptr %bp8, align 16
  %vinv_dg = load <4 x float>, ptr %bp9, align 16
  %st_sc = extractelement <4 x float> %nv_par, i32 0
  %inv_dgx = extractelement <4 x float> %vinv_dg, i32 0
  %inv_dgy = extractelement <4 x float> %vinv_dg, i32 1
  %inv_dgz = extractelement <4 x float> %vinv_dg, i32 2

  %bp0 = extractvalue %struct.Bounds3f %bnd, 0
  %b0x = extractvalue %struct.Vec3f %bp0, 0
  %b0y = extractvalue %struct.Vec3f %bp0, 1
  %b0z = extractvalue %struct.Vec3f %bp0, 2

  %ox_m = extractvalue %struct.Vec3f %ro_m, 0
  %oy_m = extractvalue %struct.Vec3f %ro_m, 1
  %oz_m = extractvalue %struct.Vec3f %ro_m, 2
  %dx_m = extractvalue %struct.Vec3f %rd_m, 0
  %dy_m = extractvalue %struct.Vec3f %rd_m, 1
  %dz_m = extractvalue %struct.Vec3f %rd_m, 2

  %off0 = fsub float %ox_m, %b0x
  %off1 = fsub float %oy_m, %b0y
  %off2 = fsub float %oz_m, %b0z
  %go0 = fmul float %off0, %inv_dgx
  %go1 = fmul float %off1, %inv_dgy
  %go2 = fmul float %off2, %inv_dgz
  %gd0_r = fmul float %dx_m, %inv_dgx
  %gd1_r = fmul float %dy_m, %inv_dgy
  %gd2_r = fmul float %dz_m, %inv_dgz
  %gi0 = call float @llvm.fmuladd.f32(float %t0, float %gd0_r, float %go0)
  %gi1 = call float @llvm.fmuladd.f32(float %t0, float %gd1_r, float %go1)
  %gi2 = call float @llvm.fmuladd.f32(float %t0, float %gd2_r, float %go2)

  %z0 = fcmp ueq float %gd0_r, 0.0
  %z1 = fcmp ueq float %gd1_r, 0.0
  %z2 = fcmp ueq float %gd2_r, 0.0
  %gd0 = select i1 %z0, float 0.0, float %gd0_r
  %gd1 = select i1 %z1, float 0.0, float %gd1_r
  %gd2 = select i1 %z2, float 0.0, float %gd2_r
  %gds0 = select i1 %z0, float 1.0, float %gd0
  %gds1 = select i1 %z1, float 1.0, float %gd1
  %gds2 = select i1 %z2, float 1.0, float %gd2
  %vgd0 = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float %gds0, i32 0
  %vgd1 = insertelement <4 x float> %vgd0, float %gds1, i32 1
  %vgd = insertelement <4 x float> %vgd1, float %gds2, i32 2
  %vinv_gd = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %vgd
  %inv_gd0 = extractelement <4 x float> %vinv_gd, i32 0
  %inv_gd1 = extractelement <4 x float> %vinv_gd, i32 1
  %inv_gd2 = extractelement <4 x float> %vinv_gd, i32 2

  %gv0 = fmul float %gi0, 64.0
  %gv1 = fmul float %gi1, 64.0
  %gv2 = fmul float %gi2, 64.0
  %gfl0 = call float @llvm.floor.f32(float %gv0)
  %gfl1 = call float @llvm.floor.f32(float %gv1)
  %gfl2 = call float @llvm.floor.f32(float %gv2)
  %vx_0 = call i32 @safe_fptosi_range(float %gfl0, float 0.0, float 63.0, float 0.0)
  %vy_0 = call i32 @safe_fptosi_range(float %gfl1, float 0.0, float 63.0, float 0.0)
  %vz_0 = call i32 @safe_fptosi_range(float %gfl2, float 0.0, float 63.0, float 0.0)

  %aig0 = call float @llvm.fabs.f32(float %inv_gd0)
  %aig1 = call float @llvm.fabs.f32(float %inv_gd1)
  %aig2 = call float @llvm.fabs.f32(float %inv_gd2)
  %dt0_r = fmul float %aig0, 0.015625
  %dt1_r = fmul float %aig1, 0.015625
  %dt2_r = fmul float %aig2, 0.015625
  %dt0 = select i1 %z0, float 0x7FF0000000000000, float %dt0_r
  %dt1 = select i1 %z1, float 0x7FF0000000000000, float %dt1_r
  %dt2 = select i1 %z2, float 0x7FF0000000000000, float %dt2_r
  %vdt0 = insertelement <4 x float> zeroinitializer, float %dt0, i32 0
  %vdt1 = insertelement <4 x float> %vdt0, float %dt1, i32 1
  %v_dt = insertelement <4 x float> %vdt1, float %dt2, i32 2

  %pd0 = fcmp oge float %gd0, 0.0
  %pd1 = fcmp oge float %gd1, 0.0
  %pd2 = fcmp oge float %gd2, 0.0
  %vxp1 = add i32 %vx_0, 1
  %vyp1 = add i32 %vy_0, 1
  %vzp1 = add i32 %vz_0, 1
  %nv0 = select i1 %pd0, i32 %vxp1, i32 %vx_0
  %nv1 = select i1 %pd1, i32 %vyp1, i32 %vy_0
  %nv2 = select i1 %pd2, i32 %vzp1, i32 %vz_0
  %nvf0 = sitofp i32 %nv0 to float
  %nvf1 = sitofp i32 %nv1 to float
  %nvf2 = sitofp i32 %nv2 to float
  %nvp0 = fmul float %nvf0, 0.015625
  %nvp1 = fmul float %nvf1, 0.015625
  %nvp2 = fmul float %nvf2, 0.015625
  %dnv0 = fsub float %nvp0, %gi0
  %dnv1 = fsub float %nvp1, %gi1
  %dnv2 = fsub float %nvp2, %gi2
  %tc0_nz = call float @llvm.fmuladd.f32(float %dnv0, float %inv_gd0, float %t0)
  %tc1_nz = call float @llvm.fmuladd.f32(float %dnv1, float %inv_gd1, float %t0)
  %tc2_nz = call float @llvm.fmuladd.f32(float %dnv2, float %inv_gd2, float %t0)
  %nt0_0 = select i1 %z0, float 0x7FF0000000000000, float %tc0_nz
  %nt1_0 = select i1 %z1, float 0x7FF0000000000000, float %tc1_nz
  %nt2_0 = select i1 %z2, float 0x7FF0000000000000, float %tc2_nz
  ; Pack {nt0, nt1, nt2, t1} into a single XMM register!
  %vnt0_0 = insertelement <4 x float> poison, float %nt0_0, i32 0
  %vnt0_1 = insertelement <4 x float> %vnt0_0, float %nt1_0, i32 1
  %vnt0_2 = insertelement <4 x float> %vnt0_1, float %nt2_0, i32 2
  %v_nt_0 = insertelement <4 x float> %vnt0_2, float %t1, i32 3

  %st0 = select i1 %pd0, i32 1, i32 -1
  %st1 = select i1 %pd1, i32 1, i32 -1
  %st2 = select i1 %pd2, i32 1, i32 -1
  %lm0 = select i1 %pd0, i32 64, i32 -1
  %lm1 = select i1 %pd1, i32 64, i32 -1
  %lm2 = select i1 %pd2, i32 64, i32 -1

  ; SIMD column-major transform (ro_m, rd_m) -> packed <4 x float> (v_iro, v_ird) with lane 3 = 0.0!
  %nc0 = load <4 x float>, ptr %bp10, align 16
  %nc1 = load <4 x float>, ptr %bp11, align 16
  %nc2 = load <4 x float>, ptr %bp12, align 16
  %nb = load <4 x float>, ptr %bp13, align 16
  %vox = call <4 x float> @splat4(float %ox_m)
  %voy = call <4 x float> @splat4(float %oy_m)
  %voz = call <4 x float> @splat4(float %oz_m)
  %iro_a = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %voz, <4 x float> %nc2, <4 x float> %nb)
  %iro_b = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %voy, <4 x float> %nc1, <4 x float> %iro_a)
  %v_iro = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vox, <4 x float> %nc0, <4 x float> %iro_b)
  %vdx = call <4 x float> @splat4(float %dx_m)
  %vdy = call <4 x float> @splat4(float %dy_m)
  %vdz = call <4 x float> @splat4(float %dz_m)
  %ird_a = fmul <4 x float> %vdz, %nc2
  %ird_b = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdy, <4 x float> %nc1, <4 x float> %ird_a)
  %v_ird = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdx, <4 x float> %nc0, <4 x float> %ird_b)

  %rng_sp = getelementptr inbounds %struct.LmlRng, ptr %rng, i64 0, i32 0
  %rng_ip = getelementptr inbounds %struct.LmlRng, ptr %rng, i64 0, i32 1
  %rng_st_init = load i64, ptr %rng_sp, align 8
  %rng_inc = load i64, ptr %rng_ip, align 8
  %rng0_p = call { float, i64 } @pcg32_step_f32(i64 %rng_st_init, i64 %rng_inc)
  %u0 = extractvalue { float, i64 } %rng0_p, 0
  %rng_st0 = extractvalue { float, i64 } %rng0_p, 1
  br label %dda_loop

dda_loop:
  %cur_tmin = phi float [ %t0, %setup_regs ], [ %tmin_n, %dda_skip_cont ], [ %tmin_n, %in_exit_cont ]
  %vx = phi i32 [ %vx_0, %setup_regs ], [ %vx_n, %dda_skip_cont ], [ %vx_n, %in_exit_cont ]
  %vy = phi i32 [ %vy_0, %setup_regs ], [ %vy_n, %dda_skip_cont ], [ %vy_n, %in_exit_cont ]
  %vz = phi i32 [ %vz_0, %setup_regs ], [ %vz_n, %dda_skip_cont ], [ %vz_n, %in_exit_cont ]
  %v_nt = phi <4 x float> [ %v_nt_0, %setup_regs ], [ %v_nt_n, %dda_skip_cont ], [ %v_nt_n, %in_exit_cont ]
  %Tr_s = phi float [ %Tr_in, %setup_regs ], [ %Tr_s, %dda_skip_cont ], [ %Tr_in_l, %in_exit_cont ]
  %ru_s = phi float [ %ru_in, %setup_regs ], [ %ru_s, %dda_skip_cont ], [ %ru_in_l, %in_exit_cont ]
  %u_s = phi float [ %u0, %setup_regs ], [ %u_s, %dda_skip_cont ], [ %u_next, %in_exit_cont ]
  %rng_s = phi i64 [ %rng_st0, %setup_regs ], [ %rng_s, %dda_skip_cont ], [ %rng_in_1, %in_exit_cont ]

  %t1_l = extractelement <4 x float> %v_nt, i32 3
  %vx_oob = icmp uge i32 %vx, 64
  %vy_oob = icmp uge i32 %vy, 64
  %vz_oob = icmp uge i32 %vz, 64
  %t_done = fcmp uge float %cur_tmin, %t1_l
  %vo0 = or i1 %vx_oob, %vy_oob
  %vo1 = or i1 %vz_oob, %t_done
  %vo_oob = or i1 %vo0, %vo1
  br i1 %vo_oob, label %done, label %dda_step

dda_step:
  %nt0 = extractelement <4 x float> %v_nt, i32 0
  %nt1 = extractelement <4 x float> %v_nt, i32 1
  %nt2 = extractelement <4 x float> %v_nt, i32 2
  %c01 = fcmp olt float %nt0, %nt1
  %c02 = fcmp olt float %nt0, %nt2
  %c12 = fcmp olt float %nt1, %nt2
  %is_ax0 = and i1 %c01, %c02
  %not_c01 = xor i1 %c01, true
  %is_ax1 = and i1 %not_c01, %c12
  %is_ax01 = or i1 %is_ax0, %is_ax1
  %is_ax2 = xor i1 %is_ax01, true

  %nt_12 = select i1 %is_ax1, float %nt1, float %nt2
  %nt_sel = select i1 %is_ax0, float %nt0, float %nt_12
  %texit = call float @llvm.minnum.f32(float %t1_l, float %nt_sel)

  %gidx0 = shl nuw nsw i32 %vz, 12
  %gidx1 = shl nuw nsw i32 %vy, 6
  %gidx2 = or i32 %gidx0, %gidx1
  %gidx = or i32 %gidx2, %vx
  %g64 = zext nneg i32 %gidx to i64
  %gp = getelementptr inbounds float, ptr %maj_grid, i64 %g64
  %maj_d = load float, ptr %gp, align 4

  %vx_p = add nsw i32 %vx, %st0
  %vy_p = add nsw i32 %vy, %st1
  %vz_p = add nsw i32 %vz, %st2
  %vx_n = select i1 %is_ax0, i32 %vx_p, i32 %vx
  %vy_n = select i1 %is_ax1, i32 %vy_p, i32 %vy
  %vz_n = select i1 %is_ax2, i32 %vz_p, i32 %vz

  %v_nt_p = fadd <4 x float> %v_nt, %v_dt
  %vm0 = insertelement <4 x i1> zeroinitializer, i1 %is_ax0, i32 0
  %vm1 = insertelement <4 x i1> %vm0, i1 %is_ax1, i32 1
  %vmask = insertelement <4 x i1> %vm1, i1 %is_ax2, i32 2
  %v_nt_n = select <4 x i1> %vmask, <4 x float> %v_nt_p, <4 x float> %v_nt

  %hl0 = icmp eq i32 %vx_p, %lm0
  %hl1 = icmp eq i32 %vy_p, %lm1
  %hl2 = icmp eq i32 %vz_p, %lm2
  %hm0 = and i1 %is_ax0, %hl0
  %hm1 = and i1 %is_ax1, %hl1
  %hm2 = and i1 %is_ax2, %hl2
  %hm01 = or i1 %hm0, %hm1
  %hit_lim = or i1 %hm01, %hm2

  %past = fcmp uge float %nt_sel, %t1_l
  %stop = or i1 %past, %hit_lim
  %tmin_n = select i1 %stop, float %t1_l, float %texit

  %sigma_maj = fmul float %st_sc, %maj_d
  %has_maj = fcmp ogt float %sigma_maj, 0.0
  %has_len = fcmp olt float %cur_tmin, %texit
  %run_vox = and i1 %has_maj, %has_len
  br i1 %run_vox, label %vox_prep, label %dda_skip

dda_skip:
  br i1 %stop, label %done, label %dda_skip_cont

dda_skip_cont:
  br label %dda_loop

vox_prep:
  %inv_maj_d = fdiv float 1.0, %maj_d
  br label %in_loop

in_loop:
  %t_cur = phi float [ %cur_tmin, %vox_prep ], [ %t_next, %step_cont ]
  %Tr_in_l = phi float [ %Tr_s, %vox_prep ], [ %Tr_rr, %step_cont ]
  %ru_in_l = phi float [ %ru_s, %vox_prep ], [ %ru_rr, %step_cont ]
  %u_in = phi float [ %u_s, %vox_prep ], [ %u_next, %step_cont ]
  %rng_in = phi i64 [ %rng_s, %vox_prep ], [ %rng_rr, %step_cont ]

  ; SampleT_maj divides by the rounded product, never a cached reciprocal.
  %dt_step = call float @pbrt_sample_exponential(float %u_in, float %sigma_maj)
  %t_next = fadd float %t_cur, %dt_step
  %rng1_p = call { float, i64 } @pcg32_step_f32(i64 %rng_in, i64 %rng_inc)
  %u_next = extractvalue { float, i64 } %rng1_p, 0
  %rng_in_1 = extractvalue { float, i64 } %rng1_p, 1
  %in_seg = fcmp olt float %t_next, %texit
  br i1 %in_seg, label %sample_d, label %in_exit

in_exit:
  br i1 %stop, label %done_in, label %in_exit_cont

in_exit_cont:
  br label %dda_loop

sample_d:
  %vt = call <4 x float> @splat4(float %t_next)
  %vpos = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vt, <4 x float> %v_ird, <4 x float> %v_iro)
  %d = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr %acc_d, ptr %dgrid, ptr %data, i64 %dsz, <4 x float> %vpos)
  %d_pos = fcmp ogt float %d, 0.0
  ; When d <= 0, Tr and ru are unchanged -> skip redundant chk_rr/rr_test!
  br i1 %d_pos, label %upd_nz, label %step_cont

upd_nz:
  %sn_d0 = fsub float %maj_d, %d
  %sn_pos = fcmp ogt float %sn_d0, 0.0
  br i1 %sn_pos, label %upd_ratio, label %ret_zero

upd_ratio:
  %ratio = fmul float %sn_d0, %inv_maj_d
  %Tr_nz = fmul float %Tr_in_l, %ratio
  %ru_nz = fmul float %ru_in_l, %ratio
  %tr_alive0 = fcmp ogt float %Tr_nz, 0.0
  %rlru = fadd float %rl_in, %ru_nz
  %rlru_pos = fcmp ogt float %rlru, 0.0
  %both_pos0 = and i1 %tr_alive0, %rlru_pos
  %both_pos = call i1 @llvm.expect.i1(i1 %both_pos0, i1 true)
  br i1 %both_pos, label %rr_test, label %ret_zero

rr_test:
  %rr_thr = fmul float 0x3FA99999A0000000, %rlru ; 0.05 * (rl + ru)
  %do_rr0 = fcmp olt float %Tr_nz, %rr_thr
  %do_rr = call i1 @llvm.expect.i1(i1 %do_rr0, i1 false)
  br i1 %do_rr, label %do_rr_draw, label %step_cont

do_rr_draw:
  %rng_rr_p = call { float, i64 } @pcg32_step_f32(i64 %rng_in_1, i64 %rng_inc)
  %u_rr = extractvalue { float, i64 } %rng_rr_p, 0
  %rng_rr_st = extractvalue { float, i64 } %rng_rr_p, 1
  %kill_rr = fcmp olt float %u_rr, 0.75
  br i1 %kill_rr, label %ret_zero, label %rr_surv

rr_surv:
  %Tr_sc = fmul float %Tr_nz, 4.0
  br label %step_cont

step_cont:
  %Tr_rr = phi float [ %Tr_in_l, %sample_d ], [ %Tr_nz, %rr_test ], [ %Tr_sc, %rr_surv ]
  %ru_rr = phi float [ %ru_in_l, %sample_d ], [ %ru_nz, %rr_test ], [ %ru_nz, %rr_surv ]
  %rng_rr = phi i64 [ %rng_in_1, %sample_d ], [ %rng_in_1, %rr_test ], [ %rng_rr_st, %rr_surv ]
  br label %in_loop

ret_zero:
  %rng_z = phi i64 [ %rng_in_1, %upd_nz ], [ %rng_in_1, %upd_ratio ], [ %rng_rr_st, %do_rr_draw ]
  store i64 %rng_z, ptr %rng_sp, align 8
  store float 0.0, ptr %out_Tr, align 4
  store float %rl_in, ptr %out_rl, align 4
  store float 0.0, ptr %out_ru, align 4
  ret i32 1

done_in:
  store i64 %rng_in_1, ptr %rng_sp, align 8
  store float %Tr_in_l, ptr %out_Tr, align 4
  store float %rl_in, ptr %out_rl, align 4
  store float %ru_in_l, ptr %out_ru, align 4
  ret i32 1

done:
  store i64 %rng_s, ptr %rng_sp, align 8
  store float %Tr_s, ptr %out_Tr, align 4
  store float %rl_in, ptr %out_rl, align 4
  store float %ru_s, ptr %out_ru, align 4
  ret i32 1
}

; Fused achromatic non-emissive NanoVDB delta-tracking for camera/bounce rays.
; Uses pre-baked MedBaked constants & column-major index transform + XMM-packed DDA/index state +
; algebraically simplified null-first event selection (eliminates albedo & inv_maj_d from inner loop!).
; Returns: -1 = not eligible (fallback), 0 = unscattered (*out_rl_scale),
;           1 = scattered (*out_t, *out_rl_scale, *out_g), 2 = absorbed/terminated.
define dso_local i32 @pbrt_medium_nvdb_delta_track_achrom(ptr captures(none) %med, %struct.Vec3f %ro, %struct.Vec3f %rd_unit, float %tmax, float %u_init, ptr noalias captures(none) %acc_d, ptr noalias captures(none) %rng, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_rl_scale, ptr writeonly captures(none) %out_g) nounwind {
entry:
  %t0_a = alloca float, align 4
  %t1_a = alloca float, align 4

  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv = icmp eq i32 %kind, 4
  %has_acc = icmp ne ptr %acc_d, null
  %ok0 = and i1 %is_nv, %has_acc
  br i1 %ok0, label %chk_baked, label %ret_fallback

chk_baked:
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %dgrid = load ptr, ptr %f14, align 8
  %maj_grid = load ptr, ptr %f20, align 8
  %has_mg = icmp ne ptr %maj_grid, null
  %has_dg = icmp ne ptr %dgrid, null
  %gok = and i1 %has_mg, %has_dg
  br i1 %gok, label %chk_flags, label %ret_fallback

chk_flags:
  %bp = getelementptr inbounds float, ptr %maj_grid, i64 262144
  %mag = load i64, ptr %bp, align 8
  %bp1 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 1
  %fl = load i64, ptr %bp1, align 8
  %acc_gp = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc_d, i64 0, i32 0
  %acc_g = load ptr, ptr %acc_gp, align 8
  %mag_ok = icmp eq i64 %mag, 5567905677702612273
  %fl_bit = and i64 %fl, 2
  %fl_ok = icmp ne i64 %fl_bit, 0
  %acc_ok = icmp eq ptr %acc_g, %dgrid
  %ok_a = and i1 %mag_ok, %fl_ok
  %ok_b = and i1 %ok_a, %acc_ok
  br i1 %ok_b, label %xform_ray, label %ret_fallback

ret_fallback:
  ret i32 -1

xform_ray:
  %f1 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr inbounds %struct.Transform, ptr %f1, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %bnd = load %struct.Bounds3f, ptr %f2, align 4
  %ro_m = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %ro)
  %rd_m = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi, %struct.Vec3f %rd_unit)
  %hit = call i32 @bounds_intersect_t(%struct.Bounds3f %bnd, %struct.Vec3f %ro_m, %struct.Vec3f %rd_m, float %tmax, ptr %t0_a, ptr %t1_a)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %setup_regs, label %ret_unsc_1

ret_unsc_1:
  store float 1.0, ptr %out_rl_scale, align 4
  ret i32 0

setup_regs:
  %t0 = load float, ptr %t0_a, align 4
  %t1 = load float, ptr %t1_a, align 4
  %gdp = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %dgrid, i64 0, i32 0
  %gdsp = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %dgrid, i64 0, i32 1
  %data = load ptr, ptr %gdp, align 8
  %dsz = load i64, ptr %gdsp, align 8

  %bp8 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 8
  %bp9 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 9
  %bp10 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 10
  %bp11 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 11
  %bp12 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 12
  %bp13 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 13
  %nv_par = load <4 x float>, ptr %bp8, align 16
  %vinv_dg = load <4 x float>, ptr %bp9, align 16
  %st_sc = extractelement <4 x float> %nv_par, i32 0
  %p_abs_fac = extractelement <4 x float> %nv_par, i32 2
  %inv_dgx = extractelement <4 x float> %vinv_dg, i32 0
  %inv_dgy = extractelement <4 x float> %vinv_dg, i32 1
  %inv_dgz = extractelement <4 x float> %vinv_dg, i32 2

  %bp0 = extractvalue %struct.Bounds3f %bnd, 0
  %b0x = extractvalue %struct.Vec3f %bp0, 0
  %b0y = extractvalue %struct.Vec3f %bp0, 1
  %b0z = extractvalue %struct.Vec3f %bp0, 2

  %ox_m = extractvalue %struct.Vec3f %ro_m, 0
  %oy_m = extractvalue %struct.Vec3f %ro_m, 1
  %oz_m = extractvalue %struct.Vec3f %ro_m, 2
  %dx_m = extractvalue %struct.Vec3f %rd_m, 0
  %dy_m = extractvalue %struct.Vec3f %rd_m, 1
  %dz_m = extractvalue %struct.Vec3f %rd_m, 2

  %off0 = fsub float %ox_m, %b0x
  %off1 = fsub float %oy_m, %b0y
  %off2 = fsub float %oz_m, %b0z
  %go0 = fmul float %off0, %inv_dgx
  %go1 = fmul float %off1, %inv_dgy
  %go2 = fmul float %off2, %inv_dgz
  %gd0_r = fmul float %dx_m, %inv_dgx
  %gd1_r = fmul float %dy_m, %inv_dgy
  %gd2_r = fmul float %dz_m, %inv_dgz
  %gi0 = call float @llvm.fmuladd.f32(float %t0, float %gd0_r, float %go0)
  %gi1 = call float @llvm.fmuladd.f32(float %t0, float %gd1_r, float %go1)
  %gi2 = call float @llvm.fmuladd.f32(float %t0, float %gd2_r, float %go2)

  %z0 = fcmp ueq float %gd0_r, 0.0
  %z1 = fcmp ueq float %gd1_r, 0.0
  %z2 = fcmp ueq float %gd2_r, 0.0
  %gd0 = select i1 %z0, float 0.0, float %gd0_r
  %gd1 = select i1 %z1, float 0.0, float %gd1_r
  %gd2 = select i1 %z2, float 0.0, float %gd2_r
  %gds0 = select i1 %z0, float 1.0, float %gd0
  %gds1 = select i1 %z1, float 1.0, float %gd1
  %gds2 = select i1 %z2, float 1.0, float %gd2
  %vgd0 = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float %gds0, i32 0
  %vgd1 = insertelement <4 x float> %vgd0, float %gds1, i32 1
  %vgd = insertelement <4 x float> %vgd1, float %gds2, i32 2
  %vinv_gd = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %vgd
  %inv_gd0 = extractelement <4 x float> %vinv_gd, i32 0
  %inv_gd1 = extractelement <4 x float> %vinv_gd, i32 1
  %inv_gd2 = extractelement <4 x float> %vinv_gd, i32 2

  %gv0 = fmul float %gi0, 64.0
  %gv1 = fmul float %gi1, 64.0
  %gv2 = fmul float %gi2, 64.0
  %gfl0 = call float @llvm.floor.f32(float %gv0)
  %gfl1 = call float @llvm.floor.f32(float %gv1)
  %gfl2 = call float @llvm.floor.f32(float %gv2)
  %vx_0 = call i32 @safe_fptosi_range(float %gfl0, float 0.0, float 63.0, float 0.0)
  %vy_0 = call i32 @safe_fptosi_range(float %gfl1, float 0.0, float 63.0, float 0.0)
  %vz_0 = call i32 @safe_fptosi_range(float %gfl2, float 0.0, float 63.0, float 0.0)

  %aig0 = call float @llvm.fabs.f32(float %inv_gd0)
  %aig1 = call float @llvm.fabs.f32(float %inv_gd1)
  %aig2 = call float @llvm.fabs.f32(float %inv_gd2)
  %dt0_r = fmul float %aig0, 0.015625
  %dt1_r = fmul float %aig1, 0.015625
  %dt2_r = fmul float %aig2, 0.015625
  %dt0 = select i1 %z0, float 0x7FF0000000000000, float %dt0_r
  %dt1 = select i1 %z1, float 0x7FF0000000000000, float %dt1_r
  %dt2 = select i1 %z2, float 0x7FF0000000000000, float %dt2_r
  %vdt0 = insertelement <4 x float> zeroinitializer, float %dt0, i32 0
  %vdt1 = insertelement <4 x float> %vdt0, float %dt1, i32 1
  %v_dt = insertelement <4 x float> %vdt1, float %dt2, i32 2

  %pd0 = fcmp oge float %gd0, 0.0
  %pd1 = fcmp oge float %gd1, 0.0
  %pd2 = fcmp oge float %gd2, 0.0
  %vxp1 = add i32 %vx_0, 1
  %vyp1 = add i32 %vy_0, 1
  %vzp1 = add i32 %vz_0, 1
  %nv0 = select i1 %pd0, i32 %vxp1, i32 %vx_0
  %nv1 = select i1 %pd1, i32 %vyp1, i32 %vy_0
  %nv2 = select i1 %pd2, i32 %vzp1, i32 %vz_0
  %nvf0 = sitofp i32 %nv0 to float
  %nvf1 = sitofp i32 %nv1 to float
  %nvf2 = sitofp i32 %nv2 to float
  %nvp0 = fmul float %nvf0, 0.015625
  %nvp1 = fmul float %nvf1, 0.015625
  %nvp2 = fmul float %nvf2, 0.015625
  %dnv0 = fsub float %nvp0, %gi0
  %dnv1 = fsub float %nvp1, %gi1
  %dnv2 = fsub float %nvp2, %gi2
  %tc0_nz = call float @llvm.fmuladd.f32(float %dnv0, float %inv_gd0, float %t0)
  %tc1_nz = call float @llvm.fmuladd.f32(float %dnv1, float %inv_gd1, float %t0)
  %tc2_nz = call float @llvm.fmuladd.f32(float %dnv2, float %inv_gd2, float %t0)
  %nt0_0 = select i1 %z0, float 0x7FF0000000000000, float %tc0_nz
  %nt1_0 = select i1 %z1, float 0x7FF0000000000000, float %tc1_nz
  %nt2_0 = select i1 %z2, float 0x7FF0000000000000, float %tc2_nz
  %vnt0_0 = insertelement <4 x float> poison, float %nt0_0, i32 0
  %vnt0_1 = insertelement <4 x float> %vnt0_0, float %nt1_0, i32 1
  %vnt0_2 = insertelement <4 x float> %vnt0_1, float %nt2_0, i32 2
  %v_nt_0 = insertelement <4 x float> %vnt0_2, float %t1, i32 3

  %st0 = select i1 %pd0, i32 1, i32 -1
  %st1 = select i1 %pd1, i32 1, i32 -1
  %st2 = select i1 %pd2, i32 1, i32 -1
  %lm0 = select i1 %pd0, i32 64, i32 -1
  %lm1 = select i1 %pd1, i32 64, i32 -1
  %lm2 = select i1 %pd2, i32 64, i32 -1

  %nc0 = load <4 x float>, ptr %bp10, align 16
  %nc1 = load <4 x float>, ptr %bp11, align 16
  %nc2 = load <4 x float>, ptr %bp12, align 16
  %nb = load <4 x float>, ptr %bp13, align 16
  %vox = call <4 x float> @splat4(float %ox_m)
  %voy = call <4 x float> @splat4(float %oy_m)
  %voz = call <4 x float> @splat4(float %oz_m)
  %iro_a = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %voz, <4 x float> %nc2, <4 x float> %nb)
  %iro_b = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %voy, <4 x float> %nc1, <4 x float> %iro_a)
  %v_iro = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vox, <4 x float> %nc0, <4 x float> %iro_b)
  %vdx = call <4 x float> @splat4(float %dx_m)
  %vdy = call <4 x float> @splat4(float %dy_m)
  %vdz = call <4 x float> @splat4(float %dz_m)
  %ird_a = fmul <4 x float> %vdz, %nc2
  %ird_b = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdy, <4 x float> %nc1, <4 x float> %ird_a)
  %v_ird = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdx, <4 x float> %nc0, <4 x float> %ird_b)

  %rng_sp = getelementptr inbounds %struct.LmlRng, ptr %rng, i64 0, i32 0
  %rng_ip = getelementptr inbounds %struct.LmlRng, ptr %rng, i64 0, i32 1
  %rng_st0 = load i64, ptr %rng_sp, align 8
  %rng_inc = load i64, ptr %rng_ip, align 8
  br label %dda_loop

dda_loop:
  %cur_tmin = phi float [ %t0, %setup_regs ], [ %tmin_n, %dda_skip_cont ], [ %tmin_n, %in_exit_cont ]
  %vx = phi i32 [ %vx_0, %setup_regs ], [ %vx_n, %dda_skip_cont ], [ %vx_n, %in_exit_cont ]
  %vy = phi i32 [ %vy_0, %setup_regs ], [ %vy_n, %dda_skip_cont ], [ %vy_n, %in_exit_cont ]
  %vz = phi i32 [ %vz_0, %setup_regs ], [ %vz_n, %dda_skip_cont ], [ %vz_n, %in_exit_cont ]
  %v_nt = phi <4 x float> [ %v_nt_0, %setup_regs ], [ %v_nt_n, %dda_skip_cont ], [ %v_nt_n, %in_exit_cont ]
  %rl_s = phi float [ 1.0, %setup_regs ], [ %rl_s, %dda_skip_cont ], [ %rl_in, %in_exit_cont ]
  %u_s = phi float [ %u_init, %setup_regs ], [ %u_s, %dda_skip_cont ], [ %u_next, %in_exit_cont ]
  %rng_s = phi i64 [ %rng_st0, %setup_regs ], [ %rng_s, %dda_skip_cont ], [ %rng_in_1, %in_exit_cont ]

  %t1_l = extractelement <4 x float> %v_nt, i32 3
  %vx_oob = icmp uge i32 %vx, 64
  %vy_oob = icmp uge i32 %vy, 64
  %vz_oob = icmp uge i32 %vz, 64
  %t_done = fcmp uge float %cur_tmin, %t1_l
  %vo0 = or i1 %vx_oob, %vy_oob
  %vo1 = or i1 %vz_oob, %t_done
  %vo_oob = or i1 %vo0, %vo1
  br i1 %vo_oob, label %done_unsc, label %dda_step

dda_step:
  %nt0 = extractelement <4 x float> %v_nt, i32 0
  %nt1 = extractelement <4 x float> %v_nt, i32 1
  %nt2 = extractelement <4 x float> %v_nt, i32 2
  %c01 = fcmp olt float %nt0, %nt1
  %c02 = fcmp olt float %nt0, %nt2
  %c12 = fcmp olt float %nt1, %nt2
  %is_ax0 = and i1 %c01, %c02
  %not_c01 = xor i1 %c01, true
  %is_ax1 = and i1 %not_c01, %c12
  %is_ax01 = or i1 %is_ax0, %is_ax1
  %is_ax2 = xor i1 %is_ax01, true

  %nt_12 = select i1 %is_ax1, float %nt1, float %nt2
  %nt_sel = select i1 %is_ax0, float %nt0, float %nt_12
  %texit = call float @llvm.minnum.f32(float %t1_l, float %nt_sel)

  %gidx0 = shl nuw nsw i32 %vz, 12
  %gidx1 = shl nuw nsw i32 %vy, 6
  %gidx2 = or i32 %gidx0, %gidx1
  %gidx = or i32 %gidx2, %vx
  %g64 = zext nneg i32 %gidx to i64
  %gp = getelementptr inbounds float, ptr %maj_grid, i64 %g64
  %maj_d = load float, ptr %gp, align 4

  %vx_p = add nsw i32 %vx, %st0
  %vy_p = add nsw i32 %vy, %st1
  %vz_p = add nsw i32 %vz, %st2
  %vx_n = select i1 %is_ax0, i32 %vx_p, i32 %vx
  %vy_n = select i1 %is_ax1, i32 %vy_p, i32 %vy
  %vz_n = select i1 %is_ax2, i32 %vz_p, i32 %vz

  %v_nt_p = fadd <4 x float> %v_nt, %v_dt
  %vm0 = insertelement <4 x i1> zeroinitializer, i1 %is_ax0, i32 0
  %vm1 = insertelement <4 x i1> %vm0, i1 %is_ax1, i32 1
  %vmask = insertelement <4 x i1> %vm1, i1 %is_ax2, i32 2
  %v_nt_n = select <4 x i1> %vmask, <4 x float> %v_nt_p, <4 x float> %v_nt

  %hl0 = icmp eq i32 %vx_p, %lm0
  %hl1 = icmp eq i32 %vy_p, %lm1
  %hl2 = icmp eq i32 %vz_p, %lm2
  %hm0 = and i1 %is_ax0, %hl0
  %hm1 = and i1 %is_ax1, %hl1
  %hm2 = and i1 %is_ax2, %hl2
  %hm01 = or i1 %hm0, %hm1
  %hit_lim = or i1 %hm01, %hm2

  %past = fcmp uge float %nt_sel, %t1_l
  %stop = or i1 %past, %hit_lim
  %tmin_n = select i1 %stop, float %t1_l, float %texit

  %sigma_maj = fmul float %st_sc, %maj_d
  %has_maj = fcmp ogt float %sigma_maj, 0.0
  %has_len = fcmp olt float %cur_tmin, %texit
  %run_vox = and i1 %has_maj, %has_len
  br i1 %run_vox, label %vox_prep, label %dda_skip

dda_skip:
  br i1 %stop, label %done_unsc, label %dda_skip_cont

dda_skip_cont:
  br label %dda_loop

vox_prep:
  br label %in_loop

in_loop:
  %t_cur = phi float [ %cur_tmin, %vox_prep ], [ %t_next, %step_cont ]
  %rl_in = phi float [ %rl_s, %vox_prep ], [ %rl_next, %step_cont ]
  %u_in = phi float [ %u_s, %vox_prep ], [ %u_next, %step_cont ]
  %rng_in = phi i64 [ %rng_s, %vox_prep ], [ %rng_in_2, %step_cont ]

  ; SampleT_maj divides by the rounded product, never a cached reciprocal.
  %dt_step = call float @pbrt_sample_exponential(float %u_in, float %sigma_maj)
  %t_next = fadd float %t_cur, %dt_step
  %rng1_p = call { float, i64 } @pcg32_step_f32(i64 %rng_in, i64 %rng_inc)
  %u_next = extractvalue { float, i64 } %rng1_p, 0
  %rng_in_1 = extractvalue { float, i64 } %rng1_p, 1
  %in_seg = fcmp olt float %t_next, %texit
  br i1 %in_seg, label %sample_d, label %in_exit

in_exit:
  br i1 %stop, label %done_unsc_in, label %in_exit_cont

in_exit_cont:
  br label %dda_loop

sample_d:
  %vt = call <4 x float> @splat4(float %t_next)
  %vpos = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vt, <4 x float> %v_ird, <4 x float> %v_iro)
  %d = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr %acc_d, ptr %dgrid, ptr %data, i64 %dsz, <4 x float> %vpos)
  %rng2_p = call { float, i64 } @pcg32_step_f32(i64 %rng_in_1, i64 %rng_inc)
  %u_ev = extractvalue { float, i64 } %rng2_p, 0
  %rng_in_2 = extractvalue { float, i64 } %rng2_p, 1
  %d_pos = fcmp ogt float %d, 0.0
  br i1 %d_pos, label %eval_ev, label %step_cont

eval_ev:
  ; Algebraic simplification (exact): multiply comparisons by maj_d > 0.
  ; Never enter null-scatter when d >= maj_d (sn_d <= 0), preventing subnormal u_ev*d == d phantom absorption.
  %sn_d = fsub float %maj_d, %d
  %can_null = fcmp ogt float %sn_d, 0.0
  %scale_d = select i1 %can_null, float %maj_d, float %d
  %u_sc_d = fmul float %u_ev, %scale_d
  %ge_d = fcmp oge float %u_sc_d, %d
  %is_null = and i1 %can_null, %ge_d
  br i1 %is_null, label %upd_null, label %chk_abs

chk_abs:
  %abs_thr = fmul float %p_abs_fac, %d
  %is_abs = fcmp olt float %u_sc_d, %abs_thr
  %not_abs = xor i1 %is_abs, true
  %has_sca = fcmp olt float %p_abs_fac, 1.0
  %do_sca = and i1 %not_abs, %has_sca
  br i1 %do_sca, label %ret_sca, label %ret_abs

upd_null:
  %rl_fac = fdiv float %maj_d, %sn_d
  %rl_nz = fmul float %rl_in, %rl_fac
  %rl_abs = call float @llvm.fabs.f32(float %rl_nz)
  %rl_fin = fcmp olt float %rl_abs, 0x7FF0000000000000
  br i1 %rl_fin, label %step_cont, label %ret_abs

step_cont:
  %rl_next = phi float [ %rl_in, %sample_d ], [ %rl_nz, %upd_null ]
  br label %in_loop

ret_sca:
  store i64 %rng_in_2, ptr %rng_sp, align 8
  %f8 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %g = load float, ptr %f8, align 4
  store float %t_next, ptr %out_t, align 4
  store float %rl_in, ptr %out_rl_scale, align 4
  store float %g, ptr %out_g, align 4
  ret i32 1

ret_abs:
  store i64 %rng_in_2, ptr %rng_sp, align 8
  ret i32 2

done_unsc_in:
  store i64 %rng_in_1, ptr %rng_sp, align 8
  store float %rl_in, ptr %out_rl_scale, align 4
  ret i32 0

done_unsc:
  store i64 %rng_s, ptr %rng_sp, align 8
  store float %rl_s, ptr %out_rl_scale, align 4
  ret i32 0
}

; Fused achromatic NanoVDB delta-tracking supporting BOTH non-emissive clouds and
; emissive blackbody temperature volumes (dispatches non-emissive to the zero-overhead
; @pbrt_medium_nvdb_delta_track_achrom kernel, and handles emissive temperature grids inline
; with 4-wide @pbrt_blackbody_spec4).
; Returns: -1 = not eligible (fallback), 0 = unscattered, 1 = scattered, 2 = absorbed/terminated.
define dso_local i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr captures(none) %med, %struct.Vec3f %ro, %struct.Vec3f %rd_unit, float %tmax, float %u_init, ptr noalias captures(none) %acc_d, ptr noalias captures(none) %acc_t, ptr noalias captures(none) %rng, <4 x float> %lams, i32 %allow_emit, <4 x float> %beta, float %inv_ru_avg, ptr captures(none) %io_L, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_rl_scale, ptr writeonly captures(none) %out_g) nounwind {
entry:
  %t0_a = alloca float, align 4
  %t1_a = alloca float, align 4

  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_nv = icmp eq i32 %kind, 4
  %has_acc = icmp ne ptr %acc_d, null
  %ok0 = and i1 %is_nv, %has_acc
  br i1 %ok0, label %chk_baked, label %ret_fallback

chk_baked:
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %f20 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  %dgrid = load ptr, ptr %f14, align 8
  %maj_grid = load ptr, ptr %f20, align 8
  %has_mg = icmp ne ptr %maj_grid, null
  %has_dg = icmp ne ptr %dgrid, null
  %gok = and i1 %has_mg, %has_dg
  br i1 %gok, label %chk_flags, label %ret_fallback

chk_flags:
  %bp = getelementptr inbounds float, ptr %maj_grid, i64 262144
  %mag = load i64, ptr %bp, align 8
  %bp1 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 1
  %fl = load i64, ptr %bp1, align 8
  %acc_gp = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc_d, i64 0, i32 0
  %acc_g = load ptr, ptr %acc_gp, align 8
  %mag_ok = icmp eq i64 %mag, 5567905677702612273
  %fl_ach = and i64 %fl, 1
  %ach_ok = icmp ne i64 %fl_ach, 0
  %acc_ok = icmp eq ptr %acc_g, %dgrid
  %ok_a = and i1 %mag_ok, %ach_ok
  %ok_b = and i1 %ok_a, %acc_ok
  br i1 %ok_b, label %chk_nonem, label %ret_fallback

chk_nonem:
  %fl_ne = and i64 %fl, 2
  %is_ne = icmp ne i64 %fl_ne, 0
  br i1 %is_ne, label %tail_nonem, label %chk_emit

tail_nonem:
  %rc_ne = call i32 @pbrt_medium_nvdb_delta_track_achrom(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd_unit, float %tmax, float %u_init, ptr %acc_d, ptr %rng, ptr %out_t, ptr %out_rl_scale, ptr %out_g)
  ret i32 %rc_ne

chk_emit:
  %f15 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %f7 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 10
  %tgrid = load ptr, ptr %f15, align 8
  %lscale = load float, ptr %f7, align 4
  %toff = load float, ptr %f9, align 4
  %tsc = load float, ptr %f10, align 4
  %has_tg = icmp ne ptr %tgrid, null
  %lsc_pos = fcmp ogt float %lscale, 0.0
  %want_em = icmp ne i32 %allow_emit, 0
  ; Non-temperature RGB emission (tgrid == null && lscale > 0 && allow_emit): fall back to generic
  %no_tg = xor i1 %has_tg, true
  %need_rgb_fb0 = and i1 %no_tg, %lsc_pos
  %need_rgb_fb = and i1 %need_rgb_fb0, %want_em
  br i1 %need_rgb_fb, label %ret_fallback, label %xform_ray

ret_fallback:
  ret i32 -1

xform_ray:
  %f1 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mi = getelementptr inbounds %struct.Transform, ptr %f1, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %bnd = load %struct.Bounds3f, ptr %f2, align 4
  %ro_m = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi, %struct.Vec3f %ro)
  %rd_m = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi, %struct.Vec3f %rd_unit)
  %hit = call i32 @bounds_intersect_t(%struct.Bounds3f %bnd, %struct.Vec3f %ro_m, %struct.Vec3f %rd_m, float %tmax, ptr %t0_a, ptr %t1_a)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %setup_regs, label %ret_unsc_1

ret_unsc_1:
  store float 1.0, ptr %out_rl_scale, align 4
  ret i32 0

setup_regs:
  %t0 = load float, ptr %t0_a, align 4
  %t1 = load float, ptr %t1_a, align 4
  %gdp = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %dgrid, i64 0, i32 0
  %gdsp = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %dgrid, i64 0, i32 1
  %data = load ptr, ptr %gdp, align 8
  %dsz = load i64, ptr %gdsp, align 8

  %bp8 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 8
  %bp9 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 9
  %bp10 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 10
  %bp11 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 11
  %bp12 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 12
  %bp13 = getelementptr inbounds %struct.MedBaked, ptr %bp, i64 0, i32 13
  %nv_par = load <4 x float>, ptr %bp8, align 16
  %vinv_dg = load <4 x float>, ptr %bp9, align 16
  %st_sc = extractelement <4 x float> %nv_par, i32 0
  %p_abs_fac = extractelement <4 x float> %nv_par, i32 2
  %inv_dgx = extractelement <4 x float> %vinv_dg, i32 0
  %inv_dgy = extractelement <4 x float> %vinv_dg, i32 1
  %inv_dgz = extractelement <4 x float> %vinv_dg, i32 2

  %pabs_pos = fcmp ogt float %p_abs_fac, 0.0
  %iru_pos = fcmp ogt float %inv_ru_avg, 0.0
  %iru_abs = call float @llvm.fabs.f32(float %inv_ru_avg)
  %iru_fin = fcmp olt float %iru_abs, 0x7FF0000000000000
  %em0 = and i1 %want_em, %has_tg
  %em1 = and i1 %lsc_pos, %pabs_pos
  %em2 = and i1 %iru_pos, %iru_fin
  %em01 = and i1 %em0, %em1
  %emit_on = and i1 %em01, %em2
  %emit_base = fmul float %lscale, %inv_ru_avg
  %use_at = icmp ne ptr %acc_t, null
  %L_init = load <4 x float>, ptr %io_L, align 16

  %bp0 = extractvalue %struct.Bounds3f %bnd, 0
  %b0x = extractvalue %struct.Vec3f %bp0, 0
  %b0y = extractvalue %struct.Vec3f %bp0, 1
  %b0z = extractvalue %struct.Vec3f %bp0, 2

  %ox_m = extractvalue %struct.Vec3f %ro_m, 0
  %oy_m = extractvalue %struct.Vec3f %ro_m, 1
  %oz_m = extractvalue %struct.Vec3f %ro_m, 2
  %dx_m = extractvalue %struct.Vec3f %rd_m, 0
  %dy_m = extractvalue %struct.Vec3f %rd_m, 1
  %dz_m = extractvalue %struct.Vec3f %rd_m, 2

  %off0 = fsub float %ox_m, %b0x
  %off1 = fsub float %oy_m, %b0y
  %off2 = fsub float %oz_m, %b0z
  %go0 = fmul float %off0, %inv_dgx
  %go1 = fmul float %off1, %inv_dgy
  %go2 = fmul float %off2, %inv_dgz
  %gd0_r = fmul float %dx_m, %inv_dgx
  %gd1_r = fmul float %dy_m, %inv_dgy
  %gd2_r = fmul float %dz_m, %inv_dgz
  %gi0 = call float @llvm.fmuladd.f32(float %t0, float %gd0_r, float %go0)
  %gi1 = call float @llvm.fmuladd.f32(float %t0, float %gd1_r, float %go1)
  %gi2 = call float @llvm.fmuladd.f32(float %t0, float %gd2_r, float %go2)

  %z0 = fcmp ueq float %gd0_r, 0.0
  %z1 = fcmp ueq float %gd1_r, 0.0
  %z2 = fcmp ueq float %gd2_r, 0.0
  %gd0 = select i1 %z0, float 0.0, float %gd0_r
  %gd1 = select i1 %z1, float 0.0, float %gd1_r
  %gd2 = select i1 %z2, float 0.0, float %gd2_r
  %gds0 = select i1 %z0, float 1.0, float %gd0
  %gds1 = select i1 %z1, float 1.0, float %gd1
  %gds2 = select i1 %z2, float 1.0, float %gd2
  %vgd0 = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float %gds0, i32 0
  %vgd1 = insertelement <4 x float> %vgd0, float %gds1, i32 1
  %vgd = insertelement <4 x float> %vgd1, float %gds2, i32 2
  %vinv_gd = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %vgd
  %inv_gd0 = extractelement <4 x float> %vinv_gd, i32 0
  %inv_gd1 = extractelement <4 x float> %vinv_gd, i32 1
  %inv_gd2 = extractelement <4 x float> %vinv_gd, i32 2

  %gv0 = fmul float %gi0, 64.0
  %gv1 = fmul float %gi1, 64.0
  %gv2 = fmul float %gi2, 64.0
  %gfl0 = call float @llvm.floor.f32(float %gv0)
  %gfl1 = call float @llvm.floor.f32(float %gv1)
  %gfl2 = call float @llvm.floor.f32(float %gv2)
  %vx_0 = call i32 @safe_fptosi_range(float %gfl0, float 0.0, float 63.0, float 0.0)
  %vy_0 = call i32 @safe_fptosi_range(float %gfl1, float 0.0, float 63.0, float 0.0)
  %vz_0 = call i32 @safe_fptosi_range(float %gfl2, float 0.0, float 63.0, float 0.0)

  %aig0 = call float @llvm.fabs.f32(float %inv_gd0)
  %aig1 = call float @llvm.fabs.f32(float %inv_gd1)
  %aig2 = call float @llvm.fabs.f32(float %inv_gd2)
  %dt0_r = fmul float %aig0, 0.015625
  %dt1_r = fmul float %aig1, 0.015625
  %dt2_r = fmul float %aig2, 0.015625
  %dt0 = select i1 %z0, float 0x7FF0000000000000, float %dt0_r
  %dt1 = select i1 %z1, float 0x7FF0000000000000, float %dt1_r
  %dt2 = select i1 %z2, float 0x7FF0000000000000, float %dt2_r
  %vdt0 = insertelement <4 x float> zeroinitializer, float %dt0, i32 0
  %vdt1 = insertelement <4 x float> %vdt0, float %dt1, i32 1
  %v_dt = insertelement <4 x float> %vdt1, float %dt2, i32 2

  %pd0 = fcmp oge float %gd0, 0.0
  %pd1 = fcmp oge float %gd1, 0.0
  %pd2 = fcmp oge float %gd2, 0.0
  %vxp1 = add i32 %vx_0, 1
  %vyp1 = add i32 %vy_0, 1
  %vzp1 = add i32 %vz_0, 1
  %nv0 = select i1 %pd0, i32 %vxp1, i32 %vx_0
  %nv1 = select i1 %pd1, i32 %vyp1, i32 %vy_0
  %nv2 = select i1 %pd2, i32 %vzp1, i32 %vz_0
  %nvf0 = sitofp i32 %nv0 to float
  %nvf1 = sitofp i32 %nv1 to float
  %nvf2 = sitofp i32 %nv2 to float
  %nvp0 = fmul float %nvf0, 0.015625
  %nvp1 = fmul float %nvf1, 0.015625
  %nvp2 = fmul float %nvf2, 0.015625
  %dnv0 = fsub float %nvp0, %gi0
  %dnv1 = fsub float %nvp1, %gi1
  %dnv2 = fsub float %nvp2, %gi2
  %tc0_nz = call float @llvm.fmuladd.f32(float %dnv0, float %inv_gd0, float %t0)
  %tc1_nz = call float @llvm.fmuladd.f32(float %dnv1, float %inv_gd1, float %t0)
  %tc2_nz = call float @llvm.fmuladd.f32(float %dnv2, float %inv_gd2, float %t0)
  %nt0_0 = select i1 %z0, float 0x7FF0000000000000, float %tc0_nz
  %nt1_0 = select i1 %z1, float 0x7FF0000000000000, float %tc1_nz
  %nt2_0 = select i1 %z2, float 0x7FF0000000000000, float %tc2_nz
  %vnt0_0 = insertelement <4 x float> poison, float %nt0_0, i32 0
  %vnt0_1 = insertelement <4 x float> %vnt0_0, float %nt1_0, i32 1
  %vnt0_2 = insertelement <4 x float> %vnt0_1, float %nt2_0, i32 2
  %v_nt_0 = insertelement <4 x float> %vnt0_2, float %t1, i32 3

  %st0 = select i1 %pd0, i32 1, i32 -1
  %st1 = select i1 %pd1, i32 1, i32 -1
  %st2 = select i1 %pd2, i32 1, i32 -1
  %lm0 = select i1 %pd0, i32 64, i32 -1
  %lm1 = select i1 %pd1, i32 64, i32 -1
  %lm2 = select i1 %pd2, i32 64, i32 -1

  %nc0 = load <4 x float>, ptr %bp10, align 16
  %nc1 = load <4 x float>, ptr %bp11, align 16
  %nc2 = load <4 x float>, ptr %bp12, align 16
  %nb = load <4 x float>, ptr %bp13, align 16
  %vox = call <4 x float> @splat4(float %ox_m)
  %voy = call <4 x float> @splat4(float %oy_m)
  %voz = call <4 x float> @splat4(float %oz_m)
  %iro_a = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %voz, <4 x float> %nc2, <4 x float> %nb)
  %iro_b = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %voy, <4 x float> %nc1, <4 x float> %iro_a)
  %v_iro = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vox, <4 x float> %nc0, <4 x float> %iro_b)
  %vdx = call <4 x float> @splat4(float %dx_m)
  %vdy = call <4 x float> @splat4(float %dy_m)
  %vdz = call <4 x float> @splat4(float %dz_m)
  %ird_a = fmul <4 x float> %vdz, %nc2
  %ird_b = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdy, <4 x float> %nc1, <4 x float> %ird_a)
  %v_ird = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vdx, <4 x float> %nc0, <4 x float> %ird_b)

  %rng_sp = getelementptr inbounds %struct.LmlRng, ptr %rng, i64 0, i32 0
  %rng_ip = getelementptr inbounds %struct.LmlRng, ptr %rng, i64 0, i32 1
  %rng_st0 = load i64, ptr %rng_sp, align 8
  %rng_inc = load i64, ptr %rng_ip, align 8
  br label %dda_loop

dda_loop:
  %cur_tmin = phi float [ %t0, %setup_regs ], [ %tmin_n, %dda_skip_cont ], [ %tmin_n, %in_exit_cont ]
  %vx = phi i32 [ %vx_0, %setup_regs ], [ %vx_n, %dda_skip_cont ], [ %vx_n, %in_exit_cont ]
  %vy = phi i32 [ %vy_0, %setup_regs ], [ %vy_n, %dda_skip_cont ], [ %vy_n, %in_exit_cont ]
  %vz = phi i32 [ %vz_0, %setup_regs ], [ %vz_n, %dda_skip_cont ], [ %vz_n, %in_exit_cont ]
  %v_nt = phi <4 x float> [ %v_nt_0, %setup_regs ], [ %v_nt_n, %dda_skip_cont ], [ %v_nt_n, %in_exit_cont ]
  %rl_s = phi float [ 1.0, %setup_regs ], [ %rl_s, %dda_skip_cont ], [ %rl_in, %in_exit_cont ]
  %u_s = phi float [ %u_init, %setup_regs ], [ %u_s, %dda_skip_cont ], [ %u_next, %in_exit_cont ]
  %rng_s = phi i64 [ %rng_st0, %setup_regs ], [ %rng_s, %dda_skip_cont ], [ %rng_in_1, %in_exit_cont ]
  %L_s = phi <4 x float> [ %L_init, %setup_regs ], [ %L_s, %dda_skip_cont ], [ %L_in, %in_exit_cont ]

  %t1_l = extractelement <4 x float> %v_nt, i32 3
  %vx_oob = icmp uge i32 %vx, 64
  %vy_oob = icmp uge i32 %vy, 64
  %vz_oob = icmp uge i32 %vz, 64
  %t_done = fcmp uge float %cur_tmin, %t1_l
  %vo0 = or i1 %vx_oob, %vy_oob
  %vo1 = or i1 %vz_oob, %t_done
  %vo_oob = or i1 %vo0, %vo1
  br i1 %vo_oob, label %done_unsc, label %dda_step

dda_step:
  %nt0 = extractelement <4 x float> %v_nt, i32 0
  %nt1 = extractelement <4 x float> %v_nt, i32 1
  %nt2 = extractelement <4 x float> %v_nt, i32 2
  %c01 = fcmp olt float %nt0, %nt1
  %c02 = fcmp olt float %nt0, %nt2
  %c12 = fcmp olt float %nt1, %nt2
  %is_ax0 = and i1 %c01, %c02
  %not_c01 = xor i1 %c01, true
  %is_ax1 = and i1 %not_c01, %c12
  %is_ax01 = or i1 %is_ax0, %is_ax1
  %is_ax2 = xor i1 %is_ax01, true

  %nt_12 = select i1 %is_ax1, float %nt1, float %nt2
  %nt_sel = select i1 %is_ax0, float %nt0, float %nt_12
  %texit = call float @llvm.minnum.f32(float %t1_l, float %nt_sel)

  %gidx0 = shl nuw nsw i32 %vz, 12
  %gidx1 = shl nuw nsw i32 %vy, 6
  %gidx2 = or i32 %gidx0, %gidx1
  %gidx = or i32 %gidx2, %vx
  %g64 = zext nneg i32 %gidx to i64
  %gp = getelementptr inbounds float, ptr %maj_grid, i64 %g64
  %maj_d = load float, ptr %gp, align 4

  %vx_p = add nsw i32 %vx, %st0
  %vy_p = add nsw i32 %vy, %st1
  %vz_p = add nsw i32 %vz, %st2
  %vx_n = select i1 %is_ax0, i32 %vx_p, i32 %vx
  %vy_n = select i1 %is_ax1, i32 %vy_p, i32 %vy
  %vz_n = select i1 %is_ax2, i32 %vz_p, i32 %vz

  %v_nt_p = fadd <4 x float> %v_nt, %v_dt
  %vm0 = insertelement <4 x i1> zeroinitializer, i1 %is_ax0, i32 0
  %vm1 = insertelement <4 x i1> %vm0, i1 %is_ax1, i32 1
  %vmask = insertelement <4 x i1> %vm1, i1 %is_ax2, i32 2
  %v_nt_n = select <4 x i1> %vmask, <4 x float> %v_nt_p, <4 x float> %v_nt

  %hl0 = icmp eq i32 %vx_p, %lm0
  %hl1 = icmp eq i32 %vy_p, %lm1
  %hl2 = icmp eq i32 %vz_p, %lm2
  %hm0 = and i1 %is_ax0, %hl0
  %hm1 = and i1 %is_ax1, %hl1
  %hm2 = and i1 %is_ax2, %hl2
  %hm01 = or i1 %hm0, %hm1
  %hit_lim = or i1 %hm01, %hm2

  %past = fcmp uge float %nt_sel, %t1_l
  %stop = or i1 %past, %hit_lim
  %tmin_n = select i1 %stop, float %t1_l, float %texit

  %sigma_maj = fmul float %st_sc, %maj_d
  %has_maj = fcmp ogt float %sigma_maj, 0.0
  %has_len = fcmp olt float %cur_tmin, %texit
  %run_vox = and i1 %has_maj, %has_len
  br i1 %run_vox, label %vox_prep, label %dda_skip

dda_skip:
  br i1 %stop, label %done_unsc, label %dda_skip_cont

dda_skip_cont:
  br label %dda_loop

vox_prep:
  %inv_maj_d = fdiv float 1.0, %maj_d
  br label %in_loop

in_loop:
  %t_cur = phi float [ %cur_tmin, %vox_prep ], [ %t_next, %step_cont ]
  %rl_in = phi float [ %rl_s, %vox_prep ], [ %rl_next, %step_cont ]
  %u_in = phi float [ %u_s, %vox_prep ], [ %u_next, %step_cont ]
  %rng_in = phi i64 [ %rng_s, %vox_prep ], [ %rng_in_2, %step_cont ]
  %L_in = phi <4 x float> [ %L_s, %vox_prep ], [ %L_next, %step_cont ]

  %dt_step = call float @pbrt_sample_exponential(float %u_in, float %sigma_maj)
  %t_next = fadd float %t_cur, %dt_step
  %rng1_p = call { float, i64 } @pcg32_step_f32(i64 %rng_in, i64 %rng_inc)
  %u_next = extractvalue { float, i64 } %rng1_p, 0
  %rng_in_1 = extractvalue { float, i64 } %rng1_p, 1
  %in_seg = fcmp olt float %t_next, %texit
  br i1 %in_seg, label %sample_d, label %in_exit

in_exit:
  br i1 %stop, label %done_unsc_in, label %in_exit_cont

in_exit_cont:
  br label %dda_loop

sample_d:
  %vt = call <4 x float> @splat4(float %t_next)
  %vpos = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vt, <4 x float> %v_ird, <4 x float> %v_iro)
  %d = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr %acc_d, ptr %dgrid, ptr %data, i64 %dsz, <4 x float> %vpos)
  %rng2_p = call { float, i64 } @pcg32_step_f32(i64 %rng_in_1, i64 %rng_inc)
  %u_ev = extractvalue { float, i64 } %rng2_p, 0
  %rng_in_2 = extractvalue { float, i64 } %rng2_p, 1
  %d_pos = fcmp ogt float %d, 0.0
  br i1 %d_pos, label %chk_em_step, label %step_cont

chk_em_step:
  br i1 %emit_on, label %eval_temp, label %eval_ev

eval_temp:
  %pmx = call float @llvm.fmuladd.f32(float %t_next, float %dx_m, float %ox_m)
  %pmy = call float @llvm.fmuladd.f32(float %t_next, float %dy_m, float %oy_m)
  %pmz = call float @llvm.fmuladd.f32(float %t_next, float %dz_m, float %oz_m)
  %pm0 = insertvalue %struct.Vec3f poison, float %pmx, 0
  %pm1 = insertvalue %struct.Vec3f %pm0, float %pmy, 1
  %pm = insertvalue %struct.Vec3f %pm1, float %pmz, 2
  br i1 %use_at, label %temp_cached, label %temp_cold

temp_cached:
  %idx_t = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %tgrid, %struct.Vec3f %pm)
  %t_raw_c = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc_t, %struct.Vec3f %idx_t)
  br label %temp_eval

temp_cold:
  %t_raw_u = call float @pbrt_nanovdb_sample_trilinear_world(ptr %tgrid, %struct.Vec3f %pm)
  br label %temp_eval

temp_eval:
  %t_raw = phi float [ %t_raw_c, %temp_cached ], [ %t_raw_u, %temp_cold ]
  %t_adj0 = fsub float %t_raw, %toff
  %t_adj = fmul float %t_adj0, %tsc
  %is_hot = fcmp ogt float %t_adj, 100.0
  br i1 %is_hot, label %temp_bb, label %eval_ev

temp_bb:
  %bb = call <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float %t_adj)
  %d_norm = fmul float %d, %inv_maj_d
  %p_abs_em = fmul float %p_abs_fac, %d_norm
  %w_em = fmul float %p_abs_em, %emit_base
  %vw_em = call <4 x float> @splat4(float %w_em)
  %em_b = fmul <4 x float> %beta, %bb
  %em_add = fmul <4 x float> %em_b, %vw_em
  %L_em = fadd <4 x float> %L_in, %em_add
  br label %eval_ev

eval_ev:
  %L_ev = phi <4 x float> [ %L_in, %chk_em_step ], [ %L_in, %temp_eval ], [ %L_em, %temp_bb ]
  %sn_d = fsub float %maj_d, %d
  %can_null = fcmp ogt float %sn_d, 0.0
  %scale_d = select i1 %can_null, float %maj_d, float %d
  %u_sc_d = fmul float %u_ev, %scale_d
  %ge_d = fcmp oge float %u_sc_d, %d
  %is_null = and i1 %can_null, %ge_d
  br i1 %is_null, label %upd_null, label %chk_abs

chk_abs:
  %abs_thr = fmul float %p_abs_fac, %d
  %is_abs = fcmp olt float %u_sc_d, %abs_thr
  %not_abs = xor i1 %is_abs, true
  %has_sca = fcmp olt float %p_abs_fac, 1.0
  %do_sca = and i1 %not_abs, %has_sca
  br i1 %do_sca, label %ret_sca, label %ret_abs

upd_null:
  %rl_fac = fdiv float %maj_d, %sn_d
  %rl_nz = fmul float %rl_in, %rl_fac
  %rl_abs = call float @llvm.fabs.f32(float %rl_nz)
  %rl_fin = fcmp olt float %rl_abs, 0x7FF0000000000000
  br i1 %rl_fin, label %step_cont, label %ret_abs

step_cont:
  %rl_next = phi float [ %rl_in, %sample_d ], [ %rl_nz, %upd_null ]
  %L_next = phi <4 x float> [ %L_in, %sample_d ], [ %L_ev, %upd_null ]
  br label %in_loop

ret_sca:
  store <4 x float> %L_ev, ptr %io_L, align 16
  store i64 %rng_in_2, ptr %rng_sp, align 8
  %f8 = getelementptr inbounds %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %g = load float, ptr %f8, align 4
  store float %t_next, ptr %out_t, align 4
  store float %rl_in, ptr %out_rl_scale, align 4
  store float %g, ptr %out_g, align 4
  ret i32 1

ret_abs:
  store <4 x float> %L_ev, ptr %io_L, align 16
  store i64 %rng_in_2, ptr %rng_sp, align 8
  ret i32 2

done_unsc_in:
  store <4 x float> %L_in, ptr %io_L, align 16
  store i64 %rng_in_1, ptr %rng_sp, align 8
  store float %rl_in, ptr %out_rl_scale, align 4
  ret i32 0

done_unsc:
  store <4 x float> %L_s, ptr %io_L, align 16
  store i64 %rng_s, ptr %rng_sp, align 8
  store float %rl_s, ptr %out_rl_scale, align 4
  ret i32 0
}
