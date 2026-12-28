use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use std.native as mem

pub fn nanovdb_string_hash(str_value: usize) -> i64 {
    let r: i64 = ffi.lml_nanovdb_string_hash(str_value)
    return r
}

pub fn nanovdb_read_mem(buf: usize, len_value: i64, grid_name: usize, out_grid: usize) -> i32 {
    let r: i32 = ffi.lml_nanovdb_read_mem(buf, len_value, grid_name, out_grid)
    return r
}

pub fn nanovdb_read_file(path: usize, grid_name: usize, out_grid: usize) -> i32 {
    let r: i32 = ffi.lml_nanovdb_read_file(path, grid_name, out_grid)
    return r
}

pub fn nanovdb_free(grid: usize) {
    ffi.lml_nanovdb_free(grid)
}

pub fn nanovdb_grid_type(grid: usize) -> i32 {
    let r: i32 = ffi.lml_nanovdb_grid_type(grid)
    return r
}

pub fn nanovdb_grid_class(grid: usize) -> i32 {
    let r: i32 = ffi.lml_nanovdb_grid_class(grid)
    return r
}

pub fn nanovdb_active_voxel_count(grid: usize) -> i64 {
    let r: i64 = ffi.lml_nanovdb_active_voxel_count(grid)
    return r
}

pub fn nanovdb_world_bounds_f64(grid: usize, out_min_f64: usize, out_max_f64: usize) {
    ffi.lml_nanovdb_world_bounds_f64(grid, out_min_f64, out_max_f64)
}

pub fn nanovdb_world_bounds_f32(grid: usize) -> rec.Bounds3f {
    let mn: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let mx: usize = mem.stack(layout.VEC3F_SIZE, 8)
    ffi.lml_nanovdb_world_bounds_f64(grid, mn, mx)
    let a: rec.Vec3f = codec.read_vec3f(mn)
    let b: rec.Vec3f = codec.read_vec3f(mx)
    let r0: rec.Bounds3f = rec.Bounds3f { lo: a, hi: rec.zero_vec3f() }
    let r1: rec.Bounds3f = vec.with_bounds3f_1(r0, b)
    return r1
}

pub fn nanovdb_index_bounds(grid: usize, out_min_i32: usize, out_max_i32: usize) {
    ffi.lml_nanovdb_index_bounds(grid, out_min_i32, out_max_i32)
}

pub fn nanovdb_extrema(grid: usize, out_min: usize, out_max: usize) {
    let mn: usize = mem.stack(4, 4)
    let mx: usize = mem.stack(4, 4)
    ffi.lml_nanovdb_extrema(grid, mn, mx)
    let a: f32 = mem.load_f32(mn)
    let b: f32 = mem.load_f32(mx)
    mem.store_f64(out_min, a as f64)
    mem.store_f64(out_max, b as f64)
}

pub fn nanovdb_world_to_index_point(grid: usize, p: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_nanovdb_world_to_index_point_f64(grid, p)
    return r
}

pub fn nanovdb_world_to_index_vector(grid: usize, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_nanovdb_world_to_index_vector_f64(grid, v)
    return r
}

pub fn nanovdb_accessor_init(acc: usize, grid: usize) {
    ffi.lml_nanovdb_accessor_init(acc, grid)
}

pub fn nanovdb_accessor_get(acc: usize, i: i32, j: i32, k: i32) -> f64 {
    let rf: f32 = ffi.lml_nanovdb_accessor_get(acc, i, j, k)
    return rf as f64
}

pub fn nanovdb_get_value(grid: usize, i: i32, j: i32, k: i32) -> f64 {
    let rf: f32 = ffi.lml_nanovdb_get_value(grid, i, j, k)
    return rf as f64
}

pub fn nanovdb_max_nonnegative_in_index_box(grid: usize, acc: usize, x0: i32, y0: i32, z0: i32, x1: i32, y1: i32, z1: i32) -> f64 {
    let rf: f32 = ffi.lml_nanovdb_max_nonnegative_in_index_box(grid, acc, x0, y0, z0, x1, y1, z1)
    return rf as f64
}

pub fn nanovdb_sample_trilinear_prevalidated_f32x4(acc: usize, grid: usize, data_value: usize, dsz: i64, vxyz: rec.F64x4) -> f64 {
    let rd: f64 = ffi.lml_nanovdb_sample_trilinear_prevalidated_f64x4(acc, grid, data_value, dsz, vxyz)
    return rd
}

fn nanovdb_sample_trilinear_prevalidated_f32(acc: usize, grid: usize, data_value: usize, dsz: i64, x: f64, y: f64, z: f64) -> f64 {
    let rd: f64 = ffi.lml_nanovdb_sample_trilinear_prevalidated_f64(acc, grid, data_value, dsz, x, y, z)
    return rd
}

pub fn nanovdb_sample_trilinear_index_with_accessor(acc: usize, idx_xyz: rec.Vec3f) -> f64 {
    let r: f64 = ffi.lml_nanovdb_sample_trilinear_index_with_accessor_f64(acc, idx_xyz)
    return r
}

pub fn nanovdb_sample_trilinear_index(grid: usize, idx_xyz: rec.Vec3f) -> f64 {
    let r: f64 = ffi.lml_nanovdb_sample_trilinear_index_f64(grid, idx_xyz)
    return r
}

pub fn nanovdb_sample_trilinear_world(grid: usize, world_p: rec.Vec3f) -> f64 {
    let r: f64 = ffi.lml_nanovdb_sample_trilinear_world_f64(grid, world_p)
    return r
}
