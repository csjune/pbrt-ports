// zig/src/codec/img_ptex.zig — Zero-CRT Disney Ptex v1 reader and MIP filters.
// Supports Quad & Triangle meshes, UInt8/UInt16/Half/Float texels, Constant/Zipped/DiffZipped/Tiled
// faces, EditData face edits, border modes (Clamp/Black/Periodic), full separable cubic B-spline
// MIP filtering with cross-edge/corner valence handling, lazy reduction levels, dynamic 1D
// anisotropic reductions, elliptical triangle filtering, and thread-safe lazy decoding.
// Adapted from Disney Ptex's PtexReader, PtexFilters, PtexSeparableFilter,
// PtexSeparableKernel, PtexTriangleFilter, PtexTriangleKernel, PtexUtils and PtexHalf.
// Copyright 2014 Disney Enterprises, Inc.
// See LICENSES/Ptex.txt for the license and disclaimer.
const std = @import("std");
const builtin = @import("builtin");
const deflate = @import("deflate.zig");
const sys_types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const fs = @import("../sys/fs.zig");
const thread = @import("../sys/thread.zig");

pub const Error = error{
    InvalidPtex,
    UnsupportedPtex,
    CorruptPtex,
};

// ============================================================================
// On-Disk Ptex Structures & Internal MIP Storage
// ============================================================================

const PtexFaceInfo = extern struct {
    ulog2: u8 = 0,
    vlog2: u8 = 0,
    adjedges: u8 = 0,
    flags: u8 = 0, // bit 0: constant, bit 1: hasEdits, bit 2: nbConstant, bit 3: subface
    adjface: [4]i32 = .{ -1, -1, -1, -1 },

    inline fn adjFace(self: *const PtexFaceInfo, eid: i32) i32 {
        return self.adjface[@intCast(eid & 3)];
    }

    inline fn adjEdge(self: *const PtexFaceInfo, eid: i32) i32 {
        const shift: u3 = @intCast((eid & 3) * 2);
        return @intCast((self.adjedges >> shift) & 3);
    }
};

const PtexLevelInfo = extern struct {
    leveldatasize: u64 = 0,
    levelheadersize: u32 = 0,
    nfaces: u32 = 0,
};

comptime {
    if (@sizeOf(PtexFaceInfo) != 20) @compileError("PtexFaceInfo must be 20 bytes");
    if (@sizeOf(PtexLevelInfo) != 16) @compileError("PtexLevelInfo must be 16 bytes");
}

const FACE_UNINIT: u8 = 0;
const FACE_LOADING: u8 = 1;
const FACE_READY_BORROWED: u8 = 2;
const FACE_READY_OWNED: u8 = 3;
const FACE_ERROR: u8 = 4;

const LVL_UNINIT: u32 = 0;
const LVL_LOADING: u32 = 1;
const LVL_READY: u32 = 2;
const LVL_ERROR: u32 = 3;

const PtexFaceData = struct {
    data: []u8 = &.{},
    ulog2: u8 = 0,
    vlog2: u8 = 0,
    is_constant: bool = false,
    is_tiled: bool = false,
    tile_u: u5 = 0,
    tile_v: u5 = 0,
    state: std.atomic.Value(u8) = .init(FACE_UNINIT),

    // A tiled face keeps one constant flag per tile after the decoded pixels.
    fn tileFlags(self: *const PtexFaceData, pxsz: usize) []const u8 {
        return self.data[pxsz << @intCast(self.ulog2 + self.vlog2) ..];
    }
};

const PtexMipLevel = struct {
    state: std.atomic.Value(u32) = .init(LVL_UNINIT),
    nfaces: i32 = 0,
    fdh: []u32 = &.{},
    offsets: []u64 = &.{},
    faces: []PtexFaceData = &.{},
};

const PtexRedEntry = struct {
    next: ?*PtexRedEntry = null,
    faceid: i32 = 0,
    ulog2: u8 = 0,
    vlog2: u8 = 0,
    fd: PtexFaceData = .{},
};

const PtexRedCache = struct {
    head: std.atomic.Value(?*PtexRedEntry) = .init(null),
    lock: thread.SpinLock = .{},
};

inline fn ptexRd16(p: []const u8) u16 {
    return std.mem.readInt(u16, p[0..2], .little);
}
inline fn ptexRd32(p: []const u8) u32 {
    return std.mem.readInt(u32, p[0..4], .little);
}
inline fn ptexRdI32(p: []const u8) i32 {
    return std.mem.readInt(i32, p[0..4], .little);
}
inline fn ptexRd64(p: []const u8) u64 {
    return std.mem.readInt(u64, p[0..8], .little);
}
inline fn ptexRdF32(p: []const u8) f32 {
    return sys_types.u32ToF32(ptexRd32(p));
}

inline fn ptexDataSize(dt: i32) i32 {
    if (dt == 0) return 1;
    if (dt == 3) return 4;
    return 2;
}

inline fn maybeSwapFaceInfo(fi: *PtexFaceInfo) void {
    if (comptime builtin.cpu.arch.endian() == .big) {
        for (&fi.adjface) |*af| af.* = @byteSwap(af.*);
    }
}

inline fn maybeSwapLevelInfo(li: *PtexLevelInfo) void {
    if (comptime builtin.cpu.arch.endian() == .big) {
        li.leveldatasize = @byteSwap(li.leveldatasize);
        li.levelheadersize = @byteSwap(li.levelheadersize);
        li.nfaces = @byteSwap(li.nfaces);
    }
}

inline fn maybeSwapU32Slice(slice: []u32) void {
    if (comptime builtin.cpu.arch.endian() == .big) {
        for (slice) |*v| v.* = @byteSwap(v.*);
    }
}

// ============================================================================
// Block Decoding: Diff, Planar -> Interleaved, Texel Conversion
// ============================================================================

fn ptexDecodeDiff(data: []u8, dt: i32) void {
    if (dt == 0) {
        var prev: u8 = 0;
        for (data) |*b| {
            prev = b.* +% prev;
            b.* = prev;
        }
    } else if (dt == 1) {
        const n16 = data.len >> 1;
        var prev: u16 = 0;
        for (0..n16) |idx| {
            const cur = ptexRd16(data[idx * 2 ..]);
            prev = cur +% prev;
            std.mem.writeInt(u16, data[idx * 2 ..][0..2], prev, .little);
        }
    }
}

fn ptexInterleave(src: []const u8, uw: usize, vw: usize, dst: []u8, dstride: usize, dt: i32, nchan: usize) void {
    const dsz: usize = @intCast(ptexDataSize(dt));
    const pxsz = nchan * dsz;
    const row_src_bytes = uw * dsz;
    const plane_bytes = vw * row_src_bytes;

    for (0..nchan) |c| {
        const sc = src[c * plane_bytes ..];
        const dst_c_off = c * dsz;
        for (0..vw) |y| {
            const srow = sc[y * row_src_bytes ..];
            const drow = dst[y * dstride + dst_c_off ..];
            if (dsz == 1) {
                for (0..uw) |x| drow[x * pxsz] = srow[x];
            } else if (dsz == 2) {
                for (0..uw) |x| @memcpy(drow[x * pxsz ..][0..2], srow[x * 2 ..][0..2]);
            } else {
                for (0..uw) |x| @memcpy(drow[x * pxsz ..][0..4], srow[x * 4 ..][0..4]);
            }
        }
    }
}

// Keep integer channels in their native range until all weights are combined.
inline fn ptexRawChan(px: []const u8, dt: i32, ch: usize) f32 {
    if (dt == 0) return @floatFromInt(px[ch]);
    if (dt == 1) return @floatFromInt(ptexRd16(px[ch * 2 ..]));
    if (dt == 2) return sys_types.halfToF32(ptexRd16(px[ch * 2 ..]));
    return ptexRdF32(px[ch * 4 ..]);
}

inline fn ptexOne(dt: i32) f32 {
    return if (dt == 0) 255 else if (dt == 1) 65535 else 1;
}

fn ptexConvertPixel(px: []const u8, dt: i32, total_ch: i32, first_ch: i32, out: []f32) void {
    @memset(out, 0.0);
    if (first_ch < 0 or first_ch >= total_ch) return;
    const cnt: usize = @min(out.len, @as(usize, @intCast(total_ch - first_ch)));
    const fc: usize = @intCast(first_ch);
    const scale = 1.0 / ptexOne(dt);
    for (0..cnt) |idx| out[idx] = ptexRawChan(px, dt, fc + idx) * scale;
}

// PtexHalf rounds ties away from zero, including for subnormal half values.
fn ptexHalf(x: f32) u16 {
    if (x == 0) return 0;
    const bits = sys_types.f32ToU32(x);
    const sign = (bits >> 16) & 0x8000;
    const e = (bits >> 23) & 0xff;
    const frac = bits & 0x7fffff;
    const magnitude: u32 = if (e <= 112)
        @intFromFloat(@as(f64, @abs(x)) * 0x1p24 + 0.5)
    else if (e >= 143)
        0x7c00 | (if (e == 255) frac >> 13 else 0)
    else
        ((e - 112) << 10) + ((frac + 0x1000) >> 13);
    return @intCast(sign | magnitude);
}

fn ptexReducePairChan(p0: []const u8, p1: []const u8, dt: i32, ch: usize, dst: []u8) void {
    if (dt == 0) {
        dst[ch] = @intCast((@as(u32, p0[ch]) + @as(u32, p1[ch])) >> 1);
    } else if (dt == 1) {
        const v0: u32 = ptexRd16(p0[ch * 2 ..]);
        const v1: u32 = ptexRd16(p1[ch * 2 ..]);
        const avg: u16 = @intCast((v0 + v1) >> 1);
        std.mem.writeInt(u16, dst[ch * 2 ..][0..2], avg, .little);
    } else if (dt == 2) {
        const v0 = sys_types.halfToF32(ptexRd16(p0[ch * 2 ..]));
        const v1 = sys_types.halfToF32(ptexRd16(p1[ch * 2 ..]));
        const avg = ptexHalf(0.5 * (v0 + v1));
        std.mem.writeInt(u16, dst[ch * 2 ..][0..2], avg, .little);
    } else {
        const v0 = ptexRdF32(p0[ch * 4 ..]);
        const v1 = ptexRdF32(p1[ch * 4 ..]);
        const avg: f32 = 0.5 * (v0 + v1);
        std.mem.writeInt(u32, dst[ch * 4 ..][0..4], sys_types.f32ToU32(avg), .little);
    }
}

// A reduced tile may span two parent tiles. Treat it as a single weighted
// texel only when both parents have the same constant pixel.
fn ptexReduceTileFlags(src: *const PtexFaceData, pxsz: usize, ntu: usize, ntv: usize, dst: []u8) void {
    const flags = src.tileFlags(pxsz);
    const su = @as(usize, 1) << @intCast(src.ulog2 - src.tile_u);
    const sv = @as(usize, 1) << @intCast(src.vlog2 - src.tile_v);
    const nu = su / ntu;
    const nv = sv / ntv;
    const xstride = pxsz << src.tile_u;
    const ystride = pxsz << @intCast(src.ulog2 + src.tile_v);
    const step = (nv - 1) * su + (nu - 1);
    const delta = (nv - 1) * ystride + (nu - 1) * xstride;
    for (0..ntv) |v| {
        for (0..ntu) |u| {
            const index = v * nv * su + u * nu;
            const p = src.data[v * nv * ystride + u * nu * xstride ..];
            dst[v * ntu + u] = @intFromBool(flags[index] != 0 and flags[index + step] != 0 and
                (step == 0 or std.mem.eql(u8, p[0..pxsz], p[delta..][0..pxsz])));
        }
    }
}

fn ptexReduceTriangle(src: []const u8, width: usize, dt: i32, nc: usize, pxsz: usize, dst: []u8) void {
    const n = 2 * width;
    for (0..width) |y| {
        for (0..width) |x| {
            // Three children share a corner. The inverted child is across
            // the diagonal of the packed square.
            const a = src[(2 * y * n + 2 * x) * pxsz ..];
            const b = src[((n - 1 - 2 * x) * n + n - 1 - 2 * y) * pxsz ..];
            const d = dst[(y * width + x) * pxsz ..];
            for (0..nc) |c| {
                const sum = ptexRawChan(a, dt, c) + ptexRawChan(a[pxsz..], dt, c) +
                    ptexRawChan(a[n * pxsz ..], dt, c) + ptexRawChan(b, dt, c);
                const avg = 0.25 * sum;
                switch (dt) {
                    0 => d[c] = @intFromFloat(avg),
                    1 => std.mem.writeInt(u16, d[c * 2 ..][0..2], @intFromFloat(avg), .little),
                    2 => std.mem.writeInt(u16, d[c * 2 ..][0..2], ptexHalf(avg), .little),
                    else => std.mem.writeInt(u32, d[c * 4 ..][0..4], sys_types.f32ToU32(avg), .little),
                }
            }
        }
    }
}

fn ptexReduceU(src: []const u8, du: usize, dv: usize, dt: i32, nc: usize, pxsz: usize, dst: []u8) void {
    const srow = du * 2 * pxsz;
    const drow = du * pxsz;
    for (0..dv) |y| {
        const sr = src[y * srow ..];
        const dr = dst[y * drow ..];
        for (0..du) |x| {
            const p0 = sr[(x * 2) * pxsz ..];
            const p1 = p0[pxsz..];
            const dp = dr[x * pxsz ..];
            for (0..nc) |c| ptexReducePairChan(p0, p1, dt, c, dp);
        }
    }
}

