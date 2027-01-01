// zig/src/codec/img_png.zig — Zero-CRT PNG reader & writer (all color types, 1/2/4/8/16-bit, Adam7, linear alpha).
// Ported faithfully from c/src/codec/img_png.c.
const std = @import("std");
const ctypes = @import("types.zig");
const deflate = @import("deflate.zig");
const sys_types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const fs = @import("../sys/fs.zig");

pub const Error = error{
    InvalidPng,
    UnsupportedFormat,
    CorruptChunk,
    ImageTooLarge,
};

// Exact 256-entry U8 sRGB -> linear float LUT (IEC 61966-2-1, matches pbrt-v4 & c/ bit-for-bit).
pub const srgb_u8_to_linear = [256]f32{
    0.0,           0x1.3e4568p-12, 0x1.3e4568p-11, 0x1.dd681cp-11,
    0x1.3e4568p-10, 0x1.8dd6c2p-10, 0x1.dd681cp-10, 0x1.167cbap-9,
    0x1.3e4568p-9,  0x1.660e16p-9,  0x1.8dd6c2p-9,  0x1.b6a314p-9,
    0x1.e1e314p-9,  0x1.07c386p-8,  0x1.1fcc26p-8,  0x1.390ff6p-8,
    0x1.53936ap-8,  0x1.6f5adap-8,  0x1.8c6a8ep-8,  0x1.aac6bap-8,
    0x1.ca737ap-8,  0x1.eb74d6p-8,  0x1.06e76ap-7,  0x1.18c2a4p-7,
    0x1.2b4e06p-7,  0x1.3e8b78p-7,  0x1.527cdp-7,   0x1.6723e8p-7,
    0x1.7c828cp-7,  0x1.929a8p-7,   0x1.a96d8ep-7,  0x1.c0fd62p-7,
    0x1.d94bb8p-7,  0x1.f25a3ep-7,  0x1.06154ep-6,  0x1.135f3ap-6,
    0x1.210bb2p-6,  0x1.2f1b8ap-6,  0x1.3d8f8p-6,   0x1.4c6862p-6,
    0x1.5ba6f6p-6,  0x1.6b4bfep-6,  0x1.7b583cp-6,  0x1.8bcc6ep-6,
    0x1.9ca956p-6,  0x1.adefa6p-6,  0x1.bfa01cp-6,  0x1.d1bb6ep-6,
    0x1.e44252p-6,  0x1.f7357ep-6,  0x1.054adp-5,   0x1.0f31b6p-5,
    0x1.194fc8p-5,  0x1.23a55cp-5,  0x1.2e32c6p-5,  0x1.38f85cp-5,
    0x1.43f672p-5,  0x1.4f2d5ep-5,  0x1.5a9d7p-5,   0x1.6646fap-5,
    0x1.722a56p-5,  0x1.7e47c6p-5,  0x1.8a9fa2p-5,  0x1.973238p-5,
    0x1.a3ffd6p-5,  0x1.b108ccp-5,  0x1.be4d68p-5,  0x1.cbcdf6p-5,
    0x1.d98ac2p-5,  0x1.e78418p-5,  0x1.f5ba42p-5,  0x1.0216c8p-4,
    0x1.096f22p-4,  0x1.10e65cp-4,  0x1.187c9p-4,   0x1.2031e8p-4,
    0x1.280686p-4,  0x1.2ffa9p-4,   0x1.380e28p-4,  0x1.404172p-4,
    0x1.489492p-4,  0x1.5107aap-4,  0x1.599adcp-4,  0x1.624e4cp-4,
    0x1.6b221ap-4,  0x1.74166cp-4,  0x1.7d2b6p-4,   0x1.86611ap-4,
    0x1.8fb7cp-4,   0x1.992f68p-4,  0x1.a2c838p-4,  0x1.ac8254p-4,
    0x1.b65ddap-4,  0x1.c05aeap-4,  0x1.ca79a6p-4,  0x1.d4ba2cp-4,
    0x1.df1c9ep-4,  0x1.e9a11cp-4,  0x1.f447c4p-4,  0x1.ff10b6p-4,
    0x1.04fe08p-3,  0x1.0a84fap-3,  0x1.101d4p-3,   0x1.15c6eap-3,
    0x1.1b8208p-3,  0x1.214ea4p-3,  0x1.272cd2p-3,  0x1.2d1cap-3,
    0x1.331e1cp-3,  0x1.393156p-3,  0x1.3f565ep-3,  0x1.458d4p-3,
    0x1.4bd60cp-3,  0x1.5230dp-3,   0x1.589d9cp-3,  0x1.5f1c8p-3,
    0x1.65ad86p-3,  0x1.6c50bep-3,  0x1.730638p-3,  0x1.79ce02p-3,
    0x1.80a82cp-3,  0x1.8794bep-3,  0x1.8e93c8p-3,  0x1.95a55cp-3,
    0x1.9cc984p-3,  0x1.a4004ep-3,  0x1.ab49ccp-3,  0x1.b2a606p-3,
    0x1.ba1516p-3,  0x1.c196f8p-3,  0x1.c92bcp-3,   0x1.d0d37ep-3,
    0x1.d88e4p-3,   0x1.e05c1p-3,   0x1.e83cfep-3,  0x1.f03118p-3,
    0x1.f83868p-3,  0x1.00297ep-2,  0x1.044072p-2,  0x1.086116p-2,
    0x1.0c8b7p-2,   0x1.10bf86p-2,  0x1.14fd6p-2,   0x1.194502p-2,
    0x1.1d9674p-2,  0x1.21f1c2p-2,  0x1.2656e8p-2,  0x1.2ac5fp-2,
    0x1.2f3ee2p-2,  0x1.33c1c4p-2,  0x1.384e9cp-2,  0x1.3ce56ep-2,
    0x1.418644p-2,  0x1.463124p-2,  0x1.4ae61p-2,   0x1.4fa512p-2,
    0x1.546e3p-2,   0x1.59416ep-2,  0x1.5e1ed2p-2,  0x1.630666p-2,
    0x1.67f82cp-2,  0x1.6cf42ap-2,  0x1.71fa68p-2,  0x1.770aecp-2,
    0x1.7c25bcp-2,  0x1.814adcp-2,  0x1.867a54p-2,  0x1.8bb428p-2,
    0x1.90f86p-2,   0x1.9647p-2,    0x1.9ba01p-2,   0x1.a10394p-2,
    0x1.a67192p-2,  0x1.abea1p-2,   0x1.b16d14p-2,  0x1.b6faa2p-2,
    0x1.bc92cap-2,  0x1.c23582p-2,  0x1.c7e2d6p-2,  0x1.cd9acep-2,
    0x1.d35d6cp-2,  0x1.d92abap-2,  0x1.df02bap-2,  0x1.e4e574p-2,
    0x1.ead2ecp-2,  0x1.f0cb28p-2,  0x1.f6ce2ep-2,  0x1.fcdc04p-2,
    0x1.017a56p-1,  0x1.048c18p-1,  0x1.07a34ap-1,  0x1.0abffp-1,
    0x1.0de20ap-1,  0x1.11099cp-1,  0x1.1436a8p-1,  0x1.176932p-1,
    0x1.1aa13ep-1,  0x1.1ddecap-1,  0x1.2121dep-1,  0x1.246a7ap-1,
    0x1.27b8ap-1,   0x1.2b0c54p-1,  0x1.2e6598p-1,  0x1.31c46ep-1,
    0x1.3528dap-1,  0x1.3892ep-1,   0x1.3c027ep-1,  0x1.3f77bcp-1,
    0x1.42f29cp-1,  0x1.46731cp-1,  0x1.49f94p-1,   0x1.4d850cp-1,
    0x1.511682p-1,  0x1.54ada6p-1,  0x1.584a7ap-1,  0x1.5bedp-1,
    0x1.5f9538p-1,  0x1.63432ap-1,  0x1.66f6d4p-1,  0x1.6ab03cp-1,
    0x1.6e6f62p-1,  0x1.723448p-1,  0x1.75fef4p-1,  0x1.79cf66p-1,
    0x1.7da5ap-1,   0x1.8181a4p-1,  0x1.856378p-1,  0x1.894b1cp-1,
    0x1.8d3892p-1,  0x1.912bdep-1,  0x1.9525p-1,    0x1.9923fep-1,
    0x1.9d28d8p-1,  0x1.a1339p-1,   0x1.a5442cp-1,  0x1.a95aaap-1,
    0x1.ad770ep-1,  0x1.b1995cp-1,  0x1.b5c196p-1,  0x1.b9efbcp-1,
    0x1.be23d8p-1,  0x1.c25dep-1,   0x1.c69ddep-1,  0x1.cae3d2p-1,
    0x1.cf2fc2p-1,  0x1.d381acp-1,  0x1.d7d996p-1,  0x1.dc377ep-1,
    0x1.e09b6cp-1,  0x1.e5055ep-1,  0x1.e97558p-1,  0x1.edeb5cp-1,
    0x1.f2676cp-1,  0x1.f6e98cp-1,  0x1.fb71bcp-1,  1.0,
};

inline fn readBe32(p: []const u8) u32 {
    return std.mem.readInt(u32, p[0..4], .big);
}

inline fn readBe16(p: []const u8) u16 {
    return std.mem.readInt(u16, p[0..2], .big);
}

