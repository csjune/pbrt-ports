// zig/src/codec/img_exr.zig — Zero-CRT OpenEXR 2.0 Scanline + Tiled + Multipart Reader & Writer.
// Ported faithfully from c/src/codec/img_exr.c.
// Supports: NONE, RLE, ZIPS, ZIP, PIZ (Huffman + 2D Haar), PXR24, B44/B44A, DWAA/DWAB;
//           Half/Float/Uint, RGB/RGBA/Y/RY/BY (with 14-tap chroma upsampling), chromaticities->colorspace,
//           and multi-threaded scanline/tile decompression & compression via thread.parallelFor.
const std = @import("std");
const stypes = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const ctypes = @import("types.zig");
const deflate = @import("deflate.zig");

pub const ExrError = error{
    InvalidExr,
    UnsupportedExr,
    DecompressFailed,
    OutOfMemory,
};

// ============================================================================
// Little-Endian & String Helpers
// ============================================================================

inline fn rdU16(p: []const u8) u16 {
    return std.mem.readInt(u16, p[0..2], .little);
}

inline fn rdU32(p: []const u8) u32 {
    return std.mem.readInt(u32, p[0..4], .little);
}

inline fn rdI32(p: []const u8) i32 {
    return std.mem.readInt(i32, p[0..4], .little);
}

inline fn rdU64(p: []const u8) u64 {
    return std.mem.readInt(u64, p[0..8], .little);
}

inline fn rdI64(p: []const u8) i64 {
    return std.mem.readInt(i64, p[0..8], .little);
}

inline fn rdF32(p: []const u8) f32 {
    return @bitCast(rdU32(p));
}

inline fn wrU16(p: []u8, v: u16) void {
    std.mem.writeInt(u16, p[0..2], v, .little);
}

inline fn wrU32(p: []u8, v: u32) void {
    std.mem.writeInt(u32, p[0..4], v, .little);
}

inline fn wrI32(p: []u8, v: i32) void {
    std.mem.writeInt(i32, p[0..4], v, .little);
}

inline fn wrU64(p: []u8, v: u64) void {
    std.mem.writeInt(u64, p[0..8], v, .little);
}

inline fn wrF32(p: []u8, v: f32) void {
    wrU32(p, @bitCast(v));
}

inline fn exrLower(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn exrStreqIcase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (exrLower(ca) != exrLower(cb)) return false;
    }
    return true;
}

fn exrStrnlenBounded(p: []const u8) ?usize {
    return std.mem.indexOfScalar(u8, p, 0);
}

inline fn i32Clamp(x: i32, lo: i32, hi: i32) i32 {
    return if (x < lo) lo else if (x > hi) hi else x;
}

// ============================================================================
// OpenEXR Header & Channel Types
// ============================================================================

const EXR_PT_UINT: i32 = 0;
const EXR_PT_HALF: i32 = 1;
const EXR_PT_FLOAT: i32 = 2;

const EXR_COMP_NONE: i32 = 0;
const EXR_COMP_RLE: i32 = 1;
const EXR_COMP_ZIPS: i32 = 2;
const EXR_COMP_ZIP: i32 = 3;
const EXR_COMP_PIZ: i32 = 4;
const EXR_COMP_PXR24: i32 = 5;
const EXR_COMP_B44: i32 = 6;
const EXR_COMP_B44A: i32 = 7;
const EXR_COMP_DWAA: i32 = 8;
const EXR_COMP_DWAB: i32 = 9;

const EXR_MAX_CHANNELS: usize = 64;

const ExrChannel = struct {
    name: [256]u8 = @splat(0),
    name_len: usize = 0,
    pixel_type: i32 = 0, // 0=UINT, 1=HALF, 2=FLOAT
    p_linear: u8 = 0,
    x_sampling: i32 = 1,
    y_sampling: i32 = 1,

    fn nameSlice(self: *const ExrChannel) []const u8 {
        return self.name[0..self.name_len];
    }
};

const ExrHeader = struct {
    dw_min_x: i32 = 0,
    dw_min_y: i32 = 0,
    dw_max_x: i32 = 0,
    dw_max_y: i32 = 0,
    disp_min_x: i32 = 0,
    disp_min_y: i32 = 0,
    disp_max_x: i32 = 0,
    disp_max_y: i32 = 0,
    has_dw: bool = false,
    has_disp: bool = false,
    compression: i32 = 0,
    has_compression: bool = false,
    is_tiled: bool = false,
    is_multipart: bool = false,
    has_tiles: bool = false,
    tile_x: i32 = 0,
    tile_y: i32 = 0,
    tile_level_mode: u8 = 0,
    tile_round_mode: u8 = 0,
    chunk_count: i32 = 0,
    has_chunk_count: bool = false,
    channels: [EXR_MAX_CHANNELS]ExrChannel = @splat(.{}),
    n_channels: usize = 0,
    has_chromaticities: bool = false,
    chroma: [8]f32 = @splat(0.0), // rx, ry, gx, gy, bx, by, wx, wy
    render_time_sec: f32 = 0.0,
    spp: i32 = 0,
    camera_metadata: ctypes.CameraMetadata = .{},
};

inline fn exrPtBytes(pt: i32) usize {
    return if (pt == EXR_PT_HALF) 2 else 4;
}

fn exrLinesPerBlock(comp: i32) i32 {
    return switch (comp) {
        EXR_COMP_NONE, EXR_COMP_RLE, EXR_COMP_ZIPS => 1,
        EXR_COMP_ZIP, EXR_COMP_PXR24 => 16,
        EXR_COMP_PIZ, EXR_COMP_B44, EXR_COMP_B44A, EXR_COMP_DWAA => 32,
        EXR_COMP_DWAB => 256,
        else => 0,
    };
}

/// Number of samples in inclusive coordinate range [a, b] with sampling stride s >= 1.
fn exrNumSamples(s: i32, a: i32, b: i32) i32 {
    if (b < a) return 0;
    if (s <= 1) return b - a + 1;
    const rem = @rem(a, s);
    const first = if (rem == 0) a else if (rem > 0) a + (s - rem) else a - rem;
    if (first > b) return 0;
    return @divTrunc(b - first, s) + 1;
}

inline fn exrCoordSampled(coord: i32, s: i32) bool {
    if (s <= 1) return true;
    return @rem(coord, s) == 0;
}

// ============================================================================
// Chromaticities -> ImgColorSpace & Luminance Weights (matching OpenEXR & pbrt-v4)
// ============================================================================

fn chromaMatchF32(a: f32, b: f32) bool {
    if (a == b) return true;
    const ab = math.fabsf(b);
    if (ab < 1e-6) return math.fabsf(a - b) < 1e-3;
    return math.fabsf((a - b) / b) < 1e-3;
}

fn chromaMatchAll(c: *const [8]f32, ref: *const [8]f32) bool {
    for (0..8) |idx| {
        if (!chromaMatchF32(c[idx], ref[idx])) return false;
    }
    return true;
}

fn exrDetectColorSpace(c: *const [8]f32) ctypes.ImgColorSpace {
    const cs_srgb = [8]f32{ 0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290 };
    const cs_dcip3 = [8]f32{ 0.68, 0.32, 0.265, 0.690, 0.15, 0.06, 0.3127, 0.3290 };
    const cs_rec2020 = [8]f32{ 0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290 };
    const cs_aces = [8]f32{ 0.7347, 0.2653, 0.0, 1.0, 0.0001, -0.077, 0.32168, 0.33767 };
    if (chromaMatchAll(c, &cs_srgb)) return .srgb;
    if (chromaMatchAll(c, &cs_dcip3)) return .dci_p3;
    if (chromaMatchAll(c, &cs_rec2020)) return .rec2020;
    if (chromaMatchAll(c, &cs_aces)) return .aces2065_1;
    return .srgb;
}

fn exrGetCsChromaticities(cs: ctypes.ImgColorSpace) [8]f32 {
    return switch (cs) {
        .srgb => .{ 0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290 },
        .dci_p3 => .{ 0.68, 0.32, 0.265, 0.690, 0.15, 0.06, 0.3127, 0.3290 },
        .rec2020 => .{ 0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290 },
        .aces2065_1 => .{ 0.7347, 0.2653, 0.0, 1.0, 0.0001, -0.077, 0.32168, 0.33767 },
    };
}

/// Compute RGB->Y luminance weights from chromaticities (OpenEXR RgbaYca::computeYw).
fn exrComputeYw(hdr: *const ExrHeader) [3]f32 {
    if (!hdr.has_chromaticities) {
        return .{ 0.2126390059, 0.7151686788, 0.0721923154 };
    }
    const rx: f64 = hdr.chroma[0];
    const ry: f64 = hdr.chroma[1];
    const gx: f64 = hdr.chroma[2];
    const gy: f64 = hdr.chroma[3];
    const bx: f64 = hdr.chroma[4];
    const by: f64 = hdr.chroma[5];
    const wx: f64 = hdr.chroma[6];
    const wy: f64 = hdr.chroma[7];
    if (wy == 0.0) {
        return .{ 0.212639, 0.715169, 0.072192 };
    }
    const rz = 1.0 - rx - ry;
    const gz = 1.0 - gx - gy;
    const bz = 1.0 - bx - by;
    const Xw = wx / wy;
    const Yw = 1.0;
    const Zw = (1.0 - wx - wy) / wy;
    const det = rx * (gy * bz - gz * by) - gx * (ry * bz - rz * by) + bx * (ry * gz - rz * gy);
    if (math.fabs(det) < 1e-12) {
        return .{ 0.212639, 0.715169, 0.072192 };
    }
    const sr = (Xw * (gy * bz - gz * by) - gx * (Yw * bz - Zw * by) + bx * (Yw * gz - Zw * gy)) / det;
    const sg = (rx * (Yw * bz - Zw * by) - Xw * (ry * bz - rz * by) + bx * (ry * Zw - rz * Yw)) / det;
    const sb = (rx * (gy * Zw - gz * Yw) - gx * (ry * Zw - rz * Yw) + Xw * (ry * gz - rz * gy)) / det;
    return .{
        @floatCast(sr * ry),
        @floatCast(sg * gy),
        @floatCast(sb * by),
    };
}

// ============================================================================
// Shared EXR Decompression Primitives: RLE, Predictor + Reorder
// ============================================================================

fn exrRleDecompress(src: []const u8, dst: []u8) bool {
    var sp: usize = 0;
    var dp: usize = 0;
    while (sp < src.len) {
        const n: i8 = @bitCast(src[sp]);
        sp += 1;
        if (n < 0) {
            const cnt: usize = @intCast(-@as(i32, n));
            if (cnt > src.len - sp or cnt > dst.len - dp) return false;
            @memcpy(dst[dp .. dp + cnt], src[sp .. sp + cnt]);
            sp += cnt;
            dp += cnt;
        } else {
            const cnt: usize = @as(usize, @intCast(n)) + 1;
            if (sp >= src.len or cnt > dst.len - dp) return false;
            @memset(dst[dp .. dp + cnt], src[sp]);
            sp += 1;
            dp += cnt;
        }
    }
    return dp == dst.len;
}

fn exrUnpredictAndReorder(tmp: []u8, dst: []u8) void {
    const n = dst.len;
    var idx: usize = 1;
    while (idx < n) : (idx += 1) {
        tmp[idx] = tmp[idx] +% tmp[idx - 1] -% 128;
    }
    var t1: usize = 0;
    var t2: usize = (n + 1) >> 1;
    var o: usize = 0;
    while (o < n) {
        dst[o] = tmp[t1];
        o += 1;
        t1 += 1;
        if (o < n) {
            dst[o] = tmp[t2];
            o += 1;
            t2 += 1;
        }
    }
}

fn exrDeinterleaveAndPredict(src: []const u8, tmp: []u8) void {
    const n = src.len;
    var t1: usize = 0;
    var t2: usize = (n + 1) >> 1;
    var idx: usize = 0;
    while (idx < n) {
        tmp[t1] = src[idx];
        t1 += 1;
        idx += 1;
        if (idx < n) {
            tmp[t2] = src[idx];
            t2 += 1;
            idx += 1;
        }
    }
    var j: usize = n;
    while (j > 1) : (j -= 1) {
        tmp[j - 1] = tmp[j - 1] -% tmp[j - 2] +% 128;
    }
}

// ============================================================================
// OpenEXR Canonical Huffman Decoder (used by PIZ and DWAA/DWAB)
// ============================================================================

const ExrHufBR = struct {
    data: []const u8,
    pos: usize = 0,
    c: u128 = 0,
    lc: i32 = 0,
    err: bool = false,
};

inline fn hufGetBits(br: *ExrHufBR, nbits: u6) u64 {
    const nb: i32 = @intCast(nbits);
    while (br.lc < nb) {
        if (br.pos >= br.data.len) {
            br.err = true;
            return 0;
        }
        br.c = (br.c << 8) | @as(u128, br.data[br.pos]);
        br.pos += 1;
        br.lc += 8;
    }
    br.lc -= nb;
    const sh: u64 = @truncate(br.c >> @as(u7, @intCast(br.lc)));
    return sh & ((@as(u64, 1) << nbits) - 1);
}

const ExrHufDec = struct {
    len: i32 = 0, // 1..14 for short codes, 0 for long-code bucket or empty
    lit: i32 = 0, // symbol for short codes, or count of long codes in bucket
    long_off: u32 = 0,
    long_cur: u32 = 0,
};

fn hufEmit(sym: i32, rlc: i32, br: *ExrHufBR, dst: []u16, o_ptr: *usize) bool {
    const o = o_ptr.*;
    if (sym == rlc) {
        if (br.lc < 8) {
            if (br.pos >= br.data.len) return false;
            br.c = (br.c << 8) | @as(u128, br.data[br.pos]);
            br.pos += 1;
            br.lc += 8;
        }
        br.lc -= 8;
        const cs: usize = @intCast(@as(u64, @truncate(br.c >> @as(u7, @intCast(br.lc)))) & 0xFF);
        if (o == 0 or cs > dst.len - o) return false;
        const prev = dst[o - 1];
        @memset(dst[o .. o + cs], prev);
        o_ptr.* = o + cs;
        return true;
    }
    if (o >= dst.len) return false;
    dst[o] = @intCast(sym);
    o_ptr.* = o + 1;
    return true;
}

