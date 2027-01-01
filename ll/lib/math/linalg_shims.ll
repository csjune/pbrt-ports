; lib/math/linalg_shims.ll -- Zero-overhead alwaysinline forwarding shims from
; @pbrt_* linear algebra and cubic Bezier symbols to lml-ext/linalg (@lml_*).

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
declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)
declare void @lml_orthonormal_basis_from_unit_vector(%struct.Vec3f, ptr, ptr)
declare float @pbrt_cpu_safe_asinf(float) nounwind memory(none)
declare %struct.Frame @lml_frame_from_unit_z(%struct.Vec3f)
declare %struct.Vec3f @lml_frame_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @lml_frame_from_local(%struct.Frame, %struct.Vec3f)
declare i32 @lml_octahedral_encode(%struct.Vec3f)
declare float @llvm.copysign.f32(float, float)
declare %struct.Bounds3f @lml_bounds3_empty()
declare %struct.Bounds3f @lml_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @lml_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare float @lml_bounds3_surface_area(%struct.Bounds3f)
declare i32 @lml_bounds3_longest_axis(%struct.Bounds3f)
declare i32 @lml_bounds3_intersects_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)

declare void @lml_mat3_identity(ptr)
declare i32 @lml_mat3_invert_compensated(ptr, ptr)
declare void @lml_mat4_identity(ptr)
declare void @lml_mat4_transpose(ptr, ptr)
declare void @lml_mat4_mul_compensated(ptr, ptr, ptr)
declare i32 @lml_mat4_invert_compensated(ptr, ptr)
declare void @lml_xform_identity(ptr)
declare void @lml_xform_translate(%struct.Vec3f, ptr)
declare void @lml_xform_scale(float, float, float, ptr)
declare float @pbrt_cpu_sinf(float) nounwind memory(none)
declare float @pbrt_cpu_cosf(float) nounwind memory(none)
declare void @lml_xform_mul_compensated(ptr, ptr, ptr)
declare %struct.Vec3f @lml_mat4_apply_vec(ptr, %struct.Vec3f)
declare void @lml_xform_perspective_fov_deg_f32(float, float, float, ptr)

declare float @llvm.floor.f32(float) nounwind memory(none)
declare float @pbrt_lerp(float, float, float) nounwind memory(none)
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
  %r = call float @pbrt_shading_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  ret float %r
}

define dso_local float @pbrt_vec3_abs_dot(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %d = call float @pbrt_shading_dot(%struct.Vec3f %a, %struct.Vec3f %b)
  %r = call float @llvm.fabs.f32(float %d)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %x = call float @pbrt_diff_of_products(float %ay, float %bz, float %az, float %by)
  %y = call float @pbrt_diff_of_products(float %az, float %bx, float %ax, float %bz)
  %z = call float @pbrt_diff_of_products(float %ax, float %by, float %ay, float %bx)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define dso_local float @pbrt_vec3_len_sq(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %r = call float @pbrt_shading_dot(%struct.Vec3f %a, %struct.Vec3f %a)
  ret float %r
}

; SurfaceInteraction::SetShadingGeometry scales the two tangents together.
; A squared length can overflow even when every component is finite. The
; largest finite double takes at most 38 divisions, so an infinite input
; cannot cause an endless loop.
define dso_local { %struct.Vec3f, %struct.Vec3f } @pbrt_shading_tangents(%struct.Vec3f %u, %struct.Vec3f %v) nounwind memory(none) {
entry:
  br label %check
check:
  %du = phi %struct.Vec3f [ %u, %entry ], [ %su, %divide ]
  %dv = phi %struct.Vec3f [ %v, %entry ], [ %sv, %divide ]
  %i = phi i32 [ 0, %entry ], [ %next, %divide ]
  %lu = call float @pbrt_vec3_len_sq(%struct.Vec3f %du)
  %lv = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv)
  %large_u = fcmp ogt float %lu, f0x5A0E1BCA ; 1e16f
  %large_v = fcmp ogt float %lv, f0x5A0E1BCA
  %large = or i1 %large_u, %large_v
  %remaining = icmp ult i32 %i, 38
  %repeat = and i1 %large, %remaining
  br i1 %repeat, label %divide, label %done
divide:
  %ux = extractvalue %struct.Vec3f %du, 0
  %uy = extractvalue %struct.Vec3f %du, 1
  %uz = extractvalue %struct.Vec3f %du, 2
  %vx = extractvalue %struct.Vec3f %dv, 0
  %vy = extractvalue %struct.Vec3f %dv, 1
  %vz = extractvalue %struct.Vec3f %dv, 2
  %sx = fdiv float %ux, 100000000.0
  %sy = fdiv float %uy, 100000000.0
  %sz = fdiv float %uz, 100000000.0
  %tx = fdiv float %vx, 100000000.0
  %ty = fdiv float %vy, 100000000.0
  %tz = fdiv float %vz, 100000000.0
  %su = call %struct.Vec3f @pbrt_vec3_make(float %sx, float %sy, float %sz)
  %sv = call %struct.Vec3f @pbrt_vec3_make(float %tx, float %ty, float %tz)
  %next = add nuw nsw i32 %i, 1
  br label %check
done:
  %pair = insertvalue { %struct.Vec3f, %struct.Vec3f } poison, %struct.Vec3f %du, 0
  %result = insertvalue { %struct.Vec3f, %struct.Vec3f } %pair, %struct.Vec3f %dv, 1
  ret { %struct.Vec3f, %struct.Vec3f } %result
}

define dso_local float @pbrt_vec3_len(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %sq = call float @pbrt_vec3_len_sq(%struct.Vec3f %a)
  %r = call float @llvm.sqrt.f32(float %sq)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %a) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %a)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %v, %struct.Vec3f %ref) nounwind memory(none) alwaysinline {
  ; FaceForward on surface normals needs the sign of the compensated dot.
  %d = call float @pbrt_dot_normal(%struct.Vec3f %v, %struct.Vec3f %ref)
  %flip = fcmp olt float %d, 0.0
  %neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %v)
  %r = select i1 %flip, %struct.Vec3f %neg, %struct.Vec3f %v
  ret %struct.Vec3f %r
}

define dso_local void @pbrt_orthonormal_basis_from_unit_vector(%struct.Vec3f %v1, ptr %out_v2, ptr %out_v3) nounwind alwaysinline {
  call void @lml_orthonormal_basis_from_unit_vector(%struct.Vec3f %v1, ptr %out_v2, ptr %out_v3)
  ret void
}

define dso_local float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %v1, %struct.Vec3f %v2) nounwind memory(none) alwaysinline {
  ; v4 AngleBetween folds obtuse angles to keep the half-chord small.
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %v1, %struct.Vec3f %v2)
  %obtuse = fcmp olt float %dot, 0.0
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %v1, %struct.Vec3f %v2)
  %diff = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %v2, %struct.Vec3f %v1)
  %chord = select i1 %obtuse, %struct.Vec3f %sum, %struct.Vec3f %diff
  %len = call float @pbrt_vec3_len(%struct.Vec3f %chord)
  %arg = fmul float %len, 0.5
  %half = call float @pbrt_cpu_safe_asinf(float %arg)
  %theta = fadd float %half, %half
  %complement = fsub float f0x40490FDB, %theta
  %r = select i1 %obtuse, float %complement, float %theta
  ret float %r
}

define dso_local %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %z) nounwind memory(none) alwaysinline {
  %r = call %struct.Frame @lml_frame_from_unit_z(%struct.Vec3f %z)
  ret %struct.Frame %r
}

declare float @llvm.fma.f32(float, float, float)
declare float @llvm.sqrt.f32(float)

; The local frame uses ordinary vector dots, not the compensated normal dot.
define dso_local float @pbrt_shading_dot(%struct.Vec3f %v, %struct.Vec3f %a) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %px = fmul float %x, %ax
  %py = fmul float %y, %ay
  %pz = fmul float %z, %az
  %xy = fadd float %px, %py
  %r = fadd float %xy, %pz
  ret float %r
}

; v4 LengthSquared rounds x*x + y*y + z*z separately in traversal and shading.
define dso_local %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %l2 = call float @pbrt_shading_dot(%struct.Vec3f %v, %struct.Vec3f %v)
  %l = call float @llvm.sqrt.f32(float %l2)
  %positive = fcmp ogt float %l, 0.0
  %finite = fcmp olt float %l, f0x7F800000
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
  %qx.mul = fmul float %y, %tx
  %qx = fadd float %px, %qx.mul
  %rx.mul = fmul float %z, %nx
  %rx = fadd float %qx, %rx.mul
  %sy = extractvalue %struct.Frame %fr, 0, 1
  %ty = extractvalue %struct.Frame %fr, 1, 1
  %ny = extractvalue %struct.Frame %fr, 2, 1
  %py = fmul float %x, %sy
  %qy.mul = fmul float %y, %ty
  %qy = fadd float %py, %qy.mul
  %ry.mul = fmul float %z, %ny
  %ry = fadd float %qy, %ry.mul
  %sz = extractvalue %struct.Frame %fr, 0, 2
  %tz = extractvalue %struct.Frame %fr, 1, 2
  %nz = extractvalue %struct.Frame %fr, 2, 2
  %pz = fmul float %x, %sz
  %qz.mul = fmul float %y, %tz
  %qz = fadd float %pz, %qz.mul
  %rz.mul = fmul float %z, %nz
  %rz = fadd float %qz, %rz.mul
  %r = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %r
}