inline fn writeBe32(p: []u8, v: u32) void {
    std.mem.writeInt(u32, p[0..4], v, .big);
}

inline fn linearToSrgbU8(x: f32) u8 {
    if (x <= 0.0 or math.isnanf(x)) return 0;
    if (x >= 1.0) return 255;
    const s: f32 = if (x <= 0.0031308) (12.92 * x) else (1.055 * math.powf(x, 1.0 / 2.4) - 0.055);
    const q: i32 = @intFromFloat(s * 255.0 + 0.5);
    return @intCast(std.math.clamp(q, 0, 255));
}

inline fn paethPredictor(a: u8, b: u8, c: u8) u8 {
    const ia: i32 = a;
    const ib: i32 = b;
    const ic: i32 = c;
    const pa: u32 = @abs(ib - ic);
    const pb: u32 = @abs(ia - ic);
    const pc: u32 = @abs(ia + ib - 2 * ic);
    const res = if (pb <= pc) b else c;
    return if (pa <= pb and pa <= pc) a else res;
}

const I16x8 = @Vector(8, i16);
const U8x32 = @Vector(32, u8);

inline fn paethVec(a: I16x8, b: I16x8, c: I16x8) I16x8 {
    const db = b - c;
    const da = a - c;
    const dc = da + db;
    const pa = @abs(db);
    const pb = @abs(da);
    const pc = @abs(dc);
    const bc = @select(i16, pb <= pc, b, c);
    const m_a = (pa <= pb) & (pa <= pc);
    return @select(i16, m_a, a, bc);
}

fn pngUnfilterRow(cur: []u8, prev_opt: ?[]const u8, bpp: usize, ftype: u8) bool {
    const row_bytes = cur.len;
    switch (ftype) {
        0 => return true, // None
        1 => { // Sub
            if (bpp == 3 and row_bytes >= 3) {
                var a0 = cur[0];
                var a1 = cur[1];
                var a2 = cur[2];
                var idx: usize = 3;
                while (idx + 3 <= row_bytes) : (idx += 3) {
                    a0 = cur[idx + 0] +% a0;
                    a1 = cur[idx + 1] +% a1;
                    a2 = cur[idx + 2] +% a2;
                    cur[idx + 0] = a0;
                    cur[idx + 1] = a1;
                    cur[idx + 2] = a2;
                }
                while (idx < row_bytes) : (idx += 1) cur[idx] = cur[idx] +% cur[idx - 3];
            } else if (bpp == 4 and row_bytes >= 4) {
                const mask255: I16x8 = .{ 255, 255, 255, 255, 0, 0, 0, 0 };
                var a: I16x8 = .{ cur[0], cur[1], cur[2], cur[3], 0, 0, 0, 0 };
                var idx: usize = 4;
                while (idx + 4 <= row_bytes) : (idx += 4) {
                    const raw: I16x8 = .{ cur[idx], cur[idx + 1], cur[idx + 2], cur[idx + 3], 0, 0, 0, 0 };
                    a = (a + raw) & mask255;
                    cur[idx + 0] = @intCast(a[0]);
                    cur[idx + 1] = @intCast(a[1]);
                    cur[idx + 2] = @intCast(a[2]);
                    cur[idx + 3] = @intCast(a[3]);
                }
                while (idx < row_bytes) : (idx += 1) cur[idx] = cur[idx] +% cur[idx - 4];
            } else {
                var idx = bpp;
                while (idx < row_bytes) : (idx += 1) cur[idx] = cur[idx] +% cur[idx - bpp];
            }
            return true;
        },
        2 => { // Up
            if (prev_opt) |prev| {
                var idx: usize = 0;
                while (idx + 32 <= row_bytes) : (idx += 32) {
                    const vc: U8x32 = cur[idx..][0..32].*;
                    const vp: U8x32 = prev[idx..][0..32].*;
                    cur[idx..][0..32].* = vc +% vp;
                }
                while (idx < row_bytes) : (idx += 1) cur[idx] = cur[idx] +% prev[idx];
            }
            return true;
        },
        3 => { // Average
            if (prev_opt) |prev| {
                if (bpp == 3 and row_bytes >= 3) {
                    const mask255: I16x8 = .{ 255, 255, 255, 0, 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, cur[0]) + (prev[0] >> 1)) & 0xFF),
                        @intCast((@as(u16, cur[1]) + (prev[1] >> 1)) & 0xFF),
                        @intCast((@as(u16, cur[2]) + (prev[2] >> 1)) & 0xFF),
                        0, 0, 0, 0, 0,
                    };
                    cur[0] = @intCast(a[0]);
                    cur[1] = @intCast(a[1]);
                    cur[2] = @intCast(a[2]);
                    var idx: usize = 3;
                    while (idx + 3 <= row_bytes) : (idx += 3) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], 0, 0, 0, 0, 0 };
                        const raw: I16x8 = .{ cur[idx], cur[idx + 1], cur[idx + 2], 0, 0, 0, 0, 0 };
                        a = (raw + ((a + b) >> @as(@Vector(8, u4), @splat(1)))) & mask255;
                        cur[idx + 0] = @intCast(a[0]);
                        cur[idx + 1] = @intCast(a[1]);
                        cur[idx + 2] = @intCast(a[2]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        cur[idx] = cur[idx] +% @as(u8, @intCast((@as(u32, cur[idx - 3]) + @as(u32, prev[idx])) >> 1));
                    }
                } else if (bpp == 4 and row_bytes >= 4) {
                    const mask255: I16x8 = .{ 255, 255, 255, 255, 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, cur[0]) + (prev[0] >> 1)) & 0xFF),
                        @intCast((@as(u16, cur[1]) + (prev[1] >> 1)) & 0xFF),
                        @intCast((@as(u16, cur[2]) + (prev[2] >> 1)) & 0xFF),
                        @intCast((@as(u16, cur[3]) + (prev[3] >> 1)) & 0xFF),
                        0, 0, 0, 0,
                    };
                    cur[0] = @intCast(a[0]);
                    cur[1] = @intCast(a[1]);
                    cur[2] = @intCast(a[2]);
                    cur[3] = @intCast(a[3]);
                    var idx: usize = 4;
                    while (idx + 4 <= row_bytes) : (idx += 4) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], prev[idx + 3], 0, 0, 0, 0 };
                        const raw: I16x8 = .{ cur[idx], cur[idx + 1], cur[idx + 2], cur[idx + 3], 0, 0, 0, 0 };
                        a = (raw + ((a + b) >> @as(@Vector(8, u4), @splat(1)))) & mask255;
                        cur[idx + 0] = @intCast(a[0]);
                        cur[idx + 1] = @intCast(a[1]);
                        cur[idx + 2] = @intCast(a[2]);
                        cur[idx + 3] = @intCast(a[3]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        cur[idx] = cur[idx] +% @as(u8, @intCast((@as(u32, cur[idx - 4]) + @as(u32, prev[idx])) >> 1));
                    }
                } else {
                    const lim = @min(bpp, row_bytes);
                    for (0..lim) |idx| cur[idx] = cur[idx] +% (prev[idx] >> 1);
                    var idx = bpp;
                    while (idx < row_bytes) : (idx += 1) {
                        cur[idx] = cur[idx] +% @as(u8, @intCast((@as(u32, cur[idx - bpp]) + @as(u32, prev[idx])) >> 1));
                    }
                }
            } else {
                var idx = bpp;
                while (idx < row_bytes) : (idx += 1) cur[idx] = cur[idx] +% (cur[idx - bpp] >> 1);
            }
            return true;
        },
        4 => { // Paeth
            if (prev_opt) |prev| {
                if (bpp == 3 and row_bytes >= 3) {
                    const mask255: I16x8 = .{ 255, 255, 255, 0, 0, 0, 0, 0 };
                    var c: I16x8 = .{ prev[0], prev[1], prev[2], 0, 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, cur[0]) + prev[0]) & 0xFF),
                        @intCast((@as(u16, cur[1]) + prev[1]) & 0xFF),
                        @intCast((@as(u16, cur[2]) + prev[2]) & 0xFF),
                        0, 0, 0, 0, 0,
                    };
                    cur[0] = @intCast(a[0]);
                    cur[1] = @intCast(a[1]);
                    cur[2] = @intCast(a[2]);
                    var idx: usize = 3;
                    while (idx + 3 <= row_bytes) : (idx += 3) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], 0, 0, 0, 0, 0 };
                        const raw: I16x8 = .{ cur[idx], cur[idx + 1], cur[idx + 2], 0, 0, 0, 0, 0 };
                        a = (raw + paethVec(a, b, c)) & mask255;
                        c = b;
                        cur[idx + 0] = @intCast(a[0]);
                        cur[idx + 1] = @intCast(a[1]);
                        cur[idx + 2] = @intCast(a[2]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        cur[idx] = cur[idx] +% paethPredictor(cur[idx - 3], prev[idx], prev[idx - 3]);
                    }
                } else if (bpp == 4 and row_bytes >= 4) {
                    const mask255: I16x8 = .{ 255, 255, 255, 255, 0, 0, 0, 0 };
                    var c: I16x8 = .{ prev[0], prev[1], prev[2], prev[3], 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, cur[0]) + prev[0]) & 0xFF),
                        @intCast((@as(u16, cur[1]) + prev[1]) & 0xFF),
                        @intCast((@as(u16, cur[2]) + prev[2]) & 0xFF),
                        @intCast((@as(u16, cur[3]) + prev[3]) & 0xFF),
                        0, 0, 0, 0,
                    };
                    cur[0] = @intCast(a[0]);
                    cur[1] = @intCast(a[1]);
                    cur[2] = @intCast(a[2]);
                    cur[3] = @intCast(a[3]);
                    var idx: usize = 4;
                    while (idx + 4 <= row_bytes) : (idx += 4) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], prev[idx + 3], 0, 0, 0, 0 };
                        const raw: I16x8 = .{ cur[idx], cur[idx + 1], cur[idx + 2], cur[idx + 3], 0, 0, 0, 0 };
                        a = (raw + paethVec(a, b, c)) & mask255;
                        c = b;
                        cur[idx + 0] = @intCast(a[0]);
                        cur[idx + 1] = @intCast(a[1]);
                        cur[idx + 2] = @intCast(a[2]);
                        cur[idx + 3] = @intCast(a[3]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        cur[idx] = cur[idx] +% paethPredictor(cur[idx - 4], prev[idx], prev[idx - 4]);
                    }
                } else {
                    const lim = @min(bpp, row_bytes);
                    for (0..lim) |idx| cur[idx] = cur[idx] +% prev[idx];
                    var idx = bpp;
                    while (idx < row_bytes) : (idx += 1) {
                        cur[idx] = cur[idx] +% paethPredictor(cur[idx - bpp], prev[idx], prev[idx - bpp]);
                    }
                }
            } else {
                var idx = bpp;
                while (idx < row_bytes) : (idx += 1) cur[idx] = cur[idx] +% cur[idx - bpp];
            }
            return true;
        },
        else => return false,
    }
}