fn ptexReduceV(src: []const u8, du: usize, dv: usize, dt: i32, nc: usize, pxsz: usize, dst: []u8) void {
    const row = du * pxsz;
    for (0..dv) |y| {
        const sr0 = src[(y * 2) * row ..];
        const sr1 = sr0[row..];
        const dr = dst[y * row ..];
        for (0..du) |x| {
            const p0 = sr0[x * pxsz ..];
            const p1 = sr1[x * pxsz ..];
            const dp = dr[x * pxsz ..];
            for (0..nc) |c| ptexReducePairChan(p0, p1, dt, c, dp);
        }
    }
}

// ============================================================================
// PtexTexture Container & Public API
// ============================================================================

pub const PtexTexture = struct {
    allocator: std.mem.Allocator,
    file_buf: []u8,
    meshtype: i32, // 0=Tri, 1=Quad
    datatype: i32, // 0=U8, 1=U16, 2=Half, 3=Float
    alphachan: i32,
    nchannels: i32,
    nlevels: i32,
    nfaces: i32,
    pixelsize: i32,
    ubordermode: i32, // 0=Clamp, 1=Black, 2=Periodic
    vbordermode: i32,
    edgefiltermode: i32, // 0=none, 1=tanvec
    faceinfos: []PtexFaceInfo,
    constdata: []u8,
    levelinfos: []PtexLevelInfo,
    level_offsets: []u64,
    l0_fdh: []u32,
    l0_offsets: []u64,
    l0_faces: []PtexFaceData,
    rfaceids: []i32,
    mip_levels: []PtexMipLevel,
    red_cache: *PtexRedCache,

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !*PtexTexture {
        const fbuf = try fs.readFileAlloc(allocator, path);
        errdefer allocator.free(fbuf);
        return openOwnedBuffer(allocator, fbuf);
    }

    pub fn openMem(allocator: std.mem.Allocator, data: []const u8) !*PtexTexture {
        const fbuf = try allocator.dupe(u8, data);
        errdefer allocator.free(fbuf);
        return openOwnedBuffer(allocator, fbuf);
    }

    fn openOwnedBuffer(allocator: std.mem.Allocator, fbuf: []u8) !*PtexTexture {
        const len = fbuf.len;
        if (len < 64) return error.InvalidPtex;
        if (ptexRd32(fbuf[0..]) != 0x7865_7450) return error.InvalidPtex; // "Ptex"

        const ver = ptexRd32(fbuf[4..]);
        const mt = ptexRd32(fbuf[8..]);
        const dt = ptexRd32(fbuf[12..]);
        const ac = ptexRdI32(fbuf[16..]);
        const nc = ptexRd16(fbuf[20..]);
        const nl = ptexRd16(fbuf[22..]);
        const nf = ptexRd32(fbuf[24..]);
        const ehs = ptexRd32(fbuf[28..]);
        const fis = ptexRd32(fbuf[32..]);
        const cds = ptexRd32(fbuf[36..]);
        const lis = ptexRd32(fbuf[40..]);
        const lds = ptexRd64(fbuf[48..]);
        const mdz = ptexRd32(fbuf[56..]);

        if (ver != 1 or mt > 1 or dt > 3 or nc == 0 or nc > 64 or nl == 0 or nf == 0 or nf > 16_777_216) {
            return error.UnsupportedPtex;
        }
        if (@as(u64, ehs) > len - 64) return error.InvalidPtex;

        var ext: [40]u8 = @splat(0);
        const ext_copy: usize = @min(@as(usize, ehs), 40);
        if (ext_copy > 0) @memcpy(ext[0..ext_copy], fbuf[64 .. 64 + ext_copy]);
        const ub = ptexRd16(ext[0..]);
        const vb = ptexRd16(ext[4..]);
        const ef = ptexRd16(ext[6..]);
        const lmdhz = ptexRd32(ext[8..]);
        const lmdd = ptexRd64(ext[16..]);
        const eds = ptexRd64(ext[24..]);
        const edp_hdr = ptexRd64(ext[32..]);

        const fi_pos: u64 = 64 + @as(u64, ehs);
        if (@as(u64, fis) > len - fi_pos) return error.InvalidPtex;
        const cd_pos: u64 = fi_pos + fis;
        if (@as(u64, cds) > len - cd_pos) return error.InvalidPtex;
        const li_pos: u64 = cd_pos + cds;
        const need_lis: u64 = @as(u64, nl) * 16;
        if (@as(u64, lis) < need_lis or @as(u64, lis) > len - li_pos) return error.InvalidPtex;
        const ld_pos: u64 = li_pos + lis;
        if (lds > len - ld_pos) return error.InvalidPtex;
        const ld_end: u64 = ld_pos + lds;

        const pxsz = ptexDataSize(@intCast(dt)) * @as(i32, nc);
        const nf_u: usize = @intCast(nf);
        const nl_u: usize = @intCast(nl);
        const pxsz_u: usize = @intCast(pxsz);

        // 1. Decompress FaceInfo array
        const faceinfos = try allocator.alloc(PtexFaceInfo, nf_u);
        errdefer allocator.free(faceinfos);
        const fi_bytes = std.mem.sliceAsBytes(faceinfos);
        const fi_dec = deflate.zlibDecompressInto(
            fbuf[@intCast(fi_pos)..@intCast(fi_pos + fis)],
            fi_bytes,
        ) catch return error.CorruptPtex;
        if (fi_dec != fi_bytes.len) return error.CorruptPtex;
        for (faceinfos) |*fi| maybeSwapFaceInfo(fi);

        // 2. Decompress ConstData
        const cd_bytes_u64: u64 = @as(u64, nf) * @as(u64, pxsz_u);
        if (cd_bytes_u64 > (256 * 1024 * 1024)) return error.InvalidPtex;
        const constdata = try allocator.alloc(u8, @intCast(cd_bytes_u64));
        errdefer allocator.free(constdata);
        const cd_dec = deflate.zlibDecompressInto(
            fbuf[@intCast(cd_pos)..@intCast(cd_pos + cds)],
            constdata,
        ) catch return error.CorruptPtex;
        if (cd_dec != constdata.len) return error.CorruptPtex;

        // 3. LevelInfo & per-level offsets
        const levelinfos = try allocator.alloc(PtexLevelInfo, nl_u);
        errdefer allocator.free(levelinfos);
        const level_offsets = try allocator.alloc(u64, nl_u);
        errdefer allocator.free(level_offsets);
        const li_bytes = std.mem.sliceAsBytes(levelinfos);
        @memcpy(li_bytes, fbuf[@intCast(li_pos)..@intCast(li_pos + need_lis)]);
        for (levelinfos) |*li| maybeSwapLevelInfo(li);
        var lpos = ld_pos;
        for (0..nl_u) |idx| {
            level_offsets[idx] = lpos;
            lpos += levelinfos[idx].leveldatasize;
        }

        // 4. Level 0 FaceDataHeaders & offsets
        const l0_lhs = levelinfos[0].levelheadersize;
        const l0_nf = levelinfos[0].nfaces;
        if (l0_nf != nf or @as(u64, l0_lhs) > len - ld_pos) return error.InvalidPtex;

        const l0_fdh = try allocator.alloc(u32, nf_u);
        errdefer allocator.free(l0_fdh);
        const l0_offsets = try allocator.alloc(u64, nf_u);
        errdefer allocator.free(l0_offsets);
        const l0_faces = try allocator.alloc(PtexFaceData, nf_u);
        errdefer allocator.free(l0_faces);
        for (l0_faces) |*f| f.* = .{};

        const fdh_bytes = std.mem.sliceAsBytes(l0_fdh);
        const l0_dec = deflate.zlibDecompressInto(
            fbuf[@intCast(ld_pos)..@intCast(ld_pos + l0_lhs)],
            fdh_bytes,
        ) catch return error.CorruptPtex;
        if (l0_dec != fdh_bytes.len) return error.CorruptPtex;
        maybeSwapU32Slice(l0_fdh);

        var cur_off = ld_pos + l0_lhs;
        for (0..nf_u) |idx| {
            l0_offsets[idx] = cur_off;
            cur_off += @as(u64, l0_fdh[idx] & 0x3FFF_FFFF);
        }

        // 5. Optional EditData section (face edits)
        var p_a3: u64 = len;
        var rem: u64 = len - ld_end;
        if (@as(u64, mdz) <= rem) {
            rem -= mdz;
            if (rem >= 8) {
                rem -= 8;
                if (@as(u64, lmdhz) <= rem) {
                    rem -= lmdhz;
                    if (lmdd <= rem) {
                        rem -= lmdd;
                        p_a3 = len - rem;
                    }
                }
            }
        }
        if (edp_hdr <= len) {
            const ed_start = @max(edp_hdr, p_a3);
            var ed_end: u64 = len;
            if (edp_hdr > 0 and eds <= len - ed_start) ed_end = ed_start + eds;
            var ep = ed_start;
            while (ep + 5 <= ed_end) {
                const ep_u: usize = @intCast(ep);
                const et = fbuf[ep_u];
                const es = ptexRd32(fbuf[ep_u + 1 ..]);
                if (es == 0 or @as(u64, es) > ed_end - (ep + 5)) break;
                const body = ep + 5;
                const ep_next = body + es;
                if (et == 0 and 28 + @as(u64, pxsz_u) <= es) { // EditType::face
                    const body_u: usize = @intCast(body);
                    const efid = ptexRd32(fbuf[body_u..]);
                    if (efid < nf) {
                        const ef_u: usize = @intCast(efid);
                        @memcpy(std.mem.asBytes(&faceinfos[ef_u]), fbuf[body_u + 4 .. body_u + 24]);
                        maybeSwapFaceInfo(&faceinfos[ef_u]);
                        faceinfos[ef_u].flags |= 2; // flag_hasedits
                        @memcpy(
                            constdata[ef_u * pxsz_u .. (ef_u + 1) * pxsz_u],
                            fbuf[body_u + 28 .. body_u + 28 + pxsz_u],
                        );
                        if ((faceinfos[ef_u].flags & 1) == 0) {
                            l0_fdh[ef_u] = ptexRd32(fbuf[body_u + 24 ..]);
                            l0_offsets[ef_u] = body + 28 + @as(u64, pxsz_u);
                        }
                    }
                }
                ep = ep_next;
            }
        }

        // 6. Initialize MIP store after face edits so rfaceids reflects edited resolutions
        const rfaceids = try allocator.alloc(i32, nf_u);
        errdefer allocator.free(rfaceids);
        const mip_levels = try allocator.alloc(PtexMipLevel, nl_u);
        errdefer allocator.free(mip_levels);
        for (mip_levels) |*lv| lv.* = .{};

        // PtexUtils::genRfaceids: stable descending bucket sort by key = isConst ? 1 : min(ulog2, vlog2)
        var counts: [32]i32 = @splat(0);
        var offs: [32]i32 = @splat(0);
        for (faceinfos) |fi| {
            const mn: i32 = @min(fi.ulog2, fi.vlog2);
            const key: usize = @intCast(std.math.clamp(if ((fi.flags & 1) != 0) @as(i32, 1) else mn, 0, 31));
            counts[key] += 1;
        }
        var acc: i32 = 0;
        var k_idx: usize = 32;
        while (k_idx > 0) {
            k_idx -= 1;
            offs[k_idx] = acc;
            acc += counts[k_idx];
        }
        for (faceinfos, 0..) |fi, idx| {
            const mn: i32 = @min(fi.ulog2, fi.vlog2);
            const key: usize = @intCast(std.math.clamp(if ((fi.flags & 1) != 0) @as(i32, 1) else mn, 0, 31));
            rfaceids[idx] = offs[key];
            offs[key] += 1;
        }

        const red_cache = try allocator.create(PtexRedCache);
        errdefer allocator.destroy(red_cache);
        red_cache.* = .{};

        const ptx = try allocator.create(PtexTexture);
        ptx.* = .{
            .allocator = allocator,
            .file_buf = fbuf,
            .meshtype = @intCast(mt),
            .datatype = @intCast(dt),
            .alphachan = ac,
            .nchannels = @intCast(nc),
            .nlevels = @intCast(nl),
            .nfaces = @intCast(nf),
            .pixelsize = pxsz,
            .ubordermode = @intCast(ub),
            .vbordermode = @intCast(vb),
            .edgefiltermode = @intCast(ef),
            .faceinfos = faceinfos,
            .constdata = constdata,
            .levelinfos = levelinfos,
            .level_offsets = level_offsets,
            .l0_fdh = l0_fdh,
            .l0_offsets = l0_offsets,
            .l0_faces = l0_faces,
            .rfaceids = rfaceids,
            .mip_levels = mip_levels,
            .red_cache = red_cache,
        };
        return ptx;
    }

    pub fn deinit(self: *PtexTexture) void {
        const alloc = self.allocator;

        // Free reduction cache entries
        var cur = self.red_cache.head.load(.monotonic);
        while (cur) |node| {
            const nxt = node.next;
            if (node.fd.data.len > 0) alloc.free(node.fd.data);
            alloc.destroy(node);
            cur = nxt;
        }
        alloc.destroy(self.red_cache);

        // Free lazily loaded mip levels (> 0)
        if (self.mip_levels.len > 1) {
            for (self.mip_levels[1..]) |*lv| {
                for (lv.faces) |*f| {
                    if (f.state.load(.monotonic) == FACE_READY_OWNED and f.data.len > 0) {
                        alloc.free(f.data);
                    }
                }
                if (lv.faces.len > 0) alloc.free(lv.faces);
                if (lv.offsets.len > 0) alloc.free(lv.offsets);
                if (lv.fdh.len > 0) alloc.free(lv.fdh);
            }
        }
        alloc.free(self.mip_levels);
        alloc.free(self.rfaceids);

        // Free level 0 owned face buffers
        for (self.l0_faces) |*f| {
            if (f.state.load(.monotonic) == FACE_READY_OWNED and f.data.len > 0) {
                alloc.free(f.data);
            }
        }
        alloc.free(self.l0_faces);
        alloc.free(self.l0_offsets);
        alloc.free(self.l0_fdh);
        alloc.free(self.level_offsets);
        alloc.free(self.levelinfos);
        alloc.free(self.constdata);
        alloc.free(self.faceinfos);
        alloc.free(self.file_buf);
        alloc.destroy(self);
    }

    pub fn numFaces(self: *const PtexTexture) i32 {
        return self.nfaces;
    }

    pub fn numChannels(self: *const PtexTexture) i32 {
        return self.nchannels;
    }

    pub fn eval(
        self: *const PtexTexture,
        face_id: i32,
        u: f32,
        v: f32,
        dudx: f32,
        dvdx: f32,
        dudy: f32,
        dvdy: f32,
    ) [4]f32 {
        if (face_id < 0 or face_id >= self.nfaces) {
            return .{ 0.0, 0.0, 0.0, 1.0 };
        }

        const nc: usize = @intCast(@min(self.nchannels, 4));
        var res = [4]f32{ 0.0, 0.0, 0.0, 0.0 };
        if (!self.evalBspline(face_id, u, v, dudx, dvdx, dudy, dvdy, res[0..nc])) {
            return .{ 0.0, 0.0, 0.0, 0.0 };
        }

        if (self.nchannels == 1) {
            return .{ res[0], res[0], res[0], 1.0 };
        } else if (self.nchannels == 2) {
            if (self.alphachan == 1) {
                return .{ res[0], res[0], res[0], res[1] };
            } else {
                return .{ res[0], res[1], 0.0, 1.0 };
            }
        } else if (self.nchannels == 3) {
            return .{ res[0], res[1], res[2], 1.0 };
        } else {
            return res;
        }
    }

    // ------------------------------------------------------------------------
    // Internal Lazy Decoding & MIP / Reduction Cache
    // ------------------------------------------------------------------------

    fn decodeBlockInto(
        self: *const PtexTexture,
        file_off: u64,
        fdh: u32,
        uw: usize,
        vw: usize,
        dst: []u8,
        dstride: usize,
    ) bool {
        const enc = fdh >> 30;
        const bsz: u64 = fdh & 0x3FFF_FFFF;
        if (file_off > self.file_buf.len or bsz > self.file_buf.len - file_off) return false;

        const off_u: usize = @intCast(file_off);
        const bsz_u: usize = @intCast(bsz);
        const src = self.file_buf[off_u .. off_u + bsz_u];
        const pxsz: usize = @intCast(self.pixelsize);

        if (enc == 0) { // Constant
            if (bsz_u < pxsz) return false;
            for (0..vw) |y| {
                const drow = dst[y * dstride ..];
                for (0..uw) |x| @memcpy(drow[x * pxsz ..][0..pxsz], src[0..pxsz]);
            }
            return true;
        }

        if (enc == 1 or enc == 2) { // Zipped or DiffZipped
            const unpacked = uw * vw * pxsz;
            const tmp = self.allocator.alloc(u8, unpacked) catch return false;
            defer self.allocator.free(tmp);
            const dl = deflate.zlibDecompressInto(src, tmp) catch return false;
            if (dl != unpacked) return false;
            if (enc == 2) ptexDecodeDiff(tmp, self.datatype);
            ptexInterleave(tmp, uw, vw, dst, dstride, self.datatype, @intCast(self.nchannels));
            return true;
        }
        return false;
    }

    fn decodeFaceIntoSlot(
        self: *const PtexTexture,
        fdh: u32,
        foff: u64,
        ulog2: u8,
        vlog2: u8,
        entry: *PtexFaceData,
    ) ?*const PtexFaceData {
        const pxsz: usize = @intCast(self.pixelsize);
        if (ulog2 > 20 or vlog2 > 20 or @as(u32, ulog2) + @as(u32, vlog2) > 24) {
            entry.state.store(FACE_ERROR, .release);
            return null;
        }

        const uw: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(ulog2));
        const vw: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(vlog2));
        const stride = uw * pxsz;
        const tot_bytes = stride * vw;
        if (tot_bytes > (256 * 1024 * 1024)) {
            entry.state.store(FACE_ERROR, .release);
            return null;
        }

        const enc = fdh >> 30;
        if (enc == 0) { // Constant
            const bsz: u64 = fdh & 0x3FFF_FFFF;
            if (foff > self.file_buf.len or bsz < pxsz or bsz > self.file_buf.len - foff) {
                entry.state.store(FACE_ERROR, .release);
                return null;
            }
            const cbuf = self.allocator.alloc(u8, pxsz) catch {
                entry.state.store(FACE_ERROR, .release);
                return null;
            };
            const off_u: usize = @intCast(foff);
            @memcpy(cbuf, self.file_buf[off_u .. off_u + pxsz]);
            entry.data = cbuf;
            entry.ulog2 = 0;
            entry.vlog2 = 0;
            entry.is_constant = true;
            entry.state.store(FACE_READY_OWNED, .release);
            return entry;
        }

        if (enc == 3) { // Tiled
            if (foff > self.file_buf.len or self.file_buf.len - foff < 6) {
                entry.state.store(FACE_ERROR, .release);
                return null;
            }
            const off_u: usize = @intCast(foff);
            const tul = self.file_buf[off_u + 0];
            const tvl = self.file_buf[off_u + 1];
            const ths = ptexRd32(self.file_buf[off_u + 2 ..]);
            if (tul > ulog2 or tvl > vlog2) {
                entry.state.store(FACE_ERROR, .release);
                return null;
            }
            const hdr_end = foff + 6;
            if (@as(u64, ths) > self.file_buf.len - hdr_end) {
                entry.state.store(FACE_ERROR, .release);
                return null;
            }

            const ntu: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(ulog2 - tul));
            const ntv: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(vlog2 - tvl));
            const ntiles = ntu * ntv;
            const tw: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(tul));
            const th: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(tvl));

            const tfdh = self.allocator.alloc(u32, ntiles) catch {
                entry.state.store(FACE_ERROR, .release);
                return null;
            };
            defer self.allocator.free(tfdh);
            const tbuf = self.allocator.alloc(u8, tot_bytes + ntiles) catch {
                entry.state.store(FACE_ERROR, .release);
                return null;
            };
            @memset(tbuf, 0);

            const tfdh_bytes = std.mem.sliceAsBytes(tfdh);
            const hdr_end_u: usize = @intCast(hdr_end);
            const td = deflate.zlibDecompressInto(
                self.file_buf[hdr_end_u .. hdr_end_u + ths],
                tfdh_bytes,
            ) catch {
                self.allocator.free(tbuf);
                entry.state.store(FACE_ERROR, .release);
                return null;
            };
            if (td != tfdh_bytes.len) {
                self.allocator.free(tbuf);
                entry.state.store(FACE_ERROR, .release);
                return null;
            }
            maybeSwapU32Slice(tfdh);

            var toff = hdr_end + ths;
            for (0..ntiles) |ti| {
                const tfv = tfdh[ti];
                tbuf[tot_bytes + ti] = @intFromBool((tfv >> 30) == 0);
                const tbsz: u64 = tfv & 0x3FFF_FFFF;
                const tv_i = ti / ntu;
                const tu_i = ti % ntu;
                const tdst = tbuf[(tv_i * th) * stride + (tu_i * tw) * pxsz ..];
                if (!self.decodeBlockInto(toff, tfv, tw, th, tdst, stride)) {
                    self.allocator.free(tbuf);
                    entry.state.store(FACE_ERROR, .release);
                    return null;
                }
                toff += tbsz;
            }

            entry.data = tbuf;
            entry.ulog2 = ulog2;
            entry.vlog2 = vlog2;
            entry.is_tiled = true;
            entry.tile_u = @intCast(tul);
            entry.tile_v = @intCast(tvl);
            entry.is_constant = false;
            entry.state.store(FACE_READY_OWNED, .release);
            return entry;
        }

        // Zipped (1) or DiffZipped (2)
        const pbuf = self.allocator.alloc(u8, tot_bytes) catch {
            entry.state.store(FACE_ERROR, .release);
            return null;
        };
        if (!self.decodeBlockInto(foff, fdh, uw, vw, pbuf, stride)) {
            self.allocator.free(pbuf);
            entry.state.store(FACE_ERROR, .release);
            return null;
        }
        entry.data = pbuf;
        entry.ulog2 = ulog2;
        entry.vlog2 = vlog2;
        entry.is_constant = false;
        entry.state.store(FACE_READY_OWNED, .release);
        return entry;
    }

    fn getLevel(self: *const PtexTexture, levelid: i32) ?*PtexMipLevel {
        if (levelid <= 0 or levelid >= self.nlevels) return null;
        const lv = &self.mip_levels[@intCast(levelid)];
        while (true) {
            const st = lv.state.load(.acquire);
            if (st == LVL_READY) return lv;
            if (st == LVL_ERROR) return null;
            if (st == LVL_LOADING) {
                std.atomic.spinLoopHint();
                continue;
            }
            if (lv.state.cmpxchgStrong(LVL_UNINIT, LVL_LOADING, .acq_rel, .acquire) == null) break;
        }

        const li = &self.levelinfos[@intCast(levelid)];
        const lpos = self.level_offsets[@intCast(levelid)];
        if (li.nfaces == 0 or li.nfaces > @as(u32, @intCast(self.nfaces)) or
            lpos > self.file_buf.len or @as(u64, li.levelheadersize) > self.file_buf.len - lpos)
        {
            lv.state.store(LVL_ERROR, .release);
            return null;
        }

        const lnf: usize = @intCast(li.nfaces);
        const fdh = self.allocator.alloc(u32, lnf) catch {
            lv.state.store(LVL_ERROR, .release);
            return null;
        };
        const offs = self.allocator.alloc(u64, lnf) catch {
            self.allocator.free(fdh);
            lv.state.store(LVL_ERROR, .release);
            return null;
        };
        const faces = self.allocator.alloc(PtexFaceData, lnf) catch {
            self.allocator.free(offs);
            self.allocator.free(fdh);
            lv.state.store(LVL_ERROR, .release);
            return null;
        };
        for (faces) |*f| f.* = .{};

        const fdh_bytes = std.mem.sliceAsBytes(fdh);
        const lpos_u: usize = @intCast(lpos);
        const dl = deflate.zlibDecompressInto(
            self.file_buf[lpos_u .. lpos_u + li.levelheadersize],
            fdh_bytes,
        ) catch {
            self.allocator.free(faces);
            self.allocator.free(offs);
            self.allocator.free(fdh);
            lv.state.store(LVL_ERROR, .release);
            return null;
        };
        if (dl != fdh_bytes.len) {
            self.allocator.free(faces);
            self.allocator.free(offs);
            self.allocator.free(fdh);
            lv.state.store(LVL_ERROR, .release);
            return null;
        }
        maybeSwapU32Slice(fdh);

        var cur_off = lpos + li.levelheadersize;
        for (0..lnf) |idx| {
            offs[idx] = cur_off;
            cur_off += @as(u64, fdh[idx] & 0x3FFF_FFFF);
        }

        lv.nfaces = @intCast(lnf);
        lv.fdh = fdh;
        lv.offsets = offs;
        lv.faces = faces;
        lv.state.store(LVL_READY, .release);
        return lv;
    }

    fn loadFace(self: *const PtexTexture, face_id: i32) ?*const PtexFaceData {
        if (face_id < 0 or face_id >= self.nfaces) return null;
        const fid: usize = @intCast(face_id);
        const entry = &self.l0_faces[fid];
        while (true) {
            const st = entry.state.load(.acquire);
            if (st == FACE_READY_BORROWED or st == FACE_READY_OWNED) return entry;
            if (st == FACE_ERROR) return null;
            if (st == FACE_LOADING) {
                std.atomic.spinLoopHint();
                continue;
            }
            if (entry.state.cmpxchgStrong(FACE_UNINIT, FACE_LOADING, .acq_rel, .acquire) == null) break;
        }

        const fi = &self.faceinfos[fid];
        const pxsz: usize = @intCast(self.pixelsize);
        if ((fi.flags & 1) != 0 or (fi.ulog2 == 0 and fi.vlog2 == 0)) {
            entry.data = self.constdata[fid * pxsz .. (fid + 1) * pxsz];
            entry.ulog2 = 0;
            entry.vlog2 = 0;
            entry.is_constant = true;
            entry.state.store(FACE_READY_BORROWED, .release);
            return entry;
        }

        return self.decodeFaceIntoSlot(self.l0_fdh[fid], self.l0_offsets[fid], fi.ulog2, fi.vlog2, entry);
    }

    fn getDataRes(
        self: *const PtexTexture,
        face_id: i32,
        ulog2: i32,
        vlog2: i32,
        const_fallback: *PtexFaceData,
    ) ?*const PtexFaceData {
        if (face_id < 0 or face_id >= self.nfaces or ulog2 < 0 or vlog2 < 0) return null;
        const fid: usize = @intCast(face_id);
        const fi = &self.faceinfos[fid];
        const pxsz: usize = @intCast(self.pixelsize);

        if ((fi.flags & 1) != 0 or (ulog2 == 0 and vlog2 == 0)) {
            const_fallback.* = .{
                .data = self.constdata[fid * pxsz .. (fid + 1) * pxsz],
                .ulog2 = 0,
                .vlog2 = 0,
                .is_constant = true,
                .state = .init(FACE_READY_BORROWED),
            };
            return const_fallback;
        }

        const redu = @as(i32, fi.ulog2) - ulog2;
        const redv = @as(i32, fi.vlog2) - vlog2;
        if (redu < 0 or redv < 0) return null;

        if (redu == 0 and redv == 0) return self.loadFace(face_id);

        if (redu == redv and (fi.flags & 2) == 0 and redu < self.nlevels) {
            if (self.getLevel(redu)) |lv| {
                const rfid = self.rfaceids[fid];
                if (rfid >= 0 and rfid < lv.nfaces) {
                    const rf_u: usize = @intCast(rfid);
                    const slot = &lv.faces[rf_u];
                    while (true) {
                        const st = slot.state.load(.acquire);
                        if (st == FACE_READY_BORROWED or st == FACE_READY_OWNED) return slot;
                        if (st == FACE_ERROR) return null;
                        if (st == FACE_LOADING) {
                            std.atomic.spinLoopHint();
                            continue;
                        }
                        if (slot.state.cmpxchgStrong(FACE_UNINIT, FACE_LOADING, .acq_rel, .acquire) == null) {
                            return self.decodeFaceIntoSlot(
                                lv.fdh[rf_u],
                                lv.offsets[rf_u],
                                @intCast(ulog2),
                                @intCast(vlog2),
                                slot,
                            );
                        }
                    }
                }
            }
        }

        // Dynamic reduction cache (lock-free acquire walk + SpinLock prepend)
        const ul8: u8 = @intCast(ulog2);
        const vl8: u8 = @intCast(vlog2);
        var cur = self.red_cache.head.load(.acquire);
        while (cur) |node| : (cur = node.next) {
            if (node.faceid == face_id and node.ulog2 == ul8 and node.vlog2 == vl8) return &node.fd;
        }

        const triangle = self.meshtype == 0;
        if (triangle and (redu != redv or ulog2 != vlog2)) return null;
        const blendu = if (redu == redv) ((ulog2 & 1) != 0) else (redu > redv);
        const rec_u = if (triangle or blendu) ulog2 + 1 else ulog2;
        const rec_v = if (triangle or !blendu) vlog2 + 1 else vlog2;
        var src_cfb = PtexFaceData{};
        const src_fd = self.getDataRes(face_id, rec_u, rec_v, &src_cfb) orelse return null;
        if (src_fd.is_constant) {
            const_fallback.* = .{
                .data = self.constdata[fid * pxsz .. (fid + 1) * pxsz],
                .ulog2 = 0,
                .vlog2 = 0,
                .is_constant = true,
                .state = .init(FACE_READY_BORROWED),
            };
            return const_fallback;
        }

        const du: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(ulog2));
        const dv: usize = @as(usize, 1) << @as(std.math.Log2Int(usize), @intCast(vlog2));
        const dtot = du * dv * pxsz;
        const tiled = !triangle and src_fd.is_tiled;
        const tul: u5 = @intCast(if (tiled) @min(src_fd.tile_u, ul8) else ul8);
        const tvl: u5 = @intCast(if (tiled) @min(src_fd.tile_v, vl8) else vl8);
        const ntu = du >> tul;
        const ntv = dv >> tvl;
        const ntiles = ntu * ntv;
        const dbuf = self.allocator.alloc(u8, dtot + if (ntiles > 1) ntiles else 0) catch return null;
        const node = self.allocator.create(PtexRedEntry) catch {
            self.allocator.free(dbuf);
            return null;
        };
        @memset(dbuf, 0);

        if (triangle) {
            ptexReduceTriangle(src_fd.data, du, self.datatype, @intCast(self.nchannels), pxsz, dbuf);
        } else if (blendu) {
            ptexReduceU(src_fd.data, du, dv, self.datatype, @intCast(self.nchannels), pxsz, dbuf);
        } else {
            ptexReduceV(src_fd.data, du, dv, self.datatype, @intCast(self.nchannels), pxsz, dbuf);
        }

        if (ntiles > 1) ptexReduceTileFlags(src_fd, pxsz, ntu, ntv, dbuf[dtot..]);
        node.* = .{
            .next = null,
            .faceid = face_id,
            .ulog2 = ul8,
            .vlog2 = vl8,
            .fd = .{
                .data = dbuf,
                .ulog2 = ul8,
                .vlog2 = vl8,
                .is_constant = false,
                .is_tiled = ntiles > 1,
                .tile_u = tul,
                .tile_v = tvl,
                .state = .init(FACE_READY_OWNED),
            },
        };

        self.red_cache.lock.lock();
        const head1 = self.red_cache.head.load(.monotonic);
        var scan = head1;
        while (scan) |existing| : (scan = existing.next) {
            if (existing.faceid == face_id and existing.ulog2 == ul8 and existing.vlog2 == vl8) {
                self.red_cache.lock.unlock();
                self.allocator.free(dbuf);
                self.allocator.destroy(node);
                return &existing.fd;
            }
        }
        node.next = head1;
        self.red_cache.head.store(node, .release);
        self.red_cache.lock.unlock();
        return &node.fd;
    }

    // ------------------------------------------------------------------------
    // Cubic B-spline and triangular MIP filters
    // ------------------------------------------------------------------------

    fn evalBspline(
        self: *const PtexTexture,
        face_id: i32,
        u_in: f32,
        v_in: f32,
        du1: f32,
        dv1: f32,
        du2: f32,
        dv2: f32,
        out: []f32,
    ) bool {
        if (!math.isfinitef(u_in) or !math.isfinitef(v_in) or face_id < 0 or face_id >= self.nfaces) return false;
        const fid: usize = @intCast(face_id);
        const fi = &self.faceinfos[fid];
        if ((fi.flags & 4) != 0) { // nbConstant
            const px_off = fid * @as(usize, @intCast(self.pixelsize));
            ptexConvertPixel(self.constdata[px_off..], self.datatype, self.nchannels, 0, out);
            return true;
        }

        const ub = self.ubordermode;
        const vb = self.vbordermode;
        var weight: f32 = 0;
        var res_buf: [4]f32 = @splat(0.0);
        const ctx = PtexFilterCtx{
            .ptx = self,
            .result = res_buf[0..out.len],
            .weight = &weight,
            .first_chan = 0,
            .nchan = out.len,
            .dt = self.datatype,
            .umode = ub,
            .vmode = vb,
            .efm = self.edgefiltermode,
            .pxsz = @intCast(self.pixelsize),
        };
        if (self.meshtype == 0) {
            // The packed square may contain at most 2^24 texels.
            if (fi.ulog2 != fi.vlog2 or fi.ulog2 > 12) return false;
            const u = sys_types.f32Clamp(u_in, 0.0, 1.0);
            const v = sys_types.f32Clamp(v_in, 0.0, 1.0);
            const kernel = TriangleKernel.init(u, v, du1, dv1, du2, dv2, fi.ulog2);
            kernel.apply(&ctx, face_id, 0);
            if (!(weight > 0)) return false;
        } else {
            const u = if (ub == 0) sys_types.f32Clamp(u_in, 0.0, 1.0) else if (ub == 2) (u_in - math.floorf(u_in)) else u_in;
            const v = if (vb == 0) sys_types.f32Clamp(v_in, 0.0, 1.0) else if (vb == 2) (v_in - math.floorf(v_in)) else v_in;
            if ((ub == 1 and (u <= -1.0 or u >= 2.0)) or (vb == 1 and (v <= -1.0 or v >= 2.0))) {
                @memset(out, 0.0);
                return true;
            }

            const dnan = math.isnanf(du1) or math.isnanf(dv1) or math.isnanf(du2) or math.isnanf(dv2);
            const uw: f32 = if (dnan) 0.0 else (math.fabsf(du1) + math.fabsf(du2));
            const vw: f32 = if (dnan) 0.0 else (math.fabsf(dv1) + math.fabsf(dv2));

            var k = PtexKernel{};
            if ((fi.flags & 8) != 0) { // subface
                buildKernelAxis(u * 0.5, uw * 0.5, @as(i32, fi.ulog2) + 1, &k.ulog2, &k.u, &k.uw, &k.ku);
                buildKernelAxis(v * 0.5, vw * 0.5, @as(i32, fi.vlog2) + 1, &k.vlog2, &k.v, &k.vw, &k.kv);
                if (k.ulog2 == 0) kUpresU(&k);
                if (k.vlog2 == 0) kUpresV(&k);
                k.ulog2 -= 1;
                k.vlog2 -= 1;
            } else {
                buildKernelAxis(u, uw, fi.ulog2, &k.ulog2, &k.u, &k.uw, &k.ku);
                buildKernelAxis(v, vw, fi.vlog2, &k.vlog2, &k.v, &k.vw, &k.kv);
            }

            kStripZeros(&k);
            weight = kWeight(&k);
            kSplitAndApply(&ctx, &k, face_id, fi, 0);
        }
        const scale: f32 = if (weight != 0.0) 1.0 / (weight * ptexOne(self.datatype)) else 0.0;
        for (0..out.len) |c| out[c] = res_buf[c] * scale;
        return true;
    }
};

