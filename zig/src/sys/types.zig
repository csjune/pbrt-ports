// zig/src/sys/types.zig — Dual-precision primitive types, SIMD vectors, bit casts, half-float.
const std = @import("std");
const build_options = @import("build_options");

pub const float_as_double: bool = build_options.float_as_double;

pub const Float = if (float_as_double) f64 else f32;
pub const FloatBits = if (float_as_double) u64 else u32;

pub const f32x4 = @Vector(4, f32);
pub const f32x8 = @Vector(8, f32);
pub const i32x4 = @Vector(4, i32);
pub const i32x8 = @Vector(8, i32);
pub const u32x4 = @Vector(4, u32);
pub const u32x8 = @Vector(8, u32);
pub const f64x4 = @Vector(4, f64);
pub const f64x8 = @Vector(8, f64);
pub const i64x4 = @Vector(4, i64);
pub const i64x8 = @Vector(8, i64);
pub const u64x4 = @Vector(4, u64);
pub const u64x8 = @Vector(8, u64);

pub const Float4 = @Vector(4, Float);
pub const Float8 = @Vector(8, Float);
pub const FloatMask4 = @Vector(4, bool);
pub const FloatMask8 = @Vector(8, bool);

pub const pi: Float = 3.14159265358979323846;
pub const inv_pi: Float = 0.31830988618379067154;
pub const inv_2pi: Float = 0.15915494309189533577;
pub const inv_4pi: Float = 0.07957747154594766788;
pub const pi_over_2: Float = 1.57079632679489661923;
pub const pi_over_4: Float = 0.78539816339744830961;
pub const sqrt2: Float = 1.41421356237309504880;
// v4 rounds ShadowEpsilon to binary32, then subtracts it in Float.
pub const shadow_eps: Float = @as(f32, 1e-4);
pub const one_minus_eps: Float = if (float_as_double) 0x1.fffffffffffffp-1 else 0x1.fffffep-1;
pub const inf: Float = std.math.inf(Float);
pub const nan: Float = std.math.nan(Float);
pub const float_min: Float = std.math.floatMin(Float);
pub const float_max: Float = std.math.floatMax(Float);
pub const machine_eps: Float = std.math.floatEps(Float) * 0.5;

pub const pi_d: f64 = 3.14159265358979323846264338327950288;
pub const inv_pi_d: f64 = 0.31830988618379067153776752674502872;
pub const inf_d: f64 = std.math.inf(f64);
pub const nan_d: f64 = std.math.nan(f64);

pub inline fn f32ToU32(x: f32) u32 {
    return @bitCast(x);
}

pub inline fn u32ToF32(u: u32) f32 {
    return @bitCast(u);
}

pub inline fn f64ToU64(x: f64) u64 {
    return @bitCast(x);
}

pub inline fn u64ToF64(u: u64) f64 {
    return @bitCast(u);
}

pub inline fn floatToBits(x: Float) FloatBits {
    return @bitCast(x);
}

pub inline fn bitsToFloat(u: FloatBits) Float {
    return @bitCast(u);
}

/// IEEE-754 binary16 (half) <-> binary32 (float).
/// Uses native f16 hardware conversion (F16C / NEON) with round-to-nearest-even.
pub inline fn halfToF32(h: u16) f32 {
    const hf: f16 = @bitCast(h);
    return @floatCast(hf);
}

pub inline fn f32ToHalf(f: f32) u16 {
    const hf: f16 = @floatCast(f);
    return @bitCast(hf);
}

pub inline fn fmin(a: Float, b: Float) Float {
    return if (a < b) a else b;
}

pub inline fn fmax(a: Float, b: Float) Float {
    return if (a > b) a else b;
}

pub inline fn fclamp(x: Float, lo: Float, hi: Float) Float {
    return if (x < lo) lo else if (x > hi) hi else x;
}

pub inline fn flerp(t: Float, a: Float, b: Float) Float {
    return (1.0 - t) * a + t * b;
}

pub inline fn fsqr(x: Float) Float {
    return x * x;
}

pub inline fn f32Min(a: f32, b: f32) f32 {
    return if (a < b) a else b;
}

pub inline fn f32Max(a: f32, b: f32) f32 {
    return if (a > b) a else b;
}

pub inline fn f32Clamp(x: f32, lo: f32, hi: f32) f32 {
    return if (x < lo) lo else if (x > hi) hi else x;
}

pub inline fn f32Lerp(t: f32, a: f32, b: f32) f32 {
    return (1.0 - t) * a + t * b;
}

pub inline fn f64Min(a: f64, b: f64) f64 {
    return if (a < b) a else b;
}

pub inline fn f64Max(a: f64, b: f64) f64 {
    return if (a > b) a else b;
}

pub inline fn f64Clamp(x: f64, lo: f64, hi: f64) f64 {
    return if (x < lo) lo else if (x > hi) hi else x;
}

pub inline fn f64Lerp(t: f64, a: f64, b: f64) f64 {
    return (1.0 - t) * a + t * b;
}
