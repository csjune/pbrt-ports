// SPDX-License-Identifier: Apache-2.0
// Native implementation of data/math/cpu/trig.h.
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const t = @import("tables.zig");

pub const Kind = enum { sin, cos, tan };
const Reduced = struct { angle: DD, quadrant: u2 };

fn word(words: *const [43]u32, bit: usize) u32 {
    const i = bit >> 5;
    const pair = words[i] | (@as(u64, words[i + 1]) << 32);
    return @truncate(pair >> @as(u6, @intCast(bit & 31)));
}

// Payne-Hanek: multiply the 53-bit significand by floor(2^1280 * 2/pi).
// The quadrant and 192 fractional bits remain available even at DBL_MAX.
fn reduceLarge(x: f64) Reduced {
    const u = ar.bits(x);
    const m = (u & 0xfffffffffffff) | (1 << 52);
    var words: [43]u32 = @splat(0);
    inline for (0..2) |j| {
        var carry: u64 = 0;
        const limb: u64 = @as(u32, @truncate(m >> (32 * j)));
        for (t.two_over_pi, 0..) |digit, i| {
            const value = limb * digit + words[i + j] + carry;
            words[i + j] = @truncate(value);
            carry = value >> 32;
        }
        words[40 + j] = @truncate(carry);
    }
    const point: usize = @intCast(1280 + 52 + 1023 - (u >> 52));
    const up = word(&words, point - 32) >> 31;
    const q: u2 = @truncate(word(&words, point) +% up);
    // Complement before conversion to retain leading digits near one.
    var r = DD.of(0);
    var i: usize = 6;
    while (i != 0) : (i -= 1) {
        const z = word(&words, point - 32 * i);
        r = r.add(DD.of(@floatFromInt(if (up != 0) ~z else z)));
        r = DD.init(r.hi * 0x1p-32, r.lo * 0x1p-32);
    }
    return .{ .angle = (if (up != 0) r.neg() else r).mul(t.half_pi), .quadrant = q };
}

fn reduce(x: f64, comptime precise: bool) Reduced {
    if (x <= 0x1.921fb54442d18p-1) return .{ .angle = DD.of(x), .quadrant = 0 };
    if (precise or x >= 0x1p18) return reduceLarge(x);
    const k = ar.nearest(x * 0x1.45f306dc9c883p-1);
    const r = DD.sum(x - k * t.split_pi[0], -k * t.split_pi[1]);
    if (@abs(r.hi) < 0x1p-15) return reduceLarge(x);
    return .{
        .angle = DD.fastSum(r.hi, r.lo - k * t.split_pi[2]),
        .quadrant = @truncate(@as(u32, @intFromFloat(k))),
    };
}

const Phase = struct {
    s: DD,
    c: DD,

    fn rotate(p: Phase, q: u2) Phase {
        return switch (q) {
            0 => p,
            1 => .{ .s = p.c, .c = p.s.neg() },
            2 => .{ .s = p.s.neg(), .c = p.c.neg() },
            3 => .{ .s = p.c.neg(), .c = p.s },
        };
    }

    fn value(p: Phase, comptime kind: Kind) DD {
        return switch (kind) {
            .sin => p.s,
            .cos => p.c,
            .tan => p.s.div(p.c),
        };
    }
};