; In the camera and BSDF frames, keep the same rounded products as
; the CPU reference before adding each term of the projection.
define dso_local %struct.Vec3f @pbrt_frame_to_local_unfused(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %s = extractvalue %struct.Frame %fr, 0
  %t = extractvalue %struct.Frame %fr, 1
  %n = extractvalue %struct.Frame %fr, 2
  %x = call float @pbrt_shading_dot(%struct.Vec3f %v, %struct.Vec3f %s)
  %y = call float @pbrt_shading_dot(%struct.Vec3f %v, %struct.Vec3f %t)
  %z = call float @pbrt_shading_dot(%struct.Vec3f %v, %struct.Vec3f %n)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %r = call %struct.Vec3f @pbrt_frame_to_local_unfused(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local_f_wi(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %r = call %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local_pdf_wo(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %r = call %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_bsdf_to_local_pdf_wi(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %r = call %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

; BSDF::BSDF and NormalMap use FromXZ(Normalize(dpdu), ns). Rebuilding
; the tangent from y changes the local direction hashed by layered walks.
define dso_local %struct.Frame @pbrt_shading_frame(%struct.Vec3f %dpdu, %struct.Vec3f %ns) nounwind memory(none) {
entry:
  %length2 = call float @pbrt_shading_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdu)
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
  %ax_ok = fcmp olt float %ax, f0x3F3851EC ; 0.72f
  %bx_ok = fcmp olt float %bx, f0x3F3851EC
  %ay_ok = fcmp olt float %ay, f0x3F3851EC
  %by_ok = fcmp olt float %by, f0x3F3851EC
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

; CPU v4 uses 65535.f and 32767.f for compact light bounds and directions.
; The quotient and the optional signed remap both round in binary32.
define dso_local float @pbrt_decode_light_coordinate(float %q, float %limit, i1 %signed) nounwind memory(none) alwaysinline {
entry:
  %fraction = fdiv float %q, %limit
  %twice = fmul float 2.0, %fraction
  %mapped = fsub float %twice, 1.0
  %out = select i1 %signed, float %mapped, float %fraction
  ret float %out
}

define dso_local %struct.Vec3f @pbrt_octahedral_decode(i32 %packed) nounwind memory(none) alwaysinline {
entry:
  %qx = and i32 %packed, 65535
  %qy = lshr i32 %packed, 16
  %fx = uitofp i32 %qx to float
  %fy = uitofp i32 %qy to float
  %x = call float @pbrt_decode_light_coordinate(float %fx, float 65535.0, i1 true)
  %y = call float @pbrt_decode_light_coordinate(float %fy, float 65535.0, i1 true)
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %xy = fadd float %ax, %ay
  %z = fsub float 1.0, %xy
  %lower = fcmp olt float %z, 0.0
  %mx = fsub float 1.0, %ay
  %my = fsub float 1.0, %ax
  %rx = call float @llvm.copysign.f32(float %mx, float %x)
  %ry = call float @llvm.copysign.f32(float %my, float %y)
  %a = select i1 %lower, float %rx, float %x
  %b = select i1 %lower, float %ry, float %y
  %v = call %struct.Vec3f @pbrt_vec3_make(float %a, float %b, float %z)
  %r = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v)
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

; SquareMatrix<3> products accumulate three FMAs in increasing k order.
; Store through a temporary so either input can also be the destination.
define dso_local void @pbrt_mat3_mul(ptr %a, ptr %b, ptr %out) nounwind {
entry:
  %tmp = alloca [9 x float], align 16
  br label %row
row:
  %i = phi i64 [ 0, %entry ], [ %next_i, %advance ]
  %r = getelementptr %struct.Vec3f, ptr %a, i64 %i
  %v = load %struct.Vec3f, ptr %r, align 4
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %result = getelementptr %struct.Vec3f, ptr %tmp, i64 %i
  br label %column
column:
  %j = phi i64 [ 0, %row ], [ %next_j, %column ]
  %p = getelementptr float, ptr %b, i64 %j
  %q = getelementptr float, ptr %p, i64 3
  %s = getelementptr float, ptr %p, i64 6
  %u = load float, ptr %p, align 4
  %v1 = load float, ptr %q, align 4
  %w = load float, ptr %s, align 4
  %first = call float @llvm.fma.f32(float %x, float %u, float 0.0)
  %second = call float @llvm.fma.f32(float %y, float %v1, float %first)
  %sum = call float @llvm.fma.f32(float %z, float %w, float %second)
  %dst = getelementptr float, ptr %result, i64 %j
  store float %sum, ptr %dst, align 4
  %next_j = add nuw i64 %j, 1
  %more_cols = icmp ult i64 %next_j, 3
  br i1 %more_cols, label %column, label %advance
advance:
  %next_i = add nuw i64 %i, 1
  %more_rows = icmp ult i64 %next_i, 3
  br i1 %more_rows, label %row, label %done
done:
  %matrix = load [9 x float], ptr %tmp, align 16
  store [9 x float] %matrix, ptr %out, align 4
  ret void
}

define dso_local %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %m, %struct.Vec3f %v) nounwind memory(read) alwaysinline {
  ; Match v4's separately rounded products and additions.
  %p1 = getelementptr %struct.Vec3f, ptr %m, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %m, i64 2
  %r0 = load %struct.Vec3f, ptr %m, align 4
  %r1 = load %struct.Vec3f, ptr %p1, align 4
  %r2 = load %struct.Vec3f, ptr %p2, align 4
  %x = call float @pbrt_shading_dot(%struct.Vec3f %r0, %struct.Vec3f %v)
  %y = call float @pbrt_shading_dot(%struct.Vec3f %r1, %struct.Vec3f %v)
  %z = call float @pbrt_shading_dot(%struct.Vec3f %r2, %struct.Vec3f %v)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r
}

; Compensate products and additions from the last pair toward the first.
; A different summation order changes the camera's inverse and the BSDF frame.
%struct.Product = type { float, float }

define internal %struct.Product @matrix_add_product(float %a, float %b, %struct.Product %tail) nounwind memory(none) alwaysinline {
entry:
  %ab = fmul float %a, %b
  %neg = fneg float %ab
  %prod_err = call float @llvm.fma.f32(float %a, float %b, float %neg)
  %value = extractvalue %struct.Product %tail, 0
  %error = extractvalue %struct.Product %tail, 1
  %sum = fadd float %ab, %value
  %delta = fsub float %sum, %ab
  %recovered = fsub float %sum, %delta
  %left = fsub float %ab, %recovered
  %right = fsub float %value, %delta
  %sum_err = fadd float %left, %right
  %tail_err = fadd float %error, %sum_err
  %total_err = fadd float %prod_err, %tail_err
  %r0 = insertvalue %struct.Product poison, float %sum, 0
  %r = insertvalue %struct.Product %r0, float %total_err, 1
  ret %struct.Product %r
}

define internal float @matrix_dot3(float %a0, float %b0, float %a1, float %b1, float %a2, float %b2) nounwind memory(none) {
entry:
  %p2 = call %struct.Product @matrix_add_product(float %a2, float %b2, %struct.Product zeroinitializer)
  %p1 = call %struct.Product @matrix_add_product(float %a1, float %b1, %struct.Product %p2)
  %p0 = call %struct.Product @matrix_add_product(float %a0, float %b0, %struct.Product %p1)
  %value = extractvalue %struct.Product %p0, 0
  %error = extractvalue %struct.Product %p0, 1
  %result = fadd float %value, %error
  ret float %result
}

define internal float @matrix_dot6(float %a0, float %b0, float %a1, float %b1, float %a2, float %b2, float %a3, float %b3, float %a4, float %b4, float %a5, float %b5) nounwind memory(none) {
entry:
  %p5 = call %struct.Product @matrix_add_product(float %a5, float %b5, %struct.Product zeroinitializer)
  %p4 = call %struct.Product @matrix_add_product(float %a4, float %b4, %struct.Product %p5)
  %p3 = call %struct.Product @matrix_add_product(float %a3, float %b3, %struct.Product %p4)
  %p2 = call %struct.Product @matrix_add_product(float %a2, float %b2, %struct.Product %p3)
  %p1 = call %struct.Product @matrix_add_product(float %a1, float %b1, %struct.Product %p2)
  %p0 = call %struct.Product @matrix_add_product(float %a0, float %b0, %struct.Product %p1)
  %value = extractvalue %struct.Product %p0, 0
  %error = extractvalue %struct.Product %p0, 1
  %result = fadd float %value, %error
  ret float %result
}

define internal i1 @inverse3_cpu(ptr %m, ptr %out) nounwind {
entry:
  %candidate = alloca [9 x float], align 16
  %matrix = load [9 x float], ptr %m, align 4
  %m00 = extractvalue [9 x float] %matrix, 0
  %m01 = extractvalue [9 x float] %matrix, 1
  %m02 = extractvalue [9 x float] %matrix, 2
  %m10 = extractvalue [9 x float] %matrix, 3
  %m11 = extractvalue [9 x float] %matrix, 4
  %m12 = extractvalue [9 x float] %matrix, 5
  %m20 = extractvalue [9 x float] %matrix, 6
  %m21 = extractvalue [9 x float] %matrix, 7
  %m22 = extractvalue [9 x float] %matrix, 8
  %minor12 = call float @pbrt_diff_of_products(float %m11, float %m22, float %m12, float %m21)
  %minor02 = call float @pbrt_diff_of_products(float %m10, float %m22, float %m12, float %m20)
  %minor01 = call float @pbrt_diff_of_products(float %m10, float %m21, float %m11, float %m20)
  %minor = call float @pbrt_diff_of_products(float %m00, float %minor12, float %m01, float %minor02)
  %det = call float @llvm.fma.f32(float %m02, float %minor01, float %minor)
  %nonzero = fcmp one float %det, 0.0
  %absdet = call float @llvm.fabs.f32(float %det)
  %finite = fcmp olt float %absdet, f0x7F800000
  %valid = and i1 %finite, %nonzero
  br i1 %valid, label %solve, label %fail
solve:
  %inv = fdiv float 1.0, %det
  %cof0 = call float @pbrt_diff_of_products(float %m11, float %m22, float %m12, float %m21)
  %r0 = fmul float %inv, %cof0
  %cof1 = call float @pbrt_diff_of_products(float %m21, float %m02, float %m22, float %m01)
  %r1 = fmul float %inv, %cof1
  %cof2 = call float @pbrt_diff_of_products(float %m01, float %m12, float %m02, float %m11)
  %r2 = fmul float %inv, %cof2
  %cof3 = call float @pbrt_diff_of_products(float %m12, float %m20, float %m10, float %m22)
  %r3 = fmul float %inv, %cof3
  %cof4 = call float @pbrt_diff_of_products(float %m22, float %m00, float %m20, float %m02)
  %r4 = fmul float %inv, %cof4
  %cof5 = call float @pbrt_diff_of_products(float %m02, float %m10, float %m00, float %m12)
  %r5 = fmul float %inv, %cof5
  %cof6 = call float @pbrt_diff_of_products(float %m10, float %m21, float %m11, float %m20)
  %r6 = fmul float %inv, %cof6
  %cof7 = call float @pbrt_diff_of_products(float %m20, float %m01, float %m21, float %m00)
  %r7 = fmul float %inv, %cof7
  %cof8 = call float @pbrt_diff_of_products(float %m00, float %m11, float %m01, float %m10)
  %r8 = fmul float %inv, %cof8
  %res0 = insertvalue [9 x float] poison, float %r0, 0
  %res1 = insertvalue [9 x float] %res0, float %r1, 1
  %res2 = insertvalue [9 x float] %res1, float %r2, 2
  %res3 = insertvalue [9 x float] %res2, float %r3, 3
  %res4 = insertvalue [9 x float] %res3, float %r4, 4
  %res5 = insertvalue [9 x float] %res4, float %r5, 5
  %res6 = insertvalue [9 x float] %res5, float %r6, 6
  %res7 = insertvalue [9 x float] %res6, float %r7, 7
  %res8 = insertvalue [9 x float] %res7, float %r8, 8
  store [9 x float] %res8, ptr %candidate, align 16
  br label %check
check:
  %index = phi i32 [ 0, %solve ], [ %next, %advance ]
  %p = getelementptr float, ptr %candidate, i32 %index
  %x = load float, ptr %p, align 4
  %abs = call float @llvm.fabs.f32(float %x)
  %ok = fcmp olt float %abs, f0x7F800000
  br i1 %ok, label %advance, label %fail
advance:
  %next = add i32 %index, 1
  %done = icmp eq i32 %next, 9
  br i1 %done, label %save, label %check
save:
  store [9 x float] %res8, ptr %out, align 4
  ret i1 true
fail:
  ret i1 false
}

define internal i1 @inverse4_cpu(ptr %m, ptr %out) nounwind {
entry:
  %candidate = alloca [16 x float], align 16
  %matrix = load [16 x float], ptr %m, align 4
  %m00 = extractvalue [16 x float] %matrix, 0
  %m01 = extractvalue [16 x float] %matrix, 1
  %m02 = extractvalue [16 x float] %matrix, 2
  %m03 = extractvalue [16 x float] %matrix, 3
  %m10 = extractvalue [16 x float] %matrix, 4
  %m11 = extractvalue [16 x float] %matrix, 5
  %m12 = extractvalue [16 x float] %matrix, 6
  %m13 = extractvalue [16 x float] %matrix, 7
  %m20 = extractvalue [16 x float] %matrix, 8
  %m21 = extractvalue [16 x float] %matrix, 9
  %m22 = extractvalue [16 x float] %matrix, 10
  %m23 = extractvalue [16 x float] %matrix, 11
  %m30 = extractvalue [16 x float] %matrix, 12
  %m31 = extractvalue [16 x float] %matrix, 13
  %m32 = extractvalue [16 x float] %matrix, 14
  %m33 = extractvalue [16 x float] %matrix, 15
  %s0 = call float @pbrt_diff_of_products(float %m00, float %m11, float %m10, float %m01)
  %s1 = call float @pbrt_diff_of_products(float %m00, float %m12, float %m10, float %m02)
  %s2 = call float @pbrt_diff_of_products(float %m00, float %m13, float %m10, float %m03)
  %s3 = call float @pbrt_diff_of_products(float %m01, float %m12, float %m11, float %m02)
  %s4 = call float @pbrt_diff_of_products(float %m01, float %m13, float %m11, float %m03)
  %s5 = call float @pbrt_diff_of_products(float %m02, float %m13, float %m12, float %m03)
  %c0 = call float @pbrt_diff_of_products(float %m20, float %m31, float %m30, float %m21)
  %c1 = call float @pbrt_diff_of_products(float %m20, float %m32, float %m30, float %m22)
  %c2 = call float @pbrt_diff_of_products(float %m20, float %m33, float %m30, float %m23)
  %c3 = call float @pbrt_diff_of_products(float %m21, float %m32, float %m31, float %m22)
  %c4 = call float @pbrt_diff_of_products(float %m21, float %m33, float %m31, float %m23)
  %c5 = call float @pbrt_diff_of_products(float %m22, float %m33, float %m32, float %m23)
  %neg_s1 = fneg float %s1
  %neg_s4 = fneg float %s4
  %det = call float @matrix_dot6(float %s0, float %c5, float %neg_s1, float %c4, float %s2, float %c3, float %s3, float %c2, float %s5, float %c0, float %neg_s4, float %c1)
  %nonzero = fcmp one float %det, 0.0
  %absdet = call float @llvm.fabs.f32(float %det)
  %finite = fcmp olt float %absdet, f0x7F800000
  %valid = and i1 %finite, %nonzero
  br i1 %valid, label %solve, label %fail
solve:
  %inv = fdiv float 1.0, %det
  %neg_m12 = fneg float %m12
  %cof0 = call float @matrix_dot3(float %m11, float %c5, float %m13, float %c3, float %neg_m12, float %c4)
  %r0 = fmul float %inv, %cof0
  %neg_m01 = fneg float %m01
  %neg_m03 = fneg float %m03
  %cof1 = call float @matrix_dot3(float %neg_m01, float %c5, float %m02, float %c4, float %neg_m03, float %c3)
  %r1 = fmul float %inv, %cof1
  %neg_m32 = fneg float %m32
  %cof2 = call float @matrix_dot3(float %m31, float %s5, float %m33, float %s3, float %neg_m32, float %s4)
  %r2 = fmul float %inv, %cof2
  %neg_m21 = fneg float %m21
  %neg_m23 = fneg float %m23
  %cof3 = call float @matrix_dot3(float %neg_m21, float %s5, float %m22, float %s4, float %neg_m23, float %s3)
  %r3 = fmul float %inv, %cof3
  %neg_m10 = fneg float %m10
  %neg_m13 = fneg float %m13
  %cof4 = call float @matrix_dot3(float %neg_m10, float %c5, float %m12, float %c2, float %neg_m13, float %c1)
  %r4 = fmul float %inv, %cof4
  %neg_m02 = fneg float %m02
  %cof5 = call float @matrix_dot3(float %m00, float %c5, float %m03, float %c1, float %neg_m02, float %c2)
  %r5 = fmul float %inv, %cof5
  %neg_m30 = fneg float %m30
  %neg_m33 = fneg float %m33
  %cof6 = call float @matrix_dot3(float %neg_m30, float %s5, float %m32, float %s2, float %neg_m33, float %s1)
  %r6 = fmul float %inv, %cof6
  %neg_m22 = fneg float %m22
  %cof7 = call float @matrix_dot3(float %m20, float %s5, float %m23, float %s1, float %neg_m22, float %s2)
  %r7 = fmul float %inv, %cof7
  %neg_m11 = fneg float %m11
  %cof8 = call float @matrix_dot3(float %m10, float %c4, float %m13, float %c0, float %neg_m11, float %c2)
  %r8 = fmul float %inv, %cof8
  %neg_m00 = fneg float %m00
  %cof9 = call float @matrix_dot3(float %neg_m00, float %c4, float %m01, float %c2, float %neg_m03, float %c0)
  %r9 = fmul float %inv, %cof9
  %neg_m31 = fneg float %m31
  %cof10 = call float @matrix_dot3(float %m30, float %s4, float %m33, float %s0, float %neg_m31, float %s2)
  %r10 = fmul float %inv, %cof10
  %neg_m20 = fneg float %m20
  %cof11 = call float @matrix_dot3(float %neg_m20, float %s4, float %m21, float %s2, float %neg_m23, float %s0)
  %r11 = fmul float %inv, %cof11
  %cof12 = call float @matrix_dot3(float %neg_m10, float %c3, float %m11, float %c1, float %neg_m12, float %c0)
  %r12 = fmul float %inv, %cof12
  %cof13 = call float @matrix_dot3(float %m00, float %c3, float %m02, float %c0, float %neg_m01, float %c1)
  %r13 = fmul float %inv, %cof13
  %cof14 = call float @matrix_dot3(float %neg_m30, float %s3, float %m31, float %s1, float %neg_m32, float %s0)
  %r14 = fmul float %inv, %cof14
  %cof15 = call float @matrix_dot3(float %m20, float %s3, float %m22, float %s0, float %neg_m21, float %s1)
  %r15 = fmul float %inv, %cof15
  %res0 = insertvalue [16 x float] poison, float %r0, 0
  %res1 = insertvalue [16 x float] %res0, float %r1, 1
  %res2 = insertvalue [16 x float] %res1, float %r2, 2
  %res3 = insertvalue [16 x float] %res2, float %r3, 3
  %res4 = insertvalue [16 x float] %res3, float %r4, 4
  %res5 = insertvalue [16 x float] %res4, float %r5, 5
  %res6 = insertvalue [16 x float] %res5, float %r6, 6
  %res7 = insertvalue [16 x float] %res6, float %r7, 7
  %res8 = insertvalue [16 x float] %res7, float %r8, 8
  %res9 = insertvalue [16 x float] %res8, float %r9, 9
  %res10 = insertvalue [16 x float] %res9, float %r10, 10
  %res11 = insertvalue [16 x float] %res10, float %r11, 11
  %res12 = insertvalue [16 x float] %res11, float %r12, 12
  %res13 = insertvalue [16 x float] %res12, float %r13, 13
  %res14 = insertvalue [16 x float] %res13, float %r14, 14
  %res15 = insertvalue [16 x float] %res14, float %r15, 15
  store [16 x float] %res15, ptr %candidate, align 16
  br label %check
check:
  %index = phi i32 [ 0, %solve ], [ %next, %advance ]
  %p = getelementptr float, ptr %candidate, i32 %index
  %x = load float, ptr %p, align 4
  %abs = call float @llvm.fabs.f32(float %x)
  %ok = fcmp olt float %abs, f0x7F800000
  br i1 %ok, label %advance, label %fail
advance:
  %next = add i32 %index, 1
  %done = icmp eq i32 %next, 16
  br i1 %done, label %save, label %check
save:
  store [16 x float] %res15, ptr %out, align 4
  ret i1 true
fail:
  ret i1 false
}

define dso_local i32 @pbrt_mat3_invert(ptr %m, ptr %out) nounwind {
entry:
  %ok = call i1 @inverse3_cpu(ptr %m, ptr %out)
  br i1 %ok, label %done, label %fallback
done:
  ret i32 1
fallback:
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

declare float @pbrt_cpu_log2f(float) nounwind memory(none)
declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)
declare float @llvm.maxnum.f32(float, float)
declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)

; v4 preserves the ordinary cofactor calculation unless a row or column of
; an affine transform's linear part is outside the geometry scale limits.
define internal i1 @extreme_axis(float %v) nounwind memory(none) alwaysinline {
entry:
  %nz = fcmp ogt float %v, 0.0
  %small = fcmp olt float %v, f0x30800000
  %large = fcmp ogt float %v, f0x4E800000
  %outside = or i1 %small, %large
  %result = and i1 %nz, %outside
  ret i1 %result
}

define internal i1 @needs_balance(ptr %m) nounwind memory(argmem: read) {
entry:
  %p = getelementptr float, ptr %m, i64 12
  %last = load <4 x float>, ptr %p, align 4
  %same = fcmp oeq <4 x float> %last, <float 0.0, float 0.0, float 0.0, float 1.0>
  %affine = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  br i1 %affine, label %axis, label %no
axis:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %base = mul i32 %i, 4
  br label %scan
scan:
  %j = phi i32 [ 0, %axis ], [ %j1, %scan ]
  %row = phi float [ 0.0, %axis ], [ %rmax, %scan ]
  %col = phi float [ 0.0, %axis ], [ %cmax, %scan ]
  %ij = add i32 %base, %j
  %off = mul i32 %j, 4
  %ji = add i32 %off, %i
  %rp = getelementptr float, ptr %m, i32 %ij
  %cp = getelementptr float, ptr %m, i32 %ji
  %r = load float, ptr %rp, align 4
  %c = load float, ptr %cp, align 4
  %ar = call float @llvm.fabs.f32(float %r)
  %ac = call float @llvm.fabs.f32(float %c)
  %rmax = call float @llvm.maxnum.f32(float %ar, float %row)
  %cmax = call float @llvm.maxnum.f32(float %ac, float %col)
  %j1 = add i32 %j, 1
  %full = icmp eq i32 %j1, 3
  br i1 %full, label %check, label %scan
check:
  %er = call i1 @extreme_axis(float %rmax)
  %ec = call i1 @extreme_axis(float %cmax)
  %extreme = or i1 %er, %ec
  br i1 %extreme, label %yes, label %next
next:
  %i1 = add i32 %i, 1
  %end = icmp eq i32 %i1, 3
  br i1 %end, label %no, label %axis
yes:
  ret i1 true
no:
  ret i1 false
}

; Compute the binary exponent without a rounded logarithm. A power-of-two
; shift normalizes subnormals before extracting the exponent field.
define internal i32 @linear_exponent(float %v) nounwind memory(none) alwaysinline {
entry:
  %absolute = call float @llvm.fabs.f32(float %v)
  %x = fpext float %absolute to double
  %bits = bitcast double %x to i64
  %field = lshr i64 %bits, 52
  %tiny = icmp eq i64 %field, 0
  %scaled = fmul double %x, 4503599627370496.0
  %large_bits = bitcast double %scaled to i64
  %adjusted = lshr i64 %large_bits, 52
  %exponent = select i1 %tiny, i64 %adjusted, i64 %field
  %bias = select i1 %tiny, i32 1075, i32 1023
  %e = trunc i64 %exponent to i32
  %value = sub i32 %e, %bias
  ret i32 %value
}

; The two scaling factors are computed before any division so that an
; intermediate, very small row cannot disappear during column scaling.
define internal i32 @axis_exponent(ptr %base, i32 %stride, ptr %columns) nounwind memory(argmem: read) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %loop ]
  %max = phi i32 [ -8192, %entry ], [ %next, %loop ]
  %offset = mul i32 %stride, %i
  %p = getelementptr float, ptr %base, i32 %offset
  %v = load float, ptr %p, align 4
  %e = call i32 @linear_exponent(float %v)
  %cp = getelementptr i32, ptr %columns, i32 %i
  %c = load i32, ptr %cp, align 4
  %normalized = sub i32 %e, %c
  %nz = fcmp one float %v, 0.0
  %larger = icmp sgt i32 %normalized, %max
  %use = and i1 %nz, %larger
  %next = select i1 %use, i32 %normalized, i32 %max
  %i1 = add i32 %i, 1
  %done = icmp eq i32 %i1, 3
  br i1 %done, label %finish, label %loop
finish:
  %empty = icmp eq i32 %next, -8192
  %result = select i1 %empty, i32 0, i32 %next
  ret i32 %result
}

define internal i1 @balanced_affine(ptr %m, ptr %out) nounwind {
entry:
  %columns = alloca [3 x i32], align 4
  %rows = alloca [3 x i32], align 4
  %linear = alloca [9 x float], align 16
  %inverse = alloca [9 x float], align 16
  %result = alloca %struct.SquareMatrix4, align 32
  store [3 x i32] zeroinitializer, ptr %rows, align 4
  br label %col
col:
  %j = phi i32 [ 0, %entry ], [ %j1, %col ]
  %column = getelementptr float, ptr %m, i32 %j
  %ej = call i32 @axis_exponent(ptr %column, i32 4, ptr %rows)
  %cp = getelementptr i32, ptr %columns, i32 %j
  store i32 %ej, ptr %cp, align 4
  %j1 = add i32 %j, 1
  %cols_done = icmp eq i32 %j1, 3
  br i1 %cols_done, label %row, label %col
row:
  %i = phi i32 [ 0, %col ], [ %i1, %row ]
  %base = mul i32 %i, 4
  %src = getelementptr float, ptr %m, i32 %base
  %ei = call i32 @axis_exponent(ptr %src, i32 1, ptr %columns)
  %rp = getelementptr i32, ptr %rows, i32 %i
  store i32 %ei, ptr %rp, align 4
  %i1 = add i32 %i, 1
  %rows_done = icmp eq i32 %i1, 3
  br i1 %rows_done, label %scale, label %row
scale:
  %k = phi i32 [ 0, %row ], [ %k1, %scale ]
  %ri = udiv i32 %k, 3
  %ci = urem i32 %k, 3
  %ep0 = getelementptr i32, ptr %rows, i32 %ri
  %ep1 = getelementptr i32, ptr %columns, i32 %ci
  %r = load i32, ptr %ep0, align 4
  %c = load i32, ptr %ep1, align 4
  %sum = add i32 %r, %c
  %shift = sub i32 0, %sum
  %index = add i32 %k, %ri
  %from = getelementptr float, ptr %m, i32 %index
  %v = load float, ptr %from, align 4
  %scaled = call float @pbrt_cpu_ldexpf(float %v, i32 %shift)
  %to = getelementptr float, ptr %linear, i32 %k
  store float %scaled, ptr %to, align 4
  %k1 = add i32 %k, 1
  %end = icmp eq i32 %k1, 9
  br i1 %end, label %solve, label %scale
solve:
  %ok = call i1 @inverse3_cpu(ptr %linear, ptr %inverse)
  br i1 %ok, label %init, label %fail
init:
  call void @pbrt_mat4_identity(ptr %result)
  %txp = getelementptr float, ptr %m, i32 3
  %typ = getelementptr float, ptr %m, i32 7
  %tzp = getelementptr float, ptr %m, i32 11
  %tx = load float, ptr %txp, align 4
  %ty = load float, ptr %typ, align 4
  %tz = load float, ptr %tzp, align 4
  br label %restore
restore:
  %a = phi i32 [ 0, %init ], [ %a1, %advance ]
  %offset = mul i32 %a, 4
  %dst = getelementptr float, ptr %result, i32 %offset
  %inv_base = mul i32 %a, 3
  %inv_row = getelementptr float, ptr %inverse, i32 %inv_base
  %col_slot = getelementptr i32, ptr %columns, i32 %a
  %ce = load i32, ptr %col_slot, align 4
  br label %element
element:
  %b = phi i32 [ 0, %restore ], [ %b1, %element ]
  %row_slot = getelementptr i32, ptr %rows, i32 %b
  %re = load i32, ptr %row_slot, align 4
  %total = add i32 %ce, %re
  %unshift = sub i32 0, %total
  %sp = getelementptr float, ptr %inv_row, i32 %b
  %s = load float, ptr %sp, align 4
  %value = call float @pbrt_cpu_ldexpf(float %s, i32 %unshift)
  %dp = getelementptr float, ptr %dst, i32 %b
  store float %value, ptr %dp, align 4
  %b1 = add i32 %b, 1
  %has_row = icmp eq i32 %b1, 3
  br i1 %has_row, label %translate, label %element
translate:
  %yp = getelementptr float, ptr %dst, i32 1
  %zp = getelementptr float, ptr %dst, i32 2
  %wp = getelementptr float, ptr %dst, i32 3
  %x = load float, ptr %dst, align 4
  %y = load float, ptr %yp, align 4
  %z = load float, ptr %zp, align 4
  %d = call float @matrix_dot3(float %x, float %tx, float %y, float %ty, float %z, float %tz)
  %abs = call float @llvm.fabs.f32(float %d)
  %finite = fcmp olt float %abs, f0x7F800000
  br i1 %finite, label %advance, label %fail
advance:
  %w = fneg float %d
  store float %w, ptr %wp, align 4
  %a1 = add i32 %a, 1
  %done = icmp eq i32 %a1, 3
  br i1 %done, label %save, label %restore
save:
  %all = load %struct.SquareMatrix4, ptr %result, align 16
  store %struct.SquareMatrix4 %all, ptr %out, align 4
  ret i1 true
fail:
  ret i1 false
}

define dso_local i32 @pbrt_mat4_invert(ptr %m, ptr %out) nounwind {
entry:
  %extreme = call i1 @needs_balance(ptr %m)
  br i1 %extreme, label %balance, label %ordinary
balance:
  %solved = call i1 @balanced_affine(ptr %m, ptr %out)
  br i1 %solved, label %done, label %fallback
ordinary:
  %ok = call i1 @inverse4_cpu(ptr %m, ptr %out)
  br i1 %ok, label %done, label %fallback
done:
  ret i32 1
fallback:
  ; Retain the prior equilibrated solver for inputs outside the CPU range.
  ; Render-space affine transforms carry translation in the last column.
  ; Use the whole translation as the lower bound on each spatial row's
  ; magnitude. Independent scales here can amplify rounding in a rotated
  ; basis and switch the solve when only the object position changes.
  ; A scene transform before transposition has a zero translation column.
  %txp = getelementptr float, ptr %m, i64 3
  %typ = getelementptr float, ptr %m, i64 7
  %tzp = getelementptr float, ptr %m, i64 11
  %tx = load float, ptr %txp, align 4
  %ty = load float, ptr %typ, align 4
  %tz = load float, ptr %tzp, align 4
  %extent = call float @translation_extent(float %tx, float %ty, float %tz)
  %r = call i32 @invert_balanced(ptr %m, ptr %out, float %extent)
  ret i32 %r
}

define internal float @translation_extent(float %x, float %y, float %z) nounwind memory(none) alwaysinline {
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %xy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %extent = call float @llvm.maxnum.f32(float %xy, float %az)
  ret float %extent
}

define internal i32 @invert_balanced(ptr %m, ptr %out, float %frame_extent) nounwind {
entry:
  %balanced = alloca %struct.SquareMatrix4, align 16
  %inverse = alloca %struct.SquareMatrix4, align 16
  br label %row
row:
  %i = phi i64 [ 0, %entry ], [ %next, %store ]
  %factors = phi <4 x float> [ poison, %entry ], [ %scales, %store ]
  %rp = getelementptr <4 x float>, ptr %m, i64 %i
  %values = load <4 x float>, ptr %rp, align 4
  %x = extractelement <4 x float> %values, i32 0
  %y = extractelement <4 x float> %values, i32 1
  %z = extractelement <4 x float> %values, i32 2
  %w = extractelement <4 x float> %values, i32 3
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %aw = call float @llvm.fabs.f32(float %w)
  %xy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %zw = call float @llvm.maxnum.f32(float %az, float %aw)
  %row_max = call float @llvm.maxnum.f32(float %xy, float %zw)
  %axis = icmp ult i64 %i, 3
  %minimum = select i1 %axis, float %frame_extent, float 0.0
  %norm = call float @llvm.maxnum.f32(float %row_max, float %minimum)
  %positive = fcmp ogt float %norm, 0.0
  %finite = fcmp olt float %norm, f0x7F800000
  %ok = and i1 %positive, %finite
  br i1 %ok, label %normalize, label %fallback
normalize:
  %log = call float @pbrt_cpu_log2f(float %norm)
  %floor = call float @llvm.floor.f32(float %log)
  %exp = fptosi float %floor to i32
  %neg = sub i32 0, %exp
  %factor = call float @pbrt_cpu_ldexpf(float 1.0, i32 %neg)
  %lane = insertelement <4 x float> poison, float %factor, i32 0
  %splat = shufflevector <4 x float> %lane, <4 x float> poison, <4 x i32> zeroinitializer
  %scaled = fmul <4 x float> %values, %splat
  %back = fdiv <4 x float> %scaled, %splat
  %eq = fcmp oeq <4 x float> %back, %values
  %exact = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %eq)
  br i1 %exact, label %store, label %fallback
store:
  %scales = insertelement <4 x float> %factors, float %factor, i64 %i
  %dst = getelementptr <4 x float>, ptr %balanced, i64 %i
  store <4 x float> %scaled, ptr %dst, align 16
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 4
  br i1 %more, label %row, label %solve
solve:
  %result = call i32 @lml_mat4_invert_compensated(ptr %balanced, ptr %inverse)
  %success = icmp ne i32 %result, 0
  br i1 %success, label %unscale, label %fallback
unscale:
  %j = phi i64 [ 0, %solve ], [ %j1, %save ]
  %src = getelementptr <4 x float>, ptr %inverse, i64 %j
  %inv = load <4 x float>, ptr %src, align 16
  %unscaled = fmul <4 x float> %inv, %scales
  %restored = fdiv <4 x float> %unscaled, %scales
  %same = fcmp oeq <4 x float> %restored, %inv
  %valid = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  br i1 %valid, label %save, label %fallback
save:
  store <4 x float> %unscaled, ptr %src, align 16
  %j1 = add i64 %j, 1
  %again = icmp ult i64 %j1, 4
  br i1 %again, label %unscale, label %done
done:
  %mat = load %struct.SquareMatrix4, ptr %inverse, align 16
  store %struct.SquareMatrix4 %mat, ptr %out, align 4
  ret i32 1
fallback:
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

define dso_local void @pbrt_xform_rotate_deg(float %theta_deg, %struct.Vec3f %axis, ptr captures(none) %out) nounwind {
entry:
  ; Rotate computes each diagonal as a^2 + (1 - a^2) * cos(theta).
  %rad = fdiv float f0x40490FDB, 180.0
  %angle = fmul float %rad, %theta_deg
  %s = call float @pbrt_cpu_sinf(float %angle)
  %c = call float @pbrt_cpu_cosf(float %angle)
  %a = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %axis)
  %d = fsub float 1.0, %c
  %x = extractvalue %struct.Vec3f %a, 0
  %xx = fmul float %x, %x
  %invx = fsub float 1.0, %xx
  %cmx = fmul float %invx, %c
  %dx = fadd float %xx, %cmx
  %xs = fmul float %x, %s
  %y = extractvalue %struct.Vec3f %a, 1
  %yy = fmul float %y, %y
  %invy = fsub float 1.0, %yy
  %cmy = fmul float %invy, %c
  %dy = fadd float %yy, %cmy
  %ys = fmul float %y, %s
  %z = extractvalue %struct.Vec3f %a, 2
  %zz = fmul float %z, %z
  %invz = fsub float 1.0, %zz
  %cmz = fmul float %invz, %c
  %dz = fadd float %zz, %cmz
  %zs = fmul float %z, %s
  %xy = fmul float %x, %y
  %dxy = fmul float %xy, %d
  %mxy = fsub float %dxy, %zs
  %myx = fadd float %dxy, %zs
  %yz = fmul float %y, %z
  %dyz = fmul float %yz, %d
  %myz = fsub float %dyz, %xs
  %mzy = fadd float %dyz, %xs
  %zx = fmul float %z, %x
  %dzx = fmul float %zx, %d
  %mzx = fsub float %dzx, %ys
  %mxz = fadd float %dzx, %ys
  %r00 = insertelement <4 x float> zeroinitializer, float %dx, i32 0
  %r01 = insertelement <4 x float> %r00, float %mxy, i32 1
  %r02 = insertelement <4 x float> %r01, float %mxz, i32 2
  %p0 = getelementptr <4 x float>, ptr %out, i64 0
  store <4 x float> %r02, ptr %p0, align 4
  %r10 = insertelement <4 x float> zeroinitializer, float %myx, i32 0
  %r11 = insertelement <4 x float> %r10, float %dy, i32 1
  %r12 = insertelement <4 x float> %r11, float %myz, i32 2
  %p1 = getelementptr <4 x float>, ptr %out, i64 1
  store <4 x float> %r12, ptr %p1, align 4
  %r20 = insertelement <4 x float> zeroinitializer, float %mzx, i32 0
  %r21 = insertelement <4 x float> %r20, float %mzy, i32 1
  %r22 = insertelement <4 x float> %r21, float %dz, i32 2
  %p2 = getelementptr <4 x float>, ptr %out, i64 2
  store <4 x float> %r22, ptr %p2, align 4
  %p3 = getelementptr <4 x float>, ptr %out, i64 3
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, ptr %p3, align 4
  %inv = getelementptr %struct.SquareMatrix4, ptr %out, i64 1
  call void @pbrt_mat4_transpose(ptr %out, ptr %inv)
  ret void
}

