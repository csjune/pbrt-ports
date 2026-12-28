use abi.records as rec
use std.native as mem

// Compare-and-swap returns both the observed value and success.
pub fn exchange_i32(at: usize, expected: i32, desired: i32) -> rec.I32FlagResult {
    let observed = mem.atomic_compare_exchange_i32(at, expected, desired)
    return rec.I32FlagResult { value: observed, flag: observed == expected }
}

pub fn exchange_i64(at: usize, expected: i64, desired: i64) -> rec.I64FlagResult {
    let observed = mem.atomic_compare_exchange_i64(at, expected, desired)
    return rec.I64FlagResult { value: observed, flag: observed == expected }
}

pub fn exchange_addr(at: usize, expected: usize, desired: usize) -> rec.AddrFlagResult {
    let observed = mem.atomic_compare_exchange_i64(at, expected as i64, desired as i64) as usize
    return rec.AddrFlagResult { value: observed, flag: observed == expected }
}

pub fn and_all(v: rec.Flagx4) -> bool {
    return v.x && v.y && v.z && v.w
}

pub fn smul_with_overflow_i32(x: i32, y: i32) -> rec.I32FlagResult {
    let product = x as i64 * y as i64
    let narrowed = product as i32
    return rec.I32FlagResult { value: narrowed, flag: product != narrowed as i64 }
}

pub fn smul_with_overflow_i64(x: i64, y: i64) -> rec.I64FlagResult {
    let product = x * y
    if x == -1 {
        return rec.I64FlagResult { value: product, flag: y == -9223372036854775808 }
    }
    return rec.I64FlagResult { value: product, flag: x != 0 && product / x != y }
}

pub fn umul_with_overflow_i64(x: i64, y: i64) -> rec.I64FlagResult {
    let a = x as u64
    let b = y as u64
    let product = a * b
    return rec.I64FlagResult { value: product as i64, flag: a != 0 && product / a != b }
}

// A double-precision hit distance and its three-bit lane keep all 67 ordering bits.
// Each shift below uses the three-bit tag width.
pub fn shl_key(x: rec.WideKey, bits: rec.WideKey) -> rec.WideKey {
    let count = bits.lo as u64
    return rec.WideKey { lo: x.lo << bits.lo, hi: (x.hi as u64 << count | x.lo as u64 >> (64 - count)) as i64 }
}

pub fn lshr_key(x: rec.WideKey, bits: rec.WideKey) -> rec.WideKey {
    let count = bits.lo as u64
    return rec.WideKey { lo: (x.lo as u64 >> count | x.hi as u64 << (64 - count)) as i64, hi: (x.hi as u64 >> count) as i64 }
}

pub fn and_key(x: rec.WideKey, y: rec.WideKey) -> rec.WideKey {
    return rec.WideKey { lo: x.lo & y.lo, hi: x.hi & y.hi }
}

pub fn or_key(x: rec.WideKey, y: rec.WideKey) -> rec.WideKey {
    return rec.WideKey { lo: x.lo | y.lo, hi: x.hi | y.hi }
}

pub fn greater_key(x: rec.WideKey, y: rec.WideKey) -> bool {
    return x.hi as u64 > y.hi as u64 || (x.hi == y.hi && x.lo as u64 > y.lo as u64)
}

pub fn umin_key(x: rec.WideKey, y: rec.WideKey) -> rec.WideKey {
    return if greater_key(x, y) { y } else { x }
}

pub fn umax_key(x: rec.WideKey, y: rec.WideKey) -> rec.WideKey {
    return if greater_key(x, y) { x } else { y }
}

pub fn add_i32x2(a: rec.I32x2, b: rec.I32x2) -> rec.I32x2 {
    return rec.I32x2 { x: a.x + b.x, y: a.y + b.y }
}

pub fn add_i32x4(a: rec.I32x4, b: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z, w: a.w + b.w }
}

pub fn and_flagx2(a: rec.Flagx2, b: rec.Flagx2) -> rec.Flagx2 {
    return rec.Flagx2 { x: a.x && b.x, y: a.y && b.y }
}

pub fn and_flagx4(a: rec.Flagx4, b: rec.Flagx4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x && b.x, y: a.y && b.y, z: a.z && b.z, w: a.w && b.w }
}

pub fn and_flagx8(a: rec.Flagx8, b: rec.Flagx8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 && b.lane0, lane1: a.lane1 && b.lane1, lane2: a.lane2 && b.lane2, lane3: a.lane3 && b.lane3, lane4: a.lane4 && b.lane4, lane5: a.lane5 && b.lane5, lane6: a.lane6 && b.lane6, lane7: a.lane7 && b.lane7 }
}

pub fn and_i32x4(a: rec.I32x4, b: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x & b.x, y: a.y & b.y, z: a.z & b.z, w: a.w & b.w }
}

pub fn bitcast_f32x4_to_i32x4(a: rec.F32x4) -> rec.I32x4 {
    return rec.I32x4 { x: mem.f32_bits(a.x) as i32, y: mem.f32_bits(a.y) as i32, z: mem.f32_bits(a.z) as i32, w: mem.f32_bits(a.w) as i32 }
}

pub fn bitcast_i32x4_to_f32x4(a: rec.I32x4) -> rec.F32x4 {
    return rec.F32x4 { x: mem.f32_from_bits(a.x as u32), y: mem.f32_from_bits(a.y as u32), z: mem.f32_from_bits(a.z as u32), w: mem.f32_from_bits(a.w as u32) }
}

pub fn eq_i16x8_to_flagx8(a: rec.I16x8, b: rec.I16x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 == b.lane0, lane1: a.lane1 == b.lane1, lane2: a.lane2 == b.lane2, lane3: a.lane3 == b.lane3, lane4: a.lane4 == b.lane4, lane5: a.lane5 == b.lane5, lane6: a.lane6 == b.lane6, lane7: a.lane7 == b.lane7 }
}

pub fn eq_i32x12_to_flagx12(a: rec.I32x12, b: rec.I32x12) -> rec.Flagx12 {
    return rec.Flagx12 { lane0: a.lane0 == b.lane0, lane1: a.lane1 == b.lane1, lane2: a.lane2 == b.lane2, lane3: a.lane3 == b.lane3, lane4: a.lane4 == b.lane4, lane5: a.lane5 == b.lane5, lane6: a.lane6 == b.lane6, lane7: a.lane7 == b.lane7, lane8: a.lane8 == b.lane8, lane9: a.lane9 == b.lane9, lane10: a.lane10 == b.lane10, lane11: a.lane11 == b.lane11 }
}

pub fn eq_i32x4_to_flagx4(a: rec.I32x4, b: rec.I32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x == b.x, y: a.y == b.y, z: a.z == b.z, w: a.w == b.w }
}

pub fn fadd_f64x2(a: rec.F64x2, b: rec.F64x2) -> rec.F64x2 {
    return rec.F64x2 { x: a.x + b.x, y: a.y + b.y }
}

pub fn fadd_f64x3(a: rec.F64x3, b: rec.F64x3) -> rec.F64x3 {
    return rec.F64x3 { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z }
}

pub fn fadd_f64x4(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z, w: a.w + b.w }
}

pub fn fadd_f64x8(a: rec.F64x8, b: rec.F64x8) -> rec.F64x8 {
    return rec.F64x8 { lane0: a.lane0 + b.lane0, lane1: a.lane1 + b.lane1, lane2: a.lane2 + b.lane2, lane3: a.lane3 + b.lane3, lane4: a.lane4 + b.lane4, lane5: a.lane5 + b.lane5, lane6: a.lane6 + b.lane6, lane7: a.lane7 + b.lane7 }
}

pub fn fdiv_f64x2(a: rec.F64x2, b: rec.F64x2) -> rec.F64x2 {
    return rec.F64x2 { x: a.x / b.x, y: a.y / b.y }
}