/// Fused unfilter + filter-byte compaction directly from src (= dst + y + 1) into dst.
/// Every read from src[idx..] completes before writing dst[idx..], so src > dst is 100% overlap-safe.
fn pngUnfilterRowInto(dst: []u8, src: []const u8, prev_opt: ?[]const u8, bpp: usize, ftype: u8) bool {
    const row_bytes = dst.len;
    switch (ftype) {
        0 => { // None
            std.mem.copyForwards(u8, dst, src[0..row_bytes]);
            return true;
        },
        1 => { // Sub
            if (bpp == 3 and row_bytes >= 3) {
                var a0 = src[0];
                var a1 = src[1];
                var a2 = src[2];
                dst[0] = a0;
                dst[1] = a1;
                dst[2] = a2;
                var idx: usize = 3;
                while (idx + 3 <= row_bytes) : (idx += 3) {
                    const s0 = src[idx + 0];
                    const s1 = src[idx + 1];
                    const s2 = src[idx + 2];
                    a0 = s0 +% a0;
                    a1 = s1 +% a1;
                    a2 = s2 +% a2;
                    dst[idx + 0] = a0;
                    dst[idx + 1] = a1;
                    dst[idx + 2] = a2;
                }
                while (idx < row_bytes) : (idx += 1) dst[idx] = src[idx] +% dst[idx - 3];
            } else if (bpp == 4 and row_bytes >= 4) {
                const mask255: I16x8 = .{ 255, 255, 255, 255, 0, 0, 0, 0 };
                var a: I16x8 = .{ src[0], src[1], src[2], src[3], 0, 0, 0, 0 };
                dst[0] = @intCast(a[0]);
                dst[1] = @intCast(a[1]);
                dst[2] = @intCast(a[2]);
                dst[3] = @intCast(a[3]);
                var idx: usize = 4;
                while (idx + 4 <= row_bytes) : (idx += 4) {
                    const raw: I16x8 = .{ src[idx], src[idx + 1], src[idx + 2], src[idx + 3], 0, 0, 0, 0 };
                    a = (a + raw) & mask255;
                    dst[idx + 0] = @intCast(a[0]);
                    dst[idx + 1] = @intCast(a[1]);
                    dst[idx + 2] = @intCast(a[2]);
                    dst[idx + 3] = @intCast(a[3]);
                }
                while (idx < row_bytes) : (idx += 1) dst[idx] = src[idx] +% dst[idx - 4];
            } else {
                const lim = @min(bpp, row_bytes);
                for (0..lim) |idx| dst[idx] = src[idx];
                var idx = bpp;
                while (idx < row_bytes) : (idx += 1) dst[idx] = src[idx] +% dst[idx - bpp];
            }
            return true;
        },
        2 => { // Up
            if (prev_opt) |prev| {
                var idx: usize = 0;
                while (idx + 32 <= row_bytes) : (idx += 32) {
                    const vs: U8x32 = src[idx..][0..32].*;
                    const vp: U8x32 = prev[idx..][0..32].*;
                    dst[idx..][0..32].* = vs +% vp;
                }
                while (idx < row_bytes) : (idx += 1) dst[idx] = src[idx] +% prev[idx];
            } else {
                std.mem.copyForwards(u8, dst, src[0..row_bytes]);
            }
            return true;
        },
        3 => { // Average
            if (prev_opt) |prev| {
                if (bpp == 3 and row_bytes >= 3) {
                    const mask255: I16x8 = .{ 255, 255, 255, 0, 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, src[0]) + (prev[0] >> 1)) & 0xFF),
                        @intCast((@as(u16, src[1]) + (prev[1] >> 1)) & 0xFF),
                        @intCast((@as(u16, src[2]) + (prev[2] >> 1)) & 0xFF),
                        0, 0, 0, 0, 0,
                    };
                    dst[0] = @intCast(a[0]);
                    dst[1] = @intCast(a[1]);
                    dst[2] = @intCast(a[2]);
                    var idx: usize = 3;
                    while (idx + 3 <= row_bytes) : (idx += 3) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], 0, 0, 0, 0, 0 };
                        const raw: I16x8 = .{ src[idx], src[idx + 1], src[idx + 2], 0, 0, 0, 0, 0 };
                        a = (raw + ((a + b) >> @as(@Vector(8, u4), @splat(1)))) & mask255;
                        dst[idx + 0] = @intCast(a[0]);
                        dst[idx + 1] = @intCast(a[1]);
                        dst[idx + 2] = @intCast(a[2]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        dst[idx] = src[idx] +% @as(u8, @intCast((@as(u32, dst[idx - 3]) + @as(u32, prev[idx])) >> 1));
                    }
                } else if (bpp == 4 and row_bytes >= 4) {
                    const mask255: I16x8 = .{ 255, 255, 255, 255, 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, src[0]) + (prev[0] >> 1)) & 0xFF),
                        @intCast((@as(u16, src[1]) + (prev[1] >> 1)) & 0xFF),
                        @intCast((@as(u16, src[2]) + (prev[2] >> 1)) & 0xFF),
                        @intCast((@as(u16, src[3]) + (prev[3] >> 1)) & 0xFF),
                        0, 0, 0, 0,
                    };
                    dst[0] = @intCast(a[0]);
                    dst[1] = @intCast(a[1]);
                    dst[2] = @intCast(a[2]);
                    dst[3] = @intCast(a[3]);
                    var idx: usize = 4;
                    while (idx + 4 <= row_bytes) : (idx += 4) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], prev[idx + 3], 0, 0, 0, 0 };
                        const raw: I16x8 = .{ src[idx], src[idx + 1], src[idx + 2], src[idx + 3], 0, 0, 0, 0 };
                        a = (raw + ((a + b) >> @as(@Vector(8, u4), @splat(1)))) & mask255;
                        dst[idx + 0] = @intCast(a[0]);
                        dst[idx + 1] = @intCast(a[1]);
                        dst[idx + 2] = @intCast(a[2]);
                        dst[idx + 3] = @intCast(a[3]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        dst[idx] = src[idx] +% @as(u8, @intCast((@as(u32, dst[idx - 4]) + @as(u32, prev[idx])) >> 1));
                    }
                } else {
                    const lim = @min(bpp, row_bytes);
                    for (0..lim) |idx| dst[idx] = src[idx] +% (prev[idx] >> 1);
                    var idx = bpp;
                    while (idx < row_bytes) : (idx += 1) {
                        dst[idx] = src[idx] +% @as(u8, @intCast((@as(u32, dst[idx - bpp]) + @as(u32, prev[idx])) >> 1));
                    }
                }
            } else {
                const lim = @min(bpp, row_bytes);
                for (0..lim) |idx| dst[idx] = src[idx];
                var idx = bpp;
                while (idx < row_bytes) : (idx += 1) dst[idx] = src[idx] +% (dst[idx - bpp] >> 1);
            }
            return true;
        },
        4 => { // Paeth
            if (prev_opt) |prev| {
                if (bpp == 3 and row_bytes >= 3) {
                    const mask255: I16x8 = .{ 255, 255, 255, 0, 0, 0, 0, 0 };
                    var c: I16x8 = .{ prev[0], prev[1], prev[2], 0, 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, src[0]) + prev[0]) & 0xFF),
                        @intCast((@as(u16, src[1]) + prev[1]) & 0xFF),
                        @intCast((@as(u16, src[2]) + prev[2]) & 0xFF),
                        0, 0, 0, 0, 0,
                    };
                    dst[0] = @intCast(a[0]);
                    dst[1] = @intCast(a[1]);
                    dst[2] = @intCast(a[2]);
                    var idx: usize = 3;
                    while (idx + 3 <= row_bytes) : (idx += 3) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], 0, 0, 0, 0, 0 };
                        const raw: I16x8 = .{ src[idx], src[idx + 1], src[idx + 2], 0, 0, 0, 0, 0 };
                        a = (raw + paethVec(a, b, c)) & mask255;
                        c = b;
                        dst[idx + 0] = @intCast(a[0]);
                        dst[idx + 1] = @intCast(a[1]);
                        dst[idx + 2] = @intCast(a[2]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        dst[idx] = src[idx] +% paethPredictor(dst[idx - 3], prev[idx], prev[idx - 3]);
                    }
                } else if (bpp == 4 and row_bytes >= 4) {
                    const mask255: I16x8 = .{ 255, 255, 255, 255, 0, 0, 0, 0 };
                    var c: I16x8 = .{ prev[0], prev[1], prev[2], prev[3], 0, 0, 0, 0 };
                    var a: I16x8 = .{
                        @intCast((@as(u16, src[0]) + prev[0]) & 0xFF),
                        @intCast((@as(u16, src[1]) + prev[1]) & 0xFF),
                        @intCast((@as(u16, src[2]) + prev[2]) & 0xFF),
                        @intCast((@as(u16, src[3]) + prev[3]) & 0xFF),
                        0, 0, 0, 0,
                    };
                    dst[0] = @intCast(a[0]);
                    dst[1] = @intCast(a[1]);
                    dst[2] = @intCast(a[2]);
                    dst[3] = @intCast(a[3]);
                    var idx: usize = 4;
                    while (idx + 4 <= row_bytes) : (idx += 4) {
                        const b: I16x8 = .{ prev[idx], prev[idx + 1], prev[idx + 2], prev[idx + 3], 0, 0, 0, 0 };
                        const raw: I16x8 = .{ src[idx], src[idx + 1], src[idx + 2], src[idx + 3], 0, 0, 0, 0 };
                        a = (raw + paethVec(a, b, c)) & mask255;
                        c = b;
                        dst[idx + 0] = @intCast(a[0]);
                        dst[idx + 1] = @intCast(a[1]);
                        dst[idx + 2] = @intCast(a[2]);
                        dst[idx + 3] = @intCast(a[3]);
                    }
                    while (idx < row_bytes) : (idx += 1) {
                        dst[idx] = src[idx] +% paethPredictor(dst[idx - 4], prev[idx], prev[idx - 4]);
                    }
                } else {
                    const lim = @min(bpp, row_bytes);
                    for (0..lim) |idx| dst[idx] = src[idx] +% prev[idx];
                    var idx = bpp;
                    while (idx < row_bytes) : (idx += 1) {
                        dst[idx] = src[idx] +% paethPredictor(dst[idx - bpp], prev[idx], prev[idx - bpp]);
                    }
                }
            } else {
                const lim = @min(bpp, row_bytes);
                for (0..lim) |idx| dst[idx] = src[idx];
                var idx = bpp;
                while (idx < row_bytes) : (idx += 1) dst[idx] = src[idx] +% dst[idx - bpp];
            }
            return true;
        },
        else => return false,
    }
}

