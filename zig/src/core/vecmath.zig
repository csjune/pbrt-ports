// zig/src/core/vecmath.zig — Vector/Matrix Math, Bounds, Frame, Ray, SurfaceInteraction,
// PCG32 RNG, MurmurHash64A, Morton/Permutations, Interval Search, Compensated Ops.
// Exact pbrt-v4 & c/ parity (both FP32 and FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");

pub const Float = types.Float;
pub const FloatBits = types.FloatBits;
pub const Float4 = types.Float4;

// ============================================================================
// 1. Float Bit & Error Helpers
// ============================================================================

pub inline fn gamma(n: i32) Float {
    const nf: Float = @floatFromInt(n);
    return (nf * types.machine_eps) / (1.0 - nf * types.machine_eps);
}

pub inline fn nextFloatUp(v_in: Float) Float {
    var v = v_in;
    if (m.cfIsinf(v) and v > 0.0) return v;
    if (v == -0.0) v = 0.0;
    var ui = types.floatToBits(v);
    if (v >= 0.0) ui += 1 else ui -= 1;
    return types.bitsToFloat(ui);
}

pub inline fn nextFloatDown(v_in: Float) Float {
    var v = v_in;
    if (m.cfIsinf(v) and v < 0.0) return v;
    if (v == 0.0) v = -0.0;
    var ui = types.floatToBits(v);
    if (v > 0.0) ui -= 1 else ui += 1;
    return types.bitsToFloat(ui);
}

pub inline fn safeDiv(a: Float, b: Float) Float {
    return if (b == 0.0) 0.0 else a / b;
}

pub const geometry_limit: Float = if (types.float_as_double) 0x1p98 else 0x1p30;

pub inline fn geometryScale(magnitude: Float) Float {
    if (magnitude == 0 or (magnitude >= 1 / geometry_limit and magnitude <= geometry_limit)) return 1;
    const fraction = if (types.float_as_double) 52 else 23;
    return @max(std.math.floatMin(Float), types.bitsToFloat((types.floatToBits(magnitude) >> fraction) << fraction));
}

const Scaled = struct { mantissa: Float, exponent: i32 };

fn scaledDet(a: Float, b: Float, c: Float, d: Float) Scaled {
    const ma = std.math.frexp(a);
    const mb = std.math.frexp(b);
    const mc = std.math.frexp(c);
    const md = std.math.frexp(d);
    const left: i32 = if (a != 0 and b != 0) ma.exponent + mb.exponent else -8192;
    const right: i32 = if (c != 0 and d != 0) mc.exponent + md.exponent else -8192;
    const common = @max(left, right);
    const v = std.math.frexp(diffOfProducts(m.cfLdexp(ma.significand, left - common), mb.significand, m.cfLdexp(mc.significand, right - common), md.significand));
    return .{ .mantissa = v.significand, .exponent = if (v.significand == 0) -8192 else common + v.exponent };
}

pub inline fn radians(deg: Float) Float {
    return deg * (types.pi / 180.0);
}

pub inline fn degrees(rad: Float) Float {
    return rad * (180.0 / types.pi);
}

pub inline fn diffOfProducts(a: Float, b: Float, c: Float, d: Float) Float {
    const cd = c * d;
    const dop = m.cfFma(a, b, -cd);
    const err = m.cfFma(-c, d, cd);
    return dop + err;
}

pub inline fn diffOfProductsD(a: f64, b: f64, c: f64, d: f64) f64 {
    const cd = c * d;
    const dop = m.fma(a, b, -cd);
    const err = m.fma(-c, d, cd);
    return dop + err;
}

pub inline fn sumOfProducts(a: Float, b: Float, c: Float, d: Float) Float {
    const cd = c * d;
    const sop = m.cfFma(a, b, cd);
    const err = m.cfFma(c, d, -cd);
    return sop + err;
}

pub inline fn poly2(t: Float, c0: Float, c1: Float, c2: Float) Float {
    return m.cfFma(t, m.cfFma(t, c2, c1), c0);
}

pub inline fn poly3(t: Float, c0: Float, c1: Float, c2: Float, c3: Float) Float {
    return m.cfFma(t, m.cfFma(t, m.cfFma(t, c3, c2), c1), c0);
}

pub inline fn poly4(t: Float, c0: Float, c1: Float, c2: Float, c3: Float, c4: Float) Float {
    return m.cfFma(t, m.cfFma(t, m.cfFma(t, m.cfFma(t, c4, c3), c2), c1), c0);
}

pub inline fn besselI0(x: Float) Float {
    var val: Float = 0.0;
    var x2i: Float = 1.0;
    var ifact: i64 = 1;
    var pow4: i64 = 1;
    var i: i32 = 0;
    while (i < 10) : (i += 1) {
        if (i > 1) ifact *= i;
        val += x2i / @as(Float, @floatFromInt(pow4 * ifact * ifact));
        x2i *= x * x;
        pow4 *= 4;
    }
    return val;
}

pub inline fn logBesselI0(x: Float) Float {
    if (x > 12.0) {
        return x + 0.5 * (-m.cfLog(2.0 * types.pi) + m.cfLog(1.0 / x) + 1.0 / (8.0 * x));
    }
    return m.cfLog(besselI0(x));
}

pub inline fn quadratic(a: Float, b: Float, c: Float) ?struct { t0: Float, t1: Float } {
    if (a == 0.0) {
        if (b == 0.0) return null;
        const r = -c / b;
        return .{ .t0 = r, .t1 = r };
    }
    const discrim = diffOfProducts(b, b, 4.0 * a, c);
    if (!(discrim >= 0.0)) return null;
    const root = m.cfSqrt(discrim);
    const q = -0.5 * (b + m.cfCopysign(root, b));
    var r0 = q / a;
    var r1 = if (q != 0.0) (c / q) else r0;
    if (r0 > r1) {
        const tmp = r0;
        r0 = r1;
        r1 = tmp;
    }
    return .{ .t0 = r0, .t1 = r1 };
}

/// CPU FastExp uses the same scalar kernel for both scalar and packet paths.
pub inline fn fastExp(x: Float) Float {
    return m.cfExp(x);
}

pub inline fn fastExp4(x: Float4) Float4 {
    return .{ m.cfExp(x[0]), m.cfExp(x[1]), m.cfExp(x[2]), m.cfExp(x[3]) };
}

// ============================================================================
// 2. Integer / Bit / Morton / Permutation / Interval Search
// ============================================================================

pub inline fn modI32(a: i32, b: i32) i32 {
    const r = a - @divTrunc(a, b) * b;
    return if (r < 0) r + b else r;
}

pub inline fn modI64(a: i64, b: i64) i64 {
    const r = a - @divTrunc(a, b) * b;
    return if (r < 0) r + b else r;
}

pub inline fn isPow2(v: u32) bool {
    return v != 0 and (v & (v - 1)) == 0;
}

pub inline fn isPow4(v: u32) bool {
    return v != 0 and (v & (v - 1)) == 0 and (v & 0x55555555) != 0;
}

pub inline fn roundUpPow2(v_in: u32) u32 {
    if (v_in <= 1) return 1;
    var v = v_in - 1;
    v |= v >> 1;
    v |= v >> 2;
    v |= v >> 4;
    v |= v >> 8;
    v |= v >> 16;
    return v +% 1;
}

pub inline fn log2Int(v: u32) i32 {
    if (v <= 1) return 0;
    return 31 - @as(i32, @intCast(@clz(v)));
}

pub inline fn log4Int(v: u32) i32 {
    return log2Int(v) >> 1;
}

pub inline fn roundUpPow4(v: u32) u32 {
    const p2 = roundUpPow2(v);
    return if (isPow4(p2)) p2 else (p2 << 1);
}

pub inline fn reverseBits32(n: u32) u32 {
    return @bitReverse(n);
}

pub inline fn reverseBits64(n: u64) u64 {
    return @bitReverse(n);
}

pub inline fn leftShift2(x_in: u64) u64 {
    var x = x_in & 0xffffffff;
    x = (x ^ (x << 16)) & 0x0000ffff0000ffff;
    x = (x ^ (x << 8)) & 0x00ff00ff00ff00ff;
    x = (x ^ (x << 4)) & 0x0f0f0f0f0f0f0f0f;
    x = (x ^ (x << 2)) & 0x3333333333333333;
    x = (x ^ (x << 1)) & 0x5555555555555555;
    return x;
}

