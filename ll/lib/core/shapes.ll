; lib/core/shapes.ll -- TriangleMesh geometry, watertight Woop-Benthin-Wald
; ray-triangle intersection (pbrt_tri_intersect / pbrt_tri_intersect_p),
; Bounds3f computation, triangle area, and uniform area sampling.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
; 0:n_verts, 1:n_tris, 2:P (float* 3*nv), 3:N (float* 3*nv or null),
; 4:UV (float* 2*nv or null), 5:indices (i32* 3*nt),
; 6:mat_id, 7:base area light ID (-1 if none), 8:reverse_orient (bit 0) | ((alpha_tex_id + 1) << 1),
; 9:inside_med_id (-1 if vacuum), 10:outside_med_id (-1 if vacuum)
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
; Analytic shape: 0:kind (0=Sphere, 1=Disk, 2=Cylinder, 3=BilinearPatch),
; 1:renderFromObject (Transform), 2..7:p0..p5, 8:extra_ptr,
; 9:mat_id, 10:area_light_id, 11:reverse_orient, 12:swaps_handedness,
; 13:inside_med_id, 14:outside_med_id
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}

declare float @llvm.fabs.f32(float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.sqrt.f32(float)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare double @llvm.fabs.f64(double)
declare float @llvm.fma.f32(float, float, float)
declare float @llvm.fmuladd.f32(float, float, float)
declare i1 @llvm.expect.i1(i1, i1)
declare float @pbrt_gamma(i32) memory(none)
declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)
declare %struct.Vec3f @pbrt_scaled_cross(%struct.Vec3f, %struct.Vec3f, ptr) nounwind memory(argmem: write)
declare %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_project_axis(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, i32, float, float) nounwind memory(none)
declare i1 @pbrt_nondegenerate(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_clampf(float, float, float) memory(none)
declare { float, float } @pbrt_sincos(float) nounwind memory(none)
declare float @lml_safe_sqrtf(float) memory(none)
declare float @pbrt_safe_acosf(float) memory(none)
declare float @pbrt_cpu_atan2f(float, float) nounwind memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr readonly captures(none), %struct.Vec3f) memory(read)
declare i32 @lml_mat4_swaps_handedness(ptr readonly captures(none)) memory(read)
declare %struct.Bounds3f @lml_xform_apply_bounds(ptr readonly captures(none), %struct.Bounds3f) memory(read)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
; Shape interpolation and sphere refinement keep their existing contracted
; arithmetic; they are not the medium's Ray::operator()(t).
define internal %struct.Vec3f @shape_mul_add(%struct.Vec3f %o, %struct.Vec3f %d, float %t) nounwind memory(none) alwaysinline {
entry:
  %ox = extractvalue %struct.Vec3f %o, 0
  %oy = extractvalue %struct.Vec3f %o, 1
  %oz = extractvalue %struct.Vec3f %o, 2
  %dx = extractvalue %struct.Vec3f %d, 0
  %dy = extractvalue %struct.Vec3f %d, 1
  %dz = extractvalue %struct.Vec3f %d, 2
  %tx = fmul float %dx, %t
  %x = fadd float %ox, %tx
  %ty = fmul float %dy, %t
  %y = fadd float %oy, %ty
  %tz = fmul float %dz, %t
  %z = fadd float %oz, %tz
  %a = insertvalue %struct.Vec3f poison, float %x, 0
  %b = insertvalue %struct.Vec3f %a, float %y, 1
  %p = insertvalue %struct.Vec3f %b, float %z, 2
  ret %struct.Vec3f %p
}
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare { %struct.Vec3f, %struct.Vec3f } @pbrt_shading_tangents(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f) memory(none)
declare void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f, ptr captures(none), ptr captures(none)) memory(argmem: write)
declare %struct.Bounds3f @pbrt_bounds3_empty() memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f) memory(none)
declare %struct.Bounds3f @pbrt_bilinear_bounds(ptr readonly captures(none)) memory(read)
declare float @pbrt_bilinear_area(ptr readonly captures(none)) memory(read)
declare i32 @pbrt_bilinear_intersect_p(ptr readonly captures(none), %struct.Vec3f, %struct.Vec3f, float) memory(read)
declare i32 @pbrt_bilinear_intersect(ptr readonly captures(none), i32, %struct.Vec3f, %struct.Vec3f, float, ptr captures(none))

; Helper to load Vec3f at vertex index vi from float* arr
define internal %struct.Vec3f @load_v3(ptr noalias readonly captures(none) %arr, i32 %vi) nounwind memory(argmem: read) alwaysinline {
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

define internal %struct.Vec2f @load_v2(ptr noalias readonly captures(none) %arr, i32 %vi) nounwind memory(argmem: read) alwaysinline {
entry:
  %v64 = sext i32 %vi to i64
  %o0 = shl i64 %v64, 1
  %o1 = add i64 %o0, 1
  %p0 = getelementptr float, ptr %arr, i64 %o0
  %p1 = getelementptr float, ptr %arr, i64 %o1
  %u = load float, ptr %p0, align 4
  %v = load float, ptr %p1, align 4
  %r0 = insertvalue %struct.Vec2f undef, float %u, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %v, 1
  ret %struct.Vec2f %r1
}

define internal float @v3_comp(%struct.Vec3f %v, i32 %c) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %is0 = icmp eq i32 %c, 0
  %is1 = icmp eq i32 %c, 1
  %r0 = select i1 %is1, float %y, float %z
  %r = select i1 %is0, float %x, float %r0
  ret float %r
}

; ============================================================================
; Bounds & Area & Sampling
; ============================================================================

define dso_local %struct.Bounds3f @pbrt_tri_bounds(ptr readonly captures(none) %mesh, i32 %tri_idx) nounwind memory(read) {
entry:
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %P = load ptr, ptr %pp, align 8
  %idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %idx, i64 %o0
  %i1p = getelementptr i32, ptr %idx, i64 %o1
  %i2p = getelementptr i32, ptr %idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @load_v3(ptr %P, i32 %i2)
  %b0 = call %struct.Bounds3f @pbrt_bounds3_empty()
  %b1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b0, %struct.Vec3f %v0)
  %b2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b1, %struct.Vec3f %v1)
  %b3 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b2, %struct.Vec3f %v2)
  ret %struct.Bounds3f %b3
}

define dso_local [3 x %struct.Vec3f] @pbrt_tri_vertices(ptr captures(none) %mesh, i32 %tri_idx) nounwind memory(read) {
entry:
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %P = load ptr, ptr %pp, align 8
  %idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %idx, i64 %o0
  %i1p = getelementptr i32, ptr %idx, i64 %o1
  %i2p = getelementptr i32, ptr %idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @load_v3(ptr %P, i32 %i2)
  %r0 = insertvalue [3 x %struct.Vec3f] poison, %struct.Vec3f %v0, 0
  %r1 = insertvalue [3 x %struct.Vec3f] %r0, %struct.Vec3f %v1, 1
  %r = insertvalue [3 x %struct.Vec3f] %r1, %struct.Vec3f %v2, 2
  ret [3 x %struct.Vec3f] %r
}

define dso_local float @pbrt_tri_area(ptr captures(none) %mesh, i32 %tri_idx) nounwind memory(read) {
entry:
  %exponent = alloca i32, align 4
  %v = call [3 x %struct.Vec3f] @pbrt_tri_vertices(ptr %mesh, i32 %tri_idx)
  %v0 = extractvalue [3 x %struct.Vec3f] %v, 0
  %v1 = extractvalue [3 x %struct.Vec3f] %v, 1
  %v2 = extractvalue [3 x %struct.Vec3f] %v, 2
  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v0)
  %e2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %v0)
  %cr = call %struct.Vec3f @pbrt_scaled_cross(%struct.Vec3f %e1, %struct.Vec3f %e2, ptr %exponent)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %cr)
  %half_length = fmul float 0.5, %len
  %power = load i32, ptr %exponent, align 4
  %area = call float @pbrt_cpu_ldexpf(float %half_length, i32 %power)
  ret float %area
}

; Uniformly sample point on triangle; writes *out_p, *out_n, and (if non-null) *out_uv; returns area PDF = 1 / area
define dso_local float @pbrt_tri_sample_area_uv(ptr readonly captures(none) %mesh, i32 %tri_idx, %struct.Vec2f %u, ptr writeonly captures(none) %out_p, ptr writeonly captures(none) %out_n, ptr writeonly captures(none) %out_uv) nounwind memory(read, argmem: readwrite) {
entry:
  %b = call %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f %u)
  %area = call float @pbrt_tri_point_uv(ptr %mesh, i32 %tri_idx, %struct.Vec3f %b, ptr %out_p, ptr %out_n, ptr %out_uv, ptr null)
  %az = fcmp ule float %area, 0.0
  %inv_a = fdiv float 1.0, %area
  %pdf = select i1 %az, float 0.0, float %inv_a
  ret float %pdf
}

; gamma(n) times the sum of absolute weighted positions. Do not take
; abs after summing: vertex terms can cancel even at a nonzero error.
define internal %struct.Vec3f @triangle_point_error(%struct.Vec3f %s0, %struct.Vec3f %s1, %struct.Vec3f %s2, i32 %n) nounwind memory(none) alwaysinline {
entry:
  %gamma = call float @pbrt_gamma(i32 %n)
  %s0x = extractvalue %struct.Vec3f %s0, 0
  %s0y = extractvalue %struct.Vec3f %s0, 1
  %s0z = extractvalue %struct.Vec3f %s0, 2
  %s1x = extractvalue %struct.Vec3f %s1, 0
  %s1y = extractvalue %struct.Vec3f %s1, 1
  %s1z = extractvalue %struct.Vec3f %s1, 2
  %s2x = extractvalue %struct.Vec3f %s2, 0
  %s2y = extractvalue %struct.Vec3f %s2, 1
  %s2z = extractvalue %struct.Vec3f %s2, 2
  %as0x = call float @llvm.fabs.f32(float %s0x)
  %as1x = call float @llvm.fabs.f32(float %s1x)
  %as2x = call float @llvm.fabs.f32(float %s2x)
  %ax01 = fadd float %as0x, %as1x
  %ax = fadd float %ax01, %as2x
  %ex = fmul float %gamma, %ax
  %as0y = call float @llvm.fabs.f32(float %s0y)
  %as1y = call float @llvm.fabs.f32(float %s1y)
  %as2y = call float @llvm.fabs.f32(float %s2y)
  %ay01 = fadd float %as0y, %as1y
  %ay = fadd float %ay01, %as2y
  %ey = fmul float %gamma, %ay
  %as0z = call float @llvm.fabs.f32(float %s0z)
  %as1z = call float @llvm.fabs.f32(float %s1z)
  %as2z = call float @llvm.fabs.f32(float %s2z)
  %az01 = fadd float %as0z, %as1z
  %az = fadd float %az01, %as2z
  %ez = fmul float %gamma, %az
  %pErr = call %struct.Vec3f @pbrt_vec3_make(float %ex, float %ey, float %ez)
  ret %struct.Vec3f %pErr
}

; When present, face IDs immediately follow the 3*n_tris vertex indices.
define dso_local i1 @pbrt_tri_has_faces(ptr readonly captures(none) %mesh) nounwind alwaysinline memory(argmem: read) {
entry:
  %order_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 11
  %order = load i32, ptr %order_p, align 4
  %mapped = icmp slt i32 %order, 0
  ret i1 %mapped
}

; Geometry-only callers use raw local IDs. Parsed meshes without a face map
; use the default Ptex face 0, independent of tessellation and BVH order.
define dso_local i32 @pbrt_tri_face_index(ptr readonly captures(none) %mesh, i32 %tri) nounwind alwaysinline memory(read) {
entry:
  %order_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 11
  %order = load i32, ptr %order_p, align 4
  %mapped = icmp slt i32 %order, 0
  br i1 %mapped, label %lookup, label %fallback

lookup:
  %nt_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %nt = load i32, ptr %nt_p, align 4
  %idx_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %idx = load ptr, ptr %idx_p, align 8
  %nt64 = zext i32 %nt to i64
  %tri64 = zext i32 %tri to i64
  %first = mul i64 %nt64, 3
  %off = add i64 %first, %tri64
  %id_p = getelementptr i32, ptr %idx, i64 %off
  %id = load i32, ptr %id_p, align 4
  ret i32 %id

fallback:
  %raw = icmp eq i32 %order, 0
  %default = select i1 %raw, i32 %tri, i32 0
  ret i32 %default
}

; The two sampling laws share point, geometric normal and alpha UVs.
; For emission, also return the interval midpoint and half-width via out_p/out_err.
; Return the face area, not its reciprocal.
define dso_local float @pbrt_tri_point_uv(ptr captures(none) %mesh, i32 %tri_idx, %struct.Vec3f %b, ptr captures(none) %out_p, ptr captures(none) %out_n, ptr captures(none) %out_uv, ptr captures(none) %out_err) nounwind memory(read, argmem: readwrite) {
entry:
  %exponent = alloca i32, align 4
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %np = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %uvp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %rp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %P = load ptr, ptr %pp, align 8
  %N = load ptr, ptr %np, align 8
  %UV = load ptr, ptr %uvp, align 8
  %idx = load ptr, ptr %ip, align 8
  %rev = load i32, ptr %rp, align 4

  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %idx, i64 %o0
  %i1p = getelementptr i32, ptr %idx, i64 %o1
  %i2p = getelementptr i32, ptr %idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @load_v3(ptr %P, i32 %i2)

  %b0 = extractvalue %struct.Vec3f %b, 0
  %b1 = extractvalue %struct.Vec3f %b, 1
  %b2 = extractvalue %struct.Vec3f %b, 2
  %s0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v0, float %b0)
  %s1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v1, float %b1)
  ; Round all three products before summing.
  %p01 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %s0, %struct.Vec3f %s1)
  %weighted2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v2, float %b2)
  %pt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p01, %struct.Vec3f %weighted2)
  %need_err = icmp ne ptr %out_err, null
  br i1 %need_err, label %bounds, label %point
bounds:
  ; The radius uses a reconstructed weight, not the sampled b2.
  %one_b0 = fsub float 1.0, %b0
  %weight = fsub float %one_b0, %b1
  %s2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v2, float %weight)
  %rad = call %struct.Vec3f @triangle_point_error(%struct.Vec3f %s0, %struct.Vec3f %s1, %struct.Vec3f %s2, i32 6)
  %interval = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %pt, %struct.Vec3f %rad)
  %mid = extractvalue { %struct.Vec3f, %struct.Vec3f } %interval, 0
  %err = extractvalue { %struct.Vec3f, %struct.Vec3f } %interval, 1
  store %struct.Vec3f %err, ptr %out_err, align 4
  br label %point
point:
  %sample_p = phi %struct.Vec3f [ %pt, %entry ], [ %mid, %bounds ]
  store %struct.Vec3f %sample_p, ptr %out_p, align 4

  %want_uv = icmp ne ptr %out_uv, null
  br i1 %want_uv, label %do_uv, label %after_uv
do_uv:
  %has_uv = icmp ne ptr %UV, null
  br i1 %has_uv, label %interp_uv, label %def_uv
interp_uv:
  %i0_64 = sext i32 %i0 to i64
  %i1_64 = sext i32 %i1 to i64
  %i2_64 = sext i32 %i2 to i64
  %u0_off = shl i64 %i0_64, 1
  %u1_off = shl i64 %i1_64, 1
  %u2_off = shl i64 %i2_64, 1
  %uv0_p = getelementptr float, ptr %UV, i64 %u0_off
  %uv0_v = getelementptr float, ptr %uv0_p, i64 1
  %uv1_p = getelementptr float, ptr %UV, i64 %u1_off
  %uv1_v = getelementptr float, ptr %uv1_p, i64 1
  %uv2_p = getelementptr float, ptr %UV, i64 %u2_off
  %uv2_v = getelementptr float, ptr %uv2_p, i64 1
  %tu0 = load float, ptr %uv0_p, align 4
  %tv0 = load float, ptr %uv0_v, align 4
  %tu1 = load float, ptr %uv1_p, align 4
  %tv1 = load float, ptr %uv1_v, align 4
  %tu2 = load float, ptr %uv2_p, align 4
  %tv2 = load float, ptr %uv2_v, align 4
  %iu0 = fmul float %b0, %tu0
  %iu1.mul = fmul float %b1, %tu1
  %iu1 = fadd float %iu0, %iu1.mul
  %iu.mul = fmul float %b2, %tu2
  %iu = fadd float %iu1, %iu.mul
  %iv0 = fmul float %b0, %tv0
  %iv1.mul = fmul float %b1, %tv1
  %iv1 = fadd float %iv0, %iv1.mul
  %iv.mul = fmul float %b2, %tv2
  %iv = fadd float %iv1, %iv.mul
  %uv_r0 = insertvalue %struct.Vec2f undef, float %iu, 0
  %uv_r = insertvalue %struct.Vec2f %uv_r0, float %iv, 1
  store %struct.Vec2f %uv_r, ptr %out_uv, align 4
  br label %after_uv
def_uv:
  ; Default triangle UVs: (0,0), (1,0), (1,1) -> u = b1 + b2, v = b2
  %du = fadd float %b1, %b2
  %duv0 = insertvalue %struct.Vec2f undef, float %du, 0
  %duv = insertvalue %struct.Vec2f %duv0, float %b2, 1
  store %struct.Vec2f %duv, ptr %out_uv, align 4
  br label %after_uv
after_uv:

  %e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v0)
  %e2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %v0)
  %cr = call %struct.Vec3f @pbrt_scaled_cross(%struct.Vec3f %e1, %struct.Vec3f %e2, ptr %exponent)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %cr)
  %half_length = fmul float 0.5, %len
  %power = load i32, ptr %exponent, align 4
  %area = call float @pbrt_cpu_ldexpf(float %half_length, i32 %power)
  %gn0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %cr)
  %gn_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %gn0)
  %rev_bit = and i32 %rev, 1
  %is_rev = icmp ne i32 %rev_bit, 0
  %gn_base = select i1 %is_rev, %struct.Vec3f %gn_neg, %struct.Vec3f %gn0
  %has_n = icmp ne ptr %N, null
  br i1 %has_n, label %sample_interp_n, label %sample_done_n
sample_interp_n:
  %sn0 = call %struct.Vec3f @load_v3(ptr %N, i32 %i0)
  %sn1 = call %struct.Vec3f @load_v3(ptr %N, i32 %i1)
  %sn2 = call %struct.Vec3f @load_v3(ptr %N, i32 %i2)
  %sns0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sn0, float %b0)
  %sns1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sn1, float %b1)
  %sns2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sn2, float %b2)
  %sns01 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %sns0, %struct.Vec3f %sns1)
  %sns_raw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %sns01, %struct.Vec3f %sns2)
  %sns_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %sns_raw)
  %sns_ok = fcmp ogt float %sns_l2, 0.0
  %gn_ff = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %gn_base, %struct.Vec3f %sns_raw)
  %gn_n = select i1 %sns_ok, %struct.Vec3f %gn_ff, %struct.Vec3f %gn_base
  br label %sample_done_n