pub fn fdiv_f64x4(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: a.x / b.x, y: a.y / b.y, z: a.z / b.z, w: a.w / b.w }
}

pub fn fmul_f32x4(a: rec.F32x4, b: rec.F32x4) -> rec.F32x4 {
    return rec.F32x4 { x: a.x * b.x, y: a.y * b.y, z: a.z * b.z, w: a.w * b.w }
}

pub fn fmul_f64x2(a: rec.F64x2, b: rec.F64x2) -> rec.F64x2 {
    return rec.F64x2 { x: a.x * b.x, y: a.y * b.y }
}

pub fn fmul_f64x3(a: rec.F64x3, b: rec.F64x3) -> rec.F64x3 {
    return rec.F64x3 { x: a.x * b.x, y: a.y * b.y, z: a.z * b.z }
}

pub fn fmul_f64x4(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: a.x * b.x, y: a.y * b.y, z: a.z * b.z, w: a.w * b.w }
}

pub fn fmul_f64x8(a: rec.F64x8, b: rec.F64x8) -> rec.F64x8 {
    return rec.F64x8 { lane0: a.lane0 * b.lane0, lane1: a.lane1 * b.lane1, lane2: a.lane2 * b.lane2, lane3: a.lane3 * b.lane3, lane4: a.lane4 * b.lane4, lane5: a.lane5 * b.lane5, lane6: a.lane6 * b.lane6, lane7: a.lane7 * b.lane7 }
}

pub fn fneg_f64x4(a: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: -a.x, y: -a.y, z: -a.z, w: -a.w }
}

pub fn fneg_f64x8(a: rec.F64x8) -> rec.F64x8 {
    return rec.F64x8 { lane0: -a.lane0, lane1: -a.lane1, lane2: -a.lane2, lane3: -a.lane3, lane4: -a.lane4, lane5: -a.lane5, lane6: -a.lane6, lane7: -a.lane7 }
}

pub fn fpext_f32x3_to_f64x3(a: rec.F32x3) -> rec.F64x3 {
    return rec.F64x3 { x: a.x as f64, y: a.y as f64, z: a.z as f64 }
}

pub fn fpext_f32x4_to_f64x4(a: rec.F32x4) -> rec.F64x4 {
    return rec.F64x4 { x: a.x as f64, y: a.y as f64, z: a.z as f64, w: a.w as f64 }
}

pub fn fptosi_f32x4_to_i32x4(a: rec.F32x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x as i32, y: a.y as i32, z: a.z as i32, w: a.w as i32 }
}

pub fn fptosi_f64x4_to_i32x4(a: rec.F64x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x as i32, y: a.y as i32, z: a.z as i32, w: a.w as i32 }
}

pub fn fptrunc_f64x4_to_f32x4(a: rec.F64x4) -> rec.F32x4 {
    return rec.F32x4 { x: a.x as f32, y: a.y as f32, z: a.z as f32, w: a.w as f32 }
}

pub fn fsub_f32x4(a: rec.F32x4, b: rec.F32x4) -> rec.F32x4 {
    return rec.F32x4 { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z, w: a.w - b.w }
}

pub fn fsub_f64x2(a: rec.F64x2, b: rec.F64x2) -> rec.F64x2 {
    return rec.F64x2 { x: a.x - b.x, y: a.y - b.y }
}

pub fn fsub_f64x4(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z, w: a.w - b.w }
}

pub fn fsub_f64x8(a: rec.F64x8, b: rec.F64x8) -> rec.F64x8 {
    return rec.F64x8 { lane0: a.lane0 - b.lane0, lane1: a.lane1 - b.lane1, lane2: a.lane2 - b.lane2, lane3: a.lane3 - b.lane3, lane4: a.lane4 - b.lane4, lane5: a.lane5 - b.lane5, lane6: a.lane6 - b.lane6, lane7: a.lane7 - b.lane7 }
}

pub fn lshr_i32x4(a: rec.I32x4, b: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: (a.x as u32 >> b.x as u32) as i32, y: (a.y as u32 >> b.y as u32) as i32, z: (a.z as u32 >> b.z as u32) as i32, w: (a.w as u32 >> b.w as u32) as i32 }
}

pub fn oeq_f64x2_to_flagx2(a: rec.F64x2, b: rec.F64x2) -> rec.Flagx2 {
    return rec.Flagx2 { x: a.x == b.x, y: a.y == b.y }
}

pub fn oeq_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x == b.x, y: a.y == b.y, z: a.z == b.z, w: a.w == b.w }
}

pub fn oeq_f64x8_to_flagx8(a: rec.F64x8, b: rec.F64x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 == b.lane0, lane1: a.lane1 == b.lane1, lane2: a.lane2 == b.lane2, lane3: a.lane3 == b.lane3, lane4: a.lane4 == b.lane4, lane5: a.lane5 == b.lane5, lane6: a.lane6 == b.lane6, lane7: a.lane7 == b.lane7 }
}

pub fn oge_f32x4_to_flagx4(a: rec.F32x4, b: rec.F32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x >= b.x, y: a.y >= b.y, z: a.z >= b.z, w: a.w >= b.w }
}

pub fn oge_f64x2_to_flagx2(a: rec.F64x2, b: rec.F64x2) -> rec.Flagx2 {
    return rec.Flagx2 { x: a.x >= b.x, y: a.y >= b.y }
}

pub fn oge_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x >= b.x, y: a.y >= b.y, z: a.z >= b.z, w: a.w >= b.w }
}

pub fn oge_f64x8_to_flagx8(a: rec.F64x8, b: rec.F64x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 >= b.lane0, lane1: a.lane1 >= b.lane1, lane2: a.lane2 >= b.lane2, lane3: a.lane3 >= b.lane3, lane4: a.lane4 >= b.lane4, lane5: a.lane5 >= b.lane5, lane6: a.lane6 >= b.lane6, lane7: a.lane7 >= b.lane7 }
}

pub fn ogt_f64x2_to_flagx2(a: rec.F64x2, b: rec.F64x2) -> rec.Flagx2 {
    return rec.Flagx2 { x: a.x > b.x, y: a.y > b.y }
}

pub fn ogt_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x > b.x, y: a.y > b.y, z: a.z > b.z, w: a.w > b.w }
}

pub fn ogt_f64x8_to_flagx8(a: rec.F64x8, b: rec.F64x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 > b.lane0, lane1: a.lane1 > b.lane1, lane2: a.lane2 > b.lane2, lane3: a.lane3 > b.lane3, lane4: a.lane4 > b.lane4, lane5: a.lane5 > b.lane5, lane6: a.lane6 > b.lane6, lane7: a.lane7 > b.lane7 }
}

pub fn ole_f64x2_to_flagx2(a: rec.F64x2, b: rec.F64x2) -> rec.Flagx2 {
    return rec.Flagx2 { x: a.x <= b.x, y: a.y <= b.y }
}

pub fn ole_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x <= b.x, y: a.y <= b.y, z: a.z <= b.z, w: a.w <= b.w }
}

pub fn ole_f64x8_to_flagx8(a: rec.F64x8, b: rec.F64x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 <= b.lane0, lane1: a.lane1 <= b.lane1, lane2: a.lane2 <= b.lane2, lane3: a.lane3 <= b.lane3, lane4: a.lane4 <= b.lane4, lane5: a.lane5 <= b.lane5, lane6: a.lane6 <= b.lane6, lane7: a.lane7 <= b.lane7 }
}

pub fn olt_f64x2_to_flagx2(a: rec.F64x2, b: rec.F64x2) -> rec.Flagx2 {
    return rec.Flagx2 { x: a.x < b.x, y: a.y < b.y }
}

pub fn olt_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x < b.x, y: a.y < b.y, z: a.z < b.z, w: a.w < b.w }
}