fn exrHufDecompress(allocator: std.mem.Allocator, src: []const u8, dst: []u16) bool {
    if (src.len < 20) return dst.len == 0;

    const im = rdU32(src[0..4]);
    const iM = rdU32(src[4..8]);
    const nbits = rdU32(src[12..16]);
    if (im >= 65537 or iM >= 65537 or im > iM) return false;
    const nbytes: usize = (@as(usize, nbits) + 7) >> 3;
    if (20 + nbytes > src.len) return false;

    const hcode = allocator.alloc(u64, 65537) catch return false;
    defer allocator.free(hcode);
    @memset(hcode, 0);

    const hdec = allocator.alloc(ExrHufDec, 16384) catch return false;
    defer allocator.free(hdec);
    @memset(hdec, ExrHufDec{});

    // 1. Unpack code lengths (6-bit RLE)
    var br = ExrHufBR{ .data = src[20..] };
    var cur: u32 = im;
    while (cur <= iM) {
        const lv = hufGetBits(&br, 6);
        if (br.err) return false;
        if (lv == 63) { // LONG_ZEROCODE_RUN
            const zb = hufGetBits(&br, 8);
            if (br.err) return false;
            const zrun: u32 = @as(u32, @intCast(zb)) + 6;
            if (cur + zrun > iM + 1) return false;
            cur += zrun;
        } else if (lv >= 59) { // SHORT_ZEROCODE_RUN
            const zrun: u32 = @intCast(lv - 57);
            if (cur + zrun > iM + 1) return false;
            cur += zrun;
        } else {
            hcode[cur] = lv;
            cur += 1;
        }
    }

    const tbl_bytes = br.pos;
    if (tbl_bytes > src.len - 20) return false;
    if (@as(usize, nbits) > (src.len - 20 - tbl_bytes) * 8) return false;
    if (nbytes > src.len - 20 - tbl_bytes) return false;

    // 2. Canonical code table
    var ncnt: [59]u64 = @splat(0);
    for (0..65537) |idx| {
        ncnt[@intCast(hcode[idx])] += 1;
    }
    var cc: u64 = 0;
    var bi: usize = 58;
    while (bi > 0) : (bi -= 1) {
        const nc = (cc + ncnt[bi]) >> 1;
        ncnt[bi] = cc;
        cc = nc;
    }
    for (0..65537) |idx| {
        const l = hcode[idx];
        if (l > 0) {
            const li: usize = @intCast(l);
            hcode[idx] = l | (ncnt[li] << 6);
            ncnt[li] += 1;
        }
    }

    // 3. Build 14-bit decode table + flat long-code buckets
    var tot_long: usize = 0;
    var sym_i: u32 = im;
    while (sym_i <= iM) : (sym_i += 1) {
        const v = hcode[sym_i];
        const c = v >> 6;
        const l: u32 = @intCast(v & 63);
        if (l == 0) continue;
        if (l > 58) return false;
        if ((c >> @as(u6, @intCast(l))) != 0) return false;
        if (l > 14) {
            const buck: u32 = @intCast(c >> @as(u6, @intCast(l - 14)));
            if (buck >= 16384 or hdec[buck].len != 0) return false;
            hdec[buck].lit += 1;
            tot_long += 1;
        } else {
            const sh: u5 = @intCast(14 - l);
            const p0: u32 = @as(u32, @intCast(c)) << sh;
            const cnt: u32 = @as(u32, 1) << sh;
            for (0..cnt) |k| {
                const slot = p0 + @as(u32, @intCast(k));
                if (hdec[slot].len != 0 or hdec[slot].lit != 0) return false;
                hdec[slot].len = @intCast(l);
                hdec[slot].lit = @intCast(sym_i);
            }
        }
    }

    var long_syms: []u32 = &.{};
    defer if (long_syms.len > 0) allocator.free(long_syms);
    if (tot_long > 0) {
        long_syms = allocator.alloc(u32, tot_long) catch return false;
        var off: u32 = 0;
        for (0..16384) |k| {
            if (hdec[k].len == 0 and hdec[k].lit > 0) {
                hdec[k].long_off = off;
                hdec[k].long_cur = off;
                off += @intCast(hdec[k].lit);
            }
        }
        sym_i = im;
        while (sym_i <= iM) : (sym_i += 1) {
            const v = hcode[sym_i];
            const l: u32 = @intCast(v & 63);
            if (l > 14) {
                const buck: u32 = @intCast((v >> 6) >> @as(u6, @intCast(l - 14)));
                long_syms[hdec[buck].long_cur] = sym_i;
                hdec[buck].long_cur += 1;
            }
        }
    }

    // 4. Decode bitstream
    const in_buf = src[20 + tbl_bytes .. 20 + tbl_bytes + nbytes];
    br = ExrHufBR{ .data = in_buf };
    var o: usize = 0;

    while (br.pos < nbytes) {
        br.c = (br.c << 8) | @as(u128, in_buf[br.pos]);
        br.pos += 1;
        br.lc += 8;
        while (br.lc >= 14) {
            const idx: u32 = @intCast(@as(u64, @truncate(br.c >> @as(u7, @intCast(br.lc - 14)))) & 16383);
            const e = hdec[idx];
            if (e.len != 0) {
                if (e.len > br.lc) return false;
                br.lc -= e.len;
                if (!hufEmit(e.lit, @intCast(iM), &br, dst, &o)) return false;
            } else {
                if (e.lit <= 0) return false;
                var found = false;
                var j: i32 = 0;
                while (j < e.lit) : (j += 1) {
                    const sym = long_syms[e.long_off + @as(u32, @intCast(j))];
                    const hv = hcode[sym];
                    const ll: i32 = @intCast(hv & 63);
                    const lcode = hv >> 6;
                    while (br.lc < ll and br.pos < nbytes) {
                        br.c = (br.c << 8) | @as(u128, in_buf[br.pos]);
                        br.pos += 1;
                        br.lc += 8;
                    }
                    if (br.lc >= ll) {
                        const mb = @as(u64, @truncate(br.c >> @as(u7, @intCast(br.lc - ll)))) &
                            ((@as(u64, 1) << @as(u6, @intCast(ll))) - 1);
                        if (mb == lcode) {
                            br.lc -= ll;
                            if (!hufEmit(@intCast(sym), @intCast(iM), &br, dst, &o)) return false;
                            found = true;
                            break;
                        }
                    }
                }
                if (!found) return false;
            }
        }
    }

    // Trailing bits
    const pad: i32 = @intCast((8 - (nbits & 7)) & 7);
    if (br.lc < pad) return false;
    br.c >>= @as(u7, @intCast(pad));
    br.lc -= pad;
    while (br.lc > 0) {
        if (br.lc >= 14) return false;
        const idx: u32 = @intCast(@as(u64, @truncate(br.c << @as(u7, @intCast(14 - br.lc)))) & 16383);
        const e = hdec[idx];
        if (e.len == 0 or e.len > br.lc) return false;
        br.lc -= e.len;
        if (!hufEmit(e.lit, @intCast(iM), &br, dst, &o)) return false;
    }

    return o == dst.len;
}

// ============================================================================
// PIZ Decompressor (2D Haar Wavelet + Bitmap LUT + Huffman)
// ============================================================================

inline fn pizWdec14(l: u16, h: u16, a: *u16, b: *u16) void {
    const ls: i32 = @as(i16, @bitCast(l));
    const hs: i32 = @as(i16, @bitCast(h));
    const ai: i32 = ls +% (hs & 1) +% (hs >> 1);
    const bi: i32 = ai -% hs;
    a.* = @truncate(@as(u32, @bitCast(ai)));
    b.* = @truncate(@as(u32, @bitCast(bi)));
}

inline fn pizWdec16(l: u16, h: u16, a: *u16, b: *u16) void {
    const m: u32 = l;
    const d: u32 = h;
    const bb: u32 = (m -% (d >> 1)) & 0xFFFF;
    const aa: u32 = (d +% bb -% 32768) & 0xFFFF;
    a.* = @truncate(aa);
    b.* = @truncate(bb);
}

fn exrWav2dDecode(buf: []u16, base: usize, nx: i32, ox: usize, ny: i32, oy: usize, max_val: u16) void {
    const w14 = max_val < 16384;
    const n = if (nx > ny) ny else nx;
    if (n <= 1) return;

    var p2: u32 = 1;
    while (p2 <= @as(u32, @intCast(n))) p2 <<= 1;
    p2 >>= 1;
    var p: u32 = p2 >> 1;

    while (p >= 1) {
        const oy1 = oy * p;
        const oy2 = oy * p2;
        const ox1 = ox * p;
        const ox2 = ox * p2;
        const ey = base + oy * @as(usize, @intCast(ny - @as(i32, @intCast(p2))));
        const ex_span = ox * @as(usize, @intCast(nx - @as(i32, @intCast(p2))));

        var py = base;
        while (py <= ey) : (py += oy2) {
            const ex = py + ex_span;
            var px = py;
            while (px <= ex) : (px += ox2) {
                const q00 = &buf[px];
                const q01 = &buf[px + ox1];
                const q10 = &buf[px + oy1];
                const q11 = &buf[px + oy1 + ox1];
                var t00: u16 = undefined;
                var t01: u16 = undefined;
                var t10: u16 = undefined;
                var t11: u16 = undefined;
                if (w14) {
                    pizWdec14(q00.*, q10.*, &t00, &t10);
                    pizWdec14(q01.*, q11.*, &t01, &t11);
                    pizWdec14(t00, t01, q00, q01);
                    pizWdec14(t10, t11, q10, q11);
                } else {
                    pizWdec16(q00.*, q10.*, &t00, &t10);
                    pizWdec16(q01.*, q11.*, &t01, &t11);
                    pizWdec16(t00, t01, q00, q01);
                    pizWdec16(t10, t11, q10, q11);
                }
            }
            if ((nx & @as(i32, @intCast(p))) != 0) {
                const q0 = &buf[px];
                const q1 = &buf[px + oy1];
                if (w14) pizWdec14(q0.*, q1.*, q0, q1) else pizWdec16(q0.*, q1.*, q0, q1);
            }
        }
        if ((ny & @as(i32, @intCast(p))) != 0) {
            const ex = py + ex_span;
            var px = py;
            while (px <= ex) : (px += ox2) {
                const q0 = &buf[px];
                const q1 = &buf[px + ox1];
                if (w14) pizWdec14(q0.*, q1.*, q0, q1) else pizWdec16(q0.*, q1.*, q0, q1);
            }
        }
        p2 = p;
        p >>= 1;
    }
}