sample_done_n:
  %gn = phi %struct.Vec3f [ %gn_base, %after_uv ], [ %gn_n, %sample_interp_n ]
  store %struct.Vec3f %gn, ptr %out_n, align 4

  ret float %area
}

; Uniformly sample point on triangle; writes *out_p, *out_n, returns area PDF = 1 / area
define dso_local float @pbrt_tri_sample_area(ptr readonly captures(none) %mesh, i32 %tri_idx, %struct.Vec2f %u, ptr writeonly captures(none) %out_p, ptr writeonly captures(none) %out_n) nounwind memory(read, argmem: readwrite) {
entry:
  %pdf = call float @pbrt_tri_sample_area_uv(ptr %mesh, i32 %tri_idx, %struct.Vec2f %u, ptr %out_p, ptr %out_n, ptr null)
  ret float %pdf
}

; ============================================================================
; Watertight Woop-Benthin-Wald Ray-Triangle Intersection (matches pbrt-v4)
; ============================================================================

; Core watertight test; returns 1 on hit (writes t, b0, b1, b2), 0 on miss.
define dso_local i32 @pbrt_tri_intersect_core(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_b0, ptr writeonly captures(none) %out_b1, ptr writeonly captures(none) %out_b2) nounwind memory(argmem: write) {
entry:
  ; Translate vertices relative to ray origin
  %p0t = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v0, %struct.Vec3f %ro)
  %p1t = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %ro)
  %p2t = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %ro)

  ; Permute dimensions so kz is axis of max |rd|
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2
  %adx = call float @llvm.fabs.f32(float %dx)
  %ady = call float @llvm.fabs.f32(float %dy)
  %adz = call float @llvm.fabs.f32(float %dz)
  %y_gt_x = fcmp oge float %ady, %adx
  %k0 = select i1 %y_gt_x, i32 1, i32 0
  %m0 = select i1 %y_gt_x, float %ady, float %adx
  %z_gt_m = fcmp oge float %adz, %m0
  %kz = select i1 %z_gt_m, i32 2, i32 %k0
  %kx0 = add i32 %kz, 1
  %kx_wrap = icmp eq i32 %kx0, 3
  %kx = select i1 %kx_wrap, i32 0, i32 %kx0
  %ky0 = add i32 %kx, 1
  %ky_wrap = icmp eq i32 %ky0, 3
  %ky = select i1 %ky_wrap, i32 0, i32 %ky0

  %rdx = call float @v3_comp(%struct.Vec3f %rd, i32 %kx)
  %rdy = call float @v3_comp(%struct.Vec3f %rd, i32 %ky)
  %rdz = call float @v3_comp(%struct.Vec3f %rd, i32 %kz)
  %rdz_z = fcmp ueq float %rdz, 0.0
  %rdxy_u = fcmp uno float %rdx, %rdy
  %tm_bad = fcmp ule float %tmax, 0.0
  %rb0 = or i1 %rdz_z, %rdxy_u
  %valid = call i1 @pbrt_nondegenerate(%struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2)
  %degenerate = xor i1 %valid, true
  %rb1 = or i1 %rb0, %tm_bad
  %rb = or i1 %rb1, %degenerate
  br i1 %rb, label %miss, label %shear

shear:
  %sx = fdiv float %rdx, %rdz
  %sy = fdiv float %rdy, %rdz
  %nsx = fneg float %sx
  %nsy = fneg float %sy
  %sz = fdiv float 1.0, %rdz

  %p0x0 = call float @v3_comp(%struct.Vec3f %p0t, i32 %kx)
  %p0y0 = call float @v3_comp(%struct.Vec3f %p0t, i32 %ky)
  %p0z0 = call float @v3_comp(%struct.Vec3f %p0t, i32 %kz)
  %p1x0 = call float @v3_comp(%struct.Vec3f %p1t, i32 %kx)
  %p1y0 = call float @v3_comp(%struct.Vec3f %p1t, i32 %ky)
  %p1z0 = call float @v3_comp(%struct.Vec3f %p1t, i32 %kz)
  %p2x0 = call float @v3_comp(%struct.Vec3f %p2t, i32 %kx)
  %p2y0 = call float @v3_comp(%struct.Vec3f %p2t, i32 %ky)
  %p2z0 = call float @v3_comp(%struct.Vec3f %p2t, i32 %kz)

  %p0x.shear = fmul float %nsx, %p0z0
  %raw0x = fadd float %p0x0, %p0x.shear
  %p0y.shear = fmul float %nsy, %p0z0
  %raw0y = fadd float %p0y0, %p0y.shear
  %p1x.shear = fmul float %nsx, %p1z0
  %raw1x = fadd float %p1x0, %p1x.shear
  %p1y.shear = fmul float %nsy, %p1z0
  %raw1y = fadd float %p1y0, %p1y.shear
  %p2x.shear = fmul float %nsx, %p2z0
  %raw2x = fadd float %p2x0, %p2x.shear
  %p2y.shear = fmul float %nsy, %p2z0
  %raw2y = fadd float %p2y0, %p2y.shear

  ; Edge function coefficients e0, e1, e2 (with double-precision fallback on tie!)
  %vx0 = insertvalue %struct.Vec3f poison, float %raw0x, 0
  %vx1 = insertvalue %struct.Vec3f %vx0, float %raw1x, 1
  %vx2 = insertvalue %struct.Vec3f %vx1, float %raw2x, 2
  %axis_x = call %struct.Vec3f @pbrt_project_axis(%struct.Vec3f %vx2, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, %struct.Vec3f %ro, i32 %kx, i32 %kz, float %rdx, float %rdz)
  %p0x = extractvalue %struct.Vec3f %axis_x, 0
  %p1x = extractvalue %struct.Vec3f %axis_x, 1
  %p2x = extractvalue %struct.Vec3f %axis_x, 2
  %vy0 = insertvalue %struct.Vec3f poison, float %raw0y, 0
  %vy1 = insertvalue %struct.Vec3f %vy0, float %raw1y, 1
  %vy2 = insertvalue %struct.Vec3f %vy1, float %raw2y, 2
  %axis_y = call %struct.Vec3f @pbrt_project_axis(%struct.Vec3f %vy2, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, %struct.Vec3f %ro, i32 %ky, i32 %kz, float %rdy, float %rdz)
  %p0y = extractvalue %struct.Vec3f %axis_y, 0
  %p1y = extractvalue %struct.Vec3f %axis_y, 1
  %p2y = extractvalue %struct.Vec3f %axis_y, 2
  %e0_f = call float @pbrt_diff_of_products(float %p1x, float %p2y, float %p1y, float %p2x)
  %e1_f = call float @pbrt_diff_of_products(float %p2x, float %p0y, float %p2y, float %p0x)
  %e2_f = call float @pbrt_diff_of_products(float %p0x, float %p1y, float %p0y, float %p1x)

  %z0 = fcmp oeq float %e0_f, 0.0
  %z1 = fcmp oeq float %e1_f, 0.0
  %z2 = fcmp oeq float %e2_f, 0.0
  %z01 = or i1 %z0, %z1
  %any_z = or i1 %z01, %z2
  br i1 %any_z, label %dbl_fallback, label %edge_test

dbl_fallback:
  %d0x = fpext float %p0x to double
  %d0y = fpext float %p0y to double
  %d1x = fpext float %p1x to double
  %d1y = fpext float %p1y to double
  %d2x = fpext float %p2x to double
  %d2y = fpext float %p2y to double
  %de0 = fsub double %d1x, 0.0
  %m0a = fmul double %d1x, %d2y
  %m0b = fmul double %d1y, %d2x
  %e0_d = fsub double %m0a, %m0b
  %m1a = fmul double %d2x, %d0y
  %m1b = fmul double %d2y, %d0x
  %e1_d = fsub double %m1a, %m1b
  %m2a = fmul double %d0x, %d1y
  %m2b = fmul double %d0y, %d1x
  %e2_d = fsub double %m2a, %m2b
  %e0_fb = fptrunc double %e0_d to float
  %e1_fb = fptrunc double %e1_d to float
  %e2_fb = fptrunc double %e2_d to float
  br label %edge_test

edge_test:
  %e0 = phi float [ %e0_f, %shear ], [ %e0_fb, %dbl_fallback ]
  %e1 = phi float [ %e1_f, %shear ], [ %e1_fb, %dbl_fallback ]
  %e2 = phi float [ %e2_f, %shear ], [ %e2_fb, %dbl_fallback ]

  %lt0 = fcmp olt float %e0, 0.0
  %lt1 = fcmp olt float %e1, 0.0
  %lt2 = fcmp olt float %e2, 0.0
  %gt0 = fcmp ogt float %e0, 0.0
  %gt1 = fcmp ogt float %e1, 0.0
  %gt2 = fcmp ogt float %e2, 0.0
  %any_lt0 = or i1 %lt0, %lt1
  %any_lt = or i1 %any_lt0, %lt2
  %any_gt0 = or i1 %gt0, %gt1
  %any_gt = or i1 %any_gt0, %gt2
  %mixed = and i1 %any_lt, %any_gt
  br i1 %mixed, label %miss, label %det_chk

det_chk:
  %det0 = fadd float %e0, %e1
  %det = fadd float %det0, %e2
  %det_z = fcmp ueq float %det, 0.0
  br i1 %det_z, label %miss, label %t_chk

t_chk:
  %p0z = fmul float %sz, %p0z0
  %p1z = fmul float %sz, %p1z0
  %p2z = fmul float %sz, %p2z0
  %ts0 = fmul float %e0, %p0z
  %ts1.mul = fmul float %e1, %p1z
  %ts1 = fadd float %ts0, %ts1.mul
  %t_scaled.mul = fmul float %e2, %p2z
  %t_scaled = fadd float %ts1, %t_scaled.mul

  %det_pos = fcmp ogt float %det, 0.0
  %dt_max = fmul float %tmax, %det
  %bad_p0 = fcmp ule float %t_scaled, 0.0
  %bad_p1 = fcmp ugt float %t_scaled, %dt_max
  %bad_p = or i1 %bad_p0, %bad_p1
  %bad_n0 = fcmp uge float %t_scaled, 0.0
  %bad_n1 = fcmp ult float %t_scaled, %dt_max
  %bad_n = or i1 %bad_n0, %bad_n1
  %bad_t = select i1 %det_pos, i1 %bad_p, i1 %bad_n
  br i1 %bad_t, label %miss, label %hit

hit:
  %inv_det = fdiv float 1.0, %det
  %b0 = fmul float %e0, %inv_det
  %b1 = fmul float %e1, %inv_det
  %b2 = fmul float %e2, %inv_det
  %t = fmul float %t_scaled, %inv_det

  ; Exact pbrt-v4 conservative t > deltaT check (prevents self-hits on zero planes like y=0)
  %ap0z = call float @llvm.fabs.f32(float %p0z)
  %ap1z = call float @llvm.fabs.f32(float %p1z)
  %ap2z = call float @llvm.fabs.f32(float %p2z)
  %mz0 = call float @llvm.maxnum.f32(float %ap0z, float %ap1z)
  %maxZt = call float @llvm.maxnum.f32(float %mz0, float %ap2z)
  %g3 = call float @pbrt_gamma(i32 3)
  %deltaZ = fmul float %g3, %maxZt

  %ap0x = call float @llvm.fabs.f32(float %p0x)
  %ap1x = call float @llvm.fabs.f32(float %p1x)
  %ap2x = call float @llvm.fabs.f32(float %p2x)
  %mx0 = call float @llvm.maxnum.f32(float %ap0x, float %ap1x)
  %maxXt = call float @llvm.maxnum.f32(float %mx0, float %ap2x)

  %ap0y = call float @llvm.fabs.f32(float %p0y)
  %ap1y = call float @llvm.fabs.f32(float %p1y)
  %ap2y = call float @llvm.fabs.f32(float %p2y)
  %my0 = call float @llvm.maxnum.f32(float %ap0y, float %ap1y)
  %maxYt = call float @llvm.maxnum.f32(float %my0, float %ap2y)

  %g5 = call float @pbrt_gamma(i32 5)
  %xz = fadd float %maxXt, %maxZt
  %yz = fadd float %maxYt, %maxZt
  %deltaX = fmul float %g5, %xz
  %deltaY = fmul float %g5, %yz

  %g2 = call float @pbrt_gamma(i32 2)
  ; IntersectTriangle: multiply by gamma first, then round each term.
  %xy.first = fmul float %g2, %maxXt
  %de0_t = fmul float %xy.first, %maxYt
  %de1_t.mul = fmul float %deltaY, %maxXt
  %de1_t = fadd float %de0_t, %de1_t.mul
  %de2_t.mul = fmul float %deltaX, %maxYt
  %de2_t = fadd float %de1_t, %de2_t.mul
  %deltaE = fmul float 2.0, %de2_t

  %ae0 = call float @llvm.fabs.f32(float %e0)
  %ae1 = call float @llvm.fabs.f32(float %e1)
  %ae2 = call float @llvm.fabs.f32(float %e2)
  %me0 = call float @llvm.maxnum.f32(float %ae0, float %ae1)
  %maxE = call float @llvm.maxnum.f32(float %me0, float %ae2)

  %ez_m.first = fmul float %g3, %maxE
  %dt0 = fmul float %ez_m.first, %maxZt
  %dt1.mul = fmul float %deltaE, %maxZt
  %dt1 = fadd float %dt0, %dt1.mul
  %dt2.mul = fmul float %deltaZ, %maxE
  %dt2 = fadd float %dt1, %dt2.mul
  %dt3 = fmul float 3.0, %dt2
  %ainv = call float @llvm.fabs.f32(float %inv_det)
  %deltaT = fmul float %dt3, %ainv
  %ordinary = fcmp ogt float %t, %deltaT
  %near12 = call float @llvm.minnum.f32(float %p1z, float %p2z)
  %nearest = call float @llvm.minnum.f32(float %p0z, float %near12)
  %positive = fcmp ogt float %t, 0.0
  %in_front = fcmp ogt float %nearest, %deltaZ
  %separate = and i1 %positive, %in_front
  %accept = or i1 %ordinary, %separate
  br i1 %accept, label %hit_ok, label %miss

hit_ok:
  %predicate = icmp eq ptr %out_t, null
  br i1 %predicate, label %found, label %write
write:
  store float %t, ptr %out_t, align 4
  store float %b0, ptr %out_b0, align 4
  store float %b1, ptr %out_b1, align 4
  store float %b2, ptr %out_b2, align 4
  br label %found
found:
  ret i32 1

miss:
  ret i32 0
}

define dso_local i32 @pbrt_tri_intersect_p(ptr readonly captures(none) %mesh, i32 %tri_idx, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind memory(read) {
entry:
  %t = alloca float, align 4
  %b0 = alloca float, align 4
  %b1 = alloca float, align 4
  %b2 = alloca float, align 4
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %P = load ptr, ptr %pp, align 8
  %idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %idx, i64 %o0
  %i1p = getelementptr i32, ptr %idx, i64 %o1
  %i2p = getelementptr i32, ptr %idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @load_v3(ptr %P, i32 %i2)
  %ok = call i32 @pbrt_tri_intersect_core(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, ptr %t, ptr %b0, ptr %b1, ptr %b2)
  ret i32 %ok
}

declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)

; Compute each component of (a*x - b*y)/det with cancellation compensation.
define internal %struct.Vec3f @tri_partial(float %a, %struct.Vec3f %x, float %b, %struct.Vec3f %y, float %inv_det) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractvalue %struct.Vec3f %x, 0
  %x1 = extractvalue %struct.Vec3f %x, 1
  %x2 = extractvalue %struct.Vec3f %x, 2
  %y0 = extractvalue %struct.Vec3f %y, 0
  %y1 = extractvalue %struct.Vec3f %y, 1
  %y2 = extractvalue %struct.Vec3f %y, 2
  %n0 = call float @pbrt_diff_of_products(float %a, float %x0, float %b, float %y0)
  %n1 = call float @pbrt_diff_of_products(float %a, float %x1, float %b, float %y1)
  %n2 = call float @pbrt_diff_of_products(float %a, float %x2, float %b, float %y2)
  %numer = call %struct.Vec3f @pbrt_vec3_make(float %n0, float %n1, float %n2)
  %res = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %numer, float %inv_det)
  ret %struct.Vec3f %res
}

; Exact FP32 SoA lane. Successive coordinates are eight floats apart.
define internal %struct.Vec3f @load_tri8_vertex(ptr captures(none) %x) nounwind memory(argmem: read) alwaysinline {
entry:
  %y = getelementptr float, ptr %x, i64 8
  %z = getelementptr float, ptr %x, i64 16
  %a = load float, ptr %x, align 4
  %b = load float, ptr %y, align 4
  %c = load float, ptr %z, align 4
  %v0 = insertvalue %struct.Vec3f poison, float %a, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %b, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %c, 2
  ret %struct.Vec3f %v2
}

define dso_local void @pbrt_tri_fill_si(ptr readonly captures(none) %mesh, i32 %mesh_id, i32 %tri_idx, %struct.Vec3f %rd, float %t, float %b0, float %b1, float %b2, ptr noalias writeonly captures(none) %out_si) nounwind memory(read, argmem: readwrite) {
entry:
  tail call void @pbrt_tri_fill_si_lane(ptr %mesh, i32 %mesh_id, i32 %tri_idx, %struct.Vec3f %rd, float %t, float %b0, float %b1, float %b2, ptr %out_si, ptr null)
  ret void
}

