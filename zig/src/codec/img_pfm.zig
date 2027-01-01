// zig/src/codec/img_pfm.zig — Zero-CRT PFM, QOI, TGA, and Radiance HDR codecs.
// Ported faithfully from c/src/codec/img_pfm.c (auto-dispatch lives in codec.zig).
const std = @import("std");
const ctypes = @import("types.zig");
const img_png = @import("img_png.zig");
const sys_types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const fs = @import("../sys/fs.zig");

pub const Error = error{
    InvalidPfm,
    InvalidQoi,
    InvalidTga,
    InvalidHdr,
    UnsupportedFormat,
    ImageTooLarge,
};

const srgb_lut = img_png.srgb_u8_to_linear;

inline fn linToSrgbU8(x: f32) u8 {
    if (x <= 0.0 or math.isnanf(x)) return 0;
    if (x >= 1.0) return 255;
    const s: f32 = if (x <= 0.0031308) (12.92 * x) else (1.055 * math.powf(x, 1.0 / 2.4) - 0.055);
    const q: i32 = @intFromFloat(s * 255.0 + 0.5);
    return @intCast(std.math.clamp(q, 0, 255));
}

inline fn rdLe16(p: []const u8) u16 {
    return std.mem.readInt(u16, p[0..2], .little);
}

inline fn rdBe32(p: []const u8) u32 {
    return std.mem.readInt(u32, p[0..4], .big);
}

inline fn wrBe32(p: []u8, v: u32) void {
    std.mem.writeInt(u32, p[0..4], v, .big);
}

inline fn isWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

fn shrinkOwned(allocator: std.mem.Allocator, buf: []u8, len: usize) ![]u8 {
    if (len == buf.len) return buf;
    if (allocator.resize(buf, len)) return buf[0..len];
    const exact = try allocator.alloc(u8, len);
    @memcpy(exact, buf[0..len]);
    allocator.free(buf);
    return exact;
}

// ============================================================================
// PFM (Portable FloatMap) Reader & Writer
// ============================================================================

fn pfmSkipWsComments(data: []const u8, pos_in: usize) usize {
    var pos = pos_in;
    while (pos < data.len) {
        if (isWs(data[pos])) {
            pos += 1;
        } else if (data[pos] == '#') {
            while (pos < data.len and data[pos] != '\n') pos += 1;
        } else {
            break;
        }
    }
    return pos;
}

fn pfmReadToken(data: []const u8, pos: *usize) ?[]const u8 {
    var p = pfmSkipWsComments(data, pos.*);
    const start = p;
    while (p < data.len and !isWs(data[p])) p += 1;
    if (p == start) return null;
    pos.* = p;
    return data[start..p];
}

pub fn readPfmMem(allocator: std.mem.Allocator, data: []const u8) !ctypes.Image {
    if (data.len < 8) return error.InvalidPfm;
    if (data[0] != 'P' or (data[1] != 'F' and data[1] != 'f')) return error.InvalidPfm;
    const nch: i32 = if (data[1] == 'F') 3 else 1;
    if (!isWs(data[2])) return error.InvalidPfm;

    var pos: usize = 2;
    const w_tok = pfmReadToken(data, &pos) orelse return error.InvalidPfm;
    const w64 = std.fmt.parseInt(i64, w_tok, 10) catch return error.InvalidPfm;
    if (w64 <= 0 or w64 > (1 << 24)) return error.InvalidPfm;

    const h_tok = pfmReadToken(data, &pos) orelse return error.InvalidPfm;
    const h64 = std.fmt.parseInt(i64, h_tok, 10) catch return error.InvalidPfm;
    if (h64 <= 0 or h64 > (1 << 24)) return error.InvalidPfm;

    const sc_tok = pfmReadToken(data, &pos) orelse return error.InvalidPfm;
    const sc64 = std.fmt.parseFloat(f64, sc_tok) catch return error.InvalidPfm;
    if (!math.isfinite(sc64) or sc64 == 0.0) return error.InvalidPfm;

    // Single whitespace terminator (or CRLF)
    if (pos >= data.len or !isWs(data[pos])) return error.InvalidPfm;
    if (data[pos] == '\r' and pos + 1 < data.len and data[pos + 1] == '\n') {
        pos += 2;
    } else {
        pos += 1;
    }

    const row_floats: u64 = @as(u64, @intCast(w64)) * @as(u64, @intCast(nch));
    const tot_floats: u64 = row_floats * @as(u64, @intCast(h64));
    const tot_bytes: u64 = tot_floats * 4;
    if (tot_floats > (@as(u64, 1) << 30) or tot_bytes > data.len - pos) return error.InvalidPfm;

    const pixels = try allocator.alloc(f32, @intCast(tot_floats));
    errdefer allocator.free(pixels);

    const is_be = (sc64 > 0.0);
    const abs_scale = math.fabsf(@floatCast(sc64));
    const need_scale = (abs_scale != 1.0);
    const src = data[pos..];
    const row_floats_u: usize = @intCast(row_floats);
    const row_bytes: usize = row_floats_u * 4;
    const h_u: usize = @intCast(h64);
    const native_little = (@import("builtin").cpu.arch.endian() == .little);

    for (0..h_u) |y| {
        const srow = src[(h_u - 1 - y) * row_bytes ..];
        const drow = pixels[y * row_floats_u .. (y + 1) * row_floats_u];
        if (!is_be and !need_scale and native_little) {
            @memcpy(std.mem.sliceAsBytes(drow), srow[0..row_bytes]);
        } else {
            for (0..row_floats_u) |idx| {
                const bits = std.mem.readInt(u32, srow[idx * 4 ..][0..4], if (is_be) .big else .little);
                var v = sys_types.u32ToF32(bits);
                if (need_scale) v *= abs_scale;
                drow[idx] = v;
            }
        }
    }

    return .{
        .width = @intCast(w64),
        .height = @intCast(h64),
        .n_channels = nch,
        .fmt = .float,
        .colorspace = .srgb,
        .has_alpha = false,
        .pixels_f32 = pixels,
        .data_x0 = 0,
        .data_y0 = 0,
        .data_x1 = @intCast(w64),
        .data_y1 = @intCast(h64),
        .full_w = @intCast(w64),
        .full_h = @intCast(h64),
    };
}