define dso_local void @pbrt_xform_mul(ptr %t1, ptr %t2, ptr %out) nounwind alwaysinline {
  call void @lml_xform_mul_compensated(ptr %t1, ptr %t2, ptr %out)
  ret void
}

declare float @lml_next_float_up(float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)

; Both forward camera transforms and inverse medium transforms propagate
; Point3fi error, then offset along the unnormalized transformed direction.
; Project a displacement without losing the parameter when a transformed
; direction is too small or too large to square.
define internal float @project_ray_offset(%struct.Vec3f %d, %struct.Vec3f %delta) nounwind memory(none) alwaysinline {
entry:
  %l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  %num = call float @pbrt_vec3_dot(%struct.Vec3f %d, %struct.Vec3f %delta)
  %an = call float @llvm.fabs.f32(float %num)
  %normal = fcmp oge float %l2, f0x00800000
  %finite_l2 = fcmp olt float %l2, f0x7F800000
  %finite_num = fcmp olt float %an, f0x7F800000
  %finite = and i1 %finite_l2, %finite_num
  %ordinary = and i1 %normal, %finite
  br i1 %ordinary, label %direct, label %scaled
direct:
  %plain = fdiv float %num, %l2
  ret float %plain
scaled:
  %x = extractvalue %struct.Vec3f %d, 0
  %y = extractvalue %struct.Vec3f %d, 1
  %z = extractvalue %struct.Vec3f %d, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %axy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %scale = call float @llvm.maxnum.f32(float %axy, float %az)
  %empty = fcmp oeq float %scale, 0.0
  br i1 %empty, label %zero, label %rescale
zero:
  ret float 0.0
rescale:
  %qx = fdiv float %x, %scale
  %qy = fdiv float %y, %scale
  %qz = fdiv float %z, %scale
  %q = call %struct.Vec3f @pbrt_vec3_make(float %qx, float %qy, float %qz)
  %qnum = call float @pbrt_vec3_dot(%struct.Vec3f %q, %struct.Vec3f %delta)
  %ql2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %q)
  %param = fdiv float %qnum, %ql2
  %stable = fdiv float %param, %scale
  ret float %stable
}