define dso_local void @pbrt_tri_fill_si_lane(ptr readonly captures(none) %mesh, i32 %mesh_id, i32 %tri_idx, %struct.Vec3f %rd, float %t, float %b0, float %b1, float %b2, ptr noalias writeonly captures(none) %out_si, ptr captures(none) %lane) nounwind memory(read, argmem: readwrite) {
entry:
  %dpdu_a = alloca %struct.Vec3f, align 4
  %dpdv_a = alloca %struct.Vec3f, align 4

  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %np = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %uvp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %mp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %alp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %rp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %imp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %omp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  %P = load ptr, ptr %pp, align 8
  %N = load ptr, ptr %np, align 8
  %UV = load ptr, ptr %uvp, align 8
  %idx = load ptr, ptr %ip, align 8
  %mat_id = load i32, ptr %mp, align 4
  %al_base = load i32, ptr %alp, align 4
  %emissive = icmp sge i32 %al_base, 0
  %face_light = add i32 %al_base, %tri_idx
  %al_id = select i1 %emissive, i32 %face_light, i32 -1
  %rev = load i32, ptr %rp, align 4
  %in_med = load i32, ptr %imp, align 4
  %out_med = load i32, ptr %omp, align 4

  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %idx, i64 %o0
  %i1p = getelementptr i32, ptr %idx, i64 %o1
  %i2p = getelementptr i32, ptr %idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %indexed = icmp eq ptr %lane, null
  br i1 %indexed, label %from_mesh, label %from_block

from_mesh:
  %mv0 = call %struct.Vec3f @load_v3(ptr %P, i32 %i0)
  %mv1 = call %struct.Vec3f @load_v3(ptr %P, i32 %i1)
  %mv2 = call %struct.Vec3f @load_v3(ptr %P, i32 %i2)
  br label %interpolate

from_block:
  %p1x = getelementptr float, ptr %lane, i64 24
  %p2x = getelementptr float, ptr %lane, i64 48
  %pv0 = call %struct.Vec3f @load_tri8_vertex(ptr %lane)
  %pv1 = call %struct.Vec3f @load_tri8_vertex(ptr %p1x)
  %pv2 = call %struct.Vec3f @load_tri8_vertex(ptr %p2x)
  br label %interpolate

interpolate:
  %v0 = phi %struct.Vec3f [ %mv0, %from_mesh ], [ %pv0, %from_block ]
  %v1 = phi %struct.Vec3f [ %mv1, %from_mesh ], [ %pv1, %from_block ]
  %v2 = phi %struct.Vec3f [ %mv2, %from_mesh ], [ %pv2, %from_block ]
  ; Interpolate pHit and pError = gamma(7) * (|b0*v0| + |b1*v1| + |b2*v2|)
  %s0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v0, float %b0)
  %s1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v1, float %b1)
  %s2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v2, float %b2)
  %p01 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %s0, %struct.Vec3f %s1)
  %rawPoint = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p01, %struct.Vec3f %s2)

  %radius = call %struct.Vec3f @triangle_point_error(%struct.Vec3f %s0, %struct.Vec3f %s1, %struct.Vec3f %s2, i32 7)
  ; SurfaceInteraction stores the midpoint and half-width of Point3fi.
  %bounds = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %rawPoint, %struct.Vec3f %radius)
  %pHit = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 0
  %pErr = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 1

  ; Use the same two edges as Triangle::InteractionFromIntersection.
  %dp02 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v0, %struct.Vec3f %v2)
  %dp12 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v2)
  %cr = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %dp02, %struct.Vec3f %dp12)
  %gn0 = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %cr)
  %gn_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %gn0)
  %rev_bit = and i32 %rev, 1
  %is_rev = icmp ne i32 %rev_bit, 0
  %gn = select i1 %is_rev, %struct.Vec3f %gn_neg, %struct.Vec3f %gn0

  ; Shading normal ns (interpolate vertex normals if present, faceForward with gn)
  %has_n = icmp ne ptr %N, null
  br i1 %has_n, label %interp_n, label %use_gn
interp_n:
  %n0 = call %struct.Vec3f @load_v3(ptr %N, i32 %i0)
  %n1 = call %struct.Vec3f @load_v3(ptr %N, i32 %i1)
  %n2 = call %struct.Vec3f @load_v3(ptr %N, i32 %i2)
  %ns0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n0, float %b0)
  %ns1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n1, float %b1)
  %ns2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n2, float %b2)
  %ns01 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ns0, %struct.Vec3f %ns1)
  %ns_raw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ns01, %struct.Vec3f %ns2)
  %ns_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns_raw)
  %ns_ok = fcmp ogt float %ns_l2, 0.0
  ; v4 normalizes the interpolated normal with separately rounded
  ; squares and sums. Layered BSDFs hash directions in this frame.
  %ns_norm = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %ns_raw)
  %ns_c = select i1 %ns_ok, %struct.Vec3f %ns_norm, %struct.Vec3f %gn
  br label %done_n
use_gn:
  br label %done_n
done_n:
  %n0_in = phi %struct.Vec3f [ %n0, %interp_n ], [ zeroinitializer, %use_gn ]
  %n1_in = phi %struct.Vec3f [ %n1, %interp_n ], [ zeroinitializer, %use_gn ]
  %n2_in = phi %struct.Vec3f [ %n2, %interp_n ], [ zeroinitializer, %use_gn ]
  %ns = phi %struct.Vec3f [ %ns_c, %interp_n ], [ %gn, %use_gn ]
  %n_fin = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %gn, %struct.Vec3f %ns)

  ; UV interpolation (default (0,0), (1,0), (1,1) if UV == null)
  %has_uv = icmp ne ptr %UV, null
  br i1 %has_uv, label %interp_uv, label %def_uv
interp_uv:
  %uv0 = call %struct.Vec2f @load_v2(ptr %UV, i32 %i0)
  %uv1 = call %struct.Vec2f @load_v2(ptr %UV, i32 %i1)
  %uv2 = call %struct.Vec2f @load_v2(ptr %UV, i32 %i2)
  %u0 = extractvalue %struct.Vec2f %uv0, 0
  %v0u = extractvalue %struct.Vec2f %uv0, 1
  %u1 = extractvalue %struct.Vec2f %uv1, 0
  %v1u = extractvalue %struct.Vec2f %uv1, 1
  %u2 = extractvalue %struct.Vec2f %uv2, 0
  %v2u = extractvalue %struct.Vec2f %uv2, 1
  %uu0 = fmul float %b0, %u0
  %uu1.mul = fmul float %b1, %u1
  %uu1 = fadd float %uu0, %uu1.mul
  %uu.mul = fmul float %b2, %u2
  %uu = fadd float %uu1, %uu.mul
  %vv0 = fmul float %b0, %v0u
  %vv1.mul = fmul float %b1, %v1u
  %vv1 = fadd float %vv0, %vv1.mul
  %vv.mul = fmul float %b2, %v2u
  %vv = fadd float %vv1, %vv.mul
  %uva = insertvalue %struct.Vec2f undef, float %uu, 0
  %uv_i = insertvalue %struct.Vec2f %uva, float %vv, 1
  br label %done_uv
def_uv:
  %du = fadd float %b1, %b2
  %dv = fadd float %b2, 0.0
  %duva = insertvalue %struct.Vec2f undef, float %du, 0
  %uv_d = insertvalue %struct.Vec2f %duva, float %dv, 1
  br label %done_uv
done_uv:
  %uv = phi %struct.Vec2f [ %uv_i, %interp_uv ], [ %uv_d, %def_uv ]
  %c_u0 = phi float [ %u0, %interp_uv ], [ 0.0, %def_uv ]
  %c_v0 = phi float [ %v0u, %interp_uv ], [ 0.0, %def_uv ]
  %c_u1 = phi float [ %u1, %interp_uv ], [ 1.0, %def_uv ]
  %c_v1 = phi float [ %v1u, %interp_uv ], [ 0.0, %def_uv ]
  %c_u2 = phi float [ %u2, %interp_uv ], [ 1.0, %def_uv ]
  %c_v2 = phi float [ %v2u, %interp_uv ], [ 1.0, %def_uv ]

  ; UV-aligned partial derivatives dpdu, dpdv (matches pbrt-v4 Triangle::InteractionFromIntersection)
  %duv02x = fsub float %c_u0, %c_u2
  %duv02y = fsub float %c_v0, %c_v2
  %duv12x = fsub float %c_u1, %c_u2
  %duv12y = fsub float %c_v1, %c_v2
  %det_uv = call float @pbrt_diff_of_products(float %duv02x, float %duv12y, float %duv02y, float %duv12x)
  %det_abs = call float @llvm.fabs.f32(float %det_uv)
  %uv_det_ok = fcmp oge float %det_abs, f0x3089705F ; 1e-9f
  br i1 %uv_det_ok, label %uv_deriv, label %fb_deriv

uv_deriv:
  %inv_uvd = fdiv float 1.0, %det_uv
  %dpdu_uv = call %struct.Vec3f @tri_partial(float %duv12y, %struct.Vec3f %dp02, float %duv02y, %struct.Vec3f %dp12, float %inv_uvd)
  %dpdv_uv = call %struct.Vec3f @tri_partial(float %duv02x, %struct.Vec3f %dp12, float %duv12x, %struct.Vec3f %dp02, float %inv_uvd)
  %uv_cr = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %dpdu_uv, %struct.Vec3f %dpdv_uv)
  %uv_cr2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %uv_cr)
  %uv_cr_ok = fcmp ogt float %uv_cr2, 0.0
  br i1 %uv_cr_ok, label %done_deriv, label %fb_deriv

fb_deriv:
  ; v4 uses Cross(p2 - p0, p1 - p0) for the fallback frame.
  %fb_e2 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %v0)
  %fb_e1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v1, %struct.Vec3f %v0)
  %fb_cr = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %fb_e2, %struct.Vec3f %fb_e1)
  %fb_normal = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %fb_cr)
  call void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %fb_normal, ptr %dpdu_a, ptr %dpdv_a)
  %dpdu_fb = load %struct.Vec3f, ptr %dpdu_a, align 4
  %dpdv_fb = load %struct.Vec3f, ptr %dpdv_a, align 4
  br label %done_deriv

done_deriv:
  %dpdu = phi %struct.Vec3f [ %dpdu_uv, %uv_deriv ], [ %dpdu_fb, %fb_deriv ]
  %dpdv = phi %struct.Vec3f [ %dpdv_uv, %uv_deriv ], [ %dpdv_fb, %fb_deriv ]
  %wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo_n = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %wo)

  %f0 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 0
  %f1 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 1
  %f2 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 2
  %f3 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 3
  %f4 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 4
  %f5 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 5
  %f6 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 6
  %f7 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 7
  %f8 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %f9 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 9
  %f10 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 10
  %f11 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 11
  %f12 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 12
  %f13 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 13
  %f14 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 14
  store %struct.Vec3f %pHit, ptr %f0, align 4
  store %struct.Vec3f %pErr, ptr %f1, align 4
  store %struct.Vec3f %wo_n, ptr %f2, align 4
  store %struct.Vec3f %n_fin, ptr %f3, align 4
  store %struct.Vec3f %ns, ptr %f4, align 4
  store %struct.Vec3f %dpdu, ptr %f5, align 4
  store %struct.Vec3f %dpdv, ptr %f6, align 4
  %shdu_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 17
  %shdv_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 18
  store %struct.Vec3f %dpdu, ptr %shdu_p, align 4
  store %struct.Vec3f %dpdv, ptr %shdv_p, align 4
  store %struct.Vec2f %uv, ptr %f7, align 4
  store float %t, ptr %f8, align 4
  store i32 %mat_id, ptr %f9, align 4
  store i32 %al_id, ptr %f10, align 4
  ; Encode bit 30 (0x40000000) in mesh_id when triangle has vertex normals N (matches pbrt-v4 SetShadingGeometry)
  %mid_sn = or i32 %mesh_id, 1073741824
  %mid_out = select i1 %has_n, i32 %mid_sn, i32 %mesh_id
  store i32 %mid_out, ptr %f11, align 4
  %face_idx = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %tri_idx)
  store i32 %face_idx, ptr %f12, align 4
  store i32 %in_med, ptr %f13, align 4
  store i32 %out_med, ptr %f14, align 4
  %f15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  %f16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  br i1 %has_n, label %smooth_tangent, label %flat

smooth_tangent:
  ; Triangle::InteractionFromIntersection builds the shading frame once
  ; (before any instance transform), not in the bump map or the BSDF.
  ; An exponent-scaled cross is suitable only for directions. The
  ; magnitudes of these vectors matter for bump and normal mapping.
  %ts = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ns, %struct.Vec3f %dpdu)
  %ts2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ts)
  %valid_ts = fcmp ogt float %ts2, 0.0
  br i1 %valid_ts, label %smooth_ss, label %smooth_basis
smooth_ss:
  %ss = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ts, %struct.Vec3f %ns)
  %tangents = call { %struct.Vec3f, %struct.Vec3f } @pbrt_shading_tangents(%struct.Vec3f %ss, %struct.Vec3f %ts)
  %shdu = extractvalue { %struct.Vec3f, %struct.Vec3f } %tangents, 0
  %shdv = extractvalue { %struct.Vec3f, %struct.Vec3f } %tangents, 1
  store %struct.Vec3f %shdu, ptr %shdu_p, align 4
  store %struct.Vec3f %shdv, ptr %shdv_p, align 4
  br label %normal_deltas
smooth_basis:
  call void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %ns, ptr %shdu_p, ptr %shdv_p)
  br label %normal_deltas
normal_deltas:
  ; Differentiate the vertex normals, not the normalized shading normal.
  %dn02 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %n0_in, %struct.Vec3f %n2_in)
  %dn12 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %n1_in, %struct.Vec3f %n2_in)
  br i1 %uv_det_ok, label %normal_deriv, label %degenerate_uv
normal_deriv:
  %inv_dn = fdiv float 1.0, %det_uv
  %dndu = call %struct.Vec3f @tri_partial(float %duv12y, %struct.Vec3f %dn02, float %duv02y, %struct.Vec3f %dn12, float %inv_dn)
  %dndv = call %struct.Vec3f @tri_partial(float %duv02x, %struct.Vec3f %dn12, float %duv12x, %struct.Vec3f %dn02, float %inv_dn)
  store %struct.Vec3f %dndu, ptr %f15, align 4
  store %struct.Vec3f %dndv, ptr %f16, align 4
  ret void
degenerate_uv:
  ; v4 falls back to a frame in normal space if the UVs collapse.
  %dn20 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %dn02)
  %dn10 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %n1_in, %struct.Vec3f %n0_in)
  %dn = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dn20, %struct.Vec3f %dn10)
  %dn2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dn)
  %varying = fcmp ogt float %dn2, 0.0
  br i1 %varying, label %normal_frame, label %flat
normal_frame:
  call void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %dn, ptr %f15, ptr %f16)
  ret void
flat:
  store %struct.Vec3f zeroinitializer, ptr %f15, align 4
  store %struct.Vec3f zeroinitializer, ptr %f16, align 4
  ret void
}

define dso_local i32 @pbrt_tri_intersect(ptr readonly captures(none) %mesh, i32 %mesh_id, i32 %tri_idx, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias writeonly captures(none) %out_si) nounwind memory(read, argmem: readwrite) {
entry:
  %t_v = alloca float, align 4
  %b0_v = alloca float, align 4
  %b1_v = alloca float, align 4
  %b2_v = alloca float, align 4

  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %P = load ptr, ptr %pp, align 8
  %idx = load ptr, ptr %ip, align 8
  %t64 = sext i32 %tri_idx to i64
  %o0 = mul i64 %t64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %i0p = getelementptr i32, ptr %idx, i64 %o0
  %i1p = getelementptr i32, ptr %idx, i64 %o1
  %i2p = getelementptr i32, ptr %idx, i64 %o2
  %i0 = load i32, ptr %i0p, align 4
  %i1 = load i32, ptr %i1p, align 4
  %i2 = load i32, ptr %i2p, align 4
  %v0 = call %struct.Vec3f @load_v3(ptr %P, i32 %i0)
  %v1 = call %struct.Vec3f @load_v3(ptr %P, i32 %i1)
  %v2 = call %struct.Vec3f @load_v3(ptr %P, i32 %i2)

  %ok = call i32 @pbrt_tri_intersect_core(%struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, %struct.Vec3f %v0, %struct.Vec3f %v1, %struct.Vec3f %v2, ptr %t_v, ptr %b0_v, ptr %b1_v, ptr %b2_v)
  %hit = icmp ne i32 %ok, 0
  br i1 %hit, label %fill_si, label %miss

fill_si:
  %t = load float, ptr %t_v, align 4
  %b0 = load float, ptr %b0_v, align 4
  %b1 = load float, ptr %b1_v, align 4
  %b2 = load float, ptr %b2_v, align 4
  call void @pbrt_tri_fill_si(ptr %mesh, i32 %mesh_id, i32 %tri_idx, %struct.Vec3f %rd, float %t, float %b0, float %b1, float %b2, ptr %out_si)
  ret i32 1

miss:
  ret i32 0
}

; ============================================================================
; Analytic Shapes: Sphere (0), Disk (1), Cylinder (2)
; ============================================================================

define dso_local i32 @pbrt_mat4_swaps_handedness(ptr readonly captures(none) %m) nounwind memory(argmem: read) alwaysinline {
  %r = call i32 @lml_mat4_swaps_handedness(ptr %m)
  ret i32 %r
}

; Transform an object-space Bounds3f by SquareMatrix4 (via lml-ext/linalg)
define dso_local %struct.Bounds3f @pbrt_xform_apply_bounds(ptr readonly captures(none) %m, %struct.Bounds3f %b) nounwind memory(argmem: read) alwaysinline {
  %r = call %struct.Bounds3f @lml_xform_apply_bounds(ptr %m, %struct.Bounds3f %b)
  ret %struct.Bounds3f %r
}

define internal %struct.Vec3f @mat4_apply_point_affine(ptr noalias readonly captures(none) %m, %struct.Vec3f %p) nounwind memory(argmem: read) alwaysinline {
entry:
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %vp0 = insertelement <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, float %px, i32 0
  %vp1 = insertelement <4 x float> %vp0, float %py, i32 1
  %vp = insertelement <4 x float> %vp1, float %pz, i32 2
  %r0p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 0
  %r1p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 1
  %r2p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 2
  %r3p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 3
  %r0 = load <4 x float>, ptr %r0p, align 16
  %r1 = load <4 x float>, ptr %r1p, align 16
  %r2 = load <4 x float>, ptr %r2p, align 16
  %r3 = load <4 x float>, ptr %r3p, align 16
  %p0 = fmul <4 x float> %r0, %vp
  %p1 = fmul <4 x float> %r1, %vp
  %p2 = fmul <4 x float> %r2, %vp
  %a0 = shufflevector <4 x float> %p0, <4 x float> %p1, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %a1 = shufflevector <4 x float> %p0, <4 x float> %p1, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %s01 = fadd <4 x float> %a0, %a1
  %b0 = shufflevector <4 x float> %p2, <4 x float> zeroinitializer, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %b1 = shufflevector <4 x float> %p2, <4 x float> zeroinitializer, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %s23 = fadd <4 x float> %b0, %b1
  %even = shufflevector <4 x float> %s01, <4 x float> %s23, <4 x i32> <i32 0, i32 2, i32 4, i32 6>
  %odd = shufflevector <4 x float> %s01, <4 x float> %s23, <4 x i32> <i32 1, i32 3, i32 5, i32 7>
  %res4 = fadd <4 x float> %even, %odd
  %ne3 = fcmp une <4 x float> %r3, <float 0.0, float 0.0, float 0.0, float 1.0>
  %m3 = bitcast <4 x i1> %ne3 to i4
  %is_aff0 = icmp eq i4 %m3, 0
  %is_aff = call i1 @llvm.expect.i1(i1 %is_aff0, i1 true)
  br i1 %is_aff, label %ret_aff, label %proj_div
ret_aff:
  %xpf = extractelement <4 x float> %res4, i32 0
  %ypf = extractelement <4 x float> %res4, i32 1
  %zpf = extractelement <4 x float> %res4, i32 2
  %ra = call %struct.Vec3f @pbrt_vec3_make(float %xpf, float %ypf, float %zpf)
  ret %struct.Vec3f %ra
proj_div:
  %p3 = fmul <4 x float> %r3, %vp
  %w_sh1 = shufflevector <4 x float> %p3, <4 x float> poison, <4 x i32> <i32 2, i32 3, i32 0, i32 1>
  %w_s1 = fadd <4 x float> %p3, %w_sh1
  %w_sh2 = shufflevector <4 x float> %w_s1, <4 x float> poison, <4 x i32> <i32 1, i32 0, i32 3, i32 2>
  %w_s2 = fadd <4 x float> %w_s1, %w_sh2
  %wpf = extractelement <4 x float> %w_s2, i32 0
  %is1 = fcmp oeq float %wpf, 1.0
  br i1 %is1, label %ret_aff, label %do_div
do_div:
  %inv = fdiv float 1.0, %wpf
  %vinv0 = insertelement <4 x float> poison, float %inv, i32 0
  %vinv = shufflevector <4 x float> %vinv0, <4 x float> poison, <4 x i32> zeroinitializer
  %rdiv = fmul <4 x float> %res4, %vinv
  %rx = extractelement <4 x float> %rdiv, i32 0
  %ry = extractelement <4 x float> %rdiv, i32 1
  %rz = extractelement <4 x float> %rdiv, i32 2
  %rp = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %rp
}