pub inline fn encodeMorton2(x: u32, y: u32) u64 {
    return (leftShift2(y) << 1) | leftShift2(x);
}

pub inline fn leftShift3(x_in: u32) u32 {
    var x = x_in;
    if (x == (1 << 10)) x -= 1;
    x = (x | (x << 16)) & 0x030000ff;
    x = (x | (x << 8)) & 0x0300f00f;
    x = (x | (x << 4)) & 0x030c30c3;
    x = (x | (x << 2)) & 0x09249249;
    return x;
}

pub inline fn encodeMorton3(x: u32, y: u32, z: u32) u32 {
    return (leftShift3(z) << 2) | (leftShift3(y) << 1) | leftShift3(x);
}

/// Andrew Kensler's bijective hash permutation (exact pbrt-v4).
pub inline fn permutationElement(i_in: u32, l: u32, p: u32) i32 {
    if (l <= 1) return 0;
    var w: u32 = l - 1;
    w |= w >> 1;
    w |= w >> 2;
    w |= w >> 4;
    w |= w >> 8;
    w |= w >> 16;
    var i = i_in;
    while (true) {
        i ^= p;
        i *%= 0xe170893d;
        i ^= p >> 16;
        i ^= (i & w) >> 4;
        i ^= p >> 8;
        i *%= 0x0929eb3f;
        i ^= p >> 23;
        i ^= (i & w) >> 1;
        i *%= 1 | (p >> 27);
        i *%= 0x6935fa69;
        i ^= (i & w) >> 11;
        i *%= 0x74dcb303;
        i ^= (i & w) >> 2;
        i *%= 0x9e501cc3;
        i ^= (i & w) >> 2;
        i *%= 0xc860a3df;
        i &= w;
        i ^= i >> 5;
        if (i < l) break;
    }
    return @intCast((i +% p) % l);
}

/// Exact pbrt-v4 FindInterval for sorted array: returns last index in [0, arr.len - 2] with arr[i] <= val.
/// Uses SIMD 8-wide candidate scan once narrowed to <= 16 elements (matches c/ optimization).
pub inline fn findInterval(comptime T: type, arr: []const T, val: T) usize {
    if (arr.len < 2) return 0;
    var size: usize = arr.len - 2;
    var first: usize = 1;
    while (size > 16) {
        const half = size >> 1;
        const mid = first + half;
        const pred = arr[mid] <= val;
        first = if (pred) (mid + 1) else first;
        size = if (pred) (size - (half + 1)) else half;
    }
    if (size >= 8) {
        const v8: @Vector(8, T) = arr[first..][0..8].*;
        const target: @Vector(8, T) = @splat(val);
        const mask: u8 = @bitCast(v8 <= target);
        if (mask == 0xFF) {
            first += 8;
            size -= 8;
        } else {
            const count: usize = @ctz(~mask);
            const res = first + count - 1;
            return @min(res, arr.len - 2);
        }
    }
    if (size >= 8) {
        const v8: @Vector(8, T) = arr[first..][0..8].*;
        const target: @Vector(8, T) = @splat(val);
        const mask: u8 = @bitCast(v8 <= target);
        if (mask == 0xFF) {
            first += 8;
            size -= 8;
        } else {
            const count: usize = @ctz(~mask);
            const res = first + count - 1;
            return @min(res, arr.len - 2);
        }
    }
    while (size > 0) {
        const half = size >> 1;
        const mid = first + half;
        const pred = arr[mid] <= val;
        first = if (pred) (mid + 1) else first;
        size = if (pred) (size - (half + 1)) else half;
    }
    const res = first - 1;
    return @min(res, arr.len - 2);
}

// ============================================================================
// 3. Hashing (MurmurHash64A + MixBits) & PCG32 RNG (exact pbrt-v4)
// ============================================================================

pub inline fn mixBits(v_in: u64) u64 {
    var v = v_in;
    v ^= v >> 31;
    v *%= 0x7fb5d329728ea185;
    v ^= v >> 27;
    v *%= 0x81dadef4bc2dd44d;
    v ^= v >> 33;
    return v;
}

