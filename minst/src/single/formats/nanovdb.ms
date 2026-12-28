use abi.calls as ffi
use abi.records as rec

pub fn nanovdb_string_hash(str_value: usize) -> i64 {
    let result: i64 = ffi.lml_nanovdb_string_hash(str_value)
    return result
}

pub fn nanovdb_read_mem(buf: usize, len_value: i64, grid_name: usize, out_grid: usize) -> i32 {
    let result: i32 = ffi.lml_nanovdb_read_mem(buf, len_value, grid_name, out_grid)
    return result
}

pub fn nanovdb_read_file(path: usize, grid_name: usize, out_grid: usize) -> i32 {
    let result: i32 = ffi.lml_nanovdb_read_file(path, grid_name, out_grid)
    return result
}

pub fn nanovdb_free(grid: usize) {
    ffi.lml_nanovdb_free(grid)
}

pub fn nanovdb_grid_type(grid: usize) -> i32 {
    let result: i32 = ffi.lml_nanovdb_grid_type(grid)
    return result
}

pub fn nanovdb_grid_class(grid: usize) -> i32 {
    let result: i32 = ffi.lml_nanovdb_grid_class(grid)
    return result
}

pub fn nanovdb_active_voxel_count(grid: usize) -> i64 {
    let result: i64 = ffi.lml_nanovdb_active_voxel_count(grid)
    return result
}

pub fn nanovdb_world_bounds_f64(grid: usize, out_min_f64: usize, out_max_f64: usize) {
    ffi.lml_nanovdb_world_bounds_f64(grid, out_min_f64, out_max_f64)
}

pub fn nanovdb_world_bounds_f32(grid: usize) -> rec.Bounds3f {
    let result: rec.Bounds3f = ffi.lml_nanovdb_world_bounds_f32(grid)
    return result
}

pub fn nanovdb_index_bounds(grid: usize, out_min_i32: usize, out_max_i32: usize) {
    ffi.lml_nanovdb_index_bounds(grid, out_min_i32, out_max_i32)
}

pub fn nanovdb_extrema(grid: usize, out_min: usize, out_max: usize) {
    ffi.lml_nanovdb_extrema(grid, out_min, out_max)
}

pub fn nanovdb_world_to_index_point(grid: usize, p: rec.Vec3f) -> rec.Vec3f {
    let result: rec.Vec3f = ffi.lml_nanovdb_world_to_index_point(grid, p)
    return result
}

pub fn nanovdb_world_to_index_vector(grid: usize, v: rec.Vec3f) -> rec.Vec3f {
    let result: rec.Vec3f = ffi.lml_nanovdb_world_to_index_vector(grid, v)
    return result
}

pub fn nanovdb_accessor_init(acc: usize, grid: usize) {
    ffi.lml_nanovdb_accessor_init(acc, grid)
}

pub fn nanovdb_accessor_get(acc: usize, i: i32, j: i32, k: i32) -> f32 {
    let result: f32 = ffi.lml_nanovdb_accessor_get(acc, i, j, k)
    return result
}

pub fn nanovdb_get_value(grid: usize, i: i32, j: i32, k: i32) -> f32 {
    let result: f32 = ffi.lml_nanovdb_get_value(grid, i, j, k)
    return result
}

pub fn nanovdb_max_nonnegative_in_index_box(grid: usize, acc: usize, x0: i32, y0: i32, z0: i32, x1: i32, y1: i32, z1: i32) -> f32 {
    let result: f32 = ffi.lml_nanovdb_max_nonnegative_in_index_box(grid, acc, x0, y0, z0, x1, y1, z1)
    return result
}

pub fn nanovdb_sample_trilinear_prevalidated_f32x4(acc: usize, grid: usize, data_value: usize, dsz: i64, vxyz: rec.F32x4) -> f32 {
    let result: f32 = ffi.lml_nanovdb_sample_trilinear_prevalidated_f32x4(acc, grid, data_value, dsz, vxyz)
    return result
}

fn nanovdb_sample_trilinear_prevalidated_f32(acc: usize, grid: usize, data_value: usize, dsz: i64, x: f32, y: f32, z: f32) -> f32 {
    let result: f32 = ffi.lml_nanovdb_sample_trilinear_prevalidated_f32(acc, grid, data_value, dsz, x, y, z)
    return result
}

pub fn nanovdb_sample_trilinear_index_with_accessor(acc: usize, idx_xyz: rec.Vec3f) -> f32 {
    let result: f32 = ffi.lml_nanovdb_sample_trilinear_index_with_accessor(acc, idx_xyz)
    return result
}

pub fn nanovdb_sample_trilinear_index(grid: usize, idx_xyz: rec.Vec3f) -> f32 {
    let result: f32 = ffi.lml_nanovdb_sample_trilinear_index(grid, idx_xyz)
    return result
}

pub fn nanovdb_sample_trilinear_world(grid: usize, world_p: rec.Vec3f) -> f32 {
    let result: f32 = ffi.lml_nanovdb_sample_trilinear_world(grid, world_p)
    return result
}