pub fn encodePfmMem(allocator: std.mem.Allocator, img: *const ctypes.Image) ![]u8 {
    if (img.width <= 0 or img.height <= 0) return error.InvalidPfm;
    if (img.pixels_f32 == null and img.pixels_u8 == null) return error.InvalidPfm;

    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const src_ch: usize = @intCast(img.n_channels);
    if (src_ch == 0) return error.InvalidPfm;
    const dst_ch: usize = if (src_ch == 1) 1 else 3;

    var hdr_buf: [64]u8 = undefined;
    const hdr = std.fmt.bufPrint(&hdr_buf, "{s}\n{d} {d}\n-1\n", .{
        if (dst_ch == 1) "Pf" else "PF",
        img.width,
        img.height,
    }) catch return error.InvalidPfm;

    const row_floats = w * dst_ch;
    const body_bytes = h * row_floats * 4;
    const buf = try allocator.alloc(u8, hdr.len + body_bytes);
    @memcpy(buf[0..hdr.len], hdr);

    const body = buf[hdr.len..];
    for (0..h) |y| {
        const sy = h - 1 - y; // bottom-to-top
        const drow = body[y * row_floats * 4 ..];
        if (img.pixels_f32) |pf| {
            const srow = pf[sy * w * src_ch ..];
            for (0..w) |x| {
                const sp = srow[x * src_ch ..];
                const dp = drow[x * dst_ch * 4 ..];
                std.mem.writeInt(u32, dp[0..4], sys_types.f32ToU32(sp[0]), .little);
                if (dst_ch == 3) {
                    const g = if (src_ch >= 2) sp[1] else sp[0];
                    const b = if (src_ch >= 3) sp[2] else sp[0];
                    std.mem.writeInt(u32, dp[4..8], sys_types.f32ToU32(g), .little);
                    std.mem.writeInt(u32, dp[8..12], sys_types.f32ToU32(b), .little);
                }
            }
        } else {
            const pu = img.pixels_u8.?;
            const srow = pu[sy * w * src_ch ..];
            for (0..w) |x| {
                const sp = srow[x * src_ch ..];
                const dp = drow[x * dst_ch * 4 ..];
                std.mem.writeInt(u32, dp[0..4], sys_types.f32ToU32(srgb_lut[sp[0]]), .little);
                if (dst_ch == 3) {
                    const g = srgb_lut[if (src_ch >= 2) sp[1] else sp[0]];
                    const b = srgb_lut[if (src_ch >= 3) sp[2] else sp[0]];
                    std.mem.writeInt(u32, dp[4..8], sys_types.f32ToU32(g), .little);
                    std.mem.writeInt(u32, dp[8..12], sys_types.f32ToU32(b), .little);
                }
            }
        }
    }

    return buf;
}

pub fn writePfm(allocator: std.mem.Allocator, path: []const u8, img: *const ctypes.Image) !void {
    const buf = try encodePfmMem(allocator, img);
    defer allocator.free(buf);
    try fs.writeFile(path, buf);
}

// ============================================================================
// QOI (Quite OK Image) Reader & Writer
// ============================================================================

inline fn qoiHash(r: u8, g: u8, b: u8, a: u8) u32 {
    return (@as(u32, r) * 3 + @as(u32, g) * 5 + @as(u32, b) * 7 + @as(u32, a) * 11) & 63;
}

pub fn readQoiMem(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding) !ctypes.Image {
    return readQoiMemGamma(allocator, data, enc, 2.2);
}

pub fn readQoiMemGamma(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding, gamma: f32) !ctypes.Image {
    return readQoiMemImpl(allocator, data, enc, gamma, false);
}

fn makeByteLut(enc: ctypes.ImgEncoding, gamma: f32) [256]f32 {
    if (enc != .linear and enc != .gamma) return srgb_lut;
    const g: f32 = if (gamma > 0) gamma else 2.2;
    var lut: [256]f32 = undefined;
    for (&lut, 0..) |*v, i| {
        const u = @as(f32, @floatFromInt(i)) / 255;
        v.* = if (enc == .linear) u else math.powf(u, g);
    }
    return lut;
}

// Compact texture reads preserve the original bytes until filtering.
inline fn storeBytePixel(dst: anytype, nc: usize, lut: *const [256]f32, rgba: [4]u8) void {
    const ncolor: usize = if (nc <= 2) 1 else 3;
    if (@TypeOf(dst[0]) == u8) {
        @memcpy(dst[0..ncolor], rgba[0..ncolor]);
        if (nc > ncolor) dst[ncolor] = rgba[3];
    } else {
        for (0..ncolor) |k| dst[k] = lut[rgba[k]];
        if (nc > ncolor) dst[ncolor] = @as(f32, @floatFromInt(rgba[3])) / 255;
    }
}