pub fn olt_f64x8_to_flagx8(a: rec.F64x8, b: rec.F64x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 < b.lane0, lane1: a.lane1 < b.lane1, lane2: a.lane2 < b.lane2, lane3: a.lane3 < b.lane3, lane4: a.lane4 < b.lane4, lane5: a.lane5 < b.lane5, lane6: a.lane6 < b.lane6, lane7: a.lane7 < b.lane7 }
}

pub fn one_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: (a.x < b.x || a.x > b.x), y: (a.y < b.y || a.y > b.y), z: (a.z < b.z || a.z > b.z), w: (a.w < b.w || a.w > b.w) }
}

pub fn one_f64x8_to_flagx8(a: rec.F64x8, b: rec.F64x8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: (a.lane0 < b.lane0 || a.lane0 > b.lane0), lane1: (a.lane1 < b.lane1 || a.lane1 > b.lane1), lane2: (a.lane2 < b.lane2 || a.lane2 > b.lane2), lane3: (a.lane3 < b.lane3 || a.lane3 > b.lane3), lane4: (a.lane4 < b.lane4 || a.lane4 > b.lane4), lane5: (a.lane5 < b.lane5 || a.lane5 > b.lane5), lane6: (a.lane6 < b.lane6 || a.lane6 > b.lane6), lane7: (a.lane7 < b.lane7 || a.lane7 > b.lane7) }
}

pub fn or_flagx4(a: rec.Flagx4, b: rec.Flagx4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x || b.x, y: a.y || b.y, z: a.z || b.z, w: a.w || b.w }
}

pub fn or_flagx8(a: rec.Flagx8, b: rec.Flagx8) -> rec.Flagx8 {
    return rec.Flagx8 { lane0: a.lane0 || b.lane0, lane1: a.lane1 || b.lane1, lane2: a.lane2 || b.lane2, lane3: a.lane3 || b.lane3, lane4: a.lane4 || b.lane4, lane5: a.lane5 || b.lane5, lane6: a.lane6 || b.lane6, lane7: a.lane7 || b.lane7 }
}

pub fn or_i32x4(a: rec.I32x4, b: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x | b.x, y: a.y | b.y, z: a.z | b.z, w: a.w | b.w }
}

pub fn ord_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: (a.x == a.x && b.x == b.x), y: (a.y == a.y && b.y == b.y), z: (a.z == a.z && b.z == b.z), w: (a.w == a.w && b.w == b.w) }
}

pub fn pack_flagx12(a: rec.Flagx12) -> u16 {
    return (a.lane0 as u16 << 0) | (a.lane1 as u16 << 1) | (a.lane2 as u16 << 2) | (a.lane3 as u16 << 3) | (a.lane4 as u16 << 4) | (a.lane5 as u16 << 5) | (a.lane6 as u16 << 6) | (a.lane7 as u16 << 7) | (a.lane8 as u16 << 8) | (a.lane9 as u16 << 9) | (a.lane10 as u16 << 10) | (a.lane11 as u16 << 11)
}

pub fn pack_flagx4(a: rec.Flagx4) -> u8 {
    return (a.x as u8 << 0) | (a.y as u8 << 1) | (a.z as u8 << 2) | (a.w as u8 << 3)
}

pub fn pack_flagx8(a: rec.Flagx8) -> u8 {
    return (a.lane0 as u8 << 0) | (a.lane1 as u8 << 1) | (a.lane2 as u8 << 2) | (a.lane3 as u8 << 3) | (a.lane4 as u8 << 4) | (a.lane5 as u8 << 5) | (a.lane6 as u8 << 6) | (a.lane7 as u8 << 7)
}

pub fn select_f32x4(a: rec.Flagx4, b: rec.F32x4, c: rec.F32x4) -> rec.F32x4 {
    return rec.F32x4 { x: if a.x { b.x } else { c.x }, y: if a.y { b.y } else { c.y }, z: if a.z { b.z } else { c.z }, w: if a.w { b.w } else { c.w } }
}

pub fn select_f64x2(a: rec.Flagx2, b: rec.F64x2, c: rec.F64x2) -> rec.F64x2 {
    return rec.F64x2 { x: if a.x { b.x } else { c.x }, y: if a.y { b.y } else { c.y } }
}

pub fn select_f64x4(a: rec.Flagx4, b: rec.F64x4, c: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: if a.x { b.x } else { c.x }, y: if a.y { b.y } else { c.y }, z: if a.z { b.z } else { c.z }, w: if a.w { b.w } else { c.w } }
}

pub fn select_f64x8(a: rec.Flagx8, b: rec.F64x8, c: rec.F64x8) -> rec.F64x8 {
    return rec.F64x8 { lane0: if a.lane0 { b.lane0 } else { c.lane0 }, lane1: if a.lane1 { b.lane1 } else { c.lane1 }, lane2: if a.lane2 { b.lane2 } else { c.lane2 }, lane3: if a.lane3 { b.lane3 } else { c.lane3 }, lane4: if a.lane4 { b.lane4 } else { c.lane4 }, lane5: if a.lane5 { b.lane5 } else { c.lane5 }, lane6: if a.lane6 { b.lane6 } else { c.lane6 }, lane7: if a.lane7 { b.lane7 } else { c.lane7 } }
}

pub fn select_i32x4(a: rec.Flagx4, b: rec.I32x4, c: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: if a.x { b.x } else { c.x }, y: if a.y { b.y } else { c.y }, z: if a.z { b.z } else { c.z }, w: if a.w { b.w } else { c.w } }
}

pub fn sge_i32x4_to_flagx4(a: rec.I32x4, b: rec.I32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x >= b.x, y: a.y >= b.y, z: a.z >= b.z, w: a.w >= b.w }
}

pub fn shl_i32x4(a: rec.I32x4, b: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x << b.x, y: a.y << b.y, z: a.z << b.z, w: a.w << b.w }
}

pub fn sitofp_i32x2_to_f64x2(a: rec.I32x2) -> rec.F64x2 {
    return rec.F64x2 { x: a.x as f64, y: a.y as f64 }
}

pub fn sitofp_i32x4_to_f64x4(a: rec.I32x4) -> rec.F64x4 {
    return rec.F64x4 { x: a.x as f64, y: a.y as f64, z: a.z as f64, w: a.w as f64 }
}

pub fn sle_i32x4_to_flagx4(a: rec.I32x4, b: rec.I32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x <= b.x, y: a.y <= b.y, z: a.z <= b.z, w: a.w <= b.w }
}

pub fn sub_i32x2(a: rec.I32x2, b: rec.I32x2) -> rec.I32x2 {
    return rec.I32x2 { x: a.x - b.x, y: a.y - b.y }
}

pub fn sub_i32x4(a: rec.I32x4, b: rec.I32x4) -> rec.I32x4 {
    return rec.I32x4 { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z, w: a.w - b.w }
}

pub fn uitofp_bytex8_to_f64x8(a: rec.Bytex8) -> rec.F64x8 {
    return rec.F64x8 { lane0: a.lane0 as f64, lane1: a.lane1 as f64, lane2: a.lane2 as f64, lane3: a.lane3 as f64, lane4: a.lane4 as f64, lane5: a.lane5 as f64, lane6: a.lane6 as f64, lane7: a.lane7 as f64 }
}

pub fn ult_f32x4_to_flagx4(a: rec.F32x4, b: rec.F32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: !(a.x >= b.x), y: !(a.y >= b.y), z: !(a.z >= b.z), w: !(a.w >= b.w) }
}

pub fn ult_i32x4_to_flagx4(a: rec.I32x4, b: rec.I32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: a.x as u32 < b.x as u32, y: a.y as u32 < b.y as u32, z: a.z as u32 < b.z as u32, w: a.w as u32 < b.w as u32 }
}

pub fn une_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: !(a.x == b.x), y: !(a.y == b.y), z: !(a.z == b.z), w: !(a.w == b.w) }
}

