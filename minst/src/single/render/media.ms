use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.nanovdb
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.film_camera
use render.materials
use render.ray_interaction
use std.native as mem

// The majorant event position seeds the shadow RNG. Compute the length
// once with the CPU reference reduction; do not multiply by its reciprocal.
pub fn majorant_len_sq(v: rec.Vec3f) -> f32 {
    let x: f32 = v.x
    let y: f32 = v.y
    let z: f32 = v.z
    let yy: f32 = y * y
    let xy: f32 = (x * x) + yy
    return (z * z) + xy
}

pub fn majorant_unit(v: rec.Vec3f, len_value: f32) -> rec.Vec3f {
    let nx: f32 = v.x / len_value
    let ny: f32 = v.y / len_value
    let nz: f32 = v.z / len_value
    let a: rec.Vec3f = rec.Vec3f { x: nx, y: 0.0, z: 0.0 }
    let b: rec.Vec3f = vec.with_vec3f_1(a, ny)
    let c: rec.Vec3f = vec.with_vec3f_2(b, nz)
    return c
}

pub type MajorantRay {
    pub d: rec.Vec3f
    pub t_max: f32
}

pub fn medium_direction_size(v: rec.Vec3f) -> f32 {
    return ffi.maxnum_f32(ffi.fabs_f32(v.x), ffi.maxnum_f32(ffi.fabs_f32(v.y), ffi.fabs_f32(v.z)))
}

fn majorant_needs_scale(len2: f32) -> bool {
    return len2 < mem.f32_from_bits(0x00800000) || len2 == mem.f32_from_bits(0x7f800000)
}

// Preserve the physical length when a finite direction loses its length
// during squaring. For ordinary rays keep the original rounding sequence.
pub fn normalize_majorant_ray(d: rec.Vec3f, t_max: f32) -> MajorantRay {
    var direction = d
    var limit = t_max
    var len2 = majorant_len_sq(d)
    if majorant_needs_scale(len2) {
        let scale = medium_direction_size(d)
        if scale == 0.0 as f32 {
            return MajorantRay { d, t_max: 0.0 }
        }
        direction = majorant_unit(d, scale)
        limit = limit * scale
        len2 = majorant_len_sq(direction)
    }
    let len = ffi.sqrt_f32(len2)
    return MajorantRay { d: majorant_unit(direction, len), t_max: limit * len }
}

// Wavefront uses the refined hit position, including on transparent
// boundaries whose squared distance cannot be represented.
pub fn shadow_boundary_parameter(o: rec.Vec3f, d: rec.Vec3f, hit: rec.Vec3f) -> f32 {
    let delta = linalg_shims.vec3_sub(o, hit)
    let p2 = majorant_len_sq(delta)
    let d2 = majorant_len_sq(d)
    if majorant_needs_scale(p2) || majorant_needs_scale(d2) {
        let ps = medium_direction_size(delta)
        let ds = medium_direction_size(d)
        if ps == 0.0 as f32 || ds == 0.0 as f32 {
            return 0.0
        }
        let pl = ffi.sqrt_f32(majorant_len_sq(majorant_unit(delta, ps)))
        let dl = ffi.sqrt_f32(majorant_len_sq(majorant_unit(d, ds)))
        return (ps / ds) * (pl / dl)
    }
    return ffi.sqrt_f32(p2) / ffi.sqrt_f32(d2)
}

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

fn lerp4(t: f32, a: rec.F32x4, b: rec.F32x4) -> rec.F32x4 {
    let vt: rec.F32x4 = splat4(t)
    let vomt: rec.F32x4 = splat4(1.0 as f32 - t)
    let pa: rec.F32x4 = vec.fmul_f32x4(vomt, a)
    return vec.fadd_f32x4(pa, vec.fmul_f32x4(vt, b))
}

fn lerp1(t: f32, a: f32, b: f32) -> f32 {
    let pa: f32 = (1.0 as f32 - t) * a
    return pa + (t * b)
}

fn med_get_baked(med: usize, kind: i32) -> usize {
    let p20: usize = mem.load_usize(med + layout.PBRT_MEDIUM_MAJORANT_GRID)
    if p20 == 0 {
        return 0
    }
    let is0: bool = kind == 0
    let no_grid: bool = is0 || (kind == 3)
    let grid_off: i64 = if kind == 4 { 262144 } else { 4096 }
    let off: i64 = if no_grid { 0 } else { grid_off }
    let bp: usize = p20 + off as usize * 4
    let mag: i64 = mem.load_i64(bp)
    return if mag == 5567905677702612273 { bp } else { 0 }
}

// Bounds3f::Offset(p) = (p - pMin) / (pMax - pMin)
fn bounds_offset(b: rec.Bounds3f, p: rec.Vec3f) -> rec.Vec3f {
    let p0: rec.Vec3f = b.lo
    let p1: rec.Vec3f = b.hi
    let p0x: f32 = p0.x
    let p0y: f32 = p0.y
    let p0z: f32 = p0.z
    let dx: f32 = p1.x - p0x
    let dy: f32 = p1.y - p0y
    let dz: f32 = p1.z - p0z
    let ox: f32 = p.x - p0x
    let oy: f32 = p.y - p0y
    let oz: f32 = p.z - p0z
    let dx_ok: bool = dx < 0.0 as f32 || dx > 0.0 as f32
    let dy_ok: bool = dy < 0.0 as f32 || dy > 0.0 as f32
    let dz_ok: bool = dz < 0.0 as f32 || dz > 0.0 as f32
    let rx0: f32 = ox / dx
    let ry0: f32 = oy / dy
    let rz0: f32 = oz / dz
    let rx: f32 = if dx_ok { rx0 } else { 0.0 as f32 }
    let ry: f32 = if dy_ok { ry0 } else { 0.0 as f32 }
    let rz: f32 = if dz_ok { rz0 } else { 0.0 as f32 }
    let r: rec.Vec3f = linalg_shims.vec3_make(rx, ry, rz)
    return r
}

// Ray-AABB slab intersection returning [tMin, tMax] clipped to [0, ray_tmax]
// Use one vector reciprocal on the common path. Parallel axes are tested
// against the closed slab separately. Nonzero directions whose reciprocal
// overflows need division to preserve both 0/d and subnormal distances.
fn bounds_intersect_t(b: rec.Bounds3f, ro: rec.Vec3f, rd: rec.Vec3f, ray_tmax: f32, cloud: bool, out_t0: usize, out_t1: usize) -> i32 {
    let p0: rec.Vec3f = b.lo
    let p1: rec.Vec3f = b.hi
    let dx: f32 = rd.x
    let dy: f32 = rd.y
    let dz: f32 = rd.z
    let vp0_0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, p0.x)
    let vp0_1: rec.F32x4 = vec.with_f32x4_1(vp0_0, p0.y)
    let vp0: rec.F32x4 = vec.with_f32x4_2(vp0_1, p0.z)
    let vp1_0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, p1.x)
    let vp1_1: rec.F32x4 = vec.with_f32x4_1(vp1_0, p1.y)
    let vp1: rec.F32x4 = vec.with_f32x4_2(vp1_1, p1.z)
    let vo_0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, ro.x)
    let vo_1: rec.F32x4 = vec.with_f32x4_1(vo_0, ro.y)
    let vo: rec.F32x4 = vec.with_f32x4_2(vo_1, ro.z)
    let vd_0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 }, dx)
    let vd_1: rec.F32x4 = vec.with_f32x4_1(vd_0, dy)
    let vd: rec.F32x4 = vec.with_f32x4_2(vd_1, dz)
    let ao: rec.F32x4 = ffi.fabs_v4f32(vo)
    let ad: rec.F32x4 = ffi.fabs_v4f32(vd)
    let o_fin: rec.Flagx4 = vec.olt_f32x4_to_flagx4(ao, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) })
    let d_fin: rec.Flagx4 = vec.olt_f32x4_to_flagx4(ad, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) })
    let b_ord: rec.Flagx4 = vec.ole_f32x4_to_flagx4(vp0, vp1)
    let vok_all: bool = vec.pack_flagx4(vec.and_flagx4(vec.and_flagx4(o_fin, d_fin), b_ord)) == 15
    let tm_ok: bool = ray_tmax >= 0.0 as f32
    let dx_nz: bool = dx < 0.0 as f32 || dx > 0.0 as f32
    let dy_nz: bool = dy < 0.0 as f32 || dy > 0.0 as f32
    let dz_nz: bool = dz < 0.0 as f32 || dz > 0.0 as f32
    let d_nz: bool = (dx_nz || dy_nz) || dz_nz
    // An all-parallel cloud ray stays in the closed box if its origin is inside.
    if !(vok_all && tm_ok && (cloud || d_nz)) {
        return 0
    }
    let vdz = vec.oeq_f32x4_to_flagx4(vd, rec.zero_f32x4())
    let ones = rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }
    let den = vec.select_f32x4(vdz, ones, vd)
    let vinv = vec.fdiv_f32x4(ones, den)
    let inf = mem.f32_from_bits(0x7f800000)
    let overflow = vec.oeq_f32x4_to_flagx4(ffi.fabs_v4f32(vinv), splat4(inf))
    let safe_inv = vec.select_f32x4(overflow, rec.zero_f32x4(), vinv)
    let va0 = vec.fsub_f32x4(vp0, vo)
    let va1 = vec.fsub_f32x4(vp1, vo)
    var vt0 = vec.fmul_f32x4(va0, safe_inv)
    var vt1 = vec.fmul_f32x4(va1, safe_inv)
    if vec.pack_flagx4(overflow) != 0 {
        vt0 = vec.select_f32x4(overflow, vec.fdiv_f32x4(va0, den), vt0)
        vt1 = vec.select_f32x4(overflow, vec.fdiv_f32x4(va1, den), vt1)
    }
    let vsw: rec.Flagx4 = vec.ogt_f32x4_to_flagx4(vt0, vt1)
    let vlo0: rec.F32x4 = vec.select_f32x4(vsw, vt1, vt0)
    let vhi_raw: rec.F32x4 = vec.select_f32x4(vsw, vt0, vt1)
    let vhi0: rec.F32x4 = vec.fmul_f32x4(vhi_raw, rec.F32x4 { x: 1.0000004 as f32, y: 1.0000004 as f32, z: 1.0000004 as f32, w: 1.0000004 as f32 })
    let vge: rec.Flagx4 = vec.oge_f32x4_to_flagx4(vo, vp0)
    let vin: rec.Flagx4 = vec.and_flagx4(vge, vec.ole_f32x4_to_flagx4(vo, vp1))
    let vlo_z: rec.F32x4 = vec.select_f32x4(vin, rec.F32x4 { x: mem.f32_from_bits(0xff800000), y: mem.f32_from_bits(0xff800000), z: mem.f32_from_bits(0xff800000), w: mem.f32_from_bits(0xff800000) }, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) })
    let vhi_z: rec.F32x4 = vec.select_f32x4(vin, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) }, rec.F32x4 { x: mem.f32_from_bits(0xff800000), y: mem.f32_from_bits(0xff800000), z: mem.f32_from_bits(0xff800000), w: mem.f32_from_bits(0xff800000) })
    let vlo: rec.F32x4 = vec.select_f32x4(vdz, vlo_z, vlo0)
    let vhi: rec.F32x4 = vec.select_f32x4(vdz, vhi_z, vhi0)
    let all_ord: bool = vec.pack_flagx4(vec.ord_f32x4_to_flagx4(vlo, vhi)) == 15
    let m0: f32 = ffi.maxnum_f32(0.0 as f32, vlo.x)
    let m1: f32 = ffi.maxnum_f32(m0, vlo.y)
    let t0: f32 = ffi.maxnum_f32(m1, vlo.z)
    let n0: f32 = ffi.minnum_f32(ray_tmax, vhi.x)
    let n1: f32 = ffi.minnum_f32(n0, vhi.y)
    let t1: f32 = ffi.minnum_f32(n1, vhi.z)
    // DDA needs a nonempty interval. CloudMedium also yields a point hit.
    let t_ok0 = t0 < t1 || (cloud && t0 == t1)
    if !((t_ok0 && (t0 < mem.f32_from_bits(0x7f800000))) && all_ord) {
        return 0
    }
    mem.store_f32(out_t0, t0)
    mem.store_f32(out_t1, t1)
    return 1
}

fn safe_fptosi_range(v: f32, lo: f32, hi: f32, nan_fb: f32) -> i32 {
    let v0: f32 = if (v == v && v == v) { v } else { nan_fb }
    let v1: f32 = if v0 >= lo { v0 } else { lo }
    let v2: f32 = if v1 <= hi { v1 } else { hi }
    return v2 as i32
}

fn grid_f32_at(vals: usize, nx: i32, ny: i32, nz: i32, x: i32, y: i32, z: i32) -> f32 {
    let vn: bool = vals == 0
    let lx: bool = x < 0
    let gx: bool = x >= nx
    let ly: bool = y < 0
    let gy: bool = y >= ny
    let lz: bool = z < 0
    let gz: bool = z >= nz
    let ox: bool = lx || gx
    let oy: bool = ly || gy
    let oz: bool = lz || gz
    if ((ox || oy) || oz) || vn {
        return 0.0 as f32
    }
    let i64_value: i64 = (((z as i64 * ny as i64) + y as i64) * nx as i64) + x as i64
    let v: f32 = mem.load_f32(vals + i64_value as usize * 4)
    return v
}

fn grid_f32_lookup(vals: usize, nx: i32, ny: i32, nz: i32, p: rec.Vec3f) -> f32 {
    let vn: bool = vals == 0
    let bx: bool = nx <= 0
    let by: bool = ny <= 0
    let bz: bool = nz <= 0
    let b0: bool = vn || bx
    if b0 || (by || bz) {
        return 0.0 as f32
    }
    let vp0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, p.x)
    let vp1: rec.F32x4 = vec.with_f32x4_1(vp0, p.y)
    let vp: rec.F32x4 = vec.with_f32x4_2(vp1, p.z)
    let vn0: rec.I32x4 = vec.with_i32x4_0(rec.I32x4 { x: 0, y: 0, z: 0, w: 0 }, nx)
    let vn1: rec.I32x4 = vec.with_i32x4_1(vn0, ny)
    let vn_i: rec.I32x4 = vec.with_i32x4_2(vn1, nz)
    let vn_f: rec.F32x4 = vec.sitofp_i32x4_to_f32x4(vn_i)
    let vs: rec.F32x4 = vec.fadd_f32x4(rec.F32x4 { x: -0.5 as f32, y: -0.5 as f32, z: -0.5 as f32, w: 0.0 as f32 }, vec.fmul_f32x4(vp, vn_f))
    let vf: rec.F32x4 = ffi.floor_v4f32(vs)
    let vd: rec.F32x4 = vec.fsub_f32x4(vs, vf)
    let vh: rec.F32x4 = vec.fadd_f32x4(vn_f, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
    let ix: i32 = safe_fptosi_range(vf.x, -2.0 as f32, vh.x, -2.0 as f32)
    let iy: i32 = safe_fptosi_range(vf.y, -2.0 as f32, vh.y, -2.0 as f32)
    let iz: i32 = safe_fptosi_range(vf.z, -2.0 as f32, vh.z, -2.0 as f32)
    let nxm1: i32 = nx - 1
    let nym1: i32 = ny - 1
    let nzm1: i32 = nz - 1
    let in_x: bool = ix as u32 < nxm1 as u32
    let in_y: bool = iy as u32 < nym1 as u32
    let in_z: bool = iz as u32 < nzm1 as u32
    let in_all: bool = (in_x && in_y) && in_z
    if !in_all {
        let dx: f32 = vd.x
        let dy: f32 = vd.y
        let ix1: i32 = ix + 1
        let iy1: i32 = iy + 1
        let iz1: i32 = iz + 1
        let v000: f32 = grid_f32_at(vals, nx, ny, nz, ix, iy, iz)
        let v100: f32 = grid_f32_at(vals, nx, ny, nz, ix1, iy, iz)
        let v010: f32 = grid_f32_at(vals, nx, ny, nz, ix, iy1, iz)
        let v110: f32 = grid_f32_at(vals, nx, ny, nz, ix1, iy1, iz)
        let v001: f32 = grid_f32_at(vals, nx, ny, nz, ix, iy, iz1)
        let v101: f32 = grid_f32_at(vals, nx, ny, nz, ix1, iy, iz1)
        let v011: f32 = grid_f32_at(vals, nx, ny, nz, ix, iy1, iz1)
        let v111: f32 = grid_f32_at(vals, nx, ny, nz, ix1, iy1, iz1)
        let d00: f32 = lerp1(dx, v000, v100)
        let d10: f32 = lerp1(dx, v010, v110)
        let d01: f32 = lerp1(dx, v001, v101)
        let d11: f32 = lerp1(dx, v011, v111)
        let d0: f32 = lerp1(dy, d00, d10)
        let d1: f32 = lerp1(dy, d01, d11)
        let res: f32 = lerp1(vd.z, d0, d1)
        return res
    }
    let nx64: i64 = nx as u32 as i64
    let s_z: i64 = nx64 * ny as u32 as i64
    let row0: i64 = iz as u32 as i64 * s_z
    let i000: i64 = (row0 + (iy as u32 as i64 * nx64)) + ix as u32 as i64
    let i010: i64 = i000 + nx64
    let i001: i64 = i000 + s_z
    let i011: i64 = i010 + s_z
    let q00: rec.F32x2 = codec.read_f32x2(vals + i000 as usize * 4)
    let q10: rec.F32x2 = codec.read_f32x2(vals + i010 as usize * 4)
    let q01: rec.F32x2 = codec.read_f32x2(vals + i001 as usize * 4)
    let q11: rec.F32x2 = codec.read_f32x2(vals + i011 as usize * 4)
    let va: rec.F32x4 = vec.swizzle_f32x2_0_1_2_3(q00, q10)
    let vb: rec.F32x4 = vec.swizzle_f32x2_0_1_2_3(q01, q11)
    let vx0: rec.F32x4 = vec.swizzle_f32x4_0_2_4_6(va, vb)
    let vx1: rec.F32x4 = vec.swizzle_f32x4_1_3_5_7(va, vb)
    let vdx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vd, rec.zero_f32x4())
    let om_dx: rec.F32x4 = vec.fsub_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, vdx)
    let px0: rec.F32x4 = vec.fmul_f32x4(om_dx, vx0)
    let fx4: rec.F32x4 = vec.fadd_f32x4(px0, vec.fmul_f32x4(vdx, vx1))
    let cy0: rec.F32x2 = vec.swizzle_f32x4_0_2(fx4, rec.zero_f32x4())
    let cy1: rec.F32x2 = vec.swizzle_f32x4_1_3(fx4, rec.zero_f32x4())
    let vdy: rec.F32x2 = vec.swizzle_f32x4_1_1(vd, rec.zero_f32x4())
    let py0: rec.F32x2 = vec.fmul_f32x2(vec.fsub_f32x2(rec.F32x2 { x: 1.0 as f32, y: 1.0 as f32 }, vdy), cy0)
    let fy2: rec.F32x2 = vec.fadd_f32x2(py0, vec.fmul_f32x2(vdy, cy1))
    let dz_f: f32 = vd.z
    let pz0: f32 = (1.0 as f32 - dz_f) * fy2.x
    return pz0 + (dz_f * fy2.y)
}