// Use the renderer's f32 minimax approximation before rounding to half.
inline fn decodeColorU16(v: u16, enc: ctypes.ImgEncoding, gamma: sys_types.Float) f32 {
    const u = @as(sys_types.Float, @floatFromInt(v)) / 65535.0;
    if (enc == .linear) return @floatCast(u);
    if (enc == .gamma) return if (v == 0) 0.0 else @floatCast(math.cfPow(u, gamma));
    const x: f32 = @floatCast(u);
    if (x <= 0.04045) return x * (1.0 / @as(f32, 12.92));
    var p = @mulAdd(f32, x, -36.04572663838034, -47.46726633009393);
    p = @mulAdd(f32, x, p, -11.199318357635072);
    p = @mulAdd(f32, x, p, -0.7386328024653209);
    p = @mulAdd(f32, x, p, -0.0163933279112946);
    var q = x - 18.225745396846637;
    q = @mulAdd(f32, x, q, -59.096406619244426);
    q = @mulAdd(f32, x, q, -19.140923959601675);
    q = @mulAdd(f32, x, q, -0.004261480793199332);
    return p / q * x;
}

const PassParams = struct {
    pw: i32,
    ph: i32,
    x_start: i32,
    x_step: i32,
    y_start: i32,
    y_step: i32,
    bit_depth: u8,
    color_type: u8,
    palette: *const [256][3]u8,
    palette_len: u32,
    has_trns: bool,
    trns_alpha: *const [256]u8,
    trns_gray: u16,
    trns_r: u16,
    trns_g: u16,
    trns_b: u16,
    full_w: i32,
    out_ch: i32,
};

fn pngDecodePassF32(
    src: []const u8,
    src_row_stride: usize,
    p: PassParams,
    enc: ctypes.ImgEncoding,
    gamma: sys_types.Float,
    color_lut8: *const [256]f32,
    dst_f32: []f32,
) bool {
    const inv255: f32 = 1.0 / 255.0;
    const full_w: usize = @intCast(p.full_w);
    const out_ch: usize = @intCast(p.out_ch);

    var py: i32 = 0;
    while (py < p.ph) : (py += 1) {
        const row = src[@as(usize, @intCast(py)) * src_row_stride + 1 ..];
        const dy: usize = @intCast(p.y_start + py * p.y_step);
        const dst_row = dst_f32[dy * full_w * out_ch ..];

        if (p.color_type == 3) {
            const mask: u32 = (@as(u32, 1) << @as(u5, @intCast(p.bit_depth))) - 1;
            var px: i32 = 0;
            while (px < p.pw) : (px += 1) {
                const ux: usize = @intCast(px);
                const idx: u32 = if (p.bit_depth == 8) row[ux] else blk: {
                    const bitpos = ux * p.bit_depth;
                    const shift: u3 = @intCast(8 - p.bit_depth - @as(u8, @intCast(bitpos & 7)));
                    break :blk (@as(u32, row[bitpos >> 3]) >> shift) & mask;
                };
                if (idx >= p.palette_len) return false;
                const dx: usize = @intCast(p.x_start + px * p.x_step);
                const dp = dst_row[dx * out_ch ..];
                dp[0] = color_lut8[p.palette[idx][0]];
                dp[1] = color_lut8[p.palette[idx][1]];
                dp[2] = color_lut8[p.palette[idx][2]];
                if (p.has_trns) dp[3] = @as(f32, @floatFromInt(p.trns_alpha[idx])) * inv255;
            }
        } else if (p.bit_depth == 8) {
            if (p.color_type == 0) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const g = row[@intCast(px)];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = color_lut8[g];
                    if (p.has_trns) dp[1] = if (g == @as(u8, @truncate(p.trns_gray))) 0.0 else 1.0;
                }
            } else if (p.color_type == 2) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 3 ..];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = color_lut8[s[0]];
                    dp[1] = color_lut8[s[1]];
                    dp[2] = color_lut8[s[2]];
                    if (p.has_trns) {
                        dp[3] = if (s[0] == @as(u8, @truncate(p.trns_r)) and
                            s[1] == @as(u8, @truncate(p.trns_g)) and
                            s[2] == @as(u8, @truncate(p.trns_b))) 0.0 else 1.0;
                    }
                }
            } else if (p.color_type == 4) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 2 ..];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = color_lut8[s[0]];
                    dp[1] = @as(f32, @floatFromInt(s[1])) * inv255;
                }
            } else if (p.color_type == 6) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 4 ..];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = color_lut8[s[0]];
                    dp[1] = color_lut8[s[1]];
                    dp[2] = color_lut8[s[2]];
                    dp[3] = @as(f32, @floatFromInt(s[3])) * inv255;
                }
            }
        } else if (p.bit_depth == 16) {
            if (p.color_type == 0) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const g = readBe16(row[@as(usize, @intCast(px)) * 2 ..]);
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = decodeColorU16(g, enc, gamma);
                    if (p.has_trns) dp[1] = if (g == p.trns_gray) 0.0 else 1.0;
                }
            } else if (p.color_type == 2) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 6 ..];
                    const r = readBe16(s[0..]);
                    const g = readBe16(s[2..]);
                    const b = readBe16(s[4..]);
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = decodeColorU16(r, enc, gamma);
                    dp[1] = decodeColorU16(g, enc, gamma);
                    dp[2] = decodeColorU16(b, enc, gamma);
                    if (p.has_trns) dp[3] = if (r == p.trns_r and g == p.trns_g and b == p.trns_b) 0.0 else 1.0;
                }
            } else if (p.color_type == 4) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 4 ..];
                    const g = readBe16(s[0..]);
                    const a = readBe16(s[2..]);
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = decodeColorU16(g, enc, gamma);
                    dp[1] = @as(f32, @floatFromInt(a)) / 65535.0;
                }
            } else if (p.color_type == 6) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 8 ..];
                    const r = readBe16(s[0..]);
                    const g = readBe16(s[2..]);
                    const b = readBe16(s[4..]);
                    const a = readBe16(s[6..]);
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = decodeColorU16(r, enc, gamma);
                    dp[1] = decodeColorU16(g, enc, gamma);
                    dp[2] = decodeColorU16(b, enc, gamma);
                    dp[3] = @as(f32, @floatFromInt(a)) / 65535.0;
                }
            }
        } else {
            // Sub-8-bit grayscale (color_type == 0, bit_depth 1, 2, 4)
            const max_v: u32 = (@as(u32, 1) << @as(u5, @intCast(p.bit_depth))) - 1;
            var px: i32 = 0;
            while (px < p.pw) : (px += 1) {
                const bitpos = @as(usize, @intCast(px)) * p.bit_depth;
                const shift: u3 = @intCast(8 - p.bit_depth - @as(u8, @intCast(bitpos & 7)));
                const val = (@as(u32, row[bitpos >> 3]) >> shift) & max_v;
                const g8: u8 = @intCast((val * 255) / max_v);
                const dx: usize = @intCast(p.x_start + px * p.x_step);
                const dp = dst_row[dx * out_ch ..];
                dp[0] = color_lut8[g8];
                if (p.has_trns) dp[1] = if (val == p.trns_gray) 0.0 else 1.0;
            }
        }
    }
    return true;
}