; Invert the rounded subtraction. Find the first parent limit that admits
; this local hit after the origin shift.
define dso_local float @pbrt_restore_ray_parameter(float %t, float %dt) nounwind memory(none) alwaysinline {
entry:
  %zero = fcmp oeq float %dt, 0.0
  br i1 %zero, label %same, label %restore
same:
  ret float %t
restore:
  %parent = fadd float %t, %dt
  %again = fsub float %parent, %dt
  %below = fcmp olt float %again, %t
  br i1 %below, label %up, label %check_prev
up:
  %next = call float @lml_next_float_up(float %parent)
  ret float %next
check_prev:
  %prev = call float @lml_next_float_down(float %parent)
  %back = fsub float %prev, %dt
  %admit = fcmp oge float %back, %t
  %answer = select i1 %admit, float %prev, float %parent
  ret float %answer
}

define internal float @ray_origin_midpoint(float %lo, float %hi, i1 %geometry) nounwind memory(none) alwaysinline {
entry:
  %sum = fadd float %lo, %hi
  %mid = fmul float %sum, 0.5
  %abs = call float @llvm.fabs.f32(float %mid)
  %overflow = fcmp oeq float %abs, f0x7F800000
  %fallback = and i1 %geometry, %overflow
  %l = fmul float %lo, 0.5
  %h = fmul float %hi, 0.5
  %scaled = fadd float %l, %h
  %result = select i1 %fallback, float %scaled, float %mid
  ret float %result
}