fn grid_rgb_spec_at(rgb_space: usize, vals: usize, nx: i32, ny: i32, nz: i32, x: i32, y: i32, z: i32, lams: rec.F32x4, is_illum: i32) -> rec.F32x4 {
    let vn: bool = vals == 0
    let lx: bool = x < 0
    let gx: bool = x >= nx
    let ly: bool = y < 0
    let gy: bool = y >= ny
    let lz: bool = z < 0
    let gz: bool = z >= nz
    let ox: bool = lx || gx
    let oy: bool = ly || gy
    let oz: bool = lz || gz
    if ((ox || oy) || oz) || vn {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let i64_value: i64 = (((z as i64 * ny as i64) + y as i64) * nx as i64) + x as i64
    let rgb: rec.Vec3f = codec.read_vec3f(vals + i64_value as usize * layout.VEC3F_SIZE)
    let z0: bool = rgb.x <= 0.0 as f32
    let z1: bool = rgb.y <= 0.0 as f32
    let z2: bool = rgb.z <= 0.0 as f32
    if (z0 && z1) && z2 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    if is_illum != 0 {
        let si: rec.F32x4 = materials.illuminant_in_space(rgb_space, rgb, lams)
        return si
    }
    let su: rec.F32x4 = materials.unbounded_in_space(rgb_space, rgb, lams)
    return su
}

fn grid_rgb_lookup_spec4(rgb_space: usize, vals: usize, nx: i32, ny: i32, nz: i32, p: rec.Vec3f, lams: rec.F32x4, is_illum: i32) -> rec.F32x4 {
    let vn: bool = vals == 0
    let bx: bool = nx <= 0
    let by: bool = ny <= 0
    let bz: bool = nz <= 0
    let b0: bool = vn || bx
    if b0 || (by || bz) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let nxf: f32 = nx as f32
    let nyf: f32 = ny as f32
    let nzf: f32 = nz as f32
    let sx: f32 = -0.5 as f32 + (p.x * nxf)
    let sy: f32 = -0.5 as f32 + (p.y * nyf)
    let sz: f32 = -0.5 as f32 + (p.z * nzf)
    let fx: f32 = ffi.floor_f32(sx)
    let fy: f32 = ffi.floor_f32(sy)
    let fz: f32 = ffi.floor_f32(sz)
    let hx: f32 = nxf + 1.0 as f32
    let hy: f32 = nyf + 1.0 as f32
    let hz: f32 = nzf + 1.0 as f32
    let ix: i32 = safe_fptosi_range(fx, -2.0 as f32, hx, -2.0 as f32)
    let iy: i32 = safe_fptosi_range(fy, -2.0 as f32, hy, -2.0 as f32)
    let iz: i32 = safe_fptosi_range(fz, -2.0 as f32, hz, -2.0 as f32)
    let dx: f32 = sx - fx
    let dy: f32 = sy - fy
    let dz: f32 = sz - fz
    let ix1: i32 = ix + 1
    let iy1: i32 = iy + 1
    let iz1: i32 = iz + 1
    let v000: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix, iy, iz, lams, is_illum)
    let v100: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix1, iy, iz, lams, is_illum)
    let v010: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix, iy1, iz, lams, is_illum)
    let v110: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix1, iy1, iz, lams, is_illum)
    let v001: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix, iy, iz1, lams, is_illum)
    let v101: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix1, iy, iz1, lams, is_illum)
    let v011: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix, iy1, iz1, lams, is_illum)
    let v111: rec.F32x4 = grid_rgb_spec_at(rgb_space, vals, nx, ny, nz, ix1, iy1, iz1, lams, is_illum)
    let d00: rec.F32x4 = lerp4(dx, v000, v100)
    let d10: rec.F32x4 = lerp4(dx, v010, v110)
    let d01: rec.F32x4 = lerp4(dx, v001, v101)
    let d11: rec.F32x4 = lerp4(dx, v011, v111)
    let d0: rec.F32x4 = lerp4(dy, d00, d10)
    let d1: rec.F32x4 = lerp4(dy, d01, d11)
    let res: rec.F32x4 = lerp4(dz, d0, d1)
    return res
}

fn grid_poly4_at(polys: usize, nx: i32, ny: i32, nz: i32, x: i32, y: i32, z: i32, lams: rec.F32x4) -> rec.F32x4 {
    let lx: bool = x < 0
    let gx: bool = x >= nx
    let ly: bool = y < 0
    let gy: bool = y >= ny
    let lz: bool = z < 0
    let gz: bool = z >= nz
    let ox: bool = lx || gx
    let oy: bool = ly || gy
    let oz: bool = lz || gz
    if (ox || oy) || oz {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let i64_value: i64 = (((z as i64 * ny as i64) + y as i64) * nx as i64) + x as i64
    let poly: rec.F32x4 = codec.read_f32x4(polys + i64_value as usize * 16)
    let spec: rec.F32x4 = spectrum.rgb_poly4_eval(poly, lams)
    return spec
}

// RGBIlluminantSpectrum includes the illuminant in each voxel before filtering.
fn grid_illum_lerp4(x: f32, a: rec.F32x4, b: rec.F32x4, il: rec.F32x4) -> rec.F32x4 {
    return lerp4(x, vec.fmul_f32x4(a, il), vec.fmul_f32x4(b, il))
}

fn grid_poly4_lookup_spec4(rgb_space: usize, polys: usize, nx: i32, ny: i32, nz: i32, p: rec.Vec3f, lams: rec.F32x4, is_illum: i32) -> rec.F32x4 {
    let vn: bool = polys == 0
    let bx: bool = nx <= 0
    let by: bool = ny <= 0
    let bz: bool = nz <= 0
    let b0: bool = vn || bx
    if b0 || (by || bz) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let nxf: f32 = nx as f32
    let nyf: f32 = ny as f32
    let nzf: f32 = nz as f32
    let sx: f32 = -0.5 as f32 + (p.x * nxf)
    let sy: f32 = -0.5 as f32 + (p.y * nyf)
    let sz: f32 = -0.5 as f32 + (p.z * nzf)
    let fx: f32 = ffi.floor_f32(sx)
    let fy: f32 = ffi.floor_f32(sy)
    let fz: f32 = ffi.floor_f32(sz)
    let hx: f32 = nxf + 1.0 as f32
    let hy: f32 = nyf + 1.0 as f32
    let hz: f32 = nzf + 1.0 as f32
    let ix: i32 = safe_fptosi_range(fx, -2.0 as f32, hx, -2.0 as f32)
    let iy: i32 = safe_fptosi_range(fy, -2.0 as f32, hy, -2.0 as f32)
    let iz: i32 = safe_fptosi_range(fz, -2.0 as f32, hz, -2.0 as f32)
    let dx: f32 = sx - fx
    let dy: f32 = sy - fy
    let dz: f32 = sz - fz
    let nxm1: i32 = nx - 1
    let nym1: i32 = ny - 1
    let nzm1: i32 = nz - 1
    let in_x: bool = ix as u32 < nxm1 as u32
    let in_y: bool = iy as u32 < nym1 as u32
    let in_z: bool = iz as u32 < nzm1 as u32
    var vil = splat4(1.0 as f32)
    if is_illum != 0 {
        let il = mem.load_usize(rgb_space + layout.RGB_COLOR_SPACE_ILLUMINANT)
        vil = spectrum.densely_sampled_eval4(il, lams)
    }
    var base: rec.F32x4 = rec.zero_f32x4()
    if (in_x && in_y) && in_z {
        let nx64: i64 = nx as u32 as i64
        let s_z: i64 = nx64 * ny as u32 as i64
        let row0: i64 = iz as u32 as i64 * s_z
        let i000: i64 = (row0 + (iy as u32 as i64 * nx64)) + ix as u32 as i64
        let i100: i64 = i000 + 1
        let i010: i64 = i000 + nx64
        let i110: i64 = i010 + 1
        let i001: i64 = i000 + s_z
        let i101: i64 = i001 + 1
        let i011: i64 = i010 + s_z
        let i111: i64 = i011 + 1
        let q000: rec.F32x4 = codec.read_f32x4(polys + i000 as usize * 16)
        let q100: rec.F32x4 = codec.read_f32x4(polys + i100 as usize * 16)
        let q010: rec.F32x4 = codec.read_f32x4(polys + i010 as usize * 16)
        let q110: rec.F32x4 = codec.read_f32x4(polys + i110 as usize * 16)
        let q001: rec.F32x4 = codec.read_f32x4(polys + i001 as usize * 16)
        let q101: rec.F32x4 = codec.read_f32x4(polys + i101 as usize * 16)
        let q011: rec.F32x4 = codec.read_f32x4(polys + i011 as usize * 16)
        let q111: rec.F32x4 = codec.read_f32x4(polys + i111 as usize * 16)
        let f000: rec.F32x4 = spectrum.rgb_poly4_eval(q000, lams)
        let f100: rec.F32x4 = spectrum.rgb_poly4_eval(q100, lams)
        let f010: rec.F32x4 = spectrum.rgb_poly4_eval(q010, lams)
        let f110: rec.F32x4 = spectrum.rgb_poly4_eval(q110, lams)
        let f001: rec.F32x4 = spectrum.rgb_poly4_eval(q001, lams)
        let f101: rec.F32x4 = spectrum.rgb_poly4_eval(q101, lams)
        let f011: rec.F32x4 = spectrum.rgb_poly4_eval(q011, lams)
        let f111: rec.F32x4 = spectrum.rgb_poly4_eval(q111, lams)
        let fd00: rec.F32x4 = grid_illum_lerp4(dx, f000, f100, vil)
        let fd10: rec.F32x4 = grid_illum_lerp4(dx, f010, f110, vil)
        let fd01: rec.F32x4 = grid_illum_lerp4(dx, f001, f101, vil)
        let fd11: rec.F32x4 = grid_illum_lerp4(dx, f011, f111, vil)
        let fd0: rec.F32x4 = lerp4(dy, fd00, fd10)
        let fd1: rec.F32x4 = lerp4(dy, fd01, fd11)
        let fres: rec.F32x4 = lerp4(dz, fd0, fd1)
        base = fres
    } else {
        let ix1: i32 = ix + 1
        let iy1: i32 = iy + 1
        let iz1: i32 = iz + 1
        let v000: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix, iy, iz, lams)
        let v100: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix1, iy, iz, lams)
        let v010: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix, iy1, iz, lams)
        let v110: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix1, iy1, iz, lams)
        let v001: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix, iy, iz1, lams)
        let v101: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix1, iy, iz1, lams)
        let v011: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix, iy1, iz1, lams)
        let v111: rec.F32x4 = grid_poly4_at(polys, nx, ny, nz, ix1, iy1, iz1, lams)
        let d00: rec.F32x4 = grid_illum_lerp4(dx, v000, v100, vil)
        let d10: rec.F32x4 = grid_illum_lerp4(dx, v010, v110, vil)
        let d01: rec.F32x4 = grid_illum_lerp4(dx, v001, v101, vil)
        let d11: rec.F32x4 = grid_illum_lerp4(dx, v011, v111, vil)
        let d0: rec.F32x4 = lerp4(dy, d00, d10)
        let d1: rec.F32x4 = lerp4(dy, d01, d11)
        let sres: rec.F32x4 = lerp4(dz, d0, d1)
        base = sres
    }
    return base
}

fn clamp_i32(v: i32, lo: i32, hi: i32) -> i32 {
    let a: i32 = if v < lo { lo } else { v }
    return if a > hi { hi } else { a }
}

fn max_i32(a: i32, b: i32) -> i32 {
    return if a > b { a } else { b }
}

fn min_i32(a: i32, b: i32) -> i32 {
    return if a < b { a } else { b }
}

fn safe_trunc_f64_to_i32(v: f64) -> i32 {
    if v > -2147483648.0 {
        return if v < 2147483647.0 { v as i32 } else { 2147483647 }
    }
    return -2147483648
}

// Match NanoVDB Map::applyInverseMapF(Vec3R): double subtraction & z-product
// narrowed to float for fmaf(), returned as {double, double, double}.
fn nvdb_world_to_index_vec3r(nv_d: usize, px: f32, py: f32, pz: f32) -> rec.F64F64F64Result {
    let vx: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_TRANSLATION)
    let vy: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_TRANSLATION + 4)
    let vz: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_TRANSLATION + 8)
    let dxd: f64 = px as f64 - vx as f64
    let dyd: f64 = py as f64 - vy as f64
    let dzd: f64 = pz as f64 - vz as f64
    let dx: f32 = dxd as f32
    let dy: f32 = dyd as f32
    let m0: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX)
    let m1: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 4)
    let m2: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 8)
    let m3: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 12)
    let m4: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 16)
    let m5: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 20)
    let m6: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 24)
    let m7: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 28)
    let m8: f32 = mem.load_f32(nv_d + layout.PBRT_NANO_VDB_GRID_INVERSE_MATRIX + 32)
    let z2d: f64 = dzd * m2 as f64
    let z5d: f64 = dzd * m5 as f64
    let z8d: f64 = dzd * m8 as f64
    let rx0: f32 = ffi.fma_f32(dy, m1, z2d as f32)
    let rx: f32 = ffi.fma_f32(dx, m0, rx0)
    let ry0: f32 = ffi.fma_f32(dy, m4, z5d as f32)
    let ry: f32 = ffi.fma_f32(dx, m3, ry0)
    let rz0: f32 = ffi.fma_f32(dy, m7, z8d as f32)
    let rz: f32 = ffi.fma_f32(dx, m6, rz0)
    let o0: rec.F64F64F64Result = rec.F64F64F64Result { a: rx as f64, b: 0.0, c: 0.0 }
    let o1: rec.F64F64F64Result = vec.with_f64_f64_f64_result_1(o0, ry as f64)
    let o2: rec.F64F64F64Result = vec.with_f64_f64_f64_result_2(o1, rz as f64)
    return o2
}