// Module-level public API matching exact required signatures
pub const open = PtexTexture.open;
pub const deinit = PtexTexture.deinit;
pub const numFaces = PtexTexture.numFaces;
pub const numChannels = PtexTexture.numChannels;
pub const eval = PtexTexture.eval;

// ============================================================================
// Separable Cubic B-Spline Kernel Machinery (Upstream Disney Ptex)
// ============================================================================

// The renderer requests the B-spline filter. Ptex uses a Gaussian over a
// barycentric ellipse for this and every other non-point filter on triangles.
const TriangleKernel = struct {
    const width_sq: f32 = 3.5 * 3.5;

    u: f32,
    v: f32,
    lo: [3]f32, // Barycentric bounds for u, v and 1-u-v.
    hi: [3]f32,
    a: f32, // a*u^2 + b*u*v + c*v^2 = a*c - b^2/4
    b: f32,
    c: f32,
    log2: i32,

    fn init(u: f32, v: f32, du1: f32, dv1: f32, du2: f32, dv2: f32, log2: u8) TriangleKernel {
        // Limit large differentials before squaring the covariance determinant.
        const finite = math.isfinitef(du1) and math.isfinitef(dv1) and math.isfinitef(du2) and math.isfinitef(dv2);
        const ux = if (finite) sys_types.f32Clamp(du1, -1e8, 1e8) else 0;
        const vx = if (finite) sys_types.f32Clamp(dv1, -1e8, 1e8) else 0;
        const uy = if (finite) sys_types.f32Clamp(du2, -1e8, 1e8) else 0;
        const vy = if (finite) sys_types.f32Clamp(dv2, -1e8, 1e8) else 0;

        const sqrt3: f32 = 1.7320508075688772;
        var a = (vx * vx + vy * vy) * 0.25;
        var b = (ux * vx + uy * vy) * -0.5;
        var c = (ux * ux + uy * uy) * 0.25;
        // Limit eccentricity to 15:1 and the minor diameter to at least
        // one texel in Cartesian coordinates before selecting the level.
        var ac = 0.75 * a;
        const bc = 0.5 * sqrt3 * (b - a);
        var cc = 0.25 * a - 0.5 * b + c;
        const x = math.sqrtf((ac - cc) * (ac - cc) + bc * bc);
        const half_texel = 0.5 / @as(f32, @floatFromInt(@as(u32, 1) << @intCast(log2)));
        const ecc_ratio: f32 = (15.0 * 15.0 + 1.0) / (15.0 * 15.0 - 1.0);
        const blur = @max(0.5 * (ecc_ratio * x - (ac + cc)), half_texel * half_texel);
        ac += blur;
        cc += blur;
        const minor = math.sqrtf(2.0 * (ac * cc - 0.25 * bc * bc) / (ac + cc + x));

        // Return to equilateral coordinates and truncate at 3.5 sigma.
        a = (4.0 / 3.0) * ac;
        b = (2.0 / sqrt3) * bc + a;
        c = -0.25 * a + 0.5 * b + cc;
        a *= width_sq;
        b *= width_sq;
        c *= width_sq;
        const w = 1.0 - u - v;
        const du = @min(math.sqrtf(c), 1.0);
        const dv = @min(math.sqrtf(a), 1.0);
        const dw = @min(math.sqrtf(a - b + c), 1.0);
        return .{
            .u = u,
            .v = v,
            .lo = .{ u - du, v - dv, w - dw },
            .hi = .{ u + du, v + dv, w + dw },
            .a = a,
            .b = b,
            .c = c,
            .log2 = @max(0, calcResFromWidth(2.0 * minor)),
        };
    }

    // Rotate and translate the part of the ellipse across an edge. Edge 0
    // is opposite v, edge 1 opposite w, and edge 2 opposite u.
    fn across(k: *TriangleKernel, edge: usize, other_edge: usize) TriangleKernel {
        const axis = (edge + 1) % 3;
        const rot = (other_edge + 3 - edge) % 3;
        var next = k.*;
        const center = [3]f32{ k.u, k.v, 1.0 - k.u - k.v };
        for (0..3) |i| {
            const j = (i + rot) % 3;
            const base: f32 = if (i == axis) 0 else 1;
            next.lo[j] = if (i == axis) 0 else base - k.hi[i];
            next.hi[j] = base - k.lo[i];
            if (j == 0) next.u = base - center[i];
            if (j == 1) next.v = base - center[i];
        }
        k.lo[axis] = 0;
        if (rot == 1) {
            next.a = k.c;
            next.b = 2.0 * k.c - k.b;
            next.c = k.a + k.c - k.b;
        } else if (rot == 2) {
            next.a = k.a + k.c - k.b;
            next.b = 2.0 * k.a - k.b;
            next.c = k.a;
        }
        return next;
    }

    fn apply(kernel: TriangleKernel, ctx: *const PtexFilterCtx, face_id: i32, depth: u8) void {
        const fi = &ctx.ptx.faceinfos[@intCast(face_id)];
        if (fi.ulog2 != fi.vlog2 or fi.ulog2 > 12) return;
        var k = kernel;
        // Consume u, v, w in order so adjacent faces cannot double count a
        // corner. Bound recursion for inconsistent adjacency records.
        for (0..3) |axis| {
            const e = (axis + 2) % 3;
            const neighbor = fi.adjFace(@intCast(e));
            const other = fi.adjEdge(@intCast(e));
            if (k.lo[axis] < 0 and neighbor >= 0 and neighbor < ctx.ptx.nfaces and other < 3 and depth < 8) {
                const next = k.across(e, @intCast(other));
                next.apply(ctx, neighbor, depth + 1);
            }
        }
        k.log2 = @min(k.log2, fi.ulog2);
        for (&k.lo) |*lower| lower.* = @max(lower.*, 0);
        for (0..3) |i| {
            k.hi[i] = @min(k.hi[i], 1.0 - (k.lo[(i + 1) % 3] + k.lo[(i + 2) % 3]));
            if (k.hi[i] <= k.lo[i]) return;
        }
        var fallback: PtexFaceData = undefined;
        const fd = ctx.ptx.getDataRes(face_id, k.log2, k.log2, &fallback) orelse return;
        k.accumulate(ctx, fd, false);
        k.accumulate(ctx, fd, true);
    }

    // The upper half of the packed square stores inverted triangles
    // reflected about u + v = 1.
    fn accumulate(k: *const TriangleKernel, ctx: *const PtexFilterCtx, fd: *const PtexFaceData, inverted: bool) void {
        const n = @as(i32, 1) << @intCast(k.log2);
        const scale: f32 = @floatFromInt(n);
        const area = 1.0 / (scale * scale);
        const inv = 1.0 / (scale * scale * (k.a * k.c - 0.25 * k.b * k.b));
        const a = (if (inverted) k.c else k.a) * inv;
        const b = k.b * inv;
        const c = (if (inverted) k.a else k.c) * inv;
        const third: f32 = 1.0 / 3.0;
        const u = (if (inverted) 1.0 - k.v else k.u) * scale - third;
        const v = (if (inverted) 1.0 - k.u else k.v) * scale - third;
        var lo: [3]i32 = undefined;
        var hi: [3]i32 = undefined;
        for (0..3) |i| {
            const j = if (i == 2) 2 else 1 - i;
            const offset: f32 = if (i == 2) 0 else 1;
            const lower = if (inverted) offset - k.hi[j] else k.lo[i];
            const upper = if (inverted) offset - k.lo[j] else k.hi[i];
            lo[i] = @intFromFloat(math.ceilf(lower * scale - third));
            hi[i] = @intFromFloat(math.ceilf(upper * scale - third));
            if (lo[i] >= hi[i]) return;
        }

        // Accumulate in tile order, multiplying each constant tile once.
        const tiled = !fd.is_constant and fd.is_tiled;
        const tw = if (tiled) @as(i32, 1) << fd.tile_u else n;
        const th = if (tiled) @as(i32, 1) << fd.tile_v else n;
        const flags = if (tiled) fd.tileFlags(ctx.pxsz) else null;
        var ty = lo[1] & -th;
        while (ty < hi[1]) : (ty += th) {
            var tx = lo[0] & -tw;
            while (tx < hi[0]) : (tx += tw) {
                var weight: f32 = 0;
                const tile = (ty >> fd.tile_v) * (n >> fd.tile_u) + (tx >> fd.tile_u);
                const constant = fd.is_constant or (flags != null and flags.?[@intCast(tile)] != 0);
                const yend = @min(hi[1], ty + th);
                var y: i32 = @max(lo[1], ty);
                while (y < yend) : (y += 1) {
                    const begin = @max(lo[0], tx, n - y - hi[2]);
                    const end = @min(hi[0], tx + tw, n - y - lo[2]);
                    const du = @as(f32, @floatFromInt(begin - tx)) - (u - @as(f32, @floatFromInt(tx)));
                    const dv = @as(f32, @floatFromInt(y - ty)) - (v - @as(f32, @floatFromInt(ty)));
                    // Finite differences of the quadratic along the scanline.
                    var dq = a * (2.0 * du + 1.0) + b * dv;
                    var q = a * du * du + (b * du + c * dv) * dv;
                    var x = begin;
                    while (x < end) : (x += 1) {
                        if (q < 1.0) {
                            const w = math.expf((-0.5 * width_sq) * q) * area;
                            weight += w;
                            if (!constant) {
                                const p = fd.data[@as(usize, @intCast(y * n + x)) * ctx.pxsz ..];
                                for (0..ctx.nchan) |ch| ctx.result[ch] += ptexRawChan(p, ctx.dt, ch) * w;
                            }
                        }
                        q += dq;
                        dq += 2.0 * a;
                    }
                }
                if (constant) {
                    const p = fd.data[@as(usize, @intCast(ty * n + tx)) * ctx.pxsz ..];
                    for (0..ctx.nchan) |ch| ctx.result[ch] += ptexRawChan(p, ctx.dt, ch) * weight;
                }
                ctx.weight.* += weight;
            }
        }
    }
};
const PtexKernel = struct {
    ulog2: i32 = 0,
    vlog2: i32 = 0,
    u: i32 = 0,
    v: i32 = 0,
    uw: i32 = 0,
    vw: i32 = 0,
    ku: [10]f32 = @splat(0.0),
    kv: [10]f32 = @splat(0.0),
    kuo: i32 = 0,
    kvo: i32 = 0,
    rot: i32 = 0,
};

