// Binary32 values in PLY and the two EXR camera transforms use the
// shortest round-trip spelling from pbrt-v4 FloatToString.
const std = @import("std");
const pbrt = @import("pbrt");
const types = pbrt.types;
const math = pbrt.math;

const g_pow10_d: [23]f64 = .{
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
};

const g_pow10_i: [10]i64 = .{
    1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000,
};

fn mulPow10D(x_in: f64, p_in: i32) f64 {
    var x = x_in;
    var p = p_in;
    if (p == 0)
        return x;
    if (p > 0) {
        while (p > 22) {
            x *= 1e22;
            p -= 22;
        }
        return x * g_pow10_d[@intCast(p)];
    }
    var np = -p;
    while (np > 22) {
        x /= 1e22;
        np -= 22;
    }
    return x / g_pow10_d[@intCast(np)];
}

fn append(buf: *[32]u8, cursor: *usize, bytes: []const u8) void {
    @memcpy(buf[cursor.*..][0..bytes.len], bytes);
    cursor.* += bytes.len;
}

fn put(buf: *[32]u8, cursor: *usize, byte: u8) void {
    buf[cursor.*] = byte;
    cursor.* += 1;
}

pub fn compact(buffer: *[32]u8, v: f32) []const u8 {
    const bits = types.f32ToU32(v);
    const neg = (bits >> 31) != 0;
    const abs_b = bits & 0x7FFF_FFFF;
    const exp_b = abs_b >> 23;

    if (exp_b == 255) {
        if ((abs_b & 0x7F_FFFF) != 0) return "NaN";
        return if (neg) "-Inf" else "Inf";
    }
    if (abs_b == 0) return if (neg) "-0" else "0";

    const abs_f = types.u32ToF32(abs_b);
    const d: f64 = @floatCast(abs_f);
    var e10: i32 = 0;
    const steps = [6]i32{ 32, 16, 8, 4, 2, 1 };
    if (d >= 10.0) {
        for (steps) |st| {
            const cand = e10 + st;
            if (d >= mulPow10D(1.0, cand))
                e10 = cand;
        }
    } else if (d < 1.0) {
        for (steps) |st| {
            const cand = e10 - st;
            if (d < mulPow10D(1.0, cand + 1))
                e10 = cand;
        }
    }
    while (d >= mulPow10D(1.0, e10 + 1))
        e10 += 1;
    while (d < mulPow10D(1.0, e10))
        e10 -= 1;

    var best_m: i64 = 0;
    var best_ep: i32 = e10;
    var found = false;
    var m0_last: i64 = 0;

    var k: usize = 1;
    while (k <= 9) : (k += 1) {
        const p: i32 = e10 - @as(i32, @intCast(k - 1));
        const scaled = mulPow10D(d, -p);
        const m0: i64 = @intFromFloat(math.floor(scaled + 0.5));
        m0_last = m0;
        const p10k = g_pow10_i[k];
        const p10km1 = g_pow10_i[k - 1];

        var best_err: f64 = std.math.floatMax(f64);
        var best_odd: i64 = 2;
        const dm = [3]i64{ 0, -1, 1 };
        for (dm) |delta| {
            const m_raw = m0 + delta;
            if (m_raw <= 0)
                continue;
            var m_cur = m_raw;
            var ep_cur = e10;
            var peff = p;
            if (m_raw >= p10k) {
                m_cur = @divTrunc(m_raw, 10);
                ep_cur = e10 + 1;
                peff = p + 1;
            } else if (m_raw < p10km1) {
                continue;
            }
            const cand_d = mulPow10D(@floatFromInt(m_cur), peff);
            const cand_f: f32 = @floatCast(cand_d);
            if (types.f32ToU32(cand_f) != abs_b)
                continue;
            const err = math.fabs(cand_d - d);
            const odd = m_cur & 1;
            if (!found or err < best_err or (err == best_err and odd < best_odd)) {
                found = true;
                best_err = err;
                best_odd = odd;
                best_m = m_cur;
                best_ep = ep_cur;
            }
        }
        if (found)
            break;
    }

    var tm: i64 = if (found) best_m else m0_last;
    const ep: i32 = if (found) best_ep else e10;
    while (tm >= 10 and @rem(tm, 10) == 0)
        tm = @divTrunc(tm, 10);

    var rev: [16]u8 = undefined;
    var digs: [16]u8 = undefined;
    var nd: usize = 0;
    while (true) {
        rev[nd] = @as(u8, @intCast(@rem(tm, 10))) + '0';
        nd += 1;
        tm = @divTrunc(tm, 10);
        if (tm <= 0) break;
    }
    for (0..nd) |idx| {
        digs[idx] = rev[nd - 1 - idx];
    }

    var cursor: usize = 0;
    if (neg)
        put(buffer, &cursor, '-');

    if (ep >= -6 and ep <= 8) {
        const nd_i: i32 = @intCast(nd);
        if (ep >= nd_i - 1) {
            append(buffer, &cursor, digs[0..nd]);
            const zeros: usize = @intCast(ep - (nd_i - 1));
            for (0..zeros) |_| put(buffer, &cursor, '0');
        } else if (ep >= 0) {
            const n_pre: usize = @intCast(ep + 1);
            append(buffer, &cursor, digs[0..n_pre]);
            put(buffer, &cursor, '.');
            append(buffer, &cursor, digs[n_pre..nd]);
        } else {
            append(buffer, &cursor, "0.");
            const zeros: usize = @intCast(-ep - 1);
            for (0..zeros) |_| put(buffer, &cursor, '0');
            append(buffer, &cursor, digs[0..nd]);
        }
    } else {
        put(buffer, &cursor, digs[0]);
        if (nd > 1) {
            put(buffer, &cursor, '.');
            append(buffer, &cursor, digs[1..nd]);
        }
        put(buffer, &cursor, 'e');
        const digits = std.fmt.bufPrint(buffer[cursor..], "{d}", .{ep}) catch unreachable;
        cursor += digits.len;
    }
    return buffer[0..cursor];
}