define internal %struct.Vec3f @mat4_apply_vec_affine(ptr noalias readonly captures(none) %m, %struct.Vec3f %v) nounwind memory(argmem: read) alwaysinline {
entry:
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %vz = extractvalue %struct.Vec3f %v, 2
  %vv0 = insertelement <4 x float> zeroinitializer, float %vx, i32 0
  %vv1 = insertelement <4 x float> %vv0, float %vy, i32 1
  %vv = insertelement <4 x float> %vv1, float %vz, i32 2
  %r0p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 0
  %r1p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 1
  %r2p = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 2
  %r0 = load <4 x float>, ptr %r0p, align 16
  %r1 = load <4 x float>, ptr %r1p, align 16
  %r2 = load <4 x float>, ptr %r2p, align 16
  %p0 = fmul <4 x float> %r0, %vv
  %p1 = fmul <4 x float> %r1, %vv
  %p2 = fmul <4 x float> %r2, %vv
  %a0 = shufflevector <4 x float> %p0, <4 x float> %p1, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %a1 = shufflevector <4 x float> %p0, <4 x float> %p1, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %s01 = fadd <4 x float> %a0, %a1
  %b0 = shufflevector <4 x float> %p2, <4 x float> zeroinitializer, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %b1 = shufflevector <4 x float> %p2, <4 x float> zeroinitializer, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %s23 = fadd <4 x float> %b0, %b1
  %even = shufflevector <4 x float> %s01, <4 x float> %s23, <4 x i32> <i32 0, i32 2, i32 4, i32 6>
  %odd = shufflevector <4 x float> %s01, <4 x float> %s23, <4 x i32> <i32 1, i32 3, i32 5, i32 7>
  %res4 = fadd <4 x float> %even, %odd
  %rx = extractelement <4 x float> %res4, i32 0
  %ry = extractelement <4 x float> %res4, i32 1
  %rz = extractelement <4 x float> %res4, i32 2
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

define internal %struct.Vec3f @mat4_apply_normal_inline(ptr noalias readonly captures(none) %mi, %struct.Vec3f %n) nounwind memory(argmem: read) alwaysinline {
entry:
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %r0p = getelementptr %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 0
  %r1p = getelementptr %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 1
  %r2p = getelementptr %struct.SquareMatrix4, ptr %mi, i64 0, i32 0, i64 2
  %r0 = load <4 x float>, ptr %r0p, align 16
  %r1 = load <4 x float>, ptr %r1p, align 16
  %r2 = load <4 x float>, ptr %r2p, align 16
  %v0 = insertelement <4 x float> poison, float %nx, i32 0
  %vx = shufflevector <4 x float> %v0, <4 x float> poison, <4 x i32> zeroinitializer
  %v1 = insertelement <4 x float> poison, float %ny, i32 0
  %vy = shufflevector <4 x float> %v1, <4 x float> poison, <4 x i32> zeroinitializer
  %v2 = insertelement <4 x float> poison, float %nz, i32 0
  %vz = shufflevector <4 x float> %v2, <4 x float> poison, <4 x i32> zeroinitializer
  %p0 = fmul <4 x float> %r0, %vx
  %p1.mul = fmul <4 x float> %r1, %vy
  %p1 = fadd <4 x float> %p0, %p1.mul
  %p2.mul = fmul <4 x float> %r2, %vz
  %p2 = fadd <4 x float> %p1, %p2.mul
  %rx = extractelement <4 x float> %p2, i32 0
  %ry = extractelement <4 x float> %p2, i32 1
  %rz = extractelement <4 x float> %p2, i32 2
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

define dso_local %struct.Bounds3f @pbrt_shape_bounds(ptr readonly captures(none) %shape) nounwind memory(read) {
entry:
  %kp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  %is_bl = icmp eq i32 %kind, 3
  br i1 %is_bl, label %do_bl, label %do_std
do_bl:
  %blb = call %struct.Bounds3f @pbrt_bilinear_bounds(ptr %shape)
  ret %struct.Bounds3f %blb
do_std:
  %xfp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %m = getelementptr %struct.Transform, ptr %xfp, i64 0, i32 0
  %p0p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %p1p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %p2p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %r = load float, ptr %p0p, align 4
  %p1 = load float, ptr %p1p, align 4
  %p2 = load float, ptr %p2p, align 4
  %nr = fneg float %r
  %is_disk = icmp eq i32 %kind, 1
  %z0 = select i1 %is_disk, float %p1, float %p1
  %z1 = select i1 %is_disk, float %p1, float %p2
  %lo = call %struct.Vec3f @pbrt_vec3_make(float %nr, float %nr, float %z0)
  %hi = call %struct.Vec3f @pbrt_vec3_make(float %r, float %r, float %z1)
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %lo, 0
  %b1 = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %hi, 1
  %wb = call %struct.Bounds3f @pbrt_xform_apply_bounds(ptr %m, %struct.Bounds3f %b1)
  ret %struct.Bounds3f %wb
}

define dso_local float @pbrt_shape_area(ptr readonly captures(none) %shape) nounwind memory(read) {
entry:
  %kp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  %is_bl = icmp eq i32 %kind, 3
  br i1 %is_bl, label %do_bl_a, label %do_std_a
do_bl_a:
  %bla = call float @pbrt_bilinear_area(ptr %shape)
  ret float %bla
do_std_a:
  %p0p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %p1p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %p2p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %p3p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %r = load float, ptr %p0p, align 4
  %p1 = load float, ptr %p1p, align 4
  %p2 = load float, ptr %p2p, align 4
  %phi = load float, ptr %p3p, align 4
  %is_disk = icmp eq i32 %kind, 1
  br i1 %is_disk, label %disk_a, label %quad_a
disk_a:
  %r2 = fmul float %r, %r
  %ir2 = fmul float %p2, %p2
  %dr2 = fsub float %r2, %ir2
  %hp = fmul float 0.5, %phi
  %da = fmul float %hp, %dr2
  ret float %da
quad_a:
  %dz = fsub float %p2, %p1
  %pr = fmul float %phi, %r
  %qa = fmul float %pr, %dz
  ret float %qa
}

; v4 Sphere/Cylinder::BasicIntersect. Keep *bounds* until both roots
; have passed clipping. A midpoint on its own cannot classify a grazing ray.
%struct.Interval = type { float, float }
%struct.QuadricRoots = type { %struct.Vec3f, %struct.Vec3f, float, float, i1, i1 }
declare %struct.Interval @pbrt_interval_from_err(float, float) nounwind memory(none)
declare %struct.Interval @pbrt_interval_add(%struct.Interval, %struct.Interval) nounwind memory(none)
declare %struct.Interval @pbrt_interval_sub(%struct.Interval, %struct.Interval) nounwind memory(none)
declare %struct.Interval @pbrt_interval_mul(%struct.Interval, %struct.Interval) nounwind memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.vector.reduce.fmin.v4f32(<4 x float>)
declare float @llvm.vector.reduce.fmax.v4f32(<4 x float>)

define internal float @qi_mid(%struct.Interval %i) nounwind alwaysinline memory(none) {
entry:
  %lo = extractvalue %struct.Interval %i, 0
  %hi = extractvalue %struct.Interval %i, 1
  %s = fadd float %lo, %hi
  %m = fmul float %s, 0.5
  ret float %m
}

; A Point3fi is reconstructed from outward-rounded bounds at each space
; change. Its Error() is half their width, not the input radius.
define dso_local { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %p, %struct.Vec3f %e) nounwind memory(none) alwaysinline {
entry:
  %p0 = extractvalue %struct.Vec3f %p, 0
  %e0 = extractvalue %struct.Vec3f %e, 0
  %i0 = call %struct.Interval @pbrt_interval_from_err(float %p0, float %e0)
  %p1 = extractvalue %struct.Vec3f %p, 1
  %e1 = extractvalue %struct.Vec3f %e, 1
  %i1 = call %struct.Interval @pbrt_interval_from_err(float %p1, float %e1)
  %p2 = extractvalue %struct.Vec3f %p, 2
  %e2 = extractvalue %struct.Vec3f %e, 2
  %i2 = call %struct.Interval @pbrt_interval_from_err(float %p2, float %e2)
  %r = call { %struct.Vec3f, %struct.Vec3f } @point_intervals(%struct.Interval %i0, %struct.Interval %i1, %struct.Interval %i2)
  ret { %struct.Vec3f, %struct.Vec3f } %r
}

define internal { %struct.Vec3f, %struct.Vec3f } @point_intervals(%struct.Interval %i0, %struct.Interval %i1, %struct.Interval %i2) nounwind memory(none) alwaysinline {
entry:
  %m0 = call float @qi_mid(%struct.Interval %i0)
  %lo0 = extractvalue %struct.Interval %i0, 0
  %hi0 = extractvalue %struct.Interval %i0, 1
  %w0 = fsub float %hi0, %lo0
  %err0 = fmul float %w0, 0.5
  %m1 = call float @qi_mid(%struct.Interval %i1)
  %lo1 = extractvalue %struct.Interval %i1, 0
  %hi1 = extractvalue %struct.Interval %i1, 1
  %w1 = fsub float %hi1, %lo1
  %err1 = fmul float %w1, 0.5
  %m2 = call float @qi_mid(%struct.Interval %i2)
  %lo2 = extractvalue %struct.Interval %i2, 0
  %hi2 = extractvalue %struct.Interval %i2, 1
  %w2 = fsub float %hi2, %lo2
  %err2 = fmul float %w2, 0.5
  %mid = call %struct.Vec3f @pbrt_vec3_make(float %m0, float %m1, float %m2)
  %err = call %struct.Vec3f @pbrt_vec3_make(float %err0, float %err1, float %err2)
  %r0 = insertvalue { %struct.Vec3f, %struct.Vec3f } poison, %struct.Vec3f %mid, 0
  %r = insertvalue { %struct.Vec3f, %struct.Vec3f } %r0, %struct.Vec3f %err, 1
  ret { %struct.Vec3f, %struct.Vec3f } %r
}

; Point3fi groups the translation with z. Its error bound sums the magnitudes
; in row order and propagates the incoming error separately.
define internal { float, float } @point_interval_row(<4 x float> %row, %struct.Vec3f %p, %struct.Vec3f %e) nounwind memory(none) alwaysinline {
entry:
  %a = extractelement <4 x float> %row, i32 0
  %b = extractelement <4 x float> %row, i32 1
  %c = extractelement <4 x float> %row, i32 2
  %d = extractelement <4 x float> %row, i32 3
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %z = extractvalue %struct.Vec3f %p, 2
  %ax = fmul float %a, %x
  %by = fmul float %b, %y
  %cz = fmul float %c, %z
  %xy = fadd float %ax, %by
  %zw = fadd float %cz, %d
  %pos = fadd float %xy, %zw
  %mx = call float @llvm.fabs.f32(float %ax)
  %my = call float @llvm.fabs.f32(float %by)
  %mz = call float @llvm.fabs.f32(float %cz)
  %mw = call float @llvm.fabs.f32(float %d)
  %mxy = fadd float %mx, %my
  %mxyz = fadd float %mxy, %mz
  %mag = fadd float %mxyz, %mw
  %ex = extractvalue %struct.Vec3f %e, 0
  %ey = extractvalue %struct.Vec3f %e, 1
  %ez = extractvalue %struct.Vec3f %e, 2
  %ma = call float @llvm.fabs.f32(float %a)
  %mb = call float @llvm.fabs.f32(float %b)
  %mc = call float @llvm.fabs.f32(float %c)
  %ea = fmul float %ma, %ex
  %eb = fmul float %mb, %ey
  %ec = fmul float %mc, %ez
  %eab = fadd float %ea, %eb
  %err = fadd float %eab, %ec
  %g = call float @pbrt_gamma(i32 3)
  %gp = fadd float 1.0, %g
  %prop = fmul float %gp, %err
  %round = fmul float %g, %mag
  %radius = fadd float %prop, %round
  %r0 = insertvalue { float, float } poison, float %pos, 0
  %r = insertvalue { float, float } %r0, float %radius, 1
  ret { float, float } %r
}

define dso_local { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr captures(none) %m, %struct.Vec3f %p, %struct.Vec3f %e) nounwind memory(argmem: read) {
entry:
  %xp = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 0
  %xrow = load <4 x float>, ptr %xp, align 16
  %xpair = call { float, float } @point_interval_row(<4 x float> %xrow, %struct.Vec3f %p, %struct.Vec3f %e)
  %x = extractvalue { float, float } %xpair, 0
  %yp = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 1
  %yrow = load <4 x float>, ptr %yp, align 16
  %ypair = call { float, float } @point_interval_row(<4 x float> %yrow, %struct.Vec3f %p, %struct.Vec3f %e)
  %y = extractvalue { float, float } %ypair, 0
  %zp = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 2
  %zrow = load <4 x float>, ptr %zp, align 16
  %zpair = call { float, float } @point_interval_row(<4 x float> %zrow, %struct.Vec3f %p, %struct.Vec3f %e)
  %z = extractvalue { float, float } %zpair, 0
  %wp = getelementptr inbounds %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 3
  %wrow = load <4 x float>, ptr %wp, align 16
  %wpair = call { float, float } @point_interval_row(<4 x float> %wrow, %struct.Vec3f %p, %struct.Vec3f %e)
  %w = extractvalue { float, float } %wpair, 0
  %ex = extractvalue { float, float } %xpair, 1
  %ey = extractvalue { float, float } %ypair, 1
  %ez = extractvalue { float, float } %zpair, 1

  ; Transform::operator()(Point3fi) rounds the endpoints before any
  ; homogeneous divide. Projective division rounds them outward again.
  %ix = call %struct.Interval @pbrt_interval_from_err(float %x, float %ex)
  %iy = call %struct.Interval @pbrt_interval_from_err(float %y, float %ey)
  %iz = call %struct.Interval @pbrt_interval_from_err(float %z, float %ez)
  %affine = fcmp oeq float %w, 1.0
  br i1 %affine, label %bounds, label %project
project:
  %wi0 = insertvalue %struct.Interval poison, float %w, 0
  %wi = insertvalue %struct.Interval %wi0, float %w, 1
  %px = call %struct.Interval @qi_div(%struct.Interval %ix, %struct.Interval %wi)
  %py = call %struct.Interval @qi_div(%struct.Interval %iy, %struct.Interval %wi)
  %pz = call %struct.Interval @qi_div(%struct.Interval %iz, %struct.Interval %wi)
  br label %bounds
bounds:
  %ox = phi %struct.Interval [ %ix, %entry ], [ %px, %project ]
  %oy = phi %struct.Interval [ %iy, %entry ], [ %py, %project ]
  %oz = phi %struct.Interval [ %iz, %entry ], [ %pz, %project ]
  %r = call { %struct.Vec3f, %struct.Vec3f } @point_intervals(%struct.Interval %ox, %struct.Interval %oy, %struct.Interval %oz)
  ret { %struct.Vec3f, %struct.Vec3f } %r
}

define internal %struct.Interval @qi_sqr(%struct.Interval %i) nounwind alwaysinline memory(none) {
entry:
  %l = extractvalue %struct.Interval %i, 0
  %h = extractvalue %struct.Interval %i, 1
  %al = call float @llvm.fabs.f32(float %l)
  %ah = call float @llvm.fabs.f32(float %h)
  %m = call float @llvm.minnum.f32(float %al, float %ah)
  %n = call float @llvm.maxnum.f32(float %al, float %ah)
  %m2 = fmul float %m, %m
  %n2 = fmul float %n, %n
  %l2 = call float @lml_next_float_down(float %m2)
  %hi = call float @lml_next_float_up(float %n2)
  %neg = fcmp ole float %l, 0.0
  %pos = fcmp oge float %h, 0.0
  %cross = and i1 %neg, %pos
  %lo = select i1 %cross, float 0.0, float %l2
  %v = insertvalue %struct.Interval poison, float %lo, 0
  %r = insertvalue %struct.Interval %v, float %hi, 1
  ret %struct.Interval %r
}

define internal %struct.Interval @qi_sqrt(%struct.Interval %i) nounwind alwaysinline memory(none) {
entry:
  %l = extractvalue %struct.Interval %i, 0
  %h = extractvalue %struct.Interval %i, 1
  %lc = call float @llvm.maxnum.f32(float %l, float 0.0)
  %a = call float @llvm.sqrt.f32(float %lc)
  %b = call float @llvm.sqrt.f32(float %h)
  %down = call float @lml_next_float_down(float %a)
  %lo = call float @llvm.maxnum.f32(float %down, float 0.0)
  %hi = call float @lml_next_float_up(float %b)
  %v = insertvalue %struct.Interval poison, float %lo, 0
  %r = insertvalue %struct.Interval %v, float %hi, 1
  ret %struct.Interval %r
}

; min/max commute with a one-ULP outward step. Include all four quotients.
define internal %struct.Interval @qi_div(%struct.Interval %a, %struct.Interval %b) nounwind alwaysinline memory(none) {
entry:
  %a0 = extractvalue %struct.Interval %a, 0
  %a1 = extractvalue %struct.Interval %a, 1
  %b0 = extractvalue %struct.Interval %b, 0
  %b1 = extractvalue %struct.Interval %b, 1
  %left = fcmp ole float %b0, 0.0
  %right = fcmp oge float %b1, 0.0
  %cross = and i1 %left, %right
  %x0 = insertelement <4 x float> poison, float %a0, i32 0
  %x1 = insertelement <4 x float> %x0, float %a1, i32 1
  %y0 = insertelement <4 x float> poison, float %b0, i32 0
  %y1 = insertelement <4 x float> %y0, float %b1, i32 1
  %x = shufflevector <4 x float> %x1, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 0, i32 1>
  %y = shufflevector <4 x float> %y1, <4 x float> poison, <4 x i32> <i32 0, i32 0, i32 1, i32 1>
  %q = fdiv <4 x float> %x, %y
  %l = call float @llvm.vector.reduce.fmin.v4f32(<4 x float> %q)
  %h = call float @llvm.vector.reduce.fmax.v4f32(<4 x float> %q)
  %lo = call float @lml_next_float_down(float %l)
  %hi = call float @lml_next_float_up(float %h)
  %v = insertvalue %struct.Interval poison, float %lo, 0
  %r = insertvalue %struct.Interval %v, float %hi, 1
  %out = select i1 %cross, %struct.Interval { float f0xFF800000, float f0x7F800000 }, %struct.Interval %r
  ret %struct.Interval %out
}

define internal %struct.Interval @qi_mul(%struct.Interval %a, %struct.Interval %b) nounwind alwaysinline memory(none) {
entry:
  %a0 = extractvalue %struct.Interval %a, 0
  %a1 = extractvalue %struct.Interval %a, 1
  %b0 = extractvalue %struct.Interval %b, 0
  %b1 = extractvalue %struct.Interval %b, 1
  %az0 = fcmp oeq float %a0, 0.0
  %az1 = fcmp oeq float %a1, 0.0
  %az = and i1 %az0, %az1
  %bz0 = fcmp oeq float %b0, 0.0
  %bz1 = fcmp oeq float %b1, 0.0
  %bz = and i1 %bz0, %bz1
  %anyz = or i1 %az, %bz
  br i1 %anyz, label %ret0, label %mul
ret0:
  ret %struct.Interval zeroinitializer
mul:
  %x0 = insertelement <4 x float> poison, float %a0, i32 0
  %x1 = insertelement <4 x float> %x0, float %a1, i32 1
  %y0 = insertelement <4 x float> poison, float %b0, i32 0
  %y1 = insertelement <4 x float> %y0, float %b1, i32 1
  %x = shufflevector <4 x float> %x1, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 0, i32 1>
  %y = shufflevector <4 x float> %y1, <4 x float> poison, <4 x i32> <i32 0, i32 0, i32 1, i32 1>
  %p = fmul <4 x float> %x, %y
  %l = call float @llvm.vector.reduce.fmin.v4f32(<4 x float> %p)
  %h = call float @llvm.vector.reduce.fmax.v4f32(<4 x float> %p)
  %lo = call float @lml_next_float_down(float %l)
  %hi = call float @lml_next_float_up(float %h)
  %v = insertvalue %struct.Interval poison, float %lo, 0
  %r = insertvalue %struct.Interval %v, float %hi, 1
  ret %struct.Interval %r
}

define internal %struct.Interval @qi_scale_pos(%struct.Interval %a, float %s) nounwind alwaysinline memory(none) {
entry:
  %a0 = extractvalue %struct.Interval %a, 0
  %a1 = extractvalue %struct.Interval %a, 1
  %az0 = fcmp oeq float %a0, 0.0
  %az1 = fcmp oeq float %a1, 0.0
  %az = and i1 %az0, %az1
  br i1 %az, label %ret0, label %mul
ret0:
  ret %struct.Interval zeroinitializer
mul:
  %p0 = fmul float %a0, %s
  %p1 = fmul float %a1, %s
  %lo = call float @lml_next_float_down(float %p0)
  %hi = call float @lml_next_float_up(float %p1)
  %v = insertvalue %struct.Interval poison, float %lo, 0
  %r = insertvalue %struct.Interval %v, float %hi, 1
  ret %struct.Interval %r
}

define internal %struct.Interval @qi_scale_neg(%struct.Interval %a, float %s) nounwind alwaysinline memory(none) {
entry:
  %a0 = extractvalue %struct.Interval %a, 0
  %a1 = extractvalue %struct.Interval %a, 1
  %az0 = fcmp oeq float %a0, 0.0
  %az1 = fcmp oeq float %a1, 0.0
  %az = and i1 %az0, %az1
  br i1 %az, label %ret0, label %mul
ret0:
  ret %struct.Interval zeroinitializer
mul:
  %p0 = fmul float %a1, %s
  %p1 = fmul float %a0, %s
  %lo = call float @lml_next_float_down(float %p0)
  %hi = call float @lml_next_float_up(float %p1)
  %v = insertvalue %struct.Interval poison, float %lo, 0
  %r = insertvalue %struct.Interval %v, float %hi, 1
  ret %struct.Interval %r
}

; Transform exact world coordinates into object-space intervals. Affine
; translation contributes to the point error only, never to the vector.
define internal %struct.Interval @qi_transform(<4 x float> %row, %struct.Vec3f %p, i1 %point) nounwind alwaysinline memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %z = extractvalue %struct.Vec3f %p, 2
  %m0 = extractelement <4 x float> %row, i32 0
  %m1 = extractelement <4 x float> %row, i32 1
  %m2 = extractelement <4 x float> %row, i32 2
  %m3 = extractelement <4 x float> %row, i32 3
  %a = fmul float %m0, %x
  %b = fmul float %m1, %y
  %c = fmul float %m2, %z
  %d = select i1 %point, float %m3, float 0.0
  %ab = fadd float %a, %b
  %cd = fadd float %c, %d
  %s = fadd float %ab, %cd
  %aa = call float @llvm.fabs.f32(float %a)
  %bb = call float @llvm.fabs.f32(float %b)
  %cc = call float @llvm.fabs.f32(float %c)
  %dd = call float @llvm.fabs.f32(float %d)
  %sum2 = fadd float %aa, %bb
  %sum3 = fadd float %sum2, %cc
  %sum4 = fadd float %sum3, %dd
  %gamma = call float @pbrt_gamma(i32 3)
  %e = fmul float %gamma, %sum4
  %i = call %struct.Interval @pbrt_interval_from_err(float %s, float %e)
  ret %struct.Interval %i
}

define internal float @qi_origin_w(ptr captures(none) %mi, %struct.Vec3f %p) nounwind alwaysinline memory(argmem: read) {
entry:
  %rowp = getelementptr <4 x float>, ptr %mi, i64 3
  %row = load <4 x float>, ptr %rowp, align 4
  %pair = call { float, float } @point_interval_row(<4 x float> %row, %struct.Vec3f %p, %struct.Vec3f zeroinitializer)
  %w = extractvalue { float, float } %pair, 0
  ret float %w
}

; Point3fi rounds the endpoints before dividing. Even an affine
; transform can yield an inverse w one step away from one.
define internal %struct.Interval @qi_origin(<4 x float> %row, %struct.Vec3f %p, float %w) nounwind alwaysinline memory(none) {
entry:
  %i = call %struct.Interval @qi_transform(<4 x float> %row, %struct.Vec3f %p, i1 true)
  %unit = fcmp oeq float %w, 1.0
  br i1 %unit, label %affine, label %project
affine:
  ret %struct.Interval %i
project:
  %w0 = insertvalue %struct.Interval poison, float %w, 0
  %wi = insertvalue %struct.Interval %w0, float %w, 1
  %r = call %struct.Interval @qi_div(%struct.Interval %i, %struct.Interval %wi)
  ret %struct.Interval %r
}

define internal %struct.QuadricRoots @quadric_roots(ptr captures(none) %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %radius, float %tmax, i1 %sphere) nounwind memory(argmem: read) {
entry:
  %ow = call float @qi_origin_w(ptr %mi, %struct.Vec3f %ro)
  %rowpx = getelementptr <4 x float>, ptr %mi, i64 0
  %rowx = load <4 x float>, ptr %rowpx, align 4
  %ox = call %struct.Interval @qi_origin(<4 x float> %rowx, %struct.Vec3f %ro, float %ow)
  %dx = call %struct.Interval @qi_transform(<4 x float> %rowx, %struct.Vec3f %rd, i1 false)
  %rowpy = getelementptr <4 x float>, ptr %mi, i64 1
  %rowy = load <4 x float>, ptr %rowpy, align 4
  %oy = call %struct.Interval @qi_origin(<4 x float> %rowy, %struct.Vec3f %ro, float %ow)
  %dy = call %struct.Interval @qi_transform(<4 x float> %rowy, %struct.Vec3f %rd, i1 false)
  %rowpz = getelementptr <4 x float>, ptr %mi, i64 2
  %rowz = load <4 x float>, ptr %rowpz, align 4
  %oz = call %struct.Interval @qi_origin(<4 x float> %rowz, %struct.Vec3f %ro, float %ow)
  %dz = call %struct.Interval @qi_transform(<4 x float> %rowz, %struct.Vec3f %rd, i1 false)
  ; a = dot(d,d), b = 2 dot(d,o), c = dot(o,o) - r^2 (omit z for cylinders).
  %r0 = insertvalue %struct.Interval poison, float %radius, 0
  %r = insertvalue %struct.Interval %r0, float %radius, 1
  %ax = call %struct.Interval @qi_sqr(%struct.Interval %dx)
  %ay = call %struct.Interval @qi_sqr(%struct.Interval %dy)
  %az = call %struct.Interval @qi_sqr(%struct.Interval %dz)
  %axy = call %struct.Interval @pbrt_interval_add(%struct.Interval %ax, %struct.Interval %ay)
  %axyz = call %struct.Interval @pbrt_interval_add(%struct.Interval %axy, %struct.Interval %az)
  %a = select i1 %sphere, %struct.Interval %axyz, %struct.Interval %axy
  %odx = call %struct.Interval @qi_mul(%struct.Interval %dx, %struct.Interval %ox)
  %ody = call %struct.Interval @qi_mul(%struct.Interval %dy, %struct.Interval %oy)
  %odz = call %struct.Interval @qi_mul(%struct.Interval %dz, %struct.Interval %oz)
  %odxy = call %struct.Interval @pbrt_interval_add(%struct.Interval %odx, %struct.Interval %ody)
  %odxyz = call %struct.Interval @pbrt_interval_add(%struct.Interval %odxy, %struct.Interval %odz)
  %od = select i1 %sphere, %struct.Interval %odxyz, %struct.Interval %odxy
  %oox = call %struct.Interval @qi_sqr(%struct.Interval %ox)
  %ooy = call %struct.Interval @qi_sqr(%struct.Interval %oy)
  %ooz = call %struct.Interval @qi_sqr(%struct.Interval %oz)
  %ooxy = call %struct.Interval @pbrt_interval_add(%struct.Interval %oox, %struct.Interval %ooy)
  %ooxyz = call %struct.Interval @pbrt_interval_add(%struct.Interval %ooxy, %struct.Interval %ooz)
  %oo = select i1 %sphere, %struct.Interval %ooxyz, %struct.Interval %ooxy
  %b = call %struct.Interval @qi_scale_pos(%struct.Interval %od, float 2.0)
  %rsq = call %struct.Interval @qi_sqr(%struct.Interval %r)
  %c = call %struct.Interval @pbrt_interval_sub(%struct.Interval %oo, %struct.Interval %rsq)
  ; Evaluate the discriminant via the closest point, not b*b - 4*a*c.
  %a2 = call %struct.Interval @qi_scale_pos(%struct.Interval %a, float 2.0)
  %f = call %struct.Interval @qi_div(%struct.Interval %b, %struct.Interval %a2)
  %fdx = call %struct.Interval @qi_mul(%struct.Interval %f, %struct.Interval %dx)
  %vx = call %struct.Interval @pbrt_interval_sub(%struct.Interval %ox, %struct.Interval %fdx)
  %fdy = call %struct.Interval @qi_mul(%struct.Interval %f, %struct.Interval %dy)
  %vy = call %struct.Interval @pbrt_interval_sub(%struct.Interval %oy, %struct.Interval %fdy)
  %fdz = call %struct.Interval @qi_mul(%struct.Interval %f, %struct.Interval %dz)
  %vz = call %struct.Interval @pbrt_interval_sub(%struct.Interval %oz, %struct.Interval %fdz)
  %len2x = call %struct.Interval @qi_sqr(%struct.Interval %vx)
  %len2y = call %struct.Interval @qi_sqr(%struct.Interval %vy)
  %len2z = call %struct.Interval @qi_sqr(%struct.Interval %vz)
  %len2xy = call %struct.Interval @pbrt_interval_add(%struct.Interval %len2x, %struct.Interval %len2y)
  %len2xyz = call %struct.Interval @pbrt_interval_add(%struct.Interval %len2xy, %struct.Interval %len2z)
  %len2 = select i1 %sphere, %struct.Interval %len2xyz, %struct.Interval %len2xy
  %len = call %struct.Interval @qi_sqrt(%struct.Interval %len2)
  %a4 = call %struct.Interval @qi_scale_pos(%struct.Interval %a, float 4.0)
  %sum = call %struct.Interval @pbrt_interval_add(%struct.Interval %r, %struct.Interval %len)
  %part = call %struct.Interval @qi_mul(%struct.Interval %a4, %struct.Interval %sum)
  %diff = call %struct.Interval @pbrt_interval_sub(%struct.Interval %r, %struct.Interval %len)
  %disc = call %struct.Interval @qi_mul(%struct.Interval %part, %struct.Interval %diff)
  %lower = extractvalue %struct.Interval %disc, 0
  %real = fcmp oge float %lower, 0.0
  br i1 %real, label %solve, label %miss
solve:
  %sqrt = call %struct.Interval @qi_sqrt(%struct.Interval %disc)
  %bm = call float @qi_mid(%struct.Interval %b)
  %neg = fcmp olt float %bm, 0.0
  %minus = call %struct.Interval @pbrt_interval_sub(%struct.Interval %b, %struct.Interval %sqrt)
  %plus = call %struct.Interval @pbrt_interval_add(%struct.Interval %b, %struct.Interval %sqrt)
  %term = select i1 %neg, %struct.Interval %minus, %struct.Interval %plus
  %q = call %struct.Interval @qi_scale_neg(%struct.Interval %term, float -0.5)
  %u = call %struct.Interval @qi_div(%struct.Interval %q, %struct.Interval %a)
  %v = call %struct.Interval @qi_div(%struct.Interval %c, %struct.Interval %q)
  %ul = extractvalue %struct.Interval %u, 0
  %vl = extractvalue %struct.Interval %v, 0
  %swap = fcmp ogt float %ul, %vl
  %t0 = select i1 %swap, %struct.Interval %v, %struct.Interval %u
  %t1 = select i1 %swap, %struct.Interval %u, %struct.Interval %v
  %l0 = extractvalue %struct.Interval %t0, 0
  %h0 = extractvalue %struct.Interval %t0, 1
  %l1 = extractvalue %struct.Interval %t1, 0
  %h1 = extractvalue %struct.Interval %t1, 1
  %inside = fcmp ole float %l0, 0.0
  %end = select i1 %inside, float %h1, float %h0
  %positive = fcmp ogt float %l1, 0.0
  %fits = fcmp ole float %end, %tmax
  %near_fits = fcmp ole float %h0, %tmax
  %ok = and i1 %fits, %near_fits
  %valid = and i1 %ok, %positive
  br i1 %valid, label %hit, label %miss
miss:
  ret %struct.QuadricRoots zeroinitializer
hit:
  %omx = call float @qi_mid(%struct.Interval %ox)
  %omy = call float @qi_mid(%struct.Interval %oy)
  %omz = call float @qi_mid(%struct.Interval %oz)
  %oi = call %struct.Vec3f @pbrt_vec3_make(float %omx, float %omy, float %omz)
  %dmx = call float @qi_mid(%struct.Interval %dx)
  %dmy = call float @qi_mid(%struct.Interval %dy)
  %dmz = call float @qi_mid(%struct.Interval %dz)
  %di = call %struct.Vec3f @pbrt_vec3_make(float %dmx, float %dmy, float %dmz)
  %near = call float @qi_mid(%struct.Interval %t0)
  %far = call float @qi_mid(%struct.Interval %t1)
  %first = select i1 %inside, float %far, float %near
  %can_retry = fcmp ole float %h1, %tmax
  %outside = xor i1 %inside, true
  %retry = and i1 %can_retry, %outside
  %res0 = insertvalue %struct.QuadricRoots poison, %struct.Vec3f %oi, 0
  %res1 = insertvalue %struct.QuadricRoots %res0, %struct.Vec3f %di, 1
  %res2 = insertvalue %struct.QuadricRoots %res1, float %first, 2
  %res3 = insertvalue %struct.QuadricRoots %res2, float %far, 3
  %res4 = insertvalue %struct.QuadricRoots %res3, i1 %retry, 4
  %res5 = insertvalue %struct.QuadricRoots %res4, i1 true, 5
  ret %struct.QuadricRoots %res5
}

; Match the CPU's separate rounding for the point and both normalizations.
; One ulp in a surface frame can change a layered material's RNG seed.
define internal float @quadric_length(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %yy = fmul float %y, %y
  %xx = fmul float %x, %x
  %zz = fmul float %z, %z
  %xy2 = fadd float %xx, %yy
  %xyz2 = fadd float %xy2, %zz
  %len = call float @llvm.sqrt.f32(float %xyz2)
  ret float %len
}

define internal i32 @sphere_basic_intersect(ptr readonly captures(none) %shape, %struct.Vec3f %ro_w, %struct.Vec3f %rd_w, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_p, ptr writeonly captures(none) %out_phi) nounwind memory(argmem: readwrite) {
entry:
  %xfp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %mi = getelementptr %struct.Transform, ptr %xfp, i64 0, i32 1
  %p0p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %p1p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %p2p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %p3p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %rad = load float, ptr %p0p, align 4
  %zmin = load float, ptr %p1p, align 4
  %zmax = load float, ptr %p2p, align 4
  %phimax = load float, ptr %p3p, align 4
  %roots = call %struct.QuadricRoots @quadric_roots(ptr %mi, %struct.Vec3f %ro_w, %struct.Vec3f %rd_w, float %rad, float %tmax, i1 true)
  %oi = extractvalue %struct.QuadricRoots %roots, 0
  %di = extractvalue %struct.QuadricRoots %roots, 1
  %th0 = extractvalue %struct.QuadricRoots %roots, 2
  %t1 = extractvalue %struct.QuadricRoots %roots, 3
  %retry = extractvalue %struct.QuadricRoots %roots, 4
  %valid = extractvalue %struct.QuadricRoots %roots, 5
  %last = xor i1 %retry, true
  br i1 %valid, label %pick, label %miss
pick:
  %nrad = fneg float %rad
  %full_z0 = fcmp ole float %zmin, %nrad
  %full_z1 = fcmp oge float %zmax, %rad
  %full_z = and i1 %full_z0, %full_z1
  %full_phi = fcmp oge float %phimax, f0x40C90FDB
  %no_out_p = icmp eq ptr %out_p, null
  %no_out_phi = icmp eq ptr %out_phi, null
  %skip_phi = and i1 %full_phi, %no_out_phi
  %fast_p0 = and i1 %full_z, %skip_phi
  %fast_p = and i1 %fast_p0, %no_out_p
  br i1 %fast_p, label %anyhit_ok, label %test_hit

anyhit_ok:
  %has_ot_a = icmp ne ptr %out_t, null
  br i1 %has_ot_a, label %anyhit_st_t, label %anyhit_ret
anyhit_st_t:
  store float %th0, ptr %out_t, align 4
  br label %anyhit_ret
anyhit_ret:
  ret i32 1

test_hit:
  %thf = phi float [ %th0, %pick ], [ %t1, %retry_t1 ]
  %is_second = phi i1 [ %last, %pick ], [ true, %retry_t1 ]
  %ph0 = call %struct.Vec3f @shape_mul_add(%struct.Vec3f %oi, %struct.Vec3f %di, float %thf)
  %plen = call float @quadric_length(%struct.Vec3f %ph0)
  %plen_ok = fcmp ogt float %plen, 0.0
  %pscale_raw = fdiv float %rad, %plen
  %pscale = select i1 %plen_ok, float %pscale_raw, float 1.0
  %ph1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ph0, float %pscale)
  %px0 = extractvalue %struct.Vec3f %ph1, 0
  %py = extractvalue %struct.Vec3f %ph1, 1
  %pz = extractvalue %struct.Vec3f %ph1, 2
  %zx = fcmp oeq float %px0, 0.0
  %zy = fcmp oeq float %py, 0.0
  %zxy = and i1 %zx, %zy
  %epsx = fmul float f0x3727C5AC, %rad ; 1e-5 * radius
  %px = select i1 %zxy, float %epsx, float %px0
  %ph = call %struct.Vec3f @pbrt_vec3_make(float %px, float %py, float %pz)

  %cz0 = fcmp ogt float %zmin, %nrad
  %cz1 = fcmp ult float %pz, %zmin
  %clip_z0 = and i1 %cz0, %cz1
  %cz2 = fcmp olt float %zmax, %rad
  %cz3 = fcmp ugt float %pz, %zmax
  %clip_z1 = and i1 %cz2, %cz3
  %cl0 = or i1 %clip_z0, %clip_z1
  br i1 %skip_phi, label %chk_clip_nophi, label %eval_phi

chk_clip_nophi:
  %pz_nan = fcmp uno float %pz, %pz
  %clipped_np = or i1 %cl0, %pz_nan
  br i1 %clipped_np, label %chk_retry, label %hit_ok

eval_phi:
  %phi0 = call float @pbrt_cpu_atan2f(float %py, float %px)
  %phi_neg = fcmp olt float %phi0, 0.0
  %phi_p = fadd float %phi0, f0x40C90FDB
  %phi_v = select i1 %phi_neg, float %phi_p, float %phi0
  %clip_p = fcmp ugt float %phi_v, %phimax
  %ph_nan = fcmp uno float %pz, %phi_v
  %cl1 = or i1 %cl0, %clip_p
  %clipped_p = or i1 %cl1, %ph_nan
  br i1 %clipped_p, label %chk_retry, label %hit_ok

chk_retry:
  br i1 %is_second, label %miss, label %retry_t1
retry_t1:
  br label %test_hit

hit_ok:
  %phi_fin = phi float [ 0.0, %chk_clip_nophi ], [ %phi_v, %eval_phi ]
  %has_ot = icmp ne ptr %out_t, null
  br i1 %has_ot, label %st_t, label %chk_op
st_t:
  store float %thf, ptr %out_t, align 4
  br label %chk_op
chk_op:
  %has_op = icmp ne ptr %out_p, null
  br i1 %has_op, label %st_p, label %chk_ophi
st_p:
  store %struct.Vec3f %ph, ptr %out_p, align 4
  br label %chk_ophi
chk_ophi:
  %has_ophi = icmp ne ptr %out_phi, null
  br i1 %has_ophi, label %st_phi, label %ret_hit
st_phi:
  store float %phi_fin, ptr %out_phi, align 4
  br label %ret_hit
ret_hit:
  ret i32 1

miss:
  ret i32 0
}