pub fn readQoiMemImpl(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding, gamma: f32, comptime compact: bool) !ctypes.Image {
    if (data.len < 22) return error.InvalidQoi;
    if (!std.mem.eql(u8, data[0..4], "qoif")) return error.InvalidQoi;

    const w = rdBe32(data[4..]);
    const h = rdBe32(data[8..]);
    const ch = data[12];
    const cs = data[13];
    if (w == 0 or h == 0 or w > (1 << 24) or h > (1 << 24)) return error.InvalidQoi;
    if ((ch != 3 and ch != 4) or cs > 1) return error.InvalidQoi;

    const npix: u64 = @as(u64, w) * @as(u64, h);
    const nfloats: u64 = npix * @as(u64, ch);
    if (nfloats > (@as(u64, 1) << 30)) return error.ImageTooLarge;

    const pixels = try allocator.alloc(if (compact) u8 else f32, @intCast(nfloats));
    errdefer allocator.free(pixels);
    const encoding: ctypes.ImgEncoding = if (compact or enc == .auto) (if (cs == 1) .linear else .srgb) else enc;
    const lut: [256]f32 = if (compact) undefined else makeByteLut(encoding, gamma);

    var index: [64][4]u8 = @splat(.{ 0, 0, 0, 0 });
    var r: u8 = 0;
    var g: u8 = 0;
    var b: u8 = 0;
    var a: u8 = 255;
    var run: u32 = 0;
    var pos: usize = 14;
    const chunks_end = data.len - 8;
    const ch_u: usize = ch;
    const npix_u: usize = @intCast(npix);

    for (0..npix_u) |px| {
        if (run > 0) {
            run -= 1;
        } else if (pos < chunks_end) {
            const b1 = data[pos];
            pos += 1;
            if (b1 == 0xFE) { // QOI_OP_RGB
                if (pos + 3 > chunks_end) return error.InvalidQoi;
                r = data[pos];
                g = data[pos + 1];
                b = data[pos + 2];
                pos += 3;
            } else if (b1 == 0xFF) { // QOI_OP_RGBA
                if (pos + 4 > chunks_end) return error.InvalidQoi;
                r = data[pos];
                g = data[pos + 1];
                b = data[pos + 2];
                a = data[pos + 3];
                pos += 4;
            } else if ((b1 & 0xC0) == 0x00) { // QOI_OP_INDEX
                const idx = b1 & 0x3F;
                r = index[idx][0];
                g = index[idx][1];
                b = index[idx][2];
                a = index[idx][3];
            } else if ((b1 & 0xC0) == 0x40) { // QOI_OP_DIFF
                r = r +% ((b1 >> 4) & 3) -% 2;
                g = g +% ((b1 >> 2) & 3) -% 2;
                b = b +% (b1 & 3) -% 2;
            } else if ((b1 & 0xC0) == 0x80) { // QOI_OP_LUMA
                if (pos >= chunks_end) return error.InvalidQoi;
                const b2 = data[pos];
                pos += 1;
                const vg: i8 = @as(i8, @intCast(b1 & 0x3F)) - 32;
                const dr_dg: i8 = @as(i8, @intCast((b2 >> 4) & 0x0F)) - 8;
                const db_dg: i8 = @as(i8, @intCast(b2 & 0x0F)) - 8;
                r = r +% @as(u8, @bitCast(vg +% dr_dg));
                g = g +% @as(u8, @bitCast(vg));
                b = b +% @as(u8, @bitCast(vg +% db_dg));
            } else { // QOI_OP_RUN
                run = b1 & 0x3F;
            }
            const hidx = qoiHash(r, g, b, a);
            index[hidx][0] = r;
            index[hidx][1] = g;
            index[hidx][2] = b;
            index[hidx][3] = a;
        } else {
            return error.InvalidQoi;
        }

        storeBytePixel(pixels[px * ch_u ..], ch_u, &lut, .{ r, g, b, a });
    }

    return .{
        .width = @intCast(w),
        .height = @intCast(h),
        .n_channels = ch,
        .fmt = .u8,
        .colorspace = .srgb,
        .has_alpha = (ch == 4),
        .alpha_linear = (ch == 4),
        .u8_encoding = encoding,
        .u8_gamma = gamma,
        .pixels_f32 = if (compact) null else pixels,
        .pixels_u8 = if (compact) pixels else null,
        .data_x0 = 0,
        .data_y0 = 0,
        .data_x1 = @intCast(w),
        .data_y1 = @intCast(h),
        .full_w = @intCast(w),
        .full_h = @intCast(h),
    };
}