pub fn uno_f32x4_to_flagx4(a: rec.F32x4, b: rec.F32x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: (a.x != a.x || b.x != b.x), y: (a.y != a.y || b.y != b.y), z: (a.z != a.z || b.z != b.z), w: (a.w != a.w || b.w != b.w) }
}

pub fn uno_f64x4_to_flagx4(a: rec.F64x4, b: rec.F64x4) -> rec.Flagx4 {
    return rec.Flagx4 { x: (a.x != a.x || b.x != b.x), y: (a.y != a.y || b.y != b.y), z: (a.z != a.z || b.z != b.z), w: (a.w != a.w || b.w != b.w) }
}

pub fn at_f64x3(v: rec.F64x3, index: i32) -> f64 {
    if index == 0 {
        return v.x
    }
    if index == 1 {
        return v.y
    }
    if index == 2 {
        return v.z
    }
    return 0.0
}

pub fn at_f64x4(v: rec.F64x4, index: i32) -> f64 {
    if index == 0 {
        return v.x
    }
    if index == 1 {
        return v.y
    }
    if index == 2 {
        return v.z
    }
    if index == 3 {
        return v.w
    }
    return 0.0
}

pub fn at_f64x8(v: rec.F64x8, index: i32) -> f64 {
    if index == 0 {
        return v.lane0
    }
    if index == 1 {
        return v.lane1
    }
    if index == 2 {
        return v.lane2
    }
    if index == 3 {
        return v.lane3
    }
    if index == 4 {
        return v.lane4
    }
    if index == 5 {
        return v.lane5
    }
    if index == 6 {
        return v.lane6
    }
    if index == 7 {
        return v.lane7
    }
    return 0.0
}

pub fn at_flagx4(v: rec.Flagx4, index: i32) -> bool {
    if index == 0 {
        return v.x
    }
    if index == 1 {
        return v.y
    }
    if index == 2 {
        return v.z
    }
    if index == 3 {
        return v.w
    }
    return false
}

pub fn at_i32x8(v: rec.I32x8, index: i32) -> i32 {
    if index == 0 {
        return v.lane0
    }
    if index == 1 {
        return v.lane1
    }
    if index == 2 {
        return v.lane2
    }
    if index == 3 {
        return v.lane3
    }
    if index == 4 {
        return v.lane4
    }
    if index == 5 {
        return v.lane5
    }
    if index == 6 {
        return v.lane6
    }
    if index == 7 {
        return v.lane7
    }
    return 0
}

pub fn replace_bytex8(v: rec.Bytex8, value: u8, index: i32) -> rec.Bytex8 {
    var result = v
    if index == 0 {
        result.lane0 = value
    }
    if index == 1 {
        result.lane1 = value
    }
    if index == 2 {
        result.lane2 = value
    }
    if index == 3 {
        result.lane3 = value
    }
    if index == 4 {
        result.lane4 = value
    }
    if index == 5 {
        result.lane5 = value
    }
    if index == 6 {
        result.lane6 = value
    }
    if index == 7 {
        result.lane7 = value
    }
    return result
}

pub fn replace_f64x4(v: rec.F64x4, value: f64, index: i32) -> rec.F64x4 {
    var result = v
    if index == 0 {
        result.x = value
    }
    if index == 1 {
        result.y = value
    }
    if index == 2 {
        result.z = value
    }
    if index == 3 {
        result.w = value
    }
    return result
}

pub fn replace_f64x8(v: rec.F64x8, value: f64, index: i32) -> rec.F64x8 {
    var result = v
    if index == 0 {
        result.lane0 = value
    }
    if index == 1 {
        result.lane1 = value
    }
    if index == 2 {
        result.lane2 = value
    }
    if index == 3 {
        result.lane3 = value
    }
    if index == 4 {
        result.lane4 = value
    }
    if index == 5 {
        result.lane5 = value
    }
    if index == 6 {
        result.lane6 = value
    }
    if index == 7 {
        result.lane7 = value
    }
    return result
}

pub fn replace_i32x8(v: rec.I32x8, value: i32, index: i32) -> rec.I32x8 {
    var result = v
    if index == 0 {
        result.lane0 = value
    }
    if index == 1 {
        result.lane1 = value
    }
    if index == 2 {
        result.lane2 = value
    }
    if index == 3 {
        result.lane3 = value
    }
    if index == 4 {
        result.lane4 = value
    }
    if index == 5 {
        result.lane5 = value
    }
    if index == 6 {
        result.lane6 = value
    }
    if index == 7 {
        result.lane7 = value
    }
    return result
}

pub fn swizzle_f64x2_0_0(left: rec.F64x2, right: rec.F64x2) -> rec.F64x2 {
    return rec.F64x2 { x: left.x, y: left.x }
}

pub fn swizzle_f64x2_0_1_2_3(left: rec.F64x2, right: rec.F64x2) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.y, z: right.x, w: right.y }
}

pub fn swizzle_f64x3_0_0_0(left: rec.F64x3, right: rec.F64x3) -> rec.F64x3 {
    return rec.F64x3 { x: left.x, y: left.x, z: left.x }
}

pub fn swizzle_f64x4_0_0_0_0(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.x, z: left.x, w: left.x }
}

pub fn swizzle_f64x4_0_0_1_1(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.x, z: left.y, w: left.y }
}

pub fn swizzle_f64x4_0_1(left: rec.F64x4, right: rec.F64x4) -> rec.F64x2 {
    return rec.F64x2 { x: left.x, y: left.y }
}

pub fn swizzle_f64x4_0_1_0_1(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.y, z: left.x, w: left.y }
}

pub fn swizzle_f64x4_0_1_2_2(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.y, z: left.z, w: left.z }
}

pub fn swizzle_f64x4_0_1_4_5(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.y, z: right.x, w: right.y }
}

pub fn swizzle_f64x4_0_1_6_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.y, z: right.z, w: left.w }
}

pub fn swizzle_f64x4_0_2(left: rec.F64x4, right: rec.F64x4) -> rec.F64x2 {
    return rec.F64x2 { x: left.x, y: left.z }
}

pub fn swizzle_f64x4_0_2_4_6(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: left.z, z: right.x, w: right.z }
}

pub fn swizzle_f64x4_0_4_0_4(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: right.x, z: left.x, w: right.x }
}

pub fn swizzle_f64x4_0_4_1_5(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.x, y: right.x, z: left.y, w: right.y }
}

pub fn swizzle_f64x4_1_0_3_2(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.y, y: left.x, z: left.w, w: left.z }
}

pub fn swizzle_f64x4_1_1(left: rec.F64x4, right: rec.F64x4) -> rec.F64x2 {
    return rec.F64x2 { x: left.y, y: left.y }
}

pub fn swizzle_f64x4_1_1_1_1(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.y, y: left.y, z: left.y, w: left.y }
}

pub fn swizzle_f64x4_1_2_1_2(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.y, y: left.z, z: left.y, w: left.z }
}

pub fn swizzle_f64x4_1_2_3_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.y, y: left.z, z: left.w, w: left.w }
}

pub fn swizzle_f64x4_1_2_5_6(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.y, y: left.z, z: right.y, w: right.z }
}

pub fn swizzle_f64x4_1_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x2 {
    return rec.F64x2 { x: left.y, y: left.w }
}

pub fn swizzle_f64x4_1_3_5_7(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.y, y: left.w, z: right.y, w: right.w }
}

pub fn swizzle_f64x4_2_2_2_2(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.z, y: left.z, z: left.z, w: left.z }
}

pub fn swizzle_f64x4_2_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x2 {
    return rec.F64x2 { x: left.z, y: left.w }
}

pub fn swizzle_f64x4_2_3_0_1(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.z, y: left.w, z: left.x, w: left.y }
}

pub fn swizzle_f64x4_2_3_2_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.z, y: left.w, z: left.z, w: left.w }
}

pub fn swizzle_f64x4_2_3_3_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.z, y: left.w, z: left.w, w: left.w }
}