; Core Disk intersection (object space); skips atan2f when phimax >= 2*pi and out_phi == null.
define internal i32 @disk_basic_intersect(ptr readonly captures(none) %shape, %struct.Vec3f %ro_w, %struct.Vec3f %rd_w, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_p, ptr writeonly captures(none) %out_phi) nounwind memory(argmem: readwrite) {
entry:
  %xfp = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %mi = getelementptr inbounds %struct.Transform, ptr %xfp, i64 0, i32 1
  %p0p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %p1p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %p2p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %p3p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %rad = load float, ptr %p0p, align 4
  %ht = load float, ptr %p1p, align 4
  %irad = load float, ptr %p2p, align 4
  %phimax = load float, ptr %p3p, align 4

  ; Disk::BasicIntersect uses the midpoints of transformed intervals.
  %ow = call float @qi_origin_w(ptr %mi, %struct.Vec3f %ro_w)
  %rowpz = getelementptr <4 x float>, ptr %mi, i64 2
  %rowz = load <4 x float>, ptr %rowpz, align 4
  %oz_iv = call %struct.Interval @qi_origin(<4 x float> %rowz, %struct.Vec3f %ro_w, float %ow)
  %dz_iv = call %struct.Interval @qi_transform(<4 x float> %rowz, %struct.Vec3f %rd_w, i1 false)
  %oiz = call float @qi_mid(%struct.Interval %oz_iv)
  %diz = call float @qi_mid(%struct.Interval %dz_iv)
  %par = fcmp ueq float %diz, 0.0
  br i1 %par, label %miss, label %eval
eval:
  %dz = fsub float %ht, %oiz
  %t = fdiv float %dz, %diz
  %le0 = fcmp ule float %t, 0.0
  %gtmax = fcmp uge float %t, %tmax
  %oob = or i1 %le0, %gtmax
  br i1 %oob, label %miss, label %chk_r
chk_r:
  %rowpx = getelementptr <4 x float>, ptr %mi, i64 0
  %rowx = load <4 x float>, ptr %rowpx, align 4
  %ox_iv = call %struct.Interval @qi_origin(<4 x float> %rowx, %struct.Vec3f %ro_w, float %ow)
  %dx_iv = call %struct.Interval @qi_transform(<4 x float> %rowx, %struct.Vec3f %rd_w, i1 false)
  %oix = call float @qi_mid(%struct.Interval %ox_iv)
  %dix = call float @qi_mid(%struct.Interval %dx_iv)
  %rowpy = getelementptr <4 x float>, ptr %mi, i64 1
  %rowy = load <4 x float>, ptr %rowpy, align 4
  %oy_iv = call %struct.Interval @qi_origin(<4 x float> %rowy, %struct.Vec3f %ro_w, float %ow)
  %dy_iv = call %struct.Interval @qi_transform(<4 x float> %rowy, %struct.Vec3f %rd_w, i1 false)
  %oiy = call float @qi_mid(%struct.Interval %oy_iv)
  %diy = call float @qi_mid(%struct.Interval %dy_iv)
  %px.mul = fmul float %t, %dix
  %px = fadd float %oix, %px.mul
  %py.mul = fmul float %t, %diy
  %py = fadd float %oiy, %py.mul
  %px2 = fmul float %px, %px
  %d2.mul = fmul float %py, %py
  %d2 = fadd float %px2, %d2.mul
  %r2 = fmul float %rad, %rad
  %ir2 = fmul float %irad, %irad
  %gt_r = fcmp ugt float %d2, %r2
  %lt_ir = fcmp ult float %d2, %ir2
  %out_r = or i1 %gt_r, %lt_ir
  br i1 %out_r, label %miss, label %chk_phi_skip
chk_phi_skip:
  %full_phi = fcmp oge float %phimax, f0x40C90FDB ; 2*pi
  %no_ophi = icmp eq ptr %out_phi, null
  %skip_phi = and i1 %full_phi, %no_ophi
  ; At the center, use phi=0 regardless of the signs of the two zeros.
  %center_x = fcmp oeq float %px, 0.0
  %center_y = fcmp oeq float %py, 0.0
  %is_center = and i1 %center_x, %center_y
  %skip_or_center = or i1 %skip_phi, %is_center
  br i1 %skip_or_center, label %hit_ok, label %chk_phi
chk_phi:
  %phi0 = call float @pbrt_cpu_atan2f(float %py, float %px)
  %pneg = fcmp olt float %phi0, 0.0
  %phip = fadd float %phi0, f0x40C90FDB
  %phi = select i1 %pneg, float %phip, float %phi0
  %gtp = fcmp ugt float %phi, %phimax
  br i1 %gtp, label %miss, label %hit_ok
hit_ok:
  %phi_fin = phi float [ 0.0, %chk_phi_skip ], [ %phi, %chk_phi ]
  %has_ot = icmp ne ptr %out_t, null
  br i1 %has_ot, label %st_t, label %chk_op
st_t:
  store float %t, ptr %out_t, align 4
  br label %chk_op
chk_op:
  %has_op = icmp ne ptr %out_p, null
  br i1 %has_op, label %st_p, label %chk_ophi
st_p:
  %ph = call %struct.Vec3f @pbrt_vec3_make(float %px, float %py, float %ht)
  store %struct.Vec3f %ph, ptr %out_p, align 4
  br label %chk_ophi
chk_ophi:
  %has_ophi = icmp ne ptr %out_phi, null
  br i1 %has_ophi, label %st_phi, label %ret_hit
st_phi:
  store float %phi_fin, ptr %out_phi, align 4
  br label %ret_hit
ret_hit:
  ret i32 1
miss:
  ret i32 0
}