pub fn encodeQoiMem(allocator: std.mem.Allocator, img: *const ctypes.Image) ![]u8 {
    if (img.width <= 0 or img.height <= 0) return error.InvalidQoi;
    if (img.pixels_f32 == null and img.pixels_u8 == null) return error.InvalidQoi;

    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const src_ch: usize = @intCast(img.n_channels);
    if (src_ch == 0) return error.InvalidQoi;
    const ch: u8 = if (src_ch == 4 or src_ch == 2) 4 else 3;
    const npix: usize = w * h;
    const max_size = 14 + npix * (@as(usize, ch) + 1) + 8;

    const buf = try allocator.alloc(u8, max_size);
    errdefer allocator.free(buf);

    @memcpy(buf[0..4], "qoif");
    wrBe32(buf[4..8], @intCast(w));
    wrBe32(buf[8..12], @intCast(h));
    buf[12] = ch;
    buf[13] = 0; // sRGB with linear alpha
    var pos: usize = 14;

    var index: [64][4]u8 = @splat(.{ 0, 0, 0, 0 });
    var pr: u8 = 0;
    var pg: u8 = 0;
    var pb: u8 = 0;
    var pa: u8 = 255;
    var run: u32 = 0;

    for (0..npix) |idx| {
        var r: u8 = 0;
        var g: u8 = 0;
        var b: u8 = 0;
        var a: u8 = 255;
        if (img.pixels_f32) |pf| {
            const sp = pf[idx * src_ch ..];
            if (src_ch == 1) {
                const v = linToSrgbU8(sp[0]);
                r = v;
                g = v;
                b = v;
            } else if (src_ch == 2) {
                const v = linToSrgbU8(sp[0]);
                r = v;
                g = v;
                b = v;
                const aq: i32 = @intFromFloat(sys_types.f32Clamp(sp[1], 0.0, 1.0) * 255.0 + 0.5);
                a = @intCast(std.math.clamp(aq, 0, 255));
            } else {
                r = linToSrgbU8(sp[0]);
                g = linToSrgbU8(sp[1]);
                b = linToSrgbU8(sp[2]);
                if (src_ch >= 4) {
                    const aq: i32 = @intFromFloat(sys_types.f32Clamp(sp[3], 0.0, 1.0) * 255.0 + 0.5);
                    a = @intCast(std.math.clamp(aq, 0, 255));
                }
            }
        } else {
            const pu = img.pixels_u8.?;
            const sp = pu[idx * src_ch ..];
            if (src_ch == 1) {
                r = sp[0];
                g = sp[0];
                b = sp[0];
            } else if (src_ch == 2) {
                r = sp[0];
                g = sp[0];
                b = sp[0];
                a = sp[1];
            } else {
                r = sp[0];
                g = sp[1];
                b = sp[2];
                if (src_ch >= 4) a = sp[3];
            }
        }

        if (r == pr and g == pg and b == pb and a == pa) {
            run += 1;
            if (run == 62 or idx + 1 == npix) {
                buf[pos] = @intCast(0xC0 | (run - 1));
                pos += 1;
                run = 0;
            }
        } else {
            if (run > 0) {
                buf[pos] = @intCast(0xC0 | (run - 1));
                pos += 1;
                run = 0;
            }
            const hidx = qoiHash(r, g, b, a);
            if (index[hidx][0] == r and index[hidx][1] == g and
                index[hidx][2] == b and index[hidx][3] == a)
            {
                buf[pos] = @intCast(hidx);
                pos += 1;
            } else {
                index[hidx][0] = r;
                index[hidx][1] = g;
                index[hidx][2] = b;
                index[hidx][3] = a;
                if (a == pa) {
                    const vr: i8 = @bitCast(r -% pr);
                    const vg: i8 = @bitCast(g -% pg);
                    const vb: i8 = @bitCast(b -% pb);
                    const vg_r: i8 = vr -% vg;
                    const vg_b: i8 = vb -% vg;
                    if (vr > -3 and vr < 2 and vg > -3 and vg < 2 and vb > -3 and vb < 2) {
                        const ur: u8 = @intCast(vr + 2);
                        const ug: u8 = @intCast(vg + 2);
                        const ub: u8 = @intCast(vb + 2);
                        buf[pos] = 0x40 | (ur << 4) | (ug << 2) | ub;
                        pos += 1;
                    } else if (vg_r > -9 and vg_r < 8 and vg > -33 and vg < 32 and vg_b > -9 and vg_b < 8) {
                        const ug: u8 = @intCast(vg + 32);
                        const ugr: u8 = @intCast(vg_r + 8);
                        const ugb: u8 = @intCast(vg_b + 8);
                        buf[pos] = 0x80 | ug;
                        buf[pos + 1] = (ugr << 4) | ugb;
                        pos += 2;
                    } else {
                        buf[pos] = 0xFE;
                        buf[pos + 1] = r;
                        buf[pos + 2] = g;
                        buf[pos + 3] = b;
                        pos += 4;
                    }
                } else {
                    buf[pos] = 0xFF;
                    buf[pos + 1] = r;
                    buf[pos + 2] = g;
                    buf[pos + 3] = b;
                    buf[pos + 4] = a;
                    pos += 5;
                }
            }
        }
        pr = r;
        pg = g;
        pb = b;
        pa = a;
    }

    const qoi_end = [8]u8{ 0, 0, 0, 0, 0, 0, 0, 1 };
    @memcpy(buf[pos .. pos + 8], &qoi_end);
    pos += 8;
    return shrinkOwned(allocator, buf, pos);
}

pub fn writeQoi(allocator: std.mem.Allocator, path: []const u8, img: *const ctypes.Image) !void {
    const buf = try encodeQoiMem(allocator, img);
    defer allocator.free(buf);
    try fs.writeFile(path, buf);
}

// ============================================================================
// TGA (Truevision Targa) Reader
// ============================================================================

fn tgaUnpackPixel(
    p: []const u8,
    bpp: u8,
    img_type: u8,
    cmap: ?[]const u8,
    cmap_first: u32,
    cmap_len: u32,
    cmap_bpp: u8,
) [4]u8 {
    var rgba = [4]u8{ 0, 0, 0, 255 };
    const base_type = img_type & 7; // 1=cmap, 2=truecolor, 3=gray
    if (base_type == 1) {
        const idx: u32 = if (bpp == 8) p[0] else rdLe16(p);
        if (idx < cmap_first or idx - cmap_first >= cmap_len) return rgba;
        const entry_bytes: usize = (@as(usize, cmap_bpp) + 7) >> 3;
        const cp = cmap.?[@as(usize, idx - cmap_first) * entry_bytes ..];
        return tgaUnpackPixel(cp, cmap_bpp, 2, null, 0, 0, 0);
    }
    if (base_type == 3) {
        rgba[0] = p[0];
        rgba[1] = p[0];
        rgba[2] = p[0];
        if (bpp == 16) rgba[3] = p[1];
        return rgba;
    }
    // True-color (base_type == 2)
    if (bpp == 15 or bpp == 16) {
        const v = rdLe16(p);
        const r5: u8 = @intCast((v >> 10) & 0x1F);
        const g5: u8 = @intCast((v >> 5) & 0x1F);
        const b5: u8 = @intCast(v & 0x1F);
        rgba[0] = (r5 << 3) | (r5 >> 2);
        rgba[1] = (g5 << 3) | (g5 >> 2);
        rgba[2] = (b5 << 3) | (b5 >> 2);
        rgba[3] = if (bpp == 16 and (v & 0x8000) == 0) 0 else 255;
    } else if (bpp == 24) {
        rgba[2] = p[0];
        rgba[1] = p[1];
        rgba[0] = p[2];
    } else if (bpp == 32) {
        rgba[2] = p[0];
        rgba[1] = p[1];
        rgba[0] = p[2];
        rgba[3] = p[3];
    }
    return rgba;
}