pub fn swizzle_f64x4_2_3_6_7(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.z, y: left.w, z: right.z, w: right.w }
}

pub fn swizzle_f64x4_2_6_3_7(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.z, y: right.z, z: left.w, w: right.w }
}

pub fn swizzle_f64x4_3_3_3_3(left: rec.F64x4, right: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: left.w, y: left.w, z: left.w, w: left.w }
}

pub fn swizzle_f64x8_0_0_0_0_0_0_0_0(left: rec.F64x8, right: rec.F64x8) -> rec.F64x8 {
    return rec.F64x8 { lane0: left.lane0, lane1: left.lane0, lane2: left.lane0, lane3: left.lane0, lane4: left.lane0, lane5: left.lane0, lane6: left.lane0, lane7: left.lane0 }
}

pub fn swizzle_flagx4_0_0_0_0(left: rec.Flagx4, right: rec.Flagx4) -> rec.Flagx4 {
    return rec.Flagx4 { x: left.x, y: left.x, z: left.x, w: left.x }
}

pub fn with_addr_addr_addr_result_1(source: rec.AddrAddrAddrResult, value: usize) -> rec.AddrAddrAddrResult {
    var result = source
    result.b = value
    return result
}

pub fn with_addr_addr_addr_result_2(source: rec.AddrAddrAddrResult, value: usize) -> rec.AddrAddrAddrResult {
    var result = source
    result.c = value
    return result
}

pub fn with_bounds2f_1(source: rec.Bounds2f, value: f64) -> rec.Bounds2f {
    var result = source
    result.y_min = value
    return result
}

pub fn with_bounds2f_2(source: rec.Bounds2f, value: f64) -> rec.Bounds2f {
    var result = source
    result.x_max = value
    return result
}

pub fn with_bounds2f_3(source: rec.Bounds2f, value: f64) -> rec.Bounds2f {
    var result = source
    result.y_max = value
    return result
}

pub fn with_bounds3f_1(source: rec.Bounds3f, value: rec.Vec3f) -> rec.Bounds3f {
    var result = source
    result.hi = value
    return result
}

pub fn with_bsdfsample_0(source: rec.BSDFSample, value: rec.F64x4) -> rec.BSDFSample {
    var result = source
    result.f = value
    return result
}

pub fn with_bsdfsample_1(source: rec.BSDFSample, value: rec.Vec3f) -> rec.BSDFSample {
    var result = source
    result.wi = value
    return result
}

pub fn with_bsdfsample_2(source: rec.BSDFSample, value: f64) -> rec.BSDFSample {
    var result = source
    result.pdf = value
    return result
}

pub fn with_bsdfsample_3(source: rec.BSDFSample, value: i32) -> rec.BSDFSample {
    var result = source
    result.flags = value
    return result
}

pub fn with_bsdfsample_4(source: rec.BSDFSample, value: f64) -> rec.BSDFSample {
    var result = source
    result.eta = value
    return result
}

pub fn with_camera_sample_1(source: rec.CameraSample, value: f64) -> rec.CameraSample {
    var result = source
    result.weight = value
    return result
}

pub fn with_camera_sample_2(source: rec.CameraSample, value: f64) -> rec.CameraSample {
    var result = source
    result.time = value
    return result
}

pub fn with_camera_sample_3(source: rec.CameraSample, value: rec.Vec2f) -> rec.CameraSample {
    var result = source
    result.lens = value
    return result
}

pub fn with_direction_cone_1(source: rec.DirectionCone, value: f64) -> rec.DirectionCone {
    var result = source
    result.cos_theta = value
    return result
}

pub fn with_f64_f64_f64_result_1(source: rec.F64F64F64Result, value: f64) -> rec.F64F64F64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_f64_f64_f64_result_2(source: rec.F64F64F64Result, value: f64) -> rec.F64F64F64Result {
    var result = source
    result.c = value
    return result
}

pub fn with_f64_f64_result_1(source: rec.F64F64Result, value: f64) -> rec.F64F64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_f64_i64_result_1(source: rec.F64I64Result, value: i64) -> rec.F64I64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_f64x2_1(source: rec.F64x2, value: f64) -> rec.F64x2 {
    var result = source
    result.y = value
    return result
}

pub fn with_f64x3_1(source: rec.F64x3, value: f64) -> rec.F64x3 {
    var result = source
    result.y = value
    return result
}

pub fn with_f64x3_2(source: rec.F64x3, value: f64) -> rec.F64x3 {
    var result = source
    result.z = value
    return result
}

pub fn with_f64x4_0(source: rec.F64x4, value: f64) -> rec.F64x4 {
    var result = source
    result.x = value
    return result
}

pub fn with_f64x4_1(source: rec.F64x4, value: f64) -> rec.F64x4 {
    var result = source
    result.y = value
    return result
}

pub fn with_f64x4_2(source: rec.F64x4, value: f64) -> rec.F64x4 {
    var result = source
    result.z = value
    return result
}

pub fn with_f64x4_3(source: rec.F64x4, value: f64) -> rec.F64x4 {
    var result = source
    result.w = value
    return result
}

pub fn with_f64x8_0(source: rec.F64x8, value: f64) -> rec.F64x8 {
    var result = source
    result.lane0 = value
    return result
}

pub fn with_film_options_1(source: rec.FilmOptions, value: usize) -> rec.FilmOptions {
    var result = source
    result.color_space = value
    return result
}

pub fn with_film_options_2(source: rec.FilmOptions, value: i32) -> rec.FilmOptions {
    var result = source
    result.n_buckets = value
    return result
}

pub fn with_film_options_3(source: rec.FilmOptions, value: f64) -> rec.FilmOptions {
    var result = source
    result.wavelength_min = value
    return result
}

pub fn with_film_options_4(source: rec.FilmOptions, value: f64) -> rec.FilmOptions {
    var result = source
    result.wavelength_max = value
    return result
}

pub fn with_flagx4_0(source: rec.Flagx4, value: bool) -> rec.Flagx4 {
    var result = source
    result.x = value
    return result
}

pub fn with_flagx4_1(source: rec.Flagx4, value: bool) -> rec.Flagx4 {
    var result = source
    result.y = value
    return result
}

pub fn with_flagx4_2(source: rec.Flagx4, value: bool) -> rec.Flagx4 {
    var result = source
    result.z = value
    return result
}

pub fn with_flagx4_3(source: rec.Flagx4, value: bool) -> rec.Flagx4 {
    var result = source
    result.w = value
    return result
}

pub fn with_frame_1(source: rec.Frame, value: rec.Vec3f) -> rec.Frame {
    var result = source
    result.y = value
    return result
}

pub fn with_frame_2(source: rec.Frame, value: rec.Vec3f) -> rec.Frame {
    var result = source
    result.z = value
    return result
}

pub fn with_i32_f64_result_1(source: rec.I32F64Result, value: f64) -> rec.I32F64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_i32_i32_addr_addr_addr_addr_result_0(source: rec.I32I32AddrAddrAddrAddrResult, value: i32) -> rec.I32I32AddrAddrAddrAddrResult {
    var result = source
    result.part0 = value
    return result
}

pub fn with_i32_i32_addr_addr_addr_addr_result_1(source: rec.I32I32AddrAddrAddrAddrResult, value: i32) -> rec.I32I32AddrAddrAddrAddrResult {
    var result = source
    result.part1 = value
    return result
}

pub fn with_i32_i32_addr_addr_addr_addr_result_2(source: rec.I32I32AddrAddrAddrAddrResult, value: usize) -> rec.I32I32AddrAddrAddrAddrResult {
    var result = source
    result.part2 = value
    return result
}

pub fn with_i32_i32_addr_addr_addr_addr_result_3(source: rec.I32I32AddrAddrAddrAddrResult, value: usize) -> rec.I32I32AddrAddrAddrAddrResult {
    var result = source
    result.part3 = value
    return result
}