pub inline fn murmurHash64A(data: []const u8, seed: u64) u64 {
    const mult: u64 = 0xc6a4a7935bd1e995;
    const r: u6 = 47;
    var h: u64 = seed ^ (@as(u64, data.len) *% mult);
    const nblocks = data.len >> 3;
    for (0..nblocks) |bi| {
        var k = std.mem.readInt(u64, data[bi * 8 ..][0..8], .little);
        k *%= mult;
        k ^= k >> r;
        k *%= mult;
        h ^= k;
        h *%= mult;
    }
    const tail = data[nblocks * 8 ..];
    switch (tail.len) {
        7 => {
            h ^= @as(u64, tail[6]) << 48;
            h ^= @as(u64, tail[5]) << 40;
            h ^= @as(u64, tail[4]) << 32;
            h ^= @as(u64, tail[3]) << 24;
            h ^= @as(u64, tail[2]) << 16;
            h ^= @as(u64, tail[1]) << 8;
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        6 => {
            h ^= @as(u64, tail[5]) << 40;
            h ^= @as(u64, tail[4]) << 32;
            h ^= @as(u64, tail[3]) << 24;
            h ^= @as(u64, tail[2]) << 16;
            h ^= @as(u64, tail[1]) << 8;
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        5 => {
            h ^= @as(u64, tail[4]) << 32;
            h ^= @as(u64, tail[3]) << 24;
            h ^= @as(u64, tail[2]) << 16;
            h ^= @as(u64, tail[1]) << 8;
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        4 => {
            h ^= @as(u64, tail[3]) << 24;
            h ^= @as(u64, tail[2]) << 16;
            h ^= @as(u64, tail[1]) << 8;
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        3 => {
            h ^= @as(u64, tail[2]) << 16;
            h ^= @as(u64, tail[1]) << 8;
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        2 => {
            h ^= @as(u64, tail[1]) << 8;
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        1 => {
            h ^= @as(u64, tail[0]);
            h *%= mult;
        },
        else => {},
    }
    h ^= h >> r;
    h *%= mult;
    h ^= h >> r;
    return h;
}

pub inline fn hashU64Pair(a: u64, b: u64) u64 {
    const buf = [2]u64{ a, b };
    return murmurHash64A(std.mem.asBytes(&buf), 0);
}

pub inline fn hashI32_2(a: i32, b: i32) u64 {
    const buf = [2]i32{ a, b };
    return murmurHash64A(std.mem.asBytes(&buf), 0);
}

pub inline fn hashI32_3(a: i32, b: i32, c: i32) u64 {
    const buf = [3]i32{ a, b, c };
    return murmurHash64A(std.mem.asBytes(&buf), 0);
}

pub inline fn hashI32_4(a: i32, b: i32, c: i32, d: i32) u64 {
    const buf = [4]i32{ a, b, c, d };
    return murmurHash64A(std.mem.asBytes(&buf), 0);
}

pub const PbrtRNG = struct {
    state: u64 = 0x853c49e6748fea9b,
    inc: u64 = 0xda3e39cb94b95bdb,

    const mult: u64 = 0x5851f42d4c957f2d;

    pub inline fn init(sequence_index: u64, seed: u64) PbrtRNG {
        var r = PbrtRNG{ .state = 0, .inc = (sequence_index << 1) | 1 };
        _ = r.nextU32();
        r.state +%= seed;
        _ = r.nextU32();
        return r;
    }

    // Draw in a defined order so BDPT and MLT replay the same dimensions.
    pub inline fn fromSampler(sampler: anytype) PbrtRNG {
        const sequence: Float = sampler.get1D();
        const offset: Float = sampler.get1D();
        return init(murmurHash64A(std.mem.asBytes(&sequence), 0), murmurHash64A(std.mem.asBytes(&offset), 0));
    }

    pub inline fn default() PbrtRNG {
        return .{};
    }

    pub inline fn setSequence(self: *PbrtRNG, sequence_index: u64, seed: u64) void {
        self.* = init(sequence_index, seed);
    }

    pub inline fn nextU32(self: *PbrtRNG) u32 {
        const oldstate = self.state;
        self.state = oldstate *% mult +% self.inc;
        const xorshifted: u32 = @truncate(((oldstate >> 18) ^ oldstate) >> 27);
        const rot: u5 = @truncate(oldstate >> 59);
        return std.math.rotr(u32, xorshifted, rot);
    }

    pub inline fn nextU32Bounded(self: *PbrtRNG, b: u32) u32 {
        const threshold: u32 = ((~b) +% 1) % b;
        while (true) {
            const r = self.nextU32();
            if (r >= threshold) return r % b;
        }
    }

    pub inline fn nextF32(self: *PbrtRNG) f32 {
        return types.f32Min(@as(f32, @floatFromInt(self.nextU32())) * 0x1p-32, 0x1.fffffep-1);
    }

    pub inline fn nextF64(self: *PbrtRNG) f64 {
        const hi: u64 = @as(u64, self.nextU32()) << 32;
        const lo: u64 = @as(u64, self.nextU32());
        return types.f64Min(@as(f64, @floatFromInt(hi | lo)) * 0x1p-64, 0x1.fffffffffffffp-1);
    }

    pub inline fn nextFloat(self: *PbrtRNG) Float {
        return if (types.float_as_double) self.nextF64() else self.nextF32();
    }

    pub inline fn advance(self: *PbrtRNG, idelta: i64) void {
        var cur_mult: u64 = mult;
        var cur_plus: u64 = self.inc;
        var acc_mult: u64 = 1;
        var acc_plus: u64 = 0;
        var delta: u64 = @bitCast(idelta);
        while (delta > 0) : (delta >>= 1) {
            if ((delta & 1) != 0) {
                acc_mult *%= cur_mult;
                acc_plus = acc_plus *% cur_mult +% cur_plus;
            }
            cur_plus = (cur_mult +% 1) *% cur_plus;
            cur_mult *%= cur_mult;
        }
        self.state = acc_mult *% self.state +% acc_plus;
    }
};

// ============================================================================
// 4. Vector, Point, and Bounds Types
// ============================================================================

pub const Vec2 = extern struct {
    x: Float = 0,
    y: Float = 0,

    pub inline fn init(x: Float, y: Float) Vec2 {
        return .{ .x = x, .y = y };
    }
    pub inline fn add(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }
    pub inline fn sub(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }
    pub inline fn mul(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x * b.x, .y = a.y * b.y };
    }
    pub inline fn scale(a: Vec2, s: Float) Vec2 {
        return .{ .x = a.x * s, .y = a.y * s };
    }
    pub inline fn neg(a: Vec2) Vec2 {
        return .{ .x = -a.x, .y = -a.y };
    }
    pub inline fn abs(a: Vec2) Vec2 {
        return .{ .x = m.cfFabs(a.x), .y = m.cfFabs(a.y) };
    }
    pub inline fn min(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = types.fmin(a.x, b.x), .y = types.fmin(a.y, b.y) };
    }
    pub inline fn max(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = types.fmax(a.x, b.x), .y = types.fmax(a.y, b.y) };
    }
    pub inline fn lerp(t: Float, a: Vec2, b: Vec2) Vec2 {
        return .{ .x = types.flerp(t, a.x, b.x), .y = types.flerp(t, a.y, b.y) };
    }
    pub inline fn dot(a: Vec2, b: Vec2) Float {
        return a.x * b.x + a.y * b.y;
    }
    pub inline fn lenSq(a: Vec2) Float {
        return a.x * a.x + a.y * a.y;
    }
    pub inline fn len(a: Vec2) Float {
        return m.cfSqrt(a.lenSq());
    }
};

pub const Vec3 = extern struct {
    x: Float = 0,
    y: Float = 0,
    z: Float = 0,

    pub inline fn init(x: Float, y: Float, z: Float) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }
    pub inline fn splat(v: Float) Vec3 {
        return .{ .x = v, .y = v, .z = v };
    }
    pub inline fn zero() Vec3 {
        return .{ .x = 0, .y = 0, .z = 0 };
    }
    pub inline fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }
    pub inline fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }
    pub inline fn mul(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x * b.x, .y = a.y * b.y, .z = a.z * b.z };
    }
    pub inline fn scale(a: Vec3, s: Float) Vec3 {
        return .{ .x = a.x * s, .y = a.y * s, .z = a.z * s };
    }
    /// Component-wise division (matches v4 Tuple3::operator/).
    pub inline fn div(a: Vec3, s: Float) Vec3 {
        return .{ .x = a.x / s, .y = a.y / s, .z = a.z / s };
    }
    pub inline fn neg(a: Vec3) Vec3 {
        return .{ .x = -a.x, .y = -a.y, .z = -a.z };
    }
    pub inline fn abs(a: Vec3) Vec3 {
        return .{ .x = m.cfFabs(a.x), .y = m.cfFabs(a.y), .z = m.cfFabs(a.z) };
    }
    pub inline fn min(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = types.fmin(a.x, b.x), .y = types.fmin(a.y, b.y), .z = types.fmin(a.z, b.z) };
    }
    pub inline fn max(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = types.fmax(a.x, b.x), .y = types.fmax(a.y, b.y), .z = types.fmax(a.z, b.z) };
    }
    pub inline fn lerp(t: Float, a: Vec3, b: Vec3) Vec3 {
        return .{ .x = types.flerp(t, a.x, b.x), .y = types.flerp(t, a.y, b.y), .z = types.flerp(t, a.z, b.z) };
    }
    pub inline fn dot(a: Vec3, b: Vec3) Float {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }
    pub inline fn absDot(a: Vec3, b: Vec3) Float {
        return m.cfFabs(dot(a, b));
    }
    /// v4 Dot(Vector3f, Normal3f): compensated Y/Z sum.
    pub inline fn dotNormal(v: Vec3, n: Vec3) Float {
        return m.cfFma(n.x, v.x, sumOfProducts(n.y, v.y, n.z, v.z));
    }
    pub inline fn absDotNormal(v: Vec3, n: Vec3) Float {
        return m.cfFabs(dotNormal(v, n));
    }
    /// Match v4o/cs/c/ll explicit FMA dot product order (y*y first, then x, then z).
    pub inline fn dotYFirst(a: Vec3, b: Vec3) Float {
        return m.cfFma(a.z, b.z, m.cfFma(a.x, b.x, a.y * b.y));
    }
    pub inline fn cross(v: Vec3, w: Vec3) Vec3 {
        return .{
            .x = diffOfProducts(v.y, w.z, v.z, w.y),
            .y = diffOfProducts(v.z, w.x, v.x, w.z),
            .z = diffOfProducts(v.x, w.y, v.y, w.x),
        };
    }
    pub inline fn lenSq(a: Vec3) Float {
        return a.x * a.x + a.y * a.y + a.z * a.z;
    }
    pub inline fn len(a: Vec3) Float {
        return m.cfSqrt(a.lenSq());
    }
    pub inline fn norm(a: Vec3) Vec3 {
        const l2 = a.lenSq();
        if (l2 == 0.0) return zero();
        return a.div(m.cfSqrt(l2));
    }
    pub inline fn interactionNorm(v: Vec3) Vec3 {
        var a = v;
        var len2 = a.lenSq();
        if (len2 < std.math.floatMin(Float) or m.cfIsinf(len2)) {
            const s = a.abs().maxComp();
            if (s == 0) return a;
            a = a.div(s);
            len2 = a.lenSq();
        }
        return a.div(m.cfSqrt(len2));
    }

    // Scale each determinant independently so that short coordinates of a
    // long edge survive cancellation. Area callers also need the exponent.
    pub fn scaledCross(a: Vec3, b: Vec3, exp: *i32) Vec3 {
        exp.* = 0;
        const extent = a.abs().max(b.abs());
        if (geometryScale(extent.x) == 1 and geometryScale(extent.y) == 1 and geometryScale(extent.z) == 1) {
            const n = cross(a, b);
            if (n.lenSq() >= std.math.floatMin(Float)) return n;
        }
        if (!m.cfIsfinite(a.x) or !m.cfIsfinite(a.y) or !m.cfIsfinite(a.z) or
            !m.cfIsfinite(b.x) or !m.cfIsfinite(b.y) or !m.cfIsfinite(b.z)) return cross(a, b);
        const x = scaledDet(a.y, b.z, a.z, b.y);
        const y = scaledDet(a.z, b.x, a.x, b.z);
        const z = scaledDet(a.x, b.y, a.y, b.x);
        exp.* = @max(x.exponent, y.exponent, z.exponent);
        return init(m.cfLdexp(x.mantissa, x.exponent - exp.*), m.cfLdexp(y.mantissa, y.exponent - exp.*), m.cfLdexp(z.mantissa, z.exponent - exp.*));
    }

    pub inline fn directionCross(a: Vec3, b: Vec3) Vec3 {
        var exp: i32 = undefined;
        return scaledCross(a, b, &exp);
    }

    pub inline fn normYFirst(a: Vec3) Vec3 {
        const l2 = m.cfFma(a.z, a.z, m.cfFma(a.x, a.x, a.y * a.y));
        if (l2 == 0.0) return zero();
        return a.div(m.cfSqrt(l2));
    }
    pub inline fn distSq(a: Vec3, b: Vec3) Float {
        return a.sub(b).lenSq();
    }
    pub inline fn dist(a: Vec3, b: Vec3) Float {
        return a.sub(b).len();
    }
    // Surface normals need the sign of the compensated dot at grazing incidence.
    pub inline fn faceForward(v: Vec3, ref: Vec3) Vec3 {
        return if (dotNormal(v, ref) < 0.0) v.neg() else v;
    }
    pub inline fn comp(v: Vec3, axis: i32) Float {
        return if (axis == 0) v.x else if (axis == 1) v.y else v.z;
    }
    pub inline fn setComp(v: *Vec3, axis: i32, val: Float) void {
        if (axis == 0) v.x = val else if (axis == 1) v.y = val else v.z = val;
    }
    pub inline fn maxDim(v: Vec3) i32 {
        return if (v.x > v.y) (if (v.x > v.z) @as(i32, 0) else 2) else (if (v.y > v.z) @as(i32, 1) else 2);
    }
    pub inline fn maxComp(v: Vec3) Float {
        return types.fmax(v.x, types.fmax(v.y, v.z));
    }
    pub inline fn minComp(v: Vec3) Float {
        return types.fmin(v.x, types.fmin(v.y, v.z));
    }
    pub inline fn hasNan(v: Vec3) bool {
        return m.cfIsnan(v.x) or m.cfIsnan(v.y) or m.cfIsnan(v.z);
    }
    pub inline fn gramSchmidt(v: Vec3, w: Vec3) Vec3 {
        return v.sub(w.scale(dot(v, w)));
    }
};