fn pngDecodePassU8(src: []const u8, src_row_stride: usize, p: PassParams, dst_u8: []u8) bool {
    const full_w: usize = @intCast(p.full_w);
    const out_ch: usize = @intCast(p.out_ch);

    if (p.x_start == 0 and p.x_step == 1 and p.y_start == 0 and p.y_step == 1 and
        p.bit_depth == 8 and !p.has_trns and p.color_type != 3)
    {
        const row_bytes = @as(usize, @intCast(p.pw)) * out_ch;
        var py: usize = 0;
        const ph_u: usize = @intCast(p.ph);
        while (py < ph_u) : (py += 1) {
            @memcpy(
                dst_u8[py * row_bytes .. (py + 1) * row_bytes],
                src[py * src_row_stride + 1 .. py * src_row_stride + 1 + row_bytes],
            );
        }
        return true;
    }

    var py: i32 = 0;
    while (py < p.ph) : (py += 1) {
        const row = src[@as(usize, @intCast(py)) * src_row_stride + 1 ..];
        const dy: usize = @intCast(p.y_start + py * p.y_step);
        const dst_row = dst_u8[dy * full_w * out_ch ..];
        if (p.color_type == 3) {
            const mask: u32 = (@as(u32, 1) << @as(u5, @intCast(p.bit_depth))) - 1;
            var px: i32 = 0;
            while (px < p.pw) : (px += 1) {
                const ux: usize = @intCast(px);
                const idx: u32 = if (p.bit_depth == 8) row[ux] else blk: {
                    const bitpos = ux * p.bit_depth;
                    const shift: u3 = @intCast(8 - p.bit_depth - @as(u8, @intCast(bitpos & 7)));
                    break :blk (@as(u32, row[bitpos >> 3]) >> shift) & mask;
                };
                if (idx >= p.palette_len) return false;
                const dx: usize = @intCast(p.x_start + px * p.x_step);
                const dp = dst_row[dx * out_ch ..];
                dp[0] = p.palette[idx][0];
                dp[1] = p.palette[idx][1];
                dp[2] = p.palette[idx][2];
                if (p.has_trns) dp[3] = p.trns_alpha[idx];
            }
        } else if (p.bit_depth == 8) {
            if (p.color_type == 0) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const g = row[@intCast(px)];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = g;
                    if (p.has_trns) dp[1] = if (g == @as(u8, @truncate(p.trns_gray))) 0 else 255;
                }
            } else if (p.color_type == 2) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 3 ..];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = s[0];
                    dp[1] = s[1];
                    dp[2] = s[2];
                    if (p.has_trns) {
                        dp[3] = if (s[0] == @as(u8, @truncate(p.trns_r)) and
                            s[1] == @as(u8, @truncate(p.trns_g)) and
                            s[2] == @as(u8, @truncate(p.trns_b))) 0 else 255;
                    }
                }
            } else if (p.color_type == 4) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 2 ..];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = s[0];
                    dp[1] = s[1];
                }
            } else if (p.color_type == 6) {
                var px: i32 = 0;
                while (px < p.pw) : (px += 1) {
                    const s = row[@as(usize, @intCast(px)) * 4 ..];
                    const dx: usize = @intCast(p.x_start + px * p.x_step);
                    const dp = dst_row[dx * out_ch ..];
                    dp[0] = s[0];
                    dp[1] = s[1];
                    dp[2] = s[2];
                    dp[3] = s[3];
                }
            }
        } else {
            const max_v: u32 = (@as(u32, 1) << @as(u5, @intCast(p.bit_depth))) - 1;
            var px: i32 = 0;
            while (px < p.pw) : (px += 1) {
                const bitpos = @as(usize, @intCast(px)) * p.bit_depth;
                const shift: u3 = @intCast(8 - p.bit_depth - @as(u8, @intCast(bitpos & 7)));
                const val = (@as(u32, row[bitpos >> 3]) >> shift) & max_v;
                const g8: u8 = @intCast((val * 255) / max_v);
                const dx: usize = @intCast(p.x_start + px * p.x_step);
                const dp = dst_row[dx * out_ch ..];
                dp[0] = g8;
                if (p.has_trns) dp[1] = if (val == p.trns_gray) 0 else 255;
            }
        }
    }
    return true;
}

fn shrinkOwned(allocator: std.mem.Allocator, buf: []u8, len: usize) ![]u8 {
    if (len == buf.len) return buf;
    if (allocator.resize(buf, len)) return buf[0..len];
    const exact = try allocator.alloc(u8, len);
    @memcpy(exact, buf[0..len]);
    allocator.free(buf);
    return exact;
}