; A geometry query starts with an exact input point. FastTwoSum recovers
; the smaller addend exactly when the translation did not round.
define internal float @ray_axis_error(i1 %affine, float %diag, float %off1, float %off2, float %a, float %b, float %sum, float %bound) nounwind memory(none) alwaysinline {
entry:
  %one = fcmp oeq float %diag, 1.0
  %zero1 = fcmp oeq float %off1, 0.0
  %zero2 = fcmp oeq float %off2, 0.0
  %identity = and i1 %affine, %one
  %pure = and i1 %zero1, %zero2
  %translation = and i1 %identity, %pure
  %abs = call float @llvm.fabs.f32(float %sum)
  %finite = fcmp olt float %abs, f0x7F800000
  %check = and i1 %translation, %finite
  %aa = call float @llvm.fabs.f32(float %a)
  %ab = call float @llvm.fabs.f32(float %b)
  %order = fcmp oge float %aa, %ab
  %large = select i1 %order, float %a, float %b
  %small = select i1 %order, float %b, float %a
  %recovered = fsub float %sum, %large
  %equal = fcmp oeq float %recovered, %small
  %exact = and i1 %check, %equal
  %error = select i1 %exact, float 0.0, float %bound
  ret float %error
}

; Adding zero can round an interval outward and move the ray off an edge.
define internal float @shifted_ray_axis(float %lo, float %hi, float %shift, i1 %geometry) nounwind memory(none) alwaysinline {
entry:
  %zero = fcmp oeq float %shift, 0.0
  %l = fadd float %lo, %shift
  %h = fadd float %hi, %shift
  %lr = call float @lml_next_float_down(float %l)
  %hr = call float @lml_next_float_up(float %h)
  %a = select i1 %zero, float %lo, float %lr
  %b = select i1 %zero, float %hi, float %hr
  %result = call float @ray_origin_midpoint(float %a, float %b, i1 %geometry)
  ret float %result
}

