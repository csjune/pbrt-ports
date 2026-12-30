use abi.calls as ffi
use abi.layout
use abi.records as rec
use std.native as mem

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

// Fixed lml-ext layout. After a checked first voxel, a matching leaf
// key exposes the immutable 8 x 8 x 8 array of float samples.
const ACCESSOR_LEAF_X: usize = 8
const ACCESSOR_LEAF_Y: usize = 12
const ACCESSOR_LEAF_Z: usize = 16
const ACCESSOR_LEAF_VALUES: usize = 48
const GRID_BACKGROUND: usize = 36

fn nvdb_lerp(a: f32, b: f32, u: f32) -> f32 {
    // PBRT rounds each product before adding, including on FMA targets.
    let term: f32 = u * (b - a)
    return a + term
}

fn valid_stencil(v: f32) -> bool {
    return v >= -2147483648.0 as f32 && v < 2147483648.0 as f32
}

fn sample_stencil(acc: usize, grid: usize, x: f32, y: f32, z: f32) -> f32 {
    if !(valid_stencil(x) && valid_stencil(y) && valid_stencil(z)) {
        return mem.load_f32(grid + GRID_BACKGROUND)
    }
    let fx: f32 = ffi.floor_f32(x)
    let fy: f32 = ffi.floor_f32(y)
    let fz: f32 = ffi.floor_f32(z)
    let i: i32 = fx as i32
    let j: i32 = fy as i32
    let k: i32 = fz as i32
    let lx: i32 = i & 7
    let ly: i32 = j & 7
    let lz: i32 = k & 7
    let ux: f32 = x - fx
    let uy: f32 = y - fy
    let uz: f32 = z - fz
    let v000: f32 = nanovdb_accessor_get(acc, i, j, k)
    var v001: f32 = 0.0 as f32
    var v011: f32 = 0.0 as f32
    var v010: f32 = 0.0 as f32
    var v110: f32 = 0.0 as f32
    var v111: f32 = 0.0 as f32
    var v101: f32 = 0.0 as f32
    var v100: f32 = 0.0 as f32
    if lx != 7 && ly != 7 && lz != 7 {
        let leaf: usize = mem.load_usize(acc + ACCESSOR_LEAF_VALUES)
        let same_x: bool = mem.load_i32(acc + ACCESSOR_LEAF_X) == i - lx
        let same_y: bool = mem.load_i32(acc + ACCESSOR_LEAF_Y) == j - ly
        let same_z: bool = mem.load_i32(acc + ACCESSOR_LEAF_Z) == k - lz
        if leaf == 0 || !(same_x && same_y && same_z) {
            // Entire stencil lies in the same constant tile or background.
            return v000
        }
        let base: usize = leaf + (64 * lx + 8 * ly + lz) as usize * 4
        v001 = mem.load_f32(base + 4)
        v011 = mem.load_f32(base + 36)
        v010 = mem.load_f32(base + 32)
        v110 = mem.load_f32(base + 288)
        v111 = mem.load_f32(base + 292)
        v101 = mem.load_f32(base + 260)
        v100 = mem.load_f32(base + 256)
    } else {
        v001 = nanovdb_accessor_get(acc, i, j, k + 1)
        v011 = nanovdb_accessor_get(acc, i, j + 1, k + 1)
        v010 = nanovdb_accessor_get(acc, i, j + 1, k)
        v110 = nanovdb_accessor_get(acc, i + 1, j + 1, k)
        v111 = nanovdb_accessor_get(acc, i + 1, j + 1, k + 1)
        v101 = nanovdb_accessor_get(acc, i + 1, j, k + 1)
        v100 = nanovdb_accessor_get(acc, i + 1, j, k)
    }
    let z00: f32 = nvdb_lerp(v000, v001, uz)
    let z01: f32 = nvdb_lerp(v010, v011, uz)
    let z10: f32 = nvdb_lerp(v100, v101, uz)
    let z11: f32 = nvdb_lerp(v110, v111, uz)
    return nvdb_lerp(nvdb_lerp(z00, z01, uy), nvdb_lerp(z10, z11, uy), ux)
}

pub fn nanovdb_sample_trilinear_prevalidated_f32x4(acc: usize, grid: usize, data_value: usize, dsz: i64, vxyz: rec.F32x4) -> f32 {
    if data_value == 0 || dsz <= 0 {
        return 0.0 as f32
    }
    return sample_stencil(acc, grid, vxyz.x, vxyz.y, vxyz.z)
}

pub fn nanovdb_sample_trilinear_index_with_accessor(acc: usize, idx_xyz: rec.Vec3f) -> f32 {
    if acc == 0 {
        return 0.0 as f32
    }
    let grid: usize = mem.load_usize(acc + layout.PBRT_NANO_VDB_ACCESSOR_GRID)
    if grid == 0 || mem.load_usize(grid + layout.PBRT_NANO_VDB_GRID_BUFFER) == 0 || nanovdb_grid_type(grid) != 1 {
        return 0.0 as f32
    }
    return sample_stencil(acc, grid, idx_xyz.x, idx_xyz.y, idx_xyz.z)
}

pub fn nanovdb_sample_trilinear_index(grid: usize, idx_xyz: rec.Vec3f) -> f32 {
    let acc: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    nanovdb_accessor_init(acc, grid)
    return nanovdb_sample_trilinear_index_with_accessor(acc, idx_xyz)
}

pub fn nanovdb_sample_trilinear_world(grid: usize, world_p: rec.Vec3f) -> f32 {
    return nanovdb_sample_trilinear_index(grid, nanovdb_world_to_index_point(grid, world_p))
}