pub const Vec4 = extern struct {
    x: Float = 0,
    y: Float = 0,
    z: Float = 0,
    w: Float = 0,

    pub inline fn init(x: Float, y: Float, z: Float, w: Float) Vec4 {
        return .{ .x = x, .y = y, .z = z, .w = w };
    }
    pub inline fn dot(a: Vec4, b: Vec4) Float {
        return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    }
};

pub const Point2i = extern struct {
    x: i32 = 0,
    y: i32 = 0,

    pub inline fn init(x: i32, y: i32) Point2i {
        return .{ .x = x, .y = y };
    }
};

pub const Bounds2i = extern struct {
    pmin: Point2i = .{ .x = std.math.maxInt(i32), .y = std.math.maxInt(i32) },
    pmax: Point2i = .{ .x = std.math.minInt(i32), .y = std.math.minInt(i32) },

    pub inline fn empty() Bounds2i {
        return .{};
    }
    pub inline fn init(a: Point2i, b: Point2i) Bounds2i {
        return .{
            .pmin = .{ .x = @min(a.x, b.x), .y = @min(a.y, b.y) },
            .pmax = .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y) },
        };
    }
    pub inline fn area(b: Bounds2i) i64 {
        if (b.pmax.x <= b.pmin.x or b.pmax.y <= b.pmin.y) return 0;
        return @as(i64, b.pmax.x - b.pmin.x) * @as(i64, b.pmax.y - b.pmin.y);
    }
    pub inline fn intersect(a: Bounds2i, b: Bounds2i) Bounds2i {
        return .{
            .pmin = .{ .x = @max(a.pmin.x, b.pmin.x), .y = @max(a.pmin.y, b.pmin.y) },
            .pmax = .{ .x = @min(a.pmax.x, b.pmax.x), .y = @min(a.pmax.y, b.pmax.y) },
        };
    }
};

pub const Bounds2 = extern struct {
    pmin: Vec2 = .{ .x = types.inf, .y = types.inf },
    pmax: Vec2 = .{ .x = -types.inf, .y = -types.inf },

    pub inline fn empty() Bounds2 {
        return .{};
    }
    pub inline fn init(a: Vec2, b: Vec2) Bounds2 {
        return .{ .pmin = Vec2.min(a, b), .pmax = Vec2.max(a, b) };
    }
    pub inline fn diagonal(b: Bounds2) Vec2 {
        return b.pmax.sub(b.pmin);
    }
    pub inline fn area(b: Bounds2) Float {
        const d = b.diagonal();
        return if (d.x > 0.0 and d.y > 0.0) d.x * d.y else 0.0;
    }
    pub inline fn lerp(b: Bounds2, t: Vec2) Vec2 {
        return .{ .x = types.flerp(t.x, b.pmin.x, b.pmax.x), .y = types.flerp(t.y, b.pmin.y, b.pmax.y) };
    }
    pub inline fn offset(b: Bounds2, p: Vec2) Vec2 {
        var o = p.sub(b.pmin);
        if (b.pmax.x > b.pmin.x) o.x /= (b.pmax.x - b.pmin.x);
        if (b.pmax.y > b.pmin.y) o.y /= (b.pmax.y - b.pmin.y);
        return o;
    }
};

pub const Bounds3 = extern struct {
    pmin: Vec3 = .{ .x = types.inf, .y = types.inf, .z = types.inf },
    pmax: Vec3 = .{ .x = -types.inf, .y = -types.inf, .z = -types.inf },

    pub inline fn empty() Bounds3 {
        return .{};
    }
    pub inline fn init(a: Vec3, b: Vec3) Bounds3 {
        return .{ .pmin = Vec3.min(a, b), .pmax = Vec3.max(a, b) };
    }
    pub inline fn unionPt(b: Bounds3, p: Vec3) Bounds3 {
        return .{ .pmin = Vec3.min(b.pmin, p), .pmax = Vec3.max(b.pmax, p) };
    }
    pub inline fn unionBox(a: Bounds3, b: Bounds3) Bounds3 {
        return .{ .pmin = Vec3.min(a.pmin, b.pmin), .pmax = Vec3.max(a.pmax, b.pmax) };
    }
    pub inline fn intersect(a: Bounds3, b: Bounds3) Bounds3 {
        return .{ .pmin = Vec3.max(a.pmin, b.pmin), .pmax = Vec3.min(a.pmax, b.pmax) };
    }
    pub inline fn overlaps(a: Bounds3, b: Bounds3) bool {
        return (a.pmax.x >= b.pmin.x and a.pmin.x <= b.pmax.x) and
            (a.pmax.y >= b.pmin.y and a.pmin.y <= b.pmax.y) and
            (a.pmax.z >= b.pmin.z and a.pmin.z <= b.pmax.z);
    }
    pub inline fn inside(p: Vec3, b: Bounds3) bool {
        return (p.x >= b.pmin.x and p.x <= b.pmax.x) and
            (p.y >= b.pmin.y and p.y <= b.pmax.y) and
            (p.z >= b.pmin.z and p.z <= b.pmax.z);
    }
    pub inline fn diagonal(b: Bounds3) Vec3 {
        return b.pmax.sub(b.pmin);
    }
    pub inline fn surfaceArea(b: Bounds3) Float {
        const d = b.diagonal();
        return 2.0 * (d.x * d.y + d.x * d.z + d.y * d.z);
    }
    pub inline fn maxDim(b: Bounds3) i32 {
        return b.diagonal().maxDim();
    }
    pub inline fn corner(b: Bounds3, c: usize) Vec3 {
        return .{
            .x = if ((c & 1) != 0) b.pmax.x else b.pmin.x,
            .y = if ((c & 2) != 0) b.pmax.y else b.pmin.y,
            .z = if ((c & 4) != 0) b.pmax.z else b.pmin.z,
        };
    }
    pub inline fn lerp(b: Bounds3, t: Vec3) Vec3 {
        return .{
            .x = types.flerp(t.x, b.pmin.x, b.pmax.x),
            .y = types.flerp(t.y, b.pmin.y, b.pmax.y),
            .z = types.flerp(t.z, b.pmin.z, b.pmax.z),
        };
    }
    pub inline fn offset(b: Bounds3, p: Vec3) Vec3 {
        var o = p.sub(b.pmin);
        if (b.pmax.x > b.pmin.x) o.x /= (b.pmax.x - b.pmin.x);
        if (b.pmax.y > b.pmin.y) o.y /= (b.pmax.y - b.pmin.y);
        if (b.pmax.z > b.pmin.z) o.z /= (b.pmax.z - b.pmin.z);
        return o;
    }
    pub inline fn boundingSphere(b: Bounds3) struct { center: Vec3, radius: Float } {
        const c = b.pmin.add(b.pmax).scale(0.5);
        if (!inside(c, b)) return .{ .center = c, .radius = 0 };
        const arm = b.pmax.sub(c);
        var r = arm.len();
        // A distant light still has a finite endpoint if r squared overflows.
        if (m.cfIsinf(r) or r < m.cfSqrt(std.math.floatMin(Float))) {
            const s = geometryScale(arm.abs().maxComp());
            r = arm.div(s).len() * s;
        }
        return .{ .center = c, .radius = r };
    }
};