define dso_local void @pbrt_mat4_apply_ray_tmax(ptr noalias readonly captures(none) %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias captures(none) %out_ro, ptr noalias captures(none) %out_rd, ptr noalias captures(none) %out_tmax) nounwind memory(argmem: readwrite) {
entry:
  %dt = call float @mat4_apply_ray_impl(ptr %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_ro, ptr %out_rd, ptr %out_tmax, i1 false)
  ret void
}

define dso_local float @pbrt_mat4_apply_geometry_ray(ptr noalias readonly captures(none) %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias captures(none) %out_ro, ptr noalias captures(none) %out_rd, ptr noalias captures(none) %out_tmax) nounwind memory(argmem: readwrite) {
entry:
  %dt = call float @mat4_apply_ray_impl(ptr %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %out_ro, ptr %out_rd, ptr %out_tmax, i1 true)
  ret float %dt
}

define internal float @mat4_apply_ray_impl(ptr noalias readonly captures(none) %mi, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr noalias captures(none) %out_ro, ptr noalias captures(none) %out_rd, ptr noalias captures(none) %out_tmax, i1 %geometry) nounwind memory(argmem: readwrite) {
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

  ; Exact Point3fi error: gamma(3) * (|m[i][0]*x| + |m[i][1]*y| + |m[i][2]*z| + |m[i][3]|)
  %a00 = call float @llvm.fabs.f32(float %p00)
  %a01 = call float @llvm.fabs.f32(float %p01)
  %a02 = call float @llvm.fabs.f32(float %p02)
  %a03 = call float @llvm.fabs.f32(float %m03)
  %s00 = fadd float %a00, %a01
  %s01 = fadd float %s00, %a02
  %s0 = fadd float %s01, %a03
  %ex_bound = fmul float f0x34400002, %s0

  %a10 = call float @llvm.fabs.f32(float %p10)
  %a11 = call float @llvm.fabs.f32(float %p11)
  %a12 = call float @llvm.fabs.f32(float %p12)
  %a13 = call float @llvm.fabs.f32(float %m13)
  %s10 = fadd float %a10, %a11
  %s11 = fadd float %s10, %a12
  %s1 = fadd float %s11, %a13
  %ey_bound = fmul float f0x34400002, %s1

  %a20 = call float @llvm.fabs.f32(float %p20)
  %a21 = call float @llvm.fabs.f32(float %p21)
  %a22 = call float @llvm.fabs.f32(float %p22)
  %a23 = call float @llvm.fabs.f32(float %m23)
  %s20 = fadd float %a20, %a21
  %s21 = fadd float %s20, %a22
  %s2 = fadd float %s21, %a23
  %ez_bound = fmul float f0x34400002, %s2

  %a0 = fcmp oeq float %m30, 0.0
  %a1 = fcmp oeq float %m31, 0.0
  %a2 = fcmp oeq float %m32, 0.0
  %a3 = fcmp oeq float %m33, 1.0
  %row01 = and i1 %a0, %a1
  %row23 = and i1 %a2, %a3
  %last_row = and i1 %row01, %row23
  %affine = and i1 %geometry, %last_row
  %ex = call float @ray_axis_error(i1 %affine, float %m00, float %m01, float %m02, float %x, float %m03, float %xp, float %ex_bound)
  %ey = call float @ray_axis_error(i1 %affine, float %m11, float %m10, float %m12, float %y, float %m13, float %yp, float %ey_bound)
  %ez = call float @ray_axis_error(i1 %affine, float %m22, float %m20, float %m21, float %z, float %m23, float %zp, float %ez_bound)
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

  ; Match the separate products in the vector transform, LengthSquared and Dot.
  %rx_d = extractvalue %struct.Vec3f %rd, 0
  %ry_d = extractvalue %struct.Vec3f %rd, 1
  %rz_d = extractvalue %struct.Vec3f %rd, 2
  %dx_y = fmul float %m01, %ry_d
  %dx_xy_product = fmul float %m00, %rx_d
  %dx_xy = fadd float %dx_xy_product, %dx_y
  %dx_product = fmul float %m02, %rz_d
  %dx = fadd float %dx_product, %dx_xy
  %dy_y = fmul float %m11, %ry_d
  %dy_xy_product = fmul float %m10, %rx_d
  %dy_xy = fadd float %dy_xy_product, %dy_y
  %dy_product = fmul float %m12, %rz_d
  %dy = fadd float %dy_product, %dy_xy
  %dz_y = fmul float %m21, %ry_d
  %dz_xy_product = fmul float %m20, %rx_d
  %dz_xy = fadd float %dz_xy_product, %dz_y
  %dz_product = fmul float %m22, %rz_d
  %dz = fadd float %dz_product, %dz_xy
  %rd_m = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dz)
  %ox = call float @ray_origin_midpoint(float %lx1, float %hx1, i1 %geometry)
  %oy = call float @ray_origin_midpoint(float %ly1, float %hy1, i1 %geometry)
  %oz = call float @ray_origin_midpoint(float %lz1, float %hz1, i1 %geometry)
  %original = call %struct.Vec3f @pbrt_vec3_make(float %ox, float %oy, float %oz)
  %abs_x = call float @llvm.fabs.f32(float %dx)
  %abs_y = call float @llvm.fabs.f32(float %dy)
  %abs_z = call float @llvm.fabs.f32(float %dz)
  %xy_max = call float @llvm.maxnum.f32(float %abs_x, float %abs_y)
  %scale = call float @llvm.maxnum.f32(float %xy_max, float %abs_z)
  %nonzero = fcmp ogt float %scale, 0.0
  br i1 %nonzero, label %project, label %done