const PtexFilterCtx = struct {
    ptx: *const PtexTexture,
    result: []f32,
    weight: *f32,
    first_chan: usize,
    nchan: usize,
    dt: i32,
    umode: i32,
    vmode: i32,
    efm: i32,
    pxsz: usize,
};

inline fn bsplineEval(x_in: f32) f32 {
    const x = math.fabsf(x_in);
    // PtexBicubicFilter uses rounded coefficients and Horner evaluation.
    const third: f32 = 1.0 / 3.0;
    if (x < 1.0) return (0.5 * x - 1.0) * x * x + (1.0 - third);
    if (x < 2.0) return (((third - 0.5) * x + 1.0) * x - 2.0) * x + (2.0 - 2.0 * third);
    return 0.0;
}

inline fn blurEval(x_in: f32) f32 {
    const x = math.fabsf(x_in);
    // A one- or two-texel axis uses Ptex's cubic Hermite low-pass kernel.
    return if (x < 1.0) (2.0 * x - 3.0) * x * x + 1.0 else 0.0;
}

inline fn calcResFromWidth(w: f32) i32 {
    if (!(w > 0.0)) return 31;
    const bits = sys_types.f32ToU32(w);
    const e: i32 = @as(i32, @intCast((bits >> 23) & 0xFF)) - 127;
    if (e == -127) return 31;
    return -e;
}

