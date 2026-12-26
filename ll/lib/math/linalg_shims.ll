; lib/math/linalg_shims.ll -- Zero-overhead alwaysinline forwarding shims from
; @pbrt_* linear algebra, noise, and cubic Bezier symbols to lml-ext/linalg (@lml_*).

%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }

; ============================================================================
; Upstream lml-ext/linalg Declarations
; ============================================================================

declare %struct.Vec3f @lml_vec3_make(float, float, float)
declare %struct.Vec3f @lml_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @lml_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @lml_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @lml_vec3_neg(%struct.Vec3f)
declare float @lml_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare float @lml_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @lml_vec3_cross_compensated(%struct.Vec3f, %struct.Vec3f)
declare float @lml_vec3_len_sq(%struct.Vec3f)
declare float @lml_vec3_len_f32(%struct.Vec3f)
declare %struct.Vec3f @lml_vec3_normalize_f32(%struct.Vec3f)
declare %struct.Vec3f @lml_vec3_face_forward(%struct.Vec3f, %struct.Vec3f)
declare void @lml_orthonormal_basis_from_unit_vector(%struct.Vec3f, ptr, ptr)
declare float @lml_angle_between_unit_vectors_rad_f32(%struct.Vec3f, %struct.Vec3f)
declare %struct.Frame @lml_frame_from_unit_z(%struct.Vec3f)
declare %struct.Vec3f @lml_frame_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @lml_frame_from_local(%struct.Frame, %struct.Vec3f)
declare i32 @lml_octahedral_encode(%struct.Vec3f)
declare %struct.Vec3f @lml_octahedral_decode_f32(i32)
declare %struct.Bounds3f @lml_bounds3_empty()
declare %struct.Bounds3f @lml_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @lml_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare float @lml_bounds3_surface_area(%struct.Bounds3f)
declare i32 @lml_bounds3_longest_axis(%struct.Bounds3f)
declare i32 @lml_bounds3_intersects_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)

declare void @lml_mat3_identity(ptr)
declare void @lml_mat3_mul_compensated(ptr, ptr, ptr)
declare %struct.Vec3f @lml_mat3_mul_vec3(ptr, %struct.Vec3f)
declare i32 @lml_mat3_invert_compensated(ptr, ptr)
declare void @lml_mat4_identity(ptr)
declare void @lml_mat4_transpose(ptr, ptr)
declare void @lml_mat4_mul_compensated(ptr, ptr, ptr)
declare i32 @lml_mat4_invert_compensated(ptr, ptr)
declare void @lml_xform_identity(ptr)
declare void @lml_xform_translate(%struct.Vec3f, ptr)
declare void @lml_xform_scale(float, float, float, ptr)
declare void @lml_xform_rotate_deg_f32(float, %struct.Vec3f, ptr)
declare void @lml_xform_mul_compensated(ptr, ptr, ptr)
declare %struct.Vec3f @lml_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @lml_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec3f @lml_xform_apply_normal(ptr, %struct.Vec3f)
declare void @lml_xform_look_at_compensated(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare void @lml_xform_perspective_fov_deg_f32(float, float, float, ptr)

declare float @lml_perlin_noise3(float, float, float)
declare %struct.Vec3f @lml_eval_cubic_bezier(ptr, float, ptr)

; ============================================================================
; Vec3f / Frame / Octahedral / Bounds3f Forwarding Shims
; ============================================================================

define dso_local %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_add(%struct.Vec3f %a, %struct.Vec3f %b)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %b)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %a, float %s) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_scale(%struct.Vec3f %a, float %s)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_neg(%struct.Vec3f %a)
  ret %struct.Vec3f %r
}

define dso_local float @pbrt_vec3_dot(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %r = call float @lml_vec3_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  ret float %r
}

define dso_local float @pbrt_vec3_abs_dot(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %r = call float @lml_vec3_abs_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_cross_compensated(%struct.Vec3f %a, %struct.Vec3f %b)
  ret %struct.Vec3f %r
}

define dso_local float @pbrt_vec3_len_sq(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %r = call float @lml_vec3_len_sq(%struct.Vec3f %a)
  ret float %r
}