inline fn tgaStorePixel(
    pixels: anytype,
    idx: usize,
    w: usize,
    h: usize,
    out_ch: usize,
    top_down: bool,
    right_to_left: bool,
    lut: *const [256]f32,
    rgba: [4]u8,
) void {
    const sx = idx % w;
    const sy = idx / w;
    const dx = if (right_to_left) (w - 1 - sx) else sx;
    const dy = if (top_down) sy else (h - 1 - sy);
    storeBytePixel(pixels[(dy * w + dx) * out_ch ..], out_ch, lut, rgba);
}

pub fn readTgaMem(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding) !ctypes.Image {
    return readTgaMemGamma(allocator, data, enc, 2.2);
}

pub fn readTgaMemGamma(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding, gamma: f32) !ctypes.Image {
    return readTgaMemImpl(allocator, data, enc, gamma, false);
}

pub fn readTgaMemImpl(allocator: std.mem.Allocator, data: []const u8, enc: ctypes.ImgEncoding, gamma: f32, comptime compact: bool) !ctypes.Image {
    if (data.len < 18) return error.InvalidTga;

    const id_len = data[0];
    const cmap_type = data[1];
    const img_type = data[2];
    const cmap_first = rdLe16(data[3..]);
    const cmap_len = rdLe16(data[5..]);
    const cmap_bpp = data[7];
    const w = rdLe16(data[12..]);
    const h = rdLe16(data[14..]);
    const bpp = data[16];
    const desc = data[17];

    if (w == 0 or h == 0) return error.InvalidTga;
    const is_rle = (img_type == 9 or img_type == 10 or img_type == 11);
    const base_type = img_type & 7;
    if (img_type != 1 and img_type != 2 and img_type != 3 and !is_rle) return error.UnsupportedFormat;
    if (cmap_type > 1) return error.InvalidTga;
    if (base_type == 1 and (cmap_type != 1 or cmap_len == 0 or (bpp != 8 and bpp != 16))) return error.InvalidTga;
    if (base_type == 2 and (bpp != 15 and bpp != 16 and bpp != 24 and bpp != 32)) return error.InvalidTga;
    if (base_type == 3 and (bpp != 8 and bpp != 16)) return error.InvalidTga;

    var pos: usize = 18 + @as(usize, id_len);
    if (pos > data.len) return error.InvalidTga;

    var cmap: ?[]const u8 = null;
    if (cmap_type == 1) {
        const cmap_entry_bytes: usize = (@as(usize, cmap_bpp) + 7) >> 3;
        const cmap_bytes: usize = @as(usize, cmap_len) * cmap_entry_bytes;
        if (cmap_entry_bytes < 2 or cmap_entry_bytes > 4 or cmap_bytes > data.len - pos) return error.InvalidTga;
        cmap = data[pos .. pos + cmap_bytes];
        pos += cmap_bytes;
    }

    const src_bpp_bytes: usize = (@as(usize, bpp) + 7) >> 3;
    const effective_bpp: u8 = if (base_type == 1) cmap_bpp else bpp;
    var out_ch: i32 = 3;
    var has_alpha = false;
    if (base_type == 3) {
        if (bpp == 16 and (desc & 0x0F) > 0) {
            out_ch = 2;
            has_alpha = true;
        } else {
            out_ch = 1;
        }
    } else if (effective_bpp == 32) {
        out_ch = 4;
        has_alpha = true;
    }

    const w_u: usize = w;
    const h_u: usize = h;
    const out_ch_u: usize = @intCast(out_ch);
    const npix: usize = w_u * h_u;
    const pixels = try allocator.alloc(if (compact) u8 else f32, npix * out_ch_u);
    errdefer allocator.free(pixels);
    const encoding: ctypes.ImgEncoding = if (compact or enc == .auto) .srgb else enc;
    const lut: [256]f32 = if (compact) undefined else makeByteLut(encoding, gamma);

    const top_down = (desc & 0x20) != 0;
    const right_to_left = (desc & 0x10) != 0;

    var idx: usize = 0;
    while (idx < npix) {
        if (is_rle) {
            if (pos >= data.len) return error.InvalidTga;
            const hdr = data[pos];
            pos += 1;
            const count: usize = @as(usize, hdr & 0x7F) + 1;
            if (idx + count > npix) return error.InvalidTga;
            if ((hdr & 0x80) != 0) {
                if (src_bpp_bytes > data.len - pos) return error.InvalidTga;
                const rgba = tgaUnpackPixel(data[pos..], bpp, img_type, cmap, cmap_first, cmap_len, cmap_bpp);
                pos += src_bpp_bytes;
                for (0..count) |_| {
                    tgaStorePixel(pixels, idx, w_u, h_u, out_ch_u, top_down, right_to_left, &lut, rgba);
                    idx += 1;
                }
            } else {
                if (count * src_bpp_bytes > data.len - pos) return error.InvalidTga;
                for (0..count) |_| {
                    const rgba = tgaUnpackPixel(data[pos..], bpp, img_type, cmap, cmap_first, cmap_len, cmap_bpp);
                    pos += src_bpp_bytes;
                    tgaStorePixel(pixels, idx, w_u, h_u, out_ch_u, top_down, right_to_left, &lut, rgba);
                    idx += 1;
                }
            }
        } else {
            if (src_bpp_bytes > data.len - pos) return error.InvalidTga;
            const rgba = tgaUnpackPixel(data[pos..], bpp, img_type, cmap, cmap_first, cmap_len, cmap_bpp);
            pos += src_bpp_bytes;
            tgaStorePixel(pixels, idx, w_u, h_u, out_ch_u, top_down, right_to_left, &lut, rgba);
            idx += 1;
        }
    }

    return .{
        .width = w,
        .height = h,
        .n_channels = out_ch,
        .fmt = .u8,
        .colorspace = .srgb,
        .has_alpha = has_alpha,
        .alpha_linear = has_alpha,
        .texture_only_alpha = has_alpha,
        .u8_encoding = encoding,
        .u8_gamma = gamma,
        .pixels_f32 = if (compact) null else pixels,
        .pixels_u8 = if (compact) pixels else null,
        .data_x0 = 0,
        .data_y0 = 0,
        .data_x1 = w,
        .data_y1 = h,
        .full_w = w,
        .full_h = h,
    };
}