// Parallel Z-slice worker for 64x64x64 NanoVDB MajorantGrid construction
fn nvdb_maj_z_worker(z_start: i64, z_end: i64, tid: i32, job: usize) {
    let nv_acc: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let nv_d: usize = mem.load_usize(job + layout.NVDB_MAJ_JOB_DENSITY)
    let nv_grid: usize = mem.load_usize(job + layout.NVDB_MAJ_JOB_GRID)
    let wx0: f32 = mem.load_f32(job + layout.NVDB_MAJ_JOB_X0)
    let wy0: f32 = mem.load_f32(job + layout.NVDB_MAJ_JOB_Y0)
    let wz0: f32 = mem.load_f32(job + layout.NVDB_MAJ_JOB_Z0)
    let wx1: f32 = mem.load_f32(job + layout.NVDB_MAJ_JOB_X1)
    let wy1: f32 = mem.load_f32(job + layout.NVDB_MAJ_JOB_Y1)
    let wz1: f32 = mem.load_f32(job + layout.NVDB_MAJ_JOB_Z1)
    let bix0: i32 = mem.load_i32(job + layout.NVDB_MAJ_JOB_BRICK_X0)
    let biy0: i32 = mem.load_i32(job + layout.NVDB_MAJ_JOB_BRICK_Y0)
    let biz0: i32 = mem.load_i32(job + layout.NVDB_MAJ_JOB_BRICK_Z0)
    let bix1: i32 = mem.load_i32(job + layout.NVDB_MAJ_JOB_BRICK_X1)
    let biy1: i32 = mem.load_i32(job + layout.NVDB_MAJ_JOB_BRICK_Y1)
    let biz1: i32 = mem.load_i32(job + layout.NVDB_MAJ_JOB_BRICK_Z1)
    nanovdb.nanovdb_accessor_init(nv_acc, nv_d)
    let zs32: i32 = z_start as i32
    let ze32: i32 = z_end as i32
    var nmz: i32 = zs32
    while !(nmz >= ze32) {
        let nz0u: f32 = nmz as f32 / 64.0 as f32
        let nz1u: f32 = (nmz + 1) as f32 / 64.0 as f32
        let cw_z0: f32 = lerp1(nz0u, wz0, wz1)
        let cw_z1: f32 = lerp1(nz1u, wz0, wz1)
        let mz_sh: i32 = nmz << 12
        var nmy: i32 = 0
        while !(nmy >= 64) {
            let ny0u: f32 = nmy as f32 / 64.0 as f32
            let ny1u: f32 = (nmy + 1) as f32 / 64.0 as f32
            let cw_y0: f32 = lerp1(ny0u, wy0, wy1)
            let cw_y1: f32 = lerp1(ny1u, wy0, wy1)
            let mzy_base: i32 = mz_sh | (nmy << 6)
            var nmx: i32 = 0
            while !(nmx >= 64) {
                let nx0u: f32 = nmx as f32 / 64.0 as f32
                let nx1u: f32 = (nmx + 1) as f32 / 64.0 as f32
                let cw_x0: f32 = lerp1(nx0u, wx0, wx1)
                let cw_x1: f32 = lerp1(nx1u, wx0, wx1)
                let wb_x0: f32 = ffi.minnum_f32(cw_x0, cw_x1)
                let wb_x1: f32 = ffi.maxnum_f32(cw_x0, cw_x1)
                let wb_y0: f32 = ffi.minnum_f32(cw_y0, cw_y1)
                let wb_y1: f32 = ffi.maxnum_f32(cw_y0, cw_y1)
                let wb_z0: f32 = ffi.minnum_f32(cw_z0, cw_z1)
                let wb_z1: f32 = ffi.maxnum_f32(cw_z0, cw_z1)
                let ic0: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x0, wb_y0, wb_z0)
                let ic1: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x1, wb_y0, wb_z0)
                let ic2: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x0, wb_y1, wb_z0)
                let ic3: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x1, wb_y1, wb_z0)
                let ic4: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x0, wb_y0, wb_z1)
                let ic5: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x1, wb_y0, wb_z1)
                let ic6: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x0, wb_y1, wb_z1)
                let ic7: rec.F64F64F64Result = nvdb_world_to_index_vec3r(nv_d, wb_x1, wb_y1, wb_z1)
                let c0x: f64 = ic0.a
                let c0y: f64 = ic0.b
                let c0z: f64 = ic0.c
                let c1x: f64 = ic1.a
                let c1y: f64 = ic1.b
                let c1z: f64 = ic1.c
                let c2x: f64 = ic2.a
                let c2y: f64 = ic2.b
                let c2z: f64 = ic2.c
                let c3x: f64 = ic3.a
                let c3y: f64 = ic3.b
                let c3z: f64 = ic3.c
                let c4x: f64 = ic4.a
                let c4y: f64 = ic4.b
                let c4z: f64 = ic4.c
                let c5x: f64 = ic5.a
                let c5y: f64 = ic5.b
                let c5z: f64 = ic5.c
                let c6x: f64 = ic6.a
                let c6y: f64 = ic6.b
                let c6z: f64 = ic6.c
                let c7x: f64 = ic7.a
                let c7y: f64 = ic7.b
                let c7z: f64 = ic7.c
                let mnx01: f64 = ffi.minnum_f64(c0x, c1x)
                let mnx23: f64 = ffi.minnum_f64(c2x, c3x)
                let mnx45: f64 = ffi.minnum_f64(c4x, c5x)
                let mnx67: f64 = ffi.minnum_f64(c6x, c7x)
                let mnx03: f64 = ffi.minnum_f64(mnx01, mnx23)
                let mnx47: f64 = ffi.minnum_f64(mnx45, mnx67)
                let i0x: f64 = ffi.minnum_f64(mnx03, mnx47)
                let mxx01: f64 = ffi.maxnum_f64(c0x, c1x)
                let mxx23: f64 = ffi.maxnum_f64(c2x, c3x)
                let mxx45: f64 = ffi.maxnum_f64(c4x, c5x)
                let mxx67: f64 = ffi.maxnum_f64(c6x, c7x)
                let mxx03: f64 = ffi.maxnum_f64(mxx01, mxx23)
                let mxx47: f64 = ffi.maxnum_f64(mxx45, mxx67)
                let i1x: f64 = ffi.maxnum_f64(mxx03, mxx47)
                let mny01: f64 = ffi.minnum_f64(c0y, c1y)
                let mny23: f64 = ffi.minnum_f64(c2y, c3y)
                let mny45: f64 = ffi.minnum_f64(c4y, c5y)
                let mny67: f64 = ffi.minnum_f64(c6y, c7y)
                let mny03: f64 = ffi.minnum_f64(mny01, mny23)
                let mny47: f64 = ffi.minnum_f64(mny45, mny67)
                let i0y: f64 = ffi.minnum_f64(mny03, mny47)
                let mxy01: f64 = ffi.maxnum_f64(c0y, c1y)
                let mxy23: f64 = ffi.maxnum_f64(c2y, c3y)
                let mxy45: f64 = ffi.maxnum_f64(c4y, c5y)
                let mxy67: f64 = ffi.maxnum_f64(c6y, c7y)
                let mxy03: f64 = ffi.maxnum_f64(mxy01, mxy23)
                let mxy47: f64 = ffi.maxnum_f64(mxy45, mxy67)
                let i1y: f64 = ffi.maxnum_f64(mxy03, mxy47)
                let mnz01: f64 = ffi.minnum_f64(c0z, c1z)
                let mnz23: f64 = ffi.minnum_f64(c2z, c3z)
                let mnz45: f64 = ffi.minnum_f64(c4z, c5z)
                let mnz67: f64 = ffi.minnum_f64(c6z, c7z)
                let mnz03: f64 = ffi.minnum_f64(mnz01, mnz23)
                let mnz47: f64 = ffi.minnum_f64(mnz45, mnz67)
                let i0z: f64 = ffi.minnum_f64(mnz03, mnz47)
                let mxz01: f64 = ffi.maxnum_f64(c0z, c1z)
                let mxz23: f64 = ffi.maxnum_f64(c2z, c3z)
                let mxz45: f64 = ffi.maxnum_f64(c4z, c5z)
                let mxz67: f64 = ffi.maxnum_f64(c6z, c7z)
                let mxz03: f64 = ffi.maxnum_f64(mxz01, mxz23)
                let mxz47: f64 = ffi.maxnum_f64(mxz45, mxz67)
                let i1z: f64 = ffi.maxnum_f64(mxz03, mxz47)
                let dx0: f64 = i0x - 1.0
                let dx1: f64 = i1x + 1.0
                let dy0: f64 = i0y - 1.0
                let dy1: f64 = i1y + 1.0
                let dz0: f64 = i0z - 1.0
                let dz1: f64 = i1z + 1.0
                let dx0_fl: f64 = ffi.floor_f64(dx0)
                let dx1_cl: f64 = ffi.ceil_f64(dx1)
                let dy0_fl: f64 = ffi.floor_f64(dy0)
                let dy1_cl: f64 = ffi.ceil_f64(dy1)
                let dz0_fl: f64 = ffi.floor_f64(dz0)
                let dz1_cl: f64 = ffi.ceil_f64(dz1)
                let nxi0_b: i32 = safe_trunc_f64_to_i32(dx0_fl)
                let nxi1_b: i32 = safe_trunc_f64_to_i32(dx1_cl)
                let nyi0_b: i32 = safe_trunc_f64_to_i32(dy0_fl)
                let nyi1_b: i32 = safe_trunc_f64_to_i32(dy1_cl)
                let nzi0_b: i32 = safe_trunc_f64_to_i32(dz0_fl)
                let nzi1_b: i32 = safe_trunc_f64_to_i32(dz1_cl)
                let nxi0: i32 = max_i32(nxi0_b, bix0)
                let nxi1: i32 = min_i32(nxi1_b, bix1)
                let nyi0: i32 = max_i32(nyi0_b, biy0)
                let nyi1: i32 = min_i32(nyi1_b, biy1)
                let nzi0: i32 = max_i32(nzi0_b, biz0)
                let nzi1: i32 = min_i32(nzi1_b, biz1)
                let ex_e: bool = nxi0 > nxi1
                let ey_e: bool = nyi0 > nyi1
                let ez_e: bool = nzi0 > nzi1
                var cell_v: f32 = 0.0
                if (ex_e || ey_e) || ez_e {
                    cell_v = 0.0 as f32
                } else {
                    let bmax: f32 = nanovdb.nanovdb_max_nonnegative_in_index_box(nv_d, nv_acc, nxi0, nyi0, nzi0, nxi1, nyi1, nzi1)
                    cell_v = bmax
                }
                mem.store_f32(nv_grid + (mzy_base | nmx) as u32 as i64 as usize * 4, cell_v)
                let nmx1: i32 = nmx + 1
                nmx = nmx1
            }
            let nmy1: i32 = nmy + 1
            nmy = nmy1
        }
        let nmz1: i32 = nmz + 1
        nmz = nmz1
    }
}

pub fn medium_build_majorant(med: usize) {
    let nv_imin: usize = mem.stack(12, 4)
    let nv_imax: usize = mem.stack(12, 4)
    let nv_gmin: usize = mem.stack(4, 4)
    let nv_gmax: usize = mem.stack(4, 4)
    let nv_job: usize = mem.stack(layout.NVDB_MAJ_JOB_SIZE, 8)
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    if kind == 4 {
        let nv_f20: usize = med + layout.PBRT_MEDIUM_MAJORANT_GRID
        let nv_d: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
        if nv_d == 0 {
            mem.store_usize(nv_f20, 0)
        } else {
            let nv_grid: usize = ffi.lml_alloc_zero(1048576 as i64 + layout.MED_BAKED_SIZE as i64)
            mem.store_usize(nv_f20, nv_grid)
            if nv_grid != 0 {
                var visit_nv_fill_const: bool = false
                nanovdb.nanovdb_index_bounds(nv_d, nv_imin, nv_imax)
                nanovdb.nanovdb_extrema(nv_d, nv_gmin, nv_gmax)
                let gmax_raw: f32 = mem.load_f32(nv_gmax)
                let gmax_pos: f32 = ffi.maxnum_f32(0.0 as f32, gmax_raw)
                let bix0: i32 = mem.load_i32(nv_imin)
                let biy0: i32 = mem.load_i32(nv_imin + 4)
                let biz0: i32 = mem.load_i32(nv_imin + 8)
                let bix1: i32 = mem.load_i32(nv_imax)
                let biy1: i32 = mem.load_i32(nv_imax + 4)
                let biz1: i32 = mem.load_i32(nv_imax + 8)
                let ok_nx: bool = bix0 <= bix1
                let ok_ny: bool = biy0 <= biy1
                let ok_nz: bool = biz0 <= biz1
                if (ok_nx && ok_ny) && ok_nz {
                    let nv_bnd: rec.Bounds3f = codec.read_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS)
                    let nv_bp0: rec.Vec3f = nv_bnd.lo
                    let nv_bp1: rec.Vec3f = nv_bnd.hi
                    let nv_wx0: f32 = nv_bp0.x
                    let nv_wy0: f32 = nv_bp0.y
                    let nv_wz0: f32 = nv_bp0.z
                    let nv_wx1: f32 = nv_bp1.x
                    let nv_wy1: f32 = nv_bp1.y
                    let nv_wz1: f32 = nv_bp1.z
                    let nwb0: bool = !(nv_wx0 <= nv_wx1)
                    let nwb1: bool = !(nv_wy0 <= nv_wy1)
                    let nwb2: bool = !(nv_wz0 <= nv_wz1)
                    if (nwb0 || nwb1) || nwb2 {
                        visit_nv_fill_const = true
                    } else {
                        mem.store_usize(nv_job + layout.NVDB_MAJ_JOB_DENSITY, nv_d)
                        mem.store_usize(nv_job + layout.NVDB_MAJ_JOB_GRID, nv_grid)
                        mem.store_f32(nv_job + layout.NVDB_MAJ_JOB_X0, nv_wx0)
                        mem.store_f32(nv_job + layout.NVDB_MAJ_JOB_Y0, nv_wy0)
                        mem.store_f32(nv_job + layout.NVDB_MAJ_JOB_Z0, nv_wz0)
                        mem.store_f32(nv_job + layout.NVDB_MAJ_JOB_X1, nv_wx1)
                        mem.store_f32(nv_job + layout.NVDB_MAJ_JOB_Y1, nv_wy1)
                        mem.store_f32(nv_job + layout.NVDB_MAJ_JOB_Z1, nv_wz1)
                        mem.store_i32(nv_job + layout.NVDB_MAJ_JOB_BRICK_X0, bix0)
                        mem.store_i32(nv_job + layout.NVDB_MAJ_JOB_BRICK_Y0, biy0)
                        mem.store_i32(nv_job + layout.NVDB_MAJ_JOB_BRICK_Z0, biz0)
                        mem.store_i32(nv_job + layout.NVDB_MAJ_JOB_BRICK_X1, bix1)
                        mem.store_i32(nv_job + layout.NVDB_MAJ_JOB_BRICK_Y1, biy1)
                        mem.store_i32(nv_job + layout.NVDB_MAJ_JOB_BRICK_Z1, biz1)
                        ffi.lml_parallel_for(0, 64, 1, mem.function(nvdb_maj_z_worker), nv_job)
                    }
                } else {
                    visit_nv_fill_const = true
                }
                if visit_nv_fill_const {
                    var fci: i32 = 0
                    loop {
                        mem.store_f32(nv_grid + fci as i64 as usize * 4, gmax_pos)
                        let fci1: i32 = fci + 1
                        if !(fci1 < 262144) {
                            break
                        }
                        fci = fci1
                    }
                }
            }
        }
    } else {
        let is_ug: bool = kind == 1
        if is_ug || (kind == 2) {
            let f20: usize = med + layout.PBRT_MEDIUM_MAJORANT_GRID
            let nx: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NX)
            let ny: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NY)
            let nz: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NZ)
            let nx_bad: bool = nx <= 0
            let ny_bad: bool = ny <= 0
            let nz_bad: bool = nz <= 0
            let dens_ptr: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
            let sa_ptr: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_A_GRID)
            let ss_ptr: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_S_GRID)
            let sscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
            let ug_missing: bool = is_ug && (dens_ptr == 0)
            let db0: bool = nx_bad || ny_bad
            if db0 || (nz_bad || ug_missing) {
                mem.store_usize(f20, 0)
            } else {
                let grid: usize = ffi.lml_alloc_zero(16384 as i64 + layout.MED_BAKED_SIZE as i64)
                mem.store_usize(f20, grid)
                if grid != 0 {
                    let nxf: f32 = nx as f32
                    let nyf: f32 = ny as f32
                    let nzf: f32 = nz as f32
                    let nxm1: i32 = nx - 1
                    let nym1: i32 = ny - 1
                    let nzm1: i32 = nz - 1
                    let nx64_g: i64 = nx as i64
                    let ny64_g: i64 = ny as i64
                    var mz: i32 = 0
                    while !(mz >= 16) {
                        let z0u: f32 = mz as f32 * 0.0625 as f32
                        let z1u: f32 = (mz + 1) as f32 * 0.0625 as f32
                        let zs0: f32 = -0.5 as f32 + (z0u * nzf)
                        let zs1: f32 = -0.5 as f32 + (z1u * nzf)
                        let zfl0: f32 = ffi.floor_f32(zs0)
                        let zfl1: f32 = ffi.floor_f32(zs1)
                        let zi0_r: i32 = safe_fptosi_range(zfl0, -1.0737418e9 as f32, 1.0737418e9 as f32, 0.0 as f32)
                        let zi1_r0: i32 = safe_fptosi_range(zfl1, -1.0737418e9 as f32, 1.0737418e9 as f32, 0.0 as f32)
                        let zi1_r: i32 = zi1_r0 + 1
                        let zi0: i32 = clamp_i32(zi0_r, 0, nzm1)
                        let zi1: i32 = clamp_i32(zi1_r, 0, nzm1)
                        var my: i32 = 0
                        while !(my >= 16) {
                            let y0u: f32 = my as f32 * 0.0625 as f32
                            let y1u: f32 = (my + 1) as f32 * 0.0625 as f32
                            let ys0: f32 = -0.5 as f32 + (y0u * nyf)
                            let ys1: f32 = -0.5 as f32 + (y1u * nyf)
                            let yfl0: f32 = ffi.floor_f32(ys0)
                            let yfl1: f32 = ffi.floor_f32(ys1)
                            let yi0_r: i32 = safe_fptosi_range(yfl0, -1.0737418e9 as f32, 1.0737418e9 as f32, 0.0 as f32)
                            let yi1_r0: i32 = safe_fptosi_range(yfl1, -1.0737418e9 as f32, 1.0737418e9 as f32, 0.0 as f32)
                            let yi1_r: i32 = yi1_r0 + 1
                            let yi0: i32 = clamp_i32(yi0_r, 0, nym1)
                            let yi1: i32 = clamp_i32(yi1_r, 0, nym1)
                            var mx: i32 = 0
                            while !(mx >= 16) {
                                let x0u: f32 = mx as f32 * 0.0625 as f32
                                let x1u: f32 = (mx + 1) as f32 * 0.0625 as f32
                                let xs0: f32 = -0.5 as f32 + (x0u * nxf)
                                let xs1: f32 = -0.5 as f32 + (x1u * nxf)
                                let xfl0: f32 = ffi.floor_f32(xs0)
                                let xfl1: f32 = ffi.floor_f32(xs1)
                                let xi0_r: i32 = safe_fptosi_range(xfl0, -1.0737418e9 as f32, 1.0737418e9 as f32, 0.0 as f32)
                                let xi1_r0: i32 = safe_fptosi_range(xfl1, -1.0737418e9 as f32, 1.0737418e9 as f32, 0.0 as f32)
                                let xi1_r: i32 = xi1_r0 + 1
                                let xi0: i32 = clamp_i32(xi0_r, 0, nxm1)
                                let xi1: i32 = clamp_i32(xi1_r, 0, nxm1)
                                var vz: i32 = zi0
                                var vmax_z: f32 = 0.0 as f32
                                while !(vz > zi1) {
                                    var vy: i32 = yi0
                                    var vmax_y: f32 = vmax_z
                                    while !(vy > yi1) {
                                        var vx: i32 = xi0
                                        var vmax_x: f32 = vmax_y
                                        while !(vx > xi1) {
                                            let v64: i64 = (((vz as i64 * ny64_g) + vy as i64) * nx64_g) + vx as i64
                                            var cell_v: f32 = 0.0
                                            if is_ug {
                                                let dv: f32 = mem.load_f32(dens_ptr + v64 as usize * 4)
                                                cell_v = dv
                                            } else {
                                                var sa_m: f32 = 0.0
                                                if sa_ptr != 0 {
                                                    let sav: rec.Vec3f = codec.read_vec3f(sa_ptr + v64 as usize * layout.VEC3F_SIZE)
                                                    let sam0: f32 = ffi.maxnum_f32(sav.x, sav.y)
                                                    let sam1: f32 = ffi.maxnum_f32(sam0, sav.z)
                                                    let sam2: f32 = ffi.maxnum_f32(sam1, 0.0 as f32)
                                                    let sa_hi: f32 = 2.0 as f32 * sam2
                                                    sa_m = sa_hi
                                                } else {
                                                    sa_m = 1.0 as f32
                                                }
                                                var ss_m: f32 = 0.0
                                                if ss_ptr != 0 {
                                                    let ssv: rec.Vec3f = codec.read_vec3f(ss_ptr + v64 as usize * layout.VEC3F_SIZE)
                                                    let ssm0: f32 = ffi.maxnum_f32(ssv.x, ssv.y)
                                                    let ssm1: f32 = ffi.maxnum_f32(ssm0, ssv.z)
                                                    let ssm2: f32 = ffi.maxnum_f32(ssm1, 0.0 as f32)
                                                    let ss_hi: f32 = 2.0 as f32 * ssm2
                                                    ss_m = ss_hi
                                                } else {
                                                    ss_m = 1.0 as f32
                                                }
                                                let rg_v: f32 = sscale * (sa_m + ss_m)
                                                cell_v = rg_v
                                            }
                                            let vmax_n: f32 = ffi.maxnum_f32(vmax_x, cell_v)
                                            let vx1: i32 = vx + 1
                                            vx = vx1
                                            vmax_x = vmax_n
                                        }
                                        let vy1: i32 = vy + 1
                                        vy = vy1
                                        vmax_y = vmax_x
                                    }
                                    let vz1: i32 = vz + 1
                                    vz = vz1
                                    vmax_z = vmax_y
                                }
                                mem.store_f32(grid + ((((mz << 4) + my) << 4) + mx) as i64 as usize * 4, vmax_z)
                                let mx1: i32 = mx + 1
                                mx = mx1
                            }
                            let my1: i32 = my + 1
                            my = my1
                        }
                        let mz1: i32 = mz + 1
                        mz = mz1
                    }
                }
            }
        }
    }
    medium_bake(med)
}