define dso_local float @pbrt_vec3_len(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %r = call float @lml_vec3_len_f32(%struct.Vec3f %a)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_normalize_f32(%struct.Vec3f %a)
  ret %struct.Vec3f %r
}

; Match the CPU reference's y*y-first length reduction for surface normals,
; interaction outgoing directions, and microfacet hemisphere stretches.
define dso_local %struct.Vec3f @pbrt_vec3_normalize_y_first(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %yy = fmul float %y, %y
  %xy = call float @llvm.fma.f32(float %x, float %x, float %yy)
  %l2 = call float @llvm.fma.f32(float %z, float %z, float %xy)
  %l = call float @llvm.sqrt.f32(float %l2)
  %positive = fcmp ogt float %l, 0.0
  %finite = fcmp olt float %l, 0x7FF0000000000000
  %ok = and i1 %positive, %finite
  br i1 %ok, label %normal, label %degenerate
normal:
  %nx = fdiv float %x, %l
  %ny = fdiv float %y, %l
  %nz = fdiv float %z, %l
  %r = call %struct.Vec3f @pbrt_vec3_make(float %nx, float %ny, float %nz)
  ret %struct.Vec3f %r
degenerate:
  ret %struct.Vec3f zeroinitializer
}

define dso_local %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %v, %struct.Vec3f %ref) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_vec3_face_forward(%struct.Vec3f %v, %struct.Vec3f %ref)
  ret %struct.Vec3f %r
}

define dso_local void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %v1, ptr %out_v2, ptr %out_v3) nounwind alwaysinline {
  call void @lml_orthonormal_basis_from_unit_vector(%struct.Vec3f %v1, ptr %out_v2, ptr %out_v3)
  ret void
}

define dso_local float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %v1, %struct.Vec3f %v2) nounwind memory(none) alwaysinline {
  %r = call float @lml_angle_between_unit_vectors_rad_f32(%struct.Vec3f %v1, %struct.Vec3f %v2)
  ret float %r
}

define dso_local %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %z) nounwind memory(none) alwaysinline {
  %r = call %struct.Frame @lml_frame_from_unit_z(%struct.Vec3f %z)
  ret %struct.Frame %r
}

declare float @llvm.fma.f32(float, float, float)
declare float @llvm.sqrt.f32(float)

; Local direction bits seed layered walks. The reference CPU rounds X
; first for tangent projections, Y first for the normal and tangent length.
; Keep camera, portal and other non-shading frames independent of this order.
define internal float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %a, i1 %y_first) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %v0 = select i1 %y_first, float %y, float %x
  %a0 = select i1 %y_first, float %ay, float %ax
  %v1 = select i1 %y_first, float %x, float %y
  %a1 = select i1 %y_first, float %ax, float %ay
  %first = fmul float %v0, %a0
  %xy = call float @llvm.fma.f32(float %v1, float %a1, float %first)
  %r = call float @llvm.fma.f32(float %z, float %az, float %xy)
  ret float %r
}

; v4's Vector3f/Normal3f overload compensates the Y/Z sum. Do not use
; this for Vector3f/Vector3f projections into a local frame.
define dso_local float @pbrt_dot_normal(%struct.Vec3f %v, %struct.Vec3f %n) nounwind memory(none) alwaysinline {
entry:
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %vz = extractvalue %struct.Vec3f %v, 2
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %zz = fmul float %nz, %vz
  %neg = fneg float %zz
  %err = call float @llvm.fma.f32(float %nz, float %vz, float %neg)
  %sum = call float @llvm.fma.f32(float %ny, float %vy, float %zz)
  %yz = fadd float %sum, %err
  %d = call float @llvm.fma.f32(float %nx, float %vx, float %yz)
  ret float %d
}

define dso_local float @pbrt_abs_dot_normal(%struct.Vec3f %v, %struct.Vec3f %n) nounwind memory(none) alwaysinline {
entry:
  %d = call float @pbrt_dot_normal(%struct.Vec3f %v, %struct.Vec3f %n)
  %r = call float @llvm.fabs.f32(float %d)
  ret float %r
}