project:
  %wx = fsub float %hx1, %lx1
  %wy = fsub float %hy1, %ly1
  %wz = fsub float %hz1, %lz1
  %oxe = fmul float %wx, 0.5
  %oye = fmul float %wy, 0.5
  %oze = fmul float %wz, 0.5
  %err = call %struct.Vec3f @pbrt_vec3_make(float %oxe, float %oye, float %oze)
  %ad = call %struct.Vec3f @pbrt_vec3_make(float %abs_x, float %abs_y, float %abs_z)
  %dt = call float @project_ray_offset(%struct.Vec3f %ad, %struct.Vec3f %err)
  %ddx = fmul float %dx, %dt
  %ddy = fmul float %dy, %dt
  %ddz = fmul float %dz, %dt
  %x2 = call float @shifted_ray_axis(float %lx1, float %hx1, float %ddx, i1 %geometry)
  %y2 = call float @shifted_ray_axis(float %ly1, float %hy1, float %ddy, i1 %geometry)
  %z2 = call float @shifted_ray_axis(float %lz1, float %hz1, float %ddz, i1 %geometry)
  %shifted = call %struct.Vec3f @pbrt_vec3_make(float %x2, float %y2, float %z2)
  ; Use the actual displacement of the rounded interval midpoint.
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %shifted, %struct.Vec3f %original)
  %actual = call float @project_ray_offset(%struct.Vec3f %rd_m, %struct.Vec3f %delta)
  %positive = call float @llvm.maxnum.f32(float %actual, float 0.0)
  br label %done
done:
  %ro_m = phi %struct.Vec3f [ %original, %after_w ], [ %shifted, %project ]
  %offset = phi float [ 0.0, %after_w ], [ %positive, %project ]
  %tm_f = fsub float %tmax, %offset
  store %struct.Vec3f %ro_m, ptr %out_ro, align 4
  store %struct.Vec3f %rd_m, ptr %out_rd, align 4
  store float %tm_f, ptr %out_tmax, align 4
  ret float %offset
}

; Forward points accumulate left to right. ApplyInverse groups z with
; translation. Both divide each coordinate by w, even when an affine
; matrix inversion has rounded w just above or below one.
define internal float @point_row(ptr captures(none) %m, i64 %i, <4 x float> %p, i1 %inverse) nounwind memory(argmem: read) alwaysinline {
entry:
  %rp = getelementptr %struct.SquareMatrix4, ptr %m, i64 0, i32 0, i64 %i
  %row = load <4 x float>, ptr %rp, align 16
  %v = fmul <4 x float> %row, %p
  %x = extractelement <4 x float> %v, i32 0
  %y = extractelement <4 x float> %v, i32 1
  %z = extractelement <4 x float> %v, i32 2
  %t = extractelement <4 x float> %v, i32 3
  %xy = fadd float %x, %y
  %xyz = fadd float %xy, %z
  %forward = fadd float %xyz, %t
  %zt = fadd float %z, %t
  %grouped = fadd float %xy, %zt
  %r = select i1 %inverse, float %grouped, float %forward
  ret float %r
}

define internal %struct.Vec3f @transform_point(ptr captures(none) %m, %struct.Vec3f %p, i1 %inverse) nounwind memory(argmem: read) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %z = extractvalue %struct.Vec3f %p, 2
  %v0 = insertelement <4 x float> poison, float %x, i32 0
  %v1 = insertelement <4 x float> %v0, float %y, i32 1
  %v2 = insertelement <4 x float> %v1, float %z, i32 2
  %v = insertelement <4 x float> %v2, float 1.0, i32 3
  %xp = call float @point_row(ptr %m, i64 0, <4 x float> %v, i1 %inverse)
  %yp = call float @point_row(ptr %m, i64 1, <4 x float> %v, i1 %inverse)
  %zp = call float @point_row(ptr %m, i64 2, <4 x float> %v, i1 %inverse)
  %wp = call float @point_row(ptr %m, i64 3, <4 x float> %v, i1 %inverse)
  %affine = fcmp oeq float %wp, 1.0
  br i1 %affine, label %out, label %project
project:
  %xx = fdiv float %xp, %wp
  %yy = fdiv float %yp, %wp
  %zz = fdiv float %zp, %wp
  br label %out
out:
  %u = phi float [ %xp, %entry ], [ %xx, %project ]
  %vout = phi float [ %yp, %entry ], [ %yy, %project ]
  %w = phi float [ %zp, %entry ], [ %zz, %project ]
  %r0 = insertvalue %struct.Vec3f poison, float %u, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %vout, 1
  %r = insertvalue %struct.Vec3f %r1, float %w, 2
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr captures(none) %m, %struct.Vec3f %p) nounwind memory(argmem: read) alwaysinline {
entry:
  %r = call %struct.Vec3f @transform_point(ptr %m, %struct.Vec3f %p, i1 true)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_mat4_apply_point(ptr captures(none) %m, %struct.Vec3f %p) nounwind memory(argmem: read) alwaysinline {
entry:
  %r = call %struct.Vec3f @transform_point(ptr %m, %struct.Vec3f %p, i1 false)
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
  ; v4 applies the inverse transpose without contraction. Keep the
  ; addition order of each column before normalizing vertex normals.
  %p0 = getelementptr %struct.SquareMatrix4, ptr %xf, i64 1, i32 0, i64 0
  %p1 = getelementptr %struct.SquareMatrix4, ptr %xf, i64 1, i32 0, i64 1
  %p2 = getelementptr %struct.SquareMatrix4, ptr %xf, i64 1, i32 0, i64 2
  %r0 = load <4 x float>, ptr %p0, align 16
  %n0 = extractvalue %struct.Vec3f %n, 0
  %v0 = insertelement <4 x float> poison, float %n0, i32 0
  %s0 = shufflevector <4 x float> %v0, <4 x float> poison, <4 x i32> zeroinitializer
  %t0 = fmul <4 x float> %r0, %s0
  %r1 = load <4 x float>, ptr %p1, align 16
  %n1 = extractvalue %struct.Vec3f %n, 1
  %v1 = insertelement <4 x float> poison, float %n1, i32 0
  %s1 = shufflevector <4 x float> %v1, <4 x float> poison, <4 x i32> zeroinitializer
  %t1 = fmul <4 x float> %r1, %s1
  %r2 = load <4 x float>, ptr %p2, align 16
  %n2 = extractvalue %struct.Vec3f %n, 2
  %v2 = insertelement <4 x float> poison, float %n2, i32 0
  %s2 = shufflevector <4 x float> %v2, <4 x float> poison, <4 x i32> zeroinitializer
  %t2 = fmul <4 x float> %r2, %s2
  %xy = fadd <4 x float> %t0, %t1
  %sum = fadd <4 x float> %xy, %t2
  %x = extractelement <4 x float> %sum, i32 0
  %y = extractelement <4 x float> %sum, i32 1
  %z = extractelement <4 x float> %sum, i32 2
  %o0 = insertvalue %struct.Vec3f poison, float %x, 0
  %o1 = insertvalue %struct.Vec3f %o0, float %y, 1
  %out = insertvalue %struct.Vec3f %o1, float %z, 2
  ret %struct.Vec3f %out
}

; LookAt is used for camera setup and per-ray curve frames. As in v4,
; round each product in the three normalization lengths separately. The
; generic compensated LookAt still permits contraction in those reductions.
define dso_local void @pbrt_xform_look_at(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %out) nounwind alwaysinline {
entry:
  %ok = call i1 @pbrt_try_xform_look_at(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %out)
  ret void
}

; Keep the identity fallback for geometry. The parser also needs to know
; whether it came from a degenerate view direction or up vector.
define dso_local i1 @pbrt_try_xform_look_at(%struct.Vec3f %pos, %struct.Vec3f %look, %struct.Vec3f %up, ptr %out) nounwind alwaysinline {
entry:
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %look, %struct.Vec3f %pos)
  %dir = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %delta)
  %upn = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %up)
  %axis = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %upn, %struct.Vec3f %dir)
  %right = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %axis)
  %vertical = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dir, %struct.Vec3f %right)
  %world = getelementptr float, ptr %out, i64 16
  %right0 = extractvalue %struct.Vec3f %right, 0
  %r00 = insertelement <4 x float> poison, float %right0, i32 0
  %vertical0 = extractvalue %struct.Vec3f %vertical, 0
  %r01 = insertelement <4 x float> %r00, float %vertical0, i32 1
  %dir0 = extractvalue %struct.Vec3f %dir, 0
  %r02 = insertelement <4 x float> %r01, float %dir0, i32 2
  %pos0 = extractvalue %struct.Vec3f %pos, 0
  %r03 = insertelement <4 x float> %r02, float %pos0, i32 3
  %row0 = getelementptr float, ptr %world, i64 0
  store <4 x float> %r03, ptr %row0, align 16
  %right1 = extractvalue %struct.Vec3f %right, 1
  %r10 = insertelement <4 x float> poison, float %right1, i32 0
  %vertical1 = extractvalue %struct.Vec3f %vertical, 1
  %r11 = insertelement <4 x float> %r10, float %vertical1, i32 1
  %dir1 = extractvalue %struct.Vec3f %dir, 1
  %r12 = insertelement <4 x float> %r11, float %dir1, i32 2
  %pos1 = extractvalue %struct.Vec3f %pos, 1
  %r13 = insertelement <4 x float> %r12, float %pos1, i32 3
  %row1 = getelementptr float, ptr %world, i64 4
  store <4 x float> %r13, ptr %row1, align 16
  %right2 = extractvalue %struct.Vec3f %right, 2
  %r20 = insertelement <4 x float> poison, float %right2, i32 0
  %vertical2 = extractvalue %struct.Vec3f %vertical, 2
  %r21 = insertelement <4 x float> %r20, float %vertical2, i32 1
  %dir2 = extractvalue %struct.Vec3f %dir, 2
  %r22 = insertelement <4 x float> %r21, float %dir2, i32 2
  %pos2 = extractvalue %struct.Vec3f %pos, 2
  %r23 = insertelement <4 x float> %r22, float %pos2, i32 3
  %row2 = getelementptr float, ptr %world, i64 8
  store <4 x float> %r23, ptr %row2, align 16
  %row3 = getelementptr float, ptr %world, i64 12
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, ptr %row3, align 16
  %ok = call i32 @pbrt_mat4_invert(ptr %world, ptr %out)
  %singular = icmp eq i32 %ok, 0
  br i1 %singular, label %fallback, label %done
