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

// Fixed lml-ext layout. After a checked first voxel, a matching leaf
// key exposes the immutable 8 x 8 x 8 array of float samples.
const ACCESSOR_LEAF_X: usize = 8
const ACCESSOR_LEAF_Y: usize = 12
const ACCESSOR_LEAF_Z: usize = 16
const ACCESSOR_LEAF_VALUES: usize = 48
const GRID_BACKGROUND: usize = 36

fn nvdb_lerp(a: f64, b: f64, u: f64) -> f64 {
    // PBRT rounds each product before adding, including on FMA targets.
    let term: f64 = u * (b - a)
    return a + term
}

fn valid_stencil(v: f64) -> bool {
    return v >= -2147483648.0 && v < 2147483647.0
}

fn sample_stencil(acc: usize, grid: usize, x: f64, y: f64, z: f64) -> f64 {
    if !(valid_stencil(x) && valid_stencil(y) && valid_stencil(z)) {
        return mem.load_f32(grid + GRID_BACKGROUND) as f64
    }
    let fx: f64 = ffi.floor_f64(x)
    let fy: f64 = ffi.floor_f64(y)
    let fz: f64 = ffi.floor_f64(z)
    let i: i32 = fx as i32
    let j: i32 = fy as i32
    let k: i32 = fz as i32
    let lx: i32 = i & 7
    let ly: i32 = j & 7
    let lz: i32 = k & 7
    let ux: f64 = x - fx
    let uy: f64 = y - fy
    let uz: f64 = z - fz
    let v000: f64 = nanovdb_accessor_get(acc, i, j, k)
    var v001: f64 = 0.0
    var v011: f64 = 0.0
    var v010: f64 = 0.0
    var v110: f64 = 0.0
    var v111: f64 = 0.0
    var v101: f64 = 0.0
    var v100: f64 = 0.0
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
        v001 = mem.load_f32(base + 4) as f64
        v011 = mem.load_f32(base + 36) as f64
        v010 = mem.load_f32(base + 32) as f64
        v110 = mem.load_f32(base + 288) as f64
        v111 = mem.load_f32(base + 292) as f64
        v101 = mem.load_f32(base + 260) as f64
        v100 = mem.load_f32(base + 256) as f64
    } else {
        v001 = nanovdb_accessor_get(acc, i, j, k + 1)
        v011 = nanovdb_accessor_get(acc, i, j + 1, k + 1)
        v010 = nanovdb_accessor_get(acc, i, j + 1, k)
        v110 = nanovdb_accessor_get(acc, i + 1, j + 1, k)
        v111 = nanovdb_accessor_get(acc, i + 1, j + 1, k + 1)
        v101 = nanovdb_accessor_get(acc, i + 1, j, k + 1)
        v100 = nanovdb_accessor_get(acc, i + 1, j, k)
    }
    let z00: f64 = nvdb_lerp(v000, v001, uz)
    let z01: f64 = nvdb_lerp(v010, v011, uz)
    let z10: f64 = nvdb_lerp(v100, v101, uz)
    let z11: f64 = nvdb_lerp(v110, v111, uz)
    return nvdb_lerp(nvdb_lerp(z00, z01, uy), nvdb_lerp(z10, z11, uy), ux)
}

pub fn nanovdb_sample_trilinear_prevalidated_f32x4(acc: usize, grid: usize, data_value: usize, dsz: i64, vxyz: rec.F64x4) -> f64 {
    if data_value == 0 || dsz <= 0 {
        return 0.0
    }
    return sample_stencil(acc, grid, vxyz.x, vxyz.y, vxyz.z)
}

pub fn nanovdb_sample_trilinear_index_with_accessor(acc: usize, idx_xyz: rec.Vec3f) -> f64 {
    if acc == 0 {
        return 0.0
    }
    let grid: usize = mem.load_usize(acc + layout.PBRT_NANO_VDB_ACCESSOR_GRID)
    if grid == 0 || mem.load_usize(grid + layout.PBRT_NANO_VDB_GRID_BUFFER) == 0 || nanovdb_grid_type(grid) != 1 {
        return 0.0
    }
    return sample_stencil(acc, grid, idx_xyz.x, idx_xyz.y, idx_xyz.z)
}

pub fn nanovdb_sample_trilinear_index(grid: usize, idx_xyz: rec.Vec3f) -> f64 {
    let acc: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    nanovdb_accessor_init(acc, grid)
    return nanovdb_sample_trilinear_index_with_accessor(acc, idx_xyz)
}

pub fn nanovdb_sample_trilinear_world(grid: usize, world_p: rec.Vec3f) -> f64 {
    return nanovdb_sample_trilinear_index(grid, nanovdb_world_to_index_point(grid, world_p))
}