; Cylinder in object space; skips atan2f/reproj when full phi & intersect_p.
define internal i32 @cylinder_basic_intersect(ptr readonly captures(none) %shape, %struct.Vec3f %ro_w, %struct.Vec3f %rd_w, float %tmax, ptr writeonly captures(none) %out_t, ptr writeonly captures(none) %out_p, ptr writeonly captures(none) %out_phi) nounwind memory(argmem: readwrite) {
entry:
  %xfp = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %mi = getelementptr inbounds %struct.Transform, ptr %xfp, i64 0, i32 1
  %p0p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %p1p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %p2p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %p3p = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %rad = load float, ptr %p0p, align 4
  %zmin = load float, ptr %p1p, align 4
  %zmax = load float, ptr %p2p, align 4
  %phimax = load float, ptr %p3p, align 4
  %roots = call %struct.QuadricRoots @quadric_roots(ptr %mi, %struct.Vec3f %ro_w, %struct.Vec3f %rd_w, float %rad, float %tmax, i1 false)
  %oi = extractvalue %struct.QuadricRoots %roots, 0
  %di = extractvalue %struct.QuadricRoots %roots, 1
  %th0 = extractvalue %struct.QuadricRoots %roots, 2
  %t1 = extractvalue %struct.QuadricRoots %roots, 3
  %retry = extractvalue %struct.QuadricRoots %roots, 4
  %valid = extractvalue %struct.QuadricRoots %roots, 5
  %last = xor i1 %retry, true
  br i1 %valid, label %pick, label %miss
pick:
  %oix = extractvalue %struct.Vec3f %oi, 0
  %oiy = extractvalue %struct.Vec3f %oi, 1
  %dix = extractvalue %struct.Vec3f %di, 0
  %diy = extractvalue %struct.Vec3f %di, 1
  %full_phi = fcmp oge float %phimax, f0x40C90FDB
  %no_ophi = icmp eq ptr %out_phi, null
  %no_op = icmp eq ptr %out_p, null
  %skip_phi = and i1 %full_phi, %no_ophi
  %skip_reproj = and i1 %skip_phi, %no_op
  %oiz = extractvalue %struct.Vec3f %oi, 2
  %diz = extractvalue %struct.Vec3f %di, 2
  br label %test_h
test_h:
  %thf = phi float [ %th0, %pick ], [ %t1, %retry1 ]
  %is2 = phi i1 [ %last, %pick ], [ true, %retry1 ]
  %pz.mul = fmul float %diz, %thf
  %pz = fadd float %oiz, %pz.mul
  %cz0 = fcmp ult float %pz, %zmin
  %cz1 = fcmp ugt float %pz, %zmax
  %z_clip = or i1 %cz0, %cz1
  br i1 %z_clip, label %chk_r1, label %z_ok
z_ok:
  br i1 %skip_reproj, label %hit_fast, label %reproj_xy
hit_fast:
  %has_ot_f = icmp ne ptr %out_t, null
  br i1 %has_ot_f, label %st_t_f, label %ret_hit_f
st_t_f:
  store float %thf, ptr %out_t, align 4
  br label %ret_hit_f
ret_hit_f:
  ret i32 1
reproj_xy:
  %px0.mul = fmul float %dix, %thf
  %px0 = fadd float %oix, %px0.mul
  %py0.mul = fmul float %diy, %thf
  %py0 = fadd float %oiy, %py0.mul
  %px2 = fmul float %px0, %px0
  %hr2.mul = fmul float %py0, %py0
  %hr2 = fadd float %px2, %hr2.mul
  %hr = call float @llvm.sqrt.f32(float %hr2)
  %hr_ok = fcmp ogt float %hr, 0.0
  %rsc_raw = fdiv float %rad, %hr
  %rsc = select i1 %hr_ok, float %rsc_raw, float 1.0
  %px1 = fmul float %px0, %rsc
  %py = fmul float %py0, %rsc
  %zx = fcmp oeq float %px1, 0.0
  %zy = fcmp oeq float %py, 0.0
  %zxy = and i1 %zx, %zy
  %epsx = fmul float f0x3727C5AC, %rad
  %px = select i1 %zxy, float %epsx, float %px1
  br i1 %skip_phi, label %hit, label %eval_phi
eval_phi:
  %phi0 = call float @pbrt_cpu_atan2f(float %py, float %px)
  %pn = fcmp olt float %phi0, 0.0
  %pp = fadd float %phi0, f0x40C90FDB
  %phi = select i1 %pn, float %pp, float %phi0
  %cp = fcmp ugt float %phi, %phimax
  br i1 %cp, label %chk_r1, label %hit
chk_r1:
  br i1 %is2, label %miss, label %retry1
retry1:
  br label %test_h
hit:
  %phi_fin = phi float [ 0.0, %reproj_xy ], [ %phi, %eval_phi ]
  %has_ot = icmp ne ptr %out_t, null
  br i1 %has_ot, label %st_t, label %chk_op
st_t:
  store float %thf, ptr %out_t, align 4
  br label %chk_op
chk_op:
  %has_op = icmp ne ptr %out_p, null
  br i1 %has_op, label %st_p, label %chk_ophi
st_p:
  %ph = call %struct.Vec3f @pbrt_vec3_make(float %px, float %py, float %pz)
  store %struct.Vec3f %ph, ptr %out_p, align 4
  br label %chk_ophi
chk_ophi:
  %has_ophi = icmp ne ptr %out_phi, null
  br i1 %has_ophi, label %st_phi, label %ret_hit
st_phi:
  store float %phi_fin, ptr %out_phi, align 4
  br label %ret_hit
ret_hit:
  ret i32 1
miss:
  ret i32 0
}

define dso_local i32 @pbrt_shape_intersect_p(ptr readonly captures(none) %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind memory(read) {
entry:
  %kp = getelementptr inbounds %struct.PbrtShape, ptr %shape, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  switch i32 %kind, label %ret0 [
    i32 0, label %do_sph
    i32 1, label %do_dsk
    i32 2, label %do_cyl
    i32 3, label %do_blp
  ]
do_sph:
  %rs = call i32 @sphere_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null)
  ret i32 %rs
do_dsk:
  %rk = call i32 @disk_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null)
  ret i32 %rk
do_cyl:
  %rc = call i32 @cylinder_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr null, ptr null, ptr null)
  ret i32 %rc
do_blp:
  %rbl = call i32 @pbrt_bilinear_intersect_p(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax)
  ret i32 %rbl
ret0:
  ret i32 0
}

; Normal derivatives in object space, from v4's first and second
; fundamental forms. Only the determinant uses DifferenceOfProducts.
define internal { %struct.Vec3f, %struct.Vec3f } @quadric_normal_partials(%struct.Vec3f %du, %struct.Vec3f %dv, %struct.Vec3f %n, %struct.Vec3f %duu, %struct.Vec3f %duv, %struct.Vec3f %dvv) nounwind memory(none) alwaysinline {
entry:
  %E = call float @pbrt_vec3_dot(%struct.Vec3f %du, %struct.Vec3f %du)
  %F = call float @pbrt_vec3_dot(%struct.Vec3f %du, %struct.Vec3f %dv)
  %G = call float @pbrt_vec3_dot(%struct.Vec3f %dv, %struct.Vec3f %dv)
  %e = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %duu)
  %f = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %duv)
  %g = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %dvv)
  %det = call float @pbrt_diff_of_products(float %E, float %G, float %F, float %F)
  %zero = fcmp oeq float %det, 0.0
  %safe = select i1 %zero, float 1.0, float %det
  %inv = fdiv float 1.0, %safe
  %scale = select i1 %zero, float 0.0, float %inv
  %fF = fmul float %f, %F
  %eG = fmul float %e, %G
  %eF = fmul float %e, %F
  %fE = fmul float %f, %E
  %gF = fmul float %g, %F
  %fG = fmul float %f, %G
  %gE = fmul float %g, %E
  %a = fsub float %fF, %eG
  %b = fsub float %eF, %fE
  %c = fsub float %gF, %fG
  %d = fsub float %fF, %gE
  %ua = fmul float %a, %scale
  %ub = fmul float %b, %scale
  %vc = fmul float %c, %scale
  %vd = fmul float %d, %scale
  %u0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %du, float %ua)
  %u1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dv, float %ub)
  %v0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %du, float %vc)
  %v1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dv, float %vd)
  %nu = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %u0, %struct.Vec3f %u1)
  %nv = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %v0, %struct.Vec3f %v1)
  %out0 = insertvalue { %struct.Vec3f, %struct.Vec3f } poison, %struct.Vec3f %nu, 0
  %out = insertvalue { %struct.Vec3f, %struct.Vec3f } %out0, %struct.Vec3f %nv, 1
  ret { %struct.Vec3f, %struct.Vec3f } %out
}

