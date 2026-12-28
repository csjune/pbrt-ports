// PMJ02BN assigns points from set zero to pixels in a periodic tile.
// A power-of-four sample capacity fixes the tile side and the stable
// ordering. Smaller requests use just the first spp entries in each bin.
// Share 16-bit source indices across samplers without storing rounded points.
use abi.calls as ffi
use abi.records as rec
use numeric.sampling
use std.native as mem

fn build_index(order: usize, side: i32, capacity: i32) {
    // At capacity one each bin has exactly one point. Otherwise at most
    // 128 * 128 counters are needed and no bin contains over 16384 points.
    let counts = mem.stack(32768, 16)
    if capacity > 1 {
        mem.fill(counts, 0, (side * side * 2) as usize)
    }
    var index: i32 = 0
    while index < 65536 {
        let point: rec.Vec2f = sampling.get_pmj02bn_sample(0, index)
        let x: i32 = (point.x * side as f64) as i32
        let y: i32 = (point.y * side as f64) as i32
        let pixel: i32 = x + y * side
        var slot: i32 = pixel
        if capacity > 1 {
            let ptr = counts + pixel as usize * 2
            let n = mem.load_u16(ptr)
            mem.store_u16(ptr, n + 1)
            slot = pixel * capacity + n as i32
        }
        mem.store_u16(order + slot as usize * 2, index as u16)
        index = index + 1
    }
}

fn pixel_order(level: i32, side: i32, capacity: i32) -> usize {
    let order = mem.static_zero(1048576, 64) + level as usize * 131072
    let state = mem.static_zero(32, 4) + level as usize * 4
    if mem.atomic_load_i32(state) != 2 {
        if mem.atomic_compare_exchange_i32(state, 0, 1) == 0 {
            build_index(order, side, capacity)
            mem.atomic_store_i32(state, 2)
        } else {
            while mem.atomic_load_i32(state) != 2 {
                ffi.lml_thread_yield()
            }
        }
    }
    return order
}

// GetPixel2D reads the sorted point independently of the sample dimension.
pub fn pixel(spp: i32, x: i32, y: i32, index: i32) -> rec.Vec2f {
    if spp > 16384 {
        return sampling.get_pmj02bn_sample(0, index)
    }
    let level: i32 = if spp <= 1 { 0 } else { (33 - ffi.ctlz_i32(spp - 1, true)) >> 1 }
    let side: i32 = 256 >> level
    let capacity: i32 = 1 << (2 * level)
    let order = pixel_order(level, side, capacity)
    let px: i32 = x & (side - 1)
    let py: i32 = y & (side - 1)
    let slot: i32 = (px + py * side) * capacity + (index & (capacity - 1))
    let source = mem.load_u16(order + slot as usize * 2) as i32
    let point: rec.Vec2f = sampling.get_pmj02bn_sample(0, source)
    return rec.Vec2f { x: point.x * side as f64 - px as f64, y: point.y * side as f64 - py as f64 }
}

pub fn scalar(stratum: i32, spp: i32, x: i32, y: i32, dim: i32) -> f64 {
    let offset: f64 = sampling.bluenoise_unorm_f32(dim, x, y)
    return ffi.minnum_f64((stratum as f64 + offset) / spp as f64, 0.9999999999999999)
}

fn rotate(value: f64, dim: i32, x: i32, y: i32) -> f64 {
    let v = value + sampling.bluenoise_unorm_f32(dim, x, y)
    let wrapped: f64 = if v >= 1.0 as f64 { v - 1.0 as f64 } else { v }
    return ffi.minnum_f64(wrapped, 0.9999999999999999)
}

pub fn pair(index: i32, x: i32, y: i32, dim: i32) -> rec.Vec2f {
    let point: rec.Vec2f = sampling.get_pmj02bn_sample(dim / 2, index)
    return rec.Vec2f { x: rotate(point.x, dim, x, y), y: rotate(point.y, dim + 1, x, y) }
}