// ============================================================================
// Radiance RGBE (.hdr) Reader
// ============================================================================

fn hdrReadLine(data: []const u8, pos: *usize, buf: []u8) ?[]const u8 {
    if (pos.* >= data.len) return null;
    var k: usize = 0;
    while (pos.* < data.len) {
        const c = data[pos.*];
        pos.* += 1;
        if (c == '\n') break;
        if (c != '\r' and k < buf.len) {
            buf[k] = c;
            k += 1;
        }
    }
    return buf[0..k];
}

fn parseLeadingInt(s: []const u8) ?struct { val: i64, rest: []const u8 } {
    var k: usize = 0;
    if (k < s.len and (s[k] == '+' or s[k] == '-')) k += 1;
    const dig_start = k;
    while (k < s.len and s[k] >= '0' and s[k] <= '9') k += 1;
    if (k == dig_start) return null;
    const val = std.fmt.parseInt(i64, s[0..k], 10) catch return null;
    return .{ .val = val, .rest = s[k..] };
}

pub fn readHdrMem(allocator: std.mem.Allocator, data: []const u8) !ctypes.Image {
    if (data.len < 16) return error.InvalidHdr;

    var pos: usize = 0;
    var line_buf: [256]u8 = undefined;
    const magic_line = hdrReadLine(data, &pos, &line_buf) orelse return error.InvalidHdr;
    if (!std.mem.startsWith(u8, magic_line, "#?RADIANCE") and !std.mem.startsWith(u8, magic_line, "#?RGBE")) {
        return error.InvalidHdr;
    }

    var exposure: f64 = 1.0;
    while (true) {
        const line = hdrReadLine(data, &pos, &line_buf) orelse return error.InvalidHdr;
        if (line.len == 0) break;
        if (std.mem.startsWith(u8, line, "FORMAT=")) {
            if (!std.mem.eql(u8, line[7..], "32-bit_rle_rgbe")) return error.UnsupportedFormat;
        } else if (std.mem.startsWith(u8, line, "EXPOSURE=")) {
            const trimmed = std.mem.trim(u8, line[9..], " \t");
            if (std.fmt.parseFloat(f64, trimmed)) |ev| {
                if (math.isfinite(ev) and ev > 0.0) exposure *= ev;
            } else |_| {}
        }
    }

    // Resolution string, e.g. "-Y 512 +X 1024"
    const res_line = hdrReadLine(data, &pos, &line_buf) orelse return error.InvalidHdr;
    var p = std.mem.trimStart(u8, res_line, " \t");
    var flip_y = false;
    var flip_x = false;
    if (std.mem.startsWith(u8, p, "-Y")) {
        flip_y = false;
        p = p[2..];
    } else if (std.mem.startsWith(u8, p, "+Y")) {
        flip_y = true;
        p = p[2..];
    } else {
        return error.InvalidHdr;
    }

    p = std.mem.trimStart(u8, p, " \t");
    const h_parsed = parseLeadingInt(p) orelse return error.InvalidHdr;
    if (h_parsed.val <= 0 or h_parsed.val > (1 << 20)) return error.InvalidHdr;
    p = std.mem.trimStart(u8, h_parsed.rest, " \t");

    if (std.mem.startsWith(u8, p, "+X")) {
        flip_x = false;
        p = p[2..];
    } else if (std.mem.startsWith(u8, p, "-X")) {
        flip_x = true;
        p = p[2..];
    } else {
        return error.InvalidHdr;
    }

    p = std.mem.trimStart(u8, p, " \t");
    const w_parsed = parseLeadingInt(p) orelse return error.InvalidHdr;
    if (w_parsed.val <= 0 or w_parsed.val > (1 << 20)) return error.InvalidHdr;

    const w: usize = @intCast(w_parsed.val);
    const h: usize = @intCast(h_parsed.val);
    const nfloats: u64 = @as(u64, w) * @as(u64, h) * 3;
    if (nfloats > (@as(u64, 1) << 30)) return error.ImageTooLarge;

    const pixels = try allocator.alloc(f32, @intCast(nfloats));
    errdefer allocator.free(pixels);
    const scan = try allocator.alloc(u8, w * 4);
    defer allocator.free(scan);

    var exp_lut: [256]f32 = undefined;
    exp_lut[0] = 0.0;
    const inv_exp: f32 = @floatCast(1.0 / exposure);
    for (1..256) |e| {
        exp_lut[e] = math.ldexpf(1.0, @as(i32, @intCast(e)) - 136) * inv_exp;
    }

    for (0..h) |y| {
        if (pos + 4 > data.len) return error.InvalidHdr;

        const hdr_w: usize = (@as(usize, data[pos + 2]) << 8) | @as(usize, data[pos + 3]);
        const new_rle = (w >= 8 and w <= 32767 and data[pos] == 2 and data[pos + 1] == 2 and hdr_w == w);
        if (new_rle) {
            pos += 4;
            for (0..4) |ch| {
                const dst_ch = scan[ch * w .. (ch + 1) * w];
                var x: usize = 0;
                while (x < w) {
                    if (pos >= data.len) return error.InvalidHdr;
                    const code = data[pos];
                    pos += 1;
                    if (code > 128) {
                        const count: usize = code - 128;
                        if (pos >= data.len or x + count > w) return error.InvalidHdr;
                        const val = data[pos];
                        pos += 1;
                        @memset(dst_ch[x .. x + count], val);
                        x += count;
                    } else {
                        const count: usize = code;
                        if (count == 0 or count > data.len - pos or x + count > w) return error.InvalidHdr;
                        @memcpy(dst_ch[x .. x + count], data[pos .. pos + count]);
                        pos += count;
                        x += count;
                    }
                }
            }
        } else {
            // Flat RGBE or old-style RLE (1, 1, 1, count)
            var x: usize = 0;
            var rshift: u32 = 0;
            while (x < w) {
                if (pos + 4 > data.len) return error.InvalidHdr;
                const r = data[pos];
                const g = data[pos + 1];
                const b = data[pos + 2];
                const e = data[pos + 3];
                pos += 4;
                if (r == 1 and g == 1 and b == 1 and x > 0) {
                    if (rshift >= 32) return error.InvalidHdr;
                    const count: usize = @as(usize, e) << @as(std.math.Log2Int(usize), @intCast(rshift));
                    if (count == 0 or x + count > w) return error.InvalidHdr;
                    const pr = scan[x - 1];
                    const pg = scan[w + x - 1];
                    const pb = scan[2 * w + x - 1];
                    const pe = scan[3 * w + x - 1];
                    for (0..count) |_| {
                        scan[x] = pr;
                        scan[w + x] = pg;
                        scan[2 * w + x] = pb;
                        scan[3 * w + x] = pe;
                        x += 1;
                    }
                    rshift += 8;
                } else {
                    scan[x] = r;
                    scan[w + x] = g;
                    scan[2 * w + x] = b;
                    scan[3 * w + x] = e;
                    x += 1;
                    rshift = 0;
                }
            }
        }

        const dy = if (flip_y) (h - 1 - y) else y;
        const drow = pixels[dy * w * 3 ..];
        for (0..w) |x| {
            const dx = if (flip_x) (w - 1 - x) else x;
            const sc = exp_lut[scan[3 * w + x]];
            drow[dx * 3 + 0] = @as(f32, @floatFromInt(scan[x])) * sc;
            drow[dx * 3 + 1] = @as(f32, @floatFromInt(scan[w + x])) * sc;
            drow[dx * 3 + 2] = @as(f32, @floatFromInt(scan[2 * w + x])) * sc;
        }
    }

    return .{
        .width = @intCast(w),
        .height = @intCast(h),
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .has_alpha = false,
        .pixels_f32 = pixels,
        .data_x0 = 0,
        .data_y0 = 0,
        .data_x1 = @intCast(w),
        .data_y1 = @intCast(h),
        .full_w = @intCast(w),
        .full_h = @intCast(h),
    };
}

