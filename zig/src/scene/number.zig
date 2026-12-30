// SPDX-License-Identifier: Apache-2.0
//! Strict decimal scene tokens and decimal/hexadecimal CLI arguments.
//! Round directly to the destination precision, including subnormals.
const std = @import("std");

// Every rounding boundary has at most 769 significant decimal digits.
// Keeping 800 plus a sticky bit bounds the largest denominator by 10^1123.
// The division remainder, even doubled, fits in 128 limbs.
const Big = struct {
    limb: [128]u32 = undefined,
    len: usize = 0,

    fn mulAdd(a: *Big, factor: u32, digit: u32) void {
        var carry: u64 = digit;
        for (a.limb[0..a.len]) |*word| {
            const v = @as(u64, word.*) * factor + carry;
            word.* = @truncate(v);
            carry = v >> 32;
        }
        if (carry != 0) {
            a.limb[a.len] = @intCast(carry);
            a.len += 1;
        }
    }

    fn atLeast(a: *const Big, b: *const Big) bool {
        if (a.len != b.len) return a.len > b.len;
        var i = a.len;
        while (i > 0) {
            i -= 1;
            if (a.limb[i] != b.limb[i]) return a.limb[i] > b.limb[i];
        }
        return true;
    }

    fn subtract(a: *Big, b: *const Big) void {
        var borrow: u64 = 0;
        for (a.limb[0..a.len], 0..) |*word, i| {
            const v = @as(u64, word.*) -% (if (i < b.len) b.limb[i] else 0) -% borrow;
            word.* = @truncate(v);
            borrow = v >> 63;
        }
        while (a.len != 0 and a.limb[a.len - 1] == 0) a.len -= 1;
    }
};

fn pack(comptime T: type, significand: u64, exponent: i64, sticky: bool, cli: bool) ?T {
    const fraction = if (T == f32) 23 else 52;
    const bias = if (T == f32) 127 else 1023;
    const min_bit = 1 - bias - fraction;
    const left = @clz(significand);
    const sig = significand << @intCast(left);
    const scale = exponent - left;
    const leading = scale + 63;
    if (leading < min_bit - 1 or leading > bias) {
        if (cli) return null;
        return if (leading > bias) std.math.inf(T) else 0.0;
    }
    const shift = @max(63 - fraction, min_bit - scale);
    const half = @as(u64, 1) << @intCast(shift - 1);
    var kept = if (shift == 64) 0 else sig >> @intCast(shift);
    const tail = sticky or sig & (half - 1) != 0;
    if (sig & half != 0 and (tail or kept & 1 != 0)) kept += 1;

    // The first normal is reached by full-precision rounding only within
    // a quarter subnormal step. Other inexact tiny values fail on the CLI.
    if (cli and leading < 1 - bias and (tail or sig & half != 0) and
        !(kept == 1 << fraction and sig & (half >> 1) != 0)) return null;
    const field: u64 = if (leading < 1 - bias) 0 else @intCast(leading + bias - 1);
    const bits = (field << fraction) + kept;
    if (cli and bits >= (2 * bias + 1) << fraction) return null;
    const UInt = if (T == f32) u32 else u64;
    return @as(T, @bitCast(@as(UInt, @intCast(bits))));
}

fn decimal(comptime T: type, first: []const u8, digits: i32, e: i64, sticky: bool, cli: bool) ?T {
    if (e + digits < -323 or e + digits > 309) {
        if (cli) return null;
        return if (e + digits > 309) std.math.inf(T) else 0.0;
    }
    var a = Big{};
    var b = Big{};
    b.mulAdd(1, 1);
    var remaining = digits;
    for (first) |c| {
        if (c == '.') continue;
        a.mulAdd(10, c - '0');
        remaining -= 1;
        if (remaining == 0) break;
    }

    const scaled = if (e < 0) &b else &a;
    var k = @abs(e);
    while (k >= 9) : (k -= 9) scaled.mulAdd(1000000000, 0);
    while (k != 0) : (k -= 1) scaled.mulAdd(10, 0);

    // Align the numerator just below the denominator and recover 64
    // significant bits by long division, retaining a nonzero remainder.
    var scale: i64 = 0;
    while (a.atLeast(&b)) {
        const step: u5 = if (b.len + 1 < a.len) 31 else 1;
        b.mulAdd(@as(u32, 1) << step, 0);
        scale += step;
    }
    while (a.len + 1 < b.len) {
        a.mulAdd(1 << 31, 0);
        scale -= 31;
    }
    var sig: u64 = 0;
    while (sig < 1 << 63 and a.len != 0) {
        a.mulAdd(2, 0);
        scale -= 1;
        sig <<= 1;
        if (a.atLeast(&b)) {
            a.subtract(&b);
            sig |= 1;
        }
    }
    return pack(T, sig, scale, sticky or a.len != 0, cli);
}