define dso_local i32 @pbrt_shape_intersect(ptr readonly captures(none) %shape, i32 %shape_id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias writeonly captures(none) %out_si) nounwind {
entry:
  %t_a = alloca float, align 4
  %p_a = alloca %struct.Vec3f, align 4
  %phi_a = alloca float, align 4

  %kp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 0
  %xfp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %m = getelementptr %struct.Transform, ptr %xfp, i64 0, i32 0
  %p0p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %p1p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %p2p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %p3p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %p4p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  %p5p = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 7
  %mp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 9
  %alp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 10
  %rvp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %swp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %imp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 13
  %omp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 14

  %kind = load i32, ptr %kp, align 4
  switch i32 %kind, label %miss [
    i32 0, label %do_sph
    i32 1, label %do_dsk
    i32 2, label %do_cyl
    i32 3, label %do_bl
  ]

do_bl:
  %hbl = call i32 @pbrt_bilinear_intersect(ptr %shape, i32 %shape_id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_si)
  ret i32 %hbl

do_sph:
  ; Null / medium boundaries need exactly the same hit, normal and error
  ; bounds as shaded spheres. The next ray origin is also an RNG key.
  %mat_s0 = load i32, ptr %mp, align 4
  %al_s0 = load i32, ptr %alp, align 4
  %sw_s0 = load i32, ptr %swp, align 4
  %no_al_s = icmp slt i32 %al_s0, 0
  %if_sw_bits = and i32 %sw_s0, 2
  %if_sw_b = icmp ne i32 %if_sw_bits, 0
  %no_mat_s = icmp slt i32 %mat_s0, 0
  %if_mat_or_sw = or i1 %if_sw_b, %no_mat_s
  %is_if_sph = and i1 %if_mat_or_sw, %no_al_s
  br i1 %is_if_sph, label %do_sph_iface, label %do_sph_full

do_sph_iface:
  %hsi = call i32 @sphere_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t_a, ptr %p_a, ptr null)
  %bsi = icmp ne i32 %hsi, 0
  br i1 %bsi, label %fill_sph_iface, label %miss

fill_sph_iface:
  %p_si = load %struct.Vec3f, ptr %p_a, align 4
  %px_si = extractvalue %struct.Vec3f %p_si, 0
  %py_si = extractvalue %struct.Vec3f %p_si, 1
  %pz_si = extractvalue %struct.Vec3f %p_si, 2
  %g5_i = call float @pbrt_gamma(i32 5)
  %apx_i = call float @llvm.fabs.f32(float %px_si)
  %apy_i = call float @llvm.fabs.f32(float %py_si)
  %apz_i = call float @llvm.fabs.f32(float %pz_si)
  %ex_i = fmul float %g5_i, %apx_i
  %ey_i = fmul float %g5_i, %apy_i
  %ez_i = fmul float %g5_i, %apz_i
  %pe_si = call %struct.Vec3f @pbrt_vec3_make(float %ex_i, float %ey_i, float %ez_i)
  %t_si = load float, ptr %t_a, align 4
  %rev_i = load i32, ptr %rvp, align 4
  %in_med_i = load i32, ptr %imp, align 4
  %out_med_i = load i32, ptr %omp, align 4
  %flip_i0_s = xor i32 %rev_i, %sw_s0
  %flip_i_s = and i32 %flip_i0_s, 1
  %do_flip_i = icmp ne i32 %flip_i_s, 0
  %nn_si = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %p_si)
  %n_obj_i = select i1 %do_flip_i, %struct.Vec3f %nn_si, %struct.Vec3f %p_si
  %mi_i = getelementptr %struct.Transform, ptr %xfp, i64 0, i32 1
  %obj_i = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %p_si, %struct.Vec3f %pe_si)
  %p_obj_i = extractvalue { %struct.Vec3f, %struct.Vec3f } %obj_i, 0
  %pe_obj_i = extractvalue { %struct.Vec3f, %struct.Vec3f } %obj_i, 1
  %render_i = call { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr %m, %struct.Vec3f %p_obj_i, %struct.Vec3f %pe_obj_i)
  %p_w_i = extractvalue { %struct.Vec3f, %struct.Vec3f } %render_i, 0
  %pe_w_i = extractvalue { %struct.Vec3f, %struct.Vec3f } %render_i, 1
  %n_w0_i = call %struct.Vec3f @mat4_apply_normal_inline(ptr %mi_i, %struct.Vec3f %n_obj_i)
  %n_w_i = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %n_w0_i)
  %wo0_i = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo_i = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %wo0_i)
  %if0 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 0
  %if1 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 1
  %if2 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 2
  %if3 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 3
  %if4 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 4
  %if5 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 5
  %if6 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 6
  %if7 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 7
  %if8 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %if9 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 9
  %if10 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 10
  %if11 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 11
  %if12 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 12
  %if13 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 13
  %if14 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 14
  %if15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  %if16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  %if17 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 17
  %if18 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 18
  store %struct.Vec3f %p_w_i, ptr %if0, align 4
  store %struct.Vec3f %pe_w_i, ptr %if1, align 4
  store %struct.Vec3f %wo_i, ptr %if2, align 4
  store %struct.Vec3f %n_w_i, ptr %if3, align 4
  store %struct.Vec3f %n_w_i, ptr %if4, align 4
  store %struct.Vec3f zeroinitializer, ptr %if5, align 4
  store %struct.Vec3f zeroinitializer, ptr %if6, align 4
  store %struct.Vec2f zeroinitializer, ptr %if7, align 4
  store float %t_si, ptr %if8, align 4
  store i32 %mat_s0, ptr %if9, align 4
  store i32 %al_s0, ptr %if10, align 4
  store i32 -1, ptr %if11, align 4
  store i32 %shape_id, ptr %if12, align 4
  store i32 %in_med_i, ptr %if13, align 4
  store i32 %out_med_i, ptr %if14, align 4
  store %struct.Vec3f zeroinitializer, ptr %if15, align 4
  store %struct.Vec3f zeroinitializer, ptr %if16, align 4
  store %struct.Vec3f zeroinitializer, ptr %if17, align 4
  store %struct.Vec3f zeroinitializer, ptr %if18, align 4
  ret i32 1

do_sph_full:
  %hs = call i32 @sphere_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t_a, ptr %p_a, ptr %phi_a)
  %bs = icmp ne i32 %hs, 0
  br i1 %bs, label %fill_sph, label %miss
fill_sph:
  %rad_s = load float, ptr %p0p, align 4
  %pm_s = load float, ptr %p3p, align 4
  %tz0 = load float, ptr %p4p, align 4
  %tz1 = load float, ptr %p5p, align 4
  %p_s = load %struct.Vec3f, ptr %p_a, align 4
  %phi_s = load float, ptr %phi_a, align 4
  %px_s = extractvalue %struct.Vec3f %p_s, 0
  %py_s = extractvalue %struct.Vec3f %p_s, 1
  %pz_s = extractvalue %struct.Vec3f %p_s, 2
  %u_s_ok = fcmp one float %pm_s, 0.0
  %u_s_r = fdiv float %phi_s, %pm_s
  %u_s = select i1 %u_s_ok, float %u_s_r, float 0.0
  %ct_s0 = fdiv float %pz_s, %rad_s
  %ct_s = call float @pbrt_clampf(float %ct_s0, float -1.0, float 1.0)
  %th_s = call float @pbrt_safe_acosf(float %ct_s)
  %dtz = fsub float %tz1, %tz0
  %v_s0 = fsub float %th_s, %tz0
  %dtz_ok = fcmp one float %dtz, 0.0
  %v_s_r = fdiv float %v_s0, %dtz
  %v_s = select i1 %dtz_ok, float %v_s_r, float 0.0
  %zr2 = fmul float %py_s, %py_s
  %zr2x = fmul float %px_s, %px_s
  %zr2b = fadd float %zr2x, %zr2
  %zr = call float @llvm.sqrt.f32(float %zr2b)
  %valid_zr = fcmp ogt float %zr, 0.0
  %zr_safe = select i1 %valid_zr, float %zr, float 1.0
  %cosP = fdiv float %px_s, %zr_safe
  %sinP = fdiv float %py_s, %zr_safe
  %npm = fneg float %pm_s
  %dux_s = fmul float %npm, %py_s
  %duy_s = fmul float %pm_s, %px_s
  %dpdu_s = call %struct.Vec3f @pbrt_vec3_make(float %dux_s, float %duy_s, float 0.0)
  %ct_sq_s = fmul float %ct_s, %ct_s
  %st2_s = fsub float 1.0, %ct_sq_s
  %st_s = call float @lml_safe_sqrtf(float %st2_s)
  %dvx0 = fmul float %pz_s, %cosP
  %dvy0 = fmul float %pz_s, %sinP
  %dvz0 = fmul float %rad_s, %st_s
  %dvz1 = fneg float %dvz0
  %dvx_s = fmul float %dtz, %dvx0
  %dvy_s = fmul float %dtz, %dvy0
  %dvz_s = fmul float %dtz, %dvz1
  %dpdv_s = call %struct.Vec3f @pbrt_vec3_make(float %dvx_s, float %dvy_s, float %dvz_s)
  %cr_s = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu_s, %struct.Vec3f %dpdv_s)
  %ns_tangent = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %cr_s)
  ; Degenerate parameterizations (including a zero theta span) have no frame.
  %ns_len = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns_tangent)
  %ns_ok = fcmp ogt float %ns_len, 0.0
  %n_s = select i1 %ns_ok, %struct.Vec3f %ns_tangent, %struct.Vec3f %p_s
  %xy_s = insertvalue %struct.Vec3f %p_s, float 0.0, 2
  %nphi2 = fmul float %npm, %pm_s
  %duu_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %xy_s, float %nphi2)
  %msin = fneg float %sinP
  %azimuth = call %struct.Vec3f @pbrt_vec3_make(float %msin, float %cosP, float 0.0)
  %dz_theta = fmul float %dtz, %pz_s
  %mix_scale = fmul float %dz_theta, %pm_s
  %duv_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %azimuth, float %mix_scale)
  %theta2 = fmul float %dtz, %dtz
  %mtheta2 = fneg float %theta2
  %dvv_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p_s, float %mtheta2)
  %dn_s = call { %struct.Vec3f, %struct.Vec3f } @quadric_normal_partials(%struct.Vec3f %dpdu_s, %struct.Vec3f %dpdv_s, %struct.Vec3f %ns_tangent, %struct.Vec3f %duu_s, %struct.Vec3f %duv_s, %struct.Vec3f %dvv_s)
  ; pError_obj = gamma(5) * |pHit|
  %g5 = call float @pbrt_gamma(i32 5)
  %apx_s = call float @llvm.fabs.f32(float %px_s)
  %apy_s = call float @llvm.fabs.f32(float %py_s)
  %apz_s = call float @llvm.fabs.f32(float %pz_s)
  %ex_s = fmul float %g5, %apx_s
  %ey_s = fmul float %g5, %apy_s
  %ez_s = fmul float %g5, %apz_s
  %pe_s = call %struct.Vec3f @pbrt_vec3_make(float %ex_s, float %ey_s, float %ez_s)
  br label %finish

do_dsk:
  %hk = call i32 @disk_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t_a, ptr %p_a, ptr %phi_a)
  %bk = icmp ne i32 %hk, 0
  br i1 %bk, label %fill_dsk, label %miss
fill_dsk:
  %rad_k = load float, ptr %p0p, align 4
  %ir_k = load float, ptr %p2p, align 4
  %pm_k = load float, ptr %p3p, align 4
  %p_k = load %struct.Vec3f, ptr %p_a, align 4
  %phi_k = load float, ptr %phi_a, align 4
  %px_k = extractvalue %struct.Vec3f %p_k, 0
  %py_k = extractvalue %struct.Vec3f %p_k, 1
  %pm_k_ok = fcmp one float %pm_k, 0.0
  %u_k_r = fdiv float %phi_k, %pm_k
  %u_k = select i1 %pm_k_ok, float %u_k_r, float 0.0
  %rk2a = fmul float %px_k, %px_k
  %rk2.mul = fmul float %py_k, %py_k
  %rk2 = fadd float %rk2a, %rk2.mul
  %r_hit = call float @llvm.sqrt.f32(float %rk2)
  %dr_k = fsub float %rad_k, %ir_k
  %v_k0 = fsub float %rad_k, %r_hit
  %dr_k_ok = fcmp one float %dr_k, 0.0
  %v_k_r = fdiv float %v_k0, %dr_k
  %v_k = select i1 %dr_k_ok, float %v_k_r, float 0.0
  ; Use the tangent at (radius, 0) for the singular center frame.
  %rh_pos = fcmp ogt float %r_hit, 0.0
  %tangent_x = select i1 %rh_pos, float %px_k, float %rad_k
  %tangent_y = select i1 %rh_pos, float %py_k, float 0.0
  %npm_k = fneg float %pm_k
  %dux_k = fmul float %npm_k, %tangent_y
  %duy_k = fmul float %pm_k, %tangent_x
  %dpdu_k = call %struct.Vec3f @pbrt_vec3_make(float %dux_k, float %duy_k, float 0.0)
  %sc_k0 = fsub float %ir_k, %rad_k
  %safe_r_hit = select i1 %rh_pos, float %r_hit, float 1.0
  %sx_k = fmul float %px_k, %sc_k0
  %sy_k = fmul float %py_k, %sc_k0
  %dvx_k0 = fdiv float %sx_k, %safe_r_hit
  %dvy_k0 = fdiv float %sy_k, %safe_r_hit
  %dvx_k = select i1 %rh_pos, float %dvx_k0, float %sc_k0
  %dvy_k = select i1 %rh_pos, float %dvy_k0, float 0.0
  %dpdv_k = call %struct.Vec3f @pbrt_vec3_make(float %dvx_k, float %dvy_k, float 0.0)
  %n_k = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %pe_k = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  br label %finish

do_cyl:
  %hc = call i32 @cylinder_basic_intersect(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %t_a, ptr %p_a, ptr %phi_a)
  %bc = icmp ne i32 %hc, 0
  br i1 %bc, label %fill_cyl, label %miss
fill_cyl:
  %z0_c = load float, ptr %p1p, align 4
  %z1_c = load float, ptr %p2p, align 4
  %pm_c = load float, ptr %p3p, align 4
  %p_c = load %struct.Vec3f, ptr %p_a, align 4
  %phi_c = load float, ptr %phi_a, align 4
  %px_c = extractvalue %struct.Vec3f %p_c, 0
  %py_c = extractvalue %struct.Vec3f %p_c, 1
  %pz_c = extractvalue %struct.Vec3f %p_c, 2
  %pm_c_ok = fcmp one float %pm_c, 0.0
  %u_c_r = fdiv float %phi_c, %pm_c
  %u_c = select i1 %pm_c_ok, float %u_c_r, float 0.0
  %dz_c = fsub float %z1_c, %z0_c
  %v_c0 = fsub float %pz_c, %z0_c
  %dz_c_ok = fcmp one float %dz_c, 0.0
  %v_c_r = fdiv float %v_c0, %dz_c
  %v_c = select i1 %dz_c_ok, float %v_c_r, float 0.0
  %npm_c = fneg float %pm_c
  %dux_c = fmul float %npm_c, %py_c
  %duy_c = fmul float %pm_c, %px_c
  %dpdu_c = call %struct.Vec3f @pbrt_vec3_make(float %dux_c, float %duy_c, float 0.0)
  %dpdv_c = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %dz_c)
  %n_c0 = call %struct.Vec3f @pbrt_vec3_make(float %px_c, float %py_c, float 0.0)
  %cr_c = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu_c, %struct.Vec3f %dpdv_c)
  %n_c = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %cr_c)
  %mphi2_c = fmul float %npm_c, %pm_c
  %duu_c = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n_c0, float %mphi2_c)
  %dn_c = call { %struct.Vec3f, %struct.Vec3f } @quadric_normal_partials(%struct.Vec3f %dpdu_c, %struct.Vec3f %dpdv_c, %struct.Vec3f %n_c, %struct.Vec3f %duu_c, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer)
  %g3_c = call float @pbrt_gamma(i32 3)
  %apx_c = call float @llvm.fabs.f32(float %px_c)
  %apy_c = call float @llvm.fabs.f32(float %py_c)
  %ex_c = fmul float %g3_c, %apx_c
  %ey_c = fmul float %g3_c, %apy_c
  %pe_c = call %struct.Vec3f @pbrt_vec3_make(float %ex_c, float %ey_c, float 0.0)
  br label %finish

