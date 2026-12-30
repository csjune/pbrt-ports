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

define internal float @nvdb_load_voxel(ptr %base, i32 %index) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr float, ptr %base, i32 %index
  %value = load float, ptr %p, align 1
  ret float %value
}

; PBRT interpolation begins here. lml-ext may fuse lerps for the target CPU.
; Match the renderer's separate subtract, multiply and add at each Z-Y-X step.
%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32 }
%struct.PbrtNanoVDBAccessor = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, i64, i64, i64 }

define internal float @nvdb_lerp(float %a, float %b, float %u) nounwind memory(none) alwaysinline {
entry:
  %delta = fsub float %b, %a
  %term = fmul float %u, %delta
  %value = fadd float %a, %term
  ret float %value
}

define internal i32 @nvdb_floor_index(float %v) nounwind memory(none) alwaysinline {
entry:
  %i = fptosi float %v to i32
  %f = sitofp i32 %i to float
  %below = fcmp olt float %v, %f
  %adjust = sext i1 %below to i32
  %index = add i32 %i, %adjust
  ret i32 %index
}

define dso_local float @pbrt_nanovdb_sample_trilinear_prevalidated_f32(ptr noalias captures(none) %acc, ptr captures(none) %grid, ptr %data, i64 %dsz, float %x, float %y, float %z) nounwind alwaysinline {
entry:
  ; Both floor(v) and floor(v)+1 must fit the signed voxel index.
  %xlo = fcmp oge float %x, -2147483648.0
  %xhi = fcmp olt float %x, 2147483648.0
  %xok = and i1 %xlo, %xhi
  %ylo = fcmp oge float %y, -2147483648.0
  %yhi = fcmp olt float %y, 2147483648.0
  %yok = and i1 %ylo, %yhi
  %zlo = fcmp oge float %z, -2147483648.0
  %zhi = fcmp olt float %z, 2147483648.0
  %zok = and i1 %zlo, %zhi
  %xyok = and i1 %xok, %yok
  %ok = and i1 %xyok, %zok
  br i1 %ok, label %sample, label %background

background:
  %bgp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 6
  %bg = call float @nvdb_load_voxel(ptr %bgp, i32 0)
  ret float %bg

sample:
  %i = call i32 @nvdb_floor_index(float %x)
  %x0 = sitofp i32 %i to float
  %ux = fsub float %x, %x0
  %lx = and i32 %i, 7
  %inside_x = icmp ne i32 %lx, 7
  %j = call i32 @nvdb_floor_index(float %y)
  %y0 = sitofp i32 %j to float
  %uy = fsub float %y, %y0
  %ly = and i32 %j, 7
  %inside_y = icmp ne i32 %ly, 7
  %k = call i32 @nvdb_floor_index(float %z)
  %z0 = sitofp i32 %k to float
  %uz = fsub float %z, %z0
  %lz = and i32 %k, 7
  %inside_z = icmp ne i32 %lz, 7
  ; Let lml-ext walk and validate the first voxel. The accessor then
  ; exposes the immutable float array only for a matching leaf key.
  %v000 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k)
  %inside_xy = and i1 %inside_x, %inside_y
  %interior = and i1 %inside_xy, %inside_z
  br i1 %interior, label %cache, label %boundary

cache:
  %key_x = and i32 %i, -8
  %ptr_x = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 1
  %cached_x = load i32, ptr %ptr_x, align 4
  %hit_x = icmp eq i32 %key_x, %cached_x
  %key_y = and i32 %j, -8
  %ptr_y = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 2
  %cached_y = load i32, ptr %ptr_y, align 4
  %hit_y = icmp eq i32 %key_y, %cached_y
  %key_z = and i32 %k, -8
  %ptr_z = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 3
  %cached_z = load i32, ptr %ptr_z, align 4
  %hit_z = icmp eq i32 %key_z, %cached_z
  %hit_xy = and i1 %hit_x, %hit_y
  %hit = and i1 %hit_xy, %hit_z
  %leaf_ptr = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 11
  %leaf = load ptr, ptr %leaf_ptr, align 8
  %valid = icmp ne ptr %leaf, null
  %use_leaf = and i1 %hit, %valid
  br i1 %use_leaf, label %interpolate, label %constant

constant:
  ; A constant tile or background covers the entire 8^3 cell.
  ret float %v000