const powers = [23]f64{
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,
    1e8,  1e9,  1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
    1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
};

pub fn parse(comptime T: type, s: []const u8, cli: bool) ?T {
    var i: usize = 0;
    if (cli) {
        while (i < s.len and std.ascii.isWhitespace(s[i])) i += 1;
    }
    if (i == s.len) return null;
    const neg = s[i] == '-';
    if (neg or s[i] == '+') i += 1;
    const hex = cli and s.len - i >= 2 and s[i] == '0' and (s[i + 1] | 32) == 'x';
    if (hex) i += 2;
    const step: i64 = if (hex) 4 else 1;
    var first: ?usize = null;
    var any = false;
    var point = false;
    var sticky = false;
    var digits: i32 = 0;
    var e: i64 = 0;
    var sig: u64 = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '.' and !point) {
            point = true;
            continue;
        }
        var d = c -% '0';
        if (d >= 10) {
            if (!hex or (c | 32) -% 'a' >= 6) break;
            d = (c | 32) - 'a' + 10;
        }
        any = true;
        if (point) e -= step;
        if (first == null) {
            if (d == 0) continue;
            first = i;
        }
        if (hex and sig < 1 << 60) {
            sig = (sig << 4) | d;
        } else if (!hex and digits < 800) {
            if (digits < 15) sig = sig * 10 + d;
            digits += 1;
        } else {
            e += step;
            sticky = sticky or d != 0;
        }
    }
    if (!any) return null;
    const marker: u8 = if (hex) 'p' else 'e';
    if (i < s.len and (s[i] | 32) == marker) {
        i += 1;
        const negative = i < s.len and s[i] == '-';
        if (i < s.len and (negative or s[i] == '+')) i += 1;
        if (i == s.len or !std.ascii.isDigit(s[i])) return null;
        var exp: i64 = 0;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {
            if (exp < 1 << 55) exp = exp * 10 + (s[i] - '0');
        }
        e += if (negative) -exp else exp;
    }
    if (i != s.len) return null;
    if (sig == 0) return if (neg) -0.0 else 0.0;
    if (!hex and digits <= 15 and e >= -22 and e <= 22) {
        // One binary64 rounding suffices except at a binary32 midpoint.
        const m: f64 = @floatFromInt(sig);
        const v = if (e < 0) m / powers[@intCast(-e)] else m * powers[@intCast(e)];
        if (T == f64 or @as(u64, @bitCast(v)) & 0x1fffffff != 0x10000000)
            return @floatCast(if (neg) -v else v);
    }
    const parsed = if (hex) pack(T, sig, e, sticky, cli) else decimal(T, s[first.?..i], digits, e, sticky, cli);
    const value = parsed orelse return null;
    return if (neg) -value else value;
}