fn bake_rgb_voxel_grid(rgb_space: usize, rgb_ptr: usize, nvox: i64) -> usize {
    let null_g: bool = rgb_ptr == 0
    let bad_n0: bool = nvox <= 0
    let bad_n1: bool = nvox > 67108864
    if (null_g || bad_n0) || bad_n1 {
        return 0
    }
    let dst: usize = ffi.lml_alloc_zero(nvox * 16 as i64)
    if dst == 0 {
        return 0
    }
    var i: i64 = 0
    loop {
        let rgb: rec.Vec3f = codec.read_vec3f(rgb_ptr + i as usize * layout.VEC3F_SIZE)
        let poly: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(rgb_space, rgb)
        codec.write_f32x4(dst + i as usize * 16, poly)
        let i1: i64 = i + 1
        if !(i1 < nvox) {
            break
        }
        i = i1
    }
    return dst
}

// Pre-bake constant & RGBGrid spectra once at scene finalization (idempotent, zero ABI change)
pub fn medium_bake(med: usize) {
    if med == 0 {
        return
    }
    let space_sa: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES)
    let space_ss: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 8)
    let space_le: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 16)
    let f3: usize = med + layout.PBRT_MEDIUM_SIGMA_A_RGB
    let f4: usize = med + layout.PBRT_MEDIUM_SIGMA_S_RGB
    let f5: usize = med + layout.PBRT_MEDIUM_LE_RGB
    let f20: usize = med + layout.PBRT_MEDIUM_MAJORANT_GRID
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    let p20_0: usize = mem.load_usize(f20)
    let is0: bool = kind == 0
    var bp: usize = 0
    if is0 || (kind == 3) {
        if p20_0 == 0 {
            let sm: usize = ffi.lml_alloc_zero(layout.MED_BAKED_SIZE as i64)
            if sm == 0 {
                return
            }
            mem.store_usize(f20, sm)
            bp = sm
        } else {
            bp = p20_0
        }
    } else {
        if p20_0 == 0 {
            return
        }
        let goff_b: i64 = if kind == 4 { 262144 } else { 4096 }
        let gbp: usize = p20_0 + goff_b as usize * 4
        bp = gbp
    }
    let cur_mag: i64 = mem.load_i64(bp)
    if cur_mag == 5567905677702612273 {
        return
    }
    let sa_rgb: rec.Vec3f = codec.read_vec3f(f3)
    let ss_rgb: rec.Vec3f = codec.read_vec3f(f4)
    let le_rgb: rec.Vec3f = codec.read_vec3f(f5)
    let sa_p: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(space_sa, sa_rgb)
    let ss_p: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(space_ss, ss_rgb)
    let le_p: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(space_le, le_rgb)
    codec.write_f32x4(bp + layout.MED_BAKED_SIGMA_A, sa_p)
    codec.write_f32x4(bp + layout.MED_BAKED_SIGMA_S, ss_p)
    codec.write_f32x4(bp + layout.MED_BAKED_LE, le_p)
    if kind == 2 {
        let nx: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NX)
        let ny: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NY)
        let nz: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NZ)
        let okx: bool = nx > 0
        let oky: bool = ny > 0
        let okz: bool = nz > 0
        if (okx && oky) && okz {
            let nvox: i64 = (nx as u32 as i64 * ny as u32 as i64) * nz as u32 as i64
            let gsa: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_A_GRID)
            let gss: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_S_GRID)
            let gle: usize = mem.load_usize(med + layout.PBRT_MEDIUM_LE_GRID)
            let bsa: usize = bake_rgb_voxel_grid(space_sa, gsa, nvox)
            let bss: usize = bake_rgb_voxel_grid(space_ss, gss, nvox)
            let ble: usize = bake_rgb_voxel_grid(space_le, gle, nvox)
            mem.store_usize(bp + layout.MED_BAKED_SIGMA_A_GRID, bsa)
            mem.store_usize(bp + layout.MED_BAKED_SIGMA_S_GRID, bss)
            mem.store_usize(bp + layout.MED_BAKED_LE_GRID, ble)
        }
    } else {
        if kind == 4 {
            let nv_f2: usize = med + layout.PBRT_MEDIUM_BOUNDS
            let nv_ssc: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
            let nv_dg: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
            let nv_em: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_IS_EMISSIVE)
            let nv_sa_ach: bool = poly4_is_const_achrom(sa_p)
            let nv_ss_ach: bool = poly4_is_const_achrom(ss_p)
            let nv_ssc_ok: bool = nv_ssc > 0.0 as f32
            let nv_dg_ok: bool = nv_dg != 0
            let nv_rgb = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE) == 0 && mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE) == 0
            let nv_a0: bool = nv_rgb && nv_sa_ach && nv_ss_ach
            if nv_a0 && (nv_ssc_ok && nv_dg_ok) {
                let nv_data: usize = mem.load_usize(nv_dg + layout.PBRT_NANO_VDB_GRID_BUFFER)
                let nv_gt: i32 = mem.load_i32(nv_dg + layout.PBRT_NANO_VDB_GRID_GRID_TYPE)
                let nv_d_ok: bool = nv_data != 0
                let nv_gt_ok: bool = nv_gt == 1
                let nv_hssc: f32 = nv_ssc * 0.5 as f32
                let nv_sa_sc: f32 = sa_p.w * nv_hssc
                let nv_st_sc: f32 = nv_sa_sc + (ss_p.w * nv_hssc)
                let nv_st_ok: bool = nv_st_sc > 0.0 as f32
                let nv_bnd: rec.Bounds3f = codec.read_bounds3f(nv_f2)
                let nv_b0: rec.Vec3f = nv_bnd.lo
                let nv_b1: rec.Vec3f = nv_bnd.hi
                let nv_dgx: f32 = nv_b1.x - nv_b0.x
                let nv_dgy: f32 = nv_b1.y - nv_b0.y
                let nv_dgz: f32 = nv_b1.z - nv_b0.z
                let nv_gxok: bool = nv_dgx > 0.0 as f32
                let nv_gyok: bool = nv_dgy > 0.0 as f32
                let nv_gzok: bool = nv_dgz > 0.0 as f32
                let nv_ok0: bool = nv_d_ok && nv_gt_ok
                let nv_ok1: bool = nv_st_ok && nv_gxok
                let nv_ok2: bool = nv_gyok && nv_gzok
                if (nv_ok0 && nv_ok1) && nv_ok2 {
                    let nv_fl: i64 = if nv_em == 0 { 3 } else { 1 }
                    mem.store_i64(bp + layout.MED_BAKED_FLAGS, nv_fl)
                }
            }
        }
    }
    mem.store_i64(bp, 5567905677702612273)
}

pub fn medium_free(med: usize) {
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    let p14: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
    let p15: usize = mem.load_usize(med + layout.PBRT_MEDIUM_TEMPERATURE)
    let p16: usize = mem.load_usize(med + layout.PBRT_MEDIUM_EMISSION_SCALE)
    let p17: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_A_GRID)
    let p18: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_S_GRID)
    let p19: usize = mem.load_usize(med + layout.PBRT_MEDIUM_LE_GRID)
    let p20: usize = mem.load_usize(med + layout.PBRT_MEDIUM_MAJORANT_GRID)
    if kind == 4 {
        if p14 != 0 {
            nanovdb.nanovdb_free(p14)
        }
        if p15 != 0 {
            nanovdb.nanovdb_free(p15)
        }
    }
    let bp_f: usize = med_get_baked(med, kind)
    if bp_f != 0 {
        let b5: usize = mem.load_usize(bp_f + layout.MED_BAKED_SIGMA_A_GRID)
        let b6: usize = mem.load_usize(bp_f + layout.MED_BAKED_SIGMA_S_GRID)
        let b7: usize = mem.load_usize(bp_f + layout.MED_BAKED_LE_GRID)
        ffi.lml_free(b5)
        ffi.lml_free(b6)
        ffi.lml_free(b7)
    }
    ffi.lml_free(p14)
    ffi.lml_free(p15)
    ffi.lml_free(p16)
    ffi.lml_free(p17)
    ffi.lml_free(p18)
    if kind == 2 {
        ffi.lml_free(p19)
    }
    ffi.lml_free(p20)
}

// The same data feeds point, shadow, majorant and per-ray cache queries.
fn medium_dense_poly(slot: usize, poly: rec.F32x4, lams: rec.F32x4) -> rec.F32x4 {
    let table = mem.load_usize(slot)
    if table != 0 {
        return spectrum.densely_sampled_eval4(table, lams)
    }
    let nm: rec.F32x4 = spectrum.tabulated_nm(lams)
    let valid: rec.Flagx4 = vec.ogt_f32x4_to_flagx4(nm, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let v: rec.F32x4 = spectrum.rgb_poly4_eval(poly, nm)
    let r: rec.F32x4 = vec.select_f32x4(valid, v, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    return r
}

fn medium_dense_rgb(slot: usize, space: usize, rgb: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let poly: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(space, rgb)
    let r: rec.F32x4 = medium_dense_poly(slot, poly, lams)
    return r
}

// Use the same FP32 FastExp/Planck evaluation as non-volume emission (1x peak + 4-wide SIMD).
pub fn blackbody_spec4(lams: rec.F32x4, temp: f32) -> rec.F32x4 {
    let v: rec.F32x4 = spectrum.blackbody_normalized4(lams, temp)
    return v
}

// Internal NanoVDB point sampler (shared by cached & uncached entrypoints)
// Skips baked/RGB lookup, temperature sampling, and blackbody when density <= 0.
fn sample_nvdb_impl(med: usize, p_w: rec.Vec3f, lams: rec.F32x4, acc_d: usize, acc_t: usize) -> rec.MediumProps {
    let space_sa: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES)
    let space_ss: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 8)
    let space_le: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 16)
    let mi: usize = (med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM) + layout.TRANSFORM_INVERSE
    let sscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
    let g: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_G)
    let dgrid_nv: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
    if dgrid_nv != 0 {
        let pm_nv: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
        var dnv0: f32 = 0.0
        if acc_d != 0 {
            let idx_d: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(dgrid_nv, pm_nv)
            let dnv_c: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc_d, idx_d)
            dnv0 = dnv_c
        } else {
            let dnv_u: f32 = nanovdb.nanovdb_sample_trilinear_world(dgrid_nv, pm_nv)
            dnv0 = dnv_u
        }
        let dnv: f32 = ffi.maxnum_f32(0.0 as f32, dnv0)
        let dnv_sc: f32 = dnv * sscale
        if dnv_sc > 0.0 as f32 {
            let vdnv: rec.F32x4 = splat4(dnv_sc)
            let bp_nv: usize = med_get_baked(med, 4)
            let hb_nv: bool = bp_nv != 0
            var sa_nv: rec.F32x4 = rec.zero_f32x4()
            var ss_nv: rec.F32x4 = rec.zero_f32x4()
            if hb_nv {
                let pn_sa: rec.F32x4 = codec.read_f32x4(bp_nv + layout.MED_BAKED_SIGMA_A)
                let pn_ss: rec.F32x4 = codec.read_f32x4(bp_nv + layout.MED_BAKED_SIGMA_S)
                let sa_nb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pn_sa, lams)
                let ss_nb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pn_ss, lams)
                let sa_nbs: rec.F32x4 = vec.fmul_f32x4(sa_nb, vdnv)
                let ss_nbs: rec.F32x4 = vec.fmul_f32x4(ss_nb, vdnv)
                sa_nv = sa_nbs
                ss_nv = ss_nbs
            } else {
                let sa_rgb: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB)
                let ss_rgb: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB)
                let sa_nv0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb, lams)
                let ss_nv0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb, lams)
                let sa_nds: rec.F32x4 = vec.fmul_f32x4(sa_nv0, vdnv)
                let ss_nds: rec.F32x4 = vec.fmul_f32x4(ss_nv0, vdnv)
                sa_nv = sa_nds
                ss_nv = ss_nds
            }
            let em_nv: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_IS_EMISSIVE)
            var le_nv: rec.F32x4 = rec.zero_f32x4()
            if em_nv != 0 {
                let lscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_LE_SCALE)
                if lscale > 0.0 as f32 {
                    let tgrid_nv: usize = mem.load_usize(med + layout.PBRT_MEDIUM_TEMPERATURE)
                    if tgrid_nv != 0 {
                        var tnv_raw: f32 = 0.0
                        if acc_t != 0 {
                            let idx_t: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(tgrid_nv, pm_nv)
                            let tnv_c: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc_t, idx_t)
                            tnv_raw = tnv_c
                        } else {
                            let tnv_u: f32 = nanovdb.nanovdb_sample_trilinear_world(tgrid_nv, pm_nv)
                            tnv_raw = tnv_u
                        }
                        let toff_nv: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_OFFSET)
                        let tsc_nv: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_SCALE)
                        let tnv: f32 = (tnv_raw - toff_nv) * tsc_nv
                        if tnv > 100.0 as f32 {
                            let bb_nv: rec.F32x4 = blackbody_spec4(lams, tnv)
                            let vlsc_nv: rec.F32x4 = splat4(lscale)
                            let le_nv_bb: rec.F32x4 = vec.fmul_f32x4(bb_nv, vlsc_nv)
                            le_nv = le_nv_bb
                        } else {
                            le_nv = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                        }
                    } else {
                        var ler_nv0: rec.F32x4 = rec.zero_f32x4()
                        if hb_nv {
                            let pn_le: rec.F32x4 = codec.read_f32x4(bp_nv + layout.MED_BAKED_LE)
                            let ler_nb_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                            let ler_nb: rec.F32x4 = spectrum.rgb_poly4_illum_eval_in_space(space_le, pn_le, ler_nb_nm)
                            ler_nv0 = ler_nb
                        } else {
                            let le_rgb: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_LE_RGB)
                            let ler_nd_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                            let ler_nd: rec.F32x4 = materials.illuminant_in_space(space_le, le_rgb, ler_nd_nm)
                            ler_nv0 = ler_nd
                        }
                        let vlsc_nvd: rec.F32x4 = splat4(lscale * dnv)
                        let le_nv_sp: rec.F32x4 = vec.fmul_f32x4(ler_nv0, vlsc_nvd)
                        le_nv = le_nv_sp
                    }
                } else {
                    le_nv = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
            } else {
                le_nv = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let rnv0: rec.MediumProps = rec.MediumProps { sigma_a: sa_nv, sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: 0.0 }
            let rnv1: rec.MediumProps = vec.with_medium_props_1(rnv0, ss_nv)
            let rnv2: rec.MediumProps = vec.with_medium_props_2(rnv1, le_nv)
            let rnv3: rec.MediumProps = vec.with_medium_props_3(rnv2, g)
            return rnv3
        }
    }
    let rz0: rec.MediumProps = rec.MediumProps { sigma_a: rec.zero_f32x4(), sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: g }
    return rz0
}

