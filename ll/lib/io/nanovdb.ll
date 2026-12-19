; Stable renderer ABI over lml-ext/nanovdb. See its README for storage and lifetime.

%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }

declare i64 @lml_nanovdb_string_hash(ptr) nounwind

define dso_local i64 @pbrt_nanovdb_string_hash(ptr captures(address_is_null) %str) nounwind memory(argmem: read) alwaysinline {
entry:
  %result = call i64 @lml_nanovdb_string_hash(ptr %str)
  ret i64 %result
}

declare i32 @lml_nanovdb_read_mem(ptr, i64, ptr, ptr) nounwind

define dso_local i32 @pbrt_nanovdb_read_mem(ptr %buf, i64 %len, ptr %grid_name, ptr %out_grid) nounwind alwaysinline {
entry:
  %result = call i32 @lml_nanovdb_read_mem(ptr %buf, i64 %len, ptr %grid_name, ptr %out_grid)
  ret i32 %result
}

declare i32 @lml_nanovdb_read_file(ptr, ptr, ptr) nounwind

define dso_local i32 @pbrt_nanovdb_read_file(ptr %path, ptr %grid_name, ptr %out_grid) nounwind alwaysinline {
entry:
  %result = call i32 @lml_nanovdb_read_file(ptr %path, ptr %grid_name, ptr %out_grid)
  ret i32 %result
}

declare void @lml_nanovdb_free(ptr) nounwind

define dso_local void @pbrt_nanovdb_free(ptr %grid) nounwind alwaysinline {
entry:
  call void @lml_nanovdb_free(ptr %grid)
  ret void
}

declare i32 @lml_nanovdb_grid_type(ptr) nounwind

define dso_local i32 @pbrt_nanovdb_grid_type(ptr captures(address_is_null) %grid) nounwind memory(argmem: read) alwaysinline {
entry:
  %result = call i32 @lml_nanovdb_grid_type(ptr %grid)
  ret i32 %result
}

declare i32 @lml_nanovdb_grid_class(ptr) nounwind

define dso_local i32 @pbrt_nanovdb_grid_class(ptr captures(address_is_null) %grid) nounwind memory(argmem: read) alwaysinline {
entry:
  %result = call i32 @lml_nanovdb_grid_class(ptr %grid)
  ret i32 %result
}

declare i64 @lml_nanovdb_active_voxel_count(ptr) nounwind

define dso_local i64 @pbrt_nanovdb_active_voxel_count(ptr captures(address_is_null) %grid) nounwind memory(argmem: read) alwaysinline {
entry:
  %result = call i64 @lml_nanovdb_active_voxel_count(ptr %grid)
  ret i64 %result
}

declare void @lml_nanovdb_world_bounds_f64(ptr, ptr, ptr) nounwind

define dso_local void @pbrt_nanovdb_world_bounds_f64(ptr %grid, ptr %out_min_f64, ptr %out_max_f64) nounwind alwaysinline {
entry:
  call void @lml_nanovdb_world_bounds_f64(ptr %grid, ptr %out_min_f64, ptr %out_max_f64)
  ret void
}

declare %struct.Bounds3f @lml_nanovdb_world_bounds_f32(ptr) nounwind

define dso_local %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid) nounwind memory(read) alwaysinline {
entry:
  %result = call %struct.Bounds3f @lml_nanovdb_world_bounds_f32(ptr %grid)
  ret %struct.Bounds3f %result
}

declare void @lml_nanovdb_index_bounds(ptr, ptr, ptr) nounwind

define dso_local void @pbrt_nanovdb_index_bounds(ptr %grid, ptr %out_min_i32, ptr %out_max_i32) nounwind alwaysinline {
entry:
  call void @lml_nanovdb_index_bounds(ptr %grid, ptr %out_min_i32, ptr %out_max_i32)
  ret void
}

declare void @lml_nanovdb_extrema(ptr, ptr, ptr) nounwind

define dso_local void @pbrt_nanovdb_extrema(ptr %grid, ptr %out_min, ptr %out_max) nounwind alwaysinline {
entry:
  call void @lml_nanovdb_extrema(ptr %grid, ptr %out_min, ptr %out_max)
  ret void
}