fn exrPizDecompress(
    allocator: std.mem.Allocator,
    src: []const u8,
    dst: []u8,
    chs: []const ExrChannel,
    chunk_x0: i32,
    chunk_w: i32,
    chunk_y0: i32,
    chunk_h: i32,
) bool {
    if (src.len < 4 or (dst.len & 1) != 0) return false;

    var bitmap: [8192]u8 = @splat(0);
    const min_nz = rdU16(src[0..2]);
    const max_nz = rdU16(src[2..4]);
    if (max_nz >= 8192) return false;
    var pos: usize = 4;
    if (min_nz <= max_nz) {
        const cnt: usize = @as(usize, max_nz - min_nz) + 1;
        if (pos + cnt > src.len) return false;
        @memcpy(bitmap[min_nz .. min_nz + cnt], src[pos .. pos + cnt]);
        pos += cnt;
    }
    if (pos + 4 > src.len) return false;
    const huf_bytes: usize = rdU32(src[pos .. pos + 4]);
    pos += 4;
    if (huf_bytes > src.len - pos) return false;

    const lut = allocator.alloc(u16, 65536) catch return false;
    defer allocator.free(lut);
    @memset(lut, 0);

    const n_u16 = dst.len >> 1;
    const wav = allocator.alloc(u16, n_u16) catch return false;
    defer allocator.free(wav);
    @memset(wav, 0);

    var lk: u32 = 0;
    for (0..65536) |idx| {
        if (idx == 0 or ((bitmap[idx >> 3] >> @as(u3, @intCast(idx & 7))) & 1) != 0) {
            lut[lk] = @intCast(idx);
            lk += 1;
        }
    }
    const max_val: u16 = if (lk > 0) @intCast(lk - 1) else 0;

    if (!exrHufDecompress(allocator, src[pos .. pos + huf_bytes], wav)) return false;

    // Per-channel 2D Haar decode (subsampling aware)
    var ch_base: [EXR_MAX_CHANNELS]usize = @splat(0);
    var ch_nx: [EXR_MAX_CHANNELS]i32 = @splat(0);
    var ch_ny: [EXR_MAX_CHANNELS]i32 = @splat(0);
    var ch_sz: [EXR_MAX_CHANNELS]usize = @splat(0);
    var wpos: usize = 0;
    for (chs, 0..) |ch, c| {
        const nx = exrNumSamples(ch.x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
        const ny = exrNumSamples(ch.y_sampling, chunk_y0, chunk_y0 + chunk_h - 1);
        const sz: usize = if (ch.pixel_type == EXR_PT_HALF) 1 else 2;
        ch_base[c] = wpos;
        ch_nx[c] = nx;
        ch_ny[c] = ny;
        ch_sz[c] = sz;
        if (nx > 0 and ny > 0) {
            const nxu: usize = @intCast(nx);
            const nyu: usize = @intCast(ny);
            for (0..sz) |j| {
                exrWav2dDecode(wav, wpos + j, nx, sz, ny, nxu * sz, max_val);
            }
            wpos += nxu * nyu * sz;
        }
    }
    if (wpos != n_u16) return false;

    // Apply reverse LUT
    for (wav) |*w| {
        w.* = lut[w.*];
    }

    // Rearrange channel-planar -> scanline-major channel-planar (little-endian u16)
    var ch_row_idx: [EXR_MAX_CHANNELS]usize = @splat(0);
    var doff: usize = 0;
    var y: i32 = 0;
    while (y < chunk_h) : (y += 1) {
        const abs_y = chunk_y0 + y;
        for (chs, 0..) |ch, c| {
            if (!exrCoordSampled(abs_y, ch.y_sampling) or ch_nx[c] == 0) continue;
            const row_u16 = @as(usize, @intCast(ch_nx[c])) * ch_sz[c];
            const src_row = wav[ch_base[c] + ch_row_idx[c] * row_u16 ..][0..row_u16];
            for (src_row) |val| {
                wrU16(dst[doff .. doff + 2], val);
                doff += 2;
            }
            ch_row_idx[c] += 1;
        }
    }

    return doff == dst.len;
}

// ============================================================================
// PXR24 Decompressor (24-bit float / half / uint delta + zlib)
// ============================================================================

fn exrPxr24Decompress(
    allocator: std.mem.Allocator,
    src: []const u8,
    dst: []u8,
    chs: []const ExrChannel,
    chunk_x0: i32,
    chunk_w: i32,
    chunk_y0: i32,
    chunk_h: i32,
) bool {
    var dec_sz: usize = 0;
    var y: i32 = 0;
    while (y < chunk_h) : (y += 1) {
        const abs_y = chunk_y0 + y;
        for (chs) |ch| {
            if (!exrCoordSampled(abs_y, ch.y_sampling)) continue;
            const nx = exrNumSamples(ch.x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
            const pb: usize = if (ch.pixel_type == EXR_PT_HALF) 2 else if (ch.pixel_type == EXR_PT_FLOAT) 3 else 4;
            dec_sz += @as(usize, @intCast(nx)) * pb;
        }
    }

    const scr = allocator.alloc(u8, if (dec_sz > 0) dec_sz else 1) catch return false;
    defer allocator.free(scr);
    const zgot = deflate.zlibDecompressInto(src, scr[0..dec_sz]) catch return false;
    if (zgot != dec_sz) return false;

    var si: usize = 0;
    var oi: usize = 0;
    y = 0;
    while (y < chunk_h) : (y += 1) {
        const abs_y = chunk_y0 + y;
        for (chs) |ch| {
            if (!exrCoordSampled(abs_y, ch.y_sampling)) continue;
            const nx: usize = @intCast(exrNumSamples(ch.x_sampling, chunk_x0, chunk_x0 + chunk_w - 1));
            var pixel: u32 = 0;
            if (ch.pixel_type == EXR_PT_UINT) {
                const p0 = scr[si .. si + nx];
                const p1 = scr[si + nx .. si + 2 * nx];
                const p2 = scr[si + 2 * nx .. si + 3 * nx];
                const p3 = scr[si + 3 * nx .. si + 4 * nx];
                si += nx * 4;
                for (0..nx) |x| {
                    const diff: u32 = (@as(u32, p0[x]) << 24) | (@as(u32, p1[x]) << 16) | (@as(u32, p2[x]) << 8) | @as(u32, p3[x]);
                    pixel +%= diff;
                    wrU32(dst[oi .. oi + 4], pixel);
                    oi += 4;
                }
            } else if (ch.pixel_type == EXR_PT_HALF) {
                const p0 = scr[si .. si + nx];
                const p1 = scr[si + nx .. si + 2 * nx];
                si += nx * 2;
                for (0..nx) |x| {
                    const diff: u32 = (@as(u32, p0[x]) << 8) | @as(u32, p1[x]);
                    pixel +%= diff;
                    wrU16(dst[oi .. oi + 2], @truncate(pixel));
                    oi += 2;
                }
            } else { // FLOAT (24-bit)
                const p0 = scr[si .. si + nx];
                const p1 = scr[si + nx .. si + 2 * nx];
                const p2 = scr[si + 2 * nx .. si + 3 * nx];
                si += nx * 3;
                for (0..nx) |x| {
                    const diff: u32 = (@as(u32, p0[x]) << 24) | (@as(u32, p1[x]) << 16) | (@as(u32, p2[x]) << 8);
                    pixel +%= diff;
                    wrU32(dst[oi .. oi + 4], pixel);
                    oi += 4;
                }
            }
        }
    }

    return oi == dst.len;
}

// ============================================================================
// B44 / B44A Decompressor (4x4 Half blocks + logTable + subsampling support)
// ============================================================================

var g_b44_log_table: [65536]u16 = @splat(0);
var g_b44_log_ready: std.atomic.Value(u32) = .init(0);

fn b44InitLogTable() void {
    while (true) {
        const st = g_b44_log_ready.load(.acquire);
        if (st == 2) return;
        if (st == 1) {
            std.atomic.spinLoopHint();
            continue;
        }
        if (g_b44_log_ready.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
            for (0..65536) |idx| {
                const hf = stypes.halfToF32(@intCast(idx));
                if (!math.isfinitef(hf) or hf < 0.0) {
                    g_b44_log_table[idx] = 0;
                } else if (hf == 0.0) {
                    g_b44_log_table[idx] = 0xFC00; // -inf in half (8 * log(0))
                } else {
                    const lv = 8.0 * math.log(@as(f64, @floatCast(hf)));
                    g_b44_log_table[idx] = stypes.f32ToHalf(@floatCast(lv));
                }
            }
            g_b44_log_ready.store(2, .release);
            return;
        }
    }
}

inline fn b44Unpack14(b: *const [14]u8, s: *[16]u16) void {
    s[0] = (@as(u16, b[0]) << 8) | @as(u16, b[1]);
    const shift: u5 = @intCast(b[2] >> 2);
    const bias: u32 = @as(u32, 0x20) << shift;

    s[4] = @truncate(@as(u32, s[0]) +% ((((@as(u32, b[2]) << 4) | (@as(u32, b[3]) >> 4)) & 0x3F) << shift) -% bias);
    s[8] = @truncate(@as(u32, s[4]) +% ((((@as(u32, b[3]) << 2) | (@as(u32, b[4]) >> 6)) & 0x3F) << shift) -% bias);
    s[12] = @truncate(@as(u32, s[8]) +% ((@as(u32, b[4]) & 0x3F) << shift) -% bias);

    s[1] = @truncate(@as(u32, s[0]) +% (@as(u32, b[5] >> 2) << shift) -% bias);
    s[5] = @truncate(@as(u32, s[4]) +% ((((@as(u32, b[5]) << 4) | (@as(u32, b[6]) >> 4)) & 0x3F) << shift) -% bias);
    s[9] = @truncate(@as(u32, s[8]) +% ((((@as(u32, b[6]) << 2) | (@as(u32, b[7]) >> 6)) & 0x3F) << shift) -% bias);
    s[13] = @truncate(@as(u32, s[12]) +% ((@as(u32, b[7]) & 0x3F) << shift) -% bias);

    s[2] = @truncate(@as(u32, s[1]) +% (@as(u32, b[8] >> 2) << shift) -% bias);
    s[6] = @truncate(@as(u32, s[5]) +% ((((@as(u32, b[8]) << 4) | (@as(u32, b[9]) >> 4)) & 0x3F) << shift) -% bias);
    s[10] = @truncate(@as(u32, s[9]) +% ((((@as(u32, b[9]) << 2) | (@as(u32, b[10]) >> 6)) & 0x3F) << shift) -% bias);
    s[14] = @truncate(@as(u32, s[13]) +% ((@as(u32, b[10]) & 0x3F) << shift) -% bias);

    s[3] = @truncate(@as(u32, s[2]) +% (@as(u32, b[11] >> 2) << shift) -% bias);
    s[7] = @truncate(@as(u32, s[6]) +% ((((@as(u32, b[11]) << 4) | (@as(u32, b[12]) >> 4)) & 0x3F) << shift) -% bias);
    s[11] = @truncate(@as(u32, s[10]) +% ((((@as(u32, b[12]) << 2) | (@as(u32, b[13]) >> 6)) & 0x3F) << shift) -% bias);
    s[15] = @truncate(@as(u32, s[14]) +% ((@as(u32, b[13]) & 0x3F) << shift) -% bias);

    for (0..16) |idx| {
        s[idx] = if ((s[idx] & 0x8000) != 0) (s[idx] & 0x7FFF) else ~s[idx];
    }
}

inline fn b44Unpack3(b: *const [3]u8, s: *[16]u16) void {
    var v: u16 = (@as(u16, b[0]) << 8) | @as(u16, b[1]);
    v = if ((v & 0x8000) != 0) (v & 0x7FFF) else ~v;
    @memset(s, v);
}

fn exrB44Decompress(
    allocator: std.mem.Allocator,
    src: []const u8,
    dst: []u8,
    chs: []const ExrChannel,
    chunk_x0: i32,
    chunk_w: i32,
    chunk_y0: i32,
    chunk_h: i32,
) bool {
    b44InitLogTable();

    var ch_off: [EXR_MAX_CHANNELS]usize = @splat(0);
    var ch_nx: [EXR_MAX_CHANNELS]i32 = @splat(0);
    var ch_ny: [EXR_MAX_CHANNELS]i32 = @splat(0);
    var scr_total: usize = 0;
    for (chs, 0..) |ch, c| {
        const nx = exrNumSamples(ch.x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
        const ny = exrNumSamples(ch.y_sampling, chunk_y0, chunk_y0 + chunk_h - 1);
        ch_off[c] = scr_total;
        ch_nx[c] = nx;
        ch_ny[c] = ny;
        scr_total += @as(usize, @intCast(nx)) * @as(usize, @intCast(ny)) * exrPtBytes(ch.pixel_type);
    }
    if (scr_total != dst.len) return false;

    const scr = allocator.alloc(u8, if (scr_total > 0) scr_total else 1) catch return false;
    defer allocator.free(scr);

    var in_pos: usize = 0;
    for (chs, 0..) |ch, c| {
        const nx: usize = @intCast(ch_nx[c]);
        const ny: usize = @intCast(ch_ny[c]);
        const bpe = exrPtBytes(ch.pixel_type);
        const nbytes = nx * ny * bpe;
        if (nbytes == 0) continue;

        if (ch.pixel_type != EXR_PT_HALF) {
            if (nbytes > src.len - in_pos) return false;
            @memcpy(scr[ch_off[c] .. ch_off[c] + nbytes], src[in_pos .. in_pos + nbytes]);
            in_pos += nbytes;
            continue;
        }

        const ch_bytes = scr[ch_off[c] .. ch_off[c] + nbytes];
        var y: usize = 0;
        while (y < ny) : (y += 4) {
            var x: usize = 0;
            while (x < nx) : (x += 4) {
                if (in_pos + 3 > src.len) return false;
                var s: [16]u16 = undefined;
                if (src[in_pos + 2] >= (13 << 2)) {
                    b44Unpack3(src[in_pos .. in_pos + 3][0..3], &s);
                    in_pos += 3;
                } else {
                    if (in_pos + 14 > src.len) return false;
                    b44Unpack14(src[in_pos .. in_pos + 14][0..14], &s);
                    in_pos += 14;
                }
                if (ch.p_linear != 0) {
                    for (0..16) |k| s[k] = g_b44_log_table[s[k]];
                }
                const nw = if (x + 4 <= nx) 4 else (nx - x);
                for (0..4) |dy| {
                    if (y + dy >= ny) break;
                    const row_base = ((y + dy) * nx + x) * 2;
                    for (0..nw) |dx| {
                        wrU16(ch_bytes[row_base + dx * 2 ..][0..2], s[dy * 4 + dx]);
                    }
                }
            }
        }
    }

    // Rearrange channel-planar -> scanline-major channel-planar
    var ch_row_idx: [EXR_MAX_CHANNELS]usize = @splat(0);
    var out_pos: usize = 0;
    var y: i32 = 0;
    while (y < chunk_h) : (y += 1) {
        const abs_y = chunk_y0 + y;
        for (chs, 0..) |ch, c| {
            if (!exrCoordSampled(abs_y, ch.y_sampling) or ch_nx[c] == 0) continue;
            const bpl = @as(usize, @intCast(ch_nx[c])) * exrPtBytes(ch.pixel_type);
            const soff = ch_off[c] + ch_row_idx[c] * bpl;
            @memcpy(dst[out_pos .. out_pos + bpl], scr[soff .. soff + bpl]);
            out_pos += bpl;
            ch_row_idx[c] += 1;
        }
    }

    return out_pos == dst.len;
}

// ============================================================================
// DWAA / DWAB Decompressor (DwaToLinear LUT, 8x8 iDCT, CSC709, v0/v1/v2 rules)
// ============================================================================

var g_dwa_to_linear: [65536]u16 = @splat(0);
var g_dwa_lut_ready: std.atomic.Value(u32) = .init(0);

fn dwaInitLut() void {
    while (true) {
        const st = g_dwa_lut_ready.load(.acquire);
        if (st == 2) return;
        if (st == 1) {
            std.atomic.spinLoopHint();
            continue;
        }
        if (g_dwa_lut_ready.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
            g_dwa_to_linear[0] = 0;
            for (1..65536) |idx| {
                if ((idx & 0x7C00) == 0x7C00) {
                    g_dwa_to_linear[idx] = 0;
                    continue;
                }
                const hf = stypes.halfToF32(@intCast(idx));
                const sgn: f32 = if (hf < 0.0) -1.0 else 1.0;
                const ah = math.fabsf(hf);
                const val: f32 = if (ah <= 1.0)
                    sgn * math.powf(ah, 2.2)
                else blk: {
                    const ex = ah - 1.0;
                    break :blk if (ex > 45.0)
                        sgn * std.math.inf(f32)
                    else
                        sgn * math.powf(0x1.20cce8p+3, ex); // pow(2.7182818, 2.2) in f32
                };
                g_dwa_to_linear[idx] = stypes.f32ToHalf(val);
            }
            g_dwa_lut_ready.store(2, .release);
            return;
        }
    }
}

const g_dwa_zigzag = [64]u8{
    0,  1,  5,  6,  14, 15, 27, 28,
    2,  4,  7,  13, 16, 26, 29, 42,
    3,  8,  12, 17, 25, 30, 41, 43,
    9,  11, 18, 24, 31, 40, 44, 53,
    10, 19, 23, 32, 39, 45, 52, 54,
    20, 22, 33, 38, 46, 51, 55, 60,
    21, 34, 37, 47, 50, 56, 59, 61,
    35, 36, 48, 49, 57, 58, 62, 63,
};

// Exact OpenEXR DWA DCT constants
const DWA_A: f32 = 0x1.6a09f4p-2; // 0.35355339
const DWA_B: f32 = 0x1.f62982p-2; // 0.49039264
const DWA_C: f32 = 0x1.d906cp-2; // 0.46193977
const DWA_D: f32 = 0x1.a9b668p-2; // 0.41573481
const DWA_E: f32 = 0x1.1c73cep-2; // 0.27778512
const DWA_F: f32 = 0x1.87de6cp-3; // 0.19134172
const DWA_G: f32 = 0x1.8f8c1cp-4; // 0.09754516

// Match the row and column sums of OpenEXR's AVX inverse DCT. Regrouping
// them can change the rounded half used by the nonlinear lookup.
fn dwaIdct1d(r: *[8]f32, comptime pass: enum { row, column }) void {
    const x0 = r[0];
    const x1 = r[1];
    const x2 = r[2];
    const x3 = r[3];
    const x4 = r[4];
    const x5 = r[5];
    const x6 = r[6];
    const x7 = r[7];

    var e0: f32 = undefined;
    var e1: f32 = undefined;
    var e2: f32 = undefined;
    var e3: f32 = undefined;
    var o1: f32 = undefined;
    var o2: f32 = undefined;
    var o3: f32 = undefined;

    const o0 = (x1 * DWA_B + x3 * DWA_D) + (x5 * DWA_E + x7 * DWA_G);
    if (pass == .column) {
        const sum = x0 * DWA_A + x4 * DWA_A;
        const diff = x0 * DWA_A - x4 * DWA_A;
        const p = x2 * DWA_C + x6 * DWA_F;
        const q = x2 * DWA_F - x6 * DWA_C;
        e0 = sum + p;
        e1 = diff + q;
        e2 = diff - q;
        e3 = sum - p;
        o1 = x1 * DWA_D - (x3 * DWA_G + x5 * DWA_B) - x7 * DWA_E;
        o2 = x1 * DWA_E - x3 * DWA_B + x5 * DWA_G + x7 * DWA_D;
        o3 = (x1 * DWA_G + x5 * DWA_D) - (x3 * DWA_E + x7 * DWA_B);
    } else {
        e0 = (x0 * DWA_A + x2 * DWA_C) + (x4 * DWA_A + x6 * DWA_F);
        e1 = (x0 * DWA_A + x2 * DWA_F) - (x4 * DWA_A + x6 * DWA_C);
        e2 = (x0 * DWA_A - x2 * DWA_F) - (x4 * DWA_A - x6 * DWA_C);
        e3 = (x0 * DWA_A - x2 * DWA_C) + (x4 * DWA_A - x6 * DWA_F);
        o1 = (x1 * DWA_D - x3 * DWA_G) - (x5 * DWA_B + x7 * DWA_E);
        o2 = (x1 * DWA_E - x3 * DWA_B) + (x5 * DWA_G + x7 * DWA_D);
        o3 = (x1 * DWA_G - x3 * DWA_E) + (x5 * DWA_D - x7 * DWA_B);
    }

    r[0] = e0 + o0;
    r[7] = e0 - o0;
    r[1] = e1 + o1;
    r[6] = e1 - o1;
    r[2] = e2 + o2;
    r[5] = e2 - o2;
    r[3] = e3 + o3;
    r[4] = e3 - o3;
}

fn dwaIdct8x8(data: *[64]f32, zeroed_rows: i32) void {
    if (zeroed_rows == 7) {
        dwaIdct1d(data[0..8], .row);
        for (0..8) |x| {
            const v = data[x] * DWA_A;
            for (0..8) |y| data[y * 8 + x] = v;
        }
        return;
    }
    const nz: usize = @intCast(8 - zeroed_rows);
    for (0..nz) |y| {
        dwaIdct1d(data[y * 8 ..][0..8], .row);
    }
    for (0..8) |x| {
        var col: [8]f32 = undefined;
        for (0..8) |y| {
            col[y] = if (y < nz) data[y * 8 + x] else 0.0;
        }
        dwaIdct1d(&col, .column);
        for (0..8) |y| {
            data[y * 8 + x] = col[y];
        }
    }
}

const DwaRule = struct {
    suffix: []const u8 = "",
    scheme: i32 = 0, // 0=UNKNOWN, 1=LOSSY_DCT, 2=RLE
    pt: i32 = 0,
    csc: i32 = -1, // -1, 0, 1, 2
    ci: bool = false,
};

const DwaPrefixSlot = struct {
    prefix: []const u8 = "",
    idx: [3]i32 = .{ -1, -1, -1 },
};

fn dwaLossyDctDecode(
    allocator: std.mem.Allocator,
    num_comp: usize,
    ch_idx: *const [3]i32,
    chs: []const ExrChannel,
    row_offs: []const usize,
    packed_ac: []const u16,
    ac_lim: usize,
    ac_pos_p: *usize,
    packed_dc: []const u16,
    dc_pos_p: *usize,
    rem_dc_p: *usize,
    use_to_linear: bool,
    width: usize,
    height: usize,
    dst: []u8,
) bool {
    const nbx = (width + 7) >> 3;
    const nby = (height + 7) >> 3;
    const nb_xy = nbx * nby;
    const need_dc = num_comp * nb_xy;
    if (rem_dc_p.* < need_dc) return false;

    var row_blk: [3][]u16 = .{ &.{}, &.{}, &.{} };
    defer for (0..num_comp) |k| {
        if (row_blk[k].len > 0) allocator.free(row_blk[k]);
    };
    var curr_dc: [3]usize = @splat(0);
    const dc_start = dc_pos_p.*;
    for (0..num_comp) |c| {
        row_blk[c] = allocator.alloc(u16, nbx * 64) catch return false;
        @memset(row_blk[c], 0);
        curr_dc[c] = dc_start + c * nb_xy;
    }

    var ac_pos = ac_pos_p.*;
    var dct_data: [3][64]f32 = undefined;
    var half_zig: [64]u16 = undefined;

    for (0..nby) |by| {
        const max_y = if (by == nby - 1) (height - by * 8) else 8;
        for (0..nbx) |bx| {
            var blk_const = true;
            for (0..num_comp) |comp| {
                @memset(&half_zig, 0);
                const dc_val = packed_dc[curr_dc[comp]];
                curr_dc[comp] += 1;
                half_zig[0] = dc_val;

                var dcomp: usize = 1;
                var last_nz: usize = 0;
                while (dcomp < 64) {
                    if (ac_pos >= ac_lim) return false;
                    const av = packed_ac[ac_pos];
                    ac_pos += 1;
                    if (av == 0xFF00) {
                        dcomp = 64;
                    } else if ((av >> 8) == 0xFF) {
                        dcomp += @as(usize, av & 0xFF);
                    } else {
                        half_zig[dcomp] = av;
                        last_nz = dcomp;
                        dcomp += 1;
                    }
                }

                if (last_nz == 0) {
                    const v = stypes.halfToF32(dc_val) * DWA_A * DWA_A;
                    @memset(&dct_data[comp], v);
                } else {
                    blk_const = false;
                    for (0..64) |zi| {
                        dct_data[comp][zi] = stypes.halfToF32(half_zig[g_dwa_zigzag[zi]]);
                    }
                    const zrows: i32 = if (last_nz < 2)
                        7
                    else if (last_nz < 3)
                        6
                    else if (last_nz < 9)
                        5
                    else if (last_nz < 10)
                        4
                    else if (last_nz < 20)
                        3
                    else if (last_nz < 21)
                        2
                    else if (last_nz < 35)
                        1
                    else
                        0;
                    dwaIdct8x8(&dct_data[comp], zrows);
                }
            }

            if (num_comp == 3) {
                // Inverse CSC709: Y, Cb, Cr -> R, G, B
                const cnt: usize = if (blk_const) 1 else 64;
                for (0..cnt) |k| {
                    const s0 = dct_data[0][k];
                    const s1 = dct_data[1][k];
                    const s2 = dct_data[2][k];
                    dct_data[0][k] = s0 + 1.5747 * s2;
                    dct_data[1][k] = s0 - 0.1873 * s1 - 0.4682 * s2;
                    dct_data[2][k] = s0 + 1.8556 * s1;
                }
            }

            for (0..num_comp) |comp| {
                const bdst = row_blk[comp][bx * 64 ..][0..64];
                if (blk_const) {
                    const hv = stypes.f32ToHalf(dct_data[comp][0]);
                    @memset(bdst, hv);
                } else {
                    for (0..64) |k| {
                        bdst[k] = stypes.f32ToHalf(dct_data[comp][k]);
                    }
                }
            }
        }

        // Unblock 8 rows into dst
        const y0 = by * 8;
        for (0..num_comp) |comp| {
            const ch: usize = @intCast(ch_idx[comp]);
            const rb = row_blk[comp];
            for (0..max_y) |dy| {
                const uy = y0 + dy;
                const drow = dst[row_offs[ch * height + uy]..];
                for (0..width) |ux| {
                    var hv = rb[((ux >> 3) << 6) + (dy * 8 + (ux & 7))];
                    if (use_to_linear) hv = g_dwa_to_linear[hv];
                    wrU16(drow[ux * 2 ..][0..2], hv);
                }
            }
        }
    }

    // Expand FLOAT channels in-place (reverse x order)
    for (0..num_comp) |comp| {
        const ch: usize = @intCast(ch_idx[comp]);
        if (chs[ch].pixel_type == EXR_PT_FLOAT) {
            for (0..height) |uy| {
                const drow = dst[row_offs[ch * height + uy]..];
                var ux: usize = width;
                while (ux > 0) {
                    ux -= 1;
                    const hv = rdU16(drow[ux * 2 ..][0..2]);
                    wrF32(drow[ux * 4 ..][0..4], stypes.halfToF32(hv));
                }
            }
        }
    }

    ac_pos_p.* = ac_pos;
    dc_pos_p.* = dc_start + need_dc;
    rem_dc_p.* -= need_dc;
    return true;
}

fn exrDwaDecompress(
    allocator: std.mem.Allocator,
    src: []const u8,
    dst: []u8,
    chs: []const ExrChannel,
    width_i: i32,
    height_i: i32,
) bool {
    dwaInitLut();
    const n_ch = chs.len;
    if (src.len < 88 or width_i <= 0 or height_i <= 0 or n_ch == 0 or n_ch > EXR_MAX_CHANNELS) return false;
    const width: usize = @intCast(width_i);
    const height: usize = @intCast(height_i);

    const version = rdU64(src[0..8]);
    const unk_uncomp = rdI64(src[8..16]);
    const unk_comp = rdI64(src[16..24]);
    const ac_comp = rdI64(src[24..32]);
    const dc_comp = rdI64(src[32..40]);
    const rle_comp = rdI64(src[40..48]);
    const rle_uncomp = rdI64(src[48..56]);
    const rle_raw = rdI64(src[56..64]);
    const tot_ac = rdI64(src[64..72]);
    const tot_dc = rdI64(src[72..80]);
    const ac_mode = rdI64(src[80..88]);

    if (version > 2 or unk_uncomp < 0 or unk_comp < 0 or ac_comp < 0 or dc_comp < 0 or
        rle_comp < 0 or rle_uncomp < 0 or rle_raw < 0 or tot_ac < 0 or tot_dc < 0)
    {
        return false;
    }
    const unk_comp_u: usize = @intCast(unk_comp);
    const ac_comp_u: usize = @intCast(ac_comp);
    const dc_comp_u: usize = @intCast(dc_comp);
    const rle_comp_u: usize = @intCast(rle_comp);
    const unk_uncomp_u: usize = @intCast(unk_uncomp);
    const rle_uncomp_u: usize = @intCast(rle_uncomp);
    const rle_raw_u: usize = @intCast(rle_raw);
    const tot_ac_u: usize = @intCast(tot_ac);
    const tot_dc_u: usize = @intCast(tot_dc);

    if (unk_comp_u > src.len or ac_comp_u > src.len or dc_comp_u > src.len or rle_comp_u > src.len) return false;
    const comp_sum = @as(u128, unk_comp_u) + ac_comp_u + dc_comp_u + rle_comp_u;
    if (88 + comp_sum > src.len) return false;

    var stack_rules: [64]DwaRule = undefined;
    var rules_heap: []DwaRule = &.{};
    defer if (rules_heap.len > 0) allocator.free(rules_heap);
    var rules: []DwaRule = &stack_rules;
    var n_rules: usize = 0;
    var data_ptr: usize = 88;

    if (version < 2) {
        const LegacyEntry = struct { suf: []const u8, csc: i32 };
        const legacy_dct = [_]LegacyEntry{
            .{ .suf = "r", .csc = 0 },     .{ .suf = "red", .csc = 0 },
            .{ .suf = "g", .csc = 1 },     .{ .suf = "grn", .csc = 1 },
            .{ .suf = "green", .csc = 1 }, .{ .suf = "b", .csc = 2 },
            .{ .suf = "blu", .csc = 2 },   .{ .suf = "blue", .csc = 2 },
            .{ .suf = "y", .csc = -1 },    .{ .suf = "by", .csc = -1 },
            .{ .suf = "ry", .csc = -1 },
        };
        for (legacy_dct) |le| {
            rules[n_rules] = .{ .suffix = le.suf, .scheme = 1, .pt = EXR_PT_HALF, .csc = le.csc, .ci = true };
            n_rules += 1;
            rules[n_rules] = .{ .suffix = le.suf, .scheme = 1, .pt = EXR_PT_FLOAT, .csc = le.csc, .ci = true };
            n_rules += 1;
        }
        rules[n_rules] = .{ .suffix = "a", .scheme = 2, .pt = EXR_PT_UINT, .csc = -1, .ci = true };
        n_rules += 1;
        rules[n_rules] = .{ .suffix = "a", .scheme = 2, .pt = EXR_PT_HALF, .csc = -1, .ci = true };
        n_rules += 1;
        rules[n_rules] = .{ .suffix = "a", .scheme = 2, .pt = EXR_PT_FLOAT, .csc = -1, .ci = true };
        n_rules += 1;
    } else {
        if (src.len - 88 < 2) return false;
        const rsz: usize = rdU16(src[88..90]);
        if (rsz < 2 or rsz > src.len - 88) return false;
        data_ptr = 88 + rsz;

        // Pass 1: count & validate
        var rp: usize = 90;
        var rem: usize = rsz - 2;
        var cnt: usize = 0;
        while (rem > 0) {
            if (rem < 3) return false;
            const sl = exrStrnlenBounded(src[rp .. rp + rem - 2]) orelse return false;
            if (sl > 128) return false;
            const need = sl + 3;
            if (rem < need) return false;
            const val = src[rp + sl + 1];
            const typ = src[rp + sl + 2];
            const csc: i32 = @as(i32, val >> 4) - 1;
            const sch: i32 = @intCast((val >> 2) & 3);
            if (csc < -1 or csc >= 3 or sch >= 3 or typ >= 3) return false;
            if (sch == 1 and typ == EXR_PT_UINT) return false;
            cnt += 1;
            rp += need;
            rem -= need;
        }
        if (cnt > 64) {
            rules_heap = allocator.alloc(DwaRule, cnt) catch return false;
            rules = rules_heap;
        }
        rp = 90;
        rem = rsz - 2;
        while (rem > 0) {
            const sl = exrStrnlenBounded(src[rp .. rp + rem - 2]) orelse return false;
            const suf = src[rp .. rp + sl];
            const val = src[rp + sl + 1];
            const typ = src[rp + sl + 2];
            rules[n_rules] = .{
                .suffix = suf,
                .scheme = @intCast((val >> 2) & 3),
                .pt = @intCast(typ),
                .csc = @as(i32, val >> 4) - 1,
                .ci = (val & 1) != 0,
            };
            n_rules += 1;
            rp += sl + 3;
            rem -= sl + 3;
        }
    }

    const off_unk = data_ptr;
    const off_ac = off_unk + unk_comp_u;
    const off_dc = off_ac + ac_comp_u;
    const off_rle = off_dc + dc_comp_u;
    if (off_rle + rle_comp_u > src.len) return false;

    // Classify channels & build CSC prefix slots
    var ch_scheme: [EXR_MAX_CHANNELS]i32 = @splat(0);
    var ch_proc: [EXR_MAX_CHANNELS]bool = @splat(false);
    var pfx_slots: [EXR_MAX_CHANNELS]DwaPrefixSlot = @splat(.{});
    var n_pfx: usize = 0;

    for (chs, 0..) |ch, c| {
        const name = ch.nameSlice();
        const dot = std.mem.lastIndexOfScalar(u8, name, '.');
        const pfx_len: usize = if (dot) |d| d + 1 else 0;
        const pfx = name[0..pfx_len];
        const suf = name[pfx_len..];

        var slot_opt: ?usize = null;
        for (0..n_pfx) |m| {
            if (std.mem.eql(u8, pfx_slots[m].prefix, pfx)) {
                slot_opt = m;
                break;
            }
        }
        const slot = slot_opt orelse blk: {
            const s_idx = n_pfx;
            n_pfx += 1;
            pfx_slots[s_idx] = .{ .prefix = pfx };
            break :blk s_idx;
        };

        for (rules[0..n_rules]) |r| {
            if (r.pt != ch.pixel_type) continue;
            const matched = if (r.ci) exrStreqIcase(suf, r.suffix) else std.mem.eql(u8, suf, r.suffix);
            if (matched) {
                ch_scheme[c] = r.scheme;
                if (r.csc >= 0 and r.csc < 3) {
                    pfx_slots[slot].idx[@intCast(r.csc)] = @intCast(c);
                }
            }
        }
    }

    const pix_cnt = width * height;
    const blocks = ((width + 7) >> 3) * ((height + 7) >> 3);
    var n_dct: usize = 0;
    var rle_bsz: usize = 0;
    var unk_bsz: usize = 0;
    var exp_row: usize = 0;
    for (chs, 0..) |ch, c| {
        const bps = exrPtBytes(ch.pixel_type);
        exp_row += width * bps;
        const pix_b = pix_cnt * bps;
        if (ch_scheme[c] == 1) {
            n_dct += 1;
        } else if (ch_scheme[c] == 2) {
            rle_bsz += pix_b * 2;
        } else {
            unk_bsz += pix_b;
        }
    }
    if (exp_row * height != dst.len) return false;

    var planar_unk_sz: usize = 0;
    if (unk_bsz > 0) {
        const q = @max(@as(usize, 1), (unk_bsz + 9999) / 10000);
        planar_unk_sz = unk_bsz + q * 5 + 24;
    }
    const packed_ac_len = blocks * 63 * n_dct;
    const packed_dc_len = blocks * n_dct;

    var planar_unk: []u8 = &.{};
    defer if (planar_unk.len > 0) allocator.free(planar_unk);
    var packed_ac: []u16 = &.{};
    defer if (packed_ac.len > 0) allocator.free(packed_ac);
    var packed_dc: []u16 = &.{};
    defer if (packed_dc.len > 0) allocator.free(packed_dc);
    var planar_rle: []u8 = &.{};
    defer if (planar_rle.len > 0) allocator.free(planar_rle);

    // 1. UNKNOWN stream
    if (unk_comp_u > 0) {
        if (unk_uncomp_u > planar_unk_sz) return false;
        planar_unk = allocator.alloc(u8, planar_unk_sz) catch return false;
        const z = deflate.zlibDecompressInto(src[off_unk .. off_unk + unk_comp_u], planar_unk[0..unk_uncomp_u]) catch return false;
        if (z != unk_uncomp_u) return false;
    } else if (unk_uncomp_u != 0) {
        return false;
    }

    // 2. AC stream
    if (ac_comp_u > 0) {
        if (packed_ac_len == 0 or tot_ac_u > packed_ac_len) return false;
        packed_ac = allocator.alloc(u16, packed_ac_len) catch return false;
        @memset(packed_ac, 0);
        if (ac_mode == 0) {
            if (!exrHufDecompress(allocator, src[off_ac .. off_ac + ac_comp_u], packed_ac[0..tot_ac_u])) return false;
        } else if (ac_mode == 1) {
            const ac_b = tot_ac_u * 2;
            const ac_bytes = allocator.alloc(u8, ac_b) catch return false;
            defer allocator.free(ac_bytes);
            const z = deflate.zlibDecompressInto(src[off_ac .. off_ac + ac_comp_u], ac_bytes) catch return false;
            if (z != ac_b) return false;
            for (0..tot_ac_u) |k| packed_ac[k] = rdU16(ac_bytes[k * 2 ..][0..2]);
        } else {
            return false;
        }
    } else if (tot_ac_u != 0) {
        return false;
    }

    // 3. DC stream
    if (dc_comp_u > 0) {
        if (tot_dc_u == 0 or tot_dc_u > packed_dc_len) return false;
        const dc_b = tot_dc_u * 2;
        packed_dc = allocator.alloc(u16, packed_dc_len) catch return false;
        @memset(packed_dc, 0);
        const dc_tmp = allocator.alloc(u8, dc_b) catch return false;
        defer allocator.free(dc_tmp);
        const dc_reord = allocator.alloc(u8, dc_b) catch return false;
        defer allocator.free(dc_reord);
        const zdc = deflate.zlibDecompressInto(src[off_dc .. off_dc + dc_comp_u], dc_tmp) catch return false;
        if (zdc != dc_b) return false;
        exrUnpredictAndReorder(dc_tmp, dc_reord);
        for (0..tot_dc_u) |k| packed_dc[k] = rdU16(dc_reord[k * 2 ..][0..2]);
    } else if (tot_dc_u != 0) {
        return false;
    }

    // 4. RLE stream
    if (rle_raw_u > 0) {
        if (rle_uncomp_u == 0 or rle_comp_u == 0 or rle_uncomp_u > rle_bsz or rle_raw_u > rle_bsz) return false;
        planar_rle = allocator.alloc(u8, rle_bsz) catch return false;
        @memset(planar_rle, 0);
        const rle_tmp = allocator.alloc(u8, rle_uncomp_u) catch return false;
        defer allocator.free(rle_tmp);
        const zr = deflate.zlibDecompressInto(src[off_rle .. off_rle + rle_comp_u], rle_tmp) catch return false;
        if (zr != rle_uncomp_u) return false;
        if (!exrRleDecompress(rle_tmp, planar_rle[0..rle_raw_u])) return false;
    }

    // Compute row_offs[c * height + y] in dst
    const row_offs = allocator.alloc(usize, n_ch * height) catch return false;
    defer allocator.free(row_offs);
    var opos: usize = 0;
    for (0..height) |y| {
        for (chs, 0..) |ch, c| {
            row_offs[c * height + y] = opos;
            opos += width * exrPtBytes(ch.pixel_type);
        }
    }

    // Decode 3-channel CSC709 groups
    var ac_pos: usize = 0;
    var dc_pos: usize = 0;
    var rem_dc: usize = tot_dc_u;
    const ac_lim = @min(tot_ac_u, packed_ac_len);
    for (0..n_pfx) |p| {
        const c0 = pfx_slots[p].idx[0];
        const c1 = pfx_slots[p].idx[1];
        const c2 = pfx_slots[p].idx[2];
        if (c0 >= 0 and c1 >= 0 and c2 >= 0) {
            if (ch_scheme[@intCast(c0)] != 1 or ch_scheme[@intCast(c1)] != 1 or ch_scheme[@intCast(c2)] != 1) {
                return false;
            }
            if (!dwaLossyDctDecode(
                allocator,
                3,
                &pfx_slots[p].idx,
                chs,
                row_offs,
                packed_ac,
                ac_lim,
                &ac_pos,
                packed_dc,
                &dc_pos,
                &rem_dc,
                true,
                width,
                height,
                dst,
            )) return false;
            ch_proc[@intCast(c0)] = true;
            ch_proc[@intCast(c1)] = true;
            ch_proc[@intCast(c2)] = true;
        }
    }

    // Decode remaining individual channels
    var rle_pl: usize = 0;
    var unk_pos: usize = 0;
    for (chs, 0..) |ch, c| {
        const bps = exrPtBytes(ch.pixel_type);
        const unc_sz = pix_cnt * bps;
        const sch = ch_scheme[c];
        const cur_rle_pl = rle_pl;
        if (sch == 2) rle_pl += unc_sz;
        if (ch_proc[c]) continue;

        if (sch == 1) {
            const one = [3]i32{ @intCast(c), 0, 0 };
            const use_lin = ch.p_linear == 0;
            if (!dwaLossyDctDecode(
                allocator,
                1,
                &one,
                chs,
                row_offs,
                packed_ac,
                ac_lim,
                &ac_pos,
                packed_dc,
                &dc_pos,
                &rem_dc,
                use_lin,
                width,
                height,
                dst,
            )) return false;
        } else if (sch == 2) {
            if (cur_rle_pl + unc_sz > rle_bsz or cur_rle_pl + unc_sz > rle_raw_u) return false;
            var planes: [4]usize = @splat(0);
            for (0..bps) |b| planes[b] = cur_rle_pl + b * pix_cnt;
            for (0..height) |y| {
                var dp = row_offs[c * height + y];
                for (0..width) |_| {
                    for (0..bps) |b| {
                        dst[dp] = planar_rle[planes[b]];
                        dp += 1;
                        planes[b] += 1;
                    }
                }
            }
        } else {
            const scan_b = width * bps;
            for (0..height) |y| {
                if (unk_pos + scan_b > unk_uncomp_u) return false;
                const dp = row_offs[c * height + y];
                @memcpy(dst[dp .. dp + scan_b], planar_unk[unk_pos .. unk_pos + scan_b]);
                unk_pos += scan_b;
            }
        }
    }

    return true;
}

// ============================================================================
// Unified Block Decompressor
// ============================================================================

fn exrDecompressBlock(
    allocator: std.mem.Allocator,
    comp: i32,
    src: []const u8,
    dst: []u8,
    chs: []const ExrChannel,
    chunk_x0: i32,
    chunk_w: i32,
    chunk_y0: i32,
    chunk_h: i32,
) bool {
    if (dst.len == 0) return true;

    // OpenEXR stores raw uncompressed bytes whenever compression did not shrink the chunk
    // (applies to all non-DWA codecs; DWA always writes its 88-byte header).
    if (comp == EXR_COMP_NONE or (comp != EXR_COMP_DWAA and comp != EXR_COMP_DWAB and src.len == dst.len)) {
        if (src.len != dst.len) return false;
        @memcpy(dst, src);
        return true;
    }

    if (comp == EXR_COMP_RLE) {
        const tmp = allocator.alloc(u8, dst.len) catch return false;
        defer allocator.free(tmp);
        if (!exrRleDecompress(src, tmp)) return false;
        exrUnpredictAndReorder(tmp, dst);
        return true;
    }

    if (comp == EXR_COMP_ZIPS or comp == EXR_COMP_ZIP) {
        const tmp = allocator.alloc(u8, dst.len) catch return false;
        defer allocator.free(tmp);
        const z = deflate.zlibDecompressInto(src, tmp) catch return false;
        if (z != dst.len) return false;
        exrUnpredictAndReorder(tmp, dst);
        return true;
    }

    if (comp == EXR_COMP_PIZ) {
        return exrPizDecompress(allocator, src, dst, chs, chunk_x0, chunk_w, chunk_y0, chunk_h);
    }

    if (comp == EXR_COMP_PXR24) {
        return exrPxr24Decompress(allocator, src, dst, chs, chunk_x0, chunk_w, chunk_y0, chunk_h);
    }

    if (comp == EXR_COMP_B44 or comp == EXR_COMP_B44A) {
        return exrB44Decompress(allocator, src, dst, chs, chunk_x0, chunk_w, chunk_y0, chunk_h);
    }

    if (comp == EXR_COMP_DWAA or comp == EXR_COMP_DWAB) {
        return exrDwaDecompress(allocator, src, dst, chs, chunk_w, chunk_h);
    }

    return false;
}

// ============================================================================
// Header Parsing
// ============================================================================

fn exrParseOneHeader(data: []const u8, pos_p: *usize, hdr: *ExrHeader, store: bool) bool {
    var pos = pos_p.*;
    while (true) {
        if (pos >= data.len) return false;
        if (data[pos] == 0) {
            pos += 1;
            pos_p.* = pos;
            return true;
        }
        const nlen = exrStrnlenBounded(data[pos..]) orelse return false;
        if (nlen == 0 or nlen > 255) return false;
        const aname = data[pos .. pos + nlen];
        pos += nlen + 1;

        if (pos >= data.len) return false;
        const tlen = exrStrnlenBounded(data[pos..]) orelse return false;
        if (tlen == 0 or tlen > 255) return false;
        const atype = data[pos .. pos + tlen];
        pos += tlen + 1;

        if (pos + 4 > data.len) return false;
        const asize: usize = rdU32(data[pos .. pos + 4]);
        pos += 4;
        if (asize > data.len - pos) return false;
        const aval = data[pos .. pos + asize];
        pos += asize;

        if (!store) continue;

        if (std.mem.eql(u8, aname, "channels") and std.mem.eql(u8, atype, "chlist")) {
            var cp: usize = 0;
            hdr.n_channels = 0;
            while (cp < asize) {
                if (aval[cp] == 0) {
                    cp += 1;
                    break;
                }
                const clen = exrStrnlenBounded(aval[cp..]) orelse return false;
                if (clen == 0 or clen >= 256) return false;
                if (cp + clen + 1 + 16 > asize) return false;
                if (hdr.n_channels >= EXR_MAX_CHANNELS) return false;
                const ch = &hdr.channels[hdr.n_channels];
                hdr.n_channels += 1;
                @memcpy(ch.name[0..clen], aval[cp .. cp + clen]);
                ch.name[clen] = 0;
                ch.name_len = clen;
                cp += clen + 1;
                ch.pixel_type = rdI32(aval[cp .. cp + 4]);
                ch.p_linear = aval[cp + 4];
                ch.x_sampling = rdI32(aval[cp + 8 .. cp + 12]);
                ch.y_sampling = rdI32(aval[cp + 12 .. cp + 16]);
                cp += 16;
                if (ch.pixel_type < 0 or ch.pixel_type > 2) return false;
                if (ch.x_sampling <= 0 or ch.y_sampling <= 0) return false;
            }
        } else if (std.mem.eql(u8, aname, "compression") and asize == 1) {
            hdr.compression = aval[0];
            hdr.has_compression = true;
        } else if (std.mem.eql(u8, aname, "dataWindow") and std.mem.eql(u8, atype, "box2i") and asize == 16) {
            hdr.dw_min_x = rdI32(aval[0..4]);
            hdr.dw_min_y = rdI32(aval[4..8]);
            hdr.dw_max_x = rdI32(aval[8..12]);
            hdr.dw_max_y = rdI32(aval[12..16]);
            hdr.has_dw = true;
        } else if (std.mem.eql(u8, aname, "displayWindow") and std.mem.eql(u8, atype, "box2i") and asize == 16) {
            hdr.disp_min_x = rdI32(aval[0..4]);
            hdr.disp_min_y = rdI32(aval[4..8]);
            hdr.disp_max_x = rdI32(aval[8..12]);
            hdr.disp_max_y = rdI32(aval[12..16]);
            hdr.has_disp = true;
        } else if (std.mem.eql(u8, aname, "tiles") and std.mem.eql(u8, atype, "tiledesc") and asize == 9) {
            hdr.tile_x = @bitCast(rdU32(aval[0..4]));
            hdr.tile_y = @bitCast(rdU32(aval[4..8]));
            hdr.tile_level_mode = aval[8] & 0x0F;
            hdr.tile_round_mode = (aval[8] >> 4) & 0x0F;
            hdr.has_tiles = true;
        } else if (std.mem.eql(u8, aname, "type") and std.mem.eql(u8, atype, "string")) {
            if (std.mem.eql(u8, aval, "tiledimage")) {
                if (!hdr.is_tiled and !hdr.is_multipart) return false;
                hdr.is_tiled = true;
            } else if (std.mem.eql(u8, aval, "scanlineimage")) {
                if (hdr.is_tiled and !hdr.is_multipart) return false;
                hdr.is_tiled = false;
            } else if (std.mem.eql(u8, aval, "deepscanline") or std.mem.eql(u8, aval, "deeptile")) {
                return false;
            }
        } else if (std.mem.eql(u8, aname, "chunkCount") and std.mem.eql(u8, atype, "int") and asize == 4) {
            hdr.chunk_count = rdI32(aval[0..4]);
            hdr.has_chunk_count = true;
        } else if (std.mem.eql(u8, aname, "chromaticities") and asize == 32) {
            for (0..8) |idx| hdr.chroma[idx] = rdF32(aval[idx * 4 ..][0..4]);
            hdr.has_chromaticities = true;
        } else if (std.mem.eql(u8, aname, "renderTimeSeconds") and std.mem.eql(u8, atype, "float") and asize == 4) {
            hdr.render_time_sec = rdF32(aval[0..4]);
        } else if (std.mem.eql(u8, aname, "samplesPerPixel") and std.mem.eql(u8, atype, "int") and asize == 4) {
            hdr.spp = rdI32(aval[0..4]);
        } else if (std.mem.eql(u8, atype, "m44f") and asize == 64) {
            if (std.mem.eql(u8, aname, "worldToCamera")) {
                hdr.camera_metadata.world_to_camera = readM44f(aval);
            } else if (std.mem.eql(u8, aname, "worldToNDC")) {
                hdr.camera_metadata.world_to_ndc = readM44f(aval);
            }
        }
    }
}

fn exrCalcTileChunks(hdr: *const ExrHeader, w: i32, h: i32) i32 {
    if (hdr.tile_x <= 0 or hdr.tile_y <= 0) return 0;
    const tx64: i64 = hdr.tile_x;
    const ty64: i64 = hdr.tile_y;
    if (hdr.tile_level_mode == 0) { // ONE_LEVEL
        const nx = @divTrunc(@as(i64, w) + tx64 - 1, tx64);
        const ny = @divTrunc(@as(i64, h) + ty64 - 1, ty64);
        const tot = nx * ny;
        return if (tot > 0 and tot < (@as(i64, 1) << 24)) @intCast(tot) else 0;
    }
    if (hdr.tile_level_mode == 1) { // MIPMAP
        var d = @max(w, h);
        var nl: i32 = 1;
        while (d > 1) {
            d = if (hdr.tile_round_mode != 0) ((d + 1) >> 1) else (d >> 1);
            nl += 1;
        }
        var tot: i64 = 0;
        var lw = w;
        var lh = h;
        var l: i32 = 0;
        while (l < nl) : (l += 1) {
            tot += @divTrunc(@as(i64, lw) + tx64 - 1, tx64) * @divTrunc(@as(i64, lh) + ty64 - 1, ty64);
            if (lw > 1) lw = if (hdr.tile_round_mode != 0) ((lw + 1) >> 1) else (lw >> 1);
            if (lh > 1) lh = if (hdr.tile_round_mode != 0) ((lh + 1) >> 1) else (lh >> 1);
        }
        return if (tot > 0 and tot < (@as(i64, 1) << 24)) @intCast(tot) else 0;
    }
    if (hdr.tile_level_mode == 2) { // RIPMAP
        var n_lx: i32 = 1;
        var n_ly: i32 = 1;
        var d = w;
        while (d > 1) {
            d = if (hdr.tile_round_mode != 0) ((d + 1) >> 1) else (d >> 1);
            n_lx += 1;
        }
        d = h;
        while (d > 1) {
            d = if (hdr.tile_round_mode != 0) ((d + 1) >> 1) else (d >> 1);
            n_ly += 1;
        }
        var tot: i64 = 0;
        var lh = h;
        var ly: i32 = 0;
        while (ly < n_ly) : (ly += 1) {
            var lw = w;
            var lx: i32 = 0;
            while (lx < n_lx) : (lx += 1) {
                tot += @divTrunc(@as(i64, lw) + tx64 - 1, tx64) * @divTrunc(@as(i64, lh) + ty64 - 1, ty64);
                if (lw > 1) lw = if (hdr.tile_round_mode != 0) ((lw + 1) >> 1) else (lw >> 1);
            }
            if (lh > 1) lh = if (hdr.tile_round_mode != 0) ((lh + 1) >> 1) else (lh >> 1);
        }
        return if (tot > 0 and tot < (@as(i64, 1) << 24)) @intCast(tot) else 0;
    }
    return 0;
}

// ============================================================================
// Y/RY/BY -> RGB Reconstruction (exact OpenEXR 14-tap chroma filter + YCAtoRGBA)
// ============================================================================

fn exrUpsampleChromaPlane(
    allocator: std.mem.Allocator,
    sub: []const f32,
    sw: i32,
    sh: i32,
    full_w: i32,
    full_h: i32,
    sx: i32,
    sy: i32,
    min_x: i32,
    min_y: i32,
    full_out: []f32,
) !void {
    const fw: usize = @intCast(full_w);
    const fh: usize = @intCast(full_h);
    if (sx == 1 and sy == 1) {
        @memcpy(full_out[0 .. fw * fh], sub[0 .. fw * fh]);
        return;
    }
    const swu: usize = @intCast(sw);
    const shu: usize = @intCast(sh);
    const h_buf = try allocator.alloc(f32, shu * fw);
    defer allocator.free(h_buf);

    const w7 = [7]f32{
        0.627123, -0.186077, 0.087929, -0.043159, 0.019597, -0.007540, 0.002128,
    };

    for (0..shu) |ry| {
        const srow = sub[ry * swu .. (ry + 1) * swu];
        const drow = h_buf[ry * fw .. (ry + 1) * fw];
        var x: i32 = 0;
        while (x < full_w) : (x += 1) {
            const abs_x = min_x + x;
            const xu: usize = @intCast(x);
            if (sx == 2) {
                const first_x = if ((min_x & 1) != 0) (min_x + 1) else min_x;
                if ((abs_x & 1) == 0) {
                    const ix: usize = @intCast(i32Clamp((abs_x - first_x) >> 1, 0, sw - 1));
                    drow[xu] = srow[ix];
                } else {
                    const i_lo = (abs_x - 1 - first_x) >> 1;
                    var acc: f32 = 0.0;
                    for (0..7) |k| {
                        const ki: i32 = @intCast(k);
                        const il: usize = @intCast(i32Clamp(i_lo - ki, 0, sw - 1));
                        const ir: usize = @intCast(i32Clamp(i_lo + 1 + ki, 0, sw - 1));
                        acc += (srow[il] + srow[ir]) * w7[k];
                    }
                    drow[xu] = acc;
                }
            } else {
                const ix: usize = @intCast(i32Clamp(@divTrunc(x, sx), 0, sw - 1));
                drow[xu] = srow[ix];
            }
        }
    }

    const first_y = if (sy == 2 and (min_y & 1) != 0) (min_y + 1) else min_y;
    var y: i32 = 0;
    while (y < full_h) : (y += 1) {
        const abs_y = min_y + y;
        const yu: usize = @intCast(y);
        const drow = full_out[yu * fw .. (yu + 1) * fw];
        if (sy == 1) {
            @memcpy(drow, h_buf[yu * fw .. (yu + 1) * fw]);
        } else if (sy == 2) {
            if ((abs_y & 1) == 0) {
                const iy: usize = @intCast(i32Clamp((abs_y - first_y) >> 1, 0, sh - 1));
                @memcpy(drow, h_buf[iy * fw .. (iy + 1) * fw]);
            } else {
                const i_lo = (abs_y - 1 - first_y) >> 1;
                for (0..fw) |x| {
                    var acc: f32 = 0.0;
                    for (0..7) |k| {
                        const ki: i32 = @intCast(k);
                        const il: usize = @intCast(i32Clamp(i_lo - ki, 0, sh - 1));
                        const ir: usize = @intCast(i32Clamp(i_lo + 1 + ki, 0, sh - 1));
                        acc += (h_buf[il * fw + x] + h_buf[ir * fw + x]) * w7[k];
                    }
                    drow[x] = acc;
                }
            }
        } else {
            const iy: usize = @intCast(i32Clamp(@divTrunc(y, sy), 0, sh - 1));
            @memcpy(drow, h_buf[iy * fw .. (iy + 1) * fw]);
        }
    }
}

// ============================================================================
// Parallel Chunk Decode Context
// ============================================================================

const ExrDecodeScratch = struct {
    block_buf: []u8 = &.{},
};

const ExrDecodeCtx = struct {
    allocator: std.mem.Allocator,
    data: []const u8,
    hdr: *const ExrHeader,
    offsets: []const u64,
    width: i32,
    height: i32,
    lines_per_block: i32,
    ch_planes: [EXR_MAX_CHANNELS][]f32 = @splat(&.{}),
    ch_sw: [EXR_MAX_CHANNELS]i32 = @splat(0),
    ch_sh: [EXR_MAX_CHANNELS]i32 = @splat(0),
    scratches: []ExrDecodeScratch = &.{},
    had_error: std.atomic.Value(u32) = .init(0),
};

fn exrStoreBlockPixels(ctx: *const ExrDecodeCtx, raw: []const u8, x0: i32, bw: i32, y0: i32, bh: i32) void {
    const hdr = ctx.hdr;
    var roff: usize = 0;
    var ly: i32 = 0;
    while (ly < bh) : (ly += 1) {
        const abs_y = y0 + ly;
        for (hdr.channels[0..hdr.n_channels], 0..) |ch, c| {
            if (!exrCoordSampled(abs_y, ch.y_sampling)) continue;
            const nx = exrNumSamples(ch.x_sampling, x0, x0 + bw - 1);
            if (nx == 0) continue;
            const nxu: usize = @intCast(nx);

            const dst_y = exrNumSamples(ch.y_sampling, hdr.dw_min_y, abs_y) - 1;
            const dst_x0 = exrNumSamples(ch.x_sampling, hdr.dw_min_x, x0 - 1);
            if (dst_y < 0 or dst_y >= ctx.ch_sh[c] or dst_x0 < 0 or dst_x0 + nx > ctx.ch_sw[c]) {
                roff += nxu * exrPtBytes(ch.pixel_type);
                continue;
            }

            const base = @as(usize, @intCast(dst_y)) * @as(usize, @intCast(ctx.ch_sw[c])) + @as(usize, @intCast(dst_x0));
            const dp = ctx.ch_planes[c][base .. base + nxu];
            if (ch.pixel_type == EXR_PT_HALF) {
                for (0..nxu) |x| {
                    dp[x] = stypes.halfToF32(rdU16(raw[roff + x * 2 ..][0..2]));
                }
                roff += nxu * 2;
            } else if (ch.pixel_type == EXR_PT_FLOAT) {
                for (0..nxu) |x| {
                    dp[x] = rdF32(raw[roff + x * 4 ..][0..4]);
                }
                roff += nxu * 4;
            } else { // UINT
                for (0..nxu) |x| {
                    dp[x] = @floatFromInt(rdU32(raw[roff + x * 4 ..][0..4]));
                }
                roff += nxu * 4;
            }
        }
    }
}

fn exrDecodeChunkRange(ctx: *ExrDecodeCtx, start: usize, end: usize) void {
    const hdr = ctx.hdr;
    const data = ctx.data;
    const chs = hdr.channels[0..hdr.n_channels];

    const slot = @min(thread.currentWorkerIndex(), ctx.scratches.len - 1);
    const scratch = &ctx.scratches[slot];

    for (start..end) |ci| {
        if (ctx.had_error.load(.monotonic) != 0) break;

        const off = ctx.offsets[ci];
        if (off >= data.len) {
            ctx.had_error.store(1, .monotonic);
            break;
        }
        var pos: usize = @intCast(off);

        if (hdr.is_multipart) {
            if (pos + 4 > data.len) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            const part = rdI32(data[pos .. pos + 4]);
            pos += 4;
            if (part != 0) continue;
        }

        var x0: i32 = 0;
        var y0: i32 = 0;
        var bw: i32 = 0;
        var bh: i32 = 0;
        var packed_sz_u: usize = 0;

        if (hdr.is_tiled) {
            if (pos + 20 > data.len) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            const tx = rdI32(data[pos .. pos + 4]);
            const ty = rdI32(data[pos + 4 .. pos + 8]);
            const lx = rdI32(data[pos + 8 .. pos + 12]);
            const ly = rdI32(data[pos + 12 .. pos + 16]);
            const packed_sz = rdI32(data[pos + 16 .. pos + 20]);
            pos += 20;
            if (packed_sz < 0 or @as(usize, @intCast(packed_sz)) > data.len - pos) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            if (lx != 0 or ly != 0) continue; // Only level 0
            const rx0 = @as(i64, tx) * @as(i64, hdr.tile_x);
            const ry0 = @as(i64, ty) * @as(i64, hdr.tile_y);
            if (tx < 0 or ty < 0 or rx0 >= ctx.width or ry0 >= ctx.height) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            bw = @intCast(if (rx0 + hdr.tile_x <= ctx.width) hdr.tile_x else (ctx.width - rx0));
            bh = @intCast(if (ry0 + hdr.tile_y <= ctx.height) hdr.tile_y else (ctx.height - ry0));
            x0 = hdr.dw_min_x + @as(i32, @intCast(rx0));
            y0 = hdr.dw_min_y + @as(i32, @intCast(ry0));
            packed_sz_u = @intCast(packed_sz);
        } else {
            if (pos + 8 > data.len) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            const y_coord = rdI32(data[pos .. pos + 4]);
            const packed_sz = rdI32(data[pos + 4 .. pos + 8]);
            pos += 8;
            if (packed_sz < 0 or @as(usize, @intCast(packed_sz)) > data.len - pos) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            if (y_coord < hdr.dw_min_y or y_coord > hdr.dw_max_y) {
                ctx.had_error.store(1, .monotonic);
                break;
            }
            x0 = hdr.dw_min_x;
            y0 = y_coord;
            bw = ctx.width;
            const rem_h = hdr.dw_max_y - y_coord + 1;
            bh = @min(rem_h, ctx.lines_per_block);
            packed_sz_u = @intCast(packed_sz);
        }

        var raw_sz: usize = 0;
        var lyi: i32 = 0;
        while (lyi < bh) : (lyi += 1) {
            for (chs) |ch| {
                if (!exrCoordSampled(y0 + lyi, ch.y_sampling)) continue;
                const nx = exrNumSamples(ch.x_sampling, x0, x0 + bw - 1);
                raw_sz += @as(usize, @intCast(nx)) * exrPtBytes(ch.pixel_type);
            }
        }
        if (raw_sz > scratch.block_buf.len) {
            if (scratch.block_buf.len > 0) ctx.allocator.free(scratch.block_buf);
            scratch.block_buf = ctx.allocator.alloc(u8, raw_sz) catch {
                scratch.block_buf = &.{};
                ctx.had_error.store(1, .monotonic);
                break;
            };
        }
        if (!exrDecompressBlock(
            ctx.allocator,
            hdr.compression,
            data[pos .. pos + packed_sz_u],
            scratch.block_buf[0..raw_sz],
            chs,
            x0,
            bw,
            y0,
            bh,
        )) {
            ctx.had_error.store(1, .monotonic);
            break;
        }
        exrStoreBlockPixels(ctx, scratch.block_buf[0..raw_sz], x0, bw, y0, bh);
    }
}

fn exrFindChannel(hdr: *const ExrHeader, name: []const u8) ?usize {
    for (hdr.channels[0..hdr.n_channels], 0..) |ch, idx| {
        if (std.mem.eql(u8, ch.nameSlice(), name)) return idx;
    }
    return null;
}

// ============================================================================
// Public OpenEXR Reader: readMem
// ============================================================================

pub fn readMem(allocator: std.mem.Allocator, data: []const u8) !ctypes.Image {
    if (data.len < 16) return error.InvalidExr;
    if (rdU32(data[0..4]) != 0x01312F76) return error.InvalidExr;
    const ver_flags = rdU32(data[4..8]);
    if ((ver_flags & 0xFF) != 2) return error.UnsupportedExr;
    if ((ver_flags & 0x800) != 0) return error.UnsupportedExr; // Deep data unsupported

    var hdr = ExrHeader{
        .is_tiled = (ver_flags & 0x200) != 0,
        .is_multipart = (ver_flags & 0x1000) != 0,
    };

    var pos: usize = 8;
    if (!exrParseOneHeader(data, &pos, &hdr, true)) return error.InvalidExr;

    if (hdr.is_multipart) {
        while (true) {
            if (pos >= data.len) return error.InvalidExr;
            if (data[pos] == 0) {
                pos += 1;
                break;
            }
            if (!exrParseOneHeader(data, &pos, &hdr, false)) return error.InvalidExr;
        }
    }

    if (!hdr.has_dw or !hdr.has_compression or hdr.n_channels == 0) return error.InvalidExr;
    if (hdr.dw_max_x < hdr.dw_min_x or hdr.dw_max_y < hdr.dw_min_y) return error.InvalidExr;
    const w64 = @as(i64, hdr.dw_max_x) - @as(i64, hdr.dw_min_x) + 1;
    const h64 = @as(i64, hdr.dw_max_y) - @as(i64, hdr.dw_min_y) + 1;
    if (w64 <= 0 or h64 <= 0 or w64 > (1 << 20) or h64 > (1 << 20)) return error.InvalidExr;
    const width: i32 = @intCast(w64);
    const height: i32 = @intCast(h64);
    const npix: usize = @as(usize, @intCast(width)) * @as(usize, @intCast(height));
    if (npix > (@as(usize, 1) << 28)) return error.InvalidExr;

    const lpb = exrLinesPerBlock(hdr.compression);
    if (lpb <= 0) return error.UnsupportedExr;

    var n_chunks_i: i32 = 0;
    if (hdr.is_tiled) {
        if (!hdr.has_tiles or hdr.tile_x <= 0 or hdr.tile_y <= 0) return error.InvalidExr;
        n_chunks_i = if (hdr.has_chunk_count) hdr.chunk_count else exrCalcTileChunks(&hdr, width, height);
    } else {
        const scan_chunks = @divTrunc(height + lpb - 1, lpb);
        n_chunks_i = if (hdr.has_chunk_count) hdr.chunk_count else scan_chunks;
    }
    if (n_chunks_i <= 0) return error.InvalidExr;
    const n_chunks: usize = @intCast(n_chunks_i);
    if (@as(u64, n_chunks) * 8 > data.len - pos) return error.InvalidExr;

    const offsets = try allocator.alloc(u64, n_chunks);
    defer allocator.free(offsets);
    for (0..n_chunks) |idx| {
        offsets[idx] = rdU64(data[pos + idx * 8 ..][0..8]);
    }

    var ctx = ExrDecodeCtx{
        .allocator = allocator,
        .data = data,
        .hdr = &hdr,
        .offsets = offsets,
        .width = width,
        .height = height,
        .lines_per_block = lpb,
    };
    defer for (0..hdr.n_channels) |c| {
        if (ctx.ch_planes[c].len > 0) allocator.free(ctx.ch_planes[c]);
    };

    for (0..hdr.n_channels) |c| {
        ctx.ch_sw[c] = exrNumSamples(hdr.channels[c].x_sampling, hdr.dw_min_x, hdr.dw_max_x);
        ctx.ch_sh[c] = exrNumSamples(hdr.channels[c].y_sampling, hdr.dw_min_y, hdr.dw_max_y);
        const cnt = @as(usize, @intCast(ctx.ch_sw[c])) * @as(usize, @intCast(ctx.ch_sh[c]));
        const plane = try allocator.alloc(f32, if (cnt > 0) cnt else 1);
        @memset(plane, 0.0);
        ctx.ch_planes[c] = plane;
    }

    const use_par = thread.getNumThreads() > 1 and n_chunks >= 8;
    const n_slots: usize = if (use_par) thread.maxWorkerSlots() else 1;
    const scratches = try allocator.alloc(ExrDecodeScratch, n_slots);
    @memset(scratches, ExrDecodeScratch{});
    defer {
        for (scratches) |sc| {
            if (sc.block_buf.len > 0) allocator.free(sc.block_buf);
        }
        allocator.free(scratches);
    }
    ctx.scratches = scratches;

    if (use_par) {
        thread.parallelFor(n_chunks, 1, &ctx, exrDecodeChunkRange);
    } else {
        exrDecodeChunkRange(&ctx, 0, n_chunks);
    }

    if (ctx.had_error.load(.acquire) != 0) return error.DecompressFailed;

    // Determine output channel mapping & pixel format
    const idx_r = exrFindChannel(&hdr, "R");
    const idx_g = exrFindChannel(&hdr, "G");
    const idx_b = exrFindChannel(&hdr, "B");
    const idx_a = exrFindChannel(&hdr, "A");
    const idx_y = exrFindChannel(&hdr, "Y");
    const idx_ry = exrFindChannel(&hdr, "RY");
    const idx_by = exrFindChannel(&hdr, "BY");

    var all_half = true;
    for (hdr.channels[0..hdr.n_channels]) |ch| {
        if (ch.pixel_type != EXR_PT_HALF) all_half = false;
    }

    var out_ch: usize = 0;
    var has_alpha = false;
    var pixels: []f32 = &.{};
    errdefer if (pixels.len > 0) allocator.free(pixels);

    if (idx_r != null and idx_g != null and idx_b != null) {
        var order: [EXR_MAX_CHANNELS]usize = @splat(0);
        order[0] = idx_r.?;
        order[1] = idx_g.?;
        order[2] = idx_b.?;
        out_ch = 3;
        if (idx_a) |ia| {
            order[out_ch] = ia;
            out_ch += 1;
            has_alpha = true;
        }
        for (0..hdr.n_channels) |c| {
            if (c != idx_r.? and c != idx_g.? and c != idx_b.? and (idx_a == null or c != idx_a.?)) {
                order[out_ch] = c;
                out_ch += 1;
            }
        }

        pixels = try allocator.alloc(f32, npix * out_ch);

        var full_ch: [EXR_MAX_CHANNELS][]f32 = @splat(&.{});
        var full_owned: [EXR_MAX_CHANNELS]bool = @splat(false);
        defer for (0..out_ch) |k| {
            if (full_owned[k]) allocator.free(full_ch[k]);
        };

        for (0..out_ch) |k| {
            const c = order[k];
            if (hdr.channels[c].x_sampling == 1 and hdr.channels[c].y_sampling == 1) {
                full_ch[k] = ctx.ch_planes[c];
            } else {
                const up = try allocator.alloc(f32, npix);
                full_ch[k] = up;
                full_owned[k] = true;
                try exrUpsampleChromaPlane(
                    allocator,
                    ctx.ch_planes[c],
                    ctx.ch_sw[c],
                    ctx.ch_sh[c],
                    width,
                    height,
                    hdr.channels[c].x_sampling,
                    hdr.channels[c].y_sampling,
                    hdr.dw_min_x,
                    hdr.dw_min_y,
                    up,
                );
            }
        }

        for (0..npix) |idx| {
            const dp = pixels[idx * out_ch ..][0..out_ch];
            for (0..out_ch) |k| {
                dp[k] = full_ch[k][idx];
            }
        }
    } else if (idx_y != null and idx_ry != null and idx_by != null) {
        has_alpha = idx_a != null;
        out_ch = if (has_alpha) 4 else 3;
        pixels = try allocator.alloc(f32, npix * out_ch);
        const full_ry = try allocator.alloc(f32, npix);
        defer allocator.free(full_ry);
        const full_by = try allocator.alloc(f32, npix);
        defer allocator.free(full_by);

        try exrUpsampleChromaPlane(
            allocator,
            ctx.ch_planes[idx_ry.?],
            ctx.ch_sw[idx_ry.?],
            ctx.ch_sh[idx_ry.?],
            width,
            height,
            hdr.channels[idx_ry.?].x_sampling,
            hdr.channels[idx_ry.?].y_sampling,
            hdr.dw_min_x,
            hdr.dw_min_y,
            full_ry,
        );
        try exrUpsampleChromaPlane(
            allocator,
            ctx.ch_planes[idx_by.?],
            ctx.ch_sw[idx_by.?],
            ctx.ch_sh[idx_by.?],
            width,
            height,
            hdr.channels[idx_by.?].x_sampling,
            hdr.channels[idx_by.?].y_sampling,
            hdr.dw_min_x,
            hdr.dw_min_y,
            full_by,
        );

        const yw = exrComputeYw(&hdr);
        const y_p = ctx.ch_planes[idx_y.?];
        const a_p = if (idx_a) |ia| ctx.ch_planes[ia] else &[_]f32{};
        for (0..npix) |idx| {
            const Y = y_p[idx];
            const ry = full_ry[idx];
            const by = full_by[idx];
            var r: f32 = undefined;
            var g: f32 = undefined;
            var b: f32 = undefined;
            if (ry == 0.0 and by == 0.0) {
                r = Y;
                g = Y;
                b = Y;
            } else {
                r = (ry + 1.0) * Y;
                b = (by + 1.0) * Y;
                g = (Y - r * yw[0] - b * yw[2]) / yw[1];
            }
            const dp = pixels[idx * out_ch ..];
            dp[0] = r;
            dp[1] = g;
            dp[2] = b;
            if (has_alpha) dp[3] = a_p[idx];
        }
    } else {
        out_ch = hdr.n_channels;
        has_alpha = idx_a != null;
        pixels = try allocator.alloc(f32, npix * out_ch);
        for (0..npix) |idx| {
            const dp = pixels[idx * out_ch ..][0..out_ch];
            for (0..out_ch) |c| {
                dp[c] = ctx.ch_planes[c][idx];
            }
        }
    }

    return ctypes.Image{
        .width = width,
        .height = height,
        .n_channels = @intCast(out_ch),
        .fmt = if (all_half) .half else .float,
        .colorspace = if (hdr.has_chromaticities) exrDetectColorSpace(&hdr.chroma) else .srgb,
        .has_alpha = has_alpha,
        .alpha_linear = has_alpha,
        .pixels_f32 = pixels,
        .pixels_u8 = null,
        .data_x0 = hdr.dw_min_x,
        .data_y0 = hdr.dw_min_y,
        .data_x1 = hdr.dw_max_x + 1,
        .data_y1 = hdr.dw_max_y + 1,
        .full_w = if (hdr.has_disp) (hdr.disp_max_x - hdr.disp_min_x + 1) else width,
        .full_h = if (hdr.has_disp) (hdr.disp_max_y - hdr.disp_min_y + 1) else height,
        .render_time_sec = hdr.render_time_sec,
        .spp = hdr.spp,
        .camera_metadata = hdr.camera_metadata,
    };
}

// ============================================================================
// Public OpenEXR Writer: writeFile / writeFileChromaticities / writeMemChromaticities
// ============================================================================

fn ebPushBytes(list: *std.ArrayList(u8), allocator: std.mem.Allocator, bytes: []const u8) !void {
    try list.appendSlice(allocator, bytes);
}

fn ebPushU32(list: *std.ArrayList(u8), allocator: std.mem.Allocator, v: u32) !void {
    var buf: [4]u8 = undefined;
    wrU32(&buf, v);
    try list.appendSlice(allocator, &buf);
}

fn ebPushI32(list: *std.ArrayList(u8), allocator: std.mem.Allocator, v: i32) !void {
    var buf: [4]u8 = undefined;
    wrI32(&buf, v);
    try list.appendSlice(allocator, &buf);
}

fn readM44f(bytes: []const u8) [16]f32 {
    var values: [16]f32 = undefined;
    for (&values, 0..) |*v, i| v.* = rdF32(bytes[i * 4 ..]);
    return values;
}

fn appendM44f(list: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8, values: *const [16]f32) !void {
    var bytes: [64]u8 = undefined;
    for (values, 0..) |value, i| wrF32(bytes[i * 4 ..][0..4], value);
    try ebPushAttr(list, allocator, name, "m44f", &bytes);
}

pub fn appendCameraMetadata(list: *std.ArrayList(u8), allocator: std.mem.Allocator, camera: *const ctypes.CameraMetadata) !void {
    if (camera.world_to_camera) |*view| try appendM44f(list, allocator, "worldToCamera", view);
    if (camera.world_to_ndc) |*projection| try appendM44f(list, allocator, "worldToNDC", projection);
}

fn ebPushAttr(list: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8, atype: []const u8, val: []const u8) !void {
    try list.appendSlice(allocator, name);
    try list.append(allocator, 0);
    try list.appendSlice(allocator, atype);
    try list.append(allocator, 0);
    try ebPushU32(list, allocator, @intCast(val.len));
    if (val.len > 0) try list.appendSlice(allocator, val);
}

const ExrEncodedChunk = struct {
    y_coord: i32 = 0,
    payload: []u8 = &.{},
};

const ExrEncodeScratch = struct {
    raw_blk: []u8 = &.{},
    tmp_blk: []u8 = &.{},
};

const ExrEncodeCtx = struct {
    allocator: std.mem.Allocator,
    img: *const ctypes.Image,
    w: usize,
    h: usize,
    nc: usize,
    ch_src: [4]usize,
    write_half: bool,
    bps: usize,
    dw_y0: i32,
    chunks: []ExrEncodedChunk,
    scratches: []ExrEncodeScratch = &.{},
    had_error: std.atomic.Value(u32) = .init(0),
};

const EXR_WRITE_LPB: usize = 16;

fn exrEncodeChunkRange(ctx: *ExrEncodeCtx, start: usize, end: usize) void {
    const img = ctx.img;
    const w = ctx.w;
    const h = ctx.h;
    const nc = ctx.nc;
    const bps = ctx.bps;
    const max_raw = EXR_WRITE_LPB * w * nc * bps;

    const slot = @min(thread.currentWorkerIndex(), ctx.scratches.len - 1);
    const scratch = &ctx.scratches[slot];
    if (scratch.raw_blk.len < max_raw) {
        if (scratch.raw_blk.len > 0) ctx.allocator.free(scratch.raw_blk);
        scratch.raw_blk = ctx.allocator.alloc(u8, max_raw) catch {
            scratch.raw_blk = &.{};
            ctx.had_error.store(1, .monotonic);
            return;
        };
    }
    if (scratch.tmp_blk.len < max_raw) {
        if (scratch.tmp_blk.len > 0) ctx.allocator.free(scratch.tmp_blk);
        scratch.tmp_blk = ctx.allocator.alloc(u8, max_raw) catch {
            scratch.tmp_blk = &.{};
            ctx.had_error.store(1, .monotonic);
            return;
        };
    }
    const raw_blk = scratch.raw_blk;
    const tmp_blk = scratch.tmp_blk;

    for (start..end) |ci| {
        if (ctx.had_error.load(.monotonic) != 0) break;
        const y0 = ci * EXR_WRITE_LPB;
        const bh = if (y0 + EXR_WRITE_LPB <= h) EXR_WRITE_LPB else (h - y0);
        const raw_sz = bh * w * nc * bps;

        var rpos: usize = 0;
        for (0..bh) |ly| {
            const y = y0 + ly;
            for (0..nc) |c| {
                const sc = ctx.ch_src[c];
                if (img.pixels_f32) |pf| {
                    const srow = pf[y * w * nc .. (y + 1) * w * nc];
                    if (ctx.write_half) {
                        for (0..w) |x| {
                            wrU16(raw_blk[rpos .. rpos + 2], stypes.f32ToHalf(srow[x * nc + sc]));
                            rpos += 2;
                        }
                    } else {
                        for (0..w) |x| {
                            wrF32(raw_blk[rpos .. rpos + 4], srow[x * nc + sc]);
                            rpos += 4;
                        }
                    }
                } else {
                    const pu = img.pixels_u8.?;
                    const srow = pu[y * w * nc .. (y + 1) * w * nc];
                    const is_alpha_ch = img.alpha_linear and img.has_alpha and (sc == nc - 1);
                    const u8_enc: ctypes.ImgEncoding = if (is_alpha_ch)
                        .linear
                    else if (img.u8_encoding == .auto)
                        .srgb
                    else
                        img.u8_encoding;
                    const u8_gam: f32 = if (img.u8_gamma > 0.0) img.u8_gamma else 2.2;
                    for (0..w) |x| {
                        var fv = @as(f32, @floatFromInt(srow[x * nc + sc])) * (1.0 / 255.0);
                        if (u8_enc == .srgb) {
                            fv = if (fv <= 0.04045)
                                fv * (1.0 / 12.92)
                            else
                                math.powf((fv + 0.055) * (1.0 / 1.055), 2.4);
                        } else if (u8_enc == .gamma) {
                            fv = if (fv > 0.0) math.powf(fv, u8_gam) else 0.0;
                        }
                        if (ctx.write_half) {
                            wrU16(raw_blk[rpos .. rpos + 2], stypes.f32ToHalf(fv));
                            rpos += 2;
                        } else {
                            wrF32(raw_blk[rpos .. rpos + 4], fv);
                            rpos += 4;
                        }
                    }
                }
            }
        }

        exrDeinterleaveAndPredict(raw_blk[0..raw_sz], tmp_blk[0..raw_sz]);
        const zbuf_opt: ?[]u8 = deflate.zlibCompress(ctx.allocator, tmp_blk[0..raw_sz], 6) catch null;

        var payload: []u8 = undefined;
        if (zbuf_opt) |zbuf| {
            if (zbuf.len < raw_sz) {
                payload = zbuf;
            } else {
                ctx.allocator.free(zbuf);
                payload = ctx.allocator.dupe(u8, raw_blk[0..raw_sz]) catch {
                    ctx.had_error.store(1, .monotonic);
                    break;
                };
            }
        } else {
            payload = ctx.allocator.dupe(u8, raw_blk[0..raw_sz]) catch {
                ctx.had_error.store(1, .monotonic);
                break;
            };
        }

        ctx.chunks[ci] = .{
            .y_coord = ctx.dw_y0 + @as(i32, @intCast(y0)),
            .payload = payload,
        };
    }
}

pub fn writeMemChromaticities(
    allocator: std.mem.Allocator,
    img: *const ctypes.Image,
    write_half: bool,
    xy: ?*const [8]f32,
) ![]u8 {
    if (img.width <= 0 or img.height <= 0 or img.n_channels <= 0 or img.n_channels > 4) {
        return error.InvalidExr;
    }
    if (img.pixels_f32 == null and img.pixels_u8 == null) return error.InvalidExr;

    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const nc: usize = @intCast(img.n_channels);

    var ch_names: [4][]const u8 = undefined;
    var ch_src: [4]usize = @splat(0);
    if (nc == 1) {
        ch_names[0] = "Y";
        ch_src[0] = 0;
    } else if (nc == 2) {
        ch_names[0] = "A";
        ch_src[0] = 1;
        ch_names[1] = "Y";
        ch_src[1] = 0;
    } else if (nc == 3) {
        ch_names[0] = "B";
        ch_src[0] = 2;
        ch_names[1] = "G";
        ch_src[1] = 1;
        ch_names[2] = "R";
        ch_src[2] = 0;
    } else {
        ch_names[0] = "A";
        ch_src[0] = 3;
        ch_names[1] = "B";
        ch_src[1] = 2;
        ch_names[2] = "G";
        ch_src[2] = 1;
        ch_names[3] = "R";
        ch_src[3] = 0;
    }

    const pt: i32 = if (write_half) EXR_PT_HALF else EXR_PT_FLOAT;
    const bps: usize = if (write_half) 2 else 4;

    var ob: std.ArrayList(u8) = .empty;
    errdefer ob.deinit(allocator);
    try ob.ensureTotalCapacity(allocator, 4096);

    // Magic + Version 2 (scanline)
    try ebPushU32(&ob, allocator, 0x01312F76);
    try ebPushU32(&ob, allocator, 2);

    // channels (chlist)
    {
        var chlist: std.ArrayList(u8) = .empty;
        defer chlist.deinit(allocator);
        for (0..nc) |c| {
            try chlist.appendSlice(allocator, ch_names[c]);
            try chlist.append(allocator, 0);
            try ebPushI32(&chlist, allocator, pt);
            try chlist.appendSlice(allocator, &[_]u8{ 0, 0, 0, 0 });
            try ebPushI32(&chlist, allocator, 1); // xSampling
            try ebPushI32(&chlist, allocator, 1); // ySampling
        }
        try chlist.append(allocator, 0);
        try ebPushAttr(&ob, allocator, "channels", "chlist", chlist.items);
    }

    // compression = ZIP (3)
    const comp_val = [1]u8{@intCast(EXR_COMP_ZIP)};
    try ebPushAttr(&ob, allocator, "compression", "compression", &comp_val);

    // dataWindow & displayWindow
    var dw = [4]i32{ 0, 0, img.width - 1, img.height - 1 };
    if (img.data_x1 > img.data_x0 and img.data_y1 > img.data_y0 and
        (img.data_x1 - img.data_x0) == img.width and (img.data_y1 - img.data_y0) == img.height)
    {
        dw[0] = img.data_x0;
        dw[1] = img.data_y0;
        dw[2] = img.data_x1 - 1;
        dw[3] = img.data_y1 - 1;
    }
    var disp = [4]i32{ 0, 0, img.width - 1, img.height - 1 };
    if (img.full_w > 0 and img.full_h > 0) {
        disp[2] = img.full_w - 1;
        disp[3] = img.full_h - 1;
    }
    var dw_b: [16]u8 = undefined;
    var disp_b: [16]u8 = undefined;
    for (0..4) |k| {
        wrI32(dw_b[k * 4 ..][0..4], dw[k]);
        wrI32(disp_b[k * 4 ..][0..4], disp[k]);
    }
    try ebPushAttr(&ob, allocator, "dataWindow", "box2i", &dw_b);
    try ebPushAttr(&ob, allocator, "displayWindow", "box2i", &disp_b);

    const line_order = [1]u8{0}; // INCREASING_Y
    try ebPushAttr(&ob, allocator, "lineOrder", "lineOrder", &line_order);

    var f32_b: [4]u8 = undefined;
    wrF32(&f32_b, 1.0);
    try ebPushAttr(&ob, allocator, "pixelAspectRatio", "float", &f32_b);

    var swc_b: [8]u8 = @splat(0);
    try ebPushAttr(&ob, allocator, "screenWindowCenter", "v2f", &swc_b);

    wrF32(&f32_b, 1.0);
    try ebPushAttr(&ob, allocator, "screenWindowWidth", "float", &f32_b);

    if (xy != null or img.colorspace != .srgb) {
        const chr = if (xy) |ptr| ptr.* else exrGetCsChromaticities(img.colorspace);
        var chr_b: [32]u8 = undefined;
        for (0..8) |k| wrF32(chr_b[k * 4 ..][0..4], chr[k]);
        try ebPushAttr(&ob, allocator, "chromaticities", "chromaticities", &chr_b);
    }
    if (img.render_time_sec > 0.0) {
        wrF32(&f32_b, img.render_time_sec);
        try ebPushAttr(&ob, allocator, "renderTimeSeconds", "float", &f32_b);
    }
    if (img.spp > 0) {
        var spp_b: [4]u8 = undefined;
        wrI32(&spp_b, img.spp);
        try ebPushAttr(&ob, allocator, "samplesPerPixel", "int", &spp_b);
    }

    try appendCameraMetadata(&ob, allocator, &img.camera_metadata);

    // End of header
    try ob.append(allocator, 0);

    // Encode scanline blocks (parallel when multi-threaded and >= 4 chunks)
    const n_chunks = (h + EXR_WRITE_LPB - 1) / EXR_WRITE_LPB;
    const chunks = try allocator.alloc(ExrEncodedChunk, n_chunks);
    @memset(chunks, ExrEncodedChunk{});
    defer {
        for (chunks) |ch| {
            if (ch.payload.len > 0) allocator.free(ch.payload);
        }
        allocator.free(chunks);
    }

    const use_par = thread.getNumThreads() > 1 and n_chunks >= 4;
    const n_slots: usize = if (use_par) thread.maxWorkerSlots() else 1;
    const scratches = try allocator.alloc(ExrEncodeScratch, n_slots);
    @memset(scratches, ExrEncodeScratch{});
    defer {
        for (scratches) |sc| {
            if (sc.raw_blk.len > 0) allocator.free(sc.raw_blk);
            if (sc.tmp_blk.len > 0) allocator.free(sc.tmp_blk);
        }
        allocator.free(scratches);
    }

    var ectx = ExrEncodeCtx{
        .allocator = allocator,
        .img = img,
        .w = w,
        .h = h,
        .nc = nc,
        .ch_src = ch_src,
        .write_half = write_half,
        .bps = bps,
        .dw_y0 = dw[1],
        .chunks = chunks,
        .scratches = scratches,
    };

    if (use_par) {
        thread.parallelFor(n_chunks, 1, &ectx, exrEncodeChunkRange);
    } else {
        exrEncodeChunkRange(&ectx, 0, n_chunks);
    }
    if (ectx.had_error.load(.acquire) != 0) return error.OutOfMemory;

    // Reserve chunk offset table + total payload size
    var tot_body: usize = 0;
    for (chunks) |ch| tot_body += 8 + ch.payload.len;
    try ob.ensureTotalCapacity(allocator, ob.items.len + n_chunks * 8 + tot_body);

    const tbl_off = ob.items.len;
    const tbl_slice = try ob.addManyAsSlice(allocator, n_chunks * 8);
    @memset(tbl_slice, 0);

    for (chunks, 0..) |ch, ci| {
        const chunk_off: u64 = @intCast(ob.items.len);
        wrU64(ob.items[tbl_off + ci * 8 ..][0..8], chunk_off);
        try ebPushI32(&ob, allocator, ch.y_coord);
        try ebPushI32(&ob, allocator, @intCast(ch.payload.len));
        try ebPushBytes(&ob, allocator, ch.payload);
    }

    return ob.toOwnedSlice(allocator);
}

pub fn writeFile(allocator: std.mem.Allocator, path: []const u8, img: *const ctypes.Image, write_half: bool) !void {
    return writeFileChromaticities(allocator, path, img, write_half, null);
}

pub fn writeFileChromaticities(
    allocator: std.mem.Allocator,
    path: []const u8,
    img: *const ctypes.Image,
    write_half: bool,
    xy: ?*const [8]f32,
) !void {
    const encoded = try writeMemChromaticities(allocator, img, write_half, xy);
    defer allocator.free(encoded);
    try fs.writeFile(path, encoded);
}

// ============================================================================
// Unit Tests
// ============================================================================

fn readTestExr(path: []const u8, width: i32, height: i32, channels: i32) !ctypes.Image {
    const t = std.testing;
    const bytes = try fs.readFileAlloc(t.allocator, path);
    defer t.allocator.free(bytes);
    var image = try readMem(t.allocator, bytes);
    errdefer image.deinit(t.allocator);
    try t.expectEqual(width, image.width);
    try t.expectEqual(height, image.height);
    try t.expectEqual(channels, image.n_channels);
    try t.expect(image.pixels_f32 != null);
    try t.expectEqual(@as(usize, @intCast(width * height * channels)), image.pixels_f32.?.len);
    return image;
}

// Reference checksums cover the full interleaved little-endian float arrays
// decoded by OpenEXR, including differences too small to change the mean.
test "EXR DWAA both inverse DCT passes affect rounding before the half lookup" {
    var image = try readTestExr("../cs/tests/Pbrt.Tests/Data/dwaa-idct.exr", 8, 8, 1);
    defer image.deinit(std.testing.allocator);
    const pixels = image.pixels_f32.?;
    try std.testing.expectEqual(@as(f32, 0.845703125), pixels[6 * 8 + 5]);
    try std.testing.expectEqual(@as(u32, 0xb59a8329), deflate.crc32(0, std.mem.sliceAsBytes(pixels)));
}

test "EXR DWAA v1 and v2 restore identical HDR colors and alpha" {
    for ([_][]const u8{ "../ll/tests/data/comp_dwaa_v1.exr", "../ll/tests/data/comp_dwaa_v2.exr" }) |path| {
        var image = try readTestExr(path, 587, 675, 4);
        defer image.deinit(std.testing.allocator);
        const pixels = image.pixels_f32.?;
        try std.testing.expectEqual(@as(f32, 348), pixels[(89 * 587 + 107) * 4 + 2]);
        try std.testing.expectEqual(@as(u32, 0xf22315ad), deflate.crc32(0, std.mem.sliceAsBytes(pixels)));
    }
}

test "EXR DWAB restores constant and high dynamic range luminance blocks" {
    var image = try readTestExr("../cs/tests/Pbrt.Tests/Data/dwab-y.exr", 70, 40, 1);
    defer image.deinit(std.testing.allocator);
    const pixels = image.pixels_f32.?;
    try std.testing.expectEqual(@as(f32, 0.75), pixels[0]);
    try std.testing.expectEqual(@as(f32, 44.25), pixels[70 + 29]);
    try std.testing.expectEqual(@as(u32, 0x595554d7), deflate.crc32(0, std.mem.sliceAsBytes(pixels)));
}

test "EXR PIZ restores color and alpha across wavelet levels and the final short block" {
    var image = try readTestExr("../ll/tests/data/comp_piz.exr", 587, 675, 4);
    defer image.deinit(std.testing.allocator);
    const pixels = image.pixels_f32.?;
    try std.testing.expectEqualSlices(f32, &.{ 0.0650634765625, 0.036895751953125, 0.03369140625, 1 }, pixels[0..4]);
    try std.testing.expectEqualSlices(f32, &.{ 0.02734375, 0.01479339599609375, 0.0101165771484375, 1 }, pixels[pixels.len - 4 ..]);
    try std.testing.expectEqual(@as(u32, 0x3026f5e9), deflate.crc32(0, std.mem.sliceAsBytes(pixels)));
}

test "EXR PIZ uses 16-bit wavelets for a table with 18000 distinct half words" {
    var image = try readTestExr("../cs/tests/Pbrt.Tests/Data/piz16.exr", 1024, 32, 1);
    defer image.deinit(std.testing.allocator);
    for (image.pixels_f32.?, 0..) |pixel, i| {
        const expected: f16 = @bitCast(@as(u16, @intCast(i % 18000)));
        try std.testing.expectEqual(@as(f32, expected), pixel);
    }
}

test "EXR B44 applies perceptual linearization per channel and clips edge blocks" {
    var image = try readTestExr("../cs/tests/Pbrt.Tests/Data/b44-plinear.exr", 17, 9, 3);
    defer image.deinit(std.testing.allocator);
    const pixels = image.pixels_f32.?;
    try std.testing.expectEqualSlices(f32, &.{ 9.3515625, 10.953125, 4.51171875 }, pixels[0..3]);
    try std.testing.expectEqual(@as(f32, 72.125), pixels[pixels.len - 1]);
    try std.testing.expectEqual(@as(u32, 0x271c0df5), deflate.crc32(0, std.mem.sliceAsBytes(pixels)));
}

test "EXR float and half ZIP round-trip with metadata and chromaticities" {
    const t = std.testing;
    const alloc = t.allocator;

    const w: usize = 19;
    const h: usize = 35; // spans 3 ZIP scanline chunks (16 + 16 + 3)
    const pix = try alloc.alloc(f32, w * h * 4);
    defer alloc.free(pix);

    for (0..h) |y| {
        for (0..w) |x| {
            const idx = (y * w + x) * 4;
            pix[idx + 0] = @as(f32, @floatFromInt(x)) * 0.25;
            pix[idx + 1] = @as(f32, @floatFromInt(y)) * 0.125;
            pix[idx + 2] = 0.5 + @as(f32, @floatFromInt((x + y) & 7)) * 0.1;
            pix[idx + 3] = 1.0;
        }
    }

    const src_img = ctypes.Image{
        .width = @intCast(w),
        .height = @intCast(h),
        .n_channels = 4,
        .fmt = .float,
        .colorspace = .rec2020,
        .has_alpha = true,
        .alpha_linear = true,
        .pixels_f32 = pix,
        .data_x0 = 2,
        .data_y0 = 3,
        .data_x1 = 2 + @as(i32, @intCast(w)),
        .data_y1 = 3 + @as(i32, @intCast(h)),
        .full_w = 32,
        .full_h = 48,
        .render_time_sec = 1.25,
        .spp = 16,
    };

    // FP32 exact round-trip
    const exr_f32 = try writeMemChromaticities(alloc, &src_img, false, null);
    defer alloc.free(exr_f32);

    var dec_f32 = try readMem(alloc, exr_f32);
    defer dec_f32.deinit(alloc);

    try t.expectEqual(@as(i32, @intCast(w)), dec_f32.width);
    try t.expectEqual(@as(i32, @intCast(h)), dec_f32.height);
    try t.expectEqual(@as(i32, 4), dec_f32.n_channels);
    try t.expectEqual(ctypes.PixelFmt.float, dec_f32.fmt);
    try t.expectEqual(ctypes.ImgColorSpace.rec2020, dec_f32.colorspace);
    try t.expectEqual(@as(i32, 2), dec_f32.data_x0);
    try t.expectEqual(@as(i32, 3), dec_f32.data_y0);
    try t.expectEqual(@as(i32, 32), dec_f32.full_w);
    try t.expectEqual(@as(i32, 48), dec_f32.full_h);
    try t.expectApproxEqAbs(@as(f32, 1.25), dec_f32.render_time_sec, 1e-6);
    try t.expectEqual(@as(i32, 16), dec_f32.spp);
    try t.expectEqualSlices(f32, pix, dec_f32.pixels_f32.?);

    // FP16 half round-trip
    const exr_f16 = try writeMemChromaticities(alloc, &src_img, true, null);
    defer alloc.free(exr_f16);

    var dec_f16 = try readMem(alloc, exr_f16);
    defer dec_f16.deinit(alloc);

    try t.expectEqual(ctypes.PixelFmt.half, dec_f16.fmt);
    for (pix, dec_f16.pixels_f32.?) |expected, actual| {
        const exp_h = stypes.halfToF32(stypes.f32ToHalf(expected));
        try t.expectEqual(exp_h, actual);
    }

    // ISS-76: explicit custom xy chromaticities must be written even when img.colorspace == .srgb
    var srgb_img = src_img;
    srgb_img.colorspace = .srgb;
    const custom_xy = [8]f32{ 0.68, 0.32, 0.265, 0.69, 0.15, 0.06, 0.3127, 0.329 };
    const exr_custom = try writeMemChromaticities(alloc, &srgb_img, false, &custom_xy);
    defer alloc.free(exr_custom);
    try t.expect(std.mem.indexOf(u8, exr_custom, "chromaticities") != null);
    var dec_custom = try readMem(alloc, exr_custom);
    defer dec_custom.deinit(alloc);
    try t.expectEqual(ctypes.ImgColorSpace.dci_p3, dec_custom.colorspace);
}

test "EXR PXR24 resets deltas across channels and subsampled scanlines" {
    const t = std.testing;
    const channels = [_]ExrChannel{
        .{ .pixel_type = EXR_PT_HALF, .x_sampling = 2, .y_sampling = 2 },
        .{ .pixel_type = EXR_PT_FLOAT, .x_sampling = 2 },
        .{ .pixel_type = EXR_PT_UINT, .x_sampling = 2, .y_sampling = 2 },
    };
    // Each pair is a byte plane of two successive deltas, most significant first.
    // Only FLOAT is sampled on row -1. Row 0 starts a new predictor per channel.
    const planes = [_]u8{
        0xbf, 0x80, 0x12, 0x6e, 0x34, 0x22, // FLOAT, row -1
        0x3c, 0xfc, 0x00, 0x01, // HALF
        0x3f, 0xff, 0x80, 0xc0, 0x00, 0x00, // FLOAT
        0xff, 0x12, 0xff, 0x34, 0xff, 0x56, 0xfe, 0x7a, // UINT
    };
    const compressed = try deflate.zlibCompress(t.allocator, &planes, 6);
    defer t.allocator.free(compressed);
    var pixels: [28]u8 = undefined;
    try t.expect(exrPxr24Decompress(t.allocator, compressed, &pixels, &channels, -2, 4, -1, 2));
    try t.expectEqual(@as(u32, 0xbf123400), rdU32(&pixels));
    try t.expectEqual(@as(u32, 0x3f805600), rdU32(pixels[4..]));
    try t.expectEqual(@as(u16, 0x3c00), rdU16(pixels[8..]));
    try t.expectEqual(@as(u16, 0x3801), rdU16(pixels[10..]));
    try t.expectEqual(@as(f32, 1), rdF32(pixels[12..]));
    try t.expectEqual(@as(f32, 0.75), rdF32(pixels[16..]));
    try t.expectEqual(@as(u32, 0xfffffffe), rdU32(pixels[20..]));
    try t.expectEqual(@as(u32, 0x12345678), rdU32(pixels[24..]));
}

test "EXR chroma impulse reconstructs both axes at an odd data window origin" {
    const t = std.testing;
    var samples: [15 * 15]f32 = @splat(0);
    samples[7 * 15 + 7] = 1;
    var plane: [31 * 31]f32 = undefined;
    try exrUpsampleChromaPlane(t.allocator, &samples, 15, 15, 31, 31, 2, 2, -15, 3, &plane);
    // The original even samples survive. The intervening pixels have the
    // separable OpenEXR reconstruction kernel out to distance 13.
    const response = [_]f32{
        1, 0.627123, 0, -0.186077, 0, 0.087929, 0, -0.043159,
        0, 0.019597, 0, -0.007540, 0, 0.002128, 0, 0,
    };
    for (plane, 0..) |actual, i| {
        const dx = @abs(@as(i32, @intCast(i % 31)) - 15);
        const dy = @abs(@as(i32, @intCast(i / 31)) - 15);
        try t.expectApproxEqAbs(response[dx] * response[dy], actual, 1e-7);
    }
}

fn testYcaImage(allocator: std.mem.Allocator, xy: ?*const [8]f32) ![]u8 {
    var data: std.ArrayList(u8) = .empty;
    errdefer data.deinit(allocator);
    try ebPushU32(&data, allocator, 0x01312f76);
    try ebPushU32(&data, allocator, 2);
    var channels: std.ArrayList(u8) = .empty;
    defer channels.deinit(allocator);
    for ([_][]const u8{ "A", "BY", "RY", "Y" }) |name| {
        try channels.appendSlice(allocator, name);
        try channels.append(allocator, 0);
        const stride: i32 = if (name.len == 2) 2 else 1;
        for ([_]i32{ 2, 0, stride, stride }) |v| try ebPushI32(&channels, allocator, v);
    }
    try channels.append(allocator, 0);
    try ebPushAttr(&data, allocator, "channels", "chlist", channels.items);
    try ebPushAttr(&data, allocator, "compression", "compression", &.{0});
    const bounds = [_]i32{ 0, 0, 31, 31 };
    try ebPushAttr(&data, allocator, "dataWindow", "box2i", std.mem.asBytes(&bounds));
    try ebPushAttr(&data, allocator, "displayWindow", "box2i", std.mem.asBytes(&bounds));
    if (xy) |chroma| try ebPushAttr(&data, allocator, "chromaticities", "chromaticities", std.mem.asBytes(chroma));
    try data.append(allocator, 0);
    const table = data.items.len;
    try data.appendNTimes(allocator, 0, 32 * 8);
    for (0..32) |y| {
        wrU64(data.items[table + 8 * y ..], data.items.len);
        try ebPushI32(&data, allocator, @intCast(y));
        try ebPushI32(&data, allocator, if (y % 2 == 0) 96 * 4 else 64 * 4);
        for (0..32) |x| try ebPushU32(&data, allocator, @bitCast(@as(f32, @floatFromInt(x)) / 32));
        if (y % 2 == 0) {
            // One negative BY impulse and one positive RY impulse.
            for ([_]f32{ -0.25, 0.5 }) |value| {
                for (0..16) |x| try ebPushU32(&data, allocator, @bitCast(if (y == 16 and x == 8) value else @as(f32, 0)));
            }
        }
        for (0..32) |_| try ebPushU32(&data, allocator, @bitCast(@as(f32, 1)));
    }
    return data.toOwnedSlice(allocator);
}

test "EXR YCA decoding preserves luminance, alpha and independently sampled chroma" {
    const t = std.testing;
    const rec2020 = [8]f32{ 0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290 };
    const zero_white: [8]f32 = @splat(0);
    const singular = [8]f32{ 0, 0, 0, 0, 0, 0, 0.3127, 0.3290 };
    const response = [_]f32{
        1, 0.627123, 0, -0.186077, 0, 0.087929, 0, -0.043159,
        0, 0.019597, 0, -0.007540, 0, 0.002128, 0, 0, 0,
    };
    for ([_]?*const [8]f32{ null, &rec2020, &zero_white, &singular }, 0..) |xy, i| {
        const data = try testYcaImage(t.allocator, xy);
        defer t.allocator.free(data);
        var img = try readMem(t.allocator, data);
        defer img.deinit(t.allocator);
        try t.expectEqual(@as(ctypes.ImgColorSpace, if (i == 1) .rec2020 else .srgb), img.colorspace);
        try t.expect(img.width == 32 and img.height == 32 and img.n_channels == 4 and img.has_alpha);
        const kr: f32 = if (i == 1) 0.2627002 else 0.212639;
        const kb: f32 = if (i == 1) 0.0593017 else 0.072192;
        for (0..32) |y| {
            for (0..32) |x| {
                const impulse = response[if (x < 16) 16 - x else x - 16] * response[if (y < 16) 16 - y else y - 16];
                const p = img.pixels_f32.?[(y * 32 + x) * 4 ..][0..4];
                try t.expectApproxEqAbs(1 + 0.5 * impulse, p[0], 1e-7);
                try t.expectApproxEqAbs(1 - 0.25 * impulse, p[2], 1e-7);
                try t.expectApproxEqAbs(@as(f32, 1), p[0] * kr + p[1] * (1 - kr - kb) + p[2] * kb, 5e-7);
                try t.expectEqual(@as(f32, @floatFromInt(x)) / 32, p[3]);
            }
        }
        try t.expectError(error.DecompressFailed, readMem(t.allocator, data[0 .. data.len - 1]));
    }
}

test "EXR file output keeps negative and HDR values in half and float channels" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir: [4096]u8 = undefined;
    const n = try tmp.dir.realPath(fs.defaultIo(), &dir);
    const path = try std.fs.path.join(t.allocator, &.{ dir[0..n], "tiny.exr" });
    defer t.allocator.free(path);
    var pixels = [_]f32{ -0.25, 0.5, 4, 1, 0, 0.125, 16, 0.5 };
    const src = ctypes.Image{ .width = 2, .height = 1, .n_channels = 4, .has_alpha = true, .fmt = .float, .pixels_f32 = &pixels };
    for ([_]bool{ false, true }) |half| {
        try writeFile(t.allocator, path, &src, half);
        var img = try readTestExr(path, 2, 1, 4);
        defer img.deinit(t.allocator);
        try t.expectEqualSlices(f32, &pixels, img.pixels_f32.?);
    }
}
