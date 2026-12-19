; Stable renderer ABI over lml-ext/ptex. See its README for storage and lifetime.

%struct.Vec3f = type { float, float, float }

declare void @lml_thread_yield()
declare void @lml_ptex_set_global_yield_hook(ptr) nounwind

declare i32 @lml_ptex_open_mem(ptr, i64, ptr) nounwind

define dso_local i32 @pbrt_ptex_open_mem(ptr %buf, i64 %len, ptr %out_ptex) nounwind alwaysinline {
entry:
  call void @lml_ptex_set_global_yield_hook(ptr @lml_thread_yield)
  %result = call i32 @lml_ptex_open_mem(ptr %buf, i64 %len, ptr %out_ptex)
  ret i32 %result
}

declare i32 @lml_ptex_open(ptr, ptr) nounwind

define dso_local i32 @pbrt_ptex_open(ptr %path, ptr %out_ptex) nounwind alwaysinline {
entry:
  call void @lml_ptex_set_global_yield_hook(ptr @lml_thread_yield)
  %result = call i32 @lml_ptex_open(ptr %path, ptr %out_ptex)
  ret i32 %result
}

declare void @lml_ptex_free(ptr) nounwind

define dso_local void @pbrt_ptex_free(ptr %ptex) nounwind alwaysinline {
entry:
  call void @lml_ptex_free(ptr %ptex)
  ret void
}

declare i32 @lml_ptex_num_faces(ptr) nounwind

define dso_local i32 @pbrt_ptex_num_faces(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline {
entry:
  %result = call i32 @lml_ptex_num_faces(ptr %ptex)
  ret i32 %result
}

declare i32 @lml_ptex_num_channels(ptr) nounwind

define dso_local i32 @pbrt_ptex_num_channels(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline {
entry:
  %result = call i32 @lml_ptex_num_channels(ptr %ptex)
  ret i32 %result
}

declare i32 @lml_ptex_mesh_type(ptr) nounwind

define dso_local i32 @pbrt_ptex_mesh_type(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline {
entry:
  %result = call i32 @lml_ptex_mesh_type(ptr %ptex)
  ret i32 %result
}

declare i32 @lml_ptex_data_type(ptr) nounwind

define dso_local i32 @pbrt_ptex_data_type(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline {
entry:
  %result = call i32 @lml_ptex_data_type(ptr %ptex)
  ret i32 %result
}

declare i32 @lml_ptex_face_resolution(ptr, i32, ptr, ptr) nounwind

define dso_local i32 @pbrt_ptex_face_resolution(ptr %ptex, i32 %faceid, ptr %out_u, ptr %out_v) nounwind alwaysinline {
entry:
  %result = call i32 @lml_ptex_face_resolution(ptr %ptex, i32 %faceid, ptr %out_u, ptr %out_v)
  ret i32 %result
}

declare i32 @lml_ptex_face_is_constant(ptr, i32) nounwind

define dso_local i32 @pbrt_ptex_face_is_constant(ptr %ptex, i32 %faceid) nounwind memory(read) alwaysinline {
entry:
  %result = call i32 @lml_ptex_face_is_constant(ptr %ptex, i32 %faceid)
  ret i32 %result
}

declare i32 @lml_ptex_get_face_constant(ptr, i32, i32, i32, ptr) nounwind

define dso_local i32 @pbrt_ptex_get_face_constant(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %result = call i32 @lml_ptex_get_face_constant(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %result
}

declare i32 @lml_ptex_get_pixel(ptr, i32, i32, i32, i32, i32, ptr) nounwind

define dso_local i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %u, i32 %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %result = call i32 @lml_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %u, i32 %v, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %result
}

declare i32 @lml_ptex_eval_point(ptr, i32, float, float, i32, i32, ptr) nounwind

define dso_local i32 @pbrt_ptex_eval_point(ptr %ptex, i32 %faceid, float %u, float %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %result = call i32 @lml_ptex_eval_point(ptr %ptex, i32 %faceid, float %u, float %v, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %result
}

declare i32 @lml_ptex_eval_bilinear(ptr, i32, float, float, i32, i32, ptr) nounwind

define dso_local i32 @pbrt_ptex_eval_bilinear(ptr %ptex, i32 %faceid, float %u_in, float %v_in, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %result = call i32 @lml_ptex_eval_bilinear(ptr %ptex, i32 %faceid, float %u_in, float %v_in, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %result
}

declare i32 @lml_ptex_eval_filtered(ptr, i32, float, float, float, float, float, float, i32, i32, ptr) nounwind

define dso_local i32 @pbrt_ptex_eval_filtered(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %result = call i32 @lml_ptex_eval_filtered(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %result
}

declare %struct.Vec3f @lml_ptex_eval_rgb(ptr, i32, float, float, float, float, float, float) nounwind

define dso_local %struct.Vec3f @pbrt_ptex_eval_rgb(ptr captures(address_is_null) %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2) nounwind alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_ptex_eval_rgb(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2)
  ret %struct.Vec3f %result
}

declare float @lml_ptex_eval_scalar(ptr, i32, float, float, float, float, float, float) nounwind

define dso_local float @pbrt_ptex_eval_scalar(ptr captures(address_is_null) %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2) nounwind alwaysinline {
entry:
  %result = call float @lml_ptex_eval_scalar(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2)
  ret float %result
}