; BSDF::LocalToRender rounds the tangent product before adding the
; bitangent and normal products in the reference CPU build.
define dso_local %struct.Vec3f @pbrt_bsdf_from_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %sx = extractvalue %struct.Frame %fr, 0, 0
  %tx = extractvalue %struct.Frame %fr, 1, 0
  %nx = extractvalue %struct.Frame %fr, 2, 0
  %px = fmul float %x, %sx
  %qx = call float @llvm.fma.f32(float %y, float %tx, float %px)
  %rx = call float @llvm.fma.f32(float %z, float %nx, float %qx)
  %sy = extractvalue %struct.Frame %fr, 0, 1
  %ty = extractvalue %struct.Frame %fr, 1, 1
  %ny = extractvalue %struct.Frame %fr, 2, 1
  %py = fmul float %x, %sy
  %qy = call float @llvm.fma.f32(float %y, float %ty, float %py)
  %ry = call float @llvm.fma.f32(float %z, float %ny, float %qy)
  %sz = extractvalue %struct.Frame %fr, 0, 2
  %tz = extractvalue %struct.Frame %fr, 1, 2
  %nz = extractvalue %struct.Frame %fr, 2, 2
  %pz = fmul float %x, %sz
  %qz = call float @llvm.fma.f32(float %y, float %tz, float %pz)
  %rz = call float @llvm.fma.f32(float %z, float %nz, float %qz)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %s = extractvalue %struct.Frame %fr, 0
  %t = extractvalue %struct.Frame %fr, 1
  %n = extractvalue %struct.Frame %fr, 2
  %x = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %s, i1 false)
  %y = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %t, i1 false)
  %z = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %n, i1 true)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local_f_wi(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %s = extractvalue %struct.Frame %fr, 0
  %t = extractvalue %struct.Frame %fr, 1
  %n = extractvalue %struct.Frame %fr, 2
  %x = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %s, i1 false)
  %y = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %t, i1 false)
  %z = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %n, i1 false)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local_pdf_wo(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %s = extractvalue %struct.Frame %fr, 0
  %t = extractvalue %struct.Frame %fr, 1
  %n = extractvalue %struct.Frame %fr, 2
  %x = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %s, i1 true)
  %y = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %t, i1 true)
  %z = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %n, i1 true)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local_pdf_wi(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %s = extractvalue %struct.Frame %fr, 0
  %t = extractvalue %struct.Frame %fr, 1
  %n = extractvalue %struct.Frame %fr, 2
  %x = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %s, i1 true)
  %y = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %t, i1 true)
  %z = call float @shading_dot(%struct.Vec3f %v, %struct.Vec3f %n, i1 false)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

; BSDF::BSDF and NormalMap use FromXZ(Normalize(dpdu), ns). Rebuilding
; the tangent from y changes the local direction hashed by layered walks.
define dso_local %struct.Frame @pbrt_shading_frame(%struct.Vec3f %dpdu, %struct.Vec3f %ns) nounwind memory(none) {
entry:
  %length2 = call float @shading_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdu, i1 true)
  %valid = fcmp ogt float %length2, 0.0
  br i1 %valid, label %normalize, label %degenerate
normalize:
  %length = call float @llvm.sqrt.f32(float %length2)
  %du0 = extractvalue %struct.Vec3f %dpdu, 0
  %du1 = extractvalue %struct.Vec3f %dpdu, 1
  %du2 = extractvalue %struct.Vec3f %dpdu, 2
  %x0 = fdiv float %du0, %length
  %x1 = fdiv float %du1, %length
  %x2 = fdiv float %du2, %length
  %x = call %struct.Vec3f @pbrt_vec3_make(float %x0, float %x1, float %x2)
  %y = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ns, %struct.Vec3f %x)
  %y2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %y)
  %defined = fcmp ogt float %y2, 0.0
  br i1 %defined, label %from_xz, label %degenerate
from_xz:
  %fr0 = insertvalue %struct.Frame poison, %struct.Vec3f %x, 0
  %fr1 = insertvalue %struct.Frame %fr0, %struct.Vec3f %y, 1
  %fr = insertvalue %struct.Frame %fr1, %struct.Vec3f %ns, 2
  ret %struct.Frame %fr
degenerate:
  %fallback = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %ns)
  ret %struct.Frame %fallback
}

declare float @llvm.fabs.f32(float)