fn readMemImpl(
    allocator: std.mem.Allocator,
    data: []const u8,
    enc: ctypes.ImgEncoding,
    gamma: sys_types.Float,
    keep_u8: bool,
) !ctypes.Image {
    if (data.len < 33) return error.InvalidPng;
    const sig = [8]u8{ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    if (!std.mem.eql(u8, data[0..8], &sig)) return error.InvalidPng;

    var has_ihdr = false;
    var has_plte = false;
    var has_trns = false;
    var has_iend = false;

    var width: u32 = 0;
    var height: u32 = 0;
    var bit_depth: u8 = 0;
    var color_type: u8 = 0;
    var interlace: u8 = 0;

    var palette: [256][3]u8 = @splat(.{ 0, 0, 0 });
    var palette_len: u32 = 0;
    var trns_alpha: [256]u8 = @splat(0xFF);
    var trns_gray: u16 = 0;
    var trns_r: u16 = 0;
    var trns_g: u16 = 0;
    var trns_b: u16 = 0;

    // Single-IDAT zero-copy path; promote to ArrayList on 2nd IDAT chunk
    var single_idat: []const u8 = &.{};
    var multi_idat: std.ArrayList(u8) = .empty;
    defer multi_idat.deinit(allocator);
    var idat_count: u32 = 0;

    var pos: usize = 8;
    while (pos + 12 <= data.len) {
        const clen = readBe32(data[pos..]);
        if (@as(usize, clen) > data.len - pos - 12) return error.CorruptChunk;
        const ctype = data[pos + 4 .. pos + 8];
        const cdata = data[pos + 8 .. pos + 8 + clen];
        const expected_crc = readBe32(data[pos + 8 + clen ..]);
        const actual_crc = deflate.crc32(0, data[pos + 4 .. pos + 8 + clen]);
        if (actual_crc != expected_crc) return error.CorruptChunk;
        pos += 12 + @as(usize, clen);

        if (std.mem.eql(u8, ctype, "IHDR")) {
            if (has_ihdr or clen != 13) return error.InvalidPng;
            width = readBe32(cdata[0..]);
            height = readBe32(cdata[4..]);
            bit_depth = cdata[8];
            color_type = cdata[9];
            const comp = cdata[10];
            const filt = cdata[11];
            interlace = cdata[12];
            if (width == 0 or height == 0 or width > (1 << 24) or height > (1 << 24)) return error.InvalidPng;
            if (comp != 0 or filt != 0 or (interlace != 0 and interlace != 1)) return error.UnsupportedFormat;
            const valid_fmt = switch (color_type) {
                0 => bit_depth == 1 or bit_depth == 2 or bit_depth == 4 or bit_depth == 8 or bit_depth == 16,
                2, 4, 6 => bit_depth == 8 or bit_depth == 16,
                3 => bit_depth == 1 or bit_depth == 2 or bit_depth == 4 or bit_depth == 8,
                else => false,
            };
            if (!valid_fmt) return error.UnsupportedFormat;
            has_ihdr = true;
        } else if (std.mem.eql(u8, ctype, "PLTE")) {
            if (!has_ihdr or clen == 0 or (clen % 3) != 0 or clen > 768) return error.InvalidPng;
            palette_len = clen / 3;
            for (0..palette_len) |idx| {
                palette[idx][0] = cdata[idx * 3 + 0];
                palette[idx][1] = cdata[idx * 3 + 1];
                palette[idx][2] = cdata[idx * 3 + 2];
            }
            has_plte = true;
        } else if (std.mem.eql(u8, ctype, "tRNS")) {
            if (!has_ihdr) return error.InvalidPng;
            if (color_type == 3) {
                if (clen > 256) return error.InvalidPng;
                @memcpy(trns_alpha[0..clen], cdata);
                has_trns = true;
            } else if (color_type == 0) {
                if (clen != 2) return error.InvalidPng;
                trns_gray = readBe16(cdata);
                has_trns = true;
            } else if (color_type == 2) {
                if (clen != 6) return error.InvalidPng;
                trns_r = readBe16(cdata[0..]);
                trns_g = readBe16(cdata[2..]);
                trns_b = readBe16(cdata[4..]);
                has_trns = true;
            }
        } else if (std.mem.eql(u8, ctype, "IDAT")) {
            if (!has_ihdr) return error.InvalidPng;
            if (clen > 0) {
                if (idat_count == 0) {
                    single_idat = cdata;
                } else {
                    if (idat_count == 1) {
                        try multi_idat.ensureTotalCapacity(allocator, @max(single_idat.len + clen, 4096));
                        try multi_idat.appendSlice(allocator, single_idat);
                    }
                    try multi_idat.appendSlice(allocator, cdata);
                }
                idat_count += 1;
            }
        } else if (std.mem.eql(u8, ctype, "IEND")) {
            has_iend = true;
            break;
        }
    }

    if (!has_ihdr or !has_iend or idat_count == 0) return error.InvalidPng;
    if (color_type == 3 and !has_plte) return error.InvalidPng;

    const src_ch: u32 = switch (color_type) {
        0, 3 => 1,
        4 => 2,
        2 => 3,
        else => 4,
    };
    const bits_per_pixel: u32 = src_ch * @as(u32, bit_depth);
    const filter_bpp: usize = (bits_per_pixel + 7) >> 3;

    const adam7_x0 = [7]i32{ 0, 4, 0, 2, 0, 1, 0 };
    const adam7_dx = [7]i32{ 8, 8, 4, 4, 2, 2, 1 };
    const adam7_y0 = [7]i32{ 0, 0, 4, 0, 2, 0, 1 };
    const adam7_dy = [7]i32{ 8, 8, 8, 4, 4, 2, 2 };

    const expected_raw: usize = blk: {
        if (interlace == 0) {
            const row_bytes: u64 = (@as(u64, width) * bits_per_pixel + 7) >> 3;
            const total: u64 = @as(u64, height) * (1 + row_bytes);
            if (total > (@as(u64, 1) << 31)) return error.ImageTooLarge;
            break :blk @intCast(total);
        } else {
            var total: u64 = 0;
            const wi: i32 = @intCast(width);
            const hi: i32 = @intCast(height);
            for (0..7) |p| {
                if (wi <= adam7_x0[p] or hi <= adam7_y0[p]) continue;
                const pw: u64 = @intCast(@divTrunc(wi - 1 - adam7_x0[p], adam7_dx[p]) + 1);
                const ph: u64 = @intCast(@divTrunc(hi - 1 - adam7_y0[p], adam7_dy[p]) + 1);
                const rb: u64 = (pw * bits_per_pixel + 7) >> 3;
                total += ph * (1 + rb);
            }
            if (total > (@as(u64, 1) << 31)) return error.ImageTooLarge;
            break :blk @intCast(total);
        }
    };

    const idat_slice: []const u8 = if (multi_idat.items.len > 0) multi_idat.items else single_idat;
    var raw_opt: ?[]u8 = try allocator.alloc(u8, expected_raw);
    defer if (raw_opt) |r| allocator.free(r);

    const decomp = try deflate.zlibDecompressInto(idat_slice, raw_opt.?);
    if (decomp != expected_raw) return error.InvalidPng;

    var out_ch: i32 = 0;
    var has_alpha = false;
    switch (color_type) {
        0 => {
            out_ch = if (has_trns) 2 else 1;
            has_alpha = has_trns;
        },
        2, 3 => {
            out_ch = if (has_trns) 4 else 3;
            has_alpha = has_trns;
        },
        4 => {
            out_ch = 2;
            has_alpha = true;
        },
        else => { // 6
            out_ch = 4;
            has_alpha = true;
        },
    }

    const npix: u64 = @as(u64, width) * @as(u64, height);
    const nfloats: u64 = npix * @as(u64, @intCast(out_ch));
    if (nfloats > (@as(u64, 1) << 30)) return error.ImageTooLarge;
    const total_samples: usize = @intCast(nfloats);

    const do_u8 = keep_u8 and (bit_depth <= 8);
    const direct_u8_inplace = do_u8 and (interlace == 0) and (bit_depth == 8) and !has_trns and (color_type != 3);

    var pixels_f32: ?[]f32 = null;
    var pixels_u8: ?[]u8 = null;
    errdefer {
        if (pixels_f32) |p| allocator.free(p);
        if (pixels_u8) |p| allocator.free(p);
    }

    if (do_u8) {
        if (!direct_u8_inplace) {
            pixels_u8 = try allocator.alloc(u8, total_samples);
        }
    } else {
        pixels_f32 = try allocator.alloc(f32, total_samples);
    }

    var color_lut8: [256]f32 = undefined;
    if (!do_u8) {
        if (enc == .linear) {
            for (0..256) |idx| color_lut8[idx] = @as(f32, @floatFromInt(idx)) * (1.0 / 255.0);
        } else if (enc == .gamma) {
            color_lut8[0] = 0.0;
            for (1..255) |idx| color_lut8[idx] = math.powf(@as(f32, @floatFromInt(idx)) * (1.0 / 255.0), @floatCast(gamma));
            color_lut8[255] = 1.0;
        } else {
            color_lut8 = srgb_u8_to_linear;
        }
    }

    const raw = raw_opt.?;
    if (direct_u8_inplace) {
        // Fused single-pass in-place unfilter + filter-byte removal: zero second alloc/copy
        const row_bytes = @as(usize, width) * @as(usize, @intCast(out_ch));
        const stride = 1 + row_bytes;
        var prev_opt: ?[]const u8 = null;
        for (0..height) |y| {
            const line = raw[y * stride .. (y + 1) * stride];
            const dst = raw[y * row_bytes .. (y + 1) * row_bytes];
            if (!pngUnfilterRowInto(dst, line[1..], prev_opt, filter_bpp, line[0])) return error.InvalidPng;
            prev_opt = dst;
        }
        // Transfer ownership from raw_opt -> pixels_u8 and shrink allocation to exact pixel size
        const shrunk = try shrinkOwned(allocator, raw, total_samples);
        raw_opt = null;
        pixels_u8 = shrunk;
    } else if (interlace == 0) {
        const row_bytes: usize = @intCast((@as(u64, width) * bits_per_pixel + 7) >> 3);
        const stride = 1 + row_bytes;
        var prev_opt: ?[]const u8 = null;
        for (0..height) |y| {
            const line = raw[y * stride .. (y + 1) * stride];
            if (!pngUnfilterRow(line[1..], prev_opt, filter_bpp, line[0])) return error.InvalidPng;
            prev_opt = line[1..];
        }
        const pass = PassParams{
            .pw = @intCast(width),
            .ph = @intCast(height),
            .x_start = 0,
            .x_step = 1,
            .y_start = 0,
            .y_step = 1,
            .bit_depth = bit_depth,
            .color_type = color_type,
            .palette = &palette,
            .palette_len = palette_len,
            .has_trns = has_trns,
            .trns_alpha = &trns_alpha,
            .trns_gray = trns_gray,
            .trns_r = trns_r,
            .trns_g = trns_g,
            .trns_b = trns_b,
            .full_w = @intCast(width),
            .out_ch = out_ch,
        };
        const dec_ok = if (do_u8)
            pngDecodePassU8(raw, stride, pass, pixels_u8.?)
        else
            pngDecodePassF32(raw, stride, pass, enc, gamma, &color_lut8, pixels_f32.?);
        if (!dec_ok) return error.InvalidPng;
    } else {
        var off: usize = 0;
        const wi: i32 = @intCast(width);
        const hi: i32 = @intCast(height);
        for (0..7) |p| {
            if (wi <= adam7_x0[p] or hi <= adam7_y0[p]) continue;
            const pw = @divTrunc(wi - 1 - adam7_x0[p], adam7_dx[p]) + 1;
            const ph = @divTrunc(hi - 1 - adam7_y0[p], adam7_dy[p]) + 1;
            const row_bytes: usize = @intCast((@as(u64, @intCast(pw)) * bits_per_pixel + 7) >> 3);
            const stride = 1 + row_bytes;
            var prev_opt: ?[]const u8 = null;
            var py: usize = 0;
            const ph_u: usize = @intCast(ph);
            while (py < ph_u) : (py += 1) {
                const line = raw[off + py * stride .. off + (py + 1) * stride];
                if (!pngUnfilterRow(line[1..], prev_opt, filter_bpp, line[0])) return error.InvalidPng;
                prev_opt = line[1..];
            }
            const pass = PassParams{
                .pw = pw,
                .ph = ph,
                .x_start = adam7_x0[p],
                .x_step = adam7_dx[p],
                .y_start = adam7_y0[p],
                .y_step = adam7_dy[p],
                .bit_depth = bit_depth,
                .color_type = color_type,
                .palette = &palette,
                .palette_len = palette_len,
                .has_trns = has_trns,
                .trns_alpha = &trns_alpha,
                .trns_gray = trns_gray,
                .trns_r = trns_r,
                .trns_g = trns_g,
                .trns_b = trns_b,
                .full_w = wi,
                .out_ch = out_ch,
            };
            const dec_ok = if (do_u8)
                pngDecodePassU8(raw[off..], stride, pass, pixels_u8.?)
            else
                pngDecodePassF32(raw[off..], stride, pass, enc, gamma, &color_lut8, pixels_f32.?);
            if (!dec_ok) return error.InvalidPng;
            off += ph_u * stride;
        }
    }

    // v4 starts texture filtering from a Half image for 16-bit PNGs.
    // General image reads keep the full decoded values.
    var source_nonopaque_alpha = false;
    if (keep_u8 and bit_depth == 16) {
        if (has_alpha) {
            const nc: usize = @intCast(out_ch);
            var i = nc - 1;
            while (i < pixels_f32.?.len) : (i += nc) {
                if (pixels_f32.?[i] != 1) {
                    source_nonopaque_alpha = true;
                    break;
                }
            }
        }
        for (pixels_f32.?) |*v| v.* = sys_types.halfToF32(sys_types.f32ToHalf(v.*));
    }

    return .{
        .width = @intCast(width),
        .height = @intCast(height),
        .n_channels = out_ch,
        .fmt = if (bit_depth == 16) .half else .u8,
        .colorspace = .srgb,
        .has_alpha = has_alpha,
        .source_nonopaque_alpha = source_nonopaque_alpha,
        .alpha_linear = has_alpha,
        .texture_only_alpha = has_alpha and color_type != 6,
        .u8_encoding = if (enc == .auto) .srgb else enc,
        .u8_gamma = @floatCast(gamma),
        .pixels_f32 = pixels_f32,
        .pixels_u8 = pixels_u8,
        .data_x0 = 0,
        .data_y0 = 0,
        .data_x1 = @intCast(width),
        .data_y1 = @intCast(height),
        .full_w = @intCast(width),
        .full_h = @intCast(height),
    };
}

pub fn readMem(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding, gamma: f32) !ctypes.Image {
    return readMemImpl(allocator, data, enc, gamma, false);
}

pub fn readMemU8(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding, gamma: sys_types.Float) !ctypes.Image {
    return readMemImpl(allocator, data, enc, gamma, true);
}

// ============================================================================
// PNG Writer (8-bit sRGB with linear alpha, Sub scanline filter, zlib DEFLATE)
// ============================================================================

fn appendChunk(dst: []u8, tag: *const [4]u8, payload: []const u8) usize {
    writeBe32(dst[0..4], @intCast(payload.len));
    @memcpy(dst[4..8], tag);
    if (payload.len > 0) @memcpy(dst[8 .. 8 + payload.len], payload);
    const crc = deflate.crc32(0, dst[4 .. 8 + payload.len]);
    writeBe32(dst[8 + payload.len .. 12 + payload.len], crc);
    return 12 + payload.len;
}

pub fn encodeMem(allocator: std.mem.Allocator, img: *const ctypes.Image) ![]u8 {
    if (img.width <= 0 or img.height <= 0) return error.InvalidPng;
    if (img.pixels_f32 == null and img.pixels_u8 == null) return error.InvalidPng;

    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const nc: usize = @intCast(img.n_channels);
    const color_type: u8 = switch (img.n_channels) {
        1 => 0,
        2 => 4,
        3 => 2,
        4 => 6,
        else => return error.UnsupportedFormat,
    };

    const has_alpha = (nc == 2 or nc == 4);
    const color_ch = if (has_alpha) (nc - 1) else nc;

    const row_bytes = w * nc;
    const raw_size = h * (1 + row_bytes);
    const raw = try allocator.alloc(u8, raw_size);
    defer allocator.free(raw);
    const row_u8 = try allocator.alloc(u8, row_bytes);
    defer allocator.free(row_u8);

    for (0..h) |y| {
        if (img.pixels_f32) |pf| {
            const src = pf[y * row_bytes ..];
            for (0..w) |x| {
                const sp = src[x * nc ..];
                const dp = row_u8[x * nc ..];
                for (0..color_ch) |c| dp[c] = linearToSrgbU8(sp[c]);
                if (has_alpha) {
                    const a = sys_types.f32Clamp(sp[color_ch], 0.0, 1.0);
                    const aq: i32 = @intFromFloat(a * 255.0 + 0.5);
                    dp[color_ch] = @intCast(std.math.clamp(aq, 0, 255));
                }
            }
        } else {
            const pu = img.pixels_u8.?;
            @memcpy(row_u8, pu[y * row_bytes .. (y + 1) * row_bytes]);
        }

        // Apply Sub filter (type 1)
        const out_row = raw[y * (1 + row_bytes) .. (y + 1) * (1 + row_bytes)];
        out_row[0] = 1;
        const bpp = nc;
        const lim = @min(bpp, row_bytes);
        for (0..lim) |idx| out_row[1 + idx] = row_u8[idx];
        var idx = bpp;
        while (idx < row_bytes) : (idx += 1) {
            out_row[1 + idx] = row_u8[idx] -% row_u8[idx - bpp];
        }
    }

    const zdata = try deflate.zlibCompress(allocator, raw, 6);
    defer allocator.free(zdata);

    // 8 (sig) + 25 (IHDR) + 13 (sRGB) + (12 + zdata.len) (IDAT) + 12 (IEND)
    const total_len = 8 + 25 + 13 + (12 + zdata.len) + 12;
    const png = try allocator.alloc(u8, total_len);
    const sig = [8]u8{ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    @memcpy(png[0..8], &sig);
    var pos: usize = 8;

    var ihdr: [13]u8 = undefined;
    writeBe32(ihdr[0..4], @intCast(w));
    writeBe32(ihdr[4..8], @intCast(h));
    ihdr[8] = 8;
    ihdr[9] = color_type;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    pos += appendChunk(png[pos..], "IHDR", &ihdr);

    const srgb_intent = [1]u8{0}; // Perceptual
    pos += appendChunk(png[pos..], "sRGB", &srgb_intent);

    pos += appendChunk(png[pos..], "IDAT", zdata);
    pos += appendChunk(png[pos..], "IEND", &.{});

    std.debug.assert(pos == total_len);
    return png;
}

pub fn writeFile(allocator: std.mem.Allocator, path: []const u8, img: *const ctypes.Image) !void {
    const png = try encodeMem(allocator, img);
    defer allocator.free(png);
    try fs.writeFile(path, png);
}

// ============================================================================
// Unit Tests
// ============================================================================

test "png in-memory round-trip RGBA f32 and compact u8" {
    const alloc = std.testing.allocator;
    const w: i32 = 17;
    const h: i32 = 13;
    const nc: i32 = 4;
    const n: usize = @intCast(w * h * nc);
    const pix = try alloc.alloc(u8, n);
    defer alloc.free(pix);
    for (0..@as(usize, @intCast(h))) |y| {
        for (0..@as(usize, @intCast(w))) |x| {
            const base = (y * @as(usize, @intCast(w)) + x) * 4;
            pix[base + 0] = @intCast((x * 15) & 0xFF);
            pix[base + 1] = @intCast((y * 19) & 0xFF);
            pix[base + 2] = @intCast(((x + y) * 11) & 0xFF);
            pix[base + 3] = @intCast(255 - ((x * 7) & 0xFF));
        }
    }

    const src_img = ctypes.Image{
        .width = w,
        .height = h,
        .n_channels = nc,
        .fmt = .u8,
        .has_alpha = true,
        .alpha_linear = true,
        .pixels_u8 = pix,
    };

    const encoded = try encodeMem(alloc, &src_img);
    defer alloc.free(encoded);

    // Compact u8 direct-inplace decode
    var dec_u8 = try readMemU8(alloc, encoded, .srgb, 2.2);
    defer dec_u8.deinit(alloc);
    try std.testing.expectEqual(w, dec_u8.width);
    try std.testing.expectEqual(h, dec_u8.height);
    try std.testing.expectEqual(nc, dec_u8.n_channels);
    try std.testing.expect(dec_u8.has_alpha and !dec_u8.texture_only_alpha);
    try std.testing.expect(dec_u8.alpha_linear);
    try std.testing.expectEqualSlices(u8, pix, dec_u8.pixels_u8.?);

    // Full f32 decode (sRGB color + linear alpha)
    var dec_f32 = try readMem(alloc, encoded, .srgb, 2.2);
    defer dec_f32.deinit(alloc);
    try std.testing.expectEqual(w, dec_f32.width);
    try std.testing.expectEqual(h, dec_f32.height);
    const pf = dec_f32.pixels_f32.?;
    for (0..@as(usize, @intCast(w * h))) |idx| {
        try std.testing.expectEqual(srgb_u8_to_linear[pix[idx * 4 + 0]], pf[idx * 4 + 0]);
        try std.testing.expectEqual(srgb_u8_to_linear[pix[idx * 4 + 1]], pf[idx * 4 + 1]);
        try std.testing.expectEqual(srgb_u8_to_linear[pix[idx * 4 + 2]], pf[idx * 4 + 2]);
        const exp_a: f32 = @as(f32, @floatFromInt(pix[idx * 4 + 3])) * (1.0 / 255.0);
        try std.testing.expectApproxEqAbs(exp_a, pf[idx * 4 + 3], 1e-6);
    }
}

test "png compact Adam7 restores packed gray values and compares transparency before expansion" {
    const t = std.testing;
    // The 3x3 grid skips passes 2 and 3. Gray = (x+y) mod 4, including
    // a Paeth row following a padded two-bit sample in pass 6.
    const raw = [_]u8{ 0, 0x00, 0, 0x80, 0, 0x80, 0, 0x40, 4, 0x80, 0, 0x6c };
    const compressed = try deflate.zlibCompress(t.allocator, &raw, 6);
    defer t.allocator.free(compressed);
    var png: [256]u8 = undefined;
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
    var n: usize = 8;
    n += appendChunk(png[n..], "IHDR", &.{ 0, 0, 0, 3, 0, 0, 0, 3, 2, 0, 0, 0, 1 });
    n += appendChunk(png[n..], "tRNS", &.{ 0, 2 });
    n += appendChunk(png[n..], "IDAT", compressed);
    n += appendChunk(png[n..], "IEND", &.{});
    var image = try readMemU8(t.allocator, png[0..n], .linear, 1);
    defer image.deinit(t.allocator);
    try t.expect(image.has_alpha and image.texture_only_alpha);
    try t.expectEqual(2, image.n_channels);
    const pixels = image.pixels_u8.?;
    try t.expectEqual(18, pixels.len);
    for (0..9) |i| {
        const level: u8 = @intCast((i / 3 + i % 3) % 4);
        try t.expectEqual(level * 85, pixels[2 * i]);
        try t.expectEqual(@as(u8, if (level == 2) 0 else 255), pixels[2 * i + 1]);
    }
}

test "png filters (Up/Avg/Paeth), palette+tRNS, and 16-bit decode" {
    const alloc = std.testing.allocator;
    // Test unfilter row & unfilter row into across all 5 PNG filter types for RGB (bpp=3) and RGBA (bpp=4)
    for ([_]usize{ 3, 4 }) |bpp| {
        const w: usize = 9;
        const rb = w * bpp;
        var prev_row: [36]u8 = undefined;
        var orig_row: [36]u8 = undefined;
        for (0..rb) |idx| {
            prev_row[idx] = @truncate(idx * 29 + 7);
            orig_row[idx] = @truncate(idx * 53 + 101);
        }
        for ([_]u8{ 0, 1, 2, 3, 4 }) |ftype| {
            var filt: [36]u8 = undefined;
            for (0..rb) |idx| {
                const a: u8 = if (idx >= bpp) orig_row[idx - bpp] else 0;
                const b: u8 = prev_row[idx];
                const c: u8 = if (idx >= bpp) prev_row[idx - bpp] else 0;
                const pred: u8 = switch (ftype) {
                    0 => 0,
                    1 => a,
                    2 => b,
                    3 => @intCast((@as(u16, a) + @as(u16, b)) >> 1),
                    4 => paethPredictor(a, b, c),
                    else => unreachable,
                };
                filt[idx] = orig_row[idx] -% pred;
            }
            var in_place = filt;
            try std.testing.expect(pngUnfilterRow(in_place[0..rb], prev_row[0..rb], bpp, ftype));
            try std.testing.expectEqualSlices(u8, orig_row[0..rb], in_place[0..rb]);

            // Fused overlapping unfilter into (dst = buf[0..rb], src = buf[1..1+rb])
            var overlap_buf: [38]u8 = undefined;
            @memcpy(overlap_buf[1 .. 1 + rb], filt[0..rb]);
            try std.testing.expect(pngUnfilterRowInto(overlap_buf[0..rb], overlap_buf[1 .. 1 + rb], prev_row[0..rb], bpp, ftype));
            try std.testing.expectEqualSlices(u8, orig_row[0..rb], overlap_buf[0..rb]);
        }
    }

    // Build a 2x1 palette (color_type=3, bit_depth=4) + tRNS PNG in memory and decode
    const raw_pal = [_]u8{ 0, 0x01 }; // filter=0, pixels: idx 0 (high nibble) and idx 1 (low nibble)
    const z_pal = try deflate.zlibCompress(alloc, &raw_pal, 6);
    defer alloc.free(z_pal);

    var png_buf: std.ArrayList(u8) = .empty;
    defer png_buf.deinit(alloc);
    try png_buf.appendSlice(alloc, &.{ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A });
    var tmp: [256]u8 = undefined;
    const ihdr = [_]u8{ 0, 0, 0, 2, 0, 0, 0, 1, 4, 3, 0, 0, 0 }; // 2x1, 4-bit palette
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IHDR", &ihdr)]);
    const plte = [_]u8{ 255, 0, 0, 0, 255, 0 }; // red, green
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "PLTE", &plte)]);
    const trns = [_]u8{ 255, 128 }; // alpha 1.0, ~0.5
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "tRNS", &trns)]);
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IDAT", z_pal)]);
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IEND", &.{})]);

    var pal_img = try readMem(alloc, png_buf.items, .srgb, 2.2);
    defer pal_img.deinit(alloc);
    try std.testing.expectEqual(@as(i32, 4), pal_img.n_channels);
    try std.testing.expect(pal_img.has_alpha and pal_img.texture_only_alpha);
    try std.testing.expectEqual(@as(f32, 1.0), pal_img.pixels_f32.?[0]);
    try std.testing.expectEqual(@as(f32, 0.0), pal_img.pixels_f32.?[1]);
    try std.testing.expectEqual(@as(f32, 1.0), pal_img.pixels_f32.?[3]);
    try std.testing.expectEqual(@as(f32, 1.0), pal_img.pixels_f32.?[5]);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), pal_img.pixels_f32.?[7], 1e-6);
    var compact = try readMemU8(alloc, png_buf.items, .srgb, 2.2);
    defer compact.deinit(alloc);
    try std.testing.expect(compact.texture_only_alpha);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 255, 0, 128 }, compact.pixels_u8.?);

    // Reuse the signature for a 1x1 RGB16 image. Only the texture decoder
    // rounds to the Half source format before resampling.
    const raw16 = [_]u8{ 0, 128, 0, 64, 0, 255, 255 };
    const z16 = try deflate.zlibCompress(alloc, &raw16, 6);
    defer alloc.free(z16);
    png_buf.shrinkRetainingCapacity(8);
    const hdr16 = [_]u8{ 0, 0, 0, 1, 0, 0, 0, 1, 16, 2, 0, 0, 0 };
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IHDR", &hdr16)]);
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IDAT", z16)]);
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IEND", &.{})]);
    var general = try readMem(alloc, png_buf.items, .linear, 1.0);
    defer general.deinit(alloc);
    try std.testing.expectApproxEqAbs(@as(f32, 32768.0 / 65535.0), general.pixels_f32.?[0], 1e-7);
    var texture = try readMemU8(alloc, png_buf.items, .linear, 1.0);
    defer texture.deinit(alloc);
    try std.testing.expect(texture.fmt == .half);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, 0.25, 1.0 }, texture.pixels_f32.?);

    // Source alpha 65534 rounds to one as a Half. The channel remains active.
    const ya = try deflate.zlibCompress(alloc, &.{ 0, 0x0f, 0xbd, 0xff, 0xfe }, 6);
    defer alloc.free(ya);
    png_buf.shrinkRetainingCapacity(8);
    var ya_hdr = hdr16;
    ya_hdr[9] = 4;
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IHDR", &ya_hdr)]);
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IDAT", ya)]);
    try png_buf.appendSlice(alloc, tmp[0..appendChunk(&tmp, "IEND", &.{})]);
    var near = try readMemU8(alloc, png_buf.items, .linear, 1.0);
    defer near.deinit(alloc);
    try std.testing.expect(near.source_nonopaque_alpha and near.pixels_f32.?[1] == 1);
    try std.testing.expect(near.texture_only_alpha);
    // The f32 minimax sRGB curve puts 4029 on the low side of a half-ULP tie.
    var srgb = try readMemU8(alloc, png_buf.items, .srgb, 1.0);
    defer srgb.deinit(alloc);
    try std.testing.expectEqual(@as(f32, 0.005046844482421875), srgb.pixels_f32.?[0]);
}