pub fn with_i32_i32_addr_addr_addr_addr_result_4(source: rec.I32I32AddrAddrAddrAddrResult, value: usize) -> rec.I32I32AddrAddrAddrAddrResult {
    var result = source
    result.part4 = value
    return result
}

pub fn with_i32_i32_addr_addr_addr_addr_result_5(source: rec.I32I32AddrAddrAddrAddrResult, value: usize) -> rec.I32I32AddrAddrAddrAddrResult {
    var result = source
    result.part5 = value
    return result
}

pub fn with_i32_i32_f64_result_1(source: rec.I32I32F64Result, value: i32) -> rec.I32I32F64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_i32_i32_f64_result_2(source: rec.I32I32F64Result, value: f64) -> rec.I32I32F64Result {
    var result = source
    result.c = value
    return result
}

pub fn with_i32_i32_result_1(source: rec.I32I32Result, value: i32) -> rec.I32I32Result {
    var result = source
    result.b = value
    return result
}

pub fn with_i32x4_0(source: rec.I32x4, value: i32) -> rec.I32x4 {
    var result = source
    result.x = value
    return result
}

pub fn with_i32x4_1(source: rec.I32x4, value: i32) -> rec.I32x4 {
    var result = source
    result.y = value
    return result
}

pub fn with_i32x4_2(source: rec.I32x4, value: i32) -> rec.I32x4 {
    var result = source
    result.z = value
    return result
}

pub fn with_i32x4_3(source: rec.I32x4, value: i32) -> rec.I32x4 {
    var result = source
    result.w = value
    return result
}

pub fn with_i32x8_0(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane0 = value
    return result
}

pub fn with_i32x8_1(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane1 = value
    return result
}

pub fn with_i32x8_2(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane2 = value
    return result
}

pub fn with_i32x8_3(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane3 = value
    return result
}

pub fn with_i32x8_4(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane4 = value
    return result
}

pub fn with_i32x8_5(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane5 = value
    return result
}

pub fn with_i32x8_6(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane6 = value
    return result
}

pub fn with_i32x8_7(source: rec.I32x8, value: i32) -> rec.I32x8 {
    var result = source
    result.lane7 = value
    return result
}

pub fn with_i64_f64_i32_result_1(source: rec.I64F64I32Result, value: f64) -> rec.I64F64I32Result {
    var result = source
    result.b = value
    return result
}

pub fn with_i64_f64_i32_result_2(source: rec.I64F64I32Result, value: i32) -> rec.I64F64I32Result {
    var result = source
    result.c = value
    return result
}

pub fn with_i64_i32_i32_result_1(source: rec.I64I32I32Result, value: i32) -> rec.I64I32I32Result {
    var result = source
    result.b = value
    return result
}

pub fn with_i64_i32_i32_result_2(source: rec.I64I32I32Result, value: i32) -> rec.I64I32I32Result {
    var result = source
    result.c = value
    return result
}

pub fn with_image_coordinates_0(source: rec.ImageCoordinates, value: f64) -> rec.ImageCoordinates {
    var result = source
    result.u = value
    return result
}

pub fn with_image_coordinates_1(source: rec.ImageCoordinates, value: f64) -> rec.ImageCoordinates {
    var result = source
    result.v = value
    return result
}

pub fn with_image_coordinates_2(source: rec.ImageCoordinates, value: f64) -> rec.ImageCoordinates {
    var result = source
    result.dudx = value
    return result
}

pub fn with_image_coordinates_3(source: rec.ImageCoordinates, value: f64) -> rec.ImageCoordinates {
    var result = source
    result.dvdx = value
    return result
}

pub fn with_image_coordinates_4(source: rec.ImageCoordinates, value: f64) -> rec.ImageCoordinates {
    var result = source
    result.dudy = value
    return result
}

pub fn with_image_coordinates_5(source: rec.ImageCoordinates, value: f64) -> rec.ImageCoordinates {
    var result = source
    result.dvdy = value
    return result
}

pub fn with_interval_1(source: rec.Interval, value: f64) -> rec.Interval {
    var result = source
    result.hi = value
    return result
}

pub fn with_light_bounds_0(source: rec.LightBounds, value: rec.Bounds3f) -> rec.LightBounds {
    var result = source
    result.bounds = value
    return result
}

pub fn with_light_bounds_0_0_0(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.bounds.lo.x = value
    return result
}

pub fn with_light_bounds_0_0_1(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.bounds.lo.y = value
    return result
}

pub fn with_light_bounds_0_0_2(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.bounds.lo.z = value
    return result
}

pub fn with_light_bounds_0_1_0(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.bounds.hi.x = value
    return result
}

pub fn with_light_bounds_0_1_1(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.bounds.hi.y = value
    return result
}

pub fn with_light_bounds_0_1_2(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.bounds.hi.z = value
    return result
}

pub fn with_light_bounds_1(source: rec.LightBounds, value: rec.Vec3f) -> rec.LightBounds {
    var result = source
    result.direction = value
    return result
}

pub fn with_light_bounds_2(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.flux = value
    return result
}

pub fn with_light_bounds_3(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.cos_theta_o = value
    return result
}

pub fn with_light_bounds_4(source: rec.LightBounds, value: f64) -> rec.LightBounds {
    var result = source
    result.cos_theta_e = value
    return result
}

pub fn with_light_bounds_5(source: rec.LightBounds, value: i32) -> rec.LightBounds {
    var result = source
    result.two_sided = value
    return result
}

pub fn with_light_li_sample_0(source: rec.LightLiSample, value: rec.F64x4) -> rec.LightLiSample {
    var result = source
    result.radiance = value
    return result
}

pub fn with_light_li_sample_1(source: rec.LightLiSample, value: rec.Vec3f) -> rec.LightLiSample {
    var result = source
    result.wi = value
    return result
}

pub fn with_light_li_sample_2(source: rec.LightLiSample, value: f64) -> rec.LightLiSample {
    var result = source
    result.pdf = value
    return result
}

pub fn with_light_li_sample_3(source: rec.LightLiSample, value: rec.Vec3f) -> rec.LightLiSample {
    var result = source
    result.point = value
    return result
}

pub fn with_light_li_sample_4(source: rec.LightLiSample, value: i32) -> rec.LightLiSample {
    var result = source
    result.is_delta = value
    return result
}

pub fn with_light_li_sample_5(source: rec.LightLiSample, value: i32) -> rec.LightLiSample {
    var result = source
    result.valid = value
    return result
}

pub fn with_linear_bvhnode_1(source: rec.LinearBVHNode, value: i32) -> rec.LinearBVHNode {
    var result = source
    result.offset = value
    return result
}

pub fn with_lml_mipmap_0(source: rec.LmlMIPMap, value: i32) -> rec.LmlMIPMap {
    var result = source
    result.n_levels = value
    return result
}

pub fn with_lml_mipmap_1(source: rec.LmlMIPMap, value: i32) -> rec.LmlMIPMap {
    var result = source
    result.wrap_mode = value
    return result
}

pub fn with_lml_mipmap_2(source: rec.LmlMIPMap, value: i32) -> rec.LmlMIPMap {
    var result = source
    result.filter_mode = value
    return result
}

pub fn with_lml_mipmap_4(source: rec.LmlMIPMap, value: usize) -> rec.LmlMIPMap {
    var result = source
    result.levels = value
    return result
}

pub fn with_majorant_seg_1(source: rec.MajorantSeg, value: f64) -> rec.MajorantSeg {
    var result = source
    result.t_max = value
    return result
}

pub fn with_majorant_seg_2(source: rec.MajorantSeg, value: rec.F64x4) -> rec.MajorantSeg {
    var result = source
    result.sigma_maj = value
    return result
}

pub fn with_majorant_seg_3(source: rec.MajorantSeg, value: i32) -> rec.MajorantSeg {
    var result = source
    result.valid = value
    return result
}