; A row of RotateFromTo(from, to). Apply the two reflections in the
; reference matrix order; a generic Frame::FromZ rotates the footprint.
define internal %struct.Vec3f @rotation_row(%struct.Vec3f %unit, %struct.Vec3f %u, %struct.Vec3f %v, float %ui, float %vi, float %a, float %b, float %c) nounwind memory(none) alwaysinline {
entry:
  %au = fmul float %a, %ui
  %bv = fmul float %b, %vi
  %cv = fmul float %c, %vi
  %t0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %u, float %au)
  %t1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %v, float %bv)
  %t2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %u, float %cv)
  %r0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %unit, %struct.Vec3f %t0)
  %r1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %r0, %struct.Vec3f %t1)
  %r = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %r1, %struct.Vec3f %t2)
  ret %struct.Vec3f %r
}

define dso_local %struct.Frame @pbrt_rotate_from_to_rows(%struct.Vec3f %from, %struct.Vec3f %to) nounwind memory(none) {
entry:
  %x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %y = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %fx = extractvalue %struct.Vec3f %from, 0
  %ax = call float @llvm.fabs.f32(float %fx)
  %fy = extractvalue %struct.Vec3f %from, 1
  %tx = extractvalue %struct.Vec3f %to, 0
  %ty = extractvalue %struct.Vec3f %to, 1
  %ay = call float @llvm.fabs.f32(float %fy)
  %bx = call float @llvm.fabs.f32(float %tx)
  %by = call float @llvm.fabs.f32(float %ty)
  %ax_ok = fcmp olt float %ax, 0x3FE70A3D80000000 ; 0.72f
  %bx_ok = fcmp olt float %bx, 0x3FE70A3D80000000
  %ay_ok = fcmp olt float %ay, 0x3FE70A3D80000000
  %by_ok = fcmp olt float %by, 0x3FE70A3D80000000
  %use_x = and i1 %ax_ok, %bx_ok
  %use_y = and i1 %ay_ok, %by_ok
  %yz = select i1 %use_y, %struct.Vec3f %y, %struct.Vec3f %z
  %refl = select i1 %use_x, %struct.Vec3f %x, %struct.Vec3f %yz
  %u = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %refl, %struct.Vec3f %from)
  %v = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %refl, %struct.Vec3f %to)
  %uu = call float @pbrt_vec3_len_sq(%struct.Vec3f %u)
  %vv = call float @pbrt_vec3_len_sq(%struct.Vec3f %v)
  %uv = call float @pbrt_vec3_dot(%struct.Vec3f %u, %struct.Vec3f %v)
  %a = fdiv float 2.0, %uu
  %b = fdiv float 2.0, %vv
  %num = fmul float 4.0, %uv
  %den = fmul float %uu, %vv
  %c = fdiv float %num, %den
  %ux = extractvalue %struct.Vec3f %u, 0
  %uy = extractvalue %struct.Vec3f %u, 1
  %uz = extractvalue %struct.Vec3f %u, 2
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %vz = extractvalue %struct.Vec3f %v, 2
  %rx = call %struct.Vec3f @rotation_row(%struct.Vec3f %x, %struct.Vec3f %u, %struct.Vec3f %v, float %ux, float %vx, float %a, float %b, float %c)
  %ry = call %struct.Vec3f @rotation_row(%struct.Vec3f %y, %struct.Vec3f %u, %struct.Vec3f %v, float %uy, float %vy, float %a, float %b, float %c)
  %rz = call %struct.Vec3f @rotation_row(%struct.Vec3f %z, %struct.Vec3f %u, %struct.Vec3f %v, float %uz, float %vz, float %a, float %b, float %c)
  %f0 = insertvalue %struct.Frame poison, %struct.Vec3f %rx, 0
  %f1 = insertvalue %struct.Frame %f0, %struct.Vec3f %ry, 1
  %f = insertvalue %struct.Frame %f1, %struct.Vec3f %rz, 2
  ret %struct.Frame %f
}

define dso_local %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_frame_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @pbrt_bsdf_from_local(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local i32 @pbrt_octahedral_encode(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
  %r = call i32 @lml_octahedral_encode(%struct.Vec3f %v)
  ret i32 %r
}

define dso_local %struct.Vec3f @pbrt_octahedral_decode(i32 %packed) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_octahedral_decode_f32(i32 %packed)
  ret %struct.Vec3f %r
}