// ============================================================================
// 5. Spherical Coordinates, ONB, Frame, Octahedral Equal-Area Mapping
// ============================================================================

pub inline fn cosTheta(w: Vec3) Float {
    return w.z;
}
pub inline fn cos2Theta(w: Vec3) Float {
    return w.z * w.z;
}
pub inline fn absCosTheta(w: Vec3) Float {
    return m.cfFabs(w.z);
}
pub inline fn sin2Theta(w: Vec3) Float {
    return types.fmax(0.0, 1.0 - cos2Theta(w));
}
pub inline fn sinTheta(w: Vec3) Float {
    return m.cfSqrt(sin2Theta(w));
}
pub inline fn tanTheta(w: Vec3) Float {
    return sinTheta(w) / w.z;
}
pub inline fn tan2Theta(w: Vec3) Float {
    return sin2Theta(w) / cos2Theta(w);
}
pub inline fn cosPhi(w: Vec3) Float {
    const st = sinTheta(w);
    return if (st == 0.0) 1.0 else types.fclamp(w.x / st, -1.0, 1.0);
}
pub inline fn sinPhi(w: Vec3) Float {
    const st = sinTheta(w);
    return if (st == 0.0) 0.0 else types.fclamp(w.y / st, -1.0, 1.0);
}
pub inline fn cos2Phi(w: Vec3) Float {
    const c = cosPhi(w);
    return c * c;
}
pub inline fn sin2Phi(w: Vec3) Float {
    const s = sinPhi(w);
    return s * s;
}
pub inline fn sameHemisphere(w: Vec3, wp: Vec3) bool {
    return w.z * wp.z > 0.0;
}
pub inline fn sphericalTheta(v: Vec3) Float {
    return m.cfSafeAcos(v.z);
}
pub inline fn sphericalPhi(v: Vec3) Float {
    const p = m.cfAtan2(v.y, v.x);
    return if (p < 0.0) (p + 2.0 * types.pi) else p;
}
pub inline fn sphericalDirection(sin_theta: Float, cos_theta: Float, phi: Float) Vec3 {
    const sc = m.cfFastSincos(phi);
    const st = types.fclamp(sin_theta, -1.0, 1.0);
    return .{
        .x = st * sc.c,
        .y = st * sc.s,
        .z = types.fclamp(cos_theta, -1.0, 1.0),
    };
}

/// Duff et al. branchless ONB matching pbrt-v4 CoordinateSystem.
pub inline fn coordinateSystem(v1: Vec3) struct { v2: Vec3, v3: Vec3 } {
    const sign = m.cfCopysign(1.0, v1.z);
    const a = -1.0 / (sign + v1.z);
    const b = v1.x * v1.y * a;
    return .{
        .v2 = .{ .x = 1.0 + sign * v1.x * v1.x * a, .y = sign * b, .z = -sign * v1.x },
        .v3 = .{ .x = b, .y = sign + v1.y * v1.y * a, .z = -v1.y },
    };
}

pub const Frame = extern struct {
    x: Vec3 = .{ .x = 1, .y = 0, .z = 0 },
    y: Vec3 = .{ .x = 0, .y = 1, .z = 0 },
    z: Vec3 = .{ .x = 0, .y = 0, .z = 1 },

    pub inline fn identity() Frame {
        return .{};
    }
    pub inline fn fromZ(z: Vec3) Frame {
        const cs = coordinateSystem(z);
        return .{ .x = cs.v2, .y = cs.v3, .z = z };
    }
    pub inline fn fromXZ(x: Vec3, z: Vec3) Frame {
        return .{ .x = x, .y = Vec3.cross(z, x), .z = z };
    }
    pub inline fn fromXY(x: Vec3, y: Vec3) Frame {
        return .{ .x = x, .y = y, .z = Vec3.cross(x, y) };
    }
    pub inline fn toLocal(f: Frame, v: Vec3) Vec3 {
        return .{ .x = Vec3.dot(v, f.x), .y = Vec3.dot(v, f.y), .z = Vec3.dot(v, f.z) };
    }
    pub inline fn fromLocal(f: Frame, v: Vec3) Vec3 {
        // Frame::FromLocal rounds each product, including for AO and sampled lights.
        return f.x.scale(v.x).add(f.y.scale(v.y)).add(f.z.scale(v.z));
    }
};

test "normal faceForward retains the sign lost by a rounded vector dot" {
    const hi = nextFloatUp(1);
    const n = Vec3.init(hi, 1, 0);
    const ref = Vec3.init(2 - hi, -1, 0);
    try std.testing.expectEqual(@as(Float, 0), n.dot(ref));
    try std.testing.expectEqual(-hi, n.faceForward(ref).x);
    try std.testing.expectEqual(hi, n.faceForward(Vec3.init(1, -hi, 0)).x);
}

test "Frame.fromLocal rounds the two cancelling products separately" {
    const f = Frame.fromZ(Vec3.init(0.6, 0, 0.8));
    const world = f.fromLocal(Vec3.init(0.8, 0, 0.6));
    try std.testing.expectEqual(@as(Float, 0), world.z);
}

/// Clarberg Equal-Area Octahedral Square <-> Sphere mapping (exact pbrt-v4).
pub inline fn equalAreaSquareToSphere(p: Vec2) Vec3 {
    const u = 2.0 * p.x - 1.0;
    const v = 2.0 * p.y - 1.0;
    const up = m.cfFabs(u);
    const vp = m.cfFabs(v);
    const signed_dist = 1.0 - (up + vp);
    const d = m.cfFabs(signed_dist);
    const r = 1.0 - d;
    const phi = (if (r == 0.0) @as(Float, 1.0) else ((vp - up) / r + 1.0)) * types.pi_over_4;
    // Round the squared radius before both subtractions as in EqualAreaSquareToSphere.
    const r2 = r * r;
    const z = m.cfCopysign(1.0 - r2, signed_dist);
    const sc = m.cfSincos(phi);
    const cos_phi = m.cfCopysign(sc.c, u);
    const sin_phi = m.cfCopysign(sc.s, v);
    const rad = m.cfSafeSqrt(2.0 - r2);
    return .{ .x = (cos_phi * r) * rad, .y = (sin_phi * r) * rad, .z = z };
}

pub inline fn equalAreaSphereToSquare(d: Vec3) Vec2 {
    const x = m.cfFabs(d.x);
    const y = m.cfFabs(d.y);
    const z = m.cfFabs(d.z);
    const r = m.cfSafeSqrt(1.0 - z);
    const a = types.fmax(x, y);
    var b = types.fmin(x, y);
    b = if (a == 0.0) 0.0 else b / a;
    const t1: Float = 0.406758566246788489601959989e-5;
    const t2: Float = 0.636226545274016134946890922156;
    const t3: Float = 0.61572017898280213493197203466e-2;
    const t4: Float = -0.247333733281268944196501420480;
    const t5: Float = 0.881770664775316294736387951347e-1;
    const t6: Float = 0.419038818029165735901852432784e-1;
    const t7: Float = -0.251390972343483509333252996350e-1;
    var phi = m.cfFma(b, m.cfFma(b, m.cfFma(b, m.cfFma(b, m.cfFma(b, m.cfFma(b, t7, t6), t5), t4), t3), t2), t1);
    if (x < y) phi = 1.0 - phi;
    var v = phi * r;
    var u = r - v;
    if (d.z < 0.0) {
        const tmp = u;
        u = 1.0 - v;
        v = 1.0 - tmp;
    }
    u = m.cfCopysign(u, d.x);
    v = m.cfCopysign(v, d.y);
    return .{ .x = 0.5 * (u + 1.0), .y = 0.5 * (v + 1.0) };
}