pub fn with_mbvh8_node_1(source: rec.MBVH8Node, value: i64) -> rec.MBVH8Node {
    var result = source
    result.valid_mask_f = value
    return result
}

pub fn with_mbvh8_node_7_0(source: rec.MBVH8Node, value: i32) -> rec.MBVH8Node {
    var result = source
    result.child_idx.item0 = value
    return result
}

pub fn with_mbvh8_node_8_0(source: rec.MBVH8Node, value: i16) -> rec.MBVH8Node {
    var result = source
    result.child_meta.item0 = value
    return result
}

pub fn with_medium_props_1(source: rec.MediumProps, value: rec.F64x4) -> rec.MediumProps {
    var result = source
    result.sigma_s = value
    return result
}

pub fn with_medium_props_2(source: rec.MediumProps, value: rec.F64x4) -> rec.MediumProps {
    var result = source
    result.le = value
    return result
}

pub fn with_medium_props_3(source: rec.MediumProps, value: f64) -> rec.MediumProps {
    var result = source
    result.phase_g = value
    return result
}

pub fn with_mltbootstrap_1(source: rec.MLTBootstrap, value: usize) -> rec.MLTBootstrap {
    var result = source
    result.aliases = value
    return result
}

pub fn with_mltbootstrap_2(source: rec.MLTBootstrap, value: i32) -> rec.MLTBootstrap {
    var result = source
    result.count = value
    return result
}

pub fn with_param_weight_1(source: rec.ParamWeight, value: f64) -> rec.ParamWeight {
    var result = source
    result.weight0 = value
    return result
}

pub fn with_param_weight_2(source: rec.ParamWeight, value: f64) -> rec.ParamWeight {
    var result = source
    result.weight1 = value
    return result
}

pub fn with_pbrt_image_2(source: rec.PbrtImage, value: i32) -> rec.PbrtImage {
    var result = source
    result.channels = value
    return result
}

pub fn with_pbrt_image_6(source: rec.PbrtImage, value: usize) -> rec.PbrtImage {
    var result = source
    result.pixels = value
    return result
}

pub fn with_pbrt_light_0(source: rec.PbrtLight, value: i32) -> rec.PbrtLight {
    var result = source
    result.kind = value
    return result
}

pub fn with_pbrt_light_2(source: rec.PbrtLight, value: rec.Vec3f) -> rec.PbrtLight {
    var result = source
    result.rgb = value
    return result
}

pub fn with_pbrt_light_3(source: rec.PbrtLight, value: f64) -> rec.PbrtLight {
    var result = source
    result.scale = value
    return result
}

pub fn with_pbrt_ray_diff_1(source: rec.PbrtRayDiff, value: rec.Vec3f) -> rec.PbrtRayDiff {
    var result = source
    result.ry_origin = value
    return result
}

pub fn with_pbrt_ray_diff_1_1(source: rec.PbrtRayDiff, value: f64) -> rec.PbrtRayDiff {
    var result = source
    result.ry_origin.y = value
    return result
}

pub fn with_pbrt_ray_diff_2(source: rec.PbrtRayDiff, value: rec.Vec3f) -> rec.PbrtRayDiff {
    var result = source
    result.rx_direction = value
    return result
}

pub fn with_pbrt_ray_diff_2_2(source: rec.PbrtRayDiff, value: f64) -> rec.PbrtRayDiff {
    var result = source
    result.rx_direction.z = value
    return result
}

pub fn with_pbrt_ray_diff_3(source: rec.PbrtRayDiff, value: rec.Vec3f) -> rec.PbrtRayDiff {
    var result = source
    result.ry_direction = value
    return result
}

pub fn with_pbrt_tri_mesh_2(source: rec.PbrtTriMesh, value: usize) -> rec.PbrtTriMesh {
    var result = source
    result.positions = value
    return result
}

pub fn with_pbrt_tri_mesh_5(source: rec.PbrtTriMesh, value: usize) -> rec.PbrtTriMesh {
    var result = source
    result.indices = value
    return result
}

pub fn with_plsample_1(source: rec.PLSample, value: f64) -> rec.PLSample {
    var result = source
    result.density = value
    return result
}

pub fn with_portal_1(source: rec.Portal, value: rec.Frame) -> rec.Portal {
    var result = source
    result.frame = value
    return result
}

pub fn with_portal_2(source: rec.Portal, value: usize) -> rec.Portal {
    var result = source
    result.rgb = value
    return result
}

pub fn with_portal_3(source: rec.Portal, value: usize) -> rec.Portal {
    var result = source
    result.summed_area_table = value
    return result
}

pub fn with_portal_dir_1(source: rec.PortalDir, value: f64) -> rec.PortalDir {
    var result = source
    result.jacobian = value
    return result
}

pub fn with_portal_map_0_0(source: rec.PortalMap, value: f64) -> rec.PortalMap {
    var result = source
    result.uv.x = value
    return result
}

pub fn with_portal_map_0_1(source: rec.PortalMap, value: f64) -> rec.PortalMap {
    var result = source
    result.uv.y = value
    return result
}

pub fn with_portal_map_1(source: rec.PortalMap, value: f64) -> rec.PortalMap {
    var result = source
    result.jacobian = value
    return result
}

pub fn with_portal_sample_1(source: rec.PortalSample, value: f64) -> rec.PortalSample {
    var result = source
    result.pdf = value
    return result
}

pub fn with_portal_sample_2_0(source: rec.PortalSample, value: f64) -> rec.PortalSample {
    var result = source
    result.radiance.x = value
    return result
}

pub fn with_portal_sample_2_1(source: rec.PortalSample, value: f64) -> rec.PortalSample {
    var result = source
    result.radiance.y = value
    return result
}

pub fn with_portal_sample_2_2(source: rec.PortalSample, value: f64) -> rec.PortalSample {
    var result = source
    result.radiance.z = value
    return result
}

pub fn with_power_alias_1(source: rec.PowerAlias, value: usize) -> rec.PowerAlias {
    var result = source
    result.thresholds = value
    return result
}

pub fn with_power_alias_2(source: rec.PowerAlias, value: usize) -> rec.PowerAlias {
    var result = source
    result.indices = value
    return result
}

pub fn with_power_alias_3(source: rec.PowerAlias, value: f64) -> rec.PowerAlias {
    var result = source
    result.sum = value
    return result
}

pub fn with_quadric_roots_0(source: rec.QuadricRoots, value: rec.Vec3f) -> rec.QuadricRoots {
    var result = source
    result.origin = value
    return result
}

pub fn with_quadric_roots_1(source: rec.QuadricRoots, value: rec.Vec3f) -> rec.QuadricRoots {
    var result = source
    result.direction = value
    return result
}

pub fn with_quadric_roots_2(source: rec.QuadricRoots, value: f64) -> rec.QuadricRoots {
    var result = source
    result.t0 = value
    return result
}

pub fn with_quadric_roots_3(source: rec.QuadricRoots, value: f64) -> rec.QuadricRoots {
    var result = source
    result.t1 = value
    return result
}

pub fn with_quadric_roots_4(source: rec.QuadricRoots, value: bool) -> rec.QuadricRoots {
    var result = source
    result.retry = value
    return result
}

pub fn with_quadric_roots_5(source: rec.QuadricRoots, value: bool) -> rec.QuadricRoots {
    var result = source
    result.valid = value
    return result
}

pub fn with_ray_1(source: rec.Ray, value: rec.Vec3f) -> rec.Ray {
    var result = source
    result.direction = value
    return result
}

pub fn with_ray_2(source: rec.Ray, value: f64) -> rec.Ray {
    var result = source
    result.time = value
    return result
}

pub fn with_ray_3(source: rec.Ray, value: i32) -> rec.Ray {
    var result = source
    result.medium = value
    return result
}