fallback:
  call void @pbrt_xform_identity(ptr %out)
  ret i1 false
done:
  ret i1 true
}

define dso_local void @pbrt_xform_perspective_fov_deg(float %fov_deg, float %n, float %f, ptr %out) nounwind alwaysinline {
  call void @lml_xform_perspective_fov_deg_f32(float %fov_deg, float %n, float %f, ptr %out)
  ret void
}

; ============================================================================
; pbrt-v4 Noise. Its fade polynomial and Lerp have a different
; rounding order from the generic linalg routines, visible in BumpMap.
; ============================================================================
; Ken Perlin's permutation, indexed modulo the noise period.
@noise_perm = private unnamed_addr constant [256 x i8] [
  i8 151, i8 160, i8 137, i8 91, i8 90, i8 15, i8 131, i8 13, i8 201, i8 95, i8 96, i8 53, i8 194, i8 233, i8 7, i8 225,
  i8 140, i8 36, i8 103, i8 30, i8 69, i8 142, i8 8, i8 99, i8 37, i8 240, i8 21, i8 10, i8 23, i8 190, i8 6, i8 148,
  i8 247, i8 120, i8 234, i8 75, i8 0, i8 26, i8 197, i8 62, i8 94, i8 252, i8 219, i8 203, i8 117, i8 35, i8 11, i8 32,
  i8 57, i8 177, i8 33, i8 88, i8 237, i8 149, i8 56, i8 87, i8 174, i8 20, i8 125, i8 136, i8 171, i8 168, i8 68, i8 175,
  i8 74, i8 165, i8 71, i8 134, i8 139, i8 48, i8 27, i8 166, i8 77, i8 146, i8 158, i8 231, i8 83, i8 111, i8 229, i8 122,
  i8 60, i8 211, i8 133, i8 230, i8 220, i8 105, i8 92, i8 41, i8 55, i8 46, i8 245, i8 40, i8 244, i8 102, i8 143, i8 54,
  i8 65, i8 25, i8 63, i8 161, i8 1, i8 216, i8 80, i8 73, i8 209, i8 76, i8 132, i8 187, i8 208, i8 89, i8 18, i8 169,
  i8 200, i8 196, i8 135, i8 130, i8 116, i8 188, i8 159, i8 86, i8 164, i8 100, i8 109, i8 198, i8 173, i8 186, i8 3, i8 64,
  i8 52, i8 217, i8 226, i8 250, i8 124, i8 123, i8 5, i8 202, i8 38, i8 147, i8 118, i8 126, i8 255, i8 82, i8 85, i8 212,
  i8 207, i8 206, i8 59, i8 227, i8 47, i8 16, i8 58, i8 17, i8 182, i8 189, i8 28, i8 42, i8 223, i8 183, i8 170, i8 213,
  i8 119, i8 248, i8 152, i8 2, i8 44, i8 154, i8 163, i8 70, i8 221, i8 153, i8 101, i8 155, i8 167, i8 43, i8 172, i8 9,
  i8 129, i8 22, i8 39, i8 253, i8 19, i8 98, i8 108, i8 110, i8 79, i8 113, i8 224, i8 232, i8 178, i8 185, i8 112, i8 104,
  i8 218, i8 246, i8 97, i8 228, i8 251, i8 34, i8 242, i8 193, i8 238, i8 210, i8 144, i8 12, i8 191, i8 179, i8 162, i8 241,
  i8 81, i8 51, i8 145, i8 235, i8 249, i8 14, i8 239, i8 107, i8 49, i8 192, i8 214, i8 31, i8 181, i8 199, i8 106, i8 157,
  i8 184, i8 84, i8 204, i8 176, i8 115, i8 121, i8 50, i8 45, i8 127, i8 4, i8 150, i8 254, i8 138, i8 236, i8 205, i8 93,
  i8 222, i8 114, i8 67, i8 29, i8 24, i8 72, i8 243, i8 141, i8 128, i8 195, i8 78, i8 66, i8 215, i8 61, i8 156, i8 180
], align 16

define internal i32 @noise_hash(i32 %i) nounwind memory(none) alwaysinline {
entry:
  %index = and i32 %i, 255
  %p = getelementptr inbounds [256 x i8], ptr @noise_perm, i64 0, i32 %index
  %byte = load i8, ptr %p, align 1
  %v = zext i8 %byte to i32
  ret i32 %v
}

; Reduce only the integer cell index. This preserves the fractional
; offset for negative inputs and avoids overflowing a signed conversion.
define internal { i32, float } @noise_cell(float %in) nounwind memory(none) alwaysinline {
entry:
  %abs = call float @llvm.fabs.f32(float %in)
  %finite = fcmp olt float %abs, f0x7F800000
  %x = select i1 %finite, float %in, float 0.0
  %ix = call float @llvm.floor.f32(float %x)
  %dx = fsub float %x, %ix
  %scaled = fmul float %ix, 0.00390625
  %block = call float @llvm.floor.f32(float %scaled)
  %origin = fmul float %block, 256.0
  %wrapped = fsub float %ix, %origin
  %cell = fptosi float %wrapped to i32
  %r0 = insertvalue { i32, float } poison, i32 %cell, 0
  %r1 = insertvalue { i32, float } %r0, float %dx, 1
  ret { i32, float } %r1
}

define internal float @noise_weight(float %t) nounwind memory(none) alwaysinline {
entry:
  %t2 = fmul float %t, %t
  %t3 = fmul float %t2, %t
  %t4 = fmul float %t2, %t2
  %t5 = fmul float %t4, %t
  %a = fmul float 6.0, %t5
  %b = fmul float 15.0, %t4
  %c = fmul float 10.0, %t3
  %ab = fsub float %a, %b
  %w = fadd float %ab, %c
  ret float %w
}

define internal float @noise_grad(i32 %x, i32 %y, i32 %z, float %dx, float %dy, float %dz) nounwind memory(none) alwaysinline {
entry:
  %hx = call i32 @noise_hash(i32 %x)
  %iy = add i32 %hx, %y
  %hy = call i32 @noise_hash(i32 %iy)
  %iz = add i32 %hy, %z
  %hz = call i32 @noise_hash(i32 %iz)
  %h = and i32 %hz, 15
  %axis = and i32 %h, 14
  %extra = icmp eq i32 %axis, 12
  %lt8 = icmp ult i32 %h, 8
  %lt4 = icmp ult i32 %h, 4
  %use_x = or i1 %lt8, %extra
  %use_y = or i1 %lt4, %extra
  %u = select i1 %use_x, float %dx, float %dy
  %v = select i1 %use_y, float %dy, float %dz
  %nu = fneg float %u
  %nv = fneg float %v
  %neg0 = trunc i32 %h to i1
  %b1 = and i32 %h, 2
  %neg1 = icmp ne i32 %b1, 0
  %su = select i1 %neg0, float %nu, float %u
  %sv = select i1 %neg1, float %nv, float %v
  %g = fadd float %su, %sv
  ret float %g
}

define dso_local float @pbrt_perlin_noise3(float %x, float %y, float %z) nounwind memory(none) {
entry:
  %xc = call { i32, float } @noise_cell(float %x)
  %ix0 = extractvalue { i32, float } %xc, 0
  %dx0 = extractvalue { i32, float } %xc, 1
  %ix1 = add i32 %ix0, 1
  %dx1 = fsub float %dx0, 1.0
  %wx = call float @noise_weight(float %dx0)
  %yc = call { i32, float } @noise_cell(float %y)
  %iy0 = extractvalue { i32, float } %yc, 0
  %dy0 = extractvalue { i32, float } %yc, 1
  %iy1 = add i32 %iy0, 1
  %dy1 = fsub float %dy0, 1.0
  %wy = call float @noise_weight(float %dy0)
  %zc = call { i32, float } @noise_cell(float %z)
  %iz0 = extractvalue { i32, float } %zc, 0
  %dz0 = extractvalue { i32, float } %zc, 1
  %iz1 = add i32 %iz0, 1
  %dz1 = fsub float %dz0, 1.0
  %wz = call float @noise_weight(float %dz0)
  %g000 = call float @noise_grad(i32 %ix0, i32 %iy0, i32 %iz0, float %dx0, float %dy0, float %dz0)
  %g100 = call float @noise_grad(i32 %ix1, i32 %iy0, i32 %iz0, float %dx1, float %dy0, float %dz0)
  %x00 = call float @pbrt_lerp(float %wx, float %g000, float %g100)
  %g010 = call float @noise_grad(i32 %ix0, i32 %iy1, i32 %iz0, float %dx0, float %dy1, float %dz0)
  %g110 = call float @noise_grad(i32 %ix1, i32 %iy1, i32 %iz0, float %dx1, float %dy1, float %dz0)
  %x10 = call float @pbrt_lerp(float %wx, float %g010, float %g110)
  %y0 = call float @pbrt_lerp(float %wy, float %x00, float %x10)
  %g001 = call float @noise_grad(i32 %ix0, i32 %iy0, i32 %iz1, float %dx0, float %dy0, float %dz1)
  %g101 = call float @noise_grad(i32 %ix1, i32 %iy0, i32 %iz1, float %dx1, float %dy0, float %dz1)
  %x01 = call float @pbrt_lerp(float %wx, float %g001, float %g101)
  %g011 = call float @noise_grad(i32 %ix0, i32 %iy1, i32 %iz1, float %dx0, float %dy1, float %dz1)
  %g111 = call float @noise_grad(i32 %ix1, i32 %iy1, i32 %iz1, float %dx1, float %dy1, float %dz1)
  %x11 = call float @pbrt_lerp(float %wx, float %g011, float %g111)
  %y1 = call float @pbrt_lerp(float %wy, float %x01, float %x11)
  %r = call float @pbrt_lerp(float %wz, float %y0, float %y1)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_eval_cubic_bezier(ptr %cp4, float %u, ptr %out_deriv) nounwind alwaysinline {
  %r = call %struct.Vec3f @lml_eval_cubic_bezier(ptr %cp4, float %u, ptr %out_deriv)
  ret %struct.Vec3f %r
}