pub inline fn wrapEqualAreaSquare(uv_in: Vec2) Vec2 {
    var uv = uv_in;
    if (uv.x < 0.0) {
        uv.x = -uv.x;
        uv.y = 1.0 - uv.y;
    } else if (uv.x > 1.0) {
        uv.x = 2.0 - uv.x;
        uv.y = 1.0 - uv.y;
    }
    if (uv.y < 0.0) {
        uv.x = 1.0 - uv.x;
        uv.y = -uv.y;
    } else if (uv.y > 1.0) {
        uv.x = 1.0 - uv.x;
        uv.y = 2.0 - uv.y;
    }
    return uv;
}

// ============================================================================
// 6. Compensated Dot Products, Mat3 & Mat4 (exact pbrt-v4)
// ============================================================================

const Product = struct { value: Float, err: Float };

inline fn twoProd(a: Float, b: Float) Product {
    const p = a * b;
    return .{ .value = p, .err = m.cfFma(a, b, -p) };
}

inline fn dotPrepend(a: Float, b: Float, tail: Product) Product {
    const ab = twoProd(a, b);
    const s = ab.value + tail.value;
    const delta = s - ab.value;
    const err = (ab.value - (s - delta)) + (tail.value - delta);
    return .{ .value = s, .err = ab.err + (tail.err + err) };
}

pub inline fn dot3(a0: Float, b0: Float, a1: Float, b1: Float, a2: Float, b2: Float) Float {
    var p = twoProd(a2, b2);
    p = dotPrepend(a1, b1, p);
    p = dotPrepend(a0, b0, p);
    return p.value + p.err;
}

pub inline fn dot4(a0: Float, b0: Float, a1: Float, b1: Float, a2: Float, b2: Float, a3: Float, b3: Float) Float {
    var p = twoProd(a3, b3);
    p = dotPrepend(a2, b2, p);
    p = dotPrepend(a1, b1, p);
    p = dotPrepend(a0, b0, p);
    return p.value + p.err;
}

pub inline fn dot6(
    a0: Float,
    b0: Float,
    a1: Float,
    b1: Float,
    a2: Float,
    b2: Float,
    a3: Float,
    b3: Float,
    a4: Float,
    b4: Float,
    a5: Float,
    b5: Float,
) Float {
    var p = twoProd(a5, b5);
    p = dotPrepend(a4, b4, p);
    p = dotPrepend(a3, b3, p);
    p = dotPrepend(a2, b2, p);
    p = dotPrepend(a1, b1, p);
    p = dotPrepend(a0, b0, p);
    return p.value + p.err;
}

pub const Mat3 = extern struct {
    m: [3][3]Float = .{
        .{ 1, 0, 0 },
        .{ 0, 1, 0 },
        .{ 0, 0, 1 },
    },

    pub inline fn identity() Mat3 {
        return .{};
    }
    pub inline fn transpose(a: Mat3) Mat3 {
        var r: Mat3 = undefined;
        for (0..3) |i| for (0..3) |j| {
            r.m[i][j] = a.m[j][i];
        };
        return r;
    }
    pub inline fn mul(a: Mat3, b: Mat3) Mat3 {
        var r: Mat3 = undefined;
        for (0..3) |i| for (0..3) |j| {
            // v4's matrix-matrix overload accumulates in increasing k order.
            var sum: Float = 0;
            inline for (0..3) |k| sum = m.cfFma(a.m[i][k], b.m[k][j], sum);
            r.m[i][j] = sum;
        };
        return r;
    }
    pub inline fn mulVec(a: Mat3, v: Vec3) Vec3 {
        return .{
            .x = a.m[0][0] * v.x + a.m[0][1] * v.y + a.m[0][2] * v.z,
            .y = a.m[1][0] * v.x + a.m[1][1] * v.y + a.m[1][2] * v.z,
            .z = a.m[2][0] * v.x + a.m[2][1] * v.y + a.m[2][2] * v.z,
        };
    }
    pub inline fn det(a: Mat3) Float {
        const minor0 = diffOfProducts(a.m[1][1], a.m[2][2], a.m[1][2], a.m[2][1]);
        const minor1 = diffOfProducts(a.m[1][0], a.m[2][2], a.m[1][2], a.m[2][0]);
        const minor2 = diffOfProducts(a.m[1][0], a.m[2][1], a.m[1][1], a.m[2][0]);
        return m.cfFma(a.m[0][2], minor2, diffOfProducts(a.m[0][0], minor0, a.m[0][1], minor1));
    }
    pub inline fn inverse(a: Mat3) ?Mat3 {
        const d = a.det();
        if (d == 0.0 or !m.cfIsfinite(d)) return null;
        const inv = 1.0 / d;
        var r: Mat3 = undefined;
        for (0..3) |i| {
            const x = (i + 1) % 3;
            const y = (i + 2) % 3;
            for (0..3) |j| {
                const u = (j + 1) % 3;
                const v = (j + 2) % 3;
                r.m[i][j] = inv * diffOfProducts(a.m[u][x], a.m[v][y], a.m[u][y], a.m[v][x]);
                if (!m.cfIsfinite(r.m[i][j])) return null;
            }
        }
        return r;
    }
};