finish:
  %raw_p = phi %struct.Vec3f [ %p_s, %fill_sph ], [ %p_k, %fill_dsk ], [ %p_c, %fill_cyl ]
  %raw_e = phi %struct.Vec3f [ %pe_s, %fill_sph ], [ %pe_k, %fill_dsk ], [ %pe_c, %fill_cyl ]
  %n_obj0 = phi %struct.Vec3f [ %n_s, %fill_sph ], [ %n_k, %fill_dsk ], [ %n_c, %fill_cyl ]
  %dpdu_obj = phi %struct.Vec3f [ %dpdu_s, %fill_sph ], [ %dpdu_k, %fill_dsk ], [ %dpdu_c, %fill_cyl ]
  %dpdv_obj = phi %struct.Vec3f [ %dpdv_s, %fill_sph ], [ %dpdv_k, %fill_dsk ], [ %dpdv_c, %fill_cyl ]
  %dn = phi { %struct.Vec3f, %struct.Vec3f } [ %dn_s, %fill_sph ], [ zeroinitializer, %fill_dsk ], [ %dn_c, %fill_cyl ]
  %u_fin = phi float [ %u_s, %fill_sph ], [ %u_k, %fill_dsk ], [ %u_c, %fill_cyl ]
  %v_fin = phi float [ %v_s, %fill_sph ], [ %v_k, %fill_dsk ], [ %v_c, %fill_cyl ]

  %t_fin = load float, ptr %t_a, align 4
  %mat_id = load i32, ptr %mp, align 4
  %al_id = load i32, ptr %alp, align 4
  %rev = load i32, ptr %rvp, align 4
  %sw = load i32, ptr %swp, align 4
  %in_med = load i32, ptr %imp, align 4
  %out_med = load i32, ptr %omp, align 4

  %flip_i0 = xor i32 %rev, %sw
  %flip_i = and i32 %flip_i0, 1
  %do_flip = icmp ne i32 %flip_i, 0
  %nn_obj = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_obj0)
  %n_obj = select i1 %do_flip, %struct.Vec3f %nn_obj, %struct.Vec3f %n_obj0

  %mi_fin = getelementptr %struct.Transform, ptr %xfp, i64 0, i32 1
  %object = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %raw_p, %struct.Vec3f %raw_e)
  %p_obj = extractvalue { %struct.Vec3f, %struct.Vec3f } %object, 0
  %pe_obj = extractvalue { %struct.Vec3f, %struct.Vec3f } %object, 1
  %render = call { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr %m, %struct.Vec3f %p_obj, %struct.Vec3f %pe_obj)
  %p_w = extractvalue { %struct.Vec3f, %struct.Vec3f } %render, 0
  %pe_w = extractvalue { %struct.Vec3f, %struct.Vec3f } %render, 1
  %n_w0 = call %struct.Vec3f @mat4_apply_normal_inline(ptr %mi_fin, %struct.Vec3f %n_obj)
  %n_w = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %n_w0)
  %dpdu_w = call %struct.Vec3f @mat4_apply_vec_affine(ptr %m, %struct.Vec3f %dpdu_obj)
  %dpdv_w = call %struct.Vec3f @mat4_apply_vec_affine(ptr %m, %struct.Vec3f %dpdv_obj)
  %wo0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo_obj0 = call %struct.Vec3f @mat4_apply_vec_affine(ptr %mi_fin, %struct.Vec3f %wo0)
  %wo_obj = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %wo_obj0)
  %wo_w0 = call %struct.Vec3f @mat4_apply_vec_affine(ptr %m, %struct.Vec3f %wo_obj)
  %wo = call %struct.Vec3f @pbrt_normalize_interaction_direction(%struct.Vec3f %wo_w0)
  ; Like Transform::operator()(SurfaceInteraction), only normalize the
  ; surface normal. Its derivatives use the plain inverse transpose.
  %nu = extractvalue { %struct.Vec3f, %struct.Vec3f } %dn, 0
  %nv = extractvalue { %struct.Vec3f, %struct.Vec3f } %dn, 1
  %dndu = call %struct.Vec3f @mat4_apply_normal_inline(ptr %mi_fin, %struct.Vec3f %nu)
  %dndv = call %struct.Vec3f @mat4_apply_normal_inline(ptr %mi_fin, %struct.Vec3f %nv)
  %uv0 = insertvalue %struct.Vec2f poison, float %u_fin, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %v_fin, 1

  %f0 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 0
  %f1 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 1
  %f2 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 2
  %f3 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 3
  %f4 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 4
  %f5 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 5
  %f6 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 6
  %f7 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 7
  %f8 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 8
  %f9 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 9
  %f10 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 10
  %f11 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 11
  %f12 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 12
  %f13 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 13
  %f14 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 14
  store %struct.Vec3f %p_w, ptr %f0, align 4
  store %struct.Vec3f %pe_w, ptr %f1, align 4
  store %struct.Vec3f %wo, ptr %f2, align 4
  store %struct.Vec3f %n_w, ptr %f3, align 4
  store %struct.Vec3f %n_w, ptr %f4, align 4
  store %struct.Vec3f %dpdu_w, ptr %f5, align 4
  store %struct.Vec3f %dpdv_w, ptr %f6, align 4
  %shdu_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 17
  %shdv_p = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 18
  store %struct.Vec3f %dpdu_w, ptr %shdu_p, align 4
  store %struct.Vec3f %dpdv_w, ptr %shdv_p, align 4
  store %struct.Vec2f %uv, ptr %f7, align 4
  store float %t_fin, ptr %f8, align 4
  store i32 %mat_id, ptr %f9, align 4
  store i32 %al_id, ptr %f10, align 4
  store i32 -1, ptr %f11, align 4
  store i32 %shape_id, ptr %f12, align 4
  store i32 %in_med, ptr %f13, align 4
  store i32 %out_med, ptr %f14, align 4
  %f15 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 15
  store %struct.Vec3f %dndu, ptr %f15, align 4
  %f16 = getelementptr %struct.SurfaceInteraction, ptr %out_si, i64 0, i32 16
  store %struct.Vec3f %dndv, ptr %f16, align 4
  ret i32 1

miss:
  ret i32 0
}

; Area emitters use the intersection geometry. Quadrics sample uniformly in
; object area (azimuth and z or squared radius); warped patches use a bilinear area proposal.
declare %struct.Vec3f @pbrt_bilinear_surface(ptr, i32, %struct.Vec3f, float, float, float, ptr)

declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f) nounwind memory(none)
declare %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f) nounwind memory(none)

; Error radius before constructing the Point3fi interval. The cylinder
; uses the radial component only; the disk has an exact object-space point.
define internal %struct.Vec3f @emitter_error(%struct.Vec3f %p, i32 %terms) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %z = extractvalue %struct.Vec3f %p, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %ap = call %struct.Vec3f @pbrt_vec3_make(float %ax, float %ay, float %az)
  %g = call float @pbrt_gamma(i32 %terms)
  %e = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ap, float %g)
  ret %struct.Vec3f %e
}

define internal float @emitter_azimuth(float %x, float %y, float %limit) nounwind memory(none) {
entry:
  %a = call float @pbrt_cpu_atan2f(float %y, float %x)
  %neg = fcmp olt float %a, 0.0
  %wrap = fadd float %a, f0x40C90FDB
  %phi = select i1 %neg, float %wrap, float %a
  %u = fdiv float %phi, %limit
  ret float %u
}

define internal %struct.Vec2f @emitter_sphere_uv(ptr captures(none) %shape, %struct.Vec3f %p, float %radius) nounwind memory(argmem: read) {
entry:
  %pm = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %tp0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  %tp1 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 7
  %limit = load float, ptr %pm, align 4
  %t0 = load float, ptr %tp0, align 4
  %t1 = load float, ptr %tp1, align 4
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %z = extractvalue %struct.Vec3f %p, 2
  %u = call float @emitter_azimuth(float %x, float %y, float %limit)
  %ct = fdiv float %z, %radius
  %theta = call float @pbrt_safe_acosf(float %ct)
  %dt = fsub float %t1, %t0
  %dth = fsub float %theta, %t0
  %v = fdiv float %dth, %dt
  %u0 = insertvalue %struct.Vec2f poison, float %u, 0
  %uv = insertvalue %struct.Vec2f %u0, float %v, 1
  ret %struct.Vec2f %uv
}

%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f) nounwind memory(none)

; Outside a sphere Sample(ctx,u) is uniform over the subtended cone.
; Return 0 for the area fallback. Null outputs query Sphere::PDF only.
define dso_local float @pbrt_sphere_cone(ptr captures(none) %shape, %struct.Vec3f %ref, %struct.Vec2f %u, ptr captures(none) %out_p, ptr captures(none) %out_n, ptr captures(none) %out_uv, ptr captures(none) %out_err) nounwind memory(argmem: readwrite) {
entry:
  %kind = load i32, ptr %shape, align 4
  %sphere = icmp eq i32 %kind, 0
  br i1 %sphere, label %bounds, label %fallback
bounds:
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %rp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %r = load float, ptr %rp, align 4
  %center = call %struct.Vec3f @mat4_apply_point_affine(ptr %xf, %struct.Vec3f zeroinitializer)
  %to = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %center, %struct.Vec3f %ref)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %to)
  %r2 = fmul float %r, %r
  %outside = fcmp ogt float %d2, %r2
  br i1 %outside, label %cone, label %fallback
fallback:
  ret float 0.0
cone:
  ; Match the two FP32 evaluation orders in Sphere::Sample and PDF.
  %generate = icmp ne ptr %out_p, null
  %d = call float @llvm.sqrt.f32(float %d2)
  %smax = fdiv float %r, %d
  %sample_s2 = fmul float %smax, %smax
  %query_s2 = fdiv float %r2, %d2
  %s2max = select i1 %generate, float %sample_s2, float %query_s2
  %c2max = fsub float 1.0, %s2max
  %cmax = call float @lml_safe_sqrtf(float %c2max)
  %small = fcmp olt float %s2max, f0x3A33A102 ; sin^2(1.5 degrees)
  %width0 = fsub float 1.0, %cmax
  %width1 = fmul float %s2max, 0.5
  %width = select i1 %small, float %width1, float %width0
  %omega = fmul float f0x40C90FDB, %width
  %pdf = fdiv float 1.0, %omega
  br i1 %generate, label %sample, label %done
sample:
  %x = extractvalue %struct.Vec2f %u, 0
  %y = extractvalue %struct.Vec2f %u, 1
  %negw = fneg float %width0
  %c0.mul = fmul float %negw, %x
  %c0 = fadd float 1.0, %c0.mul
  %c02 = fmul float %c0, %c0
  %s20 = fsub float 1.0, %c02
  %s21 = fmul float %s2max, %x
  %s2 = select i1 %small, float %s21, float %s20
  %c21 = fsub float 1.0, %s21
  %c1 = call float @lml_safe_sqrtf(float %c21)
  %c = select i1 %small, float %c1, float %c0
  %a = fdiv float %s2, %smax
  %b = fdiv float %s2, %s2max
  %rem = fsub float 1.0, %b
  %rad = call float @lml_safe_sqrtf(float %rem)
  %ca.mul = fmul float %c, %rad
  %ca = fadd float %a, %ca.mul
  %ca2 = fmul float %ca, %ca
  %sa2 = fsub float 1.0, %ca2
  %sa = call float @lml_safe_sqrtf(float %sa2)
  %phi = fmul float %y, f0x40C90FDB
  %phi_sc_pair = call { float, float } @pbrt_sincos(float %phi)
  %co = extractvalue { float, float } %phi_sc_pair, 1
  %sn = extractvalue { float, float } %phi_sc_pair, 0
  %wx = fmul float %co, %sa
  %wy = fmul float %sn, %sa
  %w = call %struct.Vec3f @pbrt_vec3_make(float %wx, float %wy, float %ca)
  %mw = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w)
  %axis = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %to)
  %frame = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %axis)
  %n = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %frame, %struct.Vec3f %mw)
  %offset = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n, float %r)
  %p = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %center, %struct.Vec3f %offset)
  %rp_err = call %struct.Vec3f @emitter_error(%struct.Vec3f %p, i32 5)
  %pi = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %p, %struct.Vec3f %rp_err)
  %world = extractvalue { %struct.Vec3f, %struct.Vec3f } %pi, 0
  %pe = extractvalue { %struct.Vec3f, %struct.Vec3f } %pi, 1
  %mi = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %obj = call %struct.Vec3f @mat4_apply_point_affine(ptr %mi, %struct.Vec3f %p)
  %uv = call %struct.Vec2f @emitter_sphere_uv(ptr %shape, %struct.Vec3f %obj, float %r)
  %rvp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %rv = load i32, ptr %rvp, align 4
  %flip = trunc i32 %rv to i1
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n)
  %normal = select i1 %flip, %struct.Vec3f %nn, %struct.Vec3f %n
  store %struct.Vec3f %world, ptr %out_p, align 4
  store %struct.Vec3f %pe, ptr %out_err, align 4
  store %struct.Vec3f %normal, ptr %out_n, align 4
  store %struct.Vec2f %uv, ptr %out_uv, align 4
  br label %done
done:
  ret float %pdf
}

declare { %struct.Vec2f, float } @pbrt_patch_area_uv(ptr captures(none), %struct.Vec2f) nounwind memory(read)
declare float @pbrt_patch_area_pdf(ptr captures(none), %struct.Vec2f) nounwind memory(read)

define dso_local i32 @pbrt_shape_sample_emitter(ptr %shape, %struct.Vec2f %u, ptr %out_p, ptr %out_n, ptr %out_uv, ptr %out_err) nounwind {
entry:
  %pdf = alloca float, align 4
  %face = call i32 @pbrt_shape_sample_emitter_pdf(ptr %shape, %struct.Vec2f %u, ptr %out_p, ptr %out_n, ptr %out_uv, ptr %out_err, ptr %pdf)
  ret i32 %face
}

; The caller supplies the uniform area density. Patches override it with
; the UV proposal divided by the Jacobian at the actual sampled UV.
define dso_local i32 @pbrt_shape_sample_emitter_pdf(ptr %shape, %struct.Vec2f %u, ptr %out_p, ptr %out_n, ptr %out_uv, ptr %out_err, ptr %out_pdf) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %x = extractvalue %struct.Vec2f %u, 0
  %y = extractvalue %struct.Vec2f %u, 1
  %kind = load i32, ptr %shape, align 4
  %patch = icmp eq i32 %kind, 3
  br i1 %patch, label %bilinear, label %quadric
bilinear:
  %patch_data = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %data = load ptr, ptr %patch_data, align 8
  %proposal = call { %struct.Vec2f, float } @pbrt_patch_area_uv(ptr %data, %struct.Vec2f %u)
  %patch_uv = extractvalue { %struct.Vec2f, float } %proposal, 0
  %param_pdf = extractvalue { %struct.Vec2f, float } %proposal, 1
  %pu = extractvalue %struct.Vec2f %patch_uv, 0
  %pv = extractvalue %struct.Vec2f %patch_uv, 1
  ; Use the hit routine's UV interpolation and orientation, including custom ST.
  %zaxis = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %cross = call %struct.Vec3f @pbrt_bilinear_surface(ptr %shape, i32 -1, %struct.Vec3f %zaxis, float 0.0, float %pu, float %pv, ptr %si)
  %jac = call float @pbrt_vec3_len(%struct.Vec3f %cross)
  %positive = fcmp ogt float %jac, 0.0
  %den = select i1 %positive, float %jac, float 1.0
  %area_pdf = fdiv float %param_pdf, %den
  %density = select i1 %positive, float %area_pdf, float 0.0
  store float %density, ptr %out_pdf, align 4
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %stp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %fp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %face = load i32, ptr %fp, align 4
  %ep = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %ebl = load %struct.Vec3f, ptr %ep, align 4
  store %struct.Vec3f %ebl, ptr %out_err, align 4
  %pbl = load %struct.Vec3f, ptr %si, align 4
  %nbl = load %struct.Vec3f, ptr %np, align 4
  %st = load %struct.Vec2f, ptr %stp, align 4
  store %struct.Vec3f %pbl, ptr %out_p, align 4
  store %struct.Vec3f %nbl, ptr %out_n, align 4
  store %struct.Vec2f %st, ptr %out_uv, align 4
  ret i32 %face
quadric:
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %rp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %ap = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %bp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %pp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %r = load float, ptr %rp, align 4
  %a = load float, ptr %ap, align 4
  %b = load float, ptr %bp, align 4
  %pm = load float, ptr %pp, align 4
  switch i32 %kind, label %cylinder [ i32 0, label %sphere i32 1, label %disk ]
sphere:
  ; Sphere::Sample(u) and Disk::Sample(u) use the full mappings even
  ; on cuts. Limits enter UVs and Area(), not these two distributions.
  %dir = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u)
  %sp0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dir, float %r)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %sp0)
  %sr = fdiv float %r, %len
  %sp = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sp0, float %sr)
  %se = call %struct.Vec3f @emitter_error(%struct.Vec3f %sp, i32 5)
  %suv = call %struct.Vec2f @emitter_sphere_uv(ptr %shape, %struct.Vec3f %sp, float %r)
  br label %emit
disk:
  %pd = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u)
  %dx = extractvalue %struct.Vec2f %pd, 0
  %dy = extractvalue %struct.Vec2f %pd, 1
  %px = fmul float %r, %dx
  %py = fmul float %r, %dy
  %dp = call %struct.Vec3f @pbrt_vec3_make(float %px, float %py, float %a)
  %du = call float @emitter_azimuth(float %dx, float %dy, float %pm)
  %xx = fmul float %px, %px
  %yy = fmul float %py, %py
  %rr = fadd float %xx, %yy
  %rd = call float @llvm.sqrt.f32(float %rr)
  %d0 = fsub float %r, %rd
  %dr = fsub float %r, %b
  %dv = fdiv float %d0, %dr
  %du0 = insertvalue %struct.Vec2f poison, float %du, 0
  %duv = insertvalue %struct.Vec2f %du0, float %dv, 1
  br label %emit
cylinder:
  %omx = fsub float 1.0, %x
  %z0 = fmul float %omx, %a
  %z1 = fmul float %x, %b
  %z = fadd float %z0, %z1
  %phi = fmul float %y, %pm
  %phi_sc_pair = call { float, float } @pbrt_sincos(float %phi)
  %co = extractvalue { float, float } %phi_sc_pair, 1
  %sn = extractvalue { float, float } %phi_sc_pair, 0
  %cx = fmul float %co, %r
  %cy = fmul float %sn, %r
  %cn0 = call %struct.Vec3f @pbrt_vec3_make(float %cx, float %cy, float 0.0)
  %hr = call float @pbrt_vec3_len(%struct.Vec3f %cn0)
  %ratio = fdiv float %r, %hr
  %cn = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %cn0, float %ratio)
  %cp = insertvalue %struct.Vec3f %cn, float %z, 2
  %ce = call %struct.Vec3f @emitter_error(%struct.Vec3f %cn, i32 3)
  %cu = fdiv float %phi, %pm
  %dz = fsub float %z, %a
  %span = fsub float %b, %a
  %cv = fdiv float %dz, %span
  %cu0 = insertvalue %struct.Vec2f poison, float %cu, 0
  %cuv = insertvalue %struct.Vec2f %cu0, float %cv, 1
  br label %emit
emit:
  %obj = phi %struct.Vec3f [ %sp, %sphere ], [ %dp, %disk ], [ %cp, %cylinder ]
  %error = phi %struct.Vec3f [ %se, %sphere ], [ zeroinitializer, %disk ], [ %ce, %cylinder ]
  %no = phi %struct.Vec3f [ %sp, %sphere ], [ { float 0.0, float 0.0, float 1.0 }, %disk ], [ %cn, %cylinder ]
  %uv = phi %struct.Vec2f [ %suv, %sphere ], [ %duv, %disk ], [ %cuv, %cylinder ]
  %bounds = call { %struct.Vec3f, %struct.Vec3f } @pbrt_point_bounds(%struct.Vec3f %obj, %struct.Vec3f %error)
  %po = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 0
  %eo = extractvalue { %struct.Vec3f, %struct.Vec3f } %bounds, 1
  %render = call { %struct.Vec3f, %struct.Vec3f } @pbrt_transform_hit_bounds(ptr %xf, %struct.Vec3f %po, %struct.Vec3f %eo)
  %world = extractvalue { %struct.Vec3f, %struct.Vec3f } %render, 0
  %pe = extractvalue { %struct.Vec3f, %struct.Vec3f } %render, 1
  %nw = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf, %struct.Vec3f %no)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nw)
  %rvp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %rv = load i32, ptr %rvp, align 4
  %flip = trunc i32 %rv to i1
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n)
  %normal = select i1 %flip, %struct.Vec3f %nn, %struct.Vec3f %n
  store %struct.Vec3f %world, ptr %out_p, align 4
  store %struct.Vec3f %pe, ptr %out_err, align 4
  store %struct.Vec3f %normal, ptr %out_n, align 4
  store %struct.Vec2f %uv, ptr %out_uv, align 4
  ret i32 0
}

; Quadrics use the object-space area. Patch density is local to the hit.
define dso_local float @pbrt_shape_emitter_pdf(ptr captures(none) %shape, %struct.Vec2f %st, float %area) nounwind memory(read) {
entry:
  %kind = load i32, ptr %shape, align 4
  %patch = icmp eq i32 %kind, 3
  br i1 %patch, label %bilinear, label %quadric
quadric:
  %inv = fdiv float 1.0, %area
  ret float %inv
bilinear:
  %ep = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %data = load ptr, ptr %ep, align 8
  %pdf = call float @pbrt_patch_area_pdf(ptr %data, %struct.Vec2f %st)
  ret float %pdf
}