// ============================================================================
// Unit Tests
// ============================================================================

test "pfm in-memory round-trip" {
    const alloc = std.testing.allocator;
    const pix = try alloc.alloc(f32, 3 * 2 * 3);
    defer alloc.free(pix);
    for (pix, 0..) |*v, idx| v.* = @as(f32, @floatFromInt(idx)) * 0.25 + 0.125;

    const src = ctypes.Image{
        .width = 3,
        .height = 2,
        .n_channels = 3,
        .fmt = .float,
        .pixels_f32 = pix,
    };
    const encoded = try encodePfmMem(alloc, &src);
    defer alloc.free(encoded);

    var dec = try readPfmMem(alloc, encoded);
    defer dec.deinit(alloc);
    try std.testing.expectEqual(@as(i32, 3), dec.width);
    try std.testing.expectEqual(@as(i32, 2), dec.height);
    try std.testing.expectEqual(@as(i32, 3), dec.n_channels);
    try std.testing.expectEqualSlices(f32, pix, dec.pixels_f32.?);
}

test "qoi in-memory round-trip RGBA" {
    const alloc = std.testing.allocator;
    const w: usize = 8;
    const h: usize = 5;
    const pix = try alloc.alloc(u8, w * h * 4);
    defer alloc.free(pix);
    for (0..h) |y| {
        for (0..w) |x| {
            const base = (y * w + x) * 4;
            if (x < 3) {
                // Exercise RUN opcode
                pix[base + 0] = 42;
                pix[base + 1] = 100;
                pix[base + 2] = 200;
                pix[base + 3] = 255;
            } else {
                // Exercise DIFF / LUMA / INDEX / RGBA
                pix[base + 0] = @intCast((x * 31 + y * 7) & 0xFF);
                pix[base + 1] = @intCast((x * 13 + y * 53) & 0xFF);
                pix[base + 2] = @intCast((x * 19 + y * 29) & 0xFF);
                pix[base + 3] = @intCast(255 - ((x + y) * 17 & 0x7F));
            }
        }
    }

    const src = ctypes.Image{
        .width = @intCast(w),
        .height = @intCast(h),
        .n_channels = 4,
        .fmt = .u8,
        .has_alpha = true,
        .alpha_linear = true,
        .pixels_u8 = pix,
    };
    const encoded = try encodeQoiMem(alloc, &src);
    defer alloc.free(encoded);

    var compact = try readQoiMemImpl(alloc, encoded, .auto, 1, true);
    defer compact.deinit(alloc);
    try std.testing.expectEqualSlices(u8, pix, compact.pixels_u8.?);
    var dec = try readQoiMem(alloc, encoded, .srgb);
    defer dec.deinit(alloc);
    try std.testing.expectEqual(@as(i32, @intCast(w)), dec.width);
    try std.testing.expectEqual(@as(i32, @intCast(h)), dec.height);
    try std.testing.expectEqual(@as(i32, 4), dec.n_channels);
    const pf = dec.pixels_f32.?;
    for (0..w * h) |idx| {
        try std.testing.expectEqual(srgb_lut[pix[idx * 4 + 0]], pf[idx * 4 + 0]);
        try std.testing.expectEqual(srgb_lut[pix[idx * 4 + 1]], pf[idx * 4 + 1]);
        try std.testing.expectEqual(srgb_lut[pix[idx * 4 + 2]], pf[idx * 4 + 2]);
        const exp_a: f32 = @as(f32, @floatFromInt(pix[idx * 4 + 3])) * (1.0 / 255.0);
        try std.testing.expectApproxEqAbs(exp_a, pf[idx * 4 + 3], 1e-6);
    }
}