pub const Mat4 = extern struct {
    m: [4][4]Float = .{
        .{ 1, 0, 0, 0 },
        .{ 0, 1, 0, 0 },
        .{ 0, 0, 1, 0 },
        .{ 0, 0, 0, 1 },
    },

    pub inline fn identity() Mat4 {
        return .{};
    }
    pub inline fn transpose(a: Mat4) Mat4 {
        var r: Mat4 = undefined;
        for (0..4) |i| for (0..4) |j| {
            r.m[i][j] = a.m[j][i];
        };
        return r;
    }
    pub inline fn mul(a: Mat4, b: Mat4) Mat4 {
        var r: Mat4 = undefined;
        for (0..4) |i| for (0..4) |j| {
            r.m[i][j] = dot4(a.m[i][0], b.m[0][j], a.m[i][1], b.m[1][j], a.m[i][2], b.m[2][j], a.m[i][3], b.m[3][j]);
        };
        return r;
    }
    pub inline fn det3x3(a: Mat4) Float {
        const minor0 = diffOfProducts(a.m[1][1], a.m[2][2], a.m[1][2], a.m[2][1]);
        const minor1 = diffOfProducts(a.m[1][0], a.m[2][2], a.m[1][2], a.m[2][0]);
        const minor2 = diffOfProducts(a.m[1][0], a.m[2][1], a.m[1][1], a.m[2][0]);
        return m.cfFma(a.m[0][2], minor2, diffOfProducts(a.m[0][0], minor0, a.m[0][1], minor1));
    }
    // A small entry in a column with a very large peak may be essential
    // for its own row. Combine both exponents before scaling each entry.
    fn needsBalance(a: Mat4) bool {
        if (a.m[3][0] != 0 or a.m[3][1] != 0 or a.m[3][2] != 0 or a.m[3][3] != 1)
            return false;
        for (0..3) |i| {
            var row: Float = 0;
            var col: Float = 0;
            for (0..3) |j| {
                row = @max(row, @abs(a.m[i][j]));
                col = @max(col, @abs(a.m[j][i]));
            }
            if (geometryScale(row) != 1 or geometryScale(col) != 1) return true;
        }
        return false;
    }

    fn inverseBalanced(a: Mat4) ?Mat4 {
        var row: [3]i32 = undefined;
        var col: [3]i32 = undefined;
        var exp: [3][3]i32 = undefined;
        for (0..3) |j| {
            col[j] = -8192;
            for (0..3) |i| {
                const x = a.m[i][j];
                if (!m.cfIsfinite(x)) return null;
                exp[i][j] = std.math.frexp(x).exponent - 1;
                if (x != 0) col[j] = @max(col[j], exp[i][j]);
            }
            if (col[j] == -8192) return null;
        }
        var linear: Mat3 = undefined;
        for (0..3) |i| {
            row[i] = -8192;
            for (0..3) |j| {
                if (a.m[i][j] != 0) row[i] = @max(row[i], exp[i][j] - col[j]);
            }
            if (row[i] == -8192) return null;
            for (0..3) |j| linear.m[i][j] = m.cfLdexp(a.m[i][j], -row[i] - col[j]);
        }
        const inv = linear.inverse() orelse return null;
        var result = Mat4.identity();
        for (0..3) |i| {
            for (0..3) |j| {
                result.m[i][j] = m.cfLdexp(inv.m[i][j], -col[i] - row[j]);
                if (!m.cfIsfinite(result.m[i][j])) return null;
            }
            result.m[i][3] = -dot3(result.m[i][0], a.m[0][3], result.m[i][1], a.m[1][3], result.m[i][2], a.m[2][3]);
            if (!m.cfIsfinite(result.m[i][3])) return null;
        }
        return result;
    }

    pub inline fn inverse(a: Mat4) ?Mat4 {
        if (a.needsBalance()) return a.inverseBalanced();
        const s0 = diffOfProducts(a.m[0][0], a.m[1][1], a.m[1][0], a.m[0][1]);
        const s1 = diffOfProducts(a.m[0][0], a.m[1][2], a.m[1][0], a.m[0][2]);
        const s2 = diffOfProducts(a.m[0][0], a.m[1][3], a.m[1][0], a.m[0][3]);
        const s3 = diffOfProducts(a.m[0][1], a.m[1][2], a.m[1][1], a.m[0][2]);
        const s4 = diffOfProducts(a.m[0][1], a.m[1][3], a.m[1][1], a.m[0][3]);
        const s5 = diffOfProducts(a.m[0][2], a.m[1][3], a.m[1][2], a.m[0][3]);
        const c0 = diffOfProducts(a.m[2][0], a.m[3][1], a.m[3][0], a.m[2][1]);
        const c1 = diffOfProducts(a.m[2][0], a.m[3][2], a.m[3][0], a.m[2][2]);
        const c2 = diffOfProducts(a.m[2][0], a.m[3][3], a.m[3][0], a.m[2][3]);
        const c3 = diffOfProducts(a.m[2][1], a.m[3][2], a.m[3][1], a.m[2][2]);
        const c4 = diffOfProducts(a.m[2][1], a.m[3][3], a.m[3][1], a.m[2][3]);
        const c5 = diffOfProducts(a.m[2][2], a.m[3][3], a.m[3][2], a.m[2][3]);
        const d = dot6(s0, c5, -s1, c4, s2, c3, s3, c2, s5, c0, -s4, c1);
        if (d == 0.0 or !m.cfIsfinite(d)) return null;
        const inv = 1.0 / d;
        var r: Mat4 = undefined;
        r.m[0][0] = inv * dot3(a.m[1][1], c5, a.m[1][3], c3, -a.m[1][2], c4);
        r.m[0][1] = inv * dot3(-a.m[0][1], c5, a.m[0][2], c4, -a.m[0][3], c3);
        r.m[0][2] = inv * dot3(a.m[3][1], s5, a.m[3][3], s3, -a.m[3][2], s4);
        r.m[0][3] = inv * dot3(-a.m[2][1], s5, a.m[2][2], s4, -a.m[2][3], s3);
        r.m[1][0] = inv * dot3(-a.m[1][0], c5, a.m[1][2], c2, -a.m[1][3], c1);
        r.m[1][1] = inv * dot3(a.m[0][0], c5, a.m[0][3], c1, -a.m[0][2], c2);
        r.m[1][2] = inv * dot3(-a.m[3][0], s5, a.m[3][2], s2, -a.m[3][3], s1);
        r.m[1][3] = inv * dot3(a.m[2][0], s5, a.m[2][3], s1, -a.m[2][2], s2);
        r.m[2][0] = inv * dot3(a.m[1][0], c4, a.m[1][3], c0, -a.m[1][1], c2);
        r.m[2][1] = inv * dot3(-a.m[0][0], c4, a.m[0][1], c2, -a.m[0][3], c0);
        r.m[2][2] = inv * dot3(a.m[3][0], s4, a.m[3][3], s0, -a.m[3][1], s2);
        r.m[2][3] = inv * dot3(-a.m[2][0], s4, a.m[2][1], s2, -a.m[2][3], s0);
        r.m[3][0] = inv * dot3(-a.m[1][0], c3, a.m[1][1], c1, -a.m[1][2], c0);
        r.m[3][1] = inv * dot3(a.m[0][0], c3, a.m[0][2], c0, -a.m[0][1], c1);
        r.m[3][2] = inv * dot3(-a.m[3][0], s3, a.m[3][1], s1, -a.m[3][2], s0);
        r.m[3][3] = inv * dot3(a.m[2][0], s3, a.m[2][2], s0, -a.m[2][1], s1);
        for (0..4) |i| for (0..4) |j| {
            if (!m.cfIsfinite(r.m[i][j])) return null;
        };
        return r;
    }
};

// ============================================================================
// 7. Ray, RayDiff, OffsetRayOrigin & SurfaceInteraction
// ============================================================================

pub const Ray = struct {
    o: Vec3 = .{},
    d: Vec3 = .{},
    time: Float = 0,
    medium_id: i32 = -1,

    pub inline fn init(o: Vec3, d: Vec3, time: Float, medium_id: i32) Ray {
        return .{ .o = o, .d = d, .time = time, .medium_id = medium_id };
    }
    pub inline fn at(r: Ray, t: Float) Vec3 {
        return r.o.add(r.d.scale(t));
    }
};

pub const RayDiff = struct {
    ray: Ray = .{},
    has_diffs: bool = false,
    rx_o: Vec3 = .{},
    rx_d: Vec3 = .{},
    ry_o: Vec3 = .{},
    ry_d: Vec3 = .{},

    pub inline fn scaleDifferentials(rd: *RayDiff, s: Float) void {
        rd.rx_o = rd.ray.o.add(rd.rx_o.sub(rd.ray.o).scale(s));
        rd.ry_o = rd.ray.o.add(rd.ry_o.sub(rd.ray.o).scale(s));
        rd.rx_d = rd.ray.d.add(rd.rx_d.sub(rd.ray.d).scale(s));
        rd.ry_d = rd.ray.d.add(rd.ry_d.sub(rd.ray.d).scale(s));
    }
};

pub inline fn offsetRayOrigin(p: Vec3, p_err: Vec3, n: Vec3, w: Vec3) Vec3 {
    const d = Vec3.dotNormal(p_err, n.abs());
    var off = n.scale(d);
    if (Vec3.dotNormal(w, n) < 0.0) off = off.neg();
    var po = p.add(off);
    if (off.x > 0.0) po.x = nextFloatUp(po.x) else if (off.x < 0.0) po.x = nextFloatDown(po.x);
    if (off.y > 0.0) po.y = nextFloatUp(po.y) else if (off.y < 0.0) po.y = nextFloatDown(po.y);
    if (off.z > 0.0) po.z = nextFloatUp(po.z) else if (off.z < 0.0) po.z = nextFloatDown(po.z);
    return po;
}

pub inline fn spawnRay(p: Vec3, p_err: Vec3, n: Vec3, time: Float, d: Vec3, medium_id: i32) Ray {
    return .{ .o = offsetRayOrigin(p, p_err, n, d), .d = d, .time = time, .medium_id = medium_id };
}

pub inline fn spawnRayTo(p_from: Vec3, err_from: Vec3, n_from: Vec3, time: Float, p_to: Vec3, err_to: Vec3, n_to: Vec3, medium_id: i32) Ray {
    const pf = offsetRayOrigin(p_from, err_from, n_from, p_to.sub(p_from));
    const pt = offsetRayOrigin(p_to, err_to, n_to, pf.sub(p_to));
    return .{ .o = pf, .d = pt.sub(pf), .time = time, .medium_id = medium_id };
}

/// Choose the side from the actual direction after both endpoint offsets.
pub inline fn boundaryMedium(n: Vec3, d: Vec3, inside: i32, outside: i32) i32 {
    return if (inside != outside and Vec3.dotNormal(d, n) > 0.0) outside else inside;
}