test "scene tokens and CLI numbers round directly to their destination" {
    const check = struct {
        fn bits(comptime T: type, cli: bool, s: []const u8, expected: ?u64) !void {
            const UInt = if (T == f32) u32 else u64;
            const actual: ?u64 = if (parse(T, s, cli)) |v| @as(UInt, @bitCast(v)) else null;
            try std.testing.expectEqual(expected, actual);
        }
    }.bits;

    // Binary32 midpoints, exact and inexact underflow, exponent limits.
    try check(f32, false, "0.5000000298023223876953125", 0x3f000000);
    try check(f32, false, "0.50000002980232238770", 0x3f000001);
    try check(f32, false, "50000002980232238770e-20", 0x3f000001);
    try check(f32, true, "0.5000000298023223876953125", 0x3f000000);
    try check(f32, true, "0.50000002980232238770", 0x3f000001);
    try check(f32, true, "50000002980232238770e-20", 0x3f000001);
    try check(f32, true, "0x1p-2", 0x3e800000);
    try check(f32, true, "0X1.8P-1", 0x3f400000);
    try check(f32, true, " \t+0X.8P+1", 0x3f800000);
    try check(f32, true, "-0x0p99999999999999999999", 0x80000000);
    try check(f32, true, "0x1.000001p0", 0x3f800000);
    try check(f32, true, "0x1.00000100000000000001p0", 0x3f800001);
    try check(f32, true, "0x1p-149", 0x00000001);
    try check(f32, true, "140129846432481707092372958328991613128026194187651577175706828388979108268586060148663818836212158203125e-149", 0x00000001);
    try check(f32, true, "1.17549435e-38", 0x00800000);
    try check(f32, true, "0x1.ffffffp-127", 0x00800000);
    try check(f32, true, "0x1.fffffep-127", null);
    try check(f32, true, "0x1.000001p-127", null);
    try check(f32, true, "0x1.1p-149", null);
    try check(f32, true, "1e-40", null);
    try check(f32, true, "0x1p128", null);
    try check(f32, true, "1e99999999999999999999999", null);
    try check(f32, false, "0x1.8p-1", null);
    try check(f32, false, "-1e-99999999999999999999", 0x80000000);
    try check(f32, false, "1e+", null);

    // Binary64 midpoints, exact and inexact underflow, exponent limits.
    try check(f64, false, "0.500000000000000055511151231257827021181583404541015625", 0x3fe0000000000000);
    try check(f64, false, "0.50000000000000005552", 0x3fe0000000000001);
    try check(f64, false, "50000000000000005552e-20", 0x3fe0000000000001);
    try check(f64, true, "0.500000000000000055511151231257827021181583404541015625", 0x3fe0000000000000);
    try check(f64, true, "0.50000000000000005552", 0x3fe0000000000001);
    try check(f64, true, "50000000000000005552e-20", 0x3fe0000000000001);
    try check(f64, true, "0x1p-2", 0x3fd0000000000000);
    try check(f64, true, "0X1.8P-1", 0x3fe8000000000000);
    try check(f64, true, " \t+0X.8P+1", 0x3ff0000000000000);
    try check(f64, true, "-0x0p99999999999999999999", 0x8000000000000000);
    try check(f64, true, "0x1.00000000000008p0", 0x3ff0000000000000);
    try check(f64, true, "0x1.00000000000008000001p0", 0x3ff0000000000001);
    try check(f64, true, "0x1p-1074", 0x0000000000000001);
    try check(f64, true, "4940656458412465441765687928682213723650598026143247644255856825006755072702087518652998363616359923797965646954457177309266567103559397963987747960107818781263007131903114045278458171678489821036887186360569987307230500063874091535649843873124733972731696151400317153853980741262385655911710266585566867681870395603106249319452715914924553293054565444011274801297099995419319894090804165633245247571478690147267801593552386115501348035264934720193790268107107491703332226844753335720832431936092382893458368060106011506169809753078342277318329247904982524730776375927247874656084778203734469699533647017972677717585125660551199131504891101451037862738167250955837389733598993664809941164205702637090279242767544565229087538682506419718265533447265625e-1074", 0x0000000000000001);
    try check(f64, true, "2.2250738585072014e-308", 0x0010000000000000);
    try check(f64, true, "0x1.fffffffffffff8p-1023", 0x0010000000000000);
    try check(f64, true, "0x1.fffffffffffffp-1023", null);
    try check(f64, true, "0x1.00000000000008p-1023", null);
    try check(f64, true, "0x1.1p-1074", null);
    try check(f64, true, "1e-310", null);
    try check(f64, true, "0x1p1024", null);
    try check(f64, true, "1e99999999999999999999999", null);
    try check(f64, false, "0x1.8p-1", null);
    try check(f64, false, "-1e-99999999999999999999", 0x8000000000000000);
    try check(f64, false, "1e+", null);
}

test "long decimal exponents preserve scene and CLI range rules" {
    var text: [10008]u8 = undefined;
    text[0] = '5';
    @memset(text[1..10000], '0');
    @memcpy(text[10000..], "e-100000");
    inline for (.{ f32, f64 }) |T| {
        try std.testing.expectEqual(@as(?T, 0.5), parse(T, text[0..10007], true));
        try std.testing.expectEqual(@as(?T, 0.0), parse(T, &text, false));
        try std.testing.expectEqual(@as(?T, null), parse(T, &text, true));
    }
}