test "PNG grayscale Paeth predictor resolves left and above ties and rejects filter five" {
    const t = std.testing;
    // Columns 1 and 3 tie with upper-left. Column 5 selects upper-left outright.
    var raw = [_]u8{ 0, 2, 3, 2, 0, 4, 8, 18, 4, 254, 7, 252, 6, 250, 195, 70 };
    const pixels = [_]u8{ 2, 3, 2, 0, 4, 8, 18, 0, 7, 3, 6, 0, 199, 13 };
    for ([_]u8{ 4, 5 }) |filter| {
        raw[8] = filter;
        const compressed = try deflate.zlibCompress(t.allocator, &raw, 6);
        defer t.allocator.free(compressed);
        var png: [256]u8 = undefined;
        @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
        var n: usize = 8;
        n += appendChunk(png[n..], "IHDR", &.{ 0, 0, 0, 7, 0, 0, 0, 2, 8, 0, 0, 0, 0 });
        n += appendChunk(png[n..], "IDAT", compressed);
        n += appendChunk(png[n..], "IEND", &.{});
        if (filter == 5) {
            try t.expectError(error.InvalidPng, readMem(t.allocator, png[0..n], .linear, 1));
            try t.expectError(error.InvalidPng, readMemU8(t.allocator, png[0..n], .linear, 1));
            continue;
        }
        var full = try readMem(t.allocator, png[0..n], .linear, 1);
        defer full.deinit(t.allocator);
        var compact = try readMemU8(t.allocator, png[0..n], .linear, 1);
        defer compact.deinit(t.allocator);
        try t.expectEqual(1, full.n_channels);
        try t.expectEqual(1, compact.n_channels);
        try t.expectEqualSlices(u8, &pixels, compact.pixels_u8.?);
        for (pixels, full.pixels_f32.?) |px, value|
            try t.expectApproxEqAbs(@as(f32, @floatFromInt(px)) / 255, value, 1e-7);
    }
}