pub const ShadingGeometry = struct {
    n: Vec3 = .{},
    dpdu: Vec3 = .{},
    dpdv: Vec3 = .{},
    dndu: Vec3 = .{},
    dndv: Vec3 = .{},
};

pub const SurfaceInteraction = struct {
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    n: Vec3 = .{},
    wo: Vec3 = .{},
    uv: Vec2 = .{},
    dpdu: Vec3 = .{},
    dpdv: Vec3 = .{},
    dndu: Vec3 = .{},
    dndv: Vec3 = .{},
    shading: ShadingGeometry = .{},
    dpdx: Vec3 = .{},
    dpdy: Vec3 = .{},
    dudx: Float = 0,
    dvdx: Float = 0,
    dudy: Float = 0,
    dvdy: Float = 0,
    time: Float = 0,
    material_id: i32 = -1,
    area_light_id: i32 = -1,
    medium_inside: i32 = -1,
    medium_outside: i32 = -1,
    face_index: i32 = 0,
    shape_id: u32 = 0,
    prim_id: u32 = 0,

    /// Equal medium IDs mark a surface without a transition. The incoming
    /// medium can still differ from both IDs.
    pub inline fn getMedium(si: *const SurfaceInteraction, w: Vec3, ray_medium_id: i32) i32 {
        if (si.medium_inside == si.medium_outside) return ray_medium_id;
        return boundaryMedium(si.n, w, si.medium_inside, si.medium_outside);
    }

    // SetShadingGeometry keeps the f32 threshold in FP64. Even the
    // largest finite double needs at most 38 divisions. The bound also
    // terminates on infinite inputs when the squared length overflows.
    pub inline fn setShadingTangents(si: *SurfaceInteraction, du: Vec3, dv: Vec3) void {
        const limit: Float = @as(f32, 1e16);
        si.shading.dpdu = du;
        si.shading.dpdv = dv;
        var i: u32 = 0;
        while (i < 38 and (si.shading.dpdu.lenSq() > limit or si.shading.dpdv.lenSq() > limit)) : (i += 1) {
            si.shading.dpdu = si.shading.dpdu.div(1e8);
            si.shading.dpdv = si.shading.dpdv.div(1e8);
        }
    }

    pub inline fn shadingFrame(si: *const SurfaceInteraction) Frame {
        var ns = si.shading.n;
        var ns_l2 = ns.lenSq();
        if (!(ns_l2 > 0.0) or !m.cfIsfinite(ns_l2)) {
            ns = si.n;
            ns_l2 = ns.lenSq();
            if (!(ns_l2 > 0.0) or !m.cfIsfinite(ns_l2)) return Frame.identity();
        }
        return frameFromShading(si.shading.dpdu, ns);
    }
};

pub inline fn frameFromShading(dpdu: Vec3, ns: Vec3) Frame {
    const length = dpdu.len();
    if (!(length > 0.0) or !m.cfIsfinite(length)) return Frame.fromZ(ns);
    const x = dpdu.div(length);
    const f = Frame.fromXZ(x, ns);
    return if (f.y.lenSq() > 0.0) f else Frame.fromZ(ns);
}

test "PCG reference draws, bounded rejection and signed advance" {
    const t = std.testing;
    const draws = [_]u32{ 0xa15c02b7, 0x7b47f409, 0xba1d3330, 0x83d2f293, 0xbfa4784b, 0xcbed606e };
    var rng = PbrtRNG.init(54, 42);
    for (draws) |x| try t.expectEqual(x, rng.nextU32());
    rng.advance(-6);
    try t.expectEqual(@as(f32, @floatFromInt(draws[0])) * 0x1p-32, rng.nextF32());
    try t.expectEqual(@as(f64, @floatFromInt(0x7b47f409ba1d3330)) * 0x1p-64, rng.nextF64());
    rng.setSequence(54, 42);
    try t.expectEqual(0, rng.nextU32Bounded(1));
    // This bound rejects draw 1 and accepts draw 2.
    try t.expectEqual(draws[2] - 0x80000001, rng.nextU32Bounded(0x80000001));
    rng.advance(0x100000003);
    rng.advance(-0x100000003);
    try t.expectEqual(draws[3], rng.nextU32());
    const pair = [_]u64{ 0x100000000, 0x0706050403020100 };
    try t.expectEqual(murmurHash64A(std.mem.asBytes(&pair), 0), hashU64Pair(pair[0], pair[1]));
    try t.expect(hashU64Pair(pair[0], pair[1]) != hashU64Pair(pair[1], pair[0]));
    try t.expectEqual(0x4000000080000001, reverseBits64(0x8000000100000002));
    try t.expect(!isPow2(0) and !isPow2(3) and isPow2(0x80000000));
}

test "bounds intersections distinguish touching and separated faces" {
    const t = std.testing;
    const a = Bounds2i.init(Point2i.init(5, -1), Point2i.init(-3, 7));
    const b = Bounds2i.init(Point2i.init(1, 2), Point2i.init(9, 8));
    try t.expectEqual(64, a.area());
    try t.expectEqual(20, a.intersect(b).area());
    try t.expectEqual(0, a.intersect(Bounds2i.empty()).area());
    const box = Bounds3.init(Vec3.init(6, -1, 4), Vec3.init(-2, 3, 0));
    var face = Bounds3.init(Vec3.init(6, 1, 2), Vec3.init(7, 4, 3));
    try t.expect(box.overlaps(face));
    const overlap = box.intersect(face);
    try t.expectEqual(Vec3.init(6, 1, 2), overlap.pmin);
    try t.expectEqual(Vec3.init(6, 3, 3), overlap.pmax);
    face.pmin.x = nextFloatUp(6);
    try t.expect(!box.overlaps(face));
    const u = Vec3.init(0.25, 0.5, 0.75);
    const p = box.lerp(u);
    try t.expectEqual(Vec3.init(0, 1, 3), p);
    try t.expectEqual(u, box.offset(p));
}

test "vector products, spherical angles and frame conversion" {
    const t = std.testing;
    const p = Vec2.init(-3, 4);
    try t.expectEqual(Vec2.init(-9, -16), p.mul(p.neg()));
    try t.expectEqual(@as(Float, 7), p.dot(p.abs()));
    const a = Vec3.init(0, -3, 4);
    const w = a.normYFirst();
    try t.expectApproxEqAbs(@as(Float, 5), a.dotYFirst(w), 1e-6);
    try t.expectEqual(@as(Float, -6), a.mul(Vec3.init(1, 2, 3)).minComp());
    try t.expectApproxEqAbs(@as(Float, 0.75), tanTheta(w), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1), sin2Phi(w), 1e-6);
    try t.expectEqual(@as(Float, 0), cos2Phi(w));
    const q = Vec4.init(-2, 3, 4, 1);
    try t.expectEqual(@as(Float, 30), q.dot(q));
    const mat = Mat3{ .m = .{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } } };
    try t.expectEqual(Vec3.init(16, 17, 18), mat.transpose().mulVec(a));
    const frame = Frame.identity();
    try t.expectEqual(a, frame.fromLocal(frame.toLocal(a)));
}

test "interval duplicate keys, compensated products and Bessel branches" {
    const t = std.testing;
    var xs: [41]f32 = undefined;
    for (&xs, 0..) |*x, i| x.* = @floatFromInt(i / 2);
    for (0..23) |j| {
        const i = @as(i32, @intCast(j)) - 1;
        const expected: usize = @intCast(@min(39, @max(0, 2 * i + 1)));
        try t.expectEqual(expected, findInterval(f32, &xs, @floatFromInt(i)));
    }
    try t.expect(safeDiv(3, 0) == 0 and safeDiv(3, 2) == 1.5);
    try t.expect(poly2(-2, 1, 2, 3) == 9);
    try t.expect(diffOfProductsD(1 + 0x1p-52, 1 - 0x1p-52, 1, 1) == -0x1p-104);
    try t.expect(besselI0(0) == 1 and logBesselI0(0) == 0);
    try t.expectApproxEqAbs(@as(Float, 2.279585302336067), besselI0(-2), 5e-7);
    try t.expectApproxEqAbs(@as(Float, 0.823993541482956), logBesselI0(2), 5e-7);
    try t.expectApproxEqAbs(@as(Float, 13.698673355675437), logBesselI0(16), 1e-6);
}
