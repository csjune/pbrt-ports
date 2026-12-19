; lib/math/linalg_shims.ll -- Zero-overhead alwaysinline forwarding shims from
; @pbrt_* linear algebra, noise, and cubic Bezier symbols to lml-ext/linalg (@lml_*).

%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }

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

define dso_local %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_frame_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %v) nounwind memory(none) alwaysinline {
  %r = call %struct.Vec3f @lml_frame_from_local(%struct.Frame %fr, %struct.Vec3f %v)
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

define dso_local %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m, %struct.Vec3f %v) nounwind memory(read) alwaysinline {
  %r = call %struct.Vec3f @lml_mat4_apply_vec(ptr %m, %struct.Vec3f %v)
  ret %struct.Vec3f %r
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