interpolate:
  %x64 = shl i32 %lx, 6
  %y8 = shl i32 %ly, 3
  %xy = or i32 %x64, %y8
  %index = or i32 %xy, %lz
  %n001 = add i32 %index, 1
  %f001 = call float @nvdb_load_voxel(ptr %leaf, i32 %n001)
  %n011 = add i32 %index, 9
  %f011 = call float @nvdb_load_voxel(ptr %leaf, i32 %n011)
  %n010 = add i32 %index, 8
  %f010 = call float @nvdb_load_voxel(ptr %leaf, i32 %n010)
  %n110 = add i32 %index, 72
  %f110 = call float @nvdb_load_voxel(ptr %leaf, i32 %n110)
  %n111 = add i32 %index, 73
  %f111 = call float @nvdb_load_voxel(ptr %leaf, i32 %n111)
  %n101 = add i32 %index, 65
  %f101 = call float @nvdb_load_voxel(ptr %leaf, i32 %n101)
  %n100 = add i32 %index, 64
  %f100 = call float @nvdb_load_voxel(ptr %leaf, i32 %n100)
  br label %blend

boundary:
  %i1 = add i32 %i, 1
  %j1 = add i32 %j, 1
  %k1 = add i32 %k, 1
  %b001 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k1)
  %b011 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j1, i32 %k1)
  %b010 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j1, i32 %k)
  %b110 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i1, i32 %j1, i32 %k)
  %b111 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i1, i32 %j1, i32 %k1)
  %b101 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i1, i32 %j, i32 %k1)
  %b100 = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i1, i32 %j, i32 %k)
  br label %blend

blend:
  %v001 = phi float [ %f001, %interpolate ], [ %b001, %boundary ]
  %v011 = phi float [ %f011, %interpolate ], [ %b011, %boundary ]
  %v010 = phi float [ %f010, %interpolate ], [ %b010, %boundary ]
  %v110 = phi float [ %f110, %interpolate ], [ %b110, %boundary ]
  %v111 = phi float [ %f111, %interpolate ], [ %b111, %boundary ]
  %v101 = phi float [ %f101, %interpolate ], [ %b101, %boundary ]
  %v100 = phi float [ %f100, %interpolate ], [ %b100, %boundary ]
  %z00 = call float @nvdb_lerp(float %v000, float %v001, float %uz)
  %z01 = call float @nvdb_lerp(float %v010, float %v011, float %uz)
  %z10 = call float @nvdb_lerp(float %v100, float %v101, float %uz)
  %z11 = call float @nvdb_lerp(float %v110, float %v111, float %uz)
  %y00 = call float @nvdb_lerp(float %z00, float %z01, float %uy)
  %y10 = call float @nvdb_lerp(float %z10, float %z11, float %uy)
  %r = call float @nvdb_lerp(float %y00, float %y10, float %ux)
  ret float %r
}

define dso_local float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr noalias captures(none) %acc, ptr captures(none) %grid, ptr %data, i64 %dsz, <4 x float> %vxyz) nounwind alwaysinline {
entry:
  %x = extractelement <4 x float> %vxyz, i32 0
  %y = extractelement <4 x float> %vxyz, i32 1
  %z = extractelement <4 x float> %vxyz, i32 2
  %value = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32(ptr %acc, ptr %grid, ptr %data, i64 %dsz, float %x, float %y, float %z)
  ret float %value
}

define dso_local float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr captures(address_is_null) %acc, %struct.Vec3f %idx_xyz) nounwind alwaysinline {
entry:
  %empty = icmp eq ptr %acc, null
  br i1 %empty, label %zero, label %check_grid

check_grid:
  %grid = load ptr, ptr %acc, align 8
  %missing = icmp eq ptr %grid, null
  br i1 %missing, label %zero, label %check_data

check_data:
  %data = load ptr, ptr %grid, align 8
  %size_ptr = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 1
  %size = load i64, ptr %size_ptr, align 8
  %type = call i32 @pbrt_nanovdb_grid_type(ptr %grid)
  %is_float = icmp eq i32 %type, 1
  %present = icmp ne ptr %data, null
  %ok = and i1 %is_float, %present
  br i1 %ok, label %sample, label %zero

sample:
  %x = extractvalue %struct.Vec3f %idx_xyz, 0
  %y = extractvalue %struct.Vec3f %idx_xyz, 1
  %z = extractvalue %struct.Vec3f %idx_xyz, 2
  %value = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32(ptr %acc, ptr %grid, ptr %data, i64 %size, float %x, float %y, float %z)
  ret float %value

zero:
  ret float 0.0
}

define dso_local float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %idx_xyz) nounwind alwaysinline {
entry:
  %acc = alloca %struct.PbrtNanoVDBAccessor, align 8
  call void @pbrt_nanovdb_accessor_init(ptr %acc, ptr %grid)
  %value = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc, %struct.Vec3f %idx_xyz)
  ret float %value
}

define dso_local float @pbrt_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %world_p) nounwind alwaysinline {
entry:
  %idx = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %grid, %struct.Vec3f %world_p)
  %value = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %idx)
  ret float %value
}