fn buildKernelAxis(
    u: f32,
    uw_in: f32,
    f_ulog2: i32,
    out_ulog2: *i32,
    out_u: *i32,
    out_uw: *i32,
    ku: *[10]f32,
) void {
    const max_w: f32 = 1.0 / @as(f32, @floatFromInt(@as(u32, 1) << @as(u5, @intCast(std.math.clamp(f_ulog2, 0, 30)))));
    const uw = if (uw_in < max_w) max_w else uw_in;
    if (uw >= 0.25) {
        if (uw < 0.5) {
            out_ulog2.* = 2;
            const up = u * 4.0 - 0.5;
            var idx1: i32 = @intFromFloat(math.ceilf(up - 2.0));
            var idx2: i32 = @intFromFloat(math.ceilf(up + 2.0));
            idx1 = idx1 & -2;
            idx2 = (idx2 + 1) & -2;
            const kw: i32 = @min(idx2 - idx1, 10);
            out_u.* = idx1;
            out_uw.* = kw;
            const x1 = @as(f32, @floatFromInt(idx1)) - up;
            var k: i32 = 0;
            while (k < kw) : (k += 2) {
                const xa = x1 + @as(f32, @floatFromInt(k));
                ku[@intCast(k)] = bsplineEval(xa);
                ku[@intCast(k + 1)] = bsplineEval(xa + 1.0);
            }
        } else if (uw < 1.0) {
            out_ulog2.* = 1;
            const up = u * 2.0 - 0.5;
            const ku1: i32 = @as(i32, @intFromFloat(math.floorf(u - 0.5))) * 2;
            out_u.* = ku1;
            out_uw.* = 4;
            const x1 = @as(f32, @floatFromInt(ku1)) - up;
            const s = 1.0 / (uw * 1.5 + 0.5);
            for ([_]usize{ 0, 2 }) |k| {
                const xa = x1 + @as(f32, @floatFromInt(k));
                ku[k] = blurEval(xa * s);
                ku[k + 1] = blurEval((xa + 1.0) * s);
            }
        } else {
            out_ulog2.* = 0;
            const up = u - 0.5;
            const ui0f = math.floorf(up);
            const w0 = blurEval(up - ui0f);
            out_u.* = @intFromFloat(ui0f);
            out_uw.* = 2;
            ku[0] = w0;
            ku[1] = 1.0 - w0;
        }
        return;
    }

    const rl = std.math.clamp(calcResFromWidth(uw), 0, f_ulog2);
    out_ulog2.* = rl;
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(rl));
    const up = u * @as(f32, @floatFromInt(resu)) - 0.5;
    const uwpix = uw * @as(f32, @floatFromInt(resu));
    const dupix = uwpix * 2.0;
    const su1: i32 = @intFromFloat(math.ceilf(up - dupix));
    const su2: i32 = @intFromFloat(math.ceilf(up + dupix));
    const kw = std.math.clamp(su2 - su1, 1, 10);
    out_u.* = su1;
    out_uw.* = kw;
    const x1 = (@as(f32, @floatFromInt(su1)) - up) / uwpix;
    const step = 1.0 / uwpix;
    var k: i32 = 0;
    while (k < kw) : (k += 1) {
        ku[@intCast(k)] = bsplineEval(x1 + @as(f32, @floatFromInt(k)) * step);
    }
}

fn kAccum(arr: *const [10]f32, start: i32, n: i32) f32 {
    var s: f32 = 0.0;
    var idx: i32 = 0;
    while (idx < n) : (idx += 1) s += arr[@intCast(start + idx)];
    return s;
}

fn kWeight(k: *const PtexKernel) f32 {
    return kAccum(&k.ku, k.kuo, k.uw) * kAccum(&k.kv, k.kvo, k.vw);
}

fn kStripZeros(k: *PtexKernel) void {
    while (k.uw > 1 and k.ku[@intCast(k.kuo)] == 0.0) {
        k.kuo += 1;
        k.u += 1;
        k.uw -= 1;
    }
    while (k.uw > 1 and k.ku[@intCast(k.kuo + k.uw - 1)] == 0.0) {
        k.uw -= 1;
    }
    while (k.vw > 1 and k.kv[@intCast(k.kvo)] == 0.0) {
        k.kvo += 1;
        k.v += 1;
        k.vw -= 1;
    }
    while (k.vw > 1 and k.kv[@intCast(k.kvo + k.vw - 1)] == 0.0) {
        k.vw -= 1;
    }
}

fn kSet(
    dst: *PtexKernel,
    ul: i32,
    vl: i32,
    u: i32,
    v: i32,
    uw_in: i32,
    vw_in: i32,
    ku_s: *const [10]f32,
    kuo_s: i32,
    kv_s: *const [10]f32,
    kvo_s: i32,
    rot: i32,
) void {
    var tu: [10]f32 = @splat(0.0);
    var tv: [10]f32 = @splat(0.0);
    const uw = @min(uw_in, 10);
    const vw = @min(vw_in, 10);
    var idx: i32 = 0;
    while (idx < uw) : (idx += 1) tu[@intCast(idx)] = ku_s[@intCast(kuo_s + idx)];
    idx = 0;
    while (idx < vw) : (idx += 1) tv[@intCast(idx)] = kv_s[@intCast(kvo_s + idx)];
    dst.ulog2 = ul;
    dst.vlog2 = vl;
    dst.u = u;
    dst.v = v;
    dst.uw = uw;
    dst.vw = vw;
    dst.ku = tu;
    dst.kv = tv;
    dst.kuo = 0;
    dst.kvo = 0;
    dst.rot = rot;
}