pub fn medium_nvdb_accs_init(med: usize, acc_d: usize, acc_t: usize) {
    if med == 0 {
        return
    }
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    if kind != 4 {
        return
    }
    if acc_d != 0 {
        let dgrid: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
        nanovdb.nanovdb_accessor_init(acc_d, dgrid)
    }
    if acc_t == 0 {
        return
    }
    let tgrid: usize = mem.load_usize(med + layout.PBRT_MEDIUM_TEMPERATURE)
    if tgrid != 0 {
        nanovdb.nanovdb_accessor_init(acc_t, tgrid)
        return
    }
    mem.store_usize(acc_t, 0)
}

// Procedural CloudMedium density helper (shared by full & sigma_t-only samplers)
fn cloud_eval_density(med: usize, pm_c: rec.Vec3f) -> f32 {
    let cdens: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_CLOUD_DENSITY)
    let cwisp: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_CLOUD_WISPINESS)
    let cfreq: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_CLOUD_FREQUENCY)
    let pp0: rec.Vec3f = linalg_shims.vec3_scale(pm_c, cfreq)
    var pp: rec.Vec3f = rec.zero_vec3f()
    if cwisp > 0.0 as f32 {
        let vomega0: f32 = 0.05 as f32 * cwisp
        var wi: i32 = 0
        var wpp: rec.Vec3f = pp0
        var vom: f32 = vomega0
        var vlam: f32 = 10.0 as f32
        loop {
            let wq: rec.Vec3f = linalg_shims.vec3_scale(wpp, vlam)
            let wqx: f32 = wq.x
            let wqy: f32 = wq.y
            let wqz: f32 = wq.z
            // v4 DNoise uses a forward difference with the original Float(.01f) increment.
            let delta: f32 = 0.01 as f32
            let n: f32 = linalg_shims.perlin_noise3(wqx, wqy, wqz)
            let nx: f32 = linalg_shims.perlin_noise3(wqx + delta, wqy, wqz)
            let ny: f32 = linalg_shims.perlin_noise3(wqx, wqy + delta, wqz)
            let nz: f32 = linalg_shims.perlin_noise3(wqx, wqy, wqz + delta)
            let dx: f32 = (nx - n) / delta
            let dy: f32 = (ny - n) / delta
            let dz: f32 = (nz - n) / delta
            let dvec: rec.Vec3f = linalg_shims.vec3_make(vom * dx, vom * dy, vom * dz)
            let wpp1: rec.Vec3f = linalg_shims.vec3_add(wpp, dvec)
            let vom1: f32 = vom * 0.5 as f32
            let vlam1: f32 = vlam * 1.99 as f32
            let wi1: i32 = wi + 1
            if !(wi1 < 2) {
                pp = wpp1
                break
            }
            wi = wi1
            wpp = wpp1
            vom = vom1
            vlam = vlam1
        }
    } else {
        pp = pp0
    }
    var fi: i32 = 0
    var d_acc: f32 = 0.0 as f32
    var om: f32 = 0.5 as f32
    var lam: f32 = 1.0 as f32
    var d_acc1: f32 = 0.0
    loop {
        let lp: rec.Vec3f = linalg_shims.vec3_scale(pp, lam)
        let nv: f32 = linalg_shims.perlin_noise3(lp.x, lp.y, lp.z)
        d_acc1 = d_acc + (om * nv)
        let om1: f32 = om * 0.5 as f32
        let lam1: f32 = lam * 1.99 as f32
        let fi1: i32 = fi + 1
        if !(fi1 < 5) {
            break
        }
        fi = fi1
        d_acc = d_acc1
        om = om1
        lam = lam1
    }
    let py_c: f32 = pm_c.y
    let dc0: f32 = float_bits.clampf((((1.0 as f32 - py_c) * 4.5 as f32) * cdens) * d_acc1, 0.0 as f32, 1.0 as f32)
    let alt1: f32 = ffi.maxnum_f32(0.0 as f32, 0.5 as f32 - py_c)
    let dc: f32 = float_bits.clampf(dc0 + (2.0 as f32 * alt1), 0.0 as f32, 1.0 as f32)
    return dc
}

// Fast sigma_t = sigma_a + sigma_s only point sampler (for ratio-tracking shadow rays).
// Identical to (sa + ss) from medium_sample_point_cached for all medium kinds,
// while completely bypassing temperature grid lookups, blackbody_spec4, and Le evaluation.
fn medium_sample_sigma_t_cached(med: usize, p_w: rec.Vec3f, lams: rec.F32x4, acc_d: usize) -> rec.F32x4 {
    let space_sa: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES)
    let space_ss: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 8)
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    if kind == 4 {
        let mi_nv: usize = (med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM) + layout.TRANSFORM_INVERSE
        let sscale_nv: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
        let dgrid_nv: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
        if dgrid_nv == 0 {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let pm_nv: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi_nv, p_w)
        var dnv0: f32 = 0.0
        if acc_d != 0 {
            let idx_d: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(dgrid_nv, pm_nv)
            let dnv_c: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc_d, idx_d)
            dnv0 = dnv_c
        } else {
            let dnv_u: f32 = nanovdb.nanovdb_sample_trilinear_world(dgrid_nv, pm_nv)
            dnv0 = dnv_u
        }
        let dnv: f32 = ffi.maxnum_f32(0.0 as f32, dnv0)
        let dnv_sc: f32 = dnv * sscale_nv
        if !(dnv_sc > 0.0 as f32) {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let vdnv: rec.F32x4 = splat4(dnv_sc)
        let bp_nv: usize = med_get_baked(med, 4)
        if bp_nv != 0 {
            let pn_sa: rec.F32x4 = codec.read_f32x4(bp_nv + layout.MED_BAKED_SIGMA_A)
            let pn_ss: rec.F32x4 = codec.read_f32x4(bp_nv + layout.MED_BAKED_SIGMA_S)
            let sa_nb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pn_sa, lams)
            let ss_nb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pn_ss, lams)
            let sa_nbs: rec.F32x4 = vec.fmul_f32x4(sa_nb, vdnv)
            return vec.fadd_f32x4(sa_nbs, vec.fmul_f32x4(ss_nb, vdnv))
        }
        let sa_rgb_nv: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB)
        let ss_rgb_nv: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB)
        let sa_nv0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_nv, lams)
        let ss_nv0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_nv, lams)
        let sa_nds: rec.F32x4 = vec.fmul_f32x4(sa_nv0, vdnv)
        return vec.fadd_f32x4(sa_nds, vec.fmul_f32x4(ss_nv0, vdnv))
    }
    let mi: usize = (med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM) + layout.TRANSFORM_INVERSE
    let f2: usize = med + layout.PBRT_MEDIUM_BOUNDS
    let sscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
    match kind {
        1 => {
            let bnd_u: rec.Bounds3f = codec.read_bounds3f(f2)
            let pm_u: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
            let po_u: rec.Vec3f = bounds_offset(bnd_u, pm_u)
            let nx_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NX)
            let ny_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NY)
            let nz_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NZ)
            let dptr_u: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
            let dens: f32 = grid_f32_lookup(dptr_u, nx_u, ny_u, nz_u, po_u)
            let positive = dens > 0.0 as f32 && sscale > 0.0 as f32
            if !positive {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let vd_u = splat4(dens)
            let vs_u = splat4(sscale)
            let bp_u: usize = med_get_baked(med, 1)
            if bp_u != 0 {
                let pu_sa: rec.F32x4 = codec.read_f32x4(bp_u + layout.MED_BAKED_SIGMA_A)
                let pu_ss: rec.F32x4 = codec.read_f32x4(bp_u + layout.MED_BAKED_SIGMA_S)
                let sa_ub: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pu_sa, lams)
                let ss_ub: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pu_ss, lams)
                let sa_ubs: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(sa_ub, vs_u), vd_u)
                return vec.fadd_f32x4(sa_ubs, vec.fmul_f32x4(vec.fmul_f32x4(ss_ub, vs_u), vd_u))
            }
            let sa_rgb_u: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB)
            let ss_rgb_u: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB)
            let sa_u0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_u, lams)
            let ss_u0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_u, lams)
            let sa_uds: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(sa_u0, vs_u), vd_u)
            return vec.fadd_f32x4(sa_uds, vec.fmul_f32x4(vec.fmul_f32x4(ss_u0, vs_u), vd_u))
        }
        2 => {
            let bnd_r: rec.Bounds3f = codec.read_bounds3f(f2)
            let pm_r: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
            let po_r: rec.Vec3f = bounds_offset(bnd_r, pm_r)
            let nx_r: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NX)
            let ny_r: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NY)
            let nz_r: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NZ)
            let sa_gp: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_A_GRID)
            let ss_gp: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_S_GRID)
            let vs_r: rec.F32x4 = splat4(sscale)
            let one4_r: rec.F32x4 = splat4(1.0 as f32)
            let bp_r: usize = med_get_baked(med, 2)
            let hb_r: bool = bp_r != 0
            var sa_r0: rec.F32x4 = rec.zero_f32x4()
            if sa_gp != 0 {
                var visit_rg_sa_dyn: bool = false
                if hb_r {
                    let bsa_p: usize = mem.load_usize(bp_r + layout.MED_BAKED_SIGMA_A_GRID)
                    if bsa_p != 0 {
                        let sa_gvb: rec.F32x4 = grid_poly4_lookup_spec4(space_sa, bsa_p, nx_r, ny_r, nz_r, po_r, lams, 0)
                        sa_r0 = sa_gvb
                    } else {
                        visit_rg_sa_dyn = true
                    }
                } else {
                    visit_rg_sa_dyn = true
                }
                if visit_rg_sa_dyn {
                    let sa_gv: rec.F32x4 = grid_rgb_lookup_spec4(space_sa, sa_gp, nx_r, ny_r, nz_r, po_r, lams, 0)
                    sa_r0 = sa_gv
                }
            } else {
                sa_r0 = one4_r
            }
            let sa_r: rec.F32x4 = vec.fmul_f32x4(sa_r0, vs_r)
            var ss_r0: rec.F32x4 = rec.zero_f32x4()
            if ss_gp == 0 {
                ss_r0 = one4_r
                return vec.fadd_f32x4(sa_r, vec.fmul_f32x4(ss_r0, vs_r))
            }
            if hb_r {
                let bss_p: usize = mem.load_usize(bp_r + layout.MED_BAKED_SIGMA_S_GRID)
                if bss_p != 0 {
                    let ss_gvb: rec.F32x4 = grid_poly4_lookup_spec4(space_ss, bss_p, nx_r, ny_r, nz_r, po_r, lams, 0)
                    ss_r0 = ss_gvb
                    return vec.fadd_f32x4(sa_r, vec.fmul_f32x4(ss_r0, vs_r))
                }
            }
            let ss_gv: rec.F32x4 = grid_rgb_lookup_spec4(space_ss, ss_gp, nx_r, ny_r, nz_r, po_r, lams, 0)
            ss_r0 = ss_gv
            return vec.fadd_f32x4(sa_r, vec.fmul_f32x4(ss_r0, vs_r))
        }
        3 => {
            let pm_c: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
            let dc: f32 = cloud_eval_density(med, pm_c)
            let dc_sc: f32 = dc * sscale
            if !(dc_sc > 0.0 as f32) {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let vdc: rec.F32x4 = splat4(dc_sc)
            let bp_c: usize = med_get_baked(med, 3)
            if bp_c != 0 {
                let pc_sa: rec.F32x4 = codec.read_f32x4(bp_c + layout.MED_BAKED_SIGMA_A)
                let pc_ss: rec.F32x4 = codec.read_f32x4(bp_c + layout.MED_BAKED_SIGMA_S)
                let sa_cb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pc_sa, lams)
                let ss_cb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pc_ss, lams)
                let sa_cbs: rec.F32x4 = vec.fmul_f32x4(sa_cb, vdc)
                return vec.fadd_f32x4(sa_cbs, vec.fmul_f32x4(ss_cb, vdc))
            }
            let sa_rgb_c: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB)
            let ss_rgb_c: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB)
            let sa_c0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_c, lams)
            let ss_c0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_c, lams)
            let sa_cds: rec.F32x4 = vec.fmul_f32x4(sa_c0, vdc)
            return vec.fadd_f32x4(sa_cds, vec.fmul_f32x4(ss_c0, vdc))
        }
        _ => {
            let vs_h: rec.F32x4 = splat4(sscale)
            let bp_h: usize = med_get_baked(med, 0)
            if bp_h != 0 {
                let ph_sa: rec.F32x4 = codec.read_f32x4(bp_h + layout.MED_BAKED_SIGMA_A)
                let ph_ss: rec.F32x4 = codec.read_f32x4(bp_h + layout.MED_BAKED_SIGMA_S)
                let sa_hb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, ph_sa, lams)
                let ss_hb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, ph_ss, lams)
                let sa_hbs: rec.F32x4 = vec.fmul_f32x4(sa_hb, vs_h)
                return vec.fadd_f32x4(sa_hbs, vec.fmul_f32x4(ss_hb, vs_h))
            }
            let sa_rgb_h: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB)
            let ss_rgb_h: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB)
            let sa_hd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_h, lams)
            let ss_hd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_h, lams)
            let sa_hds: rec.F32x4 = vec.fmul_f32x4(sa_hd, vs_h)
            return vec.fadd_f32x4(sa_hds, vec.fmul_f32x4(ss_hd, vs_h))
        }
    }
}

fn medium_sample_point_cached(med: usize, p_w: rec.Vec3f, lams: rec.F32x4, acc_d: usize, acc_t: usize) -> rec.MediumProps {
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    if kind == 4 {
        let rnv: rec.MediumProps = sample_nvdb_impl(med, p_w, lams, acc_d, acc_t)
        return rnv
    }
    let rfb: rec.MediumProps = medium_sample_point(med, p_w, lams)
    return rfb
}