// Rotate the nearest tabulated phase by h, with |h| <= 1/256. Near a
// rounding boundary repeat the series and addition in extended precision.
fn phase(x: f64, comptime precise: bool) Phase {
    const reduced = reduce(x, precise);
    const a = reduced.angle;
    const k = ar.nearest(a.hi * 128);
    const entry = t.phases[@intFromFloat(@abs(k))];
    const s = if (k < 0) entry[0].neg() else entry[0];
    const c = entry[1];
    if (precise) {
        const h = DD.sum(a.hi - k * 0x1p-7, a.lo);
        const z = h.mul(h);
        var ds = t.sin_coeff[5];
        var dc = t.cos_coeff[5];
        inline for (0..5) |i| {
            ds = t.sin_coeff[4 - i].add(ds.mul(z));
            dc = t.cos_coeff[4 - i].add(dc.mul(z));
        }
        ds = h.add(h.mul(z.mul(ds)));
        dc = z.mul(dc);
        const result = Phase{
            .s = s.add(c.mul(ds).add(s.mul(dc))),
            .c = c.add(s.mul(ds.neg()).add(c.mul(dc))),
        };
        return result.rotate(reduced.quadrant);
    }
    const h = a.hi - k * 0x1p-7;
    const z = h * h;
    var ds = t.sin_coeff[3].hi;
    var dc = t.cos_coeff[3].hi;
    inline for (0..3) |i| {
        ds = t.sin_coeff[2 - i].hi + z * ds;
        dc = t.cos_coeff[2 - i].hi + z * dc;
    }
    ds = (h * z) * ds + (a.lo - (0.5 * z) * a.lo);
    dc = z * dc - a.lo * h;
    const u = DD.prod(c.hi, h);
    const v = DD.prod(-s.hi, h);
    const sn = DD.sum(s.hi, u.hi);
    const cs = DD.sum(c.hi, v.hi);
    const se = (s.lo + u.lo) + (c.lo * h + (c.hi * ds + s.hi * dc));
    const ce = (c.lo + v.lo) + (-s.lo * h + (c.hi * dc - s.hi * ds));
    const result = Phase{ .s = DD.fastSum(sn.hi, sn.lo + se), .c = DD.fastSum(cs.hi, cs.lo + ce) };
    return result.rotate(reduced.quadrant);
}

pub fn binary64(x: f64, comptime kind: Kind) f64 {
    const a = @abs(x);
    if (!(a < ar.inf)) return ar.nan;
    if (a < 0x1p-27) return if (kind == .cos) 1 else x;
    var y = phase(a, false).value(kind);
    if (y.nearMidpoint(0x1p-9)) y = phase(a, true).value(kind);
    return if (kind != .cos and x < 0) -y.hi else y.hi;
}

pub fn binary32(x: f32, comptime kind: Kind) f32 {
    const a: f64 = @abs(x);
    if (!(a < ar.inf)) return @floatCast(ar.nan);
    if (a < 0x1p-13) return if (kind == .cos) 1 else x;
    var r: f64 = undefined;
    var q: u2 = undefined;
    if (a < 0x1p18) {
        const k = ar.nearest(a * 0x1.45f306dc9c883p-1);
        q = @truncate(@as(u32, @intFromFloat(k)));
        r = ar.fma(-k, t.half_pi.hi, a);
        r = ar.fma(-k, t.half_pi.lo, r);
    } else {
        const reduced = reduceLarge(a);
        r = reduced.angle.hi;
        q = reduced.quadrant;
    }
    const i = ar.nearest(r * 128);
    const entry = t.phases[@intFromFloat(@abs(i))];
    const h = r - i * 0x1p-7;
    const z = h * h;
    const ds = h + (h * z) * (t.sin_coeff[0].hi + z * t.sin_coeff[1].hi);
    const dc = z * (t.cos_coeff[0].hi + z * (t.cos_coeff[1].hi + z * t.cos_coeff[2].hi));
    const s = if (i < 0) -entry[0].hi else entry[0].hi;
    const c = entry[1].hi;
    const sn = s + (c * ds + s * dc);
    const cs = c + (c * dc - s * ds);
    const rotated = (Phase{ .s = DD.of(sn), .c = DD.of(cs) }).rotate(q);
    const y = switch (kind) {
        .sin => rotated.s.hi,
        .cos => rotated.c.hi,
        .tan => rotated.s.hi / rotated.c.hi,
    };
    const f: f32 = if (ar.nearFloatMidpoint(y, 128)) phase(a, true).value(kind).toFloat() else @floatCast(y);
    return if (kind != .cos and x < 0) -f else f;
}