fn kMergeL(k: *PtexKernel, mode: i32) void {
    const w = -k.u;
    if (mode != 1 and w < k.uw) {
        k.ku[@intCast(k.kuo + w)] += kAccum(&k.ku, k.kuo, w);
    }
    k.kuo += w;
    k.uw -= w;
    k.u = 0;
}

fn kMergeR(k: *PtexKernel, mode: i32) void {
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const w = (k.u + k.uw) - resu;
    const kpw = k.kuo + k.uw - w;
    if (mode != 1 and w < k.uw) {
        k.ku[@intCast(kpw - 1)] += kAccum(&k.ku, kpw, w);
    }
    k.uw -= w;
}

fn kMergeB(k: *PtexKernel, mode: i32) void {
    const w = -k.v;
    if (mode != 1 and w < k.vw) {
        k.kv[@intCast(k.kvo + w)] += kAccum(&k.kv, k.kvo, w);
    }
    k.kvo += w;
    k.vw -= w;
    k.v = 0;
}

fn kMergeT(k: *PtexKernel, mode: i32) void {
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    const w = (k.v + k.vw) - resv;
    const kpw = k.kvo + k.vw - w;
    if (mode != 1 and w < k.vw) {
        k.kv[@intCast(kpw - 1)] += kAccum(&k.kv, kpw, w);
    }
    k.vw -= w;
}

fn kSplitL(k: *PtexKernel, out: *PtexKernel) void {
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const w = -k.u;
    if (w < k.uw) {
        kSet(out, k.ulog2, k.vlog2, resu - w, k.v, w, k.vw, &k.ku, k.kuo, &k.kv, k.kvo, 0);
        k.u = 0;
        k.uw -= w;
        k.kuo += w;
    } else {
        out.* = k.*;
        out.u += resu;
        k.u = 0;
        k.uw = 0;
    }
}

fn kSplitR(k: *PtexKernel, out: *PtexKernel) void {
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const w = (k.u + k.uw) - resu;
    if (w < k.uw) {
        kSet(out, k.ulog2, k.vlog2, 0, k.v, w, k.vw, &k.ku, k.kuo + k.uw - w, &k.kv, k.kvo, 0);
        k.uw -= w;
    } else {
        out.* = k.*;
        out.u -= resu;
        k.u = 0;
        k.uw = 0;
    }
}

fn kSplitB(k: *PtexKernel, out: *PtexKernel) void {
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    const w = -k.v;
    if (w < k.vw) {
        kSet(out, k.ulog2, k.vlog2, k.u, resv - w, k.uw, w, &k.ku, k.kuo, &k.kv, k.kvo, 0);
        k.v = 0;
        k.vw -= w;
        k.kvo += w;
    } else {
        out.* = k.*;
        out.v += resv;
        k.v = 0;
        k.vw = 0;
    }
}

fn kSplitT(k: *PtexKernel, out: *PtexKernel) void {
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    const w = (k.v + k.vw) - resv;
    if (w < k.vw) {
        kSet(out, k.ulog2, k.vlog2, k.u, 0, k.uw, w, &k.ku, k.kuo, &k.kv, k.kvo + k.vw - w, 0);
        k.vw -= w;
    } else {
        out.* = k.*;
        out.v -= resv;
        k.v = 0;
        k.vw = 0;
    }
}

fn reverseF32(arr: *[10]f32, start: i32, len: i32) void {
    var lo = start;
    var hi = start + len - 1;
    while (lo < hi) {
        const tmp = arr[@intCast(lo)];
        arr[@intCast(lo)] = arr[@intCast(hi)];
        arr[@intCast(hi)] = tmp;
        lo += 1;
        hi -= 1;
    }
}

fn kFlipU(k: *PtexKernel) void {
    k.u = (@as(i32, 1) << @as(u5, @intCast(k.ulog2))) - k.u - k.uw;
    reverseF32(&k.ku, k.kuo, k.uw);
}

fn kFlipV(k: *PtexKernel) void {
    k.v = (@as(i32, 1) << @as(u5, @intCast(k.vlog2))) - k.v - k.vw;
    reverseF32(&k.kv, k.kvo, k.vw);
}

fn kSwapUV(k: *PtexKernel) void {
    std.mem.swap(i32, &k.ulog2, &k.vlog2);
    std.mem.swap(i32, &k.u, &k.v);
    std.mem.swap(i32, &k.uw, &k.vw);
    std.mem.swap(i32, &k.kuo, &k.kvo);
    std.mem.swap([10]f32, &k.ku, &k.kv);
}

fn kRotate(k: *PtexKernel, rot_in: i32) void {
    const r = rot_in & 3;
    if (r == 0) return;
    if (r == 1) {
        kFlipU(k);
        kSwapUV(k);
    } else if (r == 2) {
        kFlipU(k);
        kFlipV(k);
    } else {
        kFlipV(k);
        kSwapUV(k);
    }
    k.rot = (k.rot + rot_in) & 3;
}

fn kUpresU(k: *PtexKernel) void {
    if (k.uw > 5) return;
    if (k.kuo > 0 and k.kuo + k.uw * 2 > 10) {
        for (0..@as(usize, @intCast(k.uw))) |idx| {
            k.ku[idx] = k.ku[@as(usize, @intCast(k.kuo)) + idx];
        }
        k.kuo = 0;
    }
    var idx: i32 = k.uw - 1;
    while (idx >= 0) : (idx -= 1) {
        const h = k.ku[@intCast(k.kuo + idx)] * 0.5;
        k.ku[@intCast(k.kuo + idx * 2)] = h;
        k.ku[@intCast(k.kuo + idx * 2 + 1)] = h;
    }
    k.uw *= 2;
    k.u *= 2;
    k.ulog2 += 1;
}

fn kUpresV(k: *PtexKernel) void {
    if (k.vw > 5) return;
    if (k.kvo > 0 and k.kvo + k.vw * 2 > 10) {
        for (0..@as(usize, @intCast(k.vw))) |idx| {
            k.kv[idx] = k.kv[@as(usize, @intCast(k.kvo)) + idx];
        }
        k.kvo = 0;
    }
    var idx: i32 = k.vw - 1;
    while (idx >= 0) : (idx -= 1) {
        const h = k.kv[@intCast(k.kvo + idx)] * 0.5;
        k.kv[@intCast(k.kvo + idx * 2)] = h;
        k.kv[@intCast(k.kvo + idx * 2 + 1)] = h;
    }
    k.vw *= 2;
    k.v *= 2;
    k.vlog2 += 1;
}

fn kDownresU(k: *PtexKernel) void {
    const sd: i32 = k.u & 1;
    var sp: usize = @intCast(k.kuo + sd);
    var dp: usize = @intCast(k.kuo + sd);
    const uw = k.uw - sd;
    const pairs = @divTrunc(uw, 2);
    var idx: i32 = 0;
    while (idx < pairs) : (idx += 1) {
        k.ku[dp] = k.ku[sp] + k.ku[sp + 1];
        dp += 1;
        sp += 2;
    }
    if (uw > 0 and (uw & 1) != 0) {
        k.ku[dp] = k.ku[sp];
        dp += 1;
    }
    k.u = @divTrunc(k.u, 2);
    k.uw = @as(i32, @intCast(dp)) - k.kuo;
    k.ulog2 -= 1;
}

fn kDownresV(k: *PtexKernel) void {
    const sd: i32 = k.v & 1;
    var sp: usize = @intCast(k.kvo + sd);
    var dp: usize = @intCast(k.kvo + sd);
    const vw = k.vw - sd;
    const pairs = @divTrunc(vw, 2);
    var idx: i32 = 0;
    while (idx < pairs) : (idx += 1) {
        k.kv[dp] = k.kv[sp] + k.kv[sp + 1];
        dp += 1;
        sp += 2;
    }
    if (vw > 0 and (vw & 1) != 0) {
        k.kv[dp] = k.kv[sp];
        dp += 1;
    }
    k.v = @divTrunc(k.v, 2);
    k.vw = @as(i32, @intCast(dp)) - k.kvo;
    k.vlog2 -= 1;
}

fn kAdjustMainToSub(k: *PtexKernel, eid: i32) bool {
    if (k.ulog2 == 0) kUpresU(k);
    if (k.vlog2 == 0) kUpresV(k);
    k.ulog2 -= 1;
    k.vlog2 -= 1;
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    switch (eid & 3) {
        0 => {
            const primary = (k.u < resu);
            k.v -= resv;
            if (!primary) k.u -= resu;
            return primary;
        },
        1 => {
            const primary = (k.v < resv);
            if (!primary) k.v -= resv;
            return primary;
        },
        2 => {
            const primary = (k.u >= resu);
            if (primary) k.u -= resu;
            return primary;
        },
        else => {
            const primary = (k.v >= resv);
            k.u -= resu;
            if (primary) k.v -= resv;
            return primary;
        },
    }
}

fn kAdjustSubToMain(k: *PtexKernel, eid: i32) void {
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    switch (eid & 3) {
        0 => k.v += resv,
        1 => {},
        2 => k.u += resu,
        else => {
            k.u += resu;
            k.v += resv;
        },
    }
    k.ulog2 += 1;
    k.vlog2 += 1;
}

fn kMakeSym(k: *PtexKernel, init_w: f32) f32 {
    while (k.ulog2 > k.vlog2) kDownresU(k);
    while (k.vlog2 > k.ulog2) kDownresV(k);
    const w = @min(k.uw, k.vw);
    k.uw = w;
    k.vw = w;
    var nw0: f32 = 0.0;
    var idx: i32 = 0;
    while (idx < w) : (idx += 1) {
        const sm = k.ku[@intCast(k.kuo + idx)] + k.kv[@intCast(k.kvo + idx)];
        k.ku[@intCast(k.kuo + idx)] = sm;
        k.kv[@intCast(k.kvo + idx)] = sm;
        nw0 += sm;
    }
    const nw = nw0 * nw0;
    const sc: f32 = if (nw == 0.0) 1.0 else (init_w / nw);
    if (sc >= 1.0) return nw;
    if (sc < -1.0) {
        var j: i32 = 0;
        while (j < w) : (j += 1) k.ku[@intCast(k.kuo + j)] *= -1.0;
        return -nw;
    }
    var j: i32 = 0;
    while (j < w) : (j += 1) k.ku[@intCast(k.kuo + j)] *= sc;
    return init_w;
}

fn kApply(ctx: *const PtexFilterCtx, k: *PtexKernel, faceid: i32, f: *const PtexFaceInfo) void {
    if (k.uw <= 0 or k.vw <= 0) return;
    while (k.ulog2 > f.ulog2) kDownresU(k);
    while (k.vlog2 > f.vlog2) kDownresV(k);

    var const_fd = PtexFaceData{};
    const fd = ctx.ptx.getDataRes(faceid, k.ulog2, k.vlog2, &const_fd) orelse return;

    if (fd.is_constant) {
        const kw = kWeight(k);
        for (0..ctx.nchan) |c| {
            ctx.result[c] += ptexRawChan(fd.data, ctx.dt, ctx.first_chan + c) * kw;
        }
        return;
    }

    const tanvec = (ctx.efm == 1) and (ctx.nchan >= 2) and (k.rot > 0);
    var tan_res: [64]f32 = @splat(0.0);
    const dst: []f32 = if (tanvec) tan_res[0..ctx.nchan] else ctx.result;

    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    const tw = if (fd.is_tiled) @as(i32, 1) << fd.tile_u else resu;
    const th = if (fd.is_tiled) @as(i32, 1) << fd.tile_v else resv;
    const flags = if (fd.is_tiled) fd.tileFlags(ctx.pxsz) else null;
    // Combine one tile at a time. A constant tile contributes once even
    // when several rows of the kernel overlap it.
    const u_end = @min(k.u + k.uw, resu);
    const v_end = @min(k.v + k.vw, resv);
    var v: i32 = @max(k.v, 0);
    while (v < v_end) {
        const ve = @min(v_end, (v & -th) + th);
        var u: i32 = @max(k.u, 0);
        while (u < u_end) {
            const ue = @min(u_end, (u & -tw) + tw);
            const ku = k.kuo + u - k.u;
            const kv = k.kvo + v - k.v;
            const data = fd.data[@as(usize, @intCast(v * resu + u)) * ctx.pxsz ..];
            const itile = (v >> fd.tile_v) * (resu >> fd.tile_u) + (u >> fd.tile_u);
            if (flags != null and flags.?[@intCast(itile)] != 0) {
                const kw = kAccum(&k.ku, ku, ue - u) * kAccum(&k.kv, kv, ve - v);
                for (0..ctx.nchan) |c| dst[c] += ptexRawChan(data, ctx.dt, ctx.first_chan + c) * kw;
            } else {
                var y: i32 = 0;
                while (y < ve - v) : (y += 1) {
                    const row = data[@as(usize, @intCast(y * resu)) * ctx.pxsz ..];
                    var row_acc: [4]f32 = @splat(0);
                    var x: i32 = 0;
                    while (x < ue - u) : (x += 1) {
                        const px = row[@as(usize, @intCast(x)) * ctx.pxsz ..];
                        const wu = k.ku[@intCast(ku + x)];
                        for (0..ctx.nchan) |c| row_acc[c] += ptexRawChan(px, ctx.dt, ctx.first_chan + c) * wu;
                    }
                    for (0..ctx.nchan) |c| dst[c] += row_acc[c] * k.kv[@intCast(kv + y)];
                }
            }
            u = ue;
        }
        v = ve;
    }

    if (tanvec) {
        if (k.rot == 1) {
            ctx.result[0] -= tan_res[1];
            ctx.result[1] += tan_res[0];
        } else if (k.rot == 2) {
            ctx.result[0] -= tan_res[0];
            ctx.result[1] -= tan_res[1];
        } else if (k.rot == 3) {
            ctx.result[0] += tan_res[1];
            ctx.result[1] -= tan_res[0];
        }
        for (2..ctx.nchan) |c| ctx.result[c] += tan_res[c];
    }
}