pub fn medium_sample_point(med: usize, p_w: rec.Vec3f, lams: rec.F32x4) -> rec.MediumProps {
    let space_sa: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES)
    let space_ss: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 8)
    let space_le: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 16)
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    if kind == 4 {
        let rnv: rec.MediumProps = sample_nvdb_impl(med, p_w, lams, 0, 0)
        return rnv
    }
    let mi: usize = (med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM) + layout.TRANSFORM_INVERSE
    let f2: usize = med + layout.PBRT_MEDIUM_BOUNDS
    let sa_rgb: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB)
    let ss_rgb: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB)
    let le_rgb: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_LE_RGB)
    let sscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
    let lscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_LE_SCALE)
    let g: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_G)
    match kind {
        1 => {
            let bnd_u: rec.Bounds3f = codec.read_bounds3f(f2)
            let pm_u: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
            let po_u: rec.Vec3f = bounds_offset(bnd_u, pm_u)
            let nx_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NX)
            let ny_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NY)
            let nz_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NZ)
            let dptr_u: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
            let tptr_u: usize = mem.load_usize(med + layout.PBRT_MEDIUM_TEMPERATURE)
            let lptr_u: usize = mem.load_usize(med + layout.PBRT_MEDIUM_EMISSION_SCALE)
            let dens: f32 = grid_f32_lookup(dptr_u, nx_u, ny_u, nz_u, po_u)
            let positive = dens > 0.0 as f32 && sscale > 0.0 as f32
            let bp_u: usize = med_get_baked(med, 1)
            let hb_u: bool = bp_u != 0
            var sa_u: rec.F32x4 = rec.zero_f32x4()
            var ss_u: rec.F32x4 = rec.zero_f32x4()
            if positive {
                let vd_u = splat4(dens)
                let vs_u = splat4(sscale)
                if hb_u {
                    let pu_sa: rec.F32x4 = codec.read_f32x4(bp_u + layout.MED_BAKED_SIGMA_A)
                    let pu_ss: rec.F32x4 = codec.read_f32x4(bp_u + layout.MED_BAKED_SIGMA_S)
                    let sa_ub: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pu_sa, lams)
                    let ss_ub: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pu_ss, lams)
                    let sa_ubs: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(sa_ub, vs_u), vd_u)
                    let ss_ubs: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(ss_ub, vs_u), vd_u)
                    sa_u = sa_ubs
                    ss_u = ss_ubs
                } else {
                    let sa_u0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb, lams)
                    let ss_u0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb, lams)
                    let sa_uds: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(sa_u0, vs_u), vd_u)
                    let ss_uds: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(ss_u0, vs_u), vd_u)
                    sa_u = sa_uds
                    ss_u = ss_uds
                }
            } else {
                sa_u = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                ss_u = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let em_u: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_IS_EMISSIVE)
            var le_u: rec.F32x4 = rec.zero_f32x4()
            if em_u != 0 {
                var lsc_v: f32 = 0.0
                if lptr_u != 0 {
                    let lsc_gv: f32 = grid_f32_lookup(lptr_u, nx_u, ny_u, nz_u, po_u)
                    lsc_v = lsc_gv
                } else {
                    // LeNorm is a one-cell grid with a zero border.
                    lsc_v = grid_f32_lookup(med + layout.PBRT_MEDIUM_LE_SCALE, 1, 1, 1, po_u)
                }
                if lsc_v > 0.0 as f32 {
                    if tptr_u != 0 {
                        let t_raw: f32 = grid_f32_lookup(tptr_u, nx_u, ny_u, nz_u, po_u)
                        let toff: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_OFFSET)
                        let tsc: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_SCALE)
                        let temp: f32 = (t_raw - toff) * tsc
                        if temp > 100.0 as f32 {
                            let bb: rec.F32x4 = blackbody_spec4(lams, temp)
                            let vlsc_b: rec.F32x4 = splat4(lsc_v)
                            let le_bb: rec.F32x4 = vec.fmul_f32x4(bb, vlsc_b)
                            le_u = le_bb
                        } else {
                            le_u = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                        }
                    } else {
                        var les0: rec.F32x4 = rec.zero_f32x4()
                        let dense = mem.load_usize(med + layout.PBRT_MEDIUM_LE_GRID)
                        if dense != 0 {
                            les0 = spectrum.densely_sampled_eval4(dense, lams)
                        } else if hb_u {
                            let pu_le: rec.F32x4 = codec.read_f32x4(bp_u + layout.MED_BAKED_LE)
                            let les_b_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                            let les_b: rec.F32x4 = spectrum.rgb_poly4_illum_eval_in_space(space_le, pu_le, les_b_nm)
                            les0 = les_b
                        } else {
                            let les_d_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                            let les_d: rec.F32x4 = materials.illuminant_in_space(space_le, le_rgb, les_d_nm)
                            les0 = les_d
                        }
                        let vlsc_s: rec.F32x4 = splat4(lsc_v)
                        let le_sp: rec.F32x4 = vec.fmul_f32x4(les0, vlsc_s)
                        le_u = le_sp
                    }
                } else {
                    le_u = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
            } else {
                le_u = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let ru0: rec.MediumProps = rec.MediumProps { sigma_a: sa_u, sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: 0.0 }
            let ru1: rec.MediumProps = vec.with_medium_props_1(ru0, ss_u)
            let ru2: rec.MediumProps = vec.with_medium_props_2(ru1, le_u)
            let ru3: rec.MediumProps = vec.with_medium_props_3(ru2, g)
            return ru3
        }
        2 => {
            let bnd_r: rec.Bounds3f = codec.read_bounds3f(f2)
            let pm_r: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
            let po_r: rec.Vec3f = bounds_offset(bnd_r, pm_r)
            let nx_r: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NX)
            let ny_r: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NY)
            let nz_r: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_NZ)
            let sa_gp: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_A_GRID)
            let ss_gp: usize = mem.load_usize(med + layout.PBRT_MEDIUM_SIGMA_S_GRID)
            let le_gp: usize = mem.load_usize(med + layout.PBRT_MEDIUM_LE_GRID)
            let vs_r: rec.F32x4 = splat4(sscale)
            let one4_r: rec.F32x4 = splat4(1.0 as f32)
            let bp_r: usize = med_get_baked(med, 2)
            let hb_r: bool = bp_r != 0
            var sa_r0: rec.F32x4 = rec.zero_f32x4()
            if sa_gp != 0 {
                var visit_rg_sa_dyn: bool = false
                if hb_r {
                    let bsa_p: usize = mem.load_usize(bp_r + layout.MED_BAKED_SIGMA_A_GRID)
                    if bsa_p != 0 {
                        let sa_gvb: rec.F32x4 = grid_poly4_lookup_spec4(space_sa, bsa_p, nx_r, ny_r, nz_r, po_r, lams, 0)
                        sa_r0 = sa_gvb
                    } else {
                        visit_rg_sa_dyn = true
                    }
                } else {
                    visit_rg_sa_dyn = true
                }
                if visit_rg_sa_dyn {
                    let sa_gv: rec.F32x4 = grid_rgb_lookup_spec4(space_sa, sa_gp, nx_r, ny_r, nz_r, po_r, lams, 0)
                    sa_r0 = sa_gv
                }
            } else {
                sa_r0 = one4_r
            }
            let sa_r: rec.F32x4 = vec.fmul_f32x4(sa_r0, vs_r)
            var ss_r0: rec.F32x4 = rec.zero_f32x4()
            if ss_gp != 0 {
                var visit_rg_ss_dyn: bool = false
                if hb_r {
                    let bss_p: usize = mem.load_usize(bp_r + layout.MED_BAKED_SIGMA_S_GRID)
                    if bss_p != 0 {
                        let ss_gvb: rec.F32x4 = grid_poly4_lookup_spec4(space_ss, bss_p, nx_r, ny_r, nz_r, po_r, lams, 0)
                        ss_r0 = ss_gvb
                    } else {
                        visit_rg_ss_dyn = true
                    }
                } else {
                    visit_rg_ss_dyn = true
                }
                if visit_rg_ss_dyn {
                    let ss_gv: rec.F32x4 = grid_rgb_lookup_spec4(space_ss, ss_gp, nx_r, ny_r, nz_r, po_r, lams, 0)
                    ss_r0 = ss_gv
                }
            } else {
                ss_r0 = one4_r
            }
            let ss_r: rec.F32x4 = vec.fmul_f32x4(ss_r0, vs_r)
            let has_leg: bool = le_gp != 0
            var le_r: rec.F32x4 = rec.zero_f32x4()
            if has_leg && (lscale > 0.0 as f32) {
                var visit_rg_le_dyn: bool = false
                var le_gv_sel: rec.F32x4 = rec.zero_f32x4()
                if hb_r {
                    let ble_p: usize = mem.load_usize(bp_r + layout.MED_BAKED_LE_GRID)
                    if ble_p != 0 {
                        let le_gvb: rec.F32x4 = grid_poly4_lookup_spec4(space_le, ble_p, nx_r, ny_r, nz_r, po_r, lams, 1)
                        le_gv_sel = le_gvb
                    } else {
                        visit_rg_le_dyn = true
                    }
                } else {
                    visit_rg_le_dyn = true
                }
                if visit_rg_le_dyn {
                    let le_gv: rec.F32x4 = grid_rgb_lookup_spec4(space_le, le_gp, nx_r, ny_r, nz_r, po_r, lams, 1)
                    le_gv_sel = le_gv
                }
                let vl_r: rec.F32x4 = splat4(lscale)
                let le_rv: rec.F32x4 = vec.fmul_f32x4(le_gv_sel, vl_r)
                le_r = le_rv
            } else {
                le_r = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let rr0: rec.MediumProps = rec.MediumProps { sigma_a: sa_r, sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: 0.0 }
            let rr1: rec.MediumProps = vec.with_medium_props_1(rr0, ss_r)
            let rr2: rec.MediumProps = vec.with_medium_props_2(rr1, le_r)
            let rr3: rec.MediumProps = vec.with_medium_props_3(rr2, g)
            return rr3
        }
        3 => {
            let pm_c: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(mi, p_w)
            let dc: f32 = cloud_eval_density(med, pm_c)
            let dc_sc: f32 = dc * sscale
            var sa_c: rec.F32x4 = rec.zero_f32x4()
            var ss_c: rec.F32x4 = rec.zero_f32x4()
            if dc_sc > 0.0 as f32 {
                let vdc: rec.F32x4 = splat4(dc_sc)
                let bp_c: usize = med_get_baked(med, 3)
                if bp_c != 0 {
                    let pc_sa: rec.F32x4 = codec.read_f32x4(bp_c + layout.MED_BAKED_SIGMA_A)
                    let pc_ss: rec.F32x4 = codec.read_f32x4(bp_c + layout.MED_BAKED_SIGMA_S)
                    let sa_cb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pc_sa, lams)
                    let ss_cb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pc_ss, lams)
                    let sa_cbs: rec.F32x4 = vec.fmul_f32x4(sa_cb, vdc)
                    let ss_cbs: rec.F32x4 = vec.fmul_f32x4(ss_cb, vdc)
                    sa_c = sa_cbs
                    ss_c = ss_cbs
                } else {
                    let sa_c0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb, lams)
                    let ss_c0: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb, lams)
                    let sa_cds: rec.F32x4 = vec.fmul_f32x4(sa_c0, vdc)
                    let ss_cds: rec.F32x4 = vec.fmul_f32x4(ss_c0, vdc)
                    sa_c = sa_cds
                    ss_c = ss_cds
                }
            } else {
                sa_c = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                ss_c = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let rc0: rec.MediumProps = rec.MediumProps { sigma_a: sa_c, sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: 0.0 }
            let rc1: rec.MediumProps = vec.with_medium_props_1(rc0, ss_c)
            let rc2: rec.MediumProps = vec.with_medium_props_2(rc1, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
            let rc3: rec.MediumProps = vec.with_medium_props_3(rc2, g)
            return rc3
        }
        _ => {
            let vs_h: rec.F32x4 = splat4(sscale)
            let bp_h: usize = med_get_baked(med, 0)
            let hb_h: bool = bp_h != 0
            var sa_h0: rec.F32x4 = rec.zero_f32x4()
            var ss_h0: rec.F32x4 = rec.zero_f32x4()
            if hb_h {
                let ph_sa: rec.F32x4 = codec.read_f32x4(bp_h + layout.MED_BAKED_SIGMA_A)
                let ph_ss: rec.F32x4 = codec.read_f32x4(bp_h + layout.MED_BAKED_SIGMA_S)
                let sa_hb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, ph_sa, lams)
                let ss_hb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, ph_ss, lams)
                sa_h0 = sa_hb
                ss_h0 = ss_hb
            } else {
                let sa_hd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb, lams)
                let ss_hd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb, lams)
                sa_h0 = sa_hd
                ss_h0 = ss_hd
            }
            let sa_h: rec.F32x4 = vec.fmul_f32x4(sa_h0, vs_h)
            let ss_h: rec.F32x4 = vec.fmul_f32x4(ss_h0, vs_h)
            let em_h: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_IS_EMISSIVE)
            var le_h: rec.F32x4 = rec.zero_f32x4()
            if em_h != 0 {
                var le_h0: rec.F32x4 = rec.zero_f32x4()
                let dense = mem.load_usize(med + layout.PBRT_MEDIUM_LE_GRID)
                if dense != 0 {
                    le_h0 = spectrum.densely_sampled_eval4(dense, lams)
                } else if hb_h {
                    let ph_le: rec.F32x4 = codec.read_f32x4(bp_h + layout.MED_BAKED_LE)
                    let le_hb0_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                    let le_hb0: rec.F32x4 = spectrum.rgb_poly4_illum_eval_in_space(space_le, ph_le, le_hb0_nm)
                    le_h0 = le_hb0
                } else {
                    let le_hd0_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                    let le_hd0: rec.F32x4 = materials.illuminant_in_space(space_le, le_rgb, le_hd0_nm)
                    le_h0 = le_hd0
                }
                let vl_h: rec.F32x4 = splat4(lscale)
                let le_hv: rec.F32x4 = vec.fmul_f32x4(le_h0, vl_h)
                le_h = le_hv
            } else {
                le_h = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let rh0: rec.MediumProps = rec.MediumProps { sigma_a: sa_h, sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: 0.0 }
            let rh1: rec.MediumProps = vec.with_medium_props_1(rh0, ss_h)
            let rh2: rec.MediumProps = vec.with_medium_props_2(rh1, le_h)
            let rh3: rec.MediumProps = vec.with_medium_props_3(rh2, g)
            return rh3
        }
    }
}

// Cache spectra and transform the sampled world point at each event.
pub fn medium_sample_sigma_t_ray(med: usize, ro: rec.Vec3f, rd_unit: rec.Vec3f, t: f32, lams: rec.F32x4, acc_d: usize, cache: usize) -> rec.F32x4 {
    if cache != 0 {
        let mode: i32 = mem.load_i32(cache + layout.MED_RAY_CACHE_MODE)
        if mode == 1 {
            let npx: f32 = ro.x + (t * rd_unit.x)
            let npy: f32 = ro.y + (t * rd_unit.y)
            let npz: f32 = ro.z + (t * rd_unit.z)
            let np0: rec.Vec3f = rec.Vec3f { x: npx, y: 0.0, z: 0.0 }
            let np1: rec.Vec3f = vec.with_vec3f_1(np0, npy)
            let npt: rec.Vec3f = vec.with_vec3f_2(np1, npz)
            let pm_st: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM + layout.TRANSFORM_INVERSE, npt)
            let dg_st: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
            let idx_d: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(dg_st, pm_st)
            let dnv0: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc_d, idx_d)
            if !(dnv0 > 0.0 as f32) {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let st_u: rec.F32x4 = codec.read_f32x4(cache + layout.MED_RAY_CACHE_SIGMA_T)
            let vd: rec.F32x4 = splat4(dnv0)
            return vec.fmul_f32x4(st_u, vd)
        }
    }
    let pt: rec.Vec3f = ray_interaction.ray_at(ro, rd_unit, t)
    let fb: rec.F32x4 = medium_sample_sigma_t_cached(med, pt, lams, acc_d)
    return fb
}

// Cache spectra and transform the sampled world point at each event.
pub fn medium_sample_point_ray(med: usize, ro: rec.Vec3f, rd_unit: rec.Vec3f, t: f32, lams: rec.F32x4, acc_d: usize, acc_t: usize, cache: usize) -> rec.MediumProps {
    if cache != 0 {
        let mode: i32 = mem.load_i32(cache + layout.MED_RAY_CACHE_MODE)
        if mode == 1 {
            let g: f32 = mem.load_f32(cache + layout.MED_RAY_CACHE_G)
            let ix: f32 = ro.x + (t * rd_unit.x)
            let iy: f32 = ro.y + (t * rd_unit.y)
            let iz: f32 = ro.z + (t * rd_unit.z)
            let p0: rec.Vec3f = rec.Vec3f { x: ix, y: 0.0, z: 0.0 }
            let p1: rec.Vec3f = vec.with_vec3f_1(p0, iy)
            let pt_nv: rec.Vec3f = vec.with_vec3f_2(p1, iz)
            let pm_nv: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM + layout.TRANSFORM_INVERSE, pt_nv)
            let dg_nv: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
            let idx_d: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(dg_nv, pm_nv)
            let dnv0: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc_d, idx_d)
            let sa_u: rec.F32x4 = codec.read_f32x4(cache + layout.MED_RAY_CACHE_SIGMA_A)
            let ss_u: rec.F32x4 = codec.read_f32x4(cache + layout.MED_RAY_CACHE_SIGMA_S)
            let em_m: i32 = mem.load_i32(cache + layout.MED_RAY_CACHE_EMISSION_MODE)
            let vd: rec.F32x4 = splat4(dnv0)
            let sa: rec.F32x4 = vec.fmul_f32x4(sa_u, vd)
            let ss: rec.F32x4 = vec.fmul_f32x4(ss_u, vd)
            var le: rec.F32x4 = rec.zero_f32x4()
            match em_m {
                1 => {
                    let tg_nv: usize = mem.load_usize(med + layout.PBRT_MEDIUM_TEMPERATURE)
                    let idx_t: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(tg_nv, pm_nv)
                    let tnv_raw: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc_t, idx_t)
                    let toff: f32 = mem.load_f32(cache + layout.MED_RAY_CACHE_TEMPERATURE_OFFSET)
                    let tsc: f32 = mem.load_f32(cache + layout.MED_RAY_CACHE_TEMPERATURE_SCALE)
                    let tnv: f32 = (tnv_raw - toff) * tsc
                    if tnv > 100.0 as f32 {
                        let bb: rec.F32x4 = blackbody_spec4(lams, tnv)
                        let lsc: f32 = mem.load_f32(cache + layout.MED_RAY_CACHE_LE_SCALE)
                        let vlsc: rec.F32x4 = splat4(lsc)
                        let le_bb: rec.F32x4 = vec.fmul_f32x4(bb, vlsc)
                        le = le_bb
                    } else {
                        le = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                    }
                }
                2 => {
                    let leu: rec.F32x4 = codec.read_f32x4(cache + layout.MED_RAY_CACHE_LE)
                    let le_rgb: rec.F32x4 = vec.fmul_f32x4(leu, vd)
                    le = le_rgb
                }
                _ => {
                    le = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
            }
            let r0: rec.MediumProps = rec.MediumProps { sigma_a: sa, sigma_s: rec.zero_f32x4(), le: rec.zero_f32x4(), phase_g: 0.0 }
            let r1: rec.MediumProps = vec.with_medium_props_1(r0, ss)
            let r2: rec.MediumProps = vec.with_medium_props_2(r1, le)
            let r3: rec.MediumProps = vec.with_medium_props_3(r2, g)
            return r3
        }
    }
    let pt: rec.Vec3f = ray_interaction.ray_at(ro, rd_unit, t)
    let fb: rec.MediumProps = medium_sample_point_cached(med, pt, lams, acc_d, acc_t)
    return fb
}