pub fn with_realistic_camera_wi_sample_0(source: rec.RealisticCameraWiSample, value: f64) -> rec.RealisticCameraWiSample {
    var result = source
    result.we = value
    return result
}

pub fn with_realistic_camera_wi_sample_1(source: rec.RealisticCameraWiSample, value: rec.Vec3f) -> rec.RealisticCameraWiSample {
    var result = source
    result.wi = value
    return result
}

pub fn with_realistic_camera_wi_sample_2(source: rec.RealisticCameraWiSample, value: f64) -> rec.RealisticCameraWiSample {
    var result = source
    result.pdf = value
    return result
}

pub fn with_realistic_camera_wi_sample_3(source: rec.RealisticCameraWiSample, value: rec.Vec3f) -> rec.RealisticCameraWiSample {
    var result = source
    result.p_lens = value
    return result
}

pub fn with_realistic_camera_wi_sample_4(source: rec.RealisticCameraWiSample, value: rec.Vec2f) -> rec.RealisticCameraWiSample {
    var result = source
    result.p_raster = value
    return result
}

pub fn with_realistic_camera_wi_sample_5(source: rec.RealisticCameraWiSample, value: i32) -> rec.RealisticCameraWiSample {
    var result = source
    result.valid = value
    return result
}

pub fn with_rect_angles_0(source: rec.RectAngles, value: f64) -> rec.RectAngles {
    var result = source
    result.gamma0 = value
    return result
}

pub fn with_rect_angles_1(source: rec.RectAngles, value: f64) -> rec.RectAngles {
    var result = source
    result.gamma1 = value
    return result
}

pub fn with_rect_angles_2(source: rec.RectAngles, value: f64) -> rec.RectAngles {
    var result = source
    result.gamma2 = value
    return result
}

pub fn with_rect_angles_3(source: rec.RectAngles, value: f64) -> rec.RectAngles {
    var result = source
    result.gamma3 = value
    return result
}

pub fn with_rect_angles_4(source: rec.RectAngles, value: f64) -> rec.RectAngles {
    var result = source
    result.b0 = value
    return result
}

pub fn with_rect_angles_5(source: rec.RectAngles, value: f64) -> rec.RectAngles {
    var result = source
    result.b1 = value
    return result
}

pub fn with_rgbsigmoid_poly_1(source: rec.RGBSigmoidPoly, value: f64) -> rec.RGBSigmoidPoly {
    var result = source
    result.b = value
    return result
}

pub fn with_rgbsigmoid_poly_2(source: rec.RGBSigmoidPoly, value: f64) -> rec.RGBSigmoidPoly {
    var result = source
    result.c = value
    return result
}

pub fn with_sampled_wavelengths_0(source: rec.SampledWavelengths, value: rec.F64x4) -> rec.SampledWavelengths {
    var result = source
    result.lambda = value
    return result
}

pub fn with_sampled_wavelengths_1(source: rec.SampledWavelengths, value: rec.F64x4) -> rec.SampledWavelengths {
    var result = source
    result.density = value
    return result
}

pub fn with_slab_res_1(source: rec.SlabRes, value: rec.F64x8) -> rec.SlabRes {
    var result = source
    result.t_near = value
    return result
}

pub fn with_sppmdeposit_1(source: rec.SPPMDeposit, value: rec.Vec3f) -> rec.SPPMDeposit {
    var result = source
    result.value = value
    return result
}

pub fn with_surface_interaction_1(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.error = value
    return result
}

pub fn with_surface_interaction_11(source: rec.SurfaceInteraction, value: i32) -> rec.SurfaceInteraction {
    var result = source
    result.mesh = value
    return result
}

pub fn with_surface_interaction_13(source: rec.SurfaceInteraction, value: i32) -> rec.SurfaceInteraction {
    var result = source
    result.inside = value
    return result
}

pub fn with_surface_interaction_14(source: rec.SurfaceInteraction, value: i32) -> rec.SurfaceInteraction {
    var result = source
    result.outside = value
    return result
}

pub fn with_surface_interaction_15(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.dndu = value
    return result
}

pub fn with_surface_interaction_16(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.dndv = value
    return result
}

pub fn with_surface_interaction_2(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.wo = value
    return result
}

pub fn with_surface_interaction_3(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.normal = value
    return result
}

pub fn with_surface_interaction_4(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.shading_normal = value
    return result
}

pub fn with_surface_interaction_5(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.dpdu = value
    return result
}

pub fn with_surface_interaction_6(source: rec.SurfaceInteraction, value: rec.Vec3f) -> rec.SurfaceInteraction {
    var result = source
    result.dpdv = value
    return result
}

pub fn with_surface_interaction_8(source: rec.SurfaceInteraction, value: f64) -> rec.SurfaceInteraction {
    var result = source
    result.t = value
    return result
}

pub fn with_texture_diffs_1(source: rec.TextureDiffs, value: rec.Vec3f) -> rec.TextureDiffs {
    var result = source
    result.dpdx = value
    return result
}

pub fn with_texture_diffs_2(source: rec.TextureDiffs, value: rec.Vec3f) -> rec.TextureDiffs {
    var result = source
    result.dpdy = value
    return result
}

pub fn with_texture_diffs_flag_result_1(source: rec.TextureDiffsFlagResult, value: bool) -> rec.TextureDiffsFlagResult {
    var result = source
    result.flag = value
    return result
}

pub fn with_transform_1(source: rec.Transform, value: rec.SquareMatrix4) -> rec.Transform {
    var result = source
    result.inverse = value
    return result
}

pub fn with_trowbridge_reitz_1(source: rec.TrowbridgeReitz, value: f64) -> rec.TrowbridgeReitz {
    var result = source
    result.alpha_y = value
    return result
}

pub fn with_v4_pair_1(source: rec.V4Pair, value: rec.F64x4) -> rec.V4Pair {
    var result = source
    result.hi = value
    return result
}

pub fn with_vec2f_0(source: rec.Vec2f, value: f64) -> rec.Vec2f {
    var result = source
    result.x = value
    return result
}

pub fn with_vec2f_1(source: rec.Vec2f, value: f64) -> rec.Vec2f {
    var result = source
    result.y = value
    return result
}

pub fn with_vec2f_f64_result_1(source: rec.Vec2fF64Result, value: f64) -> rec.Vec2fF64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_vec3f_0(source: rec.Vec3f, value: f64) -> rec.Vec3f {
    var result = source
    result.x = value
    return result
}

pub fn with_vec3f_1(source: rec.Vec3f, value: f64) -> rec.Vec3f {
    var result = source
    result.y = value
    return result
}

pub fn with_vec3f_2(source: rec.Vec3f, value: f64) -> rec.Vec3f {
    var result = source
    result.z = value
    return result
}

pub fn with_vec3f_array3_1(source: rec.Vec3fArray3, value: rec.Vec3f) -> rec.Vec3fArray3 {
    var result = source
    result.item1 = value
    return result
}

pub fn with_vec3f_array3_2(source: rec.Vec3fArray3, value: rec.Vec3f) -> rec.Vec3fArray3 {
    var result = source
    result.item2 = value
    return result
}

pub fn with_vec3f_f64_result_1(source: rec.Vec3fF64Result, value: f64) -> rec.Vec3fF64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_vec3f_vec2f_f64_result_1(source: rec.Vec3fVec2fF64Result, value: rec.Vec2f) -> rec.Vec3fVec2fF64Result {
    var result = source
    result.b = value
    return result
}

pub fn with_vec3f_vec2f_f64_result_2(source: rec.Vec3fVec2fF64Result, value: f64) -> rec.Vec3fVec2fF64Result {
    var result = source
    result.c = value
    return result
}

pub fn with_vec3f_vec3f_result_1(source: rec.Vec3fVec3fResult, value: rec.Vec3f) -> rec.Vec3fVec3fResult {
    var result = source
    result.b = value
    return result
}