fn kApplyToCornerFace(
    ctx: *const PtexFilterCtx,
    k: *PtexKernel,
    f: *const PtexFaceInfo,
    eid: i32,
    cfid: i32,
    cf: *const PtexFaceInfo,
    ceid: i32,
    depth: i32,
) void {
    const f_sub = (f.flags & 8) != 0;
    const c_sub = (cf.flags & 8) != 0;
    if (f_sub != c_sub) {
        if (c_sub) _ = kAdjustMainToSub(k, eid + 3) else kAdjustSubToMain(k, eid + 3);
    }
    kRotate(k, eid - ceid + 2);
    if (c_sub) kSplitAndApply(ctx, k, cfid, cf, depth) else kApply(ctx, k, cfid, cf);
}

fn kApplyToCorner(
    ctx: *const PtexFilterCtx,
    k: *PtexKernel,
    faceid: i32,
    f: *const PtexFaceInfo,
    eid: i32,
    depth: i32,
) void {
    const ptx = ctx.ptx;
    var cfid_a: [10]i32 = undefined;
    var ceid_a: [10]i32 = undefined;
    var cface_a: [10]*const PtexFaceInfo = undefined;

    var afid = faceid;
    var aeid = eid;
    var af = f;
    var prev_sub = (af.flags & 8) != 0;
    var num_c: i32 = 0;

    for (0..10) |idx| {
        const prev_face = afid;
        afid = af.adjFace(aeid);
        aeid = (af.adjEdge(aeid) + 1) & 3;
        if (afid < 0 or afid >= ptx.nfaces or (afid == faceid and aeid == eid)) {
            num_c = @as(i32, @intCast(idx)) - 2;
            break;
        }
        af = &ptx.faceinfos[@intCast(afid)];
        cfid_a[idx] = afid;
        ceid_a[idx] = aeid;
        cface_a[idx] = af;
        const cur_sub = (af.flags & 8) != 0;
        if (prev_sub and !cur_sub and af.adjFace((aeid + 3) & 3) == prev_face) {
            const primary: i32 = if (idx == 1) 1 else 0;
            kAdjustSubToMain(k, eid + primary * 2);
            kRotate(k, eid - aeid + 3 - primary);
            kSplitAndApply(ctx, k, afid, af, depth);
            return;
        }
        prev_sub = cur_sub;
    }

    if (num_c == 1) {
        kApplyToCornerFace(ctx, k, f, eid, cfid_a[1], cface_a[1], ceid_a[1], depth);
    } else if (num_c > 1) {
        kRotate(k, eid + 2);
        const init_w = kWeight(k);
        const new_w = kMakeSym(k, init_w);
        var idx: i32 = 1;
        while (idx <= num_c) : (idx += 1) {
            var kc = k.*;
            const u_idx: usize = @intCast(idx);
            kApplyToCornerFace(ctx, &kc, f, 2, cfid_a[u_idx], cface_a[u_idx], ceid_a[u_idx], depth);
        }
        ctx.weight.* += new_w * @as(f32, @floatFromInt(num_c)) - init_w;
    } else {
        ctx.weight.* -= kWeight(k);
    }
}

fn kApplyAcrossEdge(
    ctx: *const PtexFilterCtx,
    k: *PtexKernel,
    faceid: i32,
    f: *const PtexFaceInfo,
    eid: i32,
    depth: i32,
) void {
    const ptx = ctx.ptx;
    var afid = f.adjFace(eid);
    var aeid = f.adjEdge(eid);
    if (afid < 0 or afid >= ptx.nfaces) return;
    var af = &ptx.faceinfos[@intCast(afid)];
    var rot = eid - aeid + 2;

    const f_sub = (f.flags & 8) != 0;
    const af_sub = (af.flags & 8) != 0;
    if (f_sub != af_sub) {
        if (af_sub) {
            const primary = kAdjustMainToSub(k, eid);
            if (!primary) {
                const neid = (aeid + 3) & 3;
                afid = af.adjFace(neid);
                aeid = af.adjEdge(neid);
                if (afid < 0 or afid >= ptx.nfaces) return;
                af = &ptx.faceinfos[@intCast(afid)];
                rot += neid - aeid + 2;
            }
        } else {
            const primary: i32 = if (af.adjFace(aeid) == faceid) 1 else 0;
            kAdjustSubToMain(k, eid - primary);
        }
    }

    kRotate(k, rot);
    if (af_sub) kSplitAndApply(ctx, k, afid, af, depth) else kApply(ctx, k, afid, af);
}

fn kSplitAndApply(
    ctx: *const PtexFilterCtx,
    k: *PtexKernel,
    faceid: i32,
    f: *const PtexFaceInfo,
    depth: i32,
) void {
    const resu: i32 = @as(i32, 1) << @as(u5, @intCast(k.ulog2));
    const resv: i32 = @as(i32, 1) << @as(u5, @intCast(k.vlog2));
    const split_r = (k.u + k.uw) > resu;
    const split_l = k.u < 0;
    const split_t = (k.v + k.vw) > resv;
    const split_b = k.v < 0;

    if (depth >= 16) {
        if (split_r) kMergeR(k, ctx.umode);
        if (split_l) kMergeL(k, ctx.umode);
        if (split_t) kMergeT(k, ctx.vmode);
        if (split_b) kMergeB(k, ctx.vmode);
        kApply(ctx, k, faceid, f);
        return;
    }

    if (split_r or split_l or split_t or split_b) {
        var ka: PtexKernel = undefined;
        var kc: PtexKernel = undefined;
        const nd = depth + 1;
        if (split_r) {
            if (f.adjFace(1) >= 0) {
                kSplitR(k, &ka);
                if (split_t) {
                    if (f.adjFace(2) >= 0) {
                        kSplitT(&ka, &kc);
                        kApplyToCorner(ctx, &kc, faceid, f, 2, nd);
                    } else {
                        kMergeT(&ka, ctx.vmode);
                    }
                }
                if (split_b) {
                    if (f.adjFace(0) >= 0) {
                        kSplitB(&ka, &kc);
                        kApplyToCorner(ctx, &kc, faceid, f, 1, nd);
                    } else {
                        kMergeB(&ka, ctx.vmode);
                    }
                }
                kApplyAcrossEdge(ctx, &ka, faceid, f, 1, nd);
            } else {
                kMergeR(k, ctx.umode);
            }
        }
        if (split_l) {
            if (f.adjFace(3) >= 0) {
                kSplitL(k, &ka);
                if (split_t) {
                    if (f.adjFace(2) >= 0) {
                        kSplitT(&ka, &kc);
                        kApplyToCorner(ctx, &kc, faceid, f, 3, nd);
                    } else {
                        kMergeT(&ka, ctx.vmode);
                    }
                }
                if (split_b) {
                    if (f.adjFace(0) >= 0) {
                        kSplitB(&ka, &kc);
                        kApplyToCorner(ctx, &kc, faceid, f, 0, nd);
                    } else {
                        kMergeB(&ka, ctx.vmode);
                    }
                }
                kApplyAcrossEdge(ctx, &ka, faceid, f, 3, nd);
            } else {
                kMergeL(k, ctx.umode);
            }
        }
        if (split_t) {
            if (f.adjFace(2) >= 0) {
                kSplitT(k, &ka);
                kApplyAcrossEdge(ctx, &ka, faceid, f, 2, nd);
            } else {
                kMergeT(k, ctx.vmode);
            }
        }
        if (split_b) {
            if (f.adjFace(0) >= 0) {
                kSplitB(k, &ka);
                kApplyAcrossEdge(ctx, &ka, faceid, f, 0, nd);
            } else {
                kMergeB(k, ctx.vmode);
            }
        }
    }

    kApply(ctx, k, faceid, f);
}

// ============================================================================
// Unit Tests
// ============================================================================

test "ptex minimal in-memory quad texture decode and eval" {
    const alloc = std.testing.allocator;

    // Build a valid 1-face 4x4 RGB u8 Ptex v1 file in memory (zipped level 0, 1 level)
    var fi = PtexFaceInfo{
        .ulog2 = 2, // 4
        .vlog2 = 2, // 4
        .adjedges = 0,
        .flags = 0,
        .adjface = .{ -1, -1, -1, -1 },
    };
    const fi_z = try deflate.zlibCompress(alloc, std.mem.asBytes(&fi), 6);
    defer alloc.free(fi_z);

    const const_px = [3]u8{ 128, 64, 32 };
    const cd_z = try deflate.zlibCompress(alloc, &const_px, 6);
    defer alloc.free(cd_z);

    // Planar 4x4 x 3 channels: R=255, G=128, B=0 everywhere
    var planar: [4 * 4 * 3]u8 = undefined;
    @memset(planar[0..16], 255);
    @memset(planar[16..32], 128);
    @memset(planar[32..48], 0);
    const face_z = try deflate.zlibCompress(alloc, &planar, 6);
    defer alloc.free(face_z);

    const fdh_val: u32 = (@as(u32, 1) << 30) | @as(u32, @intCast(face_z.len)); // enc=1 (zipped)
    var fdh_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &fdh_bytes, fdh_val, .little);
    const fdh_z = try deflate.zlibCompress(alloc, &fdh_bytes, 6);
    defer alloc.free(fdh_z);

    var li = PtexLevelInfo{
        .leveldatasize = fdh_z.len + face_z.len,
        .levelheadersize = @intCast(fdh_z.len),
        .nfaces = 1,
    };
    const li_bytes = std.mem.asBytes(&li);

    var hdr: [64]u8 = @splat(0);
    std.mem.writeInt(u32, hdr[0..4], 0x7865_7450, .little); // "Ptex"
    std.mem.writeInt(u32, hdr[4..8], 1, .little); // version 1
    std.mem.writeInt(u32, hdr[8..12], 1, .little); // meshtype = quad
    std.mem.writeInt(u32, hdr[12..16], 0, .little); // datatype = u8
    std.mem.writeInt(i32, hdr[16..20], -1, .little); // alphachan = -1
    std.mem.writeInt(u16, hdr[20..22], 3, .little); // nchannels = 3
    std.mem.writeInt(u16, hdr[22..24], 1, .little); // nlevels = 1
    std.mem.writeInt(u32, hdr[24..28], 1, .little); // nfaces = 1
    std.mem.writeInt(u32, hdr[28..32], 0, .little); // extheadersize = 0
    std.mem.writeInt(u32, hdr[32..36], @intCast(fi_z.len), .little);
    std.mem.writeInt(u32, hdr[36..40], @intCast(cd_z.len), .little);
    std.mem.writeInt(u32, hdr[40..44], @intCast(li_bytes.len), .little);
    std.mem.writeInt(u64, hdr[48..56], li.leveldatasize, .little);
    std.mem.writeInt(u32, hdr[56..60], 0, .little); // metadatazipsize = 0

    const ptx_file = try std.mem.concat(alloc, u8, &.{ &hdr, fi_z, cd_z, li_bytes, fdh_z, face_z });
    defer alloc.free(ptx_file);

    const ptx = try PtexTexture.openMem(alloc, ptx_file);
    defer deinit(ptx);

    try std.testing.expectEqual(@as(i32, 1), numFaces(ptx));
    try std.testing.expectEqual(@as(i32, 3), numChannels(ptx));

    // Evaluate at center with fine footprint (uses level 0)
    const c0 = eval(ptx, 0, 0.5, 0.5, 0.05, 0.0, 0.0, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), c0[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), c0[1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), c0[2], 1e-5);
    try std.testing.expectEqual(@as(f32, 1.0), c0[3]);

    // Evaluate with wide anisotropic footprint (triggers dynamic 1D reduction cache + SpinLock)
    const c1 = eval(ptx, 0, 0.5, 0.5, 0.6, 0.0, 0.0, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), c1[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), c1[1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), c1[2], 1e-5);
    try std.testing.expectEqual(@as(f32, 1.0), c1[3]);
}