fn medium_iter_init_impl(med: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, lams: rec.F32x4, iter: usize, cache: usize, need_em: i32) {
    let t0_a: usize = mem.stack(4, 4)
    let t1_a: usize = mem.stack(4, 4)
    let ro_m_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd_m_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let tmax_m_a: usize = mem.stack(4, 4)
    let has_cache: bool = cache != 0
    if has_cache {
        mem.store_i32(cache + layout.MED_RAY_CACHE_MODE, 0)
    }
    let space_sa: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES)
    let space_ss: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 8)
    let space_le: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 16)
    let mi: usize = (med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM) + layout.TRANSFORM_INVERSE
    let f2: usize = med + layout.PBRT_MEDIUM_BOUNDS
    let f3: usize = med + layout.PBRT_MEDIUM_SIGMA_A_RGB
    let f4: usize = med + layout.PBRT_MEDIUM_SIGMA_S_RGB
    let f20: usize = med + layout.PBRT_MEDIUM_MAJORANT_GRID
    let kind: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_KIND)
    let sscale: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
    let i0: usize = iter + layout.MAJORANT_ITER_IS_DDA
    let i1: usize = iter + layout.MAJORANT_ITER_CALLED
    let i2: usize = iter + layout.MAJORANT_ITER_T_MIN
    let i3: usize = iter + layout.MAJORANT_ITER_T_MAX
    let i4: usize = iter + layout.MAJORANT_ITER_SIGMA_T
    let i5: usize = iter + layout.MAJORANT_ITER_GRID_PTR
    if kind == 0 {
        let bp_ih: usize = med_get_baked(med, 0)
        var sa_h: rec.F32x4 = rec.zero_f32x4()
        var ss_h: rec.F32x4 = rec.zero_f32x4()
        if bp_ih != 0 {
            let pih_sa: rec.F32x4 = codec.read_f32x4(bp_ih + layout.MED_BAKED_SIGMA_A)
            let pih_ss: rec.F32x4 = codec.read_f32x4(bp_ih + layout.MED_BAKED_SIGMA_S)
            let sa_ihb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pih_sa, lams)
            let ss_ihb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pih_ss, lams)
            sa_h = sa_ihb
            ss_h = ss_ihb
        } else {
            let sa_rgb_h: rec.Vec3f = codec.read_vec3f(f3)
            let ss_rgb_h: rec.Vec3f = codec.read_vec3f(f4)
            let sa_ihd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_h, lams)
            let ss_ihd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_h, lams)
            sa_h = sa_ihd
            ss_h = ss_ihd
        }
        // A homogeneous majorant must match the point sampler even when
        // summing the unscaled coefficients first would round it down.
        let vs_h: rec.F32x4 = splat4(sscale)
        let sa_hs: rec.F32x4 = vec.fmul_f32x4(sa_h, vs_h)
        let ss_hs: rec.F32x4 = vec.fmul_f32x4(ss_h, vs_h)
        let st_h: rec.F32x4 = vec.fadd_f32x4(sa_hs, ss_hs)
        mem.store_i32(i0, 0)
        // Only a clipped cloud may return a zero-width segment.
        mem.store_i32(i1, if tmax > 0.0 { 0 } else { 1 })
        mem.store_f32(i2, 0.0 as f32)
        mem.store_f32(i3, tmax)
        codec.write_f32x4(i4, st_h)
        mem.store_usize(i5, 0)
        return
    }
    let bnd: rec.Bounds3f = codec.read_bounds3f(f2)
    linalg_shims.mat4_apply_ray_tmax(mi, ro, rd, tmax, ro_m_a, rd_m_a, tmax_m_a)
    let ro_m: rec.Vec3f = codec.read_vec3f(ro_m_a)
    let rd_m: rec.Vec3f = codec.read_vec3f(rd_m_a)
    let tmax_m: f32 = mem.load_f32(tmax_m_a)
    let hit: i32 = bounds_intersect_t(bnd, ro_m, rd_m, tmax_m, kind == 3, t0_a, t1_a)
    if hit != 0 {
        let t0: f32 = mem.load_f32(t0_a)
        let t1: f32 = mem.load_f32(t1_a)
        if kind == 3 {
            let bp_ic: usize = med_get_baked(med, 3)
            var sa_c: rec.F32x4 = rec.zero_f32x4()
            var ss_c: rec.F32x4 = rec.zero_f32x4()
            if bp_ic != 0 {
                let pic_sa: rec.F32x4 = codec.read_f32x4(bp_ic + layout.MED_BAKED_SIGMA_A)
                let pic_ss: rec.F32x4 = codec.read_f32x4(bp_ic + layout.MED_BAKED_SIGMA_S)
                let sa_icb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, pic_sa, lams)
                let ss_icb: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, pic_ss, lams)
                sa_c = sa_icb
                ss_c = ss_icb
            } else {
                let sa_rgb_c: rec.Vec3f = codec.read_vec3f(f3)
                let ss_rgb_c: rec.Vec3f = codec.read_vec3f(f4)
                let sa_icd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_c, lams)
                let ss_icd: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_c, lams)
                sa_c = sa_icd
                ss_c = ss_icd
            }
            let st_c0: rec.F32x4 = vec.fadd_f32x4(sa_c, ss_c)
            let vs_c: rec.F32x4 = splat4(sscale)
            let st_c: rec.F32x4 = vec.fmul_f32x4(st_c0, vs_c)
            mem.store_i32(i0, 0)
            mem.store_i32(i1, 0)
            mem.store_f32(i2, t0)
            mem.store_f32(i3, t1)
            codec.write_f32x4(i4, st_c)
            mem.store_usize(i5, 0)
            return
        }
        let grid: usize = mem.load_usize(f20)
        if grid != 0 {
            let is_ug: bool = kind == 1
            let is_nv_i: bool = kind == 4
            var st_dda: rec.F32x4 = rec.zero_f32x4()
            var sa_dda: rec.F32x4 = rec.zero_f32x4()
            var ss_dda: rec.F32x4 = rec.zero_f32x4()
            var bp_dda: usize = 0
            if is_ug || is_nv_i {
                let bp_iu: usize = med_get_baked(med, kind)
                var sa_u: rec.F32x4 = rec.zero_f32x4()
                var ss_u: rec.F32x4 = rec.zero_f32x4()
                if bp_iu != 0 {
                    let piu_sa: rec.F32x4 = codec.read_f32x4(bp_iu + layout.MED_BAKED_SIGMA_A)
                    let piu_ss: rec.F32x4 = codec.read_f32x4(bp_iu + layout.MED_BAKED_SIGMA_S)
                    let sa_iub: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, piu_sa, lams)
                    let ss_iub: rec.F32x4 = medium_dense_poly(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, piu_ss, lams)
                    sa_u = sa_iub
                    ss_u = ss_iub
                } else {
                    let sa_rgb_u: rec.Vec3f = codec.read_vec3f(f3)
                    let ss_rgb_u: rec.Vec3f = codec.read_vec3f(f4)
                    let sa_iud: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, space_sa, sa_rgb_u, lams)
                    let ss_iud: rec.F32x4 = medium_dense_rgb(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, space_ss, ss_rgb_u, lams)
                    sa_u = sa_iud
                    ss_u = ss_iud
                }
                let vs_u: rec.F32x4 = splat4(sscale)
                let sa_us: rec.F32x4 = vec.fmul_f32x4(sa_u, vs_u)
                let ss_us: rec.F32x4 = vec.fmul_f32x4(ss_u, vs_u)
                let st_u: rec.F32x4 = vec.fadd_f32x4(sa_us, ss_us)
                st_dda = st_u
                sa_dda = sa_us
                ss_dda = ss_us
                bp_dda = bp_iu
            } else {
                let st_r: rec.F32x4 = splat4(1.0 as f32)
                st_dda = st_r
                sa_dda = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                ss_dda = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                bp_dda = 0
            }
            let bp0: rec.Vec3f = bnd.lo
            let diag: rec.Vec3f = linalg_shims.vec3_sub(bnd.hi, bp0)
            let dgx: f32 = diag.x
            let dgy: f32 = diag.y
            let dgz: f32 = diag.z
            let bad_dg0: bool = !(dgx > 0.0 as f32)
            let bad_dg1: bool = !(dgy > 0.0 as f32)
            let bad_dg2: bool = !(dgz > 0.0 as f32)
            if !((bad_dg0 || bad_dg1) || bad_dg2) {
                let dda_mode: i32 = if is_nv_i { 2 } else { 1 }
                let res_f: f32 = if is_nv_i { 64.0 as f32 } else { 16.0 as f32 }
                let res_m1_f: f32 = if is_nv_i { 63.0 as f32 } else { 15.0 as f32 }
                let lim_pos: i32 = if is_nv_i { 64 } else { 16 }
                mem.store_i32(i0, dda_mode)
                mem.store_i32(i1, 0)
                mem.store_f32(i2, t0)
                mem.store_f32(i3, t1)
                codec.write_f32x4(i4, st_dda)
                mem.store_usize(i5, grid)
                let off0: f32 = ro_m.x - bp0.x
                let off1: f32 = ro_m.y - bp0.y
                let off2: f32 = ro_m.z - bp0.z
                let go0: f32 = off0 / dgx
                let go1: f32 = off1 / dgy
                let go2: f32 = off2 / dgz
                let gd0: f32 = rd_m.x / dgx
                let gd1: f32 = rd_m.y / dgy
                let gd2: f32 = rd_m.z / dgz
                let gi0: f32 = go0 + (t0 * gd0)
                let gi1: f32 = go1 + (t0 * gd1)
                let gi2: f32 = go2 + (t0 * gd2)
                var ax: i32 = 0
                loop {
                    let is0: bool = ax == 0
                    let is1: bool = ax == 1
                    let gi_12: f32 = if is1 { gi1 } else { gi2 }
                    let gi: f32 = if is0 { gi0 } else { gi_12 }
                    let gd_12: f32 = if is1 { gd1 } else { gd2 }
                    let gd_raw: f32 = if is0 { gd0 } else { gd_12 }
                    let is_z: bool = !(gd_raw < 0.0 as f32 || gd_raw > 0.0 as f32)
                    let gd: f32 = if is_z { 0.0 as f32 } else { gd_raw }
                    let gv_fl: f32 = ffi.floor_f32(gi * res_f)
                    let vox: i32 = safe_fptosi_range(gv_fl, 0.0 as f32, res_m1_f, 0.0 as f32)
                    let agd: f32 = ffi.fabs_f32(gd)
                    let dt: f32 = if is_z { mem.f32_from_bits(0x7f800000) } else { 1.0 as f32 / (agd * res_f) }
                    let pos_d: bool = gd >= 0.0 as f32
                    let t_cross0: f32 = (((if pos_d { vox + 1 } else { vox }) as f32 / res_f) - gi) / gd
                    let t_cross: f32 = if is_z { mem.f32_from_bits(0x7f800000) } else { t0 + t_cross0 }
                    let step_v: i32 = if pos_d { 1 } else { -1 }
                    let lim_v: i32 = if pos_d { lim_pos } else { -1 }
                    let ax64: i64 = ax as i64
                    mem.store_f32(iter + layout.MAJORANT_ITER_NEXT_T + ax64 as usize * 4, t_cross)
                    mem.store_f32(iter + layout.MAJORANT_ITER_DELTA_T + ax64 as usize * 4, dt)
                    mem.store_i32(iter + layout.MAJORANT_ITER_STEP + ax64 as usize * 4, step_v)
                    mem.store_i32(iter + layout.MAJORANT_ITER_LIMIT + ax64 as usize * 4, lim_v)
                    mem.store_i32(iter + layout.MAJORANT_ITER_VOXEL + ax64 as usize * 4, vox)
                    let ax1: i32 = ax + 1
                    if !(ax1 < 3) {
                        break
                    }
                    ax = ax1
                }
                let ssc_pos: bool = sscale > 0.0 as f32
                if !((has_cache && is_nv_i) && ssc_pos) {
                    return
                }
                let dgrid_nc: usize = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
                if dgrid_nc == 0 {
                    return
                }
                let g_nc: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_G)
                let nc1: usize = cache + layout.MED_RAY_CACHE_EMISSION_MODE
                mem.store_i32(cache + layout.MED_RAY_CACHE_MODE, 1)
                mem.store_i32(nc1, 0)
                mem.store_f32(cache + layout.MED_RAY_CACHE_G, g_nc)
                codec.write_f32x4(cache + layout.MED_RAY_CACHE_SIGMA_A, sa_dda)
                codec.write_f32x4(cache + layout.MED_RAY_CACHE_SIGMA_S, ss_dda)
                codec.write_f32x4(cache + layout.MED_RAY_CACHE_SIGMA_T, st_dda)
                if need_em == 0 {
                    return
                }
                let em_nc: i32 = mem.load_i32(med + layout.PBRT_MEDIUM_IS_EMISSIVE)
                if em_nc == 0 {
                    return
                }
                let lsc_nc: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_LE_SCALE)
                if !(lsc_nc > 0.0 as f32) {
                    return
                }
                let tgrid_nc: usize = mem.load_usize(med + layout.PBRT_MEDIUM_TEMPERATURE)
                if tgrid_nc != 0 {
                    let toff_nc: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_OFFSET)
                    let tsc_nc: f32 = mem.load_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_SCALE)
                    mem.store_i32(nc1, 1)
                    mem.store_f32(cache + layout.MED_RAY_CACHE_LE_SCALE, lsc_nc)
                    mem.store_f32(cache + layout.MED_RAY_CACHE_TEMPERATURE_OFFSET, toff_nc)
                    mem.store_f32(cache + layout.MED_RAY_CACHE_TEMPERATURE_SCALE, tsc_nc)
                    return
                }
                var le_nc0: rec.F32x4 = rec.zero_f32x4()
                if bp_dda != 0 {
                    let pn_le_nc: rec.F32x4 = codec.read_f32x4(bp_dda + layout.MED_BAKED_LE)
                    let le_nc_b_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                    let le_nc_b: rec.F32x4 = spectrum.rgb_poly4_illum_eval_in_space(space_le, pn_le_nc, le_nc_b_nm)
                    le_nc0 = le_nc_b
                } else {
                    let le_rgb_nc: rec.Vec3f = codec.read_vec3f(med + layout.PBRT_MEDIUM_LE_RGB)
                    let le_nc_d_nm: rec.F32x4 = spectrum.tabulated_nm(lams)
                    let le_nc_d: rec.F32x4 = materials.illuminant_in_space(space_le, le_rgb_nc, le_nc_d_nm)
                    le_nc0 = le_nc_d
                }
                let vlsc_nc: rec.F32x4 = splat4(lsc_nc)
                let le_u_nc: rec.F32x4 = vec.fmul_f32x4(le_nc0, vlsc_nc)
                mem.store_i32(nc1, 2)
                codec.write_f32x4(cache + layout.MED_RAY_CACHE_LE, le_u_nc)
                return
            }
        }
    }
    mem.store_i32(i0, 0)
    mem.store_i32(i1, 1)
    mem.store_f32(i2, 0.0 as f32)
    mem.store_f32(i3, 0.0 as f32)
}

pub fn medium_iter_init(med: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, lams: rec.F32x4, iter: usize) {
    medium_iter_init_impl(med, ro, rd, tmax, lams, iter, 0, 0)
}

pub fn medium_iter_init_cached(med: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, lams: rec.F32x4, iter: usize, cache: usize, need_em: i32) {
    medium_iter_init_impl(med, ro, rd, tmax, lams, iter, cache, need_em)
}