test "tga and hdr in-memory decode" {
    const alloc = std.testing.allocator;
    // Minimal 2x2 uncompressed 24-bit top-down TGA
    const tga_bytes = [_]u8{
        0, 0, 2, 0, 0, 0, 0, 0, // id=0, cmap=0, type=2 (truecolor)
        0, 0, 0, 0, 2, 0, 2, 0, // x,y, w=2, h=2
        24, 0x20, // 24bpp, top-down
        0, 0, 255, // (0,0) BGR -> R=255
        0, 255, 0, // (1,0) BGR -> G=255
        255, 0, 0, // (0,1) BGR -> B=255
        255, 255, 255, // (1,1) white
    };
    var tga = try readTgaMem(alloc, &tga_bytes, .linear);
    defer tga.deinit(alloc);
    try std.testing.expectEqual(@as(i32, 2), tga.width);
    try std.testing.expectEqual(@as(i32, 2), tga.height);
    try std.testing.expectEqual(@as(f32, 1.0), tga.pixels_f32.?[0]);
    try std.testing.expectEqual(@as(f32, 0.0), tga.pixels_f32.?[1]);
    try std.testing.expectEqual(@as(f32, 1.0), tga.pixels_f32.?[4]);

    const bgra = [_]u8{ 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 32, 0x28, 0, 0, 255, 128 };
    var rgba = try readTgaMemImpl(alloc, &bgra, .auto, 1, true);
    defer rgba.deinit(alloc);
    try std.testing.expect(rgba.texture_only_alpha and rgba.pixels_u8.?[3] == 128);

    // Minimal 2x1 flat Radiance RGBE HDR
    const hdr_hdr = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 2\n";
    const rgbe_px = [_]u8{ 128, 0, 0, 129, 0, 128, 0, 130 }; // (1.0,0,0) and (0,2.0,0)
    const hdr_bytes = try std.mem.concat(alloc, u8, &.{ hdr_hdr, &rgbe_px });
    defer alloc.free(hdr_bytes);
    var hdr = try readHdrMem(alloc, hdr_bytes);
    defer hdr.deinit(alloc);
    try std.testing.expectEqual(@as(i32, 2), hdr.width);
    try std.testing.expectEqual(@as(i32, 1), hdr.height);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), hdr.pixels_f32.?[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), hdr.pixels_f32.?[4], 1e-6);

    // New-style RLE HDR (width=8, 1 scanline)
    const rle_hdr = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 8\n";
    // Marker: 2, 2, 0, 8; then 4 channels each with run 128+8=136
    const rle_scan = [_]u8{ 2, 2, 0, 8, 136, 128, 136, 0, 136, 64, 136, 129 };
    const hdr2_bytes = try std.mem.concat(alloc, u8, &.{ rle_hdr, &rle_scan });
    defer alloc.free(hdr2_bytes);
    var hdr2 = try readHdrMem(alloc, hdr2_bytes);
    defer hdr2.deinit(alloc);
    try std.testing.expectEqual(@as(i32, 8), hdr2.width);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), hdr2.pixels_f32.?[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), hdr2.pixels_f32.?[2], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), hdr2.pixels_f32.?[7 * 3 + 2], 1e-6);

    // RLE 24-bit TGA (2x1: run of 2 identical blue pixels)
    const tga_rle_bytes = [_]u8{
        0, 0, 10, 0, 0, 0, 0, 0, // type=10 (RLE truecolor)
        0, 0, 0, 0, 2, 0, 1, 0, // w=2, h=1
        24, 0x20, // 24bpp, top-down
        0x81, 255, 0, 0, // RLE count=2, BGR=(255,0,0) -> B=1
    };
    var compact = try readTgaMemImpl(alloc, &tga_rle_bytes, .auto, 1, true);
    defer compact.deinit(alloc);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 0, 0, 255 }, compact.pixels_u8.?);
    var tga_rle = try readTgaMem(alloc, &tga_rle_bytes, .linear);
    defer tga_rle.deinit(alloc);
    try std.testing.expectEqual(@as(f32, 0.0), tga_rle.pixels_f32.?[0]);
    try std.testing.expectEqual(@as(f32, 1.0), tga_rle.pixels_f32.?[2]);
    try std.testing.expectEqual(@as(f32, 1.0), tga_rle.pixels_f32.?[5]);
}

test "QOI opcode sequence wraps byte differences and leaves alpha linear under gamma" {
    const t = std.testing;
    // RGBA, DIFF, LUMA, RGB, two repeated pixels and INDEX.
    const data = [_]u8{
        'q', 'o', 'i', 'f', 0, 0, 0, 7, 0, 0, 0, 1, 4, 1,
        0xff, 255, 0, 128, 64, 0x76, 0xa3, 0x94, 0xfe, 10, 20, 30, 0xc1, 61,
        0, 0, 0, 0, 0, 0, 0, 1,
    };
    const expected = [_][4]u8{
        .{ 255, 0, 128, 64 }, .{ 0, 255, 128, 64 }, .{ 4, 2, 127, 64 }, .{ 10, 20, 30, 64 },
        .{ 10, 20, 30, 64 }, .{ 10, 20, 30, 64 }, .{ 255, 0, 128, 64 },
    };
    for ([_]bool{ false, true }) |gamma| {
        var img = if (gamma) try readQoiMemGamma(t.allocator, &data, .gamma, 2) else try readQoiMem(t.allocator, &data, .auto);
        defer img.deinit(t.allocator);
        try t.expect(img.width == 7 and img.height == 1 and img.n_channels == 4 and img.has_alpha);
        for (expected, 0..) |pixel, i| {
            for (pixel, 0..) |byte, c| {
                const x = @as(f32, @floatFromInt(byte)) / 255;
                try t.expectApproxEqAbs(if (gamma and c < 3) x * x else x, img.pixels_f32.?[4 * i + c], 1e-7);
            }
        }
    }
    try t.expectError(error.InvalidQoi, readQoiMem(t.allocator, data[0 .. data.len - 1], .auto));
}