test "ptex 2-face cross-edge adjacency and diff-zipped decode" {
    const alloc = std.testing.allocator;

    // 2 adjacent 4x4 1-channel u8 faces: face 0 right edge (1) <-> face 1 left edge (3)
    var fis = [2]PtexFaceInfo{
        .{ .ulog2 = 2, .vlog2 = 2, .adjedges = (3 << 2), .flags = 0, .adjface = .{ -1, 1, -1, -1 } },
        .{ .ulog2 = 2, .vlog2 = 2, .adjedges = (1 << 6), .flags = 0, .adjface = .{ -1, -1, -1, 0 } },
    };
    const fi_z = try deflate.zlibCompress(alloc, std.mem.sliceAsBytes(&fis), 6);
    defer alloc.free(fi_z);

    const cd = [2]u8{ 0, 255 };
    const cd_z = try deflate.zlibCompress(alloc, &cd, 6);
    defer alloc.free(cd_z);

    // Face 0: constant 0 (diff-encoded: all 0s); Face 1: constant 255 (diff-encoded: 255, 0, 0, ...)
    var f0_diff: [16]u8 = @splat(0);
    var f1_diff: [16]u8 = @splat(0);
    f1_diff[0] = 255;
    const f0_z = try deflate.zlibCompress(alloc, &f0_diff, 6);
    defer alloc.free(f0_z);
    const f1_z = try deflate.zlibCompress(alloc, &f1_diff, 6);
    defer alloc.free(f1_z);

    var fdhs: [2]u32 = .{
        (@as(u32, 2) << 30) | @as(u32, @intCast(f0_z.len)), // enc=2 (DiffZipped)
        (@as(u32, 2) << 30) | @as(u32, @intCast(f1_z.len)),
    };
    const fdh_z = try deflate.zlibCompress(alloc, std.mem.sliceAsBytes(&fdhs), 6);
    defer alloc.free(fdh_z);

    var li = PtexLevelInfo{
        .leveldatasize = fdh_z.len + f0_z.len + f1_z.len,
        .levelheadersize = @intCast(fdh_z.len),
        .nfaces = 2,
    };
    const li_bytes = std.mem.asBytes(&li);

    var hdr: [64]u8 = @splat(0);
    std.mem.writeInt(u32, hdr[0..4], 0x7865_7450, .little);
    std.mem.writeInt(u32, hdr[4..8], 1, .little);
    std.mem.writeInt(u32, hdr[8..12], 1, .little); // quad
    std.mem.writeInt(u32, hdr[12..16], 0, .little); // u8
    std.mem.writeInt(i32, hdr[16..20], -1, .little);
    std.mem.writeInt(u16, hdr[20..22], 1, .little); // 1 channel
    std.mem.writeInt(u16, hdr[22..24], 1, .little); // 1 level
    std.mem.writeInt(u32, hdr[24..28], 2, .little); // 2 faces
    std.mem.writeInt(u32, hdr[28..32], 0, .little);
    std.mem.writeInt(u32, hdr[32..36], @intCast(fi_z.len), .little);
    std.mem.writeInt(u32, hdr[36..40], @intCast(cd_z.len), .little);
    std.mem.writeInt(u32, hdr[40..44], @intCast(li_bytes.len), .little);
    std.mem.writeInt(u64, hdr[48..56], li.leveldatasize, .little);

    const ptx_file = try std.mem.concat(alloc, u8, &.{ &hdr, fi_z, cd_z, li_bytes, fdh_z, f0_z, f1_z });
    defer alloc.free(ptx_file);

    const ptx = try PtexTexture.openMem(alloc, ptx_file);
    defer ptx.deinit();

    // Seam evaluation at right boundary of face 0 (u=1.0) blends 0.0 (face 0) and 1.0 (face 1) -> 0.5!
    const seam = ptx.eval(0, 1.0, 0.5, 0.05, 0.0, 0.0, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), seam[0], 1e-4);
    try std.testing.expectEqual(@as(f32, 1.0), seam[3]);
}

test "Ptex rotated seam and four-face corner" {
    const ptx = try PtexTexture.open(std.testing.allocator, "../ll/tests/data/test.ptx");
    defer ptx.deinit();
    try std.testing.expectEqual(@as(i32, 4), ptx.numFaces());
    try std.testing.expectEqual(@as(i32, 3), ptx.numChannels());

    // Face 0's bottom edge meets face 1's right edge after a quarter turn.
    const a = ptx.eval(0, 0.375, 0, 0, 0, 0, 0);
    const b = ptx.eval(1, 1, 0.625, 0, 0, 0, 0);
    const seam = [4]f32{ 0.4196614623, 0.3987847269, 0.6003676653, 1 };
    const corner = ptx.eval(0, 0.9375, 0.0625, 0.125, -0.0625, -0.0625, 0.125);
    const expected = [4]f32{ 0.6234924197, 0.2495218068, 0.7468634844, 1 };
    for (0..4) |i| {
        try std.testing.expectApproxEqAbs(seam[i], a[i], 2e-7);
        try std.testing.expectApproxEqAbs(seam[i], b[i], 2e-7);
        try std.testing.expectApproxEqAbs(expected[i], corner[i], 2e-7);
    }
}

// Single-channel reference samples from v4 PtexFilter::f_bspline, without mip interpolation.
fn expectPtexGray(ptx: *const PtexTexture, face: i32, u: f32, v: f32, dudx: f32, dvdx: f32, dudy: f32, dvdy: f32, expected: f32) !void {
    const rgba = ptx.eval(face, u, v, dudx, dvdx, dudy, dvdy);
    try std.testing.expectApproxEqAbs(expected, rgba[0], 2e-7);
    try std.testing.expectEqual([4]f32{ rgba[0], rgba[0], rgba[0], 1 }, rgba);
}

test "Ptex triangle footprints and a constant neighbor" {
    const tri = try PtexTexture.open(std.testing.allocator, "../ll/tests/data/triangle-filter.ptx");
    defer tri.deinit();

    // A constant face still blends with its neighbor at the shared edge.
    try expectPtexGray(tri, 0, 0.375, 0.375, 0, 0, 0, 0, 0.3948425651);
    try expectPtexGray(tri, 0, 0.375, 0.375, 1, 0, 0, 1, 0.5765912533);
    try expectPtexGray(tri, 0, 0.625, 0.25, 0.7, 0.2, -0.25, 0.15, 0.5567013025);
    try expectPtexGray(tri, 0, 0.625, 0.25, 0.7, -0.2, 0.25, 0.15, 0.5260953307);
    try expectPtexGray(tri, 0, 0.1875, 0.1875, 0, 0, 0, 0, 0.4043916464);
    try expectPtexGray(tri, 1, 0.125, 0.25, 0, 0, 0, 0, 0.8173469901);
    try expectPtexGray(tri, 1, 0.75, 0.125, 0, 0, 0, 0, 231.0 / 255.0);
}

test "Ptex quad reductions, split edge and five-face corner" {
    const quad = try PtexTexture.open(std.testing.allocator, "../ll/tests/data/quad-filter.ptx");
    defer quad.deinit();

    // Clamped 4x4 ramp. Compare reductions in one and both directions.
    try expectPtexGray(quad, 0, 0, 0, 0, 0, 0, 0, 0.0029632931);
    try expectPtexGray(quad, 0, 1, 1, 0, 0, 0, 0, 0.8730614781);
    try expectPtexGray(quad, 0, 0.375, 0.375, 0.5, 0, 0, 0.5, 0.2069716752);
    try expectPtexGray(quad, 0, 0.375, 0.375, 0.7, 0, 0, 0.85, 0.2370379716);
    try expectPtexGray(quad, 0, 0.875, 0.375, 0.5, 0, 0, 0, 0.4385620356);
    try expectPtexGray(quad, 0, 0.875, 0.375, 0, 0, 0, 0.5, 0.5048097968);
    // Stored 8x8 and 4x4 mip levels of face 1, then its split right edge.
    try expectPtexGray(quad, 1, 0.375, 0.375, 0.125, 0, 0, 0.125, 0.1903611869);
    try expectPtexGray(quad, 1, 0.375, 0.375, 0.25, 0, 0, 0.25, 0.1882352978);
    try expectPtexGray(quad, 1, 1, 0.25, 0, 0, 0, 0, 0.3548611403);
    try expectPtexGray(quad, 1, 1, 0.75, 0, 0, 0, 0, 0.5589376092);
    try expectPtexGray(quad, 1, 1, 0.5, 1, 0, 0, 1, 0.4333333671);
    // Match all three sides at the same physical filter width.
    try expectPtexGray(quad, 1, 1, 0.5, 0.125, 0, 0, 0.125, 0.4567368329);
    try expectPtexGray(quad, 2, 0, 1, 0, 0, 0, 0, 0.4567368329);
    try expectPtexGray(quad, 3, 0, 0, 0, 0, 0, 0, 0.4567368329);
    try expectPtexGray(quad, 3, 0, 0.75, 2, 0, 0, 2, 0.5265318751);
    // A corner shared by five quads needs a symmetric corner kernel.
    try expectPtexGray(quad, 4, 1, 0, 0, 0, 0, 0, 0.3962418139);
    try expectPtexGray(quad, 4, 0.9375, 0.09375, 0.25, 0, 0, 0.5, 0.3100119531);
}

test "Ptex half tiles preserve constant regions and midpoint rounding" {
    // As in cpp ImageIO.QuadPtex, two constant tiles meet two whose rows
    // average to the midpoint between the half values 0x3800 and 0x3801.
    const tiled = try PtexTexture.open(std.testing.allocator, "../ll/tests/data/quad-tiled.ptx");
    defer tiled.deinit();
    try expectPtexGray(tiled, 0, 0.25, 0.25, 0, 0, 0, 0, 0x1.7d55fcp-1);
    try expectPtexGray(tiled, 0, 0.75, 0.75, 0.5, 0, 0, 0, 0x1.02e954p-1);
    try expectPtexGray(tiled, 0, 0.75, 0.625, 0, 0, 0, 0.5, 0x1.243232p-1);
    try expectPtexGray(tiled, 0, 0.75, 0.75, 0.5, 0, 0, 0.5, 0x1.0b3f92p-1);
    try expectPtexGray(tiled, 0, 0.75, 0.625, 0.5, 0, 0, 1, 0x1.404p-1);
    try expectPtexGray(tiled, 0, 0.75, 0.625, 1, 0, 0, 0.5, 0x1.244834p-1);
}

test "Ptex constant neighborhoods decode gray, alpha, half and unclipped float channels" {
    const t = std.testing;
    const alloc = t.allocator;
    const cases = [_]struct { u32, u16, i32, []const u8, [4]f32 }{
        .{ 0, 1, -1, &.{85}, .{ 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0, 1 } },
        .{ 0, 2, -1, &.{ 51, 204 }, .{ 0.2, 0.8, 0, 1 } },
        .{ 1, 2, 1, &.{ 0x34, 0x12, 0xcd, 0xab }, .{ 4660.0 / 65535.0, 4660.0 / 65535.0, 4660.0 / 65535.0, 43981.0 / 65535.0 } },
        .{ 2, 4, 3, &.{ 0, 0xb4, 0, 0x3e, 0, 0x3a, 0, 0x34 }, .{ -0.25, 1.5, 0.75, 0.25 } },
        .{ 3, 3, -1, &.{ 0, 0, 0, 0x40, 0, 0, 0, 0xbf, 0, 0, 0x80, 0x3e }, .{ 2, -0.5, 0.25, 1 } },
    };
    const face = PtexFaceInfo{ .flags = 5 }; // constant + nbConstant
    const fi = try deflate.zlibCompress(alloc, std.mem.asBytes(&face), 6);
    defer alloc.free(fi);
    const level = try deflate.zlibCompress(alloc, &.{ 0, 0, 0, 0 }, 6);
    defer alloc.free(level);
    const info = PtexLevelInfo{ .leveldatasize = level.len, .levelheadersize = @intCast(level.len), .nfaces = 1 };
    for (cases) |case| {
        const cd = try deflate.zlibCompress(alloc, case[3], 6);
        defer alloc.free(cd);
        var header: [64]u8 = @splat(0);
        @memcpy(header[0..4], "Ptex");
        std.mem.writeInt(u32, header[4..8], 1, .little);
        std.mem.writeInt(u32, header[8..12], 1, .little);
        std.mem.writeInt(u32, header[12..16], case[0], .little);
        std.mem.writeInt(i32, header[16..20], case[2], .little);
        std.mem.writeInt(u16, header[20..22], case[1], .little);
        std.mem.writeInt(u16, header[22..24], 1, .little);
        std.mem.writeInt(u32, header[24..28], 1, .little);
        std.mem.writeInt(u32, header[32..36], @intCast(fi.len), .little);
        std.mem.writeInt(u32, header[36..40], @intCast(cd.len), .little);
        std.mem.writeInt(u32, header[40..44], @sizeOf(PtexLevelInfo), .little);
        std.mem.writeInt(u64, header[48..56], level.len, .little);
        const bytes = try std.mem.concat(alloc, u8, &.{ &header, fi, cd, std.mem.asBytes(&info), level });
        defer alloc.free(bytes);
        const ptx = try PtexTexture.openMem(alloc, bytes);
        defer ptx.deinit();
        for ([_]f32{ 0, 1 }) |width| {
            const rgba = ptx.eval(0, 0.25, 0.75, width, 0, 0, width);
            for (case[4], rgba) |expected, actual| try t.expectApproxEqAbs(expected, actual, 1e-7);
        }
    }
}