pub fn medium_iter_next(iter: usize) -> rec.MajorantSeg {
    let i1: usize = iter + layout.MAJORANT_ITER_CALLED
    let i2: usize = iter + layout.MAJORANT_ITER_T_MIN
    let i3: usize = iter + layout.MAJORANT_ITER_T_MAX
    let i4: usize = iter + layout.MAJORANT_ITER_SIGMA_T
    let is_dda: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_IS_DDA)
    if is_dda == 0 {
        let called: i32 = mem.load_i32(i1)
        if called != 0 {
            return rec.zero_majorant_seg()
        }
        mem.store_i32(i1, 1)
        let ht0: f32 = mem.load_f32(i2)
        let ht1: f32 = mem.load_f32(i3)
        if !(ht0 <= ht1) {
            return rec.zero_majorant_seg()
        }
        let hst: rec.F32x4 = codec.read_f32x4(i4)
        let h0: rec.MajorantSeg = rec.MajorantSeg { t_min: ht0, t_max: 0.0, sigma_maj: rec.zero_f32x4(), valid: 0 }
        let h1: rec.MajorantSeg = vec.with_majorant_seg_1(h0, ht1)
        let h2: rec.MajorantSeg = vec.with_majorant_seg_2(h1, hst)
        let h3: rec.MajorantSeg = vec.with_majorant_seg_3(h2, 1)
        return h3
    }
    let called_d: i32 = mem.load_i32(i1)
    let exh_d: bool = called_d != 0
    let tmin0: f32 = mem.load_f32(i2)
    let tmax: f32 = mem.load_f32(i3)
    if exh_d || !(tmin0 < tmax) {
        return rec.zero_majorant_seg()
    }
    let grid: usize = mem.load_usize(iter + layout.MAJORANT_ITER_GRID_PTR)
    if grid != 0 {
        let is_64: bool = is_dda == 2
        let res_i: i32 = if is_64 { 64 } else { 16 }
        let sh_i: i32 = if is_64 { 6 } else { 4 }
        let nt0p: usize = iter + layout.MAJORANT_ITER_NEXT_T
        let nt1p: usize = iter + layout.MAJORANT_ITER_NEXT_T + 4
        let nt2p: usize = iter + layout.MAJORANT_ITER_NEXT_T + 8
        let vx0p: usize = iter + layout.MAJORANT_ITER_VOXEL
        let vx1p: usize = iter + layout.MAJORANT_ITER_VOXEL + 4
        let vx2p: usize = iter + layout.MAJORANT_ITER_VOXEL + 8
        let nt0_0: f32 = mem.load_f32(nt0p)
        let nt1_0: f32 = mem.load_f32(nt1p)
        let nt2_0: f32 = mem.load_f32(nt2p)
        let dt0: f32 = mem.load_f32(iter + layout.MAJORANT_ITER_DELTA_T)
        let dt1: f32 = mem.load_f32(iter + layout.MAJORANT_ITER_DELTA_T + 4)
        let dt2: f32 = mem.load_f32(iter + layout.MAJORANT_ITER_DELTA_T + 8)
        let st0: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_STEP)
        let st1: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_STEP + 4)
        let st2: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_STEP + 8)
        let lm0: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_LIMIT)
        let lm1: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_LIMIT + 4)
        let lm2: i32 = mem.load_i32(iter + layout.MAJORANT_ITER_LIMIT + 8)
        let vx_0: i32 = mem.load_i32(vx0p)
        let vy_0: i32 = mem.load_i32(vx1p)
        let vz_0: i32 = mem.load_i32(vx2p)
        var cur_tmin: f32 = tmin0
        var vx: i32 = vx_0
        var vy: i32 = vy_0
        var vz: i32 = vz_0
        var nt0: f32 = nt0_0
        var nt1: f32 = nt1_0
        var nt2: f32 = nt2_0
        var exit_dda_loop: i32 = 0
        var texit: f32 = 0.0
        var maj_d: f32 = 0.0
        var vx_n: i32 = 0
        var vy_n: i32 = 0
        var vz_n: i32 = 0
        var nt0_n: f32 = 0.0
        var nt1_n: f32 = 0.0
        var nt2_n: f32 = 0.0
        var stop: bool = false
        var tmin_n: f32 = 0.0
        loop {
            let vx_oob: bool = vx as u32 >= res_i as u32
            let vy_oob: bool = vy as u32 >= res_i as u32
            let vz_oob: bool = vz as u32 >= res_i as u32
            let t_done: bool = !(cur_tmin < tmax)
            let vo0: bool = vx_oob || vy_oob
            if vo0 || (vz_oob || t_done) {
                exit_dda_loop = 0
                break
            }
            let c01: bool = nt0 < nt1
            let c02: bool = nt0 < nt2
            let c12: bool = nt1 < nt2
            let is_ax0: bool = c01 && c02
            let is_ax1: bool = !c01 && c12
            let is_ax2: bool = !(is_ax0 || is_ax1)
            let nt_12: f32 = if is_ax1 { nt1 } else { nt2 }
            let nt_sel: f32 = if is_ax0 { nt0 } else { nt_12 }
            texit = ffi.minnum_f32(tmax, nt_sel)
            let gp: usize = grid + ((((vz << sh_i) + vy) << sh_i) + vx) as u32 as i64 as usize * 4
            maj_d = mem.load_f32(gp)
            let vx_p: i32 = vx + st0
            let vy_p: i32 = vy + st1
            let vz_p: i32 = vz + st2
            vx_n = if is_ax0 { vx_p } else { vx }
            vy_n = if is_ax1 { vy_p } else { vy }
            vz_n = if is_ax2 { vz_p } else { vz }
            let nt0_p: f32 = nt0 + dt0
            let nt1_p: f32 = nt1 + dt1
            let nt2_p: f32 = nt2 + dt2
            nt0_n = if is_ax0 { nt0_p } else { nt0 }
            nt1_n = if is_ax1 { nt1_p } else { nt1 }
            nt2_n = if is_ax2 { nt2_p } else { nt2 }
            let hl0: bool = vx_p == lm0
            let hl1: bool = vy_p == lm1
            let hl2: bool = vz_p == lm2
            let hm0: bool = is_ax0 && hl0
            let hm1: bool = is_ax1 && hl1
            let hm2: bool = is_ax2 && hl2
            let hit_lim: bool = (hm0 || hm1) || hm2
            stop = !(nt_sel < tmax) || hit_lim
            tmin_n = if stop { tmax } else { texit }
            if maj_d > 0.0 as f32 {
                exit_dda_loop = 1
                break
            }
            if stop {
                exit_dda_loop = 0
                break
            }
            cur_tmin = tmin_n
            vx = vx_n
            vy = vy_n
            vz = vz_n
            nt0 = nt0_n
            nt1 = nt1_n
            nt2 = nt2_n
        }
        if exit_dda_loop != 0 {
            mem.store_i32(vx0p, vx_n)
            mem.store_i32(vx1p, vy_n)
            mem.store_i32(vx2p, vz_n)
            mem.store_f32(nt0p, nt0_n)
            mem.store_f32(nt1p, nt1_n)
            mem.store_f32(nt2p, nt2_n)
            mem.store_f32(i2, tmin_n)
            mem.store_i32(i1, stop as i32)
            let vmaj: rec.F32x4 = splat4(maj_d)
            let st_base: rec.F32x4 = codec.read_f32x4(i4)
            let sig_maj: rec.F32x4 = vec.fmul_f32x4(st_base, vmaj)
            let s0: rec.MajorantSeg = rec.MajorantSeg { t_min: cur_tmin, t_max: 0.0, sigma_maj: rec.zero_f32x4(), valid: 0 }
            let s1: rec.MajorantSeg = vec.with_majorant_seg_1(s0, texit)
            let s2: rec.MajorantSeg = vec.with_majorant_seg_2(s1, sig_maj)
            let s3: rec.MajorantSeg = vec.with_majorant_seg_3(s2, 1)
            return s3
        }
    }
    mem.store_i32(i1, 1)
    mem.store_f32(i2, tmax)
    return rec.zero_majorant_seg()
}

fn poly4_is_const_achrom(p: rec.F32x4) -> bool {
    let z0: bool = p.x == 0.0 as f32
    let z1: bool = p.y == 0.0 as f32
    let z2: bool = p.z == 0.0 as f32
    let sc_ok: bool = p.w >= 0.0 as f32
    let a01: bool = z0 && z1
    return a01 && (z2 && sc_ok)
}

// Keep the spectral DDA and its world-point lookup even for achromatic
// extinction. Only the extinction itself can be reduced to a scalar.
fn nvdb_can_track(med: usize, acc: usize) -> bool {
    if mem.load_i32(med + layout.PBRT_MEDIUM_KIND) != 4 || acc == 0 {
        return false
    }
    let bp = med_get_baked(med, 4)
    if bp == 0 || (mem.load_i64(bp + layout.MED_BAKED_FLAGS) & 1) == 0 {
        return false
    }
    let density = mem.load_usize(med + layout.PBRT_MEDIUM_DENSITY)
    return density != 0 && mem.load_usize(acc + layout.PBRT_NANO_VDB_ACCESSOR_GRID) == density
}

// Equivalent to SampleDiscrete({pAbsorb, pScatter, pNull}, u).
// v4 compares against 0.05f, including in double precision. Rounding
// the literal differently changes both the weight and subsequent RNG draws.
pub fn shadow_roulette_cutoff() -> f32 {
    return 0.05 as f32
}

pub fn medium_event_mode(sa: f32, ss: f32, maj: f32, u: f32) -> i32 {
    let pa = sa / maj
    let ps = ss / maj
    let pas = pa + ps
    let pn = ffi.maxnum_f32(0.0, (1.0 as f32 - pa) - ps)
    let total = pas + pn
    let scaled = u * total
    let x = if scaled == total { ffi.lml_next_float_down(total) } else { scaled }
    if x < pa {
        return 0
    }
    return if x < pas { 1 } else { 2 }
}

type NvdbStep {
    t: f32
    t_exit: f32
    maj: f32
    u: f32
    tr: f32
}

fn nvdb_begin(u: f32) -> NvdbStep {
    return NvdbStep { t: 0.0, t_exit: 0.0, maj: 0.0, u, tr: 1.0 }
}

// Even coincident cell crossings consume a distance variate when the
// majorant is positive. Only a real or null event resets T_maj.
fn nvdb_next(iter: usize, rng: usize, state: NvdbStep) -> NvdbStep {
    var t = state.t
    var t_exit = state.t_exit
    var maj = state.maj
    var u = state.u
    var tr: f32 = 1.0
    loop {
        if maj == 0.0 as f32 {
            let seg = medium_iter_next(iter)
            if seg.valid == 0 {
                return NvdbStep { t: 0.0, t_exit: 0.0, maj: 0.0, u, tr }
            }
            if !(seg.sigma_maj.x > 0.0 as f32 && seg.sigma_maj.x < mem.f32_from_bits(0x7f800000)) {
                continue
            }
            maj = seg.sigma_maj.x
            t = seg.t_min
            t_exit = seg.t_max
        }
        let tn = t + sampling.sample_exponential(u, maj)
        u = film_camera.rng_uniform_f32(rng)
        let hit = tn < t_exit
        let stop = if hit { tn } else { t_exit }
        tr = tr * spectrum.fast_exp(- (stop - t) * maj)
        if hit {
            return NvdbStep { t: tn, t_exit, maj, u, tr }
        }
        maj = 0.0
    }
}

fn positive_finite(v: f32) -> bool {
    return v > 0.0 as f32 && v < mem.f32_from_bits(0x7f800000)
}

fn finite_weight(v: rec.F32x4) -> bool {
    let inf = mem.f32_from_bits(0x7f800000)
    return ffi.fabs_f32(v.x) < inf && ffi.fabs_f32(v.y) < inf && ffi.fabs_f32(v.z) < inf && ffi.fabs_f32(v.w) < inf
}

pub fn medium_nvdb_ratio_track(med: usize, ro: rec.Vec3f, rd_unit: rec.Vec3f, tmax: f32, acc_d: usize, rng: usize, Tr_in: rec.F32x4, rl: rec.F32x4, ru_in: rec.F32x4, out_Tr: usize, out_ru: usize) -> i32 {
    if !nvdb_can_track(med, acc_d) {
        return 0
    }
    let iter = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let cache = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let zero = rec.zero_f32x4()
    var state = nvdb_begin(film_camera.rng_uniform_f32(rng))
    // Dense spectra are zero outside the visible domain, even for gray.
    let lams = splat4(550.0)
    medium_iter_init_cached(med, ro, rd_unit, tmax, lams, iter, cache, 0)
    var tr = Tr_in
    var ru = ru_in
    loop {
        state = nvdb_next(iter, rng, state)
        if state.maj == 0.0 as f32 {
            if state.tr == 0.0 as f32 {
                tr = zero
            }
            break
        }
        let pdf = state.tr * state.maj
        if !positive_finite(pdf) {
            tr = zero
            break
        }
        let mp = medium_sample_point_ray(med, ro, rd_unit, state.t, lams, acc_d, 0, cache)
        let sn = ffi.maxnum_f32(0.0, (state.maj - mp.sigma_a.x) - mp.sigma_s.x)
        let ratio = splat4((state.tr * sn) / pdf)
        tr = vec.fmul_f32x4(tr, ratio)
        ru = vec.fmul_f32x4(ru, ratio)
        let avg = spectrum.spec_avg(vec.fadd_f32x4(rl, ru))
        if !positive_finite(avg) || !finite_weight(tr) {
            tr = zero
            break
        }
        let est = vec.fdiv_f32x4(tr, splat4(avg))
        let cutoff = shadow_roulette_cutoff()
        if est.x < cutoff && est.y < cutoff && est.z < cutoff && est.w < cutoff {
            if film_camera.rng_uniform_f32(rng) < 0.75 as f32 {
                tr = zero
                break
            }
            tr = vec.fmul_f32x4(tr, splat4(4.0))
        }
        if spectrum.spec_is_black(tr) != 0 {
            break
        }
    }
    codec.write_f32x4(out_Tr, tr)
    codec.write_f32x4(out_ru, ru)
    return 1
}

// Scalar entry point for callers with achromatic path weights.
pub fn medium_nvdb_ratio_track_achrom(med: usize, ro: rec.Vec3f, rd_unit: rec.Vec3f, tmax: f32, acc_d: usize, rng: usize, Tr_in: f32, rl_in: f32, ru_in: f32, out_Tr: usize, out_rl: usize, out_ru: usize) -> i32 {
    let tr = mem.stack(16, 16)
    let ru = mem.stack(16, 16)
    let rc = medium_nvdb_ratio_track(med, ro, rd_unit, tmax, acc_d, rng, splat4(Tr_in), splat4(rl_in), splat4(ru_in), tr, ru)
    if rc != 0 {
        mem.store_f32(out_Tr, mem.load_f32(tr))
        mem.store_f32(out_rl, rl_in)
        mem.store_f32(out_ru, mem.load_f32(ru))
    }
    return rc
}

// VolPath and wavefront have different rounding points in the emission
// term. Both average the weighted spectrum only after dividing by pdf.
fn nvdb_add_emission(wave: bool, beta: rec.F32x4, ru: rec.F32x4, state: NvdbStep, mp: rec.MediumProps, io_L: usize) {
    let pdf = state.maj * state.tr
    if spectrum.spec_is_black(mp.le) != 0 || !(pdf > 0.0 as f32) {
        return
    }
    let tm = splat4(state.tr)
    let r = vec.fmul_f32x4(vec.fmul_f32x4(ru, splat4(state.maj)), tm)
    let avg = spectrum.spec_avg(vec.fdiv_f32x4(r, splat4(pdf)))
    if !positive_finite(avg) {
        return
    }
    var weight = beta
    var den = avg
    if wave {
        weight = vec.fmul_f32x4(vec.fmul_f32x4(beta, mp.sigma_a), tm)
        den = pdf * avg
    } else {
        let bp = vec.fdiv_f32x4(vec.fmul_f32x4(beta, tm), splat4(pdf))
        weight = vec.fmul_f32x4(bp, mp.sigma_a)
    }
    let add = vec.fdiv_f32x4(vec.fmul_f32x4(weight, mp.le), splat4(den))
    codec.write_f32x4(io_L, vec.fadd_f32x4(codec.read_f32x4(io_L), add))
}

// Wavefront prefetches the first event variate before traversing any
// cells. VolPath passes -1 and draws it only at an event.
pub fn medium_nvdb_delta_track_achrom_emit(med: usize, ro: rec.Vec3f, rd_unit: rec.Vec3f, tmax: f32, u_init: f32, first_mode: f32, acc_d: usize, acc_t: usize, rng: usize, lams: rec.F32x4, allow_emit: i32, beta: rec.F32x4, ru: rec.F32x4, io_L: usize, out_t: usize, io_rl: usize, out_g: usize) -> i32 {
    if !nvdb_can_track(med, acc_d) {
        return -1
    }
    let iter = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let cache = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let wave = first_mode >= 0.0 as f32
    var mode_u = first_mode
    var state = nvdb_begin(u_init)
    medium_iter_init_cached(med, ro, rd_unit, tmax, lams, iter, cache, allow_emit)
    loop {
        state = nvdb_next(iter, rng, state)
        if state.maj == 0.0 as f32 {
            return if state.tr == 0.0 as f32 { 2 } else { 0 }
        }
        if spectrum.spec_is_black(beta) != 0 {
            return 2
        }
        let mp = medium_sample_point_ray(med, ro, rd_unit, state.t, lams, acc_d, acc_t, cache)
        nvdb_add_emission(wave, beta, ru, state, mp, io_L)
        if !wave {
            mode_u = film_camera.rng_uniform_f32(rng)
        }
        let mode = medium_event_mode(mp.sigma_a.x, mp.sigma_s.x, state.maj, mode_u)
        if mode == 0 {
            return 2
        }
        if mode == 1 {
            if !(state.tr * mp.sigma_s.x > 0.0 as f32) || spectrum.spec_is_black(ru) != 0 {
                return 2
            }
            mem.store_f32(out_t, state.t)
            mem.store_f32(out_g, mp.phase_g)
            return 1
        }
        let sn = ffi.maxnum_f32(0.0, (state.maj - mp.sigma_a.x) - mp.sigma_s.x)
        let null_pdf = state.tr * sn
        if !(null_pdf > 0.0 as f32) {
            return 2
        }
        let ratio = splat4((state.tr * state.maj) / null_pdf)
        codec.write_f32x4(io_rl, vec.fmul_f32x4(codec.read_f32x4(io_rl), ratio))
        if wave {
            mode_u = film_camera.rng_uniform_f32(rng)
        }
        if spectrum.spec_is_black(ru) != 0 {
            return 2
        }
    }
}