define dso_local %struct.Bounds3f @pbrt_bounds3_empty() nounwind memory(none) alwaysinline {
  %r = call %struct.Bounds3f @lml_bounds3_empty()
  ret %struct.Bounds3f %r
}

define dso_local %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b, %struct.Vec3f %p) nounwind memory(none) alwaysinline {
  %r = call %struct.Bounds3f @lml_bounds3_union_pt(%struct.Bounds3f %b, %struct.Vec3f %p)
  ret %struct.Bounds3f %r
}

define dso_local %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %a, %struct.Bounds3f %b) nounwind memory(none) alwaysinline {
  %r = call %struct.Bounds3f @lml_bounds3_union_box(%struct.Bounds3f %a, %struct.Bounds3f %b)
  ret %struct.Bounds3f %r
}

define dso_local float @pbrt_bounds3_surface_area(%struct.Bounds3f %b) nounwind memory(none) alwaysinline {
  %r = call float @lml_bounds3_surface_area(%struct.Bounds3f %b)
  ret float %r
}

define dso_local i32 @pbrt_bounds3_longest_axis(%struct.Bounds3f %b) nounwind memory(none) alwaysinline {
  %r = call i32 @lml_bounds3_longest_axis(%struct.Bounds3f %b)
  ret i32 %r
}

define dso_local i32 @pbrt_bounds3_intersects_ray(ptr %bounds_p, %struct.Vec3f %ray_o, %struct.Vec3f %inv_d, float %ray_tmax, i32 %dir_is_neg_mask) nounwind memory(read) alwaysinline {
  %r = call i32 @lml_bounds3_intersects_ray(ptr %bounds_p, %struct.Vec3f %ray_o, %struct.Vec3f %inv_d, float %ray_tmax, i32 %dir_is_neg_mask)
  ret i32 %r
}

; ============================================================================
; Mat3 / Mat4 / Transform Forwarding Shims
; ============================================================================

define dso_local void @pbrt_mat3_identity(ptr %out) nounwind alwaysinline {
  call void @lml_mat3_identity(ptr %out)
  ret void
}

define dso_local void @pbrt_mat3_mul(ptr %a, ptr %b, ptr %out) nounwind alwaysinline {
  call void @lml_mat3_mul_compensated(ptr %a, ptr %b, ptr %out)
  ret void
}