declare %struct.Vec3f @lml_nanovdb_world_to_index_point(ptr, %struct.Vec3f) nounwind

define dso_local %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr captures(address_is_null) %grid, %struct.Vec3f %p) nounwind memory(argmem: read) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_nanovdb_world_to_index_point(ptr %grid, %struct.Vec3f %p)
  ret %struct.Vec3f %result
}

declare %struct.Vec3f @lml_nanovdb_world_to_index_vector(ptr, %struct.Vec3f) nounwind

define dso_local %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr captures(address_is_null) %grid, %struct.Vec3f %v) nounwind memory(argmem: read) alwaysinline {
entry:
  %result = call %struct.Vec3f @lml_nanovdb_world_to_index_vector(ptr %grid, %struct.Vec3f %v)
  ret %struct.Vec3f %result
}

declare void @lml_nanovdb_accessor_init(ptr, ptr) nounwind

define dso_local void @pbrt_nanovdb_accessor_init(ptr captures(address_is_null) %acc, ptr %grid) nounwind memory(argmem: write) alwaysinline {
entry:
  call void @lml_nanovdb_accessor_init(ptr %acc, ptr %grid)
  ret void
}

declare float @lml_nanovdb_accessor_get(ptr, i32, i32, i32) nounwind

define dso_local float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k)
  ret float %result
}

declare float @lml_nanovdb_get_value(ptr, i32, i32, i32) nounwind

define dso_local float @pbrt_nanovdb_get_value(ptr %grid, i32 %i, i32 %j, i32 %k) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_get_value(ptr %grid, i32 %i, i32 %j, i32 %k)
  ret float %result
}

declare float @lml_nanovdb_max_nonnegative_in_index_box(ptr, ptr, i32, i32, i32, i32, i32, i32) nounwind

define dso_local float @pbrt_nanovdb_max_nonnegative_in_index_box(ptr %grid, ptr %acc, i32 %x0, i32 %y0, i32 %z0, i32 %x1, i32 %y1, i32 %z1) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_max_nonnegative_in_index_box(ptr %grid, ptr %acc, i32 %x0, i32 %y0, i32 %z0, i32 %x1, i32 %y1, i32 %z1)
  ret float %result
}

declare float @lml_nanovdb_sample_trilinear_prevalidated_f32x4(ptr, ptr, ptr, i64, <4 x float>) nounwind

define dso_local float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr noalias captures(none) %acc, ptr captures(none) %grid, ptr %data, i64 %dsz, <4 x float> %vxyz) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_sample_trilinear_prevalidated_f32x4(ptr %acc, ptr %grid, ptr %data, i64 %dsz, <4 x float> %vxyz)
  ret float %result
}

declare float @lml_nanovdb_sample_trilinear_prevalidated_f32(ptr, ptr, ptr, i64, float, float, float) nounwind

define dso_local float @pbrt_nanovdb_sample_trilinear_prevalidated_f32(ptr noalias captures(none) %acc, ptr captures(none) %grid, ptr %data, i64 %dsz, float %x, float %y, float %z) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_sample_trilinear_prevalidated_f32(ptr %acc, ptr %grid, ptr %data, i64 %dsz, float %x, float %y, float %z)
  ret float %result
}

declare float @lml_nanovdb_sample_trilinear_index_with_accessor(ptr, %struct.Vec3f) nounwind

define dso_local float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr captures(address_is_null) %acc, %struct.Vec3f %idx_xyz) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_sample_trilinear_index_with_accessor(ptr %acc, %struct.Vec3f %idx_xyz)
  ret float %result
}

declare float @lml_nanovdb_sample_trilinear_index(ptr, %struct.Vec3f) nounwind

define dso_local float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %idx_xyz) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %idx_xyz)
  ret float %result
}

declare float @lml_nanovdb_sample_trilinear_world(ptr, %struct.Vec3f) nounwind

define dso_local float @pbrt_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %world_p) nounwind alwaysinline {
entry:
  %result = call float @lml_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %world_p)
  ret float %result
}