define dso_local %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %m, %struct.Vec3f %v) nounwind memory(read) alwaysinline {
  %r = call %struct.Vec3f @lml_mat3_mul_vec3(ptr %m, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local i32 @pbrt_mat3_invert(ptr %m, ptr %out) nounwind alwaysinline {
  %r = call i32 @lml_mat3_invert_compensated(ptr %m, ptr %out)
  ret i32 %r
}

define dso_local void @pbrt_mat4_identity(ptr %out) nounwind alwaysinline {
  call void @lml_mat4_identity(ptr %out)
  ret void
}

define dso_local void @pbrt_mat4_transpose(ptr %m, ptr %out) nounwind alwaysinline {
  call void @lml_mat4_transpose(ptr %m, ptr %out)
  ret void
}

define dso_local void @pbrt_mat4_mul(ptr %a, ptr %b, ptr %out) nounwind alwaysinline {
  call void @lml_mat4_mul_compensated(ptr %a, ptr %b, ptr %out)
  ret void
}

define dso_local i32 @pbrt_mat4_invert(ptr %m, ptr %out) nounwind alwaysinline {
  %r = call i32 @lml_mat4_invert_compensated(ptr %m, ptr %out)
  ret i32 %r
}

define dso_local void @pbrt_xform_identity(ptr %out) nounwind alwaysinline {
  call void @lml_xform_identity(ptr %out)
  ret void
}

define dso_local void @pbrt_xform_translate(%struct.Vec3f %d, ptr %out) nounwind alwaysinline {
  call void @lml_xform_translate(%struct.Vec3f %d, ptr %out)
  ret void
}

define dso_local void @pbrt_xform_scale(float %sx, float %sy, float %sz, ptr %out) nounwind alwaysinline {
  call void @lml_xform_scale(float %sx, float %sy, float %sz, ptr %out)
  ret void
}

define dso_local void @pbrt_xform_rotate_deg(float %theta_deg, %struct.Vec3f %axis, ptr %out) nounwind alwaysinline {
  call void @lml_xform_rotate_deg_f32(float %theta_deg, %struct.Vec3f %axis, ptr %out)
  ret void
}

define dso_local void @pbrt_xform_mul(ptr %t1, ptr %t2, ptr %out) nounwind alwaysinline {
  call void @lml_xform_mul_compensated(ptr %t1, ptr %t2, ptr %out)
  ret void
}

define dso_local %struct.Vec3f @pbrt_mat4_apply_point(ptr %m, %struct.Vec3f %p) nounwind memory(read) alwaysinline {
  %r = call %struct.Vec3f @lml_mat4_apply_point(ptr %m, %struct.Vec3f %p)
  ret %struct.Vec3f %r
}

; Transform::Apply(Vector3f) uses separate products and left-to-right sums.
define dso_local %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m, %struct.Vec3f %v) nounwind memory(read) alwaysinline {
entry:
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %vz = extractvalue %struct.Vec3f %v, 2
  %p0 = getelementptr %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 0
  %p1 = getelementptr %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 1
  %p2 = getelementptr %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 2
  %r0 = load <4 x float>, ptr %p0, align 16
  %r1 = load <4 x float>, ptr %p1, align 16
  %r2 = load <4 x float>, ptr %p2, align 16
  %m00 = extractelement <4 x float> %r0, i32 0
  %m01 = extractelement <4 x float> %r0, i32 1
  %m02 = extractelement <4 x float> %r0, i32 2
  %m10 = extractelement <4 x float> %r1, i32 0
  %m11 = extractelement <4 x float> %r1, i32 1
  %m12 = extractelement <4 x float> %r1, i32 2
  %m20 = extractelement <4 x float> %r2, i32 0
  %m21 = extractelement <4 x float> %r2, i32 1
  %m22 = extractelement <4 x float> %r2, i32 2
  %x_y = fmul float %m01, %vy
  %x_xy_product = fmul float %m00, %vx
  %x_xy = fadd float %x_xy_product, %x_y
  %rx_product = fmul float %m02, %vz
  %rx = fadd float %rx_product, %x_xy
  %y_y = fmul float %m11, %vy
  %y_xy_product = fmul float %m10, %vx
  %y_xy = fadd float %y_xy_product, %y_y
  %ry_product = fmul float %m12, %vz
  %ry = fadd float %ry_product, %y_xy
  %z_y = fmul float %m21, %vy
  %z_xy_product = fmul float %m20, %vx
  %z_xy = fadd float %z_xy_product, %z_y
  %rz_product = fmul float %m22, %vz
  %rz = fadd float %rz_product, %z_xy
  %o0 = insertvalue %struct.Vec3f poison, float %rx, 0
  %o1 = insertvalue %struct.Vec3f %o0, float %ry, 1
  %o2 = insertvalue %struct.Vec3f %o1, float %rz, 2
  ret %struct.Vec3f %o2
}

define dso_local %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf, %struct.Vec3f %n) nounwind memory(read) alwaysinline {
  %r = call %struct.Vec3f @lml_xform_apply_normal(ptr %xf, %struct.Vec3f %n)
  ret %struct.Vec3f %r
}

define dso_local void @pbrt_xform_look_at(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %out) nounwind alwaysinline {
  call void @lml_xform_look_at_compensated(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %out)
  ret void
}

define dso_local void @pbrt_xform_perspective_fov_deg(float %fov_deg, float %n, float %f, ptr %out) nounwind alwaysinline {
  call void @lml_xform_perspective_fov_deg_f32(float %fov_deg, float %n, float %f, ptr %out)
  ret void
}

; ============================================================================
; Perlin Noise & Cubic Bezier Forwarding Shims
; ============================================================================

define dso_local float @pbrt_perlin_noise3(float %x, float %y, float %z) nounwind memory(read) alwaysinline {
  %r = call float @lml_perlin_noise3(float %x, float %y, float %z)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_eval_cubic_bezier(ptr %cp4, float %u, ptr %out_deriv) nounwind alwaysinline {
  %r = call %struct.Vec3f @lml_eval_cubic_bezier(ptr %cp4, float %u, ptr %out_deriv)
  ret %struct.Vec3f %r
}
